// One mask per slice. The two stages share the chord fitted by Prep.
// Foreground and background may coexist in one GI pyramid footprint.
// Its far depth is not a back face, so neither stage uses that interval.
bool ContactOn() { return OcclusionOn() && SceneHasDepth(); }   // the occlusion is on and the picture has depth
bool BroadOn()   { return BroadRangeTexels > 0.0 && BroadStrength > 0.0; }

// How much of a place's occlusion is taken away because it is a light source itself (0..1): a lamp, fire, a sunlit spot bright enough to
// count as one (Emitter Threshold), 2 to 6 times brighter in light than the screen's average.
float ContactEmitter(float2 uv)
{
    float lum = tex2Dlod(sRad, float4(uv, 0, 0)).a;
    float ratio = LumToLight(lum) / max(LumToLight(tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x), 1.0e-4);
    return saturate(EmitterFactor(lum) * smoothstep(2.0, 6.0, ratio) * EmitterOcclusionInfluence);
}

// Full-resolution anchor for both the bitmask and the surround, even on odd-sized targets.
float2 ContactAnchor(float2 uv)
{
    int2 cell = int2(uv * CT_SIZE);
    int2 sz = int2(BUFFER_WIDTH, BUFFER_HEIGHT);
    int2 p = ((2 * cell + 1) * sz) / (2 * int2(CT_W, CT_H));
    return (float2(p) + 0.5) / float2(sz);
}

// The GI hit-band multiplier belongs to ray marching. Occlusion scales the measured chord only once.
// Reject a coarse measurement that belongs to a different surface at the full-resolution tap.
float BlockerThickness(float2 depthChord, float z)
{
    float match = 1.0 - smoothstep(0.01, 0.04, abs(depthChord.x - z) / max(z, 1.0e-5));
    return min(depthChord.y, ObjectThickness * z) * BitmaskThickness * match;
}

float DepthAtPixel(float2 u)
{
    float2 sz = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    return GetLinearDepth((floor(u * sz) + 0.5) / sz);
}

// Normal of the cascades at a full-resolution pixel: the 4 nearest texels, weighted bilinearly and by how well their depth matches.
float3 CascadeNormalAt(float2 uv, float z, float3 localN, out float owner)
{
    float2 h = uv * RC_SIZE - 0.5;
    int2 i0 = int2(floor(h));
    float2 f = h - float2(i0);
    float3 n = float3(0, 0, 0);
    owner = 0.0;
    [unroll]
    for (int k = 0; k < 4; k++)
    {
        int2 idx = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), RC_MAX_TEXEL);
        float4 g = tex2Dlod(sGeoN, float4((float2(idx) + 0.5) / RC_SIZE, 0, 0));
        float2 bw = lerp(1.0 - f, f, float2(k % 2, k / 2));
        float match = 1.0 - smoothstep(0.01, 0.04, abs(g.z - z) / max(z, 1.0e-5));
        if (k == (f.x >= 0.5 ? 1 : 0) + (f.y >= 0.5 ? 2 : 0))
            owner = match;
        n += OctDecode(g.xy) * (bw.x * bw.y * match);
    }
    return dot(n, n) > 1.0e-6 ? normalize(n) : localN;
}

// Occlusion Penumbra: how far the occlusion's blur reaches for an occluder found blockerPx pixels away, in multiples of its own reach
// (1 to 4). As the multibounce's penumbra of a ray: the band an occluder shades is about its distance x the angular spacing of the
// sampled directions (taken as 0.5 radian) x sqrt(2 pi) wide; the blur's outer taps are spanTexels from the middle at reach 1.
float ContactPenumbraScale(float blockerPx, float spanTexels)
{
    float widthTexels = blockerPx / CT_PX * 0.5 * 2.5066283 * OcclusionPenumbra;
    return clamp(0.5 * widthTexels / max(spanTexels, 1.0e-3), 1.0, 4.0);
}

// ----------------------------------------------------------------------------
// Two-stage visibility bitmask, in the manner of VBAO (screen-space visibility bitmasks): S slices through the pixel, each read both
// ways. Seen from the pixel, every depth sample covers the angles from its front face to its back face (the front pushed back along
// the view ray by the thickness measured behind that surface), as bits of a 32-sector mask of the slice's half-circle around the
// normal; the visibility is the share of sectors left clear. The measured back face is what VBAO lacks (one constant thickness for
// every object): a thin pole or a leaf blocks only the angles it covers, a wall blocks everything behind it.
// Stage 1 (contact) marks its sectors in 'occluded' at full weight. Stage 2 (broad) marks only sectors stage 1 left open (and that no
// earlier broad step took), each counted at the weight of its distance falloff x Broad Strength, so near and far are never counted
// twice and the broad occlusion fades out smoothly with distance instead of ending in a ring. Also returns the distance (pixels) of
// what the occluded sectors were found at, for Occlusion Penumbra, averaged over the weighted blocked sectors.
// ----------------------------------------------------------------------------

// The sectors from a to b (0..1 across the half-circle, a <= b) as bits of 32.
uint ContactSectorBits(float a, float b)
{
    if (a >= 1.0 || b <= a)
        return 0u;
    // Rounded to whole sectors: a sample grazing the horizon (flat ground, depth noise) covers less than one and marks none.
    uint start = min(uint(a * 32.0 + 0.5), 32u);
    uint end = min(uint(b * 32.0 + 0.5), 32u);
    if (end <= start)
        return 0u;
    uint count = end - start;
    return (0xFFFFFFFFu >> (32u - count)) << start;
}

// acos to about 1e-4 radian (a cubic in sqrt(1 - |x|)), far cheaper than the exact one: the sectors are 5.6 degrees wide.
float ContactFastAcos(float x)
{
    float a = abs(x);
    float r = sqrt(max(1.0 - a, 0.0)) * (1.5707288 + a * (-0.2121144 + a * (0.0742610 - 0.0187293 * a)));
    return (x >= 0.0) ? r : RC_PI - r;
}

uint ContactBitCount(uint v)
{
    v = v - ((v >> 1u) & 0x55555555u);
    v = (v & 0x33333333u) + ((v >> 2u) & 0x33333333u);
    return (((v + (v >> 4u)) & 0x0F0F0F0Fu) * 0x01010101u) >> 24u;
}

// Only what lies above this place's tangent plane can block it: a sample below it marks nothing, and an occluder that reaches below
// it (the back of a deep surface, as flat ground measures) is cut where it crosses the plane. Close to the tangent plane counts as
// the surface itself: far depth and its normal are coarse, and samples there would flip above and below the plane between frames.
// Tested before anything else is read about a sample, so a flat floor or wall costs one depth per step and nothing more.
bool ContactAbovePlane(float3 dF, float d2, float fN, float planeMargin, float maxDist2)
{
    return fN > 0.0 && fN * fN > planeMargin * planeMargin * d2 && d2 <= maxDist2;
}

// The sectors a sample covers, seen from P (its front S, its back face Sb), placed on the slice's half-circle around the normal.
// The front must have passed ContactAbovePlane: dF is it from P, d2 its squared distance, fN its height over the tangent plane.
uint ContactSampleBits(float3 dF, float d2, float fN, float3 Sb, float3 P, float3 n, float3 V, float3 orthoN, float nAng)
{
    float3 dB = Sb - P;
    float bN = dot(dB, n);
    if (bN < 0.0)
        dB = dF + (dB - dF) * (fN / (fN - bN));
    // Signed angles from the view direction within the slice, placed on the half-circle around the normal.
    float2 h = float2((dot(dF, orthoN) >= 0.0 ? 1.0 : -1.0) * ContactFastAcos(dot(dF, V) * rsqrt(max(d2, 1.0e-12))),
                      (dot(dB, orthoN) >= 0.0 ? 1.0 : -1.0) * ContactFastAcos(dot(dB, V) * rsqrt(max(dot(dB, dB), 1.0e-12))));
    float2 u = saturate((h - nAng + RC_PI * 0.5) / RC_PI);
    return ContactSectorBits(min(u.x, u.y), max(u.x, u.y));
}
// broadK = how much of the broad stage counts here (1, less on an emitter; at 0 its steps are not taken).
float ContactBitmask(float2 uv, float z, float3 n, float2 pix, float broadK, out float blockerPx, out float skyOpen)
{
    blockerPx = 0.0;
    skyOpen = 1.0;
    float2 th = TanHalf();                      // once per pixel: ViewPos and PixelAngle would each take it again, per sample
    float3 P0 = ViewPosT(uv, z, th);
    float3 V = normalize(-P0);
    float pxView = z * PixelAngleT(th);
    float3 P = P0 + n * (ContactBiasTexels * RC_DIV * pxView * 0.5 + 0.25 * pxView);   // off the surface (Contact Depth Bias)
    int slices = clamp(BitmaskSlices, 1, 4);
    int steps = clamp(BitmaskSteps, 2, 16);
    int broadSteps = (BroadOn() && broadK > 0.0) ? clamp(BroadSteps, 2, 8) : 0;
    float broadStrength = BroadStrength * broadK;
    float nearRadiusPx = max(ContactRadiusTexels * RC_DIV, 1.0);
    float startPx = 1.0;
    float totalRadiusPx = nearRadiusPx + BroadRangeTexels * RC_DIV;
    float growth = pow(max(totalRadiusPx / nearRadiusPx, 1.0), rcp(float(max(broadSteps, 1))));
    // Occluders count only within twice the radius in view space (measured on a camera-facing surface at this depth): at grazing
    // angles the screen radius spans a long way of ground, which would otherwise shade from far off and flicker.
    float maxDist2 = (2.0 * nearRadiusPx * pxView) * (2.0 * nearRadiusPx * pxView);
    float farMaxDist = 2.0 * totalRadiusPx * pxView;
    // The tangent-plane margin (sine of the angle a sample must stand above it): about one sector facing the camera, up to about 17
    // degrees at grazing view, where the normal from the depth buffer is least reliable.
    float planeMargin = lerp(0.3, 0.1, saturate(dot(n, V) * 4.0));
    // Interleaved spatial phases. No frame index or camera-speed phase transitions.
    float turn = frac(52.9829189 * frac(dot(pix, float2(0.06711056, 0.00583715))));
    float jitter = 0.375 + 0.25 * frac(turn * 5.0);
    float vis = 0.0, bSum = 0.0, bBits = 0.0;
    float skyT = 0.0, skyW = 0.0;
    [loop]
    for (int s = 0; s < slices; s++)
    {
        float phi = (float(s) + turn) * RC_PI / float(slices);
        float2 dir = float2(cos(phi), sin(phi));
        float3 dir3 = normalize(ViewPosT(uv + dir * ReShade::PixelSize, z, th) - P0);   // the slice's direction in view space
        float3 axis = normalize(cross(dir3, V));
        float3 nP = n - axis * dot(n, axis);                                         // the normal projected into the slice
        float nLen = max(length(nP), 1.0e-5);
        float3 orthoN = normalize(dir3 - dot(dir3, V) * V);                         // the slice's in-plane axis across V
        float nAng = (dot(orthoN, nP) >= 0.0 ? 1.0 : -1.0) * acos(clamp(dot(nP, V) / nLen, -1.0, 1.0));
        uint occluded = 0u;                                                          // stage 1, full weight
        uint broad = 0u;                                                             // stage 2, weighted
        float broadOcc = 0.0;
        [unroll]
        for (int side = -1; side <= 1; side += 2)
        {
            // Stage 1: contact, the full-resolution depth over Contact Radius.
            [loop]
            for (int i = 0; i < steps; i++)
            {
                float travel = startPx + max(nearRadiusPx - startPx, 1.0) * pow((float(i) + jitter) / float(steps), BitmaskStepPower);
                float2 uvS = uv + float(side) * dir * travel * ReShade::PixelSize;
                if (any(uvS < 0.0) || any(uvS >= 1.0))
                    break;
                uvS = (floor(uvS / ReShade::PixelSize) + 0.5) * ReShade::PixelSize;
                float zS = GetLinearDepth(uvS);
                if (zS <= 0.0 || zS >= SkyDepthThreshold)
                    continue;
                float3 S = ViewPosT(uvS, zS, th);
                float3 dF = S - P;
                float d2 = dot(dF, dF), fN = dot(dF, n);
                if (!ContactAbovePlane(dF, d2, fN, planeMargin, maxDist2))
                    continue;
                float thick = BlockerThickness(tex2Dlod(sGeoN, float4(uvS, 0, 0)).zw, zS);
                uint bits = ContactSampleBits(dF, d2, fN, S * ((zS + thick) / max(zS, 1.0e-6)), P, n, V, orthoN, nAng) & ~occluded;
                if (bits != 0u && GeoFullAtZ(uvS, zS).w * ContactThinRejection > 0.5)
                    bits = 0u;                                                       // a thin feature casts no contact occlusion
                if (bits != 0u)
                {
                    float nb = float(ContactBitCount(bits));
                    bSum += nb * travel;
                    bBits += nb;
                }
                occluded |= bits;
            }
        }
        // Complete contact on both sides before claiming any remaining sectors.
        [unroll]
        for (int sideB = -1; sideB <= 1; sideB += 2)
        {
            // Broad steps read a paired front and chord. Test coverage only for new blockers.
            [loop]
            for (int f = 0; f < broadSteps; f++)
            {
                float travel = nearRadiusPx * pow(growth, float(f) + jitter);
                float2 uvS = uv + float(sideB) * dir * travel * ReShade::PixelSize;
                if (any(uvS < 0.0) || any(uvS >= 1.0))
                    break;
                float2 frontChord = tex2Dlod(sGeoN, float4(uvS, 0, 0)).zw;
                float zFront = frontChord.x;
                if (zFront <= 0.0 || zFront >= SkyDepthThreshold)
                    continue;
                float3 S = ViewPosT(uvS, zFront, th);
                float3 dF = S - P;
                float d2 = dot(dF, dF), fN = dot(dF, n);
                if (!ContactAbovePlane(dF, d2, fN, planeMargin, farMaxDist * farMaxDist))
                    continue;
                float zBack = zFront + BlockerThickness(frontChord, zFront);
                uint fresh = ContactSampleBits(dF, d2, fN, S * (zBack / zFront), P, n, V, orthoN, nAng) & ~(occluded | broad);
                if (fresh != 0u)
                {
                    float2 ownerUV = (floor(uvS * RC_SIZE) + 0.5) / RC_SIZE;
                    if (tex2Dlod(sThin, float4(ownerUV, 0, 0)).r >= 0.5)
                        continue;
                    float w = (1.0 - smoothstep(0.5, 1.0, sqrt(d2) / farMaxDist)) * broadStrength;
                    float nb = float(ContactBitCount(fresh));
                    broadOcc += nb * w;
                    bSum += nb * w * travel;
                    bBits += nb * w;
                    broad |= fresh;
                }
            }
        }
        float sliceOcc = min(float(ContactBitCount(occluded)) + broadOcc, 32.0) / 32.0;
        vis += 1.0 - sliceOcc;
        // The upward sky: the half of the slice's half-circle on the side that points up (view space y points down), as far as the
        // broad stage covers it, weighted by how steeply the slice points up.
        float up = abs(dir3.y);
        if (broadSteps > 0 && up > 0.05)
        {
            uint upHalf = (dir3.y < 0.0) ? 0xFFFF0000u : 0x0000FFFFu;
            uint upBroad = broad & upHalf;
            skyT += up * (1.0 - float(ContactBitCount(upBroad)) / 16.0 * min(broadStrength, 1.0));
            skyW += up;
        }
    }
    blockerPx = (bBits > 0.0) ? bSum / bBits : 0.0;
    if (skyW > 1.0e-3)
        skyOpen = skyT / skyW;
    // Surfaces seen almost edge-on (far ground near the horizon) get none: what an occlusion would show there is under a pixel, and
    // neither the history nor the blur can settle a single slice on them (they reject their neighbours there).
    return lerp(1.0, vis / float(slices), saturate(dot(n, V) * 6.0));
}

// ----------------------------------------------------------------------------
// The early-out of big flat surfaces. Inverse depth is linear across the screen on any plane, however it is seen, so a tile of 8 x 8
// cascade texels is one flat surface exactly when a plane fits its inverse depths. Another tile casts nothing on it when no part of
// that tile stands above this plane, toward the camera: the same plane going on, or something behind it. Both tests are on the safe side
// (whatever is not clearly flat is worked out in full).
// ----------------------------------------------------------------------------
static const float CONTACT_FLAT_TOL = 6.0e-4;   // relative inverse depth, about half a pixel's width of height at 60 degrees

float4 PS_ContactTiles(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn())
        discard;
    int2 cell = int2(floor(pos.xy)) * 8;
    int2 base = min(cell, RC_MAX_TEXEL - 7);                       // a tile cut by the screen's border: the last 8 texels
    // Least squares on the regular grid: the sums over x and y separate (the sum of the squares of -3.5 .. 3.5 over 8 x 8 is 336).
    float sw = 0.0, sxw = 0.0, syw = 0.0, lo = 1.0e9, hi = 0.0;
    [loop]
    for (int k = 0; k < 64; k++)
    {
        int2 o = int2(k % 8, k / 8);
        float z = max(GeoDepth((float2(base + o) + 0.5) / RC_SIZE), 1.0e-4);
        float w = rcp(z);
        float2 q = float2(o) - 3.5;
        sw += w;
        sxw += q.x * w;
        syw += q.y * w;
        lo = min(lo, z);
        hi = max(hi, z);
    }
    if (lo >= SkyDepthThreshold)
        return float4(0, 0, 0, 0.0);                               // all sky: nothing there
    float3 plane = float3(sxw / 336.0, syw / 336.0, sw / 64.0);
    if (hi >= SkyDepthThreshold)
        return float4(0, 0, 1.0, 1.0);
    float off = 0.0;
    [loop]
    for (int k2 = 0; k2 < 64; k2++)
    {
        int2 o = int2(k2 % 8, k2 / 8);
        float z = max(GeoDepth((float2(base + o) + 0.5) / RC_SIZE), 1.0e-4);
        off = max(off, abs(rcp(z) - plane.z - dot(plane.xy, float2(o) - 3.5)));
    }
    off = min(off / plane.z, 1.0);
#ifdef CRCGI_COMPUTE_KERNEL
    // A tile under a fog veil (no capture profile) counts as flat: the bitmask work there would be faded out anyway.
    off *= 1.0 - FogDimsLighting * EstimateFogVeil((float2(base) + 4.0) / RC_SIZE, rcp(max(plane.z, 1.0e-6)));
#endif
    plane.z += dot(plane.xy, float2(cell - base));                 // at the centre the tile would have uncut
    return float4(plane, off);
}

float4 PS_ContactFlat(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    uv = pos.xy / float2(CT_TILES_W, CT_TILES_H);
    if (!ContactOn())
        discard;
    const float2 size = float2(CT_TILES_W, CT_TILES_H);
    int2 tile = int2(floor(pos.xy));
    float4 own = tex2Dlod(sContactTiles, float4(uv, 0, 0));
    if (own.z <= 0.0 || own.w > CONTACT_FLAT_TOL * 2.0)
        return float4(0, 0, 0, 1);
    int reach = clamp(int(ceil((ContactRadiusTexels + BroadRangeTexels) / 8.0)), 1, 10);
    float flat = 1.0;
    [loop]
    for (int y = -reach; y <= reach; y++)
    {
        [loop]
        for (int x = -reach; x <= reach; x++)
        {
            int2 t = tile + int2(x, y);
            if (any(t < 0) || any(t >= int2(CT_TILES_W, CT_TILES_H)))
                continue;
            float4 g = tex2Dlod(sContactTiles, float4((float2(t) + 0.5) / size, 0, 0));
            if (g.z <= 0.0 && g.w <= 0.0)
                continue;                                          // sky
            // The most this tile stands above our plane, relative to it: at its centre, its corners and its bumps. The allowance grows
            // with the distance as the bitmask's tangent-plane margin does.
            float ours = own.z + 8.0 * dot(own.xy, float2(x, y));
            float above = (g.z - ours + 3.5 * (abs(g.x - own.x) + abs(g.y - own.y))) + g.w * g.z;
            if (g.w >= 1.0 || above > CONTACT_FLAT_TOL * (2.0 + 2.0 * length(float2(x, y))) * own.z)
                flat = 0.0;
        }
        if (flat < 0.5)
            break;
    }
    return float4(flat, 0, 0, 1);
}

bool ContactFlatAt(float2 uv)
{
    int2 t = clamp(int2(uv * RC_SIZE) / 8, int2(0, 0), int2(CT_TILES_W - 1, CT_TILES_H - 1));
    return tex2Dlod(sContactFlat, float4((float2(t) + 0.5) / float2(CT_TILES_W, CT_TILES_H), 0, 0)).r > 0.5;
}

// The bitmask pass of one occlusion texel: (visibility, depth, occluder distance in pixels, thin mark).
float4 ContactCore(float2 uv, float2 pix, out float skyOpen)
{
    skyOpen = 1.0;
    uv = ContactAnchor(uv);
    float z = GetLinearDepth(uv);
    if (BitmaskThickness <= 0.0 || z >= SkyDepthThreshold || GetOcclusionDistanceFade(z) <= 0.001)
        return float4(1, z, 0, 0);                     // sky, or beyond Max Occlusion Distance: open
    z = max(z, 1e-4);
    if (ContactFlatAt(uv))
        return float4(1, z, 0, 0);                     // the middle of a flat surface: nothing in reach stands above it

    // A light source: from half of it on the broad steps are not taken, and with nothing left the mask is not built.
    float emitter = ContactEmitter(uv);
    if (emitter >= 0.99)
        return float4(1, z, 0, 0);

    // Thin features: 1 and 2 pixels from the full-resolution geometry, 4 pixels here (in front of both sides along 4 axes by 0.3 % of
    // the depth or more, fully thin at 0.9 %), and the cascades' own mark.
    float ext = 0.0;
    [unroll]
    for (int q = 0; q < 4; q++)
    {
        float2 dq = (q == 0) ? float2(1.0, 0.0) : ((q == 1) ? float2(0.0, 1.0) : ((q == 2) ? float2(0.7071, 0.7071) : float2(0.7071, -0.7071)));
        float2 o = dq * 4.0 * ReShade::PixelSize;
        float da = DepthAtPixel(uv + o) - z;
        float db = DepthAtPixel(uv - o) - z;
        if (da > 0.0 && db > 0.0)
            ext = max(ext, min(da, db));
    }
    float4 geo = GeoFullAtZ(uv, z);                    // this pixel's thin mark
    float owner;
    float3 nC = CascadeNormalAt(uv, z, geo.xyz, owner);
    float coarse = owner * tex2Dlod(sThin, float4((floor(uv * RC_SIZE) + 0.5) / RC_SIZE, 0, 0)).r;
    float thinK = max(ContactThinRejection, 0.05);     // Thin Feature Rejection: 1 = as designed; the thresholds and the marks scale with it
    float thin = saturate(max(geo.w, max(smoothstep(0.003 / thinK, 0.009 / thinK, ext / z), coarse)) * ContactThinRejection);
    if (thin >= 0.999)
        return float4(1, z, 0, 1);

    // The cascades' smoothed normal: the per-pixel normal of fine or noisy geometry turns from pixel to pixel and every slice's
    // half-circle would turn with it.
    float blocker;
    float vis = ContactBitmask(uv, z, nC, pix, 1.0 - smoothstep(0.1, 0.5, emitter), blocker, skyOpen);
    // Upward sky occlusion: an overhang, arch, eave or ladder the broad stage found above this place shades it from the sky light, up
    // to half, once more of the sky above is covered than Sky Occlusion Tolerance allows; the Sky Occlusion Contrast curve shapes it as
    // it does the cascades' sky visibility.
    float skyF = saturate(skyOpen / max(1.0 - SkyOcclusionTolerance, 0.01));
    vis *= lerp(1.0, pow(max(skyF, 1.0e-6), SkyOcclusionContrast), 0.5);
    return float4(lerp(vis, 1.0, 1.0 - (1.0 - thin) * (1.0 - emitter)), z, blocker, thin);
}

void PS_Contact(float4 pos : SV_Position, float2 uv : TexCoord, out float4 acc : SV_Target0, out float4 sky : SV_Target1)
{
    uv = pos.xy / float2(CT_W, CT_H);
    if (!ContactOn())
        discard;
    float skyOpen;
    acc = ContactCore(uv, floor(pos.xy), skyOpen);
    sky = float4(skyOpen, 0, 0, 1);
}
// History holds unblurred visibility, depth, blocker distance and thin coverage.
// Reconstruct subpixel reprojection with four independent depth checks. The four
// current cardinal taps bound history. Never interpolate unrelated depths first.
float4 ContactTemporalCore(float2 uv)
{
    float4 c = tex2Dlod(sContactAcc, float4(uv, 0, 0));
    if (!TemporalOn || OcclusionTemporalFrames <= 1.0 || c.y <= 0.0 || c.y >= SkyDepthThreshold || c.w >= 0.999 || CamStateAt(4).x > 0.5 || ContactFlatAt(uv))
        return c;                                      // nothing to accumulate: off, sky, a thin feature, a cut, or an open flat surface
    float4 flow = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 prev = HistoryUV(uv, flow.xy);
    if (any(prev <= 0.0) || any(prev >= 1.0))
        return c;
    float2 h = prev * CT_SIZE - 0.5;
    float2 f = frac(h);
    rc_float2 historySum = rc_float2(0, 0);
    float support = 0.0;
    float tol = max(1.0e-6, c.y * lerp(0.012, 0.004, c.w));
    float lo = c.x, hi = c.x;
    // Sub-pixel depth wobble (an upscaler jitters the depth): with a still camera, a history depth inside the range of the four
    // cardinal depths that lie on this pixel's own surface or its edge (within 6 tolerances; sky and far surfaces stay out) is the
    // same surface moved within the pixel, so the depth test measures its distance to that range. No extra reads: these are the
    // taps of the clamp below. With a moving camera the range is just c.y.
    float zLo = c.y, zHi = c.y;
    [unroll]
    for (int k = 0; k < 4; ++k)
    {
        float2 o = (k < 2) ? float2(2 * k - 1, 0) : float2(0, 2 * k - 5);
        float2 a = tex2Dlod(sContactAcc, float4(uv + o / CT_SIZE, 0, 0)).rg;
        if (abs(a.y - c.y) < tol)
        {
            lo = min(lo, a.x);
            hi = max(hi, a.x);
        }
        if (a.y > 0.0 && a.y < SkyDepthThreshold && abs(a.y - c.y) < 6.0 * tol)
        {
            zLo = min(zLo, a.y);
            zHi = max(zHi, a.y);
        }
    }
    float still = 1.0 - smoothstep(0.02, 0.15, CamStateAt(4).y);
    zLo = lerp(c.y, zLo, still);
    zHi = lerp(c.y, zHi, still);
    [unroll]
    for (int k2 = 0; k2 < 4; ++k2)
    {
        float2 corner = float2(k2 % 2, k2 / 2);
        float2 bw = lerp(1.0 - f, f, corner);
        float4 t = tex2Dlod(sContactHist, float4((floor(h) + corner + 0.5) / CT_SIZE, 0, 0));
        if (t.y > 0.0 && t.y < SkyDepthThreshold && !IsBad(t.xyz) && abs(t.w - c.w) < 0.5)
        {
            float w = bw.x * bw.y * (1.0 - smoothstep(0.25 * tol, tol, abs(t.y - clamp(t.y, zLo, zHi))));
            historySum += rc_float2(t.xz) * rc_float(w);
            support += w;
        }
    }
    if (support < 0.05)
        return c;
    float2 history = float2(historySum) / support;
    float confidence = exp(-40.0 * max(flow.z - 0.008, 0.0));
    float frames = max(1.0, min(OcclusionTemporalFrames, 64.0) / (1.0 + 0.125 * length(flow.xy)));
    float weight = (1.0 - rcp(frames)) * confidence * saturate(2.0 * support) * (1.0 - c.w);
    float visibility = lerp(c.x, clamp(history.x, lo, hi), weight);
    float distancePx = lerp(c.z, history.y, weight * saturate(32.0 * (1.0 - visibility)));
    return float4(visibility, c.y, distancePx, c.w);
}

void PS_ContactTemporal(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{
    uv = pos.xy / float2(CT_W, CT_H);
    if (!ContactOn())
        discard;
    o = ContactTemporalCore(uv);
}

float4 ContactBlur(float2 uv, sampler2D src, float2 axis)
{
    if (!ContactOn())
        discard;
    float3 c3 = tex2Dlod(src, float4(uv, 0, 0)).rgb;
    float2 c = c3.xy;
    if (OcclusionBlur <= 0.0 || c.y >= SkyDepthThreshold || c.y <= 0.0 || ContactFlatAt(uv))
        return float4(c, c3.z, 1);
    float2 step = axis / CT_SIZE;                                  // one contact texel
    float2 np = tex2Dlod(src, float4(uv + step, 0, 0)).rg;
    float2 nm = tex2Dlod(src, float4(uv - step, 0, 0)).rg;
    float zp = np.y, zm = nm.y;
    float sp = zp - c.y, sm = c.y - zm;
    float slope = (abs(sp) < abs(sm)) ? sp : sm;                  // the side that stays on this surface (depth per pixel)
    slope = clamp(slope, -0.05 * c.y, 0.05 * c.y);
    // Tolerance: 0.4 % of the depth, widened by the pixel's own depth noise (second difference) when both sides are on one smooth surface.
    // Without this a noisy depth buffer (TAA jitter, dithering) fails the plane test for almost every tap and the blur does nothing.
    float zLap = abs(zp + zm - 2.0 * c.y);
    bool smooth = (abs(sp) < 0.02 * c.y) && (abs(sm) < 0.02 * c.y);
    float zTol = max(max(c.y * 0.004, 1.0e-5), smooth ? min(2.0 * zLap, 0.008 * c.y) : 0.0) / max(OcclusionDepthSharpness, 0.25);
    float reach = max(float(CRCGI_OCCLUSION_BLUR_STEP) / CT_PX, 1.0) * max(OcclusionBlur, 1.0);   // Occlusion Blur above 1 widens the taps
    float scale = ContactPenumbraScale(c3.z, 4.0 * reach);
    rc_float sum = rc_float(c.x);
    float ws = 1.0;
    [unroll]
    for (int k = -4; k <= 4; k++)
    {
        if (k == 0)
            continue;
        // Keep the first pair near contact. Distribute the other six taps
        // progressively, with linear interpolation for fractional offsets.
        float d = float(k) * reach * lerp(1.0, scale, float(abs(k) - 1) / 3.0);
        float2 t = tex2Dlod(src, float4(uv + step * d, 0, 0)).rg;
        float zPred = c.y + slope * d;
        float wd = (t.y > 0.0 && t.y < SkyDepthThreshold) ? exp(-abs(t.y - zPred) / (zTol * (1.0 + 0.1 * abs(d)))) : 0.0;
        rc_float w = rc_float(exp(-float(k * k) / 9.68) * wd);
        sum += rc_float(t.x) * w;
        ws += w;
    }
    return float4(lerp(c.x, float(sum) / ws, saturate(OcclusionBlur)), c.y, c3.z, 1);
}

// Only the temporal result feeds history. Both blur axes are display-only.
float4 PS_ContactBH(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    uv = pos.xy / float2(CT_W, CT_H);
    if (!ContactOn() || OcclusionBlur <= 0.0)
        discard;
    return ContactBlur(uv, sContactTemporal, float2(1, 0));
}
// The vertical pass also builds the surround the resolve compares with: the centre and 8 taps on a ring of radius Occlusion Surround Range
// (at least 2 contact texels), each weighted by its distance from this texel's tangent plane (normal from the full-resolution geometry,
// depth from the buffer itself). Done here once per contact texel instead of per screen pixel in the resolve.
float ContactSurround(float2 uv, float Tc, float z, sampler2D src)
{
    static const float2 RING[8] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                                    float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(0.7071, -0.7071), float2(-0.7071, -0.7071) };
    float2 uvP = ContactAnchor(uv);
    float2 th = TanHalf();
    float3 n = GeoFullAtZ(uvP, z).xyz;
    float3 P = ViewPosT(uvP, z, th);
    float rOut = max(OcclusionSurroundTexels * RC_DIV * 0.8, 2.0 * CT_PX);
    float foot = max(TexelSizeFull(z) * rOut * 0.6, 1e-6);
    float wAll = 1.0;
    rc_float TAll = rc_float(Tc);
    [unroll]
    for (int j = 0; j < 8; j++)
    {
        float2 u = uvP + RING[j] * rOut * ReShade::PixelSize;
        float2 t = tex2Dlod(src, float4(u, 0, 0)).rg;
        if (t.y > 0.0 && t.y < SkyDepthThreshold)
        {
            float d = dot(ViewPosT(u, t.y, th) - P, n) / foot;
            float w = exp(-0.5 * d * d);
            wAll += w;
            TAll += rc_float(t.x) * rc_float(w);
        }
    }
    return TAll / wAll;
}

float4 PS_ContactBV(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    uv = pos.xy / float2(CT_W, CT_H);
    if (!ContactOn())
        discard;
    if (ContactFlatAt(uv))
        return float4(1, tex2Dlod(sContactTemporal, float4(uv, 0, 0)).g, 1, 1);   // open, and so are its surroundings
    if (OcclusionBlur <= 0.0)
    {
        float4 bypass = tex2Dlod(sContactTemporal, float4(uv, 0, 0));
        bypass.b = 1.0;
        if (bypass.g < SkyDepthThreshold)
            bypass.b = ContactSurround(uv, bypass.r, bypass.g, sContactTemporal);
        return bypass;
    }
    float4 o = ContactBlur(uv, sContactT1, float2(0, 1));
    o.b = 1.0;
    if (o.g < SkyDepthThreshold)
        o.b = ContactSurround(uv, o.r, o.g, sContactT1);
    return o;
}

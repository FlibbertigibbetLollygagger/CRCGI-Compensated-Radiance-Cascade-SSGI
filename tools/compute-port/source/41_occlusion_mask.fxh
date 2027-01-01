//! Occlusion mask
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
    if (!ContactOn())
        discard;
    float skyOpen;
    acc = ContactCore(uv, floor(pos.xy), skyOpen);
    sky = float4(skyOpen, 0, 0, 1);
}

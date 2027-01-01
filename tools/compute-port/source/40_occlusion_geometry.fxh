//! Occlusion geometry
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

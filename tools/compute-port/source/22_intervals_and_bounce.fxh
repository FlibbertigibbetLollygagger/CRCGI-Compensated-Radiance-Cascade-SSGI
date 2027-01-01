//! Intervals and bounce
// The penumbra criterion wants (angular spacing x end distance) = probe spacing in every cascade. Cascade c has
//           probe spacing tile_c x RC_DIV px (at Probe Density 100; closer above it) and sqrt(2 pi)/tile_c rad between its directions (tile_c^2 directions over the
//           hemisphere), so it may reach tile_c^2 x RC_DIV / sqrt(2 pi) px: 6.4 px for cascade 1 (level 0) at the defaults
//           (2 x 2 directions, divisor 4), x4 per cascade. The cascades before 'Reach Applies From Cascade' keep that layout; from
//           that one on (cascade 2 at the default) they are spread geometrically from the end of the last natural one to the
//           Cascade Reach (the logarithmic split of cascaded shadow maps), so the Reach sets where they sit and how long they
//           are, and nothing else.
float PenumbraEnd0()
{
    return float(RC_BASE_TILE * RC_BASE_TILE) * RC_DIV / (2.5066283 * RES_SCALE * RC_DENSITY);
}

// End distance of a cascade (0 for level -1).
float CascadeEnd(int level)
{
    float e0 = PenumbraEnd0();
    if (level < 0)
        return 0.0;
    int sL = clamp(ReachStartCascade - 1, 1, CRCGI_CASCADES - 1);   // first level stretched to the reach
    if (level < sL)
        return e0 * pow(4.0, float(level));

    float eb = e0 * pow(4.0, float(sL - 1));               // end of the last penumbra-layout cascade
    float diag = sqrt(float(BUFFER_WIDTH * BUFFER_WIDTH + BUFFER_HEIGHT * BUFFER_HEIGHT)) / RES_SCALE;
    float reach = max(CascadeReach * diag, eb * 2.0);
    float growth = pow(reach / eb, 1.0 / float(max(CRCGI_CASCADES - sL, 1)));
    return eb * pow(growth, float(level - sL + 1));
}

// The GI without the carries, for anything that lights a surface again (multibounce, relit pickup). The carries shape how the light
// is shown; fed back into the bounce loop they would compound every frame (gain above 1 between two walls runs away, and a colour
// gain drives the loop to one pure hue). Divided by the most a merge chain can have applied, so the loop gain stays below 1.
float3 PhysicalGI(float3 g)
{
    int first = max(EnergyCarryStart - 2, 0);
    float steps = (first < CRCGI_CASCADES - 1) ? 0.5 * log2(max(CascadeEnd(CRCGI_CASCADES - 1) / max(CascadeEnd(first), 1.0e-3), 1.0)) : 0.0;
    float ke = max(pow(MergeEnergyCarry, steps), 1.0);
    float kc = max(pow(MergeColorCarry, steps), 1.0);
    float l = dot(g, LUMA);
    return max(l + (g - l) / kc, 0.0) / ke;
}

void CascadeInterval(int level, out float rStart, out float rLen, out float gEff)
{
    float e = CascadeEnd(level);
    rStart = CascadeEnd(level - 1);
    rLen = e - rStart;
    gEff = e / max(rStart, 1.0e-3);
}

// Reflectance chroma of a surface (luminance 1, no channel above 1) from the colour it is seen with. What is seen is reflectance x the
// light that reached the surface, so the colour of that light has to be divided out, or a red-lit white wall would hand on red x red
// light and the bounce would grow more saturated with every frame (the colour runaway of single-coloured rooms). The light is the
// GI there (E, known) plus direct light (unknown, taken as white); E's share is what E x the reflectance explains of the seen
// brightness. Von Kries adaptation to that mixed light: chroma(seen) / chroma(light). A bounce is then never more saturated than the
// surface is, and the loop between frames converges for any colour.
float3 SurfaceChroma(float3 seen, float seenLum, float3 E, float rho)
{
    float ls = dot(seen, LUMA);
    float3 cs = (ls > 1.0e-5) ? seen / ls : float3(1, 1, 1);
    float le = dot(E, LUMA);
    float3 ce = (le > 1.0e-5) ? E / le : float3(1, 1, 1);
    float share = saturate(rho * le / max(seenLum, 1.0e-4));
    float3 c = cs / max(lerp(float3(1, 1, 1), ce, share), 0.05);
    c /= max(dot(c, LUMA), 1.0e-5);
    return c / max(1.0, max(c.r, max(c.g, c.b)));
}

// Reflectance of a hit surface for the multibounce: the surface's adapted colour (SurfaceChroma) at Bounce Reflectance. Never the image brightness: a dark room has dark pixels, not dark
// surfaces. E = the GI arriving at the surface.
float3 BounceAlbedo(float4 radS, float2 uvS, float3 E)
{
    return SurfaceChroma(radS.rgb, LumToLight(radS.a), E, MultibounceAlbedo) * MultibounceAlbedo;
}

// Strength of the bounce: Multibounce Strength x GI Intensity (the GI as it is shown), without the share the relit pickup already
// passes on. Energy conservation of the loop between frames: the returned light is held below 0.9 x the GI it came from IN EVERY
// CHANNEL (one common scale, so the hue is kept). Reflectance x gain must stay below 1 for the series of bounces to converge; with
// GI Intensity and Multibounce Strength above 1 it would not, so this is the one clamp the physics needs.
float3 BounceGain(float3 reflected, float3 g)
{
    // A relit surface already hands on RelitReflectance of the light reaching it, so the multibounce gets what is left beside that
    // share: it stays active at full bias, and relit share + bounce stay below the arriving light (the loop still converges).
    float left = 1.0 - RelitBias * saturate(RelitReflectance);
    float3 c = reflected * (MultibounceAmount * Intensity * left);
    float3 lim = 0.9 * left * max(g, 0.0);
    float3 r = (c > 1.0e-6) ? lim / max(c, 1.0e-6) : float3(1.0e6, 1.0e6, 1.0e6);
    return c * saturate(min(r.r, min(r.g, r.b)));
}

// One tap of the multibounce patch (written out five times instead of a loop, so no loop has to be unrolled inside the ray march).
void MultibounceTap(float2 dir, float2 r, float2 uvH, float2 uvS, float zS, float3 nS, float lodT, inout float3 sum, inout float ws)
{
    float2 o = dir * r;
    float2 uvT = uvH + o;
    if (all(uvT > 0.0) && all(uvT < 1.0))
    {
        float zH = tex2Dlod(sHist, float4(uvT, 0, 0)).a;
        float wD = saturate(1.0 - RelDepth(zH, zS) / 0.1);
        float3 nT = OctDecode(tex2Dlod(sGeoN, float4(uvS + o, 0, 0)).xy);
        float wN = PowN(saturate(dot(nT, nS)), ProbeNormalPower);
        float w = wD * lerp(1.0, wN, MultibounceSurfaceMatch);
        if (w > 1.0e-4)
        {
            sum += Clean(tex2Dlod(sHistLin, float4(uvT, 0, lodT)).rgb) * w;
            ws += w;
        }
    }
}

// Multibounce, read where a ray lands. The surface hands on the GI that last frame's accumulation put on it (reprojected with
// the motion flow) as light of its own color. The patch it is read from is the PENUMBRA of the ray that found it: ray
// spacing is sqrt(2 pi) / tile_c radians in cascade c, so at travel r two neighbouring rays are r sqrt(2 pi) / tile_c
// apart, which equals one probe spacing exactly at the cascade's end distance. A hit is therefore resolved no finer and no
// coarser than the ray can resolve it: near hits tightly, far hits over a wider patch, so the bounce spreads in proportion
// to the distance it travels. The patch is five taps, each weighted by depth and normal agreement with the hit surface,
// so light stays on its plane (a lit floor reaches the wall of a corner by bouncing, not through the blur).
float3 MultibounceLight(float4 radS, float2 uvS, float zS, float3 nS, float travelRef, int level)
{
    float4 fl = tex2Dlod(sFlow0, float4(uvS, 0, 0));
    float2 uvH = HistoryUV(uvS, fl.xy);
    if (any(uvH <= 0.0) || any(uvH >= 1.0))
        return float3(0, 0, 0);
    float conf = exp(-max(fl.z - 0.01, 0.0) * MotionRejection);

    float wTex = max(travelRef * RES_SCALE * 2.5066283 / (float(CascadeTile(level)) * RC_DIV) * MultibounceSpread, 1.0);
    float lodT = max(clamp(log2(wTex), 0.0, 4.0) - 1.0, 0.0);   // each of the five taps covers about half the patch
    float2 r = 0.5 * wTex / RC_SIZE;

    float3 sum = float3(0, 0, 0);
    float ws = 0.0;
    MultibounceTap(float2(0, 0),   r, uvH, uvS, zS, nS, lodT, sum, ws);
    MultibounceTap(float2(1, 0),   r, uvH, uvS, zS, nS, lodT, sum, ws);
    MultibounceTap(float2(-1, 0),  r, uvH, uvS, zS, nS, lodT, sum, ws);
    MultibounceTap(float2(0, 1),   r, uvH, uvS, zS, nS, lodT, sum, ws);
    MultibounceTap(float2(0, -1),  r, uvH, uvS, zS, nS, lodT, sum, ws);
    if (ws < 1.0e-3)
        return float3(0, 0, 0);
    float3 g = PhysicalGI(sum / ws);
    return BounceGain(BounceAlbedo(radS, uvS, g) * g, g) * conf * saturate(ws * 0.5);
}

#if CRCGI_SECONDARY_DIVISOR > 0
// The same bounce read from the multibounce map: one fetch, at the mip that matches the penumbra of the ray that found the hit.
float3 MultibounceLightMap(float4 radS, float2 uvS, float travelRef, int level)
{
    float wTex = max(travelRef * RES_SCALE * 2.5066283 / (float(CascadeTile(level)) * RC_DIV) * MultibounceSpread, 1.0);
    float lod = clamp(log2(wTex / float(CRCGI_SECONDARY_DIVISOR)), 0.0, 4.0);
    float4 m = tex2Dlod(sMB, float4(uvS, 0, lod));
    if (m.a < 1.0e-3)
        return float3(0, 0, 0);
    float3 g = PhysicalGI(m.rgb / m.a);
    return BounceGain(BounceAlbedo(radS, uvS, g) * g, g) * saturate(m.a);
}
#endif

// hitW: the share of this ray that the result accounts for (1 = all of it). The rest counts as escaped and
// is answered by the parent cascade: below 1 inside the Cascade Cross-Fade zone, and for canvas / border pick-ups.
// What every sub-ray of one probe shares in cascade 'level': the cascade's interval (CascadeEnd's pow and sqrt, three times), the
// field of view's tangent, and the settings that depend on the level or the probe only. TraceCell works it out once per probe instead
// of once per sub-ray (RaySharedOf, after ProbeInfo); every value is the same expression as before, in the same order.

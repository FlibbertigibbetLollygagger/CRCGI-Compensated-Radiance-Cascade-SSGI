//! Composite
// Debug: Cascade Probes. Every probe of cascades 1 to CRCGI_CASCADES (or the one Show Single Cascade picks) where its probe table
// placed it this frame (after the solid-surface search and the far-cascade jitter), drawn over the dimmed picture.
float3 DebugProbes(float2 uv, float3 picture)
{
    static const float3 PROBE_COL[6] = { float3(1, 1, 1), float3(0, 0.9, 1), float3(0.2, 1, 0.2), float3(1, 0.9, 0.1),
                                         float3(1, 0.2, 1), float3(0.3, 0.45, 1) };
    float3 col = picture * 0.3;
    float2 sz = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    [loop]
    for (int L = CRCGI_CASCADES - 1; L >= 0; L--)             // coarse first, so the nearest cascade's small dots stay on top
    {
        if (CascadeDebugLevel == 0 || L == CascadeDebugLevel - 1)
        {
            int N = CascadeTile(L);
            float radius = clamp(float(N) * RC_DIV * 0.12, 1.5, 7.0);   // full-resolution pixels
            int2 i0 = int2(floor(uv * RC_SIZE / float(N)));
            int2 maxIdx = int2(ProbeTableSize(L)) - 1;
            [loop]
            for (int j = 0; j < 9; j++)
            {
                int2 idx = clamp(i0 + int2(j % 3 - 1, j / 3 - 1), int2(0, 0), maxIdx);
                float4 g = FetchPTG(L, idx);                      // xy = where the probe sits, z = its depth
                float d = length((g.xy - uv) * sz);
                if (d < radius)
                {
                    bool sky = g.z >= SkyDepthThreshold || GetDistanceFade(g.z) <= 0.001;
                    bool thin = !sky && tex2Dlod(sThin, float4(g.xy, 0, 0)).r >= 0.5;
                    if (!sky && !thin)
                        col = PROBE_COL[L];
                    else if (d > radius - 1.25)
                        col = sky ? float3(1, 0.1, 0.1) : float3(1, 0.5, 0);
                }
            }
        }
    }
    return col;
}

float4 PS_Composite(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    float3 raw = BackBufferWork(uv);
    float3 original = raw;
    if (ConvertTonemapper && !SignalIsHDR())
        original = ConvertTone(raw);
    float centerDepth = GetLinearDepth(uv);

    if (GBView() > 0 && GBView() != 8) return GBufferDebug(uv, centerDepth);
    if (CascadeDebugMode == 2) return float4(DebugProbes(uv, original), 1.0);
    if (DebugView == 5) return float4(tex2Dlod(sRad, float4(uv, 0, 0)).rgb * DebugGain, 1.0);
    if (DebugView == 4) return float4(GeoFullAt(uv).xyz * 0.5 + 0.5, 1.0);
    if (DebugView == 6) return float4(centerDepth.xxx, 1.0);
    if (DebugView == 7)
    {
        float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
        float cap = ObjectThickness * g.z;
        float th = min(g.w, cap);
        float red = (g.z < SkyDepthThreshold) ? 1.0 - th / max(cap, 1e-6) : 0.0;
        return float4(original * 0.3 + float3(red, 0, 0), 1.0);
    }
    if (DebugView == 8) return float4(tex2Dlod(sRawLin, float4(uv, 0, 0)).rgb * DebugGain, 1.0);
    if (DebugView == 11)
    {
        // Emitters: grey = the light rays actually pick up from each surface (x Debug Gain), orange = the pixels treated as light
        // sources (same smoothstep as the Prep pass, from the surface's pre-filtered brightness), black = nothing sampled (sky, too dark).
        float4 rd = tex2Dlod(sRad, float4(uv, 0, 0));
        float range = max(EmitterThreshold / EmitterSensitivity, 0.01);
        float em = (centerDepth < SkyDepthThreshold) ? smoothstep(EmitterThreshold, EmitterThreshold + range * 0.5, rd.a) : 0.0;
        float3 sampled = dot(rd.rgb, LUMA).xxx * DebugGain;
        float3 emitterCol = float3(1.0, 0.45, 0.0) * max(dot(sampled, float3(0.3333, 0.3333, 0.3333)), 0.35);
        return float4(lerp(sampled, emitterCol, em), 1.0);
    }

    float3 gi = float3(0, 0, 0);
    float contactF = 1.0;
    if (centerDepth < SkyDepthThreshold && SceneHasDepth())   // a flat picture (a menu, a map) is left as it is
    {
        float lumW;
        gi = Finite(UpsampleGI(uv, max(centerDepth, 1e-4), lumW));
        gi = ContactResolve(uv, max(centerDepth, 1e-4), raw, gi, lumW, contactF);
    }

    if (DebugView == 9) return float4((contactF * 0.5).xxx, 1.0);
    if (DebugView == 10)
    {
        float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
        return float4(fl.xy / 16.0 * 0.5 + 0.5, saturate(fl.z * 10.0), 1.0);
    }
    if (DebugView == 12)
    {
        // The picture dimmed, with a scale of 30 to 150 degrees across the top: white = the estimate, blue = the slider, a green
        // bar = this frame measured the field of view (brighter = further from the estimate).
        float4 st = CamStateAt(0);
        float fovE = degrees(2.0 * atan(st.x)), fovS = clamp(FieldOfView, 30.0, 150.0);
        float3 c = original * 0.35;
        if (uv.y < 0.04)
        {
            float deg = lerp(30.0, 150.0, uv.x);
            float tick = (frac(deg / 10.0 + 0.5 * ReShade::PixelSize.x * 1200.0 / 10.0) < ReShade::PixelSize.x * 1200.0 / 10.0) ? 0.25 : 0.1;
            c = float3(tick, tick, tick) + float3(0, (st.z != 0.0) ? 0.3 + 0.2 * saturate(abs(st.z) / 3.0) : 0.0, 0);
            if (abs(deg - fovS) < 0.25) c = float3(0.2, 0.4, 1.0);
            if (abs(deg - fovE) < 0.25) c = float3(1, 1, 1);
        }
        return float4(c, 1.0);
    }

    if (GBView() == 8) return float4(gi * DebugGain, 1.0);
    if (CascadeDebugLevel > 0) return float4(gi * DebugGain, 1.0);
    if (DebugView == 1 || DebugView == 2) return float4(gi * DebugGain, 1.0);
    if (DebugView == 3) return float4(tex2Dlod(sRaw, float4(uv, 0, 0)).aaa, 1.0);

    if (centerDepth >= SkyDepthThreshold)   // sky: no GI
        return float4(WorkToOut(TMDitherApply(original, pos.xy)), 1.0);

    float3 added = gi * Intensity;

    // The Occlusion on the game's own image (Occlusion Amount above 0 only): the base is darkened by the clamped factor at 65% strength and
    // the GI is added on top of the darkened base. At 0 or below the base is left exactly as it is.
    float3 base = original;
    if (OcclusionAmount > 0.0)
        base *= lerp(1.0, saturate(contactF), 0.65);

    // Added light, soft-limited against the headroom left above the pixel so very bright GI approaches white smoothly instead of
    // clipping. Only the GI term is compressed, by one factor for all three channels (from its largest channel against the largest
    // headroom), so a warm or coloured highlight keeps its hue as it rolls off instead of washing out towards pale yellow.
    float3 posPart = max(added, 0.0);
    float3 negPart = min(added, 0.0);
    float3 room = WorkPeak() - base;
    float headroom = max(max(room.r, max(room.g, room.b)), HeadroomFloor);
    float addedMax = max(posPart.r, max(posPart.g, posPart.b));
    float rolloff = (addedMax > 1.0e-6) ? headroom * (1.0 - exp(-addedMax / headroom)) / addedMax : 1.0;
    added = lerp(posPart, posPart * rolloff, GIHeadroomRolloff) + negPart;

    return float4(WorkToOut(TMDitherApply(base + added, pos.xy)), 1.0);
}


//! Composite
// Debug: Cascade Probes. Every probe of cascades 1 to CRCGI_CASCADES (or the one Show Single Cascade picks) where its probe table
// placed it this frame (after the solid-surface search and the far-cascade jitter), drawn over the dimmed picture.
float3 DebugProbes(float2 uv, float3 picture)
{
    static const float3 PROBE_COL[8] = { float3(1, 1, 1), float3(0, 0.9, 1), float3(0.2, 1, 0.2), float3(1, 0.9, 0.1),
                                         float3(1, 0.2, 1), float3(0.3, 0.45, 1), float3(1, 0.55, 0.4), float3(0.6, 0.4, 0.2) };
    float3 col = picture * 0.3;
    float2 sz = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    [loop]
    for (int L = CRCGI_CASCADES - 1; L >= 0; L--)             // coarse first, so the nearest cascade's small dots stay on top
    {
        if (CascadeDebugLevel == 0 || L == CascadeDebugLevel - 1)
        {
            int N = CascadeTile(L);
            float radius = clamp(ProbeSpacing(L) * RC_DIV * 0.12, 1.5, 7.0);   // full-resolution pixels
            int2 i0 = int2(floor(uv * RC_GRID / float(N)));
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

// Light as the debug views show it: on black it is just the light, on white (Debug Albedo) a place without light stays white and the
// light tints it with its own colour.
float3 DebugLight(float3 light)
{
    float3 c = saturate(LightToWork(max(light, 0.0) * DebugGain));
    if (DebugAlbedo == 0)
        return LightToWork(light * DebugGain);
    float most = max(c.r, max(c.g, c.b));
    return lerp(float3(1, 1, 1), c / max(most, 1.0e-4), most);
}

// Light added to a pixel the way a display-referred picture takes it. The game's tone curve flattens toward white: the same light that
// lifts a dark wall by a tenth barely moves a bright one. With u = 1 - out / peak the room left below white, the curve's slope is taken as
//   d out / d light = u^s,   s = Added Light Response,
// which is a plain sum for s = 0, the exponential film curve (out = 1 - exp(-x)) for s = 1 and Reinhard (x / (1 + x)) for s = 2, all from
// the pixel's own brightness on. Solved for the whole step:
//   u' = (u^(1-s) - (1-s) a)^(1/(1-s)),   u' = u exp(-a) at s = 1       (a = added light / peak)
// The largest channel of the light sets one factor for all three, so its colour stays; u starts from the pixel's brightness in the
// light's own colour. A channel that is nearly full already is rounded off below the peak instead of clipping.
float3 DisplayResponse(float3 base, float3 light, float peak)
{
    float a = max(light.r, max(light.g, light.b)) / peak;
    if (a <= 1.0e-6 || LightResponse <= 0.0)
        return light;
    float b = dot(base, light) / (max(light.r + light.g + light.b, 1.0e-7) * peak);
    float u = max(1.0 - b, HeadroomFloor);
    float e = 1.0 - LightResponse;
    float left = (abs(e) < 1.0e-3) ? u * exp(-a) : pow(max(pow(u, e) - e * a, 0.0), 1.0 / e);
    float3 add = light * min((u - left) / a, 1.0);
    float3 room = max(peak - base, HeadroomFloor * peak);
    float3 fill = add / room;
    fill *= fill;
    return add / sqrt(sqrt(1.0 + fill * fill));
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
    if (DbgView() == 4) return float4(GeoFullAt(uv).xyz * 0.5 + 0.5, 1.0);
    if (DbgView() == 6) return float4(centerDepth.xxx, 1.0);
    if (DbgView() == 7)
    {
        float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
        float cap = ObjectThickness * g.z;
        float th = min(g.w, cap);
        float red = (g.z < SkyDepthThreshold) ? 1.0 - th / max(cap, 1e-6) : 0.0;
        return float4(original * 0.3 + float3(red, 0, 0), 1.0);
    }
    if (DbgView() == 8) return float4(DebugLight(tex2Dlod(sRawLin, float4(uv, 0, 0)).rgb), 1.0);
    if (DbgView() == 13)
    {
        // CTAO Attenuation: what takes occlusion away here, and how much of it.
        float3 c = original * 0.25;
        if (centerDepth < SkyDepthThreshold)
        {
            float3 weak = lerp(float3(0.1, 0.25, 1.0), float3(0, 0, 0), GetOcclusionDistanceFade(centerDepth));
            if (ContactFlatAt(uv))
                c = c * 0.3 + 0.12;
            else
            {
                float z = max(centerDepth, 1e-4);
                weak += float3(1.0, 0.5, 0.0) * ContactEmitter(uv) + float3(0.0, 0.8, 0.9) * saturate(GeoFullAtZ(uv, z).w * ContactThinRejection);
            }
            c = lerp(c, weak, 0.75 * saturate(max(weak.r, max(weak.g, weak.b))));
        }
        return float4(c, 1.0);
    }
    if (DbgView() == 11)
    {
        // Emitters: grey = the light rays actually pick up from each surface (x Debug Gain), orange = the pixels treated as light
        // sources (same smoothstep as the Prep pass, from the surface's pre-filtered brightness), black = nothing sampled (sky, too dark).
        float4 rd = tex2Dlod(sRad, float4(uv, 0, 0));
        float em = (centerDepth < SkyDepthThreshold) ? EmitterFactor(rd.a) : 0.0;
        float3 sampled = LumToWork(dot(rd.rgb, LUMA) * DebugGain).xxx;
        float3 emitterCol = float3(1.0, 0.45, 0.0) * max(dot(sampled, float3(0.3333, 0.3333, 0.3333)), 0.35);
        return float4(lerp(sampled, emitterCol, em), 1.0);
    }

    float3 gi = float3(0, 0, 0);
    float contactF = 1.0;
    if (centerDepth < SkyDepthThreshold && SceneHasDepth())   // a flat picture (a menu, a map) is left as it is
    {
        float lumW;
        float z = max(centerDepth, 1e-4);
        float4 geo = GeoFullAtZ(uv, z);                       // this pixel's normal and thin mark, for both
        gi = Finite(UpsampleGI(uv, z, geo.xyz, lumW));
        gi = ContactResolve(uv, z, raw, gi, lumW, geo.w, contactF);
    }

    if (DbgView() == 9) return float4((contactF * 0.5).xxx, 1.0);
    if (DbgView() == 10)
    {
        float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
        return float4(fl.xy / 16.0 * 0.5 + 0.5, saturate(fl.z * 10.0), 1.0);
    }
    if (DbgView() == 12)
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

    if (GBView() == 8) return float4(DebugLight(gi), 1.0);
    if (CascadeDebugLevel > 0) return float4((CascadeDebugMode == 1) ? (1.0 - tex2Dlod(sRaw, float4(uv, 0, 0)).a).xxx : DebugLight(gi), 1.0);
    if (DbgView() == 1 || DbgView() == 2) return float4(DebugLight(gi), 1.0);
    if (DbgView() == 3) return float4(tex2Dlod(sRaw, float4(uv, 0, 0)).aaa, 1.0);

    if (centerDepth >= SkyDepthThreshold)   // sky: no GI
        return float4(WorkToOut(TMDitherApply(original, pos.xy)), 1.0);

    float3 added = gi * Intensity;

    // The Occlusion on the game's own image (Occlusion Amount above 0 only): the base is darkened by the clamped factor at 65% strength and
    // the GI is added on top of the darkened base. At 0 or below the base is left exactly as it is.
    float3 base = original;
    if (OcclusionAmount > 0.0)
        base *= lerp(1.0, saturate(contactF), 0.65);
    base = WorkToLight(base);

    // Added light through the display's response (Added Light Response). Highlight Rolloff is the older limit, for a plain sum: it eases the
    // added light toward the headroom left above the pixel, by one factor for all three channels. The response does that job already, so
    // the rolloff fades out as the response comes in, and nothing is compressed twice.
    float peak = WorkToLight(WorkPeak().xxx).x;
    float3 posPart = DisplayResponse(base, max(added, 0.0), peak);
    float3 negPart = min(added, 0.0);
    float3 room = peak - base;
    float headroom = max(max(room.r, max(room.g, room.b)), HeadroomFloor);
    float addedMax = max(posPart.r, max(posPart.g, posPart.b));
    float rolloff = (addedMax > 1.0e-6) ? headroom * (1.0 - exp(-addedMax / headroom)) / addedMax : 1.0;
    added = lerp(posPart, posPart * rolloff, GIHeadroomRolloff * (1.0 - saturate(LightResponse))) + negPart;

    return float4(WorkToOut(TMDitherApply(LightToWork(base + added), pos.xy)), 1.0);
}


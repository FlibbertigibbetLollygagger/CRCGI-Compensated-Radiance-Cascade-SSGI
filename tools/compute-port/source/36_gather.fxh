//! Gather
// Per cascade-0 probe: average of its cells, computed once per probe so the gather does not repeat it for every
// pixel and neighbouring probe.
void PS_ProbeAvg0(float4 pos : SV_Position, float2 uv : TexCoord, out float4 avgA : SV_Target0, out float4 avgB : SV_Target1)
{
    if (!GIPassOn())
        discard;
    int2 idx = clamp(int2(floor(uv * P0_SIZE)), int2(0, 0), int2(RC_P0_W - 1, RC_P0_H - 1));
    bool skyOn = ProcessSkyColor && DebugView != 2 && GBView() != 8;

    float3 nQ = float3(0, 0, -1);
    float3 T = float3(1, 0, 0);
    float3 B = float3(0, 1, 0);
    if (skyOn)
    {
        nQ = OctDecode(tex2Dlod(sGeoN, float4(FetchPTG(0, idx).xy, 0, 0)).xy);   // the probe's own normal
        BuildFrame(nQ, T, B);
    }

    float3 pr = float3(0, 0, 0);
    float pv = 0.0;     // transmittance
    float ps = 0.0;
    float3 psc = float3(0, 0, 0);
    bool mapOn = skyOn && SkyMapOn;
    float3 tint = tex2Dlod(sSkyA, float4(0.5, 0.5, 0, 0)).rgb;
    [unroll]
    for (int k = 0; k < CRCGI_BASE_TILE * CRCGI_BASE_TILE; k++)
    {
        int2 cell = int2(k % CRCGI_BASE_TILE, k / CRCGI_BASE_TILE);
        int2 tcell = idx * CRCGI_BASE_TILE + cell;
        float4 v = FetchC0(tcell);
        pr += v.rgb;
        pv += v.a;
        if (skyOn)
        {
            float3 Dk = DirFromXi((float2(cell) + 0.5) / float(CRCGI_BASE_TILE), nQ, T, B);
            float sw = v.a * SkyDirWeight(Dk);
            ps += sw;
            if (mapOn && sw > 0.0)
                psc += sw * SkyDirectionalTint(Dk, tint);   // the sky where this direction points
        }
    }
    float inv = 1.0 / float(CRCGI_BASE_TILE * CRCGI_BASE_TILE);
    avgA = float4(pr * inv, pv * inv);
    avgB = float4(ps * inv, psc * inv);
}

float4 PS_Gather(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIPassOn())
        discard;
    float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
    float3 n = OctDecode(g.xy);
    float depth = g.z;

    float fade = GetDistanceFade(depth);
    if (depth >= SkyDepthThreshold || fade <= 0.001)
        return float4(0, 0, 0, 1);

    float2 tc = uv * RC_SIZE;   // continuous texel coords
    if (CascadeDebugLevel > 0)
        return DebugCascade(CascadeDebugLevel - 1, tc);

    // Cascade-0 probes sit at tile*i + tile/2. Tent weights over a 2x2 (bilinear) or 4x4 probe
    // neighbourhood, always edge-aware.
    float2 gp = (tc - 0.5 * float(CRCGI_BASE_TILE)) / float(CRCGI_BASE_TILE);
    int2 i0 = int2(floor(gp));
    float2 f = gp - float2(i0);
    int2 maxProbe = int2(RC_TEX_W / CRCGI_BASE_TILE - 1, RC_TEX_H / CRCGI_BASE_TILE - 1);
    int span = (GatherSmoothing > 0.001) ? 4 : 2;
    int start = (span == 4) ? -1 : 0;
    float tentR = 1.0 + GatherSmoothing;
    float2 th = TanHalf();                         // once, not per probe tap (ProbeWeight)
    float foot = TexelSizeT(depth, th) * float(CRCGI_BASE_TILE);
    bool skyOn = ProcessSkyColor && DebugView != 2 && GBView() != 8;

    float3 rad = float3(0, 0, 0);
    float visBin = 0.0;
    float visSky = 0.0;
    float3 visSkyCol = float3(0, 0, 0);
    float ws = 0.0;

    [loop]
    for (int jy = 0; jy < 4; jy++)
    {
        if (jy >= span)
            break;
        [loop]
        for (int jx = 0; jx < 4; jx++)
        {
            if (jx >= span)
                break;

            int2 o = int2(start + jx, start + jy);
            float2 tent = saturate(1.0 - abs(float2(o) - f) / tentR);
            float wb = tent.x * tent.y;
            if (wb <= 0.0)
                continue;

            int2 idx = clamp(i0 + o, int2(0, 0), maxProbe);
            float4 tG = FetchPTG(0, idx);                                   // where the probe sits (probe table): uv, depth
            float4 gP = float4(tex2Dlod(sGeoN, float4(tG.xy, 0, 0)).xy, tG.z, 0.0);
            float w = wb * (ProbeWeight(n, depth, uv, gP, tG.xy, ProbeDepthSharpness, foot, th) + 1e-5);

            float2 puv = (float2(idx) + 0.5) / P0_SIZE;
            float4 pa = tex2Dlod(sP0A, float4(puv, 0, 0));
            rad += pa.rgb * w;
            visBin += pa.a * w;
            if (skyOn)
            {
                float4 pb = tex2Dlod(sP0B, float4(puv, 0, 0));
                visSky += pb.r * w;
                visSkyCol += pb.gba * w;
            }
            ws += w;
        }
    }
    ws = max(ws, 1e-12);
    rad /= ws;
    visBin /= ws;
    visSky /= ws;
    visSkyCol /= ws;

    // The gathered light stays physical here: the bounce shaping (saturation, colour filters, curve, dark area boost) is applied
    // after the denoise, to what is shown only. The temporal history and every feedback path (multibounce, relit pickup) read the
    // unshaped light, so a saturation boost can never compound from frame to frame.
    float3 gi = rad;

    // ---- sky ambient, gated by cascade visibility ----
    if (skyOn && SkyColorInfluence > 0.0)
    {
        float3 skyTint = tex2Dlod(sSkyA, float4(0.5, 0.5, 0, 0)).rgb;
        if (SkyMapOn && visSky > 1.0e-5)
            skyTint = Clean(visSkyCol / visSky);   // average sky colour over this pixel's open directions
        float sv = pow(max(saturate(visSky / max(SkyVisibilityNorm, 1e-4)), 1e-6), SkyOcclusionContrast);
        float edge = saturate(min(min(uv.x, uv.y), min(1.0 - uv.x, 1.0 - uv.y)) / max(SkyEdgeFade, 1e-4));
        gi += skyTint * SkyColorInfluence * sv * edge;
    }

    return float4(Finite(gi * fade), visBin);
}


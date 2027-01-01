//! Gather
// Burley diffuse (Disney's principled model, 2012), relative to Lambert (which is 1), for the light of one probe cell:
//   f = (1 + (F90 - 1) (1 - NoL)^5) (1 + (F90 - 1) (1 - NoV)^5),   F90 = 0.5 + 2 LoH^2 roughness.
// A cell is a quarter of the hemisphere, not one direction, and the direction at its middle (NoL = 0.87) has no grazing light at all,
// (1 - NoL)^5 = 0.00004: taken there, the light side of the model vanished. Its cosine-weighted mean over the cell is 1/21 (all four cells
// cover the same angles to the normal). Divided so a surface seen head-on reflects as much in total as with Lambert (mean LoH^2 = 5/6).
// Rough surfaces get brighter toward grazing views, most where the light comes from behind the camera, smooth ones darker.
rc_float BurleyDiffuse(rc_float fv5, rc_float LoH, rc_float rough)
{
    const rc_float one = rc_float(1.0), fl5 = rc_float(0.047619);
    rc_float g90 = rc_float(2.0) * LoH * LoH * rough - rc_float(0.5);
    return (one + g90 * fl5) * (one + g90 * fv5) * rcp(rc_float(0.9762) + rc_float(0.07937) * rough);
}

// The roughness of the surface under a probe, from Diffuse Roughness and what the picture and the depth show of it (Roughness From
// Detail). The picture holds no roughness, so this is an estimate from two things that go with it:
//  - relief finer than the probe, which scatters like roughness: the spread of the normals around it widens the lobe,
//    alpha^2 + 2 variance (Kaplanyan 2016, Tokuyoshi and Kaplanyan 2019), alpha = roughness^2;
//  - fine grain in the picture on one surface (stone, soil, bark, cloth) against none (paint, metal, polished floors).
float SurfaceRoughness(float2 uv, float3 n)
{
    if (RoughnessDetail <= 0.0)
        return DiffuseRoughness;
    float z = tex2Dlod(sGeoN, float4(uv, 0, 0)).z;
    float l0 = tex2Dlod(sLuma, float4(uv, 0, 0)).r;
    float3 nSum = n;
    float ws = 1.0;
    float4 lv = 0.0, wv = 0.0;               // the four neighbours: -x, +x, -y, +y
    [unroll]
    for (int i = 0; i < 4; i++)
    {
        float2 u = uv + ((i < 2) ? float2(float(2 * i - 1), 0.0) : float2(0.0, float(2 * i - 5))) / RC_SIZE;
        float4 g = tex2Dlod(sGeoN, float4(u, 0, 0));
        float l = tex2Dlod(sLuma, float4(u, 0, 0)).r;
        float w = saturate(1.0 - 20.0 * RelDepth(g.z, z));
        nSum += OctDecode(g.xy) * w;
        lv[i] = l;
        wv[i] = w;
        ws += w;
    }
    float spread = 1.0 - saturate(length(nSum) / ws);
    // Grain is what bends along both axes (second differences): a shadow edge bends along one only and a lighting gradient along
    // none, so neither reads as a rough material.
    float2 bend = float2(abs(lv.x + lv.y - 2.0 * l0) / (lv.x + lv.y + 2.0 * l0 + 0.08), abs(lv.z + lv.w - 2.0 * l0) / (lv.z + lv.w + 2.0 * l0 + 0.08));
    float grain = 2.0 * min(bend.x * min(wv.x, wv.y), bend.y * min(wv.z, wv.w));
    float seen = DiffuseRoughness * lerp(0.6, 1.4, saturate(grain * 8.0));
    seen = sqrt(sqrt(seen * seen * seen * seen + min(4.0 * spread, 0.36)));
    return lerp(DiffuseRoughness, saturate(seen), RoughnessDetail);
}

// Per cascade-0 probe: average of its cells, computed once per probe so the gather does not repeat it for every
// pixel and neighbouring probe.
void PS_ProbeAvg0(float4 pos : SV_Position, float2 uv : TexCoord, out float4 avgA : SV_Target0, out float4 avgB : SV_Target1)
{
    if (!GIPassOn())
        discard;
    int2 idx = clamp(int2(floor(uv * P0_SIZE)), int2(0, 0), int2(RC_P0_W - 1, RC_P0_H - 1));
    bool skyOn = ProcessSkyColor && DbgView() != 2 && GBView() != 8;

    float3 nQ = float3(0, 0, -1);
    float3 T = float3(1, 0, 0);
    float3 B = float3(0, 1, 0);
    float3 V = float3(0, 0, -1);
    bool burley = DiffuseModel == 1;
    float rough = 0.0, fv5 = 0.0;
    if (skyOn || burley)
    {
        float4 g0 = FetchPTG(0, idx);
        nQ = OctDecode(tex2Dlod(sGeoN, float4(g0.xy, 0, 0)).xy);   // the probe's own normal
        BuildFrame(nQ, T, B);
        V = -normalize(ViewPos(g0.xy, 1.0));
        if (burley)
        {
            rough = SurfaceRoughness(g0.xy, nQ);
            fv5 = pow(1.0 - saturate(dot(nQ, V)), 5.0);
        }
    }

    float3 pr = float3(0, 0, 0);
    float pv = 0.0;     // transmittance
    float ps = 0.0;
    float3 psc = float3(0, 0, 0);
    float pf = 0.0;     // what ps would be with nothing in the way
    bool mapOn = skyOn && SkyMapOn;
    float3 tint = tex2Dlod(sSkyA, float4(0.5, 0.5, 0, 0)).rgb;
    // Burley: a broad highlight lobe about the mirrored view, from the same cells.
    float3 R = 2.0 * dot(nQ, V) * nQ - V;
    float3 glint = float3(0, 0, 0);
    float glintW = 0.0;
    [unroll]
    for (int k = 0; k < RC_BASE_TILE * RC_BASE_TILE; k++)
    {
        int2 cell = int2(k % RC_BASE_TILE, k / RC_BASE_TILE);
        int2 tcell = idx * RC_BASE_TILE + cell;
        float4 v = FetchC0(tcell);
        pv += v.a;
        float3 Dk = float3(0, 0, -1);
        float fd = 1.0;
        if (skyOn || burley)
            Dk = DirFromXi((float2(cell) + 0.5) / float(RC_BASE_TILE), nQ, T, B);
        if (burley)
            fd = BurleyDiffuse(rc_float(fv5), rc_float(saturate(dot(Dk, normalize(Dk + V)))), rc_float(rough));
        pr += v.rgb * fd;
        if (burley)
        {
            float gw = pow(max(dot(Dk, R), 1.0e-3), lerp(8.0, 2.0, rough));
            glint += v.rgb * gw;
            glintW += gw;
        }
        if (skyOn)
        {
            float sw = v.a * SkyDirWeight(Dk) * fd;
            ps += sw;
            pf += SkyDirWeight(Dk) * fd;
            if (mapOn && sw > 0.0)
                psc += sw * SkyDirectionalTint(Dk, tint);   // the sky where this direction points
        }
    }
    if (skyOn && ps > 1.0e-5)
    {
        // The sky a place is open to: what the merged cascades found (big overhangs, hallways), and at most what the occlusion's broad
        // stage found open right above it (eaves and ledges finer than the probes). Merge Sky Occlusion Tolerance is the
        // covered share that does not count yet.
        float open = 1.0;
        if (OcclusionOn() && BroadRangeTexels > 0.0 && BroadStrength > 0.0)
        {
            float2 puv = FetchPTG(0, idx).xy;                // the occlusion has already run for this frame
            open = 0.0;
            [unroll]
            for (int q = 0; q < 4; q++)              // the occlusion's directions turn from texel to texel: a 4 x 4 average
                open += 0.25 * tex2Dlod(sContactSky, float4(puv + (float2(q % 2, q / 2) * 2.0 - 1.0) / CT_SIZE, 0, 0)).r;
        }
        float seen = min(ps / max(pf, 1.0e-5), open);
        float keep = saturate(seen / max(1.0 - MergeSkyTolerance, 0.01)) * pf / ps;
        ps *= keep;
        psc *= keep;
    }
    float inv = 1.0 / float(RC_BASE_TILE * RC_BASE_TILE);
    float3 lit = pr * inv;
    // A blend, not an addition: the lobe takes the place of part of the diffuse light (at most a quarter, on a smooth surface).
    if (burley && glintW > 1.0e-5)
        lit = lerp(lit, glint / glintW, 0.25 * saturate(1.0 - rough));
    avgA = float4(lit, pv * inv);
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

    float2 tc = uv * RC_GRID;   // continuous probe grid texel coords
    if (CascadeDebugLevel > 0)
        return DebugCascade(CascadeDebugLevel - 1, tc);

    // Cascade-0 probes sit at tile*i + tile/2. Tent weights over a 2x2 (bilinear) or 4x4 probe
    // neighbourhood, always edge-aware.
    float2 gp = (tc - 0.5 * float(RC_BASE_TILE)) / float(RC_BASE_TILE);
    int2 i0 = int2(floor(gp));
    float2 f = gp - float2(i0);
    int2 maxProbe = int2(RC_TEX_W / RC_BASE_TILE - 1, RC_TEX_H / RC_BASE_TILE - 1);
    int span = (GatherSmoothing > 0.001) ? 4 : 2;
    int start = (span == 4) ? -1 : 0;
    float tentR = 1.0 + GatherSmoothing;
    float2 th = TanHalf();                         // once, not per probe tap (ProbeWeight)
    float foot = TexelSizeT(depth, th) * ProbeSpacing(0);
    bool skyOn = ProcessSkyColor && DbgView() != 2 && GBView() != 8;

    float4 rad4 = float4(0, 0, 0, 0);                    // light and transmittance
    float4 sky4 = float4(0, 0, 0, 0);                    // sky-weighted transmittance and sky colour
    float ws = 0.0;
    float fill = InterpolationAmount(0);                 // Interpolation of the nearest cascade (InterpolationGap)
    float4 even = float4(0, 0, 0, 0);
    float2 lums = float2(0.0, 0.0);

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
            float same = ProbeWeight(n, depth, uv, gP, tG.xy, ProbeDepthSharpness, foot, th) + 1e-5;
            float w = wb * same;

            float2 puv = (float2(idx) + 0.5) / P0_SIZE;
            float4 a0 = tex2Dlod(sP0A, float4(puv, 0, 0));
            rad4 += a0 * w;
            if (fill > 0.0)
            {
                float we = same * saturate(2.0 * wb);           // fades out at the border of the neighbourhood (FillGaps)
                float l = dot(a0.rgb, LUMA);
                even += float4(a0.rgb, 1.0) * we;
                lums += float2(l, l * l) * we;
            }
            if (skyOn)
                sky4 += tex2Dlod(sP0B, float4(puv, 0, 0)) * w;
            ws += w;
        }
    }
    ws = max(ws, 1e-12);
    float3 rad = rad4.rgb / ws;
    if (fill > 0.0)
        rad = lerp(rad, even.rgb / max(even.a, 1.0e-6), InterpolationGap(lums.x / max(even.a, 1.0e-6), lums.y / max(even.a, 1.0e-6), fill));
    float visBin = rad4.a / ws;
    float visSky = sky4.r / ws;
    float3 visSkyCol = sky4.gba / ws;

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
        gi += skyTint * (SkyColorInfluence * sv * edge);        // linear light, like everything it is added to
    }

    return float4(Finite(gi * fade), visBin);
}


// Upsample to full resolution: each pixel takes light from the low-res texels on its own surface.
// The receiver normal comes from the tap closest in depth; a thin feature matching none of the
// taps takes that tap's value instead of a blend of other surfaces.
// ----------------------------------------------------------------------------

// Also returns, with the same weights, the local surface brightness (lumW, the cascade-resolution box average of the image, for
// Surface Albedo Response; Den.a carries it, so one fetch serves both).
float3 UpsampleGI(float2 uv, float z, out float lumW)
{
    lumW = 0.5;
    if (!GIOn())
        return float3(0, 0, 0);                    // GI off: its buffers are not written
    if (UpsampleMode == 2)
    {
        float4 d = tex2Dlod(sDenLin, float4(uv, 0, 0));
        lumW = d.a;
        return d.rgb;
    }

    float2 h = uv * RC_SIZE - 0.5;
    int2 i0 = int2(floor(h));
    float2 f = h - float2(i0);

    float4 gt[4];
    float2 tuv[4];
    float bestDz = 1e9;
    int best = 0;
    float2 bestN = float2(0, 0);
    [unroll]
    for (int j = 0; j < 4; j++)
    {
        int2 idx = clamp(i0 + int2(j % 2, j / 2), int2(0, 0), RC_MAX_TEXEL);
        tuv[j] = (float2(idx) + 0.5) / RC_SIZE;
        gt[j] = tex2Dlod(sGeoN, float4(tuv[j], 0, 0));
        float dz = abs(gt[j].z - z);
        if (dz < bestDz)
        {
            bestDz = dz;
            best = j;
            bestN = gt[j].xy;
        }
    }

    // The receiver normal is the full-resolution normal of this very pixel (GeoFull: a robust 3 x 3 fit, or the game's), not the
    // normal of the nearest low-res texel, so the plane test follows the real surface at edges.
    float3 N = GeoFullAtZ(uv, z).xyz;
    float2 th = TanHalf();
    float3 P = ViewPosT(uv, z, th);
    float foot = max(TexelSize(z), 1e-6);
    rc_float4 acc = rc_float4(0, 0, 0, 0);
    float4 nearest = float4(0, 0, 0, 0);
    float ws = 0.0;
    [unroll]
    for (int k = 0; k < 4; k++)
    {
        float2 bw = lerp(1.0 - f, f, float2(k % 2, k / 2));
        float depthTerm;
        if (UpsampleMode == 0)
        {
            float d = dot(ViewPosT(tuv[k], gt[k].z, th) - P, N) / foot;
            depthTerm = exp(-d * d * UpsampleDepthSharpness);
        }
        else
            depthTerm = exp(-RelDepth(gt[k].z, z) * 24.0 * UpsampleDepthSharpness);
        if (gt[k].z >= SkyDepthThreshold)
            depthTerm = 0.0;
        float w = bw.x * bw.y * depthTerm * PowN(saturate(dot(N, OctDecode(gt[k].xy)) * 0.75 + 0.25), UpsampleNormalPower);
        float4 v = tex2Dlod(sDen, float4(tuv[k], 0, 0));
        acc += rc_float4(v * w);
        ws += w;
        if (k == best)
            nearest = v;
    }
    float4 res = (ws > 1e-4) ? float4(acc) / ws : nearest;
    lumW = res.a;
    return res.rgb;
}

// The filtered contact transmittance at a full-resolution pixel of depth z (x), and its surround (y). Below full resolution: the 4
// nearest contact texels, weighted bilinearly and by how well their depth matches, so a pixel never takes the occlusion of a surface in
// front of or behind it.
float2 ContactSample(float2 u, float z)
{
#if CT_DIV > 1
    float2 h = u * CT_SIZE - 0.5;
    int2 i0 = int2(floor(h));
    float2 f = h - float2(i0);
    float2 sum = float2(0, 0);
    float ws = 0.0;
    [unroll]
    for (int k = 0; k < 4; k++)
    {
        int2 idx = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), int2(CT_W - 1, CT_H - 1));
        float4 t = tex2Dlod(sContactT2, float4((float2(idx) + 0.5) / CT_SIZE, 0, 0));
        float2 bw = lerp(1.0 - f, f, float2(k % 2, k / 2));
        float dz = abs(t.g - z) / max(z, 1.0e-5);
        float w = bw.x * bw.y * (1.0 - smoothstep(0.01, 0.04, dz));
        sum += t.rb * w;
        ws += w;
    }
    return ws > 1.0e-5 ? sum / ws : float2(1, 1);
#else
    return tex2Dlod(sContactT2, float4(u, 0, 0)).rb;
#endif
}

// The Occlusion, merged into the GI and returned as the factor contactF (below 1 = darker).
// The local visibility T_c is the filtered two-stage bitmask, upsampled on depth (each pixel takes the contact texels on its own
// surface). It is compared with the same quantity around the pixel (on a ring of radius Occlusion Surround Range on the same surface,
// built once per contact texel by the blur pass), three quarters open air for the darkening side (half for the bounce side), so only
// places more enclosed than their surroundings change: contactF = (T_c / T_ref) ^ (2 x Occlusion Amount).
// The albedo response compares the pixel's brightness with the surface's local mean (the cascade-resolution box average, upsampled
// with the GI's own weights).
float3 ContactResolve(float2 uv, float z, float3 raw, float3 gi, float lumW, out float contactF)
{
    contactF = 1.0;
    if (OcclusionAmount == 0.0 && AlbedoResponse <= 0.0)
        return gi;
    float occlusionFade = GetOcclusionDistanceFade(z);
    if (OcclusionAmount != 0.0 && occlusionFade > 0.001)
    {
        float4 gf = GeoFullAtZ(uv, z);                   // this pixel's thin mark
        float2 cs = ContactSample(uv, z);                // filtered visibility, and the surround built by the Occlusion filter
        float Tc = cs.x;
        float TcW = cs.y;
        float Tref = max(lerp(TcW, 1.0, (OcclusionAmount > 0.0) ? 0.75 : 0.5), 0.25);
        float ratio = clamp(Tc / Tref, 0.0, 1.15);
        float contrast = 2.0 * OcclusionAmount;
        if (contrast > 1.0 && ratio < 1.0)
            contrast = 1.0 + (contrast - 1.0) * smoothstep(0.0, 0.2, 1.0 - ratio);
        contactF = lerp(1.0, clamp(pow(max(ratio, 0.05), contrast), 0.0, 3.0), occlusionFade * (1.0 - gf.w));
    }

    float3 albedoF = float3(1, 1, 1);
    if (AlbedoResponse > 0.0)
    {
        float lumC = dot(raw, LUMA);
        float lr = clamp(lumC / max(lumW, 0.02), 0.2, 2.5);
        float3 chroma = clamp(raw / max(lumC, 1.0e-3), 0.0, 3.0);
        float3 resp = lr * lerp(float3(1, 1, 1), chroma, 0.5);
        albedoF = lerp(float3(1, 1, 1), resp, AlbedoResponse);
    }
    return gi * contactF * albedoF;
}

// Debug: Normals / Canvas View (everything except Off-Screen Light Only, which runs the whole pipeline).
float3 DebugNormalColor(float3 n) { return n * 0.5 + 0.5; }

float4 GBufferDebug(float2 uv, float depth)
{
    if (GBView() == 7)
    {
#if CRCGI_CANVAS_MARGIN > 0
        float4 cv = tex2Dlod(sCanvas, float4(uv, 0, 0));
        float3 col = (tex2Dlod(sCanvasZ, float4(uv, 0, 0)).r <= 0.0) ? float3(0.0, 0.0, 0.12) : cv.rgb * DebugGain;
        float2 lo = CANVAS_M / (1.0 + 2.0 * CANVAS_M), hi = (1.0 + CANVAS_M) / (1.0 + 2.0 * CANVAS_M);
        float2 px = 2.0 * ReShade::PixelSize;
        bool inside = all(uv >= lo - px) && all(uv <= hi + px);
        bool core = all(uv >= lo + px) && all(uv <= hi - px);
        return float4((inside && !core) ? float3(1, 0.85, 0) : col, 1.0);
#else
        return float4(0.3, 0, 0.3, 1.0);   // CRCGI_CANVAS_MARGIN is 0: there is no canvas
#endif
    }
    if (depth >= SkyDepthThreshold)
        return float4(0, 0, 0, 1.0);
    return float4(DebugNormalColor(GeoFullAt(uv).xyz), 1.0);
}

// ----------------------------------------------------------------------------
// Composite
// ----------------------------------------------------------------------------

#if CRCGI_EDGE_AA
// ----------------------------------------------------------------------------
// Edge anti-aliasing (morphological, in the manner of SMAA 1x). Silhouette edges come from depth (written by the geometry pass). After
// the composite, every pixel on or next to an edge finds the length of the edge line it belongs to (searched both ways along the edge,
// up to the quality's reach) and how the line turns at each end: they decide the shape of the real silhouette, a straight line through
// the staircase, and the area of the pixel that lies on the other side of that line is its blend weight (computed exactly from the two
// end distances and turns; SMAA reads it from a precomputed texture). The pixel then blends towards its neighbours by those weights,
// one bilinear read per axis. Only pixels at an edge search, so the cost follows the number of silhouette pixels.
// ----------------------------------------------------------------------------
int EdgeAASteps() { return int(lerp(4.0, 24.0, EdgeAAQuality) + 0.5); }

// How many pixels the edge continues from this pixel in direction 'dir' (top edges: 'top' = true, left edges: false).
int EdgeRun(float2 uv, float2 dir, bool top, int steps)
{
    int d = 0;
    [loop]
    for (int i = 1; i <= 24; i++)
    {
        if (i > steps)
            break;
        float2 e = tex2Dlod(sEdges, float4(uv + dir * float(i) * ReShade::PixelSize, 0, 0)).rg;
        if ((top ? e.g : e.r) < 0.5)
            break;
        d = i;
    }
    return d;
}

// How the silhouette turns at one end of an edge line: +1 = towards the far side of the edge (above a top edge, left of a left edge),
// -1 = towards this pixel's side, 0 = it does not turn (or turns both ways, or the end was beyond the search).
float EdgeTurn(float own, float other, bool open)
{
    if (open)
        return 0.0;
    bool o = own > 0.5, f = other > 0.5;
    return (f && !o) ? 1.0 : ((o && !f) ? -1.0 : 0.0);
}

// Signed area, over this pixel's cell [-0.5, 0.5] along the edge, between the edge and the reconstructed silhouette: the line rises
// from 0 in the middle of the edge to half a pixel (times the turn) at each end that turns (MLAA's L, Z and U shapes). > 0: the line
// lies on the far side, which takes this pixel's colour by that much; < 0: this pixel takes the far side's colour.
float EdgeLineH(float x, float l0, float r0, float tl, float tr)
{
    float mid = 0.5 * (l0 + r0);
    return (x < mid) ? 0.5 * tl * (mid - x) / max(mid - l0, 1e-3) : 0.5 * tr * (x - mid) / max(r0 - mid, 1e-3);
}
float EdgeArea(int d1, int d2, float tl, float tr)
{
    float l0 = -float(d1) - 0.5, r0 = float(d2) + 0.5;
    float mid = 0.5 * (l0 + r0);
    float a0 = -0.5, a1 = 0.5;
    if (mid > a0 && mid < a1)       // the line bends inside this pixel: integrate both halves
        return 0.5 * (mid - a0) * (EdgeLineH(a0, l0, r0, tl, tr) + 0.0) + 0.5 * (a1 - mid) * (0.0 + EdgeLineH(a1, l0, r0, tl, tr));
    return 0.5 * (a1 - a0) * (EdgeLineH(a0, l0, r0, tl, tr) + EdgeLineH(a1, l0, r0, tl, tr));
}

// Signed blend area across the top edge of the pixel at uv (> 0: the pixel above takes from it, < 0: it takes from the pixel above).
// The edge is a horizontal line; its ends turn up or down where a left edge sits in the row above or in this row.
float EdgeTopArea(float2 uv, int steps)
{
    float2 px = ReShade::PixelSize;
    int d1 = EdgeRun(uv, float2(-1, 0), true, steps);
    int d2 = EdgeRun(uv, float2(1, 0), true, steps);
    float2 uL = uv + float2(-float(d1), 0) * px;
    float2 uR = uv + float2(float(d2 + 1), 0) * px;
    float tl = EdgeTurn(tex2Dlod(sEdges, float4(uL, 0, 0)).r, tex2Dlod(sEdges, float4(uL - float2(0, px.y), 0, 0)).r, d1 >= steps);
    float tr = EdgeTurn(tex2Dlod(sEdges, float4(uR, 0, 0)).r, tex2Dlod(sEdges, float4(uR - float2(0, px.y), 0, 0)).r, d2 >= steps);
    return EdgeArea(d1, d2, tl, tr);
}
// The same across the left edge (> 0: the pixel to the left takes from it). Its ends turn where a top edge sits in the column to the
// left or in this column.
float EdgeLeftArea(float2 uv, int steps)
{
    float2 px = ReShade::PixelSize;
    int d1 = EdgeRun(uv, float2(0, -1), false, steps);
    int d2 = EdgeRun(uv, float2(0, 1), false, steps);
    float2 uT = uv + float2(0, -float(d1)) * px;
    float2 uB = uv + float2(0, float(d2 + 1)) * px;
    float tl = EdgeTurn(tex2Dlod(sEdges, float4(uT, 0, 0)).g, tex2Dlod(sEdges, float4(uT - float2(px.x, 0), 0, 0)).g, d1 >= steps);
    float tr = EdgeTurn(tex2Dlod(sEdges, float4(uB, 0, 0)).g, tex2Dlod(sEdges, float4(uB - float2(px.x, 0), 0, 0)).g, d2 >= steps);
    return EdgeArea(d1, d2, tl, tr);
}

// Neighbourhood blending, with the weights found here: across this pixel's own top and left edges, and across the top edge of the
// pixel below and the left edge of the pixel to the right (the weights those edges give this pixel). Three reads of the edge texture
// decide; only a pixel on or next to an edge searches, and a pixel with nothing to blend is discarded, so the composited picture stays
// as it is there. (One pass: the weights are not stored for a second pass, which saves a full-screen pass, its clear and its texture.)
float4 PS_EdgeAABlend(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!EdgeAAOn() || !SceneHasDepth())
        discard;                                   // no depth (a menu, a map): no silhouettes to blend
    float2 px = ReShade::PixelSize;
    float2 e = tex2Dlod(sEdges, float4(uv, 0, 0)).rg;
    float eB = tex2Dlod(sEdges, float4(uv + float2(0, px.y), 0, 0)).g;
    float eR = tex2Dlod(sEdges, float4(uv + float2(px.x, 0), 0, 0)).r;
    if (max(max(e.r, e.g), max(eB, eR)) < 0.5)
        discard;
    int steps = EdgeAASteps();
    float aT = (e.g > 0.5) ? EdgeTopArea(uv, steps) : 0.0;
    float aL = (e.r > 0.5) ? EdgeLeftArea(uv, steps) : 0.0;
    float aB = (eB > 0.5) ? EdgeTopArea(uv + float2(0, px.y), steps) : 0.0;
    float aR = (eR > 0.5) ? EdgeLeftArea(uv + float2(px.x, 0), steps) : 0.0;
    float ov = max(aB, 0.0) - max(-aT, 0.0);   // vertical: towards the pixel below (> 0) or above (< 0)
    float oh = max(aR, 0.0) - max(-aL, 0.0);   // horizontal: towards the pixel to the right (> 0) or left (< 0)
    if (abs(ov) + abs(oh) < 1.0e-3)
        discard;
    float4 sum = float4(0, 0, 0, 0);
    float ws = 0.0;
    if (abs(ov) > 1.0e-3)
    {
        sum += tex2Dlod(ReShade::BackBuffer, float4(uv + float2(0, ov * px.y), 0, 0)) * abs(ov);
        ws += abs(ov);
    }
    if (abs(oh) > 1.0e-3)
    {
        sum += tex2Dlod(ReShade::BackBuffer, float4(uv + float2(oh * px.x, 0), 0, 0)) * abs(oh);
        ws += abs(oh);
    }
    return sum / ws;
}
#endif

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

// ----------------------------------------------------------------------------
// Technique: sky/scene state, motion, geometry + hit light, probe tables, cascades far -> near (each needs its parent's finished
// result), probe averages, gather, temporal accumulation, denoise (with the history copies), the two-stage occlusion bitmask, composite
// (with the full-resolution upsample).
// ----------------------------------------------------------------------------

#define CRCGI_PT_PASS(L) \
    pass ProbeTable##L { VertexShader = PostProcessVS; PixelShader = PS_ProbeTable##L; RenderTarget0 = CRCGIV40_PT##L##G; RenderTarget1 = CRCGIV40_PT##L##W; \
                         RenderTarget2 = CRCGIV40_PT##L##H; RenderTarget3 = CRCGIV40_PT##L##R; }

// ---- History persistence (pixel build) ----
// The compute build swaps these texture pairs each frame; with no add-on, a pass at the end of the frame copies this frame's texture
// into the one the next frame reads as its history (last frame's GI, moments, age, geometry, luma, camera state, cascades, occlusion).
float4 PS_KeepGeo (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GeometryOn()) discard; return tex2Dfetch(sGeoN,     int2(pos.xy)); }
float4 PS_KeepLuma(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GeometryOn()) discard; return tex2Dfetch(sLuma,     int2(pos.xy)); }
float4 PS_KeepCam (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GeometryOn()) discard; return tex2Dfetch(sCamState, int2(pos.xy)); }
float4 PS_KeepTA  (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sTA,       int2(pos.xy)); }
float4 PS_KeepMom (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sMom,      int2(pos.xy)); }
float4 PS_KeepAge (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sAge,      int2(pos.xy)); }
float4 PS_KeepHC1(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sC1, int2(pos.xy)); }
float4 PS_KeepHC2(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sC2, int2(pos.xy)); }
float4 PS_KeepHC3(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sC3, int2(pos.xy)); }
#if CRCGI_CASCADES >= 5
float4 PS_KeepHC4(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sC4, int2(pos.xy)); }
#endif
#if CRCGI_CASCADES >= 6
float4 PS_KeepHC5(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sC5, int2(pos.xy)); }
#endif
float4 PS_KeepOcclusion(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!ContactOn()) discard; return tex2Dfetch(sContactTemporal, int2(pos.xy)); }

technique CRCGI_v4_0 <
    ui_label = "CRCGI v4.0";
    ui_tooltip = "Compensated Radiance Cascade Global Illumination: screen-space GI, multibounce and contact / overhang\n"
                 "occlusion (CTAO). Pixel-shader build, no add-on needed.";
>
{
    pass TM           { VertexShader = PostProcessVS; PixelShader = PS_TM;           RenderTarget = CRCGIV40_TM; }
    pass Sky          { VertexShader = PostProcessVS; PixelShader = PS_Sky;          RenderTarget = CRCGIV40_SkyA; }
    pass SkyMap       { VertexShader = PostProcessVS; PixelShader = PS_SkyMap;       RenderTarget = CRCGIV40_SkyMap; }
    pass Luma         { VertexShader = PostProcessVS; PixelShader = PS_Luma;         RenderTarget = CRCGIV40_Luma; }
    pass Flow3        { VertexShader = PostProcessVS; PixelShader = PS_Flow3;        RenderTarget = CRCGIV40_Flow3; }
    pass Flow2        { VertexShader = PostProcessVS; PixelShader = PS_Flow2;        RenderTarget = CRCGIV40_Flow2; }
    pass Flow1        { VertexShader = PostProcessVS; PixelShader = PS_Flow1;        RenderTarget = CRCGIV40_Flow1; }
    pass Flow0        { VertexShader = PostProcessVS; PixelShader = PS_Flow0;        RenderTarget = CRCGIV40_Flow0; }
    pass CamSamples   { VertexShader = PostProcessVS; PixelShader = PS_CamSamples;   RenderTarget = CRCGIV40_CamSamples; }
    pass CamMotion    { VertexShader = PostProcessVS; PixelShader = PS_CamMotion;    RenderTarget = CRCGIV40_CamState; }
    // Full-resolution normals and thin marks (stored at half the screen per axis), once per frame: Prep reads its normals, the Occlusion
    // and the upsample read them later. The silhouettes of the edge anti-aliasing (read after the composite) have their own
    // full-resolution pass. Nothing else writes these two targets.
    pass GeoFull      { VertexShader = PostProcessVS; PixelShader = PS_GeoFull;      RenderTarget = CRCGIV40_GeoFull; }
#if CRCGI_EDGE_AA
    pass Edges        { VertexShader = PostProcessVS; PixelShader = PS_Edges;        RenderTarget = CRCGIV40_Edges; }
#endif
    pass Prep         { VertexShader = PostProcessVS; PixelShader = PS_Prep;         RenderTarget0 = CRCGIV40_GeoZ; RenderTarget1 = CRCGIV40_GeoN;
                                                                                     RenderTarget2 = CRCGIV40_Rad;  RenderTarget3 = CRCGIV40_Thin; }
#if CRCGI_SECONDARY_DIVISOR > 0
    pass MBMap        { VertexShader = PostProcessVS; PixelShader = PS_MBMap;        RenderTarget = CRCGIV40_MB; }
#endif
    pass Pyr1         { VertexShader = PostProcessVS; PixelShader = PS_Pyr1;         RenderTarget = CRCGIV40_Pyr1; }
    pass Pyr2         { VertexShader = PostProcessVS; PixelShader = PS_Pyr2;         RenderTarget = CRCGIV40_Pyr2; }
    pass Pyr3         { VertexShader = PostProcessVS; PixelShader = PS_Pyr3;         RenderTarget = CRCGIV40_Pyr3; }
#if CRCGI_CANVAS_MARGIN > 0
    pass Canvas       { VertexShader = PostProcessVS; PixelShader = PS_Canvas;       RenderTarget0 = CRCGIV40_Canvas; RenderTarget1 = CRCGIV40_CanvasZ; }
#endif
    pass LumStats     { VertexShader = PostProcessVS; PixelShader = PS_LumStats;     RenderTarget = CRCGIV40_Lum; }
    CRCGI_PT_PASS(0)
    CRCGI_PT_PASS(1)
    CRCGI_PT_PASS(2)
    CRCGI_PT_PASS(3)
#if CRCGI_CASCADES >= 5
    CRCGI_PT_PASS(4)
#endif
#if CRCGI_CASCADES >= 6
    CRCGI_PT_PASS(5)
    pass Cascade5     { VertexShader = PostProcessVS; PixelShader = PS_Cascade5;     RenderTarget = CRCGIV40_C5; }
#endif
#if CRCGI_CASCADES >= 5
    pass Cascade4     { VertexShader = PostProcessVS; PixelShader = PS_Cascade4;     RenderTarget = CRCGIV40_C4; }
#endif
    pass Cascade3     { VertexShader = PostProcessVS; PixelShader = PS_Cascade3;     RenderTarget = CRCGIV40_C3; }
    pass Cascade2     { VertexShader = PostProcessVS; PixelShader = PS_Cascade2;     RenderTarget = CRCGIV40_C2; }
    pass Cascade1     { VertexShader = PostProcessVS; PixelShader = PS_Cascade1;     RenderTarget = CRCGIV40_C1; }
    pass Cascade0     { VertexShader = PostProcessVS; PixelShader = PS_Cascade0;     RenderTarget = CRCGIV40_C0; }
    pass ProbeAvg0    { VertexShader = PostProcessVS; PixelShader = PS_ProbeAvg0;    RenderTarget0 = CRCGIV40_P0A; RenderTarget1 = CRCGIV40_P0B; }
    pass Gather       { VertexShader = PostProcessVS; PixelShader = PS_Gather;       RenderTarget = CRCGIV40_Raw; }
    pass TemporalRaw  { VertexShader = PostProcessVS; PixelShader = PS_TemporalRaw;  RenderTarget0 = CRCGIV40_TA; RenderTarget1 = CRCGIV40_Mom; RenderTarget2 = CRCGIV40_Age; }
    pass Atrous0      { VertexShader = PostProcessVS; PixelShader = PS_Atrous0;      RenderTarget0 = CRCGIV40_DenTmp; }
    pass Atrous1      { VertexShader = PostProcessVS; PixelShader = PS_Atrous1;      RenderTarget0 = CRCGIV40_DenTmp2; }
    pass Atrous2      { VertexShader = PostProcessVS; PixelShader = PS_Atrous2;      RenderTarget0 = CRCGIV40_DenTmp; }
    pass Atrous3      { VertexShader = PostProcessVS; PixelShader = PS_Atrous3;      RenderTarget0 = CRCGIV40_DenTmp2; }
    pass Atrous4      { VertexShader = PostProcessVS; PixelShader = PS_Atrous4;      RenderTarget = CRCGIV40_Den; }
#if CRCGI_CANVAS_MARGIN > 0
    pass CopyCanvas   { VertexShader = PostProcessVS; PixelShader = PS_CopyCanvas;   RenderTarget0 = CRCGIV40_CanvasPrev; RenderTarget1 = CRCGIV40_CanvasZPrev; }
#endif
    pass CopySkyMap   { VertexShader = PostProcessVS; PixelShader = PS_CopySkyMap;   RenderTarget = CRCGIV40_SkyMapPrev; }
    pass Contact
    {
        VertexShader = PostProcessVS; PixelShader = PS_Contact; RenderTarget0 = CRCGIV40_ContactAcc;
    }
    pass ContactTemporal
    {
        VertexShader = PostProcessVS; PixelShader = PS_ContactTemporal; RenderTarget0 = CRCGIV40_ContactTemporal;
    }
    pass ContactBH    { VertexShader = PostProcessVS; PixelShader = PS_ContactBH;    RenderTarget = CRCGIV40_ContactT1; }
    pass ContactBV    { VertexShader = PostProcessVS; PixelShader = PS_ContactBV;    RenderTarget = CRCGIV40_ContactT2; }
    pass Composite    { VertexShader = PostProcessVS; PixelShader = PS_Composite; }
#if CRCGI_EDGE_AA
    pass EdgeAABlend  { VertexShader = PostProcessVS; PixelShader = PS_EdgeAABlend; }   // last: after everything is composited
#endif

    // ---- History persistence (end of frame) ----
    pass KeepGeo      { VertexShader = PostProcessVS; PixelShader = PS_KeepGeo;  RenderTarget = CRCGIV40_GeoPrev; }
    pass KeepLuma     { VertexShader = PostProcessVS; PixelShader = PS_KeepLuma; RenderTarget = CRCGIV40_LumaPrev; }
    pass KeepCam      { VertexShader = PostProcessVS; PixelShader = PS_KeepCam;  RenderTarget = CRCGIV40_CamStatePrev; }
    pass KeepTA       { VertexShader = PostProcessVS; PixelShader = PS_KeepTA;   RenderTarget = CRCGIV40_Hist; }
    pass KeepMom      { VertexShader = PostProcessVS; PixelShader = PS_KeepMom;  RenderTarget = CRCGIV40_MomPrev; }
    pass KeepAge      { VertexShader = PostProcessVS; PixelShader = PS_KeepAge;  RenderTarget = CRCGIV40_AgePrev; }
    pass KeepHC1      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC1;  RenderTarget = CRCGIV40_HC1; }
    pass KeepHC2      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC2;  RenderTarget = CRCGIV40_HC2; }
    pass KeepHC3      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC3;  RenderTarget = CRCGIV40_HC3; }
    #if CRCGI_CASCADES >= 5
    pass KeepHC4      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC4;  RenderTarget = CRCGIV40_HC4; }
    #endif
    #if CRCGI_CASCADES >= 6
    pass KeepHC5      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC5;  RenderTarget = CRCGIV40_HC5; }
    #endif
    pass KeepOcclusion   { VertexShader = PostProcessVS; PixelShader = PS_KeepOcclusion; RenderTarget = CRCGIV40_ContactHist; }
}

// Pass: probe tables (one per cascade level, one pixel per probe). Everything a cascade texel needs that depends only on its probe:
// where the probe sits (ProbeGeometry: off thin features and the sky, the median depth for the coarse cascades, moved by the Far
// Cascades jitter), its history
// validity, the 4 parent weights and 4 parent visibilities of the merge and the 4 history weights of the far-cascade accumulation. Every texel of the probe
// (4 to 65536 of them) reads it instead of computing it for itself.
// ----------------------------------------------------------------------------

bool RaysJitter(int level) { return max(TemporalJitter, FarJitter) * PerCascade(CascadeJitterNear, CascadeJitterFar, level) > 0.0; }

void ProbeTableCore(int level, float2 pos, out float4 oG, out float4 oW, out float4 oH, out float4 oR)
{
    int N = CascadeTile(level);
    int2 probe = int2(floor(pos));
    float4 g;
    float2 puv;
    int2 stable;
    ProbeGeometryEx(level, probe, g, puv, stable);
    float d = g.z;
    float3 n = OctDecode(g.xy);
    bool ok = (d < SkyDepthThreshold) && (GetDistanceFade(d) > 0.001);

    float hv = 1.0;
    int rayClass = 0;
    if (ok && TemporalOn && (AdaptiveRays != 0 || RaysJitter(level)))
    {
        float geomOk, age, wobble;
        hv = ProbeHistoryValidAt(puv, n, d, geomOk, age, wobble);
        rayClass = ProbeRayClassOf(level, probe, geomOk, age);
        // A still camera over a settled history (older than three quarters of the window): the rays move a quarter as far per
        // frame. The history has already averaged the cell; full jitter would only keep re-noising a picture that does not change.
        float settled = StillCameraFactor() * smoothstep(0.6, 0.75, age / GIFrames()) * (1.0 - wobble);   // (depth jitter keeps the ray jitter on)
        hv *= 1.0 - 0.75 * settled;
    }
    oG = float4(puv, d, PackProbeState(hv, rayClass));
    oW = float4(0.25, 0.25, 0.25, 0.25);
    oH = float4(0.25, 0.25, 0.25, 0.25);
    oR = float4(0, 0, 0, 0);
    if (!ok)
        return;

    // Merge weights to the parent cascade (level + 1).
    if (level < CRCGI_CASCADES - 1)
    {
        int2 i0, maxProbe;
        float2 f;
        ParentGrid(level, probe, i0, f, maxProbe);
        float K = ProbeDepthSharpness / (1.0 + MergeSharpnessFalloff * float(level));
        float2 th = TanHalf();
        float foot = TexelSizeT(d, th) * ProbeSpacing(level + 1);
        float w[4];
        float vis[4];
        [unroll]
        for (int j = 0; j < 4; j++)
        {
            int2 o = int2(j % 2, j / 2);
            int2 idx = clamp(i0 + o, int2(0, 0), maxProbe);
            float2 bw = lerp(1.0 - f, f, float2(o));
            float4 gP;
            float2 puvP;
            ProbeGeometry(level + 1, idx, gP, puvP);
            // The base weight (bilinear x probe weight) is what the merge divides by; the segment visibility only scales what the
            // parent adds, so it travels apart from it (R.w).
            w[j] = bw.x * bw.y * (ProbeWeight(n, d, puv, gP, puvP, K, foot, th) + 1e-5);
            vis[j] = SegmentVisibility(level, n, puv, d, puvP, gP.z);
        }
        oW = float4(w[0], w[1], w[2], w[3]);
        oR.w = PackParentVisibility(float4(vis[0], vis[1], vis[2], vis[3]));
    }

    // History of the accumulated cascades: the 4 probes around the position the picture moved from, each counted only if it sat on
    // the same surface as this probe (depth and normal at its tile centre), and the trust of the whole history.
    if (CascadeAccumulates(level))
    {
        float4 fl = tex2Dlod(sFlow0, float4(puv, 0, 0));
        float2 uvPrev = HistoryUV(puv, fl.xy);
        if (any(uvPrev < 0.0) || any(uvPrev >= 1.0))
            return;
        float4 gPrev = tex2Dlod(sGeoPrev, float4(uvPrev, 0, 0));
        float guard = max(TemporalDepthGuard / PerCascade(CascadeEdgeNear, CascadeEdgeFar, level), 1.0e-3);
        float2 zr = ProbeDepthRange(puv, d, RelDepth(gPrev.z, d) / max(TemporalDepthGuard, 1.0e-3));
        float valid = saturate(1.0 - RelDepth(gPrev.z, clamp(gPrev.z, zr.x, zr.y)) / guard) * saturate((dot(OctDecode(gPrev.xy), n) - 0.7) / 0.3);
        if (valid <= 0.0)
            return;
        int2 maxProbeL = int2(RC_TEX_W / N - 1, RC_TEX_H / N - 1);
        // Where in its tile the probe's stable pick sits (ProbePick): the per-frame jitter must not move the texel the history
        // is checked at, or the history weights would change every frame on a still picture.
        int2 centre = ProbeCentre(level, probe);
        int2 offT = stable - centre;
        // The probe grid position the tile centre moved from: the shift of its centre texel in probe spacings, so with no motion this
        // is exactly this probe. (Taking it from the jittered, picked texel gave a fixed pull of half a texel towards +x/+y and a
        // pull of up to a quarter tile towards the picked candidate, which smeared and flickered the far cascades.)
        float2 uvC = (float2(centre) + 0.5) / RC_SIZE;
        float2 gp = float2(probe) + (HistoryUV(uvC, fl.xy) - uvC) * RC_GRID / float(N);
        // The cascade's own blur: the history is read a little beside this probe, to a different corner every frame (4 frames go round), so
        // it takes in the probes around it that lie on the same surface. The 4 reads are the ones the reprojection needs anyway.
        float spread = 0.5 * PerCascade(CascadeBlurNear, CascadeBlurFar, level);
        int turn = int((uint(framecount) + uint(probe.x) + 2u * uint(probe.y)) % 4u);
        gp += spread * float2((turn == 0 || turn == 3) ? 0.5 : -0.5, (turn < 2) ? 0.5 : -0.5);
        int2 i0 = int2(floor(gp));
        float2 f = gp - float2(i0);
        float wj[4];
        float ws = 0.0, wsS = 0.0;
        float4 wS = float4(0, 0, 0, 0);
        [unroll]
        for (int j = 0; j < 4; j++)
        {
            int2 o = int2(j % 2, j / 2);
            int2 idx = clamp(i0 + o, int2(0, 0), maxProbeL);
            float2 bw = lerp(1.0 - f, f, float2(o));
            wj[j] = bw.x * bw.y;
            // last frame's geometry at the same spot of that probe's tile
            float4 gT = tex2Dlod(sGeoPrev, float4((float2(clamp(ProbeCentre(level, idx) + offT, int2(0, 0), RC_MAX_TEXEL)) + 0.5) / RC_SIZE, 0, 0));
            float sj = saturate(1.0 - RelDepth(gT.z, clamp(gT.z, zr.x, zr.y)) / guard) * saturate((dot(OctDecode(gT.xy), n) - 0.7) / 0.3);
            ws += wj[j];
            wsS += wj[j] * sj;
            if (j == 0) wS.x = wj[j] * sj;
            else if (j == 1) wS.y = wj[j] * sj;
            else if (j == 2) wS.z = wj[j] * sj;
            else wS.w = wj[j] * sj;
        }
        oH = (wsS > 0.05) ? wS / wsS : float4(wj[0], wj[1], wj[2], wj[3]) / max(ws, 1.0e-6);
        // No history probe on this surface, or an uncertain motion match: no trust, so light is not dragged across other surfaces.
        oR = float4(float2(i0), (wsS > 0.05) ? valid * exp(-max(fl.z - 0.01, 0.0) * MotionRejection) : 0.0, oR.w);
    }
}

#define CRCGI_DEFINE_PROBE_TABLE_PASS(L) \
void PS_ProbeTable##L(float4 pos : SV_Position, float2 uv : TexCoord, out float4 oG : SV_Target0, out float4 oW : SV_Target1, \
                      out float4 oH : SV_Target2, out float4 oR : SV_Target3) \
{ \
    if (!GIPassOn()) \
        discard; \
    ProbeTableCore(L, pos.xy, oG, oW, oH, oR); \
}
CRCGI_DEFINE_PROBE_TABLE_PASS(0)
CRCGI_DEFINE_PROBE_TABLE_PASS(1)
CRCGI_DEFINE_PROBE_TABLE_PASS(2)
CRCGI_DEFINE_PROBE_TABLE_PASS(3)
#if CRCGI_CASCADES >= 5
CRCGI_DEFINE_PROBE_TABLE_PASS(4)
#endif
#if CRCGI_CASCADES >= 6
CRCGI_DEFINE_PROBE_TABLE_PASS(5)
#endif
#if CRCGI_CASCADES >= 7
CRCGI_DEFINE_PROBE_TABLE_PASS(6)
#endif
#if CRCGI_CASCADES >= 8
CRCGI_DEFINE_PROBE_TABLE_PASS(7)
#endif

// ----------------------------------------------------------------------------
// Per-cascade temporal accumulation of the far cascades. A probe's value is the same quantity in every frame; the cell
// (direction) is kept and the four nearest probes at the position the picture moved from are blended bilinearly. History
// is trusted only where last frame's geometry at that position matches this probe's depth and normal. The merged result
// is what is stored, so the cascades below are merged against the accumulated one.
// ----------------------------------------------------------------------------

float4 FetchHistCell(int level, int2 texel)
{
    float4 uv4 = float4((float2(texel) + 0.5) / CASC_SIZE, 0, 0);
    if (level <= 1) return tex2Dlod(sHC1, uv4);
    if (level == 2) return tex2Dlod(sHC2, uv4);
    if (level == 3) return tex2Dlod(sHC3, uv4);
    if (level == 4) return tex2Dlod(sHC4, uv4);
#if CRCGI_CASCADES >= 7
    if (level == 6) return tex2Dlod(sHC6, uv4);
#endif
#if CRCGI_CASCADES >= 8
    if (level == 7) return tex2Dlod(sHC7, uv4);
#endif
    return tex2Dlod(sHC5, uv4);
}

// Reprojected history of a cascade texel and how far it can be trusted (0 = not at all). The 4 history probes, their weights and the
// trust come from the probe table; only the 4 history cells of this texel's direction are read here.
float CascadeHistory(int level, ProbeInfo p, out float4 h)
{
    h = float4(0, 0, 0, 1);
    float4 r = FetchPTR(level, p.probe);
    if (r.z <= 0.0)
        return 0.0;
    float4 w = FetchPTH(level, p.probe);
    int N = CascadeTile(level);
    int2 maxProbe = int2(RC_TEX_W / N - 1, RC_TEX_H / N - 1);
    int2 i0 = int2(r.xy);
    h = float4(rc_float4(FetchHistCell(level, clamp(i0, int2(0, 0), maxProbe) * N + p.cell)) * rc_float(w.x)
             + rc_float4(FetchHistCell(level, clamp(i0 + int2(1, 0), int2(0, 0), maxProbe) * N + p.cell)) * rc_float(w.y)
             + rc_float4(FetchHistCell(level, clamp(i0 + int2(0, 1), int2(0, 0), maxProbe) * N + p.cell)) * rc_float(w.z)
             + rc_float4(FetchHistCell(level, clamp(i0 + int2(1, 1), int2(0, 0), maxProbe) * N + p.cell)) * rc_float(w.w));
    if (IsBad(h.rgb))
        return 0.0;
    return r.z;
}

// Per-cascade temporal accumulation of the accumulated cascades (Far Cascades: Accumulate From). The farther the cascade, the
// more frames (CascadeFrames). New light (a rise much larger than the noise)
// is let through faster so a lamp switched on does not take a second to reach the far range.
float4 CascadeTemporal(int level, ProbeInfo p, float4 cur)
{
    if (!CascadeAccumulates(level))
        return cur;
    float4 h;
    float trust = CascadeHistory(level, p, h);
    if (trust <= 0.0)
        return cur;
    float frames = CascadeFrames(level);
    float lightGuard = TemporalLightGuard * PerCascade(CascadeGuardNear, CascadeGuardFar, level);
    float lc = dot(cur.rgb, LUMA), lp = dot(h.rgb, LUMA);
    float lsum = abs(lc) + abs(lp) + 0.002;
    float rise = max(lc - lp, 0.0) / lsum;
    float guard = saturate(1.0 - rise / max(lightGuard * 4.0, 1.0e-3));
    // Light that moved away: a different colour at the same brightness (an NPC's clothes dragged over the ground) or light gone. A
    // cell is the mean of 1 to 4 rays, so each step counts only beyond a margin of a quarter of the brightness. A drop is measured
    // against the history's own brightness and is not excused by escaped rays, so stale bright light leaves a dark surface at once.
    float2 chC = float2(0.5 * (cur.r - cur.b), 0.25 * (2.0 * cur.g - cur.r - cur.b));
    float2 chH = float2(0.5 * (h.r - h.b), 0.25 * (2.0 * h.g - h.r - h.b));
    float chroma = max(abs(chC.x - chH.x) + abs(chC.y - chH.y) - 0.25 * lsum, 0.0) / lsum;
    float drop = max(lp - lc - 0.25 * lsum, 0.0) / max(lp, 1.0e-4);
    float tol = max(lightGuard * 2.0, 1.0e-3);
    guard *= saturate(1.0 - chroma / tol) * saturate(1.0 - drop / (0.5 * tol));
    float w = min(1.0 - 1.0 / max(frames, 1.0), 1.0 - 1.0 / 64.0) * trust * guard;
    return lerp(cur, h, w);
}

// Half-Rate Update: true when this probe skips tracing this frame and reuses its history (h). Checkerboard over the probes.
bool CascadeSkip(int level, ProbeInfo p, out float4 h)
{
    h = float4(0, 0, 0, 1);
    if (level < 2 || (CRCGI_OptimizationFlags & 1u) == 0u || !CascadeAccumulates(level) || ((p.probe.x + p.probe.y + framecount) % 2) == 0)
        return false;
    return CascadeHistory(level, p, h) > 0.5;
}

// ----------------------------------------------------------------------------
// Passes: cascades, far -> near
// ----------------------------------------------------------------------------

// One cascade below the top: trace the cell, hand the escaped share to the parent cascade, accumulate.
#define CRCGI_DEFINE_CASCADE(NAME, LEVEL, MERGE) \
float4 NAME(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target \
{ \
    if (!GIPassOn()) \
        discard; \
    ProbeInfo p = SetupProbe(LEVEL, uv); \
    if (!p.ok) \
        return float4(0, 0, 0, 1); \
    float4 hSkip; \
    if (CascadeSkip(LEVEL, p, hSkip)) \
        return hSkip; \
    float4 r = TraceCell(LEVEL, p); \
    float4 result = float4(r.rgb, 0.0); \
    if (r.a > 0.0) \
    { \
        float4 parent = float4(0, 0, 0, 1); \
        if (CascadeDebugLevel == 0) \
            parent = MERGE(LEVEL, p); \
        result = MergeInterval(LEVEL, r, parent); \
    } \
    return CascadeTemporal(LEVEL, p, result); \
}

// The top cascade: escaped rays have no parent, they add visibility only.
#define CRCGI_DEFINE_TOP_CASCADE(NAME, LEVEL) \
float4 NAME(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target \
{ \
    if (!GIPassOn()) \
        discard; \
    ProbeInfo p = SetupProbe(LEVEL, uv); \
    if (!p.ok) \
        return float4(0, 0, 0, 1); \
    float4 hSkip; \
    if (CascadeSkip(LEVEL, p, hSkip)) \
        return hSkip; \
    return CascadeTemporal(LEVEL, p, TraceCell(LEVEL, p)); \
}

#if CRCGI_CASCADES >= 8
CRCGI_DEFINE_TOP_CASCADE(PS_Cascade7, 7)
CRCGI_DEFINE_CASCADE(PS_Cascade6, 6, MergeParent_6)
#elif CRCGI_CASCADES == 7
CRCGI_DEFINE_TOP_CASCADE(PS_Cascade6, 6)
#endif
#if CRCGI_CASCADES >= 7
CRCGI_DEFINE_CASCADE(PS_Cascade5, 5, MergeParent_5)
#elif CRCGI_CASCADES == 6
CRCGI_DEFINE_TOP_CASCADE(PS_Cascade5, 5)
#endif
#if CRCGI_CASCADES >= 6
CRCGI_DEFINE_CASCADE(PS_Cascade4, 4, MergeParent_4)
CRCGI_DEFINE_CASCADE(PS_Cascade3, 3, MergeParent_3)
#elif CRCGI_CASCADES == 5
CRCGI_DEFINE_TOP_CASCADE(PS_Cascade4, 4)
CRCGI_DEFINE_CASCADE(PS_Cascade3, 3, MergeParent_3)
#else
CRCGI_DEFINE_TOP_CASCADE(PS_Cascade3, 3)
#endif
CRCGI_DEFINE_CASCADE(PS_Cascade2, 2, MergeParent_2)

CRCGI_DEFINE_CASCADE(PS_Cascade1, 1, MergeParent_1)

// Cascade 1 (level 0): the nearest cascade. Being the last cascade of the frame, it needs no history copy (the add-on swaps them).
float4 PS_Cascade0(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    uv = pos.xy / float2(RC_ATLAS_W0, RC_ATLAS_H0);
    if (!GIPassOn())
        discard;
    ProbeInfo p = SetupProbe(0, uv);
    if (!p.ok)
        return float4(0, 0, 0, 1);
    float4 r = TraceCell(0, p);
    float4 result = float4(r.rgb, 0.0);
    if (r.a > 0.0)
    {
        float4 parent = float4(0, 0, 0, 1);
        if (CascadeDebugLevel == 0)
            parent = MergeParent_0(0, p);
        result = MergeInterval(0, r, parent);
    }
    return result;
}

// ----------------------------------------------------------------------------
// Gather: integrate cascade 0 for the texel's neighbourhood -> GI
// ----------------------------------------------------------------------------

float4 FetchCAny(int level, int2 texel)
{
    float4 uv4 = float4((float2(texel) + 0.5) / CASC_SIZE, 0, 0);
    if (level <= 0) return tex2Dlod(sC0, uv4);
    if (level == 1) return tex2Dlod(sC1, uv4);
    if (level == 2) return tex2Dlod(sC2, uv4);
    if (level == 3) return tex2Dlod(sC3, uv4);
    if (level == 4) return tex2Dlod(sC4, uv4);
#if CRCGI_CASCADES >= 7
    if (level == 6) return tex2Dlod(sC6, uv4);
#endif
#if CRCGI_CASCADES >= 8
    if (level == 7) return tex2Dlod(sC7, uv4);
#endif
    return tex2Dlod(sC5, uv4);
}

// Debug: what ONE cascade sees on its own interval (the cascades skip merging while this is on).
float4 DebugCascade(int level, float2 tc)
{
    int N = CascadeTile(level);
    float2 gp = (tc - 0.5 * float(N)) / float(N);
    int2 i0 = int2(floor(gp));
    float2 f = gp - float2(i0);
    int2 maxProbe = int2(RC_TEX_W / N - 1, RC_TEX_H / N - 1);
    int stride = max(N / 8, 1);

    float3 rad = float3(0, 0, 0);
    float vis = 0.0;
    float cnt = 0.0;
    [loop]
    for (int j = 0; j < 4; j++)
    {
        int2 o = int2(j % 2, j / 2);
        float2 bw = lerp(1.0 - f, f, float2(o));
        float wb = bw.x * bw.y;
        int2 idx = clamp(i0 + o, int2(0, 0), maxProbe);
        [loop]
        for (int y = 0; y < N; y += stride)
        {
            [loop]
            for (int x = 0; x < N; x += stride)
            {
                float4 v = FetchCAny(level, idx * N + int2(x, y));
                rad += v.rgb * wb;
                vis += v.a * wb;
                cnt += wb;
            }
        }
    }
    cnt = max(cnt, 1e-6);
    rad /= cnt;
    vis /= cnt;
    return float4(rad, vis);                 // Hit Coverage is shown from the alpha
}

// Per cascade-0 probe: average of its cells, computed once per probe so the gather does not repeat it for every
// pixel and neighbouring probe.
void PS_ProbeAvg0(float4 pos : SV_Position, float2 uv : TexCoord, out float4 avgA : SV_Target0, out float4 avgB : SV_Target1)
{
    uv = pos.xy / float2(RC_P0_W, RC_P0_H);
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
    uv = pos.xy / float2(RC_HALF_W, RC_HALF_H);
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

// ----------------------------------------------------------------------------
// Denoise: separable and edge-aware, at the GI's own resolution. It reads the gathered GI directly
// (unless Temporal Accumulation is on), so this is the main smoothing of the raw GI.
// ----------------------------------------------------------------------------

// Weight of a denoise tap at 'su' for the centre texel (P, N, z). 'foot' = max(TexelSize(z) * 1.5, 1e-6)
// and 'th' = TanHalf() are per-pixel constants passed in by the caller.
rc_float DenoiseTapWeight(float3 P, float3 N, rc_float3 Nrc, float z, float foot, float2 th, float2 su)
{
    float4 gS = tex2Dlod(sGeoN, float4(su, 0, 0));
    if (gS.z >= SkyDepthThreshold)   // sky tap: depth term is 0
        return rc_float(0.0);

    float depthTerm;
    if (DenoiseDepthMode == 0)
    {
        float d = dot(ViewPosT(su, gS.z, th) - P, N) / foot;
        depthTerm = exp(-d * d * DenoiseDepthSharpness * CascadeEdgeNear.x);
    }
    else if (DenoiseDepthMode == 1)
        depthTerm = exp(-RelDepth(gS.z, z) * 24.0 * DenoiseDepthSharpness * CascadeEdgeNear.x);
    else
        depthTerm = exp(-abs(gS.z - z) * 64.0 * DenoiseDepthSharpness * CascadeEdgeNear.x);

    return rc_float(depthTerm) * PowNRc(saturate(dot(Nrc, rc_float3(OctDecode(gS.xy))) * rc_float(0.75) + rc_float(0.25)), DenoiseNormalPower);
}

// The edge stop sees colour as well as brightness (YCoCg difference, chroma at half weight), so a red bounce next to a green one
// of the same brightness is not blended. The noise margin is the same: 4 sigma of the pixel's own luminance noise.
// invDenom = DenoiseColorScale(centre, sigma), once per pixel.
float DenoiseColorScale(float3 ctr, float sigma)
{
    return 1.0 / ((4.0 * sigma + 0.05 * dot(ctr, LUMA) + 1.0e-4) * max(DenoiseBlurStrength * CascadeBlurNear.x, 0.02));
}
rc_float DenoiseColorWeight(rc_float3 tap, rc_float3 ctr, float invDenom)
{
    rc_float3 d = tap - ctr;                             // the difference is linear in the colour: taken once for all three axes
    rc_float dY = abs(dot(d, rc_float3(LUMA)));
    rc_float dC = abs(rc_float(0.5) * (d.r - d.b)) + abs(rc_float(0.5) * d.g - rc_float(0.25) * (d.r + d.b));
    return rc_float(lerp(1.0, exp(-float(dY + rc_float(0.5) * dC) * invDenom), saturate(DenoiseVarianceGuide)));
}

// Luminance edge stop of a tap: steep where the neighbourhood is clean, relaxed where it is noisy (SVGF).
float DenoiseLumWeight(float lTap, float lCenter, float sigma)
{
    float denom = (4.0 * sigma + 0.05 * lCenter + 1.0e-4) * max(DenoiseBlurStrength * CascadeBlurNear.x, 0.02);
    return lerp(1.0, exp(-abs(lTap - lCenter) / denom), saturate(DenoiseVarianceGuide));
}

void PS_TemporalRaw(float4 pos : SV_Position, float2 uv : TexCoord,
                    out float4 ta : SV_Target0, out float4 mom : SV_Target1, out float4 ageOut : SV_Target2)
{
    uv = pos.xy / float2(RC_HALF_W, RC_HALF_H);
    if (!GIPassOn())
        discard;
    float4 raw = tex2Dlod(sRaw, float4(uv, 0, 0));
    float z = tex2Dlod(sGeoN, float4(uv, 0, 0)).z;
    float3 cur = Finite(raw.rgb);
    float lc = dot(cur, LUMA);
    ta = float4(cur, z);
    mom = float4(lc, lc * lc, 0, 1);
    ageOut = float4(0, 0, 0, 1);
    if (z >= SkyDepthThreshold)
        return;

    // 3 x 3 neighbourhood of the raw luminance: mean and spread.
    float2 tpx = 1.0 / RC_SIZE;
    float m1 = lc, m2 = lc * lc;
    [unroll]
    for (int k = 0; k < 8; k++)
    {
        float2 o = float2((k < 3) ? float(k - 1) : ((k < 5) ? ((k == 3) ? -1.0 : 1.0) : float(k - 6)),
                          (k < 3) ? -1.0 : ((k < 5) ? 0.0 : 1.0));
        float l = dot(Finite(tex2Dlod(sRaw, float4(uv + o * tpx, 0, 0)).rgb), LUMA);
        m1 += l;  m2 += l * l;
    }
    float nbMean = m1 / 9.0;
    float nbSigma = sqrt(max(m2 / 9.0 - nbMean * nbMean, 0.0));
    cur *= min(1.0, (nbMean + 3.0 * nbSigma + 0.001) / max(lc, 1.0e-4));   // firefly clamp before anything is accumulated
    lc = dot(cur, LUMA);
    ta = float4(cur, z);
    mom = float4(lc, lc * lc, 0, 1);
    if (!TemporalOn)
        return;

    ageOut = float4(1, 0, 0, 1);
    if (CamStateAt(4).x > 0.5)
        return;
    float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 uvH = HistoryUV(uv, fl.xy);
    if (any(uvH < 0.0) || any(uvH >= 1.0))
        return;

    float3 nCur = OctDecode(tex2Dlod(sGeoN, float4(uv, 0, 0)).xy);
    float guard = max(TemporalDepthGuard, 1e-3);
    const float conf = exp(-max(fl.z - 0.01, 0.0) * MotionRejection);
    // Sub-pixel depth wobble. An upscaler jitters the depth by a fraction of a pixel, and on an edge that moves the depth a texel reads
    // by the whole step; the history's depth then misses this pixel's by more than the guard although it is the same surface. With a
    // still camera and a confident match, a history depth that falls inside the range of this pixel's own 3 x 3 depths (sky left out)
    // is an edge that moved within the pixel, not a new surface: the depth test measures its distance to that range instead of to z,
    // and the normal test eases by the range's width. Where the range is just z (moving camera, no mismatch) both are as before; the
    // neighbours are read only where the centre tap mismatches. The colour is still held by the 3 x 3 clamp below.
    float zLo = z, zHi = z, slack = 0.0;
    {
        float still = (1.0 - smoothstep(0.02, 0.15, CamStateAt(4).y)) * conf;
        float mis = RelDepth(tex2Dlod(sHist, float4(uvH, 0, 0)).a, z) / guard;
        float relax = still * smoothstep(0.2, 0.5, mis);
        if (relax > 0.01)
        {
            float zMin = z, zMax = z;
            [unroll]
            for (int q = 0; q < 8; q++)
            {
                float2 oq = float2((q < 3) ? float(q - 1) : ((q < 5) ? ((q == 3) ? -1.0 : 1.0) : float(q - 6)),
                                   (q < 3) ? -1.0 : ((q < 5) ? 0.0 : 1.0));
                float zq = tex2Dlod(sGeoN, float4(uv + oq * tpx, 0, 0)).z;
                if (zq < SkyDepthThreshold)
                {
                    zMin = min(zMin, zq);
                    zMax = max(zMax, zq);
                }
            }
            zLo = lerp(z, zMin, relax);
            zHi = lerp(z, zMax, relax);
            slack = saturate((zHi - zLo) / (max(z, 1.0e-4) * guard));
        }
    }
    const float nThr = 0.6 - 0.15 * slack;
    float2 gp = uvH * RC_SIZE - 0.5;
    int2 i0 = int2(floor(gp));
    float2 f = gp - float2(i0);
    rc_float3 hSum = rc_float3(0, 0, 0);
    float2 mSum = float2(0, 0);
    float ageSum = 0.0;
    float agree = 0.0;
    [unroll]
    for (int j = 0; j < 4; j++)
    {
        int2 o = int2(j % 2, j / 2);
        float2 tuv = (float2(clamp(i0 + o, int2(0, 0), RC_MAX_TEXEL)) + 0.5) / RC_SIZE;
        float4 h4 = tex2Dlod(sHist, float4(tuv, 0, 0));
        float2 bw = lerp(1.0 - f, f, float2(o));
        float wj = bw.x * bw.y * saturate(1.0 - RelDepth(h4.a, clamp(h4.a, zLo, zHi)) / guard)
                 * saturate((dot(OctDecode(tex2Dlod(sGeoPrev, float4(tuv, 0, 0)).xy), nCur) - nThr) / 0.3);
        if (!IsBad(h4.rgb))
        {
            hSum += rc_float3(h4.rgb) * rc_float(wj);
            mSum += tex2Dlod(sMomPrev, float4(tuv, 0, 0)).rg * wj;
            ageSum += tex2Dlod(sAgePrev, float4(tuv, 0, 0)).r * wj;
            agree += wj;
        }
    }
    if (agree <= 1.0e-4)
        return;
    float3 h = float3(hSum) / agree;
    float2 hMom = mSum / agree;
    const float full = GIFrames();
    const float ageH = clamp(ageSum / agree, 0.0, full);

    float lp = dot(h, LUMA);
    // Noise of this pixel: from the accumulated moments once they exist, from the neighbourhood while the pixel is young.
    float varMom = max(hMom.y - hMom.x * hMom.x, 0.0);
    float varH = lerp(nbSigma * nbSigma, varMom, saturate((ageH - 1.0) / 3.0));
    float dz = 2.5 * sqrt(varH);                       // differences inside the pixel's own noise are not a light change
    float lsum = abs(lc) + abs(lp) + 0.002;
    float rise = max(lc - lp - dz, 0.0) / lsum;        // new light: the history is stale
    float drop = max(lp - lc - dz, 0.0) / lsum;        // light gone: missing data (rays that reached nothing) or a real occluder
    float escaped = raw.a;                             // the cascades' transmittance here
    float tol = max(TemporalLightGuard * CascadeGuardNear.x, 1e-3);
    float lightOk = saturate(1.0 - rise / tol) * saturate(1.0 - drop / (tol * (1.0 + 3.0 * escaped)));
    // A change of colour at the same brightness (a coloured light switched on, a surface changing hue) is a light change too.
    float2 chC = float2(0.5 * (cur.r - cur.b), 0.25 * (2.0 * cur.g - cur.r - cur.b));
    float2 chH = float2(0.5 * (h.r - h.b), 0.25 * (2.0 * h.g - h.r - h.b));
    float chromaStep = max(abs(chC.x - chH.x) + abs(chC.y - chH.y) - 1.5 * sqrt(varH), 0.0) / lsum;
    lightOk *= saturate(1.0 - chromaStep / (2.0 * tol));
    float continuity = saturate(agree) * lightOk;
    float kClamp = lerp(1.25, 8.0, conf);
    float lpC = clamp(lp, nbMean - kClamp * nbSigma - 0.0002, nbMean + kClamp * nbSigma + 0.0002);
    h *= (lp > 1.0e-5) ? lpC / lp : 1.0;
    float trust = lerp(0.5, 1.0, conf) * continuity;
    float w = (1.0 - 1.0 / min(ageH + 1.0, full)) * trust;
    // A thin feature with a slow or still camera keeps half as much history (it ghosts most where nothing else moves); history that
    // passed every guard never drops below one frame's share of the window, so a still picture keeps converging.
    w *= 1.0 - 0.5 * tex2Dlod(sThin, float4(uv, 0, 0)).r * (1.0 - smoothstep(0.1, 0.2, CamStateAt(4).y));
    if (lightOk > 0.5 && agree > 0.5 && ageH >= 1.0)
        w = max(w, 1.0 / full);
    float a = min(ageH * smoothstep(0.1, 0.4, continuity) + 1.0, full);
    ta = float4(lerp(cur, h, w), z);
    mom = float4(lerp(float2(lc, lc * lc), hMom, w), 0, 1);
    ageOut = float4(a, 0, 0, 1);
}

// ============================================================================
// Spatial denoise: variance-guided a-trous filter (SVGF, Schied et al. 2017), up to 5 passes at the effect resolution, run on the
// temporally accumulated light. 5 x 5 B-spline taps with the spacing doubling every pass (reach about +-30 texels at 4 passes, +-46 at
// 5). Edge stops: surface plane, normal, and colour weighted by the pixel's own noise (sqrt of variance, from the moments), so settled
// pixels stay sharp and noisy ones blur widely. Variance travels in alpha.
float4 AtrousCore(float2 uv, sampler2D src, int iter)
{
    // A pass beyond Denoise Iterations writes nothing: the passes alternate between two targets, and the last pass that ran left its
    // result in the one PS_Atrous4 reads (by the parity of the count), so no copy is needed.
    if (!GIPassOn() || iter >= DenoiseIterations)
        discard;
    float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
    float z = g.z;
    float4 c4 = tex2Dlod(src, float4(uv, 0, 0));
    float3 c = c4.rgb;
    float var = c4.a;
    float2 tpx = 1.0 / RC_SIZE;
    if (iter == 0 && z < SkyDepthThreshold)
    {
        float2 m = tex2Dlod(sMom, float4(uv, 0, 0)).rg;
        float ageA = max(tex2Dlod(sAge, float4(uv, 0, 0)).r, 1.0);
        float lc0 = dot(c, LUMA);
        float vF = max(m.y - m.x * m.x, 0.0);
        if (ageA < 3.0)
        {
            // Young pixel: its moments are not yet meaningful, the 3 x 3 spread stands in.
            float s1 = lc0, s2 = lc0 * lc0;
            [unroll]
            for (int k = 0; k < 8; k++)
            {
                float2 o = float2((k < 3) ? float(k - 1) : ((k < 5) ? ((k == 3) ? -1.0 : 1.0) : float(k - 6)),
                                  (k < 3) ? -1.0 : ((k < 5) ? 0.0 : 1.0));
                float l = dot(tex2Dlod(sTA, float4(uv + o * tpx, 0, 0)).rgb, LUMA);
                s1 += l;  s2 += l * l;
            }
            float mu = s1 / 9.0;
            float vS = max(s2 / 9.0 - mu * mu, 0.0);
            vF = lerp(vS, vF, saturate((ageA - 1.0) / 2.0));
        }
        var = vF / min(ageA, 12.0);   // variance of the accumulated mean
    }
    if (z >= SkyDepthThreshold)
        return float4(c, var);
    // Settled pixel (variance of its mean below 1e-9) in the third pass or later, with Denoise Variance Guide above 0.5: its colour
    // weight already shuts out any tap that differs, so the outer ring of taps (16 of the 24, the widest spacing) adds nothing but
    // reads. Only the inner 3 x 3 is read.
    const bool settled = iter >= 2 && DenoiseVarianceGuide > 0.5 && var < 1.0e-9;

    static const float KERN[3] = { 0.375, 0.25, 0.0625 };   // B3 spline: centre, +-1, +-2
    float sigma = sqrt(max(var, 0.0));
    float3 P = ViewPos(uv, z);
    float3 N = OctDecode(g.xy);
    float2 th = TanHalf();
    float tapFoot = max(TexelSize(z) * 1.5, 1e-6);
    float kernelShrink = 1.0 / (1.0 + z * DenoiseDepthScale);
    float stride = max(DenoiseStep * exp2(float(iter)) * kernelShrink, 0.35);

    rc_float3 crc = rc_float3(c), Nrc = rc_float3(N);
    float colorScale = DenoiseColorScale(c, sigma);
    rc_float3 sum = crc * rc_float(KERN[0] * KERN[0]);
    float wsum = KERN[0] * KERN[0];
    float vsum = wsum * wsum * var;
    [unroll]
    for (int dy = -2; dy <= 2; dy++)
    {
        [unroll]
        for (int dx = -2; dx <= 2; dx++)
        {
            if (dx == 0 && dy == 0)
                continue;
            if (!settled || max(abs(dx), abs(dy)) < 2)
            {
                float2 su = uv + float2(dx, dy) * stride * tpx;
                float4 t4 = tex2Dlod(src, float4(su, 0, 0));
                rc_float3 tc = rc_float3(t4.rgb);
                rc_float k = rc_float(KERN[abs(dx)] * KERN[abs(dy)]);
                rc_float w = k * DenoiseTapWeight(P, N, Nrc, z, tapFoot, th, su) * DenoiseColorWeight(tc, crc, colorScale);
                float vq = (iter == 0) ? var : t4.a;
                sum += tc * w;
                wsum += w;
                vsum += float(w * w) * vq;
            }
        }
    }
    float inv = 1.0 / max(wsum, 1e-6);
    return float4(float3(sum) * inv, vsum * inv * inv);
}

// Interpolation on the finished light (Interpolation Stage: After accumulation, After denoise). Where this pixel's rays found less than
// those around it on the same surface, 'c' takes the light around it: 6 taps spread over a disc of the probe spacing of each cascade that
// is filled, each counting by how much more its rays found. The disc turns from texel to texel and from cascade to cascade: four taps at
// fixed places left and right, above and below drew a cross of copies around every bright object. The hits themselves (Raw's
// transmittance) are only read.
float3 InterpolateLight(float3 c, float2 uv, sampler2D src, int stage)
{
    if (!Interpolation || InterpolationStage != stage)
        return c;
    float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
    float cover = 1.0 - tex2Dlod(sRaw, float4(uv, 0, 0)).a;
    if (g.z >= SkyDepthThreshold || cover > 0.95)
        return c;
    float2 th = TanHalf();
    float3 P = ViewPosT(uv, g.z, th);
    float3 N = OctDecode(g.xy);
    float foot = max(TexelSize(g.z) * 1.5, 1.0e-6);
    float turn = 6.2831853 * frac(52.9829189 * frac(dot(floor(uv * RC_SIZE), float2(0.06711056, 0.00583715))));
    [loop]
    for (int level = CRCGI_CASCADES - 1; level >= 0; level--)
    {
        float amount = PerCascade(InterpolateNear, InterpolateFar, level);
        if (amount <= 0.0)
            continue;
        float2 step = ProbeSpacing(level) / RC_SIZE;
        float3 sum = float3(0, 0, 0);
        float ws = 0.0, most = cover;
        float2 dir = float2(cos(turn + 2.3 * float(level)), sin(turn + 2.3 * float(level)));
        [unroll]
        for (int i = 0; i < 6; i++)
        {
            float2 su = uv + dir * (sqrt((float(i) + 0.5) / 6.0) * 1.3) * step;
            dir = float2(-0.7373688 * dir.x - 0.6754903 * dir.y, 0.6754903 * dir.x - 0.7373688 * dir.y);     // by the golden angle
            if (all(su >= 0.0) && all(su < 1.0))
            {
                float found = 1.0 - tex2Dlod(sRaw, float4(su, 0, 0)).a;
                float w = max(found - cover, 0.0) * float(DenoiseTapWeight(P, N, rc_float3(N), g.z, foot * ProbeSpacing(level), th, su));
                sum += tex2Dlod(src, float4(su, 0, 0)).rgb * w;
                ws += w;
                most = max(most, (w > 1.0e-4) ? found : 0.0);
            }
        }
        if (ws > 1.0e-4)
            c = lerp(c, sum / ws, amount * 0.5 * saturate(1.0 - cover / max(most, 0.02)));
    }
    return c;
}

// Bounce shaping, on what is shown only (after the denoise): Bounce Saturation, the colour filters, the Bounce Contrast Curve and the
// Dark Area Boost. None of it reaches the history or the multibounce, so none of it can compound between frames.
float3 ShapeGI(float3 gi, float2 uv)
{
    float3 s = BoostSaturation(gi, SaturationBoost);
    s = ApplyColorFilters(s);
    s = ApplyBounceCurve(s);
    if (DarkAreaBoost > 0.0)
    {
        // Extra GI on surfaces that are dark compared with the screen average.
        float rel = tex2Dlod(sRad, float4(uv, 0, 0)).a / max(tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x, 1.0e-3);
        s *= 1.0 + DarkAreaBoost * (1.0 - smoothstep(DarkAreaThreshold, DarkAreaThreshold * 2.0, rel));
    }
    return s;
}

void PS_Atrous0(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{
    uv = pos.xy / float2(RC_HALF_W, RC_HALF_H);
    o = AtrousCore(uv, sTALin, 0);
    float3 c = InterpolateLight(o.rgb, uv, sTALin, 1);
    float dl = dot(c - o.rgb, LUMA);
    o = float4(c, o.a + 0.25 * dl * dl);       // what was filled in counts as noise, so the next pass smooths the turn of the taps away
}
void PS_Atrous1(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, sDenTmp, 1); }
void PS_Atrous2(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, sDenTmp2, 2); }
void PS_Atrous3(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, sDenTmp, 3); }

// Shape the final GI (the last a-trous pass, when five are requested, runs here). Alpha: the image's luminance, for the upsample.
float4 PS_Atrous4(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    uv = pos.xy / float2(RC_HALF_W, RC_HALF_H);
    if (!GIPassOn())
        discard;
    float3 gi;
    [branch]
    if (DenoiseIterations == 0)
        gi = InterpolateLight(tex2Dlod(sTA, float4(uv, 0, 0)).rgb, uv, sTALin, max(InterpolationStage, 1));   // both late stages meet here
    else if (DenoiseIterations >= 5)
    {
        float4 filtered = AtrousCore(uv, sDenTmp2, 4);
        gi = InterpolateLight(filtered.rgb, uv, sDenTmp2, 2);
    }
    else if ((DenoiseIterations & 1) != 0)
        gi = InterpolateLight(tex2Dlod(sDenTmp, float4(uv, 0, 0)).rgb, uv, sDenTmp, 2);
    else
        gi = InterpolateLight(tex2Dlod(sDenTmp2, float4(uv, 0, 0)).rgb, uv, sDenTmp2, 2);
    return float4(ShapeGI(gi, uv), tex2Dlod(sLuma, float4(uv, 0, 0)).r);
}




// ----------------------------------------------------------------------------

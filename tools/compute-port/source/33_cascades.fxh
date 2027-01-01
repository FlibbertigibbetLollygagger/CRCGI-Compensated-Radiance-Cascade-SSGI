//! Cascades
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


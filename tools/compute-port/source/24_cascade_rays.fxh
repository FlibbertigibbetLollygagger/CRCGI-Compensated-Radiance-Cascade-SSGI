//! Cascade rays
// ----------------------------------------------------------------------------
// One cascade texel = one (probe, direction) pair. Everything that depends only on the probe (where it sits, its normal, how far
// its history can be trusted, the weights of its parents and of its history) is read from the probe tables (see PS_ProbeTable).
// ----------------------------------------------------------------------------

// How far last frame's history at a probe's position can be trusted: 0 = a new area, 1 = settled. The probe's depth and normal must
// match last frame's geometry where the picture moved from, and the history must be at least 4 frames old. The weakest of the three
// decides. The motion match is deliberately left out: its error measure follows the image noise, and a decision that flips with the
// noise switches probes between ray counts and jitter amounts from frame to frame, which is noise of its own.
// geomOk: the depth and normal match alone; age: the history's age in frames there (the temporal filter's, 0 for a new area).
// Sub-pixel depth wobble (any upscaler or TAA that jitters the depth): a history depth that falls inside the range of the depths of
// the probe's four lattice neighbours (on its own surface or edge, sky and far surfaces left out) is the same surface moved within
// the pixel, not a new one. Returns that range (zLo, zHi), just (d, d) with a moving camera or where the history depth matches
// (rel = the mismatch in guards); the four reads happen only on a mismatch with a still camera.
float2 ProbeDepthRange(float2 uv, float d, float rel)
{
    float still = (1.0 - smoothstep(0.02, 0.15, CamStateAt(4).y)) * smoothstep(0.2, 0.5, rel);
    float zLo = d, zHi = d;
    if (still > 0.01)
    {
        float g = max(TemporalDepthGuard, 1.0e-3);
        [unroll]
        for (int q = 0; q < 4; q++)
        {
            float2 o = (q < 2) ? float2(2 * q - 1, 0) : float2(0, 2 * q - 5);
            float zq = tex2Dlod(sGeoN, float4(uv + o / RC_SIZE, 0, 0)).z;
            if (zq < SkyDepthThreshold && RelDepth(zq, d) < 2.0 * g)
            {
                zLo = min(zLo, zq);
                zHi = max(zHi, zq);
            }
        }
        zLo = lerp(d, zLo, still);
        zHi = lerp(d, zHi, still);
    }
    return float2(zLo, zHi);
}

// wobble: how much of the history's depth mismatch that range explains (0..1); the probe damping reads it as jitter in the depth.
float ProbeHistoryValidAt(float2 uv, float3 n, float d, out float geomOk, out float age, out float wobble)
{
    geomOk = 0.0;
    age = 0.0;
    wobble = 0.0;
    float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 uvPrev = HistoryUV(uv, fl.xy);
    if (any(uvPrev < 0.0) || any(uvPrev >= 1.0))
        return 0.0;
    float4 gPrev = tex2Dlod(sGeoPrev, float4(uvPrev, 0, 0));
    float relRaw = RelDepth(gPrev.z, d) / max(TemporalDepthGuard, 1.0e-3);
    float2 zr = ProbeDepthRange(uv, d, relRaw);
    float relB = RelDepth(gPrev.z, clamp(gPrev.z, zr.x, zr.y)) / max(TemporalDepthGuard, 1.0e-3);
    float depthOk = saturate(1.0 - relB);
    wobble = saturate(relRaw) - saturate(relB);
    float normOk = saturate((dot(OctDecode(gPrev.xy), n) - 0.5) / 0.3);
    age = tex2Dlod(sAgePrev, float4(uvPrev, 0, 0)).r;
    geomOk = min(depthOk, normOk);
    return min(geomOk, saturate(age / 4.0));
}

// The probe table keeps, in one value, the history validity that sets the ray jitter (0..1, already damped on a settled still
// picture) and the Adaptive Ray Count's decision (0 = the setting, 1 = the most rays, for a new area, 2 = one ray
// fewer): hv + 2 x class.
float PackProbeState(float hvJitter, int rayClass) { return hvJitter + 2.0 * float(rayClass); }
int ProbeRayClass(float state) { return int(floor(state * 0.5)); }
float ProbeJitterValidity(float state) { return state - 2.0 * floor(state * 0.5); }

// The Adaptive Ray Count's decision, with hysteresis. A plain threshold on the validity (below one half: 4 rays) flipped probes
// whose depth match sat near it between ray counts from frame to frame, and the frame time with them. The decision now rests on
// the history's age, which the temporal filter resets where it rejects the history and which then climbs by one per frame: a new
// area traces 4 rays for its first 4 frames and then lets go, once, whatever the noise does. The depth and normal match alone
// starts it only when it is clearly broken (below a quarter). 'Save' drops a ray where the history is settled (older than the
// window's three quarters, matching above 0.8); each probe's threshold within 0.7 to 0.9 is its own (a fixed hash), so a whole area
// never switches at once.
int ProbeRayClassOf(int level, int2 probe, float geomOk, float age)
{
    if (AdaptiveRays == 0 || !TemporalOn)
        return 0;
    if (age < 4.0 || geomOk < 0.25)
        return 1;
    float h = frac(52.9829189 * frac(dot(float2(probe) + float(level) * 23.0, float2(0.06711056, 0.00583715))));
    if (AdaptiveRays == 2 && age >= 0.75 * GIFrames() && geomOk >= 0.7 + 0.2 * h)
        return 2;
    return 0;
}

// Probe tables of a cascade level: size, and one entry per probe.
float2 ProbeTableSize(int level) { return float2(RC_TEX_W / CascadeTile(level), RC_TEX_H / CascadeTile(level)); }

#if CRCGI_CASCADES >= 8
#define CRCGI_PT_FAR(KIND) \
    if (level == 6) return tex2Dlod(sPT6##KIND, u); \
    if (level >= 7) return tex2Dlod(sPT7##KIND, u);
#elif CRCGI_CASCADES == 7
#define CRCGI_PT_FAR(KIND) \
    if (level >= 6) return tex2Dlod(sPT6##KIND, u);
#else
#define CRCGI_PT_FAR(KIND)
#endif
#define CRCGI_PT_FETCH(NAME, KIND) \
float4 NAME(int level, int2 idx) \
{ \
    float4 u = float4((float2(idx) + 0.5) / ProbeTableSize(level), 0, 0); \
    if (level <= 0) return tex2Dlod(sPT0##KIND, u); \
    if (level == 1) return tex2Dlod(sPT1##KIND, u); \
    if (level == 2) return tex2Dlod(sPT2##KIND, u); \
    if (level == 3) return tex2Dlod(sPT3##KIND, u); \
    if (level == 4) return tex2Dlod(sPT4##KIND, u); \
    CRCGI_PT_FAR(KIND) \
    return tex2Dlod(sPT5##KIND, u); \
}
CRCGI_PT_FETCH(FetchPTG, G)
CRCGI_PT_FETCH(FetchPTW, W)
CRCGI_PT_FETCH(FetchPTH, H)
CRCGI_PT_FETCH(FetchPTR, R)

struct ProbeInfo
{
    bool ok;
    int2 texel;
    int2 probe;
    int2 cell;
    float3 n;
    float d;
    float3 T;
    float3 B;
    float2 uv;
    float hv;         // history validity of the probe for its ray jitter (1 when nothing reads it)
    int rayClass;     // the Adaptive Ray Count's decision (ProbeRayClassOf)
};

// Finds this texel's probe. ok = false if there is nothing to trace (sky / faded out).
ProbeInfo SetupProbe(int level, float2 uv)
{
    ProbeInfo p;
    int N = CascadeTile(level);
    p.texel = int2(floor(uv * CASC_SIZE));
    p.probe = p.texel / N;
    p.cell = p.texel - p.probe * N;

    float4 t = FetchPTG(level, p.probe);
    p.uv = t.xy;
    p.d = t.z;
    p.hv = ProbeJitterValidity(t.w);
    p.rayClass = ProbeRayClass(t.w);
    p.n = OctDecode(tex2Dlod(sGeoN, float4(p.uv, 0, 0)).xy);
    BuildFrame(p.n, p.T, p.B);
    p.ok = (p.d < SkyDepthThreshold) && (GetDistanceFade(p.d) > 0.001);
    return p;
}

// Adaptive Ray Count: rays per cell for this probe (the decision of ProbeRayClassOf, made once per probe in its table): a new area
// traces 4 rays; 'Save' traces one fewer once the history is settled.
int ProbeRayCount(ProbeInfo p)
{
    int n = (RaysPerCell >= 4) ? 4 : 2;
    if (AdaptiveRays == 0 || !TemporalOn)
        return n;
    if (p.rayClass == 1)
        return 4;
    return (p.rayClass >= 2) ? n - 1 : n;
}

// The shared part of every sub-ray of probe p in cascade 'level' (RayShared).
RayShared RaySharedOf(int level, ProbeInfo p, int count)
{
    RayShared L;
    L.th = TanHalf();
    L.pixA = PixelAngleT(L.th);
    CascadeInterval(level, L.rStart, L.rLen, L.g);
    // Cascades 4 and up (level 3+) cover the longest intervals with the same step count: 2 steps more keep their step length
    // from skipping the surfaces a probe sees between frames.
    L.steps = (level < 2) ? StepsNear : ((level >= 3) ? StepsFar + 2 : StepsFar);
    L.stepLen = L.rLen / float(L.steps);
    L.coneScale = ConeFootprint * 2.0 / float(CascadeTile(level));
    // Smallest cone mip of the coarse cascades (level 2+), from the probe's own footprint: about a sixth of its tile (2^(log2 N
    // - 2.5): mip 0.5, 1.5, 2.5 for tiles of 8, 16, 32). Their probes sit many pixels apart and each ray stands for a whole direction
    // cell, so a ray that reads single texels of the scene changes its light with every pixel the picture moves, which is the
    // stationary flicker of the far cascades. Works with any Radiance Cone Blur (0 included); Max Cone Mip still caps it.
    L.coneMinLod = (level >= 2) ? max(log2(ProbeSpacing(level)) - 2.5, 0.0) : 0.0;
    L.reachInv = 1.0 / max(CascadeEnd(CRCGI_CASCADES - 1), 1.0e-3);
    L.softness = max(DepthSeparationSoftness, 0.02);
    L.sepFar = 1.0 + DepthSeparationFarRelax * float(level);
    L.lodp = int(clamp(floor(log2(max(L.stepLen * RES_SCALE / RC_DIV, 1.0))), 1.0, 3.0));
    L.jitAmt = min(TemporalJitter * PerCascade(CascadeJitterNear, CascadeJitterFar, level), 1.0);
    if (CascadeAccumulates(level) && level >= 2)
        L.jitAmt = max(L.jitAmt, FarJitterOf(level));
    if (TemporalOn && L.jitAmt > 0.0)
        L.jitAmt *= lerp(0.15, 1.0, p.hv);   // young / rejected history -> near-deterministic rays, no grain
    L.pose = float4(0, 0, 0, 1);
    L.camAt = float3(0, 0, 0);
    if (OffscreenCanvas == 3)
    {
        L.pose = CamPoseAt(0);
        float4 at = CamPoseAt(1);
        L.camAt = (at.w > 0.5) ? float3(0, 0, 0) : at.xyz;             // the anchor just moved to the camera
    }
    L.r2T = float2(0.0, 0.0);
    if (TemporalOn && L.jitAmt > 0.0 && count != 4)
    {
        float ignT = frac(52.9829189 * frac(dot(float2(p.texel) + float2(11.0, 29.0) * float(level), float2(0.06711056, 0.00583715))));
        L.r2T = frac(float2(ignT, frac(ignT * 7.31 + 0.37)) + float(framecount % 16) * float2(0.7548776662, 0.5698402910));
    }
    return L;
}

// One stratified sub-ray of this texel's cell. 0 = escaped, 1 = hit, 2 = blocked, 3 = border / canvas pick-up.
int TraceSub(int level, int sub, int count, ProbeInfo p, RayShared L, out float3 hitRad, out float hitW)
{
    int N = CascadeTile(level);

    // Where the sub-rays sit in the cell: one ray in the middle, 2 and 4 rays on the 2 x 2 quadrant centres, 3 rays on the rank-1
    // lattice (1/6, 1/6), (1/2, 5/6), (5/6, 1/2). That lattice covers the cell evenly and is centred on it; three of the four quadrant
    // centres would leave one quadrant out and pull every cell's mean direction towards the opposite corner.
    float2 subOff = float2(0.5, 0.5);
    if (count == 3)
        subOff = (sub == 0) ? float2(1.0 / 6.0, 1.0 / 6.0) : ((sub == 1) ? float2(0.5, 5.0 / 6.0) : float2(5.0 / 6.0, 0.5));
    else if (count > 1)
        subOff = (sub == 0) ? float2(0.25, 0.25) : ((sub == 1) ? float2(0.75, 0.75)
               : ((sub == 2) ? float2(0.75, 0.25) : float2(0.25, 0.75)));

    // Ray start offset: interleaved gradient noise of the texel, static unless Ray Jitter Accumulation moves it each frame.
    float ign = frac(52.9829189 * frac(dot(float2(p.texel) + float2(11.0, 29.0) * float(level)
                                              + float2(37.0, 17.0) * float(sub), float2(0.06711056, 0.00583715))));
    float jitSel = 0.1 + 0.8 * ign;
    float2 dOff = float2(0.0, 0.0);
    float jitAmt = L.jitAmt;            // (young / rejected history: near-deterministic rays, no grain; see RaySharedOf)
    if (TemporalOn && jitAmt > 0.0)
    {
        // Low-discrepancy (R2) rotation per frame: the temporal history averages the samples. Directions move within their
        // own cell, so the merge between cascades still sees the same cells.
        float2 r2 = frac(float2(ign, frac(ign * 7.31 + 0.37)) + float(framecount % 16) * float2(0.7548776662, 0.5698402910));
        jitSel = lerp(jitSel, 0.1 + 0.8 * r2.x, jitAmt);
        if (count == 4)
            dOff = (r2 - 0.5) * (0.5 / float(N)) * jitAmt;   // each of the four rays moves within its own quadrant
        else
        {
            // Any other count: the whole pattern moves together (one shift per texel, so the rays keep their spacing) by up to a whole
            // cell, wrapping around the cell's edges. Over a few frames every part of the cell is sampled; a quarter-cell range never
            // reaches the corners of a one-ray cell or the empty quadrants of a two-ray cell.
            subOff = frac(subOff + (L.r2T - 0.5) * jitAmt);   // (L.r2T: the texel's shift this frame, see RaySharedOf)
        }
    }

    float jit = lerp(0.5, jitSel, StartJitterAmount);
    float2 xi = (float2(p.cell) + subOff) / float(N) + dOff;

    float3 D = DirFromXi(xi, p.n, p.T, p.B);
    int r = MarchRay(p.uv, p.d, p.n, D, level, jit, L, hitRad, hitW);
    // Past the last cascade there is only the sky, unless the world-space canvas remembers a wall or a ceiling there.
    [branch]
    if (level == CRCGI_CASCADES - 1 && r == 0 && OffscreenCanvas == 3 && SkyEnclosure > 0.0 && CascadeDebugLevel == 0)
        r = CanvasEscape(p.uv, p.d, D, L, hitRad, hitW);
    return r;
}

// All sub-rays of this texel's cell. rgb = mean hit radiance, a = fraction of rays that escaped.
float4 TraceCell(int level, ProbeInfo p)
{
    rc_float3 hitSum = rc_float3(0, 0, 0);
    float misses = 0.0;
    int count = ProbeRayCount(p);
    RayShared L = RaySharedOf(level, p, count);   // once per probe, not per sub-ray
    [loop]
    for (int sub = 0; sub < 4; sub++)
    {
        if (sub >= count)
            break;
        float3 hr;
        float hw;
        int r = TraceSub(level, sub, count, p, L, hr, hw);
        if (r == 0)
            misses += 1.0;
        else
        {
            // hit (1), blocked (2, hr = 0) or border / canvas pick-up (3): the part of the ray the result does not
            // account for (cross-fade zone, partial pick-up) still counts as escaped and goes to the parent cascade.
            hitSum += rc_float3(hr);
            misses += 1.0 - hw;
        }
    }
    float inv = 1.0 / float(max(count, 1));
    return float4(float3(hitSum) * inv, misses * inv);
}


// ----------------------------------------------------------------------------
// Merge: this ray's 4 child directions, looked up in the 4 bilinearly-weighted parent probes
// (re-expressed in each parent's own hemisphere frame). One copy per parent cascade, because a pass
// may not reference the texture it renders to.
// ----------------------------------------------------------------------------

// Merge Visibility: is the straight segment from the child probe (A, cascade 'level', normal nA) to a parent probe (B) clear? Three
// points along it (interpolated in view space, then projected) are compared with the depth buffer; a surface that sticks out in
// front of the segment by more than the tolerance blocks it, as far back as the object there is thick. Returns 1 = clear, down to 1 - Merge Visibility = hidden.
// The probes of the coarse cascades are far apart (a parent 16+ texels away), and one texel at a quarter of that distance jumps over
// a wall or a step. So from the second merge on, the pyramid footprint that covers a quarter of the spacing is tested as four quarters,
// each by the nearest surface in it, and the point is blocked by the share of quarters that block. (The nearest surface of the whole
// footprint let one blade of grass stand for all of it.) With the cascade (kC: 0 for the first merge, 1 from the fourth) the tolerance
// tightens a little (down to 0.9 of it: a flat road falsely blocked itself at any stricter value once the depth carried 0.3 % of jitter
// noise) and a surface only blocks if it is also in front of the nearest depth the child's tangent plane reaches inside the footprint
// (the plane's depth is 1 / (n . ray), linear in the footprint), so a floor, flat or sloped, does not shadow itself.
// A surface starts to block at 1x the tolerance and does so fully at 4x. Emitter Influence: Visibility: a blocker that is itself a light
// source does not hide the light behind it by that much.
float SegmentBlock(float zRef, float zs, float body, float tolZ, float z)
{
    // The object there is only as deep as its measured thickness: a segment that passes farther behind it than that is clear (two
    // probes on the wall behind a pillar still see each other). Fades out from 1x to 2x the thickness.
    float through = 1.0 - saturate((z - zs) / body - 1.0);
    return smoothstep(1.0, 4.0, (zRef - zs) / tolZ) * through;
}
float SegmentVisibility(int level, float3 nA, float2 uvA, float zA, float2 uvB, float zB)
{
    if (MergeVisibility <= 0.0 || zB >= SkyDepthThreshold)
        return 1.0;
    float2 th = TanHalf();
    float3 A = ViewPosT(uvA, zA, th);
    float3 B = ViewPosT(uvB, zB, th);
    float kC = saturate(float(level) / 3.0);
    float tol = max(MergeVisibilityTolerance, 1.0e-3);
    tol = max(tol * lerp(1.0, max(tol / 0.3, 0.9), kC), 1.0e-3);   // at most 10 % stricter: the depth's own noise (a jittered buffer) sets the floor
    int lodp = clamp(int(log2(max(0.25 * ProbeSpacing(level + 1), 1.0)) + 0.5), 1, 3);   // 2, 4 or 8 texels
    float2 ext = 0.5 * exp2(float(lodp)) / RC_SIZE;                                           // half the footprint, in uv
    float2 gq = abs(2.0 * th * nA.xy);
    float dA = abs(dot(A, nA));
    float occ = 0.0;
    [unroll]
    for (int i = 1; i <= 3; i++)
    {
        float3 P = lerp(A, B, float(i) * 0.25);
        float2 u = P.xy / (P.z * th) * 0.5 + 0.5;
        float thick = tex2Dlod(sGeoN, float4(u, 0, 0)).w;
        float tolZ = tol * P.z;
        float block = 0.0;
        if (level == 0)
        {
            float zs = GeoDepth(u);
            block = SegmentBlock(P.z, zs, min(thick, HitThicknessCap * zs) + tolZ, tolZ, P.z);
        }
        else
        {
            float q = abs(dot(nA, ViewPosT(u, 1.0, th)));
            float zPlane = dA / max(q + dot(gq, ext), 1.0e-4);
            float zRef = lerp(P.z, min(P.z, zPlane), kC);
            [unroll]
            for (int j = 0; j < 4; j++)
            {
                float2 uq = u + (float2(j % 2, j / 2) - 0.5) * ext;
                float zs = (lodp <= 1) ? GeoDepth(uq) : PyrMinMax(lodp - 1, uq).x;
                block += 0.25 * SegmentBlock(zRef, zs, min(thick, HitThicknessCap * zs) + tolZ, tolZ, P.z);
            }
        }
        [branch]
        if (block > occ && EmitterVisibilityInfluence > 0.0)
            block *= 1.0 - EmitterVisibilityInfluence * EmitterFactor(tex2Dlod(sRad, float4(u, 0, float(lodp - 1))).a);
        occ = max(occ, block);
    }
    return 1.0 - MergeVisibility * occ;
}

// The 4 segment visibilities of a probe's parents travel in the probe table as one number (table R, w): each as the blocked share
// 1 - visibility in 6 bits (0..63), the four side by side in 24 bits, which a float holds exactly. 0 = all four clear, which is also what
// a probe without a merge (top cascade, off-surface) stores; 63 decodes to exactly 0, so a fully hidden parent adds nothing.
float PackParentVisibility(float4 vis)
{
    float4 q = round(saturate(1.0 - vis) * 63.0);
    return q.x + 64.0 * q.y + 4096.0 * q.z + 262144.0 * q.w;
}

float4 UnpackParentVisibility(float bits)
{
    float4 q;
    float t = bits;
    q.x = t - 64.0 * floor(t / 64.0);
    t = floor(t / 64.0);
    q.y = t - 64.0 * floor(t / 64.0);
    t = floor(t / 64.0);
    q.z = t - 64.0 * floor(t / 64.0);
    q.w = floor(t / 64.0);
    return saturate(1.0 - q / 63.0) * step(q, float4(62.5, 62.5, 62.5, 62.5));
}

// The 4 parent probes of a child probe: index of the first one and the bilinear position between them.
void ParentGrid(int level, int2 probe, out int2 i0, out float2 f, out int2 maxProbe)
{
    int Np = CascadeTile(level + 1);
    maxProbe = int2(RC_TEX_W / Np - 1, RC_TEX_H / Np - 1);
    float2 gp = (float2(probe) - 0.5) * 0.5;
    i0 = int2(floor(gp));
    f = gp - float2(i0);
}

// Interpolation, before accumulation and denoise: where the probes that are read together found very different amounts (one hit something,
// the next one missed it), the light is the average of all of them on the surface instead of leaning on the nearest one, so a gap
// takes the light around it. Whether that happens depends on the group, never on a single probe, and the weights add up to the same: what
// a gap gains, the probes around it give, and the light as a whole stays the same (handing a gap's share to the lit probes instead adds
// light at every cascade and every bounce). Returns how uneven the group is, times the cascade's Interpolate, from the mean and the mean
// square of its brightness (their spread over the mean: 1 for a probe that found a lit surface next to one that found nothing in the
// same direction). Each probe counts by its place too, so a bright one at the edge of the group, about to leave it, has no say: the
// least and the most of the group switched the filling on in whole 2 x 2 squares around a lamp. (The visibility says less: the farther
// cascades are already in it, and indoors every ray ends somewhere.)
float InterpolationGap(float mean, float mean2, float amount)
{
    return amount * saturate(sqrt(max(mean2 - mean * mean, 0.0)) / (mean + 1.0e-4));
}
// The light of 4 parent probes with weights w; its gaps filled. 'even' weighs them by surface alone, times how far inside the group each
// lies (min(4 x its bilinear weight, 1)): even in the middle, nothing at the border, so neighbouring groups meet without a step.
float3 FillGaps(float4 v[4], float4 w, float4 even, float amount, float3 plain)
{
    const float4 one = float4(1, 1, 1, 1);
    even *= step(1.0e-6, w);
    float sum = dot(even, one);
    if (sum <= 1.0e-9)
        return plain;
    float4 lum = float4(dot(v[0].rgb, LUMA), dot(v[1].rgb, LUMA), dot(v[2].rgb, LUMA), dot(v[3].rgb, LUMA));
    float gap = InterpolationGap(dot(even, lum) / sum, dot(even, lum * lum) / sum, amount);
    even *= dot(w, one) / sum;
    return lerp(plain, v[0].rgb * even.x + v[1].rgb * even.y + v[2].rgb * even.z + v[3].rgb * even.w, gap);
}
float InterpolationAmount(int level)
{
    return (Interpolation && InterpolationStage == 0) ? PerCascade(InterpolateNear, InterpolateFar, level) : 0.0;
}

// The merge of one texel. The parent weights (probe weight x bilinear weight) and the parents' segment visibilities come from the probe
// table; the parents' frames are rebuilt from their normals. A parent adds its light x weight x visibility, and the sum is divided by the
// weights alone: a hidden parent takes its share of the light away instead of handing it to the visible ones (no leak around corners).
#define CRCGI_DEFINE_MERGE(NAME, PARENT_SAMPLER) \
float4 NAME(int level, ProbeInfo p) \
{ \
    int N = CascadeTile(level); \
    int Np = CascadeTile(level + 1); \
    int2 i0, maxProbe; \
    float2 f; \
    ParentGrid(level, p.probe, i0, f, maxProbe); \
    float4 wv = FetchPTW(level, p.probe); \
    float pW[4] = { wv.x, wv.y, wv.z, wv.w }; \
    float4 vv = UnpackParentVisibility(FetchPTR(level, p.probe).w); \
    float pV[4] = { vv.x, vv.y, vv.z, vv.w }; \
    int2 pIdx[4]; \
    float3 pT[4]; \
    float3 pB[4]; \
    float3 pN[4]; \
    [unroll] \
    for (int j = 0; j < 4; j++) \
    { \
        int2 idx = clamp(i0 + int2(j % 2, j / 2), int2(0, 0), maxProbe); \
        float3 nQ = OctDecode(tex2Dlod(sGeoN, float4(FetchPTG(level + 1, idx).xy, 0, 0)).xy); \
        float3 tt, bt; \
        BuildFrame(nQ, tt, bt); \
        pIdx[j] = idx; \
        pN[j] = nQ; \
        pT[j] = tt; \
        pB[j] = bt; \
    } \
    float fill = InterpolationAmount(level + 1); \
    float4 bil = float4((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y), (1.0 - f.x) * f.y, f.x * f.y); \
    float4 even4 = float4(pW[0] * pV[0], pW[1] * pV[1], pW[2] * pV[2], pW[3] * pV[3]) / max(bil, 1.0e-3) * saturate(4.0 * bil); \
    float4 acc = float4(0, 0, 0, 0); \
    [unroll] \
    for (int k = 0; k < 4; k++) \
    { \
        float2 kk = float2(k % 2, k / 2); \
        float3 Dk = DirFromXi((float2(p.cell) + 0.25 + 0.5 * kk) / float(N), p.n, p.T, p.B); \
        float4 sumV = float4(0, 0, 0, 0); \
        float sumW = 0.0; \
        float4 v4[4]; \
        float4 seen4 = float4(0, 0, 0, 0); \
        [unroll] \
        for (int j2 = 0; j2 < 4; j2++) \
        { \
            float3 lp = float3(dot(Dk, pT[j2]), dot(Dk, pB[j2]), dot(Dk, pN[j2])); \
            v4[j2] = float4(0, 0, 0, 0); \
            if (lp.z > MergeHorizon) \
            { \
                float2 fc = clamp(DiskToSquare(lp.xy) * float(Np), float2(0.5, 0.5), float2(float(Np) - 0.5, float(Np) - 0.5)); \
                float2 cc = BilinearDirectionMerge ? fc : (floor(fc) + 0.5); \
                float4 uvq = float4((float2(pIdx[j2] * Np) + cc) / CASC_SIZE, 0, 0); \
                float4 v = tex2Dlod(PARENT_SAMPLER, uvq); \
                sumV += v * (pW[j2] * pV[j2]); \
                sumW += pW[j2]; \
                v4[j2] = v; \
                seen4 += (int4(j2, j2, j2, j2) == int4(0, 1, 2, 3)) ? float4(1, 1, 1, 1) : float4(0, 0, 0, 0); \
            } \
        } \
        if (fill > 0.0 && sumW > 1.0e-9) \
            sumV.rgb = FillGaps(v4, float4(pW[0] * pV[0], pW[1] * pV[1], pW[2] * pV[2], pW[3] * pV[3]) * seen4, even4, fill, sumV.rgb); \
        float4 q = (sumW > 1e-9) ? (sumV / sumW) : float4(0, 0, 0, 1); \
        acc += q; \
    } \
    acc *= 0.25; \
    return acc; \
}

// Cone responses (Hunt-Pointer-Estevez) from linear sRGB and back.
float3 ToCones(float3 c)
{
    return float3(dot(c, float3(0.31399, 0.63951, 0.04650)), dot(c, float3(0.15537, 0.75789, 0.08670)), dot(c, float3(0.01775, 0.10945, 0.87257)));
}
float3 FromCones(float3 l)
{
    return float3(dot(l, float3(5.47221, -4.64196, 0.16964)), dot(l, float3(-1.12524, 2.29317, -0.16789)), dot(l, float3(0.02980, -0.19318, 1.16365)));
}

// Color transfer of one merge: a von Kries adaptation of the merged light (own + far) toward the white of its colourful parts,
// weighted by saturation times luminance, at unchanged luminance. The degree is 2 (MergeColorCarry^steps - 1) times the share of
// the light those parts make up, so a small coloured source cannot tint a large neutral field. The cone gains move the chromaticity
// between what is there, never past the most saturated part, so repeated merges cannot run away. Below 1 it greys.
float3 ColorCarry(float3 own, float3 far, float steps)
{
    float3 L = own + far;
    float lum = dot(L, LUMA);
    float gain = pow(MergeColorCarry, steps);
    if (lum <= 1.0e-7 || abs(gain - 1.0) < 1.0e-4)
        return L;
    if (gain < 1.0)
        return lerp(lum.xxx, L, gain);
    float lo = dot(own, LUMA), lf = dot(far, LUMA);
    float wo = lo * (max(own.r, max(own.g, own.b)) - min(own.r, min(own.g, own.b))) / max(max(own.r, max(own.g, own.b)), 1.0e-6);
    float wf = lf * (max(far.r, max(far.g, far.b)) - min(far.r, min(far.g, far.b))) / max(max(far.r, max(far.g, far.b)), 1.0e-6);
    if (wo + wf <= 1.0e-9)
        return L;
    float3 white = (own * wo + far * wf) / (wo + wf);
    float k = saturate(2.0 * (gain - 1.0)) * saturate((lo * wo + lf * wf) / ((wo + wf) * lum));
    float3 cones = ToCones(L);
    float3 toWhite = max(ToCones(white), 1.0e-6) / max(dot(white, LUMA), 1.0e-6);
    float3 fromWhite = max(cones, 1.0e-6) / lum;
    float3 adapted = max(FromCones(cones * pow(toWhite / fromWhite, k)), 0.0);
    return adapted * (lum / max(dot(adapted, LUMA), 1.0e-7));
}

// Adds the parent's light to a cascade's own interval: r.rgb is the light of the rays the interval blocked, r.a the share it did not
// block. From Energy Carry From Cascade on, once per 4x step in distance: the parent's light gets the energy gain
// MergeEnergyCarry^steps (compounding toward the near cascades), and the merged light the color transfer above.
float4 MergeInterval(int level, float4 r, float4 parent)
{
    if (level + 2 < EnergyCarryStart)                       // the parent is cascade level + 2 (1 = nearest)
        return float4(r.rgb + parent.rgb * r.a, parent.a * r.a);
    float steps = 0.5 * log2(max(CascadeEnd(level + 1) / max(CascadeEnd(level), 1.0e-3), 1.0));
    float3 far = max(parent.rgb, 0.0) * (pow(MergeEnergyCarry, steps) * r.a);
    return float4(ColorCarry(max(r.rgb, 0.0), far, steps), parent.a * r.a);
}

CRCGI_DEFINE_MERGE(MergeParent_0, sC1)
CRCGI_DEFINE_MERGE(MergeParent_1, sC2)
CRCGI_DEFINE_MERGE(MergeParent_2, sC3)
CRCGI_DEFINE_MERGE(MergeParent_3, sC4)
CRCGI_DEFINE_MERGE(MergeParent_4, sC5)
#if CRCGI_CASCADES >= 7
CRCGI_DEFINE_MERGE(MergeParent_5, sC6)
#endif
#if CRCGI_CASCADES >= 8
CRCGI_DEFINE_MERGE(MergeParent_6, sC7)
#endif


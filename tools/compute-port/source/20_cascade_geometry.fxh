//! Cascade geometry
// ----------------------------------------------------------------------------
// Hemisphere / cascade geometry helpers
// ----------------------------------------------------------------------------

// Probe tile size (directions per axis) of a cascade: 2, 4, 8, 16, 32, 64, 128, 256.
int CascadeTile(int level)
{
    return int(RC_BASE_TILE) << max(level, 0);
}

// Accumulated cascades (Far Cascades: Accumulate From): own history, per-frame jitter, longer accumulation.
int FarStartLevel() { return clamp(FarAccumStart - 1, 1, CRCGI_CASCADES - 1); }
// One cascade's value of a per-cascade setting (level 0 = the nearest). Cascades 7 and 8 use the sixth's.
float PerCascade(float3 near, float3 far, int level)
{
    float3 v = (level < 3) ? near : far;
    int i = (level < 3) ? level : level - 3;
    return (i == 0) ? v.x : (i == 1) ? v.y : v.z;
}
// Frames accumulated by the final light (cascade 1's own number) and by the cascades that keep their own history: Frames Accumulated x
// Growth ^ (steps past the start + 1) x the cascade's own multiplier, at most 64.
float GIFrames() { return clamp(TemporalFrames * CascadeFramesNear.x, 1.0, 64.0); }
float CascadeFrames(int level)
{
    return min(TemporalFrames * pow(max(FarAccumGrowth, 1.0), float(level - FarStartLevel() + 1)) * PerCascade(CascadeFramesNear, CascadeFramesFar, level), 64.0);
}
bool CascadeAccumulates(int level) { return TemporalOn && level >= FarStartLevel() && CascadeFrames(level) > 1.0; }
float FarJitterOf(int level) { return min(FarJitter * PerCascade(CascadeJitterNear, CascadeJitterFar, level), 1.0); }

// Shirley-Chiu concentric map, unit square -> unit disk. Cells of a finer tile nest exactly inside
// cells of a coarser one, which the merge relies on.
float2 SquareToDisk(float2 xi)
{
    float2 o = xi * 2.0 - 1.0;
    float r, theta;
    if (abs(o.x) > abs(o.y))
    {
        r = o.x;
        theta = (RC_PI * 0.25) * (o.y / ((abs(r) > 1e-6) ? r : 1e-6));
    }
    else
    {
        r = o.y;
        theta = RC_PI * 0.5 - (RC_PI * 0.25) * (o.x / ((abs(r) > 1e-6) ? r : 1e-6));
    }
    return r * float2(cos(theta), sin(theta));
}

// Exact inverse of SquareToDisk.
float2 DiskToSquare(float2 d)
{
    float r = length(d);
    if (r < 1e-6)
        return float2(0.5, 0.5);

    float phi = atan2(d.y, d.x);
    if (phi < -RC_PI * 0.25)
        phi += 2.0 * RC_PI;

    float a, b;
    if (phi < RC_PI * 0.25)
    {
        a = r;
        b = a * phi / (RC_PI * 0.25);
    }
    else if (phi < RC_PI * 0.75)
    {
        b = r;
        a = (RC_PI * 0.5 - phi) * b / (RC_PI * 0.25);
    }
    else if (phi < RC_PI * 1.25)
    {
        a = -r;
        b = a * (phi - RC_PI) / (RC_PI * 0.25);
    }
    else
    {
        b = -r;
        a = (RC_PI * 0.5 - (phi - RC_PI)) * b / (RC_PI * 0.25);
    }
    return float2(a, b) * 0.5 + 0.5;
}

// Branch-free orthonormal basis (Duff et al.). Works for every unit normal.
void BuildFrame(float3 n, out float3 t, out float3 b)
{
    float s = (n.z >= 0.0) ? 1.0 : -1.0;
    float a = -1.0 / (s + n.z);
    float bb = n.x * n.y * a;
    t = float3(1.0 + s * n.x * n.x * a, s * bb, -s * n.x);
    b = float3(bb, s + n.y * n.y * a, -n.y);
}

// Cosine-weighted direction for a cell of the probe's direction tile.
float3 DirFromXi(float2 xi, float3 n, float3 t, float3 b)
{
    float2 d = SquareToDisk(xi);
    float lz = sqrt(max(0.0, 1.0 - dot(d, d)));
    return t * d.x + b * d.y + n * lz;
}

float4 FetchC0(int2 texel) { return tex2Dlod(sC0, float4((float2(texel) + 0.5) / CASC_SIZE, 0, 0)); }

// Geometry of one cascade-resolution texel: xy = octahedral normal, z = full-precision depth, w = thickness.
float4 FetchGeoTexel(int2 texel)
{
    float2 u = (float2(texel) + 0.5) / RC_SIZE;
    float4 gn = tex2Dlod(sGeoN, float4(u, 0, 0));
    return float4(gn.xy, tex2Dlod(sGeoZ, float4(u, 0, 0)).r, gn.w);
}
float GeoDepth(float2 uv) { return tex2Dlod(sGeoZ, float4(uv, 0, 0)).r; }

// Geometry of a cascade probe: one of five candidate texels of its tile (the centre and four taps a quarter tile away, at least one
// texel). The probe must sit somewhere it stays when the camera, a character or the wind moves the picture by a pixel. Two kinds of
// texel do not: thin features (poles, branches, wires, grass, marked by the Prep pass) cover a texel in one frame and miss it in the
// next, and the sky is no surface at all. A probe that jumps onto and off a pole re-traces from a different surface every frame, which
// is what made the cascade samples crawl along thin objects whenever anything moved. So the candidates are ranked: a solid surface
// first, then a thin feature, then the sky. Among the best rank the fine cascades keep the centre when it qualifies, the coarse ones
// (tile 8 texels and up, probes 16+ pixels apart) take the median depth, so they do not jump between a near and a far wall either.
// A thin feature takes its light from the solid probes around it (the gather weighs probes by surface agreement and falls back to
// them), which changes smoothly as it moves.
// The cascade texel at the middle of a probe's tile, and that tile's width in cascade texels (the grid may be finer than the geometry).
int2 ProbeCentre(int level, int2 probe)
{
    int N = CascadeTile(level);
#if CRCGI_PROBE_DENSITY == 100
    return min(probe * N + N / 2, RC_MAX_TEXEL);
#else
    return min(((2 * probe + 1) * N * int2(RC_HALF_W, RC_HALF_H)) / (2 * int2(RC_GRID_W, RC_GRID_H)), RC_MAX_TEXEL);
#endif
}
float ProbeSpacing(int level) { return float(CascadeTile(level)) / RC_DENSITY; }

float ProbeRank(float4 g, float2 u)
{
    if (g.z >= SkyDepthThreshold)
        return 2.0;
    return (tex2Dlod(sThin, float4(u, 0, 0)).r >= 0.5) ? 1.0 : 0.0;
}

// The stable candidate pick of a probe: the 5 candidates sit around the unjittered tile centre, so the pick (and the surface the
// probe traces from) does not change from frame to frame on a still picture.
void ProbePick(int level, int2 probe, out float4 g, out int2 texel, out float rank)
{
    int2 pc = ProbeCentre(level, probe);
    int q = max(int(ProbeSpacing(level) * 0.25), 1);
    int2 t[5];
    t[0] = pc;
    t[1] = clamp(pc + int2(q, 0), int2(0, 0), RC_MAX_TEXEL);
    t[2] = clamp(pc - int2(q, 0), int2(0, 0), RC_MAX_TEXEL);
    t[3] = clamp(pc + int2(0, q), int2(0, 0), RC_MAX_TEXEL);
    t[4] = clamp(pc - int2(0, q), int2(0, 0), RC_MAX_TEXEL);
    float4 gc[5];
    float rk[5];
    float best = 2.0;
    [unroll]
    for (int i = 0; i < 5; i++)
    {
        gc[i] = FetchGeoTexel(t[i]);
        rk[i] = ProbeRank(gc[i], (float2(t[i]) + 0.5) / RC_SIZE);
        best = min(best, rk[i]);
    }
    int pick = 0;
    if (level >= 2 || rk[0] > best)
    {
        // Lower median depth of the candidates of the best rank (ties broken by index, so exactly one candidate qualifies).
        int cnt = 0;
        [unroll]
        for (int i2 = 0; i2 < 5; i2++)
            cnt += (rk[i2] == best) ? 1 : 0;
        int target = (cnt - 1) / 2;
        [unroll]
        for (int i3 = 0; i3 < 5; i3++)
        {
            int below = 0;
            [unroll]
            for (int j3 = 0; j3 < 5; j3++)
                below += (rk[j3] == best && (gc[j3].z < gc[i3].z || (gc[j3].z == gc[i3].z && j3 < i3))) ? 1 : 0;
            if (rk[i3] == best && below == target)
                pick = i3;
        }
    }
    g = gc[0];
    texel = t[0];
    rank = rk[0];
    [unroll]
    for (int i4 = 1; i4 < 5; i4++)
    {
        if (pick == i4)
        {
            g = gc[i4];
            texel = t[i4];
            rank = rk[i4];
        }
    }
}

// Far Cascades: Jitter. The accumulated cascades move their probe a little every frame (the same offset for the cascade pass and for
// the merge that reads it), so the history averages part of the tile instead of one point. The offset is picked uniformly among the
// whole texels of the range (rounding a continuous offset gave the end texels half the weight of the others): the middle half of the
// tile at Jitter 1 for cascade 2, the middle quarter from cascade 3 on, where the probes are far apart and a larger move reaches other
// surfaces. The jittered texel is used only when it lies on the surface of the stable pick (same rank, depth within 5 %); otherwise
// the probe stays on the stable pick that frame, so the probe never alternates between a foreground and a background surface.
void ProbeGeometryEx(int level, int2 probe, out float4 g, out float2 uvp, out int2 stable)
{
    float rank;
    ProbePick(level, probe, g, stable, rank);
    uvp = (float2(stable) + 0.5) / RC_SIZE;
    float jit = FarJitterOf(level);
    if (jit > 0.0 && level >= 2 && CascadeAccumulates(level))
    {
        int h = int(floor(ProbeSpacing(level) * ((level >= 3) ? 0.25 : 0.5) * jit * 0.5));
        if (h > 0)
        {
            float hs = frac(52.9829189 * frac(dot(float2(probe) + float(level) * 17.0, float2(0.06711056, 0.00583715))));
            float2 r2 = frac(float2(hs, frac(hs * 7.31 + 0.37)) + float(framecount % 256) * float2(0.7548776662, 0.5698402910));
            int2 tj = clamp(stable + int2(min(floor(r2 * float(2 * h + 1)), float(2 * h))) - h, int2(0, 0), RC_MAX_TEXEL);
            float4 gj = FetchGeoTexel(tj);
            float2 uj = (float2(tj) + 0.5) / RC_SIZE;
            if (ProbeRank(gj, uj) == rank && RelDepth(gj.z, g.z) < 0.05)
            {
                g = gj;
                uvp = uj;
            }
        }
    }
}

void ProbeGeometry(int level, int2 probe, out float4 g, out float2 uvp)
{
    int2 stable;
    ProbeGeometryEx(level, probe, g, uvp, stable);
}

// How much a direction counts as "sky-facing" (screen-up = -y). Sideways rays that merely leave the
// screen edge get ~0, so frame borders don't glow.
float SkyDirWeight(float3 d)
{
    return smoothstep(SkyDirLow, max(SkyDirHigh, SkyDirLow + 0.01), -d.y);
}

// Weight of a neighbouring probe Q for a receiver R (normal nR, depth dR at uvR).
// Relative depth: exp(-relative depth gap x K) x dot(normals)^power.
// Surface plane: distance of Q from R's tangent plane, in units of 'foot' (the probe spacing).
float ProbeWeight(float3 nR, float dR, float2 uvR, float4 gQ, float2 uvQ, float K, float foot, float2 th)   // th = TanHalf()
{
    if (gQ.z >= SkyDepthThreshold)
        return 0.0;
    float3 nQ = OctDecode(gQ.xy);
    if (ProbeWeightMode == 0)
        return exp(-RelDepth(gQ.z, dR) * K) * PowN(saturate(dot(nR, nQ)), ProbeNormalPower);
    float d = dot(ViewPosT(uvQ, gQ.z, th) - ViewPosT(uvR, dR, th), nR) / max(foot, 1e-6);
    return exp(-d * d * K * 0.25) * saturate(dot(nR, nQ) * 0.75 + 0.25);
}

// ----------------------------------------------------------------------------
// Nearest / farthest surface depth in the footprint of pyramid level 'lodp' (1..3 = 2, 4, 8 cascade texels) at uv.
float2 PyrMinMax(int lodp, float2 uv)
{
    if (lodp <= 1) return tex2Dlod(sPyr1, float4(uv, 0, 0)).rg;
    if (lodp == 2) return tex2Dlod(sPyr2, float4(uv, 0, 0)).rg;
    return tex2Dlod(sPyr3, float4(uv, 0, 0)).rg;
}


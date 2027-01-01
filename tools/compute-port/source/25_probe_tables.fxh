//! Probe tables
// ----------------------------------------------------------------------------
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


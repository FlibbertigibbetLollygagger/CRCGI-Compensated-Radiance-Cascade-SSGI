//! Occlusion history
// History holds unblurred visibility, depth, blocker distance and thin coverage.
// Reconstruct subpixel reprojection with four independent depth checks. The four
// current cardinal taps bound history. Never interpolate unrelated depths first.
float4 ContactTemporalCore(float2 uv)
{
    float4 c = tex2Dlod(sContactAcc, float4(uv, 0, 0));
    if (!TemporalOn || OcclusionTemporalFrames <= 1.0 || c.y <= 0.0 || c.y >= SkyDepthThreshold || c.w >= 0.999 || CamStateAt(4).x > 0.5 || ContactFlatAt(uv))
        return c;                                      // nothing to accumulate: off, sky, a thin feature, a cut, or an open flat surface
    float4 flow = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 prev = HistoryUV(uv, flow.xy);
    if (any(prev <= 0.0) || any(prev >= 1.0))
        return c;
    float2 h = prev * CT_SIZE - 0.5;
    float2 f = frac(h);
    rc_float2 historySum = rc_float2(0, 0);
    float support = 0.0;
    float tol = max(1.0e-6, c.y * lerp(0.012, 0.004, c.w));
    float lo = c.x, hi = c.x;
    // Sub-pixel depth wobble (an upscaler jitters the depth): with a still camera, a history depth inside the range of the four
    // cardinal depths that lie on this pixel's own surface or its edge (within 6 tolerances; sky and far surfaces stay out) is the
    // same surface moved within the pixel, so the depth test measures its distance to that range. No extra reads: these are the
    // taps of the clamp below. With a moving camera the range is just c.y.
    float zLo = c.y, zHi = c.y;
    [unroll]
    for (int k = 0; k < 4; ++k)
    {
        float2 o = (k < 2) ? float2(2 * k - 1, 0) : float2(0, 2 * k - 5);
        float2 a = tex2Dlod(sContactAcc, float4(uv + o / CT_SIZE, 0, 0)).rg;
        if (abs(a.y - c.y) < tol)
        {
            lo = min(lo, a.x);
            hi = max(hi, a.x);
        }
        if (a.y > 0.0 && a.y < SkyDepthThreshold && abs(a.y - c.y) < 6.0 * tol)
        {
            zLo = min(zLo, a.y);
            zHi = max(zHi, a.y);
        }
    }
    float still = 1.0 - smoothstep(0.02, 0.15, CamStateAt(4).y);
    zLo = lerp(c.y, zLo, still);
    zHi = lerp(c.y, zHi, still);
    [unroll]
    for (int k2 = 0; k2 < 4; ++k2)
    {
        float2 corner = float2(k2 % 2, k2 / 2);
        float2 bw = lerp(1.0 - f, f, corner);
        float4 t = tex2Dlod(sContactHist, float4((floor(h) + corner + 0.5) / CT_SIZE, 0, 0));
        if (t.y > 0.0 && t.y < SkyDepthThreshold && !IsBad(t.xyz) && abs(t.w - c.w) < 0.5)
        {
            float w = bw.x * bw.y * (1.0 - smoothstep(0.25 * tol, tol, abs(t.y - clamp(t.y, zLo, zHi))));
            historySum += rc_float2(t.xz) * rc_float(w);
            support += w;
        }
    }
    if (support < 0.05)
        return c;
    float2 history = float2(historySum) / support;
    float confidence = exp(-40.0 * max(flow.z - 0.008, 0.0));
    float frames = max(1.0, min(OcclusionTemporalFrames, 64.0) / (1.0 + 0.125 * length(flow.xy)));
    float weight = (1.0 - rcp(frames)) * confidence * saturate(2.0 * support) * (1.0 - c.w);
    float visibility = lerp(c.x, clamp(history.x, lo, hi), weight);
    float distancePx = lerp(c.z, history.y, weight * saturate(32.0 * (1.0 - visibility)));
    return float4(visibility, c.y, distancePx, c.w);
}

void PS_ContactTemporal(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{
    if (!ContactOn())
        discard;
    o = ContactTemporalCore(uv);
}


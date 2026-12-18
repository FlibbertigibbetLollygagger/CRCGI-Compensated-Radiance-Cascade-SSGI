//! Denoise
// ----------------------------------------------------------------------------
// Denoise: separable and edge-aware, at the GI's own resolution. It reads the gathered GI directly
// (unless Temporal Accumulation is on), so this is the main smoothing of the raw GI.
// ----------------------------------------------------------------------------

// Weight of a denoise tap at 'su' for the centre texel (P, N, z). 'foot' = max(TexelSize(z) * 1.5, 1e-6)
// and 'th' = TanHalf() are per-pixel constants passed in by the caller.
float DenoiseTapWeight(float3 P, float3 N, float z, float foot, float2 th, float2 su)
{
    float4 gS = tex2Dlod(sGeoN, float4(su, 0, 0));
    if (gS.z >= SkyDepthThreshold)   // sky tap: depth term is 0
        return 0.0;

    float depthTerm;
    if (DenoiseDepthMode == 0)
    {
        float d = dot(ViewPosT(su, gS.z, th) - P, N) / foot;
        depthTerm = exp(-d * d * DenoiseDepthSharpness);
    }
    else if (DenoiseDepthMode == 1)
        depthTerm = exp(-RelDepth(gS.z, z) * 24.0 * DenoiseDepthSharpness);
    else
        depthTerm = exp(-abs(gS.z - z) * 64.0 * DenoiseDepthSharpness);

    return depthTerm * PowN(saturate(dot(N, OctDecode(gS.xy)) * 0.75 + 0.25), DenoiseNormalPower);
}

// The edge stop sees colour as well as brightness (YCoCg difference, chroma at half weight), so a red bounce next to a green one
// of the same brightness is not blended. The noise margin is the same: 4 sigma of the pixel's own luminance noise.
float DenoiseColorWeight(float3 tap, float3 ctr, float sigma)
{
    float dY = abs(dot(tap, LUMA) - dot(ctr, LUMA));
    float dC = abs(0.5 * ((tap.r - tap.b) - (ctr.r - ctr.b)))
             + abs(0.25 * ((2.0 * tap.g - tap.r - tap.b) - (2.0 * ctr.g - ctr.r - ctr.b)));
    float denom = (4.0 * sigma + 0.05 * dot(ctr, LUMA) + 1.0e-3) * DenoiseBlurStrength;
    return lerp(1.0, exp(-(dY + 0.5 * dC) / denom), saturate(DenoiseVarianceGuide));
}

// Luminance edge stop of a tap: steep where the neighbourhood is clean, relaxed where it is noisy (SVGF).
float DenoiseLumWeight(float lTap, float lCenter, float sigma)
{
    float denom = (4.0 * sigma + 0.05 * lCenter + 1.0e-3) * DenoiseBlurStrength;
    return lerp(1.0, exp(-abs(lTap - lCenter) / denom), saturate(DenoiseVarianceGuide));
}

void PS_TemporalRaw(float4 pos : SV_Position, float2 uv : TexCoord,
                    out float4 ta : SV_Target0, out float4 mom : SV_Target1, out float4 ageOut : SV_Target2)
{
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
    cur *= min(1.0, (nbMean + 3.0 * nbSigma + 0.01) / max(lc, 1.0e-4));   // firefly clamp before anything is accumulated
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
    float2 gp = uvH * RC_SIZE - 0.5;
    int2 i0 = int2(floor(gp));
    float2 f = gp - float2(i0);
    float3 hSum = float3(0, 0, 0);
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
        float wj = bw.x * bw.y * saturate(1.0 - RelDepth(h4.a, z) / guard)
                 * saturate((dot(OctDecode(tex2Dlod(sGeoPrev, float4(tuv, 0, 0)).xy), nCur) - 0.6) / 0.3);
        if (!IsBad(h4.rgb))
        {
            hSum += h4.rgb * wj;
            mSum += tex2Dlod(sMomPrev, float4(tuv, 0, 0)).rg * wj;
            ageSum += tex2Dlod(sAgePrev, float4(tuv, 0, 0)).r * wj;
            agree += wj;
        }
    }
    if (agree <= 1.0e-4)
        return;
    float3 h = hSum / agree;
    float2 hMom = mSum / agree;
    const float full = max(TemporalFrames, 1.0);
    const float ageH = clamp(ageSum / agree, 0.0, full);
    float conf = exp(-max(fl.z - 0.01, 0.0) * MotionRejection);

    float lp = dot(h, LUMA);
    // Noise of this pixel: from the accumulated moments once they exist, from the neighbourhood while the pixel is young.
    float varMom = max(hMom.y - hMom.x * hMom.x, 0.0);
    float varH = lerp(nbSigma * nbSigma, varMom, saturate((ageH - 1.0) / 3.0));
    float dz = 2.5 * sqrt(varH);                       // differences inside the pixel's own noise are not a light change
    float lsum = abs(lc) + abs(lp) + 0.02;
    float rise = max(lc - lp - dz, 0.0) / lsum;        // new light: the history is stale
    float drop = max(lp - lc - dz, 0.0) / lsum;        // light gone: missing data (rays that reached nothing) or a real occluder
    float escaped = raw.a;                             // the cascades' transmittance here
    float tol = max(TemporalLightGuard, 1e-3);
    float lightOk = saturate(1.0 - rise / tol) * saturate(1.0 - drop / (tol * (1.0 + 3.0 * escaped)));
    // A change of colour at the same brightness (a coloured light switched on, a surface changing hue) is a light change too.
    float2 chC = float2(0.5 * (cur.r - cur.b), 0.25 * (2.0 * cur.g - cur.r - cur.b));
    float2 chH = float2(0.5 * (h.r - h.b), 0.25 * (2.0 * h.g - h.r - h.b));
    float chromaStep = max(abs(chC.x - chH.x) + abs(chC.y - chH.y) - 1.5 * sqrt(varH), 0.0) / lsum;
    lightOk *= saturate(1.0 - chromaStep / (2.0 * tol));
    float continuity = saturate(agree) * lightOk;
    float kClamp = lerp(1.25, 8.0, conf);
    float lpC = clamp(lp, nbMean - kClamp * nbSigma - 0.002, nbMean + kClamp * nbSigma + 0.002);
    h *= (lp > 1.0e-4) ? lpC / lp : 1.0;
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
    // Settled pixel (variance of its mean below 1e-7) in the third pass or later, with Denoise Variance Guide above 0.5: its colour
    // weight already shuts out any tap that differs, so the outer ring of taps (16 of the 24, the widest spacing) adds nothing but
    // reads. Only the inner 3 x 3 is read.
    const bool settled = iter >= 2 && DenoiseVarianceGuide > 0.5 && var < 1.0e-7;

    static const float KERN[3] = { 0.375, 0.25, 0.0625 };   // B3 spline: centre, +-1, +-2
    float sigma = sqrt(max(var, 0.0));
    float3 P = ViewPos(uv, z);
    float3 N = OctDecode(g.xy);
    float2 th = TanHalf();
    float tapFoot = max(TexelSize(z) * 1.5, 1e-6);
    float kernelShrink = 1.0 / (1.0 + z * DenoiseDepthScale);
    float stride = max(DenoiseStep * exp2(float(iter)) * kernelShrink, 0.35);

    rc_float3 sum = rc_float3(c * (KERN[0] * KERN[0]));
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
                float k = KERN[abs(dx)] * KERN[abs(dy)];
                float wg = k * DenoiseTapWeight(P, N, z, tapFoot, th, su);
                float w = wg * DenoiseColorWeight(t4.rgb, c, sigma);
                float vq = (iter == 0) ? var : t4.a;
                sum += rc_float3(t4.rgb * w);
                wsum += w;
                vsum += w * w * vq;
            }
        }
    }
    float inv = 1.0 / max(wsum, 1e-6);
    return float4(float3(sum) * inv, vsum * inv * inv);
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
{ o = AtrousCore(uv, sTALin, 0); }
void PS_Atrous1(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, sDenTmp, 1); }
void PS_Atrous2(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, sDenTmp2, 2); }
void PS_Atrous3(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, sDenTmp, 3); }

// Shape the final GI (the last a-trous pass, when five are requested, runs here). Alpha: the image's luminance, for the upsample.
float4 PS_Atrous4(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIPassOn())
        discard;
    float3 gi;
    [branch]
    if (DenoiseIterations == 0)
        gi = tex2Dlod(sTA, float4(uv, 0, 0)).rgb;
    else if (DenoiseIterations >= 5)
    {
        float4 filtered = AtrousCore(uv, sDenTmp2, 4);
        gi = filtered.rgb;
    }
    else if ((DenoiseIterations & 1) != 0)
        gi = tex2Dlod(sDenTmp, float4(uv, 0, 0)).rgb;
    else
        gi = tex2Dlod(sDenTmp2, float4(uv, 0, 0)).rgb;
    return float4(ShapeGI(gi, uv), tex2Dlod(sLuma, float4(uv, 0, 0)).r);
}





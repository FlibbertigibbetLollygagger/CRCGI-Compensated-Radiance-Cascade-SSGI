//! Camera motion
// The frame's sub-pixel shift, from the points' leftover motion: each grid point's measured motion (CamSamples, to a fraction of a
// pixel) minus the motion the history lookups use there (Flow0, whole steps of 2 pixels). Where the camera stands still this is the
// TAA / DLSS / FSR / XeSS jitter between the two frames, the same everywhere; where it moves, the part of the motion the search's steps
// rounded away. Moving objects, bad matches and repeating patterns are outliers: a weighted mean, then a second one with weights
// that fall off beyond 0.75 pixels from the first. A shift below 0.04 pixels is measurement noise and taken as none (a resolved
// picture has no jitter); the result is held within 1 pixel.
float3 CamJitterResidual(float2 g, float4 s)
{
    float2 n;
    float across;
    g = CamPoint(g, s, n, across);
    s.z *= across;                                  // an edge can have moved along itself: corners only
    float2 r = s.xy * 0.5 / ReShade::PixelSize - tex2Dlod(sFlow0, float4(g, 0, 0)).xy;
    return float3(r, (s.z > 0.0 && all(abs(r) < 1.5)) ? s.z : 0.0);
}

float CamJitterRobustWeight(float3 r, float2 m)
{
    float2 d = r.xy - m;
    return r.z / (1.0 + dot(d, d) / 0.5625);
}

// A weighted mean of residuals (xyz = sum of weight * shift, sum of weight) as a shift: nothing below 2 weight, a deadzone of 0.04
// pixels (measurement noise), held within 1 pixel, faded in up to a weight of 12.
float2 CamJitterShift(float3 m)
{
    float2 mean = m.xy / max(m.z, 1.0e-6);
    if (!(m.z > 2.0) || !all(abs(mean) < 1.5))
        return float2(0, 0);
    float2 j = sign(mean) * max(abs(mean) - 0.04, 0.0);
    return clamp(j, -1.0, 1.0) * smoothstep(2.0, 12.0, m.z);
}

// The camera's speed and mean motion, from the same points: a flat wall shows no motion however fast the camera turns, so a point counts
// by how well its motion is known (CamSamples). The motion search's own whole steps are kept where they agree with the point, so the
// TAA jitter of a still camera is not taken for a movement. xy = motion x weight (full-resolution pixels), z = its length x weight, w = weight.
float4 CamSpeedPoint(float2 g, float4 s)
{
    float2 n;
    float across;
    g = CamPoint(g, s, n, across);
    float2 m = s.xy * 0.5 / ReShade::PixelSize;
    float2 f = tex2Dlod(sFlow0, float4(g, 0, 0)).xy;
    m = (length(m - f) < 1.5) ? f : m;
    return float4(m, length(m), 1.0) * (s.z * across);
}

// Texel 4 (x = camera cut, y = speed in percent of the screen height per frame, zw = mean motion). The plain mean of the cut test's
// grid counts as 0.05 of a point: it only decides where the picture has nothing distinctive.
float4 CamSpeedExport(float4 sum, bool cut, float speed, float2 camFlow)
{
    float percent = 100.0 / float(BUFFER_HEIGHT);
    sum += float4(camFlow, speed / percent, 1.0) * 0.05;
    return float4(cut ? 1.0 : 0.0, sum.z / sum.w * percent, sum.xy / sum.w);
}

// Texel 5: xy = the colour's shift (HistoryUV subtracts it). zw are unused (0). The depth buffer's own jitter is not measured globally:
// the geometry reads the depth as it is, and what shimmers is handled where it shows (the plane-fitted normal in Prep, the depth
// bracket of the temporal accumulation).
float4 CamJitterExport(float3 mc)
{
    return float4(CamJitterShift(mc), 0.0, 0.0);
}

// Texel i of CamState: 0 = the estimate (from CamUpdate), 1-3 = the camera motion. It can be used when the fit rests on at least
// 20 points' worth of weight and its typical error is below 2 pixels.
float4 CamExport(int i, float4 est, float th[9], float v[CAM_SUMS])
{
    if (i == 0)
        return est;
    if (i == 1)
        return float4(th[0], th[1], th[2], th[3]);
    if (i == 2)
        return float4(th[4], th[5], th[6], th[7]);
    float nEff = v[56] * v[56] / max(v[57], 1.0e-20);
    float rmsPx = sqrt(v[54] / max(v[56], 1.0e-20)) * 0.5 * float(BUFFER_HEIGHT);
    return float4(th[8], nEff, rmsPx, (nEff >= 20.0 && rmsPx < 2.0) ? 1.0 : 0.0);
}

// The fit in one pixel: the 144 grid points summed in a loop, a plain fit then an outlier-resistant one. The compute build runs it
// as one 16 x 9 thread group instead (each thread one grid point, the sums added up in group-shared memory), much faster. Each of
// the four texels repeats the whole fit here; the fifth holds the camera cut and speed, the sixth the frame's sub-pixel shift of the colour. The
// fit (and its 9 x 9 solve) runs only while something reads it (CamNeeded); the cut, the speed and the shift always.
float4 PS_CamMotion(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;
    int texel = int(pos.x);
    if (texel == 5)
    {
        // The frame's sub-pixel shift of the colour (CamJitterResidual): a weighted mean, then the outlier-resistant one around it.
        float3 m0 = float3(0, 0, 0);
        [loop]
        for (int k0 = 0; k0 < CAM_GRID_W * CAM_GRID_H; k0++)
        {
            float2 g = (float2(float(k0 % CAM_GRID_W), float(k0 / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            float3 r = CamJitterResidual(g, tex2Dlod(sCamSamples, float4(g, 0, 0)));
            m0 += float3(r.xy * r.z, r.z);
        }
        float2 mean0 = m0.xy / max(m0.z, 1.0e-6);
        float3 m1 = float3(0, 0, 0);
        [loop]
        for (int k1 = 0; k1 < CAM_GRID_W * CAM_GRID_H; k1++)
        {
            float2 g = (float2(float(k1 % CAM_GRID_W), float(k1 / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            float3 r = CamJitterResidual(g, tex2Dlod(sCamSamples, float4(g, 0, 0)));
            float w = CamJitterRobustWeight(r, mean0);
            m1 += float3(r.xy * w, w);
        }
        return CamJitterExport(m1);
    }
    float speed;
    float2 camFlow;
    bool cut = CanvasCameraCut(speed, camFlow);
    if (texel == 4)
    {
        float4 sum = float4(0, 0, 0, 0);
        [loop]
        for (int k2 = 0; k2 < CAM_GRID_W * CAM_GRID_H; k2++)
        {
            float2 g = (float2(float(k2 % CAM_GRID_W), float(k2 / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            sum += CamSpeedPoint(g, tex2Dlod(sCamSamples, float4(g, 0, 0)));
        }
        return CamSpeedExport(sum, cut, speed, camFlow);
    }
    float t, P, tS;
    float4 st;
    bool fresh;
    int mode = CamBegin(t, P, st, tS, fresh, cut);
    if (mode != 2)
        return (texel != 0) ? float4(0, 0, 0, 0) : ((mode == 0) ? float4(tS, 0, 0, tS) : float4(t, P, 0, tS));
    float th[9];
    float v[CAM_SUMS];
    [unroll]
    for (int i0 = 0; i0 < 9; i0++)
        th[i0] = 0.0;
    [loop]
    for (int it = 0; it < 2; it++)
    {
        [unroll]
        for (int m0 = 0; m0 < CAM_SUMS; m0++)
            v[m0] = 0.0;
        [loop]
        for (int k = 0; k < CAM_GRID_W * CAM_GRID_H; k++)
        {
            float2 g = (float2(float(k % CAM_GRID_W), float(k / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            CamAccumulate(g, tex2Dlod(sCamSamples, float4(g, 0, 0)), th, it > 0, v);
        }
        CamSolve(v, th);
    }
    return CamExport(texel, CamUpdate(th, v, t, P, st, tS, fresh), th, v);
}




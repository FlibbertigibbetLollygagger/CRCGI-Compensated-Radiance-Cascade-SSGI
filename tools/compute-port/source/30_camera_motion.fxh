//! Camera motion
// The frame's sub-pixel shift, from the points' leftover motion: each grid point's measured motion (CamSamples, to a fraction of a
// pixel) minus the motion the history lookups use there (Flow0, whole steps of 2 pixels). Where the camera stands still this is the
// TAA / DLSS / FSR / XeSS jitter between the two frames, the same everywhere; where it moves, the part of the motion the search's steps
// rounded away. Moving objects, bad matches and repeating patterns are outliers: a weighted mean, then a second one with weights
// that fall off beyond 0.75 pixels from the first. A shift below 0.04 pixels is measurement noise and taken as none (a resolved
// picture has no jitter); the result is held within 1 pixel.
float3 CamJitterResidual(float2 g, float4 s)
{
    float2 r = s.xy * 0.5 / ReShade::PixelSize - tex2Dlod(sFlow0, float4(g, 0, 0)).xy;
    return float3(r, (s.z > 0.0 && all(abs(r) < 1.5)) ? s.z : 0.0);
}

float CamJitterRobustWeight(float3 r, float2 m)
{
    float2 d = r.xy - m;
    return r.z / (1.0 + dot(d, d) / 0.5625);
}

// The same shift of the DEPTH buffer (DepthJitter). An upscaler jitters the depth it hands over too, and the geometry the GI builds from
// it (normals, thickness, contact occlusion) shimmers with it. Last frame's depth is on the GeoPrev lattice (a plane fitted over each
// texel's window, evaluated at the texel centre, so it has no phase of its own). Around the lattice point where this grid point was
// (uv - round(flow)), a patch of 5 lattice points is matched against this frame's inverse depth 1 pixel apart (a 3 x 3 search); the
// quadratic through the nine costs gives the sub-pixel shift. Only depth that varies counts: a point's weight is the smaller of the
// cost's curvatures along x and y, times how far the two axes are independent (a single slope cannot tell the shift along itself), times
// how well the patch fits. Flat walls and sky have none. The result has the shape of CamJitterResidual (shift in full-resolution
// pixels, weight), so the same two-pass robust mean reduces it. GeoPrev holds half precision: only clear relief counts.
float CamDepthPatchCost(float2 uvC, float2 o, float wn[5], float z0)
{
    static const float2 P5[5] = { float2(0, 0), float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
    float c = 0.0;
    [unroll]
    for (int k = 0; k < 5; k++)
    {
        float z = GetLinearDepth(uvC + P5[k] / RC_SIZE + o * ReShade::PixelSize);
        if (z >= SkyDepthThreshold)
            return 1.0e9;
        float d = rcp(max(z, 1.0e-4)) * z0 - wn[k];
        c += d * d;
    }
    return c;
}

float3 CamDepthJitterResidual(float2 g)
{
    static const float2 P5[5] = { float2(0, 0), float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
    float2 px = ReShade::PixelSize;
    float2 fr = round(tex2Dlod(sFlow0, float4(g, 0, 0)).xy);
    float2 uvL = (floor((g - fr * px) * RC_SIZE) + 0.5) / RC_SIZE;      // last frame's lattice point under this grid point
    if (any(uvL < 0.02) || any(uvL > 0.98))
        return float3(0, 0, 0);
    float wn[5];
    float z0 = 1.0;
    float relief = 0.0;
    [unroll]
    for (int k = 0; k < 5; k++)
    {
        float zp = tex2Dlod(sGeoPrev, float4(uvL + P5[k] / RC_SIZE, 0, 0)).z;
        if (!(zp < SkyDepthThreshold))
            return float3(0, 0, 0);
        zp = max(zp, 1.0e-4);
        if (k == 0)
            z0 = zp;
        wn[k] = rcp(zp) * z0;                                            // inverse depth relative to the centre's
        relief = max(relief, abs(wn[k] - 1.0));
    }
    if (relief < 1.5e-3)
        return float3(0, 0, 0);                                          // flat: nothing to measure, and nothing more to read
    float2 uvC = uvL + fr * px;                                          // where that lattice point is now, on a whole pixel
    float C[9];
    float cmax = 0.0;
    [unroll]
    for (int i = 0; i < 9; i++)
    {
        C[i] = CamDepthPatchCost(uvC, float2(float(i % 3 - 1), float(i / 3 - 1)), wn, z0);
        cmax = max(cmax, C[i]);
    }
    if (cmax >= 1.0e8)
        return float3(0, 0, 0);                                          // sky inside the search
    float colM = C[0] + C[3] + C[6], col0 = C[1] + C[4] + C[7], colP = C[2] + C[5] + C[8];
    float rowM = C[0] + C[1] + C[2], row0 = C[3] + C[4] + C[5], rowP = C[6] + C[7] + C[8];
    float cxx = (colP + colM - 2.0 * col0) / 6.0, cyy = (rowP + rowM - 2.0 * row0) / 6.0;
    float cxy = (C[8] + C[0] - C[2] - C[6]) / 4.0;
    float bx = (colP - colM) / 6.0, by = (rowP - rowM) / 6.0;
    float2 curvZ = float2(2.0 * cxx, 2.0 * cyy);
    float det = curvZ.x * curvZ.y - cxy * cxy;
    if (!(curvZ.x > 0.0 && curvZ.y > 0.0 && det > 0.0))
        return float3(0, 0, 0);
    float2 e = -float2(curvZ.y * bx - cxy * by, curvZ.x * by - cxy * bx) / det;   // the minimum of the quadratic
    if (any(abs(e) > 1.0))
        return float3(0, 0, 0);                                          // outside the 3 x 3 search
    float cmin = max((colM + col0 + colP) / 9.0 - (2.0 / 3.0) * (cxx + cyy) + 0.5 * (bx * e.x + by * e.y), 0.0);   // the quadratic's value at its minimum
    float detail = saturate(min(curvZ.x, curvZ.y) / 1.0e-4);
    float apert = saturate(4.0 * det / (curvZ.x * curvZ.y));
    float good = saturate(1.0 - cmin / max(0.5 * (curvZ.x + curvZ.y), 1.0e-12));
    return float3(e, detail * apert * good);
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

// Texel 5: xy = the colour's shift (HistoryUV subtracts it), zw = the depth's, with the sign flipped: GetStabilizedLinearDepth
// subtracts it, so the depth is read where last frame's samples saw the same surface.
float4 CamJitterExport(float3 mc, float3 md)
{
    return float4(CamJitterShift(mc), -CamJitterShift(md));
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
// the four texels repeats the whole fit here; the fifth holds the camera cut and speed, the sixth the frame's sub-pixel shifts (colour and depth). The
// fit (and its 9 x 9 solve) runs only while something reads it (CamNeeded); the cut, the speed and the shift always.
float4 PS_CamMotion(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;
    int texel = int(pos.x);
    if (texel == 5)
    {
        // The frame's sub-pixel shift of the colour (CamJitterResidual) and of the depth (CamDepthJitterResidual): a weighted mean,
        // then the outlier-resistant one around it, each.
        float3 m0 = float3(0, 0, 0), d0 = float3(0, 0, 0);
        [loop]
        for (int k0 = 0; k0 < CAM_GRID_W * CAM_GRID_H; k0++)
        {
            float2 g = (float2(float(k0 % CAM_GRID_W), float(k0 / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            float3 r = CamJitterResidual(g, tex2Dlod(sCamSamples, float4(g, 0, 0)));
            m0 += float3(r.xy * r.z, r.z);
            float3 rd = CamDepthJitterResidual(g);
            d0 += float3(rd.xy * rd.z, rd.z);
        }
        float2 mean0 = m0.xy / max(m0.z, 1.0e-6);
        float2 dmean0 = d0.xy / max(d0.z, 1.0e-6);
        float3 m1 = float3(0, 0, 0), d1 = float3(0, 0, 0);
        [loop]
        for (int k1 = 0; k1 < CAM_GRID_W * CAM_GRID_H; k1++)
        {
            float2 g = (float2(float(k1 % CAM_GRID_W), float(k1 / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            float3 r = CamJitterResidual(g, tex2Dlod(sCamSamples, float4(g, 0, 0)));
            float w = CamJitterRobustWeight(r, mean0);
            m1 += float3(r.xy * w, w);
            float3 rd = CamDepthJitterResidual(g);
            float wd = CamJitterRobustWeight(rd, dmean0);
            d1 += float3(rd.xy * wd, wd);
        }
        return CamJitterExport(m1, d1);
    }
    float speed;
    float2 camFlow;
    bool cut = CanvasCameraCut(speed, camFlow);
    if (texel == 4)
        return float4(cut ? 1.0 : 0.0, speed, camFlow);   // the camera this frame (cut, speed, mean motion)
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




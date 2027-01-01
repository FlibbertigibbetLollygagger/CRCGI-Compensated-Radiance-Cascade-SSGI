//! Camera fit
// ----------------------------------------------------------------------------
// Automatic field of view (Automatic Field of View)
//
// A camera turn moves every point of the screen, and how much more it moves the edges than the middle depends only on the field of
// view: turning by an angle w moves a point at screen position x (-1..1) by w / t + w * t * x^2 (t = tan of half the field of view,
// in screen units), so the ratio of the two terms is t^2. Moving the camera adds motion that shrinks with distance (1 / depth), which
// the depth buffer tells apart from the turn. The flow field at a 16 x 9 grid is refined to a fraction of a pixel (CamSamples), then
// one pixel fits the whole camera motion to it (CamMotion):
//   dx = -a1 - a2 * asp^2 * x^2 + b2 * x * y + c * y / asp - tx / z + tz * x / z + s * x
//   dy =  b1 - a2 * asp^2 * x * y + b2 * y^2 - c * x * asp - ty / z + tz * y / z + s * y
// (a1, a2: yaw; b1, b2: pitch; c: roll; tx, ty, tz: the camera's own movement; s: a zoom during the frame), with a weighted least
// squares fit and a second, outlier-resistant pass (moving objects). t^2 = (a1 a2 + b1 b2) / (a1^2 + b1^2), and the fit's own
// uncertainty gives the measurement's variance. A Kalman filter merges the measurements over time: without a turn (or after a
// camera cut) the measurement is uncertain or skipped and the estimate keeps its last value.
// ----------------------------------------------------------------------------

#define CAM_DETAIL 0.02   // the patch difference one pixel off, relative to brightness squared, that counts as full texture

// Zero-mean squared difference of a 5 x 5 patch (one effect-resolution texel apart) of this frame at 'lc' with last frame's at uvP:
// insensitive to an exposure change.
float CamPatchCost(float lc[25], float mc, float2 uvP, float2 step)
{
    float lp[25];
    float mp = 0.0;
    [unroll]
    for (int j = 0; j < 5; j++)
    {
        [unroll]
        for (int i = 0; i < 5; i++)
        {
            lp[j * 5 + i] = tex2Dlod(sLumaPrev, float4(uvP + float2(float(i - 2), float(j - 2)) * step, 0, 0)).r;
            mp += lp[j * 5 + i];
        }
    }
    mp *= 0.04;
    float c = 0.0;
    [unroll]
    for (int k = 0; k < 25; k++)
    {
        float d = (lc[k] - mc) - (lp[k] - mp);
        c += d * d;
    }
    return c * 0.04;
}

// The brightness gradients of a 5 x 5 patch as a matrix (xx, yy, xy), relative to its brightness squared: how much the patch differs
// from itself moved a little, per direction.
float3 CamGradients(float l[25], float m)
{
    float3 t = float3(0, 0, 0);
    [unroll]
    for (int k = 0; k < 16; k++)
    {
        int o = (k / 4) * 5 + k % 4;
        float gx = l[o + 1] - l[o] + l[o + 6] - l[o + 5];
        float gy = l[o + 5] - l[o] + l[o + 6] - l[o + 1];
        t += float3(gx * gx, gy * gy, gx * gy);
    }
    return t / max(m * m, 1.0e-4);
}

// A distance in pixels that counts only as far as the patch tells the two places apart: along an edge everything is the same place.
float CamApart(float2 o, float2 n, float across)
{
    float a = dot(o, n), b = dot(o, float2(-n.y, n.x));
    return sqrt(a * a + b * b * across);
}

// One grid point: the motion at the best place of its cell to measure one (a corner before an edge before nothing), searched again within 5 pixels of the flow (the flow is coarse, 2 pixels, and less certain
// near the screen's edges, where the field of view shows most), then refined to a fraction of a
// pixel (a parabola through the patch difference one pixel either side, per axis). Its weight: texture to lock onto, a clearly best
// match, both positions on screen.
float4 PS_CamSamples(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;
    // Always measured (144 points, a few dozen reads each): the frame's sub-pixel shift (CamJitter) needs it even when nothing reads
    // the field of view's fit.
    float2 px = ReShade::PixelSize;
    float2 step = RC_DIV * px;
    float place = 12.0, corner = -1.0, across = 0.0;
    float2 n = float2(1, 0);
    float lc[25];
    float mc;
    [loop]
    for (int c0 = 0; c0 < 25; c0++)
    {
        float4 at = float4(0, 0, float(c0), 0);
        // Past a clear corner more contrast says nothing: the place nearer the middle of the cell then wins (well spread points).
        float2 nq;
        float aq;
        float2 q = CamPoint(uv, at, nq, aq);
        mc = 0.0;
        [unroll]
        for (int i0 = 0; i0 < 25; i0++)
        {
            lc[i0] = tex2Dlod(sLuma, float4(q + float2(float(i0 % 5 - 2), float(i0 / 5 - 2)) * step, 0, 0)).r;
            mc += lc[i0] * 0.04;
        }
        float3 t = CamGradients(lc, mc);
        float d = sqrt((t.x - t.y) * (t.x - t.y) + 4.0 * t.z * t.z);
        float hi = 0.5 * (t.x + t.y + d), lo = 0.5 * (t.x + t.y - d);
        float2 off = (q - uv) * float2(CAM_GRID_W, CAM_GRID_H);
        float e0 = (min(lo, 0.5) + 0.1 * min(hi, 0.5)) * (1.0 - dot(off, off));
        if (e0 > corner)
        {
            corner = e0;
            place = float(c0);
            across = saturate(lo / max(hi, 1.0e-9));
            float turn = (d > 1.0e-9) ? 0.5 * atan2(2.0 * t.z, t.x - t.y) : 0.0;           // the direction of the larger change
            n = float2(cos(turn), sin(turn));
        }
    }
    float4 at0 = float4(0, 0, place, 0);
    float2 nq0;
    float aq0;
    uv = CamPoint(uv, at0, nq0, aq0);
    float4 f = tex2Dlod(sFlow0, float4(uv, 0, 0));
    mc = 0.0;
    [unroll]
    for (int j = 0; j < 5; j++)
    {
        [unroll]
        for (int i = 0; i < 5; i++)
        {
            lc[j * 5 + i] = tex2Dlod(sLuma, float4(uv + float2(float(i - 2), float(j - 2)) * step, 0, 0)).r;
            mc += lc[j * 5 + i];
        }
    }
    mc *= 0.04;
    float2 uvF = uv - round(f.xy) * px;              // where the flow says this point was, on a whole pixel
    // Coarse: 2-pixel steps within 4 pixels (the flow's own step); fine: the 8 pixels around the best of those.
    float best = 1.0e9, second = 1.0e9;
    float2 bo = float2(0, 0);
    [loop]
    for (int oy = -2; oy <= 2; oy++)
    {
        [loop]
        for (int ox = -2; ox <= 2; ox++)
        {
            float2 o = 2.0 * float2(float(ox), float(oy));
            float c = CamPatchCost(lc, mc, uvF + o * px, step);
            if (c < best)
            {
                if (CamApart(o - bo, n, across) > 2.5)
                    second = best;
                best = c;
                bo = o;
            }
            else if (c < second && CamApart(o - bo, n, across) > 2.5)
                second = c;
        }
    }
    float2 bc = bo;
    [loop]
    for (int k = 0; k < 9; k++)
    {
        float2 o = bc + float2(float(k % 3 - 1), float(k / 3 - 1));
        if (k == 4)
            continue;
        float c = CamPatchCost(lc, mc, uvF + o * px, step);
        if (c < best)
        {
            best = c;
            bo = o;
        }
    }
    float2 uvP = uvF + bo * px;
    if (any(uvP < 0.02) || any(uvP > 0.98) || CamApart(bo, n, across) > 4.5)
        return float4(0, 0, 0, 0);                   // off screen, or the best match is at the edge of the search
    float cxm = CamPatchCost(lc, mc, uvP - float2(px.x, 0), step);
    float cxp = CamPatchCost(lc, mc, uvP + float2(px.x, 0), step);
    float cym = CamPatchCost(lc, mc, uvP - float2(0, px.y), step);
    float cyp = CamPatchCost(lc, mc, uvP + float2(0, px.y), step);
    float cd1 = CamPatchCost(lc, mc, uvP + px, step) + CamPatchCost(lc, mc, uvP - px, step) - 2.0 * best;
    float cd2 = CamPatchCost(lc, mc, uvP + float2(px.x, -px.y), step) + CamPatchCost(lc, mc, uvP - float2(px.x, -px.y), step) - 2.0 * best;
    // The bottom of the difference's bowl: its slope against its curvature in both directions together, damped so that a direction
    // without curvature (along an edge) is left alone.
    float cx = max(cxm + cxp - 2.0 * best, 0.0), cy = max(cym + cyp - 2.0 * best, 0.0), cxy = 0.25 * (cd1 - cd2);
    float2 slope = 0.5 * float2(cxp - cxm, cyp - cym);
    float damp = 0.05 * (cx + cy) + 1.0e-9;
    float det = max((cx + damp) * (cy + damp) - cxy * cxy, damp * damp);
    float2 e = -float2((cy + damp) * slope.x - cxy * slope.y, (cx + damp) * slope.y - cxy * slope.x) / det;
    e = clamp(e, -0.75, 0.75);
    float2 flow = (uv - (uvP + e * px)) / px;       // full-resolution pixels moved since last frame
    // Texture: the patch difference rises clearly (flat walls, fog and sky lock onto nothing), and the best match is clearly better
    // than any other one further away (repeating patterns) and good in itself (no occlusion).
    float curv = 0.5 * (cx + cy + sqrt((cx - cy) * (cx - cy) + 4.0 * cxy * cxy));
    float detail = saturate(curv / max(CAM_DETAIL * mc * mc, 1.0e-6));
    float unique = saturate((second - best) / max(curv, 1.0e-9));
    float good = saturate(1.0 - best / max(4.0 * curv, 1.0e-9));
    float w = detail * unique * good;
    float angle = atan2(n.y, n.x) / 3.14159265;                        // -1..1; the opposite direction is the same one
    angle = floor(frac(angle + 1.0) * 256.0 + 0.5);
    return float4(flow * px * 2.0, (w > 0.0) ? place + 0.999 * w : 0.0, ((angle > 255.5) ? 0.0 : angle) + 0.999 * across);
}

// The inverse depth of a place, in units of 100 / depth: 0 for the sky.
float CamInvDepth(float2 g)
{
    float z = GetLinearDepth(g);
    return (z >= SkyDepthThreshold) ? 0.0 : min(0.01 / max(z, 1.0e-4), 20.0);
}

// Index of element (i, j), j <= i, of a symmetric 9 x 9 matrix stored as its lower triangle.
#define CAM_IX(i, j) ((i) * ((i) + 1) / 2 + (j))
#define CAM_SUMS 58     // what one grid point adds: the matrix (45), the right-hand side (9), and the noise sums (4)

// The start of a frame's estimate: the previous estimate 't' (tan of half the vertical field of view) and its variance 'P' grown
// by the drift allowed per frame, the previous state 'st' and the slider's value 'tS'. Returns 0 when nothing reads the camera
// motion (write (tS, 0, 0, tS) and no motion), 1 on a camera cut (write (t, P, 0, tS) and no motion: the motion says nothing about
// the field of view and the off-screen memory is emptied), 2 to measure. 'cut' is this frame's camera cut (CanvasCameraCut).
int CamBegin(out float t, out float P, out float4 st, out float tS, out bool fresh, bool cut)
{
    tS = SliderTanHalf();
    st = tex2Dlod(sCamStatePrev, float4(0.125, 0.5, 0, 0));
    // First frame, or the slider moved: start again from the slider, uncertain by 30 %.
    fresh = !(st.x > 0.05 && st.x < 20.0) || abs(st.w - tS) > 1.0e-5 * tS || !(st.y >= 0.0);
    t = fresh ? tS : st.x;
    P = fresh ? 0.09 * tS * tS : st.y;
    if (!CamNeeded())
        return 0;
    // What the field of view may drift by per frame (Automatic FOV Response, up to 1 %); a real change is caught in CamUpdate.
    float q = AutoFOVResponse * 0.01 * t;
    P = min(P + q * q, 0.25 * t * t);
    return cut ? 1 : 2;
}

// Adds one grid point (at screen position g, with its CamSamples texel s) to the normal equations M th = b of the weighted fit, as
// 58 sums: v[0..44] = M, v[45..53] = b, v[54..57] = (weighted squared residual, equations, weight, squared weight). With 'robust'
// the point counts less the further it lies from the fit 'th' (Cauchy weights, about 1.5 pixels): moving objects, bad matches.
void CamAccumulate(float2 g, float4 s, float th[9], bool robust, inout float v[CAM_SUMS])
{
    float2 n;
    float across;
    g = CamPoint(g, s, n, across);
    if (s.z <= 0.0)
        return;
    s.z *= across;                                  // this fit takes whole motions only: corners, not edges
    s.w = CamInvDepth(g);
    float asp = BUFFER_ASPECT_RATIO;
    float x = g.x * 2.0 - 1.0, y = g.y * 2.0 - 1.0, iz = s.w;
    float rx[9] = { -1.0, -asp * asp * x * x, 0.0, x * y, y / asp, -iz, 0.0, x * iz, x };
    float ry[9] = { 0.0, -asp * asp * x * y, 1.0, y * y, -x * asp, 0.0, -iz, y * iz, y };
    float w = s.z;
    if (robust)
    {
        float ex = s.x, ey = s.y;
        [unroll]
        for (int r0 = 0; r0 < 9; r0++)
        {
            ex -= rx[r0] * th[r0];
            ey -= ry[r0] * th[r0];
        }
        float r2 = ex * ex + ey * ey;
        float scale = 3.0 * ReShade::PixelSize.y;
        w /= 1.0 + r2 / (scale * scale);
        v[54] += w * r2;
        v[55] += 2.0;
        v[56] += 2.0 * w;
        v[57] += 2.0 * w * w;
    }
    [unroll]
    for (int a = 0; a < 9; a++)
    {
        v[45 + a] += w * (rx[a] * s.x + ry[a] * s.y);
        [unroll]
        for (int c = 0; c <= a; c++)
            v[CAM_IX(a, c)] += w * (rx[a] * rx[c] + ry[a] * ry[c]);
    }
}

// Solves the fit from the sums: the matrix in v[0..44] is replaced by its Cholesky factor L (M = L L^T), 'th' gets the solution.
// A little damping keeps the solve defined when something cannot be told apart (no depth variation: the camera's sideways movement
// looks like a turn); CamUpdate's uncertainty then says so.
void CamSolve(inout float v[CAM_SUMS], out float th[9])
{
    float tr = 0.0;
    [unroll]
    for (int d0 = 0; d0 < 9; d0++)
        tr += v[CAM_IX(d0, d0)];
    [unroll]
    for (int d1 = 0; d1 < 9; d1++)
        v[CAM_IX(d1, d1)] += 1.0e-5 * tr / 9.0 + 1.0e-12;
    [unroll]
    for (int i = 0; i < 9; i++)
    {
        [unroll]
        for (int j = 0; j <= i; j++)
        {
            float sum = v[CAM_IX(i, j)];
            [unroll]
            for (int k = 0; k < j; k++)
                sum -= v[CAM_IX(i, k)] * v[CAM_IX(j, k)];
            if (i == j)
                v[CAM_IX(i, i)] = sqrt(max(sum, 1.0e-20));
            else
                v[CAM_IX(i, j)] = sum / v[CAM_IX(j, j)];
        }
    }
    [unroll]
    for (int i1 = 0; i1 < 9; i1++)
    {
        float sum = v[45 + i1];
        [unroll]
        for (int k1 = 0; k1 < i1; k1++)
            sum -= v[CAM_IX(i1, k1)] * th[k1];
        th[i1] = sum / v[CAM_IX(i1, i1)];
    }
    [unroll]
    for (int i2 = 8; i2 >= 0; i2--)
    {
        float sum = th[i2];
        [unroll]
        for (int k2 = i2 + 1; k2 < 9; k2++)
            sum -= v[CAM_IX(k2, i2)] * th[k2];
        th[i2] = sum / v[CAM_IX(i2, i2)];
    }
}

// The measurement and the filter. t^2 = (a1 a2 + b1 b2) / (a1^2 + b1^2) from the turn's two terms on each axis; its variance is
// J^T M^-1 J sigma^2 (J: how t^2 changes with each unknown) with the noise sigma^2 measured over the effective number of points the
// weights leave (they only rank the points). A Kalman filter merges it into the estimate; a measurement whose own uncertainty is
// above what Automatic FOV Strictness allows is ignored. Returns the new state.
float4 CamUpdate(float th[9], float v[CAM_SUMS], float t, float P, float4 st, float tS, bool fresh)
{
    float den = max(th[0] * th[0] + th[2] * th[2], 1.0e-20);
    float K = (th[0] * th[1] + th[2] * th[3]) / den;
    float J[9] = { (th[1] - 2.0 * th[0] * K) / den, th[0] / den, (th[3] - 2.0 * th[2] * K) / den, th[2] / den, 0.0, 0.0, 0.0, 0.0, 0.0 };
    // J^T M^-1 J = |L^-1 J|^2.
    float y[9];
    float quad = 0.0;
    [unroll]
    for (int i = 0; i < 9; i++)
    {
        float sum = J[i];
        [unroll]
        for (int k = 0; k < i; k++)
            sum -= v[CAM_IX(i, k)] * y[k];
        y[i] = sum / v[CAM_IX(i, i)];
        quad += y[i] * y[i];
    }
    float nEff = v[56] * v[56] / max(v[57], 1.0e-20);
    float sigma2 = v[54] / max(nEff - 9.0, 1.0);
    float varK = quad * sigma2;
    float nu = 0.0;
    float tLo = tan(10.0 * RC_PI / 180.0), tHi = tan(80.0 * RC_PI / 180.0);
    if (v[55] >= 40.0 && den > 1.0e-12 && K > tLo * tLo && K < tHi * tHi && varK > 0.0)
    {
        float tm = sqrt(K);
        float Vt = varK / (4.0 * K) + 2.5e-4 * K;        // + 1.5 % that no single frame can beat (the model is approximate)
        float maxRel = lerp(0.5, 0.05, AutoFOVStrictness);
        if (Vt < maxRel * maxRel * K)
        {
            // A change of field of view (a zoom): two measurements in a row far off on the same side. The estimate's own
            // uncertainty is then raised to the size of the change, so it follows at once.
            nu = (tm - t) * rsqrt(P + Vt);
            if (abs(nu) > 3.0 && abs(st.z) > 3.0 && nu * st.z > 0.0 && !fresh)
                P = max(P, (tm - t) * (tm - t));
            float g = P / (P + Vt);
            t += g * (tm - t);
            P *= 1.0 - g;
        }
    }
    // z: this frame's measurement against the estimate, in standard deviations (0 = none used), for the next frame's change test.
    return float4(clamp(t, tLo, tHi), P, nu, tS);
}


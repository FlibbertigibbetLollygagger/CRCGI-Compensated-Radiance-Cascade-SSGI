//! Prep
// ----------------------------------------------------------------------------
// Pass: geometry and hit light at cascade resolution
// ----------------------------------------------------------------------------

// HDR Light Pickup: how much brighter than the work signal shows it a picked-up colour really is. 1 at mid grey and below.
// A signal that already holds the range (HDR output): the part above paper white. SDR: the inverse of the
// game's tonemapper (the Input Tonemapper), normalised so mid grey stays where it is.
float PickupExpansion(float3 work)
{
    if (SignalIsHDR())
        return clamp(dot(work, LUMA) / max(dot(min(work, 1.0), LUMA), 1.0e-4), 1.0, HDRPickupRange);
    float3 lin = SRGBToLinear(saturate(work));
    float midScale = TMState().w;        // display / scene ratio of mid grey
    float lm = dot(lin, LUMA);
    if (lm <= 0.18 * midScale)
        return 1.0;                       // at or below mid grey: no expansion (a curve's toe would otherwise "expand" the darks)
    float3 sc = InvToneVecSel(GameTonemap, lin);
    return clamp(dot(sc, LUMA) / max(lm, 1.0e-4) * midScale, 1.0, HDRPickupRange);
}

// The colour of a light source. Display range clips the strongest channels of a coloured lamp first, which washes it out toward white:
// what is left of its saturation S is raised to 1 - (1 - S)^(1 + Emitter Color Boost) at the same hue and luminance.
float3 EmitterColor(float3 seen, float emitter)
{
    if (emitter <= 0.0)
        return seen;
    float3 c = SaturationGain(seen, 1.0 + EmitterColorBoost * emitter);
    return lerp(dot(seen, LUMA).xxx, c, lerp(1.0, EmitterColorInfluence, emitter));
}

// Depth selection window of the Prep pass: the texel's own block of CRCGI_RESOLUTION_DIVISOR^2 pixels plus a margin of half a texel
// (at least one pixel) on every side: 3 x 3 at divisor 1, 4 x 4 at 2, 8 x 8 at 4 (the divisor check at the top allows no other).
#if CRCGI_RESOLUTION_DIVISOR == 1
    #define PREP_M 1
    #define PREP_W 3
#elif CRCGI_RESOLUTION_DIVISOR == 2
    #define PREP_M 1
    #define PREP_W 4
#else
    #define PREP_M 2
    #define PREP_W 8
#endif

// Robust fit of the inverse-depth plane w = z0 + a x + b y (x, y in pixels from the window centre) over the window, two rounds of re-weighted least squares
// started from the plane through pixel 'p0' with its smaller one-sided slopes. A pixel's weight falls with its residual to the plane
// (tau = 0.4 % of the depth), so pixels of another surface have no say. cov = the share of the window that lies on the plane.
void PrepPlaneFit(float zw[PREP_W * PREP_W], int p0, out float z0, out float a, out float b, out float cov)
{
    const float c = 0.5 * float(PREP_W - 1);
    int ix = p0 % PREP_W, iy = p0 / PREP_W;
    float zp = rcp(zw[p0]);
    float zr = rcp(zw[iy * PREP_W + min(ix + 1, PREP_W - 1)]), zl = rcp(zw[iy * PREP_W + max(ix - 1, 0)]);
    float zd = rcp(zw[min(iy + 1, PREP_W - 1) * PREP_W + ix]), zu = rcp(zw[max(iy - 1, 0) * PREP_W + ix]);
    a = (abs(zr - zp) < abs(zp - zl)) ? zr - zp : zp - zl;
    b = (abs(zd - zp) < abs(zp - zu)) ? zd - zp : zp - zu;
    z0 = zp - a * (float(ix) - c) - b * (float(iy) - c);
    float tau = max(zp * 0.004, 2.0e-5 * zp * zp);
    cov = 0.0;
    [loop]
    for (int it = 0; it < 2; it++)
    {
        float sw = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0, syy = 0.0, sz = 0.0, sxz = 0.0, syz = 0.0;
        float on = 0.0;
        [loop]
        for (int k = 0; k < PREP_W * PREP_W; k++)
        {
            float x = float(k % PREP_W) - c, y = float(k / PREP_W) - c;
            float wSample = rcp(zw[k]);
            float res = wSample - (z0 + a * x + b * y);
            float wr = exp(-(res * res) / (tau * tau));
            float w = wr / (1.0 + (x * x + y * y) / (c * c + 1.0));
            on += wr;
            sw += w;  sx += w * x;  sy += w * y;
            sxx += w * x * x;  sxy += w * x * y;  syy += w * y * y;
            sz += w * wSample;  sxz += w * x * wSample;  syz += w * y * wSample;
        }
        cov = on / float(PREP_W * PREP_W);
        // 3 x 3 normal equations [sw sx sy; sx sxx sxy; sy sxy syy] (z0, a, b) = (sz, sxz, syz), by Cramer's rule.
        float c00 = sxx * syy - sxy * sxy, c01 = sxy * sy - sx * syy, c02 = sx * sxy - sxx * sy;
        float det = sw * c00 + sx * c01 + sy * c02;
        if (abs(det) > 1.0e-4 * max(sw * sxx * syy, 1.0e-12))
        {
            float c11 = sw * syy - sy * sy, c12 = sx * sy - sw * sxy, c22 = sw * sxx - sx * sx;
            z0 = (c00 * sz + c01 * sxz + c02 * syz) / det;
            a  = (c01 * sz + c11 * sxz + c12 * syz) / det;
            b  = (c02 * sz + c12 * sxz + c22 * syz) / det;
        }
        if (cov > 0.97)
            break;                                       // the whole window is one plane: the second round would find the same one
    }
}

// Geometry, thickness and hit light of one cascade texel.
// Depth: the full-res depths of a window around the texel (8 x 8 pixels at divisor 4, see PREP_W) are fitted by a robust plane through
// the NEAREST pixel of the texel's own block (thin geometry survives). The plane is evaluated at the texel centre, so the stored depth
// does not jump between pixels when the camera or the game's TAA jitter moves by a pixel, and it never invents an in-between depth.
// A nearest pixel that almost nothing else in the window agrees with (fewer than 3 pixels: a speck, a single noisy depth) is skipped
// for the next surface. The share of the window on the plane measures how thin the feature is: features thinner than about a quarter
// of the window (grass, foliage, wires) are stored at their own pixel, their normal turns towards the camera (a rebuilt normal is noise
// there) and they are marked thin for the Occlusion.
// Normal: the full-resolution geometry pass's at the chosen pixel (that pass runs first, so normals are rebuilt and smoothed once
// per frame), turned towards the camera on thin features.
void PS_Prep(float4 pos : SV_Position, float2 uv : TexCoord, out float4 geoZ : SV_Target0, out float4 geoN : SV_Target1,
             out float4 rad : SV_Target2, out float4 thinOut : SV_Target3)
{
    if (!GeometryOn())
        discard;
    float2 px = ReShade::PixelSize;
    const float c = 0.5 * float(PREP_W - 1);
    float zw[PREP_W * PREP_W];
    int p0 = 0;
    float zmin = 1.0e9;
    [loop]
    for (int k = 0; k < PREP_W * PREP_W; k++)
    {
        int ix = k % PREP_W, iy = k / PREP_W;
        float z = max(GetLinearDepth(uv + (float2(ix, iy) - c) * px), 1e-4);
        zw[k] = z;
        bool core = ix >= PREP_M && ix < PREP_M + CRCGI_RESOLUTION_DIVISOR && iy >= PREP_M && iy < PREP_M + CRCGI_RESOLUTION_DIVISOR;
        if (core && z < zmin)
        {
            zmin = z;
            p0 = k;
        }
    }

    // The surface this texel held last frame, where the picture moved from. An upscaler or TAA shifts the depth by a fraction of a
    // pixel every frame, so a blade, a wire or a silhouette at the border of the block is inside it in one frame and outside in the
    // next, and the texel (its light, its probe, its history) flips between the feature and what is behind it. The window reaches
    // PREP_M pixels past the block: while last frame's nearer surface is still in it, the texel stays on it.
    float4 geoWas = float4(0, 0, 0, 0);
    if (TemporalOn && CamStateAt(4).x < 0.5)
    {
        float2 uvWas = HistoryUV(uv, tex2Dlod(sFlow0, float4(uv, 0, 0)).xy);
        if (all(uvWas > 0.0) && all(uvWas < 1.0))
            geoWas = tex2Dlod(sGeoPrev, float4(uvWas, 0, 0));
    }
    [branch]
    if (geoWas.z > 0.0 && geoWas.z < zmin * 0.98)
    {
        float miss = 0.015 * geoWas.z;
        [loop]
        for (int k2 = 0; k2 < PREP_W * PREP_W; k2++)
        {
            float off = abs(zw[k2] - geoWas.z);
            if (off < miss)
            {
                miss = off;
                p0 = k2;
            }
        }
        zmin = zw[p0];
    }

    float z0, a, b, cov;
    PrepPlaneFit(zw, p0, z0, a, b, cov);
    if (cov * float(PREP_W * PREP_W) < 3.0)
    {
        // A speck: take the nearest core pixel that is not on its plane, and fit again.
        float wNear = rcp(zmin);
        float tau = max(wNear * 0.004, 2.0e-5 * wNear * wNear);
        int p1 = p0;
        float z1 = 1.0e9;
        [loop]
        for (int k2 = 0; k2 < PREP_W * PREP_W; k2++)
        {
            int ix = k2 % PREP_W, iy = k2 / PREP_W;
            bool core = ix >= PREP_M && ix < PREP_M + CRCGI_RESOLUTION_DIVISOR && iy >= PREP_M && iy < PREP_M + CRCGI_RESOLUTION_DIVISOR;
            float res = rcp(zw[k2]) - (z0 + a * (float(ix) - c) + b * (float(iy) - c));
            if (core && abs(res) > 3.0 * tau && zw[k2] < z1)
            {
                z1 = zw[k2];
                p1 = k2;
            }
        }
        if (p1 != p0)
        {
            p0 = p1;
            PrepPlaneFit(zw, p0, z0, a, b, cov);
        }
    }

    // Thin: under a quarter of the window on the plane. Thin features stay at their own pixel (no extrapolation off the feature).
    float thin = 1.0 - smoothstep(0.08, 0.3, cov);
    float2 o0 = float2(float(p0 % PREP_W), float(p0 / PREP_W)) - c;
    float2 oc = o0 * thin;                                   // 0 = texel centre, o0 = the chosen pixel
    float2 uvc = uv + oc * px;
    float zp = zw[p0];
    float w = z0 + dot(float2(a, b), oc);
    float fittedZ = w > 1e-6 ? rcp(w) : zp;
    float pixelSpan = abs(oc.x - o0.x) + abs(oc.y - o0.y);
    float2 th = TanHalf();
    float allowance = zp * (0.02 + PixelAngleT(th) * pixelSpan / max(sin(SilhouetteAngle * (RC_PI / 180.0)), 1e-4));
    float zc = max(zp + sign(fittedZ - zp) * SoftDepthCap(abs(fittedZ - zp), allowance), 1e-4);
    float3 pc = ViewPosT(uvc, zc, th);
    // The normal of the full-resolution geometry pass (run before this one) at the chosen pixel: rebuilt and, with Smoothed Normals,
    // averaged once per frame there, then blended towards the fitted plane's normal below. Thin features still turn towards the camera
    // at this resolution.
    float4 geoC = GeoFullAtZ(uvc, zp);
    float3 n = geoC.xyz;
    if (SmoothNormals)
    {
        // The shade normal (cascade rays, parent merging and the contact occlusion read it) from the plane this pass has just fitted
        // over its whole window: w = z0 + a x + b y in inverse depth is n . R(uv) / d, so (a, b) are the normal's x and y over the view
        // plane's step per pixel and z0 gives its z; faced to the camera. It is steadier than the 3 x 3 rebuild of GeoFull, which turns
        // with a pixel of depth noise when an upscaler jitters the depth. GeoFull itself stays as it is, so the upsample, the resolve and
        // the silhouettes keep their crisp normal. Weight: Normal Smoothing Radius (the larger, the more of the plane), only where the
        // plane covers the window (thin features and silhouette pixels have little say), and, by Normal Smoothing Edge Stop, not across
        // a crease where the two normals part.
        float3 r0 = ViewPosT(uv, 1.0, th);
        float2 rpx = ViewPosT(uv + px, 1.0, th).xy - r0.xy;
        float3 npl = float3(a / rpx.x, b / rpx.y, 0.0);
        npl.z = z0 - dot(npl.xy, r0.xy);
        npl = -normalize(npl);
        float crease = saturate((dot(n, npl) - 0.5) / 0.4);
        // The window reaches past the screen's border there, and what it reads out there repeats the border's depth, which flattens the
        // fitted plane and turns its normal to the camera: the plane's say fades out over the last window width of the screen.
        float2 em = min(uv, 1.0 - uv) / ((c + 1.0) * px);
        float kPlane = saturate(NormalSmoothTexels / 1.5) * (1.0 - max(thin, geoC.w)) * smoothstep(0.35, 0.75, cov)
                     * lerp(1.0, crease, NormalSmoothEdgeStop) * saturate(min(em.x, em.y));
        n = normalize(lerp(n, npl, kPlane));
    }
    n = normalize(lerp(n, -normalize(pc), thin));

    // Thickness from the silhouette: opposing depth edges along an axis give a screen-space chord estimate (2 sqrt(d1 d2)). It is not
    // the physical thickness of the mesh; a single wall border does not constrain it. An edge the search does not reach lies beyond its
    // last step, so it counts at that distance: the estimate is then the least the object can be (wider objects are limited by Object
    // Thickness Cap in any case). Three things keep it steady on thin geometry:
    //  - The search steps out 1, 2, 4, 8 ... pixels and then narrows the step past the edge down to the exact pixel by bisection. With
    //    the powers of two alone a pole that moves by a pixel would jump by 40 % in thickness.
    //  - A surface nearer than the tangent plane by the gap ends the object as well as one farther behind it (what is in front hides
    //    its extent there). Otherwise a branch beside or in front of another one has no edge on that side, and its estimate flips
    //    between "measured" and "none" as the two move.
    //  - The estimate is blended with last frame's at the position the picture moved from (on the same surface), in log space, which
    //    evens out the remaining one-pixel steps of the game's TAA jitter.
    // The search runs along four axes (x, y and both diagonals, each both ways): with the two screen axes alone a pole or rope at 45
    // degrees measured about 1.4 times its width and pulsed in thickness as the camera rolled past it. A diagonal step of one moves
    // sqrt(2) pixels, so its distances are scaled to pixels before the chord is formed and the thinnest axis gives the estimate.
    float thick;
    {
        float gapZ = SilhouetteDepthGap * zc;
        int searchSteps = clamp(SilhouetteSearchSteps, 1, 6);
        float reach = float(int(1) << (searchSteps - 1));   // the last distance searched
        float capPx = 1.1 * ObjectThickness / (min(ThinObjectScale, 1.0) * PixelAngleT(th));
        float capProduct = 0.25 * capPx * capPx;             // d1 x d2 of a chord as long as the cap (and a tenth)
        float dEdge[8];
        // The tangent plane's depth at a pixel is pn / (n . ray), and n . ray is linear across the screen: taken once, then stepped.
        float pn = dot(pc, n);
        float ray0 = pn / zc;
        float2 rayStep = 2.0 * px * th * n.xy;
        [loop]
        for (int k = 0; k < 8; k++)
        {
            float2 dir = (k < 4) ? float2((k == 0) ? 1.0 : ((k == 1) ? -1.0 : 0.0), (k == 2) ? 1.0 : ((k == 3) ? -1.0 : 0.0))
                                 : float2((k == 4 || k == 7) ? 1.0 : -1.0, (k == 4 || k == 6) ? 1.0 : -1.0);
            dEdge[k] = 1e4;
            // The diagonals only when an axis found an edge: a pole at 45 degrees crosses x and y within 1.41 times its width, so on a
            // surface with neither the diagonals find nothing either, and the middle of a wall or floor costs half.
            if (k >= 4 && min(min(dEdge[0], dEdge[1]), min(dEdge[2], dEdge[3])) > 1e3)
                continue;
            float lo = 0.0;                                    // last distance still on the object
            float rayD = dot(dir, rayStep);
            // Past Object Thickness Cap a chord counts as the cap, so an edge farther out than 'far' cannot change what anything reads.
            float far = capProduct / (((k & 1) == 0) ? 1.0 : min(dEdge[max(k - 1, 0)], reach)) * ((k < 4) ? 1.0 : 0.5);
            [loop]
            for (int r = 0; r < searchSteps; r++)
            {
                if (lo >= far)
                    break;
                float dist = float(1 << r);
                float2 u = uvc + dir * dist * px;
                float zt = pn / min(ray0 + rayD * dist, -1e-3);    // depth of the tangent plane there
                float zs = GetLinearDepth((floor(u / px + 0.001) + 0.5) * px);
                if (zs > max(zt, zc) + gapZ || zs < min(zt, zc) - gapZ)
                {
                    dEdge[k] = dist;
                    break;
                }
                lo = dist;
            }
            // Bisection between the last distance on the object and the first one past its edge, down to the first pixel past it
            // (the same measure as before, at every pixel instead of every power of two).
            [loop]
            for (int b2 = 0; b2 < 4; b2++)
            {
                if (dEdge[k] > 1e3 || dEdge[k] - lo <= 1.5)
                    break;
                float mid = floor(0.5 * (lo + dEdge[k]));
                float2 u = uvc + dir * mid * px;
                float zt = pn / min(ray0 + rayD * mid, -1e-3);
                float zs = GetLinearDepth((floor(u / px + 0.001) + 0.5) * px);
                if (zs > max(zt, zc) + gapZ || zs < min(zt, zc) - gapZ)
                    dEdge[k] = mid;
                else
                    lo = mid;
            }
        }
        float cx = min(dEdge[0], reach) * min(dEdge[1], reach);
        float cy = min(dEdge[2], reach) * min(dEdge[3], reach);
        float cd = 2.0 * min(dEdge[4], reach) * min(dEdge[5], reach);              // diagonal steps are sqrt(2) pixels each
        float ce = 2.0 * min(dEdge[6], reach) * min(dEdge[7], reach);
        thick = 2.0 * sqrt(min(min(cx, cy), min(cd, ce))) * PixelAngleT(th) * zc;

        // Last frame's estimate on the same surface (GeoPrev keeps the stored thickness in w).
        if (geoWas.z > 0.0 && geoWas.z < SkyDepthThreshold && geoWas.w > 0.0)
        {
            float normalMatch = smoothstep(0.8, 0.95, dot(n, OctDecode(geoWas.xy)));
            float wT = 0.7 * saturate(1.0 - abs(geoWas.z - zc) / (0.02 * zc)) * normalMatch;
            if (wT > 0.0)
                thick = exp(lerp(log(max(thick, 1.0e-6)), log(max(geoWas.w, 1.0e-6)), wT));
        }
    }

    // Light this surface gives a ray that hits it (the GI only: with the GI off this pass only rebuilds the geometry the Occlusion reads).
    float3 light = float3(0, 0, 0);
    float rawLum = 0.0;
    [branch]
    if (GIOn())
    {
        // Light this surface gives a ray that hits it, pre-filtered around the same pixel.
        float2 texel = px * (PickupBlurTexels * RC_DIV);
        static const float2 OFFS[5] = { float2(0, 0), float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
        float3 sumD = float3(0, 0, 0);
        [unroll]
        for (int t = 0; t < 5; t++)
            sumD += WorkToLight(BackBufferWork(uvc + texel * OFFS[t]));   // averaged as light
        float3 avg = LightToWork(sumD / 5.0);
        if (ConvertTonemapper && PickupAfterConversion && !SignalIsHDR())
            avg = ConvertTone(avg);   // rays pick up the converted image
        float3 display = pow(max(avg, 1e-4), PreFilterGamma);
        rawLum = dot(display, LUMA);

        // Lit-surface and emitter weighting. The surface weight is continuous in the luminance (a saturating curve, half
        // weight at the threshold), so a small change in shading from wind, the camera or a moving character can never flip
        // a pixel between 'source' and 'not a source' (that cliff made grass tips glow and their bases go dark).
        float surfaceWeight = rawLum / (rawLum + ExposedBounceThreshold(tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x) + 1.0e-4);
        // Peak channel as well as luma, so a saturated neon or flame counts; and only what stands out from the scene.
        float peak = max(display.r, max(display.g, display.b));
        float metric = max(rawLum, 0.7 * peak);
        float emitterFactor = EmitterFactor(metric) * EmitterContrast(peak, tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x);
        rawLum = lerp(rawLum, metric, emitterFactor);      // handed on in alpha: what the later emitter tests read
        float lamp = lerp(1.0, EmitterBoost, emitterFactor * EmitterBrightnessInfluence);
        float gain = 1.0;
        // HDR Light Pickup: bright sources keep (part of) the range the SDR image squeezed out of them.
        if (HDRPickupBoost > 0.0)
            gain *= lerp(1.0, PickupExpansion(avg), HDRPickupBoost);
        float3 seen = WorkToLight(display);
        // The cap comes after every gain: it limits the light that is handed on, whatever made it bright. Before the gains, a boosted
        // lamp left the cap behind by the whole boost.
        // Where the picture is at the top of its range (a flame, a lamp) the true brightness is already lost, so the boost there is
        // not compressed again: there the knee moves with it and knee(boost * L) becomes boost * knee(L). Elsewhere it is unchanged.
        float nearClip = smoothstep(0.75, 0.95, peak);
        light = SoftKnee(EmitterColor(seen, emitterFactor) * (gain * lamp), MaxSampleLuminance * lerp(1.0, lamp, nearClip)) * surfaceWeight;

        // Relit pickup. Where last frame's GI is known for this surface, the light it hands on is built from what this effect
        // knows instead of from the game's baked lighting: reflectance (the pixel's hue and its detail relative to the plane-local
        // average, so the slowly-changing baked lighting is divided out) times the light that reached the spot last frame (the
        // sources and bounces on screen, and the sky through the cascades' visibility). Emitters and bright, directly lit
        // surfaces keep the image: direct light is in the image but not in the GI. Relit Pickup Bias blends the two.
        if (RelitBias > 0.0 && zc < SkyDepthThreshold)
        {
            float4 flR = tex2Dlod(sFlow0, float4(uv, 0, 0));
            float2 uvR = HistoryUV(uvc, flR.xy);
            if (all(uvR > 0.0) && all(uvR < 1.0))
            {
                float4 gpR = tex2Dlod(sHist, float4(uvR, 0, 0));
                float wR = saturate(1.0 - RelDepth(gpR.a, zc) / 0.1) * exp(-max(flR.z - 0.01, 0.0) * MotionRejection);
                if (wR > 1.0e-3 && !IsBad(gpR.rgb))
                {
                    float reflectance;
                    // Plane-local average of the image luminance (depth-weighted ring), to take the baked lighting out.
                    static const float2 RING[8] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                                                    float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(0.7071, -0.7071), float2(-0.7071, -0.7071) };
                    // Reflectance detail is a ratio of light, not of encoded values (those flatten it by the display gamma).
                    float lumC = LumToLight(tex2Dlod(sLuma, float4(uvc, 0, 0)).r);
                    float sumL = lumC;
                    float sumW = 1.0;
                    [unroll]
                    for (int q = 0; q < 8; q++)
                    {
                        float2 uq = clamp(uvc + RING[q] * (RelitDetailRadius * RC_DIV) * px, px, 1.0 - px);
                        // Same surface = near the fitted plane at that spot (a grazing floor's depth runs away from the centre's).
                        float zq = (cov > 0.5) ? rcp(max(z0 + dot(float2(a, b), (uq - uv) / px), 1.0e-6)) : zc;
                        float wq = exp(-RelDepth(GetLinearDepth(uq), zq) * 12.0);
                        sumL += LumToLight(tex2Dlod(sLuma, float4(uq, 0, 0)).r) * wq;
                        sumW += wq;
                    }
                    float detail = lerp(1.0, clamp(lumC / max(sumL / sumW, 1.0e-4), 0.25, 2.5), RelitDetail);
                    reflectance = clamp(RelitReflectance * detail, 0.02, 0.9);   // below 1, or two relit walls never settle

                    float3 E = PhysicalGI(Clean(tex2Dlod(sHistLin, float4(uvR, 0, 0)).rgb));
                    float3 tint = SurfaceChroma(seen, dot(seen, LUMA), E, reflectance);   // the GI's own colour divided out (no compounding)
                    float3 relit = SoftKnee(tint * reflectance * E, MaxSampleLuminance);

                    float keep = max(emitterFactor, smoothstep(0.25, 0.7, rawLum) * RelitKeepBright);
                    light = lerp(light, relit, RelitBias * (1.0 - keep) * wR);
                }
            }
        }
    }

    else
        rawLum = pow(max(tex2Dlod(sLuma, float4(uvc, 0, 0)).r, 1e-4), PreFilterGamma);   // the Occlusion's emitter test reads it

    // (Multibounce is added where a ray of a longer cascade lands: see MultibounceLight.)
    if (zc >= SkyDepthThreshold)
        light = float3(0, 0, 0);   // sky is never a hit; keep it out of the filtered / mipped reads

    bool sky = zc >= SkyDepthThreshold;
    geoZ = float4(zc, 0, 0, 1);
    // Half-precision depth for the weight taps: sky as 4, other depths kept safely below the sky threshold after rounding.
    geoN = float4(OctEncode(n), sky ? 4.0 : min(zc, SkyDepthThreshold * 0.999), min(thick, 6.0e4));
    rad = float4(Clean(light), rawLum);
    thinOut = float4(sky ? 0.0 : thin, 0, 0, 1);
}

#if CRCGI_SECONDARY_DIVISOR > 0
// Pass: multibounce map at the secondary resolution (effect resolution / CRCGI_SECONDARY_DIVISOR).
float4 PS_MBMap(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!MultibounceOn() || !SceneHasDepth())
        discard;                                   // read only while the multibounce is on
    float zc = GeoDepth(uv);
    if (zc >= SkyDepthThreshold)
        return float4(0, 0, 0, 0);
    float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 uvH = HistoryUV(uv, fl.xy);
    if (any(uvH <= 0.0) || any(uvH >= 1.0))
        return float4(0, 0, 0, 0);
    // Last frame's accumulated GI gathered at two ranges, like two rough cascades: the centre and four near taps at the map's own
    // texel size, four far taps two mips wider. Each tap keeps only the surface at this depth, so the light stays on its side of an
    // edge; rgb and weight are summed together (premultiplied), so colour and energy survive the gaps and the later mips.
    static const float2 OFF[9] = { float2(0, 0), float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                            float2(3, 3), float2(-3, 3), float2(3, -3), float2(-3, -3) };
    const float lodNear = log2(float(CRCGI_SECONDARY_DIVISOR));
    float2 texel = 1.0 / float2(SEC_W, SEC_H);
    float3 sum = float3(0, 0, 0);
    float ws = 0.0;
    [unroll]
    for (int k = 0; k < 9; k++)
    {
        bool wide = k > 4;
        float2 uvT = uvH + OFF[k] * texel;
        float lodT = wide ? min(lodNear + 2.0, 4.0) : lodNear;
        float zT = tex2Dlod(sHist, float4(uvT, 0, 0)).a;
        float w = ((k == 0) ? 0.32 : (wide ? 0.07 : 0.10)) * saturate(1.0 - RelDepth(zT, zc) / (wide ? 0.25 : 0.1));
        if (any(uvT <= 0.0) || any(uvT >= 1.0))
            w = 0.0;
        sum += Clean(tex2Dlod(sHistLin, float4(uvT, 0, lodT)).rgb) * w;
        ws += w;
    }
    float conf = exp(-max(fl.z - 0.01, 0.0) * MotionRejection);
    return float4(sum * conf, ws);
}
#endif


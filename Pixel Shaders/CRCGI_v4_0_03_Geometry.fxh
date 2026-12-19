// Pass: full-resolution geometry. The upsample and the Occlusion work per screen pixel, and their weights need the normal of that very
// pixel: a robust 3 x 3 plane fit (the same fit as everywhere, edges ignored), instead of the 4-tap rebuild each
// of them made for itself. The same 8 taps (plus 4 at 2 pixels) find thin features at full resolution: a pixel in front of both sides
// along one of four axes 1 pixel away, or along x or y 2 pixels away, by 0.3 % of its depth or more (fully thin at 0.9 %). A thin pixel's normal turns
// towards the camera, as in the Prep pass (a rebuilt normal is noise there).
// The result is stored for 1 of every 2 pixels per axis (GEO_W x GEO_H, GeoSource): each texel is computed exactly as before from its
// own pixel's full-resolution neighbours, so the normal, the thin test and the Normal Smoothing Radius (in screen pixels) keep their
// meaning; readers pick the texel on their own surface (GeoFullAt). The silhouettes of the edge anti-aliasing need every pixel and
// have their own full-resolution pass (Edges).
// ----------------------------------------------------------------------------
#if CRCGI_EDGE_AA
// Silhouette test for the edge anti-aliasing, in inverse depth (linear across the screen on any plane): the step from this pixel to
// its neighbour must be a depth step of more than the threshold (relative) and more than twice the slope on either side of it, so a
// slanted floor or wall, however steep, never counts. The sky counts as infinitely far.
float EdgeAAThreshold() { return lerp(0.03, 0.01, EdgeAAQuality); }
float EdgeW(float z) { return (z < SkyDepthThreshold) ? 1.0 / max(z, 1e-6) : 0.0; }
float EdgeStep(float zIn, float zP, float zN, float zNN)   // zIn = the pixel on this side, zP = this pixel, zN / zNN = across the edge
{
    float wIn = EdgeW(zIn), wP = EdgeW(zP), wN = EdgeW(zN), wNN = EdgeW(zNN);
    float jump = abs(wN - wP);
    float slope = max(abs(wP - wIn), abs(wNN - wN));
    return (jump > EdgeAAThreshold() * max(wN, wP) && jump > 2.0 * slope) ? 1.0 : 0.0;
}
#endif

float4 PS_GeoFull(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;                                   // read by the GI and the Occlusion only
    uv = (float2(GeoSource(int2(floor(pos.xy)))) + 0.5) / float2(BUFFER_WIDTH, BUFFER_HEIGHT);   // the screen pixel of this texel
    float z = GetStabilizedLinearDepth(uv);
    if (z >= SkyDepthThreshold)
        return float4(0.0, 0.0, 0.0, z);
    z = max(z, 1e-4);
    float dz[25];
    ReconNormalTaps(uv, z, 1, 1.0, dz);              // the 8 neighbours, shared by the fit and the 1-pixel thin test
    float3 n;
    {
        bool edge;
        n = ReconNormalFromTaps(uv, z, tan(SilhouetteAngle * (RC_PI / 180.0)), 1, 1.0, dz, edge);
    }
    // 1 pixel: the opposite neighbours along x, y and the two diagonals (the fit's own taps); 2 pixels: along x and y (4 more taps).
    float ext = 0.0;
    float2 pr[4] = { float2(dz[13], dz[11]), float2(dz[17], dz[7]), float2(dz[18], dz[6]), float2(dz[8], dz[16]) };
    [unroll]
    for (int q = 0; q < 4; q++)
    {
        if (pr[q].x > 0.0 && pr[q].y > 0.0)
            ext = max(ext, min(pr[q].x, pr[q].y));
        if (q < 2)
        {
            float2 o = ((q == 0) ? float2(2, 0) : float2(0, 2)) * ReShade::PixelSize;
            float da = GetStabilizedLinearDepth(uv + o) - z;
            float db = GetStabilizedLinearDepth(uv - o) - z;
            if (da > 0.0 && db > 0.0)
                ext = max(ext, min(da, db));
        }
    }
    float thin = saturate((ext / z - 0.003) / 0.006);
    if (SmoothNormals)
        n = SmoothRebuiltNormal(uv, ViewPos(uv, z), n);
    n = normalize(lerp(n, -normalize(ViewPos(uv, z)), thin));
    return float4(OctEncode(n), thin, z);
}

#if CRCGI_EDGE_AA
// Pass: the silhouettes of every screen pixel for the edge anti-aliasing (left and top side), from 7 depth taps.
float4 PS_Edges(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!EdgeAAOn())
        discard;                                   // read by the edge anti-aliasing only
    if (!SceneHasDepth())
        return float4(0, 0, 0, 0);                 // no depth (a menu, a map): no silhouettes, and no depth read
    float2 px = ReShade::PixelSize;
    float z = GetLinearDepth(uv);
    if (z >= SkyDepthThreshold)
    {
        // Sky: an edge wherever the neighbour to the left or above is not sky.
        return float4((GetLinearDepth(uv - float2(px.x, 0)) < SkyDepthThreshold) ? 1.0 : 0.0,
                      (GetLinearDepth(uv - float2(0, px.y)) < SkyDepthThreshold) ? 1.0 : 0.0, 0.0, 0.0);
    }
    z = max(z, 1e-4);
    // Left edge: right neighbour | this | left | 2 left. Top edge: below | this | above | 2 above.
    return float4(EdgeStep(GetLinearDepth(uv + float2(px.x, 0)), z, GetLinearDepth(uv - float2(px.x, 0)), GetLinearDepth(uv - float2(2.0 * px.x, 0))),
                  EdgeStep(GetLinearDepth(uv + float2(0, px.y)), z, GetLinearDepth(uv - float2(0, px.y)), GetLinearDepth(uv - float2(0, 2.0 * px.y))),
                  0.0, 0.0);
}
#endif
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
    [unroll]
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
        float z = max(GetStabilizedLinearDepth(uv + (float2(ix, iy) - c) * px), 1e-4);
        zw[k] = z;
        bool core = ix >= PREP_M && ix < PREP_M + CRCGI_RESOLUTION_DIVISOR && iy >= PREP_M && iy < PREP_M + CRCGI_RESOLUTION_DIVISOR;
        if (core && z < zmin)
        {
            zmin = z;
            p0 = k;
        }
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
    float allowance = zp * (0.02 + PixelAngle() * pixelSpan / max(sin(SilhouetteAngle * (RC_PI / 180.0)), 1e-4));
    float zc = max(zp + sign(fittedZ - zp) * SoftDepthCap(abs(fittedZ - zp), allowance), 1e-4);
    float3 pc = ViewPos(uvc, zc);
    // The normal of the full-resolution geometry pass (run before this one) at the chosen pixel: rebuilt and, with Smoothed Normals,
    // averaged once per frame there. Thin features still turn towards the camera at this resolution.
    float3 n = GeoFullAtZ(uvc, zp).xyz;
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
        float dEdge[8];
        [unroll]
        for (int k = 0; k < 8; k++)
        {
            float2 dir = (k < 4) ? float2((k == 0) ? 1.0 : ((k == 1) ? -1.0 : 0.0), (k == 2) ? 1.0 : ((k == 3) ? -1.0 : 0.0))
                                 : float2((k == 4 || k == 7) ? 1.0 : -1.0, (k == 4 || k == 6) ? 1.0 : -1.0);
            dEdge[k] = 1e4;
            float lo = 0.0;                                    // last distance still on the object
            [unroll]
            for (int r = 0; r < 6; r++)
            {
                float dist = float(1 << r);
                if (r < SilhouetteSearchSteps && dEdge[k] > 1e3)
                {
                    float2 u = uvc + dir * dist * px;
                    float zt = dot(pc, n) / min(dot(ViewPos(u, 1.0), n), -1e-3);   // depth of the tangent plane there
                    float zs = GetStabilizedLinearDepth((floor(u / px + 0.001) + 0.5) * px);
                    if (zs > max(zt, zc) + gapZ || zs < min(zt, zc) - gapZ)
                        dEdge[k] = dist;
                    else
                        lo = dist;
                }
            }
            // Bisection between the last distance on the object and the first one past its edge, down to the first pixel past it
            // (the same measure as before, at every pixel instead of every power of two).
            [unroll]
            for (int b2 = 0; b2 < 4; b2++)
            {
                if (dEdge[k] < 1e3 && dEdge[k] - lo > 1.5)
                {
                    float mid = floor(0.5 * (lo + dEdge[k]));
                    float2 u = uvc + dir * mid * px;
                    float zt = dot(pc, n) / min(dot(ViewPos(u, 1.0), n), -1e-3);
                    float zs = GetStabilizedLinearDepth((floor(u / px + 0.001) + 0.5) * px);
                    if (zs > max(zt, zc) + gapZ || zs < min(zt, zc) - gapZ)
                        dEdge[k] = mid;
                    else
                        lo = mid;
                }
            }
        }
        float reach = float(int(1) << (clamp(SilhouetteSearchSteps, 1, 6) - 1));   // the last distance searched
        float cx = min(dEdge[0], reach) * min(dEdge[1], reach);
        float cy = min(dEdge[2], reach) * min(dEdge[3], reach);
        float cd = 2.0 * min(dEdge[4], reach) * min(dEdge[5], reach);              // diagonal steps are sqrt(2) pixels each
        float ce = 2.0 * min(dEdge[6], reach) * min(dEdge[7], reach);
        thick = 2.0 * sqrt(min(min(cx, cy), min(cd, ce))) * PixelAngle() * zc;

        // Last frame's estimate on the same surface (GeoPrev keeps the stored thickness in w).
        float4 flT = tex2Dlod(sFlow0, float4(uv, 0, 0));
        float2 uvT = HistoryUV(uv, flT.xy);
        if (TemporalOn && CamStateAt(4).x < 0.5 && all(uvT > 0.0) && all(uvT < 1.0))
        {
            float4 gT = tex2Dlod(sGeoPrev, float4(uvT, 0, 0));
            float normalMatch = smoothstep(0.8, 0.95, dot(n, OctDecode(gT.xy)));
            float wT = 0.7 * saturate(1.0 - abs(gT.z - zc) / (0.02 * zc)) * normalMatch;
            if (gT.z < SkyDepthThreshold && gT.w > 0.0 && wT > 0.0)
                thick = exp(lerp(log(max(thick, 1.0e-6)), log(max(gT.w, 1.0e-6)), wT));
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
            sumD += BackBufferWork(uvc + texel * OFFS[t]);
        float3 avg = sumD / 5.0;
        if (ConvertTonemapper && PickupAfterConversion && !SignalIsHDR())
            avg = ConvertTone(avg);   // rays pick up the converted image
        float3 display = pow(max(avg, 1e-4), PreFilterGamma);
        rawLum = dot(display, LUMA);

        // Lit-surface and emitter weighting. The surface weight is continuous in the luminance (a saturating curve, half
        // weight at the threshold), so a small change in shading from wind, the camera or a moving character can never flip
        // a pixel between 'source' and 'not a source' (that cliff made grass tips glow and their bases go dark).
        float surfaceWeight = rawLum / (rawLum + SurfaceBounceThreshold + 1.0e-4);
        float emitterRange = max(EmitterThreshold / EmitterSensitivity, 0.01);
        float emitterFactor = smoothstep(EmitterThreshold, EmitterThreshold + emitterRange * 0.5, rawLum);
        float weight = lerp(surfaceWeight, surfaceWeight * EmitterBoost, emitterFactor);
        // HDR Light Pickup: bright sources keep (part of) the range the SDR image squeezed out of them.
        if (HDRPickupBoost > 0.0)
            weight *= lerp(1.0, PickupExpansion(avg), HDRPickupBoost);
        light = ClampLuminance(display, MaxSampleLuminance) * weight;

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
                float4 gpR = tex2Dlod(sTA, float4(uvR, 0, 0));
                float wR = saturate(1.0 - RelDepth(gpR.a, zc) / 0.1) * exp(-max(flR.z - 0.01, 0.0) * MotionRejection);
                if (wR > 1.0e-3 && !IsBad(gpR.rgb))
                {
                    float3 tint = display / max(rawLum, 1.0e-4);            // hue of the surface at unit luminance
                    float reflectance;
                    // Plane-local average of the image luminance (depth-weighted ring), to take the baked lighting out.
                    static const float2 RING[8] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                                                    float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(0.7071, -0.7071), float2(-0.7071, -0.7071) };
                    float lumC = tex2Dlod(sLuma, float4(uvc, 0, 0)).r;
                    float sumL = lumC;
                    float sumW = 1.0;
                    [unroll]
                    for (int q = 0; q < 8; q++)
                    {
                        float2 uq = clamp(uvc + RING[q] * (RelitDetailRadius * RC_DIV) * px, px, 1.0 - px);
                        float wq = exp(-RelDepth(GetLinearDepth(uq), zc) * 12.0);
                        sumL += tex2Dlod(sLuma, float4(uq, 0, 0)).r * wq;
                        sumW += wq;
                    }
                    float detail = lerp(1.0, clamp(lumC / max(sumL / sumW, 1.0e-3), 0.25, 2.5), RelitDetail);
                    reflectance = clamp(RelitReflectance * detail, 0.02, 1.0);

                    float3 E = Clean(tex2Dlod(sTALin, float4(uvR, 0, 0)).rgb);
                    tint = SurfaceChroma(display, rawLum, E, reflectance);   // the GI's own colour divided out (no compounding)
                    float3 relit = ClampLuminance(tint * reflectance * E, MaxSampleLuminance);

                    float keep = max(emitterFactor, smoothstep(0.25, 0.7, rawLum) * RelitKeepBright);
                    light = lerp(light, relit, RelitBias * (1.0 - keep) * wR);
                }
            }
        }
    }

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
    float zH = tex2Dlod(sTA, float4(uvH, 0, 0)).a;
    float w = saturate(1.0 - RelDepth(zH, zc) / 0.1);
    if (w <= 1.0e-4)
        return float4(0, 0, 0, 0);
    float conf = exp(-max(fl.z - 0.01, 0.0) * MotionRejection);
    float3 g = Clean(tex2Dlod(sTALin, float4(uvH, 0, 0)).rgb);   // last frame's accumulated GI, unblurred and unshaped
    return float4(g * (w * conf), w);
}
#endif

// ----------------------------------------------------------------------------
// Min / max depth pyramid of the geometry (sky ignored), levels of 2, 4 and 8 cascade texels.
float2 PyrLeaf(float z) { return (z < SkyDepthThreshold) ? float2(z, z) : float2(1.0, 0.0); }

float4 PS_Pyr1(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!PyramidOn())
        discard;
    float2 o = 0.5 / RC_SIZE;
    float2 a = PyrLeaf(GeoDepth(uv + float2(-o.x, -o.y)));
    float2 b = PyrLeaf(GeoDepth(uv + float2( o.x, -o.y)));
    float2 c = PyrLeaf(GeoDepth(uv + float2(-o.x,  o.y)));
    float2 d = PyrLeaf(GeoDepth(uv + float2( o.x,  o.y)));
    return float4(min(min(a.x, b.x), min(c.x, d.x)), max(max(a.y, b.y), max(c.y, d.y)), 0, 1);
}

float4 PS_Pyr2(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!PyramidOn())
        discard;
    float2 o = 1.0 / RC_SIZE;
    float2 a = tex2Dlod(sPyr1, float4(uv + float2(-o.x, -o.y), 0, 0)).rg;
    float2 b = tex2Dlod(sPyr1, float4(uv + float2( o.x, -o.y), 0, 0)).rg;
    float2 c = tex2Dlod(sPyr1, float4(uv + float2(-o.x,  o.y), 0, 0)).rg;
    float2 d = tex2Dlod(sPyr1, float4(uv + float2( o.x,  o.y), 0, 0)).rg;
    return float4(min(min(a.x, b.x), min(c.x, d.x)), max(max(a.y, b.y), max(c.y, d.y)), 0, 1);
}

float4 PS_Pyr3(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!PyramidOn())
        discard;
    float2 o = 2.0 / RC_SIZE;
    float2 a = tex2Dlod(sPyr2, float4(uv + float2(-o.x, -o.y), 0, 0)).rg;
    float2 b = tex2Dlod(sPyr2, float4(uv + float2( o.x, -o.y), 0, 0)).rg;
    float2 c = tex2Dlod(sPyr2, float4(uv + float2(-o.x,  o.y), 0, 0)).rg;
    float2 d = tex2Dlod(sPyr2, float4(uv + float2( o.x,  o.y), 0, 0)).rg;
    return float4(min(min(a.x, b.x), min(c.x, d.x)), max(max(a.y, b.y), max(c.y, d.y)), 0, 1);
}

// ----------------------------------------------------------------------------
// Pass: off-screen canvas, a radiance cache of what left the screen. On screen: this frame's outgoing light of every texel (the
// pickup plus its multibounce, so a ray that finds a remembered surface off screen gets its bounce as well), its distance from the
// camera, how occluded it was (its contact occlusion) and how enclosed (the cascades' enclosure). Off screen: last frame's canvas, moved to where it is now, its trust (not its
// brightness) fading by Canvas Memory per frame (Fading memory) or kept as it is (Permanent memory), and in both modes by camera
// speed (Canvas Speed Fade). A camera cut empties it. With Fading memory an uncertain motion match costs at most a tenth of the trust
// per frame (the full motion penalty, compounded every frame, would empty the cache within a few frames of ordinary camera motion).
// Content that was never seen stays empty (distance 0), and rays pass through it.
// ----------------------------------------------------------------------------

// Length of the view ray through a screen position, per unit of depth (distance = depth x this).
float CanvasRayLen(float2 us)
{
    float2 v = (us * 2.0 - 1.0) * TanHalf();
    return sqrt(1.0 + dot(v, v));
}

// The multibounce a surface hands on, at its own texel (the map's finest level, or the accumulated GI reprojected).
float3 CanvasBounce(float4 radS, float2 us)
{
    if (!Multibounce || MultibounceAmount <= 0.0)
        return float3(0, 0, 0);
#if CRCGI_SECONDARY_DIVISOR > 0
    float4 m = tex2Dlod(sMB, float4(us, 0, 0));
    if (m.a < 1.0e-3)
        return float3(0, 0, 0);
    float3 g = m.rgb / m.a;
    return BounceGain(BounceAlbedo(radS, us, g) * g, g) * saturate(m.a);
#else
    float4 fl = tex2Dlod(sFlow0, float4(us, 0, 0));
    float2 uvH = HistoryUV(us, fl.xy);
    if (any(uvH <= 0.0) || any(uvH >= 1.0))
        return float3(0, 0, 0);
    float4 h = tex2Dlod(sTA, float4(uvH, 0, 0));
    float w = saturate(1.0 - RelDepth(h.a, GeoDepth(us)) / 0.1) * exp(-max(fl.z - 0.01, 0.0) * MotionRejection);
    float3 g = Clean(h.rgb);
    return BounceGain(BounceAlbedo(radS, us, g) * g, g) * w;
#endif
}

// What a surface takes into the canvas besides its light, from last frame's results where the picture moved from: x = its contact
// occlusion (1 - the filtered contact visibility) x Canvas Occlusion Memory, y = its cascade enclosure (1 - the cascades'
// transmittance, last frame's gather). Both only if that was the same surface: last frame's depth there within 5 % of this one
// (RelDepth below 0.05), so a disocclusion never hands an occluder's darkness to what appears behind it. Sky is never dark.
float2 CanvasOcclusionOf(float2 us, float z)
{
    if (OffscreenCanvas == 0 || z >= SkyDepthThreshold)
        return float2(0, 0);
    float2 uvH = HistoryUV(us, tex2Dlod(sFlow0, float4(us, 0, 0)).xy);
    if (any(uvH <= 0.0) || any(uvH >= 1.0))
        return float2(0, 0);
    float zH = tex2Dlod(sHist, float4(uvH, 0, 0)).a;                  // last frame's depth there
    if (!(RelDepth(zH, z) < 0.05))
        return float2(0, 0);
    float same = 1.0 - RelDepth(zH, z) / 0.05;
    float occ = 0.0;
    if (CanvasOcclusion > 0.0 && OcclusionAmount != 0.0)
    {
        float vis = tex2Dlod(sContactT2Lin, float4(uvH, 0, 0)).r;   // last frame's shown contact visibility there
        occ = IsBad(float3(vis, 0, 0)) ? 0.0 : CanvasOcclusion * saturate(1.0 - vis);
    }
    float encl = saturate(1.0 - tex2Dlod(sRaw, float4(uvH, 0, 0)).a);   // last frame's cascade transmittance there
    return float2(occ, IsBad(float3(encl, 0, 0)) ? 0.0 : encl) * same;
}

// Trust lost per frame to camera speed (Canvas Speed Fade): none below 1.5 % of the screen height per frame, then the trust shrinks
// by exp(-rate) every frame with the rate growing with the speed, so the decay is exponential in time and faster the faster the camera.
float CanvasSpeedKeep(float speed)
{
    return exp(-CanvasSpeedFade * 0.05 * max(speed - 1.5, 0.0));
}

// Where a canvas texel was last frame. The motion at the nearest border pixel is turned into an angle per axis (the camera turned by
// it) and applied at the texel's own view angle, so a remembered point far outside the screen moves as far as a turn really moves it
// (a plain shift at the border's speed would leave it trailing behind, more the farther out it is). Where the border's motion match is
// poor (a disocclusion at the border, a fast object passing it), the camera's mean motion from the grid is used instead.
// 'match' returns the border's motion match (1 = certain).
float2 CanvasPrevPos(float2 us, float2 camFlow, out float match)
{
    float2 hp = 0.5 / RC_SIZE;
    float2 ub = clamp(us, hp, 1.0 - hp);
    float4 fl = tex2Dlod(sFlow0, float4(ub, 0, 0));
    match = exp(-max(fl.z - 0.01, 0.0) * MotionRejection);
    float2 f = lerp(camFlow, fl.xy, match);
    float2 th = TanHalf();
    float3 from = normalize(float3((ub * 2.0 - 1.0) * th, 1.0));
    float3 to = normalize(float3(((ub - f * ReShade::PixelSize) * 2.0 - 1.0) * th, 1.0));
    float3 ray = normalize(float3((us * 2.0 - 1.0) * th, 1.0));

    // Shortest rotation carrying the border ray into its previous-frame direction.
    float3 axis = cross(from, to);
    float3 swing = cross(axis, ray);
    float3 prev = ray + swing + cross(axis, swing) / max(1.0 + dot(from, to), 1e-5);
    // The planar cache cannot contain directions behind the previous camera.
    if (prev.z <= 1e-5)
        return float2(-4.0, -4.0);
    return prev.xy / (prev.z * th) * 0.5 + 0.5;
}

// Where a canvas texel was last frame in the world-space mode: the camera's measured motion (CamMotion's fit) at this screen
// position and the distance the canvas remembers for it. The motion's depth part needs the depth of the very point being looked
// up, so prev = us - motion(us, depth at prev) is solved by three fixed-point steps from the depth-free part (texels never seen
// count as far away). False when the fit cannot be used this frame (too little texture on screen, a poor fit, a cut).
bool CanvasWorldPrevPos(float2 us, out float2 prev)
{
    prev = us;
    float4 m0 = CamStateAt(1), m1 = CamStateAt(2), m2 = CamStateAt(3);
    if (m2.w < 0.5)
        return false;
    float asp = BUFFER_ASPECT_RATIO;
    float x = us.x * 2.0 - 1.0, y = us.y * 2.0 - 1.0;
    // In screen units -1..1 (see the model above PS_CamSamples): turn, roll and zoom; then the camera's movement, times 1 / depth.
    float2 dR = float2(-m0.x - m0.y * asp * asp * x * x + m0.w * x * y + m1.x * y / asp + m2.x * x,
                        m0.z - m0.y * asp * asp * x * y + m0.w * y * y - m1.x * x * asp + m2.x * y);
    float2 dT = float2(-m1.y + m1.w * x, -m1.z + m1.w * y);
    prev = us - 0.5 * dR;
    [unroll]
    for (int i = 0; i < 3; i++)
    {
        float zr = tex2Dlod(sCanvasZPrev, float4(ScreenToCanvas(prev), 0, 0)).x;      // remembered distance there
        float iz = (zr > 0.0) ? min(0.01 * CanvasRayLen(prev) / zr, 20.0) : 0.0;       // the samples' inverse depth, 0.01 / depth
        prev = us - 0.5 * (dR + dT * iz);
    }
    return true;
}

void PS_Canvas(float4 pos : SV_Position, float2 uv : TexCoord, out float4 canvas : SV_Target0, out float4 canvasZ : SV_Target1)
{
    if (!CanvasOn() || !SceneHasDepth())
        discard;                                   // the memory is kept as it was (a menu does not empty it)
    float2 us = CanvasToScreen(uv);
    canvas = float4(0, 0, 0, 0);
    canvasZ = float4(0, 0, 0, 0);
    if (all(us >= 0.0) && all(us < 1.0))
    {
        float4 radS = tex2Dlod(sRad, float4(us, 0, 0));
        float z = GeoDepth(us);
        canvas = float4(radS.rgb + CanvasBounce(radS, us), 1.0);
        canvasZ = float4(z * CanvasRayLen(us), CanvasOcclusionOf(us, z), 1.0);
        return;
    }
    if (OffscreenCanvas == 0)
        return;

    // Camera cut: the off-screen memory belongs to the previous shot. Checked before anything is reprojected, so the canvas starts
    // empty and refills from what the new shot shows.
    float4 cam = CamStateAt(4);
    if (cam.x > 0.5)
        return;

    float match;
    float2 usPrev;
    bool world = OffscreenCanvas == 3 && CanvasWorldPrevPos(us, usPrev);
    if (!world)
        usPrev = CanvasPrevPos(us, cam.zw, match);
    float2 ucPrev = ScreenToCanvas(usPrev);
    if (any(ucPrev < 0.0) || any(ucPrev >= 1.0))
        return;
    float4 h = tex2Dlod(sCanvasPrev, float4(ucPrev, 0, 0));
    float4 hz = tex2Dlod(sCanvasZPrev, float4(ucPrev, 0, 0));
    float keep = world ? 1.0 : CanvasSpeedKeep(cam.y);
    if (OffscreenCanvas == 1)
        keep *= CanvasPersistence * lerp(1.0, match, 0.1);   // Fading memory (Permanent memory keeps the trust it was stored with)
    float w = h.a * keep;
    if (hz.x <= 0.0 || IsBad(h.rgb) || w < 0.03)
        return;
    canvas = float4(h.rgb, w);                       // the light stays as it was seen; only the trust fades
    canvasZ = float4(hz.xyz, w);                     // the distance, occlusion and enclosure stay; the trust fades with the canvas's
}

void PS_CopyCanvas(float4 pos : SV_Position, float2 uv : TexCoord, out float4 canvas : SV_Target0, out float4 canvasZ : SV_Target1)
{
    if (!CanvasOn() || !SceneHasDepth())
        discard;
    canvas = tex2Dlod(sCanvas, float4(uv, 0, 0));
    canvasZ = tex2Dlod(sCanvasZ, float4(uv, 0, 0));
}

// ----------------------------------------------------------------------------
// Motion flow: block matching on a luminance pyramid, coarse to fine. Each level searches a small window around the
// (bilinearly upsampled) answer of the coarser one, comparing a 5-tap cross of the current frame's luminance with the
// previous frame's at the displaced position; a small preference for the predicted flow decides flat regions.
// ----------------------------------------------------------------------------

// The effect's motion estimate is read by temporal accumulation, the far-cascade history, multibounce, the relit pickup and the
// off-screen canvas. When none of them is on, the search (and the luminance it reads) is skipped.
// Screen statistics, from a 16 x 9 grid of the geometry, once per frame:
//  x = the log-average brightness of the surfaces in view (the pick-up buffer's alpha = display luminance), the reference of the Dark
//      Area Threshold: 'dark' means dark compared to the rest of the screen;
//  y = the depth range over the whole grid: none on a flat picture (SceneHasDepth);
//  z = the median depth of the surfaces in view, found between 0.0025 and 0.04 (1 = farther), for the automatic depth tolerances.
//  w = the depth polarity: how much farther the top rows are than the bottom rows (negative on a picture whose depth is upside down),
//      plus 2 when a fifth of the grid or more reads depth 0 (a reversed depth buffer). The add-ons read it back for their depth check.
// It runs while the GI or the Occlusion is on (both read y and z).
static const float SCENE_DEPTH_STEP0 = 0.0025;   // the median is placed between steps doubling from here to 0.04

// The median depth from how many of n surfaces lie nearer than 0.0025, 0.005, 0.01, 0.02 (below) and 0.04 (below4), interpolated
// in log depth between the steps it falls between.
float SceneMedianDepth(float4 below, float below4, float n)
{
    float halfN = 0.5 * n;
    if (n < 0.5 || below4 < halfN)
        return 1.0;
    float c[5] = { below.x, below.y, below.z, below.w, below4 };
    if (c[0] >= halfN)
        return SCENE_DEPTH_STEP0;
    float m = 1.0;
    [unroll]
    for (int k = 4; k >= 1; k--)
    {
        if (c[k] >= halfN && c[k - 1] < halfN)
            m = SCENE_DEPTH_STEP0 * exp2(float(k - 1) + (halfN - c[k - 1]) / max(c[k] - c[k - 1], 1.0e-6));
    }
    return m;
}

// One grid point's share of the depth counts: 1 where its depth is nearer than each step.
float4 SceneDepthBelow(float z, out float below4)
{
    below4 = (z < SCENE_DEPTH_STEP0 * 16.0) ? 1.0 : 0.0;
    return float4(z < SCENE_DEPTH_STEP0, z < SCENE_DEPTH_STEP0 * 2.0, z < SCENE_DEPTH_STEP0 * 4.0, z < SCENE_DEPTH_STEP0 * 8.0);
}

// The depth buffer's orientation, for the add-ons' check of RESHADE_DEPTH_INPUT_IS_REVERSED / _IS_UPSIDE_DOWN (nothing in the effect
// reads it): the mean depth of the top third of the 16 x 9 samples minus the bottom third's (the sky and the distance are usually at
// the top, the ground near the camera at the bottom), plus 2 when more than a fifth of the samples sit at depth 0 (a reversed buffer
// read the wrong way round puts its far plane, the sky, there).
float DepthPolarity(float zTop, float zBottom, float nZero)
{
    return clamp((zTop - zBottom) / 48.0, -0.99, 0.99) + ((nZero > 28.8) ? 2.0 : 0.0);
}

float4 PS_LumStats(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;
    float sum = 0.0;
    float cnt = 0.0;
    float zMin = 1.0, zMax = 0.0;
    float4 below = float4(0, 0, 0, 0);
    float below4 = 0.0;
    float zTop = 0.0, zBottom = 0.0, nZero = 0.0;
    [loop]
    for (int j = 0; j < 9; j++)
    {
        [loop]
        for (int i = 0; i < 16; i++)
        {
            float2 su = (float2(float(i), float(j)) + 0.5) / float2(16.0, 9.0);
            float z = tex2Dlod(sGeoN, float4(su, 0, 0)).z;
            float zl = GetLinearDepth(su);
            zTop += (j < 3) ? zl : 0.0;
            zBottom += (j >= 6) ? zl : 0.0;
            nZero += (zl <= 1.0e-5) ? 1.0 : 0.0;
            zMin = min(zMin, z);
            zMax = max(zMax, z);
            if (z < SkyDepthThreshold)
            {
                sum += log(tex2Dlod(sRad, float4(su, 0, 0)).a + 0.002);
                cnt += 1.0;
                float b4;
                below += SceneDepthBelow(z, b4);
                below4 += b4;
            }
        }
    }
    float l = (cnt > 0.5) ? exp(sum / cnt) - 0.002 : 0.1;
    return float4(max(l, 0.002), max(zMax - zMin, 0.0), SceneMedianDepth(below, below4, cnt), DepthPolarity(zTop, zBottom, nZero));
}

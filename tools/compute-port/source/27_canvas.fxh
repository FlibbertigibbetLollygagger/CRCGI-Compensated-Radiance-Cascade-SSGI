//! Canvas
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
    float3 g = PhysicalGI(m.rgb / m.a);
    return BounceGain(BounceAlbedo(radS, us, g) * g, g) * saturate(m.a);
#else
    float4 fl = tex2Dlod(sFlow0, float4(us, 0, 0));
    float2 uvH = HistoryUV(us, fl.xy);
    if (any(uvH <= 0.0) || any(uvH >= 1.0))
        return float3(0, 0, 0);
    float4 h = tex2Dlod(sHist, float4(uvH, 0, 0));
    float w = saturate(1.0 - RelDepth(h.a, GeoDepth(us)) / 0.1) * exp(-max(fl.z - 0.01, 0.0) * MotionRejection);
    float3 g = PhysicalGI(Clean(h.rgb));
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

// Camera cut and camera speed, from a 3 x 3 grid over the middle of the screen. Every grid point compares this frame's coarse image
// (the luminance pyramid, 32 x 32 pixel blocks at the default resolution) with last frame's where the motion says it came from, after
// one gain for the whole frame (a flash, an exposure change or a fade leave the picture's structure alone). A cut: the grid's pattern
// of brightness no longer matches last frame's (correlation below 0.6) and the points differ by 15 % on average, or they differ by
// 35 % on average whatever the pattern (no motion explains either). Measured once per frame by the camera motion pass (CamState texel 4,
// 27 reads of small textures). camFlow and speed are the grid's plain mean motion; CamSpeedExport improves on them where it can.
bool CanvasCameraCut(out float speed, out float2 camFlow)
{
    float3 a[9];
    float3 b[9];
    float sa = 0.0, sb = 0.0, sp = 0.0;
    camFlow = float2(0, 0);
    [unroll]
    for (int i = 0; i < 9; i++)
    {
        float2 g = float2(0.2 + 0.3 * float(i % 3), 0.2 + 0.3 * float(i / 3));
        float2 f = tex2Dlod(sFlow0, float4(g, 0, 0)).xy;               // full-resolution pixels this frame moved by
        camFlow += f;
        sp += length(f);
        a[i] = tex2Dlod(sLuma, float4(g, 0, 3)).rgb;                    // Y Co Cg
        b[i] = tex2Dlod(sLumaPrev, float4(g - f * ReShade::PixelSize, 0, 3)).rgb;
        sa += a[i].x;
        sb += b[i].x;
    }
    camFlow /= 9.0;
    speed = sp / 9.0 * (100.0 / float(BUFFER_HEIGHT));
    float gain = clamp(sa / max(sb, 1.0e-4), 0.25, 4.0);
    float ma = sa / 9.0, mb = sb * gain / 9.0;
    float diff = 0.0, cab = 0.0, caa = 0.0, cbb = 0.0;
    [unroll]
    for (int k = 0; k < 9; k++)
    {
        float3 bk = b[k] * gain;
        diff += (abs(a[k].x - bk.x) + length(a[k].yz - bk.yz)) / (a[k].x + bk.x + 0.02);
        float da = a[k].x - ma, db = bk.x - mb;
        cab += da * db;
        caa += da * da;
        cbb += db * db;
    }
    diff /= 9.0;
    // A flat picture (fog, a dark room) has no pattern to compare: only the difference decides there.
    float corr = (caa * cbb > 1.0e-10 && min(caa, cbb) > 1.0e-4 * ma * ma) ? cab * rsqrt(caa * cbb) : 1.0;
    return (diff > 0.15 && corr < 0.6) || diff > 0.35;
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
    usPrev = CanvasPrevPos(us, cam.zw, match);
    float2 ucPrev = ScreenToCanvas(usPrev);
    if (any(ucPrev < 0.0) || any(ucPrev >= 1.0))
        return;
    float4 h = tex2Dlod(sCanvasPrev, float4(ucPrev, 0, 0));
    float4 hz = tex2Dlod(sCanvasZPrev, float4(ucPrev, 0, 0));
    float keep = CanvasSpeedKeep(cam.y);
    if (OffscreenCanvas == 1)
        keep *= CanvasPersistence * lerp(1.0, match, 0.1);   // Fading memory (Permanent memory keeps the trust it was stored with)
    float w = h.a * keep;
    if (hz.x <= 0.0 || IsBad(h.rgb) || w < 0.03)
        return;
    canvas = float4(h.rgb, w);                       // the light stays as it was seen; only the trust fades
    canvasZ = float4(hz.xyz, w);                     // the distance, occlusion and enclosure stay; the trust fades with the canvas's
}

// ----------------------------------------------------------------------------
// World-space canvas: where the camera is and where it looks, followed from frame to frame by the measured camera motion (turn,
// tilt and roll as a rotation, the movement in the depth buffer's own units). Where nothing can be measured, the picture's mean motion
// counts as a turn. Everything remembered stays where it is in the cube map, so turning away and back costs it nothing; only
// the camera's movement away from the anchor needs a move, once it is large enough to show (a texel at the median distance).
// ----------------------------------------------------------------------------
// This frame's turn w (a rotation vector) and movement T (in units of 0.01 depth) of the camera: P_now = P_before + w x P_before - T,
// fitted to the measured motion of the grid points (CamSamples) with the field of view as it is known, so a handful of points is
// enough (the field of view's own fit, CamMotion, has nine unknowns and needs a picture full of texture):
//   dx = (-wx vx vy + wy (1 + vx^2) - wz vy + (vx Tz - Tx) / z) / (t a)      (vx, vy: the view ray's slope at the point,
//   dy = (-wx (1 + vy^2) + wy vx vy + wz vx + (vy Tz - Ty) / z) / t            t: tan of half the field of view, a: aspect)
// Each point counts across the edge it sits on, and along it only as far as its patch can tell (CamPoint).
// Four rounds: plain least squares, then with weights that fall off beyond 8, 3 and 1.5 pixels (moving objects, bad matches). The
// movement is held back slightly: where the depth does not tell it from a turn, it counts as a turn.
#define CAM_TURN_ROUNDS 4
#define CAM_TURN_SUMS 28     // what one grid point adds to the fit: the matrix (21), the right-hand side (6) and its weight

// One grid point's two equations in round 'it' of the fit, against the last round's answer p: ja across its edge, jb along it (the
// seventh number is the measured motion). x of the result: the point's weight, y: the share of it that jb counts with.
float2 CamTurnRows(float2 g, float p[6], int it, out float ja[7], out float jb[7])
{
    [unroll]
    for (int i0 = 0; i0 < 7; i0++)
    {
        ja[i0] = 0.0;
        jb[i0] = 0.0;
    }
    float2 th = TanHalf();
    float4 s = tex2Dlod(sCamSamples, float4(g, 0, 0));
    float2 dir;
    float across;
    g = CamPoint(g, s, dir, across);
    if (s.z <= 0.0)
        return float2(0, 0);
    float z = GetLinearDepth(g);
    float iz = (z >= SkyDepthThreshold) ? 0.0 : min(0.01 / max(z, 1.0e-4), 20.0);
    float2 v = (g * 2.0 - 1.0) * th;                       // the view ray's slope there
    // How each unknown moves the point, in screen units: turn about x, y, z, movement along x, y, z.
    float3 rx = float3(-v.x * v.y, 1.0 + v.x * v.x, -v.y) / th.x;
    float3 ry = float3(-1.0 - v.y * v.y, v.x * v.y, v.x) / th.y;
    float3 mx = float3(-1.0, 0.0, v.x) * (iz / th.x);
    float3 my = float3(0.0, -1.0, v.y) * (iz / th.y);
    float jx[6] = { rx.x, rx.y, rx.z, mx.x, mx.y, mx.z };
    float jy[6] = { ry.x, ry.y, ry.z, my.x, my.y, my.z };
    // The two directions of the patch: across the edge, and along it with the share the patch knows it by.
    float2 along = float2(-dir.y, dir.x);
    float2 m = s.xy * float2(BUFFER_ASPECT_RATIO, 1.0);
    float ma = dot(m, dir), mb = dot(m, along);
    ja[6] = ma;
    jb[6] = mb;
    float ea = ma, eb = mb;
    [unroll]
    for (int i2 = 0; i2 < 6; i2++)
    {
        float2 j2 = float2(jx[i2] * BUFFER_ASPECT_RATIO, jy[i2]);
        ja[i2] = dot(j2, dir);
        jb[i2] = dot(j2, along);
        ea -= ja[i2] * p[i2];
        eb -= jb[i2] * p[i2];
    }
    float wt = s.z;
    float scale = ((it == 1) ? 16.0 : (it == 2) ? 6.0 : 3.0) * ReShade::PixelSize.y;
    if (it > 0)
        wt /= 1.0 + (ea * ea + eb * eb * across) / (scale * scale);
    return float2(wt, across);
}

// One grid point's part of the sums.
void CamTurnPoint(float2 g, float p[6], int it, out float q[CAM_TURN_SUMS])
{
    float ja[7], jb[7];
    float2 w = CamTurnRows(g, p, it, ja, jb);
    q[27] = w.x;
    [unroll]
    for (int r = 0; r < 6; r++)
    {
        q[21 + r] = w.x * (ja[r] * ja[6] + w.y * jb[r] * jb[6]);
        [unroll]
        for (int c = 0; c <= r; c++)
            q[r * (r + 1) / 2 + c] = w.x * (ja[r] * ja[c] + w.y * jb[r] * jb[c]);
    }
}

// The answer from the sums of all points.
void CamTurnSolve(inout float q[CAM_TURN_SUMS], out float p[6])
{
    [unroll]
    for (int z = 0; z < 6; z++)
        p[z] = 0.0;
    // Cholesky, with the movement's hold.
    [unroll]
    for (int d = 0; d < 6; d++)
        q[d * (d + 1) / 2 + d] = q[d * (d + 1) / 2 + d] * ((d < 3) ? 1.0001 : 1.001) + 1.0e-5;
    [unroll]
    for (int i = 0; i < 6; i++)
    {
        [unroll]
        for (int j = 0; j <= i; j++)
        {
            float sum = q[i * (i + 1) / 2 + j];
            [unroll]
            for (int k1 = 0; k1 < j; k1++)
                sum -= q[i * (i + 1) / 2 + k1] * q[j * (j + 1) / 2 + k1];
            q[i * (i + 1) / 2 + j] = (i == j) ? sqrt(max(sum, 1.0e-12)) : sum / q[j * (j + 1) / 2 + j];
        }
    }
    [unroll]
    for (int i3 = 0; i3 < 6; i3++)
    {
        float sum = q[21 + i3];
        [unroll]
        for (int k2 = 0; k2 < i3; k2++)
            sum -= q[i3 * (i3 + 1) / 2 + k2] * p[k2];
        p[i3] = sum / q[i3 * (i3 + 1) / 2 + i3];
    }
    [unroll]
    for (int i4 = 5; i4 >= 0; i4--)
    {
        float sum = p[i4];
        [unroll]
        for (int k3 = i4 + 1; k3 < 6; k3++)
            sum -= q[k3 * (k3 + 1) / 2 + i4] * p[k3];
        p[i4] = sum / q[i4 * (i4 + 1) / 2 + i4];
    }
}

// The movement between two frames as the pose's texel 0 (where the camera looks) or 1 (where it is), from the fit's answer.
float4 CamPoseMove(int texel, float p[6], float weight)
{
    float4 cam = CamStateAt(4);
    float4 q = CamPosePrevAt(0);
    if (cam.x > 0.5 || !(abs(dot(q, q) - 1.0) < 0.5))                  // a new shot, or nothing yet
        return float4(0, 0, 0, 1);
    float2 th = TanHalf();
    float3 w = float3(p[0], p[1], p[2]);
    float3 T = 0.01 * float3(p[3], p[4], p[5]);
    if (weight < 0.2 || IsBad(w) || IsBad(T))
    {
        // Next to nothing to measure: the picture's mean motion as a turn.
        w = float3(-2.0 * cam.w * ReShade::PixelSize.y * th.y, 2.0 * cam.z * ReShade::PixelSize.x * th.x, 0.0);
        T = float3(0, 0, 0);
    }
    float a = length(w);
    float4 turn = (a > 1.0e-7) ? float4(-w / a * sin(0.5 * a), cos(0.5 * a)) : float4(0, 0, 0, 1);
    float4 now = QuatMul(q, turn);
    now /= max(length(now), 1.0e-6);
    if (texel == 0)
        return now;
    float4 o = CamPosePrevAt(1);
    float3 at = ((o.w > 0.5) ? float3(0, 0, 0) : o.xyz) + QuatRotate(now, T);     // last frame's anchor move is done by now
    float zMedian = tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).z;                     // last frame's
    zMedian = min((zMedian > 0.0) ? zMedian : 0.05, 0.05);
    return float4(at, length(at) > 1.5 / float(CUBE_FACE) * zMedian ? 1.0 : 0.0);
}

// The pose's texel 2: the trust kept this frame, how open the sky is above, how much of that is known.
float4 CamPoseMemory()
{
    float4 q = CamPosePrevAt(0);
    bool cut = CamStateAt(4).x > 0.5 || !(abs(dot(q, q) - 1.0) < 0.5);
    if (cut)
    {
        // Nothing remembered yet: the sky's share of the upper half of the screen stands in for this frame.
        float sky = 0.0;
        [loop]
        for (int j = 0; j < 64; j++)
            sky += (GetLinearDepth(float2((float(j % 16) + 0.5) / 16.0, (float(j / 16) + 0.5) / 8.0)) >= SkyDepthThreshold) ? 1.0 / 64.0 : 0.0;
        return float4(0.0, sky, 0.0, 1.0);
    }
    // How far the light of the picture changed since last frame, wherever it moved to (the coarse luminance of nine places,
    // matched along the motion): what is remembered off screen belongs to the light before the change.
    float sa = 0.0, sb = 0.0;
    [unroll]
    for (int i = 0; i < 9; i++)
    {
        float2 g = float2(0.2 + 0.3 * float(i % 3), 0.2 + 0.3 * float(i / 3));
        float2 f = tex2Dlod(sFlow0, float4(g, 0, 0)).xy;
        sa += LumToLight(tex2Dlod(sLuma, float4(g, 0, 3)).r);
        sb += LumToLight(tex2Dlod(sLumaPrev, float4(g - f * ReShade::PixelSize, 0, 3)).r);
    }
    float change = abs(log((sa + 0.005) / (sb + 0.005)));
    float keep = exp(-6.0 * CanvasLightClear * max(change - 0.03, 0.0));
    // The upward half of what is known: open sky or a ceiling?
    float open = 0.0, seen = 0.0;
    [loop]
    for (int k = 0; k < 96; k++)
    {
        float h = 0.15 + 0.85 * (float(k) + 0.5) / 96.0;
        float phi = 2.3999632 * float(k);
        float s = sqrt(max(1.0 - h * h, 0.0));
        float r = tex2Dlod(sCubeZPrev, float4(CubeUV(QuatRotate(q, float3(s * cos(phi), -h, s * sin(phi)))), 0, 0)).r;
        seen += (r > 0.0) ? 1.0 : 0.0;
        open += (r >= CUBE_SKY * 0.5) ? 1.0 : 0.0;
    }
    return float4(keep, (seen > 0.0) ? open / seen : 1.0, seen / 96.0, 1.0);
}

// The compute build runs the fit as one 16 x 9 thread group instead (each thread one grid point).
float4 PS_CamPose(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn() || OffscreenCanvas != 3)
        discard;
    int texel = int(pos.x);
    if (texel == 2)
        return CamPoseMemory();
    float p[6] = { 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };
    float n = 0.0;
    [loop]
    for (int it = 0; it < CAM_TURN_ROUNDS; it++)
    {
        float sums[CAM_TURN_SUMS];
        [unroll]
        for (int i0 = 0; i0 < CAM_TURN_SUMS; i0++)
            sums[i0] = 0.0;
        [loop]
        for (int k = 0; k < CAM_GRID_W * CAM_GRID_H; k++)
        {
            float one[CAM_TURN_SUMS];
            CamTurnPoint((float2(float(k % CAM_GRID_W), float(k / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H), p, it, one);
            [unroll]
            for (int i1 = 0; i1 < CAM_TURN_SUMS; i1++)
                sums[i1] += one[i1];
        }
        n = sums[27];
        CamTurnSolve(sums, p);
    }
    return CamPoseMove(texel, p, n);
}

void PS_Cube(float4 pos : SV_Position, float2 uv : TexCoord, out float4 cube : SV_Target0, out float4 cubeZ : SV_Target1)
{
    if (!GIOn() || OffscreenCanvas != 3 || !SceneHasDepth())
        discard;
    cube = float4(0, 0, 0, 0);
    cubeZ = float4(0, 0, 0, 0);
    float3 d = CubeDirection(uv);
    float4 q = CamPoseAt(0), at = CamPoseAt(1);
    float2 th = TanHalf();
    bool moved = at.w > 0.5;                                           // the anchor moves to the camera: 'at' is where it was seen from
    float3 cam = moved ? float3(0, 0, 0) : at.xyz;                     // the camera from the (new) anchor
    float keep = CamPoseAt(2).x;

    // What was remembered in this direction.
    float4 oldZ = tex2Dlod(sCubeZPrev, float4(uv, 0, 0));
    float2 oldUV = uv;
    float r = oldZ.r;
    if (moved && keep > 0.0)
    {
        // The point seen from the new anchor along d, at distance r, was along d r + at from the old one: a few fixed-point steps.
        [unroll]
        for (int i = 0; i < 3; i++)
        {
            float3 v = d * ((r > 0.0) ? r : CUBE_SKY) + at.xyz;
            oldUV = CubeUV(v);
            oldZ = tex2Dlod(sCubeZPrev, float4(oldUV, 0, 0));
            if (oldZ.r > 0.0)
                r = (oldZ.r >= CUBE_SKY * 0.5) ? CUBE_SKY : length(normalize(v) * oldZ.r - at.xyz);
        }
        oldZ.r = (oldZ.r > 0.0) ? r : 0.0;
    }

    // What the screen shows there now: the pixel whose surface lies along d from the anchor.
    float guess = (r > 0.0) ? min(r, 1.0) : 1.0;
    bool shown = false;
    float2 us = float2(0, 0);
    float z = 0.0;
    [unroll]
    for (int k = 0; k < 2; k++)
    {
        float3 P = QuatUnrotate(q, d * guess - cam);
        shown = P.z > 1.0e-6;
        us = P.xy / (max(P.z, 1.0e-6) * th) * 0.5 + 0.5;
        shown = shown && all(us >= 0.0) && all(us < 1.0);
        z = shown ? GeoDepth(us) : 0.0;
        if (shown && k == 0 && z < SkyDepthThreshold)
            guess = length(QuatRotate(q, ViewPosT(us, z, th)) + cam);
    }
    if (shown)
    {
        if (z >= SkyDepthThreshold)
        {
            cube = float4(0, 0, 0, 1);
            cubeZ = float4(CUBE_SKY, 0, 0, 0);
            return;
        }
        float4 radS = tex2Dlod(sRad, float4(us, 0, 1));
        cube = float4(radS.rgb + CanvasBounce(radS, us), 1.0);
        float3 n = QuatRotate(q, OctDecode(tex2Dlod(sGeoN, float4(us, 0, 0)).xy));
        cubeZ = float4(length(QuatRotate(q, ViewPosT(us, z, th)) + cam), OctEncode(n), PackOcclusion(CanvasOcclusionOf(us, z)));
        return;
    }
    if (oldZ.r <= 0.0 || keep <= 0.0)
        return;
    float4 old = tex2Dlod(sCubePrev, float4(oldUV, 0, 0));
    old.a *= keep;
    if (IsBad(old.rgb) || old.a < 0.03)
    {
        // The light is forgotten, the shape of the place is not: it still blocks, dark.
        cubeZ = oldZ;
        return;
    }
    cube = old;
    cubeZ = oldZ;
}

void PS_KeepCube(float4 pos : SV_Position, float2 uv : TexCoord, out float4 cube : SV_Target0, out float4 cubeZ : SV_Target1)
{
    if (!GIOn() || OffscreenCanvas != 3 || !SceneHasDepth())
        discard;
    cube = tex2Dlod(sCube, float4(uv, 0, 0));
    cubeZ = tex2Dlod(sCubeZ, float4(uv, 0, 0));
}
float4 PS_KeepPose(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn() || OffscreenCanvas != 3)
        discard;
    return tex2Dlod(sCamPose, float4(uv, 0, 0));
}

void PS_CopyCanvas(float4 pos : SV_Position, float2 uv : TexCoord, out float4 canvas : SV_Target0, out float4 canvasZ : SV_Target1)
{
    if (!CanvasOn() || !SceneHasDepth())
        discard;
    canvas = tex2Dlod(sCanvas, float4(uv, 0, 0));
    canvasZ = tex2Dlod(sCanvasZ, float4(uv, 0, 0));
}


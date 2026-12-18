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

// Camera cut and camera speed, from a 3 x 3 grid over the middle of the screen. Every grid point compares this frame's coarse image
// (the luminance pyramid, 32 x 32 pixel blocks at the default resolution) with last frame's where the motion says it came from, after
// one gain for the whole frame (a flash, an exposure change or a fade leave the picture's structure alone). A cut: the grid's pattern
// of brightness no longer matches last frame's (correlation below 0.6) and the points differ by 15 % on average, or they differ by
// 35 % on average whatever the pattern (no motion explains either). The speed is the grid's mean motion, in percent of the screen
// height per frame. Measured once per frame by the camera motion pass (CamState texel 4, 27 reads of small textures).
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


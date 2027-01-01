// Pass: once-per-frame sky tint
// ----------------------------------------------------------------------------

void SkyStateCalc(out float4 skyOut)
{
    static const float2 GRID[6] = {
        float2(0.2, 0.05), float2(0.5, 0.05), float2(0.8, 0.05),
        float2(0.2, 0.2),  float2(0.5, 0.2),  float2(0.8, 0.2)
    };
    float3 sum = float3(0, 0, 0);
    float count = 0.0;
    [unroll]
    for (int i = 0; i < 6; i++)
    {
        if (GetLinearDepth(GRID[i]) >= SkyDepthThreshold)
        {
            sum += BackBufferWork(GRID[i]);
            count += 1.0;
        }
    }

    float3 custom = max(SkyCustomColor, 0.001);
    float3 customChroma = custom / max(dot(custom, LUMA), 0.01);

    float3 sampledChroma = customChroma;   // no sky on screen: fall back to the custom tint, not grey
    if (count > 0.0)
    {
        float3 avg = sum / count;
        if (ConvertTonemapper && PickupAfterConversion)
            avg = ConvertTone(avg);   // the sky tint of the converted image
        avg = max(avg, 0.001);
        sampledChroma = avg / max(dot(avg, LUMA), 0.01);
    }

    float3 chroma;
    if (SkyColorSource == 0)      chroma = sampledChroma;
    else if (SkyColorSource == 1) chroma = customChroma;
    else                          chroma = lerp(sampledChroma, customChroma, SkyBlend);

    chroma = max(lerp(float3(1, 1, 1), chroma, SkySaturation), 0.0);

    skyOut = float4(chroma, 1.0);
}

// The two 1x1 states, in two passes: the sky tint reads this frame's tonemapper state (through ConvertTone when Convert
// Tonemapper and Pickup After Conversion are on), so it must not be written in the same pass. The compute build has no pass of its
// own for it: the screen statistics work it out (CS_LumStats, see TMState). (One combined pass sampled
// CRCGIV50_TM while rendering to it: error X3020, and on D3D11 the read was unbound.)
// z = unused (0), w = display / scene ratio of mid grey on the Input Tonemapper (normalises the HDR Light Pickup).
float4 PS_TM(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ConvertTonemapper && !GIOn())
        discard;                                   // read by the conversion and the GI's light pickup only
    return TMStateFull();
}

float4 PS_Sky(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!SkyOn())
        discard;
    float4 sky;
    SkyStateCalc(sky);
    return sky;
}

// ----------------------------------------------------------------------------
// Pass: sky map. Each map texel averages the sky pixels in its patch of the screen (3 x 3 taps). Patches with
// no sky keep last frame's colour with fading confidence; the mips (premultiplied by confidence) fill what is left.
// ----------------------------------------------------------------------------

float4 PS_SkyMap(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    uv = pos.xy / float2(SKYMAP_W, SKYMAP_H);
    if (!SkyMapNeeded())
        discard;                                   // read only while Sky Map is on
    float2 cell = 1.0 / float2(SKYMAP_W, SKYMAP_H);
    float3 sum = float3(0, 0, 0);
    float cnt = 0.0;
    [unroll]
    for (int j = 0; j < 3; j++)
    {
        [unroll]
        for (int i = 0; i < 3; i++)
        {
            float2 u = uv + (float2(i, j) - 1.0) * cell / 3.0;
            if (GetLinearDepth(u) >= SkyDepthThreshold)
            {
                sum += BackBufferWork(u);
                cnt += 1.0;
            }
        }
    }

    float4 prev = tex2Dlod(sSkyMapPrev, float4(uv, 0, 0));
    float3 prevCol = prev.rgb / max(prev.a, 1.0e-4);
    bool prevOk = prev.a > 0.01 && !IsBad(prevCol);
    if (cnt > 0.0)
    {
        float3 c = sum / cnt;
        if (ConvertTonemapper && PickupAfterConversion)
            c = ConvertTone(c);                   // the sky of the converted image, as the tint
        c = max(c, 0.0);
        if (prevOk)
            c = lerp(prevCol, c, 0.35);           // a little smoothing against flicker
        float cov = cnt / 9.0;
        float conf = saturate(cov + (prevOk ? prev.a * 0.98 : 0.0) * (1.0 - cov));
        return float4(Clean(c) * conf, conf);
    }
    if (!prevOk)
        return float4(0, 0, 0, 0);
    float confOld = prev.a * 0.98;
    return float4(prevCol * confOld, confOld);
}

float4 PS_CopySkyMap(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    uv = pos.xy / float2(SKYMAP_W, SKYMAP_H);
    if (!SkyMapNeeded())
        discard;
    return tex2Dlod(sSkyMap, float4(uv, 0, 0));
}

// Sky light colour for a view-space direction D: the sky map where D points (a point infinitely far along D;
// directions that do not point into the view frustum use the screen border they lean towards), shaped by Sky Color
// Source, Sky Saturation and Sky Map Brightness Variation. 'fallback' (the plain tint) is used where no sky is known.
float3 SkyDirectionalTint(float3 D, float3 fallback)
{
    float2 q = D.xy / TanHalf();
    float2 u;
    if (D.z > 0.05)
        u = q / D.z * 0.5 + 0.5;
    else
        u = q / max(max(abs(q.x), abs(q.y)), 1.0e-4) * 0.5 + 0.5;
    u = clamp(u, 0.0, 1.0);

    float4 v = float4(0, 0, 0, 0);
    [loop]
    for (int m = 0; m < 7; m++)
    {
        v = tex2Dlod(sSkyMap, float4(u, 0, m));
        if (v.a > 0.02)
            break;
    }
    if (v.a <= 0.02)
        return fallback;

    float3 c = max(v.rgb / v.a, 0.001);
    float l = dot(c, LUMA);
    float4 avg = tex2Dlod(sSkyMap, float4(0.5, 0.5, 0, 6));
    float avgL = (avg.a > 1.0e-4) ? dot(avg.rgb / avg.a, LUMA) : l;

    float3 chroma = c / max(l, 0.01);
    float3 custom = max(SkyCustomColor, 0.001);
    float3 customChroma = custom / max(dot(custom, LUMA), 0.01);
    if (SkyColorSource == 1)      chroma = customChroma;
    else if (SkyColorSource == 2) chroma = lerp(chroma, customChroma, SkyBlend);
    chroma = max(lerp(float3(1, 1, 1), chroma, SkySaturation), 0.0);

    float b = clamp(pow(max(l, 1.0e-4) / max(avgL, 1.0e-4), SkyMapBrightness), 0.0, 4.0);
    return chroma * b;
}

// ----------------------------------------------------------------------------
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

bool FlowNeeded()
{
    return TemporalOn || Multibounce || RelitBias > 0.0 || OffscreenCanvas != 0 || AutoFOV != 0 || DbgView() == 10 || DbgView() == 12;
}

// The pyramid's base: the box average of the whole full-res footprint of the cascade texel, in YCoCg (r = luminance, g = Co, b = Cg;
// chroma tells two surfaces of the same brightness apart). With an even divisor every tap sits between four pixels, so the linear
// filter averages them and a quarter of the taps cover the block. Also the local surface brightness of Surface Albedo Response.
float4 PS_Luma(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    uv = pos.xy / float2(RC_HALF_W, RC_HALF_H);
    if (!GeometryOn())
        discard;   // motion is read by the GI and the Occlusion only
    if (!FlowNeeded() && AlbedoResponse <= 0.0)
        return float4(0, 0, 0, 1);              // nothing reads it
    float2 px = ReShade::PixelSize;
    float3 sum = float3(0, 0, 0);
#if (CRCGI_RESOLUTION_DIVISOR % 2) == 0
    {
        [unroll]
        for (int j = 0; j < CRCGI_RESOLUTION_DIVISOR / 2; j++)
        {
            [unroll]
            for (int i = 0; i < CRCGI_RESOLUTION_DIVISOR / 2; i++)
                sum += BackBufferWork(uv + (float2(float(2 * i), float(2 * j)) + 0.5 - 0.5 * (RC_DIV - 1.0)) * px);
        }
        sum *= 4.0;
    }
#else
    {
        [unroll]
        for (int j = 0; j < CRCGI_RESOLUTION_DIVISOR; j++)
        {
            [unroll]
            for (int i = 0; i < CRCGI_RESOLUTION_DIVISOR; i++)
                sum += BackBufferWork(uv + (float2(float(i), float(j)) - 0.5 * (RC_DIV - 1.0)) * px);
        }
    }
#endif
    float3 c = sum / (RC_DIV * RC_DIV);
    return float4(dot(c, LUMA), 0.5 * (c.r - c.b), 0.25 * (2.0 * c.g - c.r - c.b), 1.0);
}

// Candidates are scored by luminance agreement plus a small geometry term (a candidate whose previous-frame depth belongs to a
// different surface costs more), so ties between similar-looking places are broken by the surface they sit on. A near-tie between
// two candidates that are far apart marks the match as ambiguous (w), which lowers its confidence (z) a little.
// The five taps of neighbouring candidates overlap: the previous frame is read once per grid point of the search window
// (2 R + 3 squared instead of 5 per candidate) and every candidate takes its taps from that grid.
#define CRCGI_DEFINE_FLOW(NAME, LOD, RADIUS, PRED, PREDAMB) \
float4 NAME(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target \
{ \
    if (!GeometryOn()) \
        discard; \
    if (!FlowNeeded()) return float4(0.0, 0.0, 0.0, 0.0); \
    float texPx = exp2(float(LOD + 1)); \
    float2 texUV = texPx * ReShade::PixelSize; \
    float2 pred = PRED; \
    float zCur = GetLinearDepth(uv); \
    float4 lcv = tex2Dlod(sLuma, float4(uv, 0, LOD)); \
    rc_float lc0 = rc_float(lcv.r); \
    rc_float2 cc0 = rc_float2(lcv.gb); \
    rc_float lc1 = rc_float(tex2Dlod(sLuma, float4(uv + float2(texUV.x, 0), 0, LOD)).r); \
    rc_float lc2 = rc_float(tex2Dlod(sLuma, float4(uv - float2(texUV.x, 0), 0, LOD)).r); \
    rc_float lc3 = rc_float(tex2Dlod(sLuma, float4(uv + float2(0, texUV.y), 0, LOD)).r); \
    rc_float lc4 = rc_float(tex2Dlod(sLuma, float4(uv - float2(0, texUV.y), 0, LOD)).r); \
    rc_float lp[(2 * (RADIUS) + 3) * (2 * (RADIUS) + 3)]; \
    float zp[(2 * (RADIUS) + 1) * (2 * (RADIUS) + 1)]; \
    rc_float2 cp[(2 * (RADIUS) + 1) * (2 * (RADIUS) + 1)]; \
    [unroll] \
    for (int gy = 0; gy < 2 * (RADIUS) + 3; gy++) \
    { \
        [unroll] \
        for (int gx = 0; gx < 2 * (RADIUS) + 3; gx++) \
        { \
            float2 uvG = uv - (pred + float2(float(gx - (RADIUS) - 1), float(gy - (RADIUS) - 1)) * texPx) * ReShade::PixelSize; \
            float4 spv = tex2Dlod(sLumaPrev, float4(uvG, 0, LOD)); \
            lp[gy * (2 * (RADIUS) + 3) + gx] = rc_float(spv.r); \
            if (gx >= 1 && gx <= 2 * (RADIUS) + 1 && gy >= 1 && gy <= 2 * (RADIUS) + 1) \
            { \
                zp[max((gy - 1) * (2 * (RADIUS) + 1) + (gx - 1), 0)] = tex2Dlod(sGeoPrev, float4(uvG, 0, 0)).z; \
                cp[max((gy - 1) * (2 * (RADIUS) + 1) + (gx - 1), 0)] = rc_float2(spv.gb); \
            } \
        } \
    } \
    float best = 1.0e9; \
    float second = 1.0e9; \
    float bestPatch = 0.0; \
    float2 bestM = pred; \
    int2 bestO = int2(0, 0); \
    [unroll] \
    for (int oy = -(RADIUS); oy <= (RADIUS); oy++) \
    { \
        [unroll] \
        for (int ox = -(RADIUS); ox <= (RADIUS); ox++) \
        { \
            int c = (oy + (RADIUS) + 1) * (2 * (RADIUS) + 3) + (ox + (RADIUS) + 1); \
            int ci = (oy + (RADIUS)) * (2 * (RADIUS) + 1) + (ox + (RADIUS)); \
            rc_float patchY = (abs(lc0 - lp[c]) + abs(lc1 - lp[c - 1]) + abs(lc2 - lp[c + 1]) \
                         + abs(lc3 - lp[c - (2 * (RADIUS) + 3)]) + abs(lc4 - lp[c + (2 * (RADIUS) + 3)])) * rc_float(0.2); \
            rc_float2 dcc = abs(cc0 - cp[ci]); \
            rc_float patchC = rc_float(0.25) * (dcc.x + dcc.y); \
            float zPrev = zp[ci]; \
            float cost = float(patchY + patchC) + 0.03 * saturate(RelDepth(zPrev, zCur) * 4.0) + 0.004 * length(float2(float(ox), float(oy))); \
            bool apart = max(abs(ox - bestO.x), abs(oy - bestO.y)) > 1; \
            if (cost < best) \
            { \
                if (best < second && apart) \
                    second = best; \
                best = cost; \
                bestPatch = float(patchY) + 0.5 * float(patchC); \
                bestM = pred + float2(float(ox), float(oy)) * texPx; \
                bestO = int2(ox, oy); \
            } \
            else if (cost < second && apart) \
                second = cost; \
        } \
    } \
    float amb = (second < 1.0e8 && (bestO.x != 0 || bestO.y != 0)) ? saturate(1.0 - (second - best) / 0.02) : 0.0; \
    amb = max(amb, 0.5 * PREDAMB); \
    return float4(bestM, bestPatch + 0.006 * amb, amb); \
}

CRCGI_DEFINE_FLOW(PS_Flow3, 3, 4, float2(0.0, 0.0), 0.0)
CRCGI_DEFINE_FLOW(PS_Flow2, 2, 2, tex2Dlod(sFlow3, float4(uv, 0, 0)).xy, tex2Dlod(sFlow3, float4(uv, 0, 0)).w)
CRCGI_DEFINE_FLOW(PS_Flow1, 1, 2, tex2Dlod(sFlow2, float4(uv, 0, 0)).xy, tex2Dlod(sFlow2, float4(uv, 0, 0)).w)
CRCGI_DEFINE_FLOW(PS_Flow0, 0, 1, tex2Dlod(sFlow1, float4(uv, 0, 0)).xy, tex2Dlod(sFlow1, float4(uv, 0, 0)).w)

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
    uv = pos.xy / float2(16, 9);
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

// The sums of the camera motion's fit, 15 x 1: four of the 45 + 9 matrix and right-hand side sums per texel, then the 4 noise sums.
// 0 = the plain fit, 1 = the outlier-resistant one around it.
texture2D CRCGIV50_CamSums0 { Width = 15; Height = 1; Format = RGBA32F; };
texture2D CRCGIV50_CamSums1 { Width = 15; Height = 1; Format = RGBA32F; };
sampler2D sCamSums0 { Texture = CRCGIV50_CamSums0; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCamSums1 { Texture = CRCGIV50_CamSums1; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Texel i of the sums. Sum n of the matrix is element (a, b) of its lower triangle; the right-hand side is column 9, the measured motion.
float4 CamSumTexel(int i, float th[9], bool robust)
{
    int4 n = int4(0, 1, 2, 3) + 4 * i;
    float4 row = floor((sqrt(8.0 * float4(n) + 1.0) - 1.0) * 0.5 + 1.0e-4);
    int4 a = int4(row);
    int4 b = n - a * (a + 1) / 2;
    b = (n >= 45) ? int4(9, 9, 9, 9) : b;
    a = (n >= 45) ? min(n - 45, 8) : a;
    float4 sum = float4(0, 0, 0, 0);
    [loop]
    for (int k = 0; k < CAM_GRID_W * CAM_GRID_H; k++)
    {
        float2 g = (float2(float(k % CAM_GRID_W), float(k / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
        float4 s = tex2Dlod(sCamSamples, float4(g, 0, 0));
        float2 edge;
        float across;
        g = CamPoint(g, s, edge, across);
        float w = max(s.z, 0.0) * across;                   // this fit takes whole motions only: corners, not edges
        float asp = BUFFER_ASPECT_RATIO;
        float x = g.x * 2.0 - 1.0, y = g.y * 2.0 - 1.0, iz = CamInvDepth(g);
        float rx[10] = { -1.0, -asp * asp * x * x, 0.0, x * y, y / asp, -iz, 0.0, x * iz, x, s.x };
        float ry[10] = { 0.0, -asp * asp * x * y, 1.0, y * y, -x * asp, 0.0, -iz, y * iz, y, s.y };
        float r2 = 0.0;
        if (robust)
        {
            float ex = s.x, ey = s.y;
            [unroll]
            for (int r0 = 0; r0 < 9; r0++)
            {
                ex -= rx[r0] * th[r0];
                ey -= ry[r0] * th[r0];
            }
            r2 = ex * ex + ey * ey;
            float scale = 3.0 * ReShade::PixelSize.y;
            w /= 1.0 + r2 / (scale * scale);
        }
        if (i == 14)
            sum += float4(w * r2, (s.z > 0.0) ? 2.0 : 0.0, 2.0 * w, 2.0 * w * w);
        else
            sum += w * (float4(rx[a.x], rx[a.y], rx[a.z], rx[a.w]) * float4(rx[b.x], rx[b.y], rx[b.z], rx[b.w])
                      + float4(ry[a.x], ry[a.y], ry[a.z], ry[a.w]) * float4(ry[b.x], ry[b.y], ry[b.z], ry[b.w]));
    }
    return sum;
}

// The sums as CamSolve takes them.
void CamLoadSums(sampler2D src, out float v[CAM_SUMS])
{
    [unroll]
    for (int i = 0; i < 13; i++)
    {
        float4 s = tex2Dfetch(src, int2(i, 0));
        v[4 * i] = s.x;
        v[4 * i + 1] = s.y;
        v[4 * i + 2] = s.z;
        v[4 * i + 3] = s.w;
    }
    float4 last = tex2Dfetch(src, int2(13, 0));
    float4 noise = tex2Dfetch(src, int2(14, 0));
    v[52] = last.x;
    v[53] = last.y;
    v[54] = noise.x;
    v[55] = noise.y;
    v[56] = noise.z;
    v[57] = noise.w;
}

float4 PS_CamSums0(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn() || !CamNeeded())
        discard;
    float th[9] = { 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };
    return CamSumTexel(int(pos.x), th, false);
}

float4 PS_CamSums1(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn() || !CamNeeded())
        discard;
    float v[CAM_SUMS];
    float th[9];
    CamLoadSums(sCamSums0, v);
    CamSolve(v, th);
    return CamSumTexel(int(pos.x), th, true);
}

// The fit, solved from the sums of the two passes above. Each of the first four texels solves the same system; the fifth holds the
// camera cut and speed, the sixth the frame's sub-pixel shift of the colour. The solve runs only while something reads it
// (CamNeeded); the cut, the speed and the shift always.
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
    CamLoadSums(sCamSums1, v);
    CamSolve(v, th);
    return CamExport(texel, CamUpdate(th, v, t, P, st, tS, fresh), th, v);
}

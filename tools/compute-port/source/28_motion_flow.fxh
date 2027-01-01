//! Motion flow
// ----------------------------------------------------------------------------
// Motion flow: block matching on a luminance pyramid, coarse to fine. Each level searches a small window around the
// (bilinearly upsampled) answer of the coarser one, comparing a 5-tap cross of the current frame's luminance with the
// previous frame's at the displaced position; a small preference for the predicted flow decides flat regions.
// ----------------------------------------------------------------------------

// The effect's motion estimate is read by temporal accumulation, the far-cascade history, multibounce, the relit pickup and the
// off-screen canvas. When none of them is on, the search (and the luminance it reads) is skipped.
bool FlowNeeded()
{
    return TemporalOn || Multibounce || RelitBias > 0.0 || OffscreenCanvas != 0 || AutoFOV != 0 || DbgView() == 10 || DbgView() == 12;
}

// The pyramid's base: the box average of the whole full-res footprint of the cascade texel, in YCoCg (r = luminance, g = Co, b = Cg;
// chroma tells two surfaces of the same brightness apart). With an even divisor every tap sits between four pixels, so the linear
// filter averages them and a quarter of the taps cover the block. Also the local surface brightness of Surface Albedo Response.
float4 PS_Luma(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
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


//! Sky
// ----------------------------------------------------------------------------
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
// CRCGIV40_TM while rendering to it: error X3020, and on D3D11 the read was unbound.)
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


//! Cascade debug
// ----------------------------------------------------------------------------
// Gather: integrate cascade 0 for the texel's neighbourhood -> GI
// ----------------------------------------------------------------------------

float4 FetchCAny(int level, int2 texel)
{
    float4 uv4 = float4((float2(texel) + 0.5) / CASC_SIZE, 0, 0);
    if (level <= 0) return tex2Dlod(sC0, uv4);
    if (level == 1) return tex2Dlod(sC1, uv4);
    if (level == 2) return tex2Dlod(sC2, uv4);
    if (level == 3) return tex2Dlod(sC3, uv4);
    if (level == 4) return tex2Dlod(sC4, uv4);
#if CRCGI_CASCADES >= 7
    if (level == 6) return tex2Dlod(sC6, uv4);
#endif
#if CRCGI_CASCADES >= 8
    if (level == 7) return tex2Dlod(sC7, uv4);
#endif
    return tex2Dlod(sC5, uv4);
}

// Debug: what ONE cascade sees on its own interval (the cascades skip merging while this is on).
float4 DebugCascade(int level, float2 tc)
{
    int N = CascadeTile(level);
    float2 gp = (tc - 0.5 * float(N)) / float(N);
    int2 i0 = int2(floor(gp));
    float2 f = gp - float2(i0);
    int2 maxProbe = int2(RC_TEX_W / N - 1, RC_TEX_H / N - 1);
    int stride = max(N / 8, 1);

    float3 rad = float3(0, 0, 0);
    float vis = 0.0;
    float cnt = 0.0;
    [loop]
    for (int j = 0; j < 4; j++)
    {
        int2 o = int2(j % 2, j / 2);
        float2 bw = lerp(1.0 - f, f, float2(o));
        float wb = bw.x * bw.y;
        int2 idx = clamp(i0 + o, int2(0, 0), maxProbe);
        [loop]
        for (int y = 0; y < N; y += stride)
        {
            [loop]
            for (int x = 0; x < N; x += stride)
            {
                float4 v = FetchCAny(level, idx * N + int2(x, y));
                rad += v.rgb * wb;
                vis += v.a * wb;
                cnt += wb;
            }
        }
    }
    cnt = max(cnt, 1e-6);
    rad /= cnt;
    vis /= cnt;
    return float4(rad, vis);                 // Hit Coverage is shown from the alpha
}


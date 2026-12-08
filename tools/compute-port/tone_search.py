"""Evaluate three levels of the tone curve bisection in parallel."""

TM_KERNEL = r'''
#if CRCGI_PARALLEL_TM
groupshared float2 ToneBracket;
groupshared uint ToneBelow[7];

[numthreads(8, 1, 1)]
void CS_TM(uint lane : SV_GroupIndex)
{
    if (!ConvertTonemapper || !MatchMidGrey)
    {
        if (lane == 0)
            CRCGI_Out0[uint2(0, 0)] = PS_TM(0, float2(0.5, 0.5));
        return;
    }

    float xm = 0.18 * exp2(InputExposure);
    float target = TonemapSel(GameTonemap, xm.xxx).x;
    float2 bracket = float2(log(1.0e-5), log(500.0));
    [loop]
    for (int batch = 0; batch < 8; ++batch)
    {
        if (lane < 7)
        {
            float2 candidate = bracket;
            // The seven lanes cover the root, its two children and its four grandchildren.
            uint path = lane + 1;
            int depth = firstbithigh(path);
            for (int bit = depth - 1; bit >= 0; --bit)
            {
                float mid = 0.5 * (candidate.x + candidate.y);
                if (((path >> bit) & 1u) != 0)
                    candidate.x = mid;
                else
                    candidate.y = mid;
            }
            float v = exp(0.5 * (candidate.x + candidate.y));
            ToneBelow[lane] = TonemapOutCurve(v.xxx).x < target ? 1u : 0u;
        }
        GroupMemoryBarrierWithGroupSync();
        if (lane == 0)
        {
            uint node = 0;
            [unroll]
            for (int d = 0; d < 3; ++d)
            {
                float mid = 0.5 * (bracket.x + bracket.y);
                uint below = ToneBelow[node];
                if (below != 0)
                    bracket.x = mid;
                else
                    bracket.y = mid;
                node = 2u * node + 1u + below;
            }
            ToneBracket = bracket;
        }
        GroupMemoryBarrierWithGroupSync();
        bracket = ToneBracket;
        GroupMemoryBarrierWithGroupSync();
    }
    if (lane == 0)
    {
        [unroll]
        for (int d = 0; d < 2; ++d)
        {
            float mid = 0.5 * (bracket.x + bracket.y);
            float v = exp(mid);
            if (TonemapOutCurve(v.xxx).x < target)
                bracket.x = mid;
            else
                bracket.y = mid;
        }
        float xo = exp(0.5 * (bracket.x + bracket.y));
        float s = exp2(OutputExposure);
        CRCGI_Out0[uint2(0, 0)] = float4((xo / xm) * s, xo * s, 0.0, TonemapSel(GameTonemap, 0.18.xxx).x / 0.18);
    }
}
#else
'''

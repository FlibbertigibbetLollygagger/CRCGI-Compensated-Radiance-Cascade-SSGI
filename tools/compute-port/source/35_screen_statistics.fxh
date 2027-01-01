//! Screen statistics
// Screen statistics, from a 16 x 9 grid of the geometry, once per frame:
//  x = the log-average brightness of the surfaces in view (the pick-up buffer's alpha = display luminance), the reference of the Dark
//      Area Threshold: 'dark' means dark compared to the rest of the screen;
//  y = 0 on a flat picture (no depth range over the whole grid, SceneHasDepth), else 1;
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
                float lumLog = log(tex2Dlod(sRad, float4(su, 0, 0)).a + 0.002);
                sum += lumLog;
                cnt += 1.0;
                float b4;
                below += SceneDepthBelow(z, b4);
                below4 += b4;
            }
        }
    }
    float l = (cnt > 0.5) ? exp(sum / cnt) - 0.002 : 0.1;
    return float4(max(l, 0.002), (zMax - zMin > 1.0e-4) ? 1.0 : 0.0, SceneMedianDepth(below, below4, cnt), DepthPolarity(zTop, zBottom, nZero));
}


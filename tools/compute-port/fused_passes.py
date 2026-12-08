"""Fused and group-shared kernels: tiled full-resolution geometry, the fused depth pyramid and the fused probe average."""

from fxsource import edit_function, replace_once


GEO_SHARED = """
#if CRCGI_TILE_GEOFULL
groupshared float GeoTile[144];
static int GeoTileCenter = 0;

float GeoTileDepth(int2 offset)
{
    return GeoTile[GeoTileCenter + offset.y * 12 + offset.x];
}
#endif

"""

GEO_LOAD = """#if CRCGI_TILE_GEOFULL
    // The 8x8 output tile needs two extra depth samples on each side for silhouettes.
    for (uint i = gi; i < 144; i += 64)
    {
        int2 pixel = int2(gid.xy * 8) + int2(i % 12, i / 12) - 2;
        GeoTile[i] = GetLinearDepth((float2(pixel) + 0.5) * CRCGI_PIXEL_SIZE);
    }
    GeoTileCenter = (int(gtid.y) + 2) * 12 + int(gtid.x) + 2;
    GroupMemoryBarrierWithGroupSync();
#endif""".splitlines()

PYRAMID_CONDITION = '(CRCGI_FUSE_PYRAMID && ((RC_HALF_W / 8) * 8 == RC_HALF_W) && ((RC_HALF_H / 8) * 8 == RC_HALF_H))'

PYRAMID_KERNEL = """
groupshared float2 DepthPyramidTile[64];

float2 ReduceDepthRange(float2 a, float2 b)
{
    return float2(min(a.x, b.x), max(a.y, b.y));
}

[numthreads(8, 8, 1)]
void CS_DepthPyramid(uint3 id : SV_DispatchThreadID, uint3 gtid : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    float2 uv = (float2(id.xy) + 0.5) / float2(w, h);
    float4 level1 = PS_Pyr1(float4(float2(id.xy) + 0.5, 0.0, 1.0), uv);
    if (id.x < w && id.y < h)
        CRCGI_Out0[id.xy] = level1;
    DepthPyramidTile[gi] = level1.rg;
    GroupMemoryBarrierWithGroupSync();

    if ((gtid.x & 1u) == 0u && (gtid.y & 1u) == 0u)
    {
        float2 level2 = ReduceDepthRange(ReduceDepthRange(DepthPyramidTile[gi], DepthPyramidTile[gi + 1]),
                                         ReduceDepthRange(DepthPyramidTile[gi + 8], DepthPyramidTile[gi + 9]));
        DepthPyramidTile[gi] = level2;
        if (id.x < w && id.y < h)
            CRCGI_Out1[id.xy / 2] = float4(level2, 0, 1);
    }
    GroupMemoryBarrierWithGroupSync();

    if (id.x < w && id.y < h && (gtid.x & 3u) == 0u && (gtid.y & 3u) == 0u)
    {
        float2 level3 = ReduceDepthRange(ReduceDepthRange(DepthPyramidTile[gi], DepthPyramidTile[gi + 2]),
                                         ReduceDepthRange(DepthPyramidTile[gi + 16], DepthPyramidTile[gi + 18]));
        CRCGI_Out2[id.xy / 4] = float4(level3, 0, 1);
    }
}
"""

PROBE_SHARED = """
#if CRCGI_FUSE_PROBE0
groupshared float4 Probe0Color[64];
#endif

"""

CASCADE_ZERO_KERNEL = """[numthreads(8, 8, 1)]
void CS_Cascade0(uint3 id : SV_DispatchThreadID, uint3 gtid : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    bool inside = all(id.xy < uint2(RC_ATLAS_W0, RC_ATLAS_H0));
    float4 c = 0;
    if (inside)
    {
        c = PS_Cascade0(pos, pos.xy / CASC_SIZE);
        CRCGI_Out0[id.xy] = c;
    }
#if CRCGI_FUSE_PROBE0
    // Match the precision of the atlas that the standalone average reads.
    Probe0Color[gi] = f16tof32(f32tof16(c));
    GroupMemoryBarrierWithGroupSync();
    if (inside && all(gtid.xy % CRCGI_BASE_TILE == 0))
    {
        uint2 probe = id.xy / CRCGI_BASE_TILE;
        float4 avgA, avgB;
        PS_ProbeAvg0(pos, (float2(probe) + 0.5) / P0_SIZE, avgA, avgB);
        CRCGI_Out1[probe] = avgA;
        CRCGI_Out2[probe] = avgB;
    }
#endif
}
"""


def tile_geometry(text):
    def change(body):
        body = replace_once(body, '    float z = GetLinearDepth(uv);', '''#if CRCGI_TILE_GEOFULL
    float z = GeoTileDepth(int2(0, 0));
#else
    float z = GetLinearDepth(uv);
#endif''')
        body = replace_once(body, '    ReconNormalTaps(uv, z, 1, 1.0, dz);', '''#if CRCGI_TILE_GEOFULL
    [unroll]
    for (int j = -2; j <= 2; ++j)
    {
        [unroll]
        for (int k = -2; k <= 2; ++k)
            dz[(j + 2) * 5 + (k + 2)] = (abs(j) <= 1 && abs(k) <= 1 && (j != 0 || k != 0)) ?
                GeoTileDepth(int2(k, j)) - z : 0.0;
    }
#else
    ReconNormalTaps(uv, z, 1, 1.0, dz);
#endif
    // Reuse depth taps for the one-pixel thin test.''')
        body = replace_once(body, '            float da = GetLinearDepth(uv + o) - z;\n            float db = GetLinearDepth(uv - o) - z;', '''#if CRCGI_TILE_GEOFULL
            int2 offset = q == 0 ? int2(2, 0) : int2(0, 2);
            float da = GeoTileDepth(offset) - z;
            float db = GeoTileDepth(-offset) - z;
#else
            float da = GetLinearDepth(uv + o) - z;
            float db = GetLinearDepth(uv - o) - z;
#endif''')
        body = replace_once(body, '        n = ReconNormalFromTaps(uv, z, tan(SilhouetteAngle * (RC_PI / 180.0)), 1, 1.0, dz, edge);', '''#if CRCGI_TILE_GEOFULL
        float center = rcp(z);
        float slopeX = 0.5 * (rcp(max(z + dz[13], 1e-4)) - rcp(max(z + dz[11], 1e-4)));
        float slopeY = 0.5 * (rcp(max(z + dz[17], 1e-4)) - rcp(max(z + dz[7], 1e-4)));
        float residual = 0.0;
        [unroll]
        for (int y = -1; y <= 1; ++y)
        {
            [unroll]
            for (int x = -1; x <= 1; ++x)
            {
                float inverse = rcp(max(z + dz[(y + 2) * 5 + x + 2], 1e-4));
                residual = max(residual, abs(inverse - (center + slopeX * x + slopeY * y)));
            }
        }
        [branch]
        if (residual <= 0.00015 * center)
            n = NormalFromPlane(uv, ViewPos(uv, z), center, slopeX, slopeY, edge);
        else
#endif
            n = ReconNormalFromTaps(uv, z, tan(SilhouetteAngle * (RC_PI / 180.0)), 1, 1.0, dz, edge);''')
        return body.replace('''edges.r = (GetLinearDepth(uv - float2(CRCGI_PIXEL_SIZE.x, 0)) < SkyDepthThreshold) ? 1.0 : 0.0;
        edges.g = (GetLinearDepth(uv - float2(0, CRCGI_PIXEL_SIZE.y)) < SkyDepthThreshold) ? 1.0 : 0.0;''', '''#if CRCGI_TILE_GEOFULL
        edges.r = GeoTileDepth(int2(-1, 0)) < SkyDepthThreshold ? 1.0 : 0.0;
        edges.g = GeoTileDepth(int2(0, -1)) < SkyDepthThreshold ? 1.0 : 0.0;
#else
        edges.r = GetLinearDepth(uv - float2(CRCGI_PIXEL_SIZE.x, 0)) < SkyDepthThreshold ? 1.0 : 0.0;
        edges.g = GetLinearDepth(uv - float2(0, CRCGI_PIXEL_SIZE.y)) < SkyDepthThreshold ? 1.0 : 0.0;
#endif''')
    return replace_once(edit_function(text, 'PS_GeoFull', change), 'void PS_GeoFull(', GEO_SHARED + 'void PS_GeoFull(')


def fuse_probe_average(text):
    text = replace_once(text, 'void PS_ProbeAvg0(', PROBE_SHARED + 'void PS_ProbeAvg0(')
    return edit_function(text, 'PS_ProbeAvg0', lambda body: replace_once(body, '''        float4 v = FetchC0(tcell);
        pr += v.rgb;
        pv += v.a;''', '''#if CRCGI_FUSE_PROBE0
        uint2 local = uint2(tcell) % 8u;
        uint lane = local.y * 8u + local.x;
        float4 v = Probe0Color[lane];
#else
        float4 v = FetchC0(tcell);
#endif
        pr += v.rgb;
        pv += v.a;'''))

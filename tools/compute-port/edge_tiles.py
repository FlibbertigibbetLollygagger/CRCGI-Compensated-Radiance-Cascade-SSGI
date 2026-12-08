"""Cull empty AA tiles without changing the composited back-buffer input."""

from fxsource import edit_function, replace_once


EDGE_TILE_CONDITION = '(CRCGI_EDGE_AA && CRCGI_TILE_EDGE_AA)'

EDGE_TILE_TEXTURE = '''#if CRCGI_TILE_EDGE_AA
texture2D texEdgeTiles : CRCGI_EDGE_TILES;
sampler2D sEdgeTiles { Texture = texEdgeTiles; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#endif
'''


def edge_geometry_kernel(fallback):
    signature, prologue = fallback.split('    uint w, h;', 1)[0].split('\n{\n', 1)
    active = signature + '\n{\n' + prologue + '''    if (gi == 0)
        EdgeTileFlags = 0;
    GroupMemoryBarrierWithGroupSync();
    if (all(id.xy < uint2(BUFFER_WIDTH, BUFFER_HEIGHT)))
    {
        float4 geo, edges;
        float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
        PS_GeoFull(pos, pos.xy / float2(BUFFER_WIDTH, BUFFER_HEIGHT), geo, edges);
        CRCGI_Out0[id.xy] = geo;
        CRCGI_Out1[id.xy] = edges;
        if (any(edges.rg > 0.5))
            InterlockedOr(EdgeTileFlags, 1u);
    }
    GroupMemoryBarrierWithGroupSync();
    if (gi == 0)
        CRCGI_Out2[gid.xy] = float4(float(EdgeTileFlags), 0, 0, 1);
}
'''
    return f'#if {EDGE_TILE_CONDITION}\ngroupshared uint EdgeTileFlags;\n\n{active}#else\n{fallback}#endif\n'


def tile_edge_blend(text):
    helper = '''#if CRCGI_TILE_EDGE_AA
bool EdgeTileActive(uint2 tile)
{
    float2 dims = float2((BUFFER_WIDTH + 7) / 8, (BUFFER_HEIGHT + 7) / 8);
    return tex2Dlod(sEdgeTiles, float4((float2(tile) + 0.5) / dims, 0, 0)).r > 0.5;
}

bool EdgeBlendTileActive(uint2 pixel)
{
    uint2 tile = pixel >> 3u;
    if (EdgeTileActive(tile))
        return true;
    // The edges that give this pixel a weight can also be one pixel below or to the right.
    return ((pixel.x & 7u) == 7u && EdgeTileActive(tile + uint2(1, 0)))
        || ((pixel.y & 7u) == 7u && EdgeTileActive(tile + uint2(0, 1)));
}
#endif

'''
    text = replace_once(text, '// Neighbourhood blending,', helper + '// Neighbourhood blending,')
    return edit_function(text, 'PS_EdgeAABlend', lambda body: replace_once(body,
        '    if (tex2Dlod(sUIMask', '''#if CRCGI_TILE_EDGE_AA
    if (!EdgeBlendTileActive(uint2(pos.xy)))
        discard;
#endif
    if (tex2Dlod(sUIMask'''))

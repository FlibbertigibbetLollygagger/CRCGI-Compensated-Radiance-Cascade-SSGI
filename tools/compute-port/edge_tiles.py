"""Cull empty AA tiles without changing the composited back-buffer input."""

from fxsource import edit_function, replace_once


EDGE_TILE_CONDITION = '(CRCGI_EDGE_AA && CRCGI_TILE_EDGE_AA)'

EDGE_TILE_TEXTURE = '''#if CRCGI_TILE_EDGE_AA
texture2D texEdgeTiles : CRCGI_EDGE_TILES;
sampler2D sEdgeTiles { Texture = texEdgeTiles; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#endif
'''


def edges_kernel():
    """The Edges pass (full resolution): the silhouettes, and with CRCGI_TILE_EDGE_AA the 8 x 8 tiles that have any (Out1)."""
    return f'''#if {EDGE_TILE_CONDITION}
groupshared uint EdgeTileFlags;
#endif

[numthreads(8, 8, 1)]
void CS_Edges(uint3 id : SV_DispatchThreadID, uint3 gid : SV_GroupID, uint gi : SV_GroupIndex)
{{
#if {EDGE_TILE_CONDITION}
    if (gi == 0)
        EdgeTileFlags = 0;
    GroupMemoryBarrierWithGroupSync();
#endif
    float4 edges = float4(0, 0, 0, 0);
    if (all(id.xy < uint2(BUFFER_WIDTH, BUFFER_HEIGHT)))
    {{
        float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
        CRCGI_Discarded = false;
        edges = PS_Edges(pos, pos.xy / float2(BUFFER_WIDTH, BUFFER_HEIGHT));
        if (!CRCGI_Discarded)
            CRCGI_Out0[id.xy] = edges;
    }}
#if {EDGE_TILE_CONDITION}
    if (any(edges.rg > 0.5))
        InterlockedOr(EdgeTileFlags, 1u);
    GroupMemoryBarrierWithGroupSync();
    if (gi == 0)
        CRCGI_Out1[gid.xy] = float4(float(EdgeTileFlags), 0, 0, 1);
#endif
}}
'''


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

"""Cooperative texture aprons for flow and the first two à-trous passes."""

from fxsource import edit_function, replace_once


FLOW_TILE = r'''
#if CRCGI_TILE_FLOW && ((CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR)
#define FLOW_LATTICE (CRCGI_RESOLUTION_DIVISOR / 2)
#define FLOW_MAX_SPAN (7 * FLOW_LATTICE + 11)
#define FLOW_CURRENT_SPAN (7 * FLOW_LATTICE + 3)
groupshared float4 FlowPresent[FLOW_CURRENT_SPAN * FLOW_CURRENT_SPAN];
groupshared float4 FlowPrevious[FLOW_MAX_SPAN * FLOW_MAX_SPAN];
groupshared float2 FlowPrediction;
groupshared uint FlowDifferent;
static uint2 FlowLane = 0;
static int FlowSpan = 0;
static int FlowRadius = 0;
static bool FlowUseTile = false;
static bool FlowUsePast = false;

void PrepareFlowTile(int level, int radius, uint2 id, uint2 lane, uint gi, float2 dims)
{
    int scale = CRCGI_RESOLUTION_DIVISOR * int(1u << level);
    if (BUFFER_WIDTH % scale != 0 || BUFFER_HEIGHT % scale != 0 || !FlowNeeded())
        return;
    FlowUseTile = true;
    FlowRadius = radius;
    FlowSpan = 7 * FLOW_LATTICE + 2 * radius + 3;
    FlowLane = lane * FLOW_LATTICE + uint(radius + 1);
    float2 origin = (float2(id - lane) + 0.5) / dims;
    float2 stepUV = exp2(float(level + 1)) * CRCGI_PIXEL_SIZE;
    float2 uv = (float2(id) + 0.5) / dims;
    float2 motion = float2(0.0, 0.0);
    if (level == 0)
        motion = tex2Dlod(sFlow1, float4(uv, 0, 0)).xy;
    else if (level == 1)
        motion = tex2Dlod(sFlow2, float4(uv, 0, 0)).xy;
    else if (level == 2)
        motion = tex2Dlod(sFlow3, float4(uv, 0, 0)).xy;

    if (gi == 0)
    {
        FlowPrediction = motion;
        FlowDifferent = 0;
    }
    GroupMemoryBarrierWithGroupSync();
    if (all(float2(id) < dims) && any(motion != FlowPrediction))
        InterlockedOr(FlowDifferent, 1u);
    GroupMemoryBarrierWithGroupSync();
    FlowUsePast = FlowDifferent == 0u;

    for (uint i = gi; i < uint(FlowSpan * FlowSpan); i += 64)
    {
        int2 offset = int2(i % FlowSpan, i / FlowSpan) - (radius + 1);
        float2 p = origin + float2(offset) * stepUV;
        uint2 latticeOffset = uint2(abs(offset));
        bool alongAxis = latticeOffset.x % FLOW_LATTICE == 0 || latticeOffset.y % FLOW_LATTICE == 0;
        if (alongAxis && all(offset >= -1) && all(offset <= 7 * FLOW_LATTICE + 1))
        {
            int2 currentPos = offset + 1;
            FlowPresent[currentPos.y * FLOW_CURRENT_SPAN + currentPos.x] = tex2Dlod(sLuma, float4(p, 0, level));
        }
        if (FlowUsePast)
        {
            p -= FlowPrediction * CRCGI_PIXEL_SIZE;
            float3 luma = tex2Dlod(sLumaPrev, float4(p, 0, level)).rgb;
            FlowPrevious[i] = float4(luma, tex2Dlod(sGeoPrev, float4(p, 0, 0)).z);
        }
    }
    GroupMemoryBarrierWithGroupSync();
}
#endif

float4 FlowPresentTap(float2 uv, int level, float2 stepUV, int2 offset)
{
    float4 value;
#if CRCGI_TILE_FLOW && ((CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR)
    if (FlowUseTile)
    {
        int2 p = int2(FlowLane) + offset - FlowRadius;
        value = FlowPresent[p.y * FLOW_CURRENT_SPAN + p.x];
    }
    else
#endif
        value = tex2Dlod(sLuma, float4(uv + float2(offset) * stepUV, 0, level));
    return value;
}

float4 FlowPreviousTap(float2 uv, int level, int2 offset, bool needDepth)
{
    float4 value;
#if CRCGI_TILE_FLOW && ((CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR)
    if (FlowUsePast)
    {
        int2 p = int2(FlowLane) - offset;
        value = FlowPrevious[p.y * FlowSpan + p.x];
    }
    else
#endif
    {
        float3 luma = tex2Dlod(sLumaPrev, float4(uv, 0, level)).rgb;
        value = float4(luma, needDepth ? tex2Dlod(sGeoPrev, float4(uv, 0, 0)).z : 0.0);
    }
    return value;
}
'''


ATROUS_TILE = r'''
#if CRCGI_TILE_ATROUS
groupshared float4 AtrousColorTile[256];
groupshared float4 AtrousGeometryTile[256];
static bool AtrousUseTile = false;
static int AtrousTileCenter = 0;
static float2 AtrousCenterUV = 0;

void PrepareAtrousTile(int iteration, uint2 id, uint2 lane, uint gi)
{
    if (DenoiseDepthScale != 0.0 || DenoiseStep != 1.0)
        return;
    AtrousUseTile = true;
    AtrousTileCenter = (int(lane.y) + 4) * 16 + int(lane.x) + 4;
    AtrousCenterUV = (float2(id) + 0.5) / RC_SIZE;
    int2 base = int2(id - lane) - 4;
    for (uint i = gi; i < 256u; i += 64u)
    {
        int2 p = base + int2(i & 15u, i >> 4u);
        float2 uv = (float2(p) + 0.5) / RC_SIZE;
        AtrousColorTile[i] = iteration == 0 ? tex2Dlod(sTALin, float4(uv, 0, 0))
                                            : tex2Dlod(sDenTmp, float4(uv, 0, 0));
        AtrousGeometryTile[i] = tex2Dlod(sGeoN, float4(uv, 0, 0));
    }
    GroupMemoryBarrierWithGroupSync();
}

int AtrousTileIndex(float2 uv)
{
    int2 o = int2(round((uv - AtrousCenterUV) * RC_SIZE));
    return AtrousTileCenter + o.y * 16 + o.x;
}
#endif

float4 AtrousGeometryTap(float2 uv)
{
    float4 value;
#if CRCGI_TILE_ATROUS
    if (AtrousUseTile)
        value = AtrousGeometryTile[AtrousTileIndex(uv)];
    else
#endif
        value = tex2Dlod(sGeoN, float4(uv, 0, 0));
    return value;
}
'''


def tile_flow(text):
    text = replace_once(text, '#define CRCGI_DEFINE_FLOW(', FLOW_TILE + '\n#define CRCGI_DEFINE_FLOW(')
    text = replace_once(text, 'float4 lcv = tex2Dlod(sLuma, float4(uv, 0, LOD));',
                        'float4 lcv = FlowPresentTap(uv, LOD, texUV, int2(0, 0));')
    for n, offset in enumerate(('+ float2(texUV.x, 0)', '- float2(texUV.x, 0)',
                                '+ float2(0, texUV.y)', '- float2(0, texUV.y)'), 1):
        dx, dy = ((1, 0), (-1, 0), (0, 1), (0, -1))[n-1]
        text = replace_once(text, f'rc_float lc{n} = rc_float(tex2Dlod(sLuma, float4(uv {offset}, 0, LOD)).r);',
                            f'rc_float lc{n} = rc_float(FlowPresentTap(uv, LOD, texUV, int2({dx}, {dy})).r);')
    text = replace_once(text, 'float4 spv = tex2Dlod(sLumaPrev, float4(uvG, 0, LOD));',
                        'float4 spv = FlowPreviousTap(uvG, LOD, int2(gx, gy) - ((RADIUS) + 1), gx >= 1 && gx <= 2 * (RADIUS) + 1 && gy >= 1 && gy <= 2 * (RADIUS) + 1);')
    return replace_once(text, '= tex2Dlod(sGeoPrev, float4(uvG, 0, 0)).z;', '= spv.a;')


def tile_atrous(text):
    text = replace_once(text, 'rc_float DenoiseTapWeight(', ATROUS_TILE + '\nrc_float DenoiseTapWeight(')
    text = edit_function(text, 'DenoiseTapWeight', lambda body: replace_once(
        body, 'tex2Dlod(sGeoN, float4(su, 0, 0))', 'AtrousGeometryTap(su)'))
    # One AtrousCore for every pass (its source texture is a parameter): the tile is used only by the kernels that load it
    # (Atrous0 and Atrous1, AtrousUseTile), whose source is the texture the tile holds.
    def edit(body):
        body = replace_once(body, 'float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));',
                            'float4 g = AtrousGeometryTap(uv);')
        body = replace_once(body, 'float4 c4 = tex2Dlod(src, float4(uv, 0, 0));', '''#if CRCGI_TILE_ATROUS
    float4 c4 = AtrousUseTile ? AtrousColorTile[AtrousTileCenter] : tex2Dlod(src, float4(uv, 0, 0));
#else
    float4 c4 = tex2Dlod(src, float4(uv, 0, 0));
#endif''')
        return replace_once(body, '                float4 t4 = tex2Dlod(src, float4(su, 0, 0));', '''#if CRCGI_TILE_ATROUS
                float4 t4 = AtrousUseTile ? AtrousColorTile[AtrousTileIndex(su)] : tex2Dlod(src, float4(su, 0, 0));
#else
                float4 t4 = tex2Dlod(src, float4(su, 0, 0));
#endif''')
    return edit_function(text, 'AtrousCore', edit)


def filter_kernel_prologue(name, lines):
    if name in ('Flow0', 'Flow1', 'Flow2', 'Flow3'):
        level = int(name[-1])
        radius = (1, 2, 2, 4)[level]
        lines[1] = f'void CS_{name}(uint3 id : SV_DispatchThreadID, uint3 lane : SV_GroupThreadID, uint gi : SV_GroupIndex)'
        lines += ['    uint width, height;', '    CRCGI_Out0.GetDimensions(width, height);',
                  '#if CRCGI_TILE_FLOW && ((CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR)',
                  f'    PrepareFlowTile({level}, {radius}, id.xy, lane.xy, gi, float2(width, height));', '#endif']
    if name in ('Atrous0', 'Atrous1'):
        iteration = int(name[-1])
        lines[1] = f'void CS_{name}(uint3 id : SV_DispatchThreadID, uint3 lane : SV_GroupThreadID, uint gi : SV_GroupIndex)'
        lines += ['#if CRCGI_TILE_ATROUS', f'    PrepareAtrousTile({iteration}, id.xy, lane.xy, gi);', '#endif']

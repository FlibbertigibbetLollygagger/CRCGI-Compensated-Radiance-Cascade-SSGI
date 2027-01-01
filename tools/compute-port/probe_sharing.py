"""Share probe geometry and parent frames before directional tracing."""

from fxsource import edit_function, replace_once


PROBE_PREP = r'''
#if CRCGI_SHARE_PROBE_DATA
struct MergeFrame
{
    int2 index;
    float weight;
    float visibility;
    float3 normal;
    float3 tangent;
    float3 bitangent;
};

groupshared ProbeInfo SharedProbe[16];
groupshared MergeFrame SharedParent[64];
static uint LocalProbeSlot = 0;

void PrepareProbe(int level, int2 probe, uint slot)
{
    ProbeInfo origin = ProbeOrigin(level, probe);
    SharedProbe[slot] = origin;
    if (!origin.ok || level + 1 >= CRCGI_CASCADES || CascadeDebugLevel != 0)
        return;

    int2 base, maxProbe;
    float2 offset;
    ParentGrid(level, probe, base, offset, maxProbe);
    float4 weights = FetchPTW(level, probe);
    float4 visibilities = UnpackParentVisibility(FetchPTR(level, probe).w);
    [loop]
    for (int i = 0; i < 4; ++i)
    {
        MergeFrame frame;
        frame.index = clamp(base + int2(i & 1, i >> 1), int2(0, 0), maxProbe);
        frame.weight = weights[i];
        frame.visibility = visibilities[i];
        frame.normal = OctDecode(tex2Dlod(sGeoN, float4(FetchPTG(level + 1, frame.index).xy, 0, 0)).xy);
        BuildFrame(frame.normal, frame.tangent, frame.bitangent);
        SharedParent[slot * 4 + i] = frame;
    }
}

void PrepareProbeTile(int level, uint2 texel, uint2 lane)
{
    uint tile = uint(CascadeTile(level));
    uint2 local = lane / tile;
    LocalProbeSlot = local.y * (8u / tile) + local.x;
    if (all(lane % tile == 0u))
        PrepareProbe(level, int2(texel / tile), LocalProbeSlot);
    GroupMemoryBarrierWithGroupSync();
}
#endif
'''


def insert_probe_sharing(text):
    start = text.index('    float4 t = FetchPTG(level, p.probe);', text.index('ProbeInfo SetupProbe('))
    end = text.index('    return p;', start)
    body = text[start:end]
    origin = 'ProbeInfo ProbeOrigin(int level, int2 probe)\n{\n    ProbeInfo p = (ProbeInfo)0;\n    p.probe = probe;\n' + body + '    return p;\n}\n\n'
    text = replace_once(text, 'ProbeInfo SetupProbe(', origin + '#if CRCGI_SHARE_PROBE_DATA\nvoid PrepareProbe(int level, int2 probe, uint slot);\ngroupshared ProbeInfo SharedProbe[16];\nstatic uint LocalProbeSlot = 0;\n#endif\n\nProbeInfo SetupProbe(')
    text = edit_function(text, 'SetupProbe', lambda _: '''ProbeInfo SetupProbe(int level, float2 uv)
{
    int n = CascadeTile(level);
    int2 texel = int2(floor(uv * CASC_SIZE));
    int2 probe = texel / n;
#if CRCGI_SHARE_PROBE_DATA
    ProbeInfo p = SharedProbe[LocalProbeSlot];
#else
    ProbeInfo p = ProbeOrigin(level, probe);
#endif
    p.texel = texel;
    p.cell = texel - probe * n;
    return p;
}''')
    prep = PROBE_PREP.replace('groupshared ProbeInfo SharedProbe[16];\n', '').replace('static uint LocalProbeSlot = 0;\n', '')
    text = replace_once(text, '#define CRCGI_DEFINE_MERGE(', prep + '\n#define CRCGI_DEFINE_MERGE(')
    start = text.index('    int2 i0, maxProbe;', text.index('#define CRCGI_DEFINE_MERGE('))
    end = text.index('    float fill =', start)
    old = text[start:end]
    shared = '''    int2 i0, maxProbe;
    float2 f;
    ParentGrid(level, p.probe, i0, f, maxProbe);
    int2 pIdx[4];
    float3 pT[4];
    float3 pB[4];
    float3 pN[4];
    float pW[4];
    float pV[4];
    [loop]
    for (int j = 0; j < 4; ++j)
    {
        MergeFrame frame = SharedParent[LocalProbeSlot * 4 + j];
        pIdx[j] = frame.index;
        pT[j] = frame.tangent;
        pB[j] = frame.bitangent;
        pN[j] = frame.normal;
        pW[j] = frame.weight;
        pV[j] = frame.visibility;
    }
'''
    # A preprocessor indirection keeps the same merge loop for the fallback and shared paths.
    def macro(name, code):
        return '#define ' + name + ' \\\n' + ' \\\n'.join(line.rstrip(' \\') for line in code.splitlines()) + '\n'

    # Keep the merge loops in the bytecode when FXC cannot unroll the full cascade.
    definitions = ('\n#if defined(CRCGI_FXC) || CRCGI_SHARE_PROBE_DATA\n#define CRCGI_MERGE_LOOP [loop]\n'
                   '#else\n#define CRCGI_MERGE_LOOP [unroll]\n#endif\n'
                   '#if CRCGI_SHARE_PROBE_DATA\n' + macro('CRCGI_PARENT_FRAMES', shared)
                   + '#else\n' + macro('CRCGI_PARENT_FRAMES', old.replace('[unroll]', 'CRCGI_MERGE_LOOP')) + '#endif\n')
    text = text[:start] + '    CRCGI_PARENT_FRAMES \\\n' + text[end:]
    end = text.index('\nfloat4 MergeInterval(', start)
    text = text[:start] + text[start:end].replace('[unroll]', 'CRCGI_MERGE_LOOP') + text[end:]
    return replace_once(text, '#define CRCGI_DEFINE_MERGE(', definitions + '\n#define CRCGI_DEFINE_MERGE(')


def shared_cascade_kernel(level, fallback):
    # Near probes fill an 8×8 tile. Far probes span at least that many directions.
    if level == 0:
        return replace_once(fallback, '    float4 pos =', '''#if CRCGI_SHARE_PROBE_DATA
    PrepareProbeTile(0, id.xy, gtid.xy);
#endif
    float4 pos =''')
    if level == 1:
        signature = 'void CS_Cascade1(uint3 id : SV_DispatchThreadID)'
        result = replace_once(fallback, signature, 'void CS_Cascade1(uint3 id : SV_DispatchThreadID, uint3 local : SV_GroupThreadID)')
        return replace_once(result, '    uint w, h;', '''#if CRCGI_SHARE_PROBE_DATA
    PrepareProbeTile(1, id.xy, local.xy);
#endif
    uint w, h;''')
    lanes = '64' if level == 2 else '128'
    signature = f'void CS_Cascade{level}(uint3 id : SV_DispatchThreadID)'
    fallback = replace_once(fallback, signature, f'{signature[:-1]}, uint gi : SV_GroupIndex)')
    fallback = replace_once(fallback, '    uint w, h;', f'''#if CRCGI_SHARE_PROBE_DATA
    if (gi == 0)
        PrepareProbe({level}, int2(id.xy / uint(CascadeTile({level}))), 0);
    GroupMemoryBarrierWithGroupSync();
#endif
    uint w, h;''')
    return f'''#if CRCGI_SHARE_PROBE_DATA && ({2 << level} <= 32)
[numthreads({lanes}, 1, 1)]
void CS_Cascade{level}(uint3 group : SV_GroupID, uint gi : SV_GroupIndex)
{{
    const int level = {level};
    uint tile = uint(CascadeTile(level));
    if (gi == 0)
        PrepareProbe(level, int2(group.xy), 0);
    GroupMemoryBarrierWithGroupSync();
    [loop]
    for (uint i = gi; i < tile * tile; i += {lanes})
    {{
        uint2 texel = group.xy * tile + uint2(i % tile, i / tile);
        float4 pos = float4(float2(texel) + 0.5, 0.0, 1.0);
        CRCGI_Out0[texel] = PS_Cascade{level}(pos, pos.xy / CASC_SIZE);
    }}
}}
#else
{fallback.rstrip()}
#endif
'''

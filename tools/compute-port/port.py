#!/usr/bin/env python3
"""Builds CRCGI v5.0 from its source.

    python3 tools/compute-port/port.py            (from the repository root)

Reads:
    tools/compute-port/source/NN_stage.fxh   the whole effect, split by pipeline stage and joined in name order (every pass as a
                                             pixel shader)

Writes:
    Pixel Shaders/CRCGI_Pixel.fx  the whole effect as pixel shaders, with its menu levels (runs without the add-on)
    Compute Shader/CRCGI_Compute.hlsl           every pass except the composite and the edge AA, as compute kernels
    Compute Shader/CRCGI_Compute.compute.ini    the manifest the add-on runs them from
    Compute Shader/CRCGI_Compute.fx             the thin effect: settings, composite and edge AA

The source is where the rendering is changed. The port from it is mechanical: a kernel runs a pass's own code once per texel of its
render target(s), at the same texel centre, and stores what the pass returned. The changes on the way:
  - tex2Dlod(s, c) becomes Texture.SampleLevel(state, c.xy, c.w) with the sampler's filter. The source samples with explicit levels
    only, so a kernel reads exactly what the pass read.
  - The two helpers that took samplers as parameters are specialised per call (no texture objects as function arguments).
  - discard becomes "write nothing", which is what discard did to a render target.
  - Frame history uses texture pairs (HistoryOf in the manifest) that the add-on swaps instead of copying.
  - Resolve runs the full-resolution upsample, the occlusion resolve or the requested debug view. The effect composites the output.
  - Screen Statistics (LumStats) and the automatic field of view's fit (CamMotion), 144-point loops in one pixel, are spread over
    144 threads with a reduction.
  - Excluded UI (CRCGI_UIMASK, from the add-on) can be kept from emitting light: the light pickup and luminance pyramid read black
    there and the sky and brightness statistics skip it. With nothing excluded the mask is empty and nothing changes.
  - Kernel-level speed changes, each behind its own preprocessor switch where it changes how the work runs (optimize.py,
    fused_passes.py, filter_tiling.py, probe_sharing.py, cascade_storage.py, edge_tiles.py).
"""
import os
import re
from pathlib import Path
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from fxsource import (Conditions, IDENT, function_spans, line_of, load_source, match_brace, parse_attrs, parse_uniforms,   # noqa: E402
                      replace_once, split_args)
from optimize import PREP_PROLOGUE, PREP_SIGNATURE, optimize   # noqa: E402
from filter_tiling import filter_kernel_prologue, tile_atrous, tile_flow   # noqa: E402
from probe_sharing import insert_probe_sharing, shared_cascade_kernel   # noqa: E402
from cascade_storage import dimensions as cascade_dimensions, pack_lookups   # noqa: E402
from edge_tiles import EDGE_TILE_CONDITION, EDGE_TILE_TEXTURE, edges_kernel, tile_edge_blend   # noqa: E402
from pixel_camera import split_camera_fit   # noqa: E402
from pixel_coordinates import derive_coordinates
from fused_passes import (CASCADE_ZERO_KERNEL, GEO_LOAD, PYRAMID_CONDITION, PYRAMID_KERNEL,   # noqa: E402
                          fuse_probe_average, tile_geometry)
from settings import format_ui   # noqa: E402


REPO = os.path.normpath(os.path.join(HERE, '..', '..'))
PREFIX = 'CRCGIV50_'
TECHNIQUE = 'CRCGI'
FX_NAME = 'CRCGI_Compute.fx'
PIXEL_FX_NAME = 'CRCGI_Pixel.fx'
FIRST_TEXTURE_REGISTER = 3                              # t0 back buffer, t1 depth, t2 UI mask
MAX_OUTPUTS = 7

# Formats as the manifest names them (ReShade FX names are the same).
FORMATS = {'R8', 'RG8', 'RGBA8', 'R16F', 'RG16F', 'RGBA16F', 'R32F', 'RG32F', 'RGBA32F', 'RGB10A2'}
VK_FORMAT = {'R8': 'r8', 'RG8': 'rg8', 'RGBA8': 'rgba8', 'R16F': 'r16f', 'RG16F': 'rg16f', 'RGBA16F': 'rgba16f', 'R32F': 'r32f',
             'RG32F': 'rg32f', 'RGBA32F': 'rgba32f', 'RGB10A2': 'rgb10a2'}

# Integer macros the manifest needs for texture sizes. They are the effect's own #defines written as expressions (C preprocessor
# arithmetic: integer division). tools/compute-port/check_manifest compares the sizes they give with ReShade's for many settings.
DERIVED = [
    ('RC_HALF_W', 'BUFFER_WIDTH / CRCGI_RESOLUTION_DIVISOR'),
    ('RC_HALF_H', 'BUFFER_HEIGHT / CRCGI_RESOLUTION_DIVISOR'),
    ('CT_DIV', 'CRCGI_OCCLUSION_DIVISOR > 0 ? CRCGI_OCCLUSION_DIVISOR : CRCGI_RESOLUTION_DIVISOR'),
    ('CT_W', 'BUFFER_WIDTH / CT_DIV'),
    ('CT_TILES_W', '(RC_HALF_W + 7) / 8'),
    ('CT_TILES_H', '(RC_HALF_H + 7) / 8'),
    ('CT_H', 'BUFFER_HEIGHT / CT_DIV'),
    ('GEO_W', 'BUFFER_WIDTH >= 2 ? BUFFER_WIDTH / 2 : 1'),
    ('GEO_H', 'BUFFER_HEIGHT >= 2 ? BUFFER_HEIGHT / 2 : 1'),
    ('SEC_W', 'CRCGI_SECONDARY_DIVISOR > 0 ? RC_HALF_W / CRCGI_SECONDARY_DIVISOR : 1'),
    ('SEC_H', 'CRCGI_SECONDARY_DIVISOR > 0 ? RC_HALF_H / CRCGI_SECONDARY_DIVISOR : 1'),
    ('RC_GRID_AXIS', 'CRCGI_PROBE_DENSITY == 200 ? 1414 : (CRCGI_PROBE_DENSITY == 150 ? 1225 : (CRCGI_PROBE_DENSITY == 125 ? 1118 : 1000))'),
    ('RC_GRID_W', '(RC_HALF_W * RC_GRID_AXIS) / 1000'),
    ('RC_GRID_H', '(RC_HALF_H * RC_GRID_AXIS) / 1000'),
    ('RC_PAD', 'CRCGI_CASCADES >= 8 ? 256 : (CRCGI_CASCADES == 7 ? 128 : (CRCGI_CASCADES == 6 ? 64 : (CRCGI_CASCADES == 5 ? 32 : 16)))'),
    ('RC_TEX_W', '((RC_GRID_W + RC_PAD - 1) / RC_PAD) * RC_PAD'),
    ('RC_TEX_H', '((RC_GRID_H + RC_PAD - 1) / RC_PAD) * RC_PAD'),
    *cascade_dimensions(),
    ('RC_P0_W', 'RC_PROBES_W0'),
    ('RC_P0_H', 'RC_PROBES_H0'),
    ('CANVAS_PAD_W', 'CRCGI_CANVAS_MARGIN > 0 ? (RC_HALF_W * CRCGI_CANVAS_MARGIN) / 100 : 0'),
    ('CANVAS_PAD_H', 'CRCGI_CANVAS_MARGIN > 0 ? (RC_HALF_H * CRCGI_CANVAS_MARGIN) / 100 : 0'),
    ('CANVAS_W', 'RC_HALF_W + 2 * CANVAS_PAD_W'),
    ('CANVAS_H', 'RC_HALF_H + 2 * CANVAS_PAD_H'),
    ('CUBE_FACE', 'CRCGI_CANVAS_MARGIN > 0 ? (RC_HALF_H < 384 ? RC_HALF_H : 384) : 1'),
    ('CUBE_W', '3 * CUBE_FACE'),
    ('CUBE_H', '2 * CUBE_FACE'),
    ('SKYMAP_W', '64'),
    ('SKYMAP_H', '32'),
]

# ReShade's depth definitions (ReShade.fxh), forwarded to the kernels so the depth is linearised exactly as the effect does it.
RESHADE_DEPTH = [
    ('RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN', '0'), ('RESHADE_DEPTH_INPUT_IS_REVERSED', '1'), ('RESHADE_DEPTH_INPUT_IS_MIRRORED', '0'),
    ('RESHADE_DEPTH_INPUT_IS_LOGARITHMIC', '0'), ('RESHADE_DEPTH_MULTIPLIER', '1'), ('RESHADE_DEPTH_LINEARIZATION_FAR_PLANE', '1000.0'),
    ('RESHADE_DEPTH_INPUT_Y_SCALE', '1'), ('RESHADE_DEPTH_INPUT_X_SCALE', '1'), ('RESHADE_DEPTH_INPUT_Y_OFFSET', '0'),
    ('RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET', '0'), ('RESHADE_DEPTH_INPUT_X_OFFSET', '0'), ('RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET', '0'),
]

# Textures whose previous-frame copy is a swap instead of a copy pass: current -> previous.
HISTORY = {PREFIX + 'Canvas': PREFIX + 'CanvasPrev', PREFIX + 'CanvasZ': PREFIX + 'CanvasZPrev', PREFIX + 'Cube': PREFIX + 'CubePrev',
           PREFIX + 'CubeZ': PREFIX + 'CubeZPrev', PREFIX + 'CamPose': PREFIX + 'CamPosePrev', PREFIX + 'SkyMap': PREFIX + 'SkyMapPrev',
           PREFIX + 'ContactTemporal': PREFIX + 'ContactHist', PREFIX + 'CamState': PREFIX + 'CamStatePrev',
           PREFIX + 'TA': PREFIX + 'Hist', PREFIX + 'Mom': PREFIX + 'MomPrev', PREFIX + 'GeoN': PREFIX + 'GeoPrev',
           PREFIX + 'Luma': PREFIX + 'LumaPrev', PREFIX + 'Age': PREFIX + 'AgePrev'}
HISTORY.update({PREFIX + f'C{level}': PREFIX + f'HC{level}' for level in range(1, 8)})
DROPPED_PASSES = {'CopyCanvas', 'KeepCube', 'KeepPose', 'CopySkyMap', 'KeepGeo', 'KeepLuma', 'KeepCam', 'KeepTA', 'KeepMom', 'KeepAge', 'KeepOcclusion',
                  'KeepHC1', 'KeepHC2', 'KeepHC3', 'KeepHC4', 'KeepHC5', 'KeepHC6', 'KeepHC7'}   # the copies HISTORY replaces (pixel build only)
FX_ONLY_PASSES = {'EdgeAABlend', 'Composite'}

# Passes that can run 16 x 4 thread groups (CRCGI_ROW_GROUPS): no group-shared memory, one texel per thread.
ROW_GROUP_PASSES = {'Resolve', 'Debug', 'Contact', 'ContactTemporal', 'ContactBH', 'ContactBV'}

# Outputs of the add-on that the effect reads (semantic -> texture).
DEN_OUT = PREFIX + 'DenOut'
STATUS = PREFIX + 'Status'

# Module fuses as manifest expressions (the same tests as GIOn(), OcclusionOn() ... in the source): a pass that only an inactive module
# needs is not dispatched at all. A debug view keeps everything running.
DEBUG_ACTIVE = '(DebugView != 0 || OcclusionDebugView != 0 || ShaderDebugView != 0 || CascadeDebugLevel > 0 || CascadeDebugMode == 2)'
GI_ON = '(Intensity != 0 || %s)' % DEBUG_ACTIVE
OCCLUSION_ON = '(OcclusionAmount != 0)'
GEOMETRY_ON = '(%s || %s)' % (GI_ON, OCCLUSION_ON)
GI_PASSES = {'MBMap', 'Canvas', 'ProbeAvg0', 'Gather', 'TemporalRaw', 'Atrous0', 'Atrous1', 'Atrous2',
             'Atrous3', 'Atrous4'}
GEOMETRY_PASSES = {'Luma', 'Flow0', 'Flow1', 'Flow2', 'Flow3', 'Prep', 'LumStats'}


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write(text)


def fail(msg):
    raise SystemExit('port: ' + msg)


# ----------------------------------------------------------------------------------------------------------------------------------
# Model of the effect
# ----------------------------------------------------------------------------------------------------------------------------------

class Texture:
    def __init__(self, name):
        self.name = name
        self.variants = []          # (condition or None, attrs)
        self.register = None
        self.semantic = None
        self.history_of = None      # this texture is the previous frame of ...

    def expr(self, key, default):
        """The attribute as one manifest expression over all declarations (nested conditionals)."""
        vals = [(c, a.get(key, default)) for c, a in self.variants]
        if all(v == vals[0][1] for _, v in vals):
            return vals[0][1]
        out = vals[-1][1]
        for c, v in reversed(vals[:-1]):
            out = '(%s) ? (%s) : (%s)' % (c, v, out)
        return out

    def condition(self):
        conds = [c for c, _ in self.variants]
        if any(c is None for c in conds):
            return None
        if len(conds) > 1 and conds[-1].startswith('!('):
            return None                                 # an #if / #else pair: declared in every configuration
        return ' || '.join('(%s)' % c for c in conds)


class Pass:
    def __init__(self, name, cond):
        self.name = name
        self.cond = cond
        self.ps = None
        self.outputs = []           # [(texture, condition or None)] in render target order
        self.clear = False


def build_model(src):
    conds = Conditions(src)
    lines = src.split('\n')

    # ---- textures and samplers
    textures = {}
    samplers = {}                   # sampler -> (texture, state)
    tex_re = re.compile(r'^\s*texture2D\s+(\w+)\s*\{([^}]*)\}\s*;')
    smp_re = re.compile(r'^\s*sampler2D\s+(\w+)\s*\{([^}]*)\}\s*;')
    for i, line in enumerate(lines):
        m = tex_re.match(line)
        if m:
            t = textures.setdefault(m.group(1), Texture(m.group(1)))
            t.variants.append((conds.at_line[i], parse_attrs(m.group(2))))
            continue
        m = smp_re.match(line)
        if m:
            a = parse_attrs(m.group(2))
            samplers[m.group(1)] = (a['Texture'], sampler_state(m.group(1), a))
    # the probe tables (one macro declares 4 textures and 4 samplers per level)
    for i, line in enumerate(lines):
        m = re.match(r'^CRCGI_DEFINE_PROBE_TABLE\((.*)\)\s*$', line)
        if not m:
            continue
        L, tw, th = split_args(m.group(1))
        for k, fmt in (('G', 'RGBA32F'), ('W', 'RGBA32F'), ('H', 'RGBA16F'), ('R', 'RGBA32F')):
            name = '%sPT%s%s' % (PREFIX, L, k)
            t = textures.setdefault(name, Texture(name))
            t.variants.append((conds.at_line[i], {'Width': tw, 'Height': th, 'Format': fmt}))
            samplers['sPT%s%s' % (L, k)] = (name, 'CRCGI_SS_POINT')
    for t in textures.values():
        for _, a in t.variants:
            if a.get('Format') not in FORMATS:
                fail('texture %s: format %s' % (t.name, a.get('Format')))
    for cur, prev in HISTORY.items():
        textures[prev].history_of = cur

    # ---- uniforms
    uniforms = parse_uniforms(src)

    # ---- technique passes
    tech_start = src.index('#define CRCGI_PT_PASS(L)')
    tech_text = src[tech_start:]
    passes = []
    pt_macro = re.search(r'#define CRCGI_PT_PASS\(L\) \\\n(.*?)\n\n', tech_text, re.S).group(1)
    for m in re.finditer(r'^\s*(pass\s+(\w+)\s*\{|CRCGI_PT_PASS\((\d)\))', tech_text, re.M):
        line = line_of(src, tech_start + m.start())
        cond = conds.at_line[line]
        if m.group(3) is not None:
            body = pt_macro.replace('##L##', m.group(3)).replace('##L', m.group(3)).replace('\\', ' ')
            name = 'ProbeTable' + m.group(3)
            body = body[body.index('{') + 1:body.rindex('}')]
            body_start = None
        else:
            name = m.group(2)
            open_i = tech_start + m.end() - 1
            close_i = match_brace(src, open_i)
            body = src[open_i + 1:close_i]
            body_start = open_i + 1
        if name in DROPPED_PASSES:
            continue                                    # pixel-build history copies: the add-on swaps these pairs instead
        p = next((q for q in passes if q.name == name), None)
        if p is None:
            p = Pass(name, cond)
            passes.append(p)
        else:
            p.cond = merge_or(p.cond, cond)
        for a in re.finditer(r'(\w+)\s*=\s*(\w+)\s*;', body):
            key, val = a.group(1), a.group(2)
            acond = cond
            if body_start is not None:
                inner = conds.at_line[line_of(src, body_start + a.start())]
                acond = inner if inner is not None else cond
            if key == 'PixelShader':
                p.ps = val
            elif key == 'ClearRenderTargets':
                p.clear = val == 'true'
            elif re.fullmatch(r'RenderTarget\d?', key):
                idx = int(key[12:] or 0)
                while len(p.outputs) <= idx:
                    p.outputs.append(None)
                if p.outputs[idx] is None:
                    p.outputs[idx] = (val, acond)
                elif p.outputs[idx][0] == val:
                    p.outputs[idx] = (val, merge_or(p.outputs[idx][1], acond))
                else:
                    fail('pass %s: render target %d differs between configurations' % (name, idx))
    for p in passes:
        if None in p.outputs:
            fail('pass %s: gap in its render targets' % p.name)
    return dict(textures=textures, samplers=samplers, uniforms=uniforms, passes=passes, conds=conds)


def merge_or(a, b):
    if a is None or b is None:
        return None
    if b == '!(%s)' % a[1:-1] or a == '!(%s)' % b[1:-1]:
        return None                                         # (X) || !(X)
    return '(%s) || (%s)' % (a, b)


def sampler_state(name, a):
    f = (a.get('MinFilter', 'LINEAR'), a.get('MagFilter', 'LINEAR'), a.get('MipFilter', 'LINEAR'))
    for k in ('AddressU', 'AddressV'):
        if a.get(k, 'CLAMP') != 'CLAMP':
            fail('sampler %s: %s = %s (only CLAMP is ported)' % (name, k, a[k]))
    if a.get('SRGBTexture', 'false') != 'false':
        fail('sampler %s: SRGBTexture' % name)
    states = {('POINT', 'POINT', 'POINT'): 'CRCGI_SS_POINT', ('LINEAR', 'LINEAR', 'LINEAR'): 'CRCGI_SS_LINEAR',
              ('LINEAR', 'LINEAR', 'POINT'): 'CRCGI_SS_LINEAR_MIP_POINT'}
    if f not in states:
        fail('sampler %s: filter %s' % (name, f))
    return states[f]


# ----------------------------------------------------------------------------------------------------------------------------------
# Compute kernels
# ----------------------------------------------------------------------------------------------------------------------------------

def remove_function(text, name):
    spans = function_spans(text).get(name)
    if not spans or len(spans) != 1:
        fail('function %s: %s definitions' % (name, len(spans or [])))
    a, b = spans[0]
    return text[:a] + text[b:].lstrip('\n')


def texture_parameters(text, samplers):
    """Functions with sampler parameters take the texture and its sampler state instead (one function for every texture it is
    called with): 'sampler2D src' becomes 'Texture2D<float4> src_T, SamplerState src_S', which tex2Dlod(src, ...) reads as it reads
    a global sampler, and a call passes CRCGI_TEX(s), CRCGI_SMP(s) (expanded first, so sampler aliases work)."""
    done = set()
    while True:
        m = None
        for cand in re.finditer(r'^(float4|float2|float3|float)\s+(\w+)\(([^)]*\bsampler2D\b[^)]*)\)', text, re.M):
            if cand.group(2) not in done:
                m = cand
                break
        if not m:
            return text
        name = m.group(2)
        done.add(name)
        params = split_args(m.group(3))
        spos = [i for i, p in enumerate(params) if p.startswith('sampler2D')]
        for match in re.finditer(r'\b%s\(([^;{}]*?)\)\s*;' % name, text):
            for i in spos:
                arg = split_args(match.group(1))[i]
                if arg not in samplers:
                    fail('%s called with %s, which is not a sampler' % (name, arg))
        new_params = []
        for i, prm in enumerate(params):
            if i in spos:
                pn = prm.split()[1]
                new_params.append('Texture2D<float4> %s_T, SamplerState %s_S' % (pn, pn))
            else:
                new_params.append(prm)
        text = text.replace('%s %s(%s)' % (m.group(1), name, m.group(3)), '%s %s(%s)' % (m.group(1), name, ', '.join(new_params)), 1)

        def fix_call(cm):
            args = split_args(cm.group(1))
            return '%s(%s)' % (name, ', '.join('CRCGI_TEX(%s), CRCGI_SMP(%s)' % (x, x) if i in spos else x for i, x in enumerate(args)))
        text = re.sub(r'\b%s\(([^;{}]*?)\)(?=\s*;)' % name, fix_call, text)


def replace_discards(text):
    """discard -> remember it and return; the kernel then writes nothing (what discard did to the render target)."""
    out = text
    for name, spans in function_spans(text).items():
        for a, b in spans:
            body = text[a:b]
            if 'discard;' not in body:
                continue
            sig = body[body.index(name):body.index('{')]
            # Outputs declared inside an #if of the signature may not exist in this configuration: they are left
            # alone here (a discarded texel writes nothing anyway, and the function assigns them before it can discard).
            conditional = set()
            for block in re.findall(r'#if[^\n]*\n(.*?)#endif', sig, re.S):
                conditional.update(re.findall(r'\bout\s+float4\s+(\w+)', block))
            outs = [o for o in re.findall(r'\bout\s+float4\s+(\w+)', sig) if o not in conditional]
            ret = 'return float4(0, 0, 0, 0);' if re.search(r'^\s*float4\s+%s\(' % name, body, re.M) else \
                ''.join('%s = float4(0, 0, 0, 0); ' % o for o in outs) + 'return;'
            new_body = body.replace('discard;', '{ CRCGI_Discarded = true; %s }' % ret)
            out = out.replace(body, new_body)
    # Functions made by macros (the probe tables, the cascades, the motion search): the signature is the nearest one above the
    # discard inside the same #define.
    sig_re = re.compile(r'(float4|void)\s+[\w#]+\(([^{]*)\)\s*(?::\s*SV_Target)?\s*\\?\s*\n\{')
    while 'discard;' in out:
        i = out.index('discard;')
        sigs = list(sig_re.finditer(out, 0, i))
        if not sigs or '#define' not in out[out.rfind('\n#define', 0, i):i]:
            fail('discard outside a function at line %d' % (out[:i].count('\n') + 1))
        sig = sigs[-1]
        outs = re.findall(r'\bout\s+float4\s+(\w+)', sig.group(2))
        ret = 'return float4(0, 0, 0, 0);' if sig.group(1) == 'float4' else \
            ''.join('%s = float4(0, 0, 0, 0); ' % o for o in outs) + 'return;'
        out = out[:i] + '{ CRCGI_Discarded = true; %s }' % ret + out[i + len('discard;'):]
    return out


def cbuffer_order(uniforms):
    """The settings in constant-buffer order: vectors first (largest first), then scalars. A float3 that starts 4 bytes into a 16-byte
    register is placed there by the HLSL rules but moved to the next register by glslang's Vulkan layout; starting the buffer with
    the vectors keeps every one of them on a register boundary, so the two layouts agree whatever settings are added."""
    rank = {'float4': 0, 'int4': 0, 'float3': 1, 'int3': 1, 'float2': 2, 'int2': 2}
    return sorted(uniforms, key=lambda u: rank.get(u['type'], 3))     # stable: source order within each group


def compute_source(src, model):
    t = src
    t = re.sub(r'\A/\*.*?\*/\n', '', t, flags=re.S)                     # the effect's description (the header below replaces it)
    t = t.replace('#include "ReShade.fxh"\n', '@@PRELUDE@@\n')
    t = t.replace('uniform int framecount < source = "framecount"; >;\n', '')

    # Uniforms -> one constant buffer, placed where the first one was.
    uniforms = [u for u in parse_uniforms(t)]
    cb_lines = []
    for u in cbuffer_order(uniforms):
        cb_lines.append('    %-6s %s;' % (u['type'], u['name']))
    first = uniforms[0]['start']
    pieces = []
    last = 0
    for u in uniforms:
        pieces.append(t[last:u['start']])
        last = u['end']
        while last < len(t) and t[last] == '\n' and t[last + 1:last + 2] == '\n':
            last += 1
    pieces.append(t[last:])
    t = ''.join(pieces)
    first = t.index('// ============================================================================\n// SECTION: Setup')
    cbuffer = ('// The effect\'s settings, in the order of [ConstantBuffer] in the manifest (the add-on packs them with HLSL rules).\n'
               'cbuffer CRCGI_Settings : register(b1)\n{\n' + '\n'.join(cb_lines) + '\n};\n\n')
    t = t[:first] + cbuffer + t[first:]
    t = re.sub(r'\n// ============================================================================\n// SECTION: [^\n]*\n(// [^\n]*\n)*'
               r'// ============================================================================\n', '\n', t)

    # Textures and samplers.
    def tex_line(m):
        return '%sTexture2D<float4> %s : register(TREG_%s);' % (m.group(1), m.group(2), m.group(2))
    t = re.sub(r'^(\s*)texture2D\s+(\w+)\s*\{[^}]*\}\s*;', tex_line, t, flags=re.M)

    def smp_line(m):
        name = m.group(2)
        tex, state = model['samplers'][name]
        return '%s#define %s_T %s\n%s#define %s_S %s' % (m.group(1), name, tex, m.group(1), name, state)
    t = re.sub(r'^(\s*)sampler2D\s+(\w+)\s*\{[^}]*\}\s*;', smp_line, t, flags=re.M)
    pt = re.search(r'#define CRCGI_DEFINE_PROBE_TABLE\(L, TW, TH\) \\\n.*?\n(?=CRCGI_DEFINE_PROBE_TABLE\(0)', t, re.S)
    pt_samplers = ''.join('#define sPT%d%s_T %sPT%d%s\n#define sPT%d%s_S CRCGI_SS_POINT\n' % (L, k, PREFIX, L, k, L, k)
                          for L in range(8) for k in 'GWHR')
    t = t[:pt.start()] + (
        '#define CRCGI_DEFINE_PROBE_TABLE(L, TW, TH) \\\n'
        + ''.join('    Texture2D<float4> %sPT##L##%s : register(TREG_%sPT##L##%s);%s\n' % (PREFIX, k, PREFIX, k, ' \\' if k != 'R' else '')
                  for k in 'GWHR')
        + pt_samplers) + t[pt.end():]

    # ReShade.fxh names.
    t = t.replace('ReShade::BackBuffer', 'ReShade_BackBuffer').replace('ReShade::PixelSize', 'CRCGI_PIXEL_SIZE')
    t = t.replace('ReShade::GetLinearizedDepth', 'ReShade_GetLinearizedDepth')
    if 'ReShade::' in t:
        fail('unported ReShade:: name at line %d' % (t[:t.index('ReShade::')].count('\n') + 1))

    # Passes that stay in the effect or are replaced.
    edge = re.search(r'#if CRCGI_EDGE_AA\n// -{76}\n// Edge anti-aliasing \(morphological.*?\n#endif\n', t, re.S)
    if not edge:
        fail('edge AA region not found')
    t = t[:edge.start()] + t[edge.end():]
    composite = function_spans(t)['PS_Composite'][0]
    composite_text = t[composite[0]:composite[1]]
    t = remove_function(t, 'PS_Composite')
    for n in ('PS_CopyCanvas', 'PS_CopySkyMap', 'PS_KeepCube', 'PS_KeepPose'):
        t = remove_function(t, n)
    t = t[:t.index('#define CRCGI_PT_PASS(L)')].rstrip() + '\n'
    t = re.sub(r'\n// -{76}\n// Technique:.*?\n// -{76}\n*$', '\n', t, flags=re.S)
    t = re.sub(r'\n// -{76}\n// Composite\n// -{76}\n*$', '\n', t, flags=re.S)

    # A literal 1 shifted by an int: the type HLSL compilers want spelled out (the value is the same).
    t = re.sub(r'\(1 << (\w+)\)', r'(int(1) << \1)', t)

    # FXC's preprocessor does not accept modulo in conditional expressions.
    t = replace_once(t, '#if (CRCGI_RESOLUTION_DIVISOR % 2) == 0',
                     '#if (CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR')

    t = texture_parameters(t, model['samplers'])
    t = replace_discards(t)
    t = insert_probe_sharing(fuse_probe_average(tile_geometry(optimize(t, fail))))
    t = pack_lookups(tile_atrous(tile_flow(t)))

    # Shader exclusion: excluded UI emits no light and is not sky.
    t = t.replace('// The picture the effect works on.\n'
                  'float3 BackBufferWork(float2 uv) { return InToWork(tex2Dlod(ReShade_BackBuffer, float4(uv, 0, 0)).rgb); }\n',
                  '// The picture the effect works on. Excluded UI emits no light while the add-on\'s "Block Excluded UI from Emitting Light" is on.\n'
                  'bool UIMasked(float2 uv) { return (CRCGI_UIMaskFlags & 1u) != 0u && CRCGI_UIMaskTex.SampleLevel(CRCGI_SS_POINT, uv, 0).r > 0.5; }\n'
                  'float3 BackBufferWork(float2 uv) { return UIMasked(uv) ? float3(0, 0, 0) : InToWork(tex2Dlod(ReShade_BackBuffer, float4(uv, 0, 0)).rgb); }\n',
                  1)
    for old, new in (('if (GetLinearDepth(GRID[i]) >= SkyDepthThreshold)', 'if (GetLinearDepth(GRID[i]) >= SkyDepthThreshold && !UIMasked(GRID[i]))'),
                     ('            if (GetLinearDepth(u) >= SkyDepthThreshold)\n            {\n                sum += BackBufferWork(u);',
                      '            if (GetLinearDepth(u) >= SkyDepthThreshold && !UIMasked(u))\n            {\n                sum += BackBufferWork(u);')):
        if t.count(old) != 1:
            fail('Shader exclusion edit: %r' % old[:60])
        t = t.replace(old, new)

    # The resolve and debug kernels, from the composite.
    t = t.rstrip() + '\n\n' + resolve_and_debug(composite_text)
    return t, composite_text


def resolve_and_debug(composite):
    body = composite[composite.index('{') + 1:composite.rindex('}')]
    head = body[:body.index('    float3 gi = float3(0, 0, 0);')]
    gi = body[body.index('    float3 gi = float3(0, 0, 0);'):body.index('    if (DbgView() == 10)')]
    late = body[body.index('    if (DbgView() == 10)'):body.index('    if (centerDepth >= SkyDepthThreshold)   // sky: no GI')]
    if 'KeepDrawnLater' in body or 'finalImg' in body:
        fail('composite still has the finished-frame path')
    resolve = (
        '// ----------------------------------------------------------------------------\n'
        '// Resolve: the full-resolution part of the composite. The GI upsampled to every screen pixel and the occlusion applied to it,\n'
        '// rgb = GI, a = the occlusion\'s darkening factor of the game\'s image. The effect blends it into the picture (CRCGI_DEN_OUT).\n'
        '// ----------------------------------------------------------------------------\n'
        'float4 PS_Resolve(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target\n'
        '{\n'
        '    float3 raw = BackBufferWork(uv);\n'
        '    float centerDepth = GetLinearDepth(uv);\n'
        + gi +
        '    // Under the fog layers (add-on): the GI and the occlusion fade by Layer attenuation times the fog\'s opacity.\n'
        '    float fogF = saturate(FogDimsLighting * FogCoverage(uv));\n'
        '    return float4(gi * (1.0 - fogF), lerp(contactF, 1.0, fogF));\n'
        '}\n\n')
    debug = (
        '// ----------------------------------------------------------------------------\n'
        '// Debug: what a debug view shows, while one is on (the manifest runs this pass only then).\n'
        '// ----------------------------------------------------------------------------\n'
        'float4 PS_Debug(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target\n'
        '{\n' + head + gi + late +
        '    return float4(0, 0, 0, 1.0);\n'
        '}\n')
    return resolve + debug


LUMSTATS_KERNEL = r'''
// Screen Statistics: the 16 x 9 grid of the pass above, one thread per grid point reading it, then one thread adding the points up
// in the pass's own order, so the result is the pass's to the bit (144 additions are nothing for one thread; the reads were the
// cost). Excluded UI (CRCGI_UIMASK) does not count towards the brightness.
groupshared float4 CRCGI_StatShared[144];

[numthreads(16, 9, 1)]
void CS_LumStats(uint3 gtid : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    float2 su = (float2(gtid.xy) + 0.5) / float2(16.0, 9.0);
    float z = 1.0, lumLog = 0.0, valid = 0.0, zLin = 0.0;
    [branch]
    if (GeometryOn())                               // otherwise only the tonemapper state below is needed
    {
        z = tex2Dlod(sGeoN, float4(su, 0, 0)).z;
        if (z < SkyDepthThreshold && !UIMasked(su))
        {
            lumLog = log(tex2Dlod(sRad, float4(su, 0, 0)).a + 0.002);
            valid = 1.0;
        }
        zLin = GetLinearDepth(su);
    }
    CRCGI_StatShared[gi] = float4(z, lumLog, valid, zLin);
    GroupMemoryBarrierWithGroupSync();
    // The tonemapper state (PS_TM) on a thread of its own while thread 0 adds the statistics up: no dispatch of its own. The passes
    // before this one read last frame's (TMState).
    if (gi == 1 && (ConvertTonemapper || GIOn()))
        CRCGI_Out1[uint2(0, 0)] = TMStateFull();
    if (gi != 0 || !GeometryOn())
        return;
    float sum = 0.0, cnt = 0.0, zMin = 1.0, zMax = 0.0, nz = 0.0, below4 = 0.0;
    float zTop = 0.0, zBottom = 0.0, nZero = 0.0;
    float4 below = float4(0, 0, 0, 0);
    for (uint k = 0; k < 144; k++)
    {
        float4 s = CRCGI_StatShared[k];
        zTop += (k < 48) ? s.w : 0.0;
        zBottom += (k >= 96) ? s.w : 0.0;
        nZero += (s.w <= 1.0e-5) ? 1.0 : 0.0;
        zMin = min(zMin, s.x);
        zMax = max(zMax, s.x);
        sum += s.y * s.z;
        cnt += s.z;
        if (s.x < SkyDepthThreshold)
        {
            float b4;
            below += SceneDepthBelow(s.x, b4);
            below4 += b4;
            nz += 1.0;
        }
    }
    float l = (cnt > 0.5) ? exp(sum / cnt) - 0.002 : 0.1;
    CRCGI_Out0[uint2(0, 0)] = float4(max(l, 0.002), (zMax - zMin > 1.0e-4) ? 1.0 : 0.0, SceneMedianDepth(below, below4, nz), DepthPolarity(zTop, zBottom, nZero));
}
'''

CAMMOTION_KERNEL = r'''
// Automatic field of view: the fit of PS_CamMotion as one 16 x 9 thread group, one thread per grid point. Every thread adds its
// point to its own copy of the 58 sums, the group adds them up (CRCGI_CamGroupSum) and every thread then solves the same 9 x 9
// system, so no second broadcast is needed. The pass ran it as a 144-point loop in one pixel; the sums are added in a different
// order, so the last bits can differ.
[numthreads(16, 9, 1)]
void CS_CamMotion(uint3 gtid : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    float2 g = (float2(gtid.xy) + 0.5) / float2(16.0, 9.0);
    float4 s = tex2Dlod(sCamSamples, float4(g, 0, 0));
    // Texel 5, the frame's sub-pixel shift of the colour (CamJitterResidual): every thread its point, then a weighted mean and the
    // outlier-resistant one around it, each summed by one thread from group-shared memory (144 values; cheaper than a tree).
    float3 jr = CamJitterResidual(g, s);
    CRCGI_CamJit[gi] = float3(jr.xy * jr.z, jr.z);
    GroupMemoryBarrierWithGroupSync();
    if (gi == 0)
    {
        float3 m = float3(0, 0, 0);
        for (uint k = 0; k < 144; k++)
            m += CRCGI_CamJit[k];
        CRCGI_CamJitMean = m.xy / max(m.z, 1.0e-6);
    }
    GroupMemoryBarrierWithGroupSync();
    float jw = CamJitterRobustWeight(jr, CRCGI_CamJitMean);
    CRCGI_CamJit[gi] = float3(jr.xy * jw, jw);
    GroupMemoryBarrierWithGroupSync();
    if (gi == 5)
    {
        float3 m = float3(0, 0, 0);
        for (uint k = 0; k < 144; k++)
            m += CRCGI_CamJit[k];
        CRCGI_Out0[uint2(5, 0)] = CamJitterExport(m);
    }
    float speed;
    float2 camFlow;
    bool cut = CanvasCameraCut(speed, camFlow);     // the same in every thread (27 reads of small textures)
    CRCGI_CamSpeed[gi] = CamSpeedPoint(g, s);
    GroupMemoryBarrierWithGroupSync();
    if (gi == 4)
    {
        float4 sum = float4(0, 0, 0, 0);
        for (uint k = 0; k < 144; k++)
            sum += CRCGI_CamSpeed[k];
        CRCGI_Out0[uint2(4, 0)] = CamSpeedExport(sum, cut, speed, camFlow);   // texel 4: the camera this frame
    }
    float t, P, tS;
    float4 st;
    bool fresh;
    int mode = CamBegin(t, P, st, tS, fresh, cut);  // the same in every thread (settings and 1 x 1 textures only)
    if (mode != 2)
    {
        if (gi < 4)
            CRCGI_Out0[uint2(gi, 0)] = (gi != 0) ? float4(0, 0, 0, 0) : ((mode == 0) ? float4(tS, 0, 0, tS) : float4(t, P, 0, tS));
        return;
    }
    float th[9];
    float v[CAM_SUMS];
    [unroll]
    for (int i0 = 0; i0 < 9; i0++)
        th[i0] = 0.0;
    [loop]
    for (int it = 0; it < 2; it++)
    {
        [unroll]
        for (int m0 = 0; m0 < CAM_SUMS; m0++)
            v[m0] = 0.0;
        CamAccumulate(g, s, th, it > 0, v);
        CRCGI_CamGroupSum(v, gi);
        CamSolve(v, th);
    }
    float4 est = CamUpdate(th, v, t, P, st, tS, fresh);
    if (gi < 4)
        CRCGI_Out0[uint2(gi, 0)] = CamExport(int(gi), est, th, v);
}
'''

CAMPOSE_KERNEL = r'''
// World-space canvas: the camera's turn and movement (PS_CamPose) as one 16 x 9 thread group, one thread per grid point. Each round
// every thread writes its point's 28 numbers, 28 threads add one of them up over the 144 points, and every thread solves the same
// 6 x 6 system.
groupshared float CRCGI_TurnShared[144 * CAM_TURN_SUMS];
groupshared float CRCGI_TurnSum[CAM_TURN_SUMS];

[numthreads(16, 9, 1)]
void CS_CamPose(uint3 gtid : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    float2 g = (float2(gtid.xy) + 0.5) / float2(16.0, 9.0);
    float p[6] = { 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };
    float sums[CAM_TURN_SUMS];
    float n = 0.0;
    [loop]
    for (int it = 0; it < CAM_TURN_ROUNDS; it++)
    {
        CamTurnPoint(g, p, it, sums);
        [unroll]
        for (uint i0 = 0; i0 < CAM_TURN_SUMS; i0++)
            CRCGI_TurnShared[gi * CAM_TURN_SUMS + i0] = sums[i0];
        GroupMemoryBarrierWithGroupSync();
        if (gi < CAM_TURN_SUMS)
        {
            float sum = 0.0;
            for (uint k = 0; k < 144; k++)
                sum += CRCGI_TurnShared[k * CAM_TURN_SUMS + gi];
            CRCGI_TurnSum[gi] = sum;
        }
        GroupMemoryBarrierWithGroupSync();
        [unroll]
        for (uint i1 = 0; i1 < CAM_TURN_SUMS; i1++)
            sums[i1] = CRCGI_TurnSum[i1];
        n = sums[27];
        CamTurnSolve(sums, p);
        GroupMemoryBarrierWithGroupSync();
    }
    if (gi < 2)
        CRCGI_Out0[uint2(gi, 0)] = CamPoseMove(int(gi), p, n);
    if (gi == 2)
        CRCGI_Out0[uint2(2, 0)] = CamPoseMemory();
}
'''

GROUP_SUM = r'''
// The 58 sums of CS_CamMotion added over its 144 threads; every thread gets the totals. The upper half of the threads hands its values
// to the lower half (all of them at once would not fit into 32 KB), then 58 threads each add one value up over the 72 that are left.
groupshared float CRCGI_CamShared[72 * CAM_SUMS];
groupshared float CRCGI_CamTotal[CAM_SUMS];
groupshared float3 CRCGI_CamJit[144];
groupshared float2 CRCGI_CamJitMean;
groupshared float4 CRCGI_CamSpeed[144];

void CRCGI_CamGroupSum(inout float v[CAM_SUMS], uint gi)
{
    GroupMemoryBarrierWithGroupSync();              // every thread has read the previous totals
    if (gi >= 72)
    {
        [unroll]
        for (int a = 0; a < CAM_SUMS; a++)
            CRCGI_CamShared[(gi - 72) * CAM_SUMS + a] = v[a];
    }
    GroupMemoryBarrierWithGroupSync();
    if (gi < 72)
    {
        [unroll]
        for (int b = 0; b < CAM_SUMS; b++)
            CRCGI_CamShared[gi * CAM_SUMS + b] += v[b];
    }
    GroupMemoryBarrierWithGroupSync();
    if (gi < CAM_SUMS)
    {
        float sum = 0.0;
        for (uint k = 0; k < 72; k++)
            sum += CRCGI_CamShared[k * CAM_SUMS + gi];
        CRCGI_CamTotal[gi] = sum;
    }
    GroupMemoryBarrierWithGroupSync();
    [unroll]
    for (int c = 0; c < CAM_SUMS; c++)
        v[c] = CRCGI_CamTotal[c];
}
'''


def prelude(model):
    regs = []
    for t in sorted(model['textures'].values(), key=lambda x: x.register):
        regs.append('#define TREG_%s t%d' % (t.name, t.register))
    depth = '\n'.join('#ifndef %s\n    #define %s %s\n#endif' % (n, n, v) for n, v in RESHADE_DEPTH)
    outs = '\n'.join('CRCGI_UAV_FORMAT(%d) RWTexture2D<float4> CRCGI_Out%d : register(u%d);' % (i, i, i) for i in range(MAX_OUTPUTS))
    return '''// ----------------------------------------------------------------------------
// Compute environment. The add-on defines BUFFER_WIDTH, BUFFER_HEIGHT, BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT, BUFFER_COLOR_SPACE, the
// effect's preprocessor definitions, ReShade's depth definitions and the target (USE_WAVE_INTRINSICS, CRCGI_SPIRV).
// ----------------------------------------------------------------------------

#ifndef USE_WAVE_INTRINSICS
    #define USE_WAVE_INTRINSICS 0
#endif
// Thread-group shape of the full-resolution and contact passes (the manifest dispatches them to match).
#if CRCGI_ROW_GROUPS
    #define CRCGI_GROUP_X 16
    #define CRCGI_GROUP_Y 4
#else
    #define CRCGI_GROUP_X 8
    #define CRCGI_GROUP_Y 8
#endif
#ifdef DX10_CS4_COMPAT
    #error "CRCGI_Compute.hlsl needs Shader Model 5.0 or newer (typed UAV stores): run DirectX 8, 9 and 10 games through DXVK (Vulkan), or use CRCGI_Pixel.fx"
#endif

// Engine values of the frame (register b0).
cbuffer CRCGI_Engine : register(b0)
{
    float2 CRCGI_BufferSize;
    float2 CRCGI_PixelSize;
    int    CRCGI_FrameCount;      // ReShade's frame count (the effect's 'framecount' uniform)
    float  CRCGI_DeltaTime;       // milliseconds since the last frame
    float  CRCGI_AspectRatio;
    uint   CRCGI_UIMaskFlags;     // bit 0: excluded UI does not emit light, 1-4 capture pairs, 5-8 fog pairs, 9 fog coverage
    uint   CRCGI_OptimizationFlags;
};
#define framecount CRCGI_FrameCount
#define CRCGI_COMPUTE_KERNEL 1      // the source's pixel-shader fallbacks (CRCGI_OptimizationFlags) step aside

// Samplers are descriptor set 1 on Vulkan (Direct3D 12 keeps them in a heap of their own; ReShade maps each to one layout parameter).
#if defined(CRCGI_SPIRV)
    #define CRCGI_SAMPLER_REGISTER(n) register(s##n, space1)
#else
    #define CRCGI_SAMPLER_REGISTER(n) register(s##n)
#endif
SamplerState CRCGI_SS_POINT            : CRCGI_SAMPLER_REGISTER(0);    // point, clamp
SamplerState CRCGI_SS_LINEAR           : CRCGI_SAMPLER_REGISTER(1);    // linear (mips too), clamp
SamplerState CRCGI_SS_LINEAR_MIP_POINT : CRCGI_SAMPLER_REGISTER(2);    // linear, nearest mip, clamp

Texture2D<float4> ReShade_BackBufferTex  : register(t0);  // the picture CRCGI renders on (ReShade::BackBuffer)
Texture2D<float4> ReShade_DepthBufferTex : register(t1);  // ReShade's depth buffer (ReShade::DepthBuffer)
Texture2D<float4> CRCGI_UIMaskTex        : register(t2);  // CRCGI_UIMASK: 1 where excluded UI was drawn
#define ReShade_BackBuffer_T ReShade_BackBufferTex
#define ReShade_BackBuffer_S CRCGI_SS_LINEAR
#define CRCGI_PIXEL_SIZE float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT)
#define BUFFER_PIXEL_SIZE float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT)      // as ReShade.fxh defines them
#define BUFFER_SCREEN_SIZE float2(BUFFER_WIDTH, BUFFER_HEIGHT)
#define BUFFER_ASPECT_RATIO (BUFFER_WIDTH * BUFFER_RCP_HEIGHT)

// tex2Dlod(sampler, float4(uv, 0, lod)) of ReShade FX. The argument is expanded first, so sampler aliases (#define) work.
#define tex2Dlod(s, c) CRCGI_SAMPLE_LOD(s, c)
#define CRCGI_SAMPLE_LOD(s, c) s##_T.SampleLevel(s##_S, (c).xy, (c).w)
// A sampler handed to a function: its texture and its sampler state (texture_parameters in port.py).
#define CRCGI_TEX(s) CRCGI_TEX_(s)
#define CRCGI_TEX_(s) s##_T
#define CRCGI_SMP(s) CRCGI_SMP_(s)
#define CRCGI_SMP_(s) s##_S

// Kernel outputs: render target i of the pass is u<i>. For SPIR-V the add-on passes each output's format as CRCGI_UAV_FORMAT_<i>
// (rgba16f, r32f, rgb10a2 ...), written as glslang's [[spv::format_...]] or DXC's [[vk::image_format("...")]].
#if defined(CRCGI_SPIRV) && defined(__spirv__)
    #define CRCGI_FORMAT_ATTR(f) [[vk::image_format(#f)]]
#elif defined(CRCGI_SPIRV)
    #define CRCGI_FORMAT_ATTR(f) [[spv::format_##f]]
#else
    #define CRCGI_FORMAT_ATTR(f)
#endif
#define CRCGI_FORMAT_ATTR_(f) CRCGI_FORMAT_ATTR(f)
#define CRCGI_UAV_FORMAT(i) CRCGI_FORMAT_ATTR_(CRCGI_UAV_FORMAT_##i)
#ifndef CRCGI_UAV_FORMAT_0
    #define CRCGI_UAV_FORMAT_0 rgba16f
#endif
#ifndef CRCGI_UAV_FORMAT_1
    #define CRCGI_UAV_FORMAT_1 rgba16f
#endif
#ifndef CRCGI_UAV_FORMAT_2
    #define CRCGI_UAV_FORMAT_2 rgba16f
#endif
#ifndef CRCGI_UAV_FORMAT_3
    #define CRCGI_UAV_FORMAT_3 rgba16f
#endif
#ifndef CRCGI_UAV_FORMAT_4
    #define CRCGI_UAV_FORMAT_4 rgba16f
#endif
#ifndef CRCGI_UAV_FORMAT_5
    #define CRCGI_UAV_FORMAT_5 rgba16f
#endif
#ifndef CRCGI_UAV_FORMAT_6
    #define CRCGI_UAV_FORMAT_6 rgba16f
#endif
''' + outs + '''

static bool CRCGI_Discarded = false;   // a pass "discarded" the texel: nothing is written

// ReShade::GetLinearizedDepth (ReShade.fxh), with ReShade's depth definitions.
''' + depth + '''
float ReShade_GetLinearizedDepth(float2 texcoord)
{
#if RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN
    texcoord.y = 1.0 - texcoord.y;
#endif
#if RESHADE_DEPTH_INPUT_IS_MIRRORED
    texcoord.x = 1.0 - texcoord.x;
#endif
    texcoord.x /= RESHADE_DEPTH_INPUT_X_SCALE;
    texcoord.y /= RESHADE_DEPTH_INPUT_Y_SCALE;
#if RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET
    texcoord.x -= RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET * BUFFER_RCP_WIDTH;
#else
    texcoord.x -= RESHADE_DEPTH_INPUT_X_OFFSET / 2.000000001;
#endif
#if RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET
    texcoord.y += RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET * BUFFER_RCP_HEIGHT;
#else
    texcoord.y += RESHADE_DEPTH_INPUT_Y_OFFSET / 2.000000001;
#endif
    float depth = ReShade_DepthBufferTex.SampleLevel(CRCGI_SS_LINEAR, texcoord, 0).x * RESHADE_DEPTH_MULTIPLIER;
#if RESHADE_DEPTH_INPUT_IS_LOGARITHMIC
    const float C = 0.01;
    depth = (exp(depth * log(C + 1.0)) - 1.0) / C;
#endif
#if RESHADE_DEPTH_INPUT_IS_REVERSED
    depth = 1.0 - depth;
#endif
    const float N = 1.0;
    depth /= RESHADE_DEPTH_LINEARIZATION_FAR_PLANE - depth * (RESHADE_DEPTH_LINEARIZATION_FAR_PLANE - N);
    return depth;
}

// Register of every effect texture (the manifest's Register).
''' + '\n'.join(r for r in regs if r) + '\n'


def kernel(p, model):
    """The compute wrapper of one pass: the pass's function once per texel of its render targets."""
    void_ps = re.search(r'^\s*void\s+%s\(' % p.ps, model['src'], re.M) or len(p.outputs) > 1 or p.ps.startswith('PS_ProbeTable')
    if p.name == 'SkyMap':
        void_ps = False                     # its second output is the fused sky tint (CRCGI_FUSE_SKY), written below
    shape = '[numthreads(CRCGI_GROUP_X, CRCGI_GROUP_Y, 1)]' if p.name in ROW_GROUP_PASSES else '[numthreads(8, 8, 1)]'
    lines = [shape, 'void CS_%s(uint3 id : SV_DispatchThreadID)' % p.name, '{']
    if p.name == 'Prep':
        lines[1] = PREP_SIGNATURE
        lines += PREP_PROLOGUE
    if p.name == 'GeoFull':
        lines[1] = ('void CS_GeoFull(uint3 id : SV_DispatchThreadID, uint3 gtid : SV_GroupThreadID, '
                    'uint3 gid : SV_GroupID, uint gi : SV_GroupIndex)')
        lines += GEO_LOAD
    filter_kernel_prologue(p.name, lines)
    if p.name == 'DepthPyramid':
        return PYRAMID_KERNEL
    if p.name == 'Edges':
        return edges_kernel()
    if p.name == 'Cascade0':
        return shared_cascade_kernel(0, CASCADE_ZERO_KERNEL)
    lines += ['    uint w, h;', '    CRCGI_Out0.GetDimensions(w, h);', '    if (id.x >= w || id.y >= h)', '        return;',
             '    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);', '    float2 uv = pos.xy / float2(w, h);',
             '    CRCGI_Discarded = false;']
    if p.name.startswith('Cascade'):
        lines[-2] = '    float2 uv = pos.xy / CASC_SIZE;'
    if void_ps:
        outputs = p.outputs
        atrous_last = p.name in {'Atrous0', 'Atrous1', 'Atrous2', 'Atrous3'}
        if atrous_last:
            outputs = p.outputs[:1]         # the pass's own target; Den (Out1) below
        for i, (tex, c) in enumerate(outputs):
            lines += cond_wrap(c, ['    float4 o%d = float4(0, 0, 0, 0);' % i])
        call = ['    %s(pos, uv' % p.ps]
        for i, (tex, c) in enumerate(outputs):
            call += cond_wrap(c, ['        , o%d' % i])
        call.append('    );')
        lines += call
        lines += ['    if (CRCGI_Discarded)', '        return;']
        for i, (tex, c) in enumerate(outputs):
            lines += cond_wrap(c, ['    CRCGI_Out%d[id.xy] = o%d;' % (i, i)])
        if atrous_last:
            # The last pass that runs shapes what is shown (ShapeGI, as PS_Atrous4) into Den itself: no copy pass.
            lines += ['    if (DenoiseIterations == %d)' % (int(p.name[-1]) + 1),
                      '        CRCGI_Out1[id.xy] = float4(ShapeGI(InterpolateLight(o0.rgb, uv, %s, 2), uv), tex2Dlod(sLuma, float4(uv, 0, 0)).r);' % '{0}_T, {0}_S'.format({'0': 'sTALin', '1': 'sDenTmp', '2': 'sDenTmp2', '3': 'sDenTmp'}[p.name[-1]])]
    else:
        if p.name == 'SkyMap':
            lines += ['#if CRCGI_FUSE_SKY', '    if (all(id.xy == 0))', '        CRCGI_Out1[uint2(0, 0)] = PS_Sky(pos, float2(0.5, 0.5));   // the 1 x 1 sky tint',
                      '#endif']
        lines += ['    float4 o0 = %s(pos, uv);' % p.ps, '    if (CRCGI_Discarded)', '        return;', '    CRCGI_Out0[id.xy] = o0;']
    lines.append('}')
    body = '\n'.join(lines) + '\n'
    if p.name.startswith('Cascade'):
        return shared_cascade_kernel(int(p.name[-1]), body)
    return body


def cond_wrap(c, body):
    if c is None:
        return body
    return ['#if %s' % c] + body + ['#endif']


def compute_passes(model):
    """Kernels in dispatch order, with conditions and output bindings."""
    out = []
    for p in model['passes']:
        if p.name in FX_ONLY_PASSES or p.name in DROPPED_PASSES:
            continue
        if p.name == 'TM':
            continue                                        # worked out inside the screen statistics (CS_LumStats)
        if p.name == 'LumStats':
            p.outputs.append((PREFIX + 'TM', None))
        if p.name == 'Pyr1':
            fused = Pass('DepthPyramid', PYRAMID_CONDITION)
            fused.ps = 'PS_Pyr1'
            fused.outputs = [(PREFIX + name, None) for name in ('Pyr1', 'Pyr2', 'Pyr3')]
            fused.runtime_condition = GI_ON
            out.append(fused)
        if p.name in {'Pyr1', 'Pyr2', 'Pyr3'}:
            p.cond = '!(' + PYRAMID_CONDITION + ')'
        if p.name == 'Cascade0':
            p.outputs.extend([(PREFIX + 'P0A', 'CRCGI_FUSE_PROBE0'), (PREFIX + 'P0B', 'CRCGI_FUSE_PROBE0')])
        if p.name == 'ProbeAvg0':
            p.cond = '!CRCGI_FUSE_PROBE0'
        if p.name == 'SkyMap':
            p.outputs.append((PREFIX + 'SkyA', 'CRCGI_FUSE_SKY'))
        if p.name == 'Sky':
            p.cond = '!CRCGI_FUSE_SKY'
        # Module fuses (see GI_ON): what each pass needs to be dispatched at all.
        if p.name == 'GeoFull':
            # Prep reads its normals (it runs right after the camera motion), the occlusion and the upsample its normals and thin marks.
            p.runtime_condition = GEOMETRY_ON
        if p.name == 'Edges':
            # The silhouettes of the edge anti-aliasing, and the tiles that have any.
            p.runtime_condition = '(CRCGI_EDGE_AA && EdgeAA && DebugView == 0 && OcclusionDebugView == 0 && ShaderDebugView == 0)'
            p.outputs.append((PREFIX + 'EdgeTiles', EDGE_TILE_CONDITION))
        if p.name in GI_PASSES:
            p.runtime_condition = GI_ON
        if p.name in GEOMETRY_PASSES:
            p.runtime_condition = GEOMETRY_ON
        if p.name in {'Sky', 'SkyMap'}:
            p.runtime_condition = 'ProcessSkyColor != 0 && %s' % GI_ON
        if p.name.startswith('ProbeTable') or p.name.startswith('Cascade'):
            p.runtime_condition = GI_ON
        if p.name == 'LumStats':
            # The screen statistics, and the tonemapper state for the conversion (which needs it with the GI and the occlusion off).
            p.runtime_condition = '%s || ConvertTonemapper != 0' % GEOMETRY_ON
        if p.name in {'Pyr1', 'Pyr2', 'Pyr3', 'DepthPyramid'}:
            p.runtime_condition = GI_ON
        if p.name == 'MBMap':
            p.runtime_condition = 'Multibounce != 0 && MultibounceAmount > 0 && %s' % GI_ON
        if p.name == 'Canvas':
            p.runtime_condition = '((OffscreenCanvas != 0 && OffscreenCanvas != 3) || (ShaderDebugView == 8 && OffscreenCanvas != 3)) && %s' % GI_ON
        if p.name in {'CamPose', 'Cube'}:
            p.runtime_condition = 'OffscreenCanvas == 3 && %s' % GI_ON
        if p.name == 'SkyMap':
            p.runtime_condition = 'ProcessSkyColor != 0 && SkyMapOn != 0 && %s' % GI_ON
        if p.name in {'Atrous0', 'Atrous1', 'Atrous2', 'Atrous3'}:
            # A pass beyond Denoise Iterations is not dispatched; the last one that runs also writes the shaped result (Den).
            p.runtime_condition = 'DenoiseIterations > %s && %s' % (p.name[-1], GI_ON)
            p.outputs.append((PREFIX + 'Den', None))
        if p.name == 'Atrous4':
            # The fifth pass, or with no denoise at all the shaping of the accumulated light; otherwise the last pass above wrote Den.
            p.runtime_condition = '(DenoiseIterations == 0 || DenoiseIterations >= 5) && %s' % GI_ON
        if p.name in {'ContactTiles', 'ContactFlat', 'Contact', 'ContactTemporal', 'ContactBH', 'ContactBV'}:
            p.runtime_condition = OCCLUSION_ON
        if p.name == 'ContactBH':
            p.runtime_condition = 'OcclusionBlur > 0 && %s' % OCCLUSION_ON
        if p.name in {'CamSamples', 'CamMotion'}:
            # The camera's motion (cut, speed, the TAA jitter, still-camera damping) is read by the GI and the occlusion; the full fit
            # of the field of view runs inside only while something reads it (CamNeeded).
            p.runtime_condition = GEOMETRY_ON
        out.append(p)
    resolve = Pass('Resolve', None)
    resolve.ps = 'PS_Resolve'
    resolve.outputs = [(DEN_OUT, None)]
    # With the GI and the occlusion both off the effect composites nothing from it (the tonemapper conversion alone).
    resolve.runtime_condition = '%s && !%s' % (GEOMETRY_ON, DEBUG_ACTIVE)
    out.append(resolve)
    # While a debug view is on, its own kernel writes the output instead: the views read most buffers of the pipeline, and inside
    # Resolve their registers would cost every frame.
    debug = Pass('Debug', None)
    debug.ps = 'PS_Debug'
    debug.outputs = [(DEN_OUT, None)]
    debug.runtime_condition = DEBUG_ACTIVE
    out.append(debug)
    return out


# ----------------------------------------------------------------------------------------------------------------------------------
# Manifest
# ----------------------------------------------------------------------------------------------------------------------------------

def tunables(src):
    """(name, default, comment) of the effect's editable preprocessor definitions."""
    out = []
    for m in re.finditer(r'#ifndef (CRCGI_\w+)\n\s*#define \1 (\S+)\s*(?://\s*(.*))?', src):
        out.append((m.group(1), m.group(2), m.group(3) or ''))
    return out


def kernel_reads(hlsl, passes, textures):
    """Pass name -> the textures its kernel may read: every texture named (directly or through its sampler's '#define sX_T
    TEXTURE') anywhere in the kernel's function and everything it uses, over all #if branches. Token pasting ('sPT0##KIND',
    'PS_ProbeTable##L') counts every name with the pasted prefix, and a function made by a macro invoked with its name
    ('CRCGI_PT_FETCH(FetchPTG, G)') counts as that macro. Over-counting only costs the add-on a missed overlap (Group
    Independent Passes); a texture left out would be read as a dummy, so the lists are checked against the compiled kernels
    (tests/GLKernelCheck --check-reads)."""
    conds = Conditions(hlsl)
    chunks = top_level_chunks(hlsl, conds)

    def pasted_prefixes(body):
        # 'name##' where name is not one of the macro's own parameters (those are replaced before pasting)
        params = set()
        for m in re.finditer(r'#define\s+\w+\(([^)]*)\)', body):
            params.update(x.strip() for x in m.group(1).split(','))
        # (and not register letters: 'register(s##n)')
        return {pre for pre in re.findall(r'\b(\w+)##', body) if pre not in params and len(pre) >= 3}
    # Function names made by token pasting: the macro that makes them.
    pasted_defs = []                                   # (prefix, chunk name)
    for name, spans in chunks.items():
        for a, b, _ in spans:
            for pre in pasted_prefixes(hlsl[a:b]):
                pasted_defs.append((pre, name))
    # Functions made by a macro invoked at the top level with their name as an argument ('CRCGI_PT_FETCH(FetchPTG, G)').
    made_by = {}                                       # identifier -> [(macro, every identifier of the invocation)]
    for m in re.finditer(r'^(\w+)\(([^()\n]*)\)\s*;?\s*$', hlsl, re.M):
        if m.group(1) in chunks:
            args = IDENT.findall(m.group(2))
            body = '\n'.join(hlsl[a:b] for a, b, _ in chunks[m.group(1)])
            head = re.search(r'#define\s+%s\(([^)]*)\)' % m.group(1), body)
            if not head:
                continue
            for param, value in zip(head.group(1).split(','), m.group(2).split(',')):
                if re.search(r'\b(?:void|float[234]?|int[234]?|uint|bool)\s+%s\s*\(' % param.strip(), body):
                    made_by.setdefault(value.strip(), []).append((m.group(1), args))
    sampler_of = {}                                    # sampler or texture identifier -> manifest texture
    for m in re.finditer(r'^#define (\w+)_T (\w+)\s*$', hlsl, re.M):
        if m.group(2) in textures:
            sampler_of[m.group(1)] = m.group(2)
    for name in textures:
        sampler_of[name] = name
    out = {}
    for p in passes:
        idents, prefixes = set(), set()
        todo = ['CS_' + p.name]
        while todo:
            ident = todo.pop()
            if ident in idents:
                continue
            idents.add(ident)
            bodies = [re.sub(r'//[^\n]*', '', hlsl[a:b]) for a, b, _ in chunks.get(ident, [])]
            if ident not in chunks:
                bodies += [hlsl[a:b] for pre, c in pasted_defs if ident.startswith(pre) for a, b, _ in chunks[c]]
                for macro, args in made_by.get(ident, ()):
                    todo.append(macro)
                    todo.extend(args)
            for body in bodies:
                todo.extend(i for i in IDENT.findall(body) if i not in idents)
                prefixes.update(pasted_prefixes(body))
        reads = {tex for ident, tex in sampler_of.items() if ident in idents or any(ident.startswith(pre) for pre in prefixes)}
        out[p.name] = sorted(reads - {tex for tex, _ in p.outputs}, key=lambda n: textures[n].register)
    return out


def manifest(model, passes, src, hlsl):
    textures = model['textures']
    reads = kernel_reads(hlsl, passes, textures)
    L = []
    L.append('; CRCGI v5.0: compute offload manifest. Generated by tools/compute-port/port.py from its source; edit the source,')
    L.append('; not this file. Format: Docs/integration.md.')
    L.append('')
    L.append('[Shader]')
    L.append('TargetFX = %s' % FX_NAME)
    L.append('Technique = %s' % TECHNIQUE)
    L.append('ComputeFile = CRCGI_Compute.hlsl')
    L.append('EnableMacro = CRCGI_ADDON_COMPUTE')
    L.append('Version = 5.0.0')
    L.append('')
    L.append('; Read from ReShade on every reload; the value after = is the default when ReShade does not define it (the effect\'s own).')
    L.append('[Preprocessor]')
    for n, v, _ in tunables(src):
        L.append('%s = %s' % (n, v))
    L.append('BUFFER_COLOR_SPACE = 1')
    for n, v in RESHADE_DEPTH:
        L.append('%s = %s' % (n, v))
    L.append('')
    L.append('; Integer macros of the effect, for the sizes below (C preprocessor arithmetic).')
    L.append('[Derived]')
    for n, e in DERIVED:
        L.append('%s = %s' % (n, e))
    L.append('')
    L.append('; The effect\'s uniforms, in register(b1) order.')
    L.append('[ConstantBuffer]')
    for u in cbuffer_order(model['uniforms']):
        if u['name'] == 'framecount':
            continue
        L.append('%s = %s' % (u['name'], u['type']))
    L.append('')
    L.append('[UniformDefaults]')
    for u in model['uniforms']:
        value = u['default']
        if value is None:
            continue
        value = re.sub(r'^float[234]\((.*)\)$', r'\1', value)
        value = {'true': '1', 'false': '0'}.get(value, value)
        L.append('%s = %s' % (u['name'], value))
    L.append('')
    for t in sorted(textures.values(), key=lambda x: x.register):
        L.append('[Texture.%s]' % t.name)
        L.append('Register = %d' % t.register)
        L.append('Width = %s' % t.expr('Width', '1'))
        L.append('Height = %s' % t.expr('Height', '1'))
        L.append('Format = %s' % t.expr('Format', 'RGBA8'))
        mips = t.expr('MipLevels', '1')
        partner = t.history_of or HISTORY.get(t.name)       # a swapped pair has the levels either of its names declares
        if partner and mips == '1':
            mips = textures[partner].expr('MipLevels', '1')
        if mips != '1':
            L.append('MipLevels = %s' % mips)
        c = t.condition()
        if t.history_of:
            c = textures[t.history_of].condition()
            L.append('HistoryOf = %s' % t.history_of)
        if c:
            L.append('Condition = %s' % c)
        if t.semantic:
            L.append('Semantic = %s' % t.semantic)
        L.append('')
    for p in passes:
        L.append('[Pass.%s]' % p.name)
        L.append('Kernel = CS_%s' % p.name)
        if p.name in ('LumStats', 'CamMotion', 'CamPose'):
            L.append('DispatchX = 1')
            L.append('DispatchY = 1')
        else:
            t0 = textures[p.outputs[0][0]]
            for axis, dim in (('X', 'Width'), ('Y', 'Height')):
                size = t0.expr(dim, '1')
                groups = '((%s) + 7) / 8' % size
                if p.name in ROW_GROUP_PASSES:
                    groups = ('((%s) + 15) / 16' if axis == 'X' else '((%s) + 3) / 4') % size
                    groups = 'CRCGI_ROW_GROUPS ? %s : ((%s) + 7) / 8' % (groups, size)
                if p.name.startswith('Cascade') and int(p.name[-1]) >= 2:
                    tile = str(2 << int(p.name[-1]))
                    groups = 'CRCGI_SHARE_PROBE_DATA && %s <= 32 ? (%s) / %s : (%s)' % (tile, size, tile, groups)
                L.append('Dispatch%s = %s' % (axis, groups))
        L.append('DispatchZ = 1')
        L.append('SRVs = %s' % (', '.join(reads[p.name]) if reads[p.name] else '-'))
        for i, (tex, c) in enumerate(p.outputs):
            L.append('UAV%d = %s' % (i, tex))
            if c:
                L.append('UAV%d.Condition = %s' % (i, c))
        if p.cond:
            L.append('Condition = %s' % p.cond)
        if getattr(p, 'runtime_condition', None):
            L.append('Condition = %s' % p.runtime_condition)
        L.append('')
    return '\n'.join(L)


# ----------------------------------------------------------------------------------------------------------------------------------
# Thin effect
# ----------------------------------------------------------------------------------------------------------------------------------

def top_level_chunks(text, conds):
    """name -> [(start, end, condition)] for functions, top-level static consts and #defines."""
    chunks = {}
    for name, spans in function_spans(text).items():
        for a, b in spans:
            sig_line = line_of(text, re.compile(r'\b%s\s*\(' % name).search(text, a).start())
            chunks.setdefault(name, []).append((a, b, conds.at_line[sig_line]))
    for m in re.finditer(r'^static const [\w]+\s+(\w+)', text, re.M):
        end = m.end()
        depth = 0
        while not (text[end] == ';' and depth == 0):
            if text[end] in '({':
                depth += 1
            elif text[end] in ')}':
                depth -= 1
            end += 1
        end = text.index('\n', end) + 1
        chunks.setdefault(m.group(1), []).append((m.start(), end, conds.at_line[line_of(text, m.start())]))
    for m in re.finditer(r'^[ \t]*#define\s+(\w+)', text, re.M):
        end = m.end()
        while True:
            nl = text.index('\n', end)
            if text[nl - 1] == '\\':
                end = nl + 1
                continue
            end = nl + 1
            break
        chunks.setdefault(m.group(1), []).append((m.start(), end, conds.at_line[line_of(text, m.start())]))
    return chunks


def closure(text, chunks, roots, stop):
    need = set()
    todo = list(roots)
    while todo:
        n = todo.pop()
        if n in need or n in stop or n not in chunks:
            continue
        need.add(n)
        for a, b, _ in chunks[n]:
            for ident in IDENT.findall(re.sub(r'//[^\n]*', '', text[a:b])):
                if ident not in need and ident in chunks:
                    todo.append(ident)
    return need


def thin_fx(src, model, composite_text):
    conds = model['conds']
    chunks = top_level_chunks(src, conds)
    tun = tunables(src)
    tun_names = {n for n, _, _ in tun} | {'BUFFER_COLOR_SPACE'}

    edge = re.search(r'#if CRCGI_EDGE_AA\n// -{76}\n// Edge anti-aliasing \(morphological.*?\n#endif\n', src, re.S).group(0)

    comp = composite_text
    comp_body_start = comp.index('{') + 1
    tail = comp[comp.index('    if (centerDepth >= SkyDepthThreshold)   // sky: no GI'):comp.rindex('}')]
    tail = tail.replace('return float4(', 'return _keep + float4(')
    used_in_new = set()

    new_comp = (
        '// ----------------------------------------------------------------------------\n'
        '// Composite. The add-on\'s kernels computed the GI and the occlusion for every pixel (CRCGI_DEN_OUT: rgb = GI, a = the occlusion\'s\n'
        '// darkening factor) and the debug views (the same output); this blends it into the picture. Excluded UI\n'
        '// (CRCGI_UIMASK) is left as it is. Until the add-on has run (CRCGI_STATUS) the picture passes through unchanged.\n'
        '// ----------------------------------------------------------------------------\n'
        'float4 PS_Composite(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target\n'
        '{\n'
        '    float _keep = @@KEEP@@;\n'
        '    float4 bb = tex2Dlod(ReShade::BackBuffer, float4(uv, 0, 0));\n'
        '    if (tex2Dlod(sStatus, float4(0.5, 0.5, 0, 0)).r < 0.5 || tex2Dlod(sUIMask, float4(uv, 0, 0)).r > 0.5)\n'
        '        return bb + _keep;\n'
        '    if (DebugView > 0 || OcclusionDebugView > 0 || ShaderDebugView > 0 || CascadeDebugLevel > 0 || CascadeDebugMode == 2)\n'
        '        return float4(tex2Dlod(sDenOut, float4(uv, 0, 0)).rgb, 1.0) + _keep;\n'
        '\n'
        '    float3 raw = BackBufferWork(uv);\n'
        '    float3 original = raw;\n'
        '    if (ConvertTonemapper && !SignalIsHDR())\n'
        '        original = ConvertTone(raw);\n'
        '    float centerDepth = GetLinearDepth(uv);\n'
        '    // A module that is off was not computed (its passes were not dispatched): its part of CRCGI_DEN_OUT is stale.\n'
        '    float4 den = (GIOn() || OcclusionOn()) ? tex2Dlod(sDenOut, float4(uv, 0, 0)) : float4(0, 0, 0, 1);\n'
        '    float3 gi = GIOn() ? den.rgb : float3(0, 0, 0);\n'
        '    float contactF = OcclusionOn() ? den.a : 1.0;\n'
        '\n' + tail + '}\n')

    # Edge AA: the weights pass keeps excluded UI out too.
    edge = edge.replace('float4 PS_EdgeAABlend(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target\n{\n',
                        'float4 PS_EdgeAABlend(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target\n{\n'
                        '    if (tex2Dlod(sUIMask, float4(uv, 0, 0)).r > 0.5)\n'
                        '        discard;                                   // excluded UI is never blended\n', 1)
    if 'sUIMask' not in edge:
        fail('edge AA blend signature changed')
    # No depth: the Edges kernel wrote no silhouettes, so every edge tile is empty and the blend skips it (the thin effect has no
    # screen statistics to test the depth with).
    edge = replace_once(edge, '    if (!EdgeAAOn() || !SceneHasDepth())\n', '    if (!EdgeAAOn())\n')

    roots = set(IDENT.findall(new_comp)) | set(IDENT.findall(edge)) | {'GBView', 'DbgView'}
    need = closure(src, chunks, roots, stop=tun_names | {'PS_Composite', 'PS_EdgeAABlend', 'EdgeTopArea', 'EdgeLeftArea', 'EdgeRun', 'EdgeTurn',
                                                         'EdgeLineH', 'EdgeArea', 'ShaderDebugView'})
    need -= {'GBView', 'DbgView'}       # written once with the UI below
    edge_names = {'EdgeRun', 'EdgeTurn', 'EdgeLineH', 'EdgeArea', 'EdgeTopArea', 'EdgeLeftArea', 'PS_EdgeAABlend'}
    for n in list(need):
        for a, b, _ in chunks[n]:
            if src[a:b] in edge:
                need.discard(n)
    pieces = []
    for n in need:
        for a, b, c in chunks[n]:
            pieces.append((a, b, c))
    pieces.sort()
    body = []
    for a, b, c in pieces:
        text = src[a:b].rstrip('\n') + '\n'
        if c is not None and not text.lstrip().startswith('#'):
            text = '#if %s\n%s#endif\n' % (c, text)
        elif c is not None:
            text = '#if %s\n%s#endif\n' % (c, text)
        body.append(text)
    # uniforms: all of them (the UI), and the anchor for those the effect itself does not read
    uni = parse_uniforms(src)
    ui_start = src.rfind('// ============================================================================\n// SECTION: Setup')
    ui_text = src[ui_start:uni[-1]['end']] + '\n'
    for view in ('DbgView', 'GBView'):
        at = chunks[view][0]
        ui_text += '\n' + src[at[0]:at[1]] + '\n'

    code_so_far = '\n'.join(body) + new_comp + edge
    unused = []
    for u in uni:
        if u['name'] == 'framecount':
            continue
        if not re.search(r'\b%s\b' % u['name'], code_so_far):
            unused.append(u)
    keep_terms = []
    for u in unused:
        ty = u['type']
        if ty == 'bool':
            keep_terms.append('float(%s)' % u['name'])
        elif ty in ('float', 'int', 'uint'):
            keep_terms.append('float(%s)' % u['name'])
        elif ty in ('float2', 'float3', 'float4'):
            keep_terms.append('%s.x' % u['name'])
        else:
            fail('uniform %s: type %s in the anchor' % (u['name'], ty))
    keep = '0.0 * (' + ('\n                       + '.join(
        ' + '.join(keep_terms[i:i + 4]) for i in range(0, len(keep_terms), 4))) + ')'
    new_comp = new_comp.replace('@@KEEP@@', keep)

    tun_block = src[src.index('#ifndef CRCGI_RESOLUTION_DIVISOR'):src.index('#define RC_HALF_W')].rstrip() + '\n'

    fx = []
    fx.append('#ifndef CRCGI_ADDON_COMPUTE\n'
              '    #error "This CRCGI_Compute.fx is the compute build: it needs the CRCGI v5.0 Compute Offload add-on (DirectX 11, DirectX 12, Vulkan or OpenGL 4.3+; DirectX 8, 9 and 10 games through DXVK). Without the add-on use the pixel-shader build, CRCGI_Pixel.fx."\n'
              '#endif\n\n')
    fx.append('#include "ReShade.fxh"\n\n')
    fx.append('// ----------------------------------------------------------------------------\n'
              '// Preprocessor tunables (ReShade\'s "Preprocessor definitions"). The add-on reads them on every reload, recompiles its kernels\n'
              '// and resizes its textures to match.\n'
              '// ----------------------------------------------------------------------------\n\n')
    fx.append(tun_block + '\n')
    fx.append('uniform int framecount < source = "framecount"; >;   // read by the add-on for the kernels\' frame count\n\n')
    fx.append(format_ui(ui_text) + '\n')
    fx.append(
        '// ----------------------------------------------------------------------------\n'
        '// Textures the add-on binds (its compute passes write them)\n'
        '// ----------------------------------------------------------------------------\n'
        'texture2D texDenOut : CRCGI_DEN_OUT;        // full resolution: rgb = GI, a = the occlusion\'s darkening factor\n'
        'sampler2D sDenOut { Texture = texDenOut; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };\n'
        'texture2D texUIMask : CRCGI_UIMASK;         // full resolution: 1 where excluded UI was drawn\n'
        'sampler2D sUIMask { Texture = texUIMask; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };\n'
        'texture2D texStatus : CRCGI_STATUS;         // 1 x 1: r = 1 once the add-on has run this effect\'s compute passes\n'
        'sampler2D sStatus { Texture = texStatus; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };\n'
        'texture2D texTMState : CRCGI_TM;            // 1 x 1: the tonemapper conversion state (Convert Tonemapper)\n'
        'sampler2D sTM { Texture = texTMState; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };\n'
        'texture2D CRCGIV50_Lum : CRCGI_LUM; // depth orientation readback\n'
        '#if CRCGI_EDGE_AA\n'
        'texture2D texEdges : CRCGI_EDGES;           // full resolution: rg = depth silhouettes (top, left)\n'
        'sampler2D sEdges { Texture = texEdges; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };\n'
        + EDGE_TILE_TEXTURE +
        '#endif\n\n')
    fx.append('// ----------------------------------------------------------------------------\n'
              '// Helpers of the composite\n'
              '// ----------------------------------------------------------------------------\n\n')
    fx.append('\n'.join(body) + '\n')
    fx.append(tile_edge_blend(edge) + '\n')
    fx.append(new_comp + '\n')
    # The definitions this effect was compiled with, as technique annotations: the add-on compares them with the values it builds the
    # kernels and textures with and stops with an error on any difference (Docs/integration.md > Definition check).
    reported = [n for n, _, _ in tun] + [n for n, _ in RESHADE_DEPTH]
    width = max(len(n) for n in reported)
    def_lines = ''.join('    def_%s = %s;\n' % (n.ljust(width), n) for n in reported)
    fx.append(
        ('technique %s <\n' % TECHNIQUE) +
        '    ui_label = "CRCGI v5.0 (compute)";\n'
        '    ui_tooltip = "Compensated Radiance Cascade Global Illumination, computed by the CRCGI Compute Offload add-on (DirectX 11, DirectX 12,\\n"\n'
        '                 "Vulkan or OpenGL 4.3+). This effect holds the settings and blends the result into the picture.";\n'
        '    // the definitions the effect compiled with, checked by the add-on against its kernels (a difference stops the add-on)\n'
        + def_lines +
        '>\n'
        '{\n'
        '    pass Composite     { VertexShader = PostProcessVS; PixelShader = PS_Composite; }\n'
        '#if CRCGI_EDGE_AA\n'
        '    pass EdgeAABlend   { VertexShader = PostProcessVS; PixelShader = PS_EdgeAABlend; }   // last: after everything is composited\n'
        '#endif\n'
        '}\n')
    return ''.join(fx)


def pixel_fx(src):
    """The pixel-shader build: the source itself, with its menu levels and the release header and technique."""
    t = re.sub(r'\A/\*.*?\*/\n+', '', src, count=1, flags=re.S)     # the source keeps no file header either
    technique = ('technique CRCGI <\n'
                 '    ui_label = "CRCGI v5.0";\n'
                 '    ui_tooltip = "Compensated Radiance Cascade Global Illumination: screen-space GI, multibounce and contact / overhang\\n"\n'
                 '                 "occlusion (CTAO). Pixel-shader build, no add-on needed.";\n'
                 '>\n')
    t, n = re.subn(r'technique CRCGI <\n.*?\n>\n', lambda m: technique, t, count=1, flags=re.S)
    if n != 1:
        fail('pixel build: technique not found')
    t = derive_coordinates(split_camera_fit(t))
    # The runtime switch of the compute add-on as a definition of its own.
    t = replace_once(t, """#ifndef CRCGI_COMPUTE_KERNEL
    #define CRCGI_OptimizationFlags 0u
#endif
""", """#define CRCGI_OptimizationFlags uint(CRCGI_GI_CHECKERBOARD)
""")
    t = replace_once(t, """#ifndef CRCGI_OCCLUSION_DIVISOR
""", """#ifndef CRCGI_GI_CHECKERBOARD
    #define CRCGI_GI_CHECKERBOARD 1      // 1 (default) = the far cascades trace half of their probes per frame, in a checkerboard; 0 = all of them
#endif

#ifndef CRCGI_OCCLUSION_DIVISOR
""")
    # Layer attenuation uses an add-on capture unavailable to the pixel effect.
    t = re.sub(r'^uniform float FogDimsLighting <.*?^> = [^;]+;\n', '', t, flags=re.M | re.S)
    t = re.sub(r'^uniform bool FogVeilFallback <.*?^> = [^;]+;\n', '', t, flags=re.M | re.S)
    return format_ui(t)


def check_addon_defaults(src):
    """The source's #define defaults are the only place a default is set. The add-on's Optimization Helper lists the compiled switches
    with an on/off default of their own (its Defaults button): they must agree, or the generator stops."""
    defaults = {n: v for n, v, _ in tunables(src)}
    ui = read(os.path.join(REPO, 'addon', 'UI', 'TabOptimization.cpp'))
    seen = 0
    for name, on in re.findall(r'\{ "(CRCGI_\w+)", "[^"]*", "(?:[^"\\]|\\.)*", (true|false) \}', ui):
        seen += 1
        if name not in defaults:
            fail('addon/UI/TabOptimization.cpp lists %s, which the source does not define' % name)
        if (defaults[name] != '0') != (on == 'true'):
            fail('addon/UI/TabOptimization.cpp: %s defaults to %s, the source to %s' % (name, on, defaults[name]))
    if seen == 0:
        fail('addon/UI/TabOptimization.cpp: no compiled switches found (the list changed form)')


def main():
    src = load_source()
    check_addon_defaults(src)
    model = build_model(src)
    model['src'] = src

    # Registers: effect textures from t3 in declaration order, then the add-on's own outputs.
    order = []
    for m in re.finditer(r'\b(%s\w+)' % PREFIX, src):
        if m.group(1) in model['textures'] and m.group(1) not in order:
            order.append(m.group(1))
    for name in model['textures']:
        if name not in order:
            order.append(name)
    result = Texture(DEN_OUT)
    result.variants.append((None, {'Width': 'BUFFER_WIDTH', 'Height': 'BUFFER_HEIGHT', 'Format': 'RGBA16F'}))
    result.semantic = 'CRCGI_DEN_OUT'
    model['textures'][DEN_OUT] = result
    order.append(DEN_OUT)
    edge_tiles = Texture(PREFIX + 'EdgeTiles')
    edge_tiles.variants.append((EDGE_TILE_CONDITION, {'Width': '(BUFFER_WIDTH + 7) / 8', 'Height': '(BUFFER_HEIGHT + 7) / 8', 'Format': 'R8'}))
    edge_tiles.semantic = 'CRCGI_EDGE_TILES'
    model['textures'][edge_tiles.name] = edge_tiles
    order.append(edge_tiles.name)
    for i, name in enumerate(order):
        model['textures'][name].register = FIRST_TEXTURE_REGISTER + i
    if FIRST_TEXTURE_REGISTER + len(order) > 128:
        fail('more than 128 shader resources')
    model['textures'][PREFIX + 'Lum'].semantic = 'CRCGI_LUM'
    model['textures'][PREFIX + 'TM'].semantic = 'CRCGI_TM'
    model['textures'][PREFIX + 'Edges'].semantic = 'CRCGI_EDGES'

    hlsl, composite_text = compute_source(src, model)
    passes = compute_passes(model)
    kernels = []
    for p in passes:
        if p.name == 'LumStats':
            kernels.append(LUMSTATS_KERNEL)
            continue
        if p.name == 'CamMotion':
            kernels.append(CAMMOTION_KERNEL)
            continue
        if p.name == 'CamPose':
            kernels.append(cond_wrap(p.cond, [CAMPOSE_KERNEL]) if p.cond else CAMPOSE_KERNEL)
            continue
        if len(p.outputs) > MAX_OUTPUTS:
            fail('pass %s: %d outputs' % (p.name, len(p.outputs)))
        kernels.append(cond_wrap(p.cond, [kernel(p, model)]) if p.cond else kernel(p, model))
    hlsl = hlsl.replace('@@PRELUDE@@', prelude(model))
    hlsl = hlsl.lstrip('\n').rstrip() + '\n\n' + GROUP_SUM + '\n' + \
        '// ----------------------------------------------------------------------------\n' \
        '// Kernels, in the order the manifest runs them\n' \
        '// ----------------------------------------------------------------------------\n' + \
        '\n'.join(k if isinstance(k, str) else '\n'.join(k) for k in kernels)
    hlsl = re.sub(r'\n{3,}', '\n\n', hlsl)

    ini = manifest(model, passes, src, hlsl)
    fx = thin_fx(src, model, composite_text)
    fx = re.sub(r'\n{3,}', '\n\n', fx)

    write(os.path.join(REPO, 'Compute Shader', 'CRCGI_Compute.hlsl'), hlsl)
    write(os.path.join(REPO, 'Compute Shader', 'CRCGI_Compute.compute.ini'), ini + '\n')
    write(os.path.join(REPO, 'Compute Shader', FX_NAME), fx)
    from pixel_modules import emit_pixel
    emit_pixel(os.path.join(REPO, 'Pixel Shaders'), PIXEL_FX_NAME, pixel_fx(src))
    print('kernels %d, textures %d, settings %d' % (len(passes), len(model['textures']), len(model['uniforms']) - 1))


if __name__ == '__main__':
    main()

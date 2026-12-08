#!/usr/bin/env python3
"""Builds CRCGI v3 from its source.

    python3 tools/compute-port/port_v3.py            (from the repository root)

Reads:
    tools/compute-port/source/CRCGI_v3.source.fx   the whole effect as one ReShade FX file (every pass as a pixel shader)

Writes:
    Pixel Shaders/CRCGI_v3.fx              the whole effect as pixel shaders, with its menu levels (runs without the add-on)
    Compute Shader/CRCGI_v3.hlsl           every pass except the composite and the edge AA, as compute kernels
    Compute Shader/CRCGI_v3.compute.ini    the manifest the add-on runs them from
    Compute Shader/CRCGI_v3.fx             the thin effect: settings, composite and edge AA

The source is where the rendering is changed. The port from it is mechanical: a kernel runs a pass's own code once per texel of its
render target(s), at the same texel centre, and stores what the pass returned. The changes on the way:
  - tex2Dlod(s, c) becomes Texture.SampleLevel(state, c.xy, c.w) with the sampler's filter. The source samples with explicit levels
    only, so a kernel reads exactly what the pass read.
  - The two helpers that took samplers as parameters are specialised per call (no texture objects as function arguments).
  - discard becomes "write nothing", which is what discard did to a render target.
  - Frame history uses texture pairs (HistoryOf in the manifest) that the add-on swaps instead of copying.
  - Resolve runs the full-resolution upsample, the Shadow resolve or the requested debug view. The effect composites the output.
  - Screen Statistics (LumStats) and the automatic field of view's fit (CamMotion), 144-point loops in one pixel, are spread over
    144 threads with a reduction.
  - Excluded UI (CRCGI_UIMASK, from the add-on) can be kept from emitting light: the light pickup and luminance pyramid read black
    there and the sky and brightness statistics skip it. With nothing excluded the mask is empty and nothing changes.
  - Kernel-level speed changes, each behind its own preprocessor switch where it changes how the work runs (optimize.py,
    fused_passes.py, filter_tiling.py, probe_sharing.py, cascade_storage.py, tone_search.py, edge_tiles.py).
"""
import os
import re
from pathlib import Path
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from fxsource import (Conditions, IDENT, function_spans, line_of, match_brace, parse_attrs, parse_uniforms,   # noqa: E402
                      replace_once, split_args)
from optimize import PREP_PROLOGUE, PREP_SIGNATURE, optimize   # noqa: E402
from filter_tiling import filter_kernel_prologue, tile_atrous, tile_flow   # noqa: E402
from probe_sharing import insert_probe_sharing, shared_cascade_kernel   # noqa: E402
from tone_search import TM_KERNEL   # noqa: E402
from cascade_storage import dimensions as cascade_dimensions, pack_lookups   # noqa: E402
from edge_tiles import EDGE_TILE_CONDITION, EDGE_TILE_TEXTURE, edge_geometry_kernel, tile_edge_blend   # noqa: E402
from fused_passes import (CASCADE_ZERO_KERNEL, GEO_LOAD, PYRAMID_CONDITION, PYRAMID_KERNEL,   # noqa: E402
                          fuse_probe_average, tile_geometry)
from settings import format_ui   # noqa: E402


REPO = os.path.normpath(os.path.join(HERE, '..', '..'))
SOURCE = os.path.join(HERE, 'source', 'CRCGI_v3.source.fx')
PREFIX = 'CRCGIV3_'
TECHNIQUE = 'CRCGI_v3'
FX_NAME = 'CRCGI_v3.fx'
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
    ('CT_DIV', 'CRCGI_CONTACT_DIVISOR > 0 ? CRCGI_CONTACT_DIVISOR : CRCGI_RESOLUTION_DIVISOR'),
    ('CT_W', 'BUFFER_WIDTH / CT_DIV'),
    ('CT_H', 'BUFFER_HEIGHT / CT_DIV'),
    ('SEC_W', 'CRCGI_SECONDARY_DIVISOR > 0 ? RC_HALF_W / CRCGI_SECONDARY_DIVISOR : 1'),
    ('SEC_H', 'CRCGI_SECONDARY_DIVISOR > 0 ? RC_HALF_H / CRCGI_SECONDARY_DIVISOR : 1'),
    ('RC_PAD', 'CRCGI_CASCADES >= 6 ? CRCGI_BASE_TILE * 32 : (CRCGI_CASCADES == 5 ? CRCGI_BASE_TILE * 16 : CRCGI_BASE_TILE * 8)'),
    ('RC_TEX_W', '((RC_HALF_W + RC_PAD - 1) / RC_PAD) * RC_PAD'),
    ('RC_TEX_H', '((RC_HALF_H + RC_PAD - 1) / RC_PAD) * RC_PAD'),
    *cascade_dimensions(),
    ('RC_P0_W', 'RC_PROBES_W0'),
    ('RC_P0_H', 'RC_PROBES_H0'),
    ('CANVAS_PAD_W', 'CRCGI_CANVAS_MARGIN > 0 ? (RC_HALF_W * CRCGI_CANVAS_MARGIN) / 100 : 0'),
    ('CANVAS_PAD_H', 'CRCGI_CANVAS_MARGIN > 0 ? (RC_HALF_H * CRCGI_CANVAS_MARGIN) / 100 : 0'),
    ('CANVAS_W', 'RC_HALF_W + 2 * CANVAS_PAD_W'),
    ('CANVAS_H', 'RC_HALF_H + 2 * CANVAS_PAD_H'),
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
HISTORY = {PREFIX + 'Canvas': PREFIX + 'CanvasPrev', PREFIX + 'CanvasZ': PREFIX + 'CanvasZPrev', PREFIX + 'SkyMap': PREFIX + 'SkyMapPrev',
           PREFIX + 'ContactTemporal': PREFIX + 'ContactHist', PREFIX + 'ContactFilt': PREFIX + 'ContactFiltPrev', PREFIX + 'CamState': PREFIX + 'CamStatePrev',
           PREFIX + 'TA': PREFIX + 'Hist', PREFIX + 'Mom': PREFIX + 'MomPrev', PREFIX + 'GeoN': PREFIX + 'GeoPrev',
           PREFIX + 'Luma': PREFIX + 'LumaPrev', PREFIX + 'Age': PREFIX + 'AgePrev'}
HISTORY.update({PREFIX + f'C{level}': PREFIX + f'HC{level}' for level in range(1, 6)})
DROPPED_PASSES = {'CopyCanvas', 'CopySkyMap'}           # the copies HISTORY replaces
FX_ONLY_PASSES = {'EdgeAABlend', 'Composite'}

# Passes that can run 16 x 4 thread groups (CRCGI_ROW_GROUPS): no group-shared memory, one texel per thread.
ROW_GROUP_PASSES = {'Resolve', 'Contact', 'ContactFilter', 'ContactTemporal', 'ContactBH', 'ContactBV'}

# Outputs of the add-on that the effect reads (semantic -> texture).
DEN_OUT = PREFIX + 'DenOut'
STATUS = PREFIX + 'Status'

# Module fuses as manifest expressions (the same tests as GIOn(), ShadowOn() ... in the source): a pass that only an inactive module
# needs is not dispatched at all. A debug view keeps everything running.
DEBUG_ACTIVE = '(DebugView != 0 || GBufferDebugView != 0 || CascadeDebugLevel > 0 || CascadeDebugMode == 2)'
GI_ON = '(Intensity != 0 || %s)' % DEBUG_ACTIVE
SHADOW_ON = '(ShadowAmount != 0)'
GEOMETRY_ON = '(%s || %s)' % (GI_ON, SHADOW_ON)
GI_PASSES = {'MBMap', 'CanvasCam', 'Canvas', 'LumStats', 'ProbeAvg0', 'Gather', 'TemporalRaw', 'Atrous0', 'Atrous1', 'Atrous2',
             'Atrous3', 'Atrous4'}
GEOMETRY_PASSES = {'Luma', 'Flow0', 'Flow1', 'Flow2', 'Flow3', 'Prep'}


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write(text)


def fail(msg):
    raise SystemExit('port_v3: ' + msg)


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


def monomorphize(text, samplers):
    """Functions with sampler parameters get one copy per distinct set of sampler arguments."""
    while True:
        m = re.search(r'^(float4|float2|float3|float)\s+(\w+)\(([^)]*\bsampler2D\b[^)]*)\)', text, re.M)
        if not m:
            return text
        name = m.group(2)
        params = split_args(m.group(3))
        spos = [i for i, p in enumerate(params) if p.startswith('sampler2D')]
        snames = [params[i].split()[1] for i in spos]
        a, b = function_spans(text)[name][0]
        body = text[a:b]
        calls = sorted(set(tuple(split_args(c)[i] for i in spos) for c in
                           (match.group(1) for match in re.finditer(r'\b%s\(([^;{}]*?)\)\s*;' % name, text))))
        copies = []
        for args in calls:
            for s in args:
                if s not in samplers:
                    fail('%s called with %s, which is not a sampler' % (name, s))
            new_name = '%s_%s' % (name, '_'.join(args))
            c = body.replace('%s %s(%s)' % (m.group(1), name, m.group(3)),
                             '%s %s(%s)' % (m.group(1), new_name, ', '.join(p for i, p in enumerate(params) if i not in spos)), 1)
            for pn, an in zip(snames, args):
                c = re.sub(r'\b%s\b' % pn, an, c)
            if args != calls[0]:
                c = re.sub(r'^(//.*\n)+', '', c)            # the explanation once, above the first copy
            copies.append(c)
        text = text[:a] + '\n'.join(copies) + text[b:]

        def fix_call(cm):
            args = split_args(cm.group(1))
            key = '_'.join(args[i] for i in spos)
            rest = ', '.join(x for i, x in enumerate(args) if i not in spos)
            return '%s_%s(%s)' % (name, key, rest)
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
            # Outputs declared inside an #if of the signature (GeoFull's edges) may not exist in this configuration: they are left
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
                          for L in range(6) for k in 'GWHR')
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
    for n in ('PS_CopyCanvas', 'PS_CopySkyMap'):
        t = remove_function(t, n)
    t = t[:t.index('#define CRCGI_PT_PASS(L)')].rstrip() + '\n'
    t = re.sub(r'\n// -{76}\n// Technique:.*?\n// -{76}\n*$', '\n', t, flags=re.S)
    t = re.sub(r'\n// -{76}\n// Composite\n// -{76}\n*$', '\n', t, flags=re.S)

    # A literal 1 shifted by an int: the type HLSL compilers want spelled out (the value is the same).
    t = re.sub(r'\(1 << (\w+)\)', r'(int(1) << \1)', t)

    # FXC's preprocessor does not accept modulo in conditional expressions.
    t = replace_once(t, '#if (CRCGI_RESOLUTION_DIVISOR % 2) == 0',
                     '#if (CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR')

    # Flow search: the guarded writes of the inner grid index (gy - 1, gx - 1). Unrolled, the never-taken branch of the outer ring
    # holds a constant negative index, which SPIR-V rejects even in dead code; clamping it changes no value that is written.
    for arr in ('zp', 'cp'):
        old = '%s[(gy - 1) * (2 * (RADIUS) + 1) + (gx - 1)]' % arr
        if t.count(old) != 1:
            fail('flow grid write %s' % arr)
        t = t.replace(old, '%s[max((gy - 1) * (2 * (RADIUS) + 1) + (gx - 1), 0)]' % arr)

    # Contact texel -> full-resolution pixel. At an even contact divisor the texel centre lies exactly on a pixel boundary, so v2.2 took
    # whichever pixel the rasterizer's rounding of the texture coordinate gave (it differs between GPUs: tests/ParityTest --uvprobe).
    # The kernels take the pixel exact arithmetic gives, on every GPU; 0.01 pixel is far below any other position the code uses.
    for old, new in (('uv = (floor(uv * sz) + 0.5) / sz;          // the full-resolution pixel nearest the texel centre',
                      'uv = (floor(uv * sz + 0.01) + 0.5) / sz;   // the full-resolution pixel nearest the texel centre (exact on every GPU)'),
                     ('float2 uvP = (floor(uv * sz) + 0.5) / sz;                       // the pixel the probe sits on',
                      'float2 uvP = (floor(uv * sz + 0.01) + 0.5) / sz;                // the pixel the probe sits on (exact on every GPU)')):
        if t.count(old) != 1:
            fail('contact snapping: %r' % old[:50])
        t = t.replace(old, new)

    t = monomorphize(t, model['samplers'])
    t = replace_discards(t)
    t = insert_probe_sharing(fuse_probe_average(tile_geometry(optimize(t, fail))))
    t = pack_lookups(tile_atrous(tile_flow(t)))

    # UI exclusion: excluded UI emits no light and is not sky.
    t = t.replace('// The picture the effect works on.\n'
                  'float3 BackBufferWork(float2 uv) { return InToWork(tex2Dlod(ReShade_BackBuffer, float4(uv, 0, 0)).rgb); }\n',
                  '// The picture the effect works on. Excluded UI emits no light while the add-on\'s "Block Excluded UI from Emitting Light" is on.\n'
                  'bool UIMasked(float2 uv) { return (CRCGI_UIMaskFlags & 1u) != 0u && CRCGI_UIMaskTex.SampleLevel(CRCGI_SS_POINT, uv, 0).r > 0.5; }\n'
                  'float3 BackBufferWork(float2 uv) { return UIMasked(uv) ? float3(0, 0, 0) : InToWork(tex2Dlod(ReShade_BackBuffer, float4(uv, 0, 0)).rgb); }\n'
                  '// Fog layers chosen in the add-on: t0 is then the picture before the fog, and this is about the fog\'s opacity (0 = none).\n'
                  'float FogCoverage(float2 uv) { return (CRCGI_UIMaskFlags & 512u) != 0u ? CRCGI_UIMaskTex.SampleLevel(CRCGI_SS_POINT, uv, 0).g : 0.0; }\n', 1)
    for old, new in (('if (GetLinearDepth(GRID[i]) >= SkyDepthThreshold)', 'if (GetLinearDepth(GRID[i]) >= SkyDepthThreshold && !UIMasked(GRID[i]))'),
                     ('            if (GetLinearDepth(u) >= SkyDepthThreshold)\n            {\n                sum += BackBufferWork(u);',
                      '            if (GetLinearDepth(u) >= SkyDepthThreshold && !UIMasked(u))\n            {\n                sum += BackBufferWork(u);')):
        if t.count(old) != 1:
            fail('UI exclusion edit: %r' % old[:60])
        t = t.replace(old, new)

    # The resolve and debug kernels, from the composite.
    t = t.rstrip() + '\n\n' + resolve_and_debug(composite_text)
    return t, composite_text


def resolve_and_debug(composite):
    body = composite[composite.index('{') + 1:composite.rindex('}')]
    head = body[:body.index('    float3 gi = float3(0, 0, 0);')]
    gi = body[body.index('    float3 gi = float3(0, 0, 0);'):body.index('    if (DebugView == 11)')]
    late = body[body.index('    if (DebugView == 11)'):body.index('    if (centerDepth >= SkyDepthThreshold)   // sky: no GI')]
    if 'KeepDrawnLater' in body or 'finalImg' in body:
        fail('composite still has the finished-frame path')
    resolve = (
        '// ----------------------------------------------------------------------------\n'
        '// Resolve: the full-resolution part of the composite. The GI upsampled to every screen pixel and the Shadow applied to it,\n'
        '// rgb = GI, a = the Shadow\'s darkening factor of the game\'s image. The effect blends it into the picture (CRCGI_DEN_OUT).\n'
        '// ----------------------------------------------------------------------------\n'
        'float4 PS_Resolve(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target\n'
        '{\n'
        '    float3 raw = BackBufferWork(uv);\n'
        '    float centerDepth = GetLinearDepth(uv);\n'
        + gi +
        '    // Under the fog layers (add-on): the GI and the Shadow fade by Fog Dims GI and Shadow times the fog\'s opacity.\n'
        '    float fogF = saturate(FogDimsLighting * FogCoverage(uv));\n'
        '    return float4(gi * (1.0 - fogF), lerp(contactF, 1.0, fogF));\n'
        '}\n\n')
    debug = (
        '// ----------------------------------------------------------------------------\n'
        '// Debug: what a debug view shows, while one is on (the manifest runs this pass only then; CRCGI_DEBUG_OUT).\n'
        '// ----------------------------------------------------------------------------\n'
        'float4 PS_Debug(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target\n'
        '{\n' + head + gi + late +
        '    return float4(0, 0, 0, 1.0);\n'
        '}\n')
    return resolve + debug


LUMSTATS_KERNEL = r'''
// Screen Statistics: the 16 x 9 grid of the pass above, one thread per grid point, summed by the whole group (the pass ran it as a
// 144-tap loop in one pixel). The sums are added in a different order, so the last bits can differ.
[numthreads(16, 9, 1)]
void CS_LumStats(uint3 gtid : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    float2 su = (float2(gtid.xy) + 0.5) / float2(16.0, 9.0);
    float2 v = float2(0.0, 0.0);
    if (tex2Dlod(sGeoN, float4(su, 0, 0)).z < SkyDepthThreshold && !UIMasked(su))
        v = float2(log(tex2Dlod(sRad, float4(su, 0, 0)).a + 0.002), 1.0);
    float2 total = CRCGI_GroupSum144(v, gi);
    if (gi == 0)
    {
        float l = (total.y > 0.5) ? exp(total.x / total.y) - 0.002 : 0.1;
        CRCGI_Out0[uint2(0, 0)] = float4(max(l, 0.002), 0.0, 0.0, 1.0);
    }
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
    float t, P, tS;
    float4 st;
    bool fresh;
    int mode = CamBegin(t, P, st, tS, fresh);       // the same in every thread (settings and 1 x 1 textures only)
    if (mode != 2)
    {
        if (gi < 4)
            CRCGI_Out0[uint2(gi, 0)] = (gi != 0) ? float4(0, 0, 0, 0) : ((mode == 0) ? float4(tS, 0, 0, tS) : float4(t, P, 0, tS));
        return;
    }
    float2 g = (float2(gtid.xy) + 0.5) / float2(16.0, 9.0);
    float4 s = tex2Dlod(sCamSamples, float4(g, 0, 0));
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

GROUP_SUM = r'''
groupshared float2 CRCGI_LumShared[256];

// Sum of a float2 over the 144 threads of a 16 x 9 group: wave sums where the target has them (SM 6.0, USE_WAVE_INTRINSICS = 1),
// otherwise a tree in group-shared memory.
float2 CRCGI_GroupSum144(float2 v, uint gi)
{
#if USE_WAVE_INTRINSICS
    float2 w = WaveActiveSum(v);
    uint lanes = WaveGetLaneCount();
    if (WaveIsFirstLane())
        CRCGI_LumShared[gi / lanes] = w;
    GroupMemoryBarrierWithGroupSync();
    float2 total = float2(0.0, 0.0);
    if (gi == 0)
    {
        for (uint k = 0; k < (144 + lanes - 1) / lanes; k++)
            total += CRCGI_LumShared[k];
    }
    return total;
#else
    CRCGI_LumShared[gi] = v;
    if (gi < 112)
        CRCGI_LumShared[gi + 144] = float2(0.0, 0.0);
    GroupMemoryBarrierWithGroupSync();
    [unroll]
    for (uint s = 128; s > 0; s >>= 1)
    {
        if (gi < s)
            CRCGI_LumShared[gi] += CRCGI_LumShared[gi + s];
        GroupMemoryBarrierWithGroupSync();
    }
    return CRCGI_LumShared[0];
#endif
}

// The 58 sums of CS_CamMotion added over its 144 threads; every thread gets the totals. Halving trees over the whole set at once
// (144 -> 72 -> 36 -> 18 -> 9 -> all), so a handful of barriers instead of one tree per value.
groupshared float CRCGI_CamShared[72 * CAM_SUMS];

void CRCGI_CamGroupSum(inout float v[CAM_SUMS], uint gi)
{
    GroupMemoryBarrierWithGroupSync();              // every thread has read the previous totals
    [unroll]
    for (uint n = 72; n >= 9; n >>= 1)              // 72, 36, 18, 9
    {
        if (gi >= n && gi < 2 * n)
        {
            [unroll]
            for (int a = 0; a < CAM_SUMS; a++)
                CRCGI_CamShared[(gi - n) * CAM_SUMS + a] = v[a];
        }
        GroupMemoryBarrierWithGroupSync();
        if (gi < n)
        {
            [unroll]
            for (int a = 0; a < CAM_SUMS; a++)
                v[a] += CRCGI_CamShared[gi * CAM_SUMS + a];
        }
        GroupMemoryBarrierWithGroupSync();
    }
    if (gi < 9)
    {
        [unroll]
        for (int a = 0; a < CAM_SUMS; a++)
            CRCGI_CamShared[gi * CAM_SUMS + a] = v[a];
    }
    GroupMemoryBarrierWithGroupSync();
    [unroll]
    for (int a = 0; a < CAM_SUMS; a++)
    {
        float sum = 0.0;
        [unroll]
        for (uint k = 0; k < 9; k++)
            sum += CRCGI_CamShared[k * CAM_SUMS + a];
        v[a] = sum;
    }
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
    #error "CRCGI_v3.hlsl needs Shader Model 5.0 or newer (typed UAV stores): run DirectX 8, 9 and 10 games through DXVK (Vulkan), or use the pixel-shader CRCGI_v3.fx"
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
    if p.name == 'Cascade0':
        return shared_cascade_kernel(0, CASCADE_ZERO_KERNEL)
    if p.name == 'TM':
        return TM_KERNEL + '''[numthreads(1, 1, 1)]
void CS_TM()
{
    CRCGI_Out0[uint2(0, 0)] = PS_TM(0, float2(0.5, 0.5));
}
#endif
'''
    lines += ['    uint w, h;', '    CRCGI_Out0.GetDimensions(w, h);', '    if (id.x >= w || id.y >= h)', '        return;',
             '    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);', '    float2 uv = pos.xy / float2(w, h);',
             '    CRCGI_Discarded = false;']
    if p.name.startswith('Cascade'):
        lines[-2] = '    float2 uv = pos.xy / CASC_SIZE;'
    if void_ps:
        outputs = p.outputs[:2] if p.name == 'GeoFull' else p.outputs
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
    else:
        if p.name == 'Resolve':
            lines += ['    [branch]', '    if (DebugView > 0 || GBufferDebugView > 0 || CascadeDebugLevel > 0 || CascadeDebugMode == 2)',
                      '    {', '        CRCGI_Out0[id.xy] = PS_Debug(pos, uv);', '        return;', '    }']
        if p.name == 'SkyMap':
            lines += ['#if CRCGI_FUSE_SKY', '    if (all(id.xy == 0))', '        CRCGI_Out1[uint2(0, 0)] = PS_Sky(pos, float2(0.5, 0.5));   // the 1 x 1 sky tint',
                      '#endif']
        lines += ['    float4 o0 = %s(pos, uv);' % p.ps, '    if (CRCGI_Discarded)', '        return;', '    CRCGI_Out0[id.xy] = o0;']
    lines.append('}')
    body = '\n'.join(lines) + '\n'
    if p.name == 'GeoFull':
        return edge_geometry_kernel(body)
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
        if p.name == 'Pyr1':
            fused = Pass('DepthPyramid', PYRAMID_CONDITION)
            fused.ps = 'PS_Pyr1'
            fused.outputs = [(PREFIX + name, None) for name in ('Pyr1', 'Pyr2', 'Pyr3')]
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
            # Prep reads its normals (it runs right after the camera motion), the Shadow its normals and thin marks, the edge
            # anti-aliasing its silhouettes.
            p.runtime_condition = '%s || (CRCGI_EDGE_AA && EdgeAA)' % GEOMETRY_ON
            p.outputs.append((PREFIX + 'EdgeTiles', EDGE_TILE_CONDITION))
        if p.name in GI_PASSES:
            p.runtime_condition = GI_ON
        if p.name in GEOMETRY_PASSES:
            p.runtime_condition = GEOMETRY_ON
        if p.name == 'TM':
            p.runtime_condition = 'ConvertTonemapper != 0 || %s' % GI_ON
        if p.name in {'Sky', 'SkyMap'}:
            p.runtime_condition = 'ProcessSkyColor != 0 && %s' % GI_ON
        if p.name.startswith('ProbeTable') or p.name.startswith('Cascade'):
            p.runtime_condition = GI_ON
        if p.name in {'Pyr1', 'Pyr2', 'Pyr3', 'DepthPyramid'}:
            p.runtime_condition = '%s || (%s && CRCGI_CONTACT_HIZ)' % (GI_ON, SHADOW_ON)
        if p.name == 'MBMap':
            p.runtime_condition = 'Multibounce != 0 && MultibounceAmount > 0 && %s' % GI_ON
        if p.name in {'Atrous0', 'Atrous1', 'Atrous2', 'Atrous3'}:
            p.runtime_condition = 'DenoiseIterations > %s && %s' % (p.name[-1], GI_ON)
        if p.name in {'Contact', 'ContactFilter', 'ContactTemporal', 'ContactBH', 'ContactBV'}:
            p.runtime_condition = SHADOW_ON
        if p.name == 'ContactVB':
            p.runtime_condition = '%s && ShadowMethod != 0' % SHADOW_ON
        if p.name in {'CamSamples', 'CamMotion'}:
            # Not run while nothing reads the camera motion (TanHalf then reads the slider). Turned on again, the estimate resumes
            # from its last state.
            p.runtime_condition = '(AutoFOV != 0 || DebugView == 13 || OffscreenCanvas == 3) && %s' % GEOMETRY_ON
        out.append(p)
    resolve = Pass('Resolve', None)
    resolve.ps = 'PS_Resolve'
    resolve.outputs = [(DEN_OUT, None)]
    # With the GI and the Shadow both off the effect composites nothing from it (the tonemapper conversion alone).
    resolve.runtime_condition = GEOMETRY_ON
    # Resolve writes the selected debug view or the final lighting.
    out.append(resolve)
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
            for arg in args:
                made_by.setdefault(arg, []).append((m.group(1), args))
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
    L.append('; CRCGI v3: compute offload manifest. Generated by tools/compute-port/port_v3.py from its source; edit the source,')
    L.append('; not this file. Format: Docs/integration.md.')
    L.append('')
    L.append('[Shader]')
    L.append('TargetFX = %s' % FX_NAME)
    L.append('Technique = %s' % TECHNIQUE)
    L.append('ComputeFile = CRCGI_v3.hlsl')
    L.append('EnableMacro = CRCGI_ADDON_COMPUTE')
    L.append('Version = 3.0.0')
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
        if t.history_of:
            mips = textures[t.history_of].expr('MipLevels', '1')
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
        if p.name in ('LumStats', 'CamMotion'):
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
                    tile = '(CRCGI_BASE_TILE * %d)' % (1 << int(p.name[-1]))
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
            sig_line = line_of(text, text.index(name + '(', a))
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
        '// Composite. The add-on\'s kernels computed the GI and the Shadow for every pixel (CRCGI_DEN_OUT: rgb = GI, a = the Shadow\'s\n'
        '// darkening factor) and the debug views (the same output); this blends it into the picture. Excluded UI\n'
        '// (CRCGI_UIMASK) is left as it is. Until the add-on has run (CRCGI_STATUS) the picture passes through unchanged.\n'
        '// ----------------------------------------------------------------------------\n'
        'float4 PS_Composite(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target\n'
        '{\n'
        '    float _keep = @@KEEP@@;\n'
        '    float4 bb = tex2Dlod(ReShade::BackBuffer, float4(uv, 0, 0));\n'
        '    if (tex2Dlod(sStatus, float4(0.5, 0.5, 0, 0)).r < 0.5 || tex2Dlod(sUIMask, float4(uv, 0, 0)).r > 0.5)\n'
        '        return bb + _keep;\n'
        '    if (DebugView > 0 || GBufferDebugView > 0 || CascadeDebugLevel > 0 || CascadeDebugMode == 2)\n'
        '        return float4(tex2Dlod(sDenOut, float4(uv, 0, 0)).rgb, 1.0) + _keep;\n'
        '\n'
        '    float3 raw = BackBufferWork(uv);\n'
        '    float3 original = raw;\n'
        '    if (ConvertTonemapper && !SignalIsHDR())\n'
        '        original = ConvertTone(raw);\n'
        '    float centerDepth = GetLinearDepth(uv);\n'
        '    // A module that is off was not computed (its passes were not dispatched): its part of CRCGI_DEN_OUT is stale.\n'
        '    float4 den = (GIOn() || ShadowOn()) ? tex2Dlod(sDenOut, float4(uv, 0, 0)) : float4(0, 0, 0, 1);\n'
        '    float3 gi = GIOn() ? den.rgb : float3(0, 0, 0);\n'
        '    float contactF = ShadowOn() ? den.a : 1.0;\n'
        '\n' + tail + '}\n')

    # Edge AA: the weights pass keeps excluded UI out too.
    edge = edge.replace('float4 PS_EdgeAABlend(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target\n{\n',
                        'float4 PS_EdgeAABlend(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target\n{\n'
                        '    if (tex2Dlod(sUIMask, float4(uv, 0, 0)).r > 0.5)\n'
                        '        discard;                                   // excluded UI is never blended\n', 1)
    if 'sUIMask' not in edge:
        fail('edge AA blend signature changed')

    roots = set(IDENT.findall(new_comp)) | set(IDENT.findall(edge)) | {'GBView'}
    need = closure(src, chunks, roots, stop=tun_names | {'PS_Composite', 'PS_EdgeAABlend', 'EdgeTopArea', 'EdgeLeftArea', 'EdgeRun', 'EdgeTurn',
                                                         'EdgeLineH', 'EdgeArea', 'EdgeAAOn', 'GBufferDebugView'})
    edge_names = {'EdgeRun', 'EdgeTurn', 'EdgeLineH', 'EdgeArea', 'EdgeAAOn', 'EdgeTopArea', 'EdgeLeftArea', 'PS_EdgeAABlend'}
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
    gbview = chunks['GBView'][0]
    ui_text += '\n' + src[gbview[0]:gbview[1]] + '\n'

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
    fx.append(FX_HEADER)
    fx.append('#ifndef CRCGI_ADDON_COMPUTE\n'
              '    #error "This CRCGI_v3.fx is the compute build: it needs the CRCGI v3 Compute Offload add-on (DirectX 11, DirectX 12 or Vulkan; DirectX 8, 9 and 10 games through DXVK). Without the add-on use the pixel-shader CRCGI_v3.fx."\n'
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
        'texture2D texDenOut : CRCGI_DEN_OUT;        // full resolution: rgb = GI, a = the Shadow\'s darkening factor\n'
        'sampler2D sDenOut { Texture = texDenOut; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };\n'
        'texture2D texUIMask : CRCGI_UIMASK;         // full resolution: 1 where excluded UI was drawn\n'
        'sampler2D sUIMask { Texture = texUIMask; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };\n'
        'texture2D texStatus : CRCGI_STATUS;         // 1 x 1: r = 1 once the add-on has run this effect\'s compute passes\n'
        'sampler2D sStatus { Texture = texStatus; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };\n'
        'texture2D texTMState : CRCGI_TM;            // 1 x 1: the tonemapper conversion state (Convert Tonemapper)\n'
        'sampler2D sTM { Texture = texTMState; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };\n'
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
        '    ui_label = "CRCGI v3 (compute)";\n'
        '    ui_tooltip = "Compensated Radiance Cascade Global Illumination, computed by the CRCGI Compute Offload add-on (DirectX 11, DirectX 12,\\n"\n'
        '                 "Vulkan). This effect holds the settings and blends the result into the picture.";\n'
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


FX_HEADER = '''/*
    CRCGI v3 (Compensated Radiance Cascade Global Illumination) - screen-space global illumination and shadowing for ReShade
    Compute build: the visible half.

    The CRCGI v3 Compute Offload add-on runs every other pass as compute kernels (CRCGI_v3.hlsl, CRCGI_v3.compute.ini, in this
    folder) right before this effect, on DirectX 11, DirectX 12 and Vulkan; DirectX 8, 9 and 10 games run it through DXVK, which
    ReShade sees as Vulkan. This file holds the settings (the add-on reads them every frame), the composite and the edge
    anti-aliasing. Without the add-on it does not compile: use the pixel-shader build (Pixel Shaders/CRCGI_v3.fx), which needs
    nothing else and takes the same presets.

    UI exclusion: shaders the add-on's UI Exclusion tab marks as UI are kept out of the effect (CRCGI_UIMASK): the picture is left as
    it is there, and with "Block Excluded UI from Emitting Light" the UI does not light the scene.

    Generated from tools/compute-port/source/CRCGI_v3.source.fx by tools/compute-port/port_v3.py. Change the source and run the
    generator again rather than editing this file, so the effect and the kernels stay in step.
*/

'''

HLSL_HEADER = '''/*
    CRCGI v3: compute kernels (CRCGI Compute Offload add-on)

    Every pass of CRCGI v3 except the composite and the edge anti-aliasing (which stay in the compute build's CRCGI_v3.fx), as
    compute kernels.
    Kernel CS_<Pass> runs the pass's own function once per texel of its render targets, at the texel centre, and writes what the
    pass returned to u0, u1, ... (render target 0, 1, ...). The add-on compiles one kernel at a time:
        DirectX 11 and 12: Shader Model 5.0 (d3dcompiler_47), or 6.0 with wave intrinsics where dxcompiler.dll is installed
        Vulkan:            SPIR-V (glslang, inside the add-on), wave intrinsics on
    with the effect's preprocessor definitions, so a changed definition recompiles the kernels and resizes the textures.

    Registers: b0 engine values, b1 the effect's settings (the manifest's [ConstantBuffer] order), s0..s2 samplers, t0 the picture,
    t1 depth, t2 the UI mask, t3 and up the effect's textures (each texture's Register in the manifest), u0..u6 the outputs. On Vulkan
    everything is descriptor set 0 (b at bindings 0-1, t at 8-135, u at 136-142) except the samplers, set 1 bindings 0-2.

    Generated from tools/compute-port/source/CRCGI_v3.source.fx by tools/compute-port/port_v3.py; edit the source, not this file.
*/

'''


PIXEL_HEADER = """/*
    CRCGI v3 (Compensated Radiance Cascade Global Illumination) - screen-space global illumination and shadowing for ReShade
    Pixel-shader build: the whole pipeline in this one file, every pass a pixel shader. It needs no add-on and runs on every graphics
    API ReShade supports. The compute build (Compute Shader/) runs the same passes as compute kernels through the CRCGI v3 Compute
    Offload add-on, which is faster; both builds take the same presets (install one of them, not both: they share texture names).

    Menu levels: the basic settings are always shown. CRCGI_ADVANCED_SETTINGS=1 also shows the settings tagged (ADV), and
    CRCGI_EXPERT_MODE=1 shows everything, the (EXPERT) calibration of the pipeline included. Hidden settings keep their values.

    A master slider at 0 switches its module off: GI Intensity 0 skips every GI pass, Shadow Amount 0 every Shadow pass, and with both
    at 0 only the tonemapper conversion and the edge anti-aliasing are left.

    Generated from tools/compute-port/source/CRCGI_v3.source.fx by tools/compute-port/port_v3.py (the source with its menu levels).
    The pipeline is described in Docs/documentation.md.
*/
"""


def pixel_fx(src):
    """The pixel-shader build: the source itself, with its menu levels and the release header and technique."""
    t = re.sub(r'\A/\*.*?\*/\n', lambda m: PIXEL_HEADER, src, count=1, flags=re.S)
    technique = ('technique CRCGI_v3 <\n'
                 '    ui_label = "CRCGI v3";\n'
                 '    ui_tooltip = "Compensated Radiance Cascade Global Illumination: screen-space GI, multibounce and contact / overhang\\n"\n'
                 '                 "shadowing (CTAO). Pixel-shader build, no add-on needed.";\n'
                 '>\n')
    t, n = re.subn(r'technique CRCGI_v3 <\n.*?\n>\n', lambda m: technique, t, count=1, flags=re.S)
    if n != 1:
        fail('pixel build: technique not found')
    return format_ui(t)


def check_addon_defaults(src):
    """The source's #define defaults are the only place a default is set. The add-on's Optimization Helper lists the compiled switches
    with an on/off default of their own (its Defaults button): they must agree, or the generator stops."""
    defaults = {n: v for n, v, _ in tunables(src)}
    ui = read(os.path.join(REPO, 'addon', 'UI', 'OverlayUI.cpp'))
    seen = 0
    for name, on in re.findall(r'\{ "(CRCGI_\w+)", "[^"]*", "(?:[^"\\]|\\.)*", (true|false) \}', ui):
        seen += 1
        if name not in defaults:
            fail('addon/UI/OverlayUI.cpp lists %s, which the source does not define' % name)
        if (defaults[name] != '0') != (on == 'true'):
            fail('addon/UI/OverlayUI.cpp: %s defaults to %s, the source to %s' % (name, on, defaults[name]))
    if seen == 0:
        fail('addon/UI/OverlayUI.cpp: no compiled switches found (the list changed form)')


def main():
    src = read(SOURCE)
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
        if len(p.outputs) > MAX_OUTPUTS:
            fail('pass %s: %d outputs' % (p.name, len(p.outputs)))
        kernels.append(cond_wrap(p.cond, [kernel(p, model)]) if p.cond else kernel(p, model))
    hlsl = hlsl.replace('@@PRELUDE@@', prelude(model))
    hlsl = HLSL_HEADER + hlsl.rstrip() + '\n\n' + GROUP_SUM + '\n' + \
        '// ----------------------------------------------------------------------------\n' \
        '// Kernels, in the order the manifest runs them\n' \
        '// ----------------------------------------------------------------------------\n' + \
        '\n'.join(k if isinstance(k, str) else '\n'.join(k) for k in kernels)
    hlsl = re.sub(r'\n{3,}', '\n\n', hlsl)

    ini = manifest(model, passes, src, hlsl)
    fx = thin_fx(src, model, composite_text)
    fx = re.sub(r'\n{3,}', '\n\n', fx)

    write(os.path.join(REPO, 'Compute Shader', 'CRCGI_v3.hlsl'), hlsl)
    write(os.path.join(REPO, 'Compute Shader', 'CRCGI_v3.compute.ini'), ini + '\n')
    write(os.path.join(REPO, 'Compute Shader', FX_NAME), fx)
    write(os.path.join(REPO, 'Pixel Shaders', FX_NAME), pixel_fx(src))
    print('kernels %d, textures %d, settings %d' % (len(passes), len(model['textures']), len(model['uniforms']) - 1))


if __name__ == '__main__':
    main()

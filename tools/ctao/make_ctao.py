#!/usr/bin/env python3
"""Builds CTAO (Chord-Thickness Ambient Occlusion), the standalone shadowing offshoot of CRCGI, from the CRCGI source.

    python3 tools/ctao/make_ctao.py [output folder]       (default: "Pixel Shaders" in the repository)

CTAO is CRCGI's Shadow on its own, as one plain ReShade effect (no add-on): the geometry it needs (the depth plane fit, normals, the
chord thickness search and its history), the motion estimate its history follows, the field-of-view estimate, the visibility bitmask
and the contact march, the Shadow filters and the resolve, applied to the picture. Everything is taken from
tools/compute-port/source/CRCGI_v3.source.fx by following what those passes use, so a change to CRCGI's Shadow reaches CTAO
by running this again. Only the parts CTAO does differently are written here: the geometry pass without the GI's light pickup, the
copy that keeps last frame's geometry, the composite, the debug views and the settings CRCGI's GI owns (fixed to their defaults).
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'compute-port'))
from fxsource import Conditions, IDENT, function_spans, line_of, parse_uniforms   # noqa: E402

REPO = os.path.normpath(os.path.join(HERE, '..', '..'))
SOURCE = os.path.join(REPO, 'tools', 'compute-port', 'source', 'CRCGI_v3.source.fx')


def fail(msg):
    sys.exit('make_ctao: ' + msg)


def chunks_of(text, conds):
    """name -> [(start, end, condition)]: functions, static consts, #defines, textures, samplers, uniforms."""
    chunks = {}

    def add(name, a, b):
        chunks.setdefault(name, []).append((a, b, conds.at_line[line_of(text, a)]))

    for name, spans in function_spans(text).items():
        for a, b in spans:
            sig = text.index(name + '(', a)
            line_end = text.index('\n', sig)
            if text[line_end - 1] == '\\':
                continue                                       # inside a #define body (its name is a macro parameter)
            chunks.setdefault(name, []).append((a, b, conds.at_line[line_of(text, sig)]))
    for m in re.finditer(r'^static const [\w]+\s+(\w+)', text, re.M):
        end = m.end()
        depth = 0
        while not (text[end] == ';' and depth == 0):
            if text[end] in '({':
                depth += 1
            elif text[end] in ')}':
                depth -= 1
            end += 1
        add(m.group(1), m.start(), text.index('\n', end) + 1)
    for m in re.finditer(r'^[ \t]*#define\s+(\w+)', text, re.M):
        end = m.end()
        while True:
            nl = text.index('\n', end)
            if text[nl - 1] == '\\':
                end = nl + 1
                continue
            break
        add(m.group(1), m.start(), nl + 1)
    for m in re.finditer(r'^(?:texture2D|sampler2D|storage2D)\s+(\w+)[^\n]*\n', text, re.M):
        add(m.group(1), m.start(), m.end())
    # functions made by a macro: a top-level invocation such as CRCGI_DEFINE_FLOW(PS_Flow3, 3, ...) defines its first argument
    for m in re.finditer(r'^[A-Z][A-Z0-9_]*_DEFINE_[A-Z0-9_]*\((PS_\w+)[,)][^\n]*\n', text, re.M):
        add(m.group(1), m.start(), m.end())
    for u in parse_uniforms(text):
        a = u['start']
        add(u['name'], a, text.index('\n', u['end']) + 1 if text[u['end']:u['end'] + 1] != '\n' else u['end'] + 1)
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


# ----------------------------------------------------------------------------------------------------------------------------------
# What CTAO does differently
# ----------------------------------------------------------------------------------------------------------------------------------

def trimmed_prep(src):
    """PS_Prep without the GI's light pickup (Rad): depth plane, normal, chord thickness (with its history) and the thin mark."""
    a = src.index('void PS_Prep(')
    b = src.index('\n}\n', a) + 3
    f = src[a:b]
    f = f.replace('out float4 rad : SV_Target2, out float4 thinOut : SV_Target3)', 'out float4 thinOut : SV_Target2)')
    i = f.index('    // Light this surface gives a ray that hits it')
    j = f.index('    bool sky = zc >= SkyDepthThreshold;')
    f = f[:i] + f[j:]
    f = f.replace('    rad = float4(Clean(light), rawLum);\n', '')
    if 'rad' in re.findall(r'\brad\b', f) or 'out float4 thinOut : SV_Target2' not in f:
        fail('PS_Prep changed shape')
    return src[:a] + f + src[b:]


CTAO_CODE = r"""
// ----------------------------------------------------------------------------
// CTAO: last frame's textures. CRCGI's add-on swaps each pair; a plain effect copies them, after everything that reads them.
// ----------------------------------------------------------------------------
float4 PS_KeepGeo(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dlod(sGeoN, float4(uv, 0, 0)); }
float4 PS_KeepLuma(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dlod(sLuma, float4(uv, 0, 0)); }
float4 PS_KeepCam(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dlod(sCamState, float4(uv, 0, 0)); }
#if CRCGI_SHADOW_DENOISER == 1
float4 PS_KeepShadow(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dlod(sContactFilt, float4(uv, 0, 0)); }
#else
float4 PS_KeepShadow(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dlod(sContactTemporal, float4(uv, 0, 0)); }
#endif

// ----------------------------------------------------------------------------
// The Shadow as a factor on the picture (below 1 = darker): CRCGI's resolve without the GI it is otherwise merged into.
// The local transmittance T_c is the filtered Shadow, upsampled on depth (each pixel takes the contact texels on its own surface),
// compared with the same quantity around the pixel (the ring of radius Shadow Contact Range built by the Shadow filter), three
// quarters open air, so only places more enclosed than their surroundings change: factor = (T_c / T_ref) ^ (2 x Shadow Amount).
// ----------------------------------------------------------------------------
float CTAOFactor(float2 uv, float z)
{
    float shadowFade = GetShadowDistanceFade(z);
    if (ShadowAmount <= 0.0 || shadowFade <= 0.001)
        return 1.0;
    float4 gf = GeoFullAt(uv);                       // this pixel's normal and thin mark
    float2 cs = ContactSample(uv, z);                // filtered transmittance, and the surround built by the Shadow filter
    float Tc = lerp(cs.x, 1.0, gf.w);                // a thin pixel takes no shadow (its probe may sit beside it)
    float Tref = max(lerp(cs.y, 1.0, 0.75), 0.25);
    float ratio = clamp(Tc / Tref, 0.0, 1.15);
    float contrast = 2.0 * ShadowAmount;
    if (contrast > 1.0 && ratio < 1.0)
        contrast = 1.0 + (contrast - 1.0) * smoothstep(0.0, 0.2, 1.0 - ratio);
    return lerp(1.0, clamp(pow(max(ratio, 0.05), contrast), 0.0, 3.0), shadowFade);
}

float4 PS_CTAO(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    float3 c = BackBufferWork(uv);
    float z = GetLinearDepth(uv);
    if (CTAODebugView == 2)
    {
        // Measured thickness: red = thin (well below Object Thickness), dark = as thick as Object Thickness or more.
        float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
        float cap = ObjectThickness * g.z;
        float th = min(g.w * ThinObjectScale, cap);
        float red = (g.z < SkyDepthThreshold) ? 1.0 - th / max(cap, 1e-6) : 0.0;
        return float4(WorkToOut(c * 0.3 + float3(red, 0, 0)), 1.0);
    }
    if (CTAODebugView == 3) return float4(GeoFullAt(uv).xyz * 0.5 + 0.5, 1.0);
    if (CTAODebugView == 4) return float4(z.xxx, 1.0);
    if (CTAODebugView == 5)
    {
        float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
        return float4(fl.xy / 16.0 * 0.5 + 0.5, saturate(fl.z * 10.0), 1.0);
    }
    if (CTAODebugView == 6) return float4(tex2Dlod(sContactAcc, float4(uv, 0, 0)).xxx, 1.0);
    if (z >= SkyDepthThreshold)
        return (CTAODebugView == 1) ? float4(0.5, 0.5, 0.5, 1.0) : float4(WorkToOut(c), 1.0);
    float f = CTAOFactor(uv, max(z, 1e-4));
    if (CTAODebugView == 1) return float4((f * 0.5).xxx, 1.0);
    return float4(WorkToOut(c * lerp(1.0, saturate(f), ImageDarkening)), 1.0);
}
"""

CTAO_IMAGE = r"""
uniform float ImageDarkening <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Image Darkening";
    ui_tooltip = "How much of the Shadow reaches the picture. CRCGI darkens the game's image by 65 % of its Shadow and lets its GI "
                 "do the rest; CTAO has no GI, so the default is the whole Shadow. 0.65 matches what CRCGI does to the image alone.";
> = 1.0;
"""

CTAO_UNIFORMS = r"""
uniform int CTAODebugView <
    ui_category = "Debug"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Shadow\0Thickness\0Normals\0Depth\0Motion\0Raw visibility\0";
    ui_label = "Debug View";
    ui_tooltip = "Shadow: the factor on the picture (mid grey = no change, darker = shadowed).\n"
                 "Thickness: the measured chord thickness (red = thin, so light passes behind it).\n"
                 "Normals: the full-resolution normal.\n"
                 "Depth: the linear depth the effect reads (check the depth buffer here first).\n"
                 "Motion: the motion estimate the history follows (grey = still, blue = rejected).\n"
                 "Raw visibility: this frame's Shadow before its filter (white = open).";
> = 0;
"""

# Settings CTAO keeps (the Shadow, the geometry it needs, its history, the field of view, the depth range, HDR decoding). Every
# other setting the borrowed code reads belongs to CRCGI's GI and is fixed at its CRCGI default.
KEEP = set("""
FieldOfView AutoFOV AutoFOVResponse AutoFOVStrictness SkyDepthThreshold HDRInputMode HDRPaperWhite
ShadowDistanceCutoff ShadowDistanceFadeWidth ShadowAmount ShadowMethod BitmaskSlices BitmaskSteps BitmaskRadiusTexels
BitmaskStepPower BitmaskThickness ShadowPenumbra ContactRangeTexels ContactFarTexels ContactBiasTexels
TemporalOn MotionRejection ShadowTemporalFrames ShadowBlur ShadowVarianceGuide ShadowDetailDistance ShadowDepthSharpness
DepthTolScaling DepthTolReference SilhouetteSearchSteps SilhouetteDepthGap ThinObjectScale ObjectThickness SilhouetteAngle
""".split())
BASIC = set('FieldOfView AutoFOV SkyDepthThreshold ShadowAmount ShadowMethod ShadowPenumbra ShadowDistanceCutoff ImageDarkening '
            'CTAODebugView TemporalOn'.split())
ROOT_PASSES = ['PS_Luma', 'PS_Flow3', 'PS_Flow2', 'PS_Flow1', 'PS_Flow0', 'PS_CamSamples', 'PS_CamMotion', 'PS_Prep',
               'PS_Pyr1', 'PS_Pyr2', 'PS_Pyr3', 'PS_GeoFull', 'PS_ContactVB', 'PS_Contact', 'PS_ContactFilter',
               'PS_ContactTemporal', 'PS_ContactBH', 'PS_ContactBV']


# CRCGI's tooltips speak of its GI; in CTAO the same settings only drive the Shadow. (setting, CRCGI text, CTAO text); each must apply.
TOOLTIP_EDITS = [
    ('FieldOfView', 'Positions, normals and the paths rays take are rebuilt from depth with it.',
     'Positions and normals are rebuilt from depth with it, and every reach and thickness of the Shadow follows from them.'),
    ('AutoFOV', 'See Debug View > Field of View Estimate.', 'Check the result in Debug View > Normals.'),
    ('SkyDepthThreshold', 'Pixels at or beyond it get no GI, give no bounce, and rays pass through them.',
     'Pixels at or beyond it get no shadow and never cast one.'),
    ('SkyDepthThreshold', 'Debug View > Linear Depth', 'Debug View > Depth'),
    ('SkyDepthThreshold', 'is treated as sky and gets no GI.', 'is treated as sky and gets no shadow.'),
    ('SkyDepthThreshold', 'the sky edge gets lit.', 'the edge of the sky gets darkened.'),
    ('HDRInputMode', 'the GI is added there and it is encoded again, so highlights keep their range. The Tonemapper Conversion '
     'settings and Output Dither are not used in HDR, and Highlight Rolloff works up to HDR Peak Brightness.',
     'darkened there and encoded again, so highlights keep their range.'),
    ('HDRPaperWhite', 'Every threshold the shader measures (emitters, sky, pickup) treats this as 1.0, so match the game\'s own '
     'paper white or UI brightness setting. A wrong value shifts all of them.',
     'The image matching that follows the motion treats this as 1.0, so match the game\'s own paper white or UI brightness '
     'setting.'),
    ('ShadowDistanceCutoff', ', the same way Max GI Distance fades the GI but set on its own', ''),
    ('ShadowDistanceCutoff', 'Debug View > Linear Depth', 'Debug View > Depth'),
    ('ShadowAmount', 'Below 0 the opposite: those places get more bounce light, as if the walls around them filled them with '
     'light (-1 strongest).', ''),
    ('ShadowAmount', 'every shadow pass is skipped (it costs nothing)', 'every shadow pass returns at once (it costs almost nothing)'),
    ('BitmaskThickness', '(the same measurement the GI\'s rays and the far march use)', '(the same measurement the far march uses)'),
    ('ShadowPenumbra', 'as the multibounce reads light over the penumbra of the ray that found it',
     'with the same penumbra math CRCGI\'s multibounce uses for light'),
    ('TemporalOn', 'Blends the GI (lighting only, never the game image) with previous frames, moved with the motion and rejected '
     'where depth or light disagree. It runs on the raw light BEFORE the denoise. Off = every frame stands alone and the GI is '
     'noisy. The cascades from Far Cascades: Accumulate From Cascade onwards also keep their own longer history.',
     'Blends the Shadow (never the game image) with previous frames, moved with the motion and rejected where depth disagrees. '
     'Off = every frame stands alone and the Shadow is noisier.'),
    ('ShadowTemporalFrames', ', separate from the GI\'s Frames Accumulated', ''),
    ('ShadowBlur', ', separate from the GI denoise', ''),
    ('DepthTolScaling', 'Ray Depth Drift Limit and the small offsets in the depth comparisons are written',
     'The small offsets in the depth comparisons (the thickness search, the contact tests) are written'),
    ('ThinObjectScale', 'Higher = thin objects get a wider hit band (rays hit them more easily). Lower = rays pass behind them more '
     'easily.', 'Higher = objects block as if deeper (longer shadows behind thin ones). Lower = light passes behind them more '
     'easily.'),
    ('ObjectThickness', " The ray's own step and the surface slope add on top of it, and Max Hit Thickness limits the total.\\n"
     "Raise it if rays pass through thin objects and miss them. Too high and rays hit surfaces from far behind them (dark halos). If "
     "it is equal to or above Max Hit Thickness, Max Hit Thickness decides and this changes nothing.",
     "\\nRaise it if light passes behind objects that should block it (a wall or a pillar with too little shadow). Too high and "
     "objects shade surfaces far behind them (dark halos)."),
    ('SilhouetteAngle', '(cascades, the full-resolution geometry of the upsample and the Shadow)',
     '(the effect-resolution geometry and the full-resolution normal of the Shadow)'),
]


def edit_tooltips(text):
    for name, old, new in TOOLTIP_EDITS:
        u = next(u for u in parse_uniforms(text) if u['name'] == name)
        d = text[u['start']:u['end']]
        flat = re.sub(r'"\s*\n\s*"', '', d)            # one string per tooltip, as the source splits them over lines
        if old not in flat:
            fail('tooltip of %s changed: %s' % (name, old))
        text = text[:u['start']] + flat.replace(old, new) + text[u['end']:]
    u = next(u for u in parse_uniforms(text) if u['name'] == 'ShadowAmount')
    d = text[u['start']:u['end']]
    if 'ui_min = -1.0;' not in d:
        fail('Shadow Amount range changed')
    text = text[:u['start']] + d.replace('ui_min = -1.0;', 'ui_min = 0.0;') + text[u['end']:]
    left = [u['name'] for u in parse_uniforms(text) if re.search(r'\bGI\b|cascade|bounce', u['annotations'])
            and u['name'] not in ('ShadowPenumbra', 'ImageDarkening')]
    if left:
        fail('tooltips still about the GI: ' + ' '.join(left))
    return text


def rename(text):
    text = re.sub(r'\bCRCGIV3_', 'CTAO_', text)
    text = re.sub(r'\bCRCGI_', 'CTAO_', text)
    return text


def format_ui(text):
    import textwrap

    def wrap_tooltip(match):
        raw = ''.join(re.findall(r'"((?:[^"\\]|\\.)*)"', match.group(1)))
        lines = []
        for line in raw.split(r'\n'):
            lines.extend(textwrap.wrap(line, 92, break_long_words=False, break_on_hyphens=False) or [''])
        return 'ui_tooltip = "' + r'\n'.join(lines) + '";'
    for u in reversed(parse_uniforms(text)):
        d = text[u['start']:u['end']]
        d = re.sub(r'ui_tooltip\s*=\s*((?:"(?:[^"\\]|\\.)*"\s*)+);', wrap_tooltip, d)
        if u['name'] not in BASIC and re.search(r'\bui_label\s*=', d):
            d = re.sub(r'(ui_label\s*=\s*")([^"]*)(")', r'\1\2 (ADV)\3', d)
            if not re.search(r'\bhidden\s*=', d):
                close = d.rindex('>')
                d = d[:close] + '#if !CRCGI_ADVANCED_SETTINGS\n    hidden = true;\n#endif\n' + d[close:]
        text = text[:u['start']] + d + text[u['end']:]
    shown = {}
    for u in parse_uniforms(text):
        d = text[u['start']:u['end']]
        c = re.search(r'ui_category\s*=\s*"([^"]*)"', d)
        if c and re.search(r'\bui_label\s*=', d):
            shown[c.group(1)] = shown.get(c.group(1), False) or u['name'] in BASIC
    for category, any_basic in shown.items():
        if not any_basic and '(ADV)' not in category:
            text = text.replace('ui_category = "%s";' % category, 'ui_category = "%s (ADV)";' % category)
    return text


def build(src):
    src = trimmed_prep(src)
    marker = '\n// ----------------------------------------------------------------------------\n// Technique:'
    k = src.index(marker)
    src = src[:k] + '\n' + CTAO_CODE + src[k:]
    k = src.index('// ============================================================================\n// SECTION: Debug\n')
    src = src[:k] + CTAO_UNIFORMS + '\n' + src[k:]
    u = next(u for u in parse_uniforms(src) if u['name'] == 'ShadowAmount')   # Image Darkening right below Shadow Amount
    src = src[:u['end']] + '\n' + CTAO_IMAGE.strip('\n') + src[u['end']:]
    conds = Conditions(src)
    chunks = chunks_of(src, conds)
    roots = set(ROOT_PASSES) | {'PS_KeepGeo', 'PS_KeepLuma', 'PS_KeepCam', 'PS_KeepShadow', 'PS_CTAO', 'ImageDarkening',
                                'CTAODebugView', 'framecount'}
    uniforms = {u['name']: u for u in parse_uniforms(src)}
    need = closure(src, chunks, roots, stop=set())
    fixed = sorted(n for n in need if n in uniforms and n not in KEEP | {'ImageDarkening', 'CTAODebugView', 'framecount'})
    for n in fixed:                                            # a fixed setting pulls in nothing (it is a constant)
        need.discard(n)
    need = closure(src, chunks, roots | {n for n in need}, stop=set(fixed))
    return src, chunks, need, fixed, uniforms


def emit(src, chunks, need, fixed, uniforms):
    tun = src[src.index('#ifndef CRCGI_RESOLUTION_DIVISOR'):src.index('#define RC_HALF_W')]
    tunables = set(re.findall(r'#ifndef (\w+)', tun))
    pieces = sorted((a, b, c) for n in need for (a, b, c) in chunks[n] if n not in uniforms and n not in tunables)
    body = []
    seen = set()
    for a, b, c in pieces:
        if (a, b) in seen:
            continue
        seen.add((a, b))
        text = src[a:b].rstrip('\n') + '\n'
        body.append(('#if %s\n%s#endif\n' % (c, text)) if c else text)
    # constants for the GI's settings the borrowed code reads (CRCGI's defaults)
    consts = []
    for n in fixed:
        u = uniforms[n]
        ty, default = u['type'], u['default'] or '0'
        consts.append('static const %s %s = %s;' % (ty, n, default))
    # the settings, in the source's order, with its section headings
    ui = []
    last_section = None
    for u in sorted((uniforms[n] for n in need if n in uniforms and n != 'framecount'), key=lambda u: u['start']):
        sec = src.rfind('// SECTION: ', 0, u['start'])
        title = src[sec + 12:src.index('\n', sec)] if sec >= 0 else ''
        if title != last_section:
            ui.append('\n// ============================================================================\n// SECTION: %s\n'
                      '// ============================================================================\n' % title)
            last_section = title
        ui.append(src[u['start']:u['end']] + '\n')
    ui_text = format_ui(edit_tooltips(''.join(ui)))
    ui_text = ui_text.replace('"Hit Detection (ADV)"', '"Object Thickness (ADV)"')   # CTAO has no ray hits
    # preprocessor tunables CTAO uses
    tun = src[src.index('#ifndef CRCGI_RESOLUTION_DIVISOR'):src.index('#define RC_HALF_W')]
    blocks = re.findall(r'(?:^//[^\n]*\n)*#ifndef (\w+)\n.*?\n#endif\n', tun, re.S | re.M)
    code = ''.join(body) + ui_text
    tun_out = []
    for m in re.finditer(r'#ifndef (\w+)\n.*?\n#endif\n', tun, re.S):
        if re.search(r'\b%s\b' % m.group(1), code) and m.group(1) not in ('CRCGI_ADVANCED_SETTINGS', 'CRCGI_EDGE_AA'):
            tun_out.append(m.group(0))
    adv = re.search(r'#ifndef CRCGI_ADVANCED_SETTINGS\n.*?\n#endif\n', tun, re.S).group(0)
    return body, consts, ui_text, tun_out, adv


def technique():
    p = lambda name, ps, rt: '    pass %-13s { VertexShader = PostProcessVS; PixelShader = %s; %s }\n' % (name, ps, rt)
    t = ['technique CTAO <\n',
         '    ui_label = "CTAO";\n',
         '    ui_tooltip = "Chord-Thickness Ambient Occlusion: the Shadow of CRCGI on its own. Places more enclosed than their surroundings\\n"\n',
         '                 "get darker; objects block only as deep as their measured thickness, so light passes behind thin ones.";\n',
         '>\n{\n']
    t.append(p('Luma', 'PS_Luma', 'RenderTarget = CTAO_Luma;'))
    for i in (3, 2, 1, 0):
        t.append(p('Flow%d' % i, 'PS_Flow%d' % i, 'RenderTarget = CTAO_Flow%d;' % i))
    t.append(p('CamSamples', 'PS_CamSamples', 'RenderTarget = CTAO_CamSamples;'))
    t.append(p('CamMotion', 'PS_CamMotion', 'RenderTarget = CTAO_CamState;'))
    t.append(p('GeoFull', 'PS_GeoFull', 'RenderTarget = CTAO_GeoFull;'))   # before Prep: Prep reads its normals
    t.append(p('Prep', 'PS_Prep', 'RenderTarget0 = CTAO_GeoZ; RenderTarget1 = CTAO_GeoN; RenderTarget2 = CTAO_Thin;'))
    for i in (1, 2, 3):
        t.append(p('Pyr%d' % i, 'PS_Pyr%d' % i, 'RenderTarget = CTAO_Pyr%d;' % i))
    t.append(p('ContactVB', 'PS_ContactVB', 'RenderTarget = CTAO_ContactVB;'))
    t.append(p('Contact', 'PS_Contact', 'RenderTarget = CTAO_ContactAcc;'))
    t.append('#if CTAO_SHADOW_DENOISER == 1\n')
    t.append(p('ContactFilter', 'PS_ContactFilter', 'RenderTarget = CTAO_ContactFilt;'))
    t.append('#else\n')
    t.append(p('ContactTemp', 'PS_ContactTemporal', 'RenderTarget = CTAO_ContactTemporal;'))
    t.append(p('ContactBH', 'PS_ContactBH', 'RenderTarget = CTAO_ContactT1;'))
    t.append(p('ContactBV', 'PS_ContactBV', 'RenderTarget = CTAO_ContactT2;'))
    t.append('#endif\n')
    t.append(p('Apply', 'PS_CTAO', ''))
    t.append('    // last frame\'s textures, after everything that reads them\n')
    t.append(p('KeepGeo', 'PS_KeepGeo', 'RenderTarget = CTAO_GeoPrev;'))
    t.append(p('KeepLuma', 'PS_KeepLuma', 'RenderTarget = CTAO_LumaPrev;'))
    t.append(p('KeepCam', 'PS_KeepCam', 'RenderTarget = CTAO_CamStatePrev;'))
    t.append('#if CTAO_SHADOW_DENOISER == 1\n')
    t.append(p('KeepShadow', 'PS_KeepShadow', 'RenderTarget = CTAO_ContactFiltPrev;'))
    t.append('#else\n')
    t.append(p('KeepShadow', 'PS_KeepShadow', 'RenderTarget = CTAO_ContactHist;'))
    t.append('#endif\n}\n')
    return ''.join(t)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(REPO, 'Pixel Shaders')
    src = open(SOURCE, encoding='utf-8').read()
    src, chunks, need, fixed, uniforms = build(src)
    body, consts, ui_text, tun_out, adv = emit(src, chunks, need, fixed, uniforms)
    fx = [HEADER, '#include "ReShade.fxh"\n\n',
          '#if __RENDERER__ < 0xa000\n'
          '    #error "CTAO needs Direct3D 10 or later, OpenGL or Vulkan (the visibility bitmask uses integer bit operations, which Direct3D 9 '
          'does not have). Run Direct3D 8 and 9 games through DXVK, with ReShade installed for Vulkan."\n'
          '#endif\n\n',
          '// ----------------------------------------------------------------------------\n'
          '// Preprocessor definitions (ReShade\'s "Preprocessor definitions"; the effect reloads when changed)\n'
          '// ----------------------------------------------------------------------------\n\n',
          ''.join(tun_out), adv, '\n',
          'uniform int framecount < source = "framecount"; >;\n',
          ui_text, '\n',
          '// ----------------------------------------------------------------------------\n'
          '// CRCGI settings the Shadow\'s geometry and motion code reads that belong to CRCGI\'s GI: fixed at CRCGI\'s defaults\n'
          '// ----------------------------------------------------------------------------\n',
          '\n'.join(consts) + '\n',
          '#define CRCGI_EDGE_AA 0                // CRCGI\'s edge anti-aliasing belongs to its composite\n\n',
          ''.join(body), '\n', technique()]
    text = rename(''.join(fx))
    text = re.sub(r'\n{3,}', '\n\n', text)
    print('settings kept %d, fixed %d: %s' % (len(parse_uniforms(ui_text)), len(fixed), ' '.join(fixed)))
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, 'CTAO.fx'), 'w', encoding='utf-8', newline='\n') as f:
        f.write(text)
    print('wrote', os.path.join(out, 'CTAO.fx'), len(text.split('\n')), 'lines')


HEADER = """/*
    CTAO (Chord-Thickness Ambient Occlusion) - screen space contact shadowing for ReShade

    The Shadow of CRCGI (Compensated Radiance Cascade Global Illumination) on its own, as one plain effect: no add-on, no GI.
    Places more enclosed than their surroundings (crevices, corners, the foot of an object) get darker, and an object blocks light
    only as deep as its measured thickness, so light passes behind a pole, a leaf or a railing instead of being cut off by it.

    HOW IT WORKS
    - Geometry: at the effect's resolution (CTAO_RESOLUTION_DIVISOR), each texel fits a robust plane to the full-resolution depths
      of a window around it, through the nearest surface of its own block: the depth at the texel centre, the normal, and how much
      of the window the surface covers (thin features are marked). Each surface's thickness is measured from its silhouette as a
      chord, 2 sqrt(d1 d2) from the distances to its opposite depth edges, and averaged over frames on the same surface.
    - Shadow Method:
        Visibility bitmask: in the manner of VBAO, slices through each probe, read both ways; every depth sample covers the angles
        from its front face to its back face (its measured thickness), kept as bits of a 32-sector mask; only what stands above the
        probe's tangent plane counts.
        Contact march: 8 rays per probe, a near segment over Shadow Contact Range and a far segment over Shadow Far Range against
        each surface's measured thickness.
        Bitmask + far march (default): the bitmask within its radius, the far march beyond it for ledges and overhangs, only along
        the directions the bitmask left open, so no corner is darkened twice.
    - Shadow Penumbra: how far away the occluder was widens the filter's blur (as CRCGI's multibounce reads light over the penumbra
      of a ray), so contact lines stay sharp and shadows cast from further away soften.
    - Filter (Shadow Denoise): an unblurred history where the picture moved from (CTAO estimates the motion from the image),
      clamped to the spread of its neighbours on the same surface and shortened as the motion grows, and a blur of that history
      that is shown but never fed back; upsampled on depth and compared with its surroundings, so only places more enclosed than
      their surroundings change.

    LIMITS
    - ReShade has no camera matrices: positions come from linear depth and the Field of View (set it, or let Automatic Field of
      View estimate it), motion from image matching.
    - Only what is on screen can occlude.

    Generated by tools/ctao/make_ctao.py in the CRCGI repository from CRCGI's source, so CTAO's Shadow is CRCGI's.
*/

"""


if __name__ == '__main__':
    main()

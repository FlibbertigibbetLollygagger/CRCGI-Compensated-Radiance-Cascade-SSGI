#!/usr/bin/env python3
"""Builds CTAO (Chord-Thickness Ambient Occlusion), the standalone occlusion offshoot of CRCGI, from the CRCGI source.

    python3 tools/ctao/make_ctao.py [output folder]       (default: "Standalone Bits" in the repository)

CTAO is CRCGI's Occlusion on its own, as one plain ReShade effect (no add-on): the geometry it needs (the depth plane fit, normals, the
chord thickness search and its history), the motion estimate its history follows, the field-of-view estimate, the two-stage visibility
bitmask (contact, then broad over measured geometry), the Occlusion filters and the resolve, applied to the picture. Everything is taken from
tools/compute-port/source/ (the stage files) by following what those passes use, so a change to CRCGI's Occlusion reaches CTAO
by running this again. Only the parts CTAO does differently are written here: the geometry pass without the GI's light pickup, the
copy that keeps last frame's geometry, the composite, the debug views and the settings CRCGI's GI owns (fixed to their defaults).
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'compute-port'))
from fxsource import Conditions, IDENT, function_spans, line_of, load_source, parse_uniforms   # noqa: E402
from pixel_camera import split_camera_fit   # noqa: E402

REPO = os.path.normpath(os.path.join(HERE, '..', '..'))


def fail(msg):
    sys.exit('make_ctao: ' + msg)


def chunks_of(text, conds):
    """name -> [(start, end, condition)]: functions, static consts, #defines, textures, samplers, uniforms."""
    chunks = {}

    def add(name, a, b):
        chunks.setdefault(name, []).append((a, b, conds.at_line[line_of(text, a)]))

    for name, spans in function_spans(text).items():
        for a, b in spans:
            sig = re.compile(r'\b%s\s*\(' % name).search(text, a).start()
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
    # Only the GI depth pyramid reads the separate plane. CTAO reads depth from GeoN.z.
    f = f.replace('out float4 geoZ : SV_Target0, out float4 geoN : SV_Target1,', 'out float4 geoN : SV_Target0,')
    f = f.replace('    geoZ = float4(zc, 0, 0, 1);\n', '').replace('thinOut : SV_Target2', 'thinOut : SV_Target1')
    if 'geoZ' in f:
        fail('Unexpected GI plane in CTAO Prep')
    return src[:a] + f + src[b:]


CTAO_CODE = r"""
// The picture's average brightness, for the emitter test (CRCGI's screen statistics, without the rest).
float4 PS_CTAOStats(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn()) discard;
    float sum = 0.0, n = 0.0;
    [loop]
    for (int k = 0; k < 144; k++)
    {
        float2 u = (float2(float(k % 16), float(k / 16)) + 0.5) / float2(16.0, 9.0);
        if (tex2Dlod(sGeoN, float4(u, 0, 0)).z < SkyDepthThreshold)
        {
            float l = log(tex2Dlod(sLuma, float4(u, 0, 0)).r + 0.002);
            sum += l;
            n += 1.0;
        }
    }
    return float4(max((n > 0.5) ? exp(sum / n) - 0.002 : 0.1, 0.002), 1.0, 1.0, 0.0);
}
// ----------------------------------------------------------------------------
// CTAO: last frame's textures. CRCGI's add-on swaps each pair; a plain effect copies them, after everything that reads them.
// ----------------------------------------------------------------------------
float4 PS_KeepGeo(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GeometryOn()) discard; return tex2Dlod(sGeoN, float4(uv, 0, 0)); }
float4 PS_KeepLuma(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GeometryOn()) discard; return tex2Dlod(sLuma, float4(uv, 0, 0)); }
float4 PS_KeepCam(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GeometryOn()) discard; return tex2Dlod(sCamState, float4(uv, 0, 0)); }
float4 PS_KeepOcclusion(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!ContactOn()) discard; return tex2Dlod(sContactTemporal, float4(uv, 0, 0)); }

// ----------------------------------------------------------------------------
// The Occlusion as a factor on the picture (below 1 = darker): CRCGI's resolve without the GI it is otherwise merged into.
// The local transmittance T_c is the filtered Occlusion, upsampled on depth (each pixel takes the contact texels on its own surface),
// compared with the same quantity around the pixel (the ring of radius Occlusion Surround built by the Occlusion filter), three
// quarters open air, so only places more enclosed than their surroundings change: factor = (T_c / T_ref) ^ (2 x Occlusion Amount).
// ----------------------------------------------------------------------------
float CTAOFactor(float2 uv, float z)
{
    float occlusionFade = GetOcclusionDistanceFade(z);
    if (OcclusionAmount <= 0.0 || occlusionFade <= 0.001)
        return 1.0;
    float4 gf = GeoFullAtZ(uv, z);                       // this pixel's normal and thin mark
    float2 cs = ContactSample(uv, z);                // filtered transmittance, and the surround built by the Occlusion filter
    float Tc = cs.x;                // a thin pixel takes no occlusion (its probe may sit beside it)
    float Tref = max(lerp(cs.y, 1.0, 0.75), 0.25);
    float ratio = clamp(Tc / Tref, 0.0, 1.15);
    float contrast = 2.0 * OcclusionAmount;
    if (contrast > 1.0 && ratio < 1.0)
        contrast = 1.0 + (contrast - 1.0) * smoothstep(0.0, 0.2, 1.0 - ratio);
    return lerp(1.0, clamp(pow(max(ratio, 0.05), contrast), 0.0, 3.0), occlusionFade * (1.0 - gf.w));
}

float4 PS_CTAO(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn()) discard;
    float3 c = BackBufferWork(uv);
    float z = GetLinearDepth(uv);
    if (CTAODebugView == 2)
    {
        // Measured thickness: red = thin (well below Object Thickness), dark = as thick as Object Thickness or more.
        float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
        float cap = ObjectThickness * g.z;
        float th = min(g.w, cap);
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
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Image Darkening";
    ui_tooltip = "How much of the Occlusion reaches the picture. CRCGI darkens the game's image by 65 % of its Occlusion and lets its GI "
                 "do the rest; CTAO has no GI, so the default is the whole Occlusion. 0.65 matches what CRCGI does to the image alone.";
> = 1.0;
"""

CTAO_UNIFORMS = r"""
uniform int CTAODebugView <
    ui_category = "Debug"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Occlusion\0Thickness\0Normals\0Depth\0Motion\0Raw visibility\0";
    ui_label = "Debug View";
    ui_tooltip = "Occlusion: the factor on the picture (mid grey = no change, darker = occluded).\n"
                 "Thickness: the measured chord thickness (red = thin, so light passes behind it).\n"
                 "Normals: the full-resolution normal.\n"
                 "Depth: the linear depth the effect reads (check the depth buffer here first).\n"
                 "Motion: the motion estimate the history follows (grey = still, blue = rejected).\n"
                 "Raw visibility: this frame's Occlusion before its filter (white = open).";
> = 0;
"""

# Settings CTAO keeps (the Occlusion, the geometry it needs, its history, the field of view, the depth range, HDR decoding). Every
# other setting the borrowed code reads belongs to CRCGI's GI and is fixed at its CRCGI default.
KEEP = set("""
FieldOfView AutoFOV AutoFOVResponse AutoFOVStrictness SkyDepthThreshold HDRInputMode HDRPaperWhite
OcclusionDistanceCutoff OcclusionDistanceFadeWidth OcclusionAmount SkyOcclusionTolerance BitmaskSlices BitmaskSteps BroadSteps ContactRadiusTexels
BitmaskStepPower BitmaskThickness OcclusionPenumbra OcclusionSurroundTexels BroadRangeTexels BroadStrength ContactBiasTexels EmitterThreshold EmitterOcclusionInfluence
TemporalOn MotionRejection OcclusionTemporalFrames OcclusionBlur OcclusionDepthSharpness
DepthTolScaling DepthTolReference SilhouetteSearchSteps SilhouetteDepthGap ObjectThickness SilhouetteAngle
""".split())
BASIC = set('FieldOfView AutoFOV SkyDepthThreshold OcclusionAmount OcclusionPenumbra OcclusionDistanceCutoff ImageDarkening '
            'CTAODebugView TemporalOn'.split())
ROOT_PASSES = ['PS_Luma', 'PS_Flow3', 'PS_Flow2', 'PS_Flow1', 'PS_Flow0', 'PS_CamSamples', 'PS_CamSums0', 'PS_CamSums1', 'PS_CamMotion', 'PS_Prep',
               'PS_GeoFull', 'PS_CTAOStats', 'PS_ContactTiles', 'PS_ContactFlat', 'PS_Contact',
               'PS_ContactTemporal', 'PS_ContactBH', 'PS_ContactBV']


# CRCGI's tooltips speak of its GI; in CTAO the same settings only drive the Occlusion. (setting, CRCGI text, CTAO text); each must apply.
TOOLTIP_EDITS = [
    ('FieldOfView', 'Positions, normals and the paths rays take are rebuilt from depth with it.',
     'Positions and normals are rebuilt from depth with it, and every reach and thickness of the Occlusion follows from them.'),
    ('FieldOfView', 'Shader View > Normals', 'Debug View > Normals'),
    ('OcclusionAmount', 'CTAO View > Occlusion', 'Debug View > Occlusion'),
    ('ContactBiasTexels', 'CTAO View > Occlusion', 'Debug View > Occlusion'),
    ('AutoFOV', 'See Shader View > Field of View Estimate.', 'Check the result in Debug View > Normals.'),
    ('SkyDepthThreshold', 'Pixels at or beyond it get no GI, give no bounce, and rays pass through them.',
     'Pixels at or beyond it get no occlusion and never cast any.'),
    ('SkyDepthThreshold', 'Shader View > Linear Depth', 'Debug View > Depth'),
    ('SkyDepthThreshold', 'is treated as sky and gets no GI.', 'is treated as sky and gets no occlusion.'),
    ('SkyDepthThreshold', 'the sky edge gets lit.', 'the edge of the sky gets darkened.'),
    ('HDRInputMode', 'the GI is added there and it is encoded again, so highlights keep their range. The Tonemapper Conversion '
     'settings and Output Dither are not used in HDR, and Highlight Rolloff works up to HDR Peak Brightness.',
     'darkened there and encoded again, so highlights keep their range.'),
    ('HDRPaperWhite', 'Every threshold the shader measures (emitters, sky, pickup) treats this as 1.0, so match the game\'s own '
     'paper white or UI brightness setting. A wrong value shifts all of them.',
     'The image matching that follows the motion treats this as 1.0, so match the game\'s own paper white or UI brightness '
     'setting.'),
    ('OcclusionDistanceCutoff', ', the same way Max GI Distance fades the GI but set on its own', ''),
    ('OcclusionDistanceCutoff', 'Shader View > Linear Depth', 'Debug View > Depth'),
    ('OcclusionAmount', 'Below 0 the opposite: those places get more bounce light, as if the walls around them filled them with '
     'light (-1 strongest).', ''),
    ('OcclusionAmount', 'every occlusion pass is skipped (it costs nothing)', 'every occlusion pass returns at once (it costs almost nothing)'),
    ('BitmaskThickness', '(the same measurement the GI\'s rays use)', '(measured by the geometry pass)'),
    ('TemporalOn', 'Blends the GI and the Occlusion (lighting only, never the game image) with previous frames, moved with the motion '
     'and rejected where depth or light disagree. Each keeps its own history (GI Denoise and Occlusion Denoise below). The GI\'s runs '
     'on the raw light before its spatial filter; the cascades from Far Cascades: Accumulate From Cascade onwards also keep their '
     'own longer history. Off = every frame stands alone: the GI and the Occlusion are noisy, and the history settings below do '
     'nothing (the spatial filters still work).',
     'Blends the Occlusion (never the game image) with previous frames, moved with the motion and rejected where depth disagrees. '
     'Off = every frame stands alone and the Occlusion is noisier (Occlusion Blur still works).'),
    ('OcclusionTemporalFrames', ', separate from the GI\'s Frames Accumulated', ''),
    ('OcclusionBlur', ', separate from the GI denoise', ''),
    ('DepthTolScaling', 'Ray Depth Drift Limit and the small offsets in the depth comparisons are written',
     'The small offsets in the depth comparisons (the thickness search, the contact tests) are written'),
    ('ObjectThickness', " The ray's own step and the surface slope add on top of it, and Max Hit Thickness limits the total.\\n"
     "Raise it if rays pass through thin objects and miss them. Too high and rays hit surfaces from far behind them (dark halos). If "
     "it is equal to or above Max Hit Thickness, Max Hit Thickness decides and this changes nothing.",
     "\\nRaise it if light passes behind objects that should block it (a wall or a pillar with too little occlusion). Too high and "
     "objects shade surfaces far behind them (dark halos)."),
    ('SilhouetteAngle', '(cascades, the full-resolution geometry of the upsample and the Occlusion)',
     '(the effect-resolution geometry and the full-resolution normal of the Occlusion)'),
]


def edit_tooltips(text):
    # CRCGI's Denoiser section heads its Occlusion and GI groups with ui_text; CTAO has the Occlusion group only.
    text = re.sub(r'\n    ui_text = "[^"]*";', '', text)
    for name, old, new in TOOLTIP_EDITS:
        u = next(u for u in parse_uniforms(text) if u['name'] == name)
        d = text[u['start']:u['end']]
        flat = re.sub(r'"\s*\n\s*"', '', d)            # one string per tooltip, as the source splits them over lines
        if old not in flat:
            fail('tooltip of %s changed: %s' % (name, old))
        text = text[:u['start']] + flat.replace(old, new) + text[u['end']:]
    u = next(u for u in parse_uniforms(text) if u['name'] == 'OcclusionAmount')
    d = text[u['start']:u['end']]
    if 'ui_min = -1.0;' not in d:
        fail('Occlusion Amount range changed')
    text = text[:u['start']] + d.replace('ui_min = -1.0;', 'ui_min = 0.0;') + text[u['end']:]
    left = [u['name'] for u in parse_uniforms(text) if re.search(r'\bGI\b|cascade|bounce', u['annotations'])
            and u['name'] not in ('OcclusionPenumbra', 'ImageDarkening')]
    if left:
        fail('tooltips still about the GI: ' + ' '.join(left))
    return text


def rename(text):
    text = re.sub(r'\bCRCGIV50_', 'CTAO_', text)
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


def scene_always_has_depth(src):
    """CTAO has no screen statistics pass: every frame counts as having depth, with the depth tolerances from the settings alone."""
    m = re.search(r'bool SceneHasDepth\(\)\n\{\n.*?\n\}\n', src, re.S)
    if not m:
        fail('SceneHasDepth changed shape')
    src = src[:m.start()] + 'bool SceneHasDepth()\n{\n    return true;\n}\n' + src[m.end():]
    if src.count('max(DepthTolScaling, gDepthTolAuto)') != 1:
        fail('DepthTolScale changed shape')
    return src.replace('max(DepthTolScaling, gDepthTolAuto)', 'DepthTolScaling')


def build(src):
    src = trimmed_prep(src)
    # CTAO has no GI consumers. Keep debug geometry available with the effect disabled.
    src = src.replace('return GIOn() || OcclusionOn();', 'return OcclusionOn() || CTAODebugView != 0;')
    src = src.replace('return OcclusionAmount != 0.0;', 'return (OcclusionAmount != 0.0 && ImageDarkening > 0.0) || CTAODebugView == 6 || (CTAODebugView == 1 && OcclusionAmount != 0.0);')
    src = src.replace('return AutoFOV != 0 || DbgView() == 12;', 'return AutoFOV != 0;')
    src = re.sub(r'return TemporalOn \|\| Multibounce [^;]*;', 'return TemporalOn || AutoFOV != 0 || CTAODebugView == 5;', src)
    src = src.replace('if (!FlowNeeded() && AlbedoResponse <= 0.0)', 'if (!FlowNeeded())')
    # The emitter test reads the brightness of the picture itself (CTAO has no hit light buffer).
    old = '    float lum = tex2Dlod(sRad, float4(uv, 0, 0)).a;'
    if src.count(old) != 1:
        fail('ContactEmitter changed shape: ' + old)
    src = src.replace(old, '    float lum = tex2Dlod(sLuma, float4(uv, 0, 0)).r;')
    src = src.replace('float z = max(GeoDepth((float2(base', 'float z = max(CTAOGeoDepth((float2(base')
    # The share of open sky is for the cascades: CTAO has none, so its mask writes one target.
    for old, new in ((', out float4 sky : SV_Target1)', ')'), ('\n    sky = float4(skyOpen, 0, 0, 1);', '')):
        assert src.count(old) == 1, old
        src = src.replace(old, new)
    src = src.replace('float4 PS_ContactTiles(', 'float CTAOGeoDepth(float2 uv) { return tex2Dlod(sGeoN, float4(uv, 0, 0)).z; }   // the one depth CTAO keeps\nfloat4 PS_ContactTiles(')
    src = src.replace('effect resolution (GI, cascades, denoise)', 'geometry resolution')
    src = scene_always_has_depth(src)
    a = src.index('// ---- History persistence (pixel build) ----')     # CRCGI's own copies: CTAO keeps fewer (CTAO_CODE)
    src = src[:a] + src[src.index('technique CRCGI', a):]
    marker = '\n// ----------------------------------------------------------------------------\n// Technique:'
    k = src.index(marker)
    src = src[:k] + '\n' + CTAO_CODE + src[k:]
    k = src.index('// ============================================================================\n// SECTION: Debug\n')
    src = src[:k] + CTAO_UNIFORMS + '\n' + src[k:]
    u = next(u for u in parse_uniforms(src) if u['name'] == 'OcclusionAmount')   # Image Darkening right below Occlusion Amount
    src = src[:u['end']] + '\n' + CTAO_IMAGE.strip('\n') + src[u['end']:]
    conds = Conditions(src)
    chunks = chunks_of(src, conds)
    roots = set(ROOT_PASSES) | {'PS_KeepGeo', 'PS_KeepLuma', 'PS_KeepCam', 'PS_KeepOcclusion', 'PS_CTAO', 'ImageDarkening',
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
         '    ui_tooltip = "Chord-Thickness Ambient Occlusion: the Occlusion of CRCGI on its own. Places more enclosed than their surroundings\\n"\n',
         '                 "get darker; objects block only as deep as their measured thickness, so light passes behind thin ones.";\n',
         '>\n{\n']
    t.append(p('Luma', 'PS_Luma', 'RenderTarget = CTAO_Luma;'))
    for i in (3, 2, 1, 0):
        t.append(p('Flow%d' % i, 'PS_Flow%d' % i, 'RenderTarget = CTAO_Flow%d;' % i))
    t.append(p('CamSamples', 'PS_CamSamples', 'RenderTarget = CTAO_CamSamples;'))
    t.append(p('CamSums0', 'PS_CamSums0', 'RenderTarget = CTAO_CamSums0;'))
    t.append(p('CamSums1', 'PS_CamSums1', 'RenderTarget = CTAO_CamSums1;'))
    t.append(p('CamMotion', 'PS_CamMotion', 'RenderTarget = CTAO_CamState;'))
    t.append(p('GeoFull', 'PS_GeoFull', 'RenderTarget = CTAO_GeoFull;'))   # before Prep: Prep reads its normals
    t.append(p('Prep', 'PS_Prep', 'RenderTarget0 = CTAO_GeoN; RenderTarget1 = CTAO_Thin;'))
    t.append(p('Stats', 'PS_CTAOStats', 'RenderTarget = CTAO_Lum;'))
    t.append(p('ContactTiles', 'PS_ContactTiles', 'RenderTarget = CTAO_ContactTiles;'))
    t.append(p('ContactFlat', 'PS_ContactFlat', 'RenderTarget = CTAO_ContactFlat;'))
    t.append(p('Contact', 'PS_Contact', 'RenderTarget = CTAO_ContactAcc;'))
    t.append(p('ContactTemporal', 'PS_ContactTemporal', 'RenderTarget = CTAO_ContactTemporal;'))
    t.append(p('ContactBH', 'PS_ContactBH', 'RenderTarget = CTAO_ContactT1;'))
    t.append(p('ContactBV', 'PS_ContactBV', 'RenderTarget = CTAO_ContactT2;'))
    t.append(p('Apply', 'PS_CTAO', ''))
    t.append('    // last frame\'s textures, after everything that reads them\n')
    t.append(p('KeepGeo', 'PS_KeepGeo', 'RenderTarget = CTAO_GeoPrev;'))
    t.append(p('KeepLuma', 'PS_KeepLuma', 'RenderTarget = CTAO_LumaPrev;'))
    t.append(p('KeepCam', 'PS_KeepCam', 'RenderTarget = CTAO_CamStatePrev;'))
    t.append(p('KeepOcclusion', 'PS_KeepOcclusion', 'RenderTarget = CTAO_ContactHist;'))
    t.append('}\n')
    return ''.join(t)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(REPO, 'Standalone Bits')
    src = split_camera_fit(load_source())
    src, chunks, need, fixed, uniforms = build(src)
    body, consts, ui_text, tun_out, adv = emit(src, chunks, need, fixed, uniforms)
    fx = ['#include "ReShade.fxh"\n\n',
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
          '// CRCGI settings the Occlusion\'s geometry and motion code reads that belong to CRCGI\'s GI: fixed at CRCGI\'s defaults\n'
          '// ----------------------------------------------------------------------------\n',
          '\n'.join(consts) + '\n',
          '#define CRCGI_EDGE_AA 0                // CRCGI\'s edge anti-aliasing belongs to its composite\n',
          ''.join(body), '\n', technique()]
    text = rename(''.join(fx))
    text = re.sub(r'\n{3,}', '\n\n', text)
    print('settings kept %d, fixed %d: %s' % (len(parse_uniforms(ui_text)), len(fixed), ' '.join(fixed)))
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, 'CTAO.fx'), 'w', encoding='utf-8', newline='\n') as f:
        f.write(text)
    print('wrote', os.path.join(out, 'CTAO.fx'), len(text.split('\n')), 'lines')


if __name__ == '__main__':
    main()

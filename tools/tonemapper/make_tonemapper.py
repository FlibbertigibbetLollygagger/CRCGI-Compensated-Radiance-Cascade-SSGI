#!/usr/bin/env python3
"""Builds the standalone tonemapper conversion effect from the CRCGI source.

    python3 tools/tonemapper/make_tonemapper.py [output folder]       (default: "Pixel Shaders" in the repository)

CRCGI's Tonemapper Conversion undoes the game's tonemapper on the SDR image and applies another one in its place (with the mid-grey
match, clipped-white protection, exposure, contrast and saturation controls and the output dither). This writes it as one plain
ReShade effect, CRCGI_Tonemapper.fx, with nothing of the GI or the Shadow in it. Everything is taken from
tools/compute-port/source/CRCGI_v3.source.fx by following what the conversion uses (the same dependency closure as
tools/ctao/make_ctao.py), so a change to a curve or its inverse in CRCGI reaches this effect by running the script again.
"""
import os
import re
import sys
import textwrap

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.normpath(os.path.join(HERE, '..', '..'))
sys.path.insert(0, os.path.join(REPO, 'tools', 'compute-port'))
sys.path.insert(0, os.path.join(REPO, 'tools', 'ctao'))
from fxsource import Conditions, parse_uniforms   # noqa: E402
from make_ctao import chunks_of, closure            # noqa: E402

SOURCE = os.path.join(REPO, 'tools', 'compute-port', 'source', 'CRCGI_v3.source.fx')

# The settings the effect shows. Every other setting the conversion code reads is fixed at CRCGI's default: the conversion is
# always on here, HDR output is passed through untouched (the conversion is SDR only, as in CRCGI).
KEEP = set("""
GameTonemap OutputTonemap MatchMidGrey KeepClippedWhites TMDither InputExposure OutputExposure OutputContrast OutputSaturation
ReinhardWhite HableShoulder HableToe HableWhite GT7Shoulder GT7LinearSection GT7Toe UchContrast UchLinearStart UchLinearLength
UchToe AgXLook
""".split())
BASIC = {'GameTonemap', 'OutputTonemap', 'OutputExposure', 'OutputContrast', 'OutputSaturation', 'MatchMidGrey'}
FIXED_VALUES = {'ConvertTonemapper': 'true', 'PickupAfterConversion': 'false'}
ROOTS = ['PS_TM', 'ConvertTone', 'TMDitherApply', 'BackBufferWork', 'WorkToOut', 'SignalIsHDR']


def fail(msg):
    sys.exit('make_tonemapper: ' + msg)


APPLY = r"""
// ----------------------------------------------------------------------------
// The conversion on the picture: undo the Input Tonemapper, apply the Output Tonemapper (CRCGI's ConvertTone), dither. HDR output
// passes through untouched.
// ----------------------------------------------------------------------------
float4 PS_TMApply(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    float3 c = BackBufferWork(uv);
    if (SignalIsHDR())
        return float4(WorkToOut(c), 1.0);
    return float4(WorkToOut(TMDitherApply(ConvertTone(c), pos.xy)), 1.0);
}
"""

HEADER = """/*
    CRCGI Tonemapper Conversion - swaps a game's tonemapper for another one, for ReShade

    The image of an SDR game is the scene light pushed through the game's tonemapper curve. This effect undoes that curve (the
    Input Tonemapper: pick the one the game uses) and applies another one in its place (the Output Tonemapper), so a game can get a
    different highlight roll-off, toe and saturation behaviour without touching its lighting. Match Mid-Grey keeps the overall
    brightness where it was; Keep Clipped Whites stops the new curve from greying out what the game drew as pure white; the output
    is dithered so the round trip through 8 bits does not band.

    Set the Output Tonemapper equal to the Input Tonemapper first: the picture must come back unchanged. If it does not, the Input
    Tonemapper (or Input Exposure) is not the game's.

    This is the Tonemapper Conversion of CRCGI (Compensated Radiance Cascade Global Illumination) on its own: CRCGI_v3.fx does the
    same before it adds its light. Use one or the other, not both. HDR output (scRGB, HDR10) is passed through unchanged.

    Generated from CRCGI's source by tools/tonemapper/make_tonemapper.py.
*/

"""


def format_ui(text):
    def wrap_tooltip(match):
        raw = ''.join(re.findall(r'"((?:[^"\\]|\\.)*)"', match.group(1)))
        lines = []
        for line in raw.split(r'\n'):
            lines.extend(textwrap.wrap(line, 92, break_long_words=False, break_on_hyphens=False) or [''])
        return 'ui_tooltip = "' + r'\n'.join(lines) + '";'
    for u in reversed(parse_uniforms(text)):
        d = text[u['start']:u['end']]
        d = re.sub(r'ui_tooltip\s*=\s*((?:"(?:[^"\\]|\\.)*"\s*)+);', wrap_tooltip, d)
        d = d.replace(' while Convert Tonemapper is on', '').replace('ui_category_closed = true', 'ui_category_closed = false')
        if u['name'] not in BASIC and re.search(r'\bui_label\s*=', d):
            d = re.sub(r'(ui_label\s*=\s*")([^"]*)(")', r'\1\2 (ADV)\3', d)
            close = d.rindex('>')
            d = d[:close] + '#if !TONEMAPPER_ADVANCED_SETTINGS\n    hidden = true;\n#endif\n' + d[close:]
        text = text[:u['start']] + d + text[u['end']:]
    return text


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(REPO, 'Pixel Shaders')
    src = open(SOURCE, encoding='utf-8').read()
    conds = Conditions(src)
    chunks = chunks_of(src, conds)
    uniforms = {u['name']: u for u in parse_uniforms(src)}
    need = closure(src, chunks, set(ROOTS), stop={'GIOn'})
    fixed = sorted(n for n in need if n in uniforms and n not in KEEP and n != 'framecount')
    need = closure(src, chunks, set(ROOTS) | {n for n in need if n in KEEP}, stop=set(fixed) | {'GIOn'})
    missing = KEEP - need
    if missing:
        fail('the conversion no longer reads ' + ' '.join(sorted(missing)))

    tun = src[src.index('#ifndef CRCGI_RESOLUTION_DIVISOR'):src.index('#define RC_HALF_W')]
    tunables = set(re.findall(r'#ifndef (\w+)', tun))
    used_tunables = sorted(n for n in need if n in tunables)
    if [n for n in used_tunables if n != 'BUFFER_COLOR_SPACE']:
        fail('the conversion reads preprocessor settings of CRCGI: ' + ' '.join(used_tunables))
    pieces = sorted({(a, b, c) for n in need if n not in uniforms and n not in tunables for (a, b, c) in chunks[n]})
    body = []
    for a, b, c in pieces:
        text = src[a:b].rstrip('\n') + '\n'
        body.append(('#if %s\n%s#endif\n' % (c, text)) if c else text)
    consts = []
    for n in fixed:
        u = uniforms[n]
        consts.append('static const %s %s = %s;' % (u['type'], n, FIXED_VALUES.get(n, u['default'] or '0')))
    ui = ''.join(src[uniforms[n]['start']:uniforms[n]['end']] + '\n\n'
                 for n in sorted((n for n in need if n in KEEP), key=lambda n: uniforms[n]['start']))
    ui = format_ui(ui)
    cs = re.search(r'#ifndef BUFFER_COLOR_SPACE\n.*?\n#endif\n', tun, re.S).group(0)
    fx = [HEADER, '#include "ReShade.fxh"\n\n',
          '#ifndef TONEMAPPER_ADVANCED_SETTINGS\n'
          '    #define TONEMAPPER_ADVANCED_SETTINGS 0   // 1 = also show the settings tagged (ADV): the curves\' own shapes\n'
          '#endif\n', cs, '\n',
          'uniform int framecount < source = "framecount"; >;\n\n',
          ui,
          '// CRCGI settings the conversion code reads that this effect does not show (fixed: the conversion is always on).\n',
          '\n'.join(consts) + '\n',
          'bool GIOn() { return false; }   // no GI here: the state pass runs for the conversion alone\n\n',
          ''.join(body), APPLY, '\n',
          'technique CRCGI_Tonemapper <\n'
          '    ui_label = "CRCGI Tonemapper Conversion";\n'
          '    ui_tooltip = "Undoes the game\'s tonemapper and applies another one (SDR only).";\n'
          '>\n{\n'
          '    pass State { VertexShader = PostProcessVS; PixelShader = PS_TM; RenderTarget = CRCGITM_TM; }\n'
          '    pass Apply { VertexShader = PostProcessVS; PixelShader = PS_TMApply; }\n'
          '}\n']
    text = ''.join(fx)
    text = re.sub(r'\bCRCGIV3_', 'CRCGITM_', text)
    text = re.sub(r'\n{3,}', '\n\n', text)
    if re.search(r'\bGI\b', ''.join(re.findall(r'ui_tooltip = "[^"]*"', text))):
        fail('a tooltip still speaks of the GI')
    os.makedirs(out, exist_ok=True)
    path = os.path.join(out, 'CRCGI_Tonemapper.fx')
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write(text)
    print('settings %d, fixed %d (%s); wrote %s' % (len(parse_uniforms(ui)), len(fixed), ' '.join(fixed), path))


if __name__ == '__main__':
    main()

"""Keep the probe apron each cascade needs, without padding to the farthest tile."""

import re

from fxsource import replace_once


def dimensions():
    values = []
    for level in range(6):
        tile = f'(CRCGI_BASE_TILE * {1 << level})'
        for axis in 'WH':
            # Gather can search two probes beyond its base index. Other direct readers search one.
            fringe = 3 if level == 0 else 1
            direct = f'((2 * RC_HALF_{axis} + {fringe} * {tile}) / (2 * {tile}) + 1)'
            needed = direct
            if level:
                # A child i can read parent floor((i - 0.5) / 2) + 1.
                inherited = f'((RC_PROBES_{axis}{level - 1} + 2) / 2)'
                needed = f'({direct} > {inherited} ? {direct} : {inherited})'
            full = f'(RC_TEX_{axis} / {tile})'
            values.append((f'RC_PROBES_{axis}{level}',
                           f'(CRCGI_PACK_CASCADES && {needed} < {full} ? {needed} : {full})'))
            values.append((f'RC_ATLAS_{axis}{level}', f'(RC_PROBES_{axis}{level} * {tile})'))
    return values


def pack_lookups(text):
    size = 'float2 CascadeAtlasSize(int level)\n{\n'
    for level in range(5):
        size += f'    if (level == {level}) return float2(RC_ATLAS_W{level}, RC_ATLAS_H{level});\n'
    size += '    return float2(RC_ATLAS_W5, RC_ATLAS_H5);\n}\n'
    text = replace_once(text, 'float4 FetchC0(', size + '\nfloat4 FetchC0(')
    text = replace_once(text, '(float2(texel) + 0.5) / CASC_SIZE, 0, 0)); }',
                         '(float2(texel) + 0.5) / CascadeAtlasSize(0), 0, 0)); }')
    text = replace_once(text, 'float2(RC_TEX_W / CascadeTile(level), RC_TEX_H / CascadeTile(level))',
                        'CascadeAtlasSize(level) / float(CascadeTile(level))')
    text = replace_once(text, 'int2(RC_TEX_W / Np - 1, RC_TEX_H / Np - 1)', 'int2(ProbeTableSize(level + 1)) - 1')
    text = text.replace('int2(RC_TEX_W / N - 1, RC_TEX_H / N - 1)', 'int2(ProbeTableSize(level)) - 1')
    text = replace_once(text, 'int2(RC_TEX_W / CRCGI_BASE_TILE - 1, RC_TEX_H / CRCGI_BASE_TILE - 1)',
                        'int2(P0_SIZE) - 1')
    text = replace_once(text, '(float2(pIdx[j2] * Np) + cc) / CASC_SIZE',
                        '(float2(pIdx[j2] * Np) + cc) / CascadeAtlasSize(level + 1)')
    text = text.replace('(float2(texel) + 0.5) / CASC_SIZE', '(float2(texel) + 0.5) / CascadeAtlasSize(level)')
    text = text.replace('(float2(tcell) + 0.5) / CASC_SIZE', '(float2(tcell) + 0.5) / CascadeAtlasSize(0)')
    return text

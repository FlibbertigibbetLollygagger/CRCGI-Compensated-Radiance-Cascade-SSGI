#!/usr/bin/env python3
"""Converts a CRCGI preset saved by ReShade for the 2.9 effect (or an unfinished v3 one) into a complete CRCGI v3 preset.

    python3 tools/preset_to_v3.py <source.ini> <output.ini>

What it does:
  - the technique line and the section become CRCGI_v3 / CRCGI_v3.fx (other effects of the preset are kept as they are);
  - every setting of CRCGI v3 is written, in the order ReShade writes them: the source's value where it has one, v3's default
    otherwise; values outside a slider's range are clamped and reported;
  - settings v3 no longer has are dropped and reported (Temperature Strength is a constant now, Denoise Mode was folded into Denoise
    Iterations earlier);
  - Debug View numbers above Hit Radiance Buffer move down by one (Cascade 3 Radiance is gone; a preset that showed it shows Off);
  - preprocessor definitions the add-on sets itself (CRCGI_ADDON_COMPUTE) or that are always on now (CRCGI_TILE_EDGE_AA) are dropped
    from PreprocessorDefinitions; the others are kept.

The settings and their defaults are read from tools/compute-port/source/CRCGI_v3.source.fx, so the script follows the effect.
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, 'compute-port'))
from fxsource import parse_uniforms   # noqa: E402

SOURCE = os.path.join(HERE, 'compute-port', 'source', 'CRCGI_v3.source.fx')
OLD_SECTIONS = ('CRCGI_v2_9_Beta.fx', 'CRCGI_v3.fx')
DROPPED_DEFINES = {'CRCGI_ADDON_COMPUTE', 'CRCGI_TILE_EDGE_AA'}


def ini_value(u):
    """A setting's default as ReShade writes it in a preset."""
    d = u['default'].strip()
    if u['type'] == 'bool':
        return '1' if d == 'true' else '0'
    if u['type'] in ('int', 'uint'):
        return str(int(float(d)))
    m = re.match(r'float[234]\((.*)\)$', d)
    parts = [p.strip() for p in m.group(1).split(',')] if m else [d]
    return ','.join('%f' % float(p) for p in parts)


def clamp_value(u, value, notes):
    rmin = re.search(r'ui_min\s*=\s*([-\d.]+)', u['annotations'])
    rmax = re.search(r'ui_max\s*=\s*([-\d.]+)', u['annotations'])
    if u['type'] == 'bool':
        return '1' if value.strip() not in ('0', 'false') else '0'
    vals = []
    for p in value.split(','):
        v = float(p)
        if rmin and v < float(rmin.group(1)):
            notes.append('%s: %s below the range, set to %s' % (u['name'], p, rmin.group(1)))
            v = float(rmin.group(1))
        if rmax and v > float(rmax.group(1)):
            notes.append('%s: %s above the range, set to %s' % (u['name'], p, rmax.group(1)))
            v = float(rmax.group(1))
        vals.append(str(int(round(v))) if u['type'] in ('int', 'uint') else '%f' % v)
    return ','.join(vals)


def convert(text):
    src = open(SOURCE, encoding='utf-8').read()
    uniforms = {u['name']: u for u in parse_uniforms(src) if 'ui_label' in u['annotations']}
    head, sections, current = [], {}, None
    for line in text.splitlines():
        m = re.match(r'^\[(.+)\]\s*$', line)
        if m:
            current = m.group(1)
            sections.setdefault(current, [])
            continue
        (sections[current] if current else head).append(line)
    notes = []
    old = next((s for s in OLD_SECTIONS if s in sections), None)
    if old is None:
        sys.exit('preset_to_v3: no [CRCGI_v2_9_Beta.fx] or [CRCGI_v3.fx] section')
    values = {}
    for line in sections.pop(old):
        if '=' in line:
            k, v = line.split('=', 1)
            values[k.strip()] = v.strip()
    out_head = []
    for line in head:
        if line.startswith('Techniques='):
            line = re.sub(r'CRCGI_v2_9_Beta@CRCGI_v2_9_Beta\.fx', 'CRCGI_v3@CRCGI_v3.fx', line)
        if line.startswith('TechniqueSorting='):
            line = re.sub(r'CRCGI_v2_9_Beta@CRCGI_v2_9_Beta\.fx', 'CRCGI_v3@CRCGI_v3.fx', line)
        out_head.append(line)
    defines = values.pop('PreprocessorDefinitions', '')
    kept = [d for d in defines.split(',') if d and d.split('=')[0] not in DROPPED_DEFINES]
    for d in defines.split(','):
        if d and d.split('=')[0] in DROPPED_DEFINES:
            notes.append('PreprocessorDefinitions: %s dropped (set by the add-on, or always on)' % d)
    if 'DebugView' in values:
        dv = int(values['DebugView'])
        values['DebugView'] = str(0 if dv == 7 else (dv - 1 if dv > 7 else dv))
    for name in sorted(set(values) - set(uniforms)):
        notes.append('%s: not a setting of v3, dropped' % name)
    lines = []
    if kept:
        lines.append('PreprocessorDefinitions=' + ','.join(kept))
    for name in sorted(uniforms):
        u = uniforms[name]
        v = clamp_value(u, values[name], notes) if name in values else ini_value(u)
        if name not in values:
            notes.append('%s: not in the source, v3 default %s' % (name, v))
        lines.append('%s=%s' % (name, v))
    out = '\n'.join(out_head).rstrip('\n') + '\n\n[CRCGI_v3.fx]\n' + '\n'.join(lines) + '\n'
    for name, body in sections.items():
        out += '\n[%s]\n' % name + '\n'.join(l for l in body if l.strip()) + '\n'
    return out, notes


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    with open(sys.argv[1], encoding='utf-8-sig') as f:
        text = f.read()
    if not re.search(r'^Techniques=', text, re.M):
        text = 'Techniques=CRCGI_v3@CRCGI_v3.fx\n\n[CRCGI_v3.fx]\n' + text   # a bare settings list
    out, notes = convert(text)
    with open(sys.argv[2], 'w', encoding='utf-8', newline='\n') as f:
        f.write(out)
    for n in notes:
        print(n)
    print('wrote', sys.argv[2])


if __name__ == '__main__':
    main()

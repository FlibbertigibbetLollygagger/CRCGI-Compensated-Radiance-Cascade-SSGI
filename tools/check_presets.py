#!/usr/bin/env python3
"""Checks every CRCGI v3 preset in presets/ against the effect, so no preset has to be checked by hand.

For each .ini with a [CRCGI_v3.fx] section: the technique line names CRCGI_v3@CRCGI_v3.fx, every setting of the effect is in the
preset, no setting is unknown to it, and every value is valid (bool 0/1, combo index in range, slider value inside ui_min..ui_max,
three components for colours). The settings are read from Pixel Shaders/CRCGI_v3.fx (the compute build's CRCGI_v3.fx has the same
ones). Presets of older versions of CRCGI are listed and skipped: their effects are not part of this repository.

usage: python3 tools/check_presets.py            (from the repository root; exits 1 on any problem)
"""
import glob
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, 'compute-port'))
from fxsource import parse_uniforms   # noqa: E402

ROOT = os.path.abspath(os.path.join(HERE, '..'))
EFFECT = os.path.join(ROOT, 'Pixel Shaders', 'CRCGI_v3.fx')
SECTION = 'CRCGI_v3.fx'
TECHNIQUE = 'CRCGI_v3@CRCGI_v3.fx'


def read(path):
    techniques, sections, cur = None, {}, None
    for line in open(path, encoding='utf-8-sig'):
        line = line.strip()
        m = re.match(r'^\[(.+)\]$', line)
        if m:
            cur = m.group(1)
            sections.setdefault(cur, {})
            continue
        if '=' not in line:
            continue
        k, v = line.split('=', 1)
        if cur is None and k == 'Techniques':
            techniques = v
        elif cur:
            sections[cur][k] = v
    return techniques, sections


def settings():
    out = {}
    for u in parse_uniforms(open(EFFECT, encoding='utf-8').read()):
        a = u['annotations']
        if 'ui_label' not in a:
            continue
        def num(key):
            m = re.search(r'\b' + key + r'\s*=\s*([-+]?[\d.]+)', a)
            return float(m.group(1)) if m else None
        items = re.search(r'ui_items\s*=\s*"([^"]*)"', a)
        out[u['name']] = dict(type=u['type'], min=num('ui_min'), max=num('ui_max'),
                              items=items.group(1).count('\\0') if items else None)
    return out


def check(vals, U):
    problems = []
    for k, d in U.items():
        if k not in vals:
            problems.append('%s: missing' % k)
            continue
        v = vals[k].strip()
        try:
            if d['type'] == 'bool':
                if v not in ('0', '1'):
                    problems.append('%s=%s: not 0 / 1' % (k, v))
            elif d['type'] == 'float3':
                parts = [float(x) for x in v.split(',')]
                if len(parts) != 3:
                    problems.append('%s=%s: needs 3 components' % (k, v))
            else:
                x = float(v)
                if d['items'] is not None and not (0 <= x < d['items']):
                    problems.append('%s=%s: no such item (0..%d)' % (k, v, d['items'] - 1))
                if d['min'] is not None and x < d['min'] - 1e-6:
                    problems.append('%s=%s: below %g' % (k, v, d['min']))
                if d['max'] is not None and x > d['max'] + 1e-6:
                    problems.append('%s=%s: above %g' % (k, v, d['max']))
        except ValueError:
            problems.append('%s=%s: not a number' % (k, v))
    for k in vals:
        if k not in U and k != 'PreprocessorDefinitions':
            problems.append('%s: unknown to CRCGI v3' % k)
    return problems


def main():
    U = settings()
    bad = checked = 0
    for f in sorted(glob.glob(os.path.join(ROOT, 'presets', '**', '*.ini'), recursive=True)):
        rel = os.path.relpath(f, ROOT)
        tech, sections = read(f)
        if SECTION not in sections:
            older = [s for s in sections if re.match(r'CRCGI_v.*\.fx$', s)]
            if older:
                print('skip  %s (%s)' % (rel, ', '.join(older)))
            continue
        checked += 1
        problems = check(sections[SECTION], U)
        if tech is None or TECHNIQUE not in [t.strip() for t in tech.split(',')]:
            problems.insert(0, 'Techniques=%s, expected %s' % (tech, TECHNIQUE))
        print(('FAIL  ' if problems else 'ok    ') + rel)
        for p in problems:
            print('      ' + p)
        bad += bool(problems)
    print('%d v3 presets checked, %d with problems (%d settings)' % (checked, bad, len(U)))
    sys.exit(1 if bad or checked == 0 else 0)


if __name__ == '__main__':
    main()

"""Writes the sweep that moves every setting to both ends of its slider, and reads the harness's answer: a setting that changes nothing
in any scene is dead (or needs a context this file does not give it).

    python tests/scene/sweep.py make FILE.fx SWEEP.txt [MAIN_SETTINGS...]
    python tests/scene/sweep.py read HARNESS_OUTPUT.txt ...
"""
import re
import sys
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'tools/compute-port'))
from fxsource import parse_uniforms   # noqa: E402

# Settings that only act together with another one.
CONTEXT = [(r'MultibounceSurfaceMatch', 'MultibounceAmount=2 RelitBias=0'), (r'HDRPickupBoost', 'GameTonemap=1'), (r'MatchMidGrey|KeepClippedWhites', 'ConvertTonemapper=1 OutputTonemap=4'),
           (r'(Blue|Red|Green)Filter(Hue|Width)', lambda m: '%sFilter=1' % m.group(1)), (r'DarkAreaThreshold', 'DarkAreaBoost=2'),
           (r'HeadroomFloor', 'GIHeadroomRolloff=1'), (r'DarkSurfacesBlock', 'SurfaceBounceThreshold=0.2'), (r'Bounce(Pivot|MaxGain)', 'BounceContrast=1.8'),
           (r'Reinhard\w+', 'ConvertTonemapper=1 OutputTonemap=0'), (r'Hable\w+', 'ConvertTonemapper=1 OutputTonemap=6'),
           (r'GT7\w+', 'ConvertTonemapper=1 OutputTonemap=5'), (r'Uch\w+', 'ConvertTonemapper=1 OutputTonemap=8'), (r'AgXLook', 'ConvertTonemapper=1 OutputTonemap=4'),
           (r'GameTonemap|OutputTonemap|MatchMidGrey|KeepClippedWhites|PickupAfterConversion|TMDither|InputExposure|Output\w+', 'ConvertTonemapper=1'),
           (r'HDRPickupRange', 'GameTonemap=1 HDRPickupBoost=1'), (r'HDRPaperWhite|HDRPeakNits', 'HDRInputMode=2'), (r'SkyCustomColor|SkyBlend', 'SkyColorSource=2 SkyColorInfluence=0.3'),
           (r'Sky(?!Depth|Occ)\w+|ProcessSkyColor', 'SkyColorInfluence=0.3'), (r'Relit\w+', 'RelitBias=1'), (r'RayDepthSlope', 'RayDepthModel=0'),
           (r'CascadeDebugMode', 'CascadeDebugLevel=2'), (r'DebugGain|DebugAlbedo', 'DebugView=1'), (r'DepthTolReference', 'DepthTolScaling=1'),
           (r'MergeVisibilityTolerance', 'MergeVisibility=1'), (r'MergeSkyTolerance', 'SkyColorInfluence=0.3'), (r'(GI|Occlusion)DistanceFadeWidth', lambda m: '%sDistanceCutoff=0.3' % m.group(1)), (r'DiffuseRoughness', 'DiffuseModel=1'), (r'ProbeNormalPower', 'ProbeWeightMode=0'),
           (r'CanvasPersistence', 'OffscreenCanvas=1'), (r'CanvasSpeedFade', 'OffscreenCanvas=2'), (r'NormalSmooth\w+', 'SmoothNormals=1'), (r'PerspectiveLift|RayDepthDriftLimit', 'RayDepthModel=1')]


def name_is_hue(name):
    return name.endswith('Hue')


def values(u, text):
    body = text[u['start']:u['end']]
    if re.search(r'\bsource\s*=', body):
        return []
    lo, hi = re.search(r'ui_min\s*=\s*([-\d.]+)', body), re.search(r'ui_max\s*=\s*([-\d.]+)', body)
    items = re.search(r'ui_items\s*=\s*"((?:[^"\\]|\\.)*)"', body)
    if name_is_hue(u['name']):
        return ['0.1', '0.6']   # 0 and 1 are the same hue
    if items:
        return [str(i) for i in range(len([x for x in items.group(1).split('\\0') if x]))]
    if ' bool ' in ' ' + body[:20]:
        return ['0', '1']
    if 'float3' in body[:20]:
        return ['%s,%s,%s' % ((x.group(1),) * 3) for x in (lo, hi) if x] or ['1,0,0', '0,0,1']
    return [lo.group(1), hi.group(1)] if lo and hi and re.match(r'[-\d.]+$', hi.group(1)) else ([lo.group(1), '6'] if lo else [])


def make(fx, out, main):
    text = Path(fx).read_text(encoding='utf-8')
    lines = [' '.join(main)]
    uniforms = parse_uniforms(text)
    names = {u['name'] for u in uniforms}
    for u in uniforms:
        name = u['name']
        extra = ''
        for pattern, context in CONTEXT:
            m = re.fullmatch(pattern, name)
            if m:
                extra = context(m) if callable(context) else context
                break
        extra = ' '.join(x for x in extra.split() if not x.startswith(name + '=') and x.split('=')[0] in names)
        for v in values(u, text):
            lines.append(' '.join(x for x in (*main, extra, '%s=%s' % (name, v)) if x))
    Path(out).write_text('\n'.join(lines) + '\n')


def read(files):
    # A value is compared with the setting's value before it (the run before it in the same file), so only that setting differs.
    seen, before = defaultdict(list), {}
    for f in files:
        for line in Path(f).read_text().splitlines():
            m = re.match(r'scene (\d+) mean ([\d.]+) max ([\d.]+) moved ([\d.]+)% step ([\d.]+) ms ([\d.]+) \| (.*)', line)
            if m and '=' in m.group(7):
                name, value = m.group(7).split()[-1].split('=')
                step = float(m.group(5)) if before.get((f, m.group(1))) == name else 0.0
                before[(f, m.group(1))] = name
                seen[name].append((m.group(1), value, step))
    spread = {name: max(r[2] for r in rows) for name, rows in seen.items()}
    for name in sorted(spread, key=spread.get):
        print('%-30s %.6f  %s' % (name, spread[name], '  '.join('s%s %s: %.6f' % r for r in seen[name][:8])))


if __name__ == '__main__':
    if sys.argv[1] == 'make':
        make(sys.argv[2], sys.argv[3], sys.argv[4:])
    else:
        read(sys.argv[2:])

"""Regression checks on the actual generated effect interfaces, pass gates and defaults."""
import hashlib
import json
from pathlib import Path
import re
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools/compute-port'))
import compile_kernels as ck
import fxsource
import settings
from manifest_py import Config, textures_and_passes

sections = ck.read_manifest(ck.INI)
textures, passes = textures_and_passes(sections)
defaults = dict(dict(sections)['UniformDefaults'])
pixel = ROOT / 'Pixel Shaders'
standalone = ROOT / 'Standalone Bits'


def active(**overrides):
    values = {k: float(v) for k, v in defaults.items() if ',' not in v}
    cfg = Config(sections, ck.defines_for({}), dict(values, **overrides))
    return {p['Name'] for p in passes if all(cfg.eval(expr) for expr in p['Conditions'])}


def numbers(value):
    s = value.replace('true', '1').replace('false', '0').replace('float3(', '').rstrip(')')
    return tuple(map(float, s.split(',')))


class Release(unittest.TestCase):
    def test_order(self):
        stages = sorted(Path(fxsource.SOURCE_DIR).glob('*.fxh'))
        self.assertEqual([x.name[:3] for x in stages], ['%02d_' % i for i in range(1, 48)])
        entry = (pixel / 'CRCGI_Pixel.fx').read_text(encoding='utf-8')
        modules = sorted(pixel.glob('*.fxh'))
        self.assertEqual(len(modules), 6)
        self.assertEqual(re.findall(r'#include "([^"]+)"', entry), [p.name for p in modules])
        self.assertEqual(len(list(pixel.glob('*.fx'))), 1)
        self.assertEqual({p.name for p in standalone.glob('*.fx')}, {'CTAO.fx', 'CRCGI_Tonemapper.fx'})

    def test_defaults(self):
        self.assertEqual(len(defaults), 215)
        self.assertEqual(hashlib.sha256(json.dumps(defaults, sort_keys=True).encode()).hexdigest(),
                         '4650a46a2bebda47e4c7c15f9d5c3e491849e969cbed35b0e63c5b87d717a1d8')
        for file in [ROOT / 'Compute Shader/CRCGI_Compute.fx', next(pixel.glob('*01_*.fxh')), *standalone.glob('*.fx')]:
            uniforms = fxsource.parse_uniforms(file.read_text(encoding='utf-8'))
            common = {u['name']: u['default'] for u in uniforms if u['name'] in defaults}
            if file.parent != standalone:
                self.assertEqual(set(common), set(defaults) - ({'FogDimsLighting', 'FogVeilFallback'} if file.parent == pixel else set()))
            else:
                self.assertGreaterEqual(len(common), 20)
            for k, v in common.items():
                self.assertEqual(numbers(v), numbers(defaults[k]), (file, k))

    def test_controls(self):
        d = dict(dict(sections)['Preprocessor'])
        for key, value in [('ADVANCED_SETTINGS', 0), ('EXPERT_MODE', 0), ('OCCLUSION_BLUR_STEP', 2),
                           ('RESOLUTION_DIVISOR', 4), ('OCCLUSION_DIVISOR', 2), ('SECONDARY_DIVISOR', 2)]:
            self.assertEqual(int(d['CRCGI_' + key]), value)
        self.assertEqual(settings.level('ConvertTonemapper', 'Setup'), 'adv')
        tiers = (ROOT / 'addon/UI/QualitySettings.cpp').read_text(encoding='utf-8')
        section = tiers.split('{ "Visual to Performance",')[1].split('{ "High End",')[0]
        self.assertIn('4, 2, 2, true', section)
        values = re.findall(r'\{ "(\w+)", ([\d.]+)f \}', section)
        self.assertEqual(len(values), 10)
        for k, v in values:
            self.assertEqual(float(defaults[k]), float(v), k)
        self.assertIn('p + "OCCLUSION_BLUR_STEP", "2"', tiers)

    def test_standalone_targets(self):
        for file in standalone.glob('*.fx'):
            text = file.read_text(encoding='utf-8')
            targets = set(re.findall(r'(?:RenderTarget\d*|Texture)\s*=\s*(\w+)\s*;', text))
            self.assertFalse(targets - set(re.findall(r'texture2D\s+(\w+)', text)))

    def test_gates(self):
        contact = {'Contact', 'ContactTemporal', 'ContactBH', 'ContactBV'}
        self.assertTrue(contact <= active())
        self.assertFalse(active(OcclusionAmount=0) & contact)
        self.assertEqual(active() - active(OcclusionBlur=0), {'ContactBH'})
        self.assertFalse(active(Intensity=0) & {'DepthPyramid', 'Pyr1', 'Pyr2', 'Pyr3', 'Gather', 'Cascade0'})
        self.assertTrue(contact <= active(Intensity=0))
        self.assertFalse(active(Intensity=0, OcclusionAmount=0, EdgeAA=0, ConvertTonemapper=0))
        self.assertNotIn('MBMap', active(MultibounceAmount=0))
        self.assertNotIn('Canvas', active(OffscreenCanvas=0))
        self.assertNotIn('SkyMap', active(SkyMapOn=0))
        self.assertNotIn('Edges', active(EdgeAA=0))
        for i in range(6):
            expected = {'Atrous%d' % j for j in range(i)} if i else {'Atrous4'}
            self.assertEqual({p for p in active(DenoiseIterations=i) if p.startswith('Atrous')}, expected)

    def test_diagnostics(self):
        self.assertEqual(textures['CRCGIV50_Lum']['Semantic'], 'CRCGI_LUM')
        nerds = (ROOT / 'addon/UI/NerdsInfo.hpp').read_text(encoding='utf-8')
        labels = re.findall(r'\{ "(\w+\*?)", "', nerds)
        for p in passes:
            self.assertTrue(any(p['Name'] == s or (s.endswith('*') and p['Name'].startswith(s[:-1])) for s in labels), p['Name'])


if __name__ == '__main__':
    unittest.main(verbosity=2)

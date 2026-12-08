#!/usr/bin/env python3
"""Compiles the kernels built into the add-on (addon/UIExclusion/MaskKernel.hpp: the UI mask and both UI previews, every color space the
previews convert from, and the For Nerds tab's pass inspector) with each compiler given, the way the add-on compiles them. Warnings
count as failures.

    python3 tools/compute-port/compile_addon_kernels.py [--fxc PATH] [--dxc PATH] [--glslang PATH --spirv-val PATH]

    fxc       cs_5_0 (Direct3D 11, and Direct3D 12 without dxcompiler.dll)
    dxc       cs_6_0 (Direct3D 12 with dxcompiler.dll)
    glslang   SPIR-V for Vulkan 1.1 with the add-on's register shifts (t +8, u +136, samplers in set 1), checked with spirv-val
"""
import argparse
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SOURCE = os.path.join(ROOT, 'addon', 'UIExclusion', 'MaskKernel.hpp')


def kernels():
    text = open(SOURCE, encoding='utf-8').read()
    out = {}
    for name in ('kMaskKernelSource', 'kPreviewKernelSource', 'kInspectKernelSource'):
        m = re.search(name + r'\[\] = R"\((.*?)\)";', text, re.S)
        if not m:
            sys.exit('%s not found in %s' % (name, SOURCE))
        out[name] = m.group(1)
    return out


def run(cmd):
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    return p.returncode, p.stdout


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--fxc')
    ap.add_argument('--dxc')
    ap.add_argument('--glslang')
    ap.add_argument('--spirv-val')
    a = ap.parse_args()
    if not (a.fxc or a.dxc or a.glslang):
        sys.exit('give at least one compiler')
    src = kernels()
    jobs = [('kMaskKernelSource', 'CS_UIMaskDelta', {})]
    for cs in range(5):
        jobs.append(('kPreviewKernelSource', 'CS_UIPreview', {'CRCGI_PREVIEW_SHADER': '0', 'CRCGI_PREVIEW_COLOR_SPACE': str(cs)}))
        jobs.append(('kPreviewKernelSource', 'CS_UIPreviewShader', {'CRCGI_PREVIEW_SHADER': '1', 'CRCGI_PREVIEW_COLOR_SPACE': str(cs)}))
    jobs.append(('kInspectKernelSource', 'CS_Inspect', {}))
    failures = total = 0
    with tempfile.TemporaryDirectory() as tmp:
        for name, entry, defines in jobs:
            path = os.path.join(tmp, name + '.hlsl')
            open(path, 'w', encoding='utf-8').write(src[name])
            label = entry + ''.join(' %s=%s' % kv for kv in defines.items())
            targets = []
            if a.fxc:
                targets.append(('fxc cs_5_0', [a.fxc, '/nologo', '/O3', '/T', 'cs_5_0', '/E', entry] +
                                sum((['/D', '%s=%s' % kv] for kv in defines.items()), []) + ['/Fo', os.path.join(tmp, 'o.dxbc'), path], None))
            if a.dxc:
                targets.append(('dxc cs_6_0', [a.dxc, '-T', 'cs_6_0', '-E', entry, '-HV', '2018'] +
                                sum((['-D', '%s=%s' % kv] for kv in defines.items()), []) + ['-Fo', os.path.join(tmp, 'o.dxil'), path], None))
            if a.glslang:
                spv = os.path.join(tmp, 'o.spv')
                targets.append(('glslang spir-v', [a.glslang, '-D', '-V', '--target-env', 'vulkan1.1', '-S', 'comp', '-e', entry, '-DCRCGI_SPIRV=1',
                                                   '--shift-texture-binding', '8', '--shift-UAV-binding', '136', '--shift-image-binding', '136'] +
                                ['-D%s=%s' % kv for kv in defines.items()] + [path, '-o', spv], spv))
            for tname, cmd, spv in targets:
                total += 1
                rc, out = run(cmd)
                lines = [l for l in out.splitlines() if l.strip() and os.path.basename(path) not in l.strip() and 'compilation succeeded' not in l.lower()]
                warn = [l for l in lines if 'warning' in l.lower()]
                if rc == 0 and spv and a.spirv_val:
                    rc, vout = run([a.spirv_val, '--target-env', 'vulkan1.1', spv])
                    lines += [l for l in vout.splitlines() if l.strip()]
                ok = rc == 0 and not warn
                failures += 0 if ok else 1
                print('%-5s %-16s %s' % ('ok' if ok else 'FAIL', tname, label))
                if not ok:
                    print('\n'.join('      ' + l for l in lines))
    print('%d compiles, %d failures' % (total, failures))
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())

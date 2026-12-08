#!/usr/bin/env python3
"""Static cost of compiled kernels: DXC compiles them (cs_6_0, as the add-on does on DirectX 12) and this counts the DXIL instructions
that cost the most per thread: transcendentals (exp, log, sqrt, rsqrt, sin, cos, tan; a pow is a log, a multiply and an exp), texture
samples and loads, and all instructions, and how many of the transcendentals and samples sit inside a loop (they run once per
iteration: per ray, per step). It runs no scene: it shows what a change does to the code each thread executes.

    python3 tools/compute-port/kernel_costs.py --dxc PATH [--kernels CS_ContactVB,CS_Cascade1 | all] [--define NAME=VALUE ...]
                                               [--save FILE] [--compare FILE]

--save writes the counts as JSON; --compare prints them next to a saved run (a change's before and after). The counts are of the
code as compiled, loops unrolled by the compiler included; a loop the compiler keeps is counted once, not per iteration (the
"in loops" columns say how much of the code is in one).
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.normpath(os.path.join(HERE, '..', '..'))
sys.path.insert(0, HERE)
from compile_kernels import HLSL, INI, defines_for, kernels_for, read_manifest   # noqa: E402

# dx.op.unary opcodes (DXIL.rst)
UNARY = {12: 'cos', 13: 'sin', 14: 'tan', 21: 'exp', 23: 'log', 24: 'sqrt', 25: 'rsqrt'}
DEFAULT_KERNELS = ['CS_Contact', 'CS_ContactVB', 'CS_Cascade0', 'CS_Cascade1', 'CS_Cascade2', 'CS_Cascade3', 'CS_Cascade4',
                   'CS_Prep', 'CS_GeoFull', 'CS_Gather']


def costs(dxc, kernel, defines):
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, 'k.ll')
        cmd = [dxc, '-T', 'cs_6_0', '-E', kernel, '-HV', '2018', '-D', 'USE_WAVE_INTRINSICS=1']
        for k, v in defines.items():
            cmd += ['-D', '%s=%s' % (k, v)]
        cmd += [HLSL, '-Fc', out]
        p = subprocess.run(cmd, capture_output=True, text=True)
        if p.returncode != 0:
            raise SystemExit('kernel_costs: %s did not compile:\n%s' % (kernel, p.stderr))
        text = open(out, encoding='utf-8').read()
    body = text[text.index('define void @'):]
    body = body[:body.index('\n}\n')]
    # Basic blocks and their predecessors ('; <label>:N  ; preds = %a, %b'); the entry block is '%0'.
    blocks, preds, order = {'0': []}, {'0': []}, ['0']
    cur = '0'
    for line in body.split('\n')[1:]:
        m = re.match(r'; <label>:(\d+)\s*(?:; preds = (.*))?$', line.strip())
        if m:
            cur = m.group(1)
            blocks[cur] = []
            preds[cur] = [x.strip().lstrip('%') for x in m.group(2).split(',')] if m.group(2) else []
            order.append(cur)
            continue
        blocks[cur].append(line.strip())
    # Blocks inside a loop: in a strongly connected component of more than one block, or one that branches to itself (Tarjan).
    succ = {b: [] for b in blocks}
    for b, ps in preds.items():
        for p in ps:
            if p in succ:
                succ[p].append(b)
    index, low, stack, on, in_loop, n = {}, {}, [], set(), set(), [0]
    sys.setrecursionlimit(100000)

    def strong(v):
        index[v] = low[v] = n[0]
        n[0] += 1
        stack.append(v)
        on.add(v)
        for w in succ[v]:
            if w not in index:
                strong(w)
                low[v] = min(low[v], low[w])
            elif w in on:
                low[v] = min(low[v], index[w])
        if low[v] == index[v]:
            comp = []
            while True:
                w = stack.pop()
                on.discard(w)
                comp.append(w)
                if w == v:
                    break
            if len(comp) > 1 or v in succ[v]:
                in_loop.update(comp)
    for b in order:
        if b not in index:
            strong(b)
    c = {'instructions': 0, 'sample': 0, 'load': 0, 'loop_transcendental': 0, 'loop_sample': 0}
    for name in UNARY.values():
        c[name] = 0
        c['loop_' + name] = 0
    for b in order:
        looped = b in in_loop
        for s in blocks[b]:
            if not s or s.startswith(';') or s.startswith('!'):
                continue
            c['instructions'] += 1
            m = re.search(r'@dx\.op\.unary\.f32\(i32 (\d+),', s)
            if m and int(m.group(1)) in UNARY:
                c[UNARY[int(m.group(1))]] += 1
                c['loop_' + UNARY[int(m.group(1))]] += looped
                c['loop_transcendental'] += looped
            if '@dx.op.sample' in s:
                c['sample'] += 1
                c['loop_sample'] += looped
            if '@dx.op.textureLoad' in s:
                c['load'] += 1
    return c


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--dxc', required=True)
    ap.add_argument('--kernels', default=','.join(DEFAULT_KERNELS))
    ap.add_argument('--define', action='append', default=[])
    ap.add_argument('--save')
    ap.add_argument('--compare')
    a = ap.parse_args()
    cfg = dict(x.split('=', 1) for x in a.define)
    defines = defines_for(cfg)
    names = a.kernels.split(',')
    if a.kernels == 'all':                     # every kernel this configuration runs (the manifest's pass conditions)
        names = list(dict.fromkeys(k for k, _ in kernels_for(read_manifest(INI), defines)))
    result = {k: costs(a.dxc, k, defines) for k in names}
    old = json.load(open(a.compare)) if a.compare else {}
    cols = ['instructions', 'sample', 'loop_sample', 'exp', 'log', 'sqrt', 'rsqrt', 'sin', 'cos', 'tan', 'loop_transcendental']
    print('%-18s' % 'kernel' + ''.join('%16s' % c.replace('loop_transcendental', 'in loops: trans').replace('loop_sample', 'in loops: smp') for c in cols))
    for k, c in result.items():
        row = '%-18s' % k
        for col in cols:
            if k in old:
                row += '%16s' % ('%d -> %d' % (old[k][col], c[col]) if old[k][col] != c[col] else str(c[col]))
            else:
                row += '%16d' % c[col]
        print(row)
    if a.save:
        with open(a.save, 'w') as f:
            json.dump(result, f, indent=1)


if __name__ == '__main__':
    main()

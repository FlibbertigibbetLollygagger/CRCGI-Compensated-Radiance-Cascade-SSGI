#!/usr/bin/env python3
"""Compiles every kernel of Compute Shader/CRCGI_Compute.hlsl for every target, over a matrix of preprocessor settings.

    python3 tools/compute-port/compile_kernels.py [--dxc PATH] [--glslang PATH] [--spirv-val PATH] [--fxc PATH] [--jobs N]
                                                  [--configs a,b] [--warnings-ok]

Targets (each one is skipped with a note when its compiler is not given):
    dxil-sm60-w0    DXC, cs_6_0, USE_WAVE_INTRINSICS=0 (the group-shared reduction)
    dxil-sm60-w1    DXC, cs_6_0, USE_WAVE_INTRINSICS=1 (DirectX 12 with dxcompiler.dll)
    spirv-glslang   glslang, Vulkan 1.1, wave intrinsics on (what the add-on runs on Vulkan), checked with spirv-val
    spirv-dxc       DXC -spirv, Vulkan 1.1, wave intrinsics on, checked with spirv-val
    dxbc-cs50       fxc /T cs_5_0 (DirectX 11 and the DirectX 12 fallback; the Windows SDK's fxc.exe, or a Wine wrapper)
    dxbc-cs40       DX10_CS4_COMPAT: must stop at the file's #error (Shader Model 5.0 is required). Checked with fxc /T cs_4_0 and
                    cs_4_1 when fxc is given, otherwise with DXC's preprocessor
    divisor-refusal CRCGI_RESOLUTION_DIVISOR 0, 3, 5, 6 and 8, and the contact and secondary divisors at 3 and 6, must stop at
                    their #error (the divisors are 1, 2 or 4; the contact and secondary divisors also take 0). DXC's preprocessor

The kernel list of each configuration comes from the manifest (pass Conditions); a pass whose condition depends on a setting (a
uniform) is compiled in every configuration. Every compiler diagnostic counts: the result line reports errors and warnings separately.

Many configurations leave a kernel's code as it is. With DXC and fxc such a kernel is compiled once and its result counts for all of
them: the source is preprocessed for each configuration, and two kernels are the same when everything their entry point can reach is.
The lightest kernel of every configuration is always compiled, so each one still goes through the compiler as a whole file.
--no-sharing compiles everything.
"""
import argparse
import hashlib
import os
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from manifest_py import Config, read_manifest, textures_and_passes   # noqa: E402

REPO = os.path.normpath(os.path.join(HERE, '..', '..'))
HLSL = os.path.join(REPO, 'Compute Shader', 'CRCGI_Compute.hlsl')
INI = os.path.join(REPO, 'Compute Shader', 'CRCGI_Compute.compute.ini')

CONFIGS = [
    ('default', {}),
    ('unfused', {'CRCGI_TILE_GEOFULL': '0', 'CRCGI_FUSE_PYRAMID': '0', 'CRCGI_FUSE_PROBE0': '0',
                 'BUFFER_WIDTH': '2560', 'BUFFER_HEIGHT': '1440'}),
    ('compute_options', {'CRCGI_SHARE_PROBE_DATA': '1', 'CRCGI_TILE_FLOW': '1', 'CRCGI_TILE_ATROUS': '1',
                         'CRCGI_PACK_CASCADES': '1', 'CRCGI_TILE_EDGE_AA': '1', 'CRCGI_FUSE_SKY': '1', 'CRCGI_ROW_GROUPS': '1',
                         'BUFFER_WIDTH': '1920', 'BUFFER_HEIGHT': '1152', 'CRCGI_RESOLUTION_DIVISOR': '2'}),
    ('shared_density200_cascades6', {'CRCGI_SHARE_PROBE_DATA': '1', 'CRCGI_PACK_CASCADES': '1',
                                 'CRCGI_PROBE_DENSITY': '200', 'CRCGI_CASCADES': '6',
                                 'BUFFER_WIDTH': '2560', 'BUFFER_HEIGHT': '1440'}),
    ('basic_settings', {'CRCGI_ADVANCED_SETTINGS': '0'}),
    # The default optimizations switched off (the baseline code paths they replace).
    ('optimizations_off', {'CRCGI_PACK_CASCADES': '0', 'CRCGI_TILE_EDGE_AA': '0'}),
    # Half precision (CRCGI_FP16) alone and with the optional compiled switches.
    ('fp16', {'CRCGI_FP16': '1'}),
    ('fp16_compute_options', {'CRCGI_FP16': '1', 'CRCGI_SHARE_PROBE_DATA': '1', 'CRCGI_TILE_FLOW': '1', 'CRCGI_TILE_ATROUS': '1',
                              'CRCGI_ROW_GROUPS': '1'}),
    ('canvas25', {'CRCGI_CANVAS_MARGIN': '25'}),
    # The add-on's Quality Presets: Handheld 4 / 4 / 2 (handheld_tier), Visual to Performance 4 / 2 / 2 ('default').
    ('handheld_tier', {'CRCGI_RESOLUTION_DIVISOR': '4', 'CRCGI_OCCLUSION_DIVISOR': '4', 'CRCGI_SECONDARY_DIVISOR': '2'}),
    ('tier_high_end', {'CRCGI_RESOLUTION_DIVISOR': '2', 'CRCGI_OCCLUSION_DIVISOR': '1', 'CRCGI_SECONDARY_DIVISOR': '1'}),
    ('tier_monster', {'CRCGI_RESOLUTION_DIVISOR': '1', 'CRCGI_OCCLUSION_DIVISOR': '1', 'CRCGI_SECONDARY_DIVISOR': '1'}),
    ('cascades4', {'CRCGI_CASCADES': '4'}),
    ('cascades5', {'CRCGI_CASCADES': '5'}),
    ('cascades7', {'CRCGI_CASCADES': '7'}),
    ('cascades8', {'CRCGI_CASCADES': '8'}),
    ('cascades8_unpacked_shared_div2', {'CRCGI_CASCADES': '8', 'CRCGI_PACK_CASCADES': '0', 'CRCGI_SHARE_PROBE_DATA': '1', 'CRCGI_RESOLUTION_DIVISOR': '2'}),
    ('density125', {'CRCGI_PROBE_DENSITY': '125'}),
    ('density150_cascades5', {'CRCGI_PROBE_DENSITY': '150', 'CRCGI_CASCADES': '5'}),
    ('div1', {'CRCGI_RESOLUTION_DIVISOR': '1'}),
    ('div2', {'CRCGI_RESOLUTION_DIVISOR': '2'}),
    ('div4', {'CRCGI_RESOLUTION_DIVISOR': '4'}),
    ('half_unfused_sky', {'CRCGI_RESOLUTION_DIVISOR': '2', 'CRCGI_CANVAS_MARGIN': '50', 'CRCGI_SECONDARY_DIVISOR': '1', 'CRCGI_FUSE_SKY': '0'}),
    ('nocanvas', {'CRCGI_CANVAS_MARGIN': '0'}),
    ('secondary0', {'CRCGI_SECONDARY_DIVISOR': '0'}),
    ('secondary1', {'CRCGI_SECONDARY_DIVISOR': '1'}),
    ('secondary4', {'CRCGI_SECONDARY_DIVISOR': '4'}),
    # Compile without the edge passes.
    ('edgeaa0', {'CRCGI_EDGE_AA': '0'}),
    ('hdr_scrgb', {'BUFFER_COLOR_SPACE': '2'}),
    ('hdr_pq', {'BUFFER_COLOR_SPACE': '3'}),
    ('res3840', {'BUFFER_WIDTH': '3840', 'BUFFER_HEIGHT': '2160'}),
    ('res1280_cascades4_div2', {'BUFFER_WIDTH': '1280', 'BUFFER_HEIGHT': '720', 'CRCGI_CASCADES': '4', 'CRCGI_RESOLUTION_DIVISOR': '2'}),
    ('res3440', {'BUFFER_WIDTH': '3440', 'BUFFER_HEIGHT': '1440'}),
    ('res2560', {'BUFFER_WIDTH': '2560', 'BUFFER_HEIGHT': '1440'}),
    ('res1366', {'BUFFER_WIDTH': '1366', 'BUFFER_HEIGHT': '768'}),
    ('res1280', {'BUFFER_WIDTH': '1280', 'BUFFER_HEIGHT': '720'}),
    ('depth_flags', {'RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN': '1', 'RESHADE_DEPTH_INPUT_IS_REVERSED': '0',
                     'RESHADE_DEPTH_INPUT_IS_LOGARITHMIC': '1', 'RESHADE_DEPTH_LINEARIZATION_FAR_PLANE': '500.0'}),
]
# Check every combination, including Follow effect.
CONFIGS += [('div%s_occ%s' % (r, o), {'CRCGI_RESOLUTION_DIVISOR': r, 'CRCGI_OCCLUSION_DIVISOR': o})
            for r in ('1', '2', '4') for o in ('0', '1', '2', '4')]

FORMAT_TOKEN = {'R8': 'r8', 'RG8': 'rg8', 'RGBA8': 'rgba8', 'R16F': 'r16f', 'RG16F': 'rg16f', 'RGBA16F': 'rgba16f', 'R32F': 'r32f',
                'RG32F': 'rg32f', 'RGBA32F': 'rgba32f', 'RGB10A2': 'rgb10a2'}


def defines_for(cfg):
    d = {'BUFFER_WIDTH': '1920', 'BUFFER_HEIGHT': '1080', 'BUFFER_COLOR_SPACE': '1'}
    d.update(cfg)
    d['BUFFER_RCP_WIDTH'] = '(1.0 / %s)' % d['BUFFER_WIDTH']
    d['BUFFER_RCP_HEIGHT'] = '(1.0 / %s)' % d['BUFFER_HEIGHT']
    return d


def kernels_for(sections, defines):
    textures, passes = textures_and_passes(sections)
    c = Config(sections, defines)
    out = []
    for p in passes:
        ok = True
        for cond in p['Conditions']:
            try:
                ok = ok and bool(c.eval(cond))
            except KeyError:
                pass                                    # a setting decides at run time: compile it
        if not ok:
            continue
        fmts = []
        for i in range(7):
            key = 'UAV%d' % i
            if key not in p:
                break
            cond = p.get(key + '.Condition')
            if cond and not c.eval(cond):
                break
            expr = textures[p[key]]['Format']
            fmts.append(FORMAT_TOKEN[expr] if expr in FORMAT_TOKEN else FORMAT_TOKEN[str(c.eval(expr))])
        out.append((p['Kernel'], fmts))
    return out


def run(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True)
    return r.returncode, (r.stdout + r.stderr)


TOKEN = re.compile(r'[A-Za-z_]\w*|[(){}\[\];]')
SPACE = re.compile(r'\s+')


class SourceParts:
    """The top-level declarations of a preprocessed source, and which of them an entry point can reach. A declaration is reached when a
    name it declares is used by a reached one; structs, buffers and typedefs always count."""

    def __init__(self, text):
        text = re.sub(r'(?m)^\s*#.*$', '', text)
        self.text, self.uses, self.where, self.always = [], [], {}, []
        begin = depth = paren = 0
        declares, uses = set(), set()

        def flush(end):
            nonlocal begin, declares, uses
            i = len(self.text)
            self.text.append(SPACE.sub(' ', text[begin:end]).strip())
            self.uses.append(uses)
            for d in declares:
                self.where.setdefault(d, []).append(i)
            if declares & {'struct', 'cbuffer', 'typedef'}:
                self.always.append(i)
            begin, declares, uses = end, set(), set()

        for m in TOKEN.finditer(text):
            w = m.group()
            if w in '([':
                paren += 1
            elif w in ')]':
                paren -= 1
            elif w == '{':
                depth += 1
            elif w == '}':
                depth -= 1
                if depth == 0 and not text[m.end():m.end() + 80].lstrip().startswith(';'):
                    flush(m.end())
            elif w == ';':
                if depth == 0 and paren == 0:
                    flush(m.end())
            else:
                uses.add(w)
                if depth == 0 and paren == 0:
                    declares.add(w)
        flush(len(text))
        # Type names and qualifiers stand in front of most declarations: they name none.
        self.where = {w: at for w, at in self.where.items()
                      if not re.fullmatch(r'(static|const|void|groupshared|register|numthreads|inline|precise|SamplerState|RWTexture2D|Texture2D'
                                          r'|(bool|int|uint|float|min16float)([1-4](x[1-4])?)?)', w)}

    def reached(self, entry):
        reached = set(self.always) | set(self.where[entry])
        todo = list(reached)
        while todo:
            for w in self.uses[todo.pop()]:
                for i in self.where.get(w, ()):
                    if i not in reached:
                        reached.add(i)
                        todo.append(i)
        return '\n'.join([entry] + [self.text[i] for i in sorted(reached)])


def dxc_preprocess_to(dxc, path):
    """DXC's arguments to preprocess into a file: '-P -Fi path' since it has -Fi, '-P path' before."""
    if dxc not in PREPROCESS_FI:
        PREPROCESS_FI[dxc] = '-Fi' in run([dxc, '-help'])[1]
    return ['-P', '-Fi', path] if PREPROCESS_FI[dxc] else ['-P', path]


PREPROCESS_FI = {}


def preprocess(target, defines, tools, path):
    """The source as the target's own compiler sees it with these defines (DXC and fxc)."""
    if target == 'dxbc-cs50':
        cmd = [tools['fxc'], '/nologo', '/D', 'USE_WAVE_INTRINSICS=0', '/D', 'CRCGI_FXC=1']
        for kv in defines.items():
            cmd += ['/D', '%s=%s' % kv]
        cmd += [HLSL, '/P', path]
    else:
        cmd = [tools['dxc'], '-T', 'cs_6_0', '-HV', '2018', '-D', 'USE_WAVE_INTRINSICS=' + target[-1]]
        for kv in defines.items():
            cmd += ['-D', '%s=%s' % kv]
        cmd += [HLSL] + dxc_preprocess_to(tools['dxc'], path)
    rc, out = run(cmd)
    if rc or not os.path.exists(path):
        raise SystemExit('%s: the source does not preprocess:\n%s' % (target, out))
    with open(path, encoding='utf-8', errors='replace') as f:
        return SourceParts(f.read())


def compile_one(target, kernel, fmts, defines, tools, tmp):
    dl = []
    for k, v in defines.items():
        dl.append('%s=%s' % (k, v))
    base = os.path.join(tmp, '%s_%s_%d' % (target, kernel, abs(hash(tuple(sorted(defines.items()))))))
    if target.startswith('dxil'):
        wave = '1' if target.endswith('w1') else '0'
        cmd = [tools['dxc'], '-T', 'cs_6_0', '-E', kernel, '-HV', '2018', '-D', 'USE_WAVE_INTRINSICS=' + wave]
        for x in dl:
            cmd += ['-D', x]
        cmd += [HLSL, '-Fo', base + '.dxil']
        rc, out = run(cmd)
        return rc, out
    if target == 'spirv-glslang':
        cmd = [tools['glslang'], '-D', '-V', '--target-env', 'vulkan1.1', '-S', 'comp', '-e', kernel, '-DUSE_WAVE_INTRINSICS=1',
               '-DCRCGI_SPIRV=1']
        for i, f in enumerate(fmts):
            cmd.append('-DCRCGI_UAV_FORMAT_%d=%s' % (i, f))
        for x in dl:
            cmd.append('-D' + x)
        cmd += [HLSL, '-o', base + '.spv']
        rc, out = run(cmd)
        out = '\n'.join(l for l in out.split('\n') if l.strip() and l.strip() != HLSL)
        if rc == 0:
            rc2, out2 = run([tools['spirv-val'], '--target-env', 'vulkan1.1', base + '.spv'])
            return rc2, out + out2
        return rc, out
    if target == 'spirv-dxc':
        cmd = [tools['dxc'], '-T', 'cs_6_0', '-E', kernel, '-HV', '2018', '-spirv', '-fspv-target-env=vulkan1.1',
               '-D', 'USE_WAVE_INTRINSICS=1', '-D', 'CRCGI_SPIRV=1']
        for i, f in enumerate(fmts):
            cmd += ['-D', 'CRCGI_UAV_FORMAT_%d=%s' % (i, f)]
        for x in dl:
            cmd += ['-D', x]
        cmd += [HLSL, '-Fo', base + '.spv']
        rc, out = run(cmd)
        if rc == 0:
            rc2, out2 = run([tools['spirv-val'], '--target-env', 'vulkan1.1', base + '.spv'])
            return rc2, out + out2
        return rc, out
    if target == 'dxbc-cs50':
        cmd = [tools['fxc'], '/nologo', '/O3', '/T', 'cs_5_0', '/E', kernel,
               '/D', 'USE_WAVE_INTRINSICS=0', '/D', 'CRCGI_FXC=1']
        for x in dl:
            cmd += ['/D', x]
        cmd += [HLSL, '/Fo', base + '.dxbc']
        return run(cmd)
    if target == 'dxbc-cs40':
        # The file refuses CS 4.x (no typed UAV stores there): DX10_CS4_COMPAT must stop at its #error.
        outs = []
        for profile in (['cs_4_0', 'cs_4_1'] if tools.get('fxc') else ['dxc-preprocess']):
            if profile.startswith('cs_'):
                cmd = [tools['fxc'], '/nologo', '/T', profile, '/E', kernel, '/D', 'DX10_CS4_COMPAT=1']
                for x in dl:
                    cmd += ['/D', x]
                cmd += [HLSL, '/Fo', base + '.cs4']
            else:
                cmd = [tools['dxc'], '-T', 'cs_6_0', '-E', kernel, '-D', 'DX10_CS4_COMPAT=1'] + dxc_preprocess_to(tools['dxc'], base + '.pp')
                for x in dl:
                    cmd += ['-D', x]
                cmd += [HLSL]
            rc, out = run(cmd)
            if 'needs Shader Model 5.0 or newer' not in out:
                return 1, 'DX10_CS4_COMPAT (%s) did not stop at the #error:\n%s' % (profile, out)
            outs.append(profile)
        return 0, ''
    if target == 'divisor-refusal':
        # Divisors are powers of two: every other value must stop at its #error (DXC's preprocessor is enough to see it).
        for name, value, message in REFUSED_DIVISORS:
            cmd = [tools['dxc'], '-T', 'cs_6_0', '-E', kernel] + dxc_preprocess_to(tools['dxc'], base + '.pp')
            for x in dl:
                if not x.startswith(name + '='):
                    cmd += ['-D', x]
            cmd += ['-D', '%s=%s' % (name, value), HLSL]
            rc, out = run(cmd)
            if message not in out:
                return 1, '%s=%s did not stop at its #error:\n%s' % (name, value, out)
        return 0, ''
    raise ValueError(target)


# Divisor values the kernels refuse, and the start of each #error message.
REFUSED_DIVISORS = [('CRCGI_RESOLUTION_DIVISOR', v, 'CRCGI_RESOLUTION_DIVISOR: 1 (full)') for v in ('0', '3', '5', '6', '8')] + \
                   [('CRCGI_OCCLUSION_DIVISOR', v, 'CRCGI_OCCLUSION_DIVISOR: 0 (follow') for v in ('3', '6')] + \
                   [('CRCGI_SECONDARY_DIVISOR', v, 'CRCGI_SECONDARY_DIVISOR: 0 (no map)') for v in ('3', '6')]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--dxc')
    ap.add_argument('--glslang')
    ap.add_argument('--spirv-val')
    ap.add_argument('--fxc')
    ap.add_argument('--jobs', type=int, default=os.cpu_count())
    ap.add_argument('--configs', default='')
    ap.add_argument('--warnings-ok', action='store_true',
                    help='exit 0 with warnings (fxc reports performance hints for integer division and the like); failures still fail')
    ap.add_argument('--no-sharing', action='store_true', help='compile a kernel again in every configuration, also where its code is the same')
    a = ap.parse_args()
    tools = {'dxc': a.dxc, 'glslang': a.glslang, 'spirv-val': a.spirv_val, 'fxc': a.fxc}
    targets = []
    if a.dxc:
        targets += ['dxil-sm60-w0', 'dxil-sm60-w1']
    if a.dxc or a.fxc:
        targets.append('dxbc-cs40')
    if a.dxc:
        targets.append('divisor-refusal')
    if a.glslang and a.spirv_val:
        targets.append('spirv-glslang')
    if a.dxc and a.spirv_val:
        targets.append('spirv-dxc')
    if a.fxc:
        targets.append('dxbc-cs50')
    if not targets:
        ap.error('provide --fxc, --dxc or both --glslang and --spirv-val')
    if a.glslang and not a.spirv_val:
        ap.error('--glslang needs --spirv-val')
    if a.configs:
        unknown = set(a.configs.split(',')) - {name for name, _ in CONFIGS}
        if unknown:
            ap.error('unknown configurations: ' + ', '.join(sorted(unknown)))
    sections = read_manifest(INI)
    configs = [c for c in CONFIGS if not a.configs or c[0] in a.configs.split(',')]
    jobs = []
    for name, cfg in configs:
        defines = defines_for(cfg)
        ks = kernels_for(sections, defines)
        for t in targets:
            if t in ('dxbc-cs40', 'divisor-refusal'):
                if name != configs[0][0]:
                    continue                            # one configuration and one kernel: the guards are at the top of the file
                ks_t = ks[:1]
            else:
                ks_t = ks
            for k, fmts in ks_t:
                jobs.append((name, t, k, fmts, defines))
    tmp = tempfile.mkdtemp(prefix='crcgi_kernels_')
    results = {}
    failures = []
    warnings = []

    def work(j):
        name, t, k, fmts, defines = j
        return compile_one(t, k, fmts, defines, tools, tmp)

    with ThreadPoolExecutor(a.jobs) as ex:
        first = {}                                      # (target, code) -> the job that compiles it
        shared = [None] * len(jobs)
        if not a.no_sharing:
            sets = {}
            for i, (name, t, k, fmts, defines) in enumerate(jobs):
                if t.startswith('dxil') or t == 'dxbc-cs50':
                    sets.setdefault((name, t), []).append(i)

            def keys(item):
                (name, t), members = item
                parts = preprocess(t, jobs[members[0]][4], tools, os.path.join(tmp, '%s_%s.pp' % (name, t)))
                code = {i: parts.reached(jobs[i][2]) for i in members}
                own = min(members, key=lambda i: len(code[i]))      # the lightest kernel: compiled in every configuration
                return [(i, None if i == own else (t, hashlib.sha256(code[i].encode()).digest())) for i in members]
            for found in ex.map(keys, sets.items()):
                for i, key in found:
                    if key:
                        shared[i] = first.setdefault(key, i)
        todo = [i for i in range(len(jobs)) if shared[i] in (None, i)]
        print('%d of %d compiles needed' % (len(todo), len(jobs)), flush=True)
        done = dict(zip(todo, ex.map(lambda i: work(jobs[i]), todo)))
        for i, (name, t, k, fmts, defines) in enumerate(jobs):
            rc, out = done[i if shared[i] is None else shared[i]]
            results.setdefault(t, [0, 0, 0])
            results[t][0] += 1
            if rc != 0 or 'error' in out.lower():
                results[t][1] += 1
                failures.append('%s %s %s\n%s' % (t, name, k, out[:2000]))
            elif 'warning' in out.lower():
                results[t][2] += 1
                warnings.append('%s %s %s\n%s' % (t, name, k, out[:2000]))
    for f in failures[:20]:
        print('FAIL', f)
    for w in warnings[:20]:
        print('WARN', w)
    print('configurations: %d (%s)' % (len(configs), ', '.join(c[0] for c in configs)))
    for t in ['dxil-sm60-w0', 'dxil-sm60-w1', 'spirv-glslang', 'spirv-dxc', 'dxbc-cs50', 'dxbc-cs40', 'divisor-refusal']:
        if t in results:
            n, f, w = results[t]
            print('%-14s %5d compiles, %d failures, %d with warnings' % (t, n, f, w))
        else:
            print('%-14s not run (no compiler given)' % t)
    total_f = sum(r[1] for r in results.values())
    total_w = sum(r[2] for r in results.values())
    print('TOTAL %d compiles, %d failures, %d with warnings' % (sum(r[0] for r in results.values()), total_f, total_w))
    sys.exit(1 if total_f or (total_w and not a.warnings_ok) else 0)


if __name__ == '__main__':
    main()

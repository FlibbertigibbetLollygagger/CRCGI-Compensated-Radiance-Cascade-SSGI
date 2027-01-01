"""Generate effects, check reproducibility, run unit tests, or build Windows add-ons offline."""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
FOLDERS = ('Pixel Shaders', 'Compute Shader', 'Standalone Bits')
GENERATORS = ('tools/compute-port/port.py', 'tools/ctao/make_ctao.py', 'tools/tonemapper/make_tonemapper.py')


def run(*args, root=ROOT):
    subprocess.run(list(map(str, args)), cwd=root, check=True)


def generate(root):
    for script in GENERATORS:
        run(sys.executable, script, root=root)


def outputs(root):
    return {p.relative_to(root): p.read_bytes() for folder in FOLDERS for p in (root / folder).glob('*')
            if p.suffix in ('.fx', '.fxh', '.hlsl') or p.name.endswith('.compute.ini')}


def check():
    with tempfile.TemporaryDirectory() as tmp:
        dest = Path(tmp)
        for directory in ('tools', 'addon/UI'):
            shutil.copytree(ROOT / directory, dest / directory, ignore=shutil.ignore_patterns('__pycache__'))
        generate(dest)
        have, want = outputs(ROOT), outputs(dest)
        diff = sorted(str(k) for k in have.keys() | want.keys() if have.get(k) != want.get(k))
        if diff:
            raise SystemExit('Generated output differs. Run python tools/build.py generate and review:\n' + '\n'.join(diff))
        print(len(have), 'generated files reproduced byte for byte', flush=True)
    run(sys.executable, 'tests/ReleaseChecks.py')
    run(sys.executable, 'tests/MathChecks.py')


def tests():
    with tempfile.TemporaryDirectory() as tmp:
        src = ['tests/CoreTests.cpp', 'addon/Core/ExprEval.cpp', 'addon/Core/ApiTranslation.cpp',
               'addon/Manifest/ManifestLoader.cpp', 'addon/UIExclusion/ProfileStorage.cpp', 'addon/Core/DepthAnalysis.cpp']
        exe = Path(tmp) / ('coretests.exe' if os.name == 'nt' else 'coretests')
        if os.name == 'nt' and shutil.which('cl'):
            run('cl', '/nologo', '/std:c++20', '/EHsc', '/utf-8', '/DNOMINMAX', '/Fo' + tmp + os.sep, *src, '/Fe' + str(exe))
        else:
            run(os.environ.get('CXX', 'c++'), '-std=c++20', '-Wall', '-Wextra', '-pedantic', *src, '-o', exe)
        run(exe, '.')


def bindings(a):
    if os.name != 'nt' or not shutil.which('cl'):
        raise SystemExit('Run from a Visual Studio Developer Command Prompt on Windows.')
    include = a.reshade.resolve() / 'include'
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp)
        stub = subprocess.check_output([sys.executable, '-X', 'utf8', 'tests/mock/gen_stubs.py', str(include)], cwd=ROOT)
        (path / 'Stubs.hpp').write_bytes(stub)
        exe = path / 'BindingTest.exe'
        run('cl', '/nologo', '/std:c++20', '/EHsc', '/O1', '/utf-8', '/bigobj', '/DNOMINMAX', '/DWIN32_LEAN_AND_MEAN',
            '/I', path, '/I', 'tests/mock', '/I', include, '/I', include.parent / 'deps/imgui', '/Fo' + tmp + os.sep,
            'tests/BindingTest.cpp', 'addon/Compute/ComputeDevice.cpp', 'addon/UIExclusion/ShaderTracker.cpp',
            'addon/UIExclusion/ProfileStorage.cpp', 'addon/Manifest/ManifestLoader.cpp', 'addon/Core/ApiTranslation.cpp',
            'addon/Core/ExprEval.cpp', 'tests/mock/MockShaderCompiler.cpp', '/Fe' + str(exe))
        run(exe, '.')


def addons(a):
    if os.name != 'nt':
        raise SystemExit('Use Windows with Visual Studio 2022 and the Desktop development with C++ workload.')
    for f in ('include/reshade.hpp', 'deps/imgui/imgui.h', 'examples/utils/state_tracking.cpp'):
        if not (a.reshade / f).is_file():
            raise SystemExit('Missing ReShade input: ' + f)
    flags = ['-DRESHADE_DIR=' + a.reshade.resolve().as_posix(), '-DFETCHCONTENT_FULLY_DISCONNECTED=ON',
             '-DCRCGI_BUILD_COMPUTE=' + ('OFF' if a.pixel_only else 'ON'), '-DCRCGI_BUILD_PIXEL=ON']
    if not a.pixel_only:
        for name, folder in (('GLSLANG', a.glslang), ('SPIRV_CROSS', a.spirv_cross)):
            if not folder or not (folder / 'CMakeLists.txt').is_file():
                raise SystemExit('Provide a local source tree for ' + name)
            flags.append('-DFETCHCONTENT_SOURCE_DIR_' + name + '=' + folder.resolve().as_posix())
    check()
    for arch in (['x64', 'Win32'] if a.arch == 'both' else [a.arch]):
        directory = ROOT / 'build' / arch
        run('cmake', '-S', 'addon', '-B', directory, '-G', 'Visual Studio 17 2022', '-A', arch, *flags)
        run('cmake', '--build', directory, '--config', 'Release', '--parallel')
        for target in (['Pixel'] if a.pixel_only else ['Pixel', 'Compute']):
            file = directory / 'Release' / (('CRCGI_Addon' if target == 'Compute' else 'CRCGI_Pixel_Addon') + ('.addon64' if arch == 'x64' else '.addon32'))
            if not file.is_file() or file.stat().st_size == 0:
                raise SystemExit('Missing output: ' + str(file))
            print(file)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    sub.add_parser('generate', help='write all effect files')
    sub.add_parser('check', help='regenerate in isolation and run release checks')
    sub.add_parser('test', help='compile and run portable add-on tests')
    mock = sub.add_parser('bindings', help='run the Windows mock binding tests')
    mock.add_argument('--reshade', type=Path, required=True)
    build = sub.add_parser('addons', help='build from local source trees with MSVC')
    build.add_argument('--reshade', type=Path, required=True)
    build.add_argument('--glslang', type=Path)
    build.add_argument('--spirv-cross', type=Path)
    build.add_argument('--arch', choices=('x64', 'Win32', 'both'), default='x64')
    build.add_argument('--pixel-only', action='store_true')
    a = parser.parse_args()
    {'generate': lambda: generate(ROOT), 'check': check, 'test': tests, 'bindings': lambda: bindings(a), 'addons': lambda: addons(a)}[a.command]()


if __name__ == '__main__':
    try:
        main()
    except (OSError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error))

"""Optional Linux HLSL front-end check using libshaderc. Does not replace driver or binding tests."""
import ctypes as ct
from ctypes.util import find_library
from pathlib import Path
import sys
import compile_kernels as ck
from compile_addon_kernels import kernels

lib = ct.CDLL(find_library("shaderc") or "libshaderc.so.1")
ptr, string, size, number = ct.c_void_p, ct.c_char_p, ct.c_size_t, ct.c_int


def bind(name, result, *args):
    f = getattr(lib, "shaderc_" + name)
    f.restype, f.argtypes = result, args
    return f


compiler = bind("compiler_initialize", ptr)()
options = bind("compile_options_initialize", ptr)()
bind("compile_options_set_source_language", None, ptr, number)(options, 1)  # HLSL
bind("compile_options_set_target_env", None, ptr, number, number)(options, 0, (1 << 22) | (1 << 12))
compile_spv = bind("compile_into_spv", ptr, ptr, string, size, number, string, string, ptr)
status = bind("result_get_compilation_status", number, ptr)
messages = bind("result_get_error_message", string, ptr)
release = bind("result_release", None, ptr)


def check(src, entry, defs, kind=2):
    code = (''.join('#define %s %s\n' % item for item in defs.items()) + src).encode()
    result = compile_spv(compiler, code, len(code), kind, b"effect.hlsl", entry.encode(), options)
    if not result:
        raise SystemExit("shaderc initialization failed")
    try:
        log = messages(result).decode()
        if status(result) or log.strip():
            raise SystemExit(entry + ": " + log)
    finally:
        release(result)


def main():
    unknown = set(sys.argv[1:]) - {name for name, _ in ck.CONFIGS}
    if unknown:
        raise SystemExit('Unknown configurations: ' + ', '.join(sorted(unknown)))
    src = Path(ck.HLSL).read_text(encoding="utf-8")
    sections = ck.read_manifest(ck.INI)
    total = 0
    for name, cfg in ck.CONFIGS:
        if len(sys.argv) > 1 and name not in sys.argv[1:]:
            continue
        defines = ck.defines_for(cfg)
        jobs = ck.kernels_for(sections, defines)
        for entry, formats in jobs:
            check(src, entry, dict(defines, CRCGI_SPIRV=1, USE_WAVE_INTRINSICS=1,
                                   **{'CRCGI_UAV_FORMAT_%d' % i: f for i, f in enumerate(formats)}))
        total += len(jobs)
        print(name, len(jobs), flush=True)
    if not total:
        raise SystemExit("No matching configurations")
    addon = kernels()
    check(addon['kMaskKernelSource'], 'CS_UIMaskDelta', dict(CRCGI_SPIRV=1))
    check(addon['kInspectKernelSource'], 'CS_Inspect', dict(CRCGI_SPIRV=1))
    for color in range(5):
        for i, entry in enumerate(['CS_UIPreview', 'CS_UIPreviewShader']):
            check(addon['kPreviewKernelSource'], entry, dict(CRCGI_SPIRV=1, CRCGI_PREVIEW_SHADER=i,
                                                            CRCGI_PREVIEW_COLOR_SPACE=color))
    print('%d effect and 12 embedded kernel compiles passed' % total)


def close():
    bind("compile_options_release", None, ptr)(options)
    bind("compiler_release", None, ptr)(compiler)


if __name__ == '__main__':
    try:
        main()
    finally:
        close()

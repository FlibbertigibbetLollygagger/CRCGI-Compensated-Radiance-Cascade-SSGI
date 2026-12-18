"""Optional cpp + libshaderc fragment smoke test. This adapter cannot validate ReShade FX syntax or bindings."""
from pathlib import Path
import re
import subprocess
import tempfile

import check_shaderc as shaderc
import compile_kernels as ck
from fxsource import parse_uniforms


def fragments(path, headers, overrides):
    defines = dict(ck.defines_for(overrides), BUFFER_ASPECT_RATIO='(1920.0/1080.0)', BUFFER_PIXEL_SIZE='PixelSize',
                   CRCGI_ADDON_COMPUTE=1, __RENDERER__=0xb000, __RESHADE__=60900)
    args = ['cpp', '-P', '-I', headers] + ['-D%s=%s' % item for item in defines.items()]
    raw = subprocess.check_output(args + [path], text=True)
    declared = set(re.findall(r'texture2D\s+(\w+)', raw))
    referenced = set(re.findall(r'(?:RenderTarget\d*|Texture)\s*=\s*(\w+)\s*;', raw))
    if referenced - declared:
        raise SystemExit('%s has missing texture targets: %s' % (path, sorted(referenced - declared)))
    src, technique = raw.split('technique ', 1)
    for u in reversed(parse_uniforms(src)):
        src = src[:u['start']] + 'uniform %s %s;' % (u['type'], u['name']) + src[u['end']:]
    # Use one stand-in texture per sampler. This checks shader bodies, not the physical resource mapping.
    src = re.sub(r'texture2D\s+(\w+)\s*(?:\{[^}]*\}|:\s*\w+)\s*;', r'Texture2D<float4> \1;', src)
    src = re.sub(r'sampler2D\s+(\w+)\s*\{[^}]*\}\s*;', r'Texture2D<float4> \1;', src)
    src = src.replace('sampler2D ', 'Texture2D<float4> ').replace('ReShade::', '')
    src = """Texture2D<float4> BackBuffer;
SamplerState smp;
float GetLinearizedDepth(float2 p){return BackBuffer.SampleLevel(smp,p,0).x;}
static const float2 PixelSize = float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
#define tex2Dlod(t,c) t.SampleLevel(smp,(c).xy,(c).w)
#define tex2Dfetch(t,c) t.Load(int3(c,0))
""" + src
    entries = set(re.findall(r'PixelShader\s*=\s*(\w+)', technique))
    if not entries:
        raise SystemExit('No fragment entries in ' + str(path))
    for entry in sorted(entries):
        shaderc.check(src, entry, defines, kind=1)
    print(path.name, len(entries), flush=True)
    return len(entries)


def main():
    alternate = dict(CRCGI_CASCADES=6, CRCGI_CANVAS_MARGIN=0, CRCGI_SECONDARY_DIVISOR=0, CRCGI_OCCLUSION_DIVISOR=1,
                     CRCGI_EDGE_AA=0, CTAO_OCCLUSION_DIVISOR=1, BUFFER_COLOR_SPACE=3)
    with tempfile.TemporaryDirectory() as include:
        (Path(include) / 'ReShade.fxh').touch()
        paths = [p for folder in ('Standalone Bits', 'Pixel Shaders', 'Compute Shader')
                 for p in (Path(ck.REPO) / folder).glob('*.fx')]
        if len(paths) != 4:
            raise SystemExit('Expected four effect entry files')
        total = sum(fragments(path, include, cfg) for path in paths for cfg in ({}, alternate))
        print(total, 'adapted HLSL fragment compiles passed')


if __name__ == '__main__':
    try:
        main()
    finally:
        shaderc.close()

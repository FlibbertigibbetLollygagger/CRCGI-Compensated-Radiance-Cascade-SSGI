"""The screen coordinate of the pixel-shader build's passes.

The compute kernels divide the pixel's position by the size of the target. A vertex shader's coordinate, interpolated over the screen, can
differ from that in its last bit, and a tie between two depth steps then falls the other way. Every pass that reads 'uv' therefore gets
it the same way as its kernel.
"""
import re


def target_sizes(t):
    """Pass entry -> (width, height) expressions of the first render target; the screen for a pass without one."""
    sizes = {}
    for m in re.finditer(r'^[ \t]*texture2D (\w+)\s*\{ Width = ([^;]+);\s*Height = ([^;]+);', t, flags=re.M):
        sizes.setdefault(m.group(1), (m.group(2).strip(), m.group(3).strip()))
    entries = {}
    for m in re.finditer(r'^\s*pass \w+\s*\{(.*?)\}', t[t.index('\ntechnique CRCGI'):], flags=re.M | re.S):
        entry = re.search(r'PixelShader = (\w+);', m.group(1)).group(1)
        target = re.search(r'RenderTarget0? = (\w+);', m.group(1))
        size = sizes[target.group(1)] if target else ('BUFFER_WIDTH', 'BUFFER_HEIGHT')
        if entries.setdefault(entry, size) != size:
            raise SystemExit('pixel_coordinates: %s draws to targets of two sizes' % entry)
    return entries


def derive_coordinates(t):
    entries = target_sizes(t)

    def entry(m):
        end = t.index('\n}', m.end()) if '\n' in m.group(2) else m.end()
        if m.group(1) not in entries or not re.search(r'\buv\b', t[m.end():end]):
            return m.group(0)
        return '%s    uv = pos.xy / float2(%s, %s);\n' % ((m.group(0),) + entries[m.group(1)])
    out, n = re.subn(r'^(?:float4|void) (PS_\w+)\s*\(float4 pos : SV_Position, float2 uv : TexCoord[^{\\]*(\n\{\n)', entry, t, flags=re.M)
    if n < 20:
        raise SystemExit('pixel_coordinates: only %d pass entries found' % n)
    return out

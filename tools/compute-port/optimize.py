"""Speed changes of the v2.3 Beta kernels, applied by port_v23.py after the mechanical port.

Each one was found and measured with `tests/ParityTest --profile` (the GPU time of every pass) and compared, picture against picture,
with the kernels without it. Numbers below: 2560 x 1440, default settings, Apple M4 through MoltenVK. Another GPU gives other times,
but the reason each change helps (memory placement, work per texel) is the same on every GPU.

  - Prep: its window of depths in group-shared memory instead of a run-time-indexed array. 7.0 -> 0.7 ms; same values, so the same
    picture (within 1/255, on no pixel more than that).
  - Contact: half of its 8 directions per texel while the contact blur and the history are on, in a checkerboard over texels and
    frames. 3.3 -> 1.9 ms; the final picture within 3/255 on every ParityTest scene, and as steady with a still camera as before.
"""
import re

from fxsource import function_spans


# Prep keeps up to 144 depths per texel in an array that its plane fit indexes at run time. A GPU can only place such an array in
# slow per-thread scratch memory; it is the one such array in all kernels (a DXIL build of every kernel has no other alloca), and it
# was 6.8 ms of Prep's 7.0 ms. The kernels read the same values from group-shared memory.
PREP_STORAGE = """// Where Prep keeps its window of depths. An array indexed at run time is placed in slow per-thread scratch memory; the same values
// read from group-shared memory give the same results:
//  - the screen divisible by the divisor: one tile per thread group, shared by its overlapping windows (each depth read and
//    linearised once);
//  - otherwise, while it fits: each thread's own window in group-shared memory;
//  - otherwise: the array (not reached with divisors 1, 2 and 4: their windows, at most 8 x 8, always fit).
#if ((BUFFER_WIDTH / CRCGI_RESOLUTION_DIVISOR) * CRCGI_RESOLUTION_DIVISOR == BUFFER_WIDTH) && ((BUFFER_HEIGHT / CRCGI_RESOLUTION_DIVISOR) * CRCGI_RESOLUTION_DIVISOR == BUFFER_HEIGHT)
    #define PREP_STORE 1
    #define PREP_TILE (7 * CRCGI_RESOLUTION_DIVISOR + PREP_W)
    groupshared float g_PrepZ[PREP_TILE * PREP_TILE];
    #define PREP_ZW(k) g_PrepZ[g_PrepBase + (uint(k) / PREP_W) * PREP_TILE + (uint(k) % PREP_W)]
    #define PREP_ZW_STORE(k, v)
#elif PREP_W * PREP_W <= 128
    #define PREP_STORE 2
    groupshared float g_PrepZ[64 * PREP_W * PREP_W];
    #define PREP_ZW(k) g_PrepZ[g_PrepBase + (k)]
    #define PREP_ZW_STORE(k, v) g_PrepZ[g_PrepBase + (k)] = (v)
#else
    #define PREP_STORE 0
    #define PREP_ZW(k) zw[k]
    #define PREP_ZW_STORE(k, v) zw[k] = (v)
#endif
static int g_PrepBase = 0;
float PrepDepth(int ix, int iy, float2 uv, float2 px, float c)
{
#if PREP_STORE == 1
    return g_PrepZ[g_PrepBase + iy * PREP_TILE + ix];
#else
    return max(GetLinearDepth(uv + (float2(ix, iy) - c) * px), 1e-4);
#endif
}
"""

# The start of CS_Prep, before its bounds check so every thread of the group reaches the barrier: fill the group's tile, or point at
# this thread's own window. The divisor minus the window width is even at every divisor, so the tile's pixels are exactly the
# pixels the windows read.
PREP_SIGNATURE = ('void CS_Prep(uint3 id : SV_DispatchThreadID, uint3 gtid : SV_GroupThreadID, uint3 gid : SV_GroupID, '
                  'uint gi : SV_GroupIndex)')
PREP_PROLOGUE = """#if PREP_STORE == 1
    {
        // The group's tile: every depth its 8 x 8 windows read (all threads load, then wait for each other).
        const int2 origin = int2(gid.xy) * (8 * CRCGI_RESOLUTION_DIVISOR) + (CRCGI_RESOLUTION_DIVISOR - PREP_W) / 2;
        for (uint i = gi; i < PREP_TILE * PREP_TILE; i += 64)
        {
            const int2 p = origin + int2(i % PREP_TILE, i / PREP_TILE);
            g_PrepZ[i] = max(GetLinearDepth((float2(p) + 0.5) * CRCGI_PIXEL_SIZE), 1e-4);
        }
        g_PrepBase = int(gtid.y) * CRCGI_RESOLUTION_DIVISOR * PREP_TILE + int(gtid.x) * CRCGI_RESOLUTION_DIVISOR;
        GroupMemoryBarrierWithGroupSync();
    }
#elif PREP_STORE == 2
    g_PrepBase = int(gi) * PREP_W * PREP_W;
#endif""".split('\n')

# Contact marches 8 directions per texel. While the history and the Shadow blur are on, each texel
# marches one set of 4, alternating in a checkerboard over texels and frames. Alternating whole frames instead flickered by up to
# 3/255 on 3 % of the pixels with a still camera; with the checkerboard the blur averages the two sets within each frame.
CONTACT_LOOP_OLD = """    float Tsum = 0.0;
    [unroll]
    for (int k = 0; k < 8; k++)
    {
        int kq = k % 4;"""
CONTACT_LOOP_NEW = """    // With the history and the Shadow blur on, each texel marches one of the two sets of 4 directions, alternating in a checkerboard
    // over texels and frames; the blur (neighbours of the other set) and the history average them: half the cost.
    const bool halfSet = TemporalOn && ShadowBlur > 0.0 && (CRCGI_OptimizationFlags & 2u) != 0u;
    const int kN = halfSet ? 4 : 8;
    const int k0 = (halfSet && ((int(pos.x) + int(pos.y) + framecount) & 1) != 0) ? 4 : 0;
    float Tsum = 0.0;
    [loop]
    for (int kk = 0; kk < kN; kk++)
    {
        int k = k0 + kk;
        int kq = k & 3;"""


def optimize(t, fail):
    def once(text, old, new, what):
        if text.count(old) != 1:
            fail('optimize, %s: %r' % (what, old[:60]))
        return text.replace(old, new)

    # Prep.
    end = '#else\n    #define PREP_M 2\n    #define PREP_W 8\n#endif\n'     # the end of the Prep window table (divisor 4)
    t = once(t, end, end + PREP_STORAGE, 'prep storage')
    t = once(t, '        float z = max(GetLinearDepth(uv + (float2(ix, iy) - c) * px), 1e-4);\n        zw[k] = z;',
             '        float z = PrepDepth(ix, iy, uv, px, c);\n        PREP_ZW_STORE(k, z);', 'prep window')
    for name in ('PS_Prep', 'PrepPlaneFit'):
        spans = function_spans(t).get(name)
        if not spans:
            fail('optimize: %s not found' % name)
        a, b = spans[0]
        body = re.sub(r'\bzw\[([^\[\]]+)\]', r'PREP_ZW(\1)', t[a:b])
        body = body.replace('float PREP_ZW(PREP_W * PREP_W)', 'float zw[PREP_W * PREP_W]')   # the declaration stays (the fallback)
        body = re.sub(r'\b(p0|k2?) ([/%]) PREP_W\b', r'int(uint(\1) \2 PREP_W)', body)
        t = t[:a] + body + t[b:]

    # Contact.
    t = once(t, CONTACT_LOOP_OLD, CONTACT_LOOP_NEW, 'contact directions')
    t = once(t, '    float Tmean = Tsum * 0.125;', '    float Tmean = Tsum / float(kN);', 'contact mean')
    return t

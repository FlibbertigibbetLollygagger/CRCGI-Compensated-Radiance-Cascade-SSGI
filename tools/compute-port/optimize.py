"""Compute Prep depth window in group-shared memory.

The contact bitmask uses fixed spatial phases and no checkerboard.
Measure timings for each target with the add-on's GPU timer.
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
    return max(GetStabilizedLinearDepth(uv + (float2(ix, iy) - c) * px), 1e-4);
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
            g_PrepZ[i] = max(GetStabilizedLinearDepth((float2(p) + 0.5) * CRCGI_PIXEL_SIZE), 1e-4);
        }
        g_PrepBase = int(gtid.y) * CRCGI_RESOLUTION_DIVISOR * PREP_TILE + int(gtid.x) * CRCGI_RESOLUTION_DIVISOR;
        GroupMemoryBarrierWithGroupSync();
    }
#elif PREP_STORE == 2
    g_PrepBase = int(gi) * PREP_W * PREP_W;
#endif""".split('\n')

def optimize(t, fail):
    def once(text, old, new, what):
        if text.count(old) != 1:
            fail('optimize, %s: %r' % (what, old[:60]))
        return text.replace(old, new)

    # Prep.
    end = '#else\n    #define PREP_M 2\n    #define PREP_W 8\n#endif\n'     # the end of the Prep window table (divisor 4)
    t = once(t, end, end + PREP_STORAGE, 'prep storage')
    t = once(t, '        float z = max(GetStabilizedLinearDepth(uv + (float2(ix, iy) - c) * px), 1e-4);\n        zw[k] = z;',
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

    return t

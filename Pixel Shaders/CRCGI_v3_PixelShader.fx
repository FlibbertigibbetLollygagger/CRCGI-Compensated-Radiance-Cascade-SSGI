/*
    CRCGI v3 (Compensated Radiance Cascade Global Illumination) - screen-space global illumination and shadowing for ReShade
    Pixel-shader build: the whole pipeline in this one file, every pass a pixel shader. It needs no add-on and runs on every graphics
    API ReShade supports. The compute build (Compute Shader/) runs the same passes as compute kernels through the CRCGI v3 Compute
    Offload add-on, which is faster; both builds take the same presets (install one of them, not both: they share texture names).

    Menu levels: the basic settings are always shown. CRCGI_ADVANCED_SETTINGS=1 also shows the settings tagged (ADV), and
    CRCGI_EXPERT_MODE=1 shows everything, the (EXPERT) calibration of the pipeline included. Hidden settings keep their values.

    A master slider at 0 switches its module off: GI Intensity 0 skips every GI pass, Shadow Amount 0 every Shadow pass, and with both
    at 0 only the tonemapper conversion and the edge anti-aliasing are left.

    Generated from tools/compute-port/source/CRCGI_v3.source.fx by tools/compute-port/port_v3.py (the source with its menu levels).
    The pipeline is described in Docs/documentation.md.
*/

#include "ReShade.fxh"

// ----------------------------------------------------------------------------
// Preprocessor tunables (ReShade's "Preprocessor definitions"; the effect reloads when changed)
// ----------------------------------------------------------------------------

#ifndef CRCGI_RESOLUTION_DIVISOR
    #define CRCGI_RESOLUTION_DIVISOR 4   // effect resolution (GI, cascades, denoise): 1 = full, 2 = half, 4 = quarter (default); powers of two
#endif
#ifndef CRCGI_BASE_TILE
    #define CRCGI_BASE_TILE 2            // directions per probe axis in cascade 1 (the nearest): 2 (default) or 4
#endif
#ifndef CRCGI_CASCADES
    #define CRCGI_CASCADES 5             // 4, 5 (default) or 6 cascades. Each extra cascade adds a farther range (more rays, more memory)
#endif
#ifndef CRCGI_CANVAS_MARGIN
    #define CRCGI_CANVAS_MARGIN 25       // off-screen canvas border on each side, in percent of the screen (0 = no canvas)
#endif

#ifndef CRCGI_SECONDARY_DIVISOR
    #define CRCGI_SECONDARY_DIVISOR 2    // multibounce map: 0 = the exact per-hit multibounce read (no map); 1, 2 (default, half), 4 = a map
                                          // rendered at the effect resolution divided by this value
#endif

#ifndef CRCGI_CONTACT_DIVISOR
    #define CRCGI_CONTACT_DIVISOR 2      // the Shadow's contact march, of the screen: 2 (default) = half resolution, 1 = full, 4 = quarter;
                                          // 0 = the effect resolution (follows CRCGI_RESOLUTION_DIVISOR)
#endif
#ifndef CRCGI_SHADOW_DENOISER
    #define CRCGI_SHADOW_DENOISER 1      // Shadow filter: 1 (default) = simple, one pass (history + uniform blur, variance-guarded near the
                                          // camera); 2 = full, three passes (history pass, then a 2-pass edge-guided blur)
#endif
#ifndef CRCGI_CONTACT_BLUR_STEP
    #define CRCGI_CONTACT_BLUR_STEP 4    // screen pixels between blur taps, at least one contact texel: the full filter's 9 taps per pass
                                          // (reach 4 x this), the simple filter's 4 x 4 bilinear taps (reach about 1.5 x this)
#endif
#ifndef CRCGI_ADVANCED_SETTINGS
    #define CRCGI_ADVANCED_SETTINGS 0   // 1 = also show the settings tagged (ADV); 0 (default) = hide them (their values still apply)
#endif
#ifndef CRCGI_EXPERT_MODE
    #define CRCGI_EXPERT_MODE 0         // 1 = show every setting, also those tagged (EXPERT): the calibration of the pipeline itself
#endif

// Optimization switches (the add-on's Optimization Helper tab sets them; each one is independent, and 0 runs the baseline code).
// Proven, on by default:
#ifndef CRCGI_TILE_GEOFULL
    #define CRCGI_TILE_GEOFULL 1         // full-resolution geometry reads its depths from a group-shared tile
#endif
#ifndef CRCGI_FUSE_PYRAMID
    #define CRCGI_FUSE_PYRAMID 1         // the three depth-pyramid levels in one dispatch (where the size divides by 8)
#endif
#ifndef CRCGI_FUSE_PROBE0
    #define CRCGI_FUSE_PROBE0 1          // the nearest cascade also averages its probes (no separate pass)
#endif
#ifndef CRCGI_FUSE_SKY
    #define CRCGI_FUSE_SKY 1             // the sky tint is computed inside the sky map's dispatch (one dispatch less; the map never reads it)
#endif
// Experimental, off by default:
#ifndef CRCGI_SHARE_PROBE_DATA
    #define CRCGI_SHARE_PROBE_DATA 0     // cascade probe and parent frames shared in group-shared memory
#endif
#ifndef CRCGI_TILE_FLOW
    #define CRCGI_TILE_FLOW 0            // motion search reads its luminance and depth from group-shared tiles
#endif
#ifndef CRCGI_TILE_ATROUS
    #define CRCGI_TILE_ATROUS 0          // the first two GI denoise passes read from group-shared tiles
#endif
#ifndef CRCGI_PARALLEL_TM
    #define CRCGI_PARALLEL_TM 0          // the tone curve search evaluates candidates on 8 threads
#endif
#ifndef CRCGI_PACK_CASCADES
    #define CRCGI_PACK_CASCADES 0        // cascade textures sized per level (less padding)
#endif
#ifndef CRCGI_TILE_EDGE_AA
    #define CRCGI_TILE_EDGE_AA 1         // the edge blend skips 8 x 8 tiles without silhouettes (always on: same picture, less work)
#endif
#ifndef CRCGI_CONTACT_HIZ
    #define CRCGI_CONTACT_HIZ 0          // the far contact steps test the nearest surface of their footprint (depth pyramid)
#endif
#ifndef CRCGI_ROW_GROUPS
    #define CRCGI_ROW_GROUPS 0           // the full-resolution and contact passes run 16 x 4 thread groups instead of 8 x 8
#endif

#ifndef CRCGI_EDGE_AA
    #define CRCGI_EDGE_AA 1              // 1 (default) = edge anti-aliasing of depth silhouettes after the composite; 0 = its passes are removed
#endif

#ifndef BUFFER_COLOR_SPACE
    #define BUFFER_COLOR_SPACE 1         // set by ReShade 5.1+: 1 sRGB, 2 scRGB, 3 HDR10 PQ, 4 HLG
#endif

#define RC_HALF_W   (BUFFER_WIDTH / CRCGI_RESOLUTION_DIVISOR)
#define RC_HALF_H   (BUFFER_HEIGHT / CRCGI_RESOLUTION_DIVISOR)
#if CRCGI_CONTACT_DIVISOR > 0
    #define CT_DIV  CRCGI_CONTACT_DIVISOR
#else
    #define CT_DIV  CRCGI_RESOLUTION_DIVISOR
#endif
// The divisors are powers of two: each value has its own compiled kernels (cached by the add-on), and the textures of one level
// divide evenly into the next.
#if CRCGI_RESOLUTION_DIVISOR != 1 && CRCGI_RESOLUTION_DIVISOR != 2 && CRCGI_RESOLUTION_DIVISOR != 4
    #error "CRCGI_RESOLUTION_DIVISOR: 1 (full), 2 (half) or 4 (quarter, the default)"
#endif
#if CRCGI_CONTACT_DIVISOR != 0 && CRCGI_CONTACT_DIVISOR != 1 && CRCGI_CONTACT_DIVISOR != 2 && CRCGI_CONTACT_DIVISOR != 4
    #error "CRCGI_CONTACT_DIVISOR: 0 (follow CRCGI_RESOLUTION_DIVISOR), 1, 2 (the default) or 4"
#endif
#if CRCGI_SECONDARY_DIVISOR != 0 && CRCGI_SECONDARY_DIVISOR != 1 && CRCGI_SECONDARY_DIVISOR != 2 && CRCGI_SECONDARY_DIVISOR != 4
    #error "CRCGI_SECONDARY_DIVISOR: 0 (no map), 1, 2 (the default) or 4"
#endif
#define CT_W        (BUFFER_WIDTH / CT_DIV)
#define CT_H        (BUFFER_HEIGHT / CT_DIV)
#if CRCGI_SECONDARY_DIVISOR > 0
    #define SEC_W   (RC_HALF_W / CRCGI_SECONDARY_DIVISOR)
    #define SEC_H   (RC_HALF_H / CRCGI_SECONDARY_DIVISOR)
#endif
#if CRCGI_CASCADES >= 6
    #define RC_PAD  (CRCGI_BASE_TILE * 32)                          // largest probe tile (cascade 5)
#elif CRCGI_CASCADES == 5
    #define RC_PAD  (CRCGI_BASE_TILE * 16)                          // largest probe tile (cascade 4)
#else
    #define RC_PAD  (CRCGI_BASE_TILE * 8)                           // largest probe tile (cascade 3)
#endif
#define RC_TEX_W    (((RC_HALF_W + RC_PAD - 1) / RC_PAD) * RC_PAD)
#define RC_TEX_H    (((RC_HALF_H + RC_PAD - 1) / RC_PAD) * RC_PAD)
#define RC_PI       3.14159265359

static const float2 RC_SIZE      = float2(RC_HALF_W, RC_HALF_H);
static const float2 CASC_SIZE    = float2(RC_TEX_W, RC_TEX_H);
// Cascade atlas sizes. CRCGI_PACK_CASCADES (compute add-on only) trims each level to the probes it reads; the expressions nest
// per level, so they are kept out of the pixel-shader build, whose preprocessor limits macro expansion depth.
#if CRCGI_PACK_CASCADES
#define RC_PROBES_W0 (CRCGI_PACK_CASCADES && ((2 * RC_HALF_W + 3 * (CRCGI_BASE_TILE * 1)) / (2 * (CRCGI_BASE_TILE * 1)) + 1) < (RC_TEX_W / (CRCGI_BASE_TILE * 1)) ? ((2 * RC_HALF_W + 3 * (CRCGI_BASE_TILE * 1)) / (2 * (CRCGI_BASE_TILE * 1)) + 1) : (RC_TEX_W / (CRCGI_BASE_TILE * 1)))
#define RC_ATLAS_W0 (RC_PROBES_W0 * (CRCGI_BASE_TILE * 1))
#define RC_PROBES_H0 (CRCGI_PACK_CASCADES && ((2 * RC_HALF_H + 3 * (CRCGI_BASE_TILE * 1)) / (2 * (CRCGI_BASE_TILE * 1)) + 1) < (RC_TEX_H / (CRCGI_BASE_TILE * 1)) ? ((2 * RC_HALF_H + 3 * (CRCGI_BASE_TILE * 1)) / (2 * (CRCGI_BASE_TILE * 1)) + 1) : (RC_TEX_H / (CRCGI_BASE_TILE * 1)))
#define RC_ATLAS_H0 (RC_PROBES_H0 * (CRCGI_BASE_TILE * 1))
#define RC_PROBES_W1 (CRCGI_PACK_CASCADES && (((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 2)) / (2 * (CRCGI_BASE_TILE * 2)) + 1) > ((RC_PROBES_W0 + 2) / 2) ? ((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 2)) / (2 * (CRCGI_BASE_TILE * 2)) + 1) : ((RC_PROBES_W0 + 2) / 2)) < (RC_TEX_W / (CRCGI_BASE_TILE * 2)) ? (((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 2)) / (2 * (CRCGI_BASE_TILE * 2)) + 1) > ((RC_PROBES_W0 + 2) / 2) ? ((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 2)) / (2 * (CRCGI_BASE_TILE * 2)) + 1) : ((RC_PROBES_W0 + 2) / 2)) : (RC_TEX_W / (CRCGI_BASE_TILE * 2)))
#define RC_ATLAS_W1 (RC_PROBES_W1 * (CRCGI_BASE_TILE * 2))
#define RC_PROBES_H1 (CRCGI_PACK_CASCADES && (((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 2)) / (2 * (CRCGI_BASE_TILE * 2)) + 1) > ((RC_PROBES_H0 + 2) / 2) ? ((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 2)) / (2 * (CRCGI_BASE_TILE * 2)) + 1) : ((RC_PROBES_H0 + 2) / 2)) < (RC_TEX_H / (CRCGI_BASE_TILE * 2)) ? (((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 2)) / (2 * (CRCGI_BASE_TILE * 2)) + 1) > ((RC_PROBES_H0 + 2) / 2) ? ((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 2)) / (2 * (CRCGI_BASE_TILE * 2)) + 1) : ((RC_PROBES_H0 + 2) / 2)) : (RC_TEX_H / (CRCGI_BASE_TILE * 2)))
#define RC_ATLAS_H1 (RC_PROBES_H1 * (CRCGI_BASE_TILE * 2))
#define RC_PROBES_W2 (CRCGI_PACK_CASCADES && (((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 4)) / (2 * (CRCGI_BASE_TILE * 4)) + 1) > ((RC_PROBES_W1 + 2) / 2) ? ((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 4)) / (2 * (CRCGI_BASE_TILE * 4)) + 1) : ((RC_PROBES_W1 + 2) / 2)) < (RC_TEX_W / (CRCGI_BASE_TILE * 4)) ? (((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 4)) / (2 * (CRCGI_BASE_TILE * 4)) + 1) > ((RC_PROBES_W1 + 2) / 2) ? ((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 4)) / (2 * (CRCGI_BASE_TILE * 4)) + 1) : ((RC_PROBES_W1 + 2) / 2)) : (RC_TEX_W / (CRCGI_BASE_TILE * 4)))
#define RC_ATLAS_W2 (RC_PROBES_W2 * (CRCGI_BASE_TILE * 4))
#define RC_PROBES_H2 (CRCGI_PACK_CASCADES && (((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 4)) / (2 * (CRCGI_BASE_TILE * 4)) + 1) > ((RC_PROBES_H1 + 2) / 2) ? ((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 4)) / (2 * (CRCGI_BASE_TILE * 4)) + 1) : ((RC_PROBES_H1 + 2) / 2)) < (RC_TEX_H / (CRCGI_BASE_TILE * 4)) ? (((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 4)) / (2 * (CRCGI_BASE_TILE * 4)) + 1) > ((RC_PROBES_H1 + 2) / 2) ? ((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 4)) / (2 * (CRCGI_BASE_TILE * 4)) + 1) : ((RC_PROBES_H1 + 2) / 2)) : (RC_TEX_H / (CRCGI_BASE_TILE * 4)))
#define RC_ATLAS_H2 (RC_PROBES_H2 * (CRCGI_BASE_TILE * 4))
#define RC_PROBES_W3 (CRCGI_PACK_CASCADES && (((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 8)) / (2 * (CRCGI_BASE_TILE * 8)) + 1) > ((RC_PROBES_W2 + 2) / 2) ? ((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 8)) / (2 * (CRCGI_BASE_TILE * 8)) + 1) : ((RC_PROBES_W2 + 2) / 2)) < (RC_TEX_W / (CRCGI_BASE_TILE * 8)) ? (((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 8)) / (2 * (CRCGI_BASE_TILE * 8)) + 1) > ((RC_PROBES_W2 + 2) / 2) ? ((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 8)) / (2 * (CRCGI_BASE_TILE * 8)) + 1) : ((RC_PROBES_W2 + 2) / 2)) : (RC_TEX_W / (CRCGI_BASE_TILE * 8)))
#define RC_ATLAS_W3 (RC_PROBES_W3 * (CRCGI_BASE_TILE * 8))
#define RC_PROBES_H3 (CRCGI_PACK_CASCADES && (((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 8)) / (2 * (CRCGI_BASE_TILE * 8)) + 1) > ((RC_PROBES_H2 + 2) / 2) ? ((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 8)) / (2 * (CRCGI_BASE_TILE * 8)) + 1) : ((RC_PROBES_H2 + 2) / 2)) < (RC_TEX_H / (CRCGI_BASE_TILE * 8)) ? (((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 8)) / (2 * (CRCGI_BASE_TILE * 8)) + 1) > ((RC_PROBES_H2 + 2) / 2) ? ((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 8)) / (2 * (CRCGI_BASE_TILE * 8)) + 1) : ((RC_PROBES_H2 + 2) / 2)) : (RC_TEX_H / (CRCGI_BASE_TILE * 8)))
#define RC_ATLAS_H3 (RC_PROBES_H3 * (CRCGI_BASE_TILE * 8))
#define RC_PROBES_W4 (CRCGI_PACK_CASCADES && (((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 16)) / (2 * (CRCGI_BASE_TILE * 16)) + 1) > ((RC_PROBES_W3 + 2) / 2) ? ((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 16)) / (2 * (CRCGI_BASE_TILE * 16)) + 1) : ((RC_PROBES_W3 + 2) / 2)) < (RC_TEX_W / (CRCGI_BASE_TILE * 16)) ? (((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 16)) / (2 * (CRCGI_BASE_TILE * 16)) + 1) > ((RC_PROBES_W3 + 2) / 2) ? ((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 16)) / (2 * (CRCGI_BASE_TILE * 16)) + 1) : ((RC_PROBES_W3 + 2) / 2)) : (RC_TEX_W / (CRCGI_BASE_TILE * 16)))
#define RC_ATLAS_W4 (RC_PROBES_W4 * (CRCGI_BASE_TILE * 16))
#define RC_PROBES_H4 (CRCGI_PACK_CASCADES && (((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 16)) / (2 * (CRCGI_BASE_TILE * 16)) + 1) > ((RC_PROBES_H3 + 2) / 2) ? ((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 16)) / (2 * (CRCGI_BASE_TILE * 16)) + 1) : ((RC_PROBES_H3 + 2) / 2)) < (RC_TEX_H / (CRCGI_BASE_TILE * 16)) ? (((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 16)) / (2 * (CRCGI_BASE_TILE * 16)) + 1) > ((RC_PROBES_H3 + 2) / 2) ? ((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 16)) / (2 * (CRCGI_BASE_TILE * 16)) + 1) : ((RC_PROBES_H3 + 2) / 2)) : (RC_TEX_H / (CRCGI_BASE_TILE * 16)))
#define RC_ATLAS_H4 (RC_PROBES_H4 * (CRCGI_BASE_TILE * 16))
#define RC_PROBES_W5 (CRCGI_PACK_CASCADES && (((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 32)) / (2 * (CRCGI_BASE_TILE * 32)) + 1) > ((RC_PROBES_W4 + 2) / 2) ? ((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 32)) / (2 * (CRCGI_BASE_TILE * 32)) + 1) : ((RC_PROBES_W4 + 2) / 2)) < (RC_TEX_W / (CRCGI_BASE_TILE * 32)) ? (((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 32)) / (2 * (CRCGI_BASE_TILE * 32)) + 1) > ((RC_PROBES_W4 + 2) / 2) ? ((2 * RC_HALF_W + 1 * (CRCGI_BASE_TILE * 32)) / (2 * (CRCGI_BASE_TILE * 32)) + 1) : ((RC_PROBES_W4 + 2) / 2)) : (RC_TEX_W / (CRCGI_BASE_TILE * 32)))
#define RC_ATLAS_W5 (RC_PROBES_W5 * (CRCGI_BASE_TILE * 32))
#define RC_PROBES_H5 (CRCGI_PACK_CASCADES && (((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 32)) / (2 * (CRCGI_BASE_TILE * 32)) + 1) > ((RC_PROBES_H4 + 2) / 2) ? ((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 32)) / (2 * (CRCGI_BASE_TILE * 32)) + 1) : ((RC_PROBES_H4 + 2) / 2)) < (RC_TEX_H / (CRCGI_BASE_TILE * 32)) ? (((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 32)) / (2 * (CRCGI_BASE_TILE * 32)) + 1) > ((RC_PROBES_H4 + 2) / 2) ? ((2 * RC_HALF_H + 1 * (CRCGI_BASE_TILE * 32)) / (2 * (CRCGI_BASE_TILE * 32)) + 1) : ((RC_PROBES_H4 + 2) / 2)) : (RC_TEX_H / (CRCGI_BASE_TILE * 32)))
#define RC_ATLAS_H5 (RC_PROBES_H5 * (CRCGI_BASE_TILE * 32))
#else
#define RC_PROBES_W0 (RC_TEX_W / (CRCGI_BASE_TILE * 1))
#define RC_ATLAS_W0 (RC_PROBES_W0 * (CRCGI_BASE_TILE * 1))
#define RC_PROBES_H0 (RC_TEX_H / (CRCGI_BASE_TILE * 1))
#define RC_ATLAS_H0 (RC_PROBES_H0 * (CRCGI_BASE_TILE * 1))
#define RC_PROBES_W1 (RC_TEX_W / (CRCGI_BASE_TILE * 2))
#define RC_ATLAS_W1 (RC_PROBES_W1 * (CRCGI_BASE_TILE * 2))
#define RC_PROBES_H1 (RC_TEX_H / (CRCGI_BASE_TILE * 2))
#define RC_ATLAS_H1 (RC_PROBES_H1 * (CRCGI_BASE_TILE * 2))
#define RC_PROBES_W2 (RC_TEX_W / (CRCGI_BASE_TILE * 4))
#define RC_ATLAS_W2 (RC_PROBES_W2 * (CRCGI_BASE_TILE * 4))
#define RC_PROBES_H2 (RC_TEX_H / (CRCGI_BASE_TILE * 4))
#define RC_ATLAS_H2 (RC_PROBES_H2 * (CRCGI_BASE_TILE * 4))
#define RC_PROBES_W3 (RC_TEX_W / (CRCGI_BASE_TILE * 8))
#define RC_ATLAS_W3 (RC_PROBES_W3 * (CRCGI_BASE_TILE * 8))
#define RC_PROBES_H3 (RC_TEX_H / (CRCGI_BASE_TILE * 8))
#define RC_ATLAS_H3 (RC_PROBES_H3 * (CRCGI_BASE_TILE * 8))
#define RC_PROBES_W4 (RC_TEX_W / (CRCGI_BASE_TILE * 16))
#define RC_ATLAS_W4 (RC_PROBES_W4 * (CRCGI_BASE_TILE * 16))
#define RC_PROBES_H4 (RC_TEX_H / (CRCGI_BASE_TILE * 16))
#define RC_ATLAS_H4 (RC_PROBES_H4 * (CRCGI_BASE_TILE * 16))
#define RC_PROBES_W5 (RC_TEX_W / (CRCGI_BASE_TILE * 32))
#define RC_ATLAS_W5 (RC_PROBES_W5 * (CRCGI_BASE_TILE * 32))
#define RC_PROBES_H5 (RC_TEX_H / (CRCGI_BASE_TILE * 32))
#define RC_ATLAS_H5 (RC_PROBES_H5 * (CRCGI_BASE_TILE * 32))
#endif
#define RC_P0_W     RC_PROBES_W0
#define RC_P0_H     RC_PROBES_H0
static const float2 P0_SIZE      = float2(RC_P0_W, RC_P0_H);
static const int2   RC_MAX_TEXEL = int2(RC_HALF_W - 1, RC_HALF_H - 1);
static const float  RES_SCALE    = BUFFER_HEIGHT / 1440.0;      // internal only: the cascade layout's travel unit (no setting uses it)
static const float  RC_DIV       = CRCGI_RESOLUTION_DIVISOR;    // full-res pixels per cascade texel
static const float2 CT_SIZE      = float2(CT_W, CT_H);          // contact march buffer (the Shadow)
static const float  CT_PX        = CT_DIV;                       // full-res pixels per contact texel
static const float3 LUMA         = float3(0.2126, 0.7152, 0.0722);

// Off-screen canvas: the cascade-resolution screen plus a border of CRCGI_CANVAS_MARGIN percent on each side.
#if CRCGI_CANVAS_MARGIN > 0
    #define CANVAS_PAD_W ((RC_HALF_W * CRCGI_CANVAS_MARGIN) / 100)
    #define CANVAS_PAD_H ((RC_HALF_H * CRCGI_CANVAS_MARGIN) / 100)
#else
    #define CANVAS_PAD_W 0
    #define CANVAS_PAD_H 0
#endif
#define CANVAS_W    (RC_HALF_W + 2 * CANVAS_PAD_W)
#define CANVAS_H    (RC_HALF_H + 2 * CANVAS_PAD_H)
static const float2 CANVAS_M     = float2(CANVAS_PAD_W, CANVAS_PAD_H) / float2(RC_HALF_W, RC_HALF_H);   // margin in screen uv
float2 ScreenToCanvas(float2 u) { return (u + CANVAS_M) / (1.0 + 2.0 * CANVAS_M); }
float2 CanvasToScreen(float2 c) { return c * (1.0 + 2.0 * CANVAS_M) - CANVAS_M; }

// A remembered texel's trust as a ray uses it: the long tail of almost-forgotten texels counts for less than its value (a texel at a
// third of its trust gives a fifth), so stale light and stale occluders fade out smoothly instead of lingering at low weight.
float CanvasTrustCurve(float w)
{
    w = saturate(w);
    return w * w * (2.0 - w);
}

// Sky map: premultiplied sky colour (rgb * confidence, confidence) over the screen; mip 6 is the 1 x 1 average.
#define SKYMAP_W 64
#define SKYMAP_H 32

uniform int framecount < source = "framecount"; >;
// The compute add-on's runtime switches (Half-Rate Update, Shadow Checkerboarding) are a constant of the compute kernels; the
// pixel-shader build runs with all of them off.
#ifndef CRCGI_COMPUTE_KERNEL
    #define CRCGI_OptimizationFlags 0u
#endif

// ============================================================================
// SECTION: Setup
// Set once per game.
// ============================================================================

uniform float FieldOfView <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 30.0; ui_max = 150.0;
    ui_label = "Vertical Field of View";
    ui_tooltip = "The game's VERTICAL field of view in degrees (convert it if the game only shows a horizontal\none). Positions, normals and the paths rays take are rebuilt from depth with it.\nCheck it in Debug View > Normals: a flat wall must be one even colour. Speckled or striped\nnormals mean the value is wrong.";
> = 60.00;

uniform int AutoFOV <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off (use the slider)\0Estimate from camera turns (experimental)\0";
    ui_label = "Automatic Field of View";
    ui_tooltip = "Measures the field of view from how the picture moves while the camera turns: a turn moves\nthe\nscreen's edges further than its middle, by an amount that depends only on the field of view.\nIt starts from Vertical Field of View and follows zooms and FOV changes while the camera\nturns.\nWhile the camera stands still or only moves sideways, and after a camera cut, it keeps the\nlast\nvalue it measured. Moving the Vertical Field of View slider starts it again from the slider.\nSee Debug View > Field of View Estimate.";
> = 1;

uniform float AutoFOVResponse <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Automatic FOV Response (EXPERT)";
    ui_tooltip = "How quickly the automatic field of view follows a change (a zoom, aiming down sights).\nHigher = follows within fewer frames of turning, but more of each measurement's noise shows.\n0 = it no longer changes once it has settled.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

uniform float AutoFOVStrictness <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Automatic FOV Strictness (EXPERT)";
    ui_tooltip = "Which measurements are used at all: one whose own uncertainty is larger than 50 % of the\nvalue\n(at 0) down to 5 % (at 1) is ignored.\nRaise it if the estimate jumps while things move on screen; lower it if it never moves.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.3;

uniform float SkyDepthThreshold <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.0; ui_step = 0.0001;
    ui_label = "Sky Rejection Depth";
    ui_tooltip = "Linear depth (0 = camera, 1 = far plane) where the sky starts. Pixels at or beyond it get no\nGI, give no bounce, and rays pass through them.\nCheck it in Debug View > Linear Depth: the sky must be clearly separate from the terrain.\nToo low: far terrain is treated as sky and gets no GI. Too high (or the game's depth never\nreaches 1): the sky edge gets lit.\nGames spread depth very differently. With a long draw distance (racing, flight) the horizon\ncan sit at 0.99 or more, so set this just above it (Ctrl+click the slider to type a value\nsuch as 0.9995).";
> = 1.0;

// ============================================================================
// SECTION: Brightness
// How strong the GI is and how it is added to the image.
// ============================================================================

uniform float Intensity <
    ui_category = "Brightness"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 8.0;
    ui_label = "GI Intensity";
    ui_tooltip = "Master level of the GI that is added to the image. At 0 nothing is added and the picture is\nthe game's own, so raise it from there; at 0 every GI pass is skipped as well (it costs\nnothing). Debug View > GI Only shows the light by itself (it ignores this slider and uses\nDebug Gain), so you can judge the light before you add it.\nEvery other slider shapes the light, this one scales the result: set it last.";
> = 1.7;

uniform float FogDimsLighting <
    ui_category = "Brightness"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Fog Dims GI and Shadow (EXPERT)";
    ui_tooltip = "Add-on only, with fog layers chosen in its UI Exclusion tab (Fog column). The lighting is\nthen taken from the picture before the fog (fog gives no light and no bounce), and the GI\nand the Shadow are drawn under the fog: where the fog covers the picture they fade by this\nmuch times the fog's estimated opacity.\nThe opacity is estimated from how the fog changed the picture; on plain surfaces only a\nlower bound is\nknown (in the tests it read about half the real opacity there), so 1 is the default.\n1 = fully under the fog as estimated, 0 = on top of it as without fog layers. Nothing\nchanges without fog layers.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float DarkAreaBoost <
    ui_category = "Brightness"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Dark Area Boost (EXPERT)";
    ui_tooltip = "Extra GI on surfaces that are dark compared to the rest of the screen (shadows, interiors).\n0 = off. Raising it lifts dark areas; too much turns shadows into flat grey.\nWhat counts as dark is set by Dark Area Threshold, which does nothing while this is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.1;

uniform float DarkAreaThreshold <
    ui_category = "Brightness"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Dark Area Threshold (EXPERT)";
    ui_tooltip = "What counts as dark for Dark Area Boost, relative to the average brightness of the screen\n(measured every frame, so it follows day and night without retuning).\nLower = only the darkest surfaces get the boost. Higher = more of the screen counts as dark.\nDoes nothing while Dark Area Boost is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.05;

uniform float GIHeadroomRolloff <
    ui_category = "Brightness"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Highlight Rolloff (added light only) (EXPERT)";
    ui_tooltip = "Eases the added GI toward white instead of letting it clip in bright areas (the game's own\nimage is never changed). 0 = plain add, 1 = full easing. In HDR the ceiling is HDR Peak\nBrightness.\nRaise it if bright walls clip when GI Intensity is high. Too high flattens bright areas.\nRolloff Minimum Headroom sets the least room it assumes.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.17;

uniform float HeadroomFloor <
    ui_category = "Brightness"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.001; ui_max = 0.2;
    ui_label = "Rolloff Minimum Headroom (EXPERT)";
    ui_tooltip = "The least room Highlight Rolloff assumes above a pixel, so pixels that are already bright\nstill receive a little GI. Raise it if highlights look flat, lower it to protect them more.\nDoes nothing while Highlight Rolloff is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.03;

// ============================================================================
// SECTION: HDR & Color Range
// What the game outputs (SDR / HDR) and how much brightness range the light pickup keeps.
// ============================================================================

uniform int HDRInputMode <
    ui_category = "HDR & Color Range (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Auto (from the game's output format)\0SDR (sRGB)\0HDR scRGB (linear, 1.0 = 80 nits)\0HDR10 (PQ / ST 2084)\0";
    ui_label = "Game Output Signal (EXPERT)";
    ui_tooltip = "How the game's image is encoded. Auto reads it from ReShade. Set it by hand only if Auto is\nwrong (a washed-out or blown-out picture).\nIn HDR (scRGB or HDR10) the image is decoded to light, the GI is added there and it is\nencoded again, so highlights keep their range. The Tonemapper Conversion settings and Output\nDither are not used in HDR, and Highlight Rolloff works up to HDR Peak Brightness.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0;

uniform float HDRPaperWhite <
    ui_category = "HDR & Color Range (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 80.0; ui_max = 500.0; ui_step = 1.0;
    ui_label = "HDR Paper White (nits) (EXPERT)";
    ui_tooltip = "HDR only. The brightness of a white UI element in the game's HDR settings, in nits. Every\nthreshold the shader measures (emitters, sky, pickup) treats this as 1.0, so match the\ngame's own paper white or UI brightness setting. A wrong value shifts all of them.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 80.0;

uniform float HDRPeakNits <
    ui_category = "HDR & Color Range (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 400.0; ui_max = 10000.0; ui_step = 10.0;
    ui_label = "HDR Peak Brightness (nits) (EXPERT)";
    ui_tooltip = "HDR only. The game's peak brightness setting, in nits. Highlight Rolloff lets the added\nlight approach this instead of paper white. Too low clips the added light early.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 809.0;

uniform float HDRPickupBoost <
    ui_category = "HDR & Color Range (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "HDR Light Pickup (EXPERT)";
    ui_tooltip = "Lets bright sources (lamps, fire, sunlit spots) bounce more than a white wall. An SDR image\nsqueezes them into the top of the range, so on their own they would give no more light than\na wall. 0 = off. Raising it makes bright lights throw richer, more directional light; too\nmuch gives fireflies (small flickering bright dots). Mid grey and darker never change. HDR\nPickup Range is the ceiling.\nIn SDR the brightening follows the Input Tonemapper (set it to the game's curve, it is used\neven while Convert Tonemapper is off). In HDR output the real range above paper white is\nused instead. See Debug View > Emitters.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float HDRPickupRange <
    ui_category = "HDR & Color Range (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 16.0; ui_step = 0.1;
    ui_label = "HDR Pickup Range (EXPERT)";
    ui_tooltip = "The ceiling for HDR Light Pickup: the most a source may be brightened (times this). Higher =\nstronger lamps and highlights, more firefly risk. Does nothing while HDR Light Pickup is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4.0;

// ============================================================================
// SECTION: Tonemapper Conversion
// Optional: undo the game's tonemapper and apply another (SDR).
// ============================================================================

uniform bool ConvertTonemapper <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_label = "Convert Tonemapper";
    ui_tooltip = "Undoes the Input Tonemapper on the game's image, applies the Output Tonemapper instead, then\nadds the GI on top. SDR only (ignored in HDR). Off = the GI is added to the untouched image.\nTurn it on only if you want a different curve. If the picture changes while Output\nTonemapper equals Input Tonemapper, the input curve is wrong.\nWhile it is off, everything else in this section does nothing, except that the Input\nTonemapper still shapes HDR Light Pickup.";
> = false;

uniform int GameTonemap <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Reinhard\0ACES filmic (modern games)\0None (plain SDR)\0ACES 2.0 (modern games)\0AgX (Witcher 3 Remastered)\0Gran Turismo 7\0Uncharted 2 / Hable filmic\0ACES (Hill fit, many games)\0Uchimura (Gran Turismo Sport)\0";
    ui_label = "Input Tonemapper (the game's)";
    ui_tooltip = "The curve the game used to turn its light into the image, undone first. Nothing is detected,\npick the one that matches the game: ACES filmic or ACES 2.0 for most modern games, AgX for\nWitcher 3 Remastered, Uncharted 2 / Hable for many last-generation games, ACES (Hill fit)\nfor engines that use that fit, Uchimura for Gran Turismo Sport.\nUsed by Convert Tonemapper and by HDR Light Pickup. This curve always uses its published\nsettings, only the Output Tonemapper has tunables. ACES 2.0 uses simplified colour handling\nand the Gran Turismo 7 inverse is approximate for saturated colours.";
> = 4;

uniform int OutputTonemap <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Reinhard\0ACES filmic (modern games)\0None (plain SDR)\0ACES 2.0 (modern games)\0AgX (Witcher 3 Remastered)\0Gran Turismo 7\0Uncharted 2 / Hable filmic\0ACES (Hill fit, many games)\0Uchimura (Gran Turismo Sport)\0";
    ui_label = "Output Tonemapper";
    ui_tooltip = "The curve applied once the Input Tonemapper is undone. Set it equal to the Input Tonemapper\nfirst: the image must come back unchanged (apart from a clipped highlight). Then pick\nanother curve for a different look. Only used while Convert Tonemapper is on.\nThe tunables below this one only act on the curve picked here.";
> = 4;

uniform bool MatchMidGrey <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_label = "Match Mid-Grey (EXPERT)";
    ui_tooltip = "Tonemappers put mid grey at very different brightness. On: the light is scaled so mid grey\nlands where the Input Tonemapper put it, and only the contrast, highlight roll-off and\ncolour of the new curve change. Off: the curve is applied as it is and the overall\nbrightness shifts with it. Only used while Convert Tonemapper is on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform bool KeepClippedWhites <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_label = "Keep Clipped Whites (EXPERT)";
    ui_tooltip = "Pixels that are white in the game's image stay at least that white after the conversion.\nSome curves (AgX, ACES 2.0) do not reach white from the light level the inverse gives a\nclipped pixel, which would leave clipped highlights slightly grey. Only used while Convert\nTonemapper is on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform bool PickupAfterConversion <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_label = "Light Rays Pick Up After Conversion (EXPERT)";
    ui_tooltip = "Rays pick up the image after the tonemapper conversion (on) or the game's original image\n(off). Does nothing while Convert Tonemapper is off or in HDR. On costs one conversion per\neffect texel.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float TMDither <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Output Dither (levels) (EXPERT)";
    ui_tooltip = "Noise of this many 8-bit levels added to the final colour while Convert Tonemapper is on.\nUndoing and re-applying a curve stretches dark gradients, which shows as banding. Raise it\nif you see banding in dark gradients, too high shows as fine noise. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float InputExposure <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -3.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Input Exposure (EV) (EXPERT)";
    ui_tooltip = "How many stops brighter than standard the game fed light into its curve. It only moves where\nmid grey sits on the Input Tonemapper, which shifts where the new curve's highlight roll-off\nstarts relative to mid grey. Only matters with Match Mid-Grey on. 0 = standard, leave it\nunless mid grey looks wrong.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float OutputExposure <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -3.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Output Exposure (EV) (EXPERT)";
    ui_tooltip = "Stops added to the scene light before the Output Tonemapper, on top of Match Mid-Grey. A\ntaste control for the overall brightness of the converted image. Only used while Convert\nTonemapper is on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = -0.15;

uniform float OutputContrast <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Output Contrast (EXPERT)";
    ui_tooltip = "Contrast around mid grey before the Output Tonemapper: above 1 darks get darker and brights\nbrighter, below 1 the opposite. Mid grey stays where it is. 1 = off. Only used while Convert\nTonemapper is on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.05;

uniform float OutputSaturation <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Output Saturation (EXPERT)";
    ui_tooltip = "Colour saturation after the Output Tonemapper, around each pixel's own luminance. 1 = off, 0\n= grey. Only used while Convert Tonemapper is on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.00;

uniform float ReinhardWhite <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 100.0; ui_step = 0.5;
    ui_label = "Reinhard: White Point (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Reinhard. The scene light that maps to white. Lower\n= highlights clip sooner and look punchier, 100 = plain Reinhard.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 100.0;

uniform float HableShoulder <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.03; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Hable: Shoulder Strength (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. Higher = a harder, earlier\nhighlight roll-off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform float HableToe <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Hable: Toe Strength (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. Higher = darker, more crushed\nshadows.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.2;

uniform float HableWhite <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3.0; ui_max = 20.0; ui_step = 0.1;
    ui_label = "Hable: White Point (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. The scene light that maps to\nwhite.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 11.2;

uniform float GT7Shoulder <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.6; ui_step = 0.005;
    ui_label = "Gran Turismo 7: Shoulder (alpha) (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. How softly the highlights roll off\n(higher = a harder shoulder).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

uniform float GT7LinearSection <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.2; ui_max = 0.7; ui_step = 0.005;
    ui_label = "Gran Turismo 7: Linear Section (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. Where the straight part ends and\nthe shoulder starts, as a fraction of the peak. Higher = more of the picture stays linear.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.44;

uniform float GT7Toe <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.8; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Gran Turismo 7: Toe Strength (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. How much the shadows are pushed\ndown (1 = none).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.28;

uniform float UchContrast <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Uchimura: Contrast (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Slope of the straight part of the curve.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float UchLinearStart <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Uchimura: Linear Section Start (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Where the toe ends and the straight part\nbegins.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.22;

uniform float UchLinearLength <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 0.8; ui_step = 0.005;
    ui_label = "Uchimura: Linear Section Length (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. How long the straight part is before the\nshoulder.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float UchToe <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Uchimura: Toe (black tightness) (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Higher = darker, tighter shadows.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.33;

uniform int AgXLook <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Base\0Punchy\0Golden\0";
    ui_label = "AgX: Look (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is AgX. Base is the plain curve, Punchy adds contrast\nand saturation, Golden adds a warm tint.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0;

// ============================================================================
// SECTION: Multibounce
// Light that bounces more than once.
// ============================================================================

uniform bool Multibounce <
    ui_category = "Multibounce (EXPERT)"; ui_category_closed = true;
    ui_label = "Multibounce (EXPERT)";
    ui_tooltip = "Rays also pick up the GI that last frame put on the surface they hit, in that surface's\ncolour, so light bounces more than once and fills rooms, corridors and caves. It settles\nwithin a few frames. Off = a single bounce.\nLook at it in Debug View > Bounce Only, no sky. The other settings in this section do\nnothing while it is off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float MultibounceAmount <
    ui_category = "Multibounce (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Multibounce Strength (EXPERT)";
    ui_tooltip = "How much of last frame's GI a hit surface passes on (times its reflectance). 0 = no\nmultibounce. 1 = physical for the GI you see (it includes GI Intensity, so raising the\nintensity raises the bounce too). Above 1 rooms and caves glow. It always settles: the loop\nis held below 0.9 per bounce.\nIt is scaled down by Relit Pickup Bias, because the relit pickup already passes bounce on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform int MultibounceFromCascade <
    ui_category = "Multibounce (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = CRCGI_CASCADES;
    ui_label = "Multibounce From Cascade (EXPERT)";
    ui_tooltip = "The first cascade whose rays pick up multibounce (1 = all of them). Indoors most bounce\nlight comes from near surfaces, so 1 is what makes it visible in rooms. Higher values keep\nmultibounce to long-range light only.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float MultibounceAlbedo <
    ui_category = "Multibounce (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 0.9; ui_step = 0.01;
    ui_label = "Bounce Reflectance (estimate) (EXPERT)";
    ui_tooltip = "How much light an average surface reflects. It is combined with each surface's own colour,\nafter the colour of the light on it is divided out, so a white wall under red light bounces\nred light, not ever redder light. Higher = more bounce, lower = it settles sooner and rooms\nfill less.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.35;

uniform float MultibounceSpread <
    ui_category = "Multibounce (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Multibounce Spread (EXPERT)";
    ui_tooltip = "How wide the bounce is read around a hit. It follows the width of the ray that found the hit\n(near hits tight, far hits broad). 1 = matched to the ray, lower = sharper, higher = broader\nand slower to build up.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.8;

uniform float MultibounceSurfaceMatch <
    ui_category = "Multibounce (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Multibounce Surface Match (EXPERT)";
    ui_tooltip = "Weights the bounce read by depth and normal agreement with the hit surface, so the wall of a\ncorner is lit by bounce and not by blur. 0 = plain read.\nOnly used with CRCGI_SECONDARY_DIVISOR 0. With the map version (any other value) the bounce\nis weighted by depth only and this does nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

// ============================================================================
// SECTION: Bounce Shaping
// Contrast of the bounce strength.
// ============================================================================

uniform float BounceContrast <
    ui_category = "Bounce Shaping (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.6; ui_max = 2.0;
    ui_label = "Bounce Contrast Curve (ADV)";
    ui_tooltip = "Evens out or widens the gap between weak and strong bounce, around Bounce Curve Pivot. 1 =\noff. Below 1 weak bounce is lifted and strong bounce reduced (rooms look more even). Above 1\nweak gets weaker and strong stronger. The overall average stays about the same.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.625;

uniform float BouncePivot <
    ui_category = "Bounce Shaping (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.3;
    ui_label = "Bounce Curve Pivot (EXPERT)";
    ui_tooltip = "The bounce level the contrast curve leaves unchanged. Bounce brighter than this counts as\nstrong, dimmer as weak. Set it near your typical bounce level (Debug View > Bounce Only, no\nsky). Does nothing while Bounce Contrast Curve is 1.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.09;

uniform float BounceMaxGain <
    ui_category = "Bounce Shaping (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 16.0;
    ui_label = "Bounce Curve Max Gain (EXPERT)";
    ui_tooltip = "The most the contrast curve may multiply any bounce by. Caps the lift of very weak bounce,\nwhich would otherwise amplify noise. Only matters while Bounce Contrast Curve is below 1.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4.0;

// ============================================================================
// SECTION: Colors & Temperature
// Colour of the bounce light.
// ============================================================================

uniform float SaturationBoost <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.4;
    ui_label = "Bounce Saturation";
    ui_tooltip = "Colour saturation of the bounce light before it is added. 0 = as picked up. Raising it makes\ncoloured surfaces tint their surroundings more (colour bleeding). It shapes only what is\nshown, never the light that bounces again, so it cannot build up from frame to frame. The\ntop of the range is very strong, go in small steps.";
> = 1.0;

uniform float BlueFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blue Light Filter";
    ui_tooltip = "Desaturates bounce light whose hue is near Blue Filter Hue (toward grey). 0 = off, 1 =\nremoves the colour completely inside the hue band. Use it to stop sky-blue or cold surfaces\nfrom tinting everything blue.";
> = 0.0;

uniform float BlueFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blue Filter Hue";
    ui_tooltip = "The hue the blue filter targets, on the 0-1 colour wheel (0 red, 0.17 yellow, 0.33 green,\n0.5 cyan, 0.67 blue, 0.83 magenta). Does nothing while Blue Light Filter is 0.";
> = 0.67;

uniform float BlueFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Blue Filter Hue Width (EXPERT)";
    ui_tooltip = "How far around its hue the blue filter reaches (0-0.5). It fades out smoothly toward the\nedge. Does nothing while Blue Light Filter is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.33;

uniform float RedFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Red Light Filter";
    ui_tooltip = "Desaturates bounce light whose hue is near Red Filter Hue. 0 = off, 1 = full. Use it to calm\nwarm tints from lamps, sand or sunsets.";
> = 0.0;

uniform float RedFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Red Filter Hue";
    ui_tooltip = "The hue the red filter targets (0 red, 0.08 orange, 0.17 yellow). Does nothing while Red\nLight Filter is 0.";
> = 0.015;

uniform float RedFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Red Filter Hue Width";
    ui_tooltip = "How far around its hue the red filter reaches (0-0.5). Does nothing while Red Light Filter\nis 0.";
> = 0.305;

uniform float GreenFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Green Light Filter";
    ui_tooltip = "Desaturates bounce light whose hue is near Green Filter Hue. 0 = off, 1 = full. Use it to\nreduce green spill from grass and foliage.";
> = 0.0;

uniform float GreenFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Green Filter Hue";
    ui_tooltip = "The hue the green filter targets (0.17 yellow, 0.25 yellow-green, 0.33 green, 0.5 cyan).\nDoes nothing while Green Light Filter is 0.";
> = 0.333333;

uniform float GreenFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Green Filter Hue Width";
    ui_tooltip = "How far around its hue the green filter reaches (0-0.5). It fades out smoothly toward the\nedge. Does nothing while Green Light Filter is 0.";
> = 0.4;

uniform float GITemperature <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "GI Color Temperature (EXPERT)";
    ui_tooltip = "Shifts the GI warm (above 0) or cool (below 0). 0 = off; +1 / -1 move red and blue by 15 %\nin opposite directions.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = -0.0;

// The size of the red / blue shift at GI Color Temperature +1 or -1 (no longer a setting).
static const float TemperatureStrength = 0.15;
uniform float AlbedoResponse <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Surface Albedo Response (ADV)";
    ui_tooltip = "Makes the GI follow the surface's own colour. 0 = the GI is added as plain light. Higher =\ndarker parts of a surface (mortar, dirt, seams) receive less GI and coloured surfaces take\ncoloured light.\nThe albedo is estimated from the image (colour relative to the surrounding surface).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

// ============================================================================
// SECTION: Sky
// Tintable sky light, gated by the cascades' visibility.
// ============================================================================

uniform bool ProcessSkyColor <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_label = "Sky Light (EXPERT)";
    ui_tooltip = "Adds a tintable sky ambient to the GI, gated by the cascades' own visibility: probe\ndirections that escape upward carry sky light, blocked ones do not. Open areas get sky\nlight, crevices do not, and nothing gets darker. Needs Sky Light Strength above 0. Look at\nDebug View > Cascade Visibility.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = false;

uniform int SkyColorSource <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Scene Sky (sampled)\0Custom Color\0Blend Scene Sky + Custom\0";
    ui_label = "Sky Color Source (EXPERT)";
    ui_tooltip = "Where the sky tint comes from. Scene Sky: the average hue of the sky pixels found at 6\npoints near the top of the screen. Custom Color: Custom Sky Color. Blend: a mix set by\nBlend: Custom Amount. With no sky on screen the custom colour is used.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float3 SkyCustomColor <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "color";
    ui_label = "Custom Sky Color (EXPERT)";
    ui_tooltip = "Custom sky colour. Only its hue and saturation matter, the brightness of the sky light is\nset by Sky Light Strength. Used by the Custom and Blend sources.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(0.95, 0.64, 0.07);

uniform float SkyBlend <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blend: Custom Amount (EXPERT)";
    ui_tooltip = "Only used by 'Blend Scene Sky + Custom'. 0 = the sampled scene sky, 1 = the custom colour.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.13;

uniform float SkySaturation <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Sky Tint Saturation (EXPERT)";
    ui_tooltip = "Saturation of the sky tint. 0 = plain white sky light whatever the source, 1 = the sampled\nor custom colour as it is, above 1 = exaggerated.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.38;

uniform float SkyColorInfluence <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Sky Light Strength (EXPERT)";
    ui_tooltip = "Brightness of the sky ambient added to the GI. 0 = off. Small values are enough because it\nis added on top of the bounce; too much flattens the image with a uniform glow.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.005;

uniform float SkyOcclusionContrast <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0;
    ui_label = "Sky Occlusion Contrast (EXPERT)";
    ui_tooltip = "How hard the cascades' sky visibility cuts the sky light. 0 = ignores visibility (a flat\nambient everywhere). Higher = sky light drops off faster as an area becomes enclosed. It\nonly removes sky light, it never darkens the image. Look at Debug View > Cascade Enclosure.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2.19;

uniform float SkyVisibilityNorm <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Sky Fully-Open Threshold (EXPERT)";
    ui_tooltip = "Sky visibility at or above this counts as fully open. Lower = more areas count as fully\nopen, higher = only very open areas get the full sky light. 0 = any visibility counts as\nfully open.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.92;

uniform float SkyDirLow <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Sky Direction Start (EXPERT)";
    ui_tooltip = "Where a probe direction starts counting as sky-facing, by its upward component (-1 straight\ndown, 0 horizon, 1 straight up). Directions below this carry no sky light.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.65;

uniform float SkyDirHigh <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Sky Direction Full (EXPERT)";
    ui_tooltip = "The upward component at which a direction counts fully as sky-facing. The weight rises\nsmoothly between Sky Direction Start and this value.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.905;

uniform float SkyEdgeFade <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.3;
    ui_label = "Sky Screen-Edge Fade (EXPERT)";
    ui_tooltip = "Fades the sky light out within this fraction of the screen border, to hide that visibility\nis unknown past the edge. 0 = no fade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.015;

uniform bool SkyMapOn <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_label = "Directional Sky Map (EXPERT)";
    ui_tooltip = "Builds a small map of the sky's colour across the screen, so the sky light carries the sky's\ngradient (a sunset side, a blue zenith) instead of one average tint. It uses Sky Color\nSource and Sky Tint Saturation like the plain tint. Off = one average tint.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float SkyMapBrightness <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Sky Map Brightness Variation (EXPERT)";
    ui_tooltip = "How much of the sky's brightness gradient (not only its colour) reaches the GI. 0 = colour\nonly, 1 = brighter parts of the sky give proportionally more light. The average stays at Sky\nLight Strength either way. Only used with Directional Sky Map on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

// ============================================================================
// SECTION: Off-Screen Canvas & Edges
// What rays see when they leave the screen.
// ============================================================================

uniform float ScreenEdgeExtend <
    ui_category = "Off-Screen Canvas & Edges (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Screen Edge Extension (ADV)";
    ui_tooltip = "Rays that leave the screen beyond the canvas (or with the canvas off) pick up light times\nthis from just outside the screen where they left it: the remembered canvas texel next to\nthe border when there is one, otherwise the border pixel. Either way with its bounce\n(Multibounce), as an on-screen hit (cascades 1-3 only). Keeps light from vanishing at the\nborders but cannot invent what was never seen. 0 = off.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

uniform int OffscreenCanvas <
    ui_category = "Off-Screen Canvas & Edges (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Fading memory\0Permanent memory\0Permanent, world-space (experimental)\0";
    ui_label = "Off-Screen Canvas (EXPERT)";
    ui_tooltip = "Remembers the light (with its bounce) and depth of what left the screen in a border around\nit\n(CRCGI_CANVAS_MARGIN percent per side). Rays that leave the screen march on through it and\npick up light from it.\nFading memory: moved with the motion at the screen's border; the trust fades by Canvas\nMemory every frame.\nPermanent memory: moved the same way; nothing fades with time. What left the screen is kept\nuntil the screen\nshows that place again and refreshes it (anything that changed off screen stays as it was\nlast seen).\nPermanent, world-space: every remembered point is moved by the camera's own measured motion\n(its turn, roll,\nmovement and zoom, fitted to the whole screen each frame) at its remembered distance, so\nnear and far things\noff screen move apart the way they do in the world. Nothing fades with time or speed; a\npoint is only forgotten\nwhen it would come from outside the canvas. Where the motion fit is uncertain (very little\ntexture on screen) it\nmoves the memory like Permanent memory for that frame.\nEvery mode empties the memory on a camera cut. Fading and Permanent memory also fade with\ncamera speed\n(Canvas Speed Fade).\nSee Normals / Canvas View > Off-Screen Light Only for what it adds.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float CanvasStrength <
    ui_category = "Off-Screen Canvas & Edges (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Light Strength (ADV)";
    ui_tooltip = "How much a ray takes from the off-screen canvas compared with an on-screen hit (also scaled\nby how much that canvas texel is still trusted, see Canvas Memory). 0 = canvas light\nignored, 1 = like an on-screen hit.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

uniform float CanvasPersistence <
    ui_category = "Off-Screen Canvas & Edges (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.8; ui_max = 0.998; ui_step = 0.001;
    ui_label = "Canvas Memory (per frame) (EXPERT)";
    ui_tooltip = "How long light that left the screen is remembered. Each frame the trust in it is multiplied\nby this (the light keeps its full colour and brightness). 0.985 = half trust after about 0.8\ns at 60 fps, 0.995 = about 2.3 s. Lower = safer when the off-screen scene changes, higher =\nlight stays longer. Fading memory only: the permanent modes keep the trust a texel was\nstored with.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.99;

uniform float CanvasSpeedFade <
    ui_category = "Off-Screen Canvas & Edges (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Speed Fade (EXPERT)";
    ui_tooltip = "Forgets the canvas faster while the camera moves fast (racing games, fast traversal), where\nwhat was remembered no longer lines up with the world. Above a camera speed of about 1.5 %\nof the screen height per frame (a turn of about 45 degrees per second at 60 fps) the trust\nshrinks every frame, exponentially: the faster the camera, the faster it goes. 0 = off, 0.5\n= a 90 degree per second turn halves the trust in about 0.3 s, 1 = twice as fast. Fading and\nPermanent memory only: the world-space mode moves the memory with the camera's measured\nmotion instead.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.7;

uniform float CanvasShadow <
    ui_category = "Off-Screen Canvas & Edges (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Shadow Memory (EXPERT)";
    ui_tooltip = "How much of the contact shadow of what left the screen is stored in the canvas next to its\nlight. A surface that was enclosed (a doorway, the gap under a car, a corridor) keeps its\ndarkness off screen: rays that pass at it or behind it count as blocked by this share of its\nshadow, so the GI near the screen border does not brighten when the occluders around it\nleave the screen. The darkness fades with the trust in the canvas. 0 = only the light is\nremembered. Needs Shadow Amount above 0 (the contact march is its source).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.65;

// ============================================================================
// SECTION: Range & Falloff
// How far the GI and the Shadow reach: each has its own draw distance and fade.
// ============================================================================

uniform float GIDistanceCutoff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5;
    ui_label = "Max GI Distance (linear depth)";
    ui_tooltip = "Linear depth where the GI has fully faded out, pixels farther than this get none (look at\nDebug View > Linear Depth to see where your scene falls). Games spread depth differently, so\nthe useful value changes per game. Values above 1 never cut anything. Lower it to save GI on\nfar scenery.\nGI Distance Fade Width sets how gradual the fade is. Fade With Receiver Distance also\nweakens GI with depth, use that one for a gentle falloff and this one as a hard limit.";
> = 1.5;

uniform float GIDistanceFadeWidth <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "GI Distance Fade Width (EXPERT)";
    ui_tooltip = "Width of the fade before Max GI Distance, as a fraction of it. 0 = hard cut, 0.5 = fades\nover the last half. Wider = more gradual loss of GI with distance.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float ShadowDistanceCutoff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5;
    ui_label = "Max Shadow Distance (linear depth)";
    ui_tooltip = "Linear depth where the Shadow has fully faded out, the same way Max GI Distance fades the GI\nbut set on its own. Pixels farther than this get no shadow, and the contact march skips them\n(it costs nothing there). Lower it so shadows blend into the distance instead of darkening\nfog and haze. Values above 1 never cut anything. Look at Debug View > Linear Depth to see\nwhere your scene falls.\nShadow Distance Fade Width sets how gradual the fade is.";
> = 1.5;

uniform float ShadowDistanceFadeWidth <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "Shadow Distance Fade Width (EXPERT)";
    ui_tooltip = "Width of the fade before Max Shadow Distance, as a fraction of it. 0 = hard cut, 0.5 = fades\nover the last half. Wider = the shadows thin out more gradually with distance.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float ProximityCameraDistanceInfluence <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Fade With Receiver Distance (EXPERT)";
    ui_tooltip = "Weakens the GI of surfaces far from the camera, smoothly with depth. 0 = the same strength\nat every distance, 1 = nothing left at the far plane.\nIt overlaps with Max GI Distance (both fade the GI with depth): use this for a gentle\nfalloff and Max GI Distance as a hard limit.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.2;

uniform float HitDistanceFalloff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Hit Distance Falloff (EXPERT)";
    ui_tooltip = "Weakens light that a ray picks up far away, measured against the farthest cascade's reach,\nso it looks the same at every resolution. 0 = off, which is the physical result because\nradiance cascades already fade light with distance. About 0.3 is gentle, 1 is strong.\nFade With Receiver Distance looks at how far the receiving surface is from the camera, this\none at how far the light travelled.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.05;

// ============================================================================
// SECTION: Shadow
// Darkening of enclosed places (crevices, corners, the foot of objects), from the contact march (at half the screen resolution by
// default): a near segment for fine contact and a far segment for the shadows at the foot of objects.
// ============================================================================

uniform float ShadowAmount <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Shadow Amount";
    ui_tooltip = "How much darker places that are more enclosed than their surroundings get (crevices, joints,\ncorners, the foot of an object). Higher = darker; above 1 the darkening keeps deepening (2 =\ntwice the contrast of 1). 0 = off and every shadow pass is skipped (it costs nothing). Below\n0 the opposite: those places get more bounce light, as if the walls around them filled them\nwith light (-1 strongest).\nLook at Debug View > Shadow.";
> = 0.6;

uniform float ContactRangeTexels <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 6.0; ui_step = 0.05;
    ui_label = "Shadow Contact Range (texels) (EXPERT)";
    ui_tooltip = "The size of the area every Shadow Method compares a place with (only places more enclosed\nthan it darken), and how far the contact march's near segment looks, in effect texels (so a\npreset looks the same at every screen resolution). Small = tight joints and cracks only.\nLarger = shadows at the foot of objects. Cost does not depend on it. Does nothing while\nShadow Amount is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4.1;

uniform float ContactFarTexels <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 32.0; ui_step = 0.25;
    ui_label = "Shadow Far Range (texels) (ADV)";
    ui_tooltip = "Contact march and Bitmask + far march only. How much further than Shadow Contact Range (with\nthe bitmask, Bitmask Radius) the march keeps looking, in effect texels: the shadows at the\nfoot of objects and under overhangs, beyond the fine contact lines. Its steps grow with\ndistance and test against each surface's measured thickness, so a ray passing behind an\nobject is not shadowed by it; what it finds counts less the farther away it is (a third at\nthe end of the range, for a soft outer edge). 0 = the contact range only. Costs up to six\nmore depth reads per ray.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 18.0;

uniform float ContactBiasTexels <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Shadow Contact Depth Bias (texels) (ADV)";
    ui_tooltip = "How far behind the depth buffer a contact ray must be to count as blocked. Too low: flat\nsurfaces shadow themselves (speckle, stripes on slopes). Too high: shallow crevices vanish.\nRaise it if flat walls look dirty in Debug View > Shadow. Does nothing while Shadow Amount\nis 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform int ShadowMethod <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Contact march (8 rays)\0Visibility bitmask + far march\0Visibility bitmask only\0";
    ui_label = "Shadow Method (EXPERT)";
    ui_tooltip = "How the Shadow finds what encloses each place.\nContact march: 8 rays, each marched over Shadow Contact Range and then over Shadow Far\nRange.\nVisibility bitmask (in the manner of VBAO): a few slices through the pixel, each read both\nways over Bitmask Radius; every depth sample covers the angles from its front to its back\n(its measured thickness, so light passes behind thin objects), kept as bits of a 32-sector\nmask per slice. Fewer reads than the march and an even, low noise that the history smooths\nquickly.\nBitmask + far march: the bitmask replaces the march's contact segment; the 8 rays only march\nthe far segment.\nBitmask only: no march at all, about half the cost of the march and steadier from frame to\nframe; no far shadows beyond Bitmask Radius.\nBitmask + far march (default): the bitmask's contact and the far march's overhangs, each\ndirection counted once (the far march only looks past what the bitmask found open).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform int BitmaskSlices <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 4;
    ui_label = "Bitmask Slices (EXPERT)";
    ui_tooltip = "Visibility bitmask only. Slices through each pixel per frame (each read in both directions).\nThey turn a little every frame and from pixel to pixel, so the history fills the circle in.\nMore = less noise per frame, cost grows with it.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform int BitmaskSteps <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 16;
    ui_label = "Bitmask Steps (EXPERT)";
    ui_tooltip = "Visibility bitmask only. Depth samples per direction of a slice (twice this per slice).\nMore = small occluders are missed less often, cost grows with it.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4;

uniform float BitmaskRadiusTexels <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0; ui_step = 0.05;
    ui_label = "Bitmask Radius (texels) (ADV)";
    ui_tooltip = "Visibility bitmask only. How far the slices reach, in effect texels (the same at every\nscreen resolution).\nWith Bitmask + far march the far segment starts here.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 6.0;

uniform float BitmaskStepPower <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Bitmask Step Spacing (ADV)";
    ui_tooltip = "Visibility bitmask only. 1 = samples evenly spaced over Bitmask Radius; higher = packed near\nthe pixel and spread out further away (finer contact, coarser reach).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float BitmaskThickness <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Bitmask Thickness Scale (ADV)";
    ui_tooltip = "Visibility bitmask only. Scales the thickness measured behind each surface (the same\nmeasurement the GI's rays and the far march use). 1 = as measured. Lower = light passes\nbehind objects more readily; higher = objects block as if deeper.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float ShadowPenumbra <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Shadow Penumbra (ADV)";
    ui_tooltip = "Softens a shadow by the distance to what casts it, as the multibounce reads light over the\npenumbra of the ray that found it: an occluder d pixels away shades a band about d x 1.25 x\nthis wide, so the dark base where objects touch stays sharp and shadows cast from further\naway widen and lighten. The Shadow's blur reaches that far (up to 4 times its own reach, on\nthe same surface only). 0 = off. Works with every Shadow Method.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.85;


// ============================================================================
// SECTION: Temporal Accumulation
// Blending with previous frames; far-cascade accumulation and jitter.
// ============================================================================

uniform bool TemporalOn <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_label = "Temporal Accumulation (EXPERT)";
    ui_tooltip = "Blends the GI (lighting only, never the game image) with previous frames, moved with the\nmotion and rejected where depth or light disagree. It runs on the raw light BEFORE the\ndenoise. Off = every frame stands alone and the GI is noisy. The cascades from Far Cascades:\nAccumulate From Cascade onwards also keep their own longer history.\nThe other settings in this section do nothing while it is off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float TemporalFrames <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 64.0; ui_step = 0.5;
    ui_label = "Frames Accumulated (ADV)";
    ui_tooltip = "About how many frames the GI history represents. 1 = no accumulation. Higher = steadier\nlight but longer trails when the light changes. Far cascades accumulate more on top of this\n(see Far Cascades: Accumulation Growth), up to 64 frames.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 16.0;

uniform float TemporalLightGuard <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Light Change Guard (EXPERT)";
    ui_tooltip = "Drops the history where the light really changed. Differences inside the pixel's own noise\nare ignored first, so noise never counts as a change. A relative brightness difference of\nthis value beyond the noise gives no blend at all, half of it gives half. Lower = stricter\n(less ghosting, less smoothing).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.9;

uniform float TemporalDepthGuard <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 1.0; ui_step = 0.005;
    ui_label = "Depth Change Guard (EXPERT)";
    ui_tooltip = "Drops the history where the surface moved: a relative depth difference of this value gives\nno blend. Stops light trailing behind moving objects and in newly revealed areas. Lower =\nstricter.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.895;

uniform float MotionRejection <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 200.0; ui_step = 1.0;
    ui_label = "Motion Mismatch Rejection (EXPERT)";
    ui_tooltip = "How much the history is distrusted where the estimated motion could not find a good match\n(fast motion, moving objects). There the history is held close to the current frame's\nbrightness (within its own noise) and its weight lowered, at most to half, so the\naccumulation keeps running while anything moves. Higher = shorter trails, 0 = trust the\nmotion everywhere.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5.0;

uniform float TemporalJitter <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Ray Jitter Accumulation (ADV)";
    ui_tooltip = "Rotates every ray's start position and direction a little each frame (a 16-frame cycle) and\nlets the history average them, so thin or sparse geometry converges instead of sliding\nthrough a fixed pattern. The amount fades with each pixel's history confidence: new or\nrejected pixels use nearly fixed rays (no grain), settled pixels get the full jitter. 0 =\nfixed pattern.\nOnly works with Temporal Accumulation on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

uniform int FarAccumStart <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Far Cascades: Accumulate From Cascade (EXPERT)";
    ui_tooltip = "Cascades from this one onwards (1 = nearest) keep their own history, are jittered every\nframe, and accumulate more the farther they are. Far cascades have few, long rays, so their\nnoise is large and static and cannot be filtered spatially, accumulating jittered samples\naverages it out. Lower = steadier near-mid range, slower to react.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float FarAccumGrowth <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Far Cascades: Accumulation Growth (ADV)";
    ui_tooltip = "Each cascade from Far Cascades: Accumulate From Cascade onwards accumulates Frames\nAccumulated times this, once more for every step past the start cascade, capped at 64\nframes. 1 = the same as the rest of the GI. Higher = steadier far light that reacts more\nslowly to lighting changes.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.15;

uniform float FarJitter <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Far Cascades: Jitter (ADV)";
    ui_tooltip = "Moves the far cascades' probes within their tile, and their rays within their direction\ncell, a little every frame, so the accumulated history covers the whole tile instead of one\nfixed point. This is what removes the static noise of the far cascades. The amount fades\nwith each probe's history confidence, like Ray Jitter Accumulation. 0 = fixed pattern (the\nstatic noise stays).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.35;


// ============================================================================
// SECTION: GI Denoise
// Spatial smoothing of the GI at effect resolution. The Shadow has its own filter (Shadow Denoise).
// ============================================================================


uniform int DenoiseIterations <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0; ui_max = 5;
    ui_label = "Denoise Iterations (EXPERT)";
    ui_tooltip = "Edge-aware a-trous passes (5 x 5 taps each) on the accumulated light at the effect's\nresolution, before the upsample. 0 = off (only the temporal accumulation; the other denoise\nsettings then do nothing, Debug View > GI Before Denoise shows the light without it).\n The tap spacing doubles every pass (1, 2, 4, 8, 16 x Denoise Tap Spacing), so each extra\npass roughly doubles the reach: 2 = about 6 texels, 4 = 30, 5 = 62 effect texels each side\n(at Denoise Tap Spacing 1). Passes never blur across depth edges or surface corners.\nSettled, clean pixels stay sharp on their own; noisy and young ones are blurred widely. 5 =\nvery smooth, RTGI-like. 2-3 = sharper and cheaper. Shadows have their own filter (Shadow\nDenoise).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5;

uniform float DenoiseBlurStrength <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 8.0; ui_step = 0.1;
    ui_label = "Denoise Blur Strength (EXPERT)";
    ui_tooltip = "How much brightness difference the filter averages across (the luminance edge stop). Low =\nit keeps every light/dark boundary, including the noise itself (grainier). High = it blurs\nlight patterns together as long as depth and normal agree (very smooth, softer light\ndetail). Depth and normal edges are never crossed at any value.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5.0;

uniform float DenoiseStep <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Denoise Tap Spacing (texels) (EXPERT)";
    ui_tooltip = "Scales the tap spacing of every denoise pass (1 = contiguous taps in the first pass,\ndoubling per pass). Above 1 the reach grows without extra passes, but faint grid patterns\ncan appear. Below 1 the filter is finer and softer.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.05;

uniform float DenoiseVarianceGuide <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Variance Guided Denoise (EXPERT)";
    ui_tooltip = "Lets the measured noise of each pixel (from its accumulated history, or its neighbourhood\nwhile it is new) steer the filter: noisy pixels blur widely, clean ones stay sharp, so real\nlighting edges (a shadow boundary, a bright patch) survive. 0 = only depth and normal guide\nthe filter (smoothest, softens light detail).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

uniform float DenoiseDepthScale <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 20.0;
    ui_label = "Denoise Distance Shrink (EXPERT)";
    ui_tooltip = "Makes the blur smaller on distant surfaces (fewer pixels cover them, so a smaller kernel is\nenough). 0 = no shrink. Too high under-filters the distance.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform int DenoiseDepthMode <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Surface plane\0Relative depth\0Absolute depth\0";
    ui_label = "Denoise Edge Test (EXPERT)";
    ui_tooltip = "How a tap is judged to be on the same surface as the pixel.\nSurface plane: distance from the pixel's tangent plane (grazing floors stay smooth, objects\nin front or behind are rejected).\nRelative depth: depth difference relative to distance.\nAbsolute depth: plain depth difference (strict near, loose far).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float DenoiseDepthSharpness <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 8.0;
    ui_label = "Denoise Edge Sharpness (EXPERT)";
    ui_tooltip = "Strength of the edge test chosen in Denoise Edge Test. Higher = stricter (stops at smaller\ndepth steps, more residual noise near edges). Lower = more blur across edges.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.165;

uniform float DenoiseNormalPower <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Denoise Normal Power (EXPERT)";
    ui_tooltip = "Taps count by their normal agreement raised to this. Higher = the blur stops at creases and\ncorners. Lower = it blurs across them.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2.68;

// ============================================================================
// SECTION: GI Upsample
// The edge-aware upsample of the GI to full resolution.
// ============================================================================

uniform int UpsampleMode <
    ui_category = "GI Upsample (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Edge-aware, surface plane\0Edge-aware, relative depth\0Bilinear\0";
    ui_label = "GI Upsample (EXPERT)";
    ui_tooltip = "How the denoised GI reaches full resolution. Edge-aware: each pixel only takes light from\neffect texels on its own surface, and a thin feature that matches none takes the closest in\ndepth instead of a blend of other surfaces. Surface plane judges by distance from the\npixel's tangent plane, relative depth by the depth gap. Bilinear: plain filtering (cheapest,\nhalos at depth edges).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float UpsampleDepthSharpness <
    ui_category = "GI Upsample (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 8.0;
    ui_label = "Upsample Edge Sharpness (EXPERT)";
    ui_tooltip = "How strictly the edge-aware upsample sticks to the pixel's own surface. Higher = crisper\nedges, but thin features may pick a single tap. Lower = softer, more halo risk. Does nothing\nwith Bilinear.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.1;

uniform float UpsampleNormalPower <
    ui_category = "GI Upsample (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Upsample Normal Power (EXPERT)";
    ui_tooltip = "Upsample taps count by their normal agreement raised to this. Higher = sharper at creases.\nDoes nothing with Bilinear.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

// ============================================================================
// SECTION: Shadow Denoise
// Filtering of the contact march, separate from the GI's: its own history length, blur, edge guide and depth test.
// ============================================================================

uniform float ShadowTemporalFrames <
    ui_category = "Shadow Denoise (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 64.0; ui_step = 0.5;
    ui_label = "Shadow Frames Accumulated (ADV)";
    ui_tooltip = "About how many frames the Shadow's history represents, separate from the GI's Frames\nAccumulated.\n1 = no history. Higher = steadier shadows, but longer trails behind moving objects. The\nhistory is held inside the range of this frame's neighbours on the same surface, so it never\ndrifts far. Needs Temporal Accumulation.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 16.0;

uniform float ShadowBlur <
    ui_category = "Shadow Denoise (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Shadow Blur (ADV)";
    ui_tooltip = "Smooths the Shadow on its own surface (it never crosses a depth edge), separate from the GI\ndenoise.\n0 = no smoothing, 1 = the full blur, above 1 the blur also reaches further (twice as far at\n2).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float ShadowVarianceGuide <
    ui_category = "Shadow Denoise (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Shadow Variance Guide (ADV)";
    ui_tooltip = "Keeps the dark base of a shadow (where an object meets a surface) crisp instead of blurring\nit out.\nWhere the middle of the blur is darker than the blur's average by more than its spread, it\nis kept as it is. Strongest at the camera and fading out by Shadow Detail Distance, so far\nshadows and the soft reach of every shadow are simply blurred.\n0 = blur everything alike (the steadiest). Higher = crisper near bases; above 0.5 a thin\nbase starts to break into dashes along the effect's texel grid and more of its grain shows.\nFull filter (CRCGI_SHADOW_DENOISER 2): blurs less where a spot differs from the blur's mean,\ndarker or brighter, at every distance; there 0 is the steadiest by far.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.65;

uniform float ShadowDetailDistance <
    ui_category = "Shadow Denoise (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.001; ui_max = 0.5; ui_step = 0.001;
    ui_label = "Shadow Detail Distance (linear depth) (ADV)";
    ui_tooltip = "Simple filter only. Up to which distance Shadow Variance Guide keeps shadow bases crisp, in\nthe units of Max Shadow Distance (linear depth). The guard is strongest at the camera and\ngone at this distance; beyond it shadows are only blurred.\nLower = only the nearest shadows keep crisp bases. Higher = farther shadows keep them too\n(more of their grain shows).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform float ShadowDepthSharpness <
    ui_category = "Shadow Denoise (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Shadow Depth Sharpness (ADV)";
    ui_tooltip = "How strictly the Shadow blur stays on the texel's own surface.\nHigher = it stops at smaller depth steps (less smoothing across bumps and creases). Lower =\nmore smoothing across them.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

// ============================================================================
// SECTION: Edge Anti-Aliasing
// A morphological anti-aliasing pass (in the manner of SMAA 1x) on depth silhouettes, after everything else.
// ============================================================================

uniform bool EdgeAA <
    ui_category = "Edge Anti-Aliasing (ADV)"; ui_category_closed = true;
    ui_label = "Silhouette Anti-Aliasing (SMAA) (ADV)";
    ui_tooltip = "Smooths the stair-steps along silhouettes after the GI and the Shadow are composited: the GI\nis traced at a lower resolution and upsampled per pixel, so its edge follows the depth\nbuffer's pixel staircase. Edges are found from depth (by the full-resolution geometry pass),\nso textures, text and the UI are never blurred, only where one object stands in front of\nanother. Look at a silhouette against a lit wall to compare. CRCGI_EDGE_AA 0 removes its\npasses.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = false;

uniform float EdgeAAQuality <
    ui_category = "Edge Anti-Aliasing (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Silhouette AA Quality (EXPERT)";
    ui_tooltip = "1 = quality, 0 = performance. Sets how far along an edge it searches (4 to 24 pixels each\nway: longer, shallower staircases get a smooth gradient) and how small a depth step counts\nas a silhouette (3 % down to 1 % of the depth). Only edge pixels pay for the search.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

// ============================================================================
// SECTION: Light Pickup
// How a ray turns what it hits into light.
// ============================================================================

uniform float PreFilterGamma <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.6; ui_max = 1.6;
    ui_label = "Pre-Filter Gamma (EXPERT)";
    ui_tooltip = "Gamma on the picked-up light. Above 1 favours the brighter parts of the image, below 1 evens\nlit and dim surfaces out. It also changes which surfaces reach the Emitter Threshold.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.999998;

uniform float PickupBlurTexels <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.01;
    ui_label = "Pickup Blur (texels) (EXPERT)";
    ui_tooltip = "The image rays pick light from is softened once per frame over this radius, in effect\ntexels. Larger = steadier bounce and less sparkle from small bright details. Smaller =\nsharper but noisier. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float SurfaceBounceThreshold <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.3; ui_step = 0.001;
    ui_label = "Surface Bounce Threshold (ADV)";
    ui_tooltip = "The surface brightness at which a surface counts for half as a source of bounce light.\nDimmer surfaces count less and brighter ones more, smoothly, with no cutoff. Raise it to\nkeep shadowed and dark surfaces from lighting their surroundings. Debug View > Emitters\nshows what is sampled (grey = ordinary surfaces, black = nothing sampled).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.12;

uniform float EmitterThreshold <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0;
    ui_label = "Emitter Threshold";
    ui_tooltip = "Brightness above which a surface counts as a light source (an emitter) and gets Emitter\nBoost. Look at Debug View > Emitters: orange pixels are what the shader treats as emitters.\nRaise the threshold until only real lamps, fire and sunlit spots are orange, lower it if\nlamps are not.";
> = 0.515;

uniform float EmitterSensitivity <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 3.0;
    ui_label = "Emitter Sensitivity (transition sharpness) (EXPERT)";
    ui_tooltip = "How abrupt the step from ordinary surface to emitter is around Emitter Threshold. Higher = a\nsharp edge, lower = a gradual one (the transition is Emitter Threshold divided by this\nwide). It shows as the softness of the orange in Debug View > Emitters.\nWith Emitter Boost at 1 it only decides which surfaces keep their image colour for Relit\nPickup Bias.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

uniform float EmitterBoost <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 30.0;
    ui_label = "Emitter Boost (EXPERT)";
    ui_tooltip = "Multiplier on the light of emitters. 1 = lamps bounce like any lit wall. Higher = lamps and\nbright spots throw more light (and fireflies if too high). It multiplies on top of Pickup\nBrightness Cap, so a low cap does not limit it. See also HDR Light Pickup.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.35;

uniform float MaxSampleLuminance <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 4.0;
    ui_label = "Pickup Brightness Cap (fireflies) (EXPERT)";
    ui_tooltip = "The most light one surface may hand to a ray, before Emitter Boost and HDR Light Pickup\nmultiply it. Low = lamps and lit walls bounce about equally and there are no fireflies.\nHigher = brighter surfaces throw proportionally more light, and small bright lights give\nfireflies. In Debug View > Hit Radiance Buffer every surface that reaches this cap looks\nequally bright.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.1;

uniform float DarkSurfacesBlock <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.01;
    ui_label = "Dark Surfaces Block Rays (EXPERT)";
    ui_tooltip = "Makes dark surfaces shadow casters: the darker a surface, the thicker its hit band, so rays\nthat pass behind a dark object (armour, rock faces, shadowed bark) are blocked by it instead\nof picking up the bright light behind it. Dark objects then darken their surroundings. 0 =\noff, higher = stronger.\nWhat counts as dark is set by Surface Bounce Threshold. The thicker band is still limited by\nMax Hit Thickness.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float RelitBias <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Pickup Bias (geometry + lights + bounce) (EXPERT)";
    ui_tooltip = "The game's image is lit by the game (its baked ambient, shadow maps and light probes). At 0\na ray that hits a surface picks up exactly that. Raising it lights the surface again from\nwhat this effect knows: its reflectance (its colour with the large-scale lighting taken out)\ntimes the light that last frame's GI says reaches that spot. A surface the game left\nflat-lit but that is walled in now bounces what reaches it, and a surface the game lit from\na probe that is not there stops glowing.\nLight sources and bright, directly lit surfaces keep their image colour (see Relit Highlight\nKeep). 0 = image only, 1 = fully relit. It reduces Multibounce Strength by the same share,\nbecause the relit pickup already passes bounce on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform float RelitReflectance <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Reflectance (EXPERT)";
    ui_tooltip = "How much of the light that reaches a relit surface it hands on. Each bounce is this much\nweaker than the last, so lower values settle faster and keep rooms from filling with light,\nand higher values carry bounce farther. Does nothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

uniform float RelitDetail <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Albedo Detail (EXPERT)";
    ui_tooltip = "How much of a pixel's reflectance detail is kept (its brightness relative to the average\naround it, which divides out slow baked lighting). 0 = every surface reflects the same, only\nits hue is kept. 1 = full detail (the edge of a baked shadow may read as dark texture).\nDoes nothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float RelitDetailRadius <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 12.0; ui_step = 0.5;
    ui_label = "Relit Detail Radius (cascade texels) (EXPERT)";
    ui_tooltip = "How far around a pixel the baked lighting is assumed to be constant, in effect texels.\nLarger = broader shadows and light pools are removed from the reflectance, fine texture\nblurs into them. Does nothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 9.0;

uniform float RelitKeepBright <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Highlight Keep (EXPERT)";
    ui_tooltip = "Bright surfaces are mostly directly lit (sun, lamps), and direct light is in the image but\nnot in the GI, so they keep their image colour instead of being relit. 1 = surfaces above\nabout 0.25-0.7 of display brightness are never relit. 0 = only emitters are kept. Does\nnothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

// ============================================================================
// SECTION: Radiance Cascades
// Cascade layout, rays and steps.
// ============================================================================

uniform int RaysPerCell <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 4;
    ui_label = "Rays Per Cell (quality) (EXPERT)";
    ui_tooltip = "Each probe direction traces this many stratified sub-rays and averages them. More =\nsmoother, steadier cascades (the temporal history smooths further). Cost grows linearly.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform int StepsNear <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3; ui_max = 12;
    ui_label = "Ray Steps: Cascades 1-2 (near) (EXPERT)";
    ui_tooltip = "Samples per ray in cascades 1 and 2 (the short ones). Each ray only covers its own short\ninterval, so a few are enough. Raise it if thin geometry close to surfaces is missed. Cost\ngrows linearly.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 6;

uniform int StepsFar <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3; ui_max = 12;
    ui_label = "Ray Steps: Cascades 3+ (far) (EXPERT)";
    ui_tooltip = "Samples per ray in cascades 3 and up (the long ones). Long intervals need more steps to not\nskip thin geometry. Cost grows linearly.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 8;

uniform float CascadeReach <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Cascade Reach (screen diagonals) (EXPERT)";
    ui_tooltip = "How far the farthest cascade reaches, as a fraction of the screen diagonal (so it is\nresolution independent). The cascades from Reach Applies From Cascade onwards are spread\nevenly between the end of the cascade before them and this distance, the earlier cascades\nkeep their natural layout. Lower = the far cascades look at nearer geometry with finer steps\n(steadier). Higher = light from farther across the screen. Look at Show Single Cascade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform int ReachStartCascade <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Reach Applies From Cascade (EXPERT)";
    ui_tooltip = "The first cascade (1 = nearest) that Cascade Reach stretches. Cascades before it keep the\nnatural layout where each interval is 4 times the last. Lower = more cascades share the\nreach (each shorter and denser). Higher = only the last ones are stretched.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float CascadeOverlap <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5; ui_step = 0.01;
    ui_label = "Cascade Cross-Fade (EXPERT)";
    ui_tooltip = "Each cascade's rays continue this fraction into the next cascade's interval and fade out\nthere while the next one fades in. Removes rings at fixed distances from edges. Costs that\nfraction of extra steps. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform int AdaptiveRays <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Boost new areas\0Boost new areas, save on stable ones\0";
    ui_label = "Adaptive Ray Count (EXPERT)";
    ui_tooltip = "Uses the temporal history to decide how many rays a probe needs. Where the surface was\nhidden last frame (its depth or normal does not match, or it has no history yet) the probe\ntraces 4 rays per cell, so newly revealed areas clean up faster. 'Save' also traces one ray\nfewer where the history is settled (at least 4 frames on the same surface).\nOnly the geometry decides, not the motion match, so image noise never switches a probe\nbetween the two counts. Needs Temporal Accumulation on. Off = Rays Per Cell everywhere.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float StartJitterAmount <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Ray Start Jitter (draw distance vs noise) (EXPERT)";
    ui_tooltip = "Each ray's first sample sits at a fixed per-ray offset, so neighbouring rays probe different\nspots and thin or sparse far geometry is found on average. 1 = full offset (most coverage,\nsome pattern noise). 0 = every ray samples mid-step (no pattern noise, misses more). The\npattern is fixed per pixel, so it never flickers.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.28;

uniform float ConeFootprint <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Radiance Cone Blur (EXPERT)";
    ui_tooltip = "Rays sample a blurred copy of the light at a level that matches how wide their cone is at\nthe hit. Softens speckle from small bright lights. Higher = blurrier distant light. 0 = off.\nMax Cone Blur Mip limits how blurry it may get.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.405;

uniform float MaxConeMip <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 5.0;
    ui_label = "Max Cone Blur Mip (EXPERT)";
    ui_tooltip = "The blurriest level Radiance Cone Blur may use. Lower keeps far light sharper (and noisier).\nDoes nothing while Radiance Cone Blur is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2.88;

// ============================================================================
// SECTION: Merge & Gather
// How cascades are merged and read.
// ============================================================================

uniform float GatherSmoothing <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Gather Smoothing (quality) (EXPERT)";
    ui_tooltip = "How the final per-pixel GI reads the cascade probes. 0 = bilinear over 4 probes. Above 0 = a\nwider tent over 16 probes: smoother GI and less blockiness on the probe grid (still\nedge-aware). Costs a few more fetches per pixel.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform bool BilinearDirectionMerge <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_label = "Bilinear Direction Merge (quality) (EXPERT)";
    ui_tooltip = "When a cascade is merged into the one below, the parent's light for a direction is read with\nbilinear filtering between neighbouring direction cells instead of snapping to one cell.\nSmoother directions at no extra fetches. Leave it on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float ProbeDepthSharpness <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2.0; ui_max = 64.0;
    ui_label = "Probe Edge Sharpness (EXPERT)";
    ui_tooltip = "How strictly probes interpolate only with probes on the same surface (used by the gather and\nby cascade merging). Higher = crisper silhouettes and less light leaking across edges. Lower\n= smoother but more bleed.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 10.0;

uniform int ProbeWeightMode <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Relative depth + normal\0Surface plane distance\0";
    ui_label = "Probe Edge Weighting (EXPERT)";
    ui_tooltip = "How the merge, gather and structure lookup decide that a neighbouring probe lies on the same\nsurface. Relative depth + normal: depth gap relative to distance times normal agreement.\nSurface plane distance: distance from the receiver's tangent plane, which keeps floors and\nwalls seen at grazing angles smooth. Probe Edge Sharpness scales both.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0;

uniform float ProbeNormalPower <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Probe Normal Agreement Power (EXPERT)";
    ui_tooltip = "Only used with Relative depth + normal weighting. Probes count by their normal agreement\nraised to this. Higher = a probe on a differently facing surface counts for much less\n(sharper creases).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5.325;

uniform float MergeSharpnessFalloff <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Merge Sharpness Falloff (EXPERT)";
    ui_tooltip = "Makes the merge blend more freely in the coarse far cascades than in the fine near ones:\nProbe Edge Sharpness is divided by 1 plus this times the cascade number. 0 = the same\nsharpness at every cascade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float MergeHorizon <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "Merge Horizon Cutoff (EXPERT)";
    ui_tooltip = "A parent probe is skipped for a direction that lies closer than this to its horizon. Avoids\nreading grazing directions the parent's surface cannot see. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.315;

uniform float MergeEnergyCarry <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.6; ui_step = 0.005;
    ui_label = "Energy Carry (per cascade step) (EXPERT)";
    ui_tooltip = "How much of the light a farther cascade hands down survives the merge. Each merge multiplies\nit by this, once per 4x step in distance, so it compounds from the far cascades toward the\nnear ones. 1 = unchanged. Above 1 makes up the energy far cascades lose (missed thin\ngeometry, interpolation, depth rejection). Below 1 favours near light. Only light is scaled,\nnever visibility.\nEnergy Carry From Cascade limits which merges it applies to.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.4;

uniform int EnergyCarryStart <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Energy Carry From Cascade (EXPERT)";
    ui_tooltip = "Energy Carry applies to the light handed down by this cascade and every farther one (1 =\nnearest). 2 = every merge. Higher = only the far cascades are boosted and near light stays\nas traced. Does nothing while Energy Carry is 1.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float MergeVisibility <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Merge Visibility Check (EXPERT)";
    ui_tooltip = "When a cascade is merged into the one below, the straight line from the child probe to each\nparent probe is checked against the depth buffer (3 taps). A parent hidden behind something\n(a pillar, a wall edge) is down-weighted by this much, so light does not leak around\ncorners. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float MergeVisibilityTolerance <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.3; ui_step = 0.005;
    ui_label = "Merge Visibility Tolerance (EXPERT)";
    ui_tooltip = "How far, relative to its depth, a surface must stick out in front of the line between two\nprobes to count as blocking it. Higher = only clear occluders count (fewer false blocks on\nbumpy surfaces). Lower = stricter. Does nothing while Merge Visibility Check is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.06;

// ============================================================================
// SECTION: Depth Separation
// What blocks rays and which surfaces exchange light.
// ============================================================================

uniform float DepthSeparationLimit <
    ui_category = "Depth Separation (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 20.0;
    ui_label = "Depth Separation Limit (EXPERT)";
    ui_tooltip = "A surface only receives bounce from something close to it in depth, measured relative to\ndistance. At this value the bounce has faded to zero, so a character or pole far in front of\na wall no longer tints it. Lower = stricter. 20 = effectively off.\nLong draw distances (a road running to the horizon) need a high value. See also Far Cascade\nSeparation Relax and Foreground-to-Background Block.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 15.0;

uniform float DepthSeparationSoftness <
    ui_category = "Depth Separation (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0;
    ui_label = "Depth Separation Softness (EXPERT)";
    ui_tooltip = "How gradually the bounce fades out before the Depth Separation Limit. 1 = it starts fading\nat 0. A small value = full strength, then a sharp drop near the limit.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.725;

uniform float ForegroundBleedBlock <
    ui_category = "Depth Separation (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Foreground-to-Background Block (EXPERT)";
    ui_tooltip = "Extra strictness when the light comes from something closer to the camera than the surface\nreceiving it. 0 = the same limit both ways, 1 = the limit shrinks to 40% for foreground\nemitters. Stops foreground objects from painting the background.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.855;

uniform float DepthSeparationFarRelax <
    ui_category = "Depth Separation (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Far Cascade Separation Relax (EXPERT)";
    ui_tooltip = "Light that travels far across the screen usually comes from a surface at a different depth\n(the far end of a street or track), so the Depth Separation Limit rejects far hits much more\noften than near ones and the far cascades lose energy. This raises the limit for the far\ncascades: it is multiplied by 1 plus this times the cascade number. 0 = the same limit in\nevery cascade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float DepthTolScaling <
    ui_category = "Depth Separation (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relative Depth Tolerances (long draw distance) (EXPERT)";
    ui_tooltip = "Fixes depth checks on games with a very long far plane (racing, flight, open worlds). Ray\nDepth Drift Limit and the small offsets in the depth comparisons are written in absolute\nlinear depth. When the whole area around the camera sits at depth 0.001-0.05 those values\nare bigger than the geometry there: nothing is separated, and everything near the car looks\nflat.\n1 = every one of them is scaled by the depth of the surface being tested (relative to\nTolerance Reference Depth), so they hold at any distance. 0 = absolute units.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float DepthTolReference <
    ui_category = "Depth Separation (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.001; ui_max = 1.0; ui_step = 0.001;
    ui_label = "Tolerance Reference Depth (EXPERT)";
    ui_tooltip = "The linear depth at which the depth checks keep exactly the value on their own sliders while\nRelative Depth Tolerances is above 0. Nearer surfaces get proportionally smaller tolerances,\nfarther ones larger. Set it to the depth where your slider values already look right (the\ntypical depth around the car or the camera). Does nothing while Relative Depth Tolerances is\n0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.001;

// ============================================================================
// SECTION: Hit Detection
// When a ray counts as a hit: thickness, facing, ray depth model.
// ============================================================================

uniform int SilhouetteSearchSteps <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 6;
    ui_label = "Thickness Search Range (EXPERT)";
    ui_tooltip = "How far the shader searches for an object's edges in each of four directions, to measure how\nthick it is: values 1 to 6 search up to 1, 2, 4, 8, 16 or 32 full-resolution pixels. An edge\nbeyond the range counts as lying at its end, so a wider object gets the thickness the range\nproves (the least it can be), then Object Thickness Cap. A longer search measures wider\nobjects exactly and costs more depth reads.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 6;

uniform float SilhouetteDepthGap <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.2;
    ui_label = "Thickness Silhouette Gap (EXPERT)";
    ui_tooltip = "How far behind the object (relative to its depth, and to its own surface plane) a pixel must\nbe to count as the object's edge. Lower finds subtler edges but starts mistaking steep\nslopes and depth noise for edges. Higher only finds clear edges.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.16;

uniform float ThinObjectScale <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 8.0;
    ui_label = "Object Thickness Scale (EXPERT)";
    ui_tooltip = "Multiplies the measured thickness. Higher = thin objects get a wider hit band (rays hit them\nmore easily). Lower = rays pass behind them more easily.\nThe result is still limited by Object Thickness Cap, so once the measured thickness times\nthis reaches the cap, raising it further changes nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.675;

uniform float ObjectThickness <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 1.0;
    ui_label = "Object Thickness Cap (EXPERT)";
    ui_tooltip = "The most thickness a surface is given, as a fraction of its own depth: the upper limit of\nthe measured thickness (Thickness Search Range). The ray's own step and the surface slope\nadd on top of it, and Max Hit Thickness limits the total.\nRaise it if rays pass through thin objects and miss them. Too high and rays hit surfaces\nfrom far behind them (dark halos). If it is equal to or above Max Hit Thickness, Max Hit\nThickness decides and this changes nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.01;

uniform float HitFrontTolerance <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Hit Front Tolerance (EXPERT)";
    ui_tooltip = "How far IN FRONT of a surface, as a fraction of its hit band, a ray may stop and still count\nas a hit. 0 = the ray must be inside the band. Raise it if rays miss grazing surfaces\n(floors seen at a low angle) because they stop just short.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

uniform float HitThicknessCap <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Max Hit Thickness (fraction of depth) (EXPERT)";
    ui_tooltip = "The most any hit band may be thick, as a fraction of the surface's own depth, whatever it is\nmade of (object thickness, the ray's step, the surface slope). It matters for the long steps\nof the far cascades and for anything close to the camera, where the band can grow bigger\nthan the surface's own depth and rays hit the character or the grass next to the camera from\nfar behind, which darkens everything around the player and makes the far cascades splotchy.\nLower = stricter. 1 = effectively off.\nIf Object Thickness Cap plus the ray step is already below this, this changes nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.35;

uniform float FacingCheckIntensity <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Facing Check Intensity (EXPERT)";
    ui_tooltip = "How much a surface that faces away from the ray is dimmed. 0 = off (back-facing hits give\nfull light). 1 = fully respected: the back of a lit surface bounces little light. Very thin\nobjects fade the check out, because their normals are unreliable. Facing Check Steepness and\nFacing Check Bias do nothing at 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.99;

uniform float FacingCheckSlope <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 8.0;
    ui_label = "Facing Check Steepness (EXPERT)";
    ui_tooltip = "How sharply a hit switches between front-facing and back-facing. The facing weight is the\ndot product of the hit normal and the ray, times this, plus Facing Check Bias, limited to\n0-1. Higher = a sharper switch.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.87;

uniform float FacingCheckBias <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Facing Check Bias (EXPERT)";
    ui_tooltip = "How much light a surface seen exactly edge-on still gives (the added term of the facing\nweight, see Facing Check Steepness). Raise it so grazing hits still bounce, lower it to cut\nthem.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.59;

uniform int RayDepthModel <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Slope heuristic (changing FOV)\0Perspective-correct\0";
    ui_label = "Ray Depth Model (EXPERT)";
    ui_tooltip = "Where in depth a ray is when it reaches a point on screen.\nSlope heuristic: the perspective curve of a ray at the centre of the screen, with Ray Depth\nSlope standing in for the field of view. It does not read the Field of View, so it keeps\nworking in games whose field of view changes all the time (zoom, sprint, cutscenes) where no\nsingle Field of View value is right.\nPerspective-correct: the exact depth of the 3D ray there, from the Field of View. Best when\nthe Vertical Field of View is set correctly; rays start lifted off the surface by\nPerspective Ray Lift.\nBoth scale with the depth of the surface, so near and far geometry behave the same. Ray\nDepth Drift Limit caps both.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float PerspectiveLift <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0;
    ui_label = "Perspective Ray Lift (texels) (EXPERT)";
    ui_tooltip = "Only used with Perspective-correct. How far rays start off the surface along its normal, in\ntexels. Higher avoids rays hitting their own surface on curved or noisy geometry\n(self-shadow speckle). Too high loses contact bounce.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.185;

uniform float RayDepthSlope <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.2; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Ray Depth Slope (per screen height) (EXPERT)";
    ui_tooltip = "Only used with the Slope heuristic. How fast a ray recedes (or approaches) as it crosses the\nscreen, relative to the depth it started at: the view-plane height of the screen, 2 x\ntan(vertical FOV / 2). 1.15 matches 60 degrees, 1.68 matches 80, 2.86 matches 110. In a game\nwhose field of view changes, pick a value near the middle of its range: the curve keeps its\nperspective shape, only its rate is off by the ratio. Higher = rays leave the surface plane\nsooner.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.15;

uniform float RayDepthDriftLimit <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 10.0;
    ui_label = "Ray Depth Drift Limit (EXPERT)";
    ui_tooltip = "Caps how far a ray's expected depth may drift from the surface it started on, however far it\ntravels, so long rays cannot leave the depth range of everything on screen. Used by both ray\ndepth models. Games spread depth differently, so very long draw distances may need a\ndifferent value (or Relative Depth Tolerances).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.08;

// ============================================================================
// SECTION: Geometry Reconstruction
// How normals are rebuilt from depth.
// ============================================================================




uniform float SilhouetteAngle <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 30.0;
    ui_label = "Silhouette Angle (degrees) (EXPERT)";
    ui_tooltip = "A depth step between neighbouring pixels that is steeper than a surface this close to\nedge-on counts as a silhouette, not a slope. Higher = more steps count as silhouettes. Used\nby the normals rebuilt from depth (cascades, the full-resolution geometry of the upsample\nand the Shadow).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform bool SmoothNormals <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_label = "Smoothed Normals (EXPERT)";
    ui_tooltip = "Averages each normal rebuilt from depth with the rebuilt normals of 4 neighbours, for calmer\nGI and Shadow on rough detail and noisy depth (normal denoising). Applies to the\ncascade-resolution geometry and to the full-resolution geometry of the upsample and the\nShadow; thin features keep their camera-facing normal. Off = the normals as rebuilt (no\nextra cost).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float NormalSmoothTexels <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.15; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Normal Smoothing Radius (texels) (EXPERT)";
    ui_tooltip = "Distance of the 4 neighbours averaged into each rebuilt normal, in effect texels\n(CRCGI_RESOLUTION_DIVISOR screen pixels each). Larger = calmer normals and rounder corners.\nDoes nothing with Smoothed Normals off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.25;

uniform float NormalSmoothEdgeStop <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Normal Smoothing Edge Stop (EXPERT)";
    ui_tooltip = "Leaves neighbours that are off this pixel's surface plane out of the normal average. 0 =\nevery neighbour counts (a twig blends with the wall behind it), 1 = full edge stop. Does\nnothing with Smoothed Normals off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

// ============================================================================
// SECTION: Debug
// Look inside the pipeline. Leave on Off for normal use.
// ============================================================================

uniform int DebugView <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off\0GI Only\0Bounce Only, no sky\0Cascade Visibility\0Cascade Enclosure (1 - visibility)\0Normals\0Hit Radiance Buffer\0Linear Depth\0Object Thickness (red = thin)\0GI Before Denoise\0Shadow\0Motion Flow\0Emitters (sampled light and light sources)\0Field of View Estimate\0";
    ui_label = "Debug View";
    ui_tooltip = "Replaces the picture with an internal buffer, to check one stage at a time. GI-type views\nuse Debug Gain.\nGI Only / Bounce Only: the light by itself (the first thing to look at while tuning, it\nignores GI Intensity).\nCascade Visibility / Enclosure: the share of rays that reach nothing in any cascade (open\nsky or the far end of the reach), from the GI's own merge.\nNormals: a flat wall must be one even colour, speckle means the Field of View or depth setup\nis off.\nLinear Depth: the sky must be clearly separate from the terrain (Sky Rejection Depth).\nObject Thickness: red = thin (the measured thickness against Object Thickness Cap).\nShadow: the darkening factor of the Shadow section (mid grey = none, darker = shadowed).\nEmitters: what the shader samples light from and what it treats as a light source (grey =\nsampled light, orange = emitter, black = nothing sampled).\nFor the rebuilt normals and the off-screen canvas see Normals / Canvas View.";
> = 0;

uniform float DebugGain <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 1.0; ui_max = 40.0;
    ui_label = "Debug Gain";
    ui_tooltip = "Brightness multiplier for the GI-type debug views and the single-cascade view. It has no\neffect on the normal image.";
> = 6.0;

uniform int CascadeDebugLevel <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off\0Cascade 1 (nearest)\0Cascade 2\0Cascade 3\0Cascade 4\0Cascade 5\0Cascade 6 (needs CRCGI_CASCADES 6)\0";
    ui_label = "Show Single Cascade";
    ui_tooltip = "Shows ONE cascade on its own interval, with nothing merged in from the farther cascades (1 =\nnearest). Use it to tune Cascade Reach, the ray steps and the far-cascade accumulation.";
> = 0;

uniform int CascadeDebugMode <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Radiance (interval only)\0Hit Coverage (fraction of rays that hit/blocked)\0Cascade Probes\0";
    ui_label = "Cascade Debug Shows";
    ui_tooltip = "What the single-cascade view shows. Radiance: the light that cascade's rays picked up (times\nDebug Gain). Hit Coverage: the fraction of its rays that hit or were blocked (white =\neverything hit), which shows how much of the screen the cascade actually reaches.\nCascade Probes: where every probe of every cascade sits this frame, as dots over the dimmed\npicture (one colour per cascade, nearest first: white, cyan, green, yellow, magenta, blue;\nlarger dots for the coarser cascades). A ring instead of a dot is a probe that could not be\nplaced on a solid surface: orange = on a thin feature, red = on the sky or beyond Max GI\nDistance. With Show Single Cascade set, only that cascade is drawn. Works without Show\nSingle Cascade.";
> = 0;

// ============================================================================
// SECTION: Debug: Normals & Canvas
// The rebuilt normals and the off-screen canvas.
// ============================================================================

uniform int GBufferDebugView <
    ui_category = "Debug: Normals & Canvas"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Normals As Used (rebuilt from depth)\0Off-Screen Canvas (whole canvas, screen outlined)\0Off-Screen Light Only (GI from the canvas)\0";
    ui_label = "Normals / Canvas View";
    ui_tooltip = "Separate from Debug View.\nNormals As Used: the normals the effect rebuilds from depth, in its view space (x right, y\ndown, z away, times 0.5 plus 0.5).\nOff-Screen Canvas: the whole canvas scaled to the screen. The yellow frame is the visible\nscreen, outside it is the remembered border (blue = nothing remembered there yet).\nOff-Screen Light Only: the GI with every on-screen hit treated as a blocker without light\nand no sky, so only light found in the canvas border remains (times Debug Gain).";
> = 0;

// The view numbers the code tests: 3 normals, 7 canvas, 8 off-screen light only.
int GBView() { return (GBufferDebugView == 1) ? 3 : ((GBufferDebugView == 2) ? 7 : ((GBufferDebugView == 3) ? 8 : 0)); }

// ----------------------------------------------------------------------------
// Modules. A module whose master slider is 0 is off: every pass that only it needs returns at once here (discard keeps the target as
// it was), and the compute add-on does not dispatch those passes at all (the same tests are the manifest's pass conditions). The
// geometry passes (motion, full-resolution geometry, Prep) run while the GI or the Shadow is on; with GI Intensity and Shadow Amount
// both 0 only the tonemapper conversion and the edge anti-aliasing are left. A debug view keeps everything running.
// ----------------------------------------------------------------------------
bool DebugActive()   { return DebugView != 0 || GBufferDebugView != 0 || CascadeDebugLevel > 0 || CascadeDebugMode == 2; }
bool GIOn()          { return Intensity != 0.0 || DebugActive(); }
bool ShadowOn()      { return ShadowAmount != 0.0; }
bool GeometryOn()    { return GIOn() || ShadowOn(); }
bool SkyOn()         { return GIOn() && ProcessSkyColor; }
bool CanvasOn()      { return GIOn() && OffscreenCanvas != 0; }
bool MultibounceOn() { return GIOn() && Multibounce && MultibounceAmount > 0.0; }
bool PyramidOn()     { return GIOn() || (ShadowOn() && CRCGI_CONTACT_HIZ != 0); }


// ----------------------------------------------------------------------------
// Textures / samplers
// ----------------------------------------------------------------------------

// Cascade-resolution geometry, split by how it is read.
// GeoZ: linear depth in full float precision. The ray march, the segment visibility and the depth pyramid read only this.
// GeoN: xy = octahedral view-space normal, z = linear depth in half precision (sky stored as 4; for weights and tests, never for hits),
//       w = object thickness. The denoise, upsample, temporal and probe-weight taps read only this (8 bytes instead of 16).
texture2D CRCGIV3_GeoZ { Width = RC_HALF_W; Height = RC_HALF_H; Format = R32F; };
texture2D CRCGIV3_GeoN { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sGeoZ { Texture = CRCGIV3_GeoZ; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sGeoN { Texture = CRCGIV3_GeoN; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// Thin-feature amount of each texel (0 = solid surface, 1 = a feature too thin to rebuild: foliage, grass, wires), from the depth
// selection of the Prep pass. The Shadow fades out on it.
texture2D CRCGIV3_Thin { Width = RC_HALF_W; Height = RC_HALF_H; Format = R8; };
sampler2D sThin { Texture = CRCGIV3_Thin; };

// rgb = light a ray picks up where it hits, a = display luminance (change detection).
// Mips for the cone blur.
texture2D CRCGIV3_Rad { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 6; };
sampler2D sRad { Texture = CRCGIV3_Rad; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; };

// The cascades. rgb = merged radiance, a = transmittance: the share of rays that reached nothing (1 = open, 0 = hit/blocked).
// Linear filtering is used by the bilinear direction merge.
texture2D CRCGIV3_C0 { Width = RC_ATLAS_W0; Height = RC_ATLAS_H0; Format = RGBA16F; };
texture2D CRCGIV3_C1 { Width = RC_ATLAS_W1; Height = RC_ATLAS_H1; Format = RGBA16F; };
texture2D CRCGIV3_C2 { Width = RC_ATLAS_W2; Height = RC_ATLAS_H2; Format = RGBA16F; };
texture2D CRCGIV3_C3 { Width = RC_ATLAS_W3; Height = RC_ATLAS_H3; Format = RGBA16F; };
#if CRCGI_CASCADES >= 5
    texture2D CRCGIV3_C4 { Width = RC_ATLAS_W4; Height = RC_ATLAS_H4; Format = RGBA16F; };
#else
    texture2D CRCGIV3_C4 { Width = 1; Height = 1; Format = RGBA16F; };     // unused at 4 cascades
#endif
#if CRCGI_CASCADES >= 6
    texture2D CRCGIV3_C5 { Width = RC_ATLAS_W5; Height = RC_ATLAS_H5; Format = RGBA16F; };
#else
    texture2D CRCGIV3_C5 { Width = 1; Height = 1; Format = RGBA16F; };     // unused below 6 cascades
#endif
sampler2D sC0 { Texture = CRCGIV3_C0; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC1 { Texture = CRCGIV3_C1; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC2 { Texture = CRCGIV3_C2; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC3 { Texture = CRCGIV3_C3; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC4 { Texture = CRCGIV3_C4; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC5 { Texture = CRCGIV3_C5; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };

// Probe tables: what every texel of a probe needs that depends only on the probe, computed once per probe (one texel per probe).
// G: xy = where the probe sits (uv), z = its depth, w = history validity of the probe (0 = new area, 1 = settled).
// W: weights of the 4 bilinear parent probes for the merge (probe weight x segment visibility x bilinear weight).
// H: weights of the 4 history probes of the far-cascade accumulation, already normalised.
// R: xy = first history probe index, z = history trust, w = unused.
#define CRCGI_DEFINE_PROBE_TABLE(L, TW, TH) \
    texture2D CRCGIV3_PT##L##G { Width = TW; Height = TH; Format = RGBA32F; }; \
    texture2D CRCGIV3_PT##L##W { Width = TW; Height = TH; Format = RGBA32F; }; \
    texture2D CRCGIV3_PT##L##H { Width = TW; Height = TH; Format = RGBA16F; }; \
    texture2D CRCGIV3_PT##L##R { Width = TW; Height = TH; Format = RGBA32F; }; \
    sampler2D sPT##L##G { Texture = CRCGIV3_PT##L##G; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; }; \
    sampler2D sPT##L##W { Texture = CRCGIV3_PT##L##W; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; }; \
    sampler2D sPT##L##H { Texture = CRCGIV3_PT##L##H; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; }; \
    sampler2D sPT##L##R { Texture = CRCGIV3_PT##L##R; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
CRCGI_DEFINE_PROBE_TABLE(0, RC_PROBES_W0, RC_PROBES_H0)
CRCGI_DEFINE_PROBE_TABLE(1, RC_PROBES_W1, RC_PROBES_H1)
CRCGI_DEFINE_PROBE_TABLE(2, RC_PROBES_W2, RC_PROBES_H2)
CRCGI_DEFINE_PROBE_TABLE(3, RC_PROBES_W3, RC_PROBES_H3)
#if CRCGI_CASCADES >= 5
CRCGI_DEFINE_PROBE_TABLE(4, RC_PROBES_W4, RC_PROBES_H4)
#else
CRCGI_DEFINE_PROBE_TABLE(4, 1, 1)
#endif
#if CRCGI_CASCADES >= 6
CRCGI_DEFINE_PROBE_TABLE(5, RC_PROBES_W5, RC_PROBES_H5)
#else
CRCGI_DEFINE_PROBE_TABLE(5, 1, 1)
#endif

// Gathered GI at cascade resolution: rgb = GI (physical light, no bounce shaping yet), a = cascade transmittance (the light guard of
// the temporal accumulation, the visibility debug views).
texture2D CRCGIV3_Raw { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sRaw { Texture = CRCGIV3_Raw; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sRawLin { Texture = CRCGIV3_Raw; };   // debug view between texels

// Per cascade-0 probe: rgb = mean radiance, a = mean transmittance of its cells;
// P0B.r = sky-weighted transmittance, gba = sky map colour.
texture2D CRCGIV3_P0A { Width = RC_P0_W; Height = RC_P0_H; Format = RGBA16F; };
texture2D CRCGIV3_P0B { Width = RC_P0_W; Height = RC_P0_H; Format = RGBA16F; };
sampler2D sP0A { Texture = CRCGIV3_P0A; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sP0B { Texture = CRCGIV3_P0B; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Temporal accumulation of the raw gather, kept before the blur: rgb = GI (physical), a = linear depth. This is the light every
// feedback path reads (multibounce, relit pickup), so the blur never feeds back into the rays. Hist = last frame's copy.
#if CRCGI_SECONDARY_DIVISOR > 0
texture2D CRCGIV3_TA { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
#else
texture2D CRCGIV3_TA { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 5; };   // mips: the per-hit multibounce read
#endif
sampler2D sTA    { Texture = CRCGIV3_TA; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sTALin { Texture = CRCGIV3_TA; };
texture2D CRCGIV3_Hist { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sHist { Texture = CRCGIV3_Hist; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// Moments of the accumulated GI (r = mean luminance, g = mean of squares -> per-pixel variance) and last frame's copy.
texture2D CRCGIV3_Mom     { Width = RC_HALF_W; Height = RC_HALF_H; Format = RG16F; };
texture2D CRCGIV3_MomPrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = RG16F; };
sampler2D sMom     { Texture = CRCGIV3_Mom;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sMomPrev { Texture = CRCGIV3_MomPrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Denoise (a-trous ping-pong): rgb = GI, a = variance.
// Den = the result: rgb = GI after bounce shaping (what is shown), a = the image's luminance at the texel (Luma.r, for Surface Albedo
// Response: the upsample reads both with one fetch).
texture2D CRCGIV3_DenTmp  { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
texture2D CRCGIV3_DenTmp2 { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
texture2D CRCGIV3_Den     { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sDenTmp  { Texture = CRCGIV3_DenTmp; };
sampler2D sDenTmp2 { Texture = CRCGIV3_DenTmp2; };
sampler2D sDen     { Texture = CRCGIV3_Den; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sDenLin  { Texture = CRCGIV3_Den; };

// Once per frame: sky tint (current frame only).
texture2D CRCGIV3_SkyA { Width = 1; Height = 1; Format = RGBA16F; };
sampler2D sSkyA { Texture = CRCGIV3_SkyA; };
texture2D CRCGIV3_TM { Width = 1; Height = 1; Format = RGBA32F; };       // tonemapper conversion: x = exposure gain
sampler2D sTM { Texture = CRCGIV3_TM; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV3_Lum { Width = 1; Height = 1; Format = RGBA16F; };            // screen average brightness (log average of the surfaces in view)
sampler2D sLum { Texture = CRCGIV3_Lum; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Motion flow: colour of this frame and of the previous one (cascade resolution, with mips), and a coarse-to-fine block-matching
// flow on their mips. Flow.xy = where the picture moved since last frame (full-res px, previous -> current), Flow.z = how badly the
// best match still disagrees (mean luminance difference).
texture2D CRCGIV3_Luma     { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 4; };   // rgb = Y Co Cg of the image
texture2D CRCGIV3_LumaPrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 4; };   // rgb = Y Co Cg, previous frame
sampler2D sLuma     { Texture = CRCGIV3_Luma; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; };
sampler2D sLumaPrev { Texture = CRCGIV3_LumaPrev; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; };
texture2D CRCGIV3_AgePrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = R16F; };
sampler2D sAgePrev  { Texture = CRCGIV3_AgePrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// Frames of history behind each pixel of the accumulated GI.
texture2D CRCGIV3_Age { Width = RC_HALF_W; Height = RC_HALF_H; Format = R16F; };
sampler2D sAge { Texture = CRCGIV3_Age; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV3_Flow3 { Width = RC_HALF_W / 8; Height = RC_HALF_H / 8; Format = RGBA16F; };
texture2D CRCGIV3_Flow2 { Width = RC_HALF_W / 4; Height = RC_HALF_H / 4; Format = RGBA16F; };
texture2D CRCGIV3_Flow1 { Width = RC_HALF_W / 2; Height = RC_HALF_H / 2; Format = RGBA16F; };
texture2D CRCGIV3_Flow0 { Width = RC_HALF_W;     Height = RC_HALF_H;     Format = RGBA16F; };
sampler2D sFlow3 { Texture = CRCGIV3_Flow3; };
sampler2D sFlow2 { Texture = CRCGIV3_Flow2; };
sampler2D sFlow1 { Texture = CRCGIV3_Flow1; };
sampler2D sFlow0 { Texture = CRCGIV3_Flow0; };

// Last frame's GeoN (to validate reprojected history) and the min / max depth pyramid of this frame's geometry:
// rg = (nearest, farthest) surface depth in the footprint, sky ignored (min 1 / max 0 where there is only sky). Half precision is
// enough for both: they are compared with tolerances of a percent or more of the depth, never used as hit positions.
texture2D CRCGIV3_GeoPrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sGeoPrev { Texture = CRCGIV3_GeoPrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV3_Pyr1 { Width = RC_HALF_W / 2; Height = RC_HALF_H / 2; Format = RG16F; };
texture2D CRCGIV3_Pyr2 { Width = RC_HALF_W / 4; Height = RC_HALF_H / 4; Format = RG16F; };
texture2D CRCGIV3_Pyr3 { Width = RC_HALF_W / 8; Height = RC_HALF_H / 8; Format = RG16F; };
sampler2D sPyr1 { Texture = CRCGIV3_Pyr1; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sPyr2 { Texture = CRCGIV3_Pyr2; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sPyr3 { Texture = CRCGIV3_Pyr3; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Per-cascade history of the accumulated cascades (levels 1 and up = cascades 2 to 6, see Far Cascades: Accumulate From).
// Written by the pass of cascade 1 (Cascade0, the last cascade of the frame), so no separate copy pass is needed.
texture2D CRCGIV3_HC1 { Width = RC_ATLAS_W1; Height = RC_ATLAS_H1; Format = RGBA16F; };
texture2D CRCGIV3_HC2 { Width = RC_ATLAS_W2; Height = RC_ATLAS_H2; Format = RGBA16F; };
texture2D CRCGIV3_HC3 { Width = RC_ATLAS_W3; Height = RC_ATLAS_H3; Format = RGBA16F; };
#if CRCGI_CASCADES >= 5
    texture2D CRCGIV3_HC4 { Width = RC_ATLAS_W4; Height = RC_ATLAS_H4; Format = RGBA16F; };
#else
    texture2D CRCGIV3_HC4 { Width = 1; Height = 1; Format = RGBA16F; };
#endif
#if CRCGI_CASCADES >= 6
    texture2D CRCGIV3_HC5 { Width = RC_ATLAS_W5; Height = RC_ATLAS_H5; Format = RGBA16F; };
#else
    texture2D CRCGIV3_HC5 { Width = 1; Height = 1; Format = RGBA16F; };
#endif
sampler2D sHC1 { Texture = CRCGIV3_HC1; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHC2 { Texture = CRCGIV3_HC2; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHC3 { Texture = CRCGIV3_HC3; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHC4 { Texture = CRCGIV3_HC4; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHC5 { Texture = CRCGIV3_HC5; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Full-resolution geometry (one texel per screen pixel): rg = octahedral normal (0..1), b = thin feature (1 = a pixel in front of
// both sides 1 pixel away along 4 axes or 2 pixels away along x or y: a twig, a wire, a blade of grass). Read by the upsample (receiver normal) and by the Shadow.
texture2D CRCGIV3_GeoFull { Width = BUFFER_WIDTH; Height = BUFFER_HEIGHT; Format = RGB10A2; };
sampler2D sGeoFull { Texture = CRCGIV3_GeoFull; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#if CRCGI_EDGE_AA
// Edge anti-aliasing: silhouette edges of every pixel (r = on its left side, g = on its top side; written by the geometry pass from
// the depths it already reads).
texture2D CRCGIV3_Edges   { Width = BUFFER_WIDTH; Height = BUFFER_HEIGHT; Format = RG8; };
sampler2D sEdges { Texture = CRCGIV3_Edges; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#endif

// Contact march of the Shadow, at the contact resolution (CRCGI_CONTACT_DIVISOR; by default half the screen). r = transmittance of
// this frame's march, g = the linear depth it belongs to (the filter, the upsample and the history weigh by it). Only rendered while
// Shadow Amount is not 0.
texture2D CRCGIV3_ContactVB   { Width = CT_W; Height = CT_H; Format = RG16F; };     // the visibility bitmask (Shadow Method 1, 2): x = visibility, y = occluder distance (pixels)
sampler2D sContactVB      { Texture = CRCGIV3_ContactVB;   MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV3_ContactAcc  { Width = CT_W; Height = CT_H; Format = RGBA16F; };   // x = visibility, y = depth, z = occluder distance (pixels)
sampler2D sContactAcc     { Texture = CRCGIV3_ContactAcc;  MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#if CRCGI_SHADOW_DENOISER == 1
sampler2D sContactAccLin  { Texture = CRCGIV3_ContactAcc;  MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
// Simple filter: r = accumulated transmittance before the blur (the history, never blurred), g = depth, b = the blurred transmittance
// that is shown, a = the surround the Shadow compares it with. ContactFiltPrev = last frame's.
texture2D CRCGIV3_ContactFilt     { Width = CT_W; Height = CT_H; Format = RGBA16F; };
texture2D CRCGIV3_ContactFiltPrev { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactFilt     { Texture = CRCGIV3_ContactFilt;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sContactFiltPrev { Texture = CRCGIV3_ContactFiltPrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sContactFiltPrevLin { Texture = CRCGIV3_ContactFiltPrev; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
#define sContactOut sContactFilt
#define sContactLastLin sContactFiltPrevLin     // last frame's filtered Shadow (read before this frame's is made)
#define CONTACT_LAST_SHOWN(t) (t).b             // b = the blurred visibility that is shown (r is the unblurred history)
#else
// Full filter: history pass (ContactTemporal, last frame's = ContactHist), then the blur ping-pong.
texture2D CRCGIV3_ContactTemporal { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactTemporal { Texture = CRCGIV3_ContactTemporal; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV3_ContactHist { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactHist    { Texture = CRCGIV3_ContactHist; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// T1 = horizontal result, T2 = final, with b = the surround the Shadow compares it with (the plane-weighted ring of radius Shadow
// Contact Range around the texel).
texture2D CRCGIV3_ContactT1 { Width = CT_W; Height = CT_H; Format = RGBA16F; };
texture2D CRCGIV3_ContactT2 { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactT1      { Texture = CRCGIV3_ContactT1;   MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sContactT2      { Texture = CRCGIV3_ContactT2;   MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sContactT2Lin   { Texture = CRCGIV3_ContactT2;   MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
#define sContactOut sContactT2
#define sContactLastLin sContactT2Lin           // last frame's filtered Shadow (read before this frame's is made)
#define CONTACT_LAST_SHOWN(t) (t).r
#endif
#if CRCGI_SECONDARY_DIVISOR > 0
// Multibounce map: last frame's accumulated GI reprojected onto this frame's surfaces, premultiplied by its validity (rgb) with the
// validity in alpha, mipped so a ray can read it over the penumbra of the cascade that found the hit.
texture2D CRCGIV3_MB { Width = SEC_W; Height = SEC_H; Format = RGBA16F; MipLevels = 5; };
sampler2D sMB { Texture = CRCGIV3_MB; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; AddressU = CLAMP; AddressV = CLAMP; };
#endif

// Off-screen canvas (the radiance cache of what left the screen), in two textures:
// Canvas:  rgb = the light a ray picks up there (pickup and bounce), a = trust (1 = seen this frame, fading once off screen; the light
//          itself is kept at full strength).
// CanvasZ: r = distance from the camera, in full float (0 = nothing known yet). A distance, not the linear depth, because it stays
//          the same when the camera turns: the depth of a remembered point is rebuilt for wherever it sits on the canvas now.
//          g = darkness: the contact shadow the surface was in (1 - its contact transmittance) x Canvas Shadow Memory x trust.
// A ray reads CanvasZ first (8 bytes) and the light only where it can hit.
texture2D CRCGIV3_Canvas      { Width = CANVAS_W; Height = CANVAS_H; Format = RGBA16F; };
texture2D CRCGIV3_CanvasPrev  { Width = CANVAS_W; Height = CANVAS_H; Format = RGBA16F; };
texture2D CRCGIV3_CanvasZ     { Width = CANVAS_W; Height = CANVAS_H; Format = RG32F; };
texture2D CRCGIV3_CanvasZPrev { Width = CANVAS_W; Height = CANVAS_H; Format = RG32F; };
sampler2D sCanvas      { Texture = CRCGIV3_Canvas;      MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
sampler2D sCanvasPrev  { Texture = CRCGIV3_CanvasPrev;  MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
sampler2D sCanvasZ     { Texture = CRCGIV3_CanvasZ;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
sampler2D sCanvasZPrev { Texture = CRCGIV3_CanvasZPrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
// The camera this frame, measured once for the whole canvas: x = camera cut (1), y = camera speed (percent of the screen height per
// frame), zw = the camera's mean motion (full-resolution pixels).
texture2D CRCGIV3_CanvasCam { Width = 1; Height = 1; Format = RGBA32F; };
sampler2D sCanvasCam { Texture = CRCGIV3_CanvasCam; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Automatic field of view. CamSamples: the motion measured at a grid of points (xy = motion in screen units -1..1, z = weight,
// w = inverse depth, 0 for the sky). CamState and its previous frame, 4 x 1: texel 0 = the estimate (x = tan of half the vertical
// field of view, y = its variance, z = this frame's measurement against it in standard deviations, 0 = none used, w = the slider's
// value it started from); texels 1-3 = this frame's camera motion (the fit's nine unknowns, then the effective number of points,
// the fit's residual in pixels and 1 if the motion can be used), read by the world-space canvas.
#define CAM_GRID_W 16   // the CamSamples texture size below
#define CAM_GRID_H 9
texture2D CRCGIV3_CamSamples   { Width = 16; Height = 9; Format = RGBA32F; };
sampler2D sCamSamples { Texture = CRCGIV3_CamSamples; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV3_CamState     { Width = 4; Height = 1; Format = RGBA32F; };
texture2D CRCGIV3_CamStatePrev { Width = 4; Height = 1; Format = RGBA32F; };
sampler2D sCamState     { Texture = CRCGIV3_CamState;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCamStatePrev { Texture = CRCGIV3_CamStatePrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
float4 CamStateAt(int i) { return tex2Dlod(sCamState, float4((float(i) + 0.5) * 0.25, 0.5, 0, 0)); }
// What reads the camera motion: the automatic field of view (and its debug view) and the world-space canvas.
bool CamNeeded() { return AutoFOV != 0 || DebugView == 13 || OffscreenCanvas == 3; }

// Sky map and its previous frame.
texture2D CRCGIV3_SkyMap     { Width = SKYMAP_W; Height = SKYMAP_H; Format = RGBA16F; MipLevels = 7; };
texture2D CRCGIV3_SkyMapPrev { Width = SKYMAP_W; Height = SKYMAP_H; Format = RGBA16F; };
sampler2D sSkyMap     { Texture = CRCGIV3_SkyMap;     MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
sampler2D sSkyMapPrev { Texture = CRCGIV3_SkyMapPrev; MinFilter = POINT;  MagFilter = POINT;  MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };

// ----------------------------------------------------------------------------
// Basic helpers
// ----------------------------------------------------------------------------

float GetLinearDepth(float2 uv)
{
    return ReShade::GetLinearizedDepth(uv);
}

// NaN / Inf guard, checked on the bits so no compiler can fold it away.
bool IsBad(float3 v) { return any((asuint(v) & 0x7F800000u) == 0x7F800000u); }
float3 Finite(float3 v) { return IsBad(v) ? float3(0, 0, 0) : v; }            // GI may be negative after saturation boost
float3 Clean(float3 v)  { return IsBad(v) ? float3(0, 0, 0) : max(v, 0.0); }  // light is never negative

// Scale-invariant depth distance: a gap of 0.05 means something very different at depth 0.1
// than at depth 0.8.
// Relative Depth Tolerances: 1 at Tolerance Reference Depth, proportional to the depth elsewhere. Scales the absolute
// linear-depth tolerances so they stay valid when the far plane is very far (see the Occlusion & Depth Separation settings).
float DepthTolScale(float z)
{
    return lerp(1.0, max(z, 1.0e-5) / DepthTolReference, DepthTolScaling);
}

float DepthEps(float z) { return 0.05 * DepthTolScale(z); }

float RelDepth(float a, float b)
{
    float m = min(a, b);
    return abs(a - b) / (m + 0.02 * DepthTolScale(m));
}

float3 BoostSaturation(float3 color, float boost)
{
    float lum = dot(color, LUMA);
    return lerp(lum.xxx, color, 1.0 + boost);
}

float3 ClampLuminance(float3 color, float maxLum)
{
    float lum = dot(color, LUMA);
    return (lum > maxLum && lum > 0.0001) ? color * (maxLum / lum) : color;
}

float3 RGBtoHSV(float3 c)
{
    float4 K = float4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
    float4 p = lerp(float4(c.bg, K.wz), float4(c.gb, K.xy), step(c.b, c.g));
    float4 q = lerp(float4(p.xyw, c.r), float4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    float e = 1.0e-10;
    return float3(abs(q.z + (q.w - q.y) / (6.0 * d + e)), d / (q.x + e), q.x);
}

float3 ApplyHueFilter(float3 color, float targetHue, float hueWidth, float strength)
{
    if (strength <= 0.001)
        return color;
    float3 hsv = RGBtoHSV(color);
    float hueDist = abs(hsv.x - targetHue);
    hueDist = min(hueDist, 1.0 - hueDist);
    float weight = (1.0 - smoothstep(0.0, hueWidth, hueDist)) * strength;
    float lum = dot(color, LUMA);
    return lerp(color, lum.xxx, weight);
}

float3 ApplyColorFilters(float3 color)
{
    color = ApplyHueFilter(color, BlueFilterHue, BlueFilterWidth, BlueFilter);
    color = ApplyHueFilter(color, RedFilterHue, RedFilterWidth, RedFilter);
    color = ApplyHueFilter(color, GreenFilterHue, GreenFilterWidth, GreenFilter);

    if (abs(GITemperature) > 0.001)
    {
        float3 warm = color * float3(1.0 + TemperatureStrength, 1.0, 1.0 - TemperatureStrength);
        float3 cool = color * float3(1.0 - TemperatureStrength, 1.0, 1.0 + TemperatureStrength);
        color = lerp(color, GITemperature > 0.0 ? warm : cool, abs(GITemperature));
    }
    return color;
}

float3 ApplyBounceCurve(float3 c)
{
    float l = dot(c, LUMA);
    if (abs(BounceContrast - 1.0) < 0.001 || l <= 1e-5)
        return c;
    float s = pow(l / BouncePivot, BounceContrast - 1.0);
    return c * clamp(s, 0.0, BounceMaxGain);
}

float GetDistanceFade(float depth)
{
    float cutoff = GIDistanceCutoff;
    float fadeStart = cutoff * (1.0 - GIDistanceFadeWidth);
    return 1.0 - smoothstep(fadeStart, cutoff, depth);
}

// The Shadow's own draw distance, the same fade as the GI's with its own two settings.
float GetShadowDistanceFade(float depth)
{
    float cutoff = ShadowDistanceCutoff;
    float fadeStart = cutoff * (1.0 - ShadowDistanceFadeWidth);
    return 1.0 - smoothstep(fadeStart, cutoff, depth);
}

// Falloff of a hit: Hit Distance Falloff on the travel as a fraction of the full reach (t = 0..1), times the receiver's
// distance fade. Both are free of screen resolution and divisor.
float HitFalloff(float t, float receiverDepth)
{
    float f = 1.0 / (1.0 + 16.0 * HitDistanceFalloff * t * t);
    return f * lerp(1.0, saturate(1.0 - receiverDepth), ProximityCameraDistanceInfluence);
}

float3 SRGBToLinear(float3 c) { return (c <= 0.04045) ? c / 12.92 : pow(abs((c + 0.055) / 1.055), 2.4); }
float3 LinearToSRGB(float3 c) { return (c <= 0.0031308) ? c * 12.92 : 1.055 * pow(abs(c), 1.0 / 2.4) - 0.055; }

// ----------------------------------------------------------------------------
// Extra game tonemappers. Each one has a forward curve for scene-linear Rec.709 light and
// an inverse that undoes it. Inputs: 1.0 = reference white paper, mid grey about 0.18.
// ----------------------------------------------------------------------------

static const float3x3 M709_TO_2020 = float3x3(0.6274039, 0.3292830, 0.0433131,
                                              0.0690973, 0.9195404, 0.0113623,
                                              0.0163914, 0.0880133, 0.8955953);
static const float3x3 M2020_TO_709 = float3x3( 1.660490989, -0.587641056, -0.072849934,
                                              -0.124550493,  1.132899890, -0.008349397,
                                              -0.018150689, -0.100578909,  1.118729598);

// --- ACES 2.0, 100 nit SDR preset ---
// The tone scale is the one of the ACES 2 Output Transform (a Michaelis-Menten based S curve). The constants
// are derived for 100 nits and reproduce the published table (scene 0.18 / 1.0 / 2.0 -> 10 / 45.757 / 63.988
// nits). The colour handling is SIMPLIFIED: the colour is scaled by the luminance gain (hue preserved), then
// desaturated at constant luminance until it fits the display. The real transform does this in a CAM16-like
// JMh space with chroma-compression and gamut-compression tables, so saturated colours will differ.
static const float AC2_M2 = 1.047103762;
static const float AC2_S2 = 0.919858254;
static const float AC2_T1 = 0.04;
static const float AC2_G  = 1.15;

float AC2_Scale(float Y)                       // display luminance (1.0 = 100 nits) for scene luminance Y
{
    float yy = max(Y, 0.0);
    float f = AC2_M2 * pow(yy / (yy + AC2_S2), AC2_G);
    return max(f * f / (f + AC2_T1), 0.0);
}

float AC2_ScaleInv(float h)                    // closed-form inverse of the tone scale
{
    h = max(h, 0.0);
    float f = 0.5 * (h + sqrt(h * (h + 4.0 * AC2_T1)));
    float q = min(pow(f / AC2_M2, 1.0 / AC2_G), 0.999999);
    return AC2_S2 * q / (1.0 - q);
}

float3 TonemapACES2(float3 x)
{
    x = max(x, 0.0);
    float Y = dot(x, LUMA);
    if (Y <= 1.0e-6)
        return float3(0, 0, 0);
    float g = AC2_Scale(Y);
    float3 c = x * (g / Y);
    float mx = max(c.r, max(c.g, c.b));
    float tt = (mx > 1.0) ? (mx - 1.0) / max(mx - g, 1.0e-5) : 0.0;
    return saturate(lerp(c, float3(g, g, g), saturate(tt)));
}

float3 InvTonemapACES2(float3 y)
{
    float Yd = max(dot(y, LUMA), 1.0e-6);
    return y * (AC2_ScaleInv(Yd) / Yd);
}

// --- AgX (base contrast, as in Blender / Filament / three.js) ---
// linear sRGB -> Rec.2020 -> inset matrix -> log2 -> sigmoid -> outset matrix -> 2.2 gamma -> linear sRGB.
// The inverse is exact up to the clipping the forward pass does (colours pushed out of gamut are lost).
static const float3x3 AGX_709_TO_2020 = float3x3(0.6274, 0.3293, 0.0433,
                                                 0.0691, 0.9195, 0.0113,
                                                 0.0164, 0.0880, 0.8956);
static const float3x3 AGX_2020_TO_709 = float3x3( 1.6605, -0.5876, -0.0728,
                                                 -0.1246,  1.1329, -0.0083,
                                                 -0.0182, -0.1006,  1.1187);
static const float3x3 AGX_INSET  = float3x3(0.856627153315983,  0.0951212405381588, 0.0482516061458583,
                                            0.137318972929847,  0.761241990602591,  0.101439036467562,
                                            0.11189821299995,   0.0767994186031903, 0.811302368396859);
static const float3x3 AGX_OUTSET = float3x3( 1.1271005818144368,  -0.11060664309660323, -0.016493938717834573,
                                            -0.1413297634984383,   1.157823702216272,   -0.016493938717834257,
                                            -0.14132976349843826, -0.11060664309660294,  1.2519364065950405);
static const float3x3 AGX_INSET_INV  = float3x3( 1.197441077, -0.144261513, -0.053179564,
                                                -0.196474626,  1.354095131, -0.157620505,
                                                -0.146557417, -0.108284059,  1.254841476);
static const float3x3 AGX_OUTSET_INV = float3x3(0.899796956, 0.087199619, 0.013003425,
                                                0.111420989, 0.875575586, 0.013003425,
                                                0.111420989, 0.087199619, 0.801379392);
static const float3x3 AGX_INV_A = float3x3( 1.660512276, -0.587704679, -0.072866367,      // inverse of AGX_709_TO_2020
                                           -0.124563464,  1.132949121, -0.008272362,
                                           -0.018167504, -0.100559587,  1.118717035);
static const float3x3 AGX_INV_B = float3x3(0.62740944,  0.329260252, 0.043271894,        // inverse of AGX_2020_TO_709
                                           0.069124839, 0.919548614, 0.011320767,
                                           0.016423358, 0.088047848, 0.895616714);
static const float AGX_MIN_EV = -12.47393;
static const float AGX_MAX_EV = 4.026069;

float AgxSig(float x)                          // 6th order approximation of the AgX base contrast curve
{
    return x * (x * (x * (x * (x * (15.5 * x - 40.14) + 31.96) - 6.868) + 0.4298) + 0.1191) - 0.00232;
}

float AgxSigDeriv(float x)
{
    return x * (x * (x * (x * (93.0 * x - 200.7) + 127.84) - 20.604) + 0.8596) + 0.1191;
}

float AgxSigInv(float tv)                      // monotonic on 0..1: bisection, then two Newton steps
{
    tv = clamp(tv, -0.0023, 0.9985);
    float lo = 0.0;
    float hi = 1.0;
    [unroll]
    for (int i = 0; i < 10; i++)
    {
        float mid = 0.5 * (lo + hi);
        if (AgxSig(mid) < tv)
            lo = mid;
        else
            hi = mid;
    }
    float x = 0.5 * (lo + hi);
    x = x - (AgxSig(x) - tv) / max(AgxSigDeriv(x), 1.0e-3);
    x = x - (AgxSig(x) - tv) / max(AgxSigDeriv(x), 1.0e-3);
    return saturate(x);
}

float3 AgxApplyLook(float3 v, int look)             // on the AgX base-contrast signal, before the outset matrix
{
    if (look == 0)
        return v;
    float3 slope = (look == 1) ? float3(1.0, 1.0, 1.0) : float3(1.0, 0.9, 0.5);
    float power = (look == 1) ? 1.35 : 0.8;
    float sat = (look == 1) ? 1.4 : 1.3;
    v = pow(max(v * slope, 0.0), power);
    float l = dot(v, LUMA);
    return l + sat * (v - l);
}

float3 TonemapAgXP(float3 x, int look)
{
    float3 v = mul(AGX_709_TO_2020, max(x, 0.0));
    v = mul(AGX_INSET, v);
    v = log2(max(v, 1.0e-10));
    v = saturate((v - AGX_MIN_EV) / (AGX_MAX_EV - AGX_MIN_EV));
    v = float3(AgxSig(v.x), AgxSig(v.y), AgxSig(v.z));
    v = AgxApplyLook(v, look);
    v = mul(AGX_OUTSET, v);
    v = pow(max(v, 0.0), 2.2);
    return saturate(mul(AGX_2020_TO_709, v));
}

float3 TonemapAgX(float3 x) { return TonemapAgXP(x, 0); }

float3 InvTonemapAgX(float3 y)
{
    float3 v = mul(AGX_INV_B, y);
    v = pow(max(v, 0.0), 1.0 / 2.2);
    v = mul(AGX_OUTSET_INV, v);
    v = float3(AgxSigInv(v.x), AgxSigInv(v.y), AgxSigInv(v.z));
    v = exp2(v * (AGX_MAX_EV - AGX_MIN_EV) + AGX_MIN_EV);
    return max(mul(AGX_INV_A, mul(AGX_INSET_INV, v)), 0.0);
}

// --- Gran Turismo 7 tone mapping, SDR (250 nit paper white), ICtCp variant ---
// A port of the published sample (Polyphony Digital, MIT License, 2025): a per-channel curve with toe, linear
// part and convergent shoulder is blended with a version that keeps the original chroma in ICtCp and only takes
// the curve's luminance, and the chroma fades out near peak. Input: scene-linear light where 1.0 = 100 nits.
// The inverse below undoes only the per-channel curve, so it is exact for neutral colours and approximate
// (a few to ~10%) for saturated ones. Constants: peak 2.5, alpha 0.25, mid 0.538, linear section 0.444, toe 1.28,
// blend 0.6, chroma fade 0.98..1.16, SDR correction 0.4.
// Copyright (c) 2025 Polyphony Digital Inc., MIT License: permission is granted to use, copy, modify and
// distribute this software provided this notice is kept; the software is provided "as is", without warranty.
static const float GT7_PEAK = 2.5;
static const float GT7_MID  = 0.538;
static const float GT7_LIN  = 0.444;
static const float GT7_TOE  = 1.280;
static const float GT7_KA   =  2.963333333;
static const float GT7_KB   = -3.373351238;
static const float GT7_KC   = -0.539568345;
static const float GT7_TARGET_I = 0.602559155;     // ICtCp intensity of a grey at the peak

float GT7_Curve(float x)
{
    if (x < 0.0)
        return 0.0;
    if (x >= GT7_LIN * GT7_PEAK)
        return GT7_KA + GT7_KB * exp(x * GT7_KC);
    float wl = smoothstep(0.0, GT7_MID, x);
    return (1.0 - wl) * GT7_MID * pow(x / GT7_MID, GT7_TOE) + wl * x;
}

float GT7_CurveP(float x, float alpha, float lin, float toe)   // tunable version (output curve)
{
    float k = (lin - 1.0) / (alpha - 1.0);
    float kA = GT7_PEAK * lin + GT7_PEAK * k;
    float kB = -GT7_PEAK * k * exp(lin / k);
    float kC = -1.0 / (k * GT7_PEAK);
    if (x < 0.0)
        return 0.0;
    if (x >= lin * GT7_PEAK)
        return kA + kB * exp(x * kC);
    float wl = smoothstep(0.0, GT7_MID, x);
    return (1.0 - wl) * GT7_MID * pow(x / GT7_MID, toe) + wl * x;
}

float GT7_CurveInv(float c)
{
    c = min(c, 0.99 * GT7_PEAK);
    float linEnd = GT7_LIN * GT7_PEAK;
    if (c >= linEnd)
        return log((c - GT7_KA) / GT7_KB) / GT7_KC;
    float lo = 0.0;
    float hi = linEnd;
    [loop]
    for (int i = 0; i < 12; i++)
    {
        float mid = 0.5 * (lo + hi);
        if (GT7_Curve(mid) < c)
            lo = mid;
        else
            hi = mid;
    }
    return 0.5 * (lo + hi);
}

float GT7_PQEncode(float fb)                   // frame-buffer value (1.0 = 100 nits) -> PQ signal
{
    float y = max(fb, 0.0) * 0.01;
    float ym = pow(y, 0.1593017578125);
    return exp2(78.84375 * (log2(0.8359375 + 18.8515625 * ym) - log2(1.0 + 18.6875 * ym)));
}

float GT7_PQDecode(float n)                    // PQ signal -> frame-buffer value
{
    n = clamp(n, 0.0, 1.0);
    float np = pow(n, 1.0 / 78.84375);
    float l = max(np - 0.8359375, 0.0);
    l = l / (18.8515625 - 18.6875 * np);
    return pow(l, 1.0 / 0.1593017578125) * 100.0;
}

float3 GT7_RgbToICtCp(float3 rgb)              // linear Rec.2020 in
{
    float l = dot(rgb, float3(1688.0, 2146.0, 262.0)) / 4096.0;
    float m = dot(rgb, float3(683.0, 2951.0, 462.0)) / 4096.0;
    float s = dot(rgb, float3(99.0, 309.0, 3688.0)) / 4096.0;
    float lp = GT7_PQEncode(l);
    float mp = GT7_PQEncode(m);
    float sp = GT7_PQEncode(s);
    return float3((2048.0 * lp + 2048.0 * mp) / 4096.0,
                  (6610.0 * lp - 13613.0 * mp + 7003.0 * sp) / 4096.0,
                  (17933.0 * lp - 17390.0 * mp - 543.0 * sp) / 4096.0);
}

float3 GT7_ICtCpToRgb(float3 u)                // linear Rec.2020 out
{
    float l = u.x + 0.00860904 * u.y + 0.11103 * u.z;
    float m = u.x - 0.00860904 * u.y - 0.11103 * u.z;
    float s = u.x + 0.560031 * u.y - 0.320627 * u.z;
    float ll = GT7_PQDecode(l);
    float mm = GT7_PQDecode(m);
    float ss = GT7_PQDecode(s);
    return max(float3(3.43661 * ll - 2.50645 * mm + 0.0698454 * ss,
                     -0.79133 * ll + 1.9836 * mm - 0.192271 * ss,
                     -0.0259499 * ll - 0.0989137 * mm + 1.12486 * ss), 0.0);
}

float3 TonemapGT7P(float3 x, float alpha, float lin, float toe)
{
    float3 rgb = mul(M709_TO_2020, max(x, 0.0));
    float3 ucs = GT7_RgbToICtCp(rgb);
    float3 sk = float3(GT7_CurveP(rgb.r, alpha, lin, toe), GT7_CurveP(rgb.g, alpha, lin, toe), GT7_CurveP(rgb.b, alpha, lin, toe));
    float3 skU = GT7_RgbToICtCp(sk);
    float cs = 1.0 - smoothstep(0.98, 1.16, ucs.x / GT7_TARGET_I);
    float3 sc = GT7_ICtCpToRgb(float3(skU.x, ucs.y * cs, ucs.z * cs));
    float3 o = 0.4 * min(lerp(sk, sc, 0.6), GT7_PEAK);
    return saturate(mul(M2020_TO_709, o));
}

float3 TonemapGT7(float3 x) { return TonemapGT7P(x, 0.25, 0.444, 1.28); }

float3 InvTonemapGT7(float3 y)
{
    return float3(GT7_CurveInv(y.r / 0.4), GT7_CurveInv(y.g / 0.4), GT7_CurveInv(y.b / 0.4));
}

// --- Uncharted 2 / Hable filmic (exposure bias 2.0, white point 11.2) ---
// Per channel, with an exact closed-form inverse (a quadratic).
static const float HBL_A = 0.15;
static const float HBL_B = 0.50;
static const float HBL_C = 0.10;
static const float HBL_D = 0.20;
static const float HBL_E = 0.02;
static const float HBL_F = 0.30;
static const float HBL_WHITE_SCALE = 1.379064247;      // 1 / curve(11.2)

float3 TonemapHable(float3 x)
{
    float3 v = max(x, 0.0) * 2.0;
    float3 c = (v * (HBL_A * v + HBL_C * HBL_B) + HBL_D * HBL_E) / (v * (HBL_A * v + HBL_B) + HBL_D * HBL_F) - HBL_E / HBL_F;
    return saturate(c * HBL_WHITE_SCALE);
}

float HableInv(float y)
{
    y = min(y, 0.99);
    float tt = y / HBL_WHITE_SCALE + HBL_E / HBL_F;
    float qa = HBL_A * (tt - 1.0);
    float qb = HBL_B * (tt - HBL_C);
    float qc = HBL_D * (tt * HBL_F - HBL_E);
    float disc = max(qb * qb - 4.0 * qa * qc, 0.0);
    return max((-qb - sqrt(disc)) / (2.0 * min(qa, -1.0e-6)), 0.0) * 0.5;
}

// --- ACES, Hill's RRT+ODT fit (as in three.js: input scaled by 1/0.6) ---
static const float3x3 HILL_IN  = float3x3(0.59719, 0.35458, 0.04823,
                                          0.07600, 0.90834, 0.01566,
                                          0.02840, 0.13383, 0.83777);
static const float3x3 HILL_OUT = float3x3( 1.60475, -0.53108, -0.07367,
                                          -0.10208,  1.10813, -0.00605,
                                          -0.00327, -0.07276,  1.07602);
static const float3x3 HILL_IN_INV  = float3x3(1.764740972, -0.675777678, -0.088963294,
                                              -0.147027852, 1.160251512, -0.013223660,
                                              -0.036336830, -0.162436437, 1.198773267);
static const float3x3 HILL_OUT_INV = float3x3(0.643038249, 0.311186752, 0.045775457,
                                              0.059268690, 0.931436487, 0.009294916,
                                              0.005961901, 0.063929016, 0.930118384);

float3 TonemapHill(float3 x)
{
    float3 v = mul(HILL_IN, max(x, 0.0) / 0.6);
    v = (v * (v + 0.0245786) - 0.000090537) / (v * (0.983729 * v + 0.4329510) + 0.238081);
    return saturate(mul(HILL_OUT, v));
}

float HillRRTInv(float tv)                     // positive root of the per-channel rational fit
{
    tv = clamp(tv, 0.0, 0.99);
    float qa = 1.0 - 0.983729 * tv;
    float qb = 0.0245786 - 0.4329510 * tv;
    float qc = -(0.000090537 + 0.238081 * tv);
    return (-qb + sqrt(max(qb * qb - 4.0 * qa * qc, 0.0))) / (2.0 * qa);
}

float3 InvTonemapHill(float3 y)
{
    float3 tv = mul(HILL_OUT_INV, min(y, 0.99));
    float3 v = float3(HillRRTInv(tv.x), HillRRTInv(tv.y), HillRRTInv(tv.z));
    return max(mul(HILL_IN_INV, v), 0.0) * 0.6;
}

// --- Uchimura (Gran Turismo Sport), SDR: max brightness 1, no pedestal ---
// a = contrast, m = linear section start, l = linear section length, c = toe (black tightness).
float UchimuraCurve(float x, float a, float m, float l, float c)
{
    float l0 = (1.0 - m) * l / a;
    float S0 = m + l0;
    float S1 = m + a * l0;
    float CP = -a / (1.0 - S1);
    x = max(x, 0.0);
    float w0 = 1.0 - smoothstep(0.0, m, x);
    float w2 = (x >= S0) ? 1.0 : 0.0;
    float w1 = 1.0 - w0 - w2;
    float T = m * pow(max(x / m, 0.0), c);
    float L = m + a * (x - m);
    float S = 1.0 - (1.0 - S1) * exp(CP * (x - S0));
    return T * w0 + L * w1 + S * w2;
}

float3 TonemapUchimura(float3 x, float a, float m, float l, float c)
{
    return saturate(float3(UchimuraCurve(x.r, a, m, l, c), UchimuraCurve(x.g, a, m, l, c), UchimuraCurve(x.b, a, m, l, c)));
}

float UchimuraInv(float y)                     // published settings; the curve is monotonic: bisection in log space
{
    y = min(y, 0.99);
    float lo = log(1.0e-5);
    float hi = log(64.0);
    [loop]
    for (int i = 0; i < 20; i++)
    {
        float mid = 0.5 * (lo + hi);
        if (UchimuraCurve(exp(mid), 1.0, 0.22, 0.4, 1.33) < y)
            lo = mid;
        else
            hi = mid;
    }
    return exp(0.5 * (lo + hi));
}

// --- Hable with tunable shoulder (A), toe (D) and white point (W); B, C, E, F and the exposure bias stay fixed ---
float3 TonemapHableP(float3 x, float A, float D, float W)
{
    float3 v = max(x, 0.0) * 2.0;
    float3 c = (v * (A * v + HBL_C * HBL_B) + D * HBL_E) / (v * (A * v + HBL_B) + D * HBL_F) - HBL_E / HBL_F;
    float cw = (W * (A * W + HBL_C * HBL_B) + D * HBL_E) / (W * (A * W + HBL_B) + D * HBL_F) - HBL_E / HBL_F;
    return saturate(c / cw);
}

// Index: 0 Reinhard, 1 ACES filmic, 2 None, 3 ACES 2.0, 4 AgX, 5 Gran Turismo 7, 6 Hable, 7 ACES (Hill), 8 Uchimura.
// TonemapSel / InvToneVecSel: the INPUT side, always with the published settings.
float3 TonemapSel(int mode, float3 x)
{
    if (mode == 0)
        return x / (1.0 + x);
    if (mode == 1)                                                // ACES fit (Narkowicz)
        return saturate(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14));
    if (mode == 3)
        return TonemapACES2(x);
    if (mode == 4)
        return TonemapAgX(x);
    if (mode == 5)
        return TonemapGT7(x);
    if (mode == 6)
        return TonemapHable(x);
    if (mode == 7)
        return TonemapHill(x);
    if (mode == 8)
        return TonemapUchimura(x, 1.0, 0.22, 0.4, 1.33);
    return saturate(x);
}

// Inverse of the per-channel curves (below 1; the top 1% is clamped so it stays finite).
float InvToneScalarSel(int mode, float c)
{
    c = min(c, 0.99);
    if (mode == 0)
        return c / (1.0 - c);
    if (mode == 1)                                                // positive root of the ACES fit
    {
        float A = 2.43 * c - 2.51, B = 0.59 * c - 0.03, C = 0.14 * c;
        return (-B - sqrt(B * B - 4.0 * A * C)) / (2.0 * A);
    }
    if (mode == 6)
        return HableInv(c);
    if (mode == 8)
        return UchimuraInv(c);
    return c;
}

float3 InvToneVecSel(int mode, float3 y)
{
    if (mode <= 2 || mode == 6 || mode == 8)
        return float3(InvToneScalarSel(mode, y.r), InvToneScalarSel(mode, y.g), InvToneScalarSel(mode, y.b));
    y = min(y, 0.99);
    if (mode == 3)
        return InvTonemapACES2(y);
    if (mode == 4)
        return InvTonemapAgX(y);
    if (mode == 7)
        return InvTonemapHill(y);
    return InvTonemapGT7(y);
}

// The OUTPUT curve with its tunables.
float3 TonemapOutCurve(float3 x)
{
    int m = OutputTonemap;
    if (m == 0)                                                   // extended Reinhard
        return saturate(x * (1.0 + x / (ReinhardWhite * ReinhardWhite)) / (1.0 + x));
    if (m == 1)
        return saturate(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14));
    if (m == 3)
        return TonemapACES2(x);
    if (m == 4)
        return TonemapAgXP(x, AgXLook);
    if (m == 5)
        return TonemapGT7P(x, GT7Shoulder, GT7LinearSection, GT7Toe);
    if (m == 6)
        return TonemapHableP(x, HableShoulder, HableToe, HableWhite);
    if (m == 7)
        return TonemapHill(x);
    if (m == 8)
        return TonemapUchimura(x, UchContrast, UchLinearStart, UchLinearLength, UchToe);
    return saturate(x);
}


// ----------------------------------------------------------------------------
// HDR & Color Range: the game's output signal <-> the work signal. The work signal is what the whole effect measures and composites in:
// sRGB-encoded light with paper white at 1.0 (above 1 in HDR). SDR: the image itself.
// ----------------------------------------------------------------------------
int OutputSignal()
{
    if (HDRInputMode != 0)
        return HDRInputMode;
    return (BUFFER_COLOR_SPACE == 2) ? 2 : ((BUFFER_COLOR_SPACE == 3) ? 3 : 1);
}
bool SignalIsHDR() { return OutputSignal() >= 2; }

float3 PQToNits(float3 n)
{
    const float m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
    float3 p = pow(saturate(n), 1.0 / m2);
    return 10000.0 * pow(max(p - c1, 0.0) / max(c2 - c3 * p, 1.0e-6), 1.0 / m1);
}
float3 NitsToPQ(float3 l)
{
    const float m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
    float3 y = pow(saturate(l / 10000.0), m1);
    return pow((c1 + c2 * y) / (1.0 + c3 * y), m2);
}
static const float3x3 BT2020_TO_709 = float3x3( 1.6605, -0.5876, -0.0728, -0.1246, 1.1329, -0.0083, -0.0182, -0.1006, 1.1187);
static const float3x3 BT709_TO_2020 = float3x3( 0.6274,  0.3293,  0.0433,  0.0691, 0.9195,  0.0114,  0.0164,  0.0880, 0.8956);

float3 InToWork(float3 c)
{
    int sig = OutputSignal();
    if (sig <= 1)
        return c;
    float3 lin = (sig == 2) ? c * (80.0 / HDRPaperWhite) : mul(BT2020_TO_709, PQToNits(c)) / HDRPaperWhite;
    return LinearToSRGB(max(lin, 0.0));
}

float3 WorkToOut(float3 w)
{
    int sig = OutputSignal();
    if (sig <= 1)
        return w;
    float3 lin = SRGBToLinear(max(w, 0.0)) * HDRPaperWhite;           // nits, Rec.709 primaries
    return (sig == 2) ? lin / 80.0 : NitsToPQ(max(mul(BT709_TO_2020, lin), 0.0));
}

// The picture the effect works on.
float3 BackBufferWork(float2 uv) { return InToWork(tex2Dlod(ReShade::BackBuffer, float4(uv, 0, 0)).rgb); }

// The brightest the composite may reach in the work signal (1 in SDR, the peak in HDR).
float WorkPeak() { return SignalIsHDR() ? LinearToSRGB(float3(HDRPeakNits / HDRPaperWhite, 0, 0)).x : 1.0; }

// ----------------------------------------------------------------------------
// Tonemapper conversion: game image (display colour) -> same scene on the Output Tonemapper.
// ----------------------------------------------------------------------------

// Once per frame: x = total gain on the scene light, y = the scene light that stays where it is under Output Contrast.
float4 TMStateCalc()
{
    float gain = 1.0;
    float pivot = 0.18;
    if (ConvertTonemapper)
    {
        float s = exp2(OutputExposure);
        gain = s;
        pivot = 0.18 * s;
        if (MatchMidGrey)
        {
            // Where the Input curve puts mid grey (moved by Input Exposure) ...
            float xm = 0.18 * exp2(InputExposure);
            float target = TonemapSel(GameTonemap, float3(xm, xm, xm)).x;
            // ... and the scene light that lands there on the (tunable) Output curve, found by bisection.
            float lo = log(1.0e-5);
            float hi = log(500.0);
            [loop]
            for (int i = 0; i < 26; i++)
            {
                float mid = 0.5 * (lo + hi);
                float v = exp(mid);
                if (TonemapOutCurve(float3(v, v, v)).x < target)
                    lo = mid;
                else
                    hi = mid;
            }
            float xo = exp(0.5 * (lo + hi));
            gain = (xo / xm) * s;
            pivot = xo * s;
        }
    }
    return float4(gain, pivot, 0.0, 1.0);
}

float3 ConvertTone(float3 c)
{
    float4 st = tex2Dlod(sTM, float4(0.5, 0.5, 0, 0));
    float3 lin = SRGBToLinear(saturate(c));
    float3 x = InvToneVecSel(GameTonemap, lin) * st.x;
    if (abs(OutputContrast - 1.0) > 1.0e-3)
        x = st.y * pow(max(x / st.y, 0.0), OutputContrast);
    float3 y = TonemapOutCurve(x);
    if (abs(OutputSaturation - 1.0) > 1.0e-3)
    {
        float l = dot(y, LUMA);
        y = max(lerp(float3(l, l, l), y, OutputSaturation), 0.0);
    }
    if (KeepClippedWhites)
    {
        float cw = smoothstep(0.93, 1.0, max(lin.r, max(lin.g, lin.b)));
        y = lerp(y, max(y, lin), cw * cw);
    }
    return LinearToSRGB(saturate(y));
}

float3 TMDitherApply(float3 c, float2 pixel)
{
    if (!ConvertTonemapper || TMDither <= 0.0 || SignalIsHDR())
        return c;
    float n1 = frac(52.9829189 * frac(dot(pixel, float2(0.06711056, 0.00583715))));
    float n2 = frac(52.9829189 * frac(dot(pixel + 19.19, float2(0.06711056, 0.00583715))));
    return c + (n1 + n2 - 1.0) * TMDither / 255.0;
}

// ----------------------------------------------------------------------------
// View-space geometry
// ----------------------------------------------------------------------------

float SliderTanHalf() { return tan(clamp(FieldOfView, 30.0, 150.0) * (RC_PI / 360.0)); }

// tan of half the field of view (x horizontal, y vertical): the slider's, or the automatic estimate when that is on.
float2 TanHalf()
{
    float t = SliderTanHalf();
    if (AutoFOV != 0)
    {
        float e = CamStateAt(0).x;
        if (e > 0.05)
            t = e;
    }
    return float2(t * BUFFER_ASPECT_RATIO, t);
}

float3 ViewPos(float2 uv, float z) { return float3((uv * 2.0 - 1.0) * TanHalf() * z, z); }
// Same as ViewPos with TanHalf() passed in, for loops that call it many times.
float3 ViewPosT(float2 uv, float z, float2 th) { return float3((uv * 2.0 - 1.0) * th * z, z); }
// pow(x, p) for x >= 0 with fast paths for the common exponents 1 and 2.
float PowN(float x, float p) { return (p == 1.0) ? x : ((p == 2.0) ? x * x : pow(x, p)); }
float2 ViewToUV(float3 p)          { return p.xy / (p.z * TanHalf()) * 0.5 + 0.5; }
float  PixelAngle()                { return 2.0 * TanHalf().y / float(BUFFER_HEIGHT); }   // view-plane units per full-res pixel
float  TexelSize(float z)          { return z * 2.0 * TanHalf().y / float(RC_HALF_H); }  // one cascade texel at depth z
// The same three with TanHalf() passed in (th), for code that has it already: the same arithmetic, without another tan() and
// automatic field of view read (the compiler does not merge those across loop iterations).
float2 ViewToUVT(float3 p, float2 th)  { return p.xy / (p.z * th) * 0.5 + 0.5; }
float  PixelAngleT(float2 th)          { return 2.0 * th.y / float(BUFFER_HEIGHT); }
float  TexelSizeT(float z, float2 th)  { return z * 2.0 * th.y / float(RC_HALF_H); }
float  TexelSizeFull(float z)      { return z * PixelAngle(); }                           // one full-res pixel at depth z

float2 OctEncode(float3 n)
{
    n = float3(n.xy, -n.z) / (abs(n.x) + abs(n.y) + abs(n.z));   // camera-facing normals land mid-square
    float2 s = float2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
    return (n.z >= 0.0) ? n.xy : (1.0 - abs(n.yx)) * s;
}

float3 OctDecode(float2 e)
{
    float3 n = float3(e, 1.0 - abs(e.x) - abs(e.y));
    float t = saturate(-n.z);
    n.xy += float2(n.x >= 0.0 ? -t : t, n.y >= 0.0 ? -t : t);
    n = normalize(n);
    return float3(n.xy, -n.z);
}

// Full-resolution normal and thin flag at a screen position.
float4 GeoFullAt(float2 u)
{
    float4 t = tex2Dlod(sGeoFull, float4(u, 0, 0));
    return float4(OctDecode(t.xy * 2.0 - 1.0), t.z);
}

// View-space normal at one full-res pixel. Axes: x right, y DOWN the screen, z away from the
// camera; camera-facing surfaces have negative z. The smaller one-sided depth difference is used per
// axis; a step steeper than the silhouette angle is an edge, and if even the smaller side is an edge
// (silhouette on both sides, a twig) the surface is assumed to face the camera on that axis.
// Normal rebuilt from depth only, by a robust plane fit over a (2R+1) x (2R+1) window of full-resolution depth taps (spacing 'stride'
// pixels). The plane z = z0 + a x + b y (x, y in pixels) is fitted by two rounds of re-weighted least squares: the first round's
// weights come from the smaller one-sided slope (the side of a depth step that still lies on the surface), the second from each tap's
// residual to that plane, so a tap on another surface (a silhouette, a twig in front of a wall) has no say. This averages out the
// quantisation and texture noise of the depth buffer.
// edge = a slope steeper than the silhouette angle was met; that axis then assumes a surface facing the camera.
// The taps of the fit: dz[(j + 2) * 5 + (i + 2)] = depth at (i, j) x stride pixels minus zc, for |i|, |j| <= R (the rest 0).
void ReconNormalTaps(float2 uv, float zc, int R, float stride, out float dz[25])
{
    float2 px = ReShade::PixelSize;
    [unroll]
    for (int j = -2; j <= 2; j++)
    {
        [unroll]
        for (int i = -2; i <= 2; i++)
        {
            dz[(j + 2) * 5 + (i + 2)] = 0.0;
            if (abs(i) <= R && abs(j) <= R && (i != 0 || j != 0))
                dz[(j + 2) * 5 + (i + 2)] = GetLinearDepth(uv + float2(float(i), float(j)) * stride * px) - zc;
        }
    }
}

// The fit itself, on taps already read (ReconNormalTaps).
float3 NormalFromPlane(float2 uv, float3 position, float w, float a, float b, out bool edge)
{
    // Projected planes are affine in 1/z. The slopes are measured per screen pixel.
    float2 halfTangent = TanHalf();
    float2 ndc = uv * 2.0 - 1.0;
    float2 gradient = float2(a * BUFFER_WIDTH, b * BUFFER_HEIGHT) * 0.5;
    float3 plane = float3(gradient / halfTangent, w - dot(gradient, ndc));
    float3 toCamera = -normalize(position);
    float3 normal = dot(plane, plane) > 1e-20 ? normalize(plane) : toCamera;
    normal *= dot(normal, toCamera) < 0.0 ? -1.0 : 1.0;
    float limit = sin(SilhouetteAngle * (RC_PI / 180.0));
    float blend = 1.0 - smoothstep(0.5 * limit, limit, dot(normal, toCamera));
    edge = blend > 0.0;
    return normalize(lerp(normal, toCamera, blend));
}

float3 ReconNormalFromTaps(float2 uv, float zc, float tanSil, int R, float stride, float dz[25], out bool edge)
{
    float3 pc = ViewPos(uv, zc);
    float w0 = rcp(zc);
    float tau = max(0.004 * w0, 2.0e-5 * w0 * w0);
    // Unrolled, and only the taps the fit reads: every index is a constant, so the taps stay in registers (a loop over the array
    // would index it at run time, which puts the whole array in slow local memory on some GPUs).
    [unroll]
    for (int tj = -2; tj <= 2; ++tj)
    {
        [unroll]
        for (int ti = -2; ti <= 2; ++ti)
        {
            if (abs(ti) <= R && abs(tj) <= R)
                dz[(tj + 2) * 5 + (ti + 2)] = rcp(max(zc + dz[(tj + 2) * 5 + (ti + 2)], 1e-4)) - w0;
        }
    }

    // First guess: the smaller one-sided slope per axis (depth change per pixel).
    float sxr =  dz[13] / stride;
    float sxl = -dz[11] / stride;
    float syd =  dz[17] / stride;
    float syu = -dz[7]  / stride;
    float a = (abs(sxr) < abs(sxl)) ? sxr : sxl;
    float b = (abs(syd) < abs(syu)) ? syd : syu;

    [unroll]
    for (int it = 0; it < 2; it++)
    {
        float sxx = 0.0, sxy = 0.0, syy = 0.0, sxz = 0.0, syz = 0.0, sw = 0.0;
        [unroll]
        for (int j2 = -2; j2 <= 2; j2++)
        {
            [unroll]
            for (int i2 = -2; i2 <= 2; i2++)
            {
                if (abs(i2) <= R && abs(j2) <= R && (i2 != 0 || j2 != 0))
                {
                    float2 o = float2(float(i2), float(j2)) * stride;
                    float zt = dz[(j2 + 2) * 5 + (i2 + 2)];
                    float res = zt - (a * o.x + b * o.y);
                    float w = exp(-(res * res) / (tau * tau)) / (1.0 + 0.25 * float(i2 * i2 + j2 * j2));
                    sxx += w * o.x * o.x;
                    sxy += w * o.x * o.y;
                    syy += w * o.y * o.y;
                    sxz += w * o.x * zt;
                    syz += w * o.y * zt;
                    sw += w;
                }
            }
        }
        float det = sxx * syy - sxy * sxy;
        if (det > 1.0e-3 && sw > 0.5)
        {
            a = (syy * sxz - sxy * syz) / det;
            b = (sxx * syz - sxy * sxz) / det;
        }
    }

    return NormalFromPlane(uv, pc, w0, a, b, edge);
}

float3 ReconNormalFit(float2 uv, float zc, float tanSil, int R, float stride, out bool edge)
{
    float dz[25];
    ReconNormalTaps(uv, zc, R, stride, dz);
    return ReconNormalFromTaps(uv, zc, tanSil, R, stride, dz, edge);
}

// The 3 x 3 version (one pixel apart): full-resolution users (debug views, the game-normal auto-align).
float3 ReconNormalAt(float2 uv, float zc, float tanSil, out bool edge)
{
    return ReconNormalFit(uv, zc, tanSil, 1, 1.0, edge);
}

float3 ViewNormalAtR(float2 uv, float zc, float tanSil, int R, float stride)
{
    bool edge;
    return ReconNormalFit(uv, zc, tanSil, R, stride, edge);
}

float3 ViewNormalAt(float2 uv, float zc, float tanSil) { return ViewNormalAtR(uv, zc, tanSil, 1, 1.0); }

// Smoothed Normals (Geometry Reconstruction): the rebuilt normal n at view position pc averaged with the rebuilt normals of 4
// neighbours, Normal Smoothing Radius effect texels away; Edge Stop leaves out neighbours that are off this pixel's tangent plane.
// The callers test SmoothNormals, so with it off the normal is exactly as rebuilt.
float3 SmoothRebuiltNormal(float2 uv, float3 pc, float3 n)
{
    static const float2 OFFS[4] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
    float tanSil = tan(SilhouetteAngle * (RC_PI / 180.0));
    float nsr = NormalSmoothTexels * RC_DIV;                 // texels -> screen pixels
    float2 o = ReShade::PixelSize * nsr;
    float foot = max(TexelSizeFull(pc.z) * max(nsr, 1.0), 1e-6);
    float3 sum = n;
    [unroll]
    for (int i = 0; i < 4; i++)
    {
        float2 u = uv + o * OFFS[i];
        float z = max(GetLinearDepth(u), 1e-4);
        if (z < SkyDepthThreshold)                             // the sky has no surface to average
        {
            // (an if-block, not 'continue': Direct3D's compiler cannot unroll a loop whose body ends early)
            float w = 1.0;
            if (NormalSmoothEdgeStop > 0.0)
            {
                float d = dot(ViewPos(u, z) - pc, n) / foot;
                w = lerp(1.0, exp(-d * d), NormalSmoothEdgeStop);
            }
            sum += ViewNormalAt(u, z, tanSil) * w;
        }
    }
    return (dot(sum, sum) > 1e-12) ? normalize(sum) : n;
}

// ----------------------------------------------------------------------------
// Hemisphere / cascade geometry helpers
// ----------------------------------------------------------------------------

// Probe tile size (directions per axis) of a cascade: 2, 4, 8, 16 (x BASE_TILE / 2).
int CascadeTile(int level)
{
    return CRCGI_BASE_TILE * ((level <= 0) ? 1 : ((level == 1) ? 2 : ((level == 2) ? 4 : ((level == 3) ? 8 : ((level == 4) ? 16 : 32)))));
}

// Accumulated cascades (Far Cascades: Accumulate From): own history, per-frame jitter, longer accumulation.
int FarStartLevel() { return clamp(FarAccumStart - 1, 1, CRCGI_CASCADES - 1); }
bool CascadeAccumulates(int level) { return TemporalOn && TemporalFrames > 1.0 && level >= FarStartLevel(); }

// Shirley-Chiu concentric map, unit square -> unit disk. Cells of a finer tile nest exactly inside
// cells of a coarser one, which the merge relies on.
float2 SquareToDisk(float2 xi)
{
    float2 o = xi * 2.0 - 1.0;
    float r, theta;
    if (abs(o.x) > abs(o.y))
    {
        r = o.x;
        theta = (RC_PI * 0.25) * (o.y / ((abs(r) > 1e-6) ? r : 1e-6));
    }
    else
    {
        r = o.y;
        theta = RC_PI * 0.5 - (RC_PI * 0.25) * (o.x / ((abs(r) > 1e-6) ? r : 1e-6));
    }
    return r * float2(cos(theta), sin(theta));
}

// Exact inverse of SquareToDisk.
float2 DiskToSquare(float2 d)
{
    float r = length(d);
    if (r < 1e-6)
        return float2(0.5, 0.5);

    float phi = atan2(d.y, d.x);
    if (phi < -RC_PI * 0.25)
        phi += 2.0 * RC_PI;

    float a, b;
    if (phi < RC_PI * 0.25)
    {
        a = r;
        b = a * phi / (RC_PI * 0.25);
    }
    else if (phi < RC_PI * 0.75)
    {
        b = r;
        a = (RC_PI * 0.5 - phi) * b / (RC_PI * 0.25);
    }
    else if (phi < RC_PI * 1.25)
    {
        a = -r;
        b = a * (phi - RC_PI) / (RC_PI * 0.25);
    }
    else
    {
        b = -r;
        a = (RC_PI * 0.5 - (phi - RC_PI)) * b / (RC_PI * 0.25);
    }
    return float2(a, b) * 0.5 + 0.5;
}

// Branch-free orthonormal basis (Duff et al.). Works for every unit normal.
void BuildFrame(float3 n, out float3 t, out float3 b)
{
    float s = (n.z >= 0.0) ? 1.0 : -1.0;
    float a = -1.0 / (s + n.z);
    float bb = n.x * n.y * a;
    t = float3(1.0 + s * n.x * n.x * a, s * bb, -s * n.x);
    b = float3(bb, s + n.y * n.y * a, -n.y);
}

// Cosine-weighted direction for a cell of the probe's direction tile.
float3 DirFromXi(float2 xi, float3 n, float3 t, float3 b)
{
    float2 d = SquareToDisk(xi);
    float lz = sqrt(max(0.0, 1.0 - dot(d, d)));
    return t * d.x + b * d.y + n * lz;
}

float4 FetchC0(int2 texel) { return tex2Dlod(sC0, float4((float2(texel) + 0.5) / CASC_SIZE, 0, 0)); }

// Geometry of one cascade-resolution texel: xy = octahedral normal, z = full-precision depth, w = thickness.
float4 FetchGeoTexel(int2 texel)
{
    float2 u = (float2(texel) + 0.5) / RC_SIZE;
    float4 gn = tex2Dlod(sGeoN, float4(u, 0, 0));
    return float4(gn.xy, tex2Dlod(sGeoZ, float4(u, 0, 0)).r, gn.w);
}
float GeoDepth(float2 uv) { return tex2Dlod(sGeoZ, float4(uv, 0, 0)).r; }

// Geometry of a cascade probe: one of five candidate texels of its tile (the centre and four taps a quarter tile away, at least one
// texel). The probe must sit somewhere it stays when the camera, a character or the wind moves the picture by a pixel. Two kinds of
// texel do not: thin features (poles, branches, wires, grass, marked by the Prep pass) cover a texel in one frame and miss it in the
// next, and the sky is no surface at all. A probe that jumps onto and off a pole re-traces from a different surface every frame, which
// is what made the cascade samples crawl along thin objects whenever anything moved. So the candidates are ranked: a solid surface
// first, then a thin feature, then the sky. Among the best rank the fine cascades keep the centre when it qualifies, the coarse ones
// (tile 8 texels and up, probes 16+ pixels apart) take the median depth, so they do not jump between a near and a far wall either.
// A thin feature takes its light from the solid probes around it (the gather weighs probes by surface agreement and falls back to
// them), which changes smoothly as it moves.
float ProbeRank(float4 g, float2 u)
{
    if (g.z >= SkyDepthThreshold)
        return 2.0;
    return (tex2Dlod(sThin, float4(u, 0, 0)).r >= 0.5) ? 1.0 : 0.0;
}

void ProbeGeometry(int level, int2 probe, out float4 g, out float2 uvp)
{
    int N = CascadeTile(level);
    int2 pc = min(probe * N + N / 2, RC_MAX_TEXEL);
    // Far Cascades: Jitter. The accumulated cascades move their probe within the middle half of its tile every frame (the same
    // offset for the cascade pass and for the merge that reads it), so the history averages the tile instead of one point.
    if (FarJitter > 0.0 && level >= 2 && CascadeAccumulates(level))
    {
        float h = frac(52.9829189 * frac(dot(float2(probe) + float(level) * 17.0, float2(0.06711056, 0.00583715))));
        float2 r2 = frac(float2(h, frac(h * 7.31 + 0.37)) + float(framecount % 256) * float2(0.7548776662, 0.5698402910));
        pc = clamp(pc + int2(floor((r2 - 0.5) * float(N) * 0.5 * FarJitter + 0.5)), int2(0, 0), RC_MAX_TEXEL);
    }
    int q = max(N / 4, 1);
    int2 t[5];
    t[0] = pc;
    t[1] = clamp(pc + int2(q, 0), int2(0, 0), RC_MAX_TEXEL);
    t[2] = clamp(pc - int2(q, 0), int2(0, 0), RC_MAX_TEXEL);
    t[3] = clamp(pc + int2(0, q), int2(0, 0), RC_MAX_TEXEL);
    t[4] = clamp(pc - int2(0, q), int2(0, 0), RC_MAX_TEXEL);
    float4 gc[5];
    float rk[5];
    float best = 2.0;
    [unroll]
    for (int i = 0; i < 5; i++)
    {
        gc[i] = FetchGeoTexel(t[i]);
        rk[i] = ProbeRank(gc[i], (float2(t[i]) + 0.5) / RC_SIZE);
        best = min(best, rk[i]);
    }
    int pick = 0;
    if (level >= 2 || rk[0] > best)
    {
        // Lower median depth of the candidates of the best rank (ties broken by index, so exactly one candidate qualifies).
        int cnt = 0;
        [unroll]
        for (int i2 = 0; i2 < 5; i2++)
            cnt += (rk[i2] == best) ? 1 : 0;
        int target = (cnt - 1) / 2;
        [unroll]
        for (int i3 = 0; i3 < 5; i3++)
        {
            int below = 0;
            [unroll]
            for (int j3 = 0; j3 < 5; j3++)
                below += (rk[j3] == best && (gc[j3].z < gc[i3].z || (gc[j3].z == gc[i3].z && j3 < i3))) ? 1 : 0;
            if (rk[i3] == best && below == target)
                pick = i3;
        }
    }
    g = gc[0];
    uvp = (float2(t[0]) + 0.5) / RC_SIZE;
    [unroll]
    for (int i4 = 1; i4 < 5; i4++)
    {
        if (pick == i4)
        {
            g = gc[i4];
            uvp = (float2(t[i4]) + 0.5) / RC_SIZE;
        }
    }
}

// How much a direction counts as "sky-facing" (screen-up = -y). Sideways rays that merely leave the
// screen edge get ~0, so frame borders don't glow.
float SkyDirWeight(float3 d)
{
    return smoothstep(SkyDirLow, max(SkyDirHigh, SkyDirLow + 0.01), -d.y);
}

// Weight of a neighbouring probe Q for a receiver R (normal nR, depth dR at uvR).
// Relative depth: exp(-relative depth gap x K) x dot(normals)^power.
// Surface plane: distance of Q from R's tangent plane, in units of 'foot' (the probe spacing).
float ProbeWeight(float3 nR, float dR, float2 uvR, float4 gQ, float2 uvQ, float K, float foot, float2 th)   // th = TanHalf()
{
    if (gQ.z >= SkyDepthThreshold)
        return 0.0;
    float3 nQ = OctDecode(gQ.xy);
    if (ProbeWeightMode == 0)
        return exp(-RelDepth(gQ.z, dR) * K) * PowN(saturate(dot(nR, nQ)), ProbeNormalPower);
    float d = dot(ViewPosT(uvQ, gQ.z, th) - ViewPosT(uvR, dR, th), nR) / max(foot, 1e-6);
    return exp(-d * d * K * 0.25) * saturate(dot(nR, nQ) * 0.75 + 0.25);
}

// ----------------------------------------------------------------------------
// Nearest / farthest surface depth in the footprint of pyramid level 'lodp' (1..3 = 2, 4, 8 cascade texels) at uv.
float2 PyrMinMax(int lodp, float2 uv)
{
    if (lodp <= 1) return tex2Dlod(sPyr1, float4(uv, 0, 0)).rg;
    if (lodp == 2) return tex2Dlod(sPyr2, float4(uv, 0, 0)).rg;
    return tex2Dlod(sPyr3, float4(uv, 0, 0)).rg;
}

// Ray march through one cascade interval. Returns 0 = escaped, 1 = hit (hitRad valid), 2 = blocked,
// 3 = left the screen onto the continued border pixel (hitRad valid, already scaled by the extension).
// ----------------------------------------------------------------------------

// Expected depth change of a ray after 'travelPx' full-res pixels on screen (x), and whether the ray gets that far on screen at all
// (y). A straight 3D ray projects to z = zO / (1 - d k): its depth changes in proportion to the depth it started at and bends towards
// its vanishing point, at every distance from the camera.
// Perspective: the exact curve, k = pixel angle x D.z / |projected direction| (a = zO x |projected direction|, from the Field of View).
// Slope heuristic: the same curve for a ray at the screen centre, with Ray Depth Slope (the view-plane height of the screen) in place
// of the Field of View: k = Ray Depth Slope / screen height x D.z / |D.xy|. No Field of View is read, so a game whose field of view
// changes keeps the right shape. The drift must stay relative to the starting depth: a fixed absolute drift per texel takes a ray near
// the camera out of the depth of everything around it within a few texels, and it then hits nothing at all (a hard edge on near
// geometry where the GI and its shadows stop).
float SoftDepthCap(float value, float limit)
{
    float width = max(limit * 0.15, 1e-8);
    float overlap = max(width - abs(value - limit), 0.0);
    return max(min(value, limit) - overlap * overlap / (4.0 * width), 0.0);
}

// lim = RayDepthDriftLimit * DepthTolScale(zO): fixed for the whole ray, so the caller works it out once.
float2 RayDrift(float travelPx, float3 D, float zO, float a, float pixA, float lim)
{
    float den = 1.0 - travelPx * pixA * zO * D.z / max(a, 1.0e-6 * zO);
    if (den <= 1e-6)
        return float2(0.0, 0.0);   // the ray reaches its vanishing point before this
    float delta = zO / den - zO;
    return float2(sign(delta) * SoftDepthCap(abs(delta), lim), 1.0);
}

// Where cascade 'level' sits along the ray, in internal travel units (screen pixels / RES_SCALE; never shown in the UI).
// The penumbra criterion wants (angular spacing x end distance) = probe spacing in every cascade. Cascade c has
//           probe spacing tile_c x RC_DIV px and sqrt(2 pi)/tile_c rad between its directions (tile_c^2 directions over the
//           hemisphere), so it may reach tile_c^2 x RC_DIV / sqrt(2 pi) px: 6.4 px for cascade 1 (level 0) at the defaults
//           (base tile 2, divisor 4), x4 per cascade. The cascades before 'Reach Applies From Cascade' keep that layout; from
//           that one on (cascade 2 at the default) they are spread geometrically from the end of the last natural one to the
//           Cascade Reach (the logarithmic split of cascaded shadow maps), so the Reach sets where they sit and how long they
//           are, and nothing else.
float PenumbraEnd0()
{
    return float(CRCGI_BASE_TILE * CRCGI_BASE_TILE) * RC_DIV / (2.5066283 * RES_SCALE);
}

// End distance of a cascade (0 for level -1).
float CascadeEnd(int level)
{
    float e0 = PenumbraEnd0();
    if (level < 0)
        return 0.0;
    int sL = clamp(ReachStartCascade - 1, 1, CRCGI_CASCADES - 1);   // first level stretched to the reach
    if (level < sL)
        return e0 * pow(4.0, float(level));

    float eb = e0 * pow(4.0, float(sL - 1));               // end of the last penumbra-layout cascade
    float diag = sqrt(float(BUFFER_WIDTH * BUFFER_WIDTH + BUFFER_HEIGHT * BUFFER_HEIGHT)) / RES_SCALE;
    float reach = max(CascadeReach * diag, eb * 2.0);
    float growth = pow(reach / eb, 1.0 / float(max(CRCGI_CASCADES - sL, 1)));
    return eb * pow(growth, float(level - sL + 1));
}

void CascadeInterval(int level, out float rStart, out float rLen, out float gEff)
{
    float e = CascadeEnd(level);
    rStart = CascadeEnd(level - 1);
    rLen = e - rStart;
    gEff = e / max(rStart, 1.0e-3);
}

// Reflectance chroma of a surface (luminance 1, no channel above 1) from the colour it is seen with. What is seen is reflectance x the
// light that reached the surface, so the colour of that light has to be divided out, or a red-lit white wall would hand on red x red
// light and the bounce would grow more saturated with every frame (the colour runaway of single-coloured rooms). The light is the
// GI there (E, known) plus direct light (unknown, taken as white); E's share is what E x the reflectance explains of the seen
// brightness. Von Kries adaptation to that mixed light: chroma(seen) / chroma(light). A bounce is then never more saturated than the
// surface is, and the loop between frames converges for any colour.
float3 SurfaceChroma(float3 seen, float seenLum, float3 E, float rho)
{
    float ls = dot(seen, LUMA);
    float3 cs = (ls > 1.0e-5) ? seen / ls : float3(1, 1, 1);
    float le = dot(E, LUMA);
    float3 ce = (le > 1.0e-5) ? E / le : float3(1, 1, 1);
    float share = saturate(rho * le / max(seenLum, 1.0e-4));
    float3 c = cs / max(lerp(float3(1, 1, 1), ce, share), 0.05);
    c /= max(dot(c, LUMA), 1.0e-5);
    return c / max(1.0, max(c.r, max(c.g, c.b)));
}

// Reflectance of a hit surface for the multibounce: the surface's adapted colour (SurfaceChroma) at Bounce Reflectance. Never the image brightness: a dark room has dark pixels, not dark
// surfaces. E = the GI arriving at the surface.
float3 BounceAlbedo(float4 radS, float2 uvS, float3 E)
{
    return SurfaceChroma(radS.rgb, radS.a, E, MultibounceAlbedo) * MultibounceAlbedo;
}

// Strength of the bounce: Multibounce Strength x GI Intensity (the GI as it is shown), without the share the relit pickup already
// passes on. Energy conservation of the loop between frames: the returned light is held below 0.9 x the GI it came from IN EVERY
// CHANNEL (one common scale, so the hue is kept). Reflectance x gain must stay below 1 for the series of bounces to converge; with
// GI Intensity and Multibounce Strength above 1 it would not, so this is the one clamp the physics needs.
float3 BounceGain(float3 reflected, float3 g)
{
    float3 c = reflected * (MultibounceAmount * Intensity * (1.0 - RelitBias));
    float3 lim = 0.9 * max(g, 0.0);
    float3 r = (c > 1.0e-6) ? lim / max(c, 1.0e-6) : float3(1.0e6, 1.0e6, 1.0e6);
    return c * saturate(min(r.r, min(r.g, r.b)));
}

// One tap of the multibounce patch (written out five times instead of a loop, so no loop has to be unrolled inside the ray march).
void MultibounceTap(float2 dir, float2 r, float2 uvH, float2 uvS, float zS, float3 nS, float lodT, inout float3 sum, inout float ws)
{
    float2 o = dir * r;
    float2 uvT = uvH + o;
    if (all(uvT > 0.0) && all(uvT < 1.0))
    {
        float zH = tex2Dlod(sTA, float4(uvT, 0, 0)).a;
        float wD = saturate(1.0 - RelDepth(zH, zS) / 0.1);
        float3 nT = OctDecode(tex2Dlod(sGeoN, float4(uvS + o, 0, 0)).xy);
        float wN = PowN(saturate(dot(nT, nS)), ProbeNormalPower);
        float w = wD * lerp(1.0, wN, MultibounceSurfaceMatch);
        if (w > 1.0e-4)
        {
            sum += Clean(tex2Dlod(sTALin, float4(uvT, 0, lodT)).rgb) * w;
            ws += w;
        }
    }
}

// Multibounce, read where a ray lands. The surface hands on the GI that last frame's accumulation put on it (reprojected with
// the motion flow) as light of its own color. The patch it is read from is the PENUMBRA of the ray that found it: ray
// spacing is sqrt(2 pi) / tile_c radians in cascade c, so at travel r two neighbouring rays are r sqrt(2 pi) / tile_c
// apart, which equals one probe spacing exactly at the cascade's end distance. A hit is therefore resolved no finer and no
// coarser than the ray can resolve it: near hits tightly, far hits over a wider patch, so the bounce spreads in proportion
// to the distance it travels. The patch is five taps, each weighted by depth and normal agreement with the hit surface,
// so light stays on its plane (a lit floor reaches the wall of a corner by bouncing, not through the blur).
float3 MultibounceLight(float4 radS, float2 uvS, float zS, float3 nS, float travelRef, int level)
{
    float4 fl = tex2Dlod(sFlow0, float4(uvS, 0, 0));
    float2 uvH = uvS - fl.xy * ReShade::PixelSize;
    if (any(uvH <= 0.0) || any(uvH >= 1.0))
        return float3(0, 0, 0);
    float conf = exp(-max(fl.z - 0.01, 0.0) * MotionRejection);

    float wTex = max(travelRef * RES_SCALE * 2.5066283 / (float(CascadeTile(level)) * RC_DIV) * MultibounceSpread, 1.0);
    float lodT = max(clamp(log2(wTex), 0.0, 4.0) - 1.0, 0.0);   // each of the five taps covers about half the patch
    float2 r = 0.5 * wTex / RC_SIZE;

    float3 sum = float3(0, 0, 0);
    float ws = 0.0;
    MultibounceTap(float2(0, 0),   r, uvH, uvS, zS, nS, lodT, sum, ws);
    MultibounceTap(float2(1, 0),   r, uvH, uvS, zS, nS, lodT, sum, ws);
    MultibounceTap(float2(-1, 0),  r, uvH, uvS, zS, nS, lodT, sum, ws);
    MultibounceTap(float2(0, 1),   r, uvH, uvS, zS, nS, lodT, sum, ws);
    MultibounceTap(float2(0, -1),  r, uvH, uvS, zS, nS, lodT, sum, ws);
    if (ws < 1.0e-3)
        return float3(0, 0, 0);
    float3 g = sum / ws;
    return BounceGain(BounceAlbedo(radS, uvS, g) * g, g) * conf * saturate(ws * 0.5);
}

#if CRCGI_SECONDARY_DIVISOR > 0
// The same bounce read from the multibounce map: one fetch, at the mip that matches the penumbra of the ray that found the hit.
float3 MultibounceLightMap(float4 radS, float2 uvS, float travelRef, int level)
{
    float wTex = max(travelRef * RES_SCALE * 2.5066283 / (float(CascadeTile(level)) * RC_DIV) * MultibounceSpread, 1.0);
    float lod = clamp(log2(wTex / float(CRCGI_SECONDARY_DIVISOR)), 0.0, 4.0);
    float4 m = tex2Dlod(sMB, float4(uvS, 0, lod));
    if (m.a < 1.0e-3)
        return float3(0, 0, 0);
    float3 g = m.rgb / m.a;
    return BounceGain(BounceAlbedo(radS, uvS, g) * g, g) * saturate(m.a);
}
#endif

// hitW: the share of this ray that the result accounts for (1 = all of it). The rest counts as escaped and
// is answered by the parent cascade: below 1 inside the Cascade Cross-Fade zone, and for canvas / border pick-ups.
// What every sub-ray of one probe shares in cascade 'level': the cascade's interval (CascadeEnd's pow and sqrt, three times), the
// field of view's tangent, and the settings that depend on the level or the probe only. TraceCell works it out once per probe instead
// of once per sub-ray (RaySharedOf, after ProbeInfo); every value is the same expression as before, in the same order.
struct RayShared
{
    float2 th;                  // TanHalf()
    float  pixA;                // PixelAngle()
    float  rStart, rLen, g;     // CascadeInterval(level)
    int    steps;
    float  stepLen;
    float  coneScale;
    float  reachInv;
    float  softness;
    float  sepFar;
    int    lodp;
    float  jitAmt;              // TraceSub's jitter amount for this probe
    float2 r2T;                 // TraceSub's whole-pattern shift (1 to 3 rays), when the jitter is on
};

int MarchRay(float2 uvP, float dP, float3 nP, float3 D, int level, float jit, RayShared L, out float3 hitRad, out float hitW)
{
    hitRad = float3(0, 0, 0);
    hitW = 1.0;
    float pixA = L.pixA;
    float2 th = L.th;
    float darkC = 0.0;                      // the remembered shadow this ray passed at or behind off screen (Canvas Shadow Memory)

    // Ray origin and screen direction.
    float2 uvO = uvP;
    float zO = dP;
    float a = 1.0;
    float2 dirS;
    if (RayDepthModel == 1)
    {
        float3 O = ViewPosT(uvP, dP, th) + nP * (PerspectiveLift * TexelSizeT(dP, th));
        uvO = ViewToUVT(O, th);
        zO = O.z;
        float2 v = O.z * D.xy - D.z * O.xy;   // projected direction of the 3D ray on the view plane
        a = length(v);
        if (zO <= 0.0 || a < 1e-6 * zO)
            return 0;                         // along the line of sight: never moves on screen
        dirS = v / a;
    }
    else
    {
        float halfHeight = max(0.5 * RayDepthSlope, 1e-4);
        float3 O = float3((uvP * 2.0 - 1.0) * float2(halfHeight * BUFFER_ASPECT_RATIO, halfHeight), 1.0) * dP;
        float2 v = O.z * D.xy - D.z * O.xy;
        a = length(v);
        if (a < 1e-6 * dP)
            return 0;
        dirS = v / a;
        pixA = 2.0 * halfHeight / float(BUFFER_HEIGHT);
    }

    // Interval of this cascade: manual (R0, growth) or the physical penumbra-uniform layout.
    float rStart = L.rStart, rLen = L.rLen, g = L.g;
    if (rLen < 0.5)
        return 0;                           // beyond the reach: nothing left to trace here
    int steps = L.steps;
    float stepLen = L.stepLen;

    // Cascade Cross-Fade: keep marching into the parent's interval with the same step, fading this cascade out there.
    int ovSteps = 0;
    if (CascadeOverlap > 0.0 && level < CRCGI_CASCADES - 1 && CascadeDebugLevel == 0)
        ovSteps = int(ceil(float(steps) * CascadeOverlap));
    float ovLen = max(float(ovSteps) * stepLen, 1.0e-3);
    float stepView = stepLen * RES_SCALE * pixA;    // view-plane size of one step, for the footprint thickness

    // Width of this cascade's cone per unit of travel (2 / directions-per-axis).
    float coneScale = L.coneScale;
    // Falloff relative to the cascade: with the physical layout the divisor follows the cascade's own end distance, so a
    // hit at the same relative position counts the same in every cascade; manual: scale-invariant with the scale slider.
    float reachInv = L.reachInv;            // travel -> fraction of the full reach
    float softness = L.softness;
    float sepFar = L.sepFar;                // far hits come from other depths: relax the separation limit

    // Coarse cascades (3 and up) test against the depth range of the step's whole footprint, from the min/max pyramid.
    int lodp = L.lodp;

    float driftLim = RayDepthDriftLimit * DepthTolScale(zO);   // the drift limit of this ray (RayDrift)
    float2 dr0 = RayDrift(rStart * RES_SCALE, D, zO, a, pixA, driftLim);
    if (dr0.y <= 0.0)
        return 0;
    float prevDrift = dr0.x;

    [loop]
    for (int s = 0; s < 18; s++)
    {
        if (s >= steps + ovSteps)
            break;

        float travelRef = rStart + (float(s) + jit) * stepLen;   // internal travel units
        float travelPx = travelRef * RES_SCALE;
        float2 uvS = uvO + dirS * travelPx * ReShade::PixelSize;
        // 1 inside this cascade's own interval, fading to 0 across the cross-fade zone.
        float ovW = (s < steps) ? 1.0 : saturate(1.0 - (float(s - steps) + jit) * stepLen / ovLen);
        if (any(uvS < 0.0) || any(uvS >= 1.0))
        {
#if CRCGI_CANVAS_MARGIN > 0
            // Off-Screen Canvas: march on through the remembered border as through the screen (no normals there, so no
            // facing check; thickness from the object thickness and the ray's own depth change only).
            float2 uvC = ScreenToCanvas(uvS);
            if (OffscreenCanvas != 0 && all(uvC >= 0.0) && all(uvC < 1.0))
            {
                float2 drC = RayDrift(travelPx, D, zO, a, pixA, driftLim);
                if (drC.y <= 0.0)
                    break;
                float stepDzC = abs(drC.x - prevDrift);
                prevDrift = drC.x;
                float2 cz = tex2Dlod(sCanvasZ, float4(uvC, 0, 0)).rg;   // remembered distance, darkness x trust
                if (cz.x <= 0.0)
                    continue;                       // nothing known there: the ray passes
                float2 vC = (uvS * 2.0 - 1.0) * th;
                float dC = cz.x * rsqrt(1.0 + dot(vC, vC));   // the remembered point's depth where it sits on the canvas now
                if (dC >= SkyDepthThreshold)
                    continue;                       // sky: the ray passes
                float zRayC = zO + drC.x;
                // The canvas is coarse and remembered, so its hit band is generous (half the maximum hit thickness at least).
                float thickC = min(max(ObjectThickness, 0.5 * HitThicknessCap) * dC + stepDzC, HitThicknessCap * dC);
                // Remembered shadow: full behind the surface, fading out over four hit bands in front of it.
                darkC = max(darkC, cz.y * ovW * saturate(1.0 - (dC - zRayC) / (4.0 * thickC)));
                if (zRayC > dC - HitFrontTolerance * thickC && zRayC < dC + thickC)
                {
                    float relSepC = (dC - dP) / (dP + DepthEps(dP));
                    float sepLimitC = DepthSeparationLimit * sepFar * ((relSepC < 0.0) ? lerp(1.0, 0.4, ForegroundBleedBlock) : 1.0);
                    float sepWC = 1.0 - smoothstep(sepLimitC * (1.0 - softness), sepLimitC, abs(relSepC));
                    float4 cv = tex2Dlod(sCanvas, float4(uvC, 0, 0));   // light, trust
                    if (sepWC > 0.01 && dot(cv.rgb, float3(1, 1, 1)) > 1e-5)
                    {
                        float falloffC = HitFalloff(travelRef * reachInv, dP);
                        hitW = CanvasTrustCurve(CanvasStrength * cv.a) * ovW;
                        hitRad = cv.rgb * falloffC * sepWC * hitW;
                        return 3;
                    }
                }
                continue;
            }
#endif
            // The ray left the screen. It picks up the light from just outside the screen where it left: the remembered canvas texel
            // next to the border (with the bounce it was stored with), or, where nothing is remembered, the border pixel with its
            // bounce. Either counts as a hit under the same depth-separation, facing and falloff rules as an ordinary hit.
            if (ScreenEdgeExtend > 0.0 && level <= 2)   // only the short cascades: the border is a poor stand-in for a far wall
            {
                float2 hp = 0.5 / RC_SIZE;
                float2 uvB = clamp(uvS, hp, 1.0 - hp);
                float4 gB = tex2Dlod(sGeoN, float4(uvB, 0, 0));
                float dB = gB.z;
                float trustB = 1.0;
                bool outside = false;
                float3 c = float3(0, 0, 0);
#if CRCGI_CANVAS_MARGIN > 0
                if (OffscreenCanvas != 0)
                {
                    float2 uvR = clamp(uvS, -hp, 1.0 + hp);                 // the first canvas texel outside the screen
                    float4 uR = float4(ScreenToCanvas(uvR), 0, 0);
                    float2 zR = tex2Dlod(sCanvasZ, uR).rg;
                    if (zR.x > 0.0)
                    {
                        float4 cR = tex2Dlod(sCanvas, uR);
                        float2 vR = (uvR * 2.0 - 1.0) * th;
                        dB = zR.x * rsqrt(1.0 + dot(vR, vR));
                        trustB = CanvasTrustCurve(cR.a);
                        c = cR.rgb;
                        outside = trustB > 0.0;
                    }
                }
#endif
                if (!outside)
                {
                    float lod = clamp(log2(max(travelPx * coneScale / RC_DIV, 1.0)), 0.0, MaxConeMip);
                    float4 radB = tex2Dlod(sRad, float4(uvB, 0, lod));
                    c = radB.rgb;
                    if (Multibounce && MultibounceAmount > 0.0)
                    {
#if CRCGI_SECONDARY_DIVISOR > 0
                        c += MultibounceLightMap(radB, uvB, travelRef, level);   // the border's second bounce, as for an on-screen hit
#else
                        c += MultibounceLight(radB, uvB, gB.z, OctDecode(gB.xy), travelRef, level);
#endif
                    }
                }
                if (dB < SkyDepthThreshold)
                {
                    float relSep = (dB - dP) / (dP + DepthEps(dP));
                    float sepLimit = DepthSeparationLimit * sepFar * ((relSep < 0.0) ? lerp(1.0, 0.4, ForegroundBleedBlock) : 1.0);
                    float sepW = 1.0 - smoothstep(sepLimit * (1.0 - softness), sepLimit, abs(relSep));
                    float facingDot = dot(OctDecode(gB.xy), -D);              // the border's normal stands in for the texel next to it
                    float facingWeight = lerp(1.0, saturate(facingDot * FacingCheckSlope + FacingCheckBias), FacingCheckIntensity);
                    float falloff = HitFalloff(travelRef * reachInv, dP);
                    hitW = ScreenEdgeExtend * trustB * ovW;
                    hitRad = c * facingWeight * falloff * sepW * hitW;
                    if (sepW > 0.01 && facingWeight > 0.01 && dot(hitRad, float3(1, 1, 1)) > 1e-5)
                    {
                        if (GBView() == 8 && !outside)
                        {
                            hitRad = float3(0, 0, 0);   // Off-Screen Light Only: the border pixel is on-screen light
                            return 2;
                        }
                        return 3;
                    }
                    hitW = 1.0;
                    hitRad = float3(0, 0, 0);
                }
            }
            break;
        }

        float2 dr = RayDrift(travelPx, D, zO, a, pixA, driftLim);
        if (dr.y <= 0.0)
            break;
        float drift = dr.x;
        float stepDz = abs(drift - prevDrift);   // how far the ray moved in depth during this step
        prevDrift = drift;

        float dS = GeoDepth(uvS);                // depth only (4 bytes) until the step can matter
        if (dS >= SkyDepthThreshold)
            continue;

        float lod = clamp(log2(max(travelPx * coneScale / RC_DIV, 1.0)), 0.0, MaxConeMip);
        float zRay = zO + drift;
        float delta = zRay - dS;   // > 0: ray is behind the surface

        // Exact early-out: a ray in front of the surface by more than the widest band that surface could ever have can
        // neither hit it (hit band starts at dS - front tolerance x thickness) nor be blocked by it (needs delta > 0).
        // Skips the normal decode, the thickness maths and the radiance fetch for every step of a ray that is still in open space.
        if (level < 3 && zRay < dS - HitFrontTolerance * HitThicknessCap * dS * (1.0 + 2.0 * DarkSurfacesBlock))
            continue;

        // Thickness, scaled once: the object's own thickness plus what one step can hide, which is the ray's own depth change
        // and the surface's depth change across one stride (dz/du = z (n.xy . s) / |n . (u,1)| for a plane, u = view-plane
        // position). A longer step gets a thicker band in proportion, as a shadow-map bias grows with the cascade's texel
        // size, so no per-cascade multiplier is needed; thickness is in camera space as in McGuire & Mara 2014.
        float4 gS = tex2Dlod(sGeoN, float4(uvS, 0, 0));
        float3 nS = OctDecode(gS.xy);
        float2 uPlane = (uvS * 2.0 - 1.0) * th;
        float cosV = max(abs(dot(nS.xy, uPlane) + nS.z), 0.1);
        float slopeStep = dS * abs(dot(nS.xy, dirS)) / cosV * stepView;
        float objThick = min(gS.w * ThinObjectScale, ObjectThickness * dS);   // the measured thickness, capped
        float thick = objThick + stepDz + min(slopeStep, 0.25 * dS);
        thick = min(thick, HitThicknessCap * dS);   // never thicker than a fraction of the surface's own distance

        // A dark surface is a shadow caster: the darker, the thicker its band (Dark Surfaces Block Rays).
        float darkMul = 1.0;
        float4 radS = float4(0, 0, 0, 0);   // this step's hit radiance (rgb) and luminance (a): fetched once, used by both checks
        bool haveRad = false;
        if (DarkSurfacesBlock > 0.0)
        {
            radS = tex2Dlod(sRad, float4(uvS, 0, lod));
            haveRad = true;
            darkMul += 2.0 * DarkSurfacesBlock * (1.0 - smoothstep(0.0, 3.0 * SurfaceBounceThreshold + 0.02, radS.a));
        }
        thick *= darkMul;

        // The band of ray depths that counts as a hit. One texel: the surface +- its thickness. Coarse cascades: the nearest
        // to the farthest surface in the footprint (so the footprint's own slope and relief need no guessed thickness) plus
        // what one step and the object's thickness can hide behind it.
        float hitLo = dS - HitFrontTolerance * thick;
        float hitHi = dS + thick;
        if (level >= 3)
        {
            float2 mm = PyrMinMax(lodp, uvS);
            if (mm.y > 0.0)
            {
                float tb = min(objThick + stepDz, HitThicknessCap * dS) * darkMul;
                hitLo = mm.x - HitFrontTolerance * (tb + (mm.y - mm.x));
                hitHi = mm.y + tb;
            }
        }

        if (zRay > hitLo && zRay < hitHi)
        {
            // Depth separation between emitter and receiver (relative, signed: < 0 = emitter in front).
            float relSep = (dS - dP) / (dP + DepthEps(dP));
            float sepLimit = DepthSeparationLimit * sepFar * ((relSep < 0.0) ? lerp(1.0, 0.4, ForegroundBleedBlock) : 1.0);
            float sepW = 1.0 - smoothstep(sepLimit * (1.0 - softness), sepLimit, abs(relSep));

            if (sepW > 0.01)
            {
                // A thin object (a grass blade, a strand of hair) has no reliable normal: it is rebuilt from a depth that
                // changes within the object itself, so it flips with the camera. Its facing check fades out with its thickness.
                float reliab = saturate(gS.w / max(ObjectThickness * dS, 1.0e-4));
                float facingWeight = lerp(1.0, saturate(dot(nS, -D) * FacingCheckSlope + FacingCheckBias), FacingCheckIntensity * reliab);

                if (!haveRad)
                    radS = tex2Dlod(sRad, float4(uvS, 0, lod));
                float3 c = radS.rgb;
                if (Multibounce && MultibounceAmount > 0.0 && level >= MultibounceFromCascade - 1)
                {
#if CRCGI_SECONDARY_DIVISOR > 0
                    c += MultibounceLightMap(radS, uvS, travelRef, level);   // second cascade and up: the long-range bounce, from the map
#else
                    c += MultibounceLight(radS, uvS, dS, nS, travelRef, level);   // ... or read exactly, surface by surface
#endif
                }
                c *= facingWeight;

                if (GBView() == 8 && facingWeight > 0.01)
                {
                    hitW = ovW;                         // Off-Screen Light Only: on-screen surfaces block but give no light
                    return 2;
                }
                if (facingWeight > 0.01 && dot(c, float3(1, 1, 1)) > 1e-5)
                {
                    float falloff = HitFalloff(travelRef * reachInv, dP);
                    hitRad = c * falloff * sepW * ovW;
                    hitW = ovW;
                    return 1;
                }
                if (DarkSurfacesBlock > 0.0 && facingWeight > 0.01)
                {
                    hitW = ovW;
                    return 2;
                }
            }
        }
    }
    if (darkC > 0.0)
    {
        hitW = darkC;                       // remembered shadow off screen: that share of the ray counts as blocked
        return 2;
    }
    return 0;
}

// ----------------------------------------------------------------------------
// One cascade texel = one (probe, direction) pair. Everything that depends only on the probe (where it sits, its normal, how far
// its history can be trusted, the weights of its parents and of its history) is read from the probe tables (see PS_ProbeTable).
// ----------------------------------------------------------------------------

// How far last frame's history at a probe's position can be trusted: 0 = a new area, 1 = settled. The probe's depth and normal must
// match last frame's geometry where the picture moved from, and the history must be at least 4 frames old. The weakest of the three
// decides. The motion match is deliberately left out: its error measure follows the image noise, and a decision that flips with the
// noise switches probes between ray counts and jitter amounts from frame to frame, which is noise of its own.
float ProbeHistoryValidAt(float2 uv, float3 n, float d)
{
    float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 uvPrev = uv - fl.xy * ReShade::PixelSize;
    if (any(uvPrev < 0.0) || any(uvPrev >= 1.0))
        return 0.0;
    float4 gPrev = tex2Dlod(sGeoPrev, float4(uvPrev, 0, 0));
    float depthOk = saturate(1.0 - RelDepth(gPrev.z, d) / max(TemporalDepthGuard, 1.0e-3));
    float normOk = saturate((dot(OctDecode(gPrev.xy), n) - 0.5) / 0.3);
    float ageOk = saturate(tex2Dlod(sAgePrev, float4(uvPrev, 0, 0)).r / 4.0);
    return min(min(depthOk, normOk), ageOk);
}

// Probe tables of a cascade level: size, and one entry per probe.
float2 ProbeTableSize(int level) { return float2(RC_TEX_W / CascadeTile(level), RC_TEX_H / CascadeTile(level)); }

#define CRCGI_PT_FETCH(NAME, KIND) \
float4 NAME(int level, int2 idx) \
{ \
    float4 u = float4((float2(idx) + 0.5) / ProbeTableSize(level), 0, 0); \
    if (level <= 0) return tex2Dlod(sPT0##KIND, u); \
    if (level == 1) return tex2Dlod(sPT1##KIND, u); \
    if (level == 2) return tex2Dlod(sPT2##KIND, u); \
    if (level == 3) return tex2Dlod(sPT3##KIND, u); \
    if (level == 4) return tex2Dlod(sPT4##KIND, u); \
    return tex2Dlod(sPT5##KIND, u); \
}
CRCGI_PT_FETCH(FetchPTG, G)
CRCGI_PT_FETCH(FetchPTW, W)
CRCGI_PT_FETCH(FetchPTH, H)
CRCGI_PT_FETCH(FetchPTR, R)

struct ProbeInfo
{
    bool ok;
    int2 texel;
    int2 probe;
    int2 cell;
    float3 n;
    float d;
    float3 T;
    float3 B;
    float2 uv;
    float hv;         // history validity of the probe (1 when nothing reads it)
};

// Finds this texel's probe. ok = false if there is nothing to trace (sky / faded out).
ProbeInfo SetupProbe(int level, float2 uv)
{
    ProbeInfo p;
    int N = CascadeTile(level);
    p.texel = int2(floor(uv * CASC_SIZE));
    p.probe = p.texel / N;
    p.cell = p.texel - p.probe * N;

    float4 t = FetchPTG(level, p.probe);
    p.uv = t.xy;
    p.d = t.z;
    p.hv = t.w;
    p.n = OctDecode(tex2Dlod(sGeoN, float4(p.uv, 0, 0)).xy);
    BuildFrame(p.n, p.T, p.B);
    p.ok = (p.d < SkyDepthThreshold) && (GetDistanceFade(p.d) > 0.001);
    return p;
}

// Adaptive Ray Count: rays per cell for this probe. A new area (history validity below one half) traces 4 rays; 'Save' traces one
// fewer once the history is settled.
int ProbeRayCount(ProbeInfo p)
{
    int n = clamp(RaysPerCell, 1, 4);
    if (AdaptiveRays == 0 || !TemporalOn)
        return n;
    if (p.hv < 0.5)
        return 4;
    if (AdaptiveRays == 2 && p.hv >= 0.95)
        return max(n - 1, 1);
    return n;
}

// The shared part of every sub-ray of probe p in cascade 'level' (RayShared).
RayShared RaySharedOf(int level, ProbeInfo p, int count)
{
    RayShared L;
    L.th = TanHalf();
    L.pixA = PixelAngleT(L.th);
    CascadeInterval(level, L.rStart, L.rLen, L.g);
    L.steps = (level < 2) ? StepsNear : StepsFar;
    L.stepLen = L.rLen / float(L.steps);
    L.coneScale = ConeFootprint * 2.0 / float(CascadeTile(level));
    L.reachInv = 1.0 / max(CascadeEnd(CRCGI_CASCADES - 1), 1.0e-3);
    L.softness = max(DepthSeparationSoftness, 0.02);
    L.sepFar = 1.0 + DepthSeparationFarRelax * float(level);
    L.lodp = int(clamp(floor(log2(max(L.stepLen * RES_SCALE / RC_DIV, 1.0))), 1.0, 3.0));
    L.jitAmt = (CascadeAccumulates(level) && level >= 2) ? max(TemporalJitter, FarJitter) : TemporalJitter;
    if (TemporalOn && L.jitAmt > 0.0)
        L.jitAmt *= lerp(0.15, 1.0, p.hv);   // young / rejected history -> near-deterministic rays, no grain
    L.r2T = float2(0.0, 0.0);
    if (TemporalOn && L.jitAmt > 0.0 && count < 4)
    {
        float ignT = frac(52.9829189 * frac(dot(float2(p.texel) + float2(11.0, 29.0) * float(level), float2(0.06711056, 0.00583715))));
        L.r2T = frac(float2(ignT, frac(ignT * 7.31 + 0.37)) + float(framecount % 16) * float2(0.7548776662, 0.5698402910));
    }
    return L;
}

// One stratified sub-ray of this texel's cell. 0 = escaped, 1 = hit, 2 = blocked, 3 = border / canvas pick-up.
int TraceSub(int level, int sub, int count, ProbeInfo p, RayShared L, out float3 hitRad, out float hitW)
{
    int N = CascadeTile(level);

    // Where the sub-rays sit in the cell: one ray in the middle, 2 and 4 rays on the 2 x 2 quadrant centres, 3 rays on the rank-1
    // lattice (1/6, 1/6), (1/2, 5/6), (5/6, 1/2). That lattice covers the cell evenly and is centred on it; three of the four quadrant
    // centres would leave one quadrant out and pull every cell's mean direction towards the opposite corner.
    float2 subOff = float2(0.5, 0.5);
    if (count == 3)
        subOff = (sub == 0) ? float2(1.0 / 6.0, 1.0 / 6.0) : ((sub == 1) ? float2(0.5, 5.0 / 6.0) : float2(5.0 / 6.0, 0.5));
    else if (count > 1)
        subOff = (sub == 0) ? float2(0.25, 0.25) : ((sub == 1) ? float2(0.75, 0.75)
               : ((sub == 2) ? float2(0.75, 0.25) : float2(0.25, 0.75)));

    // Ray start offset: interleaved gradient noise of the texel, static unless Ray Jitter Accumulation moves it each frame.
    float ign = frac(52.9829189 * frac(dot(float2(p.texel) + float2(11.0, 29.0) * float(level)
                                              + float2(37.0, 17.0) * float(sub), float2(0.06711056, 0.00583715))));
    float jitSel = 0.1 + 0.8 * ign;
    float2 dOff = float2(0.0, 0.0);
    float jitAmt = L.jitAmt;            // (young / rejected history: near-deterministic rays, no grain; see RaySharedOf)
    if (TemporalOn && jitAmt > 0.0)
    {
        // Low-discrepancy (R2) rotation per frame: the temporal history averages the samples. Directions move within their
        // own cell, so the merge between cascades still sees the same cells.
        float2 r2 = frac(float2(ign, frac(ign * 7.31 + 0.37)) + float(framecount % 16) * float2(0.7548776662, 0.5698402910));
        jitSel = lerp(jitSel, 0.1 + 0.8 * r2.x, jitAmt);
        if (count >= 4)
            dOff = (r2 - 0.5) * (0.5 / float(N)) * jitAmt;   // each of the four rays moves within its own quadrant
        else
        {
            // 1 to 3 rays: the whole pattern moves together (one shift per texel, so the rays keep their spacing) by up to a whole
            // cell, wrapping around the cell's edges. Over a few frames every part of the cell is sampled; a quarter-cell range never
            // reaches the corners of a one-ray cell or the empty quadrants of a two-ray cell.
            subOff = frac(subOff + (L.r2T - 0.5) * jitAmt);   // (L.r2T: the texel's shift this frame, see RaySharedOf)
        }
    }

    float jit = lerp(0.5, jitSel, StartJitterAmount);
    float2 xi = (float2(p.cell) + subOff) / float(N) + dOff;

    float3 D = DirFromXi(xi, p.n, p.T, p.B);
    return MarchRay(p.uv, p.d, p.n, D, level, jit, L, hitRad, hitW);
}

// All sub-rays of this texel's cell. rgb = mean hit radiance, a = fraction of rays that escaped.
float4 TraceCell(int level, ProbeInfo p)
{
    float3 hitSum = float3(0, 0, 0);
    float misses = 0.0;
    int count = ProbeRayCount(p);
    RayShared L = RaySharedOf(level, p, count);   // once per probe, not per sub-ray
    [loop]
    for (int sub = 0; sub < 4; sub++)
    {
        if (sub >= count)
            break;
        float3 hr;
        float hw;
        int r = TraceSub(level, sub, count, p, L, hr, hw);
        if (r == 0)
            misses += 1.0;
        else
        {
            // hit (1), blocked (2, hr = 0) or border / canvas pick-up (3): the part of the ray the result does not
            // account for (cross-fade zone, partial pick-up) still counts as escaped and goes to the parent cascade.
            hitSum += hr;
            misses += 1.0 - hw;
        }
    }
    float inv = 1.0 / float(max(count, 1));
    return float4(hitSum * inv, misses * inv);
}


// ----------------------------------------------------------------------------
// Merge: this ray's 4 child directions, looked up in the 4 bilinearly-weighted parent probes
// (re-expressed in each parent's own hemisphere frame). One copy per parent cascade, because a pass
// may not reference the texture it renders to.
// ----------------------------------------------------------------------------

// Merge Visibility: is the straight segment from the child probe (A) to a parent probe (B) clear? Three points
// along it (interpolated in view space, then projected) are compared with the depth buffer; a surface that sticks out in
// front of the segment by more than the tolerance blocks it. Returns 1 = clear, down to 1 - Merge Visibility = hidden.
float SegmentVisibility(float2 uvA, float zA, float2 uvB, float zB)
{
    if (MergeVisibility <= 0.0 || zB >= SkyDepthThreshold)
        return 1.0;
    float2 th = TanHalf();
    float3 A = ViewPosT(uvA, zA, th);
    float3 B = ViewPosT(uvB, zB, th);
    float tol = max(MergeVisibilityTolerance, 1.0e-3);
    float occ = 0.0;
    [unroll]
    for (int i = 1; i <= 3; i++)
    {
        float3 P = lerp(A, B, float(i) * 0.25);
        float2 u = P.xy / (P.z * th) * 0.5 + 0.5;
        float zs = GeoDepth(u);
        occ = max(occ, saturate((P.z - zs) / (tol * P.z) - 1.0));   // starts at 1x the tolerance, full at 2x
    }
    return 1.0 - MergeVisibility * occ;
}

// The 4 parent probes of a child probe: index of the first one and the bilinear position between them.
void ParentGrid(int level, int2 probe, out int2 i0, out float2 f, out int2 maxProbe)
{
    int Np = CascadeTile(level + 1);
    maxProbe = int2(RC_TEX_W / Np - 1, RC_TEX_H / Np - 1);
    float2 gp = (float2(probe) - 0.5) * 0.5;
    i0 = int2(floor(gp));
    f = gp - float2(i0);
}

// The merge of one texel. The parent weights (probe weight x segment visibility x bilinear weight) come from the probe table; the
// parents' frames are rebuilt from their normals.
#define CRCGI_DEFINE_MERGE(NAME, PARENT_SAMPLER) \
float4 NAME(int level, ProbeInfo p) \
{ \
    int N = CascadeTile(level); \
    int Np = CascadeTile(level + 1); \
    int2 i0, maxProbe; \
    float2 f; \
    ParentGrid(level, p.probe, i0, f, maxProbe); \
    float4 wv = FetchPTW(level, p.probe); \
    float pW[4] = { wv.x, wv.y, wv.z, wv.w }; \
    int2 pIdx[4]; \
    float3 pT[4]; \
    float3 pB[4]; \
    float3 pN[4]; \
    [unroll] \
    for (int j = 0; j < 4; j++) \
    { \
        int2 idx = clamp(i0 + int2(j % 2, j / 2), int2(0, 0), maxProbe); \
        float3 nQ = OctDecode(tex2Dlod(sGeoN, float4(FetchPTG(level + 1, idx).xy, 0, 0)).xy); \
        float3 tt, bt; \
        BuildFrame(nQ, tt, bt); \
        pIdx[j] = idx; \
        pN[j] = nQ; \
        pT[j] = tt; \
        pB[j] = bt; \
    } \
    float4 acc = float4(0, 0, 0, 0); \
    [unroll] \
    for (int k = 0; k < 4; k++) \
    { \
        float2 kk = float2(k % 2, k / 2); \
        float3 Dk = DirFromXi((float2(p.cell) + 0.25 + 0.5 * kk) / float(N), p.n, p.T, p.B); \
        float4 sumV = float4(0, 0, 0, 0); \
        float sumW = 0.0; \
        [unroll] \
        for (int j2 = 0; j2 < 4; j2++) \
        { \
            float3 lp = float3(dot(Dk, pT[j2]), dot(Dk, pB[j2]), dot(Dk, pN[j2])); \
            if (lp.z > MergeHorizon) \
            { \
                float2 fc = clamp(DiskToSquare(lp.xy) * float(Np), float2(0.5, 0.5), float2(float(Np) - 0.5, float(Np) - 0.5)); \
                float2 cc = BilinearDirectionMerge ? fc : (floor(fc) + 0.5); \
                float4 uvq = float4((float2(pIdx[j2] * Np) + cc) / CASC_SIZE, 0, 0); \
                sumV += tex2Dlod(PARENT_SAMPLER, uvq) * pW[j2]; \
                sumW += pW[j2]; \
            } \
        } \
        acc += (sumW > 1e-9) ? (sumV / sumW) : float4(0, 0, 0, 1); \
    } \
    return acc * 0.25; \
}

float4 CarryParent(int level, float4 parent)
{
    if (level + 2 < EnergyCarryStart)                       // the parent is cascade level + 2 (1 = nearest)
        return parent;
    float ratio = CascadeEnd(level + 1) / max(CascadeEnd(level), 1.0e-3);
    float g = pow(MergeEnergyCarry, 0.5 * log2(max(ratio, 1.0)));
    return float4(parent.rgb * g, parent.a);
}

CRCGI_DEFINE_MERGE(MergeParent_0, sC1)
CRCGI_DEFINE_MERGE(MergeParent_1, sC2)
CRCGI_DEFINE_MERGE(MergeParent_2, sC3)
CRCGI_DEFINE_MERGE(MergeParent_3, sC4)
CRCGI_DEFINE_MERGE(MergeParent_4, sC5)

// ----------------------------------------------------------------------------
// Pass: probe tables (one per cascade level, one pixel per probe). Everything a cascade texel needs that depends only on its probe:
// where the probe sits (ProbeGeometry: off thin features and the sky, the median depth for the coarse cascades, moved by the Far
// Cascades jitter), its history
// validity, the 4 parent weights of the merge and the 4 history weights of the far-cascade accumulation. Every texel of the probe
// (4 to 4096 of them) reads it instead of computing it for itself.
// ----------------------------------------------------------------------------

void ProbeTableCore(int level, float2 pos, out float4 oG, out float4 oW, out float4 oH, out float4 oR)
{
    int N = CascadeTile(level);
    int2 probe = int2(floor(pos));
    float4 g;
    float2 puv;
    ProbeGeometry(level, probe, g, puv);
    float d = g.z;
    float3 n = OctDecode(g.xy);
    bool ok = (d < SkyDepthThreshold) && (GetDistanceFade(d) > 0.001);

    float hv = 1.0;
    if (ok && TemporalOn && (AdaptiveRays != 0 || TemporalJitter > 0.0 || FarJitter > 0.0))
        hv = ProbeHistoryValidAt(puv, n, d);
    oG = float4(puv, d, hv);
    oW = float4(0.25, 0.25, 0.25, 0.25);
    oH = float4(0.25, 0.25, 0.25, 0.25);
    oR = float4(0, 0, 0, 0);
    if (!ok)
        return;

    // Merge weights to the parent cascade (level + 1).
    if (level < CRCGI_CASCADES - 1)
    {
        int Np = CascadeTile(level + 1);
        int2 i0, maxProbe;
        float2 f;
        ParentGrid(level, probe, i0, f, maxProbe);
        float K = ProbeDepthSharpness / (1.0 + MergeSharpnessFalloff * float(level));
        float2 th = TanHalf();
        float foot = TexelSizeT(d, th) * float(Np);
        float w[4];
        [unroll]
        for (int j = 0; j < 4; j++)
        {
            int2 o = int2(j % 2, j / 2);
            int2 idx = clamp(i0 + o, int2(0, 0), maxProbe);
            float2 bw = lerp(1.0 - f, f, float2(o));
            float4 gP;
            float2 puvP;
            ProbeGeometry(level + 1, idx, gP, puvP);
            w[j] = bw.x * bw.y * (ProbeWeight(n, d, puv, gP, puvP, K, foot, th) * SegmentVisibility(puv, d, puvP, gP.z) + 1e-5);
        }
        oW = float4(w[0], w[1], w[2], w[3]);
    }

    // History of the accumulated cascades: the 4 probes around the position the picture moved from, each counted only if it sat on
    // the same surface as this probe (depth and normal at its tile centre), and the trust of the whole history.
    if (CascadeAccumulates(level))
    {
        float4 fl = tex2Dlod(sFlow0, float4(puv, 0, 0));
        float2 uvPrev = puv - fl.xy * ReShade::PixelSize;
        if (any(uvPrev < 0.0) || any(uvPrev >= 1.0))
            return;
        float4 gPrev = tex2Dlod(sGeoPrev, float4(uvPrev, 0, 0));
        float valid = saturate(1.0 - RelDepth(gPrev.z, d) / max(TemporalDepthGuard, 1.0e-3)) * saturate((dot(OctDecode(gPrev.xy), n) - 0.7) / 0.3);
        if (valid <= 0.0)
            return;
        int2 maxProbeL = int2(RC_TEX_W / N - 1, RC_TEX_H / N - 1);
        int2 offT = int2(floor(puv * RC_SIZE)) - (probe * N + N / 2);   // where in its tile this probe sits (ProbeGeometry)
        float2 gp = uvPrev * RC_SIZE / float(N) - 0.5;
        int2 i0 = int2(floor(gp));
        float2 f = gp - float2(i0);
        float wj[4];
        float ws = 0.0, wsS = 0.0;
        float4 wS = float4(0, 0, 0, 0);
        [unroll]
        for (int j = 0; j < 4; j++)
        {
            int2 o = int2(j % 2, j / 2);
            int2 idx = clamp(i0 + o, int2(0, 0), maxProbeL);
            float2 bw = lerp(1.0 - f, f, float2(o));
            wj[j] = bw.x * bw.y;
            // last frame's geometry at the same spot of that probe's tile
            float4 gT = tex2Dlod(sGeoPrev, float4((float2(clamp(idx * N + N / 2 + offT, int2(0, 0), RC_MAX_TEXEL)) + 0.5) / RC_SIZE, 0, 0));
            float sj = saturate(1.0 - RelDepth(gT.z, d) / max(TemporalDepthGuard, 1.0e-3)) * saturate((dot(OctDecode(gT.xy), n) - 0.7) / 0.3);
            ws += wj[j];
            wsS += wj[j] * sj;
            if (j == 0) wS.x = wj[j] * sj;
            else if (j == 1) wS.y = wj[j] * sj;
            else if (j == 2) wS.z = wj[j] * sj;
            else wS.w = wj[j] * sj;
        }
        oH = (wsS > 0.05) ? wS / wsS : float4(wj[0], wj[1], wj[2], wj[3]) / max(ws, 1.0e-6);
        // An uncertain motion match halves the trust at most: the history is already limited to probes on the same surface, and
        // dropping it with every movement left the far cascades without accumulation exactly when the picture moves.
        oR = float4(float2(i0), valid * lerp(0.5, 1.0, exp(-max(fl.z - 0.01, 0.0) * MotionRejection)), 0.0);
    }
}

#define CRCGI_DEFINE_PROBE_TABLE_PASS(L) \
void PS_ProbeTable##L(float4 pos : SV_Position, float2 uv : TexCoord, out float4 oG : SV_Target0, out float4 oW : SV_Target1, \
                      out float4 oH : SV_Target2, out float4 oR : SV_Target3) \
{ \
    if (!GIOn()) \
        discard; \
    ProbeTableCore(L, pos.xy, oG, oW, oH, oR); \
}
CRCGI_DEFINE_PROBE_TABLE_PASS(0)
CRCGI_DEFINE_PROBE_TABLE_PASS(1)
CRCGI_DEFINE_PROBE_TABLE_PASS(2)
CRCGI_DEFINE_PROBE_TABLE_PASS(3)
#if CRCGI_CASCADES >= 5
CRCGI_DEFINE_PROBE_TABLE_PASS(4)
#endif
#if CRCGI_CASCADES >= 6
CRCGI_DEFINE_PROBE_TABLE_PASS(5)
#endif

// ----------------------------------------------------------------------------
// Pass: once-per-frame sky tint
// ----------------------------------------------------------------------------

void SkyStateCalc(out float4 skyOut)
{
    static const float2 GRID[6] = {
        float2(0.2, 0.05), float2(0.5, 0.05), float2(0.8, 0.05),
        float2(0.2, 0.2),  float2(0.5, 0.2),  float2(0.8, 0.2)
    };
    float3 sum = float3(0, 0, 0);
    float count = 0.0;
    [unroll]
    for (int i = 0; i < 6; i++)
    {
        if (GetLinearDepth(GRID[i]) >= SkyDepthThreshold)
        {
            sum += BackBufferWork(GRID[i]);
            count += 1.0;
        }
    }

    float3 custom = max(SkyCustomColor, 0.001);
    float3 customChroma = custom / max(dot(custom, LUMA), 0.01);

    float3 sampledChroma = customChroma;   // no sky on screen: fall back to the custom tint, not grey
    if (count > 0.0)
    {
        float3 avg = sum / count;
        if (ConvertTonemapper && PickupAfterConversion)
            avg = ConvertTone(avg);   // the sky tint of the converted image
        avg = max(avg, 0.001);
        sampledChroma = avg / max(dot(avg, LUMA), 0.01);
    }

    float3 chroma;
    if (SkyColorSource == 0)      chroma = sampledChroma;
    else if (SkyColorSource == 1) chroma = customChroma;
    else                          chroma = lerp(sampledChroma, customChroma, SkyBlend);

    chroma = max(lerp(float3(1, 1, 1), chroma, SkySaturation), 0.0);

    skyOut = float4(chroma, 1.0);
}

// The two 1x1 states, in two passes: the sky tint reads this frame's tonemapper state (through ConvertTone when Convert
// Tonemapper and Pickup After Conversion are on), so it must not be written in the same pass. (One combined pass sampled
// CRCGIV3_TM while rendering to it: error X3020, and on D3D11 the read was unbound.)
// z = unused (0), w = display / scene ratio of mid grey on the Input Tonemapper (normalises the HDR Light Pickup).
float4 PS_TM(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ConvertTonemapper && !GIOn())
        discard;                                   // read by the conversion and the GI's light pickup only
    float4 st = TMStateCalc();
    st.w = TonemapSel(GameTonemap, float3(0.18, 0.18, 0.18)).x / 0.18;
    st.z = 0.0;
    return st;
}

float4 PS_Sky(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!SkyOn())
        discard;
    float4 sky;
    SkyStateCalc(sky);
    return sky;
}

// ----------------------------------------------------------------------------
// Pass: sky map. Each map texel averages the sky pixels in its patch of the screen (3 x 3 taps). Patches with
// no sky keep last frame's colour with fading confidence; the mips (premultiplied by confidence) fill what is left.
// ----------------------------------------------------------------------------

float4 PS_SkyMap(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!SkyOn())
        discard;
    float2 cell = 1.0 / float2(SKYMAP_W, SKYMAP_H);
    float3 sum = float3(0, 0, 0);
    float cnt = 0.0;
    [unroll]
    for (int j = 0; j < 3; j++)
    {
        [unroll]
        for (int i = 0; i < 3; i++)
        {
            float2 u = uv + (float2(i, j) - 1.0) * cell / 3.0;
            if (GetLinearDepth(u) >= SkyDepthThreshold)
            {
                sum += BackBufferWork(u);
                cnt += 1.0;
            }
        }
    }

    float4 prev = tex2Dlod(sSkyMapPrev, float4(uv, 0, 0));
    float3 prevCol = prev.rgb / max(prev.a, 1.0e-4);
    bool prevOk = prev.a > 0.01 && !IsBad(prevCol);
    if (cnt > 0.0)
    {
        float3 c = sum / cnt;
        if (ConvertTonemapper && PickupAfterConversion)
            c = ConvertTone(c);                   // the sky of the converted image, as the tint
        c = max(c, 0.0);
        if (prevOk)
            c = lerp(prevCol, c, 0.35);           // a little smoothing against flicker
        float cov = cnt / 9.0;
        float conf = saturate(cov + (prevOk ? prev.a * 0.98 : 0.0) * (1.0 - cov));
        return float4(Clean(c) * conf, conf);
    }
    if (!prevOk)
        return float4(0, 0, 0, 0);
    float confOld = prev.a * 0.98;
    return float4(prevCol * confOld, confOld);
}

float4 PS_CopySkyMap(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!SkyOn())
        discard;
    return tex2Dlod(sSkyMap, float4(uv, 0, 0));
}

// Sky light colour for a view-space direction D: the sky map where D points (a point infinitely far along D;
// directions that do not point into the view frustum use the screen border they lean towards), shaped by Sky Color
// Source, Sky Saturation and Sky Map Brightness Variation. 'fallback' (the plain tint) is used where no sky is known.
float3 SkyDirectionalTint(float3 D, float3 fallback)
{
    float2 q = D.xy / TanHalf();
    float2 u;
    if (D.z > 0.05)
        u = q / D.z * 0.5 + 0.5;
    else
        u = q / max(max(abs(q.x), abs(q.y)), 1.0e-4) * 0.5 + 0.5;
    u = clamp(u, 0.0, 1.0);

    float4 v = float4(0, 0, 0, 0);
    [loop]
    for (int m = 0; m < 7; m++)
    {
        v = tex2Dlod(sSkyMap, float4(u, 0, m));
        if (v.a > 0.02)
            break;
    }
    if (v.a <= 0.02)
        return fallback;

    float3 c = max(v.rgb / v.a, 0.001);
    float l = dot(c, LUMA);
    float4 avg = tex2Dlod(sSkyMap, float4(0.5, 0.5, 0, 6));
    float avgL = (avg.a > 1.0e-4) ? dot(avg.rgb / avg.a, LUMA) : l;

    float3 chroma = c / max(l, 0.01);
    float3 custom = max(SkyCustomColor, 0.001);
    float3 customChroma = custom / max(dot(custom, LUMA), 0.01);
    if (SkyColorSource == 1)      chroma = customChroma;
    else if (SkyColorSource == 2) chroma = lerp(chroma, customChroma, SkyBlend);
    chroma = max(lerp(float3(1, 1, 1), chroma, SkySaturation), 0.0);

    float b = clamp(pow(max(l, 1.0e-4) / max(avgL, 1.0e-4), SkyMapBrightness), 0.0, 4.0);
    return chroma * b;
}

// ----------------------------------------------------------------------------
// Pass: off-screen canvas, a radiance cache of what left the screen. On screen: this frame's outgoing light of every texel (the
// pickup plus its multibounce, so a ray that finds a remembered surface off screen gets its bounce as well), its distance from the
// camera and its darkness (the shadow it was in). Off screen: last frame's canvas, moved to where it is now, its trust (not its
// brightness) fading by Canvas Memory per frame (Fading memory) or kept as it is (Permanent memory), and in both modes by camera
// speed (Canvas Speed Fade). A camera cut empties it. With Fading memory an uncertain motion match costs at most a tenth of the trust
// per frame (the full motion penalty, compounded every frame, would empty the cache within a few frames of ordinary camera motion).
// Content that was never seen stays empty (distance 0), and rays pass through it.
// ----------------------------------------------------------------------------

// Length of the view ray through a screen position, per unit of depth (distance = depth x this).
float CanvasRayLen(float2 us)
{
    float2 v = (us * 2.0 - 1.0) * TanHalf();
    return sqrt(1.0 + dot(v, v));
}

// The multibounce a surface hands on, at its own texel (the map's finest level, or the accumulated GI reprojected).
float3 CanvasBounce(float4 radS, float2 us)
{
    if (!Multibounce || MultibounceAmount <= 0.0)
        return float3(0, 0, 0);
#if CRCGI_SECONDARY_DIVISOR > 0
    float4 m = tex2Dlod(sMB, float4(us, 0, 0));
    if (m.a < 1.0e-3)
        return float3(0, 0, 0);
    float3 g = m.rgb / m.a;
    return BounceGain(BounceAlbedo(radS, us, g) * g, g) * saturate(m.a);
#else
    float4 fl = tex2Dlod(sFlow0, float4(us, 0, 0));
    float2 uvH = us - fl.xy * ReShade::PixelSize;
    if (any(uvH <= 0.0) || any(uvH >= 1.0))
        return float3(0, 0, 0);
    float4 h = tex2Dlod(sTA, float4(uvH, 0, 0));
    float w = saturate(1.0 - RelDepth(h.a, GeoDepth(us)) / 0.1) * exp(-max(fl.z - 0.01, 0.0) * MotionRejection);
    float3 g = Clean(h.rgb);
    return BounceGain(BounceAlbedo(radS, us, g) * g, g) * w;
#endif
}

// The darkness a surface takes into the canvas: 1 - its contact transmittance from last frame's filtered contact march (where the
// picture moved from, if that was the same surface), times Canvas Shadow Memory. Sky and thin features are never dark.
float CanvasDarkness(float2 us, float z)
{
    if (OffscreenCanvas == 0 || CanvasShadow <= 0.0 || ShadowAmount == 0.0 || z >= SkyDepthThreshold)
        return 0.0;
    float2 uvH = us - tex2Dlod(sFlow0, float4(us, 0, 0)).xy * ReShade::PixelSize;
    if (any(uvH <= 0.0) || any(uvH >= 1.0))
        return 0.0;
    float zH = tex2Dlod(sHist, float4(uvH, 0, 0)).a;                  // last frame's depth there
    float vis = CONTACT_LAST_SHOWN(tex2Dlod(sContactLastLin, float4(uvH, 0, 0)));   // last frame's shown contact transmittance there
    float same = saturate(1.0 - RelDepth(zH, z) / 0.05);
    return CanvasShadow * saturate(1.0 - vis) * same;
}

// Camera cut and camera speed, from a 3 x 3 grid over the middle of the screen. Every grid point compares this frame's coarse image
// (the luminance pyramid, 32 x 32 pixel blocks at the default resolution) with last frame's where the motion says it came from, after
// one gain for the whole frame (a flash, an exposure change or a fade leave the picture's structure alone). A cut: the grid's pattern
// of brightness no longer matches last frame's (correlation below 0.6) and the points differ by 15 % on average, or they differ by
// 35 % on average whatever the pattern (no motion explains either). The speed is the grid's mean motion, in percent of the screen
// height per frame. Measured once per frame by a one-pixel pass (27 reads of small textures); the canvas pass reads the result.
bool CanvasCameraCut(out float speed, out float2 camFlow)
{
    float3 a[9];
    float3 b[9];
    float sa = 0.0, sb = 0.0, sp = 0.0;
    camFlow = float2(0, 0);
    [unroll]
    for (int i = 0; i < 9; i++)
    {
        float2 g = float2(0.2 + 0.3 * float(i % 3), 0.2 + 0.3 * float(i / 3));
        float2 f = tex2Dlod(sFlow0, float4(g, 0, 0)).xy;               // full-resolution pixels this frame moved by
        camFlow += f;
        sp += length(f);
        a[i] = tex2Dlod(sLuma, float4(g, 0, 3)).rgb;                    // Y Co Cg
        b[i] = tex2Dlod(sLumaPrev, float4(g - f * ReShade::PixelSize, 0, 3)).rgb;
        sa += a[i].x;
        sb += b[i].x;
    }
    camFlow /= 9.0;
    speed = sp / 9.0 * (100.0 / float(BUFFER_HEIGHT));
    float gain = clamp(sa / max(sb, 1.0e-4), 0.25, 4.0);
    float ma = sa / 9.0, mb = sb * gain / 9.0;
    float diff = 0.0, cab = 0.0, caa = 0.0, cbb = 0.0;
    [unroll]
    for (int k = 0; k < 9; k++)
    {
        float3 bk = b[k] * gain;
        diff += (abs(a[k].x - bk.x) + length(a[k].yz - bk.yz)) / (a[k].x + bk.x + 0.02);
        float da = a[k].x - ma, db = bk.x - mb;
        cab += da * db;
        caa += da * da;
        cbb += db * db;
    }
    diff /= 9.0;
    // A flat picture (fog, a dark room) has no pattern to compare: only the difference decides there.
    float corr = (caa * cbb > 1.0e-10 && min(caa, cbb) > 1.0e-4 * ma * ma) ? cab * rsqrt(caa * cbb) : 1.0;
    return (diff > 0.15 && corr < 0.6) || diff > 0.35;
}

// Trust lost per frame to camera speed (Canvas Speed Fade): none below 1.5 % of the screen height per frame, then the trust shrinks
// by exp(-rate) every frame with the rate growing with the speed, so the decay is exponential in time and faster the faster the camera.
float CanvasSpeedKeep(float speed)
{
    return exp(-CanvasSpeedFade * 0.05 * max(speed - 1.5, 0.0));
}

float4 PS_CanvasCam(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn())
        discard;
    if (OffscreenCanvas == 0)
        return float4(0, 0, 0, 0);
    float speed;
    float2 camFlow;
    bool cut = CanvasCameraCut(speed, camFlow);
    return float4(cut ? 1.0 : 0.0, speed, camFlow);
}

// Where a canvas texel was last frame. The motion at the nearest border pixel is turned into an angle per axis (the camera turned by
// it) and applied at the texel's own view angle, so a remembered point far outside the screen moves as far as a turn really moves it
// (a plain shift at the border's speed would leave it trailing behind, more the farther out it is). Where the border's motion match is
// poor (a disocclusion at the border, a fast object passing it), the camera's mean motion from the grid is used instead.
// 'match' returns the border's motion match (1 = certain).
float2 CanvasPrevPos(float2 us, float2 camFlow, out float match)
{
    float2 hp = 0.5 / RC_SIZE;
    float2 ub = clamp(us, hp, 1.0 - hp);
    float4 fl = tex2Dlod(sFlow0, float4(ub, 0, 0));
    match = exp(-max(fl.z - 0.01, 0.0) * MotionRejection);
    float2 f = lerp(camFlow, fl.xy, match);
    float2 th = TanHalf();
    float3 from = normalize(float3((ub * 2.0 - 1.0) * th, 1.0));
    float3 to = normalize(float3(((ub - f * ReShade::PixelSize) * 2.0 - 1.0) * th, 1.0));
    float3 ray = normalize(float3((us * 2.0 - 1.0) * th, 1.0));

    // Shortest rotation carrying the border ray into its previous-frame direction.
    float3 axis = cross(from, to);
    float3 swing = cross(axis, ray);
    float3 prev = ray + swing + cross(axis, swing) / max(1.0 + dot(from, to), 1e-5);
    // The planar cache cannot contain directions behind the previous camera.
    if (prev.z <= 1e-5)
        return float2(-4.0, -4.0);
    return prev.xy / (prev.z * th) * 0.5 + 0.5;
}

// Where a canvas texel was last frame in the world-space mode: the camera's measured motion (CamMotion's fit) at this screen
// position and the distance the canvas remembers for it. The motion's depth part needs the depth of the very point being looked
// up, so prev = us - motion(us, depth at prev) is solved by three fixed-point steps from the depth-free part (texels never seen
// count as far away). False when the fit cannot be used this frame (too little texture on screen, a poor fit, a cut).
bool CanvasWorldPrevPos(float2 us, out float2 prev)
{
    prev = us;
    float4 m0 = CamStateAt(1), m1 = CamStateAt(2), m2 = CamStateAt(3);
    if (m2.w < 0.5)
        return false;
    float asp = BUFFER_ASPECT_RATIO;
    float x = us.x * 2.0 - 1.0, y = us.y * 2.0 - 1.0;
    // In screen units -1..1 (see the model above PS_CamSamples): turn, roll and zoom; then the camera's movement, times 1 / depth.
    float2 dR = float2(-m0.x - m0.y * asp * asp * x * x + m0.w * x * y + m1.x * y / asp + m2.x * x,
                        m0.z - m0.y * asp * asp * x * y + m0.w * y * y - m1.x * x * asp + m2.x * y);
    float2 dT = float2(-m1.y + m1.w * x, -m1.z + m1.w * y);
    prev = us - 0.5 * dR;
    [unroll]
    for (int i = 0; i < 3; i++)
    {
        float zr = tex2Dlod(sCanvasZPrev, float4(ScreenToCanvas(prev), 0, 0)).x;      // remembered distance there
        float iz = (zr > 0.0) ? min(0.01 * CanvasRayLen(prev) / zr, 20.0) : 0.0;       // the samples' inverse depth, 0.01 / depth
        prev = us - 0.5 * (dR + dT * iz);
    }
    return true;
}

void PS_Canvas(float4 pos : SV_Position, float2 uv : TexCoord, out float4 canvas : SV_Target0, out float4 canvasZ : SV_Target1)
{
    if (!GIOn())
        discard;
    float2 us = CanvasToScreen(uv);
    canvas = float4(0, 0, 0, 0);
    canvasZ = float4(0, 0, 0, 0);
    if (all(us >= 0.0) && all(us < 1.0))
    {
        float4 radS = tex2Dlod(sRad, float4(us, 0, 0));
        float z = GeoDepth(us);
        canvas = float4(radS.rgb + CanvasBounce(radS, us), 1.0);
        canvasZ = float4(z * CanvasRayLen(us), CanvasDarkness(us, z), 0, 0);
        return;
    }
    if (OffscreenCanvas == 0)
        return;

    // Camera cut: the off-screen memory belongs to the previous shot. Checked before anything is reprojected, so the canvas starts
    // empty and refills from what the new shot shows.
    float4 cam = tex2Dlod(sCanvasCam, float4(0.5, 0.5, 0, 0));
    if (cam.x > 0.5)
        return;

    float match;
    float2 usPrev;
    bool world = OffscreenCanvas == 3 && CanvasWorldPrevPos(us, usPrev);
    if (!world)
        usPrev = CanvasPrevPos(us, cam.zw, match);
    float2 ucPrev = ScreenToCanvas(usPrev);
    if (any(ucPrev < 0.0) || any(ucPrev >= 1.0))
        return;
    float4 h = tex2Dlod(sCanvasPrev, float4(ucPrev, 0, 0));
    float2 hz = tex2Dlod(sCanvasZPrev, float4(ucPrev, 0, 0)).rg;
    float keep = world ? 1.0 : CanvasSpeedKeep(cam.y);
    if (OffscreenCanvas == 1)
        keep *= CanvasPersistence * lerp(1.0, match, 0.1);   // Fading memory (Permanent memory keeps the trust it was stored with)
    float w = h.a * keep;
    if (hz.x <= 0.0 || IsBad(h.rgb) || w < 0.03)
        return;
    canvas = float4(h.rgb, w);                       // the light stays as it was seen; only the trust fades
    canvasZ = float4(hz.x, hz.y * keep, 0, 0);       // the distance stays; the darkness fades with the trust
}

void PS_CopyCanvas(float4 pos : SV_Position, float2 uv : TexCoord, out float4 canvas : SV_Target0, out float4 canvasZ : SV_Target1)
{
    if (!GIOn())
        discard;
    canvas = tex2Dlod(sCanvas, float4(uv, 0, 0));
    canvasZ = tex2Dlod(sCanvasZ, float4(uv, 0, 0));
}

// ----------------------------------------------------------------------------
// Motion flow: block matching on a luminance pyramid, coarse to fine. Each level searches a small window around the
// (bilinearly upsampled) answer of the coarser one, comparing a 5-tap cross of the current frame's luminance with the
// previous frame's at the displaced position; a small preference for the predicted flow decides flat regions.
// ----------------------------------------------------------------------------

// The effect's motion estimate is read by temporal accumulation, the far-cascade history, multibounce, the relit pickup and the
// off-screen canvas. When none of them is on, the search (and the luminance it reads) is skipped.
bool FlowNeeded()
{
    return TemporalOn || Multibounce || RelitBias > 0.0 || OffscreenCanvas != 0 || AutoFOV != 0 || DebugView == 11 || DebugView == 13;
}

// The pyramid's base: the box average of the whole full-res footprint of the cascade texel, in YCoCg (r = luminance, g = Co, b = Cg;
// chroma tells two surfaces of the same brightness apart). With an even divisor every tap sits between four pixels, so the linear
// filter averages them and a quarter of the taps cover the block. Also the local surface brightness of Surface Albedo Response.
float4 PS_Luma(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;   // motion is read by the GI and the Shadow only
    if (!FlowNeeded() && AlbedoResponse <= 0.0)
        return float4(0, 0, 0, 1);              // nothing reads it
    float2 px = ReShade::PixelSize;
    float3 sum = float3(0, 0, 0);
#if (CRCGI_RESOLUTION_DIVISOR % 2) == 0
    {
        [unroll]
        for (int j = 0; j < CRCGI_RESOLUTION_DIVISOR / 2; j++)
        {
            [unroll]
            for (int i = 0; i < CRCGI_RESOLUTION_DIVISOR / 2; i++)
                sum += BackBufferWork(uv + (float2(float(2 * i), float(2 * j)) + 0.5 - 0.5 * (RC_DIV - 1.0)) * px);
        }
        sum *= 4.0;
    }
#else
    {
        [unroll]
        for (int j = 0; j < CRCGI_RESOLUTION_DIVISOR; j++)
        {
            [unroll]
            for (int i = 0; i < CRCGI_RESOLUTION_DIVISOR; i++)
                sum += BackBufferWork(uv + (float2(float(i), float(j)) - 0.5 * (RC_DIV - 1.0)) * px);
        }
    }
#endif
    float3 c = sum / (RC_DIV * RC_DIV);
    return float4(dot(c, LUMA), 0.5 * (c.r - c.b), 0.25 * (2.0 * c.g - c.r - c.b), 1.0);
}

// Candidates are scored by luminance agreement plus a small geometry term (a candidate whose previous-frame depth belongs to a
// different surface costs more), so ties between similar-looking places are broken by the surface they sit on. A near-tie between
// two candidates that are far apart marks the match as ambiguous (w), which lowers its confidence (z) a little.
// The five taps of neighbouring candidates overlap: the previous frame is read once per grid point of the search window
// (2 R + 3 squared instead of 5 per candidate) and every candidate takes its taps from that grid.
#define CRCGI_DEFINE_FLOW(NAME, LOD, RADIUS, PRED, PREDAMB) \
float4 NAME(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target \
{ \
    if (!GeometryOn()) \
        discard; \
    if (!FlowNeeded()) return float4(0.0, 0.0, 0.0, 0.0); \
    float texPx = exp2(float(LOD + 1)); \
    float2 texUV = texPx * ReShade::PixelSize; \
    float2 pred = PRED; \
    float zCur = GetLinearDepth(uv); \
    float4 lcv = tex2Dlod(sLuma, float4(uv, 0, LOD)); \
    float lc0 = lcv.r; \
    float2 cc0 = lcv.gb; \
    float lc1 = tex2Dlod(sLuma, float4(uv + float2(texUV.x, 0), 0, LOD)).r; \
    float lc2 = tex2Dlod(sLuma, float4(uv - float2(texUV.x, 0), 0, LOD)).r; \
    float lc3 = tex2Dlod(sLuma, float4(uv + float2(0, texUV.y), 0, LOD)).r; \
    float lc4 = tex2Dlod(sLuma, float4(uv - float2(0, texUV.y), 0, LOD)).r; \
    float lp[(2 * (RADIUS) + 3) * (2 * (RADIUS) + 3)]; \
    float zp[(2 * (RADIUS) + 1) * (2 * (RADIUS) + 1)]; \
    float2 cp[(2 * (RADIUS) + 1) * (2 * (RADIUS) + 1)]; \
    [unroll] \
    for (int gy = 0; gy < 2 * (RADIUS) + 3; gy++) \
    { \
        [unroll] \
        for (int gx = 0; gx < 2 * (RADIUS) + 3; gx++) \
        { \
            float2 uvG = uv - (pred + float2(float(gx - (RADIUS) - 1), float(gy - (RADIUS) - 1)) * texPx) * ReShade::PixelSize; \
            float4 spv = tex2Dlod(sLumaPrev, float4(uvG, 0, LOD)); \
            lp[gy * (2 * (RADIUS) + 3) + gx] = spv.r; \
            if (gx >= 1 && gx <= 2 * (RADIUS) + 1 && gy >= 1 && gy <= 2 * (RADIUS) + 1) \
            { \
                zp[(gy - 1) * (2 * (RADIUS) + 1) + (gx - 1)] = tex2Dlod(sGeoPrev, float4(uvG, 0, 0)).z; \
                cp[(gy - 1) * (2 * (RADIUS) + 1) + (gx - 1)] = spv.gb; \
            } \
        } \
    } \
    float best = 1.0e9; \
    float second = 1.0e9; \
    float bestPatch = 0.0; \
    float2 bestM = pred; \
    int2 bestO = int2(0, 0); \
    [unroll] \
    for (int oy = -(RADIUS); oy <= (RADIUS); oy++) \
    { \
        [unroll] \
        for (int ox = -(RADIUS); ox <= (RADIUS); ox++) \
        { \
            int c = (oy + (RADIUS) + 1) * (2 * (RADIUS) + 3) + (ox + (RADIUS) + 1); \
            int ci = (oy + (RADIUS)) * (2 * (RADIUS) + 1) + (ox + (RADIUS)); \
            float patchY = (abs(lc0 - lp[c]) + abs(lc1 - lp[c - 1]) + abs(lc2 - lp[c + 1]) \
                         + abs(lc3 - lp[c - (2 * (RADIUS) + 3)]) + abs(lc4 - lp[c + (2 * (RADIUS) + 3)])) * 0.2; \
            float2 dcc = abs(cc0 - cp[ci]); \
            float patchC = 0.25 * (dcc.x + dcc.y); \
            float zPrev = zp[ci]; \
            float cost = patchY + patchC + 0.03 * saturate(RelDepth(zPrev, zCur) * 4.0) + 0.004 * length(float2(float(ox), float(oy))); \
            bool apart = max(abs(ox - bestO.x), abs(oy - bestO.y)) > 1; \
            if (cost < best) \
            { \
                if (best < second && apart) \
                    second = best; \
                best = cost; \
                bestPatch = patchY + 0.5 * patchC; \
                bestM = pred + float2(float(ox), float(oy)) * texPx; \
                bestO = int2(ox, oy); \
            } \
            else if (cost < second && apart) \
                second = cost; \
        } \
    } \
    float amb = (second < 1.0e8 && (bestO.x != 0 || bestO.y != 0)) ? saturate(1.0 - (second - best) / 0.02) : 0.0; \
    amb = max(amb, 0.5 * PREDAMB); \
    return float4(bestM, bestPatch + 0.006 * amb, amb); \
}

CRCGI_DEFINE_FLOW(PS_Flow3, 3, 4, float2(0.0, 0.0), 0.0)
CRCGI_DEFINE_FLOW(PS_Flow2, 2, 2, tex2Dlod(sFlow3, float4(uv, 0, 0)).xy, tex2Dlod(sFlow3, float4(uv, 0, 0)).w)
CRCGI_DEFINE_FLOW(PS_Flow1, 1, 2, tex2Dlod(sFlow2, float4(uv, 0, 0)).xy, tex2Dlod(sFlow2, float4(uv, 0, 0)).w)
CRCGI_DEFINE_FLOW(PS_Flow0, 0, 1, tex2Dlod(sFlow1, float4(uv, 0, 0)).xy, tex2Dlod(sFlow1, float4(uv, 0, 0)).w)

// ----------------------------------------------------------------------------
// Automatic field of view (experimental, Automatic Field of View)
//
// A camera turn moves every point of the screen, and how much more it moves the edges than the middle depends only on the field of
// view: turning by an angle w moves a point at screen position x (-1..1) by w / t + w * t * x^2 (t = tan of half the field of view,
// in screen units), so the ratio of the two terms is t^2. Moving the camera adds motion that shrinks with distance (1 / depth), which
// the depth buffer tells apart from the turn. The flow field at a 16 x 9 grid is refined to a fraction of a pixel (CamSamples), then
// one pixel fits the whole camera motion to it (CamMotion):
//   dx = -a1 - a2 * asp^2 * x^2 + b2 * x * y + c * y / asp - tx / z + tz * x / z + s * x
//   dy =  b1 - a2 * asp^2 * x * y + b2 * y^2 - c * x * asp - ty / z + tz * y / z + s * y
// (a1, a2: yaw; b1, b2: pitch; c: roll; tx, ty, tz: the camera's own movement; s: a zoom during the frame), with a weighted least
// squares fit and a second, outlier-resistant pass (moving objects). t^2 = (a1 a2 + b1 b2) / (a1^2 + b1^2), and the fit's own
// uncertainty gives the measurement's variance. A Kalman filter merges the measurements over time: without a turn (or after a
// camera cut) the measurement is uncertain or skipped and the estimate keeps its last value.
// ----------------------------------------------------------------------------

// Zero-mean squared difference of a 5 x 5 patch (one effect-resolution texel apart) of this frame at 'lc' with last frame's at uvP:
// insensitive to an exposure change.
float CamPatchCost(float lc[25], float mc, float2 uvP, float2 step)
{
    float lp[25];
    float mp = 0.0;
    [unroll]
    for (int j = 0; j < 5; j++)
    {
        [unroll]
        for (int i = 0; i < 5; i++)
        {
            lp[j * 5 + i] = tex2Dlod(sLumaPrev, float4(uvP + float2(float(i - 2), float(j - 2)) * step, 0, 0)).r;
            mp += lp[j * 5 + i];
        }
    }
    mp *= 0.04;
    float c = 0.0;
    [unroll]
    for (int k = 0; k < 25; k++)
    {
        float d = (lc[k] - mc) - (lp[k] - mp);
        c += d * d;
    }
    return c * 0.04;
}

// One grid point: the motion there, searched again within 5 pixels of the flow (the flow is coarse, 2 pixels, and less certain
// near the screen's edges, where the field of view shows most), then refined to a fraction of a
// pixel (a parabola through the patch difference one pixel either side, per axis). Its weight: texture to lock onto, a clearly best
// match, both positions on screen. Also its inverse depth.
float4 PS_CamSamples(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;
    if (!CamNeeded())
        return float4(0, 0, 0, 0);
    float2 px = ReShade::PixelSize;
    float4 f = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 step = RC_DIV * px;
    float lc[25];
    float mc = 0.0;
    [unroll]
    for (int j = 0; j < 5; j++)
    {
        [unroll]
        for (int i = 0; i < 5; i++)
        {
            lc[j * 5 + i] = tex2Dlod(sLuma, float4(uv + float2(float(i - 2), float(j - 2)) * step, 0, 0)).r;
            mc += lc[j * 5 + i];
        }
    }
    mc *= 0.04;
    float2 uvF = uv - round(f.xy) * px;              // where the flow says this point was, on a whole pixel
    // Coarse: 2-pixel steps within 4 pixels (the flow's own step); fine: the 8 pixels around the best of those.
    float best = 1.0e9, second = 1.0e9;
    float2 bo = float2(0, 0);
    [loop]
    for (int oy = -2; oy <= 2; oy++)
    {
        [loop]
        for (int ox = -2; ox <= 2; ox++)
        {
            float2 o = 2.0 * float2(float(ox), float(oy));
            float c = CamPatchCost(lc, mc, uvF + o * px, step);
            if (c < best)
            {
                if (max(abs(o.x - bo.x), abs(o.y - bo.y)) > 2.5)
                    second = best;
                best = c;
                bo = o;
            }
            else if (c < second && max(abs(o.x - bo.x), abs(o.y - bo.y)) > 2.5)
                second = c;
        }
    }
    float2 bc = bo;
    [loop]
    for (int k = 0; k < 9; k++)
    {
        float2 o = bc + float2(float(k % 3 - 1), float(k / 3 - 1));
        if (k == 4)
            continue;
        float c = CamPatchCost(lc, mc, uvF + o * px, step);
        if (c < best)
        {
            best = c;
            bo = o;
        }
    }
    float2 uvP = uvF + bo * px;
    if (any(uvP < 0.02) || any(uvP > 0.98) || max(abs(bo.x), abs(bo.y)) > 4.5)
        return float4(0, 0, 0, 0);                   // off screen, or the best match is at the edge of the search
    float cxm = CamPatchCost(lc, mc, uvP - float2(px.x, 0), step);
    float cxp = CamPatchCost(lc, mc, uvP + float2(px.x, 0), step);
    float cym = CamPatchCost(lc, mc, uvP - float2(0, px.y), step);
    float cyp = CamPatchCost(lc, mc, uvP + float2(0, px.y), step);
    float2 curv = float2(cxm + cxp - 2.0 * best, cym + cyp - 2.0 * best);
    float2 e = float2(curv.x > 1.0e-9 ? 0.5 * (cxm - cxp) / curv.x : 0.0, curv.y > 1.0e-9 ? 0.5 * (cym - cyp) / curv.y : 0.0);
    e = clamp(e, -0.5, 0.5);
    float2 flow = (uv - (uvP + e * px)) / px;       // full-resolution pixels moved since last frame
    // Texture: the patch difference rises clearly either side (flat walls, fog and sky lock onto nothing), and the best match is
    // clearly better than any other one further away (repeating patterns) and good in itself (no occlusion).
    float detail = saturate(min(curv.x, curv.y) / max(0.02 * mc * mc, 1.0e-6));
    float unique = saturate((second - best) / max(curv.x + curv.y, 1.0e-9));
    float good = saturate(1.0 - best / max(2.0 * (curv.x + curv.y), 1.0e-9));
    float w = detail * unique * good;
    float z = GetLinearDepth(uv);
    float iz = (z >= SkyDepthThreshold) ? 0.0 : min(0.01 / max(z, 1.0e-4), 20.0);
    return float4(flow * px * 2.0, w, iz);
}

// Index of element (i, j), j <= i, of a symmetric 9 x 9 matrix stored as its lower triangle.
#define CAM_IX(i, j) ((i) * ((i) + 1) / 2 + (j))
#define CAM_SUMS 58     // what one grid point adds: the matrix (45), the right-hand side (9), and the noise sums (4)

// The start of a frame's estimate: the previous estimate 't' (tan of half the vertical field of view) and its variance 'P' grown
// by the drift allowed per frame, the previous state 'st' and the slider's value 'tS'. Returns 0 when nothing reads the camera
// motion (write (tS, 0, 0, tS) and no motion), 1 on a camera cut (write (t, P, 0, tS) and no motion: the motion says nothing about
// the field of view and the off-screen memory is emptied), 2 to measure.
int CamBegin(out float t, out float P, out float4 st, out float tS, out bool fresh)
{
    tS = SliderTanHalf();
    st = tex2Dlod(sCamStatePrev, float4(0.125, 0.5, 0, 0));
    // First frame, or the slider moved: start again from the slider, uncertain by 30 %.
    fresh = !(st.x > 0.05 && st.x < 20.0) || abs(st.w - tS) > 1.0e-5 * tS || !(st.y >= 0.0);
    t = fresh ? tS : st.x;
    P = fresh ? 0.09 * tS * tS : st.y;
    if (!CamNeeded())
        return 0;
    // What the field of view may drift by per frame (Automatic FOV Response, up to 1 %); a real change is caught in CamUpdate.
    float q = AutoFOVResponse * 0.01 * t;
    P = min(P + q * q, 0.25 * t * t);
    float speed;
    float2 camFlow;
    return CanvasCameraCut(speed, camFlow) ? 1 : 2;
}

// Adds one grid point (at screen position g, with its CamSamples texel s) to the normal equations M th = b of the weighted fit, as
// 58 sums: v[0..44] = M, v[45..53] = b, v[54..57] = (weighted squared residual, equations, weight, squared weight). With 'robust'
// the point counts less the further it lies from the fit 'th' (Cauchy weights, about 1.5 pixels): moving objects, bad matches.
void CamAccumulate(float2 g, float4 s, float th[9], bool robust, inout float v[CAM_SUMS])
{
    if (s.z <= 0.0)
        return;
    float asp = BUFFER_ASPECT_RATIO;
    float x = g.x * 2.0 - 1.0, y = g.y * 2.0 - 1.0, iz = s.w;
    float rx[9] = { -1.0, -asp * asp * x * x, 0.0, x * y, y / asp, -iz, 0.0, x * iz, x };
    float ry[9] = { 0.0, -asp * asp * x * y, 1.0, y * y, -x * asp, 0.0, -iz, y * iz, y };
    float w = s.z;
    if (robust)
    {
        float ex = s.x, ey = s.y;
        [unroll]
        for (int r0 = 0; r0 < 9; r0++)
        {
            ex -= rx[r0] * th[r0];
            ey -= ry[r0] * th[r0];
        }
        float r2 = ex * ex + ey * ey;
        float scale = 3.0 * ReShade::PixelSize.y;
        w /= 1.0 + r2 / (scale * scale);
        v[54] += w * r2;
        v[55] += 2.0;
        v[56] += 2.0 * w;
        v[57] += 2.0 * w * w;
    }
    [unroll]
    for (int a = 0; a < 9; a++)
    {
        v[45 + a] += w * (rx[a] * s.x + ry[a] * s.y);
        [unroll]
        for (int c = 0; c <= a; c++)
            v[CAM_IX(a, c)] += w * (rx[a] * rx[c] + ry[a] * ry[c]);
    }
}

// Solves the fit from the sums: the matrix in v[0..44] is replaced by its Cholesky factor L (M = L L^T), 'th' gets the solution.
// A little damping keeps the solve defined when something cannot be told apart (no depth variation: the camera's sideways movement
// looks like a turn); CamUpdate's uncertainty then says so.
void CamSolve(inout float v[CAM_SUMS], out float th[9])
{
    float tr = 0.0;
    [unroll]
    for (int d0 = 0; d0 < 9; d0++)
        tr += v[CAM_IX(d0, d0)];
    [unroll]
    for (int d1 = 0; d1 < 9; d1++)
        v[CAM_IX(d1, d1)] += 1.0e-5 * tr / 9.0 + 1.0e-12;
    [unroll]
    for (int i = 0; i < 9; i++)
    {
        [unroll]
        for (int j = 0; j <= i; j++)
        {
            float sum = v[CAM_IX(i, j)];
            [unroll]
            for (int k = 0; k < j; k++)
                sum -= v[CAM_IX(i, k)] * v[CAM_IX(j, k)];
            if (i == j)
                v[CAM_IX(i, i)] = sqrt(max(sum, 1.0e-20));
            else
                v[CAM_IX(i, j)] = sum / v[CAM_IX(j, j)];
        }
    }
    [unroll]
    for (int i1 = 0; i1 < 9; i1++)
    {
        float sum = v[45 + i1];
        [unroll]
        for (int k1 = 0; k1 < i1; k1++)
            sum -= v[CAM_IX(i1, k1)] * th[k1];
        th[i1] = sum / v[CAM_IX(i1, i1)];
    }
    [unroll]
    for (int i2 = 8; i2 >= 0; i2--)
    {
        float sum = th[i2];
        [unroll]
        for (int k2 = i2 + 1; k2 < 9; k2++)
            sum -= v[CAM_IX(k2, i2)] * th[k2];
        th[i2] = sum / v[CAM_IX(i2, i2)];
    }
}

// The measurement and the filter. t^2 = (a1 a2 + b1 b2) / (a1^2 + b1^2) from the turn's two terms on each axis; its variance is
// J^T M^-1 J sigma^2 (J: how t^2 changes with each unknown) with the noise sigma^2 measured over the effective number of points the
// weights leave (they only rank the points). A Kalman filter merges it into the estimate; a measurement whose own uncertainty is
// above what Automatic FOV Strictness allows is ignored. Returns the new state.
float4 CamUpdate(float th[9], float v[CAM_SUMS], float t, float P, float4 st, float tS, bool fresh)
{
    float den = max(th[0] * th[0] + th[2] * th[2], 1.0e-20);
    float K = (th[0] * th[1] + th[2] * th[3]) / den;
    float J[9] = { (th[1] - 2.0 * th[0] * K) / den, th[0] / den, (th[3] - 2.0 * th[2] * K) / den, th[2] / den, 0.0, 0.0, 0.0, 0.0, 0.0 };
    // J^T M^-1 J = |L^-1 J|^2.
    float y[9];
    float quad = 0.0;
    [unroll]
    for (int i = 0; i < 9; i++)
    {
        float sum = J[i];
        [unroll]
        for (int k = 0; k < i; k++)
            sum -= v[CAM_IX(i, k)] * y[k];
        y[i] = sum / v[CAM_IX(i, i)];
        quad += y[i] * y[i];
    }
    float nEff = v[56] * v[56] / max(v[57], 1.0e-20);
    float sigma2 = v[54] / max(nEff - 9.0, 1.0);
    float varK = quad * sigma2;
    float nu = 0.0;
    float tLo = tan(10.0 * RC_PI / 180.0), tHi = tan(80.0 * RC_PI / 180.0);
    if (v[55] >= 40.0 && den > 1.0e-12 && K > tLo * tLo && K < tHi * tHi && varK > 0.0)
    {
        float tm = sqrt(K);
        float Vt = varK / (4.0 * K) + 2.5e-4 * K;        // + 1.5 % that no single frame can beat (the model is approximate)
        float maxRel = lerp(0.5, 0.05, AutoFOVStrictness);
        if (Vt < maxRel * maxRel * K)
        {
            // A change of field of view (a zoom): two measurements in a row far off on the same side. The estimate's own
            // uncertainty is then raised to the size of the change, so it follows at once.
            nu = (tm - t) * rsqrt(P + Vt);
            if (abs(nu) > 3.0 && abs(st.z) > 3.0 && nu * st.z > 0.0 && !fresh)
                P = max(P, (tm - t) * (tm - t));
            float g = P / (P + Vt);
            t += g * (tm - t);
            P *= 1.0 - g;
        }
    }
    // z: this frame's measurement against the estimate, in standard deviations (0 = none used), for the next frame's change test.
    return float4(clamp(t, tLo, tHi), P, nu, tS);
}

// Texel i of CamState: 0 = the estimate (from CamUpdate), 1-3 = the camera motion. It can be used when the fit rests on at least
// 20 points' worth of weight and its typical error is below 2 pixels.
float4 CamExport(int i, float4 est, float th[9], float v[CAM_SUMS])
{
    if (i == 0)
        return est;
    if (i == 1)
        return float4(th[0], th[1], th[2], th[3]);
    if (i == 2)
        return float4(th[4], th[5], th[6], th[7]);
    float nEff = v[56] * v[56] / max(v[57], 1.0e-20);
    float rmsPx = sqrt(v[54] / max(v[56], 1.0e-20)) * 0.5 * float(BUFFER_HEIGHT);
    return float4(th[8], nEff, rmsPx, (nEff >= 20.0 && rmsPx < 2.0) ? 1.0 : 0.0);
}

// The fit in one pixel: the 144 grid points summed in a loop, a plain fit then an outlier-resistant one. The compute build runs it
// as one 16 x 9 thread group instead (each thread one grid point, the sums added up in group-shared memory), much faster. Each of
// the four texels repeats the whole fit here.
float4 PS_CamMotion(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;
    float t, P, tS;
    float4 st;
    bool fresh;
    int mode = CamBegin(t, P, st, tS, fresh);
    int texel = int(pos.x);
    if (mode != 2)
        return (texel != 0) ? float4(0, 0, 0, 0) : ((mode == 0) ? float4(tS, 0, 0, tS) : float4(t, P, 0, tS));
    float th[9];
    float v[CAM_SUMS];
    [unroll]
    for (int i0 = 0; i0 < 9; i0++)
        th[i0] = 0.0;
    [loop]
    for (int it = 0; it < 2; it++)
    {
        [unroll]
        for (int m0 = 0; m0 < CAM_SUMS; m0++)
            v[m0] = 0.0;
        [loop]
        for (int k = 0; k < CAM_GRID_W * CAM_GRID_H; k++)
        {
            float2 g = (float2(float(k % CAM_GRID_W), float(k / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            CamAccumulate(g, tex2Dlod(sCamSamples, float4(g, 0, 0)), th, it > 0, v);
        }
        CamSolve(v, th);
    }
    return CamExport(texel, CamUpdate(th, v, t, P, st, tS, fresh), th, v);
}



// Min / max depth pyramid of the geometry (sky ignored), levels of 2, 4 and 8 cascade texels.
float2 PyrLeaf(float z) { return (z < SkyDepthThreshold) ? float2(z, z) : float2(1.0, 0.0); }

float4 PS_Pyr1(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!PyramidOn())
        discard;
    float2 o = 0.5 / RC_SIZE;
    float2 a = PyrLeaf(GeoDepth(uv + float2(-o.x, -o.y)));
    float2 b = PyrLeaf(GeoDepth(uv + float2( o.x, -o.y)));
    float2 c = PyrLeaf(GeoDepth(uv + float2(-o.x,  o.y)));
    float2 d = PyrLeaf(GeoDepth(uv + float2( o.x,  o.y)));
    return float4(min(min(a.x, b.x), min(c.x, d.x)), max(max(a.y, b.y), max(c.y, d.y)), 0, 1);
}

float4 PS_Pyr2(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!PyramidOn())
        discard;
    float2 o = 1.0 / RC_SIZE;
    float2 a = tex2Dlod(sPyr1, float4(uv + float2(-o.x, -o.y), 0, 0)).rg;
    float2 b = tex2Dlod(sPyr1, float4(uv + float2( o.x, -o.y), 0, 0)).rg;
    float2 c = tex2Dlod(sPyr1, float4(uv + float2(-o.x,  o.y), 0, 0)).rg;
    float2 d = tex2Dlod(sPyr1, float4(uv + float2( o.x,  o.y), 0, 0)).rg;
    return float4(min(min(a.x, b.x), min(c.x, d.x)), max(max(a.y, b.y), max(c.y, d.y)), 0, 1);
}

float4 PS_Pyr3(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!PyramidOn())
        discard;
    float2 o = 2.0 / RC_SIZE;
    float2 a = tex2Dlod(sPyr2, float4(uv + float2(-o.x, -o.y), 0, 0)).rg;
    float2 b = tex2Dlod(sPyr2, float4(uv + float2( o.x, -o.y), 0, 0)).rg;
    float2 c = tex2Dlod(sPyr2, float4(uv + float2(-o.x,  o.y), 0, 0)).rg;
    float2 d = tex2Dlod(sPyr2, float4(uv + float2( o.x,  o.y), 0, 0)).rg;
    return float4(min(min(a.x, b.x), min(c.x, d.x)), max(max(a.y, b.y), max(c.y, d.y)), 0, 1);
}

// ----------------------------------------------------------------------------
// Pass: geometry and hit light at cascade resolution
// ----------------------------------------------------------------------------

// HDR Light Pickup: how much brighter than the work signal shows it a picked-up colour really is. 1 at mid grey and below.
// A signal that already holds the range (HDR output): the part above paper white. SDR: the inverse of the
// game's tonemapper (the Input Tonemapper), normalised so mid grey stays where it is.
float PickupExpansion(float3 work)
{
    if (SignalIsHDR())
        return clamp(dot(work, LUMA) / max(dot(min(work, 1.0), LUMA), 1.0e-4), 1.0, HDRPickupRange);
    float3 lin = SRGBToLinear(saturate(work));
    float midScale = tex2Dlod(sTM, float4(0.5, 0.5, 0, 0)).w;        // display / scene ratio of mid grey
    float lm = dot(lin, LUMA);
    if (lm <= 0.18 * midScale)
        return 1.0;                       // at or below mid grey: no expansion (a curve's toe would otherwise "expand" the darks)
    float3 sc = InvToneVecSel(GameTonemap, lin);
    return clamp(dot(sc, LUMA) / max(lm, 1.0e-4) * midScale, 1.0, HDRPickupRange);
}

// Depth selection window of the Prep pass: the texel's own block of CRCGI_RESOLUTION_DIVISOR^2 pixels plus a margin of half a texel
// (at least one pixel) on every side: 3 x 3 at divisor 1, 4 x 4 at 2, 8 x 8 at 4 (the divisor check at the top allows no other).
#if CRCGI_RESOLUTION_DIVISOR == 1
    #define PREP_M 1
    #define PREP_W 3
#elif CRCGI_RESOLUTION_DIVISOR == 2
    #define PREP_M 1
    #define PREP_W 4
#else
    #define PREP_M 2
    #define PREP_W 8
#endif

// Robust fit of the inverse-depth plane w = z0 + a x + b y (x, y in pixels from the window centre) over the window, two rounds of re-weighted least squares
// started from the plane through pixel 'p0' with its smaller one-sided slopes. A pixel's weight falls with its residual to the plane
// (tau = 0.4 % of the depth), so pixels of another surface have no say. cov = the share of the window that lies on the plane.
void PrepPlaneFit(float zw[PREP_W * PREP_W], int p0, out float z0, out float a, out float b, out float cov)
{
    const float c = 0.5 * float(PREP_W - 1);
    int ix = p0 % PREP_W, iy = p0 / PREP_W;
    float zp = rcp(zw[p0]);
    float zr = rcp(zw[iy * PREP_W + min(ix + 1, PREP_W - 1)]), zl = rcp(zw[iy * PREP_W + max(ix - 1, 0)]);
    float zd = rcp(zw[min(iy + 1, PREP_W - 1) * PREP_W + ix]), zu = rcp(zw[max(iy - 1, 0) * PREP_W + ix]);
    a = (abs(zr - zp) < abs(zp - zl)) ? zr - zp : zp - zl;
    b = (abs(zd - zp) < abs(zp - zu)) ? zd - zp : zp - zu;
    z0 = zp - a * (float(ix) - c) - b * (float(iy) - c);
    float tau = max(zp * 0.004, 2.0e-5 * zp * zp);
    cov = 0.0;
    [unroll]
    for (int it = 0; it < 2; it++)
    {
        float sw = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0, syy = 0.0, sz = 0.0, sxz = 0.0, syz = 0.0;
        float on = 0.0;
        [loop]
        for (int k = 0; k < PREP_W * PREP_W; k++)
        {
            float x = float(k % PREP_W) - c, y = float(k / PREP_W) - c;
            float wSample = rcp(zw[k]);
            float res = wSample - (z0 + a * x + b * y);
            float wr = exp(-(res * res) / (tau * tau));
            float w = wr / (1.0 + (x * x + y * y) / (c * c + 1.0));
            on += wr;
            sw += w;  sx += w * x;  sy += w * y;
            sxx += w * x * x;  sxy += w * x * y;  syy += w * y * y;
            sz += w * wSample;  sxz += w * x * wSample;  syz += w * y * wSample;
        }
        cov = on / float(PREP_W * PREP_W);
        // 3 x 3 normal equations [sw sx sy; sx sxx sxy; sy sxy syy] (z0, a, b) = (sz, sxz, syz), by Cramer's rule.
        float c00 = sxx * syy - sxy * sxy, c01 = sxy * sy - sx * syy, c02 = sx * sxy - sxx * sy;
        float det = sw * c00 + sx * c01 + sy * c02;
        if (abs(det) > 1.0e-4 * max(sw * sxx * syy, 1.0e-12))
        {
            float c11 = sw * syy - sy * sy, c12 = sx * sy - sw * sxy, c22 = sw * sxx - sx * sx;
            z0 = (c00 * sz + c01 * sxz + c02 * syz) / det;
            a  = (c01 * sz + c11 * sxz + c12 * syz) / det;
            b  = (c02 * sz + c12 * sxz + c22 * syz) / det;
        }
    }
}

// Geometry, thickness and hit light of one cascade texel.
// Depth: the full-res depths of a window around the texel (8 x 8 pixels at divisor 4, see PREP_W) are fitted by a robust plane through
// the NEAREST pixel of the texel's own block (thin geometry survives). The plane is evaluated at the texel centre, so the stored depth
// does not jump between pixels when the camera or the game's TAA jitter moves by a pixel, and it never invents an in-between depth.
// A nearest pixel that almost nothing else in the window agrees with (fewer than 3 pixels: a speck, a single noisy depth) is skipped
// for the next surface. The share of the window on the plane measures how thin the feature is: features thinner than about a quarter
// of the window (grass, foliage, wires) are stored at their own pixel, their normal turns towards the camera (a rebuilt normal is noise
// there) and they are marked thin for the Shadow.
// Normal: the full-resolution geometry pass's at the chosen pixel (that pass runs first, so normals are rebuilt and smoothed once
// per frame), turned towards the camera on thin features.
void PS_Prep(float4 pos : SV_Position, float2 uv : TexCoord, out float4 geoZ : SV_Target0, out float4 geoN : SV_Target1,
             out float4 rad : SV_Target2, out float4 thinOut : SV_Target3)
{
    if (!GeometryOn())
        discard;
    float2 px = ReShade::PixelSize;
    const float c = 0.5 * float(PREP_W - 1);
    float zw[PREP_W * PREP_W];
    int p0 = 0;
    float zmin = 1.0e9;
    [loop]
    for (int k = 0; k < PREP_W * PREP_W; k++)
    {
        int ix = k % PREP_W, iy = k / PREP_W;
        float z = max(GetLinearDepth(uv + (float2(ix, iy) - c) * px), 1e-4);
        zw[k] = z;
        bool core = ix >= PREP_M && ix < PREP_M + CRCGI_RESOLUTION_DIVISOR && iy >= PREP_M && iy < PREP_M + CRCGI_RESOLUTION_DIVISOR;
        if (core && z < zmin)
        {
            zmin = z;
            p0 = k;
        }
    }

    float z0, a, b, cov;
    PrepPlaneFit(zw, p0, z0, a, b, cov);
    if (cov * float(PREP_W * PREP_W) < 3.0)
    {
        // A speck: take the nearest core pixel that is not on its plane, and fit again.
        float wNear = rcp(zmin);
        float tau = max(wNear * 0.004, 2.0e-5 * wNear * wNear);
        int p1 = p0;
        float z1 = 1.0e9;
        [loop]
        for (int k2 = 0; k2 < PREP_W * PREP_W; k2++)
        {
            int ix = k2 % PREP_W, iy = k2 / PREP_W;
            bool core = ix >= PREP_M && ix < PREP_M + CRCGI_RESOLUTION_DIVISOR && iy >= PREP_M && iy < PREP_M + CRCGI_RESOLUTION_DIVISOR;
            float res = rcp(zw[k2]) - (z0 + a * (float(ix) - c) + b * (float(iy) - c));
            if (core && abs(res) > 3.0 * tau && zw[k2] < z1)
            {
                z1 = zw[k2];
                p1 = k2;
            }
        }
        if (p1 != p0)
        {
            p0 = p1;
            PrepPlaneFit(zw, p0, z0, a, b, cov);
        }
    }

    // Thin: under a quarter of the window on the plane. Thin features stay at their own pixel (no extrapolation off the feature).
    float thin = 1.0 - smoothstep(0.08, 0.3, cov);
    float2 o0 = float2(float(p0 % PREP_W), float(p0 / PREP_W)) - c;
    float2 oc = o0 * thin;                                   // 0 = texel centre, o0 = the chosen pixel
    float2 uvc = uv + oc * px;
    float zp = zw[p0];
    float w = z0 + dot(float2(a, b), oc);
    float fittedZ = w > 1e-6 ? rcp(w) : zp;
    float pixelSpan = abs(oc.x - o0.x) + abs(oc.y - o0.y);
    float allowance = zp * (0.02 + PixelAngle() * pixelSpan / max(sin(SilhouetteAngle * (RC_PI / 180.0)), 1e-4));
    float zc = max(zp + sign(fittedZ - zp) * SoftDepthCap(abs(fittedZ - zp), allowance), 1e-4);
    float3 pc = ViewPos(uvc, zc);
    // The normal of the full-resolution geometry pass (run before this one) at the chosen pixel: rebuilt and, with Smoothed Normals,
    // averaged once per frame there. Thin features still turn towards the camera at this resolution.
    float3 n = GeoFullAt(uvc).xyz;
    n = normalize(lerp(n, -normalize(pc), thin));

    // Thickness from the silhouette: opposing depth edges along x or y give a screen-space chord estimate (2 sqrt(d1 d2)). It is not
    // the physical thickness of the mesh; a single wall border does not constrain it. An edge the search does not reach lies beyond its
    // last step, so it counts at that distance: the estimate is then the least the object can be (wider objects are limited by Object
    // Thickness Cap in any case). Three things keep it steady on thin geometry:
    //  - The search steps out 1, 2, 4, 8 ... pixels and then narrows the step past the edge down to the exact pixel by bisection. With
    //    the powers of two alone a pole that moves by a pixel would jump by 40 % in thickness.
    //  - A surface nearer than the tangent plane by the gap ends the object as well as one farther behind it (what is in front hides
    //    its extent there). Otherwise a branch beside or in front of another one has no edge on that side, and its estimate flips
    //    between "measured" and "none" as the two move.
    //  - The estimate is blended with last frame's at the position the picture moved from (on the same surface), in log space, which
    //    evens out the remaining one-pixel steps of the game's TAA jitter.
    // The search runs along four axes (x, y and both diagonals, each both ways): with the two screen axes alone a pole or rope at 45
    // degrees measured about 1.4 times its width and pulsed in thickness as the camera rolled past it. A diagonal step of one moves
    // sqrt(2) pixels, so its distances are scaled to pixels before the chord is formed and the thinnest axis gives the estimate.
    float thick;
    {
        float gapZ = SilhouetteDepthGap * zc;
        float dEdge[8];
        [unroll]
        for (int k = 0; k < 8; k++)
        {
            float2 dir = (k < 4) ? float2((k == 0) ? 1.0 : ((k == 1) ? -1.0 : 0.0), (k == 2) ? 1.0 : ((k == 3) ? -1.0 : 0.0))
                                 : float2((k == 4 || k == 7) ? 1.0 : -1.0, (k == 4 || k == 6) ? 1.0 : -1.0);
            dEdge[k] = 1e4;
            float lo = 0.0;                                    // last distance still on the object
            [unroll]
            for (int r = 0; r < 6; r++)
            {
                float dist = float(1 << r);
                if (r < SilhouetteSearchSteps && dEdge[k] > 1e3)
                {
                    float2 u = uvc + dir * dist * px;
                    float zt = dot(pc, n) / min(dot(ViewPos(u, 1.0), n), -1e-3);   // depth of the tangent plane there
                    float zs = GetLinearDepth(u);
                    if (zs > max(zt, zc) + gapZ || zs < min(zt, zc) - gapZ)
                        dEdge[k] = dist;
                    else
                        lo = dist;
                }
            }
            // Bisection between the last distance on the object and the first one past its edge, down to the first pixel past it
            // (the same measure as before, at every pixel instead of every power of two).
            [unroll]
            for (int b2 = 0; b2 < 4; b2++)
            {
                if (dEdge[k] < 1e3 && dEdge[k] - lo > 1.5)
                {
                    float mid = floor(0.5 * (lo + dEdge[k]));
                    float2 u = uvc + dir * mid * px;
                    float zt = dot(pc, n) / min(dot(ViewPos(u, 1.0), n), -1e-3);
                    float zs = GetLinearDepth(u);
                    if (zs > max(zt, zc) + gapZ || zs < min(zt, zc) - gapZ)
                        dEdge[k] = mid;
                    else
                        lo = mid;
                }
            }
        }
        float reach = float(int(1) << (clamp(SilhouetteSearchSteps, 1, 6) - 1));   // the last distance searched
        float cx = min(dEdge[0], reach) * min(dEdge[1], reach);
        float cy = min(dEdge[2], reach) * min(dEdge[3], reach);
        float cd = 2.0 * min(dEdge[4], reach) * min(dEdge[5], reach);              // diagonal steps are sqrt(2) pixels each
        float ce = 2.0 * min(dEdge[6], reach) * min(dEdge[7], reach);
        thick = 2.0 * sqrt(min(min(cx, cy), min(cd, ce))) * PixelAngle() * zc;

        // Last frame's estimate on the same surface (GeoPrev keeps the stored thickness in w).
        float4 flT = tex2Dlod(sFlow0, float4(uv, 0, 0));
        float2 uvT = uv - flT.xy * px;
        if (TemporalOn && all(uvT > 0.0) && all(uvT < 1.0))
        {
            float4 gT = tex2Dlod(sGeoPrev, float4(uvT, 0, 0));
            float normalMatch = smoothstep(0.8, 0.95, dot(n, OctDecode(gT.xy)));
            float wT = 0.7 * saturate(1.0 - RelDepth(gT.z, zc) / 0.05) * normalMatch;
            if (gT.z < SkyDepthThreshold && gT.w > 0.0 && wT > 0.0)
                thick = exp(lerp(log(max(thick, 1.0e-6)), log(max(gT.w, 1.0e-6)), wT));
        }
    }

    // Light this surface gives a ray that hits it (the GI only: with the GI off this pass only rebuilds the geometry the Shadow reads).
    float3 light = float3(0, 0, 0);
    float rawLum = 0.0;
    [branch]
    if (GIOn())
    {
        // Light this surface gives a ray that hits it, pre-filtered around the same pixel.
        float2 texel = px * (PickupBlurTexels * RC_DIV);
        static const float2 OFFS[5] = { float2(0, 0), float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
        float3 sumD = float3(0, 0, 0);
        [unroll]
        for (int t = 0; t < 5; t++)
            sumD += BackBufferWork(uvc + texel * OFFS[t]);
        float3 avg = sumD / 5.0;
        if (ConvertTonemapper && PickupAfterConversion && !SignalIsHDR())
            avg = ConvertTone(avg);   // rays pick up the converted image
        float3 display = pow(max(avg, 1e-4), PreFilterGamma);
        rawLum = dot(display, LUMA);

        // Lit-surface and emitter weighting. The surface weight is continuous in the luminance (a saturating curve, half
        // weight at the threshold), so a small change in shading from wind, the camera or a moving character can never flip
        // a pixel between 'source' and 'not a source' (that cliff made grass tips glow and their bases go dark).
        float surfaceWeight = rawLum / (rawLum + SurfaceBounceThreshold + 1.0e-4);
        float emitterRange = max(EmitterThreshold / EmitterSensitivity, 0.01);
        float emitterFactor = smoothstep(EmitterThreshold, EmitterThreshold + emitterRange * 0.5, rawLum);
        float weight = lerp(surfaceWeight, surfaceWeight * EmitterBoost, emitterFactor);
        // HDR Light Pickup: bright sources keep (part of) the range the SDR image squeezed out of them.
        if (HDRPickupBoost > 0.0)
            weight *= lerp(1.0, PickupExpansion(avg), HDRPickupBoost);
        light = ClampLuminance(display, MaxSampleLuminance) * weight;

        // Relit pickup. Where last frame's GI is known for this surface, the light it hands on is built from what this effect
        // knows instead of from the game's baked lighting: reflectance (the pixel's hue and its detail relative to the plane-local
        // average, so the slowly-changing baked lighting is divided out) times the light that reached the spot last frame (the
        // sources and bounces on screen, and the sky through the cascades' visibility). Emitters and bright, directly lit
        // surfaces keep the image: direct light is in the image but not in the GI. Relit Pickup Bias blends the two.
        if (RelitBias > 0.0 && zc < SkyDepthThreshold)
        {
            float4 flR = tex2Dlod(sFlow0, float4(uv, 0, 0));
            float2 uvR = uvc - flR.xy * px;
            if (all(uvR > 0.0) && all(uvR < 1.0))
            {
                float4 gpR = tex2Dlod(sTA, float4(uvR, 0, 0));
                float wR = saturate(1.0 - RelDepth(gpR.a, zc) / 0.1) * exp(-max(flR.z - 0.01, 0.0) * MotionRejection);
                if (wR > 1.0e-3 && !IsBad(gpR.rgb))
                {
                    float3 tint = display / max(rawLum, 1.0e-4);            // hue of the surface at unit luminance
                    float reflectance;
                    // Plane-local average of the image luminance (depth-weighted ring), to take the baked lighting out.
                    static const float2 RING[8] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                                                    float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(0.7071, -0.7071), float2(-0.7071, -0.7071) };
                    float lumC = tex2Dlod(sLuma, float4(uvc, 0, 0)).r;
                    float sumL = lumC;
                    float sumW = 1.0;
                    [unroll]
                    for (int q = 0; q < 8; q++)
                    {
                        float2 uq = clamp(uvc + RING[q] * (RelitDetailRadius * RC_DIV) * px, px, 1.0 - px);
                        float wq = exp(-RelDepth(GetLinearDepth(uq), zc) * 12.0);
                        sumL += tex2Dlod(sLuma, float4(uq, 0, 0)).r * wq;
                        sumW += wq;
                    }
                    float detail = lerp(1.0, clamp(lumC / max(sumL / sumW, 1.0e-3), 0.25, 2.5), RelitDetail);
                    reflectance = clamp(RelitReflectance * detail, 0.02, 1.0);

                    float3 E = Clean(tex2Dlod(sTALin, float4(uvR, 0, 0)).rgb);
                    tint = SurfaceChroma(display, rawLum, E, reflectance);   // the GI's own colour divided out (no compounding)
                    float3 relit = ClampLuminance(tint * reflectance * E, MaxSampleLuminance);

                    float keep = max(emitterFactor, smoothstep(0.25, 0.7, rawLum) * RelitKeepBright);
                    light = lerp(light, relit, RelitBias * (1.0 - keep) * wR);
                }
            }
        }
    }

    // (Multibounce is added where a ray of a longer cascade lands: see MultibounceLight.)
    if (zc >= SkyDepthThreshold)
        light = float3(0, 0, 0);   // sky is never a hit; keep it out of the filtered / mipped reads

    bool sky = zc >= SkyDepthThreshold;
    geoZ = float4(zc, 0, 0, 1);
    // Half-precision depth for the weight taps: sky as 4, other depths kept safely below the sky threshold after rounding.
    geoN = float4(OctEncode(n), sky ? 4.0 : min(zc, SkyDepthThreshold * 0.999), min(thick, 6.0e4));
    rad = float4(Clean(light), rawLum);
    thinOut = float4(sky ? 0.0 : thin, 0, 0, 1);
}

#if CRCGI_SECONDARY_DIVISOR > 0
// Pass: multibounce map at the secondary resolution (effect resolution / CRCGI_SECONDARY_DIVISOR).
float4 PS_MBMap(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn())
        discard;
    if (!Multibounce || MultibounceAmount <= 0.0)
        return float4(0, 0, 0, 0);
    float zc = GeoDepth(uv);
    if (zc >= SkyDepthThreshold)
        return float4(0, 0, 0, 0);
    float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 uvH = uv - fl.xy * ReShade::PixelSize;
    if (any(uvH <= 0.0) || any(uvH >= 1.0))
        return float4(0, 0, 0, 0);
    float zH = tex2Dlod(sTA, float4(uvH, 0, 0)).a;
    float w = saturate(1.0 - RelDepth(zH, zc) / 0.1);
    if (w <= 1.0e-4)
        return float4(0, 0, 0, 0);
    float conf = exp(-max(fl.z - 0.01, 0.0) * MotionRejection);
    float3 g = Clean(tex2Dlod(sTALin, float4(uvH, 0, 0)).rgb);   // last frame's accumulated GI, unblurred and unshaped
    return float4(g * (w * conf), w);
}
#endif

// ----------------------------------------------------------------------------
// Per-cascade temporal accumulation of the far cascades. A probe's value is the same quantity in every frame; the cell
// (direction) is kept and the four nearest probes at the position the picture moved from are blended bilinearly. History
// is trusted only where last frame's geometry at that position matches this probe's depth and normal. The merged result
// is what is stored, so the cascades below are merged against the accumulated one.
// ----------------------------------------------------------------------------

float4 FetchHistCell(int level, int2 texel)
{
    float4 uv4 = float4((float2(texel) + 0.5) / CASC_SIZE, 0, 0);
    if (level <= 1) return tex2Dlod(sHC1, uv4);
    if (level == 2) return tex2Dlod(sHC2, uv4);
    if (level == 3) return tex2Dlod(sHC3, uv4);
    if (level == 4) return tex2Dlod(sHC4, uv4);
    return tex2Dlod(sHC5, uv4);
}

// Reprojected history of a cascade texel and how far it can be trusted (0 = not at all). The 4 history probes, their weights and the
// trust come from the probe table; only the 4 history cells of this texel's direction are read here.
float CascadeHistory(int level, ProbeInfo p, out float4 h)
{
    h = float4(0, 0, 0, 1);
    float4 r = FetchPTR(level, p.probe);
    if (r.z <= 0.0)
        return 0.0;
    float4 w = FetchPTH(level, p.probe);
    int N = CascadeTile(level);
    int2 maxProbe = int2(RC_TEX_W / N - 1, RC_TEX_H / N - 1);
    int2 i0 = int2(r.xy);
    h = FetchHistCell(level, clamp(i0, int2(0, 0), maxProbe) * N + p.cell) * w.x
      + FetchHistCell(level, clamp(i0 + int2(1, 0), int2(0, 0), maxProbe) * N + p.cell) * w.y
      + FetchHistCell(level, clamp(i0 + int2(0, 1), int2(0, 0), maxProbe) * N + p.cell) * w.z
      + FetchHistCell(level, clamp(i0 + int2(1, 1), int2(0, 0), maxProbe) * N + p.cell) * w.w;
    if (IsBad(h.rgb))
        return 0.0;
    return r.z;
}

// Per-cascade temporal accumulation of the accumulated cascades (Far Cascades: Accumulate From). The farther the cascade, the
// more frames: Frames Accumulated x Growth ^ (steps past the start + 1), at most 64. New light (a rise much larger than the noise)
// is let through faster so a lamp switched on does not take a second to reach the far range.
float4 CascadeTemporal(int level, ProbeInfo p, float4 cur)
{
    if (!CascadeAccumulates(level))
        return cur;
    float4 h;
    float trust = CascadeHistory(level, p, h);
    if (trust <= 0.0)
        return cur;
    float frames = min(TemporalFrames * pow(max(FarAccumGrowth, 1.0), float(level - FarStartLevel() + 1)), 64.0);
    float lc = dot(cur.rgb, LUMA), lp = dot(h.rgb, LUMA);
    float rise = max(lc - lp, 0.0) / (abs(lc) + abs(lp) + 0.02);
    float guard = saturate(1.0 - rise / max(TemporalLightGuard * 4.0, 1.0e-3));
    float w = min(1.0 - 1.0 / max(frames, 1.0), 1.0 - 1.0 / 64.0) * trust * guard;
    return lerp(cur, h, w);
}

// Half-Rate Update: true when this probe skips tracing this frame and reuses its history (h). Checkerboard over the probes.
bool CascadeSkip(int level, ProbeInfo p, out float4 h)
{
    h = float4(0, 0, 0, 1);
    if (level < 2 || (CRCGI_OptimizationFlags & 1u) == 0u || !CascadeAccumulates(level) || ((p.probe.x + p.probe.y + framecount) % 2) == 0)
        return false;
    return CascadeHistory(level, p, h) > 0.5;
}

// ----------------------------------------------------------------------------
// Passes: cascades, far -> near
// ----------------------------------------------------------------------------

// One cascade below the top: trace the cell, hand the escaped share to the parent cascade, accumulate.
#define CRCGI_DEFINE_CASCADE(NAME, LEVEL, MERGE) \
float4 NAME(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target \
{ \
    if (!GIOn()) \
        discard; \
    ProbeInfo p = SetupProbe(LEVEL, uv); \
    if (!p.ok) \
        return float4(0, 0, 0, 1); \
    float4 hSkip; \
    if (CascadeSkip(LEVEL, p, hSkip)) \
        return hSkip; \
    float4 r = TraceCell(LEVEL, p); \
    float4 result = float4(r.rgb, 0.0); \
    if (r.a > 0.0) \
    { \
        float4 parent = float4(0, 0, 0, 1); \
        if (CascadeDebugLevel == 0) \
            parent = MERGE(LEVEL, p); \
        result += CarryParent(LEVEL, parent) * r.a; \
    } \
    return CascadeTemporal(LEVEL, p, result); \
}

// The top cascade: escaped rays have no parent, they add visibility only.
#define CRCGI_DEFINE_TOP_CASCADE(NAME, LEVEL) \
float4 NAME(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target \
{ \
    if (!GIOn()) \
        discard; \
    ProbeInfo p = SetupProbe(LEVEL, uv); \
    if (!p.ok) \
        return float4(0, 0, 0, 1); \
    float4 hSkip; \
    if (CascadeSkip(LEVEL, p, hSkip)) \
        return hSkip; \
    return CascadeTemporal(LEVEL, p, TraceCell(LEVEL, p)); \
}

#if CRCGI_CASCADES >= 6
CRCGI_DEFINE_TOP_CASCADE(PS_Cascade5, 5)
CRCGI_DEFINE_CASCADE(PS_Cascade4, 4, MergeParent_4)
CRCGI_DEFINE_CASCADE(PS_Cascade3, 3, MergeParent_3)
#elif CRCGI_CASCADES == 5
CRCGI_DEFINE_TOP_CASCADE(PS_Cascade4, 4)
CRCGI_DEFINE_CASCADE(PS_Cascade3, 3, MergeParent_3)
#else
CRCGI_DEFINE_TOP_CASCADE(PS_Cascade3, 3)
#endif
CRCGI_DEFINE_CASCADE(PS_Cascade2, 2, MergeParent_2)

CRCGI_DEFINE_CASCADE(PS_Cascade1, 1, MergeParent_1)

// Cascade 1 (level 0): the nearest cascade. Being the last cascade of the frame, it needs no history copy (the add-on swaps them).
float4 PS_Cascade0(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn())
        discard;
    ProbeInfo p = SetupProbe(0, uv);
    if (!p.ok)
        return float4(0, 0, 0, 1);
    float4 r = TraceCell(0, p);
    float4 result = float4(r.rgb, 0.0);
    if (r.a > 0.0)
    {
        float4 parent = float4(0, 0, 0, 1);
        if (CascadeDebugLevel == 0)
            parent = MergeParent_0(0, p);
        result += CarryParent(0, parent) * r.a;
    }
    return result;
}

// ----------------------------------------------------------------------------
// Gather: integrate cascade 0 for the texel's neighbourhood -> GI
// ----------------------------------------------------------------------------

float4 FetchCAny(int level, int2 texel)
{
    float4 uv4 = float4((float2(texel) + 0.5) / CASC_SIZE, 0, 0);
    if (level <= 0) return tex2Dlod(sC0, uv4);
    if (level == 1) return tex2Dlod(sC1, uv4);
    if (level == 2) return tex2Dlod(sC2, uv4);
    if (level == 3) return tex2Dlod(sC3, uv4);
    if (level == 4) return tex2Dlod(sC4, uv4);
    return tex2Dlod(sC5, uv4);
}

// Debug: what ONE cascade sees on its own interval (the cascades skip merging while this is on).
float4 DebugCascade(int level, float2 tc)
{
    int N = CascadeTile(level);
    float2 gp = (tc - 0.5 * float(N)) / float(N);
    int2 i0 = int2(floor(gp));
    float2 f = gp - float2(i0);
    int2 maxProbe = int2(RC_TEX_W / N - 1, RC_TEX_H / N - 1);
    int stride = max(N / 8, 1);

    float3 rad = float3(0, 0, 0);
    float vis = 0.0;
    float cnt = 0.0;
    [loop]
    for (int j = 0; j < 4; j++)
    {
        int2 o = int2(j % 2, j / 2);
        float2 bw = lerp(1.0 - f, f, float2(o));
        float wb = bw.x * bw.y;
        int2 idx = clamp(i0 + o, int2(0, 0), maxProbe);
        [loop]
        for (int y = 0; y < N; y += stride)
        {
            [loop]
            for (int x = 0; x < N; x += stride)
            {
                float4 v = FetchCAny(level, idx * N + int2(x, y));
                rad += v.rgb * wb;
                vis += v.a * wb;
                cnt += wb;
            }
        }
    }
    cnt = max(cnt, 1e-6);
    rad /= cnt;
    vis /= cnt;
    float cov = 1.0 - vis;
    float3 shown = (CascadeDebugMode == 0) ? rad : float3(cov, cov, cov) / max(DebugGain, 0.001);
    return float4(shown, vis);
}

// Log-average brightness of the surfaces in view, from a 16 x 9 grid of the pick-up buffer (alpha = display luminance).
// It is the reference of the Dark Area Threshold: 'dark' means dark compared to the rest of the screen.
float4 PS_LumStats(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn())
        discard;
    float sum = 0.0;
    float cnt = 0.0;
    [loop]
    for (int j = 0; j < 9; j++)
    {
        [loop]
        for (int i = 0; i < 16; i++)
        {
            float2 su = (float2(float(i), float(j)) + 0.5) / float2(16.0, 9.0);
            if (tex2Dlod(sGeoN, float4(su, 0, 0)).z < SkyDepthThreshold)
            {
                sum += log(tex2Dlod(sRad, float4(su, 0, 0)).a + 0.002);
                cnt += 1.0;
            }
        }
    }
    float l = (cnt > 0.5) ? exp(sum / cnt) - 0.002 : 0.1;
    return float4(max(l, 0.002), 0.0, 0.0, 1.0);
}

// Per cascade-0 probe: average of its cells, computed once per probe so the gather does not repeat it for every
// pixel and neighbouring probe.
void PS_ProbeAvg0(float4 pos : SV_Position, float2 uv : TexCoord, out float4 avgA : SV_Target0, out float4 avgB : SV_Target1)
{
    if (!GIOn())
        discard;
    int2 idx = clamp(int2(floor(uv * P0_SIZE)), int2(0, 0), int2(RC_P0_W - 1, RC_P0_H - 1));
    bool skyOn = ProcessSkyColor && DebugView != 2 && GBView() != 8;

    float3 nQ = float3(0, 0, -1);
    float3 T = float3(1, 0, 0);
    float3 B = float3(0, 1, 0);
    if (skyOn)
    {
        nQ = OctDecode(tex2Dlod(sGeoN, float4(FetchPTG(0, idx).xy, 0, 0)).xy);   // the probe's own normal
        BuildFrame(nQ, T, B);
    }

    float3 pr = float3(0, 0, 0);
    float pv = 0.0;     // transmittance
    float ps = 0.0;
    float3 psc = float3(0, 0, 0);
    bool mapOn = skyOn && SkyMapOn;
    float3 tint = tex2Dlod(sSkyA, float4(0.5, 0.5, 0, 0)).rgb;
    [unroll]
    for (int k = 0; k < CRCGI_BASE_TILE * CRCGI_BASE_TILE; k++)
    {
        int2 cell = int2(k % CRCGI_BASE_TILE, k / CRCGI_BASE_TILE);
        int2 tcell = idx * CRCGI_BASE_TILE + cell;
        float4 v = FetchC0(tcell);
        pr += v.rgb;
        pv += v.a;
        if (skyOn)
        {
            float3 Dk = DirFromXi((float2(cell) + 0.5) / float(CRCGI_BASE_TILE), nQ, T, B);
            float sw = v.a * SkyDirWeight(Dk);
            ps += sw;
            if (mapOn && sw > 0.0)
                psc += sw * SkyDirectionalTint(Dk, tint);   // the sky where this direction points
        }
    }
    float inv = 1.0 / float(CRCGI_BASE_TILE * CRCGI_BASE_TILE);
    avgA = float4(pr * inv, pv * inv);
    avgB = float4(ps * inv, psc * inv);
}

float4 PS_Gather(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn())
        discard;
    float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
    float3 n = OctDecode(g.xy);
    float depth = g.z;

    float fade = GetDistanceFade(depth);
    if (depth >= SkyDepthThreshold || fade <= 0.001)
        return float4(0, 0, 0, 1);

    float2 tc = uv * RC_SIZE;   // continuous texel coords
    if (CascadeDebugLevel > 0)
        return DebugCascade(CascadeDebugLevel - 1, tc);

    // Cascade-0 probes sit at tile*i + tile/2. Tent weights over a 2x2 (bilinear) or 4x4 probe
    // neighbourhood, always edge-aware.
    float2 gp = (tc - 0.5 * float(CRCGI_BASE_TILE)) / float(CRCGI_BASE_TILE);
    int2 i0 = int2(floor(gp));
    float2 f = gp - float2(i0);
    int2 maxProbe = int2(RC_TEX_W / CRCGI_BASE_TILE - 1, RC_TEX_H / CRCGI_BASE_TILE - 1);
    int span = (GatherSmoothing > 0.001) ? 4 : 2;
    int start = (span == 4) ? -1 : 0;
    float tentR = 1.0 + GatherSmoothing;
    float2 th = TanHalf();                         // once, not per probe tap (ProbeWeight)
    float foot = TexelSizeT(depth, th) * float(CRCGI_BASE_TILE);
    bool skyOn = ProcessSkyColor && DebugView != 2 && GBView() != 8;

    float3 rad = float3(0, 0, 0);
    float visBin = 0.0;
    float visSky = 0.0;
    float3 visSkyCol = float3(0, 0, 0);
    float ws = 0.0;

    [loop]
    for (int jy = 0; jy < 4; jy++)
    {
        if (jy >= span)
            break;
        [loop]
        for (int jx = 0; jx < 4; jx++)
        {
            if (jx >= span)
                break;

            int2 o = int2(start + jx, start + jy);
            float2 tent = saturate(1.0 - abs(float2(o) - f) / tentR);
            float wb = tent.x * tent.y;
            if (wb <= 0.0)
                continue;

            int2 idx = clamp(i0 + o, int2(0, 0), maxProbe);
            float4 tG = FetchPTG(0, idx);                                   // where the probe sits (probe table): uv, depth
            float4 gP = float4(tex2Dlod(sGeoN, float4(tG.xy, 0, 0)).xy, tG.z, 0.0);
            float w = wb * (ProbeWeight(n, depth, uv, gP, tG.xy, ProbeDepthSharpness, foot, th) + 1e-5);

            float2 puv = (float2(idx) + 0.5) / P0_SIZE;
            float4 pa = tex2Dlod(sP0A, float4(puv, 0, 0));
            rad += pa.rgb * w;
            visBin += pa.a * w;
            if (skyOn)
            {
                float4 pb = tex2Dlod(sP0B, float4(puv, 0, 0));
                visSky += pb.r * w;
                visSkyCol += pb.gba * w;
            }
            ws += w;
        }
    }
    ws = max(ws, 1e-12);
    rad /= ws;
    visBin /= ws;
    visSky /= ws;
    visSkyCol /= ws;

    // The gathered light stays physical here: the bounce shaping (saturation, colour filters, curve, dark area boost) is applied
    // after the denoise, to what is shown only. The temporal history and every feedback path (multibounce, relit pickup) read the
    // unshaped light, so a saturation boost can never compound from frame to frame.
    float3 gi = rad;

    // ---- sky ambient, gated by cascade visibility ----
    if (skyOn && SkyColorInfluence > 0.0)
    {
        float3 skyTint = tex2Dlod(sSkyA, float4(0.5, 0.5, 0, 0)).rgb;
        if (SkyMapOn && visSky > 1.0e-5)
            skyTint = Clean(visSkyCol / visSky);   // average sky colour over this pixel's open directions
        float sv = pow(max(saturate(visSky / max(SkyVisibilityNorm, 1e-4)), 1e-6), SkyOcclusionContrast);
        float edge = saturate(min(min(uv.x, uv.y), min(1.0 - uv.x, 1.0 - uv.y)) / max(SkyEdgeFade, 1e-4));
        gi += skyTint * SkyColorInfluence * sv * edge;
    }

    return float4(Finite(gi * fade), visBin);
}

// ----------------------------------------------------------------------------
// Denoise: separable and edge-aware, at the GI's own resolution. It reads the gathered GI directly
// (unless Temporal Accumulation is on), so this is the main smoothing of the raw GI.
// ----------------------------------------------------------------------------

// Weight of a denoise tap at 'su' for the centre texel (P, N, z). 'foot' = max(TexelSize(z) * 1.5, 1e-6)
// and 'th' = TanHalf() are per-pixel constants passed in by the caller.
float DenoiseTapWeight(float3 P, float3 N, float z, float foot, float2 th, float2 su)
{
    float4 gS = tex2Dlod(sGeoN, float4(su, 0, 0));
    if (gS.z >= SkyDepthThreshold)   // sky tap: depth term is 0
        return 0.0;

    float depthTerm;
    if (DenoiseDepthMode == 0)
    {
        float d = dot(ViewPosT(su, gS.z, th) - P, N) / foot;
        depthTerm = exp(-d * d * DenoiseDepthSharpness);
    }
    else if (DenoiseDepthMode == 1)
        depthTerm = exp(-RelDepth(gS.z, z) * 24.0 * DenoiseDepthSharpness);
    else
        depthTerm = exp(-abs(gS.z - z) * 64.0 * DenoiseDepthSharpness);

    return depthTerm * PowN(saturate(dot(N, OctDecode(gS.xy)) * 0.75 + 0.25), DenoiseNormalPower);
}

// The edge stop sees colour as well as brightness (YCoCg difference, chroma at half weight), so a red bounce next to a green one
// of the same brightness is not blended. The noise margin is the same: 4 sigma of the pixel's own luminance noise.
float DenoiseColorWeight(float3 tap, float3 ctr, float sigma)
{
    float dY = abs(dot(tap, LUMA) - dot(ctr, LUMA));
    float dC = abs(0.5 * ((tap.r - tap.b) - (ctr.r - ctr.b)))
             + abs(0.25 * ((2.0 * tap.g - tap.r - tap.b) - (2.0 * ctr.g - ctr.r - ctr.b)));
    float denom = (4.0 * sigma + 0.05 * dot(ctr, LUMA) + 1.0e-3) * DenoiseBlurStrength;
    return lerp(1.0, exp(-(dY + 0.5 * dC) / denom), saturate(DenoiseVarianceGuide));
}

// Luminance edge stop of a tap: steep where the neighbourhood is clean, relaxed where it is noisy (SVGF).
float DenoiseLumWeight(float lTap, float lCenter, float sigma)
{
    float denom = (4.0 * sigma + 0.05 * lCenter + 1.0e-3) * DenoiseBlurStrength;
    return lerp(1.0, exp(-abs(lTap - lCenter) / denom), saturate(DenoiseVarianceGuide));
}

void PS_TemporalRaw(float4 pos : SV_Position, float2 uv : TexCoord,
                    out float4 ta : SV_Target0, out float4 mom : SV_Target1, out float4 ageOut : SV_Target2)
{
    if (!GIOn())
        discard;
    float4 raw = tex2Dlod(sRaw, float4(uv, 0, 0));
    float z = tex2Dlod(sGeoN, float4(uv, 0, 0)).z;
    float3 cur = Finite(raw.rgb);
    float lc = dot(cur, LUMA);
    ta = float4(cur, z);
    mom = float4(lc, lc * lc, 0, 1);
    ageOut = float4(0, 0, 0, 1);
    if (z >= SkyDepthThreshold)
        return;

    // 3 x 3 neighbourhood of the raw luminance: mean and spread.
    float2 tpx = 1.0 / RC_SIZE;
    float m1 = lc, m2 = lc * lc;
    [unroll]
    for (int k = 0; k < 8; k++)
    {
        float2 o = float2((k < 3) ? float(k - 1) : ((k < 5) ? ((k == 3) ? -1.0 : 1.0) : float(k - 6)),
                          (k < 3) ? -1.0 : ((k < 5) ? 0.0 : 1.0));
        float l = dot(Finite(tex2Dlod(sRaw, float4(uv + o * tpx, 0, 0)).rgb), LUMA);
        m1 += l;  m2 += l * l;
    }
    float nbMean = m1 / 9.0;
    float nbSigma = sqrt(max(m2 / 9.0 - nbMean * nbMean, 0.0));
    cur *= min(1.0, (nbMean + 3.0 * nbSigma + 0.01) / max(lc, 1.0e-4));   // firefly clamp before anything is accumulated
    lc = dot(cur, LUMA);
    ta = float4(cur, z);
    mom = float4(lc, lc * lc, 0, 1);
    if (!TemporalOn)
        return;

    ageOut = float4(1, 0, 0, 1);
    float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 uvH = uv - fl.xy * ReShade::PixelSize;
    if (any(uvH < 0.0) || any(uvH >= 1.0))
        return;

    float3 nCur = OctDecode(tex2Dlod(sGeoN, float4(uv, 0, 0)).xy);
    float guard = max(TemporalDepthGuard, 1e-3);
    float2 gp = uvH * RC_SIZE - 0.5;
    int2 i0 = int2(floor(gp));
    float2 f = gp - float2(i0);
    float3 hSum = float3(0, 0, 0);
    float2 mSum = float2(0, 0);
    float ageSum = 0.0;
    float agree = 0.0;
    [unroll]
    for (int j = 0; j < 4; j++)
    {
        int2 o = int2(j % 2, j / 2);
        float2 tuv = (float2(clamp(i0 + o, int2(0, 0), RC_MAX_TEXEL)) + 0.5) / RC_SIZE;
        float4 h4 = tex2Dlod(sHist, float4(tuv, 0, 0));
        float2 bw = lerp(1.0 - f, f, float2(o));
        float wj = bw.x * bw.y * saturate(1.0 - RelDepth(h4.a, z) / guard)
                 * saturate((dot(OctDecode(tex2Dlod(sGeoPrev, float4(tuv, 0, 0)).xy), nCur) - 0.6) / 0.3);
        if (!IsBad(h4.rgb))
        {
            hSum += h4.rgb * wj;
            mSum += tex2Dlod(sMomPrev, float4(tuv, 0, 0)).rg * wj;
            ageSum += tex2Dlod(sAgePrev, float4(tuv, 0, 0)).r * wj;
            agree += wj;
        }
    }
    if (agree <= 1.0e-4)
        return;
    float3 h = hSum / agree;
    float2 hMom = mSum / agree;
    const float full = max(TemporalFrames, 1.0);
    const float ageH = clamp(ageSum / agree, 0.0, full);
    float conf = exp(-max(fl.z - 0.01, 0.0) * MotionRejection);

    float lp = dot(h, LUMA);
    // Noise of this pixel: from the accumulated moments once they exist, from the neighbourhood while the pixel is young.
    float varMom = max(hMom.y - hMom.x * hMom.x, 0.0);
    float varH = lerp(nbSigma * nbSigma, varMom, saturate((ageH - 1.0) / 3.0));
    float dz = 2.5 * sqrt(varH);                       // differences inside the pixel's own noise are not a light change
    float lsum = abs(lc) + abs(lp) + 0.02;
    float rise = max(lc - lp - dz, 0.0) / lsum;        // new light: the history is stale
    float drop = max(lp - lc - dz, 0.0) / lsum;        // light gone: missing data (rays that reached nothing) or a real occluder
    float escaped = raw.a;                             // the cascades' transmittance here
    float tol = max(TemporalLightGuard, 1e-3);
    float lightOk = saturate(1.0 - rise / tol) * saturate(1.0 - drop / (tol * (1.0 + 3.0 * escaped)));
    // A change of colour at the same brightness (a coloured light switched on, a surface changing hue) is a light change too.
    float2 chC = float2(0.5 * (cur.r - cur.b), 0.25 * (2.0 * cur.g - cur.r - cur.b));
    float2 chH = float2(0.5 * (h.r - h.b), 0.25 * (2.0 * h.g - h.r - h.b));
    float chromaStep = max(abs(chC.x - chH.x) + abs(chC.y - chH.y) - 1.5 * sqrt(varH), 0.0) / lsum;
    lightOk *= saturate(1.0 - chromaStep / (2.0 * tol));
    float continuity = saturate(agree) * lightOk;
    float kClamp = lerp(1.25, 8.0, conf);
    float lpC = clamp(lp, nbMean - kClamp * nbSigma - 0.002, nbMean + kClamp * nbSigma + 0.002);
    h *= (lp > 1.0e-4) ? lpC / lp : 1.0;
    float trust = lerp(0.5, 1.0, conf) * continuity;
    float w = (1.0 - 1.0 / min(ageH + 1.0, full)) * trust;
    float a = min(ageH * smoothstep(0.1, 0.4, continuity) + 1.0, full);
    ta = float4(lerp(cur, h, w), z);
    mom = float4(lerp(float2(lc, lc * lc), hMom, w), 0, 1);
    ageOut = float4(a, 0, 0, 1);
}

// ============================================================================
// Spatial denoise: variance-guided a-trous filter (SVGF, Schied et al. 2017), up to 5 passes at the effect resolution, run on the
// temporally accumulated light. 5 x 5 B-spline taps with the spacing doubling every pass (reach about +-30 texels at 4 passes, +-46 at
// 5). Edge stops: surface plane, normal, and colour weighted by the pixel's own noise (sqrt of variance, from the moments), so settled
// pixels stay sharp and noisy ones blur widely. Variance travels in alpha.
float4 AtrousCore(float2 uv, sampler2D src, int iter)
{
    if (!GIOn())
        discard;
    float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
    float z = g.z;
    float4 c4 = tex2Dlod(src, float4(uv, 0, 0));
    float3 c = c4.rgb;
    float var = c4.a;
    float2 tpx = 1.0 / RC_SIZE;
    if (iter == 0 && z < SkyDepthThreshold)
    {
        float2 m = tex2Dlod(sMom, float4(uv, 0, 0)).rg;
        float ageA = max(tex2Dlod(sAge, float4(uv, 0, 0)).r, 1.0);
        float lc0 = dot(c, LUMA);
        float vF = max(m.y - m.x * m.x, 0.0);
        if (ageA < 3.0)
        {
            // Young pixel: its moments are not yet meaningful, the 3 x 3 spread stands in.
            float s1 = lc0, s2 = lc0 * lc0;
            [unroll]
            for (int k = 0; k < 8; k++)
            {
                float2 o = float2((k < 3) ? float(k - 1) : ((k < 5) ? ((k == 3) ? -1.0 : 1.0) : float(k - 6)),
                                  (k < 3) ? -1.0 : ((k < 5) ? 0.0 : 1.0));
                float l = dot(tex2Dlod(sTA, float4(uv + o * tpx, 0, 0)).rgb, LUMA);
                s1 += l;  s2 += l * l;
            }
            float mu = s1 / 9.0;
            float vS = max(s2 / 9.0 - mu * mu, 0.0);
            vF = lerp(vS, vF, saturate((ageA - 1.0) / 2.0));
        }
        var = vF / min(ageA, 12.0);   // variance of the accumulated mean
    }
    if (z >= SkyDepthThreshold || iter >= DenoiseIterations)
        return float4(c, var);

    static const float KERN[3] = { 0.375, 0.25, 0.0625 };   // B3 spline: centre, +-1, +-2
    float sigma = sqrt(max(var, 0.0));
    float3 P = ViewPos(uv, z);
    float3 N = OctDecode(g.xy);
    float2 th = TanHalf();
    float tapFoot = max(TexelSize(z) * 1.5, 1e-6);
    float kernelShrink = 1.0 / (1.0 + z * DenoiseDepthScale);
    float stride = max(DenoiseStep * exp2(float(iter)) * kernelShrink, 0.35);

    float3 sum = c * (KERN[0] * KERN[0]);
    float wsum = KERN[0] * KERN[0];
    float vsum = wsum * wsum * var;
    [unroll]
    for (int dy = -2; dy <= 2; dy++)
    {
        [unroll]
        for (int dx = -2; dx <= 2; dx++)
        {
            if (dx == 0 && dy == 0)
                continue;
            float2 su = uv + float2(dx, dy) * stride * tpx;
            float4 t4 = tex2Dlod(src, float4(su, 0, 0));
            float k = KERN[abs(dx)] * KERN[abs(dy)];
            float wg = k * DenoiseTapWeight(P, N, z, tapFoot, th, su);
            float w = wg * DenoiseColorWeight(t4.rgb, c, sigma);
            float vq = (iter == 0) ? var : t4.a;
            sum += t4.rgb * w;
            wsum += w;
            vsum += w * w * vq;

        }
    }
    float inv = 1.0 / max(wsum, 1e-6);
    return float4(sum * inv, vsum * inv * inv);
}

// Bounce shaping, on what is shown only (after the denoise): Bounce Saturation, the colour filters, the Bounce Contrast Curve and the
// Dark Area Boost. None of it reaches the history or the multibounce, so none of it can compound between frames.
float3 ShapeGI(float3 gi, float2 uv)
{
    float3 s = BoostSaturation(gi, SaturationBoost);
    s = ApplyColorFilters(s);
    s = ApplyBounceCurve(s);
    if (DarkAreaBoost > 0.0)
    {
        // Extra GI on surfaces that are dark compared with the screen average.
        float rel = tex2Dlod(sRad, float4(uv, 0, 0)).a / max(tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x, 1.0e-3);
        s *= 1.0 + DarkAreaBoost * (1.0 - smoothstep(DarkAreaThreshold, DarkAreaThreshold * 2.0, rel));
    }
    return s;
}

void PS_Atrous0(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, sTALin, 0); }
void PS_Atrous1(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, sDenTmp, 1); }
void PS_Atrous2(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, sDenTmp2, 2); }
void PS_Atrous3(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, sDenTmp, 3); }

// Shape the final GI (the last a-trous pass, when five are requested, runs here). Alpha: the image's luminance, for the upsample.
float4 PS_Atrous4(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn())
        discard;
    float3 gi;
    [branch]
    if (DenoiseIterations == 0)
        gi = tex2Dlod(sTA, float4(uv, 0, 0)).rgb;
    else if (DenoiseIterations >= 5)
    {
        float4 filtered = AtrousCore(uv, sDenTmp2, 4);
        gi = filtered.rgb;
    }
    else if ((DenoiseIterations & 1) != 0)
        gi = tex2Dlod(sDenTmp, float4(uv, 0, 0)).rgb;
    else
        gi = tex2Dlod(sDenTmp2, float4(uv, 0, 0)).rgb;
    return float4(ShapeGI(gi, uv), tex2Dlod(sLuma, float4(uv, 0, 0)).r);
}




// ----------------------------------------------------------------------------
// Pass: full-resolution geometry. The upsample and the Shadow work per screen pixel, and their weights need the normal of that very
// pixel: a robust 3 x 3 plane fit (the same fit as everywhere, edges ignored), instead of the 4-tap rebuild each
// of them made for itself. The same 8 taps (plus 4 at 2 pixels) find thin features at full resolution: a pixel in front of both sides
// along one of four axes 1 pixel away, or along x or y 2 pixels away, by 0.3 % of its depth or more (fully thin at 0.9 %). A thin pixel's normal turns
// towards the camera, as in the Prep pass (a rebuilt normal is noise there).
// ----------------------------------------------------------------------------
#if CRCGI_EDGE_AA
// Silhouette test for the edge anti-aliasing, in inverse depth (linear across the screen on any plane): the step from this pixel to
// its neighbour must be a depth step of more than the threshold (relative) and more than twice the slope on either side of it, so a
// slanted floor or wall, however steep, never counts. The sky counts as infinitely far.
float EdgeAAThreshold() { return lerp(0.03, 0.01, EdgeAAQuality); }
float EdgeW(float z) { return (z < SkyDepthThreshold) ? 1.0 / max(z, 1e-6) : 0.0; }
float EdgeStep(float zIn, float zP, float zN, float zNN)   // zIn = the pixel on this side, zP = this pixel, zN / zNN = across the edge
{
    float wIn = EdgeW(zIn), wP = EdgeW(zP), wN = EdgeW(zN), wNN = EdgeW(zNN);
    float jump = abs(wN - wP);
    float slope = max(abs(wP - wIn), abs(wNN - wN));
    return (jump > EdgeAAThreshold() * max(wN, wP) && jump > 2.0 * slope) ? 1.0 : 0.0;
}
#endif

void PS_GeoFull(float4 pos : SV_Position, float2 uv : TexCoord, out float4 geo : SV_Target0
#if CRCGI_EDGE_AA
                , out float4 edges : SV_Target1
#endif
                )
{
#if CRCGI_EDGE_AA
    edges = float4(0, 0, 0, 0);
    if (!GeometryOn() && !EdgeAA)
        discard;                                   // read by the GI, the Shadow and the edge anti-aliasing only
#else
    if (!GeometryOn())
        discard;
#endif
    float z = GetLinearDepth(uv);
#if CRCGI_EDGE_AA
    edges = float4(0, 0, 0, 0);
#endif
    if (z >= SkyDepthThreshold)
    {
        geo = float4(0.5, 0.5, 0.0, 1.0);
#if CRCGI_EDGE_AA
        // Sky: an edge wherever the neighbour to the left or above is not sky.
        edges.r = (GetLinearDepth(uv - float2(ReShade::PixelSize.x, 0)) < SkyDepthThreshold) ? 1.0 : 0.0;
        edges.g = (GetLinearDepth(uv - float2(0, ReShade::PixelSize.y)) < SkyDepthThreshold) ? 1.0 : 0.0;
#endif
        return;
    }
    z = max(z, 1e-4);
    float dz[25];
    ReconNormalTaps(uv, z, 1, 1.0, dz);              // the 8 neighbours, shared by the fit and the 1-pixel thin test
    float3 n;
    {
        bool edge;
        n = ReconNormalFromTaps(uv, z, tan(SilhouetteAngle * (RC_PI / 180.0)), 1, 1.0, dz, edge);
    }
    // 1 pixel: the opposite neighbours along x, y and the two diagonals (the fit's own taps); 2 pixels: along x and y (4 more taps).
    float ext = 0.0;
    float2 pr[4] = { float2(dz[13], dz[11]), float2(dz[17], dz[7]), float2(dz[18], dz[6]), float2(dz[8], dz[16]) };
    float2 far2[2];                                  // 2 pixels away: (+x, -x) and (+y, -y), relative to z
    [unroll]
    for (int q = 0; q < 4; q++)
    {
        if (pr[q].x > 0.0 && pr[q].y > 0.0)
            ext = max(ext, min(pr[q].x, pr[q].y));
        if (q < 2)
        {
            float2 o = ((q == 0) ? float2(2, 0) : float2(0, 2)) * ReShade::PixelSize;
            float da = GetLinearDepth(uv + o) - z;
            float db = GetLinearDepth(uv - o) - z;
            far2[q] = float2(da, db);
            if (da > 0.0 && db > 0.0)
                ext = max(ext, min(da, db));
        }
    }
    float thin = saturate((ext / z - 0.003) / 0.006);
    if (SmoothNormals)
        n = SmoothRebuiltNormal(uv, ViewPos(uv, z), n);
    n = normalize(lerp(n, -normalize(ViewPos(uv, z)), thin));
    geo = float4(OctEncode(n) * 0.5 + 0.5, thin, 1.0);
#if CRCGI_EDGE_AA
    // Left edge: right neighbour | this | left | 2 left. Top edge: below | this | above | 2 above (all taps already read).
    edges.r = EdgeStep(z + dz[13], z, z + dz[11], z + far2[0].y);
    edges.g = EdgeStep(z + dz[17], z, z + dz[7], z + far2[1].y);
#endif
}

// ----------------------------------------------------------------------------
// Upsample to full resolution: each pixel takes light from the low-res texels on its own surface.
// The receiver normal comes from the tap closest in depth; a thin feature matching none of the
// taps takes that tap's value instead of a blend of other surfaces.
// ----------------------------------------------------------------------------

// Also returns, with the same weights, the local surface brightness (lumW, the cascade-resolution box average of the image, for
// Surface Albedo Response; Den.a carries it, so one fetch serves both).
float3 UpsampleGI(float2 uv, float z, out float lumW)
{
    lumW = 0.5;
    if (!GIOn())
        return float3(0, 0, 0);                    // GI off: its buffers are not written
    if (UpsampleMode == 2)
    {
        float4 d = tex2Dlod(sDenLin, float4(uv, 0, 0));
        lumW = d.a;
        return d.rgb;
    }

    float2 h = uv * RC_SIZE - 0.5;
    int2 i0 = int2(floor(h));
    float2 f = h - float2(i0);

    float4 gt[4];
    float2 tuv[4];
    float bestDz = 1e9;
    int best = 0;
    float2 bestN = float2(0, 0);
    [unroll]
    for (int j = 0; j < 4; j++)
    {
        int2 idx = clamp(i0 + int2(j % 2, j / 2), int2(0, 0), RC_MAX_TEXEL);
        tuv[j] = (float2(idx) + 0.5) / RC_SIZE;
        gt[j] = tex2Dlod(sGeoN, float4(tuv[j], 0, 0));
        float dz = abs(gt[j].z - z);
        if (dz < bestDz)
        {
            bestDz = dz;
            best = j;
            bestN = gt[j].xy;
        }
    }

    // The receiver normal is the full-resolution normal of this very pixel (GeoFull: a robust 3 x 3 fit, or the game's), not the
    // normal of the nearest low-res texel, so the plane test follows the real surface at edges.
    float3 N = GeoFullAt(uv).xyz;
    float2 th = TanHalf();
    float3 P = ViewPosT(uv, z, th);
    float foot = max(TexelSize(z), 1e-6);
    float4 acc = float4(0, 0, 0, 0);
    float4 nearest = float4(0, 0, 0, 0);
    float ws = 0.0;
    [unroll]
    for (int k = 0; k < 4; k++)
    {
        float2 bw = lerp(1.0 - f, f, float2(k % 2, k / 2));
        float depthTerm;
        if (UpsampleMode == 0)
        {
            float d = dot(ViewPosT(tuv[k], gt[k].z, th) - P, N) / foot;
            depthTerm = exp(-d * d * UpsampleDepthSharpness);
        }
        else
            depthTerm = exp(-RelDepth(gt[k].z, z) * 24.0 * UpsampleDepthSharpness);
        if (gt[k].z >= SkyDepthThreshold)
            depthTerm = 0.0;
        float w = bw.x * bw.y * depthTerm * PowN(saturate(dot(N, OctDecode(gt[k].xy)) * 0.75 + 0.25), UpsampleNormalPower);
        float4 v = tex2Dlod(sDen, float4(tuv[k], 0, 0));
        acc += v * w;
        ws += w;
        if (k == best)
            nearest = v;
    }
    float4 res = (ws > 1e-4) ? acc / ws : nearest;
    lumW = res.a;
    return res.rgb;
}

// ----------------------------------------------------------------------------
// Contact march of the Shadow: the shortest interval, one probe per contact texel (CRCGI_CONTACT_DIVISOR; by default half the screen
// resolution, a quarter of the full-resolution cost). The probe sits on the full-resolution pixel nearest the texel centre.
// Eight cosine-distributed directions (two rotations of the cascade-0 layout) march 6 steps (spread evenly over Shadow Contact Range) against the full-resolution depth,
// then 6 steps that grow geometrically over Shadow Far Range (against each surface's measured thickness, see CONTACT_FAR_STEPS);
// T = prod(1 - occupancy) per ray, as every cascade carries its visibility, averaged over the rays. The resolve upsamples the result
// on depth (each pixel takes the contact texels on its own surface).
// Sources of grain and what is done about them:
//  - The depth is read at pixel centres. The depth sampler filters, so a tap between pixels at a silhouette would return an in-between
//    depth that blocks rays where nothing is.
//  - The hemisphere follows the cascade-resolution normal (depth-weighted between the 4 nearest texels): the per-pixel normal of thin
//    or noisy geometry flips from pixel to pixel and would take every ray direction with it.
//  - Occupancy ramps in over the depth the ray itself covers in one step (at least 0.75 pixel): with a fixed ramp, a step that jumps
//    further in depth than the ramp turns the decision into a coin flip between neighbouring pixels.
//  - Thin features in front of their background (grass, foliage, wires) take no contact shadow at all: their own depth march is
//    per-pixel noise. They are found on three scales (1 and 2 pixels in the full-resolution geometry, 4 pixels here) and by the depth
//    selection of the cascades (Thin).
//  - Thin features cast no contact shadow either: a step that lands on a thin pixel does not occlude. A twig or a wire in front of a
//    wall covers a pixel in one frame and misses it in the next, so the shadow it would cast flickers along the whole wall behind it.
//  - What is left (the game's TAA jitter moves every depth by a fraction of a pixel) is averaged over about five frames: the march is
//    blended with last frame's result where the picture moved from, if that belonged to the same depth (2 %).
// ----------------------------------------------------------------------------

bool ContactOn() { return ShadowOn(); }

static const int CONTACT_STEPS = 6;   // steps per contact ray, spread evenly over Shadow Contact Range
static const int CONTACT_FAR_STEPS = 6;   // steps of the far segment, growing geometrically over Shadow Far Range


float DepthAtPixel(float2 u)
{
    float2 sz = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    return GetLinearDepth((floor(u * sz) + 0.5) / sz);
}

// Normal of the cascades at a full-resolution pixel: the 4 nearest texels, weighted bilinearly and by how well their depth matches.
float3 CascadeNormalAt(float2 uv, float z)
{
    float2 h = uv * RC_SIZE - 0.5;
    int2 i0 = int2(floor(h));
    float2 f = h - float2(i0);
    float3 n = float3(0, 0, 0);
    [unroll]
    for (int k = 0; k < 4; k++)
    {
        int2 idx = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), RC_MAX_TEXEL);
        float4 g = tex2Dlod(sGeoN, float4((float2(idx) + 0.5) / RC_SIZE, 0, 0));
        float2 bw = lerp(1.0 - f, f, float2(k % 2, k / 2));
        n += OctDecode(g.xy) * (bw.x * bw.y * exp(-RelDepth(g.z, z) * 24.0) + 1.0e-6);
    }
    return normalize(n);
}

// The surface a far step of the contact march lands on: x = its depth, y = the thickness behind it. CRCGI_CONTACT_HIZ: the nearest
// surface of the step's whole footprint from the depth pyramid (built for the cascades anyway), so a step that skips pixels cannot
// jump over an occluder between two steps. Otherwise the pixel the step lands on.
float2 ContactFarSurface(float2 uvS, float gapPx)
{
    float4 g = tex2Dlod(sGeoN, float4(uvS, 0, 0));
#if CRCGI_CONTACT_HIZ
    int lodp = int(clamp(floor(log2(max(gapPx / RC_DIV, 1.0))), 1.0, 3.0));
    float zS = PyrMinMax(lodp, uvS).x;
    if (zS <= 0.0)
        zS = DepthAtPixel(uvS);
#else
    float zS = DepthAtPixel(uvS);
#endif
    float thick = min(g.w * ThinObjectScale, ObjectThickness * zS);   // the measured thickness, capped as the GI's hits are
    return float2(zS, thick);
}

// Shadow Penumbra: how far the Shadow's blur reaches for an occluder found blockerPx pixels away, in multiples of its own reach
// (1 to 4). As the multibounce's penumbra of a ray: the band an occluder shades is about its distance x the angular spacing of the
// sampled directions (taken as 0.5 radian) x sqrt(2 pi) wide; the blur's outer taps are spanTexels from the middle at reach 1.
float ContactPenumbraScale(float blockerPx, float spanTexels)
{
    float widthTexels = blockerPx / CT_PX * 0.5 * 2.5066283 * ShadowPenumbra;
    return clamp(0.5 * widthTexels / max(spanTexels, 1.0e-3), 1.0, 4.0);
}

// ----------------------------------------------------------------------------
// Visibility bitmask (Shadow Method 1 and 2), in the manner of VBAO (screen-space visibility bitmasks): S slices through the pixel,
// each read both ways over Bitmask Radius. Seen from the pixel, every depth sample covers the angles from its front face to its back
// face (the front pushed back along the view ray by the thickness measured behind that surface, x Bitmask Thickness Scale), as bits of
// a 32-sector mask of the slice's half-circle around the normal; the visibility is the share of sectors left clear. The measured back
// face is what VBAO lacks (one constant thickness for every object): a thin pole or a leaf blocks only the angles it covers, a wall
// blocks everything behind it. Also returns the distance (pixels) of what the occluded sectors were found at, for Shadow Penumbra.
// ----------------------------------------------------------------------------

// The sectors from a to b (0..1 across the half-circle, a <= b) as bits of 32.
uint ContactSectorBits(float a, float b)
{
    if (a >= 1.0 || b <= a)
        return 0u;
    // Rounded to whole sectors: a sample grazing the horizon (flat ground, depth noise) covers less than one and marks none.
    uint start = min(uint(a * 32.0 + 0.5), 31u);
    uint end = min(uint(b * 32.0 + 0.5), 32u);
    if (end <= start)
        return 0u;
    uint count = end - start;
    return (0xFFFFFFFFu >> (32u - count)) << start;
}

// acos to about 1e-4 radian (a cubic in sqrt(1 - |x|)), far cheaper than the exact one: the sectors are 5.6 degrees wide.
float ContactFastAcos(float x)
{
    float a = abs(x);
    float r = sqrt(max(1.0 - a, 0.0)) * (1.5707288 + a * (-0.2121144 + a * (0.0742610 - 0.0187293 * a)));
    return (x >= 0.0) ? r : RC_PI - r;
}

uint ContactBitCount(uint v)
{
    v = v - ((v >> 1u) & 0x55555555u);
    v = (v & 0x33333333u) + ((v >> 2u) & 0x33333333u);
    return (((v + (v >> 4u)) & 0x0F0F0F0Fu) * 0x01010101u) >> 24u;
}

float ContactBitmask(float2 uv, float z, float3 n, float2 pix, out float blockerPx)
{
    blockerPx = 0.0;
    float2 th = TanHalf();                      // once per pixel: ViewPos and PixelAngle would each take it again, per sample
    float3 P0 = ViewPosT(uv, z, th);
    float3 V = normalize(-P0);
    float pxView = z * PixelAngleT(th);
    float3 P = P0 + n * (ContactBiasTexels * RC_DIV * pxView * 0.5 + 0.25 * pxView);   // off the surface (Shadow Contact Depth Bias)
    int slices = clamp(BitmaskSlices, 1, 4);
    int steps = clamp(BitmaskSteps, 2, 16);
    float radiusPx = max(BitmaskRadiusTexels * RC_DIV, 1.0);
    // Occluders count only within twice the radius in view space (measured on a camera-facing surface at this depth): at grazing
    // angles the screen radius spans a long way of ground, which would otherwise shade from far off and flicker.
    float maxDist2 = (2.0 * radiusPx * pxView) * (2.0 * radiusPx * pxView);
    // The tangent-plane margin (sine of the angle a sample must stand above it): about one sector facing the camera, up to about 17
    // degrees at grazing view, where the normal from the depth buffer is least reliable.
    float planeMargin = lerp(0.3, 0.1, saturate(dot(n, V) * 4.0));
    // The slices turn by the golden ratio every frame and by interleaved gradient noise from pixel to pixel; the steps move along too.
    float frame = TemporalOn ? float(framecount % 64) : 0.0;
    float ign = frac(52.9829189 * frac(dot(pix + 5.588238 * frame, float2(0.06711056, 0.00583715))));
    float turn = frac(ign + frame * 0.7548776662);
    float jitter = TemporalOn ? frac(ign * 7.0 + frame * 0.569840291) : 0.5;
    float vis = 0.0, bSum = 0.0, bBits = 0.0;
    [loop]
    for (int s = 0; s < slices; s++)
    {
        float phi = (float(s) + turn) * RC_PI / float(slices);
        float2 dir = float2(cos(phi), sin(phi));
        float3 dir3 = normalize(ViewPosT(uv + dir * ReShade::PixelSize, z, th) - P0);   // the slice's direction in view space
        float3 axis = normalize(cross(dir3, V));
        float3 nP = n - axis * dot(n, axis);                                         // the normal projected into the slice
        float nLen = max(length(nP), 1.0e-5);
        float3 orthoN = normalize(dir3 - dot(dir3, V) * V);                         // the slice's in-plane axis across V
        float nAng = (dot(orthoN, nP) >= 0.0 ? 1.0 : -1.0) * acos(clamp(dot(nP, V) / nLen, -1.0, 1.0));
        uint occluded = 0u;
        [unroll]
        for (int side = -1; side <= 1; side += 2)
        {
            [loop]
            for (int i = 0; i < steps; i++)
            {
                float travel = 1.0 + radiusPx * pow((float(i) + jitter) / float(steps), BitmaskStepPower);
                float2 uvS = uv + float(side) * dir * travel * ReShade::PixelSize;
                if (any(uvS < 0.0) || any(uvS >= 1.0))
                    break;
                float zS = DepthAtPixel(uvS);
                if (zS >= SkyDepthThreshold)
                    continue;
                float4 g = tex2Dlod(sGeoN, float4(uvS, 0, 0));
                float thick = min(g.w * ThinObjectScale, ObjectThickness * zS) * BitmaskThickness;
                float3 S = ViewPosT(uvS, zS, th);
                float3 dF = S - P;
                float3 dB = S * ((zS + thick) / max(zS, 1.0e-6)) - P;
                // Only what lies above this place's tangent plane can block it: a sample below it marks nothing, and an occluder
                // that reaches below it (the back of a deep surface, as flat ground measures) is cut where it crosses the plane.
                float fN = dot(dF, n), bN = dot(dB, n);
                // (close to the tangent plane counts as the surface itself: far depth and its normal are coarse, and samples there
                // would flip above and below the plane from frame to frame)
                if (fN <= planeMargin * length(dF) || dot(dF, dF) > maxDist2)
                    continue;
                if (bN < 0.0)
                    dB = dF + (dB - dF) * (fN / (fN - bN));
                // Signed angles from the view direction within the slice, placed on the half-circle around the normal.
                float2 h = float2((dot(dF, orthoN) >= 0.0 ? 1.0 : -1.0) * ContactFastAcos(dot(dF, V) * rsqrt(max(dot(dF, dF), 1.0e-12))),
                                  (dot(dB, orthoN) >= 0.0 ? 1.0 : -1.0) * ContactFastAcos(dot(dB, V) * rsqrt(max(dot(dB, dB), 1.0e-12))));
                float2 u = saturate((h - nAng + RC_PI * 0.5) / RC_PI);
                uint bits = ContactSectorBits(min(u.x, u.y), max(u.x, u.y));
                if (bits != 0u && GeoFullAt(uvS).w > 0.5)
                    bits = 0u;                                                       // a thin feature casts no contact shadow
                uint fresh = bits & ~occluded;
                if (fresh != 0u)
                {
                    float nb = float(ContactBitCount(fresh));
                    bSum += nb * travel;
                    bBits += nb;
                }
                occluded |= bits;
            }
        }
        vis += 1.0 - float(ContactBitCount(occluded)) / 32.0;
    }
    blockerPx = (bBits > 0.0) ? bSum / bBits : 0.0;
    // Surfaces seen almost edge-on (far ground near the horizon) get none: what a contact shadow would show there is under a pixel,
    // and neither the history nor the blur can settle one rotating slice on them (they reject their neighbours there).
    return lerp(1.0, vis / float(slices), saturate(dot(n, V) * 6.0));
}

// Its own pass, so the march below keeps its registers (in one kernel the bitmask slowed the march even while it was off).
float4 PS_ContactVB(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn() || ShadowMethod == 0)
        discard;                                   // nothing reads it: the pass costs nothing
#if CT_DIV > 1
    {
        float2 sz = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
        uv = (floor(uv * sz) + 0.5) / sz;          // the same full-resolution pixel as the contact pass
    }
#endif
    float z = GetLinearDepth(uv);
    if (z >= SkyDepthThreshold || GetShadowDistanceFade(z) <= 0.001)
        return float4(1, 0, 0, 1);
    z = max(z, 1e-4);
    float blocker;
    float vis = ContactBitmask(uv, z, GeoFullAt(uv).xyz, floor(pos.xy), blocker);
    return float4(vis, blocker, 0, 1);
}

float4 PS_Contact(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn())
        discard;
    const float2 uvTexel = uv;                         // this contact texel (the bitmask's result is stored per texel)
#if CT_DIV > 1
    {
        float2 sz = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
        uv = (floor(uv * sz) + 0.5) / sz;          // the full-resolution pixel nearest the texel centre: no depth blended across an edge
    }
#endif
    float z = GetLinearDepth(uv);
    if (z >= SkyDepthThreshold || GetShadowDistanceFade(z) <= 0.001)
        return float4(1, z, 0, 1);                     // sky, or beyond Max Shadow Distance: open, no march
    z = max(z, 1e-4);

    // Thin features: 1 and 2 pixels from the full-resolution geometry, 4 pixels here (in front of both sides along 4 axes by 0.3 % of
    // the depth or more, fully thin at 0.9 %), and the cascades' own mark.
    float ext = 0.0;
    [unroll]
    for (int q = 0; q < 4; q++)
    {
        float2 dq = (q == 0) ? float2(1.0, 0.0) : ((q == 1) ? float2(0.0, 1.0) : ((q == 2) ? float2(0.7071, 0.7071) : float2(0.7071, -0.7071)));
        float2 o = dq * 4.0 * ReShade::PixelSize;
        float da = DepthAtPixel(uv + o) - z;
        float db = DepthAtPixel(uv - o) - z;
        if (da > 0.0 && db > 0.0)
            ext = max(ext, min(da, db));
    }
    float4 geo = GeoFullAt(uv);                        // this pixel's normal and thin mark
    float thin = max(max(saturate((ext / z - 0.003) / 0.006), geo.w), tex2Dlod(sThin, float4(uv, 0, 0)).r);
    if (thin >= 0.999)
        return float4(1, z, 0, 1);

    // Shadow Method 1 and 2: the visibility bitmask covers the contact segment (method 2: everything, and nothing below is needed).
    float visB = 1.0, blockerB = 0.0;
    if (ShadowMethod != 0)
    {
        float2 vb = tex2Dlod(sContactVB, float4(uvTexel, 0, 0)).rg;
        visB = vb.x;
        blockerB = vb.y;
        if (ShadowMethod == 2)
            return float4(lerp(visB, 1.0, thin), z, blockerB, 1);
    }

    float3 n = geo.xyz;
    float2 th = TanHalf();
    float pixA = PixelAngleT(th);
    float pxView = z * pixA;                           // one full-res pixel in view space at this depth
    float3 O = ViewPosT(uv, z, th) + n * (0.75 * pxView);   // lifted off the surface
    float2 uvO = ViewToUVT(O, th);
    float zO = O.z;

    float3 T, B;
    BuildFrame(n, T, B);

    float stepPx = ContactRangeTexels * RC_DIV / float(CONTACT_STEPS);   // CONTACT_STEPS steps over the contact range
    float grazing = 1.0 - saturate(dot(n, -normalize(O)));
    float biasV = ContactBiasTexels * RC_DIV * pxView * (1.0 + 0.5 * grazing);
    float band = pxView * (ContactRangeTexels * RC_DIV * 0.5 + 1.0) + biasV;   // the band depends on the range, not on the step
    float nearEnd = float(CONTACT_STEPS) * stepPx;
    float farGrowth = pow(max((nearEnd + ContactFarTexels * RC_DIV) / max(nearEnd, 1e-3), 1.0), 1.0 / float(CONTACT_FAR_STEPS));

    if (ShadowMethod != 0)
    {
        nearEnd = max(BitmaskRadiusTexels * RC_DIV, 1.0);
        farGrowth = pow(max((nearEnd + ContactFarTexels * RC_DIV) / nearEnd, 1.0), 1.0 / float(CONTACT_FAR_STEPS));
    }

    float rotation = TemporalOn ? frac(float(framecount % 64) * 0.7548776662) * (RC_PI * 0.25) : 0.0;
    float jitter = TemporalOn ? lerp(0.2, 0.8, frac(52.9829189 *
        frac(dot(floor(pos.xy), float2(0.06711056, 0.00583715)) + float(framecount % 64) * 0.569840291))) : 0.5;
    float bSum = 0.0, bW = 0.0;                        // where the rays were blocked (pixels), for Shadow Penumbra
    float Topen = 0.0, nOpen = 0.0;                    // the far segment over the rays the bitmask's range left open (method 1)
    float Tsum = 0.0;
    [unroll]
    for (int k = 0; k < 8; k++)
    {
        int kq = k % 4;
        float ro = rotation + ((k >= 4) ? RC_PI * 0.25 : 0.0);
        float3 Tk = T * cos(ro) + B * sin(ro);
        float3 Bk = B * cos(ro) - T * sin(ro);
        float3 D = DirFromXi((float2(float(kq % 2), float(kq / 2)) + 0.5) * 0.5, n, Tk, Bk);
        float2 v = zO * D.xy - D.z * O.xy;
        float a = length(v);
        float Tray = 1.0;
        bool nearOpen = true;
        if (a > 1.0e-6)
        {
            float2 dirS = v / a;
            float zPrev = zO;
            [loop]
            for (int s = 0; s < CONTACT_STEPS; s++)
            {
                if (ShadowMethod != 0)
                    break;                                   // the bitmask covers this segment
                float travelPx = (float(s) + jitter) * stepPx;
                float2 uvS = uvO + dirS * travelPx * ReShade::PixelSize;
                if (any(uvS < 0.0) || any(uvS >= 1.0))
                    break;
                float den = a - travelPx * pixA * zO * D.z;
                if (den <= 1.0e-6)
                    break;
                float zRay = zO * a / den;
                float ramp = max(pxView * 0.75, abs(zRay - zPrev));
                zPrev = zRay;
                float zS = DepthAtPixel(uvS);
                if (zS < SkyDepthThreshold)
                {
                    float delta = zRay - zS;   // > 0: the ray is behind the surface
                    float occ = smoothstep(biasV, biasV + ramp, delta) * (1.0 - smoothstep(band * 0.6, band + ramp, delta));
                    if (occ > 0.0)
                        occ *= 1.0 - GeoFullAt(uvS).w;   // a thin feature casts no contact shadow
                    bSum += Tray * occ * travelPx;
                    bW += Tray * occ;
                    Tray *= 1.0 - occ;
                }
            }
            // Bitmask + far march: the bitmask has already counted everything this ray could meet inside its radius. A ray that is
            // blocked there (two reads along it, half way and at the radius, with the contact segment's own test) is left to the
            // bitmask and gives the far segment nothing, so the far segment only adds what lies beyond an open near range: the two
            // split the hemisphere by distance instead of darkening the same corner twice.
            if (ShadowMethod == 1 && ContactFarTexels > 0.0)
            {
                [unroll]
                for (int nq = 1; nq <= 2; nq++)
                {
                    float travelPx = nearEnd * (float(nq) * 0.5) * lerp(0.85, 1.0, jitter);
                    float2 uvS = uvO + dirS * travelPx * ReShade::PixelSize;
                    float den = a - travelPx * pixA * zO * D.z;
                    if (den > 1.0e-6 && all(uvS > 0.0) && all(uvS < 1.0))
                    {
                        float zRay = zO * a / den;
                        float zS = DepthAtPixel(uvS);
                        float delta = zRay - zS;
                        float2 sf = ContactFarSurface(uvS, travelPx);
                        if (zS < SkyDepthThreshold && delta > biasV && delta < max(band, sf.y) && GeoFullAt(uvS).w < 0.5)
                            nearOpen = false;
                    }
                }
                zPrev = zO * a / max(a - nearEnd * pixA * zO * D.z, 1.0e-6);
            }
            // Far segment: steps growing by farGrowth from the end of the contact range, out to the ledges, eaves and overhangs a few
            // metres away. A surface occludes while the ray is behind it by less than its measured thickness (plus the depth the step
            // itself covers, at least half a step so a thin slab seen from below is not stepped over); what is found counts less the
            // farther away it is, falling smoothly to a third at the end of the range, which gives large shadows a soft outer edge
            // while the contact at their base stays dark. Skipped when the ray is already blocked.
            [loop]
            for (int f = 0; f < CONTACT_FAR_STEPS; f++)
            {
                if (ContactFarTexels <= 0.0 || Tray < 0.02 || !nearOpen)
                    break;
                float t = (float(f) + jitter) / float(CONTACT_FAR_STEPS);
                float travelPx = nearEnd * pow(farGrowth, float(f) + jitter);
                float2 uvS = uvO + dirS * travelPx * ReShade::PixelSize;
                if (any(uvS < 0.0) || any(uvS >= 1.0))
                    break;
                float den = a - travelPx * pixA * zO * D.z;
                if (den <= 1.0e-6)
                    break;
                float zRay = zO * a / den;
                float ramp = max(pxView * 0.75, abs(zRay - zPrev));
                zPrev = zRay;
                float2 sf = ContactFarSurface(uvS, travelPx * (farGrowth - 1.0));
                if (sf.x < SkyDepthThreshold)
                {
                    float delta = zRay - sf.x;   // > 0: the ray is behind the surface
                    float thickF = max(sf.y, 0.5 * ramp);
                    float occ = smoothstep(biasV, biasV + ramp, delta) * (1.0 - smoothstep(thickF, thickF + ramp, delta));
                    if (occ > 0.0)
                        occ *= (1.0 - GeoFullAt(uvS).w) * lerp(1.0, 0.35, smoothstep(0.0, 1.0, t));
                    bSum += Tray * occ * travelPx;
                    bW += Tray * occ;
                    Tray *= 1.0 - occ;
                }
            }
        }
        Tsum += Tray;
        if (nearOpen)
        {
            Topen += Tray;
            nOpen += 1.0;
        }
    }
    float Tmean = Tsum * 0.125;
    // Method 1: visB is the share of directions open within the bitmask's radius, and the far segment's transmittance is taken over
    // the rays that are open there only, so visB x Tfar = P(open near) x P(open far | open near): each direction is counted once.
    if (ShadowMethod == 1)
        Tmean = (nOpen > 0.0) ? Topen / nOpen : 1.0;
    float Tm = lerp(Tmean * visB, 1.0, thin);
    // Occluder distance: the march's, blended with the bitmask's by how much each one darkened.
    float darkM = 1.0 - Tmean, darkB = 1.0 - visB;
    float blocker = (bW > 1.0e-4 ? bSum / bW : 0.0) * darkM + blockerB * darkB;
    return float4(Tm, z, blocker / max(darkM + darkB, 1.0e-4), 1);
}

#if CRCGI_SHADOW_DENOISER == 1
// ----------------------------------------------------------------------------
// Simple Shadow filter (CRCGI_SHADOW_DENOISER 1), one pass. The history and what is shown are kept apart in the four channels of
// ContactFilt (r = accumulated visibility before any blur, g = depth, b = the blurred visibility that is shown, a = its surround), so
// the blur never feeds back into the history: a blurred value that is accumulated again is blurred again next frame, and over a few
// frames of motion that recursion smeared a moving shadow along its path.
//  - Neighbourhood: the 3 x 3 contact texels of this frame's march, each weighted by how well its depth continues this texel's
//    surface (its slope on each axis). Their weighted mean and spread bound the history before anything is blurred.
//  - History (r): this frame's march blended with last frame's unblurred history where the picture moved from (same depth within 1 %),
//    clamped to mean +- gamma x spread of the neighbourhood (inside its range, with 0.015 of slack). Gamma tightens from 1.5 to 0.75
//    and the history shortens as the measured motion grows and the motion match gets worse, so a still camera keeps every frame of
//    Shadow Frames Accumulated and a fast pan or a moving character drops stale shadow within a frame or two.
//  - Blur (b): 4 x 4 bilinear taps, each the average of 2 x 2 contact texels (7 x 7 texels at Shadow Blur 1), of the accumulated
//    signal: every tap is this frame's march blended with last frame's history at the same weight as the centre, so what is shown is
//    the blur of the history, not a history of blurs. A tap counts by how well its depth continues this surface, so the blur never
//    crosses a depth step but does run around creases. Shadow Penumbra widens it by the distance of the occluders.
//  - Variance guard: where the middle of the footprint is darker than the blur by more than the taps' spread, it is the base of a
//    shadow (the contact itself) and is kept as it is. Full strength at the camera, none from Shadow Detail Distance on.
//  - Surround (a): the ring of radius Shadow Contact Range the resolve compares with, read from last frame's shown result (steady),
//    or from this frame's march where there is no history.
// ----------------------------------------------------------------------------

// The one-sided depth slope of a contact texel along one axis (depth per texel): the side that stays on this surface.
float ContactSlope(float zc, float zp, float zm)
{
    float sp = zp - zc, sm = zc - zm;
    float s = (abs(sp) < abs(sm)) ? sp : sm;
    return clamp(s, -0.05 * zc, 0.05 * zc);
}

float4 PS_ContactFilter(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn())
        discard;
    float3 c3 = tex2Dlod(sContactAcc, float4(uv, 0, 0)).rgb;
    float2 c = c3.xy;
    if (c.y <= 0.0 || c.y >= SkyDepthThreshold)
        return float4(1, c.y, 1, 1);

    // The 3 x 3 neighbourhood of this frame's march (unblurred). Its four direct neighbours also give the surface's depth slope per
    // texel on each axis (from the side that continues it) and the depth noise, so taps are compared with the depth this surface has
    // there. Creases (two walls meeting) are continuous in depth and blur together; depth steps (silhouettes) do not.
    float2 ct = 1.0 / CT_SIZE;
    float3 nb[9];
    [unroll]
    for (int q = 0; q < 9; q++)
        nb[q] = (q == 4) ? c3 : tex2Dlod(sContactAcc, float4(uv + float2(float(q % 3 - 1), float(q / 3 - 1)) * ct, 0, 0)).rgb;
    float zr = nb[5].y, zl = nb[3].y, zd = nb[7].y, zu = nb[1].y;
    float2 slope = float2(ContactSlope(c.y, zr, zl), ContactSlope(c.y, zd, zu));
    float zLap = max(abs(zr + zl - 2.0 * c.y), abs(zd + zu - 2.0 * c.y));
    bool smooth = max(max(abs(zr - c.y), abs(zl - c.y)), max(abs(zd - c.y), abs(zu - c.y))) < 0.02 * c.y;
    float zTol = max(max(c.y * 0.004, 1.0e-5), smooth ? 3.0 * zLap : 0.0) / ShadowDepthSharpness;

    float m1 = 0.0, m2 = 0.0, wRaw = 0.0, lo = c.x, hi = c.x;
    float bSum = 0.0, bW = 0.0;
    [unroll]
    for (int r9 = 0; r9 < 9; r9++)
    {
        float2 o = float2(float(r9 % 3 - 1), float(r9 / 3 - 1));
        float w = (r9 == 4) ? 1.0 : ((nb[r9].y > 0.0 && nb[r9].y < SkyDepthThreshold) ?
                                     exp(-abs(nb[r9].y - (c.y + dot(slope, o))) / zTol) : 0.0);
        m1 += nb[r9].x * w;
        m2 += nb[r9].x * nb[r9].x * w;
        wRaw += w;
        if (w > 0.25)
        {
            lo = min(lo, nb[r9].x);
            hi = max(hi, nb[r9].x);
        }
        // The occluder distance for Shadow Penumbra: the neighbourhood's, weighted by how much each texel is shadowed (a texel that
        // found nothing has no distance to give). One texel's alone made the blur's width, and so the shadow, wobble.
        float bw = w * saturate(1.0 - nb[r9].x);
        bSum += nb[r9].z * bw;
        bW += bw;
    }
    float rawMean = m1 / wRaw;
    float rawSigma = sqrt(max(m2 / wRaw - rawMean * rawMean, 0.0));
    float blockerS = (bW > 1.0e-4) ? bSum / bW : c3.z;

    // Motion: how fast the picture moves here (pixels per frame) and how well the motion search matched it.
    float4 flow = TemporalOn ? tex2Dlod(sFlow0, float4(uv, 0, 0)) : float4(0, 0, 0, 0);
    float flowConf = exp(-max(flow.z - 0.008, 0.0) * max(MotionRejection, 40.0));
    float speedScale = 1.0 / (1.0 + 0.25 * length(flow.xy));

    // History (r): the unblurred accumulation.
    float Traw = c.x;
    float wH = 0.0;
    float2 prev = uv - flow.xy * ReShade::PixelSize;
    bool history = false;
    if (TemporalOn && all(prev > 0.0) && all(prev < 1.0))
    {
        float2 h = tex2Dlod(sContactFiltPrev, float4(prev, 0, 0)).rg;
        float same = saturate(1.0 - RelDepth(h.y, c.y) / 0.01);
        if (h.y > 0.0 && h.y < SkyDepthThreshold && !IsBad(float3(h.x, 0, 0)) && same > 0.0)
        {
            float frames = max(clamp(ShadowTemporalFrames, 1.0, 64.0) * speedScale, 1.0);
            wH = (1.0 - rcp(frames)) * same * lerp(0.5, 1.0, flowConf);
            float gamma = lerp(0.75, 1.5, flowConf * speedScale);
            // Where almost nothing around continues this surface (far ground near a horizon, thin edges) the neighbourhood is this
            // texel alone: the window then widens (still camera only) and the history does the averaging the blur cannot.
            float open = (1.0 - saturate((wRaw - 1.0) / 2.0)) * flowConf * speedScale;
            float lowB = max(rawMean - gamma * rawSigma, lo) - 0.015 - 0.235 * open;
            float highB = min(rawMean + gamma * rawSigma, hi) + 0.015 + 0.235 * open;
            Traw = lerp(c.x, clamp(h.x, lowB, highB), wH);
            history = true;
        }
    }

    // Blur (b), display only.
    float spread = max(float(CRCGI_CONTACT_BLUR_STEP) / CT_PX, 1.0) * max(ShadowBlur, 1.0);   // texels from the inner to the outer taps
    spread *= ContactPenumbraScale(blockerS, 0.5 + spread);
    float2 dPrev = prev - uv;                                       // the taps' history is read where the picture came from
    float sum = 0.0, sum2 = 0.0, ws = 0.0;
    float inner = 0.0, wInner = 0.0;
    [unroll]
    for (int j = 0; j < 4; j++)
    {
        [unroll]
        for (int i = 0; i < 4; i++)
        {
            float2 o = float2((i == 0) ? -0.5 - spread : ((i == 1) ? -0.5 : ((i == 2) ? 0.5 : 0.5 + spread)),
                              (j == 0) ? -0.5 - spread : ((j == 1) ? -0.5 : ((j == 2) ? 0.5 : 0.5 + spread)));
            float2 uvT = uv + o * ct;
            float2 s = tex2Dlod(sContactAccLin, float4(uvT, 0, 0)).rg;
            if (history)
            {
                float2 sh = tex2Dlod(sContactFiltPrevLin, float4(uvT + dPrev, 0, 0)).rg;
                if (sh.y > 0.0 && sh.y < SkyDepthThreshold && RelDepth(sh.y, s.y) < 0.01)
                    s.x = lerp(s.x, clamp(sh.x, s.x - 0.5, s.x + 0.5), wH);
            }
            float dist = length(o);
            float w = (s.y > 0.0 && s.y < SkyDepthThreshold) ? exp(-abs(s.y - (c.y + dot(slope, o))) / (zTol * (1.0 + 0.1 * dist))) : 0.0;
            sum += s.x * w;
            sum2 += s.x * s.x * w;
            ws += w;
            if ((i == 1 || i == 2) && (j == 1 || j == 2) && w > 0.25)
            {
                inner += s.x * w;
                wInner += w;
            }
        }
    }
    float Tblur = Traw;
    if (ws > 1.0e-3)
    {
        float mean = sum / ws;
        float sigma = sqrt(max(sum2 / ws - mean * mean, 0.0));
        float spot = (wInner > 1.0e-3) ? inner / wInner : Traw;
        float nearW = 1.0 - smoothstep(0.0, max(ShadowDetailDistance, 1.0e-4), c.y);
        float base = saturate((mean - spot) / max(2.0 * sigma, 0.02));          // darker than its surroundings: a shadow's base
        float keep = saturate(ShadowVarianceGuide * base * nearW);
        Tblur = lerp(Traw, lerp(mean, spot, keep), saturate(ShadowBlur));
    }

    // Surround (a), from last frame's shown result (b, with its depth in g) where the picture came from.
    float2 th = TanHalf();
    float2 sz = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    float3 n = GeoFullAt((floor(uv * sz) + 0.5) / sz).xyz;              // the normal at the pixel the march's probe sat on
    float3 P = ViewPosT(uv, c.y, th);
    float2 uvS = history ? prev : uv;
    static const float2 RING[8] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                                    float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(0.7071, -0.7071), float2(-0.7071, -0.7071) };
    float rOut = max(ContactRangeTexels * RC_DIV * 0.8, 2.0 * CT_PX);
    float footR = max(TexelSizeFull(c.y) * rOut * 0.6, 1e-6);
    float wAll = 1.0, TAll = Tblur;
    [unroll]
    for (int rr = 0; rr < 8; rr++)
    {
        float2 u = uvS + RING[rr] * rOut * ReShade::PixelSize;
        float2 s = history ? tex2Dlod(sContactFiltPrevLin, float4(u, 0, 0)).bg : tex2Dlod(sContactAccLin, float4(u, 0, 0)).rg;
        if (s.y > 0.0 && s.y < SkyDepthThreshold)
        {
            float d = dot(ViewPosT(u, s.y, th) - P, n) / footR;
            float w = exp(-0.5 * d * d);
            wAll += w;
            TAll += s.x * w;
        }
    }
    return float4(Traw, c.y, Tblur, TAll / wAll);
}
#else
// ----------------------------------------------------------------------------
// Full Shadow filter (CRCGI_SHADOW_DENOISER 2): a history pass, then a separable 9-tap gaussian (sigma about 2.2 taps,
// CRCGI_CONTACT_BLUR_STEP pixels apart, at least one contact texel). A tap counts only if it lies on this pixel's surface plane: the
// depth stored in the buffer is extrapolated with the pixel's own slope along the blur axis (no extra depth or normal fetch), so the
// blur never crosses a depth edge.
// ----------------------------------------------------------------------------
float4 PS_ContactTemporal(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn())
        discard;
    float3 c3 = tex2Dlod(sContactAcc, float4(uv, 0, 0)).rgb;
    float2 center = c3.xy;
    if (!TemporalOn || center.y >= SkyDepthThreshold)
        return float4(center, c3.z, 1);

    float4 flow = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 prev = uv - flow.xy * ReShade::PixelSize;
    if (any(prev <= 0.0) || any(prev >= 1.0))
        return float4(center, c3.z, 1);
    float3 h3 = tex2Dlod(sContactHist, float4(prev, 0, 0)).rgb;
    float2 h = h3.xy;
    if (h.y <= 0.0 || h.y >= SkyDepthThreshold || IsBad(float3(h.x, 0, 0)))
        return float4(center, c3.z, 1);

    float lo = center.x, hi = center.x;
    [unroll]
    for (int y = -1; y <= 1; ++y)
    {
        [unroll]
        for (int x = -1; x <= 1; ++x)
        {
            if (x == 0 && y == 0)
                continue;
            float2 t = tex2Dlod(sContactAcc, float4(uv + float2(x, y) / CT_SIZE, 0, 0)).rg;
            if (RelDepth(t.y, center.y) <= 0.025)
            {
                lo = min(lo, t.x);
                hi = max(hi, t.x);
            }
        }
    }
    // The history shortens with the measured motion and a worse motion match (a still camera keeps every frame of Shadow Frames
    // Accumulated), and only continues a surface within 1 % of its depth: the same horizon as the simple filter.
    float flowConf = exp(-max(flow.z - 0.008, 0.0) * max(MotionRejection, 40.0));
    float speedScale = 1.0 / (1.0 + 0.25 * length(flow.xy));
    float frames = max(clamp(ShadowTemporalFrames, 1.0, 64.0) * speedScale, 1.0);
    float historyWeight = (1.0 - rcp(frames)) * saturate(1.0 - RelDepth(h.y, center.y) / 0.01);
    historyWeight *= lerp(0.5, 1.0, flowConf);
    // the occluder distance (Shadow Penumbra) is averaged with the same weight, so the blur's width does not wobble
    return float4(lerp(center.x, clamp(h.x, lo, hi), historyWeight), center.y, lerp(c3.z, IsBad(float3(h3.z, 0, 0)) ? c3.z : h3.z, historyWeight), 1);
}

float4 ContactBlur(float2 uv, sampler2D src, float2 axis)
{
    if (!ContactOn())
        discard;
    float3 c3 = tex2Dlod(src, float4(uv, 0, 0)).rgb;
    float2 c = c3.xy;
    if (c.y >= SkyDepthThreshold)
        return float4(c, c3.z, 1);
    float2 step = axis / CT_SIZE;                                  // one contact texel
    float2 np = tex2Dlod(src, float4(uv + step, 0, 0)).rg;
    float2 nm = tex2Dlod(src, float4(uv - step, 0, 0)).rg;
    float zp = np.y, zm = nm.y;
    float sp = zp - c.y, sm = c.y - zm;
    float slope = (abs(sp) < abs(sm)) ? sp : sm;                  // the side that stays on this surface (depth per pixel)
    slope = clamp(slope, -0.05 * c.y, 0.05 * c.y);
    // Tolerance: 0.4 % of the depth, widened by the pixel's own depth noise (second difference) when both sides are on one smooth surface.
    // Without this a noisy depth buffer (TAA jitter, dithering) fails the plane test for almost every tap and the blur does nothing.
    float zLap = abs(zp + zm - 2.0 * c.y);
    bool smooth = (abs(sp) < 0.02 * c.y) && (abs(sm) < 0.02 * c.y);
    float zTol = max(max(c.y * 0.004, 1.0e-5), smooth ? 3.0 * zLap : 0.0) / ShadowDepthSharpness;
    float reach = max(float(CRCGI_CONTACT_BLUR_STEP) / CT_PX, 1.0) * max(ShadowBlur, 1.0);   // Shadow Blur above 1 widens the taps
    reach *= ContactPenumbraScale(c3.z, 4.0 * reach);
    float sum = c.x, sum2 = c.x * c.x;
    float ws = 1.0;
    [unroll]
    for (int k = -4; k <= 4; k++)
    {
        if (k == 0)
            continue;
        float d = float(k) * reach;
        float2 t = tex2Dlod(src, float4(uv + step * d, 0, 0)).rg;
        float zPred = c.y + slope * d;
        float wd = (t.y < SkyDepthThreshold) ? exp(-abs(t.y - zPred) / (zTol * (1.0 + 0.1 * abs(d)))) : 0.0;
        float w = exp(-float(k * k) / 9.68) * wd;
        sum += t.x * w;
        sum2 += t.x * t.x * w;
        ws += w;
    }
    // Shadow Variance Guide: where this spot is far outside the spread of its own surface's taps, it is a real edge, blurred less.
    // The spot is the texel with its two direct neighbours on the same surface: the march alternates its direction sets and jitter
    // between neighbouring texels, and a single texel's value would carry that alternation through (flicker).
    float mean = sum / ws;
    float sigma = sqrt(max(sum2 / ws - mean * mean, 0.0));
    float wp = (np.y < SkyDepthThreshold) ? exp(-abs(sp - slope) / zTol) : 0.0;
    float wm = (nm.y < SkyDepthThreshold) ? exp(-abs(sm - slope) / zTol) : 0.0;
    float spot = (2.0 * c.x + wp * np.x + wm * nm.x) / (2.0 + wp + wm);
    float edge = saturate(abs(spot - mean) / max(3.0 * sigma, 0.04));
    float blend = saturate(ShadowBlur) * (1.0 - saturate(ShadowVarianceGuide * edge));
    return float4(lerp(c.x, mean, blend), c.y, c3.z, 1);
}
// The horizontal pass also keeps this frame's accumulated march as next frame's contact history (no copy pass).
float4 PS_ContactBH(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn())
        discard;
    return ContactBlur(uv, sContactTemporal, float2(1, 0));
}
// The vertical pass also builds the surround the resolve compares with: the centre and 8 taps on a ring of radius Shadow Contact Range
// (at least 2 contact texels), each weighted by its distance from this texel's tangent plane (normal from the full-resolution geometry,
// depth from the buffer itself). Done here once per contact texel instead of per screen pixel in the resolve.
float ContactSurround(float2 uv, float Tc, float z)
{
    static const float2 RING[8] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                                    float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(0.7071, -0.7071), float2(-0.7071, -0.7071) };
    float2 sz = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    float2 uvP = (floor(uv * sz) + 0.5) / sz;                       // the pixel the probe sits on
    float2 th = TanHalf();
    float3 n = GeoFullAt(uvP).xyz;
    float3 P = ViewPosT(uvP, z, th);
    float rOut = max(ContactRangeTexels * RC_DIV * 0.8, 2.0 * CT_PX);
    float foot = max(TexelSizeFull(z) * rOut * 0.6, 1e-6);
    float wAll = 1.0, TAll = Tc;
    [unroll]
    for (int j = 0; j < 8; j++)
    {
        float2 u = uvP + RING[j] * rOut * ReShade::PixelSize;
        float2 t = tex2Dlod(sContactT1, float4(u, 0, 0)).rg;
        if (t.y > 0.0 && t.y < SkyDepthThreshold)
        {
            float d = dot(ViewPosT(u, t.y, th) - P, n) / foot;
            float w = exp(-0.5 * d * d);
            wAll += w;
            TAll += t.x * w;
        }
    }
    return TAll / wAll;
}

float4 PS_ContactBV(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    float4 o = ContactBlur(uv, sContactT1, float2(0, 1));
    o.b = (o.g < SkyDepthThreshold) ? ContactSurround(uv, o.r, o.g) : 1.0;
    return o;
}
#endif

// What the resolve shows of a filtered contact texel: (visibility, surround). The simple filter keeps them in b and a (r is its
// unblurred history), the full filter in r and b.
#if CRCGI_SHADOW_DENOISER == 1
    #define CONTACT_SHOWN(t) (t).ba
#else
    #define CONTACT_SHOWN(t) (t).rb
#endif

// The filtered contact transmittance at a full-resolution pixel of depth z (x), and its surround (y). Below full resolution: the 4
// nearest contact texels, weighted bilinearly and by how well their depth matches, so a pixel never takes the shadow of a surface in
// front of or behind it.
float2 ContactSample(float2 u, float z)
{
#if CT_DIV > 1
    float2 h = u * CT_SIZE - 0.5;
    int2 i0 = int2(floor(h));
    float2 f = h - float2(i0);
    float2 sum = float2(0, 0);
    float ws = 0.0;
    [unroll]
    for (int k = 0; k < 4; k++)
    {
        int2 idx = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), int2(CT_W - 1, CT_H - 1));
        float4 t = tex2Dlod(sContactOut, float4((float2(idx) + 0.5) / CT_SIZE, 0, 0));
        float2 bw = lerp(1.0 - f, f, float2(k % 2, k / 2));
        float w = bw.x * bw.y * exp(-RelDepth(t.g, z) * 24.0) + 1.0e-6;
        sum += CONTACT_SHOWN(t) * w;
        ws += w;
    }
    return sum / ws;
#else
    return CONTACT_SHOWN(tex2Dlod(sContactOut, float4(u, 0, 0)));
#endif
}

// The Shadow, merged into the GI and returned as the factor contactF (below 1 = darker).
// The local transmittance T_c is the filtered contact march, upsampled on depth (each pixel takes the contact texels on its own
// surface). It is compared with the same quantity around the pixel (on a ring of radius Shadow Contact Range on the same surface,
// built once per contact texel by the blur pass), three quarters open air for the darkening side (half for the bounce side), so only
// places more enclosed than their surroundings change: contactF = (T_c / T_ref) ^ (2 x Shadow Amount).
// The albedo response compares the pixel's brightness with the surface's local mean (the cascade-resolution box average, upsampled
// with the GI's own weights).
float3 ContactResolve(float2 uv, float z, float3 raw, float3 gi, float lumW, out float contactF)
{
    contactF = 1.0;
    if (ShadowAmount == 0.0 && AlbedoResponse <= 0.0)
        return gi;
    float shadowFade = GetShadowDistanceFade(z);
    if (ShadowAmount != 0.0 && shadowFade > 0.001)
    {
        float4 gf = GeoFullAt(uv);                       // this pixel's normal and thin mark
        float2 cs = ContactSample(uv, z);                // filtered transmittance, and the surround built by the Shadow filter
        float Tc = lerp(cs.x, 1.0, gf.w);                // a thin pixel takes no contact shadow (its probe may sit beside it)
        float TcW = cs.y;
        float Tref = max(lerp(TcW, 1.0, (ShadowAmount > 0.0) ? 0.75 : 0.5), 0.25);
        float ratio = clamp(Tc / Tref, 0.0, 1.15);
        float contrast = 2.0 * ShadowAmount;
        if (contrast > 1.0 && ratio < 1.0)
            contrast = 1.0 + (contrast - 1.0) * smoothstep(0.0, 0.2, 1.0 - ratio);
        contactF = lerp(1.0, clamp(pow(max(ratio, 0.05), contrast), 0.0, 3.0), shadowFade);
    }

    float3 albedoF = float3(1, 1, 1);
    if (AlbedoResponse > 0.0)
    {
        float lumC = dot(raw, LUMA);
        float lr = clamp(lumC / max(lumW, 0.02), 0.2, 2.5);
        float3 chroma = clamp(raw / max(lumC, 1.0e-3), 0.0, 3.0);
        float3 resp = lr * lerp(float3(1, 1, 1), chroma, 0.5);
        albedoF = lerp(float3(1, 1, 1), resp, AlbedoResponse);
    }
    return gi * contactF * albedoF;
}

// Debug: Normals / Canvas View (everything except Off-Screen Light Only, which runs the whole pipeline).
float3 DebugNormalColor(float3 n) { return n * 0.5 + 0.5; }

float4 GBufferDebug(float2 uv, float depth)
{
    if (GBView() == 7)
    {
#if CRCGI_CANVAS_MARGIN > 0
        float4 cv = tex2Dlod(sCanvas, float4(uv, 0, 0));
        float3 col = (tex2Dlod(sCanvasZ, float4(uv, 0, 0)).r <= 0.0) ? float3(0.0, 0.0, 0.12) : cv.rgb * DebugGain;
        float2 lo = CANVAS_M / (1.0 + 2.0 * CANVAS_M), hi = (1.0 + CANVAS_M) / (1.0 + 2.0 * CANVAS_M);
        float2 px = 2.0 * ReShade::PixelSize;
        bool inside = all(uv >= lo - px) && all(uv <= hi + px);
        bool core = all(uv >= lo + px) && all(uv <= hi - px);
        return float4((inside && !core) ? float3(1, 0.85, 0) : col, 1.0);
#else
        return float4(0.3, 0, 0.3, 1.0);   // CRCGI_CANVAS_MARGIN is 0: there is no canvas
#endif
    }
    if (depth >= SkyDepthThreshold)
        return float4(0, 0, 0, 1.0);
    return float4(DebugNormalColor(GeoFullAt(uv).xyz), 1.0);
}

// ----------------------------------------------------------------------------
// Composite
// ----------------------------------------------------------------------------

#if CRCGI_EDGE_AA
// ----------------------------------------------------------------------------
// Edge anti-aliasing (morphological, in the manner of SMAA 1x). Silhouette edges come from depth (written by the geometry pass). After
// the composite, every pixel on or next to an edge finds the length of the edge line it belongs to (searched both ways along the edge,
// up to the quality's reach) and how the line turns at each end: they decide the shape of the real silhouette, a straight line through
// the staircase, and the area of the pixel that lies on the other side of that line is its blend weight (computed exactly from the two
// end distances and turns; SMAA reads it from a precomputed texture). The pixel then blends towards its neighbours by those weights,
// one bilinear read per axis. Only pixels at an edge search, so the cost follows the number of silhouette pixels.
// ----------------------------------------------------------------------------
bool EdgeAAOn() { return EdgeAA && DebugView == 0 && GBView() == 0; }
int EdgeAASteps() { return int(lerp(4.0, 24.0, EdgeAAQuality) + 0.5); }

// How many pixels the edge continues from this pixel in direction 'dir' (top edges: 'top' = true, left edges: false).
int EdgeRun(float2 uv, float2 dir, bool top, int steps)
{
    int d = 0;
    [loop]
    for (int i = 1; i <= 24; i++)
    {
        if (i > steps)
            break;
        float2 e = tex2Dlod(sEdges, float4(uv + dir * float(i) * ReShade::PixelSize, 0, 0)).rg;
        if ((top ? e.g : e.r) < 0.5)
            break;
        d = i;
    }
    return d;
}

// How the silhouette turns at one end of an edge line: +1 = towards the far side of the edge (above a top edge, left of a left edge),
// -1 = towards this pixel's side, 0 = it does not turn (or turns both ways, or the end was beyond the search).
float EdgeTurn(float own, float other, bool open)
{
    if (open)
        return 0.0;
    bool o = own > 0.5, f = other > 0.5;
    return (f && !o) ? 1.0 : ((o && !f) ? -1.0 : 0.0);
}

// Signed area, over this pixel's cell [-0.5, 0.5] along the edge, between the edge and the reconstructed silhouette: the line rises
// from 0 in the middle of the edge to half a pixel (times the turn) at each end that turns (MLAA's L, Z and U shapes). > 0: the line
// lies on the far side, which takes this pixel's colour by that much; < 0: this pixel takes the far side's colour.
float EdgeLineH(float x, float l0, float r0, float tl, float tr)
{
    float mid = 0.5 * (l0 + r0);
    return (x < mid) ? 0.5 * tl * (mid - x) / max(mid - l0, 1e-3) : 0.5 * tr * (x - mid) / max(r0 - mid, 1e-3);
}
float EdgeArea(int d1, int d2, float tl, float tr)
{
    float l0 = -float(d1) - 0.5, r0 = float(d2) + 0.5;
    float mid = 0.5 * (l0 + r0);
    float a0 = -0.5, a1 = 0.5;
    if (mid > a0 && mid < a1)       // the line bends inside this pixel: integrate both halves
        return 0.5 * (mid - a0) * (EdgeLineH(a0, l0, r0, tl, tr) + 0.0) + 0.5 * (a1 - mid) * (0.0 + EdgeLineH(a1, l0, r0, tl, tr));
    return 0.5 * (a1 - a0) * (EdgeLineH(a0, l0, r0, tl, tr) + EdgeLineH(a1, l0, r0, tl, tr));
}

// Signed blend area across the top edge of the pixel at uv (> 0: the pixel above takes from it, < 0: it takes from the pixel above).
// The edge is a horizontal line; its ends turn up or down where a left edge sits in the row above or in this row.
float EdgeTopArea(float2 uv, int steps)
{
    float2 px = ReShade::PixelSize;
    int d1 = EdgeRun(uv, float2(-1, 0), true, steps);
    int d2 = EdgeRun(uv, float2(1, 0), true, steps);
    float2 uL = uv + float2(-float(d1), 0) * px;
    float2 uR = uv + float2(float(d2 + 1), 0) * px;
    float tl = EdgeTurn(tex2Dlod(sEdges, float4(uL, 0, 0)).r, tex2Dlod(sEdges, float4(uL - float2(0, px.y), 0, 0)).r, d1 >= steps);
    float tr = EdgeTurn(tex2Dlod(sEdges, float4(uR, 0, 0)).r, tex2Dlod(sEdges, float4(uR - float2(0, px.y), 0, 0)).r, d2 >= steps);
    return EdgeArea(d1, d2, tl, tr);
}
// The same across the left edge (> 0: the pixel to the left takes from it). Its ends turn where a top edge sits in the column to the
// left or in this column.
float EdgeLeftArea(float2 uv, int steps)
{
    float2 px = ReShade::PixelSize;
    int d1 = EdgeRun(uv, float2(0, -1), false, steps);
    int d2 = EdgeRun(uv, float2(0, 1), false, steps);
    float2 uT = uv + float2(0, -float(d1)) * px;
    float2 uB = uv + float2(0, float(d2 + 1)) * px;
    float tl = EdgeTurn(tex2Dlod(sEdges, float4(uT, 0, 0)).g, tex2Dlod(sEdges, float4(uT - float2(px.x, 0), 0, 0)).g, d1 >= steps);
    float tr = EdgeTurn(tex2Dlod(sEdges, float4(uB, 0, 0)).g, tex2Dlod(sEdges, float4(uB - float2(px.x, 0), 0, 0)).g, d2 >= steps);
    return EdgeArea(d1, d2, tl, tr);
}

// Neighbourhood blending, with the weights found here: across this pixel's own top and left edges, and across the top edge of the
// pixel below and the left edge of the pixel to the right (the weights those edges give this pixel). Three reads of the edge texture
// decide; only a pixel on or next to an edge searches, and a pixel with nothing to blend is discarded, so the composited picture stays
// as it is there. (One pass: the weights are not stored for a second pass, which saves a full-screen pass, its clear and its texture.)
float4 PS_EdgeAABlend(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!EdgeAAOn())
        discard;
    float2 px = ReShade::PixelSize;
    float2 e = tex2Dlod(sEdges, float4(uv, 0, 0)).rg;
    float eB = tex2Dlod(sEdges, float4(uv + float2(0, px.y), 0, 0)).g;
    float eR = tex2Dlod(sEdges, float4(uv + float2(px.x, 0), 0, 0)).r;
    if (max(max(e.r, e.g), max(eB, eR)) < 0.5)
        discard;
    int steps = EdgeAASteps();
    float aT = (e.g > 0.5) ? EdgeTopArea(uv, steps) : 0.0;
    float aL = (e.r > 0.5) ? EdgeLeftArea(uv, steps) : 0.0;
    float aB = (eB > 0.5) ? EdgeTopArea(uv + float2(0, px.y), steps) : 0.0;
    float aR = (eR > 0.5) ? EdgeLeftArea(uv + float2(px.x, 0), steps) : 0.0;
    float ov = max(aB, 0.0) - max(-aT, 0.0);   // vertical: towards the pixel below (> 0) or above (< 0)
    float oh = max(aR, 0.0) - max(-aL, 0.0);   // horizontal: towards the pixel to the right (> 0) or left (< 0)
    if (abs(ov) + abs(oh) < 1.0e-3)
        discard;
    float4 sum = float4(0, 0, 0, 0);
    float ws = 0.0;
    if (abs(ov) > 1.0e-3)
    {
        sum += tex2Dlod(ReShade::BackBuffer, float4(uv + float2(0, ov * px.y), 0, 0)) * abs(ov);
        ws += abs(ov);
    }
    if (abs(oh) > 1.0e-3)
    {
        sum += tex2Dlod(ReShade::BackBuffer, float4(uv + float2(oh * px.x, 0), 0, 0)) * abs(oh);
        ws += abs(oh);
    }
    return sum / ws;
}
#endif

// Debug: Cascade Probes. Every probe of cascades 1 to CRCGI_CASCADES (or the one Show Single Cascade picks) where its probe table
// placed it this frame (after the solid-surface search and the far-cascade jitter), drawn over the dimmed picture.
float3 DebugProbes(float2 uv, float3 picture)
{
    static const float3 PROBE_COL[6] = { float3(1, 1, 1), float3(0, 0.9, 1), float3(0.2, 1, 0.2), float3(1, 0.9, 0.1),
                                         float3(1, 0.2, 1), float3(0.3, 0.45, 1) };
    float3 col = picture * 0.3;
    float2 sz = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    [loop]
    for (int L = CRCGI_CASCADES - 1; L >= 0; L--)             // coarse first, so the nearest cascade's small dots stay on top
    {
        if (CascadeDebugLevel == 0 || L == CascadeDebugLevel - 1)
        {
            int N = CascadeTile(L);
            float radius = clamp(float(N) * RC_DIV * 0.12, 1.5, 7.0);   // full-resolution pixels
            int2 i0 = int2(floor(uv * RC_SIZE / float(N)));
            int2 maxIdx = int2(ProbeTableSize(L)) - 1;
            [loop]
            for (int j = 0; j < 9; j++)
            {
                int2 idx = clamp(i0 + int2(j % 3 - 1, j / 3 - 1), int2(0, 0), maxIdx);
                float4 g = FetchPTG(L, idx);                      // xy = where the probe sits, z = its depth
                float d = length((g.xy - uv) * sz);
                if (d < radius)
                {
                    bool sky = g.z >= SkyDepthThreshold || GetDistanceFade(g.z) <= 0.001;
                    bool thin = !sky && tex2Dlod(sThin, float4(g.xy, 0, 0)).r >= 0.5;
                    if (!sky && !thin)
                        col = PROBE_COL[L];
                    else if (d > radius - 1.25)
                        col = sky ? float3(1, 0.1, 0.1) : float3(1, 0.5, 0);
                }
            }
        }
    }
    return col;
}

float4 PS_Composite(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    float3 raw = BackBufferWork(uv);
    float3 original = raw;
    if (ConvertTonemapper && !SignalIsHDR())
        original = ConvertTone(raw);
    float centerDepth = GetLinearDepth(uv);

    if (GBView() > 0 && GBView() != 8) return GBufferDebug(uv, centerDepth);
    if (CascadeDebugMode == 2) return float4(DebugProbes(uv, original), 1.0);
    if (DebugView == 4) return float4((1.0 - tex2Dlod(sRaw, float4(uv, 0, 0)).a).xxx, 1.0);
    if (DebugView == 6) return float4(tex2Dlod(sRad, float4(uv, 0, 0)).rgb * DebugGain, 1.0);
    if (DebugView == 5) return float4(GeoFullAt(uv).xyz * 0.5 + 0.5, 1.0);
    if (DebugView == 7) return float4(centerDepth.xxx, 1.0);
    if (DebugView == 8)
    {
        float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
        float cap = ObjectThickness * g.z;
        float th = min(g.w * ThinObjectScale, cap);
        float red = (g.z < SkyDepthThreshold) ? 1.0 - th / max(cap, 1e-6) : 0.0;
        return float4(original * 0.3 + float3(red, 0, 0), 1.0);
    }
    if (DebugView == 9) return float4(tex2Dlod(sRawLin, float4(uv, 0, 0)).rgb * DebugGain, 1.0);
    if (DebugView == 12)
    {
        // Emitters: grey = the light rays actually pick up from each surface (x Debug Gain), orange = the pixels treated as light
        // sources (same smoothstep as the Prep pass, from the surface's pre-filtered brightness), black = nothing sampled (sky, too dark).
        float4 rd = tex2Dlod(sRad, float4(uv, 0, 0));
        float range = max(EmitterThreshold / EmitterSensitivity, 0.01);
        float em = (centerDepth < SkyDepthThreshold) ? smoothstep(EmitterThreshold, EmitterThreshold + range * 0.5, rd.a) : 0.0;
        float3 sampled = dot(rd.rgb, LUMA).xxx * DebugGain;
        float3 emitterCol = float3(1.0, 0.45, 0.0) * max(dot(sampled, float3(0.3333, 0.3333, 0.3333)), 0.35);
        return float4(lerp(sampled, emitterCol, em), 1.0);
    }

    float3 gi = float3(0, 0, 0);
    float contactF = 1.0;
    if (centerDepth < SkyDepthThreshold)
    {
        float lumW;
        gi = Finite(UpsampleGI(uv, max(centerDepth, 1e-4), lumW));
        gi = ContactResolve(uv, max(centerDepth, 1e-4), raw, gi, lumW, contactF);
    }

    if (DebugView == 10) return float4((contactF * 0.5).xxx, 1.0);
    if (DebugView == 11)
    {
        float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
        return float4(fl.xy / 16.0 * 0.5 + 0.5, saturate(fl.z * 10.0), 1.0);
    }
    if (DebugView == 13)
    {
        // The picture dimmed, with a scale of 30 to 150 degrees across the top: white = the estimate, blue = the slider, a green
        // bar = this frame measured the field of view (brighter = further from the estimate).
        float4 st = CamStateAt(0);
        float fovE = degrees(2.0 * atan(st.x)), fovS = clamp(FieldOfView, 30.0, 150.0);
        float3 c = original * 0.35;
        if (uv.y < 0.04)
        {
            float deg = lerp(30.0, 150.0, uv.x);
            float tick = (frac(deg / 10.0 + 0.5 * ReShade::PixelSize.x * 1200.0 / 10.0) < ReShade::PixelSize.x * 1200.0 / 10.0) ? 0.25 : 0.1;
            c = float3(tick, tick, tick) + float3(0, (st.z != 0.0) ? 0.3 + 0.2 * saturate(abs(st.z) / 3.0) : 0.0, 0);
            if (abs(deg - fovS) < 0.25) c = float3(0.2, 0.4, 1.0);
            if (abs(deg - fovE) < 0.25) c = float3(1, 1, 1);
        }
        return float4(c, 1.0);
    }

    if (GBView() == 8) return float4(gi * DebugGain, 1.0);
    if (CascadeDebugLevel > 0) return float4(gi * DebugGain, 1.0);
    if (DebugView == 1 || DebugView == 2) return float4(gi * DebugGain, 1.0);
    if (DebugView == 3) return float4(tex2Dlod(sRaw, float4(uv, 0, 0)).aaa, 1.0);

    if (centerDepth >= SkyDepthThreshold)   // sky: no GI
        return float4(WorkToOut(TMDitherApply(original, pos.xy)), 1.0);

    float3 added = gi * Intensity;

    // The Shadow on the game's own image (Shadow Amount above 0 only): the base is darkened by the clamped factor at 65% strength and
    // the GI is added on top of the darkened base. At 0 or below the base is left exactly as it is.
    float3 base = original;
    if (ShadowAmount > 0.0)
        base *= lerp(1.0, saturate(contactF), 0.65);

    // Added light, soft-limited against the headroom left above the pixel so very bright GI
    // approaches white smoothly instead of clipping. Only the GI term is compressed.
    float3 posPart = max(added, 0.0);
    float3 negPart = min(added, 0.0);
    float3 headroom = max(WorkPeak() - base, HeadroomFloor);
    float3 compressed = headroom * (1.0 - exp(-posPart / headroom));
    added = lerp(posPart, compressed, GIHeadroomRolloff) + negPart;

    return float4(WorkToOut(TMDitherApply(base + added, pos.xy)), 1.0);
}

// ----------------------------------------------------------------------------
// Technique: sky/scene state, motion, geometry + hit light, probe tables, cascades far -> near (each needs its parent's finished
// result), probe averages, gather, temporal accumulation, denoise (with the history copies), the Shadow's contact march, composite
// (with the full-resolution upsample).
// ----------------------------------------------------------------------------

#define CRCGI_PT_PASS(L) \
    pass ProbeTable##L { VertexShader = PostProcessVS; PixelShader = PS_ProbeTable##L; RenderTarget0 = CRCGIV3_PT##L##G; RenderTarget1 = CRCGIV3_PT##L##W; \
                         RenderTarget2 = CRCGIV3_PT##L##H; RenderTarget3 = CRCGIV3_PT##L##R; }

// ---- History persistence (pixel build) ----
// The compute build swaps these texture pairs each frame; with no add-on, a pass at the end of the frame copies this frame's texture
// into the one the next frame reads as its history (last frame's GI, moments, age, geometry, luma, camera state, cascades, shadow).
float4 PS_KeepGeo (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sGeoN,     int2(pos.xy)); }
float4 PS_KeepLuma(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sLuma,     int2(pos.xy)); }
float4 PS_KeepCam (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sCamState, int2(pos.xy)); }
float4 PS_KeepTA  (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sTA,       int2(pos.xy)); }
float4 PS_KeepMom (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sMom,      int2(pos.xy)); }
float4 PS_KeepAge (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sAge,      int2(pos.xy)); }
float4 PS_KeepHC1(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sC1, int2(pos.xy)); }
float4 PS_KeepHC2(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sC2, int2(pos.xy)); }
float4 PS_KeepHC3(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sC3, int2(pos.xy)); }
#if CRCGI_CASCADES >= 5
float4 PS_KeepHC4(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sC4, int2(pos.xy)); }
#endif
#if CRCGI_CASCADES >= 6
float4 PS_KeepHC5(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sC5, int2(pos.xy)); }
#endif
#if CRCGI_SHADOW_DENOISER == 1
float4 PS_KeepShadow(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sContactFilt,     int2(pos.xy)); }
#else
float4 PS_KeepShadow(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { return tex2Dfetch(sContactTemporal, int2(pos.xy)); }
#endif

technique CRCGI_v3 <
    ui_label = "CRCGI v3";
    ui_tooltip = "Compensated Radiance Cascade Global Illumination: screen-space GI, multibounce and contact / overhang\n"
                 "shadowing (CTAO). Pixel-shader build, no add-on needed.";
>
{
    pass TM           { VertexShader = PostProcessVS; PixelShader = PS_TM;           RenderTarget = CRCGIV3_TM; }
    pass Sky          { VertexShader = PostProcessVS; PixelShader = PS_Sky;          RenderTarget = CRCGIV3_SkyA; }
    pass SkyMap       { VertexShader = PostProcessVS; PixelShader = PS_SkyMap;       RenderTarget = CRCGIV3_SkyMap; }
    pass Luma         { VertexShader = PostProcessVS; PixelShader = PS_Luma;         RenderTarget = CRCGIV3_Luma; }
    pass Flow3        { VertexShader = PostProcessVS; PixelShader = PS_Flow3;        RenderTarget = CRCGIV3_Flow3; }
    pass Flow2        { VertexShader = PostProcessVS; PixelShader = PS_Flow2;        RenderTarget = CRCGIV3_Flow2; }
    pass Flow1        { VertexShader = PostProcessVS; PixelShader = PS_Flow1;        RenderTarget = CRCGIV3_Flow1; }
    pass Flow0        { VertexShader = PostProcessVS; PixelShader = PS_Flow0;        RenderTarget = CRCGIV3_Flow0; }
    pass CamSamples   { VertexShader = PostProcessVS; PixelShader = PS_CamSamples;   RenderTarget = CRCGIV3_CamSamples; }
    pass CamMotion    { VertexShader = PostProcessVS; PixelShader = PS_CamMotion;    RenderTarget = CRCGIV3_CamState; }
    // Full-resolution normals, thin marks and silhouettes, once per frame: Prep reads its normals, the Shadow and the upsample read
    // them later, the edge anti-aliasing reads the silhouettes after the composite. Nothing else writes these two targets.
#if CRCGI_EDGE_AA
    pass GeoFull      { VertexShader = PostProcessVS; PixelShader = PS_GeoFull;      RenderTarget0 = CRCGIV3_GeoFull; RenderTarget1 = CRCGIV3_Edges; }
#else
    pass GeoFull      { VertexShader = PostProcessVS; PixelShader = PS_GeoFull;      RenderTarget = CRCGIV3_GeoFull; }
#endif
    pass Prep         { VertexShader = PostProcessVS; PixelShader = PS_Prep;         RenderTarget0 = CRCGIV3_GeoZ; RenderTarget1 = CRCGIV3_GeoN;
                                                                                     RenderTarget2 = CRCGIV3_Rad;  RenderTarget3 = CRCGIV3_Thin; }
#if CRCGI_SECONDARY_DIVISOR > 0
    pass MBMap        { VertexShader = PostProcessVS; PixelShader = PS_MBMap;        RenderTarget = CRCGIV3_MB; }
#endif
    pass Pyr1         { VertexShader = PostProcessVS; PixelShader = PS_Pyr1;         RenderTarget = CRCGIV3_Pyr1; }
    pass Pyr2         { VertexShader = PostProcessVS; PixelShader = PS_Pyr2;         RenderTarget = CRCGIV3_Pyr2; }
    pass Pyr3         { VertexShader = PostProcessVS; PixelShader = PS_Pyr3;         RenderTarget = CRCGIV3_Pyr3; }
#if CRCGI_CANVAS_MARGIN > 0
    pass CanvasCam    { VertexShader = PostProcessVS; PixelShader = PS_CanvasCam;    RenderTarget = CRCGIV3_CanvasCam; }
    pass Canvas       { VertexShader = PostProcessVS; PixelShader = PS_Canvas;       RenderTarget0 = CRCGIV3_Canvas; RenderTarget1 = CRCGIV3_CanvasZ; }
#endif
    pass LumStats     { VertexShader = PostProcessVS; PixelShader = PS_LumStats;     RenderTarget = CRCGIV3_Lum; }
    CRCGI_PT_PASS(0)
    CRCGI_PT_PASS(1)
    CRCGI_PT_PASS(2)
    CRCGI_PT_PASS(3)
#if CRCGI_CASCADES >= 5
    CRCGI_PT_PASS(4)
#endif
#if CRCGI_CASCADES >= 6
    CRCGI_PT_PASS(5)
    pass Cascade5     { VertexShader = PostProcessVS; PixelShader = PS_Cascade5;     RenderTarget = CRCGIV3_C5; }
#endif
#if CRCGI_CASCADES >= 5
    pass Cascade4     { VertexShader = PostProcessVS; PixelShader = PS_Cascade4;     RenderTarget = CRCGIV3_C4; }
#endif
    pass Cascade3     { VertexShader = PostProcessVS; PixelShader = PS_Cascade3;     RenderTarget = CRCGIV3_C3; }
    pass Cascade2     { VertexShader = PostProcessVS; PixelShader = PS_Cascade2;     RenderTarget = CRCGIV3_C2; }
    pass Cascade1     { VertexShader = PostProcessVS; PixelShader = PS_Cascade1;     RenderTarget = CRCGIV3_C1; }
    pass Cascade0     { VertexShader = PostProcessVS; PixelShader = PS_Cascade0;     RenderTarget = CRCGIV3_C0; }
    pass ProbeAvg0    { VertexShader = PostProcessVS; PixelShader = PS_ProbeAvg0;    RenderTarget0 = CRCGIV3_P0A; RenderTarget1 = CRCGIV3_P0B; }
    pass Gather       { VertexShader = PostProcessVS; PixelShader = PS_Gather;       RenderTarget = CRCGIV3_Raw; }
    pass TemporalRaw  { VertexShader = PostProcessVS; PixelShader = PS_TemporalRaw;  RenderTarget0 = CRCGIV3_TA; RenderTarget1 = CRCGIV3_Mom; RenderTarget2 = CRCGIV3_Age; }
    pass Atrous0      { VertexShader = PostProcessVS; PixelShader = PS_Atrous0;      RenderTarget0 = CRCGIV3_DenTmp; }
    pass Atrous1      { VertexShader = PostProcessVS; PixelShader = PS_Atrous1;      RenderTarget0 = CRCGIV3_DenTmp2; }
    pass Atrous2      { VertexShader = PostProcessVS; PixelShader = PS_Atrous2;      RenderTarget0 = CRCGIV3_DenTmp; }
    pass Atrous3      { VertexShader = PostProcessVS; PixelShader = PS_Atrous3;      RenderTarget0 = CRCGIV3_DenTmp2; }
    pass Atrous4      { VertexShader = PostProcessVS; PixelShader = PS_Atrous4;      RenderTarget = CRCGIV3_Den; }
#if CRCGI_CANVAS_MARGIN > 0
    pass CopyCanvas   { VertexShader = PostProcessVS; PixelShader = PS_CopyCanvas;   RenderTarget0 = CRCGIV3_CanvasPrev; RenderTarget1 = CRCGIV3_CanvasZPrev; }
#endif
    pass CopySkyMap   { VertexShader = PostProcessVS; PixelShader = PS_CopySkyMap;   RenderTarget = CRCGIV3_SkyMapPrev; }
    pass ContactVB    { VertexShader = PostProcessVS; PixelShader = PS_ContactVB;    RenderTarget = CRCGIV3_ContactVB; }
    pass Contact      { VertexShader = PostProcessVS; PixelShader = PS_Contact;      RenderTarget = CRCGIV3_ContactAcc; }
#if CRCGI_SHADOW_DENOISER == 1
    pass ContactFilter { VertexShader = PostProcessVS; PixelShader = PS_ContactFilter; RenderTarget = CRCGIV3_ContactFilt; }
#else
    pass ContactTemporal { VertexShader = PostProcessVS; PixelShader = PS_ContactTemporal; RenderTarget = CRCGIV3_ContactTemporal; }
    pass ContactBH    { VertexShader = PostProcessVS; PixelShader = PS_ContactBH;    RenderTarget = CRCGIV3_ContactT1; }
    pass ContactBV    { VertexShader = PostProcessVS; PixelShader = PS_ContactBV;    RenderTarget = CRCGIV3_ContactT2; }
#endif
    pass Composite    { VertexShader = PostProcessVS; PixelShader = PS_Composite; }
#if CRCGI_EDGE_AA
    pass EdgeAABlend  { VertexShader = PostProcessVS; PixelShader = PS_EdgeAABlend; }   // last: after everything is composited
#endif

    // ---- History persistence (end of frame) ----
    pass KeepGeo      { VertexShader = PostProcessVS; PixelShader = PS_KeepGeo;  RenderTarget = CRCGIV3_GeoPrev; }
    pass KeepLuma     { VertexShader = PostProcessVS; PixelShader = PS_KeepLuma; RenderTarget = CRCGIV3_LumaPrev; }
    pass KeepCam      { VertexShader = PostProcessVS; PixelShader = PS_KeepCam;  RenderTarget = CRCGIV3_CamStatePrev; }
    pass KeepTA       { VertexShader = PostProcessVS; PixelShader = PS_KeepTA;   RenderTarget = CRCGIV3_Hist; }
    pass KeepMom      { VertexShader = PostProcessVS; PixelShader = PS_KeepMom;  RenderTarget = CRCGIV3_MomPrev; }
    pass KeepAge      { VertexShader = PostProcessVS; PixelShader = PS_KeepAge;  RenderTarget = CRCGIV3_AgePrev; }
    pass KeepHC1      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC1;  RenderTarget = CRCGIV3_HC1; }
    pass KeepHC2      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC2;  RenderTarget = CRCGIV3_HC2; }
    pass KeepHC3      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC3;  RenderTarget = CRCGIV3_HC3; }
    #if CRCGI_CASCADES >= 5
    pass KeepHC4      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC4;  RenderTarget = CRCGIV3_HC4; }
    #endif
    #if CRCGI_CASCADES >= 6
    pass KeepHC5      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC5;  RenderTarget = CRCGIV3_HC5; }
    #endif
#if CRCGI_SHADOW_DENOISER == 1
    pass KeepShadow   { VertexShader = PostProcessVS; PixelShader = PS_KeepShadow; RenderTarget = CRCGIV3_ContactFiltPrev; }
#else
    pass KeepShadow   { VertexShader = PostProcessVS; PixelShader = PS_KeepShadow; RenderTarget = CRCGIV3_ContactHist; }
#endif
}

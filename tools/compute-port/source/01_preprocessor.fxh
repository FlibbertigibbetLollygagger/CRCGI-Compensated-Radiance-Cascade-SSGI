//! Preprocessor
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
    #define CRCGI_CANVAS_MARGIN 50       // off-screen canvas border on each side, in percent of the screen (0 = no canvas, 50 = default)
#endif

#ifndef CRCGI_SECONDARY_DIVISOR
    #define CRCGI_SECONDARY_DIVISOR 2    // multibounce map: 0 = the exact per-hit multibounce read (no map); 1, 2 (default, half), 4 = a map
                                          // rendered at the effect resolution divided by this value
#endif

#ifndef CRCGI_OCCLUSION_DIVISOR
    #define CRCGI_OCCLUSION_DIVISOR 2      // the Occlusion's bitmask pass, of the screen: 2 (default) = half resolution, 1 = full, 4 = quarter;
                                          // 0 = the effect resolution (follows CRCGI_RESOLUTION_DIVISOR)
#endif
#ifndef CRCGI_OCCLUSION_BLUR_STEP
    #define CRCGI_OCCLUSION_BLUR_STEP 2    // nominal spacing in screen pixels, at least one occlusion texel
#endif
#ifndef CRCGI_ADVANCED_SETTINGS
    #define CRCGI_ADVANCED_SETTINGS 0   // 1 = also show the settings tagged (ADV); 0 (default) = hide them (their values still apply)
#endif
#ifndef CRCGI_EXPERT_MODE
    #define CRCGI_EXPERT_MODE 0         // 1 = show every setting, also those tagged (EXPERT): the calibration of the pipeline itself
#endif

// Optimization switches (the add-on's Optimization Helper tab sets them; each one is independent, and 0 runs the baseline code).
// Default optimizations, on by default:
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
#ifndef CRCGI_PACK_CASCADES
    #define CRCGI_PACK_CASCADES 1        // cascade textures sized per level (less padding, less memory); compute add-on only
#endif
#ifndef CRCGI_TILE_EDGE_AA
    #define CRCGI_TILE_EDGE_AA 1         // the edge blend skips 8 x 8 tiles without silhouettes (always on: same picture, less work)
#endif
// Optional, off by default:
#ifndef CRCGI_SHARE_PROBE_DATA
    #define CRCGI_SHARE_PROBE_DATA 0     // cascade probe and parent frames shared in group-shared memory
#endif
#ifndef CRCGI_TILE_FLOW
    #define CRCGI_TILE_FLOW 0            // motion search reads its luminance and depth from group-shared tiles
#endif
#ifndef CRCGI_TILE_ATROUS
    #define CRCGI_TILE_ATROUS 0          // the first two GI denoise passes read from group-shared tiles
#endif
#ifndef CRCGI_ROW_GROUPS
    #define CRCGI_ROW_GROUPS 0           // the full-resolution and contact passes run 16 x 4 thread groups instead of 8 x 8
#endif
#ifndef CRCGI_FP16
    #define CRCGI_FP16 0                 // 1 = the compute kernels keep colour and light sums in 16-bit floats where the GPU supports it
#endif

#ifndef CRCGI_EDGE_AA
    #define CRCGI_EDGE_AA 1              // 1 (default) = edge anti-aliasing of depth silhouettes after the composite; 0 = its passes are removed
#endif

#ifndef BUFFER_COLOR_SPACE
    #define BUFFER_COLOR_SPACE 1         // set by ReShade 5.1+: 1 sRGB, 2 scRGB, 3 HDR10 PQ, 4 HLG
#endif

#define RC_HALF_W   (BUFFER_WIDTH / CRCGI_RESOLUTION_DIVISOR)
#define RC_HALF_H   (BUFFER_HEIGHT / CRCGI_RESOLUTION_DIVISOR)
#if CRCGI_OCCLUSION_DIVISOR > 0
    #define CT_DIV  CRCGI_OCCLUSION_DIVISOR
#else
    #define CT_DIV  CRCGI_RESOLUTION_DIVISOR
#endif
// The divisors are powers of two: each value has its own compiled kernels (cached by the add-on), and the textures of one level
// divide evenly into the next.
#if CRCGI_RESOLUTION_DIVISOR != 1 && CRCGI_RESOLUTION_DIVISOR != 2 && CRCGI_RESOLUTION_DIVISOR != 4
    #error "CRCGI_RESOLUTION_DIVISOR: 1 (full), 2 (half) or 4 (quarter, the default)"
#endif
#if CRCGI_OCCLUSION_DIVISOR != 0 && CRCGI_OCCLUSION_DIVISOR != 1 && CRCGI_OCCLUSION_DIVISOR != 2 && CRCGI_OCCLUSION_DIVISOR != 4
    #error "CRCGI_OCCLUSION_DIVISOR: 0 (follow CRCGI_RESOLUTION_DIVISOR), 1, 2 (the default) or 4"
#endif
#if CRCGI_SECONDARY_DIVISOR != 0 && CRCGI_SECONDARY_DIVISOR != 1 && CRCGI_SECONDARY_DIVISOR != 2 && CRCGI_SECONDARY_DIVISOR != 4
    #error "CRCGI_SECONDARY_DIVISOR: 0 (no map), 1, 2 (the default) or 4"
#endif
#define CT_W        (BUFFER_WIDTH / CT_DIV)
#define CT_H        (BUFFER_HEIGHT / CT_DIV)
// The full-resolution geometry (GeoFull) is kept at half the screen on each axis (at least 1): every texel holds the normal and
// thin mark of one screen pixel (GeoSource: one of each 2 x 2), computed from that pixel's own full-resolution neighbours.
#if BUFFER_WIDTH >= 2
    #define GEO_W   (BUFFER_WIDTH / 2)
#else
    #define GEO_W   1
#endif
#if BUFFER_HEIGHT >= 2
    #define GEO_H   (BUFFER_HEIGHT / 2)
#else
    #define GEO_H   1
#endif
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
// per level, so they are kept out of the pixel-shader build, whose preprocessor limits macro expansion depth (there the switch
// does nothing and every level keeps the full atlas).
#if CRCGI_PACK_CASCADES && defined(CRCGI_COMPUTE_KERNEL)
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
static const float2 CT_SIZE      = float2(CT_W, CT_H);          // occlusion bitmask buffer (the Occlusion)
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
// The compute add-on's GI checkerboard flag is supplied through the compute constant buffer. The
// pixel-shader build does not checkerboard.
#ifndef CRCGI_COMPUTE_KERNEL
    #define CRCGI_OptimizationFlags 0u
#endif

// CRCGI_FP16: the colour sums of the filters (the GI's a-trous and upsample, the Occlusion's blur) as 16-bit floats in the compute
// kernels. min16float is a precision hint: GPUs with fast 16-bit maths use it, the others (and Direct3D 11 drivers without it) run
// 32 bits, so it never fails to compile. Depth, positions, UVs, the camera, weights and variances stay 32-bit everywhere, and the
// pixel-shader build (ReShade FX has no 16-bit types) always uses float.
#if CRCGI_FP16 && defined(CRCGI_COMPUTE_KERNEL)
    #define rc_float  min16float
    #define rc_float3 min16float3
    #define rc_float4 min16float4
#else
    #define rc_float  float
    #define rc_float3 float3
    #define rc_float4 float4
#endif


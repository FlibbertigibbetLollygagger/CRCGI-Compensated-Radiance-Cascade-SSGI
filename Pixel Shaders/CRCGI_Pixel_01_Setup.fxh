#include "ReShade.fxh"

// ----------------------------------------------------------------------------
// Preprocessor tunables (ReShade's "Preprocessor definitions"; the effect reloads when changed)
// ----------------------------------------------------------------------------

#ifndef CRCGI_RESOLUTION_DIVISOR
    #define CRCGI_RESOLUTION_DIVISOR 4   // effect resolution (GI, cascades, denoise): 1 = full, 2 = half, 4 = quarter (default); powers of two
#endif
#ifndef CRCGI_PROBE_DENSITY
    #define CRCGI_PROBE_DENSITY 100      // cascade probes per screen area, in percent: 100 (default), 125, 150 or 200, at any effect resolution
#endif
#ifndef CRCGI_CASCADES
    #define CRCGI_CASCADES 6             // 4 to 8 cascades, 6 by default. Each extra cascade adds a farther range (more rays, more memory)
#endif
#ifndef CRCGI_CANVAS_MARGIN
    #define CRCGI_CANVAS_MARGIN 50       // off-screen canvas border on each side, in percent of the screen (0 = no canvas, 50 = default)
#endif

#ifndef CRCGI_SECONDARY_DIVISOR
    #define CRCGI_SECONDARY_DIVISOR 2    // multibounce map: 0 = the exact per-hit multibounce read (no map); 1, 2 (default, half), 4 = a map
                                          // rendered at the effect resolution divided by this value
#endif

#ifndef CRCGI_GI_CHECKERBOARD
    #define CRCGI_GI_CHECKERBOARD 1      // 1 (default) = the far cascades trace half of their probes per frame, in a checkerboard; 0 = all of them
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
#define CT_TILES_W  ((RC_HALF_W + 7) / 8)
#define CT_TILES_H  ((RC_HALF_H + 7) / 8)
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
// Directions per probe axis in cascade 1 (the nearest); each farther cascade doubles it.
#define RC_BASE_TILE 2
// The probe grid: cascade 1 has one probe per 2 x 2 grid texels. At Probe Density 100 the grid is the effect resolution; above it
// the grid alone grows (both axes by the square root of the density), so the probes sit closer together and trace more rays while
// the geometry, the gathered light and the denoise stay at the effect resolution.
#if CRCGI_PROBE_DENSITY == 100
    #define RC_GRID_AXIS 1000
#elif CRCGI_PROBE_DENSITY == 125
    #define RC_GRID_AXIS 1118
#elif CRCGI_PROBE_DENSITY == 150
    #define RC_GRID_AXIS 1225
#elif CRCGI_PROBE_DENSITY == 200
    #define RC_GRID_AXIS 1414
#else
    #error "CRCGI_PROBE_DENSITY: 100 (the default), 125, 150 or 200"
#endif
#define RC_GRID_W   ((RC_HALF_W * RC_GRID_AXIS) / 1000)
#define RC_GRID_H   ((RC_HALF_H * RC_GRID_AXIS) / 1000)
#if CRCGI_CASCADES < 4 || CRCGI_CASCADES > 8
    #error "CRCGI_CASCADES: 4, 5, 6 (the default), 7 or 8"
#endif
#if CRCGI_CASCADES >= 8
    #define RC_PAD  256                                             // largest probe tile (cascade 8)
#elif CRCGI_CASCADES == 7
    #define RC_PAD  128                                             // largest probe tile (cascade 7)
#elif CRCGI_CASCADES == 6
    #define RC_PAD  64                                              // largest probe tile (cascade 6)
#elif CRCGI_CASCADES == 5
    #define RC_PAD  32                                              // largest probe tile (cascade 5)
#else
    #define RC_PAD  16                                              // largest probe tile (cascade 4)
#endif
#define RC_TEX_W    (((RC_GRID_W + RC_PAD - 1) / RC_PAD) * RC_PAD)
#define RC_TEX_H    (((RC_GRID_H + RC_PAD - 1) / RC_PAD) * RC_PAD)
#define RC_PI       3.14159265359

static const float2 RC_SIZE      = float2(RC_HALF_W, RC_HALF_H);
static const float2 RC_GRID      = float2(RC_GRID_W, RC_GRID_H);
static const float2 CASC_SIZE    = float2(RC_TEX_W, RC_TEX_H);
// Cascade atlas sizes. CRCGI_PACK_CASCADES (compute add-on only) trims each level to the probes it reads; the expressions nest
// per level, so they are kept out of the pixel-shader build, whose preprocessor limits macro expansion depth (there the switch
// does nothing and every level keeps the full atlas).
#if CRCGI_PACK_CASCADES && defined(CRCGI_COMPUTE_KERNEL)
#define RC_PROBES_W0 (CRCGI_PACK_CASCADES && ((2 * RC_GRID_W + 3 * 2) / (2 * 2) + 1) < (RC_TEX_W / 2) ? ((2 * RC_GRID_W + 3 * 2) / (2 * 2) + 1) : (RC_TEX_W / 2))
#define RC_ATLAS_W0 (RC_PROBES_W0 * 2)
#define RC_PROBES_H0 (CRCGI_PACK_CASCADES && ((2 * RC_GRID_H + 3 * 2) / (2 * 2) + 1) < (RC_TEX_H / 2) ? ((2 * RC_GRID_H + 3 * 2) / (2 * 2) + 1) : (RC_TEX_H / 2))
#define RC_ATLAS_H0 (RC_PROBES_H0 * 2)
#define RC_PROBES_W1 (CRCGI_PACK_CASCADES && (((2 * RC_GRID_W + 1 * 4) / (2 * 4) + 1) > ((RC_PROBES_W0 + 2) / 2) ? ((2 * RC_GRID_W + 1 * 4) / (2 * 4) + 1) : ((RC_PROBES_W0 + 2) / 2)) < (RC_TEX_W / 4) ? (((2 * RC_GRID_W + 1 * 4) / (2 * 4) + 1) > ((RC_PROBES_W0 + 2) / 2) ? ((2 * RC_GRID_W + 1 * 4) / (2 * 4) + 1) : ((RC_PROBES_W0 + 2) / 2)) : (RC_TEX_W / 4))
#define RC_ATLAS_W1 (RC_PROBES_W1 * 4)
#define RC_PROBES_H1 (CRCGI_PACK_CASCADES && (((2 * RC_GRID_H + 1 * 4) / (2 * 4) + 1) > ((RC_PROBES_H0 + 2) / 2) ? ((2 * RC_GRID_H + 1 * 4) / (2 * 4) + 1) : ((RC_PROBES_H0 + 2) / 2)) < (RC_TEX_H / 4) ? (((2 * RC_GRID_H + 1 * 4) / (2 * 4) + 1) > ((RC_PROBES_H0 + 2) / 2) ? ((2 * RC_GRID_H + 1 * 4) / (2 * 4) + 1) : ((RC_PROBES_H0 + 2) / 2)) : (RC_TEX_H / 4))
#define RC_ATLAS_H1 (RC_PROBES_H1 * 4)
#define RC_PROBES_W2 (CRCGI_PACK_CASCADES && (((2 * RC_GRID_W + 1 * 8) / (2 * 8) + 1) > ((RC_PROBES_W1 + 2) / 2) ? ((2 * RC_GRID_W + 1 * 8) / (2 * 8) + 1) : ((RC_PROBES_W1 + 2) / 2)) < (RC_TEX_W / 8) ? (((2 * RC_GRID_W + 1 * 8) / (2 * 8) + 1) > ((RC_PROBES_W1 + 2) / 2) ? ((2 * RC_GRID_W + 1 * 8) / (2 * 8) + 1) : ((RC_PROBES_W1 + 2) / 2)) : (RC_TEX_W / 8))
#define RC_ATLAS_W2 (RC_PROBES_W2 * 8)
#define RC_PROBES_H2 (CRCGI_PACK_CASCADES && (((2 * RC_GRID_H + 1 * 8) / (2 * 8) + 1) > ((RC_PROBES_H1 + 2) / 2) ? ((2 * RC_GRID_H + 1 * 8) / (2 * 8) + 1) : ((RC_PROBES_H1 + 2) / 2)) < (RC_TEX_H / 8) ? (((2 * RC_GRID_H + 1 * 8) / (2 * 8) + 1) > ((RC_PROBES_H1 + 2) / 2) ? ((2 * RC_GRID_H + 1 * 8) / (2 * 8) + 1) : ((RC_PROBES_H1 + 2) / 2)) : (RC_TEX_H / 8))
#define RC_ATLAS_H2 (RC_PROBES_H2 * 8)
#define RC_PROBES_W3 (CRCGI_PACK_CASCADES && (((2 * RC_GRID_W + 1 * 16) / (2 * 16) + 1) > ((RC_PROBES_W2 + 2) / 2) ? ((2 * RC_GRID_W + 1 * 16) / (2 * 16) + 1) : ((RC_PROBES_W2 + 2) / 2)) < (RC_TEX_W / 16) ? (((2 * RC_GRID_W + 1 * 16) / (2 * 16) + 1) > ((RC_PROBES_W2 + 2) / 2) ? ((2 * RC_GRID_W + 1 * 16) / (2 * 16) + 1) : ((RC_PROBES_W2 + 2) / 2)) : (RC_TEX_W / 16))
#define RC_ATLAS_W3 (RC_PROBES_W3 * 16)
#define RC_PROBES_H3 (CRCGI_PACK_CASCADES && (((2 * RC_GRID_H + 1 * 16) / (2 * 16) + 1) > ((RC_PROBES_H2 + 2) / 2) ? ((2 * RC_GRID_H + 1 * 16) / (2 * 16) + 1) : ((RC_PROBES_H2 + 2) / 2)) < (RC_TEX_H / 16) ? (((2 * RC_GRID_H + 1 * 16) / (2 * 16) + 1) > ((RC_PROBES_H2 + 2) / 2) ? ((2 * RC_GRID_H + 1 * 16) / (2 * 16) + 1) : ((RC_PROBES_H2 + 2) / 2)) : (RC_TEX_H / 16))
#define RC_ATLAS_H3 (RC_PROBES_H3 * 16)
#define RC_PROBES_W4 (CRCGI_PACK_CASCADES && (((2 * RC_GRID_W + 1 * 32) / (2 * 32) + 1) > ((RC_PROBES_W3 + 2) / 2) ? ((2 * RC_GRID_W + 1 * 32) / (2 * 32) + 1) : ((RC_PROBES_W3 + 2) / 2)) < (RC_TEX_W / 32) ? (((2 * RC_GRID_W + 1 * 32) / (2 * 32) + 1) > ((RC_PROBES_W3 + 2) / 2) ? ((2 * RC_GRID_W + 1 * 32) / (2 * 32) + 1) : ((RC_PROBES_W3 + 2) / 2)) : (RC_TEX_W / 32))
#define RC_ATLAS_W4 (RC_PROBES_W4 * 32)
#define RC_PROBES_H4 (CRCGI_PACK_CASCADES && (((2 * RC_GRID_H + 1 * 32) / (2 * 32) + 1) > ((RC_PROBES_H3 + 2) / 2) ? ((2 * RC_GRID_H + 1 * 32) / (2 * 32) + 1) : ((RC_PROBES_H3 + 2) / 2)) < (RC_TEX_H / 32) ? (((2 * RC_GRID_H + 1 * 32) / (2 * 32) + 1) > ((RC_PROBES_H3 + 2) / 2) ? ((2 * RC_GRID_H + 1 * 32) / (2 * 32) + 1) : ((RC_PROBES_H3 + 2) / 2)) : (RC_TEX_H / 32))
#define RC_ATLAS_H4 (RC_PROBES_H4 * 32)
#define RC_PROBES_W5 (CRCGI_PACK_CASCADES && (((2 * RC_GRID_W + 1 * 64) / (2 * 64) + 1) > ((RC_PROBES_W4 + 2) / 2) ? ((2 * RC_GRID_W + 1 * 64) / (2 * 64) + 1) : ((RC_PROBES_W4 + 2) / 2)) < (RC_TEX_W / 64) ? (((2 * RC_GRID_W + 1 * 64) / (2 * 64) + 1) > ((RC_PROBES_W4 + 2) / 2) ? ((2 * RC_GRID_W + 1 * 64) / (2 * 64) + 1) : ((RC_PROBES_W4 + 2) / 2)) : (RC_TEX_W / 64))
#define RC_ATLAS_W5 (RC_PROBES_W5 * 64)
#define RC_PROBES_H5 (CRCGI_PACK_CASCADES && (((2 * RC_GRID_H + 1 * 64) / (2 * 64) + 1) > ((RC_PROBES_H4 + 2) / 2) ? ((2 * RC_GRID_H + 1 * 64) / (2 * 64) + 1) : ((RC_PROBES_H4 + 2) / 2)) < (RC_TEX_H / 64) ? (((2 * RC_GRID_H + 1 * 64) / (2 * 64) + 1) > ((RC_PROBES_H4 + 2) / 2) ? ((2 * RC_GRID_H + 1 * 64) / (2 * 64) + 1) : ((RC_PROBES_H4 + 2) / 2)) : (RC_TEX_H / 64))
#define RC_ATLAS_H5 (RC_PROBES_H5 * 64)
#else
#define RC_PROBES_W0 (RC_TEX_W / 2)
#define RC_ATLAS_W0 (RC_PROBES_W0 * 2)
#define RC_PROBES_H0 (RC_TEX_H / 2)
#define RC_ATLAS_H0 (RC_PROBES_H0 * 2)
#define RC_PROBES_W1 (RC_TEX_W / 4)
#define RC_ATLAS_W1 (RC_PROBES_W1 * 4)
#define RC_PROBES_H1 (RC_TEX_H / 4)
#define RC_ATLAS_H1 (RC_PROBES_H1 * 4)
#define RC_PROBES_W2 (RC_TEX_W / 8)
#define RC_ATLAS_W2 (RC_PROBES_W2 * 8)
#define RC_PROBES_H2 (RC_TEX_H / 8)
#define RC_ATLAS_H2 (RC_PROBES_H2 * 8)
#define RC_PROBES_W3 (RC_TEX_W / 16)
#define RC_ATLAS_W3 (RC_PROBES_W3 * 16)
#define RC_PROBES_H3 (RC_TEX_H / 16)
#define RC_ATLAS_H3 (RC_PROBES_H3 * 16)
#define RC_PROBES_W4 (RC_TEX_W / 32)
#define RC_ATLAS_W4 (RC_PROBES_W4 * 32)
#define RC_PROBES_H4 (RC_TEX_H / 32)
#define RC_ATLAS_H4 (RC_PROBES_H4 * 32)
#define RC_PROBES_W5 (RC_TEX_W / 64)
#define RC_ATLAS_W5 (RC_PROBES_W5 * 64)
#define RC_PROBES_H5 (RC_TEX_H / 64)
#define RC_ATLAS_H5 (RC_PROBES_H5 * 64)
#endif
// Cascades 7 and 8 keep the full atlas: their few probes leave nothing to trim, and nesting the expressions two levels deeper would
// make them 36 times as long.
#define RC_PROBES_W6 (RC_TEX_W / 128)
#define RC_ATLAS_W6 (RC_PROBES_W6 * 128)
#define RC_PROBES_H6 (RC_TEX_H / 128)
#define RC_ATLAS_H6 (RC_PROBES_H6 * 128)
#define RC_PROBES_W7 (RC_TEX_W / 256)
#define RC_ATLAS_W7 (RC_PROBES_W7 * 256)
#define RC_PROBES_H7 (RC_TEX_H / 256)
#define RC_ATLAS_H7 (RC_PROBES_H7 * 256)
#define RC_P0_W     RC_PROBES_W0
#define RC_P0_H     RC_PROBES_H0
static const float2 P0_SIZE      = float2(RC_P0_W, RC_P0_H);
static const int2   RC_MAX_TEXEL = int2(RC_HALF_W - 1, RC_HALF_H - 1);
static const float  RES_SCALE    = BUFFER_HEIGHT / 1440.0;      // internal only: the cascade layout's travel unit (no setting uses it)
static const float  RC_DENSITY   = float(RC_GRID_W) / float(RC_HALF_W);   // grid texels per cascade texel along an axis (1 at Probe Density 100)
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

// The world-space canvas: a cube map around the camera, six faces of CUBE_FACE^2 texels side by side (3 x 2), about half the effect
// resolution's detail. It covers every direction, so nothing leaves it by turning away. 1 x 1 without a canvas.
#if CRCGI_CANVAS_MARGIN > 0
    #if RC_HALF_H < 384
        #define CUBE_FACE RC_HALF_H
    #else
        #define CUBE_FACE 384
    #endif
#else
    #define CUBE_FACE 1
#endif
#define CUBE_W      (3 * CUBE_FACE)
#define CUBE_H      (2 * CUBE_FACE)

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
// Bit 1: the far cascades trace half of their probes per frame, in a checkerboard. The compute add-on supplies the flags through the
// compute constant buffer (a switch without a reload); the pixel-shader build has a preprocessor definition for it.
#define CRCGI_OptimizationFlags uint(CRCGI_GI_CHECKERBOARD)

// The pixel build needs Shader Model 4: the occlusion is a 32-bit mask (Direct3D 9 has no bitwise operations), and the settings alone take
// more than the 224 constants a Direct3D 9 pixel shader has. Without this the compiler stops at a register number (X4509).
#if defined(__RENDERER__) && !defined(CRCGI_COMPUTE_KERNEL)
    #if __RENDERER__ < 0xa000
        #error "CRCGI needs Direct3D 10 or newer. For a Direct3D 8 or 9 game, put DXVK next to it and install ReShade for Vulkan."
    #endif
#endif

// CRCGI_FP16: colour, normals, edge weights and visibility as 16-bit floats in the hot loops of the compute kernels: the motion search,
// the cascades' rays and history, the probe averages and the gather, the GI's history, denoise and upsample, the Occlusion's
// history, blur, surround and upsample.
// Everything between a texture read and the sum it goes into is 16-bit, so no conversion is paid in between. min16float is a precision
// hint: GPUs with 16-bit maths use it, the others (and Direct3D 11 drivers without it) run 32 bits, so it never fails to compile.
// Depth, positions, UVs, the camera, variances, the tone curves and the cascade directions stay 32-bit everywhere (16 bits cannot hold
// them), so do sums of weights that are divided by (a small one would round to zero) and local arrays (16-bit ones came back wrong on
// Direct3D 11 in the merge), and the pixel-shader build (ReShade FX has no 16-bit types) always uses float.
#if CRCGI_FP16 && defined(CRCGI_COMPUTE_KERNEL)
    #define rc_float  min16float
    #define rc_float2 min16float2
    #define rc_float3 min16float3
    #define rc_float4 min16float4
#else
    #define rc_float  float
    #define rc_float2 float2
    #define rc_float3 float3
    #define rc_float4 float4
#endif

// ============================================================================
// SECTION: Setup
// Set once per game: field of view and sky, and how strong the GI is and how it is added to the image.
// ============================================================================

uniform float FieldOfView <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 30.0; ui_max = 150.0;
    ui_label = "Vertical Field of View";
    ui_tooltip = "The game's VERTICAL field of view in degrees (convert it if the game only shows a horizontal\none). Positions, normals and the paths rays take are rebuilt from depth with it.\nCheck it in Shader View > Normals: a flat wall must be one even colour. Speckled or striped\nnormals mean the value is wrong.";
> = 60.0;

uniform int AutoFOV <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off (use the slider)\0Estimate from camera turns\0";
    ui_label = "Automatic Field of View";
    ui_tooltip = "Measures the field of view from how the picture moves while the camera turns: a turn moves\nthe screen's edges further than its middle, by an amount that depends only on the field of\nview.\nIt starts from Vertical Field of View and follows zooms and FOV changes while the camera\nturns.\nWhile the camera stands still or only moves sideways, and after a camera cut, it keeps the\nlast value it measured. Moving the Vertical Field of View slider starts it again from the\nslider.\nSee Shader View > Field of View Estimate.";
> = 1;

uniform float AutoFOVResponse <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Automatic FOV Response (ADV)";
    ui_tooltip = "How quickly the automatic field of view follows a change (a zoom, aiming down sights).\nHigher = follows within fewer frames of turning, but more of each measurement's noise shows.\n0 = it no longer changes once it has settled.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.8;

uniform float AutoFOVStrictness <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Automatic FOV Strictness (ADV)";
    ui_tooltip = "Which measurements are used at all: one whose own uncertainty is larger than 50 % of the\nvalue (at 0) down to 5 % (at 1) is ignored.\nRaise it if the estimate jumps while things move on screen; lower it if it never moves.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float SkyDepthThreshold <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.0; ui_step = 0.0001;
    ui_label = "Sky Rejection Depth";
    ui_tooltip = "Linear depth (0 = camera, 1 = far plane) where the sky starts. Pixels at or beyond it get no\nGI, give no bounce, and rays pass through them.\nCheck it in Shader View > Linear Depth: the sky must be clearly separate from the terrain.\nToo low: far terrain is treated as sky and gets no GI. Too high (or the game's depth never\nreaches 1): the sky edge gets lit.\nGames spread depth very differently. With a long draw distance (racing, flight) the horizon\ncan sit at 0.99 or more, so set this just above it (Ctrl+click the slider to type a value\nsuch as 0.9995).";
> = 1.0;

uniform float Intensity <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 8.0;
    ui_label = "GI Intensity";
    ui_tooltip = "Master level of the GI that is added to the image. At 0 no indirect light is added.\nOcclusion can still run. Raise it to add bounce light. Debug views can force GI passes.\nDebug View > GI Only shows the light by itself (it ignores this slider and uses Debug Gain),\nso you can judge the light before you add it.\nEvery other slider shapes the light, this one scales the result: set it last.";
> = 1.0;



uniform float DarkSurfacesBlock <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.01;
    ui_label = "Dark Surface Light Absorption";
    ui_tooltip = "How much light dark surfaces soak up instead of passing on: the darker a surface, the\nthicker its hit band, so rays that pass behind a dark object (armour, rock faces, shadowed\nbark) are blocked by it instead of picking up the bright light behind it. Dark objects then\ndarken their surroundings. 0 = off, higher = stronger.\nWhat counts as dark is set by Surface Bounce Threshold. The thicker band is still limited by\nMax Hit Thickness.";
> = 0.3;

uniform float DarkAreaBoost <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Dark Area Boost (ADV)";
    ui_tooltip = "Extra GI on surfaces that are dark compared to the rest of the screen (shadows, interiors).\n0 = off. Raising it lifts dark areas; too much turns shadows into flat grey.\nWhat counts as dark is set by Dark Area Threshold, which does nothing while this is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float DarkAreaThreshold <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Dark Area Threshold (ADV)";
    ui_tooltip = "What counts as dark for Dark Area Boost, relative to the average brightness of the screen\n(measured every frame, so it follows day and night without retuning).\nLower = only the darkest surfaces get the boost. Higher = more of the screen counts as dark.\nDoes nothing while Dark Area Boost is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float GIHeadroomRolloff <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Highlight Rolloff (added light only) (ADV)";
    ui_tooltip = "Eases the added GI toward white instead of letting it clip in bright areas (the game's own\nimage is never changed). 0 = plain add, 1 = full easing. In HDR the ceiling is HDR Peak\nBrightness.\nIt limits a plain sum, so it only acts while Added Light Response (HDR & Color Range) is\nbelow 1, and fades out toward it. Rolloff Minimum Headroom sets the least room it assumes.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float HeadroomFloor <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.001; ui_max = 0.2;
    ui_label = "Rolloff Minimum Headroom (ADV)";
    ui_tooltip = "The least room Highlight Rolloff assumes above a pixel, so pixels that are already bright\nstill receive a little GI. Raise it if highlights look flat, lower it to protect them more.\nAdded Light Response uses it too.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.16;

// ============================================================================
// SECTION: Tonemapper Conversion
// Optional: undo the game's tonemapper and apply another (SDR).
// ============================================================================

uniform bool ConvertTonemapper <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_label = "Convert Tonemapper (ADV)";
    ui_tooltip = "Undoes the Input Tonemapper on the game's image, applies the Output Tonemapper instead, then\nadds the GI on top. SDR only (ignored in HDR). Off = the GI is added to the untouched image.\nTurn it on only if you want a different curve. If the picture changes while Output\nTonemapper equals Input Tonemapper, the input curve is wrong.\nWhile it is off, everything else in this section does nothing, except that the Input\nTonemapper still shapes HDR Light Pickup.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = false;

uniform int GameTonemap <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Reinhard\0ACES filmic (modern games)\0None (plain SDR)\0ACES 2.0 (modern games)\0AgX\0Gran Turismo 7\0Uncharted 2 / Hable filmic\0ACES (Hill fit, many games)\0Uchimura (Gran Turismo Sport)\0";
    ui_label = "Input Tonemapper (the game's) (ADV)";
    ui_tooltip = "The curve the game used to turn its light into the image, undone first. Nothing is detected,\npick the one that matches the game: ACES filmic or ACES 2.0 for most modern games, AgX for\ngames using that transform, Uncharted 2 / Hable for many last-generation games, ACES (Hill\nfit) for engines that use that fit, Uchimura for Gran Turismo Sport.\nUsed by Convert Tonemapper and by HDR Light Pickup. This curve always uses its published\nsettings, only the Output Tonemapper has tunables. ACES 2.0 uses simplified colour handling\nand the Gran Turismo 7 inverse is approximate for saturated colours.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform int OutputTonemap <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Reinhard\0ACES filmic (modern games)\0None (plain SDR)\0ACES 2.0 (modern games)\0AgX\0Gran Turismo 7\0Uncharted 2 / Hable filmic\0ACES (Hill fit, many games)\0Uchimura (Gran Turismo Sport)\0";
    ui_label = "Output Tonemapper (ADV)";
    ui_tooltip = "The curve applied once the Input Tonemapper is undone. To compare matching curves,\nneutralize exposure, contrast, saturation and dither first. Clipping and approximate\ninverses can still alter colors. Only used while Convert Tonemapper is on.\nThe tunables below this one only act on the curve picked here.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform bool MatchMidGrey <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_label = "Match Mid-Grey (ADV)";
    ui_tooltip = "Tonemappers put mid grey at very different brightness. On: the light is scaled so mid grey\nlands where the Input Tonemapper put it, and only the contrast, highlight roll-off and\ncolour of the new curve change. Off: the curve is applied as it is and the overall\nbrightness shifts with it. Only used while Convert Tonemapper is on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform bool KeepClippedWhites <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_label = "Keep Clipped Whites (ADV)";
    ui_tooltip = "Pixels that are white in the game's image stay at least that white after the conversion.\nSome curves (AgX, ACES 2.0) do not reach white from the light level the inverse gives a\nclipped pixel, which would leave clipped highlights slightly grey. Only used while Convert\nTonemapper is on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform bool PickupAfterConversion <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_label = "Light Rays Pick Up After Conversion (ADV)";
    ui_tooltip = "Rays pick up the image after the tonemapper conversion (on) or the game's original image\n(off). Does nothing while Convert Tonemapper is off or in HDR. On costs one conversion per\neffect texel.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float TMDither <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Output Dither (levels) (ADV)";
    ui_tooltip = "Noise of this many 8-bit levels added to the final colour while Convert Tonemapper is on.\nUndoing and re-applying a curve stretches dark gradients, which shows as banding. Raise it\nif you see banding in dark gradients, too high shows as fine noise. 0 = off.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float InputExposure <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -3.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Input Exposure (EV) (ADV)";
    ui_tooltip = "How many stops brighter than standard the game fed light into its curve. It only moves where\nmid grey sits on the Input Tonemapper, which shifts where the new curve's highlight roll-off\nstarts relative to mid grey. Only matters with Match Mid-Grey on. 0 = standard, leave it\nunless mid grey looks wrong.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float OutputExposure <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -3.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Output Exposure (EV) (ADV)";
    ui_tooltip = "Stops added to the scene light before the Output Tonemapper, on top of Match Mid-Grey. A\ntaste control for the overall brightness of the converted image. Only used while Convert\nTonemapper is on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float OutputContrast <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Output Contrast (ADV)";
    ui_tooltip = "Contrast around mid grey before the Output Tonemapper: above 1 darks get darker and brights\nbrighter, below 1 the opposite. Mid grey stays where it is. 1 = off. Only used while Convert\nTonemapper is on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float OutputSaturation <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Output Saturation (ADV)";
    ui_tooltip = "Colour saturation after the Output Tonemapper, around each pixel's own luminance. 1 = off, 0\n= grey. Only used while Convert Tonemapper is on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float ReinhardWhite <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 100.0; ui_step = 0.5;
    ui_label = "Reinhard: White Point (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Reinhard. The scene light that maps to white. Lower\n= highlights clip sooner and look punchier, 100 = plain Reinhard.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 100.0;

uniform float HableShoulder <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.03; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Hable: Shoulder Strength (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. Higher = a harder, earlier\nhighlight roll-off.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform float HableToe <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Hable: Toe Strength (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. Higher = darker, more crushed\nshadows.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.2;

uniform float HableWhite <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3.0; ui_max = 20.0; ui_step = 0.1;
    ui_label = "Hable: White Point (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. The scene light that maps to\nwhite.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 11.2;

uniform float GT7Shoulder <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.6; ui_step = 0.005;
    ui_label = "Gran Turismo 7: Shoulder (alpha) (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. How softly the highlights roll off\n(higher = a harder shoulder).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

uniform float GT7LinearSection <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.2; ui_max = 0.7; ui_step = 0.005;
    ui_label = "Gran Turismo 7: Linear Section (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. Where the straight part ends and\nthe shoulder starts, as a fraction of the peak. Higher = more of the picture stays linear.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.44;

uniform float GT7Toe <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.8; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Gran Turismo 7: Toe Strength (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. How much the shadows are pushed\ndown (1 = none).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.28;

uniform float UchContrast <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Uchimura: Contrast (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Slope of the straight part of the curve.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float UchLinearStart <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Uchimura: Linear Section Start (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Where the toe ends and the straight part\nbegins.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.22;

uniform float UchLinearLength <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 0.8; ui_step = 0.005;
    ui_label = "Uchimura: Linear Section Length (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. How long the straight part is before the\nshoulder.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float UchToe <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Uchimura: Toe (black tightness) (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Higher = darker, tighter shadows.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.33;

uniform int AgXLook <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Base\0Punchy\0Golden\0";
    ui_label = "AgX: Look (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is AgX. Base is the plain curve, Punchy adds contrast\nand saturation, Golden adds a warm tint.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0;

// ============================================================================
// SECTION: HDR & Color Range
// What the game outputs (SDR / HDR) and how much brightness range the light pickup keeps.
// ============================================================================

uniform int HDRInputMode <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Auto (from the game's output format)\0SDR (sRGB)\0HDR scRGB (linear, 1.0 = 80 nits)\0HDR10 (PQ / ST 2084)\0";
    ui_label = "Game Output Signal (ADV)";
    ui_tooltip = "How the game's image is encoded. Auto reads it from ReShade. Set it by hand only if Auto is\nwrong (a washed-out or blown-out picture).\nIn HDR (scRGB or HDR10) the image is decoded to light, the GI is added there and it is\nencoded again, so highlights keep their range. The Tonemapper Conversion settings and Output\nDither are not used in HDR, and Highlight Rolloff works up to HDR Peak Brightness.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0;

uniform float HDRPaperWhite <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 80.0; ui_max = 500.0; ui_step = 1.0;
    ui_label = "HDR Paper White (nits) (ADV)";
    ui_tooltip = "HDR only. The brightness of a white UI element in the game's HDR settings, in nits. Every\nthreshold the shader measures (emitters, sky, pickup) treats this as 1.0, so match the\ngame's own paper white or UI brightness setting. A wrong value shifts all of them.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 80.0;

uniform float LightResponse <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Added Light Response (EXPERT)";
    ui_tooltip = "How the added light meets the brightness a pixel already has. The game's picture went\nthrough a tone curve that gets flatter toward white, so the same light lifts a dark wall far\nmore than a bright one. This sets how strongly that is followed: the light counts by (the\nroom left below white) to the power of this value.\n0 = a plain sum in linear light: bright walls and the surroundings of lamps clip to white. 1\n= the curve of film, bright parts keep their detail and colour. 2 = the curve of a Reinhard\ntonemapper, softer still. Dark places hardly change.\nRaise it if places near lamps turn white, or if a longer Cascade Reach or a higher GI\nIntensity blows the picture out. White is paper white in SDR and HDR Peak Brightness in HDR.\nFrom 1 up it replaces Highlight Rolloff, which limits a plain sum. With Convert Tonemapper\non it works on the converted picture; the Input and Output Tonemapper settings do not change\nit.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float HDRPeakNits <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 400.0; ui_max = 10000.0; ui_step = 10.0;
    ui_label = "HDR Peak Brightness (nits) (ADV)";
    ui_tooltip = "HDR only. The game's peak brightness setting, in nits. Highlight Rolloff lets the added\nlight approach this instead of paper white. Too low clips the added light early.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 400.0;

uniform float HDRPickupBoost <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "HDR Light Pickup (ADV)";
    ui_tooltip = "Lets bright sources (lamps, fire, sunlit spots) bounce more than a white wall. An SDR image\nsqueezes them into the top of the range, so on their own they would give no more light than\na wall. 0 = off. Raising it makes bright lights throw richer, more directional light; too\nmuch gives fireflies (small flickering bright dots). Mid grey and darker never change. HDR\nPickup Range is the ceiling.\nIn SDR the brightening follows the Input Tonemapper (set it to the game's curve, it is used\neven while Convert Tonemapper is off). In HDR output the real range above paper white is\nused instead. See Shader View > Emitters.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float HDRPickupRange <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 16.0; ui_step = 0.1;
    ui_label = "HDR Pickup Range (ADV)";
    ui_tooltip = "The ceiling for HDR Light Pickup: the most a source may be brightened (times this). Higher =\nstronger lamps and highlights, more firefly risk. Does nothing while HDR Light Pickup is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4.0;

// ============================================================================
// SECTION: Multibounce
// Light that bounces more than once.
// ============================================================================

uniform bool Multibounce <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_label = "Multibounce";
    ui_tooltip = "Rays also pick up the GI that last frame put on the surface they hit, in that surface's\ncolour, so light bounces more than once and fills rooms, corridors and caves. It settles\nwithin a few frames. Off = a single bounce.\nLook at it in Debug View > Bounce Only, no sky. The other settings in this section do\nnothing while it is off.";
> = true;

uniform float MultibounceAmount <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Multibounce Strength";
    ui_tooltip = "How much of last frame's GI a hit surface passes on (times its reflectance). 0 = no\nmultibounce. 1 = physical for the GI you see (it includes GI Intensity, so raising the\nintensity raises the bounce too). Above 1 rooms and caves glow. It always settles: the loop\nis held below 0.9 per bounce.\nIt is scaled down by Relit Pickup Bias, because the relit pickup already passes bounce on.";
> = 1.0;

uniform float MultibounceAlbedo <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 0.9; ui_step = 0.01;
    ui_label = "Bounce Reflectance (estimate) (ADV)";
    ui_tooltip = "How much light an average surface reflects. It is combined with each surface's own colour,\nafter the colour of the light on it is divided out, so a white wall under red light bounces\nred light, not ever redder light. Higher = more bounce, lower = it settles sooner and rooms\nfill less.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform int MultibounceFromCascade <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = CRCGI_CASCADES;
    ui_label = "Multibounce From Cascade (EXPERT)";
    ui_tooltip = "The first cascade whose rays pick up multibounce (1 = all of them). Indoors most bounce\nlight comes from near surfaces, so 1 is what makes it visible in rooms. Higher values keep\nmultibounce to long-range light only.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float MultibounceSpread <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Multibounce Spread (EXPERT)";
    ui_tooltip = "How wide the bounce is read around a hit. It follows the width of the ray that found the hit\n(near hits tight, far hits broad). 1 = matched to the ray, lower = sharper, higher = broader\nand slower to build up.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.15;

uniform float MultibounceSurfaceMatch <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Multibounce Surface Match (EXPERT)";
    ui_tooltip = "Weights the bounce read by depth and normal agreement with the hit surface, so the wall of a\ncorner is lit by bounce and not by blur. 0 = plain read.\nOnly used with CRCGI_SECONDARY_DIVISOR 0. With the map version (any other value) the bounce\nis weighted by depth only and this does nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.35;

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
> = 1.1;

uniform float BouncePivot <
    ui_category = "Bounce Shaping (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.3;
    ui_label = "Bounce Curve Pivot (ADV)";
    ui_tooltip = "The bounce level the contrast curve leaves unchanged. Bounce brighter than this counts as\nstrong, dimmer as weak. Set it near your typical bounce level (Debug View > Bounce Only, no\nsky). Does nothing while Bounce Contrast Curve is 1.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.225;

uniform float BounceMaxGain <
    ui_category = "Bounce Shaping (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 16.0;
    ui_label = "Bounce Curve Max Gain (ADV)";
    ui_tooltip = "The most the contrast curve may multiply any bounce by. Caps the lift of very weak bounce,\nwhich would otherwise amplify noise. Only matters while Bounce Contrast Curve is below 1.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4.0;

// ============================================================================
// SECTION: Colors & Temperature
// Colour of the bounce light.
// ============================================================================

uniform float SaturationBoost <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 2.4;
    ui_label = "Bounce Saturation (ADV)";
    ui_tooltip = "Colour saturation of the bounce light before it is added. 0 = as picked up, below 0 takes\ncolour out (-1 = grey light). Raising it makes coloured surfaces tint their surroundings\nmore (colour bleeding). It shapes only what is shown, never the light that bounces again, so\nit cannot build up from frame to frame. The top of the range is very strong, go in small\nsteps.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.33;

uniform float GITemperature <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Color Temperature (cool / warm)";
    ui_tooltip = "Shifts the added light warm (above 0) or cool (below 0). 0 = off; +1 / -1 move red and blue\nby 15 % in opposite directions. Only the GI and the sky light change, never the game's own\nimage.";
> = 0.0;

uniform float MergeColorCarry <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.6; ui_step = 0.005;
    ui_label = "Cascade Level Color Transfer (ADV)";
    ui_tooltip = "Color bleeding across cascade merges, as a von Kries adaptation: the merged light adapts\ntoward the white of its colourful parts, at its own brightness and in proportion to the\nshare of light they make up. It cannot get more saturated than what is in the scene. 1 =\nphysical merge; above 1 more bleeding, below 1 greyer.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.1;

uniform float BlueFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blue Light Filter (ADV)";
    ui_tooltip = "Desaturates bounce light whose hue is near Blue Filter Hue (toward grey). 0 = off, 1 =\nremoves the colour completely inside the hue band. Use it to stop sky-blue or cold surfaces\nfrom tinting everything blue.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float BlueFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blue Filter Hue (ADV)";
    ui_tooltip = "The hue the blue filter targets, on the 0-1 colour wheel (0 red, 0.17 yellow, 0.33 green,\n0.5 cyan, 0.67 blue, 0.83 magenta). Does nothing while Blue Light Filter is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

uniform float BlueFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Blue Filter Hue Width (ADV)";
    ui_tooltip = "How far around its hue the blue filter reaches (0-0.5). It fades out smoothly toward the\nedge. Does nothing while Blue Light Filter is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float RedFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Red Light Filter (ADV)";
    ui_tooltip = "Desaturates bounce light whose hue is near Red Filter Hue. 0 = off, 1 = full. Use it to calm\nwarm tints from lamps, sand or sunsets.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float RedFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Red Filter Hue (ADV)";
    ui_tooltip = "The hue the red filter targets (0 red, 0.08 orange, 0.17 yellow). Does nothing while Red\nLight Filter is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.01;

uniform float RedFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Red Filter Hue Width (ADV)";
    ui_tooltip = "How far around its hue the red filter reaches (0-0.5). Does nothing while Red Light Filter\nis 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float GreenFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Green Light Filter (ADV)";
    ui_tooltip = "Desaturates bounce light whose hue is near Green Filter Hue. 0 = off, 1 = full. Use it to\nreduce green spill from grass and foliage.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float GreenFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Green Filter Hue (ADV)";
    ui_tooltip = "The hue the green filter targets (0.17 yellow, 0.25 yellow-green, 0.33 green, 0.5 cyan).\nDoes nothing while Green Light Filter is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.33;

uniform float GreenFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Green Filter Hue Width (ADV)";
    ui_tooltip = "How far around its hue the green filter reaches (0-0.5). It fades out smoothly toward the\nedge. Does nothing while Green Light Filter is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float AlbedoResponse <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Surface Albedo Response (ADV)";
    ui_tooltip = "Makes the GI follow the surface's own reflectance. 1 = the light is reflected by the\nsurface's estimated colour and detail, as in reality: coloured surfaces keep their colour\nand dark ones stay dark. 0 = the GI is added as plain light, which lays a grey veil over\ndark and coloured surfaces.\nThe reflectance is estimated from the image (the pixel's colour, and its brightness relative\nto the surface around it), so it only carries the detail the picture already has and never\nsharpens it.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

// The size of the red / blue shift at GI Color Temperature +1 or -1 (no longer a setting).
static const float TemperatureStrength = 0.15;

// ============================================================================
// SECTION: CTAO
// Darkening of enclosed places (crevices, corners, the foot of objects, overhangs), from a two-stage visibility bitmask (at half the
// screen resolution by default): a crisp contact stage on the full-resolution depth and a broad stage on the measured geometry.
// ============================================================================

uniform float OcclusionAmount <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Occlusion Amount";
    ui_tooltip = "How much darker places that are more enclosed than their surroundings get (crevices, joints,\ncorners, the foot of an object, the ground under an overhang). Higher = darker; above 1 the\ndarkening keeps deepening (2 = twice the contrast of 1). 0 = off and every occlusion pass is\nskipped (it costs nothing). Below 0 the opposite: those places get more bounce light, as if\nthe walls around them filled them with light (-1 strongest).\nLook at CTAO View > Occlusion.";
> = 1.0;

uniform float OcclusionPenumbra <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Occlusion Penumbra";
    ui_tooltip = "Spreads the outer blur taps with blocker distance. Inner taps stay close for contact detail.\nSet to 0 for a fixed radius.";
> = 0.3;

uniform float SkyOcclusionTolerance <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.9; ui_step = 0.01;
    ui_label = "Sky Occlusion Tolerance";
    ui_tooltip = "Overhangs, arches, eaves and ladders above a place (what the broad stage finds on the side\nof each slice that points up) shade it from the sky, on top of the contact occlusion. This\nis how much of the sky above may be blocked before that starts: 0 = any overhang shades,\nhigher = only deep cover does. It follows Occlusion Amount and the Sky Occlusion Contrast\ncurve, and needs Broad Range above 0.";
> = 0.05;

uniform float ContactRadiusTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0; ui_step = 0.05;
    ui_label = "Contact Radius (texels) (ADV)";
    ui_tooltip = "How far the crisp contact stage reaches around each place, in effect texels (the same at\nevery screen resolution). It reads the full-resolution depth, so joints, cracks and the line\nwhere objects touch stay sharp. The broad stage starts where this ends.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 3.0;

uniform float BroadRangeTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 64.0; ui_step = 0.25;
    ui_label = "Broad Range (texels) (ADV)";
    ui_tooltip = "Extra range in effect texels beyond Contact Radius. Geometric steps read front depth and\nsilhouette thickness together. Sparse steps can miss fine occluders. Set to 0 for contact\nonly.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 24.0;

uniform float BroadStrength <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Broad Strength (ADV)";
    ui_tooltip = "How much the broad stage's occluders count against the contact stage's. 1 = the same weight;\nlower = soft, light grounding with crisp contact; higher = heavier architectural occlusion\n(above 1 an occluder found far away counts more than its share of the sky it covers). Does\nnothing while Broad Range is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float OcclusionSurroundTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 8.0; ui_step = 0.05;
    ui_label = "Occlusion Surround (texels) (ADV)";
    ui_tooltip = "The size of the area each place is compared with, in effect texels: only places more\nenclosed than their surroundings darken, so a flat floor stays as bright as it is while the\ncorner where it meets a wall darkens. Small = tight joints and cracks only. Larger =\nocclusion at the foot of objects too. Cost does not depend on it.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.2;

uniform float ContactBiasTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Contact Depth Bias (texels) (EXPERT)";
    ui_tooltip = "How far off its surface each place is lifted before it looks around, in effect texels. Too\nlow: flat surfaces occlude themselves (speckle, stripes on slopes). Too high: shallow\ncrevices vanish. Raise it if flat walls look dirty in CTAO View > Occlusion.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform int BitmaskSlices <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 4;
    ui_label = "Contact Slices (EXPERT)";
    ui_tooltip = "Each slice samples both directions. The rotation varies spatially and stays fixed between\nframes. Higher values reduce directional noise and cost more.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform int BitmaskSteps <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 16;
    ui_label = "Contact Steps (EXPERT)";
    ui_tooltip = "Full-resolution depth samples per direction of a slice in the contact stage (twice this per\nslice). More = small occluders are missed less often, cost grows with it.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4;

uniform int BroadSteps <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 8;
    ui_label = "Broad Steps (EXPERT)";
    ui_tooltip = "Samples per direction beyond Contact Radius. More steps reduce gaps between samples and\nincrease cost.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 8;

uniform float BitmaskStepPower <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Contact Step Spacing (EXPERT)";
    ui_tooltip = "1 = the contact stage's samples are evenly spaced over Contact Radius; higher = packed near\nthe place and spread out further away (finer contact, coarser reach).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.15;

uniform float BitmaskThickness <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Occlusion Thickness Scale (EXPERT)";
    ui_tooltip = "Scales the capped silhouette thickness in both occlusion stages (the same measurement the\nGI's rays use). At 0 the masks are empty.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.2;

uniform float ContactThinRejection <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Thin Feature Rejection (ADV)";
    ui_tooltip = "How firmly foliage, grass, wires and other features too thin to measure are kept out of the\ncontact occlusion: as receivers (they get none) and as blockers (they cast none). 1 = as\ndesigned. Lower = thin features take part more (0 = none is rejected, more shadow on them\nand from them, more shimmer). Higher = thinner features are rejected too.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

// ============================================================================
// SECTION: Sky
// Tintable sky light, gated by the cascades' visibility.
// ============================================================================

uniform bool ProcessSkyColor <
    ui_category = "Sky"; ui_category_closed = true;
    ui_label = "Sky Light";
    ui_tooltip = "Adds a tintable sky ambient to the GI, gated by the cascades' own visibility: probe\ndirections that escape upward carry sky light, blocked ones do not. Open areas get sky\nlight, crevices do not, and nothing gets darker. Needs Sky Light Strength above 0. Look at\nDebug View > Cascade Visibility.";
> = true;

uniform int SkyColorSource <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Scene Sky (sampled)\0Custom Color\0Blend Scene Sky + Custom\0";
    ui_label = "Sky Color Source";
    ui_tooltip = "Where the sky tint comes from. Scene Sky: the average hue of the sky pixels found at 6\npoints near the top of the screen. Custom Color: Custom Sky Color. Blend: a mix set by\nBlend: Custom Amount. With no sky on screen the custom colour is used.";
> = 0;

uniform float3 SkyCustomColor <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "color";
    ui_label = "Custom Sky Color";
    ui_tooltip = "Custom sky colour. Only its hue and saturation matter, the brightness of the sky light is\nset by Sky Light Strength. Used by the Custom and Blend sources.";
> = float3(0.95, 0.64, 0.07);

uniform float SkyBlend <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blend: Custom Amount";
    ui_tooltip = "Only used by 'Blend Scene Sky + Custom'. 0 = the sampled scene sky, 1 = the custom colour.";
> = 0.13;

uniform float SkySaturation <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Sky Tint Saturation";
    ui_tooltip = "Saturation of the sky tint. 0 = plain white sky light whatever the source, 1 = the sampled\nor custom colour as it is, above 1 = exaggerated.";
> = 1.0;

uniform float SkyColorInfluence <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Sky Light Strength";
    ui_tooltip = "Brightness of the sky ambient under an open sky, in linear light (1 = paper white). 0 = off.\nSmall values are enough because it is added on top of the bounce; too much flattens the\nimage with a uniform glow. Merge Sky Occlusion Tolerance, Sky Occlusion Contrast and Sky\nFully-Open Threshold only show as far as this light does.";
> = 0.005;

uniform float SkyOcclusionContrast <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0;
    ui_label = "Sky Occlusion Contrast (ADV)";
    ui_tooltip = "How hard the cascades' sky visibility cuts the sky light. 0 = ignores visibility (a flat\nambient everywhere). Higher = sky light drops off faster as an area becomes enclosed. It\nonly removes sky light, it never darkens the image. Look at Debug View > Cascade Visibility.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2.4;

uniform bool SkyMapOn <
    ui_category = "Sky"; ui_category_closed = true;
    ui_label = "Directional Sky Map";
    ui_tooltip = "Builds a small map of the sky's colour across the screen, so the sky light carries the sky's\ngradient (a sunset side, a blue zenith) instead of one average tint. It uses Sky Color\nSource and Sky Tint Saturation like the plain tint. Off = one average tint.";
> = true;

uniform float SkyMapBrightness <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Sky Map Brightness Variation (ADV)";
    ui_tooltip = "How much of the sky's brightness gradient (not only its colour) reaches the GI. 0 = colour\nonly, 1 = brighter parts of the sky give proportionally more light. The average stays at Sky\nLight Strength either way. Only used with Directional Sky Map on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

uniform float SkyVisibilityNorm <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Sky Fully-Open Threshold (EXPERT)";
    ui_tooltip = "Sky visibility at or above this counts as fully open. Lower = more areas count as fully\nopen, higher = only very open areas get the full sky light. 0 = any visibility counts as\nfully open.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.95;

uniform float SkyEnclosure <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Sky Enclosure Detection (EXPERT)";
    ui_tooltip = "Keeps sky light out of interiors. A ray that finds nothing on screen is looked up in the\nworld-space canvas: a wall or ceiling seen there earlier blocks it (and gives its light),\nseen sky lets it through, and a direction never seen counts as open by the share of the\nupward directions seen so far that were sky. 1 = in full, 0 = everything the screen does not\nshow counts as open sky. Needs Off-Screen Canvas on Permanent, world-space.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

uniform float SkyDirLow <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Sky Direction Start (EXPERT)";
    ui_tooltip = "Where a probe direction starts counting as sky-facing, by its upward component (-1 straight\ndown, 0 horizon, 1 straight up). Directions below this carry no sky light.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.585;

uniform float SkyDirHigh <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Sky Direction Full (EXPERT)";
    ui_tooltip = "The upward component at which a direction counts fully as sky-facing. The weight rises\nsmoothly between Sky Direction Start and this value.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.79;

uniform float SkyEdgeFade <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.3;
    ui_label = "Sky Screen-Edge Fade (EXPERT)";
    ui_tooltip = "Fades the sky light out within this fraction of the screen border, to hide that visibility\nis unknown past the edge. 0 = no fade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

// ============================================================================
// SECTION: Range & Falloff
// How far the GI and the Occlusion reach: each has its own draw distance and fade.
// ============================================================================

uniform float GIDistanceCutoff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5;
    ui_label = "Max GI Distance (linear depth)";
    ui_tooltip = "Linear depth where the GI has fully faded out, pixels farther than this get none (look at\nShader View > Linear Depth to see where your scene falls). Games spread depth differently,\nso the useful value changes per game. Values above 1 never cut anything. Lower it to save GI\non far scenery.\nGI Distance Fade Width sets how gradual the fade is. Fade With Receiver Distance also\nweakens GI with depth, use that one for a gentle falloff and this one as a hard limit.";
> = 1.0;

uniform float GIDistanceFadeWidth <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "GI Distance Fade Width";
    ui_tooltip = "Width of the fade before Max GI Distance, as a fraction of it. 0 = hard cut, 0.5 = fades\nover the last half. Wider = more gradual loss of GI with distance.";
> = 0.5;

uniform float OcclusionDistanceCutoff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5;
    ui_label = "Max Occlusion Distance (linear depth)";
    ui_tooltip = "Linear depth where the Occlusion has fully faded out, the same way Max GI Distance fades the\nGI but set on its own. Pixels farther than this get no occlusion, and the occlusion pass\nskips them (it costs nothing there). Lower it so the occlusion blends into the distance\ninstead of darkening fog and haze. Values above 1 never cut anything. Look at Shader View >\nLinear Depth to see where your scene falls.\nOcclusion Distance Fade Width sets how gradual the fade is.";
> = 1.0;

uniform float OcclusionDistanceFadeWidth <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "Occlusion Distance Fade Width";
    ui_tooltip = "Width of the fade before Max Occlusion Distance, as a fraction of it. 0 = hard cut, 0.5 =\nfades over the last half. Wider = the occlusion thins out more gradually with distance.";
> = 0.5;

uniform float MergeEnergyCarry <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.6; ui_step = 0.005;
    ui_label = "Cascade Level Energy Transfer";
    ui_tooltip = "Gain on the light a farther cascade hands down, once per 4x step in distance, so it\ncompounds toward the near cascades. 1 = the plain merge; above 1 bright light travels\nfarther and adds up (brighter), below 1 it dies sooner.\nEnergy Carry From Cascade sets which merges it applies to.";
> = 1.075;

uniform float ProximityCameraDistanceInfluence <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Fade With Receiver Distance (EXPERT)";
    ui_tooltip = "Weakens the GI of surfaces far from the camera, smoothly with depth. 0 = the same strength\nat every distance, 1 = nothing left at the far plane.\nIt overlaps with Max GI Distance (both fade the GI with depth): use this for a gentle\nfalloff and Max GI Distance as a hard limit.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.3;

uniform float HitDistanceFalloff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Hit Distance Falloff (EXPERT)";
    ui_tooltip = "Weakens light that a ray picks up far away, measured against the farthest cascade's reach,\nso it looks the same at every resolution. 0 = off, which is the physical result because\nradiance cascades already fade light with distance. About 0.3 is gentle, 1 is strong.\nFade With Receiver Distance looks at how far the receiving surface is from the camera, this\none at how far the light travelled.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

// ============================================================================
// SECTION: Off-Screen Canvas
// What rays see when they leave the screen.
// ============================================================================

uniform int OffscreenCanvas <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Fading memory\0Permanent memory\0Permanent, world-space\0";
    ui_label = "Off-Screen Canvas";
    ui_tooltip = "Remembers the light (with its bounce) and depth of what left the screen in a border around\nit (CRCGI_CANVAS_MARGIN percent per side). Rays that leave the screen march on through it\nand pick up light from it.\nFading memory: moved with the motion at the screen's border; the trust fades by Canvas\nMemory every frame.\nPermanent memory: moved the same way; nothing fades with time. What left the screen is kept\nuntil the screen shows that place again and refreshes it (anything that changed off screen\nstays as it was last seen).\nPermanent, world-space: a cube map around the camera that stays fixed to the world, so\neverything seen so far is remembered in every direction, also behind the camera: its light,\nshape, facing and occlusion. The camera's own measured turn and movement (fitted to the\nwhole screen each frame) keep it in place. Nothing fades with time or speed; a change of the\nscene's light clears it (Canvas Light Change Clearing). It also tells the sky light which\ndirections are a ceiling and which are open sky (Sky Enclosure Detection).\nEvery mode empties the memory on a camera cut. Fading and Permanent memory also fade with\ncamera speed (Canvas Speed Fade).\nSee Shader View > Off-Screen Light Only for what it adds.";
> = 3;

uniform float CanvasPersistence <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.8; ui_max = 0.998; ui_step = 0.001;
    ui_label = "Canvas Memory (per frame)";
    ui_tooltip = "How long light that left the screen is remembered. Each frame the trust in it is multiplied\nby this (the light keeps its full colour and brightness). 0.985 = half trust after about 0.8\ns at 60 fps, 0.995 = about 2.3 s. Lower = safer when the off-screen scene changes, higher =\nlight stays longer. Fading memory only: the permanent modes keep the trust a texel was\nstored with.";
> = 0.99;

uniform float CanvasStrength <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Light Strength (ADV)";
    ui_tooltip = "How much a ray takes from the off-screen canvas compared with an on-screen hit (also scaled\nby how much that canvas texel is still trusted, see Canvas Memory). 0 = canvas light\nignored, 1 = like an on-screen hit.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.8;

uniform float CanvasSpeedFade <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Speed Fade (ADV)";
    ui_tooltip = "Forgets the canvas faster while the camera moves fast (racing games, fast traversal), where\nwhat was remembered no longer lines up with the world. Above a camera speed of about 1.5 %\nof the screen height per frame (a turn of about 45 degrees per second at 60 fps) the trust\nshrinks every frame, exponentially: the faster the camera, the faster it goes. 0 = off, 0.5\n= a 90 degree per second turn halves the trust in about 0.3 s, 1 = twice as fast. Fading and\nPermanent memory only: the world-space mode moves the memory with the camera's measured\nmotion instead.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.1;

uniform float CanvasOcclusion <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Occlusion Memory (ADV)";
    ui_tooltip = "How much of the contact occlusion of what left the screen is stored in the canvas next to\nits light. A surface that was enclosed (a doorway, the gap under a car, a corridor) keeps\nits darkness off screen: rays that pass at it or behind it count as blocked by this share of\nits occlusion, so the GI near the screen border does not brighten when the occluders around\nit leave the screen. The darkness fades with the trust in the canvas. 0 = only the light is\nremembered. Needs Occlusion Amount above 0 (the occlusion pass is its source).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float CanvasLightClear <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Light Change Clearing (ADV)";
    ui_tooltip = "How quickly remembered light is dropped when the light of the scene changes (a lamp switched\non or off, lightning, a door closing), as a camera cut drops everything. Measured as the\nchange in brightness of what is on screen from one frame to the next, wherever it moved to;\nslow exposure adaptation does not count. The remembered shapes stay and keep blocking rays.\n0 = light is remembered through any change. Permanent, world-space only.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

// Rays that leave the screen beyond the canvas pick up light times this from just outside the screen where they left it
// (the remembered canvas texel next to the border, otherwise the border pixel), as an on-screen hit (cascades 1-3 only).
static const float ScreenEdgeExtend = 0.8;

// ============================================================================
// SECTION: Light Pickup
// How a ray turns what it hits into light.
// ============================================================================

uniform float SurfaceBounceThreshold <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.3; ui_step = 0.001;
    ui_label = "Surface Bounce Threshold (ADV)";
    ui_tooltip = "The surface brightness at which a surface counts for half as a source of bounce light.\nDimmer surfaces count less and brighter ones more, smoothly, with no cutoff. Raise it to\nkeep shadowed and dark surfaces from lighting their surroundings. Shader View > Emitters\nshows what is sampled (grey = ordinary surfaces, black = nothing sampled).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.085;

uniform float PreFilterGamma <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.6; ui_max = 1.6;
    ui_label = "Pre-Filter Gamma (EXPERT)";
    ui_tooltip = "Gamma on the picked-up light. Above 1 favours the brighter parts of the image, below 1 evens\nlit and dim surfaces out. It also changes which surfaces reach the Emitter Threshold.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.075;

uniform float PickupBlurTexels <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.01;
    ui_label = "Pickup Blur (texels) (EXPERT)";
    ui_tooltip = "The image rays pick light from is softened once per frame over this radius, in effect\ntexels. Larger = steadier bounce and less sparkle from small bright details. Smaller =\nsharper but noisier. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float MaxSampleLuminance <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 4.0;
    ui_label = "Pickup Brightness Cap (fireflies) (EXPERT)";
    ui_tooltip = "The linear light (1 = paper white) up to which a surface hands on exactly what it holds,\nEmitter Boost and HDR Light Pickup included. Above it the rest is compressed\nlogarithmically: ten times the light hands on 3.3 times the cap. Low = lamps and lit walls\nbounce more alike and there are no fireflies. Higher = brighter surfaces throw\nproportionally more light, and small bright lights may sparkle.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.10;

uniform float RelitBias <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Pickup Bias (geometry + lights + bounce) (EXPERT)";
    ui_tooltip = "The game's image is lit by the game (its baked ambient, shadow maps and light probes). At 0\na ray that hits a surface picks up exactly that. Raising it lights the surface again from\nwhat this effect knows: its reflectance (its colour with the large-scale lighting taken out)\ntimes the light that last frame's GI says reaches that spot. A surface the game left\nflat-lit but that is walled in now bounces what reaches it, and a surface the game lit from\na probe that is not there stops glowing.\nLight sources and bright, directly lit surfaces keep their image colour (see Relit Highlight\nKeep). 0 = image only, 1 = fully relit. Multibounce stays active: it is reduced only by the\nshare Relit Reflectance already hands on (at full bias, by that fraction).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.2;

uniform float RelitReflectance <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Reflectance (EXPERT)";
    ui_tooltip = "How much of the light that reaches a relit surface it hands on. Each bounce is this much\nweaker than the last, so lower values settle faster and keep rooms from filling with light,\nand higher values carry bounce farther. Does nothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float RelitDetail <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Albedo Detail (EXPERT)";
    ui_tooltip = "How much of a pixel's reflectance detail is kept (its brightness relative to the average\naround it, which divides out slow baked lighting). 0 = every surface reflects the same, only\nits hue is kept. 1 = full detail (the edge of a baked shadow may read as dark texture).\nDoes nothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.35;

uniform float RelitDetailRadius <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 12.0; ui_step = 0.5;
    ui_label = "Relit Detail Radius (cascade texels) (EXPERT)";
    ui_tooltip = "How far around a pixel the baked lighting is assumed to be constant, in effect texels.\nLarger = broader shadows and light pools are removed from the reflectance, fine texture\nblurs into them. Does nothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 7.5;

uniform float RelitKeepBright <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Highlight Keep (EXPERT)";
    ui_tooltip = "Bright surfaces are mostly directly lit (sun, lamps), and direct light is in the image but\nnot in the GI, so they keep their image colour instead of being relit. 1 = surfaces above\nabout 0.25-0.7 of display brightness are never relit. 0 = only emitters are kept. Does\nnothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.65;

// ============================================================================
// SECTION: Emitters
// What counts as a light source, and how its light bounces.
// ============================================================================

uniform float EmitterThreshold <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0;
    ui_label = "Emitter Threshold";
    ui_tooltip = "Brightness above which a surface counts as a light source (an emitter) and gets Emitter\nBoost. Look at Shader View > Emitters: orange pixels are what the shader treats as emitters.\nRaise the threshold until only real lamps, fire and sunlit spots are orange, lower it if\nlamps are not.";
> = 0.18;

uniform float EmitterBoost <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 30.0;
    ui_label = "Emitter Boost";
    ui_tooltip = "Multiplier on the light of emitters. 1 = lamps bounce like any lit wall. Higher = lamps and\nbright spots throw more light. Pickup Brightness Cap compresses the result, so with a low\ncap the boost flattens out; raise the cap (Expert) for stronger lamps. See also HDR Light\nPickup.";
> = 2.3;

uniform float EmitterSensitivity <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 3.0;
    ui_label = "Emitter Sensitivity (transition sharpness) (EXPERT)";
    ui_tooltip = "How abrupt the step from ordinary surface to emitter is around Emitter Threshold. Higher = a\nsharp edge, lower = a gradual one (the transition is Emitter Threshold divided by this\nwide). It shows as the softness of the orange in Shader View > Emitters.\nWith Emitter Boost at 1 it only decides which surfaces keep their image colour for Relit\nPickup Bias.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.55;

uniform float EmitterColorBoost <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Emitter Color Boost (ADV)";
    ui_tooltip = "Gives light sources back the colour the picture lost. A bright lamp clips toward white on\nscreen, so its light would come out almost grey; this restores the saturation of emitters\nonly, at the same brightness and hue, so coloured lights win over the ordinary surfaces\naround them. 0 = the colour as it is on screen. A lamp that is pure white on screen has no\nhue to restore and stays white.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform float EmitterBrightnessInfluence <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Brightness (EXPERT)";
    ui_tooltip = "How much being an emitter changes the brightness of the bounce. 1 = Emitter Boost in full. 0\n= emitters bounce as bright as any other surface, whatever Emitter Boost says (their colour\nand their effect on the CTAO stay).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.45;

uniform float EmitterColorInfluence <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Color (EXPERT)";
    ui_tooltip = "How much of an emitter's hue its light carries. 1 = its colour with Emitter Color Boost. 0 =\nemitters give white light.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.7;

uniform float EmitterVisibilityInfluence <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Visibility (EXPERT)";
    ui_tooltip = "How much being an emitter keeps a surface from hiding the light behind it when cascades are\nmerged (Merge Visibility Check). 1 = a lamp, a flame or a lit window between two probes does\nnot block them. 0 = it blocks like any other object. Does nothing while Merge Visibility\nCheck is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float EmitterOcclusionInfluence <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Occlusion (EXPERT)";
    ui_tooltip = "How much being an emitter keeps a surface out of the CTAO. 1 = light sources get no\nocclusion (a lamp shines whatever stands around it). 0 = they are occluded like any other\nsurface.\nWhere an emitter is more than half free of occlusion its Broad Steps are not taken, and\nwhere nothing would be left the mask is not built, so bright places also cost less. Look at\nCTAO View > CTAO Attenuation.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;
// ============================================================================
// SECTION: Denoising
// Temporal Accumulation (both), then two groups with their own settings and their own history: Occlusion Denoise (the Occlusion's
// history and blur) and GI Denoise (the GI's history, the far cascades' accumulation and jitter, the a-trous filter).
// ============================================================================

uniform bool TemporalOn <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_label = "Temporal Accumulation (EXPERT)";
    ui_tooltip = "Blends the GI and the Occlusion (lighting only, never the game image) with previous frames,\nmoved with the motion and rejected where depth or light disagree. Each keeps its own history\n(GI Denoise and Occlusion Denoise below). The GI's runs on the raw light before its spatial\nfilter; the cascades from Far Cascades: Accumulate From Cascade onwards also keep their own\nlonger history. Off = every frame stands alone: the GI and the Occlusion are noisy, and the\nhistory settings below do nothing (the spatial filters still work).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float OcclusionTemporalFrames <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_text = "\n- Occlusion Denoise -\nThe Occlusion's own history and blur, kept apart from the GI's.";
    ui_type = "slider"; ui_min = 1.0; ui_max = 64.0; ui_step = 0.5;
    ui_label = "Occlusion Frames Accumulated (EXPERT)";
    ui_tooltip = "About how many frames the Occlusion's history represents, separate from the GI's Frames\nAccumulated.\n1 = no history. Higher = steadier occlusion, but longer trails behind moving objects. The\nhistory is held inside the range of this frame's neighbours on the same surface, so it never\ndrifts far. Needs Temporal Accumulation.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 8.0;

uniform float OcclusionBlur <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Occlusion Blur (EXPERT)";
    ui_tooltip = "Blends the depth-aware separable filter, separate from the GI denoise. At 0 only temporal\nfiltering and the surround remain. Above 1 the outer taps spread farther.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.25;

uniform float OcclusionDepthSharpness <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Occlusion Depth Sharpness (EXPERT)";
    ui_tooltip = "How strictly the Occlusion blur stays on the texel's own surface.\nHigher = it stops at smaller depth steps (less smoothing across bumps and creases). Lower =\nmore smoothing across them.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.3;

uniform float TemporalFrames <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_text = "\n- GI Denoise -\nThe GI's history, the far cascades' accumulation and the GI's spatial filter.";
    ui_type = "slider"; ui_min = 1.0; ui_max = 64.0; ui_step = 0.5;
    ui_label = "Frames Accumulated (EXPERT)";
    ui_tooltip = "About how many frames the GI history represents. 1 = no accumulation. Higher = steadier\nlight but longer trails when the light changes. Far cascades accumulate more on top of this\n(see Far Cascades: Accumulation Growth), up to 64 frames.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 16.0;

uniform float TemporalLightGuard <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Light Change Guard (EXPERT)";
    ui_tooltip = "Drops the history where the light really changed. Differences inside the pixel's own noise\nare ignored first, so noise never counts as a change. A relative brightness difference of\nthis value beyond the noise gives no blend at all, half of it gives half. Lower = stricter\n(less ghosting, less smoothing).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.7;

uniform float TemporalDepthGuard <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 1.0; ui_step = 0.005;
    ui_label = "Depth Change Guard (EXPERT)";
    ui_tooltip = "Drops the history where the surface moved: a relative depth difference of this value gives\nno blend. Stops light trailing behind moving objects and in newly revealed areas. Lower =\nstricter.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.495;

uniform float MotionRejection <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 200.0; ui_step = 1.0;
    ui_label = "Motion Mismatch Rejection (EXPERT)";
    ui_tooltip = "How much the history is distrusted where the estimated motion could not find a good match\n(fast motion, moving objects). There the history is held close to the current frame's\nbrightness (within its own noise) and its weight lowered, at most to half, so the\naccumulation keeps running while anything moves. Higher = shorter trails, 0 = trust the\nmotion everywhere.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 120.0;

uniform float TemporalJitter <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Ray Jitter Accumulation (EXPERT)";
    ui_tooltip = "Rotates every ray's start position and direction a little each frame (a 16-frame cycle) and\nlets the history average them, so thin or sparse geometry converges instead of sliding\nthrough a fixed pattern. The amount fades with each pixel's history confidence: new or\nrejected pixels use nearly fixed rays (no grain), settled pixels get the full jitter. 0 =\nfixed pattern.\nOnly works with Temporal Accumulation on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

uniform int FarAccumStart <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Far Cascades: Accumulate From Cascade (EXPERT)";
    ui_tooltip = "Cascades from this one onwards (1 = nearest) keep their own history, are jittered every\nframe, and accumulate more the farther they are. Far cascades have few, long rays, so their\nnoise is large and static and cannot be filtered spatially, accumulating jittered samples\naverages it out. Lower = steadier near-mid range, slower to react.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float FarAccumGrowth <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Far Cascades: Accumulation Growth (EXPERT)";
    ui_tooltip = "Each cascade from Far Cascades: Accumulate From Cascade onwards accumulates Frames\nAccumulated times this, once more for every step past the start cascade, capped at 64\nframes. 1 = the same as the rest of the GI. Higher = steadier far light that reacts more\nslowly to lighting changes.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float FarJitter <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Far Cascades: Jitter (EXPERT)";
    ui_tooltip = "Moves the far cascades' probes within their tile, and their rays within their direction\ncell, a little every frame, so the accumulated history covers the whole tile instead of one\nfixed point. This is what removes the static noise of the far cascades. The probes move by\nwhole texels within the middle half of the tile (cascade 3) or its middle quarter (cascade 4\nand up), and only onto the same surface. The ray part fades with each probe's history\nconfidence, like Ray Jitter Accumulation. 0 = fixed pattern (the static noise stays).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.85;

uniform int DenoiseIterations <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0; ui_max = 5;
    ui_label = "Denoise Iterations (EXPERT)";
    ui_tooltip = "Edge-aware a-trous passes (5 x 5 taps each) on the accumulated light at the effect's\nresolution, before the upsample. 0 = off (only the temporal accumulation; the other denoise\nsettings then do nothing, Debug View > GI Before Denoise shows the light without it).\n The tap spacing doubles every pass (1, 2, 4, 8, 16 x Denoise Tap Spacing), so each extra\npass roughly doubles the reach: 2 = about 6 texels, 4 = 30, 5 = 62 effect texels each side\n(at Denoise Tap Spacing 1). Passes never blur across depth edges or surface corners.\nSettled, clean pixels stay sharp on their own; noisy and young ones are blurred widely. 5 =\nvery smooth, RTGI-like. 2-3 = sharper and cheaper. The Occlusion has its own filter\n(Occlusion Denoise).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5;

uniform float DenoiseBlurStrength <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 8.0; ui_step = 0.1;
    ui_label = "Denoise Blur Strength (EXPERT)";
    ui_tooltip = "How much brightness difference the filter averages across (the luminance edge stop). Low =\nit keeps every light/dark boundary, including the noise itself (grainier). High = it blurs\nlight patterns together as long as depth and normal agree (very smooth, softer light\ndetail). Depth and normal edges are never crossed at any value.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2.0;

uniform float DenoiseStep <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Denoise Tap Spacing (texels) (EXPERT)";
    ui_tooltip = "Scales the tap spacing of every denoise pass (1 = contiguous taps in the first pass,\ndoubling per pass). Above 1 the reach grows without extra passes, but faint grid patterns\ncan appear. Below 1 the filter is finer and softer.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float DenoiseVarianceGuide <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Variance Guided Denoise (EXPERT)";
    ui_tooltip = "Lets the measured noise of each pixel (from its accumulated history, or its neighbourhood\nwhile it is new) steer the filter: noisy pixels blur widely, clean ones stay sharp, so real\nlighting edges (a shadow boundary, a bright patch) survive. 0 = only depth and normal guide\nthe filter (smoothest, softens light detail).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

uniform float DenoiseDepthScale <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 20.0;
    ui_label = "Denoise Distance Shrink (EXPERT)";
    ui_tooltip = "Makes the blur smaller on distant surfaces (fewer pixels cover them, so a smaller kernel is\nenough). 0 = no shrink. Too high under-filters the distance.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform int DenoiseDepthMode <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Surface plane\0Relative depth\0Absolute depth\0";
    ui_label = "Denoise Edge Test (EXPERT)";
    ui_tooltip = "How a tap is judged to be on the same surface as the pixel.\nSurface plane: distance from the pixel's tangent plane (grazing floors stay smooth, objects\nin front or behind are rejected).\nRelative depth: depth difference relative to distance.\nAbsolute depth: plain depth difference (strict near, loose far).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float DenoiseDepthSharpness <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 8.0;
    ui_label = "Denoise Edge Sharpness (EXPERT)";
    ui_tooltip = "Strength of the edge test chosen in Denoise Edge Test. Higher = stricter (stops at smaller\ndepth steps, more residual noise near edges). Lower = more blur across edges.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float DenoiseNormalPower <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Denoise Normal Power (EXPERT)";
    ui_tooltip = "Taps count by their normal agreement raised to this. Higher = the blur stops at creases and\ncorners. Lower = it blurs across them.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5.0;

uniform float3 CascadeBlurNear <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_text = "\n- Per Cascade -\nThe same denoise and history, tuned for each cascade: 1 is the nearest light, 6 the farthest. 1 everywhere = the settings above as they are.";
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Blur: Cascades 1, 2, 3 (EXPERT)";
    ui_tooltip = "How much each cascade is smoothed on its own (1 = nearest). Cascade 1: multiplies Denoise\nBlur Strength of the spatial filter, which removes the grain between its probes. Cascades 2\nand up: how far their own history spreads to the neighbouring probes on the same surface\neach frame, which costs nothing extra (they need Temporal Accumulation and Far Cascades:\nAccumulate From Cascade). 0 = that cascade is not smoothed. Higher = calmer, softer light at\nthat distance.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 0.5, 0.5);

uniform float3 CascadeBlurFar <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Blur: Cascades 4, 5, 6 (EXPERT)";
    ui_tooltip = "The same for cascades 4, 5 and 6 (a build with fewer cascades ignores the rest; cascades 7\nand 8 use the last value).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(0.5, 0.5, 0.5);

uniform float3 CascadeEdgeNear <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Edge Sharpness: Cascades 1, 2, 3 (EXPERT)";
    ui_tooltip = "Multiplies how strictly each cascade is smoothed only on its own surface: Denoise Edge\nSharpness for cascade 1, Depth Change Guard of the history for cascades 2 and up. Higher =\nstops at smaller depth steps (more noise near edges).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeEdgeFar <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Edge Sharpness: Cascades 4, 5, 6 (EXPERT)";
    ui_tooltip = "The same for cascades 4, 5 and 6 (a build with fewer cascades ignores the rest; cascades 7\nand 8 use the last value).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeFramesNear <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Frames Accumulated: Cascades 1, 2, 3 (EXPERT)";
    ui_tooltip = "Multiplies Frames Accumulated for each cascade (for cascades 2 and up on top of Far\nCascades: Accumulation Growth, at most 64 frames). Cascade 1 is the history of the final\nlight. Higher = steadier, slower to react to changes of light.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeFramesFar <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Frames Accumulated: Cascades 4, 5, 6 (EXPERT)";
    ui_tooltip = "The same for cascades 4, 5 and 6 (a build with fewer cascades ignores the rest; cascades 7\nand 8 use the last value).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeGuardNear <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Light Change Guard: Cascades 1, 2, 3 (EXPERT)";
    ui_tooltip = "Multiplies Light Change Guard for each cascade. Lower = that cascade drops its history at\nsmaller changes of light (less trailing, more noise).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeGuardFar <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Light Change Guard: Cascades 4, 5, 6 (EXPERT)";
    ui_tooltip = "The same for cascades 4, 5 and 6 (a build with fewer cascades ignores the rest; cascades 7\nand 8 use the last value).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeJitterNear <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Jitter: Cascades 1, 2, 3 (EXPERT)";
    ui_tooltip = "Multiplies the jitter of each cascade: Ray Jitter Accumulation, and Far Cascades: Jitter\nfrom cascade 3 on. Lower = a stiller pattern, higher = the history covers more of the space\nbetween the rays.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeJitterFar <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Jitter: Cascades 4, 5, 6 (EXPERT)";
    ui_tooltip = "The same for cascades 4, 5 and 6 (a build with fewer cascades ignores the rest; cascades 7\nand 8 use the last value).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform bool Interpolation <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_text = "\n- Interpolation -\nFills what the probes missed. Not a blur and not a history: it only uses this frame's own light.";
    ui_label = "Interpolation (EXPERT)";
    ui_tooltip = "A probe that found nothing where the probes around it on the same surface did find something\nleaves a gap, and gaps that come and go make the light jump. With this on such a gap takes\nthe average light of the probes around it. Only light and colour are filled in: what a probe\nhit, and with it the visibility, the sky and the occlusion, stays as traced.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = false;

uniform int InterpolationStage <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Before accumulation and denoise\0After accumulation\0After denoise\0";
    ui_label = "Interpolation Stage (EXPERT)";
    ui_tooltip = "Where the gaps are filled. Only one of the three runs, none adds a pass.\nBefore accumulation and denoise: inside the cascades themselves, where each one is read, so\nevery cascade fills its own gaps. Costs next to nothing.\nAfter accumulation: in the first denoise pass, on the accumulated light. After denoise: in\nthe last one. Both work on the finished light, with 4 taps around the pixel at the probe\nspacing of every cascade whose strength is above 0, and cost more.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float3 InterpolateNear <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Interpolation: Cascades 1, 2, 3 (EXPERT)";
    ui_tooltip = "How much of a gap is filled in each cascade. 0 = off for that cascade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(0.5, 0.5, 0.5);

uniform float3 InterpolateFar <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Interpolation: Cascades 4, 5, 6 (EXPERT)";
    ui_tooltip = "The same for cascades 4, 5 and 6 (a build with fewer cascades ignores the rest; cascades 7\nand 8 use the last value).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(0.5, 0.5, 0.5);

// ============================================================================
// SECTION: Edge Anti-Aliasing
// A morphological anti-aliasing pass (in the manner of SMAA 1x) on depth silhouettes, after everything else.
// ============================================================================

uniform bool EdgeAA <
    ui_category = "Edge Anti-Aliasing (ADV)"; ui_category_closed = true;
    ui_label = "Silhouette Anti-Aliasing (SMAA) (ADV)";
    ui_tooltip = "Smooths the stair-steps along silhouettes after the GI and the Occlusion are composited: the\nGI is traced at a lower resolution and upsampled per pixel, so its edge follows the depth\nbuffer's pixel staircase. Edges are found from depth (by the full-resolution geometry pass),\nso textures, text and the UI are never blurred, only where one object stands in front of\nanother. Look at a silhouette against a lit wall to compare. CRCGI_EDGE_AA 0 removes its\npasses.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float EdgeAAQuality <
    ui_category = "Edge Anti-Aliasing (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Silhouette AA Quality (ADV)";
    ui_tooltip = "1 = quality, 0 = performance. Sets how far along an edge it searches (4 to 24 pixels each\nway: longer, shallower staircases get a smooth gradient) and how small a depth step counts\nas a silhouette (3 % down to 1 % of the depth). Only edge pixels pay for the search.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

// ============================================================================
// SECTION: Radiance Cascades
// Cascade layout, rays and steps.
// ============================================================================

uniform int RaysPerCell <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 4; ui_step = 2;
    ui_label = "Rays Per Cell (2 or 4) (ADV)";
    ui_tooltip = "Each probe direction traces this many stratified sub-rays and averages them. More =\nsmoother, steadier cascades (the temporal history smooths further). Cost grows linearly.\n8 rays are not offered: at the default quarter resolution they made the whole effect 40 %\nslower than 4 and the picture no closer to a path-traced one.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform int StepsNear <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3; ui_max = 12;
    ui_label = "Ray Steps: Cascades 1-2 (near) (ADV)";
    ui_tooltip = "Samples per ray in cascades 1 and 2 (the short ones). Each ray only covers its own short\ninterval, so a few are enough. Raise it if thin geometry close to surfaces is missed. Cost\ngrows linearly.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 8;

uniform int StepsFar <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3; ui_max = 12;
    ui_label = "Ray Steps: Cascades 3+ (far) (ADV)";
    ui_tooltip = "Samples per ray in cascades 3 and up (the long ones). Long intervals need more steps to not\nskip thin geometry. Cascades 4 and up take 2 more than this. Cost grows linearly.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 10;

uniform float CascadeReach <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Cascade Reach (screen diagonals) (ADV)";
    ui_tooltip = "How far the farthest cascade reaches, as a fraction of the screen diagonal (so it is\nresolution independent). The cascades from Reach Applies From Cascade onwards are spread\nevenly between the end of the cascade before them and this distance, the earlier cascades\nkeep their natural layout. Lower = the far cascades look at nearer geometry with finer steps\n(steadier). Higher = light from farther across the screen, and more of it (Added Light\nResponse keeps bright places from clipping). Look at Show Single Cascade.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.15;

uniform int AdaptiveRays <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Boost new areas\0Boost new areas, save on stable ones\0";
    ui_label = "Adaptive Ray Count (ADV)";
    ui_tooltip = "Uses the temporal history to decide how many rays a probe needs. Where the surface was\nhidden last frame (its depth or normal does not match, or it has no history yet) the probe\ntraces 4 rays per cell, so newly revealed areas clean up faster. 'Save' also traces one ray\nfewer where the history is settled (about three quarters of Frames Accumulated on the same\nsurface).\nOnly the geometry decides, not the motion match, so image noise never switches a probe\nbetween the two counts. Needs Temporal Accumulation on. Off = Rays Per Cell everywhere.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform int ReachStartCascade <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Reach Applies From Cascade (EXPERT)";
    ui_tooltip = "The first cascade (1 = nearest) that Cascade Reach stretches. Cascades before it keep the\nnatural layout where each interval is 4 times the last. Lower = more cascades share the\nreach (each shorter and denser). Higher = only the last ones are stretched.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float CascadeOverlap <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5; ui_step = 0.01;
    ui_label = "Cascade Cross-Fade (EXPERT)";
    ui_tooltip = "Each cascade's rays continue this fraction into the next cascade's interval and fade out\nthere while the next one fades in. Removes rings at fixed distances from edges. Costs that\nfraction of extra steps. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.41;

uniform float StartJitterAmount <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Ray Start Jitter (draw distance vs noise) (EXPERT)";
    ui_tooltip = "Each ray's first sample sits at a fixed per-ray offset, so neighbouring rays probe different\nspots and thin or sparse far geometry is found on average. 1 = full offset (most coverage,\nsome pattern noise). 0 = every ray samples mid-step (no pattern noise, misses more). The\npattern is fixed per pixel, so it never flickers.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float ConeFootprint <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Radiance Cone Blur (EXPERT)";
    ui_tooltip = "Rays sample a blurred copy of the light at a level that matches how wide their cone is at\nthe hit. Softens speckle from small bright lights. Higher = blurrier distant light. 0 = off.\nCascades 3 and up always sample at least a level matching their probe spacing (it keeps far\nlight from flickering on a still picture). Max Cone Blur Mip limits how blurry it may get.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.835;

uniform float MaxConeMip <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 5.0;
    ui_label = "Max Cone Blur Mip (EXPERT)";
    ui_tooltip = "The blurriest level the cascades' rays may sample (Radiance Cone Blur and the far cascades'\nminimum level). Lower keeps far light sharper, but noisier and less steady.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5.0;

// ============================================================================
// SECTION: Merge & Gather
// How cascades are merged and read.
// ============================================================================

uniform int DiffuseModel <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Lambert\0Burley\0";
    ui_label = "Diffuse Model (EXPERT)";
    ui_tooltip = "How a surface scatters the light that reaches it. Lambert: the same in every direction.\nBurley: the diffuse model of Disney's principled shader. Seen at a grazing angle (a floor in\nthe distance, the rim of a round object) rough surfaces are up to twice as bright, most\nwhere the light comes from behind the camera, and smooth ones darker; seen head-on the two\nmodels are the same. Worked out once per nearest probe.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float DiffuseRoughness <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Diffuse Roughness (EXPERT)";
    ui_tooltip = "The roughness of an average surface for the Burley model (the image does not hold it).\nHigher = lighter grazing angles, lower = darker ones. Roughness From Detail varies it from\nsurface to surface. Does nothing with Diffuse Model at Lambert.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.7;

uniform float RoughnessDetail <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Roughness From Detail (EXPERT)";
    ui_tooltip = "Estimates each surface's roughness around Diffuse Roughness: fine grain in the picture\n(stone, soil, bark, cloth) and relief finer than a probe make it rougher, an even surface\n(paint, metal, a polished floor) smoother. It is a guess from what the picture shows. 0 =\nevery surface has Diffuse Roughness. Does nothing with Diffuse Model at Lambert.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float GatherSmoothing <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Gather Smoothing (quality) (EXPERT)";
    ui_tooltip = "How the final per-pixel GI reads the cascade probes. 0 = bilinear over 4 probes. Above 0 = a\nwider tent over 16 probes: smoother GI and less blockiness on the probe grid (still\nedge-aware). Costs a few more fetches per pixel.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.155;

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
> = 15.0;

uniform int ProbeWeightMode <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Relative depth + normal\0Surface plane distance\0";
    ui_label = "Probe Edge Weighting (EXPERT)";
    ui_tooltip = "How the merge, gather and structure lookup decide that a neighbouring probe lies on the same\nsurface. Relative depth + normal: depth gap relative to distance times normal agreement.\nSurface plane distance: distance from the receiver's tangent plane, which keeps floors and\nwalls seen at grazing angles smooth. Probe Edge Sharpness scales both.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float ProbeNormalPower <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Probe Normal Agreement Power (EXPERT)";
    ui_tooltip = "Only used with Relative depth + normal weighting. Probes count by their normal agreement\nraised to this. Higher = a probe on a differently facing surface counts for much less\n(sharper creases).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 10.0;

uniform float MergeSharpnessFalloff <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Merge Sharpness Falloff (EXPERT)";
    ui_tooltip = "Makes the merge blend more freely in the coarse far cascades than in the fine near ones:\nProbe Edge Sharpness is divided by 1 plus this times the cascade number. 0 = the same\nsharpness at every cascade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.5;

uniform float MergeHorizon <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "Merge Horizon Cutoff (EXPERT)";
    ui_tooltip = "A parent probe is skipped for a direction that lies closer than this to its horizon. Avoids\nreading grazing directions the parent's surface cannot see. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.16;

uniform int EnergyCarryStart <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Energy Carry From Cascade (EXPERT)";
    ui_tooltip = "The two transfers act on the light of this cascade and every farther one (1 = nearest). 2 =\nfrom the second cascade on. Higher = light from nearby arrives as traced and only light from\nfarther out is carried. Does nothing while both transfers are 1.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4;

uniform float MergeVisibility <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Merge Visibility Check (EXPERT)";
    ui_tooltip = "When a cascade is merged into the one below, the straight line from the child probe to each\nparent probe is checked against the depth buffer at 3 places. On the coarse cascades each\nplace is a patch a quarter of the spacing wide and counts by the share of it that is\nblocked, so a wall blocks in full, grass and leaves in part, and the floor the probe stands\non never. A parent hidden behind something (a pillar, a wall edge) is down-weighted by up to\nthis much, so light does not leak around corners. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.7;

uniform float MergeVisibilityTolerance <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.3; ui_step = 0.005;
    ui_label = "Merge Visibility Tolerance (EXPERT)";
    ui_tooltip = "How far, relative to its depth, a surface must stick out in front of the line between two\nprobes to start blocking it. It blocks more the farther it stands out and fully at 4 times\nthis. Higher = only clear occluders count (less taken away in grass and on bumpy surfaces).\nLower = stricter (the coarse cascades up to 10 % more than the first merge, which keeps this\nvalue). Do not set it much below the depth buffer's own noise. Does nothing while Merge\nVisibility Check is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.01;

uniform float MergeSkyTolerance <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.9; ui_step = 0.01;
    ui_label = "Merge Sky Occlusion Tolerance (EXPERT)";
    ui_tooltip = "How much of the sky a place would see may be covered before the cascades take sky light away\nfrom it. The cover is what the merged cascades found (big overhangs, hallways), and at least\nwhat the CTAO found right above the place (eaves, ledges; it needs Broad Range above 0). 0 =\nany cover counts. Higher = only deep cover does, and half-open places get as much sky light\nas open ones. It shows as far as Sky Light Strength does. Does nothing without Sky Light.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.05;

// ============================================================================
// SECTION: Depth Separation
// What blocks rays and which surfaces exchange light.
// ============================================================================

uniform float DepthSeparationLimit <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 20.0;
    ui_label = "Depth Separation Limit";
    ui_tooltip = "A surface only receives bounce from something close to it in depth, measured relative to\ndistance. At this value the bounce has faded to zero, so a character or pole far in front of\na wall no longer tints it. Lower = stricter. 20 = effectively off.\nLong draw distances (a road running to the horizon) need a high value. See also Far Cascade\nSeparation Relax and Foreground-to-Background Block.";
> = 0.35;

uniform float DepthSeparationSoftness <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0;
    ui_label = "Depth Separation Softness (EXPERT)";
    ui_tooltip = "How gradually the bounce fades out before the Depth Separation Limit. 1 = it starts fading\nat 0. A small value = full strength, then a sharp drop near the limit.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float ForegroundBleedBlock <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Foreground-to-Background Block (EXPERT)";
    ui_tooltip = "Extra strictness when the light comes from something closer to the camera than the surface\nreceiving it. 0 = the same limit both ways, 1 = the limit shrinks to 40% for foreground\nemitters. Stops foreground objects from painting the background.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float DepthSeparationFarRelax <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Far Cascade Separation Relax (EXPERT)";
    ui_tooltip = "Light that travels far across the screen usually comes from a surface at a different depth\n(the far end of a street or track), so the Depth Separation Limit rejects far hits much more\noften than near ones and the far cascades lose energy. This raises the limit for the far\ncascades: it is multiplied by 1 plus this times the cascade number. 0 = the same limit in\nevery cascade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.16;

uniform float DepthTolScaling <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relative Depth Tolerances (long draw distance) (EXPERT)";
    ui_tooltip = "Fixes depth checks on games with a very long far plane (racing, flight, open worlds). Ray\nDepth Drift Limit and the small offsets in the depth comparisons are written in absolute\nlinear depth. When the whole area around the camera sits at depth 0.001-0.05 those values\nare bigger than the geometry there: nothing is separated, and everything near the car looks\nflat.\n1 = every one of them is scaled by the depth of the surface being tested (relative to\nTolerance Reference Depth), so they hold at any distance. 0 = absolute units.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float DepthTolReference <
    ui_category = "Depth Separation"; ui_category_closed = true;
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
    ui_tooltip = "How far the shader searches for an object's edges in eight directions (along x, y and both\ndiagonals), to measure how thick it is: values 1 to 6 search up to 1, 2, 4, 8, 16 or 32\nfull-resolution pixels. An edge beyond the range counts as lying at its end, so a wider\nobject gets the thickness the range proves (the least it can be), then Object Thickness Cap.\nA longer search measures wider objects exactly and costs more depth reads.";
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
> = 0.015;

uniform float ThinObjectScale <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 8.0;
    ui_label = "GI Object Thickness Scale (EXPERT)";
    ui_tooltip = "Multiplies the measured thickness. Higher = thin objects get a wider hit band (rays hit them\nmore easily). Lower = rays pass behind them more easily.\nThe result is still limited by Object Thickness Cap, so once the measured thickness times\nthis reaches the cap, raising it further changes nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float ObjectThickness <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 1.0;
    ui_label = "Object Thickness Cap (EXPERT)";
    ui_tooltip = "The most thickness a surface is given, as a fraction of its own depth: the upper limit of\nthe measured thickness (Thickness Search Range). The ray's own step and the surface slope\nadd on top of it, and Max Hit Thickness limits the total.\nRaise it if rays pass through thin objects and miss them. Too high and rays hit surfaces\nfrom far behind them (dark halos). If it is equal to or above Max Hit Thickness, Max Hit\nThickness decides and this changes nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.015;

uniform float HitFrontTolerance <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Hit Front Tolerance (EXPERT)";
    ui_tooltip = "How far IN FRONT of a surface, as a fraction of its hit band, a ray may stop and still count\nas a hit. 0 = the ray must be inside the band. Raise it if rays miss grazing surfaces\n(floors seen at a low angle) because they stop just short.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.35;

uniform float HitThicknessCap <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Max Hit Thickness (fraction of depth) (EXPERT)";
    ui_tooltip = "The most any hit band may be thick, as a fraction of the surface's own depth, whatever it is\nmade of (object thickness, the ray's step, the surface slope). It matters for the long steps\nof the far cascades and for anything close to the camera, where the band can grow bigger\nthan the surface's own depth and rays hit the character or the grass next to the camera from\nfar behind, which darkens everything around the player and makes the far cascades splotchy.\nLower = stricter. 1 = effectively off.\nIf Object Thickness Cap plus the ray step is already below this, this changes nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float FacingCheckIntensity <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Facing Check Intensity (EXPERT)";
    ui_tooltip = "How much a surface that faces away from the ray is dimmed. 0 = off (back-facing hits give\nfull light). 1 = fully respected: the back of a lit surface bounces little light. Very thin\nobjects fade the check out, because their normals are unreliable. Facing Check Steepness and\nFacing Check Bias do nothing at 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float FacingCheckSlope <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 8.0;
    ui_label = "Facing Check Steepness (EXPERT)";
    ui_tooltip = "How sharp the front/back test on a hit surface is. Physically a matte surface seen at any\nfront angle gives its full light; the narrow ramp around edge-on only absorbs noise in the\nrebuilt normals. Higher = sharper.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float FacingCheckBias <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Facing Check Bias (EXPERT)";
    ui_tooltip = "Weight of a surface seen exactly edge-on by the ray. 0.5 = halfway through the front/back\nstep.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.65;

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
> = 0.44;

uniform float RayDepthSlope <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.2; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Ray Depth Slope (per screen height) (EXPERT)";
    ui_tooltip = "Only used with the Slope heuristic. How fast a ray recedes (or approaches) as it crosses the\nscreen, relative to the depth it started at: the view-plane height of the screen, 2 x\ntan(vertical FOV / 2). 1.15 matches 60 degrees, 1.68 matches 80, 2.86 matches 110. In a game\nwhose field of view changes, pick a value near the middle of its range: the curve keeps its\nperspective shape, only its rate is off by the ratio. Higher = rays leave the surface plane\nsooner.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float RayDepthDriftLimit <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 10.0;
    ui_label = "Ray Depth Drift Limit (EXPERT)";
    ui_tooltip = "Caps how far a ray's expected depth may drift from the surface it started on, however far it\ntravels, so long rays cannot leave the depth range of everything on screen. Used by both ray\ndepth models. Games spread depth differently, so very long draw distances may need a\ndifferent value (or Relative Depth Tolerances).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

// ============================================================================
// SECTION: Geometry Reconstruction
// How normals are rebuilt from depth.
// ============================================================================

uniform float SilhouetteAngle <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 30.0;
    ui_label = "Silhouette Angle (degrees) (EXPERT)";
    ui_tooltip = "A depth step between neighbouring pixels that is steeper than a surface this close to\nedge-on counts as a silhouette, not a slope. Higher = more steps count as silhouettes. Used\nby the normals rebuilt from depth (cascades, the full-resolution geometry of the upsample\nand the Occlusion).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5.0;

uniform bool SmoothNormals <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_label = "Smoothed Normals (EXPERT)";
    ui_tooltip = "Averages each normal rebuilt from depth with the rebuilt normals of 4 neighbours, for calmer\nGI and Occlusion on rough detail and noisy depth (normal denoising). Applies to the\ncascade-resolution geometry and to the full-resolution geometry of the upsample and the\nOcclusion; thin features keep their camera-facing normal. Off = the normals as rebuilt (no\nextra cost).";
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
> = 1.4;

uniform float NormalSmoothEdgeStop <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Normal Smoothing Edge Stop (EXPERT)";
    ui_tooltip = "Leaves neighbours that are off this pixel's surface plane out of the normal average. 0 =\nevery neighbour counts (a twig blends with the wall behind it), 1 = full edge stop. Does\nnothing with Smoothed Normals off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.2;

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
> = 2.75;

uniform float UpsampleNormalPower <
    ui_category = "GI Upsample (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Upsample Normal Power (EXPERT)";
    ui_tooltip = "Upsample taps count by their normal agreement raised to this. Higher = sharper at creases.\nDoes nothing with Bilinear.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.055;

// ============================================================================
// SECTION: Debug
// Look inside the pipeline: the radiance cascades, the CTAO, and what the shader measures for itself. Leave everything on Off for
// normal use.
// ============================================================================

uniform int DebugView <
    ui_category = "Debug"; ui_category_closed = false;
    ui_text = "\n- Radiance Cascades -\nThe light the cascades carry, together or one at a time.";
    ui_type = "combo";
    ui_items = "Off\0GI Only\0Bounce Only, no sky\0Cascade Visibility\0GI Before Denoise\0";
    ui_label = "Debug View";
    ui_tooltip = "Replaces the picture with the cascades' light, to check one stage at a time (times Debug\nGain, on Debug Albedo).\nGI Only / Bounce Only: the light by itself (the first thing to look at while tuning, it\nignores GI Intensity).\nCascade Visibility: the share of rays that reach nothing in any cascade (open sky or the far\nend of the reach), from the GI's own merge.\nGI Before Denoise: the light as gathered, before the accumulation and the denoise.";
> = 0;

uniform int CascadeDebugLevel <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
#if CRCGI_CASCADES == 8
    ui_items = "Off\0Cascade 1 (nearest)\0Cascade 2\0Cascade 3\0Cascade 4\0Cascade 5\0Cascade 6\0Cascade 7\0Cascade 8\0";
#elif CRCGI_CASCADES == 7
    ui_items = "Off\0Cascade 1 (nearest)\0Cascade 2\0Cascade 3\0Cascade 4\0Cascade 5\0Cascade 6\0Cascade 7\0";
#elif CRCGI_CASCADES == 6
    ui_items = "Off\0Cascade 1 (nearest)\0Cascade 2\0Cascade 3\0Cascade 4\0Cascade 5\0Cascade 6\0";
#elif CRCGI_CASCADES == 5
    ui_items = "Off\0Cascade 1 (nearest)\0Cascade 2\0Cascade 3\0Cascade 4\0Cascade 5\0";
#else
    ui_items = "Off\0Cascade 1 (nearest)\0Cascade 2\0Cascade 3\0Cascade 4\0";
#endif
    ui_label = "Show Single Cascade";
    ui_tooltip = "Shows ONE cascade on its own interval, with nothing merged in from the farther cascades (1 =\nnearest). Use it to tune Cascade Reach, the ray steps, the per-cascade denoise and the\nfar-cascade accumulation.";
> = 0;

uniform int CascadeDebugMode <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Radiance (interval only)\0Hit Coverage (fraction of rays that hit/blocked)\0Cascade Probes\0";
    ui_label = "Cascade Debug Shows";
    ui_tooltip = "What the single-cascade view shows. Radiance: the light that cascade's rays picked up (times\nDebug Gain). Hit Coverage: the fraction of its rays that hit or were blocked (white =\neverything hit), which shows how much of the screen the cascade actually reaches.\nCascade Probes: where every probe of every cascade sits this frame, as dots over the dimmed\npicture (one colour per cascade, nearest first: white, cyan, green, yellow, magenta, blue,\nsalmon, brown; larger dots for the coarser cascades). A ring instead of a dot is a probe\nthat could not be placed on a solid surface: orange = on a thin feature, red = on the sky or\nbeyond Max GI Distance. With Show Single Cascade set, only that cascade is drawn. Works\nwithout Show Single Cascade.";
> = 0;

uniform int DebugAlbedo <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Black\0White\0";
    ui_label = "Debug Albedo";
    ui_tooltip = "What the light of these views falls on. Black: only the light shows, and black means none.\nWhite: like light on white paper, white means none and every light shows as its colour,\nwhich makes weak and tinted light easier to see.";
> = 0;

uniform float DebugGain <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 1.0; ui_max = 40.0;
    ui_label = "Debug Gain";
    ui_tooltip = "Brightness multiplier for the views that show light. It has no effect on the normal image.";
> = 6.0;

uniform int OcclusionDebugView <
    ui_category = "Debug"; ui_category_closed = false;
    ui_text = "\n- CTAO -";
    ui_type = "combo";
    ui_items = "Off\0Occlusion\0CTAO Attenuation\0";
    ui_label = "CTAO View";
    ui_tooltip = "Comes before Debug View when both are on.\nOcclusion: the whole darkening factor as the picture gets it (mid grey = none, darker =\noccluded, lighter = lit up by a negative amount).\nCTAO Attenuation: where and how much of the occlusion is taken away, over the dimmed\npicture. Orange = the place is a light source (Emitter Influence: Occlusion), cyan = a thin\nfeature (Thin Feature Rejection), blue = beyond Max Occlusion Distance, dark grey = the\nmiddle of a flat surface, where nothing can occlude and nothing is worked out. The stronger\nthe colour, the more is gone.";
> = 0;

uniform int ShaderDebugView <
    ui_category = "Debug"; ui_category_closed = false;
    ui_text = "\n- Shader -\nMotion, camera, geometry, light sources and the off-screen canvas.";
    ui_type = "combo";
    ui_items = "Off\0Normals\0Normals of the Cascades\0Linear Depth\0Object Thickness (red = thin)\0Motion Flow\0Emitters (sampled light and light sources)\0Field of View Estimate\0Off-Screen Canvas\0Off-Screen Light Only\0";
    ui_label = "Shader View";
    ui_tooltip = "What the shader rebuilds or measures from the picture and the depth buffer. Comes before the\nother two views when several are on.\nNormals: every pixel's normal, rebuilt from depth (x right, y down, z away, times 0.5 plus\n0.5). A flat wall must be one even colour, speckle means the Field of View or depth setup is\noff.\nNormals of the Cascades: the smoothed ones the rays and probes use.\nLinear Depth: the sky must be clearly separate from the terrain (Sky Rejection Depth).\nObject Thickness: red = thin (the measured thickness against Object Thickness Cap).\nMotion Flow: the motion estimate (grey = still, blue = no good match).\nEmitters: what the shader samples light from and what it treats as a light source (grey =\nsampled light, orange = emitter, black = nothing sampled).\nField of View Estimate: a scale of 30 to 150 degrees across the top (white = the estimate,\nblue = the slider, green = measured this frame).\nOff-Screen Canvas: everything it remembers, the visible screen outlined in yellow (dark blue\n= nothing remembered yet). World-space memory is shown from inside its cube: the game's view\nin the middle and nearly everything around it, the edges of the cube in grey.\nOff-Screen Light Only: the GI with every on-screen hit treated as a blocker without light\nand no sky, so only light found in the canvas remains (times Debug Gain).";
> = 0;

// The view numbers the code tests. One view at a time: the shader's, then the CTAO's, then the cascades'.
int DbgView()
{
    if (ShaderDebugView > 0)
        return (ShaderDebugView == 1) ? 4 : ((ShaderDebugView == 3) ? 6 : ((ShaderDebugView == 4) ? 7 : ((ShaderDebugView == 5) ? 10
             : ((ShaderDebugView == 6) ? 11 : ((ShaderDebugView == 7) ? 12 : 0)))));
    if (OcclusionDebugView > 0)
        return (OcclusionDebugView == 1) ? 9 : 13;
    return (DebugView == 4) ? 8 : ((DebugView >= 1 && DebugView <= 3) ? DebugView : 0);
}
// 3 normals of the cascades, 7 canvas, 8 off-screen light only.
int GBView() { return (ShaderDebugView == 2) ? 3 : ((ShaderDebugView == 8) ? 7 : ((ShaderDebugView == 9) ? 8 : 0)); }

// ----------------------------------------------------------------------------
// Modules. A module whose master slider is 0 is off: every pass that only it needs returns at once here (discard keeps the target as
// it was), and the compute add-on does not dispatch those passes at all (the same tests are the manifest's pass conditions). The
// geometry passes (motion, full-resolution geometry, Prep) run while the GI or the occlusion is on; with GI Intensity and Occlusion
// Amount both 0 only the tonemapper conversion and the edge anti-aliasing are left. Debug views keep the GI path available. A pass
// that runs after the screen statistics also stops on a picture without depth (a menu, a map, a loading screen: SceneHasDepth).
// ----------------------------------------------------------------------------
bool DebugActive()   { return DebugView != 0 || OcclusionDebugView != 0 || ShaderDebugView != 0 || CascadeDebugLevel > 0 || CascadeDebugMode == 2; }
bool GIOn()          { return Intensity != 0.0 || DebugActive(); }
bool OcclusionOn()   { return OcclusionAmount != 0.0; }
bool GeometryOn()    { return GIOn() || OcclusionOn(); }
bool SkyOn()         { return GIOn() && ProcessSkyColor; }
bool SkyMapNeeded()  { return SkyOn() && SkyMapOn; }
// The canvas is read by the cascades only while Off-Screen Canvas is on (and shown by Shader View > Off-Screen Canvas).
// The world-space mode keeps a cube map of its own instead (PS_CamPose, PS_Cube).
bool CanvasOn()      { return GIOn() && OffscreenCanvas != 3 && (OffscreenCanvas != 0 || ShaderDebugView == 8); }
bool MultibounceOn() { return GIOn() && Multibounce && MultibounceAmount > 0.0; }
bool EdgeAAOn()      { return EdgeAA && DbgView() == 0 && GBView() == 0; }
bool PyramidOn()     { return GIOn(); }


// ----------------------------------------------------------------------------
// Textures / samplers
// ----------------------------------------------------------------------------

// Cascade-resolution geometry, split by how it is read.
// GeoZ: linear depth in full float precision. The ray march, the segment visibility and the depth pyramid read only this.
// GeoN: xy = octahedral view-space normal, z = linear depth in half precision (sky stored as 4; for weights and tests, never for hits),
//       w = object thickness. The denoise, upsample, temporal and probe-weight taps read only this (8 bytes instead of 16).
texture2D CRCGIV50_GeoZ { Width = RC_HALF_W; Height = RC_HALF_H; Format = R32F; };
texture2D CRCGIV50_GeoN { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sGeoZ { Texture = CRCGIV50_GeoZ; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sGeoN { Texture = CRCGIV50_GeoN; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// Thin-feature amount of each texel (0 = solid surface, 1 = a feature too thin to rebuild: foliage, grass, wires), from the depth
// selection of the Prep pass. The Occlusion fades out on it.
texture2D CRCGIV50_Thin { Width = RC_HALF_W; Height = RC_HALF_H; Format = R8; };
sampler2D sThin { Texture = CRCGIV50_Thin; };

// rgb = light a ray picks up where it hits, a = display luminance (change detection).
// Mips for the cone blur.
texture2D CRCGIV50_Rad { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 6; };
sampler2D sRad { Texture = CRCGIV50_Rad; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; };

// The cascades. rgb = merged radiance, a = transmittance: the share of rays that reached nothing (1 = open, 0 = hit/blocked).
// Linear filtering is used by the bilinear direction merge.
texture2D CRCGIV50_C0 { Width = RC_ATLAS_W0; Height = RC_ATLAS_H0; Format = RGBA16F; };
texture2D CRCGIV50_C1 { Width = RC_ATLAS_W1; Height = RC_ATLAS_H1; Format = RGBA16F; };
texture2D CRCGIV50_C2 { Width = RC_ATLAS_W2; Height = RC_ATLAS_H2; Format = RGBA16F; };
texture2D CRCGIV50_C3 { Width = RC_ATLAS_W3; Height = RC_ATLAS_H3; Format = RGBA16F; };
#if CRCGI_CASCADES >= 5
    texture2D CRCGIV50_C4 { Width = RC_ATLAS_W4; Height = RC_ATLAS_H4; Format = RGBA16F; };
#else
    texture2D CRCGIV50_C4 { Width = 1; Height = 1; Format = RGBA16F; };     // unused at 4 cascades
#endif
#if CRCGI_CASCADES >= 6
    texture2D CRCGIV50_C5 { Width = RC_ATLAS_W5; Height = RC_ATLAS_H5; Format = RGBA16F; };
#else
    texture2D CRCGIV50_C5 { Width = 1; Height = 1; Format = RGBA16F; };     // unused below 6 cascades
#endif
sampler2D sC0 { Texture = CRCGIV50_C0; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC1 { Texture = CRCGIV50_C1; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC2 { Texture = CRCGIV50_C2; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC3 { Texture = CRCGIV50_C3; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC4 { Texture = CRCGIV50_C4; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC5 { Texture = CRCGIV50_C5; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
#if CRCGI_CASCADES >= 7
texture2D CRCGIV50_C6 { Width = RC_ATLAS_W6; Height = RC_ATLAS_H6; Format = RGBA16F; };
sampler2D sC6 { Texture = CRCGIV50_C6; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
#endif
#if CRCGI_CASCADES >= 8
texture2D CRCGIV50_C7 { Width = RC_ATLAS_W7; Height = RC_ATLAS_H7; Format = RGBA16F; };
sampler2D sC7 { Texture = CRCGIV50_C7; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
#endif

// Probe tables: what every texel of a probe needs that depends only on the probe, computed once per probe (one texel per probe).
// G: xy = where the probe sits (uv), z = its depth, w = history validity of the probe (0 = new area, 1 = settled).
// W: weights of the 4 bilinear parent probes for the merge (probe weight x bilinear weight; the merge divides by these).
// H: weights of the 4 history probes of the far-cascade accumulation, already normalised.
// R: xy = first history probe index, z = history trust, w = the 4 parent segment visibilities, packed (0 = all clear).
#define CRCGI_DEFINE_PROBE_TABLE(L, TW, TH) \
    texture2D CRCGIV50_PT##L##G { Width = TW; Height = TH; Format = RGBA32F; }; \
    texture2D CRCGIV50_PT##L##W { Width = TW; Height = TH; Format = RGBA32F; }; \
    texture2D CRCGIV50_PT##L##H { Width = TW; Height = TH; Format = RGBA16F; }; \
    texture2D CRCGIV50_PT##L##R { Width = TW; Height = TH; Format = RGBA32F; }; \
    sampler2D sPT##L##G { Texture = CRCGIV50_PT##L##G; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; }; \
    sampler2D sPT##L##W { Texture = CRCGIV50_PT##L##W; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; }; \
    sampler2D sPT##L##H { Texture = CRCGIV50_PT##L##H; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; }; \
    sampler2D sPT##L##R { Texture = CRCGIV50_PT##L##R; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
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
#if CRCGI_CASCADES >= 7
CRCGI_DEFINE_PROBE_TABLE(6, RC_PROBES_W6, RC_PROBES_H6)
#endif
#if CRCGI_CASCADES >= 8
CRCGI_DEFINE_PROBE_TABLE(7, RC_PROBES_W7, RC_PROBES_H7)
#endif

// Gathered GI at cascade resolution: rgb = GI (physical light, no bounce shaping yet), a = cascade transmittance (the light guard of
// the temporal accumulation, the visibility debug views).
texture2D CRCGIV50_Raw { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sRaw { Texture = CRCGIV50_Raw; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sRawLin { Texture = CRCGIV50_Raw; };   // debug view between texels

// Per cascade-0 probe: rgb = mean radiance, a = mean transmittance of its cells;
// P0B.r = sky-weighted transmittance, gba = sky map colour.
texture2D CRCGIV50_P0A { Width = RC_P0_W; Height = RC_P0_H; Format = RGBA16F; };
texture2D CRCGIV50_P0B { Width = RC_P0_W; Height = RC_P0_H; Format = RGBA16F; };
sampler2D sP0A { Texture = CRCGIV50_P0A; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sP0B { Texture = CRCGIV50_P0B; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Temporal accumulation of the raw gather, kept before the blur: rgb = GI (physical), a = linear depth. This is the light every
// feedback path reads (multibounce, relit pickup), so the blur never feeds back into the rays. Hist = last frame's copy: every pass
// before the temporal one reads this name (the compute build swaps the two textures, so TA holds an older frame until it is written).
texture2D CRCGIV50_TA { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sTA    { Texture = CRCGIV50_TA; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sTALin { Texture = CRCGIV50_TA; };
#if CRCGI_SECONDARY_DIVISOR > 0
texture2D CRCGIV50_Hist { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
#else
texture2D CRCGIV50_Hist { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 5; };   // mips: the per-hit multibounce read
#endif
sampler2D sHist { Texture = CRCGIV50_Hist; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHistLin { Texture = CRCGIV50_Hist; };
// Moments of the accumulated GI (r = mean luminance, g = mean of squares -> per-pixel variance) and last frame's copy.
texture2D CRCGIV50_Mom     { Width = RC_HALF_W; Height = RC_HALF_H; Format = RG16F; };
texture2D CRCGIV50_MomPrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = RG16F; };
sampler2D sMom     { Texture = CRCGIV50_Mom;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sMomPrev { Texture = CRCGIV50_MomPrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Denoise (a-trous ping-pong): rgb = GI, a = variance.
// Den = the result: rgb = GI after bounce shaping (what is shown), a = the image's luminance at the texel (Luma.r, for Surface Albedo
// Response: the upsample reads both with one fetch).
texture2D CRCGIV50_DenTmp  { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
texture2D CRCGIV50_DenTmp2 { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
texture2D CRCGIV50_Den     { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sDenTmp  { Texture = CRCGIV50_DenTmp; };
sampler2D sDenTmp2 { Texture = CRCGIV50_DenTmp2; };
sampler2D sDen     { Texture = CRCGIV50_Den; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sDenLin  { Texture = CRCGIV50_Den; };

// Once per frame: sky tint (current frame only).
texture2D CRCGIV50_SkyA { Width = 1; Height = 1; Format = RGBA16F; };
sampler2D sSkyA { Texture = CRCGIV50_SkyA; };
texture2D CRCGIV50_TM { Width = 1; Height = 1; Format = RGBA32F; };       // tonemapper conversion: x = exposure gain
sampler2D sTM { Texture = CRCGIV50_TM; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV50_Lum { Width = 1; Height = 1; Format = RGBA16F; };            // screen average brightness (log average of the surfaces in view)
sampler2D sLum { Texture = CRCGIV50_Lum; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Motion flow: colour of this frame and of the previous one (cascade resolution, with mips), and a coarse-to-fine block-matching
// flow on their mips. Flow.xy = where the picture moved since last frame (full-res px, previous -> current), Flow.z = how badly the
// best match still disagrees (mean luminance difference).
texture2D CRCGIV50_Luma     { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 4; };   // rgb = Y Co Cg of the image
texture2D CRCGIV50_LumaPrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 4; };   // rgb = Y Co Cg, previous frame
sampler2D sLuma     { Texture = CRCGIV50_Luma; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; };
sampler2D sLumaPrev { Texture = CRCGIV50_LumaPrev; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; };
texture2D CRCGIV50_AgePrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = R16F; };
sampler2D sAgePrev  { Texture = CRCGIV50_AgePrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// Frames of history behind each pixel of the accumulated GI.
texture2D CRCGIV50_Age { Width = RC_HALF_W; Height = RC_HALF_H; Format = R16F; };
sampler2D sAge { Texture = CRCGIV50_Age; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV50_Flow3 { Width = RC_HALF_W / 8; Height = RC_HALF_H / 8; Format = RGBA16F; };
texture2D CRCGIV50_Flow2 { Width = RC_HALF_W / 4; Height = RC_HALF_H / 4; Format = RGBA16F; };
texture2D CRCGIV50_Flow1 { Width = RC_HALF_W / 2; Height = RC_HALF_H / 2; Format = RGBA16F; };
texture2D CRCGIV50_Flow0 { Width = RC_HALF_W;     Height = RC_HALF_H;     Format = RGBA16F; };
sampler2D sFlow3 { Texture = CRCGIV50_Flow3; };
sampler2D sFlow2 { Texture = CRCGIV50_Flow2; };
sampler2D sFlow1 { Texture = CRCGIV50_Flow1; };
sampler2D sFlow0 { Texture = CRCGIV50_Flow0; };

// Last frame's GeoN (to validate reprojected history) and the min / max depth pyramid of this frame's geometry:
// rg = (nearest, farthest) surface depth in the footprint, sky ignored (min 1 / max 0 where there is only sky). Half precision is
// enough for both: they are compared with tolerances of a percent or more of the depth, never used as hit positions.
texture2D CRCGIV50_GeoPrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sGeoPrev { Texture = CRCGIV50_GeoPrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV50_Pyr1 { Width = RC_HALF_W / 2; Height = RC_HALF_H / 2; Format = RG16F; };
texture2D CRCGIV50_Pyr2 { Width = RC_HALF_W / 4; Height = RC_HALF_H / 4; Format = RG16F; };
texture2D CRCGIV50_Pyr3 { Width = RC_HALF_W / 8; Height = RC_HALF_H / 8; Format = RG16F; };
sampler2D sPyr1 { Texture = CRCGIV50_Pyr1; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sPyr2 { Texture = CRCGIV50_Pyr2; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sPyr3 { Texture = CRCGIV50_Pyr3; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Per-cascade history of the accumulated cascades (levels 1 and up = cascades 2 to 8, see Far Cascades: Accumulate From).
// Written by the pass of cascade 1 (Cascade0, the last cascade of the frame), so no separate copy pass is needed.
texture2D CRCGIV50_HC1 { Width = RC_ATLAS_W1; Height = RC_ATLAS_H1; Format = RGBA16F; };
texture2D CRCGIV50_HC2 { Width = RC_ATLAS_W2; Height = RC_ATLAS_H2; Format = RGBA16F; };
texture2D CRCGIV50_HC3 { Width = RC_ATLAS_W3; Height = RC_ATLAS_H3; Format = RGBA16F; };
#if CRCGI_CASCADES >= 5
    texture2D CRCGIV50_HC4 { Width = RC_ATLAS_W4; Height = RC_ATLAS_H4; Format = RGBA16F; };
#else
    texture2D CRCGIV50_HC4 { Width = 1; Height = 1; Format = RGBA16F; };
#endif
#if CRCGI_CASCADES >= 6
    texture2D CRCGIV50_HC5 { Width = RC_ATLAS_W5; Height = RC_ATLAS_H5; Format = RGBA16F; };
#else
    texture2D CRCGIV50_HC5 { Width = 1; Height = 1; Format = RGBA16F; };
#endif
sampler2D sHC1 { Texture = CRCGIV50_HC1; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHC2 { Texture = CRCGIV50_HC2; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHC3 { Texture = CRCGIV50_HC3; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHC4 { Texture = CRCGIV50_HC4; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHC5 { Texture = CRCGIV50_HC5; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#if CRCGI_CASCADES >= 7
texture2D CRCGIV50_HC6 { Width = RC_ATLAS_W6; Height = RC_ATLAS_H6; Format = RGBA16F; };
sampler2D sHC6 { Texture = CRCGIV50_HC6; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#endif
#if CRCGI_CASCADES >= 8
texture2D CRCGIV50_HC7 { Width = RC_ATLAS_W7; Height = RC_ATLAS_H7; Format = RGBA16F; };
sampler2D sHC7 { Texture = CRCGIV50_HC7; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#endif

// Full-resolution geometry at half the screen per axis (GEO_W x GEO_H): each texel is one screen pixel (GeoSource), rg =
// octahedral normal, b = thin feature (1 = a pixel in front of both sides 1 pixel away along 4 axes or 2 pixels away along x or y: a
// twig, a wire, a blade of grass), a = that pixel's linear depth, so a reader can tell which texel lies on its own surface
// (GeoFullAt). Read by Prep, the upsample (receiver normal), the Occlusion and the resolve.
texture2D CRCGIV50_GeoFull { Width = GEO_W; Height = GEO_H; Format = RGBA16F; };
sampler2D sGeoFull { Texture = CRCGIV50_GeoFull; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#if CRCGI_EDGE_AA
// Edge anti-aliasing: silhouette edges of every pixel (r = on its left side, g = on its top side), at full resolution (Edges pass).
texture2D CRCGIV50_Edges   { Width = BUFFER_WIDTH; Height = BUFFER_HEIGHT; Format = RG8; };
sampler2D sEdges { Texture = CRCGIV50_Edges; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#endif

// The occlusion's two-stage visibility bitmask, at the occlusion resolution (CRCGI_OCCLUSION_DIVISOR; by default half the screen):
// x = this frame's visibility, y = the linear depth it belongs to (the filter, the upsample and the history weigh by it). Only rendered
// while Occlusion Amount is not 0.
texture2D CRCGIV50_ContactAcc  { Width = CT_W; Height = CT_H; Format = RGBA16F; };   // x = visibility, y = depth, z = occluder distance (pixels), w = thin mark
// How much of the sky above a place the occlusion's broad stage found open (1 = all of it, or nothing known). Next frame's cascades read it.
texture2D CRCGIV50_ContactSky  { Width = CT_W; Height = CT_H; Format = R8; };
sampler2D sContactSky     { Texture = CRCGIV50_ContactSky;  MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sContactAcc     { Texture = CRCGIV50_ContactAcc;  MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// Flat tiles: per 8 x 8 cascade texels, the plane of the tile's inverse depth (rg = slope per texel, b = at the tile's centre) and how
// far its texels stand off it (a, relative; 1 = not one surface), then whether nothing within the occlusion's whole reach stands above
// that plane (ContactFlat, 1 = nothing: the middle of a wall or floor, where the bitmask is not built).
texture2D CRCGIV50_ContactTiles { Width = CT_TILES_W; Height = CT_TILES_H; Format = RGBA32F; };
texture2D CRCGIV50_ContactFlat  { Width = CT_TILES_W; Height = CT_TILES_H; Format = R8; };
sampler2D sContactTiles   { Texture = CRCGIV50_ContactTiles; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sContactFlat    { Texture = CRCGIV50_ContactFlat;  MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// Full filter: history pass (ContactTemporal, last frame's = ContactHist), then the blur ping-pong.
texture2D CRCGIV50_ContactTemporal { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactTemporal { Texture = CRCGIV50_ContactTemporal; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
texture2D CRCGIV50_ContactHist { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactHist    { Texture = CRCGIV50_ContactHist; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// T1 = horizontal result, T2 = final, with b = the surround the Occlusion compares it with (the plane-weighted ring of radius Occlusion
// Surround Range around the texel).
texture2D CRCGIV50_ContactT1 { Width = CT_W; Height = CT_H; Format = RGBA16F; };
texture2D CRCGIV50_ContactT2 { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactT1      { Texture = CRCGIV50_ContactT1;   MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sContactT2      { Texture = CRCGIV50_ContactT2;   MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sContactT2Lin   { Texture = CRCGIV50_ContactT2;   MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
#if CRCGI_SECONDARY_DIVISOR > 0
// Multibounce map: last frame's accumulated GI reprojected onto this frame's surfaces, premultiplied by its validity (rgb) with the
// validity in alpha, mipped so a ray can read it over the penumbra of the cascade that found the hit.
texture2D CRCGIV50_MB { Width = SEC_W; Height = SEC_H; Format = RGBA16F; MipLevels = 5; };
sampler2D sMB { Texture = CRCGIV50_MB; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; AddressU = CLAMP; AddressV = CLAMP; };
#endif

// Off-screen canvas (the radiance cache of what left the screen), in two textures:
// Canvas:  rgb = the light a ray picks up there (pickup and bounce), a = trust (1 = seen this frame, fading once off screen; the light
//          itself is kept at full strength).
// CanvasZ: r = distance from the camera, in full float (0 = nothing known yet). A distance, not the linear depth, because it stays
//          the same when the camera turns: the depth of a remembered point is rebuilt for wherever it sits on the canvas now.
//          g = contact occlusion: how occluded the surface was (1 - its filtered contact visibility) x Canvas Occlusion Memory.
//          b = cascade enclosure: the share of the GI's rays that found something there (1 - the cascades' transmittance).
//          a = trust, the same as the canvas's (a ray takes it through CanvasTrustCurve).
//          g and b are taken from last frame's results where the picture moved from, only if that was the same surface (depth within
//          5 %); they stay as they were stored while the texel is off screen, and the trust alone fades.
// A ray reads CanvasZ first (16 bytes) and the light only where it can hit.
texture2D CRCGIV50_Canvas      { Width = CANVAS_W; Height = CANVAS_H; Format = RGBA16F; };
texture2D CRCGIV50_CanvasPrev  { Width = CANVAS_W; Height = CANVAS_H; Format = RGBA16F; };
texture2D CRCGIV50_CanvasZ     { Width = CANVAS_W; Height = CANVAS_H; Format = RGBA32F; };
texture2D CRCGIV50_CanvasZPrev { Width = CANVAS_W; Height = CANVAS_H; Format = RGBA32F; };
sampler2D sCanvas      { Texture = CRCGIV50_Canvas;      MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
sampler2D sCanvasPrev  { Texture = CRCGIV50_CanvasPrev;  MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
sampler2D sCanvasZ     { Texture = CRCGIV50_CanvasZ;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
sampler2D sCanvasZPrev { Texture = CRCGIV50_CanvasZPrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };

// The world-space canvas, a cube map around an anchor point near the camera, in directions that stay fixed to the world:
// Cube:  rgb = the light a ray picks up there (pickup and bounce), a = trust (1 = as seen, less after the scene's light changed).
// CubeZ: r = distance from the anchor (0 = never seen, CUBE_SKY = sky), gb = the surface's normal in the world (octahedral), a = contact
//        occlusion and cascade enclosure, in 5 bits each.
// CamPose, 3 x 1: 0 = the camera's orientation (camera to world, a quaternion), 1 = xyz the camera's position from the anchor, w = 1 on a
// frame that moves the anchor to the camera, 2 = x how much the trust shrinks this frame, y = the share of the upward directions seen so
// far that are open sky, z = the share of the upward directions seen at all.
texture2D CRCGIV50_Cube        { Width = CUBE_W; Height = CUBE_H; Format = RGBA16F; };
texture2D CRCGIV50_CubePrev    { Width = CUBE_W; Height = CUBE_H; Format = RGBA16F; };
texture2D CRCGIV50_CubeZ       { Width = CUBE_W; Height = CUBE_H; Format = RGBA16F; };
texture2D CRCGIV50_CubeZPrev   { Width = CUBE_W; Height = CUBE_H; Format = RGBA16F; };
texture2D CRCGIV50_CamPose     { Width = 3; Height = 1; Format = RGBA32F; };
texture2D CRCGIV50_CamPosePrev { Width = 3; Height = 1; Format = RGBA32F; };
sampler2D sCube        { Texture = CRCGIV50_Cube;        MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCubePrev    { Texture = CRCGIV50_CubePrev;    MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCubeZ       { Texture = CRCGIV50_CubeZ;       MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCubeZPrev   { Texture = CRCGIV50_CubeZPrev;   MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCamPose     { Texture = CRCGIV50_CamPose;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCamPosePrev { Texture = CRCGIV50_CamPosePrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
static const float CUBE_SKY = 6.0e4;

// Automatic field of view. CamSamples: the motion measured at a grid of points (see CamPoint, xy in screen units -1..1).
// CamState and its previous frame, 6 x 1: texel 0 = the estimate (x = tan of half the vertical
// field of view, y = its variance, z = this frame's measurement against it in standard deviations, 0 = none used, w = the slider's
// value it started from); texels 1-3 = this frame's camera motion (the fit's nine unknowns, then the effective number of points,
// the fit's residual in pixels and 1 if the motion can be used), read by the world-space canvas; texel 4 = the camera this frame
// (x = camera cut (1), y = camera speed in percent of the screen height per frame, zw = the camera's mean motion in full-resolution
// pixels), read by the canvas and the temporal filters; texel 5 = the frame's sub-pixel shift (xy = the shift in full-resolution
// pixels, the TAA / DLSS / FSR jitter between this frame and the last, z = the weight it rests on), read by every history lookup.
#define CAM_GRID_W 16   // the CamSamples texture size below
#define CAM_GRID_H 9
texture2D CRCGIV50_CamSamples   { Width = 16; Height = 9; Format = RGBA32F; };
sampler2D sCamSamples { Texture = CRCGIV50_CamSamples; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// One texel of CamSamples: xy = the motion; z = the place in the point's cell it was measured at (0-24, a 5 x 5 grid; a cell's middle is
// often a flat wall or the sky, with a corner to lock onto next to it) in front of the decimal point and its weight behind it; w = the
// direction the picture changes most in there (an angle, 0-255 for half a turn) in front of the point, and how well the motion is
// known across that direction compared with along it behind it: 1 = a corner or texture, 0 = an edge, which can slide along itself.
// Returns the place on screen of grid point g; s.z becomes the weight, n the direction (pixels), across the share.
float2 CamPoint(float2 g, inout float4 s, out float2 n, out float across)
{
    float k = floor(s.z);
    s.z -= k;
    float a = floor(s.w);
    across = s.w - a;
    n = float2(cos(a * (3.14159265 / 256.0)), sin(a * (3.14159265 / 256.0)));
    return g + (float2(k - 5.0 * floor(k / 5.0), floor(k / 5.0)) - 2.0) / (5.0 * float2(CAM_GRID_W, CAM_GRID_H));
}
texture2D CRCGIV50_CamState     { Width = 6; Height = 1; Format = RGBA32F; };
texture2D CRCGIV50_CamStatePrev { Width = 6; Height = 1; Format = RGBA32F; };
sampler2D sCamState     { Texture = CRCGIV50_CamState;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCamStatePrev { Texture = CRCGIV50_CamStatePrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
float GetLinearDepth(float2 uv)
{
    return ReShade::GetLinearizedDepth(uv);
}
float4 CamStateAt(int i) { return tex2Dlod(sCamState, float4((float(i) + 0.5) / 6.0, 0.5, 0, 0)); }
// The motion search (Flow0) moves in whole steps of 2 pixels, so a sub-pixel shift of the whole picture (the jitter of TAA, DLSS or
// FSR when it reaches ReShade unresolved, or what is left of a slow pan) never reaches it. Every history lookup adds the measured
// shift (CamMotion, texel 5): where this pixel was last frame = uv - (motion + shift) * pixel size.
float2 JitterDelta() { return CamStateAt(5).xy; }
float2 HistoryUV(float2 uv, float2 flow) { return uv - (flow + JitterDelta()) * ReShade::PixelSize; }
// What reads the camera motion's nine-unknown fit: the automatic field of view (and its debug view).
bool CamNeeded() { return AutoFOV != 0 || DbgView() == 12; }
// How still the camera is (0 = moving, 1 = still), from its speed this frame (CamState texel 4, percent of the screen height per
// frame). With a still camera the per-frame jitter of settled cascade probes fades, so a converged picture
// keeps one pattern: no shimmer, and the same work every frame.
// While the colour jitters (an upscaler is on) the damping fades too, so the R2 ray jitter stays active and averages the
// upscaler's oscillation out.
float StillCameraFactor()
{
    return TemporalOn ? (1.0 - smoothstep(0.02, 0.15, CamStateAt(4).y))
                        * (1.0 - smoothstep(0.04, 0.20, length(JitterDelta()))) : 0.0;
}

// Sky map and its previous frame.
texture2D CRCGIV50_SkyMap     { Width = SKYMAP_W; Height = SKYMAP_H; Format = RGBA16F; MipLevels = 7; };
texture2D CRCGIV50_SkyMapPrev { Width = SKYMAP_W; Height = SKYMAP_H; Format = RGBA16F; };
sampler2D sSkyMap     { Texture = CRCGIV50_SkyMap;     MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
sampler2D sSkyMapPrev { Texture = CRCGIV50_SkyMapPrev; MinFilter = POINT;  MagFilter = POINT;  MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };

// ----------------------------------------------------------------------------
// Basic helpers
// ----------------------------------------------------------------------------

// GetLinearDepth is defined in 15_resources.fxh.

// NaN / Inf guard, checked on the bits so no compiler can fold it away.
bool IsBad(float3 v) { return any((asuint(v) & 0x7F800000u) == 0x7F800000u); }
float3 Finite(float3 v) { return IsBad(v) ? float3(0, 0, 0) : v; }            // GI may be negative after saturation boost
float3 Clean(float3 v)  { return IsBad(v) ? float3(0, 0, 0) : max(v, 0.0); }  // light is never negative

// Scale-invariant depth distance: a gap of 0.05 means something very different at depth 0.1
// than at depth 0.8.
// Relative Depth Tolerances: 1 at Tolerance Reference Depth, proportional to the depth elsewhere. Scales the absolute
// linear-depth tolerances so they stay valid when the far plane is very far (see the Depth Separation settings).
// Automatic Relative Depth Tolerances: when the surfaces in view sit very close to the camera in linear depth (median below 0.02:
// racing, flight, games with a very long far plane), the tolerances scale with depth on their own, fully at a median of 0.005. Set
// by SceneHasDepth() for the pass that calls it (the passes after the screen statistics); 0 elsewhere, which is the slider alone.
static float gDepthTolAuto = 0.0;

float DepthTolScale(float z)
{
    return lerp(1.0, max(z, 1.0e-5) / DepthTolReference, max(DepthTolScaling, gDepthTolAuto));
}

float DepthEps(float z) { return 0.05 * DepthTolScale(z); }

float RelDepth(float a, float b)
{
    float m = min(a, b);
    return abs(a - b) / (m + 0.02 * DepthTolScale(m));
}

float3 SRGBToLinear(float3 c) { return (c <= 0.04045) ? c / 12.92 : pow(abs((c + 0.055) / 1.055), 2.4); }
float3 LinearToSRGB(float3 c) { return (c <= 0.0031308) ? c * 12.92 : 1.055 * pow(abs(c), 1.0 / 2.4) - 0.055; }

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

// Raises (gain above 1) or lowers the saturation S = (max - min) / max of a colour to 1 - (1 - S)^gain, hue and luminance unchanged.
float3 SaturationGain(float3 c, float gain)
{
    c = max(c, 0.0);
    float mx = max(c.r, max(c.g, c.b));
    float sat = saturate((mx - min(c.r, min(c.g, c.b))) / max(mx, 1.0e-7));
    if (gain == 1.0 || sat <= 1.0e-4 || mx <= 1.0e-7)
        return c;
    float3 s = mx - (mx - c) * ((1.0 - pow(max(1.0 - sat, 0.0), gain)) / sat);
    return s * (dot(c, LUMA) / max(dot(s, LUMA), 1.0e-7));
}

// Soft limit on the light one surface hands on: unchanged up to 'knee', logarithmic above it (value and slope are continuous). A hard
// limit makes a lamp, a sunlit wall and a grey one equally bright and the bounce loses its direction; the log keeps their order.
float3 SoftKnee(float3 color, float knee)
{
    float lum = dot(color, LUMA);
    return (lum > knee) ? color * (knee * (1.0 + log(lum / knee)) / lum) : color;
}

// How much a surface of display luminance lum counts as a light source (0..1).
float EmitterFactor(float lum)
{
    float range = max(EmitterThreshold / EmitterSensitivity, 0.01);
    return smoothstep(EmitterThreshold, EmitterThreshold + range * 0.5, lum);
}

// A light source stands out from the scene: its strongest channel is far above the average luminance. A lit diffuse surface is only
// a little above it, however bright in absolute terms. 0..1; avgLum is last frame's average display luminance.
float EmitterContrast(float peak, float avgLum) { return smoothstep(1.8, 3.2, peak / max(avgLum, 0.05)); }

// Surface Bounce Threshold is meant for a daylit picture (average 0.35). In a darker one every surface is darker by the same factor,
// so the threshold follows the average: a night wall hands on the same share of its light as it would by day.
float ExposedBounceThreshold(float avgLum) { return SurfaceBounceThreshold * clamp(avgLum / 0.35, 0.1, 1.0); }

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
        // White balance (von Kries: one gain per channel), scaled so a grey keeps its luminance.
        float3 wb = float3(1.0 + TemperatureStrength * GITemperature, 1.0, 1.0 - TemperatureStrength * GITemperature);
        color *= wb / dot(wb, LUMA);
    }
    return color;
}

float3 ApplyBounceCurve(float3 c)
{
    float l = dot(c, LUMA);
    if (abs(BounceContrast - 1.0) < 0.001 || l <= 1e-5)
        return c;
    float s = pow(l / max(SRGBToLinear(BouncePivot.xxx).x, 1.0e-5), BounceContrast - 1.0);
    return c * clamp(s, 0.0, BounceMaxGain);
}

float GetDistanceFade(float depth)
{
    float cutoff = GIDistanceCutoff;
    float fadeStart = cutoff * (1.0 - GIDistanceFadeWidth);
    return 1.0 - smoothstep(fadeStart, cutoff, depth);
}

// The Occlusion's own draw distance, the same fade as the GI's with its own two settings.
float GetOcclusionDistanceFade(float depth)
{
    float cutoff = OcclusionDistanceCutoff;
    float fadeStart = cutoff * (1.0 - OcclusionDistanceFadeWidth);
    return 1.0 - smoothstep(fadeStart, cutoff, depth);
}

// Falloff of a hit: Hit Distance Falloff on the travel as a fraction of the full reach (t = 0..1), times the receiver's
// distance fade. Both are free of screen resolution and divisor.
float HitFalloff(float t, float receiverDepth)
{
    float f = 1.0 / (1.0 + 16.0 * HitDistanceFalloff * t * t);
    return f * lerp(1.0, saturate(1.0 - receiverDepth), ProximityCameraDistanceInfluence);
}


// This frame's screen statistics (PS_LumStats, run before the passes that call this): loads the automatic depth tolerance for the
// calling pass and returns false on a flat picture (a loading screen, a map, a menu: no depth anywhere on screen), where the GI and
// the Occlusion switch off for the frame and the image is left as it is. A debug view keeps everything running.
bool SceneHasDepth()
{
    float4 s = tex2Dlod(sLum, float4(0.5, 0.5, 0, 0));
    gDepthTolAuto = 1.0 - smoothstep(0.005, 0.02, s.z);
    return s.y >= 1.0e-5 || DebugActive();
}

// A GI pass that runs after the screen statistics: the GI is on and the picture has depth.
bool GIPassOn() { return GIOn() && SceneHasDepth(); }

#ifdef CRCGI_COMPUTE_KERNEL
// Without a fog capture profile (mask flag 512): far-ish places where depth varies a lot while brightness barely does are taken
// for a fog or haze veil. 0..1. Off in dark pictures, where everything has little contrast.
float EstimateFogVeil(float2 uv, float z)
{
    if (!FogVeilFallback || (CRCGI_UIMaskFlags & 512u) != 0u || FogDimsLighting <= 0.0 || z <= 0.12 || z >= SkyDepthThreshold)
        return 0.0;
    float2 range = tex2Dlod(sPyr2, float4(uv, 0, 0)).xy;               // min, max depth around
    float spread = (range.y - range.x) / max(range.y, 1.0e-4);
    float mean = tex2Dlod(sLuma, float4(uv, 0, 2)).r;
    float contrast = abs(tex2Dlod(sLuma, float4(uv, 0, 0)).r - mean) / (mean + 0.05);   // luma (the Y of YCoCg)
    float lit = smoothstep(0.08, 0.2, tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x);
    return smoothstep(0.15, 0.5, spread) * (1.0 - smoothstep(0.03, 0.12, contrast)) * lit;
}
float FogCoverage(float2 uv)
{
    if ((CRCGI_UIMaskFlags & 512u) != 0u)
        return CRCGI_UIMaskTex.SampleLevel(CRCGI_SS_POINT, uv, 0).g;   // imported translucent capture: about the fog's opacity
    return EstimateFogVeil(uv, GetLinearDepth(uv));
}
#endif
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

// The light transport (pickup, rays, bounce, history, the added light) runs in linear light: light adds up in energy, not in the
// encoded values of the image. The work signal's sRGB encoding is taken off where light is picked up and put back in the composite.
float3 WorkToLight(float3 w) { return SRGBToLinear(max(w, 0.0)); }
float3 LightToWork(float3 l) { return LinearToSRGB(max(l, 0.0)); }
float  LumToLight(float w)   { return SRGBToLinear(max(w, 0.0).xxx).x; }
float  LumToWork(float l)    { return LinearToSRGB(max(l, 0.0).xxx).x; }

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

// The whole tonemapper state (PS_TM): x = gain, y = pivot (TMStateCalc), z = 0, w = display / scene ratio of mid grey on the Input
// Tonemapper (normalises the HDR Light Pickup).
float4 TMStateFull()
{
    float4 st = TMStateCalc();
    st.w = TonemapSel(GameTonemap, float3(0.18, 0.18, 0.18)).x / 0.18;
    st.z = 0.0;
    return st;
}

// The state as the passes read it. The compute build works it out inside the screen statistics (one dispatch less), which run after
// the light pickup, so the passes before them read last frame's: the same values unless a tonemapper setting changed that frame.
// Before the state was first written (the first frame) it is worked out here.
float4 TMState()
{
    float4 st = tex2Dlod(sTM, float4(0.5, 0.5, 0, 0));
#if defined(CRCGI_COMPUTE_KERNEL)
    [branch]
    if (!(st.x > 0.0))
        st = TMStateFull();
#endif
    return st;
}

float3 ConvertTone(float3 c)
{
    float4 st = TMState();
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

// pow for a weight in 0..1 at rc precision, with PowN's fast paths.
rc_float PowNRc(rc_float x, float p) { return (p == 1.0) ? x : ((p == 2.0) ? x * x : rc_float(pow(x, rc_float(p)))); }

// The screen pixel GeoFull texel t stands for: the pixel under the texel's centre (exact integer arithmetic, so every pass agrees).
int2 GeoSource(int2 t) { return ((2 * t + 1) * int2(BUFFER_WIDTH, BUFFER_HEIGHT)) / (2 * int2(GEO_W, GEO_H)); }

// How far the screen point P (view space, depth z) lies from the surface of GeoFull texel g at texel t, in multiples of the depth
// tolerance (below 1 = the same surface). The distance is taken from the texel's tangent plane, so a slanted floor matches its
// neighbours while a twig in front of a wall does not.
float GeoFullMiss(float4 g, int2 t, float3 P, float z)
{
    float2 su = (float2(GeoSource(t)) + 0.5) / float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    float3 n = OctDecode(g.xy);
    float tol = max(2.0 * TexelSizeFull(z), 0.004 * z);
    return abs(dot(P - ViewPos(su, g.w), n)) / tol;
}

// Full-resolution normal (xyz) and thin flag (w) at screen position u of depth z. GeoFull holds 1 of every 2 pixels per axis: the
// nearest texel is used when it lies on this pixel's surface, else the best of the 4 around; a pixel that matches none of them is a
// feature narrower than the texels (a wire, a twig, a gap between leaves) and is treated as thin, facing the camera, as the
// geometry pass treats thin pixels.
float4 GeoFullAtZ(float2 u, float z)
{
    const float2 gs = float2(GEO_W, GEO_H);
    int2 t0 = clamp(int2(u * gs), int2(0, 0), int2(GEO_W - 1, GEO_H - 1));
    float4 g = tex2Dlod(sGeoFull, float4((float2(t0) + 0.5) / gs, 0, 0));
    if (z >= SkyDepthThreshold)
        return float4(OctDecode(g.xy), g.z);
    float3 P = ViewPos(u, z);
    [branch]
    if (GeoFullMiss(g, t0, P, z) > 1.0)
    {
        int2 i0 = int2(floor(u * gs - 0.5));
        float best = 1.0e9;
        float4 gb = g;
        [unroll]
        for (int k = 0; k < 4; k++)
        {
            int2 t = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), int2(GEO_W - 1, GEO_H - 1));
            float4 gk = tex2Dlod(sGeoFull, float4((float2(t) + 0.5) / gs, 0, 0));
            float m = (gk.w < SkyDepthThreshold) ? GeoFullMiss(gk, t, P, z) : 1.0e9;
            if (m < best)
            {
                best = m;
                gb = gk;
            }
        }
        if (best > 1.0)
            return float4(-normalize(P), 1.0);
        g = gb;
    }
    return float4(OctDecode(g.xy), g.z);
}

float4 GeoFullAt(float2 u) { return GeoFullAtZ(u, GetLinearDepth(u)); }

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
    float nsr = max(floor(NormalSmoothTexels * RC_DIV + 0.5), 1.0);   // texels -> whole screen pixels
    float2 o = ReShade::PixelSize * nsr;
    float foot = max(TexelSizeFull(pc.z) * max(nsr, 1.0), 1e-6);
    float3 sum = n;
    float4 zn;
    [unroll]
    for (int t = 0; t < 4; t++)
        zn[t] = max(GetLinearDepth(uv + o * OFFS[t]), 1e-4);
    // A flat or gently curved surface: all four neighbours lie on this pixel's tangent plane (within a tenth of the footprint). The
    // slopes across the whole cross are then the average of the normals along it, from depths twice the radius apart, so steadier
    // than four more 3 x 3 fits and without their 32 depth reads.
    float4 wn = rcp(zn);                                       // inverse depth: linear across the screen on a plane
    float wc = rcp(pc.z);
    float2 bend = float2(abs(wn.x + wn.y - 2.0 * wc), abs(wn.z + wn.w - 2.0 * wc)) * 0.5 * pc.z * pc.z;
    [branch]
    if (max(bend.x, bend.y) < 0.1 * foot && max(max(zn.x, zn.y), max(zn.z, zn.w)) < SkyDepthThreshold)
    {
        float2 th = TanHalf();
        float2 g = float2(wn.x - wn.y, wn.z - wn.w) / (2.0 * nsr) * 0.5 * float2(BUFFER_WIDTH, BUFFER_HEIGHT);
        float3 wide = float3(g / th, wc - dot(g, uv * 2.0 - 1.0));
        wide = normalize(wide);
        wide = dot(wide, pc) > 0.0 ? -wide : wide;
        return normalize(n + 4.0 * wide);
    }
    [unroll]
    for (int i = 0; i < 4; i++)
    {
        float2 u = uv + o * OFFS[i];
        float z = zn[i];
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
// The cube map of the world-space canvas. Faces +X -X +Y / -Y +Z -Z, side by side.
// ----------------------------------------------------------------------------
float2 CubeUV(float3 d)
{
    float3 a = abs(d);
    float2 q;
    float2 cell;
    if (a.z >= a.x && a.z >= a.y)
    {
        q = d.xy / a.z;
        cell = float2(d.z > 0.0 ? 1.0 : 2.0, 1.0);
    }
    else if (a.x >= a.y)
    {
        q = d.yz / a.x;
        cell = float2(d.x > 0.0 ? 0.0 : 1.0, 0.0);
    }
    else
    {
        q = d.xz / max(a.y, 1.0e-20);
        cell = (d.y > 0.0) ? float2(2.0, 0.0) : float2(0.0, 1.0);
    }
    const float edge = 0.5 / float(CUBE_FACE);
    return (cell + clamp(q * 0.5 + 0.5, edge, 1.0 - edge)) / float2(3.0, 2.0);
}

float3 CubeDirection(float2 uv)
{
    float2 p = uv * float2(3.0, 2.0);
    float2 cell = floor(p);
    float2 q = (p - cell) * 2.0 - 1.0;
    int face = int(cell.x) + 3 * int(cell.y);
    float3 d = (face == 0) ? float3(1.0, q) : ((face == 1) ? float3(-1.0, q)
             : ((face == 2) ? float3(q.x, 1.0, q.y) : ((face == 3) ? float3(q.x, -1.0, q.y)
             : ((face == 4) ? float3(q, 1.0) : float3(q, -1.0)))));
    return normalize(d);
}

float4 CamPoseAt(int i)     { return tex2Dlod(sCamPose, float4((float(i) + 0.5) / 3.0, 0.5, 0, 0)); }
float4 CamPosePrevAt(int i) { return tex2Dlod(sCamPosePrev, float4((float(i) + 0.5) / 3.0, 0.5, 0, 0)); }
float3 QuatRotate(float4 q, float3 v)   { float3 t = 2.0 * cross(q.xyz, v); return v + q.w * t + cross(q.xyz, t); }
float3 QuatUnrotate(float4 q, float3 v) { return QuatRotate(float4(-q.xyz, q.w), v); }
float4 QuatMul(float4 a, float4 b)      { return float4(a.w * b.xyz + b.w * a.xyz + cross(a.xyz, b.xyz), a.w * b.w - dot(a.xyz, b.xyz)); }

float  PackOcclusion(float2 o)   { float2 q = floor(saturate(o) * 31.0 + 0.5); return q.x * 32.0 + q.y; }
float2 UnpackOcclusion(float v)  { float h = floor(v / 32.0); return float2(h, v - 32.0 * h) / 31.0; }
// ----------------------------------------------------------------------------
// Hemisphere / cascade geometry helpers
// ----------------------------------------------------------------------------

// Probe tile size (directions per axis) of a cascade: 2, 4, 8, 16, 32, 64, 128, 256.
int CascadeTile(int level)
{
    return int(RC_BASE_TILE) << max(level, 0);
}

// Accumulated cascades (Far Cascades: Accumulate From): own history, per-frame jitter, longer accumulation.
int FarStartLevel() { return clamp(FarAccumStart - 1, 1, CRCGI_CASCADES - 1); }
// One cascade's value of a per-cascade setting (level 0 = the nearest). Cascades 7 and 8 use the sixth's.
float PerCascade(float3 near, float3 far, int level)
{
    float3 v = (level < 3) ? near : far;
    int i = (level < 3) ? level : level - 3;
    return (i == 0) ? v.x : (i == 1) ? v.y : v.z;
}
// Frames accumulated by the final light (cascade 1's own number) and by the cascades that keep their own history: Frames Accumulated x
// Growth ^ (steps past the start + 1) x the cascade's own multiplier, at most 64.
float GIFrames() { return clamp(TemporalFrames * CascadeFramesNear.x, 1.0, 64.0); }
float CascadeFrames(int level)
{
    return min(TemporalFrames * pow(max(FarAccumGrowth, 1.0), float(level - FarStartLevel() + 1)) * PerCascade(CascadeFramesNear, CascadeFramesFar, level), 64.0);
}
bool CascadeAccumulates(int level) { return TemporalOn && level >= FarStartLevel() && CascadeFrames(level) > 1.0; }
float FarJitterOf(int level) { return min(FarJitter * PerCascade(CascadeJitterNear, CascadeJitterFar, level), 1.0); }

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
// The cascade texel at the middle of a probe's tile, and that tile's width in cascade texels (the grid may be finer than the geometry).
int2 ProbeCentre(int level, int2 probe)
{
    int N = CascadeTile(level);
#if CRCGI_PROBE_DENSITY == 100
    return min(probe * N + N / 2, RC_MAX_TEXEL);
#else
    return min(((2 * probe + 1) * N * int2(RC_HALF_W, RC_HALF_H)) / (2 * int2(RC_GRID_W, RC_GRID_H)), RC_MAX_TEXEL);
#endif
}
float ProbeSpacing(int level) { return float(CascadeTile(level)) / RC_DENSITY; }

float ProbeRank(float4 g, float2 u)
{
    if (g.z >= SkyDepthThreshold)
        return 2.0;
    return (tex2Dlod(sThin, float4(u, 0, 0)).r >= 0.5) ? 1.0 : 0.0;
}

// The stable candidate pick of a probe: the 5 candidates sit around the unjittered tile centre, so the pick (and the surface the
// probe traces from) does not change from frame to frame on a still picture.
void ProbePick(int level, int2 probe, out float4 g, out int2 texel, out float rank)
{
    int2 pc = ProbeCentre(level, probe);
    int q = max(int(ProbeSpacing(level) * 0.25), 1);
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
    texel = t[0];
    rank = rk[0];
    [unroll]
    for (int i4 = 1; i4 < 5; i4++)
    {
        if (pick == i4)
        {
            g = gc[i4];
            texel = t[i4];
            rank = rk[i4];
        }
    }
}

// Far Cascades: Jitter. The accumulated cascades move their probe a little every frame (the same offset for the cascade pass and for
// the merge that reads it), so the history averages part of the tile instead of one point. The offset is picked uniformly among the
// whole texels of the range (rounding a continuous offset gave the end texels half the weight of the others): the middle half of the
// tile at Jitter 1 for cascade 2, the middle quarter from cascade 3 on, where the probes are far apart and a larger move reaches other
// surfaces. The jittered texel is used only when it lies on the surface of the stable pick (same rank, depth within 5 %); otherwise
// the probe stays on the stable pick that frame, so the probe never alternates between a foreground and a background surface.
void ProbeGeometryEx(int level, int2 probe, out float4 g, out float2 uvp, out int2 stable)
{
    float rank;
    ProbePick(level, probe, g, stable, rank);
    uvp = (float2(stable) + 0.5) / RC_SIZE;
    float jit = FarJitterOf(level);
    if (jit > 0.0 && level >= 2 && CascadeAccumulates(level))
    {
        int h = int(floor(ProbeSpacing(level) * ((level >= 3) ? 0.25 : 0.5) * jit * 0.5));
        if (h > 0)
        {
            float hs = frac(52.9829189 * frac(dot(float2(probe) + float(level) * 17.0, float2(0.06711056, 0.00583715))));
            float2 r2 = frac(float2(hs, frac(hs * 7.31 + 0.37)) + float(framecount % 256) * float2(0.7548776662, 0.5698402910));
            int2 tj = clamp(stable + int2(min(floor(r2 * float(2 * h + 1)), float(2 * h))) - h, int2(0, 0), RC_MAX_TEXEL);
            float4 gj = FetchGeoTexel(tj);
            float2 uj = (float2(tj) + 0.5) / RC_SIZE;
            if (ProbeRank(gj, uj) == rank && RelDepth(gj.z, g.z) < 0.05)
            {
                g = gj;
                uvp = uj;
            }
        }
    }
}

void ProbeGeometry(int level, int2 probe, out float4 g, out float2 uvp)
{
    int2 stable;
    ProbeGeometryEx(level, probe, g, uvp, stable);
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
//           probe spacing tile_c x RC_DIV px (at Probe Density 100; closer above it) and sqrt(2 pi)/tile_c rad between its directions (tile_c^2 directions over the
//           hemisphere), so it may reach tile_c^2 x RC_DIV / sqrt(2 pi) px: 6.4 px for cascade 1 (level 0) at the defaults
//           (2 x 2 directions, divisor 4), x4 per cascade. The cascades before 'Reach Applies From Cascade' keep that layout; from
//           that one on (cascade 2 at the default) they are spread geometrically from the end of the last natural one to the
//           Cascade Reach (the logarithmic split of cascaded shadow maps), so the Reach sets where they sit and how long they
//           are, and nothing else.
float PenumbraEnd0()
{
    return float(RC_BASE_TILE * RC_BASE_TILE) * RC_DIV / (2.5066283 * RES_SCALE * RC_DENSITY);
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

// The GI without the carries, for anything that lights a surface again (multibounce, relit pickup). The carries shape how the light
// is shown; fed back into the bounce loop they would compound every frame (gain above 1 between two walls runs away, and a colour
// gain drives the loop to one pure hue). Divided by the most a merge chain can have applied, so the loop gain stays below 1.
float3 PhysicalGI(float3 g)
{
    int first = max(EnergyCarryStart - 2, 0);
    float steps = (first < CRCGI_CASCADES - 1) ? 0.5 * log2(max(CascadeEnd(CRCGI_CASCADES - 1) / max(CascadeEnd(first), 1.0e-3), 1.0)) : 0.0;
    float ke = max(pow(MergeEnergyCarry, steps), 1.0);
    float kc = max(pow(MergeColorCarry, steps), 1.0);
    float l = dot(g, LUMA);
    return max(l + (g - l) / kc, 0.0) / ke;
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
    return SurfaceChroma(radS.rgb, LumToLight(radS.a), E, MultibounceAlbedo) * MultibounceAlbedo;
}

// Strength of the bounce: Multibounce Strength x GI Intensity (the GI as it is shown), without the share the relit pickup already
// passes on. Energy conservation of the loop between frames: the returned light is held below 0.9 x the GI it came from IN EVERY
// CHANNEL (one common scale, so the hue is kept). Reflectance x gain must stay below 1 for the series of bounces to converge; with
// GI Intensity and Multibounce Strength above 1 it would not, so this is the one clamp the physics needs.
float3 BounceGain(float3 reflected, float3 g)
{
    // A relit surface already hands on RelitReflectance of the light reaching it, so the multibounce gets what is left beside that
    // share: it stays active at full bias, and relit share + bounce stay below the arriving light (the loop still converges).
    float left = 1.0 - RelitBias * saturate(RelitReflectance);
    float3 c = reflected * (MultibounceAmount * Intensity * left);
    float3 lim = 0.9 * left * max(g, 0.0);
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
        float zH = tex2Dlod(sHist, float4(uvT, 0, 0)).a;
        float wD = saturate(1.0 - RelDepth(zH, zS) / 0.1);
        float3 nT = OctDecode(tex2Dlod(sGeoN, float4(uvS + o, 0, 0)).xy);
        float wN = PowN(saturate(dot(nT, nS)), ProbeNormalPower);
        float w = wD * lerp(1.0, wN, MultibounceSurfaceMatch);
        if (w > 1.0e-4)
        {
            sum += Clean(tex2Dlod(sHistLin, float4(uvT, 0, lodT)).rgb) * w;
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
    float2 uvH = HistoryUV(uvS, fl.xy);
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
    float3 g = PhysicalGI(sum / ws);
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
    float3 g = PhysicalGI(m.rgb / m.a);
    return BounceGain(BounceAlbedo(radS, uvS, g) * g, g) * saturate(m.a);
}
#endif

// hitW: the share of this ray that the result accounts for (1 = all of it). The rest counts as escaped and
// is answered by the parent cascade: below 1 inside the Cascade Cross-Fade zone, and for canvas / border pick-ups.
// What every sub-ray of one probe shares in cascade 'level': the cascade's interval (CascadeEnd's pow and sqrt, three times), the
// field of view's tangent, and the settings that depend on the level or the probe only. TraceCell works it out once per probe instead
// of once per sub-ray (RaySharedOf, after ProbeInfo); every value is the same expression as before, in the same order.
// The facing weight of a hit (facingDot = n . -D). A matte surface has the same radiance from every angle it is seen at, and a
// grazing one is already hit by fewer rays (it fills less of the hemisphere), so the physical weight is a front/back test: full for
// the front, nothing for the back. Facing Check Slope sets how sharp the step is (the band only absorbs normal noise), Facing Check
// Bias the weight of a surface seen exactly edge-on.
float FacingWeightOf(float facingDot)
{
    return saturate(facingDot * (10.0 * FacingCheckSlope) + FacingCheckBias);
}

struct RayShared
{
    float2 th;                  // TanHalf()
    float  pixA;                // PixelAngle()
    float  rStart, rLen, g;     // CascadeInterval(level)
    int    steps;
    float  stepLen;
    float  coneScale;
    float  coneMinLod;          // smallest cone mip of this cascade (RaySharedOf)
    float  reachInv;
    float  softness;
    float  sepFar;
    int    lodp;
    float  jitAmt;              // TraceSub's jitter amount for this probe
    float2 r2T;                 // TraceSub's whole-pattern shift (1 to 3 rays), when the jitter is on
    float4 pose;                // the world-space canvas: camera orientation, and position from the cube map's anchor
    float3 camAt;
};

// The first remembered surface along a ray from o (seen from the cube map's anchor) in the world direction w: its place in the cube map, and
// what CubeZ holds there. The map is seen from the anchor, not from o, so the direction is corrected by where the ray meets the
// remembered distance.
float2 CubeHit(float3 o, float3 w, out float4 z)
{
    float b = dot(o, w), oo = dot(o, o);
    float2 u = CubeUV(w);
    z = tex2Dlod(sCubeZ, float4(u, 0, 0));
    [unroll]
    for (int i = 0; i < 3; i++)
    {
        if (z.x > 0.0 && z.x < CUBE_SKY * 0.5)
        {
            float t = -b + sqrt(max(b * b - oo + z.x * z.x, 0.0));     // where the ray is z.x away from the anchor
            u = CubeUV(o + w * max(t, 0.0));
            z = tex2Dlod(sCubeZ, float4(u, 0, 0));
        }
    }
    return u;
}

// A ray that found nothing in any cascade, looked up in the world-space canvas (CubeHit).
// Returns 0 = open sky (hitW = 1), 2 = blocked by the share hitW, 3 = blocked with the light of what it hit.
int CanvasEscape(float2 uvP, float dP, float3 D, RayShared L, out float3 hitRad, out float hitW)
{
    hitRad = float3(0, 0, 0);
    hitW = 1.0;
    float3 o = QuatRotate(L.pose, ViewPosT(uvP, dP, L.th)) + L.camAt;
    float3 w = QuatRotate(L.pose, D);
    float4 z;
    float4 u = float4(CubeHit(o, w, z), 0, 0);
    if (z.x >= CUBE_SKY * 0.5)
        return 0;
    if (z.x <= 0.0)
    {
        hitW = SkyEnclosure * (1.0 - CamPoseAt(2).y);                  // never seen: as open as what is known of the upward half
        return (hitW > 0.0) ? 2 : 0;
    }
    float4 c = tex2Dlod(sCube, u);
    float3 nR = OctDecode(z.yz);
    float facing = lerp(1.0, FacingWeightOf(dot(nR, -w)), FacingCheckIntensity);
    // Near surfaces (walls, ceilings) enclose in full. One many times farther than the receiver is from the camera (terrain) encloses
    // only as far as it faces the ray; the rest of the ray goes on to the sky.
    float far = smoothstep(3.0, 12.0, z.x / max(dP, 1.0e-4));
    float encl = SkyEnclosure * lerp(1.0, saturate(dot(nR, -w)), far);
    hitW = encl;
    hitRad = c.rgb * (facing * CanvasTrustCurve(CanvasStrength * c.a) * HitFalloff(1.0, dP) * encl);
    return 3;
}

int MarchRay(float2 uvP, float dP, float3 nP, float3 D, int level, float jit, RayShared L, out float3 hitRad, out float hitW)
{
    hitRad = float3(0, 0, 0);
    hitW = 1.0;
    float pixA = L.pixA;
    float2 th = L.th;
    float darkC = 0.0;                      // the remembered occlusion this ray passed at or behind off screen (Canvas Occlusion Memory)
    float enclC = 0.0;                      // the remembered enclosure it passed (the cascades' own, stored with the canvas)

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
    // Far hits come from other depths: relax the separation limit. By view angle too: head on the limit is tighter (0.75), on a
    // grazing floor or wall, whose own depth runs away across the screen, up to 3x, so it does not reject itself.
    float nv = abs(dot(nP, normalize(ViewPosT(uvP, 1.0, th))));
    float sepFar = L.sepFar * (0.75 / max(nv, 0.25));

    // Coarse cascades (3 and up) test against the depth range of the step's whole footprint, from the min/max pyramid.
    int lodp = L.lodp;

    float driftLim = RayDepthDriftLimit * DepthTolScale(zO);   // the drift limit of this ray (RayDrift)
    float2 dr0 = RayDrift(rStart * RES_SCALE, D, zO, a, pixA, driftLim);
    if (dr0.y <= 0.0)
        return 0;
    float prevDrift = dr0.x;

    [loop]
    for (int s = 0; s < 21; s++)            // StepsFar 12 + 2 (cascades 4 and up) + Cross-Fade 0.5 x 14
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
            [branch]
            if (OffscreenCanvas == 3)
            {
                // World-space: the remembered surface in the direction of the ray's point, seen from the cube map's anchor.
                float2 drQ = RayDrift(travelPx, D, zO, a, pixA, driftLim);
                if (drQ.y <= 0.0)
                    break;
                float stepDzQ = abs(drQ.x - prevDrift);
                prevDrift = drQ.x;
                float zRayQ = zO + drQ.x;
                float3 v = QuatRotate(L.pose, ViewPosT(uvS, zRayQ, th)) + L.camAt;
                float4 uQ = float4(CubeUV(v), 0, 0);
                float4 qz = tex2Dlod(sCubeZ, uQ);
                if (qz.x <= 0.0 || qz.x >= CUBE_SKY * 0.5)
                    continue;                       // nothing known there, or sky: the ray passes
                float dQ = zRayQ * qz.x * rsqrt(max(dot(v, v), 1.0e-20));   // the remembered surface's depth along the ray's view line
                float thickQ = min(max(ObjectThickness, 0.5 * HitThicknessCap) * dQ + stepDzQ, HitThicknessCap * dQ);
                float2 mem = UnpackOcclusion(qz.w) * (ovW * saturate(1.0 - (dQ - zRayQ) / (4.0 * thickQ)));
                darkC = max(darkC, mem.x);
                enclC = max(enclC, mem.y);
                if (zRayQ > dQ - HitFrontTolerance * thickQ && zRayQ < dQ + thickQ)
                {
                    float facingQ = lerp(1.0, FacingWeightOf(dot(OctDecode(qz.yz), -QuatRotate(L.pose, D))), FacingCheckIntensity);
                    float4 cq = tex2Dlod(sCube, uQ);
                    if (facingQ > 0.01 && dot(cq.rgb, float3(1, 1, 1)) > 1e-5)
                    {
                        hitW = CanvasTrustCurve(CanvasStrength * cq.a) * ovW;
                        hitRad = cq.rgb * (HitFalloff(travelRef * reachInv, dP) * facingQ * hitW);
                        return 3;
                    }
                }
                continue;
            }
            float2 uvC = ScreenToCanvas(uvS);
            if (OffscreenCanvas != 0 && all(uvC >= 0.0) && all(uvC < 1.0))
            {
                float2 drC = RayDrift(travelPx, D, zO, a, pixA, driftLim);
                if (drC.y <= 0.0)
                    break;
                float stepDzC = abs(drC.x - prevDrift);
                prevDrift = drC.x;
                float4 cz = tex2Dlod(sCanvasZ, float4(uvC, 0, 0));   // remembered distance, occlusion, enclosure, trust
                if (cz.x <= 0.0)
                    continue;                       // nothing known there: the ray passes
                float2 vC = (uvS * 2.0 - 1.0) * th;
                float dC = cz.x * rsqrt(1.0 + dot(vC, vC));   // the remembered point's depth where it sits on the canvas now
                if (dC >= SkyDepthThreshold)
                    continue;                       // sky: the ray passes
                float zRayC = zO + drC.x;
                // The canvas is coarse and remembered, so its hit band is generous (half the maximum hit thickness at least).
                float thickC = min(max(ObjectThickness, 0.5 * HitThicknessCap) * dC + stepDzC, HitThicknessCap * dC);
                // Remembered occlusion and enclosure: full behind the surface, fading out over four hit bands in front of it, and
                // with the texel's trust through the same curve its light uses (an almost-forgotten occluder counts for less).
                float nearC = ovW * saturate(1.0 - (dC - zRayC) / (4.0 * thickC)) * CanvasTrustCurve(cz.w);
                darkC = max(darkC, cz.y * nearC);
                enclC = max(enclC, cz.z * nearC);
                if (zRayC > dC - HitFrontTolerance * thickC && zRayC < dC + thickC)
                {
                    float relSepC = (dC - dP) / (dP + 0.5 * DepthEps(dP));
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
                if (OffscreenCanvas != 0 && OffscreenCanvas != 3)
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
                    float lod = min(max(log2(max(travelPx * coneScale / RC_DIV, 1.0)), L.coneMinLod), MaxConeMip);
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
                    float relSep = (dB - dP) / (dP + 0.5 * DepthEps(dP));
                    float sepLimit = DepthSeparationLimit * sepFar * ((relSep < 0.0) ? lerp(1.0, 0.4, ForegroundBleedBlock) : 1.0);
                    float sepW = 1.0 - smoothstep(sepLimit * (1.0 - softness), sepLimit, abs(relSep));
                    float facingDot = dot(OctDecode(gB.xy), -D);              // the border's normal stands in for the texel next to it
                    float facingWeight = lerp(1.0, FacingWeightOf(facingDot), FacingCheckIntensity);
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

        float lod = min(max(log2(max(travelPx * coneScale / RC_DIV, 1.0)), L.coneMinLod), MaxConeMip);
        float zRay = zO + drift;
        float delta = zRay - dS;   // > 0: ray is behind the surface

        // Flat emitters (a glowing decal, the face of a wall lamp) have no depth for a ray to run into: a ray of the two nearest
        // cascades that passes close in front of one (within 0.35 of the way it has come across the screen) is lit by it.
        float gap = dS - zRay;
        if (level < 2 && EmitterBrightnessInfluence > 0.0 && gap > 0.0 && gap < 0.35 * dS * travelPx * pixA)
        {
            float4 radE = tex2Dlod(sRad, float4(uvS, 0, lod));
            float e = EmitterFactor(radE.a) * EmitterContrast(radE.a, tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x);
            float relE = (dS - dP) / (dP + 0.5 * DepthEps(dP));
            float limE = DepthSeparationLimit * sepFar * ((relE < 0.0) ? lerp(1.0, 0.4, ForegroundBleedBlock) : 1.0);
            if (e > 0.5 && abs(relE) < limE && GBView() != 8)
            {
                hitW = ovW * e;
                hitRad = radE.rgb * HitFalloff(travelRef * reachInv, dP) * hitW;
                return 1;
            }
        }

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
            darkMul += 2.0 * DarkSurfacesBlock * (1.0 - smoothstep(0.0, 3.0 * ExposedBounceThreshold(tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x) + 0.005, radS.a));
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
            float relSep = (dS - dP) / (dP + 0.5 * DepthEps(dP));
            float sepLimit = DepthSeparationLimit * sepFar * ((relSep < 0.0) ? lerp(1.0, 0.4, ForegroundBleedBlock) : 1.0);
            float sepW = 1.0 - smoothstep(sepLimit * (1.0 - softness), sepLimit, abs(relSep));

            if (sepW > 0.01)
            {
                // A thin object (a grass blade, a strand of hair) has no reliable normal: it is rebuilt from a depth that
                // changes within the object itself, so it flips with the camera. Its facing check fades out with its thickness.
                float reliab = saturate(gS.w / max(ObjectThickness * dS, 1.0e-4));
                float facingDot = dot(nS, -D);
                float facingWeight = lerp(1.0, FacingWeightOf(facingDot), FacingCheckIntensity * reliab);
                // Leaves, grass and cloth seen from behind let about a quarter of their light through (the thin-feature mark).
                if (facingDot < 0.0)
                    facingWeight = max(facingWeight, 0.25 * saturate(tex2Dlod(sThin, float4(uvS, 0, 0)).r));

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
    // Ray exit through remembered dark or enclosed places: a ray that leaves past an occluded surface counts as blocked by that share,
    // and one that leaves through an enclosed place (a corridor, the gap under a car) by half its enclosure (the enclosure is the share
    // of the GI's rays from there that found something, not of this one). Otherwise a ray leaving through a doorway that just went
    // off screen would count as open sky.
    float blockedC = 1.0 - (1.0 - darkC) * (1.0 - 0.5 * enclC);
    if (blockedC > 0.0)
    {
        hitW = blockedC;                    // remembered occlusion off screen: that share of the ray counts as blocked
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
// geomOk: the depth and normal match alone; age: the history's age in frames there (the temporal filter's, 0 for a new area).
// Sub-pixel depth wobble (any upscaler or TAA that jitters the depth): a history depth that falls inside the range of the depths of
// the probe's four lattice neighbours (on its own surface or edge, sky and far surfaces left out) is the same surface moved within
// the pixel, not a new one. Returns that range (zLo, zHi), just (d, d) with a moving camera or where the history depth matches
// (rel = the mismatch in guards); the four reads happen only on a mismatch with a still camera.
float2 ProbeDepthRange(float2 uv, float d, float rel)
{
    float still = (1.0 - smoothstep(0.02, 0.15, CamStateAt(4).y)) * smoothstep(0.2, 0.5, rel);
    float zLo = d, zHi = d;
    if (still > 0.01)
    {
        float g = max(TemporalDepthGuard, 1.0e-3);
        [unroll]
        for (int q = 0; q < 4; q++)
        {
            float2 o = (q < 2) ? float2(2 * q - 1, 0) : float2(0, 2 * q - 5);
            float zq = tex2Dlod(sGeoN, float4(uv + o / RC_SIZE, 0, 0)).z;
            if (zq < SkyDepthThreshold && RelDepth(zq, d) < 2.0 * g)
            {
                zLo = min(zLo, zq);
                zHi = max(zHi, zq);
            }
        }
        zLo = lerp(d, zLo, still);
        zHi = lerp(d, zHi, still);
    }
    return float2(zLo, zHi);
}

// wobble: how much of the history's depth mismatch that range explains (0..1); the probe damping reads it as jitter in the depth.
float ProbeHistoryValidAt(float2 uv, float3 n, float d, out float geomOk, out float age, out float wobble)
{
    geomOk = 0.0;
    age = 0.0;
    wobble = 0.0;
    float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 uvPrev = HistoryUV(uv, fl.xy);
    if (any(uvPrev < 0.0) || any(uvPrev >= 1.0))
        return 0.0;
    float4 gPrev = tex2Dlod(sGeoPrev, float4(uvPrev, 0, 0));
    float relRaw = RelDepth(gPrev.z, d) / max(TemporalDepthGuard, 1.0e-3);
    float2 zr = ProbeDepthRange(uv, d, relRaw);
    float relB = RelDepth(gPrev.z, clamp(gPrev.z, zr.x, zr.y)) / max(TemporalDepthGuard, 1.0e-3);
    float depthOk = saturate(1.0 - relB);
    wobble = saturate(relRaw) - saturate(relB);
    float normOk = saturate((dot(OctDecode(gPrev.xy), n) - 0.5) / 0.3);
    age = tex2Dlod(sAgePrev, float4(uvPrev, 0, 0)).r;
    geomOk = min(depthOk, normOk);
    return min(geomOk, saturate(age / 4.0));
}

// The probe table keeps, in one value, the history validity that sets the ray jitter (0..1, already damped on a settled still
// picture) and the Adaptive Ray Count's decision (0 = the setting, 1 = the most rays, for a new area, 2 = one ray
// fewer): hv + 2 x class.
float PackProbeState(float hvJitter, int rayClass) { return hvJitter + 2.0 * float(rayClass); }
int ProbeRayClass(float state) { return int(floor(state * 0.5)); }
float ProbeJitterValidity(float state) { return state - 2.0 * floor(state * 0.5); }

// The Adaptive Ray Count's decision, with hysteresis. A plain threshold on the validity (below one half: 4 rays) flipped probes
// whose depth match sat near it between ray counts from frame to frame, and the frame time with them. The decision now rests on
// the history's age, which the temporal filter resets where it rejects the history and which then climbs by one per frame: a new
// area traces 4 rays for its first 4 frames and then lets go, once, whatever the noise does. The depth and normal match alone
// starts it only when it is clearly broken (below a quarter). 'Save' drops a ray where the history is settled (older than the
// window's three quarters, matching above 0.8); each probe's threshold within 0.7 to 0.9 is its own (a fixed hash), so a whole area
// never switches at once.
int ProbeRayClassOf(int level, int2 probe, float geomOk, float age)
{
    if (AdaptiveRays == 0 || !TemporalOn)
        return 0;
    if (age < 4.0 || geomOk < 0.25)
        return 1;
    float h = frac(52.9829189 * frac(dot(float2(probe) + float(level) * 23.0, float2(0.06711056, 0.00583715))));
    if (AdaptiveRays == 2 && age >= 0.75 * GIFrames() && geomOk >= 0.7 + 0.2 * h)
        return 2;
    return 0;
}

// Probe tables of a cascade level: size, and one entry per probe.
float2 ProbeTableSize(int level) { return float2(RC_TEX_W / CascadeTile(level), RC_TEX_H / CascadeTile(level)); }

#if CRCGI_CASCADES >= 8
#define CRCGI_PT_FAR(KIND) \
    if (level == 6) return tex2Dlod(sPT6##KIND, u); \
    if (level >= 7) return tex2Dlod(sPT7##KIND, u);
#elif CRCGI_CASCADES == 7
#define CRCGI_PT_FAR(KIND) \
    if (level >= 6) return tex2Dlod(sPT6##KIND, u);
#else
#define CRCGI_PT_FAR(KIND)
#endif
#define CRCGI_PT_FETCH(NAME, KIND) \
float4 NAME(int level, int2 idx) \
{ \
    float4 u = float4((float2(idx) + 0.5) / ProbeTableSize(level), 0, 0); \
    if (level <= 0) return tex2Dlod(sPT0##KIND, u); \
    if (level == 1) return tex2Dlod(sPT1##KIND, u); \
    if (level == 2) return tex2Dlod(sPT2##KIND, u); \
    if (level == 3) return tex2Dlod(sPT3##KIND, u); \
    if (level == 4) return tex2Dlod(sPT4##KIND, u); \
    CRCGI_PT_FAR(KIND) \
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
    float hv;         // history validity of the probe for its ray jitter (1 when nothing reads it)
    int rayClass;     // the Adaptive Ray Count's decision (ProbeRayClassOf)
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
    p.hv = ProbeJitterValidity(t.w);
    p.rayClass = ProbeRayClass(t.w);
    p.n = OctDecode(tex2Dlod(sGeoN, float4(p.uv, 0, 0)).xy);
    BuildFrame(p.n, p.T, p.B);
    p.ok = (p.d < SkyDepthThreshold) && (GetDistanceFade(p.d) > 0.001);
    return p;
}

// Adaptive Ray Count: rays per cell for this probe (the decision of ProbeRayClassOf, made once per probe in its table): a new area
// traces 4 rays; 'Save' traces one fewer once the history is settled.
int ProbeRayCount(ProbeInfo p)
{
    int n = (RaysPerCell >= 4) ? 4 : 2;
    if (AdaptiveRays == 0 || !TemporalOn)
        return n;
    if (p.rayClass == 1)
        return 4;
    return (p.rayClass >= 2) ? n - 1 : n;
}

// The shared part of every sub-ray of probe p in cascade 'level' (RayShared).
RayShared RaySharedOf(int level, ProbeInfo p, int count)
{
    RayShared L;
    L.th = TanHalf();
    L.pixA = PixelAngleT(L.th);
    CascadeInterval(level, L.rStart, L.rLen, L.g);
    // Cascades 4 and up (level 3+) cover the longest intervals with the same step count: 2 steps more keep their step length
    // from skipping the surfaces a probe sees between frames.
    L.steps = (level < 2) ? StepsNear : ((level >= 3) ? StepsFar + 2 : StepsFar);
    L.stepLen = L.rLen / float(L.steps);
    L.coneScale = ConeFootprint * 2.0 / float(CascadeTile(level));
    // Smallest cone mip of the coarse cascades (level 2+), from the probe's own footprint: about a sixth of its tile (2^(log2 N
    // - 2.5): mip 0.5, 1.5, 2.5 for tiles of 8, 16, 32). Their probes sit many pixels apart and each ray stands for a whole direction
    // cell, so a ray that reads single texels of the scene changes its light with every pixel the picture moves, which is the
    // stationary flicker of the far cascades. Works with any Radiance Cone Blur (0 included); Max Cone Mip still caps it.
    L.coneMinLod = (level >= 2) ? max(log2(ProbeSpacing(level)) - 2.5, 0.0) : 0.0;
    L.reachInv = 1.0 / max(CascadeEnd(CRCGI_CASCADES - 1), 1.0e-3);
    L.softness = max(DepthSeparationSoftness, 0.02);
    L.sepFar = 1.0 + DepthSeparationFarRelax * float(level);
    L.lodp = int(clamp(floor(log2(max(L.stepLen * RES_SCALE / RC_DIV, 1.0))), 1.0, 3.0));
    L.jitAmt = min(TemporalJitter * PerCascade(CascadeJitterNear, CascadeJitterFar, level), 1.0);
    if (CascadeAccumulates(level) && level >= 2)
        L.jitAmt = max(L.jitAmt, FarJitterOf(level));
    if (TemporalOn && L.jitAmt > 0.0)
        L.jitAmt *= lerp(0.15, 1.0, p.hv);   // young / rejected history -> near-deterministic rays, no grain
    L.pose = float4(0, 0, 0, 1);
    L.camAt = float3(0, 0, 0);
    if (OffscreenCanvas == 3)
    {
        L.pose = CamPoseAt(0);
        float4 at = CamPoseAt(1);
        L.camAt = (at.w > 0.5) ? float3(0, 0, 0) : at.xyz;             // the anchor just moved to the camera
    }
    L.r2T = float2(0.0, 0.0);
    if (TemporalOn && L.jitAmt > 0.0 && count != 4)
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
        if (count == 4)
            dOff = (r2 - 0.5) * (0.5 / float(N)) * jitAmt;   // each of the four rays moves within its own quadrant
        else
        {
            // Any other count: the whole pattern moves together (one shift per texel, so the rays keep their spacing) by up to a whole
            // cell, wrapping around the cell's edges. Over a few frames every part of the cell is sampled; a quarter-cell range never
            // reaches the corners of a one-ray cell or the empty quadrants of a two-ray cell.
            subOff = frac(subOff + (L.r2T - 0.5) * jitAmt);   // (L.r2T: the texel's shift this frame, see RaySharedOf)
        }
    }

    float jit = lerp(0.5, jitSel, StartJitterAmount);
    float2 xi = (float2(p.cell) + subOff) / float(N) + dOff;

    float3 D = DirFromXi(xi, p.n, p.T, p.B);
    int r = MarchRay(p.uv, p.d, p.n, D, level, jit, L, hitRad, hitW);
    // Past the last cascade there is only the sky, unless the world-space canvas remembers a wall or a ceiling there.
    [branch]
    if (level == CRCGI_CASCADES - 1 && r == 0 && OffscreenCanvas == 3 && SkyEnclosure > 0.0 && CascadeDebugLevel == 0)
        r = CanvasEscape(p.uv, p.d, D, L, hitRad, hitW);
    return r;
}

// All sub-rays of this texel's cell. rgb = mean hit radiance, a = fraction of rays that escaped.
float4 TraceCell(int level, ProbeInfo p)
{
    rc_float3 hitSum = rc_float3(0, 0, 0);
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
            hitSum += rc_float3(hr);
            misses += 1.0 - hw;
        }
    }
    float inv = 1.0 / float(max(count, 1));
    return float4(float3(hitSum) * inv, misses * inv);
}


// ----------------------------------------------------------------------------
// Merge: this ray's 4 child directions, looked up in the 4 bilinearly-weighted parent probes
// (re-expressed in each parent's own hemisphere frame). One copy per parent cascade, because a pass
// may not reference the texture it renders to.
// ----------------------------------------------------------------------------

// Merge Visibility: is the straight segment from the child probe (A, cascade 'level', normal nA) to a parent probe (B) clear? Three
// points along it (interpolated in view space, then projected) are compared with the depth buffer; a surface that sticks out in
// front of the segment by more than the tolerance blocks it, as far back as the object there is thick. Returns 1 = clear, down to 1 - Merge Visibility = hidden.
// The probes of the coarse cascades are far apart (a parent 16+ texels away), and one texel at a quarter of that distance jumps over
// a wall or a step. So from the second merge on, the pyramid footprint that covers a quarter of the spacing is tested as four quarters,
// each by the nearest surface in it, and the point is blocked by the share of quarters that block. (The nearest surface of the whole
// footprint let one blade of grass stand for all of it.) With the cascade (kC: 0 for the first merge, 1 from the fourth) the tolerance
// tightens a little (down to 0.9 of it: a flat road falsely blocked itself at any stricter value once the depth carried 0.3 % of jitter
// noise) and a surface only blocks if it is also in front of the nearest depth the child's tangent plane reaches inside the footprint
// (the plane's depth is 1 / (n . ray), linear in the footprint), so a floor, flat or sloped, does not shadow itself.
// A surface starts to block at 1x the tolerance and does so fully at 4x. Emitter Influence: Visibility: a blocker that is itself a light
// source does not hide the light behind it by that much.
float SegmentBlock(float zRef, float zs, float body, float tolZ, float z)
{
    // The object there is only as deep as its measured thickness: a segment that passes farther behind it than that is clear (two
    // probes on the wall behind a pillar still see each other). Fades out from 1x to 2x the thickness.
    float through = 1.0 - saturate((z - zs) / body - 1.0);
    return smoothstep(1.0, 4.0, (zRef - zs) / tolZ) * through;
}
float SegmentVisibility(int level, float3 nA, float2 uvA, float zA, float2 uvB, float zB)
{
    if (MergeVisibility <= 0.0 || zB >= SkyDepthThreshold)
        return 1.0;
    float2 th = TanHalf();
    float3 A = ViewPosT(uvA, zA, th);
    float3 B = ViewPosT(uvB, zB, th);
    float kC = saturate(float(level) / 3.0);
    float tol = max(MergeVisibilityTolerance, 1.0e-3);
    tol = max(tol * lerp(1.0, max(tol / 0.3, 0.9), kC), 1.0e-3);   // at most 10 % stricter: the depth's own noise (a jittered buffer) sets the floor
    int lodp = clamp(int(log2(max(0.25 * ProbeSpacing(level + 1), 1.0)) + 0.5), 1, 3);   // 2, 4 or 8 texels
    float2 ext = 0.5 * exp2(float(lodp)) / RC_SIZE;                                           // half the footprint, in uv
    float2 gq = abs(2.0 * th * nA.xy);
    float dA = abs(dot(A, nA));
    float occ = 0.0;
    [unroll]
    for (int i = 1; i <= 3; i++)
    {
        float3 P = lerp(A, B, float(i) * 0.25);
        float2 u = P.xy / (P.z * th) * 0.5 + 0.5;
        float thick = tex2Dlod(sGeoN, float4(u, 0, 0)).w;
        float tolZ = tol * P.z;
        float block = 0.0;
        if (level == 0)
        {
            float zs = GeoDepth(u);
            block = SegmentBlock(P.z, zs, min(thick, HitThicknessCap * zs) + tolZ, tolZ, P.z);
        }
        else
        {
            float q = abs(dot(nA, ViewPosT(u, 1.0, th)));
            float zPlane = dA / max(q + dot(gq, ext), 1.0e-4);
            float zRef = lerp(P.z, min(P.z, zPlane), kC);
            [unroll]
            for (int j = 0; j < 4; j++)
            {
                float2 uq = u + (float2(j % 2, j / 2) - 0.5) * ext;
                float zs = (lodp <= 1) ? GeoDepth(uq) : PyrMinMax(lodp - 1, uq).x;
                block += 0.25 * SegmentBlock(zRef, zs, min(thick, HitThicknessCap * zs) + tolZ, tolZ, P.z);
            }
        }
        [branch]
        if (block > occ && EmitterVisibilityInfluence > 0.0)
            block *= 1.0 - EmitterVisibilityInfluence * EmitterFactor(tex2Dlod(sRad, float4(u, 0, float(lodp - 1))).a);
        occ = max(occ, block);
    }
    return 1.0 - MergeVisibility * occ;
}

// The 4 segment visibilities of a probe's parents travel in the probe table as one number (table R, w): each as the blocked share
// 1 - visibility in 6 bits (0..63), the four side by side in 24 bits, which a float holds exactly. 0 = all four clear, which is also what
// a probe without a merge (top cascade, off-surface) stores; 63 decodes to exactly 0, so a fully hidden parent adds nothing.
float PackParentVisibility(float4 vis)
{
    float4 q = round(saturate(1.0 - vis) * 63.0);
    return q.x + 64.0 * q.y + 4096.0 * q.z + 262144.0 * q.w;
}

float4 UnpackParentVisibility(float bits)
{
    float4 q;
    float t = bits;
    q.x = t - 64.0 * floor(t / 64.0);
    t = floor(t / 64.0);
    q.y = t - 64.0 * floor(t / 64.0);
    t = floor(t / 64.0);
    q.z = t - 64.0 * floor(t / 64.0);
    q.w = floor(t / 64.0);
    return saturate(1.0 - q / 63.0) * step(q, float4(62.5, 62.5, 62.5, 62.5));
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

// Interpolation, before accumulation and denoise: where the probes that are read together found very different amounts (one hit something,
// the next one missed it), the light is the average of all of them on the surface instead of leaning on the nearest one, so a gap
// takes the light around it. Whether that happens depends on the group, never on a single probe, and the weights add up to the same: what
// a gap gains, the probes around it give, and the light as a whole stays the same (handing a gap's share to the lit probes instead adds
// light at every cascade and every bounce). Returns how uneven the group is, times the cascade's Interpolate, from the mean and the mean
// square of its brightness (their spread over the mean: 1 for a probe that found a lit surface next to one that found nothing in the
// same direction). Each probe counts by its place too, so a bright one at the edge of the group, about to leave it, has no say: the
// least and the most of the group switched the filling on in whole 2 x 2 squares around a lamp. (The visibility says less: the farther
// cascades are already in it, and indoors every ray ends somewhere.)
float InterpolationGap(float mean, float mean2, float amount)
{
    return amount * saturate(sqrt(max(mean2 - mean * mean, 0.0)) / (mean + 1.0e-4));
}
// The light of 4 parent probes with weights w; its gaps filled. 'even' weighs them by surface alone, times how far inside the group each
// lies (min(4 x its bilinear weight, 1)): even in the middle, nothing at the border, so neighbouring groups meet without a step.
float3 FillGaps(float4 v[4], float4 w, float4 even, float amount, float3 plain)
{
    const float4 one = float4(1, 1, 1, 1);
    even *= step(1.0e-6, w);
    float sum = dot(even, one);
    if (sum <= 1.0e-9)
        return plain;
    float4 lum = float4(dot(v[0].rgb, LUMA), dot(v[1].rgb, LUMA), dot(v[2].rgb, LUMA), dot(v[3].rgb, LUMA));
    float gap = InterpolationGap(dot(even, lum) / sum, dot(even, lum * lum) / sum, amount);
    even *= dot(w, one) / sum;
    return lerp(plain, v[0].rgb * even.x + v[1].rgb * even.y + v[2].rgb * even.z + v[3].rgb * even.w, gap);
}
float InterpolationAmount(int level)
{
    return (Interpolation && InterpolationStage == 0) ? PerCascade(InterpolateNear, InterpolateFar, level) : 0.0;
}

// The merge of one texel. The parent weights (probe weight x bilinear weight) and the parents' segment visibilities come from the probe
// table; the parents' frames are rebuilt from their normals. A parent adds its light x weight x visibility, and the sum is divided by the
// weights alone: a hidden parent takes its share of the light away instead of handing it to the visible ones (no leak around corners).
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
    float4 vv = UnpackParentVisibility(FetchPTR(level, p.probe).w); \
    float pV[4] = { vv.x, vv.y, vv.z, vv.w }; \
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
    float fill = InterpolationAmount(level + 1); \
    float4 bil = float4((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y), (1.0 - f.x) * f.y, f.x * f.y); \
    float4 even4 = float4(pW[0] * pV[0], pW[1] * pV[1], pW[2] * pV[2], pW[3] * pV[3]) / max(bil, 1.0e-3) * saturate(4.0 * bil); \
    float4 acc = float4(0, 0, 0, 0); \
    [unroll] \
    for (int k = 0; k < 4; k++) \
    { \
        float2 kk = float2(k % 2, k / 2); \
        float3 Dk = DirFromXi((float2(p.cell) + 0.25 + 0.5 * kk) / float(N), p.n, p.T, p.B); \
        float4 sumV = float4(0, 0, 0, 0); \
        float sumW = 0.0; \
        float4 v4[4]; \
        float4 seen4 = float4(0, 0, 0, 0); \
        [unroll] \
        for (int j2 = 0; j2 < 4; j2++) \
        { \
            float3 lp = float3(dot(Dk, pT[j2]), dot(Dk, pB[j2]), dot(Dk, pN[j2])); \
            v4[j2] = float4(0, 0, 0, 0); \
            if (lp.z > MergeHorizon) \
            { \
                float2 fc = clamp(DiskToSquare(lp.xy) * float(Np), float2(0.5, 0.5), float2(float(Np) - 0.5, float(Np) - 0.5)); \
                float2 cc = BilinearDirectionMerge ? fc : (floor(fc) + 0.5); \
                float4 uvq = float4((float2(pIdx[j2] * Np) + cc) / CASC_SIZE, 0, 0); \
                float4 v = tex2Dlod(PARENT_SAMPLER, uvq); \
                sumV += v * (pW[j2] * pV[j2]); \
                sumW += pW[j2]; \
                v4[j2] = v; \
                seen4 += (int4(j2, j2, j2, j2) == int4(0, 1, 2, 3)) ? float4(1, 1, 1, 1) : float4(0, 0, 0, 0); \
            } \
        } \
        if (fill > 0.0 && sumW > 1.0e-9) \
            sumV.rgb = FillGaps(v4, float4(pW[0] * pV[0], pW[1] * pV[1], pW[2] * pV[2], pW[3] * pV[3]) * seen4, even4, fill, sumV.rgb); \
        float4 q = (sumW > 1e-9) ? (sumV / sumW) : float4(0, 0, 0, 1); \
        acc += q; \
    } \
    acc *= 0.25; \
    return acc; \
}

// Cone responses (Hunt-Pointer-Estevez) from linear sRGB and back.
float3 ToCones(float3 c)
{
    return float3(dot(c, float3(0.31399, 0.63951, 0.04650)), dot(c, float3(0.15537, 0.75789, 0.08670)), dot(c, float3(0.01775, 0.10945, 0.87257)));
}
float3 FromCones(float3 l)
{
    return float3(dot(l, float3(5.47221, -4.64196, 0.16964)), dot(l, float3(-1.12524, 2.29317, -0.16789)), dot(l, float3(0.02980, -0.19318, 1.16365)));
}

// Color transfer of one merge: a von Kries adaptation of the merged light (own + far) toward the white of its colourful parts,
// weighted by saturation times luminance, at unchanged luminance. The degree is 2 (MergeColorCarry^steps - 1) times the share of
// the light those parts make up, so a small coloured source cannot tint a large neutral field. The cone gains move the chromaticity
// between what is there, never past the most saturated part, so repeated merges cannot run away. Below 1 it greys.
float3 ColorCarry(float3 own, float3 far, float steps)
{
    float3 L = own + far;
    float lum = dot(L, LUMA);
    float gain = pow(MergeColorCarry, steps);
    if (lum <= 1.0e-7 || abs(gain - 1.0) < 1.0e-4)
        return L;
    if (gain < 1.0)
        return lerp(lum.xxx, L, gain);
    float lo = dot(own, LUMA), lf = dot(far, LUMA);
    float wo = lo * (max(own.r, max(own.g, own.b)) - min(own.r, min(own.g, own.b))) / max(max(own.r, max(own.g, own.b)), 1.0e-6);
    float wf = lf * (max(far.r, max(far.g, far.b)) - min(far.r, min(far.g, far.b))) / max(max(far.r, max(far.g, far.b)), 1.0e-6);
    if (wo + wf <= 1.0e-9)
        return L;
    float3 white = (own * wo + far * wf) / (wo + wf);
    float k = saturate(2.0 * (gain - 1.0)) * saturate((lo * wo + lf * wf) / ((wo + wf) * lum));
    float3 cones = ToCones(L);
    float3 toWhite = max(ToCones(white), 1.0e-6) / max(dot(white, LUMA), 1.0e-6);
    float3 fromWhite = max(cones, 1.0e-6) / lum;
    float3 adapted = max(FromCones(cones * pow(toWhite / fromWhite, k)), 0.0);
    return adapted * (lum / max(dot(adapted, LUMA), 1.0e-7));
}

// Adds the parent's light to a cascade's own interval: r.rgb is the light of the rays the interval blocked, r.a the share it did not
// block. From Energy Carry From Cascade on, once per 4x step in distance: the parent's light gets the energy gain
// MergeEnergyCarry^steps (compounding toward the near cascades), and the merged light the color transfer above.
float4 MergeInterval(int level, float4 r, float4 parent)
{
    if (level + 2 < EnergyCarryStart)                       // the parent is cascade level + 2 (1 = nearest)
        return float4(r.rgb + parent.rgb * r.a, parent.a * r.a);
    float steps = 0.5 * log2(max(CascadeEnd(level + 1) / max(CascadeEnd(level), 1.0e-3), 1.0));
    float3 far = max(parent.rgb, 0.0) * (pow(MergeEnergyCarry, steps) * r.a);
    return float4(ColorCarry(max(r.rgb, 0.0), far, steps), parent.a * r.a);
}

CRCGI_DEFINE_MERGE(MergeParent_0, sC1)
CRCGI_DEFINE_MERGE(MergeParent_1, sC2)
CRCGI_DEFINE_MERGE(MergeParent_2, sC3)
CRCGI_DEFINE_MERGE(MergeParent_3, sC4)
CRCGI_DEFINE_MERGE(MergeParent_4, sC5)
#if CRCGI_CASCADES >= 7
CRCGI_DEFINE_MERGE(MergeParent_5, sC6)
#endif
#if CRCGI_CASCADES >= 8
CRCGI_DEFINE_MERGE(MergeParent_6, sC7)
#endif

// ----------------------------------------------------------------------------

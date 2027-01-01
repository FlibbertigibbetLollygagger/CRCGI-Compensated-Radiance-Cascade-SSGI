// ----------------------------------------------------------------------------
// Compute environment. The add-on defines BUFFER_WIDTH, BUFFER_HEIGHT, BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT, BUFFER_COLOR_SPACE, the
// effect's preprocessor definitions, ReShade's depth definitions and the target (USE_WAVE_INTRINSICS, CRCGI_SPIRV).
// ----------------------------------------------------------------------------

#ifndef USE_WAVE_INTRINSICS
    #define USE_WAVE_INTRINSICS 0
#endif
// Thread-group shape of the full-resolution and contact passes (the manifest dispatches them to match).
#if CRCGI_ROW_GROUPS
    #define CRCGI_GROUP_X 16
    #define CRCGI_GROUP_Y 4
#else
    #define CRCGI_GROUP_X 8
    #define CRCGI_GROUP_Y 8
#endif
#ifdef DX10_CS4_COMPAT
    #error "CRCGI_Compute.hlsl needs Shader Model 5.0 or newer (typed UAV stores): run DirectX 8, 9 and 10 games through DXVK (Vulkan), or use CRCGI_Pixel.fx"
#endif

// Engine values of the frame (register b0).
cbuffer CRCGI_Engine : register(b0)
{
    float2 CRCGI_BufferSize;
    float2 CRCGI_PixelSize;
    int    CRCGI_FrameCount;      // ReShade's frame count (the effect's 'framecount' uniform)
    float  CRCGI_DeltaTime;       // milliseconds since the last frame
    float  CRCGI_AspectRatio;
    uint   CRCGI_UIMaskFlags;     // bit 0: excluded UI does not emit light, 1-4 capture pairs, 5-8 fog pairs, 9 fog coverage
    uint   CRCGI_OptimizationFlags;
};
#define framecount CRCGI_FrameCount
#define CRCGI_COMPUTE_KERNEL 1      // the source's pixel-shader fallbacks (CRCGI_OptimizationFlags) step aside

// Samplers are descriptor set 1 on Vulkan (Direct3D 12 keeps them in a heap of their own; ReShade maps each to one layout parameter).
#if defined(CRCGI_SPIRV)
    #define CRCGI_SAMPLER_REGISTER(n) register(s##n, space1)
#else
    #define CRCGI_SAMPLER_REGISTER(n) register(s##n)
#endif
SamplerState CRCGI_SS_POINT            : CRCGI_SAMPLER_REGISTER(0);    // point, clamp
SamplerState CRCGI_SS_LINEAR           : CRCGI_SAMPLER_REGISTER(1);    // linear (mips too), clamp
SamplerState CRCGI_SS_LINEAR_MIP_POINT : CRCGI_SAMPLER_REGISTER(2);    // linear, nearest mip, clamp

Texture2D<float4> ReShade_BackBufferTex  : register(t0);  // the picture CRCGI renders on (ReShade::BackBuffer)
Texture2D<float4> ReShade_DepthBufferTex : register(t1);  // ReShade's depth buffer (ReShade::DepthBuffer)
Texture2D<float4> CRCGI_UIMaskTex        : register(t2);  // CRCGI_UIMASK: 1 where excluded UI was drawn
#define ReShade_BackBuffer_T ReShade_BackBufferTex
#define ReShade_BackBuffer_S CRCGI_SS_LINEAR
#define CRCGI_PIXEL_SIZE float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT)
#define BUFFER_PIXEL_SIZE float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT)      // as ReShade.fxh defines them
#define BUFFER_SCREEN_SIZE float2(BUFFER_WIDTH, BUFFER_HEIGHT)
#define BUFFER_ASPECT_RATIO (BUFFER_WIDTH * BUFFER_RCP_HEIGHT)

// tex2Dlod(sampler, float4(uv, 0, lod)) of ReShade FX. The argument is expanded first, so sampler aliases (#define) work.
#define tex2Dlod(s, c) CRCGI_SAMPLE_LOD(s, c)
#define CRCGI_SAMPLE_LOD(s, c) s##_T.SampleLevel(s##_S, (c).xy, (c).w)
// A sampler handed to a function: its texture and its sampler state (texture_parameters in port.py).
#define CRCGI_TEX(s) CRCGI_TEX_(s)
#define CRCGI_TEX_(s) s##_T
#define CRCGI_SMP(s) CRCGI_SMP_(s)
#define CRCGI_SMP_(s) s##_S

// Kernel outputs: render target i of the pass is u<i>. For SPIR-V the add-on passes each output's format as CRCGI_UAV_FORMAT_<i>
// (rgba16f, r32f, rgb10a2 ...), written as glslang's [[spv::format_...]] or DXC's [[vk::image_format("...")]].
#if defined(CRCGI_SPIRV) && defined(__spirv__)
    #define CRCGI_FORMAT_ATTR(f) [[vk::image_format(#f)]]
#elif defined(CRCGI_SPIRV)
    #define CRCGI_FORMAT_ATTR(f) [[spv::format_##f]]
#else
    #define CRCGI_FORMAT_ATTR(f)
#endif
#define CRCGI_FORMAT_ATTR_(f) CRCGI_FORMAT_ATTR(f)
#define CRCGI_UAV_FORMAT(i) CRCGI_FORMAT_ATTR_(CRCGI_UAV_FORMAT_##i)
#ifndef CRCGI_UAV_FORMAT_0
    #define CRCGI_UAV_FORMAT_0 rgba16f
#endif
#ifndef CRCGI_UAV_FORMAT_1
    #define CRCGI_UAV_FORMAT_1 rgba16f
#endif
#ifndef CRCGI_UAV_FORMAT_2
    #define CRCGI_UAV_FORMAT_2 rgba16f
#endif
#ifndef CRCGI_UAV_FORMAT_3
    #define CRCGI_UAV_FORMAT_3 rgba16f
#endif
#ifndef CRCGI_UAV_FORMAT_4
    #define CRCGI_UAV_FORMAT_4 rgba16f
#endif
#ifndef CRCGI_UAV_FORMAT_5
    #define CRCGI_UAV_FORMAT_5 rgba16f
#endif
#ifndef CRCGI_UAV_FORMAT_6
    #define CRCGI_UAV_FORMAT_6 rgba16f
#endif
CRCGI_UAV_FORMAT(0) RWTexture2D<float4> CRCGI_Out0 : register(u0);
CRCGI_UAV_FORMAT(1) RWTexture2D<float4> CRCGI_Out1 : register(u1);
CRCGI_UAV_FORMAT(2) RWTexture2D<float4> CRCGI_Out2 : register(u2);
CRCGI_UAV_FORMAT(3) RWTexture2D<float4> CRCGI_Out3 : register(u3);
CRCGI_UAV_FORMAT(4) RWTexture2D<float4> CRCGI_Out4 : register(u4);
CRCGI_UAV_FORMAT(5) RWTexture2D<float4> CRCGI_Out5 : register(u5);
CRCGI_UAV_FORMAT(6) RWTexture2D<float4> CRCGI_Out6 : register(u6);

static bool CRCGI_Discarded = false;   // a pass "discarded" the texel: nothing is written

// ReShade::GetLinearizedDepth (ReShade.fxh), with ReShade's depth definitions.
#ifndef RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN
    #define RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN 0
#endif
#ifndef RESHADE_DEPTH_INPUT_IS_REVERSED
    #define RESHADE_DEPTH_INPUT_IS_REVERSED 1
#endif
#ifndef RESHADE_DEPTH_INPUT_IS_MIRRORED
    #define RESHADE_DEPTH_INPUT_IS_MIRRORED 0
#endif
#ifndef RESHADE_DEPTH_INPUT_IS_LOGARITHMIC
    #define RESHADE_DEPTH_INPUT_IS_LOGARITHMIC 0
#endif
#ifndef RESHADE_DEPTH_MULTIPLIER
    #define RESHADE_DEPTH_MULTIPLIER 1
#endif
#ifndef RESHADE_DEPTH_LINEARIZATION_FAR_PLANE
    #define RESHADE_DEPTH_LINEARIZATION_FAR_PLANE 1000.0
#endif
#ifndef RESHADE_DEPTH_INPUT_Y_SCALE
    #define RESHADE_DEPTH_INPUT_Y_SCALE 1
#endif
#ifndef RESHADE_DEPTH_INPUT_X_SCALE
    #define RESHADE_DEPTH_INPUT_X_SCALE 1
#endif
#ifndef RESHADE_DEPTH_INPUT_Y_OFFSET
    #define RESHADE_DEPTH_INPUT_Y_OFFSET 0
#endif
#ifndef RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET
    #define RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET 0
#endif
#ifndef RESHADE_DEPTH_INPUT_X_OFFSET
    #define RESHADE_DEPTH_INPUT_X_OFFSET 0
#endif
#ifndef RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET
    #define RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET 0
#endif
float ReShade_GetLinearizedDepth(float2 texcoord)
{
#if RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN
    texcoord.y = 1.0 - texcoord.y;
#endif
#if RESHADE_DEPTH_INPUT_IS_MIRRORED
    texcoord.x = 1.0 - texcoord.x;
#endif
    texcoord.x /= RESHADE_DEPTH_INPUT_X_SCALE;
    texcoord.y /= RESHADE_DEPTH_INPUT_Y_SCALE;
#if RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET
    texcoord.x -= RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET * BUFFER_RCP_WIDTH;
#else
    texcoord.x -= RESHADE_DEPTH_INPUT_X_OFFSET / 2.000000001;
#endif
#if RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET
    texcoord.y += RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET * BUFFER_RCP_HEIGHT;
#else
    texcoord.y += RESHADE_DEPTH_INPUT_Y_OFFSET / 2.000000001;
#endif
    float depth = ReShade_DepthBufferTex.SampleLevel(CRCGI_SS_LINEAR, texcoord, 0).x * RESHADE_DEPTH_MULTIPLIER;
#if RESHADE_DEPTH_INPUT_IS_LOGARITHMIC
    const float C = 0.01;
    depth = (exp(depth * log(C + 1.0)) - 1.0) / C;
#endif
#if RESHADE_DEPTH_INPUT_IS_REVERSED
    depth = 1.0 - depth;
#endif
    const float N = 1.0;
    depth /= RESHADE_DEPTH_LINEARIZATION_FAR_PLANE - depth * (RESHADE_DEPTH_LINEARIZATION_FAR_PLANE - N);
    return depth;
}

// Register of every effect texture (the manifest's Register).
#define TREG_CRCGIV50_GeoZ t3
#define TREG_CRCGIV50_GeoN t4
#define TREG_CRCGIV50_Thin t5
#define TREG_CRCGIV50_Rad t6
#define TREG_CRCGIV50_C0 t7
#define TREG_CRCGIV50_C1 t8
#define TREG_CRCGIV50_C2 t9
#define TREG_CRCGIV50_C3 t10
#define TREG_CRCGIV50_C4 t11
#define TREG_CRCGIV50_C5 t12
#define TREG_CRCGIV50_C6 t13
#define TREG_CRCGIV50_C7 t14
#define TREG_CRCGIV50_Raw t15
#define TREG_CRCGIV50_P0A t16
#define TREG_CRCGIV50_P0B t17
#define TREG_CRCGIV50_TA t18
#define TREG_CRCGIV50_Hist t19
#define TREG_CRCGIV50_Mom t20
#define TREG_CRCGIV50_MomPrev t21
#define TREG_CRCGIV50_DenTmp t22
#define TREG_CRCGIV50_DenTmp2 t23
#define TREG_CRCGIV50_Den t24
#define TREG_CRCGIV50_SkyA t25
#define TREG_CRCGIV50_TM t26
#define TREG_CRCGIV50_Lum t27
#define TREG_CRCGIV50_Luma t28
#define TREG_CRCGIV50_LumaPrev t29
#define TREG_CRCGIV50_AgePrev t30
#define TREG_CRCGIV50_Age t31
#define TREG_CRCGIV50_Flow3 t32
#define TREG_CRCGIV50_Flow2 t33
#define TREG_CRCGIV50_Flow1 t34
#define TREG_CRCGIV50_Flow0 t35
#define TREG_CRCGIV50_GeoPrev t36
#define TREG_CRCGIV50_Pyr1 t37
#define TREG_CRCGIV50_Pyr2 t38
#define TREG_CRCGIV50_Pyr3 t39
#define TREG_CRCGIV50_HC1 t40
#define TREG_CRCGIV50_HC2 t41
#define TREG_CRCGIV50_HC3 t42
#define TREG_CRCGIV50_HC4 t43
#define TREG_CRCGIV50_HC5 t44
#define TREG_CRCGIV50_HC6 t45
#define TREG_CRCGIV50_HC7 t46
#define TREG_CRCGIV50_GeoFull t47
#define TREG_CRCGIV50_Edges t48
#define TREG_CRCGIV50_ContactAcc t49
#define TREG_CRCGIV50_ContactSky t50
#define TREG_CRCGIV50_ContactTiles t51
#define TREG_CRCGIV50_ContactFlat t52
#define TREG_CRCGIV50_ContactTemporal t53
#define TREG_CRCGIV50_ContactHist t54
#define TREG_CRCGIV50_ContactT1 t55
#define TREG_CRCGIV50_ContactT2 t56
#define TREG_CRCGIV50_MB t57
#define TREG_CRCGIV50_Canvas t58
#define TREG_CRCGIV50_CanvasPrev t59
#define TREG_CRCGIV50_CanvasZ t60
#define TREG_CRCGIV50_CanvasZPrev t61
#define TREG_CRCGIV50_Cube t62
#define TREG_CRCGIV50_CubePrev t63
#define TREG_CRCGIV50_CubeZ t64
#define TREG_CRCGIV50_CubeZPrev t65
#define TREG_CRCGIV50_CamPose t66
#define TREG_CRCGIV50_CamPosePrev t67
#define TREG_CRCGIV50_CamSamples t68
#define TREG_CRCGIV50_CamState t69
#define TREG_CRCGIV50_CamStatePrev t70
#define TREG_CRCGIV50_SkyMap t71
#define TREG_CRCGIV50_SkyMapPrev t72
#define TREG_CRCGIV50_PT0G t73
#define TREG_CRCGIV50_PT0W t74
#define TREG_CRCGIV50_PT0H t75
#define TREG_CRCGIV50_PT0R t76
#define TREG_CRCGIV50_PT1G t77
#define TREG_CRCGIV50_PT1W t78
#define TREG_CRCGIV50_PT1H t79
#define TREG_CRCGIV50_PT1R t80
#define TREG_CRCGIV50_PT2G t81
#define TREG_CRCGIV50_PT2W t82
#define TREG_CRCGIV50_PT2H t83
#define TREG_CRCGIV50_PT2R t84
#define TREG_CRCGIV50_PT3G t85
#define TREG_CRCGIV50_PT3W t86
#define TREG_CRCGIV50_PT3H t87
#define TREG_CRCGIV50_PT3R t88
#define TREG_CRCGIV50_PT4G t89
#define TREG_CRCGIV50_PT4W t90
#define TREG_CRCGIV50_PT4H t91
#define TREG_CRCGIV50_PT4R t92
#define TREG_CRCGIV50_PT5G t93
#define TREG_CRCGIV50_PT5W t94
#define TREG_CRCGIV50_PT5H t95
#define TREG_CRCGIV50_PT5R t96
#define TREG_CRCGIV50_PT6G t97
#define TREG_CRCGIV50_PT6W t98
#define TREG_CRCGIV50_PT6H t99
#define TREG_CRCGIV50_PT6R t100
#define TREG_CRCGIV50_PT7G t101
#define TREG_CRCGIV50_PT7W t102
#define TREG_CRCGIV50_PT7H t103
#define TREG_CRCGIV50_PT7R t104
#define TREG_CRCGIV50_DenOut t105
#define TREG_CRCGIV50_EdgeTiles t106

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

// Bit 1: the far cascades trace half of their probes per frame, in a checkerboard. The compute add-on supplies the flags through the
// compute constant buffer (a switch without a reload); the pixel-shader build has a preprocessor definition for it.
#ifndef CRCGI_COMPUTE_KERNEL
    #define CRCGI_OptimizationFlags 0u
#endif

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

// The effect's settings, in the order of [ConstantBuffer] in the manifest (the add-on packs them with HLSL rules).
cbuffer CRCGI_Settings : register(b1)
{
    float3 SkyCustomColor;
    float3 CascadeBlurNear;
    float3 CascadeBlurFar;
    float3 CascadeEdgeNear;
    float3 CascadeEdgeFar;
    float3 CascadeFramesNear;
    float3 CascadeFramesFar;
    float3 CascadeGuardNear;
    float3 CascadeGuardFar;
    float3 CascadeJitterNear;
    float3 CascadeJitterFar;
    float3 InterpolateNear;
    float3 InterpolateFar;
    float  FieldOfView;
    int    AutoFOV;
    float  AutoFOVResponse;
    float  AutoFOVStrictness;
    float  SkyDepthThreshold;
    float  Intensity;
    float  FogDimsLighting;
    bool   FogVeilFallback;
    float  DarkSurfacesBlock;
    float  DarkAreaBoost;
    float  DarkAreaThreshold;
    float  GIHeadroomRolloff;
    float  HeadroomFloor;
    bool   ConvertTonemapper;
    int    GameTonemap;
    int    OutputTonemap;
    bool   MatchMidGrey;
    bool   KeepClippedWhites;
    bool   PickupAfterConversion;
    float  TMDither;
    float  InputExposure;
    float  OutputExposure;
    float  OutputContrast;
    float  OutputSaturation;
    float  ReinhardWhite;
    float  HableShoulder;
    float  HableToe;
    float  HableWhite;
    float  GT7Shoulder;
    float  GT7LinearSection;
    float  GT7Toe;
    float  UchContrast;
    float  UchLinearStart;
    float  UchLinearLength;
    float  UchToe;
    int    AgXLook;
    int    HDRInputMode;
    float  HDRPaperWhite;
    float  LightResponse;
    float  HDRPeakNits;
    float  HDRPickupBoost;
    float  HDRPickupRange;
    bool   Multibounce;
    float  MultibounceAmount;
    float  MultibounceAlbedo;
    int    MultibounceFromCascade;
    float  MultibounceSpread;
    float  MultibounceSurfaceMatch;
    float  BounceContrast;
    float  BouncePivot;
    float  BounceMaxGain;
    float  SaturationBoost;
    float  GITemperature;
    float  MergeColorCarry;
    float  BlueFilter;
    float  BlueFilterHue;
    float  BlueFilterWidth;
    float  RedFilter;
    float  RedFilterHue;
    float  RedFilterWidth;
    float  GreenFilter;
    float  GreenFilterHue;
    float  GreenFilterWidth;
    float  AlbedoResponse;
    float  OcclusionAmount;
    float  OcclusionPenumbra;
    float  SkyOcclusionTolerance;
    float  ContactRadiusTexels;
    float  BroadRangeTexels;
    float  BroadStrength;
    float  OcclusionSurroundTexels;
    float  ContactBiasTexels;
    int    BitmaskSlices;
    int    BitmaskSteps;
    int    BroadSteps;
    float  BitmaskStepPower;
    float  BitmaskThickness;
    float  ContactThinRejection;
    bool   ProcessSkyColor;
    int    SkyColorSource;
    float  SkyBlend;
    float  SkySaturation;
    float  SkyColorInfluence;
    float  SkyOcclusionContrast;
    bool   SkyMapOn;
    float  SkyMapBrightness;
    float  SkyVisibilityNorm;
    float  SkyEnclosure;
    float  SkyDirLow;
    float  SkyDirHigh;
    float  SkyEdgeFade;
    float  GIDistanceCutoff;
    float  GIDistanceFadeWidth;
    float  OcclusionDistanceCutoff;
    float  OcclusionDistanceFadeWidth;
    float  MergeEnergyCarry;
    float  ProximityCameraDistanceInfluence;
    float  HitDistanceFalloff;
    int    OffscreenCanvas;
    float  CanvasPersistence;
    float  CanvasStrength;
    float  CanvasSpeedFade;
    float  CanvasOcclusion;
    float  CanvasLightClear;
    float  SurfaceBounceThreshold;
    float  PreFilterGamma;
    float  PickupBlurTexels;
    float  MaxSampleLuminance;
    float  RelitBias;
    float  RelitReflectance;
    float  RelitDetail;
    float  RelitDetailRadius;
    float  RelitKeepBright;
    float  EmitterThreshold;
    float  EmitterBoost;
    float  EmitterSensitivity;
    float  EmitterColorBoost;
    float  EmitterBrightnessInfluence;
    float  EmitterColorInfluence;
    float  EmitterVisibilityInfluence;
    float  EmitterOcclusionInfluence;
    bool   TemporalOn;
    float  OcclusionTemporalFrames;
    float  OcclusionBlur;
    float  OcclusionDepthSharpness;
    float  TemporalFrames;
    float  TemporalLightGuard;
    float  TemporalDepthGuard;
    float  MotionRejection;
    float  TemporalJitter;
    int    FarAccumStart;
    float  FarAccumGrowth;
    float  FarJitter;
    int    DenoiseIterations;
    float  DenoiseBlurStrength;
    float  DenoiseStep;
    float  DenoiseVarianceGuide;
    float  DenoiseDepthScale;
    int    DenoiseDepthMode;
    float  DenoiseDepthSharpness;
    float  DenoiseNormalPower;
    bool   Interpolation;
    int    InterpolationStage;
    bool   EdgeAA;
    float  EdgeAAQuality;
    int    RaysPerCell;
    int    StepsNear;
    int    StepsFar;
    float  CascadeReach;
    int    AdaptiveRays;
    int    ReachStartCascade;
    float  CascadeOverlap;
    float  StartJitterAmount;
    float  ConeFootprint;
    float  MaxConeMip;
    int    DiffuseModel;
    float  DiffuseRoughness;
    float  RoughnessDetail;
    float  GatherSmoothing;
    bool   BilinearDirectionMerge;
    float  ProbeDepthSharpness;
    int    ProbeWeightMode;
    float  ProbeNormalPower;
    float  MergeSharpnessFalloff;
    float  MergeHorizon;
    int    EnergyCarryStart;
    float  MergeVisibility;
    float  MergeVisibilityTolerance;
    float  MergeSkyTolerance;
    float  DepthSeparationLimit;
    float  DepthSeparationSoftness;
    float  ForegroundBleedBlock;
    float  DepthSeparationFarRelax;
    float  DepthTolScaling;
    float  DepthTolReference;
    int    SilhouetteSearchSteps;
    float  SilhouetteDepthGap;
    float  ThinObjectScale;
    float  ObjectThickness;
    float  HitFrontTolerance;
    float  HitThicknessCap;
    float  FacingCheckIntensity;
    float  FacingCheckSlope;
    float  FacingCheckBias;
    int    RayDepthModel;
    float  PerspectiveLift;
    float  RayDepthSlope;
    float  RayDepthDriftLimit;
    float  SilhouetteAngle;
    bool   SmoothNormals;
    float  NormalSmoothTexels;
    float  NormalSmoothEdgeStop;
    int    UpsampleMode;
    float  UpsampleDepthSharpness;
    float  UpsampleNormalPower;
    int    DebugView;
    int    CascadeDebugLevel;
    int    CascadeDebugMode;
    int    DebugAlbedo;
    float  DebugGain;
    int    OcclusionDebugView;
    int    ShaderDebugView;
};

// The size of the red / blue shift at GI Color Temperature +1 or -1 (no longer a setting).
static const float TemperatureStrength = 0.15;

// Rays that leave the screen beyond the canvas pick up light times this from just outside the screen where they left it
// (the remembered canvas texel next to the border, otherwise the border pixel), as an on-screen hit (cascades 1-3 only).
static const float ScreenEdgeExtend = 0.8;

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
Texture2D<float4> CRCGIV50_GeoZ : register(TREG_CRCGIV50_GeoZ);
Texture2D<float4> CRCGIV50_GeoN : register(TREG_CRCGIV50_GeoN);
#define sGeoZ_T CRCGIV50_GeoZ
#define sGeoZ_S CRCGI_SS_POINT
#define sGeoN_T CRCGIV50_GeoN
#define sGeoN_S CRCGI_SS_POINT
// Thin-feature amount of each texel (0 = solid surface, 1 = a feature too thin to rebuild: foliage, grass, wires), from the depth
// selection of the Prep pass. The Occlusion fades out on it.
Texture2D<float4> CRCGIV50_Thin : register(TREG_CRCGIV50_Thin);
#define sThin_T CRCGIV50_Thin
#define sThin_S CRCGI_SS_LINEAR

// rgb = light a ray picks up where it hits, a = display luminance (change detection).
// Mips for the cone blur.
Texture2D<float4> CRCGIV50_Rad : register(TREG_CRCGIV50_Rad);
#define sRad_T CRCGIV50_Rad
#define sRad_S CRCGI_SS_LINEAR

// The cascades. rgb = merged radiance, a = transmittance: the share of rays that reached nothing (1 = open, 0 = hit/blocked).
// Linear filtering is used by the bilinear direction merge.
Texture2D<float4> CRCGIV50_C0 : register(TREG_CRCGIV50_C0);
Texture2D<float4> CRCGIV50_C1 : register(TREG_CRCGIV50_C1);
Texture2D<float4> CRCGIV50_C2 : register(TREG_CRCGIV50_C2);
Texture2D<float4> CRCGIV50_C3 : register(TREG_CRCGIV50_C3);
#if CRCGI_CASCADES >= 5
    Texture2D<float4> CRCGIV50_C4 : register(TREG_CRCGIV50_C4);
#else
    Texture2D<float4> CRCGIV50_C4 : register(TREG_CRCGIV50_C4);     // unused at 4 cascades
#endif
#if CRCGI_CASCADES >= 6
    Texture2D<float4> CRCGIV50_C5 : register(TREG_CRCGIV50_C5);
#else
    Texture2D<float4> CRCGIV50_C5 : register(TREG_CRCGIV50_C5);     // unused below 6 cascades
#endif
#define sC0_T CRCGIV50_C0
#define sC0_S CRCGI_SS_LINEAR_MIP_POINT
#define sC1_T CRCGIV50_C1
#define sC1_S CRCGI_SS_LINEAR_MIP_POINT
#define sC2_T CRCGIV50_C2
#define sC2_S CRCGI_SS_LINEAR_MIP_POINT
#define sC3_T CRCGIV50_C3
#define sC3_S CRCGI_SS_LINEAR_MIP_POINT
#define sC4_T CRCGIV50_C4
#define sC4_S CRCGI_SS_LINEAR_MIP_POINT
#define sC5_T CRCGIV50_C5
#define sC5_S CRCGI_SS_LINEAR_MIP_POINT
#if CRCGI_CASCADES >= 7
Texture2D<float4> CRCGIV50_C6 : register(TREG_CRCGIV50_C6);
#define sC6_T CRCGIV50_C6
#define sC6_S CRCGI_SS_LINEAR_MIP_POINT
#endif
#if CRCGI_CASCADES >= 8
Texture2D<float4> CRCGIV50_C7 : register(TREG_CRCGIV50_C7);
#define sC7_T CRCGIV50_C7
#define sC7_S CRCGI_SS_LINEAR_MIP_POINT
#endif

// Probe tables: what every texel of a probe needs that depends only on the probe, computed once per probe (one texel per probe).
// G: xy = where the probe sits (uv), z = its depth, w = history validity of the probe (0 = new area, 1 = settled).
// W: weights of the 4 bilinear parent probes for the merge (probe weight x bilinear weight; the merge divides by these).
// H: weights of the 4 history probes of the far-cascade accumulation, already normalised.
// R: xy = first history probe index, z = history trust, w = the 4 parent segment visibilities, packed (0 = all clear).
#define CRCGI_DEFINE_PROBE_TABLE(L, TW, TH) \
    Texture2D<float4> CRCGIV50_PT##L##G : register(TREG_CRCGIV50_PT##L##G); \
    Texture2D<float4> CRCGIV50_PT##L##W : register(TREG_CRCGIV50_PT##L##W); \
    Texture2D<float4> CRCGIV50_PT##L##H : register(TREG_CRCGIV50_PT##L##H); \
    Texture2D<float4> CRCGIV50_PT##L##R : register(TREG_CRCGIV50_PT##L##R);
#define sPT0G_T CRCGIV50_PT0G
#define sPT0G_S CRCGI_SS_POINT
#define sPT0W_T CRCGIV50_PT0W
#define sPT0W_S CRCGI_SS_POINT
#define sPT0H_T CRCGIV50_PT0H
#define sPT0H_S CRCGI_SS_POINT
#define sPT0R_T CRCGIV50_PT0R
#define sPT0R_S CRCGI_SS_POINT
#define sPT1G_T CRCGIV50_PT1G
#define sPT1G_S CRCGI_SS_POINT
#define sPT1W_T CRCGIV50_PT1W
#define sPT1W_S CRCGI_SS_POINT
#define sPT1H_T CRCGIV50_PT1H
#define sPT1H_S CRCGI_SS_POINT
#define sPT1R_T CRCGIV50_PT1R
#define sPT1R_S CRCGI_SS_POINT
#define sPT2G_T CRCGIV50_PT2G
#define sPT2G_S CRCGI_SS_POINT
#define sPT2W_T CRCGIV50_PT2W
#define sPT2W_S CRCGI_SS_POINT
#define sPT2H_T CRCGIV50_PT2H
#define sPT2H_S CRCGI_SS_POINT
#define sPT2R_T CRCGIV50_PT2R
#define sPT2R_S CRCGI_SS_POINT
#define sPT3G_T CRCGIV50_PT3G
#define sPT3G_S CRCGI_SS_POINT
#define sPT3W_T CRCGIV50_PT3W
#define sPT3W_S CRCGI_SS_POINT
#define sPT3H_T CRCGIV50_PT3H
#define sPT3H_S CRCGI_SS_POINT
#define sPT3R_T CRCGIV50_PT3R
#define sPT3R_S CRCGI_SS_POINT
#define sPT4G_T CRCGIV50_PT4G
#define sPT4G_S CRCGI_SS_POINT
#define sPT4W_T CRCGIV50_PT4W
#define sPT4W_S CRCGI_SS_POINT
#define sPT4H_T CRCGIV50_PT4H
#define sPT4H_S CRCGI_SS_POINT
#define sPT4R_T CRCGIV50_PT4R
#define sPT4R_S CRCGI_SS_POINT
#define sPT5G_T CRCGIV50_PT5G
#define sPT5G_S CRCGI_SS_POINT
#define sPT5W_T CRCGIV50_PT5W
#define sPT5W_S CRCGI_SS_POINT
#define sPT5H_T CRCGIV50_PT5H
#define sPT5H_S CRCGI_SS_POINT
#define sPT5R_T CRCGIV50_PT5R
#define sPT5R_S CRCGI_SS_POINT
#define sPT6G_T CRCGIV50_PT6G
#define sPT6G_S CRCGI_SS_POINT
#define sPT6W_T CRCGIV50_PT6W
#define sPT6W_S CRCGI_SS_POINT
#define sPT6H_T CRCGIV50_PT6H
#define sPT6H_S CRCGI_SS_POINT
#define sPT6R_T CRCGIV50_PT6R
#define sPT6R_S CRCGI_SS_POINT
#define sPT7G_T CRCGIV50_PT7G
#define sPT7G_S CRCGI_SS_POINT
#define sPT7W_T CRCGIV50_PT7W
#define sPT7W_S CRCGI_SS_POINT
#define sPT7H_T CRCGIV50_PT7H
#define sPT7H_S CRCGI_SS_POINT
#define sPT7R_T CRCGIV50_PT7R
#define sPT7R_S CRCGI_SS_POINT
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
Texture2D<float4> CRCGIV50_Raw : register(TREG_CRCGIV50_Raw);
#define sRaw_T CRCGIV50_Raw
#define sRaw_S CRCGI_SS_POINT
#define sRawLin_T CRCGIV50_Raw
#define sRawLin_S CRCGI_SS_LINEAR   // debug view between texels

// Per cascade-0 probe: rgb = mean radiance, a = mean transmittance of its cells;
// P0B.r = sky-weighted transmittance, gba = sky map colour.
Texture2D<float4> CRCGIV50_P0A : register(TREG_CRCGIV50_P0A);
Texture2D<float4> CRCGIV50_P0B : register(TREG_CRCGIV50_P0B);
#define sP0A_T CRCGIV50_P0A
#define sP0A_S CRCGI_SS_POINT
#define sP0B_T CRCGIV50_P0B
#define sP0B_S CRCGI_SS_POINT

// Temporal accumulation of the raw gather, kept before the blur: rgb = GI (physical), a = linear depth. This is the light every
// feedback path reads (multibounce, relit pickup), so the blur never feeds back into the rays. Hist = last frame's copy: every pass
// before the temporal one reads this name (the compute build swaps the two textures, so TA holds an older frame until it is written).
Texture2D<float4> CRCGIV50_TA : register(TREG_CRCGIV50_TA);
#define sTA_T CRCGIV50_TA
#define sTA_S CRCGI_SS_POINT
#define sTALin_T CRCGIV50_TA
#define sTALin_S CRCGI_SS_LINEAR
#if CRCGI_SECONDARY_DIVISOR > 0
Texture2D<float4> CRCGIV50_Hist : register(TREG_CRCGIV50_Hist);
#else
Texture2D<float4> CRCGIV50_Hist : register(TREG_CRCGIV50_Hist);   // mips: the per-hit multibounce read
#endif
#define sHist_T CRCGIV50_Hist
#define sHist_S CRCGI_SS_POINT
#define sHistLin_T CRCGIV50_Hist
#define sHistLin_S CRCGI_SS_LINEAR
// Moments of the accumulated GI (r = mean luminance, g = mean of squares -> per-pixel variance) and last frame's copy.
Texture2D<float4> CRCGIV50_Mom : register(TREG_CRCGIV50_Mom);
Texture2D<float4> CRCGIV50_MomPrev : register(TREG_CRCGIV50_MomPrev);
#define sMom_T CRCGIV50_Mom
#define sMom_S CRCGI_SS_POINT
#define sMomPrev_T CRCGIV50_MomPrev
#define sMomPrev_S CRCGI_SS_POINT

// Denoise (a-trous ping-pong): rgb = GI, a = variance.
// Den = the result: rgb = GI after bounce shaping (what is shown), a = the image's luminance at the texel (Luma.r, for Surface Albedo
// Response: the upsample reads both with one fetch).
Texture2D<float4> CRCGIV50_DenTmp : register(TREG_CRCGIV50_DenTmp);
Texture2D<float4> CRCGIV50_DenTmp2 : register(TREG_CRCGIV50_DenTmp2);
Texture2D<float4> CRCGIV50_Den : register(TREG_CRCGIV50_Den);
#define sDenTmp_T CRCGIV50_DenTmp
#define sDenTmp_S CRCGI_SS_LINEAR
#define sDenTmp2_T CRCGIV50_DenTmp2
#define sDenTmp2_S CRCGI_SS_LINEAR
#define sDen_T CRCGIV50_Den
#define sDen_S CRCGI_SS_POINT
#define sDenLin_T CRCGIV50_Den
#define sDenLin_S CRCGI_SS_LINEAR

// Once per frame: sky tint (current frame only).
Texture2D<float4> CRCGIV50_SkyA : register(TREG_CRCGIV50_SkyA);
#define sSkyA_T CRCGIV50_SkyA
#define sSkyA_S CRCGI_SS_LINEAR
Texture2D<float4> CRCGIV50_TM : register(TREG_CRCGIV50_TM);       // tonemapper conversion: x = exposure gain
#define sTM_T CRCGIV50_TM
#define sTM_S CRCGI_SS_POINT
Texture2D<float4> CRCGIV50_Lum : register(TREG_CRCGIV50_Lum);            // screen average brightness (log average of the surfaces in view)
#define sLum_T CRCGIV50_Lum
#define sLum_S CRCGI_SS_POINT

// Motion flow: colour of this frame and of the previous one (cascade resolution, with mips), and a coarse-to-fine block-matching
// flow on their mips. Flow.xy = where the picture moved since last frame (full-res px, previous -> current), Flow.z = how badly the
// best match still disagrees (mean luminance difference).
Texture2D<float4> CRCGIV50_Luma : register(TREG_CRCGIV50_Luma);   // rgb = Y Co Cg of the image
Texture2D<float4> CRCGIV50_LumaPrev : register(TREG_CRCGIV50_LumaPrev);   // rgb = Y Co Cg, previous frame
#define sLuma_T CRCGIV50_Luma
#define sLuma_S CRCGI_SS_LINEAR
#define sLumaPrev_T CRCGIV50_LumaPrev
#define sLumaPrev_S CRCGI_SS_LINEAR
Texture2D<float4> CRCGIV50_AgePrev : register(TREG_CRCGIV50_AgePrev);
#define sAgePrev_T CRCGIV50_AgePrev
#define sAgePrev_S CRCGI_SS_POINT
// Frames of history behind each pixel of the accumulated GI.
Texture2D<float4> CRCGIV50_Age : register(TREG_CRCGIV50_Age);
#define sAge_T CRCGIV50_Age
#define sAge_S CRCGI_SS_POINT
Texture2D<float4> CRCGIV50_Flow3 : register(TREG_CRCGIV50_Flow3);
Texture2D<float4> CRCGIV50_Flow2 : register(TREG_CRCGIV50_Flow2);
Texture2D<float4> CRCGIV50_Flow1 : register(TREG_CRCGIV50_Flow1);
Texture2D<float4> CRCGIV50_Flow0 : register(TREG_CRCGIV50_Flow0);
#define sFlow3_T CRCGIV50_Flow3
#define sFlow3_S CRCGI_SS_LINEAR
#define sFlow2_T CRCGIV50_Flow2
#define sFlow2_S CRCGI_SS_LINEAR
#define sFlow1_T CRCGIV50_Flow1
#define sFlow1_S CRCGI_SS_LINEAR
#define sFlow0_T CRCGIV50_Flow0
#define sFlow0_S CRCGI_SS_LINEAR

// Last frame's GeoN (to validate reprojected history) and the min / max depth pyramid of this frame's geometry:
// rg = (nearest, farthest) surface depth in the footprint, sky ignored (min 1 / max 0 where there is only sky). Half precision is
// enough for both: they are compared with tolerances of a percent or more of the depth, never used as hit positions.
Texture2D<float4> CRCGIV50_GeoPrev : register(TREG_CRCGIV50_GeoPrev);
#define sGeoPrev_T CRCGIV50_GeoPrev
#define sGeoPrev_S CRCGI_SS_POINT
Texture2D<float4> CRCGIV50_Pyr1 : register(TREG_CRCGIV50_Pyr1);
Texture2D<float4> CRCGIV50_Pyr2 : register(TREG_CRCGIV50_Pyr2);
Texture2D<float4> CRCGIV50_Pyr3 : register(TREG_CRCGIV50_Pyr3);
#define sPyr1_T CRCGIV50_Pyr1
#define sPyr1_S CRCGI_SS_POINT
#define sPyr2_T CRCGIV50_Pyr2
#define sPyr2_S CRCGI_SS_POINT
#define sPyr3_T CRCGIV50_Pyr3
#define sPyr3_S CRCGI_SS_POINT

// Per-cascade history of the accumulated cascades (levels 1 and up = cascades 2 to 8, see Far Cascades: Accumulate From).
// Written by the pass of cascade 1 (Cascade0, the last cascade of the frame), so no separate copy pass is needed.
Texture2D<float4> CRCGIV50_HC1 : register(TREG_CRCGIV50_HC1);
Texture2D<float4> CRCGIV50_HC2 : register(TREG_CRCGIV50_HC2);
Texture2D<float4> CRCGIV50_HC3 : register(TREG_CRCGIV50_HC3);
#if CRCGI_CASCADES >= 5
    Texture2D<float4> CRCGIV50_HC4 : register(TREG_CRCGIV50_HC4);
#else
    Texture2D<float4> CRCGIV50_HC4 : register(TREG_CRCGIV50_HC4);
#endif
#if CRCGI_CASCADES >= 6
    Texture2D<float4> CRCGIV50_HC5 : register(TREG_CRCGIV50_HC5);
#else
    Texture2D<float4> CRCGIV50_HC5 : register(TREG_CRCGIV50_HC5);
#endif
#define sHC1_T CRCGIV50_HC1
#define sHC1_S CRCGI_SS_POINT
#define sHC2_T CRCGIV50_HC2
#define sHC2_S CRCGI_SS_POINT
#define sHC3_T CRCGIV50_HC3
#define sHC3_S CRCGI_SS_POINT
#define sHC4_T CRCGIV50_HC4
#define sHC4_S CRCGI_SS_POINT
#define sHC5_T CRCGIV50_HC5
#define sHC5_S CRCGI_SS_POINT
#if CRCGI_CASCADES >= 7
Texture2D<float4> CRCGIV50_HC6 : register(TREG_CRCGIV50_HC6);
#define sHC6_T CRCGIV50_HC6
#define sHC6_S CRCGI_SS_POINT
#endif
#if CRCGI_CASCADES >= 8
Texture2D<float4> CRCGIV50_HC7 : register(TREG_CRCGIV50_HC7);
#define sHC7_T CRCGIV50_HC7
#define sHC7_S CRCGI_SS_POINT
#endif

// Full-resolution geometry at half the screen per axis (GEO_W x GEO_H): each texel is one screen pixel (GeoSource), rg =
// octahedral normal, b = thin feature (1 = a pixel in front of both sides 1 pixel away along 4 axes or 2 pixels away along x or y: a
// twig, a wire, a blade of grass), a = that pixel's linear depth, so a reader can tell which texel lies on its own surface
// (GeoFullAt). Read by Prep, the upsample (receiver normal), the Occlusion and the resolve.
Texture2D<float4> CRCGIV50_GeoFull : register(TREG_CRCGIV50_GeoFull);
#define sGeoFull_T CRCGIV50_GeoFull
#define sGeoFull_S CRCGI_SS_POINT
#if CRCGI_EDGE_AA
// Edge anti-aliasing: silhouette edges of every pixel (r = on its left side, g = on its top side), at full resolution (Edges pass).
Texture2D<float4> CRCGIV50_Edges : register(TREG_CRCGIV50_Edges);
#define sEdges_T CRCGIV50_Edges
#define sEdges_S CRCGI_SS_POINT
#endif

// The occlusion's two-stage visibility bitmask, at the occlusion resolution (CRCGI_OCCLUSION_DIVISOR; by default half the screen):
// x = this frame's visibility, y = the linear depth it belongs to (the filter, the upsample and the history weigh by it). Only rendered
// while Occlusion Amount is not 0.
Texture2D<float4> CRCGIV50_ContactAcc : register(TREG_CRCGIV50_ContactAcc);   // x = visibility, y = depth, z = occluder distance (pixels), w = thin mark
// How much of the sky above a place the occlusion's broad stage found open (1 = all of it, or nothing known). Next frame's cascades read it.
Texture2D<float4> CRCGIV50_ContactSky : register(TREG_CRCGIV50_ContactSky);
#define sContactSky_T CRCGIV50_ContactSky
#define sContactSky_S CRCGI_SS_LINEAR_MIP_POINT
#define sContactAcc_T CRCGIV50_ContactAcc
#define sContactAcc_S CRCGI_SS_POINT
// Flat tiles: per 8 x 8 cascade texels, the plane of the tile's inverse depth (rg = slope per texel, b = at the tile's centre) and how
// far its texels stand off it (a, relative; 1 = not one surface), then whether nothing within the occlusion's whole reach stands above
// that plane (ContactFlat, 1 = nothing: the middle of a wall or floor, where the bitmask is not built).
Texture2D<float4> CRCGIV50_ContactTiles : register(TREG_CRCGIV50_ContactTiles);
Texture2D<float4> CRCGIV50_ContactFlat : register(TREG_CRCGIV50_ContactFlat);
#define sContactTiles_T CRCGIV50_ContactTiles
#define sContactTiles_S CRCGI_SS_POINT
#define sContactFlat_T CRCGIV50_ContactFlat
#define sContactFlat_S CRCGI_SS_POINT
// Full filter: history pass (ContactTemporal, last frame's = ContactHist), then the blur ping-pong.
Texture2D<float4> CRCGIV50_ContactTemporal : register(TREG_CRCGIV50_ContactTemporal);
#define sContactTemporal_T CRCGIV50_ContactTemporal
#define sContactTemporal_S CRCGI_SS_LINEAR_MIP_POINT
Texture2D<float4> CRCGIV50_ContactHist : register(TREG_CRCGIV50_ContactHist);
#define sContactHist_T CRCGIV50_ContactHist
#define sContactHist_S CRCGI_SS_POINT
// T1 = horizontal result, T2 = final, with b = the surround the Occlusion compares it with (the plane-weighted ring of radius Occlusion
// Surround Range around the texel).
Texture2D<float4> CRCGIV50_ContactT1 : register(TREG_CRCGIV50_ContactT1);
Texture2D<float4> CRCGIV50_ContactT2 : register(TREG_CRCGIV50_ContactT2);
#define sContactT1_T CRCGIV50_ContactT1
#define sContactT1_S CRCGI_SS_LINEAR_MIP_POINT
#define sContactT2_T CRCGIV50_ContactT2
#define sContactT2_S CRCGI_SS_POINT
#define sContactT2Lin_T CRCGIV50_ContactT2
#define sContactT2Lin_S CRCGI_SS_LINEAR_MIP_POINT
#if CRCGI_SECONDARY_DIVISOR > 0
// Multibounce map: last frame's accumulated GI reprojected onto this frame's surfaces, premultiplied by its validity (rgb) with the
// validity in alpha, mipped so a ray can read it over the penumbra of the cascade that found the hit.
Texture2D<float4> CRCGIV50_MB : register(TREG_CRCGIV50_MB);
#define sMB_T CRCGIV50_MB
#define sMB_S CRCGI_SS_LINEAR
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
Texture2D<float4> CRCGIV50_Canvas : register(TREG_CRCGIV50_Canvas);
Texture2D<float4> CRCGIV50_CanvasPrev : register(TREG_CRCGIV50_CanvasPrev);
Texture2D<float4> CRCGIV50_CanvasZ : register(TREG_CRCGIV50_CanvasZ);
Texture2D<float4> CRCGIV50_CanvasZPrev : register(TREG_CRCGIV50_CanvasZPrev);
#define sCanvas_T CRCGIV50_Canvas
#define sCanvas_S CRCGI_SS_POINT
#define sCanvasPrev_T CRCGIV50_CanvasPrev
#define sCanvasPrev_S CRCGI_SS_POINT
#define sCanvasZ_T CRCGIV50_CanvasZ
#define sCanvasZ_S CRCGI_SS_POINT
#define sCanvasZPrev_T CRCGIV50_CanvasZPrev
#define sCanvasZPrev_S CRCGI_SS_POINT

// The world-space canvas, a cube map around an anchor point near the camera, in directions that stay fixed to the world:
// Cube:  rgb = the light a ray picks up there (pickup and bounce), a = trust (1 = as seen, less after the scene's light changed).
// CubeZ: r = distance from the anchor (0 = never seen, CUBE_SKY = sky), gb = the surface's normal in the world (octahedral), a = contact
//        occlusion and cascade enclosure, in 5 bits each.
// CamPose, 3 x 1: 0 = the camera's orientation (camera to world, a quaternion), 1 = xyz the camera's position from the anchor, w = 1 on a
// frame that moves the anchor to the camera, 2 = x how much the trust shrinks this frame, y = the share of the upward directions seen so
// far that are open sky, z = the share of the upward directions seen at all.
Texture2D<float4> CRCGIV50_Cube : register(TREG_CRCGIV50_Cube);
Texture2D<float4> CRCGIV50_CubePrev : register(TREG_CRCGIV50_CubePrev);
Texture2D<float4> CRCGIV50_CubeZ : register(TREG_CRCGIV50_CubeZ);
Texture2D<float4> CRCGIV50_CubeZPrev : register(TREG_CRCGIV50_CubeZPrev);
Texture2D<float4> CRCGIV50_CamPose : register(TREG_CRCGIV50_CamPose);
Texture2D<float4> CRCGIV50_CamPosePrev : register(TREG_CRCGIV50_CamPosePrev);
#define sCube_T CRCGIV50_Cube
#define sCube_S CRCGI_SS_POINT
#define sCubePrev_T CRCGIV50_CubePrev
#define sCubePrev_S CRCGI_SS_POINT
#define sCubeZ_T CRCGIV50_CubeZ
#define sCubeZ_S CRCGI_SS_POINT
#define sCubeZPrev_T CRCGIV50_CubeZPrev
#define sCubeZPrev_S CRCGI_SS_POINT
#define sCamPose_T CRCGIV50_CamPose
#define sCamPose_S CRCGI_SS_POINT
#define sCamPosePrev_T CRCGIV50_CamPosePrev
#define sCamPosePrev_S CRCGI_SS_POINT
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
Texture2D<float4> CRCGIV50_CamSamples : register(TREG_CRCGIV50_CamSamples);
#define sCamSamples_T CRCGIV50_CamSamples
#define sCamSamples_S CRCGI_SS_POINT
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
Texture2D<float4> CRCGIV50_CamState : register(TREG_CRCGIV50_CamState);
Texture2D<float4> CRCGIV50_CamStatePrev : register(TREG_CRCGIV50_CamStatePrev);
#define sCamState_T CRCGIV50_CamState
#define sCamState_S CRCGI_SS_POINT
#define sCamStatePrev_T CRCGIV50_CamStatePrev
#define sCamStatePrev_S CRCGI_SS_POINT
float GetLinearDepth(float2 uv)
{
    return ReShade_GetLinearizedDepth(uv);
}
float4 CamStateAt(int i) { return tex2Dlod(sCamState, float4((float(i) + 0.5) / 6.0, 0.5, 0, 0)); }
// The motion search (Flow0) moves in whole steps of 2 pixels, so a sub-pixel shift of the whole picture (the jitter of TAA, DLSS or
// FSR when it reaches ReShade unresolved, or what is left of a slow pan) never reaches it. Every history lookup adds the measured
// shift (CamMotion, texel 5): where this pixel was last frame = uv - (motion + shift) * pixel size.
float2 JitterDelta() { return CamStateAt(5).xy; }
float2 HistoryUV(float2 uv, float2 flow) { return uv - (flow + JitterDelta()) * CRCGI_PIXEL_SIZE; }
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
Texture2D<float4> CRCGIV50_SkyMap : register(TREG_CRCGIV50_SkyMap);
Texture2D<float4> CRCGIV50_SkyMapPrev : register(TREG_CRCGIV50_SkyMapPrev);
#define sSkyMap_T CRCGIV50_SkyMap
#define sSkyMap_S CRCGI_SS_LINEAR_MIP_POINT
#define sSkyMapPrev_T CRCGIV50_SkyMapPrev
#define sSkyMapPrev_S CRCGI_SS_POINT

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

// The picture the effect works on. Excluded UI emits no light while the add-on's "Block Excluded UI from Emitting Light" is on.
bool UIMasked(float2 uv) { return (CRCGI_UIMaskFlags & 1u) != 0u && CRCGI_UIMaskTex.SampleLevel(CRCGI_SS_POINT, uv, 0).r > 0.5; }
float3 BackBufferWork(float2 uv) { return UIMasked(uv) ? float3(0, 0, 0) : InToWork(tex2Dlod(ReShade_BackBuffer, float4(uv, 0, 0)).rgb); }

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
    float2 px = CRCGI_PIXEL_SIZE;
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
    float2 o = CRCGI_PIXEL_SIZE * nsr;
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

float2 CascadeAtlasSize(int level)
{
    if (level == 0) return float2(RC_ATLAS_W0, RC_ATLAS_H0);
    if (level == 1) return float2(RC_ATLAS_W1, RC_ATLAS_H1);
    if (level == 2) return float2(RC_ATLAS_W2, RC_ATLAS_H2);
    if (level == 3) return float2(RC_ATLAS_W3, RC_ATLAS_H3);
    if (level == 4) return float2(RC_ATLAS_W4, RC_ATLAS_H4);
    if (level == 5) return float2(RC_ATLAS_W5, RC_ATLAS_H5);
    if (level == 6) return float2(RC_ATLAS_W6, RC_ATLAS_H6);
    return float2(RC_ATLAS_W7, RC_ATLAS_H7);
}

float4 FetchC0(int2 texel) { return tex2Dlod(sC0, float4((float2(texel) + 0.5) / CascadeAtlasSize(0), 0, 0)); }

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
        float2 uvS = uvO + dirS * travelPx * CRCGI_PIXEL_SIZE;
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
float2 ProbeTableSize(int level) { return CascadeAtlasSize(level) / float(CascadeTile(level)); }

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
ProbeInfo ProbeOrigin(int level, int2 probe)
{
    ProbeInfo p = (ProbeInfo)0;
    p.probe = probe;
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

#if CRCGI_SHARE_PROBE_DATA
void PrepareProbe(int level, int2 probe, uint slot);
groupshared ProbeInfo SharedProbe[16];
static uint LocalProbeSlot = 0;
#endif

ProbeInfo SetupProbe(int level, float2 uv)
{
    int n = CascadeTile(level);
    int2 texel = int2(floor(uv * CASC_SIZE));
    int2 probe = texel / n;
#if CRCGI_SHARE_PROBE_DATA
    ProbeInfo p = SharedProbe[LocalProbeSlot];
#else
    ProbeInfo p = ProbeOrigin(level, probe);
#endif
    p.texel = texel;
    p.cell = texel - probe * n;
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
    maxProbe = int2(ProbeTableSize(level + 1)) - 1;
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

#if CRCGI_SHARE_PROBE_DATA
struct MergeFrame
{
    int2 index;
    float weight;
    float visibility;
    float3 normal;
    float3 tangent;
    float3 bitangent;
};

groupshared MergeFrame SharedParent[64];

void PrepareProbe(int level, int2 probe, uint slot)
{
    ProbeInfo origin = ProbeOrigin(level, probe);
    SharedProbe[slot] = origin;
    if (!origin.ok || level + 1 >= CRCGI_CASCADES || CascadeDebugLevel != 0)
        return;

    int2 base, maxProbe;
    float2 offset;
    ParentGrid(level, probe, base, offset, maxProbe);
    float4 weights = FetchPTW(level, probe);
    float4 visibilities = UnpackParentVisibility(FetchPTR(level, probe).w);
    [loop]
    for (int i = 0; i < 4; ++i)
    {
        MergeFrame frame;
        frame.index = clamp(base + int2(i & 1, i >> 1), int2(0, 0), maxProbe);
        frame.weight = weights[i];
        frame.visibility = visibilities[i];
        frame.normal = OctDecode(tex2Dlod(sGeoN, float4(FetchPTG(level + 1, frame.index).xy, 0, 0)).xy);
        BuildFrame(frame.normal, frame.tangent, frame.bitangent);
        SharedParent[slot * 4 + i] = frame;
    }
}

void PrepareProbeTile(int level, uint2 texel, uint2 lane)
{
    uint tile = uint(CascadeTile(level));
    uint2 local = lane / tile;
    LocalProbeSlot = local.y * (8u / tile) + local.x;
    if (all(lane % tile == 0u))
        PrepareProbe(level, int2(texel / tile), LocalProbeSlot);
    GroupMemoryBarrierWithGroupSync();
}
#endif

#if defined(CRCGI_FXC) || CRCGI_SHARE_PROBE_DATA
#define CRCGI_MERGE_LOOP [loop]
#else
#define CRCGI_MERGE_LOOP [unroll]
#endif
#if CRCGI_SHARE_PROBE_DATA
#define CRCGI_PARENT_FRAMES \
    int2 i0, maxProbe; \
    float2 f; \
    ParentGrid(level, p.probe, i0, f, maxProbe); \
    int2 pIdx[4]; \
    float3 pT[4]; \
    float3 pB[4]; \
    float3 pN[4]; \
    float pW[4]; \
    float pV[4]; \
    [loop] \
    for (int j = 0; j < 4; ++j) \
    { \
        MergeFrame frame = SharedParent[LocalProbeSlot * 4 + j]; \
        pIdx[j] = frame.index; \
        pT[j] = frame.tangent; \
        pB[j] = frame.bitangent; \
        pN[j] = frame.normal; \
        pW[j] = frame.weight; \
        pV[j] = frame.visibility; \
    }
#else
#define CRCGI_PARENT_FRAMES \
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
    CRCGI_MERGE_LOOP \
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
    }
#endif

#define CRCGI_DEFINE_MERGE(NAME, PARENT_SAMPLER) \
float4 NAME(int level, ProbeInfo p) \
{ \
    int N = CascadeTile(level); \
    int Np = CascadeTile(level + 1); \
    CRCGI_PARENT_FRAMES \
    float fill = InterpolationAmount(level + 1); \
    float4 bil = float4((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y), (1.0 - f.x) * f.y, f.x * f.y); \
    float4 even4 = float4(pW[0] * pV[0], pW[1] * pV[1], pW[2] * pV[2], pW[3] * pV[3]) / max(bil, 1.0e-3) * saturate(4.0 * bil); \
    float4 acc = float4(0, 0, 0, 0); \
    CRCGI_MERGE_LOOP \
    for (int k = 0; k < 4; k++) \
    { \
        float2 kk = float2(k % 2, k / 2); \
        float3 Dk = DirFromXi((float2(p.cell) + 0.25 + 0.5 * kk) / float(N), p.n, p.T, p.B); \
        float4 sumV = float4(0, 0, 0, 0); \
        float sumW = 0.0; \
        float4 v4[4]; \
        float4 seen4 = float4(0, 0, 0, 0); \
        CRCGI_MERGE_LOOP \
        for (int j2 = 0; j2 < 4; j2++) \
        { \
            float3 lp = float3(dot(Dk, pT[j2]), dot(Dk, pB[j2]), dot(Dk, pN[j2])); \
            v4[j2] = float4(0, 0, 0, 0); \
            if (lp.z > MergeHorizon) \
            { \
                float2 fc = clamp(DiskToSquare(lp.xy) * float(Np), float2(0.5, 0.5), float2(float(Np) - 0.5, float(Np) - 0.5)); \
                float2 cc = BilinearDirectionMerge ? fc : (floor(fc) + 0.5); \
                float4 uvq = float4((float2(pIdx[j2] * Np) + cc) / CascadeAtlasSize(level + 1), 0, 0); \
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
// Pass: probe tables (one per cascade level, one pixel per probe). Everything a cascade texel needs that depends only on its probe:
// where the probe sits (ProbeGeometry: off thin features and the sky, the median depth for the coarse cascades, moved by the Far
// Cascades jitter), its history
// validity, the 4 parent weights and 4 parent visibilities of the merge and the 4 history weights of the far-cascade accumulation. Every texel of the probe
// (4 to 65536 of them) reads it instead of computing it for itself.
// ----------------------------------------------------------------------------

bool RaysJitter(int level) { return max(TemporalJitter, FarJitter) * PerCascade(CascadeJitterNear, CascadeJitterFar, level) > 0.0; }

void ProbeTableCore(int level, float2 pos, out float4 oG, out float4 oW, out float4 oH, out float4 oR)
{
    int N = CascadeTile(level);
    int2 probe = int2(floor(pos));
    float4 g;
    float2 puv;
    int2 stable;
    ProbeGeometryEx(level, probe, g, puv, stable);
    float d = g.z;
    float3 n = OctDecode(g.xy);
    bool ok = (d < SkyDepthThreshold) && (GetDistanceFade(d) > 0.001);

    float hv = 1.0;
    int rayClass = 0;
    if (ok && TemporalOn && (AdaptiveRays != 0 || RaysJitter(level)))
    {
        float geomOk, age, wobble;
        hv = ProbeHistoryValidAt(puv, n, d, geomOk, age, wobble);
        rayClass = ProbeRayClassOf(level, probe, geomOk, age);
        // A still camera over a settled history (older than three quarters of the window): the rays move a quarter as far per
        // frame. The history has already averaged the cell; full jitter would only keep re-noising a picture that does not change.
        float settled = StillCameraFactor() * smoothstep(0.6, 0.75, age / GIFrames()) * (1.0 - wobble);   // (depth jitter keeps the ray jitter on)
        hv *= 1.0 - 0.75 * settled;
    }
    oG = float4(puv, d, PackProbeState(hv, rayClass));
    oW = float4(0.25, 0.25, 0.25, 0.25);
    oH = float4(0.25, 0.25, 0.25, 0.25);
    oR = float4(0, 0, 0, 0);
    if (!ok)
        return;

    // Merge weights to the parent cascade (level + 1).
    if (level < CRCGI_CASCADES - 1)
    {
        int2 i0, maxProbe;
        float2 f;
        ParentGrid(level, probe, i0, f, maxProbe);
        float K = ProbeDepthSharpness / (1.0 + MergeSharpnessFalloff * float(level));
        float2 th = TanHalf();
        float foot = TexelSizeT(d, th) * ProbeSpacing(level + 1);
        float w[4];
        float vis[4];
        [unroll]
        for (int j = 0; j < 4; j++)
        {
            int2 o = int2(j % 2, j / 2);
            int2 idx = clamp(i0 + o, int2(0, 0), maxProbe);
            float2 bw = lerp(1.0 - f, f, float2(o));
            float4 gP;
            float2 puvP;
            ProbeGeometry(level + 1, idx, gP, puvP);
            // The base weight (bilinear x probe weight) is what the merge divides by; the segment visibility only scales what the
            // parent adds, so it travels apart from it (R.w).
            w[j] = bw.x * bw.y * (ProbeWeight(n, d, puv, gP, puvP, K, foot, th) + 1e-5);
            vis[j] = SegmentVisibility(level, n, puv, d, puvP, gP.z);
        }
        oW = float4(w[0], w[1], w[2], w[3]);
        oR.w = PackParentVisibility(float4(vis[0], vis[1], vis[2], vis[3]));
    }

    // History of the accumulated cascades: the 4 probes around the position the picture moved from, each counted only if it sat on
    // the same surface as this probe (depth and normal at its tile centre), and the trust of the whole history.
    if (CascadeAccumulates(level))
    {
        float4 fl = tex2Dlod(sFlow0, float4(puv, 0, 0));
        float2 uvPrev = HistoryUV(puv, fl.xy);
        if (any(uvPrev < 0.0) || any(uvPrev >= 1.0))
            return;
        float4 gPrev = tex2Dlod(sGeoPrev, float4(uvPrev, 0, 0));
        float guard = max(TemporalDepthGuard / PerCascade(CascadeEdgeNear, CascadeEdgeFar, level), 1.0e-3);
        float2 zr = ProbeDepthRange(puv, d, RelDepth(gPrev.z, d) / max(TemporalDepthGuard, 1.0e-3));
        float valid = saturate(1.0 - RelDepth(gPrev.z, clamp(gPrev.z, zr.x, zr.y)) / guard) * saturate((dot(OctDecode(gPrev.xy), n) - 0.7) / 0.3);
        if (valid <= 0.0)
            return;
        int2 maxProbeL = int2(ProbeTableSize(level)) - 1;
        // Where in its tile the probe's stable pick sits (ProbePick): the per-frame jitter must not move the texel the history
        // is checked at, or the history weights would change every frame on a still picture.
        int2 centre = ProbeCentre(level, probe);
        int2 offT = stable - centre;
        // The probe grid position the tile centre moved from: the shift of its centre texel in probe spacings, so with no motion this
        // is exactly this probe. (Taking it from the jittered, picked texel gave a fixed pull of half a texel towards +x/+y and a
        // pull of up to a quarter tile towards the picked candidate, which smeared and flickered the far cascades.)
        float2 uvC = (float2(centre) + 0.5) / RC_SIZE;
        float2 gp = float2(probe) + (HistoryUV(uvC, fl.xy) - uvC) * RC_GRID / float(N);
        // The cascade's own blur: the history is read a little beside this probe, to a different corner every frame (4 frames go round), so
        // it takes in the probes around it that lie on the same surface. The 4 reads are the ones the reprojection needs anyway.
        float spread = 0.5 * PerCascade(CascadeBlurNear, CascadeBlurFar, level);
        int turn = int((uint(framecount) + uint(probe.x) + 2u * uint(probe.y)) % 4u);
        gp += spread * float2((turn == 0 || turn == 3) ? 0.5 : -0.5, (turn < 2) ? 0.5 : -0.5);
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
            float4 gT = tex2Dlod(sGeoPrev, float4((float2(clamp(ProbeCentre(level, idx) + offT, int2(0, 0), RC_MAX_TEXEL)) + 0.5) / RC_SIZE, 0, 0));
            float sj = saturate(1.0 - RelDepth(gT.z, clamp(gT.z, zr.x, zr.y)) / guard) * saturate((dot(OctDecode(gT.xy), n) - 0.7) / 0.3);
            ws += wj[j];
            wsS += wj[j] * sj;
            if (j == 0) wS.x = wj[j] * sj;
            else if (j == 1) wS.y = wj[j] * sj;
            else if (j == 2) wS.z = wj[j] * sj;
            else wS.w = wj[j] * sj;
        }
        oH = (wsS > 0.05) ? wS / wsS : float4(wj[0], wj[1], wj[2], wj[3]) / max(ws, 1.0e-6);
        // No history probe on this surface, or an uncertain motion match: no trust, so light is not dragged across other surfaces.
        oR = float4(float2(i0), (wsS > 0.05) ? valid * exp(-max(fl.z - 0.01, 0.0) * MotionRejection) : 0.0, oR.w);
    }
}

#define CRCGI_DEFINE_PROBE_TABLE_PASS(L) \
void PS_ProbeTable##L(float4 pos : SV_Position, float2 uv : TexCoord, out float4 oG : SV_Target0, out float4 oW : SV_Target1, \
                      out float4 oH : SV_Target2, out float4 oR : SV_Target3) \
{ \
    if (!GIPassOn()) \
        { CRCGI_Discarded = true; oG = float4(0, 0, 0, 0); oW = float4(0, 0, 0, 0); oH = float4(0, 0, 0, 0); oR = float4(0, 0, 0, 0); return; } \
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
#if CRCGI_CASCADES >= 7
CRCGI_DEFINE_PROBE_TABLE_PASS(6)
#endif
#if CRCGI_CASCADES >= 8
CRCGI_DEFINE_PROBE_TABLE_PASS(7)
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
        if (GetLinearDepth(GRID[i]) >= SkyDepthThreshold && !UIMasked(GRID[i]))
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
// Tonemapper and Pickup After Conversion are on), so it must not be written in the same pass. The compute build has no pass of its
// own for it: the screen statistics work it out (CS_LumStats, see TMState). (One combined pass sampled
// CRCGIV50_TM while rendering to it: error X3020, and on D3D11 the read was unbound.)
// z = unused (0), w = display / scene ratio of mid grey on the Input Tonemapper (normalises the HDR Light Pickup).
float4 PS_TM(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ConvertTonemapper && !GIOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }                                   // read by the conversion and the GI's light pickup only
    return TMStateFull();
}

float4 PS_Sky(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!SkyOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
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
    if (!SkyMapNeeded())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }                                   // read only while Sky Map is on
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
            if (GetLinearDepth(u) >= SkyDepthThreshold && !UIMasked(u))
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
// camera, how occluded it was (its contact occlusion) and how enclosed (the cascades' enclosure). Off screen: last frame's canvas, moved to where it is now, its trust (not its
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
    float3 g = PhysicalGI(m.rgb / m.a);
    return BounceGain(BounceAlbedo(radS, us, g) * g, g) * saturate(m.a);
#else
    float4 fl = tex2Dlod(sFlow0, float4(us, 0, 0));
    float2 uvH = HistoryUV(us, fl.xy);
    if (any(uvH <= 0.0) || any(uvH >= 1.0))
        return float3(0, 0, 0);
    float4 h = tex2Dlod(sHist, float4(uvH, 0, 0));
    float w = saturate(1.0 - RelDepth(h.a, GeoDepth(us)) / 0.1) * exp(-max(fl.z - 0.01, 0.0) * MotionRejection);
    float3 g = PhysicalGI(Clean(h.rgb));
    return BounceGain(BounceAlbedo(radS, us, g) * g, g) * w;
#endif
}

// What a surface takes into the canvas besides its light, from last frame's results where the picture moved from: x = its contact
// occlusion (1 - the filtered contact visibility) x Canvas Occlusion Memory, y = its cascade enclosure (1 - the cascades'
// transmittance, last frame's gather). Both only if that was the same surface: last frame's depth there within 5 % of this one
// (RelDepth below 0.05), so a disocclusion never hands an occluder's darkness to what appears behind it. Sky is never dark.
float2 CanvasOcclusionOf(float2 us, float z)
{
    if (OffscreenCanvas == 0 || z >= SkyDepthThreshold)
        return float2(0, 0);
    float2 uvH = HistoryUV(us, tex2Dlod(sFlow0, float4(us, 0, 0)).xy);
    if (any(uvH <= 0.0) || any(uvH >= 1.0))
        return float2(0, 0);
    float zH = tex2Dlod(sHist, float4(uvH, 0, 0)).a;                  // last frame's depth there
    if (!(RelDepth(zH, z) < 0.05))
        return float2(0, 0);
    float same = 1.0 - RelDepth(zH, z) / 0.05;
    float occ = 0.0;
    if (CanvasOcclusion > 0.0 && OcclusionAmount != 0.0)
    {
        float vis = tex2Dlod(sContactT2Lin, float4(uvH, 0, 0)).r;   // last frame's shown contact visibility there
        occ = IsBad(float3(vis, 0, 0)) ? 0.0 : CanvasOcclusion * saturate(1.0 - vis);
    }
    float encl = saturate(1.0 - tex2Dlod(sRaw, float4(uvH, 0, 0)).a);   // last frame's cascade transmittance there
    return float2(occ, IsBad(float3(encl, 0, 0)) ? 0.0 : encl) * same;
}

// Camera cut and camera speed, from a 3 x 3 grid over the middle of the screen. Every grid point compares this frame's coarse image
// (the luminance pyramid, 32 x 32 pixel blocks at the default resolution) with last frame's where the motion says it came from, after
// one gain for the whole frame (a flash, an exposure change or a fade leave the picture's structure alone). A cut: the grid's pattern
// of brightness no longer matches last frame's (correlation below 0.6) and the points differ by 15 % on average, or they differ by
// 35 % on average whatever the pattern (no motion explains either). Measured once per frame by the camera motion pass (CamState texel 4,
// 27 reads of small textures). camFlow and speed are the grid's plain mean motion; CamSpeedExport improves on them where it can.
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
        b[i] = tex2Dlod(sLumaPrev, float4(g - f * CRCGI_PIXEL_SIZE, 0, 3)).rgb;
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
    float3 to = normalize(float3(((ub - f * CRCGI_PIXEL_SIZE) * 2.0 - 1.0) * th, 1.0));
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

void PS_Canvas(float4 pos : SV_Position, float2 uv : TexCoord, out float4 canvas : SV_Target0, out float4 canvasZ : SV_Target1)
{
    if (!CanvasOn() || !SceneHasDepth())
        { CRCGI_Discarded = true; canvas = float4(0, 0, 0, 0); canvasZ = float4(0, 0, 0, 0); return; }                                   // the memory is kept as it was (a menu does not empty it)
    float2 us = CanvasToScreen(uv);
    canvas = float4(0, 0, 0, 0);
    canvasZ = float4(0, 0, 0, 0);
    if (all(us >= 0.0) && all(us < 1.0))
    {
        float4 radS = tex2Dlod(sRad, float4(us, 0, 0));
        float z = GeoDepth(us);
        canvas = float4(radS.rgb + CanvasBounce(radS, us), 1.0);
        canvasZ = float4(z * CanvasRayLen(us), CanvasOcclusionOf(us, z), 1.0);
        return;
    }
    if (OffscreenCanvas == 0)
        return;

    // Camera cut: the off-screen memory belongs to the previous shot. Checked before anything is reprojected, so the canvas starts
    // empty and refills from what the new shot shows.
    float4 cam = CamStateAt(4);
    if (cam.x > 0.5)
        return;

    float match;
    float2 usPrev;
    usPrev = CanvasPrevPos(us, cam.zw, match);
    float2 ucPrev = ScreenToCanvas(usPrev);
    if (any(ucPrev < 0.0) || any(ucPrev >= 1.0))
        return;
    float4 h = tex2Dlod(sCanvasPrev, float4(ucPrev, 0, 0));
    float4 hz = tex2Dlod(sCanvasZPrev, float4(ucPrev, 0, 0));
    float keep = CanvasSpeedKeep(cam.y);
    if (OffscreenCanvas == 1)
        keep *= CanvasPersistence * lerp(1.0, match, 0.1);   // Fading memory (Permanent memory keeps the trust it was stored with)
    float w = h.a * keep;
    if (hz.x <= 0.0 || IsBad(h.rgb) || w < 0.03)
        return;
    canvas = float4(h.rgb, w);                       // the light stays as it was seen; only the trust fades
    canvasZ = float4(hz.xyz, w);                     // the distance, occlusion and enclosure stay; the trust fades with the canvas's
}

// ----------------------------------------------------------------------------
// World-space canvas: where the camera is and where it looks, followed from frame to frame by the measured camera motion (turn,
// tilt and roll as a rotation, the movement in the depth buffer's own units). Where nothing can be measured, the picture's mean motion
// counts as a turn. Everything remembered stays where it is in the cube map, so turning away and back costs it nothing; only
// the camera's movement away from the anchor needs a move, once it is large enough to show (a texel at the median distance).
// ----------------------------------------------------------------------------
// This frame's turn w (a rotation vector) and movement T (in units of 0.01 depth) of the camera: P_now = P_before + w x P_before - T,
// fitted to the measured motion of the grid points (CamSamples) with the field of view as it is known, so a handful of points is
// enough (the field of view's own fit, CamMotion, has nine unknowns and needs a picture full of texture):
//   dx = (-wx vx vy + wy (1 + vx^2) - wz vy + (vx Tz - Tx) / z) / (t a)      (vx, vy: the view ray's slope at the point,
//   dy = (-wx (1 + vy^2) + wy vx vy + wz vx + (vy Tz - Ty) / z) / t            t: tan of half the field of view, a: aspect)
// Each point counts across the edge it sits on, and along it only as far as its patch can tell (CamPoint).
// Four rounds: plain least squares, then with weights that fall off beyond 8, 3 and 1.5 pixels (moving objects, bad matches). The
// movement is held back slightly: where the depth does not tell it from a turn, it counts as a turn.
#define CAM_TURN_ROUNDS 4
#define CAM_TURN_SUMS 28     // what one grid point adds to the fit: the matrix (21), the right-hand side (6) and its weight

// One grid point's two equations in round 'it' of the fit, against the last round's answer p: ja across its edge, jb along it (the
// seventh number is the measured motion). x of the result: the point's weight, y: the share of it that jb counts with.
float2 CamTurnRows(float2 g, float p[6], int it, out float ja[7], out float jb[7])
{
    [unroll]
    for (int i0 = 0; i0 < 7; i0++)
    {
        ja[i0] = 0.0;
        jb[i0] = 0.0;
    }
    float2 th = TanHalf();
    float4 s = tex2Dlod(sCamSamples, float4(g, 0, 0));
    float2 dir;
    float across;
    g = CamPoint(g, s, dir, across);
    if (s.z <= 0.0)
        return float2(0, 0);
    float z = GetLinearDepth(g);
    float iz = (z >= SkyDepthThreshold) ? 0.0 : min(0.01 / max(z, 1.0e-4), 20.0);
    float2 v = (g * 2.0 - 1.0) * th;                       // the view ray's slope there
    // How each unknown moves the point, in screen units: turn about x, y, z, movement along x, y, z.
    float3 rx = float3(-v.x * v.y, 1.0 + v.x * v.x, -v.y) / th.x;
    float3 ry = float3(-1.0 - v.y * v.y, v.x * v.y, v.x) / th.y;
    float3 mx = float3(-1.0, 0.0, v.x) * (iz / th.x);
    float3 my = float3(0.0, -1.0, v.y) * (iz / th.y);
    float jx[6] = { rx.x, rx.y, rx.z, mx.x, mx.y, mx.z };
    float jy[6] = { ry.x, ry.y, ry.z, my.x, my.y, my.z };
    // The two directions of the patch: across the edge, and along it with the share the patch knows it by.
    float2 along = float2(-dir.y, dir.x);
    float2 m = s.xy * float2(BUFFER_ASPECT_RATIO, 1.0);
    float ma = dot(m, dir), mb = dot(m, along);
    ja[6] = ma;
    jb[6] = mb;
    float ea = ma, eb = mb;
    [unroll]
    for (int i2 = 0; i2 < 6; i2++)
    {
        float2 j2 = float2(jx[i2] * BUFFER_ASPECT_RATIO, jy[i2]);
        ja[i2] = dot(j2, dir);
        jb[i2] = dot(j2, along);
        ea -= ja[i2] * p[i2];
        eb -= jb[i2] * p[i2];
    }
    float wt = s.z;
    float scale = ((it == 1) ? 16.0 : (it == 2) ? 6.0 : 3.0) * CRCGI_PIXEL_SIZE.y;
    if (it > 0)
        wt /= 1.0 + (ea * ea + eb * eb * across) / (scale * scale);
    return float2(wt, across);
}

// One grid point's part of the sums.
void CamTurnPoint(float2 g, float p[6], int it, out float q[CAM_TURN_SUMS])
{
    float ja[7], jb[7];
    float2 w = CamTurnRows(g, p, it, ja, jb);
    q[27] = w.x;
    [unroll]
    for (int r = 0; r < 6; r++)
    {
        q[21 + r] = w.x * (ja[r] * ja[6] + w.y * jb[r] * jb[6]);
        [unroll]
        for (int c = 0; c <= r; c++)
            q[r * (r + 1) / 2 + c] = w.x * (ja[r] * ja[c] + w.y * jb[r] * jb[c]);
    }
}

// The answer from the sums of all points.
void CamTurnSolve(inout float q[CAM_TURN_SUMS], out float p[6])
{
    [unroll]
    for (int z = 0; z < 6; z++)
        p[z] = 0.0;
    // Cholesky, with the movement's hold.
    [unroll]
    for (int d = 0; d < 6; d++)
        q[d * (d + 1) / 2 + d] = q[d * (d + 1) / 2 + d] * ((d < 3) ? 1.0001 : 1.001) + 1.0e-5;
    [unroll]
    for (int i = 0; i < 6; i++)
    {
        [unroll]
        for (int j = 0; j <= i; j++)
        {
            float sum = q[i * (i + 1) / 2 + j];
            [unroll]
            for (int k1 = 0; k1 < j; k1++)
                sum -= q[i * (i + 1) / 2 + k1] * q[j * (j + 1) / 2 + k1];
            q[i * (i + 1) / 2 + j] = (i == j) ? sqrt(max(sum, 1.0e-12)) : sum / q[j * (j + 1) / 2 + j];
        }
    }
    [unroll]
    for (int i3 = 0; i3 < 6; i3++)
    {
        float sum = q[21 + i3];
        [unroll]
        for (int k2 = 0; k2 < i3; k2++)
            sum -= q[i3 * (i3 + 1) / 2 + k2] * p[k2];
        p[i3] = sum / q[i3 * (i3 + 1) / 2 + i3];
    }
    [unroll]
    for (int i4 = 5; i4 >= 0; i4--)
    {
        float sum = p[i4];
        [unroll]
        for (int k3 = i4 + 1; k3 < 6; k3++)
            sum -= q[k3 * (k3 + 1) / 2 + i4] * p[k3];
        p[i4] = sum / q[i4 * (i4 + 1) / 2 + i4];
    }
}

// The movement between two frames as the pose's texel 0 (where the camera looks) or 1 (where it is), from the fit's answer.
float4 CamPoseMove(int texel, float p[6], float weight)
{
    float4 cam = CamStateAt(4);
    float4 q = CamPosePrevAt(0);
    if (cam.x > 0.5 || !(abs(dot(q, q) - 1.0) < 0.5))                  // a new shot, or nothing yet
        return float4(0, 0, 0, 1);
    float2 th = TanHalf();
    float3 w = float3(p[0], p[1], p[2]);
    float3 T = 0.01 * float3(p[3], p[4], p[5]);
    if (weight < 0.2 || IsBad(w) || IsBad(T))
    {
        // Next to nothing to measure: the picture's mean motion as a turn.
        w = float3(-2.0 * cam.w * CRCGI_PIXEL_SIZE.y * th.y, 2.0 * cam.z * CRCGI_PIXEL_SIZE.x * th.x, 0.0);
        T = float3(0, 0, 0);
    }
    float a = length(w);
    float4 turn = (a > 1.0e-7) ? float4(-w / a * sin(0.5 * a), cos(0.5 * a)) : float4(0, 0, 0, 1);
    float4 now = QuatMul(q, turn);
    now /= max(length(now), 1.0e-6);
    if (texel == 0)
        return now;
    float4 o = CamPosePrevAt(1);
    float3 at = ((o.w > 0.5) ? float3(0, 0, 0) : o.xyz) + QuatRotate(now, T);     // last frame's anchor move is done by now
    float zMedian = tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).z;                     // last frame's
    zMedian = min((zMedian > 0.0) ? zMedian : 0.05, 0.05);
    return float4(at, length(at) > 1.5 / float(CUBE_FACE) * zMedian ? 1.0 : 0.0);
}

// The pose's texel 2: the trust kept this frame, how open the sky is above, how much of that is known.
float4 CamPoseMemory()
{
    float4 q = CamPosePrevAt(0);
    bool cut = CamStateAt(4).x > 0.5 || !(abs(dot(q, q) - 1.0) < 0.5);
    if (cut)
    {
        // Nothing remembered yet: the sky's share of the upper half of the screen stands in for this frame.
        float sky = 0.0;
        [loop]
        for (int j = 0; j < 64; j++)
            sky += (GetLinearDepth(float2((float(j % 16) + 0.5) / 16.0, (float(j / 16) + 0.5) / 8.0)) >= SkyDepthThreshold) ? 1.0 / 64.0 : 0.0;
        return float4(0.0, sky, 0.0, 1.0);
    }
    // How far the light of the picture changed since last frame, wherever it moved to (the coarse luminance of nine places,
    // matched along the motion): what is remembered off screen belongs to the light before the change.
    float sa = 0.0, sb = 0.0;
    [unroll]
    for (int i = 0; i < 9; i++)
    {
        float2 g = float2(0.2 + 0.3 * float(i % 3), 0.2 + 0.3 * float(i / 3));
        float2 f = tex2Dlod(sFlow0, float4(g, 0, 0)).xy;
        sa += LumToLight(tex2Dlod(sLuma, float4(g, 0, 3)).r);
        sb += LumToLight(tex2Dlod(sLumaPrev, float4(g - f * CRCGI_PIXEL_SIZE, 0, 3)).r);
    }
    float change = abs(log((sa + 0.005) / (sb + 0.005)));
    float keep = exp(-6.0 * CanvasLightClear * max(change - 0.03, 0.0));
    // The upward half of what is known: open sky or a ceiling?
    float open = 0.0, seen = 0.0;
    [loop]
    for (int k = 0; k < 96; k++)
    {
        float h = 0.15 + 0.85 * (float(k) + 0.5) / 96.0;
        float phi = 2.3999632 * float(k);
        float s = sqrt(max(1.0 - h * h, 0.0));
        float r = tex2Dlod(sCubeZPrev, float4(CubeUV(QuatRotate(q, float3(s * cos(phi), -h, s * sin(phi)))), 0, 0)).r;
        seen += (r > 0.0) ? 1.0 : 0.0;
        open += (r >= CUBE_SKY * 0.5) ? 1.0 : 0.0;
    }
    return float4(keep, (seen > 0.0) ? open / seen : 1.0, seen / 96.0, 1.0);
}

// The compute build runs the fit as one 16 x 9 thread group instead (each thread one grid point).
float4 PS_CamPose(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIOn() || OffscreenCanvas != 3)
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
    int texel = int(pos.x);
    if (texel == 2)
        return CamPoseMemory();
    float p[6] = { 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };
    float n = 0.0;
    [loop]
    for (int it = 0; it < CAM_TURN_ROUNDS; it++)
    {
        float sums[CAM_TURN_SUMS];
        [unroll]
        for (int i0 = 0; i0 < CAM_TURN_SUMS; i0++)
            sums[i0] = 0.0;
        [loop]
        for (int k = 0; k < CAM_GRID_W * CAM_GRID_H; k++)
        {
            float one[CAM_TURN_SUMS];
            CamTurnPoint((float2(float(k % CAM_GRID_W), float(k / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H), p, it, one);
            [unroll]
            for (int i1 = 0; i1 < CAM_TURN_SUMS; i1++)
                sums[i1] += one[i1];
        }
        n = sums[27];
        CamTurnSolve(sums, p);
    }
    return CamPoseMove(texel, p, n);
}

void PS_Cube(float4 pos : SV_Position, float2 uv : TexCoord, out float4 cube : SV_Target0, out float4 cubeZ : SV_Target1)
{
    if (!GIOn() || OffscreenCanvas != 3 || !SceneHasDepth())
        { CRCGI_Discarded = true; cube = float4(0, 0, 0, 0); cubeZ = float4(0, 0, 0, 0); return; }
    cube = float4(0, 0, 0, 0);
    cubeZ = float4(0, 0, 0, 0);
    float3 d = CubeDirection(uv);
    float4 q = CamPoseAt(0), at = CamPoseAt(1);
    float2 th = TanHalf();
    bool moved = at.w > 0.5;                                           // the anchor moves to the camera: 'at' is where it was seen from
    float3 cam = moved ? float3(0, 0, 0) : at.xyz;                     // the camera from the (new) anchor
    float keep = CamPoseAt(2).x;

    // What was remembered in this direction.
    float4 oldZ = tex2Dlod(sCubeZPrev, float4(uv, 0, 0));
    float2 oldUV = uv;
    float r = oldZ.r;
    if (moved && keep > 0.0)
    {
        // The point seen from the new anchor along d, at distance r, was along d r + at from the old one: a few fixed-point steps.
        [unroll]
        for (int i = 0; i < 3; i++)
        {
            float3 v = d * ((r > 0.0) ? r : CUBE_SKY) + at.xyz;
            oldUV = CubeUV(v);
            oldZ = tex2Dlod(sCubeZPrev, float4(oldUV, 0, 0));
            if (oldZ.r > 0.0)
                r = (oldZ.r >= CUBE_SKY * 0.5) ? CUBE_SKY : length(normalize(v) * oldZ.r - at.xyz);
        }
        oldZ.r = (oldZ.r > 0.0) ? r : 0.0;
    }

    // What the screen shows there now: the pixel whose surface lies along d from the anchor.
    float guess = (r > 0.0) ? min(r, 1.0) : 1.0;
    bool shown = false;
    float2 us = float2(0, 0);
    float z = 0.0;
    [unroll]
    for (int k = 0; k < 2; k++)
    {
        float3 P = QuatUnrotate(q, d * guess - cam);
        shown = P.z > 1.0e-6;
        us = P.xy / (max(P.z, 1.0e-6) * th) * 0.5 + 0.5;
        shown = shown && all(us >= 0.0) && all(us < 1.0);
        z = shown ? GeoDepth(us) : 0.0;
        if (shown && k == 0 && z < SkyDepthThreshold)
            guess = length(QuatRotate(q, ViewPosT(us, z, th)) + cam);
    }
    if (shown)
    {
        if (z >= SkyDepthThreshold)
        {
            cube = float4(0, 0, 0, 1);
            cubeZ = float4(CUBE_SKY, 0, 0, 0);
            return;
        }
        float4 radS = tex2Dlod(sRad, float4(us, 0, 1));
        cube = float4(radS.rgb + CanvasBounce(radS, us), 1.0);
        float3 n = QuatRotate(q, OctDecode(tex2Dlod(sGeoN, float4(us, 0, 0)).xy));
        cubeZ = float4(length(QuatRotate(q, ViewPosT(us, z, th)) + cam), OctEncode(n), PackOcclusion(CanvasOcclusionOf(us, z)));
        return;
    }
    if (oldZ.r <= 0.0 || keep <= 0.0)
        return;
    float4 old = tex2Dlod(sCubePrev, float4(oldUV, 0, 0));
    old.a *= keep;
    if (IsBad(old.rgb) || old.a < 0.03)
    {
        // The light is forgotten, the shape of the place is not: it still blocks, dark.
        cubeZ = oldZ;
        return;
    }
    cube = old;
    cubeZ = oldZ;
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
    return TemporalOn || Multibounce || RelitBias > 0.0 || OffscreenCanvas != 0 || AutoFOV != 0 || DbgView() == 10 || DbgView() == 12;
}

// The pyramid's base: the box average of the whole full-res footprint of the cascade texel, in YCoCg (r = luminance, g = Co, b = Cg;
// chroma tells two surfaces of the same brightness apart). With an even divisor every tap sits between four pixels, so the linear
// filter averages them and a quarter of the taps cover the block. Also the local surface brightness of Surface Albedo Response.
float4 PS_Luma(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }   // motion is read by the GI and the Occlusion only
    if (!FlowNeeded() && AlbedoResponse <= 0.0)
        return float4(0, 0, 0, 1);              // nothing reads it
    float2 px = CRCGI_PIXEL_SIZE;
    float3 sum = float3(0, 0, 0);
#if (CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR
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

#if CRCGI_TILE_FLOW && ((CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR)
#define FLOW_LATTICE (CRCGI_RESOLUTION_DIVISOR / 2)
#define FLOW_MAX_SPAN (7 * FLOW_LATTICE + 11)
#define FLOW_CURRENT_SPAN (7 * FLOW_LATTICE + 3)
groupshared float4 FlowPresent[FLOW_CURRENT_SPAN * FLOW_CURRENT_SPAN];
groupshared float4 FlowPrevious[FLOW_MAX_SPAN * FLOW_MAX_SPAN];
groupshared float2 FlowPrediction;
groupshared uint FlowDifferent;
static uint2 FlowLane = 0;
static int FlowSpan = 0;
static int FlowRadius = 0;
static bool FlowUseTile = false;
static bool FlowUsePast = false;

void PrepareFlowTile(int level, int radius, uint2 id, uint2 lane, uint gi, float2 dims)
{
    int scale = CRCGI_RESOLUTION_DIVISOR * int(1u << level);
    if (BUFFER_WIDTH % scale != 0 || BUFFER_HEIGHT % scale != 0 || !FlowNeeded())
        return;
    FlowUseTile = true;
    FlowRadius = radius;
    FlowSpan = 7 * FLOW_LATTICE + 2 * radius + 3;
    FlowLane = lane * FLOW_LATTICE + uint(radius + 1);
    float2 origin = (float2(id - lane) + 0.5) / dims;
    float2 stepUV = exp2(float(level + 1)) * CRCGI_PIXEL_SIZE;
    float2 uv = (float2(id) + 0.5) / dims;
    float2 motion = float2(0.0, 0.0);
    if (level == 0)
        motion = tex2Dlod(sFlow1, float4(uv, 0, 0)).xy;
    else if (level == 1)
        motion = tex2Dlod(sFlow2, float4(uv, 0, 0)).xy;
    else if (level == 2)
        motion = tex2Dlod(sFlow3, float4(uv, 0, 0)).xy;

    if (gi == 0)
    {
        FlowPrediction = motion;
        FlowDifferent = 0;
    }
    GroupMemoryBarrierWithGroupSync();
    if (all(float2(id) < dims) && any(motion != FlowPrediction))
        InterlockedOr(FlowDifferent, 1u);
    GroupMemoryBarrierWithGroupSync();
    FlowUsePast = FlowDifferent == 0u;

    for (uint i = gi; i < uint(FlowSpan * FlowSpan); i += 64)
    {
        int2 offset = int2(i % FlowSpan, i / FlowSpan) - (radius + 1);
        float2 p = origin + float2(offset) * stepUV;
        uint2 latticeOffset = uint2(abs(offset));
        bool alongAxis = latticeOffset.x % FLOW_LATTICE == 0 || latticeOffset.y % FLOW_LATTICE == 0;
        if (alongAxis && all(offset >= -1) && all(offset <= 7 * FLOW_LATTICE + 1))
        {
            int2 currentPos = offset + 1;
            FlowPresent[currentPos.y * FLOW_CURRENT_SPAN + currentPos.x] = tex2Dlod(sLuma, float4(p, 0, level));
        }
        if (FlowUsePast)
        {
            p -= FlowPrediction * CRCGI_PIXEL_SIZE;
            float3 luma = tex2Dlod(sLumaPrev, float4(p, 0, level)).rgb;
            FlowPrevious[i] = float4(luma, tex2Dlod(sGeoPrev, float4(p, 0, 0)).z);
        }
    }
    GroupMemoryBarrierWithGroupSync();
}
#endif

float4 FlowPresentTap(float2 uv, int level, float2 stepUV, int2 offset)
{
    float4 value;
#if CRCGI_TILE_FLOW && ((CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR)
    if (FlowUseTile)
    {
        int2 p = int2(FlowLane) + offset - FlowRadius;
        value = FlowPresent[p.y * FLOW_CURRENT_SPAN + p.x];
    }
    else
#endif
        value = tex2Dlod(sLuma, float4(uv + float2(offset) * stepUV, 0, level));
    return value;
}

float4 FlowPreviousTap(float2 uv, int level, int2 offset, bool needDepth)
{
    float4 value;
#if CRCGI_TILE_FLOW && ((CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR)
    if (FlowUsePast)
    {
        int2 p = int2(FlowLane) - offset;
        value = FlowPrevious[p.y * FlowSpan + p.x];
    }
    else
#endif
    {
        float3 luma = tex2Dlod(sLumaPrev, float4(uv, 0, level)).rgb;
        value = float4(luma, needDepth ? tex2Dlod(sGeoPrev, float4(uv, 0, 0)).z : 0.0);
    }
    return value;
}

#define CRCGI_DEFINE_FLOW(NAME, LOD, RADIUS, PRED, PREDAMB) \
float4 NAME(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target \
{ \
    if (!GeometryOn()) \
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); } \
    if (!FlowNeeded()) return float4(0.0, 0.0, 0.0, 0.0); \
    float texPx = exp2(float(LOD + 1)); \
    float2 texUV = texPx * CRCGI_PIXEL_SIZE; \
    float2 pred = PRED; \
    float zCur = GetLinearDepth(uv); \
    float4 lcv = FlowPresentTap(uv, LOD, texUV, int2(0, 0)); \
    rc_float lc0 = rc_float(lcv.r); \
    rc_float2 cc0 = rc_float2(lcv.gb); \
    rc_float lc1 = rc_float(FlowPresentTap(uv, LOD, texUV, int2(1, 0)).r); \
    rc_float lc2 = rc_float(FlowPresentTap(uv, LOD, texUV, int2(-1, 0)).r); \
    rc_float lc3 = rc_float(FlowPresentTap(uv, LOD, texUV, int2(0, 1)).r); \
    rc_float lc4 = rc_float(FlowPresentTap(uv, LOD, texUV, int2(0, -1)).r); \
    rc_float lp[(2 * (RADIUS) + 3) * (2 * (RADIUS) + 3)]; \
    float zp[(2 * (RADIUS) + 1) * (2 * (RADIUS) + 1)]; \
    rc_float2 cp[(2 * (RADIUS) + 1) * (2 * (RADIUS) + 1)]; \
    [unroll] \
    for (int gy = 0; gy < 2 * (RADIUS) + 3; gy++) \
    { \
        [unroll] \
        for (int gx = 0; gx < 2 * (RADIUS) + 3; gx++) \
        { \
            float2 uvG = uv - (pred + float2(float(gx - (RADIUS) - 1), float(gy - (RADIUS) - 1)) * texPx) * CRCGI_PIXEL_SIZE; \
            float4 spv = FlowPreviousTap(uvG, LOD, int2(gx, gy) - ((RADIUS) + 1), gx >= 1 && gx <= 2 * (RADIUS) + 1 && gy >= 1 && gy <= 2 * (RADIUS) + 1); \
            lp[gy * (2 * (RADIUS) + 3) + gx] = rc_float(spv.r); \
            if (gx >= 1 && gx <= 2 * (RADIUS) + 1 && gy >= 1 && gy <= 2 * (RADIUS) + 1) \
            { \
                zp[max((gy - 1) * (2 * (RADIUS) + 1) + (gx - 1), 0)] = spv.a; \
                cp[max((gy - 1) * (2 * (RADIUS) + 1) + (gx - 1), 0)] = rc_float2(spv.gb); \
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
            rc_float patchY = (abs(lc0 - lp[c]) + abs(lc1 - lp[c - 1]) + abs(lc2 - lp[c + 1]) \
                         + abs(lc3 - lp[c - (2 * (RADIUS) + 3)]) + abs(lc4 - lp[c + (2 * (RADIUS) + 3)])) * rc_float(0.2); \
            rc_float2 dcc = abs(cc0 - cp[ci]); \
            rc_float patchC = rc_float(0.25) * (dcc.x + dcc.y); \
            float zPrev = zp[ci]; \
            float cost = float(patchY + patchC) + 0.03 * saturate(RelDepth(zPrev, zCur) * 4.0) + 0.004 * length(float2(float(ox), float(oy))); \
            bool apart = max(abs(ox - bestO.x), abs(oy - bestO.y)) > 1; \
            if (cost < best) \
            { \
                if (best < second && apart) \
                    second = best; \
                best = cost; \
                bestPatch = float(patchY) + 0.5 * float(patchC); \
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
// Automatic field of view (Automatic Field of View)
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

#define CAM_DETAIL 0.02   // the patch difference one pixel off, relative to brightness squared, that counts as full texture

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

// The brightness gradients of a 5 x 5 patch as a matrix (xx, yy, xy), relative to its brightness squared: how much the patch differs
// from itself moved a little, per direction.
float3 CamGradients(float l[25], float m)
{
    float3 t = float3(0, 0, 0);
    [unroll]
    for (int k = 0; k < 16; k++)
    {
        int o = (k / 4) * 5 + k % 4;
        float gx = l[o + 1] - l[o] + l[o + 6] - l[o + 5];
        float gy = l[o + 5] - l[o] + l[o + 6] - l[o + 1];
        t += float3(gx * gx, gy * gy, gx * gy);
    }
    return t / max(m * m, 1.0e-4);
}

// A distance in pixels that counts only as far as the patch tells the two places apart: along an edge everything is the same place.
float CamApart(float2 o, float2 n, float across)
{
    float a = dot(o, n), b = dot(o, float2(-n.y, n.x));
    return sqrt(a * a + b * b * across);
}

// One grid point: the motion at the best place of its cell to measure one (a corner before an edge before nothing), searched again within 5 pixels of the flow (the flow is coarse, 2 pixels, and less certain
// near the screen's edges, where the field of view shows most), then refined to a fraction of a
// pixel (a parabola through the patch difference one pixel either side, per axis). Its weight: texture to lock onto, a clearly best
// match, both positions on screen.
float4 PS_CamSamples(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
    // Always measured (144 points, a few dozen reads each): the frame's sub-pixel shift (CamJitter) needs it even when nothing reads
    // the field of view's fit.
    float2 px = CRCGI_PIXEL_SIZE;
    float2 step = RC_DIV * px;
    float place = 12.0, corner = -1.0, across = 0.0;
    float2 n = float2(1, 0);
    float lc[25];
    float mc;
    [loop]
    for (int c0 = 0; c0 < 25; c0++)
    {
        float4 at = float4(0, 0, float(c0), 0);
        // Past a clear corner more contrast says nothing: the place nearer the middle of the cell then wins (well spread points).
        float2 nq;
        float aq;
        float2 q = CamPoint(uv, at, nq, aq);
        mc = 0.0;
        [unroll]
        for (int i0 = 0; i0 < 25; i0++)
        {
            lc[i0] = tex2Dlod(sLuma, float4(q + float2(float(i0 % 5 - 2), float(i0 / 5 - 2)) * step, 0, 0)).r;
            mc += lc[i0] * 0.04;
        }
        float3 t = CamGradients(lc, mc);
        float d = sqrt((t.x - t.y) * (t.x - t.y) + 4.0 * t.z * t.z);
        float hi = 0.5 * (t.x + t.y + d), lo = 0.5 * (t.x + t.y - d);
        float2 off = (q - uv) * float2(CAM_GRID_W, CAM_GRID_H);
        float e0 = (min(lo, 0.5) + 0.1 * min(hi, 0.5)) * (1.0 - dot(off, off));
        if (e0 > corner)
        {
            corner = e0;
            place = float(c0);
            across = saturate(lo / max(hi, 1.0e-9));
            float turn = (d > 1.0e-9) ? 0.5 * atan2(2.0 * t.z, t.x - t.y) : 0.0;           // the direction of the larger change
            n = float2(cos(turn), sin(turn));
        }
    }
    float4 at0 = float4(0, 0, place, 0);
    float2 nq0;
    float aq0;
    uv = CamPoint(uv, at0, nq0, aq0);
    float4 f = tex2Dlod(sFlow0, float4(uv, 0, 0));
    mc = 0.0;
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
                if (CamApart(o - bo, n, across) > 2.5)
                    second = best;
                best = c;
                bo = o;
            }
            else if (c < second && CamApart(o - bo, n, across) > 2.5)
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
    if (any(uvP < 0.02) || any(uvP > 0.98) || CamApart(bo, n, across) > 4.5)
        return float4(0, 0, 0, 0);                   // off screen, or the best match is at the edge of the search
    float cxm = CamPatchCost(lc, mc, uvP - float2(px.x, 0), step);
    float cxp = CamPatchCost(lc, mc, uvP + float2(px.x, 0), step);
    float cym = CamPatchCost(lc, mc, uvP - float2(0, px.y), step);
    float cyp = CamPatchCost(lc, mc, uvP + float2(0, px.y), step);
    float cd1 = CamPatchCost(lc, mc, uvP + px, step) + CamPatchCost(lc, mc, uvP - px, step) - 2.0 * best;
    float cd2 = CamPatchCost(lc, mc, uvP + float2(px.x, -px.y), step) + CamPatchCost(lc, mc, uvP - float2(px.x, -px.y), step) - 2.0 * best;
    // The bottom of the difference's bowl: its slope against its curvature in both directions together, damped so that a direction
    // without curvature (along an edge) is left alone.
    float cx = max(cxm + cxp - 2.0 * best, 0.0), cy = max(cym + cyp - 2.0 * best, 0.0), cxy = 0.25 * (cd1 - cd2);
    float2 slope = 0.5 * float2(cxp - cxm, cyp - cym);
    float damp = 0.05 * (cx + cy) + 1.0e-9;
    float det = max((cx + damp) * (cy + damp) - cxy * cxy, damp * damp);
    float2 e = -float2((cy + damp) * slope.x - cxy * slope.y, (cx + damp) * slope.y - cxy * slope.x) / det;
    e = clamp(e, -0.75, 0.75);
    float2 flow = (uv - (uvP + e * px)) / px;       // full-resolution pixels moved since last frame
    // Texture: the patch difference rises clearly (flat walls, fog and sky lock onto nothing), and the best match is clearly better
    // than any other one further away (repeating patterns) and good in itself (no occlusion).
    float curv = 0.5 * (cx + cy + sqrt((cx - cy) * (cx - cy) + 4.0 * cxy * cxy));
    float detail = saturate(curv / max(CAM_DETAIL * mc * mc, 1.0e-6));
    float unique = saturate((second - best) / max(curv, 1.0e-9));
    float good = saturate(1.0 - best / max(4.0 * curv, 1.0e-9));
    float w = detail * unique * good;
    float angle = atan2(n.y, n.x) / 3.14159265;                        // -1..1; the opposite direction is the same one
    angle = floor(frac(angle + 1.0) * 256.0 + 0.5);
    return float4(flow * px * 2.0, (w > 0.0) ? place + 0.999 * w : 0.0, ((angle > 255.5) ? 0.0 : angle) + 0.999 * across);
}

// The inverse depth of a place, in units of 100 / depth: 0 for the sky.
float CamInvDepth(float2 g)
{
    float z = GetLinearDepth(g);
    return (z >= SkyDepthThreshold) ? 0.0 : min(0.01 / max(z, 1.0e-4), 20.0);
}

// Index of element (i, j), j <= i, of a symmetric 9 x 9 matrix stored as its lower triangle.
#define CAM_IX(i, j) ((i) * ((i) + 1) / 2 + (j))
#define CAM_SUMS 58     // what one grid point adds: the matrix (45), the right-hand side (9), and the noise sums (4)

// The start of a frame's estimate: the previous estimate 't' (tan of half the vertical field of view) and its variance 'P' grown
// by the drift allowed per frame, the previous state 'st' and the slider's value 'tS'. Returns 0 when nothing reads the camera
// motion (write (tS, 0, 0, tS) and no motion), 1 on a camera cut (write (t, P, 0, tS) and no motion: the motion says nothing about
// the field of view and the off-screen memory is emptied), 2 to measure. 'cut' is this frame's camera cut (CanvasCameraCut).
int CamBegin(out float t, out float P, out float4 st, out float tS, out bool fresh, bool cut)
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
    return cut ? 1 : 2;
}

// Adds one grid point (at screen position g, with its CamSamples texel s) to the normal equations M th = b of the weighted fit, as
// 58 sums: v[0..44] = M, v[45..53] = b, v[54..57] = (weighted squared residual, equations, weight, squared weight). With 'robust'
// the point counts less the further it lies from the fit 'th' (Cauchy weights, about 1.5 pixels): moving objects, bad matches.
void CamAccumulate(float2 g, float4 s, float th[9], bool robust, inout float v[CAM_SUMS])
{
    float2 n;
    float across;
    g = CamPoint(g, s, n, across);
    if (s.z <= 0.0)
        return;
    s.z *= across;                                  // this fit takes whole motions only: corners, not edges
    s.w = CamInvDepth(g);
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
        float scale = 3.0 * CRCGI_PIXEL_SIZE.y;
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

// The frame's sub-pixel shift, from the points' leftover motion: each grid point's measured motion (CamSamples, to a fraction of a
// pixel) minus the motion the history lookups use there (Flow0, whole steps of 2 pixels). Where the camera stands still this is the
// TAA / DLSS / FSR / XeSS jitter between the two frames, the same everywhere; where it moves, the part of the motion the search's steps
// rounded away. Moving objects, bad matches and repeating patterns are outliers: a weighted mean, then a second one with weights
// that fall off beyond 0.75 pixels from the first. A shift below 0.04 pixels is measurement noise and taken as none (a resolved
// picture has no jitter); the result is held within 1 pixel.
float3 CamJitterResidual(float2 g, float4 s)
{
    float2 n;
    float across;
    g = CamPoint(g, s, n, across);
    s.z *= across;                                  // an edge can have moved along itself: corners only
    float2 r = s.xy * 0.5 / CRCGI_PIXEL_SIZE - tex2Dlod(sFlow0, float4(g, 0, 0)).xy;
    return float3(r, (s.z > 0.0 && all(abs(r) < 1.5)) ? s.z : 0.0);
}

float CamJitterRobustWeight(float3 r, float2 m)
{
    float2 d = r.xy - m;
    return r.z / (1.0 + dot(d, d) / 0.5625);
}

// A weighted mean of residuals (xyz = sum of weight * shift, sum of weight) as a shift: nothing below 2 weight, a deadzone of 0.04
// pixels (measurement noise), held within 1 pixel, faded in up to a weight of 12.
float2 CamJitterShift(float3 m)
{
    float2 mean = m.xy / max(m.z, 1.0e-6);
    if (!(m.z > 2.0) || !all(abs(mean) < 1.5))
        return float2(0, 0);
    float2 j = sign(mean) * max(abs(mean) - 0.04, 0.0);
    return clamp(j, -1.0, 1.0) * smoothstep(2.0, 12.0, m.z);
}

// The camera's speed and mean motion, from the same points: a flat wall shows no motion however fast the camera turns, so a point counts
// by how well its motion is known (CamSamples). The motion search's own whole steps are kept where they agree with the point, so the
// TAA jitter of a still camera is not taken for a movement. xy = motion x weight (full-resolution pixels), z = its length x weight, w = weight.
float4 CamSpeedPoint(float2 g, float4 s)
{
    float2 n;
    float across;
    g = CamPoint(g, s, n, across);
    float2 m = s.xy * 0.5 / CRCGI_PIXEL_SIZE;
    float2 f = tex2Dlod(sFlow0, float4(g, 0, 0)).xy;
    m = (length(m - f) < 1.5) ? f : m;
    return float4(m, length(m), 1.0) * (s.z * across);
}

// Texel 4 (x = camera cut, y = speed in percent of the screen height per frame, zw = mean motion). The plain mean of the cut test's
// grid counts as 0.05 of a point: it only decides where the picture has nothing distinctive.
float4 CamSpeedExport(float4 sum, bool cut, float speed, float2 camFlow)
{
    float percent = 100.0 / float(BUFFER_HEIGHT);
    sum += float4(camFlow, speed / percent, 1.0) * 0.05;
    return float4(cut ? 1.0 : 0.0, sum.z / sum.w * percent, sum.xy / sum.w);
}

// Texel 5: xy = the colour's shift (HistoryUV subtracts it). zw are unused (0). The depth buffer's own jitter is not measured globally:
// the geometry reads the depth as it is, and what shimmers is handled where it shows (the plane-fitted normal in Prep, the depth
// bracket of the temporal accumulation).
float4 CamJitterExport(float3 mc)
{
    return float4(CamJitterShift(mc), 0.0, 0.0);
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
// the four texels repeats the whole fit here; the fifth holds the camera cut and speed, the sixth the frame's sub-pixel shift of the colour. The
// fit (and its 9 x 9 solve) runs only while something reads it (CamNeeded); the cut, the speed and the shift always.
float4 PS_CamMotion(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
    int texel = int(pos.x);
    if (texel == 5)
    {
        // The frame's sub-pixel shift of the colour (CamJitterResidual): a weighted mean, then the outlier-resistant one around it.
        float3 m0 = float3(0, 0, 0);
        [loop]
        for (int k0 = 0; k0 < CAM_GRID_W * CAM_GRID_H; k0++)
        {
            float2 g = (float2(float(k0 % CAM_GRID_W), float(k0 / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            float3 r = CamJitterResidual(g, tex2Dlod(sCamSamples, float4(g, 0, 0)));
            m0 += float3(r.xy * r.z, r.z);
        }
        float2 mean0 = m0.xy / max(m0.z, 1.0e-6);
        float3 m1 = float3(0, 0, 0);
        [loop]
        for (int k1 = 0; k1 < CAM_GRID_W * CAM_GRID_H; k1++)
        {
            float2 g = (float2(float(k1 % CAM_GRID_W), float(k1 / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            float3 r = CamJitterResidual(g, tex2Dlod(sCamSamples, float4(g, 0, 0)));
            float w = CamJitterRobustWeight(r, mean0);
            m1 += float3(r.xy * w, w);
        }
        return CamJitterExport(m1);
    }
    float speed;
    float2 camFlow;
    bool cut = CanvasCameraCut(speed, camFlow);
    if (texel == 4)
    {
        float4 sum = float4(0, 0, 0, 0);
        [loop]
        for (int k2 = 0; k2 < CAM_GRID_W * CAM_GRID_H; k2++)
        {
            float2 g = (float2(float(k2 % CAM_GRID_W), float(k2 / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            sum += CamSpeedPoint(g, tex2Dlod(sCamSamples, float4(g, 0, 0)));
        }
        return CamSpeedExport(sum, cut, speed, camFlow);
    }
    float t, P, tS;
    float4 st;
    bool fresh;
    int mode = CamBegin(t, P, st, tS, fresh, cut);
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
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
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
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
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
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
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
    float midScale = TMState().w;        // display / scene ratio of mid grey
    float lm = dot(lin, LUMA);
    if (lm <= 0.18 * midScale)
        return 1.0;                       // at or below mid grey: no expansion (a curve's toe would otherwise "expand" the darks)
    float3 sc = InvToneVecSel(GameTonemap, lin);
    return clamp(dot(sc, LUMA) / max(lm, 1.0e-4) * midScale, 1.0, HDRPickupRange);
}

// The colour of a light source. Display range clips the strongest channels of a coloured lamp first, which washes it out toward white:
// what is left of its saturation S is raised to 1 - (1 - S)^(1 + Emitter Color Boost) at the same hue and luminance.
float3 EmitterColor(float3 seen, float emitter)
{
    if (emitter <= 0.0)
        return seen;
    float3 c = SaturationGain(seen, 1.0 + EmitterColorBoost * emitter);
    return lerp(dot(seen, LUMA).xxx, c, lerp(1.0, EmitterColorInfluence, emitter));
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
// Where Prep keeps its window of depths. An array indexed at run time is placed in slow per-thread scratch memory; the same values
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

// Robust fit of the inverse-depth plane w = z0 + a x + b y (x, y in pixels from the window centre) over the window, two rounds of re-weighted least squares
// started from the plane through pixel 'p0' with its smaller one-sided slopes. A pixel's weight falls with its residual to the plane
// (tau = 0.4 % of the depth), so pixels of another surface have no say. cov = the share of the window that lies on the plane.
void PrepPlaneFit(float zw[PREP_W * PREP_W], int p0, out float z0, out float a, out float b, out float cov)
{
    const float c = 0.5 * float(PREP_W - 1);
    int ix = int(uint(p0) % PREP_W), iy = int(uint(p0) / PREP_W);
    float zp = rcp(PREP_ZW(p0));
    float zr = rcp(PREP_ZW(iy * PREP_W + min(ix + 1, PREP_W - 1))), zl = rcp(PREP_ZW(iy * PREP_W + max(ix - 1, 0)));
    float zd = rcp(PREP_ZW(min(iy + 1, PREP_W - 1) * PREP_W + ix)), zu = rcp(PREP_ZW(max(iy - 1, 0) * PREP_W + ix));
    a = (abs(zr - zp) < abs(zp - zl)) ? zr - zp : zp - zl;
    b = (abs(zd - zp) < abs(zp - zu)) ? zd - zp : zp - zu;
    z0 = zp - a * (float(ix) - c) - b * (float(iy) - c);
    float tau = max(zp * 0.004, 2.0e-5 * zp * zp);
    cov = 0.0;
    [loop]
    for (int it = 0; it < 2; it++)
    {
        float sw = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0, syy = 0.0, sz = 0.0, sxz = 0.0, syz = 0.0;
        float on = 0.0;
        [loop]
        for (int k = 0; k < PREP_W * PREP_W; k++)
        {
            float x = float(int(uint(k) % PREP_W)) - c, y = float(int(uint(k) / PREP_W)) - c;
            float wSample = rcp(PREP_ZW(k));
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
        if (cov > 0.97)
            break;                                       // the whole window is one plane: the second round would find the same one
    }
}

// Geometry, thickness and hit light of one cascade texel.
// Depth: the full-res depths of a window around the texel (8 x 8 pixels at divisor 4, see PREP_W) are fitted by a robust plane through
// the NEAREST pixel of the texel's own block (thin geometry survives). The plane is evaluated at the texel centre, so the stored depth
// does not jump between pixels when the camera or the game's TAA jitter moves by a pixel, and it never invents an in-between depth.
// A nearest pixel that almost nothing else in the window agrees with (fewer than 3 pixels: a speck, a single noisy depth) is skipped
// for the next surface. The share of the window on the plane measures how thin the feature is: features thinner than about a quarter
// of the window (grass, foliage, wires) are stored at their own pixel, their normal turns towards the camera (a rebuilt normal is noise
// there) and they are marked thin for the Occlusion.
// Normal: the full-resolution geometry pass's at the chosen pixel (that pass runs first, so normals are rebuilt and smoothed once
// per frame), turned towards the camera on thin features.
void PS_Prep(float4 pos : SV_Position, float2 uv : TexCoord, out float4 geoZ : SV_Target0, out float4 geoN : SV_Target1,
             out float4 rad : SV_Target2, out float4 thinOut : SV_Target3)
{
    if (!GeometryOn())
        { CRCGI_Discarded = true; geoZ = float4(0, 0, 0, 0); geoN = float4(0, 0, 0, 0); rad = float4(0, 0, 0, 0); thinOut = float4(0, 0, 0, 0); return; }
    float2 px = CRCGI_PIXEL_SIZE;
    const float c = 0.5 * float(PREP_W - 1);
    float zw[PREP_W * PREP_W];
    int p0 = 0;
    float zmin = 1.0e9;
    [loop]
    for (int k = 0; k < PREP_W * PREP_W; k++)
    {
        int ix = int(uint(k) % PREP_W), iy = int(uint(k) / PREP_W);
        float z = PrepDepth(ix, iy, uv, px, c);
        PREP_ZW_STORE(k, z);
        bool core = ix >= PREP_M && ix < PREP_M + CRCGI_RESOLUTION_DIVISOR && iy >= PREP_M && iy < PREP_M + CRCGI_RESOLUTION_DIVISOR;
        if (core && z < zmin)
        {
            zmin = z;
            p0 = k;
        }
    }

    // The surface this texel held last frame, where the picture moved from. An upscaler or TAA shifts the depth by a fraction of a
    // pixel every frame, so a blade, a wire or a silhouette at the border of the block is inside it in one frame and outside in the
    // next, and the texel (its light, its probe, its history) flips between the feature and what is behind it. The window reaches
    // PREP_M pixels past the block: while last frame's nearer surface is still in it, the texel stays on it.
    float4 geoWas = float4(0, 0, 0, 0);
    if (TemporalOn && CamStateAt(4).x < 0.5)
    {
        float2 uvWas = HistoryUV(uv, tex2Dlod(sFlow0, float4(uv, 0, 0)).xy);
        if (all(uvWas > 0.0) && all(uvWas < 1.0))
            geoWas = tex2Dlod(sGeoPrev, float4(uvWas, 0, 0));
    }
    [branch]
    if (geoWas.z > 0.0 && geoWas.z < zmin * 0.98)
    {
        float miss = 0.015 * geoWas.z;
        [loop]
        for (int k2 = 0; k2 < PREP_W * PREP_W; k2++)
        {
            float off = abs(PREP_ZW(k2) - geoWas.z);
            if (off < miss)
            {
                miss = off;
                p0 = k2;
            }
        }
        zmin = PREP_ZW(p0);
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
            int ix = int(uint(k2) % PREP_W), iy = int(uint(k2) / PREP_W);
            bool core = ix >= PREP_M && ix < PREP_M + CRCGI_RESOLUTION_DIVISOR && iy >= PREP_M && iy < PREP_M + CRCGI_RESOLUTION_DIVISOR;
            float res = rcp(PREP_ZW(k2)) - (z0 + a * (float(ix) - c) + b * (float(iy) - c));
            if (core && abs(res) > 3.0 * tau && PREP_ZW(k2) < z1)
            {
                z1 = PREP_ZW(k2);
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
    float2 o0 = float2(float(int(uint(p0) % PREP_W)), float(int(uint(p0) / PREP_W))) - c;
    float2 oc = o0 * thin;                                   // 0 = texel centre, o0 = the chosen pixel
    float2 uvc = uv + oc * px;
    float zp = PREP_ZW(p0);
    float w = z0 + dot(float2(a, b), oc);
    float fittedZ = w > 1e-6 ? rcp(w) : zp;
    float pixelSpan = abs(oc.x - o0.x) + abs(oc.y - o0.y);
    float2 th = TanHalf();
    float allowance = zp * (0.02 + PixelAngleT(th) * pixelSpan / max(sin(SilhouetteAngle * (RC_PI / 180.0)), 1e-4));
    float zc = max(zp + sign(fittedZ - zp) * SoftDepthCap(abs(fittedZ - zp), allowance), 1e-4);
    float3 pc = ViewPosT(uvc, zc, th);
    // The normal of the full-resolution geometry pass (run before this one) at the chosen pixel: rebuilt and, with Smoothed Normals,
    // averaged once per frame there, then blended towards the fitted plane's normal below. Thin features still turn towards the camera
    // at this resolution.
    float4 geoC = GeoFullAtZ(uvc, zp);
    float3 n = geoC.xyz;
    if (SmoothNormals)
    {
        // The shade normal (cascade rays, parent merging and the contact occlusion read it) from the plane this pass has just fitted
        // over its whole window: w = z0 + a x + b y in inverse depth is n . R(uv) / d, so (a, b) are the normal's x and y over the view
        // plane's step per pixel and z0 gives its z; faced to the camera. It is steadier than the 3 x 3 rebuild of GeoFull, which turns
        // with a pixel of depth noise when an upscaler jitters the depth. GeoFull itself stays as it is, so the upsample, the resolve and
        // the silhouettes keep their crisp normal. Weight: Normal Smoothing Radius (the larger, the more of the plane), only where the
        // plane covers the window (thin features and silhouette pixels have little say), and, by Normal Smoothing Edge Stop, not across
        // a crease where the two normals part.
        float3 r0 = ViewPosT(uv, 1.0, th);
        float2 rpx = ViewPosT(uv + px, 1.0, th).xy - r0.xy;
        float3 npl = float3(a / rpx.x, b / rpx.y, 0.0);
        npl.z = z0 - dot(npl.xy, r0.xy);
        npl = -normalize(npl);
        float crease = saturate((dot(n, npl) - 0.5) / 0.4);
        // The window reaches past the screen's border there, and what it reads out there repeats the border's depth, which flattens the
        // fitted plane and turns its normal to the camera: the plane's say fades out over the last window width of the screen.
        float2 em = min(uv, 1.0 - uv) / ((c + 1.0) * px);
        float kPlane = saturate(NormalSmoothTexels / 1.5) * (1.0 - max(thin, geoC.w)) * smoothstep(0.35, 0.75, cov)
                     * lerp(1.0, crease, NormalSmoothEdgeStop) * saturate(min(em.x, em.y));
        n = normalize(lerp(n, npl, kPlane));
    }
    n = normalize(lerp(n, -normalize(pc), thin));

    // Thickness from the silhouette: opposing depth edges along an axis give a screen-space chord estimate (2 sqrt(d1 d2)). It is not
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
        int searchSteps = clamp(SilhouetteSearchSteps, 1, 6);
        float reach = float(int(1) << (searchSteps - 1));   // the last distance searched
        float capPx = 1.1 * ObjectThickness / (min(ThinObjectScale, 1.0) * PixelAngleT(th));
        float capProduct = 0.25 * capPx * capPx;             // d1 x d2 of a chord as long as the cap (and a tenth)
        float dEdge[8];
        // The tangent plane's depth at a pixel is pn / (n . ray), and n . ray is linear across the screen: taken once, then stepped.
        float pn = dot(pc, n);
        float ray0 = pn / zc;
        float2 rayStep = 2.0 * px * th * n.xy;
        [loop]
        for (int k = 0; k < 8; k++)
        {
            float2 dir = (k < 4) ? float2((k == 0) ? 1.0 : ((k == 1) ? -1.0 : 0.0), (k == 2) ? 1.0 : ((k == 3) ? -1.0 : 0.0))
                                 : float2((k == 4 || k == 7) ? 1.0 : -1.0, (k == 4 || k == 6) ? 1.0 : -1.0);
            dEdge[k] = 1e4;
            // The diagonals only when an axis found an edge: a pole at 45 degrees crosses x and y within 1.41 times its width, so on a
            // surface with neither the diagonals find nothing either, and the middle of a wall or floor costs half.
            if (k >= 4 && min(min(dEdge[0], dEdge[1]), min(dEdge[2], dEdge[3])) > 1e3)
                continue;
            float lo = 0.0;                                    // last distance still on the object
            float rayD = dot(dir, rayStep);
            // Past Object Thickness Cap a chord counts as the cap, so an edge farther out than 'far' cannot change what anything reads.
            float far = capProduct / (((k & 1) == 0) ? 1.0 : min(dEdge[max(k - 1, 0)], reach)) * ((k < 4) ? 1.0 : 0.5);
            [loop]
            for (int r = 0; r < searchSteps; r++)
            {
                if (lo >= far)
                    break;
                float dist = float(int(1) << r);
                float2 u = uvc + dir * dist * px;
                float zt = pn / min(ray0 + rayD * dist, -1e-3);    // depth of the tangent plane there
                float zs = GetLinearDepth((floor(u / px + 0.001) + 0.5) * px);
                if (zs > max(zt, zc) + gapZ || zs < min(zt, zc) - gapZ)
                {
                    dEdge[k] = dist;
                    break;
                }
                lo = dist;
            }
            // Bisection between the last distance on the object and the first one past its edge, down to the first pixel past it
            // (the same measure as before, at every pixel instead of every power of two).
            [loop]
            for (int b2 = 0; b2 < 4; b2++)
            {
                if (dEdge[k] > 1e3 || dEdge[k] - lo <= 1.5)
                    break;
                float mid = floor(0.5 * (lo + dEdge[k]));
                float2 u = uvc + dir * mid * px;
                float zt = pn / min(ray0 + rayD * mid, -1e-3);
                float zs = GetLinearDepth((floor(u / px + 0.001) + 0.5) * px);
                if (zs > max(zt, zc) + gapZ || zs < min(zt, zc) - gapZ)
                    dEdge[k] = mid;
                else
                    lo = mid;
            }
        }
        float cx = min(dEdge[0], reach) * min(dEdge[1], reach);
        float cy = min(dEdge[2], reach) * min(dEdge[3], reach);
        float cd = 2.0 * min(dEdge[4], reach) * min(dEdge[5], reach);              // diagonal steps are sqrt(2) pixels each
        float ce = 2.0 * min(dEdge[6], reach) * min(dEdge[7], reach);
        thick = 2.0 * sqrt(min(min(cx, cy), min(cd, ce))) * PixelAngleT(th) * zc;

        // Last frame's estimate on the same surface (GeoPrev keeps the stored thickness in w).
        if (geoWas.z > 0.0 && geoWas.z < SkyDepthThreshold && geoWas.w > 0.0)
        {
            float normalMatch = smoothstep(0.8, 0.95, dot(n, OctDecode(geoWas.xy)));
            float wT = 0.7 * saturate(1.0 - abs(geoWas.z - zc) / (0.02 * zc)) * normalMatch;
            if (wT > 0.0)
                thick = exp(lerp(log(max(thick, 1.0e-6)), log(max(geoWas.w, 1.0e-6)), wT));
        }
    }

    // Light this surface gives a ray that hits it (the GI only: with the GI off this pass only rebuilds the geometry the Occlusion reads).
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
            sumD += WorkToLight(BackBufferWork(uvc + texel * OFFS[t]));   // averaged as light
        float3 avg = LightToWork(sumD / 5.0);
        if (ConvertTonemapper && PickupAfterConversion && !SignalIsHDR())
            avg = ConvertTone(avg);   // rays pick up the converted image
        float3 display = pow(max(avg, 1e-4), PreFilterGamma);
        rawLum = dot(display, LUMA);

        // Lit-surface and emitter weighting. The surface weight is continuous in the luminance (a saturating curve, half
        // weight at the threshold), so a small change in shading from wind, the camera or a moving character can never flip
        // a pixel between 'source' and 'not a source' (that cliff made grass tips glow and their bases go dark).
        float surfaceWeight = rawLum / (rawLum + ExposedBounceThreshold(tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x) + 1.0e-4);
        // Peak channel as well as luma, so a saturated neon or flame counts; and only what stands out from the scene.
        float peak = max(display.r, max(display.g, display.b));
        float metric = max(rawLum, 0.7 * peak);
        float emitterFactor = EmitterFactor(metric) * EmitterContrast(peak, tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x);
        rawLum = lerp(rawLum, metric, emitterFactor);      // handed on in alpha: what the later emitter tests read
        float lamp = lerp(1.0, EmitterBoost, emitterFactor * EmitterBrightnessInfluence);
        float gain = 1.0;
        // HDR Light Pickup: bright sources keep (part of) the range the SDR image squeezed out of them.
        if (HDRPickupBoost > 0.0)
            gain *= lerp(1.0, PickupExpansion(avg), HDRPickupBoost);
        float3 seen = WorkToLight(display);
        // The cap comes after every gain: it limits the light that is handed on, whatever made it bright. Before the gains, a boosted
        // lamp left the cap behind by the whole boost.
        // Where the picture is at the top of its range (a flame, a lamp) the true brightness is already lost, so the boost there is
        // not compressed again: there the knee moves with it and knee(boost * L) becomes boost * knee(L). Elsewhere it is unchanged.
        float nearClip = smoothstep(0.75, 0.95, peak);
        light = SoftKnee(EmitterColor(seen, emitterFactor) * (gain * lamp), MaxSampleLuminance * lerp(1.0, lamp, nearClip)) * surfaceWeight;

        // Relit pickup. Where last frame's GI is known for this surface, the light it hands on is built from what this effect
        // knows instead of from the game's baked lighting: reflectance (the pixel's hue and its detail relative to the plane-local
        // average, so the slowly-changing baked lighting is divided out) times the light that reached the spot last frame (the
        // sources and bounces on screen, and the sky through the cascades' visibility). Emitters and bright, directly lit
        // surfaces keep the image: direct light is in the image but not in the GI. Relit Pickup Bias blends the two.
        if (RelitBias > 0.0 && zc < SkyDepthThreshold)
        {
            float4 flR = tex2Dlod(sFlow0, float4(uv, 0, 0));
            float2 uvR = HistoryUV(uvc, flR.xy);
            if (all(uvR > 0.0) && all(uvR < 1.0))
            {
                float4 gpR = tex2Dlod(sHist, float4(uvR, 0, 0));
                float wR = saturate(1.0 - RelDepth(gpR.a, zc) / 0.1) * exp(-max(flR.z - 0.01, 0.0) * MotionRejection);
                if (wR > 1.0e-3 && !IsBad(gpR.rgb))
                {
                    float reflectance;
                    // Plane-local average of the image luminance (depth-weighted ring), to take the baked lighting out.
                    static const float2 RING[8] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                                                    float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(0.7071, -0.7071), float2(-0.7071, -0.7071) };
                    // Reflectance detail is a ratio of light, not of encoded values (those flatten it by the display gamma).
                    float lumC = LumToLight(tex2Dlod(sLuma, float4(uvc, 0, 0)).r);
                    float sumL = lumC;
                    float sumW = 1.0;
                    [unroll]
                    for (int q = 0; q < 8; q++)
                    {
                        float2 uq = clamp(uvc + RING[q] * (RelitDetailRadius * RC_DIV) * px, px, 1.0 - px);
                        // Same surface = near the fitted plane at that spot (a grazing floor's depth runs away from the centre's).
                        float zq = (cov > 0.5) ? rcp(max(z0 + dot(float2(a, b), (uq - uv) / px), 1.0e-6)) : zc;
                        float wq = exp(-RelDepth(GetLinearDepth(uq), zq) * 12.0);
                        sumL += LumToLight(tex2Dlod(sLuma, float4(uq, 0, 0)).r) * wq;
                        sumW += wq;
                    }
                    float detail = lerp(1.0, clamp(lumC / max(sumL / sumW, 1.0e-4), 0.25, 2.5), RelitDetail);
                    reflectance = clamp(RelitReflectance * detail, 0.02, 0.9);   // below 1, or two relit walls never settle

                    float3 E = PhysicalGI(Clean(tex2Dlod(sHistLin, float4(uvR, 0, 0)).rgb));
                    float3 tint = SurfaceChroma(seen, dot(seen, LUMA), E, reflectance);   // the GI's own colour divided out (no compounding)
                    float3 relit = SoftKnee(tint * reflectance * E, MaxSampleLuminance);

                    float keep = max(emitterFactor, smoothstep(0.25, 0.7, rawLum) * RelitKeepBright);
                    light = lerp(light, relit, RelitBias * (1.0 - keep) * wR);
                }
            }
        }
    }

    else
        rawLum = pow(max(tex2Dlod(sLuma, float4(uvc, 0, 0)).r, 1e-4), PreFilterGamma);   // the Occlusion's emitter test reads it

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
    if (!MultibounceOn() || !SceneHasDepth())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }                                   // read only while the multibounce is on
    float zc = GeoDepth(uv);
    if (zc >= SkyDepthThreshold)
        return float4(0, 0, 0, 0);
    float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 uvH = HistoryUV(uv, fl.xy);
    if (any(uvH <= 0.0) || any(uvH >= 1.0))
        return float4(0, 0, 0, 0);
    // Last frame's accumulated GI gathered at two ranges, like two rough cascades: the centre and four near taps at the map's own
    // texel size, four far taps two mips wider. Each tap keeps only the surface at this depth, so the light stays on its side of an
    // edge; rgb and weight are summed together (premultiplied), so colour and energy survive the gaps and the later mips.
    static const float2 OFF[9] = { float2(0, 0), float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                            float2(3, 3), float2(-3, 3), float2(3, -3), float2(-3, -3) };
    const float lodNear = log2(float(CRCGI_SECONDARY_DIVISOR));
    float2 texel = 1.0 / float2(SEC_W, SEC_H);
    float3 sum = float3(0, 0, 0);
    float ws = 0.0;
    [unroll]
    for (int k = 0; k < 9; k++)
    {
        bool wide = k > 4;
        float2 uvT = uvH + OFF[k] * texel;
        float lodT = wide ? min(lodNear + 2.0, 4.0) : lodNear;
        float zT = tex2Dlod(sHist, float4(uvT, 0, 0)).a;
        float w = ((k == 0) ? 0.32 : (wide ? 0.07 : 0.10)) * saturate(1.0 - RelDepth(zT, zc) / (wide ? 0.25 : 0.1));
        if (any(uvT <= 0.0) || any(uvT >= 1.0))
            w = 0.0;
        sum += Clean(tex2Dlod(sHistLin, float4(uvT, 0, lodT)).rgb) * w;
        ws += w;
    }
    float conf = exp(-max(fl.z - 0.01, 0.0) * MotionRejection);
    return float4(sum * conf, ws);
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
    float4 uv4 = float4((float2(texel) + 0.5) / CascadeAtlasSize(level), 0, 0);
    if (level <= 1) return tex2Dlod(sHC1, uv4);
    if (level == 2) return tex2Dlod(sHC2, uv4);
    if (level == 3) return tex2Dlod(sHC3, uv4);
    if (level == 4) return tex2Dlod(sHC4, uv4);
#if CRCGI_CASCADES >= 7
    if (level == 6) return tex2Dlod(sHC6, uv4);
#endif
#if CRCGI_CASCADES >= 8
    if (level == 7) return tex2Dlod(sHC7, uv4);
#endif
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
    int2 maxProbe = int2(ProbeTableSize(level)) - 1;
    int2 i0 = int2(r.xy);
    h = float4(rc_float4(FetchHistCell(level, clamp(i0, int2(0, 0), maxProbe) * N + p.cell)) * rc_float(w.x)
             + rc_float4(FetchHistCell(level, clamp(i0 + int2(1, 0), int2(0, 0), maxProbe) * N + p.cell)) * rc_float(w.y)
             + rc_float4(FetchHistCell(level, clamp(i0 + int2(0, 1), int2(0, 0), maxProbe) * N + p.cell)) * rc_float(w.z)
             + rc_float4(FetchHistCell(level, clamp(i0 + int2(1, 1), int2(0, 0), maxProbe) * N + p.cell)) * rc_float(w.w));
    if (IsBad(h.rgb))
        return 0.0;
    return r.z;
}

// Per-cascade temporal accumulation of the accumulated cascades (Far Cascades: Accumulate From). The farther the cascade, the
// more frames (CascadeFrames). New light (a rise much larger than the noise)
// is let through faster so a lamp switched on does not take a second to reach the far range.
float4 CascadeTemporal(int level, ProbeInfo p, float4 cur)
{
    if (!CascadeAccumulates(level))
        return cur;
    float4 h;
    float trust = CascadeHistory(level, p, h);
    if (trust <= 0.0)
        return cur;
    float frames = CascadeFrames(level);
    float lightGuard = TemporalLightGuard * PerCascade(CascadeGuardNear, CascadeGuardFar, level);
    float lc = dot(cur.rgb, LUMA), lp = dot(h.rgb, LUMA);
    float lsum = abs(lc) + abs(lp) + 0.002;
    float rise = max(lc - lp, 0.0) / lsum;
    float guard = saturate(1.0 - rise / max(lightGuard * 4.0, 1.0e-3));
    // Light that moved away: a different colour at the same brightness (an NPC's clothes dragged over the ground) or light gone. A
    // cell is the mean of 1 to 4 rays, so each step counts only beyond a margin of a quarter of the brightness. A drop is measured
    // against the history's own brightness and is not excused by escaped rays, so stale bright light leaves a dark surface at once.
    float2 chC = float2(0.5 * (cur.r - cur.b), 0.25 * (2.0 * cur.g - cur.r - cur.b));
    float2 chH = float2(0.5 * (h.r - h.b), 0.25 * (2.0 * h.g - h.r - h.b));
    float chroma = max(abs(chC.x - chH.x) + abs(chC.y - chH.y) - 0.25 * lsum, 0.0) / lsum;
    float drop = max(lp - lc - 0.25 * lsum, 0.0) / max(lp, 1.0e-4);
    float tol = max(lightGuard * 2.0, 1.0e-3);
    guard *= saturate(1.0 - chroma / tol) * saturate(1.0 - drop / (0.5 * tol));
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
    if (!GIPassOn()) \
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); } \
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
        result = MergeInterval(LEVEL, r, parent); \
    } \
    return CascadeTemporal(LEVEL, p, result); \
}

// The top cascade: escaped rays have no parent, they add visibility only.
#define CRCGI_DEFINE_TOP_CASCADE(NAME, LEVEL) \
float4 NAME(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target \
{ \
    if (!GIPassOn()) \
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); } \
    ProbeInfo p = SetupProbe(LEVEL, uv); \
    if (!p.ok) \
        return float4(0, 0, 0, 1); \
    float4 hSkip; \
    if (CascadeSkip(LEVEL, p, hSkip)) \
        return hSkip; \
    return CascadeTemporal(LEVEL, p, TraceCell(LEVEL, p)); \
}

#if CRCGI_CASCADES >= 8
CRCGI_DEFINE_TOP_CASCADE(PS_Cascade7, 7)
CRCGI_DEFINE_CASCADE(PS_Cascade6, 6, MergeParent_6)
#elif CRCGI_CASCADES == 7
CRCGI_DEFINE_TOP_CASCADE(PS_Cascade6, 6)
#endif
#if CRCGI_CASCADES >= 7
CRCGI_DEFINE_CASCADE(PS_Cascade5, 5, MergeParent_5)
#elif CRCGI_CASCADES == 6
CRCGI_DEFINE_TOP_CASCADE(PS_Cascade5, 5)
#endif
#if CRCGI_CASCADES >= 6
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
    if (!GIPassOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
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
        result = MergeInterval(0, r, parent);
    }
    return result;
}

// ----------------------------------------------------------------------------
// Gather: integrate cascade 0 for the texel's neighbourhood -> GI
// ----------------------------------------------------------------------------

float4 FetchCAny(int level, int2 texel)
{
    float4 uv4 = float4((float2(texel) + 0.5) / CascadeAtlasSize(level), 0, 0);
    if (level <= 0) return tex2Dlod(sC0, uv4);
    if (level == 1) return tex2Dlod(sC1, uv4);
    if (level == 2) return tex2Dlod(sC2, uv4);
    if (level == 3) return tex2Dlod(sC3, uv4);
    if (level == 4) return tex2Dlod(sC4, uv4);
#if CRCGI_CASCADES >= 7
    if (level == 6) return tex2Dlod(sC6, uv4);
#endif
#if CRCGI_CASCADES >= 8
    if (level == 7) return tex2Dlod(sC7, uv4);
#endif
    return tex2Dlod(sC5, uv4);
}

// Debug: what ONE cascade sees on its own interval (the cascades skip merging while this is on).
float4 DebugCascade(int level, float2 tc)
{
    int N = CascadeTile(level);
    float2 gp = (tc - 0.5 * float(N)) / float(N);
    int2 i0 = int2(floor(gp));
    float2 f = gp - float2(i0);
    int2 maxProbe = int2(ProbeTableSize(level)) - 1;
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
    return float4(rad, vis);                 // Hit Coverage is shown from the alpha
}

// Screen statistics, from a 16 x 9 grid of the geometry, once per frame:
//  x = the log-average brightness of the surfaces in view (the pick-up buffer's alpha = display luminance), the reference of the Dark
//      Area Threshold: 'dark' means dark compared to the rest of the screen;
//  y = 0 on a flat picture (no depth range over the whole grid, SceneHasDepth), else 1;
//  z = the median depth of the surfaces in view, found between 0.0025 and 0.04 (1 = farther), for the automatic depth tolerances.
//  w = the depth polarity: how much farther the top rows are than the bottom rows (negative on a picture whose depth is upside down),
//      plus 2 when a fifth of the grid or more reads depth 0 (a reversed depth buffer). The add-ons read it back for their depth check.
// It runs while the GI or the Occlusion is on (both read y and z).
static const float SCENE_DEPTH_STEP0 = 0.0025;   // the median is placed between steps doubling from here to 0.04

// The median depth from how many of n surfaces lie nearer than 0.0025, 0.005, 0.01, 0.02 (below) and 0.04 (below4), interpolated
// in log depth between the steps it falls between.
float SceneMedianDepth(float4 below, float below4, float n)
{
    float halfN = 0.5 * n;
    if (n < 0.5 || below4 < halfN)
        return 1.0;
    float c[5] = { below.x, below.y, below.z, below.w, below4 };
    if (c[0] >= halfN)
        return SCENE_DEPTH_STEP0;
    float m = 1.0;
    [unroll]
    for (int k = 4; k >= 1; k--)
    {
        if (c[k] >= halfN && c[k - 1] < halfN)
            m = SCENE_DEPTH_STEP0 * exp2(float(k - 1) + (halfN - c[k - 1]) / max(c[k] - c[k - 1], 1.0e-6));
    }
    return m;
}

// One grid point's share of the depth counts: 1 where its depth is nearer than each step.
float4 SceneDepthBelow(float z, out float below4)
{
    below4 = (z < SCENE_DEPTH_STEP0 * 16.0) ? 1.0 : 0.0;
    return float4(z < SCENE_DEPTH_STEP0, z < SCENE_DEPTH_STEP0 * 2.0, z < SCENE_DEPTH_STEP0 * 4.0, z < SCENE_DEPTH_STEP0 * 8.0);
}

// The depth buffer's orientation, for the add-ons' check of RESHADE_DEPTH_INPUT_IS_REVERSED / _IS_UPSIDE_DOWN (nothing in the effect
// reads it): the mean depth of the top third of the 16 x 9 samples minus the bottom third's (the sky and the distance are usually at
// the top, the ground near the camera at the bottom), plus 2 when more than a fifth of the samples sit at depth 0 (a reversed buffer
// read the wrong way round puts its far plane, the sky, there).
float DepthPolarity(float zTop, float zBottom, float nZero)
{
    return clamp((zTop - zBottom) / 48.0, -0.99, 0.99) + ((nZero > 28.8) ? 2.0 : 0.0);
}

float4 PS_LumStats(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
    float sum = 0.0;
    float cnt = 0.0;
    float zMin = 1.0, zMax = 0.0;
    float4 below = float4(0, 0, 0, 0);
    float below4 = 0.0;
    float zTop = 0.0, zBottom = 0.0, nZero = 0.0;
    [loop]
    for (int j = 0; j < 9; j++)
    {
        [loop]
        for (int i = 0; i < 16; i++)
        {
            float2 su = (float2(float(i), float(j)) + 0.5) / float2(16.0, 9.0);
            float z = tex2Dlod(sGeoN, float4(su, 0, 0)).z;
            float zl = GetLinearDepth(su);
            zTop += (j < 3) ? zl : 0.0;
            zBottom += (j >= 6) ? zl : 0.0;
            nZero += (zl <= 1.0e-5) ? 1.0 : 0.0;
            zMin = min(zMin, z);
            zMax = max(zMax, z);
            if (z < SkyDepthThreshold)
            {
                float lumLog = log(tex2Dlod(sRad, float4(su, 0, 0)).a + 0.002);
                sum += lumLog;
                cnt += 1.0;
                float b4;
                below += SceneDepthBelow(z, b4);
                below4 += b4;
            }
        }
    }
    float l = (cnt > 0.5) ? exp(sum / cnt) - 0.002 : 0.1;
    return float4(max(l, 0.002), (zMax - zMin > 1.0e-4) ? 1.0 : 0.0, SceneMedianDepth(below, below4, cnt), DepthPolarity(zTop, zBottom, nZero));
}

// Burley diffuse (Disney's principled model, 2012), relative to Lambert (which is 1), for the light of one probe cell:
//   f = (1 + (F90 - 1) (1 - NoL)^5) (1 + (F90 - 1) (1 - NoV)^5),   F90 = 0.5 + 2 LoH^2 roughness.
// A cell is a quarter of the hemisphere, not one direction, and the direction at its middle (NoL = 0.87) has no grazing light at all,
// (1 - NoL)^5 = 0.00004: taken there, the light side of the model vanished. Its cosine-weighted mean over the cell is 1/21 (all four cells
// cover the same angles to the normal). Divided so a surface seen head-on reflects as much in total as with Lambert (mean LoH^2 = 5/6).
// Rough surfaces get brighter toward grazing views, most where the light comes from behind the camera, smooth ones darker.
rc_float BurleyDiffuse(rc_float fv5, rc_float LoH, rc_float rough)
{
    const rc_float one = rc_float(1.0), fl5 = rc_float(0.047619);
    rc_float g90 = rc_float(2.0) * LoH * LoH * rough - rc_float(0.5);
    return (one + g90 * fl5) * (one + g90 * fv5) * rcp(rc_float(0.9762) + rc_float(0.07937) * rough);
}

// The roughness of the surface under a probe, from Diffuse Roughness and what the picture and the depth show of it (Roughness From
// Detail). The picture holds no roughness, so this is an estimate from two things that go with it:
//  - relief finer than the probe, which scatters like roughness: the spread of the normals around it widens the lobe,
//    alpha^2 + 2 variance (Kaplanyan 2016, Tokuyoshi and Kaplanyan 2019), alpha = roughness^2;
//  - fine grain in the picture on one surface (stone, soil, bark, cloth) against none (paint, metal, polished floors).
float SurfaceRoughness(float2 uv, float3 n)
{
    if (RoughnessDetail <= 0.0)
        return DiffuseRoughness;
    float z = tex2Dlod(sGeoN, float4(uv, 0, 0)).z;
    float l0 = tex2Dlod(sLuma, float4(uv, 0, 0)).r;
    float3 nSum = n;
    float ws = 1.0;
    float4 lv = 0.0, wv = 0.0;               // the four neighbours: -x, +x, -y, +y
    [unroll]
    for (int i = 0; i < 4; i++)
    {
        float2 u = uv + ((i < 2) ? float2(float(2 * i - 1), 0.0) : float2(0.0, float(2 * i - 5))) / RC_SIZE;
        float4 g = tex2Dlod(sGeoN, float4(u, 0, 0));
        float l = tex2Dlod(sLuma, float4(u, 0, 0)).r;
        float w = saturate(1.0 - 20.0 * RelDepth(g.z, z));
        nSum += OctDecode(g.xy) * w;
        lv[i] = l;
        wv[i] = w;
        ws += w;
    }
    float spread = 1.0 - saturate(length(nSum) / ws);
    // Grain is what bends along both axes (second differences): a shadow edge bends along one only and a lighting gradient along
    // none, so neither reads as a rough material.
    float2 bend = float2(abs(lv.x + lv.y - 2.0 * l0) / (lv.x + lv.y + 2.0 * l0 + 0.08), abs(lv.z + lv.w - 2.0 * l0) / (lv.z + lv.w + 2.0 * l0 + 0.08));
    float grain = 2.0 * min(bend.x * min(wv.x, wv.y), bend.y * min(wv.z, wv.w));
    float seen = DiffuseRoughness * lerp(0.6, 1.4, saturate(grain * 8.0));
    seen = sqrt(sqrt(seen * seen * seen * seen + min(4.0 * spread, 0.36)));
    return lerp(DiffuseRoughness, saturate(seen), RoughnessDetail);
}

// Per cascade-0 probe: average of its cells, computed once per probe so the gather does not repeat it for every
// pixel and neighbouring probe.

#if CRCGI_FUSE_PROBE0
groupshared float4 Probe0Color[64];
#endif

void PS_ProbeAvg0(float4 pos : SV_Position, float2 uv : TexCoord, out float4 avgA : SV_Target0, out float4 avgB : SV_Target1)
{
    if (!GIPassOn())
        { CRCGI_Discarded = true; avgA = float4(0, 0, 0, 0); avgB = float4(0, 0, 0, 0); return; }
    int2 idx = clamp(int2(floor(uv * P0_SIZE)), int2(0, 0), int2(RC_P0_W - 1, RC_P0_H - 1));
    bool skyOn = ProcessSkyColor && DbgView() != 2 && GBView() != 8;

    float3 nQ = float3(0, 0, -1);
    float3 T = float3(1, 0, 0);
    float3 B = float3(0, 1, 0);
    float3 V = float3(0, 0, -1);
    bool burley = DiffuseModel == 1;
    float rough = 0.0, fv5 = 0.0;
    if (skyOn || burley)
    {
        float4 g0 = FetchPTG(0, idx);
        nQ = OctDecode(tex2Dlod(sGeoN, float4(g0.xy, 0, 0)).xy);   // the probe's own normal
        BuildFrame(nQ, T, B);
        V = -normalize(ViewPos(g0.xy, 1.0));
        if (burley)
        {
            rough = SurfaceRoughness(g0.xy, nQ);
            fv5 = pow(1.0 - saturate(dot(nQ, V)), 5.0);
        }
    }

    float3 pr = float3(0, 0, 0);
    float pv = 0.0;     // transmittance
    float ps = 0.0;
    float3 psc = float3(0, 0, 0);
    float pf = 0.0;     // what ps would be with nothing in the way
    bool mapOn = skyOn && SkyMapOn;
    float3 tint = tex2Dlod(sSkyA, float4(0.5, 0.5, 0, 0)).rgb;
    // Burley: a broad highlight lobe about the mirrored view, from the same cells.
    float3 R = 2.0 * dot(nQ, V) * nQ - V;
    float3 glint = float3(0, 0, 0);
    float glintW = 0.0;
    [unroll]
    for (int k = 0; k < RC_BASE_TILE * RC_BASE_TILE; k++)
    {
        int2 cell = int2(k % RC_BASE_TILE, k / RC_BASE_TILE);
        int2 tcell = idx * RC_BASE_TILE + cell;
#if CRCGI_FUSE_PROBE0
        uint2 local = uint2(tcell) % 8u;
        uint lane = local.y * 8u + local.x;
        float4 v = Probe0Color[lane];
#else
        float4 v = FetchC0(tcell);
#endif
        pv += v.a;
        float3 Dk = float3(0, 0, -1);
        float fd = 1.0;
        if (skyOn || burley)
            Dk = DirFromXi((float2(cell) + 0.5) / float(RC_BASE_TILE), nQ, T, B);
        if (burley)
            fd = BurleyDiffuse(rc_float(fv5), rc_float(saturate(dot(Dk, normalize(Dk + V)))), rc_float(rough));
        pr += v.rgb * fd;
        if (burley)
        {
            float gw = pow(max(dot(Dk, R), 1.0e-3), lerp(8.0, 2.0, rough));
            glint += v.rgb * gw;
            glintW += gw;
        }
        if (skyOn)
        {
            float sw = v.a * SkyDirWeight(Dk) * fd;
            ps += sw;
            pf += SkyDirWeight(Dk) * fd;
            if (mapOn && sw > 0.0)
                psc += sw * SkyDirectionalTint(Dk, tint);   // the sky where this direction points
        }
    }
    if (skyOn && ps > 1.0e-5)
    {
        // The sky a place is open to: what the merged cascades found (big overhangs, hallways), and at most what the occlusion's broad
        // stage found open right above it (eaves and ledges finer than the probes). Merge Sky Occlusion Tolerance is the
        // covered share that does not count yet.
        float open = 1.0;
        if (OcclusionOn() && BroadRangeTexels > 0.0 && BroadStrength > 0.0)
        {
            float2 puv = FetchPTG(0, idx).xy;                // the occlusion has already run for this frame
            open = 0.0;
            [unroll]
            for (int q = 0; q < 4; q++)              // the occlusion's directions turn from texel to texel: a 4 x 4 average
                open += 0.25 * tex2Dlod(sContactSky, float4(puv + (float2(q % 2, q / 2) * 2.0 - 1.0) / CT_SIZE, 0, 0)).r;
        }
        float seen = min(ps / max(pf, 1.0e-5), open);
        float keep = saturate(seen / max(1.0 - MergeSkyTolerance, 0.01)) * pf / ps;
        ps *= keep;
        psc *= keep;
    }
    float inv = 1.0 / float(RC_BASE_TILE * RC_BASE_TILE);
    float3 lit = pr * inv;
    // A blend, not an addition: the lobe takes the place of part of the diffuse light (at most a quarter, on a smooth surface).
    if (burley && glintW > 1.0e-5)
        lit = lerp(lit, glint / glintW, 0.25 * saturate(1.0 - rough));
    avgA = float4(lit, pv * inv);
    avgB = float4(ps * inv, psc * inv);
}

float4 PS_Gather(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIPassOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
    float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
    float3 n = OctDecode(g.xy);
    float depth = g.z;

    float fade = GetDistanceFade(depth);
    if (depth >= SkyDepthThreshold || fade <= 0.001)
        return float4(0, 0, 0, 1);

    float2 tc = uv * RC_GRID;   // continuous probe grid texel coords
    if (CascadeDebugLevel > 0)
        return DebugCascade(CascadeDebugLevel - 1, tc);

    // Cascade-0 probes sit at tile*i + tile/2. Tent weights over a 2x2 (bilinear) or 4x4 probe
    // neighbourhood, always edge-aware.
    float2 gp = (tc - 0.5 * float(RC_BASE_TILE)) / float(RC_BASE_TILE);
    int2 i0 = int2(floor(gp));
    float2 f = gp - float2(i0);
    int2 maxProbe = int2(P0_SIZE) - 1;
    int span = (GatherSmoothing > 0.001) ? 4 : 2;
    int start = (span == 4) ? -1 : 0;
    float tentR = 1.0 + GatherSmoothing;
    float2 th = TanHalf();                         // once, not per probe tap (ProbeWeight)
    float foot = TexelSizeT(depth, th) * ProbeSpacing(0);
    bool skyOn = ProcessSkyColor && DbgView() != 2 && GBView() != 8;

    float4 rad4 = float4(0, 0, 0, 0);                    // light and transmittance
    float4 sky4 = float4(0, 0, 0, 0);                    // sky-weighted transmittance and sky colour
    float ws = 0.0;
    float fill = InterpolationAmount(0);                 // Interpolation of the nearest cascade (InterpolationGap)
    float4 even = float4(0, 0, 0, 0);
    float2 lums = float2(0.0, 0.0);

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
            float same = ProbeWeight(n, depth, uv, gP, tG.xy, ProbeDepthSharpness, foot, th) + 1e-5;
            float w = wb * same;

            float2 puv = (float2(idx) + 0.5) / P0_SIZE;
            float4 a0 = tex2Dlod(sP0A, float4(puv, 0, 0));
            rad4 += a0 * w;
            if (fill > 0.0)
            {
                float we = same * saturate(2.0 * wb);           // fades out at the border of the neighbourhood (FillGaps)
                float l = dot(a0.rgb, LUMA);
                even += float4(a0.rgb, 1.0) * we;
                lums += float2(l, l * l) * we;
            }
            if (skyOn)
                sky4 += tex2Dlod(sP0B, float4(puv, 0, 0)) * w;
            ws += w;
        }
    }
    ws = max(ws, 1e-12);
    float3 rad = rad4.rgb / ws;
    if (fill > 0.0)
        rad = lerp(rad, even.rgb / max(even.a, 1.0e-6), InterpolationGap(lums.x / max(even.a, 1.0e-6), lums.y / max(even.a, 1.0e-6), fill));
    float visBin = rad4.a / ws;
    float visSky = sky4.r / ws;
    float3 visSkyCol = sky4.gba / ws;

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
        gi += skyTint * (SkyColorInfluence * sv * edge);        // linear light, like everything it is added to
    }

    return float4(Finite(gi * fade), visBin);
}

// ----------------------------------------------------------------------------
// Denoise: separable and edge-aware, at the GI's own resolution. It reads the gathered GI directly
// (unless Temporal Accumulation is on), so this is the main smoothing of the raw GI.
// ----------------------------------------------------------------------------

// Weight of a denoise tap at 'su' for the centre texel (P, N, z). 'foot' = max(TexelSize(z) * 1.5, 1e-6)
// and 'th' = TanHalf() are per-pixel constants passed in by the caller.

#if CRCGI_TILE_ATROUS
groupshared float4 AtrousColorTile[256];
groupshared float4 AtrousGeometryTile[256];
static bool AtrousUseTile = false;
static int AtrousTileCenter = 0;
static float2 AtrousCenterUV = 0;

void PrepareAtrousTile(int iteration, uint2 id, uint2 lane, uint gi)
{
    if (DenoiseDepthScale != 0.0 || DenoiseStep != 1.0)
        return;
    AtrousUseTile = true;
    AtrousTileCenter = (int(lane.y) + 4) * 16 + int(lane.x) + 4;
    AtrousCenterUV = (float2(id) + 0.5) / RC_SIZE;
    int2 base = int2(id - lane) - 4;
    for (uint i = gi; i < 256u; i += 64u)
    {
        int2 p = base + int2(i & 15u, i >> 4u);
        float2 uv = (float2(p) + 0.5) / RC_SIZE;
        AtrousColorTile[i] = iteration == 0 ? tex2Dlod(sTALin, float4(uv, 0, 0))
                                            : tex2Dlod(sDenTmp, float4(uv, 0, 0));
        AtrousGeometryTile[i] = tex2Dlod(sGeoN, float4(uv, 0, 0));
    }
    GroupMemoryBarrierWithGroupSync();
}

int AtrousTileIndex(float2 uv)
{
    int2 o = int2(round((uv - AtrousCenterUV) * RC_SIZE));
    return AtrousTileCenter + o.y * 16 + o.x;
}
#endif

float4 AtrousGeometryTap(float2 uv)
{
    float4 value;
#if CRCGI_TILE_ATROUS
    if (AtrousUseTile)
        value = AtrousGeometryTile[AtrousTileIndex(uv)];
    else
#endif
        value = tex2Dlod(sGeoN, float4(uv, 0, 0));
    return value;
}

rc_float DenoiseTapWeight(float3 P, float3 N, rc_float3 Nrc, float z, float foot, float2 th, float2 su)
{
    float4 gS = AtrousGeometryTap(su);
    if (gS.z >= SkyDepthThreshold)   // sky tap: depth term is 0
        return rc_float(0.0);

    float depthTerm;
    if (DenoiseDepthMode == 0)
    {
        float d = dot(ViewPosT(su, gS.z, th) - P, N) / foot;
        depthTerm = exp(-d * d * DenoiseDepthSharpness * CascadeEdgeNear.x);
    }
    else if (DenoiseDepthMode == 1)
        depthTerm = exp(-RelDepth(gS.z, z) * 24.0 * DenoiseDepthSharpness * CascadeEdgeNear.x);
    else
        depthTerm = exp(-abs(gS.z - z) * 64.0 * DenoiseDepthSharpness * CascadeEdgeNear.x);

    return rc_float(depthTerm) * PowNRc(saturate(dot(Nrc, rc_float3(OctDecode(gS.xy))) * rc_float(0.75) + rc_float(0.25)), DenoiseNormalPower);
}

// The edge stop sees colour as well as brightness (YCoCg difference, chroma at half weight), so a red bounce next to a green one
// of the same brightness is not blended. The noise margin is the same: 4 sigma of the pixel's own luminance noise.
// invDenom = DenoiseColorScale(centre, sigma), once per pixel.
float DenoiseColorScale(float3 ctr, float sigma)
{
    return 1.0 / ((4.0 * sigma + 0.05 * dot(ctr, LUMA) + 1.0e-4) * max(DenoiseBlurStrength * CascadeBlurNear.x, 0.02));
}
rc_float DenoiseColorWeight(rc_float3 tap, rc_float3 ctr, float invDenom)
{
    rc_float3 d = tap - ctr;                             // the difference is linear in the colour: taken once for all three axes
    rc_float dY = abs(dot(d, rc_float3(LUMA)));
    rc_float dC = abs(rc_float(0.5) * (d.r - d.b)) + abs(rc_float(0.5) * d.g - rc_float(0.25) * (d.r + d.b));
    return rc_float(lerp(1.0, exp(-float(dY + rc_float(0.5) * dC) * invDenom), saturate(DenoiseVarianceGuide)));
}

// Luminance edge stop of a tap: steep where the neighbourhood is clean, relaxed where it is noisy (SVGF).
float DenoiseLumWeight(float lTap, float lCenter, float sigma)
{
    float denom = (4.0 * sigma + 0.05 * lCenter + 1.0e-4) * max(DenoiseBlurStrength * CascadeBlurNear.x, 0.02);
    return lerp(1.0, exp(-abs(lTap - lCenter) / denom), saturate(DenoiseVarianceGuide));
}

void PS_TemporalRaw(float4 pos : SV_Position, float2 uv : TexCoord,
                    out float4 ta : SV_Target0, out float4 mom : SV_Target1, out float4 ageOut : SV_Target2)
{
    if (!GIPassOn())
        { CRCGI_Discarded = true; ta = float4(0, 0, 0, 0); mom = float4(0, 0, 0, 0); ageOut = float4(0, 0, 0, 0); return; }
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
    cur *= min(1.0, (nbMean + 3.0 * nbSigma + 0.001) / max(lc, 1.0e-4));   // firefly clamp before anything is accumulated
    lc = dot(cur, LUMA);
    ta = float4(cur, z);
    mom = float4(lc, lc * lc, 0, 1);
    if (!TemporalOn)
        return;

    ageOut = float4(1, 0, 0, 1);
    if (CamStateAt(4).x > 0.5)
        return;
    float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 uvH = HistoryUV(uv, fl.xy);
    if (any(uvH < 0.0) || any(uvH >= 1.0))
        return;

    float3 nCur = OctDecode(tex2Dlod(sGeoN, float4(uv, 0, 0)).xy);
    float guard = max(TemporalDepthGuard, 1e-3);
    const float conf = exp(-max(fl.z - 0.01, 0.0) * MotionRejection);
    // Sub-pixel depth wobble. An upscaler jitters the depth by a fraction of a pixel, and on an edge that moves the depth a texel reads
    // by the whole step; the history's depth then misses this pixel's by more than the guard although it is the same surface. With a
    // still camera and a confident match, a history depth that falls inside the range of this pixel's own 3 x 3 depths (sky left out)
    // is an edge that moved within the pixel, not a new surface: the depth test measures its distance to that range instead of to z,
    // and the normal test eases by the range's width. Where the range is just z (moving camera, no mismatch) both are as before; the
    // neighbours are read only where the centre tap mismatches. The colour is still held by the 3 x 3 clamp below.
    float zLo = z, zHi = z, slack = 0.0;
    {
        float still = (1.0 - smoothstep(0.02, 0.15, CamStateAt(4).y)) * conf;
        float mis = RelDepth(tex2Dlod(sHist, float4(uvH, 0, 0)).a, z) / guard;
        float relax = still * smoothstep(0.2, 0.5, mis);
        if (relax > 0.01)
        {
            float zMin = z, zMax = z;
            [unroll]
            for (int q = 0; q < 8; q++)
            {
                float2 oq = float2((q < 3) ? float(q - 1) : ((q < 5) ? ((q == 3) ? -1.0 : 1.0) : float(q - 6)),
                                   (q < 3) ? -1.0 : ((q < 5) ? 0.0 : 1.0));
                float zq = tex2Dlod(sGeoN, float4(uv + oq * tpx, 0, 0)).z;
                if (zq < SkyDepthThreshold)
                {
                    zMin = min(zMin, zq);
                    zMax = max(zMax, zq);
                }
            }
            zLo = lerp(z, zMin, relax);
            zHi = lerp(z, zMax, relax);
            slack = saturate((zHi - zLo) / (max(z, 1.0e-4) * guard));
        }
    }
    const float nThr = 0.6 - 0.15 * slack;
    float2 gp = uvH * RC_SIZE - 0.5;
    int2 i0 = int2(floor(gp));
    float2 f = gp - float2(i0);
    rc_float3 hSum = rc_float3(0, 0, 0);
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
        float wj = bw.x * bw.y * saturate(1.0 - RelDepth(h4.a, clamp(h4.a, zLo, zHi)) / guard)
                 * saturate((dot(OctDecode(tex2Dlod(sGeoPrev, float4(tuv, 0, 0)).xy), nCur) - nThr) / 0.3);
        if (!IsBad(h4.rgb))
        {
            hSum += rc_float3(h4.rgb) * rc_float(wj);
            mSum += tex2Dlod(sMomPrev, float4(tuv, 0, 0)).rg * wj;
            ageSum += tex2Dlod(sAgePrev, float4(tuv, 0, 0)).r * wj;
            agree += wj;
        }
    }
    if (agree <= 1.0e-4)
        return;
    float3 h = float3(hSum) / agree;
    float2 hMom = mSum / agree;
    const float full = GIFrames();
    const float ageH = clamp(ageSum / agree, 0.0, full);

    float lp = dot(h, LUMA);
    // Noise of this pixel: from the accumulated moments once they exist, from the neighbourhood while the pixel is young.
    float varMom = max(hMom.y - hMom.x * hMom.x, 0.0);
    float varH = lerp(nbSigma * nbSigma, varMom, saturate((ageH - 1.0) / 3.0));
    float dz = 2.5 * sqrt(varH);                       // differences inside the pixel's own noise are not a light change
    float lsum = abs(lc) + abs(lp) + 0.002;
    float rise = max(lc - lp - dz, 0.0) / lsum;        // new light: the history is stale
    float drop = max(lp - lc - dz, 0.0) / lsum;        // light gone: missing data (rays that reached nothing) or a real occluder
    float escaped = raw.a;                             // the cascades' transmittance here
    float tol = max(TemporalLightGuard * CascadeGuardNear.x, 1e-3);
    float lightOk = saturate(1.0 - rise / tol) * saturate(1.0 - drop / (tol * (1.0 + 3.0 * escaped)));
    // A change of colour at the same brightness (a coloured light switched on, a surface changing hue) is a light change too.
    float2 chC = float2(0.5 * (cur.r - cur.b), 0.25 * (2.0 * cur.g - cur.r - cur.b));
    float2 chH = float2(0.5 * (h.r - h.b), 0.25 * (2.0 * h.g - h.r - h.b));
    float chromaStep = max(abs(chC.x - chH.x) + abs(chC.y - chH.y) - 1.5 * sqrt(varH), 0.0) / lsum;
    lightOk *= saturate(1.0 - chromaStep / (2.0 * tol));
    float continuity = saturate(agree) * lightOk;
    float kClamp = lerp(1.25, 8.0, conf);
    float lpC = clamp(lp, nbMean - kClamp * nbSigma - 0.0002, nbMean + kClamp * nbSigma + 0.0002);
    h *= (lp > 1.0e-5) ? lpC / lp : 1.0;
    float trust = lerp(0.5, 1.0, conf) * continuity;
    float w = (1.0 - 1.0 / min(ageH + 1.0, full)) * trust;
    // A thin feature with a slow or still camera keeps half as much history (it ghosts most where nothing else moves); history that
    // passed every guard never drops below one frame's share of the window, so a still picture keeps converging.
    w *= 1.0 - 0.5 * tex2Dlod(sThin, float4(uv, 0, 0)).r * (1.0 - smoothstep(0.1, 0.2, CamStateAt(4).y));
    if (lightOk > 0.5 && agree > 0.5 && ageH >= 1.0)
        w = max(w, 1.0 / full);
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
float4 AtrousCore(float2 uv, Texture2D<float4> src_T, SamplerState src_S, int iter)
{
    // A pass beyond Denoise Iterations writes nothing: the passes alternate between two targets, and the last pass that ran left its
    // result in the one PS_Atrous4 reads (by the parity of the count), so no copy is needed.
    if (!GIPassOn() || iter >= DenoiseIterations)
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
    float4 g = AtrousGeometryTap(uv);
    float z = g.z;
    #if CRCGI_TILE_ATROUS
    float4 c4 = AtrousUseTile ? AtrousColorTile[AtrousTileCenter] : tex2Dlod(src, float4(uv, 0, 0));
#else
    float4 c4 = tex2Dlod(src, float4(uv, 0, 0));
#endif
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
    if (z >= SkyDepthThreshold)
        return float4(c, var);
    // Settled pixel (variance of its mean below 1e-9) in the third pass or later, with Denoise Variance Guide above 0.5: its colour
    // weight already shuts out any tap that differs, so the outer ring of taps (16 of the 24, the widest spacing) adds nothing but
    // reads. Only the inner 3 x 3 is read.
    const bool settled = iter >= 2 && DenoiseVarianceGuide > 0.5 && var < 1.0e-9;

    static const float KERN[3] = { 0.375, 0.25, 0.0625 };   // B3 spline: centre, +-1, +-2
    float sigma = sqrt(max(var, 0.0));
    float3 P = ViewPos(uv, z);
    float3 N = OctDecode(g.xy);
    float2 th = TanHalf();
    float tapFoot = max(TexelSize(z) * 1.5, 1e-6);
    float kernelShrink = 1.0 / (1.0 + z * DenoiseDepthScale);
    float stride = max(DenoiseStep * exp2(float(iter)) * kernelShrink, 0.35);

    rc_float3 crc = rc_float3(c), Nrc = rc_float3(N);
    float colorScale = DenoiseColorScale(c, sigma);
    rc_float3 sum = crc * rc_float(KERN[0] * KERN[0]);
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
            if (!settled || max(abs(dx), abs(dy)) < 2)
            {
                float2 su = uv + float2(dx, dy) * stride * tpx;
#if CRCGI_TILE_ATROUS
                float4 t4 = AtrousUseTile ? AtrousColorTile[AtrousTileIndex(su)] : tex2Dlod(src, float4(su, 0, 0));
#else
                float4 t4 = tex2Dlod(src, float4(su, 0, 0));
#endif
                rc_float3 tc = rc_float3(t4.rgb);
                rc_float k = rc_float(KERN[abs(dx)] * KERN[abs(dy)]);
                rc_float w = k * DenoiseTapWeight(P, N, Nrc, z, tapFoot, th, su) * DenoiseColorWeight(tc, crc, colorScale);
                float vq = (iter == 0) ? var : t4.a;
                sum += tc * w;
                wsum += w;
                vsum += float(w * w) * vq;
            }
        }
    }
    float inv = 1.0 / max(wsum, 1e-6);
    return float4(float3(sum) * inv, vsum * inv * inv);
}

// Interpolation on the finished light (Interpolation Stage: After accumulation, After denoise). Where this pixel's rays found less than
// those around it on the same surface, 'c' takes the light around it: 6 taps spread over a disc of the probe spacing of each cascade that
// is filled, each counting by how much more its rays found. The disc turns from texel to texel and from cascade to cascade: four taps at
// fixed places left and right, above and below drew a cross of copies around every bright object. The hits themselves (Raw's
// transmittance) are only read.
float3 InterpolateLight(float3 c, float2 uv, Texture2D<float4> src_T, SamplerState src_S, int stage)
{
    if (!Interpolation || InterpolationStage != stage)
        return c;
    float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
    float cover = 1.0 - tex2Dlod(sRaw, float4(uv, 0, 0)).a;
    if (g.z >= SkyDepthThreshold || cover > 0.95)
        return c;
    float2 th = TanHalf();
    float3 P = ViewPosT(uv, g.z, th);
    float3 N = OctDecode(g.xy);
    float foot = max(TexelSize(g.z) * 1.5, 1.0e-6);
    float turn = 6.2831853 * frac(52.9829189 * frac(dot(floor(uv * RC_SIZE), float2(0.06711056, 0.00583715))));
    [loop]
    for (int level = CRCGI_CASCADES - 1; level >= 0; level--)
    {
        float amount = PerCascade(InterpolateNear, InterpolateFar, level);
        if (amount <= 0.0)
            continue;
        float2 step = ProbeSpacing(level) / RC_SIZE;
        float3 sum = float3(0, 0, 0);
        float ws = 0.0, most = cover;
        float2 dir = float2(cos(turn + 2.3 * float(level)), sin(turn + 2.3 * float(level)));
        [unroll]
        for (int i = 0; i < 6; i++)
        {
            float2 su = uv + dir * (sqrt((float(i) + 0.5) / 6.0) * 1.3) * step;
            dir = float2(-0.7373688 * dir.x - 0.6754903 * dir.y, 0.6754903 * dir.x - 0.7373688 * dir.y);     // by the golden angle
            if (all(su >= 0.0) && all(su < 1.0))
            {
                float found = 1.0 - tex2Dlod(sRaw, float4(su, 0, 0)).a;
                float w = max(found - cover, 0.0) * float(DenoiseTapWeight(P, N, rc_float3(N), g.z, foot * ProbeSpacing(level), th, su));
                sum += tex2Dlod(src, float4(su, 0, 0)).rgb * w;
                ws += w;
                most = max(most, (w > 1.0e-4) ? found : 0.0);
            }
        }
        if (ws > 1.0e-4)
            c = lerp(c, sum / ws, amount * 0.5 * saturate(1.0 - cover / max(most, 0.02)));
    }
    return c;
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
{
    o = AtrousCore(uv, CRCGI_TEX(sTALin), CRCGI_SMP(sTALin), 0);
    float3 c = InterpolateLight(o.rgb, uv, CRCGI_TEX(sTALin), CRCGI_SMP(sTALin), 1);
    float dl = dot(c - o.rgb, LUMA);
    o = float4(c, o.a + 0.25 * dl * dl);       // what was filled in counts as noise, so the next pass smooths the turn of the taps away
}
void PS_Atrous1(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, CRCGI_TEX(sDenTmp), CRCGI_SMP(sDenTmp), 1); }
void PS_Atrous2(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, CRCGI_TEX(sDenTmp2), CRCGI_SMP(sDenTmp2), 2); }
void PS_Atrous3(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{ o = AtrousCore(uv, CRCGI_TEX(sDenTmp), CRCGI_SMP(sDenTmp), 3); }

// Shape the final GI (the last a-trous pass, when five are requested, runs here). Alpha: the image's luminance, for the upsample.
float4 PS_Atrous4(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GIPassOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
    float3 gi;
    [branch]
    if (DenoiseIterations == 0)
        gi = InterpolateLight(tex2Dlod(sTA, float4(uv, 0, 0)).rgb, uv, CRCGI_TEX(sTALin), CRCGI_SMP(sTALin), max(InterpolationStage, 1));   // both late stages meet here
    else if (DenoiseIterations >= 5)
    {
        float4 filtered = AtrousCore(uv, CRCGI_TEX(sDenTmp2), CRCGI_SMP(sDenTmp2), 4);
        gi = InterpolateLight(filtered.rgb, uv, CRCGI_TEX(sDenTmp2), CRCGI_SMP(sDenTmp2), 2);
    }
    else if ((DenoiseIterations & 1) != 0)
        gi = InterpolateLight(tex2Dlod(sDenTmp, float4(uv, 0, 0)).rgb, uv, CRCGI_TEX(sDenTmp), CRCGI_SMP(sDenTmp), 2);
    else
        gi = InterpolateLight(tex2Dlod(sDenTmp2, float4(uv, 0, 0)).rgb, uv, CRCGI_TEX(sDenTmp2), CRCGI_SMP(sDenTmp2), 2);
    return float4(ShapeGI(gi, uv), tex2Dlod(sLuma, float4(uv, 0, 0)).r);
}

// ----------------------------------------------------------------------------
// Pass: full-resolution geometry. The upsample and the Occlusion work per screen pixel, and their weights need the normal of that very
// pixel: a robust 3 x 3 plane fit (the same fit as everywhere, edges ignored), instead of the 4-tap rebuild each
// of them made for itself. The same 8 taps (plus 4 at 2 pixels) find thin features at full resolution: a pixel in front of both sides
// along one of four axes 1 pixel away, or along x or y 2 pixels away, by 0.3 % of its depth or more (fully thin at 0.9 %). A thin pixel's normal turns
// towards the camera, as in the Prep pass (a rebuilt normal is noise there).
// The result is stored for 1 of every 2 pixels per axis (GEO_W x GEO_H, GeoSource): each texel is computed exactly as before from its
// own pixel's full-resolution neighbours, so the normal, the thin test and the Normal Smoothing Radius (in screen pixels) keep their
// meaning; readers pick the texel on their own surface (GeoFullAt). The silhouettes of the edge anti-aliasing need every pixel and
// have their own full-resolution pass (Edges).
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

#if CRCGI_TILE_GEOFULL
#define GEO_TILE 20
groupshared float GeoTile[GEO_TILE * GEO_TILE];
static int GeoTileCenter = 0;

float GeoTileDepth(int2 offset)
{
    return GeoTile[GeoTileCenter + offset.y * GEO_TILE + offset.x];
}
#endif

float4 PS_GeoFull(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }                                   // read by the GI and the Occlusion only
    uv = (float2(GeoSource(int2(floor(pos.xy)))) + 0.5) / float2(BUFFER_WIDTH, BUFFER_HEIGHT);   // the screen pixel of this texel
#if CRCGI_TILE_GEOFULL
    float z = GeoTileDepth(int2(0, 0));
#else
    float z = GetLinearDepth(uv);
#endif
    if (z >= SkyDepthThreshold)
        return float4(0.0, 0.0, 0.0, z);
    z = max(z, 1e-4);
    float dz[25];
#if CRCGI_TILE_GEOFULL
    [unroll]
    for (int j = -2; j <= 2; ++j)
    {
        [unroll]
        for (int k = -2; k <= 2; ++k)
            dz[(j + 2) * 5 + (k + 2)] = (abs(j) <= 1 && abs(k) <= 1 && (j != 0 || k != 0)) ?
                GeoTileDepth(int2(k, j)) - z : 0.0;
    }
#else
    ReconNormalTaps(uv, z, 1, 1.0, dz);
#endif
    // Reuse depth taps for the one-pixel thin test.              // the 8 neighbours, shared by the fit and the 1-pixel thin test
    float3 n;
    {
        bool edge;
#if CRCGI_TILE_GEOFULL
        float center = rcp(z);
        float slopeX = 0.5 * (rcp(max(z + dz[13], 1e-4)) - rcp(max(z + dz[11], 1e-4)));
        float slopeY = 0.5 * (rcp(max(z + dz[17], 1e-4)) - rcp(max(z + dz[7], 1e-4)));
        float residual = 0.0;
        [unroll]
        for (int y = -1; y <= 1; ++y)
        {
            [unroll]
            for (int x = -1; x <= 1; ++x)
            {
                float inverse = rcp(max(z + dz[(y + 2) * 5 + x + 2], 1e-4));
                residual = max(residual, abs(inverse - (center + slopeX * x + slopeY * y)));
            }
        }
        [branch]
        if (residual <= 0.00015 * center)
            n = NormalFromPlane(uv, ViewPos(uv, z), center, slopeX, slopeY, edge);
        else
#endif
            n = ReconNormalFromTaps(uv, z, tan(SilhouetteAngle * (RC_PI / 180.0)), 1, 1.0, dz, edge);
    }
    // 1 pixel: the opposite neighbours along x, y and the two diagonals (the fit's own taps); 2 pixels: along x and y (4 more taps).
    float ext = 0.0;
    float2 pr[4] = { float2(dz[13], dz[11]), float2(dz[17], dz[7]), float2(dz[18], dz[6]), float2(dz[8], dz[16]) };
    [unroll]
    for (int q = 0; q < 4; q++)
    {
        if (pr[q].x > 0.0 && pr[q].y > 0.0)
            ext = max(ext, min(pr[q].x, pr[q].y));
        if (q < 2)
        {
            float2 o = ((q == 0) ? float2(2, 0) : float2(0, 2)) * CRCGI_PIXEL_SIZE;
#if CRCGI_TILE_GEOFULL
            int2 offset = q == 0 ? int2(2, 0) : int2(0, 2);
            float da = GeoTileDepth(offset) - z;
            float db = GeoTileDepth(-offset) - z;
#else
            float da = GetLinearDepth(uv + o) - z;
            float db = GetLinearDepth(uv - o) - z;
#endif
            if (da > 0.0 && db > 0.0)
                ext = max(ext, min(da, db));
        }
    }
    float thin = saturate((ext / z - 0.003) / 0.006);
    if (SmoothNormals)
        n = SmoothRebuiltNormal(uv, ViewPos(uv, z), n);
    n = normalize(lerp(n, -normalize(ViewPos(uv, z)), thin));
    return float4(OctEncode(n), thin, z);
}

#if CRCGI_EDGE_AA
// Pass: the silhouettes of every screen pixel for the edge anti-aliasing (left and top side), from 7 depth taps.
float4 PS_Edges(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!EdgeAAOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }                                   // read by the edge anti-aliasing only
    if (!SceneHasDepth())
        return float4(0, 0, 0, 0);                 // no depth (a menu, a map): no silhouettes, and no depth read
    float2 px = CRCGI_PIXEL_SIZE;
    float z = GetLinearDepth(uv);
    if (z >= SkyDepthThreshold)
    {
        // Sky: an edge wherever the neighbour to the left or above is not sky.
        return float4((GetLinearDepth(uv - float2(px.x, 0)) < SkyDepthThreshold) ? 1.0 : 0.0,
                      (GetLinearDepth(uv - float2(0, px.y)) < SkyDepthThreshold) ? 1.0 : 0.0, 0.0, 0.0);
    }
    z = max(z, 1e-4);
    // Left edge: right neighbour | this | left | 2 left. Top edge: below | this | above | 2 above.
    return float4(EdgeStep(GetLinearDepth(uv + float2(px.x, 0)), z, GetLinearDepth(uv - float2(px.x, 0)), GetLinearDepth(uv - float2(2.0 * px.x, 0))),
                  EdgeStep(GetLinearDepth(uv + float2(0, px.y)), z, GetLinearDepth(uv - float2(0, px.y)), GetLinearDepth(uv - float2(0, 2.0 * px.y))),
                  0.0, 0.0);
}
#endif
// ----------------------------------------------------------------------------
// Upsample to full resolution: each pixel takes light from the low-res texels on its own surface.
// The receiver normal comes from the tap closest in depth; a thin feature matching none of the
// taps takes that tap's value instead of a blend of other surfaces.
// ----------------------------------------------------------------------------

// Also returns, with the same weights, the local surface brightness (lumW, the cascade-resolution box average of the image, for
// Surface Albedo Response; Den.a carries it, so one fetch serves both).
float3 UpsampleGI(float2 uv, float z, float3 N, out float lumW)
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

    // The receiver normal N is the full-resolution normal of this very pixel (GeoFull: a robust 3 x 3 fit), not the normal of the
    // nearest low-res texel, so the plane test follows the real surface at edges.
    float2 th = TanHalf();
    float3 P = ViewPosT(uv, z, th);
    rc_float3 Nrc = rc_float3(N);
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
        float w = bw.x * bw.y * depthTerm * float(PowNRc(saturate(dot(Nrc, rc_float3(OctDecode(gt[k].xy))) * rc_float(0.75) + rc_float(0.25)), UpsampleNormalPower));   // 32 bits: next to an edge every weight is tiny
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

// One mask per slice. The two stages share the chord fitted by Prep.
// Foreground and background may coexist in one GI pyramid footprint.
// Its far depth is not a back face, so neither stage uses that interval.
bool ContactOn() { return OcclusionOn() && SceneHasDepth(); }   // the occlusion is on and the picture has depth
bool BroadOn()   { return BroadRangeTexels > 0.0 && BroadStrength > 0.0; }

// How much of a place's occlusion is taken away because it is a light source itself (0..1): a lamp, fire, a sunlit spot bright enough to
// count as one (Emitter Threshold), 2 to 6 times brighter in light than the screen's average.
float ContactEmitter(float2 uv)
{
    float lum = tex2Dlod(sRad, float4(uv, 0, 0)).a;
    float ratio = LumToLight(lum) / max(LumToLight(tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x), 1.0e-4);
    return saturate(EmitterFactor(lum) * smoothstep(2.0, 6.0, ratio) * EmitterOcclusionInfluence);
}

// Full-resolution anchor for both the bitmask and the surround, even on odd-sized targets.
float2 ContactAnchor(float2 uv)
{
    int2 cell = int2(uv * CT_SIZE);
    int2 sz = int2(BUFFER_WIDTH, BUFFER_HEIGHT);
    int2 p = ((2 * cell + 1) * sz) / (2 * int2(CT_W, CT_H));
    return (float2(p) + 0.5) / float2(sz);
}

// The GI hit-band multiplier belongs to ray marching. Occlusion scales the measured chord only once.
// Reject a coarse measurement that belongs to a different surface at the full-resolution tap.
float BlockerThickness(float2 depthChord, float z)
{
    float match = 1.0 - smoothstep(0.01, 0.04, abs(depthChord.x - z) / max(z, 1.0e-5));
    return min(depthChord.y, ObjectThickness * z) * BitmaskThickness * match;
}

float DepthAtPixel(float2 u)
{
    float2 sz = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    return GetLinearDepth((floor(u * sz) + 0.5) / sz);
}

// Normal of the cascades at a full-resolution pixel: the 4 nearest texels, weighted bilinearly and by how well their depth matches.
float3 CascadeNormalAt(float2 uv, float z, float3 localN, out float owner)
{
    float2 h = uv * RC_SIZE - 0.5;
    int2 i0 = int2(floor(h));
    float2 f = h - float2(i0);
    float3 n = float3(0, 0, 0);
    owner = 0.0;
    [unroll]
    for (int k = 0; k < 4; k++)
    {
        int2 idx = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), RC_MAX_TEXEL);
        float4 g = tex2Dlod(sGeoN, float4((float2(idx) + 0.5) / RC_SIZE, 0, 0));
        float2 bw = lerp(1.0 - f, f, float2(k % 2, k / 2));
        float match = 1.0 - smoothstep(0.01, 0.04, abs(g.z - z) / max(z, 1.0e-5));
        if (k == (f.x >= 0.5 ? 1 : 0) + (f.y >= 0.5 ? 2 : 0))
            owner = match;
        n += OctDecode(g.xy) * (bw.x * bw.y * match);
    }
    return dot(n, n) > 1.0e-6 ? normalize(n) : localN;
}

// Occlusion Penumbra: how far the occlusion's blur reaches for an occluder found blockerPx pixels away, in multiples of its own reach
// (1 to 4). As the multibounce's penumbra of a ray: the band an occluder shades is about its distance x the angular spacing of the
// sampled directions (taken as 0.5 radian) x sqrt(2 pi) wide; the blur's outer taps are spanTexels from the middle at reach 1.
float ContactPenumbraScale(float blockerPx, float spanTexels)
{
    float widthTexels = blockerPx / CT_PX * 0.5 * 2.5066283 * OcclusionPenumbra;
    return clamp(0.5 * widthTexels / max(spanTexels, 1.0e-3), 1.0, 4.0);
}

// ----------------------------------------------------------------------------
// Two-stage visibility bitmask, in the manner of VBAO (screen-space visibility bitmasks): S slices through the pixel, each read both
// ways. Seen from the pixel, every depth sample covers the angles from its front face to its back face (the front pushed back along
// the view ray by the thickness measured behind that surface), as bits of a 32-sector mask of the slice's half-circle around the
// normal; the visibility is the share of sectors left clear. The measured back face is what VBAO lacks (one constant thickness for
// every object): a thin pole or a leaf blocks only the angles it covers, a wall blocks everything behind it.
// Stage 1 (contact) marks its sectors in 'occluded' at full weight. Stage 2 (broad) marks only sectors stage 1 left open (and that no
// earlier broad step took), each counted at the weight of its distance falloff x Broad Strength, so near and far are never counted
// twice and the broad occlusion fades out smoothly with distance instead of ending in a ring. Also returns the distance (pixels) of
// what the occluded sectors were found at, for Occlusion Penumbra, averaged over the weighted blocked sectors.
// ----------------------------------------------------------------------------

// The sectors from a to b (0..1 across the half-circle, a <= b) as bits of 32.
uint ContactSectorBits(float a, float b)
{
    if (a >= 1.0 || b <= a)
        return 0u;
    // Rounded to whole sectors: a sample grazing the horizon (flat ground, depth noise) covers less than one and marks none.
    uint start = min(uint(a * 32.0 + 0.5), 32u);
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

// Only what lies above this place's tangent plane can block it: a sample below it marks nothing, and an occluder that reaches below
// it (the back of a deep surface, as flat ground measures) is cut where it crosses the plane. Close to the tangent plane counts as
// the surface itself: far depth and its normal are coarse, and samples there would flip above and below the plane between frames.
// Tested before anything else is read about a sample, so a flat floor or wall costs one depth per step and nothing more.
bool ContactAbovePlane(float3 dF, float d2, float fN, float planeMargin, float maxDist2)
{
    return fN > 0.0 && fN * fN > planeMargin * planeMargin * d2 && d2 <= maxDist2;
}

// The sectors a sample covers, seen from P (its front S, its back face Sb), placed on the slice's half-circle around the normal.
// The front must have passed ContactAbovePlane: dF is it from P, d2 its squared distance, fN its height over the tangent plane.
uint ContactSampleBits(float3 dF, float d2, float fN, float3 Sb, float3 P, float3 n, float3 V, float3 orthoN, float nAng)
{
    float3 dB = Sb - P;
    float bN = dot(dB, n);
    if (bN < 0.0)
        dB = dF + (dB - dF) * (fN / (fN - bN));
    // Signed angles from the view direction within the slice, placed on the half-circle around the normal.
    float2 h = float2((dot(dF, orthoN) >= 0.0 ? 1.0 : -1.0) * ContactFastAcos(dot(dF, V) * rsqrt(max(d2, 1.0e-12))),
                      (dot(dB, orthoN) >= 0.0 ? 1.0 : -1.0) * ContactFastAcos(dot(dB, V) * rsqrt(max(dot(dB, dB), 1.0e-12))));
    float2 u = saturate((h - nAng + RC_PI * 0.5) / RC_PI);
    return ContactSectorBits(min(u.x, u.y), max(u.x, u.y));
}
// broadK = how much of the broad stage counts here (1, less on an emitter; at 0 its steps are not taken).
float ContactBitmask(float2 uv, float z, float3 n, float2 pix, float broadK, out float blockerPx, out float skyOpen)
{
    blockerPx = 0.0;
    skyOpen = 1.0;
    float2 th = TanHalf();                      // once per pixel: ViewPos and PixelAngle would each take it again, per sample
    float3 P0 = ViewPosT(uv, z, th);
    float3 V = normalize(-P0);
    float pxView = z * PixelAngleT(th);
    float3 P = P0 + n * (ContactBiasTexels * RC_DIV * pxView * 0.5 + 0.25 * pxView);   // off the surface (Contact Depth Bias)
    int slices = clamp(BitmaskSlices, 1, 4);
    int steps = clamp(BitmaskSteps, 2, 16);
    int broadSteps = (BroadOn() && broadK > 0.0) ? clamp(BroadSteps, 2, 8) : 0;
    float broadStrength = BroadStrength * broadK;
    float nearRadiusPx = max(ContactRadiusTexels * RC_DIV, 1.0);
    float startPx = 1.0;
    float totalRadiusPx = nearRadiusPx + BroadRangeTexels * RC_DIV;
    float growth = pow(max(totalRadiusPx / nearRadiusPx, 1.0), rcp(float(max(broadSteps, 1))));
    // Occluders count only within twice the radius in view space (measured on a camera-facing surface at this depth): at grazing
    // angles the screen radius spans a long way of ground, which would otherwise shade from far off and flicker.
    float maxDist2 = (2.0 * nearRadiusPx * pxView) * (2.0 * nearRadiusPx * pxView);
    float farMaxDist = 2.0 * totalRadiusPx * pxView;
    // The tangent-plane margin (sine of the angle a sample must stand above it): about one sector facing the camera, up to about 17
    // degrees at grazing view, where the normal from the depth buffer is least reliable.
    float planeMargin = lerp(0.3, 0.1, saturate(dot(n, V) * 4.0));
    // Interleaved spatial phases. No frame index or camera-speed phase transitions.
    float turn = frac(52.9829189 * frac(dot(pix, float2(0.06711056, 0.00583715))));
    float jitter = 0.375 + 0.25 * frac(turn * 5.0);
    float vis = 0.0, bSum = 0.0, bBits = 0.0;
    float skyT = 0.0, skyW = 0.0;
    [loop]
    for (int s = 0; s < slices; s++)
    {
        float phi = (float(s) + turn) * RC_PI / float(slices);
        float2 dir = float2(cos(phi), sin(phi));
        float3 dir3 = normalize(ViewPosT(uv + dir * CRCGI_PIXEL_SIZE, z, th) - P0);   // the slice's direction in view space
        float3 axis = normalize(cross(dir3, V));
        float3 nP = n - axis * dot(n, axis);                                         // the normal projected into the slice
        float nLen = max(length(nP), 1.0e-5);
        float3 orthoN = normalize(dir3 - dot(dir3, V) * V);                         // the slice's in-plane axis across V
        float nAng = (dot(orthoN, nP) >= 0.0 ? 1.0 : -1.0) * acos(clamp(dot(nP, V) / nLen, -1.0, 1.0));
        uint occluded = 0u;                                                          // stage 1, full weight
        uint broad = 0u;                                                             // stage 2, weighted
        float broadOcc = 0.0;
        [unroll]
        for (int side = -1; side <= 1; side += 2)
        {
            // Stage 1: contact, the full-resolution depth over Contact Radius.
            [loop]
            for (int i = 0; i < steps; i++)
            {
                float travel = startPx + max(nearRadiusPx - startPx, 1.0) * pow((float(i) + jitter) / float(steps), BitmaskStepPower);
                float2 uvS = uv + float(side) * dir * travel * CRCGI_PIXEL_SIZE;
                if (any(uvS < 0.0) || any(uvS >= 1.0))
                    break;
                uvS = (floor(uvS / CRCGI_PIXEL_SIZE) + 0.5) * CRCGI_PIXEL_SIZE;
                float zS = GetLinearDepth(uvS);
                if (zS <= 0.0 || zS >= SkyDepthThreshold)
                    continue;
                float3 S = ViewPosT(uvS, zS, th);
                float3 dF = S - P;
                float d2 = dot(dF, dF), fN = dot(dF, n);
                if (!ContactAbovePlane(dF, d2, fN, planeMargin, maxDist2))
                    continue;
                float thick = BlockerThickness(tex2Dlod(sGeoN, float4(uvS, 0, 0)).zw, zS);
                uint bits = ContactSampleBits(dF, d2, fN, S * ((zS + thick) / max(zS, 1.0e-6)), P, n, V, orthoN, nAng) & ~occluded;
                if (bits != 0u && GeoFullAtZ(uvS, zS).w * ContactThinRejection > 0.5)
                    bits = 0u;                                                       // a thin feature casts no contact occlusion
                if (bits != 0u)
                {
                    float nb = float(ContactBitCount(bits));
                    bSum += nb * travel;
                    bBits += nb;
                }
                occluded |= bits;
            }
        }
        // Complete contact on both sides before claiming any remaining sectors.
        [unroll]
        for (int sideB = -1; sideB <= 1; sideB += 2)
        {
            // Broad steps read a paired front and chord. Test coverage only for new blockers.
            [loop]
            for (int f = 0; f < broadSteps; f++)
            {
                float travel = nearRadiusPx * pow(growth, float(f) + jitter);
                float2 uvS = uv + float(sideB) * dir * travel * CRCGI_PIXEL_SIZE;
                if (any(uvS < 0.0) || any(uvS >= 1.0))
                    break;
                float2 frontChord = tex2Dlod(sGeoN, float4(uvS, 0, 0)).zw;
                float zFront = frontChord.x;
                if (zFront <= 0.0 || zFront >= SkyDepthThreshold)
                    continue;
                float3 S = ViewPosT(uvS, zFront, th);
                float3 dF = S - P;
                float d2 = dot(dF, dF), fN = dot(dF, n);
                if (!ContactAbovePlane(dF, d2, fN, planeMargin, farMaxDist * farMaxDist))
                    continue;
                float zBack = zFront + BlockerThickness(frontChord, zFront);
                uint fresh = ContactSampleBits(dF, d2, fN, S * (zBack / zFront), P, n, V, orthoN, nAng) & ~(occluded | broad);
                if (fresh != 0u)
                {
                    float2 ownerUV = (floor(uvS * RC_SIZE) + 0.5) / RC_SIZE;
                    if (tex2Dlod(sThin, float4(ownerUV, 0, 0)).r >= 0.5)
                        continue;
                    float w = (1.0 - smoothstep(0.5, 1.0, sqrt(d2) / farMaxDist)) * broadStrength;
                    float nb = float(ContactBitCount(fresh));
                    broadOcc += nb * w;
                    bSum += nb * w * travel;
                    bBits += nb * w;
                    broad |= fresh;
                }
            }
        }
        float sliceOcc = min(float(ContactBitCount(occluded)) + broadOcc, 32.0) / 32.0;
        vis += 1.0 - sliceOcc;
        // The upward sky: the half of the slice's half-circle on the side that points up (view space y points down), as far as the
        // broad stage covers it, weighted by how steeply the slice points up.
        float up = abs(dir3.y);
        if (broadSteps > 0 && up > 0.05)
        {
            uint upHalf = (dir3.y < 0.0) ? 0xFFFF0000u : 0x0000FFFFu;
            uint upBroad = broad & upHalf;
            skyT += up * (1.0 - float(ContactBitCount(upBroad)) / 16.0 * min(broadStrength, 1.0));
            skyW += up;
        }
    }
    blockerPx = (bBits > 0.0) ? bSum / bBits : 0.0;
    if (skyW > 1.0e-3)
        skyOpen = skyT / skyW;
    // Surfaces seen almost edge-on (far ground near the horizon) get none: what an occlusion would show there is under a pixel, and
    // neither the history nor the blur can settle a single slice on them (they reject their neighbours there).
    return lerp(1.0, vis / float(slices), saturate(dot(n, V) * 6.0));
}

// ----------------------------------------------------------------------------
// The early-out of big flat surfaces. Inverse depth is linear across the screen on any plane, however it is seen, so a tile of 8 x 8
// cascade texels is one flat surface exactly when a plane fits its inverse depths. Another tile casts nothing on it when no part of
// that tile stands above this plane, toward the camera: the same plane going on, or something behind it. Both tests are on the safe side
// (whatever is not clearly flat is worked out in full).
// ----------------------------------------------------------------------------
static const float CONTACT_FLAT_TOL = 6.0e-4;   // relative inverse depth, about half a pixel's width of height at 60 degrees

float4 PS_ContactTiles(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
    int2 cell = int2(floor(pos.xy)) * 8;
    int2 base = min(cell, RC_MAX_TEXEL - 7);                       // a tile cut by the screen's border: the last 8 texels
    // Least squares on the regular grid: the sums over x and y separate (the sum of the squares of -3.5 .. 3.5 over 8 x 8 is 336).
    float sw = 0.0, sxw = 0.0, syw = 0.0, lo = 1.0e9, hi = 0.0;
    [loop]
    for (int k = 0; k < 64; k++)
    {
        int2 o = int2(k % 8, k / 8);
        float z = max(GeoDepth((float2(base + o) + 0.5) / RC_SIZE), 1.0e-4);
        float w = rcp(z);
        float2 q = float2(o) - 3.5;
        sw += w;
        sxw += q.x * w;
        syw += q.y * w;
        lo = min(lo, z);
        hi = max(hi, z);
    }
    if (lo >= SkyDepthThreshold)
        return float4(0, 0, 0, 0.0);                               // all sky: nothing there
    float3 plane = float3(sxw / 336.0, syw / 336.0, sw / 64.0);
    if (hi >= SkyDepthThreshold)
        return float4(0, 0, 1.0, 1.0);
    float off = 0.0;
    [loop]
    for (int k2 = 0; k2 < 64; k2++)
    {
        int2 o = int2(k2 % 8, k2 / 8);
        float z = max(GeoDepth((float2(base + o) + 0.5) / RC_SIZE), 1.0e-4);
        off = max(off, abs(rcp(z) - plane.z - dot(plane.xy, float2(o) - 3.5)));
    }
    off = min(off / plane.z, 1.0);
#ifdef CRCGI_COMPUTE_KERNEL
    // A tile under a fog veil (no capture profile) counts as flat: the bitmask work there would be faded out anyway.
    off *= 1.0 - FogDimsLighting * EstimateFogVeil((float2(base) + 4.0) / RC_SIZE, rcp(max(plane.z, 1.0e-6)));
#endif
    plane.z += dot(plane.xy, float2(cell - base));                 // at the centre the tile would have uncut
    return float4(plane, off);
}

float4 PS_ContactFlat(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
    const float2 size = float2(CT_TILES_W, CT_TILES_H);
    int2 tile = int2(floor(pos.xy));
    float4 own = tex2Dlod(sContactTiles, float4(uv, 0, 0));
    if (own.z <= 0.0 || own.w > CONTACT_FLAT_TOL * 2.0)
        return float4(0, 0, 0, 1);
    int reach = clamp(int(ceil((ContactRadiusTexels + BroadRangeTexels) / 8.0)), 1, 10);
    float flat = 1.0;
    [loop]
    for (int y = -reach; y <= reach; y++)
    {
        [loop]
        for (int x = -reach; x <= reach; x++)
        {
            int2 t = tile + int2(x, y);
            if (any(t < 0) || any(t >= int2(CT_TILES_W, CT_TILES_H)))
                continue;
            float4 g = tex2Dlod(sContactTiles, float4((float2(t) + 0.5) / size, 0, 0));
            if (g.z <= 0.0 && g.w <= 0.0)
                continue;                                          // sky
            // The most this tile stands above our plane, relative to it: at its centre, its corners and its bumps. The allowance grows
            // with the distance as the bitmask's tangent-plane margin does.
            float ours = own.z + 8.0 * dot(own.xy, float2(x, y));
            float above = (g.z - ours + 3.5 * (abs(g.x - own.x) + abs(g.y - own.y))) + g.w * g.z;
            if (g.w >= 1.0 || above > CONTACT_FLAT_TOL * (2.0 + 2.0 * length(float2(x, y))) * own.z)
                flat = 0.0;
        }
        if (flat < 0.5)
            break;
    }
    return float4(flat, 0, 0, 1);
}

bool ContactFlatAt(float2 uv)
{
    int2 t = clamp(int2(uv * RC_SIZE) / 8, int2(0, 0), int2(CT_TILES_W - 1, CT_TILES_H - 1));
    return tex2Dlod(sContactFlat, float4((float2(t) + 0.5) / float2(CT_TILES_W, CT_TILES_H), 0, 0)).r > 0.5;
}

// The bitmask pass of one occlusion texel: (visibility, depth, occluder distance in pixels, thin mark).
float4 ContactCore(float2 uv, float2 pix, out float skyOpen)
{
    skyOpen = 1.0;
    uv = ContactAnchor(uv);
    float z = GetLinearDepth(uv);
    if (BitmaskThickness <= 0.0 || z >= SkyDepthThreshold || GetOcclusionDistanceFade(z) <= 0.001)
        return float4(1, z, 0, 0);                     // sky, or beyond Max Occlusion Distance: open
    z = max(z, 1e-4);
    if (ContactFlatAt(uv))
        return float4(1, z, 0, 0);                     // the middle of a flat surface: nothing in reach stands above it

    // A light source: from half of it on the broad steps are not taken, and with nothing left the mask is not built.
    float emitter = ContactEmitter(uv);
    if (emitter >= 0.99)
        return float4(1, z, 0, 0);

    // Thin features: 1 and 2 pixels from the full-resolution geometry, 4 pixels here (in front of both sides along 4 axes by 0.3 % of
    // the depth or more, fully thin at 0.9 %), and the cascades' own mark.
    float ext = 0.0;
    [unroll]
    for (int q = 0; q < 4; q++)
    {
        float2 dq = (q == 0) ? float2(1.0, 0.0) : ((q == 1) ? float2(0.0, 1.0) : ((q == 2) ? float2(0.7071, 0.7071) : float2(0.7071, -0.7071)));
        float2 o = dq * 4.0 * CRCGI_PIXEL_SIZE;
        float da = DepthAtPixel(uv + o) - z;
        float db = DepthAtPixel(uv - o) - z;
        if (da > 0.0 && db > 0.0)
            ext = max(ext, min(da, db));
    }
    float4 geo = GeoFullAtZ(uv, z);                    // this pixel's thin mark
    float owner;
    float3 nC = CascadeNormalAt(uv, z, geo.xyz, owner);
    float coarse = owner * tex2Dlod(sThin, float4((floor(uv * RC_SIZE) + 0.5) / RC_SIZE, 0, 0)).r;
    float thinK = max(ContactThinRejection, 0.05);     // Thin Feature Rejection: 1 = as designed; the thresholds and the marks scale with it
    float thin = saturate(max(geo.w, max(smoothstep(0.003 / thinK, 0.009 / thinK, ext / z), coarse)) * ContactThinRejection);
    if (thin >= 0.999)
        return float4(1, z, 0, 1);

    // The cascades' smoothed normal: the per-pixel normal of fine or noisy geometry turns from pixel to pixel and every slice's
    // half-circle would turn with it.
    float blocker;
    float vis = ContactBitmask(uv, z, nC, pix, 1.0 - smoothstep(0.1, 0.5, emitter), blocker, skyOpen);
    // Upward sky occlusion: an overhang, arch, eave or ladder the broad stage found above this place shades it from the sky light, up
    // to half, once more of the sky above is covered than Sky Occlusion Tolerance allows; the Sky Occlusion Contrast curve shapes it as
    // it does the cascades' sky visibility.
    float skyF = saturate(skyOpen / max(1.0 - SkyOcclusionTolerance, 0.01));
    vis *= lerp(1.0, pow(max(skyF, 1.0e-6), SkyOcclusionContrast), 0.5);
    return float4(lerp(vis, 1.0, 1.0 - (1.0 - thin) * (1.0 - emitter)), z, blocker, thin);
}

void PS_Contact(float4 pos : SV_Position, float2 uv : TexCoord, out float4 acc : SV_Target0, out float4 sky : SV_Target1)
{
    if (!ContactOn())
        { CRCGI_Discarded = true; acc = float4(0, 0, 0, 0); sky = float4(0, 0, 0, 0); return; }
    float skyOpen;
    acc = ContactCore(uv, floor(pos.xy), skyOpen);
    sky = float4(skyOpen, 0, 0, 1);
}
// History holds unblurred visibility, depth, blocker distance and thin coverage.
// Reconstruct subpixel reprojection with four independent depth checks. The four
// current cardinal taps bound history. Never interpolate unrelated depths first.
float4 ContactTemporalCore(float2 uv)
{
    float4 c = tex2Dlod(sContactAcc, float4(uv, 0, 0));
    if (!TemporalOn || OcclusionTemporalFrames <= 1.0 || c.y <= 0.0 || c.y >= SkyDepthThreshold || c.w >= 0.999 || CamStateAt(4).x > 0.5 || ContactFlatAt(uv))
        return c;                                      // nothing to accumulate: off, sky, a thin feature, a cut, or an open flat surface
    float4 flow = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 prev = HistoryUV(uv, flow.xy);
    if (any(prev <= 0.0) || any(prev >= 1.0))
        return c;
    float2 h = prev * CT_SIZE - 0.5;
    float2 f = frac(h);
    rc_float2 historySum = rc_float2(0, 0);
    float support = 0.0;
    float tol = max(1.0e-6, c.y * lerp(0.012, 0.004, c.w));
    float lo = c.x, hi = c.x;
    // Sub-pixel depth wobble (an upscaler jitters the depth): with a still camera, a history depth inside the range of the four
    // cardinal depths that lie on this pixel's own surface or its edge (within 6 tolerances; sky and far surfaces stay out) is the
    // same surface moved within the pixel, so the depth test measures its distance to that range. No extra reads: these are the
    // taps of the clamp below. With a moving camera the range is just c.y.
    float zLo = c.y, zHi = c.y;
    [unroll]
    for (int k = 0; k < 4; ++k)
    {
        float2 o = (k < 2) ? float2(2 * k - 1, 0) : float2(0, 2 * k - 5);
        float2 a = tex2Dlod(sContactAcc, float4(uv + o / CT_SIZE, 0, 0)).rg;
        if (abs(a.y - c.y) < tol)
        {
            lo = min(lo, a.x);
            hi = max(hi, a.x);
        }
        if (a.y > 0.0 && a.y < SkyDepthThreshold && abs(a.y - c.y) < 6.0 * tol)
        {
            zLo = min(zLo, a.y);
            zHi = max(zHi, a.y);
        }
    }
    float still = 1.0 - smoothstep(0.02, 0.15, CamStateAt(4).y);
    zLo = lerp(c.y, zLo, still);
    zHi = lerp(c.y, zHi, still);
    [unroll]
    for (int k2 = 0; k2 < 4; ++k2)
    {
        float2 corner = float2(k2 % 2, k2 / 2);
        float2 bw = lerp(1.0 - f, f, corner);
        float4 t = tex2Dlod(sContactHist, float4((floor(h) + corner + 0.5) / CT_SIZE, 0, 0));
        if (t.y > 0.0 && t.y < SkyDepthThreshold && !IsBad(t.xyz) && abs(t.w - c.w) < 0.5)
        {
            float w = bw.x * bw.y * (1.0 - smoothstep(0.25 * tol, tol, abs(t.y - clamp(t.y, zLo, zHi))));
            historySum += rc_float2(t.xz) * rc_float(w);
            support += w;
        }
    }
    if (support < 0.05)
        return c;
    float2 history = float2(historySum) / support;
    float confidence = exp(-40.0 * max(flow.z - 0.008, 0.0));
    float frames = max(1.0, min(OcclusionTemporalFrames, 64.0) / (1.0 + 0.125 * length(flow.xy)));
    float weight = (1.0 - rcp(frames)) * confidence * saturate(2.0 * support) * (1.0 - c.w);
    float visibility = lerp(c.x, clamp(history.x, lo, hi), weight);
    float distancePx = lerp(c.z, history.y, weight * saturate(32.0 * (1.0 - visibility)));
    return float4(visibility, c.y, distancePx, c.w);
}

void PS_ContactTemporal(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{
    if (!ContactOn())
        { CRCGI_Discarded = true; o = float4(0, 0, 0, 0); return; }
    o = ContactTemporalCore(uv);
}

float4 ContactBlur(float2 uv, Texture2D<float4> src_T, SamplerState src_S, float2 axis)
{
    if (!ContactOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
    float3 c3 = tex2Dlod(src, float4(uv, 0, 0)).rgb;
    float2 c = c3.xy;
    if (OcclusionBlur <= 0.0 || c.y >= SkyDepthThreshold || c.y <= 0.0 || ContactFlatAt(uv))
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
    float zTol = max(max(c.y * 0.004, 1.0e-5), smooth ? min(2.0 * zLap, 0.008 * c.y) : 0.0) / max(OcclusionDepthSharpness, 0.25);
    float reach = max(float(CRCGI_OCCLUSION_BLUR_STEP) / CT_PX, 1.0) * max(OcclusionBlur, 1.0);   // Occlusion Blur above 1 widens the taps
    float scale = ContactPenumbraScale(c3.z, 4.0 * reach);
    rc_float sum = rc_float(c.x);
    float ws = 1.0;
    [unroll]
    for (int k = -4; k <= 4; k++)
    {
        if (k == 0)
            continue;
        // Keep the first pair near contact. Distribute the other six taps
        // progressively, with linear interpolation for fractional offsets.
        float d = float(k) * reach * lerp(1.0, scale, float(abs(k) - 1) / 3.0);
        float2 t = tex2Dlod(src, float4(uv + step * d, 0, 0)).rg;
        float zPred = c.y + slope * d;
        float wd = (t.y > 0.0 && t.y < SkyDepthThreshold) ? exp(-abs(t.y - zPred) / (zTol * (1.0 + 0.1 * abs(d)))) : 0.0;
        rc_float w = rc_float(exp(-float(k * k) / 9.68) * wd);
        sum += rc_float(t.x) * w;
        ws += w;
    }
    return float4(lerp(c.x, float(sum) / ws, saturate(OcclusionBlur)), c.y, c3.z, 1);
}

// Only the temporal result feeds history. Both blur axes are display-only.
float4 PS_ContactBH(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn() || OcclusionBlur <= 0.0)
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
    return ContactBlur(uv, CRCGI_TEX(sContactTemporal), CRCGI_SMP(sContactTemporal), float2(1, 0));
}
// The vertical pass also builds the surround the resolve compares with: the centre and 8 taps on a ring of radius Occlusion Surround Range
// (at least 2 contact texels), each weighted by its distance from this texel's tangent plane (normal from the full-resolution geometry,
// depth from the buffer itself). Done here once per contact texel instead of per screen pixel in the resolve.
float ContactSurround(float2 uv, float Tc, float z, Texture2D<float4> src_T, SamplerState src_S)
{
    static const float2 RING[8] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                                    float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(0.7071, -0.7071), float2(-0.7071, -0.7071) };
    float2 uvP = ContactAnchor(uv);
    float2 th = TanHalf();
    float3 n = GeoFullAtZ(uvP, z).xyz;
    float3 P = ViewPosT(uvP, z, th);
    float rOut = max(OcclusionSurroundTexels * RC_DIV * 0.8, 2.0 * CT_PX);
    float foot = max(TexelSizeFull(z) * rOut * 0.6, 1e-6);
    float wAll = 1.0;
    rc_float TAll = rc_float(Tc);
    [unroll]
    for (int j = 0; j < 8; j++)
    {
        float2 u = uvP + RING[j] * rOut * CRCGI_PIXEL_SIZE;
        float2 t = tex2Dlod(src, float4(u, 0, 0)).rg;
        if (t.y > 0.0 && t.y < SkyDepthThreshold)
        {
            float d = dot(ViewPosT(u, t.y, th) - P, n) / foot;
            float w = exp(-0.5 * d * d);
            wAll += w;
            TAll += rc_float(t.x) * rc_float(w);
        }
    }
    return TAll / wAll;
}

float4 PS_ContactBV(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn())
        { CRCGI_Discarded = true; return float4(0, 0, 0, 0); }
    if (ContactFlatAt(uv))
        return float4(1, tex2Dlod(sContactTemporal, float4(uv, 0, 0)).g, 1, 1);   // open, and so are its surroundings
    if (OcclusionBlur <= 0.0)
    {
        float4 bypass = tex2Dlod(sContactTemporal, float4(uv, 0, 0));
        bypass.b = 1.0;
        if (bypass.g < SkyDepthThreshold)
            bypass.b = ContactSurround(uv, bypass.r, bypass.g, CRCGI_TEX(sContactTemporal), CRCGI_SMP(sContactTemporal));
        return bypass;
    }
    float4 o = ContactBlur(uv, CRCGI_TEX(sContactT1), CRCGI_SMP(sContactT1), float2(0, 1));
    o.b = 1.0;
    if (o.g < SkyDepthThreshold)
        o.b = ContactSurround(uv, o.r, o.g, CRCGI_TEX(sContactT1), CRCGI_SMP(sContactT1));
    return o;
}

// The filtered contact transmittance at a full-resolution pixel of depth z (x), and its surround (y). Below full resolution: the 4
// nearest contact texels, weighted bilinearly and by how well their depth matches, so a pixel never takes the occlusion of a surface in
// front of or behind it.
float2 ContactSample(float2 u, float z)
{
#if CT_DIV > 1
    float2 h = u * CT_SIZE - 0.5;
    int2 i0 = int2(floor(h));
    float2 f = h - float2(i0);
    rc_float2 sum = rc_float2(0, 0);
    float ws = 0.0;
    [unroll]
    for (int k = 0; k < 4; k++)
    {
        int2 idx = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), int2(CT_W - 1, CT_H - 1));
        float4 t = tex2Dlod(sContactT2, float4((float2(idx) + 0.5) / CT_SIZE, 0, 0));
        float2 bw = lerp(1.0 - f, f, float2(k % 2, k / 2));
        float dz = abs(t.g - z) / max(z, 1.0e-5);
        float w = bw.x * bw.y * (1.0 - smoothstep(0.01, 0.04, dz));
        sum += rc_float2(t.rb) * rc_float(w);
        ws += w;
    }
    return ws > 1.0e-5 ? float2(sum) / ws : float2(1, 1);
#else
    return tex2Dlod(sContactT2, float4(u, 0, 0)).rb;
#endif
}

// The Occlusion, merged into the GI and returned as the factor contactF (below 1 = darker).
// The local visibility T_c is the filtered two-stage bitmask, upsampled on depth (each pixel takes the contact texels on its own
// surface). It is compared with the same quantity around the pixel (on a ring of radius Occlusion Surround Range on the same surface,
// built once per contact texel by the blur pass), three quarters open air for the darkening side (half for the bounce side), so only
// places more enclosed than their surroundings change: contactF = (T_c / T_ref) ^ (2 x Occlusion Amount).
// The albedo response compares the pixel's brightness with the surface's local mean (the cascade-resolution box average, upsampled
// with the GI's own weights).
float3 ContactResolve(float2 uv, float z, float3 raw, float3 gi, float lumW, float thin, out float contactF)
{
    contactF = 1.0;
    if (OcclusionAmount == 0.0 && AlbedoResponse <= 0.0)
        return gi;
    float occlusionFade = GetOcclusionDistanceFade(z);
    if (OcclusionAmount != 0.0 && occlusionFade > 0.001)
    {
        float2 cs = ContactSample(uv, z);                // filtered visibility, and the surround built by the Occlusion filter
        float Tc = cs.x;
        float TcW = cs.y;
        float Tref = max(lerp(TcW, 1.0, (OcclusionAmount > 0.0) ? 0.75 : 0.5), 0.25);
        float ratio = clamp(Tc / Tref, 0.0, 1.15);
        float contrast = 2.0 * OcclusionAmount;
        if (contrast > 1.0 && ratio < 1.0)
            contrast = 1.0 + (contrast - 1.0) * smoothstep(0.0, 0.2, 1.0 - ratio);
        contactF = lerp(1.0, clamp(pow(max(ratio, 0.05), contrast), 0.0, 3.0), occlusionFade * (1.0 - saturate(thin * ContactThinRejection)));
    }

    float3 albedoF = float3(1, 1, 1);
    if (AlbedoResponse > 0.0)
    {
        // Reflectance relative to the surface around the pixel. The ratio c / m of the pixel to its surroundings holds the reflectance
        // detail, but also every shadow edge and highlight; 2 c / (c + m) follows it with half the slope around the mean and never
        // passes 2, so the added light can only carry the detail the picture has, not sharpen it, and leaves no halo where the
        // average reaches across an edge. The hue: the colour the surface shows, no channel reflecting more than arrives.
        float3 seen = WorkToLight(raw);
        float c = dot(seen, LUMA), m = LumToLight(lumW);
        float detail = 2.0 * (c + 1.0e-4) / (c + m + 2.0e-4);
        // A lone shadow edge is contrast along one screen axis; surface texture has it along both. Where only one axis changes, the
        // ratio is the lighting's, not the surface's, and is eased back to 1. Sampled only where the ratio is far from 1.
        if (abs(detail - 1.0) > 0.15)
        {
            float2 r = 6.0 * float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
            float lc = dot(raw, LUMA);
            float4 l = float4(dot(BackBufferWork(uv - float2(r.x, 0.0)), LUMA), dot(BackBufferWork(uv + float2(r.x, 0.0)), LUMA),
                              dot(BackBufferWork(uv - float2(0.0, r.y)), LUMA), dot(BackBufferWork(uv + float2(0.0, r.y)), LUMA));
            float4 d = abs(l - lc) / (l + lc + 0.04);
            float2 axis = float2(max(d.x, d.y), max(d.z, d.w));
            float lone = smoothstep(0.1, 0.3, max(axis.x, axis.y)) * (1.0 - smoothstep(0.03, 0.12, min(axis.x, axis.y)));
            detail = lerp(detail, 1.0, lone);
        }
        float3 chroma = seen / max(c, 1.0e-5);
        chroma /= max(1.0, max(chroma.r, max(chroma.g, chroma.b)));
        float3 surface = (c > 1.0e-5) ? detail * chroma : detail.xxx;
        if (DiffuseModel == 1)
        {
            // Burley: the light is filtered by the surface, not laid over it. A power of the reflectance (no white floor mixed in),
            // and a soft shoulder above 1 on the strongest channel that scales all three together, so hue and texture survive.
            albedoF = pow(max(surface, 1.0e-6), AlbedoResponse);
            float top = max(albedoF.r, max(albedoF.g, albedoF.b));
            if (top > 1.0)
                albedoF *= (1.0 + 0.25 * (1.0 - exp(-(top - 1.0) / 0.25))) / top;
        }
        else
            albedoF = lerp(float3(1, 1, 1), min(surface, 1.0), AlbedoResponse);   // Lambert: as before
    }
    return gi * contactF * albedoF;
}

// Debug: Shader View, the cascades' normals and the canvas (everything except Off-Screen Light Only, which runs the whole pipeline).
float3 DebugNormalColor(float3 n) { return n * 0.5 + 0.5; }

float4 GBufferDebug(float2 uv, float depth)
{
    if (GBView() == 7 && OffscreenCanvas == 3)
    {
        // The cube map from inside it: the camera stands in the middle, looks where the game's camera looks and sees nearly all the way
        // round (a stereographic view, 110 degrees up and down, 137 to the sides). The screen is outlined in yellow in the middle,
        // the edges of the cube, which stay with the world, in grey. A surface shows where it is from here, not from the anchor.
        float2 p = (uv * 2.0 - 1.0) * float2(BUFFER_ASPECT_RATIO, 1.0) * tan(110.0 * RC_PI / 360.0);
        float3 v = float3(2.0 * p, 1.0 - dot(p, p)) / (1.0 + dot(p, p));
        float4 at = CamPoseAt(1);
        float3 w = QuatRotate(CamPoseAt(0), v);
        float4 cz;
        float2 u = CubeHit((at.w > 0.5) ? float3(0, 0, 0) : at.xyz, w, cz);
        float3 c = (cz.r <= 0.0) ? float3(0.0, 0.0, 0.12) : ((cz.r >= CUBE_SKY * 0.5) ? float3(0.35, 0.45, 0.6)
                 : LightToWork(tex2Dlod(sCube, float4(u, 0, 0)).rgb * DebugGain));
        float3 aw = abs(w);
        float most = max(aw.x, max(aw.y, aw.z)), mid = max(min(aw.x, aw.y), min(max(aw.x, aw.y), aw.z));
        c = lerp(c, float3(0.5, 0.5, 0.5), 0.6 * smoothstep(0.985, 0.995, mid / most));
        float2 e = abs(v.xy) / (max(v.z, 1.0e-6) * TanHalf());
        float edge = max(e.x, e.y);
        return float4((v.z > 0.0 && edge < 1.0 && edge > 0.98) ? float3(1, 0.85, 0) : c, 1.0);
    }
    if (GBView() == 7)
    {
#if CRCGI_CANVAS_MARGIN > 0
        float4 cv = tex2Dlod(sCanvas, float4(uv, 0, 0));
        float3 col = (tex2Dlod(sCanvasZ, float4(uv, 0, 0)).r <= 0.0) ? float3(0.0, 0.0, 0.12) : cv.rgb * DebugGain;
        float2 lo = CANVAS_M / (1.0 + 2.0 * CANVAS_M), hi = (1.0 + CANVAS_M) / (1.0 + 2.0 * CANVAS_M);
        float2 px = 2.0 * CRCGI_PIXEL_SIZE;
        bool inside = all(uv >= lo - px) && all(uv <= hi + px);
        bool core = all(uv >= lo + px) && all(uv <= hi - px);
        return float4((inside && !core) ? float3(1, 0.85, 0) : col, 1.0);
#else
        return float4(0.3, 0, 0.3, 1.0);   // CRCGI_CANVAS_MARGIN is 0: there is no canvas
#endif
    }
    if (depth >= SkyDepthThreshold)
        return float4(0, 0, 0, 1.0);
    return float4(DebugNormalColor(OctDecode(tex2Dlod(sGeoN, float4(uv, 0, 0)).xy)), 1.0);
}

// ----------------------------------------------------------------------------
// Composite
// ----------------------------------------------------------------------------

// Debug: Cascade Probes. Every probe of cascades 1 to CRCGI_CASCADES (or the one Show Single Cascade picks) where its probe table
// placed it this frame (after the solid-surface search and the far-cascade jitter), drawn over the dimmed picture.
float3 DebugProbes(float2 uv, float3 picture)
{
    static const float3 PROBE_COL[8] = { float3(1, 1, 1), float3(0, 0.9, 1), float3(0.2, 1, 0.2), float3(1, 0.9, 0.1),
                                         float3(1, 0.2, 1), float3(0.3, 0.45, 1), float3(1, 0.55, 0.4), float3(0.6, 0.4, 0.2) };
    float3 col = picture * 0.3;
    float2 sz = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    [loop]
    for (int L = CRCGI_CASCADES - 1; L >= 0; L--)             // coarse first, so the nearest cascade's small dots stay on top
    {
        if (CascadeDebugLevel == 0 || L == CascadeDebugLevel - 1)
        {
            int N = CascadeTile(L);
            float radius = clamp(ProbeSpacing(L) * RC_DIV * 0.12, 1.5, 7.0);   // full-resolution pixels
            int2 i0 = int2(floor(uv * RC_GRID / float(N)));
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

// Light as the debug views show it: on black it is just the light, on white (Debug Albedo) a place without light stays white and the
// light tints it with its own colour.
float3 DebugLight(float3 light)
{
    float3 c = saturate(LightToWork(max(light, 0.0) * DebugGain));
    if (DebugAlbedo == 0)
        return LightToWork(light * DebugGain);
    float most = max(c.r, max(c.g, c.b));
    return lerp(float3(1, 1, 1), c / max(most, 1.0e-4), most);
}

// Light added to a pixel the way a display-referred picture takes it. The game's tone curve flattens toward white: the same light that
// lifts a dark wall by a tenth barely moves a bright one. With u = 1 - out / peak the room left below white, the curve's slope is taken as
//   d out / d light = u^s,   s = Added Light Response,
// which is a plain sum for s = 0, the exponential film curve (out = 1 - exp(-x)) for s = 1 and Reinhard (x / (1 + x)) for s = 2, all from
// the pixel's own brightness on. Solved for the whole step:
//   u' = (u^(1-s) - (1-s) a)^(1/(1-s)),   u' = u exp(-a) at s = 1       (a = added light / peak)
// The largest channel of the light sets one factor for all three, so its colour stays; u starts from the pixel's brightness in the
// light's own colour. A channel that is nearly full already is rounded off below the peak instead of clipping.
float3 DisplayResponse(float3 base, float3 light, float peak)
{
    float a = max(light.r, max(light.g, light.b)) / peak;
    if (a <= 1.0e-6 || LightResponse <= 0.0)
        return light;
    float b = dot(base, light) / (max(light.r + light.g + light.b, 1.0e-7) * peak);
    float u = max(1.0 - b, HeadroomFloor);
    float e = 1.0 - LightResponse;
    float left = (abs(e) < 1.0e-3) ? u * exp(-a) : pow(max(pow(u, e) - e * a, 0.0), 1.0 / e);
    float3 add = light * min((u - left) / a, 1.0);
    float3 room = max(peak - base, HeadroomFloor * peak);
    float3 fill = add / room;
    fill *= fill;
    return add / sqrt(sqrt(1.0 + fill * fill));
}

// ----------------------------------------------------------------------------
// Resolve: the full-resolution part of the composite. The GI upsampled to every screen pixel and the occlusion applied to it,
// rgb = GI, a = the occlusion's darkening factor of the game's image. The effect blends it into the picture (CRCGI_DEN_OUT).
// ----------------------------------------------------------------------------
float4 PS_Resolve(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    float3 raw = BackBufferWork(uv);
    float centerDepth = GetLinearDepth(uv);
    float3 gi = float3(0, 0, 0);
    float contactF = 1.0;
    if (centerDepth < SkyDepthThreshold && SceneHasDepth())   // a flat picture (a menu, a map) is left as it is
    {
        float lumW;
        float z = max(centerDepth, 1e-4);
        float4 geo = GeoFullAtZ(uv, z);                       // this pixel's normal and thin mark, for both
        gi = Finite(UpsampleGI(uv, z, geo.xyz, lumW));
        gi = ContactResolve(uv, z, raw, gi, lumW, geo.w, contactF);
    }

    if (DbgView() == 9) return float4((contactF * 0.5).xxx, 1.0);
    // Under the fog layers (add-on): the GI and the occlusion fade by Layer attenuation times the fog's opacity.
    float fogF = saturate(FogDimsLighting * FogCoverage(uv));
    return float4(gi * (1.0 - fogF), lerp(contactF, 1.0, fogF));
}

// ----------------------------------------------------------------------------
// Debug: what a debug view shows, while one is on (the manifest runs this pass only then).
// ----------------------------------------------------------------------------
float4 PS_Debug(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{

    float3 raw = BackBufferWork(uv);
    float3 original = raw;
    if (ConvertTonemapper && !SignalIsHDR())
        original = ConvertTone(raw);
    float centerDepth = GetLinearDepth(uv);

    if (GBView() > 0 && GBView() != 8) return GBufferDebug(uv, centerDepth);
    if (CascadeDebugMode == 2) return float4(DebugProbes(uv, original), 1.0);
    if (DbgView() == 4) return float4(GeoFullAt(uv).xyz * 0.5 + 0.5, 1.0);
    if (DbgView() == 6) return float4(centerDepth.xxx, 1.0);
    if (DbgView() == 7)
    {
        float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
        float cap = ObjectThickness * g.z;
        float th = min(g.w, cap);
        float red = (g.z < SkyDepthThreshold) ? 1.0 - th / max(cap, 1e-6) : 0.0;
        return float4(original * 0.3 + float3(red, 0, 0), 1.0);
    }
    if (DbgView() == 8) return float4(DebugLight(tex2Dlod(sRawLin, float4(uv, 0, 0)).rgb), 1.0);
    if (DbgView() == 13)
    {
        // CTAO Attenuation: what takes occlusion away here, and how much of it.
        float3 c = original * 0.25;
        if (centerDepth < SkyDepthThreshold)
        {
            float3 weak = lerp(float3(0.1, 0.25, 1.0), float3(0, 0, 0), GetOcclusionDistanceFade(centerDepth));
            if (ContactFlatAt(uv))
                c = c * 0.3 + 0.12;
            else
            {
                float z = max(centerDepth, 1e-4);
                weak += float3(1.0, 0.5, 0.0) * ContactEmitter(uv) + float3(0.0, 0.8, 0.9) * saturate(GeoFullAtZ(uv, z).w * ContactThinRejection);
            }
            c = lerp(c, weak, 0.75 * saturate(max(weak.r, max(weak.g, weak.b))));
        }
        return float4(c, 1.0);
    }
    if (DbgView() == 11)
    {
        // Emitters: grey = the light rays actually pick up from each surface (x Debug Gain), orange = the pixels treated as light
        // sources (same smoothstep as the Prep pass, from the surface's pre-filtered brightness), black = nothing sampled (sky, too dark).
        float4 rd = tex2Dlod(sRad, float4(uv, 0, 0));
        float em = (centerDepth < SkyDepthThreshold) ? EmitterFactor(rd.a) : 0.0;
        float3 sampled = LumToWork(dot(rd.rgb, LUMA) * DebugGain).xxx;
        float3 emitterCol = float3(1.0, 0.45, 0.0) * max(dot(sampled, float3(0.3333, 0.3333, 0.3333)), 0.35);
        return float4(lerp(sampled, emitterCol, em), 1.0);
    }

    float3 gi = float3(0, 0, 0);
    float contactF = 1.0;
    if (centerDepth < SkyDepthThreshold && SceneHasDepth())   // a flat picture (a menu, a map) is left as it is
    {
        float lumW;
        float z = max(centerDepth, 1e-4);
        float4 geo = GeoFullAtZ(uv, z);                       // this pixel's normal and thin mark, for both
        gi = Finite(UpsampleGI(uv, z, geo.xyz, lumW));
        gi = ContactResolve(uv, z, raw, gi, lumW, geo.w, contactF);
    }

    if (DbgView() == 9) return float4((contactF * 0.5).xxx, 1.0);
    if (DbgView() == 10)
    {
        float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
        return float4(fl.xy / 16.0 * 0.5 + 0.5, saturate(fl.z * 10.0), 1.0);
    }
    if (DbgView() == 12)
    {
        // The picture dimmed, with a scale of 30 to 150 degrees across the top: white = the estimate, blue = the slider, a green
        // bar = this frame measured the field of view (brighter = further from the estimate).
        float4 st = CamStateAt(0);
        float fovE = degrees(2.0 * atan(st.x)), fovS = clamp(FieldOfView, 30.0, 150.0);
        float3 c = original * 0.35;
        if (uv.y < 0.04)
        {
            float deg = lerp(30.0, 150.0, uv.x);
            float tick = (frac(deg / 10.0 + 0.5 * CRCGI_PIXEL_SIZE.x * 1200.0 / 10.0) < CRCGI_PIXEL_SIZE.x * 1200.0 / 10.0) ? 0.25 : 0.1;
            c = float3(tick, tick, tick) + float3(0, (st.z != 0.0) ? 0.3 + 0.2 * saturate(abs(st.z) / 3.0) : 0.0, 0);
            if (abs(deg - fovS) < 0.25) c = float3(0.2, 0.4, 1.0);
            if (abs(deg - fovE) < 0.25) c = float3(1, 1, 1);
        }
        return float4(c, 1.0);
    }

    if (GBView() == 8) return float4(DebugLight(gi), 1.0);
    if (CascadeDebugLevel > 0) return float4((CascadeDebugMode == 1) ? (1.0 - tex2Dlod(sRaw, float4(uv, 0, 0)).a).xxx : DebugLight(gi), 1.0);
    if (DbgView() == 1 || DbgView() == 2) return float4(DebugLight(gi), 1.0);
    if (DbgView() == 3) return float4(tex2Dlod(sRaw, float4(uv, 0, 0)).aaa, 1.0);

    return float4(0, 0, 0, 1.0);
}

// The 58 sums of CS_CamMotion added over its 144 threads; every thread gets the totals. The upper half of the threads hands its values
// to the lower half (all of them at once would not fit into 32 KB), then 58 threads each add one value up over the 72 that are left.
groupshared float CRCGI_CamShared[72 * CAM_SUMS];
groupshared float CRCGI_CamTotal[CAM_SUMS];
groupshared float3 CRCGI_CamJit[144];
groupshared float2 CRCGI_CamJitMean;
groupshared float4 CRCGI_CamSpeed[144];

void CRCGI_CamGroupSum(inout float v[CAM_SUMS], uint gi)
{
    GroupMemoryBarrierWithGroupSync();              // every thread has read the previous totals
    if (gi >= 72)
    {
        [unroll]
        for (int a = 0; a < CAM_SUMS; a++)
            CRCGI_CamShared[(gi - 72) * CAM_SUMS + a] = v[a];
    }
    GroupMemoryBarrierWithGroupSync();
    if (gi < 72)
    {
        [unroll]
        for (int b = 0; b < CAM_SUMS; b++)
            CRCGI_CamShared[gi * CAM_SUMS + b] += v[b];
    }
    GroupMemoryBarrierWithGroupSync();
    if (gi < CAM_SUMS)
    {
        float sum = 0.0;
        for (uint k = 0; k < 72; k++)
            sum += CRCGI_CamShared[k * CAM_SUMS + gi];
        CRCGI_CamTotal[gi] = sum;
    }
    GroupMemoryBarrierWithGroupSync();
    [unroll]
    for (int c = 0; c < CAM_SUMS; c++)
        v[c] = CRCGI_CamTotal[c];
}

// ----------------------------------------------------------------------------
// Kernels, in the order the manifest runs them
// ----------------------------------------------------------------------------
#if !CRCGI_FUSE_SKY
[numthreads(8, 8, 1)]
void CS_Sky(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Sky(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

#endif
[numthreads(8, 8, 1)]
void CS_SkyMap(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
#if CRCGI_FUSE_SKY
    if (all(id.xy == 0))
        CRCGI_Out1[uint2(0, 0)] = PS_Sky(pos, float2(0.5, 0.5));   // the 1 x 1 sky tint
#endif
    float4 o0 = PS_SkyMap(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(8, 8, 1)]
void CS_Luma(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Luma(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(8, 8, 1)]
void CS_Flow3(uint3 id : SV_DispatchThreadID, uint3 lane : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    uint width, height;
    CRCGI_Out0.GetDimensions(width, height);
#if CRCGI_TILE_FLOW && ((CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR)
    PrepareFlowTile(3, 4, id.xy, lane.xy, gi, float2(width, height));
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Flow3(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(8, 8, 1)]
void CS_Flow2(uint3 id : SV_DispatchThreadID, uint3 lane : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    uint width, height;
    CRCGI_Out0.GetDimensions(width, height);
#if CRCGI_TILE_FLOW && ((CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR)
    PrepareFlowTile(2, 2, id.xy, lane.xy, gi, float2(width, height));
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Flow2(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(8, 8, 1)]
void CS_Flow1(uint3 id : SV_DispatchThreadID, uint3 lane : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    uint width, height;
    CRCGI_Out0.GetDimensions(width, height);
#if CRCGI_TILE_FLOW && ((CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR)
    PrepareFlowTile(1, 2, id.xy, lane.xy, gi, float2(width, height));
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Flow1(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(8, 8, 1)]
void CS_Flow0(uint3 id : SV_DispatchThreadID, uint3 lane : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    uint width, height;
    CRCGI_Out0.GetDimensions(width, height);
#if CRCGI_TILE_FLOW && ((CRCGI_RESOLUTION_DIVISOR / 2) * 2 == CRCGI_RESOLUTION_DIVISOR)
    PrepareFlowTile(0, 1, id.xy, lane.xy, gi, float2(width, height));
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Flow0(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(8, 8, 1)]
void CS_CamSamples(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_CamSamples(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

// Automatic field of view: the fit of PS_CamMotion as one 16 x 9 thread group, one thread per grid point. Every thread adds its
// point to its own copy of the 58 sums, the group adds them up (CRCGI_CamGroupSum) and every thread then solves the same 9 x 9
// system, so no second broadcast is needed. The pass ran it as a 144-point loop in one pixel; the sums are added in a different
// order, so the last bits can differ.
[numthreads(16, 9, 1)]
void CS_CamMotion(uint3 gtid : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    float2 g = (float2(gtid.xy) + 0.5) / float2(16.0, 9.0);
    float4 s = tex2Dlod(sCamSamples, float4(g, 0, 0));
    // Texel 5, the frame's sub-pixel shift of the colour (CamJitterResidual): every thread its point, then a weighted mean and the
    // outlier-resistant one around it, each summed by one thread from group-shared memory (144 values; cheaper than a tree).
    float3 jr = CamJitterResidual(g, s);
    CRCGI_CamJit[gi] = float3(jr.xy * jr.z, jr.z);
    GroupMemoryBarrierWithGroupSync();
    if (gi == 0)
    {
        float3 m = float3(0, 0, 0);
        for (uint k = 0; k < 144; k++)
            m += CRCGI_CamJit[k];
        CRCGI_CamJitMean = m.xy / max(m.z, 1.0e-6);
    }
    GroupMemoryBarrierWithGroupSync();
    float jw = CamJitterRobustWeight(jr, CRCGI_CamJitMean);
    CRCGI_CamJit[gi] = float3(jr.xy * jw, jw);
    GroupMemoryBarrierWithGroupSync();
    if (gi == 5)
    {
        float3 m = float3(0, 0, 0);
        for (uint k = 0; k < 144; k++)
            m += CRCGI_CamJit[k];
        CRCGI_Out0[uint2(5, 0)] = CamJitterExport(m);
    }
    float speed;
    float2 camFlow;
    bool cut = CanvasCameraCut(speed, camFlow);     // the same in every thread (27 reads of small textures)
    CRCGI_CamSpeed[gi] = CamSpeedPoint(g, s);
    GroupMemoryBarrierWithGroupSync();
    if (gi == 4)
    {
        float4 sum = float4(0, 0, 0, 0);
        for (uint k = 0; k < 144; k++)
            sum += CRCGI_CamSpeed[k];
        CRCGI_Out0[uint2(4, 0)] = CamSpeedExport(sum, cut, speed, camFlow);   // texel 4: the camera this frame
    }
    float t, P, tS;
    float4 st;
    bool fresh;
    int mode = CamBegin(t, P, st, tS, fresh, cut);  // the same in every thread (settings and 1 x 1 textures only)
    if (mode != 2)
    {
        if (gi < 4)
            CRCGI_Out0[uint2(gi, 0)] = (gi != 0) ? float4(0, 0, 0, 0) : ((mode == 0) ? float4(tS, 0, 0, tS) : float4(t, P, 0, tS));
        return;
    }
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
        CamAccumulate(g, s, th, it > 0, v);
        CRCGI_CamGroupSum(v, gi);
        CamSolve(v, th);
    }
    float4 est = CamUpdate(th, v, t, P, st, tS, fresh);
    if (gi < 4)
        CRCGI_Out0[uint2(gi, 0)] = CamExport(int(gi), est, th, v);
}

[numthreads(8, 8, 1)]
void CS_GeoFull(uint3 id : SV_DispatchThreadID, uint3 gtid : SV_GroupThreadID, uint3 gid : SV_GroupID, uint gi : SV_GroupIndex)
{
#if CRCGI_TILE_GEOFULL
    // An 8x8 group of GeoFull texels (half the screen per axis, one pixel of each 2x2) stands for at most 16x16 screen pixels
    // (GeoSource: 8 texels span 15 pixels at most, odd screen sizes included); with the two extra pixels on each side that the thin
    // test reads, at most 20x20 depths.
    const int2 geoOrigin = GeoSource(int2(gid.xy * 8)) - 2;
    for (uint i = gi; i < GEO_TILE * GEO_TILE; i += 64)
    {
        int2 pixel = geoOrigin + int2(i % GEO_TILE, i / GEO_TILE);
        GeoTile[i] = GetLinearDepth((float2(pixel) + 0.5) * CRCGI_PIXEL_SIZE);
    }
    {
        int2 geoAt = GeoSource(int2(id.xy)) - geoOrigin;
        GeoTileCenter = geoAt.y * GEO_TILE + geoAt.x;
    }
    GroupMemoryBarrierWithGroupSync();
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_GeoFull(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

#if (CRCGI_EDGE_AA)
#if (CRCGI_EDGE_AA && CRCGI_TILE_EDGE_AA)
groupshared uint EdgeTileFlags;
#endif

[numthreads(8, 8, 1)]
void CS_Edges(uint3 id : SV_DispatchThreadID, uint3 gid : SV_GroupID, uint gi : SV_GroupIndex)
{
#if (CRCGI_EDGE_AA && CRCGI_TILE_EDGE_AA)
    if (gi == 0)
        EdgeTileFlags = 0;
    GroupMemoryBarrierWithGroupSync();
#endif
    float4 edges = float4(0, 0, 0, 0);
    if (all(id.xy < uint2(BUFFER_WIDTH, BUFFER_HEIGHT)))
    {
        float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
        CRCGI_Discarded = false;
        edges = PS_Edges(pos, pos.xy / float2(BUFFER_WIDTH, BUFFER_HEIGHT));
        if (!CRCGI_Discarded)
            CRCGI_Out0[id.xy] = edges;
    }
#if (CRCGI_EDGE_AA && CRCGI_TILE_EDGE_AA)
    if (any(edges.rg > 0.5))
        InterlockedOr(EdgeTileFlags, 1u);
    GroupMemoryBarrierWithGroupSync();
    if (gi == 0)
        CRCGI_Out1[gid.xy] = float4(float(EdgeTileFlags), 0, 0, 1);
#endif
}

#endif
[numthreads(8, 8, 1)]
void CS_Prep(uint3 id : SV_DispatchThreadID, uint3 gtid : SV_GroupThreadID, uint3 gid : SV_GroupID, uint gi : SV_GroupIndex)
{
#if PREP_STORE == 1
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
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    float4 o1 = float4(0, 0, 0, 0);
    float4 o2 = float4(0, 0, 0, 0);
    float4 o3 = float4(0, 0, 0, 0);
    PS_Prep(pos, uv
        , o0
        , o1
        , o2
        , o3
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
    CRCGI_Out1[id.xy] = o1;
    CRCGI_Out2[id.xy] = o2;
    CRCGI_Out3[id.xy] = o3;
}

// Screen Statistics: the 16 x 9 grid of the pass above, one thread per grid point reading it, then one thread adding the points up
// in the pass's own order, so the result is the pass's to the bit (144 additions are nothing for one thread; the reads were the
// cost). Excluded UI (CRCGI_UIMASK) does not count towards the brightness.
groupshared float4 CRCGI_StatShared[144];

[numthreads(16, 9, 1)]
void CS_LumStats(uint3 gtid : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    float2 su = (float2(gtid.xy) + 0.5) / float2(16.0, 9.0);
    float z = 1.0, lumLog = 0.0, valid = 0.0, zLin = 0.0;
    [branch]
    if (GeometryOn())                               // otherwise only the tonemapper state below is needed
    {
        z = tex2Dlod(sGeoN, float4(su, 0, 0)).z;
        if (z < SkyDepthThreshold && !UIMasked(su))
        {
            lumLog = log(tex2Dlod(sRad, float4(su, 0, 0)).a + 0.002);
            valid = 1.0;
        }
        zLin = GetLinearDepth(su);
    }
    CRCGI_StatShared[gi] = float4(z, lumLog, valid, zLin);
    GroupMemoryBarrierWithGroupSync();
    // The tonemapper state (PS_TM) on a thread of its own while thread 0 adds the statistics up: no dispatch of its own. The passes
    // before this one read last frame's (TMState).
    if (gi == 1 && (ConvertTonemapper || GIOn()))
        CRCGI_Out1[uint2(0, 0)] = TMStateFull();
    if (gi != 0 || !GeometryOn())
        return;
    float sum = 0.0, cnt = 0.0, zMin = 1.0, zMax = 0.0, nz = 0.0, below4 = 0.0;
    float zTop = 0.0, zBottom = 0.0, nZero = 0.0;
    float4 below = float4(0, 0, 0, 0);
    for (uint k = 0; k < 144; k++)
    {
        float4 s = CRCGI_StatShared[k];
        zTop += (k < 48) ? s.w : 0.0;
        zBottom += (k >= 96) ? s.w : 0.0;
        nZero += (s.w <= 1.0e-5) ? 1.0 : 0.0;
        zMin = min(zMin, s.x);
        zMax = max(zMax, s.x);
        sum += s.y * s.z;
        cnt += s.z;
        if (s.x < SkyDepthThreshold)
        {
            float b4;
            below += SceneDepthBelow(s.x, b4);
            below4 += b4;
            nz += 1.0;
        }
    }
    float l = (cnt > 0.5) ? exp(sum / cnt) - 0.002 : 0.1;
    CRCGI_Out0[uint2(0, 0)] = float4(max(l, 0.002), (zMax - zMin > 1.0e-4) ? 1.0 : 0.0, SceneMedianDepth(below, below4, nz), DepthPolarity(zTop, zBottom, nZero));
}

#if (CRCGI_SECONDARY_DIVISOR > 0)
[numthreads(8, 8, 1)]
void CS_MBMap(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_MBMap(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

#endif
#if (CRCGI_FUSE_PYRAMID && ((RC_HALF_W / 8) * 8 == RC_HALF_W) && ((RC_HALF_H / 8) * 8 == RC_HALF_H))

groupshared float2 DepthPyramidTile[64];

float2 ReduceDepthRange(float2 a, float2 b)
{
    return float2(min(a.x, b.x), max(a.y, b.y));
}

[numthreads(8, 8, 1)]
void CS_DepthPyramid(uint3 id : SV_DispatchThreadID, uint3 gtid : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    float2 uv = (float2(id.xy) + 0.5) / float2(w, h);
    float4 level1 = PS_Pyr1(float4(float2(id.xy) + 0.5, 0.0, 1.0), uv);
    if (id.x < w && id.y < h)
        CRCGI_Out0[id.xy] = level1;
    DepthPyramidTile[gi] = level1.rg;
    GroupMemoryBarrierWithGroupSync();

    if ((gtid.x & 1u) == 0u && (gtid.y & 1u) == 0u)
    {
        float2 level2 = ReduceDepthRange(ReduceDepthRange(DepthPyramidTile[gi], DepthPyramidTile[gi + 1]),
                                         ReduceDepthRange(DepthPyramidTile[gi + 8], DepthPyramidTile[gi + 9]));
        DepthPyramidTile[gi] = level2;
        if (id.x < w && id.y < h)
            CRCGI_Out1[id.xy / 2] = float4(level2, 0, 1);
    }
    GroupMemoryBarrierWithGroupSync();

    if (id.x < w && id.y < h && (gtid.x & 3u) == 0u && (gtid.y & 3u) == 0u)
    {
        float2 level3 = ReduceDepthRange(ReduceDepthRange(DepthPyramidTile[gi], DepthPyramidTile[gi + 2]),
                                         ReduceDepthRange(DepthPyramidTile[gi + 16], DepthPyramidTile[gi + 18]));
        CRCGI_Out2[id.xy / 4] = float4(level3, 0, 1);
    }
}

#endif
#if !((CRCGI_FUSE_PYRAMID && ((RC_HALF_W / 8) * 8 == RC_HALF_W) && ((RC_HALF_H / 8) * 8 == RC_HALF_H)))
[numthreads(8, 8, 1)]
void CS_Pyr1(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Pyr1(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

#endif
#if !((CRCGI_FUSE_PYRAMID && ((RC_HALF_W / 8) * 8 == RC_HALF_W) && ((RC_HALF_H / 8) * 8 == RC_HALF_H)))
[numthreads(8, 8, 1)]
void CS_Pyr2(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Pyr2(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

#endif
#if !((CRCGI_FUSE_PYRAMID && ((RC_HALF_W / 8) * 8 == RC_HALF_W) && ((RC_HALF_H / 8) * 8 == RC_HALF_H)))
[numthreads(8, 8, 1)]
void CS_Pyr3(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Pyr3(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

#endif
#if (CRCGI_CANVAS_MARGIN > 0)

// World-space canvas: the camera's turn and movement (PS_CamPose) as one 16 x 9 thread group, one thread per grid point. Each round
// every thread writes its point's 28 numbers, 28 threads add one of them up over the 144 points, and every thread solves the same
// 6 x 6 system.
groupshared float CRCGI_TurnShared[144 * CAM_TURN_SUMS];
groupshared float CRCGI_TurnSum[CAM_TURN_SUMS];

[numthreads(16, 9, 1)]
void CS_CamPose(uint3 gtid : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
    float2 g = (float2(gtid.xy) + 0.5) / float2(16.0, 9.0);
    float p[6] = { 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };
    float sums[CAM_TURN_SUMS];
    float n = 0.0;
    [loop]
    for (int it = 0; it < CAM_TURN_ROUNDS; it++)
    {
        CamTurnPoint(g, p, it, sums);
        [unroll]
        for (uint i0 = 0; i0 < CAM_TURN_SUMS; i0++)
            CRCGI_TurnShared[gi * CAM_TURN_SUMS + i0] = sums[i0];
        GroupMemoryBarrierWithGroupSync();
        if (gi < CAM_TURN_SUMS)
        {
            float sum = 0.0;
            for (uint k = 0; k < 144; k++)
                sum += CRCGI_TurnShared[k * CAM_TURN_SUMS + gi];
            CRCGI_TurnSum[gi] = sum;
        }
        GroupMemoryBarrierWithGroupSync();
        [unroll]
        for (uint i1 = 0; i1 < CAM_TURN_SUMS; i1++)
            sums[i1] = CRCGI_TurnSum[i1];
        n = sums[27];
        CamTurnSolve(sums, p);
        GroupMemoryBarrierWithGroupSync();
    }
    if (gi < 2)
        CRCGI_Out0[uint2(gi, 0)] = CamPoseMove(int(gi), p, n);
    if (gi == 2)
        CRCGI_Out0[uint2(2, 0)] = CamPoseMemory();
}

#endif
#if (CRCGI_CANVAS_MARGIN > 0)
[numthreads(8, 8, 1)]
void CS_Cube(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
#if (CRCGI_CANVAS_MARGIN > 0)
    float4 o0 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CANVAS_MARGIN > 0)
    float4 o1 = float4(0, 0, 0, 0);
#endif
    PS_Cube(pos, uv
#if (CRCGI_CANVAS_MARGIN > 0)
        , o0
#endif
#if (CRCGI_CANVAS_MARGIN > 0)
        , o1
#endif
    );
    if (CRCGI_Discarded)
        return;
#if (CRCGI_CANVAS_MARGIN > 0)
    CRCGI_Out0[id.xy] = o0;
#endif
#if (CRCGI_CANVAS_MARGIN > 0)
    CRCGI_Out1[id.xy] = o1;
#endif
}

#endif
#if (CRCGI_CANVAS_MARGIN > 0)
[numthreads(8, 8, 1)]
void CS_Canvas(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
#if (CRCGI_CANVAS_MARGIN > 0)
    float4 o0 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CANVAS_MARGIN > 0)
    float4 o1 = float4(0, 0, 0, 0);
#endif
    PS_Canvas(pos, uv
#if (CRCGI_CANVAS_MARGIN > 0)
        , o0
#endif
#if (CRCGI_CANVAS_MARGIN > 0)
        , o1
#endif
    );
    if (CRCGI_Discarded)
        return;
#if (CRCGI_CANVAS_MARGIN > 0)
    CRCGI_Out0[id.xy] = o0;
#endif
#if (CRCGI_CANVAS_MARGIN > 0)
    CRCGI_Out1[id.xy] = o1;
#endif
}

#endif
[numthreads(8, 8, 1)]
void CS_ContactTiles(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_ContactTiles(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(8, 8, 1)]
void CS_ContactFlat(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_ContactFlat(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(CRCGI_GROUP_X, CRCGI_GROUP_Y, 1)]
void CS_Contact(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    float4 o1 = float4(0, 0, 0, 0);
    PS_Contact(pos, uv
        , o0
        , o1
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
    CRCGI_Out1[id.xy] = o1;
}

[numthreads(8, 8, 1)]
void CS_ProbeTable0(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    float4 o1 = float4(0, 0, 0, 0);
    float4 o2 = float4(0, 0, 0, 0);
    float4 o3 = float4(0, 0, 0, 0);
    PS_ProbeTable0(pos, uv
        , o0
        , o1
        , o2
        , o3
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
    CRCGI_Out1[id.xy] = o1;
    CRCGI_Out2[id.xy] = o2;
    CRCGI_Out3[id.xy] = o3;
}

[numthreads(8, 8, 1)]
void CS_ProbeTable1(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    float4 o1 = float4(0, 0, 0, 0);
    float4 o2 = float4(0, 0, 0, 0);
    float4 o3 = float4(0, 0, 0, 0);
    PS_ProbeTable1(pos, uv
        , o0
        , o1
        , o2
        , o3
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
    CRCGI_Out1[id.xy] = o1;
    CRCGI_Out2[id.xy] = o2;
    CRCGI_Out3[id.xy] = o3;
}

[numthreads(8, 8, 1)]
void CS_ProbeTable2(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    float4 o1 = float4(0, 0, 0, 0);
    float4 o2 = float4(0, 0, 0, 0);
    float4 o3 = float4(0, 0, 0, 0);
    PS_ProbeTable2(pos, uv
        , o0
        , o1
        , o2
        , o3
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
    CRCGI_Out1[id.xy] = o1;
    CRCGI_Out2[id.xy] = o2;
    CRCGI_Out3[id.xy] = o3;
}

[numthreads(8, 8, 1)]
void CS_ProbeTable3(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    float4 o1 = float4(0, 0, 0, 0);
    float4 o2 = float4(0, 0, 0, 0);
    float4 o3 = float4(0, 0, 0, 0);
    PS_ProbeTable3(pos, uv
        , o0
        , o1
        , o2
        , o3
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
    CRCGI_Out1[id.xy] = o1;
    CRCGI_Out2[id.xy] = o2;
    CRCGI_Out3[id.xy] = o3;
}

#if (CRCGI_CASCADES >= 5)
[numthreads(8, 8, 1)]
void CS_ProbeTable4(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
#if (CRCGI_CASCADES >= 5)
    float4 o0 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CASCADES >= 5)
    float4 o1 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CASCADES >= 5)
    float4 o2 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CASCADES >= 5)
    float4 o3 = float4(0, 0, 0, 0);
#endif
    PS_ProbeTable4(pos, uv
#if (CRCGI_CASCADES >= 5)
        , o0
#endif
#if (CRCGI_CASCADES >= 5)
        , o1
#endif
#if (CRCGI_CASCADES >= 5)
        , o2
#endif
#if (CRCGI_CASCADES >= 5)
        , o3
#endif
    );
    if (CRCGI_Discarded)
        return;
#if (CRCGI_CASCADES >= 5)
    CRCGI_Out0[id.xy] = o0;
#endif
#if (CRCGI_CASCADES >= 5)
    CRCGI_Out1[id.xy] = o1;
#endif
#if (CRCGI_CASCADES >= 5)
    CRCGI_Out2[id.xy] = o2;
#endif
#if (CRCGI_CASCADES >= 5)
    CRCGI_Out3[id.xy] = o3;
#endif
}

#endif
#if (CRCGI_CASCADES >= 6)
[numthreads(8, 8, 1)]
void CS_ProbeTable5(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
#if (CRCGI_CASCADES >= 6)
    float4 o0 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CASCADES >= 6)
    float4 o1 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CASCADES >= 6)
    float4 o2 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CASCADES >= 6)
    float4 o3 = float4(0, 0, 0, 0);
#endif
    PS_ProbeTable5(pos, uv
#if (CRCGI_CASCADES >= 6)
        , o0
#endif
#if (CRCGI_CASCADES >= 6)
        , o1
#endif
#if (CRCGI_CASCADES >= 6)
        , o2
#endif
#if (CRCGI_CASCADES >= 6)
        , o3
#endif
    );
    if (CRCGI_Discarded)
        return;
#if (CRCGI_CASCADES >= 6)
    CRCGI_Out0[id.xy] = o0;
#endif
#if (CRCGI_CASCADES >= 6)
    CRCGI_Out1[id.xy] = o1;
#endif
#if (CRCGI_CASCADES >= 6)
    CRCGI_Out2[id.xy] = o2;
#endif
#if (CRCGI_CASCADES >= 6)
    CRCGI_Out3[id.xy] = o3;
#endif
}

#endif
#if (CRCGI_CASCADES >= 7)
[numthreads(8, 8, 1)]
void CS_ProbeTable6(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
#if (CRCGI_CASCADES >= 7)
    float4 o0 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CASCADES >= 7)
    float4 o1 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CASCADES >= 7)
    float4 o2 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CASCADES >= 7)
    float4 o3 = float4(0, 0, 0, 0);
#endif
    PS_ProbeTable6(pos, uv
#if (CRCGI_CASCADES >= 7)
        , o0
#endif
#if (CRCGI_CASCADES >= 7)
        , o1
#endif
#if (CRCGI_CASCADES >= 7)
        , o2
#endif
#if (CRCGI_CASCADES >= 7)
        , o3
#endif
    );
    if (CRCGI_Discarded)
        return;
#if (CRCGI_CASCADES >= 7)
    CRCGI_Out0[id.xy] = o0;
#endif
#if (CRCGI_CASCADES >= 7)
    CRCGI_Out1[id.xy] = o1;
#endif
#if (CRCGI_CASCADES >= 7)
    CRCGI_Out2[id.xy] = o2;
#endif
#if (CRCGI_CASCADES >= 7)
    CRCGI_Out3[id.xy] = o3;
#endif
}

#endif
#if (CRCGI_CASCADES >= 8)
[numthreads(8, 8, 1)]
void CS_ProbeTable7(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
#if (CRCGI_CASCADES >= 8)
    float4 o0 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CASCADES >= 8)
    float4 o1 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CASCADES >= 8)
    float4 o2 = float4(0, 0, 0, 0);
#endif
#if (CRCGI_CASCADES >= 8)
    float4 o3 = float4(0, 0, 0, 0);
#endif
    PS_ProbeTable7(pos, uv
#if (CRCGI_CASCADES >= 8)
        , o0
#endif
#if (CRCGI_CASCADES >= 8)
        , o1
#endif
#if (CRCGI_CASCADES >= 8)
        , o2
#endif
#if (CRCGI_CASCADES >= 8)
        , o3
#endif
    );
    if (CRCGI_Discarded)
        return;
#if (CRCGI_CASCADES >= 8)
    CRCGI_Out0[id.xy] = o0;
#endif
#if (CRCGI_CASCADES >= 8)
    CRCGI_Out1[id.xy] = o1;
#endif
#if (CRCGI_CASCADES >= 8)
    CRCGI_Out2[id.xy] = o2;
#endif
#if (CRCGI_CASCADES >= 8)
    CRCGI_Out3[id.xy] = o3;
#endif
}

#endif
#if (CRCGI_CASCADES >= 8)
#if CRCGI_SHARE_PROBE_DATA && (256 <= 32)
[numthreads(128, 1, 1)]
void CS_Cascade7(uint3 group : SV_GroupID, uint gi : SV_GroupIndex)
{
    const int level = 7;
    uint tile = uint(CascadeTile(level));
    if (gi == 0)
        PrepareProbe(level, int2(group.xy), 0);
    GroupMemoryBarrierWithGroupSync();
    [loop]
    for (uint i = gi; i < tile * tile; i += 128)
    {
        uint2 texel = group.xy * tile + uint2(i % tile, i / tile);
        float4 pos = float4(float2(texel) + 0.5, 0.0, 1.0);
        CRCGI_Out0[texel] = PS_Cascade7(pos, pos.xy / CASC_SIZE);
    }
}
#else
[numthreads(8, 8, 1)]
void CS_Cascade7(uint3 id : SV_DispatchThreadID, uint gi : SV_GroupIndex)
{
#if CRCGI_SHARE_PROBE_DATA
    if (gi == 0)
        PrepareProbe(7, int2(id.xy / uint(CascadeTile(7))), 0);
    GroupMemoryBarrierWithGroupSync();
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / CASC_SIZE;
    CRCGI_Discarded = false;
    float4 o0 = PS_Cascade7(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}
#endif

#endif
#if (CRCGI_CASCADES >= 7)
#if CRCGI_SHARE_PROBE_DATA && (128 <= 32)
[numthreads(128, 1, 1)]
void CS_Cascade6(uint3 group : SV_GroupID, uint gi : SV_GroupIndex)
{
    const int level = 6;
    uint tile = uint(CascadeTile(level));
    if (gi == 0)
        PrepareProbe(level, int2(group.xy), 0);
    GroupMemoryBarrierWithGroupSync();
    [loop]
    for (uint i = gi; i < tile * tile; i += 128)
    {
        uint2 texel = group.xy * tile + uint2(i % tile, i / tile);
        float4 pos = float4(float2(texel) + 0.5, 0.0, 1.0);
        CRCGI_Out0[texel] = PS_Cascade6(pos, pos.xy / CASC_SIZE);
    }
}
#else
[numthreads(8, 8, 1)]
void CS_Cascade6(uint3 id : SV_DispatchThreadID, uint gi : SV_GroupIndex)
{
#if CRCGI_SHARE_PROBE_DATA
    if (gi == 0)
        PrepareProbe(6, int2(id.xy / uint(CascadeTile(6))), 0);
    GroupMemoryBarrierWithGroupSync();
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / CASC_SIZE;
    CRCGI_Discarded = false;
    float4 o0 = PS_Cascade6(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}
#endif

#endif
#if (CRCGI_CASCADES >= 6)
#if CRCGI_SHARE_PROBE_DATA && (64 <= 32)
[numthreads(128, 1, 1)]
void CS_Cascade5(uint3 group : SV_GroupID, uint gi : SV_GroupIndex)
{
    const int level = 5;
    uint tile = uint(CascadeTile(level));
    if (gi == 0)
        PrepareProbe(level, int2(group.xy), 0);
    GroupMemoryBarrierWithGroupSync();
    [loop]
    for (uint i = gi; i < tile * tile; i += 128)
    {
        uint2 texel = group.xy * tile + uint2(i % tile, i / tile);
        float4 pos = float4(float2(texel) + 0.5, 0.0, 1.0);
        CRCGI_Out0[texel] = PS_Cascade5(pos, pos.xy / CASC_SIZE);
    }
}
#else
[numthreads(8, 8, 1)]
void CS_Cascade5(uint3 id : SV_DispatchThreadID, uint gi : SV_GroupIndex)
{
#if CRCGI_SHARE_PROBE_DATA
    if (gi == 0)
        PrepareProbe(5, int2(id.xy / uint(CascadeTile(5))), 0);
    GroupMemoryBarrierWithGroupSync();
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / CASC_SIZE;
    CRCGI_Discarded = false;
    float4 o0 = PS_Cascade5(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}
#endif

#endif
#if (CRCGI_CASCADES >= 5)
#if CRCGI_SHARE_PROBE_DATA && (32 <= 32)
[numthreads(128, 1, 1)]
void CS_Cascade4(uint3 group : SV_GroupID, uint gi : SV_GroupIndex)
{
    const int level = 4;
    uint tile = uint(CascadeTile(level));
    if (gi == 0)
        PrepareProbe(level, int2(group.xy), 0);
    GroupMemoryBarrierWithGroupSync();
    [loop]
    for (uint i = gi; i < tile * tile; i += 128)
    {
        uint2 texel = group.xy * tile + uint2(i % tile, i / tile);
        float4 pos = float4(float2(texel) + 0.5, 0.0, 1.0);
        CRCGI_Out0[texel] = PS_Cascade4(pos, pos.xy / CASC_SIZE);
    }
}
#else
[numthreads(8, 8, 1)]
void CS_Cascade4(uint3 id : SV_DispatchThreadID, uint gi : SV_GroupIndex)
{
#if CRCGI_SHARE_PROBE_DATA
    if (gi == 0)
        PrepareProbe(4, int2(id.xy / uint(CascadeTile(4))), 0);
    GroupMemoryBarrierWithGroupSync();
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / CASC_SIZE;
    CRCGI_Discarded = false;
    float4 o0 = PS_Cascade4(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}
#endif

#endif
#if CRCGI_SHARE_PROBE_DATA && (16 <= 32)
[numthreads(128, 1, 1)]
void CS_Cascade3(uint3 group : SV_GroupID, uint gi : SV_GroupIndex)
{
    const int level = 3;
    uint tile = uint(CascadeTile(level));
    if (gi == 0)
        PrepareProbe(level, int2(group.xy), 0);
    GroupMemoryBarrierWithGroupSync();
    [loop]
    for (uint i = gi; i < tile * tile; i += 128)
    {
        uint2 texel = group.xy * tile + uint2(i % tile, i / tile);
        float4 pos = float4(float2(texel) + 0.5, 0.0, 1.0);
        CRCGI_Out0[texel] = PS_Cascade3(pos, pos.xy / CASC_SIZE);
    }
}
#else
[numthreads(8, 8, 1)]
void CS_Cascade3(uint3 id : SV_DispatchThreadID, uint gi : SV_GroupIndex)
{
#if CRCGI_SHARE_PROBE_DATA
    if (gi == 0)
        PrepareProbe(3, int2(id.xy / uint(CascadeTile(3))), 0);
    GroupMemoryBarrierWithGroupSync();
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / CASC_SIZE;
    CRCGI_Discarded = false;
    float4 o0 = PS_Cascade3(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}
#endif

#if CRCGI_SHARE_PROBE_DATA && (8 <= 32)
[numthreads(64, 1, 1)]
void CS_Cascade2(uint3 group : SV_GroupID, uint gi : SV_GroupIndex)
{
    const int level = 2;
    uint tile = uint(CascadeTile(level));
    if (gi == 0)
        PrepareProbe(level, int2(group.xy), 0);
    GroupMemoryBarrierWithGroupSync();
    [loop]
    for (uint i = gi; i < tile * tile; i += 64)
    {
        uint2 texel = group.xy * tile + uint2(i % tile, i / tile);
        float4 pos = float4(float2(texel) + 0.5, 0.0, 1.0);
        CRCGI_Out0[texel] = PS_Cascade2(pos, pos.xy / CASC_SIZE);
    }
}
#else
[numthreads(8, 8, 1)]
void CS_Cascade2(uint3 id : SV_DispatchThreadID, uint gi : SV_GroupIndex)
{
#if CRCGI_SHARE_PROBE_DATA
    if (gi == 0)
        PrepareProbe(2, int2(id.xy / uint(CascadeTile(2))), 0);
    GroupMemoryBarrierWithGroupSync();
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / CASC_SIZE;
    CRCGI_Discarded = false;
    float4 o0 = PS_Cascade2(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}
#endif

[numthreads(8, 8, 1)]
void CS_Cascade1(uint3 id : SV_DispatchThreadID, uint3 local : SV_GroupThreadID)
{
#if CRCGI_SHARE_PROBE_DATA
    PrepareProbeTile(1, id.xy, local.xy);
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / CASC_SIZE;
    CRCGI_Discarded = false;
    float4 o0 = PS_Cascade1(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(8, 8, 1)]
void CS_Cascade0(uint3 id : SV_DispatchThreadID, uint3 gtid : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
#if CRCGI_SHARE_PROBE_DATA
    PrepareProbeTile(0, id.xy, gtid.xy);
#endif
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    bool inside = all(id.xy < uint2(RC_ATLAS_W0, RC_ATLAS_H0));
    float4 c = 0;
    if (inside)
    {
        c = PS_Cascade0(pos, pos.xy / CASC_SIZE);
        CRCGI_Out0[id.xy] = c;
    }
#if CRCGI_FUSE_PROBE0
    // Match the precision of the atlas that the standalone average reads.
    Probe0Color[gi] = f16tof32(f32tof16(c));
    GroupMemoryBarrierWithGroupSync();
    if (inside && all(gtid.xy % RC_BASE_TILE == 0))
    {
        uint2 probe = id.xy / RC_BASE_TILE;
        float4 avgA, avgB;
        PS_ProbeAvg0(pos, (float2(probe) + 0.5) / P0_SIZE, avgA, avgB);
        CRCGI_Out1[probe] = avgA;
        CRCGI_Out2[probe] = avgB;
    }
#endif
}

#if !CRCGI_FUSE_PROBE0
[numthreads(8, 8, 1)]
void CS_ProbeAvg0(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    float4 o1 = float4(0, 0, 0, 0);
    PS_ProbeAvg0(pos, uv
        , o0
        , o1
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
    CRCGI_Out1[id.xy] = o1;
}

#endif
[numthreads(8, 8, 1)]
void CS_Gather(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Gather(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(8, 8, 1)]
void CS_TemporalRaw(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    float4 o1 = float4(0, 0, 0, 0);
    float4 o2 = float4(0, 0, 0, 0);
    PS_TemporalRaw(pos, uv
        , o0
        , o1
        , o2
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
    CRCGI_Out1[id.xy] = o1;
    CRCGI_Out2[id.xy] = o2;
}

[numthreads(8, 8, 1)]
void CS_Atrous0(uint3 id : SV_DispatchThreadID, uint3 lane : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
#if CRCGI_TILE_ATROUS
    PrepareAtrousTile(0, id.xy, lane.xy, gi);
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    PS_Atrous0(pos, uv
        , o0
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
    if (DenoiseIterations == 1)
        CRCGI_Out1[id.xy] = float4(ShapeGI(InterpolateLight(o0.rgb, uv, sTALin_T, sTALin_S, 2), uv), tex2Dlod(sLuma, float4(uv, 0, 0)).r);
}

[numthreads(8, 8, 1)]
void CS_Atrous1(uint3 id : SV_DispatchThreadID, uint3 lane : SV_GroupThreadID, uint gi : SV_GroupIndex)
{
#if CRCGI_TILE_ATROUS
    PrepareAtrousTile(1, id.xy, lane.xy, gi);
#endif
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    PS_Atrous1(pos, uv
        , o0
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
    if (DenoiseIterations == 2)
        CRCGI_Out1[id.xy] = float4(ShapeGI(InterpolateLight(o0.rgb, uv, sDenTmp_T, sDenTmp_S, 2), uv), tex2Dlod(sLuma, float4(uv, 0, 0)).r);
}

[numthreads(8, 8, 1)]
void CS_Atrous2(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    PS_Atrous2(pos, uv
        , o0
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
    if (DenoiseIterations == 3)
        CRCGI_Out1[id.xy] = float4(ShapeGI(InterpolateLight(o0.rgb, uv, sDenTmp2_T, sDenTmp2_S, 2), uv), tex2Dlod(sLuma, float4(uv, 0, 0)).r);
}

[numthreads(8, 8, 1)]
void CS_Atrous3(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    PS_Atrous3(pos, uv
        , o0
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
    if (DenoiseIterations == 4)
        CRCGI_Out1[id.xy] = float4(ShapeGI(InterpolateLight(o0.rgb, uv, sDenTmp_T, sDenTmp_S, 2), uv), tex2Dlod(sLuma, float4(uv, 0, 0)).r);
}

[numthreads(8, 8, 1)]
void CS_Atrous4(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Atrous4(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(CRCGI_GROUP_X, CRCGI_GROUP_Y, 1)]
void CS_ContactTemporal(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = float4(0, 0, 0, 0);
    PS_ContactTemporal(pos, uv
        , o0
    );
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(CRCGI_GROUP_X, CRCGI_GROUP_Y, 1)]
void CS_ContactBH(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_ContactBH(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(CRCGI_GROUP_X, CRCGI_GROUP_Y, 1)]
void CS_ContactBV(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_ContactBV(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(CRCGI_GROUP_X, CRCGI_GROUP_Y, 1)]
void CS_Resolve(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Resolve(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

[numthreads(CRCGI_GROUP_X, CRCGI_GROUP_Y, 1)]
void CS_Debug(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    CRCGI_Out0.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    float4 pos = float4(float2(id.xy) + 0.5, 0.0, 1.0);
    float2 uv = pos.xy / float2(w, h);
    CRCGI_Discarded = false;
    float4 o0 = PS_Debug(pos, uv);
    if (CRCGI_Discarded)
        return;
    CRCGI_Out0[id.xy] = o0;
}

// CRCGI Compute Offload: the GPU kernel that turns a snapshot into the UI mask (CRCGI_UIMASK). Kept apart from ShaderTracker so the
// parity test can run the same kernel.
#pragma once

#include <cstdint>

namespace crcgi
{
	// Each pair is one captured run (CRCGI_UIMaskFlags bit 1 + i: pair i was captured; bit 5 + i: it is a fog run). R: 1 where a run of
	// UI draws changed the pixel (excluded). G: the fog runs' opacity at the pixel (0 = no fog, 1 = the fog's own colour only).
	inline constexpr const char kMaskKernelSource[] = R"(
cbuffer CRCGI_Engine : register(b0)
{
    float2 CRCGI_BufferSize;
    float2 CRCGI_PixelSize;
    int    CRCGI_FrameCount;
    float  CRCGI_DeltaTime;
    float  CRCGI_AspectRatio;
    uint   CRCGI_UIMaskFlags;
};
Texture2D<float4> Before0 : register(t3);
Texture2D<float4> After0 : register(t4);
Texture2D<float4> Before1 : register(t5);
Texture2D<float4> After1 : register(t6);
Texture2D<float4> Before2 : register(t7);
Texture2D<float4> After2 : register(t8);
Texture2D<float4> Before3 : register(t9);
Texture2D<float4> After3 : register(t10);
#if defined(CRCGI_SPIRV) && defined(__spirv__)
[[vk::image_format("rg8")]]
#elif defined(CRCGI_SPIRV)
[[spv::format_rg8]]
#endif
RWTexture2D<float4> Mask : register(u0);

// The opacity a of a fog layer at p. Fog blends its colour F over the picture: after = (1 - a) before + a F, with a and F changing
// slowly across the screen. Over a 9 x 9 window (every other pixel) after against before is then a line of slope 1 - a, which gives a
// where the picture has texture. On flat colour only a lower bound is known (F within 0..1): what the change needs at least.
// Specialised per pair of textures (CRCGI_RUN(0) ... (3)): texture objects passed as function arguments do not survive the translation
// to OpenGL (their texture unit is lost), so each run's functions name its own textures.
#define CRCGI_RUN(N)                                                                                                        \
float CRCGI_FogOpacity##N(int2 p)                                                                                           \
{                                                                                                                           \
    int2 last = int2(CRCGI_BufferSize) - 1;                                                                         \
    float3 sb = 0, sa = 0, sbb = 0, sab = 0;                                                                        \
    [unroll]                                                                                                        \
    for (int y = -4; y <= 4; y += 2)                                                                                \
    {                                                                                                               \
        [unroll]                                                                                                    \
        for (int x = -4; x <= 4; x += 2)                                                                            \
        {                                                                                                           \
            int3 q = int3(clamp(p + int2(x, y), int2(0, 0), last), 0);                                              \
            float3 b = Before##N.Load(q).rgb, a = After##N.Load(q).rgb;                                                            \
            sb += b;                                                                                                \
            sa += a;                                                                                                \
            sbb += b * b;                                                                                           \
            sab += a * b;                                                                                           \
        }                                                                                                           \
    }                                                                                                               \
    float3 mb = sb / 25.0, ma = sa / 25.0;                                                                          \
    float3 vb = max(sbb / 25.0 - mb * mb, 0.0), cab = sab / 25.0 - ma * mb;                                         \
    float v = vb.r + vb.g + vb.b;                                                                                   \
    float fromSlope = saturate(1.0 - (cab.r + cab.g + cab.b) / max(v, 1.0e-8));                                     \
    float3 b0 = Before##N.Load(int3(p, 0)).rgb, d = After##N.Load(int3(p, 0)).rgb - b0;                                            \
    float3 room = max(d >= 0.0 ? 1.0 - b0 : b0, 1.0e-3);                                                            \
    float3 need = abs(d) / room;                                                                                    \
    float atLeast = saturate(max(need.r, max(need.g, need.b)));                                                     \
    return max(atLeast, lerp(atLeast, fromSlope, saturate(v / 3.0e-3)));                                            \
}                                                                                                                           \
void CRCGI_AddRun##N(int2 p, inout float3 ui, inout float fog)                                                              \
{                                                                                                                           \
    if ((CRCGI_UIMaskFlags & (2u << N)) == 0u)                                                                              \
        return;                                                                                                             \
    if ((CRCGI_UIMaskFlags & (32u << N)) != 0u)                                                                             \
        fog = max(fog, CRCGI_FogOpacity##N(p));                                                                             \
    else                                                                                                                    \
        ui = max(ui, abs(After##N.Load(int3(p, 0)).rgb - Before##N.Load(int3(p, 0)).rgb));                                  \
}
CRCGI_RUN(0)
CRCGI_RUN(1)
CRCGI_RUN(2)
CRCGI_RUN(3)

[numthreads(8, 8, 1)]
void CS_UIMaskDelta(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= (uint)CRCGI_BufferSize.x || id.y >= (uint)CRCGI_BufferSize.y)
        return;
    int3 p = int3(id.xy, 0);
    float3 d = float3(0, 0, 0);
    float fog = 0.0;
    CRCGI_AddRun0(p.xy, d, fog);
    CRCGI_AddRun1(p.xy, d, fog);
    CRCGI_AddRun2(p.xy, d, fog);
    CRCGI_AddRun3(p.xy, d, fog);
    Mask[id.xy] = float4((max(d.r, max(d.g, d.b)) > (1.0 / 512.0)) ? 1.0 : 0.0, fog, 0, 0);
}
)";
	inline constexpr const char kMaskKernelEntry[] = "CS_UIMaskDelta";

	// The previews in the Shader Exclusion tab (made only while they are shown), scaled down into RGBA8 textures the overlay draws. Each texel
	// looks at a 4 x 4 grid over its footprint, so thin UI (text) stays visible, and counts itself in Counts when anything in it is
	// captured (the overlay reads the counts back a few frames later: "x % of the screen", or empty). HDR pictures are brought to SDR
	// sRGB (the overlay converts its own colours for HDR): CRCGI_PREVIEW_COLOR_SPACE is ReShade's BUFFER_COLOR_SPACE.
	//   CRCGI_PREVIEW_SHADER 0, CS_UIPreview: everything excluded. t0 the picture, t2 the mask. u0 the picture with the mask as alpha (the
	//     captured layer alone), u1 the picture, u2 white with the mask as alpha, u3 Counts (texel 0).
	//   CRCGI_PREVIEW_SHADER 1, CS_UIPreviewShader: what one shader drew. t0 the target after its draws (or the picture), t3 the target
	//     right before its first draw. u0 its pixels with their coverage as alpha, u1 Counts (texel 1).
	inline constexpr const char kPreviewKernelSource[] = R"(
#if defined(CRCGI_SPIRV)
SamplerState LinearClamp : register(s1, space1);
#else
SamplerState LinearClamp : register(s1);
#endif
#if defined(CRCGI_SPIRV) && defined(__spirv__)
#define CRCGI_RGBA8 [[vk::image_format("rgba8")]]
#define CRCGI_R32UI [[vk::image_format("r32ui")]]
#elif defined(CRCGI_SPIRV)
#define CRCGI_RGBA8 [[spv::format_rgba8]]
#define CRCGI_R32UI [[spv::format_r32ui]]
#else
#define CRCGI_RGBA8
#define CRCGI_R32UI
#endif

float3 LinearToSRGB(float3 c)
{
    c = saturate(c);
    return (c <= 0.0031308) ? c * 12.92 : 1.055 * pow(c, 1.0 / 2.4) - 0.055;
}

float3 ToDisplay(float3 c)
{
#if CRCGI_PREVIEW_COLOR_SPACE == 2
    // scRGB: linear, 1.0 = 80 nits; SDR white placed at 203 nits (ITU-R BT.2408)
    return LinearToSRGB(max(c, 0.0) * (80.0 / 203.0));
#elif CRCGI_PREVIEW_COLOR_SPACE == 3 || CRCGI_PREVIEW_COLOR_SPACE == 4
    c = max(c, 0.0);
  #if CRCGI_PREVIEW_COLOR_SPACE == 3
    // HDR10: PQ to nits
    const float m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
    float3 p = pow(c, 1.0 / m2);
    c = 10000.0 * pow(max(p - c1, 0.0) / (c2 - c3 * p), 1.0 / m1);
  #else
    // HLG: inverse OETF and a 1000-nit display (system gamma 1.2)
    const float a = 0.17883277, b = 0.28466892, cc = 0.55991073;
    c = (c <= 0.5) ? c * c / 3.0 : (exp((c - cc) / a) + b) / 12.0;
    float y = dot(c, float3(0.2627, 0.6780, 0.0593));
    c = 1000.0 * c * pow(max(y, 1e-6), 0.2);
  #endif
    // BT.2020 to BT.709 primaries, SDR white at 203 nits
    c = float3(dot(c, float3( 1.6605, -0.5876, -0.0728)),
               dot(c, float3(-0.1246,  1.1329, -0.0083)),
               dot(c, float3(-0.0182, -0.1006,  1.1187)));
    return LinearToSRGB(max(c, 0.0) / 203.0);
#else
    return saturate(c);   // SDR: already display encoded
#endif
}

#if CRCGI_PREVIEW_SHADER

Texture2D<float4> After  : register(t0);
Texture2D<float4> Before : register(t3);
CRCGI_RGBA8 RWTexture2D<float4> ShaderLayer : register(u0);
CRCGI_R32UI RWTexture2D<uint>   Counts      : register(u1);

[numthreads(8, 8, 1)]
void CS_UIPreviewShader(uint3 id : SV_DispatchThreadID)
{
    uint w, h, sw, sh;
    ShaderLayer.GetDimensions(w, h);
    After.GetDimensions(sw, sh);
    if (id.x >= w || id.y >= h)
        return;
    // the same test as the UI mask: a pixel the shader drew differs from what was there before its first draw
    const float2 scale = float2(sw, sh) / float2(w, h);
    float3 color = 0.0;
    float changed = 0.0;
    [unroll] for (int y = 0; y < 4; ++y)
    [unroll] for (int x = 0; x < 4; ++x)
    {
        const int2 px = min(int2((float2(id.xy) + (float2(x, y) + 0.5) / 4.0) * scale), int2(sw, sh) - 1);
        const float3 a = After.Load(int3(px, 0)).rgb;
        const float3 d = abs(a - Before.Load(int3(px, 0)).rgb);
        if (max(d.r, max(d.g, d.b)) > (1.0 / 512.0))
        {
            color += a;
            changed += 1.0;
        }
    }
    ShaderLayer[id.xy] = float4(changed > 0.0 ? ToDisplay(color / changed) : 0.0, changed / 16.0);
    if (changed > 0.0)
        InterlockedAdd(Counts[uint2(1, 0)], 1u);
}

#else

Texture2D<float4> Picture : register(t0);
Texture2D<float4> UIMask  : register(t2);
CRCGI_RGBA8 RWTexture2D<float4> Layer    : register(u0);
CRCGI_RGBA8 RWTexture2D<float4> Full     : register(u1);
CRCGI_RGBA8 RWTexture2D<float4> MaskView : register(u2);
CRCGI_R32UI RWTexture2D<uint>   Counts   : register(u3);

[numthreads(8, 8, 1)]
void CS_UIPreview(uint3 id : SV_DispatchThreadID)
{
    uint w, h;
    Layer.GetDimensions(w, h);
    if (id.x >= w || id.y >= h)
        return;
    const float2 texel = 1.0 / float2(w, h);
    float3 color = 0.0;
    float mask = 0.0;
    [unroll] for (int y = 0; y < 4; ++y)
    [unroll] for (int x = 0; x < 4; ++x)
    {
        const float2 uv = (float2(id.xy) + (float2(x, y) + 0.5) / 4.0) * texel;
        color += Picture.SampleLevel(LinearClamp, uv, 0).rgb;
        mask += UIMask.SampleLevel(LinearClamp, uv, 0).r;
    }
    color = ToDisplay(color / 16.0);
    mask = saturate(mask / 16.0);
    Layer[id.xy] = float4(color, mask);
    Full[id.xy] = float4(color, 1.0);
    MaskView[id.xy] = float4(1.0, 1.0, 1.0, mask);
    if (mask > 0.0)
        InterlockedAdd(Counts[uint2(0, 0)], 1u);
}

#endif
)";
	inline constexpr const char kPreviewKernelEntry[] = "CS_UIPreview";
	inline constexpr const char kPreviewShaderKernelEntry[] = "CS_UIPreviewShader";
	inline constexpr uint32_t kPreviewMaxWidth = 960;        // the preview textures' width at most (the picture's aspect ratio)

	// The For Nerds tab's pass inspector: one texture of the effect (bound at t3) drawn into an RGBA8 preview, one channel or all,
	// scaled and offset (EngineConstants: inspect_scale, inspect_bias, inspect_channel). Not-a-number and infinity show magenta.
	inline constexpr const char kInspectKernelSource[] = R"(
cbuffer CRCGI_Engine : register(b0)
{
    float2 CRCGI_BufferSize;
    float2 CRCGI_PixelSize;
    int    CRCGI_FrameCount;
    float  CRCGI_DeltaTime;
    float  CRCGI_AspectRatio;
    uint   CRCGI_UIMaskFlags;
    uint   CRCGI_OptimizationFlags;
    float  CRCGI_InspectScale;
    float  CRCGI_InspectBias;
    uint   CRCGI_InspectChannel;
    uint   CRCGI_InspectPad;
};
#if defined(CRCGI_SPIRV) && defined(__spirv__)
#define CRCGI_RGBA8 [[vk::image_format("rgba8")]]
#elif defined(CRCGI_SPIRV)
#define CRCGI_RGBA8 [[spv::format_rgba8]]
#else
#define CRCGI_RGBA8
#endif

Texture2D<float4> Source : register(t3);
CRCGI_RGBA8 RWTexture2D<float4> View : register(u0);

float3 Heat(float x)
{
    x = saturate(x);
    return saturate(float3(1.5 - abs(4.0 * x - 3.0), 1.5 - abs(4.0 * x - 2.0), 1.5 - abs(4.0 * x - 1.0)));
}

float3 OctNormal(float2 e)
{
    float3 n = float3(e, 1.0 - abs(e.x) - abs(e.y));
    float t = saturate(-n.z);
    n.xy += float2(n.x >= 0.0 ? -t : t, n.y >= 0.0 ? -t : t);
    return normalize(n) * 0.5 + 0.5;
}

[numthreads(8, 8, 1)]
void CS_Inspect(uint3 id : SV_DispatchThreadID)
{
    uint w, h, sw, sh;
    View.GetDimensions(w, h);
    Source.GetDimensions(sw, sh);
    if (id.x >= w || id.y >= h)
        return;
    const int2 px = min(int2((float2(id.xy) + 0.5) / float2(w, h) * float2(sw, sh)), int2(sw, sh) - 1);
    const float4 v = Source.Load(int3(px, 0));
    if (any(isnan(v)) || any(isinf(v)))
    {
        View[id.xy] = float4(1, 0, 1, 1);
        return;
    }
    float3 c;
    if (CRCGI_InspectChannel == 1u)      c = v.rrr;
    else if (CRCGI_InspectChannel == 2u) c = v.ggg;
    else if (CRCGI_InspectChannel == 3u) c = v.bbb;
    else if (CRCGI_InspectChannel == 4u) c = v.aaa;
    else if (CRCGI_InspectChannel == 5u) c = Heat(v.r * CRCGI_InspectScale + CRCGI_InspectBias);
    else if (CRCGI_InspectChannel == 6u) c = OctNormal(v.rg);
    else if (CRCGI_InspectChannel == 7u) c = OctNormal(v.rg * 2.0 - 1.0);
    else                                 c = v.rgb;
    if (CRCGI_InspectChannel < 5u)
        c = c * CRCGI_InspectScale + CRCGI_InspectBias;
    View[id.xy] = float4(saturate(c), 1.0);
}
)";
	inline constexpr const char kInspectKernelEntry[] = "CS_Inspect";
	inline constexpr uint32_t kInspectWidth = 512, kInspectHeight = 288;   // the inspector's view (displayed at the source's aspect)
}

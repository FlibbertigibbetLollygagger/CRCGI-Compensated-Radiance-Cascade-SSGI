//! Settings denoiser
// ============================================================================
// SECTION: Denoiser
// Temporal Accumulation (both), then two groups with their own settings and their own history: Occlusion Denoise (the Occlusion's
// history and blur) and GI Denoise (the GI's history, the far cascades' accumulation and jitter, the a-trous filter).
// ============================================================================

uniform bool TemporalOn <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_label = "Temporal Accumulation";
    ui_tooltip = "Blends the GI and the Occlusion (lighting only, never the game image) with previous frames, moved with the motion and "
                 "rejected where depth or light disagree. Each keeps its own history (GI Denoise and Occlusion Denoise below). The GI's runs "
                 "on the raw light before its spatial filter; the cascades from Far Cascades: Accumulate From Cascade onwards also keep "
                 "their own longer history. Off = every frame stands alone: the GI and the Occlusion are noisy, and the history settings "
                 "below do nothing (the spatial filters still work).";
> = true;

uniform float OcclusionTemporalFrames <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_text = "\n- Occlusion Denoise -\nThe Occlusion's own history and blur, kept apart from the GI's.";
    ui_type = "slider"; ui_min = 1.0; ui_max = 64.0; ui_step = 0.5;
    ui_label = "Occlusion Frames Accumulated";
    ui_tooltip = "About how many frames the Occlusion's history represents, separate from the GI's Frames Accumulated.\n"
                 "1 = no history. Higher = steadier occlusion, but longer trails behind moving objects. The history is held inside the "
                 "range of this frame's neighbours on the same surface, so it never drifts far. Needs Temporal Accumulation.";
> = 16.0;

uniform float OcclusionBlur <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Occlusion Blur";
    ui_tooltip = "Blends the depth-aware separable filter, separate from the GI denoise. At 0 only temporal filtering and the surround remain. Above 1 the outer taps spread farther.";
> = 1.4;

uniform float OcclusionDepthSharpness <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Occlusion Depth Sharpness";
    ui_tooltip = "How strictly the Occlusion blur stays on the texel's own surface.\n"
                 "Higher = it stops at smaller depth steps (less smoothing across bumps and creases). Lower = more smoothing across "
                 "them.";
> = 0.45;

uniform float TemporalFrames <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_text = "\n- GI Denoise -\nThe GI's history, the far cascades' accumulation and the GI's spatial filter.";
    ui_type = "slider"; ui_min = 1.0; ui_max = 64.0; ui_step = 0.5;
    ui_label = "Frames Accumulated";
    ui_tooltip = "About how many frames the GI history represents. 1 = no accumulation. Higher = steadier light but longer trails when "
                 "the light changes. Far cascades accumulate more on top of this (see Far Cascades: Accumulation Growth), up to 64 "
                 "frames.";
> = 16.0;

uniform float TemporalLightGuard <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Light Change Guard";
    ui_tooltip = "Drops the history where the light really changed. Differences inside the pixel's own noise are ignored first, so noise never "
                 "counts as a change. A relative brightness difference of this value beyond the noise gives no blend at all, half of it gives half. "
                 "Lower = stricter (less ghosting, less smoothing).";
> = 0.75;

uniform float TemporalDepthGuard <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 1.0; ui_step = 0.005;
    ui_label = "Depth Change Guard";
    ui_tooltip = "Drops the history where the surface moved: a relative depth difference of this value gives no blend. Stops light "
                 "trailing behind moving objects and in newly revealed areas. Lower = stricter.";
> = 0.65;

uniform float MotionRejection <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 200.0; ui_step = 1.0;
    ui_label = "Motion Mismatch Rejection";
    ui_tooltip = "How much the history is distrusted where the estimated motion could not find a good match (fast motion, moving "
                 "objects). There the history is held close to the current frame's brightness (within its own noise) and its weight "
                 "lowered, at most to half, so the accumulation keeps running while anything moves. Higher = shorter trails, 0 = trust "
                 "the motion everywhere.";
> = 6.0;

uniform float TemporalJitter <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Ray Jitter Accumulation";
    ui_tooltip = "Rotates every ray's start position and direction a little each frame (a 16-frame cycle) and lets the history average them, so "
                 "thin or sparse geometry converges instead of sliding through a fixed pattern. The amount fades with each pixel's history "
                 "confidence: new or rejected pixels use nearly fixed rays (no grain), settled pixels get the full jitter. 0 = fixed pattern.\n"
                 "Only works with Temporal Accumulation on.";
> = 0.3;

uniform int FarAccumStart <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Far Cascades: Accumulate From Cascade";
    ui_tooltip = "Cascades from this one onwards (1 = nearest) keep their own history, are jittered every frame, and accumulate more the "
                 "farther they are. Far cascades have few, long rays, so their noise is large and static and cannot be filtered "
                 "spatially, accumulating jittered samples averages it out. Lower = steadier near-mid range, slower to react.";
> = 2;

uniform float FarAccumGrowth <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Far Cascades: Accumulation Growth";
    ui_tooltip = "Each cascade from Far Cascades: Accumulate From Cascade onwards accumulates Frames Accumulated times this, once more "
                 "for every step past the start cascade, capped at 64 frames. 1 = the same as the rest of the GI. Higher = steadier far "
                 "light that reacts more slowly to lighting changes.";
> = 1.3;

uniform float FarJitter <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Far Cascades: Jitter";
    ui_tooltip = "Moves the far cascades' probes within their tile, and their rays within their direction cell, a little every frame, so "
                 "the accumulated history covers the whole tile instead of one fixed point. This is what removes the static noise of the "
                 "far cascades. The probes move by whole texels within the middle half of the tile (cascade 3) or its middle quarter (cascade 4 "
                 "and up), and only onto the same surface. The ray part fades with each probe's history confidence, like Ray Jitter "
                 "Accumulation. 0 = fixed pattern (the static noise stays).";
> = 0.25;

uniform int DenoiseIterations <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0; ui_max = 5;
    ui_label = "Denoise Iterations";
    ui_tooltip = "Edge-aware a-trous passes (5 x 5 taps each) on the accumulated light at the effect's resolution, before the upsample. "
                 "0 = off (only the temporal accumulation; the other denoise settings then do nothing, Debug View > GI Before Denoise "
                 "shows the light without it).\n"
                 " The tap spacing doubles every pass (1, 2, 4, 8, 16 x Denoise Tap Spacing), "
                 "so each extra pass roughly doubles the reach: 2 = about 6 texels, 4 = 30, 5 = 62 effect texels each side (at Denoise Tap "
                 "Spacing 1). Passes never blur across depth edges or surface corners. Settled, clean pixels stay sharp on their own; noisy "
                 "and young ones are blurred widely. 5 = very smooth, RTGI-like. 2-3 = sharper and cheaper. The Occlusion has its own "
                 "filter (Occlusion Denoise).";
> = 5;

uniform float DenoiseBlurStrength <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 8.0; ui_step = 0.1;
    ui_label = "Denoise Blur Strength";
    ui_tooltip = "How much brightness difference the filter averages across (the luminance edge stop). Low = it keeps every light/dark boundary, "
                 "including the noise itself (grainier). High = it blurs light patterns together as long as depth and normal agree (very smooth, "
                 "softer light detail). Depth and normal edges are never crossed at any value.";
> = 4.0;

uniform float DenoiseStep <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Denoise Tap Spacing (texels)";
    ui_tooltip = "Scales the tap spacing of every denoise pass (1 = contiguous taps in the first pass, doubling per pass). Above 1 the reach grows "
                 "without extra passes, but faint grid patterns can appear. Below 1 the filter is finer and softer.";
> = 0.9;

uniform float DenoiseVarianceGuide <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Variance Guided Denoise";
    ui_tooltip = "Lets the measured noise of each pixel (from its accumulated history, or its neighbourhood while it is new) steer the filter: "
                 "noisy pixels blur widely, clean ones stay sharp, so real lighting edges (a shadow boundary, a bright patch) survive. 0 = only "
                 "depth and normal guide the filter (smoothest, softens light detail).";
> = 0.95;

uniform float DenoiseDepthScale <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 20.0;
    ui_label = "Denoise Distance Shrink";
    ui_tooltip = "Makes the blur smaller on distant surfaces (fewer pixels cover them, so a smaller kernel is enough). 0 = no shrink. "
                 "Too high under-filters the distance.";
> = 0.0;

uniform int DenoiseDepthMode <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Surface plane\0Relative depth\0Absolute depth\0";
    ui_label = "Denoise Edge Test";
    ui_tooltip = "How a tap is judged to be on the same surface as the pixel.\n"
                 "Surface plane: distance from the pixel's tangent plane (grazing floors stay smooth, objects in front or behind are "
                 "rejected).\n"
                 "Relative depth: depth difference relative to distance.\n"
                 "Absolute depth: plain depth difference (strict near, loose far).";
> = 1;

uniform float DenoiseDepthSharpness <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 8.0;
    ui_label = "Denoise Edge Sharpness";
    ui_tooltip = "Strength of the edge test chosen in Denoise Edge Test. Higher = stricter (stops at smaller depth steps, more residual "
                 "noise near edges). Lower = more blur across edges.";
> = 1.75;

uniform float DenoiseNormalPower <
    ui_category = "Denoiser"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Denoise Normal Power";
    ui_tooltip = "Taps count by their normal agreement raised to this. Higher = the blur stops at creases and corners. Lower = it blurs "
                 "across them.";
> = 0.5;

// ============================================================================
// SECTION: Edge Anti-Aliasing
// A morphological anti-aliasing pass (in the manner of SMAA 1x) on depth silhouettes, after everything else.
// ============================================================================

uniform bool EdgeAA <
    ui_category = "Edge Anti-Aliasing"; ui_category_closed = true;
    ui_label = "Silhouette Anti-Aliasing (SMAA)";
    ui_tooltip = "Smooths the stair-steps along silhouettes after the GI and the Occlusion are composited: the GI is traced at a lower "
                 "resolution and upsampled per pixel, so its edge follows the depth buffer's pixel staircase. Edges are found from depth "
                 "(by the full-resolution geometry pass), so textures, text and the UI are never blurred, only where one object stands in "
                 "front of another. Look at a silhouette against a lit wall to compare. CRCGI_EDGE_AA 0 removes its passes.";
> = true;

uniform float EdgeAAQuality <
    ui_category = "Edge Anti-Aliasing"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Silhouette AA Quality";
    ui_tooltip = "1 = quality, 0 = performance. Sets how far along an edge it searches (4 to 24 pixels each way: longer, shallower "
                 "staircases get a smooth gradient) and how small a depth step counts as a silhouette (3 % down to 1 % of the depth). "
                 "Only edge pixels pay for the search.";
> = 0.75;


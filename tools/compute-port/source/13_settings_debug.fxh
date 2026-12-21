//! Settings debug
// ============================================================================
// SECTION: Debug
// Look inside the pipeline. Leave on Off for normal use.
// ============================================================================

uniform int DebugView <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off\0GI Only\0Bounce Only, no sky\0Cascade Visibility\0Normals\0Hit Radiance Buffer\0Linear Depth\0Object Thickness (red = thin)\0GI Before Denoise\0Occlusion\0Motion Flow\0Emitters (sampled light and light sources)\0Field of View Estimate\0";
    ui_label = "Debug View";
    ui_tooltip = "Replaces the picture with an internal buffer, to check one stage at a time. GI-type views use Debug Gain.\n"
                 "GI Only / Bounce Only: the light by itself (the first thing to look at while tuning, it ignores GI Intensity).\n"
                 "Cascade Visibility: the share of rays that reach nothing in any cascade (open sky or the far end of "
                 "the reach), from the GI's own merge.\n"
                 "Normals: a flat wall must be one even colour, speckle means the Field of View or depth setup is off.\n"
                 "Linear Depth: the sky must be clearly separate from the terrain (Sky Rejection Depth).\n"
                 "Object Thickness: red = thin (the measured thickness against Object Thickness Cap).\n"
                 "Occlusion: the darkening factor of the Occlusion section (mid grey = none, darker = occluded).\n"
                 "Emitters: what the shader samples light from and what it treats as a light source (grey = sampled light, orange = "
                 "emitter, black = nothing sampled).\n"
                 "For the rebuilt normals and the off-screen canvas see Normals / Canvas View.";
> = 0;

uniform float DebugGain <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 1.0; ui_max = 40.0;
    ui_label = "Debug Gain";
    ui_tooltip = "Brightness multiplier for the GI-type debug views and the single-cascade view. It has no effect on the normal image.";
> = 6.0;

uniform int CascadeDebugLevel <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off\0Cascade 1 (nearest)\0Cascade 2\0Cascade 3\0Cascade 4\0Cascade 5\0Cascade 6 (needs CRCGI_CASCADES 6)\0";
    ui_label = "Show Single Cascade";
    ui_tooltip = "Shows ONE cascade on its own interval, with nothing merged in from the farther cascades (1 = nearest). Use it to tune "
                 "Cascade Reach, the ray steps and the far-cascade accumulation.";
> = 0;

uniform int CascadeDebugMode <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Radiance (interval only)\0Hit Coverage (fraction of rays that hit/blocked)\0Cascade Probes\0";
    ui_label = "Cascade Debug Shows";
    ui_tooltip = "What the single-cascade view shows. Radiance: the light that cascade's rays picked up (times Debug Gain). Hit "
                 "Coverage: the fraction of its rays that hit or were blocked (white = everything hit), which shows how much of the "
                 "screen the cascade actually reaches.\n"
                 "Cascade Probes: where every probe of every cascade sits this frame, as dots over the dimmed picture (one colour per "
                 "cascade, nearest first: white, cyan, green, yellow, magenta, blue; larger dots for the coarser cascades). A ring "
                 "instead of a dot is a probe that could not be placed on a solid surface: orange = on a thin feature, red = on the sky "
                 "or beyond Max GI Distance. With Show Single Cascade set, only that cascade is drawn. Works without Show Single Cascade.";
> = 1;

// ============================================================================
// SECTION: Debug: Normals & Canvas
// The rebuilt normals and the off-screen canvas.
// ============================================================================

uniform int GBufferDebugView <
    ui_category = "Debug: Normals & Canvas"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off\0Normals As Used (rebuilt from depth)\0Off-Screen Canvas (whole canvas, screen outlined)\0Off-Screen Light Only (GI from the canvas)\0";
    ui_label = "Normals / Canvas View";
    ui_tooltip = "Separate from Debug View.\n"
                 "Normals As Used: the normals the effect rebuilds from depth, in its view space (x right, y down, z away, times 0.5 "
                 "plus 0.5).\n"
                 "Off-Screen Canvas: the whole canvas scaled to the screen. The yellow frame is the visible screen, outside it is the "
                 "remembered border (blue = nothing remembered there yet).\n"
                 "Off-Screen Light Only: the GI with every on-screen hit treated as a blocker without light and no sky, so only light "
                 "found in the canvas border remains (times Debug Gain).";
> = 0;

// The view numbers the code tests: 3 normals, 7 canvas, 8 off-screen light only.
int GBView() { return (GBufferDebugView == 1) ? 3 : ((GBufferDebugView == 2) ? 7 : ((GBufferDebugView == 3) ? 8 : 0)); }


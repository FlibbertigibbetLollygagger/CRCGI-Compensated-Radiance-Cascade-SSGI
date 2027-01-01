//! Settings debug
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
    ui_tooltip = "Replaces the picture with the cascades' light, to check one stage at a time (times Debug Gain, on Debug Albedo).\n"
                 "GI Only / Bounce Only: the light by itself (the first thing to look at while tuning, it ignores GI Intensity).\n"
                 "Cascade Visibility: the share of rays that reach nothing in any cascade (open sky or the far end of the reach), from "
                 "the GI's own merge.\n"
                 "GI Before Denoise: the light as gathered, before the accumulation and the denoise.";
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
    ui_tooltip = "Shows ONE cascade on its own interval, with nothing merged in from the farther cascades (1 = nearest). Use it to "
                 "tune Cascade Reach, the ray steps, the per-cascade denoise and the far-cascade accumulation.";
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
                 "cascade, nearest first: white, cyan, green, yellow, magenta, blue, salmon, brown; larger dots for the coarser cascades). A ring "
                 "instead of a dot is a probe that could not be placed on a solid surface: orange = on a thin feature, red = on the "
                 "sky or beyond Max GI Distance. With Show Single Cascade set, only that cascade is drawn. Works without Show Single "
                 "Cascade.";
> = 0;

uniform int DebugAlbedo <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Black\0White\0";
    ui_label = "Debug Albedo";
    ui_tooltip = "What the light of these views falls on. Black: only the light shows, and black means none. White: like light on "
                 "white paper, white means none and every light shows as its colour, which makes weak and tinted light easier to see.";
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
    ui_tooltip = "Comes before Debug View when both are on.\n"
                 "Occlusion: the whole darkening factor as the picture gets it (mid grey = none, darker = occluded, lighter = lit up "
                 "by a negative amount).\n"
                 "CTAO Attenuation: where and how much of the occlusion is taken away, over the dimmed picture. Orange = the place is "
                 "a light source (Emitter Influence: Occlusion), cyan = a thin feature (Thin Feature "
                 "Rejection), blue = beyond Max Occlusion Distance, dark grey = the middle of a flat surface, where nothing can "
                 "occlude and nothing is worked out. The stronger the colour, the more is gone.";
> = 0;

uniform int ShaderDebugView <
    ui_category = "Debug"; ui_category_closed = false;
    ui_text = "\n- Shader -\nMotion, camera, geometry, light sources and the off-screen canvas.";
    ui_type = "combo";
    ui_items = "Off\0Normals\0Normals of the Cascades\0Linear Depth\0Object Thickness (red = thin)\0Motion Flow\0Emitters (sampled light and light sources)\0Field of View Estimate\0Off-Screen Canvas\0Off-Screen Light Only\0";
    ui_label = "Shader View";
    ui_tooltip = "What the shader rebuilds or measures from the picture and the depth buffer. Comes before the other two views when "
                 "several are on.\n"
                 "Normals: every pixel's normal, rebuilt from depth (x right, y down, z away, times 0.5 plus 0.5). A flat wall must be "
                 "one even colour, speckle means the Field of View or depth setup is off.\n"
                 "Normals of the Cascades: the smoothed ones the rays and probes use.\n"
                 "Linear Depth: the sky must be clearly separate from the terrain (Sky Rejection Depth).\n"
                 "Object Thickness: red = thin (the measured thickness against Object Thickness Cap).\n"
                 "Motion Flow: the motion estimate (grey = still, blue = no good match).\n"
                 "Emitters: what the shader samples light from and what it treats as a light source (grey = sampled light, orange = "
                 "emitter, black = nothing sampled).\n"
                 "Field of View Estimate: a scale of 30 to 150 degrees across the top (white = the estimate, blue = the slider, green "
                 "= measured this frame).\n"
                 "Off-Screen Canvas: everything it remembers, the visible screen outlined in yellow (dark blue = nothing remembered "
                 "yet). World-space memory is shown from inside its cube: the game's view in the middle and nearly everything around it, the edges of the cube in grey.\n"
                 "Off-Screen Light Only: the GI with every on-screen hit treated as a blocker without light and no sky, so only light "
                 "found in the canvas remains (times Debug Gain).";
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


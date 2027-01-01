//! Settings sky
// ============================================================================
// SECTION: Sky
// Tintable sky light, gated by the cascades' visibility.
// ============================================================================

uniform bool ProcessSkyColor <
    ui_category = "Sky"; ui_category_closed = true;
    ui_label = "Sky Light";
    ui_tooltip = "Adds a tintable sky ambient to the GI, gated by the cascades' own visibility: probe directions that escape upward "
                 "carry sky light, blocked ones do not. Open areas get sky light, crevices do not, and nothing gets darker. Needs Sky "
                 "Light Strength above 0. Look at Debug View > Cascade Visibility.";
> = true;

uniform int SkyColorSource <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Scene Sky (sampled)\0Custom Color\0Blend Scene Sky + Custom\0";
    ui_label = "Sky Color Source";
    ui_tooltip = "Where the sky tint comes from. Scene Sky: the average hue of the sky pixels found at 6 points near the top of the "
                 "screen. Custom Color: Custom Sky Color. Blend: a mix set by Blend: Custom Amount. With no sky on screen the custom "
                 "colour is used.";
> = 0;

uniform float3 SkyCustomColor <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "color";
    ui_label = "Custom Sky Color";
    ui_tooltip = "Custom sky colour. Only its hue and saturation matter, the brightness of the sky light is set by Sky Light Strength. "
                 "Used by the Custom and Blend sources.";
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
    ui_tooltip = "Saturation of the sky tint. 0 = plain white sky light whatever the source, 1 = the sampled or custom colour as it is, "
                 "above 1 = exaggerated.";
> = 1.0;

uniform float SkyColorInfluence <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Sky Light Strength";
    ui_tooltip = "Brightness of the sky ambient under an open sky, in linear light (1 = paper white). 0 = off. Small values are enough "
                 "because it is added on top of the bounce; too much flattens the image with a uniform glow. Merge Sky Occlusion Tolerance, "
                 "Sky Occlusion Contrast and Sky Fully-Open Threshold only show as far as this light does.";
> = 0.005;

uniform float SkyOcclusionContrast <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0;
    ui_label = "Sky Occlusion Contrast";
    ui_tooltip = "How hard the cascades' sky visibility cuts the sky light. 0 = ignores visibility (a flat ambient everywhere). Higher = "
                 "sky light drops off faster as an area becomes enclosed. It only removes sky light, it never darkens the image. Look at "
                 "Debug View > Cascade Visibility.";
> = 2.4;

uniform bool SkyMapOn <
    ui_category = "Sky"; ui_category_closed = true;
    ui_label = "Directional Sky Map";
    ui_tooltip = "Builds a small map of the sky's colour across the screen, so the sky light carries the sky's gradient (a sunset side, "
                 "a blue zenith) instead of one average tint. It uses Sky Color Source and Sky Tint Saturation like the plain tint. Off "
                 "= one average tint.";
> = true;

uniform float SkyMapBrightness <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Sky Map Brightness Variation";
    ui_tooltip = "How much of the sky's brightness gradient (not only its colour) reaches the GI. 0 = colour only, 1 = brighter parts of "
                 "the sky give proportionally more light. The average stays at Sky Light Strength either way. Only used with Directional "
                 "Sky Map on.";
> = 0.25;

uniform float SkyVisibilityNorm <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Sky Fully-Open Threshold";
    ui_tooltip = "Sky visibility at or above this counts as fully open. Lower = more areas count as fully open, higher = only very open "
                 "areas get the full sky light. 0 = any visibility counts as fully open.";
> = 0.95;

uniform float SkyEnclosure <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Sky Enclosure Detection";
    ui_tooltip = "Keeps sky light out of interiors. A ray that finds nothing on screen is looked up in the world-space canvas: a wall or "
                 "ceiling seen there earlier blocks it (and gives its light), seen sky lets it through, and a direction never seen "
                 "counts as open by the share of the upward directions seen so far that were sky. 1 = in full, 0 = everything the "
                 "screen does not show counts as open sky. Needs Off-Screen Canvas on Permanent, world-space.";
> = 0.75;

uniform float SkyDirLow <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Sky Direction Start";
    ui_tooltip = "Where a probe direction starts counting as sky-facing, by its upward component (-1 straight down, 0 horizon, 1 "
                 "straight up). Directions below this carry no sky light.";
> = 0.585;

uniform float SkyDirHigh <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Sky Direction Full";
    ui_tooltip = "The upward component at which a direction counts fully as sky-facing. The weight rises smoothly between Sky Direction "
                 "Start and this value.";
> = 0.79;

uniform float SkyEdgeFade <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.3;
    ui_label = "Sky Screen-Edge Fade";
    ui_tooltip = "Fades the sky light out within this fraction of the screen border, to hide that visibility is unknown past the edge. 0 "
                 "= no fade.";
> = 0.0;

// ============================================================================
// SECTION: Range & Falloff
// How far the GI and the Occlusion reach: each has its own draw distance and fade.
// ============================================================================

uniform float GIDistanceCutoff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5;
    ui_label = "Max GI Distance (linear depth)";
    ui_tooltip = "Linear depth where the GI has fully faded out, pixels farther than this get none (look at Shader View > Linear Depth to "
                 "see where your scene falls). Games spread depth differently, so the useful value changes per game. Values above 1 "
                 "never cut anything. Lower it to save GI on far scenery.\n"
                 "GI Distance Fade Width sets how gradual the fade is. Fade With Receiver Distance also weakens GI with depth, use that one "
                 "for a gentle falloff and this one as a hard limit.";
> = 1.0;

uniform float GIDistanceFadeWidth <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "GI Distance Fade Width";
    ui_tooltip = "Width of the fade before Max GI Distance, as a fraction of it. 0 = hard cut, 0.5 = fades over the last half. Wider = "
                 "more gradual loss of GI with distance.";
> = 0.5;

uniform float OcclusionDistanceCutoff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5;
    ui_label = "Max Occlusion Distance (linear depth)";
    ui_tooltip = "Linear depth where the Occlusion has fully faded out, the same way Max GI Distance fades the GI but set on its own. "
                 "Pixels farther than this get no occlusion, and the occlusion pass skips them (it costs nothing there). Lower it so "
                 "the occlusion blends into the distance instead of darkening fog and haze. Values above 1 never cut anything. Look at Shader "
                 "View > Linear Depth to see where your scene falls.\n"
                 "Occlusion Distance Fade Width sets how gradual the fade is.";
> = 1.0;

uniform float OcclusionDistanceFadeWidth <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "Occlusion Distance Fade Width";
    ui_tooltip = "Width of the fade before Max Occlusion Distance, as a fraction of it. 0 = hard cut, 0.5 = fades over the last half. "
                 "Wider = the occlusion thins out more gradually with distance.";
> = 0.5;

uniform float MergeEnergyCarry <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.6; ui_step = 0.005;
    ui_label = "Cascade Level Energy Transfer";
    ui_tooltip = "Gain on the light a farther cascade hands down, once per 4x step in distance, so it compounds toward the near cascades. "
                 "1 = the plain merge; above 1 bright light travels farther and adds up (brighter), below 1 it dies sooner.\n"
                 "Energy Carry From Cascade sets which merges it applies to.";
> = 1.075;

uniform float ProximityCameraDistanceInfluence <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Fade With Receiver Distance";
    ui_tooltip = "Weakens the GI of surfaces far from the camera, smoothly with depth. 0 = the same strength at every distance, 1 = "
                 "nothing left at the far plane.\n"
                 "It overlaps with Max GI Distance (both fade the GI with depth): use this for a gentle falloff and Max GI Distance as a "
                 "hard limit.";
> = 0.3;

uniform float HitDistanceFalloff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Hit Distance Falloff";
    ui_tooltip = "Weakens light that a ray picks up far away, measured against the farthest cascade's reach, so it looks the same at "
                 "every resolution. 0 = off, which is the physical result because radiance cascades already fade light with distance. "
                 "About 0.3 is gentle, 1 is strong.\n"
                 "Fade With Receiver Distance looks at how far the receiving surface is from the camera, this one at how far the light "
                 "travelled.";
> = 0.0;


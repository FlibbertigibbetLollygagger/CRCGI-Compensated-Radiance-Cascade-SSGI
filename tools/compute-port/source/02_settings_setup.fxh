//! Settings setup
// ============================================================================
// SECTION: Setup
// Set once per game: field of view and sky, and how strong the GI is and how it is added to the image.
// ============================================================================

uniform float FieldOfView <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 30.0; ui_max = 150.0;
    ui_label = "Vertical Field of View";
    ui_tooltip = "The game's VERTICAL field of view in degrees (convert it if the game only shows a horizontal one). Positions, normals "
                 "and the paths rays take are rebuilt from depth with it.\n"
                 "Check it in Debug View > Normals: a flat wall must be one even colour. Speckled or striped normals mean the value is "
                 "wrong.";
> = 60.0;

uniform int AutoFOV <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off (use the slider)\0Estimate from camera turns\0";
    ui_label = "Automatic Field of View";
    ui_tooltip = "Measures the field of view from how the picture moves while the camera turns: a turn moves the\n"
                 "screen's edges further than its middle, by an amount that depends only on the field of view.\n"
                 "It starts from Vertical Field of View and follows zooms and FOV changes while the camera turns.\n"
                 "While the camera stands still or only moves sideways, and after a camera cut, it keeps the last\n"
                 "value it measured. Moving the Vertical Field of View slider starts it again from the slider.\n"
                 "See Debug View > Field of View Estimate.";
> = 1;

uniform float AutoFOVResponse <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Automatic FOV Response";
    ui_tooltip = "How quickly the automatic field of view follows a change (a zoom, aiming down sights).\n"
                 "Higher = follows within fewer frames of turning, but more of each measurement's noise shows.\n"
                 "0 = it no longer changes once it has settled.";
> = 0.8;

uniform float AutoFOVStrictness <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Automatic FOV Strictness";
    ui_tooltip = "Which measurements are used at all: one whose own uncertainty is larger than 50 % of the value\n"
                 "(at 0) down to 5 % (at 1) is ignored.\n"
                 "Raise it if the estimate jumps while things move on screen; lower it if it never moves.";
> = 0.4;

uniform float SkyDepthThreshold <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.0; ui_step = 0.0001;
    ui_label = "Sky Rejection Depth";
    ui_tooltip = "Linear depth (0 = camera, 1 = far plane) where the sky starts. Pixels at or beyond it get no GI, give no bounce, and "
                 "rays pass through them.\n"
                 "Check it in Debug View > Linear Depth: the sky must be clearly separate from the terrain. Too low: far terrain is "
                 "treated as sky and gets no GI. Too high (or the game's depth never reaches 1): the sky edge gets lit.\n"
                 "Games spread depth very differently. With a long draw distance (racing, flight) the horizon can sit at 0.99 or more, "
                 "so set this just above it (Ctrl+click the slider to type a value such as 0.9995).";
> = 1.0;

uniform float Intensity <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 8.0;
    ui_label = "GI Intensity";
    ui_tooltip = "Master level of the GI that is added to the image. At 0 no indirect light is added. Occlusion can still run. Raise "
                 "it to add bounce light. Debug views can force GI passes. Debug View > GI Only shows the light by "
                 "itself (it ignores this slider and uses Debug Gain), so you can "
                 "judge the light before you add it.\n"
                 "Every other slider shapes the light, this one scales the result: set it last.";
> = 1.2;

uniform float FogDimsLighting <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Layer attenuation";
    ui_tooltip = "Compute only. Controls how much estimated layer opacity reduces lighting in imported translucent capture profiles. Ordinary exclusions preserve changed pixels directly.";
> = 1.0;

uniform float DarkSurfacesBlock <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.01;
    ui_label = "Dark Surface Light Absorption";
    ui_tooltip = "How much light dark surfaces soak up instead of passing on: the darker a surface, the thicker its hit band, so rays that pass behind a dark "
                 "object (armour, rock faces, shadowed bark) are blocked by it instead of picking up the bright light behind it. Dark "
                 "objects then darken their surroundings. 0 = off, higher = stronger.\n"
                 "What counts as dark is set by Surface Bounce Threshold. The thicker band is still limited by Max Hit Thickness.";
> = 0.1;

uniform float GITemperature <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Color Balance (Cool / Warm)";
    ui_tooltip = "Shifts the added light warm (above 0) or cool (below 0). 0 = off; +1 / -1 move red and blue by 15 % in opposite "
                 "directions. Only the GI and the sky light change, never the game's own image.";
> = 0.0;

uniform float DarkAreaBoost <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Dark Area Boost";
    ui_tooltip = "Extra GI on surfaces that are dark compared to the rest of the screen (shadows, interiors). 0 = off. Raising it lifts "
                 "dark areas; too much turns shadows into flat grey.\n"
                 "What counts as dark is set by Dark Area Threshold, which does nothing while this is 0.";
> = 0.0;

uniform float DarkAreaThreshold <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Dark Area Threshold";
    ui_tooltip = "What counts as dark for Dark Area Boost, relative to the average brightness of the screen (measured every frame, so it "
                 "follows day and night without retuning).\n"
                 "Lower = only the darkest surfaces get the boost. Higher = more of the screen counts as dark. Does nothing while Dark "
                 "Area Boost is 0.";
> = 1.0;

uniform float GIHeadroomRolloff <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Highlight Rolloff (added light only)";
    ui_tooltip = "Eases the added GI toward white instead of letting it clip in bright areas (the game's own image is never changed). 0 "
                 "= plain add, 1 = full easing. In HDR the ceiling is HDR Peak Brightness.\n"
                 "Raise it if bright walls clip when GI Intensity is high. Too high flattens bright areas. Rolloff Minimum Headroom sets "
                 "the least room it assumes.";
> = 0.17;

uniform float HeadroomFloor <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.001; ui_max = 0.2;
    ui_label = "Rolloff Minimum Headroom";
    ui_tooltip = "The least room Highlight Rolloff assumes above a pixel, so pixels that are already bright still receive a little GI. "
                 "Raise it if highlights look flat, lower it to protect them more.\n"
                 "Does nothing while Highlight Rolloff is 0.";
> = 0.03;


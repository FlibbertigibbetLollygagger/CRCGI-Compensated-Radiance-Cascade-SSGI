//! Settings multibounce
// ============================================================================
// SECTION: Multibounce
// Light that bounces more than once.
// ============================================================================

uniform bool Multibounce <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_label = "Multibounce";
    ui_tooltip = "Rays also pick up the GI that last frame put on the surface they hit, in that surface's colour, so light bounces more "
                 "than once and fills rooms, corridors and caves. It settles within a few frames. Off = a single bounce.\n"
                 "Look at it in Debug View > Bounce Only, no sky. The other settings in this section do nothing while it is off.";
> = true;

uniform float MultibounceAmount <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Multibounce Strength";
    ui_tooltip = "How much of last frame's GI a hit surface passes on (times its reflectance). 0 = no multibounce. 1 = physical for the "
                 "GI you see (it includes GI Intensity, so raising the intensity raises the bounce too). Above 1 rooms and caves glow. "
                 "It always settles: the loop is held below 0.9 per bounce.\n"
                 "It is scaled down by Relit Pickup Bias, because the relit pickup already passes bounce on.";
> = 1.0;

uniform float MultibounceAlbedo <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 0.9; ui_step = 0.01;
    ui_label = "Bounce Reflectance (estimate)";
    ui_tooltip = "How much light an average surface reflects. It is combined with "
                 "each surface's own colour, after the colour of the light on it is divided out, so a white wall under red light bounces "
                 "red light, not ever redder light. Higher = more bounce, lower = it settles sooner and rooms fill less.";
> = 0.25;

uniform int MultibounceFromCascade <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = CRCGI_CASCADES;
    ui_label = "Multibounce From Cascade";
    ui_tooltip = "The first cascade whose rays pick up multibounce (1 = all of them). Indoors most bounce light comes from near "
                 "surfaces, so 1 is what makes it visible in rooms. Higher values keep multibounce to long-range light only.";
> = 1;

uniform float MultibounceSpread <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Multibounce Spread";
    ui_tooltip = "How wide the bounce is read around a hit. It follows the width of the ray that found the hit (near hits tight, far "
                 "hits broad). 1 = matched to the ray, lower = sharper, higher = broader and slower to build up.";
> = 1.0;

uniform float MultibounceSurfaceMatch <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Multibounce Surface Match";
    ui_tooltip = "Weights the bounce read by depth and normal agreement with the hit surface, so the wall of a corner is lit by bounce "
                 "and not by blur. 0 = plain read.\n"
                 "Only used with CRCGI_SECONDARY_DIVISOR 0. With the map version (any other value) the bounce is weighted by depth only "
                 "and this does nothing.";
> = 0.6;

// ============================================================================
// SECTION: Bounce Shaping
// Contrast of the bounce strength.
// ============================================================================

uniform float BounceContrast <
    ui_category = "Bounce Shaping"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.6; ui_max = 2.0;
    ui_label = "Bounce Contrast Curve";
    ui_tooltip = "Evens out or widens the gap between weak and strong bounce, around Bounce Curve Pivot. 1 = off. Below 1 weak bounce is "
                 "lifted and strong bounce reduced (rooms look more even). Above 1 weak gets weaker and strong stronger. The overall "
                 "average stays about the same.";
> = 0.86;

uniform float BouncePivot <
    ui_category = "Bounce Shaping"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.3;
    ui_label = "Bounce Curve Pivot";
    ui_tooltip = "The bounce level the contrast curve leaves unchanged. Bounce brighter than this counts as strong, dimmer as weak. Set "
                 "it near your typical bounce level (Debug View > Bounce Only, no sky). Does nothing while Bounce Contrast Curve is 1.";
> = 0.08;

uniform float BounceMaxGain <
    ui_category = "Bounce Shaping"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 16.0;
    ui_label = "Bounce Curve Max Gain";
    ui_tooltip = "The most the contrast curve may multiply any bounce by. Caps the lift of very weak bounce, which would otherwise "
                 "amplify noise. Only matters while Bounce Contrast Curve is below 1.";
> = 4.0;

// ============================================================================
// SECTION: Colors & Temperature
// Colour of the bounce light.
// ============================================================================

uniform float SaturationBoost <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.4;
    ui_label = "Bounce Saturation";
    ui_tooltip = "Colour saturation of the bounce light before it is added. 0 = as picked up. Raising it makes coloured surfaces tint "
                 "their surroundings more (colour bleeding). It shapes only what is shown, never the light that bounces again, so it "
                 "cannot build up from frame to frame. The top of the range is very strong, go in small steps.";
> = 1.0;

uniform float BlueFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blue Light Filter";
    ui_tooltip = "Desaturates bounce light whose hue is near Blue Filter Hue (toward grey). 0 = off, 1 = removes the colour completely "
                 "inside the hue band. Use it to stop sky-blue or cold surfaces from tinting everything blue.";
> = 0.415;

uniform float BlueFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blue Filter Hue";
    ui_tooltip = "The hue the blue filter targets, on the 0-1 colour wheel (0 red, 0.17 yellow, 0.33 green, 0.5 cyan, 0.67 blue, 0.83 "
                 "magenta). Does nothing while Blue Light Filter is 0.";
> = 0.39;

uniform float BlueFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Blue Filter Hue Width";
    ui_tooltip = "How far around its hue the blue filter reaches (0-0.5). It fades out smoothly toward the edge. Does nothing while Blue "
                 "Light Filter is 0.";
> = 0.3;

uniform float RedFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Red Light Filter";
    ui_tooltip = "Desaturates bounce light whose hue is near Red Filter Hue. 0 = off, 1 = full. Use it to calm warm tints from lamps, "
                 "sand or sunsets.";
> = 0.37;

uniform float RedFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Red Filter Hue";
    ui_tooltip = "The hue the red filter targets (0 red, 0.08 orange, 0.17 yellow). Does nothing while Red Light Filter is 0.";
> = 0.05;

uniform float RedFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Red Filter Hue Width";
    ui_tooltip = "How far around its hue the red filter reaches (0-0.5). Does nothing while Red Light Filter is 0.";
> = 0.28;

uniform float GreenFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Green Light Filter";
    ui_tooltip = "Desaturates bounce light whose hue is near Green Filter Hue. 0 = off, 1 = full. Use it to reduce green spill from grass and foliage.";
> = 0.225;

uniform float GreenFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Green Filter Hue";
    ui_tooltip = "The hue the green filter targets (0.17 yellow, 0.25 yellow-green, 0.33 green, 0.5 cyan). Does nothing while Green "
                 "Light Filter is 0.";
> = 0.333333;

uniform float GreenFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Green Filter Hue Width";
    ui_tooltip = "How far around its hue the green filter reaches (0-0.5). It fades out smoothly toward the edge. Does nothing while "
                 "Green Light Filter is 0.";
> = 0.4;

uniform float AlbedoResponse <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Surface Albedo Response";
    ui_tooltip = "Makes the GI follow the surface's own colour. 0 = the GI is added as plain light. Higher = darker parts of a surface "
                 "(mortar, dirt, seams) receive less GI and coloured surfaces take coloured light.\n"
                 "The albedo is estimated from the image (colour relative to the surrounding surface).";
> = 0.35;

// The size of the red / blue shift at GI Color Temperature +1 or -1 (no longer a setting).
static const float TemperatureStrength = 0.15;


//! Settings light pickup
// ============================================================================
// SECTION: Light Pickup
// How a ray turns what it hits into light.
// ============================================================================

uniform float EmitterThreshold <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0;
    ui_label = "Emitter Threshold";
    ui_tooltip = "Brightness above which a surface counts as a light source (an emitter) and gets Emitter Boost. Look at Debug View > "
                 "Emitters: orange pixels are what the shader treats as emitters. Raise the threshold until only real lamps, fire and "
                 "sunlit spots are orange, lower it if lamps are not.";
> = 0.48;

uniform float SurfaceBounceThreshold <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.3; ui_step = 0.001;
    ui_label = "Surface Bounce Threshold";
    ui_tooltip = "The surface brightness at which a surface counts for half as a source of bounce light. Dimmer surfaces count less and "
                 "brighter ones more, smoothly, with no cutoff. Raise it to keep shadowed and dark surfaces from lighting their "
                 "surroundings. Debug View > Emitters shows what is sampled (grey = ordinary surfaces, black = nothing sampled).";
> = 0.145;

uniform float PreFilterGamma <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.6; ui_max = 1.6;
    ui_label = "Pre-Filter Gamma";
    ui_tooltip = "Gamma on the picked-up light. Above 1 favours the brighter parts of the image, below 1 evens lit and dim surfaces out. "
                 "It also changes which surfaces reach the Emitter Threshold.";
> = 1.165;

uniform float PickupBlurTexels <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.01;
    ui_label = "Pickup Blur (texels)";
    ui_tooltip = "The image rays pick light from is softened once per frame over this radius, in effect texels. Larger = steadier bounce "
                 "and less sparkle from small bright details. Smaller = sharper but noisier. 0 = off.";
> = 0.65;

uniform float EmitterSensitivity <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 3.0;
    ui_label = "Emitter Sensitivity (transition sharpness)";
    ui_tooltip = "How abrupt the step from ordinary surface to emitter is around Emitter Threshold. Higher = a sharp edge, lower = a "
                 "gradual one (the transition is Emitter Threshold divided by this wide). It shows as the softness of the orange in "
                 "Debug View > Emitters.\n"
                 "With Emitter Boost at 1 it only decides which surfaces keep their image colour for Relit Pickup Bias.";
> = 0.6;

uniform float EmitterBoost <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 30.0;
    ui_label = "Emitter Boost";
    ui_tooltip = "Multiplier on the light of emitters. 1 = lamps bounce like any lit wall. Higher = lamps and bright spots throw more "
                 "light (and fireflies if too high). It multiplies on top of Pickup Brightness Cap, so a low cap does not limit it. See "
                 "also HDR Light Pickup.";
> = 1.35;

uniform float MaxSampleLuminance <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 4.0;
    ui_label = "Pickup Brightness Cap (fireflies)";
    ui_tooltip = "The most light one surface may hand to a ray, before Emitter Boost and HDR Light Pickup multiply it. Low = lamps and "
                 "lit walls bounce about equally and there are no fireflies. Higher = brighter surfaces throw proportionally more light, "
                 "and small bright lights give fireflies. In Debug View > Hit Radiance Buffer every surface that reaches this cap looks "
                 "equally bright.";
> = 0.1;

uniform float RelitBias <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Pickup Bias (geometry + lights + bounce)";
    ui_tooltip = "The game's image is lit by the game (its baked ambient, shadow maps and light probes). At 0 a ray that hits a surface "
                 "picks up exactly that. Raising it lights the surface again from what this effect knows: its reflectance (its colour "
                 "with the large-scale lighting taken out) times the light that last frame's GI says reaches that spot. A surface the "
                 "game left flat-lit but that is walled in now bounces what reaches it, and a surface the game lit from a probe that is "
                 "not there stops glowing.\n"
                 "Light sources and bright, directly lit surfaces keep their image colour (see Relit Highlight Keep). 0 = image only, 1 "
                 "= fully relit. It reduces Multibounce Strength by the same share, because the relit pickup already passes bounce on.";
> = 0.15;

uniform float RelitReflectance <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Reflectance";
    ui_tooltip = "How much of the light that reaches a relit surface it hands on. Each bounce is this much weaker than the last, so "
                 "lower values settle faster and keep rooms from filling with light, and higher values carry bounce farther. Does "
                 "nothing while Relit Pickup Bias is 0.";
> = 0.2;

uniform float RelitDetail <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Albedo Detail";
    ui_tooltip = "How much of a pixel's reflectance detail is kept (its brightness relative to the average around it, which divides out "
                 "slow baked lighting). 0 = every surface reflects the same, only its hue is kept. 1 = full detail (the edge of a baked "
                 "shadow may read as dark texture).\n"
                 "Does nothing while Relit Pickup Bias is 0.";
> = 0.5;

uniform float RelitDetailRadius <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 12.0; ui_step = 0.5;
    ui_label = "Relit Detail Radius (cascade texels)";
    ui_tooltip = "How far around a pixel the baked lighting is assumed to be constant, in effect texels. Larger = broader shadows and "
                 "light pools are removed from the reflectance, fine texture blurs into them. Does nothing while Relit Pickup Bias is 0.";
> = 9.0;

uniform float RelitKeepBright <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Highlight Keep";
    ui_tooltip = "Bright surfaces are mostly directly lit (sun, lamps), and direct light is in the image but not in the GI, so they keep "
                 "their image colour instead of being relit. 1 = surfaces above about 0.25-0.7 of display brightness are never relit. 0 "
                 "= only emitters are kept. Does nothing while Relit Pickup Bias is 0.";
> = 0.6;


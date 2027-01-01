//! Settings light pickup
// ============================================================================
// SECTION: Light Pickup
// How a ray turns what it hits into light.
// ============================================================================

uniform float SurfaceBounceThreshold <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.3; ui_step = 0.001;
    ui_label = "Surface Bounce Threshold";
    ui_tooltip = "The surface brightness at which a surface counts for half as a source of bounce light. Dimmer surfaces count less and "
                 "brighter ones more, smoothly, with no cutoff. Raise it to keep shadowed and dark surfaces from lighting their "
                 "surroundings. Shader View > Emitters shows what is sampled (grey = ordinary surfaces, black = nothing sampled).";
> = 0.085;

uniform float PreFilterGamma <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.6; ui_max = 1.6;
    ui_label = "Pre-Filter Gamma";
    ui_tooltip = "Gamma on the picked-up light. Above 1 favours the brighter parts of the image, below 1 evens lit and dim surfaces out. "
                 "It also changes which surfaces reach the Emitter Threshold.";
> = 1.075;

uniform float PickupBlurTexels <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.01;
    ui_label = "Pickup Blur (texels)";
    ui_tooltip = "The image rays pick light from is softened once per frame over this radius, in effect texels. Larger = steadier bounce "
                 "and less sparkle from small bright details. Smaller = sharper but noisier. 0 = off.";
> = 0.5;

uniform float MaxSampleLuminance <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 4.0;
    ui_label = "Pickup Brightness Cap (fireflies)";
    ui_tooltip = "The linear light (1 = paper white) up to which a surface hands on exactly what it holds, Emitter Boost and HDR Light Pickup "
                 "included. Above it the rest is compressed logarithmically: ten times the light hands on 3.3 times the cap. Low = lamps and lit walls bounce more alike and "
                 "there are no fireflies. Higher = brighter surfaces throw proportionally more light, and small bright lights may sparkle.";
> = 0.10;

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
                 "= fully relit. Multibounce stays active: it is reduced only by the share Relit Reflectance already hands on (at full "
                 "bias, by that fraction).";
> = 0.2;

uniform float RelitReflectance <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Reflectance";
    ui_tooltip = "How much of the light that reaches a relit surface it hands on. Each bounce is this much weaker than the last, so "
                 "lower values settle faster and keep rooms from filling with light, and higher values carry bounce farther. Does "
                 "nothing while Relit Pickup Bias is 0.";
> = 0.5;

uniform float RelitDetail <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Albedo Detail";
    ui_tooltip = "How much of a pixel's reflectance detail is kept (its brightness relative to the average around it, which divides out "
                 "slow baked lighting). 0 = every surface reflects the same, only its hue is kept. 1 = full detail (the edge of a baked "
                 "shadow may read as dark texture).\n"
                 "Does nothing while Relit Pickup Bias is 0.";
> = 0.35;

uniform float RelitDetailRadius <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 12.0; ui_step = 0.5;
    ui_label = "Relit Detail Radius (cascade texels)";
    ui_tooltip = "How far around a pixel the baked lighting is assumed to be constant, in effect texels. Larger = broader shadows and "
                 "light pools are removed from the reflectance, fine texture blurs into them. Does nothing while Relit Pickup Bias is 0.";
> = 7.5;

uniform float RelitKeepBright <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Highlight Keep";
    ui_tooltip = "Bright surfaces are mostly directly lit (sun, lamps), and direct light is in the image but not in the GI, so they keep "
                 "their image colour instead of being relit. 1 = surfaces above about 0.25-0.7 of display brightness are never relit. 0 "
                 "= only emitters are kept. Does nothing while Relit Pickup Bias is 0.";
> = 0.65;

// ============================================================================
// SECTION: Emitters
// What counts as a light source, and how its light bounces.
// ============================================================================

uniform float EmitterThreshold <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0;
    ui_label = "Emitter Threshold";
    ui_tooltip = "Brightness above which a surface counts as a light source (an emitter) and gets Emitter Boost. Look at Shader View > "
                 "Emitters: orange pixels are what the shader treats as emitters. Raise the threshold until only real lamps, fire and "
                 "sunlit spots are orange, lower it if lamps are not.";
> = 0.18;

uniform float EmitterBoost <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 30.0;
    ui_label = "Emitter Boost";
    ui_tooltip = "Multiplier on the light of emitters. 1 = lamps bounce like any lit wall. Higher = lamps and bright spots throw more "
                 "light. Pickup Brightness Cap compresses the result, so with a low cap the boost flattens out; raise the cap (Expert) for stronger lamps. See "
                 "also HDR Light Pickup.";
> = 2.3;

uniform float EmitterSensitivity <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 3.0;
    ui_label = "Emitter Sensitivity (transition sharpness)";
    ui_tooltip = "How abrupt the step from ordinary surface to emitter is around Emitter Threshold. Higher = a sharp edge, lower = a "
                 "gradual one (the transition is Emitter Threshold divided by this wide). It shows as the softness of the orange in "
                 "Shader View > Emitters.\n"
                 "With Emitter Boost at 1 it only decides which surfaces keep their image colour for Relit Pickup Bias.";
> = 0.55;

uniform float EmitterColorBoost <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Emitter Color Boost";
    ui_tooltip = "Gives light sources back the colour the picture lost. A bright lamp clips toward white on screen, so its light would "
                 "come out almost grey; this restores the saturation of emitters only, at the same brightness and hue, so coloured "
                 "lights win over the ordinary surfaces around them. 0 = the colour as it is on screen. A lamp that is pure white on "
                 "screen has no hue to restore and stays white.";
> = 0.15;

uniform float EmitterBrightnessInfluence <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Brightness";
    ui_tooltip = "How much being an emitter changes the brightness of the bounce. 1 = Emitter Boost in full. 0 = emitters bounce as "
                 "bright as any other surface, whatever Emitter Boost says (their colour and their effect on the CTAO stay).";
> = 0.45;

uniform float EmitterColorInfluence <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Color";
    ui_tooltip = "How much of an emitter's hue its light carries. 1 = its colour with Emitter Color Boost. 0 = emitters give white "
                 "light.";
> = 0.7;

uniform float EmitterVisibilityInfluence <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Visibility";
    ui_tooltip = "How much being an emitter keeps a surface from hiding the light behind it when cascades are merged (Merge Visibility Check). 1 = a "
                 "lamp, a flame or a lit window between two probes does not block them. 0 = it blocks like any other object. Does "
                 "nothing while Merge Visibility Check is 0.";
> = 0.5;

uniform float EmitterOcclusionInfluence <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Occlusion";
    ui_tooltip = "How much being an emitter keeps a surface out of the CTAO. 1 = light sources get no occlusion (a lamp shines whatever "
                 "stands around it). 0 = they are occluded like any other surface.\n"
                 "Where an emitter is more than half free of occlusion its Broad Steps are not taken, and where nothing would be left the "
                 "mask is not built, so bright places also cost less. Look at CTAO View > CTAO Attenuation.";
> = 0.5;

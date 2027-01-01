//! Settings tonemapper conversion
// ============================================================================
// SECTION: Tonemapper Conversion
// Optional: undo the game's tonemapper and apply another (SDR).
// ============================================================================

uniform bool ConvertTonemapper <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_label = "Convert Tonemapper";
    ui_tooltip = "Undoes the Input Tonemapper on the game's image, applies the Output Tonemapper instead, then adds the GI on top. SDR "
                 "only (ignored in HDR). Off = the GI is added to the untouched image.\n"
                 "Turn it on only if you want a different curve. If the picture changes while Output Tonemapper equals Input Tonemapper, "
                 "the input curve is wrong.\n"
                 "While it is off, everything else in this section does nothing, except that the Input Tonemapper still shapes HDR Light "
                 "Pickup.";
> = false;

uniform int GameTonemap <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Reinhard\0ACES filmic (modern games)\0None (plain SDR)\0ACES 2.0 (modern games)\0AgX\0Gran Turismo 7\0Uncharted 2 / Hable filmic\0ACES (Hill fit, many games)\0Uchimura (Gran Turismo Sport)\0";
    ui_label = "Input Tonemapper (the game's)";
    ui_tooltip = "The curve the game used to turn its light into the image, undone first. Nothing is detected, pick the one that matches "
                 "the game: ACES filmic or ACES 2.0 for most modern games, AgX for games using that transform, Uncharted 2 / Hable for many "
                 "last-generation games, ACES (Hill fit) for engines that use that fit, Uchimura for Gran Turismo Sport.\n"
                 "Used by Convert Tonemapper and by HDR Light Pickup. This curve always uses its published settings, only the Output "
                 "Tonemapper has tunables. ACES 2.0 uses simplified colour handling and the Gran Turismo 7 inverse is approximate for "
                 "saturated colours.";
> = 2;

uniform int OutputTonemap <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Reinhard\0ACES filmic (modern games)\0None (plain SDR)\0ACES 2.0 (modern games)\0AgX\0Gran Turismo 7\0Uncharted 2 / Hable filmic\0ACES (Hill fit, many games)\0Uchimura (Gran Turismo Sport)\0";
    ui_label = "Output Tonemapper";
    ui_tooltip = "The curve applied once the Input Tonemapper is undone. To compare matching curves, neutralize exposure, contrast, saturation and dither first. "
                 "Clipping and approximate inverses can still alter colors. Only used while Convert "
                 "Tonemapper is on.\n"
                 "The tunables below this one only act on the curve picked here.";
> = 2;

uniform bool MatchMidGrey <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_label = "Match Mid-Grey";
    ui_tooltip = "Tonemappers put mid grey at very different brightness. On: the light is scaled so mid grey lands where the Input "
                 "Tonemapper put it, and only the contrast, highlight roll-off and colour of the new curve change. Off: the curve is "
                 "applied as it is and the overall brightness shifts with it. Only used while Convert Tonemapper is on.";
> = true;

uniform bool KeepClippedWhites <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_label = "Keep Clipped Whites";
    ui_tooltip = "Pixels that are white in the game's image stay at least that white after the conversion. Some curves (AgX, ACES 2.0) "
                 "do not reach white from the light level the inverse gives a clipped pixel, which would leave clipped highlights "
                 "slightly grey. Only used while Convert Tonemapper is on.";
> = true;

uniform bool PickupAfterConversion <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_label = "Light Rays Pick Up After Conversion";
    ui_tooltip = "Rays pick up the image after the tonemapper conversion (on) or the game's original image (off). Does nothing while "
                 "Convert Tonemapper is off or in HDR. On costs one conversion per effect texel.";
> = true;

uniform float TMDither <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Output Dither (levels)";
    ui_tooltip = "Noise of this many 8-bit levels added to the final colour while Convert Tonemapper is on. Undoing and re-applying a "
                 "curve stretches dark gradients, which shows as banding. Raise it if you see banding in dark gradients, too high shows "
                 "as fine noise. 0 = off.";
> = 1.0;

uniform float InputExposure <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -3.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Input Exposure (EV)";
    ui_tooltip = "How many stops brighter than standard the game fed light into its curve. It only moves where mid grey sits on the "
                 "Input Tonemapper, which shifts where the new curve's highlight roll-off starts relative to mid grey. Only matters with "
                 "Match Mid-Grey on. 0 = standard, leave it unless mid grey looks wrong.";
> = 0.0;

uniform float OutputExposure <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -3.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Output Exposure (EV)";
    ui_tooltip = "Stops added to the scene light before the Output Tonemapper, on top of Match Mid-Grey. A taste control for the overall "
                 "brightness of the converted image. Only used while Convert Tonemapper is on.";
> = 0.0;

uniform float OutputContrast <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Output Contrast";
    ui_tooltip = "Contrast around mid grey before the Output Tonemapper: above 1 darks get darker and brights brighter, below 1 the "
                 "opposite. Mid grey stays where it is. 1 = off. Only used while Convert Tonemapper is on.";
> = 1.0;

uniform float OutputSaturation <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Output Saturation";
    ui_tooltip = "Colour saturation after the Output Tonemapper, around each pixel's own luminance. 1 = off, 0 = grey. Only used while "
                 "Convert Tonemapper is on.";
> = 1.0;

uniform float ReinhardWhite <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 100.0; ui_step = 0.5;
    ui_label = "Reinhard: White Point";
    ui_tooltip = "Only used while the Output Tonemapper is Reinhard. The scene light that maps to white. Lower = highlights clip sooner "
                 "and look punchier, 100 = plain Reinhard.";
> = 100.0;

uniform float HableShoulder <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.03; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Hable: Shoulder Strength";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. Higher = a harder, earlier highlight roll-off.";
> = 0.15;

uniform float HableToe <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Hable: Toe Strength";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. Higher = darker, more crushed shadows.";
> = 0.2;

uniform float HableWhite <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3.0; ui_max = 20.0; ui_step = 0.1;
    ui_label = "Hable: White Point";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. The scene light that maps to white.";
> = 11.2;

uniform float GT7Shoulder <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.6; ui_step = 0.005;
    ui_label = "Gran Turismo 7: Shoulder (alpha)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. How softly the highlights roll off (higher = a harder "
                 "shoulder).";
> = 0.25;

uniform float GT7LinearSection <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.2; ui_max = 0.7; ui_step = 0.005;
    ui_label = "Gran Turismo 7: Linear Section";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. Where the straight part ends and the shoulder starts, as a "
                 "fraction of the peak. Higher = more of the picture stays linear.";
> = 0.44;

uniform float GT7Toe <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.8; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Gran Turismo 7: Toe Strength";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. How much the shadows are pushed down (1 = none).";
> = 1.28;

uniform float UchContrast <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Uchimura: Contrast";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Slope of the straight part of the curve.";
> = 1.0;

uniform float UchLinearStart <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Uchimura: Linear Section Start";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Where the toe ends and the straight part begins.";
> = 0.22;

uniform float UchLinearLength <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 0.8; ui_step = 0.005;
    ui_label = "Uchimura: Linear Section Length";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. How long the straight part is before the shoulder.";
> = 0.4;

uniform float UchToe <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Uchimura: Toe (black tightness)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Higher = darker, tighter shadows.";
> = 1.33;

uniform int AgXLook <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Base\0Punchy\0Golden\0";
    ui_label = "AgX: Look";
    ui_tooltip = "Only used while the Output Tonemapper is AgX. Base is the plain curve, Punchy adds contrast and saturation, Golden "
                 "adds a warm tint.";
> = 0;

// ============================================================================
// SECTION: HDR & Color Range
// What the game outputs (SDR / HDR) and how much brightness range the light pickup keeps.
// ============================================================================

uniform int HDRInputMode <
    ui_category = "HDR & Color Range"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Auto (from the game's output format)\0SDR (sRGB)\0HDR scRGB (linear, 1.0 = 80 nits)\0HDR10 (PQ / ST 2084)\0";
    ui_label = "Game Output Signal";
    ui_tooltip = "How the game's image is encoded. Auto reads it from ReShade. Set it by hand only if Auto is wrong (a washed-out or "
                 "blown-out picture).\n"
                 "In HDR (scRGB or HDR10) the image is decoded to light, the GI is added there and it is encoded again, so highlights "
                 "keep their range. The Tonemapper Conversion settings and Output Dither are not used in HDR, and Highlight Rolloff "
                 "works up to HDR Peak Brightness.";
> = 0;

uniform float HDRPaperWhite <
    ui_category = "HDR & Color Range"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 80.0; ui_max = 500.0; ui_step = 1.0;
    ui_label = "HDR Paper White (nits)";
    ui_tooltip = "HDR only. The brightness of a white UI element in the game's HDR settings, in nits. Every threshold the shader "
                 "measures (emitters, sky, pickup) treats this as 1.0, so match the game's own paper white or UI brightness setting. A "
                 "wrong value shifts all of them.";
> = 80.0;

uniform float LightResponse <
    ui_category = "HDR & Color Range"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Added Light Response";
    ui_tooltip = "How the added light meets the brightness a pixel already has. The game's picture went through a tone curve that gets flatter "
                 "toward white, so the same light lifts a dark wall far more than a bright one. This sets how strongly that is followed: the light counts "
                 "by (the room left below white) to the power of this value.\n"
                 "0 = a plain sum in linear light: bright walls and the surroundings of lamps clip to white. 1 = the curve of film, bright parts "
                 "keep their detail and colour. 2 = the curve of a Reinhard tonemapper, softer still. Dark places hardly change.\n"
                 "Raise it if places near lamps turn white, or if a longer Cascade Reach or a higher GI Intensity blows the picture out. White is paper white in SDR and HDR Peak "
                 "Brightness in HDR. From 1 up it replaces Highlight Rolloff, which limits a plain sum. With Convert Tonemapper on it "
                 "works on the converted picture; the Input and Output Tonemapper settings do not change it.";
> = 1.0;

uniform float HDRPeakNits <
    ui_category = "HDR & Color Range"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 400.0; ui_max = 10000.0; ui_step = 10.0;
    ui_label = "HDR Peak Brightness (nits)";
    ui_tooltip = "HDR only. The game's peak brightness setting, in nits. Highlight Rolloff lets the added light approach this instead of "
                 "paper white. Too low clips the added light early.";
> = 400.0;

uniform float HDRPickupBoost <
    ui_category = "HDR & Color Range"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "HDR Light Pickup";
    ui_tooltip = "Lets bright sources (lamps, fire, sunlit spots) bounce more than a white wall. An SDR image squeezes them into the top "
                 "of the range, so on their own they would give no more light than a wall. 0 = off. Raising it makes bright lights throw "
                 "richer, more directional light; too much gives fireflies (small flickering bright dots). Mid grey and darker never "
                 "change. HDR Pickup Range is the ceiling.\n"
                 "In SDR the brightening follows the Input Tonemapper (set it to the game's curve, it is used even while Convert "
                 "Tonemapper is off). In HDR output the real range above paper white is used instead. "
                 "See Shader View > Emitters.";
> = 0.0;

uniform float HDRPickupRange <
    ui_category = "HDR & Color Range"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 16.0; ui_step = 0.1;
    ui_label = "HDR Pickup Range";
    ui_tooltip = "The ceiling for HDR Light Pickup: the most a source may be brightened (times this). Higher = stronger lamps and "
                 "highlights, more firefly risk. Does nothing while HDR Light Pickup is 0.";
> = 4.0;


/*
    CRCGI v3 (Compensated Radiance Cascade Global Illumination) - screen-space global illumination and shadowing for ReShade
    Compute build: the visible half.

    The CRCGI v3 Compute Offload add-on runs every other pass as compute kernels (CRCGI_v3.hlsl, CRCGI_v3.compute.ini, in this
    folder) right before this effect, on DirectX 11, DirectX 12 and Vulkan; DirectX 8, 9 and 10 games run it through DXVK, which
    ReShade sees as Vulkan. This file holds the settings (the add-on reads them every frame), the composite and the edge
    anti-aliasing. Without the add-on it does not compile: use the pixel-shader build (Pixel Shaders/CRCGI_v3.fx), which needs
    nothing else and takes the same presets.

    UI exclusion: shaders the add-on's UI Exclusion tab marks as UI are kept out of the effect (CRCGI_UIMASK): the picture is left as
    it is there, and with "Block Excluded UI from Emitting Light" the UI does not light the scene.

    Generated from tools/compute-port/source/CRCGI_v3.source.fx by tools/compute-port/port_v3.py. Change the source and run the
    generator again rather than editing this file, so the effect and the kernels stay in step.
*/

#ifndef CRCGI_ADDON_COMPUTE
    #error "This CRCGI_v3.fx is the compute build: it needs the CRCGI v3 Compute Offload add-on (DirectX 11, DirectX 12 or Vulkan; DirectX 8, 9 and 10 games through DXVK). Without the add-on use the pixel-shader CRCGI_v3.fx."
#endif

#include "ReShade.fxh"

// ----------------------------------------------------------------------------
// Preprocessor tunables (ReShade's "Preprocessor definitions"). The add-on reads them on every reload, recompiles its kernels
// and resizes its textures to match.
// ----------------------------------------------------------------------------

#ifndef CRCGI_RESOLUTION_DIVISOR
    #define CRCGI_RESOLUTION_DIVISOR 4   // effect resolution (GI, cascades, denoise): 1 = full, 2 = half, 4 = quarter (default); powers of two
#endif
#ifndef CRCGI_BASE_TILE
    #define CRCGI_BASE_TILE 2            // directions per probe axis in cascade 1 (the nearest): 2 (default) or 4
#endif
#ifndef CRCGI_CASCADES
    #define CRCGI_CASCADES 5             // 4, 5 (default) or 6 cascades. Each extra cascade adds a farther range (more rays, more memory)
#endif
#ifndef CRCGI_CANVAS_MARGIN
    #define CRCGI_CANVAS_MARGIN 25       // off-screen canvas border on each side, in percent of the screen (0 = no canvas)
#endif

#ifndef CRCGI_SECONDARY_DIVISOR
    #define CRCGI_SECONDARY_DIVISOR 2    // multibounce map: 0 = the exact per-hit multibounce read (no map); 1, 2 (default, half), 4 = a map
                                          // rendered at the effect resolution divided by this value
#endif

#ifndef CRCGI_CONTACT_DIVISOR
    #define CRCGI_CONTACT_DIVISOR 2      // the Shadow's contact march, of the screen: 2 (default) = half resolution, 1 = full, 4 = quarter;
                                          // 0 = the effect resolution (follows CRCGI_RESOLUTION_DIVISOR)
#endif
#ifndef CRCGI_SHADOW_DENOISER
    #define CRCGI_SHADOW_DENOISER 1      // Shadow filter: 1 (default) = simple, one pass (history + uniform blur, variance-guarded near the
                                          // camera); 2 = full, three passes (history pass, then a 2-pass edge-guided blur)
#endif
#ifndef CRCGI_CONTACT_BLUR_STEP
    #define CRCGI_CONTACT_BLUR_STEP 4    // screen pixels between blur taps, at least one contact texel: the full filter's 9 taps per pass
                                          // (reach 4 x this), the simple filter's 4 x 4 bilinear taps (reach about 1.5 x this)
#endif
#ifndef CRCGI_ADVANCED_SETTINGS
    #define CRCGI_ADVANCED_SETTINGS 0   // 1 = also show the settings tagged (ADV); 0 (default) = hide them (their values still apply)
#endif
#ifndef CRCGI_EXPERT_MODE
    #define CRCGI_EXPERT_MODE 0         // 1 = show every setting, also those tagged (EXPERT): the calibration of the pipeline itself
#endif

// Optimization switches (the add-on's Optimization Helper tab sets them; each one is independent, and 0 runs the baseline code).
// Proven, on by default:
#ifndef CRCGI_TILE_GEOFULL
    #define CRCGI_TILE_GEOFULL 1         // full-resolution geometry reads its depths from a group-shared tile
#endif
#ifndef CRCGI_FUSE_PYRAMID
    #define CRCGI_FUSE_PYRAMID 1         // the three depth-pyramid levels in one dispatch (where the size divides by 8)
#endif
#ifndef CRCGI_FUSE_PROBE0
    #define CRCGI_FUSE_PROBE0 1          // the nearest cascade also averages its probes (no separate pass)
#endif
#ifndef CRCGI_FUSE_SKY
    #define CRCGI_FUSE_SKY 1             // the sky tint is computed inside the sky map's dispatch (one dispatch less; the map never reads it)
#endif
// Experimental, off by default:
#ifndef CRCGI_SHARE_PROBE_DATA
    #define CRCGI_SHARE_PROBE_DATA 0     // cascade probe and parent frames shared in group-shared memory
#endif
#ifndef CRCGI_TILE_FLOW
    #define CRCGI_TILE_FLOW 0            // motion search reads its luminance and depth from group-shared tiles
#endif
#ifndef CRCGI_TILE_ATROUS
    #define CRCGI_TILE_ATROUS 0          // the first two GI denoise passes read from group-shared tiles
#endif
#ifndef CRCGI_PARALLEL_TM
    #define CRCGI_PARALLEL_TM 0          // the tone curve search evaluates candidates on 8 threads
#endif
#ifndef CRCGI_PACK_CASCADES
    #define CRCGI_PACK_CASCADES 0        // cascade textures sized per level (less padding)
#endif
#ifndef CRCGI_TILE_EDGE_AA
    #define CRCGI_TILE_EDGE_AA 1         // the edge blend skips 8 x 8 tiles without silhouettes (always on: same picture, less work)
#endif
#ifndef CRCGI_CONTACT_HIZ
    #define CRCGI_CONTACT_HIZ 0          // the far contact steps test the nearest surface of their footprint (depth pyramid)
#endif
#ifndef CRCGI_ROW_GROUPS
    #define CRCGI_ROW_GROUPS 0           // the full-resolution and contact passes run 16 x 4 thread groups instead of 8 x 8
#endif

#ifndef CRCGI_EDGE_AA
    #define CRCGI_EDGE_AA 1              // 1 (default) = edge anti-aliasing of depth silhouettes after the composite; 0 = its passes are removed
#endif

#ifndef BUFFER_COLOR_SPACE
    #define BUFFER_COLOR_SPACE 1         // set by ReShade 5.1+: 1 sRGB, 2 scRGB, 3 HDR10 PQ, 4 HLG
#endif

uniform int framecount < source = "framecount"; >;   // read by the add-on for the kernels' frame count

// ============================================================================
// SECTION: Setup
// Set once per game.
// ============================================================================

uniform float FieldOfView <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 30.0; ui_max = 150.0;
    ui_label = "Vertical Field of View";
    ui_tooltip = "The game's VERTICAL field of view in degrees (convert it if the game only shows a horizontal\none). Positions, normals and the paths rays take are rebuilt from depth with it.\nCheck it in Debug View > Normals: a flat wall must be one even colour. Speckled or striped\nnormals mean the value is wrong.";
> = 60.00;

uniform int AutoFOV <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off (use the slider)\0Estimate from camera turns (experimental)\0";
    ui_label = "Automatic Field of View";
    ui_tooltip = "Measures the field of view from how the picture moves while the camera turns: a turn moves\nthe\nscreen's edges further than its middle, by an amount that depends only on the field of view.\nIt starts from Vertical Field of View and follows zooms and FOV changes while the camera\nturns.\nWhile the camera stands still or only moves sideways, and after a camera cut, it keeps the\nlast\nvalue it measured. Moving the Vertical Field of View slider starts it again from the slider.\nSee Debug View > Field of View Estimate.";
> = 1;

uniform float AutoFOVResponse <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Automatic FOV Response (EXPERT)";
    ui_tooltip = "How quickly the automatic field of view follows a change (a zoom, aiming down sights).\nHigher = follows within fewer frames of turning, but more of each measurement's noise shows.\n0 = it no longer changes once it has settled.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

uniform float AutoFOVStrictness <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Automatic FOV Strictness (EXPERT)";
    ui_tooltip = "Which measurements are used at all: one whose own uncertainty is larger than 50 % of the\nvalue\n(at 0) down to 5 % (at 1) is ignored.\nRaise it if the estimate jumps while things move on screen; lower it if it never moves.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.3;

uniform float SkyDepthThreshold <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.0; ui_step = 0.0001;
    ui_label = "Sky Rejection Depth";
    ui_tooltip = "Linear depth (0 = camera, 1 = far plane) where the sky starts. Pixels at or beyond it get no\nGI, give no bounce, and rays pass through them.\nCheck it in Debug View > Linear Depth: the sky must be clearly separate from the terrain.\nToo low: far terrain is treated as sky and gets no GI. Too high (or the game's depth never\nreaches 1): the sky edge gets lit.\nGames spread depth very differently. With a long draw distance (racing, flight) the horizon\ncan sit at 0.99 or more, so set this just above it (Ctrl+click the slider to type a value\nsuch as 0.9995).";
> = 1.0;

// ============================================================================
// SECTION: Brightness
// How strong the GI is and how it is added to the image.
// ============================================================================

uniform float Intensity <
    ui_category = "Brightness"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 8.0;
    ui_label = "GI Intensity";
    ui_tooltip = "Master level of the GI that is added to the image. At 0 nothing is added and the picture is\nthe game's own, so raise it from there; at 0 every GI pass is skipped as well (it costs\nnothing). Debug View > GI Only shows the light by itself (it ignores this slider and uses\nDebug Gain), so you can judge the light before you add it.\nEvery other slider shapes the light, this one scales the result: set it last.";
> = 1.7;

uniform float FogDimsLighting <
    ui_category = "Brightness"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Fog Dims GI and Shadow (EXPERT)";
    ui_tooltip = "Add-on only, with fog layers chosen in its UI Exclusion tab (Fog column). The lighting is\nthen taken from the picture before the fog (fog gives no light and no bounce), and the GI\nand the Shadow are drawn under the fog: where the fog covers the picture they fade by this\nmuch times the fog's estimated opacity.\nThe opacity is estimated from how the fog changed the picture; on plain surfaces only a\nlower bound is\nknown (in the tests it read about half the real opacity there), so 1 is the default.\n1 = fully under the fog as estimated, 0 = on top of it as without fog layers. Nothing\nchanges without fog layers.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float DarkAreaBoost <
    ui_category = "Brightness"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Dark Area Boost (EXPERT)";
    ui_tooltip = "Extra GI on surfaces that are dark compared to the rest of the screen (shadows, interiors).\n0 = off. Raising it lifts dark areas; too much turns shadows into flat grey.\nWhat counts as dark is set by Dark Area Threshold, which does nothing while this is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.1;

uniform float DarkAreaThreshold <
    ui_category = "Brightness"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Dark Area Threshold (EXPERT)";
    ui_tooltip = "What counts as dark for Dark Area Boost, relative to the average brightness of the screen\n(measured every frame, so it follows day and night without retuning).\nLower = only the darkest surfaces get the boost. Higher = more of the screen counts as dark.\nDoes nothing while Dark Area Boost is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.05;

uniform float GIHeadroomRolloff <
    ui_category = "Brightness"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Highlight Rolloff (added light only) (EXPERT)";
    ui_tooltip = "Eases the added GI toward white instead of letting it clip in bright areas (the game's own\nimage is never changed). 0 = plain add, 1 = full easing. In HDR the ceiling is HDR Peak\nBrightness.\nRaise it if bright walls clip when GI Intensity is high. Too high flattens bright areas.\nRolloff Minimum Headroom sets the least room it assumes.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.17;

uniform float HeadroomFloor <
    ui_category = "Brightness"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.001; ui_max = 0.2;
    ui_label = "Rolloff Minimum Headroom (EXPERT)";
    ui_tooltip = "The least room Highlight Rolloff assumes above a pixel, so pixels that are already bright\nstill receive a little GI. Raise it if highlights look flat, lower it to protect them more.\nDoes nothing while Highlight Rolloff is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.03;

// ============================================================================
// SECTION: HDR & Color Range
// What the game outputs (SDR / HDR) and how much brightness range the light pickup keeps.
// ============================================================================

uniform int HDRInputMode <
    ui_category = "HDR & Color Range (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Auto (from the game's output format)\0SDR (sRGB)\0HDR scRGB (linear, 1.0 = 80 nits)\0HDR10 (PQ / ST 2084)\0";
    ui_label = "Game Output Signal (EXPERT)";
    ui_tooltip = "How the game's image is encoded. Auto reads it from ReShade. Set it by hand only if Auto is\nwrong (a washed-out or blown-out picture).\nIn HDR (scRGB or HDR10) the image is decoded to light, the GI is added there and it is\nencoded again, so highlights keep their range. The Tonemapper Conversion settings and Output\nDither are not used in HDR, and Highlight Rolloff works up to HDR Peak Brightness.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0;

uniform float HDRPaperWhite <
    ui_category = "HDR & Color Range (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 80.0; ui_max = 500.0; ui_step = 1.0;
    ui_label = "HDR Paper White (nits) (EXPERT)";
    ui_tooltip = "HDR only. The brightness of a white UI element in the game's HDR settings, in nits. Every\nthreshold the shader measures (emitters, sky, pickup) treats this as 1.0, so match the\ngame's own paper white or UI brightness setting. A wrong value shifts all of them.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 80.0;

uniform float HDRPeakNits <
    ui_category = "HDR & Color Range (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 400.0; ui_max = 10000.0; ui_step = 10.0;
    ui_label = "HDR Peak Brightness (nits) (EXPERT)";
    ui_tooltip = "HDR only. The game's peak brightness setting, in nits. Highlight Rolloff lets the added\nlight approach this instead of paper white. Too low clips the added light early.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 809.0;

uniform float HDRPickupBoost <
    ui_category = "HDR & Color Range (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "HDR Light Pickup (EXPERT)";
    ui_tooltip = "Lets bright sources (lamps, fire, sunlit spots) bounce more than a white wall. An SDR image\nsqueezes them into the top of the range, so on their own they would give no more light than\na wall. 0 = off. Raising it makes bright lights throw richer, more directional light; too\nmuch gives fireflies (small flickering bright dots). Mid grey and darker never change. HDR\nPickup Range is the ceiling.\nIn SDR the brightening follows the Input Tonemapper (set it to the game's curve, it is used\neven while Convert Tonemapper is off). In HDR output the real range above paper white is\nused instead. See Debug View > Emitters.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float HDRPickupRange <
    ui_category = "HDR & Color Range (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 16.0; ui_step = 0.1;
    ui_label = "HDR Pickup Range (EXPERT)";
    ui_tooltip = "The ceiling for HDR Light Pickup: the most a source may be brightened (times this). Higher =\nstronger lamps and highlights, more firefly risk. Does nothing while HDR Light Pickup is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4.0;

// ============================================================================
// SECTION: Tonemapper Conversion
// Optional: undo the game's tonemapper and apply another (SDR).
// ============================================================================

uniform bool ConvertTonemapper <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_label = "Convert Tonemapper";
    ui_tooltip = "Undoes the Input Tonemapper on the game's image, applies the Output Tonemapper instead, then\nadds the GI on top. SDR only (ignored in HDR). Off = the GI is added to the untouched image.\nTurn it on only if you want a different curve. If the picture changes while Output\nTonemapper equals Input Tonemapper, the input curve is wrong.\nWhile it is off, everything else in this section does nothing, except that the Input\nTonemapper still shapes HDR Light Pickup.";
> = false;

uniform int GameTonemap <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Reinhard\0ACES filmic (modern games)\0None (plain SDR)\0ACES 2.0 (modern games)\0AgX (Witcher 3 Remastered)\0Gran Turismo 7\0Uncharted 2 / Hable filmic\0ACES (Hill fit, many games)\0Uchimura (Gran Turismo Sport)\0";
    ui_label = "Input Tonemapper (the game's)";
    ui_tooltip = "The curve the game used to turn its light into the image, undone first. Nothing is detected,\npick the one that matches the game: ACES filmic or ACES 2.0 for most modern games, AgX for\nWitcher 3 Remastered, Uncharted 2 / Hable for many last-generation games, ACES (Hill fit)\nfor engines that use that fit, Uchimura for Gran Turismo Sport.\nUsed by Convert Tonemapper and by HDR Light Pickup. This curve always uses its published\nsettings, only the Output Tonemapper has tunables. ACES 2.0 uses simplified colour handling\nand the Gran Turismo 7 inverse is approximate for saturated colours.";
> = 4;

uniform int OutputTonemap <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Reinhard\0ACES filmic (modern games)\0None (plain SDR)\0ACES 2.0 (modern games)\0AgX (Witcher 3 Remastered)\0Gran Turismo 7\0Uncharted 2 / Hable filmic\0ACES (Hill fit, many games)\0Uchimura (Gran Turismo Sport)\0";
    ui_label = "Output Tonemapper";
    ui_tooltip = "The curve applied once the Input Tonemapper is undone. Set it equal to the Input Tonemapper\nfirst: the image must come back unchanged (apart from a clipped highlight). Then pick\nanother curve for a different look. Only used while Convert Tonemapper is on.\nThe tunables below this one only act on the curve picked here.";
> = 4;

uniform bool MatchMidGrey <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_label = "Match Mid-Grey (EXPERT)";
    ui_tooltip = "Tonemappers put mid grey at very different brightness. On: the light is scaled so mid grey\nlands where the Input Tonemapper put it, and only the contrast, highlight roll-off and\ncolour of the new curve change. Off: the curve is applied as it is and the overall\nbrightness shifts with it. Only used while Convert Tonemapper is on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform bool KeepClippedWhites <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_label = "Keep Clipped Whites (EXPERT)";
    ui_tooltip = "Pixels that are white in the game's image stay at least that white after the conversion.\nSome curves (AgX, ACES 2.0) do not reach white from the light level the inverse gives a\nclipped pixel, which would leave clipped highlights slightly grey. Only used while Convert\nTonemapper is on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform bool PickupAfterConversion <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_label = "Light Rays Pick Up After Conversion (EXPERT)";
    ui_tooltip = "Rays pick up the image after the tonemapper conversion (on) or the game's original image\n(off). Does nothing while Convert Tonemapper is off or in HDR. On costs one conversion per\neffect texel.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float TMDither <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Output Dither (levels) (EXPERT)";
    ui_tooltip = "Noise of this many 8-bit levels added to the final colour while Convert Tonemapper is on.\nUndoing and re-applying a curve stretches dark gradients, which shows as banding. Raise it\nif you see banding in dark gradients, too high shows as fine noise. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float InputExposure <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -3.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Input Exposure (EV) (EXPERT)";
    ui_tooltip = "How many stops brighter than standard the game fed light into its curve. It only moves where\nmid grey sits on the Input Tonemapper, which shifts where the new curve's highlight roll-off\nstarts relative to mid grey. Only matters with Match Mid-Grey on. 0 = standard, leave it\nunless mid grey looks wrong.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float OutputExposure <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -3.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Output Exposure (EV) (EXPERT)";
    ui_tooltip = "Stops added to the scene light before the Output Tonemapper, on top of Match Mid-Grey. A\ntaste control for the overall brightness of the converted image. Only used while Convert\nTonemapper is on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = -0.15;

uniform float OutputContrast <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Output Contrast (EXPERT)";
    ui_tooltip = "Contrast around mid grey before the Output Tonemapper: above 1 darks get darker and brights\nbrighter, below 1 the opposite. Mid grey stays where it is. 1 = off. Only used while Convert\nTonemapper is on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.05;

uniform float OutputSaturation <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Output Saturation (EXPERT)";
    ui_tooltip = "Colour saturation after the Output Tonemapper, around each pixel's own luminance. 1 = off, 0\n= grey. Only used while Convert Tonemapper is on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.00;

uniform float ReinhardWhite <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 100.0; ui_step = 0.5;
    ui_label = "Reinhard: White Point (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Reinhard. The scene light that maps to white. Lower\n= highlights clip sooner and look punchier, 100 = plain Reinhard.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 100.0;

uniform float HableShoulder <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.03; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Hable: Shoulder Strength (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. Higher = a harder, earlier\nhighlight roll-off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform float HableToe <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Hable: Toe Strength (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. Higher = darker, more crushed\nshadows.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.2;

uniform float HableWhite <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3.0; ui_max = 20.0; ui_step = 0.1;
    ui_label = "Hable: White Point (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. The scene light that maps to\nwhite.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 11.2;

uniform float GT7Shoulder <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.6; ui_step = 0.005;
    ui_label = "Gran Turismo 7: Shoulder (alpha) (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. How softly the highlights roll off\n(higher = a harder shoulder).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

uniform float GT7LinearSection <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.2; ui_max = 0.7; ui_step = 0.005;
    ui_label = "Gran Turismo 7: Linear Section (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. Where the straight part ends and\nthe shoulder starts, as a fraction of the peak. Higher = more of the picture stays linear.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.44;

uniform float GT7Toe <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.8; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Gran Turismo 7: Toe Strength (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. How much the shadows are pushed\ndown (1 = none).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.28;

uniform float UchContrast <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Uchimura: Contrast (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Slope of the straight part of the curve.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float UchLinearStart <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Uchimura: Linear Section Start (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Where the toe ends and the straight part\nbegins.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.22;

uniform float UchLinearLength <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 0.8; ui_step = 0.005;
    ui_label = "Uchimura: Linear Section Length (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. How long the straight part is before the\nshoulder.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float UchToe <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Uchimura: Toe (black tightness) (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Higher = darker, tighter shadows.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.33;

uniform int AgXLook <
    ui_category = "Tonemapper Conversion"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Base\0Punchy\0Golden\0";
    ui_label = "AgX: Look (EXPERT)";
    ui_tooltip = "Only used while the Output Tonemapper is AgX. Base is the plain curve, Punchy adds contrast\nand saturation, Golden adds a warm tint.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0;

// ============================================================================
// SECTION: Multibounce
// Light that bounces more than once.
// ============================================================================

uniform bool Multibounce <
    ui_category = "Multibounce (EXPERT)"; ui_category_closed = true;
    ui_label = "Multibounce (EXPERT)";
    ui_tooltip = "Rays also pick up the GI that last frame put on the surface they hit, in that surface's\ncolour, so light bounces more than once and fills rooms, corridors and caves. It settles\nwithin a few frames. Off = a single bounce.\nLook at it in Debug View > Bounce Only, no sky. The other settings in this section do\nnothing while it is off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float MultibounceAmount <
    ui_category = "Multibounce (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Multibounce Strength (EXPERT)";
    ui_tooltip = "How much of last frame's GI a hit surface passes on (times its reflectance). 0 = no\nmultibounce. 1 = physical for the GI you see (it includes GI Intensity, so raising the\nintensity raises the bounce too). Above 1 rooms and caves glow. It always settles: the loop\nis held below 0.9 per bounce.\nIt is scaled down by Relit Pickup Bias, because the relit pickup already passes bounce on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform int MultibounceFromCascade <
    ui_category = "Multibounce (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = CRCGI_CASCADES;
    ui_label = "Multibounce From Cascade (EXPERT)";
    ui_tooltip = "The first cascade whose rays pick up multibounce (1 = all of them). Indoors most bounce\nlight comes from near surfaces, so 1 is what makes it visible in rooms. Higher values keep\nmultibounce to long-range light only.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float MultibounceAlbedo <
    ui_category = "Multibounce (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 0.9; ui_step = 0.01;
    ui_label = "Bounce Reflectance (estimate) (EXPERT)";
    ui_tooltip = "How much light an average surface reflects. It is combined with each surface's own colour,\nafter the colour of the light on it is divided out, so a white wall under red light bounces\nred light, not ever redder light. Higher = more bounce, lower = it settles sooner and rooms\nfill less.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.35;

uniform float MultibounceSpread <
    ui_category = "Multibounce (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Multibounce Spread (EXPERT)";
    ui_tooltip = "How wide the bounce is read around a hit. It follows the width of the ray that found the hit\n(near hits tight, far hits broad). 1 = matched to the ray, lower = sharper, higher = broader\nand slower to build up.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.8;

uniform float MultibounceSurfaceMatch <
    ui_category = "Multibounce (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Multibounce Surface Match (EXPERT)";
    ui_tooltip = "Weights the bounce read by depth and normal agreement with the hit surface, so the wall of a\ncorner is lit by bounce and not by blur. 0 = plain read.\nOnly used with CRCGI_SECONDARY_DIVISOR 0. With the map version (any other value) the bounce\nis weighted by depth only and this does nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

// ============================================================================
// SECTION: Bounce Shaping
// Contrast of the bounce strength.
// ============================================================================

uniform float BounceContrast <
    ui_category = "Bounce Shaping (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.6; ui_max = 2.0;
    ui_label = "Bounce Contrast Curve (ADV)";
    ui_tooltip = "Evens out or widens the gap between weak and strong bounce, around Bounce Curve Pivot. 1 =\noff. Below 1 weak bounce is lifted and strong bounce reduced (rooms look more even). Above 1\nweak gets weaker and strong stronger. The overall average stays about the same.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.625;

uniform float BouncePivot <
    ui_category = "Bounce Shaping (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.3;
    ui_label = "Bounce Curve Pivot (EXPERT)";
    ui_tooltip = "The bounce level the contrast curve leaves unchanged. Bounce brighter than this counts as\nstrong, dimmer as weak. Set it near your typical bounce level (Debug View > Bounce Only, no\nsky). Does nothing while Bounce Contrast Curve is 1.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.09;

uniform float BounceMaxGain <
    ui_category = "Bounce Shaping (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 16.0;
    ui_label = "Bounce Curve Max Gain (EXPERT)";
    ui_tooltip = "The most the contrast curve may multiply any bounce by. Caps the lift of very weak bounce,\nwhich would otherwise amplify noise. Only matters while Bounce Contrast Curve is below 1.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4.0;

// ============================================================================
// SECTION: Colors & Temperature
// Colour of the bounce light.
// ============================================================================

uniform float SaturationBoost <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.4;
    ui_label = "Bounce Saturation";
    ui_tooltip = "Colour saturation of the bounce light before it is added. 0 = as picked up. Raising it makes\ncoloured surfaces tint their surroundings more (colour bleeding). It shapes only what is\nshown, never the light that bounces again, so it cannot build up from frame to frame. The\ntop of the range is very strong, go in small steps.";
> = 1.0;

uniform float BlueFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blue Light Filter";
    ui_tooltip = "Desaturates bounce light whose hue is near Blue Filter Hue (toward grey). 0 = off, 1 =\nremoves the colour completely inside the hue band. Use it to stop sky-blue or cold surfaces\nfrom tinting everything blue.";
> = 0.0;

uniform float BlueFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blue Filter Hue";
    ui_tooltip = "The hue the blue filter targets, on the 0-1 colour wheel (0 red, 0.17 yellow, 0.33 green,\n0.5 cyan, 0.67 blue, 0.83 magenta). Does nothing while Blue Light Filter is 0.";
> = 0.67;

uniform float BlueFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Blue Filter Hue Width (EXPERT)";
    ui_tooltip = "How far around its hue the blue filter reaches (0-0.5). It fades out smoothly toward the\nedge. Does nothing while Blue Light Filter is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.33;

uniform float RedFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Red Light Filter";
    ui_tooltip = "Desaturates bounce light whose hue is near Red Filter Hue. 0 = off, 1 = full. Use it to calm\nwarm tints from lamps, sand or sunsets.";
> = 0.0;

uniform float RedFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Red Filter Hue";
    ui_tooltip = "The hue the red filter targets (0 red, 0.08 orange, 0.17 yellow). Does nothing while Red\nLight Filter is 0.";
> = 0.015;

uniform float RedFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Red Filter Hue Width";
    ui_tooltip = "How far around its hue the red filter reaches (0-0.5). Does nothing while Red Light Filter\nis 0.";
> = 0.305;

uniform float GreenFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Green Light Filter";
    ui_tooltip = "Desaturates bounce light whose hue is near Green Filter Hue. 0 = off, 1 = full. Use it to\nreduce green spill from grass and foliage.";
> = 0.0;

uniform float GreenFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Green Filter Hue";
    ui_tooltip = "The hue the green filter targets (0.17 yellow, 0.25 yellow-green, 0.33 green, 0.5 cyan).\nDoes nothing while Green Light Filter is 0.";
> = 0.333333;

uniform float GreenFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Green Filter Hue Width";
    ui_tooltip = "How far around its hue the green filter reaches (0-0.5). It fades out smoothly toward the\nedge. Does nothing while Green Light Filter is 0.";
> = 0.4;

uniform float GITemperature <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "GI Color Temperature (EXPERT)";
    ui_tooltip = "Shifts the GI warm (above 0) or cool (below 0). 0 = off; +1 / -1 move red and blue by 15 %\nin opposite directions.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = -0.0;

// The size of the red / blue shift at GI Color Temperature +1 or -1 (no longer a setting).
static const float TemperatureStrength = 0.15;
uniform float AlbedoResponse <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Surface Albedo Response (ADV)";
    ui_tooltip = "Makes the GI follow the surface's own colour. 0 = the GI is added as plain light. Higher =\ndarker parts of a surface (mortar, dirt, seams) receive less GI and coloured surfaces take\ncoloured light.\nThe albedo is estimated from the image (colour relative to the surrounding surface).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

// ============================================================================
// SECTION: Sky
// Tintable sky light, gated by the cascades' visibility.
// ============================================================================

uniform bool ProcessSkyColor <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_label = "Sky Light (EXPERT)";
    ui_tooltip = "Adds a tintable sky ambient to the GI, gated by the cascades' own visibility: probe\ndirections that escape upward carry sky light, blocked ones do not. Open areas get sky\nlight, crevices do not, and nothing gets darker. Needs Sky Light Strength above 0. Look at\nDebug View > Cascade Visibility.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = false;

uniform int SkyColorSource <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Scene Sky (sampled)\0Custom Color\0Blend Scene Sky + Custom\0";
    ui_label = "Sky Color Source (EXPERT)";
    ui_tooltip = "Where the sky tint comes from. Scene Sky: the average hue of the sky pixels found at 6\npoints near the top of the screen. Custom Color: Custom Sky Color. Blend: a mix set by\nBlend: Custom Amount. With no sky on screen the custom colour is used.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float3 SkyCustomColor <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "color";
    ui_label = "Custom Sky Color (EXPERT)";
    ui_tooltip = "Custom sky colour. Only its hue and saturation matter, the brightness of the sky light is\nset by Sky Light Strength. Used by the Custom and Blend sources.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(0.95, 0.64, 0.07);

uniform float SkyBlend <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blend: Custom Amount (EXPERT)";
    ui_tooltip = "Only used by 'Blend Scene Sky + Custom'. 0 = the sampled scene sky, 1 = the custom colour.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.13;

uniform float SkySaturation <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Sky Tint Saturation (EXPERT)";
    ui_tooltip = "Saturation of the sky tint. 0 = plain white sky light whatever the source, 1 = the sampled\nor custom colour as it is, above 1 = exaggerated.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.38;

uniform float SkyColorInfluence <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Sky Light Strength (EXPERT)";
    ui_tooltip = "Brightness of the sky ambient added to the GI. 0 = off. Small values are enough because it\nis added on top of the bounce; too much flattens the image with a uniform glow.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.005;

uniform float SkyOcclusionContrast <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0;
    ui_label = "Sky Occlusion Contrast (EXPERT)";
    ui_tooltip = "How hard the cascades' sky visibility cuts the sky light. 0 = ignores visibility (a flat\nambient everywhere). Higher = sky light drops off faster as an area becomes enclosed. It\nonly removes sky light, it never darkens the image. Look at Debug View > Cascade Enclosure.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2.19;

uniform float SkyVisibilityNorm <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Sky Fully-Open Threshold (EXPERT)";
    ui_tooltip = "Sky visibility at or above this counts as fully open. Lower = more areas count as fully\nopen, higher = only very open areas get the full sky light. 0 = any visibility counts as\nfully open.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.92;

uniform float SkyDirLow <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Sky Direction Start (EXPERT)";
    ui_tooltip = "Where a probe direction starts counting as sky-facing, by its upward component (-1 straight\ndown, 0 horizon, 1 straight up). Directions below this carry no sky light.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.65;

uniform float SkyDirHigh <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Sky Direction Full (EXPERT)";
    ui_tooltip = "The upward component at which a direction counts fully as sky-facing. The weight rises\nsmoothly between Sky Direction Start and this value.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.905;

uniform float SkyEdgeFade <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.3;
    ui_label = "Sky Screen-Edge Fade (EXPERT)";
    ui_tooltip = "Fades the sky light out within this fraction of the screen border, to hide that visibility\nis unknown past the edge. 0 = no fade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.015;

uniform bool SkyMapOn <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_label = "Directional Sky Map (EXPERT)";
    ui_tooltip = "Builds a small map of the sky's colour across the screen, so the sky light carries the sky's\ngradient (a sunset side, a blue zenith) instead of one average tint. It uses Sky Color\nSource and Sky Tint Saturation like the plain tint. Off = one average tint.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float SkyMapBrightness <
    ui_category = "Sky (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Sky Map Brightness Variation (EXPERT)";
    ui_tooltip = "How much of the sky's brightness gradient (not only its colour) reaches the GI. 0 = colour\nonly, 1 = brighter parts of the sky give proportionally more light. The average stays at Sky\nLight Strength either way. Only used with Directional Sky Map on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

// ============================================================================
// SECTION: Off-Screen Canvas & Edges
// What rays see when they leave the screen.
// ============================================================================

uniform float ScreenEdgeExtend <
    ui_category = "Off-Screen Canvas & Edges (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Screen Edge Extension (ADV)";
    ui_tooltip = "Rays that leave the screen beyond the canvas (or with the canvas off) pick up light times\nthis from just outside the screen where they left it: the remembered canvas texel next to\nthe border when there is one, otherwise the border pixel. Either way with its bounce\n(Multibounce), as an on-screen hit (cascades 1-3 only). Keeps light from vanishing at the\nborders but cannot invent what was never seen. 0 = off.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

uniform int OffscreenCanvas <
    ui_category = "Off-Screen Canvas & Edges (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Fading memory\0Permanent memory\0Permanent, world-space (experimental)\0";
    ui_label = "Off-Screen Canvas (EXPERT)";
    ui_tooltip = "Remembers the light (with its bounce) and depth of what left the screen in a border around\nit\n(CRCGI_CANVAS_MARGIN percent per side). Rays that leave the screen march on through it and\npick up light from it.\nFading memory: moved with the motion at the screen's border; the trust fades by Canvas\nMemory every frame.\nPermanent memory: moved the same way; nothing fades with time. What left the screen is kept\nuntil the screen\nshows that place again and refreshes it (anything that changed off screen stays as it was\nlast seen).\nPermanent, world-space: every remembered point is moved by the camera's own measured motion\n(its turn, roll,\nmovement and zoom, fitted to the whole screen each frame) at its remembered distance, so\nnear and far things\noff screen move apart the way they do in the world. Nothing fades with time or speed; a\npoint is only forgotten\nwhen it would come from outside the canvas. Where the motion fit is uncertain (very little\ntexture on screen) it\nmoves the memory like Permanent memory for that frame.\nEvery mode empties the memory on a camera cut. Fading and Permanent memory also fade with\ncamera speed\n(Canvas Speed Fade).\nSee Normals / Canvas View > Off-Screen Light Only for what it adds.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float CanvasStrength <
    ui_category = "Off-Screen Canvas & Edges (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Light Strength (ADV)";
    ui_tooltip = "How much a ray takes from the off-screen canvas compared with an on-screen hit (also scaled\nby how much that canvas texel is still trusted, see Canvas Memory). 0 = canvas light\nignored, 1 = like an on-screen hit.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

uniform float CanvasPersistence <
    ui_category = "Off-Screen Canvas & Edges (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.8; ui_max = 0.998; ui_step = 0.001;
    ui_label = "Canvas Memory (per frame) (EXPERT)";
    ui_tooltip = "How long light that left the screen is remembered. Each frame the trust in it is multiplied\nby this (the light keeps its full colour and brightness). 0.985 = half trust after about 0.8\ns at 60 fps, 0.995 = about 2.3 s. Lower = safer when the off-screen scene changes, higher =\nlight stays longer. Fading memory only: the permanent modes keep the trust a texel was\nstored with.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.99;

uniform float CanvasSpeedFade <
    ui_category = "Off-Screen Canvas & Edges (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Speed Fade (EXPERT)";
    ui_tooltip = "Forgets the canvas faster while the camera moves fast (racing games, fast traversal), where\nwhat was remembered no longer lines up with the world. Above a camera speed of about 1.5 %\nof the screen height per frame (a turn of about 45 degrees per second at 60 fps) the trust\nshrinks every frame, exponentially: the faster the camera, the faster it goes. 0 = off, 0.5\n= a 90 degree per second turn halves the trust in about 0.3 s, 1 = twice as fast. Fading and\nPermanent memory only: the world-space mode moves the memory with the camera's measured\nmotion instead.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.7;

uniform float CanvasShadow <
    ui_category = "Off-Screen Canvas & Edges (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Shadow Memory (EXPERT)";
    ui_tooltip = "How much of the contact shadow of what left the screen is stored in the canvas next to its\nlight. A surface that was enclosed (a doorway, the gap under a car, a corridor) keeps its\ndarkness off screen: rays that pass at it or behind it count as blocked by this share of its\nshadow, so the GI near the screen border does not brighten when the occluders around it\nleave the screen. The darkness fades with the trust in the canvas. 0 = only the light is\nremembered. Needs Shadow Amount above 0 (the contact march is its source).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.65;

// ============================================================================
// SECTION: Range & Falloff
// How far the GI and the Shadow reach: each has its own draw distance and fade.
// ============================================================================

uniform float GIDistanceCutoff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5;
    ui_label = "Max GI Distance (linear depth)";
    ui_tooltip = "Linear depth where the GI has fully faded out, pixels farther than this get none (look at\nDebug View > Linear Depth to see where your scene falls). Games spread depth differently, so\nthe useful value changes per game. Values above 1 never cut anything. Lower it to save GI on\nfar scenery.\nGI Distance Fade Width sets how gradual the fade is. Fade With Receiver Distance also\nweakens GI with depth, use that one for a gentle falloff and this one as a hard limit.";
> = 1.5;

uniform float GIDistanceFadeWidth <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "GI Distance Fade Width (EXPERT)";
    ui_tooltip = "Width of the fade before Max GI Distance, as a fraction of it. 0 = hard cut, 0.5 = fades\nover the last half. Wider = more gradual loss of GI with distance.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float ShadowDistanceCutoff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5;
    ui_label = "Max Shadow Distance (linear depth)";
    ui_tooltip = "Linear depth where the Shadow has fully faded out, the same way Max GI Distance fades the GI\nbut set on its own. Pixels farther than this get no shadow, and the contact march skips them\n(it costs nothing there). Lower it so shadows blend into the distance instead of darkening\nfog and haze. Values above 1 never cut anything. Look at Debug View > Linear Depth to see\nwhere your scene falls.\nShadow Distance Fade Width sets how gradual the fade is.";
> = 1.5;

uniform float ShadowDistanceFadeWidth <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "Shadow Distance Fade Width (EXPERT)";
    ui_tooltip = "Width of the fade before Max Shadow Distance, as a fraction of it. 0 = hard cut, 0.5 = fades\nover the last half. Wider = the shadows thin out more gradually with distance.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float ProximityCameraDistanceInfluence <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Fade With Receiver Distance (EXPERT)";
    ui_tooltip = "Weakens the GI of surfaces far from the camera, smoothly with depth. 0 = the same strength\nat every distance, 1 = nothing left at the far plane.\nIt overlaps with Max GI Distance (both fade the GI with depth): use this for a gentle\nfalloff and Max GI Distance as a hard limit.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.2;

uniform float HitDistanceFalloff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Hit Distance Falloff (EXPERT)";
    ui_tooltip = "Weakens light that a ray picks up far away, measured against the farthest cascade's reach,\nso it looks the same at every resolution. 0 = off, which is the physical result because\nradiance cascades already fade light with distance. About 0.3 is gentle, 1 is strong.\nFade With Receiver Distance looks at how far the receiving surface is from the camera, this\none at how far the light travelled.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.05;

// ============================================================================
// SECTION: Shadow
// Darkening of enclosed places (crevices, corners, the foot of objects), from the contact march (at half the screen resolution by
// default): a near segment for fine contact and a far segment for the shadows at the foot of objects.
// ============================================================================

uniform float ShadowAmount <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Shadow Amount";
    ui_tooltip = "How much darker places that are more enclosed than their surroundings get (crevices, joints,\ncorners, the foot of an object). Higher = darker; above 1 the darkening keeps deepening (2 =\ntwice the contrast of 1). 0 = off and every shadow pass is skipped (it costs nothing). Below\n0 the opposite: those places get more bounce light, as if the walls around them filled them\nwith light (-1 strongest).\nLook at Debug View > Shadow.";
> = 0.6;

uniform float ContactRangeTexels <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 6.0; ui_step = 0.05;
    ui_label = "Shadow Contact Range (texels) (EXPERT)";
    ui_tooltip = "The size of the area every Shadow Method compares a place with (only places more enclosed\nthan it darken), and how far the contact march's near segment looks, in effect texels (so a\npreset looks the same at every screen resolution). Small = tight joints and cracks only.\nLarger = shadows at the foot of objects. Cost does not depend on it. Does nothing while\nShadow Amount is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4.1;

uniform float ContactFarTexels <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 32.0; ui_step = 0.25;
    ui_label = "Shadow Far Range (texels) (ADV)";
    ui_tooltip = "Contact march and Bitmask + far march only. How much further than Shadow Contact Range (with\nthe bitmask, Bitmask Radius) the march keeps looking, in effect texels: the shadows at the\nfoot of objects and under overhangs, beyond the fine contact lines. Its steps grow with\ndistance and test against each surface's measured thickness, so a ray passing behind an\nobject is not shadowed by it; what it finds counts less the farther away it is (a third at\nthe end of the range, for a soft outer edge). 0 = the contact range only. Costs up to six\nmore depth reads per ray.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 18.0;

uniform float ContactBiasTexels <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Shadow Contact Depth Bias (texels) (ADV)";
    ui_tooltip = "How far behind the depth buffer a contact ray must be to count as blocked. Too low: flat\nsurfaces shadow themselves (speckle, stripes on slopes). Too high: shallow crevices vanish.\nRaise it if flat walls look dirty in Debug View > Shadow. Does nothing while Shadow Amount\nis 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform int ShadowMethod <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Contact march (8 rays)\0Visibility bitmask + far march\0Visibility bitmask only\0";
    ui_label = "Shadow Method (EXPERT)";
    ui_tooltip = "How the Shadow finds what encloses each place.\nContact march: 8 rays, each marched over Shadow Contact Range and then over Shadow Far\nRange.\nVisibility bitmask (in the manner of VBAO): a few slices through the pixel, each read both\nways over Bitmask Radius; every depth sample covers the angles from its front to its back\n(its measured thickness, so light passes behind thin objects), kept as bits of a 32-sector\nmask per slice. Fewer reads than the march and an even, low noise that the history smooths\nquickly.\nBitmask + far march: the bitmask replaces the march's contact segment; the 8 rays only march\nthe far segment.\nBitmask only: no march at all, about half the cost of the march and steadier from frame to\nframe; no far shadows beyond Bitmask Radius.\nBitmask + far march (default): the bitmask's contact and the far march's overhangs, each\ndirection counted once (the far march only looks past what the bitmask found open).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform int BitmaskSlices <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 4;
    ui_label = "Bitmask Slices (EXPERT)";
    ui_tooltip = "Visibility bitmask only. Slices through each pixel per frame (each read in both directions).\nThey turn a little every frame and from pixel to pixel, so the history fills the circle in.\nMore = less noise per frame, cost grows with it.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform int BitmaskSteps <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 16;
    ui_label = "Bitmask Steps (EXPERT)";
    ui_tooltip = "Visibility bitmask only. Depth samples per direction of a slice (twice this per slice).\nMore = small occluders are missed less often, cost grows with it.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4;

uniform float BitmaskRadiusTexels <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0; ui_step = 0.05;
    ui_label = "Bitmask Radius (texels) (ADV)";
    ui_tooltip = "Visibility bitmask only. How far the slices reach, in effect texels (the same at every\nscreen resolution).\nWith Bitmask + far march the far segment starts here.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 6.0;

uniform float BitmaskStepPower <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Bitmask Step Spacing (ADV)";
    ui_tooltip = "Visibility bitmask only. 1 = samples evenly spaced over Bitmask Radius; higher = packed near\nthe pixel and spread out further away (finer contact, coarser reach).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float BitmaskThickness <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Bitmask Thickness Scale (ADV)";
    ui_tooltip = "Visibility bitmask only. Scales the thickness measured behind each surface (the same\nmeasurement the GI's rays and the far march use). 1 = as measured. Lower = light passes\nbehind objects more readily; higher = objects block as if deeper.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float ShadowPenumbra <
    ui_category = "Shadow"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Shadow Penumbra (ADV)";
    ui_tooltip = "Softens a shadow by the distance to what casts it, as the multibounce reads light over the\npenumbra of the ray that found it: an occluder d pixels away shades a band about d x 1.25 x\nthis wide, so the dark base where objects touch stays sharp and shadows cast from further\naway widen and lighten. The Shadow's blur reaches that far (up to 4 times its own reach, on\nthe same surface only). 0 = off. Works with every Shadow Method.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.85;

// ============================================================================
// SECTION: Temporal Accumulation
// Blending with previous frames; far-cascade accumulation and jitter.
// ============================================================================

uniform bool TemporalOn <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_label = "Temporal Accumulation (EXPERT)";
    ui_tooltip = "Blends the GI (lighting only, never the game image) with previous frames, moved with the\nmotion and rejected where depth or light disagree. It runs on the raw light BEFORE the\ndenoise. Off = every frame stands alone and the GI is noisy. The cascades from Far Cascades:\nAccumulate From Cascade onwards also keep their own longer history.\nThe other settings in this section do nothing while it is off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float TemporalFrames <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 64.0; ui_step = 0.5;
    ui_label = "Frames Accumulated (ADV)";
    ui_tooltip = "About how many frames the GI history represents. 1 = no accumulation. Higher = steadier\nlight but longer trails when the light changes. Far cascades accumulate more on top of this\n(see Far Cascades: Accumulation Growth), up to 64 frames.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 16.0;

uniform float TemporalLightGuard <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Light Change Guard (EXPERT)";
    ui_tooltip = "Drops the history where the light really changed. Differences inside the pixel's own noise\nare ignored first, so noise never counts as a change. A relative brightness difference of\nthis value beyond the noise gives no blend at all, half of it gives half. Lower = stricter\n(less ghosting, less smoothing).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.9;

uniform float TemporalDepthGuard <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 1.0; ui_step = 0.005;
    ui_label = "Depth Change Guard (EXPERT)";
    ui_tooltip = "Drops the history where the surface moved: a relative depth difference of this value gives\nno blend. Stops light trailing behind moving objects and in newly revealed areas. Lower =\nstricter.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.895;

uniform float MotionRejection <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 200.0; ui_step = 1.0;
    ui_label = "Motion Mismatch Rejection (EXPERT)";
    ui_tooltip = "How much the history is distrusted where the estimated motion could not find a good match\n(fast motion, moving objects). There the history is held close to the current frame's\nbrightness (within its own noise) and its weight lowered, at most to half, so the\naccumulation keeps running while anything moves. Higher = shorter trails, 0 = trust the\nmotion everywhere.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5.0;

uniform float TemporalJitter <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Ray Jitter Accumulation (ADV)";
    ui_tooltip = "Rotates every ray's start position and direction a little each frame (a 16-frame cycle) and\nlets the history average them, so thin or sparse geometry converges instead of sliding\nthrough a fixed pattern. The amount fades with each pixel's history confidence: new or\nrejected pixels use nearly fixed rays (no grain), settled pixels get the full jitter. 0 =\nfixed pattern.\nOnly works with Temporal Accumulation on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

uniform int FarAccumStart <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Far Cascades: Accumulate From Cascade (EXPERT)";
    ui_tooltip = "Cascades from this one onwards (1 = nearest) keep their own history, are jittered every\nframe, and accumulate more the farther they are. Far cascades have few, long rays, so their\nnoise is large and static and cannot be filtered spatially, accumulating jittered samples\naverages it out. Lower = steadier near-mid range, slower to react.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float FarAccumGrowth <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Far Cascades: Accumulation Growth (ADV)";
    ui_tooltip = "Each cascade from Far Cascades: Accumulate From Cascade onwards accumulates Frames\nAccumulated times this, once more for every step past the start cascade, capped at 64\nframes. 1 = the same as the rest of the GI. Higher = steadier far light that reacts more\nslowly to lighting changes.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.15;

uniform float FarJitter <
    ui_category = "Temporal Accumulation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Far Cascades: Jitter (ADV)";
    ui_tooltip = "Moves the far cascades' probes within their tile, and their rays within their direction\ncell, a little every frame, so the accumulated history covers the whole tile instead of one\nfixed point. This is what removes the static noise of the far cascades. The amount fades\nwith each probe's history confidence, like Ray Jitter Accumulation. 0 = fixed pattern (the\nstatic noise stays).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.35;

// ============================================================================
// SECTION: GI Denoise
// Spatial smoothing of the GI at effect resolution. The Shadow has its own filter (Shadow Denoise).
// ============================================================================

uniform int DenoiseIterations <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0; ui_max = 5;
    ui_label = "Denoise Iterations (EXPERT)";
    ui_tooltip = "Edge-aware a-trous passes (5 x 5 taps each) on the accumulated light at the effect's\nresolution, before the upsample. 0 = off (only the temporal accumulation; the other denoise\nsettings then do nothing, Debug View > GI Before Denoise shows the light without it).\n The tap spacing doubles every pass (1, 2, 4, 8, 16 x Denoise Tap Spacing), so each extra\npass roughly doubles the reach: 2 = about 6 texels, 4 = 30, 5 = 62 effect texels each side\n(at Denoise Tap Spacing 1). Passes never blur across depth edges or surface corners.\nSettled, clean pixels stay sharp on their own; noisy and young ones are blurred widely. 5 =\nvery smooth, RTGI-like. 2-3 = sharper and cheaper. Shadows have their own filter (Shadow\nDenoise).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5;

uniform float DenoiseBlurStrength <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 8.0; ui_step = 0.1;
    ui_label = "Denoise Blur Strength (EXPERT)";
    ui_tooltip = "How much brightness difference the filter averages across (the luminance edge stop). Low =\nit keeps every light/dark boundary, including the noise itself (grainier). High = it blurs\nlight patterns together as long as depth and normal agree (very smooth, softer light\ndetail). Depth and normal edges are never crossed at any value.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5.0;

uniform float DenoiseStep <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Denoise Tap Spacing (texels) (EXPERT)";
    ui_tooltip = "Scales the tap spacing of every denoise pass (1 = contiguous taps in the first pass,\ndoubling per pass). Above 1 the reach grows without extra passes, but faint grid patterns\ncan appear. Below 1 the filter is finer and softer.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.05;

uniform float DenoiseVarianceGuide <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Variance Guided Denoise (EXPERT)";
    ui_tooltip = "Lets the measured noise of each pixel (from its accumulated history, or its neighbourhood\nwhile it is new) steer the filter: noisy pixels blur widely, clean ones stay sharp, so real\nlighting edges (a shadow boundary, a bright patch) survive. 0 = only depth and normal guide\nthe filter (smoothest, softens light detail).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

uniform float DenoiseDepthScale <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 20.0;
    ui_label = "Denoise Distance Shrink (EXPERT)";
    ui_tooltip = "Makes the blur smaller on distant surfaces (fewer pixels cover them, so a smaller kernel is\nenough). 0 = no shrink. Too high under-filters the distance.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform int DenoiseDepthMode <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Surface plane\0Relative depth\0Absolute depth\0";
    ui_label = "Denoise Edge Test (EXPERT)";
    ui_tooltip = "How a tap is judged to be on the same surface as the pixel.\nSurface plane: distance from the pixel's tangent plane (grazing floors stay smooth, objects\nin front or behind are rejected).\nRelative depth: depth difference relative to distance.\nAbsolute depth: plain depth difference (strict near, loose far).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float DenoiseDepthSharpness <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 8.0;
    ui_label = "Denoise Edge Sharpness (EXPERT)";
    ui_tooltip = "Strength of the edge test chosen in Denoise Edge Test. Higher = stricter (stops at smaller\ndepth steps, more residual noise near edges). Lower = more blur across edges.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.165;

uniform float DenoiseNormalPower <
    ui_category = "GI Denoise (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Denoise Normal Power (EXPERT)";
    ui_tooltip = "Taps count by their normal agreement raised to this. Higher = the blur stops at creases and\ncorners. Lower = it blurs across them.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2.68;

// ============================================================================
// SECTION: GI Upsample
// The edge-aware upsample of the GI to full resolution.
// ============================================================================

uniform int UpsampleMode <
    ui_category = "GI Upsample (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Edge-aware, surface plane\0Edge-aware, relative depth\0Bilinear\0";
    ui_label = "GI Upsample (EXPERT)";
    ui_tooltip = "How the denoised GI reaches full resolution. Edge-aware: each pixel only takes light from\neffect texels on its own surface, and a thin feature that matches none takes the closest in\ndepth instead of a blend of other surfaces. Surface plane judges by distance from the\npixel's tangent plane, relative depth by the depth gap. Bilinear: plain filtering (cheapest,\nhalos at depth edges).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float UpsampleDepthSharpness <
    ui_category = "GI Upsample (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 8.0;
    ui_label = "Upsample Edge Sharpness (EXPERT)";
    ui_tooltip = "How strictly the edge-aware upsample sticks to the pixel's own surface. Higher = crisper\nedges, but thin features may pick a single tap. Lower = softer, more halo risk. Does nothing\nwith Bilinear.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.1;

uniform float UpsampleNormalPower <
    ui_category = "GI Upsample (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Upsample Normal Power (EXPERT)";
    ui_tooltip = "Upsample taps count by their normal agreement raised to this. Higher = sharper at creases.\nDoes nothing with Bilinear.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

// ============================================================================
// SECTION: Shadow Denoise
// Filtering of the contact march, separate from the GI's: its own history length, blur, edge guide and depth test.
// ============================================================================

uniform float ShadowTemporalFrames <
    ui_category = "Shadow Denoise (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 64.0; ui_step = 0.5;
    ui_label = "Shadow Frames Accumulated (ADV)";
    ui_tooltip = "About how many frames the Shadow's history represents, separate from the GI's Frames\nAccumulated.\n1 = no history. Higher = steadier shadows, but longer trails behind moving objects. The\nhistory is held inside the range of this frame's neighbours on the same surface, so it never\ndrifts far. Needs Temporal Accumulation.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 16.0;

uniform float ShadowBlur <
    ui_category = "Shadow Denoise (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Shadow Blur (ADV)";
    ui_tooltip = "Smooths the Shadow on its own surface (it never crosses a depth edge), separate from the GI\ndenoise.\n0 = no smoothing, 1 = the full blur, above 1 the blur also reaches further (twice as far at\n2).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float ShadowVarianceGuide <
    ui_category = "Shadow Denoise (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Shadow Variance Guide (ADV)";
    ui_tooltip = "Keeps the dark base of a shadow (where an object meets a surface) crisp instead of blurring\nit out.\nWhere the middle of the blur is darker than the blur's average by more than its spread, it\nis kept as it is. Strongest at the camera and fading out by Shadow Detail Distance, so far\nshadows and the soft reach of every shadow are simply blurred.\n0 = blur everything alike (the steadiest). Higher = crisper near bases; above 0.5 a thin\nbase starts to break into dashes along the effect's texel grid and more of its grain shows.\nFull filter (CRCGI_SHADOW_DENOISER 2): blurs less where a spot differs from the blur's mean,\ndarker or brighter, at every distance; there 0 is the steadiest by far.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.65;

uniform float ShadowDetailDistance <
    ui_category = "Shadow Denoise (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.001; ui_max = 0.5; ui_step = 0.001;
    ui_label = "Shadow Detail Distance (linear depth) (ADV)";
    ui_tooltip = "Simple filter only. Up to which distance Shadow Variance Guide keeps shadow bases crisp, in\nthe units of Max Shadow Distance (linear depth). The guard is strongest at the camera and\ngone at this distance; beyond it shadows are only blurred.\nLower = only the nearest shadows keep crisp bases. Higher = farther shadows keep them too\n(more of their grain shows).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform float ShadowDepthSharpness <
    ui_category = "Shadow Denoise (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Shadow Depth Sharpness (ADV)";
    ui_tooltip = "How strictly the Shadow blur stays on the texel's own surface.\nHigher = it stops at smaller depth steps (less smoothing across bumps and creases). Lower =\nmore smoothing across them.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

// ============================================================================
// SECTION: Edge Anti-Aliasing
// A morphological anti-aliasing pass (in the manner of SMAA 1x) on depth silhouettes, after everything else.
// ============================================================================

uniform bool EdgeAA <
    ui_category = "Edge Anti-Aliasing (ADV)"; ui_category_closed = true;
    ui_label = "Silhouette Anti-Aliasing (SMAA) (ADV)";
    ui_tooltip = "Smooths the stair-steps along silhouettes after the GI and the Shadow are composited: the GI\nis traced at a lower resolution and upsampled per pixel, so its edge follows the depth\nbuffer's pixel staircase. Edges are found from depth (by the full-resolution geometry pass),\nso textures, text and the UI are never blurred, only where one object stands in front of\nanother. Look at a silhouette against a lit wall to compare. CRCGI_EDGE_AA 0 removes its\npasses.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = false;

uniform float EdgeAAQuality <
    ui_category = "Edge Anti-Aliasing (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Silhouette AA Quality (EXPERT)";
    ui_tooltip = "1 = quality, 0 = performance. Sets how far along an edge it searches (4 to 24 pixels each\nway: longer, shallower staircases get a smooth gradient) and how small a depth step counts\nas a silhouette (3 % down to 1 % of the depth). Only edge pixels pay for the search.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

// ============================================================================
// SECTION: Light Pickup
// How a ray turns what it hits into light.
// ============================================================================

uniform float PreFilterGamma <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.6; ui_max = 1.6;
    ui_label = "Pre-Filter Gamma (EXPERT)";
    ui_tooltip = "Gamma on the picked-up light. Above 1 favours the brighter parts of the image, below 1 evens\nlit and dim surfaces out. It also changes which surfaces reach the Emitter Threshold.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.999998;

uniform float PickupBlurTexels <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.01;
    ui_label = "Pickup Blur (texels) (EXPERT)";
    ui_tooltip = "The image rays pick light from is softened once per frame over this radius, in effect\ntexels. Larger = steadier bounce and less sparkle from small bright details. Smaller =\nsharper but noisier. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float SurfaceBounceThreshold <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.3; ui_step = 0.001;
    ui_label = "Surface Bounce Threshold (ADV)";
    ui_tooltip = "The surface brightness at which a surface counts for half as a source of bounce light.\nDimmer surfaces count less and brighter ones more, smoothly, with no cutoff. Raise it to\nkeep shadowed and dark surfaces from lighting their surroundings. Debug View > Emitters\nshows what is sampled (grey = ordinary surfaces, black = nothing sampled).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.12;

uniform float EmitterThreshold <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0;
    ui_label = "Emitter Threshold";
    ui_tooltip = "Brightness above which a surface counts as a light source (an emitter) and gets Emitter\nBoost. Look at Debug View > Emitters: orange pixels are what the shader treats as emitters.\nRaise the threshold until only real lamps, fire and sunlit spots are orange, lower it if\nlamps are not.";
> = 0.515;

uniform float EmitterSensitivity <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 3.0;
    ui_label = "Emitter Sensitivity (transition sharpness) (EXPERT)";
    ui_tooltip = "How abrupt the step from ordinary surface to emitter is around Emitter Threshold. Higher = a\nsharp edge, lower = a gradual one (the transition is Emitter Threshold divided by this\nwide). It shows as the softness of the orange in Debug View > Emitters.\nWith Emitter Boost at 1 it only decides which surfaces keep their image colour for Relit\nPickup Bias.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

uniform float EmitterBoost <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 30.0;
    ui_label = "Emitter Boost (EXPERT)";
    ui_tooltip = "Multiplier on the light of emitters. 1 = lamps bounce like any lit wall. Higher = lamps and\nbright spots throw more light (and fireflies if too high). It multiplies on top of Pickup\nBrightness Cap, so a low cap does not limit it. See also HDR Light Pickup.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.35;

uniform float MaxSampleLuminance <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 4.0;
    ui_label = "Pickup Brightness Cap (fireflies) (EXPERT)";
    ui_tooltip = "The most light one surface may hand to a ray, before Emitter Boost and HDR Light Pickup\nmultiply it. Low = lamps and lit walls bounce about equally and there are no fireflies.\nHigher = brighter surfaces throw proportionally more light, and small bright lights give\nfireflies. In Debug View > Hit Radiance Buffer every surface that reaches this cap looks\nequally bright.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.1;

uniform float DarkSurfacesBlock <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.01;
    ui_label = "Dark Surfaces Block Rays (EXPERT)";
    ui_tooltip = "Makes dark surfaces shadow casters: the darker a surface, the thicker its hit band, so rays\nthat pass behind a dark object (armour, rock faces, shadowed bark) are blocked by it instead\nof picking up the bright light behind it. Dark objects then darken their surroundings. 0 =\noff, higher = stronger.\nWhat counts as dark is set by Surface Bounce Threshold. The thicker band is still limited by\nMax Hit Thickness.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float RelitBias <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Pickup Bias (geometry + lights + bounce) (EXPERT)";
    ui_tooltip = "The game's image is lit by the game (its baked ambient, shadow maps and light probes). At 0\na ray that hits a surface picks up exactly that. Raising it lights the surface again from\nwhat this effect knows: its reflectance (its colour with the large-scale lighting taken out)\ntimes the light that last frame's GI says reaches that spot. A surface the game left\nflat-lit but that is walled in now bounces what reaches it, and a surface the game lit from\na probe that is not there stops glowing.\nLight sources and bright, directly lit surfaces keep their image colour (see Relit Highlight\nKeep). 0 = image only, 1 = fully relit. It reduces Multibounce Strength by the same share,\nbecause the relit pickup already passes bounce on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform float RelitReflectance <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Reflectance (EXPERT)";
    ui_tooltip = "How much of the light that reaches a relit surface it hands on. Each bounce is this much\nweaker than the last, so lower values settle faster and keep rooms from filling with light,\nand higher values carry bounce farther. Does nothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

uniform float RelitDetail <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Albedo Detail (EXPERT)";
    ui_tooltip = "How much of a pixel's reflectance detail is kept (its brightness relative to the average\naround it, which divides out slow baked lighting). 0 = every surface reflects the same, only\nits hue is kept. 1 = full detail (the edge of a baked shadow may read as dark texture).\nDoes nothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float RelitDetailRadius <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 12.0; ui_step = 0.5;
    ui_label = "Relit Detail Radius (cascade texels) (EXPERT)";
    ui_tooltip = "How far around a pixel the baked lighting is assumed to be constant, in effect texels.\nLarger = broader shadows and light pools are removed from the reflectance, fine texture\nblurs into them. Does nothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 9.0;

uniform float RelitKeepBright <
    ui_category = "Light Pickup"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Highlight Keep (EXPERT)";
    ui_tooltip = "Bright surfaces are mostly directly lit (sun, lamps), and direct light is in the image but\nnot in the GI, so they keep their image colour instead of being relit. 1 = surfaces above\nabout 0.25-0.7 of display brightness are never relit. 0 = only emitters are kept. Does\nnothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.6;

// ============================================================================
// SECTION: Radiance Cascades
// Cascade layout, rays and steps.
// ============================================================================

uniform int RaysPerCell <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 4;
    ui_label = "Rays Per Cell (quality) (EXPERT)";
    ui_tooltip = "Each probe direction traces this many stratified sub-rays and averages them. More =\nsmoother, steadier cascades (the temporal history smooths further). Cost grows linearly.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform int StepsNear <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3; ui_max = 12;
    ui_label = "Ray Steps: Cascades 1-2 (near) (EXPERT)";
    ui_tooltip = "Samples per ray in cascades 1 and 2 (the short ones). Each ray only covers its own short\ninterval, so a few are enough. Raise it if thin geometry close to surfaces is missed. Cost\ngrows linearly.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 6;

uniform int StepsFar <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3; ui_max = 12;
    ui_label = "Ray Steps: Cascades 3+ (far) (EXPERT)";
    ui_tooltip = "Samples per ray in cascades 3 and up (the long ones). Long intervals need more steps to not\nskip thin geometry. Cost grows linearly.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 8;

uniform float CascadeReach <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Cascade Reach (screen diagonals) (EXPERT)";
    ui_tooltip = "How far the farthest cascade reaches, as a fraction of the screen diagonal (so it is\nresolution independent). The cascades from Reach Applies From Cascade onwards are spread\nevenly between the end of the cascade before them and this distance, the earlier cascades\nkeep their natural layout. Lower = the far cascades look at nearer geometry with finer steps\n(steadier). Higher = light from farther across the screen. Look at Show Single Cascade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform int ReachStartCascade <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Reach Applies From Cascade (EXPERT)";
    ui_tooltip = "The first cascade (1 = nearest) that Cascade Reach stretches. Cascades before it keep the\nnatural layout where each interval is 4 times the last. Lower = more cascades share the\nreach (each shorter and denser). Higher = only the last ones are stretched.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float CascadeOverlap <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5; ui_step = 0.01;
    ui_label = "Cascade Cross-Fade (EXPERT)";
    ui_tooltip = "Each cascade's rays continue this fraction into the next cascade's interval and fade out\nthere while the next one fades in. Removes rings at fixed distances from edges. Costs that\nfraction of extra steps. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform int AdaptiveRays <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Boost new areas\0Boost new areas, save on stable ones\0";
    ui_label = "Adaptive Ray Count (EXPERT)";
    ui_tooltip = "Uses the temporal history to decide how many rays a probe needs. Where the surface was\nhidden last frame (its depth or normal does not match, or it has no history yet) the probe\ntraces 4 rays per cell, so newly revealed areas clean up faster. 'Save' also traces one ray\nfewer where the history is settled (at least 4 frames on the same surface).\nOnly the geometry decides, not the motion match, so image noise never switches a probe\nbetween the two counts. Needs Temporal Accumulation on. Off = Rays Per Cell everywhere.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float StartJitterAmount <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Ray Start Jitter (draw distance vs noise) (EXPERT)";
    ui_tooltip = "Each ray's first sample sits at a fixed per-ray offset, so neighbouring rays probe different\nspots and thin or sparse far geometry is found on average. 1 = full offset (most coverage,\nsome pattern noise). 0 = every ray samples mid-step (no pattern noise, misses more). The\npattern is fixed per pixel, so it never flickers.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.28;

uniform float ConeFootprint <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Radiance Cone Blur (EXPERT)";
    ui_tooltip = "Rays sample a blurred copy of the light at a level that matches how wide their cone is at\nthe hit. Softens speckle from small bright lights. Higher = blurrier distant light. 0 = off.\nMax Cone Blur Mip limits how blurry it may get.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.405;

uniform float MaxConeMip <
    ui_category = "Radiance Cascades (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 5.0;
    ui_label = "Max Cone Blur Mip (EXPERT)";
    ui_tooltip = "The blurriest level Radiance Cone Blur may use. Lower keeps far light sharper (and noisier).\nDoes nothing while Radiance Cone Blur is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2.88;

// ============================================================================
// SECTION: Merge & Gather
// How cascades are merged and read.
// ============================================================================

uniform float GatherSmoothing <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Gather Smoothing (quality) (EXPERT)";
    ui_tooltip = "How the final per-pixel GI reads the cascade probes. 0 = bilinear over 4 probes. Above 0 = a\nwider tent over 16 probes: smoother GI and less blockiness on the probe grid (still\nedge-aware). Costs a few more fetches per pixel.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform bool BilinearDirectionMerge <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_label = "Bilinear Direction Merge (quality) (EXPERT)";
    ui_tooltip = "When a cascade is merged into the one below, the parent's light for a direction is read with\nbilinear filtering between neighbouring direction cells instead of snapping to one cell.\nSmoother directions at no extra fetches. Leave it on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float ProbeDepthSharpness <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2.0; ui_max = 64.0;
    ui_label = "Probe Edge Sharpness (EXPERT)";
    ui_tooltip = "How strictly probes interpolate only with probes on the same surface (used by the gather and\nby cascade merging). Higher = crisper silhouettes and less light leaking across edges. Lower\n= smoother but more bleed.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 10.0;

uniform int ProbeWeightMode <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Relative depth + normal\0Surface plane distance\0";
    ui_label = "Probe Edge Weighting (EXPERT)";
    ui_tooltip = "How the merge, gather and structure lookup decide that a neighbouring probe lies on the same\nsurface. Relative depth + normal: depth gap relative to distance times normal agreement.\nSurface plane distance: distance from the receiver's tangent plane, which keeps floors and\nwalls seen at grazing angles smooth. Probe Edge Sharpness scales both.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0;

uniform float ProbeNormalPower <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Probe Normal Agreement Power (EXPERT)";
    ui_tooltip = "Only used with Relative depth + normal weighting. Probes count by their normal agreement\nraised to this. Higher = a probe on a differently facing surface counts for much less\n(sharper creases).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5.325;

uniform float MergeSharpnessFalloff <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Merge Sharpness Falloff (EXPERT)";
    ui_tooltip = "Makes the merge blend more freely in the coarse far cascades than in the fine near ones:\nProbe Edge Sharpness is divided by 1 plus this times the cascade number. 0 = the same\nsharpness at every cascade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float MergeHorizon <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "Merge Horizon Cutoff (EXPERT)";
    ui_tooltip = "A parent probe is skipped for a direction that lies closer than this to its horizon. Avoids\nreading grazing directions the parent's surface cannot see. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.315;

uniform float MergeEnergyCarry <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.6; ui_step = 0.005;
    ui_label = "Energy Carry (per cascade step) (EXPERT)";
    ui_tooltip = "How much of the light a farther cascade hands down survives the merge. Each merge multiplies\nit by this, once per 4x step in distance, so it compounds from the far cascades toward the\nnear ones. 1 = unchanged. Above 1 makes up the energy far cascades lose (missed thin\ngeometry, interpolation, depth rejection). Below 1 favours near light. Only light is scaled,\nnever visibility.\nEnergy Carry From Cascade limits which merges it applies to.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.4;

uniform int EnergyCarryStart <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Energy Carry From Cascade (EXPERT)";
    ui_tooltip = "Energy Carry applies to the light handed down by this cascade and every farther one (1 =\nnearest). 2 = every merge. Higher = only the far cascades are boosted and near light stays\nas traced. Does nothing while Energy Carry is 1.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float MergeVisibility <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Merge Visibility Check (EXPERT)";
    ui_tooltip = "When a cascade is merged into the one below, the straight line from the child probe to each\nparent probe is checked against the depth buffer (3 taps). A parent hidden behind something\n(a pillar, a wall edge) is down-weighted by this much, so light does not leak around\ncorners. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float MergeVisibilityTolerance <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.3; ui_step = 0.005;
    ui_label = "Merge Visibility Tolerance (EXPERT)";
    ui_tooltip = "How far, relative to its depth, a surface must stick out in front of the line between two\nprobes to count as blocking it. Higher = only clear occluders count (fewer false blocks on\nbumpy surfaces). Lower = stricter. Does nothing while Merge Visibility Check is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.06;

// ============================================================================
// SECTION: Depth Separation
// What blocks rays and which surfaces exchange light.
// ============================================================================

uniform float DepthSeparationLimit <
    ui_category = "Depth Separation (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 20.0;
    ui_label = "Depth Separation Limit (EXPERT)";
    ui_tooltip = "A surface only receives bounce from something close to it in depth, measured relative to\ndistance. At this value the bounce has faded to zero, so a character or pole far in front of\na wall no longer tints it. Lower = stricter. 20 = effectively off.\nLong draw distances (a road running to the horizon) need a high value. See also Far Cascade\nSeparation Relax and Foreground-to-Background Block.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 15.0;

uniform float DepthSeparationSoftness <
    ui_category = "Depth Separation (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0;
    ui_label = "Depth Separation Softness (EXPERT)";
    ui_tooltip = "How gradually the bounce fades out before the Depth Separation Limit. 1 = it starts fading\nat 0. A small value = full strength, then a sharp drop near the limit.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.725;

uniform float ForegroundBleedBlock <
    ui_category = "Depth Separation (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Foreground-to-Background Block (EXPERT)";
    ui_tooltip = "Extra strictness when the light comes from something closer to the camera than the surface\nreceiving it. 0 = the same limit both ways, 1 = the limit shrinks to 40% for foreground\nemitters. Stops foreground objects from painting the background.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.855;

uniform float DepthSeparationFarRelax <
    ui_category = "Depth Separation (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Far Cascade Separation Relax (EXPERT)";
    ui_tooltip = "Light that travels far across the screen usually comes from a surface at a different depth\n(the far end of a street or track), so the Depth Separation Limit rejects far hits much more\noften than near ones and the far cascades lose energy. This raises the limit for the far\ncascades: it is multiplied by 1 plus this times the cascade number. 0 = the same limit in\nevery cascade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float DepthTolScaling <
    ui_category = "Depth Separation (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relative Depth Tolerances (long draw distance) (EXPERT)";
    ui_tooltip = "Fixes depth checks on games with a very long far plane (racing, flight, open worlds). Ray\nDepth Drift Limit and the small offsets in the depth comparisons are written in absolute\nlinear depth. When the whole area around the camera sits at depth 0.001-0.05 those values\nare bigger than the geometry there: nothing is separated, and everything near the car looks\nflat.\n1 = every one of them is scaled by the depth of the surface being tested (relative to\nTolerance Reference Depth), so they hold at any distance. 0 = absolute units.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float DepthTolReference <
    ui_category = "Depth Separation (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.001; ui_max = 1.0; ui_step = 0.001;
    ui_label = "Tolerance Reference Depth (EXPERT)";
    ui_tooltip = "The linear depth at which the depth checks keep exactly the value on their own sliders while\nRelative Depth Tolerances is above 0. Nearer surfaces get proportionally smaller tolerances,\nfarther ones larger. Set it to the depth where your slider values already look right (the\ntypical depth around the car or the camera). Does nothing while Relative Depth Tolerances is\n0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.001;

// ============================================================================
// SECTION: Hit Detection
// When a ray counts as a hit: thickness, facing, ray depth model.
// ============================================================================

uniform int SilhouetteSearchSteps <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 6;
    ui_label = "Thickness Search Range (EXPERT)";
    ui_tooltip = "How far the shader searches for an object's edges in each of four directions, to measure how\nthick it is: values 1 to 6 search up to 1, 2, 4, 8, 16 or 32 full-resolution pixels. An edge\nbeyond the range counts as lying at its end, so a wider object gets the thickness the range\nproves (the least it can be), then Object Thickness Cap. A longer search measures wider\nobjects exactly and costs more depth reads.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 6;

uniform float SilhouetteDepthGap <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.2;
    ui_label = "Thickness Silhouette Gap (EXPERT)";
    ui_tooltip = "How far behind the object (relative to its depth, and to its own surface plane) a pixel must\nbe to count as the object's edge. Lower finds subtler edges but starts mistaking steep\nslopes and depth noise for edges. Higher only finds clear edges.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.16;

uniform float ThinObjectScale <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 8.0;
    ui_label = "Object Thickness Scale (EXPERT)";
    ui_tooltip = "Multiplies the measured thickness. Higher = thin objects get a wider hit band (rays hit them\nmore easily). Lower = rays pass behind them more easily.\nThe result is still limited by Object Thickness Cap, so once the measured thickness times\nthis reaches the cap, raising it further changes nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.675;

uniform float ObjectThickness <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 1.0;
    ui_label = "Object Thickness Cap (EXPERT)";
    ui_tooltip = "The most thickness a surface is given, as a fraction of its own depth: the upper limit of\nthe measured thickness (Thickness Search Range). The ray's own step and the surface slope\nadd on top of it, and Max Hit Thickness limits the total.\nRaise it if rays pass through thin objects and miss them. Too high and rays hit surfaces\nfrom far behind them (dark halos). If it is equal to or above Max Hit Thickness, Max Hit\nThickness decides and this changes nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.01;

uniform float HitFrontTolerance <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Hit Front Tolerance (EXPERT)";
    ui_tooltip = "How far IN FRONT of a surface, as a fraction of its hit band, a ray may stop and still count\nas a hit. 0 = the ray must be inside the band. Raise it if rays miss grazing surfaces\n(floors seen at a low angle) because they stop just short.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

uniform float HitThicknessCap <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Max Hit Thickness (fraction of depth) (EXPERT)";
    ui_tooltip = "The most any hit band may be thick, as a fraction of the surface's own depth, whatever it is\nmade of (object thickness, the ray's step, the surface slope). It matters for the long steps\nof the far cascades and for anything close to the camera, where the band can grow bigger\nthan the surface's own depth and rays hit the character or the grass next to the camera from\nfar behind, which darkens everything around the player and makes the far cascades splotchy.\nLower = stricter. 1 = effectively off.\nIf Object Thickness Cap plus the ray step is already below this, this changes nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.35;

uniform float FacingCheckIntensity <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Facing Check Intensity (EXPERT)";
    ui_tooltip = "How much a surface that faces away from the ray is dimmed. 0 = off (back-facing hits give\nfull light). 1 = fully respected: the back of a lit surface bounces little light. Very thin\nobjects fade the check out, because their normals are unreliable. Facing Check Steepness and\nFacing Check Bias do nothing at 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.99;

uniform float FacingCheckSlope <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 8.0;
    ui_label = "Facing Check Steepness (EXPERT)";
    ui_tooltip = "How sharply a hit switches between front-facing and back-facing. The facing weight is the\ndot product of the hit normal and the ray, times this, plus Facing Check Bias, limited to\n0-1. Higher = a sharper switch.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.87;

uniform float FacingCheckBias <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Facing Check Bias (EXPERT)";
    ui_tooltip = "How much light a surface seen exactly edge-on still gives (the added term of the facing\nweight, see Facing Check Steepness). Raise it so grazing hits still bounce, lower it to cut\nthem.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.59;

uniform int RayDepthModel <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Slope heuristic (changing FOV)\0Perspective-correct\0";
    ui_label = "Ray Depth Model (EXPERT)";
    ui_tooltip = "Where in depth a ray is when it reaches a point on screen.\nSlope heuristic: the perspective curve of a ray at the centre of the screen, with Ray Depth\nSlope standing in for the field of view. It does not read the Field of View, so it keeps\nworking in games whose field of view changes all the time (zoom, sprint, cutscenes) where no\nsingle Field of View value is right.\nPerspective-correct: the exact depth of the 3D ray there, from the Field of View. Best when\nthe Vertical Field of View is set correctly; rays start lifted off the surface by\nPerspective Ray Lift.\nBoth scale with the depth of the surface, so near and far geometry behave the same. Ray\nDepth Drift Limit caps both.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float PerspectiveLift <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0;
    ui_label = "Perspective Ray Lift (texels) (EXPERT)";
    ui_tooltip = "Only used with Perspective-correct. How far rays start off the surface along its normal, in\ntexels. Higher avoids rays hitting their own surface on curved or noisy geometry\n(self-shadow speckle). Too high loses contact bounce.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.185;

uniform float RayDepthSlope <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.2; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Ray Depth Slope (per screen height) (EXPERT)";
    ui_tooltip = "Only used with the Slope heuristic. How fast a ray recedes (or approaches) as it crosses the\nscreen, relative to the depth it started at: the view-plane height of the screen, 2 x\ntan(vertical FOV / 2). 1.15 matches 60 degrees, 1.68 matches 80, 2.86 matches 110. In a game\nwhose field of view changes, pick a value near the middle of its range: the curve keeps its\nperspective shape, only its rate is off by the ratio. Higher = rays leave the surface plane\nsooner.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.15;

uniform float RayDepthDriftLimit <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 10.0;
    ui_label = "Ray Depth Drift Limit (EXPERT)";
    ui_tooltip = "Caps how far a ray's expected depth may drift from the surface it started on, however far it\ntravels, so long rays cannot leave the depth range of everything on screen. Used by both ray\ndepth models. Games spread depth differently, so very long draw distances may need a\ndifferent value (or Relative Depth Tolerances).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.08;

// ============================================================================
// SECTION: Geometry Reconstruction
// How normals are rebuilt from depth.
// ============================================================================

uniform float SilhouetteAngle <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 30.0;
    ui_label = "Silhouette Angle (degrees) (EXPERT)";
    ui_tooltip = "A depth step between neighbouring pixels that is steeper than a surface this close to\nedge-on counts as a silhouette, not a slope. Higher = more steps count as silhouettes. Used\nby the normals rebuilt from depth (cascades, the full-resolution geometry of the upsample\nand the Shadow).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform bool SmoothNormals <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_label = "Smoothed Normals (EXPERT)";
    ui_tooltip = "Averages each normal rebuilt from depth with the rebuilt normals of 4 neighbours, for calmer\nGI and Shadow on rough detail and noisy depth (normal denoising). Applies to the\ncascade-resolution geometry and to the full-resolution geometry of the upsample and the\nShadow; thin features keep their camera-facing normal. Off = the normals as rebuilt (no\nextra cost).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float NormalSmoothTexels <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.15; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Normal Smoothing Radius (texels) (EXPERT)";
    ui_tooltip = "Distance of the 4 neighbours averaged into each rebuilt normal, in effect texels\n(CRCGI_RESOLUTION_DIVISOR screen pixels each). Larger = calmer normals and rounder corners.\nDoes nothing with Smoothed Normals off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.25;

uniform float NormalSmoothEdgeStop <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Normal Smoothing Edge Stop (EXPERT)";
    ui_tooltip = "Leaves neighbours that are off this pixel's surface plane out of the normal average. 0 =\nevery neighbour counts (a twig blends with the wall behind it), 1 = full edge stop. Does\nnothing with Smoothed Normals off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

// ============================================================================
// SECTION: Debug
// Look inside the pipeline. Leave on Off for normal use.
// ============================================================================

uniform int DebugView <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off\0GI Only\0Bounce Only, no sky\0Cascade Visibility\0Cascade Enclosure (1 - visibility)\0Normals\0Hit Radiance Buffer\0Linear Depth\0Object Thickness (red = thin)\0GI Before Denoise\0Shadow\0Motion Flow\0Emitters (sampled light and light sources)\0Field of View Estimate\0";
    ui_label = "Debug View";
    ui_tooltip = "Replaces the picture with an internal buffer, to check one stage at a time. GI-type views\nuse Debug Gain.\nGI Only / Bounce Only: the light by itself (the first thing to look at while tuning, it\nignores GI Intensity).\nCascade Visibility / Enclosure: the share of rays that reach nothing in any cascade (open\nsky or the far end of the reach), from the GI's own merge.\nNormals: a flat wall must be one even colour, speckle means the Field of View or depth setup\nis off.\nLinear Depth: the sky must be clearly separate from the terrain (Sky Rejection Depth).\nObject Thickness: red = thin (the measured thickness against Object Thickness Cap).\nShadow: the darkening factor of the Shadow section (mid grey = none, darker = shadowed).\nEmitters: what the shader samples light from and what it treats as a light source (grey =\nsampled light, orange = emitter, black = nothing sampled).\nFor the rebuilt normals and the off-screen canvas see Normals / Canvas View.";
> = 0;

uniform float DebugGain <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 1.0; ui_max = 40.0;
    ui_label = "Debug Gain";
    ui_tooltip = "Brightness multiplier for the GI-type debug views and the single-cascade view. It has no\neffect on the normal image.";
> = 6.0;

uniform int CascadeDebugLevel <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off\0Cascade 1 (nearest)\0Cascade 2\0Cascade 3\0Cascade 4\0Cascade 5\0Cascade 6 (needs CRCGI_CASCADES 6)\0";
    ui_label = "Show Single Cascade";
    ui_tooltip = "Shows ONE cascade on its own interval, with nothing merged in from the farther cascades (1 =\nnearest). Use it to tune Cascade Reach, the ray steps and the far-cascade accumulation.";
> = 0;

uniform int CascadeDebugMode <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Radiance (interval only)\0Hit Coverage (fraction of rays that hit/blocked)\0Cascade Probes\0";
    ui_label = "Cascade Debug Shows";
    ui_tooltip = "What the single-cascade view shows. Radiance: the light that cascade's rays picked up (times\nDebug Gain). Hit Coverage: the fraction of its rays that hit or were blocked (white =\neverything hit), which shows how much of the screen the cascade actually reaches.\nCascade Probes: where every probe of every cascade sits this frame, as dots over the dimmed\npicture (one colour per cascade, nearest first: white, cyan, green, yellow, magenta, blue;\nlarger dots for the coarser cascades). A ring instead of a dot is a probe that could not be\nplaced on a solid surface: orange = on a thin feature, red = on the sky or beyond Max GI\nDistance. With Show Single Cascade set, only that cascade is drawn. Works without Show\nSingle Cascade.";
> = 0;

// ============================================================================
// SECTION: Debug: Normals & Canvas
// The rebuilt normals and the off-screen canvas.
// ============================================================================

uniform int GBufferDebugView <
    ui_category = "Debug: Normals & Canvas"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Normals As Used (rebuilt from depth)\0Off-Screen Canvas (whole canvas, screen outlined)\0Off-Screen Light Only (GI from the canvas)\0";
    ui_label = "Normals / Canvas View";
    ui_tooltip = "Separate from Debug View.\nNormals As Used: the normals the effect rebuilds from depth, in its view space (x right, y\ndown, z away, times 0.5 plus 0.5).\nOff-Screen Canvas: the whole canvas scaled to the screen. The yellow frame is the visible\nscreen, outside it is the remembered border (blue = nothing remembered there yet).\nOff-Screen Light Only: the GI with every on-screen hit treated as a blocker without light\nand no sky, so only light found in the canvas border remains (times Debug Gain).";
> = 0;

// The view numbers the code tests: 3 normals, 7 canvas, 8 off-screen light only.
int GBView() { return (GBufferDebugView == 1) ? 3 : ((GBufferDebugView == 2) ? 7 : ((GBufferDebugView == 3) ? 8 : 0)); }

// ----------------------------------------------------------------------------
// Textures the add-on binds (its compute passes write them)
// ----------------------------------------------------------------------------
texture2D texDenOut : CRCGI_DEN_OUT;        // full resolution: rgb = GI, a = the Shadow's darkening factor
sampler2D sDenOut { Texture = texDenOut; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D texUIMask : CRCGI_UIMASK;         // full resolution: 1 where excluded UI was drawn
sampler2D sUIMask { Texture = texUIMask; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D texStatus : CRCGI_STATUS;         // 1 x 1: r = 1 once the add-on has run this effect's compute passes
sampler2D sStatus { Texture = texStatus; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D texTMState : CRCGI_TM;            // 1 x 1: the tonemapper conversion state (Convert Tonemapper)
sampler2D sTM { Texture = texTMState; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#if CRCGI_EDGE_AA
texture2D texEdges : CRCGI_EDGES;           // full resolution: rg = depth silhouettes (top, left)
sampler2D sEdges { Texture = texEdges; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#if CRCGI_TILE_EDGE_AA
texture2D texEdgeTiles : CRCGI_EDGE_TILES;
sampler2D sEdgeTiles { Texture = texEdgeTiles; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#endif
#endif

// ----------------------------------------------------------------------------
// Helpers of the composite
// ----------------------------------------------------------------------------

static const float3 LUMA         = float3(0.2126, 0.7152, 0.0722);

// The view numbers the code tests: 3 normals, 7 canvas, 8 off-screen light only.
int GBView() { return (GBufferDebugView == 1) ? 3 : ((GBufferDebugView == 2) ? 7 : ((GBufferDebugView == 3) ? 8 : 0)); }

// ----------------------------------------------------------------------------
// Modules. A module whose master slider is 0 is off: every pass that only it needs returns at once here (discard keeps the target as
// it was), and the compute add-on does not dispatch those passes at all (the same tests are the manifest's pass conditions). The
// geometry passes (motion, full-resolution geometry, Prep) run while the GI or the Shadow is on; with GI Intensity and Shadow Amount
// both 0 only the tonemapper conversion and the edge anti-aliasing are left. A debug view keeps everything running.
// ----------------------------------------------------------------------------
bool DebugActive()   { return DebugView != 0 || GBufferDebugView != 0 || CascadeDebugLevel > 0 || CascadeDebugMode == 2; }

bool GIOn()          { return Intensity != 0.0 || DebugActive(); }

bool ShadowOn()      { return ShadowAmount != 0.0; }

float GetLinearDepth(float2 uv)
{
    return ReShade::GetLinearizedDepth(uv);
}

float3 SRGBToLinear(float3 c) { return (c <= 0.04045) ? c / 12.92 : pow(abs((c + 0.055) / 1.055), 2.4); }

float3 LinearToSRGB(float3 c) { return (c <= 0.0031308) ? c * 12.92 : 1.055 * pow(abs(c), 1.0 / 2.4) - 0.055; }

static const float3x3 M709_TO_2020 = float3x3(0.6274039, 0.3292830, 0.0433131,
                                              0.0690973, 0.9195404, 0.0113623,
                                              0.0163914, 0.0880133, 0.8955953);

static const float3x3 M2020_TO_709 = float3x3( 1.660490989, -0.587641056, -0.072849934,
                                              -0.124550493,  1.132899890, -0.008349397,
                                              -0.018150689, -0.100578909,  1.118729598);

static const float AC2_M2 = 1.047103762;

static const float AC2_S2 = 0.919858254;

static const float AC2_T1 = 0.04;

static const float AC2_G  = 1.15;

float AC2_Scale(float Y)                       // display luminance (1.0 = 100 nits) for scene luminance Y
{
    float yy = max(Y, 0.0);
    float f = AC2_M2 * pow(yy / (yy + AC2_S2), AC2_G);
    return max(f * f / (f + AC2_T1), 0.0);
}

float AC2_ScaleInv(float h)                    // closed-form inverse of the tone scale
{
    h = max(h, 0.0);
    float f = 0.5 * (h + sqrt(h * (h + 4.0 * AC2_T1)));
    float q = min(pow(f / AC2_M2, 1.0 / AC2_G), 0.999999);
    return AC2_S2 * q / (1.0 - q);
}

float3 TonemapACES2(float3 x)
{
    x = max(x, 0.0);
    float Y = dot(x, LUMA);
    if (Y <= 1.0e-6)
        return float3(0, 0, 0);
    float g = AC2_Scale(Y);
    float3 c = x * (g / Y);
    float mx = max(c.r, max(c.g, c.b));
    float tt = (mx > 1.0) ? (mx - 1.0) / max(mx - g, 1.0e-5) : 0.0;
    return saturate(lerp(c, float3(g, g, g), saturate(tt)));
}

float3 InvTonemapACES2(float3 y)
{
    float Yd = max(dot(y, LUMA), 1.0e-6);
    return y * (AC2_ScaleInv(Yd) / Yd);
}

static const float3x3 AGX_709_TO_2020 = float3x3(0.6274, 0.3293, 0.0433,
                                                 0.0691, 0.9195, 0.0113,
                                                 0.0164, 0.0880, 0.8956);

static const float3x3 AGX_2020_TO_709 = float3x3( 1.6605, -0.5876, -0.0728,
                                                 -0.1246,  1.1329, -0.0083,
                                                 -0.0182, -0.1006,  1.1187);

static const float3x3 AGX_INSET  = float3x3(0.856627153315983,  0.0951212405381588, 0.0482516061458583,
                                            0.137318972929847,  0.761241990602591,  0.101439036467562,
                                            0.11189821299995,   0.0767994186031903, 0.811302368396859);

static const float3x3 AGX_OUTSET = float3x3( 1.1271005818144368,  -0.11060664309660323, -0.016493938717834573,
                                            -0.1413297634984383,   1.157823702216272,   -0.016493938717834257,
                                            -0.14132976349843826, -0.11060664309660294,  1.2519364065950405);

static const float3x3 AGX_INSET_INV  = float3x3( 1.197441077, -0.144261513, -0.053179564,
                                                -0.196474626,  1.354095131, -0.157620505,
                                                -0.146557417, -0.108284059,  1.254841476);

static const float3x3 AGX_OUTSET_INV = float3x3(0.899796956, 0.087199619, 0.013003425,
                                                0.111420989, 0.875575586, 0.013003425,
                                                0.111420989, 0.087199619, 0.801379392);

static const float3x3 AGX_INV_A = float3x3( 1.660512276, -0.587704679, -0.072866367,      // inverse of AGX_709_TO_2020
                                           -0.124563464,  1.132949121, -0.008272362,
                                           -0.018167504, -0.100559587,  1.118717035);

static const float3x3 AGX_INV_B = float3x3(0.62740944,  0.329260252, 0.043271894,        // inverse of AGX_2020_TO_709
                                           0.069124839, 0.919548614, 0.011320767,
                                           0.016423358, 0.088047848, 0.895616714);

static const float AGX_MIN_EV = -12.47393;

static const float AGX_MAX_EV = 4.026069;

float AgxSig(float x)                          // 6th order approximation of the AgX base contrast curve
{
    return x * (x * (x * (x * (x * (15.5 * x - 40.14) + 31.96) - 6.868) + 0.4298) + 0.1191) - 0.00232;
}

float AgxSigDeriv(float x)
{
    return x * (x * (x * (x * (93.0 * x - 200.7) + 127.84) - 20.604) + 0.8596) + 0.1191;
}

float AgxSigInv(float tv)                      // monotonic on 0..1: bisection, then two Newton steps
{
    tv = clamp(tv, -0.0023, 0.9985);
    float lo = 0.0;
    float hi = 1.0;
    [unroll]
    for (int i = 0; i < 10; i++)
    {
        float mid = 0.5 * (lo + hi);
        if (AgxSig(mid) < tv)
            lo = mid;
        else
            hi = mid;
    }
    float x = 0.5 * (lo + hi);
    x = x - (AgxSig(x) - tv) / max(AgxSigDeriv(x), 1.0e-3);
    x = x - (AgxSig(x) - tv) / max(AgxSigDeriv(x), 1.0e-3);
    return saturate(x);
}

float3 AgxApplyLook(float3 v, int look)             // on the AgX base-contrast signal, before the outset matrix
{
    if (look == 0)
        return v;
    float3 slope = (look == 1) ? float3(1.0, 1.0, 1.0) : float3(1.0, 0.9, 0.5);
    float power = (look == 1) ? 1.35 : 0.8;
    float sat = (look == 1) ? 1.4 : 1.3;
    v = pow(max(v * slope, 0.0), power);
    float l = dot(v, LUMA);
    return l + sat * (v - l);
}

float3 TonemapAgXP(float3 x, int look)
{
    float3 v = mul(AGX_709_TO_2020, max(x, 0.0));
    v = mul(AGX_INSET, v);
    v = log2(max(v, 1.0e-10));
    v = saturate((v - AGX_MIN_EV) / (AGX_MAX_EV - AGX_MIN_EV));
    v = float3(AgxSig(v.x), AgxSig(v.y), AgxSig(v.z));
    v = AgxApplyLook(v, look);
    v = mul(AGX_OUTSET, v);
    v = pow(max(v, 0.0), 2.2);
    return saturate(mul(AGX_2020_TO_709, v));
}

float3 InvTonemapAgX(float3 y)
{
    float3 v = mul(AGX_INV_B, y);
    v = pow(max(v, 0.0), 1.0 / 2.2);
    v = mul(AGX_OUTSET_INV, v);
    v = float3(AgxSigInv(v.x), AgxSigInv(v.y), AgxSigInv(v.z));
    v = exp2(v * (AGX_MAX_EV - AGX_MIN_EV) + AGX_MIN_EV);
    return max(mul(AGX_INV_A, mul(AGX_INSET_INV, v)), 0.0);
}

static const float GT7_PEAK = 2.5;

static const float GT7_MID  = 0.538;

static const float GT7_LIN  = 0.444;

static const float GT7_TOE  = 1.280;

static const float GT7_KA   =  2.963333333;

static const float GT7_KB   = -3.373351238;

static const float GT7_KC   = -0.539568345;

static const float GT7_TARGET_I = 0.602559155;     // ICtCp intensity of a grey at the peak

float GT7_Curve(float x)
{
    if (x < 0.0)
        return 0.0;
    if (x >= GT7_LIN * GT7_PEAK)
        return GT7_KA + GT7_KB * exp(x * GT7_KC);
    float wl = smoothstep(0.0, GT7_MID, x);
    return (1.0 - wl) * GT7_MID * pow(x / GT7_MID, GT7_TOE) + wl * x;
}

float GT7_CurveP(float x, float alpha, float lin, float toe)   // tunable version (output curve)
{
    float k = (lin - 1.0) / (alpha - 1.0);
    float kA = GT7_PEAK * lin + GT7_PEAK * k;
    float kB = -GT7_PEAK * k * exp(lin / k);
    float kC = -1.0 / (k * GT7_PEAK);
    if (x < 0.0)
        return 0.0;
    if (x >= lin * GT7_PEAK)
        return kA + kB * exp(x * kC);
    float wl = smoothstep(0.0, GT7_MID, x);
    return (1.0 - wl) * GT7_MID * pow(x / GT7_MID, toe) + wl * x;
}

float GT7_CurveInv(float c)
{
    c = min(c, 0.99 * GT7_PEAK);
    float linEnd = GT7_LIN * GT7_PEAK;
    if (c >= linEnd)
        return log((c - GT7_KA) / GT7_KB) / GT7_KC;
    float lo = 0.0;
    float hi = linEnd;
    [loop]
    for (int i = 0; i < 12; i++)
    {
        float mid = 0.5 * (lo + hi);
        if (GT7_Curve(mid) < c)
            lo = mid;
        else
            hi = mid;
    }
    return 0.5 * (lo + hi);
}

float GT7_PQEncode(float fb)                   // frame-buffer value (1.0 = 100 nits) -> PQ signal
{
    float y = max(fb, 0.0) * 0.01;
    float ym = pow(y, 0.1593017578125);
    return exp2(78.84375 * (log2(0.8359375 + 18.8515625 * ym) - log2(1.0 + 18.6875 * ym)));
}

float GT7_PQDecode(float n)                    // PQ signal -> frame-buffer value
{
    n = clamp(n, 0.0, 1.0);
    float np = pow(n, 1.0 / 78.84375);
    float l = max(np - 0.8359375, 0.0);
    l = l / (18.8515625 - 18.6875 * np);
    return pow(l, 1.0 / 0.1593017578125) * 100.0;
}

float3 GT7_RgbToICtCp(float3 rgb)              // linear Rec.2020 in
{
    float l = dot(rgb, float3(1688.0, 2146.0, 262.0)) / 4096.0;
    float m = dot(rgb, float3(683.0, 2951.0, 462.0)) / 4096.0;
    float s = dot(rgb, float3(99.0, 309.0, 3688.0)) / 4096.0;
    float lp = GT7_PQEncode(l);
    float mp = GT7_PQEncode(m);
    float sp = GT7_PQEncode(s);
    return float3((2048.0 * lp + 2048.0 * mp) / 4096.0,
                  (6610.0 * lp - 13613.0 * mp + 7003.0 * sp) / 4096.0,
                  (17933.0 * lp - 17390.0 * mp - 543.0 * sp) / 4096.0);
}

float3 GT7_ICtCpToRgb(float3 u)                // linear Rec.2020 out
{
    float l = u.x + 0.00860904 * u.y + 0.11103 * u.z;
    float m = u.x - 0.00860904 * u.y - 0.11103 * u.z;
    float s = u.x + 0.560031 * u.y - 0.320627 * u.z;
    float ll = GT7_PQDecode(l);
    float mm = GT7_PQDecode(m);
    float ss = GT7_PQDecode(s);
    return max(float3(3.43661 * ll - 2.50645 * mm + 0.0698454 * ss,
                     -0.79133 * ll + 1.9836 * mm - 0.192271 * ss,
                     -0.0259499 * ll - 0.0989137 * mm + 1.12486 * ss), 0.0);
}

float3 TonemapGT7P(float3 x, float alpha, float lin, float toe)
{
    float3 rgb = mul(M709_TO_2020, max(x, 0.0));
    float3 ucs = GT7_RgbToICtCp(rgb);
    float3 sk = float3(GT7_CurveP(rgb.r, alpha, lin, toe), GT7_CurveP(rgb.g, alpha, lin, toe), GT7_CurveP(rgb.b, alpha, lin, toe));
    float3 skU = GT7_RgbToICtCp(sk);
    float cs = 1.0 - smoothstep(0.98, 1.16, ucs.x / GT7_TARGET_I);
    float3 sc = GT7_ICtCpToRgb(float3(skU.x, ucs.y * cs, ucs.z * cs));
    float3 o = 0.4 * min(lerp(sk, sc, 0.6), GT7_PEAK);
    return saturate(mul(M2020_TO_709, o));
}

float3 InvTonemapGT7(float3 y)
{
    return float3(GT7_CurveInv(y.r / 0.4), GT7_CurveInv(y.g / 0.4), GT7_CurveInv(y.b / 0.4));
}

static const float HBL_A = 0.15;

static const float HBL_B = 0.50;

static const float HBL_C = 0.10;

static const float HBL_D = 0.20;

static const float HBL_E = 0.02;

static const float HBL_F = 0.30;

static const float HBL_WHITE_SCALE = 1.379064247;      // 1 / curve(11.2)

float HableInv(float y)
{
    y = min(y, 0.99);
    float tt = y / HBL_WHITE_SCALE + HBL_E / HBL_F;
    float qa = HBL_A * (tt - 1.0);
    float qb = HBL_B * (tt - HBL_C);
    float qc = HBL_D * (tt * HBL_F - HBL_E);
    float disc = max(qb * qb - 4.0 * qa * qc, 0.0);
    return max((-qb - sqrt(disc)) / (2.0 * min(qa, -1.0e-6)), 0.0) * 0.5;
}

static const float3x3 HILL_IN  = float3x3(0.59719, 0.35458, 0.04823,
                                          0.07600, 0.90834, 0.01566,
                                          0.02840, 0.13383, 0.83777);

static const float3x3 HILL_OUT = float3x3( 1.60475, -0.53108, -0.07367,
                                          -0.10208,  1.10813, -0.00605,
                                          -0.00327, -0.07276,  1.07602);

static const float3x3 HILL_IN_INV  = float3x3(1.764740972, -0.675777678, -0.088963294,
                                              -0.147027852, 1.160251512, -0.013223660,
                                              -0.036336830, -0.162436437, 1.198773267);

static const float3x3 HILL_OUT_INV = float3x3(0.643038249, 0.311186752, 0.045775457,
                                              0.059268690, 0.931436487, 0.009294916,
                                              0.005961901, 0.063929016, 0.930118384);

float3 TonemapHill(float3 x)
{
    float3 v = mul(HILL_IN, max(x, 0.0) / 0.6);
    v = (v * (v + 0.0245786) - 0.000090537) / (v * (0.983729 * v + 0.4329510) + 0.238081);
    return saturate(mul(HILL_OUT, v));
}

float HillRRTInv(float tv)                     // positive root of the per-channel rational fit
{
    tv = clamp(tv, 0.0, 0.99);
    float qa = 1.0 - 0.983729 * tv;
    float qb = 0.0245786 - 0.4329510 * tv;
    float qc = -(0.000090537 + 0.238081 * tv);
    return (-qb + sqrt(max(qb * qb - 4.0 * qa * qc, 0.0))) / (2.0 * qa);
}

float3 InvTonemapHill(float3 y)
{
    float3 tv = mul(HILL_OUT_INV, min(y, 0.99));
    float3 v = float3(HillRRTInv(tv.x), HillRRTInv(tv.y), HillRRTInv(tv.z));
    return max(mul(HILL_IN_INV, v), 0.0) * 0.6;
}

// --- Uchimura (Gran Turismo Sport), SDR: max brightness 1, no pedestal ---
// a = contrast, m = linear section start, l = linear section length, c = toe (black tightness).
float UchimuraCurve(float x, float a, float m, float l, float c)
{
    float l0 = (1.0 - m) * l / a;
    float S0 = m + l0;
    float S1 = m + a * l0;
    float CP = -a / (1.0 - S1);
    x = max(x, 0.0);
    float w0 = 1.0 - smoothstep(0.0, m, x);
    float w2 = (x >= S0) ? 1.0 : 0.0;
    float w1 = 1.0 - w0 - w2;
    float T = m * pow(max(x / m, 0.0), c);
    float L = m + a * (x - m);
    float S = 1.0 - (1.0 - S1) * exp(CP * (x - S0));
    return T * w0 + L * w1 + S * w2;
}

float3 TonemapUchimura(float3 x, float a, float m, float l, float c)
{
    return saturate(float3(UchimuraCurve(x.r, a, m, l, c), UchimuraCurve(x.g, a, m, l, c), UchimuraCurve(x.b, a, m, l, c)));
}

float UchimuraInv(float y)                     // published settings; the curve is monotonic: bisection in log space
{
    y = min(y, 0.99);
    float lo = log(1.0e-5);
    float hi = log(64.0);
    [loop]
    for (int i = 0; i < 20; i++)
    {
        float mid = 0.5 * (lo + hi);
        if (UchimuraCurve(exp(mid), 1.0, 0.22, 0.4, 1.33) < y)
            lo = mid;
        else
            hi = mid;
    }
    return exp(0.5 * (lo + hi));
}

// --- Hable with tunable shoulder (A), toe (D) and white point (W); B, C, E, F and the exposure bias stay fixed ---
float3 TonemapHableP(float3 x, float A, float D, float W)
{
    float3 v = max(x, 0.0) * 2.0;
    float3 c = (v * (A * v + HBL_C * HBL_B) + D * HBL_E) / (v * (A * v + HBL_B) + D * HBL_F) - HBL_E / HBL_F;
    float cw = (W * (A * W + HBL_C * HBL_B) + D * HBL_E) / (W * (A * W + HBL_B) + D * HBL_F) - HBL_E / HBL_F;
    return saturate(c / cw);
}

// Inverse of the per-channel curves (below 1; the top 1% is clamped so it stays finite).
float InvToneScalarSel(int mode, float c)
{
    c = min(c, 0.99);
    if (mode == 0)
        return c / (1.0 - c);
    if (mode == 1)                                                // positive root of the ACES fit
    {
        float A = 2.43 * c - 2.51, B = 0.59 * c - 0.03, C = 0.14 * c;
        return (-B - sqrt(B * B - 4.0 * A * C)) / (2.0 * A);
    }
    if (mode == 6)
        return HableInv(c);
    if (mode == 8)
        return UchimuraInv(c);
    return c;
}

float3 InvToneVecSel(int mode, float3 y)
{
    if (mode <= 2 || mode == 6 || mode == 8)
        return float3(InvToneScalarSel(mode, y.r), InvToneScalarSel(mode, y.g), InvToneScalarSel(mode, y.b));
    y = min(y, 0.99);
    if (mode == 3)
        return InvTonemapACES2(y);
    if (mode == 4)
        return InvTonemapAgX(y);
    if (mode == 7)
        return InvTonemapHill(y);
    return InvTonemapGT7(y);
}

// The OUTPUT curve with its tunables.
float3 TonemapOutCurve(float3 x)
{
    int m = OutputTonemap;
    if (m == 0)                                                   // extended Reinhard
        return saturate(x * (1.0 + x / (ReinhardWhite * ReinhardWhite)) / (1.0 + x));
    if (m == 1)
        return saturate(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14));
    if (m == 3)
        return TonemapACES2(x);
    if (m == 4)
        return TonemapAgXP(x, AgXLook);
    if (m == 5)
        return TonemapGT7P(x, GT7Shoulder, GT7LinearSection, GT7Toe);
    if (m == 6)
        return TonemapHableP(x, HableShoulder, HableToe, HableWhite);
    if (m == 7)
        return TonemapHill(x);
    if (m == 8)
        return TonemapUchimura(x, UchContrast, UchLinearStart, UchLinearLength, UchToe);
    return saturate(x);
}

// ----------------------------------------------------------------------------
// HDR & Color Range: the game's output signal <-> the work signal. The work signal is what the whole effect measures and composites in:
// sRGB-encoded light with paper white at 1.0 (above 1 in HDR). SDR: the image itself.
// ----------------------------------------------------------------------------
int OutputSignal()
{
    if (HDRInputMode != 0)
        return HDRInputMode;
    return (BUFFER_COLOR_SPACE == 2) ? 2 : ((BUFFER_COLOR_SPACE == 3) ? 3 : 1);
}

bool SignalIsHDR() { return OutputSignal() >= 2; }

float3 PQToNits(float3 n)
{
    const float m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
    float3 p = pow(saturate(n), 1.0 / m2);
    return 10000.0 * pow(max(p - c1, 0.0) / max(c2 - c3 * p, 1.0e-6), 1.0 / m1);
}

float3 NitsToPQ(float3 l)
{
    const float m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
    float3 y = pow(saturate(l / 10000.0), m1);
    return pow((c1 + c2 * y) / (1.0 + c3 * y), m2);
}

static const float3x3 BT2020_TO_709 = float3x3( 1.6605, -0.5876, -0.0728, -0.1246, 1.1329, -0.0083, -0.0182, -0.1006, 1.1187);

static const float3x3 BT709_TO_2020 = float3x3( 0.6274,  0.3293,  0.0433,  0.0691, 0.9195,  0.0114,  0.0164,  0.0880, 0.8956);

float3 InToWork(float3 c)
{
    int sig = OutputSignal();
    if (sig <= 1)
        return c;
    float3 lin = (sig == 2) ? c * (80.0 / HDRPaperWhite) : mul(BT2020_TO_709, PQToNits(c)) / HDRPaperWhite;
    return LinearToSRGB(max(lin, 0.0));
}

float3 WorkToOut(float3 w)
{
    int sig = OutputSignal();
    if (sig <= 1)
        return w;
    float3 lin = SRGBToLinear(max(w, 0.0)) * HDRPaperWhite;           // nits, Rec.709 primaries
    return (sig == 2) ? lin / 80.0 : NitsToPQ(max(mul(BT709_TO_2020, lin), 0.0));
}

// The picture the effect works on.
float3 BackBufferWork(float2 uv) { return InToWork(tex2Dlod(ReShade::BackBuffer, float4(uv, 0, 0)).rgb); }

// The brightest the composite may reach in the work signal (1 in SDR, the peak in HDR).
float WorkPeak() { return SignalIsHDR() ? LinearToSRGB(float3(HDRPeakNits / HDRPaperWhite, 0, 0)).x : 1.0; }

float3 ConvertTone(float3 c)
{
    float4 st = tex2Dlod(sTM, float4(0.5, 0.5, 0, 0));
    float3 lin = SRGBToLinear(saturate(c));
    float3 x = InvToneVecSel(GameTonemap, lin) * st.x;
    if (abs(OutputContrast - 1.0) > 1.0e-3)
        x = st.y * pow(max(x / st.y, 0.0), OutputContrast);
    float3 y = TonemapOutCurve(x);
    if (abs(OutputSaturation - 1.0) > 1.0e-3)
    {
        float l = dot(y, LUMA);
        y = max(lerp(float3(l, l, l), y, OutputSaturation), 0.0);
    }
    if (KeepClippedWhites)
    {
        float cw = smoothstep(0.93, 1.0, max(lin.r, max(lin.g, lin.b)));
        y = lerp(y, max(y, lin), cw * cw);
    }
    return LinearToSRGB(saturate(y));
}

float3 TMDitherApply(float3 c, float2 pixel)
{
    if (!ConvertTonemapper || TMDither <= 0.0 || SignalIsHDR())
        return c;
    float n1 = frac(52.9829189 * frac(dot(pixel, float2(0.06711056, 0.00583715))));
    float n2 = frac(52.9829189 * frac(dot(pixel + 19.19, float2(0.06711056, 0.00583715))));
    return c + (n1 + n2 - 1.0) * TMDither / 255.0;
}

#if CRCGI_EDGE_AA
// ----------------------------------------------------------------------------
// Edge anti-aliasing (morphological, in the manner of SMAA 1x). Silhouette edges come from depth (written by the geometry pass). After
// the composite, every pixel on or next to an edge finds the length of the edge line it belongs to (searched both ways along the edge,
// up to the quality's reach) and how the line turns at each end: they decide the shape of the real silhouette, a straight line through
// the staircase, and the area of the pixel that lies on the other side of that line is its blend weight (computed exactly from the two
// end distances and turns; SMAA reads it from a precomputed texture). The pixel then blends towards its neighbours by those weights,
// one bilinear read per axis. Only pixels at an edge search, so the cost follows the number of silhouette pixels.
// ----------------------------------------------------------------------------
bool EdgeAAOn() { return EdgeAA && DebugView == 0 && GBView() == 0; }
int EdgeAASteps() { return int(lerp(4.0, 24.0, EdgeAAQuality) + 0.5); }

// How many pixels the edge continues from this pixel in direction 'dir' (top edges: 'top' = true, left edges: false).
int EdgeRun(float2 uv, float2 dir, bool top, int steps)
{
    int d = 0;
    [loop]
    for (int i = 1; i <= 24; i++)
    {
        if (i > steps)
            break;
        float2 e = tex2Dlod(sEdges, float4(uv + dir * float(i) * ReShade::PixelSize, 0, 0)).rg;
        if ((top ? e.g : e.r) < 0.5)
            break;
        d = i;
    }
    return d;
}

// How the silhouette turns at one end of an edge line: +1 = towards the far side of the edge (above a top edge, left of a left edge),
// -1 = towards this pixel's side, 0 = it does not turn (or turns both ways, or the end was beyond the search).
float EdgeTurn(float own, float other, bool open)
{
    if (open)
        return 0.0;
    bool o = own > 0.5, f = other > 0.5;
    return (f && !o) ? 1.0 : ((o && !f) ? -1.0 : 0.0);
}

// Signed area, over this pixel's cell [-0.5, 0.5] along the edge, between the edge and the reconstructed silhouette: the line rises
// from 0 in the middle of the edge to half a pixel (times the turn) at each end that turns (MLAA's L, Z and U shapes). > 0: the line
// lies on the far side, which takes this pixel's colour by that much; < 0: this pixel takes the far side's colour.
float EdgeLineH(float x, float l0, float r0, float tl, float tr)
{
    float mid = 0.5 * (l0 + r0);
    return (x < mid) ? 0.5 * tl * (mid - x) / max(mid - l0, 1e-3) : 0.5 * tr * (x - mid) / max(r0 - mid, 1e-3);
}
float EdgeArea(int d1, int d2, float tl, float tr)
{
    float l0 = -float(d1) - 0.5, r0 = float(d2) + 0.5;
    float mid = 0.5 * (l0 + r0);
    float a0 = -0.5, a1 = 0.5;
    if (mid > a0 && mid < a1)       // the line bends inside this pixel: integrate both halves
        return 0.5 * (mid - a0) * (EdgeLineH(a0, l0, r0, tl, tr) + 0.0) + 0.5 * (a1 - mid) * (0.0 + EdgeLineH(a1, l0, r0, tl, tr));
    return 0.5 * (a1 - a0) * (EdgeLineH(a0, l0, r0, tl, tr) + EdgeLineH(a1, l0, r0, tl, tr));
}

// Signed blend area across the top edge of the pixel at uv (> 0: the pixel above takes from it, < 0: it takes from the pixel above).
// The edge is a horizontal line; its ends turn up or down where a left edge sits in the row above or in this row.
float EdgeTopArea(float2 uv, int steps)
{
    float2 px = ReShade::PixelSize;
    int d1 = EdgeRun(uv, float2(-1, 0), true, steps);
    int d2 = EdgeRun(uv, float2(1, 0), true, steps);
    float2 uL = uv + float2(-float(d1), 0) * px;
    float2 uR = uv + float2(float(d2 + 1), 0) * px;
    float tl = EdgeTurn(tex2Dlod(sEdges, float4(uL, 0, 0)).r, tex2Dlod(sEdges, float4(uL - float2(0, px.y), 0, 0)).r, d1 >= steps);
    float tr = EdgeTurn(tex2Dlod(sEdges, float4(uR, 0, 0)).r, tex2Dlod(sEdges, float4(uR - float2(0, px.y), 0, 0)).r, d2 >= steps);
    return EdgeArea(d1, d2, tl, tr);
}
// The same across the left edge (> 0: the pixel to the left takes from it). Its ends turn where a top edge sits in the column to the
// left or in this column.
float EdgeLeftArea(float2 uv, int steps)
{
    float2 px = ReShade::PixelSize;
    int d1 = EdgeRun(uv, float2(0, -1), false, steps);
    int d2 = EdgeRun(uv, float2(0, 1), false, steps);
    float2 uT = uv + float2(0, -float(d1)) * px;
    float2 uB = uv + float2(0, float(d2 + 1)) * px;
    float tl = EdgeTurn(tex2Dlod(sEdges, float4(uT, 0, 0)).g, tex2Dlod(sEdges, float4(uT - float2(px.x, 0), 0, 0)).g, d1 >= steps);
    float tr = EdgeTurn(tex2Dlod(sEdges, float4(uB, 0, 0)).g, tex2Dlod(sEdges, float4(uB - float2(px.x, 0), 0, 0)).g, d2 >= steps);
    return EdgeArea(d1, d2, tl, tr);
}

#if CRCGI_TILE_EDGE_AA
bool EdgeTileActive(uint2 tile)
{
    float2 dims = float2((BUFFER_WIDTH + 7) / 8, (BUFFER_HEIGHT + 7) / 8);
    return tex2Dlod(sEdgeTiles, float4((float2(tile) + 0.5) / dims, 0, 0)).r > 0.5;
}

bool EdgeBlendTileActive(uint2 pixel)
{
    uint2 tile = pixel >> 3u;
    if (EdgeTileActive(tile))
        return true;
    // The edges that give this pixel a weight can also be one pixel below or to the right.
    return ((pixel.x & 7u) == 7u && EdgeTileActive(tile + uint2(1, 0)))
        || ((pixel.y & 7u) == 7u && EdgeTileActive(tile + uint2(0, 1)));
}
#endif

// Neighbourhood blending, with the weights found here: across this pixel's own top and left edges, and across the top edge of the
// pixel below and the left edge of the pixel to the right (the weights those edges give this pixel). Three reads of the edge texture
// decide; only a pixel on or next to an edge searches, and a pixel with nothing to blend is discarded, so the composited picture stays
// as it is there. (One pass: the weights are not stored for a second pass, which saves a full-screen pass, its clear and its texture.)
float4 PS_EdgeAABlend(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
#if CRCGI_TILE_EDGE_AA
    if (!EdgeBlendTileActive(uint2(pos.xy)))
        discard;
#endif
    if (tex2Dlod(sUIMask, float4(uv, 0, 0)).r > 0.5)
        discard;                                   // excluded UI is never blended
    if (!EdgeAAOn())
        discard;
    float2 px = ReShade::PixelSize;
    float2 e = tex2Dlod(sEdges, float4(uv, 0, 0)).rg;
    float eB = tex2Dlod(sEdges, float4(uv + float2(0, px.y), 0, 0)).g;
    float eR = tex2Dlod(sEdges, float4(uv + float2(px.x, 0), 0, 0)).r;
    if (max(max(e.r, e.g), max(eB, eR)) < 0.5)
        discard;
    int steps = EdgeAASteps();
    float aT = (e.g > 0.5) ? EdgeTopArea(uv, steps) : 0.0;
    float aL = (e.r > 0.5) ? EdgeLeftArea(uv, steps) : 0.0;
    float aB = (eB > 0.5) ? EdgeTopArea(uv + float2(0, px.y), steps) : 0.0;
    float aR = (eR > 0.5) ? EdgeLeftArea(uv + float2(px.x, 0), steps) : 0.0;
    float ov = max(aB, 0.0) - max(-aT, 0.0);   // vertical: towards the pixel below (> 0) or above (< 0)
    float oh = max(aR, 0.0) - max(-aL, 0.0);   // horizontal: towards the pixel to the right (> 0) or left (< 0)
    if (abs(ov) + abs(oh) < 1.0e-3)
        discard;
    float4 sum = float4(0, 0, 0, 0);
    float ws = 0.0;
    if (abs(ov) > 1.0e-3)
    {
        sum += tex2Dlod(ReShade::BackBuffer, float4(uv + float2(0, ov * px.y), 0, 0)) * abs(ov);
        ws += abs(ov);
    }
    if (abs(oh) > 1.0e-3)
    {
        sum += tex2Dlod(ReShade::BackBuffer, float4(uv + float2(oh * px.x, 0), 0, 0)) * abs(oh);
        ws += abs(oh);
    }
    return sum / ws;
}
#endif

// ----------------------------------------------------------------------------
// Composite. The add-on's kernels computed the GI and the Shadow for every pixel (CRCGI_DEN_OUT: rgb = GI, a = the Shadow's
// darkening factor) and the debug views (the same output); this blends it into the picture. Excluded UI
// (CRCGI_UIMASK) is left as it is. Until the add-on has run (CRCGI_STATUS) the picture passes through unchanged.
// ----------------------------------------------------------------------------
float4 PS_Composite(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    float _keep = 0.0 * (float(FieldOfView) + float(AutoFOV) + float(AutoFOVResponse) + float(AutoFOVStrictness)
                       + float(FogDimsLighting) + float(DarkAreaBoost) + float(DarkAreaThreshold) + float(HDRPickupBoost)
                       + float(HDRPickupRange) + float(MatchMidGrey) + float(PickupAfterConversion) + float(InputExposure)
                       + float(OutputExposure) + float(Multibounce) + float(MultibounceAmount) + float(MultibounceFromCascade)
                       + float(MultibounceAlbedo) + float(MultibounceSpread) + float(MultibounceSurfaceMatch) + float(BounceContrast)
                       + float(BouncePivot) + float(BounceMaxGain) + float(SaturationBoost) + float(BlueFilter)
                       + float(BlueFilterHue) + float(BlueFilterWidth) + float(RedFilter) + float(RedFilterHue)
                       + float(RedFilterWidth) + float(GreenFilter) + float(GreenFilterHue) + float(GreenFilterWidth)
                       + float(GITemperature) + float(AlbedoResponse) + float(ProcessSkyColor) + float(SkyColorSource)
                       + SkyCustomColor.x + float(SkyBlend) + float(SkySaturation) + float(SkyColorInfluence)
                       + float(SkyOcclusionContrast) + float(SkyVisibilityNorm) + float(SkyDirLow) + float(SkyDirHigh)
                       + float(SkyEdgeFade) + float(SkyMapOn) + float(SkyMapBrightness) + float(ScreenEdgeExtend)
                       + float(OffscreenCanvas) + float(CanvasStrength) + float(CanvasPersistence) + float(CanvasSpeedFade)
                       + float(CanvasShadow) + float(GIDistanceCutoff) + float(GIDistanceFadeWidth) + float(ShadowDistanceCutoff)
                       + float(ShadowDistanceFadeWidth) + float(ProximityCameraDistanceInfluence) + float(HitDistanceFalloff) + float(ContactRangeTexels)
                       + float(ContactFarTexels) + float(ContactBiasTexels) + float(ShadowMethod) + float(BitmaskSlices)
                       + float(BitmaskSteps) + float(BitmaskRadiusTexels) + float(BitmaskStepPower) + float(BitmaskThickness)
                       + float(ShadowPenumbra) + float(TemporalOn) + float(TemporalFrames) + float(TemporalLightGuard)
                       + float(TemporalDepthGuard) + float(MotionRejection) + float(TemporalJitter) + float(FarAccumStart)
                       + float(FarAccumGrowth) + float(FarJitter) + float(DenoiseIterations) + float(DenoiseBlurStrength)
                       + float(DenoiseStep) + float(DenoiseVarianceGuide) + float(DenoiseDepthScale) + float(DenoiseDepthMode)
                       + float(DenoiseDepthSharpness) + float(DenoiseNormalPower) + float(UpsampleMode) + float(UpsampleDepthSharpness)
                       + float(UpsampleNormalPower) + float(ShadowTemporalFrames) + float(ShadowBlur) + float(ShadowVarianceGuide)
                       + float(ShadowDetailDistance) + float(ShadowDepthSharpness) + float(PreFilterGamma) + float(PickupBlurTexels)
                       + float(SurfaceBounceThreshold) + float(EmitterThreshold) + float(EmitterSensitivity) + float(EmitterBoost)
                       + float(MaxSampleLuminance) + float(DarkSurfacesBlock) + float(RelitBias) + float(RelitReflectance)
                       + float(RelitDetail) + float(RelitDetailRadius) + float(RelitKeepBright) + float(RaysPerCell)
                       + float(StepsNear) + float(StepsFar) + float(CascadeReach) + float(ReachStartCascade)
                       + float(CascadeOverlap) + float(AdaptiveRays) + float(StartJitterAmount) + float(ConeFootprint)
                       + float(MaxConeMip) + float(GatherSmoothing) + float(BilinearDirectionMerge) + float(ProbeDepthSharpness)
                       + float(ProbeWeightMode) + float(ProbeNormalPower) + float(MergeSharpnessFalloff) + float(MergeHorizon)
                       + float(MergeEnergyCarry) + float(EnergyCarryStart) + float(MergeVisibility) + float(MergeVisibilityTolerance)
                       + float(DepthSeparationLimit) + float(DepthSeparationSoftness) + float(ForegroundBleedBlock) + float(DepthSeparationFarRelax)
                       + float(DepthTolScaling) + float(DepthTolReference) + float(SilhouetteSearchSteps) + float(SilhouetteDepthGap)
                       + float(ThinObjectScale) + float(ObjectThickness) + float(HitFrontTolerance) + float(HitThicknessCap)
                       + float(FacingCheckIntensity) + float(FacingCheckSlope) + float(FacingCheckBias) + float(RayDepthModel)
                       + float(PerspectiveLift) + float(RayDepthSlope) + float(RayDepthDriftLimit) + float(SilhouetteAngle)
                       + float(SmoothNormals) + float(NormalSmoothTexels) + float(NormalSmoothEdgeStop) + float(DebugGain));
    float4 bb = tex2Dlod(ReShade::BackBuffer, float4(uv, 0, 0));
    if (tex2Dlod(sStatus, float4(0.5, 0.5, 0, 0)).r < 0.5 || tex2Dlod(sUIMask, float4(uv, 0, 0)).r > 0.5)
        return bb + _keep;
    if (DebugView > 0 || GBufferDebugView > 0 || CascadeDebugLevel > 0 || CascadeDebugMode == 2)
        return float4(tex2Dlod(sDenOut, float4(uv, 0, 0)).rgb, 1.0) + _keep;

    float3 raw = BackBufferWork(uv);
    float3 original = raw;
    if (ConvertTonemapper && !SignalIsHDR())
        original = ConvertTone(raw);
    float centerDepth = GetLinearDepth(uv);
    // A module that is off was not computed (its passes were not dispatched): its part of CRCGI_DEN_OUT is stale.
    float4 den = (GIOn() || ShadowOn()) ? tex2Dlod(sDenOut, float4(uv, 0, 0)) : float4(0, 0, 0, 1);
    float3 gi = GIOn() ? den.rgb : float3(0, 0, 0);
    float contactF = ShadowOn() ? den.a : 1.0;

    if (centerDepth >= SkyDepthThreshold)   // sky: no GI
        return _keep + float4(WorkToOut(TMDitherApply(original, pos.xy)), 1.0);

    float3 added = gi * Intensity;

    // The Shadow on the game's own image (Shadow Amount above 0 only): the base is darkened by the clamped factor at 65% strength and
    // the GI is added on top of the darkened base. At 0 or below the base is left exactly as it is.
    float3 base = original;
    if (ShadowAmount > 0.0)
        base *= lerp(1.0, saturate(contactF), 0.65);

    // Added light, soft-limited against the headroom left above the pixel so very bright GI
    // approaches white smoothly instead of clipping. Only the GI term is compressed.
    float3 posPart = max(added, 0.0);
    float3 negPart = min(added, 0.0);
    float3 headroom = max(WorkPeak() - base, HeadroomFloor);
    float3 compressed = headroom * (1.0 - exp(-posPart / headroom));
    added = lerp(posPart, compressed, GIHeadroomRolloff) + negPart;

    return _keep + float4(WorkToOut(TMDitherApply(base + added, pos.xy)), 1.0);
}

technique CRCGI_v3 <
    ui_label = "CRCGI v3 (compute)";
    ui_tooltip = "Compensated Radiance Cascade Global Illumination, computed by the CRCGI Compute Offload add-on (DirectX 11, DirectX 12,\n"
                 "Vulkan). This effect holds the settings and blends the result into the picture.";
    // the definitions the effect compiled with, checked by the add-on against its kernels (a difference stops the add-on)
    def_CRCGI_RESOLUTION_DIVISOR              = CRCGI_RESOLUTION_DIVISOR;
    def_CRCGI_BASE_TILE                       = CRCGI_BASE_TILE;
    def_CRCGI_CASCADES                        = CRCGI_CASCADES;
    def_CRCGI_CANVAS_MARGIN                   = CRCGI_CANVAS_MARGIN;
    def_CRCGI_SECONDARY_DIVISOR               = CRCGI_SECONDARY_DIVISOR;
    def_CRCGI_CONTACT_DIVISOR                 = CRCGI_CONTACT_DIVISOR;
    def_CRCGI_SHADOW_DENOISER                 = CRCGI_SHADOW_DENOISER;
    def_CRCGI_CONTACT_BLUR_STEP               = CRCGI_CONTACT_BLUR_STEP;
    def_CRCGI_ADVANCED_SETTINGS               = CRCGI_ADVANCED_SETTINGS;
    def_CRCGI_EXPERT_MODE                     = CRCGI_EXPERT_MODE;
    def_CRCGI_TILE_GEOFULL                    = CRCGI_TILE_GEOFULL;
    def_CRCGI_FUSE_PYRAMID                    = CRCGI_FUSE_PYRAMID;
    def_CRCGI_FUSE_PROBE0                     = CRCGI_FUSE_PROBE0;
    def_CRCGI_FUSE_SKY                        = CRCGI_FUSE_SKY;
    def_CRCGI_SHARE_PROBE_DATA                = CRCGI_SHARE_PROBE_DATA;
    def_CRCGI_TILE_FLOW                       = CRCGI_TILE_FLOW;
    def_CRCGI_TILE_ATROUS                     = CRCGI_TILE_ATROUS;
    def_CRCGI_PARALLEL_TM                     = CRCGI_PARALLEL_TM;
    def_CRCGI_PACK_CASCADES                   = CRCGI_PACK_CASCADES;
    def_CRCGI_TILE_EDGE_AA                    = CRCGI_TILE_EDGE_AA;
    def_CRCGI_CONTACT_HIZ                     = CRCGI_CONTACT_HIZ;
    def_CRCGI_ROW_GROUPS                      = CRCGI_ROW_GROUPS;
    def_CRCGI_EDGE_AA                         = CRCGI_EDGE_AA;
    def_RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN    = RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN;
    def_RESHADE_DEPTH_INPUT_IS_REVERSED       = RESHADE_DEPTH_INPUT_IS_REVERSED;
    def_RESHADE_DEPTH_INPUT_IS_MIRRORED       = RESHADE_DEPTH_INPUT_IS_MIRRORED;
    def_RESHADE_DEPTH_INPUT_IS_LOGARITHMIC    = RESHADE_DEPTH_INPUT_IS_LOGARITHMIC;
    def_RESHADE_DEPTH_MULTIPLIER              = RESHADE_DEPTH_MULTIPLIER;
    def_RESHADE_DEPTH_LINEARIZATION_FAR_PLANE = RESHADE_DEPTH_LINEARIZATION_FAR_PLANE;
    def_RESHADE_DEPTH_INPUT_Y_SCALE           = RESHADE_DEPTH_INPUT_Y_SCALE;
    def_RESHADE_DEPTH_INPUT_X_SCALE           = RESHADE_DEPTH_INPUT_X_SCALE;
    def_RESHADE_DEPTH_INPUT_Y_OFFSET          = RESHADE_DEPTH_INPUT_Y_OFFSET;
    def_RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET    = RESHADE_DEPTH_INPUT_Y_PIXEL_OFFSET;
    def_RESHADE_DEPTH_INPUT_X_OFFSET          = RESHADE_DEPTH_INPUT_X_OFFSET;
    def_RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET    = RESHADE_DEPTH_INPUT_X_PIXEL_OFFSET;
>
{
    pass Composite     { VertexShader = PostProcessVS; PixelShader = PS_Composite; }
#if CRCGI_EDGE_AA
    pass EdgeAABlend   { VertexShader = PostProcessVS; PixelShader = PS_EdgeAABlend; }   // last: after everything is composited
#endif
}

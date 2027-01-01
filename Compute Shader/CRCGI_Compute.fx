#ifndef CRCGI_ADDON_COMPUTE
    #error "This CRCGI_Compute.fx is the compute build: it needs the CRCGI v5.0 Compute Offload add-on (DirectX 11, DirectX 12, Vulkan or OpenGL 4.3+; DirectX 8, 9 and 10 games through DXVK). Without the add-on use the pixel-shader build, CRCGI_Pixel.fx."
#endif

#include "ReShade.fxh"

// ----------------------------------------------------------------------------
// Preprocessor tunables (ReShade's "Preprocessor definitions"). The add-on reads them on every reload, recompiles its kernels
// and resizes its textures to match.
// ----------------------------------------------------------------------------

#ifndef CRCGI_RESOLUTION_DIVISOR
    #define CRCGI_RESOLUTION_DIVISOR 4   // effect resolution (GI, cascades, denoise): 1 = full, 2 = half, 4 = quarter (default); powers of two
#endif
#ifndef CRCGI_PROBE_DENSITY
    #define CRCGI_PROBE_DENSITY 100      // cascade probes per screen area, in percent: 100 (default), 125, 150 or 200, at any effect resolution
#endif
#ifndef CRCGI_CASCADES
    #define CRCGI_CASCADES 6             // 4 to 8 cascades, 6 by default. Each extra cascade adds a farther range (more rays, more memory)
#endif
#ifndef CRCGI_CANVAS_MARGIN
    #define CRCGI_CANVAS_MARGIN 50       // off-screen canvas border on each side, in percent of the screen (0 = no canvas, 50 = default)
#endif

#ifndef CRCGI_SECONDARY_DIVISOR
    #define CRCGI_SECONDARY_DIVISOR 2    // multibounce map: 0 = the exact per-hit multibounce read (no map); 1, 2 (default, half), 4 = a map
                                          // rendered at the effect resolution divided by this value
#endif

#ifndef CRCGI_OCCLUSION_DIVISOR
    #define CRCGI_OCCLUSION_DIVISOR 2      // the Occlusion's bitmask pass, of the screen: 2 (default) = half resolution, 1 = full, 4 = quarter;
                                          // 0 = the effect resolution (follows CRCGI_RESOLUTION_DIVISOR)
#endif
#ifndef CRCGI_OCCLUSION_BLUR_STEP
    #define CRCGI_OCCLUSION_BLUR_STEP 2    // nominal spacing in screen pixels, at least one occlusion texel
#endif
#ifndef CRCGI_ADVANCED_SETTINGS
    #define CRCGI_ADVANCED_SETTINGS 0   // 1 = also show the settings tagged (ADV); 0 (default) = hide them (their values still apply)
#endif
#ifndef CRCGI_EXPERT_MODE
    #define CRCGI_EXPERT_MODE 0         // 1 = show every setting, also those tagged (EXPERT): the calibration of the pipeline itself
#endif

// Optimization switches (the add-on's Optimization Helper tab sets them; each one is independent, and 0 runs the baseline code).
// Default optimizations, on by default:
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
#ifndef CRCGI_PACK_CASCADES
    #define CRCGI_PACK_CASCADES 1        // cascade textures sized per level (less padding, less memory); compute add-on only
#endif
#ifndef CRCGI_TILE_EDGE_AA
    #define CRCGI_TILE_EDGE_AA 1         // the edge blend skips 8 x 8 tiles without silhouettes (always on: same picture, less work)
#endif
// Optional, off by default:
#ifndef CRCGI_SHARE_PROBE_DATA
    #define CRCGI_SHARE_PROBE_DATA 0     // cascade probe and parent frames shared in group-shared memory
#endif
#ifndef CRCGI_TILE_FLOW
    #define CRCGI_TILE_FLOW 0            // motion search reads its luminance and depth from group-shared tiles
#endif
#ifndef CRCGI_TILE_ATROUS
    #define CRCGI_TILE_ATROUS 0          // the first two GI denoise passes read from group-shared tiles
#endif
#ifndef CRCGI_ROW_GROUPS
    #define CRCGI_ROW_GROUPS 0           // the full-resolution and contact passes run 16 x 4 thread groups instead of 8 x 8
#endif
#ifndef CRCGI_FP16
    #define CRCGI_FP16 0                 // 1 = the compute kernels keep colour and light sums in 16-bit floats where the GPU supports it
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
// Set once per game: field of view and sky, and how strong the GI is and how it is added to the image.
// ============================================================================

uniform float FieldOfView <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 30.0; ui_max = 150.0;
    ui_label = "Vertical Field of View";
    ui_tooltip = "The game's VERTICAL field of view in degrees (convert it if the game only shows a horizontal\none). Positions, normals and the paths rays take are rebuilt from depth with it.\nCheck it in Shader View > Normals: a flat wall must be one even colour. Speckled or striped\nnormals mean the value is wrong.";
> = 60.0;

uniform int AutoFOV <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off (use the slider)\0Estimate from camera turns\0";
    ui_label = "Automatic Field of View";
    ui_tooltip = "Measures the field of view from how the picture moves while the camera turns: a turn moves\nthe screen's edges further than its middle, by an amount that depends only on the field of\nview.\nIt starts from Vertical Field of View and follows zooms and FOV changes while the camera\nturns.\nWhile the camera stands still or only moves sideways, and after a camera cut, it keeps the\nlast value it measured. Moving the Vertical Field of View slider starts it again from the\nslider.\nSee Shader View > Field of View Estimate.";
> = 1;

uniform float AutoFOVResponse <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Automatic FOV Response (ADV)";
    ui_tooltip = "How quickly the automatic field of view follows a change (a zoom, aiming down sights).\nHigher = follows within fewer frames of turning, but more of each measurement's noise shows.\n0 = it no longer changes once it has settled.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.8;

uniform float AutoFOVStrictness <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Automatic FOV Strictness (ADV)";
    ui_tooltip = "Which measurements are used at all: one whose own uncertainty is larger than 50 % of the\nvalue (at 0) down to 5 % (at 1) is ignored.\nRaise it if the estimate jumps while things move on screen; lower it if it never moves.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float SkyDepthThreshold <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.0; ui_step = 0.0001;
    ui_label = "Sky Rejection Depth";
    ui_tooltip = "Linear depth (0 = camera, 1 = far plane) where the sky starts. Pixels at or beyond it get no\nGI, give no bounce, and rays pass through them.\nCheck it in Shader View > Linear Depth: the sky must be clearly separate from the terrain.\nToo low: far terrain is treated as sky and gets no GI. Too high (or the game's depth never\nreaches 1): the sky edge gets lit.\nGames spread depth very differently. With a long draw distance (racing, flight) the horizon\ncan sit at 0.99 or more, so set this just above it (Ctrl+click the slider to type a value\nsuch as 0.9995).";
> = 1.0;

uniform float Intensity <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 8.0;
    ui_label = "GI Intensity";
    ui_tooltip = "Master level of the GI that is added to the image. At 0 no indirect light is added.\nOcclusion can still run. Raise it to add bounce light. Debug views can force GI passes.\nDebug View > GI Only shows the light by itself (it ignores this slider and uses Debug Gain),\nso you can judge the light before you add it.\nEvery other slider shapes the light, this one scales the result: set it last.";
> = 1.0;

uniform float FogDimsLighting <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Layer attenuation (ADV)";
    ui_tooltip = "Compute only. Controls how much estimated layer opacity reduces lighting in imported\ntranslucent capture profiles. Ordinary exclusions preserve changed pixels directly.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform bool FogVeilFallback <
    ui_category = "Setup"; ui_category_closed = false;
    ui_label = "Estimate fog without a profile (ADV)";
    ui_tooltip = "Compute only. Where no fog capture profile is loaded, takes places with much depth variation\nand little contrast for fog or haze and dims their lighting by Layer attenuation. Untick if\nclear, plain surfaces in the distance lose light.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float DarkSurfacesBlock <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.01;
    ui_label = "Dark Surface Light Absorption";
    ui_tooltip = "How much light dark surfaces soak up instead of passing on: the darker a surface, the\nthicker its hit band, so rays that pass behind a dark object (armour, rock faces, shadowed\nbark) are blocked by it instead of picking up the bright light behind it. Dark objects then\ndarken their surroundings. 0 = off, higher = stronger.\nWhat counts as dark is set by Surface Bounce Threshold. The thicker band is still limited by\nMax Hit Thickness.";
> = 0.3;

uniform float DarkAreaBoost <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Dark Area Boost (ADV)";
    ui_tooltip = "Extra GI on surfaces that are dark compared to the rest of the screen (shadows, interiors).\n0 = off. Raising it lifts dark areas; too much turns shadows into flat grey.\nWhat counts as dark is set by Dark Area Threshold, which does nothing while this is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float DarkAreaThreshold <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Dark Area Threshold (ADV)";
    ui_tooltip = "What counts as dark for Dark Area Boost, relative to the average brightness of the screen\n(measured every frame, so it follows day and night without retuning).\nLower = only the darkest surfaces get the boost. Higher = more of the screen counts as dark.\nDoes nothing while Dark Area Boost is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float GIHeadroomRolloff <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Highlight Rolloff (added light only) (ADV)";
    ui_tooltip = "Eases the added GI toward white instead of letting it clip in bright areas (the game's own\nimage is never changed). 0 = plain add, 1 = full easing. In HDR the ceiling is HDR Peak\nBrightness.\nIt limits a plain sum, so it only acts while Added Light Response (HDR & Color Range) is\nbelow 1, and fades out toward it. Rolloff Minimum Headroom sets the least room it assumes.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float HeadroomFloor <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.001; ui_max = 0.2;
    ui_label = "Rolloff Minimum Headroom (ADV)";
    ui_tooltip = "The least room Highlight Rolloff assumes above a pixel, so pixels that are already bright\nstill receive a little GI. Raise it if highlights look flat, lower it to protect them more.\nAdded Light Response uses it too.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.16;

// ============================================================================
// SECTION: Tonemapper Conversion
// Optional: undo the game's tonemapper and apply another (SDR).
// ============================================================================

uniform bool ConvertTonemapper <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_label = "Convert Tonemapper (ADV)";
    ui_tooltip = "Undoes the Input Tonemapper on the game's image, applies the Output Tonemapper instead, then\nadds the GI on top. SDR only (ignored in HDR). Off = the GI is added to the untouched image.\nTurn it on only if you want a different curve. If the picture changes while Output\nTonemapper equals Input Tonemapper, the input curve is wrong.\nWhile it is off, everything else in this section does nothing, except that the Input\nTonemapper still shapes HDR Light Pickup.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = false;

uniform int GameTonemap <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Reinhard\0ACES filmic (modern games)\0None (plain SDR)\0ACES 2.0 (modern games)\0AgX\0Gran Turismo 7\0Uncharted 2 / Hable filmic\0ACES (Hill fit, many games)\0Uchimura (Gran Turismo Sport)\0";
    ui_label = "Input Tonemapper (the game's) (ADV)";
    ui_tooltip = "The curve the game used to turn its light into the image, undone first. Nothing is detected,\npick the one that matches the game: ACES filmic or ACES 2.0 for most modern games, AgX for\ngames using that transform, Uncharted 2 / Hable for many last-generation games, ACES (Hill\nfit) for engines that use that fit, Uchimura for Gran Turismo Sport.\nUsed by Convert Tonemapper and by HDR Light Pickup. This curve always uses its published\nsettings, only the Output Tonemapper has tunables. ACES 2.0 uses simplified colour handling\nand the Gran Turismo 7 inverse is approximate for saturated colours.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform int OutputTonemap <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Reinhard\0ACES filmic (modern games)\0None (plain SDR)\0ACES 2.0 (modern games)\0AgX\0Gran Turismo 7\0Uncharted 2 / Hable filmic\0ACES (Hill fit, many games)\0Uchimura (Gran Turismo Sport)\0";
    ui_label = "Output Tonemapper (ADV)";
    ui_tooltip = "The curve applied once the Input Tonemapper is undone. To compare matching curves,\nneutralize exposure, contrast, saturation and dither first. Clipping and approximate\ninverses can still alter colors. Only used while Convert Tonemapper is on.\nThe tunables below this one only act on the curve picked here.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform bool MatchMidGrey <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_label = "Match Mid-Grey (ADV)";
    ui_tooltip = "Tonemappers put mid grey at very different brightness. On: the light is scaled so mid grey\nlands where the Input Tonemapper put it, and only the contrast, highlight roll-off and\ncolour of the new curve change. Off: the curve is applied as it is and the overall\nbrightness shifts with it. Only used while Convert Tonemapper is on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform bool KeepClippedWhites <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_label = "Keep Clipped Whites (ADV)";
    ui_tooltip = "Pixels that are white in the game's image stay at least that white after the conversion.\nSome curves (AgX, ACES 2.0) do not reach white from the light level the inverse gives a\nclipped pixel, which would leave clipped highlights slightly grey. Only used while Convert\nTonemapper is on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform bool PickupAfterConversion <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_label = "Light Rays Pick Up After Conversion (ADV)";
    ui_tooltip = "Rays pick up the image after the tonemapper conversion (on) or the game's original image\n(off). Does nothing while Convert Tonemapper is off or in HDR. On costs one conversion per\neffect texel.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float TMDither <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Output Dither (levels) (ADV)";
    ui_tooltip = "Noise of this many 8-bit levels added to the final colour while Convert Tonemapper is on.\nUndoing and re-applying a curve stretches dark gradients, which shows as banding. Raise it\nif you see banding in dark gradients, too high shows as fine noise. 0 = off.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float InputExposure <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -3.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Input Exposure (EV) (ADV)";
    ui_tooltip = "How many stops brighter than standard the game fed light into its curve. It only moves where\nmid grey sits on the Input Tonemapper, which shifts where the new curve's highlight roll-off\nstarts relative to mid grey. Only matters with Match Mid-Grey on. 0 = standard, leave it\nunless mid grey looks wrong.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float OutputExposure <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -3.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Output Exposure (EV) (ADV)";
    ui_tooltip = "Stops added to the scene light before the Output Tonemapper, on top of Match Mid-Grey. A\ntaste control for the overall brightness of the converted image. Only used while Convert\nTonemapper is on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float OutputContrast <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Output Contrast (ADV)";
    ui_tooltip = "Contrast around mid grey before the Output Tonemapper: above 1 darks get darker and brights\nbrighter, below 1 the opposite. Mid grey stays where it is. 1 = off. Only used while Convert\nTonemapper is on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float OutputSaturation <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Output Saturation (ADV)";
    ui_tooltip = "Colour saturation after the Output Tonemapper, around each pixel's own luminance. 1 = off, 0\n= grey. Only used while Convert Tonemapper is on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float ReinhardWhite <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 100.0; ui_step = 0.5;
    ui_label = "Reinhard: White Point (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Reinhard. The scene light that maps to white. Lower\n= highlights clip sooner and look punchier, 100 = plain Reinhard.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 100.0;

uniform float HableShoulder <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.03; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Hable: Shoulder Strength (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. Higher = a harder, earlier\nhighlight roll-off.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform float HableToe <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Hable: Toe Strength (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. Higher = darker, more crushed\nshadows.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.2;

uniform float HableWhite <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3.0; ui_max = 20.0; ui_step = 0.1;
    ui_label = "Hable: White Point (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uncharted 2 / Hable. The scene light that maps to\nwhite.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 11.2;

uniform float GT7Shoulder <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.6; ui_step = 0.005;
    ui_label = "Gran Turismo 7: Shoulder (alpha) (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. How softly the highlights roll off\n(higher = a harder shoulder).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

uniform float GT7LinearSection <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.2; ui_max = 0.7; ui_step = 0.005;
    ui_label = "Gran Turismo 7: Linear Section (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. Where the straight part ends and\nthe shoulder starts, as a fraction of the peak. Higher = more of the picture stays linear.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.44;

uniform float GT7Toe <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.8; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Gran Turismo 7: Toe Strength (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Gran Turismo 7. How much the shadows are pushed\ndown (1 = none).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.28;

uniform float UchContrast <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Uchimura: Contrast (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Slope of the straight part of the curve.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float UchLinearStart <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 0.5; ui_step = 0.005;
    ui_label = "Uchimura: Linear Section Start (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Where the toe ends and the straight part\nbegins.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.22;

uniform float UchLinearLength <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 0.8; ui_step = 0.005;
    ui_label = "Uchimura: Linear Section Length (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. How long the straight part is before the\nshoulder.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float UchToe <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Uchimura: Toe (black tightness) (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is Uchimura. Higher = darker, tighter shadows.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.33;

uniform int AgXLook <
    ui_category = "Tonemapper Conversion (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Base\0Punchy\0Golden\0";
    ui_label = "AgX: Look (ADV)";
    ui_tooltip = "Only used while the Output Tonemapper is AgX. Base is the plain curve, Punchy adds contrast\nand saturation, Golden adds a warm tint.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0;

// ============================================================================
// SECTION: HDR & Color Range
// What the game outputs (SDR / HDR) and how much brightness range the light pickup keeps.
// ============================================================================

uniform int HDRInputMode <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Auto (from the game's output format)\0SDR (sRGB)\0HDR scRGB (linear, 1.0 = 80 nits)\0HDR10 (PQ / ST 2084)\0";
    ui_label = "Game Output Signal (ADV)";
    ui_tooltip = "How the game's image is encoded. Auto reads it from ReShade. Set it by hand only if Auto is\nwrong (a washed-out or blown-out picture).\nIn HDR (scRGB or HDR10) the image is decoded to light, the GI is added there and it is\nencoded again, so highlights keep their range. The Tonemapper Conversion settings and Output\nDither are not used in HDR, and Highlight Rolloff works up to HDR Peak Brightness.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0;

uniform float HDRPaperWhite <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 80.0; ui_max = 500.0; ui_step = 1.0;
    ui_label = "HDR Paper White (nits) (ADV)";
    ui_tooltip = "HDR only. The brightness of a white UI element in the game's HDR settings, in nits. Every\nthreshold the shader measures (emitters, sky, pickup) treats this as 1.0, so match the\ngame's own paper white or UI brightness setting. A wrong value shifts all of them.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 80.0;

uniform float LightResponse <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Added Light Response (EXPERT)";
    ui_tooltip = "How the added light meets the brightness a pixel already has. The game's picture went\nthrough a tone curve that gets flatter toward white, so the same light lifts a dark wall far\nmore than a bright one. This sets how strongly that is followed: the light counts by (the\nroom left below white) to the power of this value.\n0 = a plain sum in linear light: bright walls and the surroundings of lamps clip to white. 1\n= the curve of film, bright parts keep their detail and colour. 2 = the curve of a Reinhard\ntonemapper, softer still. Dark places hardly change.\nRaise it if places near lamps turn white, or if a longer Cascade Reach or a higher GI\nIntensity blows the picture out. White is paper white in SDR and HDR Peak Brightness in HDR.\nFrom 1 up it replaces Highlight Rolloff, which limits a plain sum. With Convert Tonemapper\non it works on the converted picture; the Input and Output Tonemapper settings do not change\nit.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float HDRPeakNits <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 400.0; ui_max = 10000.0; ui_step = 10.0;
    ui_label = "HDR Peak Brightness (nits) (ADV)";
    ui_tooltip = "HDR only. The game's peak brightness setting, in nits. Highlight Rolloff lets the added\nlight approach this instead of paper white. Too low clips the added light early.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 400.0;

uniform float HDRPickupBoost <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "HDR Light Pickup (ADV)";
    ui_tooltip = "Lets bright sources (lamps, fire, sunlit spots) bounce more than a white wall. An SDR image\nsqueezes them into the top of the range, so on their own they would give no more light than\na wall. 0 = off. Raising it makes bright lights throw richer, more directional light; too\nmuch gives fireflies (small flickering bright dots). Mid grey and darker never change. HDR\nPickup Range is the ceiling.\nIn SDR the brightening follows the Input Tonemapper (set it to the game's curve, it is used\neven while Convert Tonemapper is off). In HDR output the real range above paper white is\nused instead. See Shader View > Emitters.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float HDRPickupRange <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 16.0; ui_step = 0.1;
    ui_label = "HDR Pickup Range (ADV)";
    ui_tooltip = "The ceiling for HDR Light Pickup: the most a source may be brightened (times this). Higher =\nstronger lamps and highlights, more firefly risk. Does nothing while HDR Light Pickup is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4.0;

// ============================================================================
// SECTION: Multibounce
// Light that bounces more than once.
// ============================================================================

uniform bool Multibounce <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_label = "Multibounce";
    ui_tooltip = "Rays also pick up the GI that last frame put on the surface they hit, in that surface's\ncolour, so light bounces more than once and fills rooms, corridors and caves. It settles\nwithin a few frames. Off = a single bounce.\nLook at it in Debug View > Bounce Only, no sky. The other settings in this section do\nnothing while it is off.";
> = true;

uniform float MultibounceAmount <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Multibounce Strength";
    ui_tooltip = "How much of last frame's GI a hit surface passes on (times its reflectance). 0 = no\nmultibounce. 1 = physical for the GI you see (it includes GI Intensity, so raising the\nintensity raises the bounce too). Above 1 rooms and caves glow. It always settles: the loop\nis held below 0.9 per bounce.\nIt is scaled down by Relit Pickup Bias, because the relit pickup already passes bounce on.";
> = 1.0;

uniform float MultibounceAlbedo <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 0.9; ui_step = 0.01;
    ui_label = "Bounce Reflectance (estimate) (ADV)";
    ui_tooltip = "How much light an average surface reflects. It is combined with each surface's own colour,\nafter the colour of the light on it is divided out, so a white wall under red light bounces\nred light, not ever redder light. Higher = more bounce, lower = it settles sooner and rooms\nfill less.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform int MultibounceFromCascade <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = CRCGI_CASCADES;
    ui_label = "Multibounce From Cascade (EXPERT)";
    ui_tooltip = "The first cascade whose rays pick up multibounce (1 = all of them). Indoors most bounce\nlight comes from near surfaces, so 1 is what makes it visible in rooms. Higher values keep\nmultibounce to long-range light only.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float MultibounceSpread <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Multibounce Spread (EXPERT)";
    ui_tooltip = "How wide the bounce is read around a hit. It follows the width of the ray that found the hit\n(near hits tight, far hits broad). 1 = matched to the ray, lower = sharper, higher = broader\nand slower to build up.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.15;

uniform float MultibounceSurfaceMatch <
    ui_category = "Multibounce"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Multibounce Surface Match (EXPERT)";
    ui_tooltip = "Weights the bounce read by depth and normal agreement with the hit surface, so the wall of a\ncorner is lit by bounce and not by blur. 0 = plain read.\nOnly used with CRCGI_SECONDARY_DIVISOR 0. With the map version (any other value) the bounce\nis weighted by depth only and this does nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.35;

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
> = 1.1;

uniform float BouncePivot <
    ui_category = "Bounce Shaping (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.3;
    ui_label = "Bounce Curve Pivot (ADV)";
    ui_tooltip = "The bounce level the contrast curve leaves unchanged. Bounce brighter than this counts as\nstrong, dimmer as weak. Set it near your typical bounce level (Debug View > Bounce Only, no\nsky). Does nothing while Bounce Contrast Curve is 1.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.225;

uniform float BounceMaxGain <
    ui_category = "Bounce Shaping (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 16.0;
    ui_label = "Bounce Curve Max Gain (ADV)";
    ui_tooltip = "The most the contrast curve may multiply any bounce by. Caps the lift of very weak bounce,\nwhich would otherwise amplify noise. Only matters while Bounce Contrast Curve is below 1.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4.0;

// ============================================================================
// SECTION: Colors & Temperature
// Colour of the bounce light.
// ============================================================================

uniform float SaturationBoost <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 2.4;
    ui_label = "Bounce Saturation (ADV)";
    ui_tooltip = "Colour saturation of the bounce light before it is added. 0 = as picked up, below 0 takes\ncolour out (-1 = grey light). Raising it makes coloured surfaces tint their surroundings\nmore (colour bleeding). It shapes only what is shown, never the light that bounces again, so\nit cannot build up from frame to frame. The top of the range is very strong, go in small\nsteps.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.33;

uniform float GITemperature <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Color Temperature (cool / warm)";
    ui_tooltip = "Shifts the added light warm (above 0) or cool (below 0). 0 = off; +1 / -1 move red and blue\nby 15 % in opposite directions. Only the GI and the sky light change, never the game's own\nimage.";
> = 0.0;

uniform float MergeColorCarry <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.6; ui_step = 0.005;
    ui_label = "Cascade Level Color Transfer (ADV)";
    ui_tooltip = "Color bleeding across cascade merges, as a von Kries adaptation: the merged light adapts\ntoward the white of its colourful parts, at its own brightness and in proportion to the\nshare of light they make up. It cannot get more saturated than what is in the scene. 1 =\nphysical merge; above 1 more bleeding, below 1 greyer.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.1;

uniform float BlueFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blue Light Filter (ADV)";
    ui_tooltip = "Desaturates bounce light whose hue is near Blue Filter Hue (toward grey). 0 = off, 1 =\nremoves the colour completely inside the hue band. Use it to stop sky-blue or cold surfaces\nfrom tinting everything blue.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float BlueFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Blue Filter Hue (ADV)";
    ui_tooltip = "The hue the blue filter targets, on the 0-1 colour wheel (0 red, 0.17 yellow, 0.33 green,\n0.5 cyan, 0.67 blue, 0.83 magenta). Does nothing while Blue Light Filter is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

uniform float BlueFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Blue Filter Hue Width (ADV)";
    ui_tooltip = "How far around its hue the blue filter reaches (0-0.5). It fades out smoothly toward the\nedge. Does nothing while Blue Light Filter is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float RedFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Red Light Filter (ADV)";
    ui_tooltip = "Desaturates bounce light whose hue is near Red Filter Hue. 0 = off, 1 = full. Use it to calm\nwarm tints from lamps, sand or sunsets.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float RedFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Red Filter Hue (ADV)";
    ui_tooltip = "The hue the red filter targets (0 red, 0.08 orange, 0.17 yellow). Does nothing while Red\nLight Filter is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.01;

uniform float RedFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Red Filter Hue Width (ADV)";
    ui_tooltip = "How far around its hue the red filter reaches (0-0.5). Does nothing while Red Light Filter\nis 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float GreenFilter <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Green Light Filter (ADV)";
    ui_tooltip = "Desaturates bounce light whose hue is near Green Filter Hue. 0 = off, 1 = full. Use it to\nreduce green spill from grass and foliage.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float GreenFilterHue <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Green Filter Hue (ADV)";
    ui_tooltip = "The hue the green filter targets (0.17 yellow, 0.25 yellow-green, 0.33 green, 0.5 cyan).\nDoes nothing while Green Light Filter is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.33;

uniform float GreenFilterWidth <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 0.5;
    ui_label = "Green Filter Hue Width (ADV)";
    ui_tooltip = "How far around its hue the green filter reaches (0-0.5). It fades out smoothly toward the\nedge. Does nothing while Green Light Filter is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float AlbedoResponse <
    ui_category = "Colors & Temperature"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Surface Albedo Response (ADV)";
    ui_tooltip = "Makes the GI follow the surface's own reflectance. 1 = the light is reflected by the\nsurface's estimated colour and detail, as in reality: coloured surfaces keep their colour\nand dark ones stay dark. 0 = the GI is added as plain light, which lays a grey veil over\ndark and coloured surfaces.\nThe reflectance is estimated from the image (the pixel's colour, and its brightness relative\nto the surface around it), so it only carries the detail the picture already has and never\nsharpens it.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

// The size of the red / blue shift at GI Color Temperature +1 or -1 (no longer a setting).
static const float TemperatureStrength = 0.15;

// ============================================================================
// SECTION: CTAO
// Darkening of enclosed places (crevices, corners, the foot of objects, overhangs), from a two-stage visibility bitmask (at half the
// screen resolution by default): a crisp contact stage on the full-resolution depth and a broad stage on the measured geometry.
// ============================================================================

uniform float OcclusionAmount <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Occlusion Amount";
    ui_tooltip = "How much darker places that are more enclosed than their surroundings get (crevices, joints,\ncorners, the foot of an object, the ground under an overhang). Higher = darker; above 1 the\ndarkening keeps deepening (2 = twice the contrast of 1). 0 = off and every occlusion pass is\nskipped (it costs nothing). Below 0 the opposite: those places get more bounce light, as if\nthe walls around them filled them with light (-1 strongest).\nLook at CTAO View > Occlusion.";
> = 1.0;

uniform float OcclusionPenumbra <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Occlusion Penumbra";
    ui_tooltip = "Spreads the outer blur taps with blocker distance. Inner taps stay close for contact detail.\nSet to 0 for a fixed radius.";
> = 0.3;

uniform float SkyOcclusionTolerance <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.9; ui_step = 0.01;
    ui_label = "Sky Occlusion Tolerance";
    ui_tooltip = "Overhangs, arches, eaves and ladders above a place (what the broad stage finds on the side\nof each slice that points up) shade it from the sky, on top of the contact occlusion. This\nis how much of the sky above may be blocked before that starts: 0 = any overhang shades,\nhigher = only deep cover does. It follows Occlusion Amount and the Sky Occlusion Contrast\ncurve, and needs Broad Range above 0.";
> = 0.05;

uniform float ContactRadiusTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0; ui_step = 0.05;
    ui_label = "Contact Radius (texels) (ADV)";
    ui_tooltip = "How far the crisp contact stage reaches around each place, in effect texels (the same at\nevery screen resolution). It reads the full-resolution depth, so joints, cracks and the line\nwhere objects touch stay sharp. The broad stage starts where this ends.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 3.0;

uniform float BroadRangeTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 64.0; ui_step = 0.25;
    ui_label = "Broad Range (texels) (ADV)";
    ui_tooltip = "Extra range in effect texels beyond Contact Radius. Geometric steps read front depth and\nsilhouette thickness together. Sparse steps can miss fine occluders. Set to 0 for contact\nonly.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 24.0;

uniform float BroadStrength <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Broad Strength (ADV)";
    ui_tooltip = "How much the broad stage's occluders count against the contact stage's. 1 = the same weight;\nlower = soft, light grounding with crisp contact; higher = heavier architectural occlusion\n(above 1 an occluder found far away counts more than its share of the sky it covers). Does\nnothing while Broad Range is 0.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float OcclusionSurroundTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 8.0; ui_step = 0.05;
    ui_label = "Occlusion Surround (texels) (ADV)";
    ui_tooltip = "The size of the area each place is compared with, in effect texels: only places more\nenclosed than their surroundings darken, so a flat floor stays as bright as it is while the\ncorner where it meets a wall darkens. Small = tight joints and cracks only. Larger =\nocclusion at the foot of objects too. Cost does not depend on it.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.2;

uniform float ContactBiasTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Contact Depth Bias (texels) (EXPERT)";
    ui_tooltip = "How far off its surface each place is lifted before it looks around, in effect texels. Too\nlow: flat surfaces occlude themselves (speckle, stripes on slopes). Too high: shallow\ncrevices vanish. Raise it if flat walls look dirty in CTAO View > Occlusion.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform int BitmaskSlices <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 4;
    ui_label = "Contact Slices (EXPERT)";
    ui_tooltip = "Each slice samples both directions. The rotation varies spatially and stays fixed between\nframes. Higher values reduce directional noise and cost more.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform int BitmaskSteps <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 16;
    ui_label = "Contact Steps (EXPERT)";
    ui_tooltip = "Full-resolution depth samples per direction of a slice in the contact stage (twice this per\nslice). More = small occluders are missed less often, cost grows with it.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4;

uniform int BroadSteps <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 8;
    ui_label = "Broad Steps (EXPERT)";
    ui_tooltip = "Samples per direction beyond Contact Radius. More steps reduce gaps between samples and\nincrease cost.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 8;

uniform float BitmaskStepPower <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Contact Step Spacing (EXPERT)";
    ui_tooltip = "1 = the contact stage's samples are evenly spaced over Contact Radius; higher = packed near\nthe place and spread out further away (finer contact, coarser reach).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.15;

uniform float BitmaskThickness <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Occlusion Thickness Scale (EXPERT)";
    ui_tooltip = "Scales the capped silhouette thickness in both occlusion stages (the same measurement the\nGI's rays use). At 0 the masks are empty.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.2;

uniform float ContactThinRejection <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Thin Feature Rejection (ADV)";
    ui_tooltip = "How firmly foliage, grass, wires and other features too thin to measure are kept out of the\ncontact occlusion: as receivers (they get none) and as blockers (they cast none). 1 = as\ndesigned. Lower = thin features take part more (0 = none is rejected, more shadow on them\nand from them, more shimmer). Higher = thinner features are rejected too.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

// ============================================================================
// SECTION: Sky
// Tintable sky light, gated by the cascades' visibility.
// ============================================================================

uniform bool ProcessSkyColor <
    ui_category = "Sky"; ui_category_closed = true;
    ui_label = "Sky Light";
    ui_tooltip = "Adds a tintable sky ambient to the GI, gated by the cascades' own visibility: probe\ndirections that escape upward carry sky light, blocked ones do not. Open areas get sky\nlight, crevices do not, and nothing gets darker. Needs Sky Light Strength above 0. Look at\nDebug View > Cascade Visibility.";
> = true;

uniform int SkyColorSource <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Scene Sky (sampled)\0Custom Color\0Blend Scene Sky + Custom\0";
    ui_label = "Sky Color Source";
    ui_tooltip = "Where the sky tint comes from. Scene Sky: the average hue of the sky pixels found at 6\npoints near the top of the screen. Custom Color: Custom Sky Color. Blend: a mix set by\nBlend: Custom Amount. With no sky on screen the custom colour is used.";
> = 0;

uniform float3 SkyCustomColor <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "color";
    ui_label = "Custom Sky Color";
    ui_tooltip = "Custom sky colour. Only its hue and saturation matter, the brightness of the sky light is\nset by Sky Light Strength. Used by the Custom and Blend sources.";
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
    ui_tooltip = "Saturation of the sky tint. 0 = plain white sky light whatever the source, 1 = the sampled\nor custom colour as it is, above 1 = exaggerated.";
> = 1.0;

uniform float SkyColorInfluence <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Sky Light Strength";
    ui_tooltip = "Brightness of the sky ambient under an open sky, in linear light (1 = paper white). 0 = off.\nSmall values are enough because it is added on top of the bounce; too much flattens the\nimage with a uniform glow. Merge Sky Occlusion Tolerance, Sky Occlusion Contrast and Sky\nFully-Open Threshold only show as far as this light does.";
> = 0.005;

uniform float SkyOcclusionContrast <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0;
    ui_label = "Sky Occlusion Contrast (ADV)";
    ui_tooltip = "How hard the cascades' sky visibility cuts the sky light. 0 = ignores visibility (a flat\nambient everywhere). Higher = sky light drops off faster as an area becomes enclosed. It\nonly removes sky light, it never darkens the image. Look at Debug View > Cascade Visibility.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2.4;

uniform bool SkyMapOn <
    ui_category = "Sky"; ui_category_closed = true;
    ui_label = "Directional Sky Map";
    ui_tooltip = "Builds a small map of the sky's colour across the screen, so the sky light carries the sky's\ngradient (a sunset side, a blue zenith) instead of one average tint. It uses Sky Color\nSource and Sky Tint Saturation like the plain tint. Off = one average tint.";
> = true;

uniform float SkyMapBrightness <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Sky Map Brightness Variation (ADV)";
    ui_tooltip = "How much of the sky's brightness gradient (not only its colour) reaches the GI. 0 = colour\nonly, 1 = brighter parts of the sky give proportionally more light. The average stays at Sky\nLight Strength either way. Only used with Directional Sky Map on.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

uniform float SkyVisibilityNorm <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Sky Fully-Open Threshold (EXPERT)";
    ui_tooltip = "Sky visibility at or above this counts as fully open. Lower = more areas count as fully\nopen, higher = only very open areas get the full sky light. 0 = any visibility counts as\nfully open.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.95;

uniform float SkyEnclosure <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Sky Enclosure Detection (EXPERT)";
    ui_tooltip = "Keeps sky light out of interiors. A ray that finds nothing on screen is looked up in the\nworld-space canvas: a wall or ceiling seen there earlier blocks it (and gives its light),\nseen sky lets it through, and a direction never seen counts as open by the share of the\nupward directions seen so far that were sky. 1 = in full, 0 = everything the screen does not\nshow counts as open sky. Needs Off-Screen Canvas on Permanent, world-space.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

uniform float SkyDirLow <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Sky Direction Start (EXPERT)";
    ui_tooltip = "Where a probe direction starts counting as sky-facing, by its upward component (-1 straight\ndown, 0 horizon, 1 straight up). Directions below this carry no sky light.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.585;

uniform float SkyDirHigh <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Sky Direction Full (EXPERT)";
    ui_tooltip = "The upward component at which a direction counts fully as sky-facing. The weight rises\nsmoothly between Sky Direction Start and this value.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.79;

uniform float SkyEdgeFade <
    ui_category = "Sky"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.3;
    ui_label = "Sky Screen-Edge Fade (EXPERT)";
    ui_tooltip = "Fades the sky light out within this fraction of the screen border, to hide that visibility\nis unknown past the edge. 0 = no fade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

// ============================================================================
// SECTION: Range & Falloff
// How far the GI and the Occlusion reach: each has its own draw distance and fade.
// ============================================================================

uniform float GIDistanceCutoff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5;
    ui_label = "Max GI Distance (linear depth)";
    ui_tooltip = "Linear depth where the GI has fully faded out, pixels farther than this get none (look at\nShader View > Linear Depth to see where your scene falls). Games spread depth differently,\nso the useful value changes per game. Values above 1 never cut anything. Lower it to save GI\non far scenery.\nGI Distance Fade Width sets how gradual the fade is. Fade With Receiver Distance also\nweakens GI with depth, use that one for a gentle falloff and this one as a hard limit.";
> = 1.0;

uniform float GIDistanceFadeWidth <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "GI Distance Fade Width";
    ui_tooltip = "Width of the fade before Max GI Distance, as a fraction of it. 0 = hard cut, 0.5 = fades\nover the last half. Wider = more gradual loss of GI with distance.";
> = 0.5;

uniform float OcclusionDistanceCutoff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5;
    ui_label = "Max Occlusion Distance (linear depth)";
    ui_tooltip = "Linear depth where the Occlusion has fully faded out, the same way Max GI Distance fades the\nGI but set on its own. Pixels farther than this get no occlusion, and the occlusion pass\nskips them (it costs nothing there). Lower it so the occlusion blends into the distance\ninstead of darkening fog and haze. Values above 1 never cut anything. Look at Shader View >\nLinear Depth to see where your scene falls.\nOcclusion Distance Fade Width sets how gradual the fade is.";
> = 1.0;

uniform float OcclusionDistanceFadeWidth <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "Occlusion Distance Fade Width";
    ui_tooltip = "Width of the fade before Max Occlusion Distance, as a fraction of it. 0 = hard cut, 0.5 =\nfades over the last half. Wider = the occlusion thins out more gradually with distance.";
> = 0.5;

uniform float MergeEnergyCarry <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.6; ui_step = 0.005;
    ui_label = "Cascade Level Energy Transfer";
    ui_tooltip = "Gain on the light a farther cascade hands down, once per 4x step in distance, so it\ncompounds toward the near cascades. 1 = the plain merge; above 1 bright light travels\nfarther and adds up (brighter), below 1 it dies sooner.\nEnergy Carry From Cascade sets which merges it applies to.";
> = 1.075;

uniform float ProximityCameraDistanceInfluence <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Fade With Receiver Distance (EXPERT)";
    ui_tooltip = "Weakens the GI of surfaces far from the camera, smoothly with depth. 0 = the same strength\nat every distance, 1 = nothing left at the far plane.\nIt overlaps with Max GI Distance (both fade the GI with depth): use this for a gentle\nfalloff and Max GI Distance as a hard limit.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.3;

uniform float HitDistanceFalloff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Hit Distance Falloff (EXPERT)";
    ui_tooltip = "Weakens light that a ray picks up far away, measured against the farthest cascade's reach,\nso it looks the same at every resolution. 0 = off, which is the physical result because\nradiance cascades already fade light with distance. About 0.3 is gentle, 1 is strong.\nFade With Receiver Distance looks at how far the receiving surface is from the camera, this\none at how far the light travelled.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

// ============================================================================
// SECTION: Off-Screen Canvas
// What rays see when they leave the screen.
// ============================================================================

uniform int OffscreenCanvas <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Fading memory\0Permanent memory\0Permanent, world-space\0";
    ui_label = "Off-Screen Canvas";
    ui_tooltip = "Remembers the light (with its bounce) and depth of what left the screen in a border around\nit (CRCGI_CANVAS_MARGIN percent per side). Rays that leave the screen march on through it\nand pick up light from it.\nFading memory: moved with the motion at the screen's border; the trust fades by Canvas\nMemory every frame.\nPermanent memory: moved the same way; nothing fades with time. What left the screen is kept\nuntil the screen shows that place again and refreshes it (anything that changed off screen\nstays as it was last seen).\nPermanent, world-space: a cube map around the camera that stays fixed to the world, so\neverything seen so far is remembered in every direction, also behind the camera: its light,\nshape, facing and occlusion. The camera's own measured turn and movement (fitted to the\nwhole screen each frame) keep it in place. Nothing fades with time or speed; a change of the\nscene's light clears it (Canvas Light Change Clearing). It also tells the sky light which\ndirections are a ceiling and which are open sky (Sky Enclosure Detection).\nEvery mode empties the memory on a camera cut. Fading and Permanent memory also fade with\ncamera speed (Canvas Speed Fade).\nSee Shader View > Off-Screen Light Only for what it adds.";
> = 3;

uniform float CanvasPersistence <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.8; ui_max = 0.998; ui_step = 0.001;
    ui_label = "Canvas Memory (per frame)";
    ui_tooltip = "How long light that left the screen is remembered. Each frame the trust in it is multiplied\nby this (the light keeps its full colour and brightness). 0.985 = half trust after about 0.8\ns at 60 fps, 0.995 = about 2.3 s. Lower = safer when the off-screen scene changes, higher =\nlight stays longer. Fading memory only: the permanent modes keep the trust a texel was\nstored with.";
> = 0.99;

uniform float CanvasStrength <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Light Strength (ADV)";
    ui_tooltip = "How much a ray takes from the off-screen canvas compared with an on-screen hit (also scaled\nby how much that canvas texel is still trusted, see Canvas Memory). 0 = canvas light\nignored, 1 = like an on-screen hit.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.8;

uniform float CanvasSpeedFade <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Speed Fade (ADV)";
    ui_tooltip = "Forgets the canvas faster while the camera moves fast (racing games, fast traversal), where\nwhat was remembered no longer lines up with the world. Above a camera speed of about 1.5 %\nof the screen height per frame (a turn of about 45 degrees per second at 60 fps) the trust\nshrinks every frame, exponentially: the faster the camera, the faster it goes. 0 = off, 0.5\n= a 90 degree per second turn halves the trust in about 0.3 s, 1 = twice as fast. Fading and\nPermanent memory only: the world-space mode moves the memory with the camera's measured\nmotion instead.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.1;

uniform float CanvasOcclusion <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Occlusion Memory (ADV)";
    ui_tooltip = "How much of the contact occlusion of what left the screen is stored in the canvas next to\nits light. A surface that was enclosed (a doorway, the gap under a car, a corridor) keeps\nits darkness off screen: rays that pass at it or behind it count as blocked by this share of\nits occlusion, so the GI near the screen border does not brighten when the occluders around\nit leave the screen. The darkness fades with the trust in the canvas. 0 = only the light is\nremembered. Needs Occlusion Amount above 0 (the occlusion pass is its source).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float CanvasLightClear <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Light Change Clearing (ADV)";
    ui_tooltip = "How quickly remembered light is dropped when the light of the scene changes (a lamp switched\non or off, lightning, a door closing), as a camera cut drops everything. Measured as the\nchange in brightness of what is on screen from one frame to the next, wherever it moved to;\nslow exposure adaptation does not count. The remembered shapes stay and keep blocking rays.\n0 = light is remembered through any change. Permanent, world-space only.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.25;

// Rays that leave the screen beyond the canvas pick up light times this from just outside the screen where they left it
// (the remembered canvas texel next to the border, otherwise the border pixel), as an on-screen hit (cascades 1-3 only).
static const float ScreenEdgeExtend = 0.8;

// ============================================================================
// SECTION: Light Pickup
// How a ray turns what it hits into light.
// ============================================================================

uniform float SurfaceBounceThreshold <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.3; ui_step = 0.001;
    ui_label = "Surface Bounce Threshold (ADV)";
    ui_tooltip = "The surface brightness at which a surface counts for half as a source of bounce light.\nDimmer surfaces count less and brighter ones more, smoothly, with no cutoff. Raise it to\nkeep shadowed and dark surfaces from lighting their surroundings. Shader View > Emitters\nshows what is sampled (grey = ordinary surfaces, black = nothing sampled).";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.085;

uniform float PreFilterGamma <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.6; ui_max = 1.6;
    ui_label = "Pre-Filter Gamma (EXPERT)";
    ui_tooltip = "Gamma on the picked-up light. Above 1 favours the brighter parts of the image, below 1 evens\nlit and dim surfaces out. It also changes which surfaces reach the Emitter Threshold.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.075;

uniform float PickupBlurTexels <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.01;
    ui_label = "Pickup Blur (texels) (EXPERT)";
    ui_tooltip = "The image rays pick light from is softened once per frame over this radius, in effect\ntexels. Larger = steadier bounce and less sparkle from small bright details. Smaller =\nsharper but noisier. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float MaxSampleLuminance <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 4.0;
    ui_label = "Pickup Brightness Cap (fireflies) (EXPERT)";
    ui_tooltip = "The linear light (1 = paper white) up to which a surface hands on exactly what it holds,\nEmitter Boost and HDR Light Pickup included. Above it the rest is compressed\nlogarithmically: ten times the light hands on 3.3 times the cap. Low = lamps and lit walls\nbounce more alike and there are no fireflies. Higher = brighter surfaces throw\nproportionally more light, and small bright lights may sparkle.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.10;

uniform float RelitBias <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Pickup Bias (geometry + lights + bounce) (EXPERT)";
    ui_tooltip = "The game's image is lit by the game (its baked ambient, shadow maps and light probes). At 0\na ray that hits a surface picks up exactly that. Raising it lights the surface again from\nwhat this effect knows: its reflectance (its colour with the large-scale lighting taken out)\ntimes the light that last frame's GI says reaches that spot. A surface the game left\nflat-lit but that is walled in now bounces what reaches it, and a surface the game lit from\na probe that is not there stops glowing.\nLight sources and bright, directly lit surfaces keep their image colour (see Relit Highlight\nKeep). 0 = image only, 1 = fully relit. Multibounce stays active: it is reduced only by the\nshare Relit Reflectance already hands on (at full bias, by that fraction).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.2;

uniform float RelitReflectance <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Reflectance (EXPERT)";
    ui_tooltip = "How much of the light that reaches a relit surface it hands on. Each bounce is this much\nweaker than the last, so lower values settle faster and keep rooms from filling with light,\nand higher values carry bounce farther. Does nothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float RelitDetail <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Albedo Detail (EXPERT)";
    ui_tooltip = "How much of a pixel's reflectance detail is kept (its brightness relative to the average\naround it, which divides out slow baked lighting). 0 = every surface reflects the same, only\nits hue is kept. 1 = full detail (the edge of a baked shadow may read as dark texture).\nDoes nothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.35;

uniform float RelitDetailRadius <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 12.0; ui_step = 0.5;
    ui_label = "Relit Detail Radius (cascade texels) (EXPERT)";
    ui_tooltip = "How far around a pixel the baked lighting is assumed to be constant, in effect texels.\nLarger = broader shadows and light pools are removed from the reflectance, fine texture\nblurs into them. Does nothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 7.5;

uniform float RelitKeepBright <
    ui_category = "Light Pickup (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relit Highlight Keep (EXPERT)";
    ui_tooltip = "Bright surfaces are mostly directly lit (sun, lamps), and direct light is in the image but\nnot in the GI, so they keep their image colour instead of being relit. 1 = surfaces above\nabout 0.25-0.7 of display brightness are never relit. 0 = only emitters are kept. Does\nnothing while Relit Pickup Bias is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.65;

// ============================================================================
// SECTION: Emitters
// What counts as a light source, and how its light bounces.
// ============================================================================

uniform float EmitterThreshold <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0;
    ui_label = "Emitter Threshold";
    ui_tooltip = "Brightness above which a surface counts as a light source (an emitter) and gets Emitter\nBoost. Look at Shader View > Emitters: orange pixels are what the shader treats as emitters.\nRaise the threshold until only real lamps, fire and sunlit spots are orange, lower it if\nlamps are not.";
> = 0.18;

uniform float EmitterBoost <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 30.0;
    ui_label = "Emitter Boost";
    ui_tooltip = "Multiplier on the light of emitters. 1 = lamps bounce like any lit wall. Higher = lamps and\nbright spots throw more light. Pickup Brightness Cap compresses the result, so with a low\ncap the boost flattens out; raise the cap (Expert) for stronger lamps. See also HDR Light\nPickup.";
> = 2.3;

uniform float EmitterSensitivity <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 3.0;
    ui_label = "Emitter Sensitivity (transition sharpness) (EXPERT)";
    ui_tooltip = "How abrupt the step from ordinary surface to emitter is around Emitter Threshold. Higher = a\nsharp edge, lower = a gradual one (the transition is Emitter Threshold divided by this\nwide). It shows as the softness of the orange in Shader View > Emitters.\nWith Emitter Boost at 1 it only decides which surfaces keep their image colour for Relit\nPickup Bias.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.55;

uniform float EmitterColorBoost <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Emitter Color Boost (ADV)";
    ui_tooltip = "Gives light sources back the colour the picture lost. A bright lamp clips toward white on\nscreen, so its light would come out almost grey; this restores the saturation of emitters\nonly, at the same brightness and hue, so coloured lights win over the ordinary surfaces\naround them. 0 = the colour as it is on screen. A lamp that is pure white on screen has no\nhue to restore and stays white.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.15;

uniform float EmitterBrightnessInfluence <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Brightness (EXPERT)";
    ui_tooltip = "How much being an emitter changes the brightness of the bounce. 1 = Emitter Boost in full. 0\n= emitters bounce as bright as any other surface, whatever Emitter Boost says (their colour\nand their effect on the CTAO stay).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.45;

uniform float EmitterColorInfluence <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Color (EXPERT)";
    ui_tooltip = "How much of an emitter's hue its light carries. 1 = its colour with Emitter Color Boost. 0 =\nemitters give white light.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.7;

uniform float EmitterVisibilityInfluence <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Visibility (EXPERT)";
    ui_tooltip = "How much being an emitter keeps a surface from hiding the light behind it when cascades are\nmerged (Merge Visibility Check). 1 = a lamp, a flame or a lit window between two probes does\nnot block them. 0 = it blocks like any other object. Does nothing while Merge Visibility\nCheck is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float EmitterOcclusionInfluence <
    ui_category = "Emitters"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Occlusion (EXPERT)";
    ui_tooltip = "How much being an emitter keeps a surface out of the CTAO. 1 = light sources get no\nocclusion (a lamp shines whatever stands around it). 0 = they are occluded like any other\nsurface.\nWhere an emitter is more than half free of occlusion its Broad Steps are not taken, and\nwhere nothing would be left the mask is not built, so bright places also cost less. Look at\nCTAO View > CTAO Attenuation.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;
// ============================================================================
// SECTION: Denoising
// Temporal Accumulation (both), then two groups with their own settings and their own history: Occlusion Denoise (the Occlusion's
// history and blur) and GI Denoise (the GI's history, the far cascades' accumulation and jitter, the a-trous filter).
// ============================================================================

uniform bool TemporalOn <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_label = "Temporal Accumulation (EXPERT)";
    ui_tooltip = "Blends the GI and the Occlusion (lighting only, never the game image) with previous frames,\nmoved with the motion and rejected where depth or light disagree. Each keeps its own history\n(GI Denoise and Occlusion Denoise below). The GI's runs on the raw light before its spatial\nfilter; the cascades from Far Cascades: Accumulate From Cascade onwards also keep their own\nlonger history. Off = every frame stands alone: the GI and the Occlusion are noisy, and the\nhistory settings below do nothing (the spatial filters still work).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float OcclusionTemporalFrames <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_text = "\n- Occlusion Denoise -\nThe Occlusion's own history and blur, kept apart from the GI's.";
    ui_type = "slider"; ui_min = 1.0; ui_max = 64.0; ui_step = 0.5;
    ui_label = "Occlusion Frames Accumulated (EXPERT)";
    ui_tooltip = "About how many frames the Occlusion's history represents, separate from the GI's Frames\nAccumulated.\n1 = no history. Higher = steadier occlusion, but longer trails behind moving objects. The\nhistory is held inside the range of this frame's neighbours on the same surface, so it never\ndrifts far. Needs Temporal Accumulation.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 8.0;

uniform float OcclusionBlur <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Occlusion Blur (EXPERT)";
    ui_tooltip = "Blends the depth-aware separable filter, separate from the GI denoise. At 0 only temporal\nfiltering and the surround remain. Above 1 the outer taps spread farther.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.25;

uniform float OcclusionDepthSharpness <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Occlusion Depth Sharpness (EXPERT)";
    ui_tooltip = "How strictly the Occlusion blur stays on the texel's own surface.\nHigher = it stops at smaller depth steps (less smoothing across bumps and creases). Lower =\nmore smoothing across them.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.3;

uniform float TemporalFrames <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_text = "\n- GI Denoise -\nThe GI's history, the far cascades' accumulation and the GI's spatial filter.";
    ui_type = "slider"; ui_min = 1.0; ui_max = 64.0; ui_step = 0.5;
    ui_label = "Frames Accumulated (EXPERT)";
    ui_tooltip = "About how many frames the GI history represents. 1 = no accumulation. Higher = steadier\nlight but longer trails when the light changes. Far cascades accumulate more on top of this\n(see Far Cascades: Accumulation Growth), up to 64 frames.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 16.0;

uniform float TemporalLightGuard <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Light Change Guard (EXPERT)";
    ui_tooltip = "Drops the history where the light really changed. Differences inside the pixel's own noise\nare ignored first, so noise never counts as a change. A relative brightness difference of\nthis value beyond the noise gives no blend at all, half of it gives half. Lower = stricter\n(less ghosting, less smoothing).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.7;

uniform float TemporalDepthGuard <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 1.0; ui_step = 0.005;
    ui_label = "Depth Change Guard (EXPERT)";
    ui_tooltip = "Drops the history where the surface moved: a relative depth difference of this value gives\nno blend. Stops light trailing behind moving objects and in newly revealed areas. Lower =\nstricter.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.495;

uniform float MotionRejection <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 200.0; ui_step = 1.0;
    ui_label = "Motion Mismatch Rejection (EXPERT)";
    ui_tooltip = "How much the history is distrusted where the estimated motion could not find a good match\n(fast motion, moving objects). There the history is held close to the current frame's\nbrightness (within its own noise) and its weight lowered, at most to half, so the\naccumulation keeps running while anything moves. Higher = shorter trails, 0 = trust the\nmotion everywhere.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 120.0;

uniform float TemporalJitter <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Ray Jitter Accumulation (EXPERT)";
    ui_tooltip = "Rotates every ray's start position and direction a little each frame (a 16-frame cycle) and\nlets the history average them, so thin or sparse geometry converges instead of sliding\nthrough a fixed pattern. The amount fades with each pixel's history confidence: new or\nrejected pixels use nearly fixed rays (no grain), settled pixels get the full jitter. 0 =\nfixed pattern.\nOnly works with Temporal Accumulation on.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

uniform int FarAccumStart <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Far Cascades: Accumulate From Cascade (EXPERT)";
    ui_tooltip = "Cascades from this one onwards (1 = nearest) keep their own history, are jittered every\nframe, and accumulate more the farther they are. Far cascades have few, long rays, so their\nnoise is large and static and cannot be filtered spatially, accumulating jittered samples\naverages it out. Lower = steadier near-mid range, slower to react.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float FarAccumGrowth <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Far Cascades: Accumulation Growth (EXPERT)";
    ui_tooltip = "Each cascade from Far Cascades: Accumulate From Cascade onwards accumulates Frames\nAccumulated times this, once more for every step past the start cascade, capped at 64\nframes. 1 = the same as the rest of the GI. Higher = steadier far light that reacts more\nslowly to lighting changes.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float FarJitter <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Far Cascades: Jitter (EXPERT)";
    ui_tooltip = "Moves the far cascades' probes within their tile, and their rays within their direction\ncell, a little every frame, so the accumulated history covers the whole tile instead of one\nfixed point. This is what removes the static noise of the far cascades. The probes move by\nwhole texels within the middle half of the tile (cascade 3) or its middle quarter (cascade 4\nand up), and only onto the same surface. The ray part fades with each probe's history\nconfidence, like Ray Jitter Accumulation. 0 = fixed pattern (the static noise stays).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.85;

uniform int DenoiseIterations <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0; ui_max = 5;
    ui_label = "Denoise Iterations (EXPERT)";
    ui_tooltip = "Edge-aware a-trous passes (5 x 5 taps each) on the accumulated light at the effect's\nresolution, before the upsample. 0 = off (only the temporal accumulation; the other denoise\nsettings then do nothing, Debug View > GI Before Denoise shows the light without it).\n The tap spacing doubles every pass (1, 2, 4, 8, 16 x Denoise Tap Spacing), so each extra\npass roughly doubles the reach: 2 = about 6 texels, 4 = 30, 5 = 62 effect texels each side\n(at Denoise Tap Spacing 1). Passes never blur across depth edges or surface corners.\nSettled, clean pixels stay sharp on their own; noisy and young ones are blurred widely. 5 =\nvery smooth, RTGI-like. 2-3 = sharper and cheaper. The Occlusion has its own filter\n(Occlusion Denoise).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5;

uniform float DenoiseBlurStrength <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 8.0; ui_step = 0.1;
    ui_label = "Denoise Blur Strength (EXPERT)";
    ui_tooltip = "How much brightness difference the filter averages across (the luminance edge stop). Low =\nit keeps every light/dark boundary, including the noise itself (grainier). High = it blurs\nlight patterns together as long as depth and normal agree (very smooth, softer light\ndetail). Depth and normal edges are never crossed at any value.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2.0;

uniform float DenoiseStep <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Denoise Tap Spacing (texels) (EXPERT)";
    ui_tooltip = "Scales the tap spacing of every denoise pass (1 = contiguous taps in the first pass,\ndoubling per pass). Above 1 the reach grows without extra passes, but faint grid patterns\ncan appear. Below 1 the filter is finer and softer.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float DenoiseVarianceGuide <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Variance Guided Denoise (EXPERT)";
    ui_tooltip = "Lets the measured noise of each pixel (from its accumulated history, or its neighbourhood\nwhile it is new) steer the filter: noisy pixels blur widely, clean ones stay sharp, so real\nlighting edges (a shadow boundary, a bright patch) survive. 0 = only depth and normal guide\nthe filter (smoothest, softens light detail).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

uniform float DenoiseDepthScale <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 20.0;
    ui_label = "Denoise Distance Shrink (EXPERT)";
    ui_tooltip = "Makes the blur smaller on distant surfaces (fewer pixels cover them, so a smaller kernel is\nenough). 0 = no shrink. Too high under-filters the distance.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform int DenoiseDepthMode <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Surface plane\0Relative depth\0Absolute depth\0";
    ui_label = "Denoise Edge Test (EXPERT)";
    ui_tooltip = "How a tap is judged to be on the same surface as the pixel.\nSurface plane: distance from the pixel's tangent plane (grazing floors stay smooth, objects\nin front or behind are rejected).\nRelative depth: depth difference relative to distance.\nAbsolute depth: plain depth difference (strict near, loose far).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float DenoiseDepthSharpness <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 8.0;
    ui_label = "Denoise Edge Sharpness (EXPERT)";
    ui_tooltip = "Strength of the edge test chosen in Denoise Edge Test. Higher = stricter (stops at smaller\ndepth steps, more residual noise near edges). Lower = more blur across edges.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float DenoiseNormalPower <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Denoise Normal Power (EXPERT)";
    ui_tooltip = "Taps count by their normal agreement raised to this. Higher = the blur stops at creases and\ncorners. Lower = it blurs across them.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5.0;

uniform float3 CascadeBlurNear <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_text = "\n- Per Cascade -\nThe same denoise and history, tuned for each cascade: 1 is the nearest light, 6 the farthest. 1 everywhere = the settings above as they are.";
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Blur: Cascades 1, 2, 3 (EXPERT)";
    ui_tooltip = "How much each cascade is smoothed on its own (1 = nearest). Cascade 1: multiplies Denoise\nBlur Strength of the spatial filter, which removes the grain between its probes. Cascades 2\nand up: how far their own history spreads to the neighbouring probes on the same surface\neach frame, which costs nothing extra (they need Temporal Accumulation and Far Cascades:\nAccumulate From Cascade). 0 = that cascade is not smoothed. Higher = calmer, softer light at\nthat distance.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 0.5, 0.5);

uniform float3 CascadeBlurFar <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.05;
    ui_label = "Blur: Cascades 4, 5, 6 (EXPERT)";
    ui_tooltip = "The same for cascades 4, 5 and 6 (a build with fewer cascades ignores the rest; cascades 7\nand 8 use the last value).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(0.5, 0.5, 0.5);

uniform float3 CascadeEdgeNear <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Edge Sharpness: Cascades 1, 2, 3 (EXPERT)";
    ui_tooltip = "Multiplies how strictly each cascade is smoothed only on its own surface: Denoise Edge\nSharpness for cascade 1, Depth Change Guard of the history for cascades 2 and up. Higher =\nstops at smaller depth steps (more noise near edges).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeEdgeFar <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Edge Sharpness: Cascades 4, 5, 6 (EXPERT)";
    ui_tooltip = "The same for cascades 4, 5 and 6 (a build with fewer cascades ignores the rest; cascades 7\nand 8 use the last value).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeFramesNear <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Frames Accumulated: Cascades 1, 2, 3 (EXPERT)";
    ui_tooltip = "Multiplies Frames Accumulated for each cascade (for cascades 2 and up on top of Far\nCascades: Accumulation Growth, at most 64 frames). Cascade 1 is the history of the final\nlight. Higher = steadier, slower to react to changes of light.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeFramesFar <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Frames Accumulated: Cascades 4, 5, 6 (EXPERT)";
    ui_tooltip = "The same for cascades 4, 5 and 6 (a build with fewer cascades ignores the rest; cascades 7\nand 8 use the last value).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeGuardNear <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Light Change Guard: Cascades 1, 2, 3 (EXPERT)";
    ui_tooltip = "Multiplies Light Change Guard for each cascade. Lower = that cascade drops its history at\nsmaller changes of light (less trailing, more noise).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeGuardFar <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Light Change Guard: Cascades 4, 5, 6 (EXPERT)";
    ui_tooltip = "The same for cascades 4, 5 and 6 (a build with fewer cascades ignores the rest; cascades 7\nand 8 use the last value).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeJitterNear <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Jitter: Cascades 1, 2, 3 (EXPERT)";
    ui_tooltip = "Multiplies the jitter of each cascade: Ray Jitter Accumulation, and Far Cascades: Jitter\nfrom cascade 3 on. Lower = a stiller pattern, higher = the history covers more of the space\nbetween the rays.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform float3 CascadeJitterFar <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Jitter: Cascades 4, 5, 6 (EXPERT)";
    ui_tooltip = "The same for cascades 4, 5 and 6 (a build with fewer cascades ignores the rest; cascades 7\nand 8 use the last value).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(1.0, 1.0, 1.0);

uniform bool Interpolation <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_text = "\n- Interpolation -\nFills what the probes missed. Not a blur and not a history: it only uses this frame's own light.";
    ui_label = "Interpolation (EXPERT)";
    ui_tooltip = "A probe that found nothing where the probes around it on the same surface did find something\nleaves a gap, and gaps that come and go make the light jump. With this on such a gap takes\nthe average light of the probes around it. Only light and colour are filled in: what a probe\nhit, and with it the visibility, the sky and the occlusion, stays as traced.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = false;

uniform int InterpolationStage <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Before accumulation and denoise\0After accumulation\0After denoise\0";
    ui_label = "Interpolation Stage (EXPERT)";
    ui_tooltip = "Where the gaps are filled. Only one of the three runs, none adds a pass.\nBefore accumulation and denoise: inside the cascades themselves, where each one is read, so\nevery cascade fills its own gaps. Costs next to nothing.\nAfter accumulation: in the first denoise pass, on the accumulated light. After denoise: in\nthe last one. Both work on the finished light, with 4 taps around the pixel at the probe\nspacing of every cascade whose strength is above 0, and cost more.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float3 InterpolateNear <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Interpolation: Cascades 1, 2, 3 (EXPERT)";
    ui_tooltip = "How much of a gap is filled in each cascade. 0 = off for that cascade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(0.5, 0.5, 0.5);

uniform float3 InterpolateFar <
    ui_category = "Denoising (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Interpolation: Cascades 4, 5, 6 (EXPERT)";
    ui_tooltip = "The same for cascades 4, 5 and 6 (a build with fewer cascades ignores the rest; cascades 7\nand 8 use the last value).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = float3(0.5, 0.5, 0.5);

// ============================================================================
// SECTION: Edge Anti-Aliasing
// A morphological anti-aliasing pass (in the manner of SMAA 1x) on depth silhouettes, after everything else.
// ============================================================================

uniform bool EdgeAA <
    ui_category = "Edge Anti-Aliasing (ADV)"; ui_category_closed = true;
    ui_label = "Silhouette Anti-Aliasing (SMAA) (ADV)";
    ui_tooltip = "Smooths the stair-steps along silhouettes after the GI and the Occlusion are composited: the\nGI is traced at a lower resolution and upsampled per pixel, so its edge follows the depth\nbuffer's pixel staircase. Edges are found from depth (by the full-resolution geometry pass),\nso textures, text and the UI are never blurred, only where one object stands in front of\nanother. Look at a silhouette against a lit wall to compare. CRCGI_EDGE_AA 0 removes its\npasses.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = true;

uniform float EdgeAAQuality <
    ui_category = "Edge Anti-Aliasing (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Silhouette AA Quality (ADV)";
    ui_tooltip = "1 = quality, 0 = performance. Sets how far along an edge it searches (4 to 24 pixels each\nway: longer, shallower staircases get a smooth gradient) and how small a depth step counts\nas a silhouette (3 % down to 1 % of the depth). Only edge pixels pay for the search.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.75;

// ============================================================================
// SECTION: Radiance Cascades
// Cascade layout, rays and steps.
// ============================================================================

uniform int RaysPerCell <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 4; ui_step = 2;
    ui_label = "Rays Per Cell (2 or 4) (ADV)";
    ui_tooltip = "Each probe direction traces this many stratified sub-rays and averages them. More =\nsmoother, steadier cascades (the temporal history smooths further). Cost grows linearly.\n8 rays are not offered: at the default quarter resolution they made the whole effect 40 %\nslower than 4 and the picture no closer to a path-traced one.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform int StepsNear <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3; ui_max = 12;
    ui_label = "Ray Steps: Cascades 1-2 (near) (ADV)";
    ui_tooltip = "Samples per ray in cascades 1 and 2 (the short ones). Each ray only covers its own short\ninterval, so a few are enough. Raise it if thin geometry close to surfaces is missed. Cost\ngrows linearly.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 8;

uniform int StepsFar <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3; ui_max = 12;
    ui_label = "Ray Steps: Cascades 3+ (far) (ADV)";
    ui_tooltip = "Samples per ray in cascades 3 and up (the long ones). Long intervals need more steps to not\nskip thin geometry. Cascades 4 and up take 2 more than this. Cost grows linearly.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 10;

uniform float CascadeReach <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Cascade Reach (screen diagonals) (ADV)";
    ui_tooltip = "How far the farthest cascade reaches, as a fraction of the screen diagonal (so it is\nresolution independent). The cascades from Reach Applies From Cascade onwards are spread\nevenly between the end of the cascade before them and this distance, the earlier cascades\nkeep their natural layout. Lower = the far cascades look at nearer geometry with finer steps\n(steadier). Higher = light from farther across the screen, and more of it (Added Light\nResponse keeps bright places from clipping). Look at Show Single Cascade.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.15;

uniform int AdaptiveRays <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Boost new areas\0Boost new areas, save on stable ones\0";
    ui_label = "Adaptive Ray Count (ADV)";
    ui_tooltip = "Uses the temporal history to decide how many rays a probe needs. Where the surface was\nhidden last frame (its depth or normal does not match, or it has no history yet) the probe\ntraces 4 rays per cell, so newly revealed areas clean up faster. 'Save' also traces one ray\nfewer where the history is settled (about three quarters of Frames Accumulated on the same\nsurface).\nOnly the geometry decides, not the motion match, so image noise never switches a probe\nbetween the two counts. Needs Temporal Accumulation on. Off = Rays Per Cell everywhere.";
#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform int ReachStartCascade <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Reach Applies From Cascade (EXPERT)";
    ui_tooltip = "The first cascade (1 = nearest) that Cascade Reach stretches. Cascades before it keep the\nnatural layout where each interval is 4 times the last. Lower = more cascades share the\nreach (each shorter and denser). Higher = only the last ones are stretched.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 2;

uniform float CascadeOverlap <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5; ui_step = 0.01;
    ui_label = "Cascade Cross-Fade (EXPERT)";
    ui_tooltip = "Each cascade's rays continue this fraction into the next cascade's interval and fade out\nthere while the next one fades in. Removes rings at fixed distances from edges. Costs that\nfraction of extra steps. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.41;

uniform float StartJitterAmount <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Ray Start Jitter (draw distance vs noise) (EXPERT)";
    ui_tooltip = "Each ray's first sample sits at a fixed per-ray offset, so neighbouring rays probe different\nspots and thin or sparse far geometry is found on average. 1 = full offset (most coverage,\nsome pattern noise). 0 = every ray samples mid-step (no pattern noise, misses more). The\npattern is fixed per pixel, so it never flickers.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.4;

uniform float ConeFootprint <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Radiance Cone Blur (EXPERT)";
    ui_tooltip = "Rays sample a blurred copy of the light at a level that matches how wide their cone is at\nthe hit. Softens speckle from small bright lights. Higher = blurrier distant light. 0 = off.\nCascades 3 and up always sample at least a level matching their probe spacing (it keeps far\nlight from flickering on a still picture). Max Cone Blur Mip limits how blurry it may get.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.835;

uniform float MaxConeMip <
    ui_category = "Radiance Cascades (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 5.0;
    ui_label = "Max Cone Blur Mip (EXPERT)";
    ui_tooltip = "The blurriest level the cascades' rays may sample (Radiance Cone Blur and the far cascades'\nminimum level). Lower keeps far light sharper, but noisier and less steady.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5.0;

// ============================================================================
// SECTION: Merge & Gather
// How cascades are merged and read.
// ============================================================================

uniform int DiffuseModel <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Lambert\0Burley\0";
    ui_label = "Diffuse Model (EXPERT)";
    ui_tooltip = "How a surface scatters the light that reaches it. Lambert: the same in every direction.\nBurley: the diffuse model of Disney's principled shader. Seen at a grazing angle (a floor in\nthe distance, the rim of a round object) rough surfaces are up to twice as bright, most\nwhere the light comes from behind the camera, and smooth ones darker; seen head-on the two\nmodels are the same. Worked out once per nearest probe.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float DiffuseRoughness <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Diffuse Roughness (EXPERT)";
    ui_tooltip = "The roughness of an average surface for the Burley model (the image does not hold it).\nHigher = lighter grazing angles, lower = darker ones. Roughness From Detail varies it from\nsurface to surface. Does nothing with Diffuse Model at Lambert.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.7;

uniform float RoughnessDetail <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Roughness From Detail (EXPERT)";
    ui_tooltip = "Estimates each surface's roughness around Diffuse Roughness: fine grain in the picture\n(stone, soil, bark, cloth) and relief finer than a probe make it rougher, an even surface\n(paint, metal, a polished floor) smoother. It is a guess from what the picture shows. 0 =\nevery surface has Diffuse Roughness. Does nothing with Diffuse Model at Lambert.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float GatherSmoothing <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Gather Smoothing (quality) (EXPERT)";
    ui_tooltip = "How the final per-pixel GI reads the cascade probes. 0 = bilinear over 4 probes. Above 0 = a\nwider tent over 16 probes: smoother GI and less blockiness on the probe grid (still\nedge-aware). Costs a few more fetches per pixel.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.155;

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
> = 15.0;

uniform int ProbeWeightMode <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Relative depth + normal\0Surface plane distance\0";
    ui_label = "Probe Edge Weighting (EXPERT)";
    ui_tooltip = "How the merge, gather and structure lookup decide that a neighbouring probe lies on the same\nsurface. Relative depth + normal: depth gap relative to distance times normal agreement.\nSurface plane distance: distance from the receiver's tangent plane, which keeps floors and\nwalls seen at grazing angles smooth. Probe Edge Sharpness scales both.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1;

uniform float ProbeNormalPower <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Probe Normal Agreement Power (EXPERT)";
    ui_tooltip = "Only used with Relative depth + normal weighting. Probes count by their normal agreement\nraised to this. Higher = a probe on a differently facing surface counts for much less\n(sharper creases).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 10.0;

uniform float MergeSharpnessFalloff <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Merge Sharpness Falloff (EXPERT)";
    ui_tooltip = "Makes the merge blend more freely in the coarse far cascades than in the fine near ones:\nProbe Edge Sharpness is divided by 1 plus this times the cascade number. 0 = the same\nsharpness at every cascade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.5;

uniform float MergeHorizon <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "Merge Horizon Cutoff (EXPERT)";
    ui_tooltip = "A parent probe is skipped for a direction that lies closer than this to its horizon. Avoids\nreading grazing directions the parent's surface cannot see. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.16;

uniform int EnergyCarryStart <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Energy Carry From Cascade (EXPERT)";
    ui_tooltip = "The two transfers act on the light of this cascade and every farther one (1 = nearest). 2 =\nfrom the second cascade on. Higher = light from nearby arrives as traced and only light from\nfarther out is carried. Does nothing while both transfers are 1.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 4;

uniform float MergeVisibility <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Merge Visibility Check (EXPERT)";
    ui_tooltip = "When a cascade is merged into the one below, the straight line from the child probe to each\nparent probe is checked against the depth buffer at 3 places. On the coarse cascades each\nplace is a patch a quarter of the spacing wide and counts by the share of it that is\nblocked, so a wall blocks in full, grass and leaves in part, and the floor the probe stands\non never. A parent hidden behind something (a pillar, a wall edge) is down-weighted by up to\nthis much, so light does not leak around corners. 0 = off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.7;

uniform float MergeVisibilityTolerance <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.3; ui_step = 0.005;
    ui_label = "Merge Visibility Tolerance (EXPERT)";
    ui_tooltip = "How far, relative to its depth, a surface must stick out in front of the line between two\nprobes to start blocking it. It blocks more the farther it stands out and fully at 4 times\nthis. Higher = only clear occluders count (less taken away in grass and on bumpy surfaces).\nLower = stricter (the coarse cascades up to 10 % more than the first merge, which keeps this\nvalue). Do not set it much below the depth buffer's own noise. Does nothing while Merge\nVisibility Check is 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.01;

uniform float MergeSkyTolerance <
    ui_category = "Merge & Gather (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.9; ui_step = 0.01;
    ui_label = "Merge Sky Occlusion Tolerance (EXPERT)";
    ui_tooltip = "How much of the sky a place would see may be covered before the cascades take sky light away\nfrom it. The cover is what the merged cascades found (big overhangs, hallways), and at least\nwhat the CTAO found right above the place (eaves, ledges; it needs Broad Range above 0). 0 =\nany cover counts. Higher = only deep cover does, and half-open places get as much sky light\nas open ones. It shows as far as Sky Light Strength does. Does nothing without Sky Light.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.05;

// ============================================================================
// SECTION: Depth Separation
// What blocks rays and which surfaces exchange light.
// ============================================================================

uniform float DepthSeparationLimit <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 20.0;
    ui_label = "Depth Separation Limit";
    ui_tooltip = "A surface only receives bounce from something close to it in depth, measured relative to\ndistance. At this value the bounce has faded to zero, so a character or pole far in front of\na wall no longer tints it. Lower = stricter. 20 = effectively off.\nLong draw distances (a road running to the horizon) need a high value. See also Far Cascade\nSeparation Relax and Foreground-to-Background Block.";
> = 0.35;

uniform float DepthSeparationSoftness <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0;
    ui_label = "Depth Separation Softness (EXPERT)";
    ui_tooltip = "How gradually the bounce fades out before the Depth Separation Limit. 1 = it starts fading\nat 0. A small value = full strength, then a sharp drop near the limit.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float ForegroundBleedBlock <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Foreground-to-Background Block (EXPERT)";
    ui_tooltip = "Extra strictness when the light comes from something closer to the camera than the surface\nreceiving it. 0 = the same limit both ways, 1 = the limit shrinks to 40% for foreground\nemitters. Stops foreground objects from painting the background.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float DepthSeparationFarRelax <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Far Cascade Separation Relax (EXPERT)";
    ui_tooltip = "Light that travels far across the screen usually comes from a surface at a different depth\n(the far end of a street or track), so the Depth Separation Limit rejects far hits much more\noften than near ones and the far cascades lose energy. This raises the limit for the far\ncascades: it is multiplied by 1 plus this times the cascade number. 0 = the same limit in\nevery cascade.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.16;

uniform float DepthTolScaling <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relative Depth Tolerances (long draw distance) (EXPERT)";
    ui_tooltip = "Fixes depth checks on games with a very long far plane (racing, flight, open worlds). Ray\nDepth Drift Limit and the small offsets in the depth comparisons are written in absolute\nlinear depth. When the whole area around the camera sits at depth 0.001-0.05 those values\nare bigger than the geometry there: nothing is separated, and everything near the car looks\nflat.\n1 = every one of them is scaled by the depth of the surface being tested (relative to\nTolerance Reference Depth), so they hold at any distance. 0 = absolute units.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.0;

uniform float DepthTolReference <
    ui_category = "Depth Separation"; ui_category_closed = true;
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
    ui_tooltip = "How far the shader searches for an object's edges in eight directions (along x, y and both\ndiagonals), to measure how thick it is: values 1 to 6 search up to 1, 2, 4, 8, 16 or 32\nfull-resolution pixels. An edge beyond the range counts as lying at its end, so a wider\nobject gets the thickness the range proves (the least it can be), then Object Thickness Cap.\nA longer search measures wider objects exactly and costs more depth reads.";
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
> = 0.015;

uniform float ThinObjectScale <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 8.0;
    ui_label = "GI Object Thickness Scale (EXPERT)";
    ui_tooltip = "Multiplies the measured thickness. Higher = thin objects get a wider hit band (rays hit them\nmore easily). Lower = rays pass behind them more easily.\nThe result is still limited by Object Thickness Cap, so once the measured thickness times\nthis reaches the cap, raising it further changes nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float ObjectThickness <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 1.0;
    ui_label = "Object Thickness Cap (EXPERT)";
    ui_tooltip = "The most thickness a surface is given, as a fraction of its own depth: the upper limit of\nthe measured thickness (Thickness Search Range). The ray's own step and the surface slope\nadd on top of it, and Max Hit Thickness limits the total.\nRaise it if rays pass through thin objects and miss them. Too high and rays hit surfaces\nfrom far behind them (dark halos). If it is equal to or above Max Hit Thickness, Max Hit\nThickness decides and this changes nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.015;

uniform float HitFrontTolerance <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Hit Front Tolerance (EXPERT)";
    ui_tooltip = "How far IN FRONT of a surface, as a fraction of its hit band, a ray may stop and still count\nas a hit. 0 = the ray must be inside the band. Raise it if rays miss grazing surfaces\n(floors seen at a low angle) because they stop just short.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.35;

uniform float HitThicknessCap <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Max Hit Thickness (fraction of depth) (EXPERT)";
    ui_tooltip = "The most any hit band may be thick, as a fraction of the surface's own depth, whatever it is\nmade of (object thickness, the ray's step, the surface slope). It matters for the long steps\nof the far cascades and for anything close to the camera, where the band can grow bigger\nthan the surface's own depth and rays hit the character or the grass next to the camera from\nfar behind, which darkens everything around the player and makes the far cascades splotchy.\nLower = stricter. 1 = effectively off.\nIf Object Thickness Cap plus the ray step is already below this, this changes nothing.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.5;

uniform float FacingCheckIntensity <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Facing Check Intensity (EXPERT)";
    ui_tooltip = "How much a surface that faces away from the ray is dimmed. 0 = off (back-facing hits give\nfull light). 1 = fully respected: the back of a lit surface bounces little light. Very thin\nobjects fade the check out, because their normals are unreliable. Facing Check Steepness and\nFacing Check Bias do nothing at 0.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float FacingCheckSlope <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 8.0;
    ui_label = "Facing Check Steepness (EXPERT)";
    ui_tooltip = "How sharp the front/back test on a hit surface is. Physically a matte surface seen at any\nfront angle gives its full light; the narrow ramp around edge-on only absorbs noise in the\nrebuilt normals. Higher = sharper.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float FacingCheckBias <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Facing Check Bias (EXPERT)";
    ui_tooltip = "Weight of a surface seen exactly edge-on by the ray. 0.5 = halfway through the front/back\nstep.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.65;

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
> = 0.44;

uniform float RayDepthSlope <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.2; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Ray Depth Slope (per screen height) (EXPERT)";
    ui_tooltip = "Only used with the Slope heuristic. How fast a ray recedes (or approaches) as it crosses the\nscreen, relative to the depth it started at: the view-plane height of the screen, 2 x\ntan(vertical FOV / 2). 1.15 matches 60 degrees, 1.68 matches 80, 2.86 matches 110. In a game\nwhose field of view changes, pick a value near the middle of its range: the curve keeps its\nperspective shape, only its rate is off by the ratio. Higher = rays leave the surface plane\nsooner.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

uniform float RayDepthDriftLimit <
    ui_category = "Hit Detection (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 10.0;
    ui_label = "Ray Depth Drift Limit (EXPERT)";
    ui_tooltip = "Caps how far a ray's expected depth may drift from the surface it started on, however far it\ntravels, so long rays cannot leave the depth range of everything on screen. Used by both ray\ndepth models. Games spread depth differently, so very long draw distances may need a\ndifferent value (or Relative Depth Tolerances).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.0;

// ============================================================================
// SECTION: Geometry Reconstruction
// How normals are rebuilt from depth.
// ============================================================================

uniform float SilhouetteAngle <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 30.0;
    ui_label = "Silhouette Angle (degrees) (EXPERT)";
    ui_tooltip = "A depth step between neighbouring pixels that is steeper than a surface this close to\nedge-on counts as a silhouette, not a slope. Higher = more steps count as silhouettes. Used\nby the normals rebuilt from depth (cascades, the full-resolution geometry of the upsample\nand the Occlusion).";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 5.0;

uniform bool SmoothNormals <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_label = "Smoothed Normals (EXPERT)";
    ui_tooltip = "Averages each normal rebuilt from depth with the rebuilt normals of 4 neighbours, for calmer\nGI and Occlusion on rough detail and noisy depth (normal denoising). Applies to the\ncascade-resolution geometry and to the full-resolution geometry of the upsample and the\nOcclusion; thin features keep their camera-facing normal. Off = the normals as rebuilt (no\nextra cost).";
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
> = 1.4;

uniform float NormalSmoothEdgeStop <
    ui_category = "Geometry Reconstruction (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Normal Smoothing Edge Stop (EXPERT)";
    ui_tooltip = "Leaves neighbours that are off this pixel's surface plane out of the normal average. 0 =\nevery neighbour counts (a twig blends with the wall behind it), 1 = full edge stop. Does\nnothing with Smoothed Normals off.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 0.2;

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
> = 2.75;

uniform float UpsampleNormalPower <
    ui_category = "GI Upsample (EXPERT)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Upsample Normal Power (EXPERT)";
    ui_tooltip = "Upsample taps count by their normal agreement raised to this. Higher = sharper at creases.\nDoes nothing with Bilinear.";
#if !CRCGI_EXPERT_MODE
    hidden = true;
#endif
> = 1.055;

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
    ui_tooltip = "Replaces the picture with the cascades' light, to check one stage at a time (times Debug\nGain, on Debug Albedo).\nGI Only / Bounce Only: the light by itself (the first thing to look at while tuning, it\nignores GI Intensity).\nCascade Visibility: the share of rays that reach nothing in any cascade (open sky or the far\nend of the reach), from the GI's own merge.\nGI Before Denoise: the light as gathered, before the accumulation and the denoise.";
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
    ui_tooltip = "Shows ONE cascade on its own interval, with nothing merged in from the farther cascades (1 =\nnearest). Use it to tune Cascade Reach, the ray steps, the per-cascade denoise and the\nfar-cascade accumulation.";
> = 0;

uniform int CascadeDebugMode <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Radiance (interval only)\0Hit Coverage (fraction of rays that hit/blocked)\0Cascade Probes\0";
    ui_label = "Cascade Debug Shows";
    ui_tooltip = "What the single-cascade view shows. Radiance: the light that cascade's rays picked up (times\nDebug Gain). Hit Coverage: the fraction of its rays that hit or were blocked (white =\neverything hit), which shows how much of the screen the cascade actually reaches.\nCascade Probes: where every probe of every cascade sits this frame, as dots over the dimmed\npicture (one colour per cascade, nearest first: white, cyan, green, yellow, magenta, blue,\nsalmon, brown; larger dots for the coarser cascades). A ring instead of a dot is a probe\nthat could not be placed on a solid surface: orange = on a thin feature, red = on the sky or\nbeyond Max GI Distance. With Show Single Cascade set, only that cascade is drawn. Works\nwithout Show Single Cascade.";
> = 0;

uniform int DebugAlbedo <
    ui_category = "Debug"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Black\0White\0";
    ui_label = "Debug Albedo";
    ui_tooltip = "What the light of these views falls on. Black: only the light shows, and black means none.\nWhite: like light on white paper, white means none and every light shows as its colour,\nwhich makes weak and tinted light easier to see.";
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
    ui_tooltip = "Comes before Debug View when both are on.\nOcclusion: the whole darkening factor as the picture gets it (mid grey = none, darker =\noccluded, lighter = lit up by a negative amount).\nCTAO Attenuation: where and how much of the occlusion is taken away, over the dimmed\npicture. Orange = the place is a light source (Emitter Influence: Occlusion), cyan = a thin\nfeature (Thin Feature Rejection), blue = beyond Max Occlusion Distance, dark grey = the\nmiddle of a flat surface, where nothing can occlude and nothing is worked out. The stronger\nthe colour, the more is gone.";
> = 0;

uniform int ShaderDebugView <
    ui_category = "Debug"; ui_category_closed = false;
    ui_text = "\n- Shader -\nMotion, camera, geometry, light sources and the off-screen canvas.";
    ui_type = "combo";
    ui_items = "Off\0Normals\0Normals of the Cascades\0Linear Depth\0Object Thickness (red = thin)\0Motion Flow\0Emitters (sampled light and light sources)\0Field of View Estimate\0Off-Screen Canvas\0Off-Screen Light Only\0";
    ui_label = "Shader View";
    ui_tooltip = "What the shader rebuilds or measures from the picture and the depth buffer. Comes before the\nother two views when several are on.\nNormals: every pixel's normal, rebuilt from depth (x right, y down, z away, times 0.5 plus\n0.5). A flat wall must be one even colour, speckle means the Field of View or depth setup is\noff.\nNormals of the Cascades: the smoothed ones the rays and probes use.\nLinear Depth: the sky must be clearly separate from the terrain (Sky Rejection Depth).\nObject Thickness: red = thin (the measured thickness against Object Thickness Cap).\nMotion Flow: the motion estimate (grey = still, blue = no good match).\nEmitters: what the shader samples light from and what it treats as a light source (grey =\nsampled light, orange = emitter, black = nothing sampled).\nField of View Estimate: a scale of 30 to 150 degrees across the top (white = the estimate,\nblue = the slider, green = measured this frame).\nOff-Screen Canvas: everything it remembers, the visible screen outlined in yellow (dark blue\n= nothing remembered yet). World-space memory is shown from inside its cube: the game's view\nin the middle and nearly everything around it, the edges of the cube in grey.\nOff-Screen Light Only: the GI with every on-screen hit treated as a blocker without light\nand no sky, so only light found in the canvas remains (times Debug Gain).";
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

// ----------------------------------------------------------------------------
// Textures the add-on binds (its compute passes write them)
// ----------------------------------------------------------------------------
texture2D texDenOut : CRCGI_DEN_OUT;        // full resolution: rgb = GI, a = the occlusion's darkening factor
sampler2D sDenOut { Texture = texDenOut; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D texUIMask : CRCGI_UIMASK;         // full resolution: 1 where excluded UI was drawn
sampler2D sUIMask { Texture = texUIMask; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D texStatus : CRCGI_STATUS;         // 1 x 1: r = 1 once the add-on has run this effect's compute passes
sampler2D sStatus { Texture = texStatus; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D texTMState : CRCGI_TM;            // 1 x 1: the tonemapper conversion state (Convert Tonemapper)
sampler2D sTM { Texture = texTMState; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV50_Lum : CRCGI_LUM; // depth orientation readback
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

// ----------------------------------------------------------------------------
// Modules. A module whose master slider is 0 is off: every pass that only it needs returns at once here (discard keeps the target as
// it was), and the compute add-on does not dispatch those passes at all (the same tests are the manifest's pass conditions). The
// geometry passes (motion, full-resolution geometry, Prep) run while the GI or the occlusion is on; with GI Intensity and Occlusion
// Amount both 0 only the tonemapper conversion and the edge anti-aliasing are left. Debug views keep the GI path available. A pass
// that runs after the screen statistics also stops on a picture without depth (a menu, a map, a loading screen: SceneHasDepth).
// ----------------------------------------------------------------------------
bool DebugActive()   { return DebugView != 0 || OcclusionDebugView != 0 || ShaderDebugView != 0 || CascadeDebugLevel > 0 || CascadeDebugMode == 2; }

bool GIOn()          { return Intensity != 0.0 || DebugActive(); }

bool OcclusionOn()   { return OcclusionAmount != 0.0; }

bool EdgeAAOn()      { return EdgeAA && DbgView() == 0 && GBView() == 0; }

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

float3 TonemapAgX(float3 x) { return TonemapAgXP(x, 0); }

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

float3 TonemapGT7(float3 x) { return TonemapGT7P(x, 0.25, 0.444, 1.28); }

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

float3 TonemapHable(float3 x)
{
    float3 v = max(x, 0.0) * 2.0;
    float3 c = (v * (HBL_A * v + HBL_C * HBL_B) + HBL_D * HBL_E) / (v * (HBL_A * v + HBL_B) + HBL_D * HBL_F) - HBL_E / HBL_F;
    return saturate(c * HBL_WHITE_SCALE);
}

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

// Index: 0 Reinhard, 1 ACES filmic, 2 None, 3 ACES 2.0, 4 AgX, 5 Gran Turismo 7, 6 Hable, 7 ACES (Hill), 8 Uchimura.
// TonemapSel / InvToneVecSel: the INPUT side, always with the published settings.
float3 TonemapSel(int mode, float3 x)
{
    if (mode == 0)
        return x / (1.0 + x);
    if (mode == 1)                                                // ACES fit (Narkowicz)
        return saturate(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14));
    if (mode == 3)
        return TonemapACES2(x);
    if (mode == 4)
        return TonemapAgX(x);
    if (mode == 5)
        return TonemapGT7(x);
    if (mode == 6)
        return TonemapHable(x);
    if (mode == 7)
        return TonemapHill(x);
    if (mode == 8)
        return TonemapUchimura(x, 1.0, 0.22, 0.4, 1.33);
    return saturate(x);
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

// The light transport (pickup, rays, bounce, history, the added light) runs in linear light: light adds up in energy, not in the
// encoded values of the image. The work signal's sRGB encoding is taken off where light is picked up and put back in the composite.
float3 WorkToLight(float3 w) { return SRGBToLinear(max(w, 0.0)); }

float3 LightToWork(float3 l) { return LinearToSRGB(max(l, 0.0)); }

// The brightest the composite may reach in the work signal (1 in SDR, the peak in HDR).
float WorkPeak() { return SignalIsHDR() ? LinearToSRGB(float3(HDRPeakNits / HDRPaperWhite, 0, 0)).x : 1.0; }

// Once per frame: x = total gain on the scene light, y = the scene light that stays where it is under Output Contrast.
float4 TMStateCalc()
{
    float gain = 1.0;
    float pivot = 0.18;
    if (ConvertTonemapper)
    {
        float s = exp2(OutputExposure);
        gain = s;
        pivot = 0.18 * s;
        if (MatchMidGrey)
        {
            // Where the Input curve puts mid grey (moved by Input Exposure) ...
            float xm = 0.18 * exp2(InputExposure);
            float target = TonemapSel(GameTonemap, float3(xm, xm, xm)).x;
            // ... and the scene light that lands there on the (tunable) Output curve, found by bisection.
            float lo = log(1.0e-5);
            float hi = log(500.0);
            [loop]
            for (int i = 0; i < 26; i++)
            {
                float mid = 0.5 * (lo + hi);
                float v = exp(mid);
                if (TonemapOutCurve(float3(v, v, v)).x < target)
                    lo = mid;
                else
                    hi = mid;
            }
            float xo = exp(0.5 * (lo + hi));
            gain = (xo / xm) * s;
            pivot = xo * s;
        }
    }
    return float4(gain, pivot, 0.0, 1.0);
}

// The whole tonemapper state (PS_TM): x = gain, y = pivot (TMStateCalc), z = 0, w = display / scene ratio of mid grey on the Input
// Tonemapper (normalises the HDR Light Pickup).
float4 TMStateFull()
{
    float4 st = TMStateCalc();
    st.w = TonemapSel(GameTonemap, float3(0.18, 0.18, 0.18)).x / 0.18;
    st.z = 0.0;
    return st;
}

// The state as the passes read it. The compute build works it out inside the screen statistics (one dispatch less), which run after
// the light pickup, so the passes before them read last frame's: the same values unless a tonemapper setting changed that frame.
// Before the state was first written (the first frame) it is worked out here.
float4 TMState()
{
    float4 st = tex2Dlod(sTM, float4(0.5, 0.5, 0, 0));
#if defined(CRCGI_COMPUTE_KERNEL)
    [branch]
    if (!(st.x > 0.0))
        st = TMStateFull();
#endif
    return st;
}

float3 ConvertTone(float3 c)
{
    float4 st = TMState();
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

// Light added to a pixel the way a display-referred picture takes it. The game's tone curve flattens toward white: the same light that
// lifts a dark wall by a tenth barely moves a bright one. With u = 1 - out / peak the room left below white, the curve's slope is taken as
//   d out / d light = u^s,   s = Added Light Response,
// which is a plain sum for s = 0, the exponential film curve (out = 1 - exp(-x)) for s = 1 and Reinhard (x / (1 + x)) for s = 2, all from
// the pixel's own brightness on. Solved for the whole step:
//   u' = (u^(1-s) - (1-s) a)^(1/(1-s)),   u' = u exp(-a) at s = 1       (a = added light / peak)
// The largest channel of the light sets one factor for all three, so its colour stays; u starts from the pixel's brightness in the
// light's own colour. A channel that is nearly full already is rounded off below the peak instead of clipping.
float3 DisplayResponse(float3 base, float3 light, float peak)
{
    float a = max(light.r, max(light.g, light.b)) / peak;
    if (a <= 1.0e-6 || LightResponse <= 0.0)
        return light;
    float b = dot(base, light) / (max(light.r + light.g + light.b, 1.0e-7) * peak);
    float u = max(1.0 - b, HeadroomFloor);
    float e = 1.0 - LightResponse;
    float left = (abs(e) < 1.0e-3) ? u * exp(-a) : pow(max(pow(u, e) - e * a, 0.0), 1.0 / e);
    float3 add = light * min((u - left) / a, 1.0);
    float3 room = max(peak - base, HeadroomFloor * peak);
    float3 fill = add / room;
    fill *= fill;
    return add / sqrt(sqrt(1.0 + fill * fill));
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
        discard;                                   // no depth (a menu, a map): no silhouettes to blend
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
// Composite. The add-on's kernels computed the GI and the occlusion for every pixel (CRCGI_DEN_OUT: rgb = GI, a = the occlusion's
// darkening factor) and the debug views (the same output); this blends it into the picture. Excluded UI
// (CRCGI_UIMASK) is left as it is. Until the add-on has run (CRCGI_STATUS) the picture passes through unchanged.
// ----------------------------------------------------------------------------
float4 PS_Composite(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    float _keep = 0.0 * (float(FieldOfView) + float(AutoFOV) + float(AutoFOVResponse) + float(AutoFOVStrictness)
                       + float(FogDimsLighting) + float(FogVeilFallback) + float(DarkSurfacesBlock) + float(DarkAreaBoost)
                       + float(DarkAreaThreshold) + float(PickupAfterConversion) + float(HDRPickupBoost) + float(HDRPickupRange)
                       + float(Multibounce) + float(MultibounceAmount) + float(MultibounceAlbedo) + float(MultibounceFromCascade)
                       + float(MultibounceSpread) + float(MultibounceSurfaceMatch) + float(BounceContrast) + float(BouncePivot)
                       + float(BounceMaxGain) + float(SaturationBoost) + float(GITemperature) + float(MergeColorCarry)
                       + float(BlueFilter) + float(BlueFilterHue) + float(BlueFilterWidth) + float(RedFilter)
                       + float(RedFilterHue) + float(RedFilterWidth) + float(GreenFilter) + float(GreenFilterHue)
                       + float(GreenFilterWidth) + float(AlbedoResponse) + float(OcclusionPenumbra) + float(SkyOcclusionTolerance)
                       + float(ContactRadiusTexels) + float(BroadRangeTexels) + float(BroadStrength) + float(OcclusionSurroundTexels)
                       + float(ContactBiasTexels) + float(BitmaskSlices) + float(BitmaskSteps) + float(BroadSteps)
                       + float(BitmaskStepPower) + float(BitmaskThickness) + float(ContactThinRejection) + float(ProcessSkyColor)
                       + float(SkyColorSource) + SkyCustomColor.x + float(SkyBlend) + float(SkySaturation)
                       + float(SkyColorInfluence) + float(SkyOcclusionContrast) + float(SkyMapOn) + float(SkyMapBrightness)
                       + float(SkyVisibilityNorm) + float(SkyEnclosure) + float(SkyDirLow) + float(SkyDirHigh)
                       + float(SkyEdgeFade) + float(GIDistanceCutoff) + float(GIDistanceFadeWidth) + float(OcclusionDistanceCutoff)
                       + float(OcclusionDistanceFadeWidth) + float(MergeEnergyCarry) + float(ProximityCameraDistanceInfluence) + float(HitDistanceFalloff)
                       + float(OffscreenCanvas) + float(CanvasPersistence) + float(CanvasStrength) + float(CanvasSpeedFade)
                       + float(CanvasOcclusion) + float(CanvasLightClear) + float(SurfaceBounceThreshold) + float(PreFilterGamma)
                       + float(PickupBlurTexels) + float(MaxSampleLuminance) + float(RelitBias) + float(RelitReflectance)
                       + float(RelitDetail) + float(RelitDetailRadius) + float(RelitKeepBright) + float(EmitterThreshold)
                       + float(EmitterBoost) + float(EmitterSensitivity) + float(EmitterColorBoost) + float(EmitterBrightnessInfluence)
                       + float(EmitterColorInfluence) + float(EmitterVisibilityInfluence) + float(EmitterOcclusionInfluence) + float(TemporalOn)
                       + float(OcclusionTemporalFrames) + float(OcclusionBlur) + float(OcclusionDepthSharpness) + float(TemporalFrames)
                       + float(TemporalLightGuard) + float(TemporalDepthGuard) + float(MotionRejection) + float(TemporalJitter)
                       + float(FarAccumStart) + float(FarAccumGrowth) + float(FarJitter) + float(DenoiseIterations)
                       + float(DenoiseBlurStrength) + float(DenoiseStep) + float(DenoiseVarianceGuide) + float(DenoiseDepthScale)
                       + float(DenoiseDepthMode) + float(DenoiseDepthSharpness) + float(DenoiseNormalPower) + CascadeBlurNear.x
                       + CascadeBlurFar.x + CascadeEdgeNear.x + CascadeEdgeFar.x + CascadeFramesNear.x
                       + CascadeFramesFar.x + CascadeGuardNear.x + CascadeGuardFar.x + CascadeJitterNear.x
                       + CascadeJitterFar.x + float(Interpolation) + float(InterpolationStage) + InterpolateNear.x
                       + InterpolateFar.x + float(RaysPerCell) + float(StepsNear) + float(StepsFar)
                       + float(CascadeReach) + float(AdaptiveRays) + float(ReachStartCascade) + float(CascadeOverlap)
                       + float(StartJitterAmount) + float(ConeFootprint) + float(MaxConeMip) + float(DiffuseModel)
                       + float(DiffuseRoughness) + float(RoughnessDetail) + float(GatherSmoothing) + float(BilinearDirectionMerge)
                       + float(ProbeDepthSharpness) + float(ProbeWeightMode) + float(ProbeNormalPower) + float(MergeSharpnessFalloff)
                       + float(MergeHorizon) + float(EnergyCarryStart) + float(MergeVisibility) + float(MergeVisibilityTolerance)
                       + float(MergeSkyTolerance) + float(DepthSeparationLimit) + float(DepthSeparationSoftness) + float(ForegroundBleedBlock)
                       + float(DepthSeparationFarRelax) + float(DepthTolScaling) + float(DepthTolReference) + float(SilhouetteSearchSteps)
                       + float(SilhouetteDepthGap) + float(ThinObjectScale) + float(ObjectThickness) + float(HitFrontTolerance)
                       + float(HitThicknessCap) + float(FacingCheckIntensity) + float(FacingCheckSlope) + float(FacingCheckBias)
                       + float(RayDepthModel) + float(PerspectiveLift) + float(RayDepthSlope) + float(RayDepthDriftLimit)
                       + float(SilhouetteAngle) + float(SmoothNormals) + float(NormalSmoothTexels) + float(NormalSmoothEdgeStop)
                       + float(UpsampleMode) + float(UpsampleDepthSharpness) + float(UpsampleNormalPower) + float(DebugAlbedo)
                       + float(DebugGain));
    float4 bb = tex2Dlod(ReShade::BackBuffer, float4(uv, 0, 0));
    if (tex2Dlod(sStatus, float4(0.5, 0.5, 0, 0)).r < 0.5 || tex2Dlod(sUIMask, float4(uv, 0, 0)).r > 0.5)
        return bb + _keep;
    if (DebugView > 0 || OcclusionDebugView > 0 || ShaderDebugView > 0 || CascadeDebugLevel > 0 || CascadeDebugMode == 2)
        return float4(tex2Dlod(sDenOut, float4(uv, 0, 0)).rgb, 1.0) + _keep;

    float3 raw = BackBufferWork(uv);
    float3 original = raw;
    if (ConvertTonemapper && !SignalIsHDR())
        original = ConvertTone(raw);
    float centerDepth = GetLinearDepth(uv);
    // A module that is off was not computed (its passes were not dispatched): its part of CRCGI_DEN_OUT is stale.
    float4 den = (GIOn() || OcclusionOn()) ? tex2Dlod(sDenOut, float4(uv, 0, 0)) : float4(0, 0, 0, 1);
    float3 gi = GIOn() ? den.rgb : float3(0, 0, 0);
    float contactF = OcclusionOn() ? den.a : 1.0;

    if (centerDepth >= SkyDepthThreshold)   // sky: no GI
        return _keep + float4(WorkToOut(TMDitherApply(original, pos.xy)), 1.0);

    float3 added = gi * Intensity;

    // The Occlusion on the game's own image (Occlusion Amount above 0 only): the base is darkened by the clamped factor at 65% strength and
    // the GI is added on top of the darkened base. At 0 or below the base is left exactly as it is.
    float3 base = original;
    if (OcclusionAmount > 0.0)
        base *= lerp(1.0, saturate(contactF), 0.65);
    base = WorkToLight(base);

    // Added light through the display's response (Added Light Response). Highlight Rolloff is the older limit, for a plain sum: it eases the
    // added light toward the headroom left above the pixel, by one factor for all three channels. The response does that job already, so
    // the rolloff fades out as the response comes in, and nothing is compressed twice.
    float peak = WorkToLight(WorkPeak().xxx).x;
    float3 posPart = DisplayResponse(base, max(added, 0.0), peak);
    float3 negPart = min(added, 0.0);
    float3 room = peak - base;
    float headroom = max(max(room.r, max(room.g, room.b)), HeadroomFloor);
    float addedMax = max(posPart.r, max(posPart.g, posPart.b));
    float rolloff = (addedMax > 1.0e-6) ? headroom * (1.0 - exp(-addedMax / headroom)) / addedMax : 1.0;
    added = lerp(posPart, posPart * rolloff, GIHeadroomRolloff * (1.0 - saturate(LightResponse))) + negPart;

    return _keep + float4(WorkToOut(TMDitherApply(LightToWork(base + added), pos.xy)), 1.0);
}

technique CRCGI <
    ui_label = "CRCGI v5.0 (compute)";
    ui_tooltip = "Compensated Radiance Cascade Global Illumination, computed by the CRCGI Compute Offload add-on (DirectX 11, DirectX 12,\n"
                 "Vulkan or OpenGL 4.3+). This effect holds the settings and blends the result into the picture.";
    // the definitions the effect compiled with, checked by the add-on against its kernels (a difference stops the add-on)
    def_CRCGI_RESOLUTION_DIVISOR              = CRCGI_RESOLUTION_DIVISOR;
    def_CRCGI_PROBE_DENSITY                   = CRCGI_PROBE_DENSITY;
    def_CRCGI_CASCADES                        = CRCGI_CASCADES;
    def_CRCGI_CANVAS_MARGIN                   = CRCGI_CANVAS_MARGIN;
    def_CRCGI_SECONDARY_DIVISOR               = CRCGI_SECONDARY_DIVISOR;
    def_CRCGI_OCCLUSION_DIVISOR               = CRCGI_OCCLUSION_DIVISOR;
    def_CRCGI_OCCLUSION_BLUR_STEP             = CRCGI_OCCLUSION_BLUR_STEP;
    def_CRCGI_ADVANCED_SETTINGS               = CRCGI_ADVANCED_SETTINGS;
    def_CRCGI_EXPERT_MODE                     = CRCGI_EXPERT_MODE;
    def_CRCGI_TILE_GEOFULL                    = CRCGI_TILE_GEOFULL;
    def_CRCGI_FUSE_PYRAMID                    = CRCGI_FUSE_PYRAMID;
    def_CRCGI_FUSE_PROBE0                     = CRCGI_FUSE_PROBE0;
    def_CRCGI_FUSE_SKY                        = CRCGI_FUSE_SKY;
    def_CRCGI_PACK_CASCADES                   = CRCGI_PACK_CASCADES;
    def_CRCGI_TILE_EDGE_AA                    = CRCGI_TILE_EDGE_AA;
    def_CRCGI_SHARE_PROBE_DATA                = CRCGI_SHARE_PROBE_DATA;
    def_CRCGI_TILE_FLOW                       = CRCGI_TILE_FLOW;
    def_CRCGI_TILE_ATROUS                     = CRCGI_TILE_ATROUS;
    def_CRCGI_ROW_GROUPS                      = CRCGI_ROW_GROUPS;
    def_CRCGI_FP16                            = CRCGI_FP16;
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

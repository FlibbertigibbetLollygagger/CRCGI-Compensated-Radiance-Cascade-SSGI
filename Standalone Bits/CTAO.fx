#include "ReShade.fxh"

#if __RENDERER__ < 0xa000
    #error "CTAO needs Direct3D 10 or later, OpenGL or Vulkan (the visibility bitmask uses integer bit operations, which Direct3D 9 does not have). Run Direct3D 8 and 9 games through DXVK, with ReShade installed for Vulkan."
#endif

// ----------------------------------------------------------------------------
// Preprocessor definitions (ReShade's "Preprocessor definitions"; the effect reloads when changed)
// ----------------------------------------------------------------------------

#ifndef CTAO_RESOLUTION_DIVISOR
    #define CTAO_RESOLUTION_DIVISOR 4   // geometry resolution: 1 = full, 2 = half, 4 = quarter (default); powers of two
#endif
#ifndef CTAO_OCCLUSION_DIVISOR
    #define CTAO_OCCLUSION_DIVISOR 2      // the Occlusion's bitmask pass, of the screen: 2 (default) = half resolution, 1 = full, 4 = quarter;
                                          // 0 = the effect resolution (follows CTAO_RESOLUTION_DIVISOR)
#endif
#ifndef CTAO_OCCLUSION_BLUR_STEP
    #define CTAO_OCCLUSION_BLUR_STEP 2    // nominal spacing in screen pixels, at least one occlusion texel
#endif
#ifndef CTAO_FP16
    #define CTAO_FP16 0                 // 1 = the compute kernels keep colour and light sums in 16-bit floats where the GPU supports it
#endif
#ifndef BUFFER_COLOR_SPACE
    #define BUFFER_COLOR_SPACE 1         // set by ReShade 5.1+: 1 sRGB, 2 scRGB, 3 HDR10 PQ, 4 HLG
#endif
#ifndef CTAO_ADVANCED_SETTINGS
    #define CTAO_ADVANCED_SETTINGS 0   // 1 = also show the settings tagged (ADV); 0 (default) = hide them (their values still apply)
#endif

uniform int framecount < source = "framecount"; >;

// ============================================================================
// SECTION: Setup
// ============================================================================
uniform float FieldOfView <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 30.0; ui_max = 150.0;
    ui_label = "Vertical Field of View";
    ui_tooltip = "The game's VERTICAL field of view in degrees (convert it if the game only shows a horizontal\none). Positions and normals are rebuilt from depth with it, and every reach and thickness of\nthe Occlusion follows from them.\nCheck it in Debug View > Normals: a flat wall must be one even colour. Speckled or striped\nnormals mean the value is wrong.";
> = 60.0;
uniform int AutoFOV <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "combo";
    ui_items = "Off (use the slider)\0Estimate from camera turns\0";
    ui_label = "Automatic Field of View";
    ui_tooltip = "Measures the field of view from how the picture moves while the camera turns: a turn moves\nthe screen's edges further than its middle, by an amount that depends only on the field of\nview.\nIt starts from Vertical Field of View and follows zooms and FOV changes while the camera\nturns.\nWhile the camera stands still or only moves sideways, and after a camera cut, it keeps the\nlast value it measured. Moving the Vertical Field of View slider starts it again from the\nslider.\nCheck the result in Debug View > Normals.";
> = 1;
uniform float AutoFOVResponse <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Automatic FOV Response (ADV)";
    ui_tooltip = "How quickly the automatic field of view follows a change (a zoom, aiming down sights).\nHigher = follows within fewer frames of turning, but more of each measurement's noise shows.\n0 = it no longer changes once it has settled.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0.8;
uniform float AutoFOVStrictness <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Automatic FOV Strictness (ADV)";
    ui_tooltip = "Which measurements are used at all: one whose own uncertainty is larger than 50 % of the\nvalue (at 0) down to 5 % (at 1) is ignored.\nRaise it if the estimate jumps while things move on screen; lower it if it never moves.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0.4;
uniform float SkyDepthThreshold <
    ui_category = "Setup"; ui_category_closed = false;
    ui_type = "slider"; ui_min = 0.5; ui_max = 1.0; ui_step = 0.0001;
    ui_label = "Sky Rejection Depth";
    ui_tooltip = "Linear depth (0 = camera, 1 = far plane) where the sky starts. Pixels at or beyond it get no\nocclusion and never cast any.\nCheck it in Debug View > Depth: the sky must be clearly separate from the terrain. Too low:\nfar terrain is treated as sky and gets no occlusion. Too high (or the game's depth never\nreaches 1): the edge of the sky gets darkened.\nGames spread depth very differently. With a long draw distance (racing, flight) the horizon\ncan sit at 0.99 or more, so set this just above it (Ctrl+click the slider to type a value\nsuch as 0.9995).";
> = 1.0;

// ============================================================================
// SECTION: HDR & Color Range
// ============================================================================
uniform int HDRInputMode <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Auto (from the game's output format)\0SDR (sRGB)\0HDR scRGB (linear, 1.0 = 80 nits)\0HDR10 (PQ / ST 2084)\0";
    ui_label = "Game Output Signal (ADV)";
    ui_tooltip = "How the game's image is encoded. Auto reads it from ReShade. Set it by hand only if Auto is\nwrong (a washed-out or blown-out picture).\nIn HDR (scRGB or HDR10) the image is decoded to light, darkened there and encoded again, so\nhighlights keep their range.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0;
uniform float HDRPaperWhite <
    ui_category = "HDR & Color Range (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 80.0; ui_max = 500.0; ui_step = 1.0;
    ui_label = "HDR Paper White (nits) (ADV)";
    ui_tooltip = "HDR only. The brightness of a white UI element in the game's HDR settings, in nits. The\nimage matching that follows the motion treats this as 1.0, so match the game's own paper\nwhite or UI brightness setting.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 80.0;

// ============================================================================
// SECTION: CTAO
// ============================================================================
uniform float OcclusionAmount <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Occlusion Amount";
    ui_tooltip = "How much darker places that are more enclosed than their surroundings get (crevices, joints,\ncorners, the foot of an object, the ground under an overhang). Higher = darker; above 1 the\ndarkening keeps deepening (2 = twice the contrast of 1). 0 = off and every occlusion pass\nreturns at once (it costs almost nothing).\nLook at Debug View > Occlusion.";
> = 1.0;
uniform float ImageDarkening <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Image Darkening";
    ui_tooltip = "How much of the Occlusion reaches the picture. CRCGI darkens the game's image by 65 % of its\nOcclusion and lets its GI do the rest; CTAO has no GI, so the default is the whole\nOcclusion. 0.65 matches what CRCGI does to the image alone.";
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
    ui_label = "Sky Occlusion Tolerance (ADV)";
    ui_tooltip = "Overhangs, arches, eaves and ladders above a place (what the broad stage finds on the side\nof each slice that points up) shade it from the sky, on top of the contact occlusion. This\nis how much of the sky above may be blocked before that starts: 0 = any overhang shades,\nhigher = only deep cover does. It follows Occlusion Amount and the Sky Occlusion Contrast\ncurve, and needs Broad Range above 0.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0.05;
uniform float ContactRadiusTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0; ui_step = 0.05;
    ui_label = "Contact Radius (texels) (ADV)";
    ui_tooltip = "How far the crisp contact stage reaches around each place, in effect texels (the same at\nevery screen resolution). It reads the full-resolution depth, so joints, cracks and the line\nwhere objects touch stay sharp. The broad stage starts where this ends.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 3.0;
uniform float BroadRangeTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 64.0; ui_step = 0.25;
    ui_label = "Broad Range (texels) (ADV)";
    ui_tooltip = "Extra range in effect texels beyond Contact Radius. Geometric steps read front depth and\nsilhouette thickness together. Sparse steps can miss fine occluders. Set to 0 for contact\nonly.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 24.0;
uniform float BroadStrength <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Broad Strength (ADV)";
    ui_tooltip = "How much the broad stage's occluders count against the contact stage's. 1 = the same weight;\nlower = soft, light grounding with crisp contact; higher = heavier architectural occlusion\n(above 1 an occluder found far away counts more than its share of the sky it covers). Does\nnothing while Broad Range is 0.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 1.0;
uniform float OcclusionSurroundTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 8.0; ui_step = 0.05;
    ui_label = "Occlusion Surround (texels) (ADV)";
    ui_tooltip = "The size of the area each place is compared with, in effect texels: only places more\nenclosed than their surroundings darken, so a flat floor stays as bright as it is while the\ncorner where it meets a wall darkens. Small = tight joints and cracks only. Larger =\nocclusion at the foot of objects too. Cost does not depend on it.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 1.2;
uniform float ContactBiasTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Contact Depth Bias (texels) (ADV)";
    ui_tooltip = "How far off its surface each place is lifted before it looks around, in effect texels. Too\nlow: flat surfaces occlude themselves (speckle, stripes on slopes). Too high: shallow\ncrevices vanish. Raise it if flat walls look dirty in Debug View > Occlusion.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 1.0;
uniform int BitmaskSlices <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 4;
    ui_label = "Contact Slices (ADV)";
    ui_tooltip = "Each slice samples both directions. The rotation varies spatially and stays fixed between\nframes. Higher values reduce directional noise and cost more.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 1;
uniform int BitmaskSteps <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 16;
    ui_label = "Contact Steps (ADV)";
    ui_tooltip = "Full-resolution depth samples per direction of a slice in the contact stage (twice this per\nslice). More = small occluders are missed less often, cost grows with it.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 4;
uniform int BroadSteps <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 8;
    ui_label = "Broad Steps (ADV)";
    ui_tooltip = "Samples per direction beyond Contact Radius. More steps reduce gaps between samples and\nincrease cost.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 8;
uniform float BitmaskStepPower <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Contact Step Spacing (ADV)";
    ui_tooltip = "1 = the contact stage's samples are evenly spaced over Contact Radius; higher = packed near\nthe place and spread out further away (finer contact, coarser reach).";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 1.15;
uniform float BitmaskThickness <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Occlusion Thickness Scale (ADV)";
    ui_tooltip = "Scales the capped silhouette thickness in both occlusion stages (measured by the geometry\npass). At 0 the masks are empty.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0.2;

// ============================================================================
// SECTION: Range & Falloff
// ============================================================================
uniform float OcclusionDistanceCutoff <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.5;
    ui_label = "Max Occlusion Distance (linear depth)";
    ui_tooltip = "Linear depth where the Occlusion has fully faded out. Pixels farther than this get no\nocclusion, and the occlusion pass skips them (it costs nothing there). Lower it so the\nocclusion blends into the distance instead of darkening fog and haze. Values above 1 never\ncut anything. Look at Debug View > Depth to see where your scene falls.\nOcclusion Distance Fade Width sets how gradual the fade is.";
> = 1.0;
uniform float OcclusionDistanceFadeWidth <
    ui_category = "Range & Falloff"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "Occlusion Distance Fade Width (ADV)";
    ui_tooltip = "Width of the fade before Max Occlusion Distance, as a fraction of it. 0 = hard cut, 0.5 =\nfades over the last half. Wider = the occlusion thins out more gradually with distance.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0.5;

// ============================================================================
// SECTION: Emitters
// ============================================================================
uniform float EmitterThreshold <
    ui_category = "Emitters (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.0;
    ui_label = "Emitter Threshold (ADV)";
    ui_tooltip = "Brightness above which a surface counts as a light source (an emitter) and gets Emitter\nBoost. Look at Shader View > Emitters: orange pixels are what the shader treats as emitters.\nRaise the threshold until only real lamps, fire and sunlit spots are orange, lower it if\nlamps are not.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0.18;
uniform float EmitterOcclusionInfluence <
    ui_category = "Emitters (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Emitter Influence: Occlusion (ADV)";
    ui_tooltip = "How much being an emitter keeps a surface out of the CTAO. 1 = light sources get no\nocclusion (a lamp shines whatever stands around it). 0 = they are occluded like any other\nsurface.\nWhere an emitter is more than half free of occlusion its Broad Steps are not taken, and\nwhere nothing would be left the mask is not built, so bright places also cost less. Look at\nCTAO View > CTAO Attenuation.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0.5;

// ============================================================================
// SECTION: Denoising
// ============================================================================
uniform bool TemporalOn <
    ui_category = "Denoising"; ui_category_closed = true;
    ui_label = "Temporal Accumulation";
    ui_tooltip = "Blends the Occlusion (never the game image) with previous frames, moved with the motion and\nrejected where depth disagrees. Off = every frame stands alone and the Occlusion is noisier\n(Occlusion Blur still works).";
> = true;
uniform float OcclusionTemporalFrames <
    ui_category = "Denoising"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 64.0; ui_step = 0.5;
    ui_label = "Occlusion Frames Accumulated (ADV)";
    ui_tooltip = "About how many frames the Occlusion's history represents.\n1 = no history. Higher = steadier occlusion, but longer trails behind moving objects. The\nhistory is held inside the range of this frame's neighbours on the same surface, so it never\ndrifts far. Needs Temporal Accumulation.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 8.0;
uniform float OcclusionBlur <
    ui_category = "Denoising"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Occlusion Blur (ADV)";
    ui_tooltip = "Blends the depth-aware separable filter. At 0 only temporal filtering and the surround\nremain. Above 1 the outer taps spread farther.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 1.25;
uniform float OcclusionDepthSharpness <
    ui_category = "Denoising"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 4.0; ui_step = 0.05;
    ui_label = "Occlusion Depth Sharpness (ADV)";
    ui_tooltip = "How strictly the Occlusion blur stays on the texel's own surface.\nHigher = it stops at smaller depth steps (less smoothing across bumps and creases). Lower =\nmore smoothing across them.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0.3;

// ============================================================================
// SECTION: Depth Separation
// ============================================================================
uniform float DepthTolScaling <
    ui_category = "Depth Separation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relative Depth Tolerances (long draw distance) (ADV)";
    ui_tooltip = "Fixes depth checks on games with a very long far plane (racing, flight, open worlds). The\nsmall offsets in the depth comparisons (the thickness search, the contact tests) are written\nin absolute linear depth. When the whole area around the camera sits at depth 0.001-0.05\nthose values are bigger than the geometry there: nothing is separated, and everything near\nthe car looks flat.\n1 = every one of them is scaled by the depth of the surface being tested (relative to\nTolerance Reference Depth), so they hold at any distance. 0 = absolute units.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0.0;
uniform float DepthTolReference <
    ui_category = "Depth Separation (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.001; ui_max = 1.0; ui_step = 0.001;
    ui_label = "Tolerance Reference Depth (ADV)";
    ui_tooltip = "The linear depth at which the depth checks keep exactly the value on their own sliders while\nRelative Depth Tolerances is above 0. Nearer surfaces get proportionally smaller tolerances,\nfarther ones larger. Set it to the depth where your slider values already look right (the\ntypical depth around the car or the camera). Does nothing while Relative Depth Tolerances is\n0.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0.001;

// ============================================================================
// SECTION: Hit Detection
// ============================================================================
uniform int SilhouetteSearchSteps <
    ui_category = "Object Thickness (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 6;
    ui_label = "Thickness Search Range (ADV)";
    ui_tooltip = "How far the shader searches for an object's edges in eight directions (along x, y and both\ndiagonals), to measure how thick it is: values 1 to 6 search up to 1, 2, 4, 8, 16 or 32\nfull-resolution pixels. An edge beyond the range counts as lying at its end, so a wider\nobject gets the thickness the range proves (the least it can be), then Object Thickness Cap.\nA longer search measures wider objects exactly and costs more depth reads.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 6;
uniform float SilhouetteDepthGap <
    ui_category = "Object Thickness (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.2;
    ui_label = "Thickness Silhouette Gap (ADV)";
    ui_tooltip = "How far behind the object (relative to its depth, and to its own surface plane) a pixel must\nbe to count as the object's edge. Lower finds subtler edges but starts mistaking steep\nslopes and depth noise for edges. Higher only finds clear edges.";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0.015;
uniform float ObjectThickness <
    ui_category = "Object Thickness (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 1.0;
    ui_label = "Object Thickness Cap (ADV)";
    ui_tooltip = "The most thickness a surface is given, as a fraction of its own depth: the upper limit of\nthe measured thickness (Thickness Search Range).\nRaise it if light passes behind objects that should block it (a wall or a pillar with too\nlittle occlusion). Too high and objects shade surfaces far behind them (dark halos).";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 0.015;

// ============================================================================
// SECTION: Geometry Reconstruction
// ============================================================================
uniform float SilhouetteAngle <
    ui_category = "Geometry Reconstruction (ADV)"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 30.0;
    ui_label = "Silhouette Angle (degrees) (ADV)";
    ui_tooltip = "A depth step between neighbouring pixels that is steeper than a surface this close to\nedge-on counts as a silhouette, not a slope. Higher = more steps count as silhouettes. Used\nby the normals rebuilt from depth (the effect-resolution geometry and the full-resolution\nnormal of the Occlusion).";
#if !CTAO_ADVANCED_SETTINGS
    hidden = true;
#endif
> = 5.0;

// ============================================================================
// SECTION: GI Upsample
// ============================================================================
uniform int CTAODebugView <
    ui_category = "Debug"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Occlusion\0Thickness\0Normals\0Depth\0Motion\0Raw visibility\0";
    ui_label = "Debug View";
    ui_tooltip = "Occlusion: the factor on the picture (mid grey = no change, darker = occluded).\nThickness: the measured chord thickness (red = thin, so light passes behind it).\nNormals: the full-resolution normal.\nDepth: the linear depth the effect reads (check the depth buffer here first).\nMotion: the motion estimate the history follows (grey = still, blue = rejected).\nRaw visibility: this frame's Occlusion before its filter (white = open).";
> = 0;

// ----------------------------------------------------------------------------
// CRCGI settings the Occlusion's geometry and motion code reads that belong to CRCGI's GI: fixed at CRCGI's defaults
// ----------------------------------------------------------------------------
static const float ContactThinRejection = 0.5;
static const float EmitterSensitivity = 0.55;
static const float FogDimsLighting = 1.0;
static const bool FogVeilFallback = true;
static const float NormalSmoothEdgeStop = 0.2;
static const float NormalSmoothTexels = 1.4;
static const float SkyOcclusionContrast = 2.4;
static const bool SmoothNormals = true;
static const float ThinObjectScale = 1.0;
#define CTAO_EDGE_AA 0                // CRCGI's edge anti-aliasing belongs to its composite
#define RC_HALF_W   (BUFFER_WIDTH / CTAO_RESOLUTION_DIVISOR)
#define RC_HALF_H   (BUFFER_HEIGHT / CTAO_RESOLUTION_DIVISOR)
#if (CTAO_OCCLUSION_DIVISOR > 0)
    #define CT_DIV  CTAO_OCCLUSION_DIVISOR
#endif
#if !(CTAO_OCCLUSION_DIVISOR > 0)
    #define CT_DIV  CTAO_RESOLUTION_DIVISOR
#endif
#define CT_W        (BUFFER_WIDTH / CT_DIV)
#define CT_TILES_W  ((RC_HALF_W + 7) / 8)
#define CT_TILES_H  ((RC_HALF_H + 7) / 8)
#define CT_H        (BUFFER_HEIGHT / CT_DIV)
#if (BUFFER_WIDTH >= 2)
    #define GEO_W   (BUFFER_WIDTH / 2)
#endif
#if !(BUFFER_WIDTH >= 2)
    #define GEO_W   1
#endif
#if (BUFFER_HEIGHT >= 2)
    #define GEO_H   (BUFFER_HEIGHT / 2)
#endif
#if !(BUFFER_HEIGHT >= 2)
    #define GEO_H   1
#endif
#define RC_PI       3.14159265359
static const float2 RC_SIZE      = float2(RC_HALF_W, RC_HALF_H);
static const int2   RC_MAX_TEXEL = int2(RC_HALF_W - 1, RC_HALF_H - 1);
static const float  RC_DIV       = CTAO_RESOLUTION_DIVISOR;    // full-res pixels per cascade texel
static const float2 CT_SIZE      = float2(CT_W, CT_H);          // occlusion bitmask buffer (the Occlusion)
static const float  CT_PX        = CT_DIV;                       // full-res pixels per contact texel
static const float3 LUMA         = float3(0.2126, 0.7152, 0.0722);
#if (CTAO_FP16 && defined(CTAO_COMPUTE_KERNEL))
    #define rc_float  min16float
#endif
#if (CTAO_FP16 && defined(CTAO_COMPUTE_KERNEL))
    #define rc_float2 min16float2
#endif
#if !(CTAO_FP16 && defined(CTAO_COMPUTE_KERNEL))
    #define rc_float  float
#endif
#if !(CTAO_FP16 && defined(CTAO_COMPUTE_KERNEL))
    #define rc_float2 float2
#endif
bool OcclusionOn()   { return (OcclusionAmount != 0.0 && ImageDarkening > 0.0) || CTAODebugView == 6 || (CTAODebugView == 1 && OcclusionAmount != 0.0); }
bool GeometryOn()    { return OcclusionOn() || CTAODebugView != 0; }
texture2D CTAO_GeoN { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sGeoN { Texture = CTAO_GeoN; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CTAO_Thin { Width = RC_HALF_W; Height = RC_HALF_H; Format = R8; };
sampler2D sThin { Texture = CTAO_Thin; };
texture2D CTAO_Lum { Width = 1; Height = 1; Format = RGBA16F; };            // screen average brightness (log average of the surfaces in view)
sampler2D sLum { Texture = CTAO_Lum; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CTAO_Luma     { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 4; };   // rgb = Y Co Cg of the image
texture2D CTAO_LumaPrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 4; };   // rgb = Y Co Cg, previous frame
sampler2D sLuma     { Texture = CTAO_Luma; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; };
sampler2D sLumaPrev { Texture = CTAO_LumaPrev; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; };
texture2D CTAO_Flow3 { Width = RC_HALF_W / 8; Height = RC_HALF_H / 8; Format = RGBA16F; };
texture2D CTAO_Flow2 { Width = RC_HALF_W / 4; Height = RC_HALF_H / 4; Format = RGBA16F; };
texture2D CTAO_Flow1 { Width = RC_HALF_W / 2; Height = RC_HALF_H / 2; Format = RGBA16F; };
texture2D CTAO_Flow0 { Width = RC_HALF_W;     Height = RC_HALF_H;     Format = RGBA16F; };
sampler2D sFlow3 { Texture = CTAO_Flow3; };
sampler2D sFlow2 { Texture = CTAO_Flow2; };
sampler2D sFlow1 { Texture = CTAO_Flow1; };
sampler2D sFlow0 { Texture = CTAO_Flow0; };
texture2D CTAO_GeoPrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sGeoPrev { Texture = CTAO_GeoPrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CTAO_Pyr2 { Width = RC_HALF_W / 4; Height = RC_HALF_H / 4; Format = RG16F; };
sampler2D sPyr2 { Texture = CTAO_Pyr2; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CTAO_GeoFull { Width = GEO_W; Height = GEO_H; Format = RGBA16F; };
sampler2D sGeoFull { Texture = CTAO_GeoFull; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CTAO_ContactAcc  { Width = CT_W; Height = CT_H; Format = RGBA16F; };   // x = visibility, y = depth, z = occluder distance (pixels), w = thin mark
sampler2D sContactAcc     { Texture = CTAO_ContactAcc;  MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CTAO_ContactTiles { Width = CT_TILES_W; Height = CT_TILES_H; Format = RGBA32F; };
texture2D CTAO_ContactFlat  { Width = CT_TILES_W; Height = CT_TILES_H; Format = R8; };
sampler2D sContactTiles   { Texture = CTAO_ContactTiles; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sContactFlat    { Texture = CTAO_ContactFlat;  MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CTAO_ContactTemporal { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactTemporal { Texture = CTAO_ContactTemporal; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
texture2D CTAO_ContactHist { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactHist    { Texture = CTAO_ContactHist; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CTAO_ContactT1 { Width = CT_W; Height = CT_H; Format = RGBA16F; };
texture2D CTAO_ContactT2 { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactT1      { Texture = CTAO_ContactT1;   MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sContactT2      { Texture = CTAO_ContactT2;   MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#define CAM_GRID_W 16   // the CamSamples texture size below
#define CAM_GRID_H 9
texture2D CTAO_CamSamples   { Width = 16; Height = 9; Format = RGBA32F; };
sampler2D sCamSamples { Texture = CTAO_CamSamples; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// One texel of CamSamples: xy = the motion; z = the place in the point's cell it was measured at (0-24, a 5 x 5 grid; a cell's middle is
// often a flat wall or the sky, with a corner to lock onto next to it) in front of the decimal point and its weight behind it; w = the
// direction the picture changes most in there (an angle, 0-255 for half a turn) in front of the point, and how well the motion is
// known across that direction compared with along it behind it: 1 = a corner or texture, 0 = an edge, which can slide along itself.
// Returns the place on screen of grid point g; s.z becomes the weight, n the direction (pixels), across the share.
float2 CamPoint(float2 g, inout float4 s, out float2 n, out float across)
{
    float k = floor(s.z);
    s.z -= k;
    float a = floor(s.w);
    across = s.w - a;
    n = float2(cos(a * (3.14159265 / 256.0)), sin(a * (3.14159265 / 256.0)));
    return g + (float2(k - 5.0 * floor(k / 5.0), floor(k / 5.0)) - 2.0) / (5.0 * float2(CAM_GRID_W, CAM_GRID_H));
}
texture2D CTAO_CamState     { Width = 6; Height = 1; Format = RGBA32F; };
texture2D CTAO_CamStatePrev { Width = 6; Height = 1; Format = RGBA32F; };
sampler2D sCamState     { Texture = CTAO_CamState;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCamStatePrev { Texture = CTAO_CamStatePrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
float GetLinearDepth(float2 uv)
{
    return ReShade::GetLinearizedDepth(uv);
}
float4 CamStateAt(int i) { return tex2Dlod(sCamState, float4((float(i) + 0.5) / 6.0, 0.5, 0, 0)); }
// The motion search (Flow0) moves in whole steps of 2 pixels, so a sub-pixel shift of the whole picture (the jitter of TAA, DLSS or
// FSR when it reaches ReShade unresolved, or what is left of a slow pan) never reaches it. Every history lookup adds the measured
// shift (CamMotion, texel 5): where this pixel was last frame = uv - (motion + shift) * pixel size.
float2 JitterDelta() { return CamStateAt(5).xy; }
float2 HistoryUV(float2 uv, float2 flow) { return uv - (flow + JitterDelta()) * ReShade::PixelSize; }
// What reads the camera motion's nine-unknown fit: the automatic field of view (and its debug view).
bool CamNeeded() { return AutoFOV != 0; }
// NaN / Inf guard, checked on the bits so no compiler can fold it away.
bool IsBad(float3 v) { return any((asuint(v) & 0x7F800000u) == 0x7F800000u); }
float DepthTolScale(float z)
{
    return lerp(1.0, max(z, 1.0e-5) / DepthTolReference, DepthTolScaling);
}
float RelDepth(float a, float b)
{
    float m = min(a, b);
    return abs(a - b) / (m + 0.02 * DepthTolScale(m));
}
float3 SRGBToLinear(float3 c) { return (c <= 0.04045) ? c / 12.92 : pow(abs((c + 0.055) / 1.055), 2.4); }
float3 LinearToSRGB(float3 c) { return (c <= 0.0031308) ? c * 12.92 : 1.055 * pow(abs(c), 1.0 / 2.4) - 0.055; }
// How much a surface of display luminance lum counts as a light source (0..1).
float EmitterFactor(float lum)
{
    float range = max(EmitterThreshold / EmitterSensitivity, 0.01);
    return smoothstep(EmitterThreshold, EmitterThreshold + range * 0.5, lum);
}
// The Occlusion's own draw distance, the same fade as the GI's with its own two settings.
float GetOcclusionDistanceFade(float depth)
{
    float cutoff = OcclusionDistanceCutoff;
    float fadeStart = cutoff * (1.0 - OcclusionDistanceFadeWidth);
    return 1.0 - smoothstep(fadeStart, cutoff, depth);
}
// This frame's screen statistics (PS_LumStats, run before the passes that call this): loads the automatic depth tolerance for the
// calling pass and returns false on a flat picture (a loading screen, a map, a menu: no depth anywhere on screen), where the GI and
// the Occlusion switch off for the frame and the image is left as it is. A debug view keeps everything running.
bool SceneHasDepth()
{
    return true;
}
#if (defined(CTAO_COMPUTE_KERNEL))
// Without a fog capture profile (mask flag 512): far-ish places where depth varies a lot while brightness barely does are taken
// for a fog or haze veil. 0..1. Off in dark pictures, where everything has little contrast.
float EstimateFogVeil(float2 uv, float z)
{
    if (!FogVeilFallback || (CTAO_UIMaskFlags & 512u) != 0u || FogDimsLighting <= 0.0 || z <= 0.12 || z >= SkyDepthThreshold)
        return 0.0;
    float2 range = tex2Dlod(sPyr2, float4(uv, 0, 0)).xy;               // min, max depth around
    float spread = (range.y - range.x) / max(range.y, 1.0e-4);
    float mean = tex2Dlod(sLuma, float4(uv, 0, 2)).r;
    float contrast = abs(tex2Dlod(sLuma, float4(uv, 0, 0)).r - mean) / (mean + 0.05);   // luma (the Y of YCoCg)
    float lit = smoothstep(0.08, 0.2, tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x);
    return smoothstep(0.15, 0.5, spread) * (1.0 - smoothstep(0.03, 0.12, contrast)) * lit;
}
#endif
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
float  LumToLight(float w)   { return SRGBToLinear(max(w, 0.0).xxx).x; }
float SliderTanHalf() { return tan(clamp(FieldOfView, 30.0, 150.0) * (RC_PI / 360.0)); }
// tan of half the field of view (x horizontal, y vertical): the slider's, or the automatic estimate when that is on.
float2 TanHalf()
{
    float t = SliderTanHalf();
    if (AutoFOV != 0)
    {
        float e = CamStateAt(0).x;
        if (e > 0.05)
            t = e;
    }
    return float2(t * BUFFER_ASPECT_RATIO, t);
}
float3 ViewPos(float2 uv, float z) { return float3((uv * 2.0 - 1.0) * TanHalf() * z, z); }
// Same as ViewPos with TanHalf() passed in, for loops that call it many times.
float3 ViewPosT(float2 uv, float z, float2 th) { return float3((uv * 2.0 - 1.0) * th * z, z); }
float  PixelAngle()                { return 2.0 * TanHalf().y / float(BUFFER_HEIGHT); }
float  PixelAngleT(float2 th)          { return 2.0 * th.y / float(BUFFER_HEIGHT); }
float  TexelSizeFull(float z)      { return z * PixelAngle(); }
float2 OctEncode(float3 n)
{
    n = float3(n.xy, -n.z) / (abs(n.x) + abs(n.y) + abs(n.z));   // camera-facing normals land mid-square
    float2 s = float2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
    return (n.z >= 0.0) ? n.xy : (1.0 - abs(n.yx)) * s;
}
float3 OctDecode(float2 e)
{
    float3 n = float3(e, 1.0 - abs(e.x) - abs(e.y));
    float t = saturate(-n.z);
    n.xy += float2(n.x >= 0.0 ? -t : t, n.y >= 0.0 ? -t : t);
    n = normalize(n);
    return float3(n.xy, -n.z);
}
// The screen pixel GeoFull texel t stands for: the pixel under the texel's centre (exact integer arithmetic, so every pass agrees).
int2 GeoSource(int2 t) { return ((2 * t + 1) * int2(BUFFER_WIDTH, BUFFER_HEIGHT)) / (2 * int2(GEO_W, GEO_H)); }
// How far the screen point P (view space, depth z) lies from the surface of GeoFull texel g at texel t, in multiples of the depth
// tolerance (below 1 = the same surface). The distance is taken from the texel's tangent plane, so a slanted floor matches its
// neighbours while a twig in front of a wall does not.
float GeoFullMiss(float4 g, int2 t, float3 P, float z)
{
    float2 su = (float2(GeoSource(t)) + 0.5) / float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    float3 n = OctDecode(g.xy);
    float tol = max(2.0 * TexelSizeFull(z), 0.004 * z);
    return abs(dot(P - ViewPos(su, g.w), n)) / tol;
}
// Full-resolution normal (xyz) and thin flag (w) at screen position u of depth z. GeoFull holds 1 of every 2 pixels per axis: the
// nearest texel is used when it lies on this pixel's surface, else the best of the 4 around; a pixel that matches none of them is a
// feature narrower than the texels (a wire, a twig, a gap between leaves) and is treated as thin, facing the camera, as the
// geometry pass treats thin pixels.
float4 GeoFullAtZ(float2 u, float z)
{
    const float2 gs = float2(GEO_W, GEO_H);
    int2 t0 = clamp(int2(u * gs), int2(0, 0), int2(GEO_W - 1, GEO_H - 1));
    float4 g = tex2Dlod(sGeoFull, float4((float2(t0) + 0.5) / gs, 0, 0));
    if (z >= SkyDepthThreshold)
        return float4(OctDecode(g.xy), g.z);
    float3 P = ViewPos(u, z);
    [branch]
    if (GeoFullMiss(g, t0, P, z) > 1.0)
    {
        int2 i0 = int2(floor(u * gs - 0.5));
        float best = 1.0e9;
        float4 gb = g;
        [unroll]
        for (int k = 0; k < 4; k++)
        {
            int2 t = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), int2(GEO_W - 1, GEO_H - 1));
            float4 gk = tex2Dlod(sGeoFull, float4((float2(t) + 0.5) / gs, 0, 0));
            float m = (gk.w < SkyDepthThreshold) ? GeoFullMiss(gk, t, P, z) : 1.0e9;
            if (m < best)
            {
                best = m;
                gb = gk;
            }
        }
        if (best > 1.0)
            return float4(-normalize(P), 1.0);
        g = gb;
    }
    return float4(OctDecode(g.xy), g.z);
}
float4 GeoFullAt(float2 u) { return GeoFullAtZ(u, GetLinearDepth(u)); }
// View-space normal at one full-res pixel. Axes: x right, y DOWN the screen, z away from the
// camera; camera-facing surfaces have negative z. The smaller one-sided depth difference is used per
// axis; a step steeper than the silhouette angle is an edge, and if even the smaller side is an edge
// (silhouette on both sides, a twig) the surface is assumed to face the camera on that axis.
// Normal rebuilt from depth only, by a robust plane fit over a (2R+1) x (2R+1) window of full-resolution depth taps (spacing 'stride'
// pixels). The plane z = z0 + a x + b y (x, y in pixels) is fitted by two rounds of re-weighted least squares: the first round's
// weights come from the smaller one-sided slope (the side of a depth step that still lies on the surface), the second from each tap's
// residual to that plane, so a tap on another surface (a silhouette, a twig in front of a wall) has no say. This averages out the
// quantisation and texture noise of the depth buffer.
// edge = a slope steeper than the silhouette angle was met; that axis then assumes a surface facing the camera.
// The taps of the fit: dz[(j + 2) * 5 + (i + 2)] = depth at (i, j) x stride pixels minus zc, for |i|, |j| <= R (the rest 0).
void ReconNormalTaps(float2 uv, float zc, int R, float stride, out float dz[25])
{
    float2 px = ReShade::PixelSize;
    [unroll]
    for (int j = -2; j <= 2; j++)
    {
        [unroll]
        for (int i = -2; i <= 2; i++)
        {
            dz[(j + 2) * 5 + (i + 2)] = 0.0;
            if (abs(i) <= R && abs(j) <= R && (i != 0 || j != 0))
                dz[(j + 2) * 5 + (i + 2)] = GetLinearDepth(uv + float2(float(i), float(j)) * stride * px) - zc;
        }
    }
}
// The fit itself, on taps already read (ReconNormalTaps).
float3 NormalFromPlane(float2 uv, float3 position, float w, float a, float b, out bool edge)
{
    // Projected planes are affine in 1/z. The slopes are measured per screen pixel.
    float2 halfTangent = TanHalf();
    float2 ndc = uv * 2.0 - 1.0;
    float2 gradient = float2(a * BUFFER_WIDTH, b * BUFFER_HEIGHT) * 0.5;
    float3 plane = float3(gradient / halfTangent, w - dot(gradient, ndc));
    float3 toCamera = -normalize(position);
    float3 normal = dot(plane, plane) > 1e-20 ? normalize(plane) : toCamera;
    normal *= dot(normal, toCamera) < 0.0 ? -1.0 : 1.0;
    float limit = sin(SilhouetteAngle * (RC_PI / 180.0));
    float blend = 1.0 - smoothstep(0.5 * limit, limit, dot(normal, toCamera));
    edge = blend > 0.0;
    return normalize(lerp(normal, toCamera, blend));
}
float3 ReconNormalFromTaps(float2 uv, float zc, float tanSil, int R, float stride, float dz[25], out bool edge)
{
    float3 pc = ViewPos(uv, zc);
    float w0 = rcp(zc);
    float tau = max(0.004 * w0, 2.0e-5 * w0 * w0);
    // Unrolled, and only the taps the fit reads: every index is a constant, so the taps stay in registers (a loop over the array
    // would index it at run time, which puts the whole array in slow local memory on some GPUs).
    [unroll]
    for (int tj = -2; tj <= 2; ++tj)
    {
        [unroll]
        for (int ti = -2; ti <= 2; ++ti)
        {
            if (abs(ti) <= R && abs(tj) <= R)
                dz[(tj + 2) * 5 + (ti + 2)] = rcp(max(zc + dz[(tj + 2) * 5 + (ti + 2)], 1e-4)) - w0;
        }
    }

    // First guess: the smaller one-sided slope per axis (depth change per pixel).
    float sxr =  dz[13] / stride;
    float sxl = -dz[11] / stride;
    float syd =  dz[17] / stride;
    float syu = -dz[7]  / stride;
    float a = (abs(sxr) < abs(sxl)) ? sxr : sxl;
    float b = (abs(syd) < abs(syu)) ? syd : syu;

    [unroll]
    for (int it = 0; it < 2; it++)
    {
        float sxx = 0.0, sxy = 0.0, syy = 0.0, sxz = 0.0, syz = 0.0, sw = 0.0;
        [unroll]
        for (int j2 = -2; j2 <= 2; j2++)
        {
            [unroll]
            for (int i2 = -2; i2 <= 2; i2++)
            {
                if (abs(i2) <= R && abs(j2) <= R && (i2 != 0 || j2 != 0))
                {
                    float2 o = float2(float(i2), float(j2)) * stride;
                    float zt = dz[(j2 + 2) * 5 + (i2 + 2)];
                    float res = zt - (a * o.x + b * o.y);
                    float w = exp(-(res * res) / (tau * tau)) / (1.0 + 0.25 * float(i2 * i2 + j2 * j2));
                    sxx += w * o.x * o.x;
                    sxy += w * o.x * o.y;
                    syy += w * o.y * o.y;
                    sxz += w * o.x * zt;
                    syz += w * o.y * zt;
                    sw += w;
                }
            }
        }
        float det = sxx * syy - sxy * sxy;
        if (det > 1.0e-3 && sw > 0.5)
        {
            a = (syy * sxz - sxy * syz) / det;
            b = (sxx * syz - sxy * sxz) / det;
        }
    }

    return NormalFromPlane(uv, pc, w0, a, b, edge);
}
float3 ReconNormalFit(float2 uv, float zc, float tanSil, int R, float stride, out bool edge)
{
    float dz[25];
    ReconNormalTaps(uv, zc, R, stride, dz);
    return ReconNormalFromTaps(uv, zc, tanSil, R, stride, dz, edge);
}
float3 ViewNormalAtR(float2 uv, float zc, float tanSil, int R, float stride)
{
    bool edge;
    return ReconNormalFit(uv, zc, tanSil, R, stride, edge);
}
float3 ViewNormalAt(float2 uv, float zc, float tanSil) { return ViewNormalAtR(uv, zc, tanSil, 1, 1.0); }
// Smoothed Normals (Geometry Reconstruction): the rebuilt normal n at view position pc averaged with the rebuilt normals of 4
// neighbours, Normal Smoothing Radius effect texels away; Edge Stop leaves out neighbours that are off this pixel's tangent plane.
// The callers test SmoothNormals, so with it off the normal is exactly as rebuilt.
float3 SmoothRebuiltNormal(float2 uv, float3 pc, float3 n)
{
    static const float2 OFFS[4] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
    float tanSil = tan(SilhouetteAngle * (RC_PI / 180.0));
    float nsr = max(floor(NormalSmoothTexels * RC_DIV + 0.5), 1.0);   // texels -> whole screen pixels
    float2 o = ReShade::PixelSize * nsr;
    float foot = max(TexelSizeFull(pc.z) * max(nsr, 1.0), 1e-6);
    float3 sum = n;
    float4 zn;
    [unroll]
    for (int t = 0; t < 4; t++)
        zn[t] = max(GetLinearDepth(uv + o * OFFS[t]), 1e-4);
    // A flat or gently curved surface: all four neighbours lie on this pixel's tangent plane (within a tenth of the footprint). The
    // slopes across the whole cross are then the average of the normals along it, from depths twice the radius apart, so steadier
    // than four more 3 x 3 fits and without their 32 depth reads.
    float4 wn = rcp(zn);                                       // inverse depth: linear across the screen on a plane
    float wc = rcp(pc.z);
    float2 bend = float2(abs(wn.x + wn.y - 2.0 * wc), abs(wn.z + wn.w - 2.0 * wc)) * 0.5 * pc.z * pc.z;
    [branch]
    if (max(bend.x, bend.y) < 0.1 * foot && max(max(zn.x, zn.y), max(zn.z, zn.w)) < SkyDepthThreshold)
    {
        float2 th = TanHalf();
        float2 g = float2(wn.x - wn.y, wn.z - wn.w) / (2.0 * nsr) * 0.5 * float2(BUFFER_WIDTH, BUFFER_HEIGHT);
        float3 wide = float3(g / th, wc - dot(g, uv * 2.0 - 1.0));
        wide = normalize(wide);
        wide = dot(wide, pc) > 0.0 ? -wide : wide;
        return normalize(n + 4.0 * wide);
    }
    [unroll]
    for (int i = 0; i < 4; i++)
    {
        float2 u = uv + o * OFFS[i];
        float z = zn[i];
        if (z < SkyDepthThreshold)                             // the sky has no surface to average
        {
            // (an if-block, not 'continue': Direct3D's compiler cannot unroll a loop whose body ends early)
            float w = 1.0;
            if (NormalSmoothEdgeStop > 0.0)
            {
                float d = dot(ViewPos(u, z) - pc, n) / foot;
                w = lerp(1.0, exp(-d * d), NormalSmoothEdgeStop);
            }
            sum += ViewNormalAt(u, z, tanSil) * w;
        }
    }
    return (dot(sum, sum) > 1e-12) ? normalize(sum) : n;
}
// Expected depth change of a ray after 'travelPx' full-res pixels on screen (x), and whether the ray gets that far on screen at all
// (y). A straight 3D ray projects to z = zO / (1 - d k): its depth changes in proportion to the depth it started at and bends towards
// its vanishing point, at every distance from the camera.
// Perspective: the exact curve, k = pixel angle x D.z / |projected direction| (a = zO x |projected direction|, from the Field of View).
// Slope heuristic: the same curve for a ray at the screen centre, with Ray Depth Slope (the view-plane height of the screen) in place
// of the Field of View: k = Ray Depth Slope / screen height x D.z / |D.xy|. No Field of View is read, so a game whose field of view
// changes keeps the right shape. The drift must stay relative to the starting depth: a fixed absolute drift per texel takes a ray near
// the camera out of the depth of everything around it within a few texels, and it then hits nothing at all (a hard edge on near
// geometry where the GI and its shadows stop).
float SoftDepthCap(float value, float limit)
{
    float width = max(limit * 0.15, 1e-8);
    float overlap = max(width - abs(value - limit), 0.0);
    return max(min(value, limit) - overlap * overlap / (4.0 * width), 0.0);
}
// Camera cut and camera speed, from a 3 x 3 grid over the middle of the screen. Every grid point compares this frame's coarse image
// (the luminance pyramid, 32 x 32 pixel blocks at the default resolution) with last frame's where the motion says it came from, after
// one gain for the whole frame (a flash, an exposure change or a fade leave the picture's structure alone). A cut: the grid's pattern
// of brightness no longer matches last frame's (correlation below 0.6) and the points differ by 15 % on average, or they differ by
// 35 % on average whatever the pattern (no motion explains either). Measured once per frame by the camera motion pass (CamState texel 4,
// 27 reads of small textures). camFlow and speed are the grid's plain mean motion; CamSpeedExport improves on them where it can.
bool CanvasCameraCut(out float speed, out float2 camFlow)
{
    float3 a[9];
    float3 b[9];
    float sa = 0.0, sb = 0.0, sp = 0.0;
    camFlow = float2(0, 0);
    [unroll]
    for (int i = 0; i < 9; i++)
    {
        float2 g = float2(0.2 + 0.3 * float(i % 3), 0.2 + 0.3 * float(i / 3));
        float2 f = tex2Dlod(sFlow0, float4(g, 0, 0)).xy;               // full-resolution pixels this frame moved by
        camFlow += f;
        sp += length(f);
        a[i] = tex2Dlod(sLuma, float4(g, 0, 3)).rgb;                    // Y Co Cg
        b[i] = tex2Dlod(sLumaPrev, float4(g - f * ReShade::PixelSize, 0, 3)).rgb;
        sa += a[i].x;
        sb += b[i].x;
    }
    camFlow /= 9.0;
    speed = sp / 9.0 * (100.0 / float(BUFFER_HEIGHT));
    float gain = clamp(sa / max(sb, 1.0e-4), 0.25, 4.0);
    float ma = sa / 9.0, mb = sb * gain / 9.0;
    float diff = 0.0, cab = 0.0, caa = 0.0, cbb = 0.0;
    [unroll]
    for (int k = 0; k < 9; k++)
    {
        float3 bk = b[k] * gain;
        diff += (abs(a[k].x - bk.x) + length(a[k].yz - bk.yz)) / (a[k].x + bk.x + 0.02);
        float da = a[k].x - ma, db = bk.x - mb;
        cab += da * db;
        caa += da * da;
        cbb += db * db;
    }
    diff /= 9.0;
    // A flat picture (fog, a dark room) has no pattern to compare: only the difference decides there.
    float corr = (caa * cbb > 1.0e-10 && min(caa, cbb) > 1.0e-4 * ma * ma) ? cab * rsqrt(caa * cbb) : 1.0;
    return (diff > 0.15 && corr < 0.6) || diff > 0.35;
}
// The effect's motion estimate is read by temporal accumulation, the far-cascade history, multibounce, the relit pickup and the
// off-screen canvas. When none of them is on, the search (and the luminance it reads) is skipped.
bool FlowNeeded()
{
    return TemporalOn || AutoFOV != 0 || CTAODebugView == 5;
}
// The pyramid's base: the box average of the whole full-res footprint of the cascade texel, in YCoCg (r = luminance, g = Co, b = Cg;
// chroma tells two surfaces of the same brightness apart). With an even divisor every tap sits between four pixels, so the linear
// filter averages them and a quarter of the taps cover the block. Also the local surface brightness of Surface Albedo Response.
float4 PS_Luma(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;   // motion is read by the GI and the Occlusion only
    if (!FlowNeeded())
        return float4(0, 0, 0, 1);              // nothing reads it
    float2 px = ReShade::PixelSize;
    float3 sum = float3(0, 0, 0);
#if (CTAO_RESOLUTION_DIVISOR % 2) == 0
    {
        [unroll]
        for (int j = 0; j < CTAO_RESOLUTION_DIVISOR / 2; j++)
        {
            [unroll]
            for (int i = 0; i < CTAO_RESOLUTION_DIVISOR / 2; i++)
                sum += BackBufferWork(uv + (float2(float(2 * i), float(2 * j)) + 0.5 - 0.5 * (RC_DIV - 1.0)) * px);
        }
        sum *= 4.0;
    }
#else
    {
        [unroll]
        for (int j = 0; j < CTAO_RESOLUTION_DIVISOR; j++)
        {
            [unroll]
            for (int i = 0; i < CTAO_RESOLUTION_DIVISOR; i++)
                sum += BackBufferWork(uv + (float2(float(i), float(j)) - 0.5 * (RC_DIV - 1.0)) * px);
        }
    }
#endif
    float3 c = sum / (RC_DIV * RC_DIV);
    return float4(dot(c, LUMA), 0.5 * (c.r - c.b), 0.25 * (2.0 * c.g - c.r - c.b), 1.0);
}
#define CTAO_DEFINE_FLOW(NAME, LOD, RADIUS, PRED, PREDAMB) \
float4 NAME(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target \
{ \
    if (!GeometryOn()) \
        discard; \
    if (!FlowNeeded()) return float4(0.0, 0.0, 0.0, 0.0); \
    float texPx = exp2(float(LOD + 1)); \
    float2 texUV = texPx * ReShade::PixelSize; \
    float2 pred = PRED; \
    float zCur = GetLinearDepth(uv); \
    float4 lcv = tex2Dlod(sLuma, float4(uv, 0, LOD)); \
    rc_float lc0 = rc_float(lcv.r); \
    rc_float2 cc0 = rc_float2(lcv.gb); \
    rc_float lc1 = rc_float(tex2Dlod(sLuma, float4(uv + float2(texUV.x, 0), 0, LOD)).r); \
    rc_float lc2 = rc_float(tex2Dlod(sLuma, float4(uv - float2(texUV.x, 0), 0, LOD)).r); \
    rc_float lc3 = rc_float(tex2Dlod(sLuma, float4(uv + float2(0, texUV.y), 0, LOD)).r); \
    rc_float lc4 = rc_float(tex2Dlod(sLuma, float4(uv - float2(0, texUV.y), 0, LOD)).r); \
    rc_float lp[(2 * (RADIUS) + 3) * (2 * (RADIUS) + 3)]; \
    float zp[(2 * (RADIUS) + 1) * (2 * (RADIUS) + 1)]; \
    rc_float2 cp[(2 * (RADIUS) + 1) * (2 * (RADIUS) + 1)]; \
    [unroll] \
    for (int gy = 0; gy < 2 * (RADIUS) + 3; gy++) \
    { \
        [unroll] \
        for (int gx = 0; gx < 2 * (RADIUS) + 3; gx++) \
        { \
            float2 uvG = uv - (pred + float2(float(gx - (RADIUS) - 1), float(gy - (RADIUS) - 1)) * texPx) * ReShade::PixelSize; \
            float4 spv = tex2Dlod(sLumaPrev, float4(uvG, 0, LOD)); \
            lp[gy * (2 * (RADIUS) + 3) + gx] = rc_float(spv.r); \
            if (gx >= 1 && gx <= 2 * (RADIUS) + 1 && gy >= 1 && gy <= 2 * (RADIUS) + 1) \
            { \
                zp[max((gy - 1) * (2 * (RADIUS) + 1) + (gx - 1), 0)] = tex2Dlod(sGeoPrev, float4(uvG, 0, 0)).z; \
                cp[max((gy - 1) * (2 * (RADIUS) + 1) + (gx - 1), 0)] = rc_float2(spv.gb); \
            } \
        } \
    } \
    float best = 1.0e9; \
    float second = 1.0e9; \
    float bestPatch = 0.0; \
    float2 bestM = pred; \
    int2 bestO = int2(0, 0); \
    [unroll] \
    for (int oy = -(RADIUS); oy <= (RADIUS); oy++) \
    { \
        [unroll] \
        for (int ox = -(RADIUS); ox <= (RADIUS); ox++) \
        { \
            int c = (oy + (RADIUS) + 1) * (2 * (RADIUS) + 3) + (ox + (RADIUS) + 1); \
            int ci = (oy + (RADIUS)) * (2 * (RADIUS) + 1) + (ox + (RADIUS)); \
            rc_float patchY = (abs(lc0 - lp[c]) + abs(lc1 - lp[c - 1]) + abs(lc2 - lp[c + 1]) \
                         + abs(lc3 - lp[c - (2 * (RADIUS) + 3)]) + abs(lc4 - lp[c + (2 * (RADIUS) + 3)])) * rc_float(0.2); \
            rc_float2 dcc = abs(cc0 - cp[ci]); \
            rc_float patchC = rc_float(0.25) * (dcc.x + dcc.y); \
            float zPrev = zp[ci]; \
            float cost = float(patchY + patchC) + 0.03 * saturate(RelDepth(zPrev, zCur) * 4.0) + 0.004 * length(float2(float(ox), float(oy))); \
            bool apart = max(abs(ox - bestO.x), abs(oy - bestO.y)) > 1; \
            if (cost < best) \
            { \
                if (best < second && apart) \
                    second = best; \
                best = cost; \
                bestPatch = float(patchY) + 0.5 * float(patchC); \
                bestM = pred + float2(float(ox), float(oy)) * texPx; \
                bestO = int2(ox, oy); \
            } \
            else if (cost < second && apart) \
                second = cost; \
        } \
    } \
    float amb = (second < 1.0e8 && (bestO.x != 0 || bestO.y != 0)) ? saturate(1.0 - (second - best) / 0.02) : 0.0; \
    amb = max(amb, 0.5 * PREDAMB); \
    return float4(bestM, bestPatch + 0.006 * amb, amb); \
}
CTAO_DEFINE_FLOW(PS_Flow3, 3, 4, float2(0.0, 0.0), 0.0)
CTAO_DEFINE_FLOW(PS_Flow2, 2, 2, tex2Dlod(sFlow3, float4(uv, 0, 0)).xy, tex2Dlod(sFlow3, float4(uv, 0, 0)).w)
CTAO_DEFINE_FLOW(PS_Flow1, 1, 2, tex2Dlod(sFlow2, float4(uv, 0, 0)).xy, tex2Dlod(sFlow2, float4(uv, 0, 0)).w)
CTAO_DEFINE_FLOW(PS_Flow0, 0, 1, tex2Dlod(sFlow1, float4(uv, 0, 0)).xy, tex2Dlod(sFlow1, float4(uv, 0, 0)).w)
#define CAM_DETAIL 0.02   // the patch difference one pixel off, relative to brightness squared, that counts as full texture
// Zero-mean squared difference of a 5 x 5 patch (one effect-resolution texel apart) of this frame at 'lc' with last frame's at uvP:
// insensitive to an exposure change.
float CamPatchCost(float lc[25], float mc, float2 uvP, float2 step)
{
    float lp[25];
    float mp = 0.0;
    [unroll]
    for (int j = 0; j < 5; j++)
    {
        [unroll]
        for (int i = 0; i < 5; i++)
        {
            lp[j * 5 + i] = tex2Dlod(sLumaPrev, float4(uvP + float2(float(i - 2), float(j - 2)) * step, 0, 0)).r;
            mp += lp[j * 5 + i];
        }
    }
    mp *= 0.04;
    float c = 0.0;
    [unroll]
    for (int k = 0; k < 25; k++)
    {
        float d = (lc[k] - mc) - (lp[k] - mp);
        c += d * d;
    }
    return c * 0.04;
}
// The brightness gradients of a 5 x 5 patch as a matrix (xx, yy, xy), relative to its brightness squared: how much the patch differs
// from itself moved a little, per direction.
float3 CamGradients(float l[25], float m)
{
    float3 t = float3(0, 0, 0);
    [unroll]
    for (int k = 0; k < 16; k++)
    {
        int o = (k / 4) * 5 + k % 4;
        float gx = l[o + 1] - l[o] + l[o + 6] - l[o + 5];
        float gy = l[o + 5] - l[o] + l[o + 6] - l[o + 1];
        t += float3(gx * gx, gy * gy, gx * gy);
    }
    return t / max(m * m, 1.0e-4);
}
// A distance in pixels that counts only as far as the patch tells the two places apart: along an edge everything is the same place.
float CamApart(float2 o, float2 n, float across)
{
    float a = dot(o, n), b = dot(o, float2(-n.y, n.x));
    return sqrt(a * a + b * b * across);
}
// One grid point: the motion at the best place of its cell to measure one (a corner before an edge before nothing), searched again within 5 pixels of the flow (the flow is coarse, 2 pixels, and less certain
// near the screen's edges, where the field of view shows most), then refined to a fraction of a
// pixel (a parabola through the patch difference one pixel either side, per axis). Its weight: texture to lock onto, a clearly best
// match, both positions on screen.
float4 PS_CamSamples(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;
    // Always measured (144 points, a few dozen reads each): the frame's sub-pixel shift (CamJitter) needs it even when nothing reads
    // the field of view's fit.
    float2 px = ReShade::PixelSize;
    float2 step = RC_DIV * px;
    float place = 12.0, corner = -1.0, across = 0.0;
    float2 n = float2(1, 0);
    float lc[25];
    float mc;
    [loop]
    for (int c0 = 0; c0 < 25; c0++)
    {
        float4 at = float4(0, 0, float(c0), 0);
        // Past a clear corner more contrast says nothing: the place nearer the middle of the cell then wins (well spread points).
        float2 nq;
        float aq;
        float2 q = CamPoint(uv, at, nq, aq);
        mc = 0.0;
        [unroll]
        for (int i0 = 0; i0 < 25; i0++)
        {
            lc[i0] = tex2Dlod(sLuma, float4(q + float2(float(i0 % 5 - 2), float(i0 / 5 - 2)) * step, 0, 0)).r;
            mc += lc[i0] * 0.04;
        }
        float3 t = CamGradients(lc, mc);
        float d = sqrt((t.x - t.y) * (t.x - t.y) + 4.0 * t.z * t.z);
        float hi = 0.5 * (t.x + t.y + d), lo = 0.5 * (t.x + t.y - d);
        float2 off = (q - uv) * float2(CAM_GRID_W, CAM_GRID_H);
        float e0 = (min(lo, 0.5) + 0.1 * min(hi, 0.5)) * (1.0 - dot(off, off));
        if (e0 > corner)
        {
            corner = e0;
            place = float(c0);
            across = saturate(lo / max(hi, 1.0e-9));
            float turn = (d > 1.0e-9) ? 0.5 * atan2(2.0 * t.z, t.x - t.y) : 0.0;           // the direction of the larger change
            n = float2(cos(turn), sin(turn));
        }
    }
    float4 at0 = float4(0, 0, place, 0);
    float2 nq0;
    float aq0;
    uv = CamPoint(uv, at0, nq0, aq0);
    float4 f = tex2Dlod(sFlow0, float4(uv, 0, 0));
    mc = 0.0;
    [unroll]
    for (int j = 0; j < 5; j++)
    {
        [unroll]
        for (int i = 0; i < 5; i++)
        {
            lc[j * 5 + i] = tex2Dlod(sLuma, float4(uv + float2(float(i - 2), float(j - 2)) * step, 0, 0)).r;
            mc += lc[j * 5 + i];
        }
    }
    mc *= 0.04;
    float2 uvF = uv - round(f.xy) * px;              // where the flow says this point was, on a whole pixel
    // Coarse: 2-pixel steps within 4 pixels (the flow's own step); fine: the 8 pixels around the best of those.
    float best = 1.0e9, second = 1.0e9;
    float2 bo = float2(0, 0);
    [loop]
    for (int oy = -2; oy <= 2; oy++)
    {
        [loop]
        for (int ox = -2; ox <= 2; ox++)
        {
            float2 o = 2.0 * float2(float(ox), float(oy));
            float c = CamPatchCost(lc, mc, uvF + o * px, step);
            if (c < best)
            {
                if (CamApart(o - bo, n, across) > 2.5)
                    second = best;
                best = c;
                bo = o;
            }
            else if (c < second && CamApart(o - bo, n, across) > 2.5)
                second = c;
        }
    }
    float2 bc = bo;
    [loop]
    for (int k = 0; k < 9; k++)
    {
        float2 o = bc + float2(float(k % 3 - 1), float(k / 3 - 1));
        if (k == 4)
            continue;
        float c = CamPatchCost(lc, mc, uvF + o * px, step);
        if (c < best)
        {
            best = c;
            bo = o;
        }
    }
    float2 uvP = uvF + bo * px;
    if (any(uvP < 0.02) || any(uvP > 0.98) || CamApart(bo, n, across) > 4.5)
        return float4(0, 0, 0, 0);                   // off screen, or the best match is at the edge of the search
    float cxm = CamPatchCost(lc, mc, uvP - float2(px.x, 0), step);
    float cxp = CamPatchCost(lc, mc, uvP + float2(px.x, 0), step);
    float cym = CamPatchCost(lc, mc, uvP - float2(0, px.y), step);
    float cyp = CamPatchCost(lc, mc, uvP + float2(0, px.y), step);
    float cd1 = CamPatchCost(lc, mc, uvP + px, step) + CamPatchCost(lc, mc, uvP - px, step) - 2.0 * best;
    float cd2 = CamPatchCost(lc, mc, uvP + float2(px.x, -px.y), step) + CamPatchCost(lc, mc, uvP - float2(px.x, -px.y), step) - 2.0 * best;
    // The bottom of the difference's bowl: its slope against its curvature in both directions together, damped so that a direction
    // without curvature (along an edge) is left alone.
    float cx = max(cxm + cxp - 2.0 * best, 0.0), cy = max(cym + cyp - 2.0 * best, 0.0), cxy = 0.25 * (cd1 - cd2);
    float2 slope = 0.5 * float2(cxp - cxm, cyp - cym);
    float damp = 0.05 * (cx + cy) + 1.0e-9;
    float det = max((cx + damp) * (cy + damp) - cxy * cxy, damp * damp);
    float2 e = -float2((cy + damp) * slope.x - cxy * slope.y, (cx + damp) * slope.y - cxy * slope.x) / det;
    e = clamp(e, -0.75, 0.75);
    float2 flow = (uv - (uvP + e * px)) / px;       // full-resolution pixels moved since last frame
    // Texture: the patch difference rises clearly (flat walls, fog and sky lock onto nothing), and the best match is clearly better
    // than any other one further away (repeating patterns) and good in itself (no occlusion).
    float curv = 0.5 * (cx + cy + sqrt((cx - cy) * (cx - cy) + 4.0 * cxy * cxy));
    float detail = saturate(curv / max(CAM_DETAIL * mc * mc, 1.0e-6));
    float unique = saturate((second - best) / max(curv, 1.0e-9));
    float good = saturate(1.0 - best / max(4.0 * curv, 1.0e-9));
    float w = detail * unique * good;
    float angle = atan2(n.y, n.x) / 3.14159265;                        // -1..1; the opposite direction is the same one
    angle = floor(frac(angle + 1.0) * 256.0 + 0.5);
    return float4(flow * px * 2.0, (w > 0.0) ? place + 0.999 * w : 0.0, ((angle > 255.5) ? 0.0 : angle) + 0.999 * across);
}
// The inverse depth of a place, in units of 100 / depth: 0 for the sky.
float CamInvDepth(float2 g)
{
    float z = GetLinearDepth(g);
    return (z >= SkyDepthThreshold) ? 0.0 : min(0.01 / max(z, 1.0e-4), 20.0);
}
#define CAM_IX(i, j) ((i) * ((i) + 1) / 2 + (j))
#define CAM_SUMS 58     // what one grid point adds: the matrix (45), the right-hand side (9), and the noise sums (4)
// The start of a frame's estimate: the previous estimate 't' (tan of half the vertical field of view) and its variance 'P' grown
// by the drift allowed per frame, the previous state 'st' and the slider's value 'tS'. Returns 0 when nothing reads the camera
// motion (write (tS, 0, 0, tS) and no motion), 1 on a camera cut (write (t, P, 0, tS) and no motion: the motion says nothing about
// the field of view and the off-screen memory is emptied), 2 to measure. 'cut' is this frame's camera cut (CanvasCameraCut).
int CamBegin(out float t, out float P, out float4 st, out float tS, out bool fresh, bool cut)
{
    tS = SliderTanHalf();
    st = tex2Dlod(sCamStatePrev, float4(0.125, 0.5, 0, 0));
    // First frame, or the slider moved: start again from the slider, uncertain by 30 %.
    fresh = !(st.x > 0.05 && st.x < 20.0) || abs(st.w - tS) > 1.0e-5 * tS || !(st.y >= 0.0);
    t = fresh ? tS : st.x;
    P = fresh ? 0.09 * tS * tS : st.y;
    if (!CamNeeded())
        return 0;
    // What the field of view may drift by per frame (Automatic FOV Response, up to 1 %); a real change is caught in CamUpdate.
    float q = AutoFOVResponse * 0.01 * t;
    P = min(P + q * q, 0.25 * t * t);
    return cut ? 1 : 2;
}
// Solves the fit from the sums: the matrix in v[0..44] is replaced by its Cholesky factor L (M = L L^T), 'th' gets the solution.
// A little damping keeps the solve defined when something cannot be told apart (no depth variation: the camera's sideways movement
// looks like a turn); CamUpdate's uncertainty then says so.
void CamSolve(inout float v[CAM_SUMS], out float th[9])
{
    float tr = 0.0;
    [unroll]
    for (int d0 = 0; d0 < 9; d0++)
        tr += v[CAM_IX(d0, d0)];
    [unroll]
    for (int d1 = 0; d1 < 9; d1++)
        v[CAM_IX(d1, d1)] += 1.0e-5 * tr / 9.0 + 1.0e-12;
    [unroll]
    for (int i = 0; i < 9; i++)
    {
        [unroll]
        for (int j = 0; j <= i; j++)
        {
            float sum = v[CAM_IX(i, j)];
            [unroll]
            for (int k = 0; k < j; k++)
                sum -= v[CAM_IX(i, k)] * v[CAM_IX(j, k)];
            if (i == j)
                v[CAM_IX(i, i)] = sqrt(max(sum, 1.0e-20));
            else
                v[CAM_IX(i, j)] = sum / v[CAM_IX(j, j)];
        }
    }
    [unroll]
    for (int i1 = 0; i1 < 9; i1++)
    {
        float sum = v[45 + i1];
        [unroll]
        for (int k1 = 0; k1 < i1; k1++)
            sum -= v[CAM_IX(i1, k1)] * th[k1];
        th[i1] = sum / v[CAM_IX(i1, i1)];
    }
    [unroll]
    for (int i2 = 8; i2 >= 0; i2--)
    {
        float sum = th[i2];
        [unroll]
        for (int k2 = i2 + 1; k2 < 9; k2++)
            sum -= v[CAM_IX(k2, i2)] * th[k2];
        th[i2] = sum / v[CAM_IX(i2, i2)];
    }
}
// The measurement and the filter. t^2 = (a1 a2 + b1 b2) / (a1^2 + b1^2) from the turn's two terms on each axis; its variance is
// J^T M^-1 J sigma^2 (J: how t^2 changes with each unknown) with the noise sigma^2 measured over the effective number of points the
// weights leave (they only rank the points). A Kalman filter merges it into the estimate; a measurement whose own uncertainty is
// above what Automatic FOV Strictness allows is ignored. Returns the new state.
float4 CamUpdate(float th[9], float v[CAM_SUMS], float t, float P, float4 st, float tS, bool fresh)
{
    float den = max(th[0] * th[0] + th[2] * th[2], 1.0e-20);
    float K = (th[0] * th[1] + th[2] * th[3]) / den;
    float J[9] = { (th[1] - 2.0 * th[0] * K) / den, th[0] / den, (th[3] - 2.0 * th[2] * K) / den, th[2] / den, 0.0, 0.0, 0.0, 0.0, 0.0 };
    // J^T M^-1 J = |L^-1 J|^2.
    float y[9];
    float quad = 0.0;
    [unroll]
    for (int i = 0; i < 9; i++)
    {
        float sum = J[i];
        [unroll]
        for (int k = 0; k < i; k++)
            sum -= v[CAM_IX(i, k)] * y[k];
        y[i] = sum / v[CAM_IX(i, i)];
        quad += y[i] * y[i];
    }
    float nEff = v[56] * v[56] / max(v[57], 1.0e-20);
    float sigma2 = v[54] / max(nEff - 9.0, 1.0);
    float varK = quad * sigma2;
    float nu = 0.0;
    float tLo = tan(10.0 * RC_PI / 180.0), tHi = tan(80.0 * RC_PI / 180.0);
    if (v[55] >= 40.0 && den > 1.0e-12 && K > tLo * tLo && K < tHi * tHi && varK > 0.0)
    {
        float tm = sqrt(K);
        float Vt = varK / (4.0 * K) + 2.5e-4 * K;        // + 1.5 % that no single frame can beat (the model is approximate)
        float maxRel = lerp(0.5, 0.05, AutoFOVStrictness);
        if (Vt < maxRel * maxRel * K)
        {
            // A change of field of view (a zoom): two measurements in a row far off on the same side. The estimate's own
            // uncertainty is then raised to the size of the change, so it follows at once.
            nu = (tm - t) * rsqrt(P + Vt);
            if (abs(nu) > 3.0 && abs(st.z) > 3.0 && nu * st.z > 0.0 && !fresh)
                P = max(P, (tm - t) * (tm - t));
            float g = P / (P + Vt);
            t += g * (tm - t);
            P *= 1.0 - g;
        }
    }
    // z: this frame's measurement against the estimate, in standard deviations (0 = none used), for the next frame's change test.
    return float4(clamp(t, tLo, tHi), P, nu, tS);
}
// The frame's sub-pixel shift, from the points' leftover motion: each grid point's measured motion (CamSamples, to a fraction of a
// pixel) minus the motion the history lookups use there (Flow0, whole steps of 2 pixels). Where the camera stands still this is the
// TAA / DLSS / FSR / XeSS jitter between the two frames, the same everywhere; where it moves, the part of the motion the search's steps
// rounded away. Moving objects, bad matches and repeating patterns are outliers: a weighted mean, then a second one with weights
// that fall off beyond 0.75 pixels from the first. A shift below 0.04 pixels is measurement noise and taken as none (a resolved
// picture has no jitter); the result is held within 1 pixel.
float3 CamJitterResidual(float2 g, float4 s)
{
    float2 n;
    float across;
    g = CamPoint(g, s, n, across);
    s.z *= across;                                  // an edge can have moved along itself: corners only
    float2 r = s.xy * 0.5 / ReShade::PixelSize - tex2Dlod(sFlow0, float4(g, 0, 0)).xy;
    return float3(r, (s.z > 0.0 && all(abs(r) < 1.5)) ? s.z : 0.0);
}
float CamJitterRobustWeight(float3 r, float2 m)
{
    float2 d = r.xy - m;
    return r.z / (1.0 + dot(d, d) / 0.5625);
}
// A weighted mean of residuals (xyz = sum of weight * shift, sum of weight) as a shift: nothing below 2 weight, a deadzone of 0.04
// pixels (measurement noise), held within 1 pixel, faded in up to a weight of 12.
float2 CamJitterShift(float3 m)
{
    float2 mean = m.xy / max(m.z, 1.0e-6);
    if (!(m.z > 2.0) || !all(abs(mean) < 1.5))
        return float2(0, 0);
    float2 j = sign(mean) * max(abs(mean) - 0.04, 0.0);
    return clamp(j, -1.0, 1.0) * smoothstep(2.0, 12.0, m.z);
}
// The camera's speed and mean motion, from the same points: a flat wall shows no motion however fast the camera turns, so a point counts
// by how well its motion is known (CamSamples). The motion search's own whole steps are kept where they agree with the point, so the
// TAA jitter of a still camera is not taken for a movement. xy = motion x weight (full-resolution pixels), z = its length x weight, w = weight.
float4 CamSpeedPoint(float2 g, float4 s)
{
    float2 n;
    float across;
    g = CamPoint(g, s, n, across);
    float2 m = s.xy * 0.5 / ReShade::PixelSize;
    float2 f = tex2Dlod(sFlow0, float4(g, 0, 0)).xy;
    m = (length(m - f) < 1.5) ? f : m;
    return float4(m, length(m), 1.0) * (s.z * across);
}
// Texel 4 (x = camera cut, y = speed in percent of the screen height per frame, zw = mean motion). The plain mean of the cut test's
// grid counts as 0.05 of a point: it only decides where the picture has nothing distinctive.
float4 CamSpeedExport(float4 sum, bool cut, float speed, float2 camFlow)
{
    float percent = 100.0 / float(BUFFER_HEIGHT);
    sum += float4(camFlow, speed / percent, 1.0) * 0.05;
    return float4(cut ? 1.0 : 0.0, sum.z / sum.w * percent, sum.xy / sum.w);
}
// Texel 5: xy = the colour's shift (HistoryUV subtracts it). zw are unused (0). The depth buffer's own jitter is not measured globally:
// the geometry reads the depth as it is, and what shimmers is handled where it shows (the plane-fitted normal in Prep, the depth
// bracket of the temporal accumulation).
float4 CamJitterExport(float3 mc)
{
    return float4(CamJitterShift(mc), 0.0, 0.0);
}
// Texel i of CamState: 0 = the estimate (from CamUpdate), 1-3 = the camera motion. It can be used when the fit rests on at least
// 20 points' worth of weight and its typical error is below 2 pixels.
float4 CamExport(int i, float4 est, float th[9], float v[CAM_SUMS])
{
    if (i == 0)
        return est;
    if (i == 1)
        return float4(th[0], th[1], th[2], th[3]);
    if (i == 2)
        return float4(th[4], th[5], th[6], th[7]);
    float nEff = v[56] * v[56] / max(v[57], 1.0e-20);
    float rmsPx = sqrt(v[54] / max(v[56], 1.0e-20)) * 0.5 * float(BUFFER_HEIGHT);
    return float4(th[8], nEff, rmsPx, (nEff >= 20.0 && rmsPx < 2.0) ? 1.0 : 0.0);
}
texture2D CTAO_CamSums0 { Width = 15; Height = 1; Format = RGBA32F; };
texture2D CTAO_CamSums1 { Width = 15; Height = 1; Format = RGBA32F; };
sampler2D sCamSums0 { Texture = CTAO_CamSums0; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCamSums1 { Texture = CTAO_CamSums1; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// Texel i of the sums. Sum n of the matrix is element (a, b) of its lower triangle; the right-hand side is column 9, the measured motion.
float4 CamSumTexel(int i, float th[9], bool robust)
{
    int4 n = int4(0, 1, 2, 3) + 4 * i;
    float4 row = floor((sqrt(8.0 * float4(n) + 1.0) - 1.0) * 0.5 + 1.0e-4);
    int4 a = int4(row);
    int4 b = n - a * (a + 1) / 2;
    b = (n >= 45) ? int4(9, 9, 9, 9) : b;
    a = (n >= 45) ? min(n - 45, 8) : a;
    float4 sum = float4(0, 0, 0, 0);
    [loop]
    for (int k = 0; k < CAM_GRID_W * CAM_GRID_H; k++)
    {
        float2 g = (float2(float(k % CAM_GRID_W), float(k / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
        float4 s = tex2Dlod(sCamSamples, float4(g, 0, 0));
        float2 edge;
        float across;
        g = CamPoint(g, s, edge, across);
        float w = max(s.z, 0.0) * across;                   // this fit takes whole motions only: corners, not edges
        float asp = BUFFER_ASPECT_RATIO;
        float x = g.x * 2.0 - 1.0, y = g.y * 2.0 - 1.0, iz = CamInvDepth(g);
        float rx[10] = { -1.0, -asp * asp * x * x, 0.0, x * y, y / asp, -iz, 0.0, x * iz, x, s.x };
        float ry[10] = { 0.0, -asp * asp * x * y, 1.0, y * y, -x * asp, 0.0, -iz, y * iz, y, s.y };
        float r2 = 0.0;
        if (robust)
        {
            float ex = s.x, ey = s.y;
            [unroll]
            for (int r0 = 0; r0 < 9; r0++)
            {
                ex -= rx[r0] * th[r0];
                ey -= ry[r0] * th[r0];
            }
            r2 = ex * ex + ey * ey;
            float scale = 3.0 * ReShade::PixelSize.y;
            w /= 1.0 + r2 / (scale * scale);
        }
        if (i == 14)
            sum += float4(w * r2, (s.z > 0.0) ? 2.0 : 0.0, 2.0 * w, 2.0 * w * w);
        else
            sum += w * (float4(rx[a.x], rx[a.y], rx[a.z], rx[a.w]) * float4(rx[b.x], rx[b.y], rx[b.z], rx[b.w])
                      + float4(ry[a.x], ry[a.y], ry[a.z], ry[a.w]) * float4(ry[b.x], ry[b.y], ry[b.z], ry[b.w]));
    }
    return sum;
}
// The sums as CamSolve takes them.
void CamLoadSums(sampler2D src, out float v[CAM_SUMS])
{
    [unroll]
    for (int i = 0; i < 13; i++)
    {
        float4 s = tex2Dfetch(src, int2(i, 0));
        v[4 * i] = s.x;
        v[4 * i + 1] = s.y;
        v[4 * i + 2] = s.z;
        v[4 * i + 3] = s.w;
    }
    float4 last = tex2Dfetch(src, int2(13, 0));
    float4 noise = tex2Dfetch(src, int2(14, 0));
    v[52] = last.x;
    v[53] = last.y;
    v[54] = noise.x;
    v[55] = noise.y;
    v[56] = noise.z;
    v[57] = noise.w;
}
float4 PS_CamSums0(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn() || !CamNeeded())
        discard;
    float th[9] = { 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0 };
    return CamSumTexel(int(pos.x), th, false);
}
float4 PS_CamSums1(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn() || !CamNeeded())
        discard;
    float v[CAM_SUMS];
    float th[9];
    CamLoadSums(sCamSums0, v);
    CamSolve(v, th);
    return CamSumTexel(int(pos.x), th, true);
}
// The fit, solved from the sums of the two passes above. Each of the first four texels solves the same system; the fifth holds the
// camera cut and speed, the sixth the frame's sub-pixel shift of the colour. The solve runs only while something reads it
// (CamNeeded); the cut, the speed and the shift always.
float4 PS_CamMotion(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;
    int texel = int(pos.x);
    if (texel == 5)
    {
        // The frame's sub-pixel shift of the colour (CamJitterResidual): a weighted mean, then the outlier-resistant one around it.
        float3 m0 = float3(0, 0, 0);
        [loop]
        for (int k0 = 0; k0 < CAM_GRID_W * CAM_GRID_H; k0++)
        {
            float2 g = (float2(float(k0 % CAM_GRID_W), float(k0 / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            float3 r = CamJitterResidual(g, tex2Dlod(sCamSamples, float4(g, 0, 0)));
            m0 += float3(r.xy * r.z, r.z);
        }
        float2 mean0 = m0.xy / max(m0.z, 1.0e-6);
        float3 m1 = float3(0, 0, 0);
        [loop]
        for (int k1 = 0; k1 < CAM_GRID_W * CAM_GRID_H; k1++)
        {
            float2 g = (float2(float(k1 % CAM_GRID_W), float(k1 / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            float3 r = CamJitterResidual(g, tex2Dlod(sCamSamples, float4(g, 0, 0)));
            float w = CamJitterRobustWeight(r, mean0);
            m1 += float3(r.xy * w, w);
        }
        return CamJitterExport(m1);
    }
    float speed;
    float2 camFlow;
    bool cut = CanvasCameraCut(speed, camFlow);
    if (texel == 4)
    {
        float4 sum = float4(0, 0, 0, 0);
        [loop]
        for (int k2 = 0; k2 < CAM_GRID_W * CAM_GRID_H; k2++)
        {
            float2 g = (float2(float(k2 % CAM_GRID_W), float(k2 / CAM_GRID_W)) + 0.5) / float2(CAM_GRID_W, CAM_GRID_H);
            sum += CamSpeedPoint(g, tex2Dlod(sCamSamples, float4(g, 0, 0)));
        }
        return CamSpeedExport(sum, cut, speed, camFlow);
    }
    float t, P, tS;
    float4 st;
    bool fresh;
    int mode = CamBegin(t, P, st, tS, fresh, cut);
    if (mode != 2)
        return (texel != 0) ? float4(0, 0, 0, 0) : ((mode == 0) ? float4(tS, 0, 0, tS) : float4(t, P, 0, tS));
    float th[9];
    float v[CAM_SUMS];
    CamLoadSums(sCamSums1, v);
    CamSolve(v, th);
    return CamExport(texel, CamUpdate(th, v, t, P, st, tS, fresh), th, v);
}
#if (CTAO_RESOLUTION_DIVISOR == 1)
    #define PREP_M 1
#endif
#if (CTAO_RESOLUTION_DIVISOR == 1)
    #define PREP_W 3
#endif
#if !(CTAO_RESOLUTION_DIVISOR == 1) && (CTAO_RESOLUTION_DIVISOR == 2)
    #define PREP_M 1
#endif
#if !(CTAO_RESOLUTION_DIVISOR == 1) && (CTAO_RESOLUTION_DIVISOR == 2)
    #define PREP_W 4
#endif
#if !(CTAO_RESOLUTION_DIVISOR == 1) && !(CTAO_RESOLUTION_DIVISOR == 2)
    #define PREP_M 2
#endif
#if !(CTAO_RESOLUTION_DIVISOR == 1) && !(CTAO_RESOLUTION_DIVISOR == 2)
    #define PREP_W 8
#endif
// Robust fit of the inverse-depth plane w = z0 + a x + b y (x, y in pixels from the window centre) over the window, two rounds of re-weighted least squares
// started from the plane through pixel 'p0' with its smaller one-sided slopes. A pixel's weight falls with its residual to the plane
// (tau = 0.4 % of the depth), so pixels of another surface have no say. cov = the share of the window that lies on the plane.
void PrepPlaneFit(float zw[PREP_W * PREP_W], int p0, out float z0, out float a, out float b, out float cov)
{
    const float c = 0.5 * float(PREP_W - 1);
    int ix = p0 % PREP_W, iy = p0 / PREP_W;
    float zp = rcp(zw[p0]);
    float zr = rcp(zw[iy * PREP_W + min(ix + 1, PREP_W - 1)]), zl = rcp(zw[iy * PREP_W + max(ix - 1, 0)]);
    float zd = rcp(zw[min(iy + 1, PREP_W - 1) * PREP_W + ix]), zu = rcp(zw[max(iy - 1, 0) * PREP_W + ix]);
    a = (abs(zr - zp) < abs(zp - zl)) ? zr - zp : zp - zl;
    b = (abs(zd - zp) < abs(zp - zu)) ? zd - zp : zp - zu;
    z0 = zp - a * (float(ix) - c) - b * (float(iy) - c);
    float tau = max(zp * 0.004, 2.0e-5 * zp * zp);
    cov = 0.0;
    [loop]
    for (int it = 0; it < 2; it++)
    {
        float sw = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0, syy = 0.0, sz = 0.0, sxz = 0.0, syz = 0.0;
        float on = 0.0;
        [loop]
        for (int k = 0; k < PREP_W * PREP_W; k++)
        {
            float x = float(k % PREP_W) - c, y = float(k / PREP_W) - c;
            float wSample = rcp(zw[k]);
            float res = wSample - (z0 + a * x + b * y);
            float wr = exp(-(res * res) / (tau * tau));
            float w = wr / (1.0 + (x * x + y * y) / (c * c + 1.0));
            on += wr;
            sw += w;  sx += w * x;  sy += w * y;
            sxx += w * x * x;  sxy += w * x * y;  syy += w * y * y;
            sz += w * wSample;  sxz += w * x * wSample;  syz += w * y * wSample;
        }
        cov = on / float(PREP_W * PREP_W);
        // 3 x 3 normal equations [sw sx sy; sx sxx sxy; sy sxy syy] (z0, a, b) = (sz, sxz, syz), by Cramer's rule.
        float c00 = sxx * syy - sxy * sxy, c01 = sxy * sy - sx * syy, c02 = sx * sxy - sxx * sy;
        float det = sw * c00 + sx * c01 + sy * c02;
        if (abs(det) > 1.0e-4 * max(sw * sxx * syy, 1.0e-12))
        {
            float c11 = sw * syy - sy * sy, c12 = sx * sy - sw * sxy, c22 = sw * sxx - sx * sx;
            z0 = (c00 * sz + c01 * sxz + c02 * syz) / det;
            a  = (c01 * sz + c11 * sxz + c12 * syz) / det;
            b  = (c02 * sz + c12 * sxz + c22 * syz) / det;
        }
        if (cov > 0.97)
            break;                                       // the whole window is one plane: the second round would find the same one
    }
}
// Geometry, thickness and hit light of one cascade texel.
// Depth: the full-res depths of a window around the texel (8 x 8 pixels at divisor 4, see PREP_W) are fitted by a robust plane through
// the NEAREST pixel of the texel's own block (thin geometry survives). The plane is evaluated at the texel centre, so the stored depth
// does not jump between pixels when the camera or the game's TAA jitter moves by a pixel, and it never invents an in-between depth.
// A nearest pixel that almost nothing else in the window agrees with (fewer than 3 pixels: a speck, a single noisy depth) is skipped
// for the next surface. The share of the window on the plane measures how thin the feature is: features thinner than about a quarter
// of the window (grass, foliage, wires) are stored at their own pixel, their normal turns towards the camera (a rebuilt normal is noise
// there) and they are marked thin for the Occlusion.
// Normal: the full-resolution geometry pass's at the chosen pixel (that pass runs first, so normals are rebuilt and smoothed once
// per frame), turned towards the camera on thin features.
void PS_Prep(float4 pos : SV_Position, float2 uv : TexCoord, out float4 geoN : SV_Target0,
             out float4 thinOut : SV_Target1)
{
    if (!GeometryOn())
        discard;
    float2 px = ReShade::PixelSize;
    const float c = 0.5 * float(PREP_W - 1);
    float zw[PREP_W * PREP_W];
    int p0 = 0;
    float zmin = 1.0e9;
    [loop]
    for (int k = 0; k < PREP_W * PREP_W; k++)
    {
        int ix = k % PREP_W, iy = k / PREP_W;
        float z = max(GetLinearDepth(uv + (float2(ix, iy) - c) * px), 1e-4);
        zw[k] = z;
        bool core = ix >= PREP_M && ix < PREP_M + CTAO_RESOLUTION_DIVISOR && iy >= PREP_M && iy < PREP_M + CTAO_RESOLUTION_DIVISOR;
        if (core && z < zmin)
        {
            zmin = z;
            p0 = k;
        }
    }

    // The surface this texel held last frame, where the picture moved from. An upscaler or TAA shifts the depth by a fraction of a
    // pixel every frame, so a blade, a wire or a silhouette at the border of the block is inside it in one frame and outside in the
    // next, and the texel (its light, its probe, its history) flips between the feature and what is behind it. The window reaches
    // PREP_M pixels past the block: while last frame's nearer surface is still in it, the texel stays on it.
    float4 geoWas = float4(0, 0, 0, 0);
    if (TemporalOn && CamStateAt(4).x < 0.5)
    {
        float2 uvWas = HistoryUV(uv, tex2Dlod(sFlow0, float4(uv, 0, 0)).xy);
        if (all(uvWas > 0.0) && all(uvWas < 1.0))
            geoWas = tex2Dlod(sGeoPrev, float4(uvWas, 0, 0));
    }
    [branch]
    if (geoWas.z > 0.0 && geoWas.z < zmin * 0.98)
    {
        float miss = 0.015 * geoWas.z;
        [loop]
        for (int k2 = 0; k2 < PREP_W * PREP_W; k2++)
        {
            float off = abs(zw[k2] - geoWas.z);
            if (off < miss)
            {
                miss = off;
                p0 = k2;
            }
        }
        zmin = zw[p0];
    }

    float z0, a, b, cov;
    PrepPlaneFit(zw, p0, z0, a, b, cov);
    if (cov * float(PREP_W * PREP_W) < 3.0)
    {
        // A speck: take the nearest core pixel that is not on its plane, and fit again.
        float wNear = rcp(zmin);
        float tau = max(wNear * 0.004, 2.0e-5 * wNear * wNear);
        int p1 = p0;
        float z1 = 1.0e9;
        [loop]
        for (int k2 = 0; k2 < PREP_W * PREP_W; k2++)
        {
            int ix = k2 % PREP_W, iy = k2 / PREP_W;
            bool core = ix >= PREP_M && ix < PREP_M + CTAO_RESOLUTION_DIVISOR && iy >= PREP_M && iy < PREP_M + CTAO_RESOLUTION_DIVISOR;
            float res = rcp(zw[k2]) - (z0 + a * (float(ix) - c) + b * (float(iy) - c));
            if (core && abs(res) > 3.0 * tau && zw[k2] < z1)
            {
                z1 = zw[k2];
                p1 = k2;
            }
        }
        if (p1 != p0)
        {
            p0 = p1;
            PrepPlaneFit(zw, p0, z0, a, b, cov);
        }
    }

    // Thin: under a quarter of the window on the plane. Thin features stay at their own pixel (no extrapolation off the feature).
    float thin = 1.0 - smoothstep(0.08, 0.3, cov);
    float2 o0 = float2(float(p0 % PREP_W), float(p0 / PREP_W)) - c;
    float2 oc = o0 * thin;                                   // 0 = texel centre, o0 = the chosen pixel
    float2 uvc = uv + oc * px;
    float zp = zw[p0];
    float w = z0 + dot(float2(a, b), oc);
    float fittedZ = w > 1e-6 ? rcp(w) : zp;
    float pixelSpan = abs(oc.x - o0.x) + abs(oc.y - o0.y);
    float2 th = TanHalf();
    float allowance = zp * (0.02 + PixelAngleT(th) * pixelSpan / max(sin(SilhouetteAngle * (RC_PI / 180.0)), 1e-4));
    float zc = max(zp + sign(fittedZ - zp) * SoftDepthCap(abs(fittedZ - zp), allowance), 1e-4);
    float3 pc = ViewPosT(uvc, zc, th);
    // The normal of the full-resolution geometry pass (run before this one) at the chosen pixel: rebuilt and, with Smoothed Normals,
    // averaged once per frame there, then blended towards the fitted plane's normal below. Thin features still turn towards the camera
    // at this resolution.
    float4 geoC = GeoFullAtZ(uvc, zp);
    float3 n = geoC.xyz;
    if (SmoothNormals)
    {
        // The shade normal (cascade rays, parent merging and the contact occlusion read it) from the plane this pass has just fitted
        // over its whole window: w = z0 + a x + b y in inverse depth is n . R(uv) / d, so (a, b) are the normal's x and y over the view
        // plane's step per pixel and z0 gives its z; faced to the camera. It is steadier than the 3 x 3 rebuild of GeoFull, which turns
        // with a pixel of depth noise when an upscaler jitters the depth. GeoFull itself stays as it is, so the upsample, the resolve and
        // the silhouettes keep their crisp normal. Weight: Normal Smoothing Radius (the larger, the more of the plane), only where the
        // plane covers the window (thin features and silhouette pixels have little say), and, by Normal Smoothing Edge Stop, not across
        // a crease where the two normals part.
        float3 r0 = ViewPosT(uv, 1.0, th);
        float2 rpx = ViewPosT(uv + px, 1.0, th).xy - r0.xy;
        float3 npl = float3(a / rpx.x, b / rpx.y, 0.0);
        npl.z = z0 - dot(npl.xy, r0.xy);
        npl = -normalize(npl);
        float crease = saturate((dot(n, npl) - 0.5) / 0.4);
        // The window reaches past the screen's border there, and what it reads out there repeats the border's depth, which flattens the
        // fitted plane and turns its normal to the camera: the plane's say fades out over the last window width of the screen.
        float2 em = min(uv, 1.0 - uv) / ((c + 1.0) * px);
        float kPlane = saturate(NormalSmoothTexels / 1.5) * (1.0 - max(thin, geoC.w)) * smoothstep(0.35, 0.75, cov)
                     * lerp(1.0, crease, NormalSmoothEdgeStop) * saturate(min(em.x, em.y));
        n = normalize(lerp(n, npl, kPlane));
    }
    n = normalize(lerp(n, -normalize(pc), thin));

    // Thickness from the silhouette: opposing depth edges along an axis give a screen-space chord estimate (2 sqrt(d1 d2)). It is not
    // the physical thickness of the mesh; a single wall border does not constrain it. An edge the search does not reach lies beyond its
    // last step, so it counts at that distance: the estimate is then the least the object can be (wider objects are limited by Object
    // Thickness Cap in any case). Three things keep it steady on thin geometry:
    //  - The search steps out 1, 2, 4, 8 ... pixels and then narrows the step past the edge down to the exact pixel by bisection. With
    //    the powers of two alone a pole that moves by a pixel would jump by 40 % in thickness.
    //  - A surface nearer than the tangent plane by the gap ends the object as well as one farther behind it (what is in front hides
    //    its extent there). Otherwise a branch beside or in front of another one has no edge on that side, and its estimate flips
    //    between "measured" and "none" as the two move.
    //  - The estimate is blended with last frame's at the position the picture moved from (on the same surface), in log space, which
    //    evens out the remaining one-pixel steps of the game's TAA jitter.
    // The search runs along four axes (x, y and both diagonals, each both ways): with the two screen axes alone a pole or rope at 45
    // degrees measured about 1.4 times its width and pulsed in thickness as the camera rolled past it. A diagonal step of one moves
    // sqrt(2) pixels, so its distances are scaled to pixels before the chord is formed and the thinnest axis gives the estimate.
    float thick;
    {
        float gapZ = SilhouetteDepthGap * zc;
        int searchSteps = clamp(SilhouetteSearchSteps, 1, 6);
        float reach = float(int(1) << (searchSteps - 1));   // the last distance searched
        float capPx = 1.1 * ObjectThickness / (min(ThinObjectScale, 1.0) * PixelAngleT(th));
        float capProduct = 0.25 * capPx * capPx;             // d1 x d2 of a chord as long as the cap (and a tenth)
        float dEdge[8];
        // The tangent plane's depth at a pixel is pn / (n . ray), and n . ray is linear across the screen: taken once, then stepped.
        float pn = dot(pc, n);
        float ray0 = pn / zc;
        float2 rayStep = 2.0 * px * th * n.xy;
        [loop]
        for (int k = 0; k < 8; k++)
        {
            float2 dir = (k < 4) ? float2((k == 0) ? 1.0 : ((k == 1) ? -1.0 : 0.0), (k == 2) ? 1.0 : ((k == 3) ? -1.0 : 0.0))
                                 : float2((k == 4 || k == 7) ? 1.0 : -1.0, (k == 4 || k == 6) ? 1.0 : -1.0);
            dEdge[k] = 1e4;
            // The diagonals only when an axis found an edge: a pole at 45 degrees crosses x and y within 1.41 times its width, so on a
            // surface with neither the diagonals find nothing either, and the middle of a wall or floor costs half.
            if (k >= 4 && min(min(dEdge[0], dEdge[1]), min(dEdge[2], dEdge[3])) > 1e3)
                continue;
            float lo = 0.0;                                    // last distance still on the object
            float rayD = dot(dir, rayStep);
            // Past Object Thickness Cap a chord counts as the cap, so an edge farther out than 'far' cannot change what anything reads.
            float far = capProduct / (((k & 1) == 0) ? 1.0 : min(dEdge[max(k - 1, 0)], reach)) * ((k < 4) ? 1.0 : 0.5);
            [loop]
            for (int r = 0; r < searchSteps; r++)
            {
                if (lo >= far)
                    break;
                float dist = float(1 << r);
                float2 u = uvc + dir * dist * px;
                float zt = pn / min(ray0 + rayD * dist, -1e-3);    // depth of the tangent plane there
                float zs = GetLinearDepth((floor(u / px + 0.001) + 0.5) * px);
                if (zs > max(zt, zc) + gapZ || zs < min(zt, zc) - gapZ)
                {
                    dEdge[k] = dist;
                    break;
                }
                lo = dist;
            }
            // Bisection between the last distance on the object and the first one past its edge, down to the first pixel past it
            // (the same measure as before, at every pixel instead of every power of two).
            [loop]
            for (int b2 = 0; b2 < 4; b2++)
            {
                if (dEdge[k] > 1e3 || dEdge[k] - lo <= 1.5)
                    break;
                float mid = floor(0.5 * (lo + dEdge[k]));
                float2 u = uvc + dir * mid * px;
                float zt = pn / min(ray0 + rayD * mid, -1e-3);
                float zs = GetLinearDepth((floor(u / px + 0.001) + 0.5) * px);
                if (zs > max(zt, zc) + gapZ || zs < min(zt, zc) - gapZ)
                    dEdge[k] = mid;
                else
                    lo = mid;
            }
        }
        float cx = min(dEdge[0], reach) * min(dEdge[1], reach);
        float cy = min(dEdge[2], reach) * min(dEdge[3], reach);
        float cd = 2.0 * min(dEdge[4], reach) * min(dEdge[5], reach);              // diagonal steps are sqrt(2) pixels each
        float ce = 2.0 * min(dEdge[6], reach) * min(dEdge[7], reach);
        thick = 2.0 * sqrt(min(min(cx, cy), min(cd, ce))) * PixelAngleT(th) * zc;

        // Last frame's estimate on the same surface (GeoPrev keeps the stored thickness in w).
        if (geoWas.z > 0.0 && geoWas.z < SkyDepthThreshold && geoWas.w > 0.0)
        {
            float normalMatch = smoothstep(0.8, 0.95, dot(n, OctDecode(geoWas.xy)));
            float wT = 0.7 * saturate(1.0 - abs(geoWas.z - zc) / (0.02 * zc)) * normalMatch;
            if (wT > 0.0)
                thick = exp(lerp(log(max(thick, 1.0e-6)), log(max(geoWas.w, 1.0e-6)), wT));
        }
    }

    bool sky = zc >= SkyDepthThreshold;
    // Half-precision depth for the weight taps: sky as 4, other depths kept safely below the sky threshold after rounding.
    geoN = float4(OctEncode(n), sky ? 4.0 : min(zc, SkyDepthThreshold * 0.999), min(thick, 6.0e4));
    thinOut = float4(sky ? 0.0 : thin, 0, 0, 1);
}
float4 PS_GeoFull(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;                                   // read by the GI and the Occlusion only
    uv = (float2(GeoSource(int2(floor(pos.xy)))) + 0.5) / float2(BUFFER_WIDTH, BUFFER_HEIGHT);   // the screen pixel of this texel
    float z = GetLinearDepth(uv);
    if (z >= SkyDepthThreshold)
        return float4(0.0, 0.0, 0.0, z);
    z = max(z, 1e-4);
    float dz[25];
    ReconNormalTaps(uv, z, 1, 1.0, dz);              // the 8 neighbours, shared by the fit and the 1-pixel thin test
    float3 n;
    {
        bool edge;
        n = ReconNormalFromTaps(uv, z, tan(SilhouetteAngle * (RC_PI / 180.0)), 1, 1.0, dz, edge);
    }
    // 1 pixel: the opposite neighbours along x, y and the two diagonals (the fit's own taps); 2 pixels: along x and y (4 more taps).
    float ext = 0.0;
    float2 pr[4] = { float2(dz[13], dz[11]), float2(dz[17], dz[7]), float2(dz[18], dz[6]), float2(dz[8], dz[16]) };
    [unroll]
    for (int q = 0; q < 4; q++)
    {
        if (pr[q].x > 0.0 && pr[q].y > 0.0)
            ext = max(ext, min(pr[q].x, pr[q].y));
        if (q < 2)
        {
            float2 o = ((q == 0) ? float2(2, 0) : float2(0, 2)) * ReShade::PixelSize;
            float da = GetLinearDepth(uv + o) - z;
            float db = GetLinearDepth(uv - o) - z;
            if (da > 0.0 && db > 0.0)
                ext = max(ext, min(da, db));
        }
    }
    float thin = saturate((ext / z - 0.003) / 0.006);
    if (SmoothNormals)
        n = SmoothRebuiltNormal(uv, ViewPos(uv, z), n);
    n = normalize(lerp(n, -normalize(ViewPos(uv, z)), thin));
    return float4(OctEncode(n), thin, z);
}
// One mask per slice. The two stages share the chord fitted by Prep.
// Foreground and background may coexist in one GI pyramid footprint.
// Its far depth is not a back face, so neither stage uses that interval.
bool ContactOn() { return OcclusionOn() && SceneHasDepth(); }
bool BroadOn()   { return BroadRangeTexels > 0.0 && BroadStrength > 0.0; }
// How much of a place's occlusion is taken away because it is a light source itself (0..1): a lamp, fire, a sunlit spot bright enough to
// count as one (Emitter Threshold), 2 to 6 times brighter in light than the screen's average.
float ContactEmitter(float2 uv)
{
    float lum = tex2Dlod(sLuma, float4(uv, 0, 0)).r;
    float ratio = LumToLight(lum) / max(LumToLight(tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x), 1.0e-4);
    return saturate(EmitterFactor(lum) * smoothstep(2.0, 6.0, ratio) * EmitterOcclusionInfluence);
}
// Full-resolution anchor for both the bitmask and the surround, even on odd-sized targets.
float2 ContactAnchor(float2 uv)
{
    int2 cell = int2(uv * CT_SIZE);
    int2 sz = int2(BUFFER_WIDTH, BUFFER_HEIGHT);
    int2 p = ((2 * cell + 1) * sz) / (2 * int2(CT_W, CT_H));
    return (float2(p) + 0.5) / float2(sz);
}
// The GI hit-band multiplier belongs to ray marching. Occlusion scales the measured chord only once.
// Reject a coarse measurement that belongs to a different surface at the full-resolution tap.
float BlockerThickness(float2 depthChord, float z)
{
    float match = 1.0 - smoothstep(0.01, 0.04, abs(depthChord.x - z) / max(z, 1.0e-5));
    return min(depthChord.y, ObjectThickness * z) * BitmaskThickness * match;
}
float DepthAtPixel(float2 u)
{
    float2 sz = float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    return GetLinearDepth((floor(u * sz) + 0.5) / sz);
}
// Normal of the cascades at a full-resolution pixel: the 4 nearest texels, weighted bilinearly and by how well their depth matches.
float3 CascadeNormalAt(float2 uv, float z, float3 localN, out float owner)
{
    float2 h = uv * RC_SIZE - 0.5;
    int2 i0 = int2(floor(h));
    float2 f = h - float2(i0);
    float3 n = float3(0, 0, 0);
    owner = 0.0;
    [unroll]
    for (int k = 0; k < 4; k++)
    {
        int2 idx = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), RC_MAX_TEXEL);
        float4 g = tex2Dlod(sGeoN, float4((float2(idx) + 0.5) / RC_SIZE, 0, 0));
        float2 bw = lerp(1.0 - f, f, float2(k % 2, k / 2));
        float match = 1.0 - smoothstep(0.01, 0.04, abs(g.z - z) / max(z, 1.0e-5));
        if (k == (f.x >= 0.5 ? 1 : 0) + (f.y >= 0.5 ? 2 : 0))
            owner = match;
        n += OctDecode(g.xy) * (bw.x * bw.y * match);
    }
    return dot(n, n) > 1.0e-6 ? normalize(n) : localN;
}
// Occlusion Penumbra: how far the occlusion's blur reaches for an occluder found blockerPx pixels away, in multiples of its own reach
// (1 to 4). As the multibounce's penumbra of a ray: the band an occluder shades is about its distance x the angular spacing of the
// sampled directions (taken as 0.5 radian) x sqrt(2 pi) wide; the blur's outer taps are spanTexels from the middle at reach 1.
float ContactPenumbraScale(float blockerPx, float spanTexels)
{
    float widthTexels = blockerPx / CT_PX * 0.5 * 2.5066283 * OcclusionPenumbra;
    return clamp(0.5 * widthTexels / max(spanTexels, 1.0e-3), 1.0, 4.0);
}
// The sectors from a to b (0..1 across the half-circle, a <= b) as bits of 32.
uint ContactSectorBits(float a, float b)
{
    if (a >= 1.0 || b <= a)
        return 0u;
    // Rounded to whole sectors: a sample grazing the horizon (flat ground, depth noise) covers less than one and marks none.
    uint start = min(uint(a * 32.0 + 0.5), 32u);
    uint end = min(uint(b * 32.0 + 0.5), 32u);
    if (end <= start)
        return 0u;
    uint count = end - start;
    return (0xFFFFFFFFu >> (32u - count)) << start;
}
// acos to about 1e-4 radian (a cubic in sqrt(1 - |x|)), far cheaper than the exact one: the sectors are 5.6 degrees wide.
float ContactFastAcos(float x)
{
    float a = abs(x);
    float r = sqrt(max(1.0 - a, 0.0)) * (1.5707288 + a * (-0.2121144 + a * (0.0742610 - 0.0187293 * a)));
    return (x >= 0.0) ? r : RC_PI - r;
}
uint ContactBitCount(uint v)
{
    v = v - ((v >> 1u) & 0x55555555u);
    v = (v & 0x33333333u) + ((v >> 2u) & 0x33333333u);
    return (((v + (v >> 4u)) & 0x0F0F0F0Fu) * 0x01010101u) >> 24u;
}
// Only what lies above this place's tangent plane can block it: a sample below it marks nothing, and an occluder that reaches below
// it (the back of a deep surface, as flat ground measures) is cut where it crosses the plane. Close to the tangent plane counts as
// the surface itself: far depth and its normal are coarse, and samples there would flip above and below the plane between frames.
// Tested before anything else is read about a sample, so a flat floor or wall costs one depth per step and nothing more.
bool ContactAbovePlane(float3 dF, float d2, float fN, float planeMargin, float maxDist2)
{
    return fN > 0.0 && fN * fN > planeMargin * planeMargin * d2 && d2 <= maxDist2;
}
// The sectors a sample covers, seen from P (its front S, its back face Sb), placed on the slice's half-circle around the normal.
// The front must have passed ContactAbovePlane: dF is it from P, d2 its squared distance, fN its height over the tangent plane.
uint ContactSampleBits(float3 dF, float d2, float fN, float3 Sb, float3 P, float3 n, float3 V, float3 orthoN, float nAng)
{
    float3 dB = Sb - P;
    float bN = dot(dB, n);
    if (bN < 0.0)
        dB = dF + (dB - dF) * (fN / (fN - bN));
    // Signed angles from the view direction within the slice, placed on the half-circle around the normal.
    float2 h = float2((dot(dF, orthoN) >= 0.0 ? 1.0 : -1.0) * ContactFastAcos(dot(dF, V) * rsqrt(max(d2, 1.0e-12))),
                      (dot(dB, orthoN) >= 0.0 ? 1.0 : -1.0) * ContactFastAcos(dot(dB, V) * rsqrt(max(dot(dB, dB), 1.0e-12))));
    float2 u = saturate((h - nAng + RC_PI * 0.5) / RC_PI);
    return ContactSectorBits(min(u.x, u.y), max(u.x, u.y));
}
// broadK = how much of the broad stage counts here (1, less on an emitter; at 0 its steps are not taken).
float ContactBitmask(float2 uv, float z, float3 n, float2 pix, float broadK, out float blockerPx, out float skyOpen)
{
    blockerPx = 0.0;
    skyOpen = 1.0;
    float2 th = TanHalf();                      // once per pixel: ViewPos and PixelAngle would each take it again, per sample
    float3 P0 = ViewPosT(uv, z, th);
    float3 V = normalize(-P0);
    float pxView = z * PixelAngleT(th);
    float3 P = P0 + n * (ContactBiasTexels * RC_DIV * pxView * 0.5 + 0.25 * pxView);   // off the surface (Contact Depth Bias)
    int slices = clamp(BitmaskSlices, 1, 4);
    int steps = clamp(BitmaskSteps, 2, 16);
    int broadSteps = (BroadOn() && broadK > 0.0) ? clamp(BroadSteps, 2, 8) : 0;
    float broadStrength = BroadStrength * broadK;
    float nearRadiusPx = max(ContactRadiusTexels * RC_DIV, 1.0);
    float startPx = 1.0;
    float totalRadiusPx = nearRadiusPx + BroadRangeTexels * RC_DIV;
    float growth = pow(max(totalRadiusPx / nearRadiusPx, 1.0), rcp(float(max(broadSteps, 1))));
    // Occluders count only within twice the radius in view space (measured on a camera-facing surface at this depth): at grazing
    // angles the screen radius spans a long way of ground, which would otherwise shade from far off and flicker.
    float maxDist2 = (2.0 * nearRadiusPx * pxView) * (2.0 * nearRadiusPx * pxView);
    float farMaxDist = 2.0 * totalRadiusPx * pxView;
    // The tangent-plane margin (sine of the angle a sample must stand above it): about one sector facing the camera, up to about 17
    // degrees at grazing view, where the normal from the depth buffer is least reliable.
    float planeMargin = lerp(0.3, 0.1, saturate(dot(n, V) * 4.0));
    // Interleaved spatial phases. No frame index or camera-speed phase transitions.
    float turn = frac(52.9829189 * frac(dot(pix, float2(0.06711056, 0.00583715))));
    float jitter = 0.375 + 0.25 * frac(turn * 5.0);
    float vis = 0.0, bSum = 0.0, bBits = 0.0;
    float skyT = 0.0, skyW = 0.0;
    [loop]
    for (int s = 0; s < slices; s++)
    {
        float phi = (float(s) + turn) * RC_PI / float(slices);
        float2 dir = float2(cos(phi), sin(phi));
        float3 dir3 = normalize(ViewPosT(uv + dir * ReShade::PixelSize, z, th) - P0);   // the slice's direction in view space
        float3 axis = normalize(cross(dir3, V));
        float3 nP = n - axis * dot(n, axis);                                         // the normal projected into the slice
        float nLen = max(length(nP), 1.0e-5);
        float3 orthoN = normalize(dir3 - dot(dir3, V) * V);                         // the slice's in-plane axis across V
        float nAng = (dot(orthoN, nP) >= 0.0 ? 1.0 : -1.0) * acos(clamp(dot(nP, V) / nLen, -1.0, 1.0));
        uint occluded = 0u;                                                          // stage 1, full weight
        uint broad = 0u;                                                             // stage 2, weighted
        float broadOcc = 0.0;
        [unroll]
        for (int side = -1; side <= 1; side += 2)
        {
            // Stage 1: contact, the full-resolution depth over Contact Radius.
            [loop]
            for (int i = 0; i < steps; i++)
            {
                float travel = startPx + max(nearRadiusPx - startPx, 1.0) * pow((float(i) + jitter) / float(steps), BitmaskStepPower);
                float2 uvS = uv + float(side) * dir * travel * ReShade::PixelSize;
                if (any(uvS < 0.0) || any(uvS >= 1.0))
                    break;
                uvS = (floor(uvS / ReShade::PixelSize) + 0.5) * ReShade::PixelSize;
                float zS = GetLinearDepth(uvS);
                if (zS <= 0.0 || zS >= SkyDepthThreshold)
                    continue;
                float3 S = ViewPosT(uvS, zS, th);
                float3 dF = S - P;
                float d2 = dot(dF, dF), fN = dot(dF, n);
                if (!ContactAbovePlane(dF, d2, fN, planeMargin, maxDist2))
                    continue;
                float thick = BlockerThickness(tex2Dlod(sGeoN, float4(uvS, 0, 0)).zw, zS);
                uint bits = ContactSampleBits(dF, d2, fN, S * ((zS + thick) / max(zS, 1.0e-6)), P, n, V, orthoN, nAng) & ~occluded;
                if (bits != 0u && GeoFullAtZ(uvS, zS).w * ContactThinRejection > 0.5)
                    bits = 0u;                                                       // a thin feature casts no contact occlusion
                if (bits != 0u)
                {
                    float nb = float(ContactBitCount(bits));
                    bSum += nb * travel;
                    bBits += nb;
                }
                occluded |= bits;
            }
        }
        // Complete contact on both sides before claiming any remaining sectors.
        [unroll]
        for (int sideB = -1; sideB <= 1; sideB += 2)
        {
            // Broad steps read a paired front and chord. Test coverage only for new blockers.
            [loop]
            for (int f = 0; f < broadSteps; f++)
            {
                float travel = nearRadiusPx * pow(growth, float(f) + jitter);
                float2 uvS = uv + float(sideB) * dir * travel * ReShade::PixelSize;
                if (any(uvS < 0.0) || any(uvS >= 1.0))
                    break;
                float2 frontChord = tex2Dlod(sGeoN, float4(uvS, 0, 0)).zw;
                float zFront = frontChord.x;
                if (zFront <= 0.0 || zFront >= SkyDepthThreshold)
                    continue;
                float3 S = ViewPosT(uvS, zFront, th);
                float3 dF = S - P;
                float d2 = dot(dF, dF), fN = dot(dF, n);
                if (!ContactAbovePlane(dF, d2, fN, planeMargin, farMaxDist * farMaxDist))
                    continue;
                float zBack = zFront + BlockerThickness(frontChord, zFront);
                uint fresh = ContactSampleBits(dF, d2, fN, S * (zBack / zFront), P, n, V, orthoN, nAng) & ~(occluded | broad);
                if (fresh != 0u)
                {
                    float2 ownerUV = (floor(uvS * RC_SIZE) + 0.5) / RC_SIZE;
                    if (tex2Dlod(sThin, float4(ownerUV, 0, 0)).r >= 0.5)
                        continue;
                    float w = (1.0 - smoothstep(0.5, 1.0, sqrt(d2) / farMaxDist)) * broadStrength;
                    float nb = float(ContactBitCount(fresh));
                    broadOcc += nb * w;
                    bSum += nb * w * travel;
                    bBits += nb * w;
                    broad |= fresh;
                }
            }
        }
        float sliceOcc = min(float(ContactBitCount(occluded)) + broadOcc, 32.0) / 32.0;
        vis += 1.0 - sliceOcc;
        // The upward sky: the half of the slice's half-circle on the side that points up (view space y points down), as far as the
        // broad stage covers it, weighted by how steeply the slice points up.
        float up = abs(dir3.y);
        if (broadSteps > 0 && up > 0.05)
        {
            uint upHalf = (dir3.y < 0.0) ? 0xFFFF0000u : 0x0000FFFFu;
            uint upBroad = broad & upHalf;
            skyT += up * (1.0 - float(ContactBitCount(upBroad)) / 16.0 * min(broadStrength, 1.0));
            skyW += up;
        }
    }
    blockerPx = (bBits > 0.0) ? bSum / bBits : 0.0;
    if (skyW > 1.0e-3)
        skyOpen = skyT / skyW;
    // Surfaces seen almost edge-on (far ground near the horizon) get none: what an occlusion would show there is under a pixel, and
    // neither the history nor the blur can settle a single slice on them (they reject their neighbours there).
    return lerp(1.0, vis / float(slices), saturate(dot(n, V) * 6.0));
}
static const float CONTACT_FLAT_TOL = 6.0e-4;   // relative inverse depth, about half a pixel's width of height at 60 degrees
float CTAOGeoDepth(float2 uv) { return tex2Dlod(sGeoN, float4(uv, 0, 0)).z; }
float4 PS_ContactTiles(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn())
        discard;
    int2 cell = int2(floor(pos.xy)) * 8;
    int2 base = min(cell, RC_MAX_TEXEL - 7);                       // a tile cut by the screen's border: the last 8 texels
    // Least squares on the regular grid: the sums over x and y separate (the sum of the squares of -3.5 .. 3.5 over 8 x 8 is 336).
    float sw = 0.0, sxw = 0.0, syw = 0.0, lo = 1.0e9, hi = 0.0;
    [loop]
    for (int k = 0; k < 64; k++)
    {
        int2 o = int2(k % 8, k / 8);
        float z = max(CTAOGeoDepth((float2(base + o) + 0.5) / RC_SIZE), 1.0e-4);
        float w = rcp(z);
        float2 q = float2(o) - 3.5;
        sw += w;
        sxw += q.x * w;
        syw += q.y * w;
        lo = min(lo, z);
        hi = max(hi, z);
    }
    if (lo >= SkyDepthThreshold)
        return float4(0, 0, 0, 0.0);                               // all sky: nothing there
    float3 plane = float3(sxw / 336.0, syw / 336.0, sw / 64.0);
    if (hi >= SkyDepthThreshold)
        return float4(0, 0, 1.0, 1.0);
    float off = 0.0;
    [loop]
    for (int k2 = 0; k2 < 64; k2++)
    {
        int2 o = int2(k2 % 8, k2 / 8);
        float z = max(CTAOGeoDepth((float2(base + o) + 0.5) / RC_SIZE), 1.0e-4);
        off = max(off, abs(rcp(z) - plane.z - dot(plane.xy, float2(o) - 3.5)));
    }
    off = min(off / plane.z, 1.0);
#ifdef CTAO_COMPUTE_KERNEL
    // A tile under a fog veil (no capture profile) counts as flat: the bitmask work there would be faded out anyway.
    off *= 1.0 - FogDimsLighting * EstimateFogVeil((float2(base) + 4.0) / RC_SIZE, rcp(max(plane.z, 1.0e-6)));
#endif
    plane.z += dot(plane.xy, float2(cell - base));                 // at the centre the tile would have uncut
    return float4(plane, off);
}
float4 PS_ContactFlat(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn())
        discard;
    const float2 size = float2(CT_TILES_W, CT_TILES_H);
    int2 tile = int2(floor(pos.xy));
    float4 own = tex2Dlod(sContactTiles, float4(uv, 0, 0));
    if (own.z <= 0.0 || own.w > CONTACT_FLAT_TOL * 2.0)
        return float4(0, 0, 0, 1);
    int reach = clamp(int(ceil((ContactRadiusTexels + BroadRangeTexels) / 8.0)), 1, 10);
    float flat = 1.0;
    [loop]
    for (int y = -reach; y <= reach; y++)
    {
        [loop]
        for (int x = -reach; x <= reach; x++)
        {
            int2 t = tile + int2(x, y);
            if (any(t < 0) || any(t >= int2(CT_TILES_W, CT_TILES_H)))
                continue;
            float4 g = tex2Dlod(sContactTiles, float4((float2(t) + 0.5) / size, 0, 0));
            if (g.z <= 0.0 && g.w <= 0.0)
                continue;                                          // sky
            // The most this tile stands above our plane, relative to it: at its centre, its corners and its bumps. The allowance grows
            // with the distance as the bitmask's tangent-plane margin does.
            float ours = own.z + 8.0 * dot(own.xy, float2(x, y));
            float above = (g.z - ours + 3.5 * (abs(g.x - own.x) + abs(g.y - own.y))) + g.w * g.z;
            if (g.w >= 1.0 || above > CONTACT_FLAT_TOL * (2.0 + 2.0 * length(float2(x, y))) * own.z)
                flat = 0.0;
        }
        if (flat < 0.5)
            break;
    }
    return float4(flat, 0, 0, 1);
}
bool ContactFlatAt(float2 uv)
{
    int2 t = clamp(int2(uv * RC_SIZE) / 8, int2(0, 0), int2(CT_TILES_W - 1, CT_TILES_H - 1));
    return tex2Dlod(sContactFlat, float4((float2(t) + 0.5) / float2(CT_TILES_W, CT_TILES_H), 0, 0)).r > 0.5;
}
// The bitmask pass of one occlusion texel: (visibility, depth, occluder distance in pixels, thin mark).
float4 ContactCore(float2 uv, float2 pix, out float skyOpen)
{
    skyOpen = 1.0;
    uv = ContactAnchor(uv);
    float z = GetLinearDepth(uv);
    if (BitmaskThickness <= 0.0 || z >= SkyDepthThreshold || GetOcclusionDistanceFade(z) <= 0.001)
        return float4(1, z, 0, 0);                     // sky, or beyond Max Occlusion Distance: open
    z = max(z, 1e-4);
    if (ContactFlatAt(uv))
        return float4(1, z, 0, 0);                     // the middle of a flat surface: nothing in reach stands above it

    // A light source: from half of it on the broad steps are not taken, and with nothing left the mask is not built.
    float emitter = ContactEmitter(uv);
    if (emitter >= 0.99)
        return float4(1, z, 0, 0);

    // Thin features: 1 and 2 pixels from the full-resolution geometry, 4 pixels here (in front of both sides along 4 axes by 0.3 % of
    // the depth or more, fully thin at 0.9 %), and the cascades' own mark.
    float ext = 0.0;
    [unroll]
    for (int q = 0; q < 4; q++)
    {
        float2 dq = (q == 0) ? float2(1.0, 0.0) : ((q == 1) ? float2(0.0, 1.0) : ((q == 2) ? float2(0.7071, 0.7071) : float2(0.7071, -0.7071)));
        float2 o = dq * 4.0 * ReShade::PixelSize;
        float da = DepthAtPixel(uv + o) - z;
        float db = DepthAtPixel(uv - o) - z;
        if (da > 0.0 && db > 0.0)
            ext = max(ext, min(da, db));
    }
    float4 geo = GeoFullAtZ(uv, z);                    // this pixel's thin mark
    float owner;
    float3 nC = CascadeNormalAt(uv, z, geo.xyz, owner);
    float coarse = owner * tex2Dlod(sThin, float4((floor(uv * RC_SIZE) + 0.5) / RC_SIZE, 0, 0)).r;
    float thinK = max(ContactThinRejection, 0.05);     // Thin Feature Rejection: 1 = as designed; the thresholds and the marks scale with it
    float thin = saturate(max(geo.w, max(smoothstep(0.003 / thinK, 0.009 / thinK, ext / z), coarse)) * ContactThinRejection);
    if (thin >= 0.999)
        return float4(1, z, 0, 1);

    // The cascades' smoothed normal: the per-pixel normal of fine or noisy geometry turns from pixel to pixel and every slice's
    // half-circle would turn with it.
    float blocker;
    float vis = ContactBitmask(uv, z, nC, pix, 1.0 - smoothstep(0.1, 0.5, emitter), blocker, skyOpen);
    // Upward sky occlusion: an overhang, arch, eave or ladder the broad stage found above this place shades it from the sky light, up
    // to half, once more of the sky above is covered than Sky Occlusion Tolerance allows; the Sky Occlusion Contrast curve shapes it as
    // it does the cascades' sky visibility.
    float skyF = saturate(skyOpen / max(1.0 - SkyOcclusionTolerance, 0.01));
    vis *= lerp(1.0, pow(max(skyF, 1.0e-6), SkyOcclusionContrast), 0.5);
    return float4(lerp(vis, 1.0, 1.0 - (1.0 - thin) * (1.0 - emitter)), z, blocker, thin);
}
void PS_Contact(float4 pos : SV_Position, float2 uv : TexCoord, out float4 acc : SV_Target0)
{
    if (!ContactOn())
        discard;
    float skyOpen;
    acc = ContactCore(uv, floor(pos.xy), skyOpen);
}
// History holds unblurred visibility, depth, blocker distance and thin coverage.
// Reconstruct subpixel reprojection with four independent depth checks. The four
// current cardinal taps bound history. Never interpolate unrelated depths first.
float4 ContactTemporalCore(float2 uv)
{
    float4 c = tex2Dlod(sContactAcc, float4(uv, 0, 0));
    if (!TemporalOn || OcclusionTemporalFrames <= 1.0 || c.y <= 0.0 || c.y >= SkyDepthThreshold || c.w >= 0.999 || CamStateAt(4).x > 0.5 || ContactFlatAt(uv))
        return c;                                      // nothing to accumulate: off, sky, a thin feature, a cut, or an open flat surface
    float4 flow = tex2Dlod(sFlow0, float4(uv, 0, 0));
    float2 prev = HistoryUV(uv, flow.xy);
    if (any(prev <= 0.0) || any(prev >= 1.0))
        return c;
    float2 h = prev * CT_SIZE - 0.5;
    float2 f = frac(h);
    rc_float2 historySum = rc_float2(0, 0);
    float support = 0.0;
    float tol = max(1.0e-6, c.y * lerp(0.012, 0.004, c.w));
    float lo = c.x, hi = c.x;
    // Sub-pixel depth wobble (an upscaler jitters the depth): with a still camera, a history depth inside the range of the four
    // cardinal depths that lie on this pixel's own surface or its edge (within 6 tolerances; sky and far surfaces stay out) is the
    // same surface moved within the pixel, so the depth test measures its distance to that range. No extra reads: these are the
    // taps of the clamp below. With a moving camera the range is just c.y.
    float zLo = c.y, zHi = c.y;
    [unroll]
    for (int k = 0; k < 4; ++k)
    {
        float2 o = (k < 2) ? float2(2 * k - 1, 0) : float2(0, 2 * k - 5);
        float2 a = tex2Dlod(sContactAcc, float4(uv + o / CT_SIZE, 0, 0)).rg;
        if (abs(a.y - c.y) < tol)
        {
            lo = min(lo, a.x);
            hi = max(hi, a.x);
        }
        if (a.y > 0.0 && a.y < SkyDepthThreshold && abs(a.y - c.y) < 6.0 * tol)
        {
            zLo = min(zLo, a.y);
            zHi = max(zHi, a.y);
        }
    }
    float still = 1.0 - smoothstep(0.02, 0.15, CamStateAt(4).y);
    zLo = lerp(c.y, zLo, still);
    zHi = lerp(c.y, zHi, still);
    [unroll]
    for (int k2 = 0; k2 < 4; ++k2)
    {
        float2 corner = float2(k2 % 2, k2 / 2);
        float2 bw = lerp(1.0 - f, f, corner);
        float4 t = tex2Dlod(sContactHist, float4((floor(h) + corner + 0.5) / CT_SIZE, 0, 0));
        if (t.y > 0.0 && t.y < SkyDepthThreshold && !IsBad(t.xyz) && abs(t.w - c.w) < 0.5)
        {
            float w = bw.x * bw.y * (1.0 - smoothstep(0.25 * tol, tol, abs(t.y - clamp(t.y, zLo, zHi))));
            historySum += rc_float2(t.xz) * rc_float(w);
            support += w;
        }
    }
    if (support < 0.05)
        return c;
    float2 history = float2(historySum) / support;
    float confidence = exp(-40.0 * max(flow.z - 0.008, 0.0));
    float frames = max(1.0, min(OcclusionTemporalFrames, 64.0) / (1.0 + 0.125 * length(flow.xy)));
    float weight = (1.0 - rcp(frames)) * confidence * saturate(2.0 * support) * (1.0 - c.w);
    float visibility = lerp(c.x, clamp(history.x, lo, hi), weight);
    float distancePx = lerp(c.z, history.y, weight * saturate(32.0 * (1.0 - visibility)));
    return float4(visibility, c.y, distancePx, c.w);
}
void PS_ContactTemporal(float4 pos : SV_Position, float2 uv : TexCoord, out float4 o : SV_Target0)
{
    if (!ContactOn())
        discard;
    o = ContactTemporalCore(uv);
}
float4 ContactBlur(float2 uv, sampler2D src, float2 axis)
{
    if (!ContactOn())
        discard;
    float3 c3 = tex2Dlod(src, float4(uv, 0, 0)).rgb;
    float2 c = c3.xy;
    if (OcclusionBlur <= 0.0 || c.y >= SkyDepthThreshold || c.y <= 0.0 || ContactFlatAt(uv))
        return float4(c, c3.z, 1);
    float2 step = axis / CT_SIZE;                                  // one contact texel
    float2 np = tex2Dlod(src, float4(uv + step, 0, 0)).rg;
    float2 nm = tex2Dlod(src, float4(uv - step, 0, 0)).rg;
    float zp = np.y, zm = nm.y;
    float sp = zp - c.y, sm = c.y - zm;
    float slope = (abs(sp) < abs(sm)) ? sp : sm;                  // the side that stays on this surface (depth per pixel)
    slope = clamp(slope, -0.05 * c.y, 0.05 * c.y);
    // Tolerance: 0.4 % of the depth, widened by the pixel's own depth noise (second difference) when both sides are on one smooth surface.
    // Without this a noisy depth buffer (TAA jitter, dithering) fails the plane test for almost every tap and the blur does nothing.
    float zLap = abs(zp + zm - 2.0 * c.y);
    bool smooth = (abs(sp) < 0.02 * c.y) && (abs(sm) < 0.02 * c.y);
    float zTol = max(max(c.y * 0.004, 1.0e-5), smooth ? min(2.0 * zLap, 0.008 * c.y) : 0.0) / max(OcclusionDepthSharpness, 0.25);
    float reach = max(float(CTAO_OCCLUSION_BLUR_STEP) / CT_PX, 1.0) * max(OcclusionBlur, 1.0);   // Occlusion Blur above 1 widens the taps
    float scale = ContactPenumbraScale(c3.z, 4.0 * reach);
    rc_float sum = rc_float(c.x);
    float ws = 1.0;
    [unroll]
    for (int k = -4; k <= 4; k++)
    {
        if (k == 0)
            continue;
        // Keep the first pair near contact. Distribute the other six taps
        // progressively, with linear interpolation for fractional offsets.
        float d = float(k) * reach * lerp(1.0, scale, float(abs(k) - 1) / 3.0);
        float2 t = tex2Dlod(src, float4(uv + step * d, 0, 0)).rg;
        float zPred = c.y + slope * d;
        float wd = (t.y > 0.0 && t.y < SkyDepthThreshold) ? exp(-abs(t.y - zPred) / (zTol * (1.0 + 0.1 * abs(d)))) : 0.0;
        rc_float w = rc_float(exp(-float(k * k) / 9.68) * wd);
        sum += rc_float(t.x) * w;
        ws += w;
    }
    return float4(lerp(c.x, float(sum) / ws, saturate(OcclusionBlur)), c.y, c3.z, 1);
}
// Only the temporal result feeds history. Both blur axes are display-only.
float4 PS_ContactBH(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn() || OcclusionBlur <= 0.0)
        discard;
    return ContactBlur(uv, sContactTemporal, float2(1, 0));
}
// The vertical pass also builds the surround the resolve compares with: the centre and 8 taps on a ring of radius Occlusion Surround Range
// (at least 2 contact texels), each weighted by its distance from this texel's tangent plane (normal from the full-resolution geometry,
// depth from the buffer itself). Done here once per contact texel instead of per screen pixel in the resolve.
float ContactSurround(float2 uv, float Tc, float z, sampler2D src)
{
    static const float2 RING[8] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                                    float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(0.7071, -0.7071), float2(-0.7071, -0.7071) };
    float2 uvP = ContactAnchor(uv);
    float2 th = TanHalf();
    float3 n = GeoFullAtZ(uvP, z).xyz;
    float3 P = ViewPosT(uvP, z, th);
    float rOut = max(OcclusionSurroundTexels * RC_DIV * 0.8, 2.0 * CT_PX);
    float foot = max(TexelSizeFull(z) * rOut * 0.6, 1e-6);
    float wAll = 1.0;
    rc_float TAll = rc_float(Tc);
    [unroll]
    for (int j = 0; j < 8; j++)
    {
        float2 u = uvP + RING[j] * rOut * ReShade::PixelSize;
        float2 t = tex2Dlod(src, float4(u, 0, 0)).rg;
        if (t.y > 0.0 && t.y < SkyDepthThreshold)
        {
            float d = dot(ViewPosT(u, t.y, th) - P, n) / foot;
            float w = exp(-0.5 * d * d);
            wAll += w;
            TAll += rc_float(t.x) * rc_float(w);
        }
    }
    return TAll / wAll;
}
float4 PS_ContactBV(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn())
        discard;
    if (ContactFlatAt(uv))
        return float4(1, tex2Dlod(sContactTemporal, float4(uv, 0, 0)).g, 1, 1);   // open, and so are its surroundings
    if (OcclusionBlur <= 0.0)
    {
        float4 bypass = tex2Dlod(sContactTemporal, float4(uv, 0, 0));
        bypass.b = 1.0;
        if (bypass.g < SkyDepthThreshold)
            bypass.b = ContactSurround(uv, bypass.r, bypass.g, sContactTemporal);
        return bypass;
    }
    float4 o = ContactBlur(uv, sContactT1, float2(0, 1));
    o.b = 1.0;
    if (o.g < SkyDepthThreshold)
        o.b = ContactSurround(uv, o.r, o.g, sContactT1);
    return o;
}
// The filtered contact transmittance at a full-resolution pixel of depth z (x), and its surround (y). Below full resolution: the 4
// nearest contact texels, weighted bilinearly and by how well their depth matches, so a pixel never takes the occlusion of a surface in
// front of or behind it.
float2 ContactSample(float2 u, float z)
{
#if CT_DIV > 1
    float2 h = u * CT_SIZE - 0.5;
    int2 i0 = int2(floor(h));
    float2 f = h - float2(i0);
    rc_float2 sum = rc_float2(0, 0);
    float ws = 0.0;
    [unroll]
    for (int k = 0; k < 4; k++)
    {
        int2 idx = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), int2(CT_W - 1, CT_H - 1));
        float4 t = tex2Dlod(sContactT2, float4((float2(idx) + 0.5) / CT_SIZE, 0, 0));
        float2 bw = lerp(1.0 - f, f, float2(k % 2, k / 2));
        float dz = abs(t.g - z) / max(z, 1.0e-5);
        float w = bw.x * bw.y * (1.0 - smoothstep(0.01, 0.04, dz));
        sum += rc_float2(t.rb) * rc_float(w);
        ws += w;
    }
    return ws > 1.0e-5 ? float2(sum) / ws : float2(1, 1);
#else
    return tex2Dlod(sContactT2, float4(u, 0, 0)).rb;
#endif
}
// The picture's average brightness, for the emitter test (CRCGI's screen statistics, without the rest).
float4 PS_CTAOStats(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn()) discard;
    float sum = 0.0, n = 0.0;
    [loop]
    for (int k = 0; k < 144; k++)
    {
        float2 u = (float2(float(k % 16), float(k / 16)) + 0.5) / float2(16.0, 9.0);
        if (tex2Dlod(sGeoN, float4(u, 0, 0)).z < SkyDepthThreshold)
        {
            float l = log(tex2Dlod(sLuma, float4(u, 0, 0)).r + 0.002);
            sum += l;
            n += 1.0;
        }
    }
    return float4(max((n > 0.5) ? exp(sum / n) - 0.002 : 0.1, 0.002), 1.0, 1.0, 0.0);
}
// ----------------------------------------------------------------------------
// CTAO: last frame's textures. CRCGI's add-on swaps each pair; a plain effect copies them, after everything that reads them.
// ----------------------------------------------------------------------------
float4 PS_KeepGeo(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GeometryOn()) discard; return tex2Dlod(sGeoN, float4(uv, 0, 0)); }
float4 PS_KeepLuma(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GeometryOn()) discard; return tex2Dlod(sLuma, float4(uv, 0, 0)); }
float4 PS_KeepCam(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GeometryOn()) discard; return tex2Dlod(sCamState, float4(uv, 0, 0)); }
float4 PS_KeepOcclusion(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!ContactOn()) discard; return tex2Dlod(sContactTemporal, float4(uv, 0, 0)); }
// ----------------------------------------------------------------------------
// The Occlusion as a factor on the picture (below 1 = darker): CRCGI's resolve without the GI it is otherwise merged into.
// The local transmittance T_c is the filtered Occlusion, upsampled on depth (each pixel takes the contact texels on its own surface),
// compared with the same quantity around the pixel (the ring of radius Occlusion Surround built by the Occlusion filter), three
// quarters open air, so only places more enclosed than their surroundings change: factor = (T_c / T_ref) ^ (2 x Occlusion Amount).
// ----------------------------------------------------------------------------
float CTAOFactor(float2 uv, float z)
{
    float occlusionFade = GetOcclusionDistanceFade(z);
    if (OcclusionAmount <= 0.0 || occlusionFade <= 0.001)
        return 1.0;
    float4 gf = GeoFullAtZ(uv, z);                       // this pixel's normal and thin mark
    float2 cs = ContactSample(uv, z);                // filtered transmittance, and the surround built by the Occlusion filter
    float Tc = cs.x;                // a thin pixel takes no occlusion (its probe may sit beside it)
    float Tref = max(lerp(cs.y, 1.0, 0.75), 0.25);
    float ratio = clamp(Tc / Tref, 0.0, 1.15);
    float contrast = 2.0 * OcclusionAmount;
    if (contrast > 1.0 && ratio < 1.0)
        contrast = 1.0 + (contrast - 1.0) * smoothstep(0.0, 0.2, 1.0 - ratio);
    return lerp(1.0, clamp(pow(max(ratio, 0.05), contrast), 0.0, 3.0), occlusionFade * (1.0 - gf.w));
}
float4 PS_CTAO(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn()) discard;
    float3 c = BackBufferWork(uv);
    float z = GetLinearDepth(uv);
    if (CTAODebugView == 2)
    {
        // Measured thickness: red = thin (well below Object Thickness), dark = as thick as Object Thickness or more.
        float4 g = tex2Dlod(sGeoN, float4(uv, 0, 0));
        float cap = ObjectThickness * g.z;
        float th = min(g.w, cap);
        float red = (g.z < SkyDepthThreshold) ? 1.0 - th / max(cap, 1e-6) : 0.0;
        return float4(WorkToOut(c * 0.3 + float3(red, 0, 0)), 1.0);
    }
    if (CTAODebugView == 3) return float4(GeoFullAt(uv).xyz * 0.5 + 0.5, 1.0);
    if (CTAODebugView == 4) return float4(z.xxx, 1.0);
    if (CTAODebugView == 5)
    {
        float4 fl = tex2Dlod(sFlow0, float4(uv, 0, 0));
        return float4(fl.xy / 16.0 * 0.5 + 0.5, saturate(fl.z * 10.0), 1.0);
    }
    if (CTAODebugView == 6) return float4(tex2Dlod(sContactAcc, float4(uv, 0, 0)).xxx, 1.0);
    if (z >= SkyDepthThreshold)
        return (CTAODebugView == 1) ? float4(0.5, 0.5, 0.5, 1.0) : float4(WorkToOut(c), 1.0);
    float f = CTAOFactor(uv, max(z, 1e-4));
    if (CTAODebugView == 1) return float4((f * 0.5).xxx, 1.0);
    return float4(WorkToOut(c * lerp(1.0, saturate(f), ImageDarkening)), 1.0);
}

technique CTAO <
    ui_label = "CTAO";
    ui_tooltip = "Chord-Thickness Ambient Occlusion: the Occlusion of CRCGI on its own. Places more enclosed than their surroundings\n"
                 "get darker; objects block only as deep as their measured thickness, so light passes behind thin ones.";
>
{
    pass Luma          { VertexShader = PostProcessVS; PixelShader = PS_Luma; RenderTarget = CTAO_Luma; }
    pass Flow3         { VertexShader = PostProcessVS; PixelShader = PS_Flow3; RenderTarget = CTAO_Flow3; }
    pass Flow2         { VertexShader = PostProcessVS; PixelShader = PS_Flow2; RenderTarget = CTAO_Flow2; }
    pass Flow1         { VertexShader = PostProcessVS; PixelShader = PS_Flow1; RenderTarget = CTAO_Flow1; }
    pass Flow0         { VertexShader = PostProcessVS; PixelShader = PS_Flow0; RenderTarget = CTAO_Flow0; }
    pass CamSamples    { VertexShader = PostProcessVS; PixelShader = PS_CamSamples; RenderTarget = CTAO_CamSamples; }
    pass CamSums0      { VertexShader = PostProcessVS; PixelShader = PS_CamSums0; RenderTarget = CTAO_CamSums0; }
    pass CamSums1      { VertexShader = PostProcessVS; PixelShader = PS_CamSums1; RenderTarget = CTAO_CamSums1; }
    pass CamMotion     { VertexShader = PostProcessVS; PixelShader = PS_CamMotion; RenderTarget = CTAO_CamState; }
    pass GeoFull       { VertexShader = PostProcessVS; PixelShader = PS_GeoFull; RenderTarget = CTAO_GeoFull; }
    pass Prep          { VertexShader = PostProcessVS; PixelShader = PS_Prep; RenderTarget0 = CTAO_GeoN; RenderTarget1 = CTAO_Thin; }
    pass Stats         { VertexShader = PostProcessVS; PixelShader = PS_CTAOStats; RenderTarget = CTAO_Lum; }
    pass ContactTiles  { VertexShader = PostProcessVS; PixelShader = PS_ContactTiles; RenderTarget = CTAO_ContactTiles; }
    pass ContactFlat   { VertexShader = PostProcessVS; PixelShader = PS_ContactFlat; RenderTarget = CTAO_ContactFlat; }
    pass Contact       { VertexShader = PostProcessVS; PixelShader = PS_Contact; RenderTarget = CTAO_ContactAcc; }
    pass ContactTemporal { VertexShader = PostProcessVS; PixelShader = PS_ContactTemporal; RenderTarget = CTAO_ContactTemporal; }
    pass ContactBH     { VertexShader = PostProcessVS; PixelShader = PS_ContactBH; RenderTarget = CTAO_ContactT1; }
    pass ContactBV     { VertexShader = PostProcessVS; PixelShader = PS_ContactBV; RenderTarget = CTAO_ContactT2; }
    pass Apply         { VertexShader = PostProcessVS; PixelShader = PS_CTAO;  }
    // last frame's textures, after everything that reads them
    pass KeepGeo       { VertexShader = PostProcessVS; PixelShader = PS_KeepGeo; RenderTarget = CTAO_GeoPrev; }
    pass KeepLuma      { VertexShader = PostProcessVS; PixelShader = PS_KeepLuma; RenderTarget = CTAO_LumaPrev; }
    pass KeepCam       { VertexShader = PostProcessVS; PixelShader = PS_KeepCam; RenderTarget = CTAO_CamStatePrev; }
    pass KeepOcclusion { VertexShader = PostProcessVS; PixelShader = PS_KeepOcclusion; RenderTarget = CTAO_ContactHist; }
}

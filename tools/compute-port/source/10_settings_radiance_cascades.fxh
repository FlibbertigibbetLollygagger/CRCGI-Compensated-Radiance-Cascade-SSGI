//! Settings radiance cascades
// ============================================================================
// SECTION: Radiance Cascades
// Cascade layout, rays and steps.
// ============================================================================

uniform int RaysPerCell <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 4;
    ui_label = "Rays Per Cell (quality)";
    ui_tooltip = "Each probe direction traces this many stratified sub-rays and averages them. More = smoother, steadier cascades (the "
                 "temporal history smooths further). Cost grows linearly.";
> = 2;

uniform int StepsNear <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3; ui_max = 12;
    ui_label = "Ray Steps: Cascades 1-2 (near)";
    ui_tooltip = "Samples per ray in cascades 1 and 2 (the short ones). Each ray only covers its own short interval, so a few are "
                 "enough. Raise it if thin geometry close to surfaces is missed. Cost grows linearly.";
> = 6;

uniform int StepsFar <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3; ui_max = 12;
    ui_label = "Ray Steps: Cascades 3+ (far)";
    ui_tooltip = "Samples per ray in cascades 3 and up (the long ones). Long intervals need more steps to not skip thin geometry. "
                 "Cascades 4 and up take 2 more than this. Cost grows linearly.";
> = 10;

uniform float CascadeReach <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Cascade Reach (screen diagonals)";
    ui_tooltip = "How far the farthest cascade reaches, as a fraction of the screen diagonal (so it is resolution independent). The "
                 "cascades from Reach Applies From Cascade onwards are spread evenly between the end of the cascade before them and this "
                 "distance, the earlier cascades keep their natural layout. Lower = the far cascades look at nearer geometry with finer "
                 "steps (steadier). Higher = light from farther across the screen. Look at Show Single Cascade.";
> = 0.4;

uniform int AdaptiveRays <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Boost new areas\0Boost new areas, save on stable ones\0";
    ui_label = "Adaptive Ray Count";
    ui_tooltip = "Uses the temporal history to decide how many rays a probe needs. Where the surface was hidden last frame (its depth or "
                 "normal does not match, or it has no history yet) the probe traces 4 rays per cell, so newly revealed areas clean up "
                 "faster. 'Save' also traces one ray fewer where the history is settled (at least 4 frames on the same surface).\n"
                 "Only the geometry decides, not the motion match, so image noise never switches a probe between the two counts. "
                 "Needs Temporal Accumulation on. Off = Rays Per Cell everywhere.";
> = 2;

uniform int ReachStartCascade <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Reach Applies From Cascade";
    ui_tooltip = "The first cascade (1 = nearest) that Cascade Reach stretches. Cascades before it keep the natural layout where each "
                 "interval is 4 times the last. Lower = more cascades share the reach (each shorter and denser). Higher = only the last "
                 "ones are stretched.";
> = 2;

uniform float CascadeOverlap <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5; ui_step = 0.01;
    ui_label = "Cascade Cross-Fade";
    ui_tooltip = "Each cascade's rays continue this fraction into the next cascade's interval and fade out there while the next one "
                 "fades in. Removes rings at fixed distances from edges. Costs that fraction of extra steps. 0 = off.";
> = 0.3;

uniform float StartJitterAmount <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Ray Start Jitter (draw distance vs noise)";
    ui_tooltip = "Each ray's first sample sits at a fixed per-ray offset, so neighbouring rays probe different spots and thin or sparse "
                 "far geometry is found on average. 1 = full offset (most coverage, some pattern noise). 0 = every ray samples mid-step "
                 "(no pattern noise, misses more). The pattern is fixed per pixel, so it never flickers.";
> = 0.4;

uniform float ConeFootprint <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Radiance Cone Blur";
    ui_tooltip = "Rays sample a blurred copy of the light at a level that matches how wide their cone is at the hit. Softens speckle "
                 "from small bright lights. Higher = blurrier distant light. 0 = off. Cascades 3 and up always sample at least a level matching "
                 "their probe spacing (it keeps far light from flickering on a still picture). Max Cone Blur Mip limits how blurry it may "
                 "get.";
> = 0.835;

uniform float MaxConeMip <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 5.0;
    ui_label = "Max Cone Blur Mip";
    ui_tooltip = "The blurriest level the cascades' rays may sample (Radiance Cone Blur and the far cascades' minimum level). Lower "
                 "keeps far light sharper, but noisier and less steady.";
> = 5.0;

// ============================================================================
// SECTION: Merge & Gather
// How cascades are merged and read.
// ============================================================================

uniform float GatherSmoothing <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Gather Smoothing (quality)";
    ui_tooltip = "How the final per-pixel GI reads the cascade probes. 0 = bilinear over 4 probes. Above 0 = a wider tent over 16 "
                 "probes: smoother GI and less blockiness on the probe grid (still edge-aware). Costs a few more fetches per pixel.";
> = 1.0;

uniform bool BilinearDirectionMerge <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_label = "Bilinear Direction Merge (quality)";
    ui_tooltip = "When a cascade is merged into the one below, the parent's light for a direction is read with bilinear filtering "
                 "between neighbouring direction cells instead of snapping to one cell. Smoother directions at no extra fetches. Leave "
                 "it on.";
> = true;

uniform float ProbeDepthSharpness <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2.0; ui_max = 64.0;
    ui_label = "Probe Edge Sharpness";
    ui_tooltip = "How strictly probes interpolate only with probes on the same surface (used by the gather and by cascade merging). "
                 "Higher = crisper silhouettes and less light leaking across edges. Lower = smoother but more bleed.";
> = 10.0;

uniform int ProbeWeightMode <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Relative depth + normal\0Surface plane distance\0";
    ui_label = "Probe Edge Weighting";
    ui_tooltip = "How the merge, gather and structure lookup decide that a neighbouring probe lies on the same surface. Relative depth + "
                 "normal: depth gap relative to distance times normal agreement. Surface plane distance: distance from the receiver's "
                 "tangent plane, which keeps floors and walls seen at grazing angles smooth. Probe Edge Sharpness scales both.";
> = 0;

uniform float ProbeNormalPower <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Probe Normal Agreement Power";
    ui_tooltip = "Only used with Relative depth + normal weighting. Probes count by their normal agreement raised to this. Higher = a "
                 "probe on a differently facing surface counts for much less (sharper creases).";
> = 5.325;

uniform float MergeSharpnessFalloff <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Merge Sharpness Falloff";
    ui_tooltip = "Makes the merge blend more freely in the coarse far cascades than in the fine near ones: Probe Edge Sharpness is "
                 "divided by 1 plus this times the cascade number. 0 = the same sharpness at every cascade.";
> = 0.075;

uniform float MergeHorizon <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "Merge Horizon Cutoff";
    ui_tooltip = "A parent probe is skipped for a direction that lies closer than this to its horizon. Avoids reading grazing directions "
                 "the parent's surface cannot see. 0 = off.";
> = 0.07;

uniform int EnergyCarryStart <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Energy Carry From Cascade";
    ui_tooltip = "Energy Carry applies to the light handed down by this cascade and every farther one (1 = nearest). 2 = every merge. "
                 "Higher = only the far cascades are boosted and near light stays as traced. Does nothing while Energy Carry is 1.";
> = 2;

uniform float MergeVisibility <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Merge Visibility Check";
    ui_tooltip = "When a cascade is merged into the one below, the straight line from the child probe to each parent probe is checked "
                 "against the depth buffer (3 taps). A parent hidden behind something (a pillar, a wall edge) is down-weighted by this "
                 "much, so light does not leak around corners. 0 = off.";
> = 1.0;

uniform float MergeVisibilityTolerance <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.3; ui_step = 0.005;
    ui_label = "Merge Visibility Tolerance";
    ui_tooltip = "How far, relative to its depth, a surface must stick out in front of the line between two probes to count as blocking "
                 "it. Higher = only clear occluders count (fewer false blocks on bumpy surfaces). Lower = stricter. Does nothing while "
                 "Merge Visibility Check is 0.";
> = 0.03;


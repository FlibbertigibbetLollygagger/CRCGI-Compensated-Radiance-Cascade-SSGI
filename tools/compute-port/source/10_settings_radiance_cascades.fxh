//! Settings radiance cascades
// ============================================================================
// SECTION: Radiance Cascades
// Cascade layout, rays and steps.
// ============================================================================

uniform int RaysPerCell <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 4; ui_step = 2;
    ui_label = "Rays Per Cell (2 or 4)";
    ui_tooltip = "Each probe direction traces this many stratified sub-rays and averages them. More = smoother, steadier cascades (the "
                 "temporal history smooths further). Cost grows linearly.\n"
                 "8 rays are not offered: at the default quarter resolution they made the whole effect 40 % slower than 4 and the picture no closer "
                 "to a path-traced one.";
> = 2;

uniform int StepsNear <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 3; ui_max = 12;
    ui_label = "Ray Steps: Cascades 1-2 (near)";
    ui_tooltip = "Samples per ray in cascades 1 and 2 (the short ones). Each ray only covers its own short interval, so a few are "
                 "enough. Raise it if thin geometry close to surfaces is missed. Cost grows linearly.";
> = 8;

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
                 "steps (steadier). Higher = light from farther across the screen, and more of it (Added Light Response keeps bright places from clipping). Look at Show Single Cascade.";
> = 1.15;

uniform int AdaptiveRays <
    ui_category = "Radiance Cascades"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Boost new areas\0Boost new areas, save on stable ones\0";
    ui_label = "Adaptive Ray Count";
    ui_tooltip = "Uses the temporal history to decide how many rays a probe needs. Where the surface was hidden last frame (its depth or "
                 "normal does not match, or it has no history yet) the probe traces 4 rays per cell, so newly revealed areas clean up "
                 "faster. 'Save' also traces one ray fewer where the history is settled (about three quarters of Frames Accumulated on the same surface).\n"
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
> = 0.41;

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

uniform int DiffuseModel <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Lambert\0Burley\0";
    ui_label = "Diffuse Model";
    ui_tooltip = "How a surface scatters the light that reaches it. Lambert: the same in every direction. Burley: the diffuse model of "
                 "Disney's principled shader. Seen at a grazing angle (a floor in the distance, the rim of a round object) rough surfaces are up "
                 "to twice as bright, most where the light comes from behind the camera, and smooth ones darker; seen head-on the two "
                 "models are the same. Worked out once per nearest probe.";
> = 1;

uniform float DiffuseRoughness <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Diffuse Roughness";
    ui_tooltip = "The roughness of an average surface for the Burley model (the image does not hold it). Higher = lighter grazing "
                 "angles, lower = darker ones. Roughness From Detail varies it from surface to surface. Does nothing with Diffuse Model at Lambert.";
> = 0.7;

uniform float RoughnessDetail <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Roughness From Detail";
    ui_tooltip = "Estimates each surface's roughness around Diffuse Roughness: fine grain in the picture (stone, soil, bark, cloth) and relief "
                 "finer than a probe make it rougher, an even surface (paint, metal, a polished floor) smoother. It is a guess from what the "
                 "picture shows. 0 = every surface has Diffuse Roughness. Does nothing with Diffuse Model at Lambert.";
> = 0.5;

uniform float GatherSmoothing <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Gather Smoothing (quality)";
    ui_tooltip = "How the final per-pixel GI reads the cascade probes. 0 = bilinear over 4 probes. Above 0 = a wider tent over 16 "
                 "probes: smoother GI and less blockiness on the probe grid (still edge-aware). Costs a few more fetches per pixel.";
> = 0.155;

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
> = 15.0;

uniform int ProbeWeightMode <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Relative depth + normal\0Surface plane distance\0";
    ui_label = "Probe Edge Weighting";
    ui_tooltip = "How the merge, gather and structure lookup decide that a neighbouring probe lies on the same surface. Relative depth + "
                 "normal: depth gap relative to distance times normal agreement. Surface plane distance: distance from the receiver's "
                 "tangent plane, which keeps floors and walls seen at grazing angles smooth. Probe Edge Sharpness scales both.";
> = 1;

uniform float ProbeNormalPower <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Probe Normal Agreement Power";
    ui_tooltip = "Only used with Relative depth + normal weighting. Probes count by their normal agreement raised to this. Higher = a "
                 "probe on a differently facing surface counts for much less (sharper creases).";
> = 10.0;

uniform float MergeSharpnessFalloff <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0;
    ui_label = "Merge Sharpness Falloff";
    ui_tooltip = "Makes the merge blend more freely in the coarse far cascades than in the fine near ones: Probe Edge Sharpness is "
                 "divided by 1 plus this times the cascade number. 0 = the same sharpness at every cascade.";
> = 1.5;

uniform float MergeHorizon <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.5;
    ui_label = "Merge Horizon Cutoff";
    ui_tooltip = "A parent probe is skipped for a direction that lies closer than this to its horizon. Avoids reading grazing directions "
                 "the parent's surface cannot see. 0 = off.";
> = 0.16;

uniform int EnergyCarryStart <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = CRCGI_CASCADES;
    ui_label = "Energy Carry From Cascade";
    ui_tooltip = "The two transfers act on the light of this cascade and every farther one (1 = nearest). 2 = from the second cascade on. Higher = "
                 "light from nearby arrives as traced and only light from farther out is carried. Does nothing while both transfers are 1.";
> = 4;

uniform float MergeVisibility <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Merge Visibility Check";
    ui_tooltip = "When a cascade is merged into the one below, the straight line from the child probe to each parent probe is checked "
                 "against the depth buffer at 3 places. On the coarse cascades each place is a patch a quarter of the spacing wide and counts by the share of "
                 "it that is blocked, so a wall blocks in full, grass and leaves in part, and the floor the probe stands on never. A parent hidden behind something (a pillar, "
                 "a wall edge) is down-weighted by up to this much, so light does not leak around corners. 0 = off.";
> = 0.7;

uniform float MergeVisibilityTolerance <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.3; ui_step = 0.005;
    ui_label = "Merge Visibility Tolerance";
    ui_tooltip = "How far, relative to its depth, a surface must stick out in front of the line between two probes to start blocking "
                 "it. It blocks more the farther it stands out and fully at 4 times this. Higher = only clear occluders count (less taken away in grass and on bumpy surfaces). Lower = stricter (the coarse cascades up to 10 % "
                 "more than the first merge, which keeps this value). Do not set it much below the depth buffer's own noise. "
                 "Does nothing while Merge Visibility Check is 0.";
> = 0.01;

uniform float MergeSkyTolerance <
    ui_category = "Merge & Gather"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.9; ui_step = 0.01;
    ui_label = "Merge Sky Occlusion Tolerance";
    ui_tooltip = "How much of the sky a place would see may be covered before the cascades take sky light away from it. The cover is what "
                 "the merged cascades found (big overhangs, hallways), and at least what the CTAO found right above the place (eaves, "
                 "ledges; it needs Broad Range above 0). 0 = any cover counts. Higher = only deep cover does, and half-open places get as much sky "
                 "light as open ones. It shows as far as Sky Light Strength does. Does nothing without Sky Light.";
> = 0.05;


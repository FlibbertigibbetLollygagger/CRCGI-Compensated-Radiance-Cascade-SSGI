//! Settings occlusion
// ============================================================================
// SECTION: CTAO
// Darkening of enclosed places (crevices, corners, the foot of objects, overhangs), from a two-stage visibility bitmask (at half the
// screen resolution by default): a crisp contact stage on the full-resolution depth and a broad stage on the measured geometry.
// ============================================================================

uniform float OcclusionAmount <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Occlusion Amount";
    ui_tooltip = "How much darker places that are more enclosed than their surroundings get (crevices, joints, corners, the foot of an "
                 "object, the ground under an overhang). Higher = darker; above 1 the darkening keeps deepening (2 = twice the "
                 "contrast of 1). 0 = off and every occlusion pass is skipped (it costs nothing). Below 0 the opposite: those places "
                 "get more bounce light, as if the walls around them filled them with light (-1 strongest).\n"
                 "Look at CTAO View > Occlusion.";
> = 1.0;

uniform float OcclusionPenumbra <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Occlusion Penumbra";
    ui_tooltip = "Spreads the outer blur taps with blocker distance. Inner taps stay close for contact detail. Set to 0 for a fixed radius.";
> = 0.3;

uniform float SkyOcclusionTolerance <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 0.9; ui_step = 0.01;
    ui_label = "Sky Occlusion Tolerance";
    ui_tooltip = "Overhangs, arches, eaves and ladders above a place (what the broad stage finds on the side of each slice that points "
                 "up) shade it from the sky, on top of the contact occlusion. This is how much of the sky above may be blocked before "
                 "that starts: 0 = any overhang shades, higher = only deep cover does. It follows Occlusion Amount and the Sky "
                 "Occlusion Contrast curve, and needs Broad Range above 0.";
> = 0.05;

uniform float ContactRadiusTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0; ui_step = 0.05;
    ui_label = "Contact Radius (texels)";
    ui_tooltip = "How far the crisp contact stage reaches around each place, in effect texels (the same at every screen resolution). "
                 "It reads the full-resolution depth, so joints, cracks and the line where objects touch stay sharp. The broad stage "
                 "starts where this ends.";
> = 3.0;

uniform float BroadRangeTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 64.0; ui_step = 0.25;
    ui_label = "Broad Range (texels)";
    ui_tooltip = "Extra range in effect texels beyond Contact Radius. Geometric steps read front depth and silhouette thickness together. Sparse steps can miss fine occluders. Set to 0 for contact only.";
> = 24.0;

uniform float BroadStrength <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Broad Strength";
    ui_tooltip = "How much the broad stage's occluders count against the contact stage's. 1 = the same weight; lower = soft, light "
                 "grounding with crisp contact; higher = heavier architectural occlusion (above 1 an occluder found far away counts more "
                 "than its share of the sky it covers). Does nothing while Broad Range is 0.";
> = 1.0;

uniform float OcclusionSurroundTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 8.0; ui_step = 0.05;
    ui_label = "Occlusion Surround (texels)";
    ui_tooltip = "The size of the area each place is compared with, in effect texels: only places more enclosed than their surroundings "
                 "darken, so a flat floor stays as bright as it is while the corner where it meets a wall darkens. Small = tight joints "
                 "and cracks only. Larger = occlusion at the foot of objects too. Cost does not depend on it.";
> = 1.2;

uniform float ContactBiasTexels <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Contact Depth Bias (texels)";
    ui_tooltip = "How far off its surface each place is lifted before it looks around, in effect texels. Too low: flat surfaces occlude "
                 "themselves (speckle, stripes on slopes). Too high: shallow crevices vanish. Raise it if flat walls look dirty in CTAO "
                 "View > Occlusion.";
> = 1.0;

uniform int BitmaskSlices <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 4;
    ui_label = "Contact Slices";
    ui_tooltip = "Each slice samples both directions. The rotation varies spatially and stays fixed between frames. Higher values reduce directional noise and cost more.";
> = 1;

uniform int BitmaskSteps <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 16;
    ui_label = "Contact Steps";
    ui_tooltip = "Full-resolution depth samples per direction of a slice in the contact stage (twice this per slice). More = small "
                 "occluders are missed less often, cost grows with it.";
> = 4;

uniform int BroadSteps <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 2; ui_max = 8;
    ui_label = "Broad Steps";
    ui_tooltip = "Samples per direction beyond Contact Radius. More steps reduce gaps between samples and increase cost.";
> = 8;

uniform float BitmaskStepPower <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 3.0; ui_step = 0.05;
    ui_label = "Contact Step Spacing";
    ui_tooltip = "1 = the contact stage's samples are evenly spaced over Contact Radius; higher = packed near the place and spread out "
                 "further away (finer contact, coarser reach).";
> = 1.15;

uniform float BitmaskThickness <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Occlusion Thickness Scale";
    ui_tooltip = "Scales the capped silhouette thickness in both occlusion stages (the same measurement the GI's rays use). At 0 the masks are empty.";
> = 0.2;

uniform float ContactThinRejection <
    ui_category = "CTAO"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 2.0; ui_step = 0.01;
    ui_label = "Thin Feature Rejection";
    ui_tooltip = "How firmly foliage, grass, wires and other features too thin to measure are kept out of the contact occlusion: as "
                 "receivers (they get none) and as blockers (they cast none). 1 = as designed. Lower = thin features take part more "
                 "(0 = none is rejected, more shadow on them and from them, more shimmer). Higher = thinner features are rejected too.";
> = 0.5;


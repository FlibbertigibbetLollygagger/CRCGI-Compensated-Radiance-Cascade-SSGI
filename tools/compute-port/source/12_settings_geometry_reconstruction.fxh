//! Settings geometry reconstruction
// ============================================================================
// SECTION: Geometry Reconstruction
// How normals are rebuilt from depth.
// ============================================================================

uniform float SilhouetteAngle <
    ui_category = "Geometry Reconstruction"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1.0; ui_max = 30.0;
    ui_label = "Silhouette Angle (degrees)";
    ui_tooltip = "A depth step between neighbouring pixels that is steeper than a surface this close to edge-on counts as a silhouette, "
                 "not a slope. Higher = more steps count as silhouettes. Used by the normals rebuilt from depth (cascades, the full-resolution "
                 "geometry of the upsample and the Occlusion).";
> = 7.0;

uniform bool SmoothNormals <
    ui_category = "Geometry Reconstruction"; ui_category_closed = true;
    ui_label = "Smoothed Normals";
    ui_tooltip = "Averages each normal rebuilt from depth with the rebuilt normals of 4 neighbours, for calmer GI and Occlusion on rough "
                 "detail and noisy depth (normal denoising). Applies to the cascade-resolution geometry and to the full-resolution "
                 "geometry of the upsample and the Occlusion; thin features keep their camera-facing normal. Off = the normals as rebuilt "
                 "(no extra cost).";
> = true;

uniform float NormalSmoothTexels <
    ui_category = "Geometry Reconstruction"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.15; ui_max = 1.5; ui_step = 0.01;
    ui_label = "Normal Smoothing Radius (texels)";
    ui_tooltip = "Distance of the 4 neighbours averaged into each rebuilt normal, in effect texels (CRCGI_RESOLUTION_DIVISOR screen "
                 "pixels each). Larger = calmer normals and rounder corners. Does nothing with Smoothed Normals off.";
> = 1.4;

uniform float NormalSmoothEdgeStop <
    ui_category = "Geometry Reconstruction"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Normal Smoothing Edge Stop";
    ui_tooltip = "Leaves neighbours that are off this pixel's surface plane out of the normal average. 0 = every neighbour counts (a "
                 "twig blends with the wall behind it), 1 = full edge stop. Does nothing with Smoothed Normals off.";
> = 0.17;

// ============================================================================
// SECTION: GI Upsample
// The edge-aware upsample of the GI to full resolution.
// ============================================================================

uniform int UpsampleMode <
    ui_category = "GI Upsample"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Edge-aware, surface plane\0Edge-aware, relative depth\0Bilinear\0";
    ui_label = "GI Upsample";
    ui_tooltip = "How the denoised GI reaches full resolution. Edge-aware: each pixel only takes light from effect texels on its own "
                 "surface, and a thin feature that matches none takes the closest in depth instead of a blend of other surfaces. Surface "
                 "plane judges by distance from the pixel's tangent plane, relative depth by the depth gap. Bilinear: plain filtering "
                 "(cheapest, halos at depth edges).";
> = 1;

uniform float UpsampleDepthSharpness <
    ui_category = "GI Upsample"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.1; ui_max = 8.0;
    ui_label = "Upsample Edge Sharpness";
    ui_tooltip = "How strictly the edge-aware upsample sticks to the pixel's own surface. Higher = crisper edges, but thin features may "
                 "pick a single tap. Lower = softer, more halo risk. Does nothing with Bilinear.";
> = 2.75;

uniform float UpsampleNormalPower <
    ui_category = "GI Upsample"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.5; ui_max = 16.0;
    ui_label = "Upsample Normal Power";
    ui_tooltip = "Upsample taps count by their normal agreement raised to this. Higher = sharper at creases. Does nothing with Bilinear.";
> = 1.055;


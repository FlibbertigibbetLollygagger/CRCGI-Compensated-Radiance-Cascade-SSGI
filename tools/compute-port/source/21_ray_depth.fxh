//! Ray depth
// Ray march through one cascade interval. Returns 0 = escaped, 1 = hit (hitRad valid), 2 = blocked,
// 3 = left the screen onto the continued border pixel (hitRad valid, already scaled by the extension).
// ----------------------------------------------------------------------------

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

// lim = RayDepthDriftLimit * DepthTolScale(zO): fixed for the whole ray, so the caller works it out once.
float2 RayDrift(float travelPx, float3 D, float zO, float a, float pixA, float lim)
{
    float den = 1.0 - travelPx * pixA * zO * D.z / max(a, 1.0e-6 * zO);
    if (den <= 1e-6)
        return float2(0.0, 0.0);   // the ray reaches its vanishing point before this
    float delta = zO / den - zO;
    return float2(sign(delta) * SoftDepthCap(abs(delta), lim), 1.0);
}

// Where cascade 'level' sits along the ray, in internal travel units (screen pixels / RES_SCALE; never shown in the UI).

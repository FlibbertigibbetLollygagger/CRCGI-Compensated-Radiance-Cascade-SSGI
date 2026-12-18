//! Edge blend
// ----------------------------------------------------------------------------
// Composite
// ----------------------------------------------------------------------------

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

// Neighbourhood blending, with the weights found here: across this pixel's own top and left edges, and across the top edge of the
// pixel below and the left edge of the pixel to the right (the weights those edges give this pixel). Three reads of the edge texture
// decide; only a pixel on or next to an edge searches, and a pixel with nothing to blend is discarded, so the composited picture stays
// as it is there. (One pass: the weights are not stored for a second pass, which saves a full-screen pass, its clear and its texture.)
float4 PS_EdgeAABlend(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!EdgeAAOn() || !SceneHasDepth())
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


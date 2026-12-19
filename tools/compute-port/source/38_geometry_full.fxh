//! Geometry full
// ----------------------------------------------------------------------------
// Pass: full-resolution geometry. The upsample and the Occlusion work per screen pixel, and their weights need the normal of that very
// pixel: a robust 3 x 3 plane fit (the same fit as everywhere, edges ignored), instead of the 4-tap rebuild each
// of them made for itself. The same 8 taps (plus 4 at 2 pixels) find thin features at full resolution: a pixel in front of both sides
// along one of four axes 1 pixel away, or along x or y 2 pixels away, by 0.3 % of its depth or more (fully thin at 0.9 %). A thin pixel's normal turns
// towards the camera, as in the Prep pass (a rebuilt normal is noise there).
// The result is stored for 1 of every 2 pixels per axis (GEO_W x GEO_H, GeoSource): each texel is computed exactly as before from its
// own pixel's full-resolution neighbours, so the normal, the thin test and the Normal Smoothing Radius (in screen pixels) keep their
// meaning; readers pick the texel on their own surface (GeoFullAt). The silhouettes of the edge anti-aliasing need every pixel and
// have their own full-resolution pass (Edges).
// ----------------------------------------------------------------------------
#if CRCGI_EDGE_AA
// Silhouette test for the edge anti-aliasing, in inverse depth (linear across the screen on any plane): the step from this pixel to
// its neighbour must be a depth step of more than the threshold (relative) and more than twice the slope on either side of it, so a
// slanted floor or wall, however steep, never counts. The sky counts as infinitely far.
float EdgeAAThreshold() { return lerp(0.03, 0.01, EdgeAAQuality); }
float EdgeW(float z) { return (z < SkyDepthThreshold) ? 1.0 / max(z, 1e-6) : 0.0; }
float EdgeStep(float zIn, float zP, float zN, float zNN)   // zIn = the pixel on this side, zP = this pixel, zN / zNN = across the edge
{
    float wIn = EdgeW(zIn), wP = EdgeW(zP), wN = EdgeW(zN), wNN = EdgeW(zNN);
    float jump = abs(wN - wP);
    float slope = max(abs(wP - wIn), abs(wNN - wN));
    return (jump > EdgeAAThreshold() * max(wN, wP) && jump > 2.0 * slope) ? 1.0 : 0.0;
}
#endif

float4 PS_GeoFull(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!GeometryOn())
        discard;                                   // read by the GI and the Occlusion only
    uv = (float2(GeoSource(int2(floor(pos.xy)))) + 0.5) / float2(BUFFER_WIDTH, BUFFER_HEIGHT);   // the screen pixel of this texel
    float z = GetStabilizedLinearDepth(uv);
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
            float da = GetStabilizedLinearDepth(uv + o) - z;
            float db = GetStabilizedLinearDepth(uv - o) - z;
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

#if CRCGI_EDGE_AA
// Pass: the silhouettes of every screen pixel for the edge anti-aliasing (left and top side), from 7 depth taps.
float4 PS_Edges(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!EdgeAAOn())
        discard;                                   // read by the edge anti-aliasing only
    if (!SceneHasDepth())
        return float4(0, 0, 0, 0);                 // no depth (a menu, a map): no silhouettes, and no depth read
    float2 px = ReShade::PixelSize;
    float z = GetLinearDepth(uv);
    if (z >= SkyDepthThreshold)
    {
        // Sky: an edge wherever the neighbour to the left or above is not sky.
        return float4((GetLinearDepth(uv - float2(px.x, 0)) < SkyDepthThreshold) ? 1.0 : 0.0,
                      (GetLinearDepth(uv - float2(0, px.y)) < SkyDepthThreshold) ? 1.0 : 0.0, 0.0, 0.0);
    }
    z = max(z, 1e-4);
    // Left edge: right neighbour | this | left | 2 left. Top edge: below | this | above | 2 above.
    return float4(EdgeStep(GetLinearDepth(uv + float2(px.x, 0)), z, GetLinearDepth(uv - float2(px.x, 0)), GetLinearDepth(uv - float2(2.0 * px.x, 0))),
                  EdgeStep(GetLinearDepth(uv + float2(0, px.y)), z, GetLinearDepth(uv - float2(0, px.y)), GetLinearDepth(uv - float2(0, 2.0 * px.y))),
                  0.0, 0.0);
}
#endif

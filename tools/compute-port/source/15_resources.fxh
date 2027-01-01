//! Resources
// ----------------------------------------------------------------------------
// Textures / samplers
// ----------------------------------------------------------------------------

// Cascade-resolution geometry, split by how it is read.
// GeoZ: linear depth in full float precision. The ray march, the segment visibility and the depth pyramid read only this.
// GeoN: xy = octahedral view-space normal, z = linear depth in half precision (sky stored as 4; for weights and tests, never for hits),
//       w = object thickness. The denoise, upsample, temporal and probe-weight taps read only this (8 bytes instead of 16).
texture2D CRCGIV50_GeoZ { Width = RC_HALF_W; Height = RC_HALF_H; Format = R32F; };
texture2D CRCGIV50_GeoN { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sGeoZ { Texture = CRCGIV50_GeoZ; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sGeoN { Texture = CRCGIV50_GeoN; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// Thin-feature amount of each texel (0 = solid surface, 1 = a feature too thin to rebuild: foliage, grass, wires), from the depth
// selection of the Prep pass. The Occlusion fades out on it.
texture2D CRCGIV50_Thin { Width = RC_HALF_W; Height = RC_HALF_H; Format = R8; };
sampler2D sThin { Texture = CRCGIV50_Thin; };

// rgb = light a ray picks up where it hits, a = display luminance (change detection).
// Mips for the cone blur.
texture2D CRCGIV50_Rad { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 6; };
sampler2D sRad { Texture = CRCGIV50_Rad; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; };

// The cascades. rgb = merged radiance, a = transmittance: the share of rays that reached nothing (1 = open, 0 = hit/blocked).
// Linear filtering is used by the bilinear direction merge.
texture2D CRCGIV50_C0 { Width = RC_ATLAS_W0; Height = RC_ATLAS_H0; Format = RGBA16F; };
texture2D CRCGIV50_C1 { Width = RC_ATLAS_W1; Height = RC_ATLAS_H1; Format = RGBA16F; };
texture2D CRCGIV50_C2 { Width = RC_ATLAS_W2; Height = RC_ATLAS_H2; Format = RGBA16F; };
texture2D CRCGIV50_C3 { Width = RC_ATLAS_W3; Height = RC_ATLAS_H3; Format = RGBA16F; };
#if CRCGI_CASCADES >= 5
    texture2D CRCGIV50_C4 { Width = RC_ATLAS_W4; Height = RC_ATLAS_H4; Format = RGBA16F; };
#else
    texture2D CRCGIV50_C4 { Width = 1; Height = 1; Format = RGBA16F; };     // unused at 4 cascades
#endif
#if CRCGI_CASCADES >= 6
    texture2D CRCGIV50_C5 { Width = RC_ATLAS_W5; Height = RC_ATLAS_H5; Format = RGBA16F; };
#else
    texture2D CRCGIV50_C5 { Width = 1; Height = 1; Format = RGBA16F; };     // unused below 6 cascades
#endif
sampler2D sC0 { Texture = CRCGIV50_C0; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC1 { Texture = CRCGIV50_C1; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC2 { Texture = CRCGIV50_C2; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC3 { Texture = CRCGIV50_C3; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC4 { Texture = CRCGIV50_C4; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sC5 { Texture = CRCGIV50_C5; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
#if CRCGI_CASCADES >= 7
texture2D CRCGIV50_C6 { Width = RC_ATLAS_W6; Height = RC_ATLAS_H6; Format = RGBA16F; };
sampler2D sC6 { Texture = CRCGIV50_C6; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
#endif
#if CRCGI_CASCADES >= 8
texture2D CRCGIV50_C7 { Width = RC_ATLAS_W7; Height = RC_ATLAS_H7; Format = RGBA16F; };
sampler2D sC7 { Texture = CRCGIV50_C7; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
#endif

// Probe tables: what every texel of a probe needs that depends only on the probe, computed once per probe (one texel per probe).
// G: xy = where the probe sits (uv), z = its depth, w = history validity of the probe (0 = new area, 1 = settled).
// W: weights of the 4 bilinear parent probes for the merge (probe weight x bilinear weight; the merge divides by these).
// H: weights of the 4 history probes of the far-cascade accumulation, already normalised.
// R: xy = first history probe index, z = history trust, w = the 4 parent segment visibilities, packed (0 = all clear).
#define CRCGI_DEFINE_PROBE_TABLE(L, TW, TH) \
    texture2D CRCGIV50_PT##L##G { Width = TW; Height = TH; Format = RGBA32F; }; \
    texture2D CRCGIV50_PT##L##W { Width = TW; Height = TH; Format = RGBA32F; }; \
    texture2D CRCGIV50_PT##L##H { Width = TW; Height = TH; Format = RGBA16F; }; \
    texture2D CRCGIV50_PT##L##R { Width = TW; Height = TH; Format = RGBA32F; }; \
    sampler2D sPT##L##G { Texture = CRCGIV50_PT##L##G; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; }; \
    sampler2D sPT##L##W { Texture = CRCGIV50_PT##L##W; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; }; \
    sampler2D sPT##L##H { Texture = CRCGIV50_PT##L##H; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; }; \
    sampler2D sPT##L##R { Texture = CRCGIV50_PT##L##R; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
CRCGI_DEFINE_PROBE_TABLE(0, RC_PROBES_W0, RC_PROBES_H0)
CRCGI_DEFINE_PROBE_TABLE(1, RC_PROBES_W1, RC_PROBES_H1)
CRCGI_DEFINE_PROBE_TABLE(2, RC_PROBES_W2, RC_PROBES_H2)
CRCGI_DEFINE_PROBE_TABLE(3, RC_PROBES_W3, RC_PROBES_H3)
#if CRCGI_CASCADES >= 5
CRCGI_DEFINE_PROBE_TABLE(4, RC_PROBES_W4, RC_PROBES_H4)
#else
CRCGI_DEFINE_PROBE_TABLE(4, 1, 1)
#endif
#if CRCGI_CASCADES >= 6
CRCGI_DEFINE_PROBE_TABLE(5, RC_PROBES_W5, RC_PROBES_H5)
#else
CRCGI_DEFINE_PROBE_TABLE(5, 1, 1)
#endif
#if CRCGI_CASCADES >= 7
CRCGI_DEFINE_PROBE_TABLE(6, RC_PROBES_W6, RC_PROBES_H6)
#endif
#if CRCGI_CASCADES >= 8
CRCGI_DEFINE_PROBE_TABLE(7, RC_PROBES_W7, RC_PROBES_H7)
#endif

// Gathered GI at cascade resolution: rgb = GI (physical light, no bounce shaping yet), a = cascade transmittance (the light guard of
// the temporal accumulation, the visibility debug views).
texture2D CRCGIV50_Raw { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sRaw { Texture = CRCGIV50_Raw; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sRawLin { Texture = CRCGIV50_Raw; };   // debug view between texels

// Per cascade-0 probe: rgb = mean radiance, a = mean transmittance of its cells;
// P0B.r = sky-weighted transmittance, gba = sky map colour.
texture2D CRCGIV50_P0A { Width = RC_P0_W; Height = RC_P0_H; Format = RGBA16F; };
texture2D CRCGIV50_P0B { Width = RC_P0_W; Height = RC_P0_H; Format = RGBA16F; };
sampler2D sP0A { Texture = CRCGIV50_P0A; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sP0B { Texture = CRCGIV50_P0B; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Temporal accumulation of the raw gather, kept before the blur: rgb = GI (physical), a = linear depth. This is the light every
// feedback path reads (multibounce, relit pickup), so the blur never feeds back into the rays. Hist = last frame's copy: every pass
// before the temporal one reads this name (the compute build swaps the two textures, so TA holds an older frame until it is written).
texture2D CRCGIV50_TA { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sTA    { Texture = CRCGIV50_TA; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sTALin { Texture = CRCGIV50_TA; };
#if CRCGI_SECONDARY_DIVISOR > 0
texture2D CRCGIV50_Hist { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
#else
texture2D CRCGIV50_Hist { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 5; };   // mips: the per-hit multibounce read
#endif
sampler2D sHist { Texture = CRCGIV50_Hist; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHistLin { Texture = CRCGIV50_Hist; };
// Moments of the accumulated GI (r = mean luminance, g = mean of squares -> per-pixel variance) and last frame's copy.
texture2D CRCGIV50_Mom     { Width = RC_HALF_W; Height = RC_HALF_H; Format = RG16F; };
texture2D CRCGIV50_MomPrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = RG16F; };
sampler2D sMom     { Texture = CRCGIV50_Mom;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sMomPrev { Texture = CRCGIV50_MomPrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Denoise (a-trous ping-pong): rgb = GI, a = variance.
// Den = the result: rgb = GI after bounce shaping (what is shown), a = the image's luminance at the texel (Luma.r, for Surface Albedo
// Response: the upsample reads both with one fetch).
texture2D CRCGIV50_DenTmp  { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
texture2D CRCGIV50_DenTmp2 { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
texture2D CRCGIV50_Den     { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sDenTmp  { Texture = CRCGIV50_DenTmp; };
sampler2D sDenTmp2 { Texture = CRCGIV50_DenTmp2; };
sampler2D sDen     { Texture = CRCGIV50_Den; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sDenLin  { Texture = CRCGIV50_Den; };

// Once per frame: sky tint (current frame only).
texture2D CRCGIV50_SkyA { Width = 1; Height = 1; Format = RGBA16F; };
sampler2D sSkyA { Texture = CRCGIV50_SkyA; };
texture2D CRCGIV50_TM { Width = 1; Height = 1; Format = RGBA32F; };       // tonemapper conversion: x = exposure gain
sampler2D sTM { Texture = CRCGIV50_TM; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV50_Lum { Width = 1; Height = 1; Format = RGBA16F; };            // screen average brightness (log average of the surfaces in view)
sampler2D sLum { Texture = CRCGIV50_Lum; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Motion flow: colour of this frame and of the previous one (cascade resolution, with mips), and a coarse-to-fine block-matching
// flow on their mips. Flow.xy = where the picture moved since last frame (full-res px, previous -> current), Flow.z = how badly the
// best match still disagrees (mean luminance difference).
texture2D CRCGIV50_Luma     { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 4; };   // rgb = Y Co Cg of the image
texture2D CRCGIV50_LumaPrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; MipLevels = 4; };   // rgb = Y Co Cg, previous frame
sampler2D sLuma     { Texture = CRCGIV50_Luma; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; };
sampler2D sLumaPrev { Texture = CRCGIV50_LumaPrev; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; };
texture2D CRCGIV50_AgePrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = R16F; };
sampler2D sAgePrev  { Texture = CRCGIV50_AgePrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// Frames of history behind each pixel of the accumulated GI.
texture2D CRCGIV50_Age { Width = RC_HALF_W; Height = RC_HALF_H; Format = R16F; };
sampler2D sAge { Texture = CRCGIV50_Age; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV50_Flow3 { Width = RC_HALF_W / 8; Height = RC_HALF_H / 8; Format = RGBA16F; };
texture2D CRCGIV50_Flow2 { Width = RC_HALF_W / 4; Height = RC_HALF_H / 4; Format = RGBA16F; };
texture2D CRCGIV50_Flow1 { Width = RC_HALF_W / 2; Height = RC_HALF_H / 2; Format = RGBA16F; };
texture2D CRCGIV50_Flow0 { Width = RC_HALF_W;     Height = RC_HALF_H;     Format = RGBA16F; };
sampler2D sFlow3 { Texture = CRCGIV50_Flow3; };
sampler2D sFlow2 { Texture = CRCGIV50_Flow2; };
sampler2D sFlow1 { Texture = CRCGIV50_Flow1; };
sampler2D sFlow0 { Texture = CRCGIV50_Flow0; };

// Last frame's GeoN (to validate reprojected history) and the min / max depth pyramid of this frame's geometry:
// rg = (nearest, farthest) surface depth in the footprint, sky ignored (min 1 / max 0 where there is only sky). Half precision is
// enough for both: they are compared with tolerances of a percent or more of the depth, never used as hit positions.
texture2D CRCGIV50_GeoPrev { Width = RC_HALF_W; Height = RC_HALF_H; Format = RGBA16F; };
sampler2D sGeoPrev { Texture = CRCGIV50_GeoPrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
texture2D CRCGIV50_Pyr1 { Width = RC_HALF_W / 2; Height = RC_HALF_H / 2; Format = RG16F; };
texture2D CRCGIV50_Pyr2 { Width = RC_HALF_W / 4; Height = RC_HALF_H / 4; Format = RG16F; };
texture2D CRCGIV50_Pyr3 { Width = RC_HALF_W / 8; Height = RC_HALF_H / 8; Format = RG16F; };
sampler2D sPyr1 { Texture = CRCGIV50_Pyr1; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sPyr2 { Texture = CRCGIV50_Pyr2; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sPyr3 { Texture = CRCGIV50_Pyr3; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };

// Per-cascade history of the accumulated cascades (levels 1 and up = cascades 2 to 8, see Far Cascades: Accumulate From).
// Written by the pass of cascade 1 (Cascade0, the last cascade of the frame), so no separate copy pass is needed.
texture2D CRCGIV50_HC1 { Width = RC_ATLAS_W1; Height = RC_ATLAS_H1; Format = RGBA16F; };
texture2D CRCGIV50_HC2 { Width = RC_ATLAS_W2; Height = RC_ATLAS_H2; Format = RGBA16F; };
texture2D CRCGIV50_HC3 { Width = RC_ATLAS_W3; Height = RC_ATLAS_H3; Format = RGBA16F; };
#if CRCGI_CASCADES >= 5
    texture2D CRCGIV50_HC4 { Width = RC_ATLAS_W4; Height = RC_ATLAS_H4; Format = RGBA16F; };
#else
    texture2D CRCGIV50_HC4 { Width = 1; Height = 1; Format = RGBA16F; };
#endif
#if CRCGI_CASCADES >= 6
    texture2D CRCGIV50_HC5 { Width = RC_ATLAS_W5; Height = RC_ATLAS_H5; Format = RGBA16F; };
#else
    texture2D CRCGIV50_HC5 { Width = 1; Height = 1; Format = RGBA16F; };
#endif
sampler2D sHC1 { Texture = CRCGIV50_HC1; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHC2 { Texture = CRCGIV50_HC2; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHC3 { Texture = CRCGIV50_HC3; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHC4 { Texture = CRCGIV50_HC4; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sHC5 { Texture = CRCGIV50_HC5; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#if CRCGI_CASCADES >= 7
texture2D CRCGIV50_HC6 { Width = RC_ATLAS_W6; Height = RC_ATLAS_H6; Format = RGBA16F; };
sampler2D sHC6 { Texture = CRCGIV50_HC6; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#endif
#if CRCGI_CASCADES >= 8
texture2D CRCGIV50_HC7 { Width = RC_ATLAS_W7; Height = RC_ATLAS_H7; Format = RGBA16F; };
sampler2D sHC7 { Texture = CRCGIV50_HC7; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#endif

// Full-resolution geometry at half the screen per axis (GEO_W x GEO_H): each texel is one screen pixel (GeoSource), rg =
// octahedral normal, b = thin feature (1 = a pixel in front of both sides 1 pixel away along 4 axes or 2 pixels away along x or y: a
// twig, a wire, a blade of grass), a = that pixel's linear depth, so a reader can tell which texel lies on its own surface
// (GeoFullAt). Read by Prep, the upsample (receiver normal), the Occlusion and the resolve.
texture2D CRCGIV50_GeoFull { Width = GEO_W; Height = GEO_H; Format = RGBA16F; };
sampler2D sGeoFull { Texture = CRCGIV50_GeoFull; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#if CRCGI_EDGE_AA
// Edge anti-aliasing: silhouette edges of every pixel (r = on its left side, g = on its top side), at full resolution (Edges pass).
texture2D CRCGIV50_Edges   { Width = BUFFER_WIDTH; Height = BUFFER_HEIGHT; Format = RG8; };
sampler2D sEdges { Texture = CRCGIV50_Edges; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
#endif

// The occlusion's two-stage visibility bitmask, at the occlusion resolution (CRCGI_OCCLUSION_DIVISOR; by default half the screen):
// x = this frame's visibility, y = the linear depth it belongs to (the filter, the upsample and the history weigh by it). Only rendered
// while Occlusion Amount is not 0.
texture2D CRCGIV50_ContactAcc  { Width = CT_W; Height = CT_H; Format = RGBA16F; };   // x = visibility, y = depth, z = occluder distance (pixels), w = thin mark
// How much of the sky above a place the occlusion's broad stage found open (1 = all of it, or nothing known). Next frame's cascades read it.
texture2D CRCGIV50_ContactSky  { Width = CT_W; Height = CT_H; Format = R8; };
sampler2D sContactSky     { Texture = CRCGIV50_ContactSky;  MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sContactAcc     { Texture = CRCGIV50_ContactAcc;  MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// Flat tiles: per 8 x 8 cascade texels, the plane of the tile's inverse depth (rg = slope per texel, b = at the tile's centre) and how
// far its texels stand off it (a, relative; 1 = not one surface), then whether nothing within the occlusion's whole reach stands above
// that plane (ContactFlat, 1 = nothing: the middle of a wall or floor, where the bitmask is not built).
texture2D CRCGIV50_ContactTiles { Width = CT_TILES_W; Height = CT_TILES_H; Format = RGBA32F; };
texture2D CRCGIV50_ContactFlat  { Width = CT_TILES_W; Height = CT_TILES_H; Format = R8; };
sampler2D sContactTiles   { Texture = CRCGIV50_ContactTiles; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sContactFlat    { Texture = CRCGIV50_ContactFlat;  MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// Full filter: history pass (ContactTemporal, last frame's = ContactHist), then the blur ping-pong.
texture2D CRCGIV50_ContactTemporal { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactTemporal { Texture = CRCGIV50_ContactTemporal; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
texture2D CRCGIV50_ContactHist { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactHist    { Texture = CRCGIV50_ContactHist; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
// T1 = horizontal result, T2 = final, with b = the surround the Occlusion compares it with (the plane-weighted ring of radius Occlusion
// Surround Range around the texel).
texture2D CRCGIV50_ContactT1 { Width = CT_W; Height = CT_H; Format = RGBA16F; };
texture2D CRCGIV50_ContactT2 { Width = CT_W; Height = CT_H; Format = RGBA16F; };
sampler2D sContactT1      { Texture = CRCGIV50_ContactT1;   MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
sampler2D sContactT2      { Texture = CRCGIV50_ContactT2;   MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sContactT2Lin   { Texture = CRCGIV50_ContactT2;   MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; };
#if CRCGI_SECONDARY_DIVISOR > 0
// Multibounce map: last frame's accumulated GI reprojected onto this frame's surfaces, premultiplied by its validity (rgb) with the
// validity in alpha, mipped so a ray can read it over the penumbra of the cascade that found the hit.
texture2D CRCGIV50_MB { Width = SEC_W; Height = SEC_H; Format = RGBA16F; MipLevels = 5; };
sampler2D sMB { Texture = CRCGIV50_MB; MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = LINEAR; AddressU = CLAMP; AddressV = CLAMP; };
#endif

// Off-screen canvas (the radiance cache of what left the screen), in two textures:
// Canvas:  rgb = the light a ray picks up there (pickup and bounce), a = trust (1 = seen this frame, fading once off screen; the light
//          itself is kept at full strength).
// CanvasZ: r = distance from the camera, in full float (0 = nothing known yet). A distance, not the linear depth, because it stays
//          the same when the camera turns: the depth of a remembered point is rebuilt for wherever it sits on the canvas now.
//          g = contact occlusion: how occluded the surface was (1 - its filtered contact visibility) x Canvas Occlusion Memory.
//          b = cascade enclosure: the share of the GI's rays that found something there (1 - the cascades' transmittance).
//          a = trust, the same as the canvas's (a ray takes it through CanvasTrustCurve).
//          g and b are taken from last frame's results where the picture moved from, only if that was the same surface (depth within
//          5 %); they stay as they were stored while the texel is off screen, and the trust alone fades.
// A ray reads CanvasZ first (16 bytes) and the light only where it can hit.
texture2D CRCGIV50_Canvas      { Width = CANVAS_W; Height = CANVAS_H; Format = RGBA16F; };
texture2D CRCGIV50_CanvasPrev  { Width = CANVAS_W; Height = CANVAS_H; Format = RGBA16F; };
texture2D CRCGIV50_CanvasZ     { Width = CANVAS_W; Height = CANVAS_H; Format = RGBA32F; };
texture2D CRCGIV50_CanvasZPrev { Width = CANVAS_W; Height = CANVAS_H; Format = RGBA32F; };
sampler2D sCanvas      { Texture = CRCGIV50_Canvas;      MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
sampler2D sCanvasPrev  { Texture = CRCGIV50_CanvasPrev;  MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
sampler2D sCanvasZ     { Texture = CRCGIV50_CanvasZ;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
sampler2D sCanvasZPrev { Texture = CRCGIV50_CanvasZPrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };

// The world-space canvas, a cube map around an anchor point near the camera, in directions that stay fixed to the world:
// Cube:  rgb = the light a ray picks up there (pickup and bounce), a = trust (1 = as seen, less after the scene's light changed).
// CubeZ: r = distance from the anchor (0 = never seen, CUBE_SKY = sky), gb = the surface's normal in the world (octahedral), a = contact
//        occlusion and cascade enclosure, in 5 bits each.
// CamPose, 3 x 1: 0 = the camera's orientation (camera to world, a quaternion), 1 = xyz the camera's position from the anchor, w = 1 on a
// frame that moves the anchor to the camera, 2 = x how much the trust shrinks this frame, y = the share of the upward directions seen so
// far that are open sky, z = the share of the upward directions seen at all.
texture2D CRCGIV50_Cube        { Width = CUBE_W; Height = CUBE_H; Format = RGBA16F; };
texture2D CRCGIV50_CubePrev    { Width = CUBE_W; Height = CUBE_H; Format = RGBA16F; };
texture2D CRCGIV50_CubeZ       { Width = CUBE_W; Height = CUBE_H; Format = RGBA16F; };
texture2D CRCGIV50_CubeZPrev   { Width = CUBE_W; Height = CUBE_H; Format = RGBA16F; };
texture2D CRCGIV50_CamPose     { Width = 3; Height = 1; Format = RGBA32F; };
texture2D CRCGIV50_CamPosePrev { Width = 3; Height = 1; Format = RGBA32F; };
sampler2D sCube        { Texture = CRCGIV50_Cube;        MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCubePrev    { Texture = CRCGIV50_CubePrev;    MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCubeZ       { Texture = CRCGIV50_CubeZ;       MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCubeZPrev   { Texture = CRCGIV50_CubeZPrev;   MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCamPose     { Texture = CRCGIV50_CamPose;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCamPosePrev { Texture = CRCGIV50_CamPosePrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
static const float CUBE_SKY = 6.0e4;

// Automatic field of view. CamSamples: the motion measured at a grid of points (see CamPoint, xy in screen units -1..1).
// CamState and its previous frame, 6 x 1: texel 0 = the estimate (x = tan of half the vertical
// field of view, y = its variance, z = this frame's measurement against it in standard deviations, 0 = none used, w = the slider's
// value it started from); texels 1-3 = this frame's camera motion (the fit's nine unknowns, then the effective number of points,
// the fit's residual in pixels and 1 if the motion can be used), read by the world-space canvas; texel 4 = the camera this frame
// (x = camera cut (1), y = camera speed in percent of the screen height per frame, zw = the camera's mean motion in full-resolution
// pixels), read by the canvas and the temporal filters; texel 5 = the frame's sub-pixel shift (xy = the shift in full-resolution
// pixels, the TAA / DLSS / FSR jitter between this frame and the last, z = the weight it rests on), read by every history lookup.
#define CAM_GRID_W 16   // the CamSamples texture size below
#define CAM_GRID_H 9
texture2D CRCGIV50_CamSamples   { Width = 16; Height = 9; Format = RGBA32F; };
sampler2D sCamSamples { Texture = CRCGIV50_CamSamples; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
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
texture2D CRCGIV50_CamState     { Width = 6; Height = 1; Format = RGBA32F; };
texture2D CRCGIV50_CamStatePrev { Width = 6; Height = 1; Format = RGBA32F; };
sampler2D sCamState     { Texture = CRCGIV50_CamState;     MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
sampler2D sCamStatePrev { Texture = CRCGIV50_CamStatePrev; MinFilter = POINT; MagFilter = POINT; MipFilter = POINT; };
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
bool CamNeeded() { return AutoFOV != 0 || DbgView() == 12; }
// How still the camera is (0 = moving, 1 = still), from its speed this frame (CamState texel 4, percent of the screen height per
// frame). With a still camera the per-frame jitter of settled cascade probes fades, so a converged picture
// keeps one pattern: no shimmer, and the same work every frame.
// While the colour jitters (an upscaler is on) the damping fades too, so the R2 ray jitter stays active and averages the
// upscaler's oscillation out.
float StillCameraFactor()
{
    return TemporalOn ? (1.0 - smoothstep(0.02, 0.15, CamStateAt(4).y))
                        * (1.0 - smoothstep(0.04, 0.20, length(JitterDelta()))) : 0.0;
}

// Sky map and its previous frame.
texture2D CRCGIV50_SkyMap     { Width = SKYMAP_W; Height = SKYMAP_H; Format = RGBA16F; MipLevels = 7; };
texture2D CRCGIV50_SkyMapPrev { Width = SKYMAP_W; Height = SKYMAP_H; Format = RGBA16F; };
sampler2D sSkyMap     { Texture = CRCGIV50_SkyMap;     MinFilter = LINEAR; MagFilter = LINEAR; MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };
sampler2D sSkyMapPrev { Texture = CRCGIV50_SkyMapPrev; MinFilter = POINT;  MagFilter = POINT;  MipFilter = POINT; AddressU = CLAMP; AddressV = CLAMP; };


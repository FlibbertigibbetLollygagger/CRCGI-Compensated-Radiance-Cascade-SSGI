//! Technique
// ----------------------------------------------------------------------------
// Technique: sky/scene state, motion, geometry + hit light, probe tables, cascades far -> near (each needs its parent's finished
// result), probe averages, gather, temporal accumulation, denoise (with the history copies), the two-stage occlusion bitmask, composite
// (with the full-resolution upsample).
// ----------------------------------------------------------------------------

#define CRCGI_PT_PASS(L) \
    pass ProbeTable##L { VertexShader = PostProcessVS; PixelShader = PS_ProbeTable##L; RenderTarget0 = CRCGIV50_PT##L##G; RenderTarget1 = CRCGIV50_PT##L##W; \
                         RenderTarget2 = CRCGIV50_PT##L##H; RenderTarget3 = CRCGIV50_PT##L##R; }

// ---- History persistence (pixel build) ----
// The compute build swaps these texture pairs each frame; with no add-on, a pass at the end of the frame copies this frame's texture
// into the one the next frame reads as its history (last frame's GI, moments, age, geometry, luma, camera state, cascades, occlusion).
float4 PS_KeepGeo (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GeometryOn()) discard; return tex2Dfetch(sGeoN,     int2(pos.xy)); }
float4 PS_KeepLuma(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GeometryOn()) discard; return tex2Dfetch(sLuma,     int2(pos.xy)); }
float4 PS_KeepCam (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GeometryOn()) discard; return tex2Dfetch(sCamState, int2(pos.xy)); }
float4 PS_KeepTA  (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sTA,       int2(pos.xy)); }
float4 PS_KeepMom (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sMom,      int2(pos.xy)); }
float4 PS_KeepAge (float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sAge,      int2(pos.xy)); }
float4 PS_KeepHC1(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sC1, int2(pos.xy)); }
float4 PS_KeepHC2(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sC2, int2(pos.xy)); }
float4 PS_KeepHC3(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sC3, int2(pos.xy)); }
#if CRCGI_CASCADES >= 5
float4 PS_KeepHC4(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sC4, int2(pos.xy)); }
#endif
#if CRCGI_CASCADES >= 6
float4 PS_KeepHC5(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sC5, int2(pos.xy)); }
#endif
#if CRCGI_CASCADES >= 7
float4 PS_KeepHC6(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sC6, int2(pos.xy)); }
#endif
#if CRCGI_CASCADES >= 8
float4 PS_KeepHC7(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!GIOn()) discard; return tex2Dfetch(sC7, int2(pos.xy)); }
#endif
float4 PS_KeepOcclusion(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target { if (!ContactOn()) discard; return tex2Dfetch(sContactTemporal, int2(pos.xy)); }

technique CRCGI <
    ui_label = "CRCGI v5.0 (source)";
    ui_tooltip = "The pass list the generator ports to compute kernels, in this order. Not installed: CRCGI_Compute.fx is the effect.";
>
{
    pass TM           { VertexShader = PostProcessVS; PixelShader = PS_TM;           RenderTarget = CRCGIV50_TM; }
    pass Sky          { VertexShader = PostProcessVS; PixelShader = PS_Sky;          RenderTarget = CRCGIV50_SkyA; }
    pass SkyMap       { VertexShader = PostProcessVS; PixelShader = PS_SkyMap;       RenderTarget = CRCGIV50_SkyMap; }
    pass Luma         { VertexShader = PostProcessVS; PixelShader = PS_Luma;         RenderTarget = CRCGIV50_Luma; }
    pass Flow3        { VertexShader = PostProcessVS; PixelShader = PS_Flow3;        RenderTarget = CRCGIV50_Flow3; }
    pass Flow2        { VertexShader = PostProcessVS; PixelShader = PS_Flow2;        RenderTarget = CRCGIV50_Flow2; }
    pass Flow1        { VertexShader = PostProcessVS; PixelShader = PS_Flow1;        RenderTarget = CRCGIV50_Flow1; }
    pass Flow0        { VertexShader = PostProcessVS; PixelShader = PS_Flow0;        RenderTarget = CRCGIV50_Flow0; }
    pass CamSamples   { VertexShader = PostProcessVS; PixelShader = PS_CamSamples;   RenderTarget = CRCGIV50_CamSamples; }
    pass CamMotion    { VertexShader = PostProcessVS; PixelShader = PS_CamMotion;    RenderTarget = CRCGIV50_CamState; }
    // Full-resolution normals and thin marks (stored at half the screen per axis), once per frame: Prep reads its normals, the Occlusion
    // and the upsample read them later. The silhouettes of the edge anti-aliasing (read after the composite) have their own
    // full-resolution pass. Nothing else writes these two targets.
    pass GeoFull      { VertexShader = PostProcessVS; PixelShader = PS_GeoFull;      RenderTarget = CRCGIV50_GeoFull; }
#if CRCGI_EDGE_AA
    pass Edges        { VertexShader = PostProcessVS; PixelShader = PS_Edges;        RenderTarget = CRCGIV50_Edges; }
#endif
    pass Prep         { VertexShader = PostProcessVS; PixelShader = PS_Prep;         RenderTarget0 = CRCGIV50_GeoZ; RenderTarget1 = CRCGIV50_GeoN;
                                                                                     RenderTarget2 = CRCGIV50_Rad;  RenderTarget3 = CRCGIV50_Thin; }
    pass LumStats     { VertexShader = PostProcessVS; PixelShader = PS_LumStats;     RenderTarget = CRCGIV50_Lum; }
#if CRCGI_SECONDARY_DIVISOR > 0
    pass MBMap        { VertexShader = PostProcessVS; PixelShader = PS_MBMap;        RenderTarget = CRCGIV50_MB; }
#endif
    pass Pyr1         { VertexShader = PostProcessVS; PixelShader = PS_Pyr1;         RenderTarget = CRCGIV50_Pyr1; }
    pass Pyr2         { VertexShader = PostProcessVS; PixelShader = PS_Pyr2;         RenderTarget = CRCGIV50_Pyr2; }
    pass Pyr3         { VertexShader = PostProcessVS; PixelShader = PS_Pyr3;         RenderTarget = CRCGIV50_Pyr3; }
#if CRCGI_CANVAS_MARGIN > 0
    pass CamPose      { VertexShader = PostProcessVS; PixelShader = PS_CamPose;      RenderTarget = CRCGIV50_CamPose; }
    pass Cube         { VertexShader = PostProcessVS; PixelShader = PS_Cube;         RenderTarget0 = CRCGIV50_Cube; RenderTarget1 = CRCGIV50_CubeZ; }
    pass Canvas       { VertexShader = PostProcessVS; PixelShader = PS_Canvas;       RenderTarget0 = CRCGIV50_Canvas; RenderTarget1 = CRCGIV50_CanvasZ; }
#endif
    pass ContactTiles { VertexShader = PostProcessVS; PixelShader = PS_ContactTiles; RenderTarget = CRCGIV50_ContactTiles; }
    pass ContactFlat  { VertexShader = PostProcessVS; PixelShader = PS_ContactFlat;  RenderTarget = CRCGIV50_ContactFlat; }
    pass Contact
    {
        VertexShader = PostProcessVS; PixelShader = PS_Contact; RenderTarget0 = CRCGIV50_ContactAcc; RenderTarget1 = CRCGIV50_ContactSky;
    }
    CRCGI_PT_PASS(0)
    CRCGI_PT_PASS(1)
    CRCGI_PT_PASS(2)
    CRCGI_PT_PASS(3)
#if CRCGI_CASCADES >= 5
    CRCGI_PT_PASS(4)
#endif
#if CRCGI_CASCADES >= 6
    CRCGI_PT_PASS(5)
#endif
#if CRCGI_CASCADES >= 7
    CRCGI_PT_PASS(6)
#endif
#if CRCGI_CASCADES >= 8
    CRCGI_PT_PASS(7)
    pass Cascade7     { VertexShader = PostProcessVS; PixelShader = PS_Cascade7;     RenderTarget = CRCGIV50_C7; }
#endif
#if CRCGI_CASCADES >= 7
    pass Cascade6     { VertexShader = PostProcessVS; PixelShader = PS_Cascade6;     RenderTarget = CRCGIV50_C6; }
#endif
#if CRCGI_CASCADES >= 6
    pass Cascade5     { VertexShader = PostProcessVS; PixelShader = PS_Cascade5;     RenderTarget = CRCGIV50_C5; }
#endif
#if CRCGI_CASCADES >= 5
    pass Cascade4     { VertexShader = PostProcessVS; PixelShader = PS_Cascade4;     RenderTarget = CRCGIV50_C4; }
#endif
    pass Cascade3     { VertexShader = PostProcessVS; PixelShader = PS_Cascade3;     RenderTarget = CRCGIV50_C3; }
    pass Cascade2     { VertexShader = PostProcessVS; PixelShader = PS_Cascade2;     RenderTarget = CRCGIV50_C2; }
    pass Cascade1     { VertexShader = PostProcessVS; PixelShader = PS_Cascade1;     RenderTarget = CRCGIV50_C1; }
    pass Cascade0     { VertexShader = PostProcessVS; PixelShader = PS_Cascade0;     RenderTarget = CRCGIV50_C0; }
    pass ProbeAvg0    { VertexShader = PostProcessVS; PixelShader = PS_ProbeAvg0;    RenderTarget0 = CRCGIV50_P0A; RenderTarget1 = CRCGIV50_P0B; }
    pass Gather       { VertexShader = PostProcessVS; PixelShader = PS_Gather;       RenderTarget = CRCGIV50_Raw; }
    pass TemporalRaw  { VertexShader = PostProcessVS; PixelShader = PS_TemporalRaw;  RenderTarget0 = CRCGIV50_TA; RenderTarget1 = CRCGIV50_Mom; RenderTarget2 = CRCGIV50_Age; }
    pass Atrous0      { VertexShader = PostProcessVS; PixelShader = PS_Atrous0;      RenderTarget0 = CRCGIV50_DenTmp; }
    pass Atrous1      { VertexShader = PostProcessVS; PixelShader = PS_Atrous1;      RenderTarget0 = CRCGIV50_DenTmp2; }
    pass Atrous2      { VertexShader = PostProcessVS; PixelShader = PS_Atrous2;      RenderTarget0 = CRCGIV50_DenTmp; }
    pass Atrous3      { VertexShader = PostProcessVS; PixelShader = PS_Atrous3;      RenderTarget0 = CRCGIV50_DenTmp2; }
    pass Atrous4      { VertexShader = PostProcessVS; PixelShader = PS_Atrous4;      RenderTarget = CRCGIV50_Den; }
#if CRCGI_CANVAS_MARGIN > 0
    pass KeepCube     { VertexShader = PostProcessVS; PixelShader = PS_KeepCube;     RenderTarget0 = CRCGIV50_CubePrev; RenderTarget1 = CRCGIV50_CubeZPrev; }
    pass KeepPose     { VertexShader = PostProcessVS; PixelShader = PS_KeepPose;     RenderTarget = CRCGIV50_CamPosePrev; }
    pass CopyCanvas   { VertexShader = PostProcessVS; PixelShader = PS_CopyCanvas;   RenderTarget0 = CRCGIV50_CanvasPrev; RenderTarget1 = CRCGIV50_CanvasZPrev; }
#endif
    pass CopySkyMap   { VertexShader = PostProcessVS; PixelShader = PS_CopySkyMap;   RenderTarget = CRCGIV50_SkyMapPrev; }
    pass ContactTemporal
    {
        VertexShader = PostProcessVS; PixelShader = PS_ContactTemporal; RenderTarget0 = CRCGIV50_ContactTemporal;
    }
    pass ContactBH    { VertexShader = PostProcessVS; PixelShader = PS_ContactBH;    RenderTarget = CRCGIV50_ContactT1; }
    pass ContactBV    { VertexShader = PostProcessVS; PixelShader = PS_ContactBV;    RenderTarget = CRCGIV50_ContactT2; }
    pass Composite    { VertexShader = PostProcessVS; PixelShader = PS_Composite; }
#if CRCGI_EDGE_AA
    pass EdgeAABlend  { VertexShader = PostProcessVS; PixelShader = PS_EdgeAABlend; }   // last: after everything is composited
#endif

    // ---- History persistence (end of frame) ----
    pass KeepGeo      { VertexShader = PostProcessVS; PixelShader = PS_KeepGeo;  RenderTarget = CRCGIV50_GeoPrev; }
    pass KeepLuma     { VertexShader = PostProcessVS; PixelShader = PS_KeepLuma; RenderTarget = CRCGIV50_LumaPrev; }
    pass KeepCam      { VertexShader = PostProcessVS; PixelShader = PS_KeepCam;  RenderTarget = CRCGIV50_CamStatePrev; }
    pass KeepTA       { VertexShader = PostProcessVS; PixelShader = PS_KeepTA;   RenderTarget = CRCGIV50_Hist; }
    pass KeepMom      { VertexShader = PostProcessVS; PixelShader = PS_KeepMom;  RenderTarget = CRCGIV50_MomPrev; }
    pass KeepAge      { VertexShader = PostProcessVS; PixelShader = PS_KeepAge;  RenderTarget = CRCGIV50_AgePrev; }
    pass KeepHC1      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC1;  RenderTarget = CRCGIV50_HC1; }
    pass KeepHC2      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC2;  RenderTarget = CRCGIV50_HC2; }
    pass KeepHC3      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC3;  RenderTarget = CRCGIV50_HC3; }
    #if CRCGI_CASCADES >= 5
    pass KeepHC4      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC4;  RenderTarget = CRCGIV50_HC4; }
    #endif
    #if CRCGI_CASCADES >= 6
    pass KeepHC5      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC5;  RenderTarget = CRCGIV50_HC5; }
    #endif
    #if CRCGI_CASCADES >= 7
    pass KeepHC6      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC6;  RenderTarget = CRCGIV50_HC6; }
    #endif
    #if CRCGI_CASCADES >= 8
    pass KeepHC7      { VertexShader = PostProcessVS; PixelShader = PS_KeepHC7;  RenderTarget = CRCGIV50_HC7; }
    #endif
    pass KeepOcclusion   { VertexShader = PostProcessVS; PixelShader = PS_KeepOcclusion; RenderTarget = CRCGIV50_ContactHist; }
}

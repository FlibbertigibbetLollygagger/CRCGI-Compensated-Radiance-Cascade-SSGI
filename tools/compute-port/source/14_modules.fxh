//! Modules
// ----------------------------------------------------------------------------
// Modules. A module whose master slider is 0 is off: every pass that only it needs returns at once here (discard keeps the target as
// it was), and the compute add-on does not dispatch those passes at all (the same tests are the manifest's pass conditions). The
// geometry passes (motion, full-resolution geometry, Prep) run while the GI or the occlusion is on; with GI Intensity and Occlusion
// Amount both 0 only the tonemapper conversion and the edge anti-aliasing are left. Debug views keep the GI path available. A pass
// that runs after the screen statistics also stops on a picture without depth (a menu, a map, a loading screen: SceneHasDepth).
// ----------------------------------------------------------------------------
bool DebugActive()   { return DebugView != 0 || OcclusionDebugView != 0 || ShaderDebugView != 0 || CascadeDebugLevel > 0 || CascadeDebugMode == 2; }
bool GIOn()          { return Intensity != 0.0 || DebugActive(); }
bool OcclusionOn()   { return OcclusionAmount != 0.0; }
bool GeometryOn()    { return GIOn() || OcclusionOn(); }
bool SkyOn()         { return GIOn() && ProcessSkyColor; }
bool SkyMapNeeded()  { return SkyOn() && SkyMapOn; }
// The canvas is read by the cascades only while Off-Screen Canvas is on (and shown by Shader View > Off-Screen Canvas).
// The world-space mode keeps a cube map of its own instead (PS_CamPose, PS_Cube).
bool CanvasOn()      { return GIOn() && OffscreenCanvas != 3 && (OffscreenCanvas != 0 || ShaderDebugView == 8); }
bool MultibounceOn() { return GIOn() && Multibounce && MultibounceAmount > 0.0; }
bool EdgeAAOn()      { return EdgeAA && DbgView() == 0 && GBView() == 0; }
bool PyramidOn()     { return GIOn(); }



//! Common
// ----------------------------------------------------------------------------
// Basic helpers
// ----------------------------------------------------------------------------

// GetLinearDepth is defined in 15_resources.fxh (next to GetStabilizedLinearDepth).

// NaN / Inf guard, checked on the bits so no compiler can fold it away.
bool IsBad(float3 v) { return any((asuint(v) & 0x7F800000u) == 0x7F800000u); }
float3 Finite(float3 v) { return IsBad(v) ? float3(0, 0, 0) : v; }            // GI may be negative after saturation boost
float3 Clean(float3 v)  { return IsBad(v) ? float3(0, 0, 0) : max(v, 0.0); }  // light is never negative

// Scale-invariant depth distance: a gap of 0.05 means something very different at depth 0.1
// than at depth 0.8.
// Relative Depth Tolerances: 1 at Tolerance Reference Depth, proportional to the depth elsewhere. Scales the absolute
// linear-depth tolerances so they stay valid when the far plane is very far (see the Depth Separation settings).
// Automatic Relative Depth Tolerances: when the surfaces in view sit very close to the camera in linear depth (median below 0.02:
// racing, flight, games with a very long far plane), the tolerances scale with depth on their own, fully at a median of 0.005. Set
// by SceneHasDepth() for the pass that calls it (the passes after the screen statistics); 0 elsewhere, which is the slider alone.
static float gDepthTolAuto = 0.0;

float DepthTolScale(float z)
{
    return lerp(1.0, max(z, 1.0e-5) / DepthTolReference, max(DepthTolScaling, gDepthTolAuto));
}

float DepthEps(float z) { return 0.05 * DepthTolScale(z); }

float RelDepth(float a, float b)
{
    float m = min(a, b);
    return abs(a - b) / (m + 0.02 * DepthTolScale(m));
}

float3 BoostSaturation(float3 color, float boost)
{
    float lum = dot(color, LUMA);
    return lerp(lum.xxx, color, 1.0 + boost);
}

float3 ClampLuminance(float3 color, float maxLum)
{
    float lum = dot(color, LUMA);
    return (lum > maxLum && lum > 0.0001) ? color * (maxLum / lum) : color;
}

float3 RGBtoHSV(float3 c)
{
    float4 K = float4(0.0, -1.0 / 3.0, 2.0 / 3.0, -1.0);
    float4 p = lerp(float4(c.bg, K.wz), float4(c.gb, K.xy), step(c.b, c.g));
    float4 q = lerp(float4(p.xyw, c.r), float4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    float e = 1.0e-10;
    return float3(abs(q.z + (q.w - q.y) / (6.0 * d + e)), d / (q.x + e), q.x);
}

float3 ApplyHueFilter(float3 color, float targetHue, float hueWidth, float strength)
{
    if (strength <= 0.001)
        return color;
    float3 hsv = RGBtoHSV(color);
    float hueDist = abs(hsv.x - targetHue);
    hueDist = min(hueDist, 1.0 - hueDist);
    float weight = (1.0 - smoothstep(0.0, hueWidth, hueDist)) * strength;
    float lum = dot(color, LUMA);
    return lerp(color, lum.xxx, weight);
}

float3 ApplyColorFilters(float3 color)
{
    color = ApplyHueFilter(color, BlueFilterHue, BlueFilterWidth, BlueFilter);
    color = ApplyHueFilter(color, RedFilterHue, RedFilterWidth, RedFilter);
    color = ApplyHueFilter(color, GreenFilterHue, GreenFilterWidth, GreenFilter);

    if (abs(GITemperature) > 0.001)
    {
        float3 warm = color * float3(1.0 + TemperatureStrength, 1.0, 1.0 - TemperatureStrength);
        float3 cool = color * float3(1.0 - TemperatureStrength, 1.0, 1.0 + TemperatureStrength);
        color = lerp(color, GITemperature > 0.0 ? warm : cool, abs(GITemperature));
    }
    return color;
}

float3 ApplyBounceCurve(float3 c)
{
    float l = dot(c, LUMA);
    if (abs(BounceContrast - 1.0) < 0.001 || l <= 1e-5)
        return c;
    float s = pow(l / BouncePivot, BounceContrast - 1.0);
    return c * clamp(s, 0.0, BounceMaxGain);
}

float GetDistanceFade(float depth)
{
    float cutoff = GIDistanceCutoff;
    float fadeStart = cutoff * (1.0 - GIDistanceFadeWidth);
    return 1.0 - smoothstep(fadeStart, cutoff, depth);
}

// The Occlusion's own draw distance, the same fade as the GI's with its own two settings.
float GetOcclusionDistanceFade(float depth)
{
    float cutoff = OcclusionDistanceCutoff;
    float fadeStart = cutoff * (1.0 - OcclusionDistanceFadeWidth);
    return 1.0 - smoothstep(fadeStart, cutoff, depth);
}

// Falloff of a hit: Hit Distance Falloff on the travel as a fraction of the full reach (t = 0..1), times the receiver's
// distance fade. Both are free of screen resolution and divisor.
float HitFalloff(float t, float receiverDepth)
{
    float f = 1.0 / (1.0 + 16.0 * HitDistanceFalloff * t * t);
    return f * lerp(1.0, saturate(1.0 - receiverDepth), ProximityCameraDistanceInfluence);
}

float3 SRGBToLinear(float3 c) { return (c <= 0.04045) ? c / 12.92 : pow(abs((c + 0.055) / 1.055), 2.4); }
float3 LinearToSRGB(float3 c) { return (c <= 0.0031308) ? c * 12.92 : 1.055 * pow(abs(c), 1.0 / 2.4) - 0.055; }

// This frame's screen statistics (PS_LumStats, run before the passes that call this): loads the automatic depth tolerance for the
// calling pass and returns false on a flat picture (a loading screen, a map, a menu: no depth anywhere on screen), where the GI and
// the Occlusion switch off for the frame and the image is left as it is. A debug view keeps everything running.
bool SceneHasDepth()
{
    float4 s = tex2Dlod(sLum, float4(0.5, 0.5, 0, 0));
    gDepthTolAuto = 1.0 - smoothstep(0.005, 0.02, s.z);
    return s.y >= 1.0e-5 || DebugActive();
}

// A GI pass that runs after the screen statistics: the GI is on and the picture has depth.
bool GIPassOn() { return GIOn() && SceneHasDepth(); }

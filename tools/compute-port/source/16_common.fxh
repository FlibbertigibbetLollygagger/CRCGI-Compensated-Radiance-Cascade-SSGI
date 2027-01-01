//! Common
// ----------------------------------------------------------------------------
// Basic helpers
// ----------------------------------------------------------------------------

// GetLinearDepth is defined in 15_resources.fxh.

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

float3 SRGBToLinear(float3 c) { return (c <= 0.04045) ? c / 12.92 : pow(abs((c + 0.055) / 1.055), 2.4); }
float3 LinearToSRGB(float3 c) { return (c <= 0.0031308) ? c * 12.92 : 1.055 * pow(abs(c), 1.0 / 2.4) - 0.055; }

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

// Raises (gain above 1) or lowers the saturation S = (max - min) / max of a colour to 1 - (1 - S)^gain, hue and luminance unchanged.
float3 SaturationGain(float3 c, float gain)
{
    c = max(c, 0.0);
    float mx = max(c.r, max(c.g, c.b));
    float sat = saturate((mx - min(c.r, min(c.g, c.b))) / max(mx, 1.0e-7));
    if (gain == 1.0 || sat <= 1.0e-4 || mx <= 1.0e-7)
        return c;
    float3 s = mx - (mx - c) * ((1.0 - pow(max(1.0 - sat, 0.0), gain)) / sat);
    return s * (dot(c, LUMA) / max(dot(s, LUMA), 1.0e-7));
}

// Soft limit on the light one surface hands on: unchanged up to 'knee', logarithmic above it (value and slope are continuous). A hard
// limit makes a lamp, a sunlit wall and a grey one equally bright and the bounce loses its direction; the log keeps their order.
float3 SoftKnee(float3 color, float knee)
{
    float lum = dot(color, LUMA);
    return (lum > knee) ? color * (knee * (1.0 + log(lum / knee)) / lum) : color;
}

// How much a surface of display luminance lum counts as a light source (0..1).
float EmitterFactor(float lum)
{
    float range = max(EmitterThreshold / EmitterSensitivity, 0.01);
    return smoothstep(EmitterThreshold, EmitterThreshold + range * 0.5, lum);
}

// A light source stands out from the scene: its strongest channel is far above the average luminance. A lit diffuse surface is only
// a little above it, however bright in absolute terms. 0..1; avgLum is last frame's average display luminance.
float EmitterContrast(float peak, float avgLum) { return smoothstep(1.8, 3.2, peak / max(avgLum, 0.05)); }

// Surface Bounce Threshold is meant for a daylit picture (average 0.35). In a darker one every surface is darker by the same factor,
// so the threshold follows the average: a night wall hands on the same share of its light as it would by day.
float ExposedBounceThreshold(float avgLum) { return SurfaceBounceThreshold * clamp(avgLum / 0.35, 0.1, 1.0); }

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
        // White balance (von Kries: one gain per channel), scaled so a grey keeps its luminance.
        float3 wb = float3(1.0 + TemperatureStrength * GITemperature, 1.0, 1.0 - TemperatureStrength * GITemperature);
        color *= wb / dot(wb, LUMA);
    }
    return color;
}

float3 ApplyBounceCurve(float3 c)
{
    float l = dot(c, LUMA);
    if (abs(BounceContrast - 1.0) < 0.001 || l <= 1e-5)
        return c;
    float s = pow(l / max(SRGBToLinear(BouncePivot.xxx).x, 1.0e-5), BounceContrast - 1.0);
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

#ifdef CRCGI_COMPUTE_KERNEL
// Without a fog capture profile (mask flag 512): far-ish places where depth varies a lot while brightness barely does are taken
// for a fog or haze veil. 0..1. Off in dark pictures, where everything has little contrast.
float EstimateFogVeil(float2 uv, float z)
{
    if (!FogVeilFallback || (CRCGI_UIMaskFlags & 512u) != 0u || FogDimsLighting <= 0.0 || z <= 0.12 || z >= SkyDepthThreshold)
        return 0.0;
    float2 range = tex2Dlod(sPyr2, float4(uv, 0, 0)).xy;               // min, max depth around
    float spread = (range.y - range.x) / max(range.y, 1.0e-4);
    float mean = tex2Dlod(sLuma, float4(uv, 0, 2)).r;
    float contrast = abs(tex2Dlod(sLuma, float4(uv, 0, 0)).r - mean) / (mean + 0.05);   // luma (the Y of YCoCg)
    float lit = smoothstep(0.08, 0.2, tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x);
    return smoothstep(0.15, 0.5, spread) * (1.0 - smoothstep(0.03, 0.12, contrast)) * lit;
}
float FogCoverage(float2 uv)
{
    if ((CRCGI_UIMaskFlags & 512u) != 0u)
        return CRCGI_UIMaskTex.SampleLevel(CRCGI_SS_POINT, uv, 0).g;   // imported translucent capture: about the fog's opacity
    return EstimateFogVeil(uv, GetLinearDepth(uv));
}
#endif

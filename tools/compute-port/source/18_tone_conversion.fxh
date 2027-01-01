//! Tone conversion
// HDR & Color Range: the game's output signal <-> the work signal. The work signal is what the whole effect measures and composites in:
// sRGB-encoded light with paper white at 1.0 (above 1 in HDR). SDR: the image itself.
// ----------------------------------------------------------------------------
int OutputSignal()
{
    if (HDRInputMode != 0)
        return HDRInputMode;
    return (BUFFER_COLOR_SPACE == 2) ? 2 : ((BUFFER_COLOR_SPACE == 3) ? 3 : 1);
}
bool SignalIsHDR() { return OutputSignal() >= 2; }

float3 PQToNits(float3 n)
{
    const float m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
    float3 p = pow(saturate(n), 1.0 / m2);
    return 10000.0 * pow(max(p - c1, 0.0) / max(c2 - c3 * p, 1.0e-6), 1.0 / m1);
}
float3 NitsToPQ(float3 l)
{
    const float m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
    float3 y = pow(saturate(l / 10000.0), m1);
    return pow((c1 + c2 * y) / (1.0 + c3 * y), m2);
}
static const float3x3 BT2020_TO_709 = float3x3( 1.6605, -0.5876, -0.0728, -0.1246, 1.1329, -0.0083, -0.0182, -0.1006, 1.1187);
static const float3x3 BT709_TO_2020 = float3x3( 0.6274,  0.3293,  0.0433,  0.0691, 0.9195,  0.0114,  0.0164,  0.0880, 0.8956);

float3 InToWork(float3 c)
{
    int sig = OutputSignal();
    if (sig <= 1)
        return c;
    float3 lin = (sig == 2) ? c * (80.0 / HDRPaperWhite) : mul(BT2020_TO_709, PQToNits(c)) / HDRPaperWhite;
    return LinearToSRGB(max(lin, 0.0));
}

float3 WorkToOut(float3 w)
{
    int sig = OutputSignal();
    if (sig <= 1)
        return w;
    float3 lin = SRGBToLinear(max(w, 0.0)) * HDRPaperWhite;           // nits, Rec.709 primaries
    return (sig == 2) ? lin / 80.0 : NitsToPQ(max(mul(BT709_TO_2020, lin), 0.0));
}

// The picture the effect works on.
float3 BackBufferWork(float2 uv) { return InToWork(tex2Dlod(ReShade::BackBuffer, float4(uv, 0, 0)).rgb); }

// The light transport (pickup, rays, bounce, history, the added light) runs in linear light: light adds up in energy, not in the
// encoded values of the image. The work signal's sRGB encoding is taken off where light is picked up and put back in the composite.
float3 WorkToLight(float3 w) { return SRGBToLinear(max(w, 0.0)); }
float3 LightToWork(float3 l) { return LinearToSRGB(max(l, 0.0)); }
float  LumToLight(float w)   { return SRGBToLinear(max(w, 0.0).xxx).x; }
float  LumToWork(float l)    { return LinearToSRGB(max(l, 0.0).xxx).x; }

// The brightest the composite may reach in the work signal (1 in SDR, the peak in HDR).
float WorkPeak() { return SignalIsHDR() ? LinearToSRGB(float3(HDRPeakNits / HDRPaperWhite, 0, 0)).x : 1.0; }

// ----------------------------------------------------------------------------
// Tonemapper conversion: game image (display colour) -> same scene on the Output Tonemapper.
// ----------------------------------------------------------------------------

// Once per frame: x = total gain on the scene light, y = the scene light that stays where it is under Output Contrast.
float4 TMStateCalc()
{
    float gain = 1.0;
    float pivot = 0.18;
    if (ConvertTonemapper)
    {
        float s = exp2(OutputExposure);
        gain = s;
        pivot = 0.18 * s;
        if (MatchMidGrey)
        {
            // Where the Input curve puts mid grey (moved by Input Exposure) ...
            float xm = 0.18 * exp2(InputExposure);
            float target = TonemapSel(GameTonemap, float3(xm, xm, xm)).x;
            // ... and the scene light that lands there on the (tunable) Output curve, found by bisection.
            float lo = log(1.0e-5);
            float hi = log(500.0);
            [loop]
            for (int i = 0; i < 26; i++)
            {
                float mid = 0.5 * (lo + hi);
                float v = exp(mid);
                if (TonemapOutCurve(float3(v, v, v)).x < target)
                    lo = mid;
                else
                    hi = mid;
            }
            float xo = exp(0.5 * (lo + hi));
            gain = (xo / xm) * s;
            pivot = xo * s;
        }
    }
    return float4(gain, pivot, 0.0, 1.0);
}

// The whole tonemapper state (PS_TM): x = gain, y = pivot (TMStateCalc), z = 0, w = display / scene ratio of mid grey on the Input
// Tonemapper (normalises the HDR Light Pickup).
float4 TMStateFull()
{
    float4 st = TMStateCalc();
    st.w = TonemapSel(GameTonemap, float3(0.18, 0.18, 0.18)).x / 0.18;
    st.z = 0.0;
    return st;
}

// The state as the passes read it. The compute build works it out inside the screen statistics (one dispatch less), which run after
// the light pickup, so the passes before them read last frame's: the same values unless a tonemapper setting changed that frame.
// Before the state was first written (the first frame) it is worked out here.
float4 TMState()
{
    float4 st = tex2Dlod(sTM, float4(0.5, 0.5, 0, 0));
#if defined(CRCGI_COMPUTE_KERNEL)
    [branch]
    if (!(st.x > 0.0))
        st = TMStateFull();
#endif
    return st;
}

float3 ConvertTone(float3 c)
{
    float4 st = TMState();
    float3 lin = SRGBToLinear(saturate(c));
    float3 x = InvToneVecSel(GameTonemap, lin) * st.x;
    if (abs(OutputContrast - 1.0) > 1.0e-3)
        x = st.y * pow(max(x / st.y, 0.0), OutputContrast);
    float3 y = TonemapOutCurve(x);
    if (abs(OutputSaturation - 1.0) > 1.0e-3)
    {
        float l = dot(y, LUMA);
        y = max(lerp(float3(l, l, l), y, OutputSaturation), 0.0);
    }
    if (KeepClippedWhites)
    {
        float cw = smoothstep(0.93, 1.0, max(lin.r, max(lin.g, lin.b)));
        y = lerp(y, max(y, lin), cw * cw);
    }
    return LinearToSRGB(saturate(y));
}

float3 TMDitherApply(float3 c, float2 pixel)
{
    if (!ConvertTonemapper || TMDither <= 0.0 || SignalIsHDR())
        return c;
    float n1 = frac(52.9829189 * frac(dot(pixel, float2(0.06711056, 0.00583715))));
    float n2 = frac(52.9829189 * frac(dot(pixel + 19.19, float2(0.06711056, 0.00583715))));
    return c + (n1 + n2 - 1.0) * TMDither / 255.0;
}


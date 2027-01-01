//! Occlusion blur
float4 ContactBlur(float2 uv, sampler2D src, float2 axis)
{
    if (!ContactOn())
        discard;
    float3 c3 = tex2Dlod(src, float4(uv, 0, 0)).rgb;
    float2 c = c3.xy;
    if (OcclusionBlur <= 0.0 || c.y >= SkyDepthThreshold || c.y <= 0.0 || ContactFlatAt(uv))
        return float4(c, c3.z, 1);
    float2 step = axis / CT_SIZE;                                  // one contact texel
    float2 np = tex2Dlod(src, float4(uv + step, 0, 0)).rg;
    float2 nm = tex2Dlod(src, float4(uv - step, 0, 0)).rg;
    float zp = np.y, zm = nm.y;
    float sp = zp - c.y, sm = c.y - zm;
    float slope = (abs(sp) < abs(sm)) ? sp : sm;                  // the side that stays on this surface (depth per pixel)
    slope = clamp(slope, -0.05 * c.y, 0.05 * c.y);
    // Tolerance: 0.4 % of the depth, widened by the pixel's own depth noise (second difference) when both sides are on one smooth surface.
    // Without this a noisy depth buffer (TAA jitter, dithering) fails the plane test for almost every tap and the blur does nothing.
    float zLap = abs(zp + zm - 2.0 * c.y);
    bool smooth = (abs(sp) < 0.02 * c.y) && (abs(sm) < 0.02 * c.y);
    float zTol = max(max(c.y * 0.004, 1.0e-5), smooth ? min(2.0 * zLap, 0.008 * c.y) : 0.0) / max(OcclusionDepthSharpness, 0.25);
    float reach = max(float(CRCGI_OCCLUSION_BLUR_STEP) / CT_PX, 1.0) * max(OcclusionBlur, 1.0);   // Occlusion Blur above 1 widens the taps
    float scale = ContactPenumbraScale(c3.z, 4.0 * reach);
    rc_float sum = rc_float(c.x);
    float ws = 1.0;
    [unroll]
    for (int k = -4; k <= 4; k++)
    {
        if (k == 0)
            continue;
        // Keep the first pair near contact. Distribute the other six taps
        // progressively, with linear interpolation for fractional offsets.
        float d = float(k) * reach * lerp(1.0, scale, float(abs(k) - 1) / 3.0);
        float2 t = tex2Dlod(src, float4(uv + step * d, 0, 0)).rg;
        float zPred = c.y + slope * d;
        float wd = (t.y > 0.0 && t.y < SkyDepthThreshold) ? exp(-abs(t.y - zPred) / (zTol * (1.0 + 0.1 * abs(d)))) : 0.0;
        rc_float w = rc_float(exp(-float(k * k) / 9.68) * wd);
        sum += rc_float(t.x) * w;
        ws += w;
    }
    return float4(lerp(c.x, float(sum) / ws, saturate(OcclusionBlur)), c.y, c3.z, 1);
}

// Only the temporal result feeds history. Both blur axes are display-only.
float4 PS_ContactBH(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn() || OcclusionBlur <= 0.0)
        discard;
    return ContactBlur(uv, sContactTemporal, float2(1, 0));
}
// The vertical pass also builds the surround the resolve compares with: the centre and 8 taps on a ring of radius Occlusion Surround Range
// (at least 2 contact texels), each weighted by its distance from this texel's tangent plane (normal from the full-resolution geometry,
// depth from the buffer itself). Done here once per contact texel instead of per screen pixel in the resolve.
float ContactSurround(float2 uv, float Tc, float z, sampler2D src)
{
    static const float2 RING[8] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1),
                                    float2(0.7071, 0.7071), float2(-0.7071, 0.7071), float2(0.7071, -0.7071), float2(-0.7071, -0.7071) };
    float2 uvP = ContactAnchor(uv);
    float2 th = TanHalf();
    float3 n = GeoFullAtZ(uvP, z).xyz;
    float3 P = ViewPosT(uvP, z, th);
    float rOut = max(OcclusionSurroundTexels * RC_DIV * 0.8, 2.0 * CT_PX);
    float foot = max(TexelSizeFull(z) * rOut * 0.6, 1e-6);
    float wAll = 1.0;
    rc_float TAll = rc_float(Tc);
    [unroll]
    for (int j = 0; j < 8; j++)
    {
        float2 u = uvP + RING[j] * rOut * ReShade::PixelSize;
        float2 t = tex2Dlod(src, float4(u, 0, 0)).rg;
        if (t.y > 0.0 && t.y < SkyDepthThreshold)
        {
            float d = dot(ViewPosT(u, t.y, th) - P, n) / foot;
            float w = exp(-0.5 * d * d);
            wAll += w;
            TAll += rc_float(t.x) * rc_float(w);
        }
    }
    return TAll / wAll;
}

float4 PS_ContactBV(float4 pos : SV_Position, float2 uv : TexCoord) : SV_Target
{
    if (!ContactOn())
        discard;
    if (ContactFlatAt(uv))
        return float4(1, tex2Dlod(sContactTemporal, float4(uv, 0, 0)).g, 1, 1);   // open, and so are its surroundings
    if (OcclusionBlur <= 0.0)
    {
        float4 bypass = tex2Dlod(sContactTemporal, float4(uv, 0, 0));
        bypass.b = 1.0;
        if (bypass.g < SkyDepthThreshold)
            bypass.b = ContactSurround(uv, bypass.r, bypass.g, sContactTemporal);
        return bypass;
    }
    float4 o = ContactBlur(uv, sContactT1, float2(0, 1));
    o.b = 1.0;
    if (o.g < SkyDepthThreshold)
        o.b = ContactSurround(uv, o.r, o.g, sContactT1);
    return o;
}


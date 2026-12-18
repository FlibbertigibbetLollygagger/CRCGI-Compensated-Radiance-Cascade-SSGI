//! Occlusion resolve
// The filtered contact transmittance at a full-resolution pixel of depth z (x), and its surround (y). Below full resolution: the 4
// nearest contact texels, weighted bilinearly and by how well their depth matches, so a pixel never takes the occlusion of a surface in
// front of or behind it.
float2 ContactSample(float2 u, float z)
{
#if CT_DIV > 1
    float2 h = u * CT_SIZE - 0.5;
    int2 i0 = int2(floor(h));
    float2 f = h - float2(i0);
    float2 sum = float2(0, 0);
    float ws = 0.0;
    [unroll]
    for (int k = 0; k < 4; k++)
    {
        int2 idx = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), int2(CT_W - 1, CT_H - 1));
        float4 t = tex2Dlod(sContactT2, float4((float2(idx) + 0.5) / CT_SIZE, 0, 0));
        float2 bw = lerp(1.0 - f, f, float2(k % 2, k / 2));
        float dz = abs(t.g - z) / max(z, 1.0e-5);
        float w = bw.x * bw.y * (1.0 - smoothstep(0.01, 0.04, dz));
        sum += t.rb * w;
        ws += w;
    }
    return ws > 1.0e-5 ? sum / ws : float2(1, 1);
#else
    return tex2Dlod(sContactT2, float4(u, 0, 0)).rb;
#endif
}

// The Occlusion, merged into the GI and returned as the factor contactF (below 1 = darker).
// The local visibility T_c is the filtered two-stage bitmask, upsampled on depth (each pixel takes the contact texels on its own
// surface). It is compared with the same quantity around the pixel (on a ring of radius Occlusion Surround Range on the same surface,
// built once per contact texel by the blur pass), three quarters open air for the darkening side (half for the bounce side), so only
// places more enclosed than their surroundings change: contactF = (T_c / T_ref) ^ (2 x Occlusion Amount).
// The albedo response compares the pixel's brightness with the surface's local mean (the cascade-resolution box average, upsampled
// with the GI's own weights).
float3 ContactResolve(float2 uv, float z, float3 raw, float3 gi, float lumW, out float contactF)
{
    contactF = 1.0;
    if (OcclusionAmount == 0.0 && AlbedoResponse <= 0.0)
        return gi;
    float occlusionFade = GetOcclusionDistanceFade(z);
    if (OcclusionAmount != 0.0 && occlusionFade > 0.001)
    {
        float4 gf = GeoFullAtZ(uv, z);                   // this pixel's thin mark
        float2 cs = ContactSample(uv, z);                // filtered visibility, and the surround built by the Occlusion filter
        float Tc = cs.x;
        float TcW = cs.y;
        float Tref = max(lerp(TcW, 1.0, (OcclusionAmount > 0.0) ? 0.75 : 0.5), 0.25);
        float ratio = clamp(Tc / Tref, 0.0, 1.15);
        float contrast = 2.0 * OcclusionAmount;
        if (contrast > 1.0 && ratio < 1.0)
            contrast = 1.0 + (contrast - 1.0) * smoothstep(0.0, 0.2, 1.0 - ratio);
        contactF = lerp(1.0, clamp(pow(max(ratio, 0.05), contrast), 0.0, 3.0), occlusionFade * (1.0 - gf.w));
    }

    float3 albedoF = float3(1, 1, 1);
    if (AlbedoResponse > 0.0)
    {
        float lumC = dot(raw, LUMA);
        float lr = clamp(lumC / max(lumW, 0.02), 0.2, 2.5);
        float3 chroma = clamp(raw / max(lumC, 1.0e-3), 0.0, 3.0);
        float3 resp = lr * lerp(float3(1, 1, 1), chroma, 0.5);
        albedoF = lerp(float3(1, 1, 1), resp, AlbedoResponse);
    }
    return gi * contactF * albedoF;
}

// Debug: Normals / Canvas View (everything except Off-Screen Light Only, which runs the whole pipeline).
float3 DebugNormalColor(float3 n) { return n * 0.5 + 0.5; }

float4 GBufferDebug(float2 uv, float depth)
{
    if (GBView() == 7)
    {
#if CRCGI_CANVAS_MARGIN > 0
        float4 cv = tex2Dlod(sCanvas, float4(uv, 0, 0));
        float3 col = (tex2Dlod(sCanvasZ, float4(uv, 0, 0)).r <= 0.0) ? float3(0.0, 0.0, 0.12) : cv.rgb * DebugGain;
        float2 lo = CANVAS_M / (1.0 + 2.0 * CANVAS_M), hi = (1.0 + CANVAS_M) / (1.0 + 2.0 * CANVAS_M);
        float2 px = 2.0 * ReShade::PixelSize;
        bool inside = all(uv >= lo - px) && all(uv <= hi + px);
        bool core = all(uv >= lo + px) && all(uv <= hi - px);
        return float4((inside && !core) ? float3(1, 0.85, 0) : col, 1.0);
#else
        return float4(0.3, 0, 0.3, 1.0);   // CRCGI_CANVAS_MARGIN is 0: there is no canvas
#endif
    }
    if (depth >= SkyDepthThreshold)
        return float4(0, 0, 0, 1.0);
    return float4(DebugNormalColor(GeoFullAt(uv).xyz), 1.0);
}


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
    rc_float2 sum = rc_float2(0, 0);
    float ws = 0.0;
    [unroll]
    for (int k = 0; k < 4; k++)
    {
        int2 idx = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), int2(CT_W - 1, CT_H - 1));
        float4 t = tex2Dlod(sContactT2, float4((float2(idx) + 0.5) / CT_SIZE, 0, 0));
        float2 bw = lerp(1.0 - f, f, float2(k % 2, k / 2));
        float dz = abs(t.g - z) / max(z, 1.0e-5);
        float w = bw.x * bw.y * (1.0 - smoothstep(0.01, 0.04, dz));
        sum += rc_float2(t.rb) * rc_float(w);
        ws += w;
    }
    return ws > 1.0e-5 ? float2(sum) / ws : float2(1, 1);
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
float3 ContactResolve(float2 uv, float z, float3 raw, float3 gi, float lumW, float thin, out float contactF)
{
    contactF = 1.0;
    if (OcclusionAmount == 0.0 && AlbedoResponse <= 0.0)
        return gi;
    float occlusionFade = GetOcclusionDistanceFade(z);
    if (OcclusionAmount != 0.0 && occlusionFade > 0.001)
    {
        float2 cs = ContactSample(uv, z);                // filtered visibility, and the surround built by the Occlusion filter
        float Tc = cs.x;
        float TcW = cs.y;
        float Tref = max(lerp(TcW, 1.0, (OcclusionAmount > 0.0) ? 0.75 : 0.5), 0.25);
        float ratio = clamp(Tc / Tref, 0.0, 1.15);
        float contrast = 2.0 * OcclusionAmount;
        if (contrast > 1.0 && ratio < 1.0)
            contrast = 1.0 + (contrast - 1.0) * smoothstep(0.0, 0.2, 1.0 - ratio);
        contactF = lerp(1.0, clamp(pow(max(ratio, 0.05), contrast), 0.0, 3.0), occlusionFade * (1.0 - saturate(thin * ContactThinRejection)));
    }

    float3 albedoF = float3(1, 1, 1);
    if (AlbedoResponse > 0.0)
    {
        // Reflectance relative to the surface around the pixel. The ratio c / m of the pixel to its surroundings holds the reflectance
        // detail, but also every shadow edge and highlight; 2 c / (c + m) follows it with half the slope around the mean and never
        // passes 2, so the added light can only carry the detail the picture has, not sharpen it, and leaves no halo where the
        // average reaches across an edge. The hue: the colour the surface shows, no channel reflecting more than arrives.
        float3 seen = WorkToLight(raw);
        float c = dot(seen, LUMA), m = LumToLight(lumW);
        float detail = 2.0 * (c + 1.0e-4) / (c + m + 2.0e-4);
        // A lone shadow edge is contrast along one screen axis; surface texture has it along both. Where only one axis changes, the
        // ratio is the lighting's, not the surface's, and is eased back to 1. Sampled only where the ratio is far from 1.
        if (abs(detail - 1.0) > 0.15)
        {
            float2 r = 6.0 * float2(BUFFER_RCP_WIDTH, BUFFER_RCP_HEIGHT);
            float lc = dot(raw, LUMA);
            float4 l = float4(dot(BackBufferWork(uv - float2(r.x, 0.0)), LUMA), dot(BackBufferWork(uv + float2(r.x, 0.0)), LUMA),
                              dot(BackBufferWork(uv - float2(0.0, r.y)), LUMA), dot(BackBufferWork(uv + float2(0.0, r.y)), LUMA));
            float4 d = abs(l - lc) / (l + lc + 0.04);
            float2 axis = float2(max(d.x, d.y), max(d.z, d.w));
            float lone = smoothstep(0.1, 0.3, max(axis.x, axis.y)) * (1.0 - smoothstep(0.03, 0.12, min(axis.x, axis.y)));
            detail = lerp(detail, 1.0, lone);
        }
        float3 chroma = seen / max(c, 1.0e-5);
        chroma /= max(1.0, max(chroma.r, max(chroma.g, chroma.b)));
        float3 surface = (c > 1.0e-5) ? detail * chroma : detail.xxx;
        if (DiffuseModel == 1)
        {
            // Burley: the light is filtered by the surface, not laid over it. A power of the reflectance (no white floor mixed in),
            // and a soft shoulder above 1 on the strongest channel that scales all three together, so hue and texture survive.
            albedoF = pow(max(surface, 1.0e-6), AlbedoResponse);
            float top = max(albedoF.r, max(albedoF.g, albedoF.b));
            if (top > 1.0)
                albedoF *= (1.0 + 0.25 * (1.0 - exp(-(top - 1.0) / 0.25))) / top;
        }
        else
            albedoF = lerp(float3(1, 1, 1), min(surface, 1.0), AlbedoResponse);   // Lambert: as before
    }
    return gi * contactF * albedoF;
}

// Debug: Shader View, the cascades' normals and the canvas (everything except Off-Screen Light Only, which runs the whole pipeline).
float3 DebugNormalColor(float3 n) { return n * 0.5 + 0.5; }

float4 GBufferDebug(float2 uv, float depth)
{
    if (GBView() == 7 && OffscreenCanvas == 3)
    {
        // The cube map from inside it: the camera stands in the middle, looks where the game's camera looks and sees nearly all the way
        // round (a stereographic view, 110 degrees up and down, 137 to the sides). The screen is outlined in yellow in the middle,
        // the edges of the cube, which stay with the world, in grey. A surface shows where it is from here, not from the anchor.
        float2 p = (uv * 2.0 - 1.0) * float2(BUFFER_ASPECT_RATIO, 1.0) * tan(110.0 * RC_PI / 360.0);
        float3 v = float3(2.0 * p, 1.0 - dot(p, p)) / (1.0 + dot(p, p));
        float4 at = CamPoseAt(1);
        float3 w = QuatRotate(CamPoseAt(0), v);
        float4 cz;
        float2 u = CubeHit((at.w > 0.5) ? float3(0, 0, 0) : at.xyz, w, cz);
        float3 c = (cz.r <= 0.0) ? float3(0.0, 0.0, 0.12) : ((cz.r >= CUBE_SKY * 0.5) ? float3(0.35, 0.45, 0.6)
                 : LightToWork(tex2Dlod(sCube, float4(u, 0, 0)).rgb * DebugGain));
        float3 aw = abs(w);
        float most = max(aw.x, max(aw.y, aw.z)), mid = max(min(aw.x, aw.y), min(max(aw.x, aw.y), aw.z));
        c = lerp(c, float3(0.5, 0.5, 0.5), 0.6 * smoothstep(0.985, 0.995, mid / most));
        float2 e = abs(v.xy) / (max(v.z, 1.0e-6) * TanHalf());
        float edge = max(e.x, e.y);
        return float4((v.z > 0.0 && edge < 1.0 && edge > 0.98) ? float3(1, 0.85, 0) : c, 1.0);
    }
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
    return float4(DebugNormalColor(OctDecode(tex2Dlod(sGeoN, float4(uv, 0, 0)).xy)), 1.0);
}


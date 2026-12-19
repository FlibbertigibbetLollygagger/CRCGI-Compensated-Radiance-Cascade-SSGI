//! Occlusion mask
float ContactBitmask(float2 uv, float z, float3 n, float2 pix, out float blockerPx, out float skyOpen)
{
    blockerPx = 0.0;
    skyOpen = 1.0;
    float2 th = TanHalf();                      // once per pixel: ViewPos and PixelAngle would each take it again, per sample
    float3 P0 = ViewPosT(uv, z, th);
    float3 V = normalize(-P0);
    float pxView = z * PixelAngleT(th);
    float3 P = P0 + n * (ContactBiasTexels * RC_DIV * pxView * 0.5 + 0.25 * pxView);   // off the surface (Contact Depth Bias)
    int slices = clamp(BitmaskSlices, 1, 4);
    int steps = clamp(BitmaskSteps, 2, 16);
    int broadSteps = BroadOn() ? clamp(BroadSteps, 2, 8) : 0;
    float nearRadiusPx = max(ContactRadiusTexels * RC_DIV, 1.0);
    float startPx = 1.0;
    float totalRadiusPx = nearRadiusPx + BroadRangeTexels * RC_DIV;
    float growth = pow(max(totalRadiusPx / nearRadiusPx, 1.0), 1.0 / float(max(broadSteps, 1)));
    // Occluders count only within twice the radius in view space (measured on a camera-facing surface at this depth): at grazing
    // angles the screen radius spans a long way of ground, which would otherwise shade from far off and flicker.
    float maxDist2 = (2.0 * nearRadiusPx * pxView) * (2.0 * nearRadiusPx * pxView);
    float farMaxDist = 2.0 * totalRadiusPx * pxView;
    // The tangent-plane margin (sine of the angle a sample must stand above it): about one sector facing the camera, up to about 17
    // degrees at grazing view, where the normal from the depth buffer is least reliable.
    float planeMargin = lerp(0.3, 0.1, saturate(dot(n, V) * 4.0));
    // Interleaved spatial phases. No frame index or camera-speed phase transitions.
    float turn = frac(52.9829189 * frac(dot(pix, float2(0.06711056, 0.00583715))));
    float jitter = 0.375 + 0.25 * frac(turn * 5.0);
    float vis = 0.0, bSum = 0.0, bBits = 0.0;
    float skyT = 0.0, skyW = 0.0;
    [loop]
    for (int s = 0; s < slices; s++)
    {
        float phi = (float(s) + turn) * RC_PI / float(slices);
        float2 dir = float2(cos(phi), sin(phi));
        float3 dir3 = normalize(ViewPosT(uv + dir * ReShade::PixelSize, z, th) - P0);   // the slice's direction in view space
        float3 axis = normalize(cross(dir3, V));
        float3 nP = n - axis * dot(n, axis);                                         // the normal projected into the slice
        float nLen = max(length(nP), 1.0e-5);
        float3 orthoN = normalize(dir3 - dot(dir3, V) * V);                         // the slice's in-plane axis across V
        float nAng = (dot(orthoN, nP) >= 0.0 ? 1.0 : -1.0) * acos(clamp(dot(nP, V) / nLen, -1.0, 1.0));
        uint occluded = 0u;                                                          // stage 1, full weight
        uint broad = 0u;                                                             // stage 2, weighted
        float broadOcc = 0.0;
        [unroll]
        for (int side = -1; side <= 1; side += 2)
        {
            // Stage 1: contact, the full-resolution depth over Contact Radius.
            [loop]
            for (int i = 0; i < steps; i++)
            {
                float travel = startPx + max(nearRadiusPx - startPx, 1.0) * pow((float(i) + jitter) / float(steps), BitmaskStepPower);
                float2 uvS = uv + float(side) * dir * travel * ReShade::PixelSize;
                if (any(uvS < 0.0) || any(uvS >= 1.0))
                    break;
                uvS = (floor(uvS / ReShade::PixelSize) + 0.5) * ReShade::PixelSize;
                float zS = GetStabilizedLinearDepth(uvS);
                if (zS <= 0.0 || zS >= SkyDepthThreshold)
                    continue;
                float thick = BlockerThickness(tex2Dlod(sGeoN, float4(uvS, 0, 0)).zw, zS);
                float3 S = ViewPosT(uvS, zS, th);
                float d;
                uint bits = ContactSampleBits(S, S * ((zS + thick) / max(zS, 1.0e-6)), P, n, V, orthoN, nAng, planeMargin, maxDist2, d);
                if (bits != 0u && GeoFullAtZ(uvS, zS).w > 0.5)
                    bits = 0u;                                                       // a thin feature casts no contact occlusion
                uint fresh = bits & ~occluded;
                if (fresh != 0u)
                {
                    float nb = float(ContactBitCount(fresh));
                    bSum += nb * travel;
                    bBits += nb;
                }
                occluded |= bits;
            }
        }
        // Complete contact on both sides before claiming any remaining sectors.
        [unroll]
        for (int sideB = -1; sideB <= 1; sideB += 2)
        {
            // Broad steps read a paired front and chord. Test coverage only for new blockers.
            [loop]
            for (int f = 0; f < broadSteps; f++)
            {
                float travel = nearRadiusPx * pow(growth, float(f) + jitter);
                float2 uvS = uv + float(sideB) * dir * travel * ReShade::PixelSize;
                if (any(uvS < 0.0) || any(uvS >= 1.0))
                    break;
                float2 frontChord = tex2Dlod(sGeoN, float4(uvS, 0, 0)).zw;
                float zFront = frontChord.x;
                if (zFront <= 0.0 || zFront >= SkyDepthThreshold)
                    continue;
                float zBack = zFront + BlockerThickness(frontChord, zFront);
                float3 S = ViewPosT(uvS, zFront, th);
                float d;
                uint bits = ContactSampleBits(S, S * (zBack / zFront), P, n, V, orthoN, nAng, planeMargin, farMaxDist * farMaxDist, d);
                uint fresh = bits & ~(occluded | broad);
                if (fresh != 0u)
                {
                    float2 ownerUV = (floor(uvS * RC_SIZE) + 0.5) / RC_SIZE;
                    if (tex2Dlod(sThin, float4(ownerUV, 0, 0)).r >= 0.5)
                        continue;
                    float w = (1.0 - smoothstep(0.5, 1.0, d / farMaxDist)) * BroadStrength;
                    float nb = float(ContactBitCount(fresh));
                    broadOcc += nb * w;
                    bSum += nb * w * travel;
                    bBits += nb * w;
                    broad |= fresh;
                }
            }
        }
        float sliceOcc = min(float(ContactBitCount(occluded)) + broadOcc, 32.0) / 32.0;
        vis += 1.0 - sliceOcc;
        // The upward sky: the half of the slice's half-circle on the side that points up (view space y points down), as far as the
        // broad stage covers it, weighted by how steeply the slice points up.
        float up = abs(dir3.y);
        if (broadSteps > 0 && up > 0.05)
        {
            uint upHalf = (dir3.y < 0.0) ? 0xFFFF0000u : 0x0000FFFFu;
            uint upBroad = broad & upHalf;
            skyT += up * (1.0 - float(ContactBitCount(upBroad)) / 16.0 * min(BroadStrength, 1.0));
            skyW += up;
        }
    }
    blockerPx = (bBits > 0.0) ? bSum / bBits : 0.0;
    if (skyW > 1.0e-3)
        skyOpen = skyT / skyW;
    // Surfaces seen almost edge-on (far ground near the horizon) get none: what an occlusion would show there is under a pixel, and
    // neither the history nor the blur can settle a single slice on them (they reject their neighbours there).
    return lerp(1.0, vis / float(slices), saturate(dot(n, V) * 6.0));
}

// The bitmask pass of one occlusion texel: (visibility, depth, occluder distance in pixels, thin mark).
float4 ContactCore(float2 uv, float2 pix)
{
    uv = ContactAnchor(uv);
    float z = GetStabilizedLinearDepth(uv);
    if (BitmaskThickness <= 0.0 || z >= SkyDepthThreshold || GetOcclusionDistanceFade(z) <= 0.001)
        return float4(1, z, 0, 0);                     // sky, or beyond Max Occlusion Distance: open
    z = max(z, 1e-4);

    // Thin features: 1 and 2 pixels from the full-resolution geometry, 4 pixels here (in front of both sides along 4 axes by 0.3 % of
    // the depth or more, fully thin at 0.9 %), and the cascades' own mark.
    float ext = 0.0;
    [unroll]
    for (int q = 0; q < 4; q++)
    {
        float2 dq = (q == 0) ? float2(1.0, 0.0) : ((q == 1) ? float2(0.0, 1.0) : ((q == 2) ? float2(0.7071, 0.7071) : float2(0.7071, -0.7071)));
        float2 o = dq * 4.0 * ReShade::PixelSize;
        float da = DepthAtPixel(uv + o) - z;
        float db = DepthAtPixel(uv - o) - z;
        if (da > 0.0 && db > 0.0)
            ext = max(ext, min(da, db));
    }
    float4 geo = GeoFullAtZ(uv, z);                    // this pixel's thin mark
    float owner;
    float3 nC = CascadeNormalAt(uv, z, geo.xyz, owner);
    float coarse = owner * tex2Dlod(sThin, float4((floor(uv * RC_SIZE) + 0.5) / RC_SIZE, 0, 0)).r;
    float thin = max(geo.w, max(smoothstep(0.003, 0.009, ext / z), coarse));
    if (thin >= 0.999)
        return float4(1, z, 0, 1);

    // The cascades' smoothed normal: the per-pixel normal of fine or noisy geometry turns from pixel to pixel and every slice's
    // half-circle would turn with it.
    float blocker, skyOpen;
    float vis = ContactBitmask(uv, z, nC, pix, blocker, skyOpen);
    // Upward sky occlusion: an overhang, arch, eave or ladder the broad stage found above this place shades it from the sky light, up
    // to half, once more of the sky above is covered than Sky Occlusion Tolerance allows; the Sky Occlusion Contrast curve shapes it as
    // it does the cascades' sky visibility.
    float skyF = saturate(skyOpen / max(1.0 - SkyOcclusionTolerance, 0.01));
    vis *= lerp(1.0, pow(max(skyF, 1.0e-6), SkyOcclusionContrast), 0.5);
    return float4(lerp(vis, 1.0, thin), z, blocker, thin);
}

void PS_Contact(float4 pos : SV_Position, float2 uv : TexCoord, out float4 acc : SV_Target0)
{
    if (!ContactOn())
        discard;
    acc = ContactCore(uv, floor(pos.xy));
}

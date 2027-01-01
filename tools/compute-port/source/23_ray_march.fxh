//! Ray march
// The facing weight of a hit (facingDot = n . -D). A matte surface has the same radiance from every angle it is seen at, and a
// grazing one is already hit by fewer rays (it fills less of the hemisphere), so the physical weight is a front/back test: full for
// the front, nothing for the back. Facing Check Slope sets how sharp the step is (the band only absorbs normal noise), Facing Check
// Bias the weight of a surface seen exactly edge-on.
float FacingWeightOf(float facingDot)
{
    return saturate(facingDot * (10.0 * FacingCheckSlope) + FacingCheckBias);
}

struct RayShared
{
    float2 th;                  // TanHalf()
    float  pixA;                // PixelAngle()
    float  rStart, rLen, g;     // CascadeInterval(level)
    int    steps;
    float  stepLen;
    float  coneScale;
    float  coneMinLod;          // smallest cone mip of this cascade (RaySharedOf)
    float  reachInv;
    float  softness;
    float  sepFar;
    int    lodp;
    float  jitAmt;              // TraceSub's jitter amount for this probe
    float2 r2T;                 // TraceSub's whole-pattern shift (1 to 3 rays), when the jitter is on
    float4 pose;                // the world-space canvas: camera orientation, and position from the cube map's anchor
    float3 camAt;
};

// The first remembered surface along a ray from o (seen from the cube map's anchor) in the world direction w: its place in the cube map, and
// what CubeZ holds there. The map is seen from the anchor, not from o, so the direction is corrected by where the ray meets the
// remembered distance.
float2 CubeHit(float3 o, float3 w, out float4 z)
{
    float b = dot(o, w), oo = dot(o, o);
    float2 u = CubeUV(w);
    z = tex2Dlod(sCubeZ, float4(u, 0, 0));
    [unroll]
    for (int i = 0; i < 3; i++)
    {
        if (z.x > 0.0 && z.x < CUBE_SKY * 0.5)
        {
            float t = -b + sqrt(max(b * b - oo + z.x * z.x, 0.0));     // where the ray is z.x away from the anchor
            u = CubeUV(o + w * max(t, 0.0));
            z = tex2Dlod(sCubeZ, float4(u, 0, 0));
        }
    }
    return u;
}

// A ray that found nothing in any cascade, looked up in the world-space canvas (CubeHit).
// Returns 0 = open sky (hitW = 1), 2 = blocked by the share hitW, 3 = blocked with the light of what it hit.
int CanvasEscape(float2 uvP, float dP, float3 D, RayShared L, out float3 hitRad, out float hitW)
{
    hitRad = float3(0, 0, 0);
    hitW = 1.0;
    float3 o = QuatRotate(L.pose, ViewPosT(uvP, dP, L.th)) + L.camAt;
    float3 w = QuatRotate(L.pose, D);
    float4 z;
    float4 u = float4(CubeHit(o, w, z), 0, 0);
    if (z.x >= CUBE_SKY * 0.5)
        return 0;
    if (z.x <= 0.0)
    {
        hitW = SkyEnclosure * (1.0 - CamPoseAt(2).y);                  // never seen: as open as what is known of the upward half
        return (hitW > 0.0) ? 2 : 0;
    }
    float4 c = tex2Dlod(sCube, u);
    float3 nR = OctDecode(z.yz);
    float facing = lerp(1.0, FacingWeightOf(dot(nR, -w)), FacingCheckIntensity);
    // Near surfaces (walls, ceilings) enclose in full. One many times farther than the receiver is from the camera (terrain) encloses
    // only as far as it faces the ray; the rest of the ray goes on to the sky.
    float far = smoothstep(3.0, 12.0, z.x / max(dP, 1.0e-4));
    float encl = SkyEnclosure * lerp(1.0, saturate(dot(nR, -w)), far);
    hitW = encl;
    hitRad = c.rgb * (facing * CanvasTrustCurve(CanvasStrength * c.a) * HitFalloff(1.0, dP) * encl);
    return 3;
}

int MarchRay(float2 uvP, float dP, float3 nP, float3 D, int level, float jit, RayShared L, out float3 hitRad, out float hitW)
{
    hitRad = float3(0, 0, 0);
    hitW = 1.0;
    float pixA = L.pixA;
    float2 th = L.th;
    float darkC = 0.0;                      // the remembered occlusion this ray passed at or behind off screen (Canvas Occlusion Memory)
    float enclC = 0.0;                      // the remembered enclosure it passed (the cascades' own, stored with the canvas)

    // Ray origin and screen direction.
    float2 uvO = uvP;
    float zO = dP;
    float a = 1.0;
    float2 dirS;
    if (RayDepthModel == 1)
    {
        float3 O = ViewPosT(uvP, dP, th) + nP * (PerspectiveLift * TexelSizeT(dP, th));
        uvO = ViewToUVT(O, th);
        zO = O.z;
        float2 v = O.z * D.xy - D.z * O.xy;   // projected direction of the 3D ray on the view plane
        a = length(v);
        if (zO <= 0.0 || a < 1e-6 * zO)
            return 0;                         // along the line of sight: never moves on screen
        dirS = v / a;
    }
    else
    {
        float halfHeight = max(0.5 * RayDepthSlope, 1e-4);
        float3 O = float3((uvP * 2.0 - 1.0) * float2(halfHeight * BUFFER_ASPECT_RATIO, halfHeight), 1.0) * dP;
        float2 v = O.z * D.xy - D.z * O.xy;
        a = length(v);
        if (a < 1e-6 * dP)
            return 0;
        dirS = v / a;
        pixA = 2.0 * halfHeight / float(BUFFER_HEIGHT);
    }

    // Interval of this cascade: manual (R0, growth) or the physical penumbra-uniform layout.
    float rStart = L.rStart, rLen = L.rLen, g = L.g;
    if (rLen < 0.5)
        return 0;                           // beyond the reach: nothing left to trace here
    int steps = L.steps;
    float stepLen = L.stepLen;

    // Cascade Cross-Fade: keep marching into the parent's interval with the same step, fading this cascade out there.
    int ovSteps = 0;
    if (CascadeOverlap > 0.0 && level < CRCGI_CASCADES - 1 && CascadeDebugLevel == 0)
        ovSteps = int(ceil(float(steps) * CascadeOverlap));
    float ovLen = max(float(ovSteps) * stepLen, 1.0e-3);
    float stepView = stepLen * RES_SCALE * pixA;    // view-plane size of one step, for the footprint thickness

    // Width of this cascade's cone per unit of travel (2 / directions-per-axis).
    float coneScale = L.coneScale;
    // Falloff relative to the cascade: with the physical layout the divisor follows the cascade's own end distance, so a
    // hit at the same relative position counts the same in every cascade; manual: scale-invariant with the scale slider.
    float reachInv = L.reachInv;            // travel -> fraction of the full reach
    float softness = L.softness;
    // Far hits come from other depths: relax the separation limit. By view angle too: head on the limit is tighter (0.75), on a
    // grazing floor or wall, whose own depth runs away across the screen, up to 3x, so it does not reject itself.
    float nv = abs(dot(nP, normalize(ViewPosT(uvP, 1.0, th))));
    float sepFar = L.sepFar * (0.75 / max(nv, 0.25));

    // Coarse cascades (3 and up) test against the depth range of the step's whole footprint, from the min/max pyramid.
    int lodp = L.lodp;

    float driftLim = RayDepthDriftLimit * DepthTolScale(zO);   // the drift limit of this ray (RayDrift)
    float2 dr0 = RayDrift(rStart * RES_SCALE, D, zO, a, pixA, driftLim);
    if (dr0.y <= 0.0)
        return 0;
    float prevDrift = dr0.x;

    [loop]
    for (int s = 0; s < 21; s++)            // StepsFar 12 + 2 (cascades 4 and up) + Cross-Fade 0.5 x 14
    {
        if (s >= steps + ovSteps)
            break;

        float travelRef = rStart + (float(s) + jit) * stepLen;   // internal travel units
        float travelPx = travelRef * RES_SCALE;
        float2 uvS = uvO + dirS * travelPx * ReShade::PixelSize;
        // 1 inside this cascade's own interval, fading to 0 across the cross-fade zone.
        float ovW = (s < steps) ? 1.0 : saturate(1.0 - (float(s - steps) + jit) * stepLen / ovLen);
        if (any(uvS < 0.0) || any(uvS >= 1.0))
        {
#if CRCGI_CANVAS_MARGIN > 0
            // Off-Screen Canvas: march on through the remembered border as through the screen (no normals there, so no
            // facing check; thickness from the object thickness and the ray's own depth change only).
            [branch]
            if (OffscreenCanvas == 3)
            {
                // World-space: the remembered surface in the direction of the ray's point, seen from the cube map's anchor.
                float2 drQ = RayDrift(travelPx, D, zO, a, pixA, driftLim);
                if (drQ.y <= 0.0)
                    break;
                float stepDzQ = abs(drQ.x - prevDrift);
                prevDrift = drQ.x;
                float zRayQ = zO + drQ.x;
                float3 v = QuatRotate(L.pose, ViewPosT(uvS, zRayQ, th)) + L.camAt;
                float4 uQ = float4(CubeUV(v), 0, 0);
                float4 qz = tex2Dlod(sCubeZ, uQ);
                if (qz.x <= 0.0 || qz.x >= CUBE_SKY * 0.5)
                    continue;                       // nothing known there, or sky: the ray passes
                float dQ = zRayQ * qz.x * rsqrt(max(dot(v, v), 1.0e-20));   // the remembered surface's depth along the ray's view line
                float thickQ = min(max(ObjectThickness, 0.5 * HitThicknessCap) * dQ + stepDzQ, HitThicknessCap * dQ);
                float2 mem = UnpackOcclusion(qz.w) * (ovW * saturate(1.0 - (dQ - zRayQ) / (4.0 * thickQ)));
                darkC = max(darkC, mem.x);
                enclC = max(enclC, mem.y);
                if (zRayQ > dQ - HitFrontTolerance * thickQ && zRayQ < dQ + thickQ)
                {
                    float facingQ = lerp(1.0, FacingWeightOf(dot(OctDecode(qz.yz), -QuatRotate(L.pose, D))), FacingCheckIntensity);
                    float4 cq = tex2Dlod(sCube, uQ);
                    if (facingQ > 0.01 && dot(cq.rgb, float3(1, 1, 1)) > 1e-5)
                    {
                        hitW = CanvasTrustCurve(CanvasStrength * cq.a) * ovW;
                        hitRad = cq.rgb * (HitFalloff(travelRef * reachInv, dP) * facingQ * hitW);
                        return 3;
                    }
                }
                continue;
            }
            float2 uvC = ScreenToCanvas(uvS);
            if (OffscreenCanvas != 0 && all(uvC >= 0.0) && all(uvC < 1.0))
            {
                float2 drC = RayDrift(travelPx, D, zO, a, pixA, driftLim);
                if (drC.y <= 0.0)
                    break;
                float stepDzC = abs(drC.x - prevDrift);
                prevDrift = drC.x;
                float4 cz = tex2Dlod(sCanvasZ, float4(uvC, 0, 0));   // remembered distance, occlusion, enclosure, trust
                if (cz.x <= 0.0)
                    continue;                       // nothing known there: the ray passes
                float2 vC = (uvS * 2.0 - 1.0) * th;
                float dC = cz.x * rsqrt(1.0 + dot(vC, vC));   // the remembered point's depth where it sits on the canvas now
                if (dC >= SkyDepthThreshold)
                    continue;                       // sky: the ray passes
                float zRayC = zO + drC.x;
                // The canvas is coarse and remembered, so its hit band is generous (half the maximum hit thickness at least).
                float thickC = min(max(ObjectThickness, 0.5 * HitThicknessCap) * dC + stepDzC, HitThicknessCap * dC);
                // Remembered occlusion and enclosure: full behind the surface, fading out over four hit bands in front of it, and
                // with the texel's trust through the same curve its light uses (an almost-forgotten occluder counts for less).
                float nearC = ovW * saturate(1.0 - (dC - zRayC) / (4.0 * thickC)) * CanvasTrustCurve(cz.w);
                darkC = max(darkC, cz.y * nearC);
                enclC = max(enclC, cz.z * nearC);
                if (zRayC > dC - HitFrontTolerance * thickC && zRayC < dC + thickC)
                {
                    float relSepC = (dC - dP) / (dP + 0.5 * DepthEps(dP));
                    float sepLimitC = DepthSeparationLimit * sepFar * ((relSepC < 0.0) ? lerp(1.0, 0.4, ForegroundBleedBlock) : 1.0);
                    float sepWC = 1.0 - smoothstep(sepLimitC * (1.0 - softness), sepLimitC, abs(relSepC));
                    float4 cv = tex2Dlod(sCanvas, float4(uvC, 0, 0));   // light, trust
                    if (sepWC > 0.01 && dot(cv.rgb, float3(1, 1, 1)) > 1e-5)
                    {
                        float falloffC = HitFalloff(travelRef * reachInv, dP);
                        hitW = CanvasTrustCurve(CanvasStrength * cv.a) * ovW;
                        hitRad = cv.rgb * falloffC * sepWC * hitW;
                        return 3;
                    }
                }
                continue;
            }
#endif
            // The ray left the screen. It picks up the light from just outside the screen where it left: the remembered canvas texel
            // next to the border (with the bounce it was stored with), or, where nothing is remembered, the border pixel with its
            // bounce. Either counts as a hit under the same depth-separation, facing and falloff rules as an ordinary hit.
            if (ScreenEdgeExtend > 0.0 && level <= 2)   // only the short cascades: the border is a poor stand-in for a far wall
            {
                float2 hp = 0.5 / RC_SIZE;
                float2 uvB = clamp(uvS, hp, 1.0 - hp);
                float4 gB = tex2Dlod(sGeoN, float4(uvB, 0, 0));
                float dB = gB.z;
                float trustB = 1.0;
                bool outside = false;
                float3 c = float3(0, 0, 0);
#if CRCGI_CANVAS_MARGIN > 0
                if (OffscreenCanvas != 0 && OffscreenCanvas != 3)
                {
                    float2 uvR = clamp(uvS, -hp, 1.0 + hp);                 // the first canvas texel outside the screen
                    float4 uR = float4(ScreenToCanvas(uvR), 0, 0);
                    float2 zR = tex2Dlod(sCanvasZ, uR).rg;
                    if (zR.x > 0.0)
                    {
                        float4 cR = tex2Dlod(sCanvas, uR);
                        float2 vR = (uvR * 2.0 - 1.0) * th;
                        dB = zR.x * rsqrt(1.0 + dot(vR, vR));
                        trustB = CanvasTrustCurve(cR.a);
                        c = cR.rgb;
                        outside = trustB > 0.0;
                    }
                }
#endif
                if (!outside)
                {
                    float lod = min(max(log2(max(travelPx * coneScale / RC_DIV, 1.0)), L.coneMinLod), MaxConeMip);
                    float4 radB = tex2Dlod(sRad, float4(uvB, 0, lod));
                    c = radB.rgb;
                    if (Multibounce && MultibounceAmount > 0.0)
                    {
#if CRCGI_SECONDARY_DIVISOR > 0
                        c += MultibounceLightMap(radB, uvB, travelRef, level);   // the border's second bounce, as for an on-screen hit
#else
                        c += MultibounceLight(radB, uvB, gB.z, OctDecode(gB.xy), travelRef, level);
#endif
                    }
                }
                if (dB < SkyDepthThreshold)
                {
                    float relSep = (dB - dP) / (dP + 0.5 * DepthEps(dP));
                    float sepLimit = DepthSeparationLimit * sepFar * ((relSep < 0.0) ? lerp(1.0, 0.4, ForegroundBleedBlock) : 1.0);
                    float sepW = 1.0 - smoothstep(sepLimit * (1.0 - softness), sepLimit, abs(relSep));
                    float facingDot = dot(OctDecode(gB.xy), -D);              // the border's normal stands in for the texel next to it
                    float facingWeight = lerp(1.0, FacingWeightOf(facingDot), FacingCheckIntensity);
                    float falloff = HitFalloff(travelRef * reachInv, dP);
                    hitW = ScreenEdgeExtend * trustB * ovW;
                    hitRad = c * facingWeight * falloff * sepW * hitW;
                    if (sepW > 0.01 && facingWeight > 0.01 && dot(hitRad, float3(1, 1, 1)) > 1e-5)
                    {
                        if (GBView() == 8 && !outside)
                        {
                            hitRad = float3(0, 0, 0);   // Off-Screen Light Only: the border pixel is on-screen light
                            return 2;
                        }
                        return 3;
                    }
                    hitW = 1.0;
                    hitRad = float3(0, 0, 0);
                }
            }
            break;
        }

        float2 dr = RayDrift(travelPx, D, zO, a, pixA, driftLim);
        if (dr.y <= 0.0)
            break;
        float drift = dr.x;
        float stepDz = abs(drift - prevDrift);   // how far the ray moved in depth during this step
        prevDrift = drift;

        float dS = GeoDepth(uvS);                // depth only (4 bytes) until the step can matter
        if (dS >= SkyDepthThreshold)
            continue;

        float lod = min(max(log2(max(travelPx * coneScale / RC_DIV, 1.0)), L.coneMinLod), MaxConeMip);
        float zRay = zO + drift;
        float delta = zRay - dS;   // > 0: ray is behind the surface

        // Flat emitters (a glowing decal, the face of a wall lamp) have no depth for a ray to run into: a ray of the two nearest
        // cascades that passes close in front of one (within 0.35 of the way it has come across the screen) is lit by it.
        float gap = dS - zRay;
        if (level < 2 && EmitterBrightnessInfluence > 0.0 && gap > 0.0 && gap < 0.35 * dS * travelPx * pixA)
        {
            float4 radE = tex2Dlod(sRad, float4(uvS, 0, lod));
            float e = EmitterFactor(radE.a) * EmitterContrast(radE.a, tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x);
            float relE = (dS - dP) / (dP + 0.5 * DepthEps(dP));
            float limE = DepthSeparationLimit * sepFar * ((relE < 0.0) ? lerp(1.0, 0.4, ForegroundBleedBlock) : 1.0);
            if (e > 0.5 && abs(relE) < limE && GBView() != 8)
            {
                hitW = ovW * e;
                hitRad = radE.rgb * HitFalloff(travelRef * reachInv, dP) * hitW;
                return 1;
            }
        }

        // Exact early-out: a ray in front of the surface by more than the widest band that surface could ever have can
        // neither hit it (hit band starts at dS - front tolerance x thickness) nor be blocked by it (needs delta > 0).
        // Skips the normal decode, the thickness maths and the radiance fetch for every step of a ray that is still in open space.
        if (level < 3 && zRay < dS - HitFrontTolerance * HitThicknessCap * dS * (1.0 + 2.0 * DarkSurfacesBlock))
            continue;

        // Thickness, scaled once: the object's own thickness plus what one step can hide, which is the ray's own depth change
        // and the surface's depth change across one stride (dz/du = z (n.xy . s) / |n . (u,1)| for a plane, u = view-plane
        // position). A longer step gets a thicker band in proportion, as a shadow-map bias grows with the cascade's texel
        // size, so no per-cascade multiplier is needed; thickness is in camera space as in McGuire & Mara 2014.
        float4 gS = tex2Dlod(sGeoN, float4(uvS, 0, 0));
        float3 nS = OctDecode(gS.xy);
        float2 uPlane = (uvS * 2.0 - 1.0) * th;
        float cosV = max(abs(dot(nS.xy, uPlane) + nS.z), 0.1);
        float slopeStep = dS * abs(dot(nS.xy, dirS)) / cosV * stepView;
        float objThick = min(gS.w * ThinObjectScale, ObjectThickness * dS);   // the measured thickness, capped
        float thick = objThick + stepDz + min(slopeStep, 0.25 * dS);
        thick = min(thick, HitThicknessCap * dS);   // never thicker than a fraction of the surface's own distance

        // A dark surface is a shadow caster: the darker, the thicker its band (Dark Surfaces Block Rays).
        float darkMul = 1.0;
        float4 radS = float4(0, 0, 0, 0);   // this step's hit radiance (rgb) and luminance (a): fetched once, used by both checks
        bool haveRad = false;
        if (DarkSurfacesBlock > 0.0)
        {
            radS = tex2Dlod(sRad, float4(uvS, 0, lod));
            haveRad = true;
            darkMul += 2.0 * DarkSurfacesBlock * (1.0 - smoothstep(0.0, 3.0 * ExposedBounceThreshold(tex2Dlod(sLum, float4(0.5, 0.5, 0, 0)).x) + 0.005, radS.a));
        }
        thick *= darkMul;

        // The band of ray depths that counts as a hit. One texel: the surface +- its thickness. Coarse cascades: the nearest
        // to the farthest surface in the footprint (so the footprint's own slope and relief need no guessed thickness) plus
        // what one step and the object's thickness can hide behind it.
        float hitLo = dS - HitFrontTolerance * thick;
        float hitHi = dS + thick;
        if (level >= 3)
        {
            float2 mm = PyrMinMax(lodp, uvS);
            if (mm.y > 0.0)
            {
                float tb = min(objThick + stepDz, HitThicknessCap * dS) * darkMul;
                hitLo = mm.x - HitFrontTolerance * (tb + (mm.y - mm.x));
                hitHi = mm.y + tb;
            }
        }

        if (zRay > hitLo && zRay < hitHi)
        {
            // Depth separation between emitter and receiver (relative, signed: < 0 = emitter in front).
            float relSep = (dS - dP) / (dP + 0.5 * DepthEps(dP));
            float sepLimit = DepthSeparationLimit * sepFar * ((relSep < 0.0) ? lerp(1.0, 0.4, ForegroundBleedBlock) : 1.0);
            float sepW = 1.0 - smoothstep(sepLimit * (1.0 - softness), sepLimit, abs(relSep));

            if (sepW > 0.01)
            {
                // A thin object (a grass blade, a strand of hair) has no reliable normal: it is rebuilt from a depth that
                // changes within the object itself, so it flips with the camera. Its facing check fades out with its thickness.
                float reliab = saturate(gS.w / max(ObjectThickness * dS, 1.0e-4));
                float facingDot = dot(nS, -D);
                float facingWeight = lerp(1.0, FacingWeightOf(facingDot), FacingCheckIntensity * reliab);
                // Leaves, grass and cloth seen from behind let about a quarter of their light through (the thin-feature mark).
                if (facingDot < 0.0)
                    facingWeight = max(facingWeight, 0.25 * saturate(tex2Dlod(sThin, float4(uvS, 0, 0)).r));

                if (!haveRad)
                    radS = tex2Dlod(sRad, float4(uvS, 0, lod));
                float3 c = radS.rgb;
                if (Multibounce && MultibounceAmount > 0.0 && level >= MultibounceFromCascade - 1)
                {
#if CRCGI_SECONDARY_DIVISOR > 0
                    c += MultibounceLightMap(radS, uvS, travelRef, level);   // second cascade and up: the long-range bounce, from the map
#else
                    c += MultibounceLight(radS, uvS, dS, nS, travelRef, level);   // ... or read exactly, surface by surface
#endif
                }
                c *= facingWeight;

                if (GBView() == 8 && facingWeight > 0.01)
                {
                    hitW = ovW;                         // Off-Screen Light Only: on-screen surfaces block but give no light
                    return 2;
                }
                if (facingWeight > 0.01 && dot(c, float3(1, 1, 1)) > 1e-5)
                {
                    float falloff = HitFalloff(travelRef * reachInv, dP);
                    hitRad = c * falloff * sepW * ovW;
                    hitW = ovW;
                    return 1;
                }
                if (DarkSurfacesBlock > 0.0 && facingWeight > 0.01)
                {
                    hitW = ovW;
                    return 2;
                }
            }
        }
    }
    // Ray exit through remembered dark or enclosed places: a ray that leaves past an occluded surface counts as blocked by that share,
    // and one that leaves through an enclosed place (a corridor, the gap under a car) by half its enclosure (the enclosure is the share
    // of the GI's rays from there that found something, not of this one). Otherwise a ray leaving through a doorway that just went
    // off screen would count as open sky.
    float blockedC = 1.0 - (1.0 - darkC) * (1.0 - 0.5 * enclC);
    if (blockedC > 0.0)
    {
        hitW = blockedC;                    // remembered occlusion off screen: that share of the ray counts as blocked
        return 2;
    }
    return 0;
}


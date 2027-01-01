//! View geometry
// ----------------------------------------------------------------------------
// View-space geometry
// ----------------------------------------------------------------------------

float SliderTanHalf() { return tan(clamp(FieldOfView, 30.0, 150.0) * (RC_PI / 360.0)); }

// tan of half the field of view (x horizontal, y vertical): the slider's, or the automatic estimate when that is on.
float2 TanHalf()
{
    float t = SliderTanHalf();
    if (AutoFOV != 0)
    {
        float e = CamStateAt(0).x;
        if (e > 0.05)
            t = e;
    }
    return float2(t * BUFFER_ASPECT_RATIO, t);
}

float3 ViewPos(float2 uv, float z) { return float3((uv * 2.0 - 1.0) * TanHalf() * z, z); }
// Same as ViewPos with TanHalf() passed in, for loops that call it many times.
float3 ViewPosT(float2 uv, float z, float2 th) { return float3((uv * 2.0 - 1.0) * th * z, z); }
// pow(x, p) for x >= 0 with fast paths for the common exponents 1 and 2.
float PowN(float x, float p) { return (p == 1.0) ? x : ((p == 2.0) ? x * x : pow(x, p)); }
float2 ViewToUV(float3 p)          { return p.xy / (p.z * TanHalf()) * 0.5 + 0.5; }
float  PixelAngle()                { return 2.0 * TanHalf().y / float(BUFFER_HEIGHT); }   // view-plane units per full-res pixel
float  TexelSize(float z)          { return z * 2.0 * TanHalf().y / float(RC_HALF_H); }  // one cascade texel at depth z
// The same three with TanHalf() passed in (th), for code that has it already: the same arithmetic, without another tan() and
// automatic field of view read (the compiler does not merge those across loop iterations).
float2 ViewToUVT(float3 p, float2 th)  { return p.xy / (p.z * th) * 0.5 + 0.5; }
float  PixelAngleT(float2 th)          { return 2.0 * th.y / float(BUFFER_HEIGHT); }
float  TexelSizeT(float z, float2 th)  { return z * 2.0 * th.y / float(RC_HALF_H); }
float  TexelSizeFull(float z)      { return z * PixelAngle(); }                           // one full-res pixel at depth z

float2 OctEncode(float3 n)
{
    n = float3(n.xy, -n.z) / (abs(n.x) + abs(n.y) + abs(n.z));   // camera-facing normals land mid-square
    float2 s = float2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
    return (n.z >= 0.0) ? n.xy : (1.0 - abs(n.yx)) * s;
}

float3 OctDecode(float2 e)
{
    float3 n = float3(e, 1.0 - abs(e.x) - abs(e.y));
    float t = saturate(-n.z);
    n.xy += float2(n.x >= 0.0 ? -t : t, n.y >= 0.0 ? -t : t);
    n = normalize(n);
    return float3(n.xy, -n.z);
}

// pow for a weight in 0..1 at rc precision, with PowN's fast paths.
rc_float PowNRc(rc_float x, float p) { return (p == 1.0) ? x : ((p == 2.0) ? x * x : rc_float(pow(x, rc_float(p)))); }

// The screen pixel GeoFull texel t stands for: the pixel under the texel's centre (exact integer arithmetic, so every pass agrees).
int2 GeoSource(int2 t) { return ((2 * t + 1) * int2(BUFFER_WIDTH, BUFFER_HEIGHT)) / (2 * int2(GEO_W, GEO_H)); }

// How far the screen point P (view space, depth z) lies from the surface of GeoFull texel g at texel t, in multiples of the depth
// tolerance (below 1 = the same surface). The distance is taken from the texel's tangent plane, so a slanted floor matches its
// neighbours while a twig in front of a wall does not.
float GeoFullMiss(float4 g, int2 t, float3 P, float z)
{
    float2 su = (float2(GeoSource(t)) + 0.5) / float2(BUFFER_WIDTH, BUFFER_HEIGHT);
    float3 n = OctDecode(g.xy);
    float tol = max(2.0 * TexelSizeFull(z), 0.004 * z);
    return abs(dot(P - ViewPos(su, g.w), n)) / tol;
}

// Full-resolution normal (xyz) and thin flag (w) at screen position u of depth z. GeoFull holds 1 of every 2 pixels per axis: the
// nearest texel is used when it lies on this pixel's surface, else the best of the 4 around; a pixel that matches none of them is a
// feature narrower than the texels (a wire, a twig, a gap between leaves) and is treated as thin, facing the camera, as the
// geometry pass treats thin pixels.
float4 GeoFullAtZ(float2 u, float z)
{
    const float2 gs = float2(GEO_W, GEO_H);
    int2 t0 = clamp(int2(u * gs), int2(0, 0), int2(GEO_W - 1, GEO_H - 1));
    float4 g = tex2Dlod(sGeoFull, float4((float2(t0) + 0.5) / gs, 0, 0));
    if (z >= SkyDepthThreshold)
        return float4(OctDecode(g.xy), g.z);
    float3 P = ViewPos(u, z);
    [branch]
    if (GeoFullMiss(g, t0, P, z) > 1.0)
    {
        int2 i0 = int2(floor(u * gs - 0.5));
        float best = 1.0e9;
        float4 gb = g;
        [unroll]
        for (int k = 0; k < 4; k++)
        {
            int2 t = clamp(i0 + int2(k % 2, k / 2), int2(0, 0), int2(GEO_W - 1, GEO_H - 1));
            float4 gk = tex2Dlod(sGeoFull, float4((float2(t) + 0.5) / gs, 0, 0));
            float m = (gk.w < SkyDepthThreshold) ? GeoFullMiss(gk, t, P, z) : 1.0e9;
            if (m < best)
            {
                best = m;
                gb = gk;
            }
        }
        if (best > 1.0)
            return float4(-normalize(P), 1.0);
        g = gb;
    }
    return float4(OctDecode(g.xy), g.z);
}

float4 GeoFullAt(float2 u) { return GeoFullAtZ(u, GetLinearDepth(u)); }

// View-space normal at one full-res pixel. Axes: x right, y DOWN the screen, z away from the
// camera; camera-facing surfaces have negative z. The smaller one-sided depth difference is used per
// axis; a step steeper than the silhouette angle is an edge, and if even the smaller side is an edge
// (silhouette on both sides, a twig) the surface is assumed to face the camera on that axis.
// Normal rebuilt from depth only, by a robust plane fit over a (2R+1) x (2R+1) window of full-resolution depth taps (spacing 'stride'
// pixels). The plane z = z0 + a x + b y (x, y in pixels) is fitted by two rounds of re-weighted least squares: the first round's
// weights come from the smaller one-sided slope (the side of a depth step that still lies on the surface), the second from each tap's
// residual to that plane, so a tap on another surface (a silhouette, a twig in front of a wall) has no say. This averages out the
// quantisation and texture noise of the depth buffer.
// edge = a slope steeper than the silhouette angle was met; that axis then assumes a surface facing the camera.
// The taps of the fit: dz[(j + 2) * 5 + (i + 2)] = depth at (i, j) x stride pixels minus zc, for |i|, |j| <= R (the rest 0).
void ReconNormalTaps(float2 uv, float zc, int R, float stride, out float dz[25])
{
    float2 px = ReShade::PixelSize;
    [unroll]
    for (int j = -2; j <= 2; j++)
    {
        [unroll]
        for (int i = -2; i <= 2; i++)
        {
            dz[(j + 2) * 5 + (i + 2)] = 0.0;
            if (abs(i) <= R && abs(j) <= R && (i != 0 || j != 0))
                dz[(j + 2) * 5 + (i + 2)] = GetLinearDepth(uv + float2(float(i), float(j)) * stride * px) - zc;
        }
    }
}

// The fit itself, on taps already read (ReconNormalTaps).
float3 NormalFromPlane(float2 uv, float3 position, float w, float a, float b, out bool edge)
{
    // Projected planes are affine in 1/z. The slopes are measured per screen pixel.
    float2 halfTangent = TanHalf();
    float2 ndc = uv * 2.0 - 1.0;
    float2 gradient = float2(a * BUFFER_WIDTH, b * BUFFER_HEIGHT) * 0.5;
    float3 plane = float3(gradient / halfTangent, w - dot(gradient, ndc));
    float3 toCamera = -normalize(position);
    float3 normal = dot(plane, plane) > 1e-20 ? normalize(plane) : toCamera;
    normal *= dot(normal, toCamera) < 0.0 ? -1.0 : 1.0;
    float limit = sin(SilhouetteAngle * (RC_PI / 180.0));
    float blend = 1.0 - smoothstep(0.5 * limit, limit, dot(normal, toCamera));
    edge = blend > 0.0;
    return normalize(lerp(normal, toCamera, blend));
}

float3 ReconNormalFromTaps(float2 uv, float zc, float tanSil, int R, float stride, float dz[25], out bool edge)
{
    float3 pc = ViewPos(uv, zc);
    float w0 = rcp(zc);
    float tau = max(0.004 * w0, 2.0e-5 * w0 * w0);
    // Unrolled, and only the taps the fit reads: every index is a constant, so the taps stay in registers (a loop over the array
    // would index it at run time, which puts the whole array in slow local memory on some GPUs).
    [unroll]
    for (int tj = -2; tj <= 2; ++tj)
    {
        [unroll]
        for (int ti = -2; ti <= 2; ++ti)
        {
            if (abs(ti) <= R && abs(tj) <= R)
                dz[(tj + 2) * 5 + (ti + 2)] = rcp(max(zc + dz[(tj + 2) * 5 + (ti + 2)], 1e-4)) - w0;
        }
    }

    // First guess: the smaller one-sided slope per axis (depth change per pixel).
    float sxr =  dz[13] / stride;
    float sxl = -dz[11] / stride;
    float syd =  dz[17] / stride;
    float syu = -dz[7]  / stride;
    float a = (abs(sxr) < abs(sxl)) ? sxr : sxl;
    float b = (abs(syd) < abs(syu)) ? syd : syu;

    [unroll]
    for (int it = 0; it < 2; it++)
    {
        float sxx = 0.0, sxy = 0.0, syy = 0.0, sxz = 0.0, syz = 0.0, sw = 0.0;
        [unroll]
        for (int j2 = -2; j2 <= 2; j2++)
        {
            [unroll]
            for (int i2 = -2; i2 <= 2; i2++)
            {
                if (abs(i2) <= R && abs(j2) <= R && (i2 != 0 || j2 != 0))
                {
                    float2 o = float2(float(i2), float(j2)) * stride;
                    float zt = dz[(j2 + 2) * 5 + (i2 + 2)];
                    float res = zt - (a * o.x + b * o.y);
                    float w = exp(-(res * res) / (tau * tau)) / (1.0 + 0.25 * float(i2 * i2 + j2 * j2));
                    sxx += w * o.x * o.x;
                    sxy += w * o.x * o.y;
                    syy += w * o.y * o.y;
                    sxz += w * o.x * zt;
                    syz += w * o.y * zt;
                    sw += w;
                }
            }
        }
        float det = sxx * syy - sxy * sxy;
        if (det > 1.0e-3 && sw > 0.5)
        {
            a = (syy * sxz - sxy * syz) / det;
            b = (sxx * syz - sxy * sxz) / det;
        }
    }

    return NormalFromPlane(uv, pc, w0, a, b, edge);
}

float3 ReconNormalFit(float2 uv, float zc, float tanSil, int R, float stride, out bool edge)
{
    float dz[25];
    ReconNormalTaps(uv, zc, R, stride, dz);
    return ReconNormalFromTaps(uv, zc, tanSil, R, stride, dz, edge);
}

// The 3 x 3 version (one pixel apart): full-resolution users (debug views, the game-normal auto-align).
float3 ReconNormalAt(float2 uv, float zc, float tanSil, out bool edge)
{
    return ReconNormalFit(uv, zc, tanSil, 1, 1.0, edge);
}

float3 ViewNormalAtR(float2 uv, float zc, float tanSil, int R, float stride)
{
    bool edge;
    return ReconNormalFit(uv, zc, tanSil, R, stride, edge);
}

float3 ViewNormalAt(float2 uv, float zc, float tanSil) { return ViewNormalAtR(uv, zc, tanSil, 1, 1.0); }

// Smoothed Normals (Geometry Reconstruction): the rebuilt normal n at view position pc averaged with the rebuilt normals of 4
// neighbours, Normal Smoothing Radius effect texels away; Edge Stop leaves out neighbours that are off this pixel's tangent plane.
// The callers test SmoothNormals, so with it off the normal is exactly as rebuilt.
float3 SmoothRebuiltNormal(float2 uv, float3 pc, float3 n)
{
    static const float2 OFFS[4] = { float2(1, 0), float2(-1, 0), float2(0, 1), float2(0, -1) };
    float tanSil = tan(SilhouetteAngle * (RC_PI / 180.0));
    float nsr = max(floor(NormalSmoothTexels * RC_DIV + 0.5), 1.0);   // texels -> whole screen pixels
    float2 o = ReShade::PixelSize * nsr;
    float foot = max(TexelSizeFull(pc.z) * max(nsr, 1.0), 1e-6);
    float3 sum = n;
    float4 zn;
    [unroll]
    for (int t = 0; t < 4; t++)
        zn[t] = max(GetLinearDepth(uv + o * OFFS[t]), 1e-4);
    // A flat or gently curved surface: all four neighbours lie on this pixel's tangent plane (within a tenth of the footprint). The
    // slopes across the whole cross are then the average of the normals along it, from depths twice the radius apart, so steadier
    // than four more 3 x 3 fits and without their 32 depth reads.
    float4 wn = rcp(zn);                                       // inverse depth: linear across the screen on a plane
    float wc = rcp(pc.z);
    float2 bend = float2(abs(wn.x + wn.y - 2.0 * wc), abs(wn.z + wn.w - 2.0 * wc)) * 0.5 * pc.z * pc.z;
    [branch]
    if (max(bend.x, bend.y) < 0.1 * foot && max(max(zn.x, zn.y), max(zn.z, zn.w)) < SkyDepthThreshold)
    {
        float2 th = TanHalf();
        float2 g = float2(wn.x - wn.y, wn.z - wn.w) / (2.0 * nsr) * 0.5 * float2(BUFFER_WIDTH, BUFFER_HEIGHT);
        float3 wide = float3(g / th, wc - dot(g, uv * 2.0 - 1.0));
        wide = normalize(wide);
        wide = dot(wide, pc) > 0.0 ? -wide : wide;
        return normalize(n + 4.0 * wide);
    }
    [unroll]
    for (int i = 0; i < 4; i++)
    {
        float2 u = uv + o * OFFS[i];
        float z = zn[i];
        if (z < SkyDepthThreshold)                             // the sky has no surface to average
        {
            // (an if-block, not 'continue': Direct3D's compiler cannot unroll a loop whose body ends early)
            float w = 1.0;
            if (NormalSmoothEdgeStop > 0.0)
            {
                float d = dot(ViewPos(u, z) - pc, n) / foot;
                w = lerp(1.0, exp(-d * d), NormalSmoothEdgeStop);
            }
            sum += ViewNormalAt(u, z, tanSil) * w;
        }
    }
    return (dot(sum, sum) > 1e-12) ? normalize(sum) : n;
}

// ----------------------------------------------------------------------------
// The cube map of the world-space canvas. Faces +X -X +Y / -Y +Z -Z, side by side.
// ----------------------------------------------------------------------------
float2 CubeUV(float3 d)
{
    float3 a = abs(d);
    float2 q;
    float2 cell;
    if (a.z >= a.x && a.z >= a.y)
    {
        q = d.xy / a.z;
        cell = float2(d.z > 0.0 ? 1.0 : 2.0, 1.0);
    }
    else if (a.x >= a.y)
    {
        q = d.yz / a.x;
        cell = float2(d.x > 0.0 ? 0.0 : 1.0, 0.0);
    }
    else
    {
        q = d.xz / max(a.y, 1.0e-20);
        cell = (d.y > 0.0) ? float2(2.0, 0.0) : float2(0.0, 1.0);
    }
    const float edge = 0.5 / float(CUBE_FACE);
    return (cell + clamp(q * 0.5 + 0.5, edge, 1.0 - edge)) / float2(3.0, 2.0);
}

float3 CubeDirection(float2 uv)
{
    float2 p = uv * float2(3.0, 2.0);
    float2 cell = floor(p);
    float2 q = (p - cell) * 2.0 - 1.0;
    int face = int(cell.x) + 3 * int(cell.y);
    float3 d = (face == 0) ? float3(1.0, q) : ((face == 1) ? float3(-1.0, q)
             : ((face == 2) ? float3(q.x, 1.0, q.y) : ((face == 3) ? float3(q.x, -1.0, q.y)
             : ((face == 4) ? float3(q, 1.0) : float3(q, -1.0)))));
    return normalize(d);
}

float4 CamPoseAt(int i)     { return tex2Dlod(sCamPose, float4((float(i) + 0.5) / 3.0, 0.5, 0, 0)); }
float4 CamPosePrevAt(int i) { return tex2Dlod(sCamPosePrev, float4((float(i) + 0.5) / 3.0, 0.5, 0, 0)); }
float3 QuatRotate(float4 q, float3 v)   { float3 t = 2.0 * cross(q.xyz, v); return v + q.w * t + cross(q.xyz, t); }
float3 QuatUnrotate(float4 q, float3 v) { return QuatRotate(float4(-q.xyz, q.w), v); }
float4 QuatMul(float4 a, float4 b)      { return float4(a.w * b.xyz + b.w * a.xyz + cross(a.xyz, b.xyz), a.w * b.w - dot(a.xyz, b.xyz)); }

float  PackOcclusion(float2 o)   { float2 q = floor(saturate(o) * 31.0 + 0.5); return q.x * 32.0 + q.y; }
float2 UnpackOcclusion(float v)  { float h = floor(v / 32.0); return float2(h, v - 32.0 * h) / 31.0; }

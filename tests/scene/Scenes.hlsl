// Synthetic scenes for the scene harness: analytic boxes, spheres and vertical cylinders, traced per pixel.
//
// Nothing here is visible to CRCGI. The effect receives what a game gives ReShade: the finished picture (t0, 8-bit, tone mapped) and
// the depth buffer (t1). The path-traced picture (CS_Reference) is only written to disk for comparison.

struct Prim { float3 c; float kind; float3 h; float yaw; float3 albedo; float pad; float3 emission; float pad2; };   // kind 0 box, 1 sphere, 2 cylinder
StructuredBuffer<Prim> Prims : register(t0);
RWTexture2D<float4> OutColor : register(u0);
RWTexture2D<float>  OutDepth : register(u1);
RWTexture2D<float4> Accum    : register(u2);
RWTexture2D<float4> OutMotion : register(u3);

cbuffer Scene : register(b0)
{
    float3 CamPos;   uint PrimCount;
    float3 CamRight; float TanHalfFov;
    float3 CamUp;    float Aspect;
    float3 CamFwd;   uint Frame;
    float3 SunDir;   float SunPower;
    float3 SunColor; float Ambient;
    float3 SkyLow;   float Exposure;
    float3 SkyHigh;  uint Samples;
    float2 Jitter;   float2 Size;
};

static const float NEAR_Z = 0.1, FAR_Z = 100.0;      // far / near = 1000: ReShade's default far plane then linearises exactly

float3 RotY(float3 v, float a) { float s, c; sincos(a, s, c); return float3(c * v.x + s * v.z, v.y, -s * v.x + c * v.z); }

struct Hit { float t; float3 n; int id; };

Hit Trace(float3 ro, float3 rd, float tMax)
{
    Hit h; h.t = tMax; h.n = 0; h.id = -1;
    for (uint i = 0; i < PrimCount; i++)
    {
        Prim p = Prims[i];
        float3 o = RotY(ro - p.c, -p.yaw), d = RotY(rd, -p.yaw);
        if (p.kind < 0.5)
        {
            float3 inv = rcp(abs(d) < 1e-7 ? 1e-7 : d);
            float3 a = (-p.h - o) * inv, b = (p.h - o) * inv;
            float3 lo = min(a, b), hi = max(a, b);
            float n = max(lo.x, max(lo.y, lo.z)), f = min(hi.x, min(hi.y, hi.z));
            if (n < f && f > 1e-4)
            {
                float t = n > 1e-4 ? n : f;
                if (t < h.t)
                {
                    float3 q = (o + d * t) / p.h, m = abs(q);
                    float3 nn = (m.x > m.y && m.x > m.z) ? float3(sign(q.x), 0, 0) : (m.y > m.z ? float3(0, sign(q.y), 0) : float3(0, 0, sign(q.z)));
                    h.t = t; h.n = RotY(nn, p.yaw); h.id = int(i);
                }
            }
        }
        else if (p.kind < 1.5)
        {
            float b = dot(o, d), c = dot(o, o) - p.h.x * p.h.x, q = b * b - c;
            if (q > 0)
            {
                float t = -b - sqrt(q);
                if (t > 1e-4 && t < h.t) { h.t = t; h.n = normalize(ro + rd * t - p.c); h.id = int(i); }
            }
        }
        else
        {
            float a = dot(d.xz, d.xz), b = dot(o.xz, d.xz), c = dot(o.xz, o.xz) - p.h.x * p.h.x, q = b * b - a * c;
            if (q > 0 && a > 1e-9)
            {
                float t = (-b - sqrt(q)) / a;
                float y = o.y + d.y * t;
                if (t > 1e-4 && t < h.t && abs(y) < p.h.y) { h.t = t; h.n = RotY(normalize(float3(o.x + d.x * t, 0, o.z + d.z * t)), p.yaw); h.id = int(i); }
            }
        }
    }
    if (h.id >= 0 && dot(h.n, rd) > 0) h.n = -h.n;
    return h;
}

float3 Sky(float3 d) { return lerp(SkyLow, SkyHigh, saturate(d.y)); }
float3 Direct(float3 p, float3 n)
{
    float c = dot(n, SunDir);
    if (c <= 0 || SunPower <= 0) return 0;
    return Trace(p + n * 2e-3, SunDir, 200).id < 0 ? SunColor * SunPower * c : 0;
}
float3 Display(float3 c)                        // the "game's" tone curve and sRGB encoding
{
    c = 1.0 - exp(-c * Exposure);
    return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(abs(c), 1.0 / 2.4) - 0.055;
}
float3 CameraRay(float2 pixel)
{
    float2 s = (pixel / Size) * 2.0 - 1.0;
    return CamFwd + CamRight * (s.x * TanHalfFov * Aspect) - CamUp * (s.y * TanHalfFov);
}
uint Hash(uint x) { x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16; return x; }
static uint Seed;
float Rand() { Seed = Hash(Seed + 0x9e3779b9u); return float(Seed >> 8) / 16777216.0; }

[numthreads(8, 8, 1)]
void CS_Frame(uint3 id : SV_DispatchThreadID)
{
    if (any(float2(id.xy) >= Size)) return;
    float3 rd = CameraRay(float2(id.xy) + 0.5 + Jitter);
    float len = length(rd);
    Hit h = Trace(CamPos, rd / len, FAR_Z * len);
    float3 c; float raw = 0;                    // reversed depth: 0 = far plane
    if (h.id < 0) c = Sky(rd / len);
    else
    {
        Prim p = Prims[h.id];
        float3 pos = CamPos + rd / len * h.t;
        c = p.emission + p.albedo * (Direct(pos, h.n) + Ambient);
        float z = h.t / len;
        raw = 1.0 - saturate(FAR_Z / (FAR_Z - NEAR_Z) * (1.0 - NEAR_Z / z));
    }
    OutColor[id.xy] = float4(Display(c), 1);
    OutDepth[id.xy] = raw;
}

[numthreads(8, 8, 1)]
void CS_Reference(uint3 id : SV_DispatchThreadID)
{
    if (any(float2(id.xy) >= Size)) return;
    float3 rd0 = CameraRay(float2(id.xy) + 0.5);
    float len = length(rd0);
    rd0 /= len;
    Hit h0 = Trace(CamPos, rd0, FAR_Z * len);
    Seed = Hash(id.x + id.y * 8192u + Frame * 0x1f123bb5u);
    float3 sum = 0;
    if (h0.id >= 0)
        for (uint s = 0; s < Samples; s++)
        {
            float3 pos = CamPos + rd0 * h0.t, n = h0.n, thr = 1;
            for (uint b = 0; b < 4; b++)
            {
                float u = Rand(), v = Rand() * 6.2831853;
                float3 t = normalize(abs(n.y) < 0.9 ? cross(n, float3(0, 1, 0)) : cross(n, float3(1, 0, 0))), bt = cross(n, t);
                float r = sqrt(u);
                float3 d = normalize(t * (r * cos(v)) + bt * (r * sin(v)) + n * sqrt(max(1 - u, 0)));
                Hit h = Trace(pos + n * 2e-3, d, 200);
                if (h.id < 0) { sum += thr * Sky(d); break; }
                Prim p = Prims[h.id];
                pos = pos + n * 2e-3 + d * h.t; n = h.n;
                sum += thr * (p.emission + p.albedo * Direct(pos, n));
                thr *= p.albedo;
            }
        }
    Accum[id.xy] += float4(sum / Samples, 1);   // irradiance / pi arriving at the visible surface
}

[numthreads(8, 8, 1)]
void CS_Finish(uint3 id : SV_DispatchThreadID)  // the path-traced picture, shown as the game would show it
{
    if (any(float2(id.xy) >= Size)) return;
    float3 rd = CameraRay(float2(id.xy) + 0.5);
    float len = length(rd);
    Hit h = Trace(CamPos, rd / len, FAR_Z * len);
    float4 a = Accum[id.xy];
    float3 c = Sky(rd / len);
    if (h.id >= 0)
    {
        Prim p = Prims[h.id];
        c = p.emission + p.albedo * (Direct(CamPos + rd / len * h.t, h.n) + a.rgb / max(a.a, 1));
    }
    OutColor[id.xy] = float4(Display(c), 1);
    Accum[id.xy] = float4(a.rgb / max(a.a, 1), h.id >= 0 ? h.t / len / FAR_Z : 1);
}

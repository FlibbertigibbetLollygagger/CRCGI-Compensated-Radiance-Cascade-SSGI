// SceneTool's own shaders: the rasterised "game", its anti-aliasing, the path tracer, the views and the error measurement. Compiled when
// the tool starts (and cached), so the program needs no files beside it.
#pragma once

// Geometry, materials and light. The game picture and the path tracer share all of it: a difference between the two pictures is light the
// game leaves out, not another scene.
static const char *const kToolCommon = R"HLSL(
struct Tri  { float3 p0; uint mat; float3 p1; float a; float3 p2; float b; float3 n0; float c; float3 n1; float d; float3 n2; float e; };
struct Node { float3 lo; uint first; float3 hi; uint count; };          // count > 0: triangles first.., else the children first, first + 1
struct Mat  { float3 albedo; float rough; float3 emission; float grain; };
struct Lamp { float3 pos; float radius; float3 radiance; float pad; };  // a light bulb the game knows: a point light in its picture
struct Emit { uint tri; float cdf; float2 pad; };                       // every glowing triangle, for the path tracer
StructuredBuffer<Tri>  Tris  : register(t0);
StructuredBuffer<Node> Nodes : register(t1);
StructuredBuffer<Mat>  Mats  : register(t2);
StructuredBuffer<Lamp> Lamps : register(t3);
StructuredBuffer<Emit> Emits : register(t4);

cbuffer Scene : register(b0)
{
    float3 CamPos;   float TanHalf;
    float3 CamRight; float Aspect;
    float3 CamUp;    uint  Frame;
    float3 CamFwd;   uint  LampCount;
    float3 SunDir;   float SunPower;
    float3 SunColor; float Exposure;
    float3 SkyLow;   uint  EmitCount;
    float3 SkyHigh;  uint  Bounces;
    float3 AmbLow;   uint  Flags;           // 1 SSAO, 2 Burley surfaces, 4 the reference is anti-aliased
    float3 AmbHigh;  uint  Sample;
    float2 Jitter;   float2 Size;           // Size: the pixels the game renders
    float2 OutSize;  uint2 Tile;            // OutSize: the pixels of the window
    uint   View; uint Left; uint Right; float Split;
    float  Gain; float Blend; float2 Pad;
};

static const float NEAR_Z = 0.1, FAR_Z = 100.0;      // far / near = 1000: ReShade's default far plane then linearises exactly
static const float PI = 3.14159265;

uint Hash(uint x) { x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16; return x; }
float Hash3(int3 p) { return float(Hash(uint(p.x) * 73856093u ^ uint(p.y) * 19349663u ^ uint(p.z) * 83492791u) >> 8) / 16777216.0; }
float Noise(float3 p)
{
    int3 i = int3(floor(p));
    float3 f = p - floor(p);
    f = f * f * (3.0 - 2.0 * f);
    float4 x = lerp(float4(Hash3(i), Hash3(i + int3(0, 1, 0)), Hash3(i + int3(0, 0, 1)), Hash3(i + int3(0, 1, 1))),
                    float4(Hash3(i + int3(1, 0, 0)), Hash3(i + int3(1, 1, 0)), Hash3(i + int3(1, 0, 1)), Hash3(i + int3(1, 1, 1))), f.x);
    float2 y = lerp(x.xz, x.yw, f.y);
    return lerp(y.x, y.y, f.z);
}
float3 Albedo(Mat m, float3 p)
{
    if (m.grain <= 0.0)
        return m.albedo;
    return m.albedo * (1.0 + m.grain * (0.6 * Noise(p * 9.0) + 0.4 * Noise(p * 47.0) - 0.5) * 1.6);
}
float3 Sky(float3 d) { return lerp(SkyLow, SkyHigh, saturate(d.y)); }
float3 Display(float3 c)                             // the game's tone curve and sRGB encoding
{
    c = 1.0 - exp(-c * Exposure);
    return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(abs(c), 1.0 / 2.4) - 0.055;
}
float3 CameraRay(float2 uv)
{
    float2 s = uv * 2.0 - 1.0;
    return CamFwd + CamRight * (s.x * TanHalf * Aspect) - CamUp * (s.y * TanHalf);
}
// Disney's diffuse model relative to Lambert, divided so that a surface seen head-on reflects as much as with Lambert.
float Burley(float3 n, float3 l, float3 v, float rough)
{
    if ((Flags & 2u) == 0u)
        return 1.0;
    float loh = saturate(dot(l, normalize(l + v)));
    float g = 2.0 * loh * loh * rough - 0.5;
    return (1.0 + g * pow(1.0 - saturate(dot(n, l)), 5.0)) * (1.0 + g * pow(1.0 - saturate(dot(n, v)), 5.0)) / (0.9762 + 0.07937 * rough);
}

struct Hit { float t; float u; float v; uint tri; };  // tri = 0xffffffff: nothing
float Slab(Node n, float3 o, float3 inv, float tMax)
{
    float3 a = (n.lo - o) * inv, b = (n.hi - o) * inv, lo = min(a, b), hi = max(a, b);
    float t0 = max(max(lo.x, lo.y), max(lo.z, 0.0)), t1 = min(min(hi.x, hi.y), min(hi.z, tMax));
    return t0 <= t1 ? t0 : 1e30;
}
Hit Trace(float3 o, float3 d, float tMax, bool any)
{
    Hit h;
    h.t = tMax; h.u = 0; h.v = 0; h.tri = 0xffffffffu;
    float3 inv = rcp(abs(d) < 1e-8 ? (d < 0 ? -1e-8 : 1e-8) : d);
    uint stack[32];
    uint sp = 0, node = 0;
    bool done = false;
    [loop]
    while (!done)
    {
        Node n = Nodes[node];
        bool pop = true;
        if (n.count > 0u)
        {
            [loop]
            for (uint i = n.first; i < n.first + n.count; i++)
            {
                float3 p0 = Tris[i].p0, e1 = Tris[i].p1 - p0, e2 = Tris[i].p2 - p0;
                float3 q = cross(d, e2);
                float det = dot(e1, q);
                if (abs(det) > 1e-14)
                {
                    float r = 1.0 / det;
                    float3 s = o - p0, k = cross(s, e1);
                    float u = dot(s, q) * r, v = dot(d, k) * r, t = dot(e2, k) * r;
                    if (u >= 0 && v >= 0 && u + v <= 1 && t > 1e-5 && t < h.t) { h.t = t; h.u = u; h.v = v; h.tri = i; }
                }
            }
            done = any && h.tri != 0xffffffffu;
        }
        else
        {
            float a = Slab(Nodes[n.first], o, inv, h.t), b = Slab(Nodes[n.first + 1u], o, inv, h.t);
            if (min(a, b) < 1e29)
            {
                pop = false;
                node = n.first + (a <= b ? 0u : 1u);
                if (max(a, b) < 1e29 && sp < 32u)
                    stack[sp++] = n.first + (a <= b ? 1u : 0u);
            }
        }
        if (pop && !done)
        {
            if (sp == 0u) done = true;
            else node = stack[--sp];
        }
    }
    return h;
}
bool Blocked(float3 p, float3 n, float3 d, float len) { return Trace(p + n * 2e-3, d, len, true).tri != 0xffffffffu; }
float3 Sun(float3 p, float3 n, float3 v, float rough)
{
    float c = dot(n, SunDir);
    if (c <= 0 || SunPower <= 0 || Blocked(p, n, SunDir, 200))
        return 0;
    return SunColor * SunPower * c * Burley(n, SunDir, v, rough);
}
)HLSL";

// The rasterised game: G-buffer, then sun and lamps with traced shadows, sky ambient and SSAO.
static const char *const kToolRaster = R"HLSL(
Texture2D GAlbedo : register(t5);
Texture2D GNormal : register(t6);
Texture2D GEmit   : register(t7);
Texture2D<float> GDepth : register(t8);

struct V { float4 pos : SV_Position; float3 n : NORMAL; float3 p : POSITION; nointerpolation uint mat : MATERIAL; };
V VS_Scene(uint id : SV_VertexID)
{
    Tri t = Tris[id / 3u];
    uint k = id % 3u;
    V o;
    o.p = k == 0u ? t.p0 : (k == 1u ? t.p1 : t.p2);
    o.n = k == 0u ? t.n0 : (k == 1u ? t.n1 : t.n2);
    o.mat = t.mat;
    float3 d = o.p - CamPos;
    float z = dot(d, CamFwd);
    o.pos = float4(dot(d, CamRight) / (TanHalf * Aspect), dot(d, CamUp) / TanHalf, NEAR_Z * (FAR_Z - z) / (FAR_Z - NEAR_Z), z);   // reversed depth
    o.pos.xy -= Jitter * float2(2.0, -2.0) / Size * z;
    return o;
}
void PS_Scene(V i, out float4 albedo : SV_Target0, out float4 normal : SV_Target1, out float4 emit : SV_Target2)
{
    Mat m = Mats[i.mat];
    float3 n = normalize(i.n);
    if (dot(n, CamPos - i.p) < 0) n = -n;
    albedo = float4(Albedo(m, i.p), m.rough);
    normal = float4(n, 1);
    emit = float4(m.emission, 1);
}

void VS_Full(uint id : SV_VertexID, out float4 pos : SV_Position, out float2 uv : TEXCOORD)
{
    uv = float2(id == 2u ? 2.0 : 0.0, id == 1u ? 2.0 : 0.0);
    pos = float4(uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0, 1);
}
float Linear(float raw) { return NEAR_Z * FAR_Z / (raw * (FAR_Z - NEAR_Z) + NEAR_Z); }
float3 PointAt(int2 p)
{
    p = clamp(p, int2(0, 0), int2(Size) - 1);
    return CameraRay((float2(p) + 0.5 + Jitter) / Size) * Linear(GDepth.Load(int3(p, 0)));
}
float Ssao(int2 px, float3 P, float3 n, float z)
{
    const float radius = 0.5;
    float reach = min(radius / (2.0 * TanHalf * z) * Size.y, 0.12 * Size.y);
    if (reach < 1.5)
        return 1.0;
    float turn = 6.2831853 * frac(52.9829189 * frac(dot(float2(px), float2(0.06711056, 0.00583715))));
    float sum = 0.0;
    [loop]
    for (int i = 0; i < 16; i++)
    {
        float a = turn + 2.3999632 * i;
        float3 v = PointAt(px + int2(round(float2(cos(a), sin(a)) * (reach * sqrt((i + 0.5) / 16.0))))) - P;
        sum += max(dot(v, n) - 0.004 * z, 0.0) / (dot(v, v) + 0.01) * step(dot(v, v), 4.0 * radius * radius);
    }
    return saturate(1.0 - sum * radius / 8.0);
}
float4 PS_Light(float4 pos : SV_Position, float2 uv : TEXCOORD) : SV_Target
{
    int3 px = int3(pos.xy, 0);
    float raw = GDepth.Load(px);
    float3 ray = CameraRay((pos.xy + Jitter) / Size);
    if (raw <= 0)
        return float4(Display(Sky(normalize(ray))), 1);
    float z = Linear(raw);
    float4 a = GAlbedo.Load(px);
    float3 n = normalize(GNormal.Load(px).xyz), P = ray * z, p = CamPos + P, v = -normalize(ray);
    float3 light = Sun(p, n, v, a.a);
    for (uint i = 0; i < LampCount; i++)
    {
        float3 d = Lamps[i].pos - p;
        float len = length(d);
        d /= len;
        float3 e = Lamps[i].radiance * (Lamps[i].radius * Lamps[i].radius / (len * len)) * saturate(dot(n, d));
        if (max(e.r, max(e.g, e.b)) > 2e-4 && len > Lamps[i].radius * 1.05 && !Blocked(p, n, d, len - Lamps[i].radius * 1.05))
            light += e * Burley(n, d, v, a.a);
    }
    float ao = (Flags & 1u) != 0u ? Ssao(px.xy, P, n, z) : 1.0;
    light += lerp(AmbLow, AmbHigh, n.y * 0.5 + 0.5) * ao;
    return float4(Display(GEmit.Load(px).rgb + a.rgb * light), 1);
}
)HLSL";

// Temporal anti-aliasing and upscaling (what makes a game's depth buffer jitter while its picture stands still), and the views.
static const char *const kToolPost = R"HLSL(
Texture2D TexA : register(t5);
Texture2D TexB : register(t6);
Texture2D TexC : register(t7);
StructuredBuffer<float4> Traced : register(t8);
SamplerState LinearClamp : register(s0);
RWStructuredBuffer<float4> Sums : register(u0);

float4 PS_Resolve(float4 pos : SV_Position, float2 uv : TEXCOORD) : SV_Target      // TexA: this frame, TexB: the history
{
    float2 at = uv - Jitter / Size;
    float3 now = TexA.SampleLevel(LinearClamp, at, 0).rgb, sum = 0, sq = 0;
    for (int y = -1; y <= 1; y++)
        for (int x = -1; x <= 1; x++)
        {
            float3 c = TexA.SampleLevel(LinearClamp, at + float2(x, y) / Size, 0).rgb;
            sum += c; sq += c * c;
        }
    sum /= 9.0;
    float3 dev = 1.5 * sqrt(max(sq / 9.0 - sum * sum, 0.0));
    return float4(lerp(clamp(TexB.SampleLevel(LinearClamp, uv, 0).rgb, sum - dev, sum + dev), now, Blend), 1);
}
float4 PS_Copy(float4 pos : SV_Position, float2 uv : TEXCOORD) : SV_Target { return TexA.SampleLevel(LinearClamp, uv, 0); }

float3 TracedAt(uint2 p)
{
    float4 a = Traced[p.y * uint(OutSize.x) + p.x];
    return a.a > 0 ? Display(a.rgb / a.a) : 0;
}
float3 Picture(uint which, uint2 p) { return which == 0u ? TexA.Load(int3(p, 0)).rgb : (which == 1u ? TexB.Load(int3(p, 0)).rgb : TracedAt(p)); }
float4 PS_View(float4 pos : SV_Position, float2 uv : TEXCOORD) : SV_Target         // TexA: the game, TexB: with the effect, Traced: the reference
{
    uint2 p = uint2(pos.xy);
    if (View < 3u)
        return float4(Picture(View, p), 1);
    if (View == 3u)
        return abs(uv.x - Split) * OutSize.x < 1.0 ? 1.0 : float4(Picture(uv.x < Split ? Left : Right, p), 1);
    return float4(0.5 + 0.5 * Gain * (Picture(Left, p) - Picture(Right, p)), 1);
}

// Sums over 8 x 8 pixels; the program adds up the rest. Four values per block: the effect against the reference (absolute, squared,
// signed luminance, pixels), the same for the game's picture alone, and the effect's signed luminance error in the dark, middle and
// bright parts of the reference with the pixels of each (packed as sum and count pairs).
[numthreads(8, 8, 1)]
void CS_Measure(uint3 g : SV_GroupID, uint gi : SV_GroupIndex)
{
    if (gi != 0u)
        return;
    const float3 W = float3(0.2126, 0.7152, 0.0722);
    float4 a = 0, b = 0, c = 0, d = 0;
    for (uint i = 0; i < 64u; i++)
    {
        uint2 p = g.xy * 8u + uint2(i % 8u, i / 8u);
        if (any(p >= uint2(OutSize)) || Traced[p.y * uint(OutSize.x) + p.x].a <= 0)
            continue;
        float3 r = TracedAt(p), e = TexB.Load(int3(p, 0)).rgb - r, o = TexA.Load(int3(p, 0)).rgb - r;
        float l = dot(r, W), s = dot(e, W);
        a += float4(dot(abs(e), 1.0 / 3.0), dot(e, e) / 3.0, s, 1);
        b += float4(dot(abs(o), 1.0 / 3.0), dot(o, o) / 3.0, dot(o, W), 1);
        if (l < 0.25) c.xy += float2(s, 1); else if (l < 0.7) c.zw += float2(s, 1); else d.xy += float2(s, 1);
    }
    uint at = (g.y * ((uint(OutSize.x) + 7u) / 8u) + g.x) * 4u;
    Sums[at] = a; Sums[at + 1u] = b; Sums[at + 2u] = c; Sums[at + 3u] = d;
}
)HLSL";

// The path tracer: one sample per pixel of a tile. Glowing triangles are sampled directly, so small lamps converge.
static const char *const kToolPath = R"HLSL(
RWStructuredBuffer<float4> Sum : register(u0);
static uint Seed;
float Rand() { Seed = Hash(Seed + 0x9e3779b9u); return float(Seed >> 8) / 16777216.0; }

float3 Glow(float3 p, float3 n, float3 v, float rough)      // light of one random point on the glowing triangles, over pi
{
    float r = Rand();
    uint lo = 0, hi = EmitCount - 1u;
    [loop]
    while (lo < hi) { uint m = (lo + hi) / 2u; if (Emits[m].cdf < r) lo = m + 1u; else hi = m; }
    float pick = Emits[lo].cdf - (lo > 0u ? Emits[lo - 1u].cdf : 0.0);
    Tri t = Tris[Emits[lo].tri];
    float u = Rand(), w = Rand();
    if (u + w > 1.0) { u = 1.0 - u; w = 1.0 - w; }
    float3 d = t.p0 + (t.p1 - t.p0) * u + (t.p2 - t.p0) * w - p, k = cross(t.p1 - t.p0, t.p2 - t.p0);
    float len = length(d), twice = length(k);
    d /= len;
    float c = dot(n, d);
    if (c <= 0 || pick <= 0 || twice <= 0 || Blocked(p, n, d, len * 0.999 - 2e-3))
        return 0;
    return Mats[t.mat].emission * (c * abs(dot(k / twice, d)) * 0.5 * twice / (PI * len * len * pick)) * Burley(n, d, v, rough);
}

[numthreads(8, 8, 1)]
void CS_Path(uint3 id : SV_DispatchThreadID)
{
    uint2 px = id.xy + Tile;
    if (any(px >= uint2(OutSize)))
        return;
    Seed = Hash(px.x + px.y * 8192u + Hash(Sample * 0x1f123bb5u + 7u));
    float2 o = (Flags & 4u) != 0u ? float2(Rand(), Rand()) : 0.5;
    float3 d = CameraRay((float2(px) + o) / OutSize), p = CamPos, sum = 0, thr = 1;
    d = normalize(d);
    [loop]
    for (uint b = 0; b <= Bounces; b++)
    {
        Hit h = Trace(p, d, b == 0u ? FAR_Z * 2.0 : 300.0, false);
        if (h.tri == 0xffffffffu) { sum += thr * Sky(d); break; }
        Tri t = Tris[h.tri];
        Mat m = Mats[t.mat];
        p += d * h.t;
        float3 g = normalize(cross(t.p1 - t.p0, t.p2 - t.p0)), n = normalize(t.n0 * (1.0 - h.u - h.v) + t.n1 * h.u + t.n2 * h.v), v = -d;
        if (dot(g, d) > 0) g = -g;
        if (dot(n, g) < 0) n = -n;
        if (b == 0u) sum += m.emission;               // seen directly; from then on Glow samples the lamps
        float3 a = Albedo(m, p);
        float3 light = Sun(p, n, v, m.rough);
        if (EmitCount > 0u) light += Glow(p, n, v, m.rough);
        sum += thr * a * light;
        float r = Rand(), w = Rand() * 6.2831853, s = sqrt(r);
        float3 x = normalize(abs(n.y) < 0.9 ? cross(n, float3(0, 1, 0)) : cross(n, float3(1, 0, 0)));
        d = normalize(x * (s * cos(w)) + cross(n, x) * (s * sin(w)) + n * sqrt(max(1.0 - r, 0.0)));
        thr *= a * Burley(n, d, v, m.rough);
        if (dot(d, g) <= 0) break;
        p += g * 2e-3;
    }
    uint at = px.y * uint(OutSize.x) + px.x;
    Sum[at] = Sum[at] + float4(sum, 1);
}
)HLSL";

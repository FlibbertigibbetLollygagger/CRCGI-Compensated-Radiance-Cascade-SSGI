// SceneTool's scenes as triangles: the harness's five, and a garden made to be hard for a screen-space GI (grass down to one pixel and
// below, a pavilion with lattice and wires, trees in front of a lit and a shadowed wall, coloured lamps with dark places between them).
// One triangle list serves the rasterised picture and, through a bounding volume hierarchy, the shadows and the path tracer.
#pragma once
#include "SceneCommon.hpp"

struct GpuTri { float p0[3]; uint32_t mat; float p1[3], a, p2[3], b, n0[3], c, n1[3], d, n2[3], e; };
struct GpuNode { float lo[3]; uint32_t first; float hi[3]; uint32_t count; };
struct GpuMat { float albedo[3], rough, emission[3], grain; };
struct GpuLamp { float pos[3], radius, radiance[3], pad; };
struct GpuEmit { uint32_t tri; float cdf, pad[2]; };
using V3 = std::array<float, 3>;
static V3 operator+(V3 a, V3 b) { return { a[0] + b[0], a[1] + b[1], a[2] + b[2] }; }
static V3 operator-(V3 a, V3 b) { return { a[0] - b[0], a[1] - b[1], a[2] - b[2] }; }
static V3 operator*(V3 a, float s) { return { a[0] * s, a[1] * s, a[2] * s }; }
static V3 cross(V3 a, V3 b) { return { a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] }; }
static float length(V3 a) { return std::sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]); }
static V3 unit(V3 a) { const float l = length(a); return l > 0 ? a * (1 / l) : V3{ 0, 1, 0 }; }

struct Daylight { const char *name; V3 sun, sun_color; float sun_power; V3 sky_low, sky_high; float ambient, exposure, lamps; };
static const Daylight kDaylight[] = {
	{ "Noon", { 0.35f, 0.85f, -0.4f }, { 1, 0.96f, 0.9f }, 3.2f, { 0.55f, 0.65f, 0.8f }, { 0.15f, 0.3f, 0.75f }, 0.12f, 0.9f, 0.0f },
	{ "Golden hour", { -0.35f, 0.25f, -0.9f }, { 1, 0.55f, 0.25f }, 2.6f, { 0.6f, 0.36f, 0.2f }, { 0.12f, 0.17f, 0.33f }, 0.06f, 1.2f, 0.35f },
	{ "Night", { 0.3f, 0.7f, 0.4f }, { 0.5f, 0.6f, 1 }, 0.02f, { 0.02f, 0.025f, 0.05f }, { 0.005f, 0.008f, 0.02f }, 0.006f, 2.2f, 1.0f },
};

struct ToolScene
{
	std::vector<GpuTri> tris; std::vector<GpuNode> nodes; std::vector<GpuMat> mats; std::vector<GpuLamp> lamps; std::vector<GpuEmit> emits;
	V3 pos = { 0, 1.6f, 0 }; float yaw = 0, pitch = 0;
	Daylight own = {};                     // the scene's own light ("Scene's own" in the window)
	bool has_own = false;

	uint32_t mat(V3 albedo, float rough = 0.7f, float grain = 0, V3 emission = {}) { mats.push_back({ { albedo[0], albedo[1], albedo[2] }, rough, { emission[0], emission[1], emission[2] }, grain }); return uint32_t(mats.size() - 1); }
	void tri(V3 a, V3 b, V3 c, V3 na, V3 nb, V3 nc, uint32_t m) { tris.push_back({ { a[0], a[1], a[2] }, m, { b[0], b[1], b[2] }, 0, { c[0], c[1], c[2] }, 0, { na[0], na[1], na[2] }, 0, { nb[0], nb[1], nb[2] }, 0, { nc[0], nc[1], nc[2] }, 0 }); }
	void flat(V3 a, V3 b, V3 c, uint32_t m) { const V3 n = unit(cross(b - a, c - a)); tri(a, b, c, n, n, n, m); }
	void box(V3 c, V3 h, uint32_t m, float yaw_ = 0)
	{
		const float s = std::sin(yaw_), k = std::cos(yaw_);
		V3 p[8]; for (int i = 0; i < 8; ++i) { const float x = (i & 1 ? h[0] : -h[0]), y = (i & 2 ? h[1] : -h[1]), z = (i & 4 ? h[2] : -h[2]); p[i] = c + V3{ k * x + s * z, y, -s * x + k * z }; }
		static const int f[6][4] = { { 0, 1, 3, 2 }, { 5, 4, 6, 7 }, { 4, 0, 2, 6 }, { 1, 5, 7, 3 }, { 2, 3, 7, 6 }, { 4, 5, 1, 0 } };
		for (const auto &q : f) { flat(p[q[0]], p[q[1]], p[q[2]], m); flat(p[q[0]], p[q[2]], p[q[3]], m); }
	}
	void sphere(V3 c, float r, uint32_t m, int around = 32)
	{
		const int rows = around / 2;
		const auto at = [&](int i, int j) { const float a = 6.2831853f * i / around, b = 3.14159265f * j / rows; return V3{ std::sin(b) * std::cos(a), std::cos(b), std::sin(b) * std::sin(a) }; };
		for (int j = 0; j < rows; ++j)
			for (int i = 0; i < around; ++i)
			{
				const V3 a = at(i, j), b = at(i + 1, j), d = at(i, j + 1), e = at(i + 1, j + 1);
				if (j > 0) tri(c + a * r, c + b * r, c + e * r, a, b, e, m);
				if (j < rows - 1) tri(c + a * r, c + e * r, c + d * r, a, e, d, m);
			}
	}
	void cylinder(V3 c, float r, float half, uint32_t m, int around = 20)
	{
		for (int i = 0; i < around; ++i)
		{
			const float a = 6.2831853f * i / around, b = 6.2831853f * (i + 1) / around;
			const V3 na = { std::cos(a), 0, std::sin(a) }, nb = { std::cos(b), 0, std::sin(b) }, up = { 0, half, 0 };
			tri(c + na * r - up, c + nb * r - up, c + nb * r + up, na, nb, nb, m); tri(c + na * r - up, c + nb * r + up, c + na * r + up, na, nb, na, m);
			flat(c + up, c + nb * r + up, c + na * r + up, m); flat(c - up, c + na * r - up, c + nb * r - up, m);
		}
	}
	void lamp(V3 c, float r, V3 radiance) { sphere(c, r, mat({ 0.1f, 0.1f, 0.1f }, 0.5f, 0, radiance), 12); lamps.push_back({ { c[0], c[1], c[2] }, r, { radiance[0], radiance[1], radiance[2] }, 0 }); }

	// Binned surface-area heuristic. Reorders the triangles, so a leaf is a run of them.
	void build()
	{
		struct Box { V3 lo = { 1e30f, 1e30f, 1e30f }, hi = { -1e30f, -1e30f, -1e30f }; void add(V3 p) { for (int i = 0; i < 3; ++i) lo[i] = std::min(lo[i], p[i]), hi[i] = std::max(hi[i], p[i]); } void join(const Box &b) { add(b.lo); add(b.hi); }
			float area() const { const V3 d = hi - lo; return d[0] < 0 ? 0 : d[0] * d[1] + d[1] * d[2] + d[2] * d[0]; } };
		std::vector<Box> box_of(tris.size()); std::vector<uint32_t> order(tris.size());
		for (size_t i = 0; i < tris.size(); ++i) { const GpuTri &t = tris[i]; for (const float *p : { t.p0, t.p1, t.p2 }) box_of[i].add({ p[0], p[1], p[2] }); order[i] = uint32_t(i); }
		struct Job { uint32_t node, first, count, depth; };
		std::vector<Job> todo = { { 0, 0, uint32_t(tris.size()), 0 } }; nodes.assign(1, {});
		while (!todo.empty())
		{
			const Job j = todo.back(); todo.pop_back();
			Box all, mid; const auto centre = [&](uint32_t t, int k) { return 0.5f * (box_of[t].lo[k] + box_of[t].hi[k]); };
			for (uint32_t i = j.first; i < j.first + j.count; ++i) { const uint32_t t = order[i]; all.join(box_of[t]); mid.add({ centre(t, 0), centre(t, 1), centre(t, 2) }); }
			GpuNode n = { { all.lo[0], all.lo[1], all.lo[2] }, j.first, { all.hi[0], all.hi[1], all.hi[2] }, j.count };
			float best = 1.2f * all.area() * j.count; int axis = -1, cut = 0; constexpr int B = 16;
			if (j.count > 2 && j.depth < 31)          // the shader's stack holds 32
				for (int k = 0; k < 3; ++k)
				{
					const float w = mid.hi[k] - mid.lo[k]; if (w <= 1e-7f) continue;
					Box b[B]; uint32_t c[B] = {}; for (uint32_t i = j.first; i < j.first + j.count; ++i) { const int q = std::min(B - 1, int((centre(order[i], k) - mid.lo[k]) / w * B)); b[q].join(box_of[order[i]]); ++c[q]; }
					float right[B] = {}; Box r; uint32_t rc = 0; for (int q = B - 1; q > 0; --q) { if (c[q]) r.join(b[q]); rc += c[q]; right[q] = r.area() * rc; }
					Box l; uint32_t lc = 0; for (int q = 0; q < B - 1; ++q) { if (c[q]) l.join(b[q]); lc += c[q]; const float cost = all.area() + l.area() * lc + right[q + 1]; if (lc && lc < j.count && cost < best) { best = cost; axis = k; cut = q; } }
				}
			if (axis >= 0)
			{
				const float w = mid.hi[axis] - mid.lo[axis];
				const auto m = std::partition(order.begin() + j.first, order.begin() + j.first + j.count, [&](uint32_t t) { return std::min(B - 1, int((centre(t, axis) - mid.lo[axis]) / w * B)) <= cut; });
				const uint32_t c = uint32_t(m - order.begin()) - j.first, at = uint32_t(nodes.size());
				n.first = at; n.count = 0; nodes.resize(at + 2);
				todo.push_back({ at, j.first, c, j.depth + 1 }); todo.push_back({ at + 1, j.first + c, j.count - c, j.depth + 1 });
			}
			nodes[j.node] = n;
		}
		std::vector<GpuTri> sorted(tris.size()); for (size_t i = 0; i < order.size(); ++i) sorted[i] = tris[order[i]]; tris.swap(sorted);
		// Glowing triangles by power, for the path tracer.
		double sum = 0; std::vector<double> power;
		for (size_t i = 0; i < tris.size(); ++i)
		{
			const GpuTri &t = tris[i]; const float *e = mats[t.mat].emission; const float l = e[0] + e[1] + e[2]; if (l <= 0) continue;
			const V3 p = { t.p0[0], t.p0[1], t.p0[2] }; const double a = l * length(cross(V3{ t.p1[0], t.p1[1], t.p1[2] } - p, V3{ t.p2[0], t.p2[1], t.p2[2] } - p));
			emits.push_back({ uint32_t(i), 0, {} }); power.push_back(a); sum += a;
		}
		double run = 0; for (size_t i = 0; i < emits.size(); ++i) { run += power[i]; emits[i].cdf = i + 1 == emits.size() ? 1.0f : float(run / sum); }
	}
};

static ToolScene harness_scene(int id)
{
	const SceneDef s = make_scene(id); ToolScene t;
	for (const Prim &p : s.prims)
	{
		const uint32_t m = t.mat({ p.albedo[0], p.albedo[1], p.albedo[2] }, 0.7f, 0, { p.emission[0], p.emission[1], p.emission[2] });
		const V3 c = { p.c[0], p.c[1], p.c[2] };
		if (p.kind < 0.5f) t.box(c, { p.h[0], p.h[1], p.h[2] }, m, p.yaw); else if (p.kind < 1.5f) t.sphere(c, p.h[0], m); else t.cylinder(c, p.h[0], p.h[1], m);
	}
	t.pos = { s.pos[0], s.pos[1], s.pos[2] }; t.yaw = s.yaw; t.pitch = s.pitch; t.has_own = true;
	t.own = { "Scene's own", { s.sun[0], s.sun[1], s.sun[2] }, { s.sun_color[0], s.sun_color[1], s.sun_color[2] }, s.sun_power, { s.sky_low[0], s.sky_low[1], s.sky_low[2] }, { s.sky_high[0], s.sky_high[1], s.sky_high[2] }, s.ambient, s.exposure, 1.0f };
	return t;
}

static ToolScene garden_scene()
{
	ToolScene s; s.pos = { 0, 1.7f, 0 }; s.pitch = -0.05f;
	uint32_t seed = 12345; const auto rnd = [&](float a, float b) { seed = seed * 1664525u + 1013904223u; return a + (b - a) * float(seed >> 8) / 16777216.0f; };
	const uint32_t soil = s.mat({ 0.16f, 0.14f, 0.07f }, 0.95f, 0.8f), stone = s.mat({ 0.5f, 0.47f, 0.42f }, 0.8f, 0.5f), marble = s.mat({ 0.78f, 0.76f, 0.72f }, 0.25f, 0.05f),
		plaster = s.mat({ 0.72f, 0.66f, 0.55f }, 0.85f, 0.15f), white = s.mat({ 0.8f, 0.8f, 0.78f }, 0.6f, 0.05f), brick = s.mat({ 0.45f, 0.2f, 0.13f }, 0.9f, 0.7f), metal = s.mat({ 0.12f, 0.12f, 0.13f }, 0.3f),
		wood = s.mat({ 0.33f, 0.2f, 0.1f }, 0.75f, 0.5f), blue = s.mat({ 0.1f, 0.2f, 0.6f }, 0.35f), leaf = s.mat({ 0.14f, 0.4f, 0.07f }, 0.6f), autumn = s.mat({ 0.7f, 0.22f, 0.04f }, 0.6f);
	const uint32_t blade[4] = { s.mat({ 0.17f, 0.36f, 0.07f }, 0.6f), s.mat({ 0.24f, 0.42f, 0.1f }, 0.6f), s.mat({ 0.3f, 0.36f, 0.12f }, 0.7f), s.mat({ 0.45f, 0.4f, 0.2f }, 0.8f) };
	// ground, path, walls
	s.box({ 0, -0.1f, 30 }, { 45, 0.1f, 45 }, soil);
	for (int i = 0; i < 12; ++i) s.box({ rnd(-0.06f, 0.06f), 0.02f, 1.4f + i * 0.72f }, { 0.8f, 0.03f, 0.32f }, stone, rnd(-0.05f, 0.05f));
	s.box({ -11, 3, 17 }, { 1.5f, 3, 9 }, plaster); s.box({ 11, 3, 18 }, { 1.5f, 3, 9 }, white); s.box({ 0, 2.2f, 30 }, { 14, 2.2f, 0.4f }, brick);
	// pavilion
	s.box({ 0, 0.1f, 13 }, { 3.2f, 0.1f, 3.2f }, stone); s.box({ 0, 0.3f, 13 }, { 2.8f, 0.1f, 2.8f }, stone);
	for (int x = -1; x <= 1; ++x) for (int z = -1; z <= 1; ++z)
	{
		if (x == 0 && z != 1) continue;
		s.cylinder({ x * 2.4f, 1.9f, 13 + z * 2.4f }, 0.16f, 1.5f, marble); s.box({ x * 2.4f, 0.46f, 13 + z * 2.4f }, { 0.24f, 0.06f, 0.24f }, marble); s.box({ x * 2.4f, 3.36f, 13 + z * 2.4f }, { 0.24f, 0.07f, 0.24f }, marble);
	}
	s.box({ 0, 3.55f, 13 }, { 3, 0.13f, 3 }, white); s.box({ 0, 3.85f, 13 }, { 2.2f, 0.18f, 2.2f }, white); s.sphere({ 0, 4.0f, 13 }, 1.5f, blue, 40);
	for (int i = 0; i < 20; ++i) { s.box({ -2.4f, 1.9f, 10.8f + i * 0.23f }, { 0.012f, 1.45f, 0.012f }, wood); if (i < 12) s.box({ -2.4f, 0.55f + i * 0.24f, 13 }, { 0.012f, 0.012f, 2.3f }, wood); }
	s.box({ 0, 0.8f, 13.4f }, { 0.35f, 0.4f, 0.35f }, marble); s.cylinder({ 0, 1.55f, 13.4f }, 0.17f, 0.35f, marble); s.sphere({ 0, 2.05f, 13.4f }, 0.2f, marble);
	// thin things: a fence, a wire
	for (int i = 0; i < 26; ++i) s.cylinder({ 2.0f + i * 0.24f, 0.42f, 6.2f }, 0.011f, 0.42f, metal, 6);
	s.box({ 5.0f, 0.8f, 6.2f }, { 3.05f, 0.012f, 0.012f }, metal); s.box({ 5.0f, 0.3f, 6.2f }, { 3.05f, 0.012f, 0.012f }, metal); s.box({ 3.6f, 3.3f, 9.8f }, { 0.006f, 0.006f, 3.2f }, metal, -0.42f);
	// trees: the green one before the wall in shade at the golden hour, the red one before the lit wall
	const auto tree = [&](V3 c, uint32_t m) {
		s.cylinder({ c[0], c[1] * 0.4f, c[2] }, 0.14f, c[1] * 0.4f, wood, 10);
		for (int i = 0; i < 2600; ++i)
		{
			V3 d; do d = { rnd(-1, 1), rnd(-1, 1), rnd(-1, 1) }; while (length(d) > 1);
			const V3 p = c + V3{ d[0] * 1.5f, d[1] * 1.25f, d[2] * 1.5f }, a = unit({ rnd(-1, 1), rnd(-1, 1), rnd(-1, 1) }), b = unit(cross(a, { rnd(-1, 1), 1, rnd(-1, 1) }));
			s.flat(p, p + a * 0.17f + b * 0.05f, p + a * 0.17f - b * 0.05f, m);
		}
	};
	tree({ -7.3f, 3.3f, 12 }, leaf); tree({ 7.2f, 3.2f, 14.5f }, autumn);
	// grass, and grass thinner than a pixel
	const auto grass = [&](int n, float width, float lo, float hi, int parts) {
		for (int i = 0; i < n; ++i)
		{
			const float side = i & 1 ? 1.0f : -1.0f, away = rnd(0, 1); const V3 root = { side * (1.0f + 8.0f * std::pow(rnd(0, 1), 0.8f)), 0, 2.2f + 14.0f * away * away };
			if (std::fabs(root[0]) < 3.4f && root[2] > 9.5f) continue;            // the pavilion stands there
			const float turn = rnd(0, 6.2831853f), tall = rnd(lo, hi), bend = rnd(0.1f, 0.6f) * tall; const V3 w = { std::cos(turn) * width, 0, std::sin(turn) * width }, f = { -std::sin(turn) * bend, 0, std::cos(turn) * bend };
			const uint32_t m = blade[int(rnd(0, 3.99f))]; V3 l = root - w, r = root + w;
			for (int k = 1; k <= parts; ++k)
			{
				const float u = float(k) / parts; const V3 c = root + V3{ 0, tall * (u - 0.15f * u * u), 0 } + f * (u * u), l1 = c - w * (1 - u), r1 = c + w * (1 - u);
				s.flat(l, r, r1, m); if (k < parts) s.flat(l, r1, l1, m); l = l1; r = r1;
			}
		}
	};
	grass(9000, 0.011f, 0.14f, 0.34f, 3); grass(6000, 0.0025f, 0.25f, 0.6f, 2);
	// lamps the game lights with, and signs it does not
	s.lamp({ 0, 2.95f, 12.6f }, 0.12f, { 80, 48, 20 }); s.cylinder({ 0, 3.24f, 12.6f }, 0.01f, 0.18f, metal, 6);
	s.lamp({ 4.6f, 3.0f, 7.4f }, 0.14f, { 60, 33, 10 }); s.cylinder({ 4.6f, 1.42f, 7.4f }, 0.04f, 1.42f, metal, 10);
	s.lamp({ -1.15f, 0.16f, 6.2f }, 0.05f, { 6, 60, 14 }); s.lamp({ 1.15f, 0.16f, 8.4f }, 0.05f, { 10, 24, 90 });
	s.box({ -9.45f, 2.3f, 11.5f }, { 0.03f, 0.05f, 1.2f }, s.mat({ 0.1f, 0.1f, 0.1f }, 0.5f, 0, { 22, 1.2f, 9 })); s.box({ 9.45f, 1.8f, 12.0f }, { 0.03f, 1.0f, 0.05f }, s.mat({ 0.1f, 0.1f, 0.1f }, 0.5f, 0, { 0.8f, 11, 20 }));
	return s;
}

static const char *const kSceneNames[] = { "Garden pavilion", "Room (sunlit window)", "Street", "Hallway", "Night room (signs only)", "Flat ground and wall" };
static ToolScene tool_scene(int i) { ToolScene s = i == 0 ? garden_scene() : harness_scene(i - 1); s.build(); return s; }

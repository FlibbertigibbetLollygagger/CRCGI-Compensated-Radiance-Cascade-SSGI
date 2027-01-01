// What SceneHarness (command line) and SceneTool (window) share: Direct3D 11 helpers, the kernel cache, the scenes, GPU timing.
#pragma once
#include <d3d11_1.h>
#include <d3d11shader.h>
#include <d3dcompiler.h>
#include <wrl/client.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <map>
#include <mutex>
#include <filesystem>
#include <memory>
#include <set>
#include <sstream>
#include <stdexcept>
#include <thread>

#include "effect_codegen.hpp"
#include "effect_parser.hpp"
#include "effect_preprocessor.hpp"

#include "../../addon/Core/AddonTypes.hpp"
#include "../../addon/Manifest/ManifestLoader.hpp"

namespace fs = std::filesystem;
namespace fx = reshadefx::effect;
template <class T> using Com = Microsoft::WRL::ComPtr<T>;

static bool g_fail_throws = false;      // SceneTool shows the message in its window; the harness ends with it
[[noreturn]] static void fail(const std::string &what)
{
	if (g_fail_throws)
		throw std::runtime_error(what);
	std::cerr << "harness: " << what << std::endl;
	std::exit(1);
}
static void check(HRESULT hr, const char *what)
{
	if (FAILED(hr))
	{
		char b[32];
		std::snprintf(b, sizeof(b), " (0x%08lX)", static_cast<unsigned long>(hr));
		fail(std::string(what) + b);
	}
}
static std::string read_file(const fs::path &p)
{
	std::ifstream f(p, std::ios::binary);
	if (!f)
		fail("cannot read " + p.string());
	return std::string(std::istreambuf_iterator<char>(f), {});
}

static Com<ID3D11Device> g_dev;
static Com<ID3D11DeviceContext> g_ctx;

struct Tex
{
	Com<ID3D11Texture2D> res;
	Com<ID3D11ShaderResourceView> srv;
	Com<ID3D11UnorderedAccessView> uav;
	Com<ID3D11RenderTargetView> rtv;
	UINT w = 0, h = 0, levels = 1;
	DXGI_FORMAT format = DXGI_FORMAT_UNKNOWN;
	void clear() const
	{
		const float zero[4] = {};
		if (rtv) g_ctx->ClearRenderTargetView(rtv.Get(), zero);
		else if (uav) g_ctx->ClearUnorderedAccessViewFloat(uav.Get(), zero);
		if (levels > 1) g_ctx->GenerateMips(srv.Get());
	}
};
static Tex make_tex(UINT w, UINT h, DXGI_FORMAT format, UINT levels = 1, bool uav = true)
{
	Tex t;
	t.w = w; t.h = h; t.levels = levels; t.format = format;
	D3D11_TEXTURE2D_DESC d = { w, h, levels, 1, format, { 1, 0 }, D3D11_USAGE_DEFAULT, D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET, 0, 0 };
	if (uav) d.BindFlags |= D3D11_BIND_UNORDERED_ACCESS;
	if (levels > 1) d.MiscFlags = D3D11_RESOURCE_MISC_GENERATE_MIPS;
	check(g_dev->CreateTexture2D(&d, nullptr, &t.res), "texture");
	check(g_dev->CreateShaderResourceView(t.res.Get(), nullptr, &t.srv), "srv");
	D3D11_RENDER_TARGET_VIEW_DESC rd = { format, D3D11_RTV_DIMENSION_TEXTURE2D, {} };
	check(g_dev->CreateRenderTargetView(t.res.Get(), &rd, &t.rtv), "rtv");
	if (uav)
	{
		D3D11_UNORDERED_ACCESS_VIEW_DESC ud = { format, D3D11_UAV_DIMENSION_TEXTURE2D, {} };
		check(g_dev->CreateUnorderedAccessView(t.res.Get(), &ud, &t.uav), "uav");
	}
	t.clear();
	return t;
}
static DXGI_FORMAT dxgi(crcgi::TexFormat f)
{
	using T = crcgi::TexFormat;
	switch (f)
	{
	case T::r8: return DXGI_FORMAT_R8_UNORM; case T::rg8: return DXGI_FORMAT_R8G8_UNORM; case T::rgba8: return DXGI_FORMAT_R8G8B8A8_UNORM;
	case T::r16f: return DXGI_FORMAT_R16_FLOAT; case T::rg16f: return DXGI_FORMAT_R16G16_FLOAT; case T::rgba16f: return DXGI_FORMAT_R16G16B16A16_FLOAT;
	case T::r32f: return DXGI_FORMAT_R32_FLOAT; case T::rg32f: return DXGI_FORMAT_R32G32_FLOAT; case T::rgba32f: return DXGI_FORMAT_R32G32B32A32_FLOAT;
	case T::rgb10a2: return DXGI_FORMAT_R10G10B10A2_UNORM; default: fail("format");
	}
}

static float half_to_float(uint16_t h)
{
	const uint32_t s = (h & 0x8000u) << 16, e = (h >> 10) & 31, m = h & 1023;
	uint32_t v;
	if (e == 0) { const float f = m * (1.0f / 16777216.0f); return s ? -f : f; }
	v = e == 31 ? (s | 0x7F800000u | (m << 13)) : (s | ((e + 112) << 23) | (m << 13));
	float f; std::memcpy(&f, &v, 4); return f;
}
// Mip 0 as a float32 (h, w, channels) .npy file.
static std::vector<float> read_back(const Tex &t, int *channels = nullptr)
{
	D3D11_TEXTURE2D_DESC d;
	t.res->GetDesc(&d);
	d.MipLevels = 1; d.BindFlags = 0; d.MiscFlags = 0; d.Usage = D3D11_USAGE_STAGING; d.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
	Com<ID3D11Texture2D> s;
	check(g_dev->CreateTexture2D(&d, nullptr, &s), "staging");
	g_ctx->CopySubresourceRegion(s.Get(), 0, 0, 0, 0, t.res.Get(), 0, nullptr);
	D3D11_MAPPED_SUBRESOURCE m;
	check(g_ctx->Map(s.Get(), 0, D3D11_MAP_READ, 0, &m), "map");
	int ch = 4, kind = 0;                       // kind 0 float, 1 half, 2 unorm8, 3 rgb10a2
	switch (t.format)
	{
	case DXGI_FORMAT_R32_FLOAT: ch = 1; break; case DXGI_FORMAT_R32G32_FLOAT: ch = 2; break; case DXGI_FORMAT_R32G32B32A32_FLOAT: break;
	case DXGI_FORMAT_R16_FLOAT: ch = 1; kind = 1; break; case DXGI_FORMAT_R16G16_FLOAT: ch = 2; kind = 1; break; case DXGI_FORMAT_R16G16B16A16_FLOAT: kind = 1; break;
	case DXGI_FORMAT_R8_UNORM: ch = 1; kind = 2; break; case DXGI_FORMAT_R8G8_UNORM: ch = 2; kind = 2; break; case DXGI_FORMAT_R8G8B8A8_UNORM: kind = 2; break;
	default: kind = 3;
	}
	std::vector<float> out(size_t(d.Width) * d.Height * ch);
	for (UINT y = 0; y < d.Height; ++y)
	{
		const uint8_t *row = static_cast<const uint8_t *>(m.pData) + size_t(y) * m.RowPitch;
		float *o = out.data() + size_t(y) * d.Width * ch;
		for (UINT x = 0; x < d.Width; ++x)
			for (int c = 0; c < ch; ++c)
			{
				const size_t i = size_t(x) * ch + c;
				if (kind == 0) o[i] = reinterpret_cast<const float *>(row)[i];
				else if (kind == 1) o[i] = half_to_float(reinterpret_cast<const uint16_t *>(row)[i]);
				else if (kind == 2) o[i] = row[i] / 255.0f;
				else { const uint32_t v = reinterpret_cast<const uint32_t *>(row)[x]; o[i] = c == 3 ? (v >> 30) / 3.0f : ((v >> (10 * c)) & 1023) / 1023.0f; }
			}
	}
	g_ctx->Unmap(s.Get(), 0);
	if (channels) *channels = ch;
	return out;
}

static void dump(const Tex &t, const fs::path &path)
{
	D3D11_TEXTURE2D_DESC d;
	t.res->GetDesc(&d);
	int ch = 0;
	const std::vector<float> out = read_back(t, &ch);
	std::string h = "{'descr': '<f4', 'fortran_order': False, 'shape': (" + std::to_string(d.Height) + ", " + std::to_string(d.Width) + ", " + std::to_string(ch) + "), }";
	h.resize((h.size() + 11 + 63) / 64 * 64 - 11, ' ');
	h += '\n';
	std::ofstream f(path, std::ios::binary);
	const uint16_t len = static_cast<uint16_t>(h.size());
	f.write("\x93NUMPY\x01\x00", 8); f.write(reinterpret_cast<const char *>(&len), 2); f << h;
	f.write(reinterpret_cast<const char *>(out.data()), out.size() * 4);
	if (!f) fail("cannot write " + path.string());
}

// The part of a preprocessed source an entry point can reach, for the cache key: an edit then compiles only the kernels it touches.
// A top-level declaration counts as reached when one of the names it declares is used by a reached one; structs and constant buffers
// always count. (The key only: what gets compiled is the whole source.)
struct SourceParts
{
	std::vector<std::string> text; std::vector<std::vector<std::string>> declares, uses;
	explicit SourceParts(const std::string &s)
	{
		size_t begin = 0; int depth = 0, paren = 0;
		std::vector<std::string> d, u;
		const auto flush = [&](size_t end) { text.push_back(s.substr(begin, end - begin)); declares.push_back(std::move(d)); uses.push_back(std::move(u)); d.clear(); u.clear(); begin = end; };
		for (size_t i = 0; i < s.size();)
		{
			const char c = s[i];
			if (c == '#' ) { while (i < s.size() && s[i] != '\n') ++i; continue; }          // #line
			if (std::isalpha(static_cast<unsigned char>(c)) || c == '_')
			{
				size_t e = i; while (e < s.size() && (std::isalnum(static_cast<unsigned char>(s[e])) || s[e] == '_')) ++e;
				std::string w = s.substr(i, e - i); i = e;
				if (depth == 0 && paren == 0) { if (w == "struct" || w == "cbuffer" || w == "typedef") w = "*"; d.push_back(w); }
				u.push_back(std::move(w)); continue;
			}
			if (c == '(' || c == '[') ++paren; else if (c == ')' || c == ']') --paren; else if (c == '{') ++depth;
			else if (c == '}') { if (--depth == 0 && (i + 1 >= s.size() || s.find_first_not_of(" \t\r\n", i + 1) == std::string::npos || s[s.find_first_not_of(" \t\r\n", i + 1)] != ';')) { flush(++i); continue; } }
			else if (c == ';' && depth == 0) { flush(++i); continue; }
			++i;
		}
		flush(s.size());
	}
	uint64_t key(const std::string &entry) const
	{
		static const std::set<std::string> common = { "static", "const", "void", "bool", "int", "uint", "float", "float2", "float3", "float4", "int2", "int3", "uint2", "uint3", "groupshared", "register", "numthreads",
			"Texture2D", "RWTexture2D", "SamplerState", "float3x3", "min16float", "min16float2", "min16float3", "min16float4", "bool2", "bool3", "bool4", "int4", "uint4", "float2x2", "inline", "precise" };
		std::multimap<std::string, size_t> where;
		std::vector<size_t> todo; std::vector<bool> in(text.size());
		const auto add = [&](size_t i) { if (!in[i]) { in[i] = true; todo.push_back(i); } };
		for (size_t i = 0; i < text.size(); ++i) for (const std::string &d : declares[i]) { if (d == "*") add(i); else if (!common.count(d)) where.emplace(d, i); if (d == entry) add(i); }
		while (!todo.empty()) { const size_t i = todo.back(); todo.pop_back(); for (const std::string &u : uses[i]) { const auto [a, b] = where.equal_range(u); for (auto it = a; it != b; ++it) add(it->second); } }
		uint64_t k = crcgi::fnv1a64_str(entry);
		for (size_t i = 0; i < text.size(); ++i) if (in[i]) { std::string t; std::stringstream ss(text[i]); std::string l; while (std::getline(ss, l)) { const size_t f = l.find_first_not_of(" \t\r"); if (f != std::string::npos && l[f] != '#') t += l.substr(f) + "\n"; } k = crcgi::fnv1a64_str(t, k); }
		return k;
	}
};
static const SourceParts &source_parts(const std::string &source, const std::vector<std::pair<std::string, std::string>> &defines)
{
	static std::mutex lock; static std::map<uint64_t, std::unique_ptr<SourceParts>> known;
	uint64_t key = crcgi::fnv1a64_str(source); for (const auto &[n, v] : defines) key = crcgi::fnv1a64_str(n + "=" + v + ";", key);
	const std::lock_guard<std::mutex> hold(lock);
	auto &parts = known[key];
	if (!parts)
	{
		std::vector<D3D_SHADER_MACRO> m; for (const auto &[n, v] : defines) m.push_back({ n.c_str(), v.c_str() }); m.push_back({ nullptr, nullptr });
		Com<ID3DBlob> out, err;
		if (FAILED(D3DPreprocess(source.data(), source.size(), "kernel", m.data(), nullptr, &out, &err))) fail(err ? std::string(static_cast<const char *>(err->GetBufferPointer()), err->GetBufferSize()) : "preprocess");
		parts = std::make_unique<SourceParts>(std::string(static_cast<const char *>(out->GetBufferPointer()), out->GetBufferSize()));
	}
	return *parts;
}

static std::vector<char> compile_cached(const std::string &source, const std::string &entry, const std::string &profile,
	const std::vector<std::pair<std::string, std::string>> &defines, const fs::path &cache)
{
	const uint64_t key = crcgi::fnv1a64_str(profile, source_parts(source, defines).key(entry));
	const fs::path file = cache / (entry + "_" + crcgi::hex64(key) + ".cso");
	if (fs::exists(file)) { const std::string s = read_file(file); return { s.begin(), s.end() }; }
	std::vector<D3D_SHADER_MACRO> m;
	for (const auto &[n, v] : defines) m.push_back({ n.c_str(), v.c_str() });
	m.push_back({ nullptr, nullptr });
	const auto t0 = std::chrono::steady_clock::now();
	Com<ID3DBlob> code, err;
	if (FAILED(D3DCompile(source.data(), source.size(), "kernel", m.data(), nullptr, entry.c_str(), profile.c_str(), D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &code, &err)))
		fail(entry + ": " + (err ? std::string(static_cast<const char *>(err->GetBufferPointer()), err->GetBufferSize()) : "no message"));
	const double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
	if (seconds > 5.0) std::printf("compiled %s in %.0f s\n", entry.c_str(), seconds);
	const char *p = static_cast<const char *>(code->GetBufferPointer());
	std::ofstream(file, std::ios::binary).write(p, code->GetBufferSize());
	return { p, p + code->GetBufferSize() };
}

static fs::path path8(const std::string &s) { return fs::path(std::u8string(s.begin(), s.end())); }     // text here is UTF-8
static fs::path exe_dir()
{
	wchar_t p[1024] = {};
	GetModuleFileNameW(nullptr, p, 1023);
	return fs::path(p).parent_path();
}
// Scenes.hlsl: beside the program, in the folder above (tests/scene/compiled), or where it was built from.
static fs::path scenes_file()
{
	for (const fs::path &p : { exe_dir(), exe_dir().parent_path() })
		if (fs::exists(p / "Scenes.hlsl")) return p / "Scenes.hlsl";
	return fs::path(__FILE__).parent_path() / "Scenes.hlsl";
}

// ---- scenes -------------------------------------------------------------------------------------------------------------------------
struct Prim { float c[3], kind, h[3], yaw, albedo[3], pad, emission[3], pad2; };
struct SceneCB
{
	float pos[3]; uint32_t count; float right[3]; float tan_half; float up[3]; float aspect; float fwd[3]; uint32_t frame;
	float sun_dir[3]; float sun_power; float sun_color[3]; float ambient; float sky_low[3]; float exposure; float sky_high[3]; uint32_t samples;
	float jitter[2]; float size[2];
};
struct SceneDef
{
	std::vector<Prim> prims;
	float pos[3] = { 0, 1.6f, 0 }, yaw = 0, pitch = 0;
	float sun[3] = { 0.4f, 0.8f, -0.3f }, sun_power = 0, ambient = 0.02f, exposure = 1.0f;
	float sun_color[3] = { 1, 0.95f, 0.85f }, sky_low[3] = {}, sky_high[3] = {};
	void add(float kind, std::array<float, 3> c, std::array<float, 3> h, std::array<float, 3> a, float yaw_ = 0, std::array<float, 3> e = {})
	{
		prims.push_back({ { c[0], c[1], c[2] }, kind, { h[0], h[1], h[2] }, yaw_, { a[0], a[1], a[2] }, 0, { e[0], e[1], e[2] }, 0 });
	}
	void sky(float k) { const float l[3] = { 0.55f, 0.65f, 0.8f }, h[3] = { 0.15f, 0.3f, 0.75f }; for (int i = 0; i < 3; ++i) sky_low[i] = l[i] * k, sky_high[i] = h[i] * k; }
};
static SceneDef make_scene(int id)
{
	SceneDef s;
	const std::array<float, 3> white = { 0.75f, 0.75f, 0.72f }, red = { 0.7f, 0.08f, 0.05f }, green = { 0.1f, 0.5f, 0.1f }, grey = { 0.4f, 0.4f, 0.4f }, wood = { 0.45f, 0.28f, 0.14f };
	switch (id)
	{
	case 0:     // room: coloured walls, a sunlit patch through a window opening on the left, boxes and a ball
		s.add(0, { 0, -0.1f, 4 }, { 3, 0.1f, 4.5f }, wood); s.add(0, { 0, 3.1f, 4 }, { 3, 0.1f, 4.5f }, white);
		s.add(0, { 0, 1.5f, 8.1f }, { 3, 1.6f, 0.1f }, white); s.add(0, { 3.1f, 1.5f, 4 }, { 0.1f, 1.6f, 4.5f }, green);
		s.add(0, { -3.1f, 1.5f, 1.75f }, { 0.1f, 1.6f, 2.25f }, red); s.add(0, { -3.1f, 1.5f, 7.25f }, { 0.1f, 1.6f, 1.25f }, red);
		s.add(0, { -3.1f, 0.35f, 5 }, { 0.1f, 0.45f, 1 }, red); s.add(0, { -3.1f, 2.85f, 5 }, { 0.1f, 0.25f, 1 }, red);
		s.add(0, { 0, 1.5f, -0.6f }, { 3, 1.6f, 0.1f }, white);
		s.add(0, { 1.2f, 0.6f, 5.8f }, { 0.5f, 0.6f, 0.5f }, white, 0.4f); s.add(0, { -1.4f, 0.35f, 6.4f }, { 0.35f, 0.35f, 0.35f }, { 0.2f, 0.3f, 0.7f }, -0.3f);
		s.add(1, { 0.1f, 0.4f, 5.2f }, { 0.4f, 0, 0 }, white); s.add(2, { 2.2f, 1.0f, 6.9f }, { 0.03f, 1.0f, 0.03f }, grey);
		s.pos[2] = 0.2f; s.sun[0] = -0.75f; s.sun[1] = 0.5f; s.sun[2] = -0.1f; s.sun_power = 6; s.sky(1.0f); s.ambient = 0.06f; s.exposure = 1.3f;
		break;
	case 1:     // street: ground, sky, an overhang, pillars, walls, thin poles and a fence
		s.add(0, { 0, -0.1f, 40 }, { 60, 0.1f, 60 }, grey); s.add(0, { -7, 3, 18 }, { 2, 3, 14 }, { 0.6f, 0.35f, 0.25f }); s.add(0, { 8, 4, 24 }, { 2, 4, 12 }, white);
		s.add(0, { -3.2f, 3.2f, 14 }, { 1.9f, 0.15f, 6 }, white);
		for (int i = 0; i < 4; ++i) s.add(0, { -1.6f, 1.55f, 9.0f + i * 3.3f }, { 0.15f, 1.5f, 0.15f }, white);
		s.add(0, { 2.6f, 0.5f, 9 }, { 0.6f, 0.5f, 0.6f }, { 0.75f, 0.1f, 0.08f }, 0.5f); s.add(1, { 0.8f, 0.6f, 11 }, { 0.6f, 0, 0 }, { 0.8f, 0.7f, 0.2f });
		for (int i = 0; i < 9; ++i) s.add(2, { 3.4f + i * 0.28f, 0.6f, 14 }, { 0.025f, 0.6f, 0.025f }, { 0.15f, 0.15f, 0.15f });
		s.add(0, { 4.6f, 1.15f, 14 }, { 1.4f, 0.025f, 0.02f }, { 0.15f, 0.15f, 0.15f }); s.add(0, { 0, 5, 70 }, { 40, 5, 2 }, { 0.3f, 0.45f, 0.25f });
		s.sun[0] = 0.55f; s.sun[1] = 0.75f; s.sun[2] = -0.35f; s.sun_power = 3; s.sky(1.0f); s.ambient = 0.12f; s.exposure = 0.9f;
		break;
	case 2:     // hallway: a long corridor open to the sky at the far end, lit doorway halfway
		s.add(0, { 0, -0.1f, 12 }, { 1.6f, 0.1f, 14 }, { 0.5f, 0.45f, 0.4f }); s.add(0, { 0, 2.8f, 12 }, { 1.6f, 0.1f, 13 }, white);
		s.add(0, { 1.7f, 1.35f, 12 }, { 0.1f, 1.45f, 13 }, white); s.add(0, { -1.7f, 1.35f, 4.5f }, { 0.1f, 1.45f, 5.5f }, white); s.add(0, { -1.7f, 1.35f, 18.5f }, { 0.1f, 1.45f, 6.5f }, { 0.3f, 0.4f, 0.65f });
		s.add(0, { 0, -0.12f, 60 }, { 40, 0.1f, 35 }, green); s.add(0, { 1.1f, 0.45f, 6 }, { 0.4f, 0.45f, 0.4f }, wood, 0.3f); s.add(0, { 0, 1.35f, -1.1f }, { 1.7f, 1.45f, 0.1f }, white);
		s.sun[0] = -0.8f; s.sun[1] = 0.55f; s.sun[2] = 0.1f; s.sun_power = 5; s.sky(1.2f); s.ambient = 0.03f;
		break;
	case 3:     // night room: three coloured emitters, no sun or sky
		s.add(0, { 0, -0.1f, 5 }, { 5, 0.1f, 6 }, grey); s.add(0, { 0, 2, 10 }, { 5, 2.1f, 0.1f }, white); s.add(0, { 5, 2, 5 }, { 0.1f, 2.1f, 6 }, white); s.add(0, { -5, 2, 5 }, { 0.1f, 2.1f, 6 }, white);
		s.add(0, { 0, 4.1f, 5 }, { 5, 0.1f, 6 }, white); s.add(0, { 0, 2, -1 }, { 5, 2.1f, 0.1f }, white);
		s.add(0, { -2.5f, 1.8f, 9.85f }, { 0.8f, 0.12f, 0.05f }, { 0.1f, 0.1f, 0.1f }, 0, { 12, 1.0f, 2.0f }); s.add(0, { 2.6f, 1.2f, 9.85f }, { 0.12f, 0.9f, 0.05f }, { 0.1f, 0.1f, 0.1f }, 0, { 0.6f, 5, 12 });
		s.add(1, { 0.3f, 0.35f, 6 }, { 0.18f, 0, 0 }, { 0.1f, 0.1f, 0.1f }, 0, { 14, 8, 3 });
		s.add(0, { 1.3f, 0.7f, 6.8f }, { 0.4f, 0.7f, 0.4f }, white, 0.5f); s.add(0, { -1.5f, 0.5f, 7.2f }, { 0.5f, 0.5f, 0.5f }, white, 0.2f);
		s.ambient = 0.03f; s.exposure = 1.0f; s.pos[2] = 0;
		break;
	case 4:     // flat: ground and one wall in full sun, nothing to occlude (early-out and false-darkening check)
		s.add(0, { 0, -0.1f, 40 }, { 60, 0.1f, 60 }, white); s.add(0, { 0, 4, 30 }, { 30, 4, 1 }, grey);
		s.sun[0] = 0.3f; s.sun[1] = 0.8f; s.sun[2] = -0.5f; s.sun_power = 3; s.sky(1.0f); s.ambient = 0.12f; s.exposure = 0.9f;
		break;
	default: fail("unknown scene");
	}
	const float l = std::sqrt(s.sun[0] * s.sun[0] + s.sun[1] * s.sun[1] + s.sun[2] * s.sun[2]);
	for (float &v : s.sun) v /= l;
	return s;
}

struct Timer
{
	struct Frame { Com<ID3D11Query> disjoint; std::vector<std::pair<std::string, Com<ID3D11Query>>> marks; };
	std::vector<Frame> frames;
	void begin() { frames.emplace_back(); D3D11_QUERY_DESC d = { D3D11_QUERY_TIMESTAMP_DISJOINT, 0 }; g_dev->CreateQuery(&d, &frames.back().disjoint); g_ctx->Begin(frames.back().disjoint.Get()); mark(""); }
	void mark(const std::string &n) { D3D11_QUERY_DESC d = { D3D11_QUERY_TIMESTAMP, 0 }; Com<ID3D11Query> q; g_dev->CreateQuery(&d, &q); g_ctx->End(q.Get()); frames.back().marks.emplace_back(n, q); }
	void end() { g_ctx->End(frames.back().disjoint.Get()); }
	std::vector<std::pair<std::string, double>> medians()
	{
		std::vector<std::string> order; std::map<std::string, std::vector<double>> ms;
		for (Frame &f : frames)
		{
			D3D11_QUERY_DATA_TIMESTAMP_DISJOINT dj;
			while (g_ctx->GetData(f.disjoint.Get(), &dj, sizeof(dj), 0) == S_FALSE) std::this_thread::yield();
			if (dj.Disjoint) continue;
			std::vector<UINT64> t(f.marks.size());
			for (size_t i = 0; i < t.size(); ++i) while (g_ctx->GetData(f.marks[i].second.Get(), &t[i], 8, 0) == S_FALSE) std::this_thread::yield();
			std::map<std::string, double> sum;
			for (size_t i = 1; i < t.size(); ++i) { if (!ms.count(f.marks[i].first)) { ms[f.marks[i].first]; order.push_back(f.marks[i].first); } sum[f.marks[i].first] += double(t[i] - t[i - 1]) / dj.Frequency * 1000.0; }
			for (auto &[n, v] : sum) ms[n].push_back(v);
			ms["TOTAL"].push_back(double(t.back() - t.front()) / dj.Frequency * 1000.0);
		}
		order.push_back("TOTAL");
		std::vector<std::pair<std::string, double>> r;
		for (const std::string &n : order) { auto &v = ms[n]; if (v.empty()) continue; std::sort(v.begin(), v.end()); r.emplace_back(n, v[v.size() / 2]); }
		return r;
	}
};

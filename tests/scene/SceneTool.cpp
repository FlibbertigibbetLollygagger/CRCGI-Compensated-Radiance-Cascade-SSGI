// SceneTool: a small "game" to calibrate a shader against a path-traced picture of the same scene, by eye and by number.
//
// Start it, pick a scene, a time of day and an effect. The window shows the rasterised game, the game with the effect, the path-traced
// reference, two of them side by side, or their difference, with the error against the reference in figures. Effects come from the
// folder 'Shaders' beside the program and from any folder added in the window; every ReShade .fx file works (see FxRuntime.hpp).
// ReShade itself can be installed on it like on any Direct3D 11 game: the scene is drawn into a real depth buffer. F1 hides the panel.
//
//   SceneTool --smoke DIR [--size WxH] [--frames N] [--spp N] [--effect PART]   renders every scene and effect once without the panel,
//   writes the pictures and smoke.txt into DIR and ends (exit code 1 if anything failed).
#include "FxRuntime.hpp"
#include "ToolScenes.hpp"
#include "ToolShaders.hpp"

#include <dxgi1_3.h>
#include <shellapi.h>

#include <imgui.h>
#include <backends/imgui_impl_dx11.h>
#include <backends/imgui_impl_win32.h>

IMGUI_IMPL_API LRESULT ImGui_ImplWin32_WndProcHandler(HWND, UINT, WPARAM, LPARAM);

struct SceneConstants
{
	V3 pos; float tan_half; V3 right; float aspect; V3 up; uint32_t frame; V3 fwd; uint32_t lamps; V3 sun; float sun_power; V3 sun_color; float exposure;
	V3 sky_low; uint32_t emits; V3 sky_high; uint32_t bounces; V3 amb_low; uint32_t flags; V3 amb_high; uint32_t sample;
	float jitter[2], size[2], out_size[2]; uint32_t tile[2]; uint32_t view, left, right_view; float split; float gain, blend, pad[2];
};
static_assert(sizeof(SceneConstants) == 16 * 14);

struct Buffer { Com<ID3D11Buffer> res; Com<ID3D11ShaderResourceView> srv; Com<ID3D11UnorderedAccessView> uav; };
static Buffer make_buffer(const void *data, UINT stride, UINT count, bool uav = false)
{
	Buffer b; D3D11_BUFFER_DESC d = { stride * std::max(count, 1u), D3D11_USAGE_DEFAULT, UINT(D3D11_BIND_SHADER_RESOURCE | (uav ? D3D11_BIND_UNORDERED_ACCESS : 0)), 0, D3D11_RESOURCE_MISC_BUFFER_STRUCTURED, stride };
	const D3D11_SUBRESOURCE_DATA i = { data, 0, 0 };
	check(g_dev->CreateBuffer(&d, data && count ? &i : nullptr, &b.res), "buffer"); check(g_dev->CreateShaderResourceView(b.res.Get(), nullptr, &b.srv), "buffer view");
	if (uav) check(g_dev->CreateUnorderedAccessView(b.res.Get(), nullptr, &b.uav), "buffer view");
	return b;
}

// GPU time of the effect, read some frames later so that nothing waits.
struct GpuClock
{
	struct Slot { Com<ID3D11Query> disjoint, a, b; bool used = false; } slot[6]; int at = 0; float ms = 0;
	void begin() { Slot &s = slot[at]; if (!s.a) { D3D11_QUERY_DESC d = { D3D11_QUERY_TIMESTAMP_DISJOINT, 0 }; g_dev->CreateQuery(&d, &s.disjoint); d.Query = D3D11_QUERY_TIMESTAMP; g_dev->CreateQuery(&d, &s.a); g_dev->CreateQuery(&d, &s.b); }
		D3D11_QUERY_DATA_TIMESTAMP_DISJOINT dj; UINT64 t0, t1;
		if (s.used && g_ctx->GetData(s.disjoint.Get(), &dj, sizeof(dj), 0) == S_OK && !dj.Disjoint && g_ctx->GetData(s.a.Get(), &t0, 8, 0) == S_OK && g_ctx->GetData(s.b.Get(), &t1, 8, 0) == S_OK)
		{ const float now = float(double(t1 - t0) / dj.Frequency * 1000.0); ms = ms == 0 ? now : ms + 0.1f * (now - ms); }
		g_ctx->Begin(s.disjoint.Get()); g_ctx->End(s.a.Get()); }
	void end() { Slot &s = slot[at]; g_ctx->End(s.b.Get()); g_ctx->End(s.disjoint.Get()); s.used = true; at = (at + 1) % 6; }
};

struct Errors { bool valid = false; double mean = 0, rms = 0, bias = 0, game_mean = 0, game_rms = 0, game_bias = 0, dark = 0, middle = 0, bright = 0; };

struct Tool
{
	// what the panel sets
	int scene = 0, daylight = 0, view = 1, left = 1, right = 2, aa = 0, spp = 256, bounces = 4;
	float fov = 60, exposure = 1, lamp_scale = 1, ambient = 1, split = 0.5f, gain = 4, render_scale = 1;
	bool ssao = true, burley = false, tracing = true, vsync = true, panel = true;
	std::string effect_name; std::vector<std::string> folders;

	HWND window = nullptr; Com<IDXGISwapChain1> swap; Com<ID3D11RenderTargetView> back; UINT w = 0, h = 0, rw = 0, rh = 0;
	ToolScene world; Daylight day = {}; Buffer tris, nodes, mats, lamps, emits; Com<ID3D11Buffer> indices, constants; int loaded_scene = -1; std::string uploaded;
	Com<ID3D11VertexShader> vs_scene, vs_full; Com<ID3D11PixelShader> ps_scene, ps_light, ps_resolve, ps_copy, ps_view; Com<ID3D11ComputeShader> cs_path, cs_measure;
	Com<ID3D11SamplerState> linear; Com<ID3D11RasterizerState> raster; Com<ID3D11DepthStencilState> depth_on, depth_off; std::vector<char> scene_vs;
	Tex albedo, normal, glow, lit, game, history[2]; Com<ID3D11Texture2D> depth; Com<ID3D11DepthStencilView> dsv; Com<ID3D11ShaderResourceView> depth_srv;
	Buffer traced, sums; Com<ID3D11Buffer> sums_read; int measure_wait = 0;
	SceneConstants c = {};
	uint32_t frame = 0, still = 0, sample = 0; size_t tile = 0; float tiles_per_frame = 1, frame_ms = 16.7f; std::string traced_for;
	std::unique_ptr<Effect> effect; std::unique_ptr<FxBuild> building; std::future<void> job; bool again = false; Preset carry; bool have_carry = false;
	std::map<std::string, std::string> defines; std::string effect_error, message; std::vector<fs::path> files; GpuClock clock; Errors errors;
	fs::path cache = fs::temp_directory_path() / "crcgi_scene_cache";

	// ---- setup
	template <class T> static Com<T> shader(const std::string &src, const char *entry, const char *profile, const fs::path &cache, std::vector<char> *keep = nullptr)
	{
		const std::vector<char> b = compile_cached(src, entry, profile, {}, cache); Com<T> s;
		if constexpr (std::is_same_v<T, ID3D11VertexShader>) check(g_dev->CreateVertexShader(b.data(), b.size(), nullptr, &s), entry);
		else if constexpr (std::is_same_v<T, ID3D11PixelShader>) check(g_dev->CreatePixelShader(b.data(), b.size(), nullptr, &s), entry);
		else check(g_dev->CreateComputeShader(b.data(), b.size(), nullptr, &s), entry);
		if (keep) *keep = b;
		return s;
	}
	void create_shaders()
	{
		fs::create_directories(cache);
		const std::string r = std::string(kToolCommon) + kToolRaster, p = std::string(kToolCommon) + kToolPost, t = std::string(kToolCommon) + kToolPath;
		vs_scene = shader<ID3D11VertexShader>(r, "VS_Scene", "vs_5_0", cache); vs_full = shader<ID3D11VertexShader>(r, "VS_Full", "vs_5_0", cache);
		ps_scene = shader<ID3D11PixelShader>(r, "PS_Scene", "ps_5_0", cache); ps_light = shader<ID3D11PixelShader>(r, "PS_Light", "ps_5_0", cache);
		ps_resolve = shader<ID3D11PixelShader>(p, "PS_Resolve", "ps_5_0", cache); ps_copy = shader<ID3D11PixelShader>(p, "PS_Copy", "ps_5_0", cache); ps_view = shader<ID3D11PixelShader>(p, "PS_View", "ps_5_0", cache);
		cs_measure = shader<ID3D11ComputeShader>(p, "CS_Measure", "cs_5_0", cache); cs_path = shader<ID3D11ComputeShader>(t, "CS_Path", "cs_5_0", cache);
		linear = Effect::make_sampler(D3D11_FILTER_MIN_MAG_LINEAR_MIP_POINT, D3D11_TEXTURE_ADDRESS_CLAMP, D3D11_TEXTURE_ADDRESS_CLAMP, D3D11_TEXTURE_ADDRESS_CLAMP, 0, 0, 0);
		D3D11_RASTERIZER_DESC rd = { D3D11_FILL_SOLID, D3D11_CULL_NONE }; rd.DepthClipEnable = TRUE; check(g_dev->CreateRasterizerState(&rd, &raster), "raster state");
		D3D11_DEPTH_STENCIL_DESC dd = { TRUE, D3D11_DEPTH_WRITE_MASK_ALL, D3D11_COMPARISON_GREATER }; check(g_dev->CreateDepthStencilState(&dd, &depth_on), "depth state");
		dd = {}; dd.DepthFunc = D3D11_COMPARISON_ALWAYS; check(g_dev->CreateDepthStencilState(&dd, &depth_off), "depth state");
		constants = Effect::cbuffer(sizeof(SceneConstants));
	}
	void create_targets()
	{
		rw = std::max(16u, UINT(std::lround(w * render_scale))); rh = std::max(16u, UINT(std::lround(h * render_scale)));
		albedo = make_tex(rw, rh, DXGI_FORMAT_R8G8B8A8_UNORM, 1, false); normal = make_tex(rw, rh, DXGI_FORMAT_R16G16B16A16_FLOAT, 1, false); glow = make_tex(rw, rh, DXGI_FORMAT_R16G16B16A16_FLOAT, 1, false);
		lit = make_tex(rw, rh, DXGI_FORMAT_R8G8B8A8_UNORM, 1, false); game = make_tex(w, h, DXGI_FORMAT_R8G8B8A8_UNORM, 1, false);
		for (Tex &t : history) t = make_tex(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, 1, false);
		D3D11_TEXTURE2D_DESC d = { rw, rh, 1, 1, DXGI_FORMAT_R32_TYPELESS, { 1, 0 }, D3D11_USAGE_DEFAULT, D3D11_BIND_DEPTH_STENCIL | D3D11_BIND_SHADER_RESOURCE, 0, 0 };
		depth.Reset(); dsv.Reset(); depth_srv.Reset(); check(g_dev->CreateTexture2D(&d, nullptr, &depth), "depth buffer");
		D3D11_DEPTH_STENCIL_VIEW_DESC dv = { DXGI_FORMAT_D32_FLOAT, D3D11_DSV_DIMENSION_TEXTURE2D }; check(g_dev->CreateDepthStencilView(depth.Get(), &dv, &dsv), "depth view");
		D3D11_SHADER_RESOURCE_VIEW_DESC sv = { DXGI_FORMAT_R32_FLOAT, D3D11_SRV_DIMENSION_TEXTURE2D }; sv.Texture2D = { 0, 1 }; check(g_dev->CreateShaderResourceView(depth.Get(), &sv, &depth_srv), "depth view");
		traced = make_buffer(nullptr, 16, w * h, true); const UINT blocks = (w + 7) / 8 * ((h + 7) / 8) * 4; sums = make_buffer(nullptr, 16, blocks, true);
		D3D11_BUFFER_DESC bd = { blocks * 16, D3D11_USAGE_STAGING, 0, D3D11_CPU_ACCESS_READ, 0, 0 }; sums_read.Reset(); check(g_dev->CreateBuffer(&bd, nullptr, &sums_read), "readback");
		traced_for.clear(); still = 0; measure_wait = 0; errors = {};
	}
	void resize(UINT nw, UINT nh)
	{
		if (!nw || !nh || (nw == w && nh == h)) return;
		w = nw; h = nh; back.Reset(); g_ctx->ClearState();
		if (swap) { check(swap->ResizeBuffers(0, w, h, DXGI_FORMAT_UNKNOWN, 0), "resize"); Com<ID3D11Texture2D> t; check(swap->GetBuffer(0, IID_PPV_ARGS(&t)), "back buffer"); check(g_dev->CreateRenderTargetView(t.Get(), nullptr, &back), "back buffer"); }
		create_targets(); load_effect(true);
	}

	// ---- scene
	void load_scene()
	{
		if (loaded_scene != scene)
		{
			world = tool_scene(scene); loaded_scene = scene; uploaded.clear(); if (effect) effect->restart(); still = 0;
			tris = make_buffer(world.tris.data(), sizeof(GpuTri), UINT(world.tris.size())); nodes = make_buffer(world.nodes.data(), sizeof(GpuNode), UINT(world.nodes.size()));
			emits = make_buffer(world.emits.data(), sizeof(GpuEmit), UINT(world.emits.size()));
			std::vector<uint32_t> idx(world.tris.size() * 3); for (size_t i = 0; i < idx.size(); ++i) idx[i] = uint32_t(i);
			D3D11_BUFFER_DESC d = { UINT(idx.size() * 4), D3D11_USAGE_IMMUTABLE, D3D11_BIND_INDEX_BUFFER, 0, 0, 0 }; const D3D11_SUBRESOURCE_DATA i = { idx.data(), 0, 0 }; indices.Reset(); check(g_dev->CreateBuffer(&d, &i, &indices), "indices");
			if (!world.has_own && daylight == 3) daylight = 0;
		}
		day = daylight == 3 ? world.own : kDaylight[daylight]; day.sun = unit(day.sun);
		const float k = day.lamps * lamp_scale;
		if (const std::string key = std::to_string(k); key != uploaded)
		{
			uploaded = key; std::vector<GpuMat> m = world.mats; for (GpuMat &x : m) for (float &e : x.emission) e *= k;
			std::vector<GpuLamp> l = world.lamps; for (GpuLamp &x : l) for (float &e : x.radiance) e *= k;
			mats = make_buffer(m.data(), sizeof(GpuMat), UINT(m.size())); lamps = make_buffer(l.data(), sizeof(GpuLamp), UINT(l.size()));
		}
	}
	// Everything the reference depends on: the path tracer starts again when this changes, and stops when all samples are in.
	std::string reference_key() const
	{
		char b[256]; std::snprintf(b, sizeof(b), "%d %d %u %u %d %.4f %.4f %d %d", scene, daylight, w, h, bounces, fov, lamp_scale, burley, aa != 0 || render_scale != 1); return b;
	}
	static float halton(uint32_t i, uint32_t b) { float f = 1, r = 0; for (; i; i /= b) { f /= b; r += f * (i % b); } return r; }
	void set_constants()
	{
		const float yaw = world.yaw, pitch = world.pitch;
		c.pos = world.pos; c.fwd = { std::sin(yaw) * std::cos(pitch), std::sin(pitch), std::cos(yaw) * std::cos(pitch) }; c.right = { std::cos(yaw), 0, -std::sin(yaw) }; c.up = cross(c.fwd, c.right);
		c.tan_half = std::tan(fov * 0.00872664626f); c.aspect = float(w) / h; c.frame = frame; c.sun = day.sun; c.sun_power = day.sun_power; c.sun_color = day.sun_color; c.exposure = day.exposure * exposure;
		c.sky_low = day.sky_low; c.sky_high = day.sky_high;
		const float lit_scale = day.lamps * lamp_scale; c.lamps = lit_scale > 0 ? uint32_t(world.lamps.size()) : 0; c.emits = lit_scale > 0 ? uint32_t(world.emits.size()) : 0;
		// The game's ambient: a flat share of the sky's colour (grey indoors, where a scene has no sky).
		const auto lum = [](V3 v) { return 0.2126f * v[0] + 0.7152f * v[1] + 0.0722f * v[2]; }; const float sky = 0.5f * (lum(day.sky_low) + lum(day.sky_high)), a = day.ambient * ambient;
		c.amb_low = sky > 1e-5f ? day.sky_low * (0.7f * a / sky) : V3{ a, a, a }; c.amb_high = sky > 1e-5f ? (day.sky_low + day.sky_high) * (0.5f * a / sky) : V3{ a, a, a };
		c.bounces = uint32_t(bounces); c.flags = (ssao ? 1u : 0u) | (burley ? 2u : 0u) | (aa != 0 || render_scale != 1 ? 4u : 0u); c.sample = sample;
		c.jitter[0] = c.jitter[1] = 0; if (aa != 0) { c.jitter[0] = halton(frame % 8 + 1, 2) - 0.5f; c.jitter[1] = halton(frame % 8 + 1, 3) - 0.5f; }
		c.size[0] = float(rw); c.size[1] = float(rh); c.out_size[0] = float(w); c.out_size[1] = float(h);
		c.view = uint32_t(view); c.left = uint32_t(left); c.right_view = uint32_t(right); c.split = split; c.gain = gain; c.blend = 1.0f / std::min(still + 1u, 12u);
		upload();
	}
	void upload()
	{
		g_ctx->UpdateSubresource(constants.Get(), 0, nullptr, &c, 0, 0); ID3D11Buffer *cb = constants.Get();
		g_ctx->VSSetConstantBuffers(0, 1, &cb); g_ctx->PSSetConstantBuffers(0, 1, &cb); g_ctx->CSSetConstantBuffers(0, 1, &cb);
	}
	void bind(std::initializer_list<ID3D11ShaderResourceView *> extra)
	{
		ID3D11ShaderResourceView *s[9] = { tris.srv.Get(), nodes.srv.Get(), mats.srv.Get(), lamps.srv.Get(), emits.srv.Get() }; int n = 5; for (ID3D11ShaderResourceView *x : extra) s[n++] = x;
		g_ctx->VSSetShaderResources(0, 9, s); g_ctx->PSSetShaderResources(0, 9, s); g_ctx->CSSetShaderResources(0, 9, s); ID3D11SamplerState *l = linear.Get(); g_ctx->PSSetSamplers(0, 1, &l);
	}
	void unbind() { ID3D11ShaderResourceView *s[9] = {}; g_ctx->OMSetRenderTargets(0, nullptr, nullptr); g_ctx->VSSetShaderResources(0, 9, s); g_ctx->PSSetShaderResources(0, 9, s); g_ctx->CSSetShaderResources(0, 9, s); }
	void full(ID3D11PixelShader *ps, ID3D11RenderTargetView *rt, UINT tw, UINT th, std::initializer_list<ID3D11ShaderResourceView *> in)
	{
		unbind(); g_ctx->OMSetRenderTargets(1, &rt, nullptr); bind(in); const D3D11_VIEWPORT vp = { 0, 0, float(tw), float(th), 0, 1 }; g_ctx->RSSetViewports(1, &vp); g_ctx->RSSetState(raster.Get());
		g_ctx->OMSetDepthStencilState(depth_off.Get(), 0); g_ctx->OMSetBlendState(nullptr, nullptr, 0xFFFFFFFF); g_ctx->IASetInputLayout(nullptr); g_ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
		g_ctx->VSSetShader(vs_full.Get(), nullptr, 0); g_ctx->PSSetShader(ps, nullptr, 0); g_ctx->Draw(3, 0); unbind();
	}
	void draw_game()
	{
		unbind(); const float zero[4] = {}; ID3D11RenderTargetView *rt[3] = { albedo.rtv.Get(), normal.rtv.Get(), glow.rtv.Get() }; for (ID3D11RenderTargetView *r : rt) g_ctx->ClearRenderTargetView(r, zero);
		g_ctx->ClearDepthStencilView(dsv.Get(), D3D11_CLEAR_DEPTH, 0, 0); g_ctx->OMSetRenderTargets(3, rt, dsv.Get()); bind({});
		const D3D11_VIEWPORT vp = { 0, 0, float(rw), float(rh), 0, 1 }; g_ctx->RSSetViewports(1, &vp); g_ctx->RSSetState(raster.Get()); g_ctx->OMSetDepthStencilState(depth_on.Get(), 0); g_ctx->OMSetBlendState(nullptr, nullptr, 0xFFFFFFFF);
		g_ctx->IASetInputLayout(nullptr); g_ctx->IASetIndexBuffer(indices.Get(), DXGI_FORMAT_R32_UINT, 0); g_ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
		g_ctx->VSSetShader(vs_scene.Get(), nullptr, 0); g_ctx->PSSetShader(ps_scene.Get(), nullptr, 0);
		for (UINT i = 0, n = UINT(world.tris.size()) * 3; i < n; i += 9000) g_ctx->DrawIndexed(std::min(9000u, n - i), i, 0);        // in parts, as a game draws
		full(ps_light.Get(), lit.rtv.Get(), rw, rh, { albedo.srv.Get(), normal.srv.Get(), glow.srv.Get(), depth_srv.Get() });
		if (aa == 2)
		{
			full(ps_resolve.Get(), history[0].rtv.Get(), w, h, { lit.srv.Get(), history[1].srv.Get() }); std::swap(history[0], history[1]);
			full(ps_copy.Get(), game.rtv.Get(), w, h, { history[1].srv.Get() });
		}
		else full(ps_copy.Get(), game.rtv.Get(), w, h, { lit.srv.Get() });
	}

	// ---- the reference
	bool traced_all() const { return sample >= uint32_t(spp); }
	void trace(float ms)
	{
		constexpr UINT T = 64; const UINT tx = (w + T - 1) / T, ty = (h + T - 1) / T; const size_t tiles = size_t(tx) * ty;
		if (const std::string key = reference_key(); key != traced_for) { traced_for = key; sample = 0; tile = 0; errors = {}; measure_wait = 0; const UINT zero[4] = {}; g_ctx->ClearUnorderedAccessViewUint(traced.uav.Get(), zero); }
		if (!tracing || traced_all()) return;
		// As many tiles as keep the window at about 30 frames a second. Short draws: a slow GPU must never be busy for long with one.
		tiles_per_frame = std::clamp(tiles_per_frame * (ms > 45 ? 0.6f : (ms < 30 ? 1.15f : 1.0f)), 1.0f, float(tiles * 16));
		unbind(); ID3D11UnorderedAccessView *u = traced.uav.Get(), *none = nullptr; g_ctx->CSSetUnorderedAccessViews(0, 1, &u, nullptr); bind({}); g_ctx->CSSetShader(cs_path.Get(), nullptr, 0);
		for (int i = 0; i < int(tiles_per_frame) && !traced_all(); ++i)
		{
			c.sample = sample; c.tile[0] = UINT(tile % tx) * T; c.tile[1] = UINT(tile / tx) * T; upload(); g_ctx->Dispatch(T / 8, T / 8, 1); g_ctx->Flush();
			if (++tile == tiles) { tile = 0; ++sample; }
		}
		g_ctx->CSSetUnorderedAccessViews(0, 1, &none, nullptr); unbind();
	}
	ID3D11ShaderResourceView *shaded() const { return effect ? effect->out_srv.Get() : game.srv.Get(); }
	void measure(bool now = false)
	{
		if (sample == 0) return;
		const UINT blocks = (w + 7) / 8 * ((h + 7) / 8);
		if (measure_wait == 0 || now)
		{
			unbind(); ID3D11UnorderedAccessView *u = sums.uav.Get(), *none = nullptr; g_ctx->CSSetUnorderedAccessViews(0, 1, &u, nullptr); bind({ game.srv.Get(), shaded(), nullptr, traced.srv.Get() });
			g_ctx->CSSetShader(cs_measure.Get(), nullptr, 0); g_ctx->Dispatch((w + 7) / 8, (h + 7) / 8, 1); g_ctx->CSSetUnorderedAccessViews(0, 1, &none, nullptr); unbind(); g_ctx->CopyResource(sums_read.Get(), sums.res.Get());
		}
		if (measure_wait == 4 || now)
		{
			D3D11_MAPPED_SUBRESOURCE m; if (FAILED(g_ctx->Map(sums_read.Get(), 0, D3D11_MAP_READ, 0, &m))) return;
			double s[16] = {}; const float *f = static_cast<const float *>(m.pData); for (UINT i = 0; i < blocks * 16; ++i) s[i % 16] += f[i]; g_ctx->Unmap(sums_read.Get(), 0);
			const auto per = [](double a, double n) { return n > 0 ? 100.0 * a / n : 0.0; };
			errors = { s[3] > 0, per(s[0], s[3]), s[3] > 0 ? 100.0 * std::sqrt(s[1] / s[3]) : 0, per(s[2], s[3]), per(s[4], s[7]), s[7] > 0 ? 100.0 * std::sqrt(s[5] / s[7]) : 0, per(s[6], s[7]), per(s[8], s[9]), per(s[10], s[11]), per(s[12], s[13]) };
		}
		measure_wait = (measure_wait + 1) % 15;
	}

	// ---- effects
	std::vector<fs::path> roots() const
	{
		std::vector<fs::path> r = { exe_dir() / "Shaders", exe_dir() / "reshade-shaders" / "Shaders" };
		const fs::path repo = exe_dir().parent_path().parent_path().parent_path();                    // tests/scene/compiled in the repository
		if (fs::exists(repo / "Compute Shader")) for (const char *d : { "Compute Shader", "Pixel Shaders", "Standalone Bits" }) r.push_back(repo / d);
		for (const std::string &f : folders) r.push_back(path8(f));
		return r;
	}
	void find_effects()
	{
		files.clear(); std::error_code e;
		for (const fs::path &r : roots()) for (fs::recursive_directory_iterator i(r, fs::directory_options::skip_permission_denied, e), end; !e && i != end; i.increment(e)) if (i->path().extension() == ".fx") files.push_back(i->path());
		std::sort(files.begin(), files.end()); files.erase(std::unique(files.begin(), files.end()), files.end());
	}
	static std::string utf8(const fs::path &p) { const std::u8string s = p.u8string(); return { s.begin(), s.end() }; }
	void load_effect(bool keep_settings)
	{
		if (job.valid()) { again = true; return; }              // one at a time; the newest request runs when this one is done
		if (effect_name.empty()) { effect.reset(); effect_error.clear(); return; }
		if (keep_settings && effect && utf8(effect->b->file) == effect_name && !have_carry) { for (const fx::uniform &u : effect->module().uniforms) if (!effect->is_default(u)) carry.sections[effect->b->file.filename().string()][u.name] = effect->value_text(u); have_carry = true; }
		building = std::make_unique<FxBuild>(); building->file = path8(effect_name); building->w = w; building->h = h; building->defines = defines;
		std::vector<fs::path> include = roots(); effect_error.clear();
		job = std::async(std::launch::async, [b = building.get(), include, cache = cache] { CoInitializeEx(nullptr, COINIT_MULTITHREADED); build_effect(*b, include, cache); });
	}
	void poll_effect(bool wait = false)
	{
		if (!job.valid() || (!wait && job.wait_for(std::chrono::seconds(0)) != std::future_status::ready)) return;
		job.get(); std::unique_ptr<FxBuild> b = std::move(building);
		if (again) { again = false; load_effect(true); if (wait) poll_effect(true); return; }
		if (!b->error.empty()) { effect_error = b->error; effect.reset(); return; }
		try { effect = std::make_unique<Effect>(std::move(b)); } catch (const std::exception &e) { effect_error = e.what(); effect.reset(); return; }
		if (have_carry) apply(carry); carry = {}; have_carry = false; clock.ms = 0;
	}
	void apply(const Preset &p)
	{
		const std::string name = effect->b->file.filename().string(); const auto s = p.sections.find(name);
		if (s != p.sections.end()) for (const auto &[n, v] : s->second) if (const auto u = effect->uniform.find(n); u != effect->uniform.end() && text_of(u->second->annotations, "source").empty()) effect->set_text(*u->second, v);
	}
	void open_preset(const fs::path &p)
	{
		Preset n; if (!n.load(p)) { message = "Cannot read " + utf8(p); return; }
		if (effect_name.empty()) { message = "Choose an effect first."; return; }
		defines.clear(); n.definitions(path8(effect_name).filename().string(), defines); carry = n; have_carry = true; load_effect(false); message = "Loaded " + utf8(p.filename());
	}

	// ---- a frame
	void render(float ms)
	{
		poll_effect(); load_scene(); set_constants(); draw_game();
		if (effect && effect->b->w == w && effect->b->h == h) { clock.begin(); effect->run(game.res.Get(), depth_srv.Get(), ms); clock.end(); }
		upload(); trace(ms); measure(); ++frame; ++still;
	}
	bool effect_fits() const { return !effect || (effect->b->w == w && effect->b->h == h); }
	void show(ID3D11RenderTargetView *rt) { upload(); full(ps_view.Get(), rt, w, h, { game.srv.Get(), shaded(), nullptr, traced.srv.Get() }); }

	// ---- files
	static void save_png(const Tex &t, const fs::path &p)
	{
		const std::vector<float> f = read_back(t); std::vector<uint8_t> px(size_t(t.w) * t.h * 3);
		for (size_t i = 0; i < size_t(t.w) * t.h; ++i) for (int k = 0; k < 3; ++k) px[i * 3 + k] = uint8_t(std::lround(std::clamp(f[i * 4 + 2 - k], 0.0f, 1.0f) * 255));
		Com<IWICStream> s; Com<IWICBitmapEncoder> e; Com<IWICBitmapFrameEncode> fr; WICPixelFormatGUID fmt = GUID_WICPixelFormat24bppBGR;
		check(wic()->CreateStream(&s), "png"); check(s->InitializeFromFilename(p.c_str(), GENERIC_WRITE), "png file"); check(wic()->CreateEncoder(GUID_ContainerFormatPng, nullptr, &e), "png"); check(e->Initialize(s.Get(), WICBitmapEncoderNoCache), "png");
		check(e->CreateNewFrame(&fr, nullptr), "png"); check(fr->Initialize(nullptr), "png"); check(fr->SetSize(t.w, t.h), "png"); check(fr->SetPixelFormat(&fmt), "png"); check(fr->WritePixels(t.h, t.w * 3, UINT(px.size()), px.data()), "png"); check(fr->Commit(), "png"); check(e->Commit(), "png");
	}
	void save_views(const fs::path &dir, const std::string &name)
	{
		fs::create_directories(dir); const int was = view; Tex t = make_tex(w, h, DXGI_FORMAT_R8G8B8A8_UNORM, 1, false);
		static const char *const n[] = { "game", "effect", "reference" };
		for (int i = 0; i < 3; ++i) { if ((i == 1 && !effect) || (i == 2 && sample == 0)) continue; c.view = uint32_t(i); show(t.rtv.Get()); save_png(t, dir / (name + "_" + n[i] + ".png")); }
		c.view = uint32_t(was);
	}
	// One line per press of the button: the error and every setting that differs from the effect's default, ready for a spreadsheet.
	void save_measurement()
	{
		const fs::path dir = exe_dir() / "Measurements"; fs::create_directories(dir); const fs::path csv = dir / "measurements.csv"; const bool fresh = !fs::exists(csv);
		SYSTEMTIME t; GetLocalTime(&t); char stamp[32]; std::snprintf(stamp, sizeof(stamp), "%04d%02d%02d_%02d%02d%02d", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond);
		measure(true); std::ofstream f(csv, std::ios::app);
		if (fresh) f << "time,effect,scene,daylight,width,height,fov,samples,bounces,mean_error,rms_error,brightness_error,dark,middle,bright,game_mean_error,game_rms_error,game_brightness_error,gpu_ms,settings\n";
		std::string changed; if (effect) { for (const auto &[n, v] : defines) changed += n + "=" + v + " "; for (const fx::uniform &u : effect->module().uniforms) if (text_of(u.annotations, "source").empty() && !effect->is_default(u)) changed += u.name + "=" + effect->value_text(u) + " "; }
		char b[512]; std::snprintf(b, sizeof(b), "%u,%u,%.1f,%u,%d,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.2f", w, h, fov, sample, bounces, errors.mean, errors.rms, errors.bias, errors.dark, errors.middle, errors.bright, errors.game_mean, errors.game_rms, errors.game_bias, clock.ms);
		f << stamp << "," << (effect ? effect->b->file.filename().string() : "none") << "," << kSceneNames[scene] << "," << day.name << "," << b << ",\"" << changed << "\"\n";
		save_views(dir, stamp); message = f ? "Saved to " + utf8(dir) : "Cannot write " + utf8(csv);
	}

	// ---- the panel
	static void tip(const std::string &s) { if (!s.empty() && ImGui::IsItemHovered(ImGuiHoveredFlags_DelayShort)) { ImGui::BeginTooltip(); ImGui::PushTextWrapPos(ImGui::GetFontSize() * 30); ImGui::TextUnformatted(s.c_str()); ImGui::PopTextWrapPos(); ImGui::EndTooltip(); } }
	void draw_setting(const fx::uniform &u)
	{
		if (!text_of(u.annotations, "source").empty() || number_of(u.annotations, "hidden", 0) != 0 || u.type.is_matrix() || u.type.is_array()) return;
		std::string label = text_of(u.annotations, "ui_label"); if (label.empty()) label = u.name; label += "##" + u.name;
		const std::string type = text_of(u.annotations, "ui_type"); const int n = int(std::max(1u, u.type.rows)); float v[4]; for (int i = 0; i < std::min(n, 4); ++i) v[i] = get(u, i);
		const float lo = number_of(u.annotations, "ui_min", 0), hi = number_of(u.annotations, "ui_max", 1), step = number_of(u.annotations, "ui_step", 0); bool changed = false;
		ImGui::PushItemWidth(-ImGui::GetFontSize() * 13);
		if (u.type.is_boolean()) { bool b = v[0] != 0; changed = ImGui::Checkbox(label.c_str(), &b); v[0] = b; }
		else if (type == "combo" || type == "radio" || type == "list") { std::string items = text_of(u.annotations, "ui_items"); items += std::string(2, '\0'); int i = int(v[0]); changed = ImGui::Combo(label.c_str(), &i, items.c_str()); v[0] = float(i); }
		else if (type == "color") changed = n == 4 ? ImGui::ColorEdit4(label.c_str(), v) : ImGui::ColorEdit3(label.c_str(), v);
		else if (u.type.is_floating_point()) { const char *fmt = step >= 1 ? "%.0f" : (step >= 0.1f ? "%.1f" : (step >= 0.01f || step == 0 ? "%.3f" : "%.4f")); changed = type == "slider" ? ImGui::SliderScalarN(label.c_str(), ImGuiDataType_Float, v, n, &lo, &hi, fmt) : ImGui::DragScalarN(label.c_str(), ImGuiDataType_Float, v, n, step > 0 ? step : 0.005f, hi > lo ? &lo : nullptr, hi > lo ? &hi : nullptr, fmt); }
		else { int x[4]; for (int i = 0; i < 4; ++i) x[i] = i < n ? int(v[i]) : 0; const int a = int(lo), b = int(hi); changed = type == "slider" ? ImGui::SliderScalarN(label.c_str(), ImGuiDataType_S32, x, n, &a, &b) : ImGui::DragScalarN(label.c_str(), ImGuiDataType_S32, x, n, 0.1f, b > a ? &a : nullptr, b > a ? &b : nullptr); for (int i = 0; i < std::min(n, 4); ++i) v[i] = float(x[i]); }
		ImGui::PopItemWidth();
		if (changed) for (int i = 0; i < std::min(n, 4); ++i) effect->set(u, v[i], i);
		tip(text_of(u.annotations, "ui_tooltip"));
		if (!effect->is_default(u)) { ImGui::SameLine(); if (ImGui::SmallButton(("reset##" + u.name).c_str())) std::memcpy(effect->globals.data() + u.offset, effect->defaults.data() + u.offset, u.size); }
	}
	float get(const fx::uniform &u, int c) const { return effect->get(u, uint32_t(c)); }

	void draw_panel()
	{
		ImGui::SetNextWindowPos({ 12, 12 }, ImGuiCond_FirstUseEver); ImGui::SetNextWindowSize({ ImGui::GetFontSize() * 34, float(h) - 24 }, ImGuiCond_FirstUseEver);
		if (!ImGui::Begin("Scene tool (F1 hides this)")) { ImGui::End(); return; }
		const float wide = -ImGui::GetFontSize() * 11; ImGui::PushItemWidth(wide);
		ImGui::SeparatorText("Picture");
		ImGui::Combo("Show", &view, "Game\0Game with effect\0Path traced\0Side by side\0Difference\0"); tip("Keys 1 to 5. Difference is left minus right around grey: brighter than grey = the left picture is brighter.");
		if (view >= 3) { ImGui::Combo("Left", &left, "Game\0Game with effect\0Path traced\0"); ImGui::Combo("Right", &right, "Game\0Game with effect\0Path traced\0"); if (view == 3) ImGui::SliderFloat("Split", &split, 0, 1, "%.2f"); else ImGui::SliderFloat("Amplify", &gain, 1, 20, "%.0f x"); }
		static const UINT sizes[][2] = { { 1280, 720 }, { 1600, 900 }, { 1920, 1080 }, { 2560, 1440 }, { 3440, 1440 }, { 3840, 2160 } }; char now[32]; std::snprintf(now, sizeof(now), "%u x %u", w, h);
		if (ImGui::BeginCombo("Resolution", now)) { for (const auto &s : sizes) { char t[32]; std::snprintf(t, sizeof(t), "%u x %u", s[0], s[1]); if (ImGui::Selectable(t)) { RECT r = { 0, 0, LONG(s[0]), LONG(s[1]) }; AdjustWindowRect(&r, WS_OVERLAPPEDWINDOW, FALSE); SetWindowPos(window, nullptr, 0, 0, r.right - r.left, r.bottom - r.top, SWP_NOMOVE | SWP_NOZORDER); } } ImGui::EndCombo(); }
		ImGui::Checkbox("V-Sync", &vsync); ImGui::SameLine(); ImGui::TextDisabled("%.1f ms a frame, effect %.2f ms on the GPU", frame_ms, clock.ms);

		ImGui::SeparatorText("Scene");
		if (ImGui::BeginCombo("Scene", kSceneNames[scene])) { for (int i = 0; i < int(std::size(kSceneNames)); ++i) if (ImGui::Selectable(kSceneNames[i], i == scene)) { scene = i; daylight = i == 0 ? std::min(daylight, 2) : 3; } ImGui::EndCombo(); }
		ImGui::Combo("Time of day", &daylight, world.has_own ? "Noon\0Golden hour\0Night\0Scene's own\0" : "Noon\0Golden hour\0Night\0");
		ImGui::SliderFloat("Field of view", &fov, 30, 100, "%.0f deg vertical"); ImGui::TextDisabled("Camera FOV: %.1f vertical, %.1f horizontal (degrees)", fov, 2 * std::atan(std::tan(fov * 0.00872664626f) * w / std::max(h, 1u)) * 57.2957795f);
		ImGui::SliderFloat("Exposure", &exposure, 0.25f, 4, "%.2f x", ImGuiSliderFlags_Logarithmic); ImGui::SliderFloat("Lamps", &lamp_scale, 0, 4, "%.2f x");
		ImGui::SliderFloat("Game ambient", &ambient, 0, 2, "%.2f x"); tip("The flat ambient light games add in place of real bounce light. Only the rasterised picture has it, the path-traced one never does. 0 leaves all indirect light to the effect.");
		ImGui::Checkbox("Game SSAO", &ssao); ImGui::SameLine(); ImGui::Checkbox("Burley surfaces", &burley); tip("Light the scene and the reference with Disney's diffuse model and each material's own roughness, instead of Lambert.");
		if (ImGui::Combo("Anti-aliasing", &aa, "Off\0Jitter only (no filter)\0TAA / upscaler\0")) still = 0; tip("The camera is shifted by a part of a pixel every frame, as DLSS, FSR, XeSS and TAA do. The picture is filtered over time, the depth buffer keeps shaking.");
		static const float scales[] = { 1, 0.77f, 0.67f, 0.5f }; int si = 0; for (int i = 0; i < 4; ++i) if (scales[i] == render_scale) si = i;
		if (ImGui::Combo("Render scale", &si, "100 %\0" "77 %\0" "67 %\0" "50 %\0")) { render_scale = scales[si]; create_targets(); } tip("The game renders fewer pixels than the window has, as with an upscaler; its depth buffer is that small too.");

		ImGui::SeparatorText("Path-traced reference");
		if (ImGui::SliderInt("Samples per pixel", &spp, 1, 4096, "%d", ImGuiSliderFlags_Logarithmic)) spp = std::max(spp, 1); ImGui::SliderInt("Bounces", &bounces, 0, 12);
		ImGui::ProgressBar(std::min(1.0f, float(sample) / spp), { wide, 0 }, traced_all() ? "done" : (std::to_string(sample) + " / " + std::to_string(spp)).c_str());
		if (ImGui::Button(tracing ? "Pause" : "Continue")) tracing = !tracing; ImGui::SameLine(); if (ImGui::Button("Start again")) traced_for.clear();
		if (errors.valid)
		{
			ImGui::Text("Error against it, in %% of white:");
			if (ImGui::BeginTable("errors", 4, ImGuiTableFlags_SizingStretchSame))
			{
				const auto row = [](const char *n, double a, double b, double d) { ImGui::TableNextRow(); ImGui::TableNextColumn(); ImGui::TextUnformatted(n); for (const double x : { a, b, d }) { ImGui::TableNextColumn(); ImGui::Text("%.2f", x); } };
				ImGui::TableNextRow(); for (const char *t : { "", "mean", "RMS", "brightness" }) { ImGui::TableNextColumn(); ImGui::TextDisabled("%s", t); }
				row("Game alone", errors.game_mean, errors.game_rms, errors.game_bias); if (effect) row("With effect", errors.mean, errors.rms, errors.bias); ImGui::EndTable();
			}
			if (effect) { ImGui::Text("Brightness of dark %+.2f, middle %+.2f, bright parts %+.2f", errors.dark, errors.middle, errors.bright); tip("How much too bright (+) or too dark (-) the picture with the effect is where the reference is dark (below 25 %), in between, and bright (above 70 %)."); }
		}
		if (ImGui::Button("Save measurement")) save_measurement(); tip("Writes the pictures and one line in Measurements/measurements.csv beside the program: the errors, and every setting that differs from its default.");

		ImGui::SeparatorText("Effect");
		std::string shown = effect_name.empty() ? "None" : utf8(path8(effect_name).filename());
		if (ImGui::BeginCombo("Effect file", shown.c_str())) { if (ImGui::IsWindowAppearing()) find_effects(); if (ImGui::Selectable("None")) { effect_name.clear(); load_effect(false); } for (const fs::path &p : files) { const std::string s = utf8(p); if (ImGui::Selectable((utf8(p.filename()) + "   " + utf8(p.parent_path())).c_str(), s == effect_name)) { effect_name = s; defines.clear(); carry = {}; have_carry = false; load_effect(false); } } ImGui::EndCombo(); }
		static char folder[512]; ImGui::InputTextWithHint("##folder", "Another folder with effects", folder, sizeof(folder)); ImGui::SameLine(); if (ImGui::Button("Add") && folder[0]) { if (fs::is_directory(path8(folder))) { folders.push_back(folder); folder[0] = 0; find_effects(); } else message = "No such folder."; }
		if (job.valid()) { ImGui::TextUnformatted("Compiling..."); ImGui::ProgressBar(building->total ? float(building->done) / building->total : 0.0f, { wide, 0 }); }
		if (!effect_error.empty()) { ImGui::PushStyleColor(ImGuiCol_Text, { 1, 0.45f, 0.4f, 1 }); ImGui::TextWrapped("%s", effect_error.substr(0, 4000).c_str()); ImGui::PopStyleColor(); }
		if (effect)
		{
			if (ImGui::Button("Reload")) load_effect(true); ImGui::SameLine(); if (ImGui::Button("Clear history")) effect->restart(); ImGui::SameLine(); if (ImGui::Button("All defaults")) effect->globals = effect->defaults;
			static char preset[512] = "preset.ini"; ImGui::InputText("Preset file", preset, sizeof(preset)); const fs::path file = path8(preset).is_absolute() ? path8(preset) : exe_dir() / path8(preset);
			if (ImGui::Button("Load preset")) { open_preset(file); } ImGui::SameLine(); if (ImGui::Button("Save preset")) message = Preset::save(file, *effect) ? "Saved " + utf8(file) : "Cannot write " + utf8(file); tip("ReShade's preset format: the file works in a game as it is.");
			if (effect && !job.valid())
			{
				for (size_t i = 0; i < effect->enabled.size(); ++i) { bool on = effect->enabled[i]; if (ImGui::Checkbox(effect->module().techniques[i].name.c_str(), &on)) effect->enabled[i] = on; }
				if (!effect->notes.empty() && ImGui::CollapsingHeader("Compiler notes")) ImGui::TextWrapped("%s", effect->notes.substr(0, 4000).c_str());
				if (ImGui::CollapsingHeader("Preprocessor definitions"))
				{
					for (const auto &[n, v] : effect->b->used)
					{
						static std::map<std::string, std::array<char, 64>> edit; auto &e = edit[effect_name + n]; if (!ImGui::IsAnyItemActive()) std::snprintf(e.data(), e.size(), "%s", v.c_str());
						if (ImGui::InputText(n.c_str(), e.data(), e.size(), ImGuiInputTextFlags_EnterReturnsTrue)) { defines[n] = e.data(); load_effect(true); }
					}
					ImGui::TextDisabled("Enter applies a value and compiles the effect again.");
				}
				// Settings, in the effect's order, one header per category.
				std::vector<std::string> cats; for (const fx::uniform &u : effect->module().uniforms) { const std::string k = text_of(u.annotations, "ui_category"); if (std::find(cats.begin(), cats.end(), k) == cats.end()) cats.push_back(k); }
				for (const std::string &k : cats)
				{
					if (!k.empty() && !ImGui::CollapsingHeader(k.c_str())) continue;
					for (const fx::uniform &u : effect->module().uniforms) if (text_of(u.annotations, "ui_category") == k) draw_setting(u);
				}
			}
		}
		if (!message.empty()) { ImGui::Separator(); ImGui::TextWrapped("%s", message.c_str()); }
		ImGui::PopItemWidth(); ImGui::End();
	}

	// ---- the state of the window between runs
	void load_state()
	{
		std::ifstream f(exe_dir() / "SceneTool.ini"); std::string l;
		while (std::getline(f, l)) { if (!l.empty() && l.back() == '\r') l.pop_back(); const size_t e = l.find('='); if (e == std::string::npos) continue; const std::string k = l.substr(0, e), v = l.substr(e + 1); const float x = float(std::atof(v.c_str()));
			if (k == "folder") folders.push_back(v); else if (k == "effect" && fs::exists(path8(v))) effect_name = v; else if (k == "define") { const size_t q = v.find('='); if (q != std::string::npos) defines[v.substr(0, q)] = v.substr(q + 1); }
			else if (k == "scene") scene = std::clamp(int(x), 0, int(std::size(kSceneNames)) - 1); else if (k == "daylight") daylight = std::clamp(int(x), 0, 3); else if (k == "fov") fov = std::clamp(x, 30.0f, 100.0f); else if (k == "spp") spp = std::clamp(int(x), 1, 4096); else if (k == "bounces") bounces = std::clamp(int(x), 0, 12); }
		if (scene == 0 && daylight == 3) daylight = 0;
	}
	void save_state() const
	{
		std::ofstream f(exe_dir() / "SceneTool.ini"); for (const std::string &x : folders) f << "folder=" << x << "\n"; f << "effect=" << effect_name << "\n"; for (const auto &[n, v] : defines) f << "define=" << n << "=" << v << "\n";
		f << "scene=" << scene << "\ndaylight=" << daylight << "\nfov=" << fov << "\nspp=" << spp << "\nbounces=" << bounces << "\n";
	}
};

static Tool *g_tool = nullptr;
static UINT g_want_w = 0, g_want_h = 0;
static LRESULT CALLBACK window_proc(HWND w, UINT m, WPARAM a, LPARAM b)
{
	if (g_tool && g_tool->panel && ImGui::GetCurrentContext() && ImGui_ImplWin32_WndProcHandler(w, m, a, b)) return 1;
	switch (m)
	{
	case WM_SIZE: if (a != SIZE_MINIMIZED) { g_want_w = LOWORD(b); g_want_h = HIWORD(b); } return 0;
	case WM_GETMINMAXINFO: reinterpret_cast<MINMAXINFO *>(b)->ptMaxTrackSize = { 16384, 16384 }; return 0;       // a 4K picture on a smaller screen
	case WM_KEYDOWN:
		if (a == VK_F1 && g_tool) g_tool->panel = !g_tool->panel;
		else if (a >= '1' && a <= '5' && g_tool && !(ImGui::GetCurrentContext() && ImGui::GetIO().WantTextInput)) g_tool->view = int(a - '1');
		return 0;
	case WM_DESTROY: PostQuitMessage(0); return 0;
	}
	return DefWindowProcW(w, m, a, b);
}

static void create_device()
{
	const D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
	if (FAILED(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0, &level, 1, D3D11_SDK_VERSION, &g_dev, nullptr, &g_ctx)))
		check(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr, 0, &level, 1, D3D11_SDK_VERSION, &g_dev, nullptr, &g_ctx), "Direct3D 11 device");
}

// Every scene at every time of day, then every effect on the garden at noon.
static int smoke(const fs::path &dir, UINT w, UINT h, int frames, int spp, const std::string &only)
{
	fs::create_directories(dir); std::ofstream log(dir / "smoke.txt"); int bad = 0;
	const auto step = [&](const std::string &name, const std::function<std::string()> &f) { std::string r; const auto t0 = std::chrono::steady_clock::now(); try { r = f(); } catch (const std::exception &e) { r = std::string("FAIL ") + e.what(); } if (r.rfind("FAIL", 0) == 0) ++bad;
		log << name << ": " << (r.empty() ? "ok" : r) << " (" << std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - t0).count() << " ms)" << std::endl; };
	Tool t; g_tool = &t; t.spp = spp; t.tiles_per_frame = 1e6f;
	step("shaders", [&] { create_device(); t.create_shaders(); t.w = w; t.h = h; t.create_targets(); return std::string(); });
	if (bad) return 1;
	const auto frames_of = [&](int n) { for (int i = 0; i < n; ++i) { t.tiles_per_frame = 1e6f; t.render(16.7f); } while (!t.traced_all()) { t.tiles_per_frame = 1e6f; t.trace(16.7f); } t.measure(true); };
	const auto figures = [&] { char b[160]; std::snprintf(b, sizeof(b), "ok, error mean %.2f RMS %.2f brightness %+.2f; game alone %.2f %.2f %+.2f", t.errors.mean, t.errors.rms, t.errors.bias, t.errors.game_mean, t.errors.game_rms, t.errors.game_bias); return std::string(b); };
	if (only.empty())
		for (int s = 0; s < int(std::size(kSceneNames)); ++s) for (int d = s == 0 ? 0 : 3; d < (s == 0 ? 3 : 4); ++d)
			step(std::string("scene ") + kSceneNames[s] + " " + std::to_string(d), [&] { t.scene = s; t.daylight = d; t.traced_for.clear(); frames_of(2); t.save_views(dir, "scene" + std::to_string(s) + "_" + std::to_string(d)); return figures() + ", " + std::to_string(t.world.tris.size()) + " triangles"; });
	t.scene = 0; t.daylight = 0; t.aa = 2; t.find_effects(); int n = 0;
	for (const fs::path &f : t.files)
	{
		if (!only.empty() && Tool::utf8(f).find(only) == std::string::npos) continue;
		step("effect " + Tool::utf8(f.filename()), [&] { t.effect_name = Tool::utf8(f); t.defines.clear(); t.load_effect(false); t.poll_effect(true); if (!t.effect) return "FAIL " + t.effect_error; const double s = t.effect->b->seconds; frames_of(frames); t.save_views(dir, "effect" + std::to_string(n++) + "_" + f.stem().string()); return figures() + ", compiled in " + std::to_string(int(s)) + " s"; });
	}
	// A definition change compiles again and keeps the settings; a preset survives a round trip.
	if (t.effect && !t.effect->b->used.empty())
		step("reload and preset", [&]() -> std::string {
			const fx::uniform *u = nullptr; for (const fx::uniform &x : t.effect->module().uniforms) if (text_of(x.annotations, "source").empty() && x.type.is_floating_point() && x.type.rows == 1) { u = &x; break; }
			if (!u) return ""; const std::string name = u->name; t.effect->set(*u, 0.375f); if (!Preset::save(dir / "preset.ini", *t.effect)) return "FAIL preset not written";
			t.load_effect(true); t.poll_effect(true); if (!t.effect || t.effect->get(*t.effect->uniform.at(name)) != 0.375f) return "FAIL a reload lost a setting";
			t.effect->globals = t.effect->defaults; t.open_preset(dir / "preset.ini"); t.poll_effect(true); return t.effect && t.effect->get(*t.effect->uniform.at(name)) == 0.375f ? "" : "FAIL the preset lost a setting"; });
	log << (bad ? "FAILED " + std::to_string(bad) : std::string("all ok")) << std::endl; g_tool = nullptr;
	return bad ? 1 : 0;
}

int WINAPI wWinMain(HINSTANCE inst, HINSTANCE, PWSTR, int)
{
	g_fail_throws = true; CoInitializeEx(nullptr, COINIT_MULTITHREADED);
	try
	{
		int n = 0; wchar_t **v = CommandLineToArgvW(GetCommandLineW(), &n);
		if (n > 2 && std::wstring(v[1]) == L"--smoke")
		{
			UINT w = 640, h = 360; int frames = 16, spp = 4; std::string only;
			for (int i = 3; i + 1 < n; i += 2) { const std::wstring o = v[i], x = v[i + 1]; if (o == L"--size") swscanf(x.c_str(), L"%ux%u", &w, &h); else if (o == L"--frames") frames = std::stoi(x); else if (o == L"--spp") spp = std::stoi(x); else if (o == L"--effect") only = Tool::utf8(fs::path(x)); }
			return smoke(v[2], w, h, frames, spp, only);
		}
		ImGui_ImplWin32_EnableDpiAwareness();
		WNDCLASSEXW wc = { sizeof(wc), CS_HREDRAW | CS_VREDRAW, window_proc, 0, 0, inst, LoadIconW(nullptr, reinterpret_cast<LPCWSTR>(IDI_APPLICATION)), LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_ARROW)), nullptr, nullptr, L"CrcgiSceneTool", nullptr }; RegisterClassExW(&wc);
		Tool t; g_tool = &t; t.load_state();
		RECT r = { 0, 0, 1280, 720 }; AdjustWindowRect(&r, WS_OVERLAPPEDWINDOW, FALSE);
		t.window = CreateWindowExW(0, wc.lpszClassName, L"CRCGI scene tool", WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT, r.right - r.left, r.bottom - r.top, nullptr, nullptr, inst, nullptr);
		if (!t.window) fail("window");
		create_device(); t.create_shaders();
		{
			Com<IDXGIDevice> dev; Com<IDXGIAdapter> ad; Com<IDXGIFactory2> fac; check(g_dev.As(&dev), "dxgi"); check(dev->GetAdapter(&ad), "dxgi"); check(ad->GetParent(IID_PPV_ARGS(&fac)), "dxgi");
			DXGI_SWAP_CHAIN_DESC1 d = {}; d.Format = DXGI_FORMAT_R8G8B8A8_UNORM; d.SampleDesc.Count = 1; d.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT; d.BufferCount = 2; d.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD; d.Scaling = DXGI_SCALING_STRETCH;
			check(fac->CreateSwapChainForHwnd(g_dev.Get(), t.window, &d, nullptr, nullptr, &t.swap), "swap chain");
		}
		IMGUI_CHECKVERSION(); ImGui::CreateContext(); ImGui::GetIO().IniFilename = nullptr; ImGui::StyleColorsDark(); const float dpi = ImGui_ImplWin32_GetDpiScaleForHwnd(t.window); ImGui::GetStyle().ScaleAllSizes(dpi); ImGui::GetStyle().FontScaleDpi = dpi;
		ImGui_ImplWin32_Init(t.window); ImGui_ImplDX11_Init(g_dev.Get(), g_ctx.Get());
		ShowWindow(t.window, SW_SHOWDEFAULT); { RECT cr; GetClientRect(t.window, &cr); g_want_w = cr.right; g_want_h = cr.bottom; }
		auto last = std::chrono::steady_clock::now(); bool run = true;
		while (run)
		{
			MSG m; while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) { if (m.message == WM_QUIT) run = false; TranslateMessage(&m); DispatchMessageW(&m); }
			if (!run) break;
			if (IsIconic(t.window)) { Sleep(50); continue; }
			t.resize(g_want_w, g_want_h);
			const auto now = std::chrono::steady_clock::now(); const float ms = std::chrono::duration<float, std::milli>(now - last).count(); last = now; t.frame_ms += 0.1f * (ms - t.frame_ms);
			t.render(ms); t.show(t.back.Get());
			if (t.panel)
			{
				ImGui_ImplDX11_NewFrame(); ImGui_ImplWin32_NewFrame(); ImGui::NewFrame(); t.draw_panel(); ImGui::Render();
				ID3D11RenderTargetView *rt = t.back.Get(); g_ctx->OMSetRenderTargets(1, &rt, nullptr); ImGui_ImplDX11_RenderDrawData(ImGui::GetDrawData());
			}
			check(t.swap->Present(t.vsync ? 1 : 0, 0), "the graphics device was lost");
		}
		t.save_state(); if (t.job.valid()) t.job.wait(); g_tool = nullptr;
		ImGui_ImplDX11_Shutdown(); ImGui_ImplWin32_Shutdown(); ImGui::DestroyContext();
	}
	catch (const std::exception &e) { MessageBoxA(nullptr, e.what(), "CRCGI scene tool", MB_ICONERROR); return 1; }
	return 0;
}

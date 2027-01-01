// Scene harness: runs the shipped effects on synthetic scenes with Direct3D 11, without a game or ReShade's runtime.
//
//   SceneHarness --fx FILE.fx [--manifest FILE.compute.ini] --scene N[,N..] [--camera static|pan|strafe|turnback|cut] [--frames N]
//                [--size WxH] [--set Name=Value ...] [--define NAME=VALUE ...] [--dump Texture ...] [--sequence N] [--reference SPP]
//                [--include DIR ...] [--cache DIR] [--out DIR] [--opt FLAGS] [--sweep FILE] [--built-in] [--emit]
//                [--compile-times]
//
// --compile-times: compiles the effect's passes one after the other, without the cache, as ReShade does, and prints how long each took.
// --built-in: compiles the settings into the kernels as constants, with the add-on's own code (its CPU offload).
// --sweep: every line of FILE is a set of settings ("Name=Value Name=Value ..."; the first line is the one the others are compared
// with). Runs them all in one go, writes no pictures and prints how far the last frame moved and what it cost; with --dump, also which
// of those textures moved.
//
// The effect is compiled by ReShade's own FX compiler (its source tree is linked in) and the kernels are the manifest's, built with
// the add-on's compile flags. CRCGI gets what a game gives it: an 8-bit tone-mapped picture and a depth buffer. The scene's albedo,
// normals and light never reach it; the path-traced picture is only written to disk. See Docs/tooling.md > Scene harness.
#include "SceneCommon.hpp"

struct Args
{
	fs::path fx, manifest, out = ".", cache = fs::temp_directory_path() / "crcgi_scene_cache";
	std::vector<fs::path> include;
	std::vector<int> scenes = { 0 };
	std::string camera = "static";
	int frames = 48, sequence = 1, reference = 0;
	UINT w = 1920, h = 1080, opt = 1;
	std::map<std::string, std::string> set, define;
	std::vector<std::string> dumps;
	fs::path sweep;
	bool quiet = false, built_in = false, emit = false, compile_times = false;
};

int main(int argc, char **argv)
{
	Args a;
	auto kv = [](const std::string &s) { const size_t e = s.find('='); if (e == std::string::npos) fail("expected NAME=VALUE: " + s); return std::pair(s.substr(0, e), s.substr(e + 1)); };
	for (int i = 1; i < argc; ++i)
	{
		const std::string o = argv[i];
		if (o == "--quiet") { a.quiet = true; continue; }
		if (o == "--built-in") { a.built_in = true; continue; }
		if (o == "--emit") { a.emit = true; continue; }
		if (o == "--compile-times") { a.compile_times = true; continue; }
		if (i + 1 >= argc) fail("missing value for " + o);
		const std::string v = argv[++i];
		if (o == "--fx") a.fx = v; else if (o == "--manifest") a.manifest = v; else if (o == "--out") a.out = v; else if (o == "--cache") a.cache = v;
		else if (o == "--include") a.include.push_back(v); else if (o == "--camera") a.camera = v; else if (o == "--frames") a.frames = std::stoi(v);
		else if (o == "--sequence") a.sequence = std::stoi(v); else if (o == "--reference") a.reference = std::stoi(v); else if (o == "--opt") a.opt = std::stoul(v); else if (o == "--sweep") a.sweep = v;
		else if (o == "--size") { if (std::sscanf(v.c_str(), "%ux%u", &a.w, &a.h) != 2) fail("--size WxH"); }
		else if (o == "--set") a.set.insert(kv(v)); else if (o == "--define") a.define.insert(kv(v)); else if (o == "--dump") a.dumps.push_back(v);
		else if (o == "--scene") { a.scenes.clear(); std::stringstream ss(v); std::string t; while (std::getline(ss, t, ',')) a.scenes.push_back(std::stoi(t)); }
		else fail("unknown option " + o);
	}
	fs::create_directories(a.out); fs::create_directories(a.cache);

	const D3D_FEATURE_LEVEL level = D3D_FEATURE_LEVEL_11_0;
	// The fastest adapter (a laptop's default is the integrated one).
	Com<IDXGIFactory1> factory; check(CreateDXGIFactory1(IID_PPV_ARGS(&factory)), "factory");
	Com<IDXGIAdapter1> best, ad; SIZE_T mem = 0;
	for (UINT i = 0; factory->EnumAdapters1(i, &ad) == S_OK; ++i) { DXGI_ADAPTER_DESC1 d; ad->GetDesc1(&d); if (d.DedicatedVideoMemory > mem) mem = d.DedicatedVideoMemory, best = ad; }
	check(D3D11CreateDevice(best.Get(), best ? D3D_DRIVER_TYPE_UNKNOWN : D3D_DRIVER_TYPE_WARP, nullptr, 0, &level, 1, D3D11_SDK_VERSION, &g_dev, nullptr, &g_ctx), "device");
	{ DXGI_ADAPTER_DESC1 d = {}; if (best) best->GetDesc1(&d); if (!a.quiet) std::wcout << L"adapter: " << d.Description << std::endl; }

	// ---- the effect, through ReShade's FX compiler
	const std::string source_dir = a.fx.parent_path().string();
	reshadefx::preprocessor pp;
	pp.add_include_path(a.fx.parent_path());
	for (const fs::path &p : a.include) pp.add_include_path(p);
	std::map<std::string, std::string> user = a.define;
	if (!a.manifest.empty()) user["CRCGI_ADDON_COMPUTE"] = "1";
	pp.add_macro_definition("__RESHADE__", "60900"); pp.add_macro_definition("__RENDERER__", "45056"); pp.add_macro_definition("__VENDOR__", "4318");
	pp.add_macro_definition("__RESHADE_PERFORMANCE_MODE__", "0"); pp.add_macro_definition("BUFFER_WIDTH", std::to_string(a.w)); pp.add_macro_definition("BUFFER_HEIGHT", std::to_string(a.h));
	pp.add_macro_definition("BUFFER_RCP_WIDTH", "(1.0 / BUFFER_WIDTH)"); pp.add_macro_definition("BUFFER_RCP_HEIGHT", "(1.0 / BUFFER_HEIGHT)");
	pp.add_macro_definition("BUFFER_COLOR_SPACE", "1"); pp.add_macro_definition("BUFFER_COLOR_BIT_DEPTH", "8");
	for (const auto &[n, v] : user) pp.add_macro_definition(n, v);
	if (!pp.append_file(a.fx)) fail("preprocessor:\n" + pp.errors());
	std::unique_ptr<reshadefx::codegen> code;
	{
		reshadefx::parser parser;
		parser.set_codegen_dxbc(50, false, 1);
		const bool ok = parser.parse(pp.output());
		if (!ok) fail("FX compiler:\n" + parser.errors());
		if (!parser.errors().empty() && !a.quiet) std::cout << "FX warnings:\n" << parser.errors() << std::endl;
		code.reset(parser.output_release());
	}
	const fx::effect_module &mod = code->module();
	if (a.emit) { fs::create_directories(a.out); std::ofstream(a.out / "effect.hlsl", std::ios::binary) << code->finalize_code(); return 0; }
	if (a.compile_times)
	{
		std::vector<std::pair<double, std::string>> took; double total = 0.0;
		for (const auto &ep : mod.entry_points)
		{
			std::string bin, assembly, err;
			const auto t0 = std::chrono::steady_clock::now();
			if (!code->assemble_code_for_entry_point(ep.first, bin, assembly, err)) fail(ep.first + ":\n" + err);
			took.push_back({ std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count(), ep.first });
			total += took.back().first;
		}
		std::sort(took.rbegin(), took.rend());
		for (const auto &[t, name] : took) std::printf("%6.1f s  %s\n", t, name.c_str());
		std::printf("%6.1f s  all %zu passes\n", total, took.size());
		return 0;
	}
	std::map<std::string, std::string> cso;
	{
		const uint64_t key = crcgi::fnv1a64_str(pp.output());
		std::vector<std::string> names;
		for (const auto &ep : mod.entry_points) { names.push_back(ep.first); cso[ep.first]; }
		std::atomic<size_t> next = 0; std::string error; std::mutex lock;
		auto work = [&] {
			for (size_t i; (i = next++) < names.size();)
			{
				const fs::path file = a.cache / ("fx_" + names[i].substr(0, 80) + "_" + crcgi::hex64(key) + ".cso");
				std::string bin, assembly, err;
				if (fs::exists(file)) bin = read_file(file);
				else if (!code->assemble_code_for_entry_point(names[i], bin, assembly, err)) { std::lock_guard g(lock); error += names[i] + ":\n" + err; continue; }
				else std::ofstream(file, std::ios::binary).write(bin.data(), bin.size());
				std::lock_guard g(lock); cso[names[i]] = bin;
			}
		};
		std::vector<std::thread> pool; for (unsigned i = 0; i < std::max(2u, std::thread::hardware_concurrency()); ++i) pool.emplace_back(work);
		for (auto &t : pool) t.join();
		if (!error.empty()) fail(error);
	}
	std::map<std::string, Com<ID3D11VertexShader>> vs; std::map<std::string, Com<ID3D11PixelShader>> ps;
	for (const auto &[name, type] : mod.entry_points)
		if (type == reshadefx::shader_type::vertex) check(g_dev->CreateVertexShader(cso[name].data(), cso[name].size(), nullptr, &vs[name]), "vs");
		else if (type == reshadefx::shader_type::pixel) check(g_dev->CreatePixelShader(cso[name].data(), cso[name].size(), nullptr, &ps[name]), "ps");

	// uniforms
	std::vector<uint8_t> globals((mod.total_uniform_size + 15) / 16 * 16 + 16);
	std::set<std::string> known;
	std::map<std::string, const fx::uniform *> uniform;
	for (const fx::uniform &u : mod.uniforms)
	{
		uniform[u.name] = &u; known.insert(u.name);
		if (u.has_initializer_value) std::memcpy(globals.data() + u.offset, u.initializer_value.as_uint, std::min<size_t>(u.size, 64));
	}
	auto apply_set = [&](const std::string &n, const std::string &v)
	{
		if (!known.count(n)) fail("the effect has no setting " + n);
		const fx::uniform &u = *uniform[n]; std::stringstream ss(v); std::string part; uint32_t c = 0;
		while (std::getline(ss, part, ','))
		{
			if (u.type.is_floating_point()) { const float f = std::stof(part); std::memcpy(globals.data() + u.offset + 4 * c, &f, 4); }
			else { const int32_t x = std::stoi(part); std::memcpy(globals.data() + u.offset + 4 * c, &x, 4); }
			++c;
		}
	};
	for (const auto &[n, v] : a.set) apply_set(n, v);

	// ---- fixed resources
	Tex picture = make_tex(a.w, a.h, DXGI_FORMAT_R8G8B8A8_UNORM), target = make_tex(a.w, a.h, DXGI_FORMAT_R8G8B8A8_UNORM), depth = make_tex(a.w, a.h, DXGI_FORMAT_R32_FLOAT);
	Tex input = make_tex(a.w, a.h, DXGI_FORMAT_R8G8B8A8_UNORM), accum = make_tex(a.w, a.h, DXGI_FORMAT_R32G32B32A32_FLOAT);
	Tex black = make_tex(1, 1, DXGI_FORMAT_R8G8B8A8_UNORM), mask = make_tex(a.w, a.h, DXGI_FORMAT_R8_UNORM), status = make_tex(1, 1, DXGI_FORMAT_R8_UNORM);
	{ const float one[4] = { 1, 1, 1, 1 }; g_ctx->ClearRenderTargetView(status.rtv.Get(), one); }
	std::map<std::tuple<int, int, float, float, float>, Com<ID3D11SamplerState>> sampler_cache;
	auto sampler = [&](D3D11_FILTER f, D3D11_TEXTURE_ADDRESS_MODE am) {
		auto &s = sampler_cache[{ int(f), int(am), 0, 0, 0 }];
		if (!s) { D3D11_SAMPLER_DESC d = { f, am, am, am, 0, 1, D3D11_COMPARISON_NEVER, {}, -D3D11_FLOAT32_MAX, D3D11_FLOAT32_MAX }; check(g_dev->CreateSamplerState(&d, &s), "sampler"); }
		return s;
	};
	auto cbuffer = [&](UINT size) { Com<ID3D11Buffer> b; D3D11_BUFFER_DESC d = { std::max((size + 15) / 16 * 16, 16u), D3D11_USAGE_DEFAULT, D3D11_BIND_CONSTANT_BUFFER, 0, 0, 0 }; check(g_dev->CreateBuffer(&d, nullptr, &b), "cbuffer"); return b; };
	Com<ID3D11RasterizerState> raster; { D3D11_RASTERIZER_DESC d = { D3D11_FILL_SOLID, D3D11_CULL_NONE }; d.DepthClipEnable = TRUE; check(g_dev->CreateRasterizerState(&d, &raster), "raster"); }

	// ---- the manifest's kernels
	crcgi::Manifest manifest; crcgi::ResolvedManifest res; std::string hlsl;
	struct Pair { Tex t[2]; int cur = 0; };
	std::vector<Pair> ctex; std::vector<Com<ID3D11ComputeShader>> kernels; std::vector<uint8_t> settings;
	auto load_settings = [&](bool notes) {
		for (const crcgi::ConstantField &f : res.constants.fields)
			if (uniform.count(f.name)) std::memcpy(settings.data() + f.offset, globals.data() + uniform[f.name]->offset, 4 * f.components);
			else if (notes) std::printf("note: %s is not a uniform of the effect\n", f.name.c_str());
	};
	if (!a.manifest.empty())
	{
		std::string err;
		if (!crcgi::load_manifest(a.manifest, manifest, err)) fail(err);
		hlsl = read_file(a.manifest.parent_path() / manifest.compute_file);
		if (!crcgi::resolve_manifest(manifest, hlsl, a.w, a.h, [&](const std::string &n, std::string &v) { auto it = a.define.find(n); if (it == a.define.end()) return false; v = it->second; return true; }, res, err)) fail(err);
		settings.resize(res.constants.size);
		load_settings(!a.quiet);
		if (a.built_in && !a.sweep.empty()) fail("--built-in compiles one set of settings: not with --sweep");
		if (a.built_in && !crcgi::build_in_settings(std::string(hlsl), res.constants, settings, hlsl, err)) fail(err);
		auto defines = res.defines; defines.emplace_back("USE_WAVE_INTRINSICS", "0"); defines.emplace_back("CRCGI_FXC", "1");
		kernels.resize(res.passes.size());
		std::vector<std::vector<char>> bin(res.passes.size()); std::atomic<size_t> next = 0; std::vector<std::thread> pool;
		for (unsigned i = 0; i < std::max(2u, std::thread::hardware_concurrency()); ++i)
			pool.emplace_back([&] { for (size_t p; (p = next++) < bin.size();) if (res.passes[p].exists) bin[p] = compile_cached(hlsl, res.passes[p].src->kernel, "cs_5_0", defines, a.cache); });
		for (auto &t : pool) t.join();
		for (size_t p = 0; p < bin.size(); ++p) if (!bin[p].empty()) check(g_dev->CreateComputeShader(bin[p].data(), bin[p].size(), nullptr, &kernels[p]), "kernel");
		// A swapped texture holds an older frame until its pass has run: a kernel that needs last frame's reads the history name.
		// (A texture whose passes are compiled out has no writer and stays empty.)
		std::vector<bool> written(res.textures.size(), true);
		for (size_t p = 0; p < bin.size(); ++p) if (!bin[p].empty()) for (const int o : res.passes[p].outputs) if (o >= 0) written[o] = false;
		for (size_t p = 0; p < bin.size(); ++p)
		{
			if (bin[p].empty()) continue;
			Com<ID3D11ShaderReflection> info; check(D3DReflect(bin[p].data(), bin[p].size(), IID_PPV_ARGS(&info)), "reflection");
			for (const int o : res.passes[p].outputs) if (o >= 0) written[o] = true;
			for (size_t i = 0; i < res.textures.size(); ++i)
			{
				const auto &t = res.textures[i];
				if (!t.exists || t.is_history || t.history_partner < 0 || written[i]) continue;
				D3D11_SHADER_DESC desc; info->GetDesc(&desc);
				for (UINT r = 0; r < desc.BoundResources; ++r)
				{
					D3D11_SHADER_INPUT_BIND_DESC b; info->GetResourceBindingDesc(r, &b);
					if (b.Type == D3D_SIT_TEXTURE && b.BindPoint == t.src->reg) fail(res.passes[p].src->kernel + " reads " + t.src->name + " before the pass that writes it");
				}
			}
		}
		ctex.resize(res.textures.size());
		double mib = 0;
		for (size_t i = 0; i < res.textures.size(); ++i)
		{
			const auto &t = res.textures[i];
			if (!t.exists) continue;
			ctex[i].t[0] = make_tex(t.width, t.height, dxgi(t.format), t.levels);
			mib += double(t.width) * t.height * crcgi::format_info(t.format).bytes_per_texel * (t.levels > 1 ? 1.333 : 1.0) / 1048576.0;
		}
		if (!a.quiet) std::printf("compute textures: %.1f MiB\n", mib);
	}
	// A history texture's name reads the partner's other copy.
	auto cview = [&](size_t i) -> const Tex & { const auto &t = res.textures[i]; if (t.is_history) return ctex[i].t[0]; return ctex[i].t[0]; };

	// ---- the effect's own textures
	std::map<std::string, Tex> ftex;
	for (const fx::texture &t : mod.textures)
		if (t.semantic.empty()) ftex[t.unique_name] = make_tex(t.width, t.height, DXGI_FORMAT(t.format == fx::texture_format::r8 ? DXGI_FORMAT_R8_UNORM : DXGI_FORMAT(int(t.format))), t.levels, false);
	auto semantic_view = [&](const std::string &s) -> const Tex * {
		if (s == "COLOR") return &picture; if (s == "DEPTH") return &depth; if (s == "CRCGI_UIMASK") return &mask; if (s == "CRCGI_STATUS") return &status;
		for (size_t i = 0; i < manifest.textures.size(); ++i) if (manifest.textures[i].semantic == s && res.textures[i].exists) return &cview(i);
		return &black;
	};

	Com<ID3D11Buffer> scene_cb = cbuffer(sizeof(SceneCB)), globals_cb = cbuffer(UINT(globals.size())), engine_cb = cbuffer(sizeof(crcgi::EngineConstants)), settings_cb = cbuffer(std::max(res.constants.size, 16u));
	const std::string scene_src = read_file(scenes_file());
	auto scene_kernel = [&](const char *e) { const auto b = compile_cached(scene_src, e, "cs_5_0", {}, a.cache); Com<ID3D11ComputeShader> c; check(g_dev->CreateComputeShader(b.data(), b.size(), nullptr, &c), e); return c; };
	const auto cs_frame = scene_kernel("CS_Frame"), cs_ref = scene_kernel("CS_Reference"), cs_finish = scene_kernel("CS_Finish");
	ID3D11UnorderedAccessView *no_uav[8] = {}; ID3D11ShaderResourceView *no_srv[128] = {};

	std::vector<std::string> variants = { "" };
	if (!a.sweep.empty()) { variants.clear(); std::ifstream in(a.sweep); std::string line; while (std::getline(in, line)) { while (!line.empty() && line.back() < 33) line.pop_back(); variants.push_back(line); } }
	const std::vector<uint8_t> globals0 = globals;
	std::map<int, std::vector<float>> first_picture, last_picture;
	std::map<std::string, std::vector<float>> first_dump;
	std::vector<std::pair<Tex, Tex>> seen; int seen_scene = -1;   // the pictures and depth buffers of the scene being swept
	for (int scene_id : a.scenes) for (const std::string &variant : variants)
	{
		if (!a.sweep.empty())
		{
			globals = globals0;
			std::stringstream ss(variant); std::string item;
			while (ss >> item) { const auto [n, v] = kv(item); apply_set(n, v); }
			load_settings(false);
		}
		const SceneDef s = make_scene(scene_id);
		Com<ID3D11Buffer> prims; Com<ID3D11ShaderResourceView> prims_srv;
		{ D3D11_BUFFER_DESC d = { UINT(s.prims.size() * sizeof(Prim)), D3D11_USAGE_IMMUTABLE, D3D11_BIND_SHADER_RESOURCE, 0, D3D11_RESOURCE_MISC_BUFFER_STRUCTURED, sizeof(Prim) }; D3D11_SUBRESOURCE_DATA i = { s.prims.data(), 0, 0 };
		  check(g_dev->CreateBuffer(&d, &i, &prims), "prims"); check(g_dev->CreateShaderResourceView(prims.Get(), nullptr, &prims_srv), "prims srv"); }
		for (Pair &p : ctex) if (p.t[0].res) p.t[0].clear();
		for (auto &[n, t] : ftex) t.clear();
		Timer timer;
		const std::string base = (a.out / ("s" + std::to_string(scene_id) + "_")).string();
		auto set_scene = [&](int frame, bool reference) {
			SceneCB c = {};
			const int left = reference ? 0 : a.frames - 1 - frame;       // the last frame always stands at the scene's own camera
			float yaw = s.yaw, pos[3] = { s.pos[0], s.pos[1], s.pos[2] };
			if (a.camera == "pan") yaw += 0.006f * left;
			else if (a.camera == "strafe") pos[0] -= 0.02f * left;
			else if (a.camera == "turnback") { const float x = std::min(left / 30.0f, 1.0f); yaw += 0.7f * x; }   // turned away, then turning back
			else if (a.camera == "cut") yaw += left >= 4 ? 1.2f : 0.0f;
			else if (a.camera != "static") fail("unknown camera " + a.camera);
			const float f[3] = { std::sin(yaw) * std::cos(s.pitch), std::sin(s.pitch), std::cos(yaw) * std::cos(s.pitch) }, r[3] = { std::cos(yaw), 0, -std::sin(yaw) };
			const float u[3] = { f[1] * r[2] - f[2] * r[1], f[2] * r[0] - f[0] * r[2], f[0] * r[1] - f[1] * r[0] };
			for (int i = 0; i < 3; ++i) { c.pos[i] = pos[i]; c.right[i] = r[i]; c.up[i] = u[i]; c.fwd[i] = f[i]; c.sun_dir[i] = s.sun[i]; c.sun_color[i] = s.sun_color[i]; c.sky_low[i] = s.sky_low[i]; c.sky_high[i] = s.sky_high[i]; }
			c.count = uint32_t(s.prims.size()); c.tan_half = std::tan(30.0f * 3.14159265f / 180.0f); c.aspect = float(a.w) / a.h; c.frame = frame; c.sun_power = s.sun_power; c.ambient = s.ambient; c.exposure = s.exposure;
			c.samples = 8; c.size[0] = float(a.w); c.size[1] = float(a.h);
			g_ctx->UpdateSubresource(scene_cb.Get(), 0, nullptr, &c, 0, 0);
			g_ctx->CSSetConstantBuffers(0, 1, scene_cb.GetAddressOf()); g_ctx->CSSetShaderResources(0, 1, prims_srv.GetAddressOf());
		};
		auto run_scene = [&](ID3D11ComputeShader *cs, ID3D11UnorderedAccessView *u0, ID3D11UnorderedAccessView *u1, ID3D11UnorderedAccessView *u2) {
			ID3D11UnorderedAccessView *u[3] = { u0, u1, u2 }; g_ctx->CSSetUnorderedAccessViews(0, 3, u, nullptr); g_ctx->CSSetShader(cs, nullptr, 0);
			g_ctx->Dispatch((a.w + 7) / 8, (a.h + 7) / 8, 1); g_ctx->CSSetUnorderedAccessViews(0, 3, no_uav, nullptr);
		};
		for (int frame = 0; frame < a.frames; ++frame)
		{
			set_scene(frame, false);
			// A sweep draws a scene once and gives every run the same pictures: the driver may swap in another build of the scene's shader
			// between two runs, and its last-bit differences in the depth would count as an effect of the setting.
			if (!a.sweep.empty() && seen_scene == scene_id && size_t(frame) < seen.size())
			{
				g_ctx->CopyResource(input.res.Get(), seen[frame].first.res.Get()); g_ctx->CopyResource(depth.res.Get(), seen[frame].second.res.Get());
			}
			else
			{
				if (seen_scene != scene_id) { seen.clear(); seen_scene = scene_id; }
				run_scene(cs_frame.Get(), input.uav.Get(), depth.uav.Get(), nullptr);
				if (!a.sweep.empty())
				{
					seen.emplace_back(make_tex(a.w, a.h, input.format), make_tex(a.w, a.h, depth.format));
					g_ctx->CopyResource(seen.back().first.res.Get(), input.res.Get()); g_ctx->CopyResource(seen.back().second.res.Get(), depth.res.Get());
				}
			}
			g_ctx->CopyResource(picture.res.Get(), input.res.Get()); g_ctx->CopyResource(target.res.Get(), input.res.Get());
			timer.begin();
			if (!a.manifest.empty())
			{
				crcgi::EngineConstants e = {};
				e.buffer_size[0] = float(a.w); e.buffer_size[1] = float(a.h); e.pixel_size[0] = 1.0f / a.w; e.pixel_size[1] = 1.0f / a.h;
				e.frame_count = frame + 1; e.delta_time_ms = 16.667f; e.aspect_ratio = float(a.w) / a.h; e.optimization_flags = a.opt; // no excluded UI: flags stay 0
				g_ctx->UpdateSubresource(engine_cb.Get(), 0, nullptr, &e, 0, 0); g_ctx->UpdateSubresource(settings_cb.Get(), 0, nullptr, settings.data(), 0, 0);
				ID3D11Buffer *cb[2] = { engine_cb.Get(), settings_cb.Get() }; g_ctx->CSSetConstantBuffers(0, 2, cb);
				ID3D11SamplerState *ss[3] = { sampler(D3D11_FILTER_MIN_MAG_MIP_POINT, D3D11_TEXTURE_ADDRESS_CLAMP).Get(), sampler(D3D11_FILTER_MIN_MAG_MIP_LINEAR, D3D11_TEXTURE_ADDRESS_CLAMP).Get(), sampler(D3D11_FILTER_MIN_MAG_LINEAR_MIP_POINT, D3D11_TEXTURE_ADDRESS_CLAMP).Get() };
				g_ctx->CSSetSamplers(0, 3, ss);
				for (size_t p = 0; p < res.passes.size(); ++p)
				{
					const crcgi::ResolvedPass &rp = res.passes[p];
					if (!crcgi::pass_enabled(res, rp, [&](std::string_view n, crcgi::ExprValue &out) {
						for (const crcgi::ConstantField &f : res.constants.fields) if (f.name == n) { if (f.base == 'f') { float v; std::memcpy(&v, settings.data() + f.offset, 4); out = crcgi::ExprValue::from_double(v); } else { int32_t v; std::memcpy(&v, settings.data() + f.offset, 4); out = crcgi::ExprValue::from_int(v); } return true; }
						return false; })) continue;
					ID3D11ShaderResourceView *srv[128]; std::fill(srv, srv + 128, black.srv.Get());
					srv[0] = picture.srv.Get(); srv[1] = depth.srv.Get(); srv[2] = mask.srv.Get();
					for (size_t t = 0; t < res.textures.size(); ++t) if (res.textures[t].exists && rp.reads[t]) srv[manifest.textures[t].reg] = cview(t).srv.Get();
					ID3D11UnorderedAccessView *uav[8] = {}; for (size_t o = 0; o < rp.outputs.size(); ++o) uav[o] = cview(rp.outputs[o]).uav.Get();
					g_ctx->CSSetShaderResources(0, 128, no_srv); g_ctx->CSSetUnorderedAccessViews(0, 8, uav, nullptr); g_ctx->CSSetShaderResources(0, 128, srv);
					g_ctx->CSSetShader(kernels[p].Get(), nullptr, 0); g_ctx->Dispatch(rp.groups[0], rp.groups[1], rp.groups[2]);
					g_ctx->CSSetUnorderedAccessViews(0, 8, no_uav, nullptr);
					for (int o : rp.outputs) if (res.textures[o].levels > 1) g_ctx->GenerateMips(cview(o).srv.Get());
					timer.mark(rp.src->name);
				}
				g_ctx->CSSetShaderResources(0, 128, no_srv);
			}
			// the technique
			if (uniform.count("framecount")) { const int32_t n = frame + 1; std::memcpy(globals.data() + uniform["framecount"]->offset, &n, 4); }
			g_ctx->UpdateSubresource(globals_cb.Get(), 0, nullptr, globals.data(), 0, 0);
			g_ctx->VSSetConstantBuffers(0, 1, globals_cb.GetAddressOf()); g_ctx->PSSetConstantBuffers(0, 1, globals_cb.GetAddressOf());
			g_ctx->RSSetState(raster.Get()); g_ctx->IASetInputLayout(nullptr); g_ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
			for (const fx::pass &p : mod.techniques.at(0).passes)
			{
				const bool to_screen = p.render_target_names[0].empty();
				if (to_screen) g_ctx->CopyResource(picture.res.Get(), target.res.Get());
				ID3D11RenderTargetView *rt[8] = {}; UINT n = 0; const Tex *first = &target;
				if (to_screen) rt[n++] = target.rtv.Get();
				else for (; n < 8 && !p.render_target_names[n].empty(); ++n) { const Tex &t = ftex.at(p.render_target_names[n]); if (n == 0) first = &t; rt[n] = t.rtv.Get(); if (p.clear_render_targets) { const float z[4] = {}; g_ctx->ClearRenderTargetView(rt[n], z); } }
				g_ctx->PSSetShaderResources(0, 128, no_srv); g_ctx->OMSetRenderTargets(n, rt, nullptr);
				const D3D11_VIEWPORT vp = { 0, 0, float(first->w), float(first->h), 0, 1 }; g_ctx->RSSetViewports(1, &vp);
				for (const fx::texture_binding &b : p.texture_bindings)
				{
					const fx::sampler &sm = mod.samplers[b.index]; const Tex *t = nullptr;
					for (const fx::texture &x : mod.textures) if (x.unique_name == sm.texture_name) t = x.semantic.empty() ? &ftex.at(x.unique_name) : semantic_view(x.semantic);
					ID3D11ShaderResourceView *v = t ? t->srv.Get() : black.srv.Get(); g_ctx->PSSetShaderResources(b.entry_point_binding, 1, &v);
				}
				for (const fx::sampler_binding &b : p.sampler_bindings)
				{
					const fx::sampler &sm = mod.samplers[b.index]; ID3D11SamplerState *v = sampler(D3D11_FILTER(int(sm.filter)), D3D11_TEXTURE_ADDRESS_MODE(int(sm.address_u))).Get(); g_ctx->PSSetSamplers(b.entry_point_binding, 1, &v);
				}
				g_ctx->VSSetShader(vs.at(p.vs_entry_point).Get(), nullptr, 0); g_ctx->PSSetShader(ps.at(p.ps_entry_point).Get(), nullptr, 0);
				g_ctx->Draw(p.num_vertices, 0);
				g_ctx->OMSetRenderTargets(0, nullptr, nullptr);
				if (!to_screen && p.generate_mipmaps) for (UINT i = 0; i < n; ++i) { const Tex &t = ftex.at(p.render_target_names[i]); if (t.levels > 1) g_ctx->GenerateMips(t.srv.Get()); }
				timer.mark("fx:" + p.name);
			}
			g_ctx->PSSetShaderResources(0, 128, no_srv);
			timer.end();
			g_ctx->Flush();
			if (a.sweep.empty() && frame >= a.frames - a.sequence) dump(target, base + "out" + (a.sequence > 1 ? std::to_string(frame - (a.frames - a.sequence)) : "") + ".npy");
			if (frame == a.frames - 1)
				for (const std::string &d : a.dumps)
				{
					if (!a.sweep.empty())   // a sweep compares the textures with the first run's instead of writing them
					{
						for (size_t i = 0; i < manifest.textures.size(); ++i) if (res.textures[i].exists && manifest.textures[i].name.ends_with("_" + d))
						{
							int ch = 1; const std::vector<float> now = read_back(cview(i), &ch); std::vector<float> &was = first_dump[std::to_string(scene_id) + d]; if (was.empty()) was = now;
							double top = 0; size_t n = 0, at = 0; for (size_t k = 0; k < now.size(); ++k) { const double x = std::fabs(double(now[k]) - was[k]); n += x > 0; if (x > top) { top = x; at = k; } }
							if (n) std::printf("  %s differs: max %.5g (%.5g was %.5g) at %zu,%zu channel %zu, %zu values\n", d.c_str(), top, now[at], was[at], at / ch % res.textures[i].width, at / ch / res.textures[i].width, at % ch, n);
						}
						continue;
					}
					bool found = false;
					for (size_t i = 0; i < manifest.textures.size(); ++i) if (res.textures[i].exists && manifest.textures[i].name.ends_with("_" + d)) { dump(cview(i), base + d + ".npy"); found = true; }
					for (const auto &[n, t] : ftex) if (!found && n.ends_with("_" + d)) { dump(t, base + d + ".npy"); found = true; }
					if (!found) fail("no texture " + d);
				}
			// history pairs swap
			for (size_t i = 0; i < res.textures.size(); ++i) if (res.textures[i].exists && res.textures[i].is_history) std::swap(ctex[i].t[0], ctex[res.textures[i].history_partner].t[0]);
		}
		if (!a.sweep.empty())
		{
			std::vector<float> now = read_back(target);
			std::vector<float> &was = first_picture[scene_id];
			if (was.empty()) was = now;
			double sum = 0, top = 0; size_t moved = 0;
			for (size_t i = 0; i < now.size(); ++i) { if (i % 4 == 3) continue; const double d = std::fabs(now[i] - was[i]); sum += d; top = std::max(top, d); moved += d > 0; }
			std::vector<float> &before = last_picture[scene_id]; double step = 0;   // how far it is from the run before it
			for (size_t i = 0; i < before.size(); ++i) if (i % 4 != 3) step += std::fabs(now[i] - before[i]);
			double total = 0; if (a.frames > 8) timer.frames.erase(timer.frames.begin(), timer.frames.begin() + a.frames / 3);
			for (const auto &[n, v] : timer.medians()) if (n == "TOTAL") total = v;
			std::printf("scene %d mean %.6f max %.4f moved %.3f%% step %.6f ms %.3f | %s\n", scene_id, sum / (now.size() * 0.75), top, 100.0 * moved / (now.size() * 0.75), step / (now.size() * 0.75), total, variant.c_str());
			before = now;
			continue;
		}
		dump(input, base + "in.npy"); dump(depth, base + "depth.npy");
		if (a.reference > 0)
		{
			accum.clear();
			for (int i = 0; i < a.reference; ++i) { set_scene(i, true); run_scene(cs_ref.Get(), nullptr, nullptr, accum.uav.Get()); g_ctx->Flush(); }
			set_scene(0, true); run_scene(cs_finish.Get(), input.uav.Get(), nullptr, accum.uav.Get());
			dump(input, base + "ref.npy"); dump(accum, base + "refgi.npy");
		}
		if (a.frames > 8) timer.frames.erase(timer.frames.begin(), timer.frames.begin() + a.frames / 3);
		std::printf("scene %d (%s) GPU ms:", scene_id, a.camera.c_str());
		for (const auto &[n, v] : timer.medians()) std::printf(" %s=%.3f", n.c_str(), v);
		std::printf("\n");
	}
	return 0;
}

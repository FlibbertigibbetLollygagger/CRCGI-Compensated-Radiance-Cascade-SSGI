// Runs a ReShade effect inside SceneTool: any .fx file, pixel or compute shaders, compiled by ReShade's own FX compiler. A compute
// manifest beside it (NAME.compute.ini, as the CRCGI add-on uses) runs its kernels first, with the add-on's own manifest reader.
//
// Loading (preprocessing, compiling) happens on a worker thread; the picture keeps running with the effect loaded before.
#pragma once
#include "SceneCommon.hpp"

#include <wincodec.h>

#include <future>
#include <random>

using Strings = std::vector<std::pair<std::string, std::string>>;

static Com<IWICImagingFactory> wic()
{
	static Com<IWICImagingFactory> f;
	if (!f) check(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&f)), "imaging factory");
	return f;
}

// An effect's own texture: 1D, 2D or 3D. rgba8 is typeless, for samplers and render targets that ask for sRGB.
struct FxTexture
{
	Com<ID3D11Resource> res;
	Com<ID3D11ShaderResourceView> srv, srv_srgb;
	Com<ID3D11RenderTargetView> rtv, rtv_srgb;
	UINT w = 1, h = 1, levels = 1;
	DXGI_FORMAT format = DXGI_FORMAT_UNKNOWN;

	static DXGI_FORMAT srgb(DXGI_FORMAT f) { return f == DXGI_FORMAT_R8G8B8A8_UNORM ? DXGI_FORMAT_R8G8B8A8_UNORM_SRGB : f; }
	void create(const fx::texture_desc &t, bool target, bool storage)
	{
		w = t.width; h = t.height; levels = t.levels; format = DXGI_FORMAT(int(t.format));
		const DXGI_FORMAT made = format == DXGI_FORMAT_R8G8B8A8_UNORM ? DXGI_FORMAT_R8G8B8A8_TYPELESS : format;
		const bool integer = t.format == fx::texture_format::r32u || t.format == fx::texture_format::r32i || t.format == fx::texture_format::rgba32u || t.format == fx::texture_format::rgba32i;
		const UINT bind = D3D11_BIND_SHADER_RESOURCE | (target || levels > 1 ? D3D11_BIND_RENDER_TARGET : 0) | (storage ? D3D11_BIND_UNORDERED_ACCESS : 0);
		const UINT misc = levels > 1 && !integer ? D3D11_RESOURCE_MISC_GENERATE_MIPS : 0;
		D3D11_SHADER_RESOURCE_VIEW_DESC sd = { format }; D3D11_RENDER_TARGET_VIEW_DESC rd = { format };
		if (t.type == fx::texture_type::texture_3d)
		{
			D3D11_TEXTURE3D_DESC d = { w, h, t.depth, levels, made, D3D11_USAGE_DEFAULT, bind, 0, misc };
			Com<ID3D11Texture3D> r; check(g_dev->CreateTexture3D(&d, nullptr, &r), "effect texture (3D)"); res = r;
			sd.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE3D; sd.Texture3D = { 0, levels }; rd.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE3D; rd.Texture3D = { 0, 0, t.depth };
		}
		else if (t.type == fx::texture_type::texture_1d)
		{
			D3D11_TEXTURE1D_DESC d = { w, levels, 1, made, D3D11_USAGE_DEFAULT, bind, 0, misc };
			Com<ID3D11Texture1D> r; check(g_dev->CreateTexture1D(&d, nullptr, &r), "effect texture (1D)"); res = r;
			sd.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE1D; sd.Texture1D = { 0, levels }; rd.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE1D;
		}
		else
		{
			D3D11_TEXTURE2D_DESC d = { w, h, levels, 1, made, { 1, 0 }, D3D11_USAGE_DEFAULT, bind, 0, misc };
			Com<ID3D11Texture2D> r; check(g_dev->CreateTexture2D(&d, nullptr, &r), "effect texture"); res = r;
			sd.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D; sd.Texture2D = { 0, levels }; rd.ViewDimension = D3D11_RTV_DIMENSION_TEXTURE2D;
		}
		check(g_dev->CreateShaderResourceView(res.Get(), &sd, &srv), "effect texture view");
		sd.Format = srgb(format); check(g_dev->CreateShaderResourceView(res.Get(), &sd, &srv_srgb), "effect texture view");
		if (bind & D3D11_BIND_RENDER_TARGET)
		{
			check(g_dev->CreateRenderTargetView(res.Get(), &rd, &rtv), "effect target");
			rd.Format = srgb(format); check(g_dev->CreateRenderTargetView(res.Get(), &rd, &rtv_srgb), "effect target");
			clear();
		}
	}
	void clear() const { const float zero[4] = {}; if (rtv) { g_ctx->ClearRenderTargetView(rtv.Get(), zero); mips(); } }
	void mips() const { if (levels > 1) g_ctx->GenerateMips(srv.Get()); }
	// The picture a texture names in its 'source' annotation, scaled to the texture's size.
	bool load(const fs::path &file)
	{
		Com<IWICBitmapDecoder> dec; Com<IWICBitmapFrameDecode> frame; Com<IWICFormatConverter> conv; Com<IWICBitmapScaler> scale;
		if (format != DXGI_FORMAT_R8G8B8A8_UNORM || FAILED(wic()->CreateDecoderFromFilename(file.c_str(), nullptr, GENERIC_READ, WICDecodeMetadataCacheOnDemand, &dec)) || FAILED(dec->GetFrame(0, &frame)))
			return false;
		std::vector<uint8_t> px(size_t(w) * h * 4);
		if (FAILED(wic()->CreateFormatConverter(&conv)) || FAILED(conv->Initialize(frame.Get(), GUID_WICPixelFormat32bppRGBA, WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom)) ||
			FAILED(wic()->CreateBitmapScaler(&scale)) || FAILED(scale->Initialize(conv.Get(), w, h, WICBitmapInterpolationModeFant)) || FAILED(scale->CopyPixels(nullptr, w * 4, UINT(px.size()), px.data())))
			return false;
		g_ctx->UpdateSubresource(res.Get(), 0, nullptr, px.data(), w * 4, 0);
		mips();
		return true;
	}
};

// What the worker thread makes: compiled code, nothing bound to the device context.
struct FxBuild
{
	fs::path file;
	UINT w = 0, h = 0;
	std::map<std::string, std::string> defines;          // the user's
	Strings used;                                        // the definitions the effect reads, with their values
	std::unique_ptr<reshadefx::codegen> code;
	std::map<std::string, std::string> cso;
	bool has_manifest = false;
	crcgi::Manifest manifest; crcgi::ResolvedManifest res;
	std::vector<std::vector<char>> kernels;
	std::string error, notes;
	double seconds = 0;
	std::atomic<int> done = 0, total = 0;
};

// Compiles n things on all cores; the first error ends it.
static void on_all_cores(size_t n, FxBuild &b, const std::function<void(size_t)> &one)
{
	std::atomic<size_t> next = 0; std::mutex lock; std::string error; std::vector<std::thread> pool;
	b.total += int(n);
	for (unsigned i = 0; i < std::max(2u, std::thread::hardware_concurrency()); ++i)
		pool.emplace_back([&] {
			for (size_t k; (k = next++) < n; ++b.done)
				try { one(k); }
				catch (const std::exception &e) { const std::lock_guard<std::mutex> hold(lock); if (error.empty()) error = e.what(); next = n; }
		});
	for (std::thread &t : pool) t.join();
	if (!error.empty()) fail(error);
}

static fs::path manifest_of(const fs::path &file) { fs::path m = file; m.replace_extension(".compute.ini"); return m; }

static void build_effect(FxBuild &b, const std::vector<fs::path> &include, const fs::path &cache)
{
	const auto t0 = std::chrono::steady_clock::now();
	try
	{
		b.has_manifest = fs::exists(manifest_of(b.file));
		reshadefx::preprocessor pp;
		pp.add_include_path(b.file.parent_path());
		for (const fs::path &p : include) pp.add_include_path(p);
		std::map<std::string, std::string> d = b.defines;
		if (b.has_manifest)
		{
			std::string err;
			if (!crcgi::load_manifest(manifest_of(b.file), b.manifest, err)) fail(err);
			d[b.manifest.enable_macro] = "1";
		}
		const Strings fixed = { { "__RESHADE__", "60900" }, { "__RENDERER__", "45056" }, { "__VENDOR__", "4318" }, { "__DEVICE__", "0" }, { "__APPLICATION__", "0" }, { "__RESHADE_PERFORMANCE_MODE__", "0" },
			{ "BUFFER_WIDTH", std::to_string(b.w) }, { "BUFFER_HEIGHT", std::to_string(b.h) }, { "BUFFER_RCP_WIDTH", "(1.0 / BUFFER_WIDTH)" }, { "BUFFER_RCP_HEIGHT", "(1.0 / BUFFER_HEIGHT)" },
			{ "BUFFER_COLOR_SPACE", "1" }, { "BUFFER_COLOR_BIT_DEPTH", "8" } };
		for (const auto &[n, v] : fixed) pp.add_macro_definition(n, v);
		for (const auto &[n, v] : d) pp.add_macro_definition(n, v);
		if (!pp.append_file(b.file)) fail("preprocessor:\n" + pp.errors());
		for (const auto &[n, v] : pp.used_macro_definitions())
			if (n.rfind("__", 0) != 0 && n.rfind("BUFFER_", 0) != 0 && n != b.manifest.enable_macro) b.used.emplace_back(n, v);
		reshadefx::parser parser;
		parser.set_codegen_dxbc(50, false, 1);
		if (!parser.parse(pp.output())) fail(pp.errors() + parser.errors());
		b.notes = pp.errors() + parser.errors();
		b.code.reset(parser.output_release());
		const uint64_t key = crcgi::fnv1a64_str(pp.output());
		std::vector<std::string> names;
		for (const auto &ep : b.code->module().entry_points) { names.push_back(ep.first); b.cso[ep.first]; }
		on_all_cores(names.size(), b, [&](size_t i) {
			const fs::path cso = cache / ("fx_" + names[i].substr(0, 80) + "_" + crcgi::hex64(key) + ".cso");
			std::string bin, assembly, err;
			if (fs::exists(cso)) bin = read_file(cso);
			else if (!b.code->assemble_code_for_entry_point(names[i], bin, assembly, err)) fail(names[i] + ":\n" + err);
			else std::ofstream(cso, std::ios::binary).write(bin.data(), bin.size());
			b.cso.at(names[i]) = std::move(bin);
		});
		if (b.has_manifest)
		{
			std::string err;
			const std::string hlsl = read_file(b.file.parent_path() / b.manifest.compute_file);
			if (!crcgi::resolve_manifest(b.manifest, hlsl, b.w, b.h, [&](const std::string &n, std::string &v) { const auto it = b.defines.find(n); if (it == b.defines.end()) return false; v = it->second; return true; }, b.res, err)) fail(err);
			auto defines = b.res.defines; defines.emplace_back("USE_WAVE_INTRINSICS", "0"); defines.emplace_back("CRCGI_FXC", "1");
			b.kernels.resize(b.res.passes.size());
			on_all_cores(b.kernels.size(), b, [&](size_t p) { if (b.res.passes[p].exists) b.kernels[p] = compile_cached(hlsl, b.res.passes[p].src->kernel, "cs_5_0", defines, cache); });
		}
	}
	catch (const std::exception &e) { b.error = e.what(); }
	b.seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
}

static const reshadefx::constant *annotation(const std::vector<fx::annotation> &list, const char *name, bool *is_float = nullptr)
{
	for (const fx::annotation &a : list)
		if (a.name == name) { if (is_float) *is_float = a.type.is_floating_point(); return &a.value; }
	return nullptr;
}
static std::string text_of(const std::vector<fx::annotation> &list, const char *name) { const auto *c = annotation(list, name); return c ? c->string_data : std::string(); }
static float number_of(const std::vector<fx::annotation> &list, const char *name, float otherwise)
{
	bool f = false; const auto *c = annotation(list, name, &f);
	return !c ? otherwise : (f ? c->as_float[0] : float(c->as_int[0]));
}

// An effect ready to run.
struct Effect
{
	struct PassState { Com<ID3D11BlendState> blend; Com<ID3D11DepthStencilState> depth; std::vector<Com<ID3D11UnorderedAccessView>> uavs; };
	std::unique_ptr<FxBuild> b;
	std::vector<uint8_t> globals, defaults, settings;
	std::map<std::string, const fx::uniform *> uniform;
	std::vector<bool> enabled;                             // per technique
	std::string notes;
	int frame = 0;

	std::map<std::string, Com<ID3D11VertexShader>> vs; std::map<std::string, Com<ID3D11PixelShader>> ps; std::map<std::string, Com<ID3D11ComputeShader>> cs;
	std::map<std::string, FxTexture> tex;
	std::vector<std::vector<PassState>> states;
	std::map<size_t, Com<ID3D11SamplerState>> samplers;
	std::vector<Com<ID3D11ComputeShader>> kernels; std::vector<Tex> ktex;
	Com<ID3D11Buffer> globals_cb, engine_cb, settings_cb; Com<ID3D11RasterizerState> raster;
	Com<ID3D11SamplerState> fixed[3]; Com<ID3D11DepthStencilView> stencil;
	Tex picture, black, white, mask;                         // picture: the copy the effect reads (typeless, for sRGB samplers)
	Com<ID3D11ShaderResourceView> picture_srgb; Com<ID3D11Texture2D> out; Com<ID3D11RenderTargetView> out_rtv, out_srgb; Com<ID3D11ShaderResourceView> out_srv;

	const fx::effect_module &module() const { return b->code->module(); }
	static Com<ID3D11Buffer> cbuffer(size_t size)
	{
		Com<ID3D11Buffer> r; D3D11_BUFFER_DESC d = { UINT(std::max<size_t>((size + 15) / 16 * 16, 16)), D3D11_USAGE_DEFAULT, D3D11_BIND_CONSTANT_BUFFER, 0, 0, 0 };
		check(g_dev->CreateBuffer(&d, nullptr, &r), "constant buffer"); return r;
	}
	static Com<ID3D11Texture2D> color(UINT w, UINT h, Com<ID3D11ShaderResourceView> *srv, Com<ID3D11ShaderResourceView> *srgb, Com<ID3D11RenderTargetView> *rtv, Com<ID3D11RenderTargetView> *rtv_srgb)
	{
		Com<ID3D11Texture2D> t; D3D11_TEXTURE2D_DESC d = { w, h, 1, 1, DXGI_FORMAT_R8G8B8A8_TYPELESS, { 1, 0 }, D3D11_USAGE_DEFAULT, D3D11_BIND_SHADER_RESOURCE | D3D11_BIND_RENDER_TARGET, 0, 0 };
		check(g_dev->CreateTexture2D(&d, nullptr, &t), "picture");
		D3D11_SHADER_RESOURCE_VIEW_DESC s = { DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_SRV_DIMENSION_TEXTURE2D }; s.Texture2D = { 0, 1 };
		D3D11_RENDER_TARGET_VIEW_DESC r = { DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_RTV_DIMENSION_TEXTURE2D };
		if (srv) check(g_dev->CreateShaderResourceView(t.Get(), &s, srv->GetAddressOf()), "picture view");
		if (rtv) check(g_dev->CreateRenderTargetView(t.Get(), &r, rtv->GetAddressOf()), "picture target");
		s.Format = r.Format = DXGI_FORMAT_R8G8B8A8_UNORM_SRGB;
		if (srgb) check(g_dev->CreateShaderResourceView(t.Get(), &s, srgb->GetAddressOf()), "picture view");
		if (rtv_srgb) check(g_dev->CreateRenderTargetView(t.Get(), &r, rtv_srgb->GetAddressOf()), "picture target");
		return t;
	}

	explicit Effect(std::unique_ptr<FxBuild> build) : b(std::move(build))
	{
		const fx::effect_module &m = module();
		notes = b->notes;
		for (const auto &[name, type] : m.entry_points)
		{
			const std::string &bin = b->cso.at(name);
			if (type == reshadefx::shader_type::vertex) check(g_dev->CreateVertexShader(bin.data(), bin.size(), nullptr, &vs[name]), name.c_str());
			else if (type == reshadefx::shader_type::pixel) check(g_dev->CreatePixelShader(bin.data(), bin.size(), nullptr, &ps[name]), name.c_str());
			else check(g_dev->CreateComputeShader(bin.data(), bin.size(), nullptr, &cs[name]), name.c_str());
		}
		globals.resize((m.total_uniform_size + 15) / 16 * 16 + 16);
		for (const fx::uniform &u : m.uniforms)
		{
			uniform[u.name] = &u;
			if (u.has_initializer_value) std::memcpy(globals.data() + u.offset, u.initializer_value.as_uint, std::min<size_t>(u.size, 64));
		}
		defaults = globals;
		globals_cb = cbuffer(globals.size()); engine_cb = cbuffer(sizeof(crcgi::EngineConstants));

		picture.res = color(b->w, b->h, &picture.srv, &picture_srgb, nullptr, nullptr);
		out = color(b->w, b->h, &out_srv, nullptr, &out_rtv, &out_srgb);
		black = make_tex(1, 1, DXGI_FORMAT_R8G8B8A8_UNORM); white = make_tex(1, 1, DXGI_FORMAT_R8G8B8A8_UNORM); mask = make_tex(1, 1, DXGI_FORMAT_R8_UNORM);
		{ const float one[4] = { 1, 1, 1, 1 }; g_ctx->ClearRenderTargetView(white.rtv.Get(), one); }
		for (const fx::texture &t : m.textures)
			if (t.semantic.empty())
			{
				FxTexture &x = tex[t.unique_name];
				x.create(t, t.render_target, t.storage_access);
				const std::string source = text_of(t.annotations, "source");
				if (!source.empty() && !load_source(x, source)) notes += "note: the picture " + source + " was not found (or is not a kind Windows reads); its texture is empty\n";
			}
		D3D11_RASTERIZER_DESC rd = { D3D11_FILL_SOLID, D3D11_CULL_NONE }; rd.DepthClipEnable = TRUE; check(g_dev->CreateRasterizerState(&rd, &raster), "raster state");
		const D3D11_FILTER filters[3] = { D3D11_FILTER_MIN_MAG_MIP_POINT, D3D11_FILTER_MIN_MAG_MIP_LINEAR, D3D11_FILTER_MIN_MAG_LINEAR_MIP_POINT };
		for (int i = 0; i < 3; ++i) fixed[i] = make_sampler(filters[i], D3D11_TEXTURE_ADDRESS_CLAMP, D3D11_TEXTURE_ADDRESS_CLAMP, D3D11_TEXTURE_ADDRESS_CLAMP, 0, -D3D11_FLOAT32_MAX, D3D11_FLOAT32_MAX);
		bool any_stencil = false;
		for (const fx::technique &t : m.techniques)
		{
			enabled.push_back(number_of(t.annotations, "enabled", m.techniques.size() == 1 || states.empty()) != 0);
			states.emplace_back();
			for (const fx::pass &p : t.passes) { states.back().push_back(make_state(p)); any_stencil |= p.stencil_enable; }
		}
		if (any_stencil)
		{
			Com<ID3D11Texture2D> t; D3D11_TEXTURE2D_DESC d = { b->w, b->h, 1, 1, DXGI_FORMAT_D24_UNORM_S8_UINT, { 1, 0 }, D3D11_USAGE_DEFAULT, D3D11_BIND_DEPTH_STENCIL, 0, 0 };
			check(g_dev->CreateTexture2D(&d, nullptr, &t), "stencil"); check(g_dev->CreateDepthStencilView(t.Get(), nullptr, &stencil), "stencil view");
		}
		if (b->has_manifest)
		{
			kernels.resize(b->kernels.size()); ktex.resize(b->res.textures.size()); settings.resize(std::max(b->res.constants.size, 16u)); settings_cb = cbuffer(settings.size());
			for (size_t i = 0; i < kernels.size(); ++i) if (!b->kernels[i].empty()) check(g_dev->CreateComputeShader(b->kernels[i].data(), b->kernels[i].size(), nullptr, &kernels[i]), "kernel");
			for (size_t i = 0; i < ktex.size(); ++i) { const auto &t = b->res.textures[i]; if (t.exists) ktex[i] = make_tex(t.width, t.height, dxgi(t.format), t.levels); }
		}
	}
	bool load_source(FxTexture &x, const std::string &name) const
	{
		for (fs::path p = b->file.parent_path(); !p.empty() && p != p.parent_path(); p = p.parent_path())
			for (const char *sub : { "Textures", "reshade-shaders/Textures", "." })
				if (std::error_code e; fs::exists(p / sub / path8(name), e)) return x.load(p / sub / path8(name));
		return false;
	}
	static Com<ID3D11SamplerState> make_sampler(D3D11_FILTER f, D3D11_TEXTURE_ADDRESS_MODE u, D3D11_TEXTURE_ADDRESS_MODE v, D3D11_TEXTURE_ADDRESS_MODE w, float bias, float lo, float hi)
	{
		D3D11_SAMPLER_DESC d = { f, u, v, w, bias, f == D3D11_FILTER_ANISOTROPIC ? 16u : 1u, D3D11_COMPARISON_NEVER, {}, lo, hi };
		Com<ID3D11SamplerState> s; check(g_dev->CreateSamplerState(&d, &s), "sampler"); return s;
	}
	ID3D11SamplerState *sampler(size_t i)
	{
		Com<ID3D11SamplerState> &s = samplers[i];
		if (!s) { const fx::sampler &d = module().samplers[i]; s = make_sampler(D3D11_FILTER(int(d.filter)), D3D11_TEXTURE_ADDRESS_MODE(int(d.address_u)), D3D11_TEXTURE_ADDRESS_MODE(int(d.address_v)), D3D11_TEXTURE_ADDRESS_MODE(int(d.address_w)), d.lod_bias, d.min_lod, d.max_lod); }
		return s.Get();
	}
	PassState make_state(const fx::pass &p)
	{
		PassState s;
		if (!p.cs_entry_point.empty())
		{
			for (const fx::storage_binding &sb : p.storage_bindings)
			{
				const fx::storage &st = module().storages[sb.index]; const FxTexture &t = tex.at(st.texture_name);
				D3D11_UNORDERED_ACCESS_VIEW_DESC d = { t.format };
				D3D11_RESOURCE_DIMENSION dim; t.res->GetType(&dim);
				if (dim == D3D11_RESOURCE_DIMENSION_TEXTURE3D) { d.ViewDimension = D3D11_UAV_DIMENSION_TEXTURE3D; d.Texture3D = { st.level, 0, UINT(-1) }; }
				else if (dim == D3D11_RESOURCE_DIMENSION_TEXTURE1D) { d.ViewDimension = D3D11_UAV_DIMENSION_TEXTURE1D; d.Texture1D = { st.level }; }
				else { d.ViewDimension = D3D11_UAV_DIMENSION_TEXTURE2D; d.Texture2D = { st.level }; }
				s.uavs.emplace_back(); check(g_dev->CreateUnorderedAccessView(t.res.Get(), &d, &s.uavs.back()), "storage view");
			}
			return s;
		}
		static const D3D11_BLEND factor[] = { D3D11_BLEND_ZERO, D3D11_BLEND_ONE, D3D11_BLEND_SRC_COLOR, D3D11_BLEND_INV_SRC_COLOR, D3D11_BLEND_DEST_COLOR, D3D11_BLEND_INV_DEST_COLOR, D3D11_BLEND_SRC_ALPHA, D3D11_BLEND_INV_SRC_ALPHA, D3D11_BLEND_DEST_ALPHA, D3D11_BLEND_INV_DEST_ALPHA };
		static const D3D11_BLEND alpha[] = { D3D11_BLEND_ZERO, D3D11_BLEND_ONE, D3D11_BLEND_SRC_ALPHA, D3D11_BLEND_INV_SRC_ALPHA, D3D11_BLEND_DEST_ALPHA, D3D11_BLEND_INV_DEST_ALPHA, D3D11_BLEND_SRC_ALPHA, D3D11_BLEND_INV_SRC_ALPHA, D3D11_BLEND_DEST_ALPHA, D3D11_BLEND_INV_DEST_ALPHA };
		static const D3D11_STENCIL_OP op[] = { D3D11_STENCIL_OP_ZERO, D3D11_STENCIL_OP_KEEP, D3D11_STENCIL_OP_REPLACE, D3D11_STENCIL_OP_INCR_SAT, D3D11_STENCIL_OP_DECR_SAT, D3D11_STENCIL_OP_INVERT, D3D11_STENCIL_OP_INCR, D3D11_STENCIL_OP_DECR };
		D3D11_BLEND_DESC bd = {}; bd.IndependentBlendEnable = TRUE;
		for (int i = 0; i < 8; ++i)
			bd.RenderTarget[i] = { p.blend_enable[i], factor[int(p.source_color_blend_factor[i])], factor[int(p.dest_color_blend_factor[i])], D3D11_BLEND_OP(int(p.color_blend_op[i])),
				alpha[int(p.source_alpha_blend_factor[i])], alpha[int(p.dest_alpha_blend_factor[i])], D3D11_BLEND_OP(int(p.alpha_blend_op[i])), p.render_target_write_mask[i] };
		check(g_dev->CreateBlendState(&bd, &s.blend), "blend state");
		D3D11_DEPTH_STENCIL_DESC dd = {}; dd.DepthFunc = D3D11_COMPARISON_ALWAYS; dd.StencilEnable = p.stencil_enable; dd.StencilReadMask = p.stencil_read_mask; dd.StencilWriteMask = p.stencil_write_mask;
		dd.FrontFace = { op[int(p.stencil_fail_op)], op[int(p.stencil_depth_fail_op)], op[int(p.stencil_pass_op)], D3D11_COMPARISON_FUNC(int(p.stencil_comparison_func) + 1) }; dd.BackFace = dd.FrontFace;
		check(g_dev->CreateDepthStencilState(&dd, &s.depth), "stencil state");
		return s;
	}

	// ---- settings
	float get(const fx::uniform &u, uint32_t c = 0) const { const uint8_t *p = globals.data() + u.offset + 4 * c; if (u.type.is_floating_point()) { float f; std::memcpy(&f, p, 4); return f; } int32_t i; std::memcpy(&i, p, 4); return float(i); }
	void set(const fx::uniform &u, float v, uint32_t c = 0) { uint8_t *p = globals.data() + u.offset + 4 * c; if (u.type.is_floating_point()) std::memcpy(p, &v, 4); else { const int32_t i = u.type.is_boolean() ? (v != 0 ? 1 : 0) : int32_t(std::lround(v)); std::memcpy(p, &i, 4); } }
	bool is_default(const fx::uniform &u) const { return std::memcmp(globals.data() + u.offset, defaults.data() + u.offset, 4 * std::max(1u, u.type.rows)) == 0; }
	std::string value_text(const fx::uniform &u) const
	{
		std::string s;
		for (uint32_t c = 0; c < std::max(1u, u.type.rows); ++c) { char t[32]; std::snprintf(t, sizeof(t), u.type.is_floating_point() ? "%.6f" : "%.0f", u.type.is_boolean() ? std::fabs(get(u, c)) : get(u, c)); s += (c ? "," : "") + std::string(t); }
		return s;
	}
	void set_text(const fx::uniform &u, const std::string &text) { std::stringstream ss(text); std::string part; for (uint32_t c = 0; c < std::max(1u, u.type.rows) && std::getline(ss, part, ','); ++c) set(u, part == "true" ? 1.0f : float(std::atof(part.c_str())), c); }

	void restart() { frame = 0; for (auto &[n, t] : tex) if (n.size()) t.clear(); for (const Tex &t : ktex) if (t.res) t.clear(); }

	void run_sources(float ms)
	{
		static std::mt19937 rng{ 1 };
		static float clock = 0; clock += ms;
		for (const fx::uniform &u : module().uniforms)
		{
			const std::string s = text_of(u.annotations, "source");
			if (s.empty()) continue;
			if (s == "frametime") set(u, ms);
			else if (s == "framecount") { if (u.type.is_boolean()) set(u, float(frame % 2)); else if (u.type.is_floating_point()) set(u, float(frame)); else std::memcpy(globals.data() + u.offset, &frame, 4); }
			else if (s == "timer") set(u, clock);
			else if (s == "random") set(u, float(std::uniform_int_distribution<int>(int(number_of(u.annotations, "min", 0)), int(number_of(u.annotations, "max", 32767)))(rng)));
			else if (s == "date") { SYSTEMTIME t; GetLocalTime(&t); const float v[4] = { float(t.wYear), float(t.wMonth), float(t.wDay), t.wHour * 3600.0f + t.wMinute * 60.0f + t.wSecond }; for (uint32_t c = 0; c < u.type.rows; ++c) set(u, v[c], c); }
			else if (s == "bufready_depth") set(u, 1);
			else if (s == "pingpong")
			{
				const float lo = number_of(u.annotations, "min", 0), hi = number_of(u.annotations, "max", 1), step = number_of(u.annotations, "step", 1); float v = get(u, 0), dir = get(u, 1) < 0 ? -1.0f : 1.0f;
				v += dir * step * ms * 0.001f; if (v >= hi) { v = hi; dir = -1; } else if (v <= lo) { v = lo; dir = 1; }
				set(u, v, 0); if (u.type.rows > 1) set(u, dir, 1);
			}
		}
	}

	ID3D11ShaderResourceView *view(const fx::sampler &s, ID3D11ShaderResourceView *depth)
	{
		for (const fx::texture &t : module().textures)
		{
			if (t.unique_name != s.texture_name) continue;
			if (t.semantic.empty()) { const FxTexture &x = tex.at(t.unique_name); return s.srgb ? x.srv_srgb.Get() : x.srv.Get(); }
			if (t.semantic == "COLOR") return s.srgb ? picture_srgb.Get() : picture.srv.Get();
			if (t.semantic == "DEPTH") return depth;
			if (t.semantic == "CRCGI_STATUS") return (b->has_manifest ? white : black).srv.Get();
			for (size_t i = 0; i < ktex.size(); ++i) if (b->manifest.textures[i].semantic == t.semantic && ktex[i].res) return ktex[i].srv.Get();
		}
		return black.srv.Get();
	}

	void run_kernels(ID3D11ShaderResourceView *depth, float ms)
	{
		const crcgi::ResolvedManifest &res = b->res;
		ID3D11UnorderedAccessView *no_uav[8] = {}; ID3D11ShaderResourceView *no_srv[128] = {};
		for (const crcgi::ConstantField &f : res.constants.fields) if (const auto u = uniform.find(f.name); u != uniform.end()) std::memcpy(settings.data() + f.offset, globals.data() + u->second->offset, 4 * f.components);
		crcgi::EngineConstants e = {};
		e.buffer_size[0] = float(b->w); e.buffer_size[1] = float(b->h); e.pixel_size[0] = 1.0f / b->w; e.pixel_size[1] = 1.0f / b->h;
		e.frame_count = frame; e.delta_time_ms = ms; e.aspect_ratio = float(b->w) / b->h; e.optimization_flags = 1;
		g_ctx->UpdateSubresource(engine_cb.Get(), 0, nullptr, &e, 0, 0); g_ctx->UpdateSubresource(settings_cb.Get(), 0, nullptr, settings.data(), 0, 0);
		ID3D11Buffer *cb[2] = { engine_cb.Get(), settings_cb.Get() }; ID3D11SamplerState *ss[3] = { fixed[0].Get(), fixed[1].Get(), fixed[2].Get() };
		g_ctx->CSSetConstantBuffers(0, 2, cb); g_ctx->CSSetSamplers(0, 3, ss);
		const auto setting = [&](std::string_view n, crcgi::ExprValue &v) {
			const auto u = uniform.find(std::string(n)); if (u == uniform.end()) return false;
			const float x = get(*u->second); v = u->second->type.is_floating_point() ? crcgi::ExprValue::from_double(x) : crcgi::ExprValue::from_int(int64_t(x)); return true; };
		for (size_t p = 0; p < res.passes.size(); ++p)
		{
			const crcgi::ResolvedPass &rp = res.passes[p];
			if (!kernels[p] || !crcgi::pass_enabled(res, rp, setting)) continue;
			ID3D11ShaderResourceView *srv[128]; std::fill(srv, srv + 128, black.srv.Get());
			srv[0] = picture.srv.Get(); srv[1] = depth; srv[2] = mask.srv.Get();
			for (size_t t = 0; t < ktex.size(); ++t) if (ktex[t].res && rp.reads[t]) srv[b->manifest.textures[t].reg] = ktex[t].srv.Get();
			ID3D11UnorderedAccessView *uav[8] = {}; for (size_t o = 0; o < rp.outputs.size() && o < 8; ++o) if (rp.outputs[o] >= 0) uav[o] = ktex[rp.outputs[o]].uav.Get();
			g_ctx->CSSetShaderResources(0, 128, no_srv); g_ctx->CSSetUnorderedAccessViews(0, 8, uav, nullptr); g_ctx->CSSetShaderResources(0, 128, srv);
			g_ctx->CSSetShader(kernels[p].Get(), nullptr, 0); g_ctx->Dispatch(rp.groups[0], rp.groups[1], rp.groups[2]);
			g_ctx->CSSetUnorderedAccessViews(0, 8, no_uav, nullptr);
			for (const int o : rp.outputs) if (o >= 0 && ktex[o].levels > 1) g_ctx->GenerateMips(ktex[o].srv.Get());
		}
		g_ctx->CSSetShaderResources(0, 128, no_srv);
	}

	// One frame: 'game' is the finished picture (rgba8), 'depth' the game's depth buffer. The result is in 'out'.
	void run(ID3D11Texture2D *game, ID3D11ShaderResourceView *depth, float ms)
	{
		++frame;
		ID3D11ShaderResourceView *no_srv[128] = {}; ID3D11UnorderedAccessView *no_uav[8] = {};
		run_sources(ms);
		g_ctx->CopyResource(out.Get(), game); g_ctx->CopyResource(picture.res.Get(), game);
		if (b->has_manifest) run_kernels(depth, ms);
		g_ctx->UpdateSubresource(globals_cb.Get(), 0, nullptr, globals.data(), 0, 0);
		g_ctx->VSSetConstantBuffers(0, 1, globals_cb.GetAddressOf()); g_ctx->PSSetConstantBuffers(0, 1, globals_cb.GetAddressOf()); g_ctx->CSSetConstantBuffers(0, 1, globals_cb.GetAddressOf());
		g_ctx->RSSetState(raster.Get()); g_ctx->IASetInputLayout(nullptr);
		bool changed = false;
		for (size_t t = 0; t < module().techniques.size(); ++t)
		{
			if (!enabled[t]) continue;
			if (stencil) g_ctx->ClearDepthStencilView(stencil.Get(), D3D11_CLEAR_STENCIL, 0, 0);
			for (size_t i = 0; i < module().techniques[t].passes.size(); ++i)
			{
				const fx::pass &p = module().techniques[t].passes[i]; const PassState &s = states[t][i];
				if (changed) { g_ctx->CopyResource(picture.res.Get(), out.Get()); changed = false; }
				ID3D11ShaderResourceView *srv[128] = {}; ID3D11SamplerState *smp[16] = {};
				for (const fx::texture_binding &x : p.texture_bindings) if (x.entry_point_binding < 128) srv[x.entry_point_binding] = view(module().samplers[x.index], depth);
				for (const fx::sampler_binding &x : p.sampler_bindings) if (x.entry_point_binding < 16) smp[x.entry_point_binding] = sampler(x.index);
				if (!p.cs_entry_point.empty())
				{
					ID3D11UnorderedAccessView *uav[8] = {};
					for (size_t k = 0; k < p.storage_bindings.size(); ++k) if (p.storage_bindings[k].entry_point_binding < 8) uav[p.storage_bindings[k].entry_point_binding] = s.uavs[k].Get();
					g_ctx->CSSetShaderResources(0, 128, srv); g_ctx->CSSetSamplers(0, 16, smp); g_ctx->CSSetUnorderedAccessViews(0, 8, uav, nullptr);
					g_ctx->CSSetShader(cs.at(p.cs_entry_point).Get(), nullptr, 0); g_ctx->Dispatch(p.viewport_width, p.viewport_height, p.viewport_dispatch_z);
					g_ctx->CSSetUnorderedAccessViews(0, 8, no_uav, nullptr); g_ctx->CSSetShaderResources(0, 128, no_srv);
					if (p.generate_mipmaps) for (const fx::storage_binding &x : p.storage_bindings) tex.at(module().storages[x.index].texture_name).mips();
					continue;
				}
				ID3D11RenderTargetView *rt[8] = {}; UINT n = 0, w = b->w, h = b->h;
				const bool screen = p.render_target_names[0].empty();
				if (screen) rt[n++] = (p.srgb_write_enable ? out_srgb : out_rtv).Get();
				else for (; n < 8 && !p.render_target_names[n].empty(); ++n) { const FxTexture &x = tex.at(p.render_target_names[n]); w = x.w; h = x.h; rt[n] = (p.srgb_write_enable ? x.rtv_srgb : x.rtv).Get(); }
				g_ctx->OMSetRenderTargets(n, rt, p.stencil_enable && w == b->w && h == b->h ? stencil.Get() : nullptr);
				if (p.clear_render_targets) { const float z[4] = {}; for (UINT k = 0; k < n; ++k) g_ctx->ClearRenderTargetView(rt[k], z); }
				const D3D11_VIEWPORT vp = { 0, 0, float(p.viewport_width ? p.viewport_width : w), float(p.viewport_height ? p.viewport_height : h), 0, 1 };
				g_ctx->RSSetViewports(1, &vp); g_ctx->OMSetBlendState(s.blend.Get(), nullptr, 0xFFFFFFFF); g_ctx->OMSetDepthStencilState(s.depth.Get(), p.stencil_reference_value);
				g_ctx->VSSetShaderResources(0, 128, srv); g_ctx->PSSetShaderResources(0, 128, srv); g_ctx->VSSetSamplers(0, 16, smp); g_ctx->PSSetSamplers(0, 16, smp);
				g_ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY(int(p.topology)));
				g_ctx->VSSetShader(vs.at(p.vs_entry_point).Get(), nullptr, 0); g_ctx->PSSetShader(ps.at(p.ps_entry_point).Get(), nullptr, 0);
				g_ctx->Draw(p.num_vertices, 0);
				g_ctx->OMSetRenderTargets(0, nullptr, nullptr); g_ctx->VSSetShaderResources(0, 128, no_srv); g_ctx->PSSetShaderResources(0, 128, no_srv);
				if (screen) changed = true;
				else if (p.generate_mipmaps) for (UINT k = 0; k < n; ++k) tex.at(p.render_target_names[k]).mips();
			}
		}
		g_ctx->OMSetBlendState(nullptr, nullptr, 0xFFFFFFFF); g_ctx->OMSetDepthStencilState(nullptr, 0);
		for (size_t i = 0; i < ktex.size(); ++i) if (b->res.textures[i].exists && b->res.textures[i].is_history) std::swap(ktex[i], ktex[b->res.textures[i].history_partner]);
	}
};

// ---- presets, as ReShade writes them: a section per effect file, and the definitions the preset was made with
struct Preset
{
	std::map<std::string, std::map<std::string, std::string>> sections;
	bool load(const fs::path &p)
	{
		std::ifstream f(p); if (!f) return false;
		std::string line, section;
		while (std::getline(f, line))
		{
			while (!line.empty() && (line.back() == '\r' || line.back() == ' ')) line.pop_back();
			if (line.size() > 1 && line[0] == '[') { section = line.substr(1, line.find(']') - 1); continue; }
			const size_t e = line.find('='); if (e != std::string::npos && line[0] != ';') sections[section][line.substr(0, e)] = line.substr(e + 1);
		}
		return true;
	}
	void definitions(const std::string &effect, std::map<std::string, std::string> &out) const
	{
		for (const std::string &s : { std::string(), effect })
			if (const auto it = sections.find(s); it != sections.end())
				if (const auto d = it->second.find("PreprocessorDefinitions"); d != it->second.end())
				{ std::stringstream ss(d->second); std::string x; while (std::getline(ss, x, ',')) if (const size_t e = x.find('='); e != std::string::npos) out[x.substr(0, e)] = x.substr(e + 1); }
	}
	static bool save(const fs::path &p, const Effect &e)
	{
		std::ofstream f(p, std::ios::binary); const std::string name = e.b->file.filename().string();
		std::string techniques, defs;
		for (size_t i = 0; i < e.enabled.size(); ++i) if (e.enabled[i]) techniques += (techniques.empty() ? "" : ",") + e.module().techniques[i].name + "@" + name;
		for (const auto &[n, v] : e.b->defines) defs += (defs.empty() ? "" : ",") + n + "=" + v;
		f << "Techniques=" << techniques << "\r\n\r\n[" << name << "]\r\n";
		if (!defs.empty()) f << "PreprocessorDefinitions=" << defs << "\r\n";
		for (const fx::uniform &u : e.module().uniforms) if (text_of(u.annotations, "source").empty()) f << u.name << "=" << e.value_text(u) << "\r\n";
		return bool(f);
	}
};

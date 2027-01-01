// CRCGI Compute Offload: types and helpers shared by every module. No ReShade or platform headers here, so the manifest code and the
// tests build on any OS.
#pragma once

#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <string>
#include <string_view>
#include <vector>

namespace crcgi
{
	inline constexpr const char *kAddonName = "CRCGI v5.0 Compute Offload";
	inline constexpr const char *kAddonVersion = "v5.0";
#ifndef CRCGI_RESHADE_REVISION
#define CRCGI_RESHADE_REVISION "unknown"                // set by the build (the ReShade checkout's commit)
#endif
	inline constexpr const char *kOverlayTitle = "CRCGI v5.0 - Compute Offload & Shader Exclusion";

	// The effect's linear depth (R32F, effect resolution), which Automatic Depth Setup reads back.
	inline constexpr const char *kDepthTexture = "CRCGIV50_GeoZ";

	// Graphics API of the game, as the add-on sees it (device->get_api()).
	enum class GraphicsApi : uint8_t
	{
		unsupported,   // Direct3D 9 and 10 (no compute through ReShade; DXVK turns them into Vulkan); the effect shows its warning
		d3d11,
		d3d12,
		vulkan,
		opengl,        // OpenGL 4.3 or newer (compute shaders)
	};

	// How kernels are compiled for that API.
	enum class ShaderTarget : uint8_t
	{
		dxbc_cs_5_0,   // Direct3D 11, and Direct3D 12 without dxcompiler.dll: d3dcompiler_47, group-shared reductions
		dxil_cs_6_0,   // Direct3D 12 with dxcompiler.dll + dxil.dll next to the add-on: wave intrinsics
		spirv_1_3,     // Vulkan 1.1: glslang (built in), wave intrinsics
		glsl_430,      // OpenGL 4.3: glslang to SPIR-V, then SPIRV-Cross to GLSL (both built in); group-shared reductions
	};

	inline const char *to_string(GraphicsApi api)
	{
		switch (api)
		{
		case GraphicsApi::d3d11: return "DirectX 11";
		case GraphicsApi::d3d12: return "DirectX 12";
		case GraphicsApi::vulkan: return "Vulkan";
		case GraphicsApi::opengl: return "OpenGL";
		default: return "unsupported";
		}
	}
	inline const char *to_string(ShaderTarget t)
	{
		switch (t)
		{
		case ShaderTarget::dxbc_cs_5_0: return "DXBC cs_5_0";
		case ShaderTarget::dxil_cs_6_0: return "DXIL cs_6_0 (wave intrinsics)";
		case ShaderTarget::glsl_430: return "GLSL 4.30";
		default: return "SPIR-V 1.3 (wave intrinsics)";
		}
	}

	// Texture formats a manifest may declare.
	enum class TexFormat : uint8_t
	{
		unknown, r8, rg8, rgba8, r16f, rg16f, rgba16f, r32f, rg32f, rgba32f, rgb10a2,
	};

	struct TexFormatInfo
	{
		TexFormat format;
		const char *manifest_name;   // as written in a manifest (the ReShade FX name)
		const char *spirv_name;      // glslang / DXC storage image format of a kernel output
		uint32_t bytes_per_texel;
	};

	inline constexpr TexFormatInfo kTexFormats[] = {
		{ TexFormat::r8, "R8", "r8", 1 },
		{ TexFormat::rg8, "RG8", "rg8", 2 },
		{ TexFormat::rgba8, "RGBA8", "rgba8", 4 },
		{ TexFormat::r16f, "R16F", "r16f", 2 },
		{ TexFormat::rg16f, "RG16F", "rg16f", 4 },
		{ TexFormat::rgba16f, "RGBA16F", "rgba16f", 8 },
		{ TexFormat::r32f, "R32F", "r32f", 4 },
		{ TexFormat::rg32f, "RG32F", "rg32f", 8 },
		{ TexFormat::rgba32f, "RGBA32F", "rgba32f", 16 },
		{ TexFormat::rgb10a2, "RGB10A2", "rgb10a2", 4 },
	};

	inline const TexFormatInfo *find_format(std::string_view manifest_name)
	{
		for (const TexFormatInfo &f : kTexFormats)
			if (manifest_name == f.manifest_name)
				return &f;
		return nullptr;
	}
	inline const TexFormatInfo &format_info(TexFormat format)
	{
		for (const TexFormatInfo &f : kTexFormats)
			if (f.format == format)
				return f;
		return kTexFormats[2];
	}

	// Register layout of every kernel (CRCGI_Compute.hlsl and any other manifest's compute file). Direct3D uses the registers. Vulkan
	// uses two descriptor sets, one per pipeline layout parameter: set 0 holds the constants, textures and outputs at the bindings below
	// (glslang shifts each register class by its base), set 1 the samplers (register(sN, space1) in SPIR-V builds).
	inline constexpr uint32_t kEngineConstantsRegister = 0;    // b0
	inline constexpr uint32_t kSettingsConstantsRegister = 1;  // b1
	inline constexpr uint32_t kSamplerCount = 3;               // s0 point, s1 linear, s2 linear with nearest mip; all clamp
	inline constexpr uint32_t kMaxShaderResources = 128;       // t0 picture, t1 depth, t2 UI mask, t3.. manifest textures
	inline constexpr uint32_t kMaxOutputs = 7;                 // u0..u6
	inline constexpr uint32_t kFirstManifestRegister = 3;
	inline constexpr uint32_t kVkBindingConstants = 0;         // set 0: b0 -> 0, b1 -> 1
	inline constexpr uint32_t kVkBindingTextures = 8;          // set 0: t0..t127 -> 8..135
	inline constexpr uint32_t kVkBindingOutputs = 136;         // set 0: u0..u6 -> 136..142
	inline constexpr uint32_t kVkBindingSamplers = 0;          // set 1: s0..s2 -> 0..2
	// Direct3D 11 and 12 take one descriptor type per pipeline layout parameter (Direct3D 11 cannot mix types in one parameter):
	//   Direct3D 11: 0 = b0..b1, 1 = t0..t127, 2 = u0..u6, 3 = s0..s2 (all pushed: the context binds slots directly)
	//   Direct3D 12: 0 = b0, 1 = b1 (root constant buffers: no descriptors), 2 = a table of t0, t2..t127 and u0..u6, 3 = a table of
	//                s0..s2, 4 = a table of t1 alone (the depth view can change every frame; it must not cost a table per pass)
	// Direct3D 12 never pushes texture descriptors: ReShade pushes them into a small ring that is reused while the GPU may still read
	// it, which overwrites the descriptors of everything else ReShade draws (its own overlay too). Tables are allocated once instead.
	inline constexpr uint32_t kD3D11ParamConstants = 0, kD3D11ParamTextures = 1, kD3D11ParamOutputs = 2, kD3D11ParamSamplers = 3;
	inline constexpr uint32_t kD3D12ParamEngine = 0, kD3D12ParamSettings = 1, kD3D12ParamViews = 2, kD3D12ParamSamplers = 3, kD3D12ParamDepth = 4;
	inline constexpr uint32_t kD3D12TableOutputs = kMaxShaderResources - 1;  // the view table: t0, t2..t127 at 0..126, u0..u6 at 127..133
	// OpenGL binds textures together with a sampler, on texture units. The GLSL of a kernel samples each texture and sampler pair it
	// uses through its own unit 0, 1, 2 ... (SPIRV-Cross combines them); the kernel's first line lists the pairs, which the add-on
	// binds per pass: "// CRCGI-GL-UNITS unit:t-register:s-register ...". Constants are uniform buffers 0 and 1, outputs image units
	// 0..6. Layout parameters: 0 = b0..b1, 1 = the texture units, 2 = u0..u6 (all pushed: the context binds units directly).
	inline constexpr uint32_t kGLParamConstants = 0, kGLParamUnits = 1, kGLParamOutputs = 2;
	// Units one kernel may list. The cascade kernels list up to 40 (their shared functions pick the probe tables of a level at run time,
	// and every level's tables are named); a GL driver counts only the ones still read after it inlines the level, which is a constant
	// per kernel, so about 20. OpenGL 4.3 guarantees 96 combined units, so every listed binding is valid either way.
	inline constexpr uint32_t kGLMaxUnits = 48;
	inline constexpr const char *kGLUnitsTag = "// CRCGI-GL-UNITS";

	struct GLTextureUnit
	{
		uint32_t unit = 0;
		uint32_t texture = 0;      // t register
		uint32_t sampler = 0;      // s register
	};

	// The unit list at the start of an OpenGL kernel (empty for any other code).
	inline std::vector<GLTextureUnit> parse_gl_units(const uint8_t *code, size_t size)
	{
		std::vector<GLTextureUnit> units;
		const std::string_view text(reinterpret_cast<const char *>(code), size);
		const std::string_view tag(kGLUnitsTag);
		if (text.substr(0, tag.size()) != tag)
			return units;
		const size_t end = text.find('\n');
		std::string_view line = text.substr(tag.size(), end == std::string_view::npos ? std::string_view::npos : end - tag.size());
		while (!line.empty())
		{
			while (!line.empty() && line.front() == ' ')
				line.remove_prefix(1);
			if (line.empty())
				break;
			GLTextureUnit u;
			uint32_t *field[3] = { &u.unit, &u.texture, &u.sampler };
			for (int f = 0; f < 3 && !line.empty(); ++f)
			{
				uint32_t v = 0;
				while (!line.empty() && line.front() >= '0' && line.front() <= '9')
				{
					v = v * 10 + static_cast<uint32_t>(line.front() - '0');
					line.remove_prefix(1);
				}
				*field[f] = v;
				if (!line.empty() && line.front() == ':')
					line.remove_prefix(1);
			}
			units.push_back(u);
		}
		return units;
	}

	// Engine values every kernel gets in b0 (cbuffer CRCGI_Engine).
	inline constexpr uint32_t kGICheckerboarding = 1u;
	// Bit 2 (2u) was the v3.3 shadow checkerboarding; the v5.0 occlusion has no ray subsets to alternate, so it is unused.
	inline constexpr uint32_t kGroupPasses = 4u;               // one barrier per group of independent passes (always on)
	inline constexpr uint32_t kBuiltInSettings = 8u;           // CPU offload: kernels with the current settings built in (add-on only)
	inline constexpr uint32_t kDefaultOptimizations = kGICheckerboarding | kGroupPasses;

	struct EngineConstants
	{
		float buffer_size[2];
		float pixel_size[2];
		int32_t frame_count;
		float delta_time_ms;
		float aspect_ratio;
		uint32_t ui_mask_flags;     // bit 0: excluded UI does not emit light, bits 1-4: capture pairs, 5-8: fog pairs, 9: fog coverage in the mask
		uint32_t optimization_flags;
		// The For Nerds tab's pass inspector (only its kernel reads these; the effect's kernels declare the fields above only).
		float inspect_scale;
		float inspect_bias;
		uint32_t inspect_channel;   // 0 rgb, 1 r, 2 g, 3 b, 4 a, 5 false colour of r, 6 octahedral normal in rg (-1..1), 7 the same in 0..1
		uint32_t inspect_pad;
	};
	static_assert(sizeof(EngineConstants) == 52, "b0 layout");

	inline constexpr uint64_t fnv1a64(const void *data, size_t size, uint64_t hash = 0xCBF29CE484222325ull)
	{
		const uint8_t *p = static_cast<const uint8_t *>(data);
		for (size_t i = 0; i < size; ++i)
		{
			hash ^= p[i];
			hash *= 0x100000001B3ull;
		}
		return hash;
	}
	inline uint64_t fnv1a64_str(std::string_view s, uint64_t hash = 0xCBF29CE484222325ull)
	{
		return fnv1a64(s.data(), s.size(), hash);
	}

	inline constexpr uint32_t div_round_up(uint32_t a, uint32_t b) { return (a + b - 1) / b; }
	inline constexpr uint32_t align_up(uint32_t a, uint32_t b) { return div_round_up(a, b) * b; }

	inline std::string trim(std::string_view s)
	{
		size_t a = 0, b = s.size();
		while (a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r' || s[a] == '\n'))
			++a;
		while (b > a && (s[b - 1] == ' ' || s[b - 1] == '\t' || s[b - 1] == '\r' || s[b - 1] == '\n'))
			--b;
		return std::string(s.substr(a, b - a));
	}

	// A path as UTF-8 (std::filesystem::path::u8string returns std::u8string in C++20).
	inline std::string utf8(const std::filesystem::path &p)
	{
		const auto s = p.u8string();
		return std::string(s.begin(), s.end());
	}

	// A path from UTF-8 text (std::filesystem::u8path is deprecated in C++20).
	inline std::filesystem::path path_from_utf8(std::string_view s)
	{
		return std::filesystem::path(std::u8string(s.begin(), s.end()));
	}

	inline std::string hex64(uint64_t v)
	{
		static const char digits[] = "0123456789ABCDEF";
		std::string s(16, '0');
		for (int i = 15; i >= 0; --i, v >>= 4)
			s[i] = digits[v & 0xF];
		return s;
	}

	// Frame rate after adding 'gpu_ms' of GPU work to a frame that ran at 'base_fps'.
	inline double fps_after(double base_fps, double gpu_ms)
	{
		if (base_fps <= 0.0)
			return 0.0;
		return 1000.0 / ((1000.0 / base_fps) + gpu_ms);
	}
}

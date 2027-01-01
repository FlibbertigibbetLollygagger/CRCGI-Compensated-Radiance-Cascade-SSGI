// CRCGI Compute Offload: *.compute.ini manifests. A manifest lets an effect hand passes to the add-on without any C++:
//
//   [Shader]          TargetFX (the .fx it serves), Technique (the compute runs right before it), ComputeFile (HLSL next to the
//                     manifest), EnableMacro (defined to 1 once the add-on can run the manifest), Version
//   [Preprocessor]    NAME = default. Read from ReShade on every reload (the default is used when ReShade does not define it); passed
//                     to the kernels as #defines and usable in every expression
//   [Derived]         NAME = expression: integer macros computed from the above, in order (texture sizes)
//   [ConstantBuffer]  NAME = type (bool, int, uint, float, float2 ... float4, int2 ...): the effect's uniforms, read every frame and
//                     packed with HLSL rules into register(b1)
//   [Texture.NAME]    Register (tN of the kernels), Width, Height (expressions), Format, MipLevels, Semantic (bound to the effect),
//                     HistoryOf = OTHER (this texture is OTHER's previous frame: two textures swapped each frame), Condition
//   [Pass.NAME]       Kernel, DispatchX/Y/Z (thread-group counts, expressions), SRVs (* = every texture the pass does not write, a
//                     comma list, or - for none), UAV0..UAV6 (+ UAVn.Condition), Condition (static over macros, or per frame when it names a
//                     uniform; several are ANDed). Async is accepted and ignored (one queue).
//
// Every kernel also gets b0 (engine values), s0..s2 (samplers), t0 (the picture), t1 (depth) and t2 (UI mask): see AddonTypes.hpp.
#pragma once

#include "../Core/AddonTypes.hpp"
#include "../Core/ExprEval.hpp"

#include <filesystem>
#include <map>
#include <string>
#include <vector>

namespace crcgi
{
	struct ManifestTexture
	{
		std::string name;
		uint32_t reg = 0;
		std::string width = "1", height = "1", format = "RGBA8", mip_levels = "1";
		std::string condition, semantic, history_of;
	};

	struct ManifestOutput
	{
		std::string texture;
		std::string condition;
	};

	struct ManifestPass
	{
		std::string name, kernel;
		std::string dispatch[3] = { "1", "1", "1" };
		bool srvs_all = true;
		std::vector<std::string> srvs;
		std::vector<ManifestOutput> uavs;
		std::vector<std::string> conditions;
	};

	struct ManifestUniform
	{
		std::string name;
		std::string type;      // bool, int, uint, float, or a vector of those (float3 ...)
	};

	using UniformDefaults = std::map<std::string, std::string, std::less<>>;

	struct Manifest
	{
		std::filesystem::path path;
		std::string target_fx, technique, compute_file, enable_macro, version;
		std::vector<std::pair<std::string, std::string>> preprocessor;   // name, default
		std::vector<std::pair<std::string, std::string>> derived;        // name, expression
		std::vector<ManifestUniform> constants;
		UniformDefaults uniform_defaults;
		std::vector<ManifestTexture> textures;
		std::vector<ManifestPass> passes;
	};

	// Reads and checks a manifest. 'error' names the file, section and key of the first problem.
	bool load_manifest(const std::filesystem::path &path, Manifest &out, std::string &error);

	// One field of the packed settings buffer.
	struct ConstantField
	{
		std::string name;
		char base = 'f';          // 'b' bool, 'i' int, 'u' uint, 'f' float
		uint32_t components = 1;
		uint32_t offset = 0;      // bytes
	};

	struct ConstantLayout
	{
		std::vector<ConstantField> fields;
		uint32_t size = 0;        // multiple of 16
	};

	// HLSL constant buffer packing: each scalar or vector follows the previous one unless it would cross a 16-byte boundary.
	bool layout_constants(const std::vector<ManifestUniform> &uniforms, ConstantLayout &out, std::string &error);

	// The kernel source with the settings buffer replaced by constants holding the values in 'settings' (packed as 'layout'): the compiler
	// then does all the maths that depends on settings alone. False (and 'error') when a value cannot be written as a constant.
	bool build_in_settings(const std::string &source, const ConstantLayout &layout, const std::vector<uint8_t> &settings, std::string &out, std::string &error);

	bool pack_preset_constants(const std::filesystem::path &preset, const Manifest &manifest,
		const ConstantLayout &layout, std::vector<uint8_t> &settings, std::string &error);

	// The manifest for one set of preprocessor values and one screen size.
	struct ResolvedTexture
	{
		const ManifestTexture *src = nullptr;
		bool exists = true;
		uint32_t width = 1, height = 1, levels = 1;
		TexFormat format = TexFormat::rgba8;
		int history_partner = -1;      // index of the texture this one swaps with (both directions)
		bool is_history = false;       // this one is the previous frame
	};

	struct ResolvedPass
	{
		const ManifestPass *src = nullptr;
		bool exists = true;
		uint32_t groups[3] = { 1, 1, 1 };
		std::vector<int> outputs;                 // texture indices, u0 upwards
		std::vector<std::string> runtime_conditions;
		std::vector<bool> reads;                  // per texture: bound as a shader resource
	};

	struct ResolvedManifest
	{
		uint32_t width = 0, height = 0;
		std::vector<std::pair<std::string, std::string>> defines;   // what the kernels are compiled with (BUFFER_* included)
		std::map<std::string, ExprValue, std::less<>> macros;
		std::vector<ResolvedTexture> textures;
		std::vector<ResolvedPass> passes;
		ConstantLayout constants;
		uint64_t compile_key = 0;                 // hash of the compute file and the defines: equal key = kernels need no recompile
	};

	// 'definition' returns ReShade's value of a preprocessor definition (false = not defined there).
	using DefinitionLookup = std::function<bool(const std::string &name, std::string &value)>;

	bool resolve_manifest(const Manifest &m, const std::string &compute_source, uint32_t width, uint32_t height,
		const DefinitionLookup &definition, ResolvedManifest &out, std::string &error);

	// Evaluates a pass's per-frame conditions with the current settings ('uniform' reads one by name).
	bool pass_enabled(const ResolvedManifest &r, const ResolvedPass &p, const std::function<bool(std::string_view, ExprValue &)> &uniform);

	// Finds every *.compute.ini in the given folders (sorted by name; missing folders are skipped).
	std::vector<std::filesystem::path> find_manifests(const std::vector<std::filesystem::path> &folders);
}

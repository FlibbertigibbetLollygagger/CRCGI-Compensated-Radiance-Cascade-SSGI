// CRCGI Compute Offload: compiles manifest kernels at run time, so they always match the effect's preprocessor definitions.
//   DirectX 11:  d3dcompiler_47.dll (part of Windows), cs_5_0 DXBC
//   DirectX 12:  dxcompiler.dll + dxil.dll next to the add-on -> cs_6_0 DXIL with wave intrinsics; otherwise cs_5_0 DXBC
//   Vulkan:      glslang, built into the add-on -> SPIR-V 1.3 (Vulkan 1.1) with wave intrinsics
//   OpenGL:      glslang -> SPIR-V, then SPIRV-Cross (built in) -> GLSL 4.30 with combined texture units (see kGLUnitsTag)
// Results are cached on disk by a hash of the source, the entry point, the defines and the target, so a reload with unchanged
// definitions loads instead of compiling.
#pragma once

#include "../Core/AddonTypes.hpp"
#include "../Manifest/ManifestLoader.hpp"

#include <atomic>
#include <filesystem>
#include <memory>
#include <string>
#include <utility>
#include <vector>

namespace crcgi
{
	struct KernelRequest
	{
		std::string entry;
		std::vector<TexFormat> output_formats;     // u0.. (SPIR-V needs each storage image's format)
	};

	struct CompiledKernel
	{
		std::string entry;
		std::vector<uint8_t> code;
		bool from_cache = false;
	};

	class ShaderCompiler
	{
	public:
		ShaderCompiler();
		~ShaderCompiler();
		ShaderCompiler(const ShaderCompiler &) = delete;
		ShaderCompiler &operator=(const ShaderCompiler &) = delete;

		// Chooses the target for the API and loads its compiler. 'addon_dir' is where dxcompiler.dll / dxil.dll are looked for.
		bool initialize(GraphicsApi api, const std::filesystem::path &addon_dir, const std::filesystem::path &cache_dir, std::string &log);
		ShaderTarget target() const { return _target; }
		std::string description() const;

		// Compiles every kernel (in parallel). 'defines' are the resolved manifest's; the target's own are added here. 'layout' is the
		// settings buffer the add-on packs: the compiled offsets are checked against it, so a mismatch is an error, never wrong values.
		static unsigned compile_workers(size_t kernel_count);   // kernels compiled at once (address space, memory, cores)
		// 'max_workers' 0 = compile_workers(); 'cancel' (optional) stops it between kernels (a background compile, run at a lower
		// thread priority). 'cache_folder' (optional): a folder of the cache for kernels that go out of date (settings built in); only the
		// newest files are kept there. A kernel that fails is left without code; the others are still returned.
		bool compile_all(const std::string &source, const std::string &source_name, const std::vector<std::pair<std::string, std::string>> &defines,
			const std::vector<KernelRequest> &kernels, const ConstantLayout &layout, std::vector<CompiledKernel> &out, std::string &log,
			unsigned max_workers = 0, const std::atomic<bool> *cancel = nullptr, const std::string &cache_folder = {}) const;

	private:
		bool compile_one(const std::string &source, const std::string &source_name, const std::vector<std::pair<std::string, std::string>> &defines,
			const KernelRequest &k, const ConstantLayout &layout, bool check_layout, const std::string &cache_folder, CompiledKernel &out, std::string &log) const;
		bool compile_dxbc(const std::string &source, const std::string &name, const std::string &entry,
			const std::vector<std::pair<std::string, std::string>> &defines, const ConstantLayout &layout, bool check_layout, std::vector<uint8_t> &code, std::string &log) const;
		bool compile_dxil(const std::string &source, const std::string &name, const std::string &entry,
			const std::vector<std::pair<std::string, std::string>> &defines, std::vector<uint8_t> &code, std::string &log) const;
		bool compile_spirv(const std::string &source, const std::string &name, const std::string &entry,
			const std::vector<std::pair<std::string, std::string>> &defines, const ConstantLayout &layout, bool check_layout, std::vector<uint8_t> &code, std::string &log) const;
		bool compile_glsl(const std::string &source, const std::string &name, const std::string &entry,
			const std::vector<std::pair<std::string, std::string>> &defines, const ConstantLayout &layout, bool check_layout, std::vector<uint8_t> &code, std::string &log) const;

		ShaderTarget _target = ShaderTarget::dxbc_cs_5_0;
		std::filesystem::path _cache_dir;
		struct Native;
		std::unique_ptr<Native> _native;
	};
}

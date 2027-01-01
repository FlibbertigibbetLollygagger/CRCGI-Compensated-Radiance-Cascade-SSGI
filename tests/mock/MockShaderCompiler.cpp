// The kernel compiler of the binding test: every kernel "compiles" to its entry point's name, which the mock pipeline keeps. The binding
// test checks what the add-on binds and records, not the kernels (ParityTest and tools/shader-check compile and run those).
#include "../../addon/Compute/ShaderCompiler.hpp"

#include <map>

// What each source was last compiled with (by source name), for the test to check (BUFFER_COLOR_SPACE and the preview's color space).
std::map<std::string, std::vector<std::pair<std::string, std::string>>> g_mock_compiled_defines;

namespace crcgi
{
	struct ShaderCompiler::Native {};

	ShaderCompiler::ShaderCompiler() : _native(std::make_unique<Native>()) {}
	ShaderCompiler::~ShaderCompiler() = default;

	bool ShaderCompiler::initialize(GraphicsApi api, const std::filesystem::path &, const std::filesystem::path &cache_dir, std::string &)
	{
		_target = api == GraphicsApi::vulkan ? ShaderTarget::spirv_1_3 : api == GraphicsApi::d3d12 ? ShaderTarget::dxil_cs_6_0 :
			api == GraphicsApi::opengl ? ShaderTarget::glsl_430 : ShaderTarget::dxbc_cs_5_0;
		_cache_dir = cache_dir;
		return true;
	}

	std::string ShaderCompiler::description() const { return "test stub"; }

	bool ShaderCompiler::compile_all(const std::string &, const std::string &source_name, const std::vector<std::pair<std::string, std::string>> &defines,
		const std::vector<KernelRequest> &kernels, const ConstantLayout &, std::vector<CompiledKernel> &out, std::string &, unsigned,
		const std::atomic<bool> *, const std::string &cache_folder) const
	{
		if (cache_folder.empty())                                // (kernels with settings built in are compiled on another thread)
			g_mock_compiled_defines[source_name] = defines;
		out.clear();
		for (const KernelRequest &k : kernels)
		{
			CompiledKernel c;
			c.entry = k.entry;
			// OpenGL: a unit list like the real compiler's (the picture, depth, the UI mask and two manifest textures, every sampler).
			const std::string text = (_target == ShaderTarget::glsl_430 ? std::string(kGLUnitsTag) + " 0:0:1 1:1:1 2:2:0 3:3:0 4:4:2\n" : std::string()) + k.entry;
			c.code.assign(text.begin(), text.end());
			c.code.push_back(0);
			out.push_back(std::move(c));
		}
		return true;
	}
}

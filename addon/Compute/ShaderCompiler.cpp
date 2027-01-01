// CRCGI Compute Offload: run-time kernel compiler (targets in ShaderCompiler.hpp).
#include "ShaderCompiler.hpp"

#include <algorithm>
#include <atomic>
#include <fstream>
#include <mutex>
#include <new>
#include <set>
#include <thread>

#ifdef _WIN32
#include <windows.h>
#include <d3dcompiler.h>
#include <d3d11shader.h>
#include <dxcapi.h>
#endif

#if __has_include(<glslang/SPIRV/GlslangToSpv.h>)
#include <glslang/SPIRV/GlslangToSpv.h>
#else
#include <SPIRV/GlslangToSpv.h>
#endif
#include <glslang/Public/ResourceLimits.h>
#include <glslang/Public/ShaderLang.h>
#include <spirv_glsl.hpp>

namespace crcgi
{
	struct ShaderCompiler::Native
	{
#ifdef _WIN32
		HMODULE d3dcompiler = nullptr;
		pD3DCompile d3d_compile = nullptr;
		using PFN_D3DReflect = HRESULT(WINAPI *)(LPCVOID, SIZE_T, REFIID, void **);
		PFN_D3DReflect d3d_reflect = nullptr;
		HMODULE dxcompiler = nullptr;
		HMODULE dxil = nullptr;
		DxcCreateInstanceProc dxc_create = nullptr;
#endif
		bool glslang_ready = false;
	};

	namespace
	{
		// glslang's process-wide state is set up and torn down by one compiler at a time (a device created while another one is being
		// destroyed, as DXVK and some launchers do, must not race on it).
		std::mutex g_glslang_mutex;
		int g_glslang_users = 0;

		bool glslang_acquire()
		{
			std::lock_guard<std::mutex> lock(g_glslang_mutex);
			if (g_glslang_users == 0 && !glslang::InitializeProcess())
				return false;
			++g_glslang_users;
			return true;
		}

		void glslang_release()
		{
			std::lock_guard<std::mutex> lock(g_glslang_mutex);
			if (g_glslang_users > 0 && --g_glslang_users == 0)
				glslang::FinalizeProcess();
		}

		// Definitions that only choose which settings the effect shows: the kernels never read them, so they stay out of the cache key
		// (switching the User Control Level loads every kernel from the cache instead of compiling it again).
		bool ui_only_definition(const std::string &name)
		{
			return name == "CRCGI_ADVANCED_SETTINGS" || name == "CRCGI_EXPERT_MODE";
		}

		// Wine and Proton (DXVK, vkd3d-proton): their memory reports are less reliable and a 32-bit prefix has little address space.
		bool running_on_wine()
		{
#ifdef _WIN32
			const HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
			return ntdll != nullptr && GetProcAddress(ntdll, "wine_get_version") != nullptr;
#else
			return false;
#endif
		}

		std::string defines_text(const std::vector<std::pair<std::string, std::string>> &defines)
		{
			std::string s;
			for (const auto &[n, v] : defines)
				s += "#define " + n + " " + v + "\n";
			return s;
		}

		bool read_file(const std::filesystem::path &p, std::vector<uint8_t> &out)
		{
			std::ifstream f(p, std::ios::binary);
			if (!f)
				return false;
			out.assign(std::istreambuf_iterator<char>(f), std::istreambuf_iterator<char>());
			return !out.empty();
		}

		void write_file_atomic(const std::filesystem::path &p, const std::vector<uint8_t> &data)
		{
			std::error_code ec;
			std::filesystem::create_directories(p.parent_path(), ec);
			const std::filesystem::path tmp = p.string() + ".tmp" + std::to_string(std::hash<std::thread::id>()(std::this_thread::get_id()));
			{
				std::ofstream f(tmp, std::ios::binary | std::ios::trunc);
				if (!f)
					return;
				f.write(reinterpret_cast<const char *>(data.data()), static_cast<std::streamsize>(data.size()));
				if (!f)
					return;
			}
			std::filesystem::rename(tmp, p, ec);
			if (ec)
				std::filesystem::remove(tmp, ec);
		}
	}

	// Files kept of a cache folder that goes out of date: about five sets of kernels.
	constexpr size_t kKeptKernels = 250;

	static void keep_newest(const std::filesystem::path &folder, size_t count)
	{
		std::error_code ec;
		std::vector<std::pair<std::filesystem::file_time_type, std::filesystem::path>> files;
		for (std::filesystem::directory_iterator it(folder, ec), end; !ec && it != end; it.increment(ec))
			if (it->path().extension() == ".bin")
			{
				std::error_code te;
				const auto time = it->last_write_time(te);
				if (!te)
					files.emplace_back(time, it->path());
			}
		if (files.size() <= count)
			return;
		std::sort(files.begin(), files.end(), [](const auto &a, const auto &b) { return a.first > b.first; });
		for (size_t i = count; i < files.size(); ++i)
			std::filesystem::remove(files[i].second, ec);
	}

	ShaderCompiler::ShaderCompiler() : _native(std::make_unique<Native>())
	{
	}

	ShaderCompiler::~ShaderCompiler()
	{
		if (_native->glslang_ready)
			glslang_release();
#ifdef _WIN32
		if (_native->dxil) FreeLibrary(_native->dxil);
		if (_native->dxcompiler) FreeLibrary(_native->dxcompiler);
		if (_native->d3dcompiler) FreeLibrary(_native->d3dcompiler);
#endif
	}

	bool ShaderCompiler::initialize(GraphicsApi api, const std::filesystem::path &addon_dir, const std::filesystem::path &cache_dir, std::string &log)
	{
		_cache_dir = cache_dir;
		(void)addon_dir;
		if (api == GraphicsApi::vulkan || api == GraphicsApi::opengl)
		{
			_target = api == GraphicsApi::opengl ? ShaderTarget::glsl_430 : ShaderTarget::spirv_1_3;
			if (!_native->glslang_ready)
				_native->glslang_ready = glslang_acquire();
			if (!_native->glslang_ready)
			{
				log = "glslang could not be initialised";
				return false;
			}
			return true;
		}
#ifdef _WIN32
		if (api != GraphicsApi::d3d11 && api != GraphicsApi::d3d12)
		{
			log = "no compute path for this graphics API";
			return false;
		}
		if (!_native->d3dcompiler)
		{
			_native->d3dcompiler = LoadLibraryW(L"d3dcompiler_47.dll");
			if (_native->d3dcompiler)
			{
				_native->d3d_compile = reinterpret_cast<pD3DCompile>(GetProcAddress(_native->d3dcompiler, "D3DCompile"));
				_native->d3d_reflect = reinterpret_cast<Native::PFN_D3DReflect>(GetProcAddress(_native->d3dcompiler, "D3DReflect"));
			}
		}
		_target = ShaderTarget::dxbc_cs_5_0;
		if (api == GraphicsApi::d3d12 && !_native->dxcompiler)
		{
			// DXIL is only accepted signed: both libraries must be there.
			const std::filesystem::path dxil = addon_dir / L"dxil.dll", dxc = addon_dir / L"dxcompiler.dll";
			std::error_code ec;
			if (std::filesystem::exists(dxil, ec) && std::filesystem::exists(dxc, ec))
			{
				_native->dxil = LoadLibraryW(dxil.c_str());
				_native->dxcompiler = _native->dxil ? LoadLibraryW(dxc.c_str()) : nullptr;
				if (_native->dxcompiler)
					_native->dxc_create = reinterpret_cast<DxcCreateInstanceProc>(GetProcAddress(_native->dxcompiler, "DxcCreateInstance"));
			}
		}
		if (api == GraphicsApi::d3d12 && _native->dxc_create)
			_target = ShaderTarget::dxil_cs_6_0;
		if (_target == ShaderTarget::dxbc_cs_5_0 && !_native->d3d_compile)
		{
			log = "d3dcompiler_47.dll is missing";
			return false;
		}
		return true;
#else
		log = "DirectX compilers are only available on Windows";
		return false;
#endif
	}

	std::string ShaderCompiler::description() const
	{
		std::string s = to_string(_target);
		if (_target == ShaderTarget::dxbc_cs_5_0)
			s += " via d3dcompiler_47";
		else if (_target == ShaderTarget::dxil_cs_6_0)
			s += " via dxcompiler.dll";
		else
			s += " via glslang " + std::to_string(glslang::GetVersion().major) + "." + std::to_string(glslang::GetVersion().minor) + "." +
				std::to_string(glslang::GetVersion().patch);
		if (_target == ShaderTarget::glsl_430)
			s += " and SPIRV-Cross";
		return s;
	}

	// How many kernels to compile at once: one per core, at most 8, and only as many as the free address space and memory hold at
	// about 400 MB each (glslang needs about 200 MB per compile of this source; twice that leaves room for the game). A 32-bit game
	// has 2-4 GB of address space in all, so it compiles with one to three threads.
	unsigned ShaderCompiler::compile_workers(size_t kernel_count)
	{
		// Under Wine or Proton at most 4 (2 in a 32-bit prefix): the reported free memory there does not reflect the prefix's limits.
		const unsigned cap = running_on_wine() ? (sizeof(void *) == 4 ? 2u : 4u) : 8u;
		unsigned n = std::max(1u, std::min<unsigned>(std::min(std::thread::hardware_concurrency(), cap), static_cast<unsigned>(kernel_count)));
#ifdef _WIN32
		MEMORYSTATUSEX m = {};
		m.dwLength = sizeof(m);
		if (GlobalMemoryStatusEx(&m))
		{
			const unsigned long long per = 400ull << 20;
			const unsigned long long fit = std::min(m.ullAvailVirtual, m.ullAvailPhys + m.ullAvailPageFile / 2) / per;
			n = static_cast<unsigned>(std::max(1ull, std::min<unsigned long long>(n, fit)));
		}
#endif
		return n;
	}

	bool ShaderCompiler::compile_all(const std::string &source, const std::string &source_name, const std::vector<std::pair<std::string, std::string>> &defines,
		const std::vector<KernelRequest> &kernels, const ConstantLayout &layout, std::vector<CompiledKernel> &out, std::string &log,
		unsigned max_workers, const std::atomic<bool> *cancel, const std::string &cache_folder) const
	{
		out.assign(kernels.size(), {});
		std::vector<std::string> logs(kernels.size());
		std::vector<char> ok(kernels.size(), 0);
		std::vector<char> retry(kernels.size(), 0);
		std::atomic<size_t> next{ 0 };
		const unsigned workers = max_workers != 0 ? std::min(max_workers, compile_workers(kernels.size())) : compile_workers(kernels.size());
		// One kernel per call; a compile that runs out of memory (a 32-bit game's address space shared by several glslang instances of
		// about 200 MB each) is retried alone after the others, instead of ending the game through an exception in a thread.
		auto attempt = [&](size_t i) {
			try
			{
				ok[i] = compile_one(source, source_name, defines, kernels[i], layout, true, cache_folder, out[i], logs[i]);
			}
			catch (const std::bad_alloc &)
			{
				retry[i] = 1;
			}
			catch (const std::exception &e)
			{
				logs[i] = std::string("compiler error: ") + e.what();
			}
			catch (...)
			{
				logs[i] = "compiler error";
			}
		};
		auto work = [&]() {
#ifdef _WIN32
			if (cancel != nullptr)
				SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL);     // in the background: the game's threads go first
#endif
			for (size_t i; (i = next.fetch_add(1)) < kernels.size();)
			{
				if (cancel != nullptr && cancel->load())
				{
					logs[i] = "cancelled";
					continue;
				}
				attempt(i);
			}
		};
		std::vector<std::thread> pool;
		for (unsigned w = 1; w < workers; ++w)
		{
			try
			{
				pool.emplace_back(work);
			}
			catch (...)
			{
				break;      // no more threads (address space, handles): the ones started and this one share the rest
			}
		}
		work();
		for (std::thread &t : pool)
			t.join();
		for (size_t i = 0; i < kernels.size(); ++i)
		{
			if (!retry[i])
				continue;
			retry[i] = 0;
			out[i] = {};
			logs[i].clear();
			attempt(i);
			if (retry[i])
				logs[i] = "out of memory while compiling (even alone)";
		}
		bool all = true;
		for (size_t i = 0; i < kernels.size(); ++i)
		{
			if (!ok[i])
			{
				all = false;
				out[i].code.clear();
				log += kernels[i].entry + ": " + logs[i] + "\n";
			}
		}
		if (!cache_folder.empty() && !_cache_dir.empty())
			keep_newest(_cache_dir / cache_folder, kKeptKernels);
		return all;
	}

	bool ShaderCompiler::compile_one(const std::string &source, const std::string &source_name, const std::vector<std::pair<std::string, std::string>> &defines,
		const KernelRequest &k, const ConstantLayout &layout, bool check_layout, const std::string &cache_folder, CompiledKernel &out, std::string &log) const
	{
		std::vector<std::pair<std::string, std::string>> all = defines;
		all.emplace_back("USE_WAVE_INTRINSICS", (_target == ShaderTarget::dxbc_cs_5_0 || _target == ShaderTarget::glsl_430) ? "0" : "1");
		if (_target == ShaderTarget::dxbc_cs_5_0)
			all.emplace_back("CRCGI_FXC", "1");
		if (_target == ShaderTarget::glsl_430)
			all.emplace_back("CRCGI_OPENGL", "1");
		if (_target == ShaderTarget::spirv_1_3 || _target == ShaderTarget::glsl_430)
		{
			all.emplace_back("CRCGI_SPIRV", "1");
			for (size_t i = 0; i < k.output_formats.size(); ++i)
				all.emplace_back("CRCGI_UAV_FORMAT_" + std::to_string(i), format_info(k.output_formats[i]).spirv_name);
		}
		out.entry = k.entry;

		uint64_t key = fnv1a64_str(source);
		key = fnv1a64_str(k.entry, key);
		key = fnv1a64_str(to_string(_target), key);
		key = fnv1a64_str(description(), key);
		for (const auto &[n, v] : all)
			if (!ui_only_definition(n))
				key = fnv1a64_str(n + "=" + v + ";", key);
		for (const ConstantField &f : layout.fields)
			key = fnv1a64_str(f.name + "@" + std::to_string(f.offset), key);
		const std::filesystem::path cached = _cache_dir.empty() ? std::filesystem::path() :
			(cache_folder.empty() ? _cache_dir : _cache_dir / cache_folder) / (hex64(key) + ".bin");
		if (!cached.empty() && read_file(cached, out.code))
		{
			out.from_cache = true;
			if (!cache_folder.empty())
			{
				std::error_code ec;
				std::filesystem::last_write_time(cached, std::filesystem::file_time_type::clock::now(), ec);     // still in use: kept
			}
			return true;
		}

		bool ok = false;
		switch (_target)
		{
		case ShaderTarget::dxbc_cs_5_0: ok = compile_dxbc(source, source_name, k.entry, all, layout, check_layout, out.code, log); break;
		case ShaderTarget::dxil_cs_6_0: ok = compile_dxil(source, source_name, k.entry, all, out.code, log); break;
		case ShaderTarget::spirv_1_3: ok = compile_spirv(source, source_name, k.entry, all, layout, check_layout, out.code, log); break;
		case ShaderTarget::glsl_430: ok = compile_glsl(source, source_name, k.entry, all, layout, check_layout, out.code, log); break;
		}
		if (ok && !cached.empty())
			write_file_atomic(cached, out.code);
		return ok;
	}

	bool ShaderCompiler::compile_dxbc(const std::string &source, const std::string &name, const std::string &entry,
		const std::vector<std::pair<std::string, std::string>> &defines, const ConstantLayout &layout, bool check_layout, std::vector<uint8_t> &code, std::string &log) const
	{
#ifdef _WIN32
		std::vector<D3D_SHADER_MACRO> macros;
		for (const auto &[n, v] : defines)
			macros.push_back({ n.c_str(), v.c_str() });
		macros.push_back({ nullptr, nullptr });
		ID3DBlob *blob = nullptr, *errors = nullptr;
		const HRESULT hr = _native->d3d_compile(source.data(), source.size(), name.c_str(), macros.data(), nullptr, entry.c_str(), "cs_5_0",
			D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, &blob, &errors);
		if (errors)
		{
			log.assign(static_cast<const char *>(errors->GetBufferPointer()), errors->GetBufferSize());
			errors->Release();
		}
		if (FAILED(hr) || !blob)
		{
			if (blob) blob->Release();
			if (log.empty()) log = "D3DCompile failed";
			return false;
		}
		code.assign(static_cast<const uint8_t *>(blob->GetBufferPointer()), static_cast<const uint8_t *>(blob->GetBufferPointer()) + blob->GetBufferSize());
		blob->Release();
		if (check_layout && _native->d3d_reflect)
		{
			static const GUID iid_reflection = { 0x8d536ca1, 0x0cca, 0x4956, { 0xa8, 0x37, 0x78, 0x69, 0x63, 0x75, 0x55, 0x84 } };
			ID3D11ShaderReflection *refl = nullptr;
			if (SUCCEEDED(_native->d3d_reflect(code.data(), code.size(), iid_reflection, reinterpret_cast<void **>(&refl))) && refl)
			{
				bool bad = false;
				ID3D11ShaderReflectionConstantBuffer *cb = refl->GetConstantBufferByName("CRCGI_Settings");
				D3D11_SHADER_BUFFER_DESC cbd = {};
				if (cb && SUCCEEDED(cb->GetDesc(&cbd)))
				{
					for (const ConstantField &f : layout.fields)
					{
						ID3D11ShaderReflectionVariable *var = cb->GetVariableByName(f.name.c_str());
						D3D11_SHADER_VARIABLE_DESC vd = {};
						if (var && SUCCEEDED(var->GetDesc(&vd)) && vd.StartOffset != f.offset)
						{
							log = "settings buffer: " + f.name + " is at byte " + std::to_string(vd.StartOffset) + " in the kernel, " + std::to_string(f.offset) + " in the manifest";
							bad = true;
							break;
						}
					}
				}
				refl->Release();
				if (bad)
					return false;
			}
		}
		return true;
#else
		(void)source; (void)name; (void)entry; (void)defines; (void)layout; (void)check_layout; (void)code;
		log = "DXBC needs Windows";
		return false;
#endif
	}

	bool ShaderCompiler::compile_dxil(const std::string &source, const std::string &name, const std::string &entry,
		const std::vector<std::pair<std::string, std::string>> &defines, std::vector<uint8_t> &code, std::string &log) const
	{
#ifdef _WIN32
		IDxcUtils *utils = nullptr;
		IDxcCompiler3 *compiler = nullptr;
		if (FAILED(_native->dxc_create(CLSID_DxcUtils, __uuidof(IDxcUtils), reinterpret_cast<void **>(&utils))) ||
			FAILED(_native->dxc_create(CLSID_DxcCompiler, __uuidof(IDxcCompiler3), reinterpret_cast<void **>(&compiler))))
		{
			if (utils) utils->Release();
			log = "DxcCreateInstance failed";
			return false;
		}
		std::vector<std::wstring> args = { L"-T", L"cs_6_0", L"-E", std::wstring(entry.begin(), entry.end()), L"-HV", L"2018", L"-O3" };
		for (const auto &[n, v] : defines)
		{
			args.push_back(L"-D");
			const std::string d = n + "=" + v;
			args.push_back(std::wstring(d.begin(), d.end()));
		}
		std::vector<LPCWSTR> argv;
		for (const std::wstring &a : args)
			argv.push_back(a.c_str());
		DxcBuffer buf = { source.data(), source.size(), DXC_CP_UTF8 };
		IDxcResult *result = nullptr;
		HRESULT hr = compiler->Compile(&buf, argv.data(), static_cast<UINT32>(argv.size()), nullptr, __uuidof(IDxcResult), reinterpret_cast<void **>(&result));
		bool ok = false;
		if (SUCCEEDED(hr) && result)
		{
			IDxcBlobUtf8 *errors = nullptr;
			if (SUCCEEDED(result->GetOutput(DXC_OUT_ERRORS, __uuidof(IDxcBlobUtf8), reinterpret_cast<void **>(&errors), nullptr)) && errors)
			{
				if (errors->GetStringLength())
					log.assign(errors->GetStringPointer(), errors->GetStringLength());
				errors->Release();
			}
			HRESULT status = E_FAIL;
			result->GetStatus(&status);
			IDxcBlob *obj = nullptr;
			if (SUCCEEDED(status) && SUCCEEDED(result->GetOutput(DXC_OUT_OBJECT, __uuidof(IDxcBlob), reinterpret_cast<void **>(&obj), nullptr)) && obj)
			{
				code.assign(static_cast<const uint8_t *>(obj->GetBufferPointer()), static_cast<const uint8_t *>(obj->GetBufferPointer()) + obj->GetBufferSize());
				obj->Release();
				ok = !code.empty();
			}
			result->Release();
		}
		compiler->Release();
		utils->Release();
		if (!ok && log.empty())
			log = "DXC failed (" + name + ")";
		return ok;
#else
		(void)source; (void)name; (void)entry; (void)defines; (void)code;
		log = "DXIL needs Windows";
		return false;
#endif
	}

	bool ShaderCompiler::compile_spirv(const std::string &source, const std::string &name, const std::string &entry,
		const std::vector<std::pair<std::string, std::string>> &defines, const ConstantLayout &layout, bool check_layout, std::vector<uint8_t> &code, std::string &log) const
	{
		glslang::TShader shader(EShLangCompute);
		const char *text = source.c_str();
		const int length = static_cast<int>(source.size());
		const char *file = name.c_str();
		shader.setStringsWithLengthsAndNames(&text, &length, &file, 1);
		const std::string preamble = defines_text(defines);
		shader.setPreamble(preamble.c_str());
		shader.setEntryPoint(entry.c_str());
		shader.setSourceEntryPoint(entry.c_str());
		shader.setEnvInput(glslang::EShSourceHlsl, EShLangCompute, glslang::EShClientVulkan, 100);
		shader.setEnvClient(glslang::EShClientVulkan, glslang::EShTargetVulkan_1_1);
		shader.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_3);
		shader.setHlslIoMapping(true);
		shader.setAutoMapBindings(false);
		shader.setShiftBinding(glslang::EResUbo, kVkBindingConstants);
		shader.setShiftBinding(glslang::EResSampler, kVkBindingSamplers);
		shader.setShiftBinding(glslang::EResTexture, kVkBindingTextures);
		shader.setShiftBinding(glslang::EResUav, kVkBindingOutputs);
		const EShMessages messages = static_cast<EShMessages>(EShMsgSpvRules | EShMsgVulkanRules | EShMsgReadHlsl | EShMsgHlslOffsets);
		if (!shader.parse(GetDefaultResources(), 100, false, messages))
		{
			log = shader.getInfoLog();
			return false;
		}
		glslang::TProgram program;
		program.addShader(&shader);
		if (!program.link(messages) || !program.mapIO())
		{
			log = program.getInfoLog();
			return false;
		}
		if (check_layout)
		{
			program.buildReflection(EShReflectionDefault);
			for (int i = 0; i < program.getNumUniformVariables(); ++i)
			{
				const glslang::TObjectReflection &u = program.getUniform(i);
				if (u.index < 0 || u.index >= program.getNumUniformBlocks() || program.getUniformBlock(u.index).name != "CRCGI_Settings")
					continue;
				for (const ConstantField &f : layout.fields)
				{
					if (f.name == u.name && static_cast<uint32_t>(u.offset) != f.offset)
					{
						log = "settings buffer: " + f.name + " is at byte " + std::to_string(u.offset) + " in the kernel, " + std::to_string(f.offset) + " in the manifest";
						return false;
					}
				}
			}
		}
		std::vector<unsigned int> spirv;
		spv::SpvBuildLogger logger;
		glslang::SpvOptions options;
		options.disableOptimizer = true;
		glslang::GlslangToSpv(*program.getIntermediate(EShLangCompute), spirv, &logger, &options);
		if (spirv.empty())
		{
			log = "SPIR-V generation failed: " + logger.getAllMessages();
			return false;
		}
		code.assign(reinterpret_cast<const uint8_t *>(spirv.data()), reinterpret_cast<const uint8_t *>(spirv.data()) + spirv.size() * 4);
		return true;
	}

	// OpenGL: the Vulkan SPIR-V of the kernel (the same front end and layout checks), turned into GLSL 4.30 by SPIRV-Cross. OpenGL has no
	// separate samplers: every texture and sampler pair the kernel uses becomes a combined sampler on its own texture unit, numbered
	// from 0, and the pairs are listed on the first line (kGLUnitsTag) for the add-on to bind. Constants keep bindings 0 and 1 (uniform
	// buffers), outputs get image units 0..6. The settings buffer must keep the std140 layout the HLSL rules give it; if it did not,
	// SPIRV-Cross refuses (an error, never wrong values).
	bool ShaderCompiler::compile_glsl(const std::string &source, const std::string &name, const std::string &entry,
		const std::vector<std::pair<std::string, std::string>> &defines, const ConstantLayout &layout, bool check_layout, std::vector<uint8_t> &code, std::string &log) const
	{
		std::vector<uint8_t> spirv;
		if (!compile_spirv(source, name, entry, defines, layout, check_layout, spirv, log))
			return false;
		try
		{
			spirv_cross::CompilerGLSL glsl(reinterpret_cast<const uint32_t *>(spirv.data()), spirv.size() / 4);
			spirv_cross::CompilerGLSL::Options options;
			options.version = 430;
			options.es = false;
			options.vulkan_semantics = false;
			options.enable_420pack_extension = false;
			glsl.set_common_options(options);
			// A texture read without a sampler (a size query) still needs one in OpenGL: the point sampler.
			if (const spirv_cross::VariableID dummy = glsl.build_dummy_sampler_for_combined_images())
			{
				glsl.set_decoration(dummy, spv::DecorationDescriptorSet, 1);
				glsl.set_decoration(dummy, spv::DecorationBinding, kVkBindingSamplers);
			}
			glsl.build_combined_image_samplers();
			std::string header = kGLUnitsTag;
			uint32_t unit = 0;
			for (const spirv_cross::CombinedImageSampler &c : glsl.get_combined_image_samplers())
			{
				const uint32_t t = glsl.get_decoration(c.image_id, spv::DecorationBinding) - kVkBindingTextures;
				const uint32_t s = glsl.get_decoration(c.sampler_id, spv::DecorationBinding) - kVkBindingSamplers;
				glsl.set_decoration(c.combined_id, spv::DecorationBinding, unit);
				header += " " + std::to_string(unit) + ":" + std::to_string(t) + ":" + std::to_string(s);
				++unit;
			}
			if (unit > kGLMaxUnits)
			{
				log = entry + " reads " + std::to_string(unit) + " texture and sampler pairs; OpenGL allows " + std::to_string(kGLMaxUnits);
				return false;
			}
			const spirv_cross::ShaderResources res = glsl.get_shader_resources();
			for (const spirv_cross::Resource &r : res.storage_images)
				glsl.set_decoration(r.id, spv::DecorationBinding, glsl.get_decoration(r.id, spv::DecorationBinding) - kVkBindingOutputs);
			for (const spirv_cross::Resource &r : res.uniform_buffers)
				glsl.set_decoration(r.id, spv::DecorationBinding, glsl.get_decoration(r.id, spv::DecorationBinding) - kVkBindingConstants);
			const std::string text = header + "\n" + glsl.compile();
			code.assign(text.begin(), text.end());
			return true;
		}
		catch (const std::exception &e)
		{
			log = std::string("SPIRV-Cross: ") + e.what();
			return false;
		}
	}
}

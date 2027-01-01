// CRCGI Compute Offload: the manifest runner on the game's device (see ComputeDevice.hpp).
#include "ComputeDevice.hpp"
#include "../UIExclusion/MaskKernel.hpp"
#include "../UIExclusion/ShaderTracker.hpp"

#include <algorithm>
#include <cstring>
#include <fstream>
#include <sstream>

using namespace reshade::api;

namespace crcgi
{
	namespace
	{
		constexpr auto kSettingsRest = std::chrono::seconds(2);   // CPU offload: settings unchanged this long are built into the kernels

		format to_api(TexFormat f)
		{
			switch (f)
			{
			case TexFormat::r8: return format::r8_unorm;
			case TexFormat::rg8: return format::r8g8_unorm;
			case TexFormat::rgba8: return format::r8g8b8a8_unorm;
			case TexFormat::r16f: return format::r16_float;
			case TexFormat::rg16f: return format::r16g16_float;
			case TexFormat::rgba16f: return format::r16g16b16a16_float;
			case TexFormat::r32f: return format::r32_float;
			case TexFormat::rg32f: return format::r32g32_float;
			case TexFormat::rgba32f: return format::r32g32b32a32_float;
			case TexFormat::rgb10a2: return format::r10g10b10a2_unorm;
			default: return format::unknown;
			}
		}

		std::string read_text(const std::filesystem::path &p)
		{
			std::ifstream f(p, std::ios::binary);
			std::stringstream ss;
			ss << f.rdbuf();
			return ss.str();
		}

		void log(reshade::log::level level, const std::string &msg)
		{
			reshade::log::message(level, (std::string("CRCGI Compute Offload: ") + msg).c_str());
		}

	}

	ComputeDevice::ComputeDevice(ShaderTracker &tracker) : _tracker(tracker)
	{
	}

	void ComputeDevice::set_optimization(uint32_t flag, bool enabled)
	{
		if (enabled)
			_optimizations.fetch_or(flag);
		else
			_optimizations.fetch_and(~flag);
	}

	ComputeDevice::~ComputeDevice()
	{
		for (Instance &i : _instances)
			if (i.building)
				i.building->cancel = true;
		join_built_in();
		stop_precompile();
	}

	void ComputeDevice::stop_precompile()
	{
		_precompile_cancel = true;
		if (_precompile_thread.joinable())
			_precompile_thread.join();
		_precompile_cancel = false;
	}

	std::string ComputeDevice::precompile_state() const
	{
		std::lock_guard<std::mutex> lock(_precompile_mutex);
		return _precompile_state;
	}

	void ComputeDevice::precompile(effect_runtime *runtime, const std::string &effect, const std::vector<Definitions> &variants)
	{
		if (!_compiler_ready || runtime == nullptr)
			return;
		stop_precompile();
		uint32_t width = 0, height = 0;
		runtime->get_screenshot_width_and_height(&width, &height);
		if (width == 0 || height == 0)
			return;
		// Resolved here, on the overlay's thread (the runtime is only read here); only the compiles run in the background.
		struct Job
		{
			std::string source, name;
			Definitions defines;
			std::vector<KernelRequest> kernels;
			ConstantLayout constants;
		};
		std::vector<Job> jobs;
		for (const Instance &inst : _instances)
		{
			if (inst.manifest.target_fx != effect || inst.manifest.passes.empty())
				continue;
			for (const Definitions &variant : variants)
			{
				auto definition = [&](const std::string &name, std::string &value) {
					for (const auto &[n, v] : variant)
						if (n == name)
						{
							value = v;
							return true;
						}
					if (name == "BUFFER_COLOR_SPACE")
					{
						value = std::to_string(_color_space);
						return true;
					}
					return effective_definition(runtime, effect.c_str(), name.c_str(), value);
				};
				ResolvedManifest r;
				std::string err;
				if (!resolve_manifest(inst.manifest, inst.source, width, height, definition, r, err))
					continue;
				Job job{ inst.source, inst.manifest.compute_file, r.defines, {}, r.constants };
				for (const auto &pass : r.passes)
				{
					if (!pass.exists)
						continue;
					KernelRequest k;
					k.entry = pass.src->kernel;
					for (int o : pass.outputs)
						k.output_formats.push_back(r.textures[o].format);
					job.kernels.push_back(k);
				}
				jobs.push_back(std::move(job));
			}
		}
		if (jobs.empty())
			return;
		{
			std::lock_guard<std::mutex> lock(_precompile_mutex);
			_precompile_state = "preparing " + std::to_string(jobs.size()) + " quality tiers in the background";
		}
		// Two compiles at a time at most, so the game keeps its frame rate while it runs.
		_precompile_thread = std::thread([this, jobs = std::move(jobs)]() {
			size_t done = 0, cached = 0;
			for (const Job &job : jobs)
			{
				if (_precompile_cancel)
					break;
				std::vector<CompiledKernel> out;
				std::string log_text;
				try
				{
					_compiler.compile_all(job.source, job.name, job.defines, job.kernels, job.constants, out, log_text, 2, &_precompile_cancel);
				}
				catch (...)
				{
				}
				for (const CompiledKernel &k : out)
					cached += k.from_cache ? 1 : 0;
				++done;
				std::lock_guard<std::mutex> lock(_precompile_mutex);
				_precompile_state = std::to_string(done) + " of " + std::to_string(jobs.size()) + " quality tiers ready";
			}
			std::lock_guard<std::mutex> lock(_precompile_mutex);
			if (_precompile_cancel)
				_precompile_state.clear();
			else
				_precompile_state = "every quality tier is ready: switching loads its kernels from the cache";
			(void)cached;
		});
	}

	void ComputeDevice::set_paths(const std::filesystem::path &addon_dir, const std::filesystem::path &cache_dir)
	{
		_addon_dir = addon_dir;
		_cache_dir = cache_dir;
	}

	const char *ComputeDevice::compute_mode() const
	{
		switch (_api)
		{
		case GraphicsApi::d3d11: return "DirectX 11: synchronous compute on the immediate context";
		case GraphicsApi::d3d12: return "DirectX 12: compute on the game's queue";
		case GraphicsApi::vulkan: return "Vulkan: compute on the game's queue";
		case GraphicsApi::opengl: return "OpenGL: compute on the game's context";
		default: return "unsupported API: the effect shows its add-on warning (use the pixel effect where supported)";
		}
	}

	std::string ComputeDevice::compiler_description() const
	{
		return _compiler_ready ? _compiler.description() : std::string("none");
	}

	std::string ComputeDevice::last_error() const
	{
		std::lock_guard<std::mutex> lock(_mutex);
		return _last_error;
	}

	std::string ComputeDevice::why_not_running() const
	{
		std::lock_guard<std::mutex> lock(_mutex);
		return _why_not_running;
	}

	uint64_t ComputeDevice::frames_since_run() const
	{
		std::lock_guard<std::mutex> lock(_mutex);
		return _runs == 0 ? UINT64_MAX : _effects_frame - _last_run_effects_frame;
	}

	std::string ComputeDevice::api_description() const
	{
		return describe_api_translation(_translation, _reshade_api.empty() ? std::string("no device yet") : _reshade_api, _api != GraphicsApi::unsupported);
	}

	std::string ComputeDevice::report() const
	{
		std::lock_guard<std::mutex> lock(_mutex);
		std::ostringstream r;
		r << "CRCGI Compute Offload " << kAddonVersion << " (built against ReShade " CRCGI_RESHADE_REVISION ")\n";
		r << "API: " << to_string(_api) << "; kernels: " << (_compiler_ready ? _compiler.description() : std::string("none"))
		  << "; BUFFER_COLOR_SPACE " << _color_space << "\n";
		r << "Game: " << describe_api_translation(_translation, _reshade_api, _api != GraphicsApi::unsupported) << "\n";
		r << "Frames: " << _frame << " presents, " << _effects_frame << " effect renders; the passes ran " << _runs << " times";
		if (_runs != 0)
			r << ", last " << (_effects_frame - _last_run_effects_frame) << " renders ago";
		r << "\nNot running because: " << (_why_not_running.empty() ? std::string("(it runs)") : _why_not_running) << "\n";
		r << "Picture: " << _width << " x " << _height << ", generated frame: " << (_generated_frame ? "yes" : "no") << "\n";
		for (const Instance &i : _instances)
			r << "Manifest " << i.status.file << ": " << i.status.target_fx << " / " << i.status.technique << ", state '" << i.status.state
			  << "', " << i.status.passes << " passes, " << i.status.textures << " textures (" << i.status.textures_resident << " resident, " << (i.status.memory_bytes >> 20) << " of " << (i.status.memory_bytes_all >> 20) << " MiB), ready " << (i.ready ? "yes" : "no") << "\n";
		if (_instances.empty())
			r << "No manifest. Searched:" << [&] { std::string f; for (const auto &x : _folders) f += " " + utf8(x); return f; }() << "\n";
		r << "Last error: " << (_last_error.empty() ? std::string("(none)") : _last_error) << "\n";
		r << "Timing: supported " << (_timing.supported ? "yes" : "no") << ", heap " << (_timing.heap ? "yes" : "no") << ", frequency "
		  << _timing.frequency << "; frames begun " << _timing.begun << ", skipped (slot busy) " << _timing.busy << ", recorded "
		  << _timing.recorded << ", read " << _timing.read << ", not ready " << _timing.not_ready << ", discarded " << _timing.discarded
		  << "; last raw " << _timing.last_raw_ms << " ms, average " << _timing.total_ms << " ms, " << _timing.stages.size() << " stages\n";
		r << "Preview: requested until render " << _preview_requested_until << ", made " << (_preview_valid ? "yes" : "no");
		if (_preview_valid)
			r << " (" << (_effects_frame - _preview_made_frame) << " renders ago)";
		r << ", size " << _preview_width << " x " << _preview_height << ", pipelines " << (_preview_pipeline.handle ? "yes" : "no") << "/"
		  << (_preview_shader_pipeline.handle ? "yes" : "no") << ", error '" << _preview_error << "', captured texels " << _layer_texels
		  << ", selected shader " << hex64(_preview_shader) << " texels " << _shader_texels << "\n";
		uint32_t pending = 0;
		for (const ReadbackSlot &slot : _readback_slots)
			pending += slot.pending ? 1 : 0;
		r << "Read backs pending: " << pending << " of " << kReadbackSlots << "\n";
		return r.str();
	}

	std::vector<std::string> ComputeDevice::search_folders() const
	{
		std::vector<std::string> out;
		for (const auto &f : _folders)
			out.push_back(utf8(f));
		return out;
	}

	std::vector<ManifestStatus> ComputeDevice::manifest_status() const
	{
		std::lock_guard<std::mutex> lock(_mutex);
		std::vector<ManifestStatus> out;
		for (const Instance &i : _instances)
			out.push_back(i.status);
		return out;
	}

	GpuTiming ComputeDevice::timing() const
	{
		std::lock_guard<std::mutex> lock(_mutex);
		return _timing;
	}

	// ------------------------------------------------------------------------------------------------------------------------------
	// Device and runtime
	// ------------------------------------------------------------------------------------------------------------------------------

	void ComputeDevice::on_init_device(device *dev)
	{
		if (_device != nullptr)
			return;                                           // one device: the one with the swap chain ReShade renders on
		switch (dev->get_api())
		{
		case device_api::d3d11: _api = GraphicsApi::d3d11; _reshade_api = "Direct3D 11"; break;
		case device_api::d3d12: _api = GraphicsApi::d3d12; _reshade_api = "Direct3D 12"; break;
		case device_api::vulkan: _api = GraphicsApi::vulkan; _reshade_api = "Vulkan"; break;
		case device_api::d3d9: _api = GraphicsApi::unsupported; _reshade_api = "Direct3D 9"; break;    // no compute in Direct3D 9
		case device_api::d3d10: _api = GraphicsApi::unsupported; _reshade_api = "Direct3D 10"; break;  // ReShade has no compute there
		case device_api::opengl: _api = GraphicsApi::opengl; _reshade_api = "OpenGL"; break;          // 4.3 or newer (checked below)
		default: _api = GraphicsApi::unsupported; _reshade_api = "unknown"; break;
		}
		_translation = detect_api_translation();
		if (_api != GraphicsApi::unsupported && !dev->check_capability(device_caps::compute_shader))
			_api = GraphicsApi::unsupported;
		_device = dev;
		log(reshade::log::level::info, describe_api_translation(_translation, _reshade_api, _api != GraphicsApi::unsupported));
		if (_api == GraphicsApi::unsupported)
		{
			log(reshade::log::level::info, "this graphics API has no compute shaders in ReShade; CRCGI v5.0 stays off (use the pixel effect where supported)");
			return;
		}
		std::string err;
		_compiler_ready = _compiler.initialize(_api, _addon_dir, _cache_dir, err);
		if (!_compiler_ready)
		{
			log(reshade::log::level::error, "no kernel compiler: " + err);
			_api = GraphicsApi::unsupported;
			return;
		}
		bool timing_ready = dev->create_query_heap(query_type::timestamp, kTimingSlots * kTimestampsPerSlot, &_queries);
		if (timing_ready && _api == GraphicsApi::d3d12)
		{
			const uint64_t bytes = kTimingSlots * kTimestampsPerSlot * sizeof(uint64_t);
			timing_ready = dev->create_resource(resource_desc(bytes, memory_heap::readback, resource_usage::copy_dest),
				nullptr, resource_usage::copy_dest, &_query_readback) &&
				dev->create_fence(0, fence_flags::none, &_query_fence);
		}
		_timing.supported = _timing.heap = timing_ready;
		if (!timing_ready)
			log(reshade::log::level::warning, "could not initialize the GPU timestamp readback");
		log(reshade::log::level::info, std::string(to_string(_api)) + ", kernels: " + _compiler.description());
	}

	void ComputeDevice::on_destroy_device(device *dev)
	{
		if (dev != _device)
			return;
		stop_precompile();
		for (Instance &i : _instances)
			release(i);
		join_built_in();                                       // cancelled by the release: it ends after the kernels it is compiling
		_instances.clear();
		release_shared();
		if (_queries.handle)
			_device->destroy_query_heap(_queries);
		if (_query_readback.handle)
			_device->destroy_resource(_query_readback);
		if (_query_fence.handle)
			_device->destroy_fence(_query_fence);
		_queries = {};
		_query_readback = {};
		_query_fence = {};
		_query_fence_value = 0;
		_slots = {};
		_timing = {};
		_device = nullptr;
		_api = GraphicsApi::unsupported;
	}

	void ComputeDevice::on_init_runtime(effect_runtime *runtime)
	{
		if (runtime->get_device() != _device)
			return;
		// The queries are recorded on the runtime's queue: its frequency converts them.
		set_timestamp_frequency(runtime->get_command_queue()->get_timestamp_frequency());
		_timing.frequency = _timestamp_frequency;
		_timing.supported = _timing.heap && _timestamp_frequency != 0;
		load_manifests(runtime);
		// Before the effects compile for the first time: defined now, the effect compiles without a reload. On an API without compute,
		// a definition left from another game's session is removed, so the effect shows its warning instead of an empty picture.
		for (Instance &i : _instances)
			set_enable_macro(runtime, i, api_has_compute() && i.error.empty());
	}

	void ComputeDevice::on_destroy_runtime(effect_runtime *runtime)
	{
		if (runtime->get_device() != _device)
			return;
		if (!_instances.empty())
			wait_idle(runtime);                                // what is released below may still be in use by the last frames
		for (Instance &i : _instances)
		{
			// Not left behind: without the add-on the effect must show its warning, not compile.
			set_enable_macro(runtime, i, false);
			release(i);
		}
		_instances.clear();
		release_shared();
	}

	void ComputeDevice::set_enable_macro(effect_runtime *runtime, Instance &inst, bool on)
	{
		const std::string &fx = inst.manifest.target_fx, &macro = inst.manifest.enable_macro;
		if (fx.empty() || macro.empty())
			return;
		char value[32] = "";
		size_t size = sizeof(value);
		const bool defined = runtime->get_preprocessor_definition_for_effect(fx.c_str(), macro.c_str(), value, &size);
		if (on && !(defined && std::strcmp(value, "1") == 0))
			runtime->set_preprocessor_definition_for_effect(fx.c_str(), macro.c_str(), "1");
		else if (!on && defined)
			runtime->set_preprocessor_definition_for_effect(fx.c_str(), macro.c_str(), "");
	}

	void ComputeDevice::load_manifests(effect_runtime *runtime)
	{
		// Folders: the add-on's own folder and Compute Shader next to it, every effect search path of ReShade.ini itself, and
		// Compute Shader and compute_shader next to (or inside) each of them. ComputeOffload, the folder's earlier name, is searched the same way, so an older install keeps working.
		_folders.clear();
		auto add_one = [&](const std::filesystem::path &p) {
			std::error_code ec;
			const std::filesystem::path c = std::filesystem::weakly_canonical(p, ec);
			const std::filesystem::path use = ec ? p : c;
			if (std::find(_folders.begin(), _folders.end(), use) == _folders.end())
				_folders.push_back(use);
		};
		auto add = [&](const std::filesystem::path &parent) {
			add_one(parent / "Compute Shader");
			add_one(parent / "compute_shader");
			add_one(parent / "ComputeOffload");
		};
		if (!_addon_dir.empty())
		{
			add_one(_addon_dir);                               // the manifest right next to the add-on
			add(_addon_dir);
		}
		char paths[4096] = "";
		size_t size = sizeof(paths);
		if (reshade::get_config_value(runtime, "GENERAL", "EffectSearchPaths", paths, &size))
		{
			std::string all(paths, size > 0 ? size - 1 : 0);
			std::replace(all.begin(), all.end(), '\0', ',');
			std::stringstream ss(all);
			std::string item;
			while (std::getline(ss, item, ','))
			{
				item = trim(item);
				while (!item.empty() && (item.back() == '*' || item.back() == '\\' || item.back() == '/'))
					item.pop_back();
				if (item.empty())
					continue;
				std::filesystem::path p = path_from_utf8(item);
				if (p.is_relative() && !_addon_dir.empty())
					p = _addon_dir / p;
				add_one(p);                                    // the manifest right next to its effect
				add(p);
				add(p.parent_path());
			}
		}
		if (!_addon_dir.empty())
			add(_addon_dir / "reshade-shaders");

		std::vector<Instance> fresh;
		for (const std::filesystem::path &file : find_manifests(_folders))
		{
			Instance inst;
			inst.status.file = utf8(file);
			std::string err;
			if (!load_manifest(file, inst.manifest, err))
			{
				inst.error = err;
				inst.status.state = "error: " + err;
				log(reshade::log::level::error, err);
			}
			else
			{
				inst.status.target_fx = inst.manifest.target_fx;
				inst.status.technique = inst.manifest.technique;
				inst.status.version = inst.manifest.version;
				inst.status.state = "waiting for the effect";
				inst.source = read_text(file.parent_path() / path_from_utf8(inst.manifest.compute_file));
				if (inst.source.empty())
				{
					inst.error = utf8(file.filename()) + ": ComputeFile " + inst.manifest.compute_file + " is missing or empty";
					inst.status.state = "error: " + inst.error;
				}
			}
			// keep the attempt count of a manifest that was already loaded
			for (const Instance &old : _instances)
				if (old.status.file == inst.status.file)
					inst.enable_attempts = old.enable_attempts;
			fresh.push_back(std::move(inst));
		}
		for (Instance &i : _instances)
			release(i);
		std::lock_guard<std::mutex> lock(_mutex);
		_instances = std::move(fresh);
	}

	void ComputeDevice::on_reloaded_effects(effect_runtime *runtime)
	{
		if (runtime->get_device() != _device || !api_has_compute())
			return;
		// The manifests themselves may have changed (Reload in the overlay reloads them too).
		if (_rebuild_requested)
		{
			load_manifests(runtime);
			_rebuild_requested = false;
		}
		for (Instance &inst : _instances)
		{
			if (!inst.error.empty() && inst.manifest.passes.empty())
				continue;                                      // the file itself did not load
			inst.error.clear();
			// The effect must have compiled with the enable macro. It goes missing whenever the preset's definitions are replaced: a
			// preset loaded after start, or ReShade's Reset to Defaults, which clears the effect's definitions. It is set again every
			// time; only when two reloads in a row still come back without it (something else keeps clearing it) does the effect stay
			// off. (Setting it once per run left the effect off for good after a Reset, even through Reload.)
			char value[32] = "";
			size_t size = sizeof(value);
			const bool on = runtime->get_preprocessor_definition_for_effect(inst.manifest.target_fx.c_str(), inst.manifest.enable_macro.c_str(), value, &size) &&
				std::strcmp(value, "1") == 0;
			if (on)
				inst.enable_attempts = 0;
			else
			{
				if (inst.enable_attempts < 2)
				{
					++inst.enable_attempts;
					set_enable_macro(runtime, inst, true);
					runtime->reload_effect_next_frame(inst.manifest.target_fx.c_str());
					inst.status.state = "reloading the effect with " + inst.manifest.enable_macro + " = 1";
				}
				else
				{
					inst.status.state = "error: " + inst.manifest.enable_macro + " could not be set (the effect stays off)";
				}
				release(inst);
				continue;
			}
			// ReShade also sends this event right after it destroyed the old effects, before it compiles the new ones. That is no error.
			if (runtime->find_technique(inst.manifest.target_fx.c_str(), inst.manifest.technique.c_str()).handle == 0)
			{
				release(inst);
				inst.status.state = "waiting for the technique '" + inst.manifest.technique + "' (compiling, or it failed: see ReShade's log)";
				continue;
			}
			uint32_t width = 0, height = 0;
			runtime->get_screenshot_width_and_height(&width, &height);
			const resource bb = runtime->get_current_back_buffer();
			const format bb_format = bb.handle ? format_to_default_typed(_device->get_resource_desc(bb).texture.format, 0) : format::r8g8b8a8_unorm;
			std::string err;
			const auto t0 = std::chrono::steady_clock::now();
			if (!build(runtime, inst, width, height, bb_format, err))
			{
				release(inst);
				inst.error = err;
				inst.status.state = "error: " + err;
				log(reshade::log::level::error, inst.manifest.target_fx + ": " + err);
				std::lock_guard<std::mutex> lock(_mutex);
				_last_error = err;
				continue;
			}
			inst.status.build_seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
			inst.status.state = "running";
			{
				// An error from an earlier attempt (the effect compiled before the macro was set, at start) is not shown any more.
				std::lock_guard<std::mutex> lock(_mutex);
				_last_error.clear();
			}
			log(reshade::log::level::info, inst.manifest.target_fx + ": " + std::to_string(inst.status.passes) + " passes ready (" +
				std::to_string(inst.status.kernels_from_cache) + " kernels from the cache)");
		}
	}

	// ------------------------------------------------------------------------------------------------------------------------------
	// Build
	// ------------------------------------------------------------------------------------------------------------------------------

	bool ComputeDevice::ensure_layout(std::string &error)
	{
		if (_layout.handle)
			return true;
		device *dev = _device;
		// Pipeline layout (see AddonTypes.hpp for the parameters of each API).
		bool layout_ok = false;
		if (_api == GraphicsApi::vulkan)
		{
			// Set 0: constants, textures and outputs at their own bindings; set 1: the samplers. Pushed per binding.
			descriptor_range ranges[3] = {};
			ranges[0].binding = kVkBindingConstants; ranges[0].dx_register_index = 0; ranges[0].count = 2;
			ranges[0].visibility = shader_stage::compute; ranges[0].type = descriptor_type::constant_buffer;
			ranges[1].binding = kVkBindingTextures; ranges[1].dx_register_index = 0; ranges[1].count = kMaxShaderResources;
			ranges[1].visibility = shader_stage::compute; ranges[1].type = descriptor_type::shader_resource_view;
			ranges[2].binding = kVkBindingOutputs; ranges[2].dx_register_index = 0; ranges[2].count = kMaxOutputs;
			ranges[2].visibility = shader_stage::compute; ranges[2].type = descriptor_type::unordered_access_view;
			descriptor_range sampler_range = {};
			sampler_range.binding = kVkBindingSamplers; sampler_range.dx_register_index = 0; sampler_range.count = kSamplerCount;
			sampler_range.visibility = shader_stage::compute; sampler_range.type = descriptor_type::sampler;
			pipeline_layout_param params[2];
			params[0] = pipeline_layout_param(3, ranges);
			params[0].type = pipeline_layout_param_type::push_descriptors_with_ranges;
			params[1] = pipeline_layout_param(1, &sampler_range);
			params[1].type = pipeline_layout_param_type::push_descriptors_with_ranges;
			layout_ok = dev->create_pipeline_layout(2, params, &_layout);
		}
		else if (_api == GraphicsApi::opengl)
		{
			// Constants, texture units (texture and sampler together) and image units, each pushed at its own bindings.
			descriptor_range ranges[3] = {};
			const descriptor_type types[3] = { descriptor_type::constant_buffer, descriptor_type::sampler_with_resource_view, descriptor_type::unordered_access_view };
			const uint32_t counts[3] = { 2, kGLMaxUnits, kMaxOutputs };
			pipeline_layout_param params[3];
			for (uint32_t i = 0; i < 3; ++i)
			{
				ranges[i].binding = 0; ranges[i].dx_register_index = 0; ranges[i].count = counts[i];
				ranges[i].visibility = shader_stage::compute; ranges[i].type = types[i];
				params[i] = pipeline_layout_param(1, &ranges[i]);
				params[i].type = pipeline_layout_param_type::push_descriptors_with_ranges;
			}
			layout_ok = dev->create_pipeline_layout(3, params, &_layout);
		}
		else if (_api == GraphicsApi::d3d11)
		{
			descriptor_range ranges[4] = {};
			const descriptor_type types[4] = { descriptor_type::constant_buffer, descriptor_type::shader_resource_view, descriptor_type::unordered_access_view, descriptor_type::sampler };
			const uint32_t counts[4] = { 2, kMaxShaderResources, kMaxOutputs, kSamplerCount };
			pipeline_layout_param params[4];
			for (uint32_t i = 0; i < 4; ++i)
			{
				ranges[i].binding = 0; ranges[i].dx_register_index = 0; ranges[i].count = counts[i];
				ranges[i].visibility = shader_stage::compute; ranges[i].type = types[i];
				params[i] = pipeline_layout_param(1, &ranges[i]);
				params[i].type = pipeline_layout_param_type::push_descriptors_with_ranges;
			}
			layout_ok = dev->create_pipeline_layout(4, params, &_layout);
		}
		else
		{
			// Direct3D 12: b0 and b1 are root constant buffers (a push of one constant buffer at binding 0 is one), the views one table.
			descriptor_range cb[2] = {};
			for (uint32_t i = 0; i < 2; ++i)
			{
				cb[i].binding = 0; cb[i].dx_register_index = i; cb[i].count = 1;
				cb[i].visibility = shader_stage::compute; cb[i].type = descriptor_type::constant_buffer;
			}
			descriptor_range views[3] = {};
			views[0].binding = 0; views[0].dx_register_index = 0; views[0].count = 1;
			views[0].visibility = shader_stage::compute; views[0].type = descriptor_type::shader_resource_view;
			views[1].binding = 1; views[1].dx_register_index = 2; views[1].count = kMaxShaderResources - 2;
			views[1].visibility = shader_stage::compute; views[1].type = descriptor_type::shader_resource_view;
			views[2].binding = kD3D12TableOutputs; views[2].dx_register_index = 0; views[2].count = kMaxOutputs;
			views[2].visibility = shader_stage::compute; views[2].type = descriptor_type::unordered_access_view;
			descriptor_range depth_range = {};
			depth_range.binding = 0; depth_range.dx_register_index = 1; depth_range.count = 1;
			depth_range.visibility = shader_stage::compute; depth_range.type = descriptor_type::shader_resource_view;
			descriptor_range sampler_range = {};
			sampler_range.binding = 0; sampler_range.dx_register_index = 0; sampler_range.count = kSamplerCount;
			sampler_range.visibility = shader_stage::compute; sampler_range.type = descriptor_type::sampler;
			pipeline_layout_param params[5];
			params[kD3D12ParamEngine] = pipeline_layout_param(cb[0]);
			params[kD3D12ParamSettings] = pipeline_layout_param(cb[1]);
			params[kD3D12ParamViews] = pipeline_layout_param(3, views);
			params[kD3D12ParamSamplers] = pipeline_layout_param(1, &sampler_range);
			params[kD3D12ParamDepth] = pipeline_layout_param(1, &depth_range);
			layout_ok = dev->create_pipeline_layout(5, params, &_layout);
		}
		if (!layout_ok)
		{
			_layout = {};
			error = "the pipeline layout could not be created";
			return false;
		}
		const filter_mode filters[kSamplerCount] = { filter_mode::min_mag_mip_point, filter_mode::min_mag_mip_linear, filter_mode::min_mag_linear_mip_point };
		for (uint32_t s = 0; s < kSamplerCount; ++s)
		{
			sampler_desc sd = {};
			sd.filter = filters[s];
			sd.address_u = sd.address_v = sd.address_w = texture_address_mode::clamp;
			sd.min_lod = 0.0f;
			if (!dev->create_sampler(sd, &_samplers[s]))
			{
				error = "a sampler could not be created";
				release_layout();
				return false;
			}
		}
		// b0. Direct3D 12 writes it from the CPU into a ring (a command list cannot update a buffer there); the others update it in the
		// command list.
		const bool ring = _api == GraphicsApi::d3d12;
		if (!dev->create_resource(ring ?
				resource_desc(static_cast<uint64_t>(kEngineBufferSize) * kConstantRing, memory_heap::upload, resource_usage::constant_buffer) :
				resource_desc(kEngineBufferSize, memory_heap::default_, resource_usage::constant_buffer | resource_usage::copy_dest),
				nullptr, ring ? resource_usage::cpu_access : resource_usage::constant_buffer, &_engine_cb))
		{
			error = "the engine constant buffer could not be created";
			release_layout();
			return false;
		}
		if (_api == GraphicsApi::d3d12)
		{
			// The samplers never change: one table. Unused output registers point at a 1 x 1 texture that stays in unordered access.
			if (!dev->allocate_descriptor_tables(1, _layout, kD3D12ParamSamplers, &_sampler_table))
			{
				_sampler_table = {};
				error = "the sampler descriptor table could not be allocated";
				release_layout();
				return false;
			}
			const descriptor_table_update su = { _sampler_table, 0, 0, kSamplerCount, descriptor_type::sampler, _samplers };
			dev->update_descriptor_tables(1, &su);
			if (!dev->create_resource(resource_desc(1, 1, 1, 1, format::r16g16b16a16_float, 1, memory_heap::default_, resource_usage::unordered_access),
					nullptr, resource_usage::unordered_access, &_dummy_out) ||
				!dev->create_resource_view(_dummy_out, resource_usage::unordered_access, resource_view_desc(format::r16g16b16a16_float, 0, 1, 0, 1), &_dummy_out_uav))
			{
				error = "the placeholder output texture could not be created";
				release_layout();
				return false;
			}
		}
		// The UI mask kernel.
		std::vector<CompiledKernel> mk;
		std::string log_text;
		if (!_compiler.compile_all(kMaskKernelSource, "CRCGI_UIMask.hlsl", {}, { KernelRequest{ kMaskKernelEntry, { TexFormat::rg8 } } }, ConstantLayout{}, mk, log_text))
		{
			error = "UI mask kernel: " + log_text;
			release_layout();
			return false;
		}
		if (!create_compute_pipeline(mk[0].code, kMaskKernelEntry, &_mask_pipeline))
		{
			error = "the UI mask pipeline could not be created";
			release_layout();
			return false;
		}
		return true;
	}

	void ComputeDevice::release_layout()
	{
		if (_device == nullptr)
			return;
		device *dev = _device;
		retire_tables(_mask_tables);
		retire_tables(_depth_tables);
		retire_tables(_preview_tables);
		retire_tables(_inspect_tables);
		free_retired_tables(true);
		release_preview_pipeline();
		if (_inspect_pipeline.handle) dev->destroy_pipeline(_inspect_pipeline);
		_inspect_pipeline = {};
		if (_sampler_table.handle) dev->free_descriptor_tables(1, &_sampler_table);
		if (_dummy_out_uav.handle) dev->destroy_resource_view(_dummy_out_uav);
		if (_dummy_out.handle) dev->destroy_resource(_dummy_out);
		_sampler_table = {};
		_dummy_out_uav = {};
		_dummy_out = {};
		if (_mask_pipeline.handle) dev->destroy_pipeline(_mask_pipeline);
		if (_engine_cb.handle) dev->destroy_resource(_engine_cb);
		for (sampler &s : _samplers)
			if (s.handle) { dev->destroy_sampler(s); s = {}; }
		if (_layout.handle) dev->destroy_pipeline_layout(_layout);
		_mask_pipeline = {};
		_engine_cb = {};
		_layout = {};
	}

	bool ComputeDevice::ensure_screen(effect_runtime *runtime, uint32_t width, uint32_t height, format picture_format, std::string &error)
	{
		if (_picture.handle && _width == width && _height == height && format_to_typeless(_picture_format) == format_to_typeless(picture_format))
			return true;
		if (_picture.handle)
			wait_idle(runtime);                                // earlier frames may still read the textures replaced here
		release_screen();
		++_screen_generation;                                  // view tables that hold the old textures are made again
		device *dev = _device;
		auto make_texture = [&](uint32_t w, uint32_t h, format f, bool uav, resource &res, resource_view &srv, resource_view *uav_view) {
			resource_usage usage = resource_usage::shader_resource | resource_usage::copy_dest;
			if (uav)
				usage |= resource_usage::unordered_access;
			if (!dev->create_resource(resource_desc(w, h, 1, 1, format_to_typeless(f), 1, memory_heap::default_, usage), nullptr, resource_usage::shader_resource, &res))
				return false;
			if (!dev->create_resource_view(res, resource_usage::shader_resource, resource_view_desc(format_to_default_typed(f, 0), 0, 1, 0, 1), &srv))
				return false;
			if (uav && !dev->create_resource_view(res, resource_usage::unordered_access, resource_view_desc(format_to_default_typed(f, 0), 0, 1, 0, 1), uav_view))
				return false;
			return true;
		};
		if (!make_texture(width, height, picture_format, false, _picture, _picture_srv, nullptr) ||
			!make_texture(width, height, format::r8g8_unorm, true, _mask, _mask_srv, &_mask_uav) ||
			!make_texture(1, 1, format::r8_unorm, true, _status, _status_srv, &_status_uav) ||
			!make_texture(1, 1, format::r16_float, false, _dummy, _dummy_srv, nullptr))
		{
			error = "the picture, mask or status texture could not be created (" + std::to_string(width) + " x " + std::to_string(height) + ")";
			release_screen();
			return false;
		}
		// Zero, as a new render target is in ReShade (the status says "not run yet" until the passes ran).
		command_list *cmd = runtime->get_command_queue()->get_immediate_command_list();
		const resource res[2] = { _mask, _status };
		const resource_usage sr[2] = { resource_usage::shader_resource, resource_usage::shader_resource };
		const resource_usage ua[2] = { resource_usage::unordered_access, resource_usage::unordered_access };
		const float zero[4] = { 0, 0, 0, 0 };
		cmd->barrier(2, res, sr, ua);
		cmd->clear_unordered_access_view_float(_mask_uav, zero);
		cmd->clear_unordered_access_view_float(_status_uav, zero);
		cmd->barrier(2, res, ua, sr);
		runtime->get_command_queue()->flush_immediate_command_list();
		_width = width;
		_height = height;
		_picture_format = picture_format;
		_status_set = false;
		_mask_clear = false;
		_tracker.on_resize(width, height);
		runtime->update_texture_bindings("CRCGI_UIMASK", _mask_srv, _mask_srv);
		runtime->update_texture_bindings("CRCGI_STATUS", _status_srv, _status_srv);
		return true;
	}

	void ComputeDevice::release_screen()
	{
		if (_device == nullptr)
			return;
		release_preview_textures();
		release_inspect();
		device *dev = _device;
		for (resource_view v : { _picture_srv, _mask_srv, _mask_uav, _status_srv, _status_uav, _dummy_srv })
			if (v.handle) dev->destroy_resource_view(v);
		for (resource r : { _picture, _mask, _status, _dummy })
			if (r.handle) dev->destroy_resource(r);
		_picture_srv = _mask_srv = _mask_uav = _status_srv = _status_uav = _dummy_srv = {};
		_picture = _mask = _status = _dummy = {};
		_width = _height = 0;
	}

	void ComputeDevice::release_shared()
	{
		release_screen();
		release_layout();
	}

	// ---- CPU offload: the settings built into the kernels
	// Every kernel reads its settings from a constant buffer, so the GPU repeats the maths on them for every pixel and takes every branch on
	// them at run time. With the settings as constants the compiler does that work once, on the CPU, and drops the code the settings switch
	// off. The normal kernels run whenever the settings differ from the ones built in, so a change shows at once.

	void ComputeDevice::join_built_in()
	{
		if (_built_in_thread.joinable())
			_built_in_thread.join();
	}

	void ComputeDevice::drop_build(std::shared_ptr<SettingsBuild> &build, bool in_use)
	{
		if (!build)
			return;
		std::vector<pipeline> pipelines;
		{
			std::lock_guard<std::mutex> lock(build->mutex);
			build->cancel = true;
			pipelines.swap(build->pipelines);
		}
		build.reset();
		if (in_use)
			_retired_pipelines.emplace_back(_effects_frame, std::move(pipelines));   // recorded frames may still run them
		else if (_device != nullptr)
			for (pipeline p : pipelines)
				if (p.handle) _device->destroy_pipeline(p);
	}

	void ComputeDevice::start_built_in(Instance &inst)
	{
		const ResolvedManifest &r = inst.resolved;
		auto build = std::make_shared<SettingsBuild>();
		build->settings = inst.settings;
		std::string source;
		if (!build_in_settings(inst.source, r.constants, inst.settings, source, build->log))
		{
			build->done = true;                                // nothing to run: the normal kernels stay until the settings change
			inst.building = std::move(build);
			return;
		}
		std::vector<KernelRequest> requests;
		for (size_t i = 0; i < r.passes.size(); ++i)
		{
			if (!r.passes[i].exists)
				continue;
			KernelRequest k;
			k.entry = r.passes[i].src->kernel;
			for (int o : r.passes[i].outputs)
				k.output_formats.push_back(r.textures[o].format);
			requests.push_back(std::move(k));
			build->pass_of.push_back(i);
		}
		build->pipelines.assign(r.passes.size(), pipeline{});
		join_built_in();                                       // it has finished (_built_in_busy)
		_built_in_busy = true;
		inst.building = build;
		try
		{
			// Two compiles at a time, below the game's threads. OpenGL makes its programs on the render thread (update_built_in).
			_built_in_thread = std::thread([this, build, requests = std::move(requests), source = std::move(source), name = inst.manifest.compute_file,
				defines = r.defines, constants = r.constants, opengl = _api == GraphicsApi::opengl]() {
				try
				{
					_compiler.compile_all(source, name, defines, requests, constants, build->kernels, build->log, 2, &build->cancel, "settings");
					for (size_t k = 0; !opengl && k < build->kernels.size(); ++k)
					{
						std::lock_guard<std::mutex> lock(build->mutex);
						if (build->cancel)
							break;
						if (!build->kernels[k].code.empty())
							create_compute_pipeline(build->kernels[k].code, build->kernels[k].entry.c_str(), &build->pipelines[build->pass_of[k]]);
					}
				}
				catch (...)
				{
					build->log += "out of memory\n";
				}
				build->done = true;
				_built_in_busy = false;
			});
		}
		catch (...)
		{
			build->log = "no thread could be started";
			build->done = true;
			_built_in_busy = false;
		}
	}

	void ComputeDevice::update_built_in(Instance &inst)
	{
		if (!optimization(kBuiltInSettings))
		{
			drop_build(inst.building, false);
			drop_build(inst.built, true);
			inst.status.built_in.clear();
			return;
		}
		const auto now = std::chrono::steady_clock::now();
		if (inst.settings != inst.settings_seen)
		{
			inst.settings_seen = inst.settings;
			inst.settings_since = now;
		}
		if (inst.building && inst.building->settings != inst.settings)
			drop_build(inst.building, false);                  // out of date
		if (inst.building && inst.building->done)
		{
			SettingsBuild &b = *inst.building;
			if (_api == GraphicsApi::opengl)
				for (int n = 0; n < 2 && b.next < b.kernels.size(); ++n, ++b.next)
					if (!b.kernels[b.next].code.empty())
						create_compute_pipeline(b.kernels[b.next].code, b.kernels[b.next].entry.c_str(), &b.pipelines[b.pass_of[b.next]]);
			if (_api != GraphicsApi::opengl || b.next >= b.kernels.size())
			{
				for (size_t pass : b.pass_of)
					b.failed += b.pipelines[pass].handle == 0 ? 1 : 0;
				if (b.failed != 0 || b.pass_of.empty())
					log(reshade::log::level::warning, "settings built into the kernels: " + std::to_string(b.failed) + " of " +
						std::to_string(b.pass_of.size()) + " kernels keep the normal version\n" + b.log);
				b.kernels = {};
				drop_build(inst.built, true);
				inst.built = std::move(inst.building);
				inst.building.reset();
			}
		}
		const bool current = inst.built && inst.built->settings == inst.settings;
		if (!current && !inst.building && !_built_in_busy && now - inst.settings_since >= kSettingsRest)
			start_built_in(inst);
		if (current)
			inst.status.built_in = inst.built->pass_of.empty() ? "these settings cannot be built in: the normal kernels run" :
				std::to_string(inst.built->pass_of.size() - inst.built->failed) + " of " + std::to_string(inst.built->pass_of.size()) +
				" kernels run with the current settings built in";
		else
			inst.status.built_in = inst.building ? "building the current settings in; the normal kernels run meanwhile" :
				"the normal kernels run until the settings rest for two seconds";
	}

	bool ComputeDevice::build(effect_runtime *runtime, Instance &inst, uint32_t width, uint32_t height, format picture_format, std::string &error)
	{
		if (!inst.textures.empty() || inst.settings_cb.handle)
			wait_idle(runtime);                                // earlier frames may still read what is released here
		release(inst);
		device *dev = _device;
		if (width == 0 || height == 0)
		{
			error = "no back buffer size yet";
			return false;
		}
		if (!ensure_layout(error) || !ensure_screen(runtime, width, height, picture_format, error))
			return false;

		const std::string &fx = inst.manifest.target_fx;
		auto definition = [&](const std::string &name, std::string &value) {
			if (name == "BUFFER_COLOR_SPACE")
			{
				// ReShade's own definition, from the swap chain (the effect is compiled with it); an add-on cannot query it.
				value = std::to_string(_color_space);
				return true;
			}
			return effective_definition(runtime, fx.c_str(), name.c_str(), value);   // the effect's, the preset's, then the global scope
		};
		if (!resolve_manifest(inst.manifest, inst.source, width, height, definition, inst.resolved, error))
			return false;
		const ResolvedManifest &r = inst.resolved;

		// Variables read every frame, found once here (a reload builds again).
		inst.framecount = runtime->find_uniform_variable(fx.c_str(), "framecount");
		inst.depth = runtime->find_texture_variable(fx.c_str(), "DepthBufferTex");
		if (inst.depth.handle == 0)
			inst.depth = runtime->find_texture_variable(nullptr, "DepthBufferTex");
		inst.uploaded_settings.clear();                     // the new constant buffer has not been written yet

		// The effect's settings: every [ConstantBuffer] name must be a uniform of the effect, with that many components.
		inst.uniforms.clear();
		bool specialized_settings = false;
		for (const ConstantField &f : r.constants.fields)
		{
			const effect_uniform_variable v = runtime->find_uniform_variable(fx.c_str(), f.name.c_str());
			if (v.handle == 0)
			{
				if (inst.manifest.uniform_defaults.count(f.name) == 0)
				{
					error = "the effect has no uniform '" + f.name + "' ([ConstantBuffer])";
					return false;
				}
				specialized_settings = true;
				inst.uniforms.push_back(v);
				continue;
			}
			format base = format::unknown;
			uint32_t rows = 0, cols = 0, array_length = 0;
			runtime->get_uniform_variable_type(v, &base, &rows, &cols, &array_length);
			if (rows * std::max(cols, 1u) != f.components || array_length != 0)
			{
				error = "uniform '" + f.name + "' does not have the [ConstantBuffer] type's " + std::to_string(f.components) + " components";
				return false;
			}
			inst.uniforms.push_back(v);
		}
		inst.technique = runtime->find_technique(fx.c_str(), inst.manifest.technique.c_str());
		if (inst.technique.handle == 0)
		{
			error = "the effect has no technique '" + inst.manifest.technique + "'";
			return false;
		}
		// Every definition the effect was compiled with must be the one the kernels and textures are built with. The effect reports its
		// values as technique annotations (def_<NAME> = NAME, expanded by ReShade's preprocessor); a definition that differs stops the
		// build with both values named, instead of running kernels sized for another resolution than the effect's.
		{
			std::string mismatch;
			size_t checked = 0;
			for (const auto &[name, value] : r.defines)
			{
				if (name == "BUFFER_COLOR_SPACE")
					continue;                                  // follows the swap chain (rebuilt when it changes), not a setting
				float compiled = 0.0f;
				if (!runtime->get_annotation_float_from_technique(inst.technique, ("def_" + name).c_str(), &compiled, 1))
					continue;                                  // the effect does not report it
				char *end = nullptr;
				const double ours = std::strtod(value.c_str(), &end);
				if (end == value.c_str())
					continue;
				++checked;
				if (static_cast<float>(ours) != compiled)
				{
					char line[160];
					std::snprintf(line, sizeof(line), "%s%s: effect %g, add-on %s", mismatch.empty() ? "" : "; ", name.c_str(), compiled, value.c_str());
					mismatch += line;
				}
			}
			inst.status.defines_checked = checked;
			if (!mismatch.empty())
			{
				error = "the effect and the add-on read different preprocessor definitions (" + mismatch + "). Reload the effects; if it "
					"stays, report it with ReShade's version";
				return false;
			}
		}
		inst.status.defines.clear();
		for (const auto &[name, value] : r.defines)
			if (name.compare(0, 6, "CRCGI_") == 0)
				inst.status.defines.emplace_back(name, value);
		{
			const auto w = r.macros.find("RC_HALF_W"), h = r.macros.find("RC_HALF_H");
			inst.status.effect_width = w != r.macros.end() ? static_cast<uint32_t>(w->second.i) : 0;
			inst.status.effect_height = h != r.macros.end() ? static_cast<uint32_t>(h->second.i) : 0;
		}

		// Kernels.
		std::vector<KernelRequest> reqs;
		std::vector<size_t> pass_of;
		for (size_t i = 0; i < r.passes.size(); ++i)
		{
			if (!r.passes[i].exists)
				continue;
			KernelRequest k;
			k.entry = r.passes[i].src->kernel;
			for (int o : r.passes[i].outputs)
				k.output_formats.push_back(r.textures[o].format);
			reqs.push_back(k);
			pass_of.push_back(i);
		}
		std::vector<CompiledKernel> kernels;
		std::string log_text;
		if (!_compiler.compile_all(inst.source, inst.manifest.compute_file, r.defines, reqs, r.constants, kernels, log_text))
		{
			error = "kernel compile failed:\n" + log_text;
			return false;
		}
		inst.status.kernels_from_cache = static_cast<size_t>(std::count_if(kernels.begin(), kernels.end(), [](const CompiledKernel &k) { return k.from_cache; }));
		inst.pipelines.assign(r.passes.size(), pipeline{});
		for (size_t k = 0; k < kernels.size(); ++k)
		{
			if (!create_compute_pipeline(kernels[k].code, kernels[k].entry.c_str(), &inst.pipelines[pass_of[k]]))
			{
				error = "pipeline " + kernels[k].entry + " could not be created";
				return false;
			}
		}

		// Textures (cleared to zero, as ReShade clears render targets it creates). Only the ones the effect's own passes read (a
		// semantic) are created here; the rest the first frame a running pass needs them (see run()), so the textures of a module that
		// is switched off take no video memory.
		inst.textures.assign(r.textures.size(), Texture{});
		inst.written_by_some_pass.assign(r.textures.size(), char(0));
		for (const ResolvedPass &p : r.passes)
			if (p.exists)
				for (int o : p.outputs)
					inst.written_by_some_pass[texture_owner(inst, static_cast<size_t>(o))] = 1;
		inst.status.memory_bytes_all = 0;
		for (size_t i = 0; i < r.textures.size(); ++i)
		{
			const ResolvedTexture &t = r.textures[i];
			if (!t.exists)
				continue;
			const uint64_t level_bytes = static_cast<uint64_t>(t.width) * t.height * format_info(t.format).bytes_per_texel;
			inst.status.memory_bytes_all += t.levels > 1 ? level_bytes * 4 / 3 : level_bytes;
		}
		inst.status.memory_bytes = 0;
		inst.status.textures_resident = 0;
		{
			command_list *cmd = runtime->get_command_queue()->get_immediate_command_list();
			for (size_t i = 0; i < r.textures.size(); ++i)
			{
				const ResolvedTexture &t = r.textures[i];
				if (!t.exists || t.is_history)
					continue;
				const bool semantic = !inst.manifest.textures[i].semantic.empty() ||
					(t.history_partner >= 0 && !inst.manifest.textures[t.history_partner].semantic.empty());
				if (semantic && !create_texture(inst, i, cmd, error))
					return false;
			}
			runtime->get_command_queue()->flush_immediate_command_list();
		}

		// Direct3D 11 updates a constant buffer only as a whole: the CPU copy has the buffer's full size. Direct3D 12 writes a ring of
		// copies from the CPU (each 256-byte aligned, as a root constant buffer needs).
		const uint32_t settings_size = std::max(256u, align_up(r.constants.size, 256));
		const bool ring = _api == GraphicsApi::d3d12;
		if (!dev->create_resource(ring ?
				resource_desc(static_cast<uint64_t>(settings_size) * kConstantRing, memory_heap::upload, resource_usage::constant_buffer) :
				resource_desc(settings_size, memory_heap::default_, resource_usage::constant_buffer | resource_usage::copy_dest),
				nullptr, ring ? resource_usage::cpu_access : resource_usage::constant_buffer, &inst.settings_cb))
		{
			inst.settings_cb = {};
			error = "the settings constant buffer could not be created";
			return false;
		}
		inst.settings_stride = settings_size;
		inst.settings.assign(settings_size, 0);
		if (specialized_settings)
		{
			size_t size = 0;
			runtime->get_current_preset_path(nullptr, &size);
			std::string path(size, '\0');
			if (size)
				runtime->get_current_preset_path(path.data(), &size);
			path.erase(std::find(path.begin(), path.end(), '\0'), path.end());
			if (!pack_preset_constants(std::filesystem::path(std::u8string(path.begin(), path.end())),
				inst.manifest, r.constants, inst.settings, error))
				return false;
		}
		inst.parity = 0;

		_status_set = false;

		inst.status.passes = static_cast<size_t>(std::count_if(r.passes.begin(), r.passes.end(), [](const ResolvedPass &p) { return p.exists; }));
		inst.status.textures = static_cast<size_t>(std::count_if(r.textures.begin(), r.textures.end(), [](const ResolvedTexture &t) { return t.exists; }));
		inst.ready = true;
		bind_semantics(runtime, inst);
		return true;
	}

	size_t ComputeDevice::texture_owner(const Instance &inst, size_t i) const
	{
		const ResolvedTexture &t = inst.resolved.textures[i];
		return t.is_history && t.history_partner >= 0 ? static_cast<size_t>(t.history_partner) : i;
	}

	bool ComputeDevice::create_texture(Instance &inst, size_t i, command_list *cmd, std::string &error)
	{
		device *dev = _device;
		const ResolvedTexture &t = inst.resolved.textures[i];
		Texture &tex = inst.textures[i];
		const bool pair = t.history_partner >= 0;
		tex.generate_mips = t.levels > 1;
		tex.bytes = 0;
		const format f = to_api(t.format);
		for (int k = 0; k < (pair ? 2 : 1); ++k)
		{
			resource_usage usage = resource_usage::shader_resource | resource_usage::unordered_access;
			if (inst.manifest.textures[i].semantic == "CRCGI_LUM" || inst.manifest.textures[i].name == kDepthTexture)   // read back by the depth checks
				usage |= resource_usage::copy_source;
			if (tex.generate_mips)
				usage |= resource_usage::render_target;        // Direct3D 11 GenerateMips needs it
			const resource_desc desc(t.width, t.height, 1, static_cast<uint16_t>(t.levels), f, 1, memory_heap::default_, usage,
				tex.generate_mips ? resource_flags::generate_mipmaps : resource_flags::none);
			if (!dev->create_resource(desc, nullptr, resource_usage::shader_resource, &tex.res[k]) ||
				!dev->create_resource_view(tex.res[k], resource_usage::shader_resource, resource_view_desc(f, 0, t.levels, 0, 1), &tex.srv[k]) ||
				!dev->create_resource_view(tex.res[k], resource_usage::unordered_access, resource_view_desc(f, 0, 1, 0, 1), &tex.uav[k]))
			{
				error = "texture " + inst.manifest.textures[i].name + " (" + std::to_string(t.width) + " x " + std::to_string(t.height) + ", " +
					format_info(t.format).manifest_name + ") could not be created";
				for (int j = 0; j <= k; ++j)
				{
					if (tex.srv[j].handle) dev->destroy_resource_view(tex.srv[j]);
					if (tex.uav[j].handle) dev->destroy_resource_view(tex.uav[j]);
					if (tex.res[j].handle) dev->destroy_resource(tex.res[j]);
				}
				const int current = tex.current;
				tex = Texture{};
				tex.current = current;
				return false;
			}
			const uint64_t level_bytes = static_cast<uint64_t>(t.width) * t.height * format_info(t.format).bytes_per_texel;
			tex.bytes += t.levels > 1 ? level_bytes * 4 / 3 : level_bytes;
			// Cleared to zero (a pass may read it before one writes it, as on the first frame in ReShade).
			const resource res = tex.res[k];
			const resource_usage sr = resource_usage::shader_resource, ua = resource_usage::unordered_access;
			const float zero[4] = { 0, 0, 0, 0 };
			cmd->barrier(1, &res, &sr, &ua);
			cmd->clear_unordered_access_view_float(tex.uav[k], zero);
			cmd->barrier(1, &res, &ua, &sr);
		}
		tex.last_needed = _effects_frame;
		if (pair)
		{
			Texture &h = inst.textures[t.history_partner];   // the history name shares the pair, the other half
			const int current = tex.current;
			h = tex;
			h.current = current ^ 1;
		}
		inst.status.memory_bytes += tex.bytes;
		++inst.status.textures_resident;
		inst.tables_key = 0;                                   // Direct3D 12: the view tables hold the old views
		return true;
	}

	void ComputeDevice::retire_texture(Instance &inst, size_t i)
	{
		Texture &tex = inst.textures[i];
		if (!tex.res[0].handle)
			return;
		RetiredTexture rt = { _effects_frame, { tex.res[0], tex.res[1] }, { tex.srv[0], tex.srv[1], tex.uav[0], tex.uav[1] } };
		_retired_textures.push_back(rt);
		inst.status.memory_bytes -= std::min(inst.status.memory_bytes, tex.bytes);
		if (inst.status.textures_resident)
			--inst.status.textures_resident;
		const int current = tex.current;
		tex = Texture{};
		tex.current = current;
		const ResolvedTexture &t = inst.resolved.textures[i];
		if (t.history_partner >= 0)
		{
			Texture &h = inst.textures[t.history_partner];
			const int hc = h.current;
			h = Texture{};
			h.current = hc;
		}
		inst.tables_key = 0;
	}

	void ComputeDevice::bind_semantics(effect_runtime *runtime, Instance &inst)
	{
		for (size_t i = 0; i < inst.textures.size(); ++i)
		{
			const std::string &sem = inst.manifest.textures[i].semantic;
			if (sem.empty() || !inst.resolved.textures[i].exists)
				continue;
			const Texture &t = inst.textures[i];
			runtime->update_texture_bindings(sem.c_str(), t.srv[t.current], t.srv[t.current]);
		}
		runtime->update_texture_bindings("CRCGI_UIMASK", _mask_srv, _mask_srv);
		runtime->update_texture_bindings("CRCGI_STATUS", _status_srv, _status_srv);
	}

	void ComputeDevice::release(Instance &inst)
	{
		if (_device == nullptr)
			return;
		device *dev = _device;
		for (pipeline p : inst.pipelines)
			if (p.handle) dev->destroy_pipeline(p);
		inst.pipelines.clear();
		drop_build(inst.building, false);
		drop_build(inst.built, false);                         // (the caller waited for the GPU, as for the normal ones)
		for (size_t i = 0; i < inst.textures.size(); ++i)
		{
			if (inst.resolved.textures.size() > i && inst.resolved.textures[i].is_history)
				continue;                                      // owned by its current-frame texture
			Texture &t = inst.textures[i];
			for (int k = 0; k < 2; ++k)
			{
				if (t.srv[k].handle) dev->destroy_resource_view(t.srv[k]);
				if (t.uav[k].handle) dev->destroy_resource_view(t.uav[k]);
				if (t.res[k].handle) dev->destroy_resource(t.res[k]);
			}
		}
		inst.textures.clear();
		if (inst.settings_cb.handle)
			dev->destroy_resource(inst.settings_cb);
		inst.settings_cb = {};
		retire_tables(inst.table_cache);
		inst.pass_tables[0].clear();
		inst.pass_tables[1].clear();
		inst.tables_key = 0;
		inst.ready = false;
	}

	// ------------------------------------------------------------------------------------------------------------------------------
	// Frame
	// ------------------------------------------------------------------------------------------------------------------------------

	void ComputeDevice::on_present(color_space cs)
	{
		_color_space = static_cast<uint32_t>(cs);
		const auto now = std::chrono::steady_clock::now();
		if (_frame > 0)
			_delta_ms = std::chrono::duration<float, std::milli>(now - _last_present).count();
		_last_present = now;
		++_frame;
		free_retired_tables(false);
		// Frame generation: a frame with no 3D work at all (no depth-tested draw, no depth clear) was not rendered by the game. Its
		// history must not move on, so nothing runs; the effect composites the last real frame's result onto it.
		_generated_frame = _tracker.end_frame_and_was_generated();
		std::lock_guard<std::mutex> lock(_mutex);
		_present_times.push_back(now);
		while (_present_times.size() > 2 && std::chrono::duration<double>(now - _present_times.front()).count() > 1.0)
			_present_times.pop_front();
		if (_present_times.size() > 1)
			_timing.effective_fps = (_present_times.size() - 1) / std::chrono::duration<double>(_present_times.back() - _present_times.front()).count();
		(_generated_frame ? _timing.generated_frames : _timing.real_frames)++;
	}

	void ComputeDevice::find_run_points(effect_runtime *runtime)
	{
		for (Instance &inst : _instances)
		{
			inst.run_after = {};
			inst.ran_this_frame = false;
		}
		effect_technique previous = {};
		runtime->enumerate_techniques(nullptr, [&](effect_runtime *rt, effect_technique t) {
			for (Instance &inst : _instances)
				if (inst.ready && t.handle == inst.technique.handle)
					inst.run_after = previous;
			if (rt->get_technique_state(t))
				previous = t;
		});
	}

	void ComputeDevice::on_begin_effects(effect_runtime *runtime, command_list *cmd, resource_view rtv)
	{
		if (runtime->get_device() != _device)
			return;
		free_retired_tables(false);
		{
			// Why nothing would run this frame (shown in the overlay while it is the case).
			std::string why;
			if (!api_has_compute())
				why = describe_api_translation(_translation, _reshade_api, false);
			else if (_instances.empty())
				why = "no *.compute.ini manifest was found (see Search folders in the Diagnostics tab)";
			else
			{
				const Instance &inst = _instances.front();
				if (!inst.ready)
					why = inst.manifest.target_fx + ": " + (inst.status.state.empty() ? std::string("not built") : inst.status.state);
				else if (!runtime->get_technique_state(inst.technique))
					why = "the technique " + inst.manifest.technique + " is not enabled (it is off in ReShade's list of effects)";
				else if (_generated_frame)
					why = "this frame was taken as generated (Frame Generation Guard)";
			}
			std::lock_guard<std::mutex> lock(_mutex);
			_why_not_running = why;
		}
		if (!api_has_compute() || _instances.empty())
			return;
		_tracker.finish_ui_capture(cmd, rtv);
		timing_collect(runtime->get_command_queue());
		find_run_points(runtime);
		for (Instance &inst : _instances)
			if (inst.ready && inst.run_after.handle == 0 && runtime->get_technique_state(inst.technique))
				run(runtime, inst, cmd, rtv);
	}

	void ComputeDevice::on_render_technique(effect_runtime *runtime, effect_technique technique, command_list *cmd, resource_view rtv)
	{
		if (runtime->get_device() != _device || !api_has_compute())
			return;
		for (Instance &inst : _instances)
		{
			// The manifest's own technique just rendered (composite, edge AA): its time belongs to the total.
			if (inst.ready && inst.ran_this_frame && technique.handle == inst.technique.handle && !_generated_frame)
			{
				timing_mark(cmd, "Effect passes (" + inst.manifest.target_fx + ")", false);
				timing_end_frame(cmd);
			}
		}
		for (Instance &inst : _instances)
			if (inst.ready && !inst.ran_this_frame && inst.run_after.handle == technique.handle && runtime->get_technique_state(inst.technique))
				run(runtime, inst, cmd, rtv);
	}

	std::vector<std::string> ComputeDevice::target_effects() const
	{
		std::lock_guard<std::mutex> lock(_mutex);
		std::vector<std::string> out;
		for (const Instance &i : _instances)
			if (!i.manifest.target_fx.empty() && std::find(out.begin(), out.end(), i.manifest.target_fx) == out.end())
				out.push_back(i.manifest.target_fx);
		return out;
	}

	resource_view ComputeDevice::texture_view(const std::string &name) const
	{
		if (_runs == 0 || _effects_frame - _last_run_effects_frame > 1)
			return {};
		for (const Instance &inst : _instances)
			for (size_t i = 0; inst.ready && i < inst.textures.size(); ++i)
				if (inst.manifest.textures[i].name == name)
					return inst.textures[i].srv[inst.textures[i].current];
		return {};
	}

	void ComputeDevice::on_finish_effects(effect_runtime *runtime, command_list *cmd)
	{
		if (runtime->get_device() != _device || !api_has_compute())
			return;
		timing_end_frame(cmd);
		// The add-on's own frame counter: one per time ReShade renders the effects (timing, the preview and the read backs count with
		// it, so they don't depend on the present event).
		++_effects_frame;
	}

	void ComputeDevice::read_settings(effect_runtime *runtime, Instance &inst)
	{
		const ConstantLayout &l = inst.resolved.constants;
		for (size_t i = 0; i < l.fields.size(); ++i)
		{
			const ConstantField &f = l.fields[i];
			if (inst.uniforms[i].handle == 0)
				continue;
			uint8_t *dst = inst.settings.data() + f.offset;
			switch (f.base)
			{
			case 'f': runtime->get_uniform_value_float(inst.uniforms[i], reinterpret_cast<float *>(dst), f.components); break;
			case 'i': runtime->get_uniform_value_int(inst.uniforms[i], reinterpret_cast<int32_t *>(dst), f.components); break;
			case 'u': runtime->get_uniform_value_uint(inst.uniforms[i], reinterpret_cast<uint32_t *>(dst), f.components); break;
			default:
			{
				bool b[4] = {};
				runtime->get_uniform_value_bool(inst.uniforms[i], b, f.components);
				for (uint32_t c = 0; c < f.components; ++c)
				{
					const uint32_t v = b[c] ? 1u : 0u;
					std::memcpy(dst + 4 * c, &v, 4);
				}
				break;
			}
			}
		}
	}

	bool ComputeDevice::uniform_value(effect_runtime *runtime, const Instance &inst, std::string_view name, ExprValue &out) const
	{
		(void)runtime;
		const ConstantLayout &l = inst.resolved.constants;
		for (const ConstantField &f : l.fields)
		{
			if (f.name != name)
				continue;
			const uint8_t *src = inst.settings.data() + f.offset;
			if (f.base == 'f') { float v; std::memcpy(&v, src, 4); out = ExprValue::from_double(v); }
			else if (f.base == 'u' || f.base == 'b') { uint32_t v; std::memcpy(&v, src, 4); out = ExprValue::from_int(v); }
			else { int32_t v; std::memcpy(&v, src, 4); out = ExprValue::from_int(v); }
			return true;
		}
		return false;
	}

	resource_view ComputeDevice::depth_srv(effect_runtime *runtime, const Instance &inst) const
	{
		resource_view srv = {};
		if (inst.depth.handle != 0)
			runtime->get_texture_binding(inst.depth, &srv, nullptr);   // the variable is found once per build; its binding changes
		return srv;
	}

	void ComputeDevice::run(effect_runtime *runtime, Instance &inst, command_list *cmd, resource_view rtv)
	{
		inst.ran_this_frame = true;
		if (_generated_frame)
			return;                                            // keep the last real frame's results and history
		device *dev = _device;
		const resource bb = dev->get_resource_from_view(rtv);
		const resource_desc bbd = dev->get_resource_desc(bb);
		if (bbd.texture.samples != 1)
		{
			inst.ready = false;
			inst.status.state = "error: multisampled back buffer";
			return;
		}
		if (bbd.texture.width != inst.resolved.width || bbd.texture.height != inst.resolved.height)
		{
			// Resolution changed (dynamic resolution, window resize) and ReShade has not reloaded yet: rebuild before running.
			std::string err;
			if (!build(runtime, inst, bbd.texture.width, bbd.texture.height, format_to_default_typed(bbd.texture.format, 0), err))
			{
				inst.ready = false;
				inst.status.state = "error: " + err;
				return;
			}
		}
		{
			// The picture copy needs the target's format (ReShade may render to a resolved copy of the back buffer).
			std::string err;
			if (!ensure_screen(runtime, bbd.texture.width, bbd.texture.height, format_to_default_typed(bbd.texture.format, 0), err))
			{
				inst.ready = false;
				inst.status.state = "error: " + err;
				return;
			}
		}

		timing_begin_frame(cmd);
		// Fog layers (Shader Exclusion tab): the first captured fog run of the frame. Its 'before' copy is the picture without the fog;
		// it is used as t0 when it is a copy of the screen in the picture's format.
		const UICaptures captures = _tracker.ui_captures(_width, _height);
		resource fog_before = {};
		std::string fog_note;
		for (const UICaptureRun &run : captures)
			if (run.fog && run.views[0].handle && !fog_before.handle)
			{
				if (run.format == format_to_typeless(_picture_format))
					fog_before = run.before;
				else
					fog_note = "The selected layer uses a different target format. Lighting includes that layer.";
			}
		if (!fog_before.handle && _tracker.fog_selected() && fog_note.empty())
			fog_note = "The selected layer had no eligible on-screen draw outside a render pass this frame.";
		{
			std::lock_guard<std::mutex> lock(_fog_note_mutex);
			_fog_note_shown = fog_note;
		}
		// t0: the picture as it is when the technique runs (or before the fog, see above). On OpenGL the target is ReShade's resolved
		// copy of the back buffer, which ReShade fills flipped (its copies from the default framebuffer flip rows) so that row 0 is the
		// top, as in Direct3D and as the effect's own GLSL expects; this copy is texture to texture and keeps that order, so the kernels
		// need no flip. The depth view is the effect's own and follows ReShade's RESHADE_DEPTH_INPUT_* definitions, which the manifest
		// passes to the kernels.
		{
			const resource source = fog_before.handle ? fog_before : bb;
			const resource res[2] = { source, _picture };
			const resource_usage before[2] = { fog_before.handle ? resource_usage::shader_resource : resource_usage::render_target, resource_usage::shader_resource };
			const resource_usage during[2] = { resource_usage::copy_source, resource_usage::copy_dest };
			cmd->barrier(2, res, before, during);
			cmd->copy_texture_region(source, 0, nullptr, _picture, 0, nullptr);
			cmd->barrier(2, res, during, before);
		}
		timing_mark(cmd, "Picture copy");

		// Constants.
		read_settings(runtime, inst);
		update_built_in(inst);
		const bool built_in = inst.built && inst.built->settings == inst.settings;
		EngineConstants e = {};
		e.buffer_size[0] = static_cast<float>(_width);
		e.buffer_size[1] = static_cast<float>(_height);
		e.pixel_size[0] = 1.0f / _width;
		e.pixel_size[1] = 1.0f / _height;
		{
			int32_t frame = static_cast<int32_t>(_frame);
			if (inst.framecount.handle)
				runtime->get_uniform_value_int(inst.framecount, &frame, 1);
			e.frame_count = frame;
		}
		e.delta_time_ms = _delta_ms;
		e.aspect_ratio = static_cast<float>(_width) / _height;
		// bit 0: excluded UI does not emit light; 1 + i: capture pair i; 5 + i: pair i is fog; 9: the mask holds fog coverage
		e.ui_mask_flags = (_block_ui_emission && _tracker.excluding()) ? 1u : 0u;
		e.optimization_flags = _optimizations.load();
		int inspect_texture = -1;                               // the For Nerds inspector: which texture, after which pass
		std::string inspect_pass;
		int inspect_output = 0;
		{
			std::lock_guard<std::mutex> lock(_mutex);
			e.inspect_scale = _inspect_scale;
			e.inspect_bias = _inspect_bias;
			e.inspect_channel = _inspect_channel;
			if (_effects_frame < _inspect_requested_until)
			{
				inspect_pass = _inspect_pass;
				inspect_output = _inspect_output;
			}
		}
		for (size_t capture = 0; capture < captures.size(); ++capture)
			if (captures[capture].views[0].handle)
			{
				e.ui_mask_flags |= 2u << capture;
				if (captures[capture].fog)
					e.ui_mask_flags |= (32u << capture) | 512u;
			}
		uint8_t engine[kEngineBufferSize] = {};
		std::memcpy(engine, &e, sizeof(e));
		Bindings b;
		if (_api == GraphicsApi::d3d12)
		{
			// A slot of the ring the GPU finished reading long ago (kConstantRing runs back).
			_constant_slot = (_constant_slot + 1) % kConstantRing;
			const uint64_t engine_offset = static_cast<uint64_t>(_constant_slot) * kEngineBufferSize;
			const uint64_t settings_offset = static_cast<uint64_t>(_constant_slot) * inst.settings_stride;
			if (!upload_constants(_engine_cb, engine_offset, engine, kEngineBufferSize) ||
				!upload_constants(inst.settings_cb, settings_offset, inst.settings.data(), inst.settings_stride))
			{
				inst.ready = false;
				inst.status.state = "error: the constant buffers could not be written";
				return;
			}
			b.constants[0] = { _engine_cb, engine_offset, kEngineBufferSize };
			b.constants[1] = { inst.settings_cb, settings_offset, inst.settings_stride };
		}
		else
		{
			// The engine values change every frame (frame count); the settings only when the user changes one.
			const bool settings_changed = inst.uploaded_settings != inst.settings;
			const uint32_t count = settings_changed ? 2 : 1;
			const resource cbs[2] = { _engine_cb, inst.settings_cb };
			const resource_usage cb_state[2] = { resource_usage::constant_buffer, resource_usage::constant_buffer };
			const resource_usage copy_state[2] = { resource_usage::copy_dest, resource_usage::copy_dest };
			cmd->barrier(count, cbs, cb_state, copy_state);
			cmd->update_buffer_region(engine, _engine_cb, 0, kEngineBufferSize);
			if (settings_changed)
				cmd->update_buffer_region(inst.settings.data(), inst.settings_cb, 0, inst.settings.size());
			cmd->barrier(count, cbs, copy_state, cb_state);
			inst.uploaded_settings = inst.settings;
			// Direct3D 11 binds whole buffers (a partial range must be a multiple of 256 bytes there).
			const uint64_t whole = _api == GraphicsApi::d3d11 ? UINT64_MAX : 0;
			b.constants[0] = { _engine_cb, 0, whole ? whole : kEngineBufferSize };
			b.constants[1] = { inst.settings_cb, 0, whole ? whole : inst.settings.size() };
		}

		const resource_view depth = depth_srv(runtime, inst);
		std::vector<resource_view> srvs(kMaxShaderResources, _dummy_srv);
		srvs[0] = _picture_srv;
		srvs[1] = depth.handle ? depth : _dummy_srv;
		srvs[2] = _mask_srv;

		// Direct3D 12 view tables hold the screen textures: new ones when they were made again. The depth view (t1) has its own table:
		// a game can switch depth buffers every frame, which must not replace every pass's table each time.
		const uint64_t tables_key = fnv1a64(&_screen_generation, sizeof(_screen_generation));
		if (_api == GraphicsApi::d3d12 && (inst.tables_key != tables_key || inst.pass_tables[0].size() != inst.resolved.passes.size()))
		{
			retire_tables(inst.table_cache);
			retire_tables(_mask_tables);
			retire_tables(_preview_tables);
			retire_tables(_inspect_tables);
			inst.pass_tables[0].assign(inst.resolved.passes.size(), descriptor_table{});
			inst.pass_tables[1].assign(inst.resolved.passes.size(), descriptor_table{});
			inst.tables_key = tables_key;
		}
		if (_api == GraphicsApi::d3d12)
		{
			b.depth_table = depth_table(srvs[1]);
			if (b.depth_table.handle == 0)
			{
				inst.ready = false;
				inst.status.state = "error: no descriptor table could be allocated (ReShade's descriptor heap is full)";
				return;
			}
		}

		// Compare the selected draw runs before any effects run on the picture.
		if ((e.ui_mask_flags & ~1u) != 0)
		{
			std::vector<resource_view> ms(srvs);
			ms[2] = _dummy_srv;
			for (size_t capture = 0; capture < captures.size(); ++capture)
				for (size_t side = 0; side < captures[capture].views.size(); ++side)
				{
					const resource_view view = captures[capture].views[side];
					ms[kFirstManifestRegister + capture * 2 + side] = view.handle ? view : _picture_srv;
				}
			b.textures = ms.data();
			b.outputs = &_mask_uav;
			b.output_count = 1;
			if (_api == GraphicsApi::d3d12)
				b.table = view_table(_mask_tables, ms.data(), &_mask_uav, 1);
			if (_api != GraphicsApi::d3d12 || b.table.handle)
			{
				const resource mask = _mask;
				const resource_usage sr = resource_usage::shader_resource, ua = resource_usage::unordered_access;
				cmd->barrier(1, &mask, &sr, &ua);
				bind(cmd, _mask_pipeline, b);
				cmd->dispatch(div_round_up(_width, 8), div_round_up(_height, 8), 1);
				unbind_outputs(cmd, 1);
				cmd->barrier(1, &mask, &ua, &sr);
				_mask_clear = true;
				timing_mark(cmd, "UI mask");
			}
		}
		else if (_mask_clear)
		{
			const resource mask = _mask;
			const resource_usage sr = resource_usage::shader_resource, ua = resource_usage::unordered_access;
			const float zero[4] = { 0, 0, 0, 0 };
			cmd->barrier(1, &mask, &sr, &ua);
			cmd->clear_unordered_access_view_float(_mask_uav, zero);
			cmd->barrier(1, &mask, &ua, &sr);
			_mask_clear = false;
		}

		// The Shader Exclusion tab's preview, while it is shown (the picture and the mask as they are now).
		if (_effects_frame < _preview_requested_until)
		{
			Bindings pb;
			pb.constants[0] = b.constants[0];
			pb.constants[1] = b.constants[1];
			pb.depth_table = b.depth_table;
			srvs[2] = _mask_srv;
			pb.textures = srvs.data();
			make_preview(runtime, cmd, pb);
		}

		// Passes. Outputs go to unordered access before their pass and back to shader resource after it; the two transitions between
		// consecutive passes are one batched barrier call. With Group Independent Passes, consecutive passes that neither read nor
		// write what another one of them writes run as one group: one barrier before the group, none between its passes, so the GPU
		// may overlap them (Direct3D 12, Vulkan and OpenGL; Direct3D 11 orders its dispatches itself).
		const ResolvedManifest &r = inst.resolved;
		std::vector<resource> pending;                          // outputs of the previous pass, still in unordered access
		auto flush_pending = [&](const std::vector<resource> &next) {
			std::vector<resource> res;
			std::vector<resource_usage> from, to;
			for (resource p : pending) { res.push_back(p); from.push_back(resource_usage::unordered_access); to.push_back(resource_usage::shader_resource); }
			for (resource n : next) { res.push_back(n); from.push_back(resource_usage::shader_resource); to.push_back(resource_usage::unordered_access); }
			if (!res.empty())
				cmd->barrier(static_cast<uint32_t>(res.size()), res.data(), from.data(), to.data());
			pending = next;
		};
		std::vector<resource_view> mips_due;
		auto texture_view = [&](int ti, bool uav) {
			const Texture &t = inst.textures[ti];
			int k = t.current;
			return uav ? t.uav[k] : t.srv[k];
		};
		auto texture_res = [&](int ti) { const Texture &t = inst.textures[ti]; return t.res[t.current]; };
		std::vector<size_t> order;                              // the passes that run this frame
		order.reserve(r.passes.size());
		for (size_t pi = 0; pi < r.passes.size(); ++pi)
		{
			const ResolvedPass &p = r.passes[pi];
			if (p.outputs.size() > kMaxOutputs)
				continue;                                      // the manifest loader refuses this; never bind past u6
			if (pass_enabled(r, p, [&](std::string_view n, ExprValue &out) { return uniform_value(runtime, inst, n, out); }))
				order.push_back(pi);
		}
		// Residency: what the passes of this frame write (or read, when no pass of the build writes it) is created if it is not
		// resident; what no running pass has needed for kFreeUnusedAfter frames is freed (its readers then read the dummy view).
		{
			for (size_t pi : order)
			{
				const ResolvedPass &p = r.passes[pi];
				for (int o : p.outputs)
					inst.textures[texture_owner(inst, static_cast<size_t>(o))].last_needed = _effects_frame;
				for (size_t ti = 0; ti < r.textures.size(); ++ti)
					if (p.reads[ti] && r.textures[ti].exists && !inst.written_by_some_pass[texture_owner(inst, ti)])
						inst.textures[texture_owner(inst, ti)].last_needed = _effects_frame;
			}
			for (size_t ti = 0; ti < r.textures.size(); ++ti)
			{
				const ResolvedTexture &t = r.textures[ti];
				if (!t.exists || t.is_history)
					continue;
				Texture &tex = inst.textures[ti];
				const bool semantic = !inst.manifest.textures[ti].semantic.empty() ||
					(t.history_partner >= 0 && !inst.manifest.textures[t.history_partner].semantic.empty());
				if (!tex.res[0].handle && tex.last_needed == _effects_frame)
				{
					std::string err;
					if (!create_texture(inst, ti, cmd, err))
					{
						inst.ready = false;
						inst.status.state = "error: " + err;
						return;
					}
				}
				else if (tex.res[0].handle && !semantic && _effects_frame > tex.last_needed + kFreeUnusedAfter)
					retire_texture(inst, ti);
			}
			if (_api == GraphicsApi::d3d12 && inst.tables_key != tables_key)
			{
				retire_tables(inst.table_cache);
				retire_tables(_inspect_tables);
				inst.pass_tables[0].assign(inst.resolved.passes.size(), descriptor_table{});
				inst.pass_tables[1].assign(inst.resolved.passes.size(), descriptor_table{});
				inst.tables_key = tables_key;
			}
		}
		const bool group_passes = optimization(kGroupPasses);
		std::vector<char> written(r.textures.size()), touched(r.textures.size());
		size_t group_end = 0;                                   // the first pass (in 'order') after the current group
		inst.status.pass_groups = 0;
		for (size_t oi = 0; oi < order.size(); ++oi)
		{
			const size_t pi = order[oi];
			const ResolvedPass &p = r.passes[pi];
			const bool group_start = oi >= group_end;
			if (group_start)
			{
				// The group: this pass and the next ones as long as none reads or writes what an earlier one in it writes, or
				// writes what an earlier one in it reads.
				std::fill(written.begin(), written.end(), char(0));
				std::fill(touched.begin(), touched.end(), char(0));
				group_end = oi;
				do
				{
					const ResolvedPass &q = r.passes[order[group_end]];
					bool conflict = false;
					for (size_t ti = 0; ti < r.textures.size() && !conflict; ++ti)
						conflict = q.reads[ti] && written[ti];
					for (int o : q.outputs)
						conflict = conflict || written[o] || touched[o];
					if (conflict && group_end > oi)
						break;
					for (size_t ti = 0; ti < r.textures.size(); ++ti)
						if (q.reads[ti])
							touched[ti] = 1;
					for (int o : q.outputs)
						written[o] = touched[o] = 1;
					++group_end;
				} while (group_passes && group_end < order.size());
				++inst.status.pass_groups;
			}
			std::vector<resource_view> uavs;
			for (int o : p.outputs)
				uavs.push_back(texture_view(o, true));
			for (size_t ti = 0; ti < r.textures.size(); ++ti)
				if (r.textures[ti].exists)
					srvs[inst.manifest.textures[ti].reg] = p.reads[ti] && inst.textures[ti].srv[0].handle ? texture_view(static_cast<int>(ti), false) : _dummy_srv;
			b.textures = srvs.data();
			b.outputs = uavs.data();
			b.output_count = static_cast<uint32_t>(uavs.size());
			if (_api == GraphicsApi::d3d12)
			{
				descriptor_table &t = inst.pass_tables[inst.parity][pi];
				if (t.handle == 0)
					t = view_table(inst.table_cache, srvs.data(), uavs.data(), b.output_count);
				if (t.handle == 0)
				{
					flush_pending({});
					inst.ready = false;
					inst.status.state = "error: no descriptor table could be allocated (ReShade's descriptor heap is full)";
					return;
				}
				b.table = t;
			}
			if (group_start)
			{
				// Every output of the group goes to unordered access at once (with the previous group's back to shader resource).
				std::vector<resource> outs;
				for (size_t gi = oi; gi < group_end; ++gi)
					for (int o : r.passes[order[gi]].outputs)
						outs.push_back(texture_res(o));
				flush_pending(outs);
				for (resource_view v : mips_due)
					cmd->generate_mipmaps(v);                 // previous group's outputs, now back in shader resource state
				mips_due.clear();
			}
			bind(cmd, built_in && inst.built->pipelines[pi].handle ? inst.built->pipelines[pi] : inst.pipelines[pi], b);
			cmd->dispatch(p.groups[0], p.groups[1], p.groups[2]);
			unbind_outputs(cmd, b.output_count);
			for (int o : p.outputs)
				if (inst.textures[o].generate_mips)
					mips_due.push_back(texture_view(o, false));
			timing_mark(cmd, p.src->name);
			// For Nerds: the chosen output of this pass as it is right now (a later pass may overwrite the texture).
			if (!inspect_pass.empty() && p.src->name == inspect_pass && !p.outputs.empty())
			{
				inspect_texture = p.outputs[std::clamp(inspect_output, 0, static_cast<int>(p.outputs.size()) - 1)];
				make_inspect(runtime, cmd, b, inst, inspect_texture);
				inspect_pass.clear();
			}
		}
		record_pass_info(inst, order);
		flush_pending({});
		for (resource_view v : mips_due)
			cmd->generate_mipmaps(v);

		if (!_status_set)
		{
			const resource st = _status;
			const resource_usage sr = resource_usage::shader_resource, ua = resource_usage::unordered_access;
			const float one[4] = { 1, 1, 1, 1 };
			cmd->barrier(1, &st, &sr, &ua);
			cmd->clear_unordered_access_view_float(_status_uav, one);
			cmd->barrier(1, &st, &ua, &sr);
			_status_set = true;
		}

		// History pairs swap: next frame, the previous-frame name reads what was just written.
		bool rebind = false;
		for (size_t i = 0; i < r.textures.size(); ++i)
			if (r.textures[i].exists && r.textures[i].history_partner >= 0)
			{
				inst.textures[i].current ^= 1;
				rebind |= !inst.manifest.textures[i].semantic.empty();
			}
		inst.parity ^= 1;
		if (rebind)
			bind_semantics(runtime, inst);
		std::lock_guard<std::mutex> lock(_mutex);
		_last_run_effects_frame = _effects_frame;
		++_runs;
	}

	// ------------------------------------------------------------------------------------------------------------------------------
	// Preview of the captured UI layer (Shader Exclusion tab)
	// ------------------------------------------------------------------------------------------------------------------------------

	UIPreview ComputeDevice::preview() const
	{
		std::lock_guard<std::mutex> lock(_mutex);
		UIPreview p;
		p.layer = _preview_srv[0];
		p.picture = _preview_srv[1];
		p.mask = _preview_srv[2];
		p.width = _preview_width;
		p.height = _preview_height;
		p.valid = _preview_valid && _preview_srv[0].handle != 0;
		p.frames_ago = _effects_frame - _preview_made_frame;
		p.error = _preview_error;
		p.texels = _preview_width * _preview_height;
		p.layer_texels = _layer_texels;
		p.shader = _tracker.hunted();
		p.shader_layer = _preview_srv[3];
		p.shader_valid = p.shader != 0 && _preview_shader == p.shader && _preview_srv[3].handle != 0;
		p.shader_frames_ago = _effects_frame - _preview_shader_frame;
		p.shader_texels = (p.shader != 0 && _shader_texels_of == p.shader) ? _shader_texels : -1;
		p.shader_vs_picture = _preview_hunt.drawn && _preview_hunt.after.handle == 0;
		p.shader_interleaved = _preview_hunt.interleaved;
		p.shader_offscreen = _preview_hunt.offscreen;
		p.shader_in_render_pass = _preview_hunt.in_render_pass;
		return p;
	}

	bool ComputeDevice::ensure_preview(effect_runtime *runtime, std::string &error)
	{
		device *dev = _device;
		if (_preview_pipeline.handle == 0 || _preview_shader_pipeline.handle == 0 || _preview_pipeline_color_space != _color_space)
		{
			if (_preview_pipeline.handle || _preview_shader_pipeline.handle)
			{
				wait_idle(runtime);                            // the old ones may still be in use (the color space changed)
				release_preview_pipeline();
			}
			for (int variant = 0; variant < 2; ++variant)
			{
				const char *entry = variant ? kPreviewShaderKernelEntry : kPreviewKernelEntry;
				std::vector<CompiledKernel> k;
				std::string log_text;
				if (!_compiler.compile_all(kPreviewKernelSource, "CRCGI_UIPreview.hlsl",
						{ { "CRCGI_PREVIEW_SHADER", std::to_string(variant) }, { "CRCGI_PREVIEW_COLOR_SPACE", std::to_string(_color_space) } },
						{ KernelRequest{ entry, {} } }, ConstantLayout{}, k, log_text))
				{
					error = std::string("the preview kernel ") + entry + " did not compile: " + log_text;
					return false;
				}
				pipeline &out = variant ? _preview_shader_pipeline : _preview_pipeline;
				if (!create_compute_pipeline(k[0].code, entry, &out))
				{
					out = {};
					error = "the preview pipeline could not be created";
					return false;
				}
			}
			_preview_pipeline_color_space = _color_space;
		}
		if (_preview_res[0].handle == 0)
		{
			const uint32_t w = std::min(_width, kPreviewMaxWidth);
			const uint32_t h = std::max(1u, static_cast<uint32_t>((static_cast<uint64_t>(_height) * w + _width / 2) / _width));
			bool ok = true;
			for (int i = 0; i < 4 && ok; ++i)
				ok = dev->create_resource(resource_desc(w, h, 1, 1, format::r8g8b8a8_unorm, 1, memory_heap::default_,
						resource_usage::shader_resource | resource_usage::unordered_access), nullptr, resource_usage::shader_resource, &_preview_res[i]) &&
					dev->create_resource_view(_preview_res[i], resource_usage::shader_resource, resource_view_desc(format::r8g8b8a8_unorm), &_preview_srv[i]) &&
					dev->create_resource_view(_preview_res[i], resource_usage::unordered_access, resource_view_desc(format::r8g8b8a8_unorm), &_preview_uav[i]);
			ok = ok && dev->create_resource(resource_desc(2, 1, 1, 1, format::r32_uint, 1, memory_heap::default_,
					resource_usage::unordered_access | resource_usage::copy_source), nullptr, resource_usage::copy_source, &_counts) &&
				dev->create_resource_view(_counts, resource_usage::unordered_access, resource_view_desc(format::r32_uint), &_counts_uav);
			if (ok && _api == GraphicsApi::d3d11)
			{
				// Direct3D 11 cannot copy a texture into a buffer: staging textures, mapped.
				for (uint32_t i = 0; i < kReadbackSlots && ok; ++i)
					ok = dev->create_resource(resource_desc(2, 1, 1, 1, format::r32_uint, 1, memory_heap::readback, resource_usage::copy_dest),
						nullptr, resource_usage::copy_dest, &_readback_tex[i]);
			}
			else if (ok)
			{
				ok = dev->create_resource(resource_desc(static_cast<uint64_t>(kReadbackSlots) * kReadbackStride, memory_heap::readback, resource_usage::copy_dest),
					nullptr, resource_usage::copy_dest, &_readback);
			}
			if (!ok)
			{
				release_preview_textures();
				error = "the preview textures could not be created";
				return false;
			}
			std::lock_guard<std::mutex> lock(_mutex);
			_preview_width = w;
			_preview_height = h;
			_preview_valid = false;
		}
		return true;
	}

	void ComputeDevice::read_preview_counts()
	{
		// Slots written at least kReadbackDelay frames ago: the GPU is done with them (the CPU never waits for it).
		for (uint32_t i = 0; i < kReadbackSlots; ++i)
		{
			ReadbackSlot &slot = _readback_slots[i];
			if (!slot.pending || _effects_frame < slot.frame + kReadbackDelay)
				continue;
			uint32_t v[2] = { 0, 0 };
			bool ok = false;
			if (_api == GraphicsApi::d3d11)
			{
				subresource_data data = {};
				if (_device->map_texture_region(_readback_tex[i], 0, nullptr, map_access::read_only, &data) && data.data != nullptr)
				{
					std::memcpy(v, data.data, sizeof(v));
					_device->unmap_texture_region(_readback_tex[i], 0);
					ok = true;
				}
			}
			else
			{
				void *data = nullptr;
				if (_device->map_buffer_region(_readback, static_cast<uint64_t>(i) * kReadbackStride, sizeof(v), map_access::read_only, &data) && data != nullptr)
				{
					std::memcpy(v, data, sizeof(v));
					_device->unmap_buffer_region(_readback);
					ok = true;
				}
			}
			slot.pending = false;
			if (!ok)
				continue;
			std::lock_guard<std::mutex> lock(_mutex);
			_layer_texels = v[0];
			if (slot.shader != 0)
			{
				_shader_texels = v[1];
				_shader_texels_of = slot.shader;
			}
		}
	}

	void ComputeDevice::make_preview(effect_runtime *runtime, command_list *cmd, const Bindings &frame)
	{
		std::string err;
		if (!ensure_preview(runtime, err))
		{
			std::lock_guard<std::mutex> lock(_mutex);
			_preview_error = err;
			return;
		}
		read_preview_counts();

		// What the hunted shader drew this frame: its target after its draws (or the picture now) against the target before them.
		const HuntCapture hunt = _tracker.hunt_capture(_width, _height);
		std::vector<resource_view> hunt_srvs;
		if (hunt.drawn)
		{
			hunt_srvs.assign(frame.textures, frame.textures + kMaxShaderResources);
			hunt_srvs[0] = hunt.after.handle ? hunt.after : _picture_srv;
			hunt_srvs[kFirstManifestRegister] = hunt.before;
		}

		Bindings b = frame;
		const resource_view main_outputs[4] = { _preview_uav[0], _preview_uav[1], _preview_uav[2], _counts_uav };
		const resource_view shader_outputs[2] = { _preview_uav[3], _counts_uav };
		b.outputs = main_outputs;
		b.output_count = 4;
		Bindings hb = frame;
		hb.textures = hunt_srvs.data();
		hb.outputs = shader_outputs;
		hb.output_count = 2;
		if (_api == GraphicsApi::d3d12)
		{
			b.table = view_table(_preview_tables, b.textures, main_outputs, 4);
			if (hunt.drawn)
				hb.table = view_table(_preview_tables, hunt_srvs.data(), shader_outputs, 2);
			if (b.table.handle == 0 || (hunt.drawn && hb.table.handle == 0))
				return;
		}

		const resource res[5] = { _preview_res[0], _preview_res[1], _preview_res[2], _preview_res[3], _counts };
		const resource_usage before[5] = { resource_usage::shader_resource, resource_usage::shader_resource, resource_usage::shader_resource,
			resource_usage::shader_resource, resource_usage::copy_source };
		const resource_usage ua[5] = { resource_usage::unordered_access, resource_usage::unordered_access, resource_usage::unordered_access,
			resource_usage::unordered_access, resource_usage::unordered_access };
		cmd->barrier(5, res, before, ua);
		const uint32_t zero[4] = { 0, 0, 0, 0 };
		cmd->clear_unordered_access_view_uint(_counts_uav, zero);
		cmd->barrier(1, &_counts, &ua[4], &ua[4]);              // the clear before the counting (a UAV barrier)
		bind(cmd, _preview_pipeline, b);
		cmd->dispatch(div_round_up(_preview_width, 8), div_round_up(_preview_height, 8), 1);
		unbind_outputs(cmd, 4);
		if (hunt.drawn)
		{
			bind(cmd, _preview_shader_pipeline, hb);
			cmd->dispatch(div_round_up(_preview_width, 8), div_round_up(_preview_height, 8), 1);
			unbind_outputs(cmd, 2);
		}
		cmd->barrier(5, res, ua, before);

		// The counts go to a readback slot (skipped while every slot still waits to be read).
		ReadbackSlot &slot = _readback_slots[_readback_next];
		if (!slot.pending)
		{
			if (_api == GraphicsApi::d3d11)
				cmd->copy_texture_region(_counts, 0, nullptr, _readback_tex[_readback_next], 0, nullptr);
			else
				cmd->copy_texture_to_buffer(_counts, 0, nullptr, _readback, static_cast<uint64_t>(_readback_next) * kReadbackStride, 0, 0);
			slot.pending = true;
			slot.frame = _effects_frame;
			slot.shader = hunt.drawn ? hunt.shader : 0;
			_readback_next = (_readback_next + 1) % kReadbackSlots;
		}
		timing_mark(cmd, "UI preview");

		std::lock_guard<std::mutex> lock(_mutex);
		_preview_valid = true;
		_preview_made_frame = _effects_frame;
		_preview_error.clear();
		if (hunt.drawn)
		{
			_preview_shader = hunt.shader;
			_preview_shader_frame = _effects_frame;
			_preview_hunt = hunt;
		}
		else if (hunt.shader != _preview_shader || hunt.offscreen || hunt.in_render_pass)
		{
			_preview_hunt = hunt;                              // keep the last capture while it only blinks off
			if (hunt.shader != _preview_shader)
				_preview_shader = 0;
		}
	}

	void ComputeDevice::release_preview_textures()
	{
		if (_device == nullptr)
			return;
		std::lock_guard<std::mutex> lock(_mutex);
		for (int i = 0; i < 4; ++i)
		{
			if (_preview_srv[i].handle) _device->destroy_resource_view(_preview_srv[i]);
			if (_preview_uav[i].handle) _device->destroy_resource_view(_preview_uav[i]);
			if (_preview_res[i].handle) _device->destroy_resource(_preview_res[i]);
			_preview_srv[i] = _preview_uav[i] = {};
			_preview_res[i] = {};
		}
		if (_counts_uav.handle) _device->destroy_resource_view(_counts_uav);
		if (_counts.handle) _device->destroy_resource(_counts);
		if (_readback.handle) _device->destroy_resource(_readback);
		for (resource &r : _readback_tex)
		{
			if (r.handle) _device->destroy_resource(r);
			r = {};
		}
		_counts_uav = {};
		_counts = _readback = {};
		for (ReadbackSlot &s : _readback_slots)
			s = {};
		_readback_next = 0;
		_layer_texels = _shader_texels = -1;
		_preview_width = _preview_height = 0;
		_preview_valid = false;
		_preview_shader = 0;
		_preview_hunt = {};
	}

	void ComputeDevice::release_preview_pipeline()
	{
		if (_device != nullptr)
		{
			if (_preview_pipeline.handle) _device->destroy_pipeline(_preview_pipeline);
			if (_preview_shader_pipeline.handle) _device->destroy_pipeline(_preview_shader_pipeline);
		}
		_preview_pipeline = _preview_shader_pipeline = {};
		_preview_pipeline_color_space = UINT32_MAX;
	}

	// ------------------------------------------------------------------------------------------------------------------------------
	// For Nerds: the pass list and the pass inspector
	// ------------------------------------------------------------------------------------------------------------------------------

	void ComputeDevice::record_pass_info(const Instance &inst, const std::vector<size_t> &order)
	{
		const ResolvedManifest &r = inst.resolved;
		std::vector<PassInfo> list;
		list.reserve(r.passes.size());
		auto tex = [&](size_t ti) {
			PassInfo::Tex t;
			t.name = inst.manifest.textures[ti].name;
			t.width = r.textures[ti].width;
			t.height = r.textures[ti].height;
			t.levels = r.textures[ti].levels;
			for (const TexFormatInfo &f : kTexFormats)
				if (f.format == r.textures[ti].format)
					t.format = f.manifest_name;
			return t;
		};
		for (size_t pi = 0; pi < r.passes.size(); ++pi)
		{
			const ResolvedPass &p = r.passes[pi];
			if (!p.exists)
				continue;
			PassInfo info;
			info.name = p.src->name;
			info.kernel = p.src->kernel;
			info.ran = std::find(order.begin(), order.end(), pi) != order.end();
			std::copy(std::begin(p.groups), std::end(p.groups), std::begin(info.groups));
			for (size_t ti = 0; ti < r.textures.size(); ++ti)
				if (r.textures[ti].exists && ti < p.reads.size() && p.reads[ti])
					info.reads.push_back(tex(ti));
			for (int o : p.outputs)
				info.writes.push_back(tex(static_cast<size_t>(o)));
			list.push_back(std::move(info));
		}
		std::lock_guard<std::mutex> lock(_mutex);
		_pass_info = std::move(list);
	}

	std::vector<PassInfo> ComputeDevice::pass_info() const
	{
		std::lock_guard<std::mutex> lock(_mutex);
		return _pass_info;
	}

	void ComputeDevice::request_inspect(const std::string &pass, int output, uint32_t channel, float scale, float bias)
	{
		std::lock_guard<std::mutex> lock(_mutex);
		_inspect_pass = pass;
		_inspect_output = output;
		_inspect_channel = channel;
		_inspect_scale = scale;
		_inspect_bias = bias;
		_inspect_requested_until = _effects_frame + 3;           // each frame the inspector is shown (made in the next two)
	}

	InspectView ComputeDevice::inspect_view() const
	{
		std::lock_guard<std::mutex> lock(_mutex);
		InspectView v;
		v.view = _inspect_srv;
		v.width = kInspectWidth;
		v.height = kInspectHeight;
		v.source_width = _inspect_source_width;
		v.source_height = _inspect_source_height;
		v.pass = _inspect_shown_pass;
		v.texture = _inspect_texture;
		v.valid = _inspect_valid && _inspect_srv.handle != 0;
		v.frames_ago = _effects_frame - _inspect_made_frame;
		v.error = _inspect_error;
		return v;
	}

	bool ComputeDevice::ensure_inspect(effect_runtime *, std::string &error)
	{
		if (_inspect_pipeline.handle == 0)
		{
			std::vector<CompiledKernel> k;
			std::string log_text;
			if (!_compiler.compile_all(kInspectKernelSource, "CRCGI_Inspect.hlsl", {}, { KernelRequest{ kInspectKernelEntry, {} } },
					ConstantLayout{}, k, log_text))
			{
				error = std::string("the inspector kernel did not compile: ") + log_text;
				return false;
			}
			if (!create_compute_pipeline(k[0].code, kInspectKernelEntry, &_inspect_pipeline))
			{
				_inspect_pipeline = {};
				error = "the inspector pipeline could not be created";
				return false;
			}
		}
		if (_inspect_res.handle == 0)
		{
			device *dev = _device;
			const bool ok = dev->create_resource(resource_desc(kInspectWidth, kInspectHeight, 1, 1, format::r8g8b8a8_unorm, 1, memory_heap::default_,
					resource_usage::shader_resource | resource_usage::unordered_access), nullptr, resource_usage::shader_resource, &_inspect_res) &&
				dev->create_resource_view(_inspect_res, resource_usage::shader_resource, resource_view_desc(format::r8g8b8a8_unorm), &_inspect_srv) &&
				dev->create_resource_view(_inspect_res, resource_usage::unordered_access, resource_view_desc(format::r8g8b8a8_unorm), &_inspect_uav);
			if (!ok)
			{
				release_inspect();
				error = "the inspector texture could not be created";
				return false;
			}
		}
		return true;
	}

	void ComputeDevice::make_inspect(effect_runtime *runtime, command_list *cmd, const Bindings &frame, const Instance &inst, int ti)
	{
		std::string err;
		if (!ensure_inspect(runtime, err))
		{
			std::lock_guard<std::mutex> lock(_mutex);
			_inspect_error = err;
			return;
		}
		const Texture &t = inst.textures[ti];
		const resource source = t.res[t.current];
		std::vector<resource_view> views(frame.textures, frame.textures + kMaxShaderResources);
		views[kFirstManifestRegister] = t.srv[t.current];
		Bindings b = frame;
		b.textures = views.data();
		const resource_view outputs[1] = { _inspect_uav };
		b.outputs = outputs;
		b.output_count = 1;
		if (_api == GraphicsApi::d3d12)
		{
			b.table = view_table(_inspect_tables, views.data(), outputs, 1);
			if (b.table.handle == 0)
				return;
		}
		// The pass's output is in unordered access (its group's state); it is read here and handed back as it was.
		const resource res[2] = { source, _inspect_res };
		const resource_usage before[2] = { resource_usage::unordered_access, resource_usage::shader_resource };
		const resource_usage during[2] = { resource_usage::shader_resource, resource_usage::unordered_access };
		cmd->barrier(2, res, before, during);
		bind(cmd, _inspect_pipeline, b);
		cmd->dispatch(div_round_up(kInspectWidth, 8), div_round_up(kInspectHeight, 8), 1);
		unbind_outputs(cmd, 1);
		cmd->barrier(2, res, during, before);
		timing_mark(cmd, "For Nerds inspector");

		std::lock_guard<std::mutex> lock(_mutex);
		_inspect_valid = true;
		_inspect_made_frame = _effects_frame;
		_inspect_error.clear();
		_inspect_texture = inst.manifest.textures[ti].name;
		_inspect_shown_pass = _inspect_pass;
		_inspect_source_width = inst.resolved.textures[ti].width;
		_inspect_source_height = inst.resolved.textures[ti].height;
	}

	void ComputeDevice::release_inspect()
	{
		if (_device == nullptr)
			return;
		std::lock_guard<std::mutex> lock(_mutex);
		if (_inspect_srv.handle) _device->destroy_resource_view(_inspect_srv);
		if (_inspect_uav.handle) _device->destroy_resource_view(_inspect_uav);
		if (_inspect_res.handle) _device->destroy_resource(_inspect_res);
		_inspect_srv = _inspect_uav = {};
		_inspect_res = {};
		_inspect_valid = false;
	}

	// ------------------------------------------------------------------------------------------------------------------------------
	// Binding
	// ------------------------------------------------------------------------------------------------------------------------------

	void ComputeDevice::bind(command_list *cmd, pipeline pipe, const Bindings &b)
	{
		_gpu_idle = false;
		cmd->bind_pipeline(pipeline_stage::all_compute, pipe);
		switch (_api)
		{
		case GraphicsApi::d3d12:
		{
			// The tables first: binding them sets the root signature, which resets the root constant buffers.
			static_assert(kD3D12ParamSamplers == kD3D12ParamViews + 1 && kD3D12ParamDepth == kD3D12ParamViews + 2, "tables bound in one call");
			const descriptor_table tables[3] = { b.table, _sampler_table, b.depth_table };
			cmd->bind_descriptor_tables(shader_stage::compute, _layout, kD3D12ParamViews, 3, tables);
			cmd->push_descriptors(shader_stage::compute, _layout, kD3D12ParamEngine, descriptor_table_update{ {}, 0, 0, 1, descriptor_type::constant_buffer, &b.constants[0] });
			cmd->push_descriptors(shader_stage::compute, _layout, kD3D12ParamSettings, descriptor_table_update{ {}, 0, 0, 1, descriptor_type::constant_buffer, &b.constants[1] });
			break;
		}
		case GraphicsApi::d3d11:
			cmd->push_descriptors(shader_stage::compute, _layout, kD3D11ParamConstants, descriptor_table_update{ {}, 0, 0, 2, descriptor_type::constant_buffer, b.constants });
			cmd->push_descriptors(shader_stage::compute, _layout, kD3D11ParamSamplers, descriptor_table_update{ {}, 0, 0, kSamplerCount, descriptor_type::sampler, _samplers });
			cmd->push_descriptors(shader_stage::compute, _layout, kD3D11ParamTextures, descriptor_table_update{ {}, 0, 0, kMaxShaderResources, descriptor_type::shader_resource_view, b.textures });
			if (b.output_count != 0)
				cmd->push_descriptors(shader_stage::compute, _layout, kD3D11ParamOutputs, descriptor_table_update{ {}, 0, 0, b.output_count, descriptor_type::unordered_access_view, b.outputs });
			break;
		case GraphicsApi::opengl:
		{
			cmd->push_descriptors(shader_stage::compute, _layout, kGLParamConstants, descriptor_table_update{ {}, 0, 0, 2, descriptor_type::constant_buffer, b.constants });
			// The kernel's texture and sampler pairs on units 0, 1, 2 ... (its first line).
			if (const auto it = _gl_units.find(pipe.handle); it != _gl_units.end() && !it->second.empty())
			{
				sampler_with_resource_view units[kGLMaxUnits] = {};
				const uint32_t count = static_cast<uint32_t>(std::min<size_t>(it->second.size(), kGLMaxUnits));
				for (uint32_t i = 0; i < count; ++i)
				{
					const GLTextureUnit &u = it->second[i];
					units[i].sampler = _samplers[std::min(u.sampler, kSamplerCount - 1)];
					units[i].view = u.texture < kMaxShaderResources ? b.textures[u.texture] : resource_view{};
				}
				cmd->push_descriptors(shader_stage::compute, _layout, kGLParamUnits, descriptor_table_update{ {}, 0, 0, count, descriptor_type::sampler_with_resource_view, units });
			}
			if (b.output_count != 0)
				cmd->push_descriptors(shader_stage::compute, _layout, kGLParamOutputs, descriptor_table_update{ {}, 0, 0, b.output_count, descriptor_type::unordered_access_view, b.outputs });
			break;
		}
		default:
			cmd->push_descriptors(shader_stage::compute, _layout, 1, descriptor_table_update{ {}, kVkBindingSamplers, 0, kSamplerCount, descriptor_type::sampler, _samplers });
			cmd->push_descriptors(shader_stage::compute, _layout, 0, descriptor_table_update{ {}, kVkBindingConstants, 0, 2, descriptor_type::constant_buffer, b.constants });
			cmd->push_descriptors(shader_stage::compute, _layout, 0, descriptor_table_update{ {}, kVkBindingTextures, 0, kMaxShaderResources, descriptor_type::shader_resource_view, b.textures });
			if (b.output_count != 0)
				cmd->push_descriptors(shader_stage::compute, _layout, 0, descriptor_table_update{ {}, kVkBindingOutputs, 0, b.output_count, descriptor_type::unordered_access_view, b.outputs });
			break;
		}
	}

	// A compute pipeline from compiled kernel code. OpenGL takes GLSL source with the entry point "main" and needs the kernel's texture
	// units, kept per pipeline for bind().
	bool ComputeDevice::create_compute_pipeline(const std::vector<uint8_t> &code, const char *entry, pipeline *out)
	{
		shader_desc cs = {};
		cs.code = code.data();
		cs.code_size = code.size();
		cs.entry_point = _api == GraphicsApi::opengl ? nullptr : entry;
		pipeline_subobject sub = { pipeline_subobject_type::compute_shader, 1, &cs };
		if (!_device->create_pipeline(_layout, 1, &sub, out))
		{
			*out = {};
			return false;
		}
		if (_api == GraphicsApi::opengl)
			_gl_units[out->handle] = parse_gl_units(code.data(), code.size());
		return true;
	}

	void ComputeDevice::unbind_outputs(command_list *cmd, uint32_t count)
	{
		// Direct3D 11 only: a texture still bound as an output would be unbound from the next read (this kernel's or the effect's).
		if (_api != GraphicsApi::d3d11 || count == 0)
			return;
		const resource_view none[kMaxOutputs] = {};
		cmd->push_descriptors(shader_stage::compute, _layout, kD3D11ParamOutputs, descriptor_table_update{ {}, 0, 0, count, descriptor_type::unordered_access_view, none });
	}

	descriptor_table ComputeDevice::view_table(std::map<std::vector<uint64_t>, descriptor_table> &cache, const resource_view *textures, const resource_view *outputs, uint32_t output_count)
	{
		// t1 (depth) is not in this table: see depth_table.
		std::vector<uint64_t> key(kMaxShaderResources + kMaxOutputs);
		for (uint32_t i = 0; i < kMaxShaderResources; ++i)
			key[i] = i == 1 ? 0 : textures[i].handle;
		for (uint32_t i = 0; i < kMaxOutputs; ++i)
			key[kMaxShaderResources + i] = i < output_count ? outputs[i].handle : _dummy_out_uav.handle;
		if (const auto it = cache.find(key); it != cache.end())
			return it->second;
		descriptor_table t = {};
		if (!_device->allocate_descriptor_tables(1, _layout, kD3D12ParamViews, &t))
			return {};
		std::vector<resource_view> out(kMaxOutputs, _dummy_out_uav);
		for (uint32_t i = 0; i < output_count && i < kMaxOutputs; ++i)
			out[i] = outputs[i];
		const descriptor_table_update updates[3] = {
			{ t, 0, 0, 1, descriptor_type::shader_resource_view, textures },
			{ t, 1, 0, kMaxShaderResources - 2, descriptor_type::shader_resource_view, textures + 2 },
			{ t, kD3D12TableOutputs, 0, kMaxOutputs, descriptor_type::unordered_access_view, out.data() } };
		_device->update_descriptor_tables(3, updates);
		cache.emplace(std::move(key), t);
		return t;
	}

	descriptor_table ComputeDevice::depth_table(resource_view depth)
	{
		// One descriptor. A view handle can be reused by a new view once the old one is destroyed, so a table is only kept while the
		// depth view and the screen textures stay the same; switching back and forth costs one descriptor per switch.
		const std::vector<uint64_t> key = { depth.handle, _screen_generation };
		if (const auto it = _depth_tables.find(key); it != _depth_tables.end())
			return it->second;
		retire_tables(_depth_tables);
		descriptor_table t = {};
		if (!_device->allocate_descriptor_tables(1, _layout, kD3D12ParamDepth, &t))
			return {};
		const descriptor_table_update update = { t, 0, 0, 1, descriptor_type::shader_resource_view, &depth };
		_device->update_descriptor_tables(1, &update);
		_depth_tables.emplace(key, t);
		return t;
	}

	void ComputeDevice::retire_tables(std::map<std::vector<uint64_t>, descriptor_table> &cache)
	{
		// Freed kRetireFrames later: frames already recorded may still use them. Right after a wait for the GPU, with nothing bound since,
		// nothing can: freed now (a rebuild waits, and would otherwise hold two sets of tables for kRetireFrames frames).
		if (cache.empty())
			return;
		std::vector<descriptor_table> tables;
		for (const auto &[key, t] : cache)
			tables.push_back(t);
		cache.clear();
		if (_gpu_idle && _device != nullptr)
			_device->free_descriptor_tables(static_cast<uint32_t>(tables.size()), tables.data());
		else
			_retired_tables.emplace_back(_effects_frame, std::move(tables));
	}

	void ComputeDevice::free_retired_tables(bool all)
	{
		if (_device == nullptr)
			return;
		auto it = _retired_tables.begin();
		for (; it != _retired_tables.end(); ++it)
		{
			if (!all && _effects_frame < it->first + kRetireFrames)
				break;                                         // in order of retirement: the rest are younger
			_device->free_descriptor_tables(static_cast<uint32_t>(it->second.size()), it->second.data());
		}
		_retired_tables.erase(_retired_tables.begin(), it);
		auto rt = _retired_textures.begin();
		for (; rt != _retired_textures.end(); ++rt)
		{
			if (!all && _effects_frame < rt->frame + kRetireFrames)
				break;
			for (resource_view v : rt->views)
				if (v.handle) _device->destroy_resource_view(v);
			for (resource r : rt->res)
				if (r.handle) _device->destroy_resource(r);
		}
		_retired_textures.erase(_retired_textures.begin(), rt);
		auto rp = _retired_pipelines.begin();
		for (; rp != _retired_pipelines.end(); ++rp)
		{
			if (!all && _effects_frame < rp->first + kRetireFrames)
				break;
			for (pipeline p : rp->second)
				if (p.handle) _device->destroy_pipeline(p);
		}
		_retired_pipelines.erase(_retired_pipelines.begin(), rp);
	}

	bool ComputeDevice::upload_constants(resource buffer, uint64_t offset, const void *data, uint32_t size)
	{
		void *mapped = nullptr;
		if (!_device->map_buffer_region(buffer, offset, size, map_access::write_only, &mapped) || mapped == nullptr)
			return false;
		std::memcpy(mapped, data, size);
		_device->unmap_buffer_region(buffer);
		return true;
	}

	void ComputeDevice::wait_idle(effect_runtime *runtime)
	{
		if (runtime == nullptr)
			return;
		runtime->get_command_queue()->wait_idle();             // ReShade flushes its command list first
		free_retired_tables(true);
		_gpu_idle = true;
	}

	// ------------------------------------------------------------------------------------------------------------------------------
	// GPU timing: timestamps written into a ring of slots and read back kTimingSlots - 1 frames later (never waits for the GPU).
	// ------------------------------------------------------------------------------------------------------------------------------

	void ComputeDevice::timing_begin_frame(command_list *cmd)
	{
		if (!_timing.supported)
			return;
		_slot = (_slot + 1) % kTimingSlots;
		TimingSlot &s = _slots[_slot];
		if (s.pending)
		{
			++_timing.busy;
			return;                                            // its results were not read yet: skip timing this frame
		}
		++_timing.begun;
		s.used = 0;
		s.names.clear();
		s.frame = _effects_frame;
		timing_mark(cmd, "", false);
	}

	void ComputeDevice::timing_mark(command_list *cmd, const std::string &stage, bool detail)
	{
		if (!_timing.supported || (detail && !_timing_detail.load()))
			return;
		TimingSlot &s = _slots[_slot];
		if (s.pending || s.used >= kTimestampsPerSlot || s.frame != _effects_frame)
			return;
		cmd->end_query(_queries, query_type::timestamp, _slot * kTimestampsPerSlot + s.used);
		s.names.push_back(stage);
		++s.used;
	}

	void ComputeDevice::timing_end_frame(command_list *cmd)
	{
		if (!_timing.supported)
			return;
		TimingSlot &s = _slots[_slot];
		if (s.pending || s.frame != _effects_frame || s.used < 2)
			return;
		if (_query_readback.handle)
		{
			const uint32_t first = _slot * kTimestampsPerSlot;
			cmd->copy_query_heap_results(_queries, query_type::timestamp, first, s.used,
				_query_readback, first * sizeof(uint64_t), sizeof(uint64_t));
		}
		s.fence_value = 0;
		s.pending = true;
		++_timing.recorded;
	}

	void ComputeDevice::set_timestamp_frequency(uint64_t f)
	{
		_timestamp_frequency = f;
	}

	void ComputeDevice::timing_collect(command_queue *queue)
	{
		if (!_timing.supported || _timestamp_frequency == 0)
			return;
		if (_query_fence.handle)
		{
			// Explicit DX12 command lists record EndQuery without ReShade's automatic readback.
			// The previous frame's resolves are submitted before this queue signal.
			const uint64_t signal = _query_fence_value + 1;
			const auto awaiting_signal = [this](const TimingSlot &s) {
				return s.pending && s.fence_value == 0 && s.frame < _effects_frame;
			};
			if (std::any_of(_slots.begin(), _slots.end(), awaiting_signal) && queue->signal(_query_fence, signal))
			{
				_query_fence_value = signal;
				for (TimingSlot &s : _slots)
					if (awaiting_signal(s))
						s.fence_value = signal;
			}
		}
		for (uint32_t i = 0; i < kTimingSlots; ++i)
		{
			TimingSlot &s = _slots[i];
			if (!s.pending || _effects_frame < s.frame + kTimingSlots - 1)
				continue;
			std::vector<uint64_t> ts(s.used);
			const uint32_t first = i * kTimestampsPerSlot;
			bool ready = false;
			if (_query_readback.handle)
			{
				void *data = nullptr;
				const uint64_t bytes = s.used * sizeof(uint64_t);
				if (s.fence_value && _device->get_completed_fence_value(_query_fence) >= s.fence_value &&
					_device->map_buffer_region(_query_readback, first * sizeof(uint64_t), bytes, map_access::read_only, &data))
				{
					std::memcpy(ts.data(), data, static_cast<size_t>(bytes));
					_device->unmap_buffer_region(_query_readback);
					ready = true;
				}
			}
			else
				ready = _device->get_query_heap_results(_queries, query_type::timestamp, first, s.used, ts.data(), sizeof(uint64_t));
			if (!ready)
			{
				++_timing.not_ready;
				continue;                                      // not ready yet: try next frame
			}
			s.pending = false;
			const double to_ms = 1000.0 / static_cast<double>(_timestamp_frequency);
			const double total = (static_cast<double>(ts.back()) - static_cast<double>(ts.front())) * to_ms;
			_timing.last_raw_ms = total;
			if (total <= 0.0 || total > 1000.0 || !std::is_sorted(ts.begin(), ts.end()))
			{
				++_timing.discarded;
				continue;                                      // a disjoint or wrapped interval
			}
			++_timing.read;
			std::lock_guard<std::mutex> lock(_mutex);
			const double a = 0.1;                              // EMA weight of a new frame
			_timing.last_ms = total;
			_timing.total_ms = _timing.total_ms == 0.0 ? total : _timing.total_ms + a * (total - _timing.total_ms);
			std::erase_if(_timing.stages, [&](const GpuTiming::Stage &stage) {
				return std::find(s.names.begin(), s.names.end(), stage.name) == s.names.end();
			});
			for (uint32_t k = 1; k < s.used; ++k)
			{
				const double ms = (ts[k] - ts[k - 1]) * to_ms;
				const std::string &name = s.names[k];
				auto it = std::find_if(_timing.stages.begin(), _timing.stages.end(), [&](const GpuTiming::Stage &st) { return st.name == name; });
				if (it == _timing.stages.end())
					_timing.stages.push_back({ name, ms });
				else
					it->ms += a * (ms - it->ms);
			}
		}
	}
}

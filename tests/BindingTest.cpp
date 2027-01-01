// Binding test: runs the add-on's own ComputeDevice and ShaderTracker against a mock of ReShade (tests/mock) on Direct3D 11, Direct3D 12
// and Vulkan, frame by frame, with the real manifest and effect. The mock follows ReShade's back ends where the add-on depends on them and
// reports what a debug layer would (see MockReShade.hpp). It is the test of everything between the kernels and ReShade: layouts,
// descriptors, constants, resource states, resource lifetimes, and what ReShade's own overlay needs to stay intact.
//
// Each run: start, effect reload, frames with a UI shader excluded, a depth buffer change, a window resize (ReShade resets the runtime),
// a resolution change before ReShade reloads, a frame without 3D work (frame generation), the effects rendered into a target of another
// size than the back buffer (as add-ons that call render_effects do: one rebuild, not one per frame), shutdown. A second kind of run
// switches between two depth buffers on every frame for 40 frames (some games make ReShade do that): the descriptor heap must not fill.
//
//   build: see tests/README.md      run: ./BindingTest <repository root>
#include "../addon/Compute/ComputeDevice.hpp"
#include "../addon/UIExclusion/MaskKernel.hpp"
#include "../addon/UIExclusion/ShaderTracker.hpp"
#include "mock/MockReShade.hpp"

#include <chrono>
#include <cstdio>
#include <fstream>
#include <regex>
#include <sstream>
#include <thread>

using namespace reshade::api;

extern std::map<std::string, std::vector<std::pair<std::string, std::string>>> g_mock_compiled_defines;

namespace
{
	std::string compiled_define(const std::string &source, const std::string &name)
	{
		for (const auto &[n, v] : g_mock_compiled_defines[source])
			if (n == name) return v;
		return "(not defined)";
	}

	std::string read_file(const std::filesystem::path &p)
	{
		std::ifstream f(p, std::ios::binary);
		std::stringstream ss;
		ss << f.rdbuf();
		return ss.str();
	}

	// The effect's uniforms with their default values (uniform <type> <name> < annotations > = <value>;).
	std::vector<mock::Runtime::Uniform> effect_uniforms(const std::string &fx, bool everything_on)
	{
		std::vector<mock::Runtime::Uniform> out;
		const std::regex decl(R"(\nuniform\s+(bool|int|uint|float)([234]?)\s+(\w+)\s*<)");
		for (auto it = std::sregex_iterator(fx.begin(), fx.end(), decl); it != std::sregex_iterator(); ++it)
		{
			mock::Runtime::Uniform u;
			const std::string type = (*it)[1], n = (*it)[2];
			u.name = (*it)[3];
			if (u.name == "framecount")
				continue;
			u.base = type == "float" ? format::r32_float : type == "bool" ? format::r32_typeless : type == "uint" ? format::r32_uint : format::r32_sint;
			u.rows = n.empty() ? 1 : static_cast<uint32_t>(std::stoi(n));
			u.cols = 1;
			// the default: '= value;' after the annotation block, before the next declaration
			const size_t start = static_cast<size_t>(it->position()) + it->length();
			const size_t next = fx.find("\nuniform", start);
			const std::string body = fx.substr(start, next == std::string::npos ? std::string::npos : next - start);
			std::smatch m;
			std::vector<double> v;
			if (std::regex_search(body, m, std::regex(R"(>\s*=\s*([^;]+);)")))
			{
				std::string val = m[1];
				val = std::regex_replace(val, std::regex(R"(float[234]\s*\(|\)|\s)"), "");
				if (val == "true") v.push_back(1); else if (val == "false") v.push_back(0);
				else { std::stringstream ss(val); std::string part; while (std::getline(ss, part, ',')) v.push_back(std::atof(part.c_str())); }
			}
			for (uint32_t k = 0; k < u.rows; ++k)
			{
				double x = k < v.size() ? v[k] : (v.empty() ? 0 : v.back());
				if (everything_on && type != "float") x = 1;    // every switch and mode on (debug views included)
				u.f[k] = static_cast<float>(x);
				u.i[k] = static_cast<int32_t>(x);
			}
			out.push_back(u);
		}
		return out;
	}

	struct Scenario
	{
		mock::Api api; bool everything_on; bool depth_switching; const char *name; bool no_present_event = false; bool performance_mode = false;
		bool group_passes = false; bool fog = false;
		std::vector<std::pair<std::string, std::string>> defines = {};   // set for the effect (compiled switches)
		std::vector<std::pair<std::string, float>> settings = {};        // uniform values (edge states)
	};

	int run(const std::filesystem::path &root, const Scenario &sc)
	{
		using namespace mock;
		Device dev(sc.api);
		Queue queue(dev);
		Runtime rt(dev, queue);
		CommandList game(dev, false);
		const std::string fx = read_file(root / "Compute Shader" / "CRCGI_Compute.fx");
		rt.fx_source = fx;
		if (sc.everything_on)
			for (const char *name : { "CRCGI_TILE_FLOW", "CRCGI_TILE_ATROUS", "CRCGI_SHARE_PROBE_DATA", "CRCGI_PACK_CASCADES", "CRCGI_TILE_EDGE_AA",
			                         "CRCGI_FP16" })
				rt.set_preprocessor_definition_for_effect("CRCGI_Compute.fx", name, "1");
		for (const auto &[name, value] : sc.defines)
			rt.set_preprocessor_definition_for_effect("CRCGI_Compute.fx", name.c_str(), value.c_str());
		rt.uniforms = effect_uniforms(fx, sc.everything_on);
		for (mock::Runtime::Uniform &u : rt.uniforms)
			for (const auto &[name, value] : sc.settings)
				if (u.name == name)
				{
					u.f[0] = value;
					u.i[0] = static_cast<int32_t>(value);
				}
		if (sc.performance_mode)
		{
			// The Handheld / Steam Deck quality tier's settings (the add-on's Quality Settings).
			const std::pair<const char *, float> tier[] = { { "RaysPerCell", 1.0f }, { "StepsNear", 4.0f }, { "StepsFar", 6.0f },
				{ "DenoiseIterations", 3.0f }, { "BroadSteps", 3.0f }, { "BitmaskSlices", 2.0f }, { "BitmaskSteps", 4.0f },
				{ "AdaptiveRays", 2.0f }, { "TemporalFrames", 16.0f }, { "OcclusionTemporalFrames", 16.0f } };
			for (mock::Runtime::Uniform &u : rt.uniforms)
				for (const auto &[name, value] : tier)
					if (u.name == name)
					{
						u.f[0] = value;
						u.i[0] = static_cast<int32_t>(value);
					}
		}
		rt.techniques = { { "Other.fx", "Other", true }, { "CRCGI_Compute.fx", "CRCGI", true } };

		// kernel outputs, from the resolved manifest (UAVn.Condition): the mock checks that many u registers per dispatch
		{
			crcgi::Manifest m;
			crcgi::ResolvedManifest r;
			std::string err;
			if (!crcgi::load_manifest(root / "Compute Shader" / "CRCGI_Compute.compute.ini", m, err) ||
				!crcgi::resolve_manifest(m, read_file(root / "Compute Shader" / m.compute_file), 1280, 720,
					[&](const std::string &name, std::string &value) {
						return crcgi::effective_definition(&rt, m.target_fx.c_str(), name.c_str(), value);
					}, r, err))
			{
				std::printf("manifest: %s\n", err.c_str());
				return 1;
			}
			for (const crcgi::ResolvedPass &p : r.passes)
				if (p.exists)
					dev.outputs_of_entry[p.src->kernel] = static_cast<uint32_t>(p.outputs.size());
			dev.outputs_of_entry[crcgi::kMaskKernelEntry] = 1;
			dev.outputs_of_entry[crcgi::kPreviewKernelEntry] = 3;
		}

		resource bb = {}, depth_tex = {}, font_tex = {};
		resource_view bb_rtv = {}, font_srv = {};
		auto make_screen = [&](uint32_t w, uint32_t h) {
			rt.width = w; rt.height = h;
			dev.create_resource(resource_desc(w, h, 1, 1, format::r8g8b8a8_unorm, 1, memory_heap::default_,
				resource_usage::render_target | resource_usage::copy_source | resource_usage::copy_dest | resource_usage::shader_resource), nullptr, resource_usage::render_target, &bb, nullptr);
			dev.res[bb.handle].name = "the back buffer";
			dev.create_resource_view(bb, resource_usage::render_target, resource_view_desc(format::r8g8b8a8_unorm), &bb_rtv);
			rt.back_buffer = bb;
		};
		auto make_depth = [&](uint32_t w, uint32_t h) {
			dev.create_resource(resource_desc(w, h, 1, 1, format::r32_float, 1, memory_heap::default_, resource_usage::shader_resource), nullptr, resource_usage::shader_resource, &depth_tex, nullptr);
			dev.res[depth_tex.handle].name = "the depth texture";
			dev.create_resource_view(depth_tex, resource_usage::shader_resource, resource_view_desc(format::r32_float), &rt.depth);
		};
		make_screen(1280, 720);
		make_depth(1280, 720);
		dev.create_resource(resource_desc(512, 512, 1, 1, format::r8g8b8a8_unorm, 1, memory_heap::default_, resource_usage::shader_resource), nullptr, resource_usage::shader_resource, &font_tex, nullptr);
		dev.create_resource_view(font_tex, resource_usage::shader_resource, resource_view_desc(format::r8g8b8a8_unorm), &font_srv);

		crcgi::ShaderTracker tracker;
		crcgi::ComputeDevice compute(tracker);
		compute.set_timing_detail(true);            // the Optimization Helper tab is open: per-pass timestamps
		compute.set_optimization(crcgi::kGroupPasses, sc.group_passes);
		compute.set_paths(root / "Compute Shader", std::filesystem::temp_directory_path() / "crcgi_binding_test");
		tracker.on_init_device(&dev);
		tracker.on_init_command_list(&game);
		compute.on_init_device(&dev);

		// A UI shader of the game (excluded on the APIs whose snapshot is taken at the draw).
		const char ui_ps[] = "ui pixel shader bytecode";
		shader_desc ps = {}; ps.code = ui_ps; ps.code_size = sizeof(ui_ps);
		pipeline_subobject sub = { pipeline_subobject_type::pixel_shader, 1, &ps };
		const pipeline ui_pipe = { 0x777777 };
		tracker.on_init_pipeline(&dev, 1, &sub, ui_pipe);
		// ... a world shader drawn before it, and an overlay shader drawn after it (frame order: world, HUD, overlay)
		const char world_ps[] = "world pixel shader bytecode", late_ps[] = "overlay pixel shader bytecode", fog_ps[] = "fog pixel shader bytecode";
		const pipeline world_pipe = { 0x777778 }, late_pipe = { 0x777779 }, fog_pipe = { 0x77777A };
		{
			shader_desc d = {}; d.code = world_ps; d.code_size = sizeof(world_ps);
			pipeline_subobject so = { pipeline_subobject_type::pixel_shader, 1, &d };
			tracker.on_init_pipeline(&dev, 1, &so, world_pipe);
			d.code = late_ps; d.code_size = sizeof(late_ps);
			tracker.on_init_pipeline(&dev, 1, &so, late_pipe);
			d.code = fog_ps; d.code_size = sizeof(fog_ps);
			tracker.on_init_pipeline(&dev, 1, &so, fog_pipe);
		}
		if (sc.fog)
			tracker.set_fog(crcgi::fnv1a64(fog_ps, sizeof(fog_ps)), true, "Fog");
		const uint64_t ui_hash = crcgi::fnv1a64(ui_ps, sizeof(ui_ps)), world_hash = crcgi::fnv1a64(world_ps, sizeof(world_ps)),
			late_hash = crcgi::fnv1a64(late_ps, sizeof(late_ps));
		// the UI Exclusion tab is open: the list is collected, and the HUD shader is selected (Blink off, so it is captured every frame)
		tracker.set_analysis(true);
		tracker.set_blink(false);
		tracker.set_hunted(ui_hash);
		if (sc.api != Api::vulkan)
			tracker.exclude(crcgi::fnv1a64(ui_ps, sizeof(ui_ps)), true, true, "HUD");

		auto start_runtime = [&]() {
			compute.on_init_runtime(&rt);
			// ReShade compiles the effects (with the macro the add-on set), then reports the reload.
			compute.on_reloaded_effects(&rt);
		};
		start_runtime();

		const int frames = sc.depth_switching ? 40 : 14;
		const int real_frames = sc.depth_switching ? frames : frames - 1;
		resource second_depth_tex = {};
		resource_view second_depth = {}, first_depth = {};
		if (sc.depth_switching)
		{
			first_depth = rt.depth;
			dev.create_resource(resource_desc(1280, 720, 1, 1, format::r32_float, 1, memory_heap::default_, resource_usage::shader_resource), nullptr, resource_usage::shader_resource, &second_depth_tex, nullptr);
			dev.res[second_depth_tex.handle].name = "the depth texture";
			dev.create_resource_view(second_depth_tex, resource_usage::shader_resource, resource_view_desc(format::r32_float), &second_depth);
		}
		color_space swapchain_color_space = color_space::srgb_nonlinear;
		bool layer_count_seen = false, shader_seen = false, shader_count_seen = false;
		int frames_run = 0;
		uint32_t pipelines_before_target_change = 0;
		resource other_target = {};
		resource_view other_rtv = {};
		uint32_t total_dispatches_at_last = 0;
		bool composite_ok = true;
		int fog_frames = 0, screen_frames = 0;
		std::string fog_note_seen;
		for (int frame = 0; frame < frames; ++frame)
		{
			// the game: 3D work (except the frame-generation frame), then its HUD on the back buffer
			const bool generated = !sc.depth_switching && frame == 11;
			if (sc.depth_switching)
				rt.depth = (frame % 2) ? second_depth : first_depth;
			tracker.on_bind_render_targets(&game, 1, &bb_rtv, resource_view{ 1 });
			if (!generated)
			{
				tracker.on_clear_depth(&game);
				tracker.on_bind_pipeline(&game, pipeline_stage::all_graphics, world_pipe);
				tracker.on_draw(&game, 300, 1);
				tracker.on_bind_pipeline(&game, pipeline_stage::all_graphics, fog_pipe);    // full-screen fog over the world
				tracker.on_draw(&game, 3, 1);
				tracker.on_bind_pipeline(&game, pipeline_stage::all_graphics, ui_pipe);
				tracker.on_draw(&game, 6, 1);
				tracker.on_bind_pipeline(&game, pipeline_stage::all_graphics, late_pipe);
				tracker.on_draw(&game, 6, 1);
			}
			if (!sc.no_present_event)                     // (a ReShade whose present event never reaches the add-on)
				compute.on_present(swapchain_color_space);

			// ReShade: the effects (the add-on runs before CRCGI's technique, after the one in front of it), then its overlay
			command_list *cmd = queue.get_immediate_command_list();
			const resource_view target = other_rtv.handle ? other_rtv : bb_rtv;
			compute.on_begin_effects(&rt, cmd, target);
			for (size_t t = 0; t < rt.techniques.size(); ++t)
			{
				if (rt.techniques[t].name == "CRCGI")
				{
					std::vector<resource_view> reads;
					for (const char *s : { "CRCGI_DEN_OUT", "CRCGI_UIMASK", "CRCGI_STATUS", "CRCGI_TM", "CRCGI_LUM", "CRCGI_EDGES" })
					{
						const auto it = rt.semantic.find(s);
						if (it == rt.semantic.end() || it->second.handle == 0) { if (std::strcmp(s, "CRCGI_EDGES") != 0) composite_ok = false; continue; }
						reads.push_back(it->second);
					}
					if (sc.everything_on)
					{
						const auto it = rt.semantic.find("CRCGI_EDGE_TILES");
						if (it == rt.semantic.end() || it->second.handle == 0)
							composite_ok = false;
						else
							reads.push_back(it->second);
					}
					queue.list.effect_reads(reads, "CRCGI composite");
				}
				compute.on_render_technique(&rt, effect_technique{ t + 1 }, cmd, target);
			}
			compute.on_finish_effects(&rt, cmd);
			// (frame 9: the first frame at the size the picture changed to without a reload; the captures are still the old size)
			if (!generated && !other_rtv.handle && (sc.depth_switching || frame != 9))
			{
				++screen_frames;
				if (compute.fog_note().empty())
					++fog_frames;
				else
					fog_note_seen = compute.fog_note() + " (frame " + std::to_string(frame) + ")";
			}
			queue.list.overlay_draw(font_srv);
			// the overlay with the UI Exclusion tab open: it draws the preview textures and asks for the next ones
			{
				const crcgi::UIPreview pv = compute.preview();
				if (pv.valid)
					queue.list.effect_reads({ pv.layer, pv.picture, pv.mask }, "the overlay's preview");
				if (pv.shader_valid)
					queue.list.effect_reads({ pv.shader_layer }, "the overlay's preview of the selected shader");
				layer_count_seen |= pv.layer_texels == dev.fake_counts[0];
				shader_seen |= pv.shader_valid && pv.shader == ui_hash && !pv.shader_vs_picture;
				shader_count_seen |= pv.shader_valid && pv.shader_texels == dev.fake_counts[1];
				compute.request_preview();
			}
			tracker.end_effects_frame();
			rt.framecount++;
			if (!generated && dev.dispatches_this_frame > 0) ++frames_run;
			// (frame generation is detected at the present event: without it every frame is a rendered one)
			if (generated && dev.dispatches_this_frame > 0 && !sc.no_present_event) dev.log.error("a generated frame ran the passes");
			dev.end_frame({ &queue.list, &game });

			if (!sc.depth_switching && frame == 3)
			{
				// the depth buffer the game uses changes (ReShade binds another one)
				const resource old_tex = depth_tex; const resource_view old_view = rt.depth;
				make_depth(rt.width, rt.height);
				queue.wait_idle();
				dev.destroy_resource_view(old_view); dev.destroy_resource(old_tex);
			}
			if (!sc.depth_switching && frame == 5)
			{
				// window resize: ReShade waits for the GPU, resets the runtime and starts it again at the new size
				queue.wait_idle();
				compute.on_destroy_runtime(&rt);
				dev.destroy_resource_view(bb_rtv); dev.destroy_resource(bb);
				dev.destroy_resource_view(rt.depth); dev.destroy_resource(depth_tex);
				swapchain_color_space = color_space::hdr10_st2084;   // the game switched to HDR10 with the resize
				make_screen(1600, 900);
				make_depth(1600, 900);
				start_runtime();
			}
			if (!sc.depth_switching && frame == 8)
			{
				// the picture changes size before ReShade reloaded (the add-on rebuilds by itself in the frame)
				queue.wait_idle();
				dev.destroy_resource_view(bb_rtv); dev.destroy_resource(bb);
				make_screen(1920, 1080);
			}
			if (!sc.depth_switching && frame == 11)
			{
				// from now on an add-on renders the effects into its own 960 x 540 target (the back buffer stays as it is)
				dev.create_resource(resource_desc(960, 540, 1, 1, format::r16g16b16a16_float, 1, memory_heap::default_,
					resource_usage::render_target | resource_usage::copy_source | resource_usage::copy_dest | resource_usage::shader_resource), nullptr, resource_usage::render_target, &other_target, nullptr);
				dev.res[other_target.handle].name = "the add-on's target";
				dev.create_resource_view(other_target, resource_usage::render_target, resource_view_desc(format::r16g16b16a16_float), &other_rtv);
				pipelines_before_target_change = dev.pipelines_created;
			}
			total_dispatches_at_last = dev.dispatches;
		}
		// the preview, and ReShade's BUFFER_COLOR_SPACE reaching the kernels
		{
			const crcgi::UIPreview pv = compute.preview();
			if (!pv.valid || pv.width == 0) dev.log.error("the UI preview was never made" + (pv.error.empty() ? std::string() : ": " + pv.error));
			else if (pv.frames_ago > 2) dev.log.error("the UI preview is " + std::to_string(pv.frames_ago) + " frames old");
			// (each rebuild starts the preview over; these must have arrived at some point)
			if (!layer_count_seen)
				dev.log.error("the captured layer's coverage never read back what the GPU wrote (" + std::to_string(dev.fake_counts[0]) + ")");
			if (!shader_seen)
				dev.log.error("the selected shader's layer was never captured (against the draw after it)");
			if (!shader_count_seen)
				dev.log.error("the selected shader's coverage never read back what the GPU wrote (" + std::to_string(dev.fake_counts[1]) + ")");
			// the list: frame order, the last drawn first
			const std::vector<crcgi::ShaderCandidate> list = tracker.candidates();
			const uint64_t fog_hash = crcgi::fnv1a64(fog_ps, sizeof(fog_ps));
			if (list.size() < 4 || list[0].ps != late_hash || list[1].ps != ui_hash || list[2].ps != fog_hash || list[3].ps != world_hash)
				dev.log.error("the shader list is not in frame order with the last drawn first");
			// (the swap chain's color space comes with the present event: without it the kernels stay on SDR)
			const std::string want = (sc.depth_switching || sc.no_present_event) ? "1" : "3";
			if (compiled_define("CRCGI_Compute.hlsl", "BUFFER_COLOR_SPACE") != want)
				dev.log.error("the kernels were compiled with BUFFER_COLOR_SPACE " + compiled_define("CRCGI_Compute.hlsl", "BUFFER_COLOR_SPACE") + ", the swap chain's is " + want);
			if (compiled_define("CRCGI_UIPreview.hlsl", "CRCGI_PREVIEW_COLOR_SPACE") != want)
				dev.log.error("the preview was compiled for color space " + compiled_define("CRCGI_UIPreview.hlsl", "CRCGI_PREVIEW_COLOR_SPACE") + ", the swap chain's is " + want);
			g_mock_compiled_defines.clear();
		}
		// while it runs, nothing is reported as the reason it doesn't; with the technique off, that is the reason
		if (!compute.why_not_running().empty())
			dev.log.error("while running, the overlay is told it does not run: " + compute.why_not_running());
		if (compute.report().find("the passes ran") == std::string::npos)
			dev.log.error("the report is incomplete");
		{
			rt.techniques[1].enabled = false;
			compute.on_begin_effects(&rt, queue.get_immediate_command_list(), bb_rtv);
			compute.on_finish_effects(&rt, queue.get_immediate_command_list());
			if (compute.why_not_running().find("not enabled") == std::string::npos)
				dev.log.error("with the technique off, the reason given is '" + compute.why_not_running() + "'");
			rt.techniques[1].enabled = true;
		}
		// fog layer: captured, and the picture copy taken from before it, on every real frame on the screen-sized target
		if (sc.fog && fog_frames != screen_frames)
			dev.log.error("fog layer used on " + std::to_string(fog_frames) + " of " + std::to_string(screen_frames) + " frames: " + fog_note_seen);
		if (!sc.fog && !fog_note_seen.empty())
			dev.log.error("a fog note without fog layers: " + fog_note_seen);
		// the Optimization Helper tab: GPU time measured, per stage
		const crcgi::GpuTiming timing = compute.timing();
		std::string timing_line = ", measured " + std::to_string(timing.total_ms).substr(0, 5) + " ms in " + std::to_string(timing.stages.size()) + " stages";
		for (const crcgi::ManifestStatus &m : compute.manifest_status())
			if (m.pass_groups > 0)
				timing_line += ", " + std::to_string(m.pass_groups) + " barrier groups";
		if (!timing.supported) dev.log.error("timing: reported as unsupported");
		else if (timing.total_ms <= 0.0) dev.log.error("timing: no GPU time was ever measured (the Optimization Estimation tab waits forever)");
		else if (timing.stages.size() < 10) dev.log.error("timing: only " + std::to_string(timing.stages.size()) + " stages measured");
		queue.wait_idle();
		compute.on_destroy_runtime(&rt);
		compute.on_destroy_device(&dev);
		tracker.on_destroy_command_list(&game);
		tracker.on_destroy_device(&dev);
		dev.execute_all();

		// what must have happened
		const std::string state_line = timing_line.substr(2) + ", frames run " + std::to_string(frames_run) + "/" + std::to_string(real_frames) + ", dispatches " +
			std::to_string(total_dispatches_at_last) + (sc.api == Api::d3d12 ? ", transient descriptors per frame (max) " +
			std::to_string(dev.max_transient_per_frame) + ", static view descriptors (peak) " + std::to_string(dev.static_views_used) : std::string());
		const uint32_t per_build = dev.pipelines_created - pipelines_before_target_change;
		if (sc.depth_switching)
			;
		else if (pipelines_before_target_change == 0 || per_build == 0)
			dev.log.error("the add-on did not rebuild for the effects' target of another size");
		else if (per_build > dev.outputs_of_entry.size() + 1)
			dev.log.error("the add-on rebuilt more than once for the effects' target of another size (" + std::to_string(per_build) + " pipelines)");
		if (frames_run != real_frames) dev.log.error("the passes did not run on every real frame (" + std::to_string(frames_run) + " of " + std::to_string(real_frames) + ")");
		if (sc.api == Api::d3d12 && dev.static_views_used > Device::kStaticViews / 4)
			dev.log.error("the add-on holds more than a quarter of ReShade's descriptor heap (" + std::to_string(dev.static_views_used) + " of " +
				std::to_string(Device::kStaticViews) + "; ReShade's effects need the rest)");
		if (!composite_ok) dev.log.error("the effect's textures were not all bound by semantic");
		if (sc.api == Api::d3d12 && dev.max_transient_per_frame > 256)
			dev.log.error("too many transient descriptors per frame (" + std::to_string(dev.max_transient_per_frame) + "; ReShade's ring holds 2048 for everything)");
		for (const auto &[level, text] : reshade::log::lines())
			if (level == reshade::log::level::error) dev.log.error("add-on log: " + text);
		reshade::log::lines().clear();
		for (const auto &[a, b] : dev.res)
			if (b.alive && b.name != "the back buffer" && b.name != "the depth texture" && b.name != "the add-on's target" && a != font_tex.handle)
			{
				dev.log.error("a resource the add-on created was never destroyed");
				break;
			}
		for (const auto &[h, t] : dev.tables)
			if (t.alive) { dev.log.error("a descriptor table was never freed"); break; }

		std::printf("%-12s %-17s %s: %s\n", api_name(sc.api), sc.name, dev.log.errors.empty() ? "PASS" : "FAIL", state_line.c_str());
		for (const std::string &e : dev.log.errors)
			std::printf("    - %s%s\n", e.c_str(), dev.log.counts[e] > 1 ? (" (x" + std::to_string(dev.log.counts[e]) + ")").c_str() : "");
		return dev.log.errors.empty() ? 0 : 1;
	}

	// The effect resolution follows CRCGI_RESOLUTION_DIVISOR wherever the user sets it (ReShade's three scopes, in ReShade's order: the
	// effect's own, the preset's, the global ones), the kernels are compiled with it, and an effect and add-on that read different values
	// stop the build with an error instead of running (v2.8 read the effect's scope only: a preset or global divisor changed the effect
	// but not the kernels, so the GPU time stayed the same at every divisor).
	int run_divisor(const std::filesystem::path &root, mock::Api api)
	{
		using namespace mock;
		Device dev(api);
		Queue queue(dev);
		Runtime rt(dev, queue);
		const char *fxn = "CRCGI_Compute.fx";
		const std::string fx = read_file(root / "Compute Shader" / fxn);
		rt.fx_source = fx;
		rt.uniforms = effect_uniforms(fx, false);
		rt.techniques = { { fxn, "CRCGI", true } };
		resource bb = {}, depth_tex = {};
		dev.create_resource(resource_desc(1280, 720, 1, 1, format::r8g8b8a8_unorm, 1, memory_heap::default_,
			resource_usage::render_target | resource_usage::copy_source | resource_usage::copy_dest | resource_usage::shader_resource), nullptr, resource_usage::render_target, &bb, nullptr);
		dev.res[bb.handle].name = "the back buffer";
		rt.back_buffer = bb;
		dev.create_resource(resource_desc(1280, 720, 1, 1, format::r32_float, 1, memory_heap::default_, resource_usage::shader_resource), nullptr, resource_usage::shader_resource, &depth_tex, nullptr);
		dev.res[depth_tex.handle].name = "the depth texture";
		dev.create_resource_view(depth_tex, resource_usage::shader_resource, resource_view_desc(format::r32_float), &rt.depth);
		crcgi::ShaderTracker tracker;
		crcgi::ComputeDevice compute(tracker);
		compute.set_paths(root / "Compute Shader", std::filesystem::temp_directory_path() / "crcgi_binding_test");
		tracker.on_init_device(&dev);
		compute.on_init_device(&dev);
		compute.on_init_runtime(&rt);

		std::string steps;
		// ReShade reloads the effect after a definition changed; the add-on must rebuild with the effect's value.
		auto expect = [&](const char *what, int divisor) {
			g_mock_compiled_defines.clear();
			compute.on_reloaded_effects(&rt);
			const std::vector<crcgi::ManifestStatus> ms = compute.manifest_status();
			const crcgi::ManifestStatus *m = ms.empty() ? nullptr : &ms[0];
			const uint32_t want_w = 1280 / divisor, want_h = 720 / divisor;
			if (m == nullptr || m->state != "running")
				dev.log.error(std::string(what) + ": not running (" + (m ? m->state : "no manifest") + ")");
			else if (m->effect_width != want_w || m->effect_height != want_h)
				dev.log.error(std::string(what) + ": effect resolution " + std::to_string(m->effect_width) + " x " + std::to_string(m->effect_height) +
					", want " + std::to_string(want_w) + " x " + std::to_string(want_h));
			else if (compiled_define("CRCGI_Compute.hlsl", "CRCGI_RESOLUTION_DIVISOR") != std::to_string(divisor))
				dev.log.error(std::string(what) + ": kernels compiled with CRCGI_RESOLUTION_DIVISOR " + compiled_define("CRCGI_Compute.hlsl", "CRCGI_RESOLUTION_DIVISOR"));
			else if (m->defines_checked < 10)
				dev.log.error(std::string(what) + ": only " + std::to_string(m->defines_checked) + " definitions checked against the effect");
			steps += " " + std::to_string(divisor);
		};
		const std::string def = rt.compiled_value(fxn, "CRCGI_RESOLUTION_DIVISOR");
		expect("effect default", std::atoi(def.c_str()));
		rt.defines[{ "PRESET", "CRCGI_RESOLUTION_DIVISOR" }] = "2";
		expect("preset divisor 2", 2);
		rt.defines[{ "PRESET", "CRCGI_RESOLUTION_DIVISOR" }] = "4";
		expect("preset divisor 4", 4);
		rt.defines[{ "GLOBAL", "CRCGI_RESOLUTION_DIVISOR" }] = "1";
		expect("preset 4 over global 1", 4);
		rt.defines[{ fxn, "CRCGI_RESOLUTION_DIVISOR" }] = "2";
		expect("effect 2 over preset 4 and global 1", 2);
		rt.defines.erase({ fxn, "CRCGI_RESOLUTION_DIVISOR" });
		rt.defines.erase({ "PRESET", "CRCGI_RESOLUTION_DIVISOR" });
		expect("global divisor 1", 1);
		rt.defines.erase({ "GLOBAL", "CRCGI_RESOLUTION_DIVISOR" });
		rt.defines[{ "GLOBAL", "CRCGI_RESOLUTION_DIVISOR" }] = "2";
		expect("global divisor 2", 2);
		// A ReShade that hides the preset and global scopes from the add-on: the effect and the kernels differ, and the build must say so.
		rt.old_reshade_scopes = true;
		rt.defines[{ "GLOBAL", "CRCGI_RESOLUTION_DIVISOR" }] = def == "4" ? "2" : "4";
		compute.on_reloaded_effects(&rt);
		{
			const std::vector<crcgi::ManifestStatus> ms = compute.manifest_status();
			if (ms.empty() || ms[0].state.find("different preprocessor definitions") == std::string::npos ||
				ms[0].state.find("CRCGI_RESOLUTION_DIVISOR") == std::string::npos)
				dev.log.error("a definition the add-on cannot see did not stop the build (" + (ms.empty() ? std::string("no manifest") : ms[0].state) + ")");
			else
				steps += ", mismatch refused";
		}
		for (auto &[level, text] : reshade::log::lines())
			(void)level, (void)text;
		reshade::log::lines().clear();                       // (the refused build logs its error, as it should)
		queue.wait_idle();
		compute.on_destroy_runtime(&rt);
		compute.on_destroy_device(&dev);
		tracker.on_destroy_device(&dev);
		dev.execute_all();
		g_mock_compiled_defines.clear();
		std::printf("%-12s %-17s %s: divisors%s\n", api_name(api), "divisor scopes", dev.log.errors.empty() ? "PASS" : "FAIL", steps.c_str());
		for (const std::string &e : dev.log.errors)
			std::printf("    - %s\n", e.c_str());
		return dev.log.errors.empty() ? 0 : 1;
	}

	// The frame loop of the runs below: the game's present, ReShade's effects (the add-on before CRCGI's technique), the end of the frame.
	struct MiniRig
	{
		mock::Device dev;
		mock::Queue queue;
		mock::Runtime rt;
		resource bb = {}, depth_tex = {};
		resource_view bb_rtv = {};
		crcgi::ShaderTracker tracker;
		crcgi::ComputeDevice compute;
		explicit MiniRig(mock::Api api) : dev(api), queue(dev), rt(dev, queue), compute(tracker) {}

		void screen(uint32_t w, uint32_t h)
		{
			if (bb.handle)
			{
				queue.wait_idle();
				dev.destroy_resource_view(bb_rtv); dev.destroy_resource(bb);
				dev.destroy_resource_view(rt.depth); dev.destroy_resource(depth_tex);
			}
			rt.width = w; rt.height = h;
			dev.create_resource(resource_desc(w, h, 1, 1, format::r8g8b8a8_unorm, 1, memory_heap::default_,
				resource_usage::render_target | resource_usage::copy_source | resource_usage::copy_dest | resource_usage::shader_resource), nullptr, resource_usage::render_target, &bb, nullptr);
			dev.res[bb.handle].name = "the back buffer";
			dev.create_resource_view(bb, resource_usage::render_target, resource_view_desc(format::r8g8b8a8_unorm), &bb_rtv);
			rt.back_buffer = bb;
			dev.create_resource(resource_desc(w, h, 1, 1, format::r32_float, 1, memory_heap::default_, resource_usage::shader_resource), nullptr, resource_usage::shader_resource, &depth_tex, nullptr);
			dev.res[depth_tex.handle].name = "the depth texture";
			dev.create_resource_view(depth_tex, resource_usage::shader_resource, resource_view_desc(format::r32_float), &rt.depth);
		}
		void start(const std::filesystem::path &root)
		{
			const std::string fx = read_file(root / "Compute Shader" / "CRCGI_Compute.fx");
			rt.fx_source = fx;
			rt.uniforms = effect_uniforms(fx, false);
			rt.techniques = { { "CRCGI_Compute.fx", "CRCGI", true } };
			compute.set_paths(root / "Compute Shader", std::filesystem::temp_directory_path() / "crcgi_binding_test");
			tracker.on_init_device(&dev);
			compute.on_init_device(&dev);
			compute.on_init_runtime(&rt);
			compute.on_reloaded_effects(&rt);
		}
		void set(const char *name, float value)
		{
			for (mock::Runtime::Uniform &u : rt.uniforms)
				if (u.name == name) { u.f[0] = value; u.i[0] = static_cast<int32_t>(value); }
		}
		void frame(color_space cs = color_space::srgb_nonlinear)
		{
			compute.on_present(cs);
			command_list *cmd = queue.get_immediate_command_list();
			compute.on_begin_effects(&rt, cmd, bb_rtv);
			for (size_t t = 0; t < rt.techniques.size(); ++t)
				compute.on_render_technique(&rt, effect_technique{ t + 1 }, cmd, bb_rtv);
			compute.on_finish_effects(&rt, cmd);
			tracker.end_effects_frame();
			rt.framecount++;
			dev.end_frame({ &queue.list });
		}
		crcgi::ManifestStatus status() const { const auto ms = compute.manifest_status(); return ms.empty() ? crcgi::ManifestStatus{} : ms[0]; }
		int finish(const char *name, const std::string &line)
		{
			queue.wait_idle();
			compute.on_destroy_runtime(&rt);
			compute.on_destroy_device(&dev);
			tracker.on_destroy_device(&dev);
			dev.execute_all();
			for (const auto &[level, text] : reshade::log::lines())
				if (level == reshade::log::level::error) dev.log.error("add-on log: " + text);
			reshade::log::lines().clear();
			for (const auto &[a, b] : dev.res)
				if (b.alive && b.name != "the back buffer" && b.name != "the depth texture")
				{
					dev.log.error("a resource the add-on created was never destroyed");
					break;
				}
			for (const auto &[h, t] : dev.tables)
				if (t.alive) { dev.log.error("a descriptor table was never freed"); break; }
			g_mock_compiled_defines.clear();
			std::printf("%-12s %-17s %s: %s\n", api_name(dev.api_kind), name, dev.log.errors.empty() ? "PASS" : "FAIL", line.c_str());
			for (const std::string &e : dev.log.errors)
				std::printf("    - %s%s\n", e.c_str(), dev.log.counts[e] > 1 ? (" (x" + std::to_string(dev.log.counts[e]) + ")").c_str() : "");
			return dev.log.errors.empty() ? 0 : 1;
		}
	};

	// Texture residency: the textures of a module switched off at run time are freed after the add-on's grace period and made again
	// (cleared) the first frame it is back on; the passes run on every frame through both changes.
	int run_residency(const std::filesystem::path &root, mock::Api api)
	{
		MiniRig g(api);
		g.screen(1280, 720);
		g.start(root);
		std::string line;
		auto mib = [](uint64_t b) { return std::to_string((b + (1u << 19)) >> 20); };
		for (int f = 0; f < 4; ++f) g.frame();
		const crcgi::ManifestStatus on = g.status();
		if (on.state != "running") g.dev.log.error("not running: " + on.state);
		if (on.memory_bytes == 0 || on.memory_bytes > on.memory_bytes_all)
			g.dev.log.error("resident memory " + mib(on.memory_bytes) + " MiB, all " + mib(on.memory_bytes_all) + " MiB");
		line += "GI on " + mib(on.memory_bytes) + " MiB of " + mib(on.memory_bytes_all);
		g.set("Intensity", 0.0f);                              // the GI off (the occlusion keeps running)
		const uint32_t before = g.dev.dispatches;
		for (int f = 0; f < 250; ++f) g.frame();
		const crcgi::ManifestStatus off = g.status();
		if (g.dev.dispatches == before) g.dev.log.error("nothing ran with the GI off");
		if (off.memory_bytes >= on.memory_bytes)
			g.dev.log.error("the GI's textures were not freed (" + mib(off.memory_bytes) + " MiB resident with the GI off)");
		line += ", GI off " + mib(off.memory_bytes) + " MiB";
		g.set("OcclusionAmount", 0.0f);                        // and the occlusion off
		for (int f = 0; f < 250; ++f) g.frame();
		const crcgi::ManifestStatus none = g.status();
		if (none.memory_bytes >= off.memory_bytes)
			g.dev.log.error("the occlusion's textures were not freed (" + mib(none.memory_bytes) + " MiB)");
		line += ", both off " + mib(none.memory_bytes) + " MiB";
		g.set("Intensity", 1.0f);
		g.set("OcclusionAmount", 1.0f);
		g.frame();
		const crcgi::ManifestStatus back = g.status();
		if (back.state != "running" || back.memory_bytes != on.memory_bytes)
			g.dev.log.error("back on: " + back.state + ", " + mib(back.memory_bytes) + " MiB (was " + mib(on.memory_bytes) + ")");
		line += ", back on " + mib(back.memory_bytes) + " MiB";
		for (int f = 0; f < 3; ++f) g.frame();
		return g.finish("residency", line);
	}

	// CPU offload: once the settings rest, the passes run kernels with the settings built in; a changed setting goes back to the normal
	// kernels in the same frame; switching it off, rebuilding and leaving while it compiles free everything (the mock checks each pipeline).
	int run_built_in(const std::filesystem::path &root, mock::Api api)
	{
		MiniRig g(api);
		g.screen(1280, 720);
		g.start(root);
		const auto running = [&] { return g.status().built_in.find("kernels run with the current settings") != std::string::npos; };
		const auto wait = [&] {
			const auto t0 = std::chrono::steady_clock::now();
			while (!running() && std::chrono::steady_clock::now() - t0 < std::chrono::seconds(20))
			{
				g.frame();
				std::this_thread::sleep_for(std::chrono::milliseconds(5));
			}
			return running();
		};
		g.frame();
		if (!g.status().built_in.empty()) g.dev.log.error("built in although it is switched off");
		const uint32_t normal = g.dev.pipelines_created;
		for (int f = 0; f < 3; ++f) g.frame();
		if (g.dev.pipelines_created != normal) g.dev.log.error("kernels were made although it is switched off");
		g.compute.set_optimization(crcgi::kBuiltInSettings, true);
		g.frame();
		if (running()) g.dev.log.error("built in before anything was compiled");
		if (!wait()) g.dev.log.error("the settings were never built in: " + g.status().built_in);
		const uint32_t built = g.dev.pipelines_created - normal;
		if (built < 30) g.dev.log.error("only " + std::to_string(built) + " kernels were built");
		const uint32_t dispatches = g.dev.dispatches;
		g.frame();
		if (g.dev.dispatches == dispatches) g.dev.log.error("nothing ran with the settings built in");
		g.set("Intensity", 0.7f);
		g.frame();
		if (running()) g.dev.log.error("a changed setting did not go back to the normal kernels at once");
		g.set("Intensity", 0.8f);
		if (!wait()) g.dev.log.error("the changed settings were never built in: " + g.status().built_in);
		for (int f = 0; f < 20; ++f) g.frame();               // the replaced kernels are destroyed
		g.compute.on_reloaded_effects(&g.rt);                  // a rebuild drops them
		g.frame();
		if (running() || g.status().state != "running") g.dev.log.error("after a reload: " + g.status().state + ", " + g.status().built_in);
		if (!wait()) g.dev.log.error("not built in after a reload: " + g.status().built_in);
		g.compute.set_optimization(crcgi::kBuiltInSettings, false);
		for (int f = 0; f < 20; ++f) g.frame();
		if (!g.status().built_in.empty()) g.dev.log.error("still built in after it was switched off");
		g.compute.set_optimization(crcgi::kBuiltInSettings, true);
		g.set("Intensity", 0.9f);
		g.frame();
		std::this_thread::sleep_for(std::chrono::milliseconds(2050));
		g.frame();                                             // it starts, and the game leaves
		size_t alive = 0;
		const int result = g.finish("settings built in", std::to_string(built) + " kernels");
		for (const auto &[h, p] : g.dev.pipes) alive += p.alive ? 1 : 0;
		if (alive != 0)
			std::printf("    - %zu pipelines were never destroyed\n", alive);
		return result + (alive != 0 ? 1 : 0);
	}

	// The common screen sizes (one build each, a few frames), with SDR, scRGB and HDR10 swap chains: the kernels follow the color space.
	int run_sizes(const std::filesystem::path &root, mock::Api api)
	{
		MiniRig g(api);
		g.screen(1920, 1080);
		g.start(root);
		std::string line;
		const struct { uint32_t w, h; color_space cs; const char *want; } sizes[] = {
			{ 1920, 1080, color_space::srgb_nonlinear, "1" }, { 2560, 1440, color_space::extended_srgb_linear, "2" },
			{ 3440, 1440, color_space::hdr10_st2084, "3" }, { 1366, 768, color_space::srgb_nonlinear, "1" }, { 1280, 720, color_space::srgb_nonlinear, "1" } };
		for (const auto &s : sizes)
		{
			if (s.w != g.rt.width || s.h != g.rt.height)
			{
				g.queue.wait_idle();
				g.compute.on_destroy_runtime(&g.rt);
				g.screen(s.w, s.h);
				g.compute.on_init_runtime(&g.rt);
				g.compute.on_present(s.cs);                    // ReShade: the swap chain's present comes before the reload completes
				g.compute.on_reloaded_effects(&g.rt);
			}
			for (int f = 0; f < 3; ++f) g.frame(s.cs);
			const crcgi::ManifestStatus m = g.status();
			if (m.state != "running")
				g.dev.log.error(std::to_string(s.w) + " x " + std::to_string(s.h) + ": " + m.state);
			if (compiled_define("CRCGI_Compute.hlsl", "BUFFER_COLOR_SPACE") != s.want)
				g.dev.log.error(std::to_string(s.w) + " x " + std::to_string(s.h) + ": compiled for color space " + compiled_define("CRCGI_Compute.hlsl", "BUFFER_COLOR_SPACE") + ", want " + s.want);
			line += (line.empty() ? "" : ", ") + std::to_string(s.w) + "x" + std::to_string(s.h) + " " + std::to_string(m.memory_bytes >> 20) + " MiB";
		}
		return g.finish("screen sizes", line);
	}
}

int main(int argc, char **argv)
{
	const std::filesystem::path root = argc > 1 ? argv[1] : ".";
	int failed = 0;
	for (mock::Api api : { mock::Api::d3d11, mock::Api::d3d12, mock::Api::vulkan, mock::Api::opengl })
		failed += run_divisor(root, api);
	for (mock::Api api : { mock::Api::d3d11, mock::Api::d3d12, mock::Api::vulkan, mock::Api::opengl })
	{
		failed += run_residency(root, api);
		failed += run_sizes(root, api);
		failed += run_built_in(root, api);
	}
	for (const Scenario &sc : { Scenario{ mock::Api::d3d11, false, false, "defaults" }, Scenario{ mock::Api::d3d11, true, false, "everything on" },
	                            Scenario{ mock::Api::d3d11, false, true, "depth switching" },
	                            Scenario{ mock::Api::d3d12, false, false, "defaults" }, Scenario{ mock::Api::d3d12, true, false, "everything on" },
	                            Scenario{ mock::Api::d3d12, false, true, "depth switching" },
	                            Scenario{ mock::Api::vulkan, false, false, "defaults" }, Scenario{ mock::Api::vulkan, true, false, "everything on" },
	                            Scenario{ mock::Api::vulkan, false, true, "depth switching" },
	                            Scenario{ mock::Api::opengl, false, false, "defaults" }, Scenario{ mock::Api::opengl, true, false, "everything on" },
	                            Scenario{ mock::Api::opengl, false, true, "depth switching" },
	                            Scenario{ mock::Api::d3d12, false, false, "grouped", false, false, true },
	                            Scenario{ mock::Api::d3d12, true, false, "grouped, all on", false, false, true },
	                            Scenario{ mock::Api::vulkan, false, false, "grouped", false, false, true },
	                            Scenario{ mock::Api::vulkan, true, false, "grouped, all on", false, false, true },
	                            Scenario{ mock::Api::opengl, false, false, "grouped", false, false, true },
	                            Scenario{ mock::Api::d3d11, false, false, "grouped", false, false, true },
	                            Scenario{ mock::Api::d3d11, false, false, "fog layer", false, false, false, true },
	                            Scenario{ mock::Api::d3d12, false, false, "fog layer", false, false, false, true },
	                            Scenario{ mock::Api::opengl, false, false, "fog layer", false, false, false, true },
	                            Scenario{ mock::Api::d3d12, false, false, "no present event", true },
	                            Scenario{ mock::Api::d3d12, false, false, "Handheld tier", false, true },
	                            // edge states
	                            Scenario{ mock::Api::d3d12, false, false, "Intensity 0", false, false, false, false, {}, { { "Intensity", 0.0f } } },
	                            Scenario{ mock::Api::d3d11, false, false, "Amount 0", false, false, false, false, {}, { { "OcclusionAmount", 0.0f } } },
	                            Scenario{ mock::Api::vulkan, false, false, "Broad 0", false, false, false, false, {}, { { "BroadRangeTexels", 0.0f } } },
	                            Scenario{ mock::Api::d3d11, false, false, "FP16", false, false, false, false, { { "CRCGI_FP16", "1" } } },
	                            Scenario{ mock::Api::d3d12, false, false, "Blur 0", false, false, true, false, {}, { { "OcclusionBlur", 0.0f } } } })
		failed += run(root, sc);
	std::printf("%s\n", failed ? "FAILED" : "all passed");
	return failed ? 1 : 0;
}

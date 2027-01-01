// CRCGI Compute Offload: the Optimization Helper tab (runtime switches, Quality Presets and scalers, compiled switches, presets, GPU time).
#include "OverlayUI.hpp"
#include "QualitySettings.hpp"
#include "Widgets.hpp"

#include <algorithm>
#include <cstdio>
#include <iterator>

using namespace reshade::api;

namespace crcgi
{
	namespace
	{
		struct CompileOption
		{
			const char *name;
			const char *label;
			const char *what;
			bool default_on;
		};

		// The Optimization Helper's compiled switches (preprocessor definitions of the effect). Their defaults are the source's #define
		// defaults (tools/compute-port/port.py stops when they disagree).
	const CompileOption kDefaultOn[] = {
		{ "CRCGI_TILE_GEOFULL", "Tiled full-resolution geometry", "The full-resolution geometry pass reads its depths once per 8 x 8 group from group-shared memory instead of 9 to 25 times per texel from the depth buffer. Same picture.", true },
		{ "CRCGI_FUSE_PYRAMID", "Fused depth pyramid", "The three levels of the depth pyramid in one dispatch instead of three (where the cascade size divides by 8). Same picture.", true },
		{ "CRCGI_FUSE_PROBE0", "Fused nearest probe average", "The nearest cascade averages its own probes as it writes them: one dispatch and one texture read less. Same picture.", true },
		{ "CRCGI_FUSE_SKY", "Fused sky passes", "The sky tint is computed inside the sky map's dispatch: one dispatch and one barrier less, and its single-thread loop overlaps the map (the map never reads the tint). Same picture.", true },
		{ "CRCGI_PACK_CASCADES", "Compact cascade textures", "Cascade textures sized per level instead of padded to the farthest tile: less memory and memory traffic. Compare against the unpacked path on your GPU.", true },
	};
	const CompileOption kOptional[] = {
		{ "CRCGI_FP16", "FP16 colour, normals and weights", "Colour, normals, edge weights and visibility as 16-bit floats (min16float) in the motion search, the cascades' rays and history, the probe averages, the GI's history, denoise and upsample, and the Occlusion's history, blur, surround and upsample. Meant for GPUs that run 16-bit maths faster than 32-bit (AMD from Vega on, NVIDIA Turing, Intel); others gain nothing: on an RTX 3050 it measured about 1 % slower. Depth, positions, UVs, the camera and variances stay 32-bit. Small differences, up to 2/255 in the test scenes; compare the time and the picture before keeping it.", false },
		{ "CRCGI_ROW_GROUPS", "16 x 4 thread groups", "The full-resolution and contact passes run 16 x 4 thread groups instead of 8 x 8. Same picture; which shape is faster depends on the GPU.", false },
		{ "CRCGI_TILE_FLOW", "Tiled motion search", "The motion search reads luminance and depth from group-shared tiles where the divisor allows. Check fine motion after enabling.", false },
		{ "CRCGI_TILE_ATROUS", "Tiled early GI denoise", "The first two GI denoise passes read their taps from group-shared tiles (integer tap spacing only). Same picture.", false },
		{ "CRCGI_SHARE_PROBE_DATA", "Shared cascade probe frames", "Cascade threads of one probe group share the probe and parent frames in group-shared memory. Same picture; slower on some GPUs.", false },
	};

	}

	void OverlayUI::tab_estimation(effect_runtime *runtime)
	{
		// Quality Presets and the quality scalers (the first time the panel is drawn, the kernels of every preset are compiled into the
		// cache in the background).
		if (!_tiers_precompiled && _compute.frames_since_run() <= 2)
		{
			_tiers_precompiled = true;
			std::vector<ComputeDevice::Definitions> variants;
			for (const QualityTier &tier : quality_tiers())
				variants.push_back(tier_definitions(tier, kComputeTarget));
			_compute.precompile(runtime, kEffectFile, variants);
		}
		quality_settings_panel(runtime, { kComputeTarget }, _compute.precompile_state(),
			[this, runtime]() { _depth_setup.draw(runtime, { kEffectFile }); },
			[this](bool on) { set_runtime_switch(kGICheckerboarding, on); }, _compute.optimization(kGICheckerboarding));
		// Keep controls reachable even before the first timing sample.
		auto show_timings = [&]() {
			const GpuTiming t = _compute.timing();
			if (!t.supported || t.total_ms <= 0.0)
			{
				// Say exactly where it stops.
				const std::string why = _compute.why_not_running();
				if (!why.empty())
					ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "Nothing to measure: CRCGI v5.0 does not run: %s", why.c_str());
				else if (!t.heap)
					ImGui::TextColored(ImVec4(1.0f, 0.45f, 0.3f, 1.0f), "ReShade could not create GPU timestamp queries on this device.");
				else if (t.frequency == 0)
					ImGui::TextColored(ImVec4(1.0f, 0.45f, 0.3f, 1.0f), "The GPU queue reports no timestamp frequency.");
				else if (t.recorded == 0)
					ImGui::TextWrapped("Waiting: no frame has been timed yet.");
				else if (t.read == 0 && t.discarded == 0)
					ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "Timed %llu frames, but no timestamp results are ready (%llu tries).",
						static_cast<unsigned long long>(t.recorded), static_cast<unsigned long long>(t.not_ready));
				else
					ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "Timestamps came back unusable (%llu frames, last %.3f ms).",
						static_cast<unsigned long long>(t.discarded), t.last_raw_ms);
				ImGui::TextDisabled("Queries: heap %s, %llu ticks/s; frames begun %llu, recorded %llu, read %llu, not ready %llu, discarded %llu, skipped %llu",
					t.heap ? "yes" : "no", static_cast<unsigned long long>(t.frequency), static_cast<unsigned long long>(t.begun),
					static_cast<unsigned long long>(t.recorded), static_cast<unsigned long long>(t.read), static_cast<unsigned long long>(t.not_ready),
					static_cast<unsigned long long>(t.discarded), static_cast<unsigned long long>(t.busy));
				copy_report_button();
				return;
			}
			ImGui::Text("GPU time of CRCGI v5.0: %.2f ms (average), %.2f ms (last frame)", t.total_ms, t.last_ms);
			help("Measured with GPU timestamps from right before the compute passes to the end of the effect's own passes, averaged over "
			     "real frames. Frames made by frame generation run nothing and are not counted.");
			ImGui::Text("Frames rendered by the game: %llu, generated (skipped): %llu, presented: %.1f per second",
				static_cast<unsigned long long>(t.real_frames), static_cast<unsigned long long>(t.generated_frames), t.effective_fps);

			ImGui::Separator();
			ImGui::SliderFloat("Base FPS", &_base_fps, 10.0f, 360.0f, "%.0f");
			for (float preset : { 30.0f, 60.0f, 90.0f, 120.0f, 144.0f, 240.0f })
			{
				ImGui::SameLine();
				char label[16];
				std::snprintf(label, sizeof(label), "%.0f", preset);
				if (ImGui::SmallButton(label))
					_base_fps = preset;
			}
			ImGui::Text("This %.2f ms means:", t.total_ms);
			ImGui::Text("At %.0f FPS, you'll get %.1f FPS after shader application", _base_fps, fps_after(_base_fps, t.total_ms));
			help("1000 / (1000 / base FPS + GPU ms). Exact when the GPU is the limit; when the CPU limits the frame rate the loss is smaller.");

			if (ImGui::BeginTable("tiers", 4, ImGuiTableFlags_Borders | ImGuiTableFlags_RowBg))
			{
				ImGui::TableSetupColumn("Without CRCGI");
				ImGui::TableSetupColumn("With CRCGI");
				ImGui::TableSetupColumn("Frame time");
				ImGui::TableSetupColumn("Change");
				ImGui::TableHeadersRow();
				for (double base : { 30.0, 60.0, 90.0, 120.0, 144.0, 165.0, 240.0 })
				{
					const double after = fps_after(base, t.total_ms);
					ImGui::TableNextRow();
					ImGui::TableNextColumn();
					ImGui::Text("%.0f FPS (%.2f ms)", base, 1000.0 / base);
					ImGui::TableNextColumn();
					ImGui::Text("%.1f FPS", after);
					ImGui::TableNextColumn();
					ImGui::Text("%.2f ms", 1000.0 / after);
					ImGui::TableNextColumn();
					ImGui::Text("-%.1f %%", 100.0 * (1.0 - after / base));
				}
				ImGui::EndTable();
			}

			ImGui::Separator();
			ImGui::TextUnformatted("Stages");
			if (ImGui::BeginTable("stages", 3, ImGuiTableFlags_Borders | ImGuiTableFlags_RowBg | ImGuiTableFlags_ScrollY, ImVec2(0, 260)))
			{
				ImGui::TableSetupColumn("Stage");
				ImGui::TableSetupColumn("ms");
				ImGui::TableSetupColumn("Share");
				ImGui::TableHeadersRow();
				for (const GpuTiming::Stage &s : t.stages)
				{
					ImGui::TableNextRow();
					ImGui::TableNextColumn();
					ImGui::TextUnformatted(s.name.c_str());
					ImGui::TableNextColumn();
					ImGui::Text("%.3f", s.ms);
					ImGui::TableNextColumn();
					ImGui::Text("%.1f %%", t.total_ms > 0.0 ? 100.0 * s.ms / t.total_ms : 0.0);
				}
				ImGui::EndTable();
			}
		};
		show_timings();
		ImGui::Separator();
		// Every optimization here can be switched on its own; off runs the baseline code. Compare one at a time against the baseline
		// (same scene, same camera path), then combine the ones that help.
		ImGui::TextDisabled("Each switch is independent; off runs the baseline. Compare one at a time, then combine.");
		if (ImGui::CollapsingHeader("Runtime switches (no reload)", ImGuiTreeNodeFlags_DefaultOpen))
		{
			bool gi = _compute.optimization(kGICheckerboarding);
			if (ImGui::Checkbox("GI Checkerboarding", &gi))
				set_runtime_switch(kGICheckerboarding, gi);
			help("GI only: the probes of cascade 3 and up that have valid reprojected history trace every other frame, in a "
			     "checkerboard, and reuse their history in between. Less GPU time in the far cascades; their light reacts a frame later.");
			ImGui::BeginDisabled();
			bool group = true;
			ImGui::Checkbox("Group Independent Passes (always on)", &group);
			ImGui::EndDisabled();
			help("Passes that do not read or write each other's results run as one group with a single barrier before it, instead of a "
			     "barrier between every two passes, so the GPU may overlap them (a stand-in for async compute, which ReShade's add-on "
			     "API cannot provide). DirectX 12, Vulkan (DXVK too) and OpenGL; DirectX 11 orders its passes itself. Same picture. "
			     "Per-pass times are less exact for that reason (overlapping passes share time). Skipping empty edge-blend tiles "
			     "(CRCGI_TILE_EDGE_AA) is always on as well.");
			for (const ManifestStatus &m : _compute.manifest_status())
				if (m.state == "running" && m.pass_groups > 0)
					ImGui::TextDisabled("Last frame: %zu barrier groups.", m.pass_groups);
			bool built_in = _compute.optimization(kBuiltInSettings);
			if (ImGui::Checkbox("CPU Offload: build the settings into the kernels", &built_in))
				set_runtime_switch(kBuiltInSettings, built_in);
			help("Hands the maths that depends on your settings alone (tonemapper curves, camera values, filter weights, every branch on a "
			     "setting) to the CPU. Once the settings have not changed for two seconds, the add-on compiles the kernels again with "
			     "those values as constants, on two background threads below the game's priority, and runs them instead. The GPU then "
			     "no longer computes these for every pixel, and code your settings switch off is gone. 9 to 12 % less GPU time measured "
			     "on an RTX 3050 Laptop at 1080p; the picture differs by at most one step in 255, in under 0.3 % of the values.\n\n"
			     "Changing a setting goes back to the normal kernels at once. Each new set of settings costs the CPU up to a few "
			     "minutes of compiling (cached on disk, the newest sets are kept), so leave it off on a weak CPU or while you are "
			     "still adjusting. Not part of the optimization presets: it depends on your CPU.");
			for (const ManifestStatus &m : _compute.manifest_status())
				if (built_in && !m.built_in.empty())
					ImGui::TextDisabled("%s", m.built_in.c_str());
			ImGui::TextDisabled("The runtime switches are kept for this game (ReShade.ini, [%s]).", kConfigSection);
		}

		constexpr const char *effect = kEffectFile;
		bool changed = false;
		auto option = [&](const CompileOption &o) {
			std::string value;
			const bool defined = effective_definition(runtime, effect, o.name, value);   // a switch may be set for the preset or globally
			bool enabled = defined ? value != "0" : o.default_on;
			if (ImGui::Checkbox(o.label, &enabled))
			{
				runtime->set_preprocessor_definition_for_effect(effect, o.name, enabled ? "1" : "0");
				changed = true;
			}
			help(o.what);
		};
		auto set_all = [&](const CompileOption *list, size_t n, bool defaults, bool on) {
			for (size_t i = 0; i < n; ++i)
				runtime->set_preprocessor_definition_for_effect(effect, list[i].name, (defaults ? list[i].default_on : on) ? "1" : "0");
			changed = true;
		};
		if (ImGui::CollapsingHeader("Default Optimizations (compiled, on by default)"))
			for (const CompileOption &o : kDefaultOn)
				option(o);
		if (ImGui::CollapsingHeader("Optional compiled switches (off by default; worth it depends on the GPU)"))
			for (const CompileOption &o : kOptional)
				option(o);
		if (ImGui::Button("Baseline (all compiled switches off)"))
		{
			set_all(kDefaultOn, std::size(kDefaultOn), false, false);
			set_all(kOptional, std::size(kOptional), false, false);
		}
		ImGui::SameLine();
		if (ImGui::Button("Defaults"))
		{
			set_all(kDefaultOn, std::size(kDefaultOn), true, false);
			set_all(kOptional, std::size(kOptional), true, false);
		}
		help("Changing a compiled switch reloads the effect and recompiles the kernels it changes (they are cached on disk). The switches "
		     "do not depend on each other: any combination is valid.");
		if (changed)
		{
			runtime->save_current_preset();
			runtime->reload_effect_next_frame(effect);
		}
		if (ImGui::CollapsingHeader("Optimization presets", ImGuiTreeNodeFlags_DefaultOpen))
		{
			OptimizationPresets::Definitions switches;
			auto add = [&](const CompileOption *list, size_t n) {
				for (size_t i = 0; i < n; ++i)
				{
					std::string value;
					const bool defined = effective_definition(runtime, effect, list[i].name, value);
					switches.emplace_back(list[i].name, (defined ? value != "0" : list[i].default_on) ? "1" : "0");
				}
			};
			add(kDefaultOn, std::size(kDefaultOn));
			add(kOptional, std::size(kOptional));
			_presets.draw(runtime, kComputeTarget, switches, [this](bool on) { set_runtime_switch(kGICheckerboarding, on); },
				_compute.optimization(kGICheckerboarding));
		}
	}

}

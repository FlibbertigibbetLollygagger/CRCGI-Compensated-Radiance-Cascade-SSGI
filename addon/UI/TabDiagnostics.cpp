// CRCGI Compute Offload: the Compute Offload & Diagnostics tab.
#include "OverlayUI.hpp"
#include "Widgets.hpp"

using namespace reshade::api;

namespace crcgi
{
	void OverlayUI::tab_diagnostics(effect_runtime *runtime)
	{
		const GraphicsApi api = _compute.api();
		const ImVec4 colour = api == GraphicsApi::unsupported ? ImVec4(1.0f, 0.45f, 0.3f, 1.0f) : ImVec4(0.4f, 0.9f, 0.5f, 1.0f);
		ImGui::TextColored(colour, "[ %s ]", to_string(api));
		ImGui::SameLine();
		ImGui::TextUnformatted(_compute.compute_mode());
		ImGui::TextWrapped("%s", _compute.api_description().c_str());
		_polarity.draw(runtime, kEffectFile);
		ImGui::Text("Kernels: %s", _compute.compiler_description().c_str());
		{
			const std::string why = _compute.why_not_running();
			const uint64_t ago = _compute.frames_since_run();
			if (why.empty() && ago <= 2)
				ImGui::TextColored(ImVec4(0.4f, 0.9f, 0.5f, 1.0f), "CRCGI v4.0 runs.");
			else if (!why.empty())
				ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "CRCGI v4.0 does not run: %s", why.c_str());
			else
				ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "CRCGI v4.0 has not run for %s renders.", ago == UINT64_MAX ? "any" : std::to_string(ago).c_str());
			ImGui::SameLine();
			copy_report_button();
		}

		ImGui::TextDisabled("Every pass runs on the game's own queue.");
		help("ReShade's add-on API gives an add-on only the game's queue and cannot create a second (async compute) one. Group "
		     "Independent Passes (Optimization Helper) lets the GPU overlap passes that do not depend on each other within that queue.");

		bool fg = _tracker.frame_generation_guard();
		if (ImGui::Checkbox("Frame Generation Guard", &fg))
			_tracker.set_frame_generation_guard(fg);
		help("A presented frame without any 3D work of the game (no depth-tested draw, no depth clear) is taken as generated (DLSS-G, "
		     "FSR 3 frame generation, XeSS-FG): nothing runs, the history stays as it was and the effect shows the last real frame's "
		     "result. Up to 3 such frames in a row; more are a menu or a loading screen and are processed.");
		ImGui::SameLine();
		ImGui::TextDisabled(_tracker.last_frame_generated() ? "(last frame: generated)" : "(last frame: rendered)");

		ImGui::Separator();
		if (ImGui::Button("Reload Manifests & Shaders"))
		{
			_compute.request_rebuild();
			for (const std::string &fx : _compute.target_effects())
				runtime->reload_effect_next_frame(fx.c_str());
			if (_compute.target_effects().empty())
				runtime->reload_effect_next_frame(nullptr);
		}
		help("Reads every *.compute.ini again, recompiles what changed (the kernel cache is keyed by the source and the definitions) and "
		     "reloads the effects they serve.");

		const std::vector<ManifestStatus> ms = _compute.manifest_status();
		ImGui::Text("Manifests: %zu", ms.size());
		if (ImGui::BeginTable("manifests", 6, ImGuiTableFlags_Borders | ImGuiTableFlags_RowBg | ImGuiTableFlags_Resizable))
		{
			ImGui::TableSetupColumn("File");
			ImGui::TableSetupColumn("Effect / technique");
			ImGui::TableSetupColumn("State");
			ImGui::TableSetupColumn("Passes");
			ImGui::TableSetupColumn("Memory");
			ImGui::TableSetupColumn("Build");
			ImGui::TableHeadersRow();
			for (const ManifestStatus &m : ms)
			{
				ImGui::TableNextRow();
				ImGui::TableNextColumn();
				ImGui::TextUnformatted(utf8(path_from_utf8(m.file).filename()).c_str());
				if (ImGui::IsItemHovered())
					ImGui::SetTooltip("%s", m.file.c_str());
				ImGui::TableNextColumn();
				ImGui::Text("%s / %s", m.target_fx.c_str(), m.technique.c_str());
				ImGui::TableNextColumn();
				ImGui::TextWrapped("%s", m.state.c_str());
				ImGui::TableNextColumn();
				ImGui::Text("%zu (%zu textures, %zu resident)", m.passes, m.textures, m.textures_resident);
				ImGui::TableNextColumn();
				ImGui::Text("%.1f MB", m.memory_bytes / (1024.0 * 1024.0));
				if (ImGui::IsItemHovered())
					ImGui::SetTooltip("Video memory of the textures resident now: %.1f MB. With every compiled-in module running: %.1f MB.\n"
						"A texture is created the first frame a running pass needs it, and freed when no running pass has needed it for 240 "
						"frames (a module switched off, or its Amount at 0). Modules compiled out take nothing.",
						m.memory_bytes / (1024.0 * 1024.0), m.memory_bytes_all / (1024.0 * 1024.0));
				ImGui::TableNextColumn();
				ImGui::Text("%.1f s, %zu cached", m.build_seconds, m.kernels_from_cache);
			}
			ImGui::EndTable();
		}
		// What the running kernels were built with: a divisor changed in ReShade (in any scope: the effect's, the preset's or the global
		// definitions) must show here after the reload, with the effect resolution it gives.
		for (const ManifestStatus &m : ms)
		{
			if (m.state != "running" || m.defines.empty())
				continue;
			ImGui::Text("%s: effect resolution %u x %u, %zu definitions checked against the effect", m.target_fx.c_str(), m.effect_width,
				m.effect_height, m.defines_checked);
			help("The values the kernels and textures were built with. After a change to a preprocessor definition the effect reloads and "
			     "this line follows it; the build stops with an error if the effect and the add-on ever read different values.");
			if (ImGui::TreeNode(("Definitions##" + m.file).c_str()))
			{
				for (const auto &[name, value] : m.defines)
					ImGui::BulletText("%s = %s", name.c_str(), value.c_str());
				ImGui::TreePop();
			}
		}
		if (ImGui::TreeNode("Search folders"))
		{
			for (const std::string &f : _compute.search_folders())
				ImGui::BulletText("%s", f.c_str());
			ImGui::TreePop();
		}
		const std::string err = _compute.last_error();
		if (!err.empty())
		{
			ImGui::Separator();
			ImGui::TextColored(ImVec4(1.0f, 0.45f, 0.3f, 1.0f), "Last error:");
			ImGui::TextWrapped("%s", err.c_str());
		}
	}
}

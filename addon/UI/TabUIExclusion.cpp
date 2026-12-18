// CRCGI Compute Offload: the Shader Exclusion tab.
#include "OverlayUI.hpp"
#include "Widgets.hpp"

#include <algorithm>
#include <cstdio>

using namespace reshade::api;

namespace crcgi
{
	namespace
	{
		std::string traits(const ShaderCandidate &c)
		{
			const double n = static_cast<double>(std::max<uint64_t>(c.draws, 1));
			std::string s;
			auto add = [&](uint32_t v, const char *name) {
				if (v / n >= 0.5)
				{
					if (!s.empty()) s += ", ";
					s += name;
				}
			};
			add(c.no_depth, "no depth test");
			add(c.blended, "blended");
			add(c.quads, "quads");
			add(c.screen_target, "screen target");
			return s.empty() ? "-" : s;
		}
	}

	void OverlayUI::tab_ui_exclusion(effect_runtime *runtime)
	{
		(void)runtime;
		bool block = _compute.block_ui_emission();
		if (ImGui::Checkbox("Block light from excluded shaders", &block))
			_compute.set_block_ui_emission(block);
		help("On: where excluded pixels was drawn the effect picks up no light and finds no sky, so a bright HUD does not light the scene.\n"
		     "Either way the effect leaves excluded pixels exactly as the game drew it.");
		const ExclusionSet set = _tracker.exclusions();
		const size_t n_excluded = set.pixel.size() + set.vertex.size() + set.fog.size();
		ImGui::Text("Excluded shaders: %zu", n_excluded);
		help("Use Exclude for any layer. The mask compares the target before and after each captured run. "
		     "A screen-wide change can exclude the entire image. Check Mask before saving.");
		const std::string note = _tracker.mask_note();
		if (note.empty())
			ImGui::Dummy(ImVec2(0, ImGui::GetTextLineHeight()));
		else
			ImGui::TextColored(ImVec4(1.0f, 0.6f, 0.2f, 1.0f), "%s", note.c_str());
		ui_preview(n_excluded);

		ImGui::Separator();
		ImGui::TextUnformatted("Pixel shaders in frame order (the last drawn first)");
		help("Every pixel shader the game draws with, sorted by where its last draw of the frame is: UI is drawn last, so it is near the "
		     "top. Shaders not drawing at the moment (menus, other scenes) are listed after the ones that are, the most recent first.\n"
		     "Collected while this tab is open. Select one (or step with the arrows): it blinks on screen, and 'What the selected shader "
		     "draws' shows its pixels and how much of the screen they cover, so an empty or wrong shader is easy to rule out.");
		if (ImGui::Checkbox("Freeze shader list", &_freeze_list) && _freeze_list)
			_frozen_candidates = _tracker.candidates();
		ImGui::SameLine();
		if (ImGui::Button("Reset list"))
		{
			_tracker.reset_candidates();
			_frozen_candidates.clear();
			_freeze_list = false;
		}
		const std::vector<ShaderCandidate> cands = _freeze_list ? _frozen_candidates : _tracker.candidates();
		ImGui::SameLine();
		ImGui::TextDisabled("%llu shaders seen", static_cast<unsigned long long>(_tracker.shaders_seen()));

		// Hunter: the selected shader blinks, and what it draws is captured (it follows the shader, not its row, as the order changes).
		int hunt_row = -1;
		for (size_t i = 0; i < cands.size(); ++i)
			if (_hunt_ps != 0 && cands[i].ps == _hunt_ps)
				hunt_row = static_cast<int>(i);
		if (!cands.empty())
		{
			if (ImGui::ArrowButton("##prev", ImGuiDir_Up))
				_hunt_ps = cands[static_cast<size_t>(std::max(0, hunt_row - 1))].ps;
			ImGui::SameLine();
			if (ImGui::ArrowButton("##next", ImGuiDir_Down))
				_hunt_ps = cands[static_cast<size_t>(std::min(static_cast<int>(cands.size()) - 1, hunt_row + 1))].ps;
			ImGui::SameLine();
			bool blink = _tracker.blink();
			if (ImGui::Checkbox("Blink", &blink))
				_tracker.set_blink(blink);
			help("On: the selected shader's draws are skipped every other quarter second, so you see on screen where it draws (its pixels "
			     "are captured in the other half). Off: it draws normally and is captured every frame.");
			_tracker.set_hunted(_hunt_ps);
			if (_hunt_ps != 0)
			{
				ImGui::SameLine();
				if (hunt_row >= 0)
					ImGui::Text("Selected %d of %zu: PS %s", hunt_row + 1, cands.size(), hex64(_hunt_ps).c_str());
				else
					ImGui::Text("Selected: PS %s (not in the list now)", hex64(_hunt_ps).c_str());
				ImGui::InputText("Label", _label, sizeof(_label));
				const bool excluded = set.pixel.count(_hunt_ps) != 0 || set.fog.count(_hunt_ps) != 0;
				if (ImGui::Button(excluded ? "Include again" : "Exclude this shader"))
				{
					_tracker.exclude(_hunt_ps, true, !excluded, _label);
					_label[0] = '\0';
				}
				ImGui::SameLine();
				if (ImGui::Button("Stop"))
				{
					_hunt_ps = 0;
					_tracker.set_hunted(0);
				}
				shader_preview();
			}
			else
				ImGui::TextUnformatted("Select a shader (or step with the arrows)");
		}

		if (ImGui::BeginTable("cands", 6, ImGuiTableFlags_Borders | ImGuiTableFlags_RowBg | ImGuiTableFlags_ScrollY, ImVec2(0, 220)))
		{
			ImGui::TableSetupColumn("Exclude");
			ImGui::TableSetupColumn("Last draw in frame");
			ImGui::TableSetupColumn("Pixel shader");
			ImGui::TableSetupColumn("Vertex shader");
			ImGui::TableSetupColumn("Draws");
			ImGui::TableSetupColumn("Traits");
			ImGui::TableHeadersRow();
			for (size_t i = 0; i < cands.size() && i < 200; ++i)
			{
				const ShaderCandidate &c = cands[i];
				ImGui::PushID(static_cast<int>(i));
				ImGui::TableNextRow();
				ImGui::TableNextColumn();
				bool ex = set.pixel.count(c.ps) != 0 || set.fog.count(c.ps) != 0;
				if (ImGui::Checkbox("##ex", &ex))
					_tracker.exclude(c.ps, true, ex);
				ImGui::TableNextColumn();
				if (c.frames_ago <= 60)
					ImGui::Text("%5.1f %%", c.position * 100.0f);
				else
					ImGui::TextDisabled("%llu frames ago", static_cast<unsigned long long>(c.frames_ago));
				ImGui::TableNextColumn();
				if (ImGui::Selectable(hex64(c.ps).c_str(), c.ps == _hunt_ps))
					_hunt_ps = c.ps;
				ImGui::TableNextColumn();
				ImGui::TextUnformatted(hex64(c.vs).c_str());
				ImGui::TableNextColumn();
				ImGui::Text("%llu", static_cast<unsigned long long>(c.draws));
				ImGui::TableNextColumn();
				ImGui::TextUnformatted(traits(c).c_str());
				ImGui::PopID();
			}
			ImGui::EndTable();
		}

		ImGui::Separator();
		ImGui::TextUnformatted("Excluded shaders");
		if (ImGui::BeginTable("excluded", 4, ImGuiTableFlags_Borders | ImGuiTableFlags_RowBg))
		{
			ImGui::TableSetupColumn("Stage");
			ImGui::TableSetupColumn("Hash");
			ImGui::TableSetupColumn("Label");
			ImGui::TableSetupColumn("");
			ImGui::TableHeadersRow();
			int row = 0;
			for (int stage = 0; stage < 3; ++stage)
			{
				for (const auto &[h, l] : stage == 0 ? set.pixel : stage == 1 ? set.vertex : set.fog)
				{
					ImGui::PushID(row++);
					ImGui::TableNextRow();
					ImGui::TableNextColumn();
					ImGui::TextUnformatted(stage == 1 ? "Vertex" : "Pixel");
					ImGui::TableNextColumn();
					ImGui::TextUnformatted(hex64(h).c_str());
					ImGui::TableNextColumn();
					char buf[128];
					std::snprintf(buf, sizeof(buf), "%s", l.c_str());
					ImGui::SetNextItemWidth(-1);
					if (ImGui::InputText("##label", buf, sizeof(buf), ImGuiInputTextFlags_EnterReturnsTrue))
						_tracker.set_label(h, stage != 1, buf);
					ImGui::TableNextColumn();
					if (ImGui::SmallButton("Remove"))
					{
						if (stage == 2)
							_tracker.set_fog(h, false);
						else
							_tracker.exclude(h, stage == 0, false);
					}
					ImGui::PopID();
				}
			}
			ImGui::EndTable();
		}

		ImGui::Separator();
		const bool unsaved = profile_changed();
		ImGui::TextWrapped("Profile: %s", utf8(_profile_path).c_str());
		if (unsaved)
			ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "Unsaved changes: Save keeps them for the next start of the game.");
		if (ImGui::Button(unsaved ? "Save *" : "Save"))
			save_profile_now();
		ImGui::SameLine();
		if (ImGui::Button("Export"))
		{
			// A copy with the date, for sharing; its path goes to the clipboard.
			std::string stamp = now_text();
			std::replace(stamp.begin(), stamp.end(), ':', '-');
			std::replace(stamp.begin(), stamp.end(), ' ', '_');
			const std::filesystem::path out = _profile_path.parent_path() / "Exports" /
				path_from_utf8(utf8(_profile_path.stem()) + "_" + stamp + ".ini");
			std::string err;
			if (save_profile(out, current_profile(), err))
			{
				ImGui::SetClipboardText(utf8(out).c_str());
				_message = "Exported to " + utf8(out) + " (path copied to the clipboard)";
				_message_error = false;
			}
			else
			{
				_message = err;
				_message_error = true;
			}
		}
		ImGui::SameLine();
		if (ImGui::Button("Reload"))
		{
			UIProfile p;
			std::string err;
			if (load_profile(_profile_path, p, err))
			{
				apply_profile(p);
				_saved = p;
				_message = "Reloaded " + utf8(_profile_path.filename()) + (unsaved ? " (the unsaved changes were dropped)" : "");
				_message_error = false;
			}
			else
			{
				_message = err;
				_message_error = true;
			}
		}
		help("Save: this game's profile, loaded at every start. Export: a dated copy in Exports\\ for sharing (its path is copied to the "
		     "clipboard). Reload: the saved profile again, dropping unsaved changes.");
		ImGui::SetNextItemWidth(-220.0f);
		ImGui::InputTextWithHint("##import", "path of a shared profile (.ini)", _import_path, sizeof(_import_path));
		ImGui::SameLine();
		if (ImGui::Button("Paste##import"))
			paste_into(_import_path, sizeof(_import_path));
		ImGui::SameLine();
		if (ImGui::Button("Import / Merge"))
		{
			UIProfile p;
			std::string err;
			const std::string path = clean_path_text(_import_path);
			if (load_profile(path_from_utf8(path), p, err))
			{
				UIProfile cur = current_profile();
				const size_t added = merge_profile(cur, p);
				_tracker.set_exclusions(cur.set);
				_message = "Merged " + std::to_string(added) + " shaders from " + path + " (Save keeps them)";
				_message_error = false;
			}
			else
			{
				_message = err;
				_message_error = true;
			}
		}
		help("Its shaders are added to this game's exclusions; labels you already have stay. Quotes around a pasted path (Windows' "
		     "Copy as path) are fine.");
		if (!_message.empty())
		{
			if (_message_error)
				ImGui::TextColored(ImVec4(1.0f, 0.4f, 0.3f, 1.0f), "%s", _message.c_str());
			else
				ImGui::TextWrapped("%s", _message.c_str());
		}
	}

	void OverlayUI::ui_preview(size_t excluded)
	{
		if (!ImGui::CollapsingHeader("Preview of the captured layer", ImGuiTreeNodeFlags_DefaultOpen))
			return;
		_compute.request_preview();                   // made only while this is shown
		ImGui::RadioButton("Captured layer", &_preview_mode, 0);
		ImGui::SameLine();
		ImGui::RadioButton("Highlighted on the picture", &_preview_mode, 1);
		ImGui::SameLine();
		ImGui::RadioButton("Mask", &_preview_mode, 2);
		help("What the effect excludes right now, scaled down: every pixel that changed during a captured run of an excluded shader in "
		     "the frame. That layer keeps exactly the game's pixels, and (with Block light from excluded shaders) lights nothing.\n"
		     "Captured layer: only the captured pixels, on a checkerboard. Highlighted: the picture with the captured pixels tinted.\n"
		     "Mask: white where captured. If parts of the game world show up here, an excluded shader also draws the scene (or draws "
		     "before the world is finished): include it again.");

		const UIPreview p = _compute.preview();
		if (!p.error.empty())
		{
			ImGui::TextColored(ImVec4(1.0f, 0.45f, 0.3f, 1.0f), "%s", p.error.c_str());
			return;
		}
		if (!p.valid)
		{
			const std::string why = _compute.why_not_running();
			if (!why.empty())
				ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "No preview: CRCGI v4.0 does not run: %s", why.c_str());
			else
				ImGui::TextWrapped("No preview yet (it is made in the next frames).");
			copy_report_button();
			return;
		}
		if (excluded == 0)
			ImGui::TextDisabled("Nothing is excluded yet, so nothing is captured.");
		else
			coverage_line("Captured", p.layer_texels, p.texels);
		if (p.frames_ago > 3)
			ImGui::TextDisabled("Last made %llu frames ago (the effect is not running now).", static_cast<unsigned long long>(p.frames_ago));
		preview_image(_preview_mode, p.layer, p.picture, p.mask, p.width, p.height, 480.0f);
	}

	void OverlayUI::shader_preview()
	{
		_compute.request_preview();
		ImGui::TextUnformatted("What the selected shader draws");
		help("Its own pixels, on a checkerboard: the screen right before its first draw of the frame, compared with the screen right before "
		     "the next draw of another shader. Empty means it draws nothing visible (or only exactly what was there already): not the "
		     "shader you are looking for. How much of the screen it covers is counted on the GPU and read back a few frames later.");
		const UIPreview p = _compute.preview();
		if (!p.valid)
		{
			const std::string why = _compute.why_not_running();
			ImGui::TextDisabled("No capture: %s", why.empty() ? "not made yet" : ("CRCGI v4.0 does not run: " + why).c_str());
			return;
		}
		if (p.shader_in_render_pass)
			ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "It draws inside a render pass, where nothing can be copied: no capture (Blink still shows it).");
		else if (p.shader_offscreen)
			ImGui::TextDisabled("It draws only into targets of another size than the screen (a texture used later, not the screen itself).");
		if (!p.shader_valid)
		{
			ImGui::TextDisabled("Not drawn onto the screen since it was selected.");
			return;
		}
		coverage_line("Draws on", p.shader_texels, p.texels);
		if (p.shader_frames_ago > 30)
			ImGui::TextDisabled("Last drawn %llu frames ago.", static_cast<unsigned long long>(p.shader_frames_ago));
		if (p.shader_vs_picture)
			ImGui::TextDisabled("Nothing drew on its target after it: compared with the picture when the effect runs (what is drawn after it is included).");
		if (p.shader_interleaved)
			ImGui::TextDisabled("It draws in several runs between other shaders: only its first run is shown.");
		preview_image(0, p.shader_layer, p.shader_layer, p.shader_layer, p.width, p.height, 240.0f);
	}
}

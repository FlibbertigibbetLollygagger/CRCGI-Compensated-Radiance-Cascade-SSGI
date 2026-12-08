// CRCGI Compute Offload: overlay (see OverlayUI.hpp).
#include "OverlayUI.hpp"
#include "NerdsInfo.hpp"

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <iterator>
#include <map>
#include <string_view>

using namespace reshade::api;

namespace crcgi
{
	namespace
	{
		// A (?) after the last item; its text in a tooltip wrapped to a readable width.
		void help(const char *text)
		{
			ImGui::SameLine();
			ImGui::TextDisabled("(?)");
			if (ImGui::IsItemHovered() && ImGui::BeginTooltip())
			{
				ImGui::PushTextWrapPos(ImGui::GetFontSize() * 34.0f);
				ImGui::TextUnformatted(text);
				ImGui::PopTextWrapPos();
				ImGui::EndTooltip();
			}
		}

		struct CompileOption
		{
			const char *name;
			const char *label;
			const char *what;
			bool default_on;
		};
		constexpr const char *kEffectFile = "CRCGI_v3.fx";
		constexpr const char *kConfigSection = "CRCGI_COMPUTE";
		constexpr const char *kConfigRuntimeKey = "RuntimeOptimizations";

		// The Optimization Helper's compiled switches (preprocessor definitions of the effect).
	const CompileOption kProven[] = {
		{ "CRCGI_TILE_GEOFULL", "Tiled full-resolution geometry", "The full-resolution geometry pass reads its depths once per 8 x 8 group from group-shared memory instead of 9 to 25 times per pixel from the depth buffer. Same picture.", true },
		{ "CRCGI_FUSE_PYRAMID", "Fused depth pyramid", "The three levels of the depth pyramid in one dispatch instead of three (where the cascade size divides by 8). Same picture.", true },
		{ "CRCGI_FUSE_PROBE0", "Fused nearest probe average", "The nearest cascade averages its own probes as it writes them: one dispatch and one texture read less. Same picture.", true },
		{ "CRCGI_FUSE_SKY", "Fused sky passes", "The sky tint is computed inside the sky map's dispatch: one dispatch and one barrier less, and its single-thread loop overlaps the map (the map never reads the tint). Same picture.", true },
	};
	const CompileOption kExperimental[] = {
		{ "CRCGI_CONTACT_HIZ", "Contact: depth-pyramid far steps (ADV)", "The far steps of the contact march test the nearest surface of their whole footprint (depth pyramid) instead of the one pixel they land on: no occluder between two steps is missed. Slightly different shadows (up to 11/255 in the tests).", false },
		{ "CRCGI_ROW_GROUPS", "16 x 4 thread groups (ADV)", "The full-resolution and contact passes run 16 x 4 thread groups instead of 8 x 8. Same picture; which shape is faster depends on the GPU.", false },
		{ "CRCGI_TILE_FLOW", "Tiled motion search (ADV)", "The motion search reads luminance and depth from group-shared tiles where the divisor allows. Up to 2/255 difference in the tests.", false },
		{ "CRCGI_TILE_ATROUS", "Tiled early GI denoise (ADV)", "The first two GI denoise passes read their taps from group-shared tiles (integer tap spacing only). Same picture.", false },
		{ "CRCGI_SHARE_PROBE_DATA", "Shared cascade probe frames (ADV)", "Cascade threads of one probe group share the probe and parent frames in group-shared memory. Same picture; slower on some GPUs.", false },
		{ "CRCGI_PARALLEL_TM", "Parallel tone curve search (ADV)", "The tonemapper conversion's curve search evaluates candidates on 8 threads. Same picture.", false },
		{ "CRCGI_PACK_CASCADES", "Compact cascade textures (ADV)", "Cascade textures sized per level instead of padded to the farthest tile: less memory traffic. Within 1/255 in the tests.", false },
	};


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

	OverlayUI::OverlayUI(ComputeDevice &compute, ShaderTracker &tracker) : _compute(compute), _tracker(tracker)
	{
	}

	void OverlayUI::set_context(const std::filesystem::path &addon_dir, const std::string &executable)
	{
		_addon_dir = addon_dir;
		_executable = executable;
		_profile_path = profile_path(addon_dir, executable);
		std::error_code ec;
		if (std::filesystem::exists(_profile_path, ec))
		{
			UIProfile p;
			std::string err;
			if (load_profile(_profile_path, p, err))
			{
				apply_profile(p);
				_saved = p;
				_message = "Loaded " + utf8(_profile_path.filename()) + " (" + std::to_string(p.set.pixel.size() + p.set.vertex.size()) + " shaders).";
			}
			else
			{
				_message = err;
				_message_error = true;
			}
		}
		_profile.executable = executable;
		if (_profile.game.empty())
			_profile.game = utf8(path_from_utf8(executable).stem());
		if (_saved.game.empty())
			_saved = current_profile();          // no file yet: nothing to save until something changes
		// The runtime switches as last set (ReShade.ini of this game); the defaults when never set.
		uint32_t flags = kDefaultOptimizations;
		if (reshade::get_config_value(nullptr, kConfigSection, kConfigRuntimeKey, flags))
			for (uint32_t f : { kGICheckerboarding, kShadowCheckerboarding, kGroupPasses })
				_compute.set_optimization(f, (flags & f) != 0);
		_compute.set_optimization(kGroupPasses, true);   // always on (not a switch any more)
	}

	void OverlayUI::set_runtime_switch(uint32_t flag, bool on)
	{
		_compute.set_optimization(flag, on);
		uint32_t flags = 0;
		for (uint32_t f : { kGICheckerboarding, kShadowCheckerboarding, kGroupPasses })
			if (_compute.optimization(f))
				flags |= f;
		reshade::set_config_value(nullptr, kConfigSection, kConfigRuntimeKey, flags);
	}

	bool OverlayUI::profile_changed() const
	{
		const UIProfile c = current_profile();
		return c.set.pixel != _saved.set.pixel || c.set.vertex != _saved.set.vertex || c.set.fog != _saved.set.fog ||
			c.block_ui_emission != _saved.block_ui_emission ||
			c.frame_generation_guard != _saved.frame_generation_guard;
	}

	void OverlayUI::paste_into(char *buffer, size_t size)
	{
		const char *clip = ImGui::GetClipboardText();
		const std::string s = clean_path_text(clip ? clip : "");
		std::snprintf(buffer, size, "%s", s.c_str());
	}

	void OverlayUI::apply_profile(const UIProfile &p)
	{
		_profile = p;
		_tracker.set_exclusions(p.set);
		_compute.set_block_ui_emission(p.block_ui_emission);
		_tracker.set_frame_generation_guard(p.frame_generation_guard);
	}

	UIProfile OverlayUI::current_profile() const
	{
		UIProfile p = _profile;
		p.executable = _executable;
		p.set = _tracker.exclusions();
		p.block_ui_emission = _compute.block_ui_emission();
		p.frame_generation_guard = _tracker.frame_generation_guard();
		return p;
	}

	void OverlayUI::save_profile_now()
	{
		std::string err;
		UIProfile p = current_profile();
		if (save_profile(_profile_path, p, err))
		{
			_profile.created = p.created.empty() ? now_text() : p.created;
			_saved = p;
			_message = "Saved " + utf8(_profile_path);
			_message_error = false;
		}
		else
		{
			_message = err;
			_message_error = true;
		}
	}

	void OverlayUI::draw(effect_runtime *runtime)
	{
		bool ui_tab = false;
		bool helper_tab = false;
		bool nerds_tab = false;
		if (ImGui::BeginTabBar("crcgi_tabs"))
		{
			if (ImGui::BeginTabItem("UI Exclusion"))
			{
				ui_tab = true;
				tab_ui_exclusion(runtime);
				ImGui::EndTabItem();
			}
			if (ImGui::BeginTabItem("Optimization Helper"))
			{
				helper_tab = true;
				tab_estimation(runtime);
				ImGui::EndTabItem();
			}
			if (ImGui::BeginTabItem("Compute Offload & Diagnostics"))
			{
				tab_diagnostics(runtime);
				ImGui::EndTabItem();
			}
			if (ImGui::BeginTabItem("For Nerds"))
			{
				nerds_tab = true;
				tab_nerds();
				ImGui::EndTabItem();
			}
			ImGui::EndTabBar();
		}
		// Per-pass GPU timestamps only while the Optimization Helper or For Nerds shows them (the total is always measured).
		_compute.set_timing_detail(helper_tab || nerds_tab);
		// Candidates are only collected while the tab is shown (it costs a lock per draw).
		if (ui_tab != _tab_open)
		{
			_tab_open = ui_tab;
			_tracker.set_analysis(ui_tab);
			if (!ui_tab)
			{
				_hunt_ps = 0;
				_tracker.set_hunted(0);
			}
		}
	}

	void OverlayUI::tab_ui_exclusion(effect_runtime *runtime)
	{
		(void)runtime;
		bool block = _compute.block_ui_emission();
		if (ImGui::Checkbox("Block Excluded UI from Emitting Light", &block))
			_compute.set_block_ui_emission(block);
		help("On: where excluded UI was drawn the effect picks up no light and finds no sky, so a bright HUD does not light the scene.\n"
		     "Either way the effect leaves excluded UI exactly as the game drew it.");
		const ExclusionSet set = _tracker.exclusions();
		const size_t n_excluded = set.pixel.size() + set.vertex.size();
		ImGui::Text("Excluded shaders: %zu, fog layers: %zu", n_excluded, set.fog.size());
		help("Fog layers (the Fog column below; experimental): the screen is captured right before the fog shader draws, and the GI "
		     "takes its light from that capture, so fog gives no light and no bounce. The GI and the Shadow are then drawn under the "
		     "fog by the effect's Fog Dims GI and Shadow. Pick the shader that draws the fog over the whole screen (with Blink on, the "
		     "fog disappears every other quarter second). It works when the fog is drawn onto the screen itself, outside a render pass, "
		     "in the screen's format.");
		if (!set.fog.empty())
		{
			const std::string fog_note = _compute.fog_note();
			if (fog_note.empty())
				ImGui::TextDisabled("Fog layer captured: the lighting uses the picture before the fog.");
			else
				ImGui::TextColored(ImVec4(1.0f, 0.6f, 0.2f, 1.0f), "%s", fog_note.c_str());
		}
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
				const bool excluded = set.pixel.count(_hunt_ps) != 0;
				if (ImGui::Button(excluded ? "Include again" : "Exclude this shader"))
				{
					_tracker.exclude(_hunt_ps, true, !excluded, _label);
					_label[0] = '\0';
				}
				ImGui::SameLine();
				const bool fog = set.fog.count(_hunt_ps) != 0;
				if (ImGui::Button(fog ? "Not fog" : "This shader draws fog"))
				{
					_tracker.set_fog(_hunt_ps, !fog, _label);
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

		if (ImGui::BeginTable("cands", 7, ImGuiTableFlags_Borders | ImGuiTableFlags_RowBg | ImGuiTableFlags_ScrollY, ImVec2(0, 220)))
		{
			ImGui::TableSetupColumn("Exclude");
			ImGui::TableSetupColumn("Fog");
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
				bool ex = set.pixel.count(c.ps) != 0;
				if (ImGui::Checkbox("##ex", &ex))
					_tracker.exclude(c.ps, true, ex);
				ImGui::TableNextColumn();
				bool fog = set.fog.count(c.ps) != 0;
				if (ImGui::Checkbox("##fog", &fog))
					_tracker.set_fog(c.ps, fog);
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
		ImGui::TextUnformatted("Excluded and fog");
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
					ImGui::TextUnformatted(stage == 0 ? "Pixel" : stage == 1 ? "Vertex" : "Fog (pixel)");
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

	namespace
	{
		// One preview, fitted to the tab's width and at most max_height high. mode 0: the layer on a checkerboard (its alpha is what was
		// captured), 1: the picture with the mask tinted, 2: the mask in white on black.
		void preview_image(int mode, resource_view layer, resource_view picture, resource_view mask, uint32_t width, uint32_t height, float max_height)
		{
			const float avail = std::max(64.0f, ImGui::GetContentRegionAvail().x);
			float w = avail, h = avail * static_cast<float>(height) / static_cast<float>(std::max(width, 1u));
			if (h > max_height)
			{
				w *= max_height / h;
				h = max_height;
			}
			const ImVec2 a = ImGui::GetCursorScreenPos(), b(a.x + w, a.y + h);
			ImDrawList *dl = ImGui::GetWindowDrawList();
			switch (mode)
			{
			case 0:
			{
				const float cell = 10.0f;
				dl->AddRectFilled(a, b, IM_COL32(58, 58, 58, 255));
				for (float y = a.y; y < b.y; y += cell)
					for (float x = a.x + ((static_cast<int>((y - a.y) / cell) & 1) ? cell : 0.0f); x < b.x; x += 2.0f * cell)
						dl->AddRectFilled(ImVec2(x, y), ImVec2(std::min(x + cell, b.x), std::min(y + cell, b.y)), IM_COL32(92, 92, 92, 255));
				dl->AddImage(ImTextureRef(layer.handle), a, b);
				break;
			}
			case 1:
				dl->AddImage(ImTextureRef(picture.handle), a, b);
				dl->AddImage(ImTextureRef(mask.handle), a, b, ImVec2(0, 0), ImVec2(1, 1), IM_COL32(255, 0, 200, 150));
				break;
			default:
				dl->AddRectFilled(a, b, IM_COL32(0, 0, 0, 255));
				dl->AddImage(ImTextureRef(mask.handle), a, b);
				break;
			}
			dl->AddRect(a, b, IM_COL32(110, 110, 110, 255));
			ImGui::Dummy(ImVec2(w, h));
		}

		// "x % of the screen" / empty, from the texels counted on the GPU (-1: not read back yet).
		void coverage_line(const char *what, int64_t texels, uint32_t total)
		{
			if (texels < 0 || total == 0)
				ImGui::TextDisabled("%s: measuring...", what);
			else if (texels == 0)
				ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "%s: empty (no pixel captured)", what);
			else
				ImGui::Text("%s: %.2f %% of the screen", what, 100.0 * static_cast<double>(texels) / total);
		}
	}

	void OverlayUI::copy_report_button()
	{
		if (ImGui::Button("Copy report"))
		{
			std::string r = _compute.report();
			const ExclusionSet set = _tracker.exclusions();
			r += "UI exclusion: " + std::to_string(set.pixel.size()) + " pixel and " + std::to_string(set.vertex.size()) + " vertex shaders excluded, " +
				std::to_string(_tracker.shaders_seen()) + " shaders seen, selected " + hex64(_tracker.hunted()) + " (blink " +
				(_tracker.blink() ? "on" : "off") + "), mask note '" + _tracker.mask_note() + "', frame generation guard " +
				(_tracker.frame_generation_guard() ? "on" : "off") + ", last frame " + (_tracker.last_frame_generated() ? "generated" : "rendered") + "\n";
			ImGui::SetClipboardText(r.c_str());
			reshade::log::message(reshade::log::level::info, ("CRCGI Compute Offload report:\n" + r).c_str());
			_report_copied = 120;
		}
		help("Copies what the add-on is doing (and why something does not work) as text, to paste into a bug report. It is also written "
		     "to ReShade.log.");
		if (_report_copied > 0)
		{
			--_report_copied;
			ImGui::SameLine();
			ImGui::TextDisabled("copied, and written to ReShade.log");
		}
	}

	void OverlayUI::ui_preview(size_t excluded)
	{
		if (!ImGui::CollapsingHeader("Preview of the captured layer", ImGuiTreeNodeFlags_DefaultOpen))
			return;
		_compute.request_preview();                   // made only while this is shown
		ImGui::RadioButton("Captured UI", &_preview_mode, 0);
		ImGui::SameLine();
		ImGui::RadioButton("Highlighted on the picture", &_preview_mode, 1);
		ImGui::SameLine();
		ImGui::RadioButton("Mask", &_preview_mode, 2);
		help("What the effect treats as UI right now, scaled down: every pixel that changed after the first draw of an excluded shader in "
		     "the frame. That UI keeps exactly the game's pixels, and (with Block Excluded UI from Emitting Light) lights nothing.\n"
		     "Captured UI: only the captured pixels, on a checkerboard. Highlighted: the picture with the captured pixels tinted.\n"
		     "Mask: white where captured. If parts of the game world show up here, an excluded shader is not only UI (or draws "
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
				ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "No preview: CRCGI v3 does not run: %s", why.c_str());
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
			ImGui::TextDisabled("No capture: %s", why.empty() ? "not made yet" : ("CRCGI v3 does not run: " + why).c_str());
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

	void OverlayUI::tab_estimation(effect_runtime *runtime)
	{
		// Every optimization here can be switched on its own; off runs the baseline code. Compare one at a time against the baseline
		// (same scene, same camera path), then combine the ones that help.
		ImGui::TextDisabled("Each switch is independent; off runs the baseline. Compare one at a time, then combine.");
		if (ImGui::CollapsingHeader("Runtime switches (no reload)", ImGuiTreeNodeFlags_DefaultOpen))
		{
			bool gi = _compute.optimization(kGICheckerboarding);
			if (ImGui::Checkbox("GI Checkerboarding", &gi))
				set_runtime_switch(kGICheckerboarding, gi);
			help("Far cascade probes that have valid reprojected history update every other frame, in a checkerboard. Less GPU time in "
			     "the far cascades; their light reacts a frame later.");
			bool shadow = _compute.optimization(kShadowCheckerboarding);
			if (ImGui::Checkbox("Shadow Checkerboarding", &shadow))
				set_runtime_switch(kShadowCheckerboarding, shadow);
			help("Each contact texel traces 4 of its 8 directions per frame, alternating with its neighbours, while Temporal "
			     "Accumulation and Shadow Blur are on: about half the contact march's cost; the blur and the history average the two sets.");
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
		if (ImGui::CollapsingHeader("Compiled switches: proven (on by default)", ImGuiTreeNodeFlags_DefaultOpen))
			for (const CompileOption &o : kProven)
				option(o);
		if (ImGui::CollapsingHeader("Compiled switches: experimental (off by default) (per GPU tuning is needed)", ImGuiTreeNodeFlags_DefaultOpen))
			for (const CompileOption &o : kExperimental)
				option(o);
		if (ImGui::Button("Baseline (all compiled switches off)"))
		{
			set_all(kProven, std::size(kProven), false, false);
			set_all(kExperimental, std::size(kExperimental), false, false);
		}
		ImGui::SameLine();
		if (ImGui::Button("Defaults"))
		{
			set_all(kProven, std::size(kProven), true, false);
			set_all(kExperimental, std::size(kExperimental), true, false);
		}
		help("Changing a compiled switch reloads the effect and recompiles the kernels it changes (they are cached on disk). The switches "
		     "do not depend on each other: any combination is valid.");
		if (changed)
			runtime->reload_effect_next_frame(effect);
		if (ImGui::CollapsingHeader("Optimization presets"))
			optimization_presets(runtime);
		ImGui::Separator();
		const GpuTiming t = _compute.timing();
		if (!t.supported || t.total_ms <= 0.0)
		{
			// Say exactly where it stops.
			const std::string why = _compute.why_not_running();
			if (!why.empty())
				ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "Nothing to measure: CRCGI v3 does not run: %s", why.c_str());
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
		ImGui::Text("GPU time of CRCGI v3: %.2f ms (average), %.2f ms (last frame)", t.total_ms, t.last_ms);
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
	}

	void OverlayUI::optimization_presets(effect_runtime *runtime)
	{
		ImGui::TextWrapped("A preset holds every switch above, runtime and compiled, in a small .ini file: to compare setups, go back to one, "
		                   "or share one for a game or a GPU.");
		const std::filesystem::path folder = _addon_dir / "CRCGI_Optimization_Presets";
		if (ImGui::Button("Export current switches"))
		{
			OptimizationPreset p;
			p.game = _profile.game;
			for (uint32_t f : { kGICheckerboarding, kShadowCheckerboarding, kGroupPasses })
				if (_compute.optimization(f))
					p.runtime |= f;
			auto add = [&](const CompileOption *list, size_t n) {
				for (size_t i = 0; i < n; ++i)
				{
					std::string value;
					const bool defined = effective_definition(runtime, kEffectFile, list[i].name, value);
					p.compiled[list[i].name] = (defined ? value != "0" : list[i].default_on) ? "1" : "0";
				}
			};
			add(kProven, std::size(kProven));
			add(kExperimental, std::size(kExperimental));
			const std::filesystem::path out = optimization_preset_path(_addon_dir, p.game);
			std::string err;
			if (save_optimization_preset(out, p, err))
			{
				ImGui::SetClipboardText(utf8(out).c_str());
				_preset_message = "Exported to " + utf8(out) + " (path copied to the clipboard)";
				_preset_error = false;
			}
			else
			{
				_preset_message = err;
				_preset_error = true;
			}
		}
		help("Writes CRCGI_Optimization_Presets\\<game>_<date>.ini next to the add-on.");

		// The presets already in the folder, newest first, to pick one without typing its path.
		std::vector<std::filesystem::path> found;
		{
			std::error_code ec;
			for (std::filesystem::directory_iterator it(folder, ec), end; !ec && it != end; it.increment(ec))
				if (it->path().extension() == ".ini")
					found.push_back(it->path());
			std::sort(found.begin(), found.end(), [](const auto &a, const auto &b) { return a.filename() > b.filename(); });
		}
		if (!found.empty())
		{
			ImGui::SetNextItemWidth(-220.0f);
			if (ImGui::BeginCombo("##presets", "Presets in the folder"))
			{
				for (const std::filesystem::path &f : found)
					if (ImGui::Selectable(utf8(f.filename()).c_str()))
						std::snprintf(_preset_path, sizeof(_preset_path), "%s", utf8(f).c_str());
				ImGui::EndCombo();
			}
		}
		ImGui::SetNextItemWidth(-220.0f);
		ImGui::InputTextWithHint("##preset", "path of a preset (.ini)", _preset_path, sizeof(_preset_path));
		ImGui::SameLine();
		if (ImGui::Button("Paste##preset"))
			paste_into(_preset_path, sizeof(_preset_path));
		ImGui::SameLine();
		if (ImGui::Button("Import##preset"))
		{
			OptimizationPreset p;
			std::string err;
			const std::string path = clean_path_text(_preset_path);
			if (load_optimization_preset(path_from_utf8(path), p, err))
			{
				for (uint32_t f : { kGICheckerboarding, kShadowCheckerboarding, kGroupPasses })
					set_runtime_switch(f, (p.runtime & f) != 0);
				for (const auto &[name, value] : p.compiled)
					runtime->set_preprocessor_definition_for_effect(kEffectFile, name.c_str(), value.c_str());
				if (!p.compiled.empty())
					runtime->reload_effect_next_frame(kEffectFile);
				_preset_message = "Imported " + utf8(path_from_utf8(path).filename()) + " (" + std::to_string(p.compiled.size()) +
					" compiled switches" + (p.game.empty() ? std::string() : ", made for " + p.game) + ")";
				_preset_error = false;
			}
			else
			{
				_preset_message = err;
				_preset_error = true;
			}
		}
		help("Sets every switch the preset lists (the others stay as they are); compiled switches reload the effect. A preset may only "
		     "set CRCGI_ switches to whole numbers: anything else in the file is refused.");
		if (!_preset_message.empty())
		{
			if (_preset_error)
				ImGui::TextColored(ImVec4(1.0f, 0.4f, 0.3f, 1.0f), "%s", _preset_message.c_str());
			else
				ImGui::TextWrapped("%s", _preset_message.c_str());
		}
	}

	void OverlayUI::tab_diagnostics(effect_runtime *runtime)
	{
		const GraphicsApi api = _compute.api();
		const ImVec4 colour = api == GraphicsApi::unsupported ? ImVec4(1.0f, 0.45f, 0.3f, 1.0f) : ImVec4(0.4f, 0.9f, 0.5f, 1.0f);
		ImGui::TextColored(colour, "[ %s ]", to_string(api));
		ImGui::SameLine();
		ImGui::TextUnformatted(_compute.compute_mode());
		ImGui::TextWrapped("%s", _compute.api_description().c_str());
		ImGui::Text("Kernels: %s", _compute.compiler_description().c_str());
		{
			const std::string why = _compute.why_not_running();
			const uint64_t ago = _compute.frames_since_run();
			if (why.empty() && ago <= 2)
				ImGui::TextColored(ImVec4(0.4f, 0.9f, 0.5f, 1.0f), "CRCGI v3 runs.");
			else if (!why.empty())
				ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "CRCGI v3 does not run: %s", why.c_str());
			else
				ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "CRCGI v3 has not run for %s renders.", ago == UINT64_MAX ? "any" : std::to_string(ago).c_str());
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
				ImGui::Text("%zu (%zu textures)", m.passes, m.textures);
				ImGui::TableNextColumn();
				ImGui::Text("%.1f MB", m.memory_bytes / (1024.0 * 1024.0));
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

	// ------------------------------------------------------------------------------------------------------------------------------
	// For Nerds: the pipeline as a GPU profiler shows it
	// ------------------------------------------------------------------------------------------------------------------------------

	namespace
	{
		ImU32 stage_colour(const char *stage)
		{
			const std::string_view s(stage ? stage : "");
			if (s == "Geometry" || s == "Motion" || s == "Field of view") return IM_COL32(90, 160, 230, 255);
			if (s == "Radiance cascades") return IM_COL32(240, 170, 60, 255);
			if (s == "GI" || s == "Multibounce" || s == "Brightness") return IM_COL32(230, 110, 70, 255);
			if (s == "Shadow (CTAO)") return IM_COL32(150, 110, 220, 255);
			if (s == "Sky" || s == "Off-screen canvas") return IM_COL32(90, 200, 170, 255);
			if (s == "Composite" || s == "Tonemapper") return IM_COL32(200, 200, 200, 255);
			return IM_COL32(150, 150, 150, 255);
		}
	}

	void OverlayUI::tab_nerds()
	{
		const std::vector<PassInfo> passes = _compute.pass_info();
		const GpuTiming t = _compute.timing();
		if (passes.empty())
		{
			const std::string why = _compute.why_not_running();
			ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "No passes yet%s%s", why.empty() ? "" : ": CRCGI v3 does not run: ", why.c_str());
			return;
		}
		std::map<std::string, double> ms;
		double max_ms = 0.0;
		for (const GpuTiming::Stage &s : t.stages)
		{
			ms[s.name] = s.ms;
			max_ms = std::max(max_ms, s.ms);
		}
		ImGui::Text("GPU time %.2f ms (average)  |  %zu passes, %zu ran last frame", t.total_ms, passes.size(),
			static_cast<size_t>(std::count_if(passes.begin(), passes.end(), [](const PassInfo &p) { return p.ran; })));
		help("Every pass of the effect in the order the add-on dispatches it, with its GPU time (timestamps around each pass, averaged; "
		     "with Group Independent Passes overlapping passes share time). Greyed passes did not run last frame: their module is off "
		     "(a master slider at 0), their switch or setting removes them, or a fused pass does their work. Click a pass to see what "
		     "it computes and to look at its outputs as they are right after it ran. The composite and the edge anti-aliasing run "
		     "afterwards in the effect itself (pixel shaders).");

		if (ImGui::BeginTable("nerds_passes", 6, ImGuiTableFlags_Borders | ImGuiTableFlags_RowBg | ImGuiTableFlags_ScrollY | ImGuiTableFlags_Resizable,
				ImVec2(0, 300)))
		{
			ImGui::TableSetupScrollFreeze(0, 1);
			ImGui::TableSetupColumn("#", ImGuiTableColumnFlags_WidthFixed, 24.0f);
			ImGui::TableSetupColumn("Pass", ImGuiTableColumnFlags_WidthFixed, 130.0f);
			ImGui::TableSetupColumn("Stage", ImGuiTableColumnFlags_WidthFixed, 120.0f);
			ImGui::TableSetupColumn("Output size", ImGuiTableColumnFlags_WidthFixed, 110.0f);
			ImGui::TableSetupColumn("ms", ImGuiTableColumnFlags_WidthFixed, 52.0f);
			ImGui::TableSetupColumn("Share of the frame");
			ImGui::TableHeadersRow();
			int row = 0;
			for (const PassInfo &p : passes)
			{
				const PassNote *note = find_pass_note(p.name);
				ImGui::TableNextRow();
				ImGui::TableNextColumn();
				ImGui::Text("%d", ++row);
				ImGui::TableNextColumn();
				if (!p.ran)
					ImGui::PushStyleColor(ImGuiCol_Text, ImGui::GetStyleColorVec4(ImGuiCol_TextDisabled));
				if (ImGui::Selectable(p.name.c_str(), _nerd_pass == p.name, ImGuiSelectableFlags_SpanAllColumns))
				{
					if (_nerd_pass != p.name)
						_nerd_output = 0;
					_nerd_pass = p.name;
				}
				ImGui::TableNextColumn();
				ImGui::TextUnformatted(note ? note->stage : "-");
				ImGui::TableNextColumn();
				if (!p.writes.empty())
					ImGui::Text("%u x %u", p.writes[0].width, p.writes[0].height);
				ImGui::TableNextColumn();
				const auto it = ms.find(p.name);
				const double v = (p.ran && it != ms.end()) ? it->second : 0.0;
				if (p.ran && it != ms.end())
					ImGui::Text("%.3f", v);
				else
					ImGui::TextUnformatted("-");
				ImGui::TableNextColumn();
				if (v > 0.0 && max_ms > 0.0)
				{
					const ImVec2 a = ImGui::GetCursorScreenPos();
					const float w = ImGui::GetContentRegionAvail().x;
					const float h = ImGui::GetTextLineHeight();
					ImDrawList *dl = ImGui::GetWindowDrawList();
					dl->AddRectFilled(a, ImVec2(a.x + w * static_cast<float>(v / max_ms), a.y + h), note ? stage_colour(note->stage) : IM_COL32(150, 150, 150, 255));
					ImGui::Dummy(ImVec2(w, h));
					if (ImGui::IsItemHovered())
						ImGui::SetTooltip("%.1f %% of the effect's GPU time", t.total_ms > 0.0 ? 100.0 * v / t.total_ms : 0.0);
				}
				if (!p.ran)
					ImGui::PopStyleColor();
			}
			ImGui::EndTable();
		}

		const auto sel = std::find_if(passes.begin(), passes.end(), [&](const PassInfo &p) { return p.name == _nerd_pass; });
		if (sel == passes.end())
		{
			ImGui::TextDisabled("Select a pass above.");
			return;
		}
		const PassInfo &p = *sel;
		const PassNote *note = find_pass_note(p.name);
		ImGui::Separator();
		ImGui::Text("%s  (kernel %s, %u x %u x %u thread groups)%s", p.name.c_str(), p.kernel.c_str(), p.groups[0], p.groups[1], p.groups[2],
			p.ran ? "" : "  - did not run last frame");
		if (note)
		{
			ImGui::TextDisabled("%s, runs at: %s", note->stage, note->rate);
			ImGui::TextWrapped("%s", note->what);
			if (ImGui::TreeNodeEx("The math", ImGuiTreeNodeFlags_DefaultOpen))
			{
				ImGui::TextUnformatted(note->math);
				ImGui::TreePop();
			}
		}
		if (ImGui::TreeNode("Reads"))
		{
			for (const PassInfo::Tex &x : p.reads)
				ImGui::BulletText("%s  %u x %u %s%s", x.name.c_str(), x.width, x.height, x.format, x.levels > 1 ? (", " + std::to_string(x.levels) + " mips").c_str() : "");
			ImGui::TreePop();
		}
		if (p.writes.empty())
			return;

		// The inspector: one output of this pass, right after it ran.
		_nerd_output = std::clamp(_nerd_output, 0, static_cast<int>(p.writes.size()) - 1);
		ImGui::SetNextItemWidth(260.0f);
		if (ImGui::BeginCombo("Output", p.writes[_nerd_output].name.c_str()))
		{
			for (int i = 0; i < static_cast<int>(p.writes.size()); ++i)
			{
				const PassInfo::Tex &x = p.writes[i];
				const std::string label = "u" + std::to_string(i) + "  " + x.name + "  " + std::to_string(x.width) + " x " + std::to_string(x.height) + " " + x.format;
				if (ImGui::Selectable(label.c_str(), i == _nerd_output))
					_nerd_output = i;
			}
			ImGui::EndCombo();
		}
		ImGui::SameLine();
		ImGui::SetNextItemWidth(220.0f);
		ImGui::Combo("Shows", &_nerd_channel, "RGB\0R\0G\0B\0A\0R as heat map\0RG as normal (-1..1)\0RG as normal (0..1)\0");
		ImGui::SetNextItemWidth(260.0f);
		ImGui::SliderFloat("Scale", &_nerd_scale, 0.01f, 1000.0f, "%.3f", ImGuiSliderFlags_Logarithmic);
		ImGui::SameLine();
		ImGui::SetNextItemWidth(160.0f);
		ImGui::SliderFloat("Offset", &_nerd_bias, -1.0f, 1.0f, "%.3f");
		ImGui::SameLine();
		if (ImGui::SmallButton("Reset"))
		{
			_nerd_scale = 1.0f;
			_nerd_bias = 0.0f;
		}
		help("shown = saturate(value x Scale + Offset). Depth, thickness and distances are far below 1 or far above it: raise or lower "
		     "Scale until the structure shows. Not-a-number and infinite texels are magenta. The view is made right after the pass "
		     "ran, so a texture that a later pass writes again shows this pass's result; it costs one small dispatch while this tab is "
		     "open. History textures show this frame's result.");
		_compute.request_inspect(p.name, _nerd_output, static_cast<uint32_t>(_nerd_channel), _nerd_scale, _nerd_bias);

		const InspectView v = _compute.inspect_view();
		if (!v.error.empty())
		{
			ImGui::TextColored(ImVec4(1.0f, 0.45f, 0.3f, 1.0f), "%s", v.error.c_str());
			return;
		}
		if (!v.valid || v.pass != p.name)
		{
			ImGui::TextDisabled(p.ran ? "The view is made in the next frames." : "The pass did not run last frame: nothing to show.");
			return;
		}
		ImGui::TextDisabled("%s after %s (%u x %u)%s", v.texture.c_str(), v.pass.c_str(), v.source_width, v.source_height,
			v.frames_ago > 3 ? "  - not updated: the effect is not running" : "");
		const float avail = std::max(64.0f, ImGui::GetContentRegionAvail().x);
		const float aspect = static_cast<float>(std::max(v.source_height, 1u)) / static_cast<float>(std::max(v.source_width, 1u));
		float w = avail, h = avail * aspect;
		if (h > 400.0f)
		{
			w *= 400.0f / h;
			h = 400.0f;
		}
		ImGui::Image(ImTextureRef(v.view.handle), ImVec2(w, h));
	}
}

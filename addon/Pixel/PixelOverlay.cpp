// CRCGI v5.0 Pixel add-on: overlay (see PixelOverlay.hpp).
#include "PixelOverlay.hpp"
#include "../Core/EffectDefinitions.hpp"
#include "../UI/Widgets.hpp"

#include <algorithm>
#include <cstdio>
#include <cstdlib>

using namespace reshade::api;

namespace crcgi
{
	PixelOverlay::PixelOverlay(ShaderTracker &tracker) : _tracker(tracker)
	{
	}

	void PixelOverlay::set_context(const std::filesystem::path &addon_dir, const std::string &executable)
	{
		_presets.set_context(addon_dir, executable);
		_profile_files.set_folder(profile_folder(addon_dir), list_profiles);
		_profile_path = remembered_profile(addon_dir, executable);
		_profile_files.choose(_profile_path);
		std::error_code ec;
		if (std::filesystem::exists(_profile_path, ec))
			load_profile_now(false);
	}

	void PixelOverlay::apply_profile(const UIProfile &p)
	{
		_profile = p;
		ExclusionSet set = p.set;
		set.pixel.insert(set.fog.begin(), set.fog.end());
		set.fog.clear();
		_tracker.set_exclusions(set);
	}

	UIProfile PixelOverlay::current_profile() const
	{
		UIProfile p = _profile;                        // translucent layers and the compute add-on's settings are kept as they were in the file
		const ExclusionSet set = _tracker.exclusions();
		p.set.pixel = set.pixel;
		p.set.vertex = set.vertex;
		// Preserve legacy translucent captures while allowing the unified list to remove them.
		for (auto it = p.set.fog.begin(); it != p.set.fog.end(); )
			if (!p.set.pixel.erase(it->first))
				it = p.set.fog.erase(it);
			else
				++it;
		return p;
	}

	void PixelOverlay::save_profile_now()
	{
		const std::filesystem::path file = _profile_files.chosen();
		const UIProfile p = current_profile();
		_message_error = !save_profile(file, p, _message);
		if (_message_error)
			return;
		_profile = p;
		_profile_path = file;
		_profile_files.refresh();
		remember_profile(_profile_files.folder(), file);
		_message = "Saved " + utf8(file);
	}

	void PixelOverlay::load_profile_now(bool merge)
	{
		const std::filesystem::path file = _profile_files.chosen();
		UIProfile p;
		_message_error = !load_profile(file, p, _message);
		if (_message_error)
			return;
		if (merge)
		{
			UIProfile merged = current_profile();
			const size_t added = merge_profile(merged, p);
			apply_profile(merged);
			_message = "Merged " + std::to_string(added) + " shaders from " + utf8(file.filename()) + " (Save keeps them)";
			return;
		}
		apply_profile(p);
		_profile_path = file;
		remember_profile(_profile_files.folder(), file);
		_message = "Loaded " + utf8(file.filename()) + " (" + std::to_string(p.set.pixel.size() + p.set.vertex.size() + p.set.fog.size()) + " shaders).";
	}

	std::vector<EffectTarget> PixelOverlay::loaded_targets(effect_runtime *runtime) const
	{
		std::vector<EffectTarget> t;
		if (runtime->find_uniform_variable(kPixelEffectFile, "OcclusionAmount").handle != 0)
			t.push_back({ kPixelEffectFile, "CRCGI_", true, true });
		if (runtime->find_uniform_variable(kCTAOEffectFile, "OcclusionAmount").handle != 0)
			t.push_back({ kCTAOEffectFile, "CTAO_", false, false });
		return t;
	}

	void PixelOverlay::draw(effect_runtime *runtime)
	{
		bool ui_tab = false;
		if (ImGui::BeginTabBar("crcgi_pixel_tabs"))
		{
			if (ImGui::BeginTabItem("Shader Exclusion"))
			{
				ui_tab = true;
				tab_ui_exclusion();
				ImGui::EndTabItem();
			}
			if (ImGui::BeginTabItem("Optimization Helper"))
			{
				tab_optimization(runtime);
				ImGui::EndTabItem();
			}
			if (ImGui::BeginTabItem("For Nerds"))
			{
				tab_nerds(runtime);
				ImGui::EndTabItem();
			}
			ImGui::EndTabBar();
		}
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

	void PixelOverlay::tab_ui_exclusion()
	{
		const ExclusionSet set = _tracker.exclusions();
		const size_t n_excluded = set.pixel.size() + set.vertex.size();
		ImGui::Text("Excluded shaders: %zu", n_excluded);
		help("The effects are drawn right before the first draw of an excluded shader in each frame, instead of at the end of the frame, "
		     "so the excluded layer is drawn over the finished picture and keeps exactly the game's pixels; it also gives the effects no light. "
		     "That needs the excluded shader to draw onto the screen outside a render pass.");
		if (n_excluded != 0)
		{
			if (_tracker.before_ui_ran())
				ImGui::TextDisabled("Last frame: the effects ran before the excluded layer.");
			else
				ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "Last frame: no excluded draw on the screen outside a render pass; the effects ran at the end.");
		}

		ImGui::Separator();
		ImGui::TextUnformatted("Pixel shaders in frame order (the last drawn first)");
		help("Every pixel shader the game draws with, sorted by where its last draw of the frame is: UI is drawn last, so it is near the "
		     "top. Select one (or step with the arrows): it blinks on screen, so it is easy to tell what it draws.");
		const std::vector<ShaderCandidate> cands = _tracker.candidates();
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
			_tracker.set_hunted(_hunt_ps);
			if (_hunt_ps != 0)
			{
				ImGui::SameLine();
				ImGui::Text("Selected: PS %s", hex64(_hunt_ps).c_str());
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
			}
		}
		if (ImGui::BeginTable("cands", 4, ImGuiTableFlags_Borders | ImGuiTableFlags_RowBg | ImGuiTableFlags_ScrollY, ImVec2(0, 220)))
		{
			ImGui::TableSetupColumn("Exclude");
			ImGui::TableSetupColumn("Last draw in frame");
			ImGui::TableSetupColumn("Pixel shader");
			ImGui::TableSetupColumn("Draws");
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
				ImGui::Text("%llu", static_cast<unsigned long long>(c.draws));
				ImGui::PopID();
			}
			ImGui::EndTable();
		}

		ImGui::Separator();
		ImGui::TextUnformatted("Shader exclusion presets");
		help("Every profile is one .ini file in CRCGI_UI_Profiles next to the add-on. Files copied into that folder show up in the list; files "
		     "of another kind are not listed. The profile loaded or saved last is loaded again when the game starts.");
		ImGui::TextDisabled("In use: %s", utf8(_profile_path.filename()).c_str());
		_profile_files.draw("profiles");
		ImGui::BeginDisabled(_profile_files.chosen().empty());
		if (ImGui::Button("Load##profile"))
			load_profile_now(false);
		ImGui::SameLine();
		if (ImGui::Button("Merge##profile"))
			load_profile_now(true);
		ImGui::SameLine();
		if (ImGui::Button("Save##profile"))
			save_profile_now();
		ImGui::EndDisabled();
		ImGui::SameLine();
		if (ImGui::Button("Copy folder path##profile"))
			ImGui::SetClipboardText(utf8(_profile_files.folder()).c_str());
		help("Load: the file above replaces the exclusions (unsaved changes are dropped). Merge: its shaders are added to yours, and labels "
		     "you already have stay. Save: writes the exclusions to the file above.");
		if (!_message.empty())
		{
			if (_message_error)
				ImGui::TextColored(ImVec4(1.0f, 0.4f, 0.3f, 1.0f), "%s", _message.c_str());
			else
				ImGui::TextWrapped("%s", _message.c_str());
		}
	}

	void PixelOverlay::tab_optimization(effect_runtime *runtime)
	{
		_polarity.draw();
		const std::vector<EffectTarget> targets = loaded_targets(runtime);
		if (targets.empty())
		{
			ImGui::TextDisabled("Neither CRCGI_Pixel.fx nor CTAO.fx is loaded.");
			return;
		}
		std::function<void()> depth_setup;                 // reads CRCGI_Pixel.fx's depth; CTAO.fx follows it
		if (std::string_view(targets.front().file) == kPixelEffectFile)
			depth_setup = [&]() {
				std::vector<const char *> files;
				for (const EffectTarget &t : targets)
					files.push_back(t.file);
				_depth_setup.draw(runtime, files);
			};
		// GI Checkerboarding is a preprocessor definition here (the compute add-on switches it without a reload).
		const char *const effect = targets.front().file;
		GICheckerboardSetter set_checkerboard;
		int checkerboard = -1;                             // CTAO.fx alone: no GI
		if (targets.front().has_secondary)
		{
			std::string value;
			checkerboard = !effective_definition(runtime, effect, "CRCGI_GI_CHECKERBOARD", value) || std::atoi(value.c_str()) != 0;
			set_checkerboard = [runtime, effect, checkerboard](bool on) {
				if (on == (checkerboard != 0))
					return;
				runtime->set_preprocessor_definition_for_effect(effect, "CRCGI_GI_CHECKERBOARD", on ? "1" : "0");
				runtime->save_current_preset();
				runtime->reload_effect_next_frame(effect);
			};
		}
		quality_settings_panel(runtime, targets, "Effects compiled before for a tier's resolutions come from ReShade's effect cache.", depth_setup,
			set_checkerboard, checkerboard);
		if (targets.front().has_secondary)
		{
			bool on = checkerboard != 0;
			if (ImGui::Checkbox("GI Checkerboarding", &on))
				set_checkerboard(on);
			help("GI only: the probes of cascade 3 and up that have valid reprojected history trace every other frame, in a "
			     "checkerboard, and reuse their history in between. Less GPU time in the far cascades; their light reacts a frame later. "
			     "Changing it reloads the effect (CRCGI_GI_CHECKERBOARD).");
			if (ImGui::CollapsingHeader("Optimization presets", ImGuiTreeNodeFlags_DefaultOpen))
				_presets.draw(runtime, targets.front(), {}, set_checkerboard, checkerboard);
		}
	}

	void PixelOverlay::tab_nerds(effect_runtime *runtime)
	{
		const std::vector<EffectTarget> targets = loaded_targets(runtime);
		control_level_panel(runtime, targets);
		ImGui::Separator();

		// The effects' own textures, by name: what each pass left in them by the end of the frame.
		_textures.clear();
		for (const EffectTarget &t : targets)
		{
			runtime->enumerate_texture_variables(t.file, [&](effect_runtime *rt, effect_texture_variable v) {
				char name[128] = "";
				size_t size = sizeof(name);
				rt->get_texture_variable_name(v, name, &size);
				const std::string n = name;
				if (n.rfind("CRCGIV50_", 0) == 0 || n.rfind("CTAO_", 0) == 0)
					_textures.push_back({ t.file, n, v });
			});
		}
		if (_textures.empty())
		{
			ImGui::TextDisabled("No effect textures yet (the effects are not loaded).");
			return;
		}
		ImGui::SetNextItemWidth(320.0f);
		if (ImGui::BeginCombo("Texture", _nerd_texture.empty() ? "Select a texture" : _nerd_texture.c_str()))
		{
			for (const InspectTexture &t : _textures)
			{
				const std::string id = t.effect + "/" + t.name;
				if (ImGui::Selectable(id.c_str(), id == _nerd_texture))
					_nerd_texture = id;
			}
			ImGui::EndCombo();
		}
		ImGui::SameLine();
		ImGui::Checkbox("Fullscreen view", &_nerd_fullscreen);
		help("Each texture as the effect left it at the end of the frame (a texture written by several passes shows the last one), as "
		     "stored: one-channel formats show in red. Fullscreen view stretches the same image over the whole game picture, also while "
		     "the overlay is closed.");
		const auto sel = std::find_if(_textures.begin(), _textures.end(), [&](const InspectTexture &t) { return t.effect + "/" + t.name == _nerd_texture; });
		if (sel == _textures.end())
			return;
		resource_view srv = {}, srv_srgb = {};
		runtime->get_texture_binding(sel->variable, &srv, &srv_srgb);
		if (!srv.handle)
		{
			ImGui::TextDisabled("This texture is not in use now.");
			return;
		}
		const resource_desc d = runtime->get_device()->get_resource_desc(runtime->get_device()->get_resource_from_view(srv));
		ImGui::TextDisabled("%u x %u, %u mip levels", d.texture.width, d.texture.height, static_cast<unsigned>(d.texture.levels));
		fitted_image(srv, d.texture.width, d.texture.height, 400.0f);
	}

	void PixelOverlay::draw_always(effect_runtime *runtime)
	{
		if (!_nerd_fullscreen || _nerd_texture.empty())
			return;
		const size_t slash = _nerd_texture.find('/');
		if (slash == std::string::npos)
			return;
		const effect_texture_variable v = runtime->find_texture_variable(_nerd_texture.substr(0, slash).c_str(), _nerd_texture.substr(slash + 1).c_str());
		if (v.handle == 0)
			return;
		resource_view srv = {}, srv_srgb = {};
		runtime->get_texture_binding(v, &srv, &srv_srgb);
		fullscreen_image(srv);
	}
}

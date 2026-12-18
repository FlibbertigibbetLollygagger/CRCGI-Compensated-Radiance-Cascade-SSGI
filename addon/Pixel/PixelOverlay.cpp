// CRCGI v4.0 Pixel add-on: overlay (see PixelOverlay.hpp).
#include "PixelOverlay.hpp"
#include "../UI/Widgets.hpp"

#include <algorithm>
#include <cstdio>

using namespace reshade::api;

namespace crcgi
{
	PixelOverlay::PixelOverlay(ShaderTracker &tracker) : _tracker(tracker)
	{
	}

	void PixelOverlay::set_context(const std::filesystem::path &addon_dir, const std::string &executable)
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
				_profile = p;
				ExclusionSet set = p.set;
				set.pixel.insert(set.fog.begin(), set.fog.end());
				set.fog.clear();
				_tracker.set_exclusions(set);
				_message = "Loaded " + utf8(_profile_path.filename()) + " (" + std::to_string(set.pixel.size() + set.vertex.size()) + " shaders).";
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
	}

	UIProfile PixelOverlay::current_profile() const
	{
		UIProfile p = _profile;                        // translucent layers and the compute add-on's settings are kept as they were in the file
		p.executable = _executable;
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
		std::string err;
		const UIProfile p = current_profile();
		if (save_profile(_profile_path, p, err))
		{
			_profile = p;
			_message = "Saved " + utf8(_profile_path);
			_message_error = false;
		}
		else
		{
			_message = err;
			_message_error = true;
		}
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
		ImGui::TextWrapped("Profile: %s", utf8(_profile_path).c_str());
		if (ImGui::Button("Save"))
			save_profile_now();
		help("Save the current list in the shared game profile. Copy this INI to share your exclusions.");
		ImGui::SameLine();
		if (ImGui::Button("Copy profile path"))
			ImGui::SetClipboardText(utf8(_profile_path).c_str());
		ImGui::InputTextWithHint("##import_profile", "Path to a shared profile (.ini)", _import_path, sizeof(_import_path));
		ImGui::SameLine();
		if (ImGui::Button("Merge"))
		{
			UIProfile incoming;
			std::string err;
			if (load_profile(path_from_utf8(clean_path_text(_import_path)), incoming, err))
			{
				_profile = current_profile();
				const auto count = merge_profile(_profile, incoming);
				ExclusionSet merged = _profile.set;
				merged.pixel.insert(merged.fog.begin(), merged.fog.end());
				merged.fog.clear();
				_tracker.set_exclusions(merged);
				_message = "Added " + std::to_string(count) + " shaders. Select Save to keep the merged list.";
				_message_error = false;
			}
			else
			{
				_message = err;
				_message_error = true;
			}
		}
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
		_polarity.draw(runtime, kPixelEffectFile);
		const std::vector<EffectTarget> targets = loaded_targets(runtime);
		if (targets.empty())
		{
			ImGui::TextDisabled("Neither CRCGI_v4_0_PixelShader.fx nor CTAO.fx is loaded.");
			return;
		}
		quality_settings_panel(runtime, targets, "Effects compiled before for a tier's resolutions come from ReShade's effect cache.");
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
				if (n.rfind("CRCGIV40_", 0) == 0 || n.rfind("CTAO_", 0) == 0)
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

// CRCGI Compute Offload: overlay (see OverlayUI.hpp). The tabs are in Tab*.cpp.
#include "OverlayUI.hpp"
#include "Widgets.hpp"

using namespace reshade::api;

namespace crcgi
{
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
				_message = "Loaded " + utf8(_profile_path.filename()) + " (" + std::to_string(p.set.pixel.size() + p.set.vertex.size() + p.set.fog.size()) + " shaders).";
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
			for (uint32_t f : { kGICheckerboarding, kGroupPasses })
				_compute.set_optimization(f, (flags & f) != 0);
		_compute.set_optimization(kGroupPasses, true);   // always on (not a switch any more)
	}

	void OverlayUI::set_runtime_switch(uint32_t flag, bool on)
	{
		_compute.set_optimization(flag, on);
		uint32_t flags = 0;
		for (uint32_t f : { kGICheckerboarding, kGroupPasses })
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
			if (ImGui::BeginTabItem("Shader Exclusion"))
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
				tab_nerds(runtime);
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

	void OverlayUI::copy_report_button()
	{
		if (ImGui::Button("Copy report"))
		{
			std::string r = _compute.report();
			const ExclusionSet set = _tracker.exclusions();
			r += "shader exclusion: " + std::to_string(set.pixel.size() + set.fog.size()) + " pixel and " + std::to_string(set.vertex.size()) + " vertex shaders excluded, " +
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
}

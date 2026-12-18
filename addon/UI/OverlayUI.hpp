// CRCGI Compute Offload: the add-on's page in the ReShade overlay. Four tabs:
//   Shader Exclusion                   candidates, the shader hunter, the exclusion list, the mask setting, per-game profiles
//   Optimization Helper            runtime and compiled optimization switches (kept, and exported as presets), Quality Presets,
//                                  measured GPU time
//   Compute Offload & Diagnostics  API and compute mode, kernel compiler, loaded manifests, reload, frame generation guard
//   For Nerds                      every pass in frame order, like a GPU profiler: time, dispatch, inputs and outputs, the math it
//                                  runs, and a live view of any output right after its pass (also over the whole screen), and
//                                  the User Control Level
#pragma once

#include "../Compute/ComputeDevice.hpp"
#include "../Core/DepthPolarity.hpp"
#include "../UIExclusion/ProfileStorage.hpp"
#include "../UIExclusion/ShaderTracker.hpp"
#include "QualitySettings.hpp"

#include <string>

namespace crcgi
{
	inline constexpr const char *kEffectFile = "CRCGI_v4_0.fx";
	inline constexpr const char *kConfigSection = "CRCGI_COMPUTE";
	inline constexpr const char *kConfigRuntimeKey = "RuntimeOptimizations";

	class OverlayUI
	{
	public:
		OverlayUI(ComputeDevice &compute, ShaderTracker &tracker);

		// The game's executable (profile name) and the add-on folder (profiles live next to it). Loads the game's profile.
		void set_context(const std::filesystem::path &addon_dir, const std::string &executable);

		void draw(reshade::api::effect_runtime *runtime);
		void draw_always(reshade::api::effect_runtime *runtime);   // every frame, overlay open or not (Fullscreen view)
		DepthPolarityCheck &polarity() { return _polarity; }

	private:
		void tab_ui_exclusion(reshade::api::effect_runtime *runtime);
		void ui_preview(size_t excluded);
		void shader_preview();
		void copy_report_button();          // the add-on's state as text: clipboard and ReShade.log
		void tab_estimation(reshade::api::effect_runtime *runtime);
		void tab_diagnostics(reshade::api::effect_runtime *runtime);
		void tab_nerds(reshade::api::effect_runtime *runtime);
		void save_profile_now();
		void apply_profile(const UIProfile &p);
		UIProfile current_profile() const;
		bool profile_changed() const;       // exclusions or settings differ from the profile file as last loaded or saved
		void set_runtime_switch(uint32_t flag, bool on);   // and keeps the switches in ReShade.ini
		void optimization_presets(reshade::api::effect_runtime *runtime);
		void paste_into(char *buffer, size_t size);
		ComputeDevice &_compute;
		ShaderTracker &_tracker;
		std::filesystem::path _addon_dir, _profile_path;
		std::string _executable;
		UIProfile _profile;                 // metadata of the loaded profile (the exclusions live in the tracker)
		UIProfile _saved;                   // the profile file's content as last loaded or saved
		std::string _message;
		bool _message_error = false;
		float _base_fps = 60.0f;
		uint64_t _hunt_ps = 0;              // the selected (hunted) pixel shader
		char _label[128] = "";
		char _import_path[512] = "";
		char _preset_path[512] = "";
		std::string _preset_message;
		bool _preset_error = false;
		bool _tab_open = false;
		bool _freeze_list = false;
		std::vector<ShaderCandidate> _frozen_candidates;
		int _preview_mode = 0;              // 0 the captured layer alone, 1 highlighted on the picture, 2 the mask
		int _report_copied = 0;             // frames to show "copied"
		std::string _nerd_pass;             // For Nerds: the selected pass, its output, the view's channel, scale and offset
		int _nerd_output = 0;
		int _nerd_channel = 0;
		float _nerd_scale = 1.0f, _nerd_bias = 0.0f;
		DepthPolarityCheck _polarity;
		bool _nerd_fullscreen = false;      // For Nerds: the view over the whole game picture
		bool _tiers_precompiled = false;    // the Quality Presets tiers were handed to the background compiler
		static constexpr EffectTarget kComputeTarget = { kEffectFile, "CRCGI_", true, true };
	};
}

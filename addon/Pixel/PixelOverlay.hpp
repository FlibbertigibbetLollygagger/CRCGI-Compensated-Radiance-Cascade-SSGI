// CRCGI v4.0 Pixel add-on: its page in the ReShade overlay. Three tabs:
//   Shader Exclusion         the game's pixel shaders in frame order, the shader hunter (blink, before / after), the exclusion list and
//                        per-game profiles (the same files as the compute add-on's). The effects are rendered right before the first
//                        excluded UI draw of the frame, so the UI is drawn over the finished picture.
//   Optimization Helper  Quality Presets for CRCGI_v4_0_PixelShader.fx and CTAO.fx, and the depth buffer orientation check
//   For Nerds            the User Control Level and every intermediate texture of the effects (CRCGIV40_*, CTAO_*), also over the
//                        whole screen
// The effects do not need this add-on: they are self-contained, and the add-on only adds these tools.
#pragma once

#include "../Core/DepthPolarity.hpp"
#include "../UI/QualitySettings.hpp"
#include "../UIExclusion/ProfileStorage.hpp"
#include "../UIExclusion/ShaderTracker.hpp"

#include <filesystem>
#include <string>
#include <vector>

namespace crcgi
{
	inline constexpr const char *kPixelOverlayTitle = "CRCGI v4.0 - Shader Exclusion & Tools";
	inline constexpr const char *kPixelEffectFile = "CRCGI_v4_0_PixelShader.fx";
	inline constexpr const char *kCTAOEffectFile = "CTAO.fx";

	class PixelOverlay
	{
	public:
		explicit PixelOverlay(ShaderTracker &tracker);

		void set_context(const std::filesystem::path &addon_dir, const std::string &executable);
		void draw(reshade::api::effect_runtime *runtime);
		void draw_always(reshade::api::effect_runtime *runtime);   // every frame, overlay open or not (Fullscreen view)
		DepthPolarityCheck &polarity() { return _polarity; }

	private:
		struct InspectTexture
		{
			std::string effect, name;
			reshade::api::effect_texture_variable variable = {};
		};
		std::vector<EffectTarget> loaded_targets(reshade::api::effect_runtime *runtime) const;   // the effects that are loaded
		void tab_ui_exclusion();
		void tab_optimization(reshade::api::effect_runtime *runtime);
		void tab_nerds(reshade::api::effect_runtime *runtime);
		void save_profile_now();
		UIProfile current_profile() const;

		ShaderTracker &_tracker;
		DepthPolarityCheck _polarity;
		std::filesystem::path _addon_dir, _profile_path;
		std::string _executable;
		UIProfile _profile;
		std::string _message;
		bool _message_error = false;
		bool _tab_open = false;
		uint64_t _hunt_ps = 0;
		char _import_path[1024] = "";
		char _label[128] = "";
		std::vector<InspectTexture> _textures;  // For Nerds: the effects' textures, found again on every reload
		std::string _nerd_texture;              // the selected one ("effect/name")
		bool _nerd_fullscreen = false;
	};
}

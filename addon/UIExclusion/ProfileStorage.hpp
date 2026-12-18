// CRCGI Compute Offload: per-game shader exclusion profiles, plain .ini files meant to be shared.
//
//   CRCGI_UI_Profiles\<executable>_CRCGI_UI.ini (next to the add-on), loaded when the game starts:
//   [Metadata]               Game, Executable, AddonVersion, Created, Updated
//   [ExcludedPixelShaders]   <16 hex digits> = label
//   [ExcludedVertexShaders]  <16 hex digits> = label
//   [TranslucentPixelShaders]<16 hex digits> = label (translucent layers: the lighting is taken from the picture before them)
//   [Settings]               BlockUIEmission = 0|1, FrameGenerationGuard = 0|1
//
// and optimization presets, also plain .ini files (the Optimization Helper's switches, to compare or share setups):
//   CRCGI_Optimization_Presets\<name>.ini (next to the add-on), written by Export and read by Import:
//   [Metadata]               Game, AddonVersion, Created
//   [Runtime]                GICheckerboarding, GroupPasses = 0|1
//   [Compiled]               CRCGI_<NAME> = <integer> (preprocessor definitions of the effect)
#pragma once

#include "../Core/AddonTypes.hpp"

#include <filesystem>
#include <map>
#include <string>

namespace crcgi
{
	struct ExclusionSet
	{
		std::map<uint64_t, std::string> pixel;    // shader hash -> label
		std::map<uint64_t, std::string> vertex;
		std::map<uint64_t, std::string> fog;      // translucent capture records from shared or legacy profiles
		bool empty() const { return pixel.empty() && vertex.empty() && fog.empty(); }
	};

	struct UIProfile
	{
		std::string game, executable, addon_version, created, updated;
		ExclusionSet set;
		bool block_ui_emission = true;
		bool frame_generation_guard = true;
	};

	// <add-on folder>\CRCGI_UI_Profiles\<executable without extension>_CRCGI_UI.ini
	std::filesystem::path profile_path(const std::filesystem::path &addon_dir, const std::string &executable);

	// Reads a profile. Unknown sections and keys are ignored (newer versions may add some); a malformed hash is an error.
	bool load_profile(const std::filesystem::path &path, UIProfile &out, std::string &error);

	// Writes a profile (Updated is set to now, Created kept or set). The file is replaced atomically.
	bool save_profile(const std::filesystem::path &path, UIProfile profile, std::string &error);

	// Adds 'from''s exclusions to 'into'. Labels already in 'into' win; empty ones are filled. Returns how many shaders were added.
	size_t merge_profile(UIProfile &into, const UIProfile &from);

	// Local time as "YYYY-MM-DD HH:MM:SS".
	std::string now_text();

	// A path typed or pasted by the user: surrounding spaces and quotes (Windows' "Copy as path") removed.
	std::string clean_path_text(std::string_view text);

	struct OptimizationPreset
	{
		std::string game, addon_version, created;
		uint32_t runtime_present = 0;                 // keys present when importing a partial preset
		uint32_t runtime = 0;                         // kGICheckerboarding | kGroupPasses
		std::map<std::string, std::string> compiled;  // CRCGI_* definition -> integer value
	};

	// <add-on folder>\CRCGI_Optimization_Presets\<game>_<date>.ini
	std::filesystem::path optimization_preset_path(const std::filesystem::path &addon_dir, const std::string &game);

	// Reads a preset. Only CRCGI_ names with integer values are taken from [Compiled] (a shared file sets nothing else); anything
	// else there is an error, as is a preset without any switch.
	bool load_optimization_preset(const std::filesystem::path &path, OptimizationPreset &out, std::string &error);

	// Writes a preset (Created and AddonVersion are set). The file is replaced atomically.
	bool save_optimization_preset(const std::filesystem::path &path, OptimizationPreset preset, std::string &error);
}

// CRCGI add-ons: the two kinds of .ini files the add-ons save and load, each in its own folder next to the add-on. The folders work like
// ReShade's preset folder: what is saved goes there, what lies there can be picked in the overlay, and sharing is copying a file.
//
//   CRCGI_UI_Profiles\<executable>_CRCGI_UI.ini, shader exclusion profiles (the game's own one is loaded when the game starts):
//   ; CRCGI__SHADER_EXCLUDE_File
//   [ExcludedPixelShaders]   <16 hex digits> = label
//   [ExcludedVertexShaders]  <16 hex digits> = label
//   [TranslucentPixelShaders]<16 hex digits> = label (translucent layers: the lighting is taken from the picture before them)
//   [Settings]               BlockUIEmission = 0|1, FrameGenerationGuard = 0|1
//
//   CRCGI_Optimization_Presets\<executable>_CRCGI_PERF.ini, optimization presets (the Optimization Helper's switches and quality settings):
//   ; CRCGI_PERF_File
//   [Runtime]                GICheckerboarding = 0|1
//   [Compiled]               CRCGI_<NAME> = <integer> (preprocessor definitions of the effect)
//   [Quality]                <setting> = <number> (the settings the Quality Presets change)
//
// The first line is a comment for people. What a file is follows from the lines it holds alone: a file without any of a kind's lines
// is not one of that kind and is not listed. Nothing about the PC, the GPU, the game or the time is written; the [Metadata] of files
// from older versions is skipped.
#pragma once

#include "../Core/AddonTypes.hpp"

#include <filesystem>
#include <map>
#include <string>
#include <vector>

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
		ExclusionSet set;
		bool block_ui_emission = true;
		bool frame_generation_guard = true;
	};

	// The two folders next to the add-on.
	std::filesystem::path profile_folder(const std::filesystem::path &addon_dir);
	std::filesystem::path optimization_preset_folder(const std::filesystem::path &addon_dir);

	// The file a game's settings go to by default: <folder>\<executable without extension>_CRCGI_UI.ini and ..._CRCGI_PERF.ini
	std::filesystem::path profile_path(const std::filesystem::path &addon_dir, const std::string &executable);
	std::filesystem::path optimization_preset_path(const std::filesystem::path &addon_dir, const std::string &executable);

	// What the user typed or picked: a name is a file of 'folder' (.ini is added), a full path is taken as it is. Empty: no usable name.
	std::filesystem::path preset_file(const std::filesystem::path &folder, std::string_view typed);

	// The .ini files of a folder that hold lines of that kind, by name. The folder is made when it does not exist.
	std::vector<std::filesystem::path> list_profiles(const std::filesystem::path &folder);
	std::vector<std::filesystem::path> list_optimization_presets(const std::filesystem::path &folder);

	// Reads a profile. Unknown sections and keys are ignored (newer versions may add some); a malformed hash is an error.
	bool load_profile(const std::filesystem::path &path, UIProfile &out, std::string &error);

	// Writes a profile. The file is replaced atomically.
	bool save_profile(const std::filesystem::path &path, const UIProfile &profile, std::string &error);

	// Adds 'from''s exclusions to 'into'. Labels already in 'into' win; empty ones are filled. Returns how many shaders were added.
	size_t merge_profile(UIProfile &into, const UIProfile &from);

	// A path typed or pasted by the user: surrounding spaces and quotes (Windows' "Copy as path") removed.
	std::string clean_path_text(std::string_view text);

	struct OptimizationPreset
	{
		uint32_t runtime_present = 0;                 // keys present when loading a partial preset
		uint32_t runtime = 0;                         // kGICheckerboarding
		std::map<std::string, std::string> compiled;  // CRCGI_* definition -> integer value
		std::map<std::string, float> quality;         // setting -> value
	};

	// Reads a preset. Only CRCGI_ names with integer values are taken from [Compiled] (a shared file sets nothing else); anything
	// else there is an error, as is a preset without any switch.
	bool load_optimization_preset(const std::filesystem::path &path, OptimizationPreset &out, std::string &error);

	// Writes a preset. The file is replaced atomically.
	bool save_optimization_preset(const std::filesystem::path &path, const OptimizationPreset &preset, std::string &error);
}

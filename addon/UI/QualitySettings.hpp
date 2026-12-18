// CRCGI add-ons: Quality Presets and Quality Scalers (Optimization Helper) and User Control Level (For Nerds), shared by both add-ons.
//
// A quality preset (tier) sets the effect's divisors (preprocessor definitions), the settings that cost the most (uniforms) and, in the
// compute add-on, GI Checkerboarding (a runtime switch). The uniforms are
// written through ReShade and the preset is saved before the reload, so ReShade's sliders and the preset file always show the values
// the tier set. The User Control Level only chooses which settings ReShade shows (CRCGI_ADVANCED_SETTINGS / CRCGI_EXPERT_MODE); the
// compute add-on leaves both out of its kernel cache key, so switching it loads every kernel from the cache.
#pragma once

#include <imgui.h>
#include <reshade.hpp>

#include <functional>
#include <string>
#include <utility>
#include <vector>

namespace crcgi
{
	// An effect the panels act on, and the prefix of its preprocessor definitions (CRCGI_ or CTAO_).
	struct EffectTarget
	{
		const char *file;
		const char *prefix;
		bool has_secondary;                // the GI's definitions (CRCGI_SECONDARY_DIVISOR, the cascades, the canvas; CTAO has none)
		bool has_expert;                   // CRCGI_EXPERT_MODE (CTAO has the advanced level only)
	};

	struct QualityTier
	{
		const char *name;
		const char *hint;
		int resolution, contact, secondary;            // divisors
		bool gi_checkerboard;                          // the compute add-on's GI Checkerboarding runtime switch
		std::vector<std::pair<const char *, float>> settings;   // uniforms (int uniforms are set to the rounded value)
	};

	// Sets the compute add-on's GI Checkerboarding switch (empty in the pixel add-on, which has no runtime switches).
	using GICheckerboardSetter = std::function<void(bool)>;

	const std::vector<QualityTier> &quality_tiers();

	// The definitions a tier compiles with, for one effect (for the compute add-on's background precompile).
	std::vector<std::pair<std::string, std::string>> tier_definitions(const QualityTier &tier, const EffectTarget &target);

	// Applies a tier to the effects: write uniforms and definitions, save once, then reload the effects.
	void apply_quality_tier(reshade::api::effect_runtime *runtime, const QualityTier &tier, const std::vector<EffectTarget> &targets,
		const GICheckerboardSetter &set_gi_checkerboard = {});

	// The tier the effect's definitions and settings match now (-1: none, the user's own mix).
	int current_quality_tier(reshade::api::effect_runtime *runtime, const EffectTarget &target);

	// The Quality Presets panel (collapsed until opened): the preset that is active now, a list to pick one and Apply, then the
	// Quality Scalers (the effect's resolution and quality definitions one by one). 'precompile_state' is shown under it when not empty.
	void quality_settings_panel(reshade::api::effect_runtime *runtime, const std::vector<EffectTarget> &targets, const std::string &precompile_state,
		const GICheckerboardSetter &set_gi_checkerboard = {}, int gi_checkerboard = -1);

	std::vector<std::pair<std::string, std::string>> current_scalers(reshade::api::effect_runtime *runtime, const EffectTarget &target);

	// The User Control Level selector: sets the definitions and reloads the effects.
	void control_level_panel(reshade::api::effect_runtime *runtime, const std::vector<EffectTarget> &targets);
}

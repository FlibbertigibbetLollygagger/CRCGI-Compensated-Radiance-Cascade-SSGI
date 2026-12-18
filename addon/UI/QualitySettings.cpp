// CRCGI add-ons: Quality Presets and User Control Level (see QualitySettings.hpp).
#include "QualitySettings.hpp"
#include "../Core/EffectDefinitions.hpp"
#include "Widgets.hpp"

#include <imgui.h>

#include <cstdlib>
#include <cmath>
#include <cstdio>

using namespace reshade::api;

namespace crcgi
{
	const std::vector<QualityTier> &quality_tiers()
	{
		// CRCGI_BASE_TILE and CRCGI_CASCADES stay at their defaults (2 and 5) in every tier: the memory stays bounded. Every tier sets
		// every setting any tier changes, so applying one after another never keeps a value of the one before.
		static const std::vector<QualityTier> tiers = {
			{ "Handheld / Steam Deck",
			  "Quarter-resolution GI and Occlusion, one ray per cell, a light occlusion bitmask (4 contact "
			  "steps, 3 broad steps), GI Checkerboarding on.",
			  4, 4, 2, true,
			  { { "RaysPerCell", 1.0f }, { "StepsNear", 4.0f }, { "StepsFar", 6.0f }, { "DenoiseIterations", 3.0f },
			    { "BitmaskSlices", 2.0f }, { "BitmaskSteps", 4.0f }, { "BroadSteps", 3.0f }, { "AdaptiveRays", 2.0f }, { "TemporalFrames", 16.0f },
			    { "OcclusionTemporalFrames", 16.0f } } },
			{ "Visual to Performance",
			  "Default budget with the default resolutions, ray budget and denoise, a 2-step contact "
			  "bitmask with a 6-step broad stage, GI Checkerboarding on.",
			  4, 2, 2, true,
			  { { "RaysPerCell", 2.0f }, { "StepsNear", 6.0f }, { "StepsFar", 10.0f }, { "DenoiseIterations", 5.0f },
			    { "BitmaskSlices", 2.0f }, { "BitmaskSteps", 2.0f }, { "BroadSteps", 6.0f }, { "AdaptiveRays", 2.0f }, { "TemporalFrames", 16.0f },
			    { "OcclusionTemporalFrames", 16.0f } } },
			{ "High End",
			  "Much heavier, for high-end GPUs: half-resolution GI, full-resolution Occlusion and multibounce map, more rays and steps, every "
			  "far probe traced every frame (GI Checkerboarding off).",
			  2, 1, 1, false,
			  { { "RaysPerCell", 3.0f }, { "StepsNear", 8.0f }, { "StepsFar", 10.0f }, { "DenoiseIterations", 5.0f },
			    { "BitmaskSlices", 3.0f }, { "BitmaskSteps", 12.0f }, { "BroadSteps", 6.0f }, { "AdaptiveRays", 2.0f }, { "TemporalFrames", 16.0f },
			    { "OcclusionTemporalFrames", 16.0f } } },
			{ "Screenshot / Monster",
			  "Everything at full resolution and the most rays and steps, GI Checkerboarding off: for screenshots, not for playing.",
			  1, 1, 1, false,
			  { { "RaysPerCell", 4.0f }, { "StepsNear", 12.0f }, { "StepsFar", 12.0f }, { "DenoiseIterations", 5.0f },
			    { "BitmaskSlices", 4.0f }, { "BitmaskSteps", 16.0f }, { "BroadSteps", 8.0f }, { "AdaptiveRays", 2.0f }, { "TemporalFrames", 16.0f },
			    { "OcclusionTemporalFrames", 16.0f } } },
		};
		return tiers;
	}

	// The preset the Quality Presets list starts on when no preset matches the effect: Visual to Performance.
	constexpr int kDefaultTier = 1;

	std::vector<std::pair<std::string, std::string>> tier_definitions(const QualityTier &tier, const EffectTarget &target)
	{
		const std::string p = target.prefix;
		std::vector<std::pair<std::string, std::string>> d = {
			{ p + "RESOLUTION_DIVISOR", std::to_string(tier.resolution) },
			{ p + "OCCLUSION_DIVISOR", std::to_string(tier.contact) },
			{ p + "OCCLUSION_BLUR_STEP", "2" },
		};
		if (target.has_secondary)
			d.emplace_back(p + "SECONDARY_DIVISOR", std::to_string(tier.secondary));
		return d;
	}

	namespace
	{
		bool is_int_uniform(effect_runtime *runtime, effect_uniform_variable v)
		{
			format base = format::unknown;
			runtime->get_uniform_variable_type(v, &base);
			return base == format::r32_sint || base == format::r32_uint;
		}

		int definition_or(effect_runtime *runtime, const char *effect, const std::string &name, int fallback)
		{
			std::string value;
			return effective_definition(runtime, effect, name.c_str(), value) ? std::atoi(value.c_str()) : fallback;
		}
	}

	void apply_quality_tier(effect_runtime *runtime, const QualityTier &tier, const std::vector<EffectTarget> &targets,
		const GICheckerboardSetter &set_gi_checkerboard)
	{
		if (set_gi_checkerboard)
			set_gi_checkerboard(tier.gi_checkerboard);
		for (const EffectTarget &t : targets)
		{
			for (const auto &[name, value] : tier.settings)
			{
				const effect_uniform_variable v = runtime->find_uniform_variable(t.file, name);
				if (v.handle == 0)
					continue;                                  // a setting this effect does not have (CTAO has no GI)
				if (is_int_uniform(runtime, v))
					runtime->set_uniform_value_int(v, static_cast<int32_t>(std::lround(value)));
				else
					runtime->set_uniform_value_float(v, value);
			}
		}
		for (const EffectTarget &t : targets)
			for (const auto &[name, value] : tier_definitions(tier, t))
				runtime->set_preprocessor_definition_for_effect(t.file, name.c_str(), value.c_str());
		runtime->save_current_preset();
		for (const EffectTarget &t : targets)
			runtime->reload_effect_next_frame(t.file);
	}

	int current_quality_tier(effect_runtime *runtime, const EffectTarget &target)
	{
		const std::string p = target.prefix;
		const int res = definition_or(runtime, target.file, p + "RESOLUTION_DIVISOR", 4);
		const int contact = definition_or(runtime, target.file, p + "OCCLUSION_DIVISOR", 2);
		if (definition_or(runtime, target.file, p + "OCCLUSION_BLUR_STEP", 2) != 2)
			return -1;
		const int secondary = target.has_secondary ? definition_or(runtime, target.file, p + "SECONDARY_DIVISOR", 2) : -1;
		const std::vector<QualityTier> &tiers = quality_tiers();
		for (size_t i = 0; i < tiers.size(); ++i)
		{
			const QualityTier &tier = tiers[i];
			if (tier.resolution != res || tier.contact != contact || (target.has_secondary && tier.secondary != secondary))
				continue;
			bool same = true;
			for (const auto &[name, value] : tier.settings)
			{
				const effect_uniform_variable v = runtime->find_uniform_variable(target.file, name);
				if (v.handle == 0)
					continue;
				float current = 0.0f;
				if (is_int_uniform(runtime, v))
				{
					int32_t iv = 0;
					runtime->get_uniform_value_int(v, &iv, 1);
					current = static_cast<float>(iv);
				}
				else
					runtime->get_uniform_value_float(v, &current, 1);
				same = same && std::fabs(current - value) < 1.0e-3f;
			}
			if (same)
				return static_cast<int>(i);
		}
		return -1;
	}

	namespace
	{
		// One quality scaler: a preprocessor definition (without its prefix), the values it takes and what each one means.
		struct QualityScaler
		{
			const char *name;
			const char *label;
			const char *what;
			bool gi_only;                                  // CRCGI only (CTAO has no GI)
			int default_value;
			std::vector<std::pair<int, const char *>> values;
		};

		const std::vector<QualityScaler> &quality_scalers()
		{
			static const std::vector<QualityScaler> scalers = {
				{ "RESOLUTION_DIVISOR", "Effect resolution",
				  "The resolution the GI is traced, accumulated and denoised at (CTAO: its geometry), of the screen on "
				  "each axis. Each step up costs about 4 times as much GPU time and memory; the result is sharper and holds smaller "
				  "details. The upsample brings it to full resolution in every case.",
				  false, 4, { { 1, "Full" }, { 2, "Half" }, { 4, "Quarter (default)" } } },
				{ "OCCLUSION_DIVISOR", "Occlusion resolution",
				  "The resolution of the Occlusion's bitmask and filter, of the screen on each axis (Follow = the effect resolution). "
				  "Full is about 4 times the cost of half; the result is resolved per pixel on depth in every case, so lower mainly "
				  "softens the smallest contact occlusion.",
				  false, 2, { { 0, "Follow effect" }, { 1, "Full" }, { 2, "Half (default)" }, { 4, "Quarter" } } },
				{ "SECONDARY_DIVISOR", "Multibounce map resolution",
				  "The map the second bounce reads its light from, of the effect resolution. Exact reads the light per hit instead (most "
				  "accurate, the most expensive). Lower = cheaper, softer second bounce.",
				  true, 2, { { 0, "Exact (no map)" }, { 1, "Full" }, { 2, "Half (default)" }, { 4, "Quarter" } } },
				{ "OCCLUSION_BLUR_STEP", "Occlusion blur step",
				  "Screen pixels between the Occlusion blur's taps (at least one contact texel). Larger = wider, smoother blur at the same "
				  "cost; too large leaves a faint grid in soft shadows.",
				  false, 2, { { 1, "1" }, { 2, "2 (default)" }, { 3, "3" }, { 4, "4" } } },
				{ "CASCADES", "Cascades",
				  "How many radiance cascades: each one more doubles the GI's reach (light from farther away) for about a fifth more "
				  "cascade time and memory.",
				  true, 5, { { 4, "4" }, { 5, "5 (default)" }, { 6, "6" } } },
				{ "BASE_TILE", "Directions per probe",
				  "Directions per probe axis of the nearest cascade (the others scale with it). 4 = four times the directions: finer "
				  "near light and shadow from the GI, about 4 times the cascade cost and memory.",
				  true, 2, { { 2, "2 x 2 (default)" }, { 4, "4 x 4" } } },
				{ "CANVAS_MARGIN", "Off-screen canvas margin",
				  "How far past each screen edge the world-space canvas remembers light and shadow, in percent of the screen. Wider keeps "
				  "light that left the screen for longer while the camera turns; the canvas textures grow with it (50 % = twice the "
				  "screen on each axis at the effect resolution). 0 removes the canvas.",
				  true, 50, { { 0, "Off" }, { 25, "25 %" }, { 50, "50 % (default)" } } },
			};
			return scalers;
		}

		void quality_scalers_panel(effect_runtime *runtime, const std::vector<EffectTarget> &targets)
		{
			ImGui::TextDisabled("Quality scalers (each one reloads the effect; compiled kernels are cached)");
			for (const QualityScaler &q : quality_scalers())
			{
				const EffectTarget *first = nullptr;
				for (const EffectTarget &t : targets)
					if (!q.gi_only || t.has_secondary)
					{
						first = &t;
						break;
					}
				if (first == nullptr)
					continue;
				const int current = definition_or(runtime, first->file, std::string(first->prefix) + q.name, q.default_value);
				const char *shown = "(custom)";
				for (const auto &[v, text] : q.values)
					if (v == current)
						shown = text;
				ImGui::PushID(q.name);
				ImGui::SetNextItemWidth(ImGui::GetFontSize() * 11.0f);
				if (ImGui::BeginCombo(q.label, shown))
				{
					for (const auto &[v, text] : q.values)
						if (ImGui::Selectable(text, v == current) && v != current)
						{
							for (const EffectTarget &t : targets)
							{
								if (q.gi_only && !t.has_secondary)
									continue;
								runtime->set_preprocessor_definition_for_effect(t.file, (std::string(t.prefix) + q.name).c_str(), std::to_string(v).c_str());
								runtime->save_current_preset();
								runtime->reload_effect_next_frame(t.file);
							}
						}
					ImGui::EndCombo();
				}
				help(q.what);
				ImGui::PopID();
			}
		}
	}

	std::vector<std::pair<std::string, std::string>> current_scalers(effect_runtime *runtime, const EffectTarget &target)
	{
		std::vector<std::pair<std::string, std::string>> result;
		for (const auto &q : quality_scalers())
			if (!q.gi_only || target.has_secondary)
			{
				const std::string key = std::string(target.prefix) + q.name;
				result.emplace_back(key, std::to_string(definition_or(runtime, target.file, key, q.default_value)));
			}
		return result;
	}

	void quality_settings_panel(effect_runtime *runtime, const std::vector<EffectTarget> &targets, const std::string &precompile_state,
		const GICheckerboardSetter &set_gi_checkerboard, int gi_checkerboard)
	{
		if (targets.empty() || !ImGui::CollapsingHeader("Quality Presets"))
			return;
		int active = current_quality_tier(runtime, targets.front());
		for (size_t i = 1; i < targets.size(); ++i)
			if (active != current_quality_tier(runtime, targets[i]))
				active = -1;
		const std::vector<QualityTier> &tiers = quality_tiers();
		if (active >= 0 && gi_checkerboard >= 0 && tiers[active].gi_checkerboard != (gi_checkerboard != 0))
			active = -1;
		static int selected = -1;                          // the list's choice; starts on the active preset, else Visual to Performance
		if (selected < 0 || selected >= static_cast<int>(tiers.size()))
			selected = active >= 0 ? active : kDefaultTier;
		ImGui::Text("Active: %s", active >= 0 ? tiers[active].name : "your own settings (no preset matches all of them)");
		help("A preset sets the effect's resolutions and its most expensive settings at once (and, in the compute add-on, GI "
		     "Checkerboarding). ReShade's sliders and the preset take the values right away; "
		     "change any of them afterwards as usual. The three numbers: the GI, Occlusion and multibounce divisors (1 = full resolution, "
		     "2 = half, 4 = quarter). A preset with other divisors reloads the effect; kernels and effects already compiled for those "
		     "divisors are taken from the cache.");
		ImGui::SetNextItemWidth(ImGui::GetFontSize() * 14.0f);
		if (ImGui::BeginCombo("##quality_preset", tiers[selected].name))
		{
			for (size_t i = 0; i < tiers.size(); ++i)
			{
				char label[128];
				std::snprintf(label, sizeof(label), "%s  (%d / %d / %d)", tiers[i].name, tiers[i].resolution, tiers[i].contact, tiers[i].secondary);
				if (ImGui::Selectable(label, selected == static_cast<int>(i)))
					selected = static_cast<int>(i);
				if (ImGui::IsItemHovered() && ImGui::BeginTooltip())
				{
					ImGui::PushTextWrapPos(ImGui::GetFontSize() * 34.0f);
					ImGui::TextUnformatted(tiers[i].hint);
					ImGui::PopTextWrapPos();
					ImGui::EndTooltip();
				}
			}
			ImGui::EndCombo();
		}
		ImGui::SameLine();
		if (ImGui::Button("Apply"))
			apply_quality_tier(runtime, tiers[selected], targets, set_gi_checkerboard);
		help(tiers[selected].hint);
		if (!precompile_state.empty())
			ImGui::TextDisabled("%s", precompile_state.c_str());
		ImGui::Separator();
		quality_scalers_panel(runtime, targets);
	}

	void control_level_panel(effect_runtime *runtime, const std::vector<EffectTarget> &targets)
	{
		if (targets.empty())
			return;
		const EffectTarget &first = targets.front();
		const std::string p = first.prefix;
		int level = 0;
		if (first.has_expert && definition_or(runtime, first.file, p + "EXPERT_MODE", 0) != 0)
			level = 2;
		else if (definition_or(runtime, first.file, p + "ADVANCED_SETTINGS", 0) != 0)
			level = 1;
		ImGui::TextUnformatted("User Control Level");
		int chosen = level;
		ImGui::RadioButton("Basic", &chosen, 0);
		ImGui::SameLine();
		ImGui::RadioButton("Advanced", &chosen, 1);
		if (first.has_expert)
		{
			ImGui::SameLine();
			ImGui::RadioButton("Expert", &chosen, 2);
		}
		switch (chosen)
		{
		case 0: ImGui::TextDisabled("The everyday settings: brightness, colour, shadow strength and the main ranges."); break;
		case 1: ImGui::TextDisabled("Adds the settings that tune each module: denoise, light pickup, sky, canvas and how rays and shadows are traced."); break;
		default: ImGui::TextDisabled("Shows everything, also the calibration of the pipeline itself: for debugging and development."); break;
		}
		if (chosen == level)
			return;
		for (const EffectTarget &t : targets)
		{
			const std::string tp = t.prefix;
			runtime->set_preprocessor_definition_for_effect(t.file, (tp + "ADVANCED_SETTINGS").c_str(), chosen >= 1 ? "1" : "0");
			if (t.has_expert)
				runtime->set_preprocessor_definition_for_effect(t.file, (tp + "EXPERT_MODE").c_str(), chosen >= 2 ? "1" : "0");
			runtime->save_current_preset();
			runtime->reload_effect_next_frame(t.file);
		}
	}
}

// CRCGI v5.0 Pixel add-on: the entry points and ReShade events of the optional add-on for the pixel-shader effects
// (CRCGI_Pixel.fx and CTAO.fx). It needs no compute support, so it runs wherever ReShade does, DXVK, Wine and Proton included:
//   UIExclusion/ShaderTracker  shader hashes and the frame order of the game's draws; renders the effects right before the first UI draw
//   Pixel/PixelOverlay         the overlay
//   Core/DepthPolarity         the depth buffer orientation check
//   Core/DepthSetup            Automatic Depth Setup
#include "../Core/Paths.hpp"
#include "PixelOverlay.hpp"

#include <imgui.h>
#include <reshade.hpp>
#include <state_tracking.hpp>

#include <windows.h>

#include <memory>

using namespace reshade::api;

extern "C" __declspec(dllexport) const char *NAME = "CRCGI v5.0 Pixel";
extern "C" __declspec(dllexport) const char *DESCRIPTION =
	"Optional tools for the CRCGI v5.0 pixel-shader effects and CTAO: shader exclusion, Quality Presets and the For Nerds texture view. "
	"The effects work without it.";

namespace
{
	struct Addon
	{
		crcgi::ShaderTracker tracker;
		crcgi::PixelOverlay ui{ tracker };
		effect_runtime *runtime = nullptr;     // the main runtime (the last one made)
	};
	std::unique_ptr<Addon> g;

	// Right before the first excluded UI draw of the frame: the effects render into that draw's target (ReShade then skips its own run
	// at present), and the game's state is bound again for the draw.
	void before_ui(void *, command_list *cmd, resource_view target)
	{
		effect_runtime *runtime = g->runtime;
		if (runtime == nullptr || cmd->get_device() != runtime->get_device())
			return;
		runtime->render_effects(cmd, target, target);
		if (const state_tracking *state = cmd->get_private_data<state_tracking>())
			state->apply(cmd);
	}

	void on_init_device(device *d) { g->tracker.on_init_device(d); }
	void on_destroy_device(device *d) { g->ui.polarity().on_destroy_device(d); g->ui.depth_setup().on_destroy_device(d); g->tracker.on_destroy_device(d); }
	void on_init_command_list(command_list *c) { g->tracker.on_init_command_list(c); }
	void on_destroy_command_list(command_list *c) { g->tracker.on_destroy_command_list(c); }
	void on_init_pipeline(device *d, pipeline_layout, uint32_t count, const pipeline_subobject *subs, pipeline p) { g->tracker.on_init_pipeline(d, count, subs, p); }
	void on_destroy_pipeline(device *d, pipeline p) { g->tracker.on_destroy_pipeline(d, p); }
	void on_bind_pipeline(command_list *c, pipeline_stage s, pipeline p) { g->tracker.on_bind_pipeline(c, s, p); }
	void on_bind_render_targets(command_list *c, uint32_t count, const resource_view *rtvs, resource_view dsv) { g->tracker.on_bind_render_targets(c, count, rtvs, dsv); }
	bool on_begin_render_pass(command_list *c, uint32_t count, const render_pass_render_target_desc *rts, const render_pass_depth_stencil_desc *ds, render_pass_flags)
	{
		g->tracker.on_begin_render_pass(c, count, rts, ds);
		return false;
	}
	bool on_end_render_pass(command_list *c) { g->tracker.on_end_render_pass(c); return false; }
	bool on_draw(command_list *c, uint32_t vertices, uint32_t instances, uint32_t, uint32_t) { return g->tracker.on_draw(c, vertices, instances); }
	bool on_draw_indexed(command_list *c, uint32_t indices, uint32_t instances, uint32_t, int32_t, uint32_t) { return g->tracker.on_draw(c, indices, instances); }
	bool on_draw_indirect(command_list *c, indirect_command type, resource, uint64_t, uint32_t count, uint32_t)
	{
		if (type == indirect_command::dispatch || type == indirect_command::dispatch_mesh || type == indirect_command::dispatch_rays)
			return false;
		return g->tracker.on_draw(c, UINT32_MAX, count);
	}

	void on_init_runtime(effect_runtime *r)
	{
		g->runtime = r;
		uint32_t w = 0, h = 0;
		r->get_screenshot_width_and_height(&w, &h);
		g->tracker.on_resize(w, h);
	}
	void on_destroy_runtime(effect_runtime *r)
	{
		if (g->runtime == r)
			g->runtime = nullptr;
	}
	void on_finish_effects(effect_runtime *r, command_list *c, resource_view, resource_view)
	{
		if (r == g->runtime)
		{
			g->ui.polarity().on_finish_effects(r, c, crcgi::kPixelEffectFile, "CRCGIV50_Lum");
			resource_view depth = {}, depth_srgb = {};
			if (const effect_texture_variable v = r->find_texture_variable(crcgi::kPixelEffectFile, crcgi::kDepthTexture); v.handle != 0)
				r->get_texture_binding(v, &depth, &depth_srgb);
			g->ui.depth_setup().on_finish_effects(r, c, depth);
		}
	}
	void on_reloaded_effects(effect_runtime *) { g->ui.polarity().reset(); }
	void on_reshade_present(effect_runtime *r)
	{
		if (r != g->runtime)
			return;
		uint32_t w = 0, h = 0;
		r->get_screenshot_width_and_height(&w, &h);
		g->tracker.on_resize(w, h);                 // a no-op while the size stays
		g->tracker.end_effects_frame();
	}
	void on_overlay(effect_runtime *r) { g->ui.draw(r); }
	void on_overlay_always(effect_runtime *r) { g->ui.draw_always(r); }

	void unregister_events()
	{
		reshade::unregister_overlay(crcgi::kPixelOverlayTitle, on_overlay);
		reshade::unregister_event<reshade::addon_event::reshade_overlay>(on_overlay_always);
		reshade::unregister_event<reshade::addon_event::reshade_present>(on_reshade_present);
		reshade::unregister_event<reshade::addon_event::reshade_finish_effects>(on_finish_effects);
		reshade::unregister_event<reshade::addon_event::reshade_reloaded_effects>(on_reloaded_effects);
		reshade::unregister_event<reshade::addon_event::destroy_effect_runtime>(on_destroy_runtime);
		reshade::unregister_event<reshade::addon_event::init_effect_runtime>(on_init_runtime);
		reshade::unregister_event<reshade::addon_event::draw_or_dispatch_indirect>(on_draw_indirect);
		reshade::unregister_event<reshade::addon_event::draw_indexed>(on_draw_indexed);
		reshade::unregister_event<reshade::addon_event::draw>(on_draw);
		reshade::unregister_event<reshade::addon_event::end_render_pass>(on_end_render_pass);
		reshade::unregister_event<reshade::addon_event::begin_render_pass>(on_begin_render_pass);
		reshade::unregister_event<reshade::addon_event::bind_render_targets_and_depth_stencil>(on_bind_render_targets);
		reshade::unregister_event<reshade::addon_event::bind_pipeline>(on_bind_pipeline);
		reshade::unregister_event<reshade::addon_event::destroy_pipeline>(on_destroy_pipeline);
		reshade::unregister_event<reshade::addon_event::init_pipeline>(on_init_pipeline);
		reshade::unregister_event<reshade::addon_event::destroy_command_list>(on_destroy_command_list);
		reshade::unregister_event<reshade::addon_event::init_command_list>(on_init_command_list);
		reshade::unregister_event<reshade::addon_event::destroy_device>(on_destroy_device);
		reshade::unregister_event<reshade::addon_event::init_device>(on_init_device);
		state_tracking::unregister_events();
	}
}

extern "C" __declspec(dllexport) bool AddonInit(HMODULE addon_module, HMODULE reshade_module)
{
	if (!reshade::register_addon(addon_module, reshade_module))
		return false;
	g = std::make_unique<Addon>();
	const std::filesystem::path addon_dir = crcgi::module_path(addon_module).parent_path();
	g->ui.set_context(addon_dir, crcgi::utf8(crcgi::module_path(nullptr).filename()));
	g->tracker.set_before_ui_hook(before_ui, nullptr);

	// The state tracking first, so a command list's state is current when the draws below need it again.
	state_tracking::register_events();
	reshade::register_event<reshade::addon_event::init_device>(on_init_device);
	reshade::register_event<reshade::addon_event::destroy_device>(on_destroy_device);
	reshade::register_event<reshade::addon_event::init_command_list>(on_init_command_list);
	reshade::register_event<reshade::addon_event::destroy_command_list>(on_destroy_command_list);
	reshade::register_event<reshade::addon_event::init_pipeline>(on_init_pipeline);
	reshade::register_event<reshade::addon_event::destroy_pipeline>(on_destroy_pipeline);
	reshade::register_event<reshade::addon_event::bind_pipeline>(on_bind_pipeline);
	reshade::register_event<reshade::addon_event::bind_render_targets_and_depth_stencil>(on_bind_render_targets);
	reshade::register_event<reshade::addon_event::begin_render_pass>(on_begin_render_pass);
	reshade::register_event<reshade::addon_event::end_render_pass>(on_end_render_pass);
	reshade::register_event<reshade::addon_event::draw>(on_draw);
	reshade::register_event<reshade::addon_event::draw_indexed>(on_draw_indexed);
	reshade::register_event<reshade::addon_event::draw_or_dispatch_indirect>(on_draw_indirect);
	reshade::register_event<reshade::addon_event::init_effect_runtime>(on_init_runtime);
	reshade::register_event<reshade::addon_event::destroy_effect_runtime>(on_destroy_runtime);
	reshade::register_event<reshade::addon_event::reshade_finish_effects>(on_finish_effects);
	reshade::register_event<reshade::addon_event::reshade_reloaded_effects>(on_reloaded_effects);
	reshade::register_event<reshade::addon_event::reshade_present>(on_reshade_present);
	reshade::register_overlay(crcgi::kPixelOverlayTitle, on_overlay);
	reshade::register_event<reshade::addon_event::reshade_overlay>(on_overlay_always);
	reshade::log::message(reshade::log::level::info, (std::string("CRCGI Pixel add-on ") + crcgi::kAddonVersion + " loaded (" +
		(sizeof(void *) == 8 ? "64-bit" : "32-bit") + ")").c_str());
	return true;
}

extern "C" __declspec(dllexport) void AddonUninit(HMODULE addon_module, HMODULE reshade_module)
{
	unregister_events();
	g.reset();
	reshade::unregister_addon(addon_module, reshade_module);
}

BOOL APIENTRY DllMain(HMODULE, DWORD, LPVOID)
{
	return TRUE;
}

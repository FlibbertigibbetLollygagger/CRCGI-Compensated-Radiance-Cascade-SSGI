// CRCGI v3 Compute Offload: the add-on's entry points and its ReShade events. Everything else lives in the modules:
//   Compute/ComputeDevice      manifests -> kernels, textures and dispatches on the game's device
//   UIExclusion/ShaderTracker  shader hashes, the UI mask snapshot, frame generation detection
//   UI/OverlayUI               the overlay
#include "Compute/ComputeDevice.hpp"
#include "UI/OverlayUI.hpp"
#include "UIExclusion/ShaderTracker.hpp"

#include <windows.h>

#include <memory>

using namespace reshade::api;

extern "C" __declspec(dllexport) const char *NAME = "CRCGI v3 Compute Offload";
extern "C" __declspec(dllexport) const char *DESCRIPTION =
	"Runs CRCGI v3 (and any effect with a *.compute.ini manifest) as compute shaders on DirectX 11, DirectX 12, Vulkan and OpenGL 4.3+, "
	"keeps chosen UI shaders out of the effect, and measures its GPU time.";

namespace
{
	struct Addon
	{
		crcgi::ShaderTracker tracker;
		crcgi::ComputeDevice compute{ tracker };
		crcgi::OverlayUI ui{ compute, tracker };
	};
	std::unique_ptr<Addon> g;

	std::filesystem::path module_path(HMODULE module)
	{
		std::wstring buf(MAX_PATH, L'\0');
		for (int attempt = 0; attempt < 8; ++attempt)
		{
			const DWORD n = GetModuleFileNameW(module, buf.data(), static_cast<DWORD>(buf.size()));
			if (n == 0)
				return {};
			if (n < buf.size())
			{
				buf.resize(n);
				return std::filesystem::path(buf);
			}
			buf.resize(buf.size() * 2);
		}
		return {};
	}

	std::filesystem::path cache_folder()
	{
		wchar_t tmp[MAX_PATH + 1] = L"";
		const DWORD n = GetTempPathW(MAX_PATH + 1, tmp);
		if (n == 0 || n > MAX_PATH)
			return {};
		return std::filesystem::path(tmp) / L"CRCGI_ComputeCache";
	}

	// ---- device
	void on_init_device(device *d) { g->tracker.on_init_device(d); g->compute.on_init_device(d); }
	void on_destroy_device(device *d) { g->compute.on_destroy_device(d); g->tracker.on_destroy_device(d); }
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
	bool on_clear_depth(command_list *c, resource_view, const float *depth, const uint8_t *, uint32_t, const rect *)
	{
		if (depth != nullptr)
			g->tracker.on_clear_depth(c);
		return false;
	}
	bool on_draw(command_list *c, uint32_t vertices, uint32_t instances, uint32_t, uint32_t) { return g->tracker.on_draw(c, vertices, instances); }
	bool on_draw_indexed(command_list *c, uint32_t indices, uint32_t instances, uint32_t, int32_t, uint32_t) { return g->tracker.on_draw(c, indices, instances); }
	bool on_draw_indirect(command_list *c, indirect_command type, resource, uint64_t, uint32_t count, uint32_t)
	{
		if (type == indirect_command::dispatch || type == indirect_command::dispatch_mesh || type == indirect_command::dispatch_rays)
			return false;
		return g->tracker.on_draw(c, UINT32_MAX, count);
	}
	void on_present(command_queue *, swapchain *sc, const rect *, const rect *, uint32_t, const rect *)
	{
		g->compute.on_present(sc != nullptr ? sc->get_color_space() : color_space::unknown);
	}

	// ---- effect runtime
	void on_init_runtime(effect_runtime *r) { g->compute.on_init_runtime(r); }
	void on_destroy_runtime(effect_runtime *r) { g->compute.on_destroy_runtime(r); }
	void on_reloaded_effects(effect_runtime *r) { g->compute.on_reloaded_effects(r); }
	void on_begin_effects(effect_runtime *r, command_list *c, resource_view rtv, resource_view) { g->compute.on_begin_effects(r, c, rtv); }
	void on_render_technique(effect_runtime *r, effect_technique t, command_list *c, resource_view rtv, resource_view) { g->compute.on_render_technique(r, t, c, rtv); }
	void on_finish_effects(effect_runtime *r, command_list *c, resource_view, resource_view) { g->compute.on_finish_effects(r, c); }
	void on_reshade_present(effect_runtime *) { g->tracker.end_effects_frame(); }
	void on_overlay(effect_runtime *r) { g->ui.draw(r); }

	void unregister_events()
	{
		reshade::unregister_overlay(crcgi::kOverlayTitle, on_overlay);
		reshade::unregister_event<reshade::addon_event::reshade_present>(on_reshade_present);
		reshade::unregister_event<reshade::addon_event::reshade_finish_effects>(on_finish_effects);
		reshade::unregister_event<reshade::addon_event::reshade_render_technique>(on_render_technique);
		reshade::unregister_event<reshade::addon_event::reshade_begin_effects>(on_begin_effects);
		reshade::unregister_event<reshade::addon_event::reshade_reloaded_effects>(on_reloaded_effects);
		reshade::unregister_event<reshade::addon_event::destroy_effect_runtime>(on_destroy_runtime);
		reshade::unregister_event<reshade::addon_event::init_effect_runtime>(on_init_runtime);
		reshade::unregister_event<reshade::addon_event::present>(on_present);
		reshade::unregister_event<reshade::addon_event::draw_or_dispatch_indirect>(on_draw_indirect);
		reshade::unregister_event<reshade::addon_event::draw_indexed>(on_draw_indexed);
		reshade::unregister_event<reshade::addon_event::draw>(on_draw);
		reshade::unregister_event<reshade::addon_event::clear_depth_stencil_view>(on_clear_depth);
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
	}
}

extern "C" __declspec(dllexport) bool AddonInit(HMODULE addon_module, HMODULE reshade_module)
{
	if (!reshade::register_addon(addon_module, reshade_module))
		return false;
	g = std::make_unique<Addon>();
	const std::filesystem::path addon_dir = module_path(addon_module).parent_path();
	g->compute.set_paths(addon_dir, cache_folder());
	g->ui.set_context(addon_dir, crcgi::utf8(module_path(nullptr).filename()));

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
	reshade::register_event<reshade::addon_event::clear_depth_stencil_view>(on_clear_depth);
	reshade::register_event<reshade::addon_event::draw>(on_draw);
	reshade::register_event<reshade::addon_event::draw_indexed>(on_draw_indexed);
	reshade::register_event<reshade::addon_event::draw_or_dispatch_indirect>(on_draw_indirect);
	reshade::register_event<reshade::addon_event::present>(on_present);
	reshade::register_event<reshade::addon_event::init_effect_runtime>(on_init_runtime);
	reshade::register_event<reshade::addon_event::destroy_effect_runtime>(on_destroy_runtime);
	reshade::register_event<reshade::addon_event::reshade_reloaded_effects>(on_reloaded_effects);
	reshade::register_event<reshade::addon_event::reshade_begin_effects>(on_begin_effects);
	reshade::register_event<reshade::addon_event::reshade_render_technique>(on_render_technique);
	reshade::register_event<reshade::addon_event::reshade_finish_effects>(on_finish_effects);
	reshade::register_event<reshade::addon_event::reshade_present>(on_reshade_present);
	reshade::register_overlay(crcgi::kOverlayTitle, on_overlay);
	reshade::log::message(reshade::log::level::info, (std::string("CRCGI Compute Offload ") + crcgi::kAddonVersion + " loaded (" +
		(sizeof(void *) == 8 ? "64-bit" : "32-bit") + ", built against ReShade " CRCGI_RESHADE_REVISION ")").c_str());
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

// CRCGI Compute Offload: shader exclusion.
//
// Every vertex and pixel shader the game creates is identified by the FNV-1a 64-bit hash of its bytecode. Draws are attributed to the
// shaders bound when they are issued, on every API (DirectX 11 binds stages separately, DirectX 12 and Vulkan bind whole pipelines).
//
// The mask compares the render target immediately before and after each captured run of excluded draws.
// Copies are only recorded outside render passes.
//
// It also lists the game's pixel shaders for the user in the order they draw in the frame (the last first: UI is drawn last), blinks one
// shader on request (its draws skipped every other quarter second) and captures what that one shader draws (two copies of its target:
// right before its first draw and right before the next draw of another shader), and tells frames rendered by the game from generated
// ones (frame generation presents frames with no 3D work of the game in between).
#pragma once

#include "../Core/AddonTypes.hpp"
#include "ProfileStorage.hpp"

#include <imgui.h>
#include <reshade.hpp>

#include <array>
#include <atomic>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <shared_mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace crcgi
{
	struct ShaderCandidate
	{
		uint64_t ps = 0, vs = 0;
		uint64_t draws = 0;              // over the last analysis window
		uint32_t frames = 0;             // frames it was seen in
		uint32_t no_depth = 0, blended = 0, quads = 0, screen_target = 0;   // draws with each trait
		float position = 0.0f;           // where its last draw was in the last frame it drew in: 0 = first draw of the frame, 1 = last
		uint64_t frames_ago = 0;         // since that frame
		// internal, per frame
		uint64_t seen_frame = UINT64_MAX;
		uint64_t last_index = 0;
	};

	// What the hunted shader drew this frame (see ShaderTracker::hunt_capture).
	struct HuntCapture
	{
		uint64_t shader = 0;
		reshade::api::resource_view before = {}, after = {};   // after is null when nothing else drew on its target after it
		bool drawn = false;              // it drew onto a screen-sized target this frame (and was not blinked off)
		bool offscreen = false;          // it drew only onto targets of another size (not the screen)
		bool interleaved = false;        // it drew again after another shader: only its first run is captured
		bool in_render_pass = false;     // it drew inside a render pass, where nothing can be copied
	};

	inline constexpr size_t kMaxUICaptures = 4;
	// One captured run of excluded draws: the target right before it and right after it. A fog run's 'before' is the picture
	// without the fog.
	struct UICaptureRun
	{
		std::array<reshade::api::resource_view, 2> views = {};   // both empty: no run in this slot this frame
		reshade::api::resource before = {};                     // the texture of views[0] (shader resource state)
		reshade::api::format format = reshade::api::format::unknown;   // typeless
		bool fog = false;
	};
	using UICaptures = std::array<UICaptureRun, kMaxUICaptures>;

	class ShaderTracker
	{
	public:
		ShaderTracker();
		~ShaderTracker();

		// Device events.
		void on_init_device(reshade::api::device *device);
		void on_destroy_device(reshade::api::device *device);
		void on_init_command_list(reshade::api::command_list *cmd);
		void on_destroy_command_list(reshade::api::command_list *cmd);
		void on_init_pipeline(reshade::api::device *device, uint32_t count, const reshade::api::pipeline_subobject *subobjects, reshade::api::pipeline pipeline);
		void on_destroy_pipeline(reshade::api::device *device, reshade::api::pipeline pipeline);
		void on_bind_pipeline(reshade::api::command_list *cmd, reshade::api::pipeline_stage stages, reshade::api::pipeline pipeline);
		void on_bind_render_targets(reshade::api::command_list *cmd, uint32_t count, const reshade::api::resource_view *rtvs, reshade::api::resource_view dsv);
		void on_begin_render_pass(reshade::api::command_list *cmd, uint32_t count, const reshade::api::render_pass_render_target_desc *rts, const reshade::api::render_pass_depth_stencil_desc *ds);
		void on_end_render_pass(reshade::api::command_list *cmd);
		void on_clear_depth(reshade::api::command_list *cmd);
		bool on_draw(reshade::api::command_list *cmd, uint32_t vertices_per_instance, uint32_t instances);   // true: skip the draw (blink)

		// Frame (ComputeDevice).
		bool end_frame_and_was_generated();
		void on_resize(uint32_t width, uint32_t height);
		void finish_ui_capture(reshade::api::command_list *cmd, reshade::api::resource_view render_target);
		UICaptures ui_captures(uint32_t width, uint32_t height) const;
		HuntCapture hunt_capture(uint32_t width, uint32_t height);                    // this frame's, of the hunted shader
		void end_effects_frame();                                                   // at reshade_present
		bool excluding() const;                                                     // any UI shader excluded
		bool fog_selected() const { return _any_fog.load(); }

		// Pixel-shader add-on: no copies are made (nothing reads them); instead 'hook' runs right before the first draw of excluded UI
		// on the screen in each frame (outside a render pass), with that draw's render target, to render the effects there.
		using BeforeUIHook = void (*)(void *user, reshade::api::command_list *cmd, reshade::api::resource_view target);
		void set_before_ui_hook(BeforeUIHook hook, void *user) { _before_ui = hook; _before_ui_user = user; }
		bool before_ui_ran() const { return _before_ui_ran_last.load(); }   // in the last frame

		// Overlay.
		ExclusionSet exclusions() const;
		void set_exclusions(const ExclusionSet &set);
		void exclude(uint64_t hash, bool pixel, bool on, const std::string &label = {});
		void set_fog(uint64_t ps_hash, bool on, const std::string &label = {});      // a fog layer (not a shader exclusion)
		void set_label(uint64_t hash, bool pixel, const std::string &label);
		void set_analysis(bool on);                  // collect candidates (the Shader Exclusion tab is open)
		std::vector<ShaderCandidate> candidates() const;      // the last drawing first (see ShaderCandidate::position)
		void reset_candidates();
		void set_hunted(uint64_t ps_hash) { _hunted.store(ps_hash); }
		void set_blink(bool on) { _blink.store(on); }      // off: the hunted shader is drawn (and captured) every frame
		bool blink() const { return _blink.load(); }
		uint64_t hunted() const { return _hunted.load(); }
		void set_frame_generation_guard(bool on) { _fg_guard = on; }
		bool frame_generation_guard() const { return _fg_guard; }
		bool last_frame_generated() const { return _last_generated; }
		uint64_t shaders_seen() const;
		std::string mask_note() const;

	private:
		struct PipelineInfo
		{
			uint64_t vs = 0, ps = 0;
			int8_t blend = -1, depth = -1;           // -1 = this pipeline does not set it
		};
		struct CommandState;
		void capture_ui_draw(reshade::api::command_list *cmd, const CommandState &st, int kind);   // 0 other, 1 UI, 2 fog
		bool open_ui_capture(reshade::api::command_list *cmd, reshade::api::resource target, bool fog);      // _snapshot_mutex held
		void close_ui_capture(reshade::api::command_list *cmd);
		void release_ui_captures();
		void hunt_track(reshade::api::command_list *cmd, const CommandState &st, bool is_hunted);
		bool ensure_hunt_textures(reshade::api::resource target);
		void copy_target(reshade::api::command_list *cmd, reshade::api::resource target, reshade::api::resource dst);
		void release_hunt_textures();
		int capture_kind(uint64_t vs, uint64_t ps) const;      // 0 not captured, 1 excluded UI, 2 fog

		reshade::api::device *_device = nullptr;
		GraphicsApi _api = GraphicsApi::unsupported;

		mutable std::shared_mutex _pipelines_mutex;
		std::unordered_map<uint64_t, PipelineInfo> _pipelines;

		mutable std::mutex _set_mutex;
		std::atomic<std::shared_ptr<const ExclusionSet>> _set;   // replaced as a whole, read without locks on the draw path
		std::atomic<bool> _any_excluded{ false };     // UI or fog: draws are checked
		std::atomic<bool> _any_ui{ false }, _any_fog{ false };

		// snapshot
		mutable std::mutex _snapshot_mutex;
		struct UICapture
		{
			std::array<reshade::api::resource, 2> textures = {};
			std::array<reshade::api::resource_view, 2> views = {};
			reshade::api::format format = reshade::api::format::unknown;
			reshade::api::resource target = {};
			reshade::api::command_list *commands = nullptr;
			bool closed = false;
			bool fog = false;
			bool in_pass = false;                    // a fog run taken in front of the render pass that draws it
		};
		std::array<UICapture, kMaxUICaptures> _captures;
		size_t _capture_count = 0;
		uint32_t _width = 0, _height = 0;
		std::atomic<int> _render_pass_index{ 0 };
		BeforeUIHook _before_ui = nullptr;
		void *_before_ui_user = nullptr;
		bool _before_ui_ran = false;              // this frame (guarded by _snapshot_mutex)
		std::atomic<bool> _before_ui_ran_last{ false };
		// Fog drawn inside a render pass (DirectX 12 and Vulkan games), where nothing can be copied: the pass of the frame it was drawn
		// in (by order) is remembered, and in the next frames the screen is copied right before that pass begins instead.
		int _fog_pass_seen = -1;                  // this frame (guarded by _snapshot_mutex)
		std::atomic<int> _fog_pass{ -1 };         // the last frame's
		std::string _mask_note;

		// frame generation
		std::atomic<uint32_t> _work_3d{ 0 };
		uint32_t _frames_without_3d = 0;
		bool _seen_3d = false;
		bool _fg_guard = true;
		bool _last_generated = false;

		// analysis
		std::atomic<bool> _analysis{ false };
		std::atomic<uint64_t> _draw_index{ 0 };
		mutable std::mutex _stats_mutex;
		std::unordered_map<uint64_t, ShaderCandidate> _stats;   // by pixel shader hash
		uint64_t _frame = 0;

		std::atomic<uint64_t> _hunted{ 0 };
		std::atomic<bool> _blink{ true };
		// the hunted shader's capture (guarded by _snapshot_mutex)
		reshade::api::resource _hunt_tex[2] = {};             // [0] before its first draw, [1] before the next draw of another shader
		reshade::api::resource_view _hunt_srv[2] = {};
		reshade::api::format _hunt_format = reshade::api::format::unknown;
		int _hunt_state = 0;                                  // this frame: 0 not drawn, 1 before taken, 2 after taken too
		reshade::api::command_list *_hunt_cmd = nullptr;
		reshade::api::resource _hunt_target = {};
		bool _hunt_offscreen = false, _hunt_interleaved = false, _hunt_in_render_pass = false;
	};
}

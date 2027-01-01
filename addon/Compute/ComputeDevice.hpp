// CRCGI Compute Offload: runs manifests on the game's device through ReShade's API.
//
// Per effect runtime it loads every *.compute.ini, compiles the kernels (ShaderCompiler), creates the textures, binds the ones with a
// Semantic to the effect, and every frame runs the passes right before the manifest's technique: after the enabled technique in front
// of it (reshade_render_technique), or at reshade_begin_effects when it is the first. One GPU queue, the game's; barriers are batched.
//
// Safety: nothing runs unless the API has compute (DirectX 11, DirectX 12, Vulkan) and every step of the build succeeded; a failed
// build releases everything it created and leaves the manifest's EnableMacro unset, so the effect shows its own add-on warning.
#pragma once

#include "../Core/ApiTranslation.hpp"
#include "../Core/AddonTypes.hpp"
#include "../Core/EffectDefinitions.hpp"
#include "../Manifest/ManifestLoader.hpp"
#include "../UIExclusion/ShaderTracker.hpp"
#include "ShaderCompiler.hpp"

#include <imgui.h>
#include <reshade.hpp>

#include <array>
#include <chrono>
#include <deque>
#include <map>
#include <memory>
#include <unordered_map>
#include <mutex>
#include <thread>
#include <string>
#include <vector>

namespace crcgi
{
	class ShaderTracker;

	// GPU time of the add-on's work, from timestamp queries read a few frames late (no stall).
	struct GpuTiming
	{
		bool supported = false;
		double total_ms = 0.0;              // EMA over real (not generated) frames
		double last_ms = 0.0;
		uint64_t real_frames = 0, generated_frames = 0;
		struct Stage { std::string name; double ms = 0.0; };
		std::vector<Stage> stages;          // EMA per pass, in pass order
		double effective_fps = 0.0;         // presented frames per second (generated ones included)
		// how far the measurement gets (what the overlay shows when there is no result)
		bool heap = false;                  // the timestamp query heap was created
		uint64_t frequency = 0;             // ticks per second of the queue
		uint64_t begun = 0, busy = 0, recorded = 0, read = 0, not_ready = 0, discarded = 0;
		double last_raw_ms = 0.0;
	};

	// The Shader Exclusion tab's preview of the captured layer (three RGBA8 textures the overlay can draw; see MaskKernel.hpp).
	struct UIPreview
	{
		reshade::api::resource_view layer = {}, picture = {}, mask = {};
		uint32_t width = 0, height = 0;
		bool valid = false;                 // made at least once since the textures were (re)created
		uint64_t frames_ago = 0;            // since it was last made (it is made only while the effect runs)
		std::string error;
		// How much is captured: preview texels with anything captured in them, read back from the GPU a few frames late (-1: not yet).
		uint32_t texels = 0;                // of the preview (width x height)
		int64_t layer_texels = -1;          // everything excluded

		// What the shader being hunted draws (made in the frames it is shown; the last capture stays while it blinks off).
		uint64_t shader = 0;                // 0: not hunting
		reshade::api::resource_view shader_layer = {};
		bool shader_valid = false;          // shader_layer shows this shader
		uint64_t shader_frames_ago = 0;
		int64_t shader_texels = -1;
		bool shader_vs_picture = false;     // nothing drew on its target after it: compared with the picture when the effect runs
		bool shader_interleaved = false, shader_offscreen = false, shader_in_render_pass = false;
	};

	// The For Nerds tab: one pass as the add-on ran it last frame.
	struct PassInfo
	{
		struct Tex
		{
			std::string name;
			uint32_t width = 0, height = 0, levels = 1;
			const char *format = "";
		};
		std::string name, kernel;
		bool ran = false;                   // dispatched last frame (its conditions held)
		uint32_t groups[3] = { 1, 1, 1 };   // thread groups dispatched
		std::vector<Tex> reads, writes;     // shader resources it reads, render targets (u0 ...) it writes
	};

	// The For Nerds tab's pass inspector: one output of one pass, right after that pass ran, drawn into an RGBA8 view.
	struct InspectView
	{
		reshade::api::resource_view view = {};
		uint32_t width = 0, height = 0;     // of the view
		uint32_t source_width = 0, source_height = 0;
		std::string pass, texture;          // what it shows
		bool valid = false;
		uint64_t frames_ago = 0;
		std::string error;
	};

	struct ManifestStatus
	{
		std::string file, target_fx, technique, version;
		std::string state;                  // "running", "waiting for the effect", "error: ..."
		size_t passes = 0, textures = 0;
		uint64_t memory_bytes = 0;          // video memory of the textures resident now
		uint64_t memory_bytes_all = 0;      // ... if every compiled-in module ran (the textures of modules switched off are freed)
		size_t textures_resident = 0;
		size_t kernels_from_cache = 0;
		double build_seconds = 0.0;
		size_t pass_groups = 0;             // barrier groups last frame (the passes that ran, without Group Independent Passes)
		std::vector<std::pair<std::string, std::string>> defines;   // the [Preprocessor] values the kernels were built with
		uint32_t effect_width = 0, effect_height = 0;               // the effect resolution of the last build (RC_HALF_W x RC_HALF_H)
		std::string built_in;               // the CPU offload of the settings: what it is doing (empty: switched off)
		size_t defines_checked = 0;         // definitions the effect's technique reported and that matched the add-on's (def_ annotations)
	};

	class ComputeDevice
	{
	public:
		explicit ComputeDevice(ShaderTracker &tracker);
		~ComputeDevice();

		// Where the add-on lives (manifests in compute_shader\ next to it, dxcompiler.dll) and where compiled kernels are cached.
		void set_paths(const std::filesystem::path &addon_dir, const std::filesystem::path &cache_dir);

		// Device and runtime lifetime.
		void on_init_device(reshade::api::device *device);
		void on_destroy_device(reshade::api::device *device);
		void on_init_runtime(reshade::api::effect_runtime *runtime);
		void on_destroy_runtime(reshade::api::effect_runtime *runtime);
		void on_reloaded_effects(reshade::api::effect_runtime *runtime);

		// Frame.
		void on_present(reshade::api::color_space color_space);   // the swap chain's: ReShade's BUFFER_COLOR_SPACE
		void on_begin_effects(reshade::api::effect_runtime *runtime, reshade::api::command_list *cmd, reshade::api::resource_view rtv);
		void on_render_technique(reshade::api::effect_runtime *runtime, reshade::api::effect_technique technique, reshade::api::command_list *cmd, reshade::api::resource_view rtv);
		void on_finish_effects(reshade::api::effect_runtime *runtime, reshade::api::command_list *cmd);
		std::vector<std::string> target_effects() const;      // the .fx files the loaded manifests serve
		// A texture of the passes by name, as they left it this frame (after on_finish_effects); empty when they did not run.
		reshade::api::resource_view texture_view(const std::string &name) const;

		// Settings from the overlay.
		void set_block_ui_emission(bool on) { _block_ui_emission = on; }
		std::string fog_note() const { std::lock_guard<std::mutex> lock(_fog_note_mutex); return _fog_note_shown; }
		bool block_ui_emission() const { return _block_ui_emission; }
		void set_optimization(uint32_t flag, bool enabled);
		bool optimization(uint32_t flag) const { return (_optimizations.load() & flag) != 0; }
		// Per-pass GPU timestamps, while the Optimization Helper tab is shown. Otherwise only the total is measured (two timestamps a
		// frame instead of one per pass).
		void set_timing_detail(bool on) { _timing_detail = on; }
		void request_rebuild() { _rebuild_requested = true; }
		void request_preview() { _preview_requested_until = _effects_frame + 3; }   // each frame the preview is shown (made in the next two)
		UIPreview preview() const;
		// For Nerds: the passes of the effect in the order they run, and the inspector (made only in the frames it is requested).
		std::vector<PassInfo> pass_info() const;
		void request_inspect(const std::string &pass, int output, uint32_t channel, float scale, float bias);
		InspectView inspect_view() const;

		// What the overlay shows.
		GraphicsApi api() const { return _api; }
		// The game's own API and whether DXVK translates it (DirectX 8, 9, 10 and 11 games on Vulkan), in one line.
		std::string api_description() const;
		const char *compute_mode() const;
		std::string compiler_description() const;
		std::vector<ManifestStatus> manifest_status() const;
		GpuTiming timing() const;
		std::vector<std::string> search_folders() const;
		std::string last_error() const;
		std::string why_not_running() const;   // empty while the passes run
		uint64_t frames_since_run() const;     // effects frames since the passes last ran (UINT64_MAX: never)
		std::string report() const;            // everything above as text (the overlay's Copy report)

		// Compiles, in the background and into the kernel cache, the kernels each set of definitions would need (the Quality Presets
		// tiers): switching to one of them later loads its kernels instead of compiling them. Definitions not listed keep their values.
		using Definitions = std::vector<std::pair<std::string, std::string>>;
		void precompile(reshade::api::effect_runtime *runtime, const std::string &effect, const std::vector<Definitions> &variants);
		std::string precompile_state() const;  // empty: nothing started

	private:
		struct Texture
		{
			reshade::api::resource res[2] = {};       // [1] only for history pairs
			reshade::api::resource_view srv[2] = {}, uav[2] = {};
			int current = 0;                           // which of the two is this frame's (history pairs swap)
			bool generate_mips = false;
			uint64_t bytes = 0;                        // both halves, while resident
			uint64_t last_needed = UINT64_MAX;         // effects frame a running pass last wrote it, or read it with no writer (max: never yet)
		};
		// CPU offload (kBuiltInSettings): the kernels compiled with one set of settings as constants. Made on a background thread; the
		// render thread takes it over once 'done'. 'mutex' covers 'cancel' and the pipelines while the thread runs: after a cancel under
		// it, the thread no longer touches the device.
		struct SettingsBuild
		{
			std::vector<uint8_t> settings;
			std::vector<CompiledKernel> kernels;
			std::vector<size_t> pass_of;                   // the pass each kernel belongs to
			std::vector<reshade::api::pipeline> pipelines;   // one per pass (null: that pass keeps its normal kernel)
			size_t next = 0;                               // OpenGL: kernels turned into pipelines so far (on the render thread)
			size_t failed = 0;
			std::string log;
			std::mutex mutex;
			std::atomic<bool> cancel{ false }, done{ false };
		};
		struct Instance
		{
			Manifest manifest;
			ResolvedManifest resolved;
			std::string source;
			std::vector<Texture> textures;
			std::vector<reshade::api::pipeline> pipelines;   // one per pass (null when the pass does not exist)
			std::vector<reshade::api::effect_uniform_variable> uniforms;
			reshade::api::resource settings_cb = {};       // Direct3D 12: kConstantRing copies in an upload heap, one per run
			uint32_t settings_stride = 0;                  // bytes per copy (a multiple of 256)
			std::vector<uint8_t> settings;
			int parity = 0;                                // flips with the history pairs on every run
			// Direct3D 12: one view table per pass and parity, made on first use; identical tables are shared.
			std::vector<reshade::api::descriptor_table> pass_tables[2];
			std::map<std::vector<uint64_t>, reshade::api::descriptor_table> table_cache;
			uint64_t tables_key = 0;                       // what the tables were made with (the screen textures)
			bool ready = false;
			int enable_attempts = 0;                   // reloads asked for in a row with EnableMacro set (0 once it is seen set)
			std::string error;
			ManifestStatus status;
			reshade::api::effect_technique technique = {};
			reshade::api::effect_technique run_after = {};  // the enabled technique in front of it this frame (0: at begin_effects)
			bool ran_this_frame = false;
			// Looked up once per build instead of by name every frame.
			reshade::api::effect_uniform_variable framecount = {};
			reshade::api::effect_texture_variable depth = {};
			// Direct3D 11 and Vulkan: the settings as last uploaded; an unchanged frame skips the upload and its barriers.
			std::vector<uint8_t> uploaded_settings;
			std::shared_ptr<SettingsBuild> building, built;   // settings being built in, and the kernels ready to run
			std::vector<uint8_t> settings_seen;            // the settings of the last run, and since when they have not changed
			std::chrono::steady_clock::time_point settings_since;
			std::vector<char> written_by_some_pass;        // per texture: a pass of this build writes it (else it is input only)
		};

		void stop_precompile();
		void update_built_in(Instance &inst);                       // CPU offload, every run after read_settings
		void start_built_in(Instance &inst);
		void drop_build(std::shared_ptr<SettingsBuild> &build, bool in_use);
		void join_built_in();
		bool api_has_compute() const { return _api != GraphicsApi::unsupported; }
		void load_manifests(reshade::api::effect_runtime *runtime);
		// Builds for a picture of this size and format (the back buffer at a reload; the target ReShade renders the effects to in a frame).
		bool build(reshade::api::effect_runtime *runtime, Instance &inst, uint32_t width, uint32_t height, reshade::api::format picture_format, std::string &error);
		void release(Instance &inst);
		// Texture residency: a texture is created the first frame a running pass needs it and freed kFreeUnusedAfter frames after the
		// last one (a switched-off module, Amount 0 ...). Both halves of a history pair together; 'i' is the current-frame index.
		bool create_texture(Instance &inst, size_t i, reshade::api::command_list *cmd, std::string &error);
		void retire_texture(Instance &inst, size_t i);
		size_t texture_owner(const Instance &inst, size_t i) const;
		bool ensure_layout(std::string &error);                     // once per device: pipeline layout, samplers, engine constants, mask kernel
		void release_layout();
		bool ensure_screen(reshade::api::effect_runtime *runtime, uint32_t width, uint32_t height, reshade::api::format picture_format, std::string &error);
		void release_screen();                                      // picture copy, UI mask, status (screen size and format)
		void release_shared();
		void set_enable_macro(reshade::api::effect_runtime *runtime, Instance &inst, bool on);
		void bind_semantics(reshade::api::effect_runtime *runtime, Instance &inst);
		void find_run_points(reshade::api::effect_runtime *runtime);
		void run(reshade::api::effect_runtime *runtime, Instance &inst, reshade::api::command_list *cmd, reshade::api::resource_view rtv);
		void read_settings(reshade::api::effect_runtime *runtime, Instance &inst);
		bool uniform_value(reshade::api::effect_runtime *runtime, const Instance &inst, std::string_view name, ExprValue &out) const;
		reshade::api::resource_view depth_srv(reshade::api::effect_runtime *runtime, const Instance &inst) const;
		// Binding (per API, see AddonTypes.hpp). Everything is bound for every dispatch: generate_mipmaps resets the bindings.
		struct Bindings
		{
			reshade::api::buffer_range constants[2];
			const reshade::api::resource_view *textures = nullptr;   // kMaxShaderResources views
			const reshade::api::resource_view *outputs = nullptr;
			uint32_t output_count = 0;
			reshade::api::descriptor_table table = {};               // Direct3D 12: the view table holding the two above, t1 aside
			reshade::api::descriptor_table depth_table = {};         // Direct3D 12: t1
		};
		void bind(reshade::api::command_list *cmd, reshade::api::pipeline pipeline, const Bindings &b);
		void unbind_outputs(reshade::api::command_list *cmd, uint32_t count);
		bool create_compute_pipeline(const std::vector<uint8_t> &code, const char *entry, reshade::api::pipeline *out);
		std::unordered_map<uint64_t, std::vector<GLTextureUnit>> _gl_units;      // OpenGL: each pipeline's texture units
		reshade::api::descriptor_table view_table(std::map<std::vector<uint64_t>, reshade::api::descriptor_table> &cache,
			const reshade::api::resource_view *textures, const reshade::api::resource_view *outputs, uint32_t output_count);
		reshade::api::descriptor_table depth_table(reshade::api::resource_view depth);
		void retire_tables(std::map<std::vector<uint64_t>, reshade::api::descriptor_table> &cache);
		void free_retired_tables(bool all);
		bool upload_constants(reshade::api::resource buffer, uint64_t offset, const void *data, uint32_t size);
		void wait_idle(reshade::api::effect_runtime *runtime);
		bool ensure_preview(reshade::api::effect_runtime *runtime, std::string &error);
		void make_preview(reshade::api::effect_runtime *runtime, reshade::api::command_list *cmd, const Bindings &frame);
		void read_preview_counts();
		void release_preview_textures();
		void release_preview_pipeline();
		bool ensure_inspect(reshade::api::effect_runtime *runtime, std::string &error);
		void make_inspect(reshade::api::effect_runtime *runtime, reshade::api::command_list *cmd, const Bindings &frame, const Instance &inst, int texture);
		void release_inspect();
		void record_pass_info(const Instance &inst, const std::vector<size_t> &order);

		void timing_begin_frame(reshade::api::command_list *cmd);
		void timing_mark(reshade::api::command_list *cmd, const std::string &stage, bool detail = true);
		void timing_end_frame(reshade::api::command_list *cmd);
		void timing_collect(reshade::api::command_queue *queue);
		void set_timestamp_frequency(uint64_t f);

		ShaderTracker &_tracker;
		reshade::api::device *_device = nullptr;
		GraphicsApi _api = GraphicsApi::unsupported;
		ShaderCompiler _compiler;
		bool _compiler_ready = false;
		std::filesystem::path _addon_dir, _cache_dir;
		std::vector<Instance> _instances;
		std::vector<std::filesystem::path> _folders;

		// shared by every manifest of the runtime
		reshade::api::pipeline_layout _layout = {};
		reshade::api::sampler _samplers[kSamplerCount] = {};
		reshade::api::resource _engine_cb = {};
		reshade::api::resource _picture = {};                  // t0: the back buffer when the technique runs
		reshade::api::resource_view _picture_srv = {};
		reshade::api::resource _mask = {};                     // t2 and CRCGI_UIMASK: excluded UI
		reshade::api::resource_view _mask_srv = {}, _mask_uav = {};
		reshade::api::resource _status = {};                   // CRCGI_STATUS: 1 once the passes ran
		reshade::api::resource_view _status_srv = {}, _status_uav = {};
		reshade::api::resource _dummy = {};                    // what unbound texture registers read (zero)
		reshade::api::resource_view _dummy_srv = {};
		reshade::api::pipeline _mask_pipeline = {};
		reshade::api::resource _dummy_out = {};                 // Direct3D 12: what unused output registers of a view table point at
		reshade::api::resource_view _dummy_out_uav = {};
		reshade::api::descriptor_table _sampler_table = {};     // Direct3D 12
		std::map<std::vector<uint64_t>, reshade::api::descriptor_table> _mask_tables;   // Direct3D 12
		std::map<std::vector<uint64_t>, reshade::api::descriptor_table> _depth_tables;  // Direct3D 12: the current t1 table only
		uint64_t _screen_generation = 0;                       // counts re-creations of the picture, mask and dummy textures
		uint32_t _color_space = 1;                             // BUFFER_COLOR_SPACE (the swap chain's color space, as ReShade sets it)

		// preview (Shader Exclusion tab), made only while requested: [0] layer, [1] picture, [2] mask, [3] the hunted shader's layer
		reshade::api::pipeline _preview_pipeline = {}, _preview_shader_pipeline = {};
		uint32_t _preview_pipeline_color_space = UINT32_MAX;
		reshade::api::resource _preview_res[4] = {};
		reshade::api::resource_view _preview_srv[4] = {}, _preview_uav[4] = {};
		reshade::api::resource _counts = {};                   // R32_UINT 2 x 1: texels captured, [0] the layer, [1] the hunted shader
		reshade::api::resource_view _counts_uav = {};
		static constexpr uint32_t kReadbackSlots = 6, kReadbackDelay = 4, kReadbackStride = 512;   // D3D12 copy placement alignment
		reshade::api::resource _readback = {};                 // Direct3D 12, Vulkan: a buffer of kReadbackSlots x kReadbackStride bytes
		reshade::api::resource _readback_tex[kReadbackSlots] = {};   // Direct3D 11: one 2 x 1 staging texture per slot
		struct ReadbackSlot { bool pending = false; uint64_t frame = 0, shader = 0; };
		ReadbackSlot _readback_slots[kReadbackSlots];
		uint32_t _readback_next = 0;
		int64_t _layer_texels = -1, _shader_texels = -1;
		uint64_t _shader_texels_of = 0;                        // the shader _shader_texels counts
		uint64_t _preview_shader = 0, _preview_shader_frame = 0;   // the hunted shader in [3], made in that frame
		HuntCapture _preview_hunt;                             // its capture details
		uint32_t _preview_width = 0, _preview_height = 0;
		bool _preview_valid = false;
		uint64_t _preview_made_frame = 0, _preview_requested_until = 0;
		std::string _preview_error;
		std::map<std::vector<uint64_t>, reshade::api::descriptor_table> _preview_tables;   // Direct3D 12

		// For Nerds: the pass list of the last run and the pass inspector (see request_inspect)
		std::vector<PassInfo> _pass_info;
		std::string _inspect_pass;
		int _inspect_output = 0;
		uint32_t _inspect_channel = 0;
		float _inspect_scale = 1.0f, _inspect_bias = 0.0f;
		uint64_t _inspect_requested_until = 0, _inspect_made_frame = 0;
		reshade::api::pipeline _inspect_pipeline = {};
		reshade::api::resource _inspect_res = {};
		reshade::api::resource_view _inspect_srv = {}, _inspect_uav = {};
		std::map<std::vector<uint64_t>, reshade::api::descriptor_table> _inspect_tables;   // Direct3D 12
		bool _inspect_valid = false;
		std::string _inspect_error, _inspect_texture, _inspect_shown_pass;
		uint32_t _inspect_source_width = 0, _inspect_source_height = 0;
		uint32_t _constant_slot = 0;                           // Direct3D 12: the constants ring slot of the last run
		bool _gpu_idle = false;                                // waited for the GPU, and nothing bound since: retired tables are free
		std::vector<std::pair<uint64_t, std::vector<reshade::api::descriptor_table>>> _retired_tables;   // (frame, tables)
		struct RetiredTexture { uint64_t frame; reshade::api::resource res[2]; reshade::api::resource_view views[4]; };
		std::vector<RetiredTexture> _retired_textures;             // freed textures, destroyed kRetireFrames later
		std::vector<std::pair<uint64_t, std::vector<reshade::api::pipeline>>> _retired_pipelines;   // (frame, replaced kernels with settings built in)
		uint32_t _width = 0, _height = 0;
		reshade::api::format _picture_format = reshade::api::format::unknown;
		bool _status_set = false;
		bool _mask_clear = false;                              // the mask holds something from an earlier frame
		std::thread _precompile_thread;
		std::atomic<bool> _precompile_cancel{ false };
		mutable std::mutex _precompile_mutex;
		std::string _precompile_state;
		std::thread _built_in_thread;
		std::atomic<bool> _built_in_busy{ false };
		mutable std::mutex _fog_note_mutex;
		std::string _fog_note_shown;                           // why the fog layer is not used this frame (empty: used or none chosen)

		// frame
		uint64_t _frame = 0;                                   // presents (the present event)
		uint64_t _effects_frame = 0;                           // times ReShade rendered the effects
		uint64_t _last_run_effects_frame = 0, _runs = 0;
		std::string _why_not_running = "the effects have not been rendered yet";
		bool _generated_frame = false;
		std::atomic<uint32_t> _optimizations{ kDefaultOptimizations };
		std::atomic<bool> _timing_detail{ false };
		ApiTranslation _translation;                   // found once per device
		std::string _reshade_api;                      // the API ReShade reports for the device
		bool _block_ui_emission = true;
		bool _rebuild_requested = false;
		std::chrono::steady_clock::time_point _last_present;
		float _delta_ms = 16.6f;

		static constexpr uint32_t kEngineBufferSize = 256;     // b0 (EngineConstants, padded: updated as a whole)
		static constexpr uint32_t kConstantRing = 16;          // Direct3D 12: runs before a constants copy is written again
		static constexpr uint64_t kFreeUnusedAfter = 240;     // frames a texture no running pass needs stays resident (passes that run
		                                                      // every few frames keep theirs; a module switched off frees its own)
		static constexpr uint64_t kRetireFrames = 8;           // frames a replaced descriptor table is kept (the GPU may still read it)

		// timing
		static constexpr uint32_t kTimingSlots = 4, kTimestampsPerSlot = 128;
		reshade::api::query_heap _queries = {};
		reshade::api::resource _query_readback = {};
		reshade::api::fence _query_fence = {};
		uint64_t _query_fence_value = 0;
		struct TimingSlot { uint32_t used = 0; std::vector<std::string> names; uint64_t frame = 0, fence_value = 0; bool pending = false; };
		std::array<TimingSlot, kTimingSlots> _slots;
		uint32_t _slot = 0;
		uint64_t _timestamp_frequency = 0;
		mutable std::mutex _mutex;                             // guards what the overlay reads
		GpuTiming _timing;
		std::deque<std::chrono::steady_clock::time_point> _present_times;
		std::string _last_error;
	};
}

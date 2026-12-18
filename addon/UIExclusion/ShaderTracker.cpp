// CRCGI Compute Offload: shader hashing, UI snapshot and frame-generation detection (see ShaderTracker.hpp).
#include "ShaderTracker.hpp"

#include <algorithm>
#include <chrono>

using namespace reshade::api;

namespace crcgi
{
	// Per command list: what is bound now. Stored in the command list (private data), so the draw path takes no lock.
	struct __declspec(uuid("4C1F6E2A-9B57-4D0E-8E3B-2A6F1C7D5B90")) ShaderTracker::CommandState
	{
		uint64_t vs = 0, ps = 0;
		bool blend = false, depth = true;
		bool has_depth_target = false;
		resource target = {};
		resource_view target_view = {};
		bool target_is_screen = false;
		int render_pass = -1;                      // Vulkan: index of the render pass this frame
	};

	ShaderTracker::ShaderTracker()
	{
		_set.store(std::make_shared<const ExclusionSet>());
	}

	ShaderTracker::~ShaderTracker() = default;

	void ShaderTracker::on_init_device(device *dev)
	{
		if (_device != nullptr)
			return;
		_device = dev;
		switch (dev->get_api())
		{
		case device_api::d3d11: _api = GraphicsApi::d3d11; break;
		case device_api::d3d12: _api = GraphicsApi::d3d12; break;
		case device_api::vulkan: _api = GraphicsApi::vulkan; break;
		case device_api::opengl: _api = GraphicsApi::opengl; break;
		default: _api = GraphicsApi::unsupported; break;
		}
	}

	void ShaderTracker::on_destroy_device(device *dev)
	{
		if (dev != _device)
			return;
		std::lock_guard<std::mutex> lock(_snapshot_mutex);
		release_ui_captures();
		release_hunt_textures();
		{
			std::unique_lock<std::shared_mutex> l2(_pipelines_mutex);
			_pipelines.clear();
		}
		_device = nullptr;
		_api = GraphicsApi::unsupported;
	}

	void ShaderTracker::on_init_command_list(command_list *cmd)
	{
		cmd->create_private_data<CommandState>();
	}

	void ShaderTracker::on_destroy_command_list(command_list *cmd)
	{
		cmd->destroy_private_data<CommandState>();
	}

	void ShaderTracker::on_init_pipeline(device *dev, uint32_t count, const pipeline_subobject *subobjects, pipeline pipe)
	{
		if (dev != _device || _api == GraphicsApi::unsupported)
			return;
		PipelineInfo info;
		bool any = false;
		for (uint32_t i = 0; i < count; ++i)
		{
			const pipeline_subobject &s = subobjects[i];
			if (s.count == 0 || s.data == nullptr)
				continue;
			switch (s.type)
			{
			case pipeline_subobject_type::vertex_shader:
			case pipeline_subobject_type::pixel_shader:
			{
				const shader_desc &d = *static_cast<const shader_desc *>(s.data);
				if (d.code == nullptr || d.code_size == 0)
					break;
				const uint64_t h = fnv1a64(d.code, d.code_size);
				(s.type == pipeline_subobject_type::vertex_shader ? info.vs : info.ps) = h;
				any = true;
				break;
			}
			case pipeline_subobject_type::blend_state:
				info.blend = static_cast<const blend_desc *>(s.data)->blend_enable[0] ? 1 : 0;
				any = true;
				break;
			case pipeline_subobject_type::depth_stencil_state:
				info.depth = static_cast<const depth_stencil_desc *>(s.data)->depth_enable ? 1 : 0;
				any = true;
				break;
			default:
				break;
			}
		}
		if (!any)
			return;
		std::unique_lock<std::shared_mutex> lock(_pipelines_mutex);
		_pipelines[pipe.handle] = info;
	}

	void ShaderTracker::on_destroy_pipeline(device *dev, pipeline pipe)
	{
		if (dev != _device)
			return;
		std::unique_lock<std::shared_mutex> lock(_pipelines_mutex);
		_pipelines.erase(pipe.handle);
	}

	void ShaderTracker::on_bind_pipeline(command_list *cmd, pipeline_stage stages, pipeline pipe)
	{
		CommandState *st = cmd->get_private_data<CommandState>();
		if (st == nullptr)
			return;
		PipelineInfo info;
		{
			std::shared_lock<std::shared_mutex> lock(_pipelines_mutex);
			const auto it = _pipelines.find(pipe.handle);
			if (it == _pipelines.end())
			{
				// An unknown pipeline replaces what it binds: its shaders are not ones the user can exclude.
				if ((stages & pipeline_stage::vertex_shader) != 0) st->vs = 0;
				if ((stages & pipeline_stage::pixel_shader) != 0) st->ps = 0;
				return;
			}
			info = it->second;
		}
		if ((stages & pipeline_stage::vertex_shader) != 0 && (info.vs != 0 || stages == pipeline_stage::all || stages == pipeline_stage::all_graphics))
			st->vs = info.vs;
		if ((stages & pipeline_stage::pixel_shader) != 0 && (info.ps != 0 || stages == pipeline_stage::all || stages == pipeline_stage::all_graphics))
			st->ps = info.ps;
		if (info.blend >= 0)
			st->blend = info.blend != 0;
		if (info.depth >= 0)
			st->depth = info.depth != 0;
	}

	void ShaderTracker::on_bind_render_targets(command_list *cmd, uint32_t count, const resource_view *rtvs, resource_view dsv)
	{
		CommandState *st = cmd->get_private_data<CommandState>();
		if (st == nullptr || _device == nullptr)
			return;
		st->has_depth_target = dsv.handle != 0;
		st->target = (count > 0 && rtvs[0].handle) ? _device->get_resource_from_view(rtvs[0]) : resource{};
		st->target_view = (count > 0) ? rtvs[0] : resource_view{};
		st->target_is_screen = false;
		if (st->target.handle)
		{
			const resource_desc d = _device->get_resource_desc(st->target);
			st->target_is_screen = d.texture.width == _width && d.texture.height == _height && d.texture.samples == 1;
		}
	}

	void ShaderTracker::on_begin_render_pass(command_list *cmd, uint32_t count, const render_pass_render_target_desc *rts, const render_pass_depth_stencil_desc *ds)
	{
		CommandState *st = cmd->get_private_data<CommandState>();
		if (st == nullptr || _device == nullptr)
			return;
		st->has_depth_target = ds != nullptr && ds->view.handle != 0;
		if (ds != nullptr && ds->view.handle != 0 && ds->depth_load_op == render_pass_load_op::clear)
			_work_3d.fetch_add(1, std::memory_order_relaxed);
		st->target = (count > 0 && rts[0].view.handle) ? _device->get_resource_from_view(rts[0].view) : resource{};
		st->target_view = (count > 0) ? rts[0].view : resource_view{};
		st->target_is_screen = false;
		if (st->target.handle)
		{
			const resource_desc d = _device->get_resource_desc(st->target);
			st->target_is_screen = d.texture.width == _width && d.texture.height == _height && d.texture.samples == 1;
		}
		st->render_pass = _render_pass_index.fetch_add(1);
		std::lock_guard<std::mutex> lock(_snapshot_mutex);
		if (_capture_count != 0)
		{
			UICapture &capture = _captures[_capture_count - 1];
			if (!capture.closed && capture.target == st->target)
			{
				// A fog run taken in front of an earlier pass ends where the next pass on its target begins (still outside a pass, so
				// the copy is allowed); any other open run cannot be closed any more.
				if (capture.fog && capture.in_pass && capture.commands == cmd && _device != nullptr)
					close_ui_capture(cmd);
				else
					capture.target = {};
			}
		}
		// The fog was drawn inside this pass of the frame last time: the picture right before the pass is the picture without it. Only
		// when the pass keeps what the target holds (a cleared target has no picture to keep).
		if (st->target_is_screen && st->render_pass == _fog_pass.load(std::memory_order_relaxed) && _any_fog.load(std::memory_order_relaxed) &&
			_device != nullptr && _width != 0 && rts != nullptr && rts[0].load_op == render_pass_load_op::load)
		{
			if (_capture_count < _captures.size() && open_ui_capture(cmd, st->target, true))
				_captures[_capture_count - 1].in_pass = true;
		}
	}

	void ShaderTracker::on_end_render_pass(command_list *cmd)
	{
		if (CommandState *st = cmd->get_private_data<CommandState>())
			st->render_pass = -1;
	}

	void ShaderTracker::on_clear_depth(command_list *cmd)
	{
		(void)cmd;
		_work_3d.fetch_add(1, std::memory_order_relaxed);
	}

	int ShaderTracker::capture_kind(uint64_t vs, uint64_t ps) const
	{
		const std::shared_ptr<const ExclusionSet> set = _set.load();
		if ((ps != 0 && set->pixel.count(ps)) || (vs != 0 && set->vertex.count(vs)))
			return 1;
		return (ps != 0 && set->fog.count(ps)) ? 2 : 0;
	}

	bool ShaderTracker::on_draw(command_list *cmd, uint32_t vertices_per_instance, uint32_t instances)
	{
		(void)instances;
		CommandState *st = cmd->get_private_data<CommandState>();
		if (st == nullptr)
			return false;
		if (st->has_depth_target && st->depth)
			_work_3d.fetch_add(1, std::memory_order_relaxed);
		const uint64_t index = _draw_index.fetch_add(1, std::memory_order_relaxed);


		if (_analysis.load(std::memory_order_relaxed) && st->ps != 0)
		{
			std::lock_guard<std::mutex> lock(_stats_mutex);
			ShaderCandidate &c = _stats[st->ps];
			c.ps = st->ps;
			c.vs = st->vs;
			++c.draws;
			if (c.seen_frame != _frame)
			{
				c.seen_frame = _frame;
				c.last_index = index;
				++c.frames;
			}
			c.last_index = std::max(c.last_index, index);
			c.no_depth += (!st->has_depth_target || !st->depth) ? 1 : 0;
			c.blended += st->blend ? 1 : 0;
			c.quads += (vertices_per_instance <= 6) ? 1 : 0;          // a quad (or one per instance: glyph batches)
			c.screen_target += st->target_is_screen ? 1 : 0;
		}

		// Shader hunter: the selected shader's draws are skipped every other quarter second, so it blinks on screen. What it draws is
		// captured in the frames it is shown.
		const uint64_t hunted = _hunted.load(std::memory_order_relaxed);
		bool skip = false;
		if (hunted != 0 && st->ps == hunted && _blink.load(std::memory_order_relaxed))
		{
			const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
			skip = (ms / 250) % 2 == 1;
		}
		if (!skip)
		{
			if (_any_excluded.load(std::memory_order_relaxed))
				capture_ui_draw(cmd, *st, capture_kind(st->vs, st->ps));
			if (hunted != 0)
				hunt_track(cmd, *st, st->ps == hunted);
		}
		return skip;
	}

	void ShaderTracker::capture_ui_draw(command_list *cmd, const CommandState &st, int kind)
	{
		const bool excluded = kind != 0;
		if (!st.target_is_screen)
			return;
		std::lock_guard<std::mutex> lock(_snapshot_mutex);
		if (_device == nullptr || _width == 0)
			return;
		if (_before_ui != nullptr)
		{
			// Pixel-shader add-on: the effects render into the screen right before the first UI draw (ReShade then skips its own run
			// at present), so the UI is drawn on top of the finished picture. Fog is the compute add-on's feature.
			if (kind == 1 && !_before_ui_ran && st.render_pass < 0 && st.target_view.handle)
			{
				_before_ui_ran = true;
				_before_ui(_before_ui_user, cmd, st.target_view);
			}
			return;
		}
		if (st.render_pass >= 0)
		{
			if (kind == 2)
			{
				if (_fog_pass_seen < 0)
					_fog_pass_seen = st.render_pass;      // taken in front of this pass from the next frame on (on_begin_render_pass)
				return;
			}
			if (excluded)
				_mask_note = "This shader draws inside a render pass and cannot be captured.";
			return;
		}
		if (_capture_count != 0)
		{
			UICapture &last = _captures[_capture_count - 1];
			if (!last.closed && last.commands == cmd && last.target == st.target)
			{
				if (excluded && last.fog == (kind == 2))
					return;                                   // the run goes on
				close_ui_capture(cmd);                        // another shader, or excluded draws of the other kind
			}
		}
		if (!excluded)
			return;
		if (_capture_count == _captures.size())
		{
			_mask_note = "Frame capture limit reached: some excluded draws were skipped.";
			return;
		}

		if (kind == 2 && _fog_pass_seen < 0)
			_fog_pass_seen = -2;                          // drawn outside a render pass: copied in front of the draw itself
		open_ui_capture(cmd, st.target, kind == 2);
	}

	bool ShaderTracker::open_ui_capture(command_list *cmd, resource target, bool fog)
	{
		UICapture &capture = _captures[_capture_count];
		const format typed = format_to_typeless(_device->get_resource_desc(target).texture.format);
		if (capture.format != format::unknown && capture.format != typed)
		{
			_mask_note = "This shader uses a different target format. Its capture was skipped.";
			return false;
		}
		capture.format = typed;
		for (size_t i = 0; i < capture.textures.size(); ++i)
		{
			if (!capture.textures[i].handle &&
				!_device->create_resource(resource_desc(_width, _height, 1, 1, typed, 1, memory_heap::default_,
					resource_usage::shader_resource | resource_usage::copy_dest), nullptr,
					resource_usage::shader_resource, &capture.textures[i]))
				return false;
			if (!capture.views[i].handle &&
				!_device->create_resource_view(capture.textures[i], resource_usage::shader_resource,
					resource_view_desc(format_to_default_typed(typed, 0), 0, 1, 0, 1), &capture.views[i]))
				return false;
		}
		capture.target = target;
		capture.commands = cmd;
		capture.closed = false;
		capture.fog = fog;
		capture.in_pass = false;
		copy_target(cmd, target, capture.textures[0]);
		++_capture_count;
		return true;
	}

	void ShaderTracker::close_ui_capture(command_list *cmd)
	{
		UICapture &capture = _captures[_capture_count - 1];
		copy_target(cmd, capture.target, capture.textures[1]);
		capture.closed = true;
	}

	void ShaderTracker::finish_ui_capture(command_list *cmd, resource_view render_target)
	{
		std::lock_guard<std::mutex> lock(_snapshot_mutex);
		if (_capture_count == 0 || !render_target.handle)
			return;
		UICapture &capture = _captures[_capture_count - 1];
		if (!capture.closed && capture.target == _device->get_resource_from_view(render_target))
			close_ui_capture(cmd);
	}

	void ShaderTracker::release_ui_captures()
	{
		for (UICapture &capture : _captures)
		{
			for (const resource_view view : capture.views)
				if (view.handle) _device->destroy_resource_view(view);
			for (const resource texture : capture.textures)
				if (texture.handle) _device->destroy_resource(texture);
			capture = {};
		}
		_capture_count = 0;
	}

	void ShaderTracker::copy_target(command_list *cmd, resource target, resource dst)
	{
		// The target is bound and being drawn to, so it is a render target now (the copy goes in front of the draw).
		const resource res[2] = { target, dst };
		const resource_usage before[2] = { resource_usage::render_target, resource_usage::shader_resource };
		const resource_usage during[2] = { resource_usage::copy_source, resource_usage::copy_dest };
		cmd->barrier(2, res, before, during);
		cmd->copy_texture_region(target, 0, nullptr, dst, 0, nullptr);
		cmd->barrier(2, res, during, before);
	}

	bool ShaderTracker::ensure_hunt_textures(resource target)
	{
		const format f = format_to_typeless(_device->get_resource_desc(target).texture.format);
		if (_hunt_tex[0].handle && _hunt_format == f)
			return true;
		release_hunt_textures();
		for (int i = 0; i < 2; ++i)
		{
			if (!_device->create_resource(resource_desc(_width, _height, 1, 1, f, 1, memory_heap::default_, resource_usage::shader_resource | resource_usage::copy_dest),
					nullptr, resource_usage::shader_resource, &_hunt_tex[i]) ||
				!_device->create_resource_view(_hunt_tex[i], resource_usage::shader_resource, resource_view_desc(format_to_default_typed(f, 0), 0, 1, 0, 1), &_hunt_srv[i]))
			{
				release_hunt_textures();
				return false;
			}
		}
		_hunt_format = f;
		return true;
	}

	void ShaderTracker::release_hunt_textures()
	{
		// Callers hold _snapshot_mutex. Only made while hunting, released with the screen size (a resize waits for the GPU first).
		if (_device != nullptr)
			for (int i = 0; i < 2; ++i)
			{
				if (_hunt_srv[i].handle) _device->destroy_resource_view(_hunt_srv[i]);
				if (_hunt_tex[i].handle) _device->destroy_resource(_hunt_tex[i]);
			}
		_hunt_tex[0] = _hunt_tex[1] = {};
		_hunt_srv[0] = _hunt_srv[1] = {};
		_hunt_format = format::unknown;
		_hunt_state = 0;
	}

	void ShaderTracker::hunt_track(command_list *cmd, const CommandState &st, bool is_hunted)
	{
		// Before: the target right before the hunted shader's first draw of the frame. After: the same target right before the next draw
		// of another shader on it, in the same command list (the order of draws in one list is the order they run in). Their difference is
		// what the hunted shader drew.
		std::lock_guard<std::mutex> lock(_snapshot_mutex);
		if (_device == nullptr || _width == 0)
			return;
		if (is_hunted)
		{
			if (!st.target_is_screen)
			{
				_hunt_offscreen = true;
				return;
			}
			if (st.render_pass >= 0)
			{
				_hunt_in_render_pass = true;                   // no copies inside a render pass
				return;
			}
			if (_hunt_state == 0)
			{
				if (!ensure_hunt_textures(st.target))
					return;
				copy_target(cmd, st.target, _hunt_tex[0]);
				_hunt_state = 1;
				_hunt_cmd = cmd;
				_hunt_target = st.target;
			}
			else if (_hunt_state == 2)
			{
				_hunt_interleaved = true;
			}
		}
		else if (_hunt_state == 1 && cmd == _hunt_cmd && st.target.handle == _hunt_target.handle && st.render_pass < 0)
		{
			copy_target(cmd, st.target, _hunt_tex[1]);
			_hunt_state = 2;
		}
	}

	HuntCapture ShaderTracker::hunt_capture(uint32_t width, uint32_t height)
	{
		std::lock_guard<std::mutex> lock(_snapshot_mutex);
		HuntCapture h;
		h.shader = _hunted.load();
		if (h.shader == 0)
			return h;
		h.offscreen = _hunt_offscreen && _hunt_state == 0;
		h.interleaved = _hunt_interleaved;
		h.in_render_pass = _hunt_in_render_pass && _hunt_state == 0;
		if (_hunt_state >= 1 && width == _width && height == _height)
		{
			h.drawn = true;
			h.before = _hunt_srv[0];
			h.after = _hunt_state == 2 ? _hunt_srv[1] : resource_view{};
		}
		return h;
	}

	bool ShaderTracker::end_frame_and_was_generated()
	{
		const uint32_t work = _work_3d.exchange(0);
		bool generated = false;
		if (work > 0)
		{
			_seen_3d = true;
			_frames_without_3d = 0;
		}
		else if (_seen_3d)
		{
			// Frame generators insert at most three frames per rendered one; more frames without 3D work are a menu or a loading
			// screen, which the effect must keep processing.
			++_frames_without_3d;
			generated = _fg_guard && _frames_without_3d <= 3;
		}
		_last_generated = generated;
		return generated;
	}

	void ShaderTracker::on_resize(uint32_t width, uint32_t height)
	{
		std::lock_guard<std::mutex> lock(_snapshot_mutex);
		if (_width == width && _height == height)
			return;
		_width = width;
		_height = height;
		if (_device != nullptr)
			release_ui_captures();
		release_hunt_textures();
	}

	UICaptures ShaderTracker::ui_captures(uint32_t width, uint32_t height) const
	{
		std::lock_guard<std::mutex> lock(_snapshot_mutex);
		UICaptures result = {};
		if (width == _width && height == _height)
			for (size_t i = 0; i < _capture_count; ++i)
				if (_captures[i].closed)
				{
					result[i].views = _captures[i].views;
					result[i].before = _captures[i].textures[0];
					result[i].format = _captures[i].format;
					result[i].fog = _captures[i].fog;
				}
		return result;
	}

	void ShaderTracker::end_effects_frame()
	{
		// After the effects of the frame: the next frame's draws start a new capture.
		{
			std::lock_guard<std::mutex> lock(_snapshot_mutex);
			_capture_count = 0;
			_mask_note.clear();
		}
		_render_pass_index.store(0);
		{
			std::lock_guard<std::mutex> lock(_snapshot_mutex);
			_before_ui_ran_last.store(_before_ui_ran);
			_before_ui_ran = false;
			_fog_pass.store(_fog_pass_seen >= 0 ? _fog_pass_seen : -1);
			_fog_pass_seen = -1;
		}
		const uint64_t draws = std::max<uint64_t>(_draw_index.exchange(0), 1);
		if (_analysis.load(std::memory_order_relaxed))
		{
			std::lock_guard<std::mutex> lock(_stats_mutex);
			for (auto &[hash, c] : _stats)
				if (c.seen_frame == _frame)
					c.position = std::min(1.0f, static_cast<float>(c.last_index + 1) / static_cast<float>(draws));
		}
		{
			std::lock_guard<std::mutex> lock(_snapshot_mutex);
			_hunt_state = 0;
			_hunt_cmd = nullptr;
			_hunt_target = {};
			_hunt_offscreen = _hunt_interleaved = _hunt_in_render_pass = false;
		}
		++_frame;
	}

	bool ShaderTracker::excluding() const
	{
		return _any_ui.load();
	}

	ExclusionSet ShaderTracker::exclusions() const
	{
		return *_set.load();
	}

	void ShaderTracker::set_exclusions(const ExclusionSet &set)
	{
		std::lock_guard<std::mutex> lock(_set_mutex);
		_set.store(std::make_shared<const ExclusionSet>(set));
		_any_ui.store(!set.pixel.empty() || !set.vertex.empty());
		_any_fog.store(!set.fog.empty());
		_any_excluded.store(!set.empty());
	}

	void ShaderTracker::set_fog(uint64_t ps_hash, bool on, const std::string &label)
	{
		ExclusionSet s = exclusions();
		if (on)
		{
			s.pixel.erase(ps_hash);                   // a layer is fog or UI, not both
			std::string &l = s.fog[ps_hash];
			if (!label.empty() || l.empty())
				l = label;
		}
		else
			s.fog.erase(ps_hash);
		set_exclusions(s);
	}

	void ShaderTracker::exclude(uint64_t hash, bool pixel, bool on, const std::string &label)
	{
		ExclusionSet s = exclusions();
		auto &m = pixel ? s.pixel : s.vertex;
		if (on)
		{
			if (pixel)
				s.fog.erase(hash);                    // a layer is fog or UI, not both
			std::string &l = m[hash];
			if (!label.empty() || l.empty())
				l = label;
		}
		else
		{
			m.erase(hash);
			if (pixel)
				s.fog.erase(hash);
		}
		set_exclusions(s);
	}

	void ShaderTracker::set_label(uint64_t hash, bool pixel, const std::string &label)
	{
		ExclusionSet s = exclusions();
		auto &m = !pixel ? s.vertex : s.pixel.count(hash) ? s.pixel : s.fog;
		const auto it = m.find(hash);
		if (it != m.end())
		{
			it->second = label;
			set_exclusions(s);
		}
	}

	void ShaderTracker::set_analysis(bool on)
	{
		_analysis.store(on);
	}

	void ShaderTracker::reset_candidates()
	{
		std::lock_guard<std::mutex> lock(_stats_mutex);
		_stats.clear();
	}

	std::vector<ShaderCandidate> ShaderTracker::candidates() const
	{
		std::vector<ShaderCandidate> out;
		{
			std::lock_guard<std::mutex> lock(_stats_mutex);
			out.reserve(_stats.size());
			for (const auto &[h, c] : _stats)
				out.push_back(c);
		}
		// Frame order, the last drawing first (UI is drawn last). Shaders drawing now come before ones last seen more than a second
		// (about) ago, which are listed by how recently they drew.
		const uint64_t now = _frame;
		for (ShaderCandidate &c : out)
			c.frames_ago = c.seen_frame == UINT64_MAX ? UINT64_MAX : now - std::min(now, c.seen_frame);
		std::sort(out.begin(), out.end(), [](const ShaderCandidate &a, const ShaderCandidate &b) {
			const bool ra = a.frames_ago <= 60, rb = b.frames_ago <= 60;
			if (ra != rb) return ra;
			if (!ra && a.frames_ago != b.frames_ago) return a.frames_ago < b.frames_ago;
			if (a.position != b.position) return a.position > b.position;
			return a.ps < b.ps;
		});
		return out;
	}

	uint64_t ShaderTracker::shaders_seen() const
	{
		std::shared_lock<std::shared_mutex> lock(_pipelines_mutex);
		return _pipelines.size();
	}

	std::string ShaderTracker::mask_note() const
	{
		std::lock_guard<std::mutex> lock(_snapshot_mutex);
		return _mask_note;
	}
}

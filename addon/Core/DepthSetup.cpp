// CRCGI add-ons: Automatic Depth Setup (see DepthSetup.hpp).
#include "DepthSetup.hpp"
#include "EffectDefinitions.hpp"
#include "../UI/Widgets.hpp"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>

using namespace reshade::api;

namespace crcgi
{
	namespace
	{
		constexpr const char *kReversed = "RESHADE_DEPTH_INPUT_IS_REVERSED";
		constexpr const char *kUpsideDown = "RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN";
		constexpr const char *kFarPlane = "RESHADE_DEPTH_LINEARIZATION_FAR_PLANE";
		constexpr const char *kReference = "DepthTolReference";

		std::string number(double v)
		{
			char b[32];
			std::snprintf(b, sizeof(b), "%.6g", v);
			return b;
		}
		double definition(effect_runtime *runtime, const char *effect, const char *name, double fallback)
		{
			std::string value;
			return effective_definition(runtime, effect, name, value) ? std::atof(value.c_str()) : fallback;
		}
	}

	void DepthSetup::release()
	{
		if (_device != nullptr && _readback.handle)
			_device->destroy_resource(_readback);
		_readback = {};
		_width = _height = 0;
		_pending = false;
	}

	void DepthSetup::on_destroy_device(device *dev)
	{
		std::lock_guard<std::mutex> lock(_mutex);
		if (dev != _device)
			return;
		release();
		_device = nullptr;
		_state = State::idle;
	}

	void DepthSetup::start(const std::vector<const char *> &effects)
	{
		_effects.assign(effects.begin(), effects.end());
		_changes.clear();
		_pictures.clear();
		_frames = _waited = 0;
		_round = 0;
		_pending = false;
		_tried_reversing = false;
		_text.clear();
		_problem = false;
		_state = State::collecting;
	}

	void DepthSetup::finish(const std::string &text, bool problem)
	{
		_state = State::idle;
		_text = text;
		_problem = problem;
		_pictures.clear();
		release();
	}

	bool DepthSetup::copy(command_list *cmd, resource source, uint32_t width, uint32_t height)
	{
		const bool d3d11 = _device->get_api() == device_api::d3d11;
		if (_width != width || _height != height)
		{
			release();
			_row_bytes = (width * 4 + 255) / 256 * 256;          // Direct3D 12's row alignment; the other APIs take any multiple of a texel
			const resource_desc desc = d3d11 ?
				resource_desc(width, height, 1, 1, format::r32_float, 1, memory_heap::readback, resource_usage::copy_dest) :
				resource_desc(static_cast<uint64_t>(_row_bytes) * height, memory_heap::readback, resource_usage::copy_dest);
			if (!_device->create_resource(desc, nullptr, resource_usage::copy_dest, &_readback))
			{
				_readback = {};
				return false;
			}
			_width = width;
			_height = height;
		}
		cmd->barrier(source, resource_usage::shader_resource, resource_usage::copy_source);
		if (d3d11)
			cmd->copy_texture_region(source, 0, nullptr, _readback, 0, nullptr);
		else
			cmd->copy_texture_to_buffer(source, 0, nullptr, _readback, 0, _row_bytes / 4, height);
		cmd->barrier(source, resource_usage::copy_source, resource_usage::shader_resource);
		return true;
	}

	bool DepthSetup::read()
	{
		const bool d3d11 = _device->get_api() == device_api::d3d11;
		const uint8_t *data = nullptr;
		size_t pitch = _row_bytes;
		subresource_data mapped = {};
		void *buffer = nullptr;
		if (d3d11)
		{
			if (_device->map_texture_region(_readback, 0, nullptr, map_access::read_only, &mapped))
			{
				data = static_cast<const uint8_t *>(mapped.data);
				pitch = mapped.row_pitch;
			}
		}
		else if (_device->map_buffer_region(_readback, 0, static_cast<uint64_t>(_row_bytes) * _height, map_access::read_only, &buffer))
			data = static_cast<const uint8_t *>(buffer);
		if (data == nullptr)
			return false;
		depth::DepthPicture p;
		p.width = _width;
		p.height = _height;
		p.z.resize(static_cast<size_t>(_width) * _height);
		for (uint32_t y = 0; y < _height; ++y)
			std::memcpy(p.z.data() + static_cast<size_t>(y) * _width, data + y * pitch, static_cast<size_t>(_width) * 4);
		if (d3d11)
			_device->unmap_texture_region(_readback, 0);
		else
			_device->unmap_buffer_region(_readback);
		_pictures.push_back(std::move(p));
		return true;
	}

	void DepthSetup::on_finish_effects(effect_runtime *runtime, command_list *cmd, resource_view depth)
	{
		std::lock_guard<std::mutex> lock(_mutex);
		if (_state == State::idle)
			return;
		if (++_waited > kGiveUp)
		{
			finish("No depth to read: the effect does not run, or it has nothing to do (GI Intensity and Occlusion Amount at 0).", true);
			return;
		}
		if (!depth.handle)
			return;                                      // reloading, or the effect is off
		device *dev = runtime->get_device();
		if (_device != dev)
		{
			release();
			_device = dev;
		}
		++_frames;
		if (_state == State::settling)
		{
			if (_frames < kSettle)
				return;
			_state = State::collecting;
			_frames = 0;
		}
		if (_pending)
		{
			if (_frames - _copied_at < kDelay)
				return;
			_pending = false;
			if (!read())
			{
				finish("The depth could not be read back from the GPU.", true);
				return;
			}
			if (_pictures.size() >= kPictures)
				evaluate(runtime);
			return;
		}
		if (_frames % kSpacing != 1)
			return;
		const resource source = dev->get_resource_from_view(depth);
		const resource_desc desc = dev->get_resource_desc(source);
		if (format_to_default_typed(desc.texture.format, 0) != format::r32_float || !copy(cmd, source, desc.texture.width, desc.texture.height))
		{
			finish("The depth could not be copied from the GPU.", true);
			return;
		}
		_pending = true;
		_copied_at = _frames;
	}

	void DepthSetup::set_definition(effect_runtime *runtime, const char *name, int fallback, const std::string &value)
	{
		for (const std::string &effect : _effects)
		{
			const std::string before = number(definition(runtime, effect.c_str(), name, fallback));
			runtime->set_preprocessor_definition_for_effect(effect.c_str(), name, value.c_str());
			Change *known = nullptr;
			for (Change &c : _changes)
				if (c.effect == effect && c.name == name)
					known = &c;
			if (known)
				known->after = value;
			else
				_changes.push_back({ effect, name, before, value });
		}
	}

	void DepthSetup::reload(effect_runtime *runtime)
	{
		runtime->save_current_preset();
		for (const std::string &effect : _effects)
			runtime->reload_effect_next_frame(effect.c_str());
		_pictures.clear();
		_frames = _waited = 0;
		_pending = false;
		++_round;
		_state = State::settling;
	}

	void DepthSetup::evaluate(effect_runtime *runtime)
	{
		const char *effect = _effects.front().c_str();
		const double far_plane = std::max(definition(runtime, effect, kFarPlane, 1000.0), 2.0);
		float fov = 60.0f;
		if (const effect_uniform_variable v = runtime->find_uniform_variable(effect, "FieldOfView"); v.handle != 0)
			runtime->get_uniform_value_float(v, &fov, 1);
		const depth::DepthFindings f = depth::analyse_depth(_pictures, static_cast<float>(far_plane), fov > 5.0f && fov < 170.0f ? fov : 60.0f);

		if (f.reversed && !_tried_reversing && _round < kRounds)
		{
			_tried_reversing = true;
			set_definition(runtime, kReversed, 1, definition(runtime, effect, kReversed, 1.0) != 0.0 ? "0" : "1");
			reload(runtime);
			return;
		}
		if (!f.usable)
		{
			// Neither way round shows a scene: put the definition back and say so.
			const bool changed = !_changes.empty();
			if (changed)
				undo(runtime);
			finish("No scene in the depth buffer. Stand in the game world (not a menu or a map) and check that ReShade's Generic Depth add-on has "
			       "picked a depth buffer, then try again. Nothing was changed.", true);
			return;
		}
		const bool flip = f.upside_down, plane = f.far_plane > 0.0f;
		if ((flip || plane) && _round < kRounds)
		{
			if (flip)
				set_definition(runtime, kUpsideDown, 0, definition(runtime, effect, kUpsideDown, 0.0) != 0.0 ? "0" : "1");
			if (plane)
				set_definition(runtime, kFarPlane, 1000, number(f.far_plane));
			reload(runtime);
			return;
		}

		// The definitions are right. The depth checks are written for a typical depth: move that when this scene is far from it.
		bool saved = false;
		if (f.typical_depth > 0.0f)
			for (const std::string &file : _effects)
				if (const effect_uniform_variable v = runtime->find_uniform_variable(file.c_str(), kReference); v.handle != 0)
				{
					float now = 0.0f;
					runtime->get_uniform_value_float(v, &now, 1);
					const float wanted = std::round(std::min(std::max(f.typical_depth, 0.001f), 1.0f) * 1000.0f) / 1000.0f;
					if (now > 0.0f && std::fabs(std::log(wanted / now)) <= std::log(2.5f))
						continue;
					runtime->set_uniform_value_float(v, wanted);
					_changes.push_back({ file, kReference, number(now), number(wanted) });
					saved = true;
				}
		if (saved)
			runtime->save_current_preset();
		std::string text;
		for (const Change &c : _changes)
			if (c.effect == _effects.front() && c.before != c.after)
				text += (text.empty() ? "" : "\n") + (c.name == kReference ? std::string("Tolerance Reference Depth") : c.name) + ": " + c.before + " -> " + c.after;
		if (text.empty())
			text = "The depth settings are right for this game: nothing was changed.";
		if (!f.far_plane_checked)
			text += "\nThe far plane could not be judged here (it needs floors, walls or other flat surfaces in view).";
		finish(text, false);
	}

	void DepthSetup::undo(effect_runtime *runtime)
	{
		bool definitions = false;
		for (const Change &c : _changes)
		{
			if (c.name == kReference)
			{
				if (const effect_uniform_variable v = runtime->find_uniform_variable(c.effect.c_str(), kReference); v.handle != 0)
					runtime->set_uniform_value_float(v, static_cast<float>(std::atof(c.before.c_str())));
			}
			else
			{
				runtime->set_preprocessor_definition_for_effect(c.effect.c_str(), c.name.c_str(), c.before.c_str());
				definitions = true;
			}
		}
		runtime->save_current_preset();
		if (definitions)
			for (const std::string &effect : _effects)
				runtime->reload_effect_next_frame(effect.c_str());
		_changes.clear();
	}

	void DepthSetup::draw(effect_runtime *runtime, const std::vector<const char *> &effects)
	{
		std::lock_guard<std::mutex> lock(_mutex);
		if (_state != State::idle)
		{
			ImGui::TextUnformatted(_state == State::settling ? "Automatic depth setup: checking the change..." : "Automatic depth setup: reading the depth buffer...");
			ImGui::SameLine();
			if (ImGui::SmallButton("Stop"))
				finish(_changes.empty() ? "Stopped." : "Stopped. What was changed so far stays; Undo puts it back.", false);
			return;
		}
		if (ImGui::Button("Automatic Depth Tolerances and Detection") && !effects.empty())
			start(effects);
		help("Reads the game's depth as the effect sees it and corrects ReShade's depth settings where they are wrong: a reversed or upside "
		     "down depth buffer, a far plane that bends the distance (floors and walls then no longer meet at right angles), and the depth "
		     "the depth checks are written for. Only what is wrong is changed, for this effect only, and saved in the current preset. "
		     "Stand in the game world with some floor and walls in view, not in a menu.");
		if (!_changes.empty())
		{
			ImGui::SameLine();
			if (ImGui::Button("Undo"))
			{
				undo(runtime);
				_text = "The depth settings are back as they were.";
				_problem = false;
			}
		}
		if (_text.empty())
			return;
		if (_problem)
			ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "%s", _text.c_str());
		else
			ImGui::TextUnformatted(_text.c_str());
	}
}

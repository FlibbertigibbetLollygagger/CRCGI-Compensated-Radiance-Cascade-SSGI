// CRCGI add-ons: the depth buffer's orientation check (see DepthPolarity.hpp).
#include "DepthPolarity.hpp"
#include "EffectDefinitions.hpp"

#include "DepthSample.hpp"
#include <cstdlib>

using namespace reshade::api;

namespace crcgi
{
	namespace
	{
		constexpr uint64_t kInterval = 30;              // frames between copies
		constexpr uint64_t kDelay = 3;                  // frames before a copy is read
		constexpr uint32_t kNeeded = 20;                // readings of scenes with depth before a verdict

	}

	void DepthPolarityCheck::release()
	{
		if (_device != nullptr)
		{
			if (_buffer.handle)
				_device->destroy_resource(_buffer);
			for (resource r : _staging)
				if (r.handle)
					_device->destroy_resource(r);
		}
		_buffer = {};
		_staging = {};
		_slot_pending = {};
		_device = nullptr;
		std::lock_guard<std::mutex> lock(_mutex);
		_readings = _upside_down = _reversed = 0;
		_verdict = Verdict::unknown;
	}

	void DepthPolarityCheck::on_destroy_device(device *dev)
	{
		if (dev == _device)
			release();
	}

	void DepthPolarityCheck::on_finish_effects(effect_runtime *runtime, command_list *cmd, const char *effect, const char *texture)
	{
		device *dev = runtime->get_device();
		if (_device != dev)
		{
			release();
			_device = dev;
			_d3d11 = dev->get_api() == device_api::d3d11;
			_failed = false;
		}
		if (_failed)
			return;
		++_frame;
		read(dev);
		if (_frame % kInterval != 0)
			return;
		const effect_texture_variable var = runtime->find_texture_variable(effect, texture);
		if (var.handle == 0)
			return;
		resource_view srv = {}, srv_srgb = {};
		runtime->get_texture_binding(var, &srv, &srv_srgb);
		if (!srv.handle)
			return;
		const resource src = dev->get_resource_from_view(srv);
		if (!src.handle)
			return;
		const resource_desc desc = dev->get_resource_desc(src);
		if (desc.texture.width != 1 || desc.texture.height != 1 || desc.texture.format != format::r16g16b16a16_float)
			return;
		if (_slot_pending[_next])
			return;                                      // every slot still waits to be read
		if (_d3d11)
		{
			if (!_staging[_next].handle &&
				!dev->create_resource(resource_desc(1, 1, 1, 1, format::r16g16b16a16_float, 1, memory_heap::readback, resource_usage::copy_dest),
					nullptr, resource_usage::copy_dest, &_staging[_next]))
			{
				_failed = true;
				return;
			}
		}
		else if (!_buffer.handle &&
			!dev->create_resource(resource_desc(kSlots * kStride, memory_heap::readback, resource_usage::copy_dest), nullptr, resource_usage::copy_dest, &_buffer))
		{
			_failed = true;
			return;
		}
		cmd->barrier(src, resource_usage::shader_resource, resource_usage::copy_source);
		if (_d3d11)
			cmd->copy_texture_region(src, 0, nullptr, _staging[_next], 0, nullptr);
		else
			cmd->copy_texture_to_buffer(src, 0, nullptr, _buffer, _next * kStride, 0, 0);
		cmd->barrier(src, resource_usage::copy_source, resource_usage::shader_resource);
		_slot_pending[_next] = true;
		_slot_frame[_next] = _frame;
		_next = (_next + 1) % kSlots;
	}

	void DepthPolarityCheck::read(device *dev)
	{
		for (uint32_t i = 0; i < kSlots; ++i)
		{
			if (!_slot_pending[i] || _frame < _slot_frame[i] + kDelay)
				continue;
			uint16_t v[4] = {};
			bool ok = false;
			if (_d3d11)
			{
				subresource_data data = {};
				if (dev->map_texture_region(_staging[i], 0, nullptr, map_access::read_only, &data) && data.data != nullptr)
				{
					std::memcpy(v, data.data, sizeof(v));
					dev->unmap_texture_region(_staging[i], 0);
					ok = true;
				}
			}
			else
			{
				void *data = nullptr;
				if (dev->map_buffer_region(_buffer, i * kStride, sizeof(v), map_access::read_only, &data) && data != nullptr)
				{
					std::memcpy(v, data, sizeof(v));
					dev->unmap_buffer_region(_buffer);
					ok = true;
				}
			}
			_slot_pending[i] = false;
			if (ok && _slot_frame[i] > _ignore_through)
				add(depth::half_to_float(v[3]), depth::half_to_float(v[1]));
		}
	}

	void DepthPolarityCheck::add(float polarity, float depth_range)
	{
		if (!depth::valid(polarity, depth_range))
			return;                                      // a flat picture (menu, map) or no statistics yet tells nothing
		std::lock_guard<std::mutex> lock(_mutex);
		const bool reversed = depth::reversed(polarity);
		const float top_minus_bottom = reversed ? polarity - 2.0f : polarity;
		++_readings;
		_reversed += reversed ? 1 : 0;
		_upside_down += (!reversed && top_minus_bottom < -0.05f) ? 1 : 0;
		if (_readings >= 120)
		{
			_readings /= 2;
			_reversed /= 2;
			_upside_down /= 2;
		}
		if (_readings < kNeeded)
			return;
		const float r = static_cast<float>(_reversed) / _readings, u = static_cast<float>(_upside_down) / _readings;
		if (r > 0.7f)
			_verdict = Verdict::reversed;
		else if (u > 0.7f)
			_verdict = Verdict::upside_down;
		else if (r < 0.3f && u < 0.3f)
			_verdict = Verdict::ok;
		else
			_verdict = Verdict::unknown;
	}

	DepthPolarityCheck::Verdict DepthPolarityCheck::verdict() const
	{
		std::lock_guard<std::mutex> lock(_mutex);
		return _verdict;
	}

	void DepthPolarityCheck::draw(effect_runtime *runtime, const char *effect)
	{
		const Verdict v = verdict();
		if (v != Verdict::reversed && v != Verdict::upside_down)
			return;
		const char *name = v == Verdict::reversed ? "RESHADE_DEPTH_INPUT_IS_REVERSED" : "RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN";
		ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), v == Verdict::reversed ?
			"The depth buffer looks reversed: much of the screen sits at depth 0 (the sky reads as nearest)." :
			"The depth buffer looks upside down: the far distance is at the bottom of the screen and the ground at the top.");
		std::string value;
		const bool on = effective_definition(runtime, effect, name, value) ? std::atoi(value.c_str()) != 0 : v == Verdict::reversed;
		const std::string label = std::string("Fix: set ") + name + " = " + (on ? "0" : "1");
		if (ImGui::Button(label.c_str()))
		{
			runtime->set_preprocessor_definition_for_effect(effect, name, on ? "0" : "1");
			runtime->save_current_preset();
			runtime->reload_effect_next_frame(effect);
			_ignore_through = _frame;
			std::lock_guard<std::mutex> lock(_mutex);
			_readings = _reversed = _upside_down = 0;
			_verdict = Verdict::unknown;
		}
		if (ImGui::IsItemHovered())
			ImGui::SetTooltip("Saves this effect's definition in the current preset and reloads it. Verify with Debug View > Linear Depth.");
	}
}

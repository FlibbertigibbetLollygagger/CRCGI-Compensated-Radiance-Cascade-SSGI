// CRCGI add-ons: the depth buffer's orientation check (both add-ons).
//
// The effect's screen statistics (CRCGIV40_Lum, alpha) hold the mean depth of the top third of the screen minus the bottom third's, plus 2
// when much of the screen sits at depth 0. A 1 x 1 copy of it is read back three frames later, once every
// 30 frames, and a verdict is formed over many readings of scenes with depth: the sky and the distance at the bottom of the screen
// means RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN is set the wrong way, much of the screen at depth 0 means RESHADE_DEPTH_INPUT_IS_REVERSED is.
// The fix is one click (this effect only, saved in the current preset); nothing is changed without it.
#pragma once

#include <imgui.h>
#include <reshade.hpp>

#include <array>
#include <cstdint>
#include <mutex>
#include <string>

namespace crcgi
{
	class DepthPolarityCheck
	{
	public:
		enum class Verdict { unknown, ok, reversed, upside_down };

		// After the effects of a frame: copies the statistics texel of 'effect' (texture variable 'texture') now and then.
		void on_finish_effects(reshade::api::effect_runtime *runtime, reshade::api::command_list *cmd, const char *effect, const char *texture);
		void on_destroy_device(reshade::api::device *device);

		Verdict verdict() const;
		// A warning line and the one-click fix, only when a verdict says the setting is wrong. Reload this effect after the fix.
		void draw(reshade::api::effect_runtime *runtime, const char *effect);

	private:
		void release();
		void read(reshade::api::device *device);
		void add(float polarity, float depth_range);

		static constexpr uint32_t kSlots = 3;
		static constexpr uint64_t kStride = 512;         // bytes per slot in the readback buffer (row pitch alignment on every API)
		reshade::api::device *_device = nullptr;
		bool _d3d11 = false;
		reshade::api::resource _buffer = {};            // DirectX 12, Vulkan, OpenGL
		std::array<reshade::api::resource, kSlots> _staging = {};   // DirectX 11 (it cannot copy a texture into a buffer)
		std::array<uint64_t, kSlots> _slot_frame = {};
		std::array<bool, kSlots> _slot_pending = {};
		uint32_t _next = 0;
		uint64_t _frame = 0, _ignore_through = 0;
		bool _failed = false;

		mutable std::mutex _mutex;
		uint32_t _readings = 0, _upside_down = 0, _reversed = 0;
		Verdict _verdict = Verdict::unknown;
	};
}

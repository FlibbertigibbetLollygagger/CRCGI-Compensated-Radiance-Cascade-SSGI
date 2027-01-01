// CRCGI add-ons: Automatic Depth Setup, one button at the top of the Quality Presets (both add-ons).
//
// A click reads the effect's own linear depth (CRCGIV50_GeoZ) back a few times over about a second, works out what is wrong with ReShade's
// depth definitions (DepthAnalysis.hpp) and changes only that, for this effect only, saved in the current preset:
//   RESHADE_DEPTH_INPUT_IS_REVERSED, _IS_UPSIDE_DOWN, RESHADE_DEPTH_LINEARIZATION_FAR_PLANE   the effect reloads, then it checks again
//   DepthTolReference (Tolerance Reference Depth)                                            when the scene's depth is far from it
// Nothing runs and nothing is read back unless the button was pressed. Undo puts the old values back.
#pragma once

#include "DepthAnalysis.hpp"

#include <imgui.h>
#include <reshade.hpp>

#include <array>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

namespace crcgi
{
	class DepthSetup
	{
	public:
		// After the effects of a frame. 'depth': the effect's linear depth (R32F), empty in a frame the effect did not run.
		void on_finish_effects(reshade::api::effect_runtime *runtime, reshade::api::command_list *cmd, reshade::api::resource_view depth);
		void on_destroy_device(reshade::api::device *device);

		// The button, its progress and what the last click did. 'effects': the files the definitions are set for, the one that owns
		// 'depth' first.
		void draw(reshade::api::effect_runtime *runtime, const std::vector<const char *> &effects);

	private:
		enum class State { idle, settling, collecting };
		struct Change { std::string effect, name, before, after; };

		void start(const std::vector<const char *> &effects);
		void finish(const std::string &text, bool problem);
		void evaluate(reshade::api::effect_runtime *runtime);
		void set_definition(reshade::api::effect_runtime *runtime, const char *name, int fallback, const std::string &value);
		void reload(reshade::api::effect_runtime *runtime);
		void undo(reshade::api::effect_runtime *runtime);
		bool copy(reshade::api::command_list *cmd, reshade::api::resource source, uint32_t width, uint32_t height);
		bool read();
		void release();

		static constexpr uint32_t kPictures = 6;         // per verdict
		static constexpr uint32_t kSpacing = 10;         // frames between two pictures
		static constexpr uint32_t kDelay = 4;            // frames before a copy is read
		static constexpr uint32_t kSettle = 20;          // frames the effect runs after a reload before it is judged
		static constexpr uint32_t kGiveUp = 3600;        // frames without a usable depth before it stops
		static constexpr int kRounds = 4;                // reloads per click at most

		std::mutex _mutex;                               // the overlay and the effects may run on different threads
		State _state = State::idle;
		std::vector<std::string> _effects;
		std::vector<Change> _changes;
		std::vector<depth::DepthPicture> _pictures;
		uint32_t _frames = 0, _waited = 0;
		int _round = 0;
		bool _tried_reversing = false;
		std::string _text;
		bool _problem = false;

		reshade::api::device *_device = nullptr;
		reshade::api::resource _readback = {};           // Direct3D 11: a staging texture, otherwise a buffer
		uint32_t _width = 0, _height = 0, _row_bytes = 0;
		uint32_t _copied_at = 0;
		bool _pending = false;
	};
}

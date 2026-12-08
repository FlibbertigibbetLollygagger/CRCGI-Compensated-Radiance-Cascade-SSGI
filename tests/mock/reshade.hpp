// Stand-in for ReShade's reshade.hpp in the binding test: the real API headers (reshade_api.hpp), with the two functions of reshade.hpp
// the add-on's compute and tracker modules call (log::message, get_config_value) answered by the test instead of a ReShade module.
#pragma once

#include <reshade_api.hpp>
#include <string>
#include <vector>

namespace reshade
{
	namespace log
	{
		enum class level { error = 1, warning = 2, info = 3, debug = 4 };
		inline std::vector<std::pair<level, std::string>> &lines() { static std::vector<std::pair<level, std::string>> l; return l; }
		inline void message(level l, const char *text) { lines().emplace_back(l, text); }
	}

	inline bool get_config_value(api::effect_runtime *, const char *, const char *, char *, size_t *)
	{
		return false;
	}
}

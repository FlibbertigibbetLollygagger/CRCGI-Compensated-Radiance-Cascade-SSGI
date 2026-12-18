// CRCGI add-ons: the preprocessor definitions ReShade compiles an effect with.
#pragma once

#include <imgui.h>
#include <reshade.hpp>

#include <string>

namespace crcgi
{
	// A preprocessor definition as ReShade compiles the effect with it. ReShade keeps definitions in three scopes and compiles an effect
	// with all three, the first one found winning: the effect's own (its section of the preset), the preset's, then the global ones
	// (ReShade.ini). get_preprocessor_definition_for_effect with an effect name (it has a '.') searches the effect's scope only, so a
	// divisor set for the preset or globally reached the effect but not the add-on (v2.8: the kernels and textures kept the default
	// while the effect changed). Each scope is asked in ReShade's order. "PRESET" and "GLOBAL" select one scope in ReShade 6.x.
	inline bool effective_definition(reshade::api::effect_runtime *runtime, const char *effect, const char *name, std::string &value)
	{
		for (const char *scope : { effect, "PRESET", "GLOBAL" })
		{
			char buf[256] = "";
			size_t size = sizeof(buf);
			if (runtime->get_preprocessor_definition_for_effect(scope, name, buf, &size) && buf[0] != '\0')
			{
				value = buf;
				return true;
			}
		}
		return false;
	}
}

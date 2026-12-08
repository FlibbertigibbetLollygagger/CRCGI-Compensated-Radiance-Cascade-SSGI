// CRCGI Compute Offload: which graphics API the game itself uses, and whether a translation layer (DXVK) sits between it and the API
// ReShade hooks. DXVK runs Direct3D 8, 9, 10 and 11 on Vulkan; ReShade installed for Vulkan then sees a Vulkan device, and the add-on's
// compute path works for those games like for any Vulkan game.
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>

namespace crcgi
{
	struct ApiTranslation
	{
		std::string game_api;      // "Direct3D 9" ... or empty when no Direct3D runtime is loaded
		bool dxvk = false;         // that runtime is DXVK's (it translates to Vulkan)
	};

	// True if 'data' contains the marker DXVK's libraries carry in their read-only data ("DXVK_" setting names such as DXVK_HUD).
	bool contains_dxvk_marker(const uint8_t *data, size_t size);

	// Looks at the Direct3D runtimes loaded in this process (Windows only; elsewhere it reports none). Cheap enough to call once per device.
	ApiTranslation detect_api_translation();

	// One line for the overlay and the log, given the API ReShade reports for the device ("Vulkan", "Direct3D 9" ...).
	std::string describe_api_translation(const ApiTranslation &t, const std::string &reshade_api, bool compute_available);
}

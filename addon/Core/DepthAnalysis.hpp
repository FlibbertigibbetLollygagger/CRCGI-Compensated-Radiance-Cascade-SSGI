// CRCGI add-ons: what a depth picture says about ReShade's depth definitions (Automatic Depth Setup, see DepthSetup.hpp). Plain
// arithmetic on the effect's linear depth, no ReShade headers, so the tests run it on any OS.
//
// ReShade linearizes d (0 near, 1 far) as z = d / (F - d (F - 1)), F = RESHADE_DEPTH_LINEARIZATION_FAR_PLANE. That undoes the game's
// projection exactly when F is the game's far / near ratio. Whatever F was used, r = 1 - d comes back out of z, and
//   1 / eye depth  is proportional to  r + 1 / (F - 1).
// On a flat surface 1 / eye depth is linear across the screen, so r is too: every flat surface is a point g = (gx, gy, gz) with
// r = gx x + gy y + gz (x, y: the view ray at depth 1), and its normal is (gx, gy, gz + b), b = 1 / (F - 1). A wrong F tilts far
// surfaces more than near ones. The right one is where the most pairs of surfaces stand at right angles or are parallel, as floors,
// walls and boxes do; scenes without such surfaces give no verdict, and the setting stays as it is.
#pragma once

#include <cstdint>
#include <vector>

namespace crcgi::depth
{
	struct DepthPicture
	{
		uint32_t width = 0, height = 0;
		std::vector<float> z;                    // linear depth as the effect reads it, row by row from the top
	};

	struct DepthFindings
	{
		bool usable = false;                     // there is depth in the pictures at all
		bool reversed = false;                   // RESHADE_DEPTH_INPUT_IS_REVERSED is set the wrong way
		bool upside_down = false;                // RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN is set the wrong way
		float far_plane = 0.0f;                  // a clearly better RESHADE_DEPTH_LINEARIZATION_FAR_PLANE (0: the current one is right, or no verdict)
		bool far_plane_checked = false;          // enough flat surfaces were found to judge it
		float typical_depth = 0.0f;              // median linear depth of the surfaces, with the far plane above
	};

	// 'far_plane': the value the pictures were linearized with. 'vertical_fov': degrees (10 degrees off changes nothing here).
	DepthFindings analyse_depth(const std::vector<DepthPicture> &pictures, float far_plane, float vertical_fov);
}

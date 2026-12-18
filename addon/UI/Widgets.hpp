// CRCGI add-ons: small overlay pieces both add-ons use.
#pragma once

#include <imgui.h>
#include <reshade.hpp>

#include <algorithm>
#include <cstdint>

namespace crcgi
{
	// A (?) after the last item; its text in a tooltip wrapped to a readable width.
	inline void help(const char *text)
	{
		ImGui::SameLine();
		ImGui::TextDisabled("(?)");
		if (ImGui::IsItemHovered() && ImGui::BeginTooltip())
		{
			ImGui::PushTextWrapPos(ImGui::GetFontSize() * 34.0f);
			ImGui::TextUnformatted(text);
			ImGui::PopTextWrapPos();
			ImGui::EndTooltip();
		}
	}

	// One preview, fitted to the tab's width and at most max_height high. mode 0: the layer on a checkerboard (its alpha is what was
	// captured), 1: the picture with the mask tinted, 2: the mask in white on black.
	inline void preview_image(int mode, reshade::api::resource_view layer, reshade::api::resource_view picture, reshade::api::resource_view mask,
		uint32_t width, uint32_t height, float max_height)
	{
		const float avail = std::max(64.0f, ImGui::GetContentRegionAvail().x);
		float w = avail, h = avail * static_cast<float>(height) / static_cast<float>(std::max(width, 1u));
		if (h > max_height)
		{
			w *= max_height / h;
			h = max_height;
		}
		const ImVec2 a = ImGui::GetCursorScreenPos(), b(a.x + w, a.y + h);
		ImDrawList *dl = ImGui::GetWindowDrawList();
		switch (mode)
		{
		case 0:
		{
			const float cell = 10.0f;
			dl->AddRectFilled(a, b, IM_COL32(58, 58, 58, 255));
			for (float y = a.y; y < b.y; y += cell)
				for (float x = a.x + ((static_cast<int>((y - a.y) / cell) & 1) ? cell : 0.0f); x < b.x; x += 2.0f * cell)
					dl->AddRectFilled(ImVec2(x, y), ImVec2(std::min(x + cell, b.x), std::min(y + cell, b.y)), IM_COL32(92, 92, 92, 255));
			dl->AddImage(ImTextureRef(layer.handle), a, b);
			break;
		}
		case 1:
			dl->AddImage(ImTextureRef(picture.handle), a, b);
			dl->AddImage(ImTextureRef(mask.handle), a, b, ImVec2(0, 0), ImVec2(1, 1), IM_COL32(255, 0, 200, 150));
			break;
		default:
			dl->AddRectFilled(a, b, IM_COL32(0, 0, 0, 255));
			dl->AddImage(ImTextureRef(mask.handle), a, b);
			break;
		}
		dl->AddRect(a, b, IM_COL32(110, 110, 110, 255));
		ImGui::Dummy(ImVec2(w, h));
	}

	// "x % of the screen" / empty, from the texels counted on the GPU (-1: not read back yet).
	inline void coverage_line(const char *what, int64_t texels, uint32_t total)
	{
		if (texels < 0 || total == 0)
			ImGui::TextDisabled("%s: measuring...", what);
		else if (texels == 0)
			ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "%s: empty (no pixel captured)", what);
		else
			ImGui::Text("%s: %.2f %% of the screen", what, 100.0 * static_cast<double>(texels) / total);
	}

	// An image fitted to the tab's width, at most max_height high, with the source's aspect.
	inline void fitted_image(reshade::api::resource_view view, uint32_t source_width, uint32_t source_height, float max_height)
	{
		const float avail = std::max(64.0f, ImGui::GetContentRegionAvail().x);
		const float aspect = static_cast<float>(std::max(source_height, 1u)) / static_cast<float>(std::max(source_width, 1u));
		float w = avail, h = avail * aspect;
		if (h > max_height)
		{
			w *= max_height / h;
			h = max_height;
		}
		ImGui::Image(ImTextureRef(view.handle), ImVec2(w, h));
	}

	// Fullscreen view (For Nerds): the same image as the preview, stretched over the whole game picture, under ReShade's own windows.
	inline void fullscreen_image(reshade::api::resource_view view)
	{
		if (!view.handle)
			return;
		const ImVec2 size = ImGui::GetIO().DisplaySize;
		ImGui::GetBackgroundDrawList()->AddImage(ImTextureRef(view.handle), ImVec2(0, 0), size);
	}
}

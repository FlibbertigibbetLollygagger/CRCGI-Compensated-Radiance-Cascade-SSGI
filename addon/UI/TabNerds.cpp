// CRCGI Compute Offload: the For Nerds tab.
#include "NerdsInfo.hpp"
#include "OverlayUI.hpp"
#include "QualitySettings.hpp"
#include "Widgets.hpp"

#include <algorithm>
#include <map>
#include <string_view>

using namespace reshade::api;

namespace crcgi
{
	// ------------------------------------------------------------------------------------------------------------------------------
	// For Nerds: the pipeline as a GPU profiler shows it
	// ------------------------------------------------------------------------------------------------------------------------------

	namespace
	{
		ImU32 stage_colour(const char *stage)
		{
			const std::string_view s(stage ? stage : "");
			if (s == "Geometry" || s == "Motion" || s == "Field of view") return IM_COL32(90, 160, 230, 255);
			if (s == "Radiance cascades") return IM_COL32(240, 170, 60, 255);
			if (s == "GI" || s == "Multibounce" || s == "Brightness") return IM_COL32(230, 110, 70, 255);
			if (s == "Occlusion (CTAO)") return IM_COL32(150, 110, 220, 255);
			if (s == "Sky" || s == "Off-screen canvas") return IM_COL32(90, 200, 170, 255);
			if (s == "Composite" || s == "Tonemapper") return IM_COL32(200, 200, 200, 255);
			return IM_COL32(150, 150, 150, 255);
		}
	}

	void OverlayUI::tab_nerds(effect_runtime *runtime)
	{
		control_level_panel(runtime, { kComputeTarget });
		ImGui::Separator();
		const std::vector<PassInfo> passes = _compute.pass_info();
		const GpuTiming t = _compute.timing();
		if (passes.empty())
		{
			const std::string why = _compute.why_not_running();
			ImGui::TextColored(ImVec4(1.0f, 0.7f, 0.25f, 1.0f), "No passes yet%s%s", why.empty() ? "" : ": CRCGI v4.0 does not run: ", why.c_str());
			return;
		}
		std::map<std::string, double> ms;
		double max_ms = 0.0;
		for (const GpuTiming::Stage &s : t.stages)
		{
			ms[s.name] = s.ms;
			max_ms = std::max(max_ms, s.ms);
		}
		ImGui::Text("GPU time %.2f ms (average)  |  %zu passes, %zu ran last frame", t.total_ms, passes.size(),
			static_cast<size_t>(std::count_if(passes.begin(), passes.end(), [](const PassInfo &p) { return p.ran; })));
		help("Every pass of the effect in the order the add-on dispatches it, with its GPU time (timestamps around each pass, averaged; "
		     "with Group Independent Passes overlapping passes share time). Greyed passes did not run last frame: their module is off "
		     "(a master slider at 0), their switch or setting removes them, or a fused pass does their work. Click a pass to see what "
		     "it computes and to look at its outputs as they are right after it ran. The composite and the edge anti-aliasing run "
		     "afterwards in the effect itself (pixel shaders).");

		if (ImGui::BeginTable("nerds_passes", 6, ImGuiTableFlags_Borders | ImGuiTableFlags_RowBg | ImGuiTableFlags_ScrollY | ImGuiTableFlags_Resizable,
				ImVec2(0, 300)))
		{
			ImGui::TableSetupScrollFreeze(0, 1);
			ImGui::TableSetupColumn("#", ImGuiTableColumnFlags_WidthFixed, 24.0f);
			ImGui::TableSetupColumn("Pass", ImGuiTableColumnFlags_WidthFixed, 130.0f);
			ImGui::TableSetupColumn("Stage", ImGuiTableColumnFlags_WidthFixed, 120.0f);
			ImGui::TableSetupColumn("Output size", ImGuiTableColumnFlags_WidthFixed, 110.0f);
			ImGui::TableSetupColumn("ms", ImGuiTableColumnFlags_WidthFixed, 52.0f);
			ImGui::TableSetupColumn("Share of the frame");
			ImGui::TableHeadersRow();
			int row = 0;
			for (const PassInfo &p : passes)
			{
				const PassNote *note = find_pass_note(p.name);
				ImGui::TableNextRow();
				ImGui::TableNextColumn();
				ImGui::Text("%d", ++row);
				ImGui::TableNextColumn();
				if (!p.ran)
					ImGui::PushStyleColor(ImGuiCol_Text, ImGui::GetStyleColorVec4(ImGuiCol_TextDisabled));
				if (ImGui::Selectable(p.name.c_str(), _nerd_pass == p.name, ImGuiSelectableFlags_SpanAllColumns))
				{
					if (_nerd_pass != p.name)
						_nerd_output = 0;
					_nerd_pass = p.name;
				}
				ImGui::TableNextColumn();
				ImGui::TextUnformatted(note ? note->stage : "-");
				ImGui::TableNextColumn();
				if (!p.writes.empty())
					ImGui::Text("%u x %u", p.writes[0].width, p.writes[0].height);
				ImGui::TableNextColumn();
				const auto it = ms.find(p.name);
				const double v = (p.ran && it != ms.end()) ? it->second : 0.0;
				if (p.ran && it != ms.end())
					ImGui::Text("%.3f", v);
				else
					ImGui::TextUnformatted("-");
				ImGui::TableNextColumn();
				if (v > 0.0 && max_ms > 0.0)
				{
					const ImVec2 a = ImGui::GetCursorScreenPos();
					const float w = ImGui::GetContentRegionAvail().x;
					const float h = ImGui::GetTextLineHeight();
					ImDrawList *dl = ImGui::GetWindowDrawList();
					dl->AddRectFilled(a, ImVec2(a.x + w * static_cast<float>(v / max_ms), a.y + h), note ? stage_colour(note->stage) : IM_COL32(150, 150, 150, 255));
					ImGui::Dummy(ImVec2(w, h));
					if (ImGui::IsItemHovered())
						ImGui::SetTooltip("%.1f %% of the effect's GPU time", t.total_ms > 0.0 ? 100.0 * v / t.total_ms : 0.0);
				}
				if (!p.ran)
					ImGui::PopStyleColor();
			}
			ImGui::EndTable();
		}

		const auto sel = std::find_if(passes.begin(), passes.end(), [&](const PassInfo &p) { return p.name == _nerd_pass; });
		if (sel == passes.end())
		{
			ImGui::TextDisabled("Select a pass above.");
			return;
		}
		const PassInfo &p = *sel;
		const PassNote *note = find_pass_note(p.name);
		ImGui::Separator();
		ImGui::Text("%s  (kernel %s, %u x %u x %u thread groups)%s", p.name.c_str(), p.kernel.c_str(), p.groups[0], p.groups[1], p.groups[2],
			p.ran ? "" : "  - did not run last frame");
		if (note)
		{
			ImGui::TextDisabled("%s, runs at: %s", note->stage, note->rate);
			ImGui::TextWrapped("%s", note->what);
			if (ImGui::TreeNodeEx("The math", ImGuiTreeNodeFlags_DefaultOpen))
			{
				ImGui::TextUnformatted(note->math);
				ImGui::TreePop();
			}
		}
		if (ImGui::TreeNode("Reads"))
		{
			for (const PassInfo::Tex &x : p.reads)
				ImGui::BulletText("%s  %u x %u %s%s", x.name.c_str(), x.width, x.height, x.format, x.levels > 1 ? (", " + std::to_string(x.levels) + " mips").c_str() : "");
			ImGui::TreePop();
		}
		if (p.writes.empty())
			return;

		// The inspector: one output of this pass, right after it ran.
		_nerd_output = std::clamp(_nerd_output, 0, static_cast<int>(p.writes.size()) - 1);
		ImGui::SetNextItemWidth(260.0f);
		if (ImGui::BeginCombo("Output", p.writes[_nerd_output].name.c_str()))
		{
			for (int i = 0; i < static_cast<int>(p.writes.size()); ++i)
			{
				const PassInfo::Tex &x = p.writes[i];
				const std::string label = "u" + std::to_string(i) + "  " + x.name + "  " + std::to_string(x.width) + " x " + std::to_string(x.height) + " " + x.format;
				if (ImGui::Selectable(label.c_str(), i == _nerd_output))
					_nerd_output = i;
			}
			ImGui::EndCombo();
		}
		ImGui::SameLine();
		ImGui::SetNextItemWidth(220.0f);
		ImGui::Combo("Shows", &_nerd_channel, "RGB\0R\0G\0B\0A\0R as heat map\0RG as normal (-1..1)\0RG as normal (0..1)\0");
		ImGui::SetNextItemWidth(260.0f);
		ImGui::SliderFloat("Scale", &_nerd_scale, 0.01f, 1000.0f, "%.3f", ImGuiSliderFlags_Logarithmic);
		ImGui::SameLine();
		ImGui::SetNextItemWidth(160.0f);
		ImGui::SliderFloat("Offset", &_nerd_bias, -1.0f, 1.0f, "%.3f");
		ImGui::SameLine();
		if (ImGui::SmallButton("Reset"))
		{
			_nerd_scale = 1.0f;
			_nerd_bias = 0.0f;
		}
		ImGui::SameLine();
		ImGui::Checkbox("Fullscreen view", &_nerd_fullscreen);
		help("Shows this view over the whole game picture, like the effect's Debug View: the same image as the preview below, stretched "
		     "to the screen. It stays while the overlay is closed; ReShade's windows stay on top of it.");
		help("shown = saturate(value x Scale + Offset). Depth, thickness and distances are far below 1 or far above it: raise or lower "
		     "Scale until the structure shows. Not-a-number and infinite texels are magenta. The view is made right after the pass "
		     "ran, so a texture that a later pass writes again shows this pass's result; it costs one small dispatch while this tab is "
		     "open. History textures show this frame's result.");
		_compute.request_inspect(p.name, _nerd_output, static_cast<uint32_t>(_nerd_channel), _nerd_scale, _nerd_bias);

		const InspectView v = _compute.inspect_view();
		if (!v.error.empty())
		{
			ImGui::TextColored(ImVec4(1.0f, 0.45f, 0.3f, 1.0f), "%s", v.error.c_str());
			return;
		}
		if (!v.valid || v.pass != p.name)
		{
			ImGui::TextDisabled(p.ran ? "The view is made in the next frames." : "The pass did not run last frame: nothing to show.");
			return;
		}
		ImGui::TextDisabled("%s after %s (%u x %u)%s", v.texture.c_str(), v.pass.c_str(), v.source_width, v.source_height,
			v.frames_ago > 3 ? "  - not updated: the effect is not running" : "");
		const float avail = std::max(64.0f, ImGui::GetContentRegionAvail().x);
		const float aspect = static_cast<float>(std::max(v.source_height, 1u)) / static_cast<float>(std::max(v.source_width, 1u));
		float w = avail, h = avail * aspect;
		if (h > 400.0f)
		{
			w *= 400.0f / h;
			h = 400.0f;
		}
		ImGui::Image(ImTextureRef(v.view.handle), ImVec2(w, h));
	}

	void OverlayUI::draw_always(effect_runtime *)
	{
		// Fullscreen view: drawn every frame, also with the overlay closed (the inspector is asked for here, since the tab is not drawn
		// then). The view is the preview's own image.
		if (!_nerd_fullscreen || _nerd_pass.empty())
			return;
		_compute.request_inspect(_nerd_pass, _nerd_output, static_cast<uint32_t>(_nerd_channel), _nerd_scale, _nerd_bias);
		const InspectView v = _compute.inspect_view();
		if (v.valid && v.pass == _nerd_pass && v.error.empty())
			fullscreen_image(v.view);
	}
}

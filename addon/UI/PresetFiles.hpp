// CRCGI add-ons: the file row of the two preset folders (shader exclusion profiles, optimization presets), like ReShade's preset list:
// the files of the folder that hold that kind of preset, and one text field that takes a name in the folder or a full path.
#pragma once

#include "../UIExclusion/ProfileStorage.hpp"

#include <imgui.h>
#include <reshade.hpp>

#include <chrono>
#include <cstdio>
#include <string>
#include <vector>

namespace crcgi
{
	// Which profile of the folder this game loads when it starts (ReShade.ini, set by Load and Save). Never set, or gone: the one with
	// the game's name.
	inline std::filesystem::path remembered_profile(const std::filesystem::path &addon_dir, const std::string &executable)
	{
		char name[512] = "";
		size_t size = sizeof(name);
		std::error_code ec;
		if (reshade::get_config_value(nullptr, "CRCGI", "ShaderExclusionProfile", name, &size) && name[0] != '\0')
			if (const std::filesystem::path p = preset_file(profile_folder(addon_dir), name); !p.empty() && std::filesystem::exists(p, ec))
				return p;
		return profile_path(addon_dir, executable);
	}
	inline void remember_profile(const std::filesystem::path &folder, const std::filesystem::path &file)
	{
		const std::string name = utf8(file.parent_path() == folder ? file.filename() : file);
		reshade::set_config_value(nullptr, "CRCGI", "ShaderExclusionProfile", name.c_str());
	}

	class PresetFiles
	{
	public:
		using List = std::vector<std::filesystem::path> (*)(const std::filesystem::path &folder);

		// Makes the folder when it is missing.
		void set_folder(const std::filesystem::path &folder, List list)
		{
			_folder = folder;
			_list = list;
			refresh();
		}
		void refresh()
		{
			_files = _list(_folder);
			_read = std::chrono::steady_clock::now();
		}

		const std::filesystem::path &folder() const { return _folder; }
		// What the field names (empty: nothing usable typed).
		std::filesystem::path chosen() const { return preset_file(_folder, _name); }
		void choose(const std::filesystem::path &file)
		{
			const bool inside = file.parent_path() == _folder;
			std::snprintf(_name, sizeof(_name), "%s", utf8(inside ? file.filename() : file).c_str());
		}

		void draw(const char *id)
		{
			if (std::chrono::steady_clock::now() - _read > std::chrono::seconds(2))
				refresh();                                     // files copied into the folder show up without a restart
			ImGui::PushID(id);
			ImGui::SetNextItemWidth(-ImGui::GetFontSize() * 9.0f);
			ImGui::InputTextWithHint("##file", "a name in the folder, or the full path of a file", _name, sizeof(_name));
			ImGui::SameLine();
			ImGui::SetNextItemWidth(-1.0f);
			if (ImGui::BeginCombo("##files", _files.empty() ? "folder is empty" : "in the folder"))
			{
				for (const std::filesystem::path &f : _files)
				{
					const std::string name = utf8(f.filename());
					if (ImGui::Selectable(name.c_str(), chosen() == f))
						choose(f);
				}
				ImGui::EndCombo();
			}
			ImGui::PopID();
		}

	private:
		std::filesystem::path _folder;
		List _list = nullptr;
		std::vector<std::filesystem::path> _files;
		std::chrono::steady_clock::time_point _read;
		char _name[1024] = "";
	};
}

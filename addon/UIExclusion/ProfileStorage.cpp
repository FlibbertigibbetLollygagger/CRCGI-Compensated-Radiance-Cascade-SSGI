// CRCGI add-ons: shader exclusion profiles and optimization presets (formats in ProfileStorage.hpp).
#include "ProfileStorage.hpp"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <functional>
#include <fstream>
#include <sstream>

namespace crcgi
{
	namespace
	{
		bool parse_hash(const std::string &s, uint64_t &out)
		{
			if (s.empty() || s.size() > 16)
				return false;
			uint64_t v = 0;
			for (char c : s)
			{
				v <<= 4;
				if (c >= '0' && c <= '9') v |= static_cast<uint64_t>(c - '0');
				else if (c >= 'a' && c <= 'f') v |= static_cast<uint64_t>(c - 'a' + 10);
				else if (c >= 'A' && c <= 'F') v |= static_cast<uint64_t>(c - 'A' + 10);
				else return false;
			}
			out = v;
			return true;
		}

		// Writes 'text' to 'path' through a temporary file, so a failed write leaves the old file.
		bool write_atomically(const std::filesystem::path &path, const std::string &text, std::string &error)
		{
			std::error_code ec;
			std::filesystem::create_directories(path.parent_path(), ec);
			auto tmp = path;
			tmp += ".tmp";
			{
				std::ofstream f(tmp, std::ios::binary | std::ios::trunc);
				if (!f)
				{
					error = "cannot write " + utf8(tmp);
					return false;
				}
				f.write(text.data(), static_cast<std::streamsize>(text.size()));
				f.close();
				if (!f)
				{
					error = "writing " + utf8(tmp) + " failed";
					return false;
				}
			}
			std::filesystem::rename(tmp, path, ec);
			if (ec)
			{
				error = "cannot replace " + utf8(path) + ": " + ec.message();
				std::filesystem::remove(tmp, ec);
				return false;
			}
			return true;
		}

		// Calls 'entry(section, key, value, line)' for every key of an .ini file; false (and 'error') when it cannot be read or
		// 'entry' refuses a line.
		bool read_ini(const std::filesystem::path &path, std::string &error,
			const std::function<bool(const std::string &, const std::string &, const std::string &, int)> &entry)
		{
			std::ifstream f(path, std::ios::binary);
			if (!f)
			{
				error = "cannot open " + utf8(path);
				return false;
			}
			std::string section, line;
			int n = 0;
			while (std::getline(f, line))
			{
				++n;
				if (n == 1 && line.size() >= 3 && line.compare(0, 3, "\xEF\xBB\xBF") == 0)
					line = line.substr(3);
				const size_t c = line.find(';');
				const std::string s = trim(c == std::string::npos ? line : line.substr(0, c));
				if (s.empty())
					continue;
				if (s.front() == '[' && s.back() == ']')
				{
					section = trim(std::string_view(s).substr(1, s.size() - 2));
					continue;
				}
				const size_t eq = s.find('=');
				const std::string key = trim(std::string_view(s).substr(0, eq == std::string::npos ? s.size() : eq));
				const std::string value = eq == std::string::npos ? std::string() : trim(std::string_view(s).substr(eq + 1));
				if (!entry(section, key, value, n))
					return false;
			}
			if (f.bad())
			{
				error = "cannot read " + utf8(path);
				return false;
			}
			return true;
		}

		std::string file_safe(std::string s)
		{
			for (char &c : s)
				if (!(std::isalnum(static_cast<unsigned char>(c)) || c == '-' || c == '_' || c == '.' || c == ' ' || (static_cast<unsigned char>(c) >= 0x80)))
					c = '_';
			return s;
		}

		// Labels are one line, without the characters the format uses.
		std::string clean_label(std::string s)
		{
			for (char &c : s)
				if (c == '\r' || c == '\n' || c == ';' || c == '[' || c == ']' || c == '=')
					c = ' ';
			return trim(s);
		}
	}

	namespace
	{
		std::string stem_of(const std::string &executable)
		{
			const std::string stem = file_safe(utf8(path_from_utf8(executable).stem()));
			return stem.empty() ? "game" : stem;
		}

		template <class Load>
		std::vector<std::filesystem::path> list_files(const std::filesystem::path &folder, Load is_one)
		{
			std::vector<std::filesystem::path> found;
			std::error_code ec;
			std::filesystem::create_directories(folder, ec);
			for (std::filesystem::directory_iterator it(folder, ec), end; !ec && it != end; it.increment(ec))
			{
				std::error_code entry_error;
				std::string extension = utf8(it->path().extension());
				std::transform(extension.begin(), extension.end(), extension.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
				if (extension == ".ini" && it->is_regular_file(entry_error) && is_one(it->path()))
					found.push_back(it->path());
			}
			std::sort(found.begin(), found.end());
			return found;
		}
	}

	std::filesystem::path profile_folder(const std::filesystem::path &addon_dir) { return addon_dir / "CRCGI_UI_Profiles"; }
	std::filesystem::path optimization_preset_folder(const std::filesystem::path &addon_dir) { return addon_dir / "CRCGI_Optimization_Presets"; }

	std::filesystem::path profile_path(const std::filesystem::path &addon_dir, const std::string &executable)
	{
		return profile_folder(addon_dir) / path_from_utf8(stem_of(executable) + "_CRCGI_UI.ini");
	}

	std::filesystem::path optimization_preset_path(const std::filesystem::path &addon_dir, const std::string &executable)
	{
		return optimization_preset_folder(addon_dir) / path_from_utf8(stem_of(executable) + "_CRCGI_PERF.ini");
	}

	std::filesystem::path preset_file(const std::filesystem::path &folder, std::string_view typed)
	{
		const std::string text = clean_path_text(typed);
		if (text.empty())
			return {};
		std::filesystem::path p = path_from_utf8(text);
		if (!p.is_absolute())
		{
			std::string name = file_safe(text);              // a name, never a way out of the folder
			while (!name.empty() && (name.back() == '.' || name.back() == ' '))
				name.pop_back();
			if (name.empty())
				return {};
			p = folder / path_from_utf8(name);
		}
		std::string extension = utf8(p.extension());
		std::transform(extension.begin(), extension.end(), extension.begin(), [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
		if (extension != ".ini")
			p += ".ini";
		return p;
	}

	std::vector<std::filesystem::path> list_profiles(const std::filesystem::path &folder)
	{
		return list_files(folder, [](const std::filesystem::path &p) {
			UIProfile ignored;
			std::string error;
			return load_profile(p, ignored, error);
		});
	}

	std::vector<std::filesystem::path> list_optimization_presets(const std::filesystem::path &folder)
	{
		return list_files(folder, [](const std::filesystem::path &p) {
			OptimizationPreset ignored;
			std::string error;
			return load_optimization_preset(p, ignored, error);
		});
	}

	bool load_profile(const std::filesystem::path &path, UIProfile &out, std::string &error)
	{
		UIProfile p;
		bool recognized = false;
		const bool ok = read_ini(path, error, [&](const std::string &section, const std::string &key, const std::string &value, int n) {
			if (section == "ExcludedPixelShaders" || section == "ExcludedVertexShaders" || section == "FogPixelShaders" || section == "TranslucentPixelShaders")
			{
				recognized = true;
				uint64_t h;
				if (!parse_hash(key, h))
				{
					error = utf8(path.filename()) + "(" + std::to_string(n) + "): '" + key + "' is not a shader hash (16 hex digits)";
					return false;
				}
				(section == "ExcludedPixelShaders" ? p.set.pixel : section == "ExcludedVertexShaders" ? p.set.vertex : p.set.fog)[h] = clean_label(value);
			}
			else if (section == "Settings")
			{
				recognized |= key == "BlockUIEmission" || key == "FrameGenerationGuard";
				if (key == "BlockUIEmission") p.block_ui_emission = value != "0";
				else if (key == "FrameGenerationGuard") p.frame_generation_guard = value != "0";
			}
			return true;
		});
		if (!ok)
			return false;
		if (!recognized)
		{
			error = utf8(path.filename()) + " contains no shader exclusion profile";
			return false;
		}
		for (const auto &[h, l] : p.set.pixel)
			p.set.fog.erase(h);                       // listed as both: UI wins (as the overlay keeps them apart)
		out = std::move(p);
		return true;
	}

	bool save_profile(const std::filesystem::path &path, const UIProfile &p, std::string &error)
	{
		std::ostringstream o;
		o << "; CRCGI__SHADER_EXCLUDE_File\n\n";
		o << "[ExcludedPixelShaders]\n";
		for (const auto &[h, l] : p.set.pixel)
			o << hex64(h) << " = " << clean_label(l) << "\n";
		o << "\n[ExcludedVertexShaders]\n";
		for (const auto &[h, l] : p.set.vertex)
			o << hex64(h) << " = " << clean_label(l) << "\n";
		o << "\n[TranslucentPixelShaders]\n";
		for (const auto &[h, l] : p.set.fog)
			o << hex64(h) << " = " << clean_label(l) << "\n";
		o << "\n[Settings]\n";
		o << "BlockUIEmission = " << (p.block_ui_emission ? 1 : 0) << "\n";
		o << "FrameGenerationGuard = " << (p.frame_generation_guard ? 1 : 0) << "\n";
		return write_atomically(path, o.str(), error);
	}

	std::string clean_path_text(std::string_view text)
	{
		std::string s = trim(text);
		while (s.size() >= 2 && (s.front() == '"' || s.front() == '\'') && s.back() == s.front())
			s = trim(std::string_view(s).substr(1, s.size() - 2));
		return s;
	}

	namespace
	{
		struct RuntimeSwitchName
		{
			const char *key;
			uint32_t flag;
		};
		// "ShadowCheckerboarding" (v3.3) and "GroupPasses" (always on) are no longer switches; presets that name them still load
		// (unknown keys are skipped).
		constexpr RuntimeSwitchName kRuntimeSwitchNames[] = {
			{ "GICheckerboarding", kGICheckerboarding },
		};

		bool is_integer(const std::string &s)
		{
			size_t i = (!s.empty() && s[0] == '-') ? 1 : 0;
			if (i >= s.size() || s.size() > 10)
				return false;
			for (; i < s.size(); ++i)
				if (!std::isdigit(static_cast<unsigned char>(s[i])))
					return false;
			return true;
		}
	}

	bool load_optimization_preset(const std::filesystem::path &path, OptimizationPreset &out, std::string &error)
	{
		OptimizationPreset p;
		bool any = false;
		const bool ok = read_ini(path, error, [&](const std::string &section, const std::string &key, const std::string &value, int n) {
			const std::string where = utf8(path.filename()) + "(" + std::to_string(n) + "): ";
			if (section == "Runtime")
			{
				for (const RuntimeSwitchName &r : kRuntimeSwitchNames)
					if (key == r.key)
					{
						if (value != "0" && value != "1")
						{
							error = where + key + " must be 0 or 1";
							return false;
						}
						p.runtime_present |= r.flag;
						p.runtime = value == "1" ? (p.runtime | r.flag) : (p.runtime & ~r.flag);
						any = true;
					}
			}
			else if (section == "Compiled")
			{
				const bool name_ok = key.size() > 6 && key.compare(0, 6, "CRCGI_") == 0 &&
					std::all_of(key.begin(), key.end(), [](char c) { return std::isupper(static_cast<unsigned char>(c)) || std::isdigit(static_cast<unsigned char>(c)) || c == '_'; });
				if (!name_ok || !is_integer(value))
				{
					error = where + "'" + key + " = " + value + "' is not a CRCGI_ switch with a whole number";
					return false;
				}
				p.compiled[key] = value;
				any = true;
			}
			else if (section == "Quality")
			{
				char *end = nullptr;
				const float number = std::strtof(value.c_str(), &end);
				if (key.empty() || value.empty() || end != value.c_str() + value.size() || !std::isfinite(number))
				{
					error = where + "'" + key + " = " + value + "' is not a setting with a number";
					return false;
				}
				p.quality[key] = number;
				any = true;
			}
			return true;
		});
		if (!ok)
			return false;
		if (!any)
		{
			error = utf8(path.filename()) + " has no [Runtime], [Compiled] or [Quality] lines";
			return false;
		}
		out = std::move(p);
		return true;
	}

	bool save_optimization_preset(const std::filesystem::path &path, const OptimizationPreset &p, std::string &error)
	{
		std::ostringstream o;
		o << "; CRCGI_PERF_File\n\n";
		o << "[Runtime]\n";
		for (const RuntimeSwitchName &r : kRuntimeSwitchNames)
			o << r.key << " = " << ((p.runtime & r.flag) ? 1 : 0) << "\n";
		o << "\n[Compiled]\n";
		for (const auto &[k, v] : p.compiled)
			o << k << " = " << v << "\n";
		o << "\n[Quality]\n";
		for (const auto &[k, v] : p.quality)
			o << k << " = " << v << "\n";
		return write_atomically(path, o.str(), error);
	}

	size_t merge_profile(UIProfile &into, const UIProfile &from)
	{
		size_t added = 0;
		for (int stage = 0; stage < 3; ++stage)
		{
			auto &dst = stage == 0 ? into.set.pixel : stage == 1 ? into.set.vertex : into.set.fog;
			const auto &src = stage == 0 ? from.set.pixel : stage == 1 ? from.set.vertex : from.set.fog;
			for (const auto &[h, l] : src)
			{
				if (stage == 2 && into.set.pixel.count(h))
					continue;                         // already excluded as UI here
				if (stage == 0)
					into.set.fog.erase(h);
				const auto it = dst.find(h);
				if (it == dst.end())
				{
					dst[h] = l;
					++added;
				}
				else if (it->second.empty())
					it->second = l;
			}
		}
		return added;
	}
}

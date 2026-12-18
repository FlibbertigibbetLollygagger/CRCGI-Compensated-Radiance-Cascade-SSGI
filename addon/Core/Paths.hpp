// CRCGI add-ons: where the add-on lives and where it may keep its cache.
#pragma once

#include <windows.h>

#include <filesystem>
#include <fstream>
#include <string>
#include <system_error>

namespace crcgi
{
	inline std::filesystem::path module_path(HMODULE module)
	{
		std::wstring buf(MAX_PATH, L'\0');
		for (int attempt = 0; attempt < 8; ++attempt)
		{
			const DWORD n = GetModuleFileNameW(module, buf.data(), static_cast<DWORD>(buf.size()));
			if (n == 0)
				return {};
			if (n < buf.size())
			{
				buf.resize(n);
				return std::filesystem::path(buf);
			}
			buf.resize(buf.size() * 2);
		}
		return {};
	}

	// A folder that exists and takes a file: made if missing, then written to once.
	inline bool writable_folder(const std::filesystem::path &folder)
	{
		if (folder.empty())
			return false;
		std::error_code ec;
		std::filesystem::create_directories(folder, ec);
		if (!std::filesystem::is_directory(folder, ec))
			return false;
		const std::filesystem::path probe = folder / L".write_test";
		bool ok = false;
		{
			std::ofstream f(probe, std::ios::binary | std::ios::trunc);
			ok = static_cast<bool>(f << 'x');
		}
		std::filesystem::remove(probe, ec);
		return ok;
	}

	// The compiled-kernel cache: %TEMP%\CRCGI_ComputeCache, or CRCGI_ComputeCache next to the add-on when %TEMP% is unset, too long or
	// read-only (Wine and Proton prefixes can have any of the three). Empty: no cache (every kernel is compiled).
	inline std::filesystem::path cache_folder(const std::filesystem::path &addon_dir)
	{
		wchar_t tmp[MAX_PATH + 1] = L"";
		const DWORD n = GetTempPathW(MAX_PATH + 1, tmp);
		if (n != 0 && n <= MAX_PATH)
		{
			const std::filesystem::path temp = std::filesystem::path(tmp) / L"CRCGI_ComputeCache";
			if (writable_folder(temp))
				return temp;
		}
		const std::filesystem::path local = addon_dir / L"CRCGI_ComputeCache";
		return writable_folder(local) ? local : std::filesystem::path();
	}
}

// CRCGI Compute Offload: detection of DXVK (see ApiTranslation.hpp).
#include "ApiTranslation.hpp"

#include <algorithm>
#include <cstring>

#ifdef _WIN32
#include <windows.h>
#endif

namespace crcgi
{
	bool contains_dxvk_marker(const uint8_t *data, size_t size)
	{
		static const char marker[] = "DXVK_";
		const size_t n = sizeof(marker) - 1;
		if (data == nullptr || size < n)
			return false;
		for (size_t i = 0; i + n <= size; ++i)
			if (data[i] == 'D' && std::memcmp(data + i, marker, n) == 0)
				return true;
		return false;
	}

#ifdef _WIN32
	namespace
	{
		// Whether [p, p + size) is committed, readable memory (no guard or no-access pages): a loaded module's sections are, but a
		// module unloading on another thread, a packed or protected executable, or a section the loader left unmapped might not be,
		// and reading such memory would crash the game.
		bool readable(const uint8_t *p, size_t size)
		{
			const uint8_t *end = p + size;
			while (p < end)
			{
				MEMORY_BASIC_INFORMATION mbi = {};
				if (VirtualQuery(p, &mbi, sizeof(mbi)) == 0 || mbi.State != MEM_COMMIT)
					return false;
				const DWORD prot = mbi.Protect & 0xFF;
				if ((mbi.Protect & (PAGE_GUARD | PAGE_NOACCESS)) != 0 ||
					(prot != PAGE_READONLY && prot != PAGE_READWRITE && prot != PAGE_WRITECOPY && prot != PAGE_EXECUTE_READ &&
					 prot != PAGE_EXECUTE_READWRITE && prot != PAGE_EXECUTE_WRITECOPY))
					return false;
				const uint8_t *region_end = static_cast<const uint8_t *>(mbi.BaseAddress) + mbi.RegionSize;
				if (region_end <= p)
					return false;
				p = region_end;
			}
			return true;
		}

		// Scans the readable, non-executable sections of a loaded module (its constant data) for the marker. Every header and section
		// is checked against the module's image size and the memory's state first.
		bool module_is_dxvk(HMODULE module)
		{
			const auto *base = reinterpret_cast<const uint8_t *>(module);
			if (!readable(base, sizeof(IMAGE_DOS_HEADER)))
				return false;
			const auto *dos = reinterpret_cast<const IMAGE_DOS_HEADER *>(base);
			if (dos->e_magic != IMAGE_DOS_SIGNATURE || dos->e_lfanew <= 0 || dos->e_lfanew > (1 << 20))
				return false;
			const auto *nt = reinterpret_cast<const IMAGE_NT_HEADERS *>(base + dos->e_lfanew);
			if (!readable(reinterpret_cast<const uint8_t *>(nt), sizeof(IMAGE_NT_HEADERS)) || nt->Signature != IMAGE_NT_SIGNATURE)
				return false;
			const size_t image = nt->OptionalHeader.SizeOfImage;
			const WORD count = nt->FileHeader.NumberOfSections;
			const IMAGE_SECTION_HEADER *s = IMAGE_FIRST_SECTION(nt);
			if (count > 96 || !readable(reinterpret_cast<const uint8_t *>(s), count * sizeof(IMAGE_SECTION_HEADER)))
				return false;
			for (WORD i = 0; i < count; ++i, ++s)
			{
				const DWORD c = s->Characteristics;
				if ((c & IMAGE_SCN_MEM_READ) == 0 || (c & IMAGE_SCN_MEM_EXECUTE) != 0 || (c & IMAGE_SCN_MEM_DISCARDABLE) != 0)
					continue;
				size_t size = s->Misc.VirtualSize ? s->Misc.VirtualSize : s->SizeOfRawData;
				if (s->VirtualAddress >= image)
					continue;
				size = std::min<size_t>(size, image - s->VirtualAddress);
				if (!readable(base + s->VirtualAddress, size))
					continue;
				if (contains_dxvk_marker(base + s->VirtualAddress, size))
					return true;
			}
			return false;
		}
	}

	ApiTranslation detect_api_translation()
	{
		// The front end the game talks to: the oldest API whose runtime is loaded (DXVK's Direct3D 8 sits on its Direct3D 9, its
		// Direct3D 10 on its Direct3D 11).
		static const struct { const wchar_t *module; const char *api; } runtimes[] = {
			{ L"d3d8.dll", "Direct3D 8" }, { L"d3d9.dll", "Direct3D 9" }, { L"d3d10core.dll", "Direct3D 10" }, { L"d3d10_1.dll", "Direct3D 10" },
			{ L"d3d10.dll", "Direct3D 10" }, { L"d3d11.dll", "Direct3D 11" },
		};
		ApiTranslation t;
		for (const auto &r : runtimes)
		{
			const HMODULE m = GetModuleHandleW(r.module);
			if (m == nullptr)
				continue;
			t.game_api = r.api;
			t.dxvk = module_is_dxvk(m);
			break;
		}
		return t;
	}
#else
	ApiTranslation detect_api_translation()
	{
		return {};
	}
#endif

	std::string describe_api_translation(const ApiTranslation &t, const std::string &reshade_api, bool compute_available)
	{
		if (t.game_api.empty())
			return "The game uses " + reshade_api + (compute_available ? "." : ": ReShade has no compute there.");
		if (t.dxvk)
			return "The game uses " + t.game_api + " through DXVK; ReShade sees " + reshade_api + "." +
				(compute_available ? "" : " For compute, install ReShade for Vulkan so it hooks DXVK's Vulkan device.");
		if (compute_available)
			return "The game uses " + t.game_api + "; ReShade sees " + reshade_api + ".";
		return "The game uses " + t.game_api + " natively, which has no compute in ReShade. To run CRCGI v4.0, put DXVK's " +
			"libraries next to the game and install ReShade for Vulkan (or use CRCGI v2.2, which needs no add-on).";
	}
}

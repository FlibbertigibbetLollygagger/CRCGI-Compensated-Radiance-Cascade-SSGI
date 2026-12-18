// Decoding of the statistics texel shared by the pixel and compute effects.
#pragma once
#include <cstdint>
#include <cstring>
#include <cmath>

namespace crcgi::depth
{
	inline float half_to_float(uint16_t h)
	{
		const uint32_t sign = (h & 0x8000u) << 16, exp = (h >> 10) & 0x1Fu, mant = h & 0x3FFu;
		uint32_t bits;
		if (exp == 0)
		{
			if (mant == 0)
				bits = sign;
			else
			{
				int e = -1;
				uint32_t m = mant;
				do { ++e; m <<= 1; } while ((m & 0x400u) == 0);
				bits = sign | (static_cast<uint32_t>(127 - 15 - e) << 23) | ((m & 0x3FFu) << 13);
			}
		}
		else if (exp == 31)
			bits = sign | 0x7F800000u | (mant << 13);
		else
			bits = sign | ((exp + 112u) << 23) | (mant << 13);
		float f;
		std::memcpy(&f, &bits, sizeof(f));
		return f;
	}

    // Alpha holds [-0.99,0.99] or the same range shifted by two.
    inline bool valid(float packed, float range)
    {
        return std::isfinite(range) && range > 1.0e-3f && std::isfinite(packed) &&
            (std::abs(packed) < 1.0f || std::abs(packed - 2.0f) < 1.0f);
    }

    inline bool reversed(float packed) { return packed >= 1.0f; }
}

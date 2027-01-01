// CRCGI add-ons: what a depth picture says about ReShade's depth definitions (see DepthAnalysis.hpp).
#include "DepthAnalysis.hpp"

#include <algorithm>
#include <array>
#include <cmath>

namespace crcgi::depth
{
	namespace
	{
		constexpr float kNearest = 1.05e-4f;     // the effect clamps its depth to 1e-4: at or below this a texel sits at depth 0
		constexpr float kSky = 0.995f;
		constexpr int kBlock = 12;               // texels per side of a block tested for flatness
		constexpr double kAngle = 0.06;          // radians: how close to 0 or 90 degrees a pair has to be to count

		struct Surface
		{
			double g[3];
			double weight;                       // blocks on it
		};

		double median(std::vector<double> v)
		{
			if (v.empty())
				return 0.0;
			std::nth_element(v.begin(), v.begin() + v.size() / 2, v.end());
			return v[v.size() / 2];
		}

		double raw_from_linear(double z, double far_plane) { return (1.0 - z) / (1.0 + z * (far_plane - 1.0)); }
		double linear_from_raw(double r, double far_plane) { return (1.0 - r) / (1.0 + r * (far_plane - 1.0)); }

		// The flat surfaces of one picture, the largest first.
		std::vector<Surface> flat_surfaces(const DepthPicture &p, double far_plane, double vertical_fov)
		{
			const int step = std::max(1, static_cast<int>(std::lround(p.width / 480.0)));
			const int w = static_cast<int>(p.width) / step, h = static_cast<int>(p.height) / step;
			const double t = std::tan(vertical_fov * 3.14159265358979 / 360.0), aspect = static_cast<double>(p.width) / p.height;
			std::vector<std::array<double, 3>> blocks;
			std::array<double, kBlock * kBlock> r;
			for (int by = 0; by + kBlock <= h; by += kBlock)
				for (int bx = 0; bx + kBlock <= w; bx += kBlock)
				{
					double mean = 0.0, xm = 0.0, ym = 0.0;
					bool ok = true;
					std::array<double, kBlock> xs, ys;
					for (int i = 0; i < kBlock; ++i)
					{
						xs[i] = (((bx + i) * step + 0.5) / p.width * 2.0 - 1.0) * t * aspect;
						ys[i] = -(((by + i) * step + 0.5) / p.height * 2.0 - 1.0) * t;
						xm += xs[i] / kBlock;
						ym += ys[i] / kBlock;
					}
					for (int j = 0; j < kBlock && ok; ++j)
						for (int i = 0; i < kBlock; ++i)
						{
							const float z = p.z[static_cast<size_t>((by + j) * step) * p.width + static_cast<size_t>((bx + i) * step)];
							if (!(z > kNearest && z < kSky))
							{
								ok = false;
								break;
							}
							mean += r[j * kBlock + i] = raw_from_linear(z, far_plane);
						}
					if (!ok)
						continue;
					mean /= kBlock * kBlock;
					double gx = 0.0, gy = 0.0, sx = 0.0, sy = 0.0;
					for (int j = 0; j < kBlock; ++j)
						for (int i = 0; i < kBlock; ++i)
						{
							gx += (xs[i] - xm) * r[j * kBlock + i];
							gy += (ys[j] - ym) * r[j * kBlock + i];
							sx += (xs[i] - xm) * (xs[i] - xm);
							sy += (ys[j] - ym) * (ys[j] - ym);
						}
					gx /= sx;
					gy /= sy;
					double worst = 0.0;
					for (int j = 0; j < kBlock; ++j)
						for (int i = 0; i < kBlock; ++i)
							worst = std::max(worst, std::fabs(r[j * kBlock + i] - mean - gx * (xs[i] - xm) - gy * (ys[j] - ym)));
					if (worst <= 2.0e-3 * mean)
						blocks.push_back({ gx, gy, mean - gx * xm - gy * ym });
				}

			// Blocks of one surface share their g: gather them around the first one left, then around their median.
			std::vector<Surface> out;
			std::vector<bool> used(blocks.size());
			for (size_t first = 0; first < blocks.size(); ++first)
			{
				if (used[first])
					continue;
				std::array<double, 3> g = blocks[first];
				std::vector<size_t> members;
				for (int round = 0; round < 3; ++round)
				{
					const double tol = 0.02 * std::max({ std::fabs(g[0]), std::fabs(g[1]), std::fabs(g[2]) });
					std::vector<size_t> near;
					for (size_t i = first; i < blocks.size(); ++i)
						if (!used[i] && std::fabs(blocks[i][0] - g[0]) <= tol && std::fabs(blocks[i][1] - g[1]) <= tol && std::fabs(blocks[i][2] - g[2]) <= tol)
							near.push_back(i);
					if (near.empty())
						break;
					members = near;
					for (int c = 0; c < 3; ++c)
					{
						std::vector<double> v;
						for (size_t i : members)
							v.push_back(blocks[i][c]);
						g[c] = median(std::move(v));
					}
				}
				used[first] = true;
				for (size_t i : members)
					used[i] = true;
				if (members.size() >= 4)
					out.push_back({ { g[0], g[1], g[2] }, static_cast<double>(members.size()) });
			}
			std::sort(out.begin(), out.end(), [](const Surface &a, const Surface &b) { return a.weight > b.weight; });
			if (out.size() > 24)
				out.resize(24);
			return out;
		}

		// 0..1: the share of surface pairs at right angles, plus the parallel ones up to as many again (a far plane that is far too small
		// turns every surface towards the camera, and that must not win). 'widen': the field of view the surfaces were measured with over the
		// one tried (tangents), which scales gx and gy.
		double agreement(const std::vector<Surface> &surfaces, double far_plane, double widen)
		{
			const double b = 1.0 / (far_plane - 1.0);
			double right = 0.0, parallel = 0.0, all = 0.0;
			for (size_t i = 0; i < surfaces.size(); ++i)
				for (size_t j = i + 1; j < surfaces.size(); ++j)
				{
					const double p[2] = { surfaces[i].g[0] * widen, surfaces[i].g[1] * widen }, q[2] = { surfaces[j].g[0] * widen, surfaces[j].g[1] * widen };
					const double pz = surfaces[i].g[2] + b, qz = surfaces[j].g[2] + b;
					const double c = std::fabs(p[0] * q[0] + p[1] * q[1] + pz * qz) /
						std::sqrt((p[0] * p[0] + p[1] * p[1] + pz * pz) * (q[0] * q[0] + q[1] * q[1] + qz * qz) + 1.0e-300);
					const double angle = std::acos(std::min(c, 1.0)), w = std::sqrt(surfaces[i].weight * surfaces[j].weight);
					const double to_right = (1.57079632679490 - angle) / kAngle, to_parallel = angle / kAngle;
					right += w * std::exp(-0.5 * to_right * to_right);
					parallel += w * std::exp(-0.5 * to_parallel * to_parallel);
					all += w;
				}
			return all > 0.0 ? (right + std::min(right, parallel)) / all : 0.0;
		}

		float two_digits(double v)
		{
			const double unit = std::pow(10.0, std::floor(std::log10(v)) - 1.0);
			return static_cast<float>(std::round(v / unit) * unit);
		}
	}

	DepthFindings analyse_depth(const std::vector<DepthPicture> &pictures, float far_plane, float vertical_fov)
	{
		DepthFindings f;
		int with_depth = 0, at_zero = 0, upside_down = 0, right_way_up = 0;
		std::vector<double> raw;                         // of the surfaces, thinned out
		std::vector<std::vector<Surface>> surfaces;
		for (const DepthPicture &p : pictures)
		{
			if (p.width < 64 || p.height < 64 || p.z.size() < static_cast<size_t>(p.width) * p.height)
				continue;
			size_t zero = 0, sky = 0, n = 0;
			std::vector<double> top, bottom, all;
			for (uint32_t y = 0; y < p.height; y += 2)
				for (uint32_t x = 0; x < p.width; x += 2, ++n)
				{
					const float z = p.z[static_cast<size_t>(y) * p.width + x];
					if (!(z > kNearest))
					{
						++zero;
						continue;
					}
					sky += z >= kSky ? 1 : 0;
					const double r = std::max(raw_from_linear(std::min(z, 1.0f), far_plane), 0.0);
					if (y < p.height / 3)
						top.push_back(r);
					else if (y >= p.height - p.height / 3)
						bottom.push_back(r);
					if (z < kSky)
						all.push_back(r);
				}
			if (zero > n / 2)
			{
				++at_zero;                               // most of the screen on the camera: the depth is the wrong way round, or there is none
				continue;
			}
			if (all.size() < n / 50)
				continue;                                // only sky, or an empty depth buffer
			const auto [lo, hi] = std::minmax_element(all.begin(), all.end());
			if (*hi - *lo <= 1.0e-3 * *hi)
				continue;                                // one value everywhere: a menu, or an empty depth buffer
			++with_depth;
			// The ground is near and at the bottom, the distance and the sky at the top (r is large near the camera).
			const double t = median(std::move(top)), b = median(std::move(bottom));
			if (t > 1.5 * b)
				++upside_down;
			else if (b > 1.5 * t)
				++right_way_up;
			for (size_t i = 0; i < all.size(); i += 7)
				raw.push_back(all[i]);
			surfaces.push_back(flat_surfaces(p, far_plane, vertical_fov));
		}
		if (at_zero > with_depth)
		{
			f.reversed = true;
			return f;
		}
		if (with_depth == 0)
			return f;
		f.usable = true;
		f.upside_down = upside_down > 0 && upside_down >= 3 * right_way_up;

		// The far plane: the best over 10 .. 1000000, taken only when it clearly beats the current one.
		std::vector<const std::vector<Surface> *> judged;
		for (const auto &s : surfaces)
			if (s.size() >= 3)
				judged.push_back(&s);
		if (judged.size() * 2 > surfaces.size())
		{
			auto score = [&](double plane) {
				// The field of view is only roughly known (the setting, 60 by default): each far plane is judged with the one that suits it.
				double top = 0.0;
				for (int k = -8; k <= 8; ++k)
				{
					double sum = 0.0;
					for (const auto *s : judged)
						sum += agreement(*s, plane, std::pow(1.05, k));
					top = std::max(top, sum / judged.size());
				}
				return top;
			};
			double best = far_plane, best_score = 0.0;
			for (int i = 0; i <= 100; ++i)
			{
				const double plane = 10.0 * std::pow(10.0, i / 20.0), s = score(plane);
				if (s > best_score)
				{
					best = plane;
					best_score = s;
				}
			}
			f.far_plane_checked = best_score > 0.5;
			if (f.far_plane_checked && best_score - score(far_plane) > 0.04)
				f.far_plane = two_digits(best);
		}
		f.typical_depth = static_cast<float>(linear_from_raw(median(std::move(raw)), f.far_plane > 0.0f ? f.far_plane : far_plane));
		return f;
	}
}

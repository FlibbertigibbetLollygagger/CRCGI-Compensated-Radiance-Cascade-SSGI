// CRCGI Compute Offload: the For Nerds tab's notes on every pass of CRCGI v3, in frame order. One entry per pass name of the
// manifest (ProbeTable<n> and Cascade<n> share one entry each). Rate: where the pass runs (screen = full resolution, effect = the
// screen / CRCGI_RESOLUTION_DIVISOR, contact = the screen / the contact divisor). The equations use the shader's own names.
#pragma once

#include <cstring>
#include <string_view>

namespace crcgi
{
	struct PassNote
	{
		const char *name;      // the manifest's pass name (a trailing * matches any level number)
		const char *stage;     // pipeline stage
		const char *rate;      // where it runs
		const char *what;      // what it does, in one or two sentences
		const char *math;      // the core equations
	};

	inline constexpr PassNote kPassNotes[] = {
		{ "TM", "Tonemapper", "1 x 1",
		  "Tonemapper conversion state: the gain that puts mid grey of the Output Tonemapper where the Input Tonemapper put it, and the "
		  "contrast pivot.",
		  "xm = 0.18 * 2^InputExposure;  target = Tin(xm)\n"
		  "xo = bisection (26 steps, log space, 1e-5..500) of Tout(x) = target\n"
		  "gain = xo / xm * 2^OutputExposure;  pivot = xo * 2^OutputExposure\n"
		  "w = Tin(0.18) / 0.18  (HDR Light Pickup normaliser)" },
		{ "Sky", "Sky", "1 x 1",
		  "Sky tint: the chroma of up to six sky samples near the top of the screen, blended with the custom colour.",
		  "c = mean(rgb of samples with depth >= SkyDepthThreshold)\n"
		  "chroma = c / luma(c);  chroma = lerp(1, mix(chroma, custom, SkyBlend), SkySaturation)" },
		{ "SkyMap", "Sky", "64 x 32 (7 mips)",
		  "Directional sky map: each texel averages the sky pixels of its screen patch (3 x 3 taps); patches with no sky keep last "
		  "frame's colour with fading confidence. Stored premultiplied, so its mips fill the gaps.",
		  "seen: c = lerp(prev, mean(sky taps), 0.35);  conf = cov + prevConf * 0.98 * (1 - cov)\n"
		  "unseen: conf = prevConf * 0.98;  texel = (c * conf, conf)" },
		{ "Luma", "Motion", "effect",
		  "Luminance pyramid base: the box average of each effect texel's whole screen footprint, in YCoCg.",
		  "Y = dot(rgb, Rec.709);  Co = (r - b) / 2;  Cg = (2g - r - b) / 4  (4 mips)" },
		{ "Flow*", "Motion", "effect / 2^level",
		  "Block-matching optical flow, coarse to fine (level 3 searches +-4 texels, then +-2, +-2, +-1 around the upsampled answer).",
		  "cost = mean|Y - Yprev| over a 5-tap cross + |dCoCg| / 4 + 0.03 * sat(4 * relDepth) + 0.004 * |offset|\n"
		  "out = (best motion in pixels, match error + 0.006 * ambiguity, ambiguity)" },
		{ "CamSamples", "Field of view", "16 x 9",
		  "Sub-pixel motion at a 16 x 9 grid for the automatic field of view: the flow refined by a zero-mean 5 x 5 patch search.",
		  "cost = sum((L - mean L) - (Lprev - mean Lprev))^2  (exposure-invariant), parabolic sub-texel refinement" },
		{ "CamMotion", "Field of view", "4 x 1 (144 threads)",
		  "Fits the whole camera motion to the 144 samples (weighted least squares, then an outlier-resistant pass) and filters the "
		  "field of view with a Kalman filter.",
		  "dx = -a1 - a2 asp^2 x^2 + b2 x y + c y / asp - tx/z + tz x/z + s x\n"
		  "dy =  b1 - a2 asp^2 x y + b2 y^2 - c x asp - ty/z + tz y/z + s y\n"
		  "tan^2(fov/2) = (a1 a2 + b1 b2) / (a1^2 + b1^2);  K = P / (P + R);  t = t + K (z - t)" },
		{ "GeoFull", "Geometry", "screen",
		  "Full-resolution normals (3 x 3 inverse-depth plane fit, two IRLS rounds), the 1-2 pixel thin mark and the depth silhouettes "
		  "for the edge AA. Runs once, right after the camera motion: Prep, the Shadow and the upsample all read it.",
		  "w = 1/z;  min sum k_i (w_i - (w0 + a x_i + b y_i))^2,  k_i = exp(-r_i^2 / tau^2) / (1 + |o_i|^2 / 4)\n"
		  "plane = (grad / tanHalf, w - grad . ndc);  n = normalize(plane), turned to the camera past the silhouette angle\n"
		  "edge: |w_n - w_p| > thr * max(w) and > 2 * max(slope either side)" },
		{ "Prep", "Geometry", "effect",
		  "Effect-resolution geometry: a robust inverse-depth plane through the nearest pixel of the texel's block (sub-pixel stable "
		  "depth, coverage = thin), the normal from GeoFull, the chord thickness and the light a ray picks up there.",
		  "z_c = 1 / (z0 + a ox + b oy) (soft-capped);  thin = 1 - smoothstep(0.08, 0.3, coverage)\n"
		  "chord: d_k = first edge along 8 directions (1,2,4..32 px, then bisection);  thick = 2 sqrt(min_axis d+ d-) * pixelAngle * z\n"
		  "history: thick = exp(lerp(log thick, log prev, 0.7 * depthMatch * normalMatch))\n"
		  "pickup: L = clamp(display^gamma) * lum / (lum + threshold) * emitter boost (+ relit: rho * E_lastframe)" },
		{ "MBMap", "Multibounce", "effect / secondary divisor (5 mips)",
		  "Last frame's accumulated GI reprojected onto this frame's surfaces, premultiplied by its validity, mipped so a ray can read "
		  "it over the penumbra of the cascade that found the hit.",
		  "m = (E_prev(uv - flow) * valid, valid);  read: lod = log2(r sqrt(2 pi) / (tile_c * div) / secondary)\n"
		  "bounce = BounceGain(SurfaceChroma(seen, E) * rho * E, E) <= 0.9 E per channel" },
		{ "DepthPyramid", "Geometry", "effect / 2, 4, 8",
		  "Min / max depth pyramid of the effect-resolution depth, three levels in one dispatch.",
		  "P_k = (min, max) of the 2 x 2 texels of level k-1" },
		{ "Pyr*", "Geometry", "effect / 2^level",
		  "One level of the min / max depth pyramid (when the levels are not fused).",
		  "P_k = (min, max) of the 2 x 2 texels of level k-1" },
		{ "CanvasCam", "Off-screen canvas", "1 x 1",
		  "Camera cut and camera speed from a 3 x 3 grid of the luminance pyramid against last frame's.",
		  "gain = sum Y / sum Yprev;  cut = (diff > 0.15 and corr < 0.6) or diff > 0.35;  speed = mean |flow| in % of height" },
		{ "Canvas", "Off-screen canvas", "effect + margins",
		  "Radiance cache of what left the screen: on screen the texel's light, distance and shadow; off screen last frame's canvas "
		  "moved by the camera's turn, its trust fading by Canvas Memory and by speed.",
		  "prev = rotation carrying the border ray into its previous direction, applied at the texel's own view angle\n"
		  "trust = trust_prev * exp(-0.05 * SpeedFade * max(speed - 1.5, 0)) * Persistence" },
		{ "LumStats", "Brightness", "1 x 1 (144 threads)",
		  "Log-average brightness of the surfaces in view (16 x 9 samples), the reference of Dark Area Boost.",
		  "Lavg = exp(mean(log(lum + eps)))" },
		{ "ProbeTable*", "Radiance cascades", "one texel per probe",
		  "Everything a probe's texels share: where the probe sits (solid surface preferred, median depth in coarse cascades), its "
		  "history validity, the 4 parent merge weights and the 4 history weights.",
		  "rank: solid 0 < thin 1 < sky 2;  w_parent = bilinear * ProbeWeight * SegmentVisibility\n"
		  "ProbeWeight = exp(-relDepth * K) * dot(n, nQ)^p;  K = ProbeDepthSharpness / (1 + falloff * level)" },
		{ "Cascade*", "Radiance cascades", "atlas: probes x tile^2 directions",
		  "One (probe, direction) per texel: rays march the cascade's own interval; what escapes takes the 4 child directions of the "
		  "4 bilinear parents. The far cascades accumulate over frames.",
		  "dir = concentric(cell / tile) on the hemisphere (cosine weighted)\n"
		  "interval: end_c = tile^2 * div / sqrt(2 pi) * 4^c (penumbra), then geometric to Cascade Reach\n"
		  "ray depth: z = zO / (1 - d k)  (perspective);  hit: z_ray in [z_s - front * thick, z_s + thick]\n"
		  "L_c(dir) = hit ? radiance : carry * mean_4(parent(dir_k));  carry = EnergyCarry^(log2(end ratio) / 2)" },
		{ "ProbeAvg0", "Radiance cascades", "one texel per cascade-1 probe",
		  "Averages the nearest cascade's directions per probe (radiance, visibility, the sky-facing share and its directional tint).",
		  "A = mean(rgb, a);  B = (sum a * skyDir(D), sum a * skyDir(D) * tint(D))" },
		{ "Gather", "GI", "effect",
		  "The GI of each texel: the nearest probes' averages, weighted by tent filter and surface agreement, plus the sky ambient "
		  "gated by the cascades' visibility.",
		  "gi = sum_w A.rgb / sum_w;  sky += tint * influence * sat(vis / norm)^contrast * edgeFade" },
		{ "TemporalRaw", "GI", "effect",
		  "Temporal accumulation of the raw GI with luminance moments (SVGF): firefly clamp, reprojection with depth and normal "
		  "tests, light-change guard, neighbourhood clamp.",
		  "cur <= mean + 3 sigma;  w = (1 - 1 / min(age + 1, N)) * trust * continuity\n"
		  "h clamped to mean +- k sigma, k = lerp(1.25, 8, motion confidence);  moments (L, L^2) accumulated alike" },
		{ "Atrous*", "GI", "effect",
		  "Variance-guided a-trous filter: 5 x 5 B3-spline taps, spacing doubling every pass, edge-stopped by plane distance, normal "
		  "and luminance against the propagated variance.",
		  "w = k_i * planeWeight * normalWeight * exp(-|L - Lc| / (sigma + eps));  var' = sum w^2 var / (sum w)^2\n"
		  "last pass: bounce shaping (saturation, colour filters, curve, Dark Area Boost) on what is shown only" },
		{ "ContactVB", "Shadow (CTAO)", "contact",
		  "Visibility bitmask: slices through the pixel read both ways; each sample covers the angles from its front face to its "
		  "measured back face, as bits of a 32-sector mask of the half-circle around the normal.",
		  "h_f, h_b = signed angles of S and S * (z + thick) / z;  bits = sectors [min, max] (rounded to whole sectors)\n"
		  "only above the tangent plane (clipped where the back face crosses it);  vis = 1 - popcount(mask) / 32" },
		{ "Contact", "Shadow (CTAO)", "contact",
		  "8-ray contact march (near segment, or the bitmask in its place) and the far segment for ledges and overhangs, which only "
		  "continues rays the bitmask's range left open.",
		  "far step: travel = nearEnd * g^(f + jitter), g = ((nearEnd + far) / nearEnd)^(1/6)\n"
		  "occ = smooth(bias..bias+ramp, delta) * (1 - smooth(thick..thick+ramp, delta)) * lerp(1, 0.35, smooth(t))\n"
		  "T = visB * mean_open(T_far)  (each direction counted once)" },
		{ "ContactFilter", "Shadow (CTAO)", "contact",
		  "Simple Shadow filter: unblurred history (r), variance-clamped and motion-adaptive; blur of the accumulated signal (b), "
		  "shown only; surround ring (a).",
		  "flowConf = exp(-max(err - 0.008, 0) * max(MotionRejection, 40));  speed = 1 / (1 + |flow| / 4)\n"
		  "N_eff = Frames * speed;  h clamped to [max(mu - g s, lo) - 0.015, min(mu + g s, hi) + 0.015], g = lerp(0.75, 1.5, conf * speed)\n"
		  "r = lerp(cur, h, (1 - 1/N_eff) * same * lerp(0.5, 1, conf));  b = blur(lerp(cur_i, hist_i, w))" },
		{ "ContactTemporal", "Shadow (CTAO)", "contact",
		  "Full Shadow filter, history pass: 3 x 3 min / max clamp, the same motion-adaptive horizon and 1 % depth guard.",
		  "r = lerp(cur, clamp(h, lo, hi), (1 - 1/(Frames * speed)) * sat(1 - relDepth / 0.01) * lerp(0.5, 1, conf))" },
		{ "ContactBH", "Shadow (CTAO)", "contact",
		  "Full Shadow filter, horizontal 9-tap gaussian on the surface plane, widened by the occluder distance (Shadow Penumbra).",
		  "w = exp(-k^2 / 9.68) * exp(-|z_k - (z + slope k)| / tol)" },
		{ "ContactBV", "Shadow (CTAO)", "contact",
		  "Full Shadow filter, vertical pass, and the surround ring the resolve compares with.",
		  "surround = (T + sum T_ring * exp(-d^2 / 2)) / (1 + sum exp(-d^2 / 2)),  d = plane distance / footprint" },
		{ "Resolve", "Composite", "screen",
		  "Full-resolution GI (depth- and normal-aware upsample) and the Shadow factor, or the selected debug view.",
		  "T_ref = max(lerp(surround, 1, 0.75), 0.25);  F = (T / T_ref)^(2 * ShadowAmount)\n"
		  "out = (gi * F * albedoResponse, F)  -> the effect: base * lerp(1, F, 0.65) + rolloff(gi * Intensity)" },
	};

	inline const PassNote *find_pass_note(std::string_view pass)
	{
		for (const PassNote &n : kPassNotes)
		{
			const std::string_view name(n.name);
			if (!name.empty() && name.back() == '*')
			{
				const std::string_view prefix = name.substr(0, name.size() - 1);
				if (pass.size() > prefix.size() && pass.substr(0, prefix.size()) == prefix &&
					pass.find_first_not_of("0123456789", prefix.size()) == std::string_view::npos)
					return &n;
			}
			else if (name == pass)
				return &n;
		}
		return nullptr;
	}
}

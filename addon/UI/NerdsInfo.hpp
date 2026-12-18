// CRCGI Compute Offload: the For Nerds tab's notes on every pass of CRCGI v4.0, in frame order. One entry per pass name of the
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
		{ "CamMotion", "Field of view", "6 x 1 (144 threads)",
		  "Fits the whole camera motion to the 144 samples (weighted least squares, then an outlier-resistant pass) and filters the "
		  "field of view with a Kalman filter. The fifth texel holds the camera cut and speed (from a 3 x 3 grid of the luminance "
		  "pyramid against last frame's), which the canvas, the cascades' history and the thin-feature damping read. The sixth holds "
		  "the frame-to-frame jitter of an upscaler or TAA (DLSS, FSR, XeSS): the part of the sub-pixel samples' motion the block flow "
		  "cannot see. HistoryUV adds the confidence-weighted residual to optical flow.",
		  "dx = -a1 - a2 asp^2 x^2 + b2 x y + c y / asp - tx/z + tz x/z + s x\n"
		  "dy =  b1 - a2 asp^2 x y + b2 y^2 - c x asp - ty/z + tz y/z + s y\n"
		  "tan^2(fov/2) = (a1 a2 + b1 b2) / (a1^2 + b1^2);  K = P / (P + R);  t = t + K (z - t)\n"
		  "cut = (diff > 0.15 and corr < 0.6) or diff > 0.35;  speed = mean |flow| in % of height\n"
		  "jitter: r_i = subpixel_i - flow_i (|r_i| < 1.5 px);  mu = sum w_i r_i / sum w_i,  w_i = c_i / (1 + (|r_i - mu0| / 0.75)^2),  mu0 = confidence-weighted mean\n"
		  "J = clamp(sign(mu) max(|mu| - 0.04, 0), +-1 px)  * smoothstep(2, 12, sum w);  historyUV = uv - (flow + J) * pixel" },
		{ "GeoFull", "Geometry", "screen / 2",
		  "Normals (3 x 3 inverse-depth plane fit at full-resolution pixels, two IRLS rounds), the 1-2 pixel thin mark and the depth, "
		  "stored at half the screen per axis (a 20 x 20 depth tile per 8 x 8 group in the compute build). Runs once, right after the "
		  "camera motion: Prep, the Occlusion and the upsample all read it, each at its own depth (a texel that does not lie on the "
		  "reader's tangent plane is not used).",
		  "w = 1/z;  min sum k_i (w_i - (w0 + a x_i + b y_i))^2,  k_i = exp(-r_i^2 / tau^2) / (1 + |o_i|^2 / 4)\n"
		  "plane = (grad / tanHalf, w - grad . ndc);  n = normalize(plane), turned to the camera past the silhouette angle\n"
		  "source pixel = ((2 t + 1) * screen) / (2 * geo);  read: nearest, else best of 2 x 2 with |plane distance| < max(2 texel, 0.004 z)" },
		{ "Edges", "Edge AA", "screen",
		  "The depth silhouettes the edge anti-aliasing blends across, at full resolution (one pixel to each side of an edge matters), "
		  "and the tiles that contain one.",
		  "edge: |w_n - w_p| > thr * max(w) and > 2 * max(slope either side)" },
		{ "Prep", "Geometry", "effect",
		  "Effect-resolution geometry: a robust inverse-depth plane through the nearest pixel of the texel's block (sub-pixel stable "
		  "depth, coverage = thin), the normal from GeoFull, the chord thickness and the light a ray picks up there.",
		  "z_c = 1 / (z0 + a ox + b oy) (soft-capped);  thin = 1 - smoothstep(0.08, 0.3, coverage)\n"
		  "chord: d_k = first edge along 8 directions (1,2,4..32 px, then bisection);  thick = 2 sqrt(min_axis d+ d-) * pixelAngle * z\n"
		  "history: thick = exp(lerp(log thick, log prev, 0.7 * sat(1 - abs(dz)/(0.02*z)) * normalMatch))\n"
		  "pickup: L = clamp(display^gamma) * lum / (lum + threshold) * emitter boost (+ relit: rho * E_lastframe)" },
		{ "MBMap", "Multibounce", "effect / secondary divisor (5 mips)",
		  "Last frame's accumulated GI reprojected onto this frame's surfaces, premultiplied by its validity, mipped so a ray can read "
		  "it over the penumbra of the cascade that found the hit.",
		  "m = (E_prev(HistoryUV(uv,flow)) * valid, valid);  read: lod = log2(r sqrt(2 pi) / (tile_c * div) / secondary)\n"
		  "bounce = BounceGain(SurfaceChroma(seen, E) * rho * E, E) <= 0.9 E per channel" },
		{ "DepthPyramid", "Geometry", "effect / 2, 4, 8",
		  "GI-only min / max depth pyramid of the effect-resolution depth, three levels in one dispatch.",
		  "P_k = (min, max) of the 2 x 2 texels of level k-1" },
		{ "Pyr*", "Geometry", "effect / 2^level",
		  "One level of the min / max depth pyramid (when the levels are not fused).",
		  "P_k = (min, max) of the 2 x 2 texels of level k-1" },
		{ "Canvas", "Off-screen canvas", "effect + margins",
		  "Radiance cache of what left the screen: on screen the texel's light, and in a second texture its distance, contact "
		  "occlusion, cascade enclosure and trust; off screen last frame's canvas moved by the camera's turn, its trust fading by "
		  "Canvas Memory and by speed. A ray that leaves the screen is darkened by what the canvas stored about where it exits.",
		  "prev = rotation carrying the border ray into its previous direction, applied at the texel's own view angle\n"
		  "trust = trust_prev * exp(-0.05 * SpeedFade * max(speed - 1.5, 0)) * Persistence\n"
		  "canvasZ = (dist, occ, encl, trust); occ, encl taken only where RelDepth(previous GI z, z) < 0.05\n"
		  "ray exit: near = ovW * CanvasTrustCurve(trust);  blocked = 1 - (1 - max occ * near) * (1 - 0.5 max encl * near)" },
		{ "LumStats", "Geometry", "1 x 1 (144 threads)",
		  "Screen statistics from 16 x 9 samples: the log-average brightness of the surfaces in view (the reference of Dark Area "
		  "Boost), the depth range (a flat picture such as a map or a menu switches the GI and the Occlusion off for the frame) and the "
		  "median depth (very near median depths scale the depth tolerances by themselves). Its second thread also writes the "
		  "tonemapper conversion state (the pixel-shader build keeps a separate 1 x 1 TM pass for it).",
		  "Lavg = exp(mean(log(lum + eps)));  range = zmax - zmin (< 1e-5: flat);  auto = 1 - smoothstep(0.005, 0.02, median z)\n"
		  "TM: xm = 0.18 * 2^InputExposure;  xo = bisection (26 steps, log space) of Tout(x) = Tin(xm)\n"
		  "gain = xo / xm * 2^OutputExposure;  pivot = xo * 2^OutputExposure;  w = Tin(0.18) / 0.18" },
		{ "ProbeTable*", "Radiance cascades", "one texel per probe",
		  "Everything a probe's texels share: where the probe sits (solid surface preferred, median depth in coarse cascades), its "
		  "history validity, the 4 parent merge weights, the 4 history weights and its ray class (adaptive rays, with hysteresis: a "
		  "probe saves rays only once its history is old and stable, and goes back to full rays at once when it is not).",
		  "rank: solid 0 < thin 1 < sky 2;  w_parent = bilinear * ProbeWeight * SegmentVisibility\n"
		  "ProbeWeight = exp(-relDepth * K) * dot(n, nQ)^p;  K = ProbeDepthSharpness / (1 + falloff * level)\n"
		  "rays: full if age < 4 or geomOk < 0.25; saved if age >= 0.75 TemporalFrames and geomOk >= 0.7 + 0.2 hash; else as before\n"
		  "still camera: history weight *= 1 - 0.75 * still * smoothstep(0.6, 0.75, age / TemporalFrames) (the jitter rests)" },
		{ "Cascade*", "Radiance cascades", "atlas: probes x tile^2 directions",
		  "One (probe, direction) per texel: rays march the cascade's own interval; what escapes takes the 4 child directions of the "
		  "4 bilinear parents. The far cascades accumulate over frames.",
		  "dir = concentric(cell / tile) on the hemisphere (cosine weighted)\n"
		  "interval: end_c = tile^2 * div / sqrt(2 pi) * 4^c (penumbra), then geometric to Cascade Reach\n"
		  "ray depth: z = zO / (1 - d k)  (perspective);  hit: z_ray in [z_s - front * thick, z_s + thick]\n"
		  "L_c(dir) = hit ? radiance : carry * mean_4(parent(dir_k));  carry = EnergyCarry^(log2(end ratio) / 2)" },
		{ "ProbeAvg0", "Radiance cascades", "one texel per nearest probe",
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
		  "and luminance against the propagated variance. Passes past Denoise Iterations are not dispatched; from the third pass a "
		  "texel whose variance has settled reads only its inner 3 x 3 taps.",
		  "w = k_i * geometryWeight * normalWeight * lerp(1, exp(-(dY + 0.5*dC)/((4*sigma + 0.05*Y + 0.001)*strength)), guide)\n"
		  "var' = sum w^2 var / (sum w)^2\n"
		  "settled = iter >= 2 and VarianceGuide > 0.5 and var < 1e-7 -> taps with max(|dx|, |dy|) = 2 skipped\n"
		  "last pass (the one Denoise Iterations ends on): bounce shaping (saturation, colour filters, curve, Dark Area Boost)" },
		{ "Contact", "Occlusion (CTAO)", "contact",
		  "Stable spatial phases. Contact uses full-resolution depth. Broad steps use the depth and chord of one geometry texel. "
		  "Only fresh sectors count in each 32-bit slice. Sky coverage uses the upward half of the broad mask.",
		  "thickness = min(chord, ObjectThickness * z) * BitmaskThickness * depthMatch\n"
		  "broad travel = R * ((R + Broad) / R)^((f + jitter) / steps)\n"
		  "w = (1 - smoothstep(0.5, 1, d / farMax)) * BroadStrength\n"
		  "out = (visibility, z, weighted blocker distance in pixels, thin)" },
		{ "ContactTemporal", "Occlusion (CTAO)", "contact",
		  "Reproject four history texels separately. Reject cuts, mismatched depth and thin coverage. Clamp to the current cross.",
		  "N = max(1, min(Frames,64) / (1 + |flow| / 8))\n"
		  "w = (1 - 1/N) * exp(-40 * max(error - 0.008, 0)) * sat(2 * support) * (1 - thin)" },
		{ "ContactBH", "Occlusion (CTAO)", "contact",
		  "Nine horizontal taps. Outer offsets widen progressively with blocker distance. Zero blur skips this pass.",
		  "w = exp(-k^2 / 9.68 - abs(zTap - z - slope * d) / (tol * (1 + 0.1 * abs(d))))" },
		{ "ContactBV", "Occlusion (CTAO)", "contact",
		  "Vertical filter and eight plane-weighted surround samples from the horizontal result or directly from temporal visibility at zero blur.",
		  "surround = (T + sum T_ring * exp(-d^2 / 2)) / (1 + sum exp(-d^2 / 2))" },
		{ "Resolve", "Composite", "screen",
		  "Depth-aware upsampling, lighting and occlusion or the selected debug view. An unsupported receiver stays open.",
		  "ref = max(lerp(surround, 1, amount > 0 ? 0.75 : 0.5), 0.25)\n"
		  "ratio = clamp(T / ref, 0.05, 1.15). Fade the contrast-shaped factor by range and thin coverage." },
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

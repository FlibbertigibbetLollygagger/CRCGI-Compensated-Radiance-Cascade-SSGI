# CRCGI v5.0 technical reference

See [installation and validation](validation.md), [local builds](tooling.md) and [the add-on contract](integration.md).

## 1. Frame order and controls

The compute manifest lists 53 potential dispatch entries. Several are mutually exclusive. The pixel technique follows stage 47 and keeps its history with explicit copies. At 1920 × 1080 the default divisors give 480 × 270 for GI and 960 × 540 for occlusion. View x points right, y down, z away from the camera. Luminance uses Rec. 709. In equations, `sat` clamps to [0,1] and `smooth` denotes smoothstep.

| Order | Work | Outputs and conditions |
|---|---|---|
| 1 | TM, Sky, SkyMap | Pixel TM computes conversion state. Compute folds TM into LumStats. Sky tint and directional map can share a compute dispatch. |
| 2 | Luma, Flow3 to Flow0 | Mipmapped luminance and chroma, coarse-to-fine block motion. |
| 3 | CamSamples, CamMotion | 16 × 9 refined samples and six camera state texels, including cut, speed and subpixel residual. The pixel build sums the fit in two small passes first (CamSums0, CamSums1). |
| 4 | GeoFull, Edges, Prep | Packed normals and fine coverage, optional edge marks, then aligned front depth, measured chord, thin coverage and pickup. |
| 5 | LumStats, MBMap, DepthPyramid or Pyr1–3, CamPose, Cube, Canvas | Screen statistics first, so everything after reads this frame's values. Then the optional bounce map, GI ray bounds, the camera's pose and the off-screen memory (the cube map in world-space mode, the canvas in the others). The pixel build sums the pose fit in four small passes first (CamTurn0–3). |
| 6 | ContactTiles, ContactFlat, Contact | Tiles of flat surfaces with nothing above them, one mask per slice and the open upward share. They run before the cascades, which use that share for sky light. |
| 7 | ProbeTable0 upward, then highest Cascade down to Cascade0 | Build probe frames before resolving rays from the farthest active level to the nearest. Indices start at zero in code. |
| 8 | ProbeAvg0, Gather, TemporalRaw, Atrous0–4 | Nearest probe reduction may fuse with Cascade0. Adapt GI history and filter the accumulated light. Pixel copies canvas and sky history here. |
| 9 | ContactTemporal, ContactBH, ContactBV | Unblurred occlusion history, separable blur and surround. |
| 10 | Resolve, Composite, EdgeAABlend | Compute resolves lighting or debug data to DenOut. Pixel resolves inside Composite. Final edge blending uses the composited scene. |
| 11 | History | The pixel technique keeps geometry, luminance, camera, GI, moments, age, distant cascades and temporal occlusion. Compute swaps paired resources. |

### Zero settings

- With debug views off, Intensity 0 removes the GI chain, including the min/max pyramid. Occlusion runs independently. Occlusion Amount 0 skips all six contact passes. With both off, only independently enabled conversion and edge work remain in compute.
- Broad Range or Broad Strength 0 gives zero broad steps. A zero mask thickness returns open visibility. Temporal Accumulation off or one history frame takes current visibility. Occlusion Blur 0 skips the horizontal pass and vertical filtering. The vertical stage still builds the reference surround from temporal visibility.
- Multibounce off or amount 0 skips MBMap. Secondary divisor 0 selects per-hit reads. A zero canvas margin removes the canvas. Its debug view can request the canvas even if the ordinary mode is off.
- GI denoise count 0 retains the final shaping step. Counts 1–4 write the result from the last active compute iteration. Count 5 uses all five. Pixel draws can still be submitted for disabled passes and discard before their expensive work.
- The GI variance guide is independent of the contact filter. The contact path has one filter and no selectable modes.

### Preprocessor definitions

Changing a definition reloads the effect. In the compute build the add-on reads the same definitions (effect scope, then preset, then global, as ReShade does), recompiles the kernels a change affects, resizes the textures and checks that it compiled with the same values as the effect.

| Name | Values | What it changes and what it costs |
|---|---|---|
| `CRCGI_RESOLUTION_DIVISOR` | 1, 2, 4 | The effect resolution of the geometry, the cascades and the GI filter. The main cost lever: halving the divisor quadruples the texels of every effect-resolution pass. Powers of two only, so the pyramids and the probe atlases divide evenly; any other value stops with an error that names the allowed ones. |
| `CRCGI_PROBE_DENSITY` | 100, 125, 150, 200 | Cascade probes per screen area in percent, at any effect resolution. Above 100 the probe grid alone grows (both axes by the square root); the geometry, the gathered light and the denoise stay at the effect resolution. The rays grow in proportion. |
| `CRCGI_CASCADES` | 4 to 8 (6) | Number of cascades. Cascade Reach sets how far the last one looks, so more cascades split the distance finer, with more directions far out, more passes and more memory. Unused cascade passes are removed from the technique. |
| `CRCGI_CANVAS_MARGIN` | 0 to 100 | The off-screen canvas border on each side, in percent of the screen. 0 removes the canvas passes. |
| `CRCGI_SECONDARY_DIVISOR` | 0, 1, 2, 4 | The multibounce map, as a divisor of the effect resolution. 0 removes the map and reads the bounce exactly per hit (five reprojected taps), which is slower. |
| `CRCGI_OCCLUSION_DIVISOR` | 0, 1, 2, 4 | The occlusion's resolution as a divisor of the screen; 0 follows `CRCGI_RESOLUTION_DIVISOR`. 1 is full resolution (sharpest, by far the most expensive). |
| `CRCGI_OCCLUSION_BLUR_STEP` | 1 and up | Nominal screen-pixel spacing. Default 2 in all tiers, with a minimum of one contact texel. |
| `CRCGI_ADVANCED_SETTINGS`, `CRCGI_EXPERT_MODE` | 0, 1 | Which settings the menu shows (see [the setting reference](#18-setting-reference)). Menu only: the kernels and the picture do not change, and the compute add-on keeps them out of its kernel cache key, so switching levels needs no recompile. |
| `CRCGI_EDGE_AA` | 0, 1 | The edge anti-aliasing of depth silhouettes. 0 removes its pass and the silhouette target. |
| `CRCGI_GI_CHECKERBOARD` | 0, 1 | Pixel build only (the compute add-on has a runtime switch for it): 1, the default, traces half of the settled far probes per frame. |
| Optimization switches | 0, 1 | Compute build only; see [the compute architecture](#14-the-compute-architecture). In the pixel-shader build they change nothing. |

`BUFFER_COLOR_SPACE` is set by ReShade (1 sRGB, 2 scRGB, 3 HDR10 PQ, 4 HLG) and is read for the automatic choice of the game's output signal.

## 2. Geometry from depth

ReShade gives an effect the final picture and the depth buffer, and nothing about the camera. Everything geometric is rebuilt from depth and the field of view.

### Depth tolerances

Linear depth is not uniform in meaning: a gap of 0.05 at depth 0.1 is enormous, at depth 0.8 it is small. Comparisons use a scale-invariant distance

`RelDepth(a, b) = |a - b| / (min(a, b) + 0.02 * DepthTolScale(min(a, b)))`

and the absolute offsets the code uses (ray drift limits, the epsilon of the depth separation) are multiplied by

`DepthTolScale(z) = lerp(1, z / DepthTolReference, DepthTolScaling)`,

which is 1 at the reference depth and proportional to depth elsewhere. With a very distant far plane (racing and flight games) the useful depth range is squeezed near 0, and fixed offsets tuned for an ordinary far plane become far too large there; Relative Depth Tolerances rescales them.

### Full-resolution normals (GeoFull)

A normal is rebuilt from a robust plane fit in inverse depth. Projected planes are affine in `w = 1 / z` across the screen, so a plane `w = w0 + a x + b y` (x, y in pixels) fits any flat surface exactly, whatever its slope or distance. GeoFull reads the 3 x 3 neighbourhood and starts from the smaller one-sided slope on each axis, which is the side of a depth step that still lies on the surface. It then runs two rounds of iteratively re-weighted least squares with weights

`k_i = exp(-r_i^2 / tau^2) / (1 + |o_i|^2 / 4)`,   `tau = max(0.004 w0, 2e-5 w0^2)`,

where `r_i` is the residual of tap `i` against the current plane and `o_i` its offset. A tap on another surface (a silhouette, a twig in front of a wall) has a residual many times `tau` and no say in the fit. The plane gives the normal directly:

`g = (a * width, b * height) / 2`,  `plane = (g / tanHalf, w0 - g . ndc)`,  `n = normalize(plane)`, flipped to face the camera.

Past the silhouette angle (the angle between the normal and the view ray falls below Silhouette Angle) the normal is blended towards the camera, because a surface seen exactly edge-on has no measurable orientation in a depth buffer.

The same pass marks thin features. Along x, y and both diagonals at one pixel, and along x and y at two pixels, it checks whether both opposite neighbours lie behind the pixel; the smallest such pair gives `ext`, and `thin = sat((ext / z - 0.003) / 0.006)`. A thin feature (a blade of grass, a wire) gets its normal turned towards the camera, because a normal rebuilt from a depth that changes within the object itself flips with every camera movement.

The pass also writes the depth silhouettes for the edge anti-aliasing, from the depths it has already read (see [Edge anti-aliasing](#11-edge-anti-aliasing)).

**Smoothed Normals** steadies the rebuilt normal over Normal Smoothing Radius effect texels. Where the four neighbours at that distance lie on this pixel's tangent plane (the second difference of the inverse depth is below a tenth of the footprint on both axes), the slope across the whole cross gives the normal: `g = (w(+r) - w(-r)) / 2 r` per axis, from depths twice the radius apart, weighted 4 to 1 against the pixel's own. That takes four depth reads. Elsewhere it averages the rebuilt normals of the four neighbours; Normal Smoothing Edge Stop weights each by `exp(-d^2)`, where `d` is its distance from this pixel's tangent plane in units of the footprint, so neighbours across a crease are left out. Because GeoFull runs once and every later stage reads its result, the smoothing runs once per frame.

### Effect-resolution geometry (Prep)

Each effect texel covers a block of `divisor x divisor` screen pixels. Prep reads a window around the block (3 x 3 at divisor 1, 4 x 4 at divisor 2, 8 x 8 at divisor 4: the block plus half a texel on every side) and fits the same kind of robust inverse-depth plane, this time through the **nearest** pixel of the block. Seeding with the nearest surface keeps thin geometry in front of a background alive at low resolution instead of averaging it into the wall behind.

The weighted normal equations are solved for `(w0, a, b)` by Cramer's rule, with weights `exp(-r^2 / tau^2) / (1 + (x^2 + y^2) / (c^2 + 1))`. Two rounds are run, one where more than 97 % of the window already lies on the plane. The share of the window that lies on the plane is the **coverage**. If fewer than three pixels agree with the nearest one (a speck, a single noisy depth), the nearest pixel that is not on that plane seeds a second fit.

Coverage measures how thin the feature is: `thin = 1 - smooth(0.08, 0.3, coverage)`. A solid surface is evaluated at the texel centre, which keeps the stored depth stable when the camera or the game's TAA jitter moves the picture by a pixel; it never invents an in-between depth, because the plane belongs to one surface. A thin feature is evaluated at its own pixel (`offset = o0 * thin`), because extrapolating its plane off the feature lands in empty space. The fitted depth is soft-capped against the pixel's own depth by an allowance of `zp * (0.02 + pixelAngle * span / sin(SilhouetteAngle))`, so a plane that tilts wildly at a silhouette cannot move the depth far.

The normal is GeoFull's at the chosen pixel, blended (with Smoothed Normals on) towards the normal of the fitted plane, then turned towards the camera on thin features by `normalize(lerp(n, -normalize(P), thin))`. The fitted plane `w = z0 + a x + b y` gives `n' = (a / dRx, b / dRy, z0 - n'.xy . R0.xy)` with `R` the view ray at depth 1 and `dR` its step per pixel, and the normal is `-n' / |n'|`. The blend weight is `sat(NormalSmoothTexels / 1.5) * (1 - max(thin, GeoFull thin)) * smooth(0.35, 0.75, coverage) * lerp(1, crease, NormalSmoothEdgeStop)`, with `crease = sat((n . n_plane - 0.5) / 0.4)`. The cascades and the contact occlusion (which takes the cascades' normal) get the steadier normal; GeoFull, and with it the upsample, the resolve and the silhouettes, keeps its own.

An upscaler or TAA shifts the depth by a part of a pixel every frame, so a blade or a wire at the border of a block is inside it in one frame and outside in the next, and the texel would flip between the feature and what is behind it. While the surface this texel held last frame, looked up along the motion, is at least 2 % nearer than what the block holds now and still present in the window (within 1.5 % of its depth), the texel stays on it. The hold works only toward the nearer surface and ends when the surface leaves the window, so nothing trails.

### Chord thickness

A depth buffer only shows front faces, so the thickness of an object has to be inferred. Prep measures it from the silhouette. From the texel's position it walks outwards along eight directions (both ways along x, y and the two diagonals), at 1, 2, 4, 8, ... pixels up to Thickness Search Range steps, and records the first distance where the surface ends: a sample that lies more than the gap behind or in front of the tangent plane,

`zs > max(zt, zc) + gap` or `zs < min(zt, zc) - gap`,  `gap = SilhouetteDepthGap * zc`,  `zt = (P . n) / (V(u) . n)`,

where `zt` is the depth the tangent plane has at that pixel. Ending the object at a surface in front of the plane matters: a branch next to another branch otherwise has no edge on that side, and its estimate flips between measured and unmeasured as the two move. Four rounds of bisection between the last distance on the object and the first one past its edge narrow the edge down to the exact pixel, because with the powers of two alone a pole that moves by one pixel would change its thickness by 40 %.

With the distances `d+` and `d-` to the two opposite edges along an axis, the thickness is the **chord**

`thick = 2 * sqrt(d+ * d-) * pixelAngle * z`,

the smallest over the four axes (a diagonal step covers `sqrt(2)` pixels, so a diagonal product is doubled). The name comes from the intersecting chords theorem: for a round cross-section, the chord perpendicular to the view through a point that lies `d+` and `d-` from the two silhouettes has half-length `sqrt(d+ d-)`. The estimate is exact for a cylinder seen side-on, the shape of most thin occluders (poles, trunks, branches, legs), and it falls to zero towards the silhouette, where a real round object is thin. Measuring along four axes instead of two keeps a pole or rope at 45 degrees from reading 1.4 times its width and pulsing in thickness as the camera rolls past it. An edge the search does not reach counts at its last step, so the estimate is then the least the object can be; wider objects are capped by Object Thickness anyway. A single wall border does not constrain the estimate, which is the intended behaviour: a wall is thick. The search leaves out what cannot change the result: the diagonals where neither axis found an edge (a pole at 45 degrees crosses both axes within 1.41 times its width), and distances past the point where the chord is longer than Object Thickness Cap.

The estimate is blended with last frame's at the position the picture moved from, in log space,

`thick = exp(lerp(log(thick), log(thick_prev), 0.7 * depthMatch * normalMatch))`,

Here `depthMatch = sat(1 - abs(zPrev - z) / (0.02 z))` and `normalMatch = smooth(0.8, 0.95, dot(n,nPrev))`. The previous geometry must be on screen, valid and in front of the sky threshold. A cut or disabled temporal accumulation bypasses this blend. Both logarithms use a floor of 1e-6.

The GI ray band starts at `min(chord * ThinObjectScale, ObjectThickness * z)`. The contact path uses the raw chord with its own single multiplier after the cap. The Object Thickness view shows the measurement relative to the cap, before either multiplier.

### Light pickup

Prep also stores the light a ray receives when it hits this surface (`Rad`, with mips for the cone blur):

- the picture is pre-filtered with five taps Pickup Blur apart (averaged as light), optionally converted with the tonemapper conversion, raised to Pre-Filter Gamma, and taken to linear light;
- a continuous surface weight `lum / (lum + T)` (`T` is Surface Bounce Threshold, lowered in pictures darker than an average of 0.35) and an emitter factor `smooth(EmitterThreshold, EmitterThreshold + range / 2, m) * smooth(1.8, 3.2, peak / avg)`, with `m = max(lum, 0.7 peak)`, `peak` the strongest channel, `avg` last frame's average luminance and `range = EmitterThreshold / EmitterSensitivity`, so only what stands out from the scene counts, with Emitter Boost on emitters (scaled by Emitter Influence: Brightness). The weight is continuous so a small change in shading can never flip a pixel between "source" and "not a source", which made grass tips glow and their bases go dark;
- the display range clips the strongest channels of a coloured lamp first and washes it out. What is left of an emitter's saturation `S = (max - min) / max` is raised to `1 - (1 - S)^(1 + EmitterColorBoost * emitter)` at the same hue and luminance; Emitter Influence: Color blends between grey and that colour;
- HDR Light Pickup expands bright sources by the inverse of the game's tonemapper, normalised so mid grey stays where it is, up to HDR Pickup Range;
- above Pickup Brightness Cap `c` the luminance grows logarithmically, `L' = c (1 + ln(L / c))` (value and slope are continuous), against fireflies. A hard limit would make a lamp and a sunlit wall equally bright. The cap comes after Emitter Boost and HDR Light Pickup. Where the picture is near clipping (peak channel 0.75 to 0.95) the true brightness is already lost, so there `c` moves with the emitter boost and the boost is not compressed again;
- **relit pickup**: where last frame's GI is known for this surface, the light it hands on is built from what the effect knows instead of from the game's baked lighting: the surface's reflectance (its hue at unit luminance and its detail, a ratio in linear light against a ring of radius Relit Detail Radius weighted by closeness to the fitted surface plane, which divides the slowly changing baked lighting out; held at or below 0.9) times the GI that reached it last frame. Emitters and bright, directly lit pixels keep the picture, because direct light is in the picture but not in the GI. Relit Pickup Bias blends the two.

---

## 3. Motion and the camera

### Optical flow

ReShade gives no motion vectors, so the motion of the picture is estimated by block matching. The pyramid's base (Luma) is the box average of each effect texel's screen footprint in YCoCg; with an even divisor each tap sits between four pixels and the bilinear filter averages them, so a quarter of the taps cover the block. Chroma tells apart two surfaces of the same brightness.

Each level searches a window around the bilinearly upsampled answer of the coarser one: plus or minus four texels at level 3, two at levels 2 and 1, one at level 0. A candidate's cost is

`cost = mean |Y - Y_prev| (5-tap cross) + |dCo| / 4 + |dCg| / 4 + 0.03 * sat(4 * RelDepth(z_prev, z)) + 0.004 * |offset|`.

The depth term breaks ties between similar-looking places by the surface they belong to; the small offset term prefers the predicted motion where the picture is flat. The previous frame is read once per grid point of the search window (`(2R + 3)^2` reads instead of five per candidate) and every candidate takes its taps from that grid. A near-tie between two candidates that are far apart marks the match as **ambiguous**. The output is the motion in screen pixels, the match error plus `0.006 * ambiguity` (read everywhere as the motion confidence `exp(-max(err - 0.01, 0) * MotionRejection)`) and the ambiguity.

### Camera motion and the field of view

The field of view cannot be derived from depth alone: scaling the view plane keeps every plane a plane, so a wrong field of view still gives consistent normals on flat ground and only shows as speckle on curved geometry. It can be measured from motion, though. A camera turn by an angle `w` moves a point at screen position `x` (-1 to 1) by `w / t + w t x^2`, with `t = tan(fov / 2)`; the edges move further than the centre by an amount that depends only on `t`.

CamSamples measures the motion at a 16 x 9 grid to a fraction of a pixel. In each cell it picks the best of 25 places to measure, from the eigenvalues `l1 >= l2` of the patch's summed gradient products relative to its brightness squared: `max (min(l2, 0.5) + 0.1 min(l1, 0.5)) (1 - |o|^2)`, a corner before an edge before nothing. There it runs a zero-mean 5 x 5 patch search (insensitive to exposure changes) around the flow, then solves for the bottom of the cost's bowl from its eight neighbours, `e = -(H + damp)^-1 slope`. Each sample is weighted by how much texture it has, how unique its best match is, and how good it is. It also keeps the direction across the edge it sits on and the share `l2 / l1` it knows the motion along the edge by, because an edge can slide along itself.

The camera's speed and mean motion are averages over these points, weighted the same way, so a flat wall in view does not read as a still camera.

CamMotion fits nine parameters to the 144 samples:

`dx = -a1 - a2 asp^2 x^2 + b2 x y + c y / asp - tx / z + tz x / z + s x`

`dy =  b1 - a2 asp^2 x y + b2 y^2 - c x asp - ty / z + tz y / z + s y`

(`a1, a2` yaw, `b1, b2` pitch, `c` roll, `tx, ty, tz` the camera's own movement, `s` a zoom during the frame). The movement terms shrink with `1 / z`, which the depth buffer separates from the turn. The normal equations are accumulated in one pass and solved by Cholesky decomposition; a second pass re-weights every sample with a Cauchy weight `1 / (1 + r^2 / 1.5^2)` (residual in pixels), which removes moving objects and bad matches. The field of view follows from the turn terms:

`t^2 = (a1 a2 + b1 b2) / (a1^2 + b1^2)`,

and its variance from the fit's residual variance propagated through the Jacobian of that ratio. A Kalman filter merges the measurements over time (`g = P / (P + V)`, `t += g (t_m - t)`, `P *= 1 - g`). A measurement whose own uncertainty is larger than a fraction of the value (between 50 % and 5 %, set by Automatic FOV Strictness) is ignored, so a still camera or a sideways movement keeps the last estimate. Two measurements in a row more than three standard deviations off on the same side are a real change (a zoom, aiming down sights): the estimate's uncertainty is raised to the size of the change, and it follows at once.

### Upscaler and TAA jitter

At each valid grid sample take the refined pixel displacement minus Flow0. Ignore a residual if either absolute component reaches 1.5 pixels. Form the confidence-weighted mean m0, then compute a second mean m with weights `confidence / (1 + dot(r-m0,r-m0)/0.5625)`. Let W be their sum. For W ≤ 2 or an invalid mean, the correction is zero. Otherwise the component-wise shift is

`J = clamp(sign(m) * max(abs(m) - 0.04, 0), -1, 1) * smoothstep(2, 12, W)`.

HistoryUV subtracts `(Flow0.xy + J) * PixelSize` from the current UV. Thickness and relit pickup use this convention too. The residual is estimated from what reaches ReShade. It cannot retrieve a game's private motion vectors, identify its precise jitter sequence or recover missing depth samples.

## 4. Radiance cascades

### Layout

Every cascade is a grid of probes on the surfaces, each with a tile of `N x N` directions over the hemisphere around its normal. Cascade `c` (counting from 0, the nearest) has tile `N_c = 2 * 2^c` and one probe every `N_c` effect texels (closer by the square root of `CRCGI_PROBE_DENSITY` / 100), so the number of probes falls by four per cascade and the number of directions rises by four. A cascade's atlas stores one texel per (probe, direction) pair; all cascades have roughly the same texel count.

A cell `(i, j)` of the tile maps to a direction by the Shirley-Chiu concentric map from the unit square to the unit disk, lifted to the hemisphere with `z = sqrt(1 - |d|^2)`. The map is area-preserving and continuous, so every cell covers the same solid angle in projected (cosine-weighted) measure, and the cells of a finer tile nest exactly inside the cells of a coarser one, which the merge relies on. Probe frames come from a branch-free orthonormal basis (Duff et al.).

### Intervals and the penumbra criterion

Each cascade traces only its own interval of distance along the ray. The interval layout follows from a penumbra criterion: in cascade `c` neighbouring directions are `sqrt(2 pi) / N_c` radians apart, so at a distance `r` two neighbouring rays are `r sqrt(2 pi) / N_c` apart. A cascade can resolve light up to the distance where that spacing reaches its probe spacing, `N_c * divisor` pixels:

`end_c = N_c^2 * divisor / sqrt(2 pi)` (in screen pixels), growing by a factor of 4 per cascade.

The cascades before Reach Applies From Cascade keep this layout. From that one on, the ends are spread geometrically from the end of the last natural cascade to Cascade Reach times the screen diagonal (the logarithmic split of cascaded shadow maps), `end_c = end_b * growth^(c - s + 1)` with `growth = (reach / end_b)^(1 / (cascades - s))`. The reach then sets where the far cascades sit and how long they are, and nothing else.

### Rays

A ray starts at the probe, lifted off the surface by Perspective Ray Lift effect texels along the normal. Its screen direction is the projection of the 3D direction, `v = z_O D.xy - D.z O.xy`. A straight 3D ray projects to a curve in depth:

`z(d) = z_O / (1 - d k)`,  `k = pixelAngle * z_O * D.z / |v|`,

after `d` screen pixels. The depth changes in proportion to the depth it starts at, and bends towards the ray's vanishing point; this is exact for any distance from the camera. With the Slope heuristic, the Field of View is replaced by Ray Depth Slope (the view-plane height of the screen) for games whose field of view keeps changing. The drift is soft-capped at Ray Depth Drift Limit times `DepthTolScale`, which keeps a ray near the camera from leaving the depth of everything around it within a few texels.

Each cascade marches Ray Steps (near for cascades 1 and 2, far for the rest) evenly over its interval, starting at an offset in the first step. The offset is interleaved gradient noise of the texel, and with Ray Jitter Accumulation it moves every frame along an R2 low-discrepancy sequence, so the temporal accumulation integrates the whole step instead of one point. Rays Per Cell places 2 or 4 sub-rays in each direction cell on the quadrant centres (one ray takes the centre, three a centred rank-1 lattice), and the jitter moves the whole pattern within the cell. Adaptive Ray Count traces four rays on probes whose history is new and one fewer on probes whose history is settled. The probe table decides with hysteresis, so a probe near the threshold does not flip between the two every frame: a probe goes back to full rays at once when its history is younger than 4 frames or its geometry agrees for less than a quarter, and it saves rays only once its history is at least three quarters of the accumulated frames `N` old and its geometry agrees by at least `0.7 + 0.2 * hash` (a per-probe offset that spreads the switch-over); in between it keeps its last class. With a still camera, a settled probe's jitter step is damped, `w *= 1 - 0.75 * still * smooth(0.6, 0.75, age / N)`, so its sampling pattern rests instead of moving the converged light.

Cascade Cross-Fade continues each ray into its parent's interval with the same step and fades this cascade out across that zone, which removes the seam where one cascade hands over to the next.

### Hits

A ray hits a surface when its depth falls in that surface's band:

`hitLo = z_s - HitFrontTolerance * thick`,  `hitHi = z_s + thick`,

`thick = min(objThick + |dz_step| + min(slopeStep, z_s / 4), HitThicknessCap * z_s) * darkMul`,

where `objThick` is the capped chord thickness, `dz_step` the ray's own change in depth during the step, and `slopeStep = z_s |n.xy . dir| / |n . (u, 1)| * stepView` the surface's change in depth across one step. A longer step gets a thicker band in proportion, the way a shadow-map bias grows with the cascade's texel size, so no per-cascade multiplier is needed. Dark Surface Light Absorption thickens dark surfaces (`darkMul = 1 + 2 * block * (1 - smooth(0, 3 * T + 0.005, lum))`, with `T` the Surface Bounce Threshold scaled by `clamp(average luminance / 0.35, 0.1, 1)`), which turns the game's own shadowed areas into occluders. From the fourth cascade on, the band spans the whole depth range of the step's footprint from the min / max pyramid, so relief inside a coarse step needs no guessed thickness.

An exact early-out skips everything for a step whose ray is in front of the surface by more than the widest band the surface could ever have, which is most steps of a ray in open space.

A hit's light is weighted by:

- **depth separation**: `sepW = 1 - smooth(limit * (1 - softness), limit, |relSep|)`, `relSep = (z_s - z_P) / (z_P + 0.5 DepthEps)`, with the limit scaled by `0.75 / max(|n . v|, 0.25)` (tighter head on, looser on grazing surfaces), relaxed by Far Cascade Separation Relax per cascade and tightened by Foreground-to-Background Block for emitters in front of the receiver. A distant background must not light a near object through a gap;
- the **facing check** `lerp(1, sat(n_s . -D * 10 * slope + bias), intensity * reliability)`: a front/back test with a narrow ramp that absorbs normal noise, because a matte surface has the same radiance from every front angle. Its reliability fades with thickness, because a thin object's normal is noise;
- **translucency**: a surface hit from behind that carries the thin-feature mark `h` passes at least `0.25 h` of its light (leaves, grass, cloth);
- **flat emitters** (cascades 1 and 2, with Emitter Influence: Brightness above 0): a ray passing closely in front of an emitter with no depth of its own, such as a decal or lamp face, takes its light;
- the **falloff** `1 / (1 + 16 * HitDistanceFalloff * t^2) * lerp(1, 1 - z_P, ProximityCameraDistanceInfluence)`, with `t` the travel as a fraction of the full reach. It is free of resolution and divisor.

A ray that leaves the screen marches on through the off-screen canvas, or, in the near cascades, picks up the remembered texel next to the border (or the border pixel) as a hit under the same rules, at 0.8 of its light (a fixed constant since 3.1; it was the Screen Edge Extension setting).

### Merging

A cascade texel's result is `L = near + a * parent(dir)`, with `near` the light its own rays found and `a` the share of its rays that escaped. The two transfers below change the farther light and the merged colour. The parent value of a direction comes from the four bilinear parent probes. The direction's four child directions (the cell split in four) are re-expressed in each parent's own frame, looked up in that parent's tile (bilinearly between its cells with Bilinear Direction Merge), and averaged with the parent weights (each parent's light is also scaled by its segment visibility, below). A child direction below a parent's horizon (`D . n_parent <= MergeHorizon`) is skipped for that parent, so light from behind a surface never crosses into a probe on the other side of a crease.

The parent weights are computed once per probe in the probe tables:

`w_j = bilinear_j * ProbeWeight`, and a parent adds `w_j * SegmentVisibility_j * light_j`; the sum is divided by the sum of the `w_j` alone,

`ProbeWeight = exp(-RelDepth * K) * (n . n_j)^ProbeNormalPower` (relative depth and normal), or `exp(-d^2 K / 4) * sat(0.75 n . n_j + 0.25)` with `d` the parent's distance from the receiver's tangent plane in probe spacings (surface plane), `K = ProbeDepthSharpness / (1 + MergeSharpnessFalloff * level)`.

Merge Visibility checks three points along the straight segment from the child probe to each parent against the depth buffer, so light does not leak through a thin wall between a probe and its parent. A hidden parent is not renormalised away: its share of the light is lost, not handed to the visible parents. The four visibilities travel in the probe table's R.w (6 bits each).

At each point a surface at depth `z_s` blocks by `smooth(1, 4, (z_ref - z_s) / (tol * P.z))`, with `tol` Merge Visibility Tolerance: it starts to count once it stands out by the tolerance and counts fully at four times that. The first merge reads one texel. From the second merge on, a footprint a quarter of the parent spacing wide is tested as four quarters, each by the nearest surface the depth pyramid holds for it, and the point is blocked by the share of quarters that block. A wall blocks in full, a few blades of grass in part. With `kC = sat(c / 3)` for the child's cascade index `c`, the tolerance becomes `tol * lerp(1, max(tol / 0.3, 0.9), kC)` and the reference depth `lerp(P.z, min(P.z, zPlane), kC)`, where `zPlane = |n . A| / (|n . ray| + |grad| . halfFootprint)` is the nearest depth the child's tangent plane reaches inside the footprint, so a flat or sloped floor never blocks itself.

An object blocks only as far back as it is thick: with `body = min(thick, HitThicknessCap * z_s) + tol * P.z`, the test is scaled by `1 - sat((P.z - z_s) / body - 1)`, so two probes on the wall behind a pillar still see each other. Where the blocker is itself a light source the result is scaled by `1 - EmitterFactor * EmitterVisibilityInfluence`, so a lamp does not hide the light behind it.

Cascade Level Energy Transfer and Color Transfer apply once per merge, from Energy Carry From Cascade on, with `s = log2(end_{c+1} / end_c) / 2` steps (1 for a factor of 4). Because the farther cascade has already had its own merges, their effect grows toward the near cascades.

The energy transfer is a gain on the farther light: `far = a * parent * MergeEnergyCarry^s`. It is a brightness control, not energy conserving: above 1 an evenly lit field gets brighter too.

`L = near + far`.

The colour transfer is a von Kries adaptation of `L`, at unchanged luminance, toward the white `W` of its colourful parts (near and far, weighted by saturation times luminance). In cone space `LMS' = LMS * (W / L_white)^k`, with `k = sat(2 (MergeColorCarry^s - 1))` times the share of the light those parts make up.

The result does not get more saturated than the most saturated part, so repeated merges cannot run away, and a small coloured source cannot tint a large neutral field. Below 1 the merged light moves toward grey.

### Interpolation

Where the probes that are read together found very different amounts of light, for example one hit a lamp and the next one missed it, their value moves from the bilinear one towards the average over the surface,

`gap = amount_c * sat(sigma / mean)`,

with `mean` and `sigma` the average and the standard deviation of their brightness, each probe weighted by its surface match and by `sat(4 * bilinear)`. The second factor lets a probe at the border of the group fade out before the group changes; comparing the darkest with the brightest probe instead switched the filling on in whole squares around a lamp. The weights add up to the same, so what a gap gains the probes around it give, and the light as a whole stays the same. Interpolation: Cascades sets `amount_c` per cascade. Interpolation is off by default. When it is on, Interpolation Stage chooses where it runs: before accumulation and denoise (in the merge and the gather), after accumulation (on the accumulated light in the first denoise pass, the default), or after denoise (in the last pass). There it takes six taps spread over a disc of each cascade's probe spacing, turned from texel to texel and from cascade to cascade; taps at fixed places left, right, above and below printed a cross of copies around bright objects. After accumulation, the light that was filled in is added to the variance, so the remaining a-trous passes smooth it. Only one stage runs, and none adds a pass.

### Probe tables and probe placement

Everything a probe's texels share is computed once per probe: where the probe sits, its history validity, its four parent weights and its four history weights. A probe considers five candidate texels of its tile (the centre and four taps a quarter tile away) and ranks them: a solid surface first, then a thin feature, then the sky. Thin features cover a texel in one frame and miss it in the next; a probe that jumps onto and off a pole re-traces from a different surface every frame, which made the cascade samples crawl along thin objects whenever anything moved. Among the best rank the fine cascades keep the centre when it qualifies; the coarse cascades (probes 16 and more pixels apart) take the median depth, so they do not jump between a near and a far wall either.

### Far-cascade accumulation

From Far Cascades: Accumulate From Cascade on, every cascade keeps its own history: the four probes around the position the picture moved from, each counted only if it sat on the same surface (depth within Depth Change Guard, normals within about 45 degrees), blended over

`frames_c = min(TemporalFrames * Growth^(c - start + 1) * Frames_c, 64)`,

with `Frames_c` the cascade's own multiplier. Edge Sharpness, Light Change Guard and Jitter have one per cascade as well. Blur moves the place where a cascade reads its history by a quarter of a probe times its value, to another corner every frame, so the history takes in the neighbouring probes on the same surface through the four reads the reprojection needs anyway. For cascade 1 (the nearest, whose light is the final light) these multipliers scale the GI's own accumulation and denoise.

The probes' history tests also allow for depth jitter: with a still camera, a history depth that lies between the depths of the probe's four lattice neighbours counts as the same surface. A change of colour at the same brightness clears history as a drop does. A rise in light much larger than the noise is let through faster (Light Change Guard), so a lamp switched on reaches the far range at once. Far Cascades: Jitter moves each accumulated probe within the middle half of its tile every frame, the same offset for the cascade and the merge that reads it, so the history averages the tile instead of one point; this removes the static pattern of the long cascades. The merged result is what is stored, so the cascades below merge against the accumulated one. A drop is measured against the history's own brightness (`max(L_h - L - margin, 0) / L_h`, margin a quarter of the two summed) and clears the history at half the drop tolerance, so bright light does not linger on a surface that has gone dark. The probe history has no trust when none of the four history probes lies on this surface, and an uncertain motion match can remove it entirely.

---

## 5. Multibounce

A hit surface hands on, in addition to its picked-up light, the GI that last frame's accumulation put on it, as light of its own colour. Two things make this stable.

**Penumbra-matched reading.** The bounce is read over the penumbra of the ray that found the hit. At travel `r` in cascade `c` neighbouring rays are `r sqrt(2 pi) / N_c` apart, so the patch is

`wTex = r * sqrt(2 pi) / (N_c * divisor) * MultibounceSpread` effect texels wide.

Near hits are resolved tightly, far hits over a wider patch, so the bounce spreads in proportion to the distance it travels. With the map, this is one fetch of the multibounce map at `lod = log2(wTex / secondary)`. Without it, five reprojected taps, each weighted by depth and normal agreement with the hit surface, so light stays on its plane: a lit floor reaches the wall of a corner by bouncing, not by being blurred into it.

**Colour and energy.** What is seen of a surface is its reflectance times the light that reached it. Taking the seen colour as the reflectance would hand on red light to a red-lit white wall, and the bounce would grow more saturated with every frame (the colour runaway of single-coloured rooms). The reflectance chroma is therefore adapted to the light, in the manner of a von Kries transform:

`c = chroma(seen) / lerp(1, chroma(E), share)`,  `share = sat(rho * lum(E) / lum(seen))`,

normalised to unit luminance and to no channel above 1, where `E` is the GI arriving at the surface (known) and the remainder of the seen brightness is taken as white direct light. A bounce is then never more saturated than the surface is. The returned light is

`bounce = rho * c * E_p * MultibounceAmount * GI Intensity * left`, `left = 1 - RelitBias * RelitReflectance`,

clamped to `0.9 * left * E_p` in every channel with one common scale, so the hue is kept. Reflectance times gain below 1 makes the series of bounces between frames converge for any colour and any setting; with GI Intensity and Multibounce Strength above 1 it would not, so this is the one clamp the physics requires. `E_p` is the accumulated GI with the most that the cascade transfers can have added divided out, so their gains do not compound from frame to frame. The multibounce map gathers that GI at two ranges (five near and four far taps), each tap kept only on the same surface.

---

## 6. Sky light

The sky tint is the chroma of up to six sky samples near the top of the screen, blended with the custom colour by Sky Color Source and Blend and desaturated by Sky Tint Saturation. With the directional sky map, each of its 64 x 32 texels averages the sky pixels of its patch of the screen; patches where no sky is visible keep last frame's colour with a confidence that fades by 2 % per frame, and the map is stored premultiplied by that confidence, so its mips fill the gaps with the surrounding sky.

ProbeAvg0 weights each direction by the Diffuse Model. Lambert is 1; Burley is Disney's diffuse term, relative to Lambert and averaged over the light directions of the cell:

`f = (1 + g / 21) (1 + g (1 - n.v)^5) / (0.9762 + 0.0794 r)`,  `g = 2 r (l.h)^2 - 0.5`.

A cell covers a quarter of the hemisphere. Its middle direction has `(1 - n.l)^5 = 0.00004`, so evaluating the light side there removed it; the cosine-weighted mean over the cell is 1/21. The denominator is chosen so a surface seen head-on reflects as much as with Lambert. At grazing views the ratio runs from 0.70 (smooth, light from behind the surface) to 1.78 (rough, light from behind the camera).

The roughness `r` starts at Diffuse Roughness `r0`. The picture and the depth hold no material data, so Roughness From Detail `k` moves it by two measurements over the four neighbouring texels of the same surface: the grain of the picture, `G = 2 min(b_x, b_y)` with `b = |l_- + l_+ - 2 l| / (l_- + l_+ + 2 l + 0.08)` along each axis (second differences, so shadow edges and lighting gradients score 0), and the spread of the normals, `V = 1 - |mean n|`:

`r' = r0 * lerp(0.6, 1.4, sat(8 G))`,  `r = lerp(r0, sat((r'^4 + min(4 V, 0.36))^(1/4)), k)`.

The second is the usual widening of a lobe by the variance of the normals under it. This is an estimate: a painted pattern reads as grain.

For the sky, ProbeAvg0 weights each direction of the nearest cascade's probes by its transmittance (the share of its rays that reached nothing) and by how sky-facing it is (`smooth(SkyDirLow, SkyDirHigh, -D.y)`), and looks up the sky map in that direction. Directions that leave the view frustum use the screen border they lean towards. The share of sky a probe sees is the smaller of what the merged cascades left open and what the broad stage of the occlusion found open above it last frame, and it is scaled by `sat(seen / (1 - MergeSkyTolerance)) / seen`. The first covers hallways and big overhangs, the second eaves and ledges finer than the probes. In world-space mode a ray of the last cascade that found nothing is looked up in the cube map before it counts as open sky (Sky Enclosure Detection), so a room keeps its ceiling after it leaves the screen. On a remembered hit, Sky Enclosure applies in full to surfaces up to 3 times the receiver's depth; by 12 times it is scaled by how far the surface faces the ray, so distant terrain does not close off the sky.

The occlusion passes run before the cascades, so the open-above share is the current frame's and is read at the probe itself.

With Burley, ProbeAvg0 also blends a broad highlight about the mirrored view direction, taken from the same nearest-cascade cells: `lerp(diffuse, lobe, 0.25 * (1 - roughness))`, with cell weights `max(D . R, 0)^lerp(8, 2, roughness)`. It replaces part of the diffuse light rather than adding to it.

The gather adds

`sky = tint * SkyColorInfluence * sat(vis / SkyVisibilityNorm)^SkyOcclusionContrast * edgeFade`,

so open places receive the sky and enclosed places do not. Sky Light Strength is linear light, like everything it is added to. It scales every sky control: Merge Sky Occlusion Tolerance, Sky Occlusion Contrast and Sky Fully-Open Threshold show only as far as it does. The sky is an ambient layer gated by the cascades' visibility, not a capture of the sky's radiance.

---

## 7. The off-screen canvas

The canvas has three modes. Fading and permanent memory extend the screen by a margin; world-space mode keeps a cube map around the camera (below).

The canvas extends the effect-resolution screen by a margin on each side and remembers what left the screen. On screen it stores each texel's outgoing light (its pickup and its multibounce, so a ray that finds a remembered surface gets its bounce too) and, in a second RGBA32F texture, four values: its distance from the camera (`z * |view ray|`, which does not change when the camera turns), its contact occlusion (from last frame's shown occlusion, times Canvas Occlusion Memory), its cascade enclosure (one minus the visibility the cascades measured there) and its trust. The occlusion and the enclosure are stored only where the occlusion texel lies on the same surface as the canvas texel (`RelDepth < 0.05`), so a texel at a silhouette never takes the occlusion of the wall behind it. Off screen it reprojects last frame's canvas.

The reprojection treats the motion at the nearest border pixel as a camera turn: the shortest rotation that carries the border's view ray into its previous direction is applied at the canvas texel's own view angle. A remembered point far outside the screen then moves as far as a turn really moves it; a plain shift at the border's speed would leave it trailing behind, more the farther out it is. Where the border's motion match is poor, the camera's mean motion (CamState texel 4) is used instead.

The light stays as it was seen; only its trust fades. Fading memory multiplies the trust by Canvas Memory per frame, and both modes multiply it by `exp(-0.05 * SpeedFade * max(speed - 1.5, 0))`, with the speed in percent of the screen height per frame. A ray uses a texel with the trust curve `w^2 (2 - w)` (CanvasTrustCurve), so the long tail of almost-forgotten texels counts for less than its value and stale light fades out smoothly. A camera cut (CamState texel 4: the 3 x 3 grid's pattern no longer correlates with last frame's after one global gain, and it differs by 15 % on average, or by 35 % whatever the pattern) empties the canvas.

A ray that leaves the screen through a remembered place carries what the canvas stored about it: along its last on-screen steps it keeps the largest remembered occlusion and enclosure, each weighted by `near = overlap * CanvasTrustCurve(trust)`, and if it leaves without a hit it counts as blocked by `1 - (1 - occ) * (1 - 0.5 * encl)`. A ray that exits under a remembered overhang is then not counted as open sky.

### World-space mode

The cube map has six faces of up to 384 x 384 texels, seen from an anchor point. It keeps, for every direction, the light, its trust, the distance, the surface's normal, its contact occlusion and its enclosure. What is on screen is written anew every frame; everything else stays where it is, so turning away and back costs nothing.

CamPose follows the camera. It fits a turn `w` and a movement `T` to the measured motion of the 144 points with the field of view as it is known:

`t a dx = -wx vx vy + wy (1 + vx^2) - wz vy + (vx Tz - Tx) / z`,  `t dy = -wx (1 + vy^2) + wy vx vy + wz vx + (vy Tz - Ty) / z`

in four rounds: plain least squares, then with weights that fall off beyond 8, 3 and 1.5 pixels. Six unknowns need only a handful of points. The movement is held back slightly, so where the depth does not tell it from a turn it counts as a turn; with next to nothing to measure, the picture's mean motion counts as a turn. The turns are multiplied up as a quaternion. When the camera is more than 1.5 texels away from the anchor at the median distance, the map is moved to the new place, `r' = |v / |v| * r(v) - at|` with `v = d r + at`, in three fixed-point steps.

Canvas Light Change Clearing multiplies the trust by `exp(-6 * clear * max(|ln(light / lightPrev)| - 0.03, 0))`, with the light of nine places matched along the motion: what is remembered belongs to the light before the change. A camera cut empties the map. Where the light is forgotten, the shape of the place is kept and still blocks.

A ray that leaves the screen marches on against the remembered distances, with the hit rules of section 4 and the light weighted by its trust.

---

## 8. GI filtering, upsample and composite

### Gather

Each effect texel reads the nearest-cascade probes around it with tent weights over a 2 x 2 or (with Gather Smoothing) 4 x 4 probe neighbourhood, times the probe weight against the texel's own surface. The result stays physical light: the bounce shaping is applied after the filter, to what is shown only.

### Temporal accumulation

Before anything is accumulated, the raw GI is clamped to `mean + 3 sigma` of its 3 x 3 neighbourhood (fireflies). The history is read bilinearly at the position the picture moved from, each of the four taps weighted by depth agreement (Depth Change Guard) and normal agreement. With a still camera and a confident match, a tap whose history depth mismatches the pixel's is tested against the range `[zLo, zHi]` of the pixel's own 3 x 3 depths (sky left out) instead of against `z`: `RelDepth(h, clamp(h, zLo, zHi))`. A history depth inside that range is an edge that moved within the pixel (upscaler depth jitter), not a new surface. The range widens with `sat(still * confidence * smooth(0.2, 0.5, mismatch / guard))` and is just `z` otherwise, so a moving camera is unchanged; the normal test's lower bound eases from 0.6 to 0.45 by the range's width in guards. The neighbours are read only where the centre tap mismatches; the luminance clamp below still bounds the history. The light-change guard compares this frame with the history beyond the pixel's own noise:

`dz = 2.5 sqrt(var)`,  `rise = max(L - L_h - dz, 0) / (|L| + |L_h| + 0.002)`,  `drop` likewise,

`lightOk = sat(1 - rise / guard) * sat(1 - drop / (guard * (1 + 3 * escaped)))`,

where the variance comes from the accumulated luminance moments once the pixel is a few frames old and from the neighbourhood before that. A drop where the cascades' rays escaped is mostly missing data, not a real occluder, so it is tolerated more. A change of colour at the same brightness counts as a light change too. The history luminance is clamped to `mean +- k sigma` of the neighbourhood, with `k = lerp(1.25, 8, motionConfidence)`: tight where the motion is uncertain, loose where it is trusted. The blend weight is

`w = (1 - 1 / min(age + 1, N)) * lerp(0.5, 1, confidence) * continuity`,

and the luminance moments `(L, L^2)` are accumulated with the same weight, so every pixel knows its own variance.

### Variance-guided a-trous filter

Up to five passes (Denoise Iterations, 5 by default; the passes past the count are not dispatched) of a 5 x 5 B3-spline kernel (`3/8, 1/4, 1/16` per axis) with the tap spacing doubling every pass (`DenoiseStep * 2^i`, shrunk with depth by Denoise Distance Shrink), as in SVGF (Schied et al. 2017). A tap's weight is the kernel weight times

- a geometry term: the tap's distance from the centre's tangent plane in footprints (`exp(-d^2 * sharpness)`), or its relative depth (`exp(-24 * RelDepth * sharpness)`), or its absolute depth difference;
- a normal term `sat(0.75 n . n_t + 0.25)^power`;
- a colour term `lerp(1, exp(-(dY + dC / 2) / ((4 sigma + 0.05 L + 0.0001) * strength)), VarianceGuide)`, in YCoCg so a red bounce next to a green one of the same brightness is not blended.

`sigma` is the standard deviation of the accumulated mean, `sqrt(var / min(age, 12))` in the first pass, propagated through every pass as `sum w^2 var / (sum w)^2`. Where the light is clean the filter stops at small differences; where it is noisy it blends more. From the third pass on, a texel whose propagated variance has settled (below `1e-9`, with Variance Guided Denoise above 0.5) reads only the inner 3 x 3 of its taps: the outer ring would have no weight worth its fetches, so a converged, still picture costs less per pass.

The pass Denoise Iterations ends on applies the **bounce shaping** to what is shown only: Bounce Saturation, the three hue filters (`lerp(c, lum, (1 - smooth(0, width, hueDistance)) * strength)`), the colour temperature (a white balance: red and blue scaled by up to plus or minus 15 % in opposite directions, divided by the luminance of the gains so a grey keeps its brightness), the bounce contrast curve (`c * clamp((lum / pivot)^(contrast - 1), 0, maxGain)`) and Dark Area Boost against the log-average screen brightness. None of it reaches the history, the multibounce or the relit pickup, so none of it can compound between frames.

### Upsample and composite

Each screen pixel takes the four nearest effect texels, weighted bilinearly, by depth (the texel's distance from the pixel's tangent plane in footprints, or its relative depth) and by `sat(0.75 n . n_t + 0.25)^power`, with the receiver normal taken from GeoFull at the pixel itself. A thin feature that matches none of the four takes the closest one in depth. The bilinear mode reads the filtered GI directly.

Surface Albedo Response multiplies the GI by an estimate of the surface, `detail * chroma`, where `detail = 2 c / (c + m)`, `c` is the pixel's luminance in light, `m` the average around it and `chroma` its colour with no channel above 1. Mortar, dirt and seams so receive less light and coloured surfaces take coloured light. The plain ratio `c / m` holds the reflectance detail but also every shadow edge and highlight; `2 c / (c + m)` follows it with half the slope around the mean and never passes 2.

- **Lambert** applies it as `lerp(1, min(detail * chroma, 1), response)`.
- **Burley** applies it as `(detail * chroma)^response`, with no white floor; where the strongest channel passes 1 it is compressed toward at most 1.25, all three channels scaled together.
- **Lone shadow edges.** Where `detail` is far from 1 and the picture changes along only one screen axis (sampled 6 pixels out), `detail` is eased back to 1, so a shadow edge does not print into the bounced light. Texture that changes along both axes keeps its detail.

The occlusion factor `F` (section 10) multiplies the GI and darkens the game's picture by 65 % of itself when Occlusion Amount is positive. The picture is taken to linear light, the GI is added there, and the sum is encoded again.

Without an imported fog profile, the compute build can estimate a veil (Estimate fog without a profile): much depth variation within a few texels together with little luminance contrast, beyond depth 0.12 and only in pictures that are not dark. It dims GI and occlusion by Layer attenuation and lets fully veiled contact tiles count as flat. It is a heuristic and can mistake plain distant surfaces for haze.

How the added light is kept from clipping depends on Added Light Response (section 12). At its default of 1 the response curve alone does this. Below 1, Highlight Rolloff also applies a soft limit against the headroom left above the pixel, with a strength of `GIHeadroomRolloff * (1 - LightResponse)`, using one factor for all three channels so the hue of the GI is kept:

`H = max(max_c(peak - base), HeadroomFloor)`,  `m = max_c(gi)`,  `added = lerp(gi, gi * H (1 - exp(-m / H)) / m, rolloff)`.

The limit approaches white smoothly instead of clipping, and the game's own image is never compressed. A pixel nearer than Sky Rejection Depth on a picture with no depth range at all (a menu, a map) is left as it is.

---

## 9. Convergence

GI defaults to 16 history frames, the occlusion to 8. Motion, invalid history, camera cuts and changing coverage can shorten the effective history. GI still uses per-pixel age, luminance moments, separate far-cascade accumulation and still-camera damping. The occlusion sequence is spatially interleaved and fixed across frames.

## 10. Chord-thickness ambient occlusion

### Geometry ownership

For contact cell i on an axis of length C and screen extent S, sample the full-resolution pixel at `floor((2i+1) S / (2C))`, using its center. The surround uses the same anchor, including at odd resolutions. Receiver normals come from four depth-matched Prep texels with a local fallback.

Prep stores front depth and chord together in GeoN.zw. A point sample keeps them paired. The contact stage reads full-resolution depth z at a pixel center and checks the corresponding geometry depth g. Both stages use

`match = 1 - smoothstep(0.01, 0.04, abs(g-z) / max(z,1e-5))`

`thickness = min(chord, ObjectThickness * z) * BitmaskThickness * match`.

The defaults are 0.015 for the cap and 0.2 for the multiplier. Broad samples use the same front for g and z. A background depth visible through a ladder gap cannot become a foreground rung's back face via a pyramid interval. No extra depth pyramid is built for occlusion.

The receiver thin factor is the maximum of the local mark, the matched coarse coverage mark and a four-axis test at ±4 pixels. The latter uses the largest positive minimum of the two depth gaps on each axis, with a smooth transition from 0.3% to 0.9% of receiver depth. At 0.999 the result is open. Contact rejects marked fine blockers above 0.5. Broad rejects a new blocker when its own coarse thin mark is at least 0.5. Sub-texel gaps can still disappear when Prep selects one surface.

### Slice sampling and masks

Let D be the GI divisor. Set R to `max(ContactRadiusTexels * D, 1)` and Q to `R + BroadRangeTexels * D`. At the default divisor of 4 these are 12 and 108 screen pixels. Slices S, contact steps N and enabled broad steps B are clamped to 1–4, 2–16 and 2–8. The default of 1 slice × 2 directions × (4 contact + 8 broad) steps gives at most 24 candidate positions per receiver before rejection.

- `u = frac(52.9829189 * frac(dot(cell, (0.06711056, 0.00583715))))`, `j = 0.375 + 0.25 * frac(5u)`. Slice s uses angle `pi * (s + u) / S` and samples both ways.
- Contact step i travels `1 + max(R-1, 1) * ((i+j)/N)^BitmaskStepPower`. Broad step f travels `R * (Q/R)^((f+j)/B)` when B is positive.
- Offset the receiver along its normal by `(0.5 * ContactBiasTexels * D + 0.25) * z * pixelAngle`. Reject samples beyond twice the stage radius in view footprints or below the tangent margin `lerp(0.3,0.1,sat(4 dot(n,V)))`. Clip a back face crossing the tangent plane.
- Project front and back angles onto the normal-centered half-circle. Saturate the endpoints, round each to the nearest of 32 sector boundaries and cover the half-open interval. Degenerate intervals contribute zero. A full half-circle covers all 32 bits.
- Complete contact in both directions first. Broad samples claim only previously uncovered bits. Each new bit has weight `BroadStrength * (1 - smoothstep(0.5,1,d/(2 Q z pixelAngle)))`. The slice visibility is `1 - min(popcount(contact) + sum(weighted new broad bits),32)/32`. The weighted mean travel of newly blocked bits gives the blocker distance.
- Average the slice visibility and blend from open by `sat(6 dot(n,V))`. For slices with vertical direction magnitude above 0.05, measure the open upward half as `1 - popcount(broad & upHalf) * min(BroadStrength,1)/16`. Average with vertical-magnitude weights, defaulting to open. Multiply visibility by `0.5 + 0.5 * max(sat(skyOpen/max(1-SkyOcclusionTolerance,0.01)),1e-6)^SkyOcclusionContrast`. Finally blend toward open by the receiver thin factor times Thin Feature Rejection and by the emitter factor below.

### Emitters

Occlusion stands for indirect light that does not arrive, so it has no business on something that gives off its own light. With `l` the display luminance of the receiver and `ratio` its luminance over the screen's log average (both in light),

`emitter = sat(EmitterFactor(l) * smoothstep(2, 6, ratio) * EmitterOcclusionInfluence)`

blends the visibility toward open. Emitter Threshold and Emitter Sensitivity decide what counts, so a sunlit wall above the threshold is treated the same way. The strength of the broad stage falls by `1 - smoothstep(0.1, 0.5, emitter)`; past 0.5 its steps are not taken, and from 0.99 the mask is not built. The standalone CTAO has the same test on the brightness of the picture.

### Flat surfaces

Inverse depth is linear across the screen on any plane. ContactTiles fits a plane to the inverse depths of every 8 × 8 tile of effect texels and stores how far they lie off it. ContactFlat marks a tile when its own fit is within 6e-4 (relative, twice that for the tile itself) and no tile within reach of the occlusion stands above its plane. Marked tiles are open, and skip the mask, its history and its blur. Whatever is not clearly flat is worked out in full.

### Temporal pass

ContactAcc stores visibility, linear depth, blocker distance in pixels and thin coverage. ContactTemporal writes that same layout. Only this unblurred result becomes ContactHist. A cut, off-screen reprojection, sky or invalid receiver, fully thin coverage or disabled history returns the current sample.

For thin mark h and depth z, `tol = max(1e-6, z * lerp(0.012,0.004,h))`. Check each of four previous texels before interpolation. Reject invalid depths, non-finite RGB or a thin difference of at least 0.5. Multiply each bilinear weight by `1 - smoothstep(0.25 tol,tol,abs(oldZ-z))`. With a still camera, a history depth between the depths of the four cardinal neighbours that lie within 6 tol of z counts as the same surface (an upscaler moves the picture within the pixel); the distance is then measured to that range. If their sum A is below 0.05 use the current sample. Otherwise normalize and clamp previous visibility to the current center and four cardinal neighbors within tol.

`N = max(1,min(OcclusionTemporalFrames,64)/(1+length(flow.xy)/8))`

`w = (1-1/N) * exp(-40 * max(flow.z-0.008,0)) * sat(2A) * (1-h)`

Blend current visibility toward clamped history by w. For blocker distance use `w * sat(32 * (1 - blendedVisibility))`. At rest, full support and zero thin coverage the maximum default history weight is 7/8.

### Spatial pass and penumbra

Both axes use the center and four pairs of taps. Let P be the contact divisor, `r = max(blurStep/P,1) * max(blur,1)` and `scale = clamp(0.5 * (blockerPx/P) * 0.5 * 2.5066283 * penumbra / (4r),1,4)`. For nonzero k from −4 to 4 the signed offset is `d = k r * lerp(1,scale,(abs(k)-1)/3)`. The nearest pair remains close. This approximates a widening penumbra without increasing the tap count. It cannot remove all 32-sector quantization.

Estimate the depth slope from the smaller absolute one-sided difference, clamped to ±5% of z. When both adjacent differences are below 2% of z, let L be the absolute depth second difference, otherwise zero. Then

`t = max(0.004 z,1e-5,min(2 L,0.008 z)) / max(OcclusionDepthSharpness,0.25)`

`weight = exp(-k²/9.68 - abs(zTap-z-slope*d)/(t*(1+0.1 abs(d))))`.

Discard invalid-depth taps. Normalize with unit center weight, then blend by saturated Occlusion Blur. Defaults are 1.25 blur, 0.3 depth sharpness and 0.3 penumbra.

### Surround and resolve

The vertical pass compares the center with eight ring taps at radius `max(0.8 * OcclusionSurroundTexels * D, 2P)` screen pixels. Their weights are `exp(-0.5 d²)` for normal distance d in units of 0.6 ring footprints. Its blue channel holds the normalized surround. At reduced resolution four bilinear taps are multiplied by the 1–4% depth match. Unsupported pixels receive (1,1).

Let T and U be visibility and surround, and a be Occlusion Amount. The reference is `max(lerp(U,1,a>0 ? 0.75 : 0.5),0.25)`. Clamp T divided by this reference to [0,1.15] to obtain q. Start with e = 2a. For e > 1 and q < 1 replace e by `1 + (e-1) * smoothstep(0,0.2,1-q)`. The final factor is `lerp(1,clamp(max(q,0.05)^e,0,3),distanceFade * (1-sat(fullThin * ContactThinRejection)))`. Standalone CTAO applies only the darkening part, blended by Image Darkening. It uses its own debug menu and has no GI pyramid or GI screen-statistics pass.

## 11. Edge anti-aliasing

A morphological pass in the manner of SMAA 1x, on depth silhouettes only, after the composite. GeoFull marks an edge between a pixel and its left or upper neighbour when the step in inverse depth is larger than a threshold (`lerp(0.03, 0.01, quality)` relative) and larger than twice the slope on either side; inverse depth is linear across any plane on screen, so a slanted floor or wall, however steep, never counts. The sky counts as infinitely far. The blend pass searches each edge's length both ways (4 to 24 pixels with Silhouette AA Quality, one bilinear read per step), finds whether its ends turn up or down, computes the area of the straight line through the edge's ends that covers each pixel, and blends the pixel with its neighbour across the edge by that area. Textures, the GI's own detail and the UI are never touched. In the compute build, 8 x 8 tiles with no silhouette are skipped.

---

## 12. Tonemapper conversion and HDR

An SDR picture is the scene light pushed through the game's tonemapper. The conversion inverts the Input Tonemapper (each curve has an exact inverse up to its own clipping), scales the scene light, applies the Output Tonemapper and re-encodes:

`x = T_in^-1(sRGB^-1(c)) * gain`,  `x = pivot * (x / pivot)^contrast`,  `y = T_out(x)`,  saturation around the pixel's own luminance.

Match Mid-Grey finds the gain once per frame by a 26-step bisection in log space for the scene light that `T_out` maps to where `T_in` put mid grey (moved by Input Exposure), so only the contrast, the highlight roll-off and the colour of the new curve change. Keep Clipped Whites keeps pixels that were white white (some curves do not reach 1 from the light level the inverse gives a clipped pixel). Output Dither adds triangular noise of a few 8-bit levels, because undoing and re-applying a curve in 8 bits stretches some ranges and bands. The conversion applies to SDR output only; in HDR (scRGB, HDR10) the picture is decoded to light, the GI is added there and it is encoded again, so highlights keep their range.

### Added Light Response

The picture has been through the game's tone curve, which flattens toward white, while the GI is linear light. A plain sum lifts a bright wall by as much as a dark one and clips the surroundings of every lamp. The composite follows the curve instead. With `u = 1 - out / peak` the room left below white, `s` the slider and `a` the added light over the peak, it takes the slope `d out / d light = u^s` and solves it for the whole step:

`u' = (u^(1-s) - (1-s) a)^(1/(1-s))`,  `u' = u exp(-a)` at `s = 1`.

0 is the plain sum, 1 the exponential film curve and 2 Reinhard's `x / (1 + x)`, all of them continued from the pixel's own brightness. One factor from the brightest channel of the light scales all three, so the colour of the light stays, and a channel that is nearly full rounds off below the peak. The peak is paper white in SDR and HDR Peak Brightness in HDR. Highlight Rolloff limits a plain sum, so it fades by `1 - sat(s)` and the two never compress twice. With Convert Tonemapper on, the response works on the converted picture; the Input and Output Tonemapper do not enter it.

---

## 13. Performance

GPU times of the scene harness (see [Tooling](tooling.md)) on an RTX 3050 Laptop at 1920 × 1080, Direct3D 11, default settings, scenes 0 to 2:

| Build | Scene 0 | Scene 1 | Scene 2 |
|---|---|---|---|
| Compute | 4.86 ms | 4.44 ms | 4.95 ms |
| Pixel | 6.03 ms | 5.66 ms | 5.88 ms |

These are synthetic scenes on one GPU. They compare changes with each other and do not predict the cost in a game. They were measured on the first v5 build, before the later changes, and have not been repeated. Use the paired captures in [validation](validation.md).

## 14. The compute architecture

The manifest specifies dependencies, dispatch sizes and conditional work. The compute effect composites the supplied textures, while the pixel effect exposes one technique with six includes. [Integration](integration.md) covers register layout and barriers. Optimization Helper starts with Quality Presets and definition selectors. Timings precede the compute-specific controls. For Nerds lists the active passes and exposes the control level.

### Optimization switches

Choose switches individually and compare timings on the target GPU.

| Switch | What it does | Why it is faster, and the trade-off |
|---|---|---|
| `CRCGI_TILE_GEOFULL` | GeoFull loads the depths of its 8 x 8 group of stored texels (16 x 16 screen pixels) plus a two-pixel apron (20 x 20) into group-shared memory once; every thread reads its 3 x 3 and 5 x 5 taps from there. Where the 3 x 3 neighbourhood is exactly planar in inverse depth (residual below 0.015 % of `w`), the closed-form central-difference plane replaces the two re-weighted rounds. | The pass reads 13 depths per pixel; from a shared tile each depth is read and linearised once per group instead of up to 25 times. The planar shortcut gives the same plane where the fit would converge to it in one step. |
| `CRCGI_FUSE_PYRAMID` | The three depth pyramid levels in one dispatch: each 8 x 8 group reduces level 1 into group-shared memory, then levels 2 and 3 from there. | Two dispatches and two barriers less, and levels 2 and 3 never touch memory as inputs. Used where the effect size divides by 8. |
| `CRCGI_FUSE_PROBE0` | The nearest cascade averages its probes as it writes them, through group-shared memory. | One dispatch and one full read of the nearest cascade's atlas less. The average is taken at the atlas's own half-float precision, so the result is the same as the separate pass. |
| `CRCGI_FUSE_SKY` | The sky tint is computed by one thread inside the sky map's dispatch. | One dispatch and one barrier less; the tint's single-thread loop overlaps the map, which never reads it. |
| `CRCGI_TILE_EDGE_AA` | GeoFull marks every 8 x 8 tile that contains a silhouette (a group-shared flag, one write per tile); the edge blend skips pixels of empty tiles. | Most of the screen has no depth silhouette, so most blend pixels exit after one read. Always on. |
| `CRCGI_FP16` | Colour, normals, edge weights and visibility as 16-bit floats in the motion search, the cascades' rays and history, the probe averages, the GI's history, denoise and upsample, and the occlusion's history, blur, surround and upsample. | Meant for GPUs that run 16-bit maths faster than 32-bit. On an RTX 3050 it measured about 1 % slower. Depth, positions, the camera, variances, sums of weights and local arrays stay 32-bit. Up to 2/255 of difference in the harness scenes. |
| `CRCGI_ROW_GROUPS` | The full-resolution and contact passes run 16 x 4 thread groups instead of 8 x 8. | Wider rows match the memory layout of some GPUs better for passes that read along rows; others prefer square groups. Same picture. |
| `CRCGI_TILE_FLOW` | The motion search reads luminance and depth from group-shared tiles. | Neighbouring candidates of neighbouring texels overlap heavily; a tile removes the redundant fetches. Faster where the search is fetch-bound, up to 2/255 of difference from the shared tile's coverage. |
| `CRCGI_TILE_ATROUS` | The first two a-trous passes read their taps from group-shared tiles (integer tap spacing only). | Their taps are dense enough to share; the later passes' taps are too far apart. Same picture. |
| `CRCGI_SHARE_PROBE_DATA` | The threads of one probe group share the probe and parent frames in group-shared memory. | Saves the per-thread rebuild of the frames; the group-shared traffic and the barrier make it slower on some GPUs. |
| `CRCGI_PACK_CASCADES` | Cascade textures are sized per level to the probes each level actually reads, instead of padded to the farthest tile. | Less memory and better cache use; the addressing differs, so the picture moves within 1/255. |

CPU Offload (off by default) writes the current settings into the kernels as constants and recompiles them in the background, so the compiler works out everything that depends on settings alone. It saved 9.5 to 12 % of the GPU time in the harness scenes. While a setting changes, the ordinary kernels run.

GI checkerboarding is enabled by default for eligible far probes, in the pixel build through `CRCGI_GI_CHECKERBOARD`. Grouping independent passes is always enabled. The optimization export includes runtime and compiled switches plus the quality definitions. Share the ReShade preset for the actual sliders.

| Tier | GI / contact / secondary divisors | Rays | Near / far steps | Slices / contact / broad | GI iterations | GI checkerboard |
|---|---|---|---|---|---|---|
| Handheld / Steam Deck | 4 / 4 / 2 | 2, adaptive | 4 / 6 | 1 / 4 / 8 | 5 | On |
| Visual to Performance (default) | 4 / 2 / 2 | 2, adaptive | 8 / 10 | 1 / 4 / 8 | 5 | On |
| High End | 2 / 1 / 1 | 4, adaptive | 8 / 10 | 3 / 4 / 8 | 5 | Off |
| Screenshot / Monster | 1 / 1 / 1 | 4 | 12 / 12 | 4 / 4 / 8 | 5 | Off |

All four presets set 16 frames of GI history and 8 of occlusion history. Blur step is 2 in every tier. Existing settings in a ReShade preset can override fresh-install defaults.

## 15. Depth and screen-space limits

The depth check samples CRCGIV50_Lum every 30 frames and attempts readback three frames later. Alpha encodes the clamped top-minus-bottom mean in [−0.99,0.99], plus 2 if more than a fifth of samples are at or below 1e-5. A value above 1 distinguishes the shifted range even when the difference is negative. Flat or invalid readings are ignored. At least 20 accepted readings and over 70% agreement are required for an orientation warning. The fix changes only this effect's definition, saves the current preset and requests a reload.

Automatic Depth Setup (Optimization Helper, top of Quality Presets) reads the effect's own depth once and corrects what is wrong: a reversed or upside-down buffer, the far plane (from planes, which are only flat with the right one) and Tolerance Reference Depth (the median depth). Values that are already right stay as they are, and it says so when the scene does not show enough to tell.

A scene with sky below the camera can fool the test. Verify Linear Depth manually. A wrong depth attachment, scale, far plane, missing transparency or game-specific encoding cannot be corrected by flipping polarity alone. CTAO alone does not provide the CRCGI statistics texture.

## 16. Tuning

Start in Basic. Inspect Linear Depth and Normals before adjusting shadows. Use Advanced for conversion, temporal frames, broad reach and blur. Compare Broad Range zero with its default along the same route. Compare full contact resolution before changing thickness. If only full resolution helps, inspect the coarse depth and coverage. Expert exposes the underlying GI band and occlusion calibration. Keep one variable moving at a time.

## 17. Debug views

The Debug section has three parts. All of them are visible in Basic. Occlusion displays half the factor, so middle gray is neutral. Object Thickness highlights small measured chords in red. Debug Albedo shows the light views on black or on white. Disable debug views for profiling.

- Radiance cascades, Debug View: 0 Off · 1 GI Only · 2 Bounce Only, no sky · 3 Cascade Visibility · 4 GI Before Denoise. Show Single Cascade picks one cascade, and Cascade Debug Shows its radiance, its hit coverage or its probes.
- CTAO View: 0 Off · 1 Occlusion · 2 CTAO Attenuation (where occlusion is taken away: orange for emitters, cyan for thin features, blue for the distance fade, grey for flat surfaces that are skipped).
- Shader View: 0 Off · 1 Normals · 2 Normals of the Cascades · 3 Linear Depth · 4 Object Thickness (red = thin) · 5 Motion Flow · 6 Emitters (sampled light and light sources) · 7 Field of View Estimate · 8 Off-Screen Canvas (in world-space mode the cube map seen from inside, about 270 degrees across, with the edges of the cube in grey and the screen outlined in yellow) · 9 Off-Screen Light Only.

## 18. Setting reference

Defaults below are fresh-install values. Layer attenuation is compute-only. The level is the first menu level that exposes each setting.

### Setup

| Control | Identifier | Default | Level |
|---|---|---|---|
| Vertical Field of View | `FieldOfView` | 60.0 | Basic |
| Automatic Field of View | `AutoFOV` | 1 | Basic |
| Automatic FOV Response | `AutoFOVResponse` | 0.8 | Advanced |
| Automatic FOV Strictness | `AutoFOVStrictness` | 0.4 | Advanced |
| Sky Rejection Depth | `SkyDepthThreshold` | 1.0 | Basic |
| GI Intensity | `Intensity` | 1.0 | Basic |
| Layer attenuation | `FogDimsLighting` | 1.0 | Advanced |
| Estimate fog without a profile | `FogVeilFallback` | true | Advanced |
| Dark Surface Light Absorption | `DarkSurfacesBlock` | 0.3 | Basic |
| Dark Area Boost | `DarkAreaBoost` | 0.0 | Advanced |
| Dark Area Threshold | `DarkAreaThreshold` | 1.0 | Advanced |
| Highlight Rolloff (added light only) | `GIHeadroomRolloff` | 0.5 | Advanced |
| Rolloff Minimum Headroom | `HeadroomFloor` | 0.16 | Advanced |

### Tonemapper Conversion

| Control | Identifier | Default | Level |
|---|---|---|---|
| Convert Tonemapper | `ConvertTonemapper` | 0 | Advanced |
| Input Tonemapper (the game's) | `GameTonemap` | 2 | Advanced |
| Output Tonemapper | `OutputTonemap` | 2 | Advanced |
| Match Mid-Grey | `MatchMidGrey` | 1 | Advanced |
| Keep Clipped Whites | `KeepClippedWhites` | 1 | Advanced |
| Light Rays Pick Up After Conversion | `PickupAfterConversion` | 1 | Advanced |
| Output Dither (levels) | `TMDither` | 1.0 | Advanced |
| Input Exposure (EV) | `InputExposure` | 0.0 | Advanced |
| Output Exposure (EV) | `OutputExposure` | 0.0 | Advanced |
| Output Contrast | `OutputContrast` | 1.0 | Advanced |
| Output Saturation | `OutputSaturation` | 1.0 | Advanced |
| Reinhard: White Point | `ReinhardWhite` | 100.0 | Advanced |
| Hable: Shoulder Strength | `HableShoulder` | 0.15 | Advanced |
| Hable: Toe Strength | `HableToe` | 0.2 | Advanced |
| Hable: White Point | `HableWhite` | 11.2 | Advanced |
| Gran Turismo 7: Shoulder (alpha) | `GT7Shoulder` | 0.25 | Advanced |
| Gran Turismo 7: Linear Section | `GT7LinearSection` | 0.44 | Advanced |
| Gran Turismo 7: Toe Strength | `GT7Toe` | 1.28 | Advanced |
| Uchimura: Contrast | `UchContrast` | 1.0 | Advanced |
| Uchimura: Linear Section Start | `UchLinearStart` | 0.22 | Advanced |
| Uchimura: Linear Section Length | `UchLinearLength` | 0.4 | Advanced |
| Uchimura: Toe (black tightness) | `UchToe` | 1.33 | Advanced |
| AgX: Look | `AgXLook` | 0 | Advanced |

### HDR & Color Range

| Control | Identifier | Default | Level |
|---|---|---|---|
| Game Output Signal | `HDRInputMode` | 0 | Advanced |
| HDR Paper White (nits) | `HDRPaperWhite` | 80.0 | Advanced |
| HDR Peak Brightness (nits) | `HDRPeakNits` | 400.0 | Advanced |
| HDR Light Pickup | `HDRPickupBoost` | 0.0 | Advanced |
| HDR Pickup Range | `HDRPickupRange` | 4.0 | Advanced |
| Added Light Response | `LightResponse` | 1.0 | Expert |

### Multibounce

| Control | Identifier | Default | Level |
|---|---|---|---|
| Multibounce | `Multibounce` | 1 | Basic |
| Multibounce Strength | `MultibounceAmount` | 1.0 | Basic |
| Bounce Reflectance (estimate) | `MultibounceAlbedo` | 0.5 | Advanced |
| Multibounce From Cascade | `MultibounceFromCascade` | 1 | Expert |
| Multibounce Spread | `MultibounceSpread` | 1.15 | Expert |
| Multibounce Surface Match | `MultibounceSurfaceMatch` | 0.35 | Expert |

### Bounce Shaping

| Control | Identifier | Default | Level |
|---|---|---|---|
| Bounce Contrast Curve | `BounceContrast` | 1.1 | Advanced |
| Bounce Curve Pivot | `BouncePivot` | 0.225 | Advanced |
| Bounce Curve Max Gain | `BounceMaxGain` | 4.0 | Advanced |

### Colors & Temperature

| Control | Identifier | Default | Level |
|---|---|---|---|
| Bounce Saturation | `SaturationBoost` | 0.33 | Advanced |
| Color Temperature (cool / warm) | `GITemperature` | 0.0 | Basic |
| Cascade Level Color Transfer | `MergeColorCarry` | 1.1 | Advanced |
| Blue Light Filter | `BlueFilter` | 0.0 | Advanced |
| Blue Filter Hue | `BlueFilterHue` | 0.75 | Advanced |
| Blue Filter Hue Width | `BlueFilterWidth` | 0.4 | Advanced |
| Red Light Filter | `RedFilter` | 0.0 | Advanced |
| Red Filter Hue | `RedFilterHue` | 0.01 | Advanced |
| Red Filter Hue Width | `RedFilterWidth` | 0.4 | Advanced |
| Green Light Filter | `GreenFilter` | 0.0 | Advanced |
| Green Filter Hue | `GreenFilterHue` | 0.33 | Advanced |
| Green Filter Hue Width | `GreenFilterWidth` | 0.4 | Advanced |
| Surface Albedo Response | `AlbedoResponse` | 1.0 | Advanced |

### CTAO

| Control | Identifier | Default | Level |
|---|---|---|---|
| Occlusion Amount | `OcclusionAmount` | 1.0 | Basic |
| Occlusion Penumbra | `OcclusionPenumbra` | 0.3 | Basic |
| Sky Occlusion Tolerance | `SkyOcclusionTolerance` | 0.05 | Basic |
| Contact Radius (texels) | `ContactRadiusTexels` | 3.0 | Advanced |
| Broad Range (texels) | `BroadRangeTexels` | 24.0 | Advanced |
| Broad Strength | `BroadStrength` | 1.0 | Advanced |
| Occlusion Surround (texels) | `OcclusionSurroundTexels` | 1.2 | Advanced |
| Contact Depth Bias (texels) | `ContactBiasTexels` | 1.0 | Expert |
| Contact Slices | `BitmaskSlices` | 1 | Expert |
| Contact Steps | `BitmaskSteps` | 4 | Expert |
| Broad Steps | `BroadSteps` | 8 | Expert |
| Contact Step Spacing | `BitmaskStepPower` | 1.15 | Expert |
| Occlusion Thickness Scale | `BitmaskThickness` | 0.2 | Expert |
| Thin Feature Rejection | `ContactThinRejection` | 0.5 | Advanced |

### Sky

| Control | Identifier | Default | Level |
|---|---|---|---|
| Sky Light | `ProcessSkyColor` | 1 | Basic |
| Sky Color Source | `SkyColorSource` | 0 | Basic |
| Custom Sky Color | `SkyCustomColor` | 0.95, 0.64, 0.07 | Basic |
| Blend: Custom Amount | `SkyBlend` | 0.13 | Basic |
| Sky Tint Saturation | `SkySaturation` | 1.0 | Basic |
| Sky Light Strength | `SkyColorInfluence` | 0.005 | Basic |
| Sky Occlusion Contrast | `SkyOcclusionContrast` | 2.4 | Advanced |
| Directional Sky Map | `SkyMapOn` | 1 | Basic |
| Sky Map Brightness Variation | `SkyMapBrightness` | 0.25 | Advanced |
| Sky Fully-Open Threshold | `SkyVisibilityNorm` | 0.95 | Expert |
| Sky Enclosure Detection | `SkyEnclosure` | 0.75 | Expert |
| Sky Direction Start | `SkyDirLow` | 0.585 | Expert |
| Sky Direction Full | `SkyDirHigh` | 0.79 | Expert |
| Sky Screen-Edge Fade | `SkyEdgeFade` | 0.0 | Expert |

### Range & Falloff

| Control | Identifier | Default | Level |
|---|---|---|---|
| Max GI Distance (linear depth) | `GIDistanceCutoff` | 1.0 | Basic |
| GI Distance Fade Width | `GIDistanceFadeWidth` | 0.5 | Basic |
| Max Occlusion Distance (linear depth) | `OcclusionDistanceCutoff` | 1.0 | Basic |
| Occlusion Distance Fade Width | `OcclusionDistanceFadeWidth` | 0.5 | Basic |
| Cascade Level Energy Transfer | `MergeEnergyCarry` | 1.075 | Basic |
| Fade With Receiver Distance | `ProximityCameraDistanceInfluence` | 0.3 | Expert |
| Hit Distance Falloff | `HitDistanceFalloff` | 0.0 | Expert |

### Off-Screen Canvas

| Control | Identifier | Default | Level |
|---|---|---|---|
| Off-Screen Canvas | `OffscreenCanvas` | 3 | Basic |
| Canvas Memory (per frame) | `CanvasPersistence` | 0.99 | Basic |
| Canvas Light Strength | `CanvasStrength` | 0.8 | Advanced |
| Canvas Speed Fade | `CanvasSpeedFade` | 0.1 | Advanced |
| Canvas Occlusion Memory | `CanvasOcclusion` | 1.0 | Advanced |
| Canvas Light Change Clearing | `CanvasLightClear` | 0.25 | Advanced |

### Light Pickup

| Control | Identifier | Default | Level |
|---|---|---|---|
| Surface Bounce Threshold | `SurfaceBounceThreshold` | 0.085 | Advanced |
| Pre-Filter Gamma | `PreFilterGamma` | 1.075 | Expert |
| Pickup Blur (texels) | `PickupBlurTexels` | 0.5 | Expert |
| Pickup Brightness Cap (fireflies) | `MaxSampleLuminance` | 0.10 | Expert |
| Relit Pickup Bias (geometry + lights + bounce) | `RelitBias` | 0.2 | Expert |
| Relit Reflectance | `RelitReflectance` | 0.5 | Expert |
| Relit Albedo Detail | `RelitDetail` | 0.35 | Expert |
| Relit Detail Radius (cascade texels) | `RelitDetailRadius` | 7.5 | Expert |
| Relit Highlight Keep | `RelitKeepBright` | 0.65 | Expert |

### Emitters

| Control | Identifier | Default | Level |
|---|---|---|---|
| Emitter Threshold | `EmitterThreshold` | 0.18 | Basic |
| Emitter Boost | `EmitterBoost` | 2.3 | Basic |
| Emitter Sensitivity (transition sharpness) | `EmitterSensitivity` | 0.55 | Expert |
| Emitter Color Boost | `EmitterColorBoost` | 0.15 | Advanced |
| Emitter Influence: Brightness | `EmitterBrightnessInfluence` | 0.45 | Expert |
| Emitter Influence: Color | `EmitterColorInfluence` | 0.7 | Expert |
| Emitter Influence: Visibility | `EmitterVisibilityInfluence` | 0.5 | Expert |
| Emitter Influence: Occlusion | `EmitterOcclusionInfluence` | 0.5 | Expert |

### Denoising

| Control | Identifier | Default | Level |
|---|---|---|---|
| Temporal Accumulation | `TemporalOn` | 1 | Expert |
| Occlusion Frames Accumulated | `OcclusionTemporalFrames` | 8.0 | Expert |
| Occlusion Blur | `OcclusionBlur` | 1.25 | Expert |
| Occlusion Depth Sharpness | `OcclusionDepthSharpness` | 0.3 | Expert |
| Frames Accumulated | `TemporalFrames` | 16.0 | Expert |
| Light Change Guard | `TemporalLightGuard` | 0.7 | Expert |
| Depth Change Guard | `TemporalDepthGuard` | 0.495 | Expert |
| Motion Mismatch Rejection | `MotionRejection` | 120.0 | Expert |
| Ray Jitter Accumulation | `TemporalJitter` | 0.75 | Expert |
| Far Cascades: Accumulate From Cascade | `FarAccumStart` | 2 | Expert |
| Far Cascades: Accumulation Growth | `FarAccumGrowth` | 1.0 | Expert |
| Far Cascades: Jitter | `FarJitter` | 0.85 | Expert |
| Denoise Iterations | `DenoiseIterations` | 5 | Expert |
| Denoise Blur Strength | `DenoiseBlurStrength` | 2.0 | Expert |
| Denoise Tap Spacing (texels) | `DenoiseStep` | 0.5 | Expert |
| Variance Guided Denoise | `DenoiseVarianceGuide` | 0.75 | Expert |
| Denoise Distance Shrink | `DenoiseDepthScale` | 0.0 | Expert |
| Denoise Edge Test | `DenoiseDepthMode` | 1 | Expert |
| Denoise Edge Sharpness | `DenoiseDepthSharpness` | 1.0 | Expert |
| Denoise Normal Power | `DenoiseNormalPower` | 5.0 | Expert |
| Blur: Cascades 1, 2, 3 | `CascadeBlurNear` | 1.0, 0.5, 0.5 | Expert |
| Blur: Cascades 4, 5, 6 | `CascadeBlurFar` | 0.5, 0.5, 0.5 | Expert |
| Edge Sharpness: Cascades 1, 2, 3 | `CascadeEdgeNear` | 1.0, 1.0, 1.0 | Expert |
| Edge Sharpness: Cascades 4, 5, 6 | `CascadeEdgeFar` | 1.0, 1.0, 1.0 | Expert |
| Frames Accumulated: Cascades 1, 2, 3 | `CascadeFramesNear` | 1.0, 1.0, 1.0 | Expert |
| Frames Accumulated: Cascades 4, 5, 6 | `CascadeFramesFar` | 1.0, 1.0, 1.0 | Expert |
| Light Change Guard: Cascades 1, 2, 3 | `CascadeGuardNear` | 1.0, 1.0, 1.0 | Expert |
| Light Change Guard: Cascades 4, 5, 6 | `CascadeGuardFar` | 1.0, 1.0, 1.0 | Expert |
| Jitter: Cascades 1, 2, 3 | `CascadeJitterNear` | 1.0, 1.0, 1.0 | Expert |
| Jitter: Cascades 4, 5, 6 | `CascadeJitterFar` | 1.0, 1.0, 1.0 | Expert |
| Interpolation | `Interpolation` | 0 | Expert |
| Interpolation Stage | `InterpolationStage` | 1 | Expert |
| Interpolation: Cascades 1, 2, 3 | `InterpolateNear` | 0.5, 0.5, 0.5 | Expert |
| Interpolation: Cascades 4, 5, 6 | `InterpolateFar` | 0.5, 0.5, 0.5 | Expert |

### Edge Anti-Aliasing

| Control | Identifier | Default | Level |
|---|---|---|---|
| Silhouette Anti-Aliasing (SMAA) | `EdgeAA` | 1 | Advanced |
| Silhouette AA Quality | `EdgeAAQuality` | 0.75 | Advanced |

### Radiance Cascades

| Control | Identifier | Default | Level |
|---|---|---|---|
| Rays Per Cell (2 or 4) | `RaysPerCell` | 2 | Advanced |
| Ray Steps: Cascades 1-2 (near) | `StepsNear` | 8 | Advanced |
| Ray Steps: Cascades 3+ (far) | `StepsFar` | 10 | Advanced |
| Cascade Reach (screen diagonals) | `CascadeReach` | 1.15 | Advanced |
| Adaptive Ray Count | `AdaptiveRays` | 2 | Advanced |
| Reach Applies From Cascade | `ReachStartCascade` | 2 | Expert |
| Cascade Cross-Fade | `CascadeOverlap` | 0.41 | Expert |
| Ray Start Jitter (draw distance vs noise) | `StartJitterAmount` | 0.4 | Expert |
| Radiance Cone Blur | `ConeFootprint` | 0.835 | Expert |
| Max Cone Blur Mip | `MaxConeMip` | 5.0 | Expert |

### Merge & Gather

| Control | Identifier | Default | Level |
|---|---|---|---|
| Diffuse Model | `DiffuseModel` | 1 | Expert |
| Diffuse Roughness | `DiffuseRoughness` | 0.7 | Expert |
| Roughness From Detail | `RoughnessDetail` | 0.5 | Expert |
| Gather Smoothing (quality) | `GatherSmoothing` | 0.155 | Expert |
| Bilinear Direction Merge (quality) | `BilinearDirectionMerge` | 1 | Expert |
| Probe Edge Sharpness | `ProbeDepthSharpness` | 15.0 | Expert |
| Probe Edge Weighting | `ProbeWeightMode` | 1 | Expert |
| Probe Normal Agreement Power | `ProbeNormalPower` | 10.0 | Expert |
| Merge Sharpness Falloff | `MergeSharpnessFalloff` | 1.5 | Expert |
| Merge Horizon Cutoff | `MergeHorizon` | 0.16 | Expert |
| Energy Carry From Cascade | `EnergyCarryStart` | 4 | Expert |
| Merge Visibility Check | `MergeVisibility` | 0.7 | Expert |
| Merge Visibility Tolerance | `MergeVisibilityTolerance` | 0.01 | Expert |
| Merge Sky Occlusion Tolerance | `MergeSkyTolerance` | 0.05 | Expert |

### Depth Separation

| Control | Identifier | Default | Level |
|---|---|---|---|
| Depth Separation Limit | `DepthSeparationLimit` | 0.35 | Basic |
| Depth Separation Softness | `DepthSeparationSoftness` | 1.0 | Expert |
| Foreground-to-Background Block | `ForegroundBleedBlock` | 1.0 | Expert |
| Far Cascade Separation Relax | `DepthSeparationFarRelax` | 0.16 | Expert |
| Relative Depth Tolerances (long draw distance) | `DepthTolScaling` | 0.0 | Expert |
| Tolerance Reference Depth | `DepthTolReference` | 0.001 | Expert |

### Hit Detection

| Control | Identifier | Default | Level |
|---|---|---|---|
| Thickness Search Range | `SilhouetteSearchSteps` | 6 | Expert |
| Thickness Silhouette Gap | `SilhouetteDepthGap` | 0.015 | Expert |
| GI Object Thickness Scale | `ThinObjectScale` | 1.0 | Expert |
| Object Thickness Cap | `ObjectThickness` | 0.015 | Expert |
| Hit Front Tolerance | `HitFrontTolerance` | 0.35 | Expert |
| Max Hit Thickness (fraction of depth) | `HitThicknessCap` | 0.5 | Expert |
| Facing Check Intensity | `FacingCheckIntensity` | 1.0 | Expert |
| Facing Check Steepness | `FacingCheckSlope` | 1.0 | Expert |
| Facing Check Bias | `FacingCheckBias` | 0.65 | Expert |
| Ray Depth Model | `RayDepthModel` | 1 | Expert |
| Perspective Ray Lift (texels) | `PerspectiveLift` | 0.44 | Expert |
| Ray Depth Slope (per screen height) | `RayDepthSlope` | 1.0 | Expert |
| Ray Depth Drift Limit | `RayDepthDriftLimit` | 1.0 | Expert |

### Geometry Reconstruction

| Control | Identifier | Default | Level |
|---|---|---|---|
| Silhouette Angle (degrees) | `SilhouetteAngle` | 5.0 | Expert |
| Smoothed Normals | `SmoothNormals` | 1 | Expert |
| Normal Smoothing Radius (texels) | `NormalSmoothTexels` | 1.4 | Expert |
| Normal Smoothing Edge Stop | `NormalSmoothEdgeStop` | 0.2 | Expert |

### GI Upsample

| Control | Identifier | Default | Level |
|---|---|---|---|
| GI Upsample | `UpsampleMode` | 1 | Expert |
| Upsample Edge Sharpness | `UpsampleDepthSharpness` | 2.75 | Expert |
| Upsample Normal Power | `UpsampleNormalPower` | 1.055 | Expert |

### Debug

| Control | Identifier | Default | Level |
|---|---|---|---|
| Debug View | `DebugView` | 0 | Basic |
| Show Single Cascade | `CascadeDebugLevel` | 0 | Basic |
| Cascade Debug Shows | `CascadeDebugMode` | 0 | Basic |
| Debug Albedo | `DebugAlbedo` | 0 | Basic |
| Debug Gain | `DebugGain` | 6.0 | Basic |
| CTAO View | `OcclusionDebugView` | 0 | Basic |
| Shader View | `ShaderDebugView` | 0 | Basic |

# CRCGI technical documentation

This document describes the CRCGI pipeline as it is implemented in the effect's source (`tools/compute-port/source/`, the single file both builds are generated from) and in the compute add-on in `addon/`. It covers every pass in frame order, the mathematics of each stage, the resolution each stage runs at and the reasons for it, the shadowing system (CTAO), the compute architecture and its optimizations, the limits of ReShade and of screen-space methods and how the pipeline works around them, how to tune it, and every setting.

Conventions used throughout:

- **Linear depth** `z` is ReShade's linearised depth, 0 at the camera and 1 at the far plane. Every tolerance is either relative to `z` or scaled by `DepthTolScale(z)` (see [Depth tolerances](#depth-tolerances)).
- **View space** has x to the right, y down the screen and z away from the camera; a camera-facing surface has a negative z normal component. A screen position `uv` at depth `z` is `P = ((uv * 2 - 1) * tanHalf * z, z)`, where `tanHalf = (tan(fov / 2) * aspect, tan(fov / 2))`.
- **Screen pixels** are full-resolution pixels. **Effect texels** are screen pixels times `CRCGI_RESOLUTION_DIVISOR`. **Contact texels** are screen pixels times the contact divisor. Settings that measure a size do it in effect texels or in screen fractions, never in pixels of a reference resolution, so a preset looks the same at every resolution.
- `LUMA` is Rec. 709 luminance, `(0.2126, 0.7152, 0.0722)`.
- `sat(x)` is `saturate(x)`, `smooth(a, b, x)` is `smoothstep(a, b, x)`.

---

## 1. The frame

### Passes in order

Each row is one pass of the technique. In the compute build every pass up to Resolve is a compute kernel dispatched by the add-on, and only Composite and EdgeAABlend remain pixel shaders in the effect. In the pixel-shader build every pass is a pixel shader, and the two history copies (CopyCanvas, CopySkyMap) run after the GI filter, where the compute build swaps texture pairs instead.

| Order | Pass | Rate | Writes | What it does |
|---|---|---|---|---|
| 1 | TM | 1 x 1 | `TM` | Tonemapper conversion state: the gain that keeps mid grey where the game put it, the contrast pivot, the HDR pickup normaliser |
| 2 | Sky | 1 x 1 | `SkyA` | Sky tint from six sample points near the top of the screen |
| 3 | SkyMap | 64 x 32, 7 mips | `SkyMap` | Directional sky map with fading confidence where the sky is hidden |
| 4 | Luma | effect, 4 mips | `Luma` | YCoCg box average of each effect texel's screen footprint: the motion pyramid and the local brightness |
| 5-8 | Flow3, Flow2, Flow1, Flow0 | effect / 8, 4, 2, 1 | `Flow3..0` | Coarse-to-fine block-matching optical flow with a match error and an ambiguity measure |
| 9 | CamSamples | 16 x 9 | `CamSamples` | Sub-pixel motion at a fixed grid for the camera fit |
| 10 | CamMotion | 4 x 1 | `CamState` | Nine-parameter camera motion fit and the Kalman-filtered field of view |
| 11 | GeoFull | screen | `GeoFull`, `Edges` | Full-resolution normals, the thin mark and the depth silhouettes, once per frame |
| 12 | Prep | effect | `GeoZ`, `GeoN`, `Rad`, `Thin` | Effect-resolution depth plane, coverage, normal (from GeoFull), chord thickness and the light a ray picks up |
| 13 | MBMap | effect / secondary divisor, 5 mips | `MB` | Last frame's accumulated GI reprojected onto this frame's surfaces, for the multibounce |
| 14-16 | Pyr1, Pyr2, Pyr3 | effect / 2, 4, 8 | `Pyr1..3` | Min / max depth pyramid |
| 17 | CanvasCam | 1 x 1 | `CanvasCam` | Camera cut, camera speed and mean motion |
| 18 | Canvas | effect plus margins | `Canvas`, `CanvasZ` | Off-screen radiance cache: light and trust, distance and remembered shadow |
| 19 | LumStats | 1 x 1 | `Lum` | Log-average brightness of the surfaces in view |
| 20 | ProbeTable0..N | one texel per probe | `PT<n>G/W/H/R` | Per-probe placement, history validity, parent merge weights and history weights |
| 21 | CascadeN..Cascade0 | cascade atlases | `C<n>` | Ray tracing and merging, farthest cascade first |
| 22 | ProbeAvg0 | one texel per nearest-cascade probe | `P0A`, `P0B` | Direction average of each nearest-cascade probe, and its sky-facing share and tint |
| 23 | Gather | effect | `Raw` | Per-texel GI from the nearest probes, plus the sky ambient |
| 24 | TemporalRaw | effect | `TA`, `Mom`, `Age` | Temporal accumulation with luminance moments and history age |
| 25-29 | Atrous0..Atrous4 | effect | `DenTmp`, `DenTmp2`, `Den` | Variance-guided a-trous filter; the last pass applies the bounce shaping |
| 30 | ContactVB | contact | `ContactVB` | Visibility bitmask of the shadowing |
| 31 | Contact | contact | `ContactAcc` | Contact march (or the bitmask) and the far march for overhangs |
| 32 | ContactFilter (or ContactTemporal, ContactBH, ContactBV) | contact | `ContactFilt` (or `ContactTemporal`, `ContactT1`, `ContactT2`) | The shadow filter |
| 33 | Resolve / Composite | screen | `DenOut` / the picture | Full-resolution upsample of the GI, the shadow factor, the debug views, the composite |
| 34 | EdgeAABlend | screen | the picture | Morphological anti-aliasing of depth silhouettes on the finished picture |

The geometry pass sits right after the camera motion because three later stages read it: Prep takes its normals, the shadow takes its normals and thin marks, and the upsample takes its normals as the receiver normal. Computing the normal once at full resolution and reusing it means the normal is rebuilt and smoothed exactly once per frame, and every consumer agrees on the same surface orientation. Nothing between GeoFull and EdgeAABlend writes `GeoFull` or `Edges`.

The cascades run from the farthest to the nearest because each cascade merges the finished result of its parent. The shadow passes come after the GI so that the bitmask and the march can read the effect-resolution geometry and the depth pyramid that the GI already built.

### Where each stage runs, and why

| Rate | Passes | Reason |
|---|---|---|
| Screen | GeoFull, Resolve / Composite, EdgeAABlend | Normals, silhouettes and the composite must line up with individual pixels. A normal taken from a lower resolution smears across silhouettes, and the upsample needs the receiver normal of the pixel itself to keep light on the correct side of an edge. The anti-aliasing works on exact pixel edges. |
| Contact (screen / contact divisor) | ContactVB, Contact, shadow filters | Contact shadows have hard bases a few pixels wide. At the effect resolution they would be blocky; at the full resolution the march costs four times as much as at half. Half resolution keeps the base of a contact shadow sharp after the depth-aware upsample at a quarter of the full cost. The resolve reads the four nearest contact texels weighted by depth agreement, so a pixel never takes the shadow of a surface in front of or behind it. |
| Effect (screen / divisor) | Luma, Prep, Gather, the temporal accumulation and the denoise | Diffuse light varies slowly across a surface, and its cost is dominated by the number of probes and rays. At a quarter of the resolution there are a sixteenth of the texels, so the budget can go into more rays, longer reach and more history. The full-resolution detail is restored by the upsample, which follows the full-resolution normal and depth. |
| Cascade atlases | ProbeTable, Cascade | Each cascade texel is one direction of one probe. The number of probes falls by four per cascade while the number of directions rises by four, so every cascade has about the same number of texels and the same cost per step. |
| Pyramids (effect / 2, 4, 8) | Flow3..1, Pyr1..3 | The motion search starts coarse to find large motions cheaply. The depth pyramid gives the coarse cascades the depth range of a whole step footprint in one fetch. |
| Secondary (effect / secondary divisor) | MBMap | The multibounce is read over the penumbra of the ray that found the hit, which is several texels wide for every cascade beyond the first, so it is read from mips anyway. A map at half the effect resolution is enough and halves its cost. |
| 1 x 1 and a few texels | TM, Sky, LumStats, CanvasCam, CamState | Values that are constant over the frame are computed once. In the compute build the 144-sample reductions (LumStats, CamMotion) are spread over 144 threads with a group-shared reduction instead of looping in one pixel. |

### Preprocessor definitions

Changing a definition reloads the effect. In the compute build the add-on reads the same definitions (effect scope, then preset, then global, as ReShade does), recompiles the kernels a change affects, resizes the textures and checks that it compiled with the same values as the effect.

| Name | Values | What it changes and what it costs |
|---|---|---|
| `CRCGI_RESOLUTION_DIVISOR` | 1, 2, 4 | The effect resolution of the geometry, the cascades and the GI filter. The main cost lever: halving the divisor quadruples the texels of every effect-resolution pass. Powers of two only, so the pyramids and the probe atlases divide evenly; any other value stops with an error that names the allowed ones. |
| `CRCGI_BASE_TILE` | 2, 4 | Directions per probe axis in the nearest cascade (4 or 16 directions). 4 quadruples the rays of every cascade and halves the probe density. |
| `CRCGI_CASCADES` | 4, 5, 6 | Number of cascades. Each one adds a farther interval, more rays and more memory. Unused cascade passes are removed from the technique. |
| `CRCGI_CANVAS_MARGIN` | 0 to 100 | The off-screen canvas border on each side, in percent of the screen. 0 removes the canvas passes. |
| `CRCGI_SECONDARY_DIVISOR` | 0, 1, 2, 4 | The multibounce map, as a divisor of the effect resolution. 0 removes the map and reads the bounce exactly per hit (five reprojected taps), which is slower. |
| `CRCGI_CONTACT_DIVISOR` | 0, 1, 2, 4 | The shadow's resolution as a divisor of the screen; 0 follows `CRCGI_RESOLUTION_DIVISOR`. 1 is full resolution (one probe per pixel, sharpest and by far the most expensive). |
| `CRCGI_SHADOW_DENOISER` | 1, 2 | The shadow filter: 1 is the one-pass filter with the split history; 2 is the three-pass filter (history pass, then a separable edge-guided blur). |
| `CRCGI_CONTACT_BLUR_STEP` | 1 and up | Screen pixels between the shadow blur taps, at least one contact texel. A wider step lets the contact shadow go darker without its grain showing. |
| `CRCGI_EDGE_AA` | 0, 1 | The edge anti-aliasing of depth silhouettes. 0 removes its pass and the silhouette target. |
| Optimization switches | 0, 1 | Compute build only; see [the compute architecture](#14-the-compute-architecture). In the pixel-shader build they change nothing except `CRCGI_CONTACT_HIZ`, which selects the far-step depth model. |

`BUFFER_COLOR_SPACE` is set by ReShade (1 sRGB, 2 scRGB, 3 HDR10 PQ, 4 HLG) and is read for the automatic choice of the game's output signal.

### Modules and zero-cost fuses

The pipeline is a set of modules that share their geometry. A module whose master slider is 0 is off, and so are the passes only it needs. In the pixel-shader build those passes return at their first instruction with `discard`, which leaves their targets as they were and costs only the rasterisation of a full-screen triangle with no memory traffic. In the compute build the manifest carries the same tests as pass conditions, so the add-on does not dispatch those kernels at all.

| Module | Off when | Passes not run | What remains |
|---|---|---|---|
| GI | GI Intensity is 0 and no debug view is active | TM (unless the conversion is on), Sky, SkyMap, MBMap, CanvasCam, Canvas, LumStats, all probe tables and cascades, ProbeAvg0, Gather, TemporalRaw, Atrous0-4, the history copies, the depth pyramid (unless the shadow uses the Hi-Z far steps) | Prep still rebuilds the effect-resolution geometry for the shadow, without the light pickup. The upsample returns no light. |
| Shadow | Shadow Amount is 0 | ContactVB, Contact and every shadow filter pass | The composite takes a shadow factor of 1. |
| Geometry | both of the above | Luma, the flow, the camera fit, GeoFull (unless the edge anti-aliasing is on), Prep, and in the compute build the Resolve kernel | Only TM, the composite with the tonemapper conversion, and the edge anti-aliasing. CRCGI then works as a tonemapper converter at almost no cost. |
| Multibounce | Multibounce is off or its strength is 0 | MBMap | |
| Sky light | Sky Light is off | Sky, SkyMap, CopySkyMap | |
| Canvas | Off-Screen Canvas is off | the canvas still runs to clear itself; with `CRCGI_CANVAS_MARGIN` 0 its passes are removed | |
| GI denoise | Denoise Iterations below a pass's index | the a-trous passes past the count | |
| Camera fit | Automatic Field of View off, no world-space canvas and no field-of-view debug view | CamSamples, CamMotion | The last estimate is kept for when it is turned on again. |

The prepasses are never removed while a lighting module needs them, because both modules depend on the same geometry and motion. When a module is turned on again its history textures hold stale data; every history read is guarded by depth, normal and motion agreement, so the stale data is rejected and the module converges again from fresh samples within its usual number of frames.

---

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

**Smoothed Normals** averages the rebuilt normal with the rebuilt normals of four neighbours, Normal Smoothing Radius effect texels away. Normal Smoothing Edge Stop weights each neighbour by `exp(-d^2)`, where `d` is its distance from this pixel's tangent plane in units of the footprint, so neighbours across a crease are left out. Because GeoFull runs once and every later stage reads its result, the smoothing runs once per frame.

### Effect-resolution geometry (Prep)

Each effect texel covers a block of `divisor x divisor` screen pixels. Prep reads a window around the block (3 x 3 at divisor 1, 4 x 4 at divisor 2, 8 x 8 at divisor 4: the block plus half a texel on every side) and fits the same kind of robust inverse-depth plane, this time through the **nearest** pixel of the block. Seeding with the nearest surface keeps thin geometry in front of a background alive at low resolution instead of averaging it into the wall behind.

The weighted normal equations are solved for `(w0, a, b)` by Cramer's rule, with weights `exp(-r^2 / tau^2) / (1 + (x^2 + y^2) / (c^2 + 1))`. Two rounds are run. The share of the window that lies on the plane is the **coverage**. If fewer than three pixels agree with the nearest one (a speck, a single noisy depth), the nearest pixel that is not on that plane seeds a second fit.

Coverage measures how thin the feature is: `thin = 1 - smooth(0.08, 0.3, coverage)`. A solid surface is evaluated at the texel centre, which keeps the stored depth stable when the camera or the game's TAA jitter moves the picture by a pixel; it never invents an in-between depth, because the plane belongs to one surface. A thin feature is evaluated at its own pixel (`offset = o0 * thin`), because extrapolating its plane off the feature lands in empty space. The fitted depth is soft-capped against the pixel's own depth by an allowance of `zp * (0.02 + pixelAngle * span / sin(SilhouetteAngle))`, so a plane that tilts wildly at a silhouette cannot move the depth far.

The normal is GeoFull's at the chosen pixel, turned towards the camera on thin features by `normalize(lerp(n, -normalize(P), thin))`.

### Chord thickness

A depth buffer only shows front faces, so the thickness of an object has to be inferred. Prep measures it from the silhouette. From the texel's position it walks outwards along eight directions (both ways along x, y and the two diagonals), at 1, 2, 4, 8, ... pixels up to Thickness Search Range steps, and records the first distance where the surface ends: a sample that lies more than the gap behind or in front of the tangent plane,

`zs > max(zt, zc) + gap` or `zs < min(zt, zc) - gap`,  `gap = SilhouetteDepthGap * zc`,  `zt = (P . n) / (V(u) . n)`,

where `zt` is the depth the tangent plane has at that pixel. Ending the object at a surface in front of the plane matters: a branch next to another branch otherwise has no edge on that side, and its estimate flips between measured and unmeasured as the two move. Four rounds of bisection between the last distance on the object and the first one past its edge narrow the edge down to the exact pixel, because with the powers of two alone a pole that moves by one pixel would change its thickness by 40 %.

With the distances `d+` and `d-` to the two opposite edges along an axis, the thickness is the **chord**

`thick = 2 * sqrt(d+ * d-) * pixelAngle * z`,

the smallest over the four axes (a diagonal step covers `sqrt(2)` pixels, so a diagonal product is doubled). The name comes from the intersecting chords theorem: for a round cross-section, the chord perpendicular to the view through a point that lies `d+` and `d-` from the two silhouettes has half-length `sqrt(d+ d-)`. The estimate is exact for a cylinder seen side-on, the shape of most thin occluders (poles, trunks, branches, legs), and it falls to zero towards the silhouette, where a real round object is thin. Measuring along four axes instead of two keeps a pole or rope at 45 degrees from reading 1.4 times its width and pulsing in thickness as the camera rolls past it. An edge the search does not reach counts at its last step, so the estimate is then the least the object can be; wider objects are capped by Object Thickness anyway. A single wall border does not constrain the estimate, which is the intended behaviour: a wall is thick.

The estimate is blended with last frame's at the position the picture moved from, in log space,

`thick = exp(lerp(log(thick), log(thick_prev), 0.7 * depthMatch * normalMatch))`,

where `depthMatch = sat(1 - RelDepth / 0.05)` and `normalMatch = smooth(0.8, 0.95, n . n_prev)`. Averaging in log space treats a doubling and a halving alike, which evens out the remaining one-pixel steps of TAA jitter without biasing the thickness upwards.

Every consumer caps the thickness as `min(thick * ObjectThicknessScale, ObjectThickness * z)`: rays use it as the depth band a surface occupies, the bitmask as the back face of each sample, the far march as the thickness test of each step.

### Light pickup

Prep also stores the light a ray receives when it hits this surface (`Rad`, with mips for the cone blur):

- the picture is pre-filtered with five taps Pickup Blur apart, optionally converted with the tonemapper conversion, raised to Pre-Filter Gamma;
- a continuous surface weight `lum / (lum + SurfaceBounceThreshold)` and an emitter factor `smooth(EmitterThreshold, EmitterThreshold + range / 2, lum)`, `range = EmitterThreshold / EmitterSensitivity`, with Emitter Boost on emitters. The weight is continuous so a small change in shading can never flip a pixel between "source" and "not a source", which made grass tips glow and their bases go dark;
- HDR Light Pickup expands bright sources by the inverse of the game's tonemapper, normalised so mid grey stays where it is, up to HDR Pickup Range;
- the luminance is clamped at Pickup Brightness Cap against fireflies;
- **relit pickup**: where last frame's GI is known for this surface, the light it hands on is built from what the effect knows instead of from the game's baked lighting: the surface's reflectance (its hue at unit luminance and its detail relative to a depth-weighted ring of radius Relit Detail Radius, which divides the slowly changing baked lighting out) times the GI that reached it last frame. Emitters and bright, directly lit pixels keep the picture, because direct light is in the picture but not in the GI. Relit Pickup Bias blends the two.

---

## 3. Motion and the camera

### Optical flow

ReShade gives no motion vectors, so the motion of the picture is estimated by block matching. The pyramid's base (Luma) is the box average of each effect texel's screen footprint in YCoCg; with an even divisor each tap sits between four pixels and the bilinear filter averages them, so a quarter of the taps cover the block. Chroma tells apart two surfaces of the same brightness.

Each level searches a window around the bilinearly upsampled answer of the coarser one: plus or minus four texels at level 3, two at levels 2 and 1, one at level 0. A candidate's cost is

`cost = mean |Y - Y_prev| (5-tap cross) + |dCo| / 4 + |dCg| / 4 + 0.03 * sat(4 * RelDepth(z_prev, z)) + 0.004 * |offset|`.

The depth term breaks ties between similar-looking places by the surface they belong to; the small offset term prefers the predicted motion where the picture is flat. The previous frame is read once per grid point of the search window (`(2R + 3)^2` reads instead of five per candidate) and every candidate takes its taps from that grid. A near-tie between two candidates that are far apart marks the match as **ambiguous**. The output is the motion in screen pixels, the match error plus `0.006 * ambiguity` (read everywhere as the motion confidence `exp(-max(err - 0.01, 0) * MotionRejection)`) and the ambiguity.

### Camera motion and the field of view

The field of view cannot be derived from depth alone: scaling the view plane keeps every plane a plane, so a wrong field of view still gives consistent normals on flat ground and only shows as speckle on curved geometry. It can be measured from motion, though. A camera turn by an angle `w` moves a point at screen position `x` (-1 to 1) by `w / t + w t x^2`, with `t = tan(fov / 2)`; the edges move further than the centre by an amount that depends only on `t`.

CamSamples refines the flow at a 16 x 9 grid to a fraction of a pixel: a zero-mean 5 x 5 patch search (insensitive to exposure changes) within four pixels of the flow, then a parabola through the costs one pixel either side on each axis. Each sample is weighted by how much texture it has, how unique its best match is, and how good it is.

CamMotion fits nine parameters to the 144 samples:

`dx = -a1 - a2 asp^2 x^2 + b2 x y + c y / asp - tx / z + tz x / z + s x`

`dy =  b1 - a2 asp^2 x y + b2 y^2 - c x asp - ty / z + tz y / z + s y`

(`a1, a2` yaw, `b1, b2` pitch, `c` roll, `tx, ty, tz` the camera's own movement, `s` a zoom during the frame). The movement terms shrink with `1 / z`, which the depth buffer separates from the turn. The normal equations are accumulated in one pass and solved by Cholesky decomposition; a second pass re-weights every sample with a Cauchy weight `1 / (1 + r^2 / 1.5^2)` (residual in pixels), which removes moving objects and bad matches. The field of view follows from the turn terms:

`t^2 = (a1 a2 + b1 b2) / (a1^2 + b1^2)`,

and its variance from the fit's residual variance propagated through the Jacobian of that ratio. A Kalman filter merges the measurements over time (`g = P / (P + V)`, `t += g (t_m - t)`, `P *= 1 - g`). A measurement whose own uncertainty is larger than a fraction of the value (between 50 % and 5 %, set by Automatic FOV Strictness) is ignored, so a still camera or a sideways movement keeps the last estimate. Two measurements in a row more than three standard deviations off on the same side are a real change (a zoom, aiming down sights): the estimate's uncertainty is raised to the size of the change, and it follows at once.

---

## 4. Radiance cascades

### Layout

Every cascade is a grid of probes on the surfaces, each with a tile of `N x N` directions over the hemisphere around its normal. Cascade `c` (counting from 0, the nearest) has tile `N_c = BASE_TILE * 2^c` and one probe every `N_c` effect texels, so the number of probes falls by four per cascade and the number of directions rises by four. A cascade's atlas stores one texel per (probe, direction) pair; all cascades have roughly the same texel count.

A cell `(i, j)` of the tile maps to a direction by the Shirley-Chiu concentric map from the unit square to the unit disk, lifted to the hemisphere with `z = sqrt(1 - |d|^2)`. The map is area-preserving and continuous, so every cell covers the same solid angle in projected (cosine-weighted) measure, and the cells of a finer tile nest exactly inside the cells of a coarser one, which the merge relies on. Probe frames come from a branch-free orthonormal basis (Duff et al.).

### Intervals and the penumbra criterion

Each cascade traces only its own interval of distance along the ray. The interval layout follows from a penumbra criterion: in cascade `c` neighbouring directions are `sqrt(2 pi) / N_c` radians apart, so at a distance `r` two neighbouring rays are `r sqrt(2 pi) / N_c` apart. A cascade can resolve light up to the distance where that spacing reaches its probe spacing, `N_c * divisor` pixels:

`end_c = N_c^2 * divisor / sqrt(2 pi)` (in screen pixels), growing by a factor of 4 per cascade.

The cascades before Reach Applies From Cascade keep this layout. From that one on, the ends are spread geometrically from the end of the last natural cascade to Cascade Reach times the screen diagonal (the logarithmic split of cascaded shadow maps), `end_c = end_b * growth^(c - s + 1)` with `growth = (reach / end_b)^(1 / (cascades - s))`. The reach then sets where the far cascades sit and how long they are, and nothing else.

### Rays

A ray starts at the probe, lifted off the surface by Perspective Ray Lift effect texels along the normal. Its screen direction is the projection of the 3D direction, `v = z_O D.xy - D.z O.xy`. A straight 3D ray projects to a curve in depth:

`z(d) = z_O / (1 - d k)`,  `k = pixelAngle * z_O * D.z / |v|`,

after `d` screen pixels. The depth changes in proportion to the depth it starts at, and bends towards the ray's vanishing point; this is exact for any distance from the camera. With the Slope heuristic, the Field of View is replaced by Ray Depth Slope (the view-plane height of the screen) for games whose field of view keeps changing. The drift is soft-capped at Ray Depth Drift Limit times `DepthTolScale`, which keeps a ray near the camera from leaving the depth of everything around it within a few texels.

Each cascade marches Ray Steps (near for cascades 1 and 2, far for the rest) evenly over its interval, starting at an offset in the first step. The offset is interleaved gradient noise of the texel, and with Ray Jitter Accumulation it moves every frame along an R2 low-discrepancy sequence, so the temporal accumulation integrates the whole step instead of one point. Rays Per Cell places 1 to 4 sub-rays in each direction cell (the centre, the quadrant centres, or a centred rank-1 lattice for three), and the jitter moves the whole pattern within the cell. Adaptive Ray Count traces four rays on probes whose history is new and one fewer on probes whose history is settled.

Cascade Cross-Fade continues each ray into its parent's interval with the same step and fades this cascade out across that zone, which removes the seam where one cascade hands over to the next.

### Hits

A ray hits a surface when its depth falls in that surface's band:

`hitLo = z_s - HitFrontTolerance * thick`,  `hitHi = z_s + thick`,

`thick = min(objThick + |dz_step| + min(slopeStep, z_s / 4), HitThicknessCap * z_s) * darkMul`,

where `objThick` is the capped chord thickness, `dz_step` the ray's own change in depth during the step, and `slopeStep = z_s |n.xy . dir| / |n . (u, 1)| * stepView` the surface's change in depth across one step. A longer step gets a thicker band in proportion, the way a shadow-map bias grows with the cascade's texel size, so no per-cascade multiplier is needed. Dark Surfaces Block Rays thickens dark surfaces (`darkMul = 1 + 2 * block * (1 - smooth(0, 3 * threshold + 0.02, lum))`), which turns the game's own shadowed areas into occluders. From the fourth cascade on, the band spans the whole depth range of the step's footprint from the min / max pyramid, so relief inside a coarse step needs no guessed thickness.

An exact early-out skips everything for a step whose ray is in front of the surface by more than the widest band the surface could ever have, which is most steps of a ray in open space.

A hit's light is weighted by:

- **depth separation**: `sepW = 1 - smooth(limit * (1 - softness), limit, |relSep|)`, `relSep = (z_s - z_P) / (z_P + DepthEps)`, with the limit relaxed by Far Cascade Separation Relax per cascade and tightened by Foreground-to-Background Block for emitters in front of the receiver. A distant background must not light a near object through a gap;
- the **facing check** `lerp(1, sat(n_s . -D * slope + bias), intensity * reliability)`, which removes light from surfaces facing away. Its reliability fades with thickness, because a thin object's normal is noise;
- the **falloff** `1 / (1 + 16 * HitDistanceFalloff * t^2) * lerp(1, 1 - z_P, ProximityCameraDistanceInfluence)`, with `t` the travel as a fraction of the full reach. It is free of resolution and divisor.

A ray that leaves the screen marches on through the off-screen canvas, or, in the near cascades, picks up the remembered texel next to the border (or the border pixel) as a hit under the same rules, scaled by Screen Edge Extension.

### Merging

A cascade texel's result is `L = hit ? radiance : carry * parent(dir)`. The parent value of a direction comes from the four bilinear parent probes. The direction's four child directions (the cell split in four) are re-expressed in each parent's own frame, looked up in that parent's tile (bilinearly between its cells with Bilinear Direction Merge), and averaged with the parent weights. A child direction below a parent's horizon (`D . n_parent <= MergeHorizon`) is skipped for that parent, so light from behind a surface never crosses into a probe on the other side of a crease.

The parent weights are computed once per probe in the probe tables:

`w_j = bilinear_j * ProbeWeight * SegmentVisibility`,

`ProbeWeight = exp(-RelDepth * K) * (n . n_j)^ProbeNormalPower` (relative depth and normal), or `exp(-d^2 K / 4) * sat(0.75 n . n_j + 0.25)` with `d` the parent's distance from the receiver's tangent plane in probe spacings (surface plane), `K = ProbeDepthSharpness / (1 + MergeSharpnessFalloff * level)`.

Merge Visibility checks three points along the straight segment from the child probe to each parent against the depth buffer; a surface that sticks out in front of the segment by more than the tolerance blocks it (`occ = sat((P.z - z_s) / (tol * P.z) - 1)`), so light does not leak through a thin wall between a probe and its parent.

Energy Carry scales what each merge hands down, `carry = EnergyCarry^(log2(end_{c+1} / end_c) / 2)` from Energy Carry From Cascade on. The far cascades see light from further away, which falls off with distance; the carry compensates for the energy the finite reach and the hit falloff take out.

### Probe tables and probe placement

Everything a probe's texels share is computed once per probe: where the probe sits, its history validity, its four parent weights and its four history weights. A probe considers five candidate texels of its tile (the centre and four taps a quarter tile away) and ranks them: a solid surface first, then a thin feature, then the sky. Thin features cover a texel in one frame and miss it in the next; a probe that jumps onto and off a pole re-traces from a different surface every frame, which made the cascade samples crawl along thin objects whenever anything moved. Among the best rank the fine cascades keep the centre when it qualifies; the coarse cascades (probes 16 and more pixels apart) take the median depth, so they do not jump between a near and a far wall either.

### Far-cascade accumulation

From Far Cascades: Accumulate From Cascade on, every cascade keeps its own history: the four probes around the position the picture moved from, each counted only if it sat on the same surface (depth within Depth Change Guard, normals within about 45 degrees), blended over

`frames_c = min(TemporalFrames * Growth^(c - start + 1), 64)`.

A rise in light much larger than the noise is let through faster (Light Change Guard), so a lamp switched on reaches the far range at once. Far Cascades: Jitter moves each accumulated probe within the middle half of its tile every frame, the same offset for the cascade and the merge that reads it, so the history averages the tile instead of one point; this removes the static pattern of the long cascades. The merged result is what is stored, so the cascades below merge against the accumulated one.

---

## 5. Multibounce

A hit surface hands on, in addition to its picked-up light, the GI that last frame's accumulation put on it, as light of its own colour. Two things make this stable.

**Penumbra-matched reading.** The bounce is read over the penumbra of the ray that found the hit. At travel `r` in cascade `c` neighbouring rays are `r sqrt(2 pi) / N_c` apart, so the patch is

`wTex = r * sqrt(2 pi) / (N_c * divisor) * MultibounceSpread` effect texels wide.

Near hits are resolved tightly, far hits over a wider patch, so the bounce spreads in proportion to the distance it travels. With the map, this is one fetch of the multibounce map at `lod = log2(wTex / secondary)`. Without it, five reprojected taps, each weighted by depth and normal agreement with the hit surface, so light stays on its plane: a lit floor reaches the wall of a corner by bouncing, not by being blurred into it.

**Colour and energy.** What is seen of a surface is its reflectance times the light that reached it. Taking the seen colour as the reflectance would hand on red light to a red-lit white wall, and the bounce would grow more saturated with every frame (the colour runaway of single-coloured rooms). The reflectance chroma is therefore adapted to the light, in the manner of a von Kries transform:

`c = chroma(seen) / lerp(1, chroma(E), share)`,  `share = sat(rho * lum(E) / lum(seen))`,

normalised to unit luminance and to no channel above 1, where `E` is the GI arriving at the surface (known) and the remainder of the seen brightness is taken as white direct light. A bounce is then never more saturated than the surface is. The returned light is

`bounce = rho * c * E * MultibounceStrength * GI Intensity * (1 - RelitBias)`,

clamped to `0.9 * E` in every channel with one common scale, so the hue is kept. Reflectance times gain below 1 makes the series of bounces between frames converge for any colour and any setting; with GI Intensity and Multibounce Strength above 1 it would not, so this is the one clamp the physics requires.

---

## 6. Sky light

The sky tint is the chroma of up to six sky samples near the top of the screen, blended with the custom colour by Sky Color Source and Blend and desaturated by Sky Tint Saturation. With the directional sky map, each of its 64 x 32 texels averages the sky pixels of its patch of the screen; patches where no sky is visible keep last frame's colour with a confidence that fades by 2 % per frame, and the map is stored premultiplied by that confidence, so its mips fill the gaps with the surrounding sky.

ProbeAvg0 weights each direction of the nearest cascade's probes by its transmittance (the share of its rays that reached nothing) and by how sky-facing it is (`smooth(SkyDirLow, SkyDirHigh, -D.y)`), and looks up the sky map in that direction. Directions that leave the view frustum use the screen border they lean towards. The gather adds

`sky = tint * SkyLightStrength * sat(vis / SkyVisibilityNorm)^SkyOcclusionContrast * edgeFade`,

so open places receive the sky and enclosed places do not. The sky is an ambient layer gated by the cascades' visibility, not a capture of the sky's radiance.

---

## 7. The off-screen canvas

The canvas extends the effect-resolution screen by a margin on each side and remembers what left the screen. On screen it stores each texel's outgoing light (its pickup and its multibounce, so a ray that finds a remembered surface gets its bounce too), its distance from the camera (`z * |view ray|`, which does not change when the camera turns) and its darkness (the shadow it was in, from last frame's shown shadow, times Canvas Shadow Memory). Off screen it reprojects last frame's canvas.

The reprojection treats the motion at the nearest border pixel as a camera turn: the shortest rotation that carries the border's view ray into its previous direction is applied at the canvas texel's own view angle. A remembered point far outside the screen then moves as far as a turn really moves it; a plain shift at the border's speed would leave it trailing behind, more the farther out it is. Where the border's motion match is poor, the camera's mean motion from CanvasCam is used instead. In the world-space mode the camera's measured motion (the CamMotion fit) is applied at each point's remembered distance, solving `prev = us - motion(us, depth at prev)` with three fixed-point steps.

The light stays as it was seen; only its trust fades. Fading memory multiplies the trust by Canvas Memory per frame, and both modes multiply it by `exp(-0.05 * SpeedFade * max(speed - 1.5, 0))`, with the speed in percent of the screen height per frame. A ray uses a texel with the trust curve `w^2 (2 - w)`, so the long tail of almost-forgotten texels counts for less than its value and stale light fades out smoothly. A camera cut (CanvasCam: the 3 x 3 grid's pattern no longer correlates with last frame's after one global gain, and it differs by 15 % on average, or by 35 % whatever the pattern) empties the canvas.

---

## 8. GI filtering, upsample and composite

### Gather

Each effect texel reads the nearest-cascade probes around it with tent weights over a 2 x 2 or (with Gather Smoothing) 4 x 4 probe neighbourhood, times the probe weight against the texel's own surface. The result stays physical light: the bounce shaping is applied after the filter, to what is shown only.

### Temporal accumulation

Before anything is accumulated, the raw GI is clamped to `mean + 3 sigma` of its 3 x 3 neighbourhood (fireflies). The history is read bilinearly at the position the picture moved from, each of the four taps weighted by depth agreement (Depth Change Guard) and normal agreement. The light-change guard compares this frame with the history beyond the pixel's own noise:

`dz = 2.5 sqrt(var)`,  `rise = max(L - L_h - dz, 0) / (|L| + |L_h| + 0.02)`,  `drop` likewise,

`lightOk = sat(1 - rise / guard) * sat(1 - drop / (guard * (1 + 3 * escaped)))`,

where the variance comes from the accumulated luminance moments once the pixel is a few frames old and from the neighbourhood before that. A drop where the cascades' rays escaped is mostly missing data, not a real occluder, so it is tolerated more. A change of colour at the same brightness counts as a light change too. The history luminance is clamped to `mean +- k sigma` of the neighbourhood, with `k = lerp(1.25, 8, motionConfidence)`: tight where the motion is uncertain, loose where it is trusted. The blend weight is

`w = (1 - 1 / min(age + 1, TemporalFrames)) * lerp(0.5, 1, confidence) * continuity`,

and the luminance moments `(L, L^2)` are accumulated with the same weight, so every pixel knows its own variance.

### Variance-guided a-trous filter

Up to five passes of a 5 x 5 B3-spline kernel (`3/8, 1/4, 1/16` per axis) with the tap spacing doubling every pass (`DenoiseStep * 2^i`, shrunk with depth by Denoise Distance Shrink), as in SVGF (Schied et al. 2017). A tap's weight is the kernel weight times

- a geometry term: the tap's distance from the centre's tangent plane in footprints (`exp(-d^2 * sharpness)`), or its relative depth (`exp(-24 * RelDepth * sharpness)`), or its absolute depth difference;
- a normal term `sat(0.75 n . n_t + 0.25)^power`;
- a colour term `lerp(1, exp(-(dY + dC / 2) / ((4 sigma + 0.05 L + 0.001) * strength)), VarianceGuide)`, in YCoCg so a red bounce next to a green one of the same brightness is not blended.

`sigma` is the standard deviation of the accumulated mean, `var / min(age, 12)` in the first pass, propagated through every pass as `sum w^2 var / (sum w)^2`. Where the light is clean the filter stops at small differences; where it is noisy it blends more.

The last pass applies the **bounce shaping** to what is shown only: Bounce Saturation, the three hue filters (`lerp(c, lum, (1 - smooth(0, width, hueDistance)) * strength)`), the colour temperature (red and blue scaled by plus or minus 15 % in opposite directions), the bounce contrast curve (`c * clamp((lum / pivot)^(contrast - 1), 0, maxGain)`) and Dark Area Boost against the log-average screen brightness. None of it reaches the history, the multibounce or the relit pickup, so none of it can compound between frames.

### Upsample and composite

Each screen pixel takes the four nearest effect texels, weighted bilinearly, by depth (the texel's distance from the pixel's tangent plane in footprints, or its relative depth) and by `sat(0.75 n . n_t + 0.25)^power`, with the receiver normal taken from GeoFull at the pixel itself. A thin feature that matches none of the four takes the closest one in depth. The bilinear mode reads the filtered GI directly.

Surface Albedo Response multiplies the GI by `lerp(1, lr * lerp(1, chroma, 0.5), response)`, `lr = clamp(lum / localMean, 0.2, 2.5)`, so mortar, dirt and seams receive less light and coloured surfaces take coloured light. The shadow factor `F` (section 10) multiplies the GI and darkens the game's picture by 65 % of itself when Shadow Amount is positive. The GI is added with a soft limit against the headroom left above the pixel,

`added = lerp(gi, H (1 - exp(-gi / H)), rolloff)`,  `H = max(peak - base, HeadroomFloor)`,

so very bright GI approaches white smoothly instead of clipping, and the game's own image is never compressed.

---

## 9. Convergence

A clean, settled image needs about ten frames of history. The near field accumulates over Frames Accumulated (about ten frames in the shipped tuning), and three properties keep that short:

- The radiance cascades produce no random grain. Their directions are fixed per cell, and the jitter moves along low-discrepancy sequences (R2, period 16 frames, and interleaved gradient noise between texels), so every frame adds new, evenly spread information. What remains after a few frames is a structured residual that the variance-guided filter removes, not noise that needs hundreds of samples.
- The variance of every pixel is tracked (the luminance moments). A young pixel is filtered harder and its history clamped tighter; a settled one is filtered less. The image is presentable from the first frames and sharpens as the history grows.
- The far cascades keep their own, longer histories, but their light is low in frequency, their probes are few and each of them is accumulated before it is merged into the nearer cascades. The near cascades converge at their own rate on top of it.

The shadow converges on the same time scale (Shadow Frames Accumulated), and its history shortens automatically with motion (section 10).

---

## 10. CTAO: Chord-Thickness Ambient Occlusion

The shadowing system darkens places that are more enclosed than their surroundings: crevices, joints, corners, the base of objects, and the area under ledges, roofs and overhangs. It runs at the contact resolution, one probe per contact texel, placed on the full-resolution pixel nearest the texel centre so no depth is ever blended across an edge.

The weakness of screen-space ambient occlusion is the depth buffer's missing back faces. Horizon-based methods treat everything in front of a sample as infinitely thick, so a lamp post casts a shadow as wide as a house onto the wall behind it. Methods with one constant thickness for all objects trade that halo for missing occlusion from walls, and the constant has to be chosen per scene. CTAO uses the measured chord thickness of every sample instead. A pole blocks only the angles a pole covers, a wall blocks everything behind it, and the search radius can be large without halos, because what lies far behind a thin occluder is correctly left open.

### Visibility bitmask

In the manner of screen-space visibility bitmasks, Bitmask Slices slices through the probe are read in both directions over Bitmask Radius. The slices rotate by a low-discrepancy increment every frame and by interleaved gradient noise between pixels; the samples along a slice are spaced by `travel = 1 + radius * ((i + jitter) / steps)^StepSpacing`. Seen from the probe, every depth sample `S` occupies the angles from its front face `S` to its back face `S * (z + thick) / z`, where `thick` is its capped chord thickness times Bitmask Thickness Scale. Both are expressed as signed angles from the view direction within the slice and placed on the half-circle around the normal projected into the slice:

`u = sat((h - n_angle + pi / 2) / pi)`, the sectors from `min(u_f, u_b)` to `max(u_f, u_b)` of 32.

The sectors are rounded to whole sectors, so a sample grazing the horizon (flat ground, depth noise) covers less than one and marks none. Only what lies above the probe's tangent plane can block it: a sample below the plane marks nothing, and an occluder that reaches below the plane (the back of a deep surface) is cut where it crosses it. A margin above the plane, about one sector facing the camera and up to about 17 degrees at grazing views, counts as the surface itself, because far depth and its normal are coarse and samples there would flip above and below the plane from frame to frame. Occluders count only within twice the radius in view space, so at grazing angles the screen radius does not shade from far off. Thin features cast nothing.

The slice's visibility is `1 - popcount(mask) / 32`; the mask is an `OR` over the samples, so overlapping occluders are counted once. The average occluder distance of the sectors that became occluded, weighted by how many sectors each sample added, is kept for the penumbra. Surfaces seen almost edge-on get no shadow (`lerp(1, vis, sat(6 n . V))`), since what a shadow would show there is under a pixel.

### Contact march

The march traces eight cosine-distributed directions per probe (two rotations of the nearest cascade's layout), six steps spread evenly over Shadow Contact Range. Each step's occupancy ramps in over the depth the ray itself covers in one step (at least 0.75 pixel):

`occ = smooth(bias, bias + ramp, delta) * (1 - smooth(band * 0.6, band + ramp, delta))`,  `T *= 1 - occ`,

where `delta` is how far the ray is behind the surface and the band depends on the range, not on the step. A fixed ramp would turn every step that jumps further in depth than the ramp into a coin flip between neighbouring pixels.

### Far march and the disjoint split

The far segment looks for the shadows of ledges, eaves and overhangs beyond the near range. Its six steps grow geometrically from the end of the near range to the end of Shadow Far Range, `travel_f = nearEnd * g^(f + jitter)`, `g = ((nearEnd + far) / nearEnd)^(1/6)`, so the far range is covered at a cost that grows with its logarithm. A step occludes while the ray is behind the surface by less than its measured thickness, with at least half the depth the step itself covers, so a thin slab seen from below is not stepped over:

`occ = smooth(bias, bias + ramp, delta) * (1 - smooth(t, t + ramp, delta)) * lerp(1, 0.35, smooth(0, 1, f / steps))`,  `t = max(thick, ramp / 2)`.

The distance weight falls smoothly to about a third at the end of the range, which gives large shadows a soft outer edge while the contact at their base stays dark. With the Hi-Z far steps, each step tests the nearest surface of its whole footprint in the depth pyramid, so no occluder between two steps is missed.

With the bitmask and the far march together, both used to see the same corner: the bitmask found the wall within its radius, the far march found the same wall continuing beyond it, and the product of the two darkened the corner twice. The two are now disjoint. Each march direction is first tested at half the bitmask radius and at the radius with the contact test; a direction that is blocked there belongs to the bitmask, which has already counted it, and the far march does not continue it. The far transmittance is averaged over the open directions only, and the visibility is

`T = visB * T_far(open)`,

which is `P(open near) * P(open far | open near)`. Each direction is counted once, and the far march adds only what lies beyond an open near range.

### Penumbra

Shadow Penumbra widens the shadow's blur with the distance to what cast it, using the same reasoning as the multibounce's penumbra: an occluder `d` pixels away shades a band about `d * 0.5 rad * sqrt(2 pi) * ShadowPenumbra` wide, so the blur reach is scaled by `clamp(0.5 * width / span, 1, 4)`. The base where two objects touch stays sharp, and shadows cast from further away widen and lighten, as real penumbras do. The occluder distance is averaged over the probe's 3 x 3 neighbourhood, weighted by how much each texel is shadowed, so the blur width does not wobble from frame to frame.

### The one-pass shadow filter

The filter keeps the history and what is shown apart, in the four channels of one texture:

| Channel | Holds | Read by |
|---|---|---|
| r | accumulated visibility before any blur | next frame's history, and nothing else |
| g | linear depth | the history's depth test, the blur's and the surround's surface tests |
| b | the blurred visibility that is shown | the resolve, the off-screen canvas's shadow memory, next frame's surround |
| a | the surround the resolve compares with | the resolve |

A blurred value that is accumulated again is blurred again in the next frame, and during motion that recursion smeared a moving shadow along its path. Here the blur never reaches the history.

**History.** The 3 x 3 contact texels of this frame's march are weighted by how well their depth continues this texel's surface (its one-sided slope on each axis, with a tolerance widened by the depth noise on smooth surfaces). Their weighted mean `mu`, standard deviation `s` and range `[lo, hi]` bound the history before anything is blurred. With the motion measured at the texel,

`conf = exp(-max(err - 0.008, 0) * max(MotionRejection, 40))`,  `speed = 1 / (1 + |flow| / 4)`,

the history is clamped to

`[max(mu - g s, lo) - 0.015, min(mu + g s, hi) + 0.015]`,  `g = lerp(0.75, 1.5, conf * speed)`,

and blended over `N_eff = max(ShadowFramesAccumulated * speed, 1)` frames:

`r = lerp(current, clamped history, (1 - 1 / N_eff) * sat(1 - RelDepth / 0.01) * lerp(0.5, 1, conf))`.

A still camera keeps every frame of the history and the wider clamp; a fast pan or a moving character shortens the history and tightens the clamp at once, so stale shadow is dropped within a frame or two. The 1 % depth test keeps the history from another surface. Where almost nothing around the texel continues its surface (far ground near the horizon, thin edges) the window widens, for a still camera only, so the history can do the averaging the blur cannot.

**Blur.** Sixteen bilinear taps (4 x 4, each the average of 2 x 2 contact texels, the inner four adjacent to the centre and the outer ones the blur's reach away) read the accumulated signal: each tap is this frame's march blended with last frame's history at the tap's reprojected position with the same weight as the centre. What is shown is the blur of the history, not a history of blurs. A tap counts by how well its depth continues the surface, so the blur never crosses a depth step but runs around creases. A variance guard keeps the base of a shadow: where the middle of the footprint is darker than the blur by more than the taps' spread, it is the contact itself and is kept, at full strength near the camera and none from Shadow Detail Distance on.

**Surround.** A ring of radius Shadow Contact Range around the texel, read from last frame's shown result (steady) where the history is valid, each tap weighted by its distance from this texel's tangent plane.

### The three-pass shadow filter

`CRCGI_SHADOW_DENOISER 2` runs a history pass (3 x 3 min / max clamp of this frame's march, the same motion-adaptive history length and 1 % depth test), then a separable nine-tap gaussian (sigma about 2.2 taps) on the surface plane: the depth stored with each tap is compared with the centre's depth extrapolated by the centre's own slope along the blur axis, so the blur stops at depth edges without extra fetches. The vertical pass builds the surround once per contact texel.

### Resolve

The resolve upsamples the shown visibility and its surround on depth and compares them:

`T_ref = max(lerp(surround, 1, 0.75), 0.25)`,  `ratio = clamp(T / T_ref, 0, 1.15)`,  `F = ratio^(2 * ShadowAmount)`,

faded by Max Shadow Distance. Only places more enclosed than their surroundings change, which is what separates ambient occlusion from a darkening of everything near geometry. Above 1, Shadow Amount deepens the contrast progressively. Below 0 the factor brightens those places instead, as if the surrounding walls filled them with light. Thin pixels take no shadow, because their probe may sit beside them.

### Calibration and accuracy

Calibrated per game (the search radius, the far range, the thickness scale, the bias and the filter's history length against reference images), CTAO gets to roughly 90 % of a ground-truth reference. Its accuracy depends on the chord thickness being right: very thin geometry such as hair, fur and beards is below what the silhouette search can measure, and is marked thin and left unshadowed rather than shadowed wrongly.

---

## 11. Edge anti-aliasing

A morphological pass in the manner of SMAA 1x, on depth silhouettes only, after the composite. GeoFull marks an edge between a pixel and its left or upper neighbour when the step in inverse depth is larger than a threshold (`lerp(0.03, 0.01, quality)` relative) and larger than twice the slope on either side; inverse depth is linear across any plane on screen, so a slanted floor or wall, however steep, never counts. The sky counts as infinitely far. The blend pass searches each edge's length both ways (4 to 24 pixels with Silhouette AA Quality, one bilinear read per step), finds whether its ends turn up or down, computes the area of the straight line through the edge's ends that covers each pixel, and blends the pixel with its neighbour across the edge by that area. Textures, the GI's own detail and the UI are never touched. In the compute build, 8 x 8 tiles with no silhouette are skipped.

---

## 12. Tonemapper conversion and HDR

An SDR picture is the scene light pushed through the game's tonemapper. The conversion inverts the Input Tonemapper (each curve has an exact inverse up to its own clipping), scales the scene light, applies the Output Tonemapper and re-encodes:

`x = T_in^-1(sRGB^-1(c)) * gain`,  `x = pivot * (x / pivot)^contrast`,  `y = T_out(x)`,  saturation around the pixel's own luminance.

Match Mid-Grey finds the gain once per frame by a 26-step bisection in log space for the scene light that `T_out` maps to where `T_in` put mid grey (moved by Input Exposure), so only the contrast, the highlight roll-off and the colour of the new curve change. Keep Clipped Whites keeps pixels that were white white (some curves do not reach 1 from the light level the inverse gives a clipped pixel). Output Dither adds triangular noise of a few 8-bit levels, because undoing and re-applying a curve in 8 bits stretches some ranges and bands. The conversion applies to SDR output only; in HDR (scRGB, HDR10) the picture is decoded to light, the GI is added there and it is encoded again, so highlights keep their range.

---

## 13. Performance and the cost-to-image ratio

On the reference machine (an overclocked RTX A4000 Mobile, comparable to a desktop RTX 3060 Ti or RTX 4060, at 1440p with DLSS Quality in The Witcher 3), the compute build runs the whole pipeline in about 5 ms per frame on average, between 4.6 and 5.3 ms, with less than 140 MB of video memory and less than 0.2 ms of CPU time on an i7-11850H. The CPU time is the add-on's recording of the dispatches and barriers; on Direct3D 11 and Vulkan the settings are uploaded only in frames where they changed.

Where the time goes follows from the structure. The cascades are the largest part, about half of the GPU time: every effect texel traces Rays Per Cell sub-rays through every cascade, and the cost per cascade is nearly constant by construction. The next largest are the full-resolution passes (GeoFull, the resolve with its upsample, the composite, the edge blend), the shadow at the contact resolution, the a-trous passes, and the motion search. Everything else (the 1 x 1 passes, the pyramids, the probe tables, the sky map) is small.

The ratio between cost and image comes from a few decisions:

- Diffuse light is computed at a quarter of the resolution and restored at full resolution by a normal- and depth-aware upsample. Light that varies slowly loses nothing visible, and every effect-resolution pass costs a sixteenth.
- Radiance cascades give every distance the angular resolution it needs and no more: near light gets many probes and few directions, far light few probes and many directions. The cost per cascade stays flat as the reach grows.
- Nothing random is traced, so the noise to remove is small and structured, and a short history (about ten frames) with a variance-guided filter is enough. Long histories, which cost ghosting in motion, are kept only where light is low-frequency (the far cascades).
- Work that depends only on a probe is computed once per probe (the probe tables), not once per direction.
- The shadow's bitmask counts occluders in one pass over a few depth samples per slice, about half the cost of an eight-ray march, and the far march only continues directions the bitmask left open, so blocked directions cost nothing beyond the two near tests.
- Modules that are off cost nothing.

Calibrated as carefully as the included Witcher 3 tuning, the result is a genuine alternative to that game's native ray-traced global illumination and ambient occlusion. Its multibounce is richer than the native implementation's, because every frame's accumulated GI is fed back as the light of the next bounce, and its temporal shimmer in dark areas is about the same. It falls behind on very thin geometry such as hair and beards, which is below what the silhouette search can measure: such pixels are marked thin, take their light from the solid probes around them and get no contact shadow, so they can look noisier than in the native implementation. Hair also tends to come out somewhat darker than without the effect, the same tendency the game's native path tracing shows, to a lesser degree. All of it at a fraction of the ray-traced modes' cost.

The memory is dominated by the effect-resolution buffers (geometry, the GI, its history and moments, the filter's ping-pong), the cascade atlases and their histories, the full-resolution geometry and silhouette targets, the contact-resolution shadow buffers and the canvas. History textures are swapped, not copied, in the compute build.

---

## 14. The compute architecture

### From one source to two builds

The source is the whole effect as one ReShade FX file, every pass a pixel shader. The generator turns it into the kernels, the manifest and the thin effect mechanically: a kernel runs a pass's own function once per texel of its render targets, at the same texel centre, and stores what the pass returned. On the way:

- `tex2Dlod(s, c)` becomes `Texture.SampleLevel(state, c.xy, c.w)` with the sampler's filter. The source samples with explicit levels only, so a kernel reads exactly what the pass read.
- Helpers that take samplers as parameters are specialised per call, because compute shaders cannot take texture objects as function arguments on every target.
- `discard` becomes "write nothing", which is what it did to a render target.
- Frame history uses texture pairs that the add-on swaps instead of the copy passes.
- The 144-point loops (LumStats, CamMotion) are spread over 144 threads with a group-shared reduction.
- Excluded UI can be kept from emitting light: the light pickup reads black there and the sky and brightness statistics skip it.
- Kernel-level speed changes are applied behind their own switches, where they change how the work runs rather than what it computes.

The effect keeps the settings (the add-on reads them every frame), the composite and the edge anti-aliasing. Its technique carries one `def_<NAME> = NAME;` annotation per definition the kernels use; the add-on compares them with its own values at every build and refuses to run on any difference, so the effect and the kernels can never disagree about a divisor.

### Dispatch, barriers and grouping

Every frame, right before the effect's technique, the add-on copies the picture (and the depth view), uploads the constants when they changed, runs the passes whose conditions hold, and swaps the history pairs. A pass's outputs go to unordered access before it and back to shader resource after it. Consecutive passes that neither read nor write what another one of them writes are grouped: one barrier before the group, none between its passes, so the GPU may overlap them. This is the closest substitute for async compute that ReShade's add-on API allows, since it exposes only the game's own queue. On Direct3D 11 the driver orders the dispatches itself.

### Optimization switches

Each compiled switch is an independent preprocessor definition; 0 runs the baseline code. The proven switches change only how the work runs and give the same picture; the experimental ones are faster on some GPUs and slower on others, and need tuning per GPU.

| Switch | What it does | Why it is faster, and the trade-off |
|---|---|---|
| `CRCGI_TILE_GEOFULL` | GeoFull loads the depths of its 8 x 8 group plus a two-pixel apron (12 x 12) into group-shared memory once; every thread reads its 3 x 3 and 5 x 5 taps from there. Where the 3 x 3 neighbourhood is exactly planar in inverse depth (residual below 0.015 % of `w`), the closed-form central-difference plane replaces the two re-weighted rounds. | The pass reads 13 depths per pixel; from a shared tile each depth is read and linearised once per group instead of up to 25 times. The planar shortcut gives the same plane where the fit would converge to it in one step. |
| `CRCGI_FUSE_PYRAMID` | The three depth pyramid levels in one dispatch: each 8 x 8 group reduces level 1 into group-shared memory, then levels 2 and 3 from there. | Two dispatches and two barriers less, and levels 2 and 3 never touch memory as inputs. Used where the effect size divides by 8. |
| `CRCGI_FUSE_PROBE0` | The nearest cascade averages its probes as it writes them, through group-shared memory. | One dispatch and one full read of the nearest cascade's atlas less. The average is taken at the atlas's own half-float precision, so the result is the same as the separate pass. |
| `CRCGI_FUSE_SKY` | The sky tint is computed by one thread inside the sky map's dispatch. | One dispatch and one barrier less; the tint's single-thread loop overlaps the map, which never reads it. |
| `CRCGI_TILE_EDGE_AA` | GeoFull marks every 8 x 8 tile that contains a silhouette (a group-shared flag, one write per tile); the edge blend skips pixels of empty tiles. | Most of the screen has no depth silhouette, so most blend pixels exit after one read. Always on. |
| `CRCGI_CONTACT_HIZ` | The far contact steps test the nearest surface of their whole footprint in the depth pyramid instead of the pixel they land on. | No occluder between two steps is missed, at the cost of a slightly different shadow; the pyramid is built for the cascades anyway, so it costs only the fetch. |
| `CRCGI_ROW_GROUPS` | The full-resolution and contact passes run 16 x 4 thread groups instead of 8 x 8. | Wider rows match the memory layout of some GPUs better for passes that read along rows; others prefer square groups. Same picture. |
| `CRCGI_TILE_FLOW` | The motion search reads luminance and depth from group-shared tiles. | Neighbouring candidates of neighbouring texels overlap heavily; a tile removes the redundant fetches. Faster where the search is fetch-bound, up to 2/255 of difference from the shared tile's coverage. |
| `CRCGI_TILE_ATROUS` | The first two a-trous passes read their taps from group-shared tiles (integer tap spacing only). | Their taps are dense enough to share; the later passes' taps are too far apart. Same picture. |
| `CRCGI_SHARE_PROBE_DATA` | The threads of one probe group share the probe and parent frames in group-shared memory. | Saves the per-thread rebuild of the frames; the group-shared traffic and the barrier make it slower on some GPUs. |
| `CRCGI_PARALLEL_TM` | The tone curve bisection evaluates eight candidates in parallel per step. | Shortens a one-thread dependency chain at the start of the frame; it only matters when nothing else can overlap it. |
| `CRCGI_PACK_CASCADES` | Cascade textures are sized per level to the probes each level actually reads, instead of padded to the farthest tile. | Less memory and better cache use; the addressing differs, so the picture moves within 1/255. |

The runtime switches change nothing that needs a recompile. **GI Checkerboarding** updates the probes of the accumulated far cascades every other frame in a checkerboard, reusing their reprojected history in between: less GPU time in the far cascades, which react one frame later. **Shadow Checkerboarding** traces four of the eight march directions per contact texel, alternating between neighbours and frames, while the history and the blur are on: about half the march's cost, with the blur and the history averaging the two sets. **Group Independent Passes** is always on.

### The For Nerds tab

The add-on's For Nerds tab lists every pass in the order it is dispatched, with its GPU time (timestamps around each pass while the tab is open), its thread groups, its output sizes and formats, the textures it reads, a description of what it computes and its core equations. Selecting a pass and one of its outputs shows that output as it is right after the pass ran: a small inspector kernel reads the texture at `t3` and writes a 512 x 288 RGBA8 view (one channel or all, a heat map, or an octahedral normal decoded, with a scale and an offset), with a barrier around it so the pass's output is read in shader-resource state and handed back as it was. A texture that a later pass writes again shows this pass's result.

---

## 15. Limits of ReShade and of screen space, and the workarounds

| Limit | Consequence | Workaround in CRCGI |
|---|---|---|
| No camera matrices | Positions, normals and ray paths need the field of view, which a game does not expose | The field of view is a setting, or it is estimated from the motion of the picture during camera turns (nine-parameter fit, Kalman filter) |
| No motion vectors | History must follow the picture without the game's motion | Block-matching optical flow on a YCoCg pyramid, with depth-aware costs, an ambiguity measure and a per-pixel confidence; every history read is guarded by depth and normal agreement and weighted by the confidence |
| Depth only, no normals | Normals have to be rebuilt; fine detail is lost; thin features have no reliable normal | Robust inverse-depth plane fits with outlier rejection; thin features detected and turned to face the camera; optional smoothing |
| Front faces only | Object thickness is unknown, which makes rays and occlusion leak or halo | The chord thickness from the silhouettes, averaged over time in log space |
| Only what is on screen | Light from behind the camera or around a corner is missing; light from just off screen pops in and out at the borders | The off-screen canvas remembers what left the screen, reprojected as a camera turn, fading by time and speed, cleared on cuts; the screen border is extended for the near cascades |
| The picture already contains the game's lighting | Light picked up from the picture includes shadows and baked light; colour of light and surface are mixed | The relit pickup rebuilds the light a surface hands on from its reflectance and the GI that reached it; the von Kries adaptation divides the colour of the light out; dark surfaces can act as occluders |
| One queue, no async compute | Passes cannot overlap a game's frame or each other freely | Independent passes are grouped behind one barrier; small passes are fused; modules that are off are not dispatched |
| No access to the game's draw calls in a plain effect | The UI is lit and analysed like the scene | The add-on can capture chosen UI shaders into a mask that is excluded from the light pickup and the composite; fog layers can be captured so the GI goes under the fog |
| 8-bit SDR output | Tonemapper conversion round trips band; bright sources are compressed | Output dither; HDR Light Pickup expands sources by the inverse of the game's curve |
| Thin geometry (hair, fur, wires, grass) | Too thin to measure or reconstruct; noisy if treated like solid surfaces | Marked thin at three scales; never a probe position when anything solid is near; takes and casts no contact shadow; its facing check fades out |

---

## 16. Tuning

Tune in this order, each stage against a debug view, because every later stage depends on the earlier ones being right.

1. **Inputs.** Vertical Field of View until a flat wall in Debug View > Normals is one even colour (or Automatic Field of View, checked in Debug View > Field of View Estimate). Sky Rejection Depth in Debug View > Linear Depth until the sky is separate from the far terrain. In HDR, Game Output Signal and HDR Paper White, which every threshold depends on.
2. **Hit detection.** Debug View > GI Only, and Show Single Cascade with Cascade Debug Shows: Hit Coverage for each cascade. Rays that pass through objects need Object Thickness Scale or Object Thickness Cap up; dark halos behind objects need them down, or Max Hit Thickness down. Cascade Probes shows where every probe sits; rings mark probes that found no solid surface in their tile.
3. **Colour.** The tonemapper conversion first (Output equal to Input must give back the same picture), then the pickup thresholds against Debug View > Emitters.
4. **Level.** GI Intensity last among the lighting settings, since every other one shapes the light and this one scales it.
5. **Steadiness.** Frames Accumulated and the guards in motion; GI Denoise against Debug View > GI Before Denoise.
6. **Character.** Multibounce Strength and Bounce Reflectance; Bounce Saturation and the hue filters; the bounce curve.
7. **Sky.** Sky Light Strength and the occlusion contrast against Debug View > Cascade Visibility.
8. **Shadow.** Shadow Amount against Debug View > Shadow. Shadow Contact Range sets the scale of the surroundings the shadow is compared with. Bitmask Radius sets the near search, Shadow Far Range the overhang search. Bitmask Thickness Scale sets how readily light passes behind objects: lower when thin objects cast too much, higher when walls cast too little. Shadow Contact Depth Bias against self-shadowing speckle on flat ground. Shadow Penumbra for how far shadows soften with distance. Shadow Frames Accumulated and Shadow Blur for steadiness.
9. **Expert sections** only when a symptom points there.

| Symptom | Where to look |
|---|---|
| Speckled or striped normals on flat walls | Vertical Field of View; Silhouette Angle; Smoothed Normals |
| Far terrain gets no GI, or the sky edge glows | Sky Rejection Depth |
| Light leaks through thin walls | Merge Visibility Check and its tolerance; Object Thickness Scale up; Depth Separation Limit down |
| Dark halos behind thin objects in the GI | Object Thickness Scale or Cap down; Max Hit Thickness down |
| Wall-sized shadows behind poles | Bitmask Thickness Scale down |
| Corners too dark | Shadow Far Range down or Shadow Amount down; check Shadow Method is the bitmask with the far march |
| No shadow under ledges and roofs | Shadow Far Range up; Bitmask Thickness Scale up; the Hi-Z far steps |
| Shadow trails behind moving objects | Shadow Frames Accumulated down; Motion Mismatch Rejection up |
| GI boils in dark areas | Frames Accumulated up; Denoise Iterations up; Rays Per Cell up |
| Ghosting of light after camera cuts or fast turns | Light Change Guard and Depth Change Guard; Canvas Speed Fade |
| Single-coloured rooms run away in colour | Bounce Reflectance down; the hue filters |
| Fireflies | Pickup Brightness Cap down; HDR Pickup Range down |
| Hard seams between cascades | Cascade Cross-Fade up; Far Cascades: Jitter up |
| Blocky light at silhouettes | GI Upsample: edge-aware modes; Upsample Edge Sharpness |

---

## 17. Debug views

| Debug View | Shows |
|---|---|
| GI Only | The GI by itself, times Debug Gain, before GI Intensity |
| Bounce Only, no sky | The GI without the sky ambient |
| Cascade Visibility | The share of rays that reached nothing in any cascade |
| Cascade Enclosure | One minus the visibility |
| Normals | The full-resolution normals in view space (`n * 0.5 + 0.5`) |
| Hit Radiance Buffer | The light a ray picks up at each surface |
| Linear Depth | The depth the effect reads |
| Object Thickness | Red where the measured thickness is far below the cap (thin) |
| GI Before Denoise | The gathered GI before the temporal accumulation and the filter |
| Shadow | The shadow factor (mid grey = no change, darker = shadowed) |
| Motion Flow | The optical flow (red and green: motion; blue: match error) |
| Emitters | Grey: the light rays pick up; orange: pixels treated as light sources |
| Field of View Estimate | A scale of 30 to 150 degrees with the estimate, the slider and the measurement of the frame |

| Cascade Debug Shows | Shows |
|---|---|
| Radiance | The light one cascade's rays picked up on its own interval, nothing merged in |
| Hit Coverage | The share of that cascade's rays that hit or were blocked |
| Cascade Probes | Every probe of every cascade (or of the selected one) where it sits this frame, one colour per cascade; rings mark probes on thin features (orange) or on the sky or beyond the GI distance (red) |

| Normals / Canvas View | Shows |
|---|---|
| Normals As Used | The normals the effect rebuilt, in view space |
| Off-Screen Canvas | The whole canvas scaled to the screen, the visible screen outlined |
| Off-Screen Light Only | The GI with every on-screen hit treated as a blocker without light, so only light found in the canvas remains |

---

## 18. Setting reference

Every setting of the effect, by section. Settings that measure a size do it in effect texels or as fractions of the screen or of the depth.

### Setup

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Vertical Field of View (`FieldOfView`) | The game's VERTICAL field of view in degrees (convert it if the game only shows a horizontal one). Positions, normals and the paths rays take are rebuilt from depth with it. Check it in Debug View > Normals: a flat wall must be one even colour. Speckled or striped normals mean the value is wrong. Range 30.0 to 150.0. |
| Automatic Field of View (`AutoFOV`) | Measures the field of view from how the picture moves while the camera turns: a turn moves the screen's edges further than its middle, by an amount that depends only on the field of view. It starts from Vertical Field of View and follows zooms and FOV changes while the camera turns. While the camera stands still or only moves sideways, and after a camera cut, it keeps the last value it measured. Moving the Vertical Field of View slider starts it again from the slider. See Debug View > Field of View Estimate. Choices: 0 Off (use the slider); 1 Estimate from camera turns (experimental). |
| Automatic FOV Response (`AutoFOVResponse`) | How quickly the automatic field of view follows a change (a zoom, aiming down sights). Higher = follows within fewer frames of turning, but more of each measurement's noise shows. 0 = it no longer changes once it has settled. Range 0.0 to 1.0. |
| Automatic FOV Strictness (`AutoFOVStrictness`) | Which measurements are used at all: one whose own uncertainty is larger than 50 % of the value (at 0) down to 5 % (at 1) is ignored. Raise it if the estimate jumps while things move on screen; lower it if it never moves. Range 0.0 to 1.0. |
| Sky Rejection Depth (`SkyDepthThreshold`) | Linear depth (0 = camera, 1 = far plane) where the sky starts. Pixels at or beyond it get no GI, give no bounce, and rays pass through them. Check it in Debug View > Linear Depth: the sky must be clearly separate from the terrain. Too low: far terrain is treated as sky and gets no GI. Too high (or the game's depth never reaches 1): the sky edge gets lit. Games spread depth very differently. With a long draw distance (racing, flight) the horizon can sit at 0.99 or more, so set this just above it (Ctrl+click the slider to type a value such as 0.9995). Range 0.5 to 1.0. |

### Brightness

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| GI Intensity (`Intensity`) | Master level of the GI that is added to the image. At 0 nothing is added and the picture is the game's own, so raise it from there; at 0 every GI pass is skipped as well (it costs nothing). Debug View > GI Only shows the light by itself (it ignores this slider and uses Debug Gain), so you can judge the light before you add it. Every other slider shapes the light, this one scales the result: set it last. Range 0.0 to 8.0. |
| Fog Dims GI and Shadow (`FogDimsLighting`) | Add-on only, with fog layers chosen in its UI Exclusion tab (Fog column). The lighting is then taken from the picture before the fog (fog gives no light and no bounce), and the GI and the Shadow are drawn under the fog: where the fog covers the picture they fade by this much times the fog's estimated opacity. The opacity is estimated from how the fog changed the picture; on plain surfaces only a lower bound is known (in the tests it read about half the real opacity there). 1 = fully under the fog as estimated, 0 = on top of it as without fog layers. Nothing changes without fog layers. Range 0.0 to 1.0. |
| Dark Area Boost (`DarkAreaBoost`) | Extra GI on surfaces that are dark compared to the rest of the screen (shadows, interiors). 0 = off. Raising it lifts dark areas; too much turns shadows into flat grey. What counts as dark is set by Dark Area Threshold, which does nothing while this is 0. Range 0.0 to 4.0. |
| Dark Area Threshold (`DarkAreaThreshold`) | What counts as dark for Dark Area Boost, relative to the average brightness of the screen (measured every frame, so it follows day and night without retuning). Lower = only the darkest surfaces get the boost. Higher = more of the screen counts as dark. Does nothing while Dark Area Boost is 0. Range 0.05 to 1.5. |
| Highlight Rolloff (added light only) (`GIHeadroomRolloff`) | Eases the added GI toward white instead of letting it clip in bright areas (the game's own image is never changed). 0 = plain add, 1 = full easing. In HDR the ceiling is HDR Peak Brightness. Raise it if bright walls clip when GI Intensity is high. Too high flattens bright areas. Rolloff Minimum Headroom sets the least room it assumes. Range 0.0 to 1.0. |
| Rolloff Minimum Headroom (`HeadroomFloor`) | The least room Highlight Rolloff assumes above a pixel, so pixels that are already bright still receive a little GI. Raise it if highlights look flat, lower it to protect them more. Does nothing while Highlight Rolloff is 0. Range 0.001 to 0.2. |

### HDR & Color Range

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Game Output Signal (`HDRInputMode`) | How the game's image is encoded. Auto reads it from ReShade. Set it by hand only if Auto is wrong (a washed-out or blown-out picture). In HDR (scRGB or HDR10) the image is decoded to light, the GI is added there and it is encoded again, so highlights keep their range. The Tonemapper Conversion settings and Output Dither are not used in HDR, and Highlight Rolloff works up to HDR Peak Brightness. Choices: 0 Auto (from the game's output format); 1 SDR (sRGB); 2 HDR scRGB (linear, 1.0 = 80 nits); 3 HDR10 (PQ / ST 2084). |
| HDR Paper White (nits) (`HDRPaperWhite`) | HDR only. The brightness of a white UI element in the game's HDR settings, in nits. Every threshold the shader measures (emitters, sky, pickup) treats this as 1.0, so match the game's own paper white or UI brightness setting. A wrong value shifts all of them. Range 80.0 to 500.0. |
| HDR Peak Brightness (nits) (`HDRPeakNits`) | HDR only. The game's peak brightness setting, in nits. Highlight Rolloff lets the added light approach this instead of paper white. Too low clips the added light early. Range 400.0 to 10000.0. |
| HDR Light Pickup (`HDRPickupBoost`) | Lets bright sources (lamps, fire, sunlit spots) bounce more than a white wall. An SDR image squeezes them into the top of the range, so on their own they would give no more light than a wall. 0 = off. Raising it makes bright lights throw richer, more directional light; too much gives fireflies (small flickering bright dots). Mid grey and darker never change. HDR Pickup Range is the ceiling. In SDR the brightening follows the Input Tonemapper (set it to the game's curve, it is used even while Convert Tonemapper is off). In HDR output the real range above paper white is used instead. See Debug View > Emitters. Range 0.0 to 1.0. |
| HDR Pickup Range (`HDRPickupRange`) | The ceiling for HDR Light Pickup: the most a source may be brightened (times this). Higher = stronger lamps and highlights, more firefly risk. Does nothing while HDR Light Pickup is 0. Range 1.0 to 16.0. |

### Tonemapper Conversion

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Convert Tonemapper (`ConvertTonemapper`) | Undoes the Input Tonemapper on the game's image, applies the Output Tonemapper instead, then adds the GI on top. SDR only (ignored in HDR). Off = the GI is added to the untouched image. Turn it on only if you want a different curve. If the picture changes while Output Tonemapper equals Input Tonemapper, the input curve is wrong. While it is off, everything else in this section does nothing, except that the Input Tonemapper still shapes HDR Light Pickup. On / off. |
| Input Tonemapper (the game's) (`GameTonemap`) | The curve the game used to turn its light into the image, undone first. Nothing is detected, pick the one that matches the game: ACES filmic or ACES 2.0 for most modern games, AgX for Witcher 3 Remastered, Uncharted 2 / Hable for many last-generation games, ACES (Hill fit) for engines that use that fit, Uchimura for Gran Turismo Sport. Used by Convert Tonemapper and by HDR Light Pickup. This curve always uses its published settings, only the Output Tonemapper has tunables. ACES 2.0 uses simplified colour handling and the Gran Turismo 7 inverse is approximate for saturated colours. Choices: 0 Reinhard; 1 ACES filmic (modern games); 2 None (plain SDR); 3 ACES 2.0 (modern games); 4 AgX (Witcher 3 Remastered); 5 Gran Turismo 7; 6 Uncharted 2 / Hable filmic; 7 ACES (Hill fit, many games); 8 Uchimura (Gran Turismo Sport). |
| Output Tonemapper (`OutputTonemap`) | The curve applied once the Input Tonemapper is undone. Set it equal to the Input Tonemapper first: the image must come back unchanged (apart from a clipped highlight). Then pick another curve for a different look. Only used while Convert Tonemapper is on. The tunables below this one only act on the curve picked here. Choices: 0 Reinhard; 1 ACES filmic (modern games); 2 None (plain SDR); 3 ACES 2.0 (modern games); 4 AgX (Witcher 3 Remastered); 5 Gran Turismo 7; 6 Uncharted 2 / Hable filmic; 7 ACES (Hill fit, many games); 8 Uchimura (Gran Turismo Sport). |
| Match Mid-Grey (`MatchMidGrey`) | Tonemappers put mid grey at very different brightness. On: the light is scaled so mid grey lands where the Input Tonemapper put it, and only the contrast, highlight roll-off and colour of the new curve change. Off: the curve is applied as it is and the overall brightness shifts with it. Only used while Convert Tonemapper is on. On / off. |
| Keep Clipped Whites (`KeepClippedWhites`) | Pixels that are white in the game's image stay at least that white after the conversion. Some curves (AgX, ACES 2.0) do not reach white from the light level the inverse gives a clipped pixel, which would leave clipped highlights slightly grey. Only used while Convert Tonemapper is on. On / off. |
| Light Rays Pick Up After Conversion (`PickupAfterConversion`) | Rays pick up the image after the tonemapper conversion (on) or the game's original image (off). Does nothing while Convert Tonemapper is off or in HDR. On costs one conversion per effect texel. On / off. |
| Output Dither (levels) (`TMDither`) | Noise of this many 8-bit levels added to the final colour while Convert Tonemapper is on. Undoing and re-applying a curve stretches dark gradients, which shows as banding. Raise it if you see banding in dark gradients, too high shows as fine noise. 0 = off. Range 0.0 to 2.0. |
| Input Exposure (EV) (`InputExposure`) | How many stops brighter than standard the game fed light into its curve. It only moves where mid grey sits on the Input Tonemapper, which shifts where the new curve's highlight roll-off starts relative to mid grey. Only matters with Match Mid-Grey on. 0 = standard, leave it unless mid grey looks wrong. Range -3.0 to 3.0. |
| Output Exposure (EV) (`OutputExposure`) | Stops added to the scene light before the Output Tonemapper, on top of Match Mid-Grey. A taste control for the overall brightness of the converted image. Only used while Convert Tonemapper is on. Range -3.0 to 3.0. |
| Output Contrast (`OutputContrast`) | Contrast around mid grey before the Output Tonemapper: above 1 darks get darker and brights brighter, below 1 the opposite. Mid grey stays where it is. 1 = off. Only used while Convert Tonemapper is on. Range 0.5 to 2.0. |
| Output Saturation (`OutputSaturation`) | Colour saturation after the Output Tonemapper, around each pixel's own luminance. 1 = off, 0 = grey. Only used while Convert Tonemapper is on. Range 0.0 to 2.0. |
| Reinhard: White Point (`ReinhardWhite`) | Only used while the Output Tonemapper is Reinhard. The scene light that maps to white. Lower = highlights clip sooner and look punchier, 100 = plain Reinhard. Range 1.0 to 100.0. |
| Hable: Shoulder Strength (`HableShoulder`) | Only used while the Output Tonemapper is Uncharted 2 / Hable. Higher = a harder, earlier highlight roll-off. Range 0.03 to 0.5. |
| Hable: Toe Strength (`HableToe`) | Only used while the Output Tonemapper is Uncharted 2 / Hable. Higher = darker, more crushed shadows. Range 0.05 to 0.5. |
| Hable: White Point (`HableWhite`) | Only used while the Output Tonemapper is Uncharted 2 / Hable. The scene light that maps to white. Range 3.0 to 20.0. |
| Gran Turismo 7: Shoulder (alpha) (`GT7Shoulder`) | Only used while the Output Tonemapper is Gran Turismo 7. How softly the highlights roll off (higher = a harder shoulder). Range 0.05 to 0.6. |
| Gran Turismo 7: Linear Section (`GT7LinearSection`) | Only used while the Output Tonemapper is Gran Turismo 7. Where the straight part ends and the shoulder starts, as a fraction of the peak. Higher = more of the picture stays linear. Range 0.2 to 0.7. |
| Gran Turismo 7: Toe Strength (`GT7Toe`) | Only used while the Output Tonemapper is Gran Turismo 7. How much the shadows are pushed down (1 = none). Range 0.8 to 2.0. |
| Uchimura: Contrast (`UchContrast`) | Only used while the Output Tonemapper is Uchimura. Slope of the straight part of the curve. Range 0.5 to 2.0. |
| Uchimura: Linear Section Start (`UchLinearStart`) | Only used while the Output Tonemapper is Uchimura. Where the toe ends and the straight part begins. Range 0.05 to 0.5. |
| Uchimura: Linear Section Length (`UchLinearLength`) | Only used while the Output Tonemapper is Uchimura. How long the straight part is before the shoulder. Range 0.1 to 0.8. |
| Uchimura: Toe (black tightness) (`UchToe`) | Only used while the Output Tonemapper is Uchimura. Higher = darker, tighter shadows. Range 1.0 to 2.0. |
| AgX: Look (`AgXLook`) | Only used while the Output Tonemapper is AgX. Base is the plain curve, Punchy adds contrast and saturation, Golden adds a warm tint. Choices: 0 Base; 1 Punchy; 2 Golden. |

### Multibounce

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Multibounce (`Multibounce`) | Rays also pick up the GI that last frame put on the surface they hit, in that surface's colour, so light bounces more than once and fills rooms, corridors and caves. It settles within a few frames. Off = a single bounce. Look at it in Debug View > Bounce Only, no sky. The other settings in this section do nothing while it is off. On / off. |
| Multibounce Strength (`MultibounceAmount`) | How much of last frame's GI a hit surface passes on (times its reflectance). 0 = no multibounce. 1 = physical for the GI you see (it includes GI Intensity, so raising the intensity raises the bounce too). Above 1 rooms and caves glow. It always settles: the loop is held below 0.9 per bounce. It is scaled down by Relit Pickup Bias, because the relit pickup already passes bounce on. Range 0.0 to 2.0. |
| Multibounce From Cascade (`MultibounceFromCascade`) | The first cascade whose rays pick up multibounce (1 = all of them). Indoors most bounce light comes from near surfaces, so 1 is what makes it visible in rooms. Higher values keep multibounce to long-range light only. |
| Bounce Reflectance (estimate) (`MultibounceAlbedo`) | How much light an average surface reflects. It is combined with each surface's own colour, after the colour of the light on it is divided out, so a white wall under red light bounces red light, not ever redder light. Higher = more bounce, lower = it settles sooner and rooms fill less. Range 0.1 to 0.9. |
| Multibounce Spread (`MultibounceSpread`) | How wide the bounce is read around a hit. It follows the width of the ray that found the hit (near hits tight, far hits broad). 1 = matched to the ray, lower = sharper, higher = broader and slower to build up. Range 0.25 to 4.0. |
| Multibounce Surface Match (`MultibounceSurfaceMatch`) | Weights the bounce read by depth and normal agreement with the hit surface, so the wall of a corner is lit by bounce and not by blur. 0 = plain read. Only used with CRCGI_SECONDARY_DIVISOR 0. With the map version (any other value) the bounce is weighted by depth only and this does nothing. Range 0.0 to 1.0. |

### Bounce Shaping

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Bounce Contrast Curve (`BounceContrast`) | Evens out or widens the gap between weak and strong bounce, around Bounce Curve Pivot. 1 = off. Below 1 weak bounce is lifted and strong bounce reduced (rooms look more even). Above 1 weak gets weaker and strong stronger. The overall average stays about the same. Range 0.6 to 2.0. |
| Bounce Curve Pivot (`BouncePivot`) | The bounce level the contrast curve leaves unchanged. Bounce brighter than this counts as strong, dimmer as weak. Set it near your typical bounce level (Debug View > Bounce Only, no sky). Does nothing while Bounce Contrast Curve is 1. Range 0.005 to 0.3. |
| Bounce Curve Max Gain (`BounceMaxGain`) | The most the contrast curve may multiply any bounce by. Caps the lift of very weak bounce, which would otherwise amplify noise. Only matters while Bounce Contrast Curve is below 1. Range 1.0 to 16.0. |

### Colors & Temperature

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Bounce Saturation (`SaturationBoost`) | Colour saturation of the bounce light before it is added. 0 = as picked up. Raising it makes coloured surfaces tint their surroundings more (colour bleeding). It shapes only what is shown, never the light that bounces again, so it cannot build up from frame to frame. The top of the range is very strong, go in small steps. Range 0.0 to 2.4. |
| Blue Light Filter (`BlueFilter`) | Desaturates bounce light whose hue is near Blue Filter Hue (toward grey). 0 = off, 1 = removes the colour completely inside the hue band. Use it to stop sky-blue or cold surfaces from tinting everything blue. Range 0.0 to 1.0. |
| Blue Filter Hue (`BlueFilterHue`) | The hue the blue filter targets, on the 0-1 colour wheel (0 red, 0.17 yellow, 0.33 green, 0.5 cyan, 0.67 blue, 0.83 magenta). Does nothing while Blue Light Filter is 0. Range 0.0 to 1.0. |
| Blue Filter Hue Width (`BlueFilterWidth`) | How far around its hue the blue filter reaches (0-0.5). It fades out smoothly toward the edge. Does nothing while Blue Light Filter is 0. Range 0.02 to 0.5. |
| Red Light Filter (`RedFilter`) | Desaturates bounce light whose hue is near Red Filter Hue. 0 = off, 1 = full. Use it to calm warm tints from lamps, sand or sunsets. Range 0.0 to 1.0. |
| Red Filter Hue (`RedFilterHue`) | The hue the red filter targets (0 red, 0.08 orange, 0.17 yellow). Does nothing while Red Light Filter is 0. Range 0.0 to 1.0. |
| Red Filter Hue Width (`RedFilterWidth`) | How far around its hue the red filter reaches (0-0.5). Does nothing while Red Light Filter is 0. Range 0.02 to 0.5. |
| Green Light Filter (`GreenFilter`) | Desaturates bounce light whose hue is near Green Filter Hue. 0 = off, 1 = full. Use it to reduce green spill from grass and foliage. Range 0.0 to 1.0. |
| Green Filter Hue (`GreenFilterHue`) | The hue the green filter targets (0.17 yellow, 0.25 yellow-green, 0.33 green, 0.5 cyan). Does nothing while Green Light Filter is 0. Range 0.0 to 1.0. |
| Green Filter Hue Width (`GreenFilterWidth`) | How far around its hue the green filter reaches (0-0.5). It fades out smoothly toward the edge. Does nothing while Green Light Filter is 0. Range 0.02 to 0.5. |
| GI Color Temperature (`GITemperature`) | Shifts the GI warm (above 0) or cool (below 0). 0 = off; +1 / -1 move red and blue by 15 % in opposite directions. Range -1.0 to 1.0. |
| Surface Albedo Response (`AlbedoResponse`) | Makes the GI follow the surface's own colour. 0 = the GI is added as plain light. Higher = darker parts of a surface (mortar, dirt, seams) receive less GI and coloured surfaces take coloured light. The albedo is estimated from the image (colour relative to the surrounding surface). Range 0.0 to 1.0. |

### Sky

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Sky Light (`ProcessSkyColor`) | Adds a tintable sky ambient to the GI, gated by the cascades' own visibility: probe directions that escape upward carry sky light, blocked ones do not. Open areas get sky light, crevices do not, and nothing gets darker. Needs Sky Light Strength above 0. Look at Debug View > Cascade Visibility. On / off. |
| Sky Color Source (`SkyColorSource`) | Where the sky tint comes from. Scene Sky: the average hue of the sky pixels found at 6 points near the top of the screen. Custom Color: Custom Sky Color. Blend: a mix set by Blend: Custom Amount. With no sky on screen the custom colour is used. Choices: 0 Scene Sky (sampled); 1 Custom Color; 2 Blend Scene Sky + Custom. |
| Custom Sky Color (`SkyCustomColor`) | Custom sky colour. Only its hue and saturation matter, the brightness of the sky light is set by Sky Light Strength. Used by the Custom and Blend sources. |
| Blend: Custom Amount (`SkyBlend`) | Only used by 'Blend Scene Sky + Custom'. 0 = the sampled scene sky, 1 = the custom colour. Range 0.0 to 1.0. |
| Sky Tint Saturation (`SkySaturation`) | Saturation of the sky tint. 0 = plain white sky light whatever the source, 1 = the sampled or custom colour as it is, above 1 = exaggerated. Range 0.0 to 2.0. |
| Sky Light Strength (`SkyColorInfluence`) | Brightness of the sky ambient added to the GI. 0 = off. Small values are enough because it is added on top of the bounce; too much flattens the image with a uniform glow. Range 0.0 to 1.0. |
| Sky Occlusion Contrast (`SkyOcclusionContrast`) | How hard the cascades' sky visibility cuts the sky light. 0 = ignores visibility (a flat ambient everywhere). Higher = sky light drops off faster as an area becomes enclosed. It only removes sky light, it never darkens the image. Look at Debug View > Cascade Enclosure. Range 0.0 to 4.0. |
| Sky Fully-Open Threshold (`SkyVisibilityNorm`) | Sky visibility at or above this counts as fully open. Lower = more areas count as fully open, higher = only very open areas get the full sky light. 0 = any visibility counts as fully open. Range 0.0 to 1.0. |
| Sky Direction Start (`SkyDirLow`) | Where a probe direction starts counting as sky-facing, by its upward component (-1 straight down, 0 horizon, 1 straight up). Directions below this carry no sky light. Range -1.0 to 1.0. |
| Sky Direction Full (`SkyDirHigh`) | The upward component at which a direction counts fully as sky-facing. The weight rises smoothly between Sky Direction Start and this value. Range -1.0 to 1.0. |
| Sky Screen-Edge Fade (`SkyEdgeFade`) | Fades the sky light out within this fraction of the screen border, to hide that visibility is unknown past the edge. 0 = no fade. Range 0.0 to 0.3. |
| Directional Sky Map (`SkyMapOn`) | Builds a small map of the sky's colour across the screen, so the sky light carries the sky's gradient (a sunset side, a blue zenith) instead of one average tint. It uses Sky Color Source and Sky Tint Saturation like the plain tint. Off = one average tint. On / off. |
| Sky Map Brightness Variation (`SkyMapBrightness`) | How much of the sky's brightness gradient (not only its colour) reaches the GI. 0 = colour only, 1 = brighter parts of the sky give proportionally more light. The average stays at Sky Light Strength either way. Only used with Directional Sky Map on. Range 0.0 to 1.0. |

### Off-Screen Canvas & Edges

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Screen Edge Extension (`ScreenEdgeExtend`) | Rays that leave the screen beyond the canvas (or with the canvas off) pick up light times this from just outside the screen where they left it: the remembered canvas texel next to the border when there is one, otherwise the border pixel. Either way with its bounce (Multibounce), as an on-screen hit (cascades 1-3 only). Keeps light from vanishing at the borders but cannot invent what was never seen. 0 = off. Range 0.0 to 1.0. |
| Off-Screen Canvas (`OffscreenCanvas`) | Remembers the light (with its bounce) and depth of what left the screen in a border around it (CRCGI_CANVAS_MARGIN percent per side). Rays that leave the screen march on through it and pick up light from it. Fading memory: moved with the motion at the screen's border; the trust fades by Canvas Memory every frame. Permanent memory: moved the same way; nothing fades with time. What left the screen is kept until the screen shows that place again and refreshes it (anything that changed off screen stays as it was last seen). Permanent, world-space: every remembered point is moved by the camera's own measured motion (its turn, roll, movement and zoom, fitted to the whole screen each frame) at its remembered distance, so near and far things off screen move apart the way they do in the world. Nothing fades with time or speed; a point is only forgotten when it would come from outside the canvas. Where the motion fit is uncertain (very little texture on screen) it moves the memory like Permanent memory for that frame. Every mode empties the memory on a camera cut. Fading and Permanent memory also fade with camera speed (Canvas Speed Fade). See Normals / Canvas View > Off-Screen Light Only for what it adds. Choices: 0 Off; 1 Fading memory; 2 Permanent memory; 3 Permanent, world-space (experimental). |
| Canvas Light Strength (`CanvasStrength`) | How much a ray takes from the off-screen canvas compared with an on-screen hit (also scaled by how much that canvas texel is still trusted, see Canvas Memory). 0 = canvas light ignored, 1 = like an on-screen hit. Range 0.0 to 1.0. |
| Canvas Memory (per frame) (`CanvasPersistence`) | How long light that left the screen is remembered. Each frame the trust in it is multiplied by this (the light keeps its full colour and brightness). 0.985 = half trust after about 0.8 s at 60 fps, 0.995 = about 2.3 s. Lower = safer when the off-screen scene changes, higher = light stays longer. Fading memory only: the permanent modes keep the trust a texel was stored with. Range 0.8 to 0.998. |
| Canvas Speed Fade (`CanvasSpeedFade`) | Forgets the canvas faster while the camera moves fast (racing games, fast traversal), where what was remembered no longer lines up with the world. Above a camera speed of about 1.5 % of the screen height per frame (a turn of about 45 degrees per second at 60 fps) the trust shrinks every frame, exponentially: the faster the camera, the faster it goes. 0 = off, 0.5 = a 90 degree per second turn halves the trust in about 0.3 s, 1 = twice as fast. Fading and Permanent memory only: the world-space mode moves the memory with the camera's measured motion instead. Range 0.0 to 1.0. |
| Canvas Shadow Memory (`CanvasShadow`) | How much of the contact shadow of what left the screen is stored in the canvas next to its light. A surface that was enclosed (a doorway, the gap under a car, a corridor) keeps its darkness off screen: rays that pass at it or behind it count as blocked by this share of its shadow, so the GI near the screen border does not brighten when the occluders around it leave the screen. The darkness fades with the trust in the canvas. 0 = only the light is remembered. Needs Shadow Amount above 0 (the contact march is its source). Range 0.0 to 1.0. |

### Range & Falloff

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Max GI Distance (linear depth) (`GIDistanceCutoff`) | Linear depth where the GI has fully faded out, pixels farther than this get none (look at Debug View > Linear Depth to see where your scene falls). Games spread depth differently, so the useful value changes per game. Values above 1 never cut anything. Lower it to save GI on far scenery. GI Distance Fade Width sets how gradual the fade is. Fade With Receiver Distance also weakens GI with depth, use that one for a gentle falloff and this one as a hard limit. Range 0.05 to 1.5. |
| GI Distance Fade Width (`GIDistanceFadeWidth`) | Width of the fade before Max GI Distance, as a fraction of it. 0 = hard cut, 0.5 = fades over the last half. Wider = more gradual loss of GI with distance. Range 0.0 to 0.5. |
| Max Shadow Distance (linear depth) (`ShadowDistanceCutoff`) | Linear depth where the Shadow has fully faded out, the same way Max GI Distance fades the GI but set on its own. Pixels farther than this get no shadow, and the contact march skips them (it costs nothing there). Lower it so shadows blend into the distance instead of darkening fog and haze. Values above 1 never cut anything. Look at Debug View > Linear Depth to see where your scene falls. Shadow Distance Fade Width sets how gradual the fade is. Range 0.05 to 1.5. |
| Shadow Distance Fade Width (`ShadowDistanceFadeWidth`) | Width of the fade before Max Shadow Distance, as a fraction of it. 0 = hard cut, 0.5 = fades over the last half. Wider = the shadows thin out more gradually with distance. Range 0.0 to 0.5. |
| Fade With Receiver Distance (`ProximityCameraDistanceInfluence`) | Weakens the GI of surfaces far from the camera, smoothly with depth. 0 = the same strength at every distance, 1 = nothing left at the far plane. It overlaps with Max GI Distance (both fade the GI with depth): use this for a gentle falloff and Max GI Distance as a hard limit. Range 0.0 to 1.0. |
| Hit Distance Falloff (`HitDistanceFalloff`) | Weakens light that a ray picks up far away, measured against the farthest cascade's reach, so it looks the same at every resolution. 0 = off, which is the physical result because radiance cascades already fade light with distance. About 0.3 is gentle, 1 is strong. Fade With Receiver Distance looks at how far the receiving surface is from the camera, this one at how far the light travelled. Range 0.0 to 1.0. |

### Shadow

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Shadow Amount (`ShadowAmount`) | How much darker places that are more enclosed than their surroundings get (crevices, joints, corners, the foot of an object). Higher = darker; above 1 the darkening keeps deepening (2 = twice the contrast of 1). 0 = off and every shadow pass is skipped (it costs nothing). Below 0 the opposite: those places get more bounce light, as if the walls around them filled them with light (-1 strongest). Look at Debug View > Shadow. Range -1.0 to 2.0. |
| Shadow Contact Range (texels) (`ContactRangeTexels`) | The size of the area every Shadow Method compares a place with (only places more enclosed than it darken), and how far the contact march's near segment looks, in effect texels (so a preset looks the same at every screen resolution). Small = tight joints and cracks only. Larger = shadows at the foot of objects. Cost does not depend on it. Does nothing while Shadow Amount is 0. Range 0.5 to 6.0. |
| Shadow Far Range (texels) (`ContactFarTexels`) | Contact march and Bitmask + far march only. How much further than Shadow Contact Range (with the bitmask, Bitmask Radius) the march keeps looking, in effect texels: the shadows at the foot of objects and under overhangs, beyond the fine contact lines. Its steps grow with distance and test against each surface's measured thickness, so a ray passing behind an object is not shadowed by it; what it finds counts less the farther away it is (a third at the end of the range, for a soft outer edge). 0 = the contact range only. Costs up to six more depth reads per ray. Range 0.0 to 32.0. |
| Shadow Contact Depth Bias (texels) (`ContactBiasTexels`) | How far behind the depth buffer a contact ray must be to count as blocked. Too low: flat surfaces shadow themselves (speckle, stripes on slopes). Too high: shallow crevices vanish. Raise it if flat walls look dirty in Debug View > Shadow. Does nothing while Shadow Amount is 0. Range 0.0 to 1.5. |
| Shadow Method (`ShadowMethod`) | How the Shadow finds what encloses each place. Contact march: 8 rays, each marched over Shadow Contact Range and then over Shadow Far Range. Visibility bitmask (in the manner of VBAO): a few slices through the pixel, each read both ways over Bitmask Radius; every depth sample covers the angles from its front to its back (its measured thickness, so light passes behind thin objects), kept as bits of a 32-sector mask per slice. Fewer reads than the march and an even, low noise that the history smooths quickly. Bitmask + far march: the bitmask replaces the march's contact segment; the 8 rays only march the far segment. Bitmask only: no march at all, about half the cost of the march and steadier from frame to frame; no far shadows beyond Bitmask Radius. Bitmask + far march: the bitmask's contact and the far march's overhangs, each direction counted once (the far march only looks past what the bitmask found open). Choices: 0 Contact march (8 rays); 1 Visibility bitmask + far march; 2 Visibility bitmask only. |
| Bitmask Slices (`BitmaskSlices`) | Visibility bitmask only. Slices through each pixel per frame (each read in both directions). They turn a little every frame and from pixel to pixel, so the history fills the circle in. More = less noise per frame, cost grows with it. Range 1 to 4. |
| Bitmask Steps (`BitmaskSteps`) | Visibility bitmask only. Depth samples per direction of a slice (twice this per slice). More = small occluders are missed less often, cost grows with it. Range 2 to 16. |
| Bitmask Radius (texels) (`BitmaskRadiusTexels`) | Visibility bitmask only. How far the slices reach, in effect texels (the same at every screen resolution). With Bitmask + far march the far segment starts here. Range 0.5 to 16.0. |
| Bitmask Step Spacing (`BitmaskStepPower`) | Visibility bitmask only. 1 = samples evenly spaced over Bitmask Radius; higher = packed near the pixel and spread out further away (finer contact, coarser reach). Range 1.0 to 3.0. |
| Bitmask Thickness Scale (`BitmaskThickness`) | Visibility bitmask only. Scales the thickness measured behind each surface (the same measurement the GI's rays and the far march use). 1 = as measured. Lower = light passes behind objects more readily; higher = objects block as if deeper. Range 0.0 to 4.0. |
| Shadow Penumbra (`ShadowPenumbra`) | Softens a shadow by the distance to what casts it, as the multibounce reads light over the penumbra of the ray that found it: an occluder d pixels away shades a band about d x 1.25 x this wide, so the dark base where objects touch stays sharp and shadows cast from further away widen and lighten. The Shadow's blur reaches that far (up to 4 times its own reach, on the same surface only). 0 = off. Works with every Shadow Method. Range 0.0 to 2.0. |

### Temporal Accumulation

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Temporal Accumulation (`TemporalOn`) | Blends the GI (lighting only, never the game image) with previous frames, moved with the motion and rejected where depth or light disagree. It runs on the raw light BEFORE the denoise. Off = every frame stands alone and the GI is noisy. The cascades from Far Cascades: Accumulate From Cascade onwards also keep their own longer history. The other settings in this section do nothing while it is off. On / off. |
| Frames Accumulated (`TemporalFrames`) | About how many frames the GI history represents. 1 = no accumulation. Higher = steadier light but longer trails when the light changes. Far cascades accumulate more on top of this (see Far Cascades: Accumulation Growth), up to 64 frames. Range 1.0 to 64.0. |
| Light Change Guard (`TemporalLightGuard`) | Drops the history where the light really changed. Differences inside the pixel's own noise are ignored first, so noise never counts as a change. A relative brightness difference of this value beyond the noise gives no blend at all, half of it gives half. Lower = stricter (less ghosting, less smoothing). Range 0.05 to 1.0. |
| Depth Change Guard (`TemporalDepthGuard`) | Drops the history where the surface moved: a relative depth difference of this value gives no blend. Stops light trailing behind moving objects and in newly revealed areas. Lower = stricter. Range 0.005 to 1.0. |
| Motion Mismatch Rejection (`MotionRejection`) | How much the history is distrusted where the estimated motion could not find a good match (fast motion, moving objects). There the history is held close to the current frame's brightness (within its own noise) and its weight lowered, at most to half, so the accumulation keeps running while anything moves. Higher = shorter trails, 0 = trust the motion everywhere. Range 0.0 to 200.0. |
| Ray Jitter Accumulation (`TemporalJitter`) | Rotates every ray's start position and direction a little each frame (a 16-frame cycle) and lets the history average them, so thin or sparse geometry converges instead of sliding through a fixed pattern. The amount fades with each pixel's history confidence: new or rejected pixels use nearly fixed rays (no grain), settled pixels get the full jitter. 0 = fixed pattern. Only works with Temporal Accumulation on. Range 0.0 to 1.0. |
| Far Cascades: Accumulate From Cascade (`FarAccumStart`) | Cascades from this one onwards (1 = nearest) keep their own history, are jittered every frame, and accumulate more the farther they are. Far cascades have few, long rays, so their noise is large and static and cannot be filtered spatially, accumulating jittered samples averages it out. Lower = steadier near-mid range, slower to react. |
| Far Cascades: Accumulation Growth (`FarAccumGrowth`) | Each cascade from Far Cascades: Accumulate From Cascade onwards accumulates Frames Accumulated times this, once more for every step past the start cascade, capped at 64 frames. 1 = the same as the rest of the GI. Higher = steadier far light that reacts more slowly to lighting changes. Range 1.0 to 3.0. |
| Far Cascades: Jitter (`FarJitter`) | Moves the far cascades' probes within their tile, and their rays within their direction cell, a little every frame, so the accumulated history covers the whole tile instead of one fixed point. This is what removes the static noise of the far cascades. The amount fades with each probe's history confidence, like Ray Jitter Accumulation. 0 = fixed pattern (the static noise stays). Range 0.0 to 1.0. |

### GI Denoise

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Denoise Iterations (`DenoiseIterations`) | Edge-aware a-trous passes (5 x 5 taps each) on the accumulated light at the effect's resolution, before the upsample. 0 = off (only the temporal accumulation; the other denoise settings then do nothing, Debug View > GI Before Denoise shows the light without it). The tap spacing doubles every pass (1, 2, 4, 8, 16 x Denoise Tap Spacing), so each extra pass roughly doubles the reach: 2 = about 6 texels, 4 = 30, 5 = 62 effect texels each side (at Denoise Tap Spacing 1). Passes never blur across depth edges or surface corners. Settled, clean pixels stay sharp on their own; noisy and young ones are blurred widely. 5 = very smooth, RTGI-like. 2-3 = sharper and cheaper. Shadows have their own filter (Shadow Denoise). Range 0 to 5. |
| Denoise Blur Strength (`DenoiseBlurStrength`) | How much brightness difference the filter averages across (the luminance edge stop). Low = it keeps every light/dark boundary, including the noise itself (grainier). High = it blurs light patterns together as long as depth and normal agree (very smooth, softer light detail). Depth and normal edges are never crossed at any value. Range 0.5 to 8.0. |
| Denoise Tap Spacing (texels) (`DenoiseStep`) | Scales the tap spacing of every denoise pass (1 = contiguous taps in the first pass, doubling per pass). Above 1 the reach grows without extra passes, but faint grid patterns can appear. Below 1 the filter is finer and softer. Range 0.5 to 2.0. |
| Variance Guided Denoise (`DenoiseVarianceGuide`) | Lets the measured noise of each pixel (from its accumulated history, or its neighbourhood while it is new) steer the filter: noisy pixels blur widely, clean ones stay sharp, so real lighting edges (a shadow boundary, a bright patch) survive. 0 = only depth and normal guide the filter (smoothest, softens light detail). Range 0.0 to 1.0. |
| Denoise Distance Shrink (`DenoiseDepthScale`) | Makes the blur smaller on distant surfaces (fewer pixels cover them, so a smaller kernel is enough). 0 = no shrink. Too high under-filters the distance. Range 0.0 to 20.0. |
| Denoise Edge Test (`DenoiseDepthMode`) | How a tap is judged to be on the same surface as the pixel. Surface plane: distance from the pixel's tangent plane (grazing floors stay smooth, objects in front or behind are rejected). Relative depth: depth difference relative to distance. Absolute depth: plain depth difference (strict near, loose far). Choices: 0 Surface plane; 1 Relative depth; 2 Absolute depth. |
| Denoise Edge Sharpness (`DenoiseDepthSharpness`) | Strength of the edge test chosen in Denoise Edge Test. Higher = stricter (stops at smaller depth steps, more residual noise near edges). Lower = more blur across edges. Range 0.1 to 8.0. |
| Denoise Normal Power (`DenoiseNormalPower`) | Taps count by their normal agreement raised to this. Higher = the blur stops at creases and corners. Lower = it blurs across them. Range 0.5 to 16.0. |

### GI Upsample

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| GI Upsample (`UpsampleMode`) | How the denoised GI reaches full resolution. Edge-aware: each pixel only takes light from effect texels on its own surface, and a thin feature that matches none takes the closest in depth instead of a blend of other surfaces. Surface plane judges by distance from the pixel's tangent plane, relative depth by the depth gap. Bilinear: plain filtering (cheapest, halos at depth edges). Choices: 0 Edge-aware, surface plane; 1 Edge-aware, relative depth; 2 Bilinear. |
| Upsample Edge Sharpness (`UpsampleDepthSharpness`) | How strictly the edge-aware upsample sticks to the pixel's own surface. Higher = crisper edges, but thin features may pick a single tap. Lower = softer, more halo risk. Does nothing with Bilinear. Range 0.1 to 8.0. |
| Upsample Normal Power (`UpsampleNormalPower`) | Upsample taps count by their normal agreement raised to this. Higher = sharper at creases. Does nothing with Bilinear. Range 0.5 to 16.0. |

### Shadow Denoise

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Shadow Frames Accumulated (`ShadowTemporalFrames`) | About how many frames the Shadow's history represents, separate from the GI's Frames Accumulated. 1 = no history. Higher = steadier shadows, but longer trails behind moving objects. The history is held inside the range of this frame's neighbours on the same surface, so it never drifts far. Needs Temporal Accumulation. Range 1.0 to 64.0. |
| Shadow Blur (`ShadowBlur`) | Smooths the Shadow on its own surface (it never crosses a depth edge), separate from the GI denoise. 0 = no smoothing, 1 = the full blur, above 1 the blur also reaches further (twice as far at 2). Range 0.0 to 2.0. |
| Shadow Variance Guide (`ShadowVarianceGuide`) | Keeps the dark base of a shadow (where an object meets a surface) crisp instead of blurring it out. Where the middle of the blur is darker than the blur's average by more than its spread, it is kept as it is. Strongest at the camera and fading out by Shadow Detail Distance, so far shadows and the soft reach of every shadow are simply blurred. 0 = blur everything alike (the steadiest). Higher = crisper near bases; above 0.5 a thin base starts to break into dashes along the effect's texel grid and more of its grain shows. Full filter (CRCGI_SHADOW_DENOISER 2): blurs less where a spot differs from the blur's mean, darker or brighter, at every distance; there 0 is the steadiest by far. Range 0.0 to 2.0. |
| Shadow Detail Distance (linear depth) (`ShadowDetailDistance`) | Simple filter only. Up to which distance Shadow Variance Guide keeps shadow bases crisp, in the units of Max Shadow Distance (linear depth). The guard is strongest at the camera and gone at this distance; beyond it shadows are only blurred. Lower = only the nearest shadows keep crisp bases. Higher = farther shadows keep them too (more of their grain shows). Range 0.001 to 0.5. |
| Shadow Depth Sharpness (`ShadowDepthSharpness`) | How strictly the Shadow blur stays on the texel's own surface. Higher = it stops at smaller depth steps (less smoothing across bumps and creases). Lower = more smoothing across them. Range 0.25 to 4.0. |

### Edge Anti-Aliasing

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Silhouette Anti-Aliasing (SMAA) (`EdgeAA`) | Smooths the stair-steps along silhouettes after the GI and the Shadow are composited: the GI is traced at a lower resolution and upsampled per pixel, so its edge follows the depth buffer's pixel staircase. Edges are found from depth (by the full-resolution geometry pass), so textures, text and the UI are never blurred, only where one object stands in front of another. Look at a silhouette against a lit wall to compare. CRCGI_EDGE_AA 0 removes its passes. On / off. |
| Silhouette AA Quality (`EdgeAAQuality`) | 1 = quality, 0 = performance. Sets how far along an edge it searches (4 to 24 pixels each way: longer, shallower staircases get a smooth gradient) and how small a depth step counts as a silhouette (3 % down to 1 % of the depth). Only edge pixels pay for the search. Range 0.0 to 1.0. |

### Light Pickup

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Pre-Filter Gamma (`PreFilterGamma`) | Gamma on the picked-up light. Above 1 favours the brighter parts of the image, below 1 evens lit and dim surfaces out. It also changes which surfaces reach the Emitter Threshold. Range 0.6 to 1.6. |
| Pickup Blur (texels) (`PickupBlurTexels`) | The image rays pick light from is softened once per frame over this radius, in effect texels. Larger = steadier bounce and less sparkle from small bright details. Smaller = sharper but noisier. 0 = off. Range 0.0 to 3.0. |
| Surface Bounce Threshold (`SurfaceBounceThreshold`) | The surface brightness at which a surface counts for half as a source of bounce light. Dimmer surfaces count less and brighter ones more, smoothly, with no cutoff. Raise it to keep shadowed and dark surfaces from lighting their surroundings. Debug View > Emitters shows what is sampled (grey = ordinary surfaces, black = nothing sampled). Range 0.0 to 0.3. |
| Emitter Threshold (`EmitterThreshold`) | Brightness above which a surface counts as a light source (an emitter) and gets Emitter Boost. Look at Debug View > Emitters: orange pixels are what the shader treats as emitters. Raise the threshold until only real lamps, fire and sunlit spots are orange, lower it if lamps are not. Range 0.1 to 1.0. |
| Emitter Sensitivity (transition sharpness) (`EmitterSensitivity`) | How abrupt the step from ordinary surface to emitter is around Emitter Threshold. Higher = a sharp edge, lower = a gradual one (the transition is Emitter Threshold divided by this wide). It shows as the softness of the orange in Debug View > Emitters. With Emitter Boost at 1 it only decides which surfaces keep their image colour for Relit Pickup Bias. Range 0.1 to 3.0. |
| Emitter Boost (`EmitterBoost`) | Multiplier on the light of emitters. 1 = lamps bounce like any lit wall. Higher = lamps and bright spots throw more light (and fireflies if too high). It multiplies on top of Pickup Brightness Cap, so a low cap does not limit it. See also HDR Light Pickup. Range 1.0 to 30.0. |
| Pickup Brightness Cap (fireflies) (`MaxSampleLuminance`) | The most light one surface may hand to a ray, before Emitter Boost and HDR Light Pickup multiply it. Low = lamps and lit walls bounce about equally and there are no fireflies. Higher = brighter surfaces throw proportionally more light, and small bright lights give fireflies. In Debug View > Hit Radiance Buffer every surface that reaches this cap looks equally bright. Range 0.05 to 4.0. |
| Dark Surfaces Block Rays (`DarkSurfacesBlock`) | Makes dark surfaces shadow casters: the darker a surface, the thicker its hit band, so rays that pass behind a dark object (armour, rock faces, shadowed bark) are blocked by it instead of picking up the bright light behind it. Dark objects then darken their surroundings. 0 = off, higher = stronger. What counts as dark is set by Surface Bounce Threshold. The thicker band is still limited by Max Hit Thickness. Range 0.0 to 3.0. |
| Relit Pickup Bias (geometry + lights + bounce) (`RelitBias`) | The game's image is lit by the game (its baked ambient, shadow maps and light probes). At 0 a ray that hits a surface picks up exactly that. Raising it lights the surface again from what this effect knows: its reflectance (its colour with the large-scale lighting taken out) times the light that last frame's GI says reaches that spot. A surface the game left flat-lit but that is walled in now bounces what reaches it, and a surface the game lit from a probe that is not there stops glowing. Light sources and bright, directly lit surfaces keep their image colour (see Relit Highlight Keep). 0 = image only, 1 = fully relit. It reduces Multibounce Strength by the same share, because the relit pickup already passes bounce on. Range 0.0 to 1.0. |
| Relit Reflectance (`RelitReflectance`) | How much of the light that reaches a relit surface it hands on. Each bounce is this much weaker than the last, so lower values settle faster and keep rooms from filling with light, and higher values carry bounce farther. Does nothing while Relit Pickup Bias is 0. Range 0.1 to 1.0. |
| Relit Albedo Detail (`RelitDetail`) | How much of a pixel's reflectance detail is kept (its brightness relative to the average around it, which divides out slow baked lighting). 0 = every surface reflects the same, only its hue is kept. 1 = full detail (the edge of a baked shadow may read as dark texture). Does nothing while Relit Pickup Bias is 0. Range 0.0 to 1.0. |
| Relit Detail Radius (cascade texels) (`RelitDetailRadius`) | How far around a pixel the baked lighting is assumed to be constant, in effect texels. Larger = broader shadows and light pools are removed from the reflectance, fine texture blurs into them. Does nothing while Relit Pickup Bias is 0. Range 1.0 to 12.0. |
| Relit Highlight Keep (`RelitKeepBright`) | Bright surfaces are mostly directly lit (sun, lamps), and direct light is in the image but not in the GI, so they keep their image colour instead of being relit. 1 = surfaces above about 0.25-0.7 of display brightness are never relit. 0 = only emitters are kept. Does nothing while Relit Pickup Bias is 0. Range 0.0 to 1.0. |

### Radiance Cascades

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Rays Per Cell (quality) (`RaysPerCell`) | Each probe direction traces this many stratified sub-rays and averages them. More = smoother, steadier cascades (the temporal history smooths further). Cost grows linearly. Range 1 to 4. |
| Ray Steps: Cascades 1-2 (near) (`StepsNear`) | Samples per ray in cascades 1 and 2 (the short ones). Each ray only covers its own short interval, so a few are enough. Raise it if thin geometry close to surfaces is missed. Cost grows linearly. Range 3 to 12. |
| Ray Steps: Cascades 3+ (far) (`StepsFar`) | Samples per ray in cascades 3 and up (the long ones). Long intervals need more steps to not skip thin geometry. Cost grows linearly. Range 3 to 12. |
| Cascade Reach (screen diagonals) (`CascadeReach`) | How far the farthest cascade reaches, as a fraction of the screen diagonal (so it is resolution independent). The cascades from Reach Applies From Cascade onwards are spread evenly between the end of the cascade before them and this distance, the earlier cascades keep their natural layout. Lower = the far cascades look at nearer geometry with finer steps (steadier). Higher = light from farther across the screen. Look at Show Single Cascade. Range 0.1 to 1.5. |
| Reach Applies From Cascade (`ReachStartCascade`) | The first cascade (1 = nearest) that Cascade Reach stretches. Cascades before it keep the natural layout where each interval is 4 times the last. Lower = more cascades share the reach (each shorter and denser). Higher = only the last ones are stretched. |
| Cascade Cross-Fade (`CascadeOverlap`) | Each cascade's rays continue this fraction into the next cascade's interval and fade out there while the next one fades in. Removes rings at fixed distances from edges. Costs that fraction of extra steps. 0 = off. Range 0.0 to 0.5. |
| Adaptive Ray Count (`AdaptiveRays`) | Uses the temporal history to decide how many rays a probe needs. Where the surface was hidden last frame (its depth or normal does not match, or it has no history yet) the probe traces 4 rays per cell, so newly revealed areas clean up faster. 'Save' also traces one ray fewer where the history is settled (at least 4 frames on the same surface). Only the geometry decides, not the motion match, so image noise never switches a probe between the two counts. Needs Temporal Accumulation on. Off = Rays Per Cell everywhere. Choices: 0 Off; 1 Boost new areas; 2 Boost new areas, save on stable ones. |
| Ray Start Jitter (draw distance vs noise) (`StartJitterAmount`) | Each ray's first sample sits at a fixed per-ray offset, so neighbouring rays probe different spots and thin or sparse far geometry is found on average. 1 = full offset (most coverage, some pattern noise). 0 = every ray samples mid-step (no pattern noise, misses more). The pattern is fixed per pixel, so it never flickers. Range 0.0 to 1.0. |
| Radiance Cone Blur (`ConeFootprint`) | Rays sample a blurred copy of the light at a level that matches how wide their cone is at the hit. Softens speckle from small bright lights. Higher = blurrier distant light. 0 = off. Max Cone Blur Mip limits how blurry it may get. Range 0.0 to 2.0. |
| Max Cone Blur Mip (`MaxConeMip`) | The blurriest level Radiance Cone Blur may use. Lower keeps far light sharper (and noisier). Does nothing while Radiance Cone Blur is 0. Range 0.0 to 5.0. |

### Merge & Gather

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Gather Smoothing (quality) (`GatherSmoothing`) | How the final per-pixel GI reads the cascade probes. 0 = bilinear over 4 probes. Above 0 = a wider tent over 16 probes: smoother GI and less blockiness on the probe grid (still edge-aware). Costs a few more fetches per pixel. Range 0.0 to 1.0. |
| Bilinear Direction Merge (quality) (`BilinearDirectionMerge`) | When a cascade is merged into the one below, the parent's light for a direction is read with bilinear filtering between neighbouring direction cells instead of snapping to one cell. Smoother directions at no extra fetches. Leave it on. On / off. |
| Probe Edge Sharpness (`ProbeDepthSharpness`) | How strictly probes interpolate only with probes on the same surface (used by the gather and by cascade merging). Higher = crisper silhouettes and less light leaking across edges. Lower = smoother but more bleed. Range 2.0 to 64.0. |
| Probe Edge Weighting (`ProbeWeightMode`) | How the merge, gather and structure lookup decide that a neighbouring probe lies on the same surface. Relative depth + normal: depth gap relative to distance times normal agreement. Surface plane distance: distance from the receiver's tangent plane, which keeps floors and walls seen at grazing angles smooth. Probe Edge Sharpness scales both. Choices: 0 Relative depth + normal; 1 Surface plane distance. |
| Probe Normal Agreement Power (`ProbeNormalPower`) | Only used with Relative depth + normal weighting. Probes count by their normal agreement raised to this. Higher = a probe on a differently facing surface counts for much less (sharper creases). Range 0.5 to 16.0. |
| Merge Sharpness Falloff (`MergeSharpnessFalloff`) | Makes the merge blend more freely in the coarse far cascades than in the fine near ones: Probe Edge Sharpness is divided by 1 plus this times the cascade number. 0 = the same sharpness at every cascade. Range 0.0 to 2.0. |
| Merge Horizon Cutoff (`MergeHorizon`) | A parent probe is skipped for a direction that lies closer than this to its horizon. Avoids reading grazing directions the parent's surface cannot see. 0 = off. Range 0.0 to 0.5. |
| Energy Carry (per cascade step) (`MergeEnergyCarry`) | How much of the light a farther cascade hands down survives the merge. Each merge multiplies it by this, once per 4x step in distance, so it compounds from the far cascades toward the near ones. 1 = unchanged. Above 1 makes up the energy far cascades lose (missed thin geometry, interpolation, depth rejection). Below 1 favours near light. Only light is scaled, never visibility. Energy Carry From Cascade limits which merges it applies to. Range 0.5 to 1.6. |
| Energy Carry From Cascade (`EnergyCarryStart`) | Energy Carry applies to the light handed down by this cascade and every farther one (1 = nearest). 2 = every merge. Higher = only the far cascades are boosted and near light stays as traced. Does nothing while Energy Carry is 1. |
| Merge Visibility Check (`MergeVisibility`) | When a cascade is merged into the one below, the straight line from the child probe to each parent probe is checked against the depth buffer (3 taps). A parent hidden behind something (a pillar, a wall edge) is down-weighted by this much, so light does not leak around corners. 0 = off. Range 0.0 to 1.0. |
| Merge Visibility Tolerance (`MergeVisibilityTolerance`) | How far, relative to its depth, a surface must stick out in front of the line between two probes to count as blocking it. Higher = only clear occluders count (fewer false blocks on bumpy surfaces). Lower = stricter. Does nothing while Merge Visibility Check is 0. Range 0.005 to 0.3. |

### Depth Separation

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Depth Separation Limit (`DepthSeparationLimit`) | A surface only receives bounce from something close to it in depth, measured relative to distance. At this value the bounce has faded to zero, so a character or pole far in front of a wall no longer tints it. Lower = stricter. 20 = effectively off. Long draw distances (a road running to the horizon) need a high value. See also Far Cascade Separation Relax and Foreground-to-Background Block. Range 0.05 to 20.0. |
| Depth Separation Softness (`DepthSeparationSoftness`) | How gradually the bounce fades out before the Depth Separation Limit. 1 = it starts fading at 0. A small value = full strength, then a sharp drop near the limit. Range 0.05 to 1.0. |
| Foreground-to-Background Block (`ForegroundBleedBlock`) | Extra strictness when the light comes from something closer to the camera than the surface receiving it. 0 = the same limit both ways, 1 = the limit shrinks to 40% for foreground emitters. Stops foreground objects from painting the background. Range 0.0 to 1.0. |
| Far Cascade Separation Relax (`DepthSeparationFarRelax`) | Light that travels far across the screen usually comes from a surface at a different depth (the far end of a street or track), so the Depth Separation Limit rejects far hits much more often than near ones and the far cascades lose energy. This raises the limit for the far cascades: it is multiplied by 1 plus this times the cascade number. 0 = the same limit in every cascade. Range 0.0 to 4.0. |
| Relative Depth Tolerances (long draw distance) (`DepthTolScaling`) | Fixes depth checks on games with a very long far plane (racing, flight, open worlds). Ray Depth Drift Limit and the small offsets in the depth comparisons are written in absolute linear depth. When the whole area around the camera sits at depth 0.001-0.05 those values are bigger than the geometry there: nothing is separated, and everything near the car looks flat. 1 = every one of them is scaled by the depth of the surface being tested (relative to Tolerance Reference Depth), so they hold at any distance. 0 = absolute units. Range 0.0 to 1.0. |
| Tolerance Reference Depth (`DepthTolReference`) | The linear depth at which the depth checks keep exactly the value on their own sliders while Relative Depth Tolerances is above 0. Nearer surfaces get proportionally smaller tolerances, farther ones larger. Set it to the depth where your slider values already look right (the typical depth around the car or the camera). Does nothing while Relative Depth Tolerances is 0. Range 0.001 to 1.0. |

### Hit Detection

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Thickness Search Range (`SilhouetteSearchSteps`) | How far the shader searches for an object's edges in each of four directions, to measure how thick it is: values 1 to 6 search up to 1, 2, 4, 8, 16 or 32 full-resolution pixels. An edge beyond the range counts as lying at its end, so a wider object gets the thickness the range proves (the least it can be), then Object Thickness Cap. A longer search measures wider objects exactly and costs more depth reads. Range 1 to 6. |
| Thickness Silhouette Gap (`SilhouetteDepthGap`) | How far behind the object (relative to its depth, and to its own surface plane) a pixel must be to count as the object's edge. Lower finds subtler edges but starts mistaking steep slopes and depth noise for edges. Higher only finds clear edges. Range 0.005 to 0.2. |
| Object Thickness Scale (`ThinObjectScale`) | Multiplies the measured thickness. Higher = thin objects get a wider hit band (rays hit them more easily). Lower = rays pass behind them more easily. The result is still limited by Object Thickness Cap, so once the measured thickness times this reaches the cap, raising it further changes nothing. Range 0.25 to 8.0. |
| Object Thickness Cap (`ObjectThickness`) | The most thickness a surface is given, as a fraction of its own depth: the upper limit of the measured thickness (Thickness Search Range). The ray's own step and the surface slope add on top of it, and Max Hit Thickness limits the total. Raise it if rays pass through thin objects and miss them. Too high and rays hit surfaces from far behind them (dark halos). If it is equal to or above Max Hit Thickness, Max Hit Thickness decides and this changes nothing. Range 0.005 to 1.0. |
| Hit Front Tolerance (`HitFrontTolerance`) | How far IN FRONT of a surface, as a fraction of its hit band, a ray may stop and still count as a hit. 0 = the ray must be inside the band. Raise it if rays miss grazing surfaces (floors seen at a low angle) because they stop just short. Range 0.0 to 1.0. |
| Max Hit Thickness (fraction of depth) (`HitThicknessCap`) | The most any hit band may be thick, as a fraction of the surface's own depth, whatever it is made of (object thickness, the ray's step, the surface slope). It matters for the long steps of the far cascades and for anything close to the camera, where the band can grow bigger than the surface's own depth and rays hit the character or the grass next to the camera from far behind, which darkens everything around the player and makes the far cascades splotchy. Lower = stricter. 1 = effectively off. If Object Thickness Cap plus the ray step is already below this, this changes nothing. Range 0.05 to 1.0. |
| Facing Check Intensity (`FacingCheckIntensity`) | How much a surface that faces away from the ray is dimmed. 0 = off (back-facing hits give full light). 1 = fully respected: the back of a lit surface bounces little light. Very thin objects fade the check out, because their normals are unreliable. Facing Check Steepness and Facing Check Bias do nothing at 0. Range 0.0 to 1.0. |
| Facing Check Steepness (`FacingCheckSlope`) | How sharply a hit switches between front-facing and back-facing. The facing weight is the dot product of the hit normal and the ray, times this, plus Facing Check Bias, limited to 0-1. Higher = a sharper switch. Range 0.25 to 8.0. |
| Facing Check Bias (`FacingCheckBias`) | How much light a surface seen exactly edge-on still gives (the added term of the facing weight, see Facing Check Steepness). Raise it so grazing hits still bounce, lower it to cut them. Range -1.0 to 1.0. |
| Ray Depth Model (`RayDepthModel`) | Where in depth a ray is when it reaches a point on screen. Slope heuristic: the perspective curve of a ray at the centre of the screen, with Ray Depth Slope standing in for the field of view. It does not read the Field of View, so it keeps working in games whose field of view changes all the time (zoom, sprint, cutscenes) where no single Field of View value is right. Perspective-correct: the exact depth of the 3D ray there, from the Field of View. Best when the Vertical Field of View is set correctly; rays start lifted off the surface by Perspective Ray Lift. Both scale with the depth of the surface, so near and far geometry behave the same. Ray Depth Drift Limit caps both. Choices: 0 Slope heuristic (changing FOV); 1 Perspective-correct. |
| Perspective Ray Lift (texels) (`PerspectiveLift`) | Only used with Perspective-correct. How far rays start off the surface along its normal, in texels. Higher avoids rays hitting their own surface on curved or noisy geometry (self-shadow speckle). Too high loses contact bounce. Range 0.0 to 4.0. |
| Ray Depth Slope (per screen height) (`RayDepthSlope`) | Only used with the Slope heuristic. How fast a ray recedes (or approaches) as it crosses the screen, relative to the depth it started at: the view-plane height of the screen, 2 x tan(vertical FOV / 2). 1.15 matches 60 degrees, 1.68 matches 80, 2.86 matches 110. In a game whose field of view changes, pick a value near the middle of its range: the curve keeps its perspective shape, only its rate is off by the ratio. Higher = rays leave the surface plane sooner. Range 0.2 to 4.0. |
| Ray Depth Drift Limit (`RayDepthDriftLimit`) | Caps how far a ray's expected depth may drift from the surface it started on, however far it travels, so long rays cannot leave the depth range of everything on screen. Used by both ray depth models. Games spread depth differently, so very long draw distances may need a different value (or Relative Depth Tolerances). Range 0.02 to 10.0. |

### Geometry Reconstruction

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Silhouette Angle (degrees) (`SilhouetteAngle`) | A depth step between neighbouring pixels that is steeper than a surface this close to edge-on counts as a silhouette, not a slope. Higher = more steps count as silhouettes. Used by the normals rebuilt from depth (cascades, the full-resolution geometry of the upsample and the Shadow). Range 1.0 to 30.0. |
| Smoothed Normals (`SmoothNormals`) | Averages each normal rebuilt from depth with the rebuilt normals of 4 neighbours, for calmer GI and Shadow on rough detail and noisy depth (normal denoising). Applies to the cascade-resolution geometry and to the full-resolution geometry of the upsample and the Shadow; thin features keep their camera-facing normal. Off = the normals as rebuilt (no extra cost). On / off. |
| Normal Smoothing Radius (texels) (`NormalSmoothTexels`) | Distance of the 4 neighbours averaged into each rebuilt normal, in effect texels (CRCGI_RESOLUTION_DIVISOR screen pixels each). Larger = calmer normals and rounder corners. Does nothing with Smoothed Normals off. Range 0.15 to 1.5. |
| Normal Smoothing Edge Stop (`NormalSmoothEdgeStop`) | Leaves neighbours that are off this pixel's surface plane out of the normal average. 0 = every neighbour counts (a twig blends with the wall behind it), 1 = full edge stop. Does nothing with Smoothed Normals off. Range 0.0 to 1.0. |

### Debug

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Debug View (`DebugView`) | Replaces the picture with an internal buffer, to check one stage at a time. GI-type views use Debug Gain. GI Only / Bounce Only: the light by itself (the first thing to look at while tuning, it ignores GI Intensity). Cascade Visibility / Enclosure: the share of rays that reach nothing in any cascade (open sky or the far end of the reach), from the GI's own merge. Normals: a flat wall must be one even colour, speckle means the Field of View or depth setup is off. Linear Depth: the sky must be clearly separate from the terrain (Sky Rejection Depth). Object Thickness: red = thin (the measured thickness against Object Thickness Cap). Shadow: the darkening factor of the Shadow section (mid grey = none, darker = shadowed). Emitters: what the shader samples light from and what it treats as a light source (grey = sampled light, orange = emitter, black = nothing sampled). For the rebuilt normals and the off-screen canvas see Normals / Canvas View. Choices: 0 Off; 1 GI Only; 2 Bounce Only, no sky; 3 Cascade Visibility; 4 Cascade Enclosure (1 - visibility); 5 Normals; 6 Hit Radiance Buffer; 7 Linear Depth; 8 Object Thickness (red = thin); 9 GI Before Denoise; 10 Shadow; 11 Motion Flow; 12 Emitters (sampled light and light sources); 13 Field of View Estimate. |
| Debug Gain (`DebugGain`) | Brightness multiplier for the GI-type debug views and the single-cascade view. It has no effect on the normal image. Range 1.0 to 40.0. |
| Show Single Cascade (`CascadeDebugLevel`) | Shows ONE cascade on its own interval, with nothing merged in from the farther cascades (1 = nearest). Use it to tune Cascade Reach, the ray steps and the far-cascade accumulation. Choices: 0 Off; 1 Cascade 1 (nearest); 2 Cascade 2; 3 Cascade 3; 4 Cascade 4; 5 Cascade 5; 6 Cascade 6 (needs CRCGI_CASCADES 6). |
| Cascade Debug Shows (`CascadeDebugMode`) | What the single-cascade view shows. Radiance: the light that cascade's rays picked up (times Debug Gain). Hit Coverage: the fraction of its rays that hit or were blocked (white = everything hit), which shows how much of the screen the cascade actually reaches. Cascade Probes: where every probe of every cascade sits this frame, as dots over the dimmed picture (one colour per cascade, nearest first: white, cyan, green, yellow, magenta, blue; larger dots for the coarser cascades). A ring instead of a dot is a probe that could not be placed on a solid surface: orange = on a thin feature, red = on the sky or beyond Max GI Distance. With Show Single Cascade set, only that cascade is drawn. Works without Show Single Cascade. Choices: 0 Radiance (interval only); 1 Hit Coverage (fraction of rays that hit/blocked); 2 Cascade Probes. |

### Debug: Normals & Canvas

| Slider / control | Meaning, intended fix and relationships |
|---|---|
| Normals / Canvas View (`GBufferDebugView`) | Separate from Debug View. Normals As Used: the normals the effect rebuilds from depth, in its view space (x right, y down, z away, times 0.5 plus 0.5). Off-Screen Canvas: the whole canvas scaled to the screen. The yellow frame is the visible screen, outside it is the remembered border (blue = nothing remembered there yet). Off-Screen Light Only: the GI with every on-screen hit treated as a blocker without light and no sky, so only light found in the canvas border remains (times Debug Gain). Choices: 0 Off; 1 Normals As Used (rebuilt from depth); 2 Off-Screen Canvas (whole canvas, screen outlined); 3 Off-Screen Light Only (GI from the canvas). |

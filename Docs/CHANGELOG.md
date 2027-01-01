# Changelog

## v5.0

The release, including everything listed under v4.7 to v4.9. Not compiled or run since those changes: see [validation](validation.md).

The effects and the add-ons no longer carry the version in their file names: `CRCGI_Compute.fx`, `CRCGI_Pixel.fx` with its six
`CRCGI_Pixel_NN_*.fxh` files, `CRCGI_Addon.addon64` and `CRCGI_Pixel_Addon.addon64` (`.addon32` for 32-bit games). An update overwrites the
old files instead of leaving a second add-on in the game folder. The version is shown in ReShade's menus; the textures are `CRCGIV50_*`.
Remove the `CRCGI_v4_0*` files once. Timings below: RTX 3050 Laptop, 1920 x 1080, Direct3D 11, the synthetic scenes of the new harness.

### Light transport
- Pickup, rays, bounce, history and the added light run in linear light. The image's sRGB encoding is taken off where light is picked up
  and put back in the composite. Before, encoded values were added, so sums of light came out wrong at both ends of the range.
- Pickup Brightness Cap is a soft knee (logarithmic above the cap) instead of a hard limit, so a lamp, a sunlit wall and a grey one keep
  their order.
- Cascade Level Energy Transfer is a gain on the farther light at each merge; Color Transfer adapts colour in cone space (von Kries)
  without passing the saturation of the light it mixes. Neither feeds back into the multibounce.
- New: Diffuse Model (Expert, Merge & Gather): Burley, the default, or Lambert. Diffuse Roughness sets its shape. Applied per direction of
  the nearest cascade.
- Surface Albedo Response: the surface's detail and colour filter the added light (Burley) or are mixed with white (Lambert).
  Default 1.0.
- Emitters have a section of their own: Emitter Color Boost restores the colour that the display range clipped out of a lamp, and three
  Emitter Influence sliders set how far emitters count for brightness, colour and occlusion.
- Color Temperature is a white balance that keeps the luminance of a grey. It moved to Colors & Temperature (Basic). Bounce Saturation
  also takes negative values.
- Fix: in the compute build the passes that run before the temporal accumulation (the pickup and the multibounce map) read the light
  of two frames ago instead of last frame's, moved by one frame of motion. The pixel build was right. Both read the history texture now.

### Radiance cascades
- `CRCGI_BASE_TILE` is gone (2 is the only useful value). New: `CRCGI_PROBE_DENSITY`, 100, 125, 150 or 200 percent, at any effect resolution.
- Rays Per Cell is 2 or 4. An 8-ray option was built and measured: the picture barely changed at quarter resolution, so it was left out.
- Merge Visibility counts a segment behind an object as blocked only within the object's measured thickness. This removes the dark
  fringes at object edges in the visibility view.
- New: Interpolation (all levels, off by default), with an amount per cascade and three stages. Where neighbouring probes found very different amounts of light,
  the gaps take the average of the group. No extra pass; the light as a whole stays the same.
- Blur, edge sharpness, frames, light change guard and jitter can be set per cascade. The blur is Basic, the others are Expert. The cascades'
  blur is a shifted history read, so it costs nothing.
- Sky light is limited by what is open above a probe: the merged cascades' visibility and the broad stage of the occlusion. New: Merge Sky
  Occlusion Tolerance (Expert). Hallways and overhangs no longer receive the sky's ambient light.
- `CRCGI_GI_CHECKERBOARD` brings GI Checkerboarding to the pixel build (1 by default, as in the compute build).

### Off-screen canvas
- World-space mode is a cube map around the camera. It keeps light, trust, distance, normal, contact occlusion and enclosure of everything
  seen, in memory only: what is on screen is written anew every frame, the rest stays where it is.
- The camera's turn and movement come from their own fit with six unknowns (CamPose), which works with a handful of points.
- New: Canvas Light Change Clearing (the canvas forgets light when the brightness of the picture changes) and Sky Enclosure Detection (a
  ray that found nothing is looked up in the cube map before it counts as open sky).
- The two older modes behave as before.

### Occlusion (menu section CTAO)
- Emitter Influence: Occlusion keeps light sources out of the occlusion and skips work there.
- Flat walls, floors and ground skip the mask, its history and its blur (ContactTiles, ContactFlat): a tile is skipped only when nothing
  within reach stands above its plane.
- A sample below the tangent plane is rejected before its thickness is read.

### Geometry, motion and camera
- Prep stops the plane fit when the whole window is one plane, and the chord search where a wider chord could not change what is read.
- Smoothed Normals on flat and gently curved surfaces use the slope across the whole cross (4 depths) instead of four more fits (32).
- CamSamples picks the most distinctive of 25 places per cell and knows edges from corners. The camera speed is measured from those
  points, so a flat wall in view no longer reads as a still camera.

### Pixel-shader build
- Compiles with ReShade's own compiler again: a reserved word, conditional texture sizes and a loop the compiler could not unroll stopped it.
- The two camera fits are split into small passes (`CamSums`, `CamTurn`). One of them alone took minutes to compile.
  The standalone CTAO uses the same split.
- The first compile of the pixel build still takes about 100 seconds on the test laptop. Later starts read ReShade's cache.
- Passes take their coordinate from the pixel position, as the kernels do. With equal settings the two builds differ by less than 0.1/255 on
  average in the harness, and by up to 9/255 at single pixels (18/255 with everything at full resolution).

### Debug
- One Debug menu, by type: cascades, CTAO and shader views, visible in Basic. Debug Albedo shows light on black or on white. New: CTAO Attenuation (where
  and why occlusion is taken away). Hit Radiance Buffer is gone.

### Add-on
- Automatic Depth Setup, one button at the top of Quality Presets: detects a reversed or flipped depth buffer, the far plane and the depth
  tolerance from the live depth and changes only what is wrong.
- Shader exclusions and optimization presets are plain `.ini` files in `CRCGI_UI_Profiles` and `CRCGI_Optimization_Presets` next to
  the add-on, chosen from a list like ReShade's presets. A file is listed by what it contains. No dates, GPU names or other
  metadata are written.
- CPU Offload (optional): settings are built into the kernels in the background, so the compiler does the maths that depends on them alone. 9.5 to 12 %
  less GPU time in the harness; it recompiles after a setting changes.
- `CRCGI_FP16` covers the motion search, the cascades, the GI filters and the occlusion filters. On the RTX 3050 it saves nothing (about 1 %
  slower); it is meant for GPUs with fast 16-bit maths.
- The User Control Level starts at Basic.
- The compute add-on no longer reports a missing technique while ReShade is still compiling the effect.
- As in v4.0, the add-ons need ReShade 6.9 or later. ReShade 6.8 refuses them.
- Quality tiers: Handheld and Visual to Performance use 2 rays with adaptive rays, High End 4 with adaptive rays, Monster 4 without.
  Visual to Performance equals the defaults.

### Defaults
- Defaults follow a natural-lighting preset: Surface Albedo Response 1.0, Emitter Threshold 0.18, Pickup Brightness Cap 0.10,
  Silhouette Angle 5.0, 16 frames of GI history and 8 of occlusion history. The full list is in the setting reference.

### Tools
- `tests/scene`: the scene harness. It runs the shipped effects on synthetic scenes with Direct3D 11, times every pass, compares settings
  and builds, and refuses a kernel that reads a swapped texture before its pass has written it.
- `compile_kernels.py` compiles code that is equal between configurations once.

## v4.9

- New setting "Estimate fog without a profile" (Setup, Advanced, compute build, on by default) turns the fog estimate of v4.8 on or off.
  Imported fog profiles are not affected.
- Surface Albedo Response no longer prints lone shadow edges into the bounced light.
- Burley: a soft highlight lobe for smooth and wet surfaces, taken from the existing rays and blended, not added.
- Thin surfaces such as leaves, grass and cloth let up to a quarter of their light through from behind.
- Distant remembered terrain no longer closes off the sky; near walls and ceilings still do.
- Occlusion runs before the cascades and screen statistics right after Prep, removing a frame of delay from both.
- Interpolation is off by default.
- Documentation brought up to date.

## v4.8

- Burley: the added light is filtered by the surface's own colour and texture (Albedo Response as a power, no white floor, a soft
  shoulder up to 1.25). Lambert is unchanged.
- Defaults follow the natural-lighting preset. Emitter Threshold 0.18, Silhouette Angle 5.0, Max Sample Luminance 0.10. The
  Visual to Performance tier follows.
- Menu: every Denoising setting is Expert. Directional Sky Map moves from Advanced to Basic.
- Far cascades: a drop to dark is measured against the history's brightness, probe history has no trust when no history probe lies
  on the surface, and uncertain motion can remove it. Less light trails over dark surfaces.
- Compute build: without a fog capture profile, a fog estimate drives Layer attenuation.
- Compute manifest: each pass binds only the textures its kernel reaches.
- New: `tools/make_manifest.py` writes `manifest.ini` for download tools.

## v4.7

Light transport
- New: Added Light Response (Expert, HDR & Color Range). The added light follows the slope of a tone curve instead of a plain sum,
  so bright walls and the surroundings of lamps keep detail and colour. Highlight Rolloff fades out as it comes in.
- Pickup Brightness Cap is applied after Emitter Boost and HDR Light Pickup; where the picture is near clipping, the emitter boost is
  no longer compressed by it.
- Multibounce and relit pickup read the GI with the cascade carries divided out, so carry gains no longer compound from frame to
  frame (runaway between facing walls, scenes drifting to one hue). Multibounce stays active at full Relit Pickup Bias.
- Cascade Level Energy Transfer is a gain on the farther light at each carried merge. Color Transfer is a von Kries adaptation whose
  saturation stays bounded by the light being mixed.
- Facing check: a front/back step for every hit stage. Facing Check Slope sets its sharpness, Bias the weight edge-on.
- Surface Bounce Threshold follows the picture's average brightness. Relit reflectance is held at or below 0.9.
- Burley is distinct from Lambert (the light direction is averaged over the probe's cell). New: Roughness From Detail.
- Emitters are judged by their strongest channel against the scene average; flat emitters light the rays passing over them.
- Depth separation is tighter head on and looser on grazing surfaces.

Cascades, geometry and interface
- `CRCGI_CASCADES` takes 4 to 8 (default 6).
- Merge Visibility tests four quarters of the footprint, so grass and leaves block in part. New: Emitter Influence: Visibility.
- Interpolation judges a group by how uneven it is; its later stages use six turning taps instead of four fixed ones.
- Prep keeps a texel on last frame's nearer surface while that surface is still in its window (upscaler jitter at thin geometry).
- The multibounce map gathers at two ranges.
- Sunlight Rejection is removed; Emitter Influence: Occlusion takes its place and its early exits.
- Off-Screen Canvas debug view in world-space mode is drawn from inside the cube map. Tooltips and the For Nerds tab updated.
- On Direct3D 9 the effect says that it needs Direct3D 10 or newer (or DXVK).
- New: `tests/scene/compiled/SceneTool.exe` to compare a shader with a path-traced reference; `build.py check` runs the math checks.

Presets
- All four quality presets: Bitmask Steps 4, Broad Steps 8, Denoise Iterations 5, Temporal Frames 16, Occlusion Temporal Frames 8;
  Bitmask Slices 1, 1, 3, 4. The compiled add-ons were patched in place to these values.

## v4.6

*Replaced in v4.7 by the front/back facing check.*

Fixes

- Facing Check Bias above about 0.3 gave the back of a surface (and the probe's own) a weight, so it registered as a hit and blocked the
  ray, and the nearest cascade seemed to cover every surface. The bias now counts in full only up to 0.225 for surfaces facing away; the
  lift above it fades in on the front-facing side. At or below 0.225 the weight is identical to before.

### Checked, not changed
- Hemisphere pruning of the cascade rays: every cascade direction is already built in the probe's own front hemisphere
  (`dot(D, n) = lz >= 0`; 0 of 26 million rays at or below -0.05), so there are no back-facing rays to skip and no saving to take there.
  `PS_ProbeAvg0` takes a plain mean because the disc map is already cosine-distributed.

## v4.5

*The tolerance law below was changed in v4.7 and v4.8.*

Merge visibility

- Merge Visibility reads the depth pyramid along the merge segments on the coarse cascades: the nearest surface of a footprint a quarter
  of the parent spacing wide (2, 4 or 8 texels), against the child probe's tangent plane (the plane's nearest depth in the footprint is
  `|n . A| / (|n . ray| + |grad| . halfFootprint)`), so wide walls and steps block and a flat or sloped floor never blocks itself (0
  false blocks in 17,601 random visible planes).
- Merge Visibility Tolerance scales with the child's cascade: `kC = sat(c / 3)`, `tol * lerp(1, tol / 0.3, kC)`. The first merge is the
  single-tap test as before. Chosen: the ramp, the tol^2 / 0.3 law and the quarter-spacing footprint.

## v4.4

*This transfer was replaced in v4.7.*

Cascade energy and colour transfer

- New setting: Cascade Level Color Transfer (Advanced, Colors & Temperature; 0.5 to 1.6), 1.2 by default (1 = unchanged). Bounce
  Saturation now defaults to 0.5.
- Cascade Level Energy Transfer and Color Transfer no longer multiply the parent's light. A merge solves the interval's radiative
  transfer with its optical depth scaled: `L = (1 - a^(1/g)) S + a^(1/g) L_parent`, with `a` the share of rays the interval did not
  block and `S` the light of what it hit. They move how far light reaches, not how bright an evenly lit space is (g = 1 is the plain
  merge; an evenly lit field is unchanged to 1e-16 in the test). The colour transfer transports the chromaticity with its own depth at
  the luminance of the energy result (the von Kries gain from the result's white to that light's white). The presets keep their values;
  their look differs from the earlier gain.
- Fix: that colour could leave the range of the two lights it mixed (a dark, saturated source lifted to a bright level: up to 5.8 % of
  random cases at 1.6). The blend toward it now stops at the range's edge; the luminance is untouched.

## v4.3

Occlusion

- New setting: Thin Feature Rejection (Advanced, Occlusion; 0 to 2, 1 = as before). It scales whether thin features receive contact
  occlusion, whether they cast it and how readily a feature counts as thin.
- The occlusion history tests a mismatching history depth against the range of the four cardinal depths it already reads while the
  camera is still, at no extra reads.

## v4.2

*The allowance for escaped rays was removed in v4.8.*

Cascade history

- The far cascades' accumulation drops history where the colour changed at the same brightness, or the light went, so a moving object's
  colour is not dragged over the surface it passed. Margins of a quarter of the brightness, scaled by Light Change Guard; a drop where
  rays escaped is tolerated more. Skipped (half-rate) frames cannot be guarded: they trace nothing.

## v4.1

Upscaler and TAA jitter, handled where it shows

- Removed the global depth-shift system: `CamDepthJitterResidual`, `CamDepthPatchCost`, `DepthJitterDelta`, `GetStabilizedLinearDepth`, the
  depth term of `StillCameraFactor` and the group-shared memory of `CS_CamMotion` for it. The geometry reads the depth as it is.
  CamState texel 5 `zw` is unused; `xy` (the colour's shift) is unchanged. `CS_CamMotion` does about 50 fewer depth taps per grid point.
- Prep: the shade normal (cascade rays, parent merging and, through `CascadeNormalAt`, the contact occlusion) blends towards the normal of
  the plane Prep already fits. Weight: Normal Smoothing Radius, down-weighted on thin features, silhouettes and low plane coverage, eased
  across creases by Normal Smoothing Edge Stop; nothing with Smoothed Normals off. GeoFull keeps its crisp normal for the upsample, the
  resolve and the silhouettes. The plane-to-normal formula was checked against random planes (error 1e-6 deg).
- Temporal accumulation: with a still camera and a confident match, a history depth that mismatches the pixel is tested against the range
  of the pixel's own 3 x 3 depths (sky left out) and the normal test eases by that range's width. Neighbours are read only where the
  centre tap mismatches; where the range is just z the result is as before.
- Probe tables: the same depth range over the probe's four lattice neighbours for the history validity and the four-probe history
  weights, and the probe damping of the ray jitter stays off where that range explains the mismatch (a depth-only jitter keeps the R2
  jitter active). Chosen: the 2-guard neighbour window and the 0.2 to 0.5 mismatch gate.

At these stages (v4.1 to v4.6) the files still carried the v4.0 names. Constants marked "chosen" were not tuned on footage.

## v4.0

- Default settings now match the supplied v4Def.ini: Intensity, BounceContrast, SaturationBoost, BlueFilterHue, RedFilter, OcclusionPenumbra, BroadRangeTexels, BroadStrength, OcclusionSurroundTexels, ContactBiasTexels, BitmaskSteps, BroadSteps, GIDistanceCutoff, OcclusionDistanceCutoff, ProximityCameraDistanceInfluence, OcclusionBlur, MotionRejection and CascadeReach changed. The Visual to Performance tier follows them, in the source and in all four add-on binaries.
- Occlusion uses the measured silhouette chord for both ranges. Broad samples use paired geometry and coverage. Both contact directions finish before broad sectors are counted.
- Fixed spatial phases, confidence-weighted reprojection, separate history depth tests and a progressive two-axis filter replace the previous filter choices. Removed experimental occlusion cascades, the extra near cascade and the enclosure debug entry. Select debug views by name when migrating.
- Basic opens by default. Conversion starts at Advanced. Visual to Performance matches the fresh settings and every tier applies blur step 2.
- Combined exclusions into Shader Exclusion. Preserved legacy records, added pixel profile merging, corrected depth orientation decoding and made the fix effect-local.
- Split the pixel effect into one entry and six ordered includes. Moved CTAO and the tonemapper to Standalone Bits. Added a local build driver, generation checks and a validation guide.

## v3.4

The occlusion without ray marching, upscaler jitter compensation, flatter frame times, freed video memory for modules that are
off, and two experimental modules. The project, the techniques and the textures are renamed (`CRCGI_v3_4`, `CRCGIV34_*`); the
add-ons are `CRCGI_v3_4_Compute.addon64` / `.addon32` and `CRCGI_v3_4_Pixel.addon64` / `.addon32`. Built against ReShade
`dc744a0c73d8a0b98e99e88199b9b341f0830833` (the 6.9 development line); the test mock follows its API.

### Renamed: Shadow is now Occlusion

Every setting, definition and text that said Shadow says Occlusion. A v3.3 preset keeps its other values; these keys must be renamed
by hand (ReShade ignores keys it does not know, so an unrenamed one falls back to the default):

| v3.3 | v3.4 |
|---|---|
| `ShadowAmount`, `ShadowPenumbra`, `ShadowBlur`, `ShadowTemporalFrames`, `ShadowVarianceGuide`, `ShadowDetailDistance`, `ShadowDepthSharpness`, `ShadowDistanceCutoff`, `ShadowDistanceFadeWidth` | `Occlusion...` with the same ending |
| `SkyShadowTolerance`, `CanvasShadow` | `SkyOcclusionTolerance`, `CanvasOcclusion` |
| `ContactRangeTexels` (the surround) | `OcclusionSurroundTexels` |
| `BitmaskRadiusTexels` | `ContactRadiusTexels` |
| `ContactFarTexels` | `BroadRangeTexels` |
| `ShadowMethod` | removed (there is one method) |
| `CRCGI_CONTACT_DIVISOR`, `CRCGI_SHADOW_DENOISER`, `CRCGI_CONTACT_BLUR_STEP` | `CRCGI_OCCLUSION_DIVISOR`, `CRCGI_OCCLUSION_DENOISER`, `CRCGI_OCCLUSION_BLUR_STEP` |
| `CRCGI_CONTACT_HIZ`, `CRCGI_PARALLEL_TM` | removed (the march and the separate tonemapper pass are gone) |

### Occlusion: a two-stage visibility bitmask

- The ray-marched occlusion (the 6-ray contact march, the far march and the separate bitmask pass ContactVB) is replaced by one
  bitmask pass with two stages per slice. **Contact**: the full-resolution depth out to Contact Radius, each sample covering its
  front face to its measured back face, thin features casting none. **Broad**: the min / max depth pyramid from there out to
  Broad Range, in exponentially growing steps (Broad Pyramid Steps), each reading the level as wide as its gap; the back of a
  footprint is `min(max + ObjectThickness * zFront, zFront * (1 + HitThicknessCap))`. Both stages fill the same 32-sector mask, so
  nothing is counted twice; the broad sectors are weighted by distance and by the new **Broad Strength**.
- The upward sky occlusion under overhangs now comes from the broad stage's upper-half sectors.
- The bitmask stores the average occluder distance in pixels; the occlusion filters use it for the penumbra and the surround.
- New settings: Broad Strength, Broad Pyramid Steps. Bitmask Slices and Steps are shown as Contact Slices and Contact Steps.
- The depth pyramid runs when the GI is on or the broad stage is in use.

### Upscaler and TAA jitter

- CamMotion has a sixth texel: the frame's sub-pixel jitter, estimated from the residual between the 144 sub-pixel samples and the
  block flow (a confidence-weighted mean, then a Cauchy-weighted one; shrunk by 0.04 px, clamped to 1 px). Every history read adds
  it (`HistoryUV`). The camera samples now run every frame for it. A picture the game's TAA has already resolved reads close to 0;
  jitter carried only by the depth buffer is not measured.

### Flatter frame time

- Adaptive Ray Count decides with hysteresis in the probe tables (full rays at once when history is young or the geometry changed;
  fewer only once the history is old and stable), so probes no longer flip between ray counts.
- With a still camera, settled probes' jitter and the occlusion's sampling cycle fade out.
- The a-trous passes past Denoise Iterations are not dispatched; the bounce shaping runs in the pass the count ends on; from the
  third pass, a texel with settled variance skips its outer taps. Default Denoise Iterations 5.
- The canvas, the multibounce map, the sky map, the silhouettes and the edge blend are skipped when their module is off or the
  scene has no depth.
- In the compute build the tonemapper state is computed by LumStats' second thread (no separate TM dispatch); the pixel-shader
  build keeps its 1 x 1 TM pass.
- The full-resolution geometry is stored at half the screen per axis (was two thirds), with a 20 x 20 group-shared depth tile.

### Off-screen canvas

- `CanvasZ` is RGBA32F: distance, contact occlusion, cascade enclosure, trust. Occlusion and enclosure are stored only where the
  occlusion texel lies on the canvas texel's surface (`RelDepth < 0.05`). A ray that leaves the screen through a remembered place is
  counted as blocked by what it stored there, with the trust curve.

### Compute add-on

- Textures are created the first frame a running pass needs them and freed when no running pass has needed them for 240 frames
  (switched-off modules); the Diagnostics tab and the report show the resident memory and the memory with everything on.
- The Optimization Helper lists the two experimental modules in their own group.
- The For Nerds notes cover the v3.4 passes and their maths.

### Experimental (off by default)

- `CRCGI_OCCLUSION_CASCADES`: the broad stage once per effect texel in a coarse pass (OcclusionCascade1), stored as view-aligned
  sector masks, 16 exact bits per channel of two RGBA32F textures (the add-on's storage is float-typed, so not `rgba32ui`);
  per pixel a ProbeWeight-weighted vote of the 4 nearest coarse texels; a bent normal, filtered with the occlusion, gates the
  resolve. Its settings are shown only while it is compiled in.
- `CRCGI_CASCADE_MINUS1`: a full-resolution cascade below the first (2 slices x 2 sides x 3 steps) for the light within one effect
  texel, with a short history, merged in the resolve with five depth-weighted taps; active only with a resolution divisor above 1,
  and the contact stage then starts at the divisor's distance.
- Off, neither compiles a pass or a texture.

### Defaults

- Silhouette Search Steps 6, Denoise Iterations 5. Quality Presets set Broad Pyramid Steps instead of Shadow Method.

### Tests and tools

- BindingTest adds texture residency (modules off and on again), five screen sizes with SDR, scRGB and HDR10, the edge states
  (GI Intensity 0, Occlusion Amount 0, Broad Range 0, both occlusion filters, FP16) and the experimental modules.
- `compile_kernels.py` adds the divisor / occlusion divisor / filter matrix, the experimental modules and the 1366 x 768 and
  1280 x 720 resolutions. `tone_search.py` is removed.
- `tests/mock/gen_stubs.py` reads ReShade 6.9's headers (`__declspec(novtable)` under `#ifdef _MSC_VER`).

### Not done

- Fusing the Luma pass into Prep: the optical flow reads this frame's luminance pyramid before Prep runs, so Luma cannot move into
  Prep without delaying the motion estimate by a frame.

## v3.3

A cleanup and polish release. The project, the techniques and the textures are renamed (`CRCGI_v3_3`, `CRCGIV33_*`); the add-ons
are `CRCGI_v3_3_Compute.addon64` / `.addon32` and `CRCGI_v3_3_Pixel.addon64` / `.addon32`. v3.1 presets keep working once the
section and the technique are renamed (`[CRCGI_v3_3_PixelShader.fx]` or `[CRCGI_v3_3.fx]`, technique `CRCGI_v3_3`).

### Defaults

- The defaults are the tuned The Witcher 3 Remastered preset ("PALM"), except where this release sets a value of its own. The
  GI's temporal accumulation (Temporal Jitter, Light and Depth Guards, Motion Rejection, Temporal Frames) keeps its earlier values.
- GI Upsample defaults to Bilinear (its depth sharpness keeps the preset's value).
- The off-screen canvas border (`CRCGI_CANVAS_MARGIN`) is 50 % per side by default.
- `CRCGI_PACK_CASCADES`, `CRCGI_CONTACT_HIZ` and `CRCGI_TILE_EDGE_AA` are on by default (cascade packing applies to the compute
  build only; the pixel-shader build keeps the full atlases, as its preprocessor cannot expand the packed sizes).
- The source's `#ifndef` defaults are the single source of truth: `port.py` checks the add-on's switch lists against them, and the
  generated pixel, compute and CTAO files all take them from the source.

### Far cascades (cascade 3 and up)

- The cone-traced depth reads of cascades 3 and up never go below a mip floor that follows the cascade's tile size, so a far ray no
  longer reads single texels it can miss between steps.
- Cascades 4 and up jitter their probes over the central quarter of the probe cell (was the central half); the jittered texel is
  used only when it lies on the same surface as the probe's own (same median rank, within 5 % in depth), otherwise the probe stays
  put.
- Cascades 4 and up take two extra steps (Far Steps + 2).
- The probe tables measure a probe's offset from its unjittered cell centre, so the history read and the bilinear weights no longer
  shift with the jitter.

### Geometry

- The full-resolution geometry (normals, thin mark, depth) is stored at two thirds of the screen per axis (`GEO_W`, `GEO_H`). Every
  reader picks the stored texel that lies on its own tangent plane (nearest first, then the best of the 2 x 2), so silhouettes keep
  their own normals. The thickness search and Thickness Search Range are unchanged.
- The edge anti-aliasing's depth silhouettes move to their own full-resolution pass (Edges), which runs only with Edge AA on.

### Shadow

- The contact march casts 6 rays (was 8, two rotations of 4), 60 degrees apart, turned by 30 degrees on two frames of a 4-frame
  cycle, with the step offset advanced by a quarter each frame: a small, regular pattern that the Shadow's own 16-frame history
  resolves. With Temporal Accumulation off it holds still.
- The visibility bitmask uses the smoothed cascade normals, like the march.
- Shadow checkerboarding (compute) splits the 6 rays into two sets of 3 (120 degrees apart each) on alternating pixels.
- The Shadow's history is independent of the GI's: its motion rejection is fixed and no longer follows the GI's Motion Rejection.

### Precision

- `CRCGI_FP16` (off by default, Optimization Helper > Optional compiled switches): the GI denoiser, the Shadow blurs and the upsample
  accumulate in half precision (`min16float`) in the compute build. Depth, texture coordinates, matrices and variances stay 32-bit.
  The pixel-shader build is not affected.

### Menu

- One **Denoiser** section holds the temporal switch, a Shadow Denoise group (its history and blur) and a GI Denoise group (the
  GI's history, jitter, far accumulation and a-trous filter). The former Temporal Accumulation & Denoise, GI Denoise and Shadow
  Denoise sections are gone.
- "Experimental" labels are removed. Tooltips that described old behaviour (the four-direction thickness search)
  are corrected (the 8-ray march is now 6); the For Nerds notes describe GeoFull at two thirds resolution and the new Edges pass.

### Add-ons

- **Quality Presets** (was Quality Settings): one list and one Apply button. Handheld (4 / 4 / 2, Shadow on the bitmask, Bitmask
  Steps 4, GI checkerboarding on), Visual to Performance (default; 4 / 2 / 2, Bitmask Steps 4, GI checkerboarding on), High End
  (2 / 1 / 1, GI checkerboarding off) and Monster (1 / 1 / 1, GI checkerboarding off). Below it, the quality scalers (effect, Shadow
  and multibounce resolutions, the Shadow filter, its blur step, cascades, base tile, canvas border) each with a tooltip.
- Optimization Helper: the runtime switches open first; **Default Optimizations** (on by default) and **Optional compiled switches**
  (off by default, FP16 included) are collapsed groups.
- The User Control Level is chosen in For Nerds only; it is Basic by default.
- Reset to Defaults no longer leaves the compute effect saying it needs the compute add-on: the add-on sets its enable definition
  again after a reset (up to two tries per load).
- Only the active configuration's textures are allocated: changing a preset or scaler releases the old resources before the new
  ones are created. Preset kernels are precompiled in the background; their textures are not.

## v3.1

A usability and maintenance release. The project, the techniques and the textures are renamed (`CRCGI_v3_1`, `CRCGIV31_*`), and the
add-ons are **CRCGI v3.1 Compute Offload** (`CRCGI_v3_1_Compute.addon64` / `.addon32`) and the new, optional **CRCGI v3.1 Pixel**
add-on (`CRCGI_v3_1_Pixel.addon64` / `.addon32`). v3 presets keep working: rename the section to `[CRCGI_v3_1_PixelShader.fx]`
(or `[CRCGI_v3_1.fx]` for the compute build) and the technique to `CRCGI_v3_1`; Screen Edge Extension is dropped.

### Layout

- `Pixel Shaders/`: `CRCGI_v3_1_PixelShader.fx`, `CTAO.fx`, `CRCGI_Tonemapper.fx` and the pixel add-on.
- `Compute Shader/`: `CRCGI_v3_1.fx`, `CRCGI_v3_1.hlsl`, `CRCGI_v3_1.compute.ini` and the compute add-on.
- The source is split by pipeline stage into `tools/compute-port/source/00_preprocessor.fxh` ... `90_technique.fxh` (settings,
  resources, view geometry, cascades, sky, canvas, motion, camera, prep, gather, denoise, full-resolution geometry, upsample, shadow
  march, shadow filter, composite, technique). `port.py` (was `port_v3.py`) joins them in name order; the split changed no generated
  file. Each stage file starts with `//!` notes on what it runs, writes, reads and depends on, which the generators leave out.
- The pixel-shader build's history copies (the Keep passes, CopyCanvas, CopySkyMap) come from the source's technique and stay in
  `CRCGI_v3_1_PixelShader.fx` and `CTAO.fx`; the compute manifest keeps its swapped history pairs.
- Generated files carry no header text or change notes at the top. Developer comments in the code are kept.
- Removed: `tools/preset_to_v3.py` and `tools/check_presets.py`, which only served the v2.9 to v3 move. Every remaining tool is used
  by the build.
- `.gitattributes` keeps the text files LF and the binaries binary, so the generated-file check gives the same result on every
  machine.
- New GitHub workflows on `windows-2022`: `build.yml` (generated-file check, unit and binding tests with MSVC, the kernel matrix, both
  add-ons for 64 and 32 bits) and `release.yml` (both add-ons in their folders, docs, readme, licence and `SHA256SUMS.txt` in one zip).

### Settings

- **Three menu levels**, Basic, Advanced (ADV) and Expert (EXPERT), as before, now switchable from either add-on (For Nerds > User
  Control Level). Every section starts collapsed except Setup and Debug.
- **Setup** takes in the former Brightness section (GI Intensity, Fog Dims GI and Shadow, Dark Area Boost and Threshold, Highlight
  Rolloff, Rolloff Minimum Headroom), plus **Color Balance (Cool / Warm)** (was GI Color Temperature, in Colors & Temperature) and
  **Dark Surface Light Absorption** (was Dark Surfaces Block Rays, in Light Pickup). Both are basic settings now. Each setting is in
  the menu once.
- **Cascade Level Energy Transfer** (was Energy Carry (per cascade step), in Merge & Gather) moves to Range & Falloff, as a basic
  setting.
- **Sky Shadow Tolerance** (Shadow, new): see Pipeline.
- **Screen Edge Extension** is removed; the screen-edge pickup stays on at a fixed 0.8. The section is now Off-Screen Canvas.
- New defaults (the bundled defaults file): among them GI Intensity 1.3, Shadow Amount 0.7, Convert Tonemapper on with the plain SDR
  curve both ways and -0.2 output exposure, Max GI Distance and Max Shadow Distance 1.5, Shadow Variance Guide 0.30,
  `CRCGI_CONTACT_BLUR_STEP` 1 (was 4), Permanent world-space canvas, Sky Light on, Edge AA on, Bitmask Radius 3 with 8 steps, Shadow
  Far Range 6.
- `CRCGI_CONTACT_BLUR_STEP` 1: the shadow blur's taps are one contact texel apart instead of four screen pixels. Contact lines and
  small creases stay sharp, and fine shadow detail is no longer averaged away. The cost is more residual grain in the contact shadow
  in a single frame, which the 16-frame shadow history and the variance guard mostly absorb; with a fast camera it can show as a
  slight shimmer. Set it back to 4 for v3's softer, quieter look.

### Pipeline

- **CanvasCam merged into CamMotion.** The camera cut, camera speed and mean motion are a fifth texel of `CamState` (now 5 x 1),
  measured by the camera motion pass. One pass, one texture and one barrier less, with the same values.
- **Screen statistics.** LumStats also records the depth range, the median depth and the depth polarity of its 16 x 9 grid, in the
  same 144-sample reduction (the compute kernel reduces them in the same order as the pixel pass, so both builds agree to the bit).
- **Flat pictures.** With no depth range on screen (loading screens, maps, menus) the GI and the Shadow switch off for that frame and
  the picture is left as it is. Debug views keep everything running.
- **Automatic depth tolerance.** When the median depth is below 0.02 (racing, flight, very far planes), the depth tolerances scale
  with depth on their own, fully at 0.005. The larger of this and Relative Depth Tolerances is used. CTAO keeps the slider alone.
- **Shadow jitter.** The bitmask's slice angle and step offset move along the 2D R2 sequence over time, on top of two independent
  per-pixel noise patterns, instead of one pattern for both. The noise converges evenly, without diagonal banding.
- **Sky shadow.** The far march's transmittance in sky-facing directions gives an upward shadow under overhangs, arches, eaves and
  ladders, scaled by Shadow Amount and shaped by the Sky Occlusion Contrast curve, at half strength. Sky Shadow Tolerance sets how much
  of the sky may be blocked before it starts. No extra samples.
- **Thin-feature history damping.** Thin pixels (foliage, hair, wires) take half the history weight while the camera is slow, in the
  GI's temporal accumulation and in the shadow filter, so wind-animated foliage sheds stale samples. Walls are unaffected.
- **Convergence floor.** Where the history is valid, the new frame's weight never drops below 1 / Frames Accumulated (the shadow:
  1 / Shadow Frames Accumulated).
- **Scalar headroom rolloff.** Highlight Rolloff eases the added GI by one factor per pixel from its brightest channel, so warm GI
  keeps its hue near the ceiling instead of turning pale yellow.

### Optimizations reviewed

The blueprint's bit-identical candidates, each checked against both builds:

- **Done:** CanvasCam merged into CamMotion (above).
- **Already in v3:** sky pixels leave the a-trous passes before their taps.
- **Skipped:** an a-trous early exit beyond Max GI Distance. A pixel past the cutoff would keep its input instead of its blurred
  value, and its neighbours' taps read it in the next pass, so the result changes near the cutoff.
- **Skipped:** removing the pixel build's history copies by alternating targets on frame parity. ReShade fixes each pass's render
  target, so every producing pass would have to be declared twice with one copy discarding; that changes the technique's topology
  for a small saving.
- **Skipped:** fusing TM and Sky into one pass. The compute TM is a parallel bisection (`CRCGI_PARALLEL_TM`) and the sky tint is
  already fused into the sky map (`CRCGI_FUSE_SKY`), so the fused pass would undo one of the two.
- **Left to the compilers:** hoisting loop invariants in the cascade and contact loops. The values that are invariant are already
  computed once per ray (`TanHalf`, the pixel angle); hoisting the rest by hand reorders floating-point products, which is not
  bit-identical, and fxc, DXC and glslang already hoist what is safe.

### Add-ons

- **Modular sources.** The overlay is one file per tab (`TabUIExclusion`, `TabOptimization`, `TabDiagnostics`, `TabNerds`), with
  shared widgets, paths, definitions, Quality Settings and the depth check in their own files. The compiled add-ons do the same work.
- **Quality Settings** (Optimization Helper, collapsed until opened): Handheld / Steam Deck, Visual to Performance, High End,
  Screenshot / Monster. A tier writes its settings back through ReShade so the sliders and the preset agree, then sets the divisors
  and reloads. The compute add-on precompiles every tier's kernels in the background the first time the tab is opened.
- **User Control Level** (For Nerds): Basic, Advanced, Expert, with a short explanation of each. The two menu definitions are kept
  out of the kernel cache key, so switching levels compiles nothing.
- **Fullscreen view** (For Nerds): the selected preview over the whole screen, exactly as the small preview shows it.
- **Depth check**: reads the screen statistics back every 30 frames and, when the depth looks reversed or upside down, shows a
  warning with a one-click fix for `RESHADE_DEPTH_INPUT_IS_REVERSED` or `RESHADE_DEPTH_INPUT_IS_UPSIDE_DOWN`.
- **Fog inside render passes.** Fog drawn inside a render pass (The Witcher 3 Remastered) was not captured. The add-on now remembers
  the render pass the fog was drawn in and, from the next frame, copies the picture right before that pass begins. No UI change.
- **Wine, Proton and DXVK.** The kernel cache falls back to a folder next to the add-on when `%TEMP%` cannot be written; under Wine
  the compiler uses at most four threads (two in 32-bit games); glslang's process-wide setup is shared under one lock, so a background
  precompile and a build never race.
- **Pixel add-on** (new, optional, in `Pixel Shaders/`): UI exclusion (the effects render right before the first excluded UI draw),
  the Optimization Helper with the depth check and Quality Settings for CRCGI and CTAO, and For Nerds with the User Control Level and
  a live view of any `CRCGIV31_*` or `CTAO_*` texture, with the fullscreen view. No compute, so it works on DXVK. The effects work
  without it.
- Built with MSVC against ReShade `7bf9de8b33bcc76c3177007e65d73c72dd0f34c0`.

### Known limits

- The pixel add-on cannot put the GI under fog: a pixel effect has no picture from before the fog. Fog layers need the compute add-on.
- The frame-generation guard is in the compute add-on only.
- The UI exclusion in the pixel add-on needs the excluded UI to be drawn outside a render pass, as most games do.

## v3

The release. The project, the technique, the textures (`CRCGIV3_*`) and the add-on (**CRCGI v3 Compute Offload**,
`CRCGI_v3_Compute.addon64` / `.addon32`) are renamed; `tools/preset_to_v3.py` converts a v2.9 preset.

### Layout

- `Pixel Shaders/`: `CRCGI_v3.fx` (the whole pipeline as pixel shaders, no add-on needed), `CTAO.fx` (the shadowing alone),
  `CRCGI_Tonemapper.fx` (the tonemapper conversion alone).
- `Compute Shader/`: `CRCGI_v3.fx` (the thin effect), `CRCGI_v3.hlsl`, `CRCGI_v3.compute.ini` and the add-on binaries.
- `Docs/`: `documentation.md`, `integration.md`, `tooling.md`. The readme is the main page.
- Removed: the v1 to v2.9 effects, the reports and verification pages of the betas, and the tools that were only used for them
  (`tools/shader-check`, `check_parity.py`, `port_preset.py`, `retarget_preset.py`, the macOS cross-build, the Vulkan parity test).
- The pixel-shader source now compiles as an effect in ReShade itself: the packed cascade sizes (compute only) no longer exceed
  ReShade's macro expansion depth, and a loop that Direct3D's compiler could not unroll (Smoothed Normals) is rewritten.

### Pipeline

- **Geometry once per frame.** The full-resolution geometry pass runs right after the camera motion; Prep takes its normals instead of
  rebuilding them, so normals (and Smoothed Normals) are computed once per frame. Prep keeps its plane fit for the depth and the
  thin-feature coverage.
- **Thickness along four axes.** The chord thickness search adds both diagonals, so poles and ropes at an angle no longer read 1.4 times
  their width and pulse as the camera rolls.
- **Modules.** GI Intensity 0 removes every GI pass, Shadow Amount 0 every shadow pass (both builds; the add-on does not dispatch them).
  With both at 0 only the tonemapper conversion and the edge anti-aliasing run. Multibounce, sky light and the camera fit are skipped
  the same way when off.
- **Shadow in motion.** The one-pass shadow filter keeps an unblurred history (r) apart from the blurred result it shows (b); the
  surround moves to a and the occluder distance is averaged over the 3 x 3 neighbourhood instead of over frames. The history is clamped
  to the variance window of the unblurred neighbourhood, its length shrinks with the measured motion and a worse motion match, and its
  depth test is 1 % instead of 2 %. The three-pass filter gets the same history length and depth test. No pass or texture was added.
- **No double shadowing.** With Bitmask + far march, the far march continues only the directions the bitmask's range left open, and the
  two are combined as P(open near) x P(open far | open near): corners are no longer darkened twice.
- **Overhangs.** The far march has six steps instead of four, a thickness floor of half a step (thin slabs seen from below are not
  stepped over) and a smooth distance falloff to a third, for larger, softer shadows under ledges and roofs.
- **Cascade Probes** (Cascade Debug Shows): every probe of every cascade where it sits, rings for probes that found no solid surface.
  **Cascade 3 Radiance** is removed from Debug View (the views after it move down by one; the preset converter maps them).

### Add-on

- **For Nerds** tab: every pass in dispatch order with its GPU time, thread groups, inputs and outputs, what it computes and its
  equations, and a live view of any output right after its pass.
- Group Independent Passes and skipping empty edge-blend tiles are always on. The experimental compiled switches are marked
  "(per GPU tuning is needed)".
- Manifests are also found directly in ReShade's effect search paths, so the compute files can sit next to the effect.
- Built with MSVC (Visual Studio 2022 Build Tools) against ReShade `7bf9de8b33bcc76c3177007e65d73c72dd0f34c0`.

## v2.9 Beta

Rendering (`shader/CRCGI_v2_9_Beta.fx`, `compute_shader/CRCGI_v2_9_Beta.*`, generated by `tools/compute-port/port_v29.py` from
`tools/compute-port/source/CRCGI_v2_9_Beta.source.fx`). The technique is now `CRCGI_v2_9_Beta` and its textures `CRCGIV29_*`; a v2.8
preset needs its technique line and section header renamed (the setting names are unchanged).

### Defaults

The defaults are set in one place, the `#define`s at the top of `tools/compute-port/source/CRCGI_v2_9_Beta.source.fx`. The generator
stops if the add-on's Optimization Helper defaults (`addon/UI/OverlayUI.cpp`) differ from them.

| Definition | v2.9 Beta | v2.8 Beta | Meaning |
|---|---|---|---|
| `CRCGI_RESOLUTION_DIVISOR` | **4** | 2 | cascade (GI) resolution: quarter |
| `CRCGI_CANVAS_MARGIN` | **25** | 50 | off-screen canvas border, percent of the screen per side |
| `CRCGI_SECONDARY_DIVISOR` | **2** | 1 | multibounce map: half of the cascade resolution |
| `CRCGI_CONTACT_DIVISOR` | 2 | 2 | Shadow: half of the screen resolution |
| `CRCGI_FUSE_SKY` | **1** | 0 | the two sky passes in one dispatch (moved from the experimental switches to the proven ones) |
| `CRCGI_BASE_TILE` | 2 | 2 | |
| `CRCGI_CASCADES` | 5 | 5 | |
| `CRCGI_SHADOW_DENOISER` | 1 | 1 | |
| `CRCGI_CONTACT_BLUR_STEP` | 4 | 4 | |
| `CRCGI_EDGE_AA` | 1 | 1 | |
| `CRCGI_ADVANCED_SETTINGS` | 0 | 0 | |
| Smoothed Normals (setting) | off | (none) | new, see below |

### Resolution divisors

- **Fixed: changing `CRCGI_RESOLUTION_DIVISOR` (or any definition) for the preset or globally did not reach the compute kernels.** The
  v2.8 add-on asked ReShade for the definitions of the effect's own scope only (`get_preprocessor_definition_for_effect` with the effect
  file name), while the effect is compiled with the effect, preset and global scopes in that order. A divisor set in the preset or in
  the global definitions changed the effect, but the kernels, the texture sizes and the dispatches stayed at the manifest default, so
  the divisor did nothing for performance. The add-on now reads effect, then preset, then global, as the effect compiler does
  (`crcgi::effective_definition`, used by the build, the Optimization Helper and the preset export).
- **Check: every definition the add-on uses is compared with the value the effect was compiled with.** The generator puts a
  `def_<NAME> = NAME;` annotation on the technique for every definition the kernels use (and `RESHADE_DEPTH_*`); at each build the
  add-on reads them back and stops with "the effect and the add-on read different preprocessor definitions (NAME: effect X, add-on Y)"
  on any difference instead of running with wrong kernels. Diagnostics shows the effect resolution and the definitions checked.
- **Divisors are powers of two:** `CRCGI_RESOLUTION_DIVISOR` 1, 2 or 4; `CRCGI_SECONDARY_DIVISOR` and `CRCGI_CONTACT_DIVISOR` 0, 1, 2 or
  4. Each value has its own compiled kernels (the add-on caches them), the texture levels divide evenly, and any other value stops at an
  `#error` that names the allowed values. The Prep window table lost its branches for 3, 5 and 6.

### Same picture, less work (bit-identical)

Only changes that compute the same values were made (same operations on the same inputs, moved or shared). Counted with
`tools/compute-port/kernel_costs.py` (DXC, cs_6_0, default definitions); in-loop counts are instructions inside a loop the compiler kept.

| Kernel | Change | Before | After |
|---|---|---|---|
| Cascades 1-4 (`CS_Cascade1`..`4`) | per-ray constants (field-of-view tangent, pixel angle, ray start and length, step count and length, cone and reach factors, drift limit, sky fade) computed once per probe (`RayShared`) instead of per ray and per step | 29 transcendentals in loops (cascades 3-4: 26), 17 samples in loops, `tan` and 9 `exp` in loops | 13 (cascades 3-4: 9), 12, no `tan` or `exp` in loops |
| Cascade 0 | the same | 24 transcendentals in loops | 13 |
| Shadow bitmask (`CS_ContactVB`) | field-of-view tangent once per thread | 4 `tan`, 9 samples in loops | 1, 6 |
| Shadow march (`CS_Contact`) | one GeoFull read, the bitmask-only early return before the march setup | 741 instructions | 728 |
| Probe tables 0-3 | field-of-view tangent once per thread (`ProbeWeight`) | 109 samples | 101 |
| Gather | the same | 2 `tan` | 1 |
| Sky | `CRCGI_FUSE_SKY` on by default (the sky map never reads the sky tint, so fusing changes no value) | 2 dispatches | 1 |

The saved samples are the camera-state reads of Automatic Field of View (only while it is on); the saved `tan`, `exp` and per-step
arithmetic apply always. These are instruction counts, not frame times: measure the frame on your GPU.

Evaluated and left out (from the 2.9 blueprint): a travel table for the cascade march (dynamic indexing would spill to scratch
memory), `pow`/`log2` rewrites and `Load` instead of `Sample` (not bit-identical), removing the thin test (it changes the output),
unroll changes and narrower UAV formats (need GPU profiling; GeoFull's w shares a texture with the normal), folding the Shadow march into
the bitmask pass (structural, under 0.1 ms). A second GeoFull read in the bitmask was already a single read. CTAO is unchanged.

### Settings

- **Smoothed Normals** (Expert: Geometry Reconstruction, ADV, off), with **Normal Smoothing Radius (texels)** (1.20) and **Normal
  Smoothing Edge Stop** (0): averages each normal rebuilt from depth with the rebuilt normals of 4 neighbours, in the cascade-resolution
  and the full-resolution geometry (thin features keep their camera-facing normal), for calmer GI and Shadow on rough detail and noisy
  depth. As in v1.6, now at both resolutions. Off, the normals are exactly v2.8's.
- Comments and tooltips that named game normals (removed in v2.3) or divisors 3 to 6 are fixed; the Fused sky passes switch is
  described as proven.

### Tooling and tests

- `tools/compute-port/compile_kernels.py`: configurations for divisors 2 and 4, secondary 1 and 4, contact 4 and v2.8's defaults; a
  `divisor-refusal` target that checks that non-power-of-two divisors stop at their `#error`.
- `tools/compute-port/kernel_costs.py` (new): DXIL instruction, sample and transcendental counts per kernel, in loops and in all, with
  `--save` and `--compare` for a change's before and after.
- `tests/BindingTest.cpp`: a divisor scenario on every API (effect, preset and global scopes and their precedence, the kernels compiled
  with the divisor that reached the effect, and a refused build when the add-on would read another value).
- `tools/shader-check/matrix.sh` runs divisors 1, 2 and 4 (and contact/secondary 4) for v2.9 Beta.

## v2.8 Beta

Every change, its reason and its measurement: REPORT_v2.8.md (not included in this release).

Rendering (`shader/CRCGI_v2_8_Beta.fx`, `compute_shader/CRCGI_v2_8_Beta.*`)
- Visibility-bitmask Shadow in the manner of VBAO, with each sample's measured chord thickness as its back face, clipped at the probe's
  tangent plane, in its own pass (ContactVB). **Shadow Method** (new): Contact march, Bitmask + far march, Bitmask only (default).
  **Bitmask Slices**, **Bitmask Steps**, **Bitmask Radius**, **Bitmask Step Spacing**, **Bitmask Thickness Scale** (new, ADV).
- **Shadow Penumbra** (new): the shadow's blur widens with the distance to the occluder (averaged over frames).
- Simple one-pass Shadow filter (default, `CRCGI_SHADOW_DENOISER 1`): history and a uniform blur, with a variance guard that keeps near
  shadow bases clean and fades out by **Shadow Detail Distance** (new); its history clamp widens where the blur has no support
  (horizon flicker 24/255 -> 3/255). The three-pass filter stays as `CRCGI_SHADOW_DENOISER 2`.
- GeoFull's plane fit without run-time array indexing; edge anti-aliasing in one pass (no weights pass, no clear).
- Defaults: `CRCGI_RESOLUTION_DIVISOR` 2, `CRCGI_CONTACT_DIVISOR` 2, `CRCGI_ADVANCED_SETTINGS` 0; (ADV) tagging by one rule, sections
  whose settings are all (ADV) tagged too; tooltips wrapped.
- Experimental: **Automatic Field of View** (camera-motion fit, Kalman filter that holds through cuts and still cameras); **Off-Screen
  Canvas: Permanent, world-space** (reprojection by the measured camera motion and the remembered distance).
- Fog layers (add-on): the GI takes its light from the picture before the fog; **Fog Dims GI and Shadow** (new, ADV).
- Removed **Denoise Mode**: **Denoise Iterations** 0 is off (`tools/port_preset.py` converts Off to 0). **Surface Albedo Response** moved
  to Colors & Temperature. Tooltips no longer name Half-Rate Update or Debug View > Enclosure; the canvas and Shadow range tooltips say
  which modes and methods use them.

Add-on
- OpenGL 4.3+ compute path (SPIR-V translated to GLSL 4.30).
- 32-bit DXVK games (Assassin's Creed): the DXVK scan checks every page before it reads it; kernel compiles follow the free address
  space and retry alone after running out of memory.
- Fog shaders can be captured next to the UI layers (UI Exclusion tab, profile section `[FogPixelShaders]`).
- **Group Independent Passes** (runtime switch, off): explicit per-kernel input lists from the generator; independent passes share one
  barrier. The unused Async manifest field is removed (ReShade's add-on API has no second queue).
- Optimization settings are kept in ReShade.ini and have their own presets (export / import), apart from the UI exclusion profiles;
  the profile editor marks unsaved changes and accepts pasted profiles.

Tests and tools
- ParityTest: `--textured`, `--scene-fov`, `--check-canvas`, `--fog-test`, `--group-passes`, `--print-texel`; the props scene (camera yaw
  and FOV change); the effect's own passes are timed.
- GLKernelCheck (every kernel for GLSL 4.30); BindingTest covers OpenGL, fog layers and grouped passes; mock hazard checks.
- `tools/ctao/make_ctao.py`: CTAO, the Shadow as a plain ReShade effect, generated from this source.

## v2.7 Beta

Polish and cleanup toward v3. Every change, its reason and its measurement: REPORT_v2.7.md (not included in this release).

Rendering (`shader/CRCGI_v2_7_Beta.fx`, `compute_shader/CRCGI_v2_7_Beta.*`)
- Remove escape-visibility shadowing and everything only it used: the near-visibility textures of cascades 1 and 2, their merge reads,
  the escape history pair, its filter and its upsample, and Shadow Contact Bias. The temporal light guard now uses the cascades' own
  transmittance; Canvas Shadow Memory stores the contact shadow.
- Extend contact shadows with a far segment: 4 steps growing over **Shadow Far Range** (new, default 16 texels) that test each surface's
  measured thickness and count less with distance. Optional depth-pyramid traversal for those steps (`CRCGI_CONTACT_HIZ`).
- Add **Max Shadow Distance** and **Shadow Distance Fade Width**: the Shadow's own draw distance and fade, separate from the GI's, and
  the contact march skips pixels beyond it.
- Separate GI and shadow denoising: **GI Denoise (ADV)**, **GI Upsample (ADV)** and **Shadow Denoise (ADV)** sections. The shadow filter
  has its own history length (**Shadow Frames Accumulated**, new), and Shadow Blur, Shadow Variance Guide and Shadow Depth Sharpness now
  act on the contact shadow (Shadow Blur above 1 widens the blur; the variance guide defaults to 0 because it raised still-camera
  flicker).
- Remove the occlusion test (Occlusion Tolerance, Occluder Depth Range, Occlusion Depth Threshold): its conditions contradicted each other
  for most depths and depth separation covers it (at most 4/255 in the test scenes).
- Remove Hit Thickness Mode and the generic thickness fallback: thickness is always measured; an edge beyond the search range counts at
  its end. The far cascades and the contact march use the same measurement.
- Rename two debug views to Cascade Visibility and Cascade Enclosure.
- Optional kernel switches: `CRCGI_ROW_GROUPS` (16 x 4 thread groups for the full-resolution and contact passes) and `CRCGI_FUSE_SKY`
  (the sky tint inside the sky map's dispatch). Both give byte-identical pictures.
- The moments texture is RG16F (its third channel served the escape shadow); the upsample reads the image luminance from `Den.a`.

Generator (`tools/compute-port`)
- The effect has one source, `source/CRCGI_v2_7_Beta.source.fx`, instead of being rebuilt from v2.2 through five layers of string edits
  (the first output from it matched v2.6 except for names). `strip_integration.py`, `v24_shader.py`, `v24_shadow.py` and
  `v26_shader.py` are removed; `v26_compute.py` is `fused_passes.py`, `v24_settings.py` is `settings.py`.

Add-on
- Optimization Helper: runtime, proven and experimental groups; a tooltip per switch; **Baseline** and **Defaults** buttons.
- Per-pass GPU timestamps only while the Optimization Helper tab is open (the total is always measured).
- The frame-count uniform and the depth texture variable are looked up once per build, not by name every frame.
- DirectX 11 and Vulkan: the settings constant buffer is uploaded only when a setting changed.
- A manifest condition that names neither a definition nor a setting is refused when it loads (it made the pass silently never run).
- DXVK: the game's Direct3D runtime and whether it is DXVK's are detected and shown in Diagnostics, the log and Copy report; native
  Direct3D 9 and 10 get instructions instead of a bare "no compute".

Tests and tools
- `tests/compare_builds.py`: two builds' pictures frame by frame, with still-camera flicker. ParityTest runs any beta (prefix from the
  manifest), saves every frame with `--save-frames`, and accepts beta-only settings with `--set`.
- CoreTests: unknown condition names, DXVK detection (40 tests). BindingTest: unchanged scenarios, all pass.
- The PALM preset is regenerated as `... - CRCGI v2.7 Beta.ini` (the v2.6 one is removed with its effect).

## v2.6 Beta

- Swap luma and temporal age between frames. Remove the history output and second luma mipmap build from final denoise.
- Add optional shared-memory tiles for motion search and the first two GI denoise passes.
- Add optional cascade probe and parent frame sharing. Add a compact cascade layout that keeps the probes used at screen edges.
- Add an optional parallel tone curve search and empty-tile culling for silhouette AA blending.
- Keep full-resolution geometry active for silhouette AA at quality zero, which still runs a four-step search.
- Use divisibility checks that FXC accepts on DX11 and the DX12 Shader Model 5 path.

## v2.5 Beta

- Give escape visibility separate history. Reject mismatched geometry and clamp history to current visibility.
- Upsample escape shadows on the matching surface. Use a surface-weighted reference instead of a mip that mixes surfaces.
- Write the debug view or normal image in Resolve. Remove stale stage timings.
- Tile the full-resolution depth reads. Use a direct inverse-depth gradient on planes and keep the robust fit at discontinuities.
- Fuse depth-pyramid levels when dimensions align. Fuse the nearest cascade and probe average.
- Run only the requested denoise iterations. Filter escape shadows in the final denoise dispatch.
- Default to 2 rays per cell, 3 denoise iterations, 5 thickness search steps, and 12 temporal frames. Start with both checkerboarding settings on.

The archive is a test candidate. See VERIFICATION.md (not included in this release) for measured scope and the open research items.

## v2.4 Beta

- Fit steep surfaces in inverse depth. Soften depth tolerance limits near the camera.
- Increase the maximum vertical FOV to 150° and the default canvas margin to 50%. Rotate view rays to reproject the off-screen cache.
- Capture selected HUD draws in bounded pairs. Add a shader-list freeze switch and keep the status row at one line.
- Resolve DirectX 12 GPU timestamp queries into a fenced readback buffer. Read preset values for specialized uniforms in Performance Mode.
- Use full-resolution normals in both normals debug views.
- Filter shadows separately from GI. Clamp contact shadow history to a depth-matched neighborhood and use the Temporal Frames setting.
- Add RGB hue controls, an advanced settings switch, and the converted Witcher 3 PALM preset.
- Add optional GI and shadow checkerboarding. Swap cascade, GI, and contact history textures to remove extra copies.

See VERIFICATION.md (not included in this release) for the current test results.

## v2.3 Beta

CRCGI v2.2's GI computed by an add-on as compute shaders, with UI exclusion and measured GPU time. v2.2 stays in the repository,
unchanged, as the standalone version.

Shader (CRCGI_v2_3_Beta.fx) and kernels (compute_shader/)
- Every pass of v2.2 except the composite and the edge anti-aliasing runs as a compute kernel (`CRCGI_v2_3_Beta.hlsl`, 43 kernels),
  described by `CRCGI_v2_3_Beta.compute.ini`. The effect keeps every setting and every preprocessor definition of v2.2, apart from
  Game Integration, with the same defaults, and blends the result in with v2.2's composite.
- The port is generated from v2.2 (`tools/compute-port/port_v23.py`) and is mechanical: each kernel runs its pass's own code once per
  texel at the same texel centre, and samples with explicit levels as v2.2 does. The deliberate changes:
  - The canvas and sky map histories swap two textures each frame instead of copying (two copy passes less).
  - The 144-tap brightness statistics run on 144 threads with a group reduction (wave intrinsics where available).
  - The composite's full-resolution upsample and Shadow resolve are a kernel (`Resolve`, into `CRCGI_DEN_OUT`); debug views are a
    kernel that runs only while one is on.
  - The two contact-texel-to-pixel picks take the exactly computed pixel. At an even contact divisor v2.2's pick depended on how the GPU
    rounds the screen coordinate.
  - Speed, measured per kernel (`tests/ParityTest --profile`; 2560 x 1440 on an Apple M4: whole frame 32.9 -> 23.6 ms, final
    picture within 4/255, see VERIFICATION.md > Speed; `tools/compute-port/optimize.py`):
    - Prep keeps its window of depths in group-shared memory instead of an array GPUs put in slow scratch memory (7.0 -> 0.8 ms).
    - Contact marches 4 of its 8 directions per texel while the history and the contact blur are on, in a checkerboard over texels
      and frames, averaged by the blur and the history (3.3 -> 1.9 ms; no added flicker with a still camera).
- Game Integration is removed (its section, the game normal, albedo, motion, material, HDR scene and finished-frame inputs, the normal
  auto-align passes and the debug views of those inputs). Every removed branch was off by default.
- UI exclusion: UI that the add-on masks (`CRCGI_UIMASK`) is left exactly as the game drew it, by the composite and the edge AA. Optionally
  (on by default) it emits no light and isn't taken for sky.
- Without the add-on the effect stops with an `#error` that says what it needs; with the definition but no results it passes the picture
  through unchanged.
- Textures are named CRCGIV23_*, the technique is CRCGI_v2_3_Beta.

Add-on (CRCGI Compute Offload, replaces the CRCGI Injector; same output names: build_output/crcgi_injector.addon64 and .addon32)
- Runs manifests (`*.compute.ini`) on DirectX 11, DirectX 12 and Vulkan.
  - Kernels are compiled at run time, so they follow the effect's preprocessor definitions, and are cached on disk:
    - DirectX 11: d3dcompiler_47, cs_5_0.
    - DirectX 12: dxcompiler.dll cs_6_0 with wave intrinsics when present, else cs_5_0.
    - Vulkan: glslang 16.6.0 built in, SPIR-V with wave intrinsics.
  - Textures are sized by expressions, with history pairs and mipmaps.
  - Barriers between passes are batched.
  - The compiled settings layout is checked against the packer.
  - Everything is rebuilt on a reload or a resolution change.
  - On DirectX 9, DirectX 10 and OpenGL nothing runs and the effect shows its warning: ReShade has no compute there.
- Defines the manifest's enable macro for the effect before it compiles (reloading it once if a preset was loaded without it), and
  removes it when the game closes.
- UI exclusion:
  - Vertex and pixel shaders are identified by FNV-1a 64 hashes of their bytecode.
  - The mask is made on the GPU from a snapshot taken before the first excluded draw of the frame. On Vulkan the snapshot is taken at
    the start of the render pass that held it in the previous frame.
  - Candidates are ranked by no depth test, blending, quads, draw order and screen-sized target.
  - A shader hunter blinks the selected shader.
  - Per-game profiles (`CRCGI_UI_Profiles\<exe>_CRCGI_UI.ini`) with Save, Export, Import / Merge and Reload.
- Frame generation guard: frames without 3D work run nothing and don't advance the history; the last rendered frame's result is shown.
- Overlay with three tabs:
  - UI Exclusion.
  - Optimization Estimation: GPU timestamps from the first kernel to the end of the effect's passes, averaged over rendered frames,
    with the frame-rate translation and a stage list.
  - Compute Offload & Diagnostics.
- Deleted (the CRCGI Injector, 6273 lines): `addon/crcgi_injector.cpp`, `addon/state.hpp`, `addon/events.hpp`, `addon/gpu.hpp`,
  `addon/profiler.hpp`, `addon/tracker.hpp`, `addon/camera.hpp`, `addon/ui.hpp`. That removes the G-buffer capture, normal
  extraction and auto-align, the depth hand-over and forced rendering, the albedo, motion, material, HDR-scene and finished-frame
  bindings, the constant-buffer scanning and the camera matrix extraction. The injector is in the v2.2 release for v2.2's Game
  Integration.
- C++20, glslang 16.6.0 compiled in, static CRT; it imports KERNEL32.dll only.
- Fixed after the first test in a game (The Witcher 3, DirectX 12; see VERIFICATION.md > Binding test):
  - DirectX 12: the kernels' textures and outputs are in descriptor tables made once (per pass and history parity) instead of pushed
    every frame. The pushes ran through ReShade's small transient ring and overwrote descriptors before the GPU read them, ReShade's
    own overlay font included (broken or red overlay text, an effect that never showed). The depth view has a table of its own, so a
    game that switches depth buffers every frame doesn't fill ReShade's descriptor heap.
  - DirectX 12: the constants are root constant buffers written from the CPU into a ring, instead of `update_buffer_region` (which
    stalled the GPU twice a frame there) and constant buffer views of sizes Direct3D 12 refuses.
  - DirectX 11: one pipeline layout parameter per descriptor type; the mixed one could not be created, so nothing ran.
  - Every dispatch binds everything it uses (mipmap generation resets the bindings).
  - A rebuild waits for the GPU before it releases what earlier frames use; it builds at the size of the target ReShade renders to.
  - The UI mask kernel no longer has the mask as an input while writing it.
  - The overlay tab's title has no character ReShade's font lacks (it showed as "?"); "Last error" clears after a successful build.
  - The kernels get ReShade's `BUFFER_COLOR_SPACE` (the swap chain's color space). An add-on can't read ReShade's own definitions, so
    they always used 1 (SDR) while the effect used the real one: wrong in HDR.
- UI Exclusion tab:
  - A preview of the captured layer (the captured UI alone on a checkerboard, highlighted on the picture, or the mask) and how much of
    the screen it covers, or empty, made by a small kernel only while it is shown; HDR pictures are converted for it.
  - The shader list is in frame order, the last drawn first, instead of ranked by a UI-likeness score (removed).
  - The selected shader's own pixels are captured and shown with how much of the screen they cover, or empty. Blink can be turned off
    (the shader is then captured every frame). The selection follows the shader, not its row.
  - The UI snapshot is no longer taken inside a render pass (Direct3D 12 BeginRenderPass), where a copy isn't allowed; the tab says so.
- The GPU time, the previews and their read backs count the add-on's own effect renders, not presents, so they work whether or not
  ReShade's present event reaches the add-on. Released descriptor tables are freed on the same count.
- When the Optimization Estimation tab or a preview has nothing to show, it says why (the effect does not run and the reason, no
  timestamp queries, timestamps not coming back...). **Copy report** (in all three tabs) copies the add-on's whole state as text and
  writes it to ReShade.log.
- `tests/BindingTest.cpp`: the add-on's ReShade-API code against a mock of ReShade on all three APIs (also in the build workflow).
- `tools/compute-port/compile_addon_kernels.py`: compiles the add-on's built-in kernels (UI mask, UI preview) with fxc, dxc and glslang
  (also in the build workflow).

Tests and tools
- `tests/ParityTest.cpp` (with `tests/fxdump.cpp`, `tests/run_parity.sh`): v2.2 as ReShade runs it against v2.3 Beta as the add-on runs
  it, on Vulkan, on synthetic scenes, frame by frame (results in VERIFICATION.md).
- `tests/CoreTests.cpp`: the manifest, expression and profile code.
- `tools/compute-port/`: the generator and the kernel compile matrix (22 configurations, DXIL and SPIR-V, and fxc cs_5_0 in the
  GitHub build).
- `build_msvc_abi_on_mac.sh` and `addon/CMakeLists.txt` build the new add-on with glslang 16.6.0. The build workflow also compiles every
  kernel with the Windows SDK's fxc and dxc and checks that the generated files are current. The release packs both shaders, the
  manifest, the licence and the third-party notices.
- `THIRD_PARTY_NOTICES.md`: glslang, ReShade, Dear ImGui. `THIRD_PARTY_ADDON_INTEGRATION.md` and `README.md` cover v2.3 Beta.
- Presets are unchanged.

## v2.2

Shader (CRCGI_v2.2.fx, built on v2.1)
- Off-screen canvas:
  - Camera cuts empty it. A one-pixel pass measures the camera once per frame: a 3 x 3 grid of the coarse picture against last frame's
    where the motion says it came from, after one brightness gain for the frame (a flash, an exposure change or a fade don't count). The
    canvas pass checks the result before it reprojects anything, so light from the previous shot never reaches the new one.
  - Canvas Speed Fade (new, 0.5): above about 1.5 % of the screen height per frame the trust shrinks every frame, exponentially with the
    camera's speed, in both memory modes (racing games, fast traversal).
  - Canvas Shadow Memory (new, 0.5): the canvas stores this share of each surface's shadow (1 - its escape visibility) next to its light.
    Rays that pass at or behind a remembered surface count as blocked by it, so the Shadow and the GI near the border don't brighten
    when the occluders leave the screen. It fades with the trust.
  - More precise memory: the distance from the camera is kept in full float (it was a half-float depth) and the depth is rebuilt where
    the point sits now, which is exact after any camera turn (a stored depth went wrong as soon as the camera turned). Light and trust share
    one half-float texture, distance and darkness another (16 bytes per texel instead of 10; the ray reads the 8-byte distance first).
  - Moved as a camera turn: the border's motion is applied as an angle per axis at each texel's own view angle (a shift at the border's
    speed left points 30 % outside the screen trailing by tens of texels), with the camera's mean motion where the border's match is poor.
  - Trust as rays use it is shaped by w^2 (2 - w): almost-forgotten texels fade out instead of lingering at a low weight.
  - CRCGI_CANVAS_MARGIN defaults to 30.
- Rays that leave the canvas (or the screen, with the canvas off) take their light from just outside the screen where they left it: the
  remembered canvas texel next to the border, otherwise the border pixel with its multibounce (the edge's second bounce). The border pixel
  alone used to stand in for what was outside.
- Edge anti-aliasing (new, in the manner of SMAA 1x), the last pass of the frame: silhouette edges from depth (marked by the full-resolution
  geometry pass from the depths it already reads; in inverse depth, so no plane counts however steep), the edge line searched both ways
  (4 to 24 pixels, Silhouette AA Quality, default 0.8), the blend weight computed exactly from the line's length and end shapes, and one
  bilinear read per axis on edge pixels only (every other pixel is left as composited). Silhouette Anti-Aliasing (SMAA) switches it,
  CRCGI_EDGE_AA 0 removes it.
- Shadow: the contact march takes 6 steps per ray instead of 4, over the same Shadow Contact Range (same hit band), and
  CRCGI_CONTACT_BLUR_STEP defaults to 4 (taps 2 contact texels apart), a wider blur for darker contact shadows without grain.
- Textures are named CRCGIV22_*, the technique is CRCGI_v2_2.

Add-on (CRCGI Injector v2.2)
- Version string v2.2. No functional change.

Repository
- The licence moved from the end of README.md to LICENSE.
- Added: the build and release workflows, .gitattributes, .gitignore, VERIFICATION.md, build_output/SHA256SUMS.txt and tools/ (preset
  checks, preset porting, the compile matrix and the property tests). THIRD_PARTY_ADDON_INTEGRATION.md is updated for v2.2.
- tools/check_parity.py checks the README against the shader alone while presets/DEFAULT.ini holds no section for it.
- Presets are unchanged (no v2.2 presets yet).

## v2.1

Not published on its own: v2.2 is built on it and carries all of the changes below (the shader file, its presets and its add-on build
are not in this repository).

Shader (built on v2)
- Near-camera cut-off fixed. Occlusion Tolerance and Occlusion Depth Threshold are absolute linear depths; near the camera they were
  larger than the depth of the geometry itself, so below that depth nothing could ever be blocked (a hard edge on near geometry where the
  GI's shadowing stopped). They are now capped at half the receiver's depth and at Max Hit Thickness times the blocking surface's depth;
  further away they are unchanged.
- Ray depth: both models follow the perspective curve of a straight 3D ray, z = z0 / (1 - d k), relative to the depth the ray starts at.
  The Slope heuristic is rebuilt on it: the curve of a ray at the screen centre, with Ray Depth Slope (now per screen height, the view-plane
  height 2 tan(FOV / 2); 1.15 = 60 degrees) in place of the Field of View, so it does not read the Field of View and keeps its shape in
  games whose field of view keeps changing. The old linear, absolute slope took a ray near the camera out of the depth of everything
  around it within a few texels (no GI there at all). Ray Depth Slope (per texel) is replaced; presets are converted from their own Field
  of View.
- Probes no longer crawl along thin objects. A probe sits on one of five candidate texels of its tile, a solid surface before a thin
  feature before the sky (the fine cascades keep the centre and the coarse ones the median depth among the best). A probe on a pole or a
  branch re-traced from a different surface whenever anything moved; thin features now take their light from the solid probes around them.
  The far-cascade history checks last frame's geometry at the same spot of the tile.
- Temporal accumulation under motion: an uncertain motion match clamps the history to the present frame's noise range (k sigma of the 3 x 3
  neighbourhood, 8 down to 1.25) and lowers its weight at most to half, instead of scaling the weight down to nothing; the far cascades'
  history halves its trust at most. The accumulation keeps running while the camera or a character moves.
- Silhouette-derived thickness: the edge search narrows the step past the edge down to the exact pixel by bisection (it took only powers
  of two), a surface nearer than the tangent plane ends the object too (branches beside or in front of each other), and the estimate is
  blended with last frame's on the same surface.
- Shadow:
  - the contact march runs at half resolution (new default of CRCGI_CONTACT_DIVISOR 2, a secondary divisor of the screen; 0 = the effect
    resolution, 1 = full);
  - it keeps about five frames of history (depth-checked, moved with the motion), copied by the first blur pass;
  - thin features cast no contact shadow (a step on a thin pixel does not occlude) and take none per pixel;
  - the surround the Shadow compares with is built once per contact texel in the blur pass instead of per screen pixel;
  - the escape part keeps 20 % of the light of a fully enclosed spot (35 % before) and goes through the first two a-trous passes only, so
    it is no longer washed out;
  - Shadow Amount goes up to 2.
- Full-resolution geometry (new GeoFull pass): a robust 3 x 3 normal (or the game's) and a thin-feature mark per pixel, 13 reads. It is
  the receiver normal of the upsample (was a 4-tap rebuild per pixel) and of the Shadow, and the thin test of the contact march.
- Off-screen canvas: CRCGI_CANVAS_MARGIN defaults to 35, and Off-Screen Canvas is a choice of Off, Fading memory (as before) and
  Permanent memory (nothing fades until the screen refreshes that place). Presets keep their value (1 = Fading memory).
- Comments and tooltips: cascade numbering in the preprocessor notes, the penumbra layout notes and the Silhouette Angle tooltip corrected.
- Textures are named CRCGIV21_*, the technique is CRCGI_v2_1.

## v2

Shader (CRCGI_v2.fx, built on v1.6)
- Geometry: every effect texel fits a robust plane to the full-resolution depths of a window around it (8 x 8 pixels at divisor 4, was the
  4 x 4 nearest-depth pick plus a separate plane fit and neighbour smoothing). The plane gives the depth at the texel centre (steady when the
  camera or the game's TAA jitter moves by a pixel), the normal, and how thin the feature is: foliage, grass and wires are stored at their own
  pixel, face the camera and are marked thin. Specks (a single depth that nothing else agrees with) are skipped for the next surface.
- Probe tables: one small pass per cascade computes, once per probe, where the probe sits, how far its history can be trusted and the weights
  of its parents (merge) and of its history (far-cascade accumulation). Every texel of a probe (4 to 1024 of them) used to recompute it.
- Multibounce colour runaway in single-coloured rooms is fixed. The colour of the light the GI explains is divided out of a surface's colour
  before it is used as reflectance (von Kries adaptation), the loop reads the unblurred, unshaped accumulated light (was the denoised, shaped
  result), and the bounce shaping (Bounce Saturation, colour filters, bounce curve, Dark Area Boost) is applied to what is shown only. The
  half-desaturation and the extra luminance clamp of the bounce are gone; the 0.9-per-bounce energy guard stays.
- Shadow (was Contact Shadowing): the escape visibility of the two nearest cascades is a shadow source of its own, filtered by the same
  temporal accumulation and a-trous passes as the GI. New Shadow Contact Bias overlaps it with the contact march (0 = escape only, the
  contact passes are skipped; 1 = contact only).
- The contact march runs at the effect resolution (one probe per effect texel; was every screen pixel): new CRCGI_CONTACT_DIVISOR, 0 (the
  default) follows CRCGI_RESOLUTION_DIVISOR, 1 to 6 sets it on its own (1 = full resolution as before). The resolve upsamples it on depth,
  so a pixel only takes the contact shadow of its own surface; the blur taps are at least one contact texel apart. Crevice Light Bounce Bias is now Shadow Amount with the sign turned round (more =
  darker), presets are converted.
- Contact grain: the march reads depth at pixel centres (no filtered in-between depths at silhouettes), its hemisphere follows the cascades'
  normal instead of the per-pixel one, the occupancy ramp covers the depth a step crosses, and thin features (three scales plus the geometry
  pass) take no contact shadow. The contact history option is removed (the march is deterministic).
- Adaptive Ray Count: decided by the geometry only (depth, normal and age of the history), not by the motion match, which follows the image
  noise; "save on stable ones" saves where the history is settled instead of boosting almost everywhere.
- Off-screen canvas as a radiance cache: it keeps the light with its multibounce, and an uncertain motion match costs at most a tenth of the
  trust per frame (it compounded the whole motion penalty every frame).
- Game material: Use Game Material (reflectivity) If Provided is offered (metals receive and hand on less GI), with a debug view.
- Fewer passes and less data: the history copies are written by the last a-trous pass and by the nearest cascade (2 copy passes removed);
  geometry split into a 4-byte depth and an 8-byte normal/depth/thickness texture; history geometry, probe averages and the depth pyramid in
  half precision; Luma reads a quarter of the taps; the upsample uses a 4-tap normal; the Shadow resolve reads the surface brightness at
  cascade resolution instead of 16 full-resolution taps.
- Settings removed (now automatic): Smoothed Normals, Normal Smoothing Radius, Normal Smoothing Edge Stop, Depth Downsample, Adaptive: Extra
  Rays, Contact Frames Accumulated, Contact Depth Tolerance. The Redundancy section is gone.
- Defaults: every strength, intensity and bias at 1 or at half its range. At 1: GI Intensity, Energy Carry, Emitter Boost, Shadow Amount,
  Shadow Contact Depth Bias, Bounce Saturation, Screen Edge Extension, Dark Surfaces Block Rays and Foreground-to-Background Block. At half:
  Shadow Contact Bias, Blue and Orange Light Filter, Surface Albedo Response, Fade With Receiver Distance and Facing Check Bias 0.5
  (Temperature Strength and Denoise Blur Strength already sit at half their range). Ray Jitter Accumulation, Far Cascades: Jitter and Ray
  Start Jitter 0.4; Convert Tonemapper, Sky Light, HDR Light Pickup, Relit Pickup and Dark Area Boost off. Caps, limits, thresholds and
  tolerances as in v1.6. CRCGI_CASCADES 5, CRCGI_RESOLUTION_DIVISOR 4, CRCGI_CONTACT_DIVISOR 0 (the effect resolution).
- Textures are named CRCGIV2_*, the technique is CRCGI_v2.

Add-on (CRCGI Injector v2)
- The material feed is offered in the overlay (channel and meaning in the G-Buffer tab).
- After a shader update the saved techniques (which name the old file) no longer leave Force render with nothing to render: when none of
  them is loaded, the CRCGI technique is picked again.
- The version is shown in the Build line and written to the log. The notes about asynchronous compute are removed.

Presets
- v2 presets for every game folder ("bright" and "subtle" as before) and DEFAULT.ini. Tuned values are kept; values a preset left at its
  shader's default, and the settings whose meaning changed with the filtering stack (denoise, jitter, adaptive rays, light guard), take the
  v2 defaults, so the presets sit closer to v1.6. tools/port_preset.py --follow-defaults does this.
  (Author note: Presets that were generated by AI are named untested and are rough ports, others are mine)

## v1.6

Shader (CRCGI_v1.6.fx), from the notes in the file
- Temporal accumulation runs on the raw gather (with luminance moments, so every pixel has a stable variance), the history is kept before
  the blur, and the light-change test is variance-aware.
- The 7-tap cross blur is replaced by a variance-guided a-trous filter (5 x 5 taps, spacing doubling per pass); Denoise Iterations and
  Denoise Blur Strength replace Denoise Kernel Radius.
- Ray jitter is scaled by each pixel's history confidence and cycles every 16 frames.
- Cascade geometry in 32-bit float; normals rebuilt by a robust plane fit (5 x 5 taps, two rounds of residual-weighted least squares).
- Chroma-aware motion (YCoCg pyramid, box-filtered over the cascade footprint).
- Adaptive Ray Count decides from the weakest of four signals.
- Contact shadows: one pass (optional history), their own 2-pass blur, and they fade out on thin geometry.
- The per-cascade history copies are one multi-target pass; the a-trous chain is 5 passes.
- Rarely needed sliders moved to a Redundancy section. CRCGI_RESOLUTION_DIVISOR defaults to 4.

## v1.5

Shader (CRCGI_v1.5.fx)
- Temporal accumulation: history age and history reliability are kept apart. The blend still takes every check of the frame (motion match,
  surface agreement, light change), but the age only restarts on a real disocclusion or light change. Steady camera movement with an
  uncertain motion match no longer keeps the GI young and noisy, new areas and switched-on lights still clean up within a few frames.
- Directional sampling: 3 rays per cell (the default) sit on an even lattice centred on the cell instead of three of the four quadrant
  centres (one quadrant was never sampled and every cell's mean direction leaned to one corner). With Ray Jitter Accumulation the pattern
  moves around the whole cell every frame for 1 to 3 rays, so the cell is fully covered within a few frames. 4 rays are unchanged.
- Adaptive Ray Count: a history that is still young counts as partly lost, so newly revealed areas keep their extra rays until the
  accumulation has caught up, and "save on stable ones" only saves where the history is mature.
- Contact Shadowing, Crevice Light Bounce Bias below 0: the cascades' own visibility joins the contact visibility (bilinear, never below
  35%, mixed at 45%), the surroundings count three quarters as open air so medium-range occlusion is kept, and the contact factor darkens
  the game's image at 65% before the GI is added (still through the ui preservation and the output encoding). 0 and above are unchanged.
- No new settings, no changed defaults, ranges or meanings, no new passes or textures. Every setting keeps its name, so presets of every
  version port to CRCGI_v1.5.fx unchanged (tools/port_preset.py or tools/retarget_preset.py).

Add-on (CRCGI Injector v1.5)
- G-buffer data no longer drops out when the camera turns. A layer's identity no longer includes the shader of its first draw (that changed
  with what the camera saw), and feeds follow a layer's layout (target count, formats, screen-relative sizes, depth) instead of one
  binding, so a texture whose address changes and changes back is still found.
- Normals, albedo, motion and material are captured at the end of a write run (all consecutive intervals drawing into the texture with that
  layout), so a G-buffer drawn in several intervals is captured complete. Later runs only replace the copy if they continue it or draw
  more, so unrelated passes reusing the memory still can't overwrite it. HDR scene light and finished frame stay interval-exact.
- The last interval of a command list is captured too (lists closed right after the G-buffer pass were missed).
- Driven shader switches are set where the textures are bound, never stay on while a texture is unbound, and come on after 3 delivered
  frames in a row: no flicker between game data and the shader's own estimate. Albedo and material bridge short capture gaps (8 frames).
- Shared target listings: feeds assigned from a layer are saved as the layer's layout, so they are found again at other resolutions.
  Feeds assigned from a layer by an older add-on need to be assigned once more (written to the ReShade log).

Presets
- Batman Arkham Knight and Promotional Atmosphere Lighting Mod: the v1.2 presets are regenerated as complete files (every setting, in the
  form ReShade saves them, v1.1 values). New v1.5 presets: "bright" (the v1.1 tuning) for both, "subtle" (the Better Changes Vanilla
  Lighting Mod tuning) for Promotional Atmosphere Lighting Mod and Better Changes Vanilla Lighting Mod.
- tools/check_presets.py checks every preset against its shader, tools/port_preset.py ports a preset to the newest shader.

Build
- Release and build workflows run on windows-2022 and check every preset.

## v1.2

Shader (CRCGI_v1.2.fx)
- Temporal stability: every pixel of the blended GI now carries a history age. A newly revealed surface takes 1/2, 1/3, ... of each new frame
  and settles in a few frames (it used to keep its first noisy frame at full weight), a clearly rejected history starts again, and once the age
  is full the blend is exactly what it was, so a steady picture looks the same.
- Temporal reprojection: the history is read from the four texels around the reprojected position, each weighted by depth and normal
  agreement (no light crossing from another surface), and the far-cascade history weights its four probes the same way.
- Motion estimation: candidates are also scored by the depth of the surface they land on, near-ties between far apart candidates lower the
  match confidence a little, and the previous frame is read once per search window instead of five times per candidate (cheaper, same result).
- The motion passes (and the luminance they read) are skipped when nothing uses the motion estimate.
- New: Use Game Finished Frame If Provided (Game Integration). The effect works on the game's finished 3D image from the add-on and adds its
  light to the final image only where the final image still shows it, so ui and fog stay as the game drew them.

Add-on (CRCGI Injector v1.2)
- The effect is no longer rendered at a layer to keep the ui out. It runs at the end of the frame and the new Finished frame feed leaves the ui
  and fog alone. Forcing the effect into the frame is still there, as a separate advanced option (Options > Force render, role "Force render here").
- Auto-setup and auto-detect are removed. The profiler suggests (score bars per feed, best candidate marked) and you assign.
- The layer list only shows layers drawn every frame (switchable), empty draws and clear-only bindings no longer create layers, and layers not
  drawn for 10 seconds are dropped.
- Fixed: feeds flashing when the game reuses texture memory later in the frame (a texture is captured only at its main binding, one binding per frame).
- Fixed: profiler snapshot frame check (off by one), layer key drift when a command list is reused or recorded in another order, and the frame
  counter read across threads (now atomic).
- Fixed: Direct3D 12 copies are never made at barriers (split barrier hazard) and, inside a render pass, are made right after it ends.
- Hooks: indirect draws, compute dispatches (with the bound UAVs on D3D10/11) and clears are watched; draws that draw nothing are ignored.
- Profiler scoring: plain RGBA8 and R11G11B10 albedo, HDR in dark scenes, four-channel motion vectors, and a finished-frame score.
- Depth views for D24S8 and D32S8 depth buffers.
- Layout: lists are cards and score bars stack vertically, everything scales with the window width.
- Sharing: Options > Share exports and imports a target listing (crcgi_targets_<game>.ini) that is found again at other screen resolutions.
- Honest note: It is still very very buggy and idk how to fix it tbh

## v1.1

Improved temporal stability. It is now geometry aware and normal aware, should look considerably more coherent during movement.
Removed 4C from file name (stood for 4 cascades, I used different files for different cascade amounts during development)
Removed pre-release screenshots
Changes will not be reflected in the documentation because they are minor, really

## v1.0.0

Initial release.

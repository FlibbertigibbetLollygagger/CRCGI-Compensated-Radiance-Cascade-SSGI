# Tooling

Every script and tool in the repository, what it is for, what it reads and writes, and how to run it. All Python tools run with Python 3 and the standard library only, from the repository root.

The rule behind the layout: the rendering is changed in one place, `tools/compute-port/source/CRCGI_v3.source.fx`. Everything in `Pixel Shaders/` and `Compute Shader/` except the add-on binaries is generated from it, and the build workflow fails when a generated file is not what the tools make from the source.

| Tool | Role | Writes |
|---|---|---|
| `tools/compute-port/port_v3.py` | builds both CRCGI builds from the source | `Pixel Shaders/CRCGI_v3.fx`, `Compute Shader/CRCGI_v3.fx`, `Compute Shader/CRCGI_v3.hlsl`, `Compute Shader/CRCGI_v3.compute.ini` |
| `tools/ctao/make_ctao.py` | builds CTAO, the shadowing alone | `Pixel Shaders/CTAO.fx` |
| `tools/tonemapper/make_tonemapper.py` | builds the tonemapper conversion alone | `Pixel Shaders/CRCGI_Tonemapper.fx` |
| `tools/compute-port/compile_kernels.py` | compiles every kernel for every target over a matrix of configurations | nothing (a report) |
| `tools/compute-port/compile_addon_kernels.py` | compiles the kernels built into the add-on | nothing (a report) |
| `tools/compute-port/kernel_costs.py` | static cost of kernels (DXIL instructions, samples, transcendentals), before and after a change | a JSON file with `--save` |
| `tools/preset_to_v3.py` | converts a 2.9 preset into a complete v3 preset | the output preset |
| `tools/check_presets.py` | checks every v3 preset against the effect | nothing (a report; exit code 1 on a problem) |
| `tests/CoreTests.cpp` | unit tests of the add-on's portable code | nothing (a report) |
| `tests/BindingTest.cpp` | the add-on's compute device against a mock of ReShade, on all four APIs | nothing (a report) |
| `.github/workflows/build.yml`, `release.yml` | continuous build and release packaging | build artifacts, the release zip |

---

## The generator: `tools/compute-port/port_v3.py`

```sh
python3 tools/compute-port/port_v3.py
```

It reads the source, the whole effect as one ReShade FX file in which every pass is a pixel shader, and writes:

- **`Pixel Shaders/CRCGI_v3.fx`**: the source with its release header and technique, and its menu levels applied (see `settings.py`).
- **`Compute Shader/CRCGI_v3.hlsl`**: every pass except the composite and the edge anti-aliasing, as compute kernels.
- **`Compute Shader/CRCGI_v3.compute.ini`**: the manifest the add-on runs them from: the preprocessor definitions and their defaults, the derived size macros, the settings in constant-buffer order with their defaults, every texture with its register, size, format, mips, semantic and history pair, and every pass with its kernel, dispatch size, read list, outputs and conditions.
- **`Compute Shader/CRCGI_v3.fx`**: the thin effect: the settings (with the same menu levels), the composite reading the add-on's result, the edge anti-aliasing, and one `def_<NAME>` annotation per definition for the add-on's definition check.

The port is mechanical: a kernel runs the pass's own function once per texel of its render targets at the texel centre and stores what it returned. Explicit-level samples become `SampleLevel` with the sampler's filter; helpers that take samplers are specialised per call; `discard` becomes "write nothing" (including discards inside functions made by macros, and leaving outputs that only exist under an `#if` alone); history copies become swapped texture pairs; the 144-point reductions are spread over 144 threads; excluded UI is kept from emitting light. Kernel-level speed changes are applied by the helper modules below, each behind its own preprocessor switch. The module fuses (GI Intensity 0, Shadow Amount 0 and the others) become pass conditions, so the add-on does not dispatch passes of a module that is off.

Before writing anything it checks that every compiled-switch default listed in the add-on's Optimization Helper (`addon/UI/OverlayUI.cpp`) is the same as the source's `#define`, so the defaults live in one place. It stops with a message naming the problem if anything it expects in the source has changed shape.

Its helper modules:

| Module | Does |
|---|---|
| `fxsource.py` | reads the structure of the source: declarations, uniforms, function spans, preprocessor conditions; `replace_once`, `edit_function` |
| `settings.py` | the menu levels: which settings are basic, (ADV) or (EXPERT), the hidden flags and section tags; tooltip wrapping |
| `optimize.py` | Prep's depth window in group-shared memory; the contact march's half direction set (Shadow Checkerboarding) |
| `fused_passes.py` | the tiled full-resolution geometry, the fused depth pyramid, the fused nearest-probe average |
| `filter_tiling.py` | group-shared luminance and depth for the motion search, shared inputs for the first two denoise passes |
| `probe_sharing.py` | one probe frame and four parent frames per probe group in group-shared memory |
| `cascade_storage.py` | per-level cascade texture sizes and the lookups that follow them |
| `tone_search.py` | the parallel tone curve bisection |
| `edge_tiles.py` | the tile mask written by the geometry pass and read by the edge blend |
| `manifest_py.py` | a Python reader of manifests with the add-on's expression rules, for the other tools |

## CTAO: `tools/ctao/make_ctao.py`

```sh
python3 tools/ctao/make_ctao.py [output folder]
```

Builds `CTAO.fx` (into `Pixel Shaders/` without an argument): CRCGI's shadowing as one plain effect, no add-on and no GI. It takes everything from the CRCGI source by following what the shadow passes use (the geometry, the motion estimate, the field-of-view estimate, the bitmask, the march, the filters, the resolve), so a change to CRCGI's shadow reaches CTAO by running this again. What it writes itself: the geometry pass without the light pickup, the copies of last frame's textures (a plain effect has no swapped pairs), the composite with Image Darkening, the debug views, and the GI's settings the borrowed code reads, fixed at CRCGI's values. It rewrites the tooltips that speak of the GI and stops if one is left. Textures are renamed `CTAO_*`, so CTAO and CRCGI do not share textures.

## Tonemapper conversion: `tools/tonemapper/make_tonemapper.py`

```sh
python3 tools/tonemapper/make_tonemapper.py [output folder]
```

Builds `CRCGI_Tonemapper.fx` (into `Pixel Shaders/` without an argument): the tonemapper conversion alone. It follows what the conversion uses in the source (the state pass with the mid-grey bisection, every forward curve and its inverse, the HDR decode and encode, the dither) with the same dependency closure as the CTAO tool, keeps the conversion's settings, fixes the conversion on, and passes HDR output through. Textures are renamed `CRCGITM_*`. It stops if the conversion no longer reads one of the settings it shows, if it would need one of CRCGI's preprocessor settings, or if a tooltip still speaks of the GI.

## Kernel checks: `tools/compute-port/compile_kernels.py`

```sh
python3 tools/compute-port/compile_kernels.py --dxc PATH --fxc PATH --glslang PATH --spirv-val PATH [--configs a,b] [--jobs N]
```

Compiles every kernel of `Compute Shader/CRCGI_v3.hlsl` for each target it has a compiler for, over a matrix of 28 configurations (every divisor, cascade count and base tile, every optimization switch, the canvas off, every secondary and contact divisor, both shadow filters, the edge anti-aliasing off, HDR scRGB and PQ, several resolutions, ReShade's depth flags). The kernel list of each configuration comes from the manifest's pass conditions; a pass whose condition depends on a setting is compiled in every configuration. Targets:

| Target | Checks |
|---|---|
| `dxil-sm60-w0`, `dxil-sm60-w1` | DXC, `cs_6_0`, without and with wave intrinsics (Direct3D 12) |
| `spirv-glslang` | glslang, Vulkan 1.1, as the add-on compiles on Vulkan, then `spirv-val` |
| `spirv-dxc` | DXC to SPIR-V, then `spirv-val` |
| `dxbc-cs50` | fxc `cs_5_0` (Direct3D 11, and Direct3D 12 without `dxcompiler.dll`) |
| `dxbc-cs40` | `DX10_CS4_COMPAT` must stop at the file's `#error` |
| `divisor-refusal` | invalid divisors must stop at their `#error` |

Every compiler diagnostic counts; the summary reports failures and warnings separately. fxc reports "potentially uninitialized variable" warnings (X4000) on functions that return from inside if-chains; they are known and harmless, and the DXC and glslang builds have none.

## Add-on kernels: `tools/compute-port/compile_addon_kernels.py`

```sh
python3 tools/compute-port/compile_addon_kernels.py [--fxc PATH] [--dxc PATH] [--glslang PATH --spirv-val PATH]
```

Compiles the kernels compiled into the add-on itself (`addon/UIExclusion/MaskKernel.hpp`): the UI mask, both UI previews for every colour space, and the For Nerds tab's pass inspector, the way the add-on compiles them (with its register shifts for SPIR-V). Warnings count as failures.

## Kernel cost: `tools/compute-port/kernel_costs.py`

```sh
python3 tools/compute-port/kernel_costs.py --dxc PATH [--kernels CS_Prep,CS_Contact | all] [--define NAME=VALUE ...] --save before.json
# change the source, run port_v3.py, then
python3 tools/compute-port/kernel_costs.py --dxc PATH [--kernels ...] --compare before.json
```

Compiles kernels with DXC (`cs_6_0`) and counts, from the DXIL, the instructions, the texture samples (in all and inside loops) and the transcendental operations each thread executes. It runs no scene; it is the quick way to see what a change costs before measuring it in a game.

## Presets: `tools/preset_to_v3.py` and `tools/check_presets.py`

```sh
python3 tools/preset_to_v3.py <source.ini> <output.ini>
python3 tools/check_presets.py
```

`preset_to_v3.py` converts a preset saved by ReShade for the 2.9 effect (or a bare list of settings) into a complete v3 preset: the technique line and section are renamed, every v3 setting is written (the source's value, or v3's default where the source has none), values outside a slider's range are clamped, settings v3 no longer has are dropped, Debug View numbers are moved for the removed view, and preprocessor definitions the add-on sets itself or that are always on are dropped. It reports every change it made. The Witcher 3 PALM preset was made from its reference tuning with it.

`check_presets.py` checks every preset with a `[CRCGI_v3.fx]` section against `Pixel Shaders/CRCGI_v3.fx`: the technique line, every setting present, none unknown, every value valid. Presets of older versions are listed and skipped.

## Tests: `tests/`

`tests/CoreTests.cpp` tests the add-on's portable code: the expression evaluator, the manifest loader and resolver, the API translation and DXVK detection logic, and the profile and optimization preset storage.

```sh
c++ -std=c++20 tests/CoreTests.cpp addon/Core/ExprEval.cpp addon/Core/ApiTranslation.cpp addon/Manifest/ManifestLoader.cpp \
    addon/UIExclusion/ProfileStorage.cpp -o coretests && ./coretests
```

`tests/BindingTest.cpp` runs the add-on's real compute device against a mock of ReShade's add-on API (`tests/mock/`) with the real manifest and effect: builds and frames on Direct3D 11, Direct3D 12, Vulkan and OpenGL, every switch on, the depth buffer switching every frame, grouped passes, fog layers, no present event, Performance Mode, and the preprocessor definition scopes (the divisor set in the effect, the preset or globally must reach the kernels, and a mismatch must be refused). `tests/mock/gen_stubs.py` regenerates `Stubs.hpp` from a ReShade checkout's headers.

```sh
cl /std:c++20 /EHsc /I tests/mock /I <reshade>/include /I <reshade>/deps/imgui tests/BindingTest.cpp addon/Compute/ComputeDevice.cpp \
   addon/UIExclusion/ShaderTracker.cpp addon/UIExclusion/ProfileStorage.cpp addon/Manifest/ManifestLoader.cpp addon/Core/ApiTranslation.cpp \
   addon/Core/ExprEval.cpp tests/mock/MockShaderCompiler.cpp
BindingTest <repository root>
```

## Workflows: `.github/workflows/`

`build.yml` runs on every push and pull request: it regenerates every generated file and fails on any difference, checks the presets, runs the unit and binding tests, compiles every kernel with fxc and DXC over the configuration matrix and the add-on's own kernels, and builds the add-on for 64 and 32 bits against the pinned ReShade revision. `release.yml` runs on a version tag: it builds both add-ons and packs the pixel-shader effects, the compute build, the v3 presets, the readme, the docs and the licence into one zip attached to a GitHub release.

## Building the add-on

See [integration.md](integration.md#7-building-the-add-on).

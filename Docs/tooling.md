# Building CRCGI v4.0

Run commands from the repository root. Generation and release checks use Python 3.10+ and its standard library. The portable tests need a C++20 compiler. The local driver does not contact GitHub.

## Generate and verify

```powershell
python tools/build.py generate
python tools/build.py check
python tools/build.py test
```

1. Edit `tools/compute-port/source/01_preprocessor.fxh` through `47_technique.fxh`. The files are joined in lexical order. The first 13 cover definitions and controls. Stages 14–25 define resources, common helpers, tracing and probes. Stages 26–39 handle sky, canvas, motion, geometry and GI. Stages 40–44 contain occlusion. Stages 45–47 handle edges, composite and the pixel technique.
2. Generate writes the main compute trio, pixel entry and six ordered headers, plus the two standalone effects. Keep all seven pixel files together. ReShade compiles one technique with shared uniforms. The camera solve uses loop hints to reduce forced expansion. Include boundaries alone do not provide independent compile caches.
3. Check rebuilds in a temporary directory, compares all 12 files and runs `tests/ReleaseChecks.py`. It checks the reference digest, tier values, gate combinations, diagnostics coverage, module ordering and standalone targets. A stale file fails the comparison. Review drift before removing a stale file. Update the digest only for an intentional change to the full sorted JSON mapping of UniformDefaults.
4. Test uses cl in a Visual Studio Developer Command Prompt or CXX / c++ elsewhere. It builds in temporary storage and exercises expressions, packing, the actual release manifest, invalid fixtures, depth decoding and profile storage. Run Check and Test on an untouched archive before editing to establish a baseline.

## Offline Windows add-ons

Use Visual Studio 2022 with Desktop development with C++, Windows SDK, CMake 3.20 or later and a matching ReShade source tree. The workflow reference is `dc744a0c73d8a0b98e99e88199b9b341f0830833`. Include ReShade's matching `deps/imgui` and `examples/utils/state_tracking.cpp`. A bare source ZIP with empty submodules will fail. For compute, provide glslang 16.6.0 and SPIRV-Cross vulkan-sdk-1.4.321.0 source directories. Each must contain CMakeLists.txt. Third-party sources and binaries are separate from this source package.

From an x64 Developer Command Prompt, adjust the dependency paths below.

```bat
python tools/build.py bindings --reshade C:\deps\reshade
python tools/build.py addons --reshade C:\deps\reshade --glslang C:\deps\glslang --spirv-cross C:\deps\SPIRV-Cross --arch both
```

For the optional pixel add-on alone use the following command.

```bat
python tools/build.py addons --pixel-only --reshade C:\deps\reshade --arch x64
```

Bindings regenerates API stubs in temporary storage and runs the real compute device against mock ReShade interfaces. Remove any older generated `tests/mock/Stubs.hpp` from a prior manual build so it cannot take precedence. The mock checks bindings, dispatch and state. It cannot certify rendering.

The driver selects a Visual Studio generator, enables disconnected FetchContent and supplies the local source overrides. Outputs are `build/x64/Release/*.addon64` and `build/Win32/Release/*.addon32`. Select the architecture matching the game process. For a fresh configure after changing a dependency, move the corresponding build directory aside. For a standalone CMake configure, use `-DRESHADE_DIR=...`, `-DFETCHCONTENT_FULLY_DISCONNECTED=ON`, `-DFETCHCONTENT_SOURCE_DIR_GLSLANG=...` and `-DFETCHCONTENT_SOURCE_DIR_SPIRV_CROSS=...`. Pixel alone takes `-DCRCGI_BUILD_COMPUTE=OFF`.

## Generator internals

`tools/compute-port/port.py` emits `Compute Shader/CRCGI_v4_0.fx`, its `.hlsl` and `.compute.ini` companions, and the pixel build. `tools/ctao/make_ctao.py` selects motion, geometry and occlusion dependencies, trims Prep to two outputs and writes `Standalone Bits/CTAO.fx`. `tools/tonemapper/make_tonemapper.py` isolates conversion into `Standalone Bits/CRCGI_Tonemapper.fx`. Both standalone generators accept an output directory.

The port is mechanical: a kernel runs the pass's own function once per texel of its render targets at the texel centre and stores what it returned. Explicit-level samples become `SampleLevel` with the sampler's filter; helpers that take samplers are specialised per call; `discard` becomes "write nothing" (including discards inside functions made by macros, and leaving outputs that only exist under an `#if` alone); history copies become swapped texture pairs; the 144-point reductions (LumStats, CamMotion) are spread over 144 threads by hand-written kernels that give the same values as the pixel passes; excluded UI is kept from emitting light. Kernel-level speed changes are applied by the helper modules below, each behind its own preprocessor switch. The module fuses (GI Intensity 0, Occlusion Amount 0 and the others) become pass conditions, so the add-on does not dispatch passes of a module that is off.

Before writing anything it checks that every compiled-switch default listed in the add-on's Optimization Helper (`addon/UI/TabOptimization.cpp`) is the same as the source's `#define`, so the defaults live in one place. It stops with a message naming the problem if anything it expects in the source has changed shape.

Its helper modules:

| Module | Does |
|---|---|
| `fxsource.py` | reads the structure of the source: declarations, uniforms, function spans, preprocessor conditions; `replace_once`, `edit_function` |
| `settings.py` | the menu levels (the User Control Level): which settings are basic, (ADV) or (EXPERT), the hidden flags and section tags; tooltip wrapping. A setting in none of the three lists stops the generator. |
| `optimize.py` | Prep's depth window in group-shared memory |
| `fused_passes.py` | the tiled full-resolution geometry (a 20 x 20 depth tile per group: 8 x 8 stored texels at half resolution plus the apron), the fused depth pyramid, the fused nearest-probe average |
| `filter_tiling.py` | group-shared luminance and depth for the motion search, shared inputs for the first two denoise passes |
| `probe_sharing.py` | one probe frame and four parent frames per probe group in group-shared memory |
| `cascade_storage.py` | per-level cascade texture sizes and the lookups that follow them |
| `edge_tiles.py` | the tile mask written by the geometry pass and read by the edge blend |
| `manifest_py.py` | a Python reader of manifests with the add-on's expression rules, for the other tools |
| `pixel_modules.py` | partitions the generated pixel build and writes its include list in execution order |

## Compiler checks

Use full paths if the Windows SDK compilers are outside PATH.

```bat
python tools/compute-port/compile_kernels.py --fxc fxc.exe --dxc dxc.exe --warnings-ok
python tools/compute-port/compile_addon_kernels.py --fxc fxc.exe --dxc dxc.exe
```

The effect matrix has 46 configurations. Narrow it with `--configs default,unfused` for iteration. Run the complete matrix before release. Supply `--glslang PATH --spirv-val PATH` together for the Vulkan tools. The embedded set includes a mask, an inspector and two preview variants across five color spaces. Check warnings separately when using `--warnings-ok`.

| Target | Checks |
|---|---|
| `dxil-sm60-w0`, `dxil-sm60-w1` | DXC, `cs_6_0`, without and with wave intrinsics (Direct3D 12) |
| `spirv-glslang` | glslang, Vulkan 1.1, as the add-on compiles on Vulkan, then `spirv-val` |
| `spirv-dxc` | DXC to SPIR-V, then `spirv-val` |
| `dxbc-cs50` | fxc `cs_5_0` (Direct3D 11, and Direct3D 12 without `dxcompiler.dll`) |
| `dxbc-cs40` | `DX10_CS4_COMPAT` must stop at the file's `#error` |
| `divisor-refusal` | invalid divisors must stop at their `#error` |

The optional Linux front-end check `python tools/compute-port/check_shaderc.py` uses a local libshaderc with HLSL enabled. It targets Vulkan 1.1 with wave operations and typed UAV definitions. Pass space-separated configuration names for a subset. This check is independent of Microsoft's compilers and the add-on's pinned glslang build.

## Kernel cost: `tools/compute-port/kernel_costs.py`

```sh
python3 tools/compute-port/kernel_costs.py --dxc PATH [--kernels CS_Prep,CS_Contact | all] [--define NAME=VALUE ...] --save before.json
# change the source, run port.py, then
python3 tools/compute-port/kernel_costs.py --dxc PATH [--kernels ...] --compare before.json
```

Compiles kernels with DXC (`cs_6_0`) and counts, from the DXIL, the instructions, the texture samples (in all and inside loops) and the transcendental operations each thread executes. It runs no scene; it is the quick way to see what a change costs before measuring it in a game.

## Workflows

`build.yml` runs generation checks, Windows core and binding tests, FXC/DXC kernel checks and both x64 and x86 add-on builds. The optional ReShade input accepts a tag or commit. `release.yml` builds the pinned version for both architectures, verifies generated files and packages both add-ons, six includes, the entry effect, compute files, standalone effects, notices, docs and SHA256SUMS. A manual dispatch keeps an artifact. A version tag can publish a release. Review all Build jobs and the [runtime checklist](validation.md) before tagging. A source archive alone contains no new Windows binaries.

## Optional pixel smoke test

Run `python tools/compute-port/check_pixel_hlsl.py` on Linux with cpp and libshaderc installed. It preprocesses the four effect entries, checks target names, substitutes HLSL texture objects and stand-ins for ReShade facilities, strips FX annotations and compiles the referenced fragment functions. The second configuration exercises six cascades, no canvas or secondary map, full contact resolution, disabled edge AA and PQ. This tests function bodies and inclusion order. ReShade must still check annotations, actual depth sampling, sampler state, resource bindings and technique execution.

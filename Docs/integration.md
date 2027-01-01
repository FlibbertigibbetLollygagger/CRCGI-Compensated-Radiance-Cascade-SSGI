# Integrating the compute add-on, and porting an effect to it

The CRCGI Compute Offload add-on runs compute kernels for a ReShade effect. It is not specific to CRCGI: any effect described by a `*.compute.ini` manifest and an HLSL file of kernels can use it, without writing any C++. This guide explains how the add-on works inside, what it gives an effect, the manifest format, the conventions a kernel must follow, how CRCGI's own multi-pass effect was ported, and how to port yours. It is written for someone who wants to adapt or study the pipeline; [documentation.md](documentation.md) describes what CRCGI itself computes.

---

## 1. What the add-on does

A ReShade effect is a list of pixel-shader passes. Every pass is a full-screen draw: it cannot share data between neighbouring pixels, cannot write more than eight render targets, cannot skip itself without a draw, and pays a render-target barrier between passes that do not depend on each other. Compute shaders can do all of that, but ReShade's effect language has only limited compute support and none on Direct3D 9 and 10.

The add-on fills the gap from outside the effect. Right before the effect's technique renders, it dispatches the manifest's kernels on the game's own command list, into textures it creates and owns, and binds some of those textures to the effect by semantic so the effect's remaining pixel-shader passes can read them. The effect keeps its settings (the add-on reads their values every frame), and usually a composite pass that blends the result into the picture.

| API | Kernel compiler | Notes |
|---|---|---|
| Direct3D 11 | `d3dcompiler_47.dll` (part of Windows), `cs_5_0` DXBC | the driver orders dispatches itself; barriers are no-ops |
| Direct3D 12 | `dxcompiler.dll` and `dxil.dll` next to the add-on: `cs_6_0` DXIL with wave intrinsics; otherwise `cs_5_0` DXBC | root constant buffers, descriptor tables allocated once |
| Vulkan | glslang, built in: SPIR-V 1.3 (Vulkan 1.1) with wave intrinsics | Direct3D 8, 9 and 10 games through DXVK should take this path, but that is not tested |
| OpenGL 4.3 and newer | glslang to SPIR-V, then SPIRV-Cross (built in) to GLSL 4.30 | combined texture units, see [Registers](#registers) |
| Direct3D 9 and 10 | none | ReShade has no compute there; the effect shows its own error. DXVK (Vulkan) is the way around it, untested. |

Compiled kernels are cached on disk (`%TEMP%\CRCGI_ComputeCache`, or `CRCGI_ComputeCache` next to the add-on when the temporary folder cannot be written, as in some Wine prefixes) by a hash of the source, the entry point, the definitions and the target, so a reload with unchanged definitions loads instead of compiling. Definitions that only change the effect's menu (`CRCGI_ADVANCED_SETTINGS`, `CRCGI_EXPERT_MODE`) are left out of the hash. Kernels are compiled in parallel, on one thread per core up to eight, and only as many as the free address space allows (one to three in a 32-bit game). Under Wine and Proton, detected by `wine_get_version` in `ntdll.dll`, it uses at most four threads (two in a 32-bit game), because memory reports there are less reliable. glslang's process-wide initialisation is shared under one lock and reference count, so builds on several threads (or a background precompile) never initialise or finalise it at the same time.

### The modules

| Module | Source | Does |
|---|---|---|
| Entry and events | `addon/Main.cpp` | registers the ReShade events and routes them |
| Compute device | `addon/Compute/ComputeDevice.*` | loads manifests, builds (kernels, textures, pipelines), runs the passes every frame, timing, the UI preview, the For Nerds inspector |
| Shader compiler | `addon/Compute/ShaderCompiler.*` | one compiler per API target, the disk cache, the constant-buffer layout check |
| Manifest loader | `addon/Manifest/ManifestLoader.*` | parses and validates manifests, resolves sizes, dispatches and conditions |
| Expressions | `addon/Core/ExprEval.*` | the C-like expression evaluator of sizes and conditions |
| Paths and definitions | `addon/Core/Paths.hpp`, `addon/Core/EffectDefinitions.hpp` | the add-on's folder, the kernel cache folder with its fallback; reading a definition the way ReShade resolves it |
| Depth check | `addon/Core/DepthPolarity.*` | reads the screen statistics back, decides whether the depth is reversed or upside down, offers the fix |
| API translation | `addon/Core/ApiTranslation.*` | detects the game's own API and DXVK (by reading the loaded modules, every page checked before it is read) |
| Shader Exclusion | `addon/UIExclusion/*` | shader hashes, the UI mask kernel, frame generation detection, per-game profiles |
| Overlay | `addon/UI/*` | `OverlayUI.cpp` (the page and the fullscreen view) and one file per tab: `TabUIExclusion.cpp`, `TabOptimization.cpp` (with `QualitySettings.*`), `TabDiagnostics.cpp`, `TabNerds.cpp`; `Widgets.hpp` holds the shared previews and help markers |
| Pixel add-on | `addon/Pixel/*` | the optional add-on for the pixel-shader effects (below) |

### The ReShade events it uses

| Event | Used for |
|---|---|
| `init_device`, `destroy_device` | choosing the API path, the compiler, the pipeline layout |
| `init_effect_runtime`, `destroy_effect_runtime`, `reshade_reloaded_effects` | loading manifests, building after every effect reload, binding semantics |
| `reshade_begin_effects` | running a manifest whose technique is the first enabled one |
| `reshade_render_technique` | running a manifest right after the enabled technique in front of its own |
| `reshade_finish_effects`, `reshade_present`, `present` | closing the frame's timing, the frame generation guard, the swap chain's colour space |
| `bind_pipeline`, `bind_render_targets_and_depth_stencil`, `begin_render_pass`, `end_render_pass`, `draw`, `draw_indexed`, `draw_or_dispatch_indirect`, `clear_depth_stencil_view`, `init_pipeline`, `destroy_pipeline`, command list init and destroy | the Shader Exclusion's shader tracking and captures, and telling rendered frames from generated ones |
| `reshade_overlay` | the add-on's page in ReShade's overlay; it fires every frame, also with the overlay closed, so the For Nerds fullscreen view is drawn from it |

---

### Add-on features

Load one add-on matching the game architecture. Both need ReShade 6.9 or later (add-on API 21). The required compute module is `CRCGI_Addon.addon64` or `.addon32`. The optional pixel module is `CRCGI_Pixel_Addon.addon64` or `.addon32`. Both provide Shader Exclusion, Optimization Helper and For Nerds.

- Compute dispatches the manifest for `CRCGI_Compute.fx`. It adds diagnostics, per-pass inspection, timings, optimization presets and the depth orientation check.
- Pixel controls `CRCGI_Pixel.fx` and, if installed, `Standalone Bits/CTAO.fx`. It enumerates `CRCGIV50_*` and `CTAO_*` textures. The depth check needs the main effect. Pixel effects remain usable without the module.
- Both builds use a single exclusion list. The pixel add-on attempts to run effects before the first matching on-screen draw outside a render pass. If this is impossible, review the status line and draw order.

## 2. A frame, step by step

1. **Run point.** The add-on finds, every frame, the enabled technique in front of the manifest's technique. Its passes run right after that technique renders (`reshade_render_technique`), or at `reshade_begin_effects` when the manifest's technique is the first one. Effects in front of it therefore see the picture without it, and effects after it see its result.
2. **Frame generation guard.** A presented frame without any 3D work of the game (no depth-tested draw, no depth clear) is taken as generated by frame generation: nothing runs, the history stays as it was, and the effect shows the last real frame's result. Up to three such frames in a row; more are a menu or a loading screen.
3. **Picture copy.** The back buffer (or, with imported translucent layers, the capture taken right before the layer) is copied into the add-on's own picture texture (`t0`), so the kernels can read the picture while the effect will later write it.
4. **Constants.** The settings are read through ReShade's uniform API and packed into `b1` in the manifest's `[ConstantBuffer]` order; the engine values go to `b0`. On Direct3D 11 and Vulkan an unchanged settings block skips its upload and its barriers. Direct3D 12 writes a ring of 16 copies in an upload heap, so a copy is never overwritten while the GPU may still read it.
5. **UI mask.** If UI shaders are excluded, the mask kernel turns the captured before and after copies of each excluded draw run into the mask (`t2`).
6. **Passes.** In file order, every pass whose conditions hold: outputs to unordered access, bind, dispatch, outputs back to shader resource, mips generated where the texture has them. See [Barriers and grouping](#barriers-and-grouping).
7. **Status.** After the first successful run the `CRCGI_STATUS` texture is set to 1, so an effect can tell "the add-on has run" from "unbound".
8. **History swap.** Every texture pair declared with `HistoryOf` swaps its two resources, and the semantics bound to the effect are rebound if one of them moved.

### Barriers and grouping

A pass's outputs go to unordered access before it and back to shader resource after it. Consecutive passes are grouped when no pass in the group reads or writes a texture that an earlier pass of the group writes, and none writes what an earlier one reads. A group gets one batched barrier before it (every output of the group to unordered access, together with the previous group's outputs back to shader resource) and none between its passes, so the GPU may overlap them. Mips of the previous group's outputs are generated at the start of the next group, once they are back in shader-resource state.

ReShade's add-on API exposes only the game's own queue, so there is no asynchronous compute; grouping is the closest substitute. It needs exact read lists: a pass declares the textures it reads (`SRVs`), and a texture it does not list reads as a dummy, so an over-long list only costs a missed overlap while a missing entry would read zeros. CRCGI's generator derives the lists from the kernels' call graphs.

### Resource lifetime

Textures are made per build (an effect reload, a resolution change, a changed definition) and released when the build is replaced or fails. Only the textures with a `Semantic` (the ones the effect itself reads) are created at the build; every other texture is created, cleared to zero, the first frame a pass whose conditions hold writes it (or reads it, if no pass of the build writes it), and freed once no running pass has needed it for 240 frames (both halves of a history pair together). A pass that reads a freed texture is given the add-on's 1 x 1 dummy view, so a reader whose writer is switched off must not depend on what it reads (CRCGI's passes branch on the same settings first). Textures whose `Condition` is false at the build are never created. The status line and the Diagnostics tab give the resident bytes and the bytes with every texture of the build resident. Every step of a build must succeed; a failed build releases everything it created, leaves the manifest's `EnableMacro` unset, and the effect shows its own error. On Direct3D 12 a descriptor table that is replaced is kept for 8 frames before it is freed, because the GPU may still read it; a freed texture waits the same 8 frames before it is destroyed, on every API. Tables are allocated once per pass and parity (the history pairs swap every frame) and identical tables are shared; the depth view has a table of its own, because games can switch depth buffers every frame and that must not cost a table per pass.

---

## 3. What an effect gets

### Textures bound by semantic

| Semantic | Holds | Size, format |
|---|---|---|
| `CRCGI_UIMASK` | r = 1 where a captured run of excluded UI draws changed the target; g = the opacity of captured imported translucent layers | screen, RG8 |
| `CRCGI_STATUS` | r = 1 once the add-on has run this effect's passes since its textures were made; 0 (or unbound) = nothing to read yet | 1 x 1, R8 |
| `CRCGI_LUM` | log-average brightness, depth range, median estimate and packed depth orientation | 1 × 1, RGBA16F |
| any `Semantic` of a manifest texture | that texture, read-only in the effect | as declared |

CRCGI's own manifest binds `CRCGI_DEN_OUT` (rgb = the GI of each pixel before GI Intensity, a = the occlusion factor; the debug image while a debug view is on), `CRCGI_EDGES` (the depth silhouettes), `CRCGI_EDGE_TILES` (the 8 x 8 tiles with silhouettes) and `CRCGI_TM` (the tonemapper conversion state). Any effect placed after CRCGI can read them. An unbound semantic reads as 0 in ReShade, so an effect that reads `CRCGI_UIMASK` without the add-on simply sees no UI.

### The enable macro

While the add-on can run a manifest (the API has compute and the manifest loaded), it defines the manifest's `EnableMacro` to 1 for its `TargetFX`, and removes it when the game closes. The effect should stop with `#error` without it, so the user sees why it does not work instead of an effect without results:

```hlsl
#ifndef MYEFFECT_COMPUTE
    #error "MyEffect needs the CRCGI Compute Offload add-on (DirectX 11, DirectX 12 or Vulkan)."
#endif
```

### Shader Exclusion

Every vertex and pixel shader the game creates is identified by the FNV-1a 64-bit hash of its bytecode, and draws are attributed to the shaders bound when they are issued. The UI Exclusion tab lists the game's pixel shaders in the order they draw (UI is drawn last), can blink one (its draws skipped every other quarter second) and shows what it draws. Excluded shaders are captured: the render target right before and right after each run of their draws is copied (outside render passes only, where copies are safe), and the mask kernel marks every pixel that changed. Up to four runs per frame are captured. The picture is left as it is under the mask, and with "Block Excluded UI from Emitting Light" the kernels read black there (`CRCGI_UIMaskFlags` bit 0).

Use the single Exclude control. Regular compute captures preserve pixels changed by the selected draw. A full-screen draw can cover the entire image. Existing translucent records retain their separate opacity behavior internally. Both add-ons read `[FogPixelShaders]` from older files and write `[TranslucentPixelShaders]`. The pixel build handles those entries by draw order. Removing a selection removes its legacy record.

The game profile remains in `CRCGI_UI_Profiles` beside the add-on. Save before sharing the INI. Merge keeps existing labels and fills empty ones. The pixel build needs Save to persist a merge. Compute optimization exports go to `CRCGI_Optimization_Presets`. Partial imports leave unspecified switches alone. Grouping remains enabled. The ReShade preset holds slider values and effect-local definitions.

### Timing, and the For Nerds tab

The add-on measures its own GPU time with timestamp queries read a few frames later, so the CPU never waits. The total is always measured; per-pass timestamps are written only while the Optimization Helper or the For Nerds tab is open. Frames made by frame generation run nothing and are not counted.

The For Nerds tab lists every pass of the running manifest in dispatch order with its GPU time, its thread groups, the textures it reads and writes (with their sizes, formats and mips) and, for CRCGI, notes on what it computes and its equations (`addon/UI/NerdsInfo.hpp`). Selecting a pass and one of its outputs runs a small inspector kernel right after that pass: the output is transitioned to shader-resource state, read at `t3`, drawn into a 512 x 288 RGBA8 view (all channels, one channel, a heat map, or an octahedral normal decoded, with a scale and an offset passed through `b0`), and transitioned back to unordered access, so the pass's group continues exactly as before. For another effect the tab works the same, without the notes.

---

## 4. The manifest

The add-on reads every `*.compute.ini` it finds, at start and on **Reload Manifests & Shaders**, in:

- the add-on's own folder, and `Compute Shader\` next to it;
- every folder of ReShade's effect search paths (`EffectSearchPaths` in ReShade.ini) itself, and `Compute Shader\` inside and next to each of them, for example `reshade-shaders\Shaders\` and `reshade-shaders\compute_shader\`.

`ComputeOffload\`, and `compute_shader` are also searched for compatibility. The HLSL file is looked up next to its manifest.

`;` starts a comment.

```ini
[Shader]
TargetFX = MyEffect.fx          ; the effect this serves
Technique = MyEffect            ; the passes run right before this technique
ComputeFile = MyEffect.hlsl     ; next to this file
EnableMacro = MYEFFECT_COMPUTE  ; defined to 1 for the effect while the add-on can run this
Version = 1.0

[Preprocessor]                   ; read from ReShade on every reload; the value is the default when ReShade does not define it
MYEFFECT_DIVISOR = 2
RESHADE_DEPTH_INPUT_IS_REVERSED = 1

[Derived]                        ; integer macros from the ones above, in order (for sizes)
HALF_W = BUFFER_WIDTH / MYEFFECT_DIVISOR
HALF_H = BUFFER_HEIGHT / MYEFFECT_DIVISOR

[ConstantBuffer]                 ; uniforms of the effect, in b1 order: bool, int, uint, float, or a vector of them
Strength = float
DebugMode = int

[UniformDefaults]                ; optional: the value used when ReShade's Performance Mode specialises a uniform away
Strength = 1.0
DebugMode = 0

[Texture.Blur]
Register = 3                     ; t3
Width = HALF_W
Height = HALF_H
Format = RGBA16F                 ; R8 RG8 RGBA8 R16F RG16F RGBA16F R32F RG32F RGBA32F RGB10A2
MipLevels = 4                    ; generated after every pass that writes it
Semantic = MYEFFECT_BLUR         ; bound to the effect: texture2D tex : MYEFFECT_BLUR;

[Texture.BlurPrev]
Register = 4
Width = HALF_W
Height = HALF_H
Format = RGBA16F
HistoryOf = Blur                 ; last frame's Blur: two textures swapped every frame (no copy pass)

[Pass.Blur]
Kernel = CS_Blur
DispatchX = (HALF_W + 7) / 8     ; thread groups
DispatchY = (HALF_H + 7) / 8
DispatchZ = 1
SRVs = BlurPrev                  ; the textures it reads: a comma list, * for every texture except its outputs, - for none
UAV0 = Blur                      ; outputs u0 ... u6
UAV0.Condition = MYEFFECT_DIVISOR > 1    ; an output that only exists in some configurations
Condition = Strength > 0         ; names a uniform: checked every frame; without one: once per build. Several lines are ANDed.
```

### Expressions

Sizes, dispatches and conditions are C-like expressions:

- **Operators:** `+ - * / % ( ) ?: == != < > <= >= && || !` and `defined(NAME)`.
- **Names:** `[Preprocessor]`, `[Derived]`, `BUFFER_WIDTH` and `BUFFER_HEIGHT`. A pass `Condition` may also name `[ConstantBuffer]` uniforms; it is then evaluated every frame.
- Integers stay integers and division truncates, as in the C preprocessor, so sizes match the effect's `#define`s exactly. A float anywhere makes a float.
- `?:`, `&&` and `||` evaluate only the side they take, so `D > 0 ? W / D : 1` is safe with `D = 0`.

### Rules the loader checks

- Registers are unique and between 3 and 127.
- Outputs are numbered without gaps, at most 7.
- A `HistoryOf` texture cannot be an output, and has its pair's size and format.
- Every `[ConstantBuffer]` name must be a uniform of the effect with that many components.
- A pass `Condition` that names a uniform may otherwise only name `[Preprocessor]` and `[Derived]` names and other uniforms; an unknown name is an error when the manifest loads.
- After compiling, the kernels' `b1` offsets are checked against the add-on's own packing, so a mismatch is an error, never wrong values.

An error names the file, the line or section and the key, and shows in the Diagnostics tab.

### Definition check

The add-on reads every preprocessor definition in `[Preprocessor]` the way ReShade compiles the effect: the effect's own value first, then the preset's, then the global one. To be sure the kernels and the effect agree, the effect's technique can carry one annotation per definition, `def_<NAME> = NAME;`, which ReShade evaluates when it compiles the effect. At every build the add-on reads them back and compares them with its own values; on any difference it does not run and names the definition. An effect without the annotations is not checked. CRCGI's technique carries them for every definition its kernels use.

---

## 5. Writing kernels

### Registers

Every kernel is compiled against one layout:

| Register | Holds |
|---|---|
| `b0` | engine values: `float2 BufferSize; float2 PixelSize; int FrameCount; float DeltaTime (ms); float AspectRatio; uint UIMaskFlags; uint OptimizationFlags`, then four values for the add-on's own inspector. Declare the prefix you use. |
| `b1` | the effect's settings, in `[ConstantBuffer]` order, packed with HLSL rules |
| `s0`, `s1`, `s2` | point, linear, linear with the nearest mip; all clamp |
| `t0` | the picture as it is when the technique runs (`ReShade::BackBuffer`) |
| `t1` | ReShade's depth buffer (`ReShade::DepthBuffer`); linearise it as `ReShade::GetLinearizedDepth` does, with the `RESHADE_DEPTH_*` definitions forwarded through `[Preprocessor]` |
| `t2` | the UI mask |
| `t3` ... `t127` | the manifest's textures, each at its `Register` |
| `u0` ... `u6` | the pass's outputs, `UAV0` ... `UAV6` |

`UIMaskFlags`: bit 0 = excluded UI must not emit light; bits 1 to 4 = capture run `i` exists; bits 5 to 8 = run `i` is a translucent capture. Bit 9 indicates opacity in the green channel.

**Vulkan.** Descriptor set 0 holds `b` at bindings 0 and 1, `t` at 8 to 135 and `u` at 136 to 142; set 1 holds the samplers at bindings 0 to 2. Declare samplers `register(sN, space1)` when `CRCGI_SPIRV` is defined. The add-on defines `CRCGI_UAV_FORMAT_<i>` with each output's format (`rgba16f`, `r32f` ...); use it as `[[vk::image_format(...)]]` or `[[spv::format_...]]` on the outputs.

**Direct3D 12.** `b0` and `b1` are root constant buffers. The textures and outputs are one descriptor table (`t0`, `t2` to `t127` at 0 to 126, `u0` to `u6` at 127 to 133), the samplers another, and `t1` a table of its own.

**OpenGL.** SPIRV-Cross combines each texture and sampler pair a kernel uses into one texture unit and writes the list on the kernel's first line (`// CRCGI-GL-UNITS unit:t:s ...`); the add-on binds them per pass. Constants are uniform buffers 0 and 1, outputs image units 0 to 6. OpenGL 4.3 guarantees 96 combined units; a kernel may list up to 48.

**Wave intrinsics.** `USE_WAVE_INTRINSICS` is 1 where they exist (Vulkan; Direct3D 12 with `dxcompiler.dll`) and 0 on Direct3D 11 and on Direct3D 12 with `cs_5_0`. **Shader Model.** `DX10_CS4_COMPAT` is defined when only `cs_4_x` is available; CS 4 has no typed UAV stores, so a kernel file should stop with `#error` there.

**Determinism.** Kernels must not depend on the order thread groups run in; use group-shared memory and barriers within a group only, and never let a pass read a texture it writes (the loader refuses it for declared outputs; an aliased read through another name is undefined).

### Constant buffer layout

Pack the settings vectors first, then scalars. A `float3` that starts four bytes into a 16-byte register is placed there by the HLSL rules but moved to the next register by glslang's Vulkan layout; starting the buffer with the vectors (largest first) keeps every one on a register boundary, so the layouts agree on every API whatever settings are added. The add-on's layout check catches a mismatch, but it is easier to never produce one.

---

## 6. Porting a multi-pass effect: how CRCGI did it

CRCGI is written once, as a normal ReShade effect in which every pass is a pixel shader, split by pipeline stage into the files of `tools/compute-port/source/`. Joined in name order they are the pixel-shader build. A generator (`tools/compute-port/port.py`) turns them into the kernel file, the manifest and a thin effect mechanically, so a change to the rendering is one edit in one readable stage file and both builds follow. The rules below are what makes that mechanical port possible, and they apply to any effect.

### 1. Write the passes so they can run anywhere

- Sample with explicit levels only (`tex2Dlod`). Implicit derivatives do not exist in compute shaders, and a kernel then reads exactly what the pass read.
- Use the texel centre the pixel shader would get: a kernel at thread `id` uses `uv = (id + 0.5) / size` of its first render target.
- Keep everything a pass needs in its function and the functions it calls; no reliance on interpolated vertex outputs except the position and texture coordinate.
- Avoid passing samplers to functions; the generator specialises such helpers per call, because some targets cannot take texture objects as arguments.
- `discard` means "write nothing", which a kernel reproduces by returning before its stores. CRCGI uses this for its module fuses.
- Avoid run-time indexed local arrays where you can. A GPU places them in slow per-thread scratch memory; in CRCGI's Prep pass the window of depths alone was most of the pass's time until it moved to group-shared memory.

### 2. Map the pieces

| ReShade effect | Compute |
|---|---|
| a pass with render targets | a kernel, `[numthreads(8, 8, 1)]`, dispatched over its first target, writing `u0 ...` |
| `RenderTarget0..7` | `UAV0..6` (at most seven outputs per pass) |
| `texture2D` | `[Texture.<name>]` with a register; textures the effect itself reads get a `Semantic` |
| a copy pass for last frame's data | `HistoryOf` on the previous-frame texture; no pass |
| `uniform` settings | `[ConstantBuffer]`, read every frame |
| `#define` tunables | `[Preprocessor]`, with sizes in `[Derived]` |
| a pass that runs only for some settings | `Condition` naming the uniform |
| a pass in an `#if` | `Condition` naming the definition |
| the composite and anything that must write the back buffer | stays in the effect as a pixel shader, reading the kernels' result by semantic |

### 3. Then make it fast

Once the port is exact, the kernels can be changed in ways a pixel shader cannot express. Each change should keep the picture (or move it by a measured, bounded amount) and sit behind its own switch, so it can be compared against the baseline on the user's own GPU.

- **Group-shared tiles.** A pass whose pixels read overlapping neighbourhoods loads the group's tile plus an apron once (all threads load, then `GroupMemoryBarrierWithGroupSync`), and every thread reads its taps from there. Load the tile before the bounds check, so every thread of the group reaches the barrier. CRCGI's full-resolution geometry pass (12 x 12 depths for an 8 x 8 group), its Prep pass (the group's depth window) and, optionally, the motion search and the first two denoise passes work this way.
- **Fused passes.** Passes that write a pyramid level by level, or that reduce what the previous pass wrote, can run in one dispatch: each group reduces into group-shared memory and writes every level. CRCGI fuses its three depth-pyramid levels, the nearest cascade with its per-probe average, and the sky tint with the sky map.
- **Reductions.** A one-pixel pass that loops over many samples runs on one thread of one group. Spread the loop over a group (CRCGI uses 144 threads for its 144-sample passes) and reduce with group-shared memory or wave intrinsics.
- **Thread-group shape.** 8 x 8 groups suit passes that read square neighbourhoods; 16 x 4 rows suit passes that read along rows. Which is faster depends on the GPU, so it is a switch.
- **Work skipping.** A pass can record which tiles need work (CRCGI's geometry pass marks 8 x 8 tiles with depth silhouettes, and the edge blend skips the rest), or update half of its texels per frame in a checkerboard where a history exists (CRCGI's far cascades).
- **Module conditions.** A pass that only one module needs gets that module's test as its `Condition`, so it is not dispatched at all while the module is off.
- **Histories as swaps.** Every copy pass for last frame's data becomes a `HistoryOf` pair.

### 4. Check it

- Compile every kernel for every target and every configuration your definitions allow. CRCGI's `tools/compute-port/compile_kernels.py` runs DXC (`cs_6_0`, with and without wave intrinsics), glslang and DXC to SPIR-V with `spirv-val`, and `fxc` (`cs_5_0`) over a matrix of configurations, and checks that `cs_4_x` and invalid divisors stop at their `#error`. Treat warnings as failures.
- Compare the kernels against the pixel-shader effect picture by picture; a mechanical port should match to the last bit except where a switch is documented to differ.
- Read the For Nerds tab: every pass's output can be inspected right after it ran, which makes a wrong binding or a missing read obvious.
- Count the cost of a change before and after with `tools/compute-port/kernel_costs.py` (DXIL instructions, samples and transcendentals per kernel).

---

## 7. Building the add-on

See [Tooling](tooling.md) for the offline build command, exact dependencies, generated files and Windows verification. The licence governs redistribution.

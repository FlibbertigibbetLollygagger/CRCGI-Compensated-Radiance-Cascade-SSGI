# CRCGI v4.0 RC1 · Installation and validation

This archive contains generated effects, sources and build tools. It has no newly compiled Windows add-ons. The original README and Legacy tree are preserved for reference. Use the instructions here for v4.0. Keep Legacy outside the ReShade search paths.

## Try the pixel build first

1. Back up your current preset and shader exclusion profile. Move any installed earlier CRCGI effect, manifest and add-on out of the active folders. Use a separate test preset.
2. Copy the contents of **Pixel Shaders** into a ReShade effect search folder, typically **reshade-shaders/Shaders**. Keep the one .fx and all six numbered .fxh files side by side. Make sure ReShade.fxh is available. The pixel add-on is optional.
3. Reload ReShade, enable CRCGI v4.0 and verify that the log has no compile errors. Check the game exposes a usable depth buffer. Open Debug View → Linear Depth. Nearby objects should be dark and the far scene lighter. Check Normals next, then turn debugging off.
4. For a fresh preset expect Basic controls, GI at quarter resolution, occlusion at half, blur step 2 and the full filter. Without an add-on, set CRCGI_ADVANCED_SETTINGS to 1 in the effect's preprocessor definitions for Advanced. Set CRCGI_EXPERT_MODE to 1 for Expert. Return both to 0 for Basic.
5. For occlusion or conversion alone, install only the desired effect from **Standalone Bits**. Avoid stacking the same operation on top of the main effect. CTAO has a separate debug selector. Image Darkening 0.65 matches the main effect's base-image darkening strength.

## Compute and optional add-ons

1. Follow [Tooling](tooling.md) to build locally. For compute, use a ReShade build with full add-on support. Select the add-on matching the game process. Put CRCGI_v4_0_Compute.addon64 or its 32-bit equivalent beside the executable.
2. Copy the three files from **Compute Shader** into the same active effect search directory. Keep the .fx, .hlsl and .compute.ini together. Enable only one main build. The add-on manages the compute enable definition. For optional pixel tools use the Pixel add-on with the pixel files instead.
3. Check Compute Offload & Diagnostics for a running manifest, the intended API and a valid compiler. Check For Nerds for the active dispatches and outputs. A missing add-on, a disabled technique or a wrong search path can all prevent dispatch.
4. To roll back, remove the v4 files you installed, restore the previous effect and matching add-on, and select the backed-up preset and profile.

## Checks completed on the source candidate

| Check | Result | Scope |
|---|---|---|
| Reference values | 184 of 184 retained values matched | Seven obsolete settings retired. The pixel version omits one compute-only layer control. |
| Isolated regeneration | 12 identical files | Compute trio, seven pixel files and two standalone effects |
| Python release tests | 6 passed | Ordering, defaults, tier and level, standalone targets, dispatch conditions and diagnostics coverage |
| Portable native tests | 63 passed | C++20 with GCC. Includes actual manifest resolution at 1919 × 1079 for divisors 1, 2 and 4, profile and preset round trips, depth decoding and rejection of malformed inputs. |
| HLSL to SPIR-V | 1,775 effect compilations in 46 configurations and 12 distinct embedded variants passed | Linux libshaderc, Vulkan 1.1 target, wave path. No execution or driver timings. |
| Adapted pixel HLSL | 153 compilations passed | All four FX entry files, two configurations. See the adapter limitations in Tooling. |
| Workflow review | YAML parsed locally | The Windows runners, pinned dependencies and publication workflow have not run here. |

## Release checks still required

Use the same game build, save, scene, weather, camera path, graphics settings, resolution and frame cap for comparisons. Record the ReShade version, GPU, driver and renderer. Save the original logs and consecutive frames, including a crop around the artifact. A single screenshot cannot establish temporal stability.

| Step | Exercise | Check before approval |
|---|---|---|
| 1 | Run the Windows core, mock binding and FXC/DXC commands, then build both architectures. Run the GitHub Build workflow. | Both add-ons link for x86 and x64. Inspect diagnostics, warnings, artifacts and manifest resolution. |
| 2 | Load the main pixel build with no add-on, each standalone effect alone and the compute build separately. | Check native ReShade compilation, active technique count, resize and reload. Test SDR and supported HDR paths. |
| 3 | In a scene with visible ground and sky, check Linear Depth. Try a deliberately inverted effect-local depth setting in a disposable preset. | Allow at least 20 useful samples, roughly 600 frames. Verify the proposed correction, reload, new preset value and unrelated effects. Flat depth can prevent a verdict. |
| 4 | Walk toward a ladder with a moving character, then pan across grass, wires and branches. Repeat with Broad Range 0 and 18. | Inspect Object Thickness, raw ContactAcc, ContactTemporal, filtered ContactT2 and final Occlusion. Watch for background-dependent thickness jumps, trails, edge halos at feet and dropped rungs. |
| 5 | Repeat at rest, in a slow pan, at a hard camera cut and after disocclusion. Test native rendering and each available TAA, DLSS, FSR or XeSS mode separately. | Compare fixed-region flicker at rest and matching surface patches in motion. Check that old shadows clear on cuts. Record unsupported modes separately. |
| 6 | Sweep penumbra through 0, 0.35, 1 and 2. Try blur at 0 and 0.95. | Look for sector boundaries, grid patterns, bleeding or lost contacts. At zero blur, confirm ContactBH drops and the surround remains valid. |
| 7 | Disable GI, occlusion, both, secondary bounce, sky map, canvas and edge AA in turn. Try GI denoise counts 0–5. | Use the [frame order and gates](documentation.md). Compare live outputs after each toggle and after re-enabling. |
| 8 | Cycle every tier and return to Visual to Performance. Switch Basic → Advanced → Expert → Basic. | Verify blur step 2, the expected ray and history values, the hidden conversion controls in Basic, and persistence after a full restart. |
| 9 | Save and merge an exclusion profile with a Unicode path, share it between the two builds, and re-import an optimization export. | Verify hashes, labels, preserved legacy selections, quality definitions and GI checkerboarding. Check the mask of full-screen draws. Share the ReShade preset separately for sliders. |
| 10 | Compare with v3.4 at the same divisors, full filter and matched settings. Repeat three cold and three warm reloads in a disposable test install. | Report compile time separately from frame time. After warm-up, compare median and 95th-percentile GPU times over at least 300 frames per run. Inspect contact, blur and total timings. |
| 11 | Run the release workflow manually before publishing any tag. Inspect and extract its ZIP into a clean test folder. | Verify all four binaries, six includes, both standalone effects, compute trio, documentation, notices and checksums. Repeat the load checks from the extracted archive. |

Screen-space depth only describes visible surfaces. The penumbra is an approximation, and subpixel features can disappear from the game's depth buffer. The extra thin-blocker test and full filter need real GPU measurements. Keep this candidate separate from a validated binary release until those checks are complete.

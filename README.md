# CRCGI

CRCGI (Compensated Radiance Cascade Global Illumination) is a ReShade effect that adds bounced light, soft sky light and contact and overhang shadowing to games that don't have them, or have weak versions of them. It works only with what the game puts on screen: the final picture and the depth buffer. There is no game patching, and nothing has to be set up per scene.

Its main goal is a high visual return for a small, steady cost. On the test machine below, the full effect runs at about **5 ms per frame** on average (between 4.3 and 5.7 ms), uses **less than 150 MB of video memory**, and adds **less than 0.2 ms of CPU time**. A clean, settled image needs about **16 frames** of history with clamping. These are for default settings only, on compute version. Old games with pixel shaders will have too much headroom to worry about performance on the same tier of hardware so I did not measure it.

## What you get

- **Bounced light.** Light from lit surfaces reaches nearby surfaces, and coloured surfaces tint their surroundings. A sunlit floor lights the ceiling above it; a red carpet warms the wall next to it.
- **Multibounce.** Light keeps bouncing over several frames, so rooms fill with light the way real rooms do, without colour running away in single-coloured spaces.
- **Sky light.** Open areas get a soft tint from the sky's actual colour, and enclosed areas stay dark.
- **CTAO shadowing.** Contact shadows, crevices and the darkening under ledges and overhangs, with no dark halos around thin objects (see below).
- **Off-screen memory.** What you just turned away from can still light what you're looking at, for a while.
- **Tonemapper conversion.** Optionally, the game's own tonemapper can be undone and replaced with another one.

## How it works, roughly

Every frame, CRCGI rebuilds what it can of the scene from the depth buffer (a fake G-Buffer): where each surface is, which way it faces, and how thick each object is. It estimates how the picture moved since the last frame by matching the image against the previous one, because ReShade has no access to the game's camera.

Light is traced with **radiance cascades**. Small probes sit on the surfaces and look around them in a set of fixed directions. The nearest cascade looks at many points but only a short distance away; each farther cascade looks at fewer points, but farther and in more directions. Where a ray from a near cascade travels past its range without hitting anything, the result of the next cascade takes over. This keeps the cost almost flat no matter how far the light travels, and it gives soft light without the grainy look of random rays.

The light that comes back is accumulated over a few frames, filtered so it follows the surfaces' edges, scaled up to the full resolution, and added to the game's picture. Most of this runs at a quarter of the screen resolution, which suits soft, diffuse light; only the parts that need sharp detail (normals, shadow edges and the final composite) run at the full resolution.

### The compute add-on

CRCGI comes in two builds. The **pixel shader** build is one normal ReShade effect that works everywhere ReShade does. The **compute** build moves almost all of the work into compute shaders through the CRCGI v3 Compute Offload add-on, on DirectX 11, DirectX 12 and Vulkan (older DirectX games can use it through DXVK). Compute shaders can share work between neighbouring pixels, run several small passes together, and skip passes that aren't needed, which a plain ReShade effect can't do. Both builds run the same pipeline and read the same presets. The compute build is the faster one.

The add-on also lets you exclude the game's UI from the effect but it is sometimes broken as I am not as familiar with this kind of thing as I am familiar with mathematics, and also shows a timing breakdown, and has a **For Nerds** tab that lists every pass in order, like a GPU profiler, with its cost, what it computes, and a live view of what it produced.

## CTAO: the shadowing

CTAO (Chord-Thickness Ambient Occlusion) is the shadowing system built into CRCGI. It is also included on its own, as `CTAO.fx`.

Ordinary screen-space ambient occlusion has to guess how thick every object is, because the depth buffer only shows the front of things. If it guesses too thin, walls stop casting shadows; if it guesses too thick, a lamp post casts a shadow as wide as a house onto the wall behind it, and you get dark halos. Most effects settle on one compromise for everything.

CTAO measures the thickness instead. For every surface it finds the object's edges on screen and works out how deep the object probably is from how wide it is. A thin pole blocks light only as deep as a pole, and a wall blocks everything behind it. That measured thickness is what lets CTAO use a wide search radius without halos.

It looks for shadow in two parts. Close to each point, a visibility mask records which directions are blocked, accounting for each object's front and back. Beyond that, a longer search looks for ledges, roofs and overhangs, but only in the directions the close search found open, so corners don't get darkened twice. Shadows from far-off occluders spread out and soften, while the dark line where two objects touch stays sharp. When calibrated for a game, the result gets to roughly 90 % of a ground-truth reference.

## How it compares to the real thing

When it is calibrated as carefully as the included Witcher 3 preset, CRCGI is a genuine alternative to The Witcher 3's own ray-traced GI and ambient occlusion. Its multibounce is richer, and its slight shimmer in dark areas ("boiling") is about the same. Where it falls behind is very thin geometry, such as Geralt's beard and hair: those are too thin for screen-space methods to measure reliably, so they can look noisier. Hair can also come out a little darker than without the effect. The game's own path-traced mode shows the same darkening on Jeraldo's beard and hair which is really funny, and CRCGI's is milder. All of this costs a fraction of what the ray-traced modes cost.

## What it can't do

CRCGI only knows what is on screen, so it can't be perfect.

- **Hidden things don't exist to it.** A light source behind a wall, or behind the camera, adds nothing once the off-screen memory has forgotten it. The memory follows the camera's turns but fades with time and fast motion, and it is cleared on camera cuts.
- **The depth buffer is all the geometry it has.** Normals are rebuilt from depth, so very fine surface detail is lost, and thin features such as hair, grass and wires are hard to measure. The effect recognises them and deliberately treats them gently.
- **Motion is estimated from the picture.** ReShade gives no camera data or motion vectors, so very fast motion, moving characters and sudden lighting changes are where history gets thrown away and the image can get briefly noisier.
- **The field of view must be right.** The camera's field of view can't be read from the game. Set it in the Setup section, or let the automatic estimate follow it while the camera turns.
- **It adds to the game's lighting.** The light it picks up is the light the game already drew, so a game with no light in a place gives CRCGI nothing to bounce there.

## Installing

Pick one build. Both use the technique name `CRCGI_v3` and the file name `CRCGI_v3.fx`, and they can't be installed at the same time.

**Pixel shader build (works everywhere):** copy `Pixel Shaders/CRCGI_v3.fx` into `reshade-shaders/Shaders`.

**Compute build (faster):**

1. Install ReShade with full add-on support.
2. Copy `Compute Shader/CRCGI_v3_Compute.addon64` next to the game's executable.
3. Copy `CRCGI_v3.fx`, `CRCGI_v3.hlsl` and `CRCGI_v3.compute.ini` from `Compute Shader/` into `reshade-shaders/Shaders`.
4. For DirectX 8, 9 and 10 games, put DXVK next to the game and install ReShade for Vulkan. If it's unstable, use pixel shader version.

Also in `Pixel Shaders/`: `CTAO.fx` (the shadowing alone) and `CRCGI_Tonemapper.fx` (the tonemapper conversion alone). Don't use them together with CRCGI, which already contains both.

### Settings

The menu shows the basic settings. Setting `CRCGI_ADVANCED_SETTINGS=1` in ReShade's preprocessor definitions shows the settings tagged (ADV), and `CRCGI_EXPERT_MODE=1` shows everything, including the (EXPERT) calibration of the pipeline itself. Hidden settings keep their values.

A master slider at 0 turns its part off completely. **GI Intensity** at 0 skips all the lighting work, and **Shadow Amount** at 0 skips all the shadowing. With both at 0, CRCGI does nothing but the tonemapper conversion and costs almost nothing.

The full technical description of the pipeline, every setting and every optimization is in [Docs/documentation.md](Docs/documentation.md). Integrating the add-on, or porting your own effect to it, is covered in [Docs/integration.md](Docs/integration.md).

## Test setup

My setup:

- Overclocked RTX A4000 Mobile (same as Desktop RTX 3060 Ti and RTX 4060 and RTX 3070 Mobile, maybe 10 percent better, 1665 MHz, 120 W core, 512 GB/s bandwidth)
- Intel i7-11850H
- The Witcher 3: Wild Hunt 5.01 for compute shader, Assassins Creed Director's Cut for pixel shader test.
- 1440p target resolution

VRAM usage and CPU overhead are basically irrelevant for this specific implementation of GI and AO. even if you have a high end GPU, you can use this instead of native RTGI for less CPU/VRAM dependancy.

## Informal Note

This is intended as an efficient way of using Radiance Cascade to trace rays, and was built out of passion and a need for such techniques to exist. I didn't know HLSL, but I could design a theoretical pipeline so Claude was used as a replacement. Reshade is s great platform to build these shaders on and being able to iterate, use trial and error to find out problems, and many other time effective ways of engineering. I liked modding games, and this specific project was intended, from the start, as a replacement for The Witcher 3 Remastered's lackluster overall GI system which can only be improved via Ray Tracing, which for a lot of us specifically in that game, leads to aggressive use of upscaling techniques which can diminish overall image quality. I would not use this shader in games such as Red Dead Redemption 2, Assassin's Creed Unity, or many other games with impressive baked or dynamic lighting systems because it is not needed in those games to make them look and perform really good on today's systems. V-Ram in this technique is basically irrelevant and default rendering resolution doesn't need to be much high because diffuse GI is very soft and subtle anyways, and Radiance Cascades are "noiseless" by design (they still can inhibit noise, but not the usual "grain" associated with noise). It is also more friendly to a screen space implementation compared to randomly traced rays, and many compensation techniques are used to make it actually usable and playable. This is not a screenshot tool. It has many options to be customized, and every parameter can be customized. Presets for this shader must be made to look playable, pleasant and overall, improve the atmosphere and augment the art style, not alter it. The main test bed of this project was The Witcher 3 Remastered, to improve lighting and mood without using Ray Tracing. My personal preset file is included for each release, and it is using mods (Promotional Atmosphere Lighting Mod specifically, alongside some other small stuff) as a base. That mod already improves the borked lighting in some areas of the game, and alters how the game looks to be more similar to the coveted pre release material. I think it's an immaculate mod, and it deserves a shout-out. I sincerely hope you enjoy using it as an augmentation to face-lift some of your favorite games. This project is born out of the love of the game (literally), the modding scene, and is inspired by all the greatly advanced effects that other, legendary developers have made, with their bare hands, wits and skill.# CRCGI

CRCGI (Compensated Radiance Cascade Global Illumination) is a ReShade effect that adds bounced light, soft sky light and contact and overhang shadowing to games that don't have them, or have weak versions of them. It works only with what the game puts on screen: the final picture and the depth buffer. There is no game patching, and nothing has to be set up per scene.

Its main goal is a high visual return for a small, steady cost. On the test machine below, the full effect runs at about **5 ms per frame** on average (between 4.3 and 5.7 ms), uses **less than 150 MB of video memory**, and adds **less than 0.2 ms of CPU time**. A clean, settled image needs about **16 frames** of history with clamping. These are for default settings only, on compute version. Old games with pixel shaders will have too much headroom to worry about performance on the same tier of hardware so I did not measure it.

## What you get

- **Bounced light.** Light from lit surfaces reaches nearby surfaces, and coloured surfaces tint their surroundings. A sunlit floor lights the ceiling above it; a red carpet warms the wall next to it.
- **Multibounce.** Light keeps bouncing over several frames, so rooms fill with light the way real rooms do, without colour running away in single-coloured spaces.
- **Sky light.** Open areas get a soft tint from the sky's actual colour, and enclosed areas stay dark.
- **CTAO shadowing.** Contact shadows, crevices and the darkening under ledges and overhangs, with no dark halos around thin objects (see below).
- **Off-screen memory.** What you just turned away from can still light what you're looking at, for a while.
- **Tonemapper conversion.** Optionally, the game's own tonemapper can be undone and replaced with another one.

## How it works, roughly

Every frame, CRCGI rebuilds what it can of the scene from the depth buffer: where each surface is, which way it faces, and how thick each object is. It estimates how the picture moved since the last frame by matching the image against the previous one, because ReShade has no access to the game's camera.

Light is traced with **radiance cascades**. Small probes sit on the surfaces and look around them in a set of fixed directions. The nearest cascade looks at many points but only a short distance away; each farther cascade looks at fewer points, but farther and in more directions. Where a ray from a near cascade travels past its range without hitting anything, the result of the next cascade takes over. This keeps the cost almost flat no matter how far the light travels, and it gives soft light without the grainy look of random rays.

The light that comes back is accumulated over a few frames, filtered so it follows the surfaces' edges, scaled up to the full resolution, and added to the game's picture. Most of this runs at a quarter of the screen resolution, which suits soft, diffuse light; only the parts that need sharp detail (normals, shadow edges and the final composite) run at the full resolution.

### The compute add-on

CRCGI comes in two builds. The **pixel shader** build is one normal ReShade effect that works everywhere ReShade does. The **compute** build moves almost all of the work into compute shaders through the CRCGI v3 Compute Offload add-on, on DirectX 11, DirectX 12 and Vulkan (older DirectX games can use it through DXVK). Compute shaders can share work between neighbouring pixels, run several small passes together, and skip passes that aren't needed, which a plain ReShade effect can't do. Both builds run the same pipeline and read the same presets. The compute build is the faster one.

The add-on also lets you exclude the game's UI from the effect but it is sometimes broken as I am not as familiar with this kind of thing as I am familiar with mathematics, and also shows a timing breakdown, and has a **For Nerds** tab that lists every pass in order, like a GPU profiler, with its cost, what it computes, and a live view of what it produced.

## CTAO: the shadowing

CTAO (Chord-Thickness Ambient Occlusion) is the shadowing system built into CRCGI. It is also included on its own, as `CTAO.fx`.

Ordinary screen-space ambient occlusion has to guess how thick every object is, because the depth buffer only shows the front of things. If it guesses too thin, walls stop casting shadows; if it guesses too thick, a lamp post casts a shadow as wide as a house onto the wall behind it, and you get dark halos. Most effects settle on one compromise for everything.

CTAO measures the thickness instead. For every surface it finds the object's edges on screen and works out how deep the object probably is from how wide it is. A thin pole blocks light only as deep as a pole, and a wall blocks everything behind it. That measured thickness is what lets CTAO use a wide search radius without halos.

It looks for shadow in two parts. Close to each point, a visibility mask records which directions are blocked, accounting for each object's front and back. Beyond that, a longer search looks for ledges, roofs and overhangs, but only in the directions the close search found open, so corners don't get darkened twice. Shadows from far-off occluders spread out and soften, while the dark line where two objects touch stays sharp. When calibrated for a game, the result gets to roughly 90 % of a ground-truth reference.

## How it compares to the real thing

When it is calibrated as carefully as the included Witcher 3 preset, CRCGI is a genuine alternative to The Witcher 3's own ray-traced GI and ambient occlusion. Its multibounce is richer, and its slight shimmer in dark areas ("boiling") is about the same. Where it falls behind is very thin geometry, such as Geralt's beard and hair: those are too thin for screen-space methods to measure reliably, so they can look noisier. Hair can also come out a little darker than without the effect. The game's own path-traced mode shows the same darkening, and CRCGI's is milder. All of this costs a fraction of what the ray-traced modes cost.

## What it can't do

CRCGI only knows what is on screen, so it can't be perfect.

- **Hidden things don't exist to it.** A light source behind a wall, or behind the camera, adds nothing once the off-screen memory has forgotten it. The memory follows the camera's turns but fades with time and fast motion, and it is cleared on camera cuts.
- **The depth buffer is all the geometry it has.** Normals are rebuilt from depth, so very fine surface detail is lost, and thin features such as hair, grass and wires are hard to measure. The effect recognises them and deliberately treats them gently.
- **Motion is estimated from the picture.** ReShade gives no camera data or motion vectors, so very fast motion, moving characters and sudden lighting changes are where history gets thrown away and the image can get briefly noisier.
- **The field of view must be right.** The camera's field of view can't be read from the game. Set it in the Setup section, or let the automatic estimate follow it while the camera turns.
- **It adds to the game's lighting.** The light it picks up is the light the game already drew, so a game with no light in a place gives CRCGI nothing to bounce there.

## Installing

Pick one build. Both use the technique name `CRCGI_v3` and the file name `CRCGI_v3.fx`, and they can't be installed at the same time.

**Pixel shader build (works everywhere):** copy `Pixel Shaders/CRCGI_v3.fx` into `reshade-shaders/Shaders`.

**Compute build (faster):**

1. Install ReShade with full add-on support.
2. Copy `Compute Shader/CRCGI_v3_Compute.addon64` next to the game's executable.
3. Copy `CRCGI_v3.fx`, `CRCGI_v3.hlsl` and `CRCGI_v3.compute.ini` from `Compute Shader/` into `reshade-shaders/Shaders`.
4. For DirectX 8, 9 and 10 games, put DXVK next to the game and install ReShade for Vulkan. If it's unstable, use pixel shader version.

Also in `Pixel Shaders/`: `CTAO.fx` (the shadowing alone) and `CRCGI_Tonemapper.fx` (the tonemapper conversion alone). Don't use them together with CRCGI, which already contains both.

### Settings

The menu shows the basic settings. Setting `CRCGI_ADVANCED_SETTINGS=1` in ReShade's preprocessor definitions shows the settings tagged (ADV), and `CRCGI_EXPERT_MODE=1` shows everything, including the (EXPERT) calibration of the pipeline itself. Hidden settings keep their values.

A master slider at 0 turns its part off completely. **GI Intensity** at 0 skips all the lighting work, and **Shadow Amount** at 0 skips all the shadowing. With both at 0, CRCGI does nothing but the tonemapper conversion and costs almost nothing.

The full technical description of the pipeline, every setting and every optimization is in [Docs/documentation.md](Docs/documentation.md). Integrating the add-on, or porting your own effect to it, is covered in [Docs/integration.md](Docs/integration.md).

## Test setup

My setup:

- Overclocked RTX A4000 Mobile (same as Desktop RTX 3060 Ti and RTX 4060 and RTX 3070 Mobile, maybe 10 percent better, 1665 MHz, 120 W core, 512 GB/s bandwidth)
- Intel i7-11850H
- The Witcher 3: Wild Hunt 5.01 for compute shader, Assassins Creed Director's Cut for pixel shader test.
- 1440p target resolution

VRAM usage and CPU overhead are basically irrelevant for this specific implementation of GI and AO. even if you have a high end GPU, you can use this instead of native RTGI for less CPU/VRAM dependancy.

## Informal Note

This is intended as an efficient way of using Radiance Cascade to trace rays, and was built out of passion and a need for such techniques to exist. I didn't know HLSL, but I could design a theoretical pipeline so Claude was used as a replacement. Reshade is s great platform to build these shaders on and being able to iterate, use trial and error to find out problems, and many other time effective ways of engineering. I liked modding games, and this specific project was intended, from the start, as a replacement for The Witcher 3 Remastered's lackluster overall GI system which can only be improved via Ray Tracing, which for a lot of us specifically in that game, leads to aggressive use of upscaling techniques which can diminish overall image quality. I would not use this shader in games such as Red Dead Redemption 2, Assassin's Creed Unity, or many other games with impressive baked or dynamic lighting systems because it is not needed in those games to make them look and perform really good on today's systems. V-Ram in this technique is basically irrelevant and default rendering resolution doesn't need to be much high because diffuse GI is very soft and subtle anyways, and Radiance Cascades are "noiseless" by design (they still can inhibit noise, but not the usual "grain" associated with noise). It is also more friendly to a screen space implementation compared to randomly traced rays, and many compensation techniques are used to make it actually usable and playable. This is not a screenshot tool. It has many options to be customized, and every parameter can be customized. Presets for this shader must be made to look playable, pleasant and overall, improve the atmosphere and augment the art style, not alter it. The main test bed of this project was The Witcher 3 Remastered, to improve lighting and mood without using Ray Tracing. My personal preset file is included for each release, and it is using mods (Promotional Atmosphere Lighting Mod specifically, alongside some other small stuff) as a base. That mod already improves the borked lighting in some areas of the game, and alters how the game looks to be more similar to the coveted pre release material. I think it's an immaculate mod, and it deserves a shout-out. I sincerely hope you enjoy using it as an augmentation to face-lift some of your favorite games. This project is born out of the love of the game (literally), the modding scene, and is inspired by all the greatly advanced effects that other, legendary developers have made, with their bare hands, wits and skill.


## Donation adresses

Solana (SOL):
GfStghsqwFTefnMgWH53rRb6hneG3v9hYkfQPJ2gNQco

Litecoin (LTC):
ltc1q87knxalld349jjpt0m5t0u6lrsfce6l3w7lufc

GRAM (TON):
UQDS1FTgar_vHWFTZtfPnO9UJIfSIWgxtckGxbWDcmzJrCFX

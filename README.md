# CRCGI

CRCGI (Compensated Radiance Cascade Global Illumination) is a ReShade effect that adds bounced light, soft sky light and contact and overhang shadowing to games that don't have them, or have weak versions of them. It works only with what the game puts on screen: the final picture and the depth buffer. There is no game patching, and nothing has to be set up per scene.

Its main goal is a high visual return for a small, steady cost. On the test machine below, the full effect runs at about **5 ms per frame** on average (between 4.3 and 5.7 ms on 1440p) on 3060 Ti/4060/3070, uses **around 150 MB of video memory**, and adds **less than 0.2 ms of CPU time**. A clean, settled image needs about **16 frames** of history with clamping. These are for default settings only, on compute version. Old games with pixel shaders will have too much headroom to worry about performance on the same tier of hardware so I did not measure it.

For clarification, this is not a traditional Radiance Cascade or Screen Space GI implementation. Here, RC is used to minimize the amount of rays we need to trace, and to keep performance high, probe density and resolution are lowered, hence the implementation being "Compensated" for. Jittered rays and temporal accumulation alongside SVGF denoising, even though I do not like them, are used in combination to produce a clean image.

A seperate occlusion pass will calculate the occlusion data we need that the cascades simply cannot resolve. The cascade visibility is also not used for occlusion and shadowing, it only lessens the light, not darken or occlude, so a part of the scene that cascades cannot reach or have a hard time to reach, simply contains less light. The occlusion pass can produce very broad architectural occlusion without halos because the pipeline measures thickness on the fly so you can have far more range without worrying about halos, and complete the diffuse GI and Radiance Cascade look.

Everything is a compensation, even though it seems over-engineered. Tonemapper conversion was initially meant as base image exposure and color control, but it is mostly unused now. I will not remove it, because it still helps older games that did not feature a conventional tonemapper.

This compensated pipeline also compensates for Nvidia/AMD's lack of regard towards users, because they do not care that their effect must be accumulated over many many frames, has extreme amounts of noise and has the CPU overhead and V-RAM usage straight out of a hellhole. This implementation aims to tackle that issue, but it will not get there if you, the users who companies screw over for pennies, do not help and contribute.
Give me performance data on Reddit or something, make pull requests, try improving this project for our own sake. I cannot measure every GPU, check every game, find every issue, but with your help it will get there over time. If you do not want to contribute to this project, you can still help by using this architecture to implement other advanced effects in ReShade. Many effects and pipeline designs are possible now, because we have a semi complete Compute Shader and G-Buffer is being rebuilt, so see what you can do with those and imporove them if need be. At the end of the day, this will go nowhere without a community, and I need your help to improve it. Many of you know graphics design or coding much better than me, and your skills, be it with AI or handwritten, are extremely appreciated.
I never accepted 1spp RT/PT as a good real time rendering method. The drawbacks simply outweigh the benefits and 1spp RT/PT is a very very bad compromise and they usually lack the backbone of a good lighting system like accurate materials and BRDF models, and even though it might seem hyperbolic, those implementations are just as good or bad as CRCGI, minus their access to native game engine data and 3D world space, both of which are engineered around in CRCGI. This shader is made with gameplay in mind, not screeenshots. Many people still use **60 tier GPUs, and many users are stuck in 8GB of VRAM. Do not let your GPU model dictate if you deserve good graphics. Decide it on your own and take control.

Comparison shots + some debug views:
[Docs/v5_Screenshots.md](Docs/v5_Screenshots.md).

Implementation and showcase in The Witcher 3 Remastered, not updated as frequently as this repo:
https://www.nexusmods.com/witcher3/mods/15843

## What you get

- **Bounced light.** Light from lit surfaces reaches nearby surfaces, and coloured surfaces tint their surroundings. A sunlit floor lights the ceiling above it; a red carpet warms the wall next to it.
- **Multibounce.** Light keeps bouncing over several frames, so rooms fill with light the way real rooms do, without colour running away in single-coloured spaces.
- **Sky light.** Open areas get a soft tint from the sky's actual colour, and enclosed areas stay dark.
- **CTAO.** Contact shadows, crevices and the darkening under ledges and overhangs, with no dark halos around thin objects (see below).
- **Off-screen memory.** What you just turned away from can still light what you're looking at, for a while.
- **Tonemapper conversion.** Optionally, the game's own tonemapper can be undone and replaced with another one.

## How it works, roughly

Every frame, CRCGI rebuilds what it can of the scene from the depth buffer (a fake G-Buffer): where each surface is, which way it faces, and how thick each object is. It estimates how the picture moved since the last frame by matching the image against the previous one, because ReShade has no access to the game's camera.

Light is traced with **radiance cascades**. Small probes sit on the surfaces and look around them in a set of fixed directions. The nearest cascade looks at many points but only a short distance away; each farther cascade looks at fewer points, but farther and in more directions. Where a ray from a near cascade travels past its range without hitting anything, the result of the next cascade takes over. This keeps the cost almost flat no matter how far the light travels, and it gives soft light without the grainy look of random rays.

The light that comes back is accumulated over a few frames, filtered so it follows the surfaces' edges, scaled up to the full resolution, and added to the game's picture. Most of this runs at a quarter of the screen resolution, which suits soft, diffuse light; only the parts that need sharp detail (normals, shadow edges and the final composite) run at the full resolution.

### The compute add-on

CRCGI comes in two builds. The **pixel shader** build is one normal ReShade effect that works everywhere ReShade does. The **compute** build moves almost all of the work into compute shaders through the CRCGI Compute Offload add-on, on DirectX 11, DirectX 12 and Vulkan (older DirectX games can use it through DXVK). Compute shaders can share work between neighbouring pixels, run several small passes together, and skip passes that aren't needed, which a plain ReShade effect can't do. Both builds run the same pipeline and read the same presets. The compute build is the faster one.

The add-on also lets you exclude the game's UI from the effect but it is sometimes broken as I am not as familiar with this kind of thing as I am familiar with mathematics, and also shows a timing breakdown, and has a **For Nerds** tab that lists every pass in order, like a GPU profiler, with its cost, what it computes, and a live view of what it produced.

## CTAO: the occlusion

CTAO (Chord-Thickness Ambient Occlusion) is the occlusion system built into CRCGI. It is also included on its own, as `CTAO.fx`.

Ordinary screen-space ambient occlusion has to guess how thick every object is, because the depth buffer only shows the front of things. If it guesses too thin, walls stop casting shadows; if it guesses too thick, a lamp post casts a shadow as wide as a house onto the wall behind it, and you get dark halos. Most effects settle on one compromise for everything.

CTAO measures the thickness instead. For every surface it finds the object's edges on screen and works out how deep the object probably is from how wide it is. A thin pole blocks light only as deep as a pole, and a wall blocks everything behind it. That measured thickness is what lets CTAO use a wide search radius without halos. It also uses the already calculated sky lighting data to occlude overhangs and tree based, or other such objects that need an upward shadow/occlusion treatment in a GI system.

## How it compares to the real thing

When it is calibrated carefully, CRCGI is a genuine alternative to The Witcher 3's own ray-traced GI and ambient occlusion. Its multibounce is richer, and its slight shimmer in dark areas ("boiling") is about the same or less. Where it falls behind is very thin geometry, such as Geralt's beard and hair: those are too thin for screen-space methods to measure reliably, so they can look noisier. Hair can also come out a little darker than without the effect. The game's own path-traced mode shows the same darkening on Jeraldo's beard and hair which is really funny, and CRCGI's is milder. All of this costs a fraction of what the ray-traced modes cost.

## What it can't do

CRCGI only knows what is on screen, so it can't be perfect.

- **Hidden things don't exist to it.** A light source behind a wall, or behind the camera, adds nothing once the off-screen memory has forgotten it. The memory follows the camera's turns but clears with fast motion, and it is also cleared on camera cuts. World space mode (default option) uses calculated camera metrics to make the offscreen projection more accurate.
- **The depth buffer is all the geometry it has.** Normals are rebuilt from depth, so very fine surface detail is lost, and thin features such as hair, grass and wires are hard to measure. The effect recognises them and deliberately treats them gently.
- **Motion is estimated from the picture.** ReShade gives no camera data or motion vectors, so very fast motion, moving characters and sudden lighting changes are where history gets thrown away and the image can get briefly noisier.
- **The field of view must be right.** The camera's field of view can't be read from the game. Set it in the Setup section, or let the automatic estimate follow it while the camera turns. FOV estimation works reliably enough to be enabled by default. It is recommended to set a rough FOV value within 5 degrees anyways.
- **It adds to the game's lighting.** The light it picks up is the light the game already drew, so a game with no light in a place gives CRCGI nothing to bounce there.

## Installing

Pick one build. They can't be installed at the same time.

**Pixel shader build (works everywhere):** copy Pixel Shaders contents into `reshade-shaders/Shaders`. Has an optional add-on with limited functionality. 

**Compute build (faster):**

1. Install ReShade with full add-on support.
2. Copy Compute Add-on file next to the game's executable.
3. Copy .fx and ComputeOffload in relevant folders, like how the release .zip is structured
4. For DirectX 8, 9 and 10 games, put DXVK next to the game and install ReShade for Vulkan. If it's unstable, use pixel shader version.

Tonemapper conversion and AO are provided as standalone effects. Don't use them together with CRCGI, it already contains both.

### Settings

The menu shows the basic settings. Navigate to the Add-on's For Nerds tab to enable advanced and expert controls. For Pixel Shader version, use preprocessor definitions.

A master slider at 0 turns its part off completely, as mentioned above. **GI Intensity** at 0 skips all the lighting work, and **Occlusion Amount** at 0 skips all the shadowing. With both at 0, CRCGI does nothing but the tonemapper conversion and costs almost nothing. 

The full technical description of the pipeline, every setting and every optimization is in [Docs/documentation.md](Docs/documentation.md). Integrating the add-on, or porting your own effect to it, is covered in [Docs/integration.md](Docs/integration.md).

## Test setup

My setup:

- Overclocked RTX A4000 Mobile (same as Desktop RTX 3060 Ti and RTX 4060 and RTX 3070 Mobile, maybe 10 percent better, 1665 MHz, 120 W core, 512 GB/s bandwidth)
- Intel i7-11850H
- The Witcher 3: Wild Hunt 5.01 for compute shader, Assassins Creed Director's Cut for pixel shader test.
- 1440p target resolution
- 5ms render time on average

Side note: in synthetic tests, 3050 Laptop 4GB was able to hit a rough 5ms output in 1080p, but in game testing is not done. It does however, indicate that Steam Deck can hit the 800p/30fps target in games, though it is untested.

VRAM usage and CPU overhead are basically irrelevant for this specific implementation of GI and AO. even if you have a high end GPU, you can use this instead of native RTGI for less CPU/VRAM dependancy.

## Informal Note

This is intended as an efficient way of using Radiance Cascade to trace rays, and was built out of passion and a need for such techniques to exist. I didn't know HLSL, but I could design a pipeline so Claude was used as a replacement. ReShade is s great platform to build these shaders on and being able to iterate, use trial and error to find out problems, and many other time effective ways of engineering. I liked modding games, and this specific project was intended, from the start, as a replacement for The Witcher 3 Remastered's lackluster overall GI system which can only be improved via Ray Tracing, which for a lot of us specifically in that game, leads to aggressive use of upscaling techniques which can diminish overall image quality. I would not use this shader in games such as Red Dead Redemption 2, Assassin's Creed Unity, Batman Arkham Knight, Battlefield 1 or many other games with impressive baked or dynamic lighting systems because it is not needed in those games to make them look and perform really good on today's systems. If you still want to use it in those games, I'd recommend approaching it as a complementary dynamic GI system to aid what the game lacks by itself. V-RAM in this technique is basically irrelevant and default rendering resolution doesn't need to be too high because diffuse GI is very soft and subtle anyways. The whole thing is also much more friendly to a screen space implementation compared to randomly traced rays, and many compensation techniques are used to make it actually usable and playable. This is not a screenshot tool. It has many options to be customized, and every parameter can be customized. Presets for this shader must be made to look playable, pleasant and overall, improve the atmosphere and augment the art style, not alter it. The main test bed of this project was The Witcher 3 Remastered, to improve lighting and mood without using Ray Tracing. I sincerely hope you enjoy using it as an augmentation to face-lift some of your favorite games. This project is born out of the love of the game (literally), the modding scene, and is inspired by all the greatly advanced effects that other, legendary developers have made, with their bare hands, wits and skill.


## Donation addresses

Solana (SOL):
GfStghsqwFTefnMgWH53rRb6hneG3v9hYkfQPJ2gNQco

Litecoin (LTC):
ltc1q87knxalld349jjpt0m5t0u6lrsfce6l3w7lufc

GRAM (TON):
UQDS1FTgar_vHWFTZtfPnO9UJIfSIWgxtckGxbWDcmzJrCFX

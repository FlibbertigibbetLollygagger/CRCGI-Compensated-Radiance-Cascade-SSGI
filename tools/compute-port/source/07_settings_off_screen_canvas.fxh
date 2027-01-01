//! Settings off screen canvas
// ============================================================================
// SECTION: Off-Screen Canvas
// What rays see when they leave the screen.
// ============================================================================

uniform int OffscreenCanvas <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Off\0Fading memory\0Permanent memory\0Permanent, world-space\0";
    ui_label = "Off-Screen Canvas";
    ui_tooltip = "Remembers the light (with its bounce) and depth of what left the screen in a border around it "
                 "(CRCGI_CANVAS_MARGIN percent per side). Rays that leave the screen march on through it and pick up light from it.\n"
                 "Fading memory: moved with the motion at the screen's border; the trust fades by Canvas Memory every frame.\n"
                 "Permanent memory: moved the same way; nothing fades with time. What left the screen is kept until the screen "
                 "shows that place again and refreshes it (anything that changed off screen stays as it was last seen).\n"
                 "Permanent, world-space: a cube map around the camera that stays fixed to the world, so everything seen so far is "
                 "remembered in every direction, also behind the camera: its light, shape, facing and occlusion. The camera's own "
                 "measured turn and movement (fitted to the whole screen each frame) keep it in place. Nothing fades with time or "
                 "speed; a change of the scene's light clears it (Canvas Light Change Clearing). It also tells the sky light which "
                 "directions are a ceiling and which are open sky (Sky Enclosure Detection).\n"
                 "Every mode empties the memory on a camera cut. Fading and Permanent memory also fade with camera speed "
                 "(Canvas Speed Fade).\n"
                 "See Shader View > Off-Screen Light Only for what it adds.";
> = 3;

uniform float CanvasPersistence <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.8; ui_max = 0.998; ui_step = 0.001;
    ui_label = "Canvas Memory (per frame)";
    ui_tooltip = "How long light that left the screen is remembered. Each frame the trust in it is multiplied by this (the light keeps "
                 "its full colour and brightness). 0.985 = half trust after about 0.8 s at 60 fps, 0.995 = about 2.3 s. Lower = safer "
                 "when the off-screen scene changes, higher = light stays longer. Fading memory only: the permanent modes keep "
                 "the trust a texel was stored with.";
> = 0.99;

uniform float CanvasStrength <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Light Strength";
    ui_tooltip = "How much a ray takes from the off-screen canvas compared with an on-screen hit (also scaled by how much that canvas "
                 "texel is still trusted, see Canvas Memory). 0 = canvas light ignored, 1 = like an on-screen hit.";
> = 0.8;

uniform float CanvasSpeedFade <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Speed Fade";
    ui_tooltip = "Forgets the canvas faster while the camera moves fast (racing games, fast traversal), where what was remembered no "
                 "longer lines up with the world. Above a camera speed of about 1.5 % of the screen height per frame (a turn of about "
                 "45 degrees per second at 60 fps) the trust shrinks every frame, exponentially: the faster the camera, the faster it "
                 "goes. 0 = off, 0.5 = a 90 degree per second turn halves the trust in about 0.3 s, 1 = twice as fast. Fading and Permanent memory "
                 "only: the world-space mode moves the memory with the camera's measured motion instead.";
> = 0.1;

uniform float CanvasOcclusion <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Occlusion Memory";
    ui_tooltip = "How much of the contact occlusion of what left the screen is stored in the canvas next to its light. A surface that was "
                 "enclosed (a doorway, the gap under a car, a corridor) keeps its darkness off screen: rays that pass at it or behind it "
                 "count as blocked by this share of its occlusion, so the GI near the screen border does not brighten when the occluders "
                 "around it leave the screen. The darkness fades with the trust in the canvas. 0 = only the light is remembered. Needs "
                 "Occlusion Amount above 0 (the occlusion pass is its source).";
> = 1.0;

uniform float CanvasLightClear <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Light Change Clearing";
    ui_tooltip = "How quickly remembered light is dropped when the light of the scene changes (a lamp switched on or off, lightning, a "
                 "door closing), as a camera cut drops everything. Measured as the change in brightness of what is on screen from one "
                 "frame to the next, wherever it moved to; slow exposure adaptation does not count. The remembered shapes stay and "
                 "keep blocking rays. 0 = light is remembered through any change. Permanent, world-space only.";
> = 0.25;

// Rays that leave the screen beyond the canvas pick up light times this from just outside the screen where they left it
// (the remembered canvas texel next to the border, otherwise the border pixel), as an on-screen hit (cascades 1-3 only).
static const float ScreenEdgeExtend = 0.8;


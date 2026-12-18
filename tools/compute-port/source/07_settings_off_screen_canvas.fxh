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
    ui_tooltip = "Remembers the light (with its bounce) and depth of what left the screen in a border around it\n"
                 "(CRCGI_CANVAS_MARGIN percent per side). Rays that leave the screen march on through it and pick up light from it.\n"
                 "Fading memory: moved with the motion at the screen's border; the trust fades by Canvas Memory every frame.\n"
                 "Permanent memory: moved the same way; nothing fades with time. What left the screen is kept until the screen\n"
                 "shows that place again and refreshes it (anything that changed off screen stays as it was last seen).\n"
                 "Permanent, world-space: every remembered point is moved by the camera's own measured motion (its turn, roll,\n"
                 "movement and zoom, fitted to the whole screen each frame) at its remembered distance, so near and far things\n"
                 "off screen move apart the way they do in the world. Nothing fades with time or speed; a point is only forgotten\n"
                 "when it would come from outside the canvas. Where the motion fit is uncertain (very little texture on screen) it\n"
                 "moves the memory like Permanent memory for that frame.\n"
                 "Every mode empties the memory on a camera cut. Fading and Permanent memory also fade with camera speed\n"
                 "(Canvas Speed Fade).\n"
                 "See Normals / Canvas View > Off-Screen Light Only for what it adds.";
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
> = 0.9;

uniform float CanvasSpeedFade <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Speed Fade";
    ui_tooltip = "Forgets the canvas faster while the camera moves fast (racing games, fast traversal), where what was remembered no "
                 "longer lines up with the world. Above a camera speed of about 1.5 % of the screen height per frame (a turn of about "
                 "45 degrees per second at 60 fps) the trust shrinks every frame, exponentially: the faster the camera, the faster it "
                 "goes. 0 = off, 0.5 = a 90 degree per second turn halves the trust in about 0.3 s, 1 = twice as fast. Fading and Permanent memory "
                 "only: the world-space mode moves the memory with the camera's measured motion instead.";
> = 0.55;

uniform float CanvasOcclusion <
    ui_category = "Off-Screen Canvas"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Canvas Occlusion Memory";
    ui_tooltip = "How much of the contact occlusion of what left the screen is stored in the canvas next to its light. A surface that was "
                 "enclosed (a doorway, the gap under a car, a corridor) keeps its darkness off screen: rays that pass at it or behind it "
                 "count as blocked by this share of its occlusion, so the GI near the screen border does not brighten when the occluders "
                 "around it leave the screen. The darkness fades with the trust in the canvas. 0 = only the light is remembered. Needs "
                 "Occlusion Amount above 0 (the occlusion pass is its source).";
> = 0.85;

// Rays that leave the screen beyond the canvas pick up light times this from just outside the screen where they left it
// (the remembered canvas texel next to the border, otherwise the border pixel), as an on-screen hit (cascades 1-3 only).
static const float ScreenEdgeExtend = 0.8;


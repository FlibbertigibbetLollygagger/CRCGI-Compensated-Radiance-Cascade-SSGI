//! Settings depth separation
// ============================================================================
// SECTION: Depth Separation
// What blocks rays and which surfaces exchange light.
// ============================================================================

uniform float DepthSeparationLimit <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 20.0;
    ui_label = "Depth Separation Limit";
    ui_tooltip = "A surface only receives bounce from something close to it in depth, measured relative to distance. At this value the "
                 "bounce has faded to zero, so a character or pole far in front of a wall no longer tints it. Lower = stricter. 20 = "
                 "effectively off.\n"
                 "Long draw distances (a road running to the horizon) need a high value. See also Far Cascade Separation Relax and "
                 "Foreground-to-Background Block.";
> = 0.83;

uniform float DepthSeparationSoftness <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0;
    ui_label = "Depth Separation Softness";
    ui_tooltip = "How gradually the bounce fades out before the Depth Separation Limit. 1 = it starts fading at 0. A small value = full "
                 "strength, then a sharp drop near the limit.";
> = 0.725;

uniform float ForegroundBleedBlock <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Foreground-to-Background Block";
    ui_tooltip = "Extra strictness when the light comes from something closer to the camera than the surface receiving it. 0 = the same "
                 "limit both ways, 1 = the limit shrinks to 40% for foreground emitters. Stops foreground objects from painting the "
                 "background.";
> = 0.885;

uniform float DepthSeparationFarRelax <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Far Cascade Separation Relax";
    ui_tooltip = "Light that travels far across the screen usually comes from a surface at a different depth (the far end of a street or "
                 "track), so the Depth Separation Limit rejects far hits much more often than near ones and the far cascades lose "
                 "energy. This raises the limit for the far cascades: it is multiplied by 1 plus this times the cascade number. 0 = the "
                 "same limit in every cascade.";
> = 0.15;

uniform float DepthTolScaling <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Relative Depth Tolerances (long draw distance)";
    ui_tooltip = "Fixes depth checks on games with a very long far plane (racing, flight, open worlds). Ray Depth Drift Limit and the "
                 "small offsets in the depth comparisons are written in absolute linear depth. When the whole area around the camera "
                 "sits at depth 0.001-0.05 those values are bigger than the geometry there: nothing is separated, and everything near "
                 "the car looks flat.\n"
                 "1 = every one of them is scaled by the depth of the surface being tested (relative to Tolerance Reference Depth), so "
                 "they hold at any distance. 0 = absolute units.";
> = 0.05;

uniform float DepthTolReference <
    ui_category = "Depth Separation"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.001; ui_max = 1.0; ui_step = 0.001;
    ui_label = "Tolerance Reference Depth";
    ui_tooltip = "The linear depth at which the depth checks keep exactly the value on their own sliders while Relative Depth Tolerances "
                 "is above 0. Nearer surfaces get proportionally smaller tolerances, farther ones larger. Set it to the depth where your "
                 "slider values already look right (the typical depth around the car or the camera). Does nothing while Relative Depth "
                 "Tolerances is 0.";
> = 0.035;

// ============================================================================
// SECTION: Hit Detection
// When a ray counts as a hit: thickness, facing, ray depth model.
// ============================================================================

uniform int SilhouetteSearchSteps <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 1; ui_max = 6;
    ui_label = "Thickness Search Range";
    ui_tooltip = "How far the shader searches for an object's edges in eight directions (along x, y and both diagonals), to measure how thick it is: values 1 "
                 "to 6 search up to 1, 2, 4, 8, 16 or 32 full-resolution pixels. An edge beyond the range counts as lying at its end, "
                 "so a wider object gets the thickness the range proves (the least it can be), then Object Thickness Cap. A longer "
                 "search measures wider objects exactly and costs more depth reads.";
> = 6;

uniform float SilhouetteDepthGap <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 0.2;
    ui_label = "Thickness Silhouette Gap";
    ui_tooltip = "How far behind the object (relative to its depth, and to its own surface "
                 "plane) a pixel must be to count as the object's edge. Lower finds subtler edges but starts mistaking steep slopes and "
                 "depth noise for edges. Higher only finds clear edges.";
> = 0.1;

uniform float ThinObjectScale <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 8.0;
    ui_label = "GI Object Thickness Scale";
    ui_tooltip = "Multiplies the measured thickness. Higher = thin objects get a wider hit "
                 "band (rays hit them more easily). Lower = rays pass behind them more easily.\n"
                 "The result is still limited by Object Thickness Cap, so once the measured thickness times this reaches the cap, "
                 "raising it further changes nothing.";
> = 1.29;

uniform float ObjectThickness <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.005; ui_max = 1.0;
    ui_label = "Object Thickness Cap";
    ui_tooltip = "The most thickness a surface is given, as a fraction of its own depth: the upper limit of the measured thickness "
                 "(Thickness Search Range). The ray's own step and the surface slope add on top of it, and Max Hit Thickness limits the "
                 "total.\n"
                 "Raise it if rays pass through thin objects and miss them. Too high and rays hit surfaces from far behind them (dark "
                 "halos). If it is equal to or above Max Hit Thickness, Max Hit Thickness decides and this changes nothing.";
> = 0.01;

uniform float HitFrontTolerance <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Hit Front Tolerance";
    ui_tooltip = "How far IN FRONT of a surface, as a fraction of its hit band, a ray may stop and still count as a hit. 0 = the ray "
                 "must be inside the band. Raise it if rays miss grazing surfaces (floors seen at a low angle) because they stop just "
                 "short.";
> = 0.15;

uniform float HitThicknessCap <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.05; ui_max = 1.0; ui_step = 0.01;
    ui_label = "Max Hit Thickness (fraction of depth)";
    ui_tooltip = "The most any hit band may be thick, as a fraction of the surface's own depth, whatever it is made of (object "
                 "thickness, the ray's step, the surface slope). It matters for the long steps of the far cascades and for anything "
                 "close to the camera, where the band can grow bigger than the surface's own depth and rays hit the character or the "
                 "grass next to the camera from far behind, which darkens everything around the player and makes the far cascades "
                 "splotchy. Lower = stricter. 1 = effectively off.\n"
                 "If Object Thickness Cap plus the ray step is already below this, this changes nothing.";
> = 0.35;

uniform float FacingCheckIntensity <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 1.0;
    ui_label = "Facing Check Intensity";
    ui_tooltip = "How much a surface that faces away from the ray is dimmed. 0 = off (back-facing hits give full light). 1 = fully "
                 "respected: the back of a lit surface bounces little light. Very thin objects fade the check out, because their normals "
                 "are unreliable. Facing Check Steepness and Facing Check Bias do nothing at 0.";
> = 1.0;

uniform float FacingCheckSlope <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.25; ui_max = 8.0;
    ui_label = "Facing Check Steepness";
    ui_tooltip = "How sharply a hit switches between front-facing and back-facing. The facing weight is the dot product of the hit "
                 "normal and the ray, times this, plus Facing Check Bias, limited to 0-1. Higher = a sharper switch.";
> = 0.87;

uniform float FacingCheckBias <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "slider"; ui_min = -1.0; ui_max = 1.0;
    ui_label = "Facing Check Bias";
    ui_tooltip = "How much light a surface seen exactly edge-on still gives (the added term of the facing weight, see Facing Check "
                 "Steepness). Raise it so grazing hits still bounce, lower it to cut them.";
> = 0.6;

uniform int RayDepthModel <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "combo";
    ui_items = "Slope heuristic (changing FOV)\0Perspective-correct\0";
    ui_label = "Ray Depth Model";
    ui_tooltip = "Where in depth a ray is when it reaches a point on screen.\n"
                 "Slope heuristic: the perspective curve of a ray at the centre of the screen, with Ray Depth Slope standing in for the "
                 "field of view. It does not read the Field of View, so it keeps working in games whose field of view changes all the "
                 "time (zoom, sprint, cutscenes) where no single Field of View value is right.\n"
                 "Perspective-correct: the exact depth of the 3D ray there, from the Field of View. Best when the Vertical Field of View "
                 "is set correctly; rays start lifted off the surface by Perspective Ray Lift.\n"
                 "Both scale with the depth of the surface, so near and far geometry behave the same. Ray Depth Drift Limit caps both.";
> = 1;

uniform float PerspectiveLift <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.0; ui_max = 4.0;
    ui_label = "Perspective Ray Lift (texels)";
    ui_tooltip = "Only used with Perspective-correct. How far rays start off the surface along its normal, in texels. Higher avoids rays "
                 "hitting their own surface on curved or noisy geometry (self-shadow speckle). Too high loses contact bounce.";
> = 0.8;

uniform float RayDepthSlope <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.2; ui_max = 4.0; ui_step = 0.01;
    ui_label = "Ray Depth Slope (per screen height)";
    ui_tooltip = "Only used with the Slope heuristic. How fast a ray recedes (or approaches) as it crosses the screen, relative to the "
                 "depth it started at: the view-plane height of the screen, 2 x tan(vertical FOV / 2). 1.15 matches 60 degrees, 1.68 "
                 "matches 80, 2.86 matches 110. In a game whose field of view changes, pick a value near the middle of its range: the "
                 "curve keeps its perspective shape, only its rate is off by the ratio. Higher = rays leave the surface plane sooner.";
> = 1.15;

uniform float RayDepthDriftLimit <
    ui_category = "Hit Detection"; ui_category_closed = true;
    ui_type = "slider"; ui_min = 0.02; ui_max = 10.0;
    ui_label = "Ray Depth Drift Limit";
    ui_tooltip = "Caps how far a ray's expected depth may drift from the surface it started on, however far it travels, so long rays "
                 "cannot leave the depth range of everything on screen. Used by both ray depth models. Games spread depth differently, "
                 "so very long draw distances may need a different value (or Relative Depth Tolerances).";
> = 0.08;


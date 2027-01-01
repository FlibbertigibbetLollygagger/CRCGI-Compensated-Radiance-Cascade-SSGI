"""Which settings each menu level shows, and how tooltips are wrapped.

The menu has three levels (the add-on's For Nerds tab switches them as User Control Level):
  - basic:    always shown (BASIC_SETTINGS);
  - (ADV):    shown with CRCGI_ADVANCED_SETTINGS=1 or CRCGI_EXPERT_MODE=1 (ADV_SETTINGS);
  - (EXPERT): shown with CRCGI_EXPERT_MODE=1 only (EXPERT_SETTINGS): the calibration of the pipeline itself.
The Debug sections are shown at every level. A section whose settings are all hidden carries the tag of the level that shows them.
Every setting keeps its value while hidden. A setting in none of the three lists stops the generator, so a new setting is placed on
purpose. Which sections start collapsed is set in the source (ui_category_closed): all of them except Setup and Debug.
"""

import re
import textwrap

from fxsource import parse_uniforms


BASIC_SETTINGS = frozenset("""
FieldOfView AutoFOV SkyDepthThreshold Intensity DarkSurfacesBlock GITemperature
Multibounce MultibounceAmount OcclusionAmount OcclusionPenumbra SkyOcclusionTolerance ProcessSkyColor
SkyColorSource SkyCustomColor SkyBlend SkySaturation SkyColorInfluence GIDistanceCutoff
GIDistanceFadeWidth OcclusionDistanceCutoff OcclusionDistanceFadeWidth DepthSeparationLimit MergeEnergyCarry OffscreenCanvas
CanvasPersistence EmitterThreshold EmitterBoost DebugView DebugGain CascadeDebugLevel
CascadeDebugMode DebugAlbedo OcclusionDebugView ShaderDebugView SkyMapOn
""".split())

ADV_SETTINGS = frozenset("""
FogDimsLighting FogVeilFallback ConvertTonemapper GameTonemap OutputTonemap AutoFOVResponse AutoFOVStrictness
DarkAreaBoost DarkAreaThreshold GIHeadroomRolloff HeadroomFloor MatchMidGrey KeepClippedWhites
PickupAfterConversion EmitterColorBoost SurfaceBounceThreshold TMDither InputExposure OutputExposure
OutputContrast OutputSaturation ReinhardWhite HableShoulder HableToe HableWhite
GT7Shoulder GT7LinearSection GT7Toe UchContrast UchLinearStart UchLinearLength
UchToe AgXLook HDRInputMode HDRPaperWhite HDRPeakNits HDRPickupBoost
HDRPickupRange MultibounceAlbedo BounceContrast BouncePivot BounceMaxGain SaturationBoost
MergeColorCarry BlueFilter BlueFilterHue BlueFilterWidth RedFilter RedFilterHue
RedFilterWidth GreenFilter GreenFilterHue GreenFilterWidth AlbedoResponse OcclusionSurroundTexels
ContactThinRejection BroadRangeTexels BroadStrength ContactRadiusTexels SkyOcclusionContrast SkyMapBrightness
CanvasStrength CanvasSpeedFade CanvasOcclusion CanvasLightClear EdgeAA EdgeAAQuality
RaysPerCell StepsNear StepsFar CascadeReach AdaptiveRays
""".split())

EXPERT_SETTINGS = frozenset("""
MultibounceFromCascade MultibounceSpread MultibounceSurfaceMatch ContactBiasTexels BitmaskSlices BitmaskSteps
BroadSteps BitmaskStepPower BitmaskThickness SkyVisibilityNorm SkyEnclosure SkyDirLow
SkyDirHigh SkyEdgeFade ProximityCameraDistanceInfluence HitDistanceFalloff PreFilterGamma PickupBlurTexels
EmitterSensitivity EmitterBrightnessInfluence EmitterColorInfluence EmitterVisibilityInfluence EmitterOcclusionInfluence LightResponse
DiffuseModel DiffuseRoughness RoughnessDetail MaxSampleLuminance RelitBias RelitReflectance
RelitDetail RelitDetailRadius RelitKeepBright ReachStartCascade CascadeOverlap StartJitterAmount
ConeFootprint MaxConeMip GatherSmoothing BilinearDirectionMerge ProbeDepthSharpness ProbeWeightMode
ProbeNormalPower MergeSharpnessFalloff MergeHorizon EnergyCarryStart MergeVisibility MergeVisibilityTolerance
MergeSkyTolerance DepthSeparationSoftness ForegroundBleedBlock DepthSeparationFarRelax DepthTolScaling DepthTolReference
SilhouetteSearchSteps SilhouetteDepthGap ThinObjectScale ObjectThickness HitFrontTolerance HitThicknessCap
FacingCheckIntensity FacingCheckSlope FacingCheckBias RayDepthModel PerspectiveLift RayDepthSlope
RayDepthDriftLimit SilhouetteAngle SmoothNormals NormalSmoothTexels NormalSmoothEdgeStop UpsampleMode
UpsampleDepthSharpness UpsampleNormalPower TemporalOn OcclusionTemporalFrames OcclusionBlur OcclusionDepthSharpness
TemporalFrames TemporalLightGuard TemporalDepthGuard MotionRejection TemporalJitter FarAccumStart
FarAccumGrowth FarJitter DenoiseIterations DenoiseBlurStrength DenoiseStep DenoiseVarianceGuide
DenoiseDepthScale DenoiseDepthMode DenoiseDepthSharpness DenoiseNormalPower CascadeBlurNear CascadeBlurFar
CascadeEdgeNear CascadeEdgeFar CascadeFramesNear CascadeFramesFar CascadeGuardNear CascadeGuardFar
CascadeJitterNear CascadeJitterFar Interpolation InterpolationStage InterpolateNear InterpolateFar
""".split())

ADV_HIDDEN = '#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE\n    hidden = true;\n#endif\n'
EXPERT_HIDDEN = '#if !CRCGI_EXPERT_MODE\n    hidden = true;\n#endif\n'

def hidden_block(lv):
    return {'basic': '', 'adv': ADV_HIDDEN, 'expert': EXPERT_HIDDEN}[lv]


def is_debug(category):
    return category.startswith('Debug')


def level(name, category):
    """'basic', 'adv' or 'expert'."""
    if is_debug(category) or name in BASIC_SETTINGS:
        return 'basic'
    if name in ADV_SETTINGS:
        return 'adv'
    if name in EXPERT_SETTINGS:
        return 'expert'
    raise SystemExit('settings: %s is in no menu level (BASIC_SETTINGS, ADV_SETTINGS or EXPERT_SETTINGS in settings.py)' % name)


def format_ui(text):
    def wrap_tooltip(match):
        raw = ''.join(re.findall(r'"((?:[^"\\]|\\.)*)"', match.group(1)))
        lines = []
        for line in raw.split(r'\n'):
            lines.extend(textwrap.wrap(line, 92, break_long_words=False, break_on_hyphens=False) or [''])
        return 'ui_tooltip = "' + r'\n'.join(lines) + '";'

    levels = {}
    for u in reversed(parse_uniforms(text)):
        start, end = u['start'], u['end']
        declaration = text[start:end]
        declaration = re.sub(r'ui_tooltip\s*=\s*((?:"(?:[^"\\]|\\.)*"\s*)+);', wrap_tooltip, declaration)
        c = re.search(r'ui_category\s*=\s*"([^"]*)"', declaration)
        if c and re.search(r'\bui_label\s*=', declaration):
            lv = level(u['name'], c.group(1))
            levels.setdefault(c.group(1), set()).add(lv)
            if lv != 'basic':
                tag = ' (ADV)' if lv == 'adv' else ' (EXPERT)'
                declaration = re.sub(r'(ui_label\s*=\s*")([^"]*)(")', r'\1\2' + tag + r'\3', declaration)
            block = hidden_block(lv)
            if block:
                if re.search(r'\bhidden\s*=', declaration):
                    raise SystemExit('settings: %s declares hidden itself' % u['name'])
                close = declaration.rindex('>')
                declaration = declaration[:close] + block + declaration[close:]
        text = text[:start] + declaration + text[end:]
    # A section with no basic setting is hidden at the basic level too, so it carries the tag of the lowest level that shows it.
    for category, lvs in levels.items():
        if 'basic' in lvs:
            continue
        tag = ' (ADV)' if 'adv' in lvs else ' (EXPERT)'
        text = text.replace('ui_category = "%s";' % category, 'ui_category = "%s%s";' % (category, tag))
    return text

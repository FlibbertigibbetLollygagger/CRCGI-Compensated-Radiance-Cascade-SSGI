"""Which settings each menu level shows, and how tooltips are wrapped.

The menu has three levels:
  - basic:  always shown;
  - (ADV):  shown with CRCGI_ADVANCED_SETTINGS=1 (or CRCGI_EXPERT_MODE=1);
  - expert: shown with CRCGI_EXPERT_MODE=1 only. These are the settings the reference tuning of three games (Assassin's Creed,
            Red Dead Redemption, The Witcher 3) left at one and the same value: they hold the calibration of the pipeline itself,
            not of a game.
The Debug sections are shown at every level. A section whose settings are all hidden carries the tag of the level that shows them.
Every setting keeps its value while hidden.
"""

import re
import textwrap

from fxsource import parse_uniforms


BASIC_SETTINGS = frozenset("""
FieldOfView SkyDepthThreshold Intensity ShadowAmount ShadowMethod ConvertTonemapper GameTonemap
OutputTonemap OutputExposure OutputContrast OutputSaturation SaturationBoost BlueFilter
BlueFilterHue BlueFilterWidth RedFilter RedFilterHue RedFilterWidth GreenFilter
GreenFilterHue GreenFilterWidth GITemperature SkyColorSource
SkyCustomColor SkyBlend SkySaturation SkyColorInfluence GIDistanceCutoff ShadowDistanceCutoff DepthSeparationLimit
AutoFOV EmitterThreshold DepthTolScaling DepthTolReference RayDepthModel
RayDepthSlope CascadeReach
""".split())

# The settings all three reference tunings agree on (CRCGI_EXPERT_MODE). Setup and the tonemapper choice stay where they were: they
# are set once per game, whatever value the three references happened to share.
EXPERT_SETTINGS = frozenset("""
AdaptiveRays AgXLook AutoFOVResponse AutoFOVStrictness BilinearDirectionMerge BitmaskSlices BitmaskSteps BlueFilterWidth
BounceMaxGain BouncePivot CanvasPersistence CanvasShadow CanvasSpeedFade CascadeOverlap CascadeReach ConeFootprint
ContactRangeTexels DarkAreaBoost DarkAreaThreshold DarkSurfacesBlock DenoiseBlurStrength DenoiseDepthMode DenoiseDepthScale
DenoiseDepthSharpness DenoiseIterations DenoiseNormalPower DenoiseStep DenoiseVarianceGuide DepthSeparationFarRelax
DepthSeparationLimit DepthSeparationSoftness DepthTolReference DepthTolScaling EdgeAAQuality EmitterBoost EmitterSensitivity
EnergyCarryStart FacingCheckBias FacingCheckIntensity FacingCheckSlope FarAccumStart FogDimsLighting ForegroundBleedBlock
GIDistanceFadeWidth GIHeadroomRolloff GITemperature GT7LinearSection GT7Shoulder GT7Toe GatherSmoothing HDRInputMode
HDRPaperWhite HDRPeakNits HDRPickupBoost HDRPickupRange HableShoulder HableToe HableWhite HeadroomFloor HitDistanceFalloff
HitFrontTolerance HitThicknessCap InputExposure KeepClippedWhites MatchMidGrey MaxConeMip MaxSampleLuminance MergeEnergyCarry
MergeHorizon MergeSharpnessFalloff MergeVisibility MergeVisibilityTolerance MotionRejection Multibounce MultibounceAlbedo
MultibounceAmount MultibounceFromCascade MultibounceSpread MultibounceSurfaceMatch NormalSmoothEdgeStop NormalSmoothTexels
ObjectThickness OffscreenCanvas OutputContrast OutputExposure OutputSaturation PerspectiveLift PickupAfterConversion
PickupBlurTexels PreFilterGamma ProbeDepthSharpness ProbeNormalPower ProbeWeightMode ProcessSkyColor
ProximityCameraDistanceInfluence RayDepthDriftLimit RayDepthModel RayDepthSlope RaysPerCell ReachStartCascade ReinhardWhite
RelitBias RelitDetail RelitDetailRadius RelitKeepBright RelitReflectance ShadowDistanceFadeWidth ShadowMethod SilhouetteAngle
SilhouetteDepthGap SilhouetteSearchSteps SkyBlend SkyColorInfluence SkyColorSource SkyCustomColor SkyDirHigh SkyDirLow
SkyEdgeFade SkyMapBrightness SkyMapOn SkyOcclusionContrast SkySaturation SkyVisibilityNorm SmoothNormals StartJitterAmount
StepsFar StepsNear TMDither TemporalDepthGuard TemporalLightGuard TemporalOn ThinObjectScale UchContrast UchLinearLength
UchLinearStart UchToe UpsampleDepthSharpness UpsampleMode UpsampleNormalPower
""".split())

ADV_HIDDEN = '#if !CRCGI_ADVANCED_SETTINGS && !CRCGI_EXPERT_MODE\n    hidden = true;\n#endif\n'
EXPERT_HIDDEN = '#if !CRCGI_EXPERT_MODE\n    hidden = true;\n#endif\n'


def is_debug(category):
    return category.startswith('Debug')


def level(name, category):
    """'basic', 'adv' or 'expert'."""
    if is_debug(category):
        return 'basic'
    if name in EXPERT_SETTINGS:
        return 'expert'
    if name in BASIC_SETTINGS:
        return 'basic'
    return 'adv'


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
                if re.search(r'\bhidden\s*=', declaration):
                    raise SystemExit('settings: %s declares hidden itself' % u['name'])
                close = declaration.rindex('>')
                declaration = declaration[:close] + (ADV_HIDDEN if lv == 'adv' else EXPERT_HIDDEN) + declaration[close:]
        text = text[:start] + declaration + text[end:]
    # A section with no basic setting is hidden at the basic level too, so it carries the tag of the lowest level that shows it.
    for category, lvs in levels.items():
        if 'basic' in lvs:
            continue
        tag = ' (ADV)' if 'adv' in lvs else ' (EXPERT)'
        text = text.replace('ui_category = "%s";' % category, 'ui_category = "%s%s";' % (category, tag))
    return text

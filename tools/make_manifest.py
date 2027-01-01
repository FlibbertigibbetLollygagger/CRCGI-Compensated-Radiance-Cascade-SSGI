#!/usr/bin/env python3
"""Writes manifest.ini, the release description for downloaders. Run from anywhere: python tools/make_manifest.py"""
from pathlib import Path
import re, sys

ROOT = Path(__file__).resolve().parents[1]

# Edit these for each release.
VERSION, BUILD = "5.0", "5.14"
PACKAGE = "CRCGI-v%s.zip" % BUILD.replace(".", "_")
TOP = "CRCGI-v5.0"                                   # top folder inside the package
VARIANTS = [("pixel", "Pixel Shaders", "Pixel-shader build. Keep all files together."),
            ("compute", "Compute Shader", "Compute build. Needs its add-on (ReShade 6.9 or later)."),
            ("standalone", "Standalone Bits", "CTAO and tonemapper on their own.")]

# Plain-language notes, newest first. Keys match the headings in Docs/CHANGELOG.md.
NOTES = {
 "v5.0": ["Major lighting upgrade with more accurate light and materials", "Much better off-screen memory that surrounds the camera", "Faster occlusion, a fixed pixel build and an improved add-on"],
 "v4.9": ["Cleaner bounced light around shadow edges, with a soft sheen on smooth surfaces", "Leaves and cloth glow when lit from behind, and distant terrain no longer darkens interiors", "Less delay in sky shading, and added a fog dimming checkbox"],
 "v4.8": ["Bounced light blends into surfaces and keeps their color", "Natural lighting defaults, less trailing on dark surfaces and automatic fog dimming"],
 "v4.7": ["More stable light between facing walls and brighter lamps at night", "More natural color bleeding and updated quality presets"],
 "v4.6": ["Fixed the nearest light layer covering everything at some settings"],
 "v4.5": ["Walls and steps now block distant light more reliably"],
 "v4.4": ["New color transfer control and reworked light transfer over distance"],
 "v4.3": ["New control for how thin objects like grass receive shading", "Steadier shading under TAA and upscalers"],
 "v4.2": ["Reduced color trails left behind by moving objects"],
 "v4.1": ["Less shimmer under DLSS, FSR and TAA"],
 "v4.0": ["New default look and improved occlusion", "Simpler menu that opens on Basic, with standalone CTAO and tonemapper"],
}

def changelog_versions():
    text = (ROOT / "Docs" / "CHANGELOG.md").read_text(encoding="utf-8")
    found = [m.group(1) for m in re.finditer(r"(?m)^## (v[45][^\n]*?)\s*$", text)]
    return found

def main():
    missing = [v for v in changelog_versions() if v not in NOTES]
    if missing:
        sys.exit("No plain-language notes for: " + ", ".join(missing))
    out = ["# CRCGI release manifest. Lines starting with # are comments.", "",
           "[release]",
           "# version: the public release number", "version=" + VERSION,
           "# build: number in the package file name (5.14 = CRCGI-v5_14.zip)", "build=" + BUILD,
           "# package: the file to download", "package=" + PACKAGE]
    for key, folder, about in VARIANTS:
        path = ROOT / folder
        files = sorted(f.name for f in path.iterdir() if f.is_file())
        if not files:
            sys.exit("Empty folder: " + folder)
        out += ["", "[%s]" % key, "# " + about,
                "# path: folder inside the package", "path=%s/%s" % (TOP, folder),
                "# file_count: number of files listed below", "file_count=%d" % len(files)]
        out += ["file%d=%s" % (i, n) for i, n in enumerate(files, 1)]
    out += ["", "# Changelog sections are listed newest first. The section name is the release; change1, change2... are its notes."]
    for name, notes in NOTES.items():
        out += ["", "[changelog %s]" % name] + ["change%d=%s" % (i, n) for i, n in enumerate(notes, 1)]
    (ROOT / "manifest.ini").write_text("\n".join(out) + "\n", encoding="utf-8")
    print("wrote manifest.ini: %d releases, package %s" % (len(NOTES), PACKAGE))

if __name__ == "__main__":
    main()

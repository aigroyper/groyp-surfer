#!/usr/bin/env python3
"""Copy the Lucide icons that Groyp Surfer uses into GroypSurfer/Icons.xcassets/Lucide.

The list of icons is the raw values of the `Lucide` enum in GroypSurfer/UI/Lucide.swift.
A name ending in "-fill" is the base icon with its shapes filled.

    scripts/import-lucide.py                 # download the pinned lucide-static release
    scripts/import-lucide.py path/to/icons   # or use a folder of Lucide SVGs

Lucide is ISC licensed; its license is kept in GroypSurfer/Resources/Licenses/Lucide-LICENSE.txt.
"""
import io, json, re, shutil, sys, tarfile, urllib.request
from pathlib import Path

VERSION = "1.73.0"
TARBALL = f"https://registry.npmjs.org/lucide-static/-/lucide-static-{VERSION}.tgz"
ROOT = Path(__file__).resolve().parent.parent
ENUM = ROOT / "GroypSurfer/UI/Lucide.swift"
CATALOG = ROOT / "GroypSurfer/Icons.xcassets"
FOLDER = CATALOG / "Lucide"
LICENSE = ROOT / "GroypSurfer/Resources/Licenses/Lucide-LICENSE.txt"


def wanted():
    names = []
    for line in ENUM.read_text().splitlines():
        m = re.match(r'\s*case (\w+)(?: = "([a-z0-9-]+)")?\s*$', line)
        if m:
            names.append(m.group(2) or m.group(1))
    return names


def load_sources(arg):
    if arg:
        folder = Path(arg)
        return {p.stem: p.read_text() for p in folder.glob("*.svg")}, (folder.parent / "LICENSE").read_text()
    data = urllib.request.urlopen(TARBALL).read()
    icons, license_text = {}, ""
    with tarfile.open(fileobj=io.BytesIO(data)) as tar:
        for m in tar.getmembers():
            if m.name.startswith("package/icons/") and m.name.endswith(".svg"):
                icons[Path(m.name).stem] = tar.extractfile(m).read().decode()
            elif m.name == "package/LICENSE":
                license_text = tar.extractfile(m).read().decode()
    return icons, license_text


def prepare(svg, filled):
    svg = re.sub(r"<!--.*?-->\s*", "", svg, flags=re.S)
    svg = re.sub(r'\s*class="[^"]*"', "", svg)
    # Template images only use alpha. Xcode's SVG compiler doesn't resolve currentColor.
    svg = svg.replace('stroke="currentColor"', 'stroke="#000000"')
    if filled:
        svg = svg.replace('fill="none"', 'fill="#000000"', 1)
    return svg.strip() + "\n"


def main():
    names = wanted()
    icons, license_text = load_sources(sys.argv[1] if len(sys.argv) > 1 else None)
    missing = [n for n in names if n.removesuffix("-fill") not in icons]
    if missing:
        sys.exit(f"Not in Lucide {VERSION}: {', '.join(missing)}")
    if FOLDER.exists():
        shutil.rmtree(FOLDER)
    FOLDER.mkdir(parents=True)
    if not (CATALOG / "Contents.json").exists():
        (CATALOG / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
    (FOLDER / "Contents.json").write_text(json.dumps(
        {"info": {"author": "xcode", "version": 1}, "properties": {"provides-namespace": True}}, indent=2) + "\n")
    for name in names:
        base = name.removesuffix("-fill")
        imageset = FOLDER / f"{name}.imageset"
        imageset.mkdir()
        (imageset / f"{name}.svg").write_text(prepare(icons[base], filled=name.endswith("-fill")))
        (imageset / "Contents.json").write_text(json.dumps({
            "images": [{"filename": f"{name}.svg", "idiom": "universal"}],
            "info": {"author": "xcode", "version": 1},
            "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"},
        }, indent=2) + "\n")
    LICENSE.parent.mkdir(parents=True, exist_ok=True)
    LICENSE.write_text(f"Lucide icons (lucide-static {VERSION}), https://lucide.dev\n\n{license_text}")
    print(f"Wrote {len(names)} icons to {FOLDER.relative_to(ROOT)}")


if __name__ == "__main__":
    main()

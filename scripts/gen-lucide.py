#!/usr/bin/env python3
"""Generate ui/gfx/parallax_lucide_icons.cc: Lucide icons as Chromium vector
icons, plus the table that swaps Chromium's own icons for them.

    scripts/gen-lucide.py [path/to/lucide-static/icons]

Without a folder, downloads the pinned lucide-static release from npm.
Lucide is ISC licensed (https://lucide.dev/license).

Each Chromium icon is matched by its base name: the generated name
("kBrowserToolsChromeRefreshOldIcon") without "k", "Icon" and variant
suffixes such as Old, ChromeRefresh, Refresh, Touch, Menu, Custom and
Flippable. A Lucide name ending in "-fill" is the icon drawn filled too.
"""
import io, re, sys, tarfile, urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

VERSION = "1.73.0"
TARBALL = f"https://registry.npmjs.org/lucide-static/-/lucide-static-{VERSION}.tgz"
OUT = Path(__file__).resolve().parent.parent / "build/src/ui/gfx/parallax_lucide_icons.cc"

# Chromium base name -> Lucide icon. Matches Parallax WebKit's choices where it
# has the same control (toolbar, menu, tabs).
MAP = {
    # Toolbar and navigation.
    "BackArrow": "chevron-left", "ArrowBack": "chevron-left",
    "ForwardArrow": "chevron-right", "ArrowForward": "chevron-right",
    "Reload": "rotate-cw", "Refresh": "rotate-cw", "NavigateStop": "x",
    "NavigateHome": "house", "Home": "house",
    # Parallax WebKit's browser menu button is the vertical ellipsis.
    "MoreVert": "ellipsis-vertical", "BrowserTools": "ellipsis-vertical",
    "BrowserToolsUpdate": "ellipsis-vertical", "BrowserToolsError": "ellipsis-vertical",
    "OverflowButton": "ellipsis-vertical", "MoreHoriz": "ellipsis",
    "Extension": "puzzle", "ChromeExtension": "puzzle",
    "DownloadToolbarButton": "circle-arrow-down", "Download": "circle-arrow-down",
    "FileDownload": "circle-arrow-down",
    "Star": "star", "StarActive": "star-fill", "StarFilled": "star-fill",
    "Bookmark": "star", "BookmarksLists": "star",
    "BookmarkManager": "folder", "BookmarksManager": "folder",
    "BookmarkAllTabs": "bookmark-plus", "ReadLaterAdd": "bookmark-plus",
    "ReadingList": "book-marked",
    "Link": "link", "AddLink": "link-2",
    "Share": "share", "ShareMac": "share", "IosShare": "share",
    "Search": "search", "FindInPage": "text-search", "ManageSearch": "text-search",
    "Tune": "sliders-horizontal", "SecurePageInfo": "sliders-horizontal",
    "PageInfo": "sliders-horizontal",
    "Http": "info", "NotSecureWarning": "triangle-alert",
    "Security": "shield", "NoEncryption": "lock-open",
    "Lock": "lock", "HttpsValid": "lock",
    "Dangerous": "octagon-alert",
    "Close": "x", "CloseRounded": "x", "TabClose": "x", "TabCloseNormal": "x",
    "CloseTab": "x", "CloseSmall": "x", "CloseGroup": "x", "IcClose": "x",
    "Cancel": "circle-x",
    "Add": "plus", "Add2": "plus", "NewTab": "plus", "NewTabInGroup": "plus",
    "AddCircle": "circle-plus",
    "NewWindow": "app-window", "NameWindow": "app-window",
    "Incognito": "eye-off", "NewIncognitoWindow": "eye-off",
    "TabSearch": "chevron-down", "TabSearchTabStrip": "chevron-down",
    "SplitTabButton": "columns-2", "SplitScene": "columns-2",
    # App menu.
    "History": "history", "Journeys": "history",
    "Settings": "settings", "Options": "settings",
    "Help": "circle-help", "ShowHelpMenuItem": "circle-help",
    "Exit": "log-out", "Logout": "log-out",
    "Print": "printer",
    "ZoomIn": "zoom-in", "ZoomOut": "zoom-out",
    "ZoomPlus": "plus", "ZoomMinus": "minus",
    "Fullscreen": "maximize-2", "OpenInFull": "maximize-2",
    "Cast": "cast", "MoreTools": "wrench", "HomeRepairService": "wrench",
    "PasswordManager": "key", "Key": "key",
    "DeveloperTools": "code", "Code": "code",
    "Performance": "gauge", "PerformanceSpeedometer": "gauge", "Speed": "gauge",
    "Edit": "pencil",
    "Copy": "copy", "ContentCopy": "copy", "Cut": "scissors", "ContentCut": "scissors",
    "Paste": "clipboard-paste", "ContentPaste": "clipboard-paste",
    "Delete": "trash-2", "TrashCan": "trash-2",
    "Folder": "folder", "FolderFilled": "folder", "FolderOpen": "folder-open",
    "MenuBook": "book-open-text",
    "SavePage": "download", "FileSave": "save",
    "QrCode": "qr-code", "QrcodeGenerator": "qr-code",
    "Translate": "languages", "GTranslate": "languages",
    "Info": "info", "InfoOutline": "info",
    "Warning": "triangle-alert", "WarningFilled": "triangle-alert",
    "Error": "circle-alert", "ErrorOutline": "circle-alert",
    "Feedback": "message-circle-question-mark", "SubmitFeedback": "message-circle-question-mark",
    "Report": "message-circle-question-mark",
    # People.
    "AccountCircle": "circle-user-round", "UserAccountAvatar": "circle-user-round",
    "AccountBox": "circle-user-round", "Person": "user", "PersonFilled": "user",
    "PersonAdd": "user-plus", "AccountAdd": "user-plus",
    "ManageAccounts": "user-cog", "AccountManage": "user-cog",
    "PeopleGroup": "users",
    # Page actions and permissions.
    "Visibility": "eye", "Eye": "eye", "VisibilityOff": "eye-off", "EyeCrossed": "eye-off",
    "Cookie": "cookie",
    "Mic": "mic", "MicFilled": "mic", "MicOff": "mic-off",
    "Camera": "camera", "PhotoCamera": "camera", "Videocam": "video",
    "Location": "map-pin", "LocationOn": "map-pin", "LocationOff": "map-pin-off",
    "Notifications": "bell", "NotificationsOff": "bell-off",
    "Keep": "pin", "KeepOff": "pin-off", "Pin": "pin", "Unpin": "pin-off",
    "Fingerprint": "fingerprint", "CreditCard": "credit-card", "Wallet": "wallet",
    "Notes": "sticky-note",
    # Arrows and checks.
    "KeyboardArrowDown": "chevron-down", "ExpandMore": "chevron-down",
    "ArrowDropDown": "chevron-down", "CaretDown": "chevron-down",
    "KeyboardArrowUp": "chevron-up", "ExpandLess": "chevron-up",
    "ArrowDropUp": "chevron-up", "CaretUp": "chevron-up",
    "KeyboardArrowRight": "chevron-right", "SubmenuArrow": "chevron-right",
    "ChevronRight": "chevron-right", "ArrowRight": "chevron-right",
    "KeyboardArrowLeft": "chevron-left",
    "KeyboardDoubleArrowRight": "chevrons-right",
    "Check": "check", "CheckSmall": "check", "MenuCheck": "check",
    "Remove": "minus",
    # Devices and windows.
    "Globe": "globe", "Public": "globe",
    "Devices": "monitor-smartphone", "DesktopWindows": "monitor", "Laptop": "laptop",
    "Smartphone": "smartphone", "Mobile": "smartphone",
    "MediaToolbarButton": "music",
    "OpenInNew": "square-arrow-out-up-right", "Launch": "square-arrow-out-up-right",
    "InstallDesktop": "monitor-down",
    "Sync": "refresh-cw", "Autorenew": "refresh-cw",
    "DockToRight": "panel-right", "DockToLeft": "panel-left",
    "RightPanelClose": "panel-right-close", "LeftPanelClose": "panel-left-close",
    "Toolbar": "panel-top",
    "Pause": "pause", "PlayArrow": "play", "Timer": "timer", "Hourglass": "hourglass",
    "Science": "flask-conical", "Bolt": "zap",
    "PictureInPictureAlt": "picture-in-picture-2",
    "Image": "image", "Send": "send",
    "ThumbUp": "thumbs-up", "ThumbDown": "thumbs-down",
    "Storefront": "store", "ShoppingBag": "shopping-bag",
    "Ungroup": "ungroup",
}

# Also generated, for Parallax's own controls (gfx::ParallaxLucideIcon).
EXTRA = [
    "copy-plus", "layers", "users", "sparkles", "undo-2", "file-x", "file-text",
    "message-square-more", "panel-top", "wrench", "import", "circle-user-round",
    "archive", "x", "plus", "minus", "maximize-2", "zoom-in", "text-search",
    "share", "link", "download", "key", "code", "gauge", "trash-2", "star",
    "folder", "bookmark-plus", "history", "settings", "circle-help", "info",
    "message-circle-question-mark", "printer", "app-window", "eye-off", "search",
    "circle-arrow-down", "puzzle", "log-out", "scissors", "copy", "clipboard-paste",
    "chevron-left", "chevron-right", "chevron-down", "mic", "audio-lines",
    "volume-2", "volume-x",
    "message-square-more",
]

NUM = re.compile(r"[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?")


def fmt(v):
    s = f"{v:.4f}".rstrip("0").rstrip(".")
    return "0" if s in ("-0", "") else s


def tokens(d):
    for m in re.finditer(r"[A-Za-z]|" + NUM.pattern, d):
        yield m.group(0)


def path_commands(d):
    """SVG path data -> list of (COMMAND, args) in absolute coordinates."""
    toks = list(tokens(d))
    out, i = [], 0
    x = y = sx = sy = 0.0
    cmd, last_ctrl, last_cmd = None, None, None

    def num():
        nonlocal i
        v = float(toks[i]); i += 1
        return v

    def flag():
        nonlocal i
        t = toks[i]
        if len(t) > 1:  # Flags are one digit, and may run into the next number.
            toks[i] = t[1:]
            return float(t[0])
        i += 1
        return float(t)

    while i < len(toks):
        if toks[i].isalpha():
            cmd = toks[i]; i += 1
            if cmd in "zZ":
                out.append(("CLOSE", [])); x, y = sx, sy; last_cmd = "Z"; continue
        rel = cmd.islower()
        c = cmd.upper()
        ox, oy = (x, y) if rel else (0.0, 0.0)
        if c == "M":
            x, y = ox + num(), oy + num(); sx, sy = x, y
            out.append(("MOVE_TO", [x, y])); cmd = "l" if rel else "L"
        elif c == "L":
            x, y = ox + num(), oy + num(); out.append(("LINE_TO", [x, y]))
        elif c == "H":
            x = ox + num(); out.append(("LINE_TO", [x, y]))
        elif c == "V":
            y = (y if rel else 0.0) + num(); out.append(("LINE_TO", [x, y]))
        elif c == "C":
            a = [ox + num(), oy + num(), ox + num(), oy + num(), ox + num(), oy + num()]
            out.append(("CUBIC_TO", a)); last_ctrl = (a[2], a[3]); x, y = a[4], a[5]
        elif c == "S":
            c1 = (2 * x - last_ctrl[0], 2 * y - last_ctrl[1]) if last_cmd in ("C", "S") else (x, y)
            a = [ox + num(), oy + num(), ox + num(), oy + num()]
            out.append(("CUBIC_TO", [c1[0], c1[1]] + a)); last_ctrl = (a[0], a[1]); x, y = a[2], a[3]
        elif c == "Q":
            a = [ox + num(), oy + num(), ox + num(), oy + num()]
            out.append(("QUADRATIC_TO", a)); last_ctrl = (a[0], a[1]); x, y = a[2], a[3]
        elif c == "T":
            c1 = (2 * x - last_ctrl[0], 2 * y - last_ctrl[1]) if last_cmd in ("Q", "T") else (x, y)
            a = [ox + num(), oy + num()]
            out.append(("QUADRATIC_TO", [c1[0], c1[1]] + a)); last_ctrl = c1; x, y = a
        elif c == "A":
            rx, ry, rot = num(), num(), num()
            large, sweep = flag(), flag()
            x, y = ox + num(), oy + num()
            out.append(("ARC_TO", [rx, ry, rot, large, sweep, x, y]))
        else:
            sys.exit(f"unsupported path command {cmd} in {d}")
        last_cmd = c
    return out


def element_commands(el):
    tag = el.tag.split("}")[-1]
    f = lambda k, dflt=0.0: float(el.get(k, dflt))
    if tag == "path":
        return path_commands(el.get("d"))
    if tag == "circle":
        return [("CIRCLE", [f("cx"), f("cy"), f("r")])]
    if tag == "ellipse":
        return [("OVAL", [f("cx"), f("cy"), f("rx"), f("ry")])]
    if tag == "rect":
        r = f("rx", el.get("ry", 0))
        return [("ROUND_RECT", [f("x"), f("y"), f("width"), f("height"), r])]
    if tag == "line":
        return [("MOVE_TO", [f("x1"), f("y1")]), ("LINE_TO", [f("x2"), f("y2")])]
    if tag in ("polyline", "polygon"):
        pts = [float(v) for v in NUM.findall(el.get("points"))]
        cmds = [("MOVE_TO", pts[:2])] + [("LINE_TO", pts[k:k + 2]) for k in range(2, len(pts), 2)]
        return cmds + ([("CLOSE", [])] if tag == "polygon" else [])
    sys.exit(f"unsupported element {tag}")


def icon_elements(name, svg, custom=False):
    filled = name.endswith("-fill")
    root = ET.fromstring(re.sub(r"<!--.*?-->", "", svg, flags=re.S))
    if custom:  # Parallax's own filled marks (parallax/icons/*.svg).
        box = [float(v) for v in root.get("viewBox").split()]
        lines = [f"CANVAS_DIMENSIONS, {int(round(max(box[2], box[3])))},"]
        for k, el in enumerate(el for el in root.iter() if el is not root):
            if k:
                lines.append("NEW_PATH,")
            for c, args in element_commands(el):
                lines.append(", ".join([c] + [fmt(a) for a in args]) + ",")
        return lines
    lines = ["CANVAS_DIMENSIONS, 24,"]
    shapes = [element_commands(el) for el in root.iter() if el is not root]
    first = True
    for style in (["fill", "stroke"] if filled else ["stroke"]):
        for cmds in shapes:
            if not first:
                lines.append("NEW_PATH,")
            first = False
            if style == "stroke":
                lines.append("STROKE, 2,")
            for c, args in cmds:
                lines.append(", ".join([c] + [fmt(a) for a in args]) + ",")
    return lines


def camel(name):
    return "k" + "".join(p.capitalize() for p in name.replace("-", "_").split("_")) + "LucideIcon"


def load(arg):
    if arg:
        return {p.stem: p.read_text() for p in Path(arg).glob("*.svg")}
    data = urllib.request.urlopen(TARBALL).read()
    icons = {}
    with tarfile.open(fileobj=io.BytesIO(data)) as tar:
        for m in tar.getmembers():
            if m.name.startswith("package/icons/") and m.name.endswith(".svg"):
                icons[Path(m.name).stem] = tar.extractfile(m).read().decode()
    return icons


def main():
    icons = load(sys.argv[1] if len(sys.argv) > 1 else None)
    here = Path(__file__).resolve().parent  # scripts/ -> ../icons
    folder = here / "icons" if (here / "icons").is_dir() else here.parent / "icons"
    custom = {p.stem: p.read_text() for p in folder.glob("*.svg")}
    icons.update(custom)
    wanted = sorted(set(MAP.values()) | set(EXTRA) | set(custom))
    missing = [n for n in wanted if n.removesuffix("-fill") not in icons]
    if missing:
        sys.exit("Not in Lucide " + VERSION + ": " + ", ".join(missing))
    out = [
        "// Generated by parallax/gen-lucide.py from lucide-static " + VERSION + ".",
        "// Lucide is ISC licensed: https://lucide.dev/license. Do not edit.",
        "",
        '#include "ui/gfx/parallax_lucide_icons.h"',
        "",
        "#include <algorithm>",
        "#include <iterator>",
        "#include <string_view>",
        "",
        '#include "base/check.h"',
        '#include "ui/gfx/vector_icon_types.h"',
        "",
        "namespace gfx {",
        "namespace {",
        "",
    ]
    for name in wanted:
        k = camel(name)
        out.append(f"constexpr PathElement {k}Path[] = {{")
        out += ["    " + l for l in icon_elements(name, icons[name.removesuffix("-fill")], name in custom)]
        out.append("};")
        out.append(f"constexpr VectorIconRep {k}Reps[] = {{{{{k}Path}}}};")
        out.append(f'constexpr VectorIcon {k}({k}Reps, std::size({k}Reps), "{k}");')
        out.append("")
    out.append("struct Entry {")
    out.append("  std::string_view chromium;")
    out.append("  const VectorIcon* lucide;")
    out.append("};")
    out.append("")
    out.append("// Sorted by Chromium base name.")
    out.append("constexpr Entry kEntries[] = {")
    for base in sorted(MAP):
        out.append(f'    {{"{base}", &{camel(MAP[base])}}},')
    out.append("};")
    out.append("")
    out.append("constexpr Entry kLucide[] = {")
    for name in wanted:
        out.append(f'    {{"{name}", &{camel(name)}}},')
    out.append("};")
    out.append("")
    out.append("}  // namespace")
    out.append("")
    out.append("const VectorIcon& ParallaxLucideIcon(std::string_view lucide_name) {")
    out.append("  auto it = std::lower_bound(")
    out.append("      std::begin(kLucide), std::end(kLucide), lucide_name,")
    out.append("      [](const Entry& e, std::string_view n) { return e.chromium < n; });")
    out.append("  CHECK(it != std::end(kLucide) && it->chromium == lucide_name)")
    out.append("      << lucide_name;")
    out.append("  return *it->lucide;")
    out.append("}")
    out.append("")
    out.append("const VectorIcon* ParallaxLucideIconForBaseName(std::string_view base) {")
    out.append("  auto it = std::lower_bound(")
    out.append("      std::begin(kEntries), std::end(kEntries), base,")
    out.append("      [](const Entry& e, std::string_view b) { return e.chromium < b; });")
    out.append("  return it != std::end(kEntries) && it->chromium == base ? it->lucide")
    out.append("                                                          : nullptr;")
    out.append("}")
    out.append("")
    out.append("}  // namespace gfx")
    OUT.write_text("\n".join(out) + "\n")
    print(f"wrote {OUT} ({len(wanted)} Lucide icons, {len(MAP)} Chromium names)")


if __name__ == "__main__":
    main()

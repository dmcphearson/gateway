"""Build Gateway brand files: the cloud-and-keyhole mark, the app icon, and the logo lockups with the
wordmark outlined from Outfit SemiBold.

python3 Brand/build_brand.py           writes the SVGs to Brand/svg
python3 Brand/build_brand.py --png     also renders Brand/png, and the app icon set, the menu bar image and
                                       the Icon Composer file in the asset catalogue, with headless Chrome and sips
"""
import json
import math
import re
import subprocess
import sys
import tempfile
from pathlib import Path

from fontTools.pens.boundsPen import BoundsPen
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

HERE = Path(__file__).parent
FONT = HERE / "fonts/Outfit-Variable.ttf"
WEIGHT, SUBTITLE_WEIGHT = 600, 500  # SemiBold for the name, Medium for the subtitle
SVG, PNG = HERE / "svg", HERE / "png"
ASSETS = HERE.parent / "AWS CLI Gateway/Assets.xcassets"
COMPOSER = ASSETS / "AppIcon.appiconset/aws-cli-gateway-app-icon.icon"  # the Icon Composer file
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

NAVY, HARBOUR, CREAM, BRASS, DEEP_BRASS = "#122440", "#24456E", "#F3EEE2", "#E8B34B", "#B07A14"
TITLE = "Gateway"
SUBTITLE = "CLOUD CREDENTIALS"
TRACKING = -0.02  # the wordmark's letter spacing, in ems, as in the duoTemp wordmark
LOCKUP_W = 361  # the lockup without a panel: duoTemp's and Agent Roost's width, icon and wordmark

# The mark is drawn in a 100-unit box. The cloud is four humps on a rounded base, shrunk about its
# middle so the outline, which is added outside the shape, stays inside the box.
HUMPS = [(22, 63, 13), (37, 51, 17), (58, 47, 20), (78, 61, 15)]  # x, y, radius, rising left to right
BASE = (9, 58, 84, 18, 9)  # x, y, width, height, corner radius
SHRINK, ABOUT = 0.87, (50, 60)
LINE = 7.5  # the outline's width before shrinking
GAP = (33.2, 66.8)  # where the outline stops either side of the keyhole
KEYHOLE = '<circle cx="50" cy="57" r="10"/><path d="M45.6 63 41 85h18l-4.6-22z"/>'
BOX = (7.8, 24.8, 93.9, 85.0)  # the mark's ink: left, top, right, bottom


def mark(cloud, keyhole, prefix=""):
    """The mark in its 100-unit box. The outline is a mask: the cloud grown by LINE, minus the cloud,
    minus a gap at the bottom for the keyhole. Each end of the outline at the gap gets a round cap."""
    shape = "".join(f'<circle cx="{x}" cy="{y}" r="{r}"/>' for x, y, r in HUMPS)
    shape += '<rect x="{}" y="{}" width="{}" height="{}" rx="{}"/>'.format(*BASE)
    ax, ay = ABOUT
    cap = LINE * SHRINK / 2
    cap_y = ay + (BASE[1] + BASE[3] - ay) * SHRINK + cap
    caps = "".join(f'<circle cx="{x}" cy="{cap_y:.2f}" r="{cap:.2f}"/>' for x in GAP)
    return (f'<mask id="{prefix}line" maskUnits="userSpaceOnUse" x="0" y="0" width="100" height="100">'
            f'<g transform="translate({ax} {ay}) scale({SHRINK}) translate({-ax} {-ay})">'
            f'<g fill="#fff" stroke="#fff" stroke-width="{LINE * 2}" stroke-linejoin="round">{shape}</g>'
            f'<g fill="#000">{shape}</g></g>'
            f'<rect x="{GAP[0]}" y="70" width="{GAP[1] - GAP[0]:.1f}" height="25" fill="#000"/></mask>'
            f'<rect width="100" height="100" fill="{cloud}" mask="url(#{prefix}line)"/>'
            f'<g fill="{cloud}">{caps}</g><g fill="{keyhole}">{KEYHOLE}</g>')


def placed(cloud, keyhole, cx, cy, width, prefix=""):
    """The mark scaled to `width` with the middle of its ink at (cx, cy)."""
    left, top, right, bottom = BOX
    scale = width / (right - left)
    x, y = cx - (left + right) / 2 * scale, cy - (top + bottom) / 2 * scale
    return f'<g transform="translate({x:.2f} {y:.2f}) scale({scale:.4f})">{mark(cloud, keyhole, prefix)}</g>'


def ground(size, inset=0, corner=0, prefix=""):
    """The Harbour tile: a square of `size`, optionally inset with rounded corners."""
    side = size - inset * 2
    return (f'<defs><linearGradient id="{prefix}harbour" x1="0" y1="0" x2="0" y2="1">'
            f'<stop offset="0" stop-color="{HARBOUR}"/><stop offset="1" stop-color="{NAVY}"/></linearGradient></defs>'
            f'<rect x="{inset}" y="{inset}" width="{side}" height="{side}" rx="{corner}" fill="url(#{prefix}harbour)"/>')


def tile(size, inset=0, corner=0, prefix=""):
    """The Harbour tile with the mark on it."""
    return ground(size, inset, corner, prefix) + placed(CREAM, BRASS, size / 2, size / 2, (size - inset * 2) * 0.62, prefix)


def svg(width, height, body, view=None):
    view = view or f"0 0 {width} {height}"
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="{view}">'
            f"<title>{TITLE}</title>{body}</svg>\n")


def icon_svg(size, rounded=False):
    """The icon as a full square, or with rounded corners for press and social posts."""
    return svg(size, size, tile(1024, corner=226 if rounded else 0), "0 0 1024 1024")


def app_icon_svg():
    """The macOS app icon on Apple's 1024 px grid: an 824 px rounded tile with its drop shadow."""
    shadow = ('<filter id="lift" x="-20%" y="-20%" width="140%" height="150%">'
              '<feDropShadow dx="0" dy="10" stdDeviation="10" flood-color="#000" flood-opacity="0.3"/></filter>')
    return svg(1024, 1024, f'<defs>{shadow}</defs><g filter="url(#lift)">{tile(1024, inset=100, corner=185)}</g>')


def menu_bar_svg():
    """The menu bar image: the mark in one colour on a 24 pt canvas, which macOS tints as a template."""
    return svg(24, 24, placed("#000", "#000", 12, 12, 22))


class Face:
    """One weight of the wordmark font, with its pair kerning, for outlining text."""

    def __init__(self, weight=WEIGHT):
        self.font = instantiateVariableFont(TTFont(FONT), {"wght": weight})
        self.glyphs = self.font.getGlyphSet()
        self.cmap = self.font.getBestCmap()
        self.upm = self.font["head"].unitsPerEm
        self.hmtx = self.font["hmtx"]
        self.cap = self.font["OS/2"].sCapHeight / self.upm
        self.kerning = self._pairs()
        self.bounds = None  # the ink of everything outlined so far: left, top, right, bottom

    def _pairs(self):
        """Pair adjustments from GPOS lookup type 2, flattened to a dict; the first value found wins."""
        pairs = {}
        if "GPOS" not in self.font:
            return pairs
        for lookup in self.font["GPOS"].table.LookupList.Lookup:
            for sub in lookup.SubTable:
                if lookup.LookupType == 9:
                    sub = sub.ExtSubTable
                if getattr(sub, "LookupType", lookup.LookupType) != 2:
                    continue
                first = sub.Coverage.glyphs
                if sub.Format == 1:
                    for left, pairset in zip(first, sub.PairSet):
                        for rec in pairset.PairValueRecord:
                            pairs.setdefault((left, rec.SecondGlyph), getattr(rec.Value1, "XAdvance", 0) or 0)
                elif sub.Format == 2:
                    c1, c2 = sub.ClassDef1.classDefs, sub.ClassDef2.classDefs
                    seconds = {}
                    for glyph, cls in c2.items():
                        seconds.setdefault(cls, []).append(glyph)
                    for left in first:
                        row = sub.Class1Record[c1.get(left, 0)]
                        for cls, rec in enumerate(row.Class2Record):
                            value = getattr(rec.Value1, "XAdvance", 0) or 0
                            if value and cls in seconds:
                                for right in seconds[cls]:
                                    pairs.setdefault((left, right), value)
        return pairs

    def outline(self, text, x, baseline, size, tracking=TRACKING):
        """Path data for `text` starting at x on the baseline, and the x where it ends."""
        scale = size / self.upm
        parts = []
        names = [self.cmap[ord(ch)] for ch in text]
        for index, name in enumerate(names):
            pen = SVGPathPen(self.glyphs)
            self.glyphs[name].draw(TransformPen(pen, (scale, 0, 0, -scale, x, baseline)))
            parts.append(pen.getCommands())
            box = BoundsPen(self.glyphs)
            self.glyphs[name].draw(TransformPen(box, (scale, 0, 0, -scale, x, baseline)))
            if box.bounds:
                l, t, r, b = box.bounds
                self.bounds = (l, t, r, b) if self.bounds is None else (
                    min(self.bounds[0], l), min(self.bounds[1], t), max(self.bounds[2], r), max(self.bounds[3], b))
            x += (self.hmtx[name][0] / self.upm + tracking) * size
            if index + 1 < len(names):
                x += self.kerning.get((name, names[index + 1]), 0) * scale
        return " ".join(p for p in parts if p), x - tracking * size


def words(x, middle, size, text, label):
    """'Gateway' with the subtitle beneath it, spaced out to the name's width, the pair centred on
    `middle`. The proportions are duoTemp's: a 15 px subtitle 26 px under a 60 px name.
    Returns the two paths as SVG, the x where the name ends, and the ink's bounds."""
    name, small = Face(WEIGHT), Face(SUBTITLE_WEIGHT)
    k = size / 60
    drop, small_size, inset = 26 * k, 15 * k, 3 * k
    baseline = middle + (size * name.cap - drop) / 2
    name_path, end = name.outline(TITLE, x, baseline, size)
    _, natural = Face(SUBTITLE_WEIGHT).outline(SUBTITLE, 0, 0, small_size, 0)
    spread = (end - x - inset - natural) / ((len(SUBTITLE) - 1) * small_size)
    small_path, _ = small.outline(SUBTITLE, x + inset, baseline + drop, small_size, spread)
    boxes = (name.bounds, small.bounds)
    bounds = (min(b[0] for b in boxes), min(b[1] for b in boxes), max(b[2] for b in boxes), max(b[3] for b in boxes))
    return f'<path d="{name_path}" fill="{text}"/><path d="{small_path}" fill="{label}"/>', end, bounds


def lockup_svg(text, background=None):
    """The rounded icon, then 'Gateway' and its subtitle centred on it: the same size and layout as the
    duoTemp and Agent Roost lockups, so the three line up as cards. Transparent by default; with a
    background it sits centred on a padded panel, the icon lifted by a soft shadow."""
    icon, gap = 96, 24
    _, end = Face().outline(TITLE, 0, 0, 60)
    size = 60 * (LOCKUP_W - icon - gap) / end
    text_paths, _, _ = words(icon + gap, icon / 2, size, text, BRASS if text == CREAM else DEEP_BRASS)
    pad_x, pad_y = (64, 40) if background else (0, 0)
    width, height = LOCKUP_W + pad_x * 2, icon + pad_y * 2
    panel, shadow, lift = "", "", ""
    if background:
        panel = f'<rect width="{width}" height="{height}" fill="{background}"/>'
        shadow = ('<defs><filter id="lift" x="-30%" y="-30%" width="160%" height="170%">'
                  '<feDropShadow dx="0" dy="4" stdDeviation="5" flood-color="#000" flood-opacity="0.3"/></filter></defs>')
        lift = ' filter="url(#lift)"'
    # on dark grounds the navy tile needs a hairline to keep its edge
    rim = (f'<rect x="2" y="2" width="1020" height="1020" rx="224" fill="none" '
           f'stroke="{CREAM}" stroke-opacity="0.14" stroke-width="4"/>') if text == CREAM else ""
    return svg(width, height, f'{shadow}{panel}<g transform="translate({pad_x} {pad_y})">'
               f'<g{lift}><g transform="scale({icon / 1024})">{tile(1024, corner=226)}{rim}</g></g>'
               f'{text_paths}</g>')


def logo_svg(cloud, keyhole, text):
    """The mark without its tile, then 'Gateway' and its subtitle centred on the mark, on a
    transparent ground. For a page that sets its own background, such as the repository README."""
    mark_w, gap, size = 92, 22, 54
    mark_h = mark_w * (BOX[3] - BOX[1]) / (BOX[2] - BOX[0])
    text_paths, end, _ = words(mark_w + gap, mark_h / 2, size, text, keyhole)
    return svg(math.ceil(end), math.ceil(mark_h),
               f'{placed(cloud, keyhole, mark_w / 2, mark_h / 2, mark_w)}{text_paths}')


def wordmark_svg(text):
    """The name and subtitle alone, cropped to the letters, for places that already show the icon."""
    text_paths, _, (left, top, right, bottom) = words(0, 50, 58, text, BRASS if text == CREAM else DEEP_BRASS)
    width, height = math.ceil(right - left), math.ceil(bottom - top)
    return svg(width, height, text_paths, f"{left:.2f} {top:.2f} {width} {height}")


def render(svg_path, png_path, scale):
    """Screenshot an SVG at its own size times scale, on a transparent page, with headless Chrome."""
    w, h = (int(float(v)) for v in re.search(r'width="([\d.]+)" height="([\d.]+)"', svg_path.read_text()).groups())
    with tempfile.TemporaryDirectory() as profile:
        subprocess.run([CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars", f"--user-data-dir={profile}",
                        f"--window-size={w},{h}", f"--force-device-scale-factor={scale}",
                        "--default-background-color=00000000", f"--screenshot={png_path}", svg_path.as_uri()],
                       check=True, capture_output=True)


def resized(source, target, pixels):
    """A square PNG scaled down to `pixels` with sips."""
    subprocess.run(["sips", "-z", str(pixels), str(pixels), str(source), "--out", str(target)],
                   check=True, capture_output=True)


def write_app_assets(work):
    """The app icon at every size the asset catalogue lists, and the menu bar image at 1x, 2x and 3x."""
    master = work / "app-icon.png"
    (work / "app-icon.svg").write_text(app_icon_svg())
    render(work / "app-icon.svg", master, 1)
    icons = ASSETS / "AppIcon.appiconset"
    for points in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            # The catalogue names the largest file by its pixels, not as 512 at 2x.
            stem = "1024x1024@1x" if (points, scale) == (512, 2) else f"{points}x{points}@{scale}x"
            resized(master, icons / f"aws-cli-gateway-app-icon-iOS-Default-{stem}.png", points * scale)

    # Chrome won't open a 24 px window, so the menu bar image is rendered large and scaled down.
    large = work / "menu-bar.png"
    (work / "menu-bar.svg").write_text(menu_bar_svg())
    render(work / "menu-bar.svg", large, 30)
    bar = ASSETS / "MenuBarIcon.imageset"
    for scale, name in ((1, "MenuBarIcon.png"), (2, "MenuBarIcon@2x.png"), (3, "MenuBarIcon@3x.png")):
        resized(large, bar / name, 24 * scale)


def write_composer_icon(work):
    """The Icon Composer file: the tile and the mark as separate layers, so macOS can add its own
    glass, depth and tinting. Layers are PNGs, because the mark's outline is a mask."""
    layers = {"background": svg(1024, 1024, ground(1024)),
              "mark": svg(1024, 1024, placed(CREAM, BRASS, 512, 512, 1024 * 0.62))}
    (COMPOSER / "Assets").mkdir(parents=True, exist_ok=True)
    for name, text in layers.items():
        (work / f"{name}.svg").write_text(text)
        render(work / f"{name}.svg", COMPOSER / "Assets" / f"{name}.png", 1)
    group = lambda name, shadow: {
        "layers": [{"image-name": f"{name}.png", "name": name.capitalize()}], "name": name.capitalize(),
        "shadow": {"kind": shadow, "opacity": 0.5}, "translucency": {"enabled": False, "value": 0.5}}
    icon = {"fill": {"solid": "extended-gray:1.00000,1.00000"},
            "groups": [group("mark", "neutral"), group("background", "none")],
            "supported-platforms": {"squares": "shared"}}
    (COMPOSER / "icon.json").write_text(json.dumps(icon, indent=2) + "\n")


def main():
    SVG.mkdir(parents=True, exist_ok=True)
    on_dark, on_light = (CREAM, BRASS, CREAM), (NAVY, DEEP_BRASS, NAVY)
    files = {
        "gateway-icon.svg": icon_svg(1024),
        "gateway-icon-rounded.svg": icon_svg(512, rounded=True),
        "gateway-mark-on-dark.svg": svg(86, 60, placed(CREAM, BRASS, 43, 30, 86)),
        "gateway-mark-on-light.svg": svg(86, 60, placed(NAVY, DEEP_BRASS, 43, 30, 86)),
        "gateway-lockup-on-dark.svg": lockup_svg(CREAM),
        "gateway-lockup-on-light.svg": lockup_svg(NAVY),
        "gateway-lockup-dark.svg": lockup_svg(CREAM, background=NAVY),
        "gateway-lockup-light.svg": lockup_svg(NAVY, background=CREAM),
        "gateway-logo-on-dark.svg": logo_svg(*on_dark),
        "gateway-logo-on-light.svg": logo_svg(*on_light),
        "gateway-wordmark-on-dark.svg": wordmark_svg(CREAM),
        "gateway-wordmark-on-light.svg": wordmark_svg(NAVY),
    }
    for name, text in files.items():
        (SVG / name).write_text(text)
    print(f"[brand] Wrote {len(files)} SVGs to {SVG}")
    if "--png" in sys.argv:
        PNG.mkdir(parents=True, exist_ok=True)
        renders = [("gateway-icon.svg", "gateway-icon-1024.png", 1),
                   ("gateway-icon-rounded.svg", "gateway-icon-rounded-512.png", 1)]
        renders += [(f"gateway-lockup-{v}.svg", f"gateway-lockup-{v}@2x.png", 2)
                    for v in ("dark", "light", "on-dark", "on-light")]
        renders += [(f"gateway-logo-{v}.svg", f"gateway-logo-{v}@2x.png", 2) for v in ("on-dark", "on-light")]
        for source, target, scale in renders:
            render(SVG / source, PNG / target, scale)
        print(f"[brand] Rendered {len(renders)} PNGs to {PNG}")
        with tempfile.TemporaryDirectory() as work:
            write_app_assets(Path(work))
            write_composer_icon(Path(work))
        print(f"[brand] Wrote the app icon set, the menu bar image and the Icon Composer file to {ASSETS}")


if __name__ == "__main__":
    main()

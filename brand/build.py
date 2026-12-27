#!/usr/bin/env python3
"""Regenerates every logo file, icon and token from geometry.py. Needs fonttools, Chrome, iconutil.

    python3 brand/build.py
"""
import json, shutil, subprocess, tempfile
from pathlib import Path
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.boundsPen import BoundsPen
from fontTools.ttLib import TTFont
from geometry import mark, small_mark

ROOT = Path(__file__).parent
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
COLORS = {"teal": "#034F46", "deep": "#06231F", "lilac": "#D9CFFA", "mint": "#5FD4C4",
          "fog": "#F4F2FA", "white": "#FFFFFF", "coral": "#C84B28"}
INKS = {k: COLORS[k] for k in ("teal", "lilac", "mint", "white")} | {"black": "#000000"}


def rising_text(text, lo=250, hi=700, tracking=-35):
    """Text as one outline, each letter heavier than the last. Returns (path, x, y, w, h), 1000 units/em."""
    font = TTFont(ROOT / "fonts/HankenGrotesk-Variable.ttf")
    cmap, em, x, d, box = font.getBestCmap(), font["head"].unitsPerEm, 0, "", None
    k = 1000 / em
    for i, ch in enumerate(text):
        glyphs = font.getGlyphSet(location={"wght": lo + (hi - lo) * i / max(1, len(text) - 1)})
        g, t = glyphs[cmap[ord(ch)]], (k, 0, 0, -k, x, 0)
        pen, bounds = SVGPathPen(glyphs, ntos=lambda v: f"{v:.1f}".rstrip("0").rstrip(".")), BoundsPen(glyphs)
        g.draw(TransformPen(pen, t)); g.draw(TransformPen(bounds, t))
        d += pen.getCommands()
        b = bounds.bounds
        if b:
            box = b if box is None else (min(box[0], b[0]), min(box[1], b[1]), max(box[2], b[2]), max(box[3], b[3]))
        x += g.width * k + tracking
    return d, box[0], box[1], box[2] - box[0], box[3] - box[1]


def svg(d, x, y, w, h, fill, title="OpenWispr"):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x:.2f} {y:.2f} {w:.2f} {h:.2f}" role="img">'
            f'<title>{title}</title><path fill="{fill}" d="{d}"/></svg>\n')


def lockup():
    """Mark and wordmark; the w of the mark matches the capital height of the name."""
    md, mx, my, mw, mh = mark()
    wd, wx, wy, ww, wh = rising_text("OpenWispr")
    k = 700 / 84
    left = mx * k + mw * k + 420
    path = [f'<path transform="translate({-mx*k:.1f} -700) scale({k:.4f})" d="{md}"/>',
            f'<path transform="translate({left - mx*k - wx:.1f} 0)" d="{wd}"/>']
    top, bottom = min(-700 + my * k, wy), max(-700 + (my + mh) * k, wy + wh)
    return "".join(path), 0, top, left - mx * k + ww, bottom - top


def icon_svg(small=False):
    d, x, y, w, h = small_mark() if small else mark()
    k = (600 if small else 500) / w
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024"><defs>
<linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop stop-color="#0B6A5E"/><stop offset="1" stop-color="{COLORS['teal']}"/></linearGradient>
<linearGradient id="e" x1="0" y1="0" x2="0" y2="1"><stop stop-color="#fff" stop-opacity=".38"/><stop offset=".35" stop-color="#fff" stop-opacity=".04"/><stop offset="1" stop-color="#fff" stop-opacity=".12"/></linearGradient>
<filter id="s" x="-20%" y="-20%" width="140%" height="140%"><feDropShadow dx="0" dy="10" stdDeviation="12" flood-opacity=".28"/></filter></defs>
<rect x="100" y="100" width="824" height="824" rx="186" fill="url(#g)" filter="url(#s)"/>
<rect x="102" y="102" width="820" height="820" rx="184" fill="none" stroke="url(#e)" stroke-width="4"/>
<path fill="{COLORS['lilac']}" transform="translate({512 - (x + w/2)*k:.2f} {512 - (y + h/2)*k:.2f}) scale({k:.4f})" d="{d}"/></svg>'''


def tile_svg(bg, fg, small=False):
    d, x, y, w, h = small_mark() if small else mark()
    s = w / (.76 if small else .62)
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x+w/2-s/2:.2f} {y+h/2-s/2:.2f} {s:.2f} {s:.2f}">'
            f'<rect x="{x+w/2-s/2:.2f}" y="{y+h/2-s/2:.2f}" width="{s:.2f}" height="{s:.2f}" rx="{s*.22:.2f}" fill="{bg}"/><path fill="{fg}" d="{d}"/></svg>\n')


def chrome(*args):
    with tempfile.TemporaryDirectory() as profile:
        subprocess.run([CHROME, "--headless=new", f"--user-data-dir={profile}", "--allow-file-access-from-files",
                        "--hide-scrollbars", *args], check=True, capture_output=True, timeout=90)


def png(source, out, w, h):
    if Path(str(source)).suffix == ".svg":
        html = Path(tempfile.mkdtemp()) / "p.html"
        html.write_text(f'<body style="margin:0"><img src="{Path(source).resolve().as_uri()}" style="display:block;width:{w}px;height:{h}px">')
        source = html
    chrome("--default-background-color=00000000", f"--window-size={w},{h}", f"--screenshot={Path(out).resolve()}", Path(source).resolve().as_uri())


def main():
    logo, icon = ROOT / "logo", ROOT / "icon"
    for p in (logo, icon):
        p.mkdir(exist_ok=True)
    ld, *lbox = lockup()
    for name, ink in INKS.items():
        (logo / f"mark-{name}.svg").write_text(svg(*mark(), ink))
        (logo / f"wordmark-{name}.svg").write_text(svg(*rising_text("OpenWispr"), ink))
        x, y, w, h = lbox
        (logo / f"lockup-{name}.svg").write_text(
            f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x:.1f} {y:.1f} {w:.1f} {h:.1f}" role="img"><title>OpenWispr</title><g fill="{ink}">{ld}</g></svg>\n')
    (icon / "menu-bar.svg").write_text(svg(*small_mark(), "#000000"))
    (icon / "favicon.svg").write_text(tile_svg(COLORS["teal"], COLORS["lilac"], small=True))
    (icon / "app-icon.svg").write_text(icon_svg())
    png(icon / "app-icon.svg", icon / "app-icon-1024.png", 1024, 1024)

    iconset = Path(tempfile.mkdtemp()) / "OpenWispr.iconset"
    iconset.mkdir()
    small_svg, small_png = iconset.parent / "small.svg", iconset.parent / "small.png"
    small_svg.write_text(icon_svg(small=True))
    png(small_svg, small_png, 1024, 1024)
    for size in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            out = iconset / f"icon_{size}x{size}{'@2x' if scale == 2 else ''}.png"
            subprocess.run(["sips", "-z", str(size * scale), str(size * scale), small_png if size * scale <= 32 else icon / "app-icon-1024.png", "--out", out], check=True, capture_output=True)
    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", icon / "OpenWispr.icns"], check=True)
    shutil.rmtree(iconset.parent)

    (ROOT / "tokens.json").write_text(json.dumps({"color": COLORS, "font": {"brand": "Hanken Grotesk", "app": "SF Pro (system)"},
                                                  "risingWeight": {"from": 250, "to": 700, "trackingEm": -0.035}}, indent=2) + "\n")
    (ROOT / "tokens.css").write_text(":root {\n" + "".join(f"  --ow-{k}: {v};\n" for k, v in COLORS.items()) + "}\n")

    import book
    book.build()
    png(ROOT / "book/social.html", ROOT / "social-card.png", 1200, 630)
    chrome("--no-pdf-header-footer", f"--print-to-pdf={(ROOT / 'OpenWispr-Brand-Book.pdf').resolve()}", (ROOT / "brand-book.html").resolve().as_uri())


if __name__ == "__main__":
    main()

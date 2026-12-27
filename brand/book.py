"""Writes brand-book.html and the social card. Run through build.py."""
import math
from pathlib import Path
from geometry import mark, small_mark

ROOT = Path(__file__).parent
C = {"teal": "#034F46", "deep": "#06231F", "lilac": "#D9CFFA", "mint": "#5FD4C4", "fog": "#F4F2FA", "white": "#FFFFFF", "coral": "#C84B28"}


def contrast(a, b):
    def lum(h):
        v = [int(h[i:i + 2], 16) / 255 for i in (1, 3, 5)]
        v = [c / 12.92 if c <= .03928 else ((c + .055) / 1.055) ** 2.4 for c in v]
        return .2126 * v[0] + .7152 * v[1] + .0722 * v[2]
    x, y = sorted((lum(a), lum(b)), reverse=True)
    return (x + .05) / (y + .05)


def rise(text, lo=250, hi=700):
    n = max(1, len(text) - 1)
    spans = "".join(f'<span style="font-weight:{lo + (hi - lo) * i / n:.0f}">{" " if c == " " else c}</span>' for i, c in enumerate(text))
    return f'<span class="rise" role="text" aria-label="{text}">{spans}</span>'


def logo(ink="currentColor", style="", small=False, cls=""):
    d, x, y, w, h = small_mark() if small else mark()
    return f'<svg class="{cls}" viewBox="{x:.2f} {y:.2f} {w:.2f} {h:.2f}" style="{style}" fill="{ink}" aria-hidden="true"><path d="{d}"/></svg>'


FONT = '@font-face{font-family:"Hanken Grotesk";src:url(%sfonts/HankenGrotesk-Variable.ttf);font-weight:100 900}'
CSS = FONT % "" + """
@page{size:1600px 896px; /* 896 px is a whole number of 1/300 in, which Chrome rounds to */ margin:0}
*{box-sizing:border-box;margin:0}
html{-webkit-print-color-adjust:exact;print-color-adjust:exact;background:#06231F}
body{width:1600px;font:400 24px/1.45 "Hanken Grotesk",sans-serif;color:#06231F}
section{position:relative;width:1600px;height:896px;padding:88px 96px;overflow:hidden;break-after:page;background:#fff}
section:last-child{break-after:auto}
.teal{background:#034F46;color:#fff}.deep{background:#06231F;color:#fff}.lilac{background:#D9CFFA}.fog{background:#F4F2FA}
h1,h2{font-weight:500;letter-spacing:-.035em;line-height:1;text-wrap:balance}
h1{font-size:176px}h2{font-size:84px}
h3{font-size:28px;font-weight:650;letter-spacing:-.01em;margin-bottom:8px}
p{max-width:30em;text-wrap:pretty}.lead{font-size:32px;line-height:1.35;max-width:24em}
.rise{white-space:nowrap}.rise span{white-space:pre}
.abs{position:absolute}svg{display:block}
.grid{display:grid;gap:40px}
.muted{opacity:.72}
"""


def pages():
    d, x, y, w, h = mark()
    out = []
    add = lambda cls, html: out.append(f'<section class="{cls}">{html}</section>')

    add("lilac", f'''{logo(C["teal"], "position:absolute;left:96px;top:96px;height:470px")}
<h1 class="abs" style="left:88px;bottom:84px;color:#034F46">{rise("OpenWispr")}</h1>
<p class="abs lead" style="right:96px;bottom:104px;color:#034F46">Brand book</p>''')

    add("teal", f'''<h1 style="font-size:212px;margin-top:20px;color:#D9CFFA">{rise("Speak freely.")}</h1>
<div class="abs grid" style="left:96px;right:96px;bottom:88px;grid-template-columns:repeat(3,1fr)">
<div><h3>Speak</h3><p>Hold a key and talk. Clean text appears at your cursor, in whatever app you are using.</p></div>
<div><h3>Freely</h3><p>Speech is turned into text on your Mac. Say what you think without wondering who is listening.</p></div>
<div><h3>Everywhere</h3><p>Dictation, meeting transcripts and summaries live in one quiet app.</p></div></div>''')

    k = 430 / h
    left = 800 - w * k / 2
    label = lambda cx, t, b: (f'<div class="abs" style="left:{left + (cx - x) * k - 125:.0f}px;top:704px;width:250px;text-align:center">'
                              f'<h3>{t}</h3><p style="font-size:21px">{b}</p></div>')
    add("", f'''<h2>A whisper becomes text</h2>{logo(C["teal"], f"position:absolute;left:{left:.0f}px;top:230px;height:430px")}'''
        + label(0, "Whisper", "The w starts as a hairline.") + label(71, "Voice", "The stroke swells as you speak.") + label(143, "Text", "It ends at the cursor."))

    pad = 26  # clear space = one cursor width
    vb = f"{x-pad*2:.1f} {y-pad*2:.1f} {w+pad*4:.1f} {h+pad*4:.1f}"
    guides = "".join(f'<path d="M{x-pad*2} {v}H{x+w+pad*2}" />' for v in (0, 84))
    add("fog", f'''<h2>Room to speak</h2>
<svg class="abs" style="left:96px;top:232px;height:560px" viewBox="{vb}"><rect x="{x-pad:.1f}" y="{y-pad:.1f}" width="{w+pad*2:.1f}" height="{h+pad*2:.1f}" fill="#D9CFFA"/><rect x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" fill="#F4F2FA"/><g stroke="#034F46" stroke-width=".5" stroke-dasharray="2 2" opacity=".5">{guides}</g><path d="{d}" fill="#034F46"/></svg>
<div class="abs" style="left:1040px;top:236px;width:464px"><h3>Clear space</h3><p>Keep one cursor width free on every side.</p>
<h3 style="margin-top:44px">Minimum size</h3><p>Use the standard mark down to 25 px high.</p>
<h3 style="margin-top:44px">Small mark</h3><p>At 24 px and below, use the small drawing. Its first stroke is thicker, so it survives in a menu bar or browser tab.</p>
<div style="display:flex;gap:36px;align-items:flex-end;margin-top:28px;color:#034F46">{logo(style="height:64px")}{logo(style="height:32px")}{logo(style="height:24px", small=True)}{logo(style="height:16px", small=True)}</div></div>''')

    lock = lambda ink, s: f'<img src="logo/lockup-{ink}.svg" alt="OpenWispr" style="{s}">'
    add("", f'''<h2>The name rises too</h2><img class="abs" src="logo/lockup-teal.svg" alt="OpenWispr" style="left:96px;top:276px;width:1180px">
<div class="abs grid" style="left:96px;right:96px;bottom:88px;grid-template-columns:repeat(3,1fr)">
<div><h3>Lockup</h3><p>The first choice wherever there is room: the website, a release page, a talk.</p></div>
<div><h3>Wordmark</h3><p>Each letter is heavier than the last, from 250 to 700. Always use the supplied file.</p></div>
<div><h3>In a sentence</h3><p>Write OpenWispr as one word, with a capital O and a capital W.</p></div></div>''')

    half = lambda bg, ink, i: f'<div style="background:{C[bg]};display:grid;place-items:center">{lock(ink, "width:480px")}</div>'
    add("", '<div class="abs" style="inset:0;display:grid;grid-template-columns:1fr 1fr;grid-template-rows:1fr 1fr">' +
        half("lilac", "teal", 0) + half("teal", "lilac", 1) + half("deep", "mint", 2) + half("white", "black", 3) + "</div>")

    sw = lambda n, name, role, ink, flex: (f'<div style="flex:{flex};background:{C[n]};color:{ink};padding:40px 32px;display:flex;flex-direction:column;justify-content:flex-end">'
        f'<h3>{name}</h3><p style="font-size:21px;min-height:92px">{role}</p><p style="font-size:21px;font-variant-numeric:tabular-nums">{C[n]}</p></div>')
    add("", '<div class="abs" style="inset:0;display:flex">' + sw("lilac", "Lilac", "The field we speak in. Our most recognizable color.", C["deep"], 3.2)
        + sw("teal", "Teal", "The voice. The mark, buttons and links.", "#fff", 2.6) + sw("deep", "Deep", "Night. Dark fields and body text.", "#fff", 1.7)
        + sw("mint", "Mint", "Teal for dark mode.", C["deep"], 1.2) + sw("fog", "Fog", "Quiet surfaces.", C["deep"], 1.1) + sw("coral", "Coral", "Recording only.", "#fff", 1) + "</div>")

    pairs = [("teal", "lilac"), ("lilac", "teal"), ("mint", "deep"), ("deep", "fog"), ("white", "teal"), ("white", "coral")]
    cards = "".join(f'<div style="background:{C[b]};color:{C[f]};border-radius:28px;padding:32px 36px;height:252px;display:flex;flex-direction:column;justify-content:space-between;{"border:1px solid #ddd" if b=="white" else ""}">'
                    f'<span style="font-size:52px;letter-spacing:-.03em;font-weight:500">{f.title()} on {b.title()}</span><span style="font-size:26px">{contrast(C[f], C[b]):.1f}:1</span></div>' for f, b in pairs)
    add("", f'''<h2>Pairs that read well</h2><div class="grid" style="grid-template-columns:repeat(3,1fr);gap:28px;margin-top:56px">{cards}</div>
<p class="muted" style="margin-top:24px;font-size:21px;max-width:none">Contrast ratios are measured. Body text needs at least 4.5:1.</p>''')

    add("lilac", f'''<div style="color:#034F46"><h1 style="font-size:236px;margin:-6px 0 0 -10px">{rise("Hanken")}<br>{rise("Grotesk")}</h1></div>
<div class="abs grid" style="left:96px;right:96px;bottom:80px;grid-template-columns:repeat(3,1fr)">
<div><h3>Headlines</h3><p>Let the weight rise from 250 to 700 across the line. Use it once per page, on the shortest line.</p></div>
<div><h3>Everything else</h3><p>Weight 400 for text and 650 for small headings. Sentence case, except app buttons and menus, which follow macOS title case.</p></div>
<div><h3>Inside the app</h3><p>Use the macOS system font. The app should feel like part of the Mac.</p></div></div>''')

    glyph = lambda bg, fg, s: f'<div style="width:{s}px;height:{s}px;border-radius:{s*.22:.0f}px;background:{bg};display:grid;place-items:center">{logo(fg, f"width:{s*.72:.0f}px", small=True)}</div>'
    add("fog", f'''<img src="icon/app-icon-1024.png" alt="App icon" class="abs" style="left:40px;top:70px;width:760px">
<div class="abs" style="left:880px;top:88px;width:624px"><h2>The icon</h2><p style="margin-top:28px">Lilac on teal, standing upright in the Dock. The light along the top edge matches the way macOS lights its own icons.</p>
<h3 style="margin-top:52px">Menu bar</h3><div style="margin-top:10px;height:56px;border-radius:14px;background:#cfe0ea;display:flex;align-items:center;justify-content:flex-end;gap:30px;padding:0 26px;font:500 22px system-ui">{logo("#000", "height:24px", small=True)}<span>Sat 26 Dec</span><span>11:35 PM</span></div>
<p style="font-size:21px;margin-top:14px">One color. macOS turns it white when the menu bar is dark.</p>
<h3 style="margin-top:44px">Browser tab</h3><div style="display:flex;gap:24px;align-items:flex-end;margin-top:14px">{glyph(C["teal"], C["lilac"], 96)}{glyph(C["teal"], C["lilac"], 48)}{glyph(C["teal"], C["lilac"], 32)}</div></div>''')

    n, bars = 34, ""
    for i in range(n):
        half_h = 30 + 240 * abs(.7 * math.sin(i * .42) + .3 * math.sin(i * .17))
        bw = 2 + 30 * i / n
        bars += f'<rect x="{96 + i * 41.7:.1f}" y="{350 - half_h:.0f}" width="{bw:.1f}" height="{2 * half_h:.0f}" rx="{bw / 2:.1f}"/>'
    add("deep", f'''<svg class="abs" style="inset:0" width="1600" height="900" fill="#5FD4C4">{bars}</svg>
<div class="abs" style="left:96px;right:96px;bottom:84px;display:flex;justify-content:space-between;align-items:flex-end"><h2>The swell</h2><p>Thin to thick, left to right. Bars, lines and type all follow the same rule as the mark.</p></div>''')

    row = lambda a, b: f'<div style="display:grid;grid-template-columns:1fr 1fr;gap:56px;padding:22px 0;border-top:1px solid #06231F26;font-size:27px"><span class="muted">{a}</span><span style="font-weight:600">{b}</span></div>'
    add("", f'''<h2>Say it plainly</h2><p class="lead" style="margin-top:24px">We sound like a calm person who knows the answer. Short words, no hype, no jargon.</p>
<div style="margin-top:44px"><div style="display:grid;grid-template-columns:1fr 1fr;gap:56px;padding-bottom:14px"><h3>Instead of</h3><h3>Write</h3></div>
{row("AI-powered voice productivity platform", "Talk instead of type.")}{row("Leverages on-device neural inference", "It all runs on your Mac.")}{row("Transcription failed: no input detected", "Didn’t catch that. Hold fn and speak.")}{row("Bot-free meeting intelligence", "Meeting notes, with no bot in the call.")}{row("Clipboard fallback engaged", "No text field focused. Press ⌃⌘C to copy.")}</div>''')

    add("lilac", '''<h2 style="color:#034F46">The app stays quiet</h2>
<img src="book/app-light.png" alt="Meetings in light mode" class="abs" style="left:96px;top:236px;width:900px;filter:drop-shadow(0 24px 40px #06231F40)">
<img src="book/app-dark.png" alt="History in dark mode" class="abs" style="left:560px;top:470px;width:900px;filter:drop-shadow(0 24px 40px #06231F59)">
<div class="abs" style="left:1050px;top:236px;width:460px"><p>Use native macOS controls and let the system supply the glass. Teal marks the one main action. Coral means recording; errors are red and warnings amber. Lilac appears in the window only as light in the voice landscape and as a speaker’s colour, never on controls.</p></div>''')

    add("teal", f'''<div class="abs" style="left:96px;top:88px;width:660px;height:724px;border-radius:32px;background:#D9CFFA;color:#034F46;padding:52px;display:flex;flex-direction:column;justify-content:space-between">{logo(style="width:150px")}<div><h2 style="font-size:100px">{rise("Talk instead")}<br>{rise("of type.")}</h2></div></div>
<div class="abs" style="left:796px;top:88px;width:708px;height:372px;border-radius:32px;overflow:hidden"><img src="social-card.png" alt="Social card" style="width:100%;display:block"></div>
<div class="abs" style="left:796px;top:500px;width:334px;height:312px;border-radius:32px;background:#5FD4C4;display:grid;place-items:center">{logo(C["deep"], "width:200px")}</div>
<div class="abs" style="left:1170px;top:500px;width:334px;height:312px;border-radius:32px;background:#06231F;color:#fff;padding:36px;font-size:36px;line-height:1.15;letter-spacing:-.02em;display:flex;align-items:flex-end">Meeting notes, with no bot in the call.</div>''')

    bad = [("Don’t even out the strokes", f'<svg viewBox="-20 -20 190 124" style="width:250px" fill="none" stroke="#034F46" stroke-width="16" stroke-linecap="round"><path d="M0 8V51a25 25 0 0 0 50 0V8M50 51a25 25 0 0 0 50 0V8M136-8V92"/></svg>'),
           ("Don’t drop the cursor", f'<svg viewBox="{x} {y} {w} {h}" style="width:250px" fill="#034F46"><path d="{d[:d.rindex("M")]}"/></svg>'),
           ("Don’t stretch it", logo(C["teal"], "width:290px;height:90px").replace("<svg", '<svg preserveAspectRatio="none"')),
           ("Don’t use coral for the logo", logo(C["coral"], "width:250px")),
           ("Don’t tilt it", logo(C["teal"], "width:230px;transform:rotate(-14deg)")),
           ("Don’t place it on low contrast", f'<div style="background:#5FD4C4;padding:28px 60px;border-radius:20px">{logo(C["lilac"], "width:180px")}</div>')]
    add("fog", '<h2>Keep it intact</h2><div class="grid" style="grid-template-columns:repeat(3,1fr);gap:28px;margin-top:48px">' + "".join(
        f'<div><div style="background:#fff;border-radius:28px;height:230px;display:grid;place-items:center">{s}</div><p style="margin-top:12px">{t}</p></div>' for t, s in bad) + "</div>")

    files = [("logo/", "Mark, wordmark and lockup as SVG, in teal, lilac, mint, white and black"), ("icon/", "App icon (SVG, PNG, ICNS), menu bar icon and favicon"),
             ("social-card.png", "Link preview, 1200 × 630"), ("tokens.css, tokens.json", "Colors and type settings for code"),
             ("fonts/", "Hanken Grotesk, under the SIL Open Font License"), ("build.py", "Regenerates every file above")]
    add("lilac", f'''<div style="color:#034F46"><h2>Everything is in <span style="font-weight:700">brand/</span></h2><div style="margin-top:56px">''' + "".join(
        f'<div style="display:grid;grid-template-columns:460px 1fr;padding:20px 0;border-top:1px solid #034F4640"><strong style="font-weight:650">{a}</strong><span>{b}</span></div>' for a, b in files) + f'''</div></div>{logo(C["teal"], "position:absolute;right:96px;bottom:80px;width:130px")}''')
    return "\n".join(out)


def build():
    (ROOT / "brand-book.html").write_text(f'''<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=1600"><title>OpenWispr brand book</title>
<link rel="icon" href="icon/favicon.svg"><style>{CSS}</style></head><body>
{pages()}
<script>
const fit=()=>{{document.body.style.zoom=matchMedia("print").matches?1:document.documentElement.clientWidth/1600}};
addEventListener("resize",fit);addEventListener("beforeprint",()=>document.body.style.zoom=1);addEventListener("afterprint",fit);fit();
</script></body></html>''')
    (ROOT / "book/social.html").write_text(f'''<!doctype html><meta charset="utf-8"><style>{FONT % "../"}
body{{margin:0;width:1200px;height:630px;background:#D9CFFA;color:#034F46;font-family:"Hanken Grotesk";position:relative;overflow:hidden}}
.rise{{white-space:nowrap}}.rise span{{white-space:pre}}</style>
<img src="../logo/lockup-teal.svg" style="position:absolute;left:72px;top:68px;width:330px">
<div style="position:absolute;left:62px;bottom:142px;font-size:186px;line-height:1;letter-spacing:-.045em">{rise("Speak freely.")}</div>
<div style="position:absolute;left:72px;bottom:68px;font-size:34px;font-weight:450">Dictation and meeting notes that run on your Mac.</div>''')

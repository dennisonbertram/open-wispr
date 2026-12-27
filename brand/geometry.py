"""Draws the OpenWispr mark: a rounded w whose stroke swells from a whisper, followed by a text cursor."""
import math


def _path(pts, step):
    """Outline of a variable-width stroke. pts: (x, y, heading, half-width). Round caps."""
    k = pts[::step] + ([pts[-1]] if (len(pts) - 1) % step else [])
    side = {g: [(x - g * math.sin(h) * r, y + g * math.cos(h) * r) for x, y, h, r in k] for g in (1, -1)}

    def curve(p):
        out = ""
        for i in range(len(p) - 1):
            a, b, c, d = p[max(i - 1, 0)], p[i], p[i + 1], p[min(i + 2, len(p) - 1)]
            out += (f"C{b[0]+(c[0]-a[0])/6:.2f} {b[1]+(c[1]-a[1])/6:.2f} "
                    f"{c[0]-(d[0]-b[0])/6:.2f} {c[1]-(d[1]-b[1])/6:.2f} {c[0]:.2f} {c[1]:.2f}")
        return out
    left, right = side[-1], side[1][::-1]
    r0, r1 = k[0][3], k[-1][3]
    return (f"M{left[0][0]:.2f} {left[0][1]:.2f}" + curve(left)
            + f"A{r1:.2f} {r1:.2f} 0 0 1 {right[0][0]:.2f} {right[0][1]:.2f}" + curve(right)
            + f"A{r0:.2f} {r0:.2f} 0 0 1 {left[0][0]:.2f} {left[0][1]:.2f}Z")


def _bar(x, y0, y1, w):
    r = w / 2
    return f"M{x-r:.2f} {y0+r:.2f}a{r:.2f} {r:.2f} 0 0 1 {w:.2f} 0V{y1-r:.2f}a{r:.2f} {r:.2f} 0 0 1 {-w:.2f} 0Z"


def mark(w0=6, w1=26, R=25, H=84, over=16, gap=17, power=1.0, n=240):
    """Returns (path, x, y, width, height). Every stem of the w ends on the same top and
    bottom line; the cursor passes both by `over`."""
    total = 4 * R
    width = lambda x: w0 + (w1 - w0) * max(0, min(1, x / total)) ** power
    d = ""
    for cup in (0, 1):
        x0, cy, xy = cup * 2 * R, H - R - w1 / 2, []
        length = 2 * cy + math.pi * R
        for i in range(n + 1):
            s = length * i / n
            t = (s - cy) / R
            if t < 0:
                r = width(x0) / 2
                xy.append((x0, r + (cy - r) * s / cy))
            elif t < math.pi:
                x = x0 + R - R * math.cos(t)
                xy.append((x, cy + (H - width(x) / 2 - cy) * math.sin(t)))
            else:
                x = x0 + 2 * R
                r = width(x) / 2
                xy.append((x, cy - (cy - r) * (s - cy - math.pi * R) / cy))
        pts = []
        for i, (x, y) in enumerate(xy):
            a, b = xy[max(i - 1, 0)], xy[min(i + 1, n)]
            pts.append((x, y, math.atan2(b[1] - a[1], b[0] - a[0]), width(x) / 2))
        d += _path(pts, 6)
    cx = total + w1 + gap
    d += _bar(cx, -over, H + over, w1)
    left = -w0 / 2
    return d, left, -over, cx + w1 / 2 - left, H + 2 * over


def small_mark():
    """Sturdier drawing for 24 px and below, where the hairline would vanish."""
    return mark(w0=13, w1=25, R=26, H=80, over=14, gap=17)

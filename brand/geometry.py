"""Draws the OpenWispr mark: one stroke that swells from a whisper into a text cursor."""
import math

def _sm(t): return t * t * (3 - 2 * t)

def wave(theta=78, R=26, L=44, w0=8, w1=30, a0=1.0, a1=1.0, n=400):
    """Centreline of a 'w' by integrating heading; returns [(x, y, heading, halfwidth)]. y points down."""
    th = math.radians(theta)
    turn = R * 2 * th * 1.0
    segs = [(L * a0, th, th), (turn, th, -th), (L, -th, -th), (turn, -th, th), (L, th, th), (turn, th, -th), (L * a1, -th, -th)]
    total = sum(s[0] for s in segs)
    pts, x, y, ds = [], 0.0, 0.0, total / n
    for i in range(n + 1):
        s = i * ds; acc = 0
        for ln, a, b in segs:
            if s <= acc + ln + 1e-9:
                u = min(1, max(0, (s - acc) / ln)); h = a + (b - a) * (.5 * u + .5 * _sm(u)); break
            acc += ln
        pts.append((x, y, h, (w0 + (w1 - w0) * (s / total) ** 1.0) / 2))
        x += math.cos(h) * ds; y += math.sin(h) * ds
    return pts

def outline(pts, step=10):
    """Variable-width stroke as a compact cubic path with round caps."""
    k = pts[::step]
    side = {}
    for sg in (1, -1):
        side[sg] = [(x - sg * math.sin(h) * r, y + sg * math.cos(h) * r) for x, y, h, r in k]
    def curve(p):
        out = []
        for i in range(len(p) - 1):
            a, b = p[max(i - 1, 0)], p[i]; c, d = p[i + 1], p[min(i + 2, len(p) - 1)]
            out.append(f"C{b[0]+(c[0]-a[0])/6:.2f} {b[1]+(c[1]-a[1])/6:.2f} {c[0]-(d[0]-b[0])/6:.2f} {c[1]-(d[1]-b[1])/6:.2f} {c[0]:.2f} {c[1]:.2f}")
        return "".join(out)
    L, Rr = side[-1], side[1][::-1]
    re, rs = k[-1][3], k[0][3]
    return (f"M{L[0][0]:.2f} {L[0][1]:.2f}" + curve(L) + f"A{re:.2f} {re:.2f} 0 0 1 {Rr[0][0]:.2f} {Rr[0][1]:.2f}"
            + curve(Rr) + f"A{rs:.2f} {rs:.2f} 0 0 1 {L[0][0]:.2f} {L[0][1]:.2f}Z")

def mark(gap=20, over=0, cw=None, **kw):
    """Returns (path, x0, y0, width, height): wave plus separate cursor bar."""
    p = wave(**kw); w1 = kw.get("w1", 30); cw = cw or w1
    xs = [q[0] for q in p]; top = min(q[1] - q[3] for q in p); bot = max(q[1] + q[3] for q in p)
    x = max(q[0] + abs(math.sin(q[2])) * q[3] for q in p) + gap
    y0, y1, r = top - over, bot + over, cw / 2
    bar = f"M{x:.2f} {y0+r:.2f}a{r:.2f} {r:.2f} 0 0 1 {cw:.2f} 0V{y1-r:.2f}a{r:.2f} {r:.2f} 0 0 1 {-cw:.2f} 0Z"
    left = min(q[0] - q[3] for q in p)
    return outline(p) + bar, left, y0, x + cw - left, y1 - y0

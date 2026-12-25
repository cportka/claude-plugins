#!/usr/bin/env python3
#
# a11y-check.py - static accessibility checks for one HTML page, including computed text contrast.
#
# Builds a tree from the HTML, applies the page's own CSS to it (cascade, specificity, layers,
# nesting, custom properties, media queries), and reports what the source alone can PROVE: text below
# the WCAG AA contrast ratio, controls and links with no name, links that go nowhere, images with no
# alt, blocked zoom, and so on. Where the source can't settle it - text over a photo, a stylesheet
# that isn't here, a page built by script - it says so instead of guessing.
#
# evaluate-site.sh runs this for its Accessibility dimension (#122); it also runs on its own.
# Python 3 standard library only. No browser, and no network unless --fetch is given.
#
# Usage:
#   a11y-check.py page.html [--root DIR] [--css extra.css ...]
#   a11y-check.py - --base https://example.com/ --fetch      # HTML on stdin, stylesheets via curl
#
# Options:
#   --root DIR   Site root, for root-relative stylesheet links like /assets/site.css.
#                Default: the page's own folder.
#   --css FILE   A stylesheet to apply as well (repeatable), when the CSS was fetched separately.
#   --base URL   The page's address, so its relative stylesheet links can be resolved.
#   --fetch      With --base: read the page's stylesheets with curl.
#   --timeout N  Seconds allowed for each stylesheet fetch (default 10).
#   --tsv        Print "status<TAB>message" lines (what evaluate-site.sh reads).
#   --json       Print the findings as JSON, with line numbers.
#   -h, --help   Show this help.
#
# Exit: 0 when the page was read, whatever was found (advisory, like evaluate-site.sh); 2 on bad usage.
#
import argparse
import html.parser
import ipaddress
import json
import math
import os
import re
import signal
import socket
import subprocess
import sys
import urllib.parse

# --- the page as a tree -----------------------------------------------------------------------

VOID = frozenset("area base br col embed hr img input link meta param source track wbr".split())
HEAD_TAGS = frozenset("base link meta noscript script style template title".split())
BLOCKS = frozenset(
    "address article aside blockquote details div dl fieldset figcaption figure footer form h1 h2 h3 "
    "h4 h5 h6 header hgroup hr main menu nav ol p pre search section table ul".split())
# An opening tag implies the end of these still-open ones, looking no further out than the stop set.
IMPLIED_END = {
    "li": ({"li"}, {"ul", "ol", "menu"}),
    "dt": ({"dt", "dd"}, {"dl"}), "dd": ({"dt", "dd"}, {"dl"}),
    "option": ({"option"}, {"select", "datalist", "optgroup"}),
    "optgroup": ({"option", "optgroup"}, {"select"}),
    "tr": ({"tr", "td", "th"}, {"table", "thead", "tbody", "tfoot"}),
    "td": ({"td", "th"}, {"tr", "table"}), "th": ({"td", "th"}, {"tr", "table"}),
    "thead": ({"thead", "tbody", "tfoot", "tr", "td", "th"}, {"table"}),
    "tbody": ({"thead", "tbody", "tfoot", "tr", "td", "th"}, {"table"}),
    "tfoot": ({"thead", "tbody", "tfoot", "tr", "td", "th"}, {"table"}),
}
MEDIA = frozenset("img picture video canvas svg iframe object embed".split())


class El(object):
    __slots__ = ("tag", "attrs", "parent", "kids", "line", "c", "classes", "n")

    def __init__(self, tag, attrs, parent, line):
        self.tag, self.attrs, self.parent, self.line = tag, attrs, parent, line
        self.kids = []          # child El objects and str text runs, in order
        self.c = None           # computed style for the environment being checked
        self.classes = frozenset((attrs.get("class") or "").split())

    def get(self, name, default=None):
        return self.attrs.get(name, default)

    def els(self):
        return [k for k in self.kids if k.__class__ is El]

    def walk(self):
        stack = [self]
        while stack:
            el = stack.pop()
            yield el
            stack.extend(reversed(el.els()))

    def up(self):
        el = self.parent
        while el is not None and el.tag != "#document":
            yield el
            el = el.parent

    def text(self):
        return "".join(k if k.__class__ is str else " " for k in self.kids)


class Page(html.parser.HTMLParser):
    """A small tree builder: implied <html>/<head>/<body>, implied end tags, void elements."""

    def __init__(self, source):
        html.parser.HTMLParser.__init__(self, convert_charrefs=True)
        self.doc = El("#document", {}, None, 0)
        self.html = self.head = self.body = None
        self.open = [self.doc]
        self.feed(source)
        self.close()
        self.ensure_body()
        self.els = [e for e in self.doc.walk() if e.tag != "#document"]
        self.ids, self.dup_ids = {}, set()
        for n, e in enumerate(self.els):
            e.n = n
            i = e.get("id")
            if i:
                if i in self.ids:
                    self.dup_ids.add(i)
                else:
                    self.ids[i] = e

    def push(self, tag, attrs):
        el = El(tag, attrs, self.open[-1], self.getpos()[0])
        self.open[-1].kids.append(el)
        self.open.append(el)
        return el

    def ensure_html(self):
        if self.html is None:
            self.html = self.push("html", {})

    def ensure_body(self):
        if self.body is None:
            self.ensure_html()
            del self.open[self.open.index(self.html) + 1:]
            self.body = self.push("body", {})

    def foreign(self):
        return any(e.tag in ("svg", "math") for e in self.open)

    def close_implied(self, tag):
        if tag in BLOCKS:
            for i in range(len(self.open) - 1, 0, -1):
                t = self.open[i].tag
                if t == "p":
                    del self.open[i:]
                    break
                if t in ("button", "td", "th", "object") or t in BLOCKS:
                    break
        rule = IMPLIED_END.get(tag)
        if rule:
            cut = None
            for i in range(len(self.open) - 1, 0, -1):
                t = self.open[i].tag
                if t in rule[1]:
                    break
                if t in rule[0]:
                    cut = i
            if cut:
                del self.open[cut:]

    def handle_starttag(self, tag, attrs, self_closing=False):
        d = {}
        for k, v in attrs:
            d.setdefault(k, v if v is not None else "")     # the first of a repeated attribute wins
        if tag in ("html", "body"):
            el = self.html if tag == "html" else self.body
            if el is None:
                if tag == "body":
                    self.ensure_body()
                    el = self.body
                else:
                    self.ensure_html()
                    el = self.html
                el.line = self.getpos()[0]
            for k, v in d.items():
                el.attrs.setdefault(k, v)
            el.classes = frozenset((el.attrs.get("class") or "").split())
            return
        foreign = self.foreign()
        if self.body is None and not foreign:
            if tag == "head":
                self.ensure_html()
                if self.head is None:
                    self.head = self.push("head", d)
                return
            if tag in HEAD_TAGS:
                self.ensure_html()
                if self.head is None:
                    self.head = self.push("head", {})
            else:
                self.ensure_body()
        if not foreign:
            self.close_implied(tag)
            here = self.open[-1].tag
            if tag in ("tr", "td", "th") and here == "table":       # browsers supply the missing <tbody>/<tr>
                here = self.push("tbody", {}).tag
            if tag in ("td", "th") and here in ("tbody", "thead", "tfoot"):
                self.push("tr", {})
        self.push(tag, d)
        if (tag in VOID and not foreign) or (self_closing and foreign):
            self.open.pop()

    def handle_startendtag(self, tag, attrs):
        # <div/> is just <div> in HTML; only SVG and MathML really self-close.
        self.handle_starttag(tag, attrs, self_closing=True)

    def handle_endtag(self, tag):
        if tag in ("html", "body"):
            return
        for i in range(len(self.open) - 1, 0, -1):
            if self.open[i].tag == tag:
                del self.open[i:]
                return
            if self.open[i].tag in ("body", "html"):
                return

    def handle_data(self, data):
        if data.strip():
            if self.body is None and self.open[-1].tag in ("#document", "html", "head"):
                self.ensure_body()
            self.open[-1].kids.append(data)
        elif self.open[-1].kids and self.open[-1].kids[-1].__class__ is not str:
            self.open[-1].kids.append(" ")


# --- colour -----------------------------------------------------------------------------------

NAMED = dict(zip(*[iter(
    "aliceblue f0f8ff antiquewhite faebd7 aqua 00ffff aquamarine 7fffd4 azure f0ffff beige f5f5dc "
    "bisque ffe4c4 black 000000 blanchedalmond ffebcd blue 0000ff blueviolet 8a2be2 brown a52a2a "
    "burlywood deb887 cadetblue 5f9ea0 chartreuse 7fff00 chocolate d2691e coral ff7f50 "
    "cornflowerblue 6495ed cornsilk fff8dc crimson dc143c cyan 00ffff darkblue 00008b darkcyan 008b8b "
    "darkgoldenrod b8860b darkgray a9a9a9 darkgreen 006400 darkgrey a9a9a9 darkkhaki bdb76b "
    "darkmagenta 8b008b darkolivegreen 556b2f darkorange ff8c00 darkorchid 9932cc darkred 8b0000 "
    "darksalmon e9967a darkseagreen 8fbc8f darkslateblue 483d8b darkslategray 2f4f4f "
    "darkslategrey 2f4f4f darkturquoise 00ced1 darkviolet 9400d3 deeppink ff1493 deepskyblue 00bfff "
    "dimgray 696969 dimgrey 696969 dodgerblue 1e90ff firebrick b22222 floralwhite fffaf0 "
    "forestgreen 228b22 fuchsia ff00ff gainsboro dcdcdc ghostwhite f8f8ff gold ffd700 goldenrod daa520 "
    "gray 808080 green 008000 greenyellow adff2f grey 808080 honeydew f0fff0 hotpink ff69b4 "
    "indianred cd5c5c indigo 4b0082 ivory fffff0 khaki f0e68c lavender e6e6fa lavenderblush fff0f5 "
    "lawngreen 7cfc00 lemonchiffon fffacd lightblue add8e6 lightcoral f08080 lightcyan e0ffff "
    "lightgoldenrodyellow fafad2 lightgray d3d3d3 lightgreen 90ee90 lightgrey d3d3d3 lightpink ffb6c1 "
    "lightsalmon ffa07a lightseagreen 20b2aa lightskyblue 87cefa lightslategray 778899 "
    "lightslategrey 778899 lightsteelblue b0c4de lightyellow ffffe0 lime 00ff00 limegreen 32cd32 "
    "linen faf0e6 magenta ff00ff maroon 800000 mediumaquamarine 66cdaa mediumblue 0000cd "
    "mediumorchid ba55d3 mediumpurple 9370db mediumseagreen 3cb371 mediumslateblue 7b68ee "
    "mediumspringgreen 00fa9a mediumturquoise 48d1cc mediumvioletred c71585 midnightblue 191970 "
    "mintcream f5fffa mistyrose ffe4e1 moccasin ffe4b5 navajowhite ffdead navy 000080 oldlace fdf5e6 "
    "olive 808000 olivedrab 6b8e23 orange ffa500 orangered ff4500 orchid da70d6 palegoldenrod eee8aa "
    "palegreen 98fb98 paleturquoise afeeee palevioletred db7093 papayawhip ffefd5 peachpuff ffdab9 "
    "peru cd853f pink ffc0cb plum dda0dd powderblue b0e0e6 purple 800080 rebeccapurple 663399 "
    "red ff0000 rosybrown bc8f8f royalblue 4169e1 saddlebrown 8b4513 salmon fa8072 sandybrown f4a460 "
    "seagreen 2e8b57 seashell fff5ee sienna a0522d silver c0c0c0 skyblue 87ceeb slateblue 6a5acd "
    "slategray 708090 slategrey 708090 snow fffafa springgreen 00ff7f steelblue 4682b4 tan d2b48c "
    "teal 008080 thistle d8bfd8 tomato ff6347 turquoise 40e0d0 violet ee82ee wheat f5deb3 "
    "white ffffff whitesmoke f5f5f5 yellow ffff00 yellowgreen 9acd32".split())] * 2))
# System colours as Chromium paints them, per colour scheme.
SYSTEM = {
    "light": {"canvas": "ffffff", "canvastext": "000000", "linktext": "0000ee", "buttonface": "efefef",
              "buttontext": "000000", "field": "ffffff", "fieldtext": "000000", "graytext": "808080",
              "mark": "ffff00", "marktext": "000000", "visitedtext": "551a8b"},
    "dark": {"canvas": "121212", "canvastext": "ffffff", "linktext": "9e9eff", "buttonface": "6b6b6b",
             "buttontext": "ffffff", "field": "3b3b3b", "fieldtext": "ffffff", "graytext": "808080",
             "mark": "ffff00", "marktext": "000000", "visitedtext": "d0adf0"},
}
CLEAR = (0.0, 0.0, 0.0, 0.0)
_FUNC = re.compile(r"^([a-z-]+)\((.*)\)$", re.S)


def split_top(s, sep=","):
    """Split at separators that aren't inside brackets or quotes. sep=' ' splits on whitespace."""
    out, depth, start, quote = [], 0, 0, None
    for i, ch in enumerate(s):
        if quote:
            if ch == quote and s[i - 1] != "\\":
                quote = None
        elif ch in "\"'":
            quote = ch
        elif ch in "([":
            depth += 1
        elif ch in ")]":
            depth -= 1
        elif depth == 0 and (ch == sep or (sep == " " and ch.isspace())):
            out.append(s[start:i])
            start = i + 1
    out.append(s[start:])
    out = [p.strip() for p in out]
    return [p for p in out if p] if sep == " " else out


def hex_color(h):
    if len(h) in (3, 4):
        h = "".join(c * 2 for c in h)
    if len(h) not in (6, 8):
        return None
    try:
        v = [int(h[i:i + 2], 16) / 255.0 for i in range(0, len(h), 2)]
    except ValueError:
        return None
    return tuple(v) if len(v) == 4 else (v[0], v[1], v[2], 1.0)


def number(tok, full=1.0):
    """'50%' -> half of full, 'none' -> 0, '12' -> 12. None when it isn't a number."""
    if tok == "none":
        return 0.0
    try:
        return float(tok[:-1]) / 100.0 * full if tok.endswith("%") else float(tok)
    except ValueError:
        v = calc(tok) if "(" in tok else None
        return v


def hue(tok):
    for unit, k in (("deg", 1.0), ("grad", 0.9), ("rad", 180.0 / math.pi), ("turn", 360.0)):
        if tok.endswith(unit):
            v = number(tok[:-len(unit)])
            return None if v is None else v * k
    return number(tok)


def clamp01(v):
    return 0.0 if v < 0.0 else 1.0 if v > 1.0 else v


def to_linear(c):
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def to_gamma(c):
    if c < 0:
        return -to_gamma(-c)
    return 12.92 * c if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055


def hsl_rgb(h, s, light):
    h = (h % 360.0) / 30.0
    a = s * min(light, 1 - light)

    def f(n):
        k = (n + h) % 12
        return light - a * max(-1.0, min(k - 3, 9 - k, 1.0))
    return f(0), f(8), f(4)


def oklab_rgb(L, a, b):
    l_ = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3
    m_ = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3
    s_ = (L - 0.0894841775 * a - 1.2914855480 * b) ** 3
    return tuple(clamp01(to_gamma(v)) for v in (
        4.0767416621 * l_ - 3.3077115913 * m_ + 0.2309699292 * s_,
        -1.2684380046 * l_ + 2.6097574011 * m_ - 0.3413193965 * s_,
        -0.0041960863 * l_ - 0.7034186147 * m_ + 1.7076147010 * s_))


def rgb_oklab(c):
    r, g, b = (to_linear(v) for v in c[:3])
    l_ = (0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b) ** (1 / 3.0)
    m_ = (0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b) ** (1 / 3.0)
    s_ = (0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b) ** (1 / 3.0)
    return (0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_)


def lab_rgb(L, a, b):
    fy = (L + 16) / 116.0
    fx, fz = fy + a / 500.0, fy - b / 200.0
    k, e = 24389 / 27.0, 216 / 24389.0
    x = fx ** 3 if fx ** 3 > e else (116 * fx - 16) / k
    y = fy ** 3 if L > 8 else L / k
    z = fz ** 3 if fz ** 3 > e else (116 * fz - 16) / k
    x, z = x * 0.3457 / 0.3585, z * (1 - 0.3457 - 0.3585) / 0.3585      # D50 white
    r = 3.1341358529 * x - 1.6173863321 * y - 0.4906619460 * z          # D50 XYZ -> linear sRGB
    g = -0.9787954765 * x + 1.9162543774 * y + 0.0334427530 * z
    bl = 0.0719554151 * x - 0.2289768264 * y + 1.4053860351 * z
    return tuple(clamp01(to_gamma(v)) for v in (r, g, bl))


def rgb_lab(c):
    r, g, b = (to_linear(v) for v in c[:3])
    x = (0.4360747 * r + 0.3850649 * g + 0.1430804 * b) * 0.3585 / 0.3457
    y = 0.2225045 * r + 0.7168786 * g + 0.0606169 * b
    z = (0.0139322 * r + 0.0971045 * g + 0.7141733 * b) * 0.3585 / (1 - 0.3457 - 0.3585)
    fx, fy, fz = (v ** (1 / 3.0) if v > 216 / 24389.0 else (24389 / 27.0 * v + 16) / 116 for v in (x, y, z))
    return 116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)


def parse_color(s, cur=None, scheme="light"):
    """A CSS colour as (r, g, b, a) in 0..1, or None when it isn't one we can work out."""
    s = s.strip().lower()
    if not s:
        return None
    if s[0] == "#":
        return hex_color(s[1:])
    if s in NAMED:
        return hex_color(NAMED[s])
    if s == "transparent":
        return CLEAR
    if s == "currentcolor":
        return cur
    if s in SYSTEM["light"]:
        return hex_color(SYSTEM[scheme][s])
    m = _FUNC.match(s)
    if not m:
        return None
    fn, body = m.group(1), m.group(2).strip()
    if fn == "light-dark":
        parts = split_top(body)
        return parse_color(parts[1 if scheme == "dark" else 0], cur, scheme) if len(parts) == 2 else None
    if fn == "color-mix":
        return color_mix(body, cur, scheme)
    body, _, alpha = body.partition("/") if "/" in body else (body, "", "")
    if fn == "color":
        p = split_top(body, " ")
        if len(p) != 4 or p[0] not in ("srgb", "srgb-linear", "display-p3"):
            return None
        v = [number(t) for t in p[1:]]
        if None in v:
            return None
        if p[0] == "srgb-linear":
            v = [to_gamma(c) for c in v]
        elif p[0] == "display-p3":
            r, g, b = (to_linear(c) for c in v)
            v = [to_gamma(1.2249401763 * r - 0.2249401763 * g),
                 to_gamma(-0.0420569547 * r + 1.0420569547 * g),
                 to_gamma(-0.0196375546 * r - 0.0786360455 * g + 1.0982736001 * b)]
        rgb = [clamp01(c) for c in v]
    else:
        p = [t for t in re.split(r"[\s,]+(?![^(]*\))", body.strip()) if t]
        if len(p) == 4 and not alpha:
            p, alpha = p[:3], p[3]              # the legacy rgba(r, g, b, a) form
        if len(p) != 3:
            return None                          # includes relative colours: rgb(from ...)
        if fn in ("rgb", "rgba"):
            v = [number(t, 255.0) for t in p]
            if None in v:
                return None
            rgb = [clamp01(c / 255.0) for c in v]
        elif fn in ("hsl", "hsla", "hwb"):
            h, a, b = hue(p[0]), number(p[1], 100.0), number(p[2], 100.0)
            if None in (h, a, b):
                return None
            a, b = a / 100.0, b / 100.0
            if fn == "hwb":
                if a + b >= 1:
                    rgb = [a / (a + b)] * 3
                else:
                    rgb = [c * (1 - a - b) + a for c in hsl_rgb(h, 1.0, 0.5)]
            else:
                rgb = [clamp01(c) for c in hsl_rgb(h, clamp01(a), clamp01(b))]
        elif fn in ("oklab", "oklch", "lab", "lch"):
            ok = fn[:2] == "ok"
            L = number(p[0], 1.0 if ok else 100.0)
            if fn.endswith("lab"):
                a, b = number(p[1], 0.4 if ok else 125.0), number(p[2], 0.4 if ok else 125.0)
            else:
                c, h = number(p[1], 0.4 if ok else 150.0), hue(p[2])
                if c is None or h is None:
                    return None
                a, b = c * math.cos(math.radians(h)), c * math.sin(math.radians(h))
            if None in (L, a, b):
                return None
            rgb = oklab_rgb(L, a, b) if ok else lab_rgb(L, a, b)
        else:
            return None
    al = number(alpha.strip()) if alpha.strip() else 1.0
    return None if al is None else (rgb[0], rgb[1], rgb[2], clamp01(al))


def color_mix(body, cur, scheme):
    parts = split_top(body)
    if len(parts) != 3:
        return None
    space = parts[0].replace("in", "", 1).split()
    cols, pcts = [], []
    for part in parts[1:]:
        pct, rest = None, []
        for tok in split_top(part, " "):
            if tok.endswith("%") and number(tok) is not None:
                pct = number(tok)
            else:
                rest.append(tok)
        col = parse_color(" ".join(rest), cur, scheme)
        if col is None:
            return None
        cols.append(col)
        pcts.append(pct)
    p1, p2 = pcts
    if p1 is None and p2 is None:
        p1 = p2 = 0.5
    elif p1 is None:
        p1 = 1 - p2
    elif p2 is None:
        p2 = 1 - p1
    total = p1 + p2
    if total <= 0:
        return None
    scale, w1, w2 = min(1.0, total), p1 / total, p2 / total
    a1, a2 = cols[0][3], cols[1][3]
    alpha = a1 * w1 + a2 * w2
    if alpha <= 0:
        return CLEAR
    space = space[0] if space else ""
    to, back = {"srgb": (lambda c: c[:3], lambda *v: v),
                "srgb-linear": (lambda c: [to_linear(v) for v in c[:3]], lambda *v: [to_gamma(x) for x in v]),
                "oklab": (rgb_oklab, oklab_rgb), "oklch": (rgb_oklab, oklab_rgb),
                "lab": (rgb_lab, lab_rgb), "lch": (rgb_lab, lab_rgb)}.get(space, (None, None))
    if to is None:
        return None                             # hsl, hwb, xyz: rare enough to say "can't tell"
    one, two = to(cols[0]), to(cols[1])
    if space in ("oklch", "lch"):               # mix chroma, and hue the short way round
        grey = 0.004 if space == "oklch" else 0.5
        (L1, p, q), (L2, r, t) = one, two
        c1, c2, h1, h2 = math.hypot(p, q), math.hypot(r, t), math.atan2(q, p), math.atan2(t, r)
        h1, h2 = (h2 if c1 < grey else h1), (h1 if c2 < grey else h2)
        turn = (h2 - h1 + math.pi) % (2 * math.pi) - math.pi
        L = (L1 * a1 * w1 + L2 * a2 * w2) / alpha
        C = (c1 * a1 * w1 + c2 * a2 * w2) / alpha
        mixed = (L, C * math.cos(h1 + turn * w2), C * math.sin(h1 + turn * w2))
    else:
        mixed = [(x * a1 * w1 + y * a2 * w2) / alpha for x, y in zip(one, two)]
    rgb = [clamp01(v) for v in back(*mixed)]
    return (rgb[0], rgb[1], rgb[2], alpha * scale)


def over(top, under):
    a = top[3] + under[3] * (1 - top[3])
    if a <= 0:
        return CLEAR
    k = under[3] * (1 - top[3])
    return ((top[0] * top[3] + under[0] * k) / a, (top[1] * top[3] + under[1] * k) / a,
            (top[2] * top[3] + under[2] * k) / a, a)


def fade(c, opacity):
    return (c[0], c[1], c[2], c[3] * opacity)


def luminance(c):
    return 0.2126 * to_linear(c[0]) + 0.7152 * to_linear(c[1]) + 0.0722 * to_linear(c[2])


def contrast(a, b):
    x, y = luminance(a), luminance(b)
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)


def hexed(c):
    return "#%02x%02x%02x" % tuple(int(round(v * 255)) for v in c[:3])


# --- lengths ----------------------------------------------------------------------------------

_LEN = re.compile(r"\s*(?:([+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?)([a-z%]*)|([a-z-]+)?\(|([)+*/,-]))", re.I)
UNITS = {"px": 1.0, "pt": 96 / 72.0, "pc": 16.0, "in": 96.0, "cm": 96 / 2.54, "mm": 96 / 25.4,
         "q": 96 / 101.6}


def calc(s, em=16.0, rem=16.0, vw=1280.0, vh=800.0, pct=None):
    """Evaluate a CSS length, including calc()/min()/max()/clamp(). None when it can't be."""
    toks, i = [], 0
    s = s.strip().lower()
    while i < len(s):
        m = _LEN.match(s, i)
        if not m or m.end() == i:
            return None
        if m.group(1) is not None:
            v, u = float(m.group(1)), m.group(2)
            # "2 - 1" and "2 -1" both tokenise with a signed number; a sign right after a value is
            # the operator, so split it back out.
            if m.group(1)[0] in "+-" and toks and (toks[-1] == ")" or isinstance(toks[-1], float)):
                toks.append(m.group(1)[0])
                v = abs(v)
            if u in UNITS:
                v *= UNITS[u]
            elif u in ("em",):
                v *= em
            elif u in ("ex", "ch"):
                v *= em * 0.5
            elif u == "rem":
                v *= rem
            elif u in ("vw", "svw", "lvw", "dvw", "vi", "cqw", "cqi"):
                v *= vw / 100.0
            elif u in ("vh", "svh", "lvh", "dvh", "vb", "cqh", "cqb"):
                v *= vh / 100.0
            elif u == "vmin":
                v *= min(vw, vh) / 100.0
            elif u == "vmax":
                v *= max(vw, vh) / 100.0
            elif u == "%":
                if pct is None:
                    return None
                v *= pct / 100.0
            elif u:
                return None
            toks.append(v)
        elif m.group(4):
            toks.append(m.group(4))
        else:
            toks.append((m.group(3) or "") + "(")
        i = m.end()
    pos = [0]

    def peek():
        return toks[pos[0]] if pos[0] < len(toks) else None

    def take():
        pos[0] += 1
        return toks[pos[0] - 1]

    def expr():
        v = term()
        while peek() in ("+", "-"):
            v = v + term() if take() == "+" else v - term()
        return v

    def term():
        v = atom()
        while peek() in ("*", "/"):
            v = v * atom() if take() == "*" else v / atom()
        return v

    def atom():
        t = take()
        if isinstance(t, float):
            return t
        if t == "-":
            return -atom()
        if isinstance(t, str) and t.endswith("("):
            args = [expr()]
            while peek() == ",":
                take()
                args.append(expr())
            if take() != ")":
                raise ValueError
            fn = t[:-1]
            if fn in ("", "calc") and len(args) == 1:
                return args[0]
            if fn == "min":
                return min(args)
            if fn == "max":
                return max(args)
            if fn == "clamp" and len(args) == 3:
                return max(args[0], min(args[1], args[2]))
        raise ValueError
    try:
        v = expr()
        return v if pos[0] == len(toks) else None
    except (ValueError, IndexError, TypeError, ZeroDivisionError):
        return None


# --- CSS: scanning, conditions, selectors -----------------------------------------------------

_COMMENT = re.compile(r"(\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*')|/\*.*?\*/", re.S)
_SPECIAL = re.compile(
    r"\\.|\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'|url\(\s*[^\"'\s)][^)]*\)|[(){}\[\];]", re.S | re.I)


def css_items(css, i, end):
    """Yield (prelude, body_start, body_end) for each rule or statement; body_* are None for 'x: y;'."""
    start, depth = i, 0
    while True:
        m = _SPECIAL.search(css, i, end)
        if not m:
            tail = css[start:end].strip()
            if tail:
                yield tail, None, None
            return
        t, i = m.group(), m.end()
        if t in ("(", "["):
            depth += 1
        elif t in (")", "]"):
            depth = max(0, depth - 1)
        elif t == ";" and depth == 0:
            head = css[start:m.start()].strip()
            if head:
                yield head, None, None
            start = i
        elif t == "{" and depth == 0:
            level, j = 1, i
            while level:
                n = _SPECIAL.search(css, j, end)
                if not n:
                    j = end + 1
                    break
                j = n.end()
                level += {"{": 1, "}": -1}.get(n.group(), 0)
            yield css[start:m.start()].strip(), i, min(j - 1, end)
            i = start = min(j, end)
        elif t == "}":
            start = i


def condition(text, leaf):
    """Evaluate a media/supports condition: and / or / not, brackets, and leaf tests."""
    toks, i, text = [], 0, text.strip()
    while i < len(text):
        if text[i].isspace():
            i += 1
        elif text[i] == "(" or re.match(r"[a-z-]+\(", text[i:]):
            j = text.index("(", i)
            fn, depth, k = text[i:j], 0, j
            while k < len(text):
                depth += {"(": 1, ")": -1}.get(text[k], 0)
                k += 1
                if depth == 0:
                    break
            inner = text[j + 1:k - 1].strip()
            if fn:
                toks.append(leaf(fn, inner))
            elif inner[:1] == "(" or re.match(r"not\b|[a-z-]+\(", inner):
                toks.append(condition(inner, leaf))
            else:
                toks.append(leaf("", inner))
            i = k
        else:
            m = re.match(r"[^\s(]+", text[i:])
            toks.append(m.group())
            i += m.end()
    value, op, negate = None, "and", False
    for t in toks:
        if t in ("and", "or") and t is not True and t is not False:
            op = t
        elif t == "not":
            negate = True
        else:
            t = (t is True) != negate if isinstance(t, bool) else False
            negate = False
            value = t if value is None else (value and t) if op == "and" else (value or t)
    return bool(value)


class Env(object):
    """What the page is being looked at with."""

    def __init__(self, name, width, height, scheme="light", touch=False):
        self.name, self.width, self.height, self.scheme, self.touch = name, width, height, scheme, touch
        self.memo = {}

    def media(self, query):
        if query not in self.memo:
            self.memo[query] = any(self.query(q) for q in split_top(query.lower())) if query.strip() else True
        return self.memo[query]

    def query(self, q):
        m = re.match(r"\s*(?:(not|only)\s+)?(all|screen|print|speech|tty|tv|projection)\b\s*(?:and\b)?(.*)$", q, re.S)
        if m:
            ok = m.group(2) in ("all", "screen") and (not m.group(3).strip() or condition(m.group(3), self.feature))
            return not ok if m.group(1) == "not" else ok
        return condition(q, self.feature)

    def feature(self, fn, text):
        if fn:
            return False
        size = {"width": self.width, "device-width": self.width, "inline-size": self.width,
                "height": self.height, "device-height": self.height, "block-size": self.height}

        def px(v):
            return calc(v, vw=self.width, vh=self.height)
        m = re.match(r"^(?:(.+?)\s*(<=?|>=?))?\s*([a-z-]+)\s*(?:(<=?|>=?|=)\s*(.+))?$", text)
        if m and m.group(3) in size and (m.group(2) or m.group(4)):
            v, ok = size[m.group(3)], True
            test = {"<": lambda a, b: a < b, "<=": lambda a, b: a <= b, ">": lambda a, b: a > b,
                    ">=": lambda a, b: a >= b, "=": lambda a, b: a == b}
            if m.group(2):
                b = px(m.group(1))
                ok = b is not None and test[m.group(2)](b, v)
            if ok and m.group(4):
                b = px(m.group(5))
                ok = b is not None and test[m.group(4)](v, b)
            return ok
        name, _, value = (p.strip() for p in text.partition(":"))
        base = name[4:] if name[:4] in ("min-", "max-") else name
        if base in size and value:
            b = px(value)
            if b is None:
                return False
            v = size[base]
            return v >= b if name[:4] == "min-" else v <= b if name[:4] == "max-" else v == b
        if base in size:
            return True
        if name == "orientation":
            return value == ("portrait" if self.height >= self.width else "landscape")
        if name == "prefers-color-scheme":
            return value in ("", self.scheme)
        if name in ("hover", "any-hover"):
            return value in (("none",) if self.touch else ("", "hover"))
        if name in ("pointer", "any-pointer"):
            return value in (("", "coarse") if self.touch else ("", "fine"))
        if name.startswith("prefers-"):
            return value == "no-preference"
        if name in ("min-resolution", "-webkit-min-device-pixel-ratio"):
            return self.touch or value in ("1", "1dppx", "96dpi", "0")
        return value in {"display-mode": ("browser",), "scripting": ("enabled",), "forced-colors": ("none",),
                         "inverted-colors": ("none",), "update": ("fast",), "color-gamut": ("srgb",)}.get(name, ()) \
            or (name in ("color", "grid", "update", "scripting") and not value and name != "grid")


def supports(fn, text):
    """@supports leaf. Answers for a current Chromium, which is what most visitors have."""
    if fn:
        return fn in ("selector", "font-tech", "font-format")
    prop, _, value = (p.strip() for p in text.lower().partition(":"))
    return not (prop.startswith(("-moz-", "-ms-", "-o-", "margin-trim", "-webkit-hyphens", "-webkit-touch-callout"))
                or value.startswith("-moz-"))


_IDENT = r"(?:\\[0-9a-fA-F]{1,6}\s?|\\.|[\w-]|[^\x00-\x7f])+"
_SEL = re.compile(
    r"(?P<comb>\s*[>+~]\s*|\s+)|#(?P<id>" + _IDENT + r")|\.(?P<cls>" + _IDENT + r")|(?P<star>\*)"
    r"|(?P<pe>::)(?P<pen>[\w-]+)|:(?P<pc>[\w-]+)|\[\s*(?P<attr>" + _IDENT + r")\s*"
    r"(?:(?P<op>[~|^$*]?=)\s*(?P<val>\"[^\"]*\"|'[^']*'|[^\]\s]+)\s*(?P<ci>[iIsS])?\s*)?\]"
    r"|(?P<tag>" + _IDENT + r")", re.S)
RESTING_NEVER = frozenset(
    "hover active focus focus-visible focus-within target visited host host-context fullscreen modal "
    "popover-open open autofill -webkit-autofill user-invalid user-valid invalid out-of-range "
    "playing paused current past future".split())


def unescape(s):
    if "\\" not in s:
        return s
    return re.sub(r"\\(?:([0-9a-fA-F]{1,6})\s?|(.))",
                  lambda m: chr(int(m.group(1), 16)) if m.group(1) else m.group(2), s, flags=re.S)


class Compound(object):
    __slots__ = ("tag", "id", "classes", "attrs", "pseudos", "comb")

    def __init__(self):
        self.tag = self.id = self.comb = None       # comb: how this one relates to the one on its left
        self.classes, self.attrs, self.pseudos = [], [], []


def parse_nth(arg):
    arg = arg.split(" of ")[0].replace(" ", "").lower()
    if arg in ("odd", "even"):
        return (2, 1 if arg == "odd" else 0)
    m = re.match(r"^([+-]?\d*)n([+-]\d+)?$", arg)
    if m:
        a = m.group(1)
        return (int(a + "1") if a in ("", "+", "-") else int(a), int(m.group(2) or 0))
    return (0, int(arg)) if re.match(r"^[+-]?\d+$", arg) else None


def parse_selector(text):
    """One complex selector -> (compounds right-to-left, specificity, pseudo-element) or None."""
    text = text.strip()
    parts, cur, spec, pe, i = [], Compound(), [0, 0, 0], None, 0
    fresh = True
    while i < len(text):
        m = _SEL.match(text, i)
        if not m or m.end() == i:
            return None
        i = m.end()
        kind = m.lastgroup
        if m.group("comb") is not None:
            if fresh:
                return None
            parts.append(cur)
            cur, fresh = Compound(), True
            cur.comb = m.group("comb").strip() or " "
            continue
        fresh = False
        if m.group("id"):
            cur.id = unescape(m.group("id"))
            spec[0] += 1
        elif m.group("cls"):
            cur.classes.append(unescape(m.group("cls")))
            spec[1] += 1
        elif m.group("tag"):
            cur.tag = unescape(m.group("tag")).lower()
            spec[2] += 1
        elif m.group("attr"):
            v = m.group("val")
            if v and v[0] in "\"'":
                v = v[1:-1]
            cur.attrs.append((m.group("attr").lower(), m.group("op"), unescape(v) if v is not None else None,
                              bool(m.group("ci")) and m.group("ci") in "iI"))
            spec[1] += 1
        elif m.group("star") or kind == "star":
            pass
        else:
            name = (m.group("pen") or m.group("pc")).lower()
            arg = None
            if text[i:i + 1] == "(":
                depth, j = 0, i
                while j < len(text):
                    depth += {"(": 1, ")": -1}.get(text[j], 0)
                    j += 1
                    if depth == 0:
                        break
                arg, i = text[i + 1:j - 1], j
            if m.group("pe") or name in ("before", "after", "first-line", "first-letter"):
                pe = name
                spec[2] += 1
                continue
            if name in ("is", "where", "not", "has", "matches", "-webkit-any"):
                subs = [parse_selector(p) if name != "has" else parse_relative(p) for p in split_top(arg or "")]
                good = [p for p in subs if p]
                if name == "not" and len(good) != len(subs):
                    return None
                cur.pseudos.append((name, good))
                if name != "where" and good:
                    best = max(p[1] for p in good)
                    spec = [a + b for a, b in zip(spec, best)]
            else:
                spec[1] += 1
                cur.pseudos.append((name, parse_nth(arg) if name.startswith("nth-") and arg else arg))
    if fresh:
        return None
    parts.append(cur)
    parts.reverse()
    return parts, tuple(spec), pe


def parse_relative(text):
    m = re.match(r"^\s*([>+~])\s*(.*)$", text, re.S)
    got = parse_selector(m.group(2) if m else text)
    return None if not got else (got[0], got[1], (m.group(1) if m else " "))


def siblings(el):
    return el.parent.els() if el.parent is not None else [el]


def nth_ok(ab, n):
    if ab is None:
        return False
    a, b = ab
    return n == b if a == 0 else (n - b) % a == 0 and (n - b) // a >= 0


def pseudo_ok(el, name, arg):
    if name in RESTING_NEVER:
        return False
    if name == "root":
        return el.tag == "html"
    if name in ("is", "where", "matches", "-webkit-any"):
        return any(matches(el, s[0]) for s in arg)
    if name == "not":
        return not any(matches(el, s[0]) for s in arg)
    if name == "has":
        for parts, _, rel in arg:
            if rel == " ":
                pool = (d for d in el.walk() if d is not el)
            elif rel == ">":
                pool = el.els()
            else:
                sibs = siblings(el)
                at = sibs.index(el) + 1
                pool = sibs[at:at + 1] if rel == "+" else sibs[at:]
            if any(matches(d, parts) for d in pool):
                return True
        return False
    if name in ("link", "any-link"):
        return el.tag in ("a", "area") and "href" in el.attrs
    if name in ("first-child", "last-child", "only-child", "nth-child", "nth-last-child"):
        sibs = siblings(el)
        i, n = sibs.index(el) + 1, len(sibs)
        return {"first-child": i == 1, "last-child": i == n, "only-child": n == 1}.get(name) \
            if name in ("first-child", "last-child", "only-child") \
            else nth_ok(arg, i if name == "nth-child" else n - i + 1)
    if name.endswith("of-type"):
        sibs = [s for s in siblings(el) if s.tag == el.tag]
        i, n = sibs.index(el) + 1, len(sibs)
        if name in ("nth-of-type", "nth-last-of-type"):
            return nth_ok(arg, i if name == "nth-of-type" else n - i + 1)
        return {"first-of-type": i == 1, "last-of-type": i == n, "only-of-type": n == 1}.get(name, False)
    if name == "empty":
        return not any(k.__class__ is El or k.strip() for k in el.kids)
    if name == "checked":
        return "checked" in el.attrs or "selected" in el.attrs
    if name in ("disabled", "enabled"):
        form = el.tag in ("button", "input", "select", "textarea", "fieldset", "option", "optgroup")
        return form and ("disabled" in el.attrs) == (name == "disabled")
    if name == "indeterminate":
        return el.tag == "progress" and "value" not in el.attrs
    if name == "required":
        return "required" in el.attrs
    if name == "optional":
        return el.tag in ("input", "select", "textarea") and "required" not in el.attrs
    if name == "placeholder-shown":
        return "placeholder" in el.attrs and not el.get("value")
    if name in ("read-only", "read-write"):
        rw = el.tag in ("input", "textarea") and "readonly" not in el.attrs and "disabled" not in el.attrs
        return rw == (name == "read-write")
    if name == "lang":
        want = (arg or "").strip("\"' ").lower()
        for e in [el] + list(el.up()):
            if e.get("lang"):
                have = e.get("lang").lower()
                return have == want or have.startswith(want + "-")
        return False
    if name == "dir":
        return (arg or "").strip() == "ltr"
    return name in ("valid", "in-range", "defined", "scope")


def compound_ok(el, c):
    if c.tag is not None and c.tag != el.tag:
        return False
    if c.id is not None and c.id != el.get("id"):
        return False
    for k in c.classes:
        if k not in el.classes:
            return False
    for name, op, want, ci in c.attrs:
        have = el.attrs.get(name)
        if have is None:
            return False
        if op is None:
            continue
        if ci or name in ("type", "method", "lang", "dir", "align"):
            have, want = have.lower(), want.lower()
        if op == "=":
            ok = have == want
        elif op == "~=":
            ok = want in have.split()
        elif op == "|=":
            ok = have == want or have.startswith(want + "-")
        elif not want:
            ok = False
        else:
            ok = have.startswith(want) if op == "^=" else have.endswith(want) if op == "$=" else want in have
        if not ok:
            return False
    return all(pseudo_ok(el, name, arg) for name, arg in c.pseudos)


def matches(el, parts, i=0):
    c = parts[i]
    if not compound_ok(el, c):
        return False
    if i == len(parts) - 1:
        return True
    comb = c.comb
    if comb == " ":
        # When only descendant steps remain, the nearest matching ancestor is as good as any, so stop there:
        # "div div div div" on deeply nested markup would otherwise try every combination.
        simple = all(p.comb in (" ", None) for p in parts[i + 1:])
        for p in el.up():
            if compound_ok(p, parts[i + 1]):
                if matches(p, parts, i + 1):
                    return True
                if simple:
                    return False
        return False
    if comb == ">":
        return el.parent is not None and el.parent.tag != "#document" and matches(el.parent, parts, i + 1)
    sibs = siblings(el)
    at = sibs.index(el)
    if comb == "+":
        return at > 0 and matches(sibs[at - 1], parts, i + 1)
    return any(matches(s, parts, i + 1) for s in sibs[:at])


# --- CSS: the stylesheet ----------------------------------------------------------------------

LONGHANDS = frozenset(
    "color background-color background-image background-clip -webkit-background-clip "
    "-webkit-text-fill-color font-size font-weight opacity display visibility position top right bottom "
    "left width height overflow clip clip-path text-indent filter mix-blend-mode color-scheme content "
    "grid-area grid-row grid-column text-shadow font-family underline border-under box-shadow".split())
SHORTHANDS = {
    "background": ("background-color", "background-image", "background-clip"),
    "font": ("font-size", "font-weight", "font-family"),
    "inset": ("top", "right", "bottom", "left"),
    "overflow-x": ("overflow",),
    "all": tuple(sorted(LONGHANDS - {"content"})),
}
INHERITED = frozenset(["color", "font-size", "font-weight", "visibility", "color-scheme", "text-indent",
                       "-webkit-text-fill-color", "text-shadow"])
UA_CSS = """
[hidden],area,base,datalist,head,link,meta,noembed,noframes,noscript,param,script,style,template,title,
dialog:not([open]),rp{display:none}
a:any-link{color:linktext;text-decoration:underline}
h1{font-size:2em;font-weight:bold}h2{font-size:1.5em;font-weight:bold}h3{font-size:1.17em;font-weight:bold}
h4{font-weight:bold}h5{font-size:.83em;font-weight:bold}h6{font-size:.67em;font-weight:bold}
b,strong{font-weight:bolder}th{font-weight:bold}small,sub,sup{font-size:smaller}
mark{background-color:mark;color:marktext}hr{color:gray}
button,input,select,textarea{font-size:13.3333px;font-weight:400;text-indent:0}
button,input[type=submit],input[type=reset],input[type=button]{color:buttontext;background-color:buttonface}
input,select,textarea{color:fieldtext;background-color:field}select{background-color:buttonface}
input[type=checkbox],input[type=radio],input[type=range],input[type=image],input[type=hidden]{background-color:transparent}
input[type=file]{color:inherit;background-color:transparent}input[type=hidden]{display:none}
"""
MONO = frozenset(["code", "kbd", "samp", "pre", "tt"])


class Rule(object):
    __slots__ = ("parts", "spec", "pe", "decls", "conds", "layer", "order", "text")


class Sheet(object):
    def __init__(self):
        self.rules, self.order = [], 0
        self.layers, self.registered = {}, {}
        self.animated = self.reduced = self.dark = False
        self.kills_outline, self.styles_focus = None, False

    def add(self, css, conds=(), base="", loader=None, layer=None, ua=False):
        css = _COMMENT.sub(lambda m: m.group(1) or " ", css).replace("<!--", " ").replace("-->", " ")
        self.flatten(css, 0, len(css), tuple(conds), layer, None, base, loader, ua)

    def layer_rank(self, name):
        if name not in self.layers:
            self.layers[name] = len(self.layers) + 1
        return self.layers[name]

    def flatten(self, css, start, end, conds, layer, parent, base, loader, ua):
        decls, order = [], None
        for head, b0, b1 in css_items(css, start, end):
            if b0 is None:
                if head[:1] == "@":
                    self.statement(head, conds, base, loader)
                elif parent is not None:
                    got = self.declaration(head)
                    if got:
                        if order is None:
                            self.order += 1
                            order = self.order
                        decls.extend(got)
                continue
            if head[:1] != "@":
                self.flatten(css, b0, b1, conds, layer, nest(parent, head), base, loader, ua)
                continue
            m = re.match(r"@([\w-]+)\s*(.*)$", head, re.S)
            name, rest = (m.group(1).lower(), m.group(2).strip()) if m else ("", "")
            if name == "media":
                low = rest.lower()
                self.reduced = self.reduced or "prefers-reduced-motion" in low
                self.dark = self.dark or "prefers-color-scheme" in low
                self.flatten(css, b0, b1, conds + (rest,), layer, parent, base, loader, ua)
            elif name == "supports":
                if condition(rest.lower(), supports):
                    self.flatten(css, b0, b1, conds, layer, parent, base, loader, ua)
            elif name == "layer":
                full = (layer + "." if layer else "") + (rest or "anonymous-%d" % self.order)
                self.layer_rank(full)
                self.flatten(css, b0, b1, conds, full, parent, base, loader, ua)
            elif name == "property":
                init = re.search(r"initial-value\s*:\s*([^;]+)", css[b0:b1])
                if init:
                    self.registered[rest] = init.group(1).strip()
        if decls:
            self.emit(parent, decls, conds, layer, order, ua)

    def statement(self, head, conds, base, loader):
        low = head.lower()
        if low.startswith("@layer"):
            for n in split_top(head[6:]):
                self.layer_rank(n)
        elif low.startswith("@import") and loader:
            m = re.match(r"@import\s+(?:url\(\s*)?[\"']?([^\"')\s]+)[\"']?\s*\)?\s*(.*)$", head, re.S | re.I)
            if m:
                media, lay = m.group(2).strip(), None
                lm = re.match(r"layer(?:\(([^)]*)\))?\s*(.*)$", media, re.S | re.I)
                if lm:
                    lay, media = lm.group(1) or "anonymous-import-%d" % self.order, lm.group(2)
                    self.layer_rank(lay)
                media = re.sub(r"^supports\([^)]*\)\s*", "", media, flags=re.I)
                loader(m.group(1), base, conds + ((media,) if media else ()), lay)

    def declaration(self, text):
        prop, sep, value = text.partition(":")
        prop, value = prop.strip(), value.strip()
        if not sep or not prop:
            return None
        imp = False
        m = re.search(r"\s*!\s*important\s*$", value, re.I)
        if m:
            value, imp = value[:m.start()].rstrip(), True
        if prop[:2] == "--":
            return [(prop, prop, value, imp)]
        prop = prop.lower()
        if prop.startswith("animation") and "infinite" in value.lower():
            self.animated = True
        if prop == "outline" or prop in ("outline-style", "outline-width"):
            return [("outline", prop, value, imp)]
        if prop in ("text-decoration", "text-decoration-line"):
            return [("underline", prop, value, imp)]
        if prop in ("border", "border-bottom", "border-style", "border-bottom-style", "border-width", "border-bottom-width"):
            return [("border-under", prop, value, imp)]
        if prop in ("border-color", "transform", "border-bottom-color"):
            return [("ring", prop, value, imp)]
        if prop in SHORTHANDS:
            return [(name, prop, value, imp) for name in SHORTHANDS[prop]]
        return [(prop, prop, value, imp)] if prop in LONGHANDS else None

    def emit(self, selector, decls, conds, layer, order, ua):
        focus = ":focus" in selector
        gone = [d for d in decls if d[0] == "outline" and re.match(r"^(none|0|0px|transparent)\b", d[2].strip().lower())]
        if focus or gone:
            shown = [d for d in decls if d[0] in ("ring", "box-shadow", "underline", "border-under", "background-color",
                                                  "background-image", "color") or
                     (d[0] == "outline" and d not in gone)]
            shown = [d for d in shown if d[2].strip().lower() not in ("none", "0", "unset", "initial")]
            if focus and shown:
                self.styles_focus = True
            elif gone and not ua and ":not(:focus-visible)" not in selector and self.kills_outline is None:
                self.kills_outline = selector
        decls = [d for d in decls if d[0] not in ("outline", "ring")]
        if not decls:
            return
        for part in split_top(selector):
            got = parse_selector(part)
            if not got:
                continue
            r = Rule()
            r.parts, r.spec, r.pe = got
            r.decls, r.conds, r.order, r.text = decls, conds, order, part
            r.layer = -1 if ua else self.layer_rank(layer) if layer else 10 ** 6
            self.rules.append(r)


def nest(parent, head):
    if parent is None:
        return head
    wrap = ":is(%s)" % parent if len(split_top(parent)) > 1 else parent
    out = []
    for part in split_top(head):
        if "&" in part:
            out.append(part.replace("&", wrap))
        else:
            out.append(wrap + " " + part)
    return ", ".join(out)


# --- computed style ---------------------------------------------------------------------------

class Style(object):
    """The handful of computed values the checks need."""
    __slots__ = ("color", "ink", "bg", "image", "size", "weight", "opacity", "none", "hidden", "offscreen",
                 "position", "cover", "props", "scheme", "blend", "veil", "area", "gen", "shadow", "indent", "clip",
                 "mono", "fixed", "marked")


ZERO = frozenset(["0", "0px", "0%", "0em", "0rem"])
FONT_KEYWORDS = {"xx-small": 9, "x-small": 10, "small": 13, "medium": 16, "large": 18, "x-large": 24,
                 "xx-large": 32, "xxx-large": 48}


class View(object):
    """The page styled for one environment."""

    def __init__(self, page, sheet, env):
        self.page, self.sheet, self.env = page, sheet, env
        self.index, self.pseudo = ({}, {}, {}, []), ({}, {}, {}, [])
        for r in sheet.rules:
            if not all(env.media(q) for q in r.conds):
                continue
            if r.pe in (None, "before", "after"):
                ids, classes, tags, rest = self.pseudo if r.pe else self.index
                c = r.parts[0]
                if c.id is not None:
                    ids.setdefault(c.id, []).append(r)
                elif c.classes:
                    classes.setdefault(c.classes[0], []).append(r)
                elif c.tag is not None:
                    tags.setdefault(c.tag, []).append(r)
                else:
                    rest.append(r)
        root = Style()
        root.scheme, root.size, root.weight, root.props = "light", 16.0, 400, {}
        meta = next((e.get("content", "").lower() for e in page.els if e.tag == "meta" and
                     e.get("name", "").lower() == "color-scheme"), "")
        if "dark" in meta and (env.scheme == "dark" or "light" not in meta):
            root.scheme = "dark"
        root.color = root.ink = parse_color("canvastext", None, root.scheme)
        root.opacity, root.none, root.hidden, root.offscreen, root.indent = 1.0, False, False, False, 0.0
        root.bg, root.image, root.shadow, root.mono, root.fixed = CLEAR, None, False, False, False
        self.rem = 16.0
        self.canvas = hex_color("ffffff")
        stack = [(page.html, root)]
        while stack:
            el, inherited = stack.pop()
            el.c = self.compute(el, inherited)
            if el is page.html:
                self.rem = el.c.size
                self.canvas = hex_color(SYSTEM[el.c.scheme]["canvas"])
            shut = el.tag == "details" and "open" not in el.attrs
            for k in el.els():
                stack.append((k, el.c))
                if shut and k.tag != "summary":
                    k.c = "closed"

    def candidates(self, el, index):
        ids, classes, tags, rest = index
        out = list(rest)
        i = el.get("id")
        if i in ids:
            out += ids[i]
        for c in el.classes:
            if c in classes:
                out += classes[c]
        if el.tag in tags:
            out += tags[el.tag]
        return out

    def cascade(self, el, index, pe=None):
        best = {}

        def offer(name, prop, value, key):
            if name not in best or key >= best[name][0]:
                best[name] = (key, prop, value)
        for r in self.candidates(el, index):
            if r.pe == pe and matches(el, r.parts):
                for name, prop, value, imp in r.decls:
                    layer = (10 ** 7 - r.layer) if imp else r.layer
                    offer(name, prop, value, (imp, layer, r.spec, r.order))
        if pe is None:
            for attr, name in (("bgcolor", "background-color"), ("color", "color"), ("text", "color")):
                v = el.get(attr)
                if v and (attr == "bgcolor" or (attr == "color" and el.tag == "font") or (attr == "text" and el.tag == "body")):
                    offer(name, name, v if v[:1] == "#" or v.lower() in NAMED else "#" + v, (False, 0, (0, 0, 0), 0))
            if el.get("style"):
                for text, b0, _ in css_items(el.get("style"), 0, len(el.get("style"))):
                    for name, prop, value, imp in (self.sheet.declaration(text) or []) if b0 is None else []:
                        offer(name, prop, value, (imp, 10 ** 8, (0, 0, 0), 0))
        return best

    def custom(self, best, base):
        raw = {k: v[2] for k, v in best.items() if k[:2] == "--"}
        if not raw:
            return base
        registered = self.sheet.registered

        def look(name, seen):
            if name in raw and name not in seen:
                v = raw[name]
                low = v.strip().lower()
                if low == "initial":
                    return registered.get(name)
                if low in ("inherit", "unset", "revert", "revert-layer"):
                    return base.get(name, registered.get(name))
                return substitute(v, lambda n: look(n, seen | {name}))
            return None if name in raw else base.get(name, registered.get(name))
        out = dict(base)
        for name in raw:
            v = look(name, frozenset())
            if v is None:
                out.pop(name, None)
            else:
                out[name] = v
        return out

    def compute(self, el, ps):
        st = Style()
        closed = el.c == "closed"
        st.props, st.scheme = ps.props, ps.scheme
        st.none = ps.none or closed
        st.hidden, st.offscreen, st.size, st.weight = ps.hidden, ps.offscreen, ps.size, ps.weight
        st.color = st.ink = ps.color
        st.bg, st.image, st.opacity, st.position, st.cover = CLEAR, None, 1.0, "static", False
        st.blend, st.veil, st.area, st.gen, st.indent, st.clip = False, False, None, "", ps.indent, False
        st.marked = False
        st.shadow, st.mono, st.fixed = ps.shadow, ps.mono, ps.fixed
        if st.none:
            return st
        best = self.cascade(el, self.index)
        st.props = self.custom(best, ps.props)
        env, props, registered = self.env, st.props, self.sheet.registered

        def value(name):
            """The declared value with var() filled in; None when unset, inherited or invalid."""
            got = best.get(name)
            if got is None:
                return None, None
            v = got[2]
            if "var(" in v:
                v = substitute(v, lambda n: props.get(n, registered.get(n)))
                if v is None or not v.strip():
                    return "unset", got[1]
            v = re.sub(r"env\([^)]*\)", "0px", v.strip()) if "env(" in v else v.strip()
            return (side_of(v, name) if got[1] == "inset" else v), got[1]

        def simple(name, default=None):
            v, _ = value(name)
            if v is None:
                return default
            v = v.lower()
            return default if v in ("unset", "initial", "revert", "revert-layer") or not v else v

        def color_of(name, fallback, inherits):
            v, prop = value(name)
            if v is None:
                return fallback
            low = v.lower()
            if low in ("inherit", "unset", "revert", "revert-layer", "initial"):
                if low == "initial" and name == "color":
                    return parse_color("canvastext", None, st.scheme)
                if low == "inherit" and name == "background-color":
                    return ps.bg
                return fallback
            if prop == "background":
                for tok in split_top(split_top(v)[-1], " "):
                    c = parse_color(tok, st.color, st.scheme)
                    if c is not None:
                        return c
                return CLEAR
            c = parse_color(v, ps.color if name == "color" else st.color, st.scheme)
            return c if c is not None else (fallback if inherits else None)

        cs = simple("color-scheme")
        if cs and cs != "inherit":
            dark, light = "dark" in cs, "light" in cs
            st.scheme = "dark" if dark and (env.scheme == "dark" or not light) else "light"
            if el.tag == "html":
                ps.color = parse_color("canvastext", None, st.scheme)
        self.font(el, st, ps, value)
        st.color = color_of("color", ps.color, True) or ps.color
        fill = value("-webkit-text-fill-color")[0]
        st.ink = st.color
        if fill and fill.lower() not in ("unset", "inherit", "initial", "currentcolor"):
            st.ink = parse_color(fill, st.color, st.scheme) or st.color
        bg = color_of("background-color", CLEAR, False)
        st.bg = CLEAR if bg is None else bg
        if bg is None:
            st.image = "unknown"
        flood = value("box-shadow")[0]                      # Bootstrap tints table cells with a huge inset shadow
        if flood and re.search(r"\binset\b", flood) and re.search(r"\s\d{3,}(px|em|rem)\b", flood):
            for tok in split_top(flood, " "):
                tint = parse_color(tok, st.color, st.scheme)
                if tint is not None:
                    st.bg = over(tint, st.bg)
                    break
        img, prop = value("background-image")
        if img and st.image is None:
            st.image = self.paint(img, st)
        clip = (simple("background-clip", "") or "") + " " + (simple("-webkit-background-clip", "") or "")
        if prop == "background" and re.search(r"(^|\s)text(\s|,|$)", (img or "").lower()):
            clip += " text"
        st.clip = "text" in clip.split() or "text" in clip.replace(",", " ").split()

        st.none = simple("display") == "none"
        vis = simple("visibility")
        if vis and vis != "inherit":
            st.hidden = vis in ("hidden", "collapse")
        op = simple("opacity")
        if op:
            n = number(op)
            st.opacity = clamp01(n) if n is not None else 1.0
        st.position = simple("position", "static")
        st.blend = simple("mix-blend-mode", "normal") != "normal" or "invert" in (simple("filter") or "")
        shadow = simple("text-shadow")
        if shadow:
            st.shadow = shadow not in ("none", "0")
        area = simple("grid-area") or "|".join(filter(None, (simple("grid-row"), simple("grid-column"))))
        st.area = area if area and area != "auto" else None
        st.cover = covering(simple)
        st.offscreen = ps.offscreen or self.tucked_away(simple, st)
        line, edge = simple("underline", "none"), simple("border-under", "none")
        st.marked = (line.split()[0] not in ("none", "inherit") or
                     not re.search(r"(^|\s)(none|hidden|0(px)?)(\s|$)", edge) or st.image is not None or st.bg[3] > 0)
        self.generated(el, st)
        return st

    def font(self, el, st, ps, value):
        env = self.env
        # Browsers shrink bare `monospace` to 13/16, but only while no one has set a real size.
        fam, prop = value("font-family")
        if fam and fam.lower() not in ("inherit", "unset"):
            st.mono = bool(re.search(r"(^|\s)monospace$", fam.lower())) if prop == "font" else fam.lower() == "monospace"
        elif el.tag in MONO and not fam:
            st.mono = True
        base = ps.size
        if st.mono != ps.mono and not ps.fixed:
            st.size = base = ps.size * (13 / 16.0 if st.mono else 16 / 13.0)
        v, prop = value("font-size")
        if v:
            low = v.lower()
            relative = re.match(r"^-?[\d.]+(em|%|ex|ch)$", low)
            if low not in FONT_KEYWORDS and low not in ("smaller", "larger", "inherit", "unset", "initial") and not relative:
                st.fixed = True
            if prop == "font":
                size = None
                for tok in split_top(low.split(",")[0], " "):
                    tok = tok.split("/")[0]
                    size = FONT_KEYWORDS.get(tok) or (calc(tok, base, self.rem, env.width, env.height, base)
                                                      if re.match(r"^[\d.]+[a-z%]|^[a-z-]+\(", tok) else None)
                    if size:
                        break
                st.size = size or base
            elif low in FONT_KEYWORDS:
                st.size = float(FONT_KEYWORDS[low])
            elif low == "smaller":
                st.size = base / 1.2
            elif low == "larger":
                st.size = base * 1.2
            elif low == "initial":
                st.size = 16.0
            elif low not in ("inherit", "unset", "revert", "revert-layer"):
                got = calc(low, base, self.rem, env.width, env.height, base)
                st.size = got if got is not None else base
        v, prop = value("font-weight")
        if v:
            low = v.lower()
            if prop == "font":
                m = re.search(r"(?:^|\s)(bold|bolder|lighter|[1-9]\d\d)(?=\s)", low)
                low = m.group(1) if m else ("400" if low not in ("inherit", "unset") else "inherit")
            if low in ("bold", "normal"):
                st.weight = 700 if low == "bold" else 400
            elif low == "bolder":
                st.weight = 400 if ps.weight < 350 else 700 if ps.weight < 550 else 900
            elif low == "lighter":
                st.weight = 100 if ps.weight < 550 else 400 if ps.weight < 750 else 700
            else:
                try:
                    st.weight = float(low)
                except ValueError:
                    pass

    def paint(self, v, st):
        """None for no image; a list of colours for a pure gradient; 'image' when it can't be known."""
        low = v.lower()
        if "url(" in low or "image-set(" in low or "element(" in low or "paint(" in low or "cross-fade(" in low:
            return None if re.match(r"^url\(\s*[\"']?\s*[\"']?\s*\)$", low) else "image"
        if "gradient(" not in low:
            return None
        stops = []
        for layer in split_top(v):
            m = re.search(r"gradient\((.*)\)", layer, re.S | re.I)
            for part in split_top(m.group(1)) if m else []:
                for tok in split_top(part, " "):
                    c = parse_color(tok, st.color, st.scheme)
                    if c is not None:
                        stops.append(c)
                        break
                else:
                    if re.search(r"#|rgb|hsl|lab|lch|color", part, re.I):
                        return "image"
        return stops or "image"

    def tucked_away(self, simple, st):
        """The visually-hidden pattern in its usual spellings, plus text pushed off the page."""
        def size(v):
            return calc(v, st.size, self.rem, self.env.width, self.env.height) if v else None
        w, h = size(simple("width")), size(simple("height"))
        if w is not None and h is not None and w <= 1.01 and h <= 1.01 and simple("overflow") in ("hidden", "clip"):
            return True
        clip = (simple("clip") or "").replace(" ", "")
        if clip.startswith("rect(") and re.match(r"^rect\((0|1)?(px)?,?(0|1)?(px)?,?(0|1)?(px)?,?(0|1)?(px)?\)$", clip):
            return True
        if re.match(r"^inset\((50|100)%", simple("clip-path") or ""):
            return True
        indent = size(simple("text-indent"))
        if indent is not None:
            st.indent = indent
        if st.indent is not None and st.indent <= -999:
            return True
        if st.position in ("absolute", "fixed"):
            for side in ("left", "top", "right", "bottom"):
                v = size(simple(side))
                if v is not None and v <= -999:
                    return True
        return st.size < 1

    def generated(self, el, st):
        """::before/::after: text they add, and whether one is laid over the whole element."""
        for pe in ("before", "after"):
            best = self.cascade(el, self.pseudo, pe)
            if "content" not in best:
                continue

            def simple(name, default=None):
                got = best.get(name)
                if got is None:
                    return default
                v = substitute(got[2], st.props.get) if "var(" in got[2] else got[2]
                if v is None:
                    return default
                return (side_of(v, name) if got[1] == "inset" else v).strip().lower()
            content = simple("content", "none")
            if content in ("none", "normal") or simple("display") == "none":
                continue
            m = re.findall(r"\"([^\"]*)\"|'([^']*)'", best["content"][2])
            st.gen += "".join(re.sub(r"\\[0-9a-fA-F]{1,6}\s?", "", a or b) for a, b in m)
            if simple("position") in ("absolute", "fixed") and covering(simple):
                paint = (simple("background-color") or "") + (simple("background-image") or "")
                if paint and paint not in ("transparent", "none", "transparentnone") and simple("opacity") != "0":
                    st.veil = True

    # --- what a piece of text sits on ---

    def backdrop(self, el):
        """[(text colour, background colour)] as painted, or (None, reason) when source can't say."""
        pairs, prev, floating = [(el.c.ink, CLEAR)], None, None
        node = el
        if el.c.clip:
            return None, "gradient text"
        while node is not None and node.tag != "#document":
            s = node.c
            solid = all(b[3] > 0.998 for _, b in pairs)
            if not solid:
                if self.overlaid(node, prev):
                    return None, "a layer behind it"
                if s.image in ("image", "unknown"):
                    return None, "an image"
                fills = [s.bg] if s.image is None else [over(c, s.bg) for c in s.image]
                pairs = extremes([(over(t, f), over(b, f)) for t, b in pairs for f in fills])
            if s.blend:
                return None, "a blend mode"
            if s.opacity < 1:
                pairs = [(fade(t, s.opacity), fade(b, s.opacity)) for t, b in pairs]
            if all(b[3] > 0.998 for _, b in pairs):
                if floating is not None and floating is not node and node not in floating.up():
                    return None, "a floating layer"
                return pairs, None
            if s.position in ("fixed", "sticky"):
                return None, "whatever scrolls behind it"
            if s.position == "absolute" and floating is None:
                floating = next((a for a in node.up() if a.c.position != "static"), None)
                if floating is None:
                    return None, "a floating layer"
            prev, node = node, node.parent
        return [(over(t, self.canvas), over(b, self.canvas)) for t, b in pairs], None

    def overlaid(self, node, path_child):
        """Is a picture or tinted layer stretched across this box, behind (or over) the text?"""
        if node.c.veil:
            return True
        for k in node.els():
            if k is path_child or k.c is None or k.c.none or k.c.hidden:
                continue
            stretched = k.c.cover and k.c.position in ("absolute", "fixed")
            stacked = path_child is not None and path_child.c.area and k.c.area == path_child.c.area
            if (stretched or stacked) and self.painted(k):
                return True
        return False

    @staticmethod
    def painted(el):
        for i, d in enumerate(el.walk()):
            if d.tag in MEDIA or (d.c is not None and (d.c.image or d.c.bg[3] > 0)):
                return True
            if i > 12:
                break
        return False


def extremes(pairs, keep=24):
    """Stacked gradients multiply; past a point only the darkest and lightest outcomes matter."""
    pairs = list(dict.fromkeys(pairs))
    if len(pairs) <= keep:
        return pairs
    pairs.sort(key=lambda p: (luminance(p[1]) * p[1][3], p[1][3]))
    return pairs[:keep // 2] + pairs[-(keep // 2):]


def side_of(value, name):
    """One side of an inset/margin-style shorthand: '0 auto' -> top 0, left auto."""
    v = split_top(value, " ")
    if not v:
        return value
    at = {"top": 0, "right": 1, "bottom": 2, "left": 3}[name]
    return v[at] if at < len(v) else v[at - 2] if at - 2 < len(v) and at >= 2 else v[0]


def covering(simple):
    """Does this positioned box stretch over its whole container?"""
    def zero(*sides):
        return all(simple(s) in ZERO for s in sides)
    full = ("100%", "100vw", "100vh", "100dvh", "100lvh", "-webkit-fill-available", "stretch")
    return (zero("top", "bottom") or simple("height") in full) and (zero("left", "right") or simple("width") in full)


def substitute(value, look):
    """Fill in var(--name, fallback). None when a name is missing and there is no fallback."""
    out, i = [], 0
    while True:
        j = value.find("var(", i)
        if j < 0:
            out.append(value[i:])
            return "".join(out)
        depth, k = 0, j + 3
        while k < len(value):
            depth += {"(": 1, ")": -1}.get(value[k], 0)
            k += 1
            if depth == 0:
                break
        name, sep, fallback = value[j + 4:k - 1].partition(",")
        got = look(name.strip())
        if got is None:
            got = substitute(fallback, look) if sep else None
            if got is None:
                return None
        out.append(value[i:j])
        out.append(got)
        i = k


# --- names ------------------------------------------------------------------------------------

def unseen(el):
    return el.get("aria-hidden") == "true" or el.c.none or el.c.hidden


def name_of(page, el, seen=(), by_ref=False):
    """The accessible name, near enough to the spec for 'does it have one?'."""
    if el in seen:
        return ""
    seen = seen + (el,)
    refs = el.get("aria-labelledby")
    if refs and not by_ref:
        got = " ".join(name_of(page, page.ids[r], seen, True) for r in refs.split() if r in page.ids).strip()
        if got:
            return got
    if (el.get("aria-label") or "").strip():
        return el.get("aria-label").strip()
    if el.tag in ("img", "area") or (el.tag == "input" and el.get("type", "").lower() == "image"):
        return (el.get("alt") or el.get("title") or "").strip()
    if el.tag == "input":
        t = el.get("type", "").lower()
        if t in ("submit", "reset", "button"):
            return (el.get("value") or {"submit": "Submit", "reset": "Reset"}.get(t, "") or el.get("title") or "").strip()
        return (el.get("title") or "").strip()
    out = []
    if el.c is not None and el.c.__class__ is Style and re.search(r"[^\W_]", el.c.gen):
        out.append(el.c.gen)
    for k in el.kids:
        if k.__class__ is str:
            out.append(k)
        elif k.tag == "title" and el.tag == "svg":
            out.append(k.text())
        elif by_ref or not unseen(k):
            if k.tag not in ("script", "style", "template", "select", "textarea"):
                out.append(name_of(page, k, seen, by_ref))
    got = re.sub(r"\s+", " ", " ".join(out)).strip()
    return got or (el.get("title") or "").strip()


def label_of(page, el, labels):
    got = name_of(page, el)
    if got:
        return got
    for lab in labels.get(el.get("id"), []) if el.get("id") else []:
        got = name_of(page, lab, by_ref=True)
        if got:
            return got
    for a in el.up():
        if a.tag == "label":
            return name_of(page, a, (el,), True)
    return ""


def show(el):
    """A short, findable description: line 12 <a class="btn">."""
    bits = []
    for k in ("id", "class", "href", "src", "name", "type"):
        v = el.get(k)
        if v and len(bits) < 2:
            v = re.sub(r"\s+", " ", v).strip()
            if k == "src":
                v = "data:..." if v[:5] == "data:" else v.split("?")[0].rsplit("/", 1)[-1]
            bits.append('%s="%s"' % (k, v if len(v) <= 28 else v[:25] + "..."))
    return "line %d <%s>" % (el.line, " ".join([el.tag] + bits))


# --- the checks -------------------------------------------------------------------------------

class Report(object):
    def __init__(self):
        self.items = []

    def add(self, status, rule, message, els=(), wcag=None):
        els = list(els)
        eg = "; ".join(show(e) for e in els[:2])
        self.items.append({"status": status, "rule": rule, "wcag": wcag, "count": len(els),
                           "message": message + (" — e.g. " + eg if eg else ""),
                           "where": [{"line": e.line, "element": show(e).split(" ", 2)[2]} for e in els[:20]]})


def plural(n, one, many=None):
    return "%d %s" % (n, one if n == 1 else (many or one + "s"))


FOCUSABLE = frozenset(["button", "select", "textarea", "iframe", "summary"])


def focusable(el):
    if "disabled" in el.attrs or el.c.none or el.c.hidden:
        return False
    ti = el.get("tabindex")
    if ti is not None and re.match(r"^\s*-\d", ti):
        return False
    return el.tag in FOCUSABLE or ti is not None or (el.tag in ("a", "area") and "href" in el.attrs) \
        or (el.tag == "input" and el.get("type", "").lower() != "hidden")


class Found(object):
    """What each rule looked at and objected to, added up over every width the page was checked at -
    a menu button that only exists on phones still needs a name."""

    def __init__(self):
        self.sets = {}

    def put(self, **groups):
        for key, els in groups.items():
            self.sets.setdefault(key, set()).update(els)

    def __getattr__(self, key):
        return sorted(self.sets.get(key, ()), key=lambda e: e.n)


def heading_level(e):
    if e.get("role") == "heading":
        n = re.match(r"\s*(\d)", e.get("aria-level") or "2")
        return int(n.group(1)) if n else 2
    return int(e.tag[1])


def is_field(e):
    t = e.get("type", "text").lower()
    return e.get("role") not in ("presentation", "none") and (
        e.tag in ("select", "textarea") or
        (e.tag == "input" and t not in ("hidden", "submit", "reset", "button", "image")))


def is_action(e):
    return e.tag == "button" or (e.tag == "a" and "href" in e.attrs) \
        or e.get("role") in ("button", "link", "menuitem", "tab", "switch") \
        or (e.tag == "input" and e.get("type", "").lower() in ("submit", "reset", "button"))


def spoken_text(el):
    """The words someone sees on a control."""
    out = []
    for d in el.walk():
        if d is el or not (d.c is None or unseen(d) or d.c.offscreen or any(unseen(a) for a in d.up() if a is not el and a.n > el.n)):
            if d.tag not in ("script", "style", "svg", "title"):
                out.extend(k for k in d.kids if k.__class__ is str)
    return " ".join(out)


def said(label, words):
    """Does the spoken label contain the visible words? (WCAG 2.5.3: voice control needs them to match.)"""
    def plain(t):
        return " ".join(re.findall(r"\w+", t.lower()))
    return plain(words) in plain(label)


def blends_in(link):
    """A link in running text that differs from it by colour alone, and not by much."""
    host = link.parent
    if link.c.marked or link.c.offscreen or link.els() or any(a.tag == "nav" for a in link.up()):
        return False
    around = len(re.sub(r"[\W_]+", "", "".join(k for k in host.kids if k.__class__ is str)))
    linked = sum(len(re.sub(r"[\W_]+", "", k.text())) for k in host.els() if k.tag == "a")
    if around < 12 or around <= linked or link.c.weight >= host.c.weight + 200 or host.c.marked:
        return False                            # a row of links, not a sentence with a link in it
    return link.c.ink[3] > 0.99 and host.c.ink[3] > 0.99 and contrast(link.c.ink, host.c.ink) < 3.0


def survey(page, found, scripted):
    """Look the styled page over once. Needs a View to have been built first."""
    def muffled(e):
        return any(a.get("aria-hidden") == "true" for a in [e] + list(e.up()))
    live = [e for e in page.els if e.c is not None and not e.c.none]
    seen = [e for e in live if not e.c.hidden and not muffled(e)]
    labels = {}
    for e in page.els:
        if e.tag == "label" and e.get("for"):
            labels.setdefault(e.get("for"), []).append(e)

    imgs = [e for e in seen if (e.tag == "img" or (e.tag == "input" and e.get("type", "").lower() == "image") or
                                (e.tag == "area" and "href" in e.attrs)) and e.get("role") not in ("presentation", "none")]
    found.put(img=imgs, img_bad=[e for e in imgs if "alt" not in e.attrs and not name_of(page, e)])

    fields = [e for e in seen if is_field(e)]
    nameless = [e for e in fields if not label_of(page, e, labels)]
    found.put(field=fields, field_hint=[e for e in nameless if (e.get("placeholder") or "").strip()],
              field_bad=[e for e in nameless if not (e.get("placeholder") or "").strip()])

    acts = [e for e in seen if is_action(e)]
    mute = [e for e in acts if not name_of(page, e)]
    empty = [e for e in mute if scripted and not e.els() and not e.text().strip()]      # a script may fill these in
    found.put(act=acts, act_empty=empty, act_bad=[e for e in mute if e not in empty])

    found.put(act_other=[e for e in acts if (e.get("aria-label") or "").strip() and
                         not said(e.get("aria-label"), spoken_text(e))],
              link_plain=[e for e in seen if e.tag == "a" and "href" in e.attrs and blends_in(e)])

    heads = [e for e in seen if re.match(r"^h[1-6]$", e.tag) or e.get("role") == "heading"]
    levels = [heading_level(e) for e in heads]
    found.put(head=heads, head_top=[e for e, n in zip(heads, levels) if n == 1],
              head_skip=[e for a, b, e in zip(levels, levels[1:], heads[1:]) if b > a + 1],
              head_empty=[e for e in heads if not name_of(page, e) and not scripted])

    mains = [e for e in live if e.tag == "main" or e.get("role") == "main"]
    if len(mains) > len(found.main):
        found.sets["main"] = set(mains)

    frames = [e for e in seen if e.tag == "iframe" and not e.c.offscreen]
    found.put(link=[e for e in seen if e.tag == "a" and "href" in e.attrs], frame=frames,
              frame_bad=[e for e in frames if not (e.get("title") or e.get("aria-label") or "").strip()],
              loud=[e for e in seen if e.tag in ("audio", "video") and "autoplay" in e.attrs and "muted" not in e.attrs],
              film=[e for e in seen if e.tag == "video" and "muted" not in e.attrs and "autoplay" not in e.attrs and
                    not any(k.tag == "track" and k.get("kind", "subtitles") in ("captions", "subtitles") for k in e.els())],
              tabbed=[e for e in seen if re.match(r"^\s*\+?[1-9]", e.get("tabindex") or "")],
              trapped=[e for e in live if focusable(e) and muffled(e)],
              canvas=[e for e in seen if e.tag == "canvas" and not name_of(page, e)])
    for t in seen:
        if t.tag == "table" and t.get("role") not in ("presentation", "none"):
            cells = [d for d in t.walk() if d.tag in ("td", "th")]
            if len(cells) >= 4 and not any(d.tag == "th" or d.get("role") in ("columnheader", "rowheader") for d in cells):
                found.put(table_bad=[t])


def report_document(page, rep):
    """The facts that don't depend on styling: language and zoom."""
    def fine(rule, wcag, message):
        rep.add("pass", rule, message, wcag=wcag)
    lang = (page.html.get("lang") or page.html.get("xml:lang") or "").strip()
    if not lang:
        rep.add("fail", "html-lang", "no <html lang> — screen readers have to guess the pronunciation (WCAG 3.1.1)", wcag="3.1.1")
    elif not re.match(r"^[a-zA-Z]{2,3}(-[a-zA-Z0-9]{1,8})*$", lang):
        rep.add("warn", "html-lang", '<html lang="%s"> is not a language tag (use "en", "en-US", "fr"...)' % lang, wcag="3.1.1")
    else:
        fine("html-lang", "3.1.1", "html lang set (%s)" % lang)
    vp = next((e for e in page.els if e.tag == "meta" and e.get("name", "").lower() == "viewport"), None)
    if vp is not None:
        opts = dict((k.strip().lower(), v.strip().lower()) for k, _, v in
                    (p.partition("=") for p in re.split(r"[,;]", vp.get("content", ""))))
        most = number(opts["maximum-scale"]) if opts.get("maximum-scale") else None
        if opts.get("user-scalable") in ("no", "0") or (most is not None and 0 <= most < 2):
            rep.add("fail", "zoom", "the viewport tag blocks zoom, so people who need larger text can't enlarge the page — "
                    "drop user-scalable=no / maximum-scale (WCAG 1.4.4)", wcag="1.4.4")
        else:
            fine("zoom", "1.4.4", "pinch-zoom isn't blocked")


def report_structure(page, sheet, found, rep, script_text):
    """script_text() is every script this page runs that we can read; only fetched if something hinges on it."""
    def bad(els, status, rule, wcag, one, many, rest):
        if els:
            rep.add(status, rule, plural(len(els), one, many) + " " + rest, els, wcag)
        return bool(els)

    def fine(rule, wcag, message):
        rep.add("pass", rule, message, wcag=wcag)

    # words for what isn't text
    if not bad(found.img_bad, "fail", "img-alt", "1.1.1", "image has", "images have",
               'no alt text (alt="" for pure decoration; WCAG 1.1.1)') and found.img:
        fine("img-alt", "1.1.1", "every image has an alt attribute (%d)" % len(found.img))
    a = bad(found.field_bad, "fail", "label", "4.1.2", "form field has", "form fields have",
            "no label (add <label for=...> or aria-label; WCAG 4.1.2)")
    b = bad([e for e in found.field_hint if e not in found.field_bad], "warn", "label", "3.3.2",
            "form field has", "form fields have", "only a placeholder for a label, which vanishes on typing (WCAG 3.3.2)")
    if found.field and not a and not b:
        fine("label", "4.1.2", "every form field has a label (%d)" % len(found.field))
    a = bad(found.act_bad, "fail", "name", "4.1.2", "button or link has", "buttons or links have",
            "no name — an icon alone says nothing to a screen reader (add aria-label; WCAG 4.1.2)")
    b = bad([e for e in found.act_empty if e not in found.act_bad], "warn", "name", "4.1.2",
            "button or link is", "buttons or links are",
            "empty in the HTML — if a script fills that in, check it adds words or an aria-label")
    if found.act and not a and not b:
        fine("name", "4.1.2", "every button and link has a name (%d)" % len(found.act))
    bad(found.act_other, "warn", "name-mismatch", "2.5.3", "control has", "controls have",
        "an aria-label that leaves out the words on screen, so asking for it by name fails (WCAG 2.5.3)")
    if not bad(found.frame_bad, "fail", "frame-title", "4.1.2", "iframe has", "iframes have",
               "no title saying what it holds (WCAG 4.1.2)") and found.frame:
        fine("frame-title", "4.1.2", "every iframe has a title (%d)" % len(found.frame))

    # links that go nowhere
    stubs, broken, anchors = [], [], 0
    names = set(page.ids) | set(e.get("name") for e in page.els if e.tag == "a" and e.get("name"))
    for e in found.link:
        href = e.get("href").strip()
        if href in ("", "#") or re.match(r"^javascript:\s*(void\b.*|;)?\s*;?\s*$", href, re.I):
            stubs.append(e)
        elif href[0] == "#" and href[1:2] not in ("/", "!", ":"):       # not a script router's #/path
            anchors += 1
            want = urllib.parse.unquote(href[1:].split(":~:")[0])
            if want and want.lower() != "top" and want not in names:
                broken.append(e)
    code = script_text() if broken else ""
    if broken and re.search(r"hashchange|location\.hash", code):
        rep.add("info", "anchor", "%s no matching id in the HTML, but a script here reads the address hash — check %s by hand"
                % (plural(len(broken), "in-page link has", "in-page links have"), "it" if len(broken) == 1 else "them"), broken, "2.4.4")
        broken, anchors = [], 0
    broken = [e for e in broken if urllib.parse.unquote(e.get("href").strip()[1:].split(":~:")[0]) not in code]
    a = bad(broken, "fail", "anchor", "2.4.4", "link points", "links point", "to a #section that isn't on the page")
    b = bad(stubs, "warn", "stub-link", "2.4.4", "link goes", "links go",
            'nowhere (href="#") — finish the link, or use a <button> if a script handles the click')
    if anchors and not a and not b:
        fine("anchor", "2.4.4", "every in-page link has a target (%d)" % anchors)

    bad(found.link_plain, "warn", "link-color", "1.4.1", "link in running text is", "links in running text are",
        "marked by colour alone, and close to the colour around it — underline it (WCAG 1.4.1)")

    # headings and landmarks
    a = bad(found.head_skip, "warn", "heading-order", "1.3.1", "heading skips", "headings skip",
            "a level, so the outline has gaps")
    b = len(found.head_top) > 1
    if b:
        rep.add("warn", "heading-one", "%d <h1> headings — give the page one main heading" % len(found.head_top),
                found.head_top, "1.3.1")
    c = bad(found.head_empty, "warn", "heading-empty", "1.3.1", "heading is", "headings are", "empty")
    if found.head and not (a or b or c):
        fine("heading-order", "1.3.1", "headings run in order (%d)" % len(found.head))
    if len(found.main) == 1:
        fine("main", "1.3.1", "<main> marks where the content starts")
    elif found.main:
        rep.add("warn", "main", "%d <main> landmarks visible at once — there should be one" % len(found.main), found.main, "1.3.1")
    else:
        rep.add("warn", "main", "no <main> landmark, so screen reader users can't jump past the header", wcag="1.3.1")

    # sound, video, tables, keyboard, ARIA
    bad(found.loud, "warn", "autoplay", "1.4.2", "player starts", "players start",
        "with sound on its own (add muted, or wait for a press; WCAG 1.4.2)")
    bad(found.film, "warn", "captions", "1.2.2", "video has", "videos have",
        "no captions track — needed if anyone speaks in it (WCAG 1.2.2)")
    bad(found.table_bad, "warn", "table-headers", "1.3.1", "table has", "tables have", "no <th> header cells")
    bad(found.tabbed, "warn", "tabindex", "2.4.3", "element has", "elements have",
        "a positive tabindex, which scrambles the Tab order")
    bad(found.trapped, "fail", "hidden-focus", "4.1.2", "control is", "controls are",
        "reachable by keyboard but hidden from screen readers by aria-hidden (WCAG 4.1.2)")
    lost, dupes = [], []
    for e in page.els:
        refs = [r for k in ("aria-labelledby", "aria-describedby") for r in (e.get(k) or "").split()]
        if any(r not in page.ids for r in refs):
            lost.append(e)
        if any(r in page.dup_ids for r in refs) or (e.tag == "label" and e.get("for") in page.dup_ids):
            dupes.append(e)
    if lost:
        code = script_text()
        lost = [e for e in lost if not any(r in code for k in ("aria-labelledby", "aria-describedby")
                                           for r in (e.get(k) or "").split() if r not in page.ids)]
    bad(lost, "warn", "aria-ref", "4.1.2", "element points", "elements point",
        "its aria-labelledby/-describedby at an id that isn't on the page")
    bad(dupes, "warn", "duplicate-id", "4.1.2", "element points", "elements point",
        "to an id used more than once, so its label may land on the wrong thing")
    if sheet.kills_outline and not sheet.styles_focus:
        rep.add("warn", "focus", "the CSS removes the focus outline (%s) and nothing replaces it, so keyboard users lose "
                "their place — add a :focus-visible style (WCAG 2.4.7)" % sheet.kills_outline[:60], wcag="2.4.7")
    if sheet.animated and not sheet.reduced:
        rep.add("warn", "motion", "looping animation with no prefers-reduced-motion rule (WCAG 2.2.2)", wcag="2.2.2")
    elif sheet.animated:
        fine("motion", "2.2.2", "looping animation respects prefers-reduced-motion")
    bad(found.canvas, "info", "canvas", "1.1.1", "canvas has", "canvases have",
        'no text alternative — add role="img" and an aria-label saying what it shows')


def text_runs(page):
    """Every element that directly holds visible words, with the words."""
    for e in page.els:
        s = e.c
        if s is None or s.none or s.hidden or s.offscreen:
            continue
        if e.tag in ("option", "optgroup", "script", "style", "title", "textarea", "select", "canvas", "svg", "math", "iframe"):
            continue
        words = "".join(k for k in e.kids if k.__class__ is str)
        if e.tag == "input" and e.get("type", "").lower() in ("submit", "reset", "button"):
            words = e.get("value") or {"submit": "Submit", "reset": "Reset"}.get(e.get("type").lower(), "")
        words = re.sub(r"\s+", " ", words).strip()
        if sum(ch.isalnum() for ch in words) < 2:           # icons, bullets, single letters
            continue
        chain = [e] + list(e.up())
        if any(a.tag in ("svg", "canvas", "math", "select", "object", "video", "audio", "iframe") for a in chain[1:]):
            continue
        if any("disabled" in a.attrs or a.get("aria-disabled") == "true" for a in chain):   # WCAG exempts these
            continue
        if any(a.c.opacity == 0 for a in chain):            # faded out until a script brings it in
            continue
        yield e, words


def measure_contrast(view, bad, unsure, good):
    """Sort one view's text into failing colour pairs, can't-tell, and fine."""
    for e, words in text_runs(view.page):
        pairs, why = view.backdrop(e)
        if pairs is None:
            unsure.setdefault(e, why)
            continue
        large = e.c.size >= 23.99 or (e.c.size >= 18.65 and e.c.weight >= 700)
        need = 3.0 if large else 4.5
        ratios = [contrast(t, b) for t, b in pairs]
        worst = min(range(len(pairs)), key=lambda i: ratios[i])
        if len(pairs) > 1:
            # A gradient. Failing on every stop is a failure; failing on some depends on where the text
            # lands, and so does a text colour whose brightness falls between the stops.
            shades = [luminance(b) for _, b in pairs]
            if (ratios[worst] < need <= max(ratios)) or \
                    (ratios[worst] >= need and min(shades) < luminance(pairs[0][0]) < max(shades)):
                unsure.setdefault(e, "a gradient")
                continue
        if ratios[worst] >= need - 0.005:
            good.add(e)
        elif e.c.shadow:
            unsure.setdefault(e, "a text shadow")
        else:
            key = (hexed(pairs[worst][0]), hexed(pairs[worst][1]), need)
            hit = bad.setdefault(key, {"ratio": ratios[worst], "els": set(), "envs": set()})
            hit["els"].add(e)
            hit["envs"].add(view.env.name)


def report_contrast(envs, rep, missing, bad, unsure, good):
    if missing:
        rep.add("info", "contrast", "contrast not measured: %s not available here (%s) — pass --css, or check the built page"
                % (plural(len(missing), "stylesheet is", "stylesheets are"), ", ".join(missing[:3])), wcag="1.4.3")
        return
    failing = set(e for hit in bad.values() for e in hit["els"])
    unsure = {e: why for e, why in unsure.items() if e not in failing}
    ranked = sorted(bad.items(), key=lambda kv: kv[1]["ratio"])
    every = set(env.name for env in envs)
    for (fg, bg, need), hit in ranked[:6]:
        only = "" if len(hit["envs"]) == len(every) or len(hit["envs"] & {"desktop", "phone"}) == 2 \
            else " (%s only)" % " and ".join(sorted(hit["envs"]))
        shown = math.floor(hit["ratio"] * 100) / 100.0
        rep.add("fail", "contrast", "contrast %.2f:1, needs %g:1 — %s on %s, %s%s"
                % (shown, need, fg, bg, plural(len(hit["els"]), "place"), only),
                sorted(hit["els"], key=lambda e: e.n), "1.4.3")
    if len(ranked) > 6:
        rep.add("info", "contrast", "...and %d more colour pairs below the contrast minimum" % (len(ranked) - 6),
                sorted((e for _, hit in ranked[6:] for e in hit["els"]), key=lambda e: e.n), "1.4.3")
    if not bad and good:
        rep.add("pass", "contrast", "text contrast meets WCAG AA (%s measured)" % plural(len(good), "text element"), wcag="1.4.3")
    if unsure:
        why = {}
        for e, w in unsure.items():
            why.setdefault(w, []).append(e)
        top = sorted(why, key=lambda w: -len(why[w]))
        rep.add("info", "contrast", "contrast can't be worked out from source for %s (over %s) — check by eye"
                % (plural(len(unsure), "text element"), ", ".join(top[:3])), sorted(unsure, key=lambda e: e.n), "1.4.3")
    elif not bad and not good:
        rep.add("info", "contrast", "no text to measure contrast on", wcag="1.4.3")


def script_built(page):
    """An app shell: next to no words in the HTML, and scripts that will supply them."""
    if page.body is None:
        return False
    words = 0
    for e in page.body.walk():
        if e.tag not in ("script", "style", "template", "noscript", "title") \
                and not any(a.tag in ("script", "style", "template", "noscript") for a in e.up()):
            words += len(e.text().split())
    apps = [e for e in page.els if e.tag == "script" and "json" not in (e.get("type") or "")]
    return words < 8 and bool(apps)


def stylesheet(page, loader, extra=()):
    """The page's CSS in the order a browser applies it, and the names of any files that aren't here."""
    sheet, missing = Sheet(), []
    sheet.add(UA_CSS, ua=True)

    def pull(href, base, conds, layer, depth=0):
        got = loader(href, base)
        if got is None:
            missing.append(re.sub(r"\?.*$", "", href)[-60:])
        elif depth < 5:
            sheet.add(got[0], conds, got[1], lambda h, b, c, lay: pull(h, b, c, lay, depth + 1), layer)
    for e in page.els:
        if e.tag not in ("style", "link") or any(a.tag in ("noscript", "template") for a in e.up()):
            continue
        media, href = (e.get("media") or "").strip(), e.get("href")
        if e.tag == "style":
            sheet.add(e.text(), (media,) if media else (), "", pull)
            continue
        rel, swap = e.get("rel", "").lower().split(), "onload" in e.attrs
        if not href or "disabled" in e.attrs or "alternate" in rel or font_only(href):
            continue
        if "stylesheet" in rel and (media.lower() != "print" or swap):          # print + onload = the load-later trick
            pull(href, "", () if not media or swap else (media,), None)
        elif "preload" in rel and e.get("as") == "style" and swap:
            pull(href, "", (), None)
    for css in extra:
        sheet.add(css)
    return sheet, [] if extra else sorted(set(missing), key=missing.index)


def script_reader(page, loader):
    """A function returning the text of the page's scripts: inline ones, and its own files where readable."""
    memo = []

    def read():
        if not memo:
            out = []
            for e in page.els:
                if e.tag == "script" and "json" not in (e.get("type") or ""):
                    src = (e.get("src") or "").strip()
                    if src and not re.match(r"^(https?:)?//", src):
                        got = loader(src, "")
                        out.append(got[0][:1500000] if got else "")
                    out.append(e.text())
            memo.append("\n".join(out))
        return memo[0]
    return read


def environments(page, sheet):
    fitted = any(e.tag == "meta" and e.get("name", "").lower() == "viewport" and "width" in e.get("content", "")
                 for e in page.els)
    # Without a viewport tag phones lay the page out 980px wide and shrink it.
    envs = [Env("desktop", 1280, 800), Env("phone", 390 if fitted else 980, 844 if fitted else 2121, touch=True)]
    return envs + [Env("dark mode", 1280, 800, "dark")] if sheet.dark else envs


def check(source, loader, extra=()):
    page, rep = Page(source), Report()
    if script_built(page):
        rep.add("info", "shell", "this page is built by script — the HTML holds almost no text, so accessibility isn't "
                "scored. Feed it the rendered HTML (--html), or run axe in a browser")
        facts = Report()
        report_document(page, facts)
        for item in facts.items:                # still worth saying, but one fact shouldn't grade the page
            if item["status"] != "pass":
                item["status"] = "info"
                rep.items.append(item)
        return rep
    sheet, missing = stylesheet(page, loader, extra)
    envs, found, bad, unsure, good = environments(page, sheet), Found(), {}, {}, set()
    runs = [e for e in page.els if e.tag == "script" and "json" not in (e.get("type") or "")]
    for env in envs:
        view = View(page, sheet, env)
        survey(page, found, bool(runs))
        if not missing:
            measure_contrast(view, bad, unsure, good)
    report_document(page, rep)
    report_structure(page, sheet, found, rep, script_reader(page, loader))
    report_contrast(envs, rep, missing, bad, unsure, good)
    return rep


FONT_HOSTS = ("fonts.googleapis.com", "fonts.bunny.net", "use.typekit.net", "p.typekit.net", "rsms.me",
              "fonts.cdnfonts.com", "api.fontshare.com", "use.fontawesome.com")


def font_only(href):
    host = urllib.parse.urlsplit(href if "//" in href else "").netloc.lower()
    return host in FONT_HOSTS or bool(re.search(r"font-?awesome|material-icons|bootstrap-icons", href, re.I))


# --- finding the stylesheets ------------------------------------------------------------------

def disk_loader(folder, root):
    """Read stylesheets from the site's own folder. Anything outside it wouldn't be deployed, so isn't read."""
    inside = [os.path.realpath(d) + os.sep for d in (root, folder)]

    def load(href, base):
        if re.match(r"^(https?:)?//", href, re.I):
            return None
        if href[:5].lower() == "data:":
            head, _, body = href.partition(",")
            return (urllib.parse.unquote(body), base) if "base64" not in head else None
        path = urllib.parse.unquote(href.split("?")[0].split("#")[0])
        tries = [os.path.join(r, path.lstrip("/")) for r in (root, os.path.join(root, "public"), os.path.join(root, "dist"), folder)] \
            if path[:1] == "/" else [os.path.join(base or folder, path)]
        for p in tries:
            if os.path.isfile(p) and os.path.realpath(p).startswith(tuple(inside)):
                with open(p, encoding="utf-8", errors="replace") as fh:
                    return fh.read(), os.path.dirname(p)
        return None
    return load


def private_host(host, resolve=True):
    """Loopback, link-local and other addresses that only mean something on this machine's own network -
    written out, spelled oddly (2130706433), or hidden behind an ordinary-looking name."""
    host = (host or "").strip("[]").rstrip(".").lower()
    if not host or host == "localhost" or "." not in host and ":" not in host \
            or host.endswith((".localhost", ".local", ".internal", ".lan", ".home.arpa")):
        return True
    try:
        return not ipaddress.ip_address(host).is_global
    except ValueError:
        if re.match(r"^[\d.]+$|^0x", host):
            return True
    if not resolve:
        return False
    try:
        found = {info[4][0].split("%")[0] for info in socket.getaddrinfo(host, None)}
    except (OSError, UnicodeError):
        return False                            # no DNS here (a proxy resolves names); curl will sort it out
    return any(not ipaddress.ip_address(a).is_global for a in found)


def curl_loader(base_url, timeout, limit=20):
    """Read stylesheets over http(s), like a browser would - but a public page can't send us to a private
    address, directly or by redirect, so each hop is checked before it is followed."""
    count, home = [0], urllib.parse.urlsplit(base_url).hostname

    def allowed(url):
        host = urllib.parse.urlsplit(url).hostname
        return bool(re.match(r"^https?://", url, re.I)) and (host == home or not private_host(host))

    def load(href, base):
        url = urllib.parse.urljoin(base or base_url, href)
        if count[0] >= limit:
            return None
        count[0] += 1
        for _ in range(5):
            if not allowed(url):
                return None
            try:
                got = subprocess.run(["curl", "-sS", "--proto", "=http,https", "--max-time", str(timeout),
                                      "--max-filesize", "4000000", "-A", "Mozilla/5.0 (compatible; portka-app-evaluator/1.0)",
                                      "-w", "%{stderr}\n%{http_code} %{redirect_url}", url],
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout + 5)
            except (OSError, subprocess.SubprocessError):
                return None
            code, _, onward = got.stderr.decode("utf-8", "replace").strip().rpartition("\n")[2].partition(" ")
            if code in ("301", "302", "303", "307", "308") and onward:
                url = onward
                continue
            text = got.stdout.decode("utf-8", "replace")
            fine = got.returncode == 0 and (code == "200" or not code.isdigit())
            return (text, url) if fine and text.strip() and text.lstrip()[:1] != "<" else None
        return None
    return load


def check_in_time(source, loader, extra, seconds=60):
    """check(), but an enormous page gets an honest "didn't finish" instead of hanging the evaluator."""
    def stop(*_):
        raise TimeoutError
    if hasattr(signal, "SIGALRM"):
        signal.signal(signal.SIGALRM, stop)
        signal.alarm(seconds)
    try:
        return check(source, loader, extra)
    except (TimeoutError, RecursionError):
        rep = Report()
        rep.add("info", "too-big", "this page was too large to check in %d seconds, so accessibility isn't scored" % seconds)
        return rep
    finally:
        if hasattr(signal, "SIGALRM"):
            signal.alarm(0)


def main(argv):
    if "-h" in argv or "--help" in argv:
        with open(os.path.abspath(__file__), encoding="utf-8") as fh:
            next(fh)
            for ln in fh:
                if ln[:1] != "#":
                    break
                print(ln[2:].rstrip() if ln[1:2] == " " else ln[1:].rstrip())
        return 0
    ap = argparse.ArgumentParser(add_help=False, prog="a11y-check.py")
    ap.add_argument("page")
    ap.add_argument("--root")
    ap.add_argument("--css", action="append", default=[])
    ap.add_argument("--base")
    ap.add_argument("--fetch", action="store_true")
    ap.add_argument("--timeout", type=int, default=10)
    ap.add_argument("--tsv", action="store_true")
    ap.add_argument("--json", action="store_true")
    opt = ap.parse_args(argv)
    if opt.page == "-":
        source, folder = sys.stdin.buffer.read().decode("utf-8", "replace"), None
    elif os.path.isfile(opt.page):
        with open(opt.page, encoding="utf-8", errors="replace") as fh:
            source = fh.read()
        folder = os.path.dirname(os.path.abspath(opt.page))
    else:
        sys.stderr.write("a11y-check: no such file: %s\n" % opt.page)
        return 2
    extra = []
    for p in opt.css:
        try:
            with open(p, encoding="utf-8", errors="replace") as fh:
                extra.append(fh.read())
        except OSError as err:
            sys.stderr.write("a11y-check: can't read --css %s (%s)\n" % (p, err.strerror))
            return 2
    if opt.base and opt.fetch:
        loader = curl_loader(opt.base, opt.timeout)
    elif folder or opt.root:
        loader = disk_loader(folder or os.path.abspath(opt.root), os.path.abspath(opt.root or folder))
    else:
        def loader(href, base):
            return None
    rep = check_in_time(source, loader, extra)
    if opt.json:
        lines = [json.dumps({"findings": rep.items}, indent=2)]
    else:
        lines = [("%s\t%s" if opt.tsv else "%-5s %s") %
                 (item["status"] if opt.tsv else item["status"].upper(), re.sub(r"\s+", " ", item["message"]))
                 for item in rep.items]
    sys.stdout.buffer.write(("\n".join(lines) + "\n").encode("utf-8", "replace"))      # any locale, even LC_ALL=C
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

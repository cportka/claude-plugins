#!/usr/bin/env python3
"""Tests for the evaluator's Accessibility dimension (#122): a11y-check.py and how evaluate-site.sh uses it.

  python3 tests/a11y/test_a11y.py          # ordinary unittest output
  python3 tests/a11y/test_a11y.py --tsv    # "pass<TAB>name" lines, which tests/run-tests.sh tallies

Standard library only, no network, no browser. cascade.chromium.json holds what a real Chromium computed
for cascade.html (record.mjs refreshes it), so the CSS engine is checked against a browser's answers.
"""
import importlib.util
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPTS = os.path.join(HERE, "..", "..", "plugins", "app-website-evaluator", "skills", "app-evaluation", "scripts")
CHECK, EVALUATE = os.path.join(SCRIPTS, "a11y-check.py"), os.path.join(SCRIPTS, "evaluate-site.sh")
sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location("a11y_check", CHECK)
a11y = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(a11y)

HEAD = '<!doctype html><html lang="en"><head><meta name="viewport" content="width=device-width"><title>t</title>'
WORDS = "Some ordinary words to read"


def no_files(href, base):
    return None


def findings(body, css="", head="", loader=no_files, extra=()):
    page = "%s<style>%s</style>%s</head><body><main><h1>A title with enough words that this counts as a page</h1>%s</main></body></html>" % (
        HEAD, css, head, body)
    return a11y.check(page, loader, extra).items


def of(items, rule, status=None):
    return [i for i in items if i["rule"] == rule and (status is None or i["status"] == status)]


class Cascade(unittest.TestCase):
    """The CSS engine against a browser's own answers."""

    @classmethod
    def setUpClass(cls):
        with open(os.path.join(HERE, "cascade.html"), encoding="utf-8") as fh:
            cls.page = a11y.Page(fh.read())
        with open(os.path.join(HERE, "cascade.chromium.json"), encoding="utf-8") as fh:
            cls.recorded = json.load(fh)
        cls.sheet, _ = a11y.stylesheet(cls.page, no_files)

    def compare(self, view):
        envs = {"desktop": a11y.Env("desktop", 1280, 800), "phone": a11y.environments(self.page, self.sheet)[1],
                "dark": a11y.Env("dark mode", 1280, 800, "dark")}
        a11y.View(self.page, self.sheet, envs[view])
        want = list(self.recorded["views"]["desktop"])
        if view != "desktop":
            for i, row in self.recorded["views"][view].items():
                want[int(i)] = row
        body = self.page.body
        mine = [e for e in self.page.els if e.tag not in ("script", "option") and
                (e in (self.page.html, body) or body in e.up())]
        self.assertEqual([e.tag for e in mine], [r.split()[0] for r in want], "the trees differ")
        wrong = []
        for e, row in zip(mine, want):
            _, color, bg, size, weight, shown, opacity = row.split()
            s = e.c
            if s.none == (shown == "1"):
                wrong.append("%s shown=%s" % (a11y.show(e), shown))
            if s.none:
                continue
            for name, got, rec in (("color", s.color, color), ("background", s.bg, bg)):
                a = [int(round(v * 255)) for v in got]
                b = [int(rec[i:i + 2], 16) for i in (0, 2, 4, 6)]
                if abs(a[3] - b[3]) > 2 or (b[3] > 1 and max(abs(x - y) for x, y in zip(a[:3], b[:3])) > 2):
                    wrong.append("%s %s %s, browser says %s" % (a11y.show(e), name, a, b))
            if abs(s.size - float(size)) > 0.06 or abs(s.weight - float(weight)) > 0.5 or abs(s.opacity - float(opacity)) > 0.006:
                wrong.append("%s size/weight/opacity %.2f/%g/%g, browser says %s/%s/%s" % (
                    a11y.show(e), s.size, s.weight, s.opacity, size, weight, opacity))
        self.assertEqual(wrong, [])

    def test_matches_chromium_on_a_desktop(self):
        self.compare("desktop")

    def test_matches_chromium_on_a_phone(self):
        self.compare("phone")

    def test_matches_chromium_in_dark_mode(self):
        self.compare("dark")


class Contrast(unittest.TestCase):
    def verdict(self, body, css, **kw):
        items = of(findings(body, css, **kw), "contrast")
        return [i["status"] for i in items], " | ".join(i["message"] for i in items)

    def fails(self, body, css, pattern, **kw):
        status, text = self.verdict(body, css, **kw)
        self.assertIn("fail", status, text)
        self.assertRegex(text, pattern)

    def passes(self, body, css, **kw):
        status, text = self.verdict(body, css, **kw)
        self.assertEqual(status, ["pass"], text)

    def unsure(self, body, css, why):
        status, text = self.verdict(body, css)
        self.assertNotIn("fail", status, text)
        self.assertIn("info", status, text)
        self.assertRegex(text, r"can't be worked out from source for 1 text element \(over [^)]*" + why)

    def test_reference_ratios(self):
        for fg, bg, want in (("000000", "ffffff", 21.0), ("777777", "ffffff", 4.48), ("767676", "ffffff", 4.54), ("ff0000", "ffffff", 4.0)):
            self.assertAlmostEqual(a11y.contrast(a11y.hex_color(fg), a11y.hex_color(bg)), want, delta=0.01)

    def test_grey_on_white_either_side_of_the_line(self):
        self.fails("<p>%s</p>" % WORDS, "p{color:#777}", r"contrast 4\.47:1, needs 4\.5:1 — #777777 on #ffffff, 1 place")
        self.passes("<p>%s</p>" % WORDS, "p{color:#767676}")

    def test_large_text_needs_only_three_to_one(self):
        self.passes("<p>%s</p>" % WORDS, "p{color:#777;font-size:24px}")
        self.passes("<p>%s</p>" % WORDS, "p{color:#777;font-size:19px;font-weight:700}")
        self.fails("<p>%s</p>" % WORDS, "p{color:#777;font-size:19px}", "needs 4.5:1")
        self.fails("<p>%s</p>" % WORDS, "p{color:#777;font-size:22px}", "needs 4.5:1")
        self.fails("<p>%s</p>" % WORDS, "p{color:#999;font-size:24px}", r"contrast 2\.84:1, needs 3:1")

    def test_design_tokens_the_case_that_prompted_this(self):
        # --ink on --ink: literally invisible, and the old scorecard said 98/100.
        self.fails('<section class="m"><h2>Members</h2></section>',
                   ":root{--ink:#1a2b28}.m{background:var(--ink)}h2{color:var(--ink)}", r"contrast 1\.00:1")

    def test_translucent_text_and_backgrounds_are_composited(self):
        self.fails("<footer><p>%s</p></footer>" % WORDS, "footer{background:#0f1a18}p{color:rgb(250 248 243 / .3)}", "contrast 2")
        self.passes("<footer><p>%s</p></footer>" % WORDS, "footer{background:#0f1a18}p{color:rgb(250 248 243 / .6)}")
        self.fails("<div><p>%s</p></div>" % WORDS, "div{background:rgba(0,0,0,.4)}p{color:#fff}", r"#ffffff on #999999")

    def test_opacity_fades_text_and_box_together(self):
        self.fails("<div><p>%s</p></div>" % WORDS, "div{opacity:.4}", "contrast 2")
        # A box with its own background fades as one: black on white at 60% over white is still 60% black.
        self.passes("<div><p>%s</p></div>" % WORDS, "div{opacity:.6;background:#fff}p{color:#000}")

    def test_same_pair_is_one_finding_with_a_count(self):
        items = of(findings("<p>%s</p>" % WORDS * 3 + "<h2>Heading words</h2>", "p{color:#999}h2{color:#aaa;font-size:12px}"), "contrast")
        self.assertEqual([(i["status"], i["count"]) for i in items], [("fail", 1), ("fail", 3)], "worst pair first")

    def test_many_failing_pairs_are_capped(self):
        body = "".join('<p style="color:#%02x%02x%02x">%s</p>' % (150 + i, 150, 150, WORDS) for i in range(9))
        items = of(findings(body), "contrast")
        self.assertEqual([i["status"] for i in items], ["fail"] * 6 + ["info"])
        self.assertIn("3 more colour pairs", items[-1]["message"])

    def test_dark_mode_and_phone_only_failures_say_so(self):
        self.fails("<p>%s</p>" % WORDS, "p{color:#444}@media (prefers-color-scheme:dark){body{background:#111}}", r"1 place \(dark mode only\)")
        self.fails("<p>%s</p>" % WORDS, "@media (max-width:600px){p{color:#aaa}}", r"1 place \(phone only\)")

    def test_width_queries_include_their_own_edge(self):
        for query in ("(min-width:1280px)", "(max-width:390px)", "(width>=1280px)", "(min-width:80em)"):
            self.fails("<p>%s</p>" % WORDS, "@media %s{p{color:#aaa}}" % query, "#aaaaaa on #ffffff")

    def test_a_custom_property_set_to_nothing_paints_nothing(self):
        self.passes("<p>%s</p>" % WORDS, ":root{--none: ;}p{color:#333;background-color:var(--none)}")

    def test_gradients(self):
        self.fails("<p>%s</p>" % WORDS, "p{background:linear-gradient(#fff,#eee);color:#aaa}", "contrast")
        self.passes("<p>%s</p>" % WORDS, "p{background:linear-gradient(90deg,#003 10%,#200 90%);color:#fff}")
        self.unsure("<p>%s</p>" % WORDS, "p{background:linear-gradient(#000,#fff);color:#fff}", "a gradient")
        self.unsure("<p>%s</p>" % WORDS, "p{background:linear-gradient(#000,#fff);color:#777}", "a gradient")

    def test_what_source_cannot_settle_is_said_not_guessed(self):
        css = "p{color:#fff}"
        self.unsure("<div><p>%s</p></div>" % WORDS, css + "div{background:url(hero.jpg)}", "an image")
        self.unsure('<div class="h"><img src="a.jpg" alt=""><p>%s</p></div>' % WORDS,
                    css + ".h{position:relative}img{position:absolute;inset:0}p{position:relative}", "a layer behind it")
        self.unsure('<div class="h"><p>%s</p></div>' % WORDS, css + '.h::before{content:"";position:absolute;inset:0;background:#0008}', "a layer")
        self.unsure('<div class="g"><img src="a.jpg" alt=""><p>%s</p></div>' % WORDS, css + ".g>*{grid-area:1/1}", "a layer")
        self.unsure("<nav><p>%s</p></nav>" % WORDS, css + "nav{position:fixed}", "scrolls behind")
        self.unsure("<p>%s</p>" % WORDS, css + "p{mix-blend-mode:difference}", "a blend mode")
        self.unsure("<p>%s</p>" % WORDS, "p{background:linear-gradient(red,blue);-webkit-background-clip:text;color:transparent}", "gradient text")
        self.unsure("<p>%s</p>" % WORDS, css + "p{text-shadow:0 0 4px #000}", "a text shadow")

    def test_an_opaque_box_settles_it_whatever_is_behind(self):
        self.passes("<nav><p>%s</p></nav>" % WORDS, "nav{position:fixed;background:#fff}body{background:url(x.png)}h1{background:#fff}")
        self.passes('<div class="c"><p class="b">%s</p></div>' % WORDS, ".c{position:relative;background:#fff}.b{position:absolute;top:4px}")

    def test_hidden_disabled_and_decorative_text_is_left_alone(self):
        for css in ("p{color:#fff;display:none}", "p{color:#fff;visibility:hidden}", "p{color:#fff;opacity:0}",
                    "p{color:#fff;position:absolute;left:-9999px}", "p{color:#fff;clip-path:inset(50%)}",
                    "p{color:#fff;width:1px;height:1px;overflow:hidden}", "p{color:#fff;clip:rect(0 0 0 0)}"):
            self.passes("<p>%s</p>" % WORDS, css)
        self.passes("<button disabled>Send it now</button><p>•</p>", "button,p{color:#eee;background:#fff}")
        self.passes("<details><summary>More</summary><p>%s</p></details>" % WORDS, "p{color:#fff}")

    def test_striped_table_shadow_counts_as_background(self):
        self.fails("<p>%s</p>" % WORDS, "p{color:#777;box-shadow:inset 0 0 0 9999px #ddd}", "#777777 on #dddddd")

    def test_linked_stylesheets(self):
        def load(href, base):
            return {"a.css": ("@import 'b.css' screen;p{font-weight:400}", ""), "b.css": ("p{color:#999}", ""),
                    "noscript.css": ("p{color:#fff}", "")}.get(href)
        link = '<link rel="stylesheet" href="%s">'
        self.fails("<p>%s</p>" % WORDS, "", "#999999 on #ffffff", head=link % "a.css", loader=load)
        self.passes("<p>%s</p>" % WORDS, "", head="<noscript>%s</noscript>" % (link % "noscript.css"), loader=load)
        self.passes("<p>%s</p>" % WORDS, "", head='<link rel="stylesheet" href="b.css" media="print">', loader=load)
        self.passes("<p>%s</p>" % WORDS, "", head=link % "https://fonts.googleapis.com/css2?family=X", loader=load)
        self.passes("<p>%s</p>" % WORDS, "", head='<link rel="stylesheet" href="gone.css" media="print">', loader=load)

    def test_a_missing_stylesheet_means_no_verdict(self):
        status, text = self.verdict("<p>%s</p>" % WORDS, "p{color:#aaa}", head='<link rel="stylesheet" href="/gone/site.css">')
        self.assertEqual(status, ["info"], text)
        self.assertRegex(text, r"not measured: 1 stylesheet is not available here \(/gone/site\.css\)")
        self.fails("<p>%s</p>" % WORDS, "", "#aaaaaa", head='<link rel="stylesheet" href="/gone/site.css">', extra=["p{color:#aaa}"])


class Structure(unittest.TestCase):
    def one(self, body, rule, status, pattern=".", css="", head="", **kw):
        got = of(findings(body, css, head, **kw), rule)
        self.assertEqual([i["status"] for i in got], [status], got)
        self.assertRegex(got[0]["message"], pattern)
        return got[0]

    def none(self, body, rule, **kw):
        got = [i for i in of(findings(body, **kw), rule) if i["status"] != "pass"]
        self.assertEqual(got, [])

    def raw(self, html, rule):
        got = of(a11y.check(html, no_files).items, rule)
        return (got[0]["status"], got[0]["message"]) if got else None

    def test_language(self):
        page = "<!doctype html><html%s><title>t</title><body><p>Enough words here to count as a real page of text"
        self.assertEqual(self.raw(page % "", "html-lang")[0], "fail")
        self.assertEqual(self.raw(page % ' lang="en-GB"', "html-lang"), ("pass", "html lang set (en-GB)"))
        for bad in ("english", "en_US"):
            self.assertEqual(self.raw(page % (' lang="%s"' % bad), "html-lang")[0], "warn", bad)

    def test_zoom(self):
        page = '<html lang=en><meta name=viewport content="%s"><body><p>Enough words here to count as a real page of text'
        for bad in ("width=device-width, user-scalable=no", "width=device-width,maximum-scale=1", "maximum-scale=1.0; user-scalable=0"):
            self.assertEqual(self.raw(page % bad, "zoom")[0], "fail", bad)
        for ok in ("width=device-width, initial-scale=1", "width=device-width, maximum-scale=5"):
            self.assertEqual(self.raw(page % ok, "zoom")[0], "pass", ok)

    def test_image_alt(self):
        self.one('<img src="a.png"><img src="b.png" alt="">', "img-alt", "fail", r"1 image has no alt.*src=\"a\.png\"")
        self.one('<img src="a.png" alt=""><img src="b.png" alt="A dog"><img src="c.png" role="presentation">', "img-alt", "pass", r"\(2\)")
        self.one('<img src="a.png" aria-label="A dog">', "img-alt", "pass")
        self.none('<img src="a.png" hidden><div aria-hidden="true"><img src="b.png"></div>', "img-alt")

    def test_form_labels(self):
        self.one('<input id="e" type="email">', "label", "fail", r"1 form field has no label.*id=\"e\"")
        self.one('<input placeholder="Email">', "label", "warn", "only a placeholder")
        self.one('<label for="e">Email</label><input id="e"><label>Name <input></label><input aria-label="Search">'
                 '<select title="Size"><option>S</select><span id="q">Qty</span><input aria-labelledby="q">'
                 '<input type="hidden"><input type="submit">', "label", "pass", r"\(5\)")

    def test_button_and_link_names(self):
        self.one('<a href="/x"><svg viewBox="0 0 1 1"><path d="M0 0"/></svg></a>', "name", "fail", "1 button or link has no name")
        self.one('<button><i class="icon"></i></button>', "name", "fail")
        self.one('<a href="/x"><img src="a.png" alt="Home"></a><button aria-label="Close"><i></i></button>'
                 '<a href="/y"><svg><title>Menu</title></svg></a><button>Go</button><input type="submit">', "name", "pass", r"\(5\)")
        self.one('<button><span aria-hidden="true">x</span></button>', "name", "fail")

    def test_a_menu_button_only_phones_show_is_still_checked(self):
        css = ".burger{display:none}@media (max-width:700px){.burger{display:block}}"
        self.one('<button class="burger"><i></i></button>', "name", "fail", css=css)

    def test_empty_buttons_on_scripted_pages_are_a_maybe(self):
        self.one('<button id="mute"></button><script src="app.js"></script>', "name", "warn", "if a script fills that in")

    def test_spoken_label_must_contain_the_visible_words(self):
        self.one('<a href="/x" aria-label="Opens the store">Buy tickets</a>', "name-mismatch", "warn", "leaves out the words on screen")
        self.none('<a href="/x" aria-label="Buy tickets for Friday">Buy tickets</a><button aria-label="Close">×</button>', "name-mismatch")

    def test_links_that_go_nowhere(self):
        self.one('<a href="#pricing">Pricing</a>', "anchor", "fail", "1 link points to a #section that isn't on the page")
        self.one('<a href="#">One</a><a href="javascript:void(0)">Two</a>', "stub-link", "warn", r"2 links go nowhere")
        self.one('<a href="#a">A</a><a href="#b%20c">B</a><a href="#top">Up</a><h2 id="a">A</h2><a name="b c"></a>', "anchor", "pass", r"\(3\)")
        self.none('<a href="#/route">Route</a><a href="/page#frag">Other page</a>', "anchor")

    def test_a_script_that_reads_the_hash_gets_the_benefit_of_the_doubt(self):
        def load(href, base):
            return ("addEventListener('hashchange', show)", "") if href == "app.js" else None
        self.one('<a href="#music">Music</a><script src="app.js"></script>', "anchor", "info", "reads the address hash", loader=load)

    def test_headings(self):
        self.one("<h2>Two</h2><h4>Four</h4>", "heading-order", "warn", "1 heading skips a level")
        self.one("<h2>Two</h2><h3>Three</h3><h2>Two</h2>", "heading-order", "pass", r"\(4\)")
        self.one("<h1>Another</h1>", "heading-one", "warn", "2 <h1> headings")
        self.one("<h2></h2>", "heading-empty", "warn")
        self.one('<div role="heading" aria-level="4">Deep</div>', "heading-order", "warn")

    def test_main_landmark(self):
        page = '<html lang=en><body>%s<p>Enough words here to count as a real page of text</p>%s'
        self.assertEqual(self.raw(page % ("", ""), "main")[0], "warn")
        self.assertEqual(self.raw(page % ("<main>", "</main>"), "main")[0], "pass")
        self.assertEqual(self.raw(page % ("<main>a</main><main>", "</main>"), "main")[0], "warn")

    def test_iframes(self):
        self.one('<iframe src="https://player.example/1"></iframe>', "frame-title", "fail")
        self.one('<iframe title="Trailer" src="x"></iframe>', "frame-title", "pass")
        self.none('<iframe src="t" style="display:none"></iframe>', "frame-title")

    def test_links_marked_by_colour_alone(self):
        para = '<p>A sentence with <a href="/x">a link</a> in the middle of it.</p>'
        css = "p{color:#333}a{color:#135;text-decoration:none}"
        self.one(para, "link-color", "warn", css=css)
        for cue in ("a{text-decoration:underline}", "a{border-bottom:1px solid}", "a{font-weight:700}", "a{color:#c05}p{color:#000}"):
            self.none(para, "link-color", css=css + cue)
        self.none('<p>By <a href="/a">One person</a> · <a href="/b">Another person</a></p>', "link-color", css=css)
        self.none('<p>Elsewhere on this site: <a href="/a">The first long article title</a> <a href="/b">The second long article title</a></p>',
                  "link-color", css=css)

    def test_media_tables_and_tab_order(self):
        self.one('<video autoplay src="a.mp4"></video>', "autoplay", "warn")
        self.none('<video autoplay muted src="a.mp4"></video>', "autoplay")
        self.one('<video controls src="a.mp4"></video>', "captions", "warn")
        self.none('<video controls src="a.mp4"><track kind="captions" src="a.vtt"></video>', "captions")
        self.one("<table><tr><td>a<td>b<tr><td>c<td>d</table>", "table-headers", "warn")
        self.none("<table><tr><th>a<th>b<tr><td>c<td>d</table>", "table-headers")
        self.one('<a href="/x" tabindex="3">Skip about</a>', "tabindex", "warn")
        self.none('<div tabindex="0">a</div><div tabindex="-1">b</div>', "tabindex")

    def test_aria(self):
        self.one('<div aria-hidden="true"><a href="/x">Hidden link</a></div>', "hidden-focus", "fail")
        self.none('<div aria-hidden="true"><a href="/x" tabindex="-1">Hidden link</a></div>', "hidden-focus")
        self.one('<button aria-labelledby="nope">Words</button>', "aria-ref", "warn")
        self.one('<label for="a">A</label><input id="a"><p id="a">x</p>', "duplicate-id", "warn")

    def test_focus_ring_and_motion(self):
        self.one("<p>x</p>", "focus", "warn", r"\(a:focus\)", css="a:focus{outline:none}")
        self.none("<p>x</p>", "focus", css="*{outline:0}:focus-visible{outline:2px solid}")
        self.none("<p>x</p>", "focus", css=":focus:not(:focus-visible){outline:none}")
        self.one("<p>x</p>", "motion", "warn", css="p{animation:spin 2s infinite}")
        self.one("<p>x</p>", "motion", "pass", css="p{animation:spin 2s infinite}@media (prefers-reduced-motion:reduce){p{animation:none}}")

    def test_canvas_is_a_note_not_a_mark_down(self):
        self.one("<canvas></canvas>", "canvas", "info")
        self.none('<canvas aria-label="Rainfall by month" role="img"></canvas>', "canvas")

    def test_app_shells_are_not_graded(self):
        items = a11y.check('<html><meta name=viewport content="user-scalable=no"><body><div id=root></div><script src=a.js></script>', no_files).items
        self.assertEqual({i["status"] for i in items}, {"info"})
        self.assertEqual([i["rule"] for i in items], ["shell", "html-lang", "zoom"])

    def test_untidy_html_still_parses(self):
        items = findings("<ul><li>one<li>two</ul><p>para<div>block<p>again</div></span></p><b><i>x</b></i><img alt=a src=a><br/>"
                         "<select><option>a<option>b</select><table><tr><td>a</table><!-- <a href='#gone'>x</a> --><a href=#top>up</a>")
        self.assertEqual([i for i in items if i["status"] == "fail" and i["rule"] != "label"], [])


class CommandLine(unittest.TestCase):
    def run_check(self, *args, **kw):
        return subprocess.run([sys.executable, CHECK] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60, **kw)

    def test_help_and_usage_errors(self):
        got = self.run_check("--help")
        self.assertEqual(got.returncode, 0)
        self.assertIn(b"Usage:", got.stdout)
        self.assertEqual(self.run_check("/no/such/page.html").returncode, 2)
        self.assertEqual(self.run_check("-", "--css", "/no/such.css", input=b"<p>x").returncode, 2)

    def test_json_carries_rule_line_and_criterion(self):
        got = json.loads(self.run_check("-", "--json", input=b"<html lang=en><body>\n<main><p>Enough words to be a page, more or less</p>\n<img src=a.png></main>").stdout.decode())
        item = next(i for i in got["findings"] if i["rule"] == "img-alt")
        self.assertEqual((item["status"], item["wcag"], item["where"][0]["line"]), ("fail", "1.1.1", 3))

    def test_output_survives_a_plain_c_locale(self):
        env = dict(os.environ, LC_ALL="C", PYTHONUTF8="0", PYTHONIOENCODING="ascii")
        got = self.run_check("-", "--tsv", env=env, input='<html lang="en"><body><main><p>Some words on a page with a café in them</p><a href="#é">é</a></main>'.encode())
        self.assertEqual(got.returncode, 0, got.stderr)
        self.assertIn("fail\t1 link points to a #section", got.stdout.decode("utf-8"))

    def fetched(self, base, hrefs, answers=None, names=None):
        """Which URLs curl_loader really asks for, with curl and DNS both faked."""
        calls = []

        def curl(cmd, **kw):
            calls.append(cmd[-1])
            status, onward = (answers or {}).get(cmd[-1], (200, ""))
            return subprocess.CompletedProcess(cmd, 0, b"p{}", ("\n%s %s" % (status, onward)).encode())

        def dns(host, port):
            return [(2, 1, 6, "", ((names or {}).get(host, "93.184.216.34"), 0))]
        real = a11y.subprocess.run, a11y.socket.getaddrinfo
        a11y.subprocess.run, a11y.socket.getaddrinfo = curl, dns
        try:
            load = a11y.curl_loader(base, 5)
            results = [load(h, "") for h in hrefs]
        finally:
            a11y.subprocess.run, a11y.socket.getaddrinfo = real
        return calls, results

    def test_a_page_cannot_send_it_to_private_addresses(self):
        for host in ("localhost", "127.0.0.1", "169.254.169.254", "10.0.0.8", "192.168.1.1", "[::1]", "fe80::1", "router", "nas.local",
                     "db.internal", "2130706433", "0x7f000001", "127.1", ""):
            self.assertTrue(a11y.private_host(host, resolve=False), host)
        for host in ("example.com", "cdn.jsdelivr.net", "8.8.8.8", "2606:4700::1111"):
            self.assertFalse(a11y.private_host(host, resolve=False), host)
        calls, _ = self.fetched("https://site.example/a/", ["http://169.254.169.254/latest", "//localhost:8080/x.css", "file:///etc/passwd",
                                                            "s.css", "https://cdn.example/x.css"])
        self.assertEqual(calls, ["https://site.example/a/s.css", "https://cdn.example/x.css"])
        # Auditing your own dev server is fine: its own host is always allowed.
        self.assertEqual(self.fetched("http://localhost:3000/", ["/s.css"])[0], ["http://localhost:3000/s.css"])

    def test_nor_by_a_redirect_or_a_name_that_resolves_to_one(self):
        hop = {"https://cdn.example/a.css": (302, "http://169.254.169.254/latest"), "https://cdn.example/b.css": (301, "https://cdn.example/c.css"),
               "https://cdn.example/loop.css": (302, "https://cdn.example/loop.css")}
        calls, got = self.fetched("https://site.example/", ["https://cdn.example/a.css", "https://cdn.example/b.css"], hop)
        self.assertEqual(calls, ["https://cdn.example/a.css", "https://cdn.example/b.css", "https://cdn.example/c.css"])
        self.assertEqual(got, [None, ("p{}", "https://cdn.example/c.css")])
        self.assertEqual(len(self.fetched("https://site.example/", ["https://cdn.example/loop.css"], hop)[0]), 5)
        self.assertEqual(self.fetched("https://site.example/", ["https://sneaky.example/x.css"], names={"sneaky.example": "10.0.0.5"})[0], [])

    def test_files_outside_the_site_are_not_read(self):
        with tempfile.TemporaryDirectory() as d:
            os.makedirs(os.path.join(d, "site"))
            with open(os.path.join(d, "private.css"), "w") as fh:
                fh.write("p{color:#aaa}")
            load = a11y.disk_loader(os.path.join(d, "site"), os.path.join(d, "site"))
            self.assertIsNone(load("../private.css", ""))
            os.symlink(os.path.join(d, "private.css"), os.path.join(d, "site", "link.css"))
            self.assertIsNone(load("link.css", ""))

    def test_hostile_or_huge_pages_finish(self):
        deep = "<div>" * 400 + "<p>Some words at the very bottom of it all</p>"
        css = " ".join(["div"] * 14) + " p.none{color:red}" + "div " * 12 + "span{color:red}" + "a" * 50000 + "{color:red}" + "(" * 3000
        self.assertTrue(findings(deep, css))
        rep = a11y.check_in_time("<p>x", lambda h, b: None, (), seconds=60)
        self.assertTrue(rep.items)

    def test_root_relative_stylesheets_resolve_from_the_site_root(self):
        with tempfile.TemporaryDirectory() as d:
            os.makedirs(os.path.join(d, "assets"))
            os.makedirs(os.path.join(d, "docs"))
            with open(os.path.join(d, "assets", "s.css"), "w") as fh:
                fh.write("p{color:#aaa}")
            page = os.path.join(d, "docs", "index.html")
            with open(page, "w") as fh:
                fh.write('<html lang=en><link rel=stylesheet href="/assets/s.css"><body><main><p>Some words that make this a page')
            self.assertIn(b"#aaaaaa on #ffffff", self.run_check(page, "--root", d).stdout)
            self.assertIn(b"not measured", self.run_check(page).stdout)


SITE_HEAD = ('<title>A page</title><meta name="description" content="d"><link rel="canonical" href="https://x.dev/">'
             '<meta property="og:title" content="t"><meta property="og:description" content="d"><meta property="og:image" content="i">'
             '<meta name="twitter:card" content="summary"><link rel="icon" href="f.ico"><link rel="apple-touch-icon" href="a.png">'
             '<script type="application/ld+json">{"@type":"FAQPage"}</script>')


class Scorecard(unittest.TestCase):
    """evaluate-site.sh end to end."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.addCleanup(self.tmp.cleanup)

    def write(self, name, text, mode=None):
        path = os.path.join(self.dir, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(text)
        if mode:
            os.chmod(path, mode)
        return path

    def evaluate(self, *args, **kw):
        got = subprocess.run(["bash", EVALUATE] + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120, **kw)
        return got.returncode, re.sub(r"\x1b\[[0-9;]*m", "", got.stdout.decode("utf-8", "replace")), got.stderr.decode("utf-8", "replace")

    def card(self, *args, **kw):
        code, out, err = self.evaluate(*(list(args) + ["--json"]), **kw)
        self.assertEqual(code, 0, err)
        card = json.loads(out)
        return card, {d["name"]: d for d in card["dimensions"]}

    def site(self, body, css="", head=""):
        self.write("index.html", '<!doctype html><html lang="en"><head><meta name="viewport" content="width=device-width">'
                   '%s%s<link rel="stylesheet" href="site.css"></head><body>%s</body></html>' % (SITE_HEAD, head, body))
        self.write("site.css", css)
        self.write("robots.txt", "User-agent: *\n")
        self.write("sitemap.xml", "<urlset/>")
        self.write("llms.txt", "# x\n")
        self.write(".well-known/security.txt", "Contact: mailto:x@example.com\n")

    def test_the_page_from_122_no_longer_grades_clean(self):
        # Modelled on the report: nine colour pairs under AA, 25 dead links, an unlabelled field; the rest immaculate.
        greys = "".join(".g%d{color:rgb(%d,150,150)}" % (i, 140 + i * 6) for i in range(9))
        body = "<main><h1>Title words</h1>%s%s<input type=email></main>" % (
            "".join('<p class="g%d">%s</p>' % (i, WORDS) for i in range(9)), '<a href="#">Later</a> ' * 25)
        self.site(body, greys)
        card, dims = self.card("--dir", self.dir)
        self.assertEqual(dims["Accessibility"]["grade"], "F", dims["Accessibility"])
        self.assertEqual(card["overall"]["failing"], ["Accessibility"])
        others = [d["score"] for n, d in dims.items() if n not in ("Accessibility", "Performance / load (hints)") and d["score"] is not None]
        self.assertTrue(min(others) >= 90, "the point is that everything else looked perfect: %s" % others)
        _, text, _ = self.evaluate("--dir", self.dir)
        self.assertIn("the average hides an F: Accessibility", text)

    def test_an_accessible_page_scores_full_marks(self):
        self.site('<main><h1>Title</h1><p>%s</p><label>Name <input></label><img src="a.png" alt="A dog"></main>' % WORDS, "p{color:#333}")
        card, dims = self.card("--dir", self.dir)
        self.assertEqual((dims["Accessibility"]["score"], dims["Accessibility"]["weight"]), (100, 15))
        self.assertEqual(card["overall"]["failing"], [])
        # Performance scores 50 here on one stylesheet WARN; an F made only of warnings isn't called out.
        self.assertEqual(dims["Performance / load (hints)"]["grade"], "F")
        self.assertNotIn("hides an F", self.evaluate("--dir", self.dir)[1])

    def test_weights_sum_to_100_and_keep_their_old_proportions(self):
        self.site("<main><h1>Title</h1><p>%s</p></main>" % WORDS)
        weights = {n: d["weight"] for n, d in self.card("--dir", self.dir)[1].items()}
        self.assertEqual(sum(weights.values()), 100, weights)
        before = {"Crawlability / indexing": 15, "SEO": 20, "Social / sharing": 12, "Brand assets / standards": 13,
                  "AI-readiness": 10, "Security / hygiene": 18, "Performance / load (hints)": 12}
        for name, old in before.items():
            self.assertAlmostEqual(weights[name], old * 0.85, delta=0.51, msg=name)

    def test_advice_does_not_fight_the_sites_own_csp(self):
        csp = '<meta http-equiv="Content-Security-Policy" content="%s">'
        page, inline = "<main><h1>Title</h1><p>%s</p></main>" % WORDS, "inline critical CSS and defer the rest"
        for policy, advised in (("default-src 'self'", False), ("default-src 'self'; style-src 'self'", False),
                                ("default-src 'none'; style-src 'self' 'sha256-abc='", False),
                                ("default-src 'self'; style-src 'self' 'unsafe-inline'", True),
                                ("default-src 'self' 'unsafe-inline'", True), ("img-src 'self'", True), (None, True)):
            self.site(page, "p{color:#333}", csp % policy if policy else "")
            text = self.evaluate("--dir", self.dir)[1]
            self.assertEqual(inline in text, advised, "%s\n%s" % (policy, text))
            self.assertEqual("your CSP blocks inline styles" in text, not advised, policy)
        self.site(page, "", csp % "default-src 'self'" + '<link rel="stylesheet" href="b.css">')
        self.assertRegex(self.evaluate("--dir", self.dir)[1], r"WARN  2 same-origin stylesheets .*combine them")
        fonts = '<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=X">'
        self.site(page, "", csp % "script-src 'self'" + fonts)
        self.assertIn("your CSP blocks the inline onload swap", self.evaluate("--dir", self.dir)[1])
        self.site(page, "", fonts)
        self.assertIn('swap in via media="print" onload', self.evaluate("--dir", self.dir)[1])

    def test_html_mode_needs_the_css_and_takes_it(self):
        page = self.write("p.html", '<!doctype html><html lang="en"><title>t</title><link rel="stylesheet" href="https://x.dev/s.css">'
                          "<body><main><h1>Title</h1><p>%s</p></main>" % WORDS)
        css = self.write("saved.css", "p{color:#bbb}")
        self.assertIn("contrast not measured", self.evaluate("--html", page)[1])
        self.assertIn("#bbbbbb on #ffffff", self.evaluate("--html", page, "--css", css)[1])
        self.assertEqual(self.evaluate("--html", page, "--css", "/no/such.css")[0], 2)
        self.assertEqual(self.evaluate("--dir", self.dir, "--css", css)[0], 2)

    def test_url_mode_fetches_the_pages_stylesheets(self):
        html = ('<!doctype html><html lang="en"><head><title>t</title><link rel="stylesheet" href="css/s.css?v=2"></head>'
                "<body><main><h1>Title</h1><p>%s</p></main></body></html>" % WORDS)
        self.write("page.html", html)
        self.write("bin/curl", '#!/usr/bin/env bash\ncase "$*" in\n  *"-o /dev/null"*) echo 200 ;;\n  *-sSI*) printf "HTTP/2 200\\n" ;;\n'
                   '  *https://x.example/app/css/s.css?v=2) echo "@import url(more.css); p{font-size:14px}" ;;\n'
                   '  *https://x.example/app/css/more.css) echo "p{color:#a0a0a0}" ;;\n'
                   '  *https://x.example/app/) cat "%s/page.html" ;;\n  *) exit 22 ;;\nesac\n' % self.dir, stat.S_IRWXU)
        env = dict(os.environ, PATH=os.path.join(self.dir, "bin") + os.pathsep + os.environ["PATH"])
        text = self.evaluate("--url", "https://x.example/app/", env=env)[1]
        self.assertIn("#a0a0a0 on #ffffff", text)

    def test_dir_mode_finds_root_relative_css_for_a_page_in_a_subfolder(self):
        self.write("docs/index.html", '<!doctype html><html lang="en"><title>t</title><link rel="stylesheet" href="/theme/s.css">'
                   "<body><main><h1>Title</h1><p>%s</p></main>" % WORDS)
        self.write("theme/s.css", "p{color:#b0b0b0}")
        self.assertIn("#b0b0b0 on #ffffff", self.evaluate("--dir", self.dir)[1])

    def test_an_app_shell_is_starred_not_praised(self):
        self.write("index.html", '<!doctype html><html lang="en"><title>t</title><body><div id="root"></div><script type="module" src="a.js"></script>')
        card, dims = self.card("--dir", self.dir)
        self.assertIsNone(dims["Accessibility"]["score"])
        self.assertIn("Accessibility", card["overall"]["unscored"])

    def test_without_python_the_dimension_is_left_out_not_passed(self):
        tools = os.path.join(self.dir, "bin")
        os.makedirs(tools)
        for t in ("bash", "sh", "grep", "sed", "awk", "cat", "head", "tr", "cut", "sort", "wc", "find", "mktemp", "rm", "dirname", "git", "env"):
            path = next((os.path.join(p, t) for p in os.environ["PATH"].split(os.pathsep) if os.path.exists(os.path.join(p, t))), None)
            if path:
                os.symlink(path, os.path.join(tools, t))
        self.site("<main><h1>Title</h1></main>")
        text = self.evaluate("--dir", self.dir, env={"PATH": tools, "HOME": self.dir})[1]
        self.assertIn("accessibility not scored — it needs python3", text)
        self.assertRegex(text, r"unscored: .*Accessibility")


class Lines(unittest.TextTestResult):
    """One pass/fail line per test, for the bash runner to tally."""

    def addSuccess(self, test):
        self.line("pass", test)

    def addFailure(self, test, err):
        self.line("fail", test, err)

    addError = addFailure

    def line(self, status, test, err=None):
        name = re.sub(r"^test_", "", test._testMethodName).replace("_", " ")
        print("%s\t%s: %s" % (status, type(test).__name__.lower(), name))
        if err:
            super().addFailure(test, err)


if __name__ == "__main__":
    if "--tsv" in sys.argv:
        suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules["__main__"])
        done = unittest.TextTestRunner(stream=sys.stderr, resultclass=Lines, verbosity=0).run(suite)
        sys.exit(0 if done.wasSuccessful() else 1)
    unittest.main()

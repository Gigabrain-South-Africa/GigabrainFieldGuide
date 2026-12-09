#!/usr/bin/env python3
"""Build docs/field-guide.pdf from docs/field-guide.md in the Gigabrain document CI
(Inter, Raven/Flame palette, GB logo, masthead cover, running header and footer).

Needs: pip install markdown playwright pypdf   (and a Chromium: `playwright install chromium`,
or pass --chrome /path/to/chrome).
Usage: python3 tools/build-pdf.py [--chrome PATH]
"""
import argparse, base64, glob, html, pathlib, re, sys
import markdown

ROOT = pathlib.Path(__file__).resolve().parent.parent
DOCS = ROOT / "docs"
BRAND = DOCS / "brand"

DOC_REF = "GB-FG-GF-261209"
DOC_VER = "v0.9 draft"
DOC_DATE = "9 December 2026"


def font_faces():
    out = []
    for w in (400, 600, 700):
        b64 = base64.b64encode((BRAND / f"inter-{w}.woff2").read_bytes()).decode()
        out.append(f"@font-face{{font-family:'Inter';font-weight:{w};font-style:normal;"
                   f"src:url(data:font/woff2;base64,{b64}) format('woff2')}}")
    return "\n".join(out)


CSS = r"""
:root{--raven:#010C25;--raven-wash:#E8E9EC;--flame:#FF3E00;--flame-wash:#FFF0EB;--eco:#188038;--eco-wash:#EAF6F1;
--graphite:#2E3039;--slate:#63656B;--iron:#8E9299;--hairline:#E4E6EA;
--font:'Inter',Arial,'Helvetica Neue',Helvetica,sans-serif;
--mono:'DejaVu Sans Mono','Liberation Mono',Consolas,Menlo,monospace}
*{box-sizing:border-box;-webkit-print-color-adjust:exact;print-color-adjust:exact}
html{font-size:10pt}
body{margin:0;font-family:var(--font);color:var(--graphite);-webkit-font-smoothing:antialiased;font-feature-settings:"tnum" 0}
@page{size:A4}
.cover{height:297mm;overflow:hidden;display:flex;flex-direction:column;break-after:page}
.masthead{display:grid;grid-template-columns:1fr auto;align-items:center;gap:14px;padding:11mm 16mm 6mm;border-bottom:1px solid var(--hairline)}
.masthead .logo{height:15mm;width:auto}
.masthead .mm{font-size:.62rem;letter-spacing:.13em;text-transform:uppercase;color:var(--slate);text-align:right;line-height:1.9}
.masthead .mm .pf{color:var(--raven);font-weight:700}
.masthead .mm .pf::before{content:"";display:inline-block;width:7px;height:7px;border-radius:999px;background:var(--flame);margin-right:6px;vertical-align:1px}
.cbody{flex:1;padding:16mm 16mm 0;display:flex;flex-direction:column;gap:7mm}
.kicker{font-size:.7rem;letter-spacing:.2em;text-transform:uppercase;color:var(--flame);font-weight:700}
.cover h1{font-size:2.5rem;line-height:1.1;letter-spacing:-.02em;color:var(--raven);margin:0;max-width:17ch;font-weight:700}
.cover h1 em{font-style:normal;color:var(--flame)}
.stand{font-size:1.02rem;font-weight:600;color:var(--raven);line-height:1.55;padding-left:4.5mm;border-left:3px solid var(--flame);max-width:68ch}
.stand p{margin:0 0 2mm}
.stand ul{margin:1mm 0 2mm;padding-left:5mm;font-weight:500;color:var(--graphite);font-size:.92rem}
.stats{display:grid;grid-template-columns:repeat(3,1fr);margin-top:2mm}
.stat{padding:4mm 6mm 4mm 0;border-top:1px solid var(--hairline)}
.stat+.stat{border-left:1px solid var(--hairline);padding-left:6mm}
.stat .n{font-size:1.9rem;font-weight:700;color:var(--raven);letter-spacing:-.02em;line-height:1.05}
.stat .n small{font-size:.85rem;color:var(--slate);font-weight:600}
.stat .l{font-size:.78rem;color:var(--graphite);margin-top:5px;line-height:1.5}
.kvs{margin-top:auto;margin-bottom:6mm}
.kv{display:flex;justify-content:space-between;gap:14px;border-top:1px solid var(--hairline);padding:2.4mm 0;font-size:.78rem;color:var(--slate)}
.kv b{color:var(--raven);font-weight:600;text-align:right}
.kv:last-child{border-bottom:1px solid var(--hairline)}
.cfoot{padding:0 16mm 10mm;font-size:.62rem;color:var(--slate);display:flex;justify-content:space-between;border-top:1.5px solid var(--raven-wash);padding-top:3mm;margin:0 16mm 10mm}
.toc{break-after:page}
.toc .sec-t{font-size:.72rem;letter-spacing:.16em;text-transform:uppercase;color:var(--flame);font-weight:700;margin:0 0 5mm}
.toc .ti{display:flex;gap:4mm;align-items:baseline;border-top:1px solid var(--hairline);padding:2.6mm 0;font-size:.92rem;color:var(--raven);font-weight:600}
.toc .ti .no{font-weight:700;color:var(--flame);font-size:.72rem;letter-spacing:.06em;flex:0 0 9mm}
.toc .ti.sub{padding:1.6mm 0 1.6mm 13mm;font-size:.8rem;font-weight:500;color:var(--slate);border-top:1px dashed var(--hairline)}
h2{break-before:page;display:flex;align-items:baseline;gap:12px;border-top:2px solid var(--raven);padding-top:3.2mm;margin:0 0 6mm;font-size:1.55rem;font-weight:700;color:var(--raven);letter-spacing:-.015em;line-height:1.2}
h2#quick-start{break-before:auto;margin-top:12mm}
h2 .en{font-size:.62rem;font-weight:700;color:var(--flame);letter-spacing:.16em;text-transform:uppercase;white-space:nowrap}
h3{font-size:1.12rem;font-weight:700;color:var(--raven);margin:8mm 0 3mm;padding-top:2.6mm;border-top:1px solid var(--hairline);position:relative;break-after:avoid;letter-spacing:-.01em}
h3::before{content:"";position:absolute;top:-1px;left:0;width:22px;height:2px;background:var(--flame)}
h3 code{font-size:.85em}
h2+h3{margin-top:0}
p:has(> strong:only-child){break-after:avoid}
p:has(+ table),p:has(+ pre){break-after:avoid}
p{font-size:.92rem;line-height:1.62;margin:0 0 3mm;color:var(--graphite)}
p strong,li strong,td strong{color:var(--raven);font-weight:600}
ul,ol{margin:0 0 3.5mm;padding:0}
ul{list-style:none}
ul li{font-size:.92rem;line-height:1.58;color:var(--graphite);padding-left:5.5mm;position:relative;margin-bottom:1.5mm}
ul li::before{content:"";position:absolute;left:0;top:2.35mm;width:2.6mm;height:2px;background:var(--flame)}
ol{padding-left:6mm}
ol li{font-size:.92rem;line-height:1.58;margin-bottom:1.5mm}
ol li::marker{color:var(--flame);font-weight:700}
li p{margin:0}
li ul,li ol{margin-top:1.5mm}
a{color:var(--raven);text-decoration:underline;text-decoration-color:var(--flame);text-underline-offset:2px}
code{font-family:var(--mono);font-size:.84em;background:var(--raven-wash);color:var(--raven);padding:.3mm 1.2mm;border-radius:2px;overflow-wrap:anywhere}
pre{background:var(--raven);border-left:3px solid var(--flame);padding:3.4mm 4.8mm;margin:2mm 0 4mm;border-radius:0 6px 6px 0;break-inside:avoid;white-space:pre-wrap;overflow-wrap:anywhere}
pre code{background:none;color:#E3E7EF;padding:0;font-size:.78rem;line-height:1.6;border-radius:0}
table{width:100%;border-collapse:collapse;margin:2mm 0 5mm;font-size:.8rem}
thead{display:table-header-group}
tr{break-inside:avoid}
th{background:var(--raven);color:#fff;font-weight:700;text-align:left;padding:2.2mm 2.2mm;font-size:.64rem;letter-spacing:.07em;text-transform:uppercase}
td{border-bottom:1px solid var(--hairline);padding:2.1mm 2.2mm;color:var(--graphite);vertical-align:top;line-height:1.5}
td:first-child{color:var(--raven);font-weight:600}
tbody tr:nth-child(even) td{background:#FAFBFC}
td code{font-size:.8em}
blockquote{border-left:3px solid var(--flame);background:var(--flame-wash);padding:3.5mm 5mm;margin:2mm 0 4mm;break-inside:avoid}
blockquote p{margin:0;font-size:.86rem}
hr{display:none}
.done-when{border-left:3px solid var(--eco);background:var(--eco-wash);padding:3mm 5mm;margin:2mm 0 4mm;break-inside:avoid}
.done-when p{margin:0;font-size:.88rem}
"""

HEADER = """<div style="width:100%;padding:0 16mm;font-family:Arial,sans-serif;font-size:7px;letter-spacing:1.4px;
text-transform:uppercase;color:#63656B;display:flex;justify-content:space-between;align-items:center;-webkit-print-color-adjust:exact">
<span style="display:flex;align-items:center;gap:6px">{icon}<span style="font-weight:700;color:#010C25">Giga Frost field guide</span></span>
<span>Two NVIDIA L40S · vLLM · SGLang</span></div>"""

FOOTER = """<div style="width:100%;padding:0 16mm;font-family:Arial,sans-serif;font-size:7px;color:#63656B;
display:flex;justify-content:space-between;align-items:center;-webkit-print-color-adjust:exact">
<span><b style="color:#2E3039">Gigabrain</b> · {ref} · {ver} · Confidential</span>
<span style="letter-spacing:1.3px;text-transform:uppercase">Page <b style="color:#FF3E00"><span class="pageNumber"></span></b></span></div>"""


def slug(s):
    return re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")


def build_html():
    md_text = (DOCS / "field-guide.md").read_text()
    sprite = (BRAND / "gb-sprite.svg").read_text()

    # Split: title line, cover intro (until the first "## "), body.
    lines = md_text.splitlines()
    title = lines[0].lstrip("# ").strip()
    first_h2 = next(i for i, l in enumerate(lines) if l.startswith("## "))
    intro_md = "\n".join(l for l in lines[1:first_h2] if not l.startswith("**Version:**") and l.strip() != "---")
    body_md = "\n".join(lines[first_h2:])

    # The PDF follows the GitHub home page: its "Agentic setup" and "Quick start" come first (taken from
    # README.md, so they cannot drift), then the field guide as reference. The guide's own section 2 (log in,
    # get the tool) is covered by the Quick start and left out; the guide's sections are renumbered after it.
    readme = (DOCS.parent / "README.md").read_text()
    qs = readme[readme.index("## Agentic setup"):readme.index("---\n\n## More information")]
    offline = re.search(r"### No internet on the server\n(.*?)(?=\n### |\Z)", readme, re.S)
    if offline: qs += "\n### No internet on the server\n" + offline.group(1).strip() + "\n"
    qs = re.sub(r"\[([^\]]+)\]\((?!https?:)[^)]*\)", r"\1", qs)          # repo-relative links -> plain text
    qs = qs.replace("are in the field guide (PDF).", "are in the reference sections that follow (sections 3 to 9).")
    qs = qs.replace("in the field guide's If something goes wrong table", "in the If something goes wrong table (section 7)")
    qs = qs.replace("## Agentic setup", "## 1. Agentic setup").replace("## Quick start", "## 2. Quick start")
    sections = re.split(r"(?m)^(?=## \d+\. )", body_md)
    kept, n = [], 2
    for s in sections:
        m = re.match(r"## (\d+)\. (.*)", s)
        if not m: kept.append(s); continue
        if m.group(2).startswith("Log in and get the setup tool"): continue
        n += 1; kept.append(f"## {n}. {m.group(2)}" + s[m.end():])
    body_md = qs + "\n" + "".join(kept)

    # "**Done when** ..." paragraphs become green check panels.
    body_md = re.sub(r"(?m)^\*\*Done when\*\*(.*)$", lambda m: f'<div class="done-when" markdown="1">\n\n**Done when**{m.group(1)}\n\n</div>', body_md)

    md = markdown.Markdown(extensions=["tables", "fenced_code", "md_in_html", "sane_lists"])
    body = md.convert(body_md)
    intro = markdown.markdown(intro_md, extensions=["sane_lists"])

    # Section headings: "1. Before you start" -> label "Section 01" + title; collect contents.
    toc = []
    def h2(m):
        txt = re.sub(r"<[^>]+>", "", m.group(1))
        mm = re.match(r"(\d+)\.\s*(.*)", txt)
        no, t = (mm.group(1), mm.group(2)) if mm else ("", txt)
        toc.append(("h2", no, t))
        return f'<h2 id="{slug(t)}"><span class="en">Section {int(no):02d}</span><span>{html.escape(t)}</span></h2>' if no else f"<h2>{m.group(1)}</h2>"
    def heading(m):
        return h2(re.match(r"<h2>(.*?)</h2>", m.group(0), re.S)) if m.group(0).startswith("<h2") else h3(re.match(r"<h3>(.*?)</h3>", m.group(0), re.S))
    def h3(m):
        inner = m.group(1)
        txt = re.sub(r"<[^>]+>", "", inner)
        if txt.startswith("Step "):
            toc.append(("h3", "", txt))
        return f"<h3>{inner}</h3>"

    body = re.sub(r"<h([23])>.*?</h\1>", heading, body, flags=re.S)

    toc_html = ['<section class="toc"><div class="sec-t">Contents</div>']
    for kind, no, t in toc:
        if kind == "h2":
            toc_html.append(f'<div class="ti"><span class="no">{int(no):02d}</span><span>{html.escape(t)}</span></div>')
        else:
            toc_html.append(f'<div class="ti sub"><span>{html.escape(t)}</span></div>')
    toc_html.append("</section>")

    # Cover title: highlight "two L40S GPUs" in flame.
    t_main, _, t_sub = title.partition(" · ")
    cover_h1 = html.escape(t_sub or t_main).replace("two L40S GPUs", "<em>two NVIDIA L40S GPUs</em>")

    cover = f"""
<section class="cover">
 <div class="masthead"><svg class="logo" viewBox="0 0 502.22509 364.16967" role="img" aria-label="Gigabrain"><use href="#gb-logo"/></svg>
  <div class="mm"><span class="pf">Technical field guide</span><br>NVIDIA L40S · vLLM · SGLang · Giga Frost<br>{DOC_REF} · {DOC_VER} · {DOC_DATE}</div></div>
 <div class="cbody">
  <div class="kicker">{html.escape(t_main)}</div>
  <h1>{cover_h1}</h1>
  <div class="stand">{intro}</div>
  <div class="stats">
   <div class="stat"><div class="n">10</div><div class="l">Guided setup steps, each ending in automatic PASS or FAIL checks.</div></div>
   <div class="stat"><div class="n">2× <small>L40S</small></div><div class="l">Minimum hardware: two 48 GB NVIDIA L40S GPUs in one server.</div></div>
   <div class="stat"><div class="n">1 <small>command</small></div><div class="l"><code>sudo ./gigafrost</code> runs the whole setup and the self-tests.</div></div>
  </div>
  <div class="kvs">
   <div class="kv"><span>Operating system</span><b>Ubuntu 26.04 LTS (24.04 or newer)</b></div>
   <div class="kv"><span>Models</span><b>Qwen3.8-27B FP8 · Qwen4-35B-A3B FP8</b></div>
   <div class="kv"><span>Engines</span><b>vLLM · SGLang, tensor parallel across two GPUs</b></div>
   <div class="kv"><span>Gateway</span><b>Giga Frost: API keys, per-key limits, no prompt logging</b></div>
   <div class="kv"><span>Access</span><b>WireGuard VPN, optional public HTTPS with your own certificate</b></div>
  </div>
 </div>
 <div class="cfoot"><span><b>Gigabrain</b> · Confidential · {DOC_REF} · {DOC_VER}</span><span>Tested on 4× L40S, OpenStack, 9 December 2026</span></div>
</section>"""

    head = f"""<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Giga Frost Field Guide</title>
<style>{font_faces()}{CSS}</style></head><body>{sprite}"""
    return head + cover + "</body></html>", head + "".join(toc_html) + f"<main>{body}</main></body></html>"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chrome", help="path to a Chromium/Chrome binary (default: Playwright's)")
    ap.add_argument("--html", action="store_true", help="also keep docs/field-guide.html")
    a = ap.parse_args()
    chrome = a.chrome or next(iter(sorted(glob.glob(str(pathlib.Path.home() / ".cache/ms-playwright/chromium-*/chrome-linux*/chrome")))), None)

    cover_html, main_html = build_html()
    icon_svg = re.search(r'<symbol id="gb-icon-round"[^>]*viewBox="([^"]+)"[^>]*>(.*?)</symbol>', (BRAND / "gb-sprite.svg").read_text(), re.S)
    icon = (f'<svg width="12" height="12" viewBox="{icon_svg.group(1)}">{icon_svg.group(2)}</svg>' if icon_svg else "")
    out_html = DOCS / "field-guide.html"
    tmp = DOCS / ".cover.pdf", DOCS / ".main.pdf"

    from playwright.sync_api import sync_playwright
    with sync_playwright() as p:
        b = p.chromium.launch(executable_path=chrome) if chrome else p.chromium.launch()
        pg = b.new_page()
        # Cover: full bleed, no running header/footer.
        out_html.write_text(cover_html); pg.goto(out_html.as_uri()); pg.evaluate("document.fonts.ready")
        pg.pdf(path=str(tmp[0]), format="A4", print_background=True, prefer_css_page_size=True,
               margin={"top": "0", "bottom": "0", "left": "0", "right": "0"}, page_ranges="1")
        # Contents + body: running header/footer; page numbers continue after the cover.
        out_html.write_text(main_html); pg.goto(out_html.as_uri()); pg.evaluate("document.fonts.ready")
        pg.pdf(path=str(tmp[1]), format="A4", print_background=True, display_header_footer=True,
               header_template=HEADER.format(icon=icon),
               footer_template=FOOTER.format(ref=DOC_REF, ver=DOC_VER),
               margin={"top": "22mm", "bottom": "20mm", "left": "16mm", "right": "16mm"})
        b.close()
    from pypdf import PdfWriter
    w = PdfWriter()
    for f in tmp: w.append(str(f))
    w.add_metadata({"/Title": "Giga Frost Field Guide", "/Author": "Gigabrain", "/Subject": f"{DOC_REF} {DOC_VER}"})
    with open(DOCS / "field-guide.pdf", "wb") as fh: w.write(fh)
    for f in tmp: f.unlink()
    if not a.html:
        out_html.unlink()
    print("built docs/field-guide.pdf")


if __name__ == "__main__":
    sys.exit(main())

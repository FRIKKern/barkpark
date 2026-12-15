"""Parse the README artwork with Python's standard library, offline."""

import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

NS = "{http://www.w3.org/2000/svg}"
ELEMENTS = set("""
    svg title desc style g defs use path rect circle ellipse line polygon
    polyline text tspan clipPath pattern mask linearGradient radialGradient stop
""".split())


def check(filename):
    def require(ok, message):
        if not ok:
            raise ValueError(f"{filename} — {message}")

    source = Path(filename).read_text(encoding="utf-8")
    require(not re.search(r"<!DOCTYPE|<!ENTITY|<\?xml-stylesheet", source, re.I),
            "external XML directives are not allowed")
    try:
        svg = ET.fromstring(source)
    except ET.ParseError as error:
        raise ValueError(f"{filename} — {error}") from error

    require(svg.tag == NS + "svg", "missing SVG root")
    box = svg.get("viewBox", "")
    if filename == "cloud/priv/static/button.svg":
        require(box == "0 0 214 36", "expected a native 214 × 36 deploy button")
    elif filename.startswith("docs/images/"):
        require(box == "0 0 830 500", "expected a hero at 830 × 500")
    else:
        require(re.fullmatch(r"0 0 830 [1-9]\d*", box), "expected an 830-wide viewBox")
    for tag in ("title", "desc"):
        require(svg.findtext(NS + tag, "").strip(), f"missing {tag}")

    styles = []
    for element in svg.iter():
        tag = element.tag.removeprefix(NS)
        require(tag in ELEMENTS and element.tag == NS + tag, f"unexpected element {tag}")
        if tag == "style":
            styles.append(element.text or "")
        for key, value in element.attrib.items():
            key = key.split("}")[-1].lower()
            require(not key.startswith("on") and key not in {"src", "base"}, f"unsafe {key}")
            if key == "href":
                require(value.startswith("#"), f"nonlocal reference {value}")
            if key == "style" or "url" in value.lower():
                styles.append(value)

    css = re.sub(r"/\*.*?\*/", "", "\n".join(styles), flags=re.S)
    require(not re.search(r"@import|\\|image-set\s*\(|javascript:", css, re.I), "unsafe CSS")
    require(not re.search(r"(?:https?|ftp|file):", source.replace(NS[1:-1], ""), re.I),
            "external URL")
    for url in re.findall(r"url\s*\(([^)]*)\)", css, re.I):
        target = url.strip().strip("\"'")
        require(re.fullmatch(r"#[\w.-]+|data:font/woff2;base64,[A-Za-z0-9+/]+=*", target),
                "only fragments and embedded WOFF2 fonts are allowed")
    for count in re.findall(r"\bsteps\(\s*([^,)]+)", css, re.I):
        require(re.fullmatch(r"[1-9]\d*", count.strip()), "steps() needs a positive integer")
    require(re.search(r"@media\s*\(\s*prefers-reduced-motion\s*:\s*reduce\s*\)\s*"
                      r"\{[^}]*\banimation\s*:\s*none\b", css),
            "missing reduced-motion stop rule")
    if filename == "docs/images/hero.svg":
        require(re.search(r"prefers-color-scheme\s*:\s*dark", css), "missing dark theme")


for name in sys.argv[1:]:
    try:
        check(name)
    except ValueError as problem:
        sys.exit(str(problem))

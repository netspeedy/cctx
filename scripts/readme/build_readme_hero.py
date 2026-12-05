#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11"
# dependencies = ["fonttools==4.67.0", "brotli==1.2.0", "uharfbuzz==0.56.3"]
# ///
"""Build the animated README hero for cctx, and the social card and icons made from it.

The banner shares its layout with the other tools' banners: the mark and the name, a two-line
headline, a short body and a meta row on the left, and a generated scene on the right, on the
same starfield and in the same cyan and amber on navy. The mark is a prompt chevron beside a
stack of three profiles, the active one in amber (see Mark).

The scene is the profiles as a stack of dotted plates, work at the top, personal under it and
~/.claude at the bottom for no profile, with a terminal's last three lines beside it. The plate
the terminal is on slides out of the stack and lights, with its login, memory and rules on
pins. The terminal, in ~/code/blog and on work, types `cctx personal` a character at a time;
cctx prints that it switched, the prompt changes, work slides back in and personal slides out.
Later it types `cctx -` and goes back. The scene dips out, resets and runs again. With reduced
motion it rests just after the switch to personal.

The commands, the prompt segment, what a switch prints and the profile folder are read from
the repo at build time, and the build stops if they stop matching: every command has to be a
form `cctx help` lists, every profile name one cctx accepts, `cctx -` has to go back to the
profile before, the prompt segment and the message what the shell integration and switch.go
print, and the folder the one profiles.go builds. Text is measured with HarfBuzz on the same
pinned Inter that's embedded, and copy that doesn't fit stops the build. The scene's layout is
checked the same way: labels and plates keep clear of each other, the copy and the frame, the
pins stand where the plate above doesn't hide them, and every change finishes before the dip.
Inter and JetBrains Mono (SIL Open Font License 1.1) are the Google Fonts builds, kept on
assets.netspeedy.io and pinned by checksum in FAMILIES, then subset to the characters the banner
renders. fontTools and uharfbuzz are pinned too, so a rebuild gives the same bytes.

Run it with `uv run scripts/readme/build_readme_hero.py`; the first run needs network access
for the fonts. It writes assets/cctx-readme-hero.svg and assets/cctx-social-card.png, the GitHub
social preview at 1280x640, which renders in headless Chrome or Chromium (set CHROME if it isn't
found). When the repo has a website, the og:image and the icons are written too. `--check`
prints the layout's clearances without writing anything.
"""

# A PEP 723 script is one file, so the fonts, the copy column, the scene and its layout
# checker all live here, past pylint's 1000 lines.
# pylint: disable=too-many-lines

from __future__ import annotations

import argparse
import base64
import functools
import hashlib
import io
import math
import os
import random
import re
import shutil
import struct
import subprocess
import tempfile
import urllib.request
import xml.etree.ElementTree as ET
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

import uharfbuzz as hb
from fontTools import subset
from fontTools.pens.boundsPen import BoundsPen
from fontTools.ttLib import TTFont

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT / "assets"
README = ROOT / "README.md"
MAIN_GO = ROOT / "internal" / "cli" / "main.go"
SHELL_GO = ROOT / "internal" / "shell" / "shell.go"
PROFILES_GO = ROOT / "internal" / "profiles" / "profiles.go"
SWITCH_GO = ROOT / "internal" / "cli" / "switch.go"
REPO = "cctx"
# assets.netspeedy.io's Cloudflare zone turns away urllib's default user agent.
USER_AGENT = "netspeedy-readme-hero"


# The cyan and amber on navy, and the inks, that the other tools' banners use too.

BG = "#060B13"
TILE = "#0B1220"
TILE_EDGE = "#22324A"
INK = "#F1F5FA"
INK_2 = "#B5C0CD"
INK_3 = "#808D9E"
CYAN = "#4BD8FF"
CYAN_2 = "#A8ECFF"
CYAN_3 = "#18A8FF"
AMBER = "#F5B841"
WHITE = "#FFFFFF"
GREEN = "#3CD788"  # the tick before a switch's message
TICK = "✔"


def mix(colour: str, other: str, share: float) -> str:
    """`colour` moved `share` of the way to `other`, both #RRGGBB."""
    a = [int(colour[i : i + 2], 16) for i in (1, 3, 5)]
    b = [int(other[i : i + 2], 16) for i in (1, 3, 5)]
    return "#" + "".join(f"{round(x + (y - x) * share):02X}" for x, y in zip(a, b))


SLATE = mix(INK_3, CYAN_2, 0.22)  # no profile: Claude Code's own folder


def esc(text: str) -> str:
    """Text made safe to sit inside an SVG element or attribute."""
    return (
        text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")
    )


def num(value: float) -> str:
    """Up to two decimal places, without trailing zeros."""
    text = f"{value:.2f}".rstrip("0").rstrip(".")
    return "0" if text == "-0" else text


# Fonts

FONT_HOST = "https://assets.netspeedy.io/versioned/fonts"
FONT_CACHE = Path.home() / ".cache" / "netspeedy-fonts"
FAMILIES = {
    "sans": (
        "inter-opsz-wght.4.001.ttf",
        "29160a80ff49ddcab2c97711247e08b1fab27a484a329ce8b813d820dc559031",
        "400 800",
        "Hero Sans",
    ),
    "mono": (
        "jetbrains-mono-wght.2.211.ttf",
        "48715a42ec242c21e9f02692891e147d022299a52e48d5e413e1a942193ffeda",
        "400 700",
        "Hero Mono",
    ),
}
# JetBrains Mono is set without its code ligatures, so `cctx -` and `~/` show as typed.
FONT_CSS = (
    ".sans{font-family:'Hero Sans',-apple-system,'Segoe UI','Helvetica Neue',Arial,"
    "sans-serif;font-optical-sizing:auto;}"
    ".mono{font-family:'Hero Mono','SF Mono',Menlo,Consolas,monospace;"
    "font-variant-ligatures:none;}"
)
TWINKLE_CSS = (
    ".tw{animation:tw 5.2s ease-in-out infinite;transform-box:fill-box;"
    "transform-origin:center}"
    ".tw1{animation-duration:6.4s}.tw2{animation-duration:4.6s}.tw3{animation-duration:7.3s}"
    "@keyframes tw{0%,100%{opacity:.85}50%{opacity:.15}}"
)


def fetch(url: str) -> bytes:
    """The bytes at `url`, fetched with USER_AGENT."""
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=30) as response:
        return response.read()


@functools.cache
def font_source(name: str, sha256: str) -> bytes:
    """A pinned source font from FONT_HOST, checked against its sha256 and cached."""
    cached = FONT_CACHE / name
    if cached.exists():
        data = cached.read_bytes()
        if hashlib.sha256(data).hexdigest() == sha256:
            return data
    data = fetch(f"{FONT_HOST}/{name}")
    if hashlib.sha256(data).hexdigest() != sha256:
        raise SystemExit(f"{FONT_HOST}/{name} doesn't match its pinned sha256")
    FONT_CACHE.mkdir(parents=True, exist_ok=True)
    cached.write_bytes(data)
    return data


def subset_font(source: bytes, text: str) -> bytes:
    """The variable font cut down to the given characters, as woff2.

    Every axis is kept: trimming them with fontTools' instancer moved the headline's
    pixels. The source's head timestamp is kept too, so the same text always gives the
    same bytes.
    """
    font = TTFont(io.BytesIO(source), recalcTimestamp=False)
    options = subset.Options()
    options.hinting = False
    subsetter = subset.Subsetter(options)
    subsetter.populate(text=text)
    subsetter.subset(font)
    font.flavor = "woff2"
    out = io.BytesIO()
    font.save(out)
    return out.getvalue()


def collect_chars(svg: str) -> dict[str, set[str]]:
    """Characters rendered by each font class, inherited through groups."""
    chars: dict[str, set[str]] = {name: set() for name in FAMILIES}

    def family_of(element: ET.Element, inherited: str | None) -> str | None:
        for cls in (element.get("class") or "").split():
            if cls in FAMILIES:
                return cls
        return inherited

    def walk(element: ET.Element, inherited: str | None, in_text: bool) -> None:
        tag = element.tag.split("}")[-1]
        family = family_of(element, inherited)
        if tag in ("style", "title", "desc", "script"):
            return
        is_text = in_text or tag in ("text", "tspan", "textPath")
        if is_text and tag in ("text", "tspan", "textPath") and element.text:
            if family is None:
                raise SystemExit(f"text without a font class: {element.text!r}")
            chars[family].update(element.text)
        for child in element:
            walk(child, family, is_text)
            if is_text and child.tail and child.tail.strip():
                chars[family or "sans"].update(child.tail)

    walk(ET.fromstring(svg), None, False)
    return chars


def font_faces(svg: str) -> str:
    """One @font-face per family, subset to exactly the characters the SVG renders."""
    chars = collect_chars(svg)
    faces = []
    for cls, (name, sha256, weights, local) in FAMILIES.items():
        used = chars[cls]
        if not used:
            continue
        text = "".join(sorted((used - set("\n\t\r")) | {" "}))
        data = base64.b64encode(subset_font(font_source(name, sha256), text)).decode()
        faces.append(
            f"@font-face{{font-family:'{local}';font-weight:{weights};"
            f"font-style:normal;src:url(data:font/woff2;base64,{data}) "
            "format('woff2');}"
        )
    return "".join(faces)


def embed_fonts(svg: str) -> str:
    """The SVG with its fonts embedded, checked for outside references and well-formedness."""
    svg = svg.replace("__FONT_FACES__", font_faces(svg))
    if "http://" in svg.replace("http://www.w3.org/2000/svg", "") or "https://" in svg:
        raise SystemExit("external reference in the SVG")
    ET.fromstring(svg)  # well-formed, or this raises
    return svg


# Measuring text


@functools.cache
def _inter() -> hb.Face:
    name, sha256, _, _ = FAMILIES["sans"]
    return hb.Face(font_source(name, sha256))


@functools.cache
def sans_width(text: str, size: float, weight: int, spacing: float = 0.0) -> float:
    """Inter's advance for `text` as a browser lays it out.

    HarfBuzz shapes it (kerning included) at the given weight, with opsz following
    font-optical-sizing:auto (the px size, clamped to Inter's 14..32), and CSS
    letter-spacing is added after every character.
    """
    if not text:
        return 0.0
    face = _inter()
    font = hb.Font(face)
    font.set_variations({"wght": weight, "opsz": min(max(size, 14), 32)})
    buf = hb.Buffer()
    buf.add_str(text)
    buf.guess_segment_properties()
    hb.shape(font, buf, {"kern": True, "liga": True, "calt": True})
    # glyph_positions is a property of uharfbuzz's C extension, which pylint reads as
    # the descriptor rather than the list it returns.
    positions = buf.glyph_positions
    units = sum(pos.x_advance for pos in positions)  # pylint: disable=not-an-iterable
    return units * size / face.upem + spacing * len(text)


def mono_width(chars: int, size: float, spacing: float = 0.0) -> float:
    """JetBrains Mono advances exactly 0.6 em; letter-spacing applies per glyph."""
    return chars * (size * 0.6 + spacing)


@functools.cache
def _mono_glyphs() -> tuple[dict[int, str], object, int]:
    name, sha256, _, _ = FAMILIES["mono"]
    font = TTFont(io.BytesIO(font_source(name, sha256)))
    return font.getBestCmap(), font.getGlyphSet(), font["head"].unitsPerEm


@functools.cache
def mono_ink(text: str) -> tuple[float, float]:
    """How far JetBrains Mono's ink for `text` rises above and drops below the baseline, in
    em, from the glyph outlines at the default weight."""
    cmap, glyphs, upem = _mono_glyphs()
    top = drop = 0.0
    for char in sorted(set(text) - {" "}):
        pen = BoundsPen(glyphs)
        glyphs[cmap[ord(char)]].draw(pen)
        if pen.bounds:
            top = max(top, pen.bounds[3] / upem)
            drop = max(drop, -pen.bounds[1] / upem)
    return top, drop


# Small helpers


def pct(fraction: float) -> str:
    """A keyframe offset, to two decimal places."""
    text = f"{fraction * 100:.2f}".rstrip("0").rstrip(".")
    return f"{text}%"


def gradient(kind: str, attrs: str, stops: list[tuple[str, str, str]]) -> list[str]:
    """A gradient's lines; each stop is (offset, colour, opacity), with "" for opaque."""
    lines = [f"    <{kind} {attrs}>"]
    for offset, colour, strength in stops:
        alpha = f' stop-opacity="{strength}"' if strength else ""
        lines.append(f'      <stop offset="{offset}" stop-color="{colour}"{alpha} />')
    return [*lines, f"    </{kind}>"]


Box = tuple[float, float, float, float]
Point = tuple[float, float]


def inflate(box: Box, by: float) -> Box:
    """The box grown by `by` on every side."""
    return (box[0] - by, box[1] - by, box[2] + by, box[3] + by)


def box_gap(a: Box, b: Box) -> float:
    """The gap between two boxes, 0 if they overlap."""
    dx = max(a[0] - b[2], b[0] - a[2], 0.0)
    dy = max(a[1] - b[3], b[1] - a[3], 0.0)
    return math.hypot(dx, dy)


def box_distance(box: Box, p: Point) -> float:
    """How far p is from the box, 0 inside it."""
    dx = max(box[0] - p[0], 0.0, p[0] - box[2])
    dy = max(box[1] - p[1], 0.0, p[1] - box[3])
    return math.hypot(dx, dy)


# The mark: a prompt chevron beside a stack of three profiles, the middle one active in amber,
# on a 64-unit grid. SMALL is the cut for 16px: heavier strokes, and the stack drawn wider
# apart so its three bars stay apart.


@dataclass(frozen=True)
class Mark:
    """The mark's geometry: the chevron's three points, the bars' ends and rows, and the
    stroke they share."""

    chevron: tuple[Point, Point, Point]
    bars: tuple[float, float]  # the bars' left and right ends
    rows: tuple[float, float, float]
    stroke: float

    def glyph(self, colour: str, active: str) -> str:
        """The mark in `colour`, its middle bar in `active`."""
        (ax, ay), (bx, by), (cx, cy) = self.chevron
        line = (
            f'fill="none" stroke-width="{num(self.stroke)}" stroke-linecap="round" '
            'stroke-linejoin="round"'
        )
        bars = [
            f'<path d="M{num(self.bars[0])} {num(y)}H{num(self.bars[1])}" {line} '
            f'stroke="{active if i == 1 else colour}" />'
            for i, y in enumerate(self.rows)
        ]
        return (
            f'<path d="M{num(ax)} {num(ay)}L{num(bx)} {num(by)}L{num(cx)} {num(cy)}" {line} '
            f'stroke="{colour}" />' + "".join(bars)
        )


MARK = Mark(chevron=((13, 21), (23.5, 32), (13, 43)), bars=(32, 51), rows=(21, 32, 43), stroke=5.2)
SMALL = Mark(chevron=((11, 18), (24, 32), (11, 46)), bars=(32.5, 53), rows=(18, 32, 46), stroke=8.0)
TILE_SCALE = {MARK: 0.8, SMALL: 0.9}  # how much of the tile the glyph fills


def tile(mark: Mark, radius: float = 14) -> str:
    """The app icon: the cyan glyph with its amber bar on the ink tile, 64 units square."""
    scale = TILE_SCALE[mark]
    offset = 32 - 32 * scale
    return (
        f'<rect width="64" height="64" rx="{num(radius)}" fill="{TILE}" />'
        f'<g transform="translate({num(offset)} {num(offset)}) scale({num(scale)})">'
        f"{mark.glyph(CYAN, AMBER)}</g>"
    )


def mark_symbols() -> list[str]:
    """The mark as a symbol, for the lockup."""
    return [f'    <symbol id="mark" viewBox="0 0 64 64">{MARK.glyph(CYAN, AMBER)}</symbol>']


# The copy column

COPY_BOX = (36, 30, 524, 340)
COPY_X = 48.0
COPY_RIGHT = 518.0
# The scene's claim, with the second "work" lit: the profile a work terminal stays on.
HEADLINE = ("Work stays ", "work,", "", "personal stays personal.")
HEAD_X, HEAD_BASES = 46.0, (160.0, 212.0)
SUBLINE = "netspeedy · Claude Code profiles per terminal"
# What the body names in mono is checked against `cctx help`.
BODY = [
    [("Each profile keeps its own login, memory and rules.", False)],
    [("cctx work", True), (" switches this terminal and leaves the rest.", False)],
]
BODY_SIZE, BODY_MONO = 15.5, 14.0
BODY_BASES = (254.0, 277.0)
META = ["NEW", "SWITCH", "PULL", "MIGRATE"]
META_SIZE, META_Y = 11.5, 322.0
Segments = list[tuple[str, bool]]  # (text, is it inline mono)


def segments_width(segments: Segments) -> float:
    """A body line's advance, its sans and inline mono runs measured at their own sizes."""
    return sum(
        mono_width(len(text), BODY_MONO) if mono else sans_width(text, BODY_SIZE, 400)
        for text, mono in segments
    )


def lockup() -> list[str]:
    """The mark on its tile, the name and the line under it."""
    room = COPY_RIGHT - 94
    if sans_width(REPO, 15, 600) > room or sans_width(SUBLINE, 12, 400) > room:
        raise SystemExit("the lockup doesn't fit the copy column")
    scale = TILE_SCALE[MARK]
    return [
        (
            f'  <rect x="48.5" y="38.5" width="33" height="33" rx="7.5" fill="{TILE}" '
            f'stroke="{TILE_EDGE}" stroke-width="1.2" />'
        ),
        (
            f'  <use href="#mark" x="{num(48.5 + 16.5 * (1 - scale))}" '
            f'y="{num(38.5 + 16.5 * (1 - scale))}" width="{num(33 * scale)}" '
            f'height="{num(33 * scale)}" />'
        ),
        (
            f'  <text class="sans" x="94" y="52.5" font-size="15" font-weight="600" '
            f'fill="{INK}">{esc(REPO)}</text>'
        ),
        f'  <text class="sans" x="94" y="69.5" font-size="12" fill="{INK_3}">{esc(SUBLINE)}</text>',
    ]


def head_advance(text: str) -> float:
    """A headline run's advance at 44px, weight 800 and -1.3 tracking."""
    return sans_width(text, 44, 800, -1.3)


def headline() -> tuple[list[str], list[str]]:
    """Two lines at 44px: the first in white with its highlighted word on a gradient and an
    amber swash under it, the second on the cyan gradient."""
    prefix, word, suffix, second = HEADLINE
    first = prefix + word + suffix
    for line in (first, second):
        if HEAD_X + head_advance(line) > COPY_BOX[2]:
            raise SystemExit(
                f"the headline line {line!r} is {head_advance(line):.1f}px and ends at "
                f"{HEAD_X + head_advance(line):.1f}, past the copy box ({COPY_BOX[2]})"
            )
    start = HEAD_X + head_advance(prefix)
    end = start + head_advance(word.rstrip(",."))
    defs = [
        *gradient(
            "linearGradient",
            f'id="titleWhite" gradientUnits="userSpaceOnUse" x1="{num(HEAD_X)}" y1="0" '
            f'x2="{num(HEAD_X + head_advance(first))}" y2="0"',
            [("0", WHITE, ""), ("1", "#D5ECF8", "")],
        ),
        *gradient(
            "linearGradient",
            f'id="hl" gradientUnits="userSpaceOnUse" x1="{num(start)}" y1="0" '
            f'x2="{num(end)}" y2="0"',
            [("0", CYAN_2, ""), ("0.5", "#F4F7FA", ""), ("1", AMBER, "")],
        ),
        *gradient(
            "linearGradient",
            f'id="titleCyan" gradientUnits="userSpaceOnUse" x1="{num(HEAD_X)}" y1="0" '
            f'x2="{num(HEAD_X + head_advance(second))}" y2="0"',
            [("0", CYAN_2, ""), ("0.55", CYAN, ""), ("1", CYAN_3, "")],
        ),
        *gradient(
            "linearGradient",
            'id="uline" x1="0" y1="0" x2="1" y2="0"',
            [("0", AMBER, "0.35"), ("0.5", AMBER, ""), ("1", AMBER, "0.5")],
        ),
    ]
    span = end - start
    common = (
        f'class="sans" x="{num(HEAD_X)}" font-size="44" font-weight="800" ' 'letter-spacing="-1.3"'
    )
    spans = "".join(
        f'<tspan fill="url(#{fill})">{esc(text)}</tspan>'
        for text, fill in ((prefix, "titleWhite"), (word, "hl"), (suffix, "titleWhite"))
        if text
    )
    els = [
        f'  <text {common} y="{num(HEAD_BASES[0])}" xml:space="preserve">{spans}</text>',
        (
            f'  <path d="M{num(start + 2)} 172.5q{num(span * 0.5)} -6.5 {num(span - 6)} -1.5" '
            'fill="none" stroke="url(#uline)" stroke-width="2.6" stroke-linecap="round" />'
        ),
        (
            f'  <text {common} y="{num(HEAD_BASES[1])}" fill="url(#titleCyan)">'
            f"{esc(second)}</text>"
        ),
    ]
    return defs, els


def body(lines: list[Segments]) -> list[str]:
    """The body copy, one tspan per line, after checking each line fits the column."""
    for line in lines:
        width = segments_width(line)
        if COPY_X + width > COPY_RIGHT:
            text = "".join(t for t, _ in line)
            raise SystemExit(f"the body line {text!r} is {width:.1f}px, wider than the column")
    out = [
        f'  <text class="sans" font-size="{num(BODY_SIZE)}" fill="{INK_2}" xml:space="preserve">'
    ]
    for i, segments in enumerate(lines):
        spans = "".join(
            (
                f'<tspan class="mono" font-size="{num(BODY_MONO)}" fill="{CYAN_2}">'
                f"{esc(text)}</tspan>"
                if mono
                else esc(text)
            )
            for text, mono in segments
        )
        out.append(f'    <tspan x="{num(COPY_X)}" y="{num(BODY_BASES[i])}">{spans}</tspan>')
    out.append("  </text>")
    return out


def meta_row(labels: list[str]) -> str:
    """The mono verbs under the body, with an amber dot between each pair."""
    x = COPY_X
    parts = []
    for i, label in enumerate(labels):
        if i:
            parts.append(f'<circle cx="{num(x + 9)}" cy="318.3" r="2.1" fill="{AMBER}" />')
            x += 19
        parts.append(f'<text x="{num(x)}" y="{num(META_Y)}">{esc(label)}</text>')
        x += mono_width(len(label), META_SIZE, 1.5)
    if x > COPY_RIGHT:
        raise SystemExit("the meta row is wider than the column")
    return (
        f'  <g class="mono" font-size="{num(META_SIZE)}" letter-spacing="1.5" fill="{INK_3}">'
        f"{''.join(parts)}</g>"
    )


def copy_right() -> float:
    """Where the copy column's widest line ends."""
    prefix, word, suffix, second = HEADLINE
    return max(
        HEAD_X + head_advance(prefix + word + suffix),
        HEAD_X + head_advance(second),
        *(COPY_X + segments_width(line) for line in BODY),
        94 + sans_width(SUBLINE, 12, 400),
    )


# What the scene reads from the repo


def usage_text() -> str:
    """`cctx help`'s text, from internal/cli/main.go."""
    match = re.search(r"const usageText = `(.*?)`", MAIN_GO.read_text(encoding="utf-8"), re.DOTALL)
    if not match:
        raise SystemExit(f"{MAIN_GO.name} no longer holds the usage text")
    return match.group(1)


@functools.cache
def usage_forms() -> list[list[str]]:
    """Every command form `cctx help` lists, as words, with its optional parts left out and
    each spelling of an option (`-c, --current`) as a form of its own."""
    word = r"(?:[a-z-][\w-]*,?|[A-Z]+\b|\[[^\]]*\])"
    forms = []
    for match in re.finditer(rf"^  (cctx(?: {word})*)", usage_text(), re.MULTILINE):
        words = re.sub(r"\s*\[[^\]]*\]", "", match.group(1)).split()
        spellings = [w.rstrip(",") for w in words if w.endswith(",")]
        if spellings:
            last = words.index(spellings[-1] + ",") + 1
            for spelling in [*spellings, words[last]]:
                forms.append([words[0], spelling])
        else:
            forms.append(words)
    if len(forms) < 10:
        raise SystemExit(f"only {len(forms)} command forms found in `cctx help`")
    return forms


@functools.cache
def name_rules() -> tuple[re.Pattern[str], tuple[str, ...]]:
    """The pattern a profile name must match and the names cctx keeps for its commands."""
    text = PROFILES_GO.read_text(encoding="utf-8")
    pattern = re.search(r"namePattern = regexp\.MustCompile\(`([^`]+)`\)", text)
    reserved = re.search(r"var Reserved = \[\]string\{([^}]*)\}", text)
    if not pattern or not reserved:
        raise SystemExit(f"{PROFILES_GO.name} no longer defines namePattern and Reserved")
    return re.compile(pattern.group(1)), tuple(re.findall(r'"([^"]+)"', reserved.group(1)))


def valid_name(name: str) -> bool:
    """Whether cctx accepts `name` for a profile."""
    pattern, reserved = name_rules()
    return bool(pattern.fullmatch(name)) and name not in reserved


def command_form(command: str) -> list[str] | None:
    """The form `cctx help` lists that `command` is, with NAME and PROFILE standing for a
    profile name cctx accepts."""
    words = command.split()
    for form in usage_forms():
        if len(form) == len(words) and all(
            w == f or (f in ("NAME", "PROFILE") and valid_name(w)) for w, f in zip(words, form)
        ):
            return form
    return None


def profiles_root() -> str:
    """Where cctx keeps profiles by default, as `cctx help` writes it, checked against how
    profiles.go builds it: ~/.claude, then profiles."""
    text = PROFILES_GO.read_text(encoding="utf-8")
    if 'filepath.Join(home, ".claude")' not in text or 'filepath.Join(dir, "profiles")' not in text:
        raise SystemExit(f"{PROFILES_GO.name} no longer keeps profiles in ~/.claude/profiles")
    match = re.search(r"\(default (~/[^)]+)\)", usage_text())
    if not match or match.group(1) != "~/.claude/profiles":
        raise SystemExit("`cctx help` no longer gives ~/.claude/profiles as the default folder")
    return match.group(1)


def prompt_format() -> str:
    """The prompt segment cctx_ps1 prints for a profile, from internal/shell/shell.go: its
    uncoloured form, which zsh and bash each print."""
    found = re.findall(
        r"printf '(\(claude:%s\)) ' \"\$\{__cctx_name\}\"", SHELL_GO.read_text(encoding="utf-8")
    )
    if len(found) != 2:
        raise SystemExit(f"{SHELL_GO.name}'s cctx_ps1 no longer prints (claude:NAME)")
    return found[0]


def switch_message() -> str:
    """What a switch prints after its tick, from internal/cli/switch.go, with %s for the
    profile's name. `cctx -` goes back through the same switch, so it prints the same."""
    text = SWITCH_GO.read_text(encoding="utf-8")
    found = re.findall(
        r'Fprintf\(a\.stderr, "%s (Switched to profile \\"%s\\"\.)\\n", a\.tick\(\), a\.paint\(name,',
        text,
    )
    ticked = f'a.paint("{TICK}", "32"' in text
    if len(found) != 1 or not ticked or "return a.switchTo(previous)" not in text:
        raise SystemExit(f"{SWITCH_GO.name} no longer prints one ticked message for every switch")
    return found[0].replace('\\"', '"')


PROFILES_ROOT = profiles_root()
SWITCHED = switch_message()
PROMPT_FMT = prompt_format()
CLAUDE_HOME = PROFILES_ROOT.rsplit("/", 1)[0]  # ~/.claude: no profile
CAP = 0.73  # JetBrains Mono's cap height, in em


def copy_matches() -> list[str]:
    """The repo still says what the copy says."""
    problems = []
    for text, mono in (seg for line in BODY for seg in line):
        if mono and not command_form(text):
            problems.append(f"the body's `{text}` isn't a command `cctx help` lists")
    for verb, words in (
        ("NEW", "cctx new NAME"),
        ("SWITCH", "cctx NAME"),
        ("PULL", "cctx pull"),
        ("MIGRATE", "cctx migrate TO"),
    ):
        if verb not in META or words.split() not in usage_forms():
            problems.append(f"`cctx help` no longer lists {words}")
    readme = README.read_text(encoding="utf-8")
    for phrase in (
        "one terminal at a time",
        "keeps its own login, memory",
        "can also carry rules",
        "Switches this terminal to the profile",
        "two terminals can sit on two different profiles at once",
        "Claude Code's own `~/.claude`",
    ):
        if phrase not in readme:
            problems.append(f"README.md no longer says {phrase!r}: check the copy")
    return problems


# Timelines

Hold = tuple[float, float, float]  # from, to (seconds of the loop), the value held between


@dataclass(frozen=True)
class Timeline:
    """A scene's loop: its length, the rest frame, and the dip that hides the reset.

    The rest frame is the moment every element's own paint shows, so that with the
    animations off the scene rests on it. At the dip the scene fades out, everything goes
    back to how the loop starts, and it fades in.
    """

    loop: float
    rest: float
    dip_out: tuple[float, float]
    reset: float
    dip_in: tuple[float, float]
    hold: float = 1.0  # the last change finishes at least this long before the dip

    def holds_from(self, start: float, changes: list[tuple[float, float, float]]) -> list[Hold]:
        """Holds from `start` through each change (when, to what, over how long), easing
        linearly into each, then back to `start` at the reset while the scene is dipped."""
        holds: list[Hold] = []
        at, value = 0.0, start
        for when, to, over in [*sorted(changes), (self.reset, start, 0.02)]:
            holds.append((at, when, value))
            at, value = when + over, to
        holds.append((at, self.loop, value))
        return holds

    def dip(self) -> Track:
        """The whole scene's opacity: out, and back in once the reset has happened."""
        return Track(
            (
                (0.0, self.dip_out[0], 1.0),
                (self.dip_out[1], self.dip_in[0], 0.0),
                (self.dip_in[1], self.loop, 1.0),
            ),
            opacity,
        )


def value_at(holds: tuple[Hold, ...], t: float) -> float:
    """The value at time t: a hold's, or eased between two."""
    for (a, b, v), (c, _, w) in zip(holds, [*holds[1:], holds[-1]]):
        if a <= t <= b:
            return v
        if b < t < c:
            return v + (w - v) * (t - b) / (c - b)
    raise SystemExit(f"{t}s isn't in the loop")


def in_hold(holds: tuple[Hold, ...], t: float, margin: float) -> bool:
    """Whether t, give or take margin, falls inside one hold."""
    return any(a <= t - margin and t + margin <= b for a, b, _ in holds)


@dataclass(frozen=True)
class Track:
    """One animated property: its holds, how a value is written, and whether the rest
    frame may fall while it eases."""

    holds: tuple[Hold, ...]
    decl: Callable[[float], str]
    eases_at_rest: bool = False


def opacity(value: float) -> str:
    """An opacity declaration."""
    return f"opacity:{num(value)}"


def keyframes(name: str, track: Track, loop: float) -> str:
    """A track's keyframes, and the class `name` that runs them once a loop."""
    frames = "".join(
        (
            f"{pct(a / loop)},{pct(b / loop)}{{{track.decl(v)}}}"
            if b > a
            else f"{pct(a / loop)}{{{track.decl(v)}}}"
        )
        for a, b, v in track.holds
    )
    return f"@keyframes {name}{{{frames}}}.{name}{{animation:{name} {loop:g}s linear infinite}}"


# Checking the layout

SHAPE_GAP = 16.0  # between shapes in different groups
LABEL_GAP = 12.0  # a label from a shape in another group
LABEL_PAIR = 16.0  # between two labels in different groups
INNER_GAP = 2.0  # parts drawn together never touch
SCENE_GAP = 40.0  # from the copy box's right edge to anything in the scene
CARD_GAP = 28.0  # the same on the social card, where copy and scene scale apart
FRAME = (14.0, 14.0, 1186.0, 386.0)  # everything stays inside this


@dataclass(frozen=True)
class Label:
    """A line of mono text in the scene: where it sits and how it's set."""

    text: str
    x: float
    y: float  # its baseline
    size: float
    anchor: str = "start"  # where x falls along the text: start, middle or end

    @property
    def width(self) -> float:
        """The text's advance."""
        return mono_width(len(self.text), self.size)

    @property
    def box(self) -> Box:
        """Its advance across, and its ink from the highest glyph to the lowest."""
        top, drop = mono_ink(self.text)
        x0 = self.x - {"start": 0.0, "middle": 0.5, "end": 1.0}[self.anchor] * self.width
        return (x0, self.y - top * self.size, x0 + self.width, self.y + drop * self.size)

    def svg(self, paint: str) -> str:
        """The text element, painted with the given attributes."""
        anchor = "" if self.anchor == "start" else f' text-anchor="{self.anchor}"'
        return (
            f'<text class="mono" x="{num(self.x)}" y="{num(self.y)}" '
            f'font-size="{num(self.size)}"{anchor} {paint}>{esc(self.text)}</text>'
        )


@dataclass
class Part:
    """Something the scene draws, as the box the layout checker tests."""

    name: str
    box: Box
    group: str  # parts in one group are drawn together, a fixed distance apart
    label: bool = False
    shows: frozenset[str] = frozenset()  # the states it's shown in; empty for all of them


Clearances = dict[str, float]  # the tightest clearance seen for each pair


def note(stats: Clearances, key: str, value: float) -> None:
    """Keep the smallest clearance seen for key."""
    stats[key] = min(stats.get(key, math.inf), value)


def gap_needed(a: Part, b: Part) -> float:
    """How far apart two parts must be."""
    if a.group == b.group:
        return INNER_GAP
    if a.label and b.label:
        return LABEL_PAIR
    if a.label or b.label:
        return LABEL_GAP
    return SHAPE_GAP


def part_gaps(parts: list[Part], stats: Clearances) -> list[str]:
    """Pairs of parts closer than gap_needed() allows."""
    problems = []
    for i, a in enumerate(parts):
        for b in parts[i + 1 :]:
            if a.shows and b.shows and not a.shows & b.shows:
                continue
            d = box_gap(a.box, b.box)
            if a.group != b.group:
                note(stats, f"{a.name} / {b.name}", d)
            if d < gap_needed(a, b):
                problems.append(f"{a.name} and {b.name} are {d:.1f}px apart")
    return problems


def frame_fit(parts: list[Part], stats: Clearances) -> list[str]:
    """Parts outside FRAME, or too close to the copy column, here or on the social card."""
    problems = []
    for part in parts:
        x0, y0, x1, y1 = part.box
        if x0 < FRAME[0] or y0 < FRAME[1] or x1 > FRAME[2] or y1 > FRAME[3]:
            problems.append(f"{part.name} leaves the frame")
        note(stats, f"copy box / {part.name}", x0 - COPY_BOX[2])
        if x0 - COPY_BOX[2] < SCENE_GAP:
            problems.append(f"{part.name} is {x0 - COPY_BOX[2]:.1f}px from the copy")
        for width, height in CARD_SIZES:
            (s_copy, copy_x, _), (s_scene, scene_x, _) = card_layout(width, height)
            gap = scene_x + s_scene * x0 - (copy_x + s_copy * copy_right())
            note(stats, f"{width}x{height} card copy / {part.name}", gap)
            if gap < CARD_GAP:
                problems.append(f"{part.name} is {gap:.1f}px from the copy on the {width}px card")
    return problems


# The scene: the profiles as a stack of dotted plates with ~/.claude at the bottom, and a
# terminal's last three lines beside it. Times are seconds of the loop.


@dataclass(frozen=True)
class Profile:
    """Where a terminal can point Claude Code: a profile, or no profile."""

    key: str  # names its CSS classes
    name: str  # the profile's name, or "" for no profile
    colour: str

    @property
    def label(self) -> str:
        """What its plate is called."""
        return self.name or CLAUDE_HOME

    @property
    def prompt(self) -> str:
        """The prompt segment cctx_ps1 prints for it: nothing for no profile."""
        return PROMPT_FMT % self.name if self.name else ""


WORK = Profile("w", "work", AMBER)
PERSONAL = Profile("p", "personal", CYAN)
NONE = Profile("n", "", SLATE)
ORDER = (WORK, PERSONAL, NONE)  # the stack, top to bottom


@dataclass(frozen=True)
class Switch:
    """A command the terminal types, when it starts typing it, and the profile it moves to."""

    command: str
    at: float
    to: Profile


@dataclass(frozen=True)
class Terminal:
    """The terminal: where it's working, the profile it starts on, and its switches."""

    cwd: str
    start: Profile
    switches: tuple[Switch, ...]

    def on(self) -> list[Profile]:
        """Every profile it's on in the loop, in order, the first one each time."""
        seen = [self.start]
        for switch in self.switches:
            if switch.to not in seen:
                seen.append(switch.to)
        return seen

    def before(self, n: int) -> Profile:
        """The profile it's on when it types its n-th switch."""
        return self.switches[n - 1].to if n else self.start


TERMINAL = Terminal(
    "~/code/blog",
    WORK,
    (Switch("cctx personal", 1.1, PERSONAL), Switch("cctx -", 5.3, WORK)),
)
# Parts and plates the checker tests are visible in some of these: one plate out, or, while a
# switch is moving them, every plate in.
MOVING = "-"
STATES = frozenset({*(p.key for p in TERMINAL.on()), MOVING})


def scene_truth() -> list[str]:
    """The terminal's commands are ones `cctx help` lists, with profile names cctx accepts,
    and `cctx -` goes back to the profile it was on before."""
    problems = []
    for n, switch in enumerate(TERMINAL.switches):
        form = command_form(switch.command)
        if not form:
            problems.append(f"`{switch.command}` isn't a command `cctx help` lists")
        elif form == ["cctx", "-"]:
            previous = TERMINAL.before(n - 1) if n else None
            if switch.to != previous:
                problems.append(f"`cctx -` doesn't go back to {previous}")
        elif form != ["cctx", "NAME"] or switch.to.name != switch.command.split()[1]:
            problems.append(f"`{switch.command}` doesn't switch to {switch.to.label}")
    for profile in ORDER:
        if profile.name and not valid_name(profile.name):
            problems.append(f"{profile.name} isn't a name cctx accepts for a profile")
    return problems


def slide(dx: float, dy: float) -> Callable[[float], str]:
    """A move of up to (dx, dy) px, as a share of it."""

    def decl(value: float) -> str:
        return f"transform:translate({num(dx * value)}px,{num(dy * value)}px)"

    return decl


def shift_x(step: float) -> Callable[[float], str]:
    """A move right by `value` steps of `step` px."""

    def decl(value: float) -> str:
        return f"transform:translateX({num(step * value)}px)"

    return decl


def shift_y(step: float) -> Callable[[float], str]:
    """A move up by `value` steps of `step` px."""

    def decl(value: float) -> str:
        return f"transform:translateY({num(-step * value)}px)"

    return decl


class Stack:
    """The plates, their names and pins, and the terminal: where each sits, how each moves
    over the loop, and how each is drawn."""

    timeline = Timeline(loop=10.0, rest=3.9, dip_out=(8.7, 9.1), reset=9.15, dip_in=(9.2, 9.6))

    # Each plate is a rounded square SIDE units across on its own plane, drawn in isometric
    # projection: a unit along the plane's u axis goes (KX, KY) on screen, along v (-KX, KY).
    CX, TOP_Y, STEP = 1000.0, 98.0, 82.0
    SIDE, CORNER, DEPTH = 164.0, 18.0, 12.0
    KX, KY = 0.866, 0.45
    SLIDE = 46.0  # how far along v the active plate slides out, in plane units
    DOT_PITCH = 10.0
    CHIP_H, CHIP_SIZE, LEADER = 20.0, 10.5, 22.0
    KEEPS = ("login", "memory", "rules")
    PIN_UV = ((-76.0, 26.0), (0.0, 26.0), (76.0, 26.0))  # where the pins stand on a plate
    PIN_RISE, PIN_H, PIN_SIZE, PIN_PAD = 20.0, 19.0, 12.0, 14.0
    # The terminal: its last three lines in a box, left of the stack's foot.
    TERM_X, TERM_Y, TERM_SIZE, TERM_LINE, TERM_PAD = 600.0, 302.0, 10.0, 17.0, 12.0
    TERM_ROWS = 3
    CHAR_T = 0.065  # a typed character
    ENTER_AFTER = 0.3  # Enter is pressed this long after the last character
    MOVE_AFTER = 0.15  # the plates start to move this long after Enter
    MOVE = 0.5

    # Geometry

    def centre(self, profile: Profile, out: bool = False) -> Point:
        y = self.TOP_Y + ORDER.index(profile) * self.STEP
        if out:
            return self.CX - self.SLIDE * self.KX, y + self.SLIDE * self.KY
        return self.CX, y

    def at(self, profile: Profile, u: float, v: float, out: bool = False) -> Point:
        """A point on a plate's plane, on screen."""
        cx, cy = self.centre(profile, out)
        return cx + (u - v) * self.KX, cy + (u + v) * self.KY

    def matrix(self, profile: Profile, drop: float = 0.0) -> str:
        cx, cy = self.centre(profile)
        k = (self.KX, self.KY, -self.KX, self.KY, cx, cy + drop)
        return f"matrix({' '.join(num(v) for v in k)})"

    def outline(self, profile: Profile, out: bool = False) -> list[Point]:
        """The plate's top face's outline on screen, round its rounded corners."""
        half, r = self.SIDE / 2, self.CORNER
        points = []
        for cu, cv, start in ((1, 1, 0), (-1, 1, 90), (-1, -1, 180), (1, -1, 270)):
            for n in range(13):
                a = math.radians(start + 90 * n / 12)
                u = cu * (half - r) + r * math.cos(a)
                v = cv * (half - r) + r * math.sin(a)
                points.append(self.at(profile, u, v, out))
        return points

    def silhouette(self, profile: Profile, out: bool = False) -> list[Point]:
        """The whole plate's outline, its top face and the same face DEPTH below, sampled at
        least every 2px."""
        face = self.outline(profile, out)
        dense = []
        for a, b in zip(face, face[1:] + face[:1]):
            steps = max(1, math.ceil(math.dist(a, b) / 2))
            dense += [
                (a[0] + (b[0] - a[0]) * n / steps, a[1] + (b[1] - a[1]) * n / steps)
                for n in range(steps)
            ]
        return dense + [(x, y + self.DEPTH) for x, y in dense]

    @staticmethod
    def positions(profile: Profile) -> list[tuple[bool, frozenset[str]]]:
        """Where a plate can be, out or in, and the states it's there in."""
        if profile not in TERMINAL.on():
            return [(False, STATES)]
        return [(True, frozenset({profile.key})), (False, STATES - {profile.key})]

    def chip_box(self, profile: Profile, out: bool = False) -> Box:
        """A plate's name, in a chip left of its left corner."""
        x = min(x for x, _ in self.outline(profile, out)) - self.LEADER
        _, y = self.centre(profile, out)
        width = mono_width(len(profile.label), self.CHIP_SIZE) + 16
        return (x - width, y - self.CHIP_H / 2, x, y + self.CHIP_H / 2)

    def pins(self, profile: Profile) -> list[tuple[Point, Box, str]]:
        """What a plate keeps, each on a pin standing on the plate when it's out: the pin's
        foot, its label's box and the label."""
        out = []
        for (u, v), text in zip(self.PIN_UV, self.KEEPS):
            x, y = self.at(profile, u, v, out=True)
            width = mono_width(len(text), self.PIN_SIZE) + self.PIN_PAD
            top = y - self.PIN_RISE - self.PIN_H
            out.append(((x, y), (x - width / 2, top, x + width / 2, top + self.PIN_H), text))
        return out

    # The terminal

    def term_lines(self) -> list[list[tuple[str, str, bool]]]:
        """Every line the terminal shows in the loop, as runs of (text, colour, typed): the
        last command before the loop and what it printed, then each switch's prompt, its
        command typed and what it printed, then the prompt the loop ends on, which is the one
        it starts on."""
        last = len(TERMINAL.switches) - 1
        lines = [
            self.prompt_runs(TERMINAL.before(last))
            + [(TERMINAL.switches[last].command, INK, False)],
            self.switched_runs(TERMINAL.switches[last].to),
        ]
        for n, switch in enumerate(TERMINAL.switches):
            lines.append(self.prompt_runs(TERMINAL.before(n)) + [(switch.command, INK, True)])
            lines.append(self.switched_runs(switch.to))
        lines.append(self.prompt_runs(TERMINAL.switches[last].to))
        return lines

    @staticmethod
    def switched_runs(profile: Profile) -> list[tuple[str, str, bool]]:
        """What a switch prints: the tick, then the message with the name in its colour."""
        before, after = SWITCHED.split("%s")
        return [
            (TICK, GREEN, False),
            (" " + before, INK_2, False),
            (profile.name, profile.colour, False),
            (after, INK_2, False),
        ]

    @staticmethod
    def prompt_runs(profile: Profile) -> list[tuple[str, str, bool]]:
        segment = [(profile.prompt + " ", profile.colour, False)] if profile.prompt else []
        return [*segment, (f"{TERMINAL.cwd} $ ", INK_3, False)]

    def term_box(self) -> Box:
        cw = mono_width(1, self.TERM_SIZE)
        longest = max(sum(len(t) for t, _, _ in line) for line in self.term_lines())
        width = longest * cw + cw + 2 * self.TERM_PAD  # room for the cursor
        height = (
            2 * self.TERM_PAD
            + CAP * self.TERM_SIZE
            + (self.TERM_ROWS - 1) * self.TERM_LINE
            + 0.25 * self.TERM_SIZE
        )
        return (self.TERM_X, self.TERM_Y, self.TERM_X + width, self.TERM_Y + height)

    def typing(self, switch: Switch) -> tuple[float, float]:
        """When a command's typing starts, and when Enter is pressed."""
        return switch.at, switch.at + len(switch.command) * self.CHAR_T + self.ENTER_AFTER

    def plate_changes(self, profile: Profile) -> dict[str, list[tuple[float, float, float]]]:
        """How a plate slides, lights and shows its pins at each switch, as (when, to what,
        over how long). The pins go before the plate slides back under the one above, and
        come once it's out."""
        changes: dict[str, list[tuple[float, float, float]]] = {"o": [], "l": [], "q": []}
        for n, switch in enumerate(TERMINAL.switches):
            at = self.typing(switch)[1] + self.MOVE_AFTER
            current = TERMINAL.before(n)
            if current == profile and switch.to != profile:
                changes["q"].append((at, 0.0, 0.2))
                changes["l"].append((at, 0.0, 0.4))
                changes["o"].append((at + 0.15, 0.0, self.MOVE))
            elif current != profile and switch.to == profile:
                out = at + 0.27
                changes["o"].append((out, 1.0, self.MOVE))
                changes["l"].append((out + 0.2, 1.0, 0.4))
                changes["q"].append((out + self.MOVE, 1.0, 0.3))
        return changes

    # The checker

    def parts(self) -> list[Part]:
        """Everything the checker tests besides the plates: the terminal, the plates' names
        wherever their plates can be, and the pins on each plate that moves."""
        parts = [Part("terminal", self.term_box(), "terminal")]
        for profile in ORDER:
            for out, states in self.positions(profile):
                parts.append(
                    Part(
                        f"{profile.label}{' out' if out else ''}",
                        self.chip_box(profile, out),
                        f"{profile.key} chip",
                        label=True,
                        shows=states,
                    )
                )
                if out:
                    parts += [
                        Part(
                            f"{profile.key} {text}", box, f"{profile.key} pin {text}", True, states
                        )
                        for _, box, text in self.pins(profile)
                    ]
        return parts

    def shapes(self) -> list[Box]:
        """The plates' boxes, in and out: no star goes behind them, and they stay inside the
        frame and clear of the copy."""
        boxes = []
        for profile in ORDER:
            for out, _ in self.positions(profile):
                xs, ys = zip(*self.silhouette(profile, out))
                boxes.append((min(xs), min(ys), max(xs), max(ys)))
        return boxes

    def fit(self) -> list[str]:
        """The plates keep clear of the terminal and of the other plates' names, and each pin
        stands on its plate's top face, where the plate above doesn't hide it."""
        problems = []
        others = [part for part in self.parts() if " pin " not in part.group]
        for profile in ORDER:
            for out, states in self.positions(profile):
                shape = self.silhouette(profile, out)
                for part in others:
                    if part.group.startswith(profile.key) or not states & part.shows:
                        continue
                    d = (
                        0.0
                        if inside(shape, part.box)
                        else min(box_distance(part.box, p) for p in shape)
                    )
                    if d < (LABEL_GAP if part.label else SHAPE_GAP):
                        problems.append(
                            f"the {profile.label} plate runs {d:.1f}px from {part.name}"
                        )
        for profile in TERMINAL.on():
            face = self.outline(profile, out=True)
            index = ORDER.index(profile)
            above = self.silhouette(ORDER[index - 1]) if index else []
            for foot, box, text in self.pins(profile):
                if not inside(face, (*foot, *foot)):
                    problems.append(f"the {text} pin doesn't stand on the {profile.label} plate")
                corners = [(box[0], box[1]), (box[2], box[1]), (box[0], box[3]), (box[2], box[3])]
                if above and any(inside(above, (*c, *c)) for c in [*corners, foot]):
                    problems.append(f"the plate above hides the {profile.label} plate's {text} pin")
        return problems + scene_truth()

    # Timeline

    @functools.cached_property
    def tracks(self) -> dict[str, Track]:
        """Every animated property, by its class: the plates, the terminal and the dip."""
        tl = self.timeline
        tracks: dict[str, Track] = {}
        dx, dy = -self.SLIDE * self.KX, self.SLIDE * self.KY
        for profile in TERMINAL.on():
            start = 1.0 if profile == TERMINAL.start else 0.0
            for kind, changes in self.plate_changes(profile).items():
                decl = slide(dx, dy) if kind == "o" else opacity
                tracks[f"{kind}{profile.key}"] = Track(tuple(tl.holds_from(start, changes)), decl)
        lines = self.term_lines()
        cw = mono_width(1, self.TERM_SIZE)
        scroll, cursor = [], []
        prompt_len = [sum(len(t) for t, _, typed in line if not typed) for line in lines]
        # Each Enter scrolls two lines: what the command printed, and the next prompt.
        prompts = [self.TERM_ROWS - 1 + 2 * n for n in range(len(TERMINAL.switches) + 1)]
        for n, switch in enumerate(TERMINAL.switches):
            start, enter = self.typing(switch)
            for i, char in enumerate(switch.command):
                if char != " ":
                    tracks[f"y{n}_{i}"] = Track(
                        tuple(tl.holds_from(0.0, [(start + i * self.CHAR_T, 1.0, 0.02)])), opacity
                    )
                cursor.append((start + i * self.CHAR_T, prompt_len[prompts[n]] + i + 1, 0.02))
            scroll.append((enter, 2 * (n + 1), 0.22))
            cursor.append((enter, prompt_len[prompts[n + 1]], 0.02))
        tracks["sc"] = Track(tuple(tl.holds_from(0.0, scroll)), shift_y(self.TERM_LINE))
        tracks["cu"] = Track(tuple(tl.holds_from(prompt_len[prompts[0]], cursor)), shift_x(cw))
        tracks["dp"] = tl.dip()
        return tracks

    def rest(self, name: str) -> float:
        """A track's value in the rest frame."""
        return value_at(self.tracks[name].holds, self.timeline.rest)

    def styled(self, cls: str, extra: str = "") -> str:
        """A class attribute, with the rest frame's paint for the track it runs."""
        track, value = self.tracks[cls], self.rest(cls)
        if track.decl is opacity:
            paint = f' opacity="{num(value)}"' if value != 1 else ""
        else:
            paint = f' style="{track.decl(value)}"'
        return f'class="{cls}{(" " + extra) if extra else ""}"{paint}'

    def changes_end(self) -> float:
        """When the loop's last change finishes: the latest any track settles before the
        reset, which every track but the dip ends on."""
        return max(track.holds[-2][0] for name, track in self.tracks.items() if name != "dp")

    def timeline_fits(self) -> list[str]:
        """Every change finishes before the dip, the reset falls while the scene is dipped,
        and the rest frame falls inside a hold of every track."""
        tl = self.timeline
        problems = []
        if self.changes_end() + tl.hold > tl.dip_out[0]:
            problems.append(
                f"the last change ends at {self.changes_end():.2f}s, too near the dip at "
                f"{tl.dip_out[0]}s"
            )
        if not tl.dip_out[1] < tl.reset < tl.dip_in[0]:
            problems.append("the reset doesn't fall while the scene is dipped")
        for name, track in self.tracks.items():
            if not in_hold(track.holds, tl.rest, 0.0):
                problems.append(f"the rest frame at {tl.rest}s falls while {name} changes")
        return problems

    def report(self) -> list[str]:
        """What --check prints about the loop."""
        out = []
        for switch in TERMINAL.switches:
            start, enter = self.typing(switch)
            out.append(f"  {start:5.2f}  types {switch.command}, Enter at {enter:.2f}")
        return out

    # Drawing

    def css(self) -> str:
        """Every animation in the scene: the cursor's blink, then the timeline's tracks."""
        loop = self.timeline.loop
        return (
            ".cb{animation:cb 1.1s step-end infinite}@keyframes cb{0%{opacity:1}50%{opacity:0}}"
            + "".join(keyframes(name, track, loop) for name, track in self.tracks.items())
        )

    def defs(self) -> list[str]:
        """The dot patterns, glows and gradients, and the terminal's clip."""
        defs = []
        half = self.DOT_PITCH / 2
        for key, colour, r in (("n", INK_3, 1.0), *((p.key, p.colour, 1.25) for p in ORDER)):
            defs.append(
                f'    <pattern id="dots{key}" x="{num(-half)}" y="{num(-half)}" '
                f'width="{num(self.DOT_PITCH)}" height="{num(self.DOT_PITCH)}" '
                f'patternUnits="userSpaceOnUse"><circle cx="{num(half)}" cy="{num(half)}" '
                f'r="{num(r)}" fill="{colour}" /></pattern>'
            )
        for profile in ORDER:
            defs += gradient(
                "radialGradient",
                f'id="glow{profile.key}" cx="0.5" cy="0.5" r="0.5"',
                [("0", profile.colour, "0.3"), ("1", profile.colour, "0")],
            )
        defs += gradient(
            "linearGradient",
            'id="face" x1="0" y1="0" x2="1" y2="1"',
            [("0", "#0F1D31", ""), ("1", "#0A1423", "")],
        )
        # Dots fade towards the back of a plate, which reads as depth.
        defs += gradient(
            "linearGradient",
            'id="shade" x1="0" y1="0" x2="1" y2="1"',
            [("0", "#0A1423", "0.85"), ("0.6", "#0A1423", "0.2"), ("1", "#0A1423", "0")],
        )
        defs += gradient(
            "linearGradient",
            'id="side" x1="0" y1="0" x2="0" y2="1"',
            [("0", "#0C1729", ""), ("1", "#070D18", "")],
        )
        defs += gradient(
            "radialGradient",
            'id="haze" cx="0.5" cy="0.5" r="0.5"',
            [("0", CYAN_3, "0.18"), ("1", CYAN_3, "0")],
        )
        # Exactly the lines showing, so the ones scrolled past and still to come stay hidden.
        x0, y0, x1, _ = self.term_box()
        first = y0 + self.TERM_PAD + CAP * self.TERM_SIZE
        top = first - 0.8 * self.TERM_SIZE - 1
        bottom = first + (self.TERM_ROWS - 1) * self.TERM_LINE + 0.3 * self.TERM_SIZE + 1
        defs.append(
            f'    <clipPath id="termClip"><rect x="{num(x0)}" y="{num(top)}" '
            f'width="{num(x1 - x0)}" height="{num(bottom - top)}" /></clipPath>'
        )
        return defs

    def plate_el(self, profile: Profile) -> str:
        """A plate: its glow when lit, its side, its dotted face, its edge, its name, and
        what it keeps on pins."""
        half = self.SIDE / 2
        cx, cy = self.centre(profile)
        face = (
            f'x="{num(-half)}" y="{num(-half)}" width="{num(self.SIDE)}" height="{num(self.SIDE)}" '
            f'rx="{num(self.CORNER)}"'
        )
        flat = f'transform="{self.matrix(profile)}"'
        thin = 'vector-effect="non-scaling-stroke"'
        xs = [x for x, _ in self.outline(profile)]
        side = (
            f'<rect {face} transform="{self.matrix(profile, self.DEPTH)}" '
            f'fill="url(#side)" stroke="{TILE_EDGE}" stroke-width="1" {thin} />'
            f'<rect x="{num(min(xs))}" y="{num(cy)}" width="{num(max(xs) - min(xs))}" '
            f'height="{num(self.DEPTH)}" fill="url(#side)" />'
        )
        top = f'<rect {face} {flat} fill="url(#face)" /><rect {face} {flat} fill="url(#dotsn)" />'
        shade = f'<rect {face} {flat} fill="url(#shade)" />'
        edge = f'<rect {face} {flat} fill="none" stroke="{TILE_EDGE}" stroke-width="1.2" {thin} />'
        chip = self.chip_el(profile)
        if profile not in TERMINAL.on():
            return side + top + shade + edge + chip
        lit_face = (
            f'<rect {face} {flat} fill="url(#dots{profile.key})" />'
            f'<rect {face} {flat} fill="none" stroke="{profile.colour}" stroke-opacity="0.85" '
            f'stroke-width="1.4" {thin} />'
        )
        glow = (
            f'<ellipse cx="{num(cx)}" cy="{num(cy + 10)}" rx="{num(half * self.KX * 2 + 30)}" '
            f'ry="{num(half * self.KY * 2 + 30)}" fill="url(#glow{profile.key})" />'
        )
        lit = self.styled(f"l{profile.key}")
        body = (
            f"<g {lit}>{glow}</g>{side}{top}<g {lit}>{lit_face}</g>{shade}{edge}"
            f'<g {self.styled(f"q{profile.key}")}>{self.pins_el(profile)}</g>{chip}'
        )
        return f'<g {self.styled(f"o{profile.key}")}>{body}</g>'

    def chip_el(self, profile: Profile) -> str:
        """A plate's name in a chip, with its leader to the plate's left corner: dim, and lit
        in the profile's colour while the terminal is on it."""
        x0, y0, x1, y1 = self.chip_box(profile)
        _, cy = self.centre(profile)
        corner = min(x for x, _ in self.outline(profile))
        text = Label(
            profile.label, (x0 + x1) / 2, cy + CAP * self.CHIP_SIZE / 2, self.CHIP_SIZE, "middle"
        )

        def drawn_in(colour: str) -> str:
            return (
                f'<path d="M{num(x1)} {num(cy)}H{num(corner - 4)}" stroke="{colour}" '
                'stroke-opacity="0.5" />'
                f'<circle cx="{num(corner - 4)}" cy="{num(cy)}" r="2.2" fill="{colour}" />'
                f'<rect x="{num(x0)}" y="{num(y0)}" width="{num(x1 - x0)}" height="{num(y1 - y0)}" '
                f'rx="4" fill="#0A0F18" stroke="{colour}" stroke-opacity="0.45" />'
                + text.svg(f'fill="{colour}"')
            )

        if profile not in TERMINAL.on():
            return drawn_in(INK_3)
        return (
            drawn_in(INK_3) + f'<g {self.styled(f"l{profile.key}")}>{drawn_in(profile.colour)}</g>'
        )

    def pins_el(self, profile: Profile) -> str:
        """What a plate keeps, each on a pin standing on the plate, drawn where the plate is
        when it's in, since the plate's group moves it out."""
        dx, dy = -self.SLIDE * self.KX, self.SLIDE * self.KY
        out = []
        for (fx, fy), box, text in self.pins(profile):
            fx, fy = fx - dx, fy - dy
            x0, y0, x1, y1 = box[0] - dx, box[1] - dy, box[2] - dx, box[3] - dy
            label = Label(
                text,
                (x0 + x1) / 2,
                (y0 + y1) / 2 + CAP * self.PIN_SIZE / 2,
                self.PIN_SIZE,
                "middle",
            )
            out.append(
                f'<ellipse cx="{num(fx)}" cy="{num(fy)}" rx="3.4" ry="1.8" '
                f'fill="{profile.colour}" />'
                f'<path d="M{num(fx)} {num(fy)}V{num(y1)}" stroke="{profile.colour}" '
                'stroke-opacity="0.6" />'
                f'<rect x="{num(x0)}" y="{num(y0)}" width="{num(x1 - x0)}" height="{num(y1 - y0)}" '
                f'rx="{num(self.PIN_H / 2)}" fill="{TILE}" stroke="{profile.colour}" '
                'stroke-opacity="0.6" />' + label.svg(f'fill="{profile.colour}"')
            )
        return "".join(out)

    def tick_el(self, x: float, y: float, cw: float, colour: str) -> str:
        """A check mark one cell wide, drawn because JetBrains Mono has no ✔."""
        h = CAP * self.TERM_SIZE
        points = [
            (x + 0.12 * cw, y - 0.46 * h),
            (x + 0.4 * cw, y - 0.08 * h),
            (x + 0.9 * cw, y - h),
        ]
        d = "M" + " L".join(f"{num(px)} {num(py)}" for px, py in points)
        return (
            f'<path d="{d}" fill="none" stroke="{colour}" '
            f'stroke-width="{num(self.TERM_SIZE * 0.13)}" stroke-linecap="round" '
            'stroke-linejoin="round" />'
        )

    def term_el(self) -> str:
        """The terminal's last three lines, scrolling at each Enter, with the command typed a
        character at a time and the cursor after it."""
        x0, y0, x1, y1 = self.term_box()
        cw = mono_width(1, self.TERM_SIZE)
        tx = x0 + self.TERM_PAD
        first = y0 + self.TERM_PAD + CAP * self.TERM_SIZE
        rows = []
        typed_lines = 0
        for n, line in enumerate(self.term_lines()):
            y = first + n * self.TERM_LINE
            col = 0
            if any(typed for _, _, typed in line):
                typed_lines += 1
            for text, colour, typed in line:
                if text == TICK:
                    rows.append(self.tick_el(tx + col * cw, y, cw, colour))
                    col += 1
                    continue
                if not typed:
                    rows.append(
                        f'<text class="mono" x="{num(tx + col * cw)}" y="{num(y)}" '
                        f'font-size="{num(self.TERM_SIZE)}" fill="{colour}" '
                        f'xml:space="preserve">{esc(text)}</text>'
                    )
                    col += len(text)
                    continue
                for i, char in enumerate(text):
                    if char != " ":
                        rows.append(
                            f'<text {self.styled(f"y{typed_lines - 1}_{i}", "mono")} '
                            f'x="{num(tx + (col + i) * cw)}" y="{num(y)}" '
                            f'font-size="{num(self.TERM_SIZE)}" fill="{colour}">{esc(char)}</text>'
                        )
                col += len(text)
        cursor_y = first + (self.TERM_ROWS - 1) * self.TERM_LINE - CAP * self.TERM_SIZE - 1.5
        return (
            f'<rect x="{num(x0)}" y="{num(y0)}" width="{num(x1 - x0)}" height="{num(y1 - y0)}" '
            f'rx="8" fill="{TILE}" fill-opacity="0.92" stroke="{TILE_EDGE}" stroke-width="1.2" />'
            f'<g clip-path="url(#termClip)"><g {self.styled("sc")}>{"".join(rows)}</g></g>'
            f'<g {self.styled("cu")}><rect class="cb" x="{num(tx)}" y="{num(cursor_y)}" '
            f'width="{num(cw - 1)}" height="{num(self.TERM_SIZE + 2)}" fill="{AMBER}" '
            'opacity="0.9" /></g>'
        )

    def element(self) -> str:
        """The whole scene, in the dip's group."""
        mid = self.TOP_Y + (len(ORDER) - 1) * self.STEP / 2
        haze = (
            f'<ellipse cx="{num(self.CX - 20)}" cy="{num(mid + 20)}" rx="300" ry="220" '
            'fill="url(#haze)" />'
        )
        plates = "".join(self.plate_el(p) for p in reversed(ORDER))
        return f'<g {self.styled("dp")}>{haze}{plates}{self.term_el()}</g>'

    def desc(self) -> str:
        """What the scene shows, for a screen reader."""
        first, back = TERMINAL.switches
        return (
            f"On the right, a stack of three dotted plates: work at the top, personal under it "
            f"and {CLAUDE_HOME} at the bottom, for no profile. The plate the terminal is on "
            f"slides out of the stack and lights, showing what it keeps: login, memory and "
            f"rules. The terminal in {TERMINAL.cwd} is on work, with {WORK.prompt} in its "
            f"prompt. It types `{first.command}` and cctx prints "
            f"{SWITCHED % first.to.name}; the work plate slides back in, the personal plate "
            f"slides out, and the prompt shows {PERSONAL.prompt}. Later it types "
            f"`{back.command}` and work slides out again."
        )


def inside(shape: list[Point], box: Box) -> bool:
    """Whether the box's middle lies inside the convex hull of the shape."""
    px, py = (box[0] + box[2]) / 2, (box[1] + box[3]) / 2
    hull = convex_hull(shape)
    sides = [
        (bx - ax) * (py - ay) - (by - ay) * (px - ax)
        for (ax, ay), (bx, by) in zip(hull, hull[1:] + hull[:1])
    ]
    return all(s >= 0 for s in sides) or all(s <= 0 for s in sides)


def convex_hull(points: list[Point]) -> list[Point]:
    """The convex hull of the points, anticlockwise on screen (y down)."""
    pts = sorted(set(points))
    if len(pts) < 3:
        return pts

    def cross(o: Point, a: Point, b: Point) -> float:
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])

    lower: list[Point] = []
    for p in pts:
        while len(lower) >= 2 and cross(lower[-2], lower[-1], p) <= 0:
            lower.pop()
        lower.append(p)
    upper: list[Point] = []
    for p in reversed(pts):
        while len(upper) >= 2 and cross(upper[-2], upper[-1], p) <= 0:
            upper.pop()
        upper.append(p)
    return lower[:-1] + upper[:-1]


SCENE = Stack()


def check_layout(report: bool = False) -> None:
    """Stop the build if anything crowds anything else, the timeline doesn't fit, or the
    repo no longer says what the banner says."""
    stats: Clearances = {}
    parts = SCENE.parts()
    problems = (
        part_gaps(parts, stats)
        + frame_fit(parts + [Part("plate", box, "plate") for box in SCENE.shapes()], stats)
        + SCENE.fit()
        + SCENE.timeline_fits()
        + copy_matches()
    )
    if report:
        print("Tightest clearances (px):")
        for key, value in sorted(stats.items(), key=lambda kv: kv[1])[:20]:
            print(f"  {value:7.1f}  {key}")
        print("Parts:")
        for part in parts:
            box = tuple(round(v, 1) for v in part.box)
            print(f"  {part.name:20} {part.group:18} {box}")
        print(f"Read: profiles in {PROFILES_ROOT}, prompt {PROMPT_FMT!r}, message {SWITCHED!r}")
        print("Timeline (s):", *SCENE.report(), sep="\n")
        tl = SCENE.timeline
        print(
            f"Rest frame at {tl.rest}s; last change ends at {SCENE.changes_end():.2f}s; "
            f"dip {tl.dip_out[0]}-{tl.dip_in[1]}s of {tl.loop:g}s"
        )
        print(f"Copy ends at {copy_right():.1f}px")
    if problems:
        found = "\n  ".join(dict.fromkeys(problems))
        raise SystemExit(f"the scene's layout doesn't hold:\n  {found}")


# The space ground: the gradient, the indigo nebula top left, a cyan one bottom right, and a
# seeded starfield with no star behind the copy or near the scene's shapes.
STAR_SEED = 11
STARS = 110
TWINKLING = 16
STAR_CLEAR = 14.0
STAR_RADII = (0.55, 0.6, 0.7, 0.8, 0.9, 1.0, 1.15)


def star_free() -> list[Box]:
    """Where no star goes: the copy, and round every plate and part."""
    return (
        [COPY_BOX]
        + [inflate(box, STAR_CLEAR) for box in SCENE.shapes()]
        + [inflate(part.box, STAR_CLEAR) for part in SCENE.parts()]
    )


def tenth(value: float) -> str:
    """One decimal place, without a trailing .0."""
    text = f"{value:.1f}".removesuffix(".0")
    return "0" if text == "-0" else text


def starfield(free: list[Box]) -> tuple[list[str], list[str]]:
    """The ground's gradient and nebula defs, then its body: the nebulae and the stars."""
    rng = random.Random(STAR_SEED)
    stars = []
    tries = 0
    while len(stars) < STARS and tries < STARS * 50:
        tries += 1
        x, y = rng.uniform(8, 1192), rng.uniform(8, 392)
        if any(x0 <= x <= x1 and y0 <= y <= y1 for x0, y0, x1, y1 in free):
            continue
        stars.append((x, y, rng.choice(STAR_RADII), rng.uniform(0.18, 0.6)))
    if len(stars) < STARS:
        raise SystemExit(f"only {len(stars)} of {STARS} stars found room")
    twinkling = [
        f'<circle class="tw tw{i % 4}" cx="{tenth(x)}" cy="{tenth(y)}" r="{tenth(r + 0.25)}" '
        f'fill="#DDF2FF" opacity="{o + 0.25:.2f}" '
        f'style="animation-delay:-{rng.uniform(0, 6):.1f}s" />'
        for i, (x, y, r, o) in enumerate(stars[:TWINKLING])
    ]
    plain = "".join(
        f'<circle cx="{tenth(x)}" cy="{tenth(y)}" r="{tenth(r)}" opacity="{o:.2f}" />'
        for x, y, r, o in stars[TWINKLING:]
    )
    defs = [
        '    <linearGradient id="spaceBg" x1="0" y1="0" x2="0.35" y2="1">',
        '      <stop offset="0" stop-color="#081020" />',
        f'      <stop offset="0.55" stop-color="{BG}" />',
        '      <stop offset="1" stop-color="#0B1424" />',
        "    </linearGradient>",
        *gradient(
            "radialGradient",
            'id="nebCyan" cx="0.5" cy="0.5" r="0.5"',
            [("0", CYAN_3, "0.34"), ("1", CYAN_3, "0")],
        ),
        *gradient(
            "radialGradient",
            'id="nebIndigo" cx="0.5" cy="0.5" r="0.5"',
            [("0", "#3B4BB8", "0.3"), ("1", "#3B4BB8", "0")],
        ),
    ]
    sky = [
        '    <rect width="1200" height="400" fill="url(#spaceBg)" />',
        '    <ellipse cx="190" cy="-30" rx="520" ry="260" fill="url(#nebIndigo)" />',
        '    <ellipse cx="1000" cy="420" rx="560" ry="300" fill="url(#nebCyan)" opacity="0.5" />',
        f'    <g fill="#CFE6FF">{plain}</g>',
        f"    <g>{''.join(twinkling)}</g>",
    ]
    return defs, sky


def compose_svg() -> str:
    """The whole hero, with __FONT_FACES__ standing where the fonts go."""
    check_layout()
    star_defs, star_body = starfield(star_free())
    head_defs, head_els = headline()
    prefix, word, suffix, second = HEADLINE
    plain = " ".join("".join(t for t, _ in line) for line in BODY)
    title = f"{REPO} (netspeedy/{REPO}) - {prefix}{word}{suffix} {second}"
    lines = [
        (
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 400" width="960" '
            'height="320" role="img" aria-labelledby="title desc">'
        ),
        f'  <title id="title">{esc(title)}</title>',
        f'  <desc id="desc">{esc(plain + " " + SCENE.desc())}</desc>',
        "",
        "  <defs>",
        "    <style>",
        (
            "      /* Inter and JetBrains Mono, SIL Open Font License 1.1, subset to the "
            "glyphs used here. */"
        ),
        "      __FONT_FACES__",
        f"      {FONT_CSS}",
        f"      {TWINKLE_CSS}",
        f"      {SCENE.css()}",
        "      @media (prefers-reduced-motion: reduce){",
        "        *{animation:none !important}",
        "      }",
        "    </style>",
        *star_defs,
        *mark_symbols(),
        *head_defs,
        *SCENE.defs(),
        (
            '    <clipPath id="frame"><rect x="1" y="1" width="1198" height="398" rx="20" />'
            "</clipPath>"
        ),
        "  </defs>",
        "",
        '  <g clip-path="url(#frame)">',
        *star_body,
        f"    {SCENE.element()}",
        "  </g>",
        (
            '  <rect x="0.75" y="0.75" width="1198.5" height="398.5" rx="20" fill="none" '
            'stroke="#1A2638" stroke-width="1.5" />'
        ),
        "",
        "  <!-- Left: the lockup, the headline, the body and the meta row -->",
        *lockup(),
        "",
        *head_els,
        *body(BODY),
        meta_row(META),
        "</svg>",
    ]
    return "\n".join(lines) + "\n"


# Social cards

# Both cards are the hero recomposed and frozen at its rest frame. The website's og:image is
# 1200x630, the size link previews expect, and is only written when the repo has a website.
# The GitHub social preview is 1280x640 and is uploaded by hand under Settings > General >
# Social preview, since GitHub has no API for it.
OG_CARD = ROOT / "website" / "public" / "og-image"
SVG_NS = "http://www.w3.org/2000/svg"
CARD_SIZES = ((1280, 640), (1200, 630))
CHROME_CANDIDATES = (
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
    "google-chrome",
    "chromium",
    "chromium-browser",
)


def card_layout(width: int, height: int) -> tuple[tuple[float, float, float], ...]:
    """How a card places the copy column and the scene: each one's scale and offset."""
    wide = width >= 1280
    s_copy, s_scene = (1.16, 1.04) if wide else (1.06, 0.98)
    margin = 60 if wide else 56
    copy = (s_copy, margin - 46 * s_copy, (height - 300 * s_copy) / 2 - 30 * s_copy - 8)
    scene = (s_scene, width - 12 - 1200 * s_scene, (height - 400 * s_scene) / 2 + 6)
    return copy, scene


def build_social_svg(hero: str, width: int, height: int) -> str:
    """The hero's copy column on the left and its scene on the right, scaled to fill the card."""
    ET.register_namespace("", SVG_NS)
    root = ET.fromstring(hero)

    def tag(name: str) -> str:
        return f"{{{SVG_NS}}}{name}"

    children = list(root)
    defs = root.find(tag("defs"))
    style = defs.find(tag("style"))
    style.text = (style.text or "") + "  *{animation:none !important}\n    "
    frame = next(c for c in children if c.get("clip-path") == "url(#frame)")
    # Everything after the clipped group, bar the frame's outline, is the copy column.
    copy_els = [
        c
        for c in children[children.index(frame) + 1 :]
        if not (c.tag == tag("rect") and c.get("fill") == "none")
    ]
    background = list(frame)
    nebulae = [c for c in background[1:3] if c.tag == tag("ellipse")]
    scene_els = background[5:]  # after the base, the two nebulae and the two star groups

    (s_copy, copy_x, copy_y), (s_scene, scene_x, scene_y) = card_layout(width, height)
    margin = round(copy_x + 46 * s_copy)
    card = ET.Element(
        tag("svg"),
        {
            "viewBox": f"0 0 {width} {height}",
            "width": str(width),
            "height": str(height),
            "role": "img",
            "aria-labelledby": "title desc",
        },
    )
    card.extend([root.find(tag("title")), root.find(tag("desc")), defs])
    ET.SubElement(
        card, tag("rect"), {"width": str(width), "height": str(height), "fill": "url(#spaceBg)"}
    )
    glow = ET.SubElement(
        card, tag("g"), {"transform": f"scale({width / 1200:.4f} {height / 400:.4f})"}
    )
    glow.extend(nebulae)
    rng = random.Random(STAR_SEED)
    stars = ET.SubElement(card, tag("g"), {"fill": "#CFE6FF"})
    placed = 0
    while placed < 150:
        x, y = rng.uniform(6, width - 6), rng.uniform(6, height - 6)
        if 40 <= x <= 680 and 110 <= y <= 530:  # keep the copy column clear
            continue
        placed += 1
        radius = rng.choice([0.6, 0.7, 0.8, 0.9, 1.0, 1.2])
        alpha = f"{rng.uniform(0.2, 0.65):.2f}"
        ET.SubElement(
            stars,
            tag("circle"),
            {"cx": tenth(x), "cy": tenth(y), "r": tenth(radius), "opacity": alpha},
        )
    scene = ET.SubElement(
        card,
        tag("g"),
        {"transform": f"translate({num(scene_x)} {num(scene_y)}) scale({num(s_scene)})"},
    )
    scene.extend(scene_els)
    column = ET.SubElement(
        card,
        tag("g"),
        {"transform": f"translate({num(copy_x)} {num(copy_y)}) scale({num(s_copy)})"},
    )
    column.extend(copy_els)
    footer = ET.SubElement(
        card,
        tag("text"),
        {
            "class": "mono",
            "x": str(margin),
            "y": str(height - 44),
            "font-size": "15",
            "letter-spacing": "1.5",
            "fill": INK_3,
        },
    )
    footer.text = f"github.com/netspeedy/{REPO}"
    return ET.tostring(card, encoding="unicode") + "\n"


def render_png(
    svg_path: Path, png_path: Path, width: int, height: int, transparent: bool = False
) -> None:
    """Screenshot an SVG in headless Chrome, which renders the embedded fonts exactly."""
    chrome = os.environ.get("CHROME") or next(
        (c for c in CHROME_CANDIDATES if Path(c).exists() or shutil.which(c)), None
    )
    if not chrome:
        raise SystemExit("the social cards and icons need Chrome or Chromium to render; set CHROME")
    background = ["--default-background-color=00000000"] if transparent else []
    with tempfile.TemporaryDirectory() as profile:
        subprocess.run(
            [
                chrome,
                "--headless=new",
                "--disable-gpu",
                "--hide-scrollbars",
                *background,
                f"--user-data-dir={profile}",
                f"--window-size={width},{height}",
                f"--screenshot={png_path}",
                svg_path.resolve().as_uri(),
            ],
            check=True,
            capture_output=True,
        )


def write_social_cards(hero: str) -> None:
    """The GitHub social preview, and the website's og:image when there's a website."""
    cards = [(ASSETS / f"{REPO}-social-card", *CARD_SIZES[0], False)]
    if (ROOT / "website").is_dir():
        cards.insert(0, (OG_CARD, *CARD_SIZES[1], True))
    for base, width, height, keep_svg in cards:
        svg = embed_fonts(build_social_svg(hero, width, height))
        base.parent.mkdir(parents=True, exist_ok=True)
        png = base.with_suffix(".png")
        with tempfile.TemporaryDirectory() as tmp:
            svg_path = base.with_suffix(".svg") if keep_svg else Path(tmp) / "card.svg"
            svg_path.write_text(svg, encoding="utf-8")
            render_png(svg_path, png, width, height)
        print(f"Wrote {png.relative_to(ROOT)} ({width}x{height})")


# Icons

# Written into the website's public folder, so they're only made when the repo has a website.
# The favicon is the 16px cut, which browsers scale up; the Apple touch icon fills its square
# because iOS rounds the corners itself; favicon.ico carries 16, 32 and 48 px PNGs for clients
# that ignore the SVG.
ICON_DIR = ROOT / "website" / "public"
SITE_MARK = ROOT / "website" / "src" / "assets" / "mark.svg"


def icon_svg(mark: Mark, size: int | None = None, square: bool = False) -> str:
    """The mark as an icon: on its tile, or filling a square for iOS to round."""
    dims = f' width="{size}" height="{size}"' if size else ""
    if square:
        scale = 0.64
        offset = 32 - 32 * scale
        art = (
            f'<rect width="64" height="64" fill="{TILE}" />'
            f'<g transform="translate({num(offset)} {num(offset)}) scale({num(scale)})">'
            f"{mark.glyph(CYAN, AMBER)}</g>"
        )
    else:
        art = tile(mark)
    return f'<svg xmlns="{SVG_NS}" viewBox="0 0 64 64"{dims}><title>{REPO}</title>{art}</svg>\n'


def ico(images: list[tuple[int, bytes]]) -> bytes:
    """An ICO file holding PNG images, which every current client reads."""
    header = struct.pack("<HHH", 0, 1, len(images))
    entries, data = b"", b""
    offset = 6 + 16 * len(images)
    for size, png in images:
        entries += struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(png), offset)
        data += png
        offset += len(png)
    return header + entries + data


def write_icons() -> None:
    """The site's header mark, favicon, Apple touch icon and favicon.ico."""
    if not (ROOT / "website").is_dir():
        return
    # The site's header mark, in currentColor so the page's theme can colour it.
    SITE_MARK.parent.mkdir(parents=True, exist_ok=True)
    SITE_MARK.write_text(
        f'<svg xmlns="{SVG_NS}" viewBox="0 0 64 64" aria-hidden="true" focusable="false">'
        f'{MARK.glyph("currentColor", "currentColor")}</svg>\n',
        encoding="utf-8",
    )
    print(f"Wrote {SITE_MARK.relative_to(ROOT)}")
    ICON_DIR.mkdir(parents=True, exist_ok=True)
    favicon = ICON_DIR / "favicon.svg"
    favicon.write_text(icon_svg(SMALL), encoding="utf-8")
    print(f"Wrote {favicon.relative_to(ROOT)}")
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)

        def png(mark: Mark, size: int, square: bool = False) -> bytes:
            src, out = work / f"icon-{size}.svg", work / f"icon-{size}.png"
            src.write_text(icon_svg(mark, size, square), encoding="utf-8")
            render_png(src, out, size, size, transparent=not square)
            return out.read_bytes()

        touch = ICON_DIR / "apple-touch-icon.png"
        touch.write_bytes(png(MARK, 180, square=True))
        print(f"Wrote {touch.relative_to(ROOT)} (180x180)")
        fallback = ICON_DIR / "favicon.ico"
        fallback.write_bytes(ico([(16, png(SMALL, 16)), (32, png(MARK, 32)), (48, png(MARK, 48))]))
        print(f"Wrote {fallback.relative_to(ROOT)} (16, 32 and 48 px)")


def main() -> None:
    """Write the hero, its social card and, with a website, the icons; with --check, only
    print the layout's clearances."""
    parser = argparse.ArgumentParser(description="Build the README hero and its social card.")
    parser.add_argument("--check", action="store_true", help="print the clearances, write nothing")
    if parser.parse_args().check:
        check_layout(report=True)
        return
    hero = compose_svg()
    svg = embed_fonts(hero)
    output = ASSETS / f"{REPO}-readme-hero.svg"
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(svg, encoding="utf-8")
    print(f"Wrote {output.relative_to(ROOT)} ({len(svg.encode()) / 1024:.1f} KiB)")
    write_social_cards(hero)
    write_icons()


if __name__ == "__main__":
    main()

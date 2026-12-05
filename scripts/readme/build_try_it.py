#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11"
# dependencies = ["fonttools==4.67.0", "brotli==1.2.0", "uharfbuzz==0.56.3"]
# ///
"""Build the recording of cctx that the README's Try it and the install guide show.

It builds cctx from this checkout, runs COMMANDS through the zsh integration in a pseudo-terminal
with a throwaway home folder, and draws what came back as an animated SVG terminal: each command
typed a character at a time, then its output, in the colours cctx printed. Nothing is drawn by
hand, so the recording changes when cctx's output does. With reduced motion it shows the
finished session.

The fonts are the banner's pinned JetBrains Mono, subset and embedded by build_readme_hero.py's
helpers, so a rebuild with unchanged output gives the same bytes. JetBrains Mono has no ✔, so the
tick is drawn as a path, as the banner draws it.
"""

import os
import pty
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_readme_hero as hero

OUTPUTS = [ROOT / "assets" / "cctx-try-it.svg", ROOT / "website" / "src" / "assets" / "try-it.svg"]

# The README's Try it lists the same commands, in this order.
COMMANDS = [
    "cctx new work",
    "cctx new personal",
    "cctx work",
    "cctx profile work --color 173",
    "cctx personal",
    "cctx -",
]
CWD = "~/code/blog"

SIZE = 15.0
LINE = 23.0
PAD_X, PAD_Y = 20.0, 18.0
CW = hero.mono_width(1, SIZE)
FAINT = 0.55

FG = hero.INK_2
TYPED = hero.INK
ANSI = [
    "#1B2433", "#FF6B6B", hero.GREEN, "#F5D76E", "#5C9DFF", "#D383FF", "#4BD8FF", "#D7DEE7",
    "#5B6B80", "#FF8E8E", "#6BF0A8", "#FFE59A", "#8AB8FF", "#E4A8FF", "#8CE8FF", "#FFFFFF",
]  # fmt: skip
CUBE = [0, 95, 135, 175, 215, 255]

# Seconds: the first prompt, each typed character, the pauses around a command, how long its
# output stays before the next prompt, the hold on the last frame and the blank before a loop.
START, CHAR_T, BEFORE_TYPING, BEFORE_ENTER, AFTER_ENTER, READ, HOLD, GAP = (
    0.6, 0.065, 0.55, 0.4, 0.12, 1.25, 3.6, 0.7,
)  # fmt: skip

SGR = re.compile(r"\x1b\[([0-9;]*)m")

SESSION = r"""
eval "$(cctx init zsh)"
show_prompt() {
  local s="$(cctx_ps1)"
  print -rn -- $'\x1e'"${(%)s}"$'\e[2m'"$CWD"$'\e[22m $ \x1f'
}
for c in "$@"; do show_prompt; print -rn -- "$c"$'\x1d'; eval "$c"; done
show_prompt
"""


def rgb(r: int, g: int, b: int) -> str:
    return f"#{r:02X}{g:02X}{b:02X}"


def colour256(n: int) -> str:
    """The colour xterm gives a 256-colour number, with this palette's first 16."""
    if n < 16:
        return ANSI[n]
    if n < 232:
        i = n - 16
        return rgb(CUBE[i // 36], CUBE[i // 6 % 6], CUBE[i % 6])
    grey = 8 + (n - 232) * 10
    return rgb(grey, grey, grey)


def capture() -> list[tuple[str, str, str]]:
    """Each command's prompt, the command and what it printed, then the last prompt."""
    for tool in ("go", "zsh"):
        if not shutil.which(tool):
            raise SystemExit(f"the recording needs {tool}")
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        bin_dir = work / "bin"
        subprocess.run(
            ["go", "build", "-o", str(bin_dir / "cctx"), "./cmd/cctx"], cwd=ROOT, check=True
        )
        (work / "home").mkdir()
        env = {
            "HOME": str(work / "home"),
            "PATH": f"{bin_dir}:/usr/bin:/bin",
            "TMPDIR": str(work),
            "TERM": "xterm-256color",
            "CCTX_IGNORE_FZF": "1",
            "CWD": CWD,
        }
        pid, fd = pty.fork()
        if pid == 0:
            zsh = shutil.which("zsh") or "zsh"
            os.execve(zsh, ["zsh", "-f", "-c", SESSION, "zsh", *COMMANDS], env)
        out = b""
        while True:
            try:
                chunk = os.read(fd, 65536)
            except OSError:
                break
            if not chunk:
                break
            out += chunk
        _, status = os.waitpid(pid, 0)
    text = out.decode().replace("\r\n", "\n")
    steps = []
    for chunk in text.split("\x1e")[1:]:
        prompt, _, rest = chunk.partition("\x1f")
        command, _, output = rest.partition("\x1d")
        steps.append((prompt, command, output))
    if status or [c for _, c, _ in steps] != [*COMMANDS, ""]:
        raise SystemExit(f"the recorded session went wrong:\n{text}")
    return steps


@dataclass
class Run:
    """Text in one style, where it sits and when it appears."""

    text: str
    colour: str
    faint: bool
    row: int
    col: int
    at: float


def runs_of(text: str, row: int, col: int, at: float) -> tuple[list[Run], int, int]:
    """Output with SGR escapes as styled runs from (row, col), and where it ends."""
    runs: list[Run] = []
    colour, faint = FG, False
    pos = 0
    for match in [*SGR.finditer(text), None]:
        end = match.start() if match else len(text)
        for i, part in enumerate(text[pos:end].split("\n")):
            if i:
                row, col = row + 1, 0
            if part:
                runs.append(Run(part, colour, faint, row, col, at))
                col += len(part)
        if not match:
            break
        pos = match.end()
        colour, faint = apply_sgr(match.group(1), colour, faint)
    return runs, row, col


def apply_sgr(params: str, colour: str, faint: bool) -> tuple[str, bool]:
    """The style after one SGR sequence."""
    codes = [int(p) if p else 0 for p in params.split(";")]
    i = 0
    while i < len(codes):
        code = codes[i]
        if code == 0:
            colour, faint = FG, False
        elif code == 2:
            faint = True
        elif code == 22:
            faint = False
        elif code == 39:
            colour = FG
        elif 30 <= code <= 37:
            colour = ANSI[code - 30]
        elif 90 <= code <= 97:
            colour = ANSI[code - 90 + 8]
        elif code == 38 and codes[i + 1] == 5:
            colour, i = colour256(codes[i + 2]), i + 2
        elif code == 38 and codes[i + 1] == 2:
            colour, i = rgb(*codes[i + 2 : i + 5]), i + 4
        i += 1
    return colour, faint


def timeline(steps: list[tuple[str, str, str]]):
    """Every run with when it appears, the cursor's moves, when the loop resets, its length
    and the number of rows."""
    runs: list[Run] = []
    cursor: list[tuple[float, int, int]] = []
    t, row = START, 0
    for prompt, command, output in steps:
        prompt_runs, row, col = runs_of(prompt, row, 0, t)
        runs += prompt_runs
        cursor.append((t, row, col))
        if not command:
            break
        t += BEFORE_TYPING
        for i, char in enumerate(command):
            if char != " ":
                runs.append(Run(char, TYPED, False, row, col + i, t))
            cursor.append((t, row, col + i + 1))
            t += CHAR_T
        t += BEFORE_ENTER
        cursor.append((t, row + 1, 0))
        out_runs, row, _ = runs_of(output.rstrip("\n"), row + 1, 0, t + AFTER_ENTER)
        runs += out_runs
        t += AFTER_ENTER + READ
        row += 1
    reset = t + HOLD
    return runs, cursor, reset, reset + GAP, row + 1


def build_svg(steps: list[tuple[str, str, str]]) -> str:
    runs, cursor, reset, total, rows = timeline(steps)
    cols = max(r.col + len(r.text) for r in runs) + 2
    width = round(PAD_X * 2 + cols * CW)
    height = round(PAD_Y * 2 + rows * LINE - (LINE - SIZE))

    def pct(t: float) -> str:
        return f"{t / total * 100:.3f}".rstrip("0").rstrip(".") + "%"

    times = sorted({r.at for r in runs})
    css = [
        f".a{n}{{animation:a{n} {total:.2f}s step-end infinite}}"
        f"@keyframes a{n}{{0%{{opacity:0}}{pct(at)}{{opacity:1}}{pct(reset)}{{opacity:0}}}}"
        for n, at in enumerate(times)
    ]
    index = {at: n for n, at in enumerate(times)}
    body = []
    for r in runs:
        x = PAD_X + r.col * CW
        y = PAD_Y + r.row * LINE + (SIZE + SIZE * hero.CAP) / 2
        if r.text == hero.TICK:
            h = hero.CAP * SIZE
            points = [
                (x + 0.12 * CW, y - 0.46 * h),
                (x + 0.4 * CW, y - 0.08 * h),
                (x + 0.9 * CW, y - h),
            ]
            d = "M" + " L".join(f"{hero.num(px)} {hero.num(py)}" for px, py in points)
            body.append(
                f'<path class="a{index[r.at]}" d="{d}" fill="none" stroke="{r.colour}" '
                f'stroke-width="{hero.num(SIZE * 0.13)}" stroke-linecap="round" '
                'stroke-linejoin="round" />'
            )
            continue
        faint = f' opacity="{FAINT}"' if r.faint else ""
        body.append(
            f'<text class="mono a{index[r.at]}" x="{hero.num(x)}" y="{hero.num(y)}" '
            f'font-size="{hero.num(SIZE)}" fill="{r.colour}"{faint} '
            f'xml:space="preserve">{hero.esc(r.text)}</text>'
        )
    _, last_row, last_col = cursor[-1]
    moves = [
        f"{pct(t)}{{{'opacity:1;' if i == 0 else ''}transform:"
        f"translate({hero.num((col - last_col) * CW)}px,{hero.num((row - last_row) * LINE)}px)}}"
        for i, (t, row, col) in enumerate(cursor)
    ]
    css.append(
        f".cu{{animation:cu {total:.2f}s step-end infinite}}"
        f"@keyframes cu{{0%{{opacity:0}}{''.join(moves)}{pct(reset)}{{opacity:0}}}}"
    )
    body.append(
        f'<rect class="cu" x="{hero.num(PAD_X + last_col * CW)}" '
        f'y="{hero.num(PAD_Y + last_row * LINE + (LINE - SIZE) / 2 - 2)}" '
        f'width="{hero.num(CW - 1)}" height="{hero.num(SIZE + 3)}" fill="{hero.AMBER}" '
        'opacity="0.85" />'
    )
    style = (
        "__FONT_FACES__"
        + hero.FONT_CSS
        + "".join(css)
        + "@media (prefers-reduced-motion:reduce){*{animation:none!important}}"
    )
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" '
        f'viewBox="0 0 {width} {height}" role="img" aria-labelledby="t d">'
        '<title id="t">cctx in a terminal</title>'
        f'<desc id="d">{hero.esc(describe(steps))}</desc>'
        f"<style>{style}</style>"
        f'<rect width="{width}" height="{height}" rx="10" fill="{hero.TILE}" '
        f'stroke="{hero.TILE_EDGE}" stroke-width="1.2" />' + "".join(body) + "</svg>"
    )


def describe(steps: list[tuple[str, str, str]]) -> str:
    """What the recording shows, for a screen reader."""
    said = [
        f"{command}, which prints: {SGR.sub('', output).strip()}"
        for _, command, output in steps
        if command
    ]
    return "A terminal runs " + "; then ".join(said)


def readme_commands() -> list[str]:
    """The commands in the README's Try it block, which the recording has to match."""
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    match = re.search(r"^## Try it\n.*?^```bash\n(.*?)^```", readme, re.MULTILINE | re.DOTALL)
    return match.group(1).splitlines() if match else []


def main() -> None:
    if readme_commands() != COMMANDS:
        raise SystemExit("the README's Try it commands no longer match COMMANDS")
    svg = hero.embed_fonts(build_svg(capture()))
    for path in OUTPUTS:
        path.write_text(svg, encoding="utf-8")
        print(f"Wrote {path.relative_to(ROOT)} ({len(svg.encode()) / 1024:.1f} KiB)")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Check and fix the contrast of the built-in theme colours (WCAG 2 ratios).

A colour is fixed by shifting its OKLCH lightness only: hue and chroma stay as
they are, and the chroma is lowered only when the colour would fall outside
sRGB. The shift is the smallest one (in steps of 0.0005 L) whose 8-bit
rounding reaches the ratio against every background given; both directions
are tried and the smaller shift wins.

Usage, from the repository root:

    # The smallest fix of one colour against some backgrounds:
    python3 scripts/themes/contrast_fix.py fix '#8294A3' '#F3F6F9' '#FBFCFD' --ratio 4.5

    # Every accessibility target of every built-in set (theme-tokens.json and
    # theme-tokens-local.json), with the fix the script would make for a miss:
    python3 scripts/themes/contrast_fix.py audit

The targets checked by `audit` are the ones `ThemeContrastTests` asserts:
text/tertiary 4.5:1 on bg/window, bg/surface, bg/elevated and bg/inset;
text/secondary 4.5:1 on those and bg/selected and bg/selected-accent;
status/success, status/warning, status/danger and text/accent 4.5:1 on
bg/window, bg/surface and bg/elevated; text/on-accent 4.5:1 on accent/button;
border/control 3:1 on bg/window, bg/surface and bg/elevated.
"""

from __future__ import annotations

import argparse
import json
import math
import sys
from dataclasses import dataclass
from pathlib import Path

HERE: Path = Path(__file__).resolve().parent
SOURCES: list[Path] = [HERE / "theme-tokens.json", HERE / "theme-tokens-local.json"]

RGB = tuple[float, float, float]

STEP: float = 0.0005


@dataclass(frozen=True)
class Target:
    """One accessibility target: a foreground token against background tokens."""

    foreground: str
    backgrounds: tuple[str, ...]
    ratio: float


MAIN: tuple[str, ...] = ("bg/window", "bg/surface", "bg/elevated")
TARGETS: list[Target] = [
    Target("text/tertiary", MAIN + ("bg/inset",), 4.5),
    Target("text/secondary", MAIN + ("bg/inset", "bg/selected", "bg/selected-accent"), 4.5),
    Target("status/success", MAIN, 4.5),
    Target("status/warning", MAIN, 4.5),
    Target("status/danger", MAIN, 4.5),
    Target("text/accent", MAIN, 4.5),
    Target("text/on-accent", ("accent/button",), 4.5),
    Target("border/control", MAIN, 3.0),
]

# A token a set may lack, and the token it then takes, as the app reads an older theme file.
FALLBACKS: dict[str, str] = {"border/control": "border/strong", "accent/button": "accent/default"}


def parse_hex(value: str) -> RGB:
    """Read `#RRGGBB` (an alpha byte, if any, is ignored).

    Args:
        value: The colour text.

    Returns:
        Red, green and blue in 0...1.
    """
    digits: str = value.lstrip("#")
    return (int(digits[0:2], 16) / 255, int(digits[2:4], 16) / 255, int(digits[4:6], 16) / 255)


def to_hex(rgb: RGB) -> str:
    """Write a colour as lower-case `#rrggbb`, rounding each channel to 8 bits.

    Args:
        rgb: Red, green and blue in 0...1 (clamped).

    Returns:
        The colour text.
    """
    return "#" + "".join(f"{round(min(max(channel, 0.0), 1.0) * 255):02x}" for channel in rgb)


def linear(channel: float) -> float:
    """Return the linear-light value of an sRGB channel (the WCAG 2 formula).

    Args:
        channel: The gamma-encoded channel in 0...1.

    Returns:
        The linear value in 0...1.
    """
    return channel / 12.92 if channel <= 0.03928 else ((channel + 0.055) / 1.055) ** 2.4


def luminance(rgb: RGB) -> float:
    """Return the WCAG 2 relative luminance of a colour.

    Args:
        rgb: Red, green and blue in 0...1.

    Returns:
        0 (black) ... 1 (white).
    """
    red, green, blue = (linear(channel) for channel in rgb)
    return 0.2126 * red + 0.7152 * green + 0.0722 * blue


def ratio(first: RGB, second: RGB) -> float:
    """Return the WCAG 2 contrast ratio of two colours.

    Args:
        first: One colour.
        second: The other; the order does not matter.

    Returns:
        1 ... 21.
    """
    a: float = luminance(first)
    b: float = luminance(second)
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)


def worst(colour: RGB, backgrounds: list[RGB]) -> float:
    """Return the lowest ratio of a colour against several backgrounds.

    Args:
        colour: The foreground.
        backgrounds: The backgrounds (at least one).

    Returns:
        The smallest ratio.
    """
    return min(ratio(colour, background) for background in backgrounds)


def to_oklch(rgb: RGB) -> tuple[float, float, float]:
    """Convert sRGB to OKLCH.

    Args:
        rgb: Red, green and blue in 0...1.

    Returns:
        Lightness (0...1), chroma and hue in degrees.
    """
    red, green, blue = ((c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4) for c in rgb)
    l_: float = abs(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue) ** (1 / 3)
    m_: float = abs(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue) ** (1 / 3)
    s_: float = abs(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue) ** (1 / 3)
    lightness: float = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
    a: float = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
    b: float = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
    return lightness, math.hypot(a, b), math.degrees(math.atan2(b, a)) % 360


def from_oklch(lightness: float, chroma: float, hue: float) -> RGB | None:
    """Convert OKLCH to sRGB.

    Args:
        lightness: 0...1.
        chroma: The chroma.
        hue: The hue in degrees.

    Returns:
        Red, green and blue in 0...1, or None when the colour is outside sRGB.
    """
    a: float = chroma * math.cos(math.radians(hue))
    b: float = chroma * math.sin(math.radians(hue))
    l_: float = (lightness + 0.3963377774 * a + 0.2158037573 * b) ** 3
    m_: float = (lightness - 0.1055613458 * a - 0.0638541728 * b) ** 3
    s_: float = (lightness - 0.0894841775 * a - 1.2914855480 * b) ** 3
    linear_rgb: list[float] = [
        4.0767416621 * l_ - 3.3077115913 * m_ + 0.2309699292 * s_,
        -1.2684380046 * l_ + 2.6097574011 * m_ - 0.3413193965 * s_,
        -0.0041960863 * l_ - 0.7034186147 * m_ + 1.7076147010 * s_,
    ]
    if any(value < -1e-6 or value > 1 + 1e-6 for value in linear_rgb):
        return None
    encoded: list[float] = [
        12.92 * value if value <= 0.0031308 else 1.055 * max(value, 0.0) ** (1 / 2.4) - 0.055
        for value in (min(max(v, 0.0), 1.0) for v in linear_rgb)
    ]
    return (encoded[0], encoded[1], encoded[2])


def in_gamut(lightness: float, chroma: float, hue: float) -> RGB:
    """Return the colour at a lightness and hue, lowering the chroma only as far as sRGB needs.

    Args:
        lightness: 0...1.
        chroma: The chroma wanted.
        hue: The hue in degrees.

    Returns:
        The sRGB colour.
    """
    rgb: RGB | None = from_oklch(lightness, chroma, hue)
    if rgb is not None:
        return rgb
    low, high = 0.0, chroma
    for _ in range(40):
        middle: float = (low + high) / 2
        if from_oklch(lightness, middle, hue) is None:
            high = middle
        else:
            low = middle
    return from_oklch(lightness, low, hue) or (lightness, lightness, lightness)


def fix(colour: str, backgrounds: list[str], target: float) -> str:
    """Return the smallest OKLCH-lightness shift of a colour that reaches a ratio.

    Args:
        colour: The colour to change, `#RRGGBB`.
        backgrounds: The colours it must stand against, `#RRGGBB`.
        target: The ratio needed against every background, for example 4.5.

    Returns:
        The colour itself when it already passes, else the fixed colour as
        `#rrggbb` (after 8-bit rounding, checked again).

    Raises:
        ValueError: When no lightness reaches the ratio.
    """
    rgb: RGB = parse_hex(colour)
    against: list[RGB] = [parse_hex(background) for background in backgrounds]
    if worst(rgb, against) >= target:
        return colour.lower()
    lightness, chroma, hue = to_oklch(rgb)
    steps: int = int(1 / STEP) + 1
    for step in range(1, steps):
        for sign in (-1.0, 1.0):
            shifted: float = lightness + sign * step * STEP
            if not 0.0 <= shifted <= 1.0:
                continue
            candidate: str = to_hex(in_gamut(shifted, chroma, hue))
            if worst(parse_hex(candidate), against) >= target:
                return candidate
    raise ValueError(f"no lightness of {colour} reaches {target}:1")


def load_sets() -> dict[str, dict[str, str]]:
    """Read every colour set of the token files.

    Returns:
        Set name (the mode id dropped, for example "Arctic Light") -> token -> hex.
    """
    sets: dict[str, dict[str, str]] = {}
    for path in SOURCES:
        for key, values in json.loads(path.read_text(encoding="utf-8")).items():
            sets[key.rsplit(" ", 1)[0]] = values
    return sets


def audit() -> int:
    """Print every target of every set with its worst ratio, and a fix for each miss.

    Returns:
        0 when every target is met, 1 otherwise.
    """
    misses: int = 0
    for name, given in load_sets().items():
        values: dict[str, str] = dict(given)
        for token, fallback in FALLBACKS.items():
            if token not in values and fallback in values:
                values[token] = values[fallback]
                print(f"{name} | {token} not set, {fallback} used")
        for target in TARGETS:
            if target.foreground not in values or any(b not in values for b in target.backgrounds):
                print(f"{name} | {target.foreground} | token missing")
                misses += 1
                continue
            backgrounds: list[str] = [values[b] for b in target.backgrounds]
            value: float = worst(parse_hex(values[target.foreground]), [parse_hex(b) for b in backgrounds])
            if value < target.ratio:
                misses += 1
                proposal: str = fix(values[target.foreground], backgrounds, target.ratio)
                print(
                    f"{name} | {target.foreground} {values[target.foreground]} | {value:.2f} < {target.ratio}"
                    f" | fix {proposal} ({worst(parse_hex(proposal), [parse_hex(b) for b in backgrounds]):.2f})"
                )
    print(f"{misses} targets missed")
    return 0 if misses == 0 else 1


def main(argv: list[str]) -> int:
    """Run the command line.

    Args:
        argv: The arguments after the program name.

    Returns:
        The process exit status.
    """
    parser: argparse.ArgumentParser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    fix_parser: argparse.ArgumentParser = commands.add_parser("fix", help="fix one colour")
    fix_parser.add_argument("colour")
    fix_parser.add_argument("backgrounds", nargs="+")
    fix_parser.add_argument("--ratio", type=float, default=4.5)
    commands.add_parser("audit", help="check every built-in set")
    arguments: argparse.Namespace = parser.parse_args(argv)
    if arguments.command == "fix":
        fixed: str = fix(arguments.colour, arguments.backgrounds, arguments.ratio)
        backgrounds: list[RGB] = [parse_hex(b) for b in arguments.backgrounds]
        print(f"{fixed} {worst(parse_hex(fixed), backgrounds):.2f}")
        return 0
    if arguments.command == "audit":
        return audit()
    raise ValueError(f"Unhandled command: {arguments.command!r}")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

#!/usr/bin/env python3
"""Check that initials avatars can be told from the fills they are drawn on.

An avatar's circle (avatar/<colour>-bg) is drawn on the message list
(bg/window), the reading pane (bg/surface), the suggestions popover
(bg/elevated), a row under the pointer (bg/hover) and a selected row
(bg/selected). It must stand at least 0.03 from each of them, measured as the
Euclidean distance in OKLab, so that hue counts as well as lightness: a pastel
circle of another hue shows on a fill of the same lightness, a grey one does
not.

A fill that is too close is fixed like `contrast_fix.py` fixes a contrast
miss: its OKLCH lightness alone is shifted, by the smallest step (0.0005 L,
either direction) whose 8-bit rounding reaches the distance against every
fill. The initials (avatar/<colour>-fg) then keep the contrast they had on
the old fill, or 4.5:1 when they had more, by the smallest lightness shift
too.

Usage, from the repository root:

    # Every avatar fill of every built-in set (theme-tokens.json and
    # theme-tokens-local.json), with the fix for each miss:
    python3 scripts/themes/avatar_fix.py audit

    # The same, and the fixes written into the two token files:
    python3 scripts/themes/avatar_fix.py audit --write

`AvatarVisibilityTests` asserts the same distances. The Figma modes of
theme-tokens.json are a dump of the "Rimu color" variables: after `--write`
the variables must be given the same values, or the next dump undoes the fix.
"""

from __future__ import annotations

import argparse
import json
import math
import sys
from dataclasses import dataclass

from contrast_fix import RGB, SOURCES, STEP, fix as fix_contrast, in_gamut, parse_hex, ratio, to_hex, to_oklch

MINIMUM: float = 0.03
"""The lowest OKLab distance between an avatar fill and a fill under it."""

UNDER: tuple[str, ...] = ("bg/window", "bg/surface", "bg/elevated", "bg/hover", "bg/selected")
"""The fills an avatar is drawn on."""

COLOURS: tuple[str, ...] = ("blue", "teal", "green", "amber", "coral", "pink", "violet", "slate")
"""The eight avatar colours, in the app's order."""

INITIALS_RATIO: float = 4.5
"""The contrast the initials keep on a changed fill when they had at least this much."""


@dataclass(frozen=True)
class Fix:
    """One avatar colour of one set whose fill was too close to a fill under it."""

    colour: str
    fill: str
    distance: float
    nearest: str
    new_fill: str
    new_distance: float
    initials: str
    new_initials: str


def to_oklab(rgb: RGB) -> tuple[float, float, float]:
    """Convert sRGB to OKLab.

    Args:
        rgb: Red, green and blue in 0...1.

    Returns:
        Lightness (0...1), a and b.
    """
    lightness, chroma, hue = to_oklch(rgb)
    return lightness, chroma * math.cos(math.radians(hue)), chroma * math.sin(math.radians(hue))


def distance(first: str, second: str) -> float:
    """Return how far apart two colours look: the Euclidean distance in OKLab.

    Args:
        first: One colour, `#RRGGBB`.
        second: The other; the order does not matter.

    Returns:
        0 for equal colours; black to white is 1.
    """
    return math.dist(to_oklab(parse_hex(first)), to_oklab(parse_hex(second)))


def nearest(colour: str, fills: dict[str, str]) -> tuple[str, float]:
    """Return the fill a colour is closest to.

    Args:
        colour: The avatar fill, `#RRGGBB`.
        fills: Token -> colour of the fills under it (at least one).

    Returns:
        The token of the closest fill and the distance to it.
    """
    token: str = min(fills, key=lambda name: distance(colour, fills[name]))
    return token, distance(colour, fills[token])


def fix_fill(colour: str, fills: dict[str, str], minimum: float = MINIMUM) -> str:
    """Return the smallest OKLCH-lightness shift of a fill that stands out from every fill under it.

    Args:
        colour: The avatar fill, `#RRGGBB`.
        fills: Token -> colour of the fills under it.
        minimum: The distance needed from each.

    Returns:
        The colour itself (upper case) when it already passes, else the
        shifted colour as `#RRGGBB` (after 8-bit rounding, checked again).

    Raises:
        ValueError: When no lightness reaches the distance.
    """
    if nearest(colour, fills)[1] >= minimum:
        return colour.upper()
    lightness, chroma, hue = to_oklch(parse_hex(colour))
    for step in range(1, int(1 / STEP) + 1):
        for sign in (-1.0, 1.0):
            shifted: float = lightness + sign * step * STEP
            if not 0.0 <= shifted <= 1.0:
                continue
            candidate: str = to_hex(in_gamut(shifted, chroma, hue)).upper()
            if nearest(candidate, fills)[1] >= minimum:
                return candidate
    raise ValueError(f"no lightness of {colour} stands {minimum} from every fill")


def fix_initials(initials: str, fill: str, new_fill: str) -> str:
    """Return the initials colour for a changed fill: no less contrast than before, up to 4.5:1.

    Args:
        initials: The initials colour, `#RRGGBB`.
        fill: The fill they were on.
        new_fill: The fill they are on now.

    Returns:
        The colour itself (upper case) when it still has the contrast it had
        on the old fill or 4.5:1, else the smallest lightness shift that does.
    """
    before: float = ratio(parse_hex(initials), parse_hex(fill))
    return fix_contrast(initials, [new_fill], min(before, INITIALS_RATIO)).upper()


def fixes(values: dict[str, str]) -> list[Fix]:
    """Return the fix of every avatar colour of a set whose fill is too close to a fill under it.

    Args:
        values: Token -> colour of one set.

    Returns:
        One entry per colour that misses, in the app's colour order.

    Raises:
        KeyError: When the set lacks an avatar token or a fill under avatars.
    """
    fills: dict[str, str] = {token: values[token] for token in UNDER}
    found: list[Fix] = []
    for colour in COLOURS:
        fill: str = values[f"avatar/{colour}-bg"]
        initials: str = values[f"avatar/{colour}-fg"]
        token, value = nearest(fill, fills)
        if value >= MINIMUM:
            continue
        new_fill: str = fix_fill(fill, fills)
        found.append(
            Fix(
                colour=colour,
                fill=fill,
                distance=value,
                nearest=token,
                new_fill=new_fill,
                new_distance=nearest(new_fill, fills)[1],
                initials=initials,
                new_initials=fix_initials(initials, fill, new_fill),
            )
        )
    return found


def audit(write: bool) -> int:
    """Print every avatar fill that is too close to a fill under it, with its fix.

    Args:
        write: Whether to write the fixes into the token files.

    Returns:
        0 when every fill passes or the fixes were written, 1 otherwise.
    """
    misses: int = 0
    for path in SOURCES:
        sets: dict[str, dict[str, str]] = json.loads(path.read_text(encoding="utf-8"))
        for key, values in sets.items():
            name: str = key.rsplit(" ", 1)[0]
            for found in fixes(values):
                misses += 1
                was: float = ratio(parse_hex(found.initials), parse_hex(found.fill))
                now: float = ratio(parse_hex(found.new_initials), parse_hex(found.new_fill))
                print(
                    f"{name} | avatar/{found.colour}-bg {found.fill} | {found.distance:.3f} from {found.nearest}"
                    f" | fix {found.new_fill} ({found.new_distance:.3f})"
                    f" | initials {found.initials} {was:.2f} -> {found.new_initials} {now:.2f}"
                )
                if write:
                    values[f"avatar/{found.colour}-bg"] = found.new_fill
                    values[f"avatar/{found.colour}-fg"] = found.new_initials
        if write:
            path.write_text(json.dumps(sets, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
    print(f"{misses} avatar fills too close" + (", fixed" if write and misses else ""))
    return 0 if misses == 0 or write else 1


def main(argv: list[str]) -> int:
    """Run the command line.

    Args:
        argv: The arguments after the program name.

    Returns:
        The process exit status.
    """
    parser: argparse.ArgumentParser = argparse.ArgumentParser(description=(__doc__ or "").splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    audit_parser: argparse.ArgumentParser = commands.add_parser("audit", help="check every built-in set")
    audit_parser.add_argument("--write", action="store_true", help="write the fixes into the token files")
    arguments: argparse.Namespace = parser.parse_args(argv)
    if arguments.command == "audit":
        return audit(arguments.write)
    raise ValueError(f"Unhandled command: {arguments.command!r}")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

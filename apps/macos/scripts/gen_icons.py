"""Generate Sources/RimuUI/Design/Icons/Icon.swift from scripts/icons.json.

icons.json is the read-only dump of the Figma icon components (see docs/macos-development.md).

Usage, from apps/macos: python3 scripts/gen_icons.py [<icons.json> [<Icon.swift>]]

The Swift file is replaced only once the new one is complete, so a failure
leaves the old one as it was.
"""
from __future__ import annotations

import json
import os
import re
import sys
import tempfile
from pathlib import Path
from typing import Any

APP: Path = Path(__file__).resolve().parent.parent
"""The apps/macos folder."""

HEADER: list[str] = [
    '// Generated from scripts/icons.json, the geometry of the Figma components',
    '// `icon/<name>` (Facet and Lines vectors). Do not edit by hand; regenerate with',
    '// `python3 scripts/gen_icons.py` in apps/macos (see docs/macos-development.md).',
]
"""The first lines of the generated file."""


def number(value: float | str) -> str:
    """Format a coordinate.

    Args:
        value: The coordinate, as read from the dump or matched in a path.

    Returns:
        It with at most three decimals, without trailing zeros or a negative zero.
    """
    text: str = ('%.3f' % round(float(value), 3)).rstrip('0').rstrip('.')
    return '0' if text in ('-0', '') else text


def path(data: str) -> str:
    """Format the numbers of an SVG path.

    Args:
        data: The path data.

    Returns:
        The same path with every number formatted by `number`.
    """
    return re.sub(r'-?\d+(?:\.\d+)?(?:e-?\d+)?', lambda match: number(match.group(0)), data)


def case_name(name: str) -> str:
    """Name an icon's enum case.

    Args:
        name: The component's name without `icon/` ("seal-check").

    Returns:
        The case ("sealCheck").
    """
    first, *rest = name.split('-')
    return first + ''.join(part.capitalize() for part in rest)


def layer(vector: dict[str, Any]) -> str:
    """Write one vector as Swift.

    Args:
        vector: The dump's vector: `x`, `y` and its paths `p`.

    Returns:
        The `IconLayer` expression.
    """
    paths: str = ', '.join('"%s"' % path(data) for data in vector['p'])
    return 'IconLayer(x: %s, y: %s, paths: [%s])' % (number(vector['x']), number(vector['y']), paths)


def swift(icons: list[dict[str, Any]]) -> str:
    """Write the icon set as Swift.

    Args:
        icons: The dump: each icon's name `n` and its vectors `v`, of kind
            `k` "Facet" (optional) or "Lines".

    Returns:
        The whole file.

    Raises:
        StopIteration: When an icon has no lines.
    """
    out: list[str] = HEADER + [
        '', '/// Rimu\'s icon set: 16x16 folded-paper icons from the Figma "Components" page.',
        'public enum Icon: String, CaseIterable, Sendable {']
    for icon in icons:
        out.append('    /// `icon/%s`.' % icon['n'])
        out.append('    case %s = "%s"' % (case_name(icon['n']), icon['n']))
    out += ['', '    /// The icon\'s vectors in the 16x16 box: the optional tinted facet and the stroked lines.',
            '    public var geometry: IconGeometry {', '        switch self {']
    for icon in icons:
        facet: dict[str, Any] | None = next((v for v in icon['v'] if v['k'] == 'Facet'), None)
        lines: dict[str, Any] = next(v for v in icon['v'] if v['k'] == 'Lines')
        out.append('        case .%s:' % case_name(icon['n']))
        out.append('            return IconGeometry(')
        out.append('                facet: %s,' % (layer(facet) if facet else 'nil'))
        out.append('                lines: %s' % layer(lines))
        out.append('            )')
    out += ['        }', '    }', '}', '']
    return '\n'.join(out)


def replace(target: Path, text: str) -> None:
    """Replace a file's content in one step.

    Args:
        target: The file.
        text: Its new content, written to a temporary file beside it first.
    """
    descriptor, name = tempfile.mkstemp(dir=target.parent, prefix=target.name)
    try:
        with os.fdopen(descriptor, 'w', encoding='utf-8') as file:
            file.write(text)
        os.chmod(name, 0o644)
        os.replace(name, target)
    except BaseException:
        os.unlink(name)
        raise


def main(arguments: list[str]) -> None:
    """Generate the file.

    Args:
        arguments: The dump and the Swift file; the app's own unless given.
    """
    source: Path = Path(arguments[0]) if arguments else APP / 'scripts/icons.json'
    target: Path = Path(arguments[1]) if len(arguments) > 1 else APP / 'Sources/RimuUI/Design/Icons/Icon.swift'
    replace(target, swift(json.loads(source.read_text(encoding='utf-8'))))


if __name__ == '__main__':
    main(sys.argv[1:])

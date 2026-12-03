"""Generate Sources/KitteUI/Design/Icons/Icon.swift from scripts/icons.json.

icons.json is the read-only dump of the Figma icon components (see README).
Usage: python3 scripts/gen_icons.py scripts/icons.json > Sources/KitteUI/Design/Icons/Icon.swift
"""
import json, re, sys
icons = json.load(open(sys.argv[1]))
def fmt(v):
    v = round(float(v), 3)
    s = ('%.3f' % v).rstrip('0').rstrip('.')
    return '0' if s in ('-0', '') else s
def path(d):
    return re.sub(r'-?\d+(?:\.\d+)?(?:e-?\d+)?', lambda m: fmt(m.group(0)), d)
def case(n):
    parts = n.split('-')
    name = parts[0] + ''.join(p.capitalize() for p in parts[1:])
    return name
out = ['// Generated from the Figma file, page "Components",',
       '// components named `icon/<name>` (Facet and Lines vectors). Do not edit by hand;',
       '// regenerate with the `use_figma` read described in apps/macos/README.md.',
       '', '/// Kitte\'s icon set: 16x16 folded-paper icons from the Figma "Components" page.',
       'public enum Icon: String, CaseIterable, Sendable {']
for i in icons:
    out.append('    /// `icon/%s`.' % i['n'])
    c = case(i['n'])
    out.append('    case %s = "%s"' % (c, i['n']))
out += ['', '    /// The icon\'s vectors in the 16x16 box: the optional tinted facet and the stroked lines.',
        '    public var geometry: IconGeometry {', '        switch self {']
for i in icons:
    facet = next((v for v in i['v'] if v['k'] == 'Facet'), None)
    lines = next(v for v in i['v'] if v['k'] == 'Lines')
    def layer(v):
        return 'IconLayer(x: %s, y: %s, paths: [%s])' % (fmt(v['x']), fmt(v['y']), ', '.join('"%s"' % path(p) for p in v['p']))
    out.append('        case .%s:' % case(i['n']))
    out.append('            return IconGeometry(')
    out.append('                facet: %s,' % (layer(facet) if facet else 'nil'))
    out.append('                lines: %s' % layer(lines))
    out.append('            )')
out += ['        }', '    }', '}', '']
print('\n'.join(out))

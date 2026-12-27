# Themes

A theme is a JSON file that names colours. In Settings › Appearance, export a
theme to get a file with every colour, edit it, and import it again.

```json
{
  "rimu_theme": 1,
  "name": "Rosé Pine",
  "author": "optional",
  "light": { "bg/window": "#FAF4ED", "text/primary": "#575279", "accent/default": "#286983" },
  "dark": { "bg/window": "#191724", "text/primary": "#E0DEF4", "bg/overlay": "#0000008C" }
}
```

`rimu_theme` must be 1. `name` has 1 to 40 characters, and an imported theme
with the same name is replaced. The file is UTF-8 and at most 64 KB.

`light` and `dark` map names to `#RRGGBB` or `#RRGGBBAA`. One of them is enough:
it is then used for both modes. An invalid colour fails the whole file, and
unknown names are ignored.

## Names

| Group | Names |
| --- | --- |
| `bg/` | `window`, `sidebar`, `surface`, `elevated`, `hover`, `selected`, `selected-accent`, `inset`, `overlay` |
| `text/` | `primary`, `secondary`, `tertiary`, `on-accent`, `accent` |
| `border/` | `subtle`, `strong`, `control` |
| `accent/` | `default`, `button`, `soft` |
| `status/` | `success`, `warning`, `warning-soft`, `danger`, `danger-soft` |
| `avatar/` | `blue`, `teal`, `green`, `amber`, `coral`, `pink`, `violet`, `slate`, each with `-bg` and `-fg` |
| `marker/` | `blue`, `green`, `amber`, `coral`, `pink`, `violet` |
| `account/` | `personal`, `work`, `oss` |
| `aurora/` | `green`, `blue`, `violet` |
| Others | `highlight/match`, `icon/facet`, `toggle/knob-on` |

`border/control` is for buttons, fields and switches, `accent/button` for
primary buttons, and `marker/` for the shapes of accounts. If all six markers
are equal in light and equal in dark, Settings offers no shape colours.

## Missing colours

Three kinds of colour are taken from another one in the same mode:

| Missing | Taken from |
| --- | --- |
| `border/control` | `border/strong` |
| `accent/button` | `accent/default` |
| `marker/<colour>` | `avatar/<colour>-fg` |

If the file lacks that one too, or any other colour, it comes from the Arctic
theme.

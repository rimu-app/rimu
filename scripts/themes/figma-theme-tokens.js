// Read-only: dump every COLOR variable of the "Rimu color" collection in every mode, as JSON
// { "<mode name> <mode id>": { "<token>": "#RRGGBB" or "#RRGGBBAA" } }. Pass the whole text as `code` to use_figma.
// Verified working on 2026-12-04: modes are Arctic Light 2:0, Arctic Dark 2:1, Solarized Light 204:0,
// Solarized Dark 204:1, Catppuccin Latte 204:2, Catppuccin Mocha 204:3, Monokai Light 204:4, Monokai Dark 204:5,
// Rimu Light 314:0, Rimu Dark 314:1;
// 51 tokens per mode (bg/*, text/*, border/*, accent/*, highlight/match, status/*, account/*, traffic/*, aurora/*,
// icon/facet, avatar/*-bg and -fg), plus toggle/knob-on since 2026-12-05.
// border/control and accent/button were added to theme-tokens.json by hand on 2026-12-14 (contrast fixes, Figma
// section "34 · Accessibility, visible fixes"), with the new values of that section: the collection must have them
// (and those values) before the next dump replaces the file, or check the dump with contrast_fix.py audit.
// marker/* (account shapes, Figma section "54 · Account icon or shape") was added to both JSON files on 2026-12-25
// with the collection's values; the collection has it in every mode.
const cols = await figma.variables.getLocalVariableCollectionsAsync();
const out = {};
for (const c of cols) {
  if (c.name !== 'Rimu color') continue;
  const hex = v => { const h = x => Math.round(x*255).toString(16).padStart(2,'0').toUpperCase(); let s = '#'+h(v.r)+h(v.g)+h(v.b); if (v.a !== undefined && v.a < 0.999) s += h(v.a); return s; };
  const resolve = async (val, modeId, depth) => { if (val && val.type === 'VARIABLE_ALIAS' && depth < 5) { const t = await figma.variables.getVariableByIdAsync(val.id); const m = t.valuesByMode[modeId] !== undefined ? t.valuesByMode[modeId] : Object.values(t.valuesByMode)[0]; return resolve(m, modeId, depth+1); } return val; };
  for (const m of c.modes) out[m.name + ' ' + m.modeId] = {};
  for (const id of c.variableIds) {
    const v = await figma.variables.getVariableByIdAsync(id);
    if (v.resolvedType !== 'COLOR') continue;
    for (const m of c.modes) { const val = await resolve(v.valuesByMode[m.modeId], m.modeId, 0); out[m.name + ' ' + m.modeId][v.name] = val ? hex(val) : null; }
  }
}
return JSON.stringify(out);

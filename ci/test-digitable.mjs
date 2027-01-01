// Run the same import helpers as the offline page without a browser or private exports.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';

const html = readFileSync(new URL('../theme/digitable.html', import.meta.url), 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
const fields = {};
const {darkReader} = runInNewContext(script + '\n({darkReader})', {
  document: {getElementById: id => fields[id] ??= {}}
});
const value = fields.theme.value;
assert.ok(value.startsWith('codex-theme-v1:'));
const {variant, theme} = JSON.parse(value.slice('codex-theme-v1:'.length));
assert.equal(variant, 'dark');
assert.equal(theme.surface, '#19212b');
assert.equal(theme.accent, '#00e5e5');
const before = {
  enabled: false, enabledByDefault: false, detectDarkTheme: true,
  theme: {engine: 'staticTheme', darkSchemeBackgroundColor: '#000000', mode: 0, useFont: true},
  disabledFor: ['except.example'], enabledFor: [], automation: {enabled: true},
  customThemes: [{url: ['custom.example']}], syncSettings: false
};
const after = darkReader(before);
assert.ok(after.enabled && after.enabledByDefault && !after.detectDarkTheme);
assert.equal(after.theme.engine, 'dynamicTheme');
assert.equal(after.theme.mode, 1);
assert.equal(after.theme.darkSchemeBackgroundColor, theme.surface);
assert.equal(after.theme.darkSchemeTextColor, theme.ink);
assert.equal(after.theme.selectionColor, theme.accent);
assert.equal(before.theme.mode, 0);
assert.ok(after.theme.useFont);
for (const key of ['disabledFor', 'enabledFor', 'automation', 'customThemes', 'syncSettings']) {
  assert.deepEqual(after[key], before[key]);
}
assert.deepEqual(darkReader(after), after);
for (const invalid of [null, {}, {theme: {}}, {...before, disabledFor: 'no'}]) {
  assert.throws(() => darkReader(invalid), /Dark Reader/);
}

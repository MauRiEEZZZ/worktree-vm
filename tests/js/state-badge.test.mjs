// The card's badge: the state, where it comes from and how old it is. The
// functions are lifted out of the page and run without a browser.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';

const page = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', '..', 'dashboard', 'public', 'index.html'), 'utf8');
const source = name => page.match(new RegExp(`^function ${name}\\(.*?(?:\\}$|^\\})`, 'ms'))[0];
const stateBadge = vm.runInNewContext(`${source('esc')}\n${source('stateBadge')}\nstateBadge`);
const badge = s => stateBadge(s).replace(/<[^>]+>/g, '|').split('|').filter(Boolean);

test('state, source and age', () => {
  const at = ms => ({ stateSource: 'events', lastEventTs: Date.now() - ms });
  assert.deepEqual(badge({ state: 'waiting: permission', ...at(5_000) }), ['waiting: permission', 'events · 5s ago']);
  assert.deepEqual(badge({ state: 'finished', attached: true, ...at(150_000) }), ['finished · you are here', 'events · 2m ago']);
  assert.deepEqual(badge({ state: 'working', working: true, ...at(7_300_000) }), ['working', 'events · 2h ago']);
  assert.deepEqual(badge({ state: 'starting', working: true, stateSource: 'events', lastEventTs: null }), ['starting', 'events']);
  assert.deepEqual(badge({ state: 'interrupted', stateReason: 'permission_denied', ...at(0) })[0], 'denied');
  assert.deepEqual(badge({ state: 'interrupted', stateReason: 'stop', ...at(0) })[0], 'stopped');
  assert.deepEqual(badge({ state: 'waiting', stateSource: 'screen' }), ['waiting', 'screen']);
});

test('working shows as such; the page escapes what came from the log', () => {
  assert.match(stateBadge({ state: 'working', working: true }), /att-work/);
  assert.match(stateBadge({ state: 'finished' }), /att-idle/);
  assert.ok(!stateBadge({ state: '<img>' }).includes('<img>'));
});

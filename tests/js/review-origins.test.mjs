// The rules that decide which review requests the PR-review watcher follows. Pure
// functions, so no server: most specific entry wins, an origin not on the list is not
// followed, and the old single `review_owner` is one allow entry.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const { validOrigin, parseRules, mergeToggles, validToggles, matchOrigin } =
  require(join(dirname(fileURLToPath(import.meta.url)), '..', '..', 'dashboard', 'review-origins.js'));

const rulesOf = (env, owner) => parseRules(env, owner).rules;

test('allow an owner, deny one of its repositories: the more specific entry wins', () => {
  const r = rulesOf('owner-a=allow,owner-a/x=deny');
  assert.deepEqual(matchOrigin(r, 'owner-a/y'), { allowed: true, rule: 'owner-a=allow' });
  assert.deepEqual(matchOrigin(r, 'owner-a/x'), { allowed: false, rule: 'owner-a/x=deny' });
  assert.deepEqual(matchOrigin(r, 'owner-b/z'), { allowed: false, rule: null }, 'not on the list: not followed');
});

test('deny an owner, allow one repository: only that repository', () => {
  const r = rulesOf('owner-a=deny,owner-a/x=allow');
  assert.equal(matchOrigin(r, 'owner-a/x').allowed, true);
  assert.equal(matchOrigin(r, 'owner-a/y').allowed, false);
  assert.equal(matchOrigin(r, 'owner-a/y').rule, 'owner-a=deny', 'and the skip names the entry that decided it');
});

test('review_owner alone is one allow entry; an explicit entry for the same owner wins', () => {
  assert.deepEqual([...rulesOf('', 'Owner-A')], [['owner-a', 'allow']]);
  assert.equal(matchOrigin(rulesOf('', 'owner-a'), 'owner-a/anything').allowed, true);
  assert.equal(matchOrigin(rulesOf('owner-a=deny', 'owner-a'), 'owner-a/anything').allowed, false);
  assert.equal(matchOrigin(rulesOf('owner-a/x=deny', 'owner-a'), 'owner-a/x').allowed, false, 'deny entry still carves out of the owner');
});

test('nothing configured follows nothing', () => {
  assert.equal(parseRules('', '').rules.size, 0);
  assert.equal(matchOrigin(new Map(), 'owner-a/x').allowed, false);
});

test('names are case-insensitive', () => {
  const r = rulesOf('Owner-A=allow,OWNER-A/X=deny');
  assert.equal(matchOrigin(r, 'owner-A/y').allowed, true);
  assert.equal(matchOrigin(r, 'OWNER-a/x').allowed, false);
});

test('entries that cannot be read are reported, and an unreadable state denies', () => {
  const { rules, problems } = parseRules('a/b/c=allow,=allow,owner-a=maybe,owner-b,owner-c=allow', '');
  // an entry with a readable origin and an unreadable state is a deny, never a missing line:
  // dropping it would leave a broader allow covering what was meant to be excluded
  assert.deepEqual([...rules], [['owner-a', 'deny'], ['owner-b', 'deny'], ['owner-c', 'allow']]);
  assert.equal(problems.length, 4);
  const broad = parseRules('owner-a=allow,owner-a/x=denied', '').rules;
  assert.equal(matchOrigin(broad, 'owner-a/x').allowed, false, 'a misspelt deny still denies');
  assert.equal(matchOrigin(broad, 'owner-a/y').allowed, true);
  assert.equal(validOrigin('a b'), null);
  assert.equal(validOrigin('some_user-1a2b/repo'), 'some_user-1a2b/repo', 'Enterprise Managed User owners carry an underscore');
  assert.equal(validOrigin('_x/repo'), null);
  assert.equal(validOrigin('owner-a/my.repo_1'), 'owner-a/my.repo_1');
});

test('a toggle replaces the same config entry and is tagged as one; the rest keeps its source', () => {
  const eff = mergeToggles(rulesOf('owner-a=allow,owner-b=allow'), { 'owner-a': 'deny', 'owner-c/x': 'allow', 'bad/a/b': 'allow', 'owner-d': 'maybe' });
  assert.deepEqual(eff.get('owner-a'), { state: 'deny', source: 'toggle' });
  assert.deepEqual(eff.get('owner-b'), { state: 'allow', source: 'config' });
  assert.deepEqual(eff.get('owner-c/x'), { state: 'allow', source: 'toggle' });
  assert.equal(eff.size, 3, 'invalid toggle entries are ignored');
  assert.equal(matchOrigin(eff, 'owner-a/y').allowed, false);
  assert.equal(matchOrigin(eff, 'owner-c/x').allowed, true);
});

test('a toggle file with an entry that cannot be read is not valid as a whole', () => {
  assert.equal(validToggles({ 'owner-a': 'allow', 'owner-a/x': 'deny' }), true);
  assert.equal(validToggles({ 'owner-a/x': 'Deny' }), false, 'a misspelt deny must not be silently dropped');
  assert.equal(validToggles({ 'a/b/c': 'allow' }), false);
  assert.equal(validToggles([]), false);
  assert.equal(validToggles(null), false);
});

test('an entry without a state is a deny, and the same origin spelt twice resolves to the deny', () => {
  const r = parseRules('owner-a=allow,owner-a/x', '').rules;
  assert.equal(matchOrigin(r, 'owner-a/x').allowed, false, 'an entry with no state denies');
  const twice = parseRules('owner-a/x=deny,Owner-A/x=allow', '').rules;
  assert.equal(twice.get('owner-a/x'), 'deny');
  const eff = mergeToggles(new Map(), { 'Owner-A/x': 'allow', 'owner-a/x': 'deny' });
  assert.equal(eff.get('owner-a/x').state, 'deny', 'in a toggle file as well, whatever the order');
  const eff2 = mergeToggles(new Map(), { 'owner-a/x': 'deny', 'Owner-A/x': 'allow' });
  assert.equal(eff2.get('owner-a/x').state, 'deny');
});

test('a doubled = makes the state unreadable, which is a deny, not an unreadable origin', () => {
  const r = parseRules('owner-a=allow,owner-a/private==deny', '').rules;
  assert.equal(matchOrigin(r, 'owner-a/private').allowed, false);
  assert.equal(matchOrigin(r, 'owner-a/other').allowed, true);
});

test('review_owner is one owner: an owner/repo there is reported and ignored, so it cannot override a deny', () => {
  const { rules, problems } = parseRules('owner-a=deny', 'owner-a/private');
  assert.equal(matchOrigin(rules, 'owner-a/private').allowed, false);
  assert.equal(problems.length, 1);
});

test('an env entry whose origin cannot be read marks the rules unreadable, so the caller does not run on the rest', () => {
  const r = parseRules('owner-a=allow,owner-a/x/=deny', '');
  assert.equal(r.unreadable, true);
  assert.equal(parseRules('owner-a=allow,owner-a/x=deny', '').unreadable, false);
  assert.equal(parseRules('owner-a=allow,owner-a/x=denied', '').unreadable, false, 'an unreadable STATE is a deny, the rules stay readable');
});

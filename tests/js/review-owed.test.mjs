// The ledger says what is owed before anybody is told anything; delivery is proved, never inferred from a marker file.
// Pure module (dashboard/review-rounds.js), no I/O: every scenario is a plain object.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const { decide, routed, GRACE_MS } =
  require(join(dirname(fileURLToPath(import.meta.url)), '..', '..', 'dashboard', 'review-rounds.js'));

const A = 'a'.repeat(40), B = 'b'.repeat(40), C = 'c'.repeat(40);
const KEY = 'o/r#42';
const base = (over = {}) => ({
  ledgerKey: KEY, number: 42, now: 1_000_000,
  cur: { headSha: B, requestedAt: null },
  owners: [], sessionState: () => 'gone', noteExists: () => false, worktreeExists: () => false,
  sidOfName: n => `demo--${n}`,
  ...over,
});
const seen = (over = {}) => ({ sid: 'demo--review-42', headSha: A, round: 1, at: 1, ...over });
const live = [{ sid: 'demo--review-42', state: 'live' }];

test('a PR never seen is the ordinary first round', () => {
  assert.equal(decide(base({ prev: undefined })).first, true);
});

test('nothing new and nothing owed: the entry is left alone', () => {
  const r = decide(base({ prev: seen(), cur: { headSha: A, requestedAt: null } }));
  assert.equal(r.route, null);
  assert.deepEqual(r.entry, seen());
});

test('new commits with a live owner: the round is owed in the ledger FIRST, then the note goes to the owner', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  assert.equal(r.entry.owed.round, 2);
  assert.equal(r.entry.owed.since, A);
  assert.equal(r.entry.owed.moved, true);
  assert.equal(r.entry.headSha, B, 'the ledger already says the head moved');
  assert.equal(r.route.kind, 'note');
  assert.equal(r.route.sid, 'demo--review-42');
  assert.match(r.route.text, /new commits since aaaaaaaa — review round 2/);
  assert.equal(routed(r.entry, r.route, 5).owed.to, 'demo--review-42');
});

test('new commits and nobody live: a fresh review-<n>-r<round>, owed in the ledger until its worktree exists', () => {
  const r = decide(base({ prev: seen(), owners: [{ sid: 'demo--review-42', state: 'stopped' }] }));
  assert.equal(r.route.kind, 'start');
  assert.equal(r.route.name, 'review-42-r2');
  assert.equal(r.route.since, A);
  const e = routed(r.entry, r.route, 1_000_000);
  const w = decide(base({ prev: e, now: 1_000_000 + 5000, cur: { headSha: B, requestedAt: null } }));
  assert.equal(w.route, null, 'wt-new has not made the worktree yet: wait');
  assert.ok(w.entry.owed && w.entry.owed.start);
  const d = decide(base({ prev: e, now: 1_000_000 + 6000, worktreeExists: n => n === 'review-42-r2' }));
  assert.equal(d.entry.owed, undefined);
  assert.equal(d.entry.sid, 'demo--review-42-r2');
  assert.equal(d.route, null);
});

test('a start whose wt-new failed is tried again after the grace period, not recorded as done', () => {
  const r = decide(base({ prev: seen() }));
  const e = routed(r.entry, r.route, 1_000_000);
  const later = decide(base({ prev: e, now: 1_000_000 + GRACE_MS + 1 }));
  assert.equal(later.route.kind, 'start');
  assert.equal(later.route.name, 'review-42-r2');
});

test('a note whose recipient is then removed (wt-rm took the file with it) is routed again, not lost', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const g = decide(base({ prev: e, sessionState: () => 'gone', noteExists: () => false }));
  assert.equal(g.route.kind, 'start');
  assert.equal(g.route.since, A, 'from where the lost round started');
});

test('a note that is gone while its session still exists was acknowledged: delivered', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const a = decide(base({ prev: e, sessionState: () => 'live', noteExists: () => false }));
  assert.equal(a.entry.owed, undefined);
  assert.equal(a.route, null);
});

test('a recipient that stops (or is parked) after the hand-off: the note is dropped and the round routed again', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const s = decide(base({ prev: e, sessionState: () => 'stopped', noteExists: () => true }));
  assert.equal(s.dropNote, 'demo--review-42');
  assert.equal(s.route.kind, 'start');
});

test('a live recipient that has not read the note: nothing to do, still owed', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const w = decide(base({ prev: e, sessionState: () => 'live', noteExists: () => true }));
  assert.equal(w.route, null);
  assert.ok(w.entry.owed);
});

test('a second push before the first round was read: it grows, the diff base stays', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const g = decide(base({ prev: e, cur: { headSha: C, requestedAt: null }, sessionState: () => 'live', noteExists: () => true, owners: live }));
  assert.equal(g.entry.owed.round, 2, 'still round 2');
  assert.equal(g.entry.owed.since, A, 'A..C, not B..C');
  assert.equal(g.route.kind, 'note', 'the note is rewritten');
  assert.match(g.route.text, /since aaaaaaaa/);
});

test('a re-request on the same commit does not replace an owed round that has commits', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const g = decide(base({ prev: e, cur: { headSha: B, requestedAt: '2030-01-01T00:00:00Z' }, sessionState: () => 'live', noteExists: () => true, owners: live }));
  assert.equal(g.entry.owed.moved, true, 'still a diff round: A..B is owed');
  assert.equal(g.entry.owed.since, A);
});

test('a re-request after the ledger time on an unchanged head is a round with no diff, and the same request is not a second one', () => {
  const t1 = '2030-01-01T00:00:00Z';
  const r = decide(base({ prev: seen({ at: Date.parse('2029-01-01T00:00:00Z'), headSha: B }), cur: { headSha: B, requestedAt: t1 } }));
  assert.equal(r.entry.owed.moved, false);
  assert.equal(r.entry.owed.round, 2);
  assert.equal(r.route.kind, 'start');
  assert.equal(r.entry.requestedAt, t1);
  const e = routed(r.entry, r.route, 1);
  const done = decide(base({ prev: e, cur: { headSha: B, requestedAt: t1 }, worktreeExists: n => n === 'review-42-r2' }));
  assert.equal(done.entry.owed, undefined);
  const again = decide(base({ prev: done.entry, cur: { headSha: B, requestedAt: t1 } }));
  assert.equal(again.route, null, 'the same request does not start another round');
});

test('a PR the watcher never reviewed is a first review, never a repeat, and never reuses a taken name', () => {
  const prev = { headSha: A, round: 1, at: 1, skipped: 'session-exists' };
  const r = decide(base({ prev, owners: [{ sid: 'demo--mine', state: 'stopped' }], worktreeExists: n => n === 'review-42' }));
  assert.equal(r.entry.owed.fresh, true);
  assert.equal(r.entry.owed.round, 1);
  assert.equal(r.route.name, 'review-42-r2', 'review-42 is taken by something else');
  assert.equal(r.route.fresh, true);
});

test('a worktree of the owed name that is already there means an earlier attempt got that far: delivered, nothing started', () => {
  const r = decide(base({ prev: seen(), worktreeExists: n => n === 'review-42-r2' }));
  assert.equal(r.route, null);
  assert.equal(r.entry.owed, undefined);
  assert.equal(r.entry.sid, 'demo--review-42-r2');
});

test('a failed start keeps the round owed: the entry has the new head AND owed, the next poll tries again', () => {
  const r = decide(base({ prev: seen() }));
  assert.equal(r.entry.headSha, B);
  assert.ok(r.entry.owed);
  const next = decide(base({ prev: r.entry, cur: { headSha: B, requestedAt: null } }));
  assert.equal(next.route.kind, 'start', 'owed without a start recorded is routed again');
});

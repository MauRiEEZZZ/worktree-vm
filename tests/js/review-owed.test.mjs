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
  assert.match(r.route.text, /new commits since aaaaaaaa \(head bbbbbbbb\) — review round 2/);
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

test('a note the session acknowledged (the card said so, with the text it showed) is delivered', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const a = decide(base({ prev: e, sessionState: () => 'live', noteExists: () => false, ackedText: () => r.route.text }));
  assert.equal(a.entry.owed, undefined);
  assert.equal(a.route, null);
});

test('a note that is merely gone (wt-rm, a stray rm) was not read: written again for a live recipient, a new session for the rest', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const g = decide(base({ prev: e, sessionState: () => 'live', noteExists: () => false, ackedText: () => null, owners: live }));
  assert.ok(g.entry.owed, 'still owed');
  assert.equal(g.route.kind, 'note');
  assert.equal(g.route.sid, 'demo--review-42');
});

test('an acknowledgement of an OLD note does not clear the round that grew since (the card showed the text before the rewrite)', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const grown = decide(base({ prev: e, cur: { headSha: C, requestedAt: null }, sessionState: () => 'live', noteExists: () => true, ackedText: () => null, owners: live }));
  assert.equal(grown.entry.owed.dirty, true);
  const stale = decide(base({ prev: grown.entry, cur: { headSha: C, requestedAt: null }, sessionState: () => 'live', noteExists: () => true, ackedText: () => r.route.text, owners: live }));
  assert.ok(stale.entry.owed, 'the old text was acknowledged; the newer commits were not');
  assert.equal(stale.route.kind, 'note');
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

test('a worktree of the owed name that is already there is not ours: the next free name is used and the round recorded under it', () => {
  const r = decide(base({ prev: seen(), worktreeExists: n => n === 'review-42-r2' }));
  assert.equal(r.route.kind, 'start');
  assert.equal(r.route.name, 'review-42-r3');
  assert.equal(r.route.round, 3);
  const e = routed(r.entry, r.route, 1);
  assert.equal(e.round, 3, 'the ledger says round 3: the next round is r4, never a name that collides');
  assert.equal(e.owed.round, 3);
});

test('a first review that had to take review-42-r2 makes the next round r3, not r2', () => {
  const prev = { headSha: A, round: 1, at: 1, skipped: 'session-exists' };
  const r = decide(base({ prev, owners: [], worktreeExists: n => n === 'review-42' }));
  const e = routed(r.entry, r.route, 1);                                  // started as review-42-r2, recorded as round 2
  const d = decide(base({ prev: e, now: 2_000_000, worktreeExists: n => n === 'review-42' || n === 'review-42-r2' }));
  assert.equal(d.entry.sid, 'demo--review-42-r2');
  const next = decide(base({ prev: d.entry, now: 3_000_000, cur: { headSha: C, requestedAt: null }, worktreeExists: n => n === 'review-42' || n === 'review-42-r2' }));
  assert.equal(next.route.name, 'review-42-r3', 'the second push starts a session; it is not taken as already delivered');
});

test('a push while the new session is still being created: the session started at B has not seen C, so C is a round of its own', () => {
  const r = decide(base({ prev: seen() }));
  const e = routed(r.entry, r.route, 1_000_000);
  assert.equal(e.owed.start.sha, B);
  const grown = decide(base({ prev: e, now: 1_000_000 + 5000, cur: { headSha: C, requestedAt: null } }));
  assert.equal(grown.route, null, 'still waiting for the worktree');
  const done = decide(base({ prev: grown.entry, now: 1_000_000 + 9000, cur: { headSha: C, requestedAt: null }, worktreeExists: n => n === 'review-42-r2' }));
  assert.equal(done.entry.sid, 'demo--review-42-r2');
  assert.equal(done.entry.owed.round, 3, 'round 3 is owed');
  assert.equal(done.entry.owed.since, B, 'from where the started session began');
  assert.equal(done.route.kind, 'start');
});

test('an owed round that grows is told to the same live recipient; a different live recipient replaces the old note', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const other = [{ sid: 'demo--feat-y', state: 'live' }, ...live];
  const same = decide(base({ prev: e, cur: { headSha: C, requestedAt: null }, sessionState: () => 'live', noteExists: () => true, owners: other }));
  assert.equal(same.route.sid, 'demo--review-42', 'the recipient that already has the note keeps it');
  assert.equal(same.dropNote ?? null, null);
  const moved = decide(base({ prev: e, cur: { headSha: C, requestedAt: null }, sessionState: s => s === 'demo--review-42' ? 'live' : 'live', noteExists: () => true, owners: [{ sid: 'demo--feat-y', state: 'live' }] }));
  assert.equal(moved.route.sid, 'demo--feat-y');
  assert.equal(moved.dropNote, 'demo--review-42', 'and the note left behind is dropped');
});

test('a re-request that arrives while a round is owed is recorded, so the acknowledging poll does not start another round for it', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const t1 = '2030-01-01T00:00:00Z';
  const grown = decide(base({ prev: e, cur: { headSha: B, requestedAt: t1 }, sessionState: () => 'live', noteExists: () => true, owners: live }));
  assert.equal(grown.entry.requestedAt, t1);
  const acked = decide(base({ prev: routed(grown.entry, grown.route, 2), cur: { headSha: B, requestedAt: t1 }, sessionState: () => 'live', noteExists: () => false, ackedText: () => grown.route.text }));
  assert.equal(acked.entry.owed, undefined);
  const after = decide(base({ prev: acked.entry, cur: { headSha: B, requestedAt: t1 } }));
  assert.equal(after.route, null, 'the same request is not a new round');
});

test('a failed start keeps the round owed: the entry has the new head AND owed, the next poll tries again', () => {
  const r = decide(base({ prev: seen() }));
  assert.equal(r.entry.headSha, B);
  assert.ok(r.entry.owed);
  const next = decide(base({ prev: r.entry, cur: { headSha: B, requestedAt: null } }));
  assert.equal(next.route.kind, 'start', 'owed without a start recorded is routed again');
});

test('the poll that finds the worktree and also sees a newer push: the round starts from where the session started', () => {
  const r = decide(base({ prev: seen() }));
  const e = routed(r.entry, r.route, 1_000_000);                         // started at B
  const grown = decide(base({ prev: e, now: 1_000_000 + 5000, cur: { headSha: C, requestedAt: null } }));
  const D = 'd'.repeat(40);
  const done = decide(base({ prev: grown.entry, now: 1_000_000 + 9000, cur: { headSha: D, requestedAt: null }, worktreeExists: n => n === 'review-42-r2' }));
  assert.equal(done.entry.owed.since, B, 'B..D, not C..D');
  assert.equal(done.entry.owed.moved, true);
});

test('the poll that finds the worktree and also sees a re-request on the same head: a round that reads the threads, from the started head', () => {
  const r = decide(base({ prev: seen() }));
  const e = routed(r.entry, r.route, 1_000_000);
  const done = decide(base({ prev: e, now: 1_000_000 + 9000, cur: { headSha: B, requestedAt: '2030-01-01T00:00:00Z' }, worktreeExists: n => n === 'review-42-r2' }));
  assert.equal(done.entry.owed.moved, false, 'no new commits: it is not told to diff');
  assert.equal(done.entry.owed.since, B);
});

test('a round that moves to another live recipient clears the old one in the SAVED entry, so its note being dropped cannot read as an acknowledgement', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const m = decide(base({ prev: e, cur: { headSha: C, requestedAt: null }, sessionState: () => 'live', noteExists: () => true, owners: [{ sid: 'demo--feat-y', state: 'live' }] }));
  assert.equal(m.dropNote, 'demo--review-42');
  assert.ok(!m.entry.owed.to, 'the saved entry no longer says it was told');
});

test('an acknowledgement of the OLD text (the card was open before the rewrite) does not clear the commits that came after it', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e1 = routed(r.entry, r.route, 1);                                      // told about A..B
  const g = decide(base({ prev: e1, cur: { headSha: C, requestedAt: null }, sessionState: () => 'live', noteExists: () => true, ackedText: () => null, owners: live }));
  const e2 = routed(g.entry, g.route, 2);                                      // the note was rewritten for A..C
  assert.notEqual(g.route.text, r.route.text, 'the rewritten note differs from the one the open card shows');
  const stale = decide(base({ prev: e2, cur: { headSha: C, requestedAt: null }, sessionState: () => 'live', noteExists: () => true, ackedText: () => r.route.text, owners: live }));
  assert.ok(stale.entry.owed, 'still owed');
});

test('an acknowledgement counts even when the session was removed before the poll saw it', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const a = decide(base({ prev: e, sessionState: () => 'gone', noteExists: () => false, ackedText: () => r.route.text }));
  assert.equal(a.entry.owed, undefined);
  assert.equal(a.route, null, 'no duplicate review-42-r2');
});

test('rounds delivered by note are counted: a PR a dev session has gets round 2, 3, not round 1 each time', () => {
  let e = { headSha: A, round: 1, at: 1, skipped: 'session-exists' };           // a dev session has it, the watcher never reviewed
  const heads = [B, C, 'd'.repeat(40)];
  const rounds = [];
  for (const h of heads) {
    const r = decide(base({ prev: e, cur: { headSha: h, requestedAt: null }, owners: [{ sid: 'demo--mine', state: 'live' }] }));
    rounds.push(r.entry.owed.round);
    const told = routed(r.entry, r.route, 1);
    e = decide(base({ prev: told, cur: { headSha: h, requestedAt: null }, sessionState: () => 'live', noteExists: () => false, ackedText: () => r.route.text })).entry;
  }
  assert.deepEqual(rounds, [1, 2, 3]);
});

test('a re-request that arrives while the session is being created is a round of its own once the worktree appears', () => {
  const r = decide(base({ prev: seen({ requestedAt: '2029-01-01T00:00:00Z' }), owners: [] }));
  const e = routed(r.entry, r.route, 1_000_000);                                 // started at B, answering the request of 2029
  const mid = decide(base({ prev: e, now: 1_000_000 + 5000, cur: { headSha: B, requestedAt: '2030-01-01T00:00:00Z' } }));
  assert.equal(mid.entry.requestedAt, '2030-01-01T00:00:00Z', 'an in-between poll moves the entry forward');
  const done = decide(base({ prev: mid.entry, now: 1_000_000 + 9000, cur: { headSha: B, requestedAt: '2030-01-01T00:00:00Z' }, worktreeExists: n => n === 'review-42-r2' }));
  assert.ok(done.entry.owed, 'the request the session did not answer is still owed');
  assert.equal(done.entry.owed.moved, false);
});

test('a leftover branch of the name counts as taken: the next free name is used', () => {
  const r = decide(base({ prev: seen(), nameTaken: n => n === 'review-42-r2' }));
  assert.equal(r.route.name, 'review-42-r3');
});

test('an acknowledgement and a push in the same poll: the next round is round 2, not a first review again', () => {
  const r = decide(base({ prev: { headSha: A, round: 1, at: 1, skipped: 'session-exists' }, owners: [{ sid: 'demo--mine', state: 'live' }] }));
  const told = routed(r.entry, r.route, 1);
  const both = decide(base({ prev: told, cur: { headSha: C, requestedAt: null }, sessionState: () => 'live', noteExists: () => false, ackedText: () => r.route.text }));
  assert.equal(both.entry.owed.round, 2);
  assert.equal(both.entry.owed.fresh, false);
});

test('a start whose request time is unknown still compares a later re-request with when the start was made', () => {
  const r = decide(base({ prev: seen({ requestedAt: undefined }), owners: [] }));
  const e = routed(r.entry, r.route, 1_000_000);
  delete e.owed.start.req;
  const done = decide(base({ prev: e, now: 1_000_000 + 9000, cur: { headSha: B, requestedAt: new Date(1_000_000 + 5000).toISOString() }, worktreeExists: n => n === 'review-42-r2' }));
  assert.ok(done.entry.owed, 'a request after the start is still owed');
});

test('a PR that left the search with an unread round: the head goes back to where the round started, so a later request is not told nothing is new', () => {
  const r = decide(base({ prev: seen(), owners: live }));                       // A reviewed, B pushed, A..B owed as a note
  const e = routed(r.entry, r.route, 1);
  const gone = decide(base({ prev: e, cur: { headSha: B, requestedAt: null }, absent: true, sessionState: () => 'live', noteExists: () => true }));
  assert.equal(gone.entry.owed, undefined);
  assert.equal(gone.entry.headSha, A, 'back to A');
  assert.equal(gone.dropNote, 'demo--review-42');
  // the author asks again at B: A..B is a round again, with commits
  const again = decide(base({ prev: gone.entry, cur: { headSha: B, requestedAt: '2030-01-01T00:00:00Z' }, owners: live }));
  assert.equal(again.entry.owed.moved, true);
  assert.equal(again.entry.owed.since, A);
});

test('a PR that left the search AFTER its round was acknowledged (or its session exists) keeps what was delivered', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const acked = decide(base({ prev: e, cur: { headSha: B, requestedAt: null }, absent: true, sessionState: () => 'live', noteExists: () => false, ackedText: () => r.route.text }));
  assert.equal(acked.entry.headSha, B, 'delivered: B stays reviewed');
  assert.equal(acked.entry.noted, true);
  assert.equal(acked.consumedAck, 'demo--review-42');
  const s2 = decide(base({ prev: seen(), owners: [] }));
  const e2 = routed(s2.entry, s2.route, 1);
  const started = decide(base({ prev: e2, cur: { headSha: B, requestedAt: null }, absent: true, worktreeExists: n => n === 'review-42-r2' }));
  assert.equal(started.entry.sid, 'demo--review-42-r2');
  assert.equal(started.entry.headSha, B);
});

test('1: a session started at B, C pushed while it was created, the PR left the search: the entry goes back to B, so C is not "reviewed"', () => {
  const r = decide(base({ prev: seen() }));
  const e = routed(r.entry, r.route, 1_000_000);                                   // started at B
  const grown = decide(base({ prev: e, now: 1_000_000 + 5000, cur: { headSha: C, requestedAt: null } }));
  const gone = decide(base({ prev: grown.entry, now: 1_000_000 + 9000, cur: { headSha: C, requestedAt: null }, absent: true, worktreeExists: n => n === 'review-42-r2' }));
  assert.equal(gone.entry.headSha, B, 'B was reviewed, C was not');
  const back = decide(base({ prev: gone.entry, now: 2_000_000, cur: { headSha: C, requestedAt: '2030-01-01T00:00:00Z' }, owners: [] }));
  assert.equal(back.entry.owed.since, B);
  assert.equal(back.entry.owed.moved, true, 'B..C is a diff round');
});

test('2: a first review never delivered, and an unread re-request round, are not lost when the PR leaves the search and returns', () => {
  const first = decide(base({ prev: { headSha: A, round: 1, at: 1, skipped: 'session-exists' }, owners: [] }));
  const gone1 = decide(base({ prev: routed(first.entry, first.route, 1), cur: { headSha: B, requestedAt: null }, absent: true }));
  assert.ok(gone1.entry && gone1.entry.owed && gone1.entry.owed.fresh, 'the first review stays owed: nothing earlier to roll back to, and no "session already exists" read from metadata later');
  const comes = decide(base({ prev: gone1.entry, now: 1_000_000 + 10 * 60 * 1000, cur: { headSha: B, requestedAt: null } }));
  assert.equal(comes.route.kind, 'start', 'back in the search, the owed first review is started again');
  const t1 = '2030-01-01T00:00:00Z';
  const rr = decide(base({ prev: seen({ headSha: B, requestedAt: '2029-01-01T00:00:00Z' }), cur: { headSha: B, requestedAt: t1 }, owners: live }));
  const told = routed(rr.entry, rr.route, 1);
  const gone2 = decide(base({ prev: told, cur: { headSha: B, requestedAt: t1 }, absent: true, sessionState: () => 'live', noteExists: () => true }));
  assert.equal(gone2.entry.requestedAt, '2029-01-01T00:00:00Z', 'the request is open again');
  const back = decide(base({ prev: gone2.entry, cur: { headSha: B, requestedAt: t1 }, owners: live }));
  assert.ok(back.entry.owed, 'the same request is a round again');
});

test('3: a failed request lookup on the poll that finds the worktree does not clear a re-request that arrived while it was created', () => {
  const r = decide(base({ prev: seen({ requestedAt: '2029-01-01T00:00:00Z' }), owners: [] }));
  const e = routed(r.entry, r.route, 1_000_000);
  const mid = decide(base({ prev: e, now: 1_000_000 + 5000, cur: { headSha: B, requestedAt: '2030-01-01T00:00:00Z' } }));
  const done = decide(base({ prev: mid.entry, now: 1_000_000 + 9000, cur: { headSha: B, requestedAt: null }, worktreeExists: n => n === 'review-42-r2' }));
  assert.ok(done.entry.owed, 'the request the entry has seen and the session did not answer is still owed');
});

test('4: a failed lookup on the poll that starts the session does not make the same request look new afterwards', () => {
  const r = decide(base({ prev: seen({ requestedAt: '2029-01-01T00:00:00Z' }), cur: { headSha: B, requestedAt: null }, owners: [] }));
  const T0 = Date.parse('2029-07-01T00:00:00Z');                                  // the start is made after the request of 2029-06-01
  const e = routed(r.entry, r.route, T0);
  assert.equal(e.owed.start.req, null);
  const done = decide(base({ prev: e, now: T0 + 9000, cur: { headSha: B, requestedAt: '2029-06-01T00:00:00Z' }, worktreeExists: n => n === 'review-42-r2' }));
  assert.equal(done.entry.owed, undefined, 'a request older than the start is not a new round');
});

test('5: a force-push back to where the unread round started is no diff', () => {
  const r = decide(base({ prev: seen(), owners: live }));
  const e = routed(r.entry, r.route, 1);
  const back = decide(base({ prev: e, cur: { headSha: A, requestedAt: null }, sessionState: () => 'live', noteExists: () => true, owners: live }));
  assert.equal(back.entry.owed.moved, false);
  assert.match(back.route.text, /no new commits/);
});

test('a push that is reverted while the session is created is not an extra round', () => {
  const r = decide(base({ prev: seen() }));
  const e = routed(r.entry, r.route, 1_000_000);                                   // started at B
  const mid = decide(base({ prev: e, now: 1_000_000 + 5000, cur: { headSha: C, requestedAt: null } }));
  const done = decide(base({ prev: mid.entry, now: 1_000_000 + 9000, cur: { headSha: B, requestedAt: null }, worktreeExists: n => n === 'review-42-r2' }));
  assert.equal(done.entry.owed, undefined, 'back at B: nothing newer than what the session saw');
  assert.equal(done.route, null);
});

test('a start that expired without its worktree is flagged as a gap', () => {
  const r = decide(base({ prev: seen() }));
  const e = routed(r.entry, r.route, 1_000_000);
  assert.equal(decide(base({ prev: e, now: 1_000_000 + GRACE_MS + 1 })).retriedStart, true);
  assert.ok(!decide(base({ prev: e, now: 1_000_000 + 5000 })).retriedStart);
});

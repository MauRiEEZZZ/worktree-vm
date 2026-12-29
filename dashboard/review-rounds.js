'use strict';
// Which review round a PR is OWED, and whether it has been delivered. Pure functions, no I/O: server.js reads the
// ledger, the sessions and the files, calls decide(), and does what it says.
//
// Why this exists. A repeat round used to be inferred from marker files: "a hand-off was written to <sid>.handoff, so the
// round is handled". Other commands overwrite, delete or let those files expire (a session's own wt-handoff, --clear,
// wt-rm, the dashboard's done button), so rounds were lost, restarted twice, or recorded as handled with nobody told.
// Here the ledger entry says what is owed, durably, BEFORE anybody is told anything:
//
//   entry = { headSha, round, at, requestedAt?, sid?, noted?, skipped?, error?,
//             owed?: { round, since, moved, fresh, head, requestedAt?, priorReq?, to?, noteText?, dirty?,
//                      start?: { name, at, sha, req } } }
//   headSha     the newest head SEEN; owed.since is where the unread diff starts (headSha goes back to it if the round is dropped)
//   requestedAt GitHub's time of the latest review request seen; owed.priorReq the one before this round (rolled back with it)
//   noted       a round was delivered by a note once: the PR is no longer a first review
//   start.sha / start.req  the head and the request time the started session answered: delivery compares what came after
//
// `owed` goes away only on proof of delivery:
//   - a session for that round exists (its worktree is there), or
//   - the session it was written to ACKNOWLEDGED that very note (the dashboard's "read" click records the text it showed).
// A note file that is merely gone (wt-rm, a stray rm) is not an acknowledgement, and neither is a recipient that is stopped or
// parked: both route the round again, and an acknowledgement of an older text never clears commits that came after it.

const GRACE_MS = 3 * 60 * 1000;   // how long a detached wt-new gets to make its worktree before the start is tried again

function nameFor(number, round) { return round > 1 ? `review-${number}-r${round}` : `review-${number}`; }

// What a running session is told about a repeat round (one line, it is shown on the dashboard).
function noteText(ledgerKey, owed) {
  const sha = String(owed.since || '').slice(0, 8);
  const head = String(owed.head || '').slice(0, 8);
  const n = String(ledgerKey).split('#')[1];
  // the head the note is about is IN the text: a note rewritten for a newer push must differ from the one a card already shows,
  // or an acknowledgement of the old text would clear the newer commits
  if (owed.fresh) return `${ledgerKey} moved on (head ${head}) and the PR-review watcher asks for a review of it, round ${owed.round}: nobody has reviewed this PR here yet. Read the PR and its review threads (gh pr view ${n}, gh pr diff ${n}) and review it.`;
  const how = ` If your branch is a copy of the PR's: git fetch origin pull/${n}/head, then FETCH_HEAD is the PR head.`;
  return (owed.moved
    ? `${ledgerKey} has new commits since ${sha} (head ${head}) — review round ${owed.round}. Re-read the review threads first (EXISTING REVIEWS in your opening prompt): others may have commented since.`
    : `${ledgerKey}: review re-requested with no new commits since ${sha} (head ${head}${owed.requestedAt ? `, requested ${owed.requestedAt}` : ''}) — review round ${owed.round}. Read the new replies in the review threads first (EXISTING REVIEWS in your opening prompt) and check each earlier finding against the answer it got.`) + how;
}

// p.prev          the ledger entry (undefined for a PR never seen)
// p.cur           { headSha, requestedAt }  requestedAt: GitHub's time of the latest review request from the user, ISO, or null
// p.absent        true when the PR is no longer in the search (merged, closed, the request withdrawn): nothing new is looked at,
//                 what was delivered is settled, and what is still owed is dropped WITH the diff base rolled back
// p.now           ms
// p.ledgerKey     'owner/repo#n', p.number
// p.owners        [{ sid, state: 'live'|'stopped' }]  sessions that belong to the PR, newest first (gone ones left out)
// p.sessionState  sid -> 'live' | 'stopped' | 'gone'
// p.noteExists    sid -> bool   (the watcher's note file for that session)
// p.ackedText     sid -> the text of the note that session's card acknowledged, or null
// p.worktreeExists name -> bool (a review session of that name has its worktree)
// p.nameTaken      name -> bool (optional: also true for a leftover local branch of that name; default worktreeExists)
// Returns { entry, route, dropNote, consumedAck, events, first }:
//   first     true when the PR was never seen: the caller starts round one the ordinary way
//   entry     the ledger entry to WRITE FIRST
//   route     null, or what must be done now: { kind: 'note', sid, text } or { kind: 'start', name, round, since, moved, fresh }
//   dropNote  a sid whose note file should be removed (it was rerouted away from a recipient that is not live)
//   consumedAck a sid whose acknowledgement was just counted: its .round-ack file has done its job
//   events    lines for the log
function decide(p) {
  const { prev, cur, now, ledgerKey, number } = p;
  const events = [];
  if (!prev) return { first: true, events };
  const state = sid => (p.sessionState ? p.sessionState(sid) : 'gone');
  const taken = n => (p.nameTaken ? p.nameTaken(n) : p.worktreeExists(n));   // a worktree OR a leftover branch of that name
  let owed = prev.owed ? { ...prev.owed } : null;
  let sid = prev.sid;
  let dropNote = null;
  let delivered = null;       // { sha, round, req }: a start that completed in this call, the head it was started at and the request time it answered
  let noted = false;          // a round was acknowledged in this call
  let consumedAck = null;
  let retriedStart = false;   // a start expired without its worktree: it is tried again, and that is a gap worth showing

  // 1. Is what was owed delivered?
  if (owed && owed.start) {
    if (p.worktreeExists(owed.start.name)) {
      sid = sidOfName(p, owed.start.name); events.push(`round ${owed.round} delivered: ${owed.start.name} exists`);
      delivered = { sha: owed.start.sha, round: owed.round, req: owed.start.req || new Date(owed.start.at).toISOString(), reqGuessed: !owed.start.req }; owed = null;
    }
    else if (now - owed.start.at > GRACE_MS) { events.push(`${owed.start.name} was not created within ${Math.round(GRACE_MS / 1000)}s — starting it again`); owed.start = null; retriedStart = true; }
    else events.push(`${owed.start.name} is being created — waiting`);
  } else if (owed && owed.to) {
    // Acknowledged means somebody SAID so about THIS note: the dashboard writes the text it showed next to the click. A note
    // that is merely gone (wt-rm, a stray rm, a failed rewrite) was not read, and neither is one that was rewritten since.
    const st = state(owed.to);
    const ack = p.ackedText ? p.ackedText(owed.to) : null;
    // an acknowledgement counts even if the session was removed before this poll saw it: it was read
    if (ack && owed.noteText && ack === owed.noteText && !owed.dirty) { events.push(`round ${owed.round} acknowledged by ${owed.to}`); consumedAck = owed.to; owed = null; noted = true; }
    else if (st === 'gone') { events.push(`${owed.to} is gone — round ${owed.round} is routed again`); owed.to = null; }
    else if (st !== 'live') { events.push(`${owed.to} is not running — round ${owed.round} is routed again`); dropNote = owed.to; owed.to = null; }
    else if (!p.noteExists(owed.to)) { events.push(`the note for ${owed.to} is gone and was not acknowledged — it is written again`); owed.to = null; }
  }

  // The PR left the search: settle what was delivered above, drop what is still owed. headSha goes back to where the unread round
  // started: it was the newest head SEEN, and keeping it would make the unread commits look reviewed (a later re-request would be
  // told there is nothing new to read).
  if (p.absent) {
    const entry = { ...prev };
    delete entry.error;
    if (sid) entry.sid = sid;
    if (noted) entry.noted = true;
    // a start that was delivered here answered the head and the request it was started at: what the entry says came after that is
    // not settled by it (a push while it was being created), so the entry goes back to what that session saw
    if (delivered && delivered.sha) { entry.headSha = delivered.sha; if (delivered.req && !delivered.reqGuessed) entry.requestedAt = delivered.req; }
    if (owed) {
      if (owed.to) dropNote = owed.to;
      if (owed.fresh && !sid && !entry.noted) {
        // A first review that was never delivered stays owed: there is no earlier review to fall back to, and nothing to roll back
        // to either. When the PR comes back it is started (or told) like any owed round; deleting the entry instead would let the
        // first-look path read the metadata of a session that never got its worktree as "a session already exists".
        entry.owed = owed;
        events.push(`no longer asking for a review — the first review (round ${owed.round}) was never delivered: it stays owed`);
        return { entry, route: null, dropNote: null, consumedAck, events };
      }
      if (owed.since) entry.headSha = owed.since;
      if (owed.priorReq !== undefined) { if (owed.priorReq) entry.requestedAt = owed.priorReq; else delete entry.requestedAt; }   // the request it answered is open again
      events.push(`no longer asking for a review — round ${owed.round} is dropped${owed.since ? `, the head goes back to ${String(owed.since).slice(0, 8)}` : ''}`);
      owed = null;
    }
    delete entry.owed;
    return { entry, route: null, dropNote, consumedAck, events };
  }

  // 2. What is new since the entry was written?
  const moved = !!cur.headSha && cur.headSha !== prev.headSha;
  let known = prev.requestedAt ? Date.parse(prev.requestedAt) : (prev.at || 0);
  if (delivered && delivered.req) known = Date.parse(delivered.req);   // not the time an in-between poll moved the entry to
  // (on the poll that finds a started session the request time may be unknown this time — a failed lookup — and the entry's
  // own is then the newest we know, never "nothing")
  const reqNow = delivered ? (cur.requestedAt || prev.requestedAt || null) : (cur.requestedAt || null);
  const reRequest = !!reqNow && Date.parse(reqNow) > known;
  if (owed && (moved || reRequest)) {
    // an owed round is never replaced by a newer event: it grows (the diff base stays where the unread one started)
    owed.head = cur.headSha || owed.head;
    if (!owed.fresh && owed.since && cur.headSha) owed.moved = cur.headSha !== owed.since;   // a force-push back to where it started is no diff
    else if (moved) owed.moved = true;
    if (cur.requestedAt) owed.requestedAt = cur.requestedAt;
    if (owed.to) owed.dirty = true;                                // the note it holds is out of date
    events.push(`${moved ? 'new commits' : 're-request'} while round ${owed.round} is still owed — it grows, it is not replaced`);
  } else if (!owed && delivered && delivered.sha && ((cur.headSha && cur.headSha !== delivered.sha) || reRequest)) {
    // The session that was just found was started at an older head than the PR has now (a push, or a re-request, while it was
    // being created): it has not seen what came after, which is a round of its own from where that session started. Never from
    // prev.headSha, which is already a later head.
    const newer = !!cur.headSha && cur.headSha !== delivered.sha;
    owed = { round: delivered.round + 1, since: delivered.sha, moved: newer, fresh: false, head: cur.headSha, requestedAt: cur.requestedAt || null, priorReq: delivered.req && !delivered.reqGuessed ? delivered.req : (prev.requestedAt || null) };
    events.push(`the session was started at ${delivered.sha.slice(0, 8)} but ${newer ? `the head is ${cur.headSha.slice(0, 8)} now` : 'the review was requested again'} — round ${owed.round} is owed from there`);
  } else if (!owed && !delivered && (moved || reRequest)) {
    const fresh = !sid && !prev.noted && !noted;                             // nobody the watcher reached has looked at this PR (a note delivered counts)
    const round = fresh ? 1 : (prev.round || 1) + 1;
    owed = { round, since: prev.headSha || null, moved, fresh, head: cur.headSha, requestedAt: cur.requestedAt || null, priorReq: prev.requestedAt || null };
    events.push(`${moved ? `moved ${String(prev.headSha || '').slice(0, 8)} -> ${String(cur.headSha).slice(0, 8)}` : 'review re-requested, no new commits'}, round ${round}${fresh ? ' (first review: nobody has reviewed this PR yet)' : ''}`);
  }

  // 3. The entry, written before anything is done about it.
  const entry = { ...prev };
  delete entry.error;
  entry.headSha = cur.headSha || prev.headSha;
  if (cur.requestedAt) entry.requestedAt = cur.requestedAt;
  entry.at = now;
  if (sid) entry.sid = sid;
  if (noted) entry.noted = true;

  // 4. Who must be told, or what must be started.
  let route = null;
  if (owed && !owed.start && (!owed.to || owed.dirty)) {
    const live = (p.owners || []).find(o => o.sid === owed.to && o.state === 'live') || (p.owners || []).find(o => o.state === 'live');
    const text = noteText(ledgerKey, owed);
    if (live) {
      route = { kind: 'note', sid: live.sid, text };
      if (owed.to && owed.to !== live.sid) { dropNote = owed.to; owed.to = null; }   // told somebody else before: that note is stale
    } else {
      if (owed.to) { dropNote = owed.to; owed.to = null; }
      // the name of a worktree that is already there is not ours (a leftover, another session): take the next free one,
      // and record the round under the suffix actually used, so the next round's name cannot collide with it
      let r = owed.round, name = nameFor(number, r);
      while (taken(name)) { r += 1; name = nameFor(number, r); }
      route = { kind: 'start', name, round: r, since: owed.since, moved: owed.moved, fresh: !!owed.fresh, sha: cur.headSha, req: cur.requestedAt || null };
    }
  }
  if (owed) { entry.owed = owed; entry.round = owed.round; } else delete entry.owed;
  if (!moved && !reRequest && !prev.owed && !owed && !delivered) return { entry: prev, route: null, dropNote, consumedAck, retriedStart, events };   // nothing changed
  return { entry, route, dropNote, consumedAck, retriedStart, events };
}

function sidOfName(p, name) { return p.sidOfName ? p.sidOfName(name) : name; }

// What the caller records once a route was carried out (the entry already says the round is owed).
function routed(entry, route, now) {
  const e = { ...entry, owed: { ...entry.owed } };
  if (route.kind === 'note') { e.owed.to = route.sid; e.owed.noteText = route.text; e.owed.dirty = false; delete e.owed.start; }
  else { e.owed.start = { name: route.name, at: now, sha: route.sha, req: route.req }; delete e.owed.to; e.owed.round = route.round; e.round = route.round; }
  return e;
}

module.exports = { decide, routed, noteText, nameFor, GRACE_MS };

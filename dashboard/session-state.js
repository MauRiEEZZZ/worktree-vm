// A session's state from its event log (~/.wt-meta/<sid>.events.jsonl, written
// by lib/wt/state-hook). The transition table is in docs/session-state.md. No
// tmux, HTTP or timers here; whether the session runs at all is the caller's.
'use strict';
const fs = require('fs');

const MIN_VERSION = [2, 1, 335];        // first Claude Code with the Interrupt event
const START_GRACE_MS = 60_000;          // a launch without events for this long: the hooks did not load
const QUESTION_TOOLS = new Set(['AskUserQuestion', 'ExitPlanMode']);
const BUSY = new Set(['working', 'starting']);

// Lines -> entries. A last line without a newline is still being written.
function parseLog(text) {
  const entries = [];
  let skipped = 0;
  for (const raw of text.split('\n').slice(0, -1)) {
    let e = null;
    try { e = JSON.parse(raw); } catch {}
    if (e && typeof e === 'object' && e.v === 1 && typeof e.event === 'string' && typeof e.launch === 'string') entries.push(e);
    else skipped++;
  }
  return { entries, skipped };
}

// The state after the last launch line, from the lines carrying its launch id
// (a late hook of the previous process is ignored). null without a launch line.
function reduce(entries) {
  let at = entries.length - 1;
  while (at >= 0 && entries[at].event !== 'launch') at--;
  if (at < 0) return null;
  const launch = entries[at];
  const s = {
    state: 'starting', stateReason: null, sessionId: null, transcriptPath: null,
    lastEventTs: null, waitingSince: null, launchTs: launch.ts, claudeVersion: launch.claude_version, events: 0,
  };
  const pending = new Map();             // "<agent> <tool>" -> open permission prompts
  let turn = 'starting';                 // the last state that was not a wait,
  let turnReason = null;                 // with its reason
  const asked = new Map();               // "<agent> <elicitation>" -> open elicitations (no prompt to count)
  const resumed = new Set();             // background agents approved after the main turn ended

  let ended = null;                      // how the main turn ended, until the next one

  const set = (state, ts, reason = null) => {
    if (BUSY.has(state)) s.waitingSince = null;
    else if (BUSY.has(s.state)) s.waitingSince = ts;
    s.state = state;
    s.stateReason = reason;
    if (!state.startsWith('waiting')) { turn = state; turnReason = reason; }
  };
  const keyOf = e => `${e.agent_id || ''} ${e.tool_name || ''}`;
  const waitingFor = () => [...pending.keys()].some(k => !QUESTION_TOOLS.has(k.split(' ')[1])) ? 'waiting: permission' : 'waiting: question';
  // one wait is over: another may still be open
  const answered = ts => set(pending.size ? waitingFor() : asked.size ? 'waiting: question' : 'working', ts);
  const askKey = e => `${e.agent_id || ''} ${e.elicitation_id || e.mcp_server_name || ''}`;
  // a new turn, or none: nothing stays open
  const clearOpen = () => { pending.clear(); asked.clear(); resumed.clear(); };

  for (const e of entries.slice(at + 1)) {
    if (e.launch !== launch.launch || e.event === 'launch') continue;
    s.events++;
    const main = !e.agent_id;
    if (e.event === 'SessionStart') {
      if (!main) continue;
      s.sessionId = e.session_id || s.sessionId;
      s.transcriptPath = e.transcript_path || s.transcriptPath;
      s.lastEventTs = e.ts;
      // compaction can happen in the middle of a turn
      if (e.source !== 'compact') { clearOpen(); ended = null; set('finished', e.ts); }
      continue;
    }
    if (s.sessionId === null && main) s.sessionId = e.session_id || null;
    else if (s.sessionId !== null && e.session_id !== s.sessionId) continue;
    s.lastEventTs = e.ts;

    switch (e.event) {
      case 'UserPromptSubmit':
        if (main) { clearOpen(); ended = null; set('working', e.ts); }
        break;
      case 'PermissionRequest':
        pending.set(keyOf(e), (pending.get(keyOf(e)) || 0) + 1);
        // a question asks permission too, right after its PreToolUse
        set(waitingFor(), e.ts);
        break;
      case 'PreToolUse':
        if (QUESTION_TOOLS.has(e.tool_name)) set('waiting: question', e.ts);
        break;
      case 'Elicitation':
        asked.set(askKey(e), (asked.get(askKey(e)) || 0) + 1);
        set('waiting: question', e.ts);
        break;
      case 'ElicitationResult': {
        // without a matching id (it is optional), this agent's oldest one is answered
        const key = asked.has(askKey(e)) ? askKey(e) : [...asked.keys()].find(k => k.startsWith(`${e.agent_id || ''} `));
        const n = asked.get(key);
        if (n > 1) asked.set(key, n - 1); else asked.delete(key);
        if (!n) break;                    // nothing open: a late answer revives no turn
        if (!main && ended) resumed.add(e.agent_id);
        answered(e.ts);
        break;
      }
      case 'PostToolUse':
      case 'PostToolUseFailure':
      case 'PermissionDenied': {
        const key = keyOf(e), n = pending.get(key);
        if (n) { if (n > 1) pending.set(key, n - 1); else pending.delete(key); }
        if (n && !main && ended) resumed.add(e.agent_id);
        // a question seen only through its PreToolUse has no prompt to count
        if (n ? !pending.size : QUESTION_TOOLS.has(e.tool_name) && e.event !== 'PermissionDenied' && s.state === 'waiting: question') answered(e.ts);
        else if (n) set(waitingFor(), e.ts);
        break;
      }
      case 'Stop':
      case 'StopFailure':
      case 'SessionEnd':
      case 'SubagentStop': {
        if (!main) {
          let had = false;
          for (const open of [pending, asked]) {
            for (const key of [...open.keys()]) if (key.startsWith(`${e.agent_id} `)) { open.delete(key); had = true; }
          }
          // the turn is not the subagent's to end
          if (had && pending.size) set(waitingFor(), e.ts);
          else if (had && asked.size) set('waiting: question', e.ts);
          else if (had) set(turn, e.ts, turnReason);
          // after the main turn ended only a background agent's approval or answer makes
          // the card say working: with the last such agent gone, the turn's end is back
          if (e.event === 'SubagentStop') {
            resumed.delete(e.agent_id);
            if (ended && !resumed.size && !pending.size && !asked.size && s.state === 'working') set(ended.state, e.ts, ended.reason);
          }
        } else if (e.event === 'Stop' || e.event === 'StopFailure') {
          clearOpen();
          set(e.event === 'Stop' ? 'finished' : 'failed', e.ts);
          ended = { state: s.state, reason: null };
        } else if (e.event === 'SessionEnd' && e.reason !== 'clear' && e.reason !== 'resume') {
          clearOpen();
          set('ended', e.ts);
        }
        break;
      }
      case 'Interrupt':
        if (main) {
          clearOpen();
          set('interrupted', e.ts, e.reason || null);
          ended = { state: s.state, reason: s.stateReason };
        }
        break;
      // Notification and anything unknown: recorded, no state change
    }
  }
  return s;
}

function versionOk(version) {
  const m = /^(\d+)\.(\d+)\.(\d+)/.exec(version || '');
  if (!m) return false;
  for (let i = 0; i < 3; i++) {
    const d = Number(m[i + 1]) - MIN_VERSION[i];
    if (d) return d > 0;
  }
  return true;
}

// A log is not trimmed while its session lives, so one poll re-reads only what changed.
const cache = new Map();                 // file -> { stamp, result }
function load(file) {
  const st = fs.statSync(file);
  if (!st.isFile()) return null;
  const stamp = `${st.ino}:${st.size}:${st.mtimeMs}`;
  const hit = cache.get(file);
  if (hit && hit.stamp === stamp) return hit.result;
  const { entries, skipped } = parseLog(fs.readFileSync(file, 'utf8'));
  const state = reduce(entries);
  const result = state && { ...state, skipped };
  cache.set(file, { stamp, result });
  return result;
}

// -> { source: 'events', state, ... } or { source: 'screen' }. Never throws.
function readState(file, { agent, now = Date.now() } = {}) {
  const screen = { source: 'screen' };
  if (agent !== 'claude') return screen;
  let s;
  try { s = load(file); } catch { return screen; }
  if (!s || !versionOk(s.claudeVersion)) return screen;
  if (!s.events && !(now - s.launchTs < START_GRACE_MS)) return screen;
  return { source: 'events', ...s };
}

module.exports = { parseLog, reduce, readState };

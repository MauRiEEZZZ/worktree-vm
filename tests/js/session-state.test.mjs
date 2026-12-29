// dashboard/session-state.js: the transition table of docs/session-state.md, and
// which sessions are read from their events at all.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';

const { parseLog, reduce, readState } = createRequire(import.meta.url)('../../dashboard/session-state.js');

let ts = 1000;
const launch = (id = 'L1', extra = {}) => ({ v: 1, ts: ++ts, event: 'launch', launch: id, claude_version: '2.1.358', ...extra });
const ev = (event, extra = {}) => ({ v: 1, ts: ++ts, event, launch: 'L1', session_id: 's1', ...extra });
const start = (source = 'startup', extra = {}) => ev('SessionStart', { source, transcript_path: '/t/s1.jsonl', ...extra });
const prompt = () => ev('UserPromptSubmit');
const ask = (tool = 'Bash', extra = {}) => ev('PermissionRequest', { tool_name: tool, ...extra });
const done = (tool = 'Bash', extra = {}) => ev('PostToolUse', { tool_name: tool, ...extra });
const A = { agent_id: 'a1' };

// each step is [line, state expected after it]
function walk(steps) {
  const lines = [];
  for (const [i, [line, want]] of steps.entries()) {
    lines.push(line);
    assert.equal(reduce(lines).state, want, `step ${i + 1}: ${line.event} ${line.source || line.tool_name || line.reason || ''}`);
  }
  return reduce(lines);
}
const begin = () => [[launch(), 'starting'], [start(), 'finished'], [prompt(), 'working']];

test('a turn: permission, question, answer, finished, ended', () => {
  walk([...begin(),
    [ask(), 'waiting: permission'], [ev('Notification', { notification_type: 'permission_prompt' }), 'waiting: permission'],
    [done(), 'working'],
    [ev('PreToolUse', { tool_name: 'AskUserQuestion' }), 'waiting: question'],
    [ask('AskUserQuestion'), 'waiting: question'], [done('AskUserQuestion'), 'working'],
    [ev('PreToolUse', { tool_name: 'ExitPlanMode' }), 'waiting: question'], [done('ExitPlanMode'), 'working'],
    [ev('Elicitation', { mcp_server_name: 'demo' }), 'waiting: question'], [ev('ElicitationResult'), 'working'],
    [ev('Stop'), 'finished'], [ev('Notification', { notification_type: 'idle_prompt' }), 'finished'],
    [ev('SessionEnd', { reason: 'prompt_input_exit' }), 'ended'],
  ]);
});

test('a failed tool and an auto-mode denial clear their prompt', () => {
  walk([...begin(), [ask(), 'waiting: permission'], [ev('PostToolUseFailure', { tool_name: 'Bash' }), 'working'],
    [ask(), 'waiting: permission'], [ev('PermissionDenied', { tool_name: 'Bash' }), 'working']]);
});

test('two prompts need two results; another tool clears nothing', () => {
  walk([...begin(), [ask(), 'waiting: permission'], [ask(), 'waiting: permission'], [done('Read'), 'waiting: permission'],
    [done(), 'waiting: permission'], [done(), 'working']]);
});

test('an answered question leaves another agent\'s prompt open', () => {
  walk([...begin(), [ask('Bash', A), 'waiting: permission'], [ask('AskUserQuestion'), 'waiting: permission'],
    [done('AskUserQuestion'), 'waiting: permission'], [done('Bash', A), 'working']]);
});

test('compaction in the middle of a turn changes nothing', () => {
  const s = walk([...begin(), [start('compact', { transcript_path: '/t/new.jsonl' }), 'working'], [done(), 'working']]);
  assert.equal(s.transcriptPath, '/t/new.jsonl');
});

test('a turn ending closes an open prompt', () => {
  walk([...begin(), [ask(), 'waiting: permission'], [ev('Stop'), 'finished'], [done(), 'finished']]);
  walk([...begin(), [ask(), 'waiting: permission'], [prompt(), 'working'], [done(), 'working']]);
  walk([...begin(), [ev('StopFailure', { error: 'rate_limit' }), 'failed']]);
});

test('interrupted keeps the reason', () => {
  for (const reason of ['permission_denied', 'stop']) {
    const s = walk([...begin(), [ask(), 'waiting: permission'], [ev('Interrupt', { reason }), 'interrupted']]);
    assert.equal(s.stateReason, reason);
  }
  assert.equal(walk([...begin(), [ev('Interrupt', { reason: 'stop' }), 'interrupted'], [prompt(), 'working']]).stateReason, null);
});

test('a subagent neither ends the turn nor the session', () => {
  walk([...begin(), [ev('SubagentStop', A), 'working'], [ev('Stop', A), 'working'], [ev('SessionEnd', { ...A, reason: 'other' }), 'working']]);
});

test('a subagent\'s prompt shows and clears, by result or by its end', () => {
  walk([...begin(), [ask('Bash', A), 'waiting: permission'], [done(), 'waiting: permission'], [done('Bash', A), 'working']]);
  walk([...begin(), [ask('Bash', A), 'waiting: permission'], [ev('SubagentStop', A), 'working']]);
  // a background agent asking after the turn ended
  walk([...begin(), [ev('Stop'), 'finished'], [ask('Bash', A), 'waiting: permission'], [ev('SubagentStop', A), 'finished']]);
});

test('a subagent ending does not bring back an answered question', () => {
  walk([...begin(), [ev('PreToolUse', { tool_name: 'AskUserQuestion' }), 'waiting: question'], [ask('AskUserQuestion'), 'waiting: question'],
    [ask('Bash', A), 'waiting: permission'], [done('AskUserQuestion'), 'waiting: permission'], [ev('SubagentStop', A), 'working']]);
  walk([...begin(), [ev('PreToolUse', { ...A, tool_name: 'AskUserQuestion' }), 'waiting: question'], [ask('AskUserQuestion', A), 'waiting: question'],
    [ev('SubagentStop', A), 'working']]);
  // an elicitation that is still open stays
  walk([...begin(), [ev('Elicitation'), 'waiting: question'], [ask('Bash', A), 'waiting: permission'], [ev('SubagentStop', A), 'waiting: question'],
    [ev('ElicitationResult'), 'working']]);
  // and one that was answered does not come back
  walk([...begin(), [ev('Elicitation'), 'waiting: question'], [ask('Bash', A), 'waiting: permission'],
    [ev('ElicitationResult'), 'waiting: permission'], [ev('SubagentStop', A), 'working']]);
  const s = walk([...begin(), [ev('Interrupt', { reason: 'permission_denied' }), 'interrupted'],
    [ask('Bash', A), 'waiting: permission'], [ev('SubagentStop', A), 'interrupted']]);
  assert.equal(s.stateReason, 'permission_denied');
});

test('an open question survives a parallel tool finishing', () => {
  walk([...begin(), [ev('Elicitation'), 'waiting: question'], [ask('Bash', A), 'waiting: permission'],
    [done('Bash', A), 'waiting: question'], [ev('ElicitationResult'), 'working']]);
});

test('one of two different prompts answered or gone leaves the other', () => {
  const both = [[ask('AskUserQuestion'), 'waiting: question'], [ask('Bash', A), 'waiting: permission']];
  walk([...begin(), ...both, [done('Bash', A), 'waiting: question']]);
  walk([...begin(), ...both, [ev('SubagentStop', A), 'waiting: question']]);
  // an elicitation does not outlive its turn
  walk([...begin(), [ev('Elicitation'), 'waiting: question'], [ev('Stop'), 'finished'], [ask('Bash', A), 'waiting: permission'],
    [ev('SubagentStop', A), 'finished']]);
  walk([...begin(), [ev('Stop'), 'finished'], [ev('PermissionDenied', { tool_name: 'AskUserQuestion' }), 'finished']]);
  const s = walk([...begin(), [start('resume', { session_id: undefined }), 'finished']]);
  assert.equal(s.sessionId, 's1');
});

test('a background agent that ends gives the ended turn back', () => {
  for (const [end, want] of [[ev('Stop'), 'finished'], [ev('Interrupt', { reason: 'stop' }), 'interrupted']]) {
    const s = walk([...begin(), [end, want], [ask('Bash', A), 'waiting: permission'], [done('Bash', A), 'working'],
      [ev('SubagentStop', A), want]]);
    assert.equal(s.stateReason, end.reason || null);
  }
  // a turn that is running is not ended by it
  walk([...begin(), [ev('Stop'), 'finished'], [prompt(), 'working'], [ev('SubagentStop', A), 'working']]);
});

test('two elicitations need two answers; an agent takes its own with it', () => {
  const one = { mcp_server_name: 'demo', elicitation_id: 'e1' }, two = { mcp_server_name: 'demo', elicitation_id: 'e2' };
  walk([...begin(), [ev('Elicitation', one), 'waiting: question'], [ev('Elicitation', two), 'waiting: question'],
    [ev('ElicitationResult', one), 'waiting: question'], [ev('ElicitationResult', two), 'working']]);
  walk([...begin(), [ev('Elicitation', { ...one, ...A }), 'waiting: question'], [ev('SubagentStop', A), 'working']]);
  // an answer without the id still closes one
  walk([...begin(), [ev('Elicitation', one), 'waiting: question'], [ev('ElicitationResult', { mcp_server_name: 'demo' }), 'working']]);
});

test('only the approved agent ending gives the ended turn back', () => {
  const B = { agent_id: 'b1' };
  walk([...begin(), [ev('Stop'), 'finished'], [ask('Bash', A), 'waiting: permission'], [done('Bash', A), 'working'],
    [ev('SubagentStop', B), 'working'], [ev('SubagentStop', A), 'finished']]);
});

test('background agents leave no working behind', () => {
  const B = { agent_id: 'b1' }, q = { mcp_server_name: 'demo', ...A };
  walk([...begin(), [ev('Stop'), 'finished'], [ev('Elicitation', q), 'waiting: question'], [ev('ElicitationResult', q), 'working'],
    [ev('SubagentStop', B), 'working'], [ev('SubagentStop', A), 'finished']]);
  walk([...begin(), [ev('Stop'), 'finished'], [ask('Bash', A), 'waiting: permission'], [done('Bash', A), 'working'],
    [ask('Bash', B), 'waiting: permission'], [ev('SubagentStop', A), 'waiting: permission'], [ev('SubagentStop', B), 'finished']]);
});

test('a late answer revives no ended turn', () => {
  walk([...begin(), [ev('Elicitation'), 'waiting: question'], [ev('Interrupt', { reason: 'stop' }), 'interrupted'], [ev('ElicitationResult'), 'interrupted']]);
  walk([...begin(), [ev('Stop'), 'finished'], [done('AskUserQuestion'), 'finished']]);
});

test('the events that end a wait leave nothing pending', () => {
  // a prompt left behind would keep the next, unrelated prompt from clearing
  const fresh = [[ask('Read'), 'waiting: permission'], [done('Read'), 'working']];
  walk([...begin(), [ask(), 'waiting: permission'], [prompt(), 'working'], ...fresh]);
  walk([...begin(), [ask(), 'waiting: permission'], [start('resume'), 'finished'], ...fresh]);
  walk([...begin(), [ask(), 'waiting: permission'], [ev('Interrupt', { reason: 'stop' }), 'interrupted'], [done(), 'interrupted'],
    [ask('Read'), 'waiting: permission'], [done('Read'), 'working']]);
  walk([...begin(), [ask(), 'waiting: permission'], [ev('SessionEnd', { reason: 'other' }), 'ended'], [done(), 'ended'],
    [ask('Read'), 'waiting: permission'], [done('Read'), 'working']]);
});

test('prompt, interrupt and session start are the main session\'s only', () => {
  walk([...begin(), [ev('Stop'), 'finished'], [ev('UserPromptSubmit', A), 'finished']]);
  walk([...begin(), [ev('Interrupt', { ...A, reason: 'stop' }), 'working'], [start('startup', A), 'working']]);
});

test('without a SessionStart the first main line names the session', () => {
  const s = walk([[launch(), 'starting'], [prompt(), 'working'], [ev('Stop', { session_id: 'other' }), 'working']]);
  assert.equal(s.sessionId, 's1');
});

test('lastEventTs is the last event that counted', () => {
  const lines = [launch(), start(), prompt()];
  const last = ev('Notification', { notification_type: 'idle_prompt' });
  lines.push(last, ev('Stop', { session_id: 'other' }));
  assert.equal(reduce(lines).lastEventTs, last.ts);
});

test('foreign sessions and late lines of an older launch are ignored', () => {
  walk([...begin(), [ev('Stop', { session_id: 'other' }), 'working']]);
  walk([...begin(), [ev('Stop'), 'finished'], [launch('L2'), 'starting'], [prompt(), 'starting']]);
});

test('/clear switches session and transcript', () => {
  const s = walk([...begin(), [ev('SessionEnd', { reason: 'clear' }), 'working'],
    [start('clear', { session_id: 's2', transcript_path: '/t/s2.jsonl' }), 'finished'],
    [ev('UserPromptSubmit', { session_id: 's2' }), 'working'], [ev('Stop'), 'working']]);
  assert.equal(s.transcriptPath, '/t/s2.jsonl');
  walk([...begin(), [ev('SessionEnd', { reason: 'resume' }), 'working']]);
});

test('resume after an ended session, and after one without an end', () => {
  const l2 = { launch: 'L2' };
  for (const last of [ev('SessionEnd', { reason: 'other' }), ask()]) {
    walk([...begin(), [last, last.event === 'SessionEnd' ? 'ended' : 'waiting: permission'],
      [launch('L2'), 'starting'], [start('resume', l2), 'finished'], [ev('UserPromptSubmit', l2), 'working']]);
  }
});

test('waitingSince is the event that left working', () => {
  const lines = [launch(), start(), prompt()];
  assert.equal(reduce(lines).waitingSince, null);
  const asked = ask();
  lines.push(asked, ev('Stop'));
  assert.equal(reduce(lines).waitingSince, asked.ts);
});

test('a partial last line is left alone, a bad one counted', () => {
  const text = `${JSON.stringify(launch())}\ngarbage\n{"v":2,"event":"Stop","launch":"L1"}\n${JSON.stringify(start())}\n{"v":1,"event":"UserPr`;
  const { entries, skipped } = parseLog(text);
  assert.equal(entries.length, 2);
  assert.equal(skipped, 2);
});

test('which logs are a source', t => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wt-state-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  let n = 0;
  const log = lines => { const f = path.join(dir, `${++n}.jsonl`); fs.writeFileSync(f, lines.map(l => `${JSON.stringify(l)}\n`).join('')); return f; };
  const now = 10_000_000;
  const source = (file, agent = 'claude') => readState(file, { agent, now }).source;
  const fresh = extra => launch('L1', { ts: now - 59_000, ...extra });

  assert.equal(source(log([launch(), start()])), 'events');
  assert.equal(source(log([launch(), start()]), 'codex'), 'screen');
  assert.equal(source(path.join(dir, 'missing')), 'screen');
  assert.equal(source(dir), 'screen');
  assert.equal(source(log([])), 'screen');
  assert.equal(source(log(['garbage'])), 'screen');
  assert.equal(source(log([start()])), 'screen', 'no launch line');
  assert.equal(source(log([fresh()])), 'events');
  assert.equal(readState(log([fresh()]), { agent: 'claude', now }).state, 'starting');
  assert.equal(source(log([launch('L1', { ts: now - 61_000 })])), 'screen');
  for (const [version, want] of [['2.1.334', 'screen'], ['2.1.335', 'events'], ['2.2.0', 'events'], ['', 'screen'], ['10.0.0', 'events']]) {
    assert.equal(source(log([launch('L1', { claude_version: version }), start()])), want, `version ${version}`);
  }
  assert.equal(readState(log([launch(), 'garbage', start()]), { agent: 'claude', now }).skipped, 1);
  // the file is read again when it grows
  const f = log([launch(), start()]);
  assert.equal(readState(f, { agent: 'claude', now }).state, 'finished');
  fs.appendFileSync(f, `${JSON.stringify(prompt())}\n`);
  assert.equal(readState(f, { agent: 'claude', now }).state, 'working');
});

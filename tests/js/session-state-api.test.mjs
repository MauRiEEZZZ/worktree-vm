// /api/sessions takes a session's state from its hook events, not from its
// pane, and falls back to the pane where there are no events to read.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { writeFileSync, appendFileSync, existsSync, chmodSync } from 'node:fs';
import { join } from 'node:path';
import { sandbox, BUSY_PANE, IDLE_PANE } from './state-server.mjs';

test('each event of a session shows as its state', async t => {
  const box = sandbox();
  t.after(() => box.cleanup());
  box.session('a');
  box.launch('a');
  await box.start();

  const is = async (state, working, what) => {
    const s = await box.get('a');
    assert.deepEqual([s.state, s.stateSource, s.working], [state, 'events', working], what);
    return s;
  };
  await is('starting', true, 'launched');
  box.hook('a', 'SessionStart', { source: 'startup' }); await is('finished', false, 'started');
  box.hook('a', 'UserPromptSubmit'); await is('working', true, 'prompt');
  box.hook('a', 'PermissionRequest', { tool_name: 'Bash' }); await is('waiting: permission', false, 'permission asked');
  box.hook('a', 'PostToolUse', { tool_name: 'Bash' }); await is('working', true, 'tool finished');
  box.hook('a', 'PreToolUse', { tool_name: 'AskUserQuestion' }); await is('waiting: question', false, 'question');
  box.hook('a', 'PostToolUse', { tool_name: 'AskUserQuestion' }); await is('working', true, 'answered');
  box.hook('a', 'Stop');
  const done = await is('finished', false, 'finished turn');
  assert.ok(done.waitingMs >= 0 && done.waitingMs < 30_000, `waitingMs ${done.waitingMs}`);
  assert.equal(typeof done.lastEventTs, 'number');
  box.hook('a', 'Interrupt', { reason: 'permission_denied' });
  assert.equal((await is('interrupted', false, 'denied')).stateReason, 'permission_denied');
  box.hook('a', 'SessionEnd', { reason: 'other' }); await is('ended', false, 'session end');
});

test('the pane does not decide the state; two sessions keep their own', async t => {
  const box = sandbox();
  t.after(() => box.cleanup());
  box.session('quiet', { pane: BUSY_PANE });
  box.session('busy', { pane: IDLE_PANE });
  for (const name of ['quiet', 'busy']) box.launch(name);
  box.hook('quiet', 'SessionStart', { source: 'startup' });
  box.hook('busy', 'SessionStart', { source: 'startup' });
  box.hook('quiet', 'UserPromptSubmit');
  box.hook('busy', 'UserPromptSubmit');
  box.hook('quiet', 'Stop');
  box.hook('busy', 'PostToolUse', { tool_name: 'Read' });
  await box.start();

  const quiet = await box.get('quiet'), busy = await box.get('busy');
  assert.deepEqual([quiet.state, quiet.working], ['finished', false], 'spinner on screen, log says finished');
  assert.deepEqual([busy.state, busy.working], ['working', true], 'idle screen, log says working');
  assert.equal(busy.recap, 'All done.', 'the recap still comes from the pane');
});

test('what has no events to read is read from its screen', async t => {
  const box = sandbox();
  t.after(() => box.cleanup());
  const names = ['nolog', 'empty', 'unreadable', 'garbage', 'silent', 'codex', 'old'];
  for (const name of names) box.session(name, { pane: BUSY_PANE, agent: name === 'codex' ? 'codex' : 'claude' });
  writeFileSync(box.log('empty'), '');
  box.launch('unreadable'); box.hook('unreadable', 'Stop');
  chmodSync(box.log('unreadable'), 0o000);
  writeFileSync(box.log('garbage'), 'not json\n{"half":');
  box.launch('silent', 'L1', { ts: Date.now() - 61_000 });
  box.launch('codex'); box.hook('codex', 'Stop');
  box.launch('old', 'L1', { claude_version: '2.1.334' }); box.hook('old', 'Stop');
  await box.start();

  for (const name of names) {
    if (name === 'unreadable' && process.getuid() === 0) continue;   // root reads anything
    const s = await box.get(name);
    assert.deepEqual([s.stateSource, s.state, s.working], ['screen', 'working', true], name);
  }
  box.pane('nolog', IDLE_PANE);
  const idle = await box.get('nolog');
  assert.deepEqual([idle.state, idle.working], ['waiting', false]);
});

test('a restarted dashboard and a session without tmux', async t => {
  const box = sandbox();
  t.after(() => box.cleanup());
  box.session('a');
  box.launch('a');
  box.hook('a', 'SessionStart', { source: 'startup' });
  box.hook('a', 'UserPromptSubmit');
  await box.start();
  assert.equal((await box.get('a')).state, 'working');

  await box.stop();
  await box.start();
  assert.equal((await box.get('a')).state, 'working', 'a restart in the middle of a turn');

  box.running('a', false);                       // killed, no SessionEnd
  const s = await box.get('a');
  assert.deepEqual([s.status, s.state, s.working, s.waitingMs, s.stateSource], ['stopped', 'stopped', false, null, 'events']);
});

test('waitingMs counts from the event, not from a marker', async t => {
  const box = sandbox();
  t.after(() => box.cleanup());
  box.session('a');
  box.launch('a');
  const hourAgo = Date.now() - 3_600_000;
  appendFileSync(box.log('a'), `${JSON.stringify({ v: 1, ts: hourAgo, event: 'Stop', launch: 'L1', session_id: 's1' })}\n`);
  const marker = join(box.meta, 'demo--a.idle_since');
  writeFileSync(marker, String(Date.now()));
  await box.start();
  const s = await box.get('a');
  assert.ok(s.waitingMs >= 3_600_000, `waitingMs ${s.waitingMs}`);
  assert.equal(existsSync(marker), false, 'no stale stamp is left for a later fallback');
});

test('parking and hand-off stay above the state', async t => {
  const box = sandbox();
  t.after(() => box.cleanup());
  box.session('a');
  box.launch('a');
  box.hook('a', 'SessionStart', { source: 'startup' });
  box.hook('a', 'PermissionRequest', { tool_name: 'Bash' });
  writeFileSync(join(box.meta, 'demo--a.handoff'), 'ready for review\n');
  await box.start();
  let s = await box.get('a');
  assert.deepEqual([s.handoff, s.parked, s.state], ['ready for review', false, 'waiting: permission']);
  writeFileSync(join(box.meta, 'demo--a.parked'), '1\n');
  s = await box.get('a');
  assert.deepEqual([s.handoff, s.parked], [null, true]);
});

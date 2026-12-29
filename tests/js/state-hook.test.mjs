// lib/wt/state-hook: one JSON line per event, only listed fields, and never a
// trace in the agent (exit 0, silent, no file created).
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HOOK = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'lib', 'wt', 'state-hook');

function sandbox(t, { log = true } = {}) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'wt-hook-'));
  t.after(() => fs.rmSync(home, { recursive: true, force: true }));
  fs.mkdirSync(path.join(home, '.wt-meta'));
  const file = path.join(home, '.wt-meta', 'demo--a.events.jsonl');
  if (log) fs.writeFileSync(file, '');
  return { home, file };
}
function hook(home, input) {
  const started = Date.now();
  const r = spawnSync(HOOK, ['demo--a', 'L1'], { input, env: { PATH: process.env.PATH, HOME: home }, encoding: 'utf8', timeout: 5000 });
  return { ...r, ms: Date.now() - started };
}
const quiet = r => { assert.equal(r.status, 0); assert.equal(r.stdout, ''); assert.equal(r.stderr, ''); assert.ok(r.ms < 1000, `took ${r.ms} ms`); };
const lines = file => fs.readFileSync(file, 'utf8').split('\n').filter(Boolean).map(l => JSON.parse(l));

test('appends the listed fields, with its own v, sid and launch', t => {
  const { home, file } = sandbox(t);
  quiet(hook(home, JSON.stringify({ hook_event_name: 'PreToolUse', session_id: 's1', transcript_path: '/t/s1.jsonl', cwd: '/w',
    permission_mode: 'default', tool_name: 'AskUserQuestion', tool_use_id: 'u1', sid: 'other', launch: 'other', v: 9 })));
  const [l] = lines(file);
  assert.equal(typeof l.ts, 'number');
  delete l.ts;
  assert.deepEqual(l, { v: 1, sid: 'demo--a', launch: 'L1', event: 'PreToolUse', session_id: 's1', transcript_path: '/t/s1.jsonl',
    cwd: '/w', permission_mode: 'default', tool_name: 'AskUserQuestion', tool_use_id: 'u1' });
});

test('never records prompts, tool input, responses or messages', t => {
  const { home, file } = sandbox(t);
  const secret = 'CANARY';
  for (const hook_event_name of ['UserPromptSubmit', 'PostToolUse', 'PostToolUseFailure', 'Notification', 'Stop', 'ElicitationResult']) {
    quiet(hook(home, JSON.stringify({ hook_event_name, session_id: 's1', prompt: secret, tool_input: { c: secret }, tool_response: secret,
      message: secret, last_assistant_message: secret, content: secret, error: secret, error_details: secret, title: secret, url: secret })));
  }
  assert.equal(lines(file).length, 6);
  assert.ok(!fs.readFileSync(file, 'utf8').includes(secret));
});

test('drops a listed field that is not a string', t => {
  const { home, file } = sandbox(t);
  quiet(hook(home, JSON.stringify({ hook_event_name: 'Stop', session_id: 's1', reason: { text: 'CANARY' }, source: ['CANARY'], tool_name: 7, action: null })));
  assert.deepEqual(Object.keys(lines(file)[0]).sort(), ['event', 'launch', 'session_id', 'sid', 'ts', 'v']);
});

test('records the error type of StopFailure', t => {
  const { home, file } = sandbox(t);
  quiet(hook(home, JSON.stringify({ hook_event_name: 'StopFailure', session_id: 's1', error: 'rate_limit' })));
  assert.equal(lines(file)[0].error, 'rate_limit');
});

test('keeps a line under 4096 bytes and whole', t => {
  const { home, file } = sandbox(t);
  // several offsets, so that some halving lands inside a surrogate pair
  const prefixes = ['', 'x', 'xx', 'xxx', 'xxxx', 'xxxxx'];
  for (const prefix of prefixes) {
    quiet(hook(home, JSON.stringify({ hook_event_name: 'Stop', session_id: 's1', cwd: prefix + '€😀'.repeat(3000), transcript_path: '"\\'.repeat(3000) })));
  }
  for (const raw of fs.readFileSync(file, 'utf8').split('\n').filter(Boolean)) assert.ok(Buffer.byteLength(raw) + 1 < 4096, `${Buffer.byteLength(raw)} bytes`);
  const all = lines(file);
  assert.equal(all.length, prefixes.length);
  for (const l of all) {
    assert.equal(l.session_id, 's1');
    assert.ok(l.cwd.isWellFormed(), 'no split surrogate pair');
  }
});

test('silent and creates nothing when it cannot write', t => {
  const payload = JSON.stringify({ hook_event_name: 'Stop', session_id: 's1' });
  const missing = sandbox(t, { log: false });
  quiet(hook(missing.home, payload));
  assert.ok(!fs.existsSync(missing.file));

  const dir = sandbox(t, { log: false });
  fs.mkdirSync(dir.file);                       // unwritable even for root
  quiet(hook(dir.home, payload));
  assert.deepEqual(fs.readdirSync(dir.file), []);

  const ok = sandbox(t);
  for (const bad of ['not json', '', 'null', '[1]', '{"session_id":"s1"}']) quiet(hook(ok.home, bad));
  assert.equal(fs.readFileSync(ok.file, 'utf8'), '');
});

test('parallel calls give whole lines', async t => {
  const { home, file } = sandbox(t);
  await Promise.all(Array.from({ length: 20 }, (_, i) => new Promise(resolve => {
    const p = spawn(HOOK, ['demo--a', 'L1'], { env: { PATH: process.env.PATH, HOME: home }, stdio: ['pipe', 'ignore', 'ignore'] });
    p.on('exit', resolve);
    p.stdin.end(JSON.stringify({ hook_event_name: 'PostToolUse', session_id: 's1', tool_use_id: `u${i}`, cwd: 'x'.repeat(3000) }));
  })));
  assert.equal(new Set(lines(file).map(l => l.tool_use_id)).size, 20);
});

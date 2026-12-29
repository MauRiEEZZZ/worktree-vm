// A dashboard in a throwaway HOME with sessions whose tmux is a stub: the
// sessions in tmux/sessions "run", and tmux/<sid>.pane is what their pane shows.
// Events go through the real hook. Not a test file itself.
import { spawn, spawnSync, execFileSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, writeFileSync, appendFileSync, chmodSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { createServer } from 'node:net';
import { fileURLToPath } from 'node:url';

const repo = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const HOOK = join(repo, 'lib', 'wt', 'state-hook');

export const IDLE_PANE = 'All done.\n❯ \n';
export const BUSY_PANE = '✻ Thinking… (esc to interrupt)\n❯ \n';

const freePort = () => new Promise(resolve => {
  const s = createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); });
});

export function sandbox() {
  const home = mkdtempSync(join(tmpdir(), 'wt-test-state.'));
  const bin = join(home, 'bin'), meta = join(home, '.wt-meta'), tmux = join(home, 'tmux');
  for (const d of [bin, meta, tmux]) mkdirSync(d);
  writeFileSync(join(home, '.bashrc'), `export PATH="${bin}:$PATH"\nwt-repos() { echo "demo example-org/demo-repo"; }\n`);
  writeFileSync(join(bin, 'gh'), "#!/usr/bin/env bash\necho '[]'\n");
  writeFileSync(join(bin, 'tmux'), `#!/usr/bin/env bash
case "$1" in
  list-sessions) while read -r s; do printf '%s\\t1700000000\\t0\\n' "$s"; done < "${tmux}/sessions" ;;
  capture-pane) sid="\${3#=}"; cat "${tmux}/\${sid%:}.pane" 2>/dev/null ;;
esac
exit 0
`);
  for (const f of ['gh', 'tmux']) chmodSync(join(bin, f), 0o755);

  const running = new Set();
  const writeRunning = () => writeFileSync(join(tmux, 'sessions'), [...running].map(s => `${s}\n`).join(''));
  writeRunning();
  const log = name => join(meta, `demo--${name}.events.jsonl`);
  let server = null, base = '';

  const env = () => {
    const e = { ...process.env };
    for (const k of Object.keys(e)) if (k.startsWith('WT_') || k === 'TMUX') delete e[k];
    return { ...e, HOME: home, PATH: `${bin}:${process.env.PATH}` };
  };

  return {
    home, meta, log,
    session(name, { agent = 'claude', pane = IDLE_PANE, run = true } = {}) {
      const wt = join(home, 'wt', 'demo', name);
      mkdirSync(wt, { recursive: true });
      execFileSync('git', ['init', '-q', '-b', `feat/${name}`, wt], { stdio: 'ignore' });
      writeFileSync(join(meta, `demo--${name}.agent`), `${agent}\n`);
      this.pane(name, pane);
      this.running(name, run);
    },
    pane(name, text) { writeFileSync(join(tmux, `demo--${name}.pane`), text); },
    running(name, on) { if (on) running.add(`demo--${name}`); else running.delete(`demo--${name}`); writeRunning(); },
    launch(name, id = 'L1', extra = {}) {
      appendFileSync(log(name), `${JSON.stringify({ v: 1, event: 'launch', launch: id, claude_version: '2.1.358', ts: Date.now(), ...extra })}\n`);
    },
    hook(name, event, extra = {}, id = 'L1') {
      const r = spawnSync(HOOK, [`demo--${name}`, id], { input: JSON.stringify({ hook_event_name: event, session_id: 's1', ...extra }), env: env() });
      if (r.status !== 0) throw new Error(`state-hook exited ${r.status}`);
    },
    async start() {
      const port = await freePort();
      server = spawn(process.execPath, [join(repo, 'dashboard', 'server.js')], {
        env: { ...env(), PORT: String(port), PR_REVIEW_WATCH: '0', DIGEST: '0' },
      });
      let out = '', err = '';
      server.stderr.on('data', d => err += d);
      await new Promise((resolve, reject) => {
        const t = setTimeout(() => reject(new Error(`server did not come up: ${out}${err}`)), 10000);
        server.stdout.on('data', d => { out += d; if (out.includes(`:${port}`)) { clearTimeout(t); resolve(); } });
        server.on('exit', c => { clearTimeout(t); reject(new Error(`server exited early (${c}): ${err}`)); });
      });
      base = `http://127.0.0.1:${port}`;
      return base;
    },
    async stop() {
      if (!server || server.exitCode !== null) return;
      const gone = new Promise(resolve => server.on('exit', resolve));
      server.kill();
      await gone;
    },
    async get(name) {
      const sessions = await (await fetch(`${base}/api/sessions`)).json();
      return sessions.find(s => s.name === name);
    },
    async cleanup() { await this.stop(); rmSync(home, { recursive: true, force: true }); },
  };
}

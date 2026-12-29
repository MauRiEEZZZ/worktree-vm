# Install on macOS (Lima)

The VM is a [Lima](https://lima-vm.io) guest running Ubuntu 24.04 on Apple's
Virtualization.framework (`vz`) — near-native speed on both Apple Silicon and
Intel Macs (the image is picked for your host architecture automatically).

## Prerequisites

```bash
brew install lima
```

## 1. Clone the repo — under your home directory

```bash
git clone https://github.com/MauRiEEZZZ/worktree-vm ~/worktree-vm
cd ~/worktree-vm
```

Keep the clone under one of the host paths the VM mounts: by default that is
your whole home (`~`, read-only), narrowed with `lima.host_mounts` in the config
(see below). The guest clones the repo from that checkout, so it runs exactly
the ref you have checked out. A clone outside every mounted path still works —
the guest then falls back to cloning from GitHub, and `up.sh` warns about it.

Why you might narrow `lima.host_mounts`: a tool in the guest that walks `/`
reaches the protected macOS folders under your home through the mount, and
macOS then blocks all file access through the mount until a privacy prompt on
the host is answered. Mounting only the checkout (plus any host path your config
points the guest at, such as `hooks.dir` or `secrets.source`) avoids that; see
`config.example.yaml`.

## 2. Configure

```bash
mkdir -p ~/.config/wt
cp config.example.yaml ~/.config/wt/config.yaml
$EDITOR ~/.config/wt/config.yaml
```

At minimum fill in `repos:` (which repos `wt-new` can target). The `lima:`
section sets the instance name, cpus/memory/disk and the persistent data disk.
See [config-reference.md](config-reference.md) for every key.

## 3. Start the VM

```bash
./platform/lima/up.sh
```

This renders the VM definition from your config (`limactl validate`s it),
creates the persistent data disk if configured and missing, and runs
`limactl start`. First boot downloads the Ubuntu image and provisions
everything (docker, node, gh, the agents, tmux, your opt-in stacks, the wt-*
helpers and the dashboard) — expect several minutes.

### If `limactl start` times out ("did not receive an event with the running status")

On slower machines or networks, first-boot provisioning can outlast Lima's
startup window, and `limactl start` gives up with that message and exit 1. The
VM is usually **not broken — it is still provisioning**: cloud-init keeps
running in the background and typically finishes on its own. Diagnose, don't
delete:

```bash
limactl shell <instance> -- cloud-init status   # "running" = still provisioning, wait;
                                                # "done" = it finished after the timeout;
                                                # "error" = look at the log below
limactl shell <instance> -- sudo cat /var/log/cloud-init-output.log | tail -50
```

Re-running `limactl start <instance>` is **safe** — all provisioning here is
idempotent, so it simply re-runs/completes the steps and this time reaches the
running state.

### Sizing (honest minimums)

The defaults (2 cpus / 4 GiB) are the realistic floor: enough for the base
install, the dashboard, and a couple of agent sessions on a small laptop. For
several parallel sessions, the `dotnet` stack, or docker-heavy dev loops, give
it 4 cpus / 8 GiB or more in the `lima:` config section. The 100 GiB disk is
sparse — it only occupies what's actually used.

## 4. One-time auth (inside the VM)

```bash
limactl shell worktree-vm      # or: ssh lima-worktree-vm
gh auth login                  # GitHub (clone/PRs)
claude                         # log in to Claude Code, then Ctrl-C
codex login                    # only if you use --agent codex; on this headless VM
                               # tunnel the OAuth callback from the Mac:
                               #   ssh -t -L 1455:127.0.0.1:1455 lima-worktree-vm 'codex login'
```

Auth state lives on the persistent data disk (`~/.claude`, `~/.codex`,
`~/.config/gh`, `~/.azure` are symlinked onto it), so it survives rebuilds.

## 5. Use it

```bash
wt-repos                       # the repos from your config
wt-new <repo> my-feature "optional opening task"
wt-ls                          # wt-resume / wt-rm / wt-review / wt-help
```

Dashboard: <http://localhost:7300> (or your configured port) — it's
port-forwarded to the Mac automatically.

Set `dashboard.ssh_host: lima-worktree-vm` in your config so the dashboard's
copy-attach and port-forward buttons produce ready-to-paste one-liners.

## The persistent data disk (what survives what)

| lives on | examples | survives `limactl delete` |
|---|---|---|
| data disk | `~/wt` (worktrees), `~/repos` (clones), `~/.claude`, `~/.codex`, `~/.config/gh`, `~/.config/wt`, `~/.azure`, `~/.wt-meta` (session markers **and** the PR-review watcher's `review-seen.json` ledger and the origins clicked in the dashboard, `review-origins.json`), the session-metadata dir from `sessions.meta_dir` (dashboard metadata + restore tombstones), `~/.cache/ms-playwright` (Playwright browsers — ~1.2 GB you don't want to re-download, and without it tests fail after a rebuild with "executable doesn't exist"), `~/.claude.json` (folder-trust list; persisted by copy, see below) | **yes** |
| VM disk | the OS, installed packages, `~/worktree-vm` (the repo clone) | no — reprovisioned on rebuild |

Why those last three matter: without the session metadata + tombstones nothing
is restorable with fidelity after a rebuild; without the `review-seen.json`
ledger the PR-review watcher would **re-spawn a review session for every PR it
had already handled** — the least obvious consequence; and without the
`~/.claude.json` trust list every worktree re-prompts for folder trust, which
hangs exactly the unattended (`--auto`) sessions.

`~/.claude.json` is the deliberate odd one out, layered in two mechanisms
because no single one is sound: it is a file Claude Code rewrites *atomically*
(rename replaces a symlink, so symlinking cannot work) and a provision-time
copy alone is one-way (the snapshot goes stale the moment Claude writes). So:
the file is copied opportunistically (restored on rebuild, snapshot refreshed
on every `limactl start`) for its non-critical state, and the part that must
never be lost — **folder trust** — is not synchronised at all but *re-asserted
from scratch* for every existing worktree on every provision run
(`provision/96-worktree-trust.sh`). Trust is therefore self-healing: even an
empty restored file is harmless, and worktrees created later get trust the
normal way (at unattended launch, or via the one-time dialog).

(WSL2 users: none of this applies to you — there is no data disk because the
distro's vhdx is already durable, so all of the above are ordinary durable
files there.)

One deliberately subtle detail: `~/wt` is a **bind mount**, not a symlink.
Claude Code keys conversation history on the physical working-directory path, so
a symlink would break `claude --continue` after a rebuild. The provisioning
handles this (including a boot-race self-heal); don't "simplify" it to a
symlink.

## Updating / rebuilding — what needs what

The guest only re-provisions **at boot**, and the guest keeps its own config —
so know which lever applies. `up.sh` is honest about this: on a RUNNING
instance it refuses (a bare `limactl start` there would be a silent no-op) and
prints these options.

**Without a VM restart** (running sessions keep running):

- **Config-driven features** (repos, `clone_paths`, dashboard settings,
  `sessions.meta_dir`): edit the host config, then

  ```bash
  ./platform/lima/up.sh --sync-config
  ```

  This pushes the host config into the guest, regenerates the derived env and
  restarts the dashboard. (Editing the guest's `~/.config/wt/config.yaml`
  directly works too — the shell library regenerates its env automatically;
  `sudo systemctl restart wt-dashboard` for the dashboard.)
- **Provisioning-level changes** (new `stacks:`, agents, tooling updates after
  a `git pull`): additionally run, inside the guest,

  ```bash
  git -C ~/worktree-vm pull --ff-only && bash ~/worktree-vm/install.sh
  ```

  **The pull is not optional.** `install.sh` provisions the clone it is *in*, and
  only the boot-time provision step ever pulls that clone — so "merge, then run
  install.sh" re-provisions the version the guest already had. It warns when it
  notices, but the warning is a net, not the instruction. Note also that
  `limactl shell` starts in the host directory you ran it from, mapped into the
  guest, **not** in `$HOME`: use absolute paths, e.g.
  `limactl shell <instance> -- bash -lc '…'`.

  Idempotent, no restart. Always go through `install.sh` (or a full boot) —
  it loads the derived env first; running a single `provision/*.sh` standalone
  will not see your config (e.g. `90-stacks.sh` then says "no stacks
  configured").

**With a VM restart** (kills all running tmux/agent sessions — resume with
`wt-resume` afterwards):

- **Re-run provisioning at boot**: `limactl stop worktree-vm && limactl start
  worktree-vm` — equivalent to the in-guest `install.sh`, as a reboot.
- **CPUs, memory, root disk size**: changed in place, the root disk kept —
  `limactl stop worktree-vm && limactl edit --memory N --cpus N [--disk N]
  --start worktree-vm`. `--disk` can grow the root disk, never shrink it.
  Put the same values in your config so the next render agrees.
- **Ports, added disks, host mounts**: `limactl delete worktree-vm`, then
  `up.sh`. Your work, sessions and auth survive on the data disk. Mounts go
  this way on purpose: only `up.sh` checks that the repo checkout, `hooks.dir`
  and `secrets.source` are still under a mount.

# Config reference

One file — `~/.config/wt/config.yaml` (start from `config.example.yaml`) —
drives everything. It is read by `install.sh`, by `platform/lima/up.sh` on the
macOS host, and (via derived files) by the `wt-*` shell library and the
dashboard.

## Derived files

`lib/config/generate-env.sh` turns the config into:

| file | consumed by |
|---|---|
| `~/.config/wt/env.sh` | sourced by `lib/wt/config.sh` (every interactive shell) |
| `~/.config/wt/dashboard.env` | `EnvironmentFile=` of the `wt-dashboard` systemd unit |

`install.sh` runs the generator; the shell library also re-generates
automatically whenever `config.yaml` is newer than `env.sh`. After config edits
that affect the dashboard, restart it: `sudo systemctl restart wt-dashboard`.

**Applying host-side config edits to a Lima guest**: the guest keeps its own
copy of the config (seeded once at first boot, never overwritten), so editing
the host file alone changes nothing. Run `platform/lima/up.sh --sync-config`
to push the host config into the running guest, regenerate the derived env and
restart the dashboard — no VM restart. Provisioning-level changes (`stacks:`)
additionally need `git -C ~/worktree-vm pull --ff-only && bash ~/worktree-vm/install.sh`
inside the guest — the pull because `install.sh` provisions the clone it is in and
only a boot pulls that clone, and `install.sh` rather than a bare
`provision/90-stacks.sh` because only the former loads the derived env. `lima:` cpus/memory/disk
change in place with `limactl stop` + `limactl edit` + start (the root disk is kept; see the
`lima` table). Ports, added disks and `host_mounts` still require `limactl delete` + `up.sh`. On WSL2 there is no host/guest
config split — edit `~/.config/wt/config.yaml` in the distro directly.

Precedence: repo defaults → your config → environment variables (the derived
env can be overridden per-invocation, e.g. `WT_SECRETS_SRC=... wt-seed-main`).

## Supported YAML subset

Two-or-three levels of 2-space-indented maps, scalar values, inline lists
(`[a, b]`) or 2-space-indented `- item` lists. Comments with `#`. Quote values
containing `#` or `:`. A leading `~/` in path values expands to `$HOME`.

## Keys

### Top level

| key | default | meaning |
|---|---|---|
| `repos` | `{}` | registry: short key → GitHub `owner/repo`. The key names the clone (`~/repos/<key>`), worktrees (`~/wt/<key>/<name>`) and session ids (`<key>--<name>`). |
| `clone_paths` | `{}` | key → absolute path of the main clone, when it must live somewhere other than `~/repos/<key>`. An entry wins unconditionally (bash and dashboard both honour it). On Lima, paths under `~` are also persisted onto the data disk. |
| `default_base_branch` | `main` | branch used when a clone's `origin/HEAD` cannot be resolved (wt-new base, wt-review merge-base). |
| `stacks` | `[]` | opt-in toolchains installed by `provision/90-stacks.sh`: `dotnet`, `powershell`, `azure-cli`, `pulumi`, `playwright`. |
| `stack_options.dotnet_version` | `""` | exact .NET SDK version for the dotnet stack (e.g. `10.0.301`), for when a project's `global.json` demands a specific band. A list (`[10.0.401, 11.0.100]`) installs each side by side in one `DOTNET_ROOT`; each worktree's `global.json` then selects its own. Provisioning fails if a listed SDK is missing from `dotnet --list-sdks` afterwards. Empty = latest LTS channel. The `WT_DOTNET_VERSION` env var (space- or comma-separated) overrides the config value. |
| `stack_options.playwright_browsers` | `[chromium, firefox]` | browsers the playwright stack installs (system packages via playwright's own `install-deps`, browsers into the default `~/.cache/ms-playwright`). Firefox is deliberately in the default set — it is the browser the product's users actually use; list only `chromium` to skip firefox's system packages. **Headless-only by policy**: no `--no-sandbox` default and no chromium AppArmor profile are shipped — headed chromium fails with "No usable sandbox!" under Ubuntu 24.04's `apparmor_restrict_unprivileged_userns=1`; if you need headed, write your own AppArmor profile (see `provision/60-bwrap-apparmor.sh` for the shape). |
| `stack_options.playwright_version` | `""` | playwright version for the stack; empty = latest. `WT_PLAYWRIGHT_VERSION` env var overrides. Playwright pins browsers per revision (e.g. `firefox-1538`): a version bump installs a new revision next to the old one and cleans nothing — reclaim space with `npx playwright uninstall --all`. |
| `ports` | `[]` | extra guest ports to expose to the host. Lima: rendered as portForwards. WSL2: informational (localhost forwarding is automatic). |

### `github`

| key | default | meaning |
|---|---|---|
| `review_owner` | `""` | one GitHub org/user the dashboard's PR-review watcher follows: shorthand for a single `review_origins` entry `<owner>: allow`. An explicit `review_origins` entry for the same owner wins. **With no allowed origin in the config or the dashboard the watcher is idle (it asks GitHub nothing); `PR_REVIEW_WATCH=0` turns it off.** |
| `review_origins` | `{}` | map of origin → `allow` or `deny`, where an origin is `owner` or `owner/repo`. The watcher searches **all** review requests addressed to you and keeps the ones whose origin is allowed. The most specific entry wins (`owner/repo` beats `owner`), and an origin that matches no entry is **skipped** (an allow-list), so a new organisation starts nothing until it is added. Each skip is logged with its origin and the entry that decided it. The dashboard lists the origins that asked and are not listed, and toggles any origin with a click; that state is stored in `~/.wt-meta/review-origins.json` (not in `dashboard.env`), is read on every poll and overlays this list, so a click survives `provision` and needs no restart; the panel's *reset* (or `state: "unset"` on `POST /api/review-origins`) takes a click back, and the config's entry applies again. Example: `owner-a: allow` and `owner-a/some-repo: deny` follow everything of `owner-a` except one repository. Whether or not `review_origins` is in the file, an `owner/repo: allow|deny` line anywhere but under `github: review_origins:`, a top-level `name: deny`, and a `github` key that opens a map, is called allow or deny, has a slash in its name, has the value allow or deny, or looks like a misspelling of `review_origins` are refused. (An unknown `github` key with an ordinary value is left alone until `review_origins` is in the file, so a setting added by a later version does not stop an install.) Once `review_origins` is in the file the `github` block is read strictly by `lib/config/parse-review-origins.sh`: only the known settings (`review_owner`, `review_origins`, `review_model`, `review_codex_model`, `copilot_reviewer`) and the entries are accepted, with 2 spaces per level and no quotes around `review_origins`; anything else (a misplaced entry, an inline map or list, an unknown key, odd indentation) makes `generate-env.sh` stop with a message, and the previous env files stay in use until the config is fixed. A value other than `allow`/`deny` is treated as `deny`, with a warning from `generate-env.sh`: ignoring it would leave a broader allow covering what was meant to be excluded. A `review-origins.json` that holds an entry it cannot read is unreadable as a whole: the watcher does not poll until it is fixed. |
| `review_codex_model` | `""` | Codex model for the second opinion inside the watcher's review sessions; empty = whatever `codex` defaults to. A plain slug only. |
| `review_model` | `""` | model for **watcher** review sessions (auto-started for PRs where your review is requested). Empty = account default. |
| `copilot_reviewer` | `copilot-pull-request-reviewer[bot]` | handle `wt-pr-draft` requests a review from once the draft is open. Configurable because the handle is GitHub's to change; empty skips the request. A failed request is reported, not fatal — the PR already exists. A request GitHub accepts without registering it is reported as well, and a read-back that fails is reported as not verified. |

**Repeat rounds.** When the author pushes again, or asks for a review again without pushing, the PR is owed a further round. The watcher writes that to its ledger (`~/.wt-meta/review-seen.json`) before it tells anybody, and the round counts as done only on proof. A running, unparked session that has the PR gets a note in its own file, `~/.wt-meta/<sid>.round`, shown on its card with a *✓ read* button; acknowledging removes the file, and only that click counts: a note that is merely gone (a session removed with `wt-rm`, a stray `rm`) was not read and is written again or routed again, and an acknowledgement of an older text never clears commits that came after it. A recipient that is stopped, parked or removed (a note dropped by `wt-rm` is reported by it) routes the round again: a new session `review-<n>-r<round>` starts from the PR's head as GitHub serves it, and stays owed until its worktree exists (tried again at the first poll after three minutes, about five minutes with the default poll interval). A push or a re-request while a round is owed makes it grow; it is not replaced. A review requested again on an unchanged commit is a round of its own that reads the threads and reports, without a Codex run. An entry of `PR_REVIEW_ORIGINS` whose origin cannot be read stops the whole watcher (it may have been a deny), like a toggle file that cannot be read.

A session has one note and one acknowledgement at a time and rounds are owed per PR: a recipient whose note is about another PR is occupied, so a second PR that shares it gets a session of its own. A PR that is no longer in the search (merged, closed, the review request withdrawn) owes nothing: its round and its note are dropped.


### `agents`

| key | default | meaning |
|---|---|---|
| `default` | `claude` | agent `wt-new` launches without `--agent`: `claude` or `codex`. |
| `default_model` | `""` | model for new **dev** sessions when no `--model` is given (Claude only; explicit `--model`/the dashboard dropdown always wins; the literal `--model default` forces the account default). Empty = your ACCOUNT default. |
| `review_model` | `""` | model for **pre-PR self-review** sessions — manual `wt-review` and the dashboard's review button (`wt-review --model` overrides per review). Empty = the account default — deliberately **not** `default_model`, so a self-review never silently inherits the dev tier. |
| `model_choices` | `[opus, sonnet, haiku]` | model aliases offered in the dashboard's model dropdown (Claude only; "account default" is always offered too). |

**Why three model keys, not one** (they have been merged twice and reverted
twice — do not "clean this up"): the three uses have different failure
economics, so they typically carry three different values.

- **Dev** (`agents.default_model`): recommend **mid-tier, not the cheapest**.
  Dev work in a real codebase is not purely pattern-following — spotting a
  second bug path while fixing the first, verifying a component exists instead
  of inventing it, refusing to push because the conventions say so. That
  behaviour is the first casualty of the cheapest tier. The cheapest tier *is*
  fine for mechanical work (dependency-bump follow-ups, renames, doc-only
  changes) — pass it per session with `--model`; recommendation, not
  enforcement.
- **Pre-PR self-review** (`agents.review_model`): recommend the **strongest
  tier you will pay for**. This is the gate that saves a day of external
  comment→fix→re-review round-trip, and the work is hypothesis-forming and
  experiment-running, not reading. The failure mode is asymmetric: a weak
  reviewer reporting "no findings" is worse than no reviewer — the work then
  proceeds with a stamp on it.
- **Watcher** (`github.review_model`): recommend **mid-tier**. It reviews
  someone *else's* PR; you read the report and decide yourself, so a missed
  nuance costs no lead time.

None of the keys is hardwired to a model; empty always falls back to the
account default. Adjust a live session any time with `--model` / `wt-model`.

**`claude --continue` keeps the conversation's original model.** This is not
in the docs and everyone building on it makes the same wrong assumption, so it
is pinned here with the measurement: on a live VM the account default was
changed to a cheaper model, the explicit per-session markers were removed, and
the sessions restarted — minutes later a resumed session's next turn still ran
on the old expensive model (verified in the conversation history's own
per-turn model records, not in the UI: marker and card said one thing, the
turns said another). Only an explicit `--model` on the resume switched it.
Consequence, already implemented: `wt-resume` (which `wt-restore`, the
dashboard's resume route and `wt-model` all funnel through) passes the
effective model explicitly — the per-session marker wins, `default_model`
fills in where no marker exists (and is then recorded so the card matches
reality). Only when both are empty is no flag passed, and a resumed
conversation then keeps its own historical model — changing your *account*
default does not retro-apply to resumed conversations.
| `model_choices` | `[opus, sonnet, haiku]` | model aliases offered in the dashboard's model dropdown (Claude only; "account default" is always offered too). |

Changing a session's model later: `wt-model <repo> <name> <model|default>` (or the
model dropdown on the session's dashboard card). It records the model and
relaunches the session — the conversation is kept (`claude --continue`); a live
process cannot switch models without a relaunch, and anything mid-generation at
that moment is interrupted. The dashboard card always shows the **effective**
model: the recorded per-session model, or an explicit "account default" when
none is recorded (that account setting cannot be read from outside — and may be
your most expensive model).

### `dashboard`

| key | default | meaning |
|---|---|---|
| `port` | `7300` | dashboard HTTP port (bound to 127.0.0.1 in the guest; forwarded on Lima, localhost-forwarded on WSL2). |
| `deploy_url_regex` | `""` | regex that recognises deploy/preview URLs in PR bodies/comments; first match becomes the card's "deploy" link. **Empty = feature off** (and no extra `gh` calls). |
| `ssh_host` | `""` | this VM's ssh alias as reachable *from your workstation*; used in the copy-attach / port-forward one-liners. Empty = plain `tmux attach` commands without the ssh hop. |
| `task_template` | `""` | instruction the dashboard appends when you submit a **bare** issue/PR URL with no prompt of your own — your house rules for how work gets done. The factual lines (which issue, which repo, which branch) are always generated; this replaces only the closing `Plan, implement, run the relevant tests, keep commits scoped.` line. Empty = that default. |

The parser takes single-line scalars only, so a multi-step `task_template` travels
as one line: a literal `\n` becomes a newline. Placeholders are substituted before
the session sees the prompt — `{repo}` (owner/name), `{repo_key}`, `{name}`,
`{sid}`, `{branch}`, `{kind}` (`issue`/`pr`), `{number}`, `{url}`, `{title}`,
`{meta_dir}` (`~/.wt-meta`, handy for pointing a session at a file that must
survive its worktree). An unknown placeholder is left untouched rather than
blanked, so a typo shows up in the session prompt instead of vanishing.

### `ide`

| key | default | meaning |
|---|---|---|
| `backend` | `none` | `wt-ide` backend: `none` (feature off), `rider` (JetBrains Gateway remote-dev; one backend at a time), `code-server` (VS Code in the browser; one instance per worktree). |
| `port_base` | `6000` | first port for per-worktree code-server instances (first free port from here is used). |
| `rider_version` | `2026.1.3` | Rider version downloaded on first `wt-ide` use (arch-appropriate tarball). |

### `secrets`

| key | default | meaning |
|---|---|---|
| `source` | `""` | durable folder holding per-repo gitignored config, repo-relative under `<source>/<key>/`. `wt-seed-main` copies from here into the main clones. Empty = `wt-seed-main` only fires the `seed-main` hook. |

### `sessions`

| key | default | meaning |
|---|---|---|
| `meta_dir` | `~/.wt-sessions` | where the dashboard keeps per-session metadata JSON; tombstones of deleted sessions live in `<dir>/archive`. Point at an existing directory when migrating from an older setup. On macOS/Lima this directory is persisted on the data disk automatically (derived from the config, wherever you point it, as long as it is under `~`); on WSL2 it is durable by itself. |

### `hooks`

| key | default | meaning |
|---|---|---|
| `dir` | `~/.config/wt/hooks` | directory with your hook scripts. See [hooks.md](hooks.md). |

### `lima` (macOS host only — read by `platform/lima/up.sh`)

| key | default | meaning |
|---|---|---|
| `instance` | `worktree-vm` | Lima instance name (ssh alias becomes `lima-<instance>`). |
| `cpus` / `memory` / `disk` | `2` / `4GiB` / `100GiB` | VM sizing (defaults fit a small laptop; 4/8GiB+ recommended for parallel sessions or heavy stacks). Changed in place: `limactl stop <instance> && limactl edit --memory N --cpus N [--disk N] --start <instance>`. The root disk and everything on it survive; `--disk` grows it but cannot shrink it. Mirror the new values here so the next render agrees. The disk is sparse. |
| `data_disk` | `worktree-data` | persistent Lima data disk name; created by `up.sh` when missing. Persists `~/wt`, `~/repos`, `clone_paths` under `~`, agent/CLI auth (`~/.claude`, `~/.codex`, `~/.config/gh`, `~/.azure`), `~/.config/wt`, `~/.wt-meta` (markers, the PR-review `review-seen.json` ledger and the `review-origins.json` toggles), the `sessions.meta_dir` directory, `~/.cache/ms-playwright` (browser binaries, ~1.2 GB for chromium+firefox), and `~/.claude.json` (by copy). **Empty = no persistence.** |
| `data_disk_size` | `60GiB` | size used when creating the data disk. |
| `host_mounts` | `["~"]` | host paths mounted read-only into the guest, each at the same path (`~`/`~/…` expand to your host home). `none` or `[]` = no mounts. The guest clones worktree-vm from the host checkout only when it is under one of them, and reads absolute host paths in `hooks.dir`, `secrets.source` and `clone_paths` only through them; `up.sh` warns at render time about any it leaves out. Narrow it when guest tools that walk `/` reach protected macOS folders through the home mount — macOS then blocks all access through the mount until a privacy prompt is answered. Needs `limactl delete` + `up.sh`: `limactl edit --mount-only` could change it in place, but only `up.sh` re-checks the coverage above. |

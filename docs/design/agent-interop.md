# Design note: sessions of any vendor, addressable, in teams

Today a session is reachable only if its vendor happens to offer a channel. One does;
the others are driven by typing into a terminal. This describes making every session
addressable over one protocol, grouping sessions into teams with an explicit rule about
who may address whom, and showing that grouping in the dashboard.

Of this, step 1 of the first step is built ([session state](../session-state.md)); nothing
else is started. The first step at the bottom is deliberately independent of every protocol
choice above it.

This is a design note, not documentation of how things are: the other files in `docs/`
describe the present. Related issues: #12 (the dashboard), #13 (the event stream), #18 and #19.

## Decided (2026-12-11)

Three decisions of the maintainer, recorded here so the parts below are read with them. The
observations they rest on come first; the passages they change are marked where they stand
and not rewritten.

### What was looked up

**P1 — Who publishes the two ACP bridges of O10.** `@agentclientprotocol/claude-agent-acp`
(latest 0.117.0, 2026-12-10) and `@agentclientprotocol/codex-acp` (latest 2.13.0,
2026-12-02) come from the GitHub organisation `agentclientprotocol`, which GitHub marks as
verified. Both list the same two npm maintainers; the repository's main contributor (490
commits) states Zed Industries as employer. Neither package is published by Anthropic or
OpenAI. The Claude bridge was `@zed-industries/claude-code-acp` until 2026-02 and
`@zed-industries/claude-agent-acp` until 2026-03; both old names are deprecated with a
pointer to the new one.

**P2 — How they are published.** The latest version of each was published by GitHub Actions
through npm trusted publishing and carries a provenance attestation. The Claude bridge has
484 published versions since 2026-03-26; its README says every push to `main` publishes a
preview version. The repository had 166 open issues on 2026-12-11.

**P3 — What the Claude bridge contains.** Its dependencies, pinned exactly: `zod`, `diff`,
`@agentclientprotocol/sdk` and `@anthropic-ai/claude-agent-sdk`. The last is published from
`anthropics/claude-agent-sdk-typescript` by Anthropic accounts. The README lists, beyond
prompt and stream, a set of extensions under `_meta.jetbrains.air.*` and handling of `/mcp`
and `/plugin`. Licence Apache-2.0.

**P3b — What the Codex bridge contains.** Its dependencies: `zod`, `diff`, `open`,
`cross-spawn`, `@openai/codex`, `vscode-jsonrpc` and `@agentclientprotocol/sdk`, all but the
last as caret ranges, the last as a tilde range. Licence Apache-2.0.

**P4 — Not looked up.** Whether either bridge makes network calls of its own, and whether a
Claude session started in stream-json mode can still carry Remote Control.

**P5 — The reference implementation.** "The reference implementation" here and in part 6
is an open-source desktop supervisor for agent sessions (MIT), read at one tagged release on
2026-10-13. Its Claude adapter was 2,476 lines at that tag, counted again on 2026-12-11.
The comparison of 2026-10-13 is not recorded apart from what this note took from it; the
three routes named in D2 are its summary, restated there in full. Its name and commit are
deliberately not recorded here.

### The decisions

**D1 — ACP is the primary session channel.** This confirms part 3. Every session is
addressed over ACP; per-vendor channels are implementation behind it, not something the
dashboard or the orchestrator sees.

**D2 — No third-party code in the path of a conversation.** Rests on P1 to P3b: the bridges
are well published, but they are not the vendors' own, they change several times a day, and
everything a session says passes through them. So:

- The engine of the reference implementation (P5) is not adopted as ours. That closes the
  third of the three routes to live interaction weighed on 2026-10-13 (P5): typing into the
  pane, driving the agent's structured stream ourselves, or running that engine under our
  dashboard.
- The two bridges of O10 are not installed. For an agent that does not speak ACP natively we
  write the translator ourselves, against that agent's own structured interface: Claude
  Code's stream-json mode, Codex's `codex app-server`. The bridges are Apache-2.0 and may be
  read to see how ACP messages map onto each vendor's events.
- An agent that speaks ACP natively (Mistral Vibe, Grok Build) is connected directly.

The cost is ours: a translator per non-native vendor, to be kept working when that vendor
changes its stream format. As a measure of size: the reference implementation's Claude
adapter is 2,476 lines (P5).

**D3 — Losing `tmux attach` is accepted.** If a protocol-driven session cannot also be a
pane, the attach route goes. This closes open question 1.

### What follows

- C2's "two need a bridge that runs in the guest" becomes "two need a translator we write".
  Open question 2 (what the bridges expose) is replaced by: what each vendor's own
  structured interface exposes for permission mode, model switching and interrupts.
- A session on the channel reports its state through the channel. The hooks of part 7 and
  the first step remain the source for sessions that still run in a pane, which makes that
  step a transition and not the end state.
- P4's second point has to be answered before the first Claude session moves: the
  orchestrator reaches sessions over Remote Control today, so if that channel does not
  survive, the mailbox of part 4 and the steering of part 8 must exist first.
- Threat-model item 4 ("ACP bridges run commands on the agent's behalf") applies unchanged
  to our own translators.

## What is true today (2026-10-15)

Observations only; the reading of them is in the next section. File and line numbers are
those of commit ab5c69d, the head of `main` on that date; they have moved since.

**O1 — The dashboard is 1,369 lines**: `dashboard/server.js` 903 and
`dashboard/public/index.html` 466, the latter with its CSS and JavaScript inline. No build
step, no dependencies beyond node's standard library. The `wt-*` shell layer is 1,590 lines.

**O2 — Every write already goes through the shell functions.** `server.js` shells out for
all of them: `wt-new` (:429), `wt-rm` (:670), `wt-restore` (:774), `wt-resume` (:820),
`wt-model` (:852), and reads the repo registry with `wt-repos` (:198). The server holds no
session logic of its own.

**O3 — Session state is read from the screen.** `server.js:168`:

```js
const working = /(✻|✳|✶|Crunched for|esc to interrupt|\btokens\b.*\besc\b)/i.test(tail);
```

A regular expression over the last eight non-empty lines of `tmux capture-pane`. Everything
the dashboard knows about what a session is doing comes from that, plus a `recap` line
picked by a second set of patterns.

**O4 — The LLM attention digest exists to interpret that screen.** It is a second model
call whose input is the captured pane.

**O5 — Only one vendor has a channel.** `lib/wt/agent.sh:24` launches Claude with
`--remote-control <label>`. `lib/wt/agent.sh:12` records the other case: *"Codex has no
claude.ai remote-control/--name; drive it via tmux attach."*

**O6 — There is no chat.** A session can be created with a task, and after that the
dashboard only reads. The single `tmux send-keys` in the repository is the `/color` call at
session start, `lib/wt/color.sh:17`.

**O7 — Codex is not used over MCP.** The review calls the CLI subcommand directly,
`lib/wt/codex-review.sh:118`: `codex review -c sandbox_mode="read-only" --base "$base"`.
The helper's own comment states that Codex no longer serves MCP. Sessions start the plain
interactive CLI (`codex`, `codex resume --last`).

**O8 — `lib/wt/hooks.sh` is our own lifecycle hook runner**, for optional overlay scripts.
No Claude Code hook is installed by this repository.

**O9 — Output is shaped for humans.** `wt-ls` (`commands.sh:584`) already splits on TTY:
aligned table interactively, flat tab-separated rows when piped. `wt-repos`
(`commands.sh:616`) prints `  <key>  <owner/repo>` with padding, which `server.js` strips
again with a regular expression. No command returns a session id as a value to chain on,
and errors are English sentences.

**O10 — Protocol support per vendor, as published:**

| Agent | ACP entry point | Native |
|---|---|---|
| Grok Build (xAI) | `grok agent stdio` | yes |
| Mistral Vibe | `vibe-acp` | yes |
| Claude Code | `@agentclientprotocol/claude-agent-acp` | no, bridge |
| Codex | `@agentclientprotocol/codex-acp` | no, bridge |

**O11 — A2A reached v1.0 under the Linux Foundation** with three bindings (JSON-RPC over
HTTPS, gRPC, HTTP+JSON), a stateful task lifecycle, SSE streaming and signed Agent Cards.
Published analyses of 2026 name cross-vendor identity as an open gap: two A2A agents from
different vendors do not interoperate without a separately negotiated trust mechanism. No
coding CLI ships A2A.

**O12 — Claude Code exposes 33 hook events**, including `Notification` with matchers
`permission_prompt`, `idle_prompt`, `agent_needs_input` and `agent_completed`, plus `Stop`,
`PermissionRequest`, `SessionEnd` and `SubagentStop`. Every hook receives `session_id`,
`cwd` and `transcript_path` on stdin; not every event carries `permission_mode`.

**O13 — ACP leaves the conversation with the agent.** In the specification, `session/new` has
the **agent** issue the session id. On `session/load` the client sends only that id and the
agent replays the conversation through `session/update` notifications; the client replays
nothing. `session/resume` restores the context without replaying at all. Both are gated on
capabilities the agent declares.

**O14 — What needs node in the guest, measured 2026-10-15.** One product repository used
with this core needs node to build. The dashboard is a node program. `codex` resolves to
`codex.js`, a node launcher that spawns a native binary shipped in the same package at
`@openai/codex-linux-arm64/vendor/aarch64-unknown-linux-musl`; on macOS the same version is
a Homebrew cask and a native executable that runs with no node present at all. `claude`
resolves to `claude.exe`, a native ELF aarch64 binary for which npm is only the delivery
route.

**O15 — The dashboard carries no dependencies, measured 2026-10-15.**
`dashboard/public/index.html` is one self-contained file: no `package.json`, no bundler
configuration, zero external `<script src>`, zero external stylesheets, zero `import` or
`require`. `dashboard/server.js` imports four standard-library modules — `http`,
`child_process`, `fs`, `path` — and nothing from npm. (Since the PR-review origin filter it
also loads `./review-origins.js`, a file of the dashboard's own with no imports; the finding stands.)

**O16 — The board is rebuilt wholesale on every tick.** `load()` assigns
`list.innerHTML` with the rendered sections, on a timer whose default is five seconds. The
new-session textarea sits outside that element and survives; anything inside a card does not.

**O17 — Every session runs as the same user.** Measured in the guest on 2026-10-22: four
`claude` and two `codex` processes across six sessions, all owned by uid 501. There is no
per-session uid, so the kernel draws no boundary between one session and another, nor between
a session and anything on the shared disk.

**O18 — Where per-session Claude settings already live, and what overwrites them.**
`_wt_seed_perms` (`lib/wt/perms.sh:51`) writes `<worktree>/.claude/settings.local.json` and
adds it to the repository's `info/exclude` so it never dirties the worktree — but it returns
at line 22 without writing anything when a session has no `auto`, no `deny-post` and no extra
read directories. Separately, a downstream overlay's post-provision hook may merge the host's
`~/.claude/settings.json` over the guest's (`hooks/examples/post-provision.sh` names that as
something a hook can do); the one observed does it with `Object.assign({}, vm, host)`, a
shallow merge in which a host key replaces the guest's value wholesale. That code is not in
this repository.

## What follows from it

**C1 — The vendor asymmetry is structural, not incidental.** O5 plus O6: the system can
address a Claude session because Anthropic ships a channel, and cannot address the others
because their vendors do not. Any design that keeps per-vendor channels keeps the asymmetry.

**C2 — ACP is the only layer all four speak today** (O10). Two speak it natively; two need
a bridge that runs in the guest, where node already runs for the dashboard. *(Changed
2026-12-11, D2: the two get a translator we write, not the published bridges.)*

**C3 — Discovery is not the problem; addressing is.** A2A's Agent Cards solve finding agents
one does not already know. Every session here is started by this system (O2), so the
inventory exists by construction — it is `wt-ls` plus `~/.wt-meta`, which today return no
address. Combined with O11, A2A buys a capability that is not needed and an identity problem
that is not solved.

**C4 — The screen is the wrong source for state** (O3, O4). The regular expression encodes
one vendor's spinner glyphs; a release that changes them silently reports every session as
waiting. O12 shows the same facts are available as typed events for one vendor, and ACP
supplies them for the rest.

**C5 — The MCP server is the small part.** O2 shows the shelling-out pattern already works
and is in production. What is missing is a machine contract on the functions it calls (O9),
not a server.

**C6 — A mailbox is nobody else's job.** ACP is client-to-agent within a turn; MCP is
agent-to-tool. Neither holds a message addressed to a session that is mid-turn. That queue
is this system's own work.

**C7 — The core must not assume a runtime, however much this machine has one.** O14 splits
into three different kinds of dependency: the product repository genuinely needs node, the
dashboard needs it by our own choice, and `codex` needs it only because of how it was
installed here. None of that is a property of the core, which is meant to run where no such
repository exists. Whatever the engine is written in, the state it keeps should be readable
without it.

**C8 — The dashboard is part of the core, so "installs without a runtime" binds it too.** It
is the primary instrument rather than an optional front end, which rules out leaving it on a
runtime the core does not otherwise need. O15 makes that cheaper than it sounds: with no
bundler and no imports the frontend is servable unchanged by anything that speaks HTTP, and
with four standard-library modules and no npm there is no ecosystem to port — only logic,
part of which (`paneState`, the digest) this plan deletes anyway.

## The design

### 1. A machine contract on the `wt-*` functions

`--json` (or `WT_OUTPUT=json`) on the read commands; a single structured line from the write
commands, including the session id. Exit codes documented per command. This is the
prerequisite for everything below and it pays off twice: the dashboard stops parsing padded
text (O9).

### 2. An MCP server for the orchestrator

Thin: validate arguments, call the shell function, return JSON. The shell layer stays the
single implementation — it is the tested one. The server exposes the orchestrator's verbs
(list, create, read, resume, review, stop, hand off), not the outward ones. `wt-push` and
`wt-pr-draft` stay behind the user's hand; `wt-handoff` already exists to say that a session
is blocked on a step it may not take itself.

Transport is stdio. A guest orchestrator starts it as a subprocess; from the host it is
`ssh <guest> wt-mcp`.

**One engine, two clients.** The orchestrator must be able to operate the board, and it does
that through this server, not through the dashboard's HTTP API. Driving the web endpoints
would make the UI's transport the integration contract, so every new agent capability would
have to become a web endpoint first. The person works through the browser and the
orchestrator through MCP; both sit on the same core. Shared state falls out of the storage
design — the dashboard reads the files the MCP server writes — so an action is visible on
the board whoever took it, over the event stream described in part 6.

**The orchestrator gets the board, not the rows.** A `read_board` tool returns the same
grouping, priorities, handoff flags and team nesting the person sees. Handing it a flat
session list instead would have it reason about a different picture — reporting that
everything is running while three sessions sit waiting on a person.

**The toolset is deliberately a subset.** Two cases where the orchestrator must not be able
to do what the person can: deleting a session that holds uncommitted work, and clearing a
handoff flag. That flag exists to say a person has to act; an agent that can clear it has
removed the mechanism rather than satisfied it. Which verbs are withheld belongs written
down here rather than emerging from whichever endpoints happened to get a tool.

### 3. ACP as the uniform session channel

*(Confirmed 2026-12-11, D1; for Claude and Codex through our own translators, D2. Not
confirmed: that Remote Control stays available, see P4.)*

Every session gets an ACP connection, whichever vendor it runs. Remote Control stays
available for Claude sessions as an extra channel, no longer the only one. ACP's own remote
support is marked work-in-progress upstream, which does not apply here: the client runs in
the same guest as the sessions, so stdio suffices. The tunnel sits between browser and
dashboard, not between client and agent.

### 4. Registry and mailbox

The registry is `wt-ls --json` extended with an address per session. The mailbox is a queue
per session, drained when that session is idle. Every message carries sender, recipient, a
task id and a state — `submitted`, `working`, `input-required`, `completed`. That is A2A's
lifecycle shape without A2A's machinery, so the outward leg can be replaced later without
rewriting the senders. How both are stored is under *Where state lives* below: a file per
session for the registry, a maildir for the queue, and no database for either.

### 5. Teams, and who may address whom

A team is one lead session and its members. Membership is metadata on the session, the way
agent, model and priority already are, so `wt-ls` can report it and a rebuild preserves it.

- **A team may mix vendors.** A Codex lead with a Claude member and a Vibe member is a
  normal team; the lead's vendor constrains nothing.
- **Policy per team**, enforced at delivery by the engine, not by instructing the agents:
  - `star` (default) — members address the lead, the lead addresses members, member to
    member is refused.
  - `mesh` — members may address each other.
  - `isolated` — nothing inbound except from the lead.
- **Outward steps are never delegated.** A member needing a push or a PR raises a handoff,
  as today.
- A refused delivery is reported to the sender as a failed task, not dropped silently.

Enforcement belongs at the transport because an agent that can be prompted into addressing
a peer can also be prompted out of respecting a rule written in its prompt. "At the transport"
means the engine's channel specifically, not the queue on disk: see *Delivery is a call, not a
file*. A policy checked against a `sender` field that the sender itself wrote is not a policy.

### 6. What the UI must show

- **Nested rows.** A team renders as the lead with its members indented beneath it, in the
  lead's colour. Attention badges aggregate upward, so a team is one thing to triage.
- **List-details.** Three regions: the session list, the selected session's transcript with
  a composer, and an inspector holding metadata and actions.
- **No buttons in a row.** A row is one click target. Today a card carries eleven to
  thirteen interactive controls, which at fifteen sessions is over 150 on one page. Actions
  move to the inspector and a command palette, both rendered from one registry of command
  ids rather than per-button handlers.

**The composer is a write path and belongs behind the guard.** Sending a message from a card
is a browser-to-session write, the same class the request guard now covers (#15): it
takes the Host, Origin and Content-Type checks like any other mutating endpoint. The person
is the board's owner rather than a team member, so the delivery policy of part 5 does not gate
them — but the engine still stamps the sender as *the person* rather than as a session, so a
message from the board is distinguishable from one agent addressing another.

**Updates are pushed, not polled.** The browser opens one `text/event-stream` and the
server sends changes; the five-second timer goes. This is not an optimisation. O16 is the
reason: a composer inside a session card cannot survive a tick that reassigns
`list.innerHTML`, so a person typing a message would lose it every five seconds. In-place
updates are a precondition for the conversation of part 3, not a refinement of it.

SSE is a transport and not a source, though. A server that does not know when something
changed will poll itself and push the result, which moves the polling rather than removing
it. The source is part 7: hook events and ACP notifications appended as they happen. So this
lands with or after the hooks; before them it is cosmetic.

Not everything has a source, and the design should say so rather than imply that everything
is pushed:

| Fact | Source |
|---|---|
| Session working, waiting, turn finished | hook event, ACP notification — pushed |
| A message arriving in a mailbox | file change — pushed |
| Pull request and CI status | `gh` calls; no webhook reaches the guest — still polled, server-side |
| A session dying under a vendor with no session-end event | periodic sweep |

Three mechanics worth fixing now rather than discovering later. The first event on the stream
is a full snapshot and everything after it a delta, because a separate "fetch the snapshot,
then open the stream" leaves a gap in which changes are missed. Events carry an increasing id
so `EventSource`'s own reconnection with `Last-Event-ID` resumes by reading on from an offset
in the append-only log — the storage design already provides exactly that. And a `:ping`
comment every fifteen to thirty seconds, or an idle connection is dropped somewhere along the
way.

**The stream must not get CORS headers.** The request guard checks `Origin` only on mutating
requests, since a stream is a GET; what protects it is that browsers refuse a cross-origin
`EventSource` unless the server sends `Access-Control-Allow-Origin`. That header is precisely
what someone adds while debugging "the stream will not connect", and it would hand every page
open in the browser a live read of the board. The Host check covers rebinding; this is the
trap that remains.

**This is a board first, and that is a deliberate divergence.** The reference implementation
we looked at is chat-first: the person talks to an orchestrator, and sessions live under that
conversation. Here it is the other way round. The dashboard is the primary instrument — the
overview of every issue being managed at once — and a conversation with a session is a detail
pane inside it, not the way in. The orchestrator routes and acts; it is not the person's
interlocutor.

That is why the parts a chat-first design does without are the ones carrying this interface:
priority, park, the handoff flag, the triage sections and the attention ordering. They are
not decoration on a session list; they are the reason the board is usable at fifteen
concurrent items.

### 7. Session state from hooks, not from the screen

Install Claude Code hooks that append one JSON line per event (O12); read the transcript at
`transcript_path` for content. For other vendors the same facts arrive over ACP. `paneState`
stops being the only source but does not become dead code: hooks exist for Claude alone, so
Codex and Vibe sessions keep it until ACP lands and supplies the same facts. It is demoted to
the fallback for vendors without an event source, and the attention digest becomes optional
rather than load-bearing.

### 8. Steering and side questions, without typing into a pane

Two ways for the person (or the orchestrator) to reach a running session that today both go
through the terminal. Both rest on A5 and A6 under *Read elsewhere* below.

- **Steer.** A correction for a session that is mid-turn goes into that session's mailbox
  (part 4) with kind `steer`. Unlike the idle-only drain of part 4, a `steer` message is
  drained mid-turn: a Claude Code `PreToolUse` hook takes it before the next tool call and
  returns it as the reason the call does not run, so the model reads the correction at its
  next step instead of after its turn. Nothing is typed into the pane and nothing is killed.
  Two costs follow. The call that was denied may have been fine, so the model redoes or
  drops that step. And a turn that makes no further tool call never reaches the hook; the
  `Stop` hook (O12) then delivers the steer at the end of the turn, which is also where
  vendors without hooks get it. This is the delivery path for a hand-off to a session that
  is running. A hand-off to a session that has stopped waits in its mailbox just as the
  `<sid>.handoff` marker does today; that case is the stall floor, item 2 of *What we take from
  it* below (#18).
- **Ask aside (`/btw`).** A question about what a session is doing, answered without
  disturbing it: one tool-less model call over that session's transcript up to its last
  complete request, streamed to the asker. The session itself never sees the question. This
  is cheaper and safer than asking the session, which would spend a turn and can change its
  course.

Both are writes in the sense of part 6: the composer that sends them sits behind the request
guard, and the engine stamps the sender.

## Read elsewhere: an open-source multi-agent console (2026-12-10)

An open-source (AGPL-3.0) console that runs many agents on one task. We read the source of
one release: nothing built or run. Read for ideas only: because of the licence no code is
copied into this repository. Its name, and the file and line behind each observation, are
deliberately not recorded here.

### What it does

**A1 — Coordination through a graph, not messages.** A planner writes work items ("intents")
as nodes; workers claim one with a compare-and-set `UPDATE … WHERE state='open'`; results
come back as nodes with typed edges (`spawns`, `derived_from`, `yields`). States are a
database CHECK: `open → running → done | blocked | exhausted | stopped | paused`.

**A2 — The planner is event-driven, debounced, and stateless per round.** Finished work, a
finding, or a human change to the goals sends a trigger; a burst is debounced into one
round, and a heartbeat (minimum 600 s) runs a round when nothing happens. Each round is a
fresh model session. What carries over is a to-do list per task that the planner writes
itself.

**A3 — The round starts with the facts, not with a request to look.** The prompt opens with
the concrete triggers ("intent #12 finished, its conclusion: …", truncated to 800
characters) and a prefetched overview of the whole graph, so the planner does not spend a
tool call fetching it. The static instructions stay in the system
prompt and the per-round situation goes in the user turn, which keeps the system prompt
cacheable.

**A4 — Rules the planner is held to.** Written into its prompt:
- *A floor against stalling.* If the goal is not met and nothing is open or running, the
  round must produce work. A heartbeat round that finds nothing active is told so
  explicitly.
- *No duplicates.* A new item is compared against open, running and recently finished ones
  before it is created.
- *How a finished item stopped decides the next step.* `done` is not repeated unless there is
  materially new information; `exhausted` (budget ran out) and `blocked` (model or network
  failure) are first inspected through their trace, then continued, retried, or replaced by a
  different approach.
- *Serial chains are dispatched one step at a time.* A chain whose steps depend on each
  other's output goes on the to-do list; only the step whose precondition is met is
  dispatched. Only independent work runs in parallel. At most four new items per round,
  submitted in one call.
- *The planner plans and does not execute.* It may look at the target at most three times,
  and only at the start, to phrase the first items better.
- *A goal is closed only with evidence.* Each goal is marked met separately, citing the node
  that proves it; a goal with a number in it ("100% coverage") is checked against the
  measured value first. The task is done when its last goal is proven, by no other route.

**A5 — Steering a running worker.** A steer verb puts a message in a per-item queue; a
pre-tool-use hook drains it before the worker's next tool call and hands it to the model
instead of running the tool. The planner has the same verb, and
on a heartbeat round is told to use it on items that stalled or drifted, and to kill those
that went wrong entirely.

**A6 — Asking aside.** `/btw <question>` is answered by a one-shot, tool-less model call over
a snapshot of the target agent's last complete request, saved every 250 ms; the answer
streams over SSE; four concurrent, 120 s timeout, 409 when the target is busy.

**A7 — Live updates.** Every step goes through one function that writes an `activity` row
with an increasing `seq` and then publishes it; the stream endpoint subscribes first,
replays from `since` or `Last-Event-ID`, then tails, skipping sequence numbers already sent.
Its graph view polls every 20 s instead of using that stream.

**A8 — What not to copy.** The console listens on all interfaces by default; the first
visitor sets the admin password; the token is accepted in the query string; CORS is `*`;
agents run with permissions bypassed and only a hook gates them.

### What we take from it

1. **Our plan session should become a planner that wakes up, not a one-shot.** Today a plan
   session writes the plan file once and is removed. A2 and A3 show
   the cheaper shape: a short, fresh round per trigger (an item committed, a review
   finding, a CI result, a new PR comment), with the plan file as the carried-over to-do
   list and the triggers stated first. No session has to stay alive between rounds.
2. **The stall floor is the check we are missing** (A4). #18 is an
   instance: work was handed to a session that was not running, and nothing noticed that
   nothing was active. A heartbeat that asks "is any item open with nothing running on it?"
   catches that whole class.
3. **Close a plan item with evidence, not with a status.** A4's per-goal proof maps onto the
   `acceptance` line of each plan item: an item becomes `done` by citing the commit, test or
   measurement that meets it. A number in an acceptance line is checked against the
   measured value.
4. **Distinguish how a session stopped.** A1's `exhausted` and `blocked` next to `done` are
   the distinction the dashboard lacks today between "finished", "ran out of context or
   budget" and "failed on the outside", and each calls for a different next step (A4).
5. **Steer and ask aside** — part 8, from A5 and A6.
6. **The stream design in part 6 holds up** against A7, with one addition: subscribe before
   replaying, and skip sequence numbers already sent, so nothing falls between the replay
   and the tail. A7's graph is also the warning: a view that keeps polling when a stream
   exists ends up with two truths. The graph view (#19, part of #12) reads the same
   stream as the list.
7. **A8 confirms the threat model below** rather than adding to it: bind to 127.0.0.1, no
   first-visitor setup, no credentials in URLs, no CORS on the stream, and permissions stay
   with the agent's own permission system rather than a single hook.

## Where each part lands

| Part | Repository |
|---|---|
| Machine contract, hooks, MCP server, ACP channel, registry, mailbox, teams | this repository |
| Dashboard: list-details, nesting, command registry | this repository |
| Which agents exist on this machine, accounts, per-organisation defaults | the private overlay |

Nothing in the design is specific to one organisation, product or customer, so the core
belongs in the public repository and the overlay only says which vendors are configured here.

## Where state lives

The core is meant to run outside the environment it was written in (C7), so the question is
not only what works here but what a stranger has to install. Zero packages beats one portable
package, and that turns out to be reachable: nothing below needs a database.

### What ACP session state actually is

The conversation is the agent's property and so is its persistence (O13). What this system
keeps per session is a **handle** — which agent, which session id, which working directory,
which MCP servers — of a few hundred bytes. `~/.wt-meta` is already exactly that, and holds
114 such files today.

That reframes the question. "Storage for an ACP session" is not a transcript store; the
transcript is either the vendor's file or something the agent replays on request.

### Four shapes, no database

| What | Where | Why |
|---|---|---|
| Handle and metadata — agent, session id, cwd, team, policy, priority | one small file per session | a few hundred bytes, read far more often than written |
| Vendor transcript | the vendor's own file, referenced and never copied | it exists; a second copy would diverge |
| Received events — hooks, ACP `session/update` | append-only JSONL, one file per session | hooks: each call is its own process, so one `write` per line on `O_APPEND`, under 4096 bytes; tailable |
| Mailbox | maildir, but as engine-internal state — see *Delivery is a call, not a file* | `rename(2)` gives exactly-once without a transaction; it gives nothing at all about who sent what |

The event log is only needed for agents that cannot `loadSession`. For the rest the history
is asked back from the agent rather than kept.

### Delivery is a call, not a file

The maildir above settles *delivery*. It is tempting to let that stand in for *authority*
as well. It does not. With one uid and the queue on a shared disk (O17), a session can write
straight into another session's `new/` and put any `sender` on it, which makes the star policy
of part 5 a label rather than a rule. Atomicity is not authorisation.

So the queue is not the interface. A session never writes a message; it asks the engine to
send one, over the ACP or MCP channel the engine already owns — and the engine spawned that
session, so it knows which connection belongs to whom. The sender is stamped from the
connection and never read from the message. The maildir stays as the engine's own durable
queue, in a directory no session has reason to touch.

State the limit plainly, because it does not disappear: with a single uid there is no
kernel-enforced boundary. An injected session told to write files directly can still reach
that directory, and nothing in this design stops it — the protection is that files are not
the transport, so going around the engine takes deliberate action rather than using the
documented route. What would make it enforceable is a uid or user namespace per session, so
the engine's queue is simply unwritable by them. That is a larger change than anything else
here and is not proposed; it is recorded as the thing to do if sessions ever run code that is
not trusted at all.

### Why not SQLite

The obvious alternative puts the registry and the mailbox in SQLite, on the argument that
deliver-once needs a transaction and is not cleanly achievable with files. That argument is
wrong. The maildir
pattern has done exactly-once delivery with `rename(2)` for three decades, with no database
and no package, and it removes the only hard reason this design had for one.

What SQLite would still buy is querying across sessions — "every waiting member of team X, by
priority". At the scale this runs at, folding a directory costs less than starting the
process that would query the database. So SQLite stays in the design only as an **index that
may be deleted**: optional, rebuildable from the files, for whoever runs this at hundreds of
sessions rather than tens. Never a source of truth.

### What was measured, and what it still means

- The persistent disk is **ext4**, not a shared filesystem. That is what makes `rename(2)`
  atomicity and POSIX locking real here. A design resting on either is unsafe over some
  network filesystems, which is worth stating for anyone deploying the core elsewhere.
- node v24.21.0 has `node:sqlite` built in, and WAL with `BEGIN IMMEDIATE` was opened and
  committed on that disk to confirm locking works there. That now matters only if the
  optional index is switched on.
- SQLite was never a node dependency in any case: public domain, in every distribution, in
  Python's standard library, with Rust and Go bindings and a CLI. Choosing it would not have
  bound the engine to a runtime. Choosing nothing binds it less still.

The result is runtime-agnostic: bash, node, or a later rewrite all read the same files. That
leaves the question of what the engine is written in open, rather than letting the storage
choice decide it quietly.

## Threat model

The dashboard has no login and should not get one. It binds to loopback and is reached
through the VM's port forward, so the caller is already on the machine. A password would add
a secret to manage without addressing the actual attacker, and a cookie would make things
worse: the browser attaches it to a forged request for free.

**What was found while writing this.** The loopback binding did not keep the browser out.
`readBody` parsed any body as JSON regardless of `Content-Type`, and a `text/plain` form POST
is a CORS simple request, so any page open in the user's browser could send one cross-origin
without a preflight. `POST /api/sessions` starts an agent with the machine's git and gh
credentials, and `auto` in the same body turns off its approval prompts. Lima forwards the
port whenever the VM runs, so the window was not limited to a tunnel the user opened. Fixed
in #15 with a Host, Origin and Content-Type check and a regression test; not part of this
plan, but it sets the baseline the rest of this section assumes.

**What this plan adds to the model.**

1. **Lateral movement between agents.** A mailbox lets session A address session B. An agent
   injected through repository content — a pull request body, an issue, a dependency's README
   — could then drive other agents. The delivery-time policy of part 5 is the mitigation, and
   this is its real justification: `star` plus refuse is the correct default, and the rule
   has to live in the engine because an agent that can be argued into addressing a peer can
   be argued out of a rule written in its prompt.
2. **One credential for everything.** Every session shares the guest's gh token today. With
   teams spanning vendors, the blast radius of one injected agent is everything that token
   reaches. Whether credentials should be scoped per team is open.
3. **The MCP server is the same attack surface as the dashboard API.** Over stdio it is
   bounded by process ancestry, which is fine. It must not get an HTTP binding without the
   same three checks.
4. **ACP bridges run commands on the agent's behalf.** The permission model is the agent's
   own; the engine must not route around it to make something convenient.

## What is still open

1. **Whether `tmux attach` survives.** *(Decided 2026-12-11, D3: the loss is accepted.)*
   A protocol-driven session is not a pane. Either sessions keep a PTY alongside the
   protocol channel, or terminal mode becomes a per-session choice. Losing the attach route
   is a real cost, not a detail.
2. **What the bridges expose.** *(Superseded 2026-12-11, D2: the bridges are not used; the
   same question now applies to each vendor's own structured interface.)* Whether the
   Claude and Codex ACP bridges carry permission mode, model switching and interrupts, or
   only prompt and stream, is unverified.
3. **Mailbox semantics.** `rename(2)` settles deliver-once; retention, ordering across
   senders, and the behaviour when the recipient is deleted or never becomes idle are open.
4. **Cost of team traffic.** Agents addressing each other multiplies token use. Unmeasured,
   and it should be measured as a series rather than estimated.
5. **Resume across a restart** differs per vendor; ACP does not guarantee it.
6. **Grok Build requires an xAI account.** None exists here today.
7. **Credential scope.** Whether a team should get its own token instead of sharing the
   guest's, from item 2 of the threat model above.
8. **What the engine is written in.** *(Changed 2026-12-11, D2: read "what the ACP bridges
   expose" below as "what each vendor's own structured interface exposes".)* The storage is
   runtime-agnostic, so this is a free choice rather than a consequence — but C8 made it
   binary rather than open: either node becomes a declared requirement of the core, or a
   single static binary serves the existing UI. "The dashboard stays node as an optional
   extra" is no longer available. Nothing in the first step depends on the answer; the
   forcing point is parts 2 and 3, the first code that has to be written in something. Three
   things known only by then change it: what the ACP bridges expose, whether the engine must
   handle PTYs itself, and how much the engine turns out to do.

## First step

Two pieces, both independent of every choice above, both testable with the existing suite.

### 1. State from hooks

Install the Claude Code hooks, append one JSON line per event per session, and have the
dashboard read that instead of the pane (`paneState`, now `paneWorking`) for the vendors that have hooks.

**Where the hook configuration lives matters, and the obvious places are wrong.**
The core cannot rely on user-level settings surviving: an overlay's post-provision hook may
merge the host's `~/.claude/settings.json` over the guest's, and the one observed does so
shallowly (O18). The day a `hooks` key appears on the host it then replaces the guest's
wholesale and every session silently loses its event source. The per-worktree
`.claude/settings.local.json` is wrong too: Claude Code reads the local file at the main
checkout's root, which every worktree of the repository shares, and reads the worktree's own
only for compatibility. The hooks therefore go on the launch command: `wt-new` and
`wt-resume` write `~/.wt-meta/<sid>.hooks.json` and start Claude with `--settings`. That is
per launch, carries the session id, and a nested `claude` loads none of it. The early return
in `_wt_seed_perms` stays: an ordinary session gets the hooks and no permission or trust
changes.

**Done means:** the dashboard's state for a Claude session comes from the event log, with no
reading of the pane to determine it (the recap line and the card's pane view still read it
until #13); the spinner expression runs only for sessions without events; a test drives a
session through a permission prompt and a finished turn and asserts the board follows. The
padding regex for `wt-repos` output goes with step 2.

**Migration.** The hooks are on the launch command, so sessions already running do not have
them and keep the screen until they are next resumed — which is exactly the fallback the
step keeps. The handles in `~/.wt-meta` carry over untouched: they already hold agent, model
and priority, and gain `team` (none) and an address only when a session is next started
under the engine. Nothing has to be rewritten or backfilled, and a session that is never
resumed keeps working.

### 2. A machine contract on the read and write commands

`--json` on `wt-ls` and `wt-repos`, and a structured result line from `wt-new`, `wt-rm` and
`wt-restore`.

**Done means:** every one of those has its JSON output asserted in `tests/t/`; `server.js`
parses no padded text (the regular expression that strips the padding from `wt-repos`
output is gone); the human-readable
output is unchanged when stdout is a TTY, which `wt-ls` already does and the others will have
to; and a documented exit code per command rather than an English sentence on stderr alone.

Neither piece requires a decision on the open questions, and neither commits to ACP, MCP or
teams.

## What this is not

Not a replacement for tmux as the process supervisor. Not A2A: that becomes interesting only
when a second host joins, at which point the envelope of part 4 is already the right shape.
Not a cloud service — everything stays in the guest, reached over the existing tunnel.

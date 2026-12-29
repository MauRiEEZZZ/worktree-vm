# A session's state, from the agent's own events

For a Claude session the dashboard does not guess from the screen: Claude Code
reports what it does through hooks, and every report is a line in a log.

## Where it lives

| File | What |
|---|---|
| `~/.wt-meta/<sid>.hooks.json` | the hooks, passed to Claude with `--settings` |
| `~/.wt-meta/<sid>.events.jsonl` | the log, one JSON object per line |

`<sid>` is the wt session id, `<repo>--<name>`.

`wt-new` and `wt-resume` write the hooks file, append a `launch` line (creating
the log when it is missing) and start Claude with `--settings`. Nothing goes into
the worktree: a `claude` you start there by hand, or one an agent runs, loads no
state hooks and cannot write to the log. A Codex session gets neither file.
`wt-rm` removes both. The hook (`lib/wt/state-hook`) appends only to a log that
exists, prints nothing and always exits 0.

Sessions that were already running when this arrived have no hooks until they are
next resumed. The dashboard needs a restart to start reading logs.

## What a line contains

```json
{"v":1,"event":"launch","launch":"<id>","claude_version":"2.1.358","ts":1798537000000}
{"v":1,"ts":1798537001000,"sid":"demo--feat-a","launch":"<id>","event":"PermissionRequest","session_id":"…","transcript_path":"…","cwd":"…","permission_mode":"default","tool_name":"Bash"}
```

`ts` is in milliseconds. Besides `v`, `ts`, `sid`, `launch` and `event` (the hook
event's name), only these fields are recorded, when present and a string:
`session_id`, `transcript_path`, `cwd`, `permission_mode`, `agent_id`,
`agent_type`, `source`, `reason`, `notification_type`, `tool_name`,
`tool_use_id`, `error` (the error type, on `StopFailure` only),
`mcp_server_name`, `elicitation_id`, `action`. Prompts, tool inputs and results,
and messages are never recorded. A line stays under 4096 bytes and is written
with one `write`.

A reader ignores a last line without a newline, and skips a line that is not
valid JSON. A cursor into the log is the `launch` id of its **first** line plus a
byte offset: another id there, or a file shorter than the offset, means the log
was replaced. The log is not trimmed while the session exists. Claude writes its
transcript asynchronously, so the transcript can lag behind an event.

## From events to state

Only the lines after the last `launch` line that carry its `launch` id count, so
a late hook of a previous process is ignored. "Main" is a line without
`agent_id`. A line whose `session_id` is not the current one is ignored, unless
it is a `SessionStart`; before the first `SessionStart` the first main line names
the current session.

| Event | Condition | State after |
|---|---|---|
| `launch` line | | `starting` |
| `SessionStart` | main, `source` `startup`, `resume`, `clear`, `fork` | `finished` (no turn yet); takes `session_id` and `transcript_path` |
| `SessionStart` | main, `source` `compact` | unchanged (compaction happens mid-turn too); takes `session_id` and `transcript_path` |
| `UserPromptSubmit` | main | `working`; nothing pending |
| `PermissionRequest` | any agent | `waiting: permission`, or `waiting: question` for `AskUserQuestion` and `ExitPlanMode`; one more pending for this agent and tool |
| `PostToolUse`, `PostToolUseFailure`, `PermissionDenied` | same agent and tool as a pending prompt | one less pending; `working` when none is left |
| `PreToolUse` | `AskUserQuestion` | `waiting: question` |
| `Elicitation` | | `waiting: question` |
| `PostToolUse` of `AskUserQuestion` or `ExitPlanMode`, `ElicitationResult` | | `working`, or still waiting while another prompt is pending |
| `Stop` | main | `finished`; nothing pending |
| `StopFailure` | main | `failed`; nothing pending |
| `Interrupt` | main | `interrupted`, with `reason` as `stateReason` (`permission_denied` shows as *denied*, the others as *stopped*); nothing pending |
| `SubagentStop`, or `Stop`/`SessionEnd` with `agent_id` | | the turn is unchanged; that agent's prompts are gone |
| `SessionEnd` | main, `reason` `clear` or `resume` | unchanged; the next `SessionStart` continues |
| `SessionEnd` | main, any other reason | `ended` |
| `Notification` | | unchanged |

`working` and `starting` count as working; `waitingMs` counts from the event that
left them. The states that need a person are `waiting: permission`,
`waiting: question` and `failed`, as does a hand-off; an idle prompt after a
finished turn does not. The board does not group on this yet: only hand-offs have
their own section. Parking and hand-off keep their precedence.

## Which source a session uses

`/api/sessions` gives `state`, `stateReason`, `stateSource` and `lastEventTs`.

- No tmux session: `stopped`, whatever the log says.
- `stateSource: "events"`: the log has a `launch` line with at least one event
  after it, or that line is younger than 60 seconds (`starting`).
- `stateSource: "screen"` (state `working` or `waiting`, read from the pane) in
  every other case: no log, an unreadable or garbage one, no event 60 seconds
  after a launch (the hooks did not load), a Claude Code older than 2.1.335 (it
  has no `Interrupt`), or another agent.

The card's recap line and pane view still come from the screen.

## Reading a state by hand

```sh
log=~/.wt-meta/<repo>--<name>.events.jsonl
launch=$(grep '"event":"launch"' "$log" | tail -1 | sed 's/.*"launch":"\([^"]*\)".*/\1/')
grep "\"launch\":\"$launch\"" "$log" | tail -5
```

Read the last lines against the table above.

## Limits

- No event marks the moment a person approves a permission: the card says
  `waiting: permission` until the tool has finished. It shows the age of the last
  event.
- `PermissionRequest` carries no `tool_use_id`, so two parallel calls of one tool
  can clear a prompt early.
- A turn that goes on after `Stop` without a new prompt (another `Stop` hook
  blocks the stop) reads as `finished` until the next event that changes state.
- A permission approved for a background agent after the main `Stop` leaves the
  card on `working` until the main session's next event. Observed: a finished
  background agent starts a new main turn, which ends in `Stop`.
- A background subagent outlives the main turn, and the main session's `Stop`,
  `Interrupt` and `UserPromptSubmit` clear **every** pending prompt. A
  background agent's prompt can so disappear from the card (`finished` or
  `working`) while it still waits for a person, for example when another
  background agent finishes and starts a new main turn.
- A question is tracked by its `PermissionRequest`, which follows
  `AskUserQuestion`'s `PreToolUse` at once (observed in the default and auto
  permission modes). An event of another agent landing between the two can hide
  or keep the question.
- No hook matches `ExitPlanMode` before it runs: a settings hook that names it
  makes `/plan` enter plan mode instead of opening its sidebar (per the hooks
  reference). A plan approval is seen through its `PermissionRequest` alone.
- A launch waits at most 30 seconds for another launch of the same session. An
  `agent-launch` overlay hook slower than that can leave the log on the launch
  that did not start: the card then reads the screen until the next resume.
- If `claude --version` fails at a launch, the hooks still write but the card
  reads the screen.
- A sandboxed command's network prompt sends only a `Notification`: the card
  stays `working`.
- A prompt that never reaches Claude (blocked by another hook, or Esc while
  prompt hooks run) has already been logged: `working` until the next event.
- `/fork` and moving a conversation to the background start a copy that may carry
  the same settings; its `SessionStart` then takes over the log.
- If writing stops after events exist, the dashboard cannot know; the age of the
  last event is the only sign.

## Observed on Claude Code 2.1.358

A real session in a throwaway repository, started detached in tmux with
`--settings <hooks file>` and a task, in the default permission mode. Recorded
on 2026-12-29 with a hooks file of its own, not through `wt-new`.

The same version was then run through `wt-new` and `wt-resume`, watched through
`/api/sessions`: a permission prompt, a question, Esc, No, a finished turn and a
background subagent's prompt each showed the state in the table above, with
`stateSource: "events"`. After a killed session was resumed, the old process's
`SessionEnd` arrived *after* the new `SessionStart`; its launch id kept it out.

The plan-approval row was recorded separately, through `wt-new` with the hook
matcher naming `AskUserQuestion` only: plan mode entered with `/plan`, one plan
approved and one dismissed.

| Step | Events, in order |
|---|---|
| Detached launch with `--settings` and a task | starts, the task arrives: `SessionStart` (`startup`), `UserPromptSubmit` |
| The same with `--continue` | starts, the task arrives: `SessionStart` (`resume`), `UserPromptSubmit`, `Stop` |
| Before the folder-trust dialog is accepted | no event |
| Permission allowed | `PermissionRequest`, (6 s later `Notification` `permission_prompt`), `PostToolUse`, `Stop` |
| Permission denied with **No** | `Interrupt` (`source: user`, `reason: permission_denied`) |
| Permission dismissed with **Esc** | the same `Interrupt` |
| `AskUserQuestion`, answered | `PreToolUse`, **`PermissionRequest`**, `PostToolUse`, `Stop` |
| `AskUserQuestion`, dismissed with Esc | `PreToolUse`, `PermissionRequest`, `Interrupt` (`permission_denied`) |
| Plan approval (`ExitPlanMode`), no `PreToolUse` hook for it | `PermissionRequest` (`tool_name: ExitPlanMode`); approved: `PostToolUse`; dismissed with Esc: `Interrupt` (`permission_denied`) |
| Esc in the middle of a turn | `Interrupt` (`source: user`, `reason: stop`) |
| A finished turn | `Stop`, then often a `SubagentStop` with an empty `agent_type` (an internal agent) |
| `/compact` | `SubagentStop` (internal), `SessionStart` (`compact`); no prompt, no `Stop` |
| `/clear` | `SessionEnd` (`clear`), `SessionStart` (`clear`) with a new `session_id` |
| `/exit` | `SessionEnd` (`prompt_input_exit`) |
| A background subagent that needs permission | `PostToolUse` of `Agent`, main `Stop`, then `PermissionRequest` with `agent_id`; after approval `PostToolUse` and `SubagentStop` with `agent_id`, then `UserPromptSubmit` and `Stop` of the main session |

# Session state from Claude Code's hooks

## Observed on Claude Code 2.1.358

A real session in a throwaway repository, started detached in tmux with
`--settings <hooks file>` and a task, in the default permission mode. Recorded
on 2026-12-29 with a hooks file of its own, not through `wt-new`.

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
| `ExitPlanMode`, rejected | `PreToolUse`, `PermissionRequest`, `Interrupt` (`permission_denied`) |
| Esc in the middle of a turn | `Interrupt` (`source: user`, `reason: stop`) |
| A finished turn | `Stop`, then often a `SubagentStop` with an empty `agent_type` (an internal agent) |
| `/compact` | `SubagentStop` (internal), `SessionStart` (`compact`); no prompt, no `Stop` |
| `/clear` | `SessionEnd` (`clear`), `SessionStart` (`clear`) with a new `session_id` |
| `/exit` | `SessionEnd` (`prompt_input_exit`) |
| A background subagent that needs permission | `PostToolUse` of `Agent`, main `Stop`, then `PermissionRequest` with `agent_id`; after approval `PostToolUse` and `SubagentStop` with `agent_id`, then `UserPromptSubmit` and `Stop` of the main session |

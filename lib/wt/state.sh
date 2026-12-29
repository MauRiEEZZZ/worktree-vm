# state.sh — the files behind a session's state (docs/session-state.md):
#   $WT_META/<sid>.hooks.json    hooks Claude is started with (--settings)
#   $WT_META/<sid>.events.jsonl  what those hooks report, one line per event

# Write the hooks file for one launch and append its `launch` line (creating the
# log). Prints the hooks file's path. State is never a reason for a launch to
# fail: on any error it warns and prints nothing, and the session starts without
# --settings (a path to a missing file could keep Claude from starting).
_wt_state_prepare() {  # $1=sid
  local version
  version="$(timeout 5 claude --version 2>/dev/null | head -n1)"
  mkdir -p "$WT_META" 2>/dev/null
  WT_S_SID="$1" WT_S_META="$WT_META" WT_S_HOOK="$WT_ROOT_DIR/lib/wt/state-hook" WT_S_VERSION="${version%% *}" \
  node -e '
    const fs = require("fs"), path = require("path"), e = process.env;
    const launch = Date.now().toString(36) + "-" + require("crypto").randomBytes(4).toString("hex");
    const file = path.join(e.WT_S_META, e.WT_S_SID + ".hooks.json");
    const events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PermissionDenied",
      "PostToolUse", "PostToolUseFailure", "Notification", "Elicitation", "ElicitationResult", "Stop",
      "StopFailure", "Interrupt", "SubagentStop", "SessionEnd"];
    const hooks = {};
    for (const event of events) {
      // exec form: no shell, so no quoting; never async, which would lose the order
      const hook = { type: "command", command: e.WT_S_HOOK, args: [e.WT_S_SID, launch] };
      // SessionEnd hooks share a 1.5 s budget that a per-hook timeout would raise
      if (event !== "SessionEnd") hook.timeout = 5;
      hooks[event] = [{ ...(event === "PreToolUse" ? { matcher: "AskUserQuestion" } : {}), hooks: [hook] }];
    }
    fs.writeFileSync(file + ".tmp", JSON.stringify({ hooks }, null, 2) + "\n");
    fs.renameSync(file + ".tmp", file);
    const log = path.join(e.WT_S_META, e.WT_S_SID + ".events.jsonl");
    // a write cut short leaves a line without its newline: do not glue onto it
    let cut = false;
    try {
      const fd = fs.openSync(log, "r"), size = fs.fstatSync(fd).size, last = Buffer.alloc(1);
      if (size) { fs.readSync(fd, last, 0, 1, size - 1); cut = last[0] !== 10; }
      fs.closeSync(fd);
    } catch {}
    fs.appendFileSync(log, (cut ? "\n" : "") +
      JSON.stringify({ v: 1, event: "launch", launch, claude_version: e.WT_S_VERSION, ts: Date.now() }) + "\n");
    console.log(file);
  ' 2>/dev/null && return 0
  # An older log would keep speaking for the new process: without it the
  # dashboard reads the screen.
  rm -f "$WT_META/$1.events.jsonl" 2>/dev/null
  echo "warning: no state hooks for $1 (could not write under $WT_META); the dashboard reads its screen" >&2
}

# A removed session's log and hooks file go with it; the hook never recreates the
# log, and a reused session id starts on a new one.
_wt_state_rm() {  # $1=sid
  rm -f "$WT_META/$1.events.jsonl" "$WT_META/$1.hooks.json" "$WT_META/$1.hooks.json.tmp" "$WT_META/$1.launchlock" 2>/dev/null
}

# The lock file a launch holds (as fd 9) from "is it running?" to new-session: a
# second launch would log a launch of its own that no process carries. Prints
# /dev/null when there is no lock to be had: it never stops a launch.
_wt_launch_lockfile() {  # $1=sid
  local lock="$WT_META/$1.launchlock"
  mkdir -p "$WT_META" 2>/dev/null
  ( : >>"$lock" ) 2>/dev/null || lock=/dev/null
  echo "$lock"
}
_wt_launch_wait() {  # $1=sid $2=lock file, open as fd 9
  command -v flock >/dev/null 2>&1 || return 0   # no flock (util-linux): launch unlocked
  [ "$2" = /dev/null ] || flock -w 30 9 || echo "warning: $1: another launch holds the lock; going on" >&2
}

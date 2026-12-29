#!/usr/bin/env bash
# A Claude session is started with the state hooks on its command line
# (--settings), not from its worktree, and every launch writes its own `launch`
# line. Real git and tmux (private socket), claude stubbed.
. "$(dirname "$0")/../lib.sh"
t_sandbox_home
t_use_stubs gh claude
export STUB_LOG="$T_TMP/stub.log"
printf '#!/usr/bin/env bash\n[ -n "${STUB_LOG:-}" ] && printf "codex %%s\\n" "$*" >> "$STUB_LOG"\nexit 0\n' > "$T_STUBS/codex"
chmod +x "$T_STUBS/codex"

git init -q --bare "$T_TMP/up.git"
git clone -q "$T_TMP/up.git" "$T_TMP/seed" 2>/dev/null
( cd "$T_TMP/seed" && git config user.email t@t && git config user.name t \
  && echo hi > README.md && git add README.md && git commit -qm init && git push -q origin HEAD:main )
mkdir -p "$T_HOME/repos" "$T_HOME/.config/wt"
git clone -q "$T_TMP/up.git" "$T_HOME/repos/demo" 2>/dev/null
printf 'repos:\n  demo: example-org/demo-repo\n' > "$T_HOME/.config/wt/config.yaml"
printf '{\n  "projects": {}\n}\n' > "$T_HOME/.claude.json"
cp "$T_HOME/.claude.json" "$T_TMP/claude.json.before"

run_wt() { bash -c ". '$T_REPO/lib/wt/wt.sh'; $1"; }
last_launch() { for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$STUB_LOG" ] && break; sleep 0.2; done; tail -1 "$STUB_LOG" 2>/dev/null; }
gone() { ttmux kill-session -t "=$1" 2>/dev/null; : > "$STUB_LOG"; }
field() { node -e 'const l=require("fs").readFileSync(process.argv[1],"utf8").trim().split("\n").map(JSON.parse); console.log(l[Number(process.argv[2])][process.argv[3]])' "$@"; }
META="$T_HOME/.wt-meta"

# ---- an ordinary session ---------------------------------------------------------
run_wt "wt-new demo plain 'first task'" >/dev/null 2>&1
LAUNCH="$(last_launch)"
assert_contains "$LAUNCH" "--settings $META/demo--plain.hooks.json" "the launch carries the hooks file"
assert_contains "$LAUNCH" "first task" "and still the opening task"
assert_no_path "$T_HOME/wt/demo/plain/.claude/settings.local.json" "no settings file in an ordinary worktree"
assert_eq "$(cmp "$T_HOME/.claude.json" "$T_TMP/claude.json.before" && echo same)" same "folder trust is untouched"
assert_eq "$(field "$META/demo--plain.events.jsonl" 0 event)" launch "the log starts with a launch line"
assert_eq "$(field "$META/demo--plain.events.jsonl" 0 claude_version)" 2.1.358 "with Claude's version"

# the generated file, whole
SHAPE="$(node -e 'const h=require(process.argv[1]).hooks; for (const [e, l] of Object.entries(h)) { const x=l[0].hooks[0]; console.log([e, l[0].matcher||"-", x.timeout||"-", x.async?"async":"sync", l.length, l[0].hooks.length].join(" ")) }' "$META/demo--plain.hooks.json" | sort)"
assert_eq "$SHAPE" "$(sort <<'SHAPE'
SessionStart - 5 sync 1 1
UserPromptSubmit - 5 sync 1 1
PreToolUse AskUserQuestion 5 sync 1 1
PermissionRequest - 5 sync 1 1
PermissionDenied - 5 sync 1 1
PostToolUse - 5 sync 1 1
PostToolUseFailure - 5 sync 1 1
Notification - 5 sync 1 1
Elicitation - 5 sync 1 1
ElicitationResult - 5 sync 1 1
Stop - 5 sync 1 1
StopFailure - 5 sync 1 1
Interrupt - 5 sync 1 1
SubagentStop - 5 sync 1 1
SessionEnd - - sync 1 1
SHAPE
)" "the 15 events, one matcher, synchronous, and no timeout that would raise SessionEnd's budget"

# the command in the generated file, run as Claude would run it
node -e 'const h=require(process.argv[1]).hooks.Stop[0].hooks[0]; require("child_process").spawnSync(h.command,h.args,{input:JSON.stringify({hook_event_name:"Stop",session_id:"s1"})})' "$META/demo--plain.hooks.json"
assert_eq "$(field "$META/demo--plain.events.jsonl" 1 event)" Stop "the hooks file's command writes to this session's log"
assert_eq "$(field "$META/demo--plain.events.jsonl" 1 launch)" "$(field "$META/demo--plain.events.jsonl" 0 launch)" "under this launch's id"
gone demo--plain

# ---- every launch is its own ------------------------------------------------------
FIRST="$(field "$META/demo--plain.events.jsonl" 0 launch)"
run_wt "wt-resume demo plain" >/dev/null 2>&1
assert_contains "$(last_launch)" "--continue" "resumed"
assert_contains "$(last_launch)" "--settings" "with the hooks"
assert_eq "$(field "$META/demo--plain.events.jsonl" 2 event)" launch "a resume appends a launch line"
assert_eq "$([ "$(field "$META/demo--plain.events.jsonl" 2 launch)" != "$FIRST" ] && echo new)" new "with another id"
gone demo--plain

# ---- an --auto session keeps its permissions file ----------------------------------
run_wt "wt-new demo auto --auto" >/dev/null 2>&1; last_launch >/dev/null
assert_eq "$(cat "$T_HOME/wt/demo/auto/.claude/settings.local.json")" \
  '{"permissions":{"allow":["Bash","Read","Edit","Write","Glob","Grep","WebFetch"],"ask":["Bash(wt-push:*)","Bash(wt-pr-draft:*)"],"additionalDirectories":[]}}' \
  "the permissions file is the one it was"
gone demo--auto

# ---- nothing is written without a launch; the first resume creates it -------------
WT_NO_LAUNCH=1 run_wt "wt-new demo later" >/dev/null 2>&1
assert_no_path "$META/demo--later.events.jsonl" "no log under WT_NO_LAUNCH"
assert_no_path "$META/demo--later.hooks.json" "no hooks file either"
run_wt "wt-resume demo later" >/dev/null 2>&1
assert_contains "$(last_launch)" "--settings" "the first resume installs the hooks"
assert_file "$META/demo--later.events.jsonl" "and creates the log"
gone demo--later

# ---- Codex is left alone -----------------------------------------------------------
run_wt "wt-new demo cdx --agent codex" >/dev/null 2>&1
assert_not_contains "$(last_launch)" "--settings" "no --settings for Codex"
assert_no_path "$META/demo--cdx.events.jsonl" "no log"
assert_no_path "$META/demo--cdx.hooks.json" "no hooks file"
gone demo--cdx

# ---- state never stops a launch ----------------------------------------------------
mkdir -p "$META/demo--stuck.events.jsonl"
OUT="$(run_wt "wt-new demo stuck" 2>&1)"
assert_contains "$(last_launch)" "claude --name wt/demo/stuck" "the session still starts"
assert_not_contains "$(last_launch)" "--settings" "without hooks"
assert_contains "$OUT" "warning: no state hooks" "and says so"
gone demo--stuck

# a line cut short must not swallow the next launch
printf '{"v":1,"event":"Sto' >> "$META/demo--plain.events.jsonl"
run_wt "wt-resume demo plain" >/dev/null 2>&1
last_launch >/dev/null
assert_contains "$(tail -n1 "$META/demo--plain.events.jsonl")" '{"v":1,"event":"launch"' "the launch line starts on its own line"
gone demo--plain

# two launches at once log one: the second finds the session running. The stub
# says when the first holds the lock (it is asked its version inside it).
printf '#!/usr/bin/env bash\nif [ "${1:-}" = --version ]; then : > "%s/asked"; sleep 1; echo "2.1.358 (Claude Code)"; exit 0; fi\nsleep 20\n' "$T_TMP" > "$T_STUBS/claude"
asked() { for _ in $(seq 100); do [ -e "$T_TMP/asked" ] && return; sleep 0.1; done; }
launches() { grep -c '"event":"launch"' "$META/$1.events.jsonl"; }
BEFORE="$(launches demo--plain)"; rm -f "$T_TMP/asked"
run_wt "wt-resume demo plain" >/dev/null 2>&1 &
asked
OUT="$(run_wt "wt-resume demo plain" 2>&1)"
wait
assert_eq "$(launches demo--plain)" "$((BEFORE + 1))" "one launch line for two resumes"
assert_contains "$OUT" "already running" "the second attaches"
gone demo--plain
rm -f "$T_TMP/asked"
run_wt "wt-new demo twice" >/dev/null 2>&1 &
asked
OUT="$(run_wt "wt-resume demo twice" 2>&1)"
wait
assert_eq "$(launches demo--twice)" 1 "a resume during wt-new logs no second launch"
assert_contains "$OUT" "already running" "and finds the session"
gone demo--twice
t_use_stubs claude

# a lock that cannot be opened stops no launch
rm -f "$META/demo--plain.launchlock"; mkdir "$META/demo--plain.launchlock"
run_wt "wt-resume demo plain" >/dev/null 2>&1
assert_contains "$(last_launch)" "--continue" "resumed without the lock"
gone demo--plain
rmdir "$META/demo--plain.launchlock"

# without flock there is no lock to wait for, and nothing to warn about
LOCKLESS="$(run_wt 'command() { [ "${2:-}" = flock ] && return 1; builtin command "$@"; }; flock() { return 127; }; _wt_launch_wait demo--plain "$WT_META/x.lock" 2>&1; echo "rc=$?"')"
assert_eq "$LOCKLESS" "rc=0" "a missing flock is skipped silently"

# a resume that cannot install the hooks must not leave the previous launch's log
mkdir -p "$META/demo--plain.hooks.json.tmp"
run_wt "wt-resume demo plain" >/dev/null 2>&1
assert_not_contains "$(last_launch)" "--settings" "resumed without hooks"
assert_no_path "$META/demo--plain.events.jsonl" "and without the old log"
gone demo--plain
t_end

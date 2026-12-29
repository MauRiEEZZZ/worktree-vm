#!/usr/bin/env bash
# wt-rm takes the session's event log and hooks file with it, in both branches,
# and a late hook does not bring them back.
. "$(dirname "$0")/../lib.sh"
t_sandbox_home
t_use_stubs gh claude
export STUB_LOG="$T_TMP/stub.log"

git init -q --bare "$T_TMP/up.git"
git clone -q "$T_TMP/up.git" "$T_TMP/seed" 2>/dev/null
( cd "$T_TMP/seed" && git config user.email t@t && git config user.name t \
  && echo hi > README.md && git add README.md && git commit -qm init && git push -q origin HEAD:main )
mkdir -p "$T_HOME/repos" "$T_HOME/.config/wt"
git clone -q "$T_TMP/up.git" "$T_HOME/repos/demo" 2>/dev/null
printf 'repos:\n  demo: example-org/demo-repo\n' > "$T_HOME/.config/wt/config.yaml"

run_wt() { bash -c ". '$T_REPO/lib/wt/wt.sh'; $1"; }
META="$T_HOME/.wt-meta"
late_hook() { printf '{"hook_event_name":"Stop","session_id":"s1"}' | "$T_REPO/lib/wt/state-hook" "$1" L1; }
new_session() { run_wt "wt-new demo $1" >/dev/null 2>&1; sleep 0.3; ttmux kill-session -t "=demo--$1" 2>/dev/null; }

for case in "safe:" "force:-f"; do
  name="${case%%:*}"; flag="${case#*:}"
  new_session "$name"
  assert_file "$META/demo--$name.events.jsonl" "$name: the launch made a log"
  run_wt "wt-rm demo $name $flag" >/dev/null 2>&1
  assert_no_path "$META/demo--$name.events.jsonl" "$name: wt-rm removes the log"
  assert_no_path "$META/demo--$name.hooks.json" "$name: and the hooks file"
  late_hook "demo--$name"
  assert_eq "$?" 0 "$name: a late hook exits 0"
  assert_no_path "$META/demo--$name.events.jsonl" "$name: and creates nothing"
done

# a refused safe wt-rm keeps the session, so it keeps its log
new_session dirty
echo change > "$T_HOME/wt/demo/dirty/uncommitted"
run_wt "wt-rm demo dirty" >/dev/null 2>&1
assert_file "$META/demo--dirty.events.jsonl" "a refused wt-rm keeps the log"
assert_file "$META/demo--dirty.hooks.json" "and the hooks file"

# a reused session id starts on a new log
new_session safe
assert_eq "$(wc -l < "$META/demo--safe.events.jsonl" | tr -d ' ')" 1 "a reused name starts with one line"
assert_contains "$(head -1 "$META/demo--safe.events.jsonl")" '"event":"launch"' "its own launch"
t_end

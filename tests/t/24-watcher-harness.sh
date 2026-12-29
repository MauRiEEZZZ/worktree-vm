#!/usr/bin/env bash
# The watcher tests in tests/t need to start dashboard/server.js, drive exactly one poll
# and read what it decided, without a fixed port to collide on (tests/js once failed in
# CI with EADDRINUSE) and without creating anything real. This proves the harness in
# tests/lib.sh does that, so the tests built on it can be trusted.
. "$(dirname "$0")/../lib.sh"
t_sandbox_home
t_dash_home "demo example-org/demo-repo"
t_gh_search '[{"number":42,"url":"https://github.test/pr/42","title":"t","repository":{"nameWithOwner":"example-org/demo-repo"}}]'
t_gh_pr 42 feat/x aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

# two servers at once get two different ports
t_dash_start; P1="$T_DASH_PORT"; PID1="$T_DASH_PID"
t_dash_start; P2="$T_DASH_PORT"; PID2="$T_DASH_PID"
if [ -n "$P1" ] && [ -n "$P2" ] && [ "$P1" != "$P2" ]; then t_pass "two servers bind two different free ports"; else t_fail "ports: [$P1] [$P2]"; fi
kill "$PID1" "$PID2" 2>/dev/null; wait "$PID1" "$PID2" 2>/dev/null; T_DASH_PID=""
rm -f "$T_HOME/wt-new.calls" "$T_HOME/.wt-meta/review-seen.json"

PR_REVIEW_OWNER=example-org t_dash_poll
LOG="$(cat "$T_DASH_LOG")"
assert_contains "$LOG" "[pr-review] started demo--review-42" "one poll starts the review session"
assert_contains "$(t_wt_new_calls)" "demo review-42 --agent claude" "and the wt-new call is recorded, not run"
assert_eq "$(ttmux list-sessions 2>/dev/null | wc -l)" "0" "no tmux session was created"
t_end

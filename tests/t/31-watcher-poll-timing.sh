#!/usr/bin/env bash
# Two things a slow GitHub changes. (1) A poll that is still running when the next tick
# comes must not be overlapped: each poll writes back its own copy of the ledger. (2) A deny
# clicked in the dashboard WHILE a poll runs has to stop what that poll has not started yet:
# the rules are read again for every PR, not once at the start.
. "$(dirname "$0")/../lib.sh"
t_sandbox_home
command -v curl >/dev/null 2>&1 || t_skip_all "curl not available"
S=1111111111111111111111111111111111111111
t_dash_home "ra owner-a/y"
t_gh_search '[{"number":1,"url":"https://github.com/owner-a/y/pull/1","title":"t1","repository":{"nameWithOwner":"owner-a/y"}}]'
t_gh_pr 1 feat/a "$S"
echo 2 > "$T_GH_DIR/delay"                 # every `gh search` takes two seconds

# ---- (1) ticks every half second, a poll takes two seconds ----------------------------------
PR_REVIEW_ORIGINS="owner-a=allow" T_POLL_MS=500 t_dash_start
sleep 4.5
t_dash_stop
assert_contains "$(cat "$T_DASH_LOG")" "previous poll still running" "a tick that finds the previous poll running says so and does nothing"
SEARCHES="$(grep -c 'search prs' "$T_GH_CALLS")"
assert_eq "$([ "$SEARCHES" -le 3 ] && echo yes || echo no)" "yes" "polls did not pile up: $SEARCHES searches in 4.5s at a 0.5s tick (a poll takes 2s)"

# ---- (2) a deny while the poll waits for GitHub ---------------------------------------------
rm -rf "$T_HOME/.wt-meta" "$T_HOME/wt-new.calls" "$T_GH_CALLS"
echo 3 > "$T_GH_DIR/delay"
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_start
sleep 1
CODE="$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$T_DASH_PORT/api/review-origins" -H 'Content-Type: application/json' -d '{"origin":"owner-a","state":"deny"}')"
assert_eq "$CODE" "200" "the deny is accepted while the search is still running"
t_dash_wait_poll
t_dash_stop
assert_eq "$(t_wt_new_calls)" "" "the poll that was already running starts nothing for the denied origin"
assert_contains "$(cat "$T_DASH_LOG")" "skip owner-a/y#1 (origin owner-a/y: denied by owner-a=deny)" "and says why"
t_end

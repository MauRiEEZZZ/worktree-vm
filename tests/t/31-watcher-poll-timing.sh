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

# ---- (3)/(4) a deny that lands after the poll's origin check, inside the steps that follow (the check right before the spawn inside createSession has no gh call left to hook) ----
# The hook is a script the gh stub runs at a given moment; it clicks "deny owner-a" the way the
# browser does. The search takes two seconds, which is the time to start it after the server is up.
deny_hook() {   # deny_hook <hook file name>
  cat > "$T_GH_DIR/$1" <<HOOK
#!/usr/bin/env bash
curl -s -o /dev/null -X POST "http://127.0.0.1:$T_DASH_PORT/api/review-origins" -H 'Content-Type: application/json' -d '{"origin":"owner-a","state":"deny"}'
HOOK
}
rm -rf "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions" "$T_HOME/wt-new.calls" "$T_GH_CALLS"; echo 2 > "$T_GH_DIR/delay"
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_start
deny_hook on-poll-view              # fires after the per-PR rules re-read; createSession itself no longer calls gh for the watcher, so the window it had is closed
t_dash_wait_poll
t_dash_stop
assert_eq "$(t_wt_new_calls)" "" "a deny clicked while the session was being prepared: nothing starts"
assert_contains "$(cat "$T_DASH_LOG")" "origin denied while the poll ran — not started" "and the log says so"
assert_not_contains "$(cat "$T_HOME/.wt-meta/review-seen.json" 2>/dev/null)" "owner-a/y#1" "and no ledger entry says the PR was handled: it is still owed once the origin is allowed again"
rm -f "$T_GH_DIR/on-poll-view"

rm -rf "$T_HOME/.wt-meta" "$T_HOME/wt-new.calls" "$T_GH_CALLS"; mkdir -p "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions"
printf '{"repo":"ra","name":"mine","sourceRepo":"owner-a/y","sourceNumber":1,"createdAt":1}\n' > "$T_HOME/.wt-sessions/ra--mine.json"
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_start
deny_hook on-poll-view              # fires between the origin check and the session-exists step
t_dash_wait_poll
t_dash_stop
assert_contains "$(cat "$T_DASH_LOG")" "origin denied while the poll ran — nothing done" "a deny just before the session-exists step does nothing"
assert_not_contains "$(cat "$T_HOME/.wt-meta/review-seen.json" 2>/dev/null)" "owner-a/y#1" "and records nothing, so the round is not lost"

# ---- (5) a leftover review-<n> directory: the step that records it as done checks the deny first ----
rm -rf "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions" "$T_HOME/wt-new.calls" "$T_GH_CALLS"; mkdir -p "$T_HOME/wt/ra/review-1"
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_start
deny_hook on-poll-view
t_dash_wait_poll
t_dash_stop
assert_contains "$(cat "$T_DASH_LOG")" "origin denied while the poll ran — nothing done" "a deny just before an already-existing worktree is recorded does nothing"
assert_not_contains "$(cat "$T_HOME/.wt-meta/review-seen.json" 2>/dev/null)" "owner-a/y#1" "and the ledger does not say the commit was handled"

# ---- (6) the branch is checked out in another worktree: that step checks the deny before the ledger too ----
rm -rf "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions" "$T_HOME/wt" "$T_HOME/wt-new.calls" "$T_GH_CALLS" "$T_HOME/repos/ra"
git init -q -b main "$T_HOME/repos/ra"
( cd "$T_HOME/repos/ra" && git config user.email t@t && git config user.name t && echo x > f && git add f && git commit -qm init && mkdir -p "$T_HOME/wt/ra" && git worktree add -q -b feat/a "$T_HOME/wt/ra/other" )
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_start
deny_hook on-poll-view
t_dash_wait_poll
t_dash_stop
assert_contains "$(cat "$T_DASH_LOG")" "origin denied while the poll ran — nothing done" "a deny just before the branch-checked-out step does nothing"
assert_not_contains "$(cat "$T_HOME/.wt-meta/review-seen.json" 2>/dev/null)" "owner-a/y#1" "and the ledger does not say the commit was handled"

# ---- a failed first start, then a skip, then new commits: the next round is round 2, not round 1 ------------------
rm -rf "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions" "$T_HOME/wt" "$T_HOME/wt-new.calls" "$T_GH_CALLS" "$T_GH_DIR/delay"; mkdir -p "$T_HOME/.wt-meta"
A1=1111111111111111111111111111111111111111; A2=2222222222222222222222222222222222222222
printf '{"owner-a/y#1":{"error":"boom","at":1}}\n' > "$T_HOME/.wt-meta/review-seen.json"
mkdir -p "$T_HOME/.wt-sessions"; printf '{"repo":"ra","name":"mine","sourceRepo":"owner-a/y","sourceNumber":1,"createdAt":1}\n' > "$T_HOME/.wt-sessions/ra--mine.json"
t_gh_pr 1 feat/a "$A1"
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_poll      # skipped: another session has the PR
t_gh_pr 1 feat/a "$A2"
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_poll
assert_contains "$(cat "$T_HOME/.wt-meta/review-seen.json")" '"round": 2' "after a failed first start and a skip, the next round is round 2"
assert_not_contains "$(cat "$T_HOME/.wt-meta/review-seen.json")" '"error"' "and the skipped entry no longer carries the old error"

# ---- skip, then a failed follow-up round: the retry is still round 2 --------------------------------------------
rm -rf "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions" "$T_HOME/wt" "$T_HOME/wt-new.calls" "$T_GH_CALLS"; mkdir -p "$T_HOME/.wt-meta"
printf '{"owner-a/y#1":{"skipped":"session-exists","headSha":"%s","round":1,"at":1}}\n' "$A1" > "$T_HOME/.wt-meta/review-seen.json"
t_gh_pr 1 "-bad" "$A2"                       # the follow-up round fails to start (a branch name wt-new would refuse)
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_poll
t_gh_pr 1 feat/a "$A2"
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_poll
assert_contains "$(cat "$T_DASH_LOG")" "round 2" "after a skip and a failed follow-up the retry is round 2, not round 1"
assert_not_contains "$(t_wt_new_calls)" "ra review-1 " "and is not started as review-1"

# ---- (7) a deny while createSession itself waits (its branch check runs git): the check just before the spawn ----
# The poll asks `git worktree list` once itself and createSession asks it again; the shim lets the first through and
# clicks "deny" during the second, which is the only wait left between the poll's last check and the spawn.
rm -rf "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions" "$T_HOME/wt" "$T_HOME/wt-new.calls" "$T_GH_CALLS" "$T_HOME/repos/ra"
git init -q -b main "$T_HOME/repos/ra"
( cd "$T_HOME/repos/ra" && git config user.email t@t && git config user.name t && echo x > f && git add f && git commit -qm init )
t_gh_pr 1 feat/a "$A1"
REALGIT="$(command -v git)"; mkdir -p "$T_TMP/gitshim"; : > "$T_TMP/gitshim/count"
cat > "$T_TMP/gitshim/git" <<SHIM
#!/usr/bin/env bash
case "\$*" in *"worktree list"*)
  echo x >> "$T_TMP/gitshim/count"
  [ "\$(wc -l < "$T_TMP/gitshim/count")" -eq 2 ] && bash "$T_GH_DIR/on-spawn-wait" ;;
esac
exec "$REALGIT" "\$@"
SHIM
chmod +x "$T_TMP/gitshim/git"
echo 2 > "$T_GH_DIR/delay"          # time to write the hook after the server is up
PATH="$T_TMP/gitshim:$PATH" PR_REVIEW_ORIGINS="owner-a=allow" t_dash_start
deny_hook on-spawn-wait
t_dash_wait_poll
t_dash_stop
assert_eq "$(t_wt_new_calls)" "" "a deny clicked while createSession was waiting: nothing starts"
assert_contains "$(cat "$T_DASH_LOG")" "origin denied while the poll ran — not started" "and the log says so"
assert_not_contains "$(cat "$T_HOME/.wt-meta/review-seen.json" 2>/dev/null)" "owner-a/y#1" "and the ledger does not say the PR was handled"
t_end

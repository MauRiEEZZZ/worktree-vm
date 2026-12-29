#!/usr/bin/env bash
# The watcher followed one owner (PR_REVIEW_OWNER, passed to `gh search --owner`). It now
# searches ALL review requests addressed to the user and filters by origin: entries
# `owner` or `owner/repo`, allow or deny, most specific wins, and an origin that is not on
# the list starts nothing. Every skip is logged with the origin and the rule that decided.
. "$(dirname "$0")/../lib.sh"
t_sandbox_home
S=1111111111111111111111111111111111111111
t_dash_home "ra owner-a/y" "rx owner-a/x" "rb owner-b/z"
t_gh_search '[
 {"number":1,"url":"https://github.com/owner-a/y/pull/1","title":"t1","repository":{"nameWithOwner":"owner-a/y"}},
 {"number":2,"url":"https://github.com/owner-a/x/pull/2","title":"t2","repository":{"nameWithOwner":"owner-a/x"}},
 {"number":3,"url":"https://github.com/owner-b/z/pull/3","title":"t3","repository":{"nameWithOwner":"owner-b/z"}}]'
t_gh_pr 1 feat/a "$S"; t_gh_pr 2 feat/b "$S"; t_gh_pr 3 feat/c "$S"
fresh() { rm -rf "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions" "$T_HOME/wt-new.calls" "$T_GH_CALLS"; }

# ---- a list allowing owner A and denying A/x ---------------------------------------------
fresh
PR_REVIEW_ORIGINS="owner-a=allow,owner-a/x=deny" t_dash_poll
CALLS="$(t_wt_new_calls)"; LOG="$(cat "$T_DASH_LOG")"
assert_contains "$CALLS" "ra review-1 " "owner-a/y: allowed by owner-a, a session starts"
assert_not_contains "$CALLS" "review-2 " "owner-a/x: denied, nothing starts"
assert_not_contains "$CALLS" "review-3 " "owner-b/z: not on the list, nothing starts"
assert_contains "$LOG" "skip owner-a/x#2 (origin owner-a/x: denied by owner-a/x=deny)" "the deny is logged with its rule"
assert_contains "$LOG" "skip owner-b/z#3 (origin owner-b/z: not on the list)" "so is the origin that matched nothing"
assert_not_contains "$(cat "$T_GH_CALLS")" "pr view 2" "a skipped origin costs no further GitHub call (#2)"
assert_not_contains "$(cat "$T_GH_CALLS")" "pr view 3" "(#3)"
assert_not_contains "$(cat "$T_GH_CALLS")" "--owner" "the search is no longer scoped to one owner"

# ---- review_owner alone: as before ----------------------------------------------------------
fresh
PR_REVIEW_OWNER=owner-a t_dash_poll
CALLS="$(t_wt_new_calls)"
assert_contains "$CALLS" "ra review-1 " "review_owner only: its repositories start sessions"
assert_contains "$CALLS" "rx review-2 " "all of them"
assert_not_contains "$CALLS" "review-3 " "and another owner does not"
assert_contains "$(cat "$T_DASH_LOG")" "skip owner-b/z#3 (origin owner-b/z: not on the list)" "and is logged as skipped"

# ---- nothing configured: nothing is asked ---------------------------------------------------
fresh
t_dash_poll
assert_eq "$(cat "$T_GH_CALLS" 2>/dev/null)" "" "no origin allowed anywhere: no GitHub call at all"
assert_eq "$(t_wt_new_calls)" "" "and no session"

# ---- a toggle file is read without a restart's worth of ceremony ------------------------------
fresh
mkdir -p "$T_HOME/.wt-meta"; echo '{"owner-b":"allow"}' > "$T_HOME/.wt-meta/review-origins.json"
PR_REVIEW_ORIGINS="owner-a=allow,owner-a/x=deny" t_dash_poll
assert_contains "$(t_wt_new_calls)" "rb review-3 " "an origin allowed only in the toggle file starts a session"
fresh
mkdir -p "$T_HOME/.wt-meta"; echo '{"owner-a/y":"deny"}' > "$T_HOME/.wt-meta/review-origins.json"
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_poll
assert_not_contains "$(t_wt_new_calls)" "ra review-1 " "and a toggle can deny what the config allows"
assert_contains "$(cat "$T_DASH_LOG")" "denied by owner-a/y=deny" "naming the rule"

# ---- the filter runs after the search: a search cut at its limit is said out loud ------------------
fresh
node -e 'console.log(JSON.stringify(Array.from({length:1000},(_,i)=>({number:i+1,url:"https://github.com/owner-z/r/pull/"+(i+1),title:"t",repository:{nameWithOwner:"owner-z/r"}}))))' > "$T_GH_DIR/search.json"
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_poll
assert_contains "$(cat "$T_DASH_LOG")" "search returned the limit (1000) — results may be incomplete" "a full result set is reported, not mistaken for all of them"
t_gh_search '[
 {"number":1,"url":"https://github.com/owner-a/y/pull/1","title":"t1","repository":{"nameWithOwner":"owner-a/y"}},
 {"number":2,"url":"https://github.com/owner-a/x/pull/2","title":"t2","repository":{"nameWithOwner":"owner-a/x"}},
 {"number":3,"url":"https://github.com/owner-b/z/pull/3","title":"t3","repository":{"nameWithOwner":"owner-b/z"}}]'

# ---- an env entry whose origin cannot be read may have been a deny: the watcher does not run on the rest ----
fresh
PR_REVIEW_ORIGINS="owner-a=allow,owner-a/x/=deny" t_dash_poll
assert_eq "$(t_wt_new_calls)" "" "owner-a/x/=deny cannot be read: nothing starts, not even for owner-a/y"
assert_contains "$(cat "$T_DASH_LOG")" "PR_REVIEW_ORIGINS has an entry that cannot be read" "and the log says which setting"

# ---- a toggle file that cannot be read does not run the watcher on a guess ---------------------
fresh
mkdir -p "$T_HOME/.wt-meta"; echo '{not json' > "$T_HOME/.wt-meta/review-origins.json"
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_poll
assert_eq "$(t_wt_new_calls)" "" "a corrupt toggle file: nothing starts"
assert_contains "$(cat "$T_DASH_LOG")" "cannot be read — not polling" "and the log says why"

# ---- a link in a PR title is not the PR --------------------------------------------------------
# The origin check ran on the PR from the search; the session used to be made for whichever
# GitHub URL came first in its prompt, and the title (written by someone else) comes first.
t_gh_search '[{"number":1,"url":"https://github.com/owner-a/y/pull/1","title":"see https://github.com/owner-d/secret/pull/9 and https://github.com/owner-a/y/pull/7","repository":{"nameWithOwner":"owner-a/y"}}]'
t_gh_pr 1 feat/a "$S"
fresh
PR_REVIEW_ORIGINS="owner-a=allow,owner-d=deny" t_dash_poll
assert_contains "$(t_wt_new_calls)" "ra review-1 " "the session is for the PR that was checked (#1)"
assert_contains "$(t_wt_new_calls)" "--branch feat/a" "on that PR's branch, not the branch of a PR its title links to"
assert_contains "$(cat "$T_HOME/.wt-sessions/ra--review-1.json")" '"sourceNumber": 1' "and its metadata says #1"
assert_contains "$(cat "$T_HOME/.wt-sessions/ra--review-1.json")" '"sourceRepo": "owner-a/y"' "of owner-a/y, not of the denied owner-d"

# ---- a `ref` in a POST /api/sessions body is not a way to name the PR ---------------------------
# The watcher tells createSession which PR it checked; that is an argument of the caller. The
# route passes the request body, so a `ref` there must change nothing.
command -v curl >/dev/null 2>&1 && {
  fresh
  PR_REVIEW_WATCH=0 t_dash_start
  CODE="$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$T_DASH_PORT/api/sessions" -H 'Content-Type: application/json' -d '{"repo":"ra","prompt":"hello there","ref":{"number":"../../escaped","repo":"x/y","kind":"pr","url":"u"}}')"
  t_dash_stop
  assert_eq "$CODE" "202" "a session is created from the prompt"
  assert_eq "$(ls "$T_HOME/.wt-sessions")" "ra--hello-there.json" "named from the prompt, not from a ref in the body (and nothing written outside the sessions directory)"
  assert_not_contains "$(cat "$T_HOME/.wt-sessions/ra--hello-there.json")" "escaped" "and the body's ref is nowhere in its metadata"
}

# ---- a head branch that git would read as an option: nothing is recorded as started -----------------
t_gh_search '[{"number":1,"url":"https://github.com/owner-a/y/pull/1","title":"t1","repository":{"nameWithOwner":"owner-a/y"}}]'
t_gh_pr 1 "--upload-pack=x" "$S"
fresh
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_start
t_dash_wait_poll
command -v curl >/dev/null 2>&1 && curl -s "http://127.0.0.1:$T_DASH_PORT/api/review-origins" > "$T_TMP/body"
t_dash_stop
[ -s "$T_TMP/body" ] && assert_contains "$(cat "$T_TMP/body")" '1 session(s) could not be started' "a session that fails to start is in the poll status, not only in the log"
assert_eq "$(t_wt_new_calls)" "" "a branch name starting with - starts nothing"
assert_not_contains "$(cat "$T_HOME/.wt-meta/review-seen.json" 2>/dev/null)" '"headSha"' "and the ledger does not say the commit was handled (wt-new would refuse it, detached and unseen)"
assert_contains "$(cat "$T_DASH_LOG")" "create failed for owner-a/y#1" "the failure is logged for the next poll to retry"
t_gh_pr 1 feat/a "$S"
rm -f "$T_HOME/wt-new.calls"
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_poll
assert_contains "$(t_wt_new_calls)" "ra review-1 " "and when the branch is fine the first review starts as round one, not as round two"
assert_not_contains "$(t_wt_new_calls)" "review-1-r2" "(a failed first create is not an earlier round)"

# ---- the base branch goes into a command the reviewer is told to run: quoted, never dropped -------------
t_gh_pr 1 feat/a "$S" 'release/1.0+hotfix'
fresh
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_poll
TASK="$(t_wt_new_calls | grep -o -- '--task-b64 [A-Za-z0-9+/=]*' | tail -1 | cut -d' ' -f2 | base64 -d)"
assert_contains "$TASK" "--base 'origin/release/1.0+hotfix'" "a valid base branch with a character the shell reads is quoted, not left out"
t_gh_pr 1 feat/a "$S" 'main;$(touch x)'
fresh
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_poll
TASK="$(t_wt_new_calls | grep -o -- '--task-b64 [A-Za-z0-9+/=]*' | tail -1 | cut -d' ' -f2 | base64 -d)"
assert_contains "$TASK" "--base 'origin/main;\$(touch x)'" "and one with shell syntax in it is a single quoted word"

# ---- the session's own lookup of the branch fails: the branch the poll read is used ---------------------------
t_gh_pr 1 feat/a "$S"
printf '#!/usr/bin/env bash\nrm -f "$T_GH_DIR/pr-1.json"\n' > "$T_GH_DIR/on-create-lookup"
fresh
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_poll
assert_contains "$(t_wt_new_calls)" "--branch feat/a" "a failing second lookup does not start the session on a fresh branch off the default one"
rm -f "$T_GH_DIR/on-create-lookup"; t_gh_pr 1 feat/a "$S"

# ---- a PR whose head cannot be read is not checked, and the poll says so -------------------------------------
t_dash_home "ra owner-a/y"
rm -f "$T_GH_DIR/pr-1.json"       # gh pr view answers nothing useful
fresh
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_start
t_dash_wait_poll
command -v curl >/dev/null 2>&1 && curl -s "http://127.0.0.1:$T_DASH_PORT/api/review-origins" > "$T_TMP/body"
t_dash_stop
assert_eq "$(t_wt_new_calls)" "" "no session starts for a PR whose head could not be read (it would not be on the PR's branch)"
[ -s "$T_TMP/body" ] && assert_contains "$(cat "$T_TMP/body")" '1 PR(s) could not be checked' "and the poll status says how many could not be checked"
[ -s "$T_TMP/body" ] && assert_contains "$(cat "$T_TMP/body")" '"partial":true' "and that it is partial: the rest of the list is fresh, which the panel shows as incomplete, not failed"
t_gh_pr 1 feat/a "$S"

# ---- the repository registry cannot be read: the poll says so, it does not look like a success -----------------
t_dash_home                 # wt-repos prints nothing
fresh
PR_REVIEW_ORIGINS="owner-a=allow" t_dash_start
t_dash_wait_poll
command -v curl >/dev/null 2>&1 && curl -s "http://127.0.0.1:$T_DASH_PORT/api/review-origins" > "$T_TMP/body"
t_dash_stop
[ -s "$T_TMP/body" ] && assert_contains "$(cat "$T_TMP/body")" 'the repository registry (wt-repos) is empty or could not be read' "an empty registry is the poll status, not a clean poll"
t_end

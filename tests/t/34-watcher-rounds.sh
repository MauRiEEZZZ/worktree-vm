#!/usr/bin/env bash
# A repeat review round (the author pushed again, or asked again without pushing). The ledger says what is OWED before
# anybody is told; the watcher's note to a session is its own file (<sid>.round), never the session's own .handoff marker;
# and a round is only done when it is delivered: a session for it has its worktree, or the session it was written to is
# still there and acknowledged that very note (the dashboard's click records its text). A note that is merely gone, or a recipient that
# is gone, stopped or parked, routes it again.
# Real git (a sandbox origin serving the PR head), real tmux (private socket); gh and wt-new are scripted.
. "$(dirname "$0")/../lib.sh"
t_sandbox_home
SID=demo--review-42
LEDGER="$T_HOME/.wt-meta/review-seen.json"
t_dash_home "demo example-org/demo-repo"
t_gh_search '[{"number":42,"url":"https://github.test/pr/42","title":"t","repository":{"nameWithOwner":"example-org/demo-repo"}}]'
git init -q -b main "$T_HOME/repos/demo"
( cd "$T_HOME/repos/demo" && git config user.email t@t && git config user.name t && echo x > f && git add f && git commit -qm init )
t_real_heads
t_gh_pr 42 feat/x "$B"
t_gh_requests me      # no review request events

# state after round one: the ledger entry, the session's metadata, optionally its worktree
round_one() {
  ttmux kill-session -t "=$SID" 2>/dev/null
  rm -rf "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions" "$T_HOME/wt-new.calls" "$T_HOME/wt"
  git -C "$T_HOME/repos/demo" worktree prune; git -C "$T_HOME/repos/demo" branch -D feat/x feat/review-42-r2 >/dev/null 2>&1
  mkdir -p "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions" "$T_HOME/wt/demo/review-42"
  printf '{"example-org/demo-repo#42":{"sid":"%s","headSha":"%s","round":1,"at":1}}\n' "$SID" "$A" > "$LEDGER"
  printf '{"repo":"demo","name":"review-42","sourceRepo":"example-org/demo-repo","sourceNumber":42,"createdAt":1}\n' > "$T_HOME/.wt-sessions/$SID.json"
}
ledger() { node -e 'const l=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))["example-org/demo-repo#42"]||{}; const v=process.argv[2].split(".").reduce((o,k)=>o==null?o:o[k],l); console.log(v===undefined?"":(typeof v==="object"?JSON.stringify(v):v))' "$LEDGER" "$1"; }
poll() { PR_REVIEW_OWNER=example-org t_dash_poll; }
mkdir -p "$T_HOME/wt"

# ---- a) the owner is not running: a fresh round, no note anywhere, owed until its worktree exists --------------------
round_one
poll
assert_contains "$(t_wt_new_calls)" "demo review-42-r2 " "a stopped owner: round 2 starts as its own session"
assert_contains "$(t_wt_new_calls)" "--from $B" "from the PR head as GitHub serves it, verified, not from a branch name"
assert_no_path "$T_HOME/.wt-meta/$SID.round" "and nothing is left for the session that is not running"
assert_no_path "$T_HOME/.wt-meta/$SID.handoff" "(nor in its own marker)"
assert_eq "$(ledger headSha)" "$B" "the ledger already has the new head"
assert_eq "$(ledger owed.round)" "2" "and says round 2 is still owed: wt-new has not made the worktree"
assert_eq "$(ledger owed.start.name)" "review-42-r2" "naming the session that was started for it"
rm -f "$T_HOME/wt-new.calls"
poll
assert_eq "$(t_wt_new_calls)" "" "the next poll, still waiting for the worktree: nothing is started twice"
mkdir -p "$T_HOME/wt/demo/review-42-r2"                  # wt-new made it
poll
assert_eq "$(ledger owed)" "" "once the worktree exists the round is delivered"
assert_eq "$(ledger sid)" "demo--review-42-r2" "and the ledger names the session"
rm -f "$T_HOME/wt-new.calls"; poll
assert_eq "$(t_wt_new_calls)" "" "and nothing more happens"

# ---- b) the owner is running: its own file gets the note, its own marker is left alone ------------------------------
round_one
ttmux new-session -d -s "$SID" "sleep 600"
echo "ready for wt-push + draft PR: my fix" > "$T_HOME/.wt-meta/$SID.handoff"
poll
assert_eq "$(t_wt_new_calls)" "" "a running owner: no new session"
assert_contains "$(cat "$T_HOME/.wt-meta/$SID.round")" "has new commits since ${A:0:8} (head ${B:0:8}) — review round 2" "it gets the note, in its own file"
assert_eq "$(cat "$T_HOME/.wt-meta/$SID.handoff")" "ready for wt-push + draft PR: my fix" "and its own hand-off marker is untouched"
assert_eq "$(ledger owed.to)" "$SID" "the ledger says who was told, and that it is still owed"
echo "" > "$T_HOME/.wt-meta/$SID.handoff"; rm -f "$T_HOME/.wt-meta/$SID.handoff"      # the session hands off, the user clears it
poll
assert_contains "$(cat "$T_HOME/.wt-meta/$SID.round")" "review round 2" "the session's own hand-off came and went: the round note is still there"
assert_eq "$(ledger owed.to)" "$SID" "and still owed"

# ---- c) a note that is merely GONE was not read; one that was acknowledged (the card says so, with the text) was --------
rm -f "$T_HOME/.wt-meta/$SID.round"
poll
assert_contains "$(cat "$T_HOME/.wt-meta/$SID.round" 2>/dev/null)" "review round 2" "a note removed without an acknowledgement is written again for the live session"
assert_eq "$(ledger owed.to)" "$SID" "and the round is still owed"
cp "$T_HOME/.wt-meta/$SID.round" "$T_HOME/.wt-meta/$SID.round-ack"; rm -f "$T_HOME/.wt-meta/$SID.round"   # what POST .../round/ack does
poll
assert_eq "$(ledger owed)" "" "an acknowledged round is delivered"
assert_eq "$(t_wt_new_calls)" "" "and no session is started for it"

# ---- d) the recipient stops after being told: the round goes to a new session --------------------------------------
round_one
ttmux new-session -d -s "$SID" "sleep 600"
poll
assert_contains "$(cat "$T_HOME/.wt-meta/$SID.round")" "review round 2" "told while running"
ttmux kill-session -t "=$SID"
poll
assert_contains "$(t_wt_new_calls)" "demo review-42-r2 " "it stopped before reading: the round starts a session of its own"
assert_no_path "$T_HOME/.wt-meta/$SID.round" "and the note that nobody will read is removed"

# ---- e) the recipient is removed after being told (wt-rm takes its files with it) -----------------------------------
round_one
ttmux new-session -d -s "$SID" "sleep 600"
poll
ttmux kill-session -t "=$SID"
rm -rf "$T_HOME/wt/demo/review-42" "$T_HOME/.wt-sessions/$SID.json" "$T_HOME/.wt-meta/$SID.round"
rm -f "$T_HOME/wt-new.calls"
poll
assert_contains "$(t_wt_new_calls)" "demo review-42-r2 " "a removed recipient did not acknowledge anything: the round is routed again"

# ---- f) a second push before the first round was read: it grows, it is not replaced ------------------------------------
round_one
ttmux new-session -d -s "$SID" "sleep 600"
poll
t_gh_pr 42 feat/x "$C"
poll
assert_eq "$(ledger owed.round)" "2" "still round 2"
assert_eq "$(ledger owed.since)" "$A" "diffed from where the unread round started"
assert_contains "$(cat "$T_HOME/.wt-meta/$SID.round")" "since ${A:0:8}" "and the note says so"
t_gh_pr 42 feat/x "$B"
ttmux kill-session -t "=$SID" 2>/dev/null

# ---- g) re-requested with no new commits: a round, once -------------------------------------------------------------
round_one
printf '{"example-org/demo-repo#42":{"sid":"%s","headSha":"%s","round":1,"at":1}}\n' "$SID" "$B" > "$LEDGER"
t_gh_requests me "me@2099-01-01T00:00:00Z"
poll
assert_contains "$(t_wt_new_calls)" "demo review-42-r2 " "a review requested again after the ledger's time starts a round"
TASK="$(t_wt_new_calls | grep -o -- '--task-b64 [A-Za-z0-9+/=]*' | tail -1 | cut -d' ' -f2 | base64 -d)"
assert_contains "$TASK" "NO new commits" "that reads the threads"
assert_contains "$TASK" "Do NOT run Codex" "and runs no review"
mkdir -p "$T_HOME/wt/demo/review-42-r2"; rm -f "$T_HOME/wt-new.calls"
poll; poll
assert_eq "$(t_wt_new_calls)" "" "a second poll does not start another"
t_gh_requests me

# ---- h) a running session that merely holds the PR branch (no PR in its metadata) is told, as before ----------------
round_one
rm -rf "$T_HOME/wt/demo/review-42" "$T_HOME/.wt-sessions/$SID.json"
git -C "$T_HOME/repos/demo" worktree prune
git -C "$T_HOME/repos/demo" worktree add -q -b feat/x "$T_HOME/wt/demo/mine" "$A"
printf '{"example-org/demo-repo#42":{"skipped":"branch-checked-out","headSha":"%s","round":1,"at":1}}\n' "$A" > "$LEDGER"
ttmux new-session -d -s demo--mine "sleep 600"
poll
assert_eq "$(t_wt_new_calls)" "" "the running holder of the branch gets the round: no second session beside it"
assert_contains "$(cat "$T_HOME/.wt-meta/demo--mine.round" 2>/dev/null)" "round 1" "its note says so (it is a first review: nobody reviewed this PR here yet)"
ttmux kill-session -t "=demo--mine"
git -C "$T_HOME/repos/demo" worktree remove --force "$T_HOME/wt/demo/mine"; git -C "$T_HOME/repos/demo" branch -D feat/x >/dev/null 2>&1

# ---- i) a request that is already in the ledger is not a new round after a round is acknowledged ----------------
round_one
ttmux new-session -d -s "$SID" "sleep 600"
poll
t_gh_requests me "me@2099-01-01T00:00:00Z"
poll                                           # the re-request arrives while round 2 is owed: it is recorded, round 2 grows
cp "$T_HOME/.wt-meta/$SID.round" "$T_HOME/.wt-meta/$SID.round-ack"; rm -f "$T_HOME/.wt-meta/$SID.round"; rm -f "$T_HOME/wt-new.calls"
poll                                           # acknowledged
poll
assert_eq "$(t_wt_new_calls)" "" "a re-request that arrived while a round was owed is not a second round once it is acknowledged"
ttmux kill-session -t "=$SID" 2>/dev/null
t_gh_requests me

# ---- j) round one is recorded as OWED until its worktree exists: a wt-new that fails does not count as a review --------
round_one
rm -rf "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions" "$T_HOME/wt" "$T_HOME/wt-new.calls"; mkdir -p "$T_HOME/wt"
git -C "$T_HOME/repos/demo" worktree prune
poll
assert_contains "$(t_wt_new_calls)" "demo review-42 " "a PR seen for the first time starts review-42"
assert_eq "$(ledger sid)" "" "but the ledger does not say it was reviewed: wt-new has not made the worktree"
assert_eq "$(ledger owed.start.name)" "review-42" "it says the review was started and is owed"
mkdir -p "$T_HOME/wt/demo/review-42"
poll
assert_eq "$(ledger owed)" "" "the worktree is there: delivered"
assert_eq "$(ledger sid)" "demo--review-42" "and now it is a review"

# ---- k) two PRs that share one live recipient: the second is not written over the first -----------------------------------
round_one
rm -rf "$T_HOME/wt/demo/review-42" "$T_HOME/.wt-sessions/$SID.json"; git -C "$T_HOME/repos/demo" worktree prune
git -C "$T_HOME/repos/demo" worktree add -q -b feat/x "$T_HOME/wt/demo/mine" "$A"
t_gh_search '[{"number":42,"url":"https://github.test/pr/42","title":"t","repository":{"nameWithOwner":"example-org/demo-repo"}},{"number":43,"url":"https://github.test/pr/43","title":"t","repository":{"nameWithOwner":"example-org/demo-repo"}}]'
t_gh_pr 43 feat/x "$B"
printf '{"example-org/demo-repo#42":{"skipped":"branch-checked-out","headSha":"%s","round":1,"at":1},"example-org/demo-repo#43":{"skipped":"branch-checked-out","headSha":"%s","round":1,"at":1}}\n' "$A" "$A" > "$LEDGER"
ttmux new-session -d -s demo--mine "sleep 600"
poll
assert_contains "$(cat "$T_HOME/.wt-meta/demo--mine.round" 2>/dev/null)" "example-org/demo-repo#42" "the first PR's round is the note on the session"
assert_not_contains "$(cat "$T_HOME/.wt-meta/demo--mine.round" 2>/dev/null)" "#43" "and the second PR's did not overwrite it"
assert_contains "$(t_wt_new_calls)" "review-43" "the second PR's round goes to a session of its own: the recipient is occupied"
ttmux kill-session -t "=demo--mine"
git -C "$T_HOME/repos/demo" worktree remove --force "$T_HOME/wt/demo/mine"; git -C "$T_HOME/repos/demo" branch -D feat/x >/dev/null 2>&1
t_gh_search '[{"number":42,"url":"https://github.test/pr/42","title":"t","repository":{"nameWithOwner":"example-org/demo-repo"}}]'

# ---- l) a PR that is no longer asking for a review owes nothing: its round and its note go -------------------------------
round_one
ttmux new-session -d -s "$SID" "sleep 600"
poll
assert_contains "$(cat "$T_HOME/.wt-meta/$SID.round")" "review round 2" "told"
t_gh_search '[]'
PR_REVIEW_DRYRUN=1 poll
assert_contains "$(cat "$T_HOME/.wt-meta/$SID.round" 2>/dev/null)" "review round 2" "a dry run does not remove the note"
assert_eq "$(ledger owed.round)" "2" "nor drop the round"
poll
assert_no_path "$T_HOME/.wt-meta/$SID.round" "the PR is gone from the search (merged, the request withdrawn): the note goes with it"
assert_eq "$(ledger owed)" "" "and the round is no longer owed"
assert_eq "$(ledger headSha)" "$A" "the head goes back to where the unread round started: A..B was never read"
ttmux kill-session -t "=$SID" 2>/dev/null
t_gh_search '[{"number":42,"url":"https://github.test/pr/42","title":"t","repository":{"nameWithOwner":"example-org/demo-repo"}}]'

# ---- m) a first review that was never delivered, for a PR that never comes back: the ledger is not rewritten every poll ---
rm -rf "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions" "$T_HOME/wt" "$T_HOME/wt-new.calls"; mkdir -p "$T_HOME/wt"; git -C "$T_HOME/repos/demo" worktree prune
t_gh_search '[{"number":42,"url":"https://github.test/pr/42","title":"t","repository":{"nameWithOwner":"example-org/demo-repo"}}]'
poll                                                  # round one starts, owed until its worktree exists (it never appears here)
t_gh_search '[]'
poll; poll                                            # the PR is gone from the search, twice
M1="$(stat -c %Y.%y "$LEDGER")"; sleep 1.2; poll
assert_eq "$(stat -c %Y.%y "$LEDGER")" "$M1" "an entry that did not change is not written again"
assert_eq "$(ledger owed.round)" "1" "and the first review stays owed"
t_gh_search '[{"number":42,"url":"https://github.test/pr/42","title":"t","repository":{"nameWithOwner":"example-org/demo-repo"}}]'

# ---- n) a leftover acknowledgement about another PR (a session of that name was removed and re-created) does not occupy it -
round_one
ttmux new-session -d -s "$SID" "sleep 600"
echo "example-org/demo-repo#99 has new commits since aaaaaaaa (head bbbbbbbb) — review round 2." > "$T_HOME/.wt-meta/$SID.round-ack"
poll
assert_contains "$(cat "$T_HOME/.wt-meta/$SID.round" 2>/dev/null)" "demo-repo#42" "the stale acknowledgement did not keep the session occupied: it is told"
assert_no_path "$T_HOME/.wt-meta/$SID.round-ack" "and the leftover is removed"
ttmux kill-session -t "=$SID" 2>/dev/null
t_end

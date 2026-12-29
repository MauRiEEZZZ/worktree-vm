#!/usr/bin/env bash
# The dashboard starts a session by running a wt-* helper in an interactive shell. The PR's
# branch name used to be put into that command line inside double quotes, where bash still
# expands $(...) and backticks: anyone who can get a review requested on a PR chooses the
# branch name, so the watcher ran their command in the VM before any session existed.
# The arguments are now passed as arguments. git accepts such a branch name.
. "$(dirname "$0")/../lib.sh"
t_sandbox_home
S=1111111111111111111111111111111111111111
PWNED="$T_HOME/PWNED"
t_dash_home "ra owner-a/y"
t_gh_search '[{"number":1,"url":"https://github.com/owner-a/y/pull/1","title":"t1","repository":{"nameWithOwner":"owner-a/y"}}]'

# ---- the branch name carries a command substitution and a backtick ---------------------------------------
BRANCH="feat/\$(touch $PWNED)\`touch $PWNED.2\`"
t_gh_pr 1 "$BRANCH" "$S"
PR_REVIEW_OWNER=owner-a t_dash_poll
assert_not_contains "$(ls "$T_HOME" 2>/dev/null)" "PWNED" "a branch name with \$(...) and backticks runs nothing"
assert_contains "$(t_wt_new_calls)" 'ra review-1 ' "the session is still started"
# the stub records every argument shell-quoted (%q): one argument shows as one token, a split would not
assert_contains "$(t_wt_new_calls)" "--branch $(printf '%q' "$BRANCH")" "and gets the branch name exactly as it is, as one argument"
rm -f "$T_HOME/wt-new.calls"
t_gh_pr 1 'feat/has space' "$S"
rm -rf "$T_HOME/.wt-meta" "$T_HOME/.wt-sessions"
PR_REVIEW_OWNER=owner-a t_dash_poll
assert_contains "$(t_wt_new_calls)" '--branch feat/has\ space' "a name with a space stays one argument (it would be two tokens if split)"
t_end

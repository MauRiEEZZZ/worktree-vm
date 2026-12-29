#!/usr/bin/env bash
# wt-new --branch <name> takes a branch name from outside (a PR's head branch is chosen by whoever
# opened the PR). git reads an argument that starts with '-' as an option, and `git fetch
# --upload-pack=<cmd>` runs the command, so such a name is refused, and the fetch ends its options.
# Real git, claude and gh stubbed, no tmux launch.
. "$(dirname "$0")/../lib.sh"
t_sandbox_home
t_use_stubs gh claude
export WT_NO_LAUNCH=1
git init -q --bare "$T_TMP/up.git"
git clone -q "$T_TMP/up.git" "$T_TMP/seed" 2>/dev/null
( cd "$T_TMP/seed" && git config user.email t@t && git config user.name t && echo hi > README.md && git add README.md && git commit -qm init && git push -q origin HEAD:main && git push -q origin HEAD:refs/heads/feat/ok )
mkdir -p "$T_HOME/repos" "$T_HOME/.config/wt"
git clone -q "$T_TMP/up.git" "$T_HOME/repos/demo" 2>/dev/null
printf 'repos:\n  demo: example-org/demo-repo\n' > "$T_HOME/.config/wt/config.yaml"
run_wt() { bash -c ". '$T_REPO/lib/wt/wt.sh'; $1"; }

OUT="$(run_wt "wt-new demo bad --branch '--upload-pack=touch $T_HOME/PWNED'" 2>&1)"; RC=$?
assert_contains "$OUT" "refusing a branch name that starts with '-'" "a branch name that is a git option is refused"
assert_no_path "$T_HOME/PWNED" "and nothing it names ran"
assert_no_path "$T_HOME/wt/demo/bad" "and no worktree was made"
OUT="$(run_wt "wt-new demo bad2 --from '--upload-pack=touch $T_HOME/PWNED'" 2>&1)"
assert_contains "$OUT" "refusing a --from that starts with '-'" "so is a --from that is a git option"
assert_no_path "$T_HOME/PWNED" "and nothing it names ran"
OUT="$(run_wt "wt-new demo ok --branch feat/ok" 2>&1)"
assert_contains "$OUT" "worktree:" "an ordinary PR branch still works"
t_end

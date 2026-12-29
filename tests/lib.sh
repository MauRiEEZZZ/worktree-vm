# tests/lib.sh — shared harness for the shell tests. Zero external deps.
#
# ISOLATION CONTRACT (hard requirement — the suite runs on dev VMs where the
# operator's own tmux server and live session data sit right next to it):
#  * every test gets a FRESH temporary HOME; nothing may touch the real
#    ~/.claude, ~/.wt-meta, the sessions metadata dir or any data disk.
#  * every tmux invocation — from tests AND from code under test — goes through
#    a shim that clears $TMUX (which would otherwise override any socket
#    setting and hit the OPERATOR'S server) and targets a test-private socket.
#    Only sessions on that private socket are ever created or killed; cleanup
#    kills them by exact name and NEVER runs kill-server.
#  * tools that must not run for real (limactl, gh, sudo, ...) are opt-in stubs.
# tests/t/00-isolation.sh proves this contract before anything else runs.
set -u

T_TEST_NAME="$(basename "$0" .sh)"
T_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T_TMP="$(mktemp -d "${TMPDIR:-/tmp}/wt-test.XXXXXX")"
T_HOME="$T_TMP/home"
T_STUBS="$T_TMP/stubs"
mkdir -p "$T_HOME" "$T_STUBS"
T_REAL_TMUX="$(command -v tmux || echo /usr/bin/tmux)"
T_SOCK="wt-test-$$"
export T_REPO T_TMP T_HOME T_REAL_TMUX T_SOCK

# ---- assertions ---------------------------------------------------------------
_t_n=0; _t_failed=0
t_pass() { _t_n=$((_t_n + 1)); echo "  ok $_t_n - $1"; }
t_fail() { _t_n=$((_t_n + 1)); _t_failed=1; echo "  NOT OK $_t_n - $1"; }
assert_eq()           { if [ "$1" = "$2" ]; then t_pass "$3"; else t_fail "$3 (expected [$2], got [$1])"; fi; }
assert_contains()     { case "$1" in *"$2"*) t_pass "$3" ;; *) t_fail "$3 (missing [$2])" ;; esac; }
assert_not_contains() { case "$1" in *"$2"*) t_fail "$3 (unexpected [$2])" ;; *) t_pass "$3" ;; esac; }
assert_file()         { if [ -f "$1" ]; then t_pass "$2"; else t_fail "$2 (no file: $1)"; fi; }
assert_no_path()      { if [ ! -e "$1" ]; then t_pass "$2"; else t_fail "$2 (unexpectedly exists: $1)"; fi; }
assert_symlink()      { if [ -L "$1" ]; then t_pass "$2"; else t_fail "$2 (not a symlink: $1)"; fi; }
assert_regular_file() { if [ -f "$1" ] && [ ! -L "$1" ] && [ ! -d "$1" ]; then t_pass "$2"; else t_fail "$2 (not a regular file: $1)"; fi; }
t_skip_all() { echo "  SKIP - $1"; exit 77; }

# ---- tmux shim (ALWAYS installed: safety default) -------------------------------
# Clears $TMUX (it would override any socket choice) and pins the private socket.
cat > "$T_STUBS/tmux" <<EOF
#!/usr/bin/env bash
exec env -u TMUX "$T_REAL_TMUX" -L "$T_SOCK" "\$@"
EOF
chmod +x "$T_STUBS/tmux"
PATH="$T_STUBS:$PATH"
export PATH

# ---- opt-in stubs ----------------------------------------------------------------
t_use_stubs() {  # copy named stubs from tests/stubs into the test PATH
  local s
  for s in "$@"; do
    cp "$T_REPO/tests/stubs/$s" "$T_STUBS/$s" && chmod +x "$T_STUBS/$s"
  done
}

# ---- helpers ---------------------------------------------------------------------
ttmux() { "$T_STUBS/tmux" "$@"; }   # explicit: tmux on the test-private socket
# The operator's own watcher/dashboard settings must not leak into a server the tests start.
unset PR_REVIEW_WATCH PR_REVIEW_DRYRUN PR_REVIEW_OWNER PR_REVIEW_ORIGINS PR_REVIEW_MODEL PR_REVIEW_CODEX_MODEL PR_REVIEW_POLL_MS WT_CLONE_PATHS

t_sandbox_home() { HOME="$T_HOME"; export HOME; }

# ---- dashboard watcher harness ------------------------------------------------------
# Runs dashboard/server.js in the sandbox HOME with a scripted gh, so a test can
# drive the PR-review watcher and read what it decided. Nothing is really created:
# `wt-new` is a shell function in the sandbox ~/.bashrc (the server runs it through
# `bash -ic`) that only appends its arguments to $T_HOME/wt-new.calls.
# The server binds PORT=0 (the OS picks a free port) and logs the port it got, so
# several servers can run side by side and there is no fixed port to collide on.
#
#   t_dash_home "demo example-org/demo-repo" ...   registry lines for wt-repos
#   t_gh_search '<json array>'                     what `gh search prs` returns
#   t_gh_pr 42 feat/x <sha> [main]                 what `gh pr view 42` returns
#   NAME=value t_dash_poll                         start, wait for one poll, stop; log in $T_DASH_LOG
#   t_dash_start / t_dash_wait_poll [n] / t_dash_stop   the same in steps (port in $T_DASH_PORT)
T_GH_DIR="$T_TMP/gh"; T_DASH_LOG="$T_TMP/dash.log"; T_GH_CALLS="$T_TMP/gh.calls"
export T_GH_DIR T_GH_CALLS
t_dash_home() {
  mkdir -p "$T_HOME"
  local l body=""
  for l in "$@"; do body="$body echo '$l';"; done
  printf 'wt-repos() {%s }\nwt-new() { printf "%%q " "$@" >> "$HOME/wt-new.calls"; printf "\\n" >> "$HOME/wt-new.calls"; }\n' "$body" > "$T_HOME/.bashrc"
  mkdir -p "$T_GH_DIR"
  cat > "$T_STUBS/gh" <<'GHEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$T_GH_CALLS"
d="$T_GH_DIR"
case "$1 $2" in
  "search prs")
    [ -f "$d/delay" ] && sleep "$(cat "$d/delay")"
    if [ -f "$d/search.rc" ]; then echo 'search failed' >&2; exit "$(cat "$d/search.rc")"; fi
    cat "$d/search.json" 2>/dev/null || echo '[]' ;;
  "pr view")
    n="$3"
    case "$*" in
      # on-poll-view / on-create-lookup: a script a test can have run at that moment (to click a deny)
      *baseRefName*|*headRefOid*) [ -f "$d/on-poll-view" ] && bash "$d/on-poll-view"; cat "$d/pr-$n.json" 2>/dev/null || echo '{}' ;;
      *headRefName*)              [ -f "$d/on-create-lookup" ] && bash "$d/on-create-lookup"; sed -n 's/.*"headRefName":"\([^"]*\)".*/\1/p' "$d/pr-$n.json" 2>/dev/null ;;
      *)                          [ -f "$d/on-create-lookup" ] && bash "$d/on-create-lookup"; echo 'A pull request title' ;;
    esac ;;
  "api graphql")
    if [ -f "$d/graphql.rc" ]; then echo 'graphql failed' >&2; exit "$(cat "$d/graphql.rc")"; fi
    cat "$d/graphql.json" 2>/dev/null || echo '{"data":{"viewer":{"login":"me"},"repository":{"pullRequest":{"timelineItems":{"nodes":[]}}}}}' ;;
  *) echo '[]' ;;
esac
GHEOF
  chmod +x "$T_STUBS/gh"
}
t_gh_search() { mkdir -p "$T_GH_DIR"; printf '%s\n' "$1" > "$T_GH_DIR/search.json"; }
t_gh_pr() {
  mkdir -p "$T_GH_DIR"; printf '{"headRefName":"%s","headRefOid":"%s","baseRefName":"%s"}\n' "$2" "$3" "${4:-main}" > "$T_GH_DIR/pr-$1.json"
  # with a sandbox origin (t_real_heads) the PR head is also served the way GitHub serves it
  [ -n "${T_ORIGIN:-}" ] && git -C "$T_ORIGIN" cat-file -e "$3" 2>/dev/null && git -C "$T_ORIGIN" update-ref "refs/pull/$1/head" "$3"
  return 0
}
# t_real_heads: after $T_HOME/repos/demo is a git clone. Gives the clone a bare origin and sets
# A, B and C to three real commits in a chain, all present on the origin, so that a PR head can be
# fetched the way the watcher fetches it (refs/pull/<n>/head, see t_gh_pr).
t_real_heads() {
  T_ORIGIN="$T_HOME/origin.git"; rm -rf "$T_ORIGIN"; git init -q --bare -b main "$T_ORIGIN"
  local c="$T_HOME/repos/demo" tree
  git -C "$c" remote remove origin 2>/dev/null; git -C "$c" remote add origin "$T_ORIGIN"
  git -C "$c" push -q origin main:refs/heads/main
  tree="$(git -C "$c" rev-parse 'main^{tree}')"
  A="$(git -C "$c" -c user.name=t -c user.email=t@t commit-tree "$tree" -m a)"
  B="$(git -C "$c" -c user.name=t -c user.email=t@t commit-tree "$tree" -p "$A" -m b)"
  C="$(git -C "$c" -c user.name=t -c user.email=t@t commit-tree "$tree" -p "$B" -m c)"
  git -C "$c" push -q origin "$C:refs/heads/chain"
}
t_gh_requests() {   # t_gh_requests <viewer> <login@iso-time[@Type]>... : the review-request events `gh api graphql` returns
  mkdir -p "$T_GH_DIR"; rm -f "$T_GH_DIR/graphql.rc"
  node -e 'const [v,...e]=process.argv.slice(1);console.log(JSON.stringify({data:{viewer:{login:v},repository:{pullRequest:{timelineItems:{nodes:e.map(x=>{const [l,t,k]=x.split("@");return {createdAt:t,requestedReviewer:{__typename:k||"User",login:l}}})}}}}}))' "$@" > "$T_GH_DIR/graphql.json"
}
t_dash_start() {
  : > "$T_DASH_LOG"
  PORT=0 WT_SESSIONS_DIR="$T_HOME/.wt-sessions" PR_REVIEW_POLL_MS="${T_POLL_MS:-3600000}" DIGEST=0 node "$T_REPO/dashboard/server.js" >> "$T_DASH_LOG" 2>&1 &
  T_DASH_PID=$!
  local i
  for i in $(seq 1 100); do
    T_DASH_PORT="$(sed -n 's#.*wt-dashboard on http://127.0.0.1:\([0-9]*\).*#\1#p' "$T_DASH_LOG" | head -1)"
    [ -n "$T_DASH_PORT" ] && return 0
    sleep 0.1
  done
  t_fail "dashboard did not start: $(cat "$T_DASH_LOG")"; return 1
}
t_dash_wait_poll() {   # wait until the Nth poll (default 1) has finished
  local n="${1:-1}" i
  for i in $(seq 1 200); do
    if [ "$(grep -c '\[pr-review\] poll done' "$T_DASH_LOG")" -ge "$n" ]; then
      # The server starts `bash -ic wt-new` detached and logs "poll done" without waiting for it:
      # wait until every session the log says was started has left its call behind, or a test
      # that reads wt-new.calls right away sees too little (and a "nothing starts" proves nothing).
      local want have j
      want="$(grep -c '\[pr-review\] started' "$T_DASH_LOG")"
      for j in $(seq 1 100); do
        have="$(cat "$T_HOME/wt-new.calls" 2>/dev/null | grep -c . || true)"
        [ "${have:-0}" -ge "$want" ] && return 0
        sleep 0.1
      done
      t_fail "wt-new was not called for every started session: $(cat "$T_DASH_LOG")"; return 1
    fi
    sleep 0.1
  done
  t_fail "poll $n did not finish: $(cat "$T_DASH_LOG")"; return 1
}
t_dash_stop() { [ -n "${T_DASH_PID:-}" ] && { kill "$T_DASH_PID" 2>/dev/null; wait "$T_DASH_PID" 2>/dev/null; }; T_DASH_PID=""; return 0; }
t_dash_poll() { t_dash_start && t_dash_wait_poll; t_dash_stop; }
t_wt_new_calls() { cat "$T_HOME/wt-new.calls" 2>/dev/null || true; }

# ---- cleanup ---------------------------------------------------------------------
t_cleanup() {
  local s
  [ -n "${T_DASH_PID:-}" ] && kill "$T_DASH_PID" 2>/dev/null
  # kill ONLY sessions on the private test socket, by exact name; never kill-server
  # (the private server exits by itself once its last session is gone)
  for s in $(env -u TMUX "$T_REAL_TMUX" -L "$T_SOCK" list-sessions -F '#{session_name}' 2>/dev/null); do
    env -u TMUX "$T_REAL_TMUX" -L "$T_SOCK" kill-session -t "=$s" 2>/dev/null || true
  done
  rm -rf "$T_TMP"
}
trap t_cleanup EXIT

t_end() {
  if [ "$_t_failed" = 0 ]; then echo "PASS $T_TEST_NAME ($_t_n assertions)"; exit 0
  else echo "FAIL $T_TEST_NAME"; exit 1; fi
}

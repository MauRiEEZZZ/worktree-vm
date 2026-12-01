#!/usr/bin/env bash
# A repo whose branches straddle a .NET major (a release branch still on N, the
# default branch already on N+1) needs both SDKs in one DOTNET_ROOT, so that each
# worktree's global.json resolves its own. stack_options.dotnet_version therefore
# takes a list as well as a single string. This checks the road from config to
# installer: the list survives generate-env, the stack installs each version, a
# single string still means exactly one install, and an SDK that is missing
# afterwards fails the provision instead of a later build.
. "$(dirname "$0")/../lib.sh"
t_sandbox_home

gen() {  # $1 = the dotnet_version line; prints the value generate-env exports
  mkdir -p "$T_HOME/.config/wt"
  printf 'stack_options:\n  %s\n' "$1" > "$T_HOME/.config/wt/config.yaml"
  bash "$T_REPO/lib/config/generate-env.sh" >/dev/null 2>&1
  ( . "$T_HOME/.config/wt/env.sh"; printf '%s' "$WT_DOTNET_VERSION_DEFAULT" )
}
assert_eq "$(gen 'dotnet_version: [10.0.401, 11.0.100]')" "10.0.401 11.0.100" "an inline list reaches the env as both versions"
assert_eq "$(gen "$(printf 'dotnet_version:\n    - 10.0.401\n    - 11.0.100')")" "10.0.401 11.0.100" "so does a dash list"
assert_eq "$(gen 'dotnet_version: 10.0.301')" "10.0.301" "a single string is unchanged"
assert_eq "$(gen 'dotnet_version: ""')" "" "and empty stays empty (latest LTS)"

# Stubs: the installer and privileged steps are recorded, not run; the SDK list
# is whatever the installs recorded (or a fixed one, to test the missing case).
LOG="$T_TMP/install.log"
cat > "$T_STUBS/curl" <<'S'
#!/usr/bin/env bash
exit 0
S
cat > "$T_STUBS/sudo" <<'S'
#!/usr/bin/env bash
case "$1" in
  bash) shift; echo "$*" >> "$STUB_LOG"; exit 0 ;;
  tee)  cat >/dev/null; exit 0 ;;
  ln)   exit 0 ;;
  *)    exec "$@" ;;
esac
S
cat > "$T_STUBS/fake-dotnet" <<'S'
#!/usr/bin/env bash
if [ -n "${STUB_SDKS:-}" ]; then printf '%s\n' $STUB_SDKS | sed 's|$| [/usr/share/dotnet/sdk]|'; exit 0; fi
sed -n 's/.*--version \([^ ]*\).*/\1 [\/usr\/share\/dotnet\/sdk]/p' "$STUB_LOG"
S
chmod +x "$T_STUBS/curl" "$T_STUBS/sudo" "$T_STUBS/fake-dotnet"
stack() {  # $1 = WT_DOTNET_VERSION_DEFAULT; runs the stack with the stubs
  : > "$LOG"
  PATH="$T_STUBS:$PATH" STUB_LOG="$LOG" WT_DOTNET_BIN="$T_STUBS/fake-dotnet" \
    WT_DOTNET_VERSION= WT_DOTNET_VERSION_DEFAULT="$1" bash "$T_REPO/provision/stacks/dotnet.sh" >"$T_TMP/out" 2>&1
}

stack "10.0.401 11.0.100"; rc=$?
assert_eq "$rc" 0 "a two-SDK list provisions cleanly"
assert_eq "$(grep -c -- '--version' "$LOG")" 2 "the installer runs once per SDK"
assert_contains "$(cat "$LOG")" "--version 10.0.401 --install-dir /usr/share/dotnet" "10 goes into the shared DOTNET_ROOT"
assert_contains "$(cat "$LOG")" "--version 11.0.100 --install-dir /usr/share/dotnet" "and 11 into the same one, side by side"
assert_contains "$(cat "$T_TMP/out")" "11.0.100 [/usr/share/dotnet/sdk]" "the provision log shows dotnet --list-sdks"

stack "10.0.401,11.0.100"
assert_eq "$(grep -c -- '--version' "$LOG")" 2 "a comma-separated env override works the same"

stack "10.0.301"
assert_eq "$(cat "$LOG")" "/tmp/dotnet-install.sh --version 10.0.301 --install-dir /usr/share/dotnet" "a single version is one install, as before"

stack ""
assert_contains "$(cat "$LOG")" "--channel LTS" "empty still means the LTS channel"

STUB_SDKS="10.0.401" stack "10.0.401 11.0.100"; rc=$?
assert_eq "$rc" 1 "an SDK missing after install fails the provision"
assert_contains "$(cat "$T_TMP/out")" "SDK 11.0.100 missing after install" "and says which one"

t_end

#!/usr/bin/env bash
# generate-env.sh — derive the runtime env files from the user's config.yaml.
#
#   usage: generate-env.sh [config.yaml]
#
# Reads (first that exists): $1, $WT_CONFIG_FILE, ~/.config/wt/config.yaml.
# A missing config is fine: the defaults below apply. Writes:
#   $WT_CONFIG_DIR/env.sh          (bash, sourced by lib/wt/config.sh)
#   $WT_CONFIG_DIR/dashboard.env   (KEY=VALUE, systemd EnvironmentFile=)
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=parse-yaml.sh
. "$SCRIPT_DIR/parse-yaml.sh"

WT_CONFIG_DIR="${WT_CONFIG_DIR:-$HOME/.config/wt}"
CONFIG_FILE="${1:-${WT_CONFIG_FILE:-$WT_CONFIG_DIR/config.yaml}}"

expand_home() { case "$1" in "~"|"~/"*) printf '%s%s' "$HOME" "${1#\~}";; *) printf '%s' "$1";; esac; }

# ---- defaults ---------------------------------------------------------------
DEFAULT_BASE_BRANCH=main
REVIEW_OWNER=""
REVIEW_MODEL=""
WATCHER_MODEL=""
WATCHER_CODEX_MODEL=""
AGENT_DEFAULT=claude
DEFAULT_MODEL=""
MODEL_CHOICES=""
DASHBOARD_PORT=7300
DEPLOY_URL_REGEX=""
TASK_TEMPLATE=""
COPILOT_REVIEWER="copilot-pull-request-reviewer[bot]"
SSH_HOST=""
IDE_BACKEND=none
IDE_PORT_BASE=6000
IDE_RIDER_VERSION=2026.1.3
SECRETS_SRC=""
SESSIONS_DIR="$HOME/.wt-sessions"
HOOKS_DIR="$HOME/.config/wt/hooks"
STACKS=""
REVIEW_ORIGINS=""
DOTNET_VERSION=""
DAPR_VERSION=""
PLAYWRIGHT_BROWSERS=""
PLAYWRIGHT_VERSION=""
FORWARD_PORTS=""
declare -A REPOS=()
declare -A CLONE_PATHS=()

# ---- read the config --------------------------------------------------------
if [ -f "$CONFIG_FILE" ]; then
  while IFS=$'\t' read -r key val; do
    case "$key" in
      repos.*)                REPOS["${key#repos.}"]="$val" ;;
      clone_paths.*)          CLONE_PATHS["${key#clone_paths.}"]="$(expand_home "$val")" ;;
      default_base_branch)    DEFAULT_BASE_BRANCH="$val" ;;
      github.review_owner)    REVIEW_OWNER="$val" ;;
      github.\"review_origins\"*|github.\'review_origins\'*)
        echo "generate-env: write the review_origins key without quotes" >&2; exit 1 ;;
      github.review_origins)
        # A one-line map ("{owner-a/x: deny}") is outside the supported YAML subset and the
        # flattener hands it over as one unreadable value. Ignoring it would drop every deny in
        # it and leave a broader allow in force, so it is an error, not a warning.
        case "$val" in
          ''|'{}'|'#'*) ;;
          *) echo "generate-env: github.review_origins must be a block map (one 'owner: allow|deny' per line), not '${val}'" >&2; exit 1 ;;
        esac ;;
      github.review_origins.*)
        # <origin>: allow|deny. The origin is the rest of the path, so a '/' or '.'
        # in a repository name survives the flattening.
        _o="${key#github.review_origins.}"
        _o="${_o#[\"\']}"; _o="${_o%[\"\']}"      # the flattener keeps the quotes of a quoted key
        # an origin that cannot be read as owner or owner/repo (a URL, a trailing slash) would be
        # dropped by the dashboard, and with it its deny: refuse the config instead
        if ! printf '%s' "$_o" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9_-]*(/[A-Za-z0-9._-]+)?$'; then
          echo "generate-env: github.review_origins.${_o}: not an owner or owner/repo" >&2; exit 1
        fi
        _s="$(printf '%s' "$val" | tr '[:upper:]' '[:lower:]')"
        case "$_s" in
          allow|deny) REVIEW_ORIGINS="${REVIEW_ORIGINS:+$REVIEW_ORIGINS,}${_o}=${_s}" ;;
          # unreadable = deny: dropping it would leave a broader allow covering what was meant to be excluded
          *) REVIEW_ORIGINS="${REVIEW_ORIGINS:+$REVIEW_ORIGINS,}${_o}=deny"
             echo "generate-env: github.review_origins.${_o}: '${val}' is not allow or deny, treated as deny" >&2 ;;
        esac ;;
      agents.review_model)    REVIEW_MODEL="$val" ;;
      github.review_model)    WATCHER_MODEL="$val" ;;
      github.review_codex_model) WATCHER_CODEX_MODEL="$val" ;;
      agents.default)         AGENT_DEFAULT="$val" ;;
      agents.default_model)   DEFAULT_MODEL="$val" ;;
      agents.model_choices.[0-9]*) MODEL_CHOICES="${MODEL_CHOICES:+$MODEL_CHOICES }$val" ;;
      dashboard.port)         DASHBOARD_PORT="$val" ;;
      dashboard.deploy_url_regex) DEPLOY_URL_REGEX="$val" ;;
      dashboard.task_template)    TASK_TEMPLATE="$val" ;;
      github.copilot_reviewer)    COPILOT_REVIEWER="$val" ;;
      dashboard.ssh_host)     SSH_HOST="$val" ;;
      ide.backend)            IDE_BACKEND="$val" ;;
      ide.port_base)          IDE_PORT_BASE="$val" ;;
      ide.rider_version)      IDE_RIDER_VERSION="$val" ;;
      secrets.source)         SECRETS_SRC="$(expand_home "$val")" ;;
      sessions.meta_dir)      SESSIONS_DIR="$(expand_home "$val")" ;;
      hooks.dir)              HOOKS_DIR="$(expand_home "$val")" ;;
      stacks.[0-9]*)          STACKS="${STACKS:+$STACKS }$val" ;;
      stack_options.dotnet_version) DOTNET_VERSION="$val" ;;
      stack_options.dotnet_version.[0-9]*) DOTNET_VERSION="${DOTNET_VERSION:+$DOTNET_VERSION }$val" ;;
      stack_options.dapr_version)   DAPR_VERSION="$val" ;;
      stack_options.playwright_browsers.[0-9]*) PLAYWRIGHT_BROWSERS="${PLAYWRIGHT_BROWSERS:+$PLAYWRIGHT_BROWSERS }$val" ;;
      stack_options.playwright_version) PLAYWRIGHT_VERSION="$val" ;;
      ports.[0-9]*)           FORWARD_PORTS="${FORWARD_PORTS:+$FORWARD_PORTS }$val" ;;
    esac
  done < <(wt_yaml_flatten "$CONFIG_FILE")
  # An origin written with no value ("owner-a/y:") opens an empty map for the flattener and
  # vanishes. It was meant as an entry, so it counts as a deny, like any value that is not
  # allow or deny: dropping it would leave a broader allow covering it.
  # The same pass refuses what the flattener would turn into something else: a list or a
  # nested value under an origin ("owner-a/x: [deny]", "- owner-a/x: deny") comes out as a
  # key like owner-a/x.0 that no rule matches, which drops its deny without a word.
  # The indentation rule only applies when review_origins is written at all, so a config
  # without it keeps working whatever its indentation (the flattener rounds odd indents).
  _ro=0; grep -Eq '^[[:space:]]*["\047]?review_origins' "$CONFIG_FILE" && _ro=1
  while IFS=$'\t' read -r _kind _o; do
    case "$_kind" in
      I) echo "generate-env: github: indent with 2 spaces per level (no tabs) when review_origins is used, not '${_o}'" >&2; exit 1 ;;
      X) echo "generate-env: github.review_origins: unsupported line '${_o}': write one 'owner[/repo]: allow|deny' per line" >&2; exit 1 ;;
      E) printf '%s' "$_o" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9_-]*(/[A-Za-z0-9._-]+)?$' \
           || { echo "generate-env: github.review_origins.${_o}: not an owner or owner/repo" >&2; exit 1; }
         REVIEW_ORIGINS="${REVIEW_ORIGINS:+$REVIEW_ORIGINS,}${_o}=deny"
         echo "generate-env: github.review_origins.${_o} has no value, treated as deny" >&2 ;;
    esac
  done < <(awk -v ro="$_ro" '
    # Inside the block only blank lines, comments and exactly "    origin: value" are accepted;
    # anything else is refused, because the flattener would read it as something no rule matches.
    /^[^ \t#]/ { top = $0; sub(/[[:space:]]*:.*$/, "", top); inb = 0; next }       # a top-level key
    # The flattener reads indentation as int(spaces / 2) levels, so 3 spaces or a tab quietly
    # become something else. Inside github only 2-space steps are accepted.
    ro && top == "github" && !/^[[:space:]]*(#.*)?$/ {
      match($0, /^[ \t]*/)
      if (substr($0, 1, RLENGTH) ~ /\t/ || RLENGTH % 2) { print "I\t" $0; next }
    }
    # review_origins without its colon, or with an inline value (a list), is not a block
    top == "github" && /^  ["\047]?review_origins["\047]?[[:space:]]*(#.*)?$/ { print "X\t" $0; next }
    top == "github" && /^  ["\047]?review_origins["\047]?[[:space:]]*:[[:space:]]*\[/ { print "X\t" $0; next }
    top == "github" && /^  ["\047]?review_origins["\047]?[[:space:]]*:[[:space:]]*(#.*)?$/ { inb = 1; next }
    !inb { next }
    /^[[:space:]]*(#.*)?$/ { next }
    /^  - / { print "X\t" $0; next }                    # a list at the key own indent
    /^    [^ \t]/ {
      line = $0; sub(/^    /, "", line); i = index(line, ":")
      if (!i || line ~ /^-/) { print "X\t" $0; next }
      k = substr(line, 1, i - 1); v = substr(line, i + 1)
      sub(/[[:space:]]#.*$/, "", v); gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
      gsub(/^["\047]|["\047]$/, "", k); gsub(/[[:space:]]+$/, "", k)
      if (v == "") print "E\t" k
      else if (v ~ /^[\[{]/) print "X\t" $0
      next }
    /^  [^ \t]/ || /^[^ \t]/ { inb = 0; next }          # a sibling key or a new top-level key: the block ended
    { print "X\t" $0 }                                   # odd indentation, tabs, nested values
  ' "$CONFIG_FILE")
  # Catch-all for what the patterns above do not name (a quoted or inline `github`, 4-space
  # indentation, review_origins at the top level, the typo review_origin): a config that talks
  # about review origins and yields none is refused, or its denies vanish while review_owner
  # keeps allowing the owner. An empty `{}` or an empty block is fine.
  if [ -z "$REVIEW_ORIGINS" ]; then
    # a mention is: a line with review_origin that is not a bare `review_origins:` header, or such a
    # header with something indented under it (an empty header, or `{}`, is the documented default)
    _mention="$(awk '
      { line = $0; sub(/[ \t]#.*$/, "", line); if (line ~ /^[ \t]*(#|$)/) next
        match(line, /^[ \t]*/); ind = RLENGTH
        if (hdr && ind > hdrind) { print hdrline; hdr = 0 } else hdr = 0
        if (line ~ /review_origin/) {
          if (line ~ /^[ \t]*["\047]?review_origins["\047]?[ \t]*:[ \t]*(\{\})?[ \t]*$/) { if (line !~ /\{\}/) { hdr = 1; hdrind = ind; hdrline = line } }
          else print line
        } }' "$CONFIG_FILE" | head -n1)"
    if [ -n "$_mention" ]; then
      echo "generate-env: the config mentions review origins but none could be read from it ('$(printf '%s' "$_mention" | head -n1 | sed 's/^[[:space:]]*//')'): write them as github: / review_origins: / owner[/repo]: allow|deny, 2 spaces per level" >&2; exit 1
    fi
  fi
fi

# NOTE on the model keys: there are deliberately THREE, with three different
# uses and typically three different values — do NOT merge them (it was tried;
# the reasons live in config.example.yaml / config-reference.md):
#   agents.default_model  -> dev sessions (wt-new)
#   agents.review_model   -> pre-PR self-review (wt-review + dashboard button)
#   github.review_model   -> the PR-review watcher (someone else's PR)

# ---- write env.sh (bash) ----------------------------------------------------
mkdir -p "$WT_CONFIG_DIR"
ENV_SH="$WT_CONFIG_DIR/env.sh"
{
  echo "# Generated by lib/config/generate-env.sh from ${CONFIG_FILE} — do not edit."
  echo "# Regenerate after editing the config: lib/config/generate-env.sh"
  printf 'export WT_DEFAULT_BASE_BRANCH=%q\n' "$DEFAULT_BASE_BRANCH"
  printf 'export WT_REVIEW_OWNER=%q\n'        "$REVIEW_OWNER"
  printf 'export WT_REVIEW_MODEL=%q\n'        "$REVIEW_MODEL"
  printf 'export WT_AGENT_DEFAULT=%q\n'       "$AGENT_DEFAULT"
  printf 'export WT_DEFAULT_MODEL=%q\n'       "$DEFAULT_MODEL"
  printf 'export WT_MODEL_CHOICES=%q\n'       "$MODEL_CHOICES"
  printf 'export WT_DASHBOARD_PORT=%q\n'      "$DASHBOARD_PORT"
  printf 'export WT_DEPLOY_URL_REGEX=%q\n'    "$DEPLOY_URL_REGEX"
  printf 'export WT_COPILOT_REVIEWER=%q\n'   "$COPILOT_REVIEWER"
  printf 'export WT_SSH_HOST=%q\n'            "$SSH_HOST"
  printf 'export WT_IDE_BACKEND=%q\n'         "$IDE_BACKEND"
  printf 'export WT_IDE_PORT_BASE=%q\n'       "$IDE_PORT_BASE"
  printf 'export WT_IDE_RIDER_VERSION=%q\n'   "$IDE_RIDER_VERSION"
  printf 'export WT_SECRETS_SRC=%q\n'         "$SECRETS_SRC"
  printf 'export WT_SESSIONS_DIR=%q\n'        "$SESSIONS_DIR"
  printf 'export WT_HOOKS_DIR=%q\n'           "$HOOKS_DIR"
  printf 'export WT_STACKS=%q\n'              "$STACKS"
  # _DEFAULT on purpose: exporting WT_DOTNET_VERSION itself would clobber a
  # user-provided env override when install.sh sources this file.
  printf 'export WT_DOTNET_VERSION_DEFAULT=%q\n' "$DOTNET_VERSION"
  printf 'export WT_DAPR_VERSION_DEFAULT=%q\n'   "$DAPR_VERSION"
  printf 'export WT_PLAYWRIGHT_BROWSERS=%q\n'    "$PLAYWRIGHT_BROWSERS"
  printf 'export WT_PLAYWRIGHT_VERSION_DEFAULT=%q\n' "$PLAYWRIGHT_VERSION"
  printf 'export WT_FORWARD_PORTS=%q\n'       "$FORWARD_PORTS"
  echo 'declare -gA WT_REPOS=()'
  for k in "${!REPOS[@]}"; do printf 'WT_REPOS[%q]=%q\n' "$k" "${REPOS[$k]}"; done
  echo 'declare -gA WT_PATHS=()'
  for k in "${!CLONE_PATHS[@]}"; do printf 'WT_PATHS[%q]=%q\n' "$k" "${CLONE_PATHS[$k]}"; done
} > "$ENV_SH.tmp"
mv "$ENV_SH.tmp" "$ENV_SH"

# ---- write dashboard.env (systemd EnvironmentFile) --------------------------
# systemd env files take no quoting/escaping games; values are used verbatim.
json_escape() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }
CLONE_PATHS_JSON="{"
first=1
for k in "${!CLONE_PATHS[@]}"; do
  [ $first = 1 ] || CLONE_PATHS_JSON="$CLONE_PATHS_JSON,"
  CLONE_PATHS_JSON="$CLONE_PATHS_JSON\"$(json_escape "$k")\":\"$(json_escape "${CLONE_PATHS[$k]}")\""
  first=0
done
CLONE_PATHS_JSON="$CLONE_PATHS_JSON}"
MODEL_CHOICES_CSV="${MODEL_CHOICES// /,}"

# systemd's EnvironmentFile treats a backslash in an UNQUOTED value as an
# escape character (\? becomes ?, \s becomes s), which silently destroyed
# regex values (invalid regex -> the dashboard crashed on startup). Every
# value is therefore emitted quoted. Semantics verified against systemd 255:
# inside double quotes, doubling backslashes and escaping inner double quotes
# round-trips exactly (single quotes preserve backslashes too, but cannot
# contain a single quote at all — no shell-style '\'' concatenation).
env_quote() { local v="$1"; v="${v//\\/\\\\}"; v="${v//\"/\\\"}"; printf '"%s"' "$v"; }
env_line()  { printf '%s=%s\n' "$1" "$(env_quote "$2")"; }

DASH_ENV="$WT_CONFIG_DIR/dashboard.env"
{
  echo "# Generated by lib/config/generate-env.sh from ${CONFIG_FILE} — do not edit."
  env_line PORT             "$DASHBOARD_PORT"
  env_line WT_SESSIONS_DIR  "$SESSIONS_DIR"
  env_line WT_CLONE_PATHS   "$CLONE_PATHS_JSON"
  env_line WT_MODEL_CHOICES "$MODEL_CHOICES_CSV"
  env_line WT_SSH_HOST      "$SSH_HOST"
  env_line WT_AGENT_DEFAULT "$AGENT_DEFAULT"
  env_line WT_DEFAULT_MODEL "$DEFAULT_MODEL"
  echo "# PR-review watcher (auto-starts a review session for PRs assigned to you)."
  echo "# Follows the origins in PR_REVIEW_ORIGINS (owner[/repo]=allow|deny, comma-separated; the"
  echo "# most specific entry wins, an origin not listed is skipped) plus PR_REVIEW_OWNER as one allow"
  echo "# entry, plus whatever was toggled in the dashboard (~/.wt-meta/review-origins.json, which a"
  echo "# provision leaves alone). With no entry at all it does nothing; PR_REVIEW_WATCH=0 switches it off."
  echo "# PR_REVIEW_DRYRUN=1 logs what it would do without creating sessions."
  env_line PR_REVIEW_WATCH  "1"
  env_line PR_REVIEW_OWNER  "$REVIEW_OWNER"
  env_line PR_REVIEW_ORIGINS "$REVIEW_ORIGINS"
  env_line PR_REVIEW_MODEL  "$WATCHER_MODEL"
  env_line PR_REVIEW_CODEX_MODEL "$WATCHER_CODEX_MODEL"
  env_line DEPLOY_RE        "$DEPLOY_URL_REGEX"
  echo "# Instruction the dashboard appends to a bare issue/PR URL (house rules)."
  env_line TASK_TEMPLATE    "$TASK_TEMPLATE"
  echo "# Attention digest: cheap LLM triage of idle sessions. On-demand by default"
  echo "# (dashboard button); set DIGEST_POLL_MS>0 for a timer. DIGEST=0 disables."
  env_line DIGEST           "1"
  env_line DIGEST_MODEL     "haiku"
  env_line DIGEST_POLL_MS   "0"
} > "$DASH_ENV.tmp"
mv "$DASH_ENV.tmp" "$DASH_ENV"

echo "wrote $ENV_SH"
echo "wrote $DASH_ENV"

#!/usr/bin/env bash
# github.review_origins (owner or owner/repo -> allow|deny) reaches the dashboard as
# PR_REVIEW_ORIGINS; github.review_owner keeps working as the one allow entry. A value
# that is neither allow nor deny (or is missing) is passed on as a DENY, with a warning: dropping
# it would leave a broader allow covering what was meant to be excluded.
. "$(dirname "$0")/../lib.sh"
t_sandbox_home
mkdir -p "$T_HOME/.config/wt"
ENVF="$T_HOME/.config/wt/dashboard.env"
gen() { printf '%s\n' "$1" > "$T_HOME/.config/wt/config.yaml"; bash "$T_REPO/lib/config/generate-env.sh" 2>&1 >/dev/null; }
refused() { printf '%s\n' "$1" > "$T_HOME/.config/wt/config.yaml"; bash "$T_REPO/lib/config/generate-env.sh" >/dev/null 2>&1 && echo accepted || echo refused; }
val() { sed -n "s/^$1=//p" "$ENVF" | tr -d '"'"'"; }

WARN="$(gen 'github:
  review_owner: owner-a
  review_origins:
    owner-a/x: deny
    owner-b: allow
    owner-c: maybe
    "owner-e/x": deny
    owner-f/y:
    Owner-D/my.repo: ALLOW')"
assert_eq "$(val PR_REVIEW_ORIGINS)" "owner-a/x=deny,owner-b=allow,owner-c=deny,owner-e/x=deny,owner-f/y=deny,Owner-D/my.repo=allow" "origins travel in config order, repo names with / and . intact, values lower-cased, an unreadable or missing value as deny, quotes around a key dropped"
assert_eq "$(val PR_REVIEW_OWNER)" "owner-a" "review_owner still arrives as it did, the server counts it as one allow entry"
assert_contains "$WARN" "github.review_origins.owner-c: [maybe] is not allow or deny, treated as deny" "a value that is not allow or deny is a deny, with a warning"
assert_contains "$WARN" "github.review_origins.owner-f/y has no value, treated as deny" "so is an origin with no value at all"

gen 'github:
  review_owner: owner-a' >/dev/null
assert_eq "$(val PR_REVIEW_ORIGINS)" "" "only review_owner: no origin list, behaves as before"
assert_eq "$(val PR_REVIEW_OWNER)" "owner-a" "and the owner is still passed"

gen 'github:
  review_model: ""' >/dev/null
assert_eq "$(val PR_REVIEW_ORIGINS)$(val PR_REVIEW_OWNER)" "" "nothing configured: nothing for the watcher to follow"

# a one-line map is outside the YAML subset: refused, because ignoring it would drop its denies
OUT="$(gen 'github:
  review_owner: owner-a
  review_origins: {owner-a/x: deny}' 2>&1; echo "rc=$?")"
assert_contains "$OUT" "review_origins must be a block map" "an inline map is an error, not a silently empty list"
OUT="$(gen 'github:
  review_origins:
    owner-a: allow
    owner-a/x/: deny' 2>&1)"
assert_contains "$OUT" "not an owner or owner/repo" "an origin that cannot be read is refused: dropping it would drop its deny"
for BAD in 'owner-a/x: [deny]' '- owner-a/x: deny' 'owner-a/x:
      - deny' '  owner-a/x: deny' 'owner-a/x deny' 'owner-a/x: ["x: deny"]'; do
  assert_eq "$(refused "github:
  review_origins:
    owner-a: allow
    $BAD")" "refused" "a list, a nested value or a misindented entry under an origin is refused, not read as a rule that matches nothing: $BAD"
done
OUT="$(gen 'github:
  review_origins :
    owner-a: allow
    owner-a/x: [deny]' 2>&1)"
assert_contains "$OUT" "unsupported line" "a space before the colon of the header changes nothing"
OUT="$(gen 'github:
  review_origins:
  - owner-a/x: deny' 2>&1)"
assert_contains "$OUT" "unsupported" "a list at the key own indent is refused"
OUT="$(gen 'github:
  review_owner: owner-a
  review_origins: [owner-a/x]' 2>&1)"
assert_contains "$OUT" "block map" "so is an inline list, which came out as an origin called 0"
OUT="$(gen 'github:
  "review_origins":
    owner-a/x: deny' 2>&1)"
assert_contains "$OUT" "without quotes" "a quoted review_origins key is refused: its denies were silently lost"
OUT="$(gen 'github:
   review_origins:
    owner-a/x: [deny]' 2>&1)"
assert_contains "$OUT" "indent with 2 spaces" "three spaces of indentation are refused when review_origins is used: the flattener would read them as another level"
gen 'github:
   review_owner: owner-a      # 3 spaces, no review_origins' >/dev/null 2>&1
assert_eq "$?" "0" "a config that never mentions review_origins keeps working whatever its indentation"
assert_eq "$(val PR_REVIEW_OWNER)" "owner-a" "and still reaches the dashboard"
OUT="$(gen 'github :
  review_owner: owner-a
  review_origins:
    owner-a/y:
    owner-a/x: [deny]' 2>&1)"
assert_contains "$OUT" "unsupported line" "a space before the colon of github changes nothing"
OUT="$(gen 'github:
  review_owner: owner-a
  review_origins
    owner-a/x: deny' 2>&1)"
assert_contains "$OUT" "unsupported line" "review_origins without its colon is refused, not an empty list"
gen 'github:
  review_origins:
    12345: allow' >/dev/null 2>&1
assert_eq "$?" "0" "an owner that is all digits is a name like any other"
assert_eq "$(refused 'hooks:
  review_origins:
    anything: [x]
github:
  review_owner: owner-a
  review_origins:
    owner-a/x: deny')" "refused" "a review_origins key anywhere but under github is refused: one valid block must not hide a misplaced one"
for FORM in 'github:
  review_owner: owner-a
  review_origin:
    owner-a/x: deny' '"github":
  review_owner: owner-a
  review_origins:
    owner-a/x: deny' 'github: {review_owner: owner-a, review_origins: {owner-a/x: deny}}' 'review_origins:
  owner-a/x: deny
github:
  review_owner: owner-a' 'github:
    review_owner: owner-a
    review_origins:
        owner-a/x: deny'; do
  assert_eq "$(refused "$FORM")" "refused" "a config that talks about review origins and yields none is refused, not silently empty: $(printf '%s' "$FORM" | tr '\n' ' ' | cut -c1-60)"
done
assert_eq "$(refused 'github:
  review_owner: owner-a
  review_origins:
    https://github.com/owner-a/x: deny')" "refused" "a URL as an origin is refused (its key would be read as origin https)"
assert_eq "$(refused 'github:
  review_owner: owner-a
  review_origins: {}
    owner-a/x: deny')" "refused" "entries indented under {} are refused, not skipped"
assert_eq "$(refused 'github: {review_owner: owner-a, review-origins: {owner-a/x: deny}}')" "refused" "an inline github with the hyphenated spelling is refused too"
assert_eq "$(refused 'github:
  review_owner: owner-a
  - review_origins:
      owner-a/x: deny')" "refused" "as is a list item that carries the key"
for STRAY in '  owner-a/private: deny' 'owner-a/private: deny'; do
  assert_eq "$(refused "github:
  review_owner: owner-a
  review_origins:
    owner-a: allow
$STRAY")" "refused" "a deny outside the block is refused, not dropped: [$STRAY]"
done
assert_eq "$(refused 'github:
  review_owner: owner-a
  review_origins:
    owner-b: allow
  review_model: ""
    owner-a/private: deny')" "refused" "a deny at 4 spaces after a sibling key is refused"
for TYPO in 'reviews_origins:' 'review origins:' 'reviewOrigins:'; do
  assert_eq "$(refused "github:
  review_owner: owner-a
  $TYPO
    owner-a/x: deny")" "refused" "a misspelt key is refused even when the real one is absent: [$TYPO]"
done
STRAYS=('    owner-a/x: ""' '    owner-a/x: "deny"' '    owner-a/x: denied' '    owner-a/x deny' '    owner-a/x:')
for STRAY in "${STRAYS[@]}"; do
  assert_eq "$(refused "github:
  review_owner: owner-a
  review_origins:
    owner-b: allow
  review_model: \"\"
$STRAY")" "refused" "a stray deny after a sibling key, however it is spelt, is refused: [$STRAY]"
done
for STRAY in '  owner-c: denied' '  owner-c: "deny"' '  owner-a/x deny'; do
  assert_eq "$(refused "github:
  review_owner: owner-a
  review_origins:
    owner-b: allow
$STRAY")" "refused" "and at 2 spaces: [$STRAY]"
done
assert_eq "$(refused 'github:
  review_owner: owner-a
  review_orgins:
    owner-a/x: denied')" "refused" "under a misspelt header (review_orgins)"
assert_eq "$(refused 'github:
  review_owner: owner-a
  review_origins:
    owner-b: allow
---
other:
    owner-b: allow')" "refused" "after a document separator"
assert_eq "$(refused 'github:
  review_owner: owner-a
  review_origins:
    owner-b: allow
other:
    owner-a/x: deny')" "refused" "under another top-level key"
for CFG in 'github:
  review_owner: owner-a
owner-a/private: deny' 'github:
  review_owner: owner-a
agents:
  owner-a/private: deny' 'github:
  review_owner: owner-a
  review_origins:
    owner-b: allow
other:
  owner-a/x: deny' 'github:
  review_owner: owner-a
  review_origins:
    owner-b: allow
owner-a: deny'; do
  assert_eq "$(refused "$CFG")" "refused" "a misplaced deny in any section is refused: $(printf '%s' "$CFG" | tail -2 | tr '\n' ' ')"
done
assert_eq "$(refused 'github:
   review_owner: owner-a
   owner-a/x: denied')" "refused" "an owner/repo as a github setting is refused at any indentation"
assert_eq "$(refused 'github:
  review_origins:
    owner-a: allow
repos:
  review_origins:
    owner-a: deny')" "refused" "a review_origins block under repos is not an alias: it is refused, with its deny"
assert_eq "$(refused 'github:
  review_owner: owner-a
clone_paths:
  review_origins:
    owner-a: deny')" "refused" "nor under clone_paths"
assert_eq "$(refused 'github:
  review_owner: owner-a
  token:')" "refused" "an unknown github key that opens a map is refused, and the message lists what is accepted"
OUT="$(gen 'github:
  token:' 2>&1)"; assert_contains "$OUT" "the accepted settings are review_owner" "with a message that names the accepted settings"
assert_eq "$(refused 'default_base_branch: allow
github:
  review_owner: deny')" "accepted" "without review_origins in the file, a setting whose value happens to be allow or deny is not this parser's business"
assert_eq "$(refused 'default_base_branch: allow
github:
  review_owner: owner-a
  review_origins:
    owner-b: allow')" "accepted" "and with it, a value that is merely allow is a value"
for V in 'owner-a: "allow # pending approval' 'owner-c: "allow'; do
  assert_eq "$(refused "github:
  review_origins:
    $V")" "refused" "an unclosed quote is an unreadable value, not an allow: [$V]"
done
gen 'github:
  review_owner: owner-a
  review_origins:
    owner-a/x: "allow # not a comment"' >/dev/null 2>&1
assert_eq "$?" "1" "a # inside quotes is part of the value, which is unreadable and refused"
assert_eq "$(refused 'repos:
  review-tool: example-org/tool
github:
   review_owner: owner-a')" "accepted" "a repository alias that looks like the setting does not switch strict mode on"
assert_eq "$(refused 'repos:
  owner-a/x: deny
github:
  review_owner: owner-a')" "refused" "an owner/repo or a deny as a repos alias is a misplaced entry"
assert_eq "$(refused 'github:
  review_owner: owner-a
  revew_orgns:
    owner-a/x: denied')" "refused" "a misspelt header is refused even when the real key is absent"
gen 'github:
  review_owner: owner-a
  review_origins:
    review-origin-tools: allow
    review-origin-tools/app: deny' >/dev/null 2>&1
assert_eq "$?" "0" "an owner whose name starts like the setting is an owner"
assert_eq "$(val PR_REVIEW_ORIGINS)" "review-origin-tools=allow,review-origin-tools/app=deny" "and its entries arrive"
assert_eq "$(refused 'repos:
  review-origin-service: example-org/ros
github:
  review_owner: owner-a')" "accepted" "a repository alias that looks like the setting is just a name"
assert_eq "$(refused 'github:
  review_origins:
    owner-b: allow
review_origins:
  owner-a/x: deny')" "refused" "a misplaced block is refused even when a valid one exists"
assert_eq "$(refused 'github:
  review_origins:
    owner-b: allow
  review-origins:
    owner-a/x: deny')" "refused" "so is a hyphenated spelling next to a valid block"
assert_eq "$(refused 'repos:
  ro: owner-a/review_origins
dashboard:
  task_template: "respect review_origins"')" "accepted" "a value that merely mentions the word is not a key, and is nobody's business"
gen 'github:
  review_owner: owner-a   # see review_origins
  review_origins:' >/dev/null 2>&1
assert_eq "$?" "0" "a mention in a comment, or an empty block, is fine"
gen 'github:
  review_origins:  # none yet
    owner-a: allow' >/dev/null 2>&1
assert_eq "$?" "0" "a comment after the key is fine"
gen 'github:
  review_origins: {}' >/dev/null 2>&1
assert_eq "$?" "0" "while the documented empty default {} is fine"

assert_eq "$(refused 'github:
  review_owner: owner-a
  owner-a/private: deny')" "refused" "a misplaced deny is refused even when there is no review_origins header at all"
assert_eq "$(refused 'github:
  review_owner: owner-a
  deny: [owner-a/private]')" "refused" "also as a list under another name"
assert_eq "$(refused '---
github:
  review_owner: owner-a')" "accepted" "a leading --- is a normal first line"
assert_eq "$(refused 'github:
  review_owner: owner-a
  review_origins:
    owner-b: allow
---
github:
  review_origins:
    owner-a/x: deny')" "refused" "a second document is refused"
assert_eq "$(refused 'dashboard:
  docs/a.md: yes
github:
  review_owner: owner-a
  review_origins:
    owner-b: allow')" "accepted" "a key with a slash in another section is not an origin"
assert_eq "$(refused 'overlay:
  reviewers: 3
github:
  review_owner: owner-a
  extra_setting: x')" "accepted" "an unrelated key inside another section does not switch strict mode on"

# the scanner is portable awk: the same answers under mawk and busybox awk, not only gawk
for A in mawk busybox; do
  command -v "$A" >/dev/null 2>&1 || continue
  mkdir -p "$T_TMP/awk-$A"; ln -sf "$(command -v "$A")" "$T_TMP/awk-$A/awk"
  # busybox is a multi-call binary: it needs to be called as awk, which the link name gives it
  OLDPATH="$PATH"; PATH="$T_TMP/awk-$A:$PATH"
  assert_eq "$(refused "$(cat "$T_REPO/config.example.yaml")")" "accepted" "the shipped example is accepted under $A"
  assert_eq "$(refused 'github:
  review_owner: owner-a
  review_origins:
    owner-b: allow
  review_model: ""
    owner-a/private: deny')" "refused" "and a stray deny is refused under $A"
  PATH="$OLDPATH"
done

assert_eq "$(refused 'stacks:
  - a/x: deny
github:
  review_owner: owner-a')" "refused" "a deny written as a list item outside github is refused too"
assert_eq "$(refused 'github:
  review_owner: owner-a
  review_timeout: 5')" "accepted" "a setting a later version adds (review_*) is left alone while review_origins is absent"
OUT="$(gen 'github:
  review_owner: owner-a/private' 2>&1)"
assert_contains "$OUT" "review_owner 'owner-a/private' is ignored" "a repository as review_owner is reported where people see it"
# a refused config is not swallowed by the shell loader: the old env files stay, and it says why
printf 'github:\n  review_owner: owner-a\n  owner-a/x: deny\n' > "$T_HOME/.config/wt/config.yaml"
touch -d '1 minute ago' "$T_HOME/.config/wt/env.sh" 2>/dev/null || :
LOADER_ERR="$(WT_ROOT_DIR="$T_REPO" WT_CONFIG_DIR="$T_HOME/.config/wt" bash -c '. "$WT_ROOT_DIR/lib/wt/config.sh"' 2>&1 >/dev/null)"
assert_contains "$LOADER_ERR" "generate-env:" "lib/wt/config.sh shows the generator's refusal instead of swallowing it"
assert_eq "$(refused 'dashboard:
  model_choices:
    - review-origin-model
github:
  review_owner: owner-a')" "accepted" "a list item elsewhere whose text looks like the key is a value, not a key"
assert_eq "$(refused 'github.review_owner: owner-a
github.review_origins:
  owner-a: deny')" "refused" "the dotted form of the key is read as the key it is, and refused, not skipped"
for CFG in 'github:
  review_owner: owner-a
repos:
  review_origins: {owner-a/private: deny}' 'github:
  review_owner: owner-a
clone_paths:
  review_origins: {owner-a/private: deny}' 'github:
  review_owner: owner-a
agents: {review_origins: {owner-a/private: deny}}' 'github:
  review_owner: owner-a
  excluded: {owner-a/private: deny}' 'github:
  review_owner: owner-a
  excluded: {"owner-a/private": deny}' 'github:
  review_owner: owner-a
  excluded: {'"'"'owner-a/private'"'"': "deny"}'; do
  assert_eq "$(refused "$CFG")" "refused" "an inline map with a deny in it is refused wherever it is: $(printf '%s' "$CFG" | tail -1 | tr '\n' ' ')"
done
assert_eq "$(refused 'repos:
  review_origins: acme/ro
dashboard:
  task_template: "respect {review_origins} and a/b: deny"
github:
  review_owner: owner-a')" "accepted" "a plain value or a quoted string that mentions them is not a flow value"
for CFG in 'dashboard:
  model_choices: [review-origin-model, sonnet]
github:
  review_owner: owner-a' 'lima:
  host_mounts: [~/review-origins]
github:
  review_owner: owner-a'; do
  assert_eq "$(refused "$CFG")" "accepted" "an inline list that merely mentions the word is a list of values: $(printf '%s' "$CFG" | sed -n 2p)"
done
for IND in ' ' '   ' '     '; do
  assert_eq "$(refused "github:
  review_owner: owner-a
${IND}owner-a: deny")" "refused" "a deny at ${#IND} space(s) of indentation is refused with or without a review_origins header"
done
assert_eq "$(refused 'github: {
  review_owner: owner-a,
  owner-a: deny }')" "refused" "a multi-line flow map for github is refused"
assert_eq "$(refused 'cors_origins: x
github:
  review_owner: owner-a
  future: 1')" "accepted" "an unrelated top-level key ending in origins does not switch strict mode on"
# the shipped example starts with the watcher off
. "$T_REPO/lib/config/parse-yaml.sh"
FLAT="$(wt_yaml_flatten "$T_REPO/config.example.yaml")"
assert_not_contains "$FLAT" "github.review_origins." "the example config has no active origin"
t_end

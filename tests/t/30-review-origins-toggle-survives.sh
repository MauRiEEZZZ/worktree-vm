#!/usr/bin/env bash
# A click in the dashboard has to outlive a provision, which regenerates dashboard.env
# from the config and restarts the service, so it is stored under ~/.wt-meta and laid
# over the config's list. The write is a browser write: it goes through the same request
# guard (Host, Origin, Content-Type) as the other mutating endpoints.
. "$(dirname "$0")/../lib.sh"
t_sandbox_home
command -v curl >/dev/null 2>&1 || t_skip_all "curl not available"
S=1111111111111111111111111111111111111111
t_dash_home "ry owner-a/y" "rx owner-a/x" "rb owner-b/z"
t_gh_search '[
 {"number":2,"url":"https://github.com/owner-a/x/pull/2","title":"t2","repository":{"nameWithOwner":"owner-a/x"}},
 {"number":3,"url":"https://github.com/owner-b/z/pull/3","title":"t3","repository":{"nameWithOwner":"owner-b/z"}},
 {"number":4,"url":"https://github.com/owner-c/q/pull/4","title":"t4","repository":{"nameWithOwner":"owner-c/q"}}]'
t_gh_pr 2 feat/b "$S"; t_gh_pr 3 feat/c "$S"
mkdir -p "$T_HOME/.config/wt"
printf 'github:\n  review_origins:\n    owner-a: allow\n' > "$T_HOME/.config/wt/config.yaml"
ENVF="$T_HOME/.config/wt/dashboard.env"
TOGGLES="$T_HOME/.wt-meta/review-origins.json"
service_start() {   # what the service does: read dashboard.env, then run the server
  bash "$T_REPO/lib/config/generate-env.sh" >/dev/null 2>&1
  set -a; . "$ENVF"; set +a
  PR_REVIEW_WATCH=1 t_dash_start && t_dash_wait_poll
}
api() { curl -s -o "$T_TMP/body" -w '%{http_code}' "$@"; }
post() { api -X POST "http://127.0.0.1:$T_DASH_PORT/api/review-origins" "$@"; }
JSON=(-H 'Content-Type: application/json')

# ---- a click, then a provision, then a restart ----------------------------------------------------
service_start
assert_eq "$(post "${JSON[@]}" -d '{"origin":"owner-a/x","state":"deny"}')" "200" "the toggle is accepted"
assert_contains "$(cat "$TOGGLES")" '"owner-a/x": "deny"' "and stored under ~/.wt-meta"
assert_not_contains "$(cat "$ENVF")" "owner-a/x" "not in the generated environment file"
t_dash_stop
rm -f "$T_HOME/wt-new.calls" "$T_HOME/.wt-meta/review-seen.json"
service_start           # regenerates dashboard.env from the config, a fresh process
assert_not_contains "$(cat "$ENVF")" "owner-a/x" "after the provision the env file still knows nothing of it"
assert_contains "$(cat "$T_DASH_LOG")" "skip owner-a/x#2 (origin owner-a/x: denied by owner-a/x=deny)" "yet the click is in effect"
assert_not_contains "$(t_wt_new_calls)" "review-2 " "and no session starts for it"
api "http://127.0.0.1:$T_DASH_PORT/api/review-origins" >/dev/null
RULES="$(cat "$T_TMP/body")"
assert_contains "$RULES" '"origin":"owner-a/x","state":"deny","source":"toggle"' "the list says it is a toggle"
assert_contains "$RULES" '"origin":"owner-a","state":"allow","source":"config"' "next to the config's entry"
assert_contains "$RULES" '"origin":"owner-b/z"' "and offers the origin that asked and is not on the list"
assert_contains "$RULES" '"lastPr":3,"title":"t3","lastSeen":' "with what it asked for"
assert_contains "$RULES" '"origin":"owner-c/q","lastPr":4,"title":"t4","lastSeen":' "also one whose repository is not in the wt registry"
assert_contains "$RULES" '"registered":false' "and says so: allowing it would start nothing, which the panel shows instead of a click that appears to do nothing"

# ---- an origin just allowed is no longer offered as one that is not on the list ------------------------
assert_eq "$(post "${JSON[@]}" -d '{"origin":"owner-b","state":"allow"}')" "200" "allowing the owner of the offered origin"
assert_not_contains "$(cat "$T_TMP/body")" '"unlisted":[{"origin":"owner-b/z"' "takes it off the offer at once, not at the next poll"
assert_contains "$(cat "$T_TMP/body")" '"origin":"owner-b","state":"allow","source":"toggle"' "and puts it in the list"
post "${JSON[@]}" -d '{"origin":"owner-b","state":"unset"}' >/dev/null

# ---- the guard: the same write without its headers changes nothing ------------------------------
BEFORE="$(cat "$TOGGLES")"
assert_eq "$(post "${JSON[@]}" -H 'Origin: https://example.invalid' -d '{"origin":"owner-b","state":"allow"}')" "403" "a cross-site Origin is refused"
assert_eq "$(post -H 'Content-Type: text/plain' -d '{"origin":"owner-b","state":"allow"}')" "415" "a body that is not declared JSON is refused"
assert_eq "$(post "${JSON[@]}" -H 'Host: attacker.example' -d '{"origin":"owner-b","state":"allow"}')" "403" "a foreign Host (DNS rebinding) is refused"
assert_eq "$(cat "$TOGGLES")" "$BEFORE" "and after all three the file is unchanged"
assert_eq "$(api -X GET "http://127.0.0.1:$T_DASH_PORT/api/review-origins?origin=owner-b&state=allow")" "200" "a GET carrying the same query"
assert_eq "$(cat "$TOGGLES")" "$BEFORE" "changes nothing either"

# ---- validation, and taking a toggle back ------------------------------------------------------------
assert_eq "$(post "${JSON[@]}" -d '{"origin":"a/b/c","state":"allow"}')" "400" "a malformed origin is rejected"
assert_eq "$(post "${JSON[@]}" -d '{"origin":"owner-b","state":"maybe"}')" "400" "so is a state that is not allow, deny or unset"
assert_eq "$(post "${JSON[@]}" -d '{"origin":"owner-a/x","state":"unset"}')" "200" "unset is accepted"
assert_not_contains "$(cat "$TOGGLES")" "owner-a/x" "and removes the entry, so the config's rule applies again"
echo '{broken' > "$TOGGLES"
assert_eq "$(post "${JSON[@]}" -d '{"origin":"owner-b","state":"allow"}')" "409" "an unreadable toggle file is never overwritten"
assert_eq "$(api "http://127.0.0.1:$T_DASH_PORT/api/review-origins")" "500" "and the list says so instead of showing an empty one"
# a link whose target is missing answers "no such file" like an absent file does: it is not an absent file
rm -f "$TOGGLES"; ln -s "$T_TMP/nowhere.json" "$TOGGLES"
assert_eq "$(api "http://127.0.0.1:$T_DASH_PORT/api/review-origins")" "500" "a dangling link in place of the file is unreadable, not an empty list of toggles"
rm -f "$TOGGLES"
# an entry that cannot be read is no reason to follow the rest: a misspelt deny must not become an allow
echo '{"owner-a/y":"deny","owner-a/y":"allow"}' > "$TOGGLES"
assert_eq "$(api "http://127.0.0.1:$T_DASH_PORT/api/review-origins")" "500" "a repeated key (the last one would win and the deny be lost) makes the file unreadable"
printf '%s\n' '{"owner-a/y":"deny","owner-a\/y":"allow"}' > "$TOGGLES"
assert_eq "$(api "http://127.0.0.1:$T_DASH_PORT/api/review-origins")" "500" "the same key written with an escaped slash is a repeat too"
echo '{"owner-a/x":"Deny"}' > "$TOGGLES"
assert_eq "$(api "http://127.0.0.1:$T_DASH_PORT/api/review-origins")" "500" "a file with a misspelt state is unreadable as a whole, not half applied"
assert_eq "$(post "${JSON[@]}" -d '{"origin":"owner-b","state":"allow"}')" "409" "and is not overwritten either"
# a hand-edited key in another case is the same origin: reset takes it away, a click replaces it
echo '{"Owner-B":"allow"}' > "$TOGGLES"
assert_eq "$(post "${JSON[@]}" -d '{"origin":"owner-b","state":"unset"}')" "200" "reset of an origin written as Owner-B"
assert_not_contains "$(cat "$TOGGLES")" "wner-B" "removes it, whatever its case"
echo '{"Owner-B":"allow"}' > "$TOGGLES"
assert_eq "$(post "${JSON[@]}" -d '{"origin":"owner-b","state":"deny"}')" "200" "a click on an origin written as Owner-B"
assert_eq "$(cat "$TOGGLES" | tr -d ' \n')" '{"owner-b":"deny"}' "leaves one entry, the new state"
t_dash_stop

# ---- the list says how fresh it is --------------------------------------------------------------------
printf 'github:\n  review_origins:\n    owner-a: allow\n' > "$T_HOME/.config/wt/config.yaml"
rm -f "$TOGGLES"; echo 1 > "$T_GH_DIR/search.rc"
service_start
api "http://127.0.0.1:$T_DASH_PORT/api/review-origins" >/dev/null
assert_contains "$(cat "$T_TMP/body")" '"poll":{"at":' "the view carries when the last poll ran"
assert_contains "$(cat "$T_TMP/body")" '"error":"gh search failed"' "and that it failed, so an old list is not read as the current one"
assert_contains "$(cat "$T_TMP/body")" '"watching":true' "watching while an origin is allowed"
t_dash_stop
rm -f "$T_GH_DIR/search.rc"
# a search cut at its limit may have hidden an allowed PR: the poll says so
t_gh_search "$(node -e 'console.log(JSON.stringify(Array.from({length:1000},(_,i)=>({number:i+1,url:"u",title:"t",repository:{nameWithOwner:"owner-z/r"}}))))')"
service_start
api "http://127.0.0.1:$T_DASH_PORT/api/review-origins" >/dev/null
assert_contains "$(cat "$T_TMP/body")" 'search hit its limit' "a search that returned its limit is reported in the poll status"
t_dash_stop
printf 'github:\n  review_model: ""\n' > "$T_HOME/.config/wt/config.yaml"
service_start
api "http://127.0.0.1:$T_DASH_PORT/api/review-origins" >/dev/null
assert_contains "$(cat "$T_TMP/body")" '"enabled":true,"watching":false' "enabled but not watching while nothing is allowed (a poll asks GitHub nothing)"
t_dash_stop
t_end

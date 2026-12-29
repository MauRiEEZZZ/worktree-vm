#!/usr/bin/env bash
# parse-review-origins.sh — read github.review_origins from the config, strictly.
#
# The generic flattener (parse-yaml.sh) reads some lines a person did not mean (a quoted
# key keeps its quotes, an odd indent is rounded, an inline list becomes keys "0", "1", an
# empty value vanishes). For most settings that costs a setting; here it costs a DENY, and
# an allow-list that silently drops a deny follows exactly what it was told not to. So this
# is the one place that reads the block, with one grammar, and refuses what it does not
# recognise instead of guessing:
#
#   github:
#     review_origins:            # exactly 2 spaces, no quotes; "{}" or nothing after the colon
#       owner-a: allow           # exactly 4 spaces: owner or owner/repo, then allow or deny
#       owner-a/some-repo: deny
#
# A KEY that looks like review_origins (any case, '-' or '_', any suffix) anywhere else is
# an error: misspelt (review_origin, review-origins), misplaced (top level, under another
# key) or quoted. Values are not looked at, so a task template that mentions the word is fine.
# A value other than allow/deny, or none, is a deny with a warning.
#
# Output, one record per line (tab-separated): O origin state | W warning | E error.
wt_review_origins_scan() {
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function unq(s)  { s = trim(s); gsub(/^["\047]|["\047]$/, "", s); return s }
    function isro(k) { k = unq(k); sub(/^- +/, "", k); k = tolower(unq(k)); gsub(/-/, "_", k); return k ~ /^review_origin/ }
    function isro_in(v) { v = tolower(v); gsub(/-/, "_", v); return v ~ /review_origin/ }    # an inline value that carries the key
    function bad(msg) { print "E\t" msg; failed = 1 }
    function parse(raw,    line) {            # sets ind, ws, body, key, val, listitem; 0 for a blank/comment line
      line = raw; sub(/\r$/, "", line); sub(/[ \t]#.*$/, "", line)
      if (line ~ /^[ \t]*(#.*)?$/) return 0
      match(line, /^[ \t]*/); ind = RLENGTH; ws = substr(line, 1, ind); body = substr(line, ind + 1)
      listitem = (body ~ /^- /)
      ci = index(body, ":"); key = ""; val = ""
      if (ci > 0) { key = substr(body, 1, ci - 1); val = trim(substr(body, ci + 1)) }
      return 1
    }
    NR == FNR { if (parse($0) && ci > 0 && isro(key)) ro = 1; next }      # pass 1: is review_origins in play at all?
    {
      if (!parse($0)) next
      raw = $0; sub(/\r$/, "", raw)
      if (ind == 0 && !listitem) {
        top = trim(key); inb = 0
        if (top == "github" && isro_in(val)) bad("github: written inline with review_origins in it; write review_origins as a block under github")
      }
      if (ro && top == "github" && (ws ~ /\t/ || ind % 2)) { bad("github: indent with 2 spaces per level (no tabs) when review_origins is used, not [" raw "]"); next }
      # the keys under repos and clone_paths are names a person chooses; one that looks like the setting is just a name
      if ((top == "repos" || top == "clone_paths") && ind == 2) next
      if (inb == 1 && ind == 4 && !listitem && ci > 0) {
        o = unq(key)
        if (o !~ /^[A-Za-z0-9][A-Za-z0-9_-]*(\/[A-Za-z0-9._-]+)?$/) { bad("github.review_origins." o ": not an owner or owner/repo"); next }
        if (val !~ /^[A-Za-z0-9_-]*$/) { bad("unsupported line [" raw "]: the value of an origin is allow or deny"); next }
        s = tolower(val)
        if (s == "allow" || s == "deny") print "O\t" o "\t" s
        else { print "W\tgithub.review_origins." o (val == "" ? " has no value, treated as deny" : ": [" val "] is not allow or deny, treated as deny"); print "O\t" o "\tdeny" }
        next
      }
      if (ci > 0 && isro(key)) {
        if (top == "github" && ind == 2 && !listitem && trim(key) == "review_origins") {
          if (val != "" && val != "{}") { bad("github.review_origins must be a block map (one owner: allow|deny per line), not [" val "]"); next }
          inb = (val == "" ? 1 : 2); next              # 2: "{}" , nothing may be indented under it
        }
        bad("unsupported key [" trim(key) "]: review_origins must be written exactly so, without quotes, under github with 2 spaces"); next
      }
      # Something that is not an entry but reads like one: an allow or deny outside the block (a
      # deny at the wrong indent, after a sibling key, at column 0) would be ignored and the
      # repository it was meant to exclude followed. A key like a misspelling of the setting too.
      if (ci > 0 && (top == "github" || ind == 0)) {
        v = tolower(val)
        if (v == "allow" || v == "deny") { bad("unsupported line [" raw "]: an allow or deny outside review_origins (indent it 4 spaces under review_origins:)"); next }
        if ((ind == 0 || (top == "github" && ind == 2)) && unq(key) ~ /\//) { bad("unsupported line [" raw "]: an owner/repo as a setting; it belongs under github: review_origins:"); next }
        if (top == "github" && ind == 2) { k2 = tolower(unq(key)); gsub(/[-_ ]/, "", k2); if (k2 ~ /origin/ && trim(key) != "review_origins") { bad("unsupported key [" trim(key) "]: review_origins must be written exactly so"); next } }
      }
      if (ci == 0 && isro(body)) { bad("unsupported line [" raw "]: review_origins needs its colon"); next }
      if (inb && listitem && ind <= 2) { bad("unsupported line [" raw "]: a list is not a map; write one owner[/repo]: allow|deny per line, 4 spaces under review_origins"); next }
      if (!inb) next
      if (ind <= 2) { inb = 0; next }                                  # a sibling key ends the block
      if (inb == 2) { bad("unsupported line [" raw "]: review_origins is {} but entries are indented under it; write the block form"); next }
      bad("unsupported line [" raw "]: write one owner[/repo]: allow|deny per line, 4 spaces under review_origins")
    }
  ' "$1" "$1"
}

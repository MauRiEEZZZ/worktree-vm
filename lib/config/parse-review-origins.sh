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
    function unq(s)  { s = trim(s); if (length(s) >= 2 && ((s ~ /^".*"$/) || (s ~ /^\047.*\047$/))) s = substr(s, 2, length(s) - 2); return s }   # a matching pair only
    function strip(line,   i, c, q, out) {       # drop a trailing comment, but not a # inside quotes
      q = ""; out = ""
      for (i = 1; i <= length(line); i++) {
        c = substr(line, i, 1)
        if (q != "") { out = out c; if (c == q) q = ""; continue }
        if (c == "\"" || c == "\047") { q = c; out = out c; continue }
        if (c == "#" && (i == 1 || substr(line, i - 1, 1) ~ /[ \t]/)) break
        out = out c
      }
      return out
    }
    function isro(k) { k = unq(k); sub(/^- +/, "", k); sub(/^github\./, "", k); k = tolower(unq(k)); gsub(/-/, "_", k); return k ~ /^review_origin/ }
    function isro_in(v) { v = tolower(v); gsub(/-/, "_", v); return v ~ /review_origin[a-z_]*["\047]?[ \t]*:/ }    # an inline value that carries the KEY (a list item that merely mentions the word is a value)
    function norm(k) { k = unq(k); sub(/^- +/, "", k); sub(/^github\./, "", k); k = tolower(unq(k)); gsub(/[-_ ]/, "", k); return k }
    function known(k) { k = unq(k); return k == "review_owner" || k == "review_origins" || k == "review_model" || k == "review_codex_model" || k == "copilot_reviewer" }
    function nearmiss(k,  n) { n = norm(k); return !known(k) && (n ~ /review.*origins?$/ || n ~ /review.*orgins?$/ || n ~ /^reviewor/) }
    function bad(msg) { print "E\t" msg }
    function parse(raw,    line) {            # sets ind, ws, body, key, val, listitem; 0 for a blank/comment line
      line = raw; sub(/\r$/, "", line); line = strip(line)
      if (line ~ /^[ \t]*(#.*)?$/) return 0
      match(line, /^[ \t]*/); ind = RLENGTH; ws = substr(line, 1, ind); body = substr(line, ind + 1)
      listitem = (body ~ /^- /)
      ci = index(body, ":"); key = ""; val = ""
      if (ci > 0) { key = substr(body, 1, ci - 1); val = trim(substr(body, ci + 1)) }
      return 1
    }
    # pass 1: is review_origins (or something that looks like it) in play at all? A key that opens a
    # map under github and is not a known setting counts: it may be a misspelt header.
    NR == FNR {
      if (!parse($0)) next
      if (ind == 0 && !listitem) top1 = trim(key)
      if ((top1 == "repos" || top1 == "clone_paths") && ind == 2 && val != "") next
      if (ci > 0 && (isro(key) || ((ind == 0 || (top1 == "github" && ind == 2)) && nearmiss(key)) || (top1 == "github" && ind == 2 && !known(key) && val == ""))) ro = 1
      next
    }
    {
      if (!parse($0)) next
      raw = $0; sub(/\r$/, "", raw)
      wasSeen = seen; if (raw !~ /^(---|\.\.\.)[ \t]*$/) seen = 1          # a leading --- is a normal first line, one after content is a second document
      if (ind == 0 && !listitem) {
        top = trim(key); inb = 0
        if (top == "github" && val ~ /^[\[{]/) { bad("github: written as a flow map or list; write it as a block (one setting per line, 2 spaces)"); next }
        if (top == "github" && isro_in(val)) bad("github: written inline with review_origins in it; write review_origins as a block under github")
      }
      if (ro && top == "github" && (ws ~ /\t/ || ind % 2)) { bad("github: indent with 2 spaces per level (no tabs) when review_origins is used, not [" raw "]"); next }
      # A flow value ({...} or [...]) that holds review_origins, or an owner/repo with allow or deny, is an inline
      # map or list with a deny in it: wherever it is (a repos alias, another section, an unknown github key) it
      # would be dropped. Quoted strings such as a task template are not flow values.
      if (ci > 0 && val ~ /^[\[{]/ && (isro_in(val) || tolower(val) ~ /[a-z0-9][a-z0-9_-]*\/[a-z0-9._-]+["\047]?[ \t]*:[ \t]*["\047]?(allow|deny)/)) { bad("unsupported line [" raw "]: an inline map or list that holds an origin entry or review_origins; write review_origins as a block under github (review_origins must be a block map)"); next }
      # the keys under repos and clone_paths are names a person chooses; one that looks like the setting is just a name
      if ((top == "repos" || top == "clone_paths") && ind == 2 && val != "") {
        if (ci > 0 && (unq(key) ~ /\// || tolower(unq(val)) == "allow" || tolower(unq(val)) == "deny")) bad("unsupported line [" raw "]: an owner/repo or an allow/deny under " top ": it belongs under github: review_origins")
        next
      }
      if (inb == 1 && ind == 4 && !listitem && ci > 0) {
        o = unq(key)
        if (o !~ /^[A-Za-z0-9][A-Za-z0-9_-]*(\/[A-Za-z0-9._-]+)?$/) { bad("github.review_origins." o ": not an owner or owner/repo"); next }
        val = unq(val)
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
      # Once review_origins (or something that looks like it) is in the file, github is read
      # strictly: only the known settings at 2 spaces and the entries inside the block. Every
      # other line is refused, because a deny that lands anywhere else is dropped and the
      # repository it excluded is followed. (A file without it is none of this parser business,
      # except for a key that is plainly a misspelling of it.)
      # The general rule, in any section and whether or not review_origins is in the file: a line
      # shaped like an origin entry (an owner/repo key with allow or deny) that is not an entry
      # inside the block, and a top-level `name: deny`, is a misplaced deny. (docs/a.md: yes and
      # default_base_branch: allow are not shaped like that.)
      k0 = unq(key); sub(/^- +/, "", k0); k0 = unq(k0)          # a list item carries its dash with the key
      if (ci > 0 && k0 ~ /^[A-Za-z0-9][A-Za-z0-9_-]*\/[A-Za-z0-9._-]+$/ && tolower(unq(val)) ~ /^(allow|deny)$/) { bad("unsupported line [" raw "]: an origin entry outside github: review_origins"); next }
      if (ci > 0 && ind == 0 && tolower(unq(val)) == "deny") { bad("unsupported line [" raw "]: a deny as a top-level setting; origins belong under github: review_origins"); next }
      if (top == "github" && ci > 0 && ind >= 2 && !(inb == 1 && ind == 4) && unq(key) ~ /^[A-Za-z0-9][A-Za-z0-9_-]*\/[A-Za-z0-9._-]+$/) { bad("unsupported line [" raw "]: an owner/repo as a setting name under github, at any indentation; origins belong in review_origins"); next }
      # (always, strict mode or not: a setting that is not known and is shaped like an origin or a deny)
      if (top == "github" && ci > 0 && ind >= 1 && ind != 2 && !(inb == 1 && ind == 4) && tolower(unq(val)) ~ /^(allow|deny)$/) { bad("unsupported line [" raw "]: an allow or deny outside review_origins entries"); next }
      if (top == "github" && ci > 0 && ind == 2 && !known(key) && (nearmiss(key) || val == "" || unq(key) ~ /\// || tolower(unq(key)) ~ /^(allow|deny)$/ || tolower(unq(val)) ~ /^(allow|deny)$/)) { bad("unsupported key [" trim(key) "] under github: the accepted settings are review_owner, review_origins, review_model, review_codex_model and copilot_reviewer (a key that opens a map, or that looks like an origin, a deny or a misspelling of review_origins, is refused so that a deny is never dropped silently)"); next }
      if (ro) {
        if (top == "github" && ind >= 2 && !(inb == 1 && ind == 4) && !(ind == 2 && !listitem && ci > 0 && known(key))) {
          bad("unsupported line [" raw "]: under github only the known settings (review_owner, review_origins, review_model, review_codex_model, copilot_reviewer) and the entries under review_origins are accepted when review_origins is used"); next
        }
        if (ind == 0 && ci > 0 && unq(key) ~ /\//) { bad("unsupported line [" raw "]: an owner/repo as a setting name; it belongs under github: review_origins"); next }
        if (wasSeen && raw ~ /^(---|\.\.\.)[ \t]*$/) { bad("unsupported line [" raw "]: several YAML documents; review_origins is read from the first only"); next }
      }
      if (ci == 0 && !listitem && isro(body)) { bad("unsupported line [" raw "]: review_origins needs its colon"); next }
      if (inb && listitem && ind <= 2) { bad("unsupported line [" raw "]: a list is not a map; write one owner[/repo]: allow|deny per line, 4 spaces under review_origins"); next }
      if (!inb) next
      if (ind <= 2) { inb = 0; next }                                  # a sibling key ends the block
      if (inb == 2) { bad("unsupported line [" raw "]: review_origins is {} but entries are indented under it; write the block form"); next }
      bad("unsupported line [" raw "]: write one owner[/repo]: allow|deny per line, 4 spaces under review_origins")
    }
  ' "$1" "$1"
}

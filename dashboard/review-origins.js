'use strict';
// Which pull-request origins the PR-review watcher follows.
//
// An origin is `owner` or `owner/repo`; each is allowed or denied. The most specific
// entry that matches a repository wins (`owner/repo` beats `owner`). A repository that
// matches no entry is NOT followed: the list is an allow-list, so a new organisation or
// repository that starts requesting reviews starts nothing until somebody adds it.
//
// Names are case-insensitive on GitHub, so every name here is lower-cased.
// Pure functions, no I/O: server.js reads the config and the toggle file and calls these.

const OWNER = /^[a-z0-9](?:[a-z0-9_-]*)$/;   // '_' for Enterprise Managed User accounts (name_shortcode)
const REPO = /^[a-z0-9._-]+$/;
const STATES = ['allow', 'deny'];

// 'owner' or 'owner/repo' -> the normalised form, or null.
function validOrigin(s) {
  if (typeof s !== 'string') return null;
  const o = s.trim().toLowerCase();
  const parts = o.split('/');
  if (parts.length > 2 || !OWNER.test(parts[0])) return null;
  if (parts.length === 2 && !REPO.test(parts[1])) return null;
  return o;
}

// PR_REVIEW_ORIGINS ("owner-a=allow,owner-a/x=deny") plus the older single
// PR_REVIEW_OWNER, which counts as one allow entry unless an explicit entry already
// names that origin. Returns { rules: Map(origin -> state), problems: [string] };
// an entry with no readable origin is dropped and reported; one whose origin is readable
// but whose state is not is a deny (see below), never a guess in the permissive direction.
function parseRules(envValue, reviewOwner) {
  const rules = new Map(), problems = [];
  let unreadable = false;   // an entry whose ORIGIN cannot be read may have been a deny: the caller must not run on the rest
  for (const raw of String(envValue || '').split(',').map(x => x.trim()).filter(Boolean)) {
    const i = raw.indexOf('=');          // names cannot contain '=', so the first one splits: "owner-a/x==deny" is an unreadable state, not an unreadable origin
    const origin = validOrigin(i < 0 ? raw : raw.slice(0, i));   // "owner-a/x" alone is an entry without a state
    const state = i < 0 ? '' : raw.slice(i + 1).trim().toLowerCase();
    if (!origin) { problems.push(`review origin ${JSON.stringify(raw)} cannot be read: expected owner[/repo]=allow|deny`); unreadable = true; continue; }
    // A state that cannot be read is a DENY, not a missing line: dropping "owner-a/x=denied"
    // would leave owner-a's allow covering the very repository somebody meant to exclude.
    if (!STATES.includes(state)) { problems.push(`review origin ${JSON.stringify(raw)}: state is not allow or deny, treated as deny`); rules.set(origin, 'deny'); continue; }
    if (rules.get(origin) === 'deny') continue;   // the same origin spelt twice: the deny wins
    rules.set(origin, state);
  }
  if (reviewOwner) {
    const o = validOrigin(reviewOwner);
    // review_owner is one org or user; an owner/repo there would override a deny on its owner
    if (!o || o.includes('/')) problems.push(`ignored review owner ${JSON.stringify(reviewOwner)}: it is one owner, not owner/repo (use review_origins for a repository)`);
    else if (!rules.has(o)) rules.set(o, 'allow');
  }
  return { rules, problems, unreadable };
}

// The rules in force: the config's, with the toggle file's entries replacing the same
// origin. Returns Map(origin -> { state, source: 'config' | 'toggle' }). The file is an
// overlay rather than a copy of the config, so a config edit still reaches every origin
// nobody has clicked.
function mergeToggles(configRules, toggles) {
  const eff = new Map();
  for (const [o, state] of configRules) eff.set(o, { state, source: 'config' });
  if (toggles && typeof toggles === 'object') {
    for (const [k, v] of Object.entries(toggles)) {
      const o = validOrigin(k);
      if (o && STATES.includes(v) && !(eff.get(o) && eff.get(o).source === 'toggle' && eff.get(o).state === 'deny')) eff.set(o, { state: v, source: 'toggle' });
    }
  }
  return eff;
}

// Is every entry of a toggle file one this module can read? A file with an entry it cannot
// read ("owner-a/x": "Deny") must not be half-applied: the entry was probably a deny, and
// ignoring it follows the repository. The caller treats a false like unreadable JSON.
function validToggles(toggles) {
  if (!toggles || typeof toggles !== 'object' || Array.isArray(toggles)) return false;
  return Object.entries(toggles).every(([k, v]) => validOrigin(k) !== null && STATES.includes(v));
}

// Is a repository ('owner/repo') followed? { allowed, rule } where rule is the entry
// that decided ('owner-a/x=deny') or null when nothing matched.
function matchOrigin(rules, full) {
  const f = validOrigin(full);
  if (!f || !f.includes('/')) return { allowed: false, rule: null };
  const state = o => { const v = rules.get(o); return v === undefined ? undefined : (typeof v === 'string' ? v : v.state); };
  for (const o of [f, f.split('/')[0]]) {
    const st = state(o);
    if (st) return { allowed: st === 'allow', rule: `${o}=${st}` };
  }
  return { allowed: false, rule: null };
}

module.exports = { validOrigin, parseRules, mergeToggles, validToggles, matchOrigin, STATES };

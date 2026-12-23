---
title: Users
auth: manager
search: false
query_params:
  - user
---

<div id="status" class="mg-status"></div>

<div class="mg-note mg-note-info">
<b>Two access domains, one set of accounts.</b> The users and groups below are
shared by both: <b>file management</b> &mdash; internal access through the manager
UI, the control API and AI connectors, governed by each account's capabilities
and per-file rights; and <b>site access</b> &mdash; external visitor / member
login on the published site. The same username or <code>@group</code> is the same
identity in both domains; only <em>where</em> it is granted differs.
</div>

<!-- SM1053: a partner's staged account import is reviewed and applied there. -->
<div class="mg-toolbar"><a class="mg-btn" href="/manager/accounts-import">Account import</a></div>

<div class="mg-card">
<div class="mg-card-header">
<span class="mg-card-title">User accounts</span>
</div>
<div class="mg-toolbar">
<label for="user-find">Find an account</label>
<input type="search" id="user-find" class="mg-inp" placeholder="part of a name" maxlength="100" autocomplete="off">
</div>
<div id="user-focus-note" class="mg-note mg-note-info" style="display:none;"></div>
<div id="user-list" class="mg-acc-list">
<div class="mg-empty" style="padding:0.75rem;">Loading...</div>
</div>
<div id="users-more" class="mg-toolbar" style="display:none;"></div>
</div>

<div class="mg-card">
<div class="mg-card-header"><span class="mg-card-title">Add user</span></div>
<div class="mg-card-body">
<div class="mg-field">
<label>Type</label>
<select id="new-type">
<option value="human">Human (interactive login)</option>
<option value="ai">AI / backend (token)</option>
</select>
</div>
<div class="mg-field">
<label>Username</label>
<input type="text" id="new-username" placeholder="username" autocomplete="off">
</div>
<div class="mg-field">
<label>Groups</label>
<div style="flex:1">
<div class="mg-tokens" id="new-group-tokens"></div>
<!-- SM305: a select, like every other place a principal is named. The options
     are filled by renderNewUserGroups() once the group list has loaded. -->
<div class="mg-tokens-pick"><select id="new-group-input" class="mg-inp mg-principal-pick" style="max-width:14rem"><option value="">add a group&hellip;</option></select> <button class="mg-btn mg-btn-sm mg-btn-primary" onclick="addNewUserGroupFromInput()">Add</button></div>
</div>
</div>
<div class="mg-field">
<label>Create under</label>
<select id="new-parent"><option value="">Managed by you</option></select>
</div>
<div class="mg-field">
<label></label>
<button class="mg-btn mg-btn-primary" onclick="addUser()">Add user</button>
</div>
</div>
</div>

<p class="mg-card-subtitle" style="margin:0.25rem 0.5rem;">
Manage <a href="/manager/groups">Groups</a> and <a href="/manager/sessions">Sessions &amp; keys</a>
on their own pages (under Access in the menu). You can still assign a user to
groups from each user's card below.
</p>

<!-- SM144: the full-width editor sheet. One consistent surface for editing ANY
     account, opened by a row's Configure button - the same size and position
     however deep the account sits in the tree. A coloured header names the
     account being configured. Click the backdrop or press Esc to close. -->
<div id="cfg-sheet" class="mg-sheet" hidden onclick="if(event.target===this)closeConfig()">
  <div class="mg-sheet-panel" role="dialog" aria-label="Account settings">
    <div class="mg-sheet-head">
      <span id="cfg-sheet-title" class="mg-sheet-title"></span>
      <button type="button" class="mg-sheet-close" onclick="closeConfig()" aria-label="Close settings">&times;</button>
    </div>
    <div class="mg-sheet-body" id="cfg-sheet-body"></div>
  </div>
</div>

<script>
var API = '/cgi-bin/lazysite-manager-api.pl';
var DAV_BASE = location.origin + '/dav';
var allGroups = {};   // {group: [members]}
var groupMeta = {};   // SM631: {group: {label, description, assignable}}
var uiGroups  = {};   // {group: true} - groups that grant the `ui` (manager) capability
var allUsers  = [];   // [username]
var groupLabels = {}; // {group: description-or-label} - for the add-user picker
var parentList = [];  // [username] - accounts that can own sub-users (create_sub_users)
// SM376: ONE OWNER for "does this account have a parent".
//
// This fallback was written out six times, and all six were wrong the same way.
// account-promote clears managed_by to the EMPTY STRING - a deliberate "no
// parent" - and created_by is immutable by design and never clears. In
// JavaScript "" is falsy, so `s.managed_by || s.created_by` reads a cleared
// parent as an absent one and re-parents the account to its creator forever.
//
// The visible result is an account that cannot be moved: the tree draws it
// under a creator that no longer manages it, while the "top level (no parent)"
// control is HIDDEN - correctly, by its own lights - because top_level is
// already true. So the operator sees a nested account and no way to un-nest it,
// which is exactly what it looks like when a control is missing.
//
// top_level is the ANSWER to this question, not a hint about it, so it wins.
function parentOfSettings(s) {
  s = s || {};
  if (s.top_level) return '';
  return s.managed_by || s.created_by || '';
}

var parentOf = {};    // {username: parent} - the managed_by/created_by hierarchy
var ME = '';          // the current operator's username (from whoami) - a valid owner
var amOperator = false; // SM194: is the current user a FULL operator (manage_users)? - gates the operator-only promote / scope-independent controls (the API enforces it regardless)
var channelServices = {};   // SM180: {channel: 0|1} - is each channel's SITE service enabled
var CAP_LABELS = {};        // SM1369 X2: labels of the capabilities the site's extensions declare (served)

// SM109 phase 2: route all status to the global toast.
function showStatus(msg, isError) {
  if (!msg) return;
  if (typeof mgToast === 'function') { mgToast(msg, isError ? 'error' : 'success'); return; }
  var el = document.getElementById('status');   // fallback if the global is absent
  if (el) { el.textContent = msg; el.className = 'mg-status' + (isError ? ' mg-status-error' : ' mg-status-success'); }
}

function escHtml(s) {
  return (s == null ? '' : String(s))
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

function apiCall(body) {
  return fetch(API + '?action=users', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body)
  }).then(function(r) { return window.mgJson(r); });
}

// Load users + their settings + groups in ONE request (users-page), then render.
// Was three separate CGI calls (users-detail + group-settings-get + whoami) -
// each a Perl cold start on a plain-CGI host; folding them cuts page-load latency.
// SM103: recent-change markers - a dot on an account changed within the window.
var recentChanges = {};
function recentDot(key) {
  var c = recentChanges[key];
  if (!c) return '';
  var when = c.ts ? new Date(c.ts).toLocaleString() : '';
  var title = 'Changed ' + when + (c.user ? ' by ' + c.user : '')
            + (c.action ? ' (' + c.action + ')' : '');
  return ' <span class="mg-recent-dot" title="' + escHtml(title) + '" aria-label="'
       + escHtml(title) + '" style="display:inline-block;width:8px;height:8px;'
       + 'border-radius:50%;background:var(--mg-accent,#3a7bd5);vertical-align:middle;"></span>';
}

// n919 (SM1361): the accounts come a page at a time (users-page takes `limit`
// and `cursor`; the reply carries `next_cursor` and `total`). usersLoaded holds
// the accounts shown so far; "Show more accounts" adds the next page. A reload
// after a change asks for as many as are already shown, so an account being
// edited does not fall off the list.
var USERS_PAGE = 50;
var usersLoaded = [];
var usersNext = '';
var usersNextFind = '';   // SM1637: the find text usersNext was issued for; a cursor goes only with it
var usersDrawnFind = '';  // the find text of the rows on screen (null: none are)
var usersTotal = 0;

// SM1637: the find box asks the server (users-page takes `find`: the accounts
// whose name contains the text); the list is those matches and "Show more
// accounts" pages within them. usersFindSeq drops the answer to a text typed
// over since. usersPinned is the account a ?user= link named when it was not in
// the loaded part: asked for by name (`user`) and drawn at the top of the list;
// usersPinTried is the name already asked for, so it is asked once.
var USERS_FIND_PAUSE = 300;
var usersFind = '';
var usersFindSeq = 0;
var usersFindTimer = null;
var usersPinned = null;
var usersPinTried = '';

// The rows drawn: the pinned account first, unless the loaded part holds it.
function withPinned(rows) {
  if (!usersPinned) return rows;
  var held = rows.some(function(r) { return r.user === usersPinned.user; });
  return held ? rows : [usersPinned].concat(rows);
}

// SM1646: an account is held once. The rows of an answer are merged into the held
// ones by account name: a name already held keeps its place and takes the fresh
// row, a new name goes to the end. `added` counts the new names, so a page that
// brings none can be told from one that does.
function mergeRows(base, more) {
  var at = Object.create(null), out = [], added = 0;
  base.forEach(function(r) { if (!(r.user in at)) { at[r.user] = out.length; out.push(r); } });
  more.forEach(function(r) {
    if (r.user in at) { out[at[r.user]] = r; return; }
    at[r.user] = out.length; out.push(r); added++;
  });
  return { rows: out, added: added };
}

// SM1646: one load at a time asks for the next page. usersBusyId is the load in
// flight (0: none); a click on "Show more accounts" while one is out asks for
// nothing, so the same cursor is never sent twice. A load that starts a list again
// (no cursor: the first one, a reload, a new find text) always goes, and the
// answers of any older one are dropped by usersFindSeq.
var usersLoadId = 0;
var usersBusyId = 0;

// One plain line above the list (empty text hides it). textContent: a name in it is text.
function showUserNote(text) {
  var el = document.getElementById('user-focus-note');
  if (!el) return;
  el.textContent = text || '';
  el.style.display = text ? '' : 'none';
}

function onUserFindInput() {
  clearTimeout(usersFindTimer);
  usersFindTimer = setTimeout(function() {
    var box = document.getElementById('user-find');
    var text = box ? box.value.trim() : '';
    if (text === usersFind) return;
    usersFind = text;
    // The text changed: an answer still on its way for the old text is dropped
    // (the counter), the old cursor and pinned account go, and "Show more" is
    // hidden until the new answer is drawn.
    usersFindSeq++;
    usersLoaded = []; usersNext = ''; usersNextFind = ''; usersTotal = 0;
    usersPinned = null; usersPinTried = '';
    showUserNote('');
    renderUsersMore();
    loadUsers();
  }, USERS_FIND_PAUSE);
}

function renderUsersMore() {
  var box = document.getElementById('users-more');
  if (!box) return;
  box.textContent = '';
  if (!usersNext || usersNextFind !== usersFind) { box.style.display = 'none'; return; }
  var note = document.createElement('span');
  note.className = 'mg-muted';
  note.textContent = 'Showing ' + usersLoaded.length + ' of ' + usersTotal + ' accounts. ';
  var btn = document.createElement('button');
  btn.type = 'button';
  btn.className = 'mg-btn';
  btn.textContent = 'Show more accounts';
  btn.addEventListener('click', function() { if (usersNextFind === usersFind) loadUsers(usersNext); });
  box.appendChild(note);
  box.appendChild(btn);
  box.style.display = '';
}

function loadUsers(cursor) {
  if (cursor && usersBusyId) return;   // SM1646: a load is already out: the next page is not asked for twice
  var myId = ++usersLoadId;
  usersBusyId = myId;
  function loadDone() { if (usersBusyId === myId) usersBusyId = 0; }
  // SM180: load which channel services are enabled site-wide, so the per-user
  // capability grid can flag a granted channel whose service is OFF as dormant.
  // Fires in parallel; resolves well before a grid is opened on demand.
  // SM1369 X2 (H-7): and the labels of the capabilities the site's extensions
  // declare, which PERM_LABELS (core's list, t/lint/19) does not carry.
  fetch(API + '?action=channel-services').then(function(r) { return window.mgJson(r); })
    .then(function(d) { channelServices = (d.ok && d.services) || {}; CAP_LABELS = (d.ok && d.labels) || {}; },
          function() { channelServices = {}; });
  // recent-changes is a TOP-LEVEL api action (as the Files page calls it) -
  // not a users sub-action; tunnelling it through action=users made the
  // sub-dispatcher reject it (field report: audit noise
  // "user-recent-changes ... Unknown action: recent-changes").
  fetch(API + '?action=recent-changes').then(function(r) { return window.mgJson(r); }).then(
    function(rc) { recentChanges = (rc && rc.ok && rc.changes) || {}; },
    function()   { recentChanges = {}; }
  ).then(function() {
  // SM1637: a cursor is sent only with the find text it was issued for.
  if (cursor && usersNextFind !== usersFind) { loadDone(); return; }
  var ask = { action: 'users-page', limit: cursor ? USERS_PAGE : Math.min(500, Math.max(USERS_PAGE, usersLoaded.length)) };
  if (cursor) ask.cursor = cursor;
  var sentFind = usersFind;
  if (sentFind) ask.find = sentFind;
  if (!cursor) { usersPinned = null; usersPinTried = ''; showUserNote(''); }   // a reload asks again, so the pinned row is fresh
  var seq = ++usersFindSeq;
  // A request that fails leaves no rows of an older text under this one: the
  // list area says so, in one line of text.
  function listFailed(msg) {
    loadDone();
    showStatus(msg, true);
    if (cursor || usersDrawnFind === sentFind) return;   // the rows shown are for this text: they stay
    usersDrawnFind = null;
    usersLoaded = []; usersNext = ''; usersNextFind = ''; usersTotal = 0; rowsByUser = {};
    document.getElementById('user-list').innerHTML = '<div class="mg-note mg-note-warn">' + escHtml(msg) + '</div>';
    renderUsersMore();
  }
  apiCall(ask).then(function(d) {
    loadDone();
    if (seq !== usersFindSeq) return;   // a later request (another load or text) has the say: this answer is dropped
    if (!d.ok) { listFailed(d.error || 'Failed to load users.'); return; }
    // SM906 remainder: the group store could not be READ, which is not the same
    // as a site with no group settings - and the page cannot tell the difference
    // from the view alone. Untreated, this is what the field reported: every
    // group listed under its technical name, and the backend groups offered in
    // the picker, both looking like decisions somebody had made.
    if (d.store_unreadable) {
      showStatus('Group names and roles cannot be read: lazysite/auth/groups-settings.json '
        + 'is not readable by the web server, so the names below are the internal ones and '
        + 'no group can be offered as a role. Run `lazysite check --fix` on the host.', true);
    }
    if (d.partner || d.me) ME = d.partner || d.me;
    // Groups: {group: members}, plus the add-user picker's purpose labels.
    var g = {};
    uiGroups = {};
    amOperator = false;
    if (d.groups) Object.keys(d.groups).forEach(function(name) {
      var info = d.groups[name] || {};
      g[name] = info.members || [];
      // Track which groups grant `ui` (manager/web-login access) so a group
      // change that would remove an account's last one can warn before it commits.
      if (info.caps && info.caps.ui) uiGroups[name] = true;
      // SM194: am I a full operator? - true if I'm in any group granting manage_users
      // (the same caps the payload already carries). Gates the operator-only controls.
      if (ME && info.caps && info.caps.manage_users && (info.members || []).indexOf(ME) !== -1) {
        amOperator = true;
      }
      groupLabels[name] = info.description
        || (info.label && info.label !== name ? info.label : '');
      // SM631: keep the three facts apart. groupLabels is "something to show
      // beside the name" and collapses label into description when one is
      // missing; the picker needs the LABEL as the visible text and the
      // DESCRIPTION as the tooltip, and needs to know which groups may be
      // assigned at all.
      groupMeta[name] = {
        label: (info.label && info.label !== name) ? info.label : name,
        description: info.description || '',
        assignable: info.assignable !== false
      };
    });
    var rows = (d.users || []).filter(function(r) { return r && r.user != null; });
    // SM1646: merged by account name, so no account is held twice whatever the server
    // answered. The list ends where the answer has no next_cursor, brings no account
    // not already held, or names the cursor it was asked with: the page never asks
    // again with the same cursor.
    var merged = mergeRows(cursor ? usersLoaded : [], rows);
    rows = merged.rows;
    usersLoaded = rows;
    usersNext = ( d.next_cursor && d.next_cursor !== cursor && ( !cursor || merged.added ) ) ? d.next_cursor : '';
    usersNextFind = sentFind;
    usersDrawnFind = sentFind;
    usersTotal = Math.max( d.total || 0, rows.length );
    rows = withPinned(rows);
    allGroups = g;
    allUsers = rows.map(function(r) { return r.user; });
    parentOf = {};
    rows.forEach(function(r) {
      parentOf[r.user] = parentOfSettings(r.settings);
    });
    // SM800: the fourth state travels with the answer.
    if (typeof d.store_readable !== 'undefined') { STORE_READABLE = d.store_readable; }
    renderUsers(rows);
    renderUsersMore();
    if (cursor) showStatus('More accounts loaded: ' + rows.length + ' of ' + usersTotal + ' shown.');
    parentList = rows.filter(function(r) { return r.settings && r.settings.create_sub_users; })
                     .map(function(r) { return r.user; }).sort();
    populateAddUserGroups();
    populateAddUserParents();
  }).catch(function(e) { loadDone(); if (seq === usersFindSeq) listFailed('Failed to load users: ' + e.message); });
  }, function() { loadDone(); });
}

var PERM_LABELS = {
  ui: 'Manager UI', webdav: 'WebDAV', api: 'API', mcp: 'MCP',
  manage_content: 'Content', write_content: 'Content files where a rule names you (no manager)', manage_nav: 'Navigation', manage_forms: 'Forms',
  publish_copies: 'Publish page copies',
  manage_themes: 'Themes', manage_layouts: 'Layouts', manage_data: 'Data tables', write_data: 'Data rows (named tables only)', manage_briefs: 'Authoring briefs',
  run_jobs: 'Run scheduled jobs',
  housekeeping: 'Housekeeping (recoverable)', purge: 'Purge (irreversible)',
  audit_switch: 'Audit trail switch',
  maintenance_access: 'Access during maintenance',
  manage_domains: 'Domains & site packages', manage_config: 'Config + extensions',
  manage_services: 'Services (WebDAV/MCP/OAuth switches)',
  manage_connectors: 'Connectors',
  manage_notifications: 'Notification rules',
  manage_users: 'Users & groups', analytics: 'Analytics', audit: 'Audit trail',
  notifications: 'Notifications',
  read_submissions: 'Read submissions',
  delete_submissions: 'Delete any submission',
  approve_accounts: 'Approve account requests',
  create_sub_users: 'Create sub-users', delegate_sub_user_creation: 'Delegate sub-users'
};

// (Re)load the read-only channel x capability grid for a user. Fetches fresh
// every time the panel opens - so changes made on the Groups page show up
// without a full reload - and on demand via the Recheck button. `det` is the
// <details> element from ontoggle (absent when called from Recheck).
function loadPermGrid(user, det) {
  if (det && !det.open) return;   // ontoggle also fires on close
  var box = document.getElementById('permgrid-' + user);
  if (!box) return;
  box.innerHTML = '<span class="mg-muted">Checking&hellip;</span>';
  apiCall({ action: 'permissions-grid', username: user }).then(function(d) {
    if (!d.ok) { box.textContent = d.error || 'Failed to load.'; return; }
    box.innerHTML = renderPermGrid(d, user);
  }).catch(function(e) { box.textContent = 'Error: ' + e.message; });
}

function renderPermGrid(d, user) {
  var chans = d.channels || [], acts = d.actions || [], gb = d.granted_by || {};
  var surf = d.surface || {};   // SM197: cap -> { channel: 1 } where the cap has a real surface
  var lbl = function(k) { return PERM_LABELS[k] || CAP_LABELS[k] || k; };
  var by  = function(cap) { return (gb[cap] && gb[cap].length) ? gb[cap] : null; };
  var recheck = '<button class="mg-btn mg-btn-sm" style="margin-bottom:0.4rem" '
    + 'onclick="loadPermGrid(\'' + escHtml(user) + '\')">Recheck</button>';
  if (!d.groups || !d.groups.length) return recheck + '<p class="mg-empty">In no groups, so no capabilities.</p>';
  var h = recheck + '<table class="audit-table" style="font-size:12px"><thead><tr><th>Capability \\ Channel</th>';
  chans.forEach(function(c) {
    // SM180: a channel the user HAS but whose site service is off is dormant.
    var dormant = by(c) && channelServices[c] === 0;
    var warn = dormant ? ' <span class="mg-cap-dormant" title="The ' + escHtml(lbl(c))
      + ' service is switched OFF site-wide — this channel is granted but inert until an '
      + 'admin enables it in Settings → Services.">&#9888;</span>' : '';
    var title = by(c) ? (dormant ? 'granted, but the service is OFF site-wide' : 'granted by: ' + by(c).map(mgGroupLabel).join(', ')) : 'not granted';
    h += '<th style="text-align:center" title="' + escHtml(title) + '">' + escHtml(lbl(c)) + warn + '</th>';
  });
  h += '</tr></thead><tbody>';
  // SM758: the same categories as the Groups page, served from the same
  // registry entry, alphabetised by label within. A section row spans the
  // table; an action the served sections do not name draws under "Other".
  var byLabel = function(list) { return list.slice().sort(function(x, y) { return lbl(x).localeCompare(lbl(y)); }); };
  var actionRow = function(a) {
    var h = '<tr><td title="' + (by(a) ? 'granted by: ' + by(a).map(mgGroupLabel).join(', ') : 'not granted') + '">' + escHtml(lbl(a)) + '</td>';
    chans.forEach(function(c) {
      // SM197: a cell is a real "can do this here" only when the capability is
      // granted (by a group), the channel is held, AND the capability actually
      // has a surface on that channel. Granted-but-no-surface is shown distinctly
      // (a muted dash) rather than a green tick it never earned.
      var granted  = by(a) && by(c);
      var surfaced = !!(surf[a] && surf[a][c]);
      var by_tip = '';
      if (by(a)) by_tip += lbl(a) + ' via ' + by(a).map(mgGroupLabel).join(', ');
      if (by(c)) by_tip += (by_tip ? '; ' : '') + lbl(c) + ' via ' + by(c).map(mgGroupLabel).join(', ');
      var glyph, color, tip;
      if (granted && surfaced) { glyph = '✓'; color = '#1a7f37'; tip = by_tip; }
      else if (granted && !surfaced) {
        glyph = '–'; color = '#c9a227';
        tip = lbl(a) + ' has no ' + lbl(c) + ' surface — nothing to do through this channel'
            + (by_tip ? ' (' + by_tip + ')' : '');
      } else { glyph = '·'; color = '#ccc'; tip = by_tip || 'not granted'; }
      h += '<td style="text-align:center;color:' + color + '" title="'
        + escHtml(tip) + '">' + glyph + '</td>';
    });
    return h + '</tr>';
  };
  var placed = {}, sections = (d.sections || []).map(function(s) {
    var caps = s[1].filter(function(k) { return acts.indexOf(k) >= 0; });
    caps.forEach(function(k) { placed[k] = 1; });
    return [s[0], caps];
  });
  var rest = acts.filter(function(a) { return !placed[a]; });
  if (rest.length) sections.push(['Other', rest]);
  sections.forEach(function(s) {
    if (!s[1].length) return;
    h += '<tr><th colspan="' + (chans.length + 1) + '" class="mg-cap-section">' + escHtml(s[0]) + '</th></tr>';
    byLabel(s[1]).forEach(function(a) { h += actionRow(a); });
  });
  h += '</tbody></table>';
  h += '<p class="mg-muted" style="font-size:11px;margin-top:0.3rem">&#10003; = the capability is granted, '
    + 'the channel is held, and the capability has a real surface on that channel; &ndash; = granted and the '
    + 'channel is held, but this capability does nothing on that channel; &middot; = not granted. '
    + 'Hover a cell or header for the granting group(s). Groups: '
    + d.groups.map(function(g) { return escHtml(mgGroupLabel(g)); }).join(', ')
    + '. Manager-UI access is the <b>Manager UI</b> channel capability, granted through a group.</p>';
  return h;
}

// Every account below `u` in the managed_by hierarchy. Used to keep a user's
// own sub-tree (and itself) out of its "move under" targets - moving a parent
// under its own descendant would be a cycle (the server rejects it too).
function descendantsOf(u) {
  var kids = {};
  allUsers.forEach(function(x) {
    var p = parentOf[x] || '';
    (kids[p] = kids[p] || []).push(x);
  });
  var out = {}, stack = (kids[u] || []).slice();
  while (stack.length) {
    var v = stack.pop();
    if (out[v]) continue;
    out[v] = true;
    (kids[v] || []).forEach(function(w) { stack.push(w); });
  }
  return out;
}

function groupsForUser(user) {
  var out = [];
  Object.keys(allGroups).forEach(function(g) {
    var m = Array.isArray(allGroups[g]) ? allGroups[g] : [];
    if (m.indexOf(user) !== -1) out.push(g);
  });
  return out;
}

// One <details> accordion row per user, with sub-users nested under their parent
// (managed_by/created_by) so the tree expands as the hierarchy it is.
// SM800: null until an answer says otherwise - "nobody has told us" is not
// the same as "the store is fine", so the roster is drawn on a positive
// answer or on no answer at all, and withheld only on a negative one.
var STORE_READABLE = null;

function renderUsers(rows) {
  var list = document.getElementById('user-list');
  // SM800: "No users" is a statement about the site. When the account store
  // could not be READ the honest answer is a different one, and drawing the
  // empty roster sends an operator looking for missing accounts instead of for
  // a permissions fault.
  if (!rows.length && STORE_READABLE === false) {
    list.innerHTML = '<div class="mg-note mg-note-warn">The account store could not be read, '
      + 'so this is not an empty list of accounts &mdash; it is no answer. '
      + 'Check the permissions on <code>lazysite/auth</code>; the log names the file, '
      + 'the error and the unix user.</div>';
    rowsByUser = {}; closeConfig(); return;
  }
  if (!rows.length) {
    list.innerHTML = '<div class="mg-empty" style="padding:0.75rem;">'
      + (usersFind ? 'No account name contains &ldquo;' + escHtml(usersFind) + '&rdquo;' : 'No users') + '</div>';
    rowsByUser = {}; closeConfig(); return;
  }
  var byUser = {};
  rows.forEach(function(r) { byUser[r.user] = r; });
  rowsByUser = byUser;   // the editor sheet reads accounts by name from here
  var kids = {}, roots = [];
  rows.forEach(function(r) {
    var s = r.settings || {};
    var parent = parentOfSettings(s);
    if (parent && byUser[parent] && parent !== r.user) {
      (kids[parent] = kids[parent] || []).push(r);
    } else {
      roots.push(r);
    }
  });
  function byName(a, b) { return String(a.user || '').localeCompare(String(b.user || '')); }
  function node(row, parentName) {
    var ch = (kids[row.user] || []).sort(byName);
    var kidsHtml = ch.map(function(c) { return node(c, row.user); }).join('');
    return renderUserRow(row, kidsHtml, ch.length, parentName);
  }
  roots.sort(byName);
  // SM1637: the account a ?user= link asked for by name leads the list (stable sort keeps the rest in order)
  if (usersPinned) roots.sort(function(a, b) { return (b.user === usersPinned.user) - (a.user === usersPinned.user); });
  list.innerHTML = roots.map(function(r) { return node(r, ''); }).join('');
  focusUserFromUrl();
  // Keep an open editor in sync with the fresh data (a save reloads the tree),
  // or close it if its account is gone (deleted / renamed).
  if (currentConfigUser) {
    if (rowsByUser[currentConfigUser]) renderConfigSheet(currentConfigUser);
    else closeConfig();
  }
}

// Deep-link support: /manager/users?user=NAME opens that user's row and centres
// it (e.g. clicking a user in the audit log).
function focusUserFromUrl() {
  var m = location.search.match(/[?&]user=([^&]+)/);
  if (!m) return;
  var u;
  try { u = decodeURIComponent(m[1].replace(/\+/g, ' ')); } catch (e) { return; }   // a malformed %-sequence is no user
  var sel = (window.CSS && CSS.escape) ? CSS.escape(u) : u.replace(/"/g, '\\"');
  var el = document.querySelector('#user-list [data-user="' + sel + '"]');
  // SM1637: the account is not in the loaded part (or the find box leaves it
  // out): ask for it by name, once, and draw it at the top of the list. An
  // account that does not exist, or that this caller is not shown, gets one line.
  if (!el) {
    if (usersFind) return;   // while the find box holds a text the link's account is neither asked for nor pinned
    if (usersPinTried === u) return;
    usersPinTried = u;
    var seq = usersFindSeq;   // a later load or text has the say over this answer
    apiCall({ action: 'users-page', user: u }).then(function(d) {
      if (seq !== usersFindSeq) return;
      if (!d.ok) { showStatus(d.error || 'Failed to load the account.', true); return; }
      var row = (d.users || []).filter(function(r) { return r && r.user === u; })[0];
      if (!row) { showUserNote('No such account is shown: ' + u); return; }
      usersPinned = row;
      parentOf[u] = parentOfSettings(row.settings);
      if (allUsers.indexOf(u) === -1) allUsers.unshift(u);
      renderUsers(withPinned(usersLoaded));
    }).catch(function(e) { if (seq === usersFindSeq) showStatus('Failed to load the account: ' + e.message, true); });
    return;
  }
  // open every ancestor <details>, so a nested sub-user's row is visible
  for (var p = el.parentElement; p; p = p.parentElement) { if (p.tagName === 'DETAILS') p.open = true; }
  el.scrollIntoView({ block: 'center', behavior: 'smooth' });
  // A deep link lands you IN the target's editor, not just on its row.
  if (rowsByUser[u]) configureUser(u);
}

// Wrap a card section in a bounded box with a heading.
function sec(title, inner) {
  return '<div class="mg-box"><div class="mg-sec">' + title + '</div>' + inner + '</div>';
}

// SM144: the TREE ROW is for *selecting* an account. ONE line per account -
// name, role, lineage, and its Configure button, all visible at once (no
// expand-to-reveal step). Sub-users nest beneath as an indented tree; a parent
// row is a <details> so its sub-tree can be collapsed, but the row itself is
// always a single line. Editing opens in the full-width editor sheet
// (configureUser), which never nests - so the tree can go arbitrarily deep
// without the editor ever shrinking.
// SM1371 (ruling 122): the ROLES an account holds, and any capability it holds
// beyond them, on its row - from users-page's `roles` (Auth::Settings
// role_summary, the summary whoami reports). A grant beyond the roles is the
// over-grant that went unnoticed on real sites, so it is drawn, not hidden.
function rolesChip(r) {
  if (!r) return '';
  var h = '';
  (r.roles || []).forEach(function(x) {
    h += ' <span class="mg-tag mg-tag-auto" title="' + escHtml('Role ' + x.group + ': '
      + ((x.capabilities || []).map(function(c) { return PERM_LABELS[c] || CAP_LABELS[c] || c; }).join(', ') || 'grants nothing'))
      + '">' + escHtml(x.label || x.group) + '</span>';
  });
  var b = r.beyond || [];
  if (b.length) {
    h += ' <span class="mg-tag mg-tag-off" title="' + escHtml('Held beyond its roles: '
      + b.map(function(c) { return (PERM_LABELS[c] || CAP_LABELS[c] || c) + ' (' + c + ')'; }).join(', '))
      + '">+' + b.length + ' beyond role' + ((r.roles || []).length === 1 ? '' : 's') + '</span>';
  }
  return h;
}

function renderUserRow(row, kidsHtml, subCount, parentName) {
  var u = row.user, s = row.settings || {}, ue = escHtml(u);
  var disabled = !!s.disabled;
  var ui       = (s.ui === undefined || s.ui === null) ? true : !!s.ui;
  var roleTag  = ui ? '<span class="mg-tag mg-tag-human">human</span>'
                    : '<span class="mg-tag mg-tag-auto">AI</span>';
  // Sub-user count only ("(+3)"). A sub-user's parent is obvious from the nesting,
  // so it is not repeated on the row.
  var lineChip = (subCount > 0)
    ? '<span class="mg-subcount" title="' + subCount + ' sub-user' + (subCount > 1 ? 's' : '') + '">(+' + subCount + ')</span>'
    : '';
  var comment  = s.comment || '';
  var note     = comment ? '<span class="mg-acc-note">' + escHtml(comment) + '</span>' : '';
  var flags    = disabled ? '<span class="mg-tag mg-tag-off">disabled</span>' : '';
  if (s.expires_at && s.expires_at < Date.now() / 1000) flags += ' <span class="mg-tag mg-tag-off">expired</span>';
  var isSub    = !!parentName;

  // The single row. Clicking the NAME EXPANDS/collapses the row - the same as
  // the disclosure triangle - because it is a plain span inside the parent's
  // <summary> (a leaf has nothing to expand, so its name is inert). Opening the
  // editor is ONLY the Configure button; the name no longer doubles as it (field
  // report: name-opens-modal was confusing). Configure stopPropagation keeps its
  // click from also toggling a parent's subtree.
  // SM642: DISPLAY NAME (login). The login is never hidden from the person
  // administering access - they are deciding who may do what, and the name that
  // appears in the audit trail must be in front of them while they decide. An
  // account with no display name shows the login alone rather than an empty
  // bracket.
  var dn     = s.display_name || '';
  var nameEl = dn
    ? '<span class="mg-acc-name" title="' + escHtml(dn) + ' (' + ue + ')">'
      + escHtml(dn) + ' <span class="mg-muted">(' + ue + ')</span></span>'
    : '<span class="mg-acc-name" title="' + ue + '">' + ue + '</span>';
  var line =
    nameEl + recentDot(u) + roleTag + rolesChip(row.roles) + lineChip + note +
    '<span class="mg-acc-spacer"></span>' + flags +
    '<button type="button" class="mg-btn mg-btn-sm mg-configbtn" data-cfg="' + ue + '" ' +
    'onclick="event.stopPropagation();configureUser(\'' + ue + '\')">Edit</button>';

  if (kidsHtml) {
    // A parent: collapsible subtree (starts collapsed), row stays one line.
    return '<details class="mg-acc' + (isSub ? ' mg-sub' : '') + '" data-user="' + ue + '">' +
      '<summary class="mg-acc-line">' + line + '</summary>' +
      '<div class="mg-acc-kids">' + kidsHtml + '</div></details>';
  }
  // A leaf: a plain one-line row (no disclosure triangle).
  return '<div class="mg-acc mg-acc-leaf' + (isSub ? ' mg-sub' : '') + '" data-user="' + ue + '">' +
    '<div class="mg-acc-line">' + line + '</div></div>';
}

// Build the "move under" options in TREE ORDER, indented by depth, so the
// dropdown shows the hierarchy. Skips the moving account and its descendants
// (excl), which cannot become its own parent.
function orderedParentOptions(self, excl) {
  var kids = {};
  Object.keys(rowsByUser).forEach(function(x) {
    var s = (rowsByUser[x] || {}).settings || {};
    var p = parentOfSettings(s);
    (kids[p] = kids[p] || []).push(x);
  });
  function byName(a, b) { return a.localeCompare(b); }
  var out = '';
  (function walk(parent, depth) {
    (kids[parent] || []).sort(byName).forEach(function(x) {
      if (x !== self && !excl[x]) {
        var pad = '';
        for (var i = 0; i < depth; i++) pad += '   ';
        out += '<option value="' + escHtml(x) + '">' + pad + (depth ? '↳ ' : '') + escHtml(x) + '</option>';
      }
      walk(x, depth + 1);   // still descend, so a deep tree shows fully
    });
  })('', 0);
  return out;
}

// The one-line "who is this" for an account. A sub-user names its parent; a
// top-level account names its role and how many sub-users hang off it. subCount
// is passed from the tree; when omitted (the editor header) it is derived.
function lineageText(user, parentName, subCount) {
  if (parentName) return 'sub-user of ' + escHtml(parentName);
  var n = (typeof subCount === 'number') ? subCount : childCountOf(user);
  return n > 0 ? ('top-level account · ' + n + ' sub-user' + (n > 1 ? 's' : '')) : 'top-level account';
}

function childCountOf(user) {
  var n = 0;
  Object.keys(rowsByUser).forEach(function(x) {
    var r = rowsByUser[x], s = (r && r.settings) || {};
    if (parentOfSettings(s) === user) n++;
  });
  return n;
}

// The EDITOR CONTENT (configuring): every setting for ONE account. Rendered into
// the full-width sheet by renderConfigSheet - never inline in the tree, so its
// width is identical at any depth. Only one account's settings exist in the DOM
// at a time, so the per-field ids stay unique.
function accountSettingsHtml(row) {
  var u = row.user, s = row.settings || {}, ue = escHtml(u);
  var webdav   = !!s.webdav;
  var ui       = (s.ui === undefined || s.ui === null) ? true : !!s.ui;
  var mcp      = !!s.mcp;
  var api      = !!s.api;
  var disabled = !!s.disabled;
  // SM596: is this an account you would CONNECT an assistant as? The sheet
  // title already calls an account human or AI by `ui` alone, so that is the
  // distinction used here rather than a second, disagreeing one. A remote
  // channel also counts: an account holding api or mcp needs a token whatever
  // else it is, and the WebDAV block below points at this panel to get one.
  var connectable = (!ui || mcp || api);
  var scopes   = Array.isArray(s.dav_scopes) ? s.dav_scopes : [];   // SM155: group-derived
  var scope    = scopes.length === 1 ? scopes[0] : '';
  var comment  = s.comment || '';
  var h = '';

  // --- General (Type, Note, Email) - the first card ---
  // Type is a Human/AI switch (the `ui` setting), matching the Add-user form.
  var gen = '<div class="mg-line"><span class="mg-line-lbl">Type</span>' +
    '<select class="mg-inp" onchange="setUserType(\'' + ue + '\', this.value)">' +
    '<option value="human"' + (ui ? ' selected' : '') + '>Human (interactive login)</option>' +
    '<option value="ai"' + (ui ? '' : ' selected') + '>AI / backend (token)</option>' +
    '</select></div>';
  // SM642: the name this person is shown by. Display only - the login stays the
  // identity on every surface, in the audit trail and in every grant, so an
  // account with no display name is plainer here and nowhere is wrong.
  gen += '<div class="mg-line"><span class="mg-line-lbl">Display name</span>' +
    '<input type="text" class="mg-inp mg-inp-wide" autocomplete="off" id="dn-' + ue + '" value="' + escHtml(s.display_name || '') +
    '" placeholder="' + ue + ' (shown in place of the login; the login is still listed beside it)">' +
    '<button class="mg-btn mg-btn-sm" onclick="saveDisplayName(\'' + ue + '\')">Save name</button>' +
    '<span class="mg-status" id="dnmsg-' + ue + '"></span></div>';
  // SM724: where this account lands at sign-in. The control is the shared one
  // (manager-chrome.js) and is filled after the sheet renders, from the API,
  // which computes the choices from THIS account's grants - not the viewer's.
  gen += '<div class="mg-line"><span class="mg-line-lbl">Start page</span>' +
    '<span class="mg-inp-wide" id="start-' + ue + '"></span></div>';
  gen += '<div class="mg-line"><span class="mg-line-lbl">Note</span>' +
    '<input type="text" class="mg-inp mg-inp-wide" autocomplete="off" id="note-' + ue + '" value="' + escHtml(comment) +
    '" placeholder="what this account is for (e.g. Claude dav publisher)">' +
    '<button class="mg-btn mg-btn-sm" onclick="saveComment(\'' + ue + '\')">Save note</button>' +
    '<span class="mg-status" id="notemsg-' + ue + '"></span></div>';
  gen += '<div class="mg-line"><span class="mg-line-lbl">Email</span>' +
    '<input type="email" class="mg-inp" id="email-' + ue + '" value="' + escHtml(s.email || '') +
    '" placeholder="for emailed setup / reset links">' +
    '<button class="mg-btn mg-btn-sm" onclick="saveEmail(\'' + ue + '\')">Save email</button>' +
    '<span class="mg-status" id="emailmsg-' + ue + '"></span></div>';
  // SM1363 (ruling 196): the phone text notices go to, by the webhook route.
  gen += '<div class="mg-line"><span class="mg-line-lbl">Phone</span>' +
    '<input type="tel" class="mg-inp" id="phone-' + ue + '" value="' + escHtml(s.phone || '') +
    '" placeholder="+44 20 7946 0000, for text notices">' +
    '<button class="mg-btn mg-btn-sm" onclick="savePhone(\'' + ue + '\')">Save phone</button>' +
    '<span class="mg-status" id="phonemsg-' + ue + '"></span></div>';
  h += sec('General', gen);

  // --- Credentials (interactive login - human accounts only) ---
  // The connector credential (token) now lives in "Connect an AI assistant" below,
  // as one of the client choices (SM100), so it is not duplicated here.
  if (ui) {
    var cred = '<div class="mg-line"><span class="mg-line-lbl">Password</span>' +
      '<input type="password" class="mg-inp" id="pw-' + ue + '" placeholder="new password" autocomplete="new-password">' +
      '<button class="mg-btn mg-btn-sm" onclick="savePassword(\'' + ue + '\')">Save password</button>' +
      '<span class="mg-status" id="pwmsg-' + ue + '"></span></div>';
    cred += '<div class="mg-line"><span class="mg-line-lbl">Setup link</span>' +
      '<button class="mg-btn mg-btn-sm" onclick="setupLink(\'' + ue + '\',false)">Generate setup link</button>' +
      (s.claim_pending
        ? '<button class="mg-btn mg-btn-sm" onclick="cancelSetupLink(\'' + ue + '\')">Cancel setup link</button> <span class="mg-muted">(link outstanding)</span>'
        : '') +
      '<span class="mg-help" title="A one-time link the user opens to set their OWN password (or mint their own token) - you never see it. Single-use, expires in 24h. Cancel it here to stop the URL working.">&#9432;</span></div>';
    cred += '<div class="mg-cred-reveal" id="setup-' + ue + '" style="display:none"></div>';
    var mfaCtl;
    // SM1042 (ruled 2026-10-12, "Self-enrol only"): a person sets up their OWN
    // two-factor, on their account page (/account), and is the only one to see
    // its secret and recovery codes. Here a manager can reset it - nothing more.
    if (s.mfa_enrolled) {
      mfaCtl = '<span class="mg-tag mg-tag-on">enabled</span> ' +
        '<button class="mg-btn mg-btn-sm" onclick="disable2fa(\'' + ue + '\')">Reset 2FA</button>';
    } else if (s.mfa_pending) {
      // Started on /account and never confirmed - not enforced.
      mfaCtl = '<span class="mg-tag mg-tag-off">setup not confirmed</span> ' +
        '<button class="mg-btn mg-btn-sm" onclick="cancel2fa(\'' + ue + '\')">Cancel setup</button>';
    } else {
      mfaCtl = '<span class="mg-tag mg-tag-off">not set up</span> ' +
        '<span class="mg-muted">the account sets it up on its own page, /account</span>';
    }
    cred += '<div class="mg-line"><span class="mg-line-lbl">Two-factor</span>' + mfaCtl +
      '<span class="mg-status" id="mfamsg-' + ue + '"></span></div>';
    cred += '<div class="mg-cred-reveal" id="mfa-' + ue + '" style="display:none"></div>';
    // SM1352: passkeys are added and removed by the person, on /account. A manager can
    // only remove them all - for a lost phone - which also signs the account out.
    cred += '<div class="mg-line"><span class="mg-line-lbl">Passkeys</span>' +
      (s.passkeys
        ? '<span class="mg-tag mg-tag-on">' + s.passkeys + '</span> ' +
          '<button class="mg-btn mg-btn-sm" onclick="wipePasskeys(\'' + ue + '\')">Remove all passkeys</button>'
        : '<span class="mg-tag mg-tag-off">none</span> <span class="mg-muted">the account adds its own on /account</span>') +
      '<span class="mg-status" id="pkmsg-' + ue + '"></span></div>';
    h += sec('Credentials', cred);
  }

  // --- WebDAV (publishing accounts only) ---
  if (webdav) {
    var davUrl = DAV_BASE + (scope ? scope.replace(/\/+$/, '') : '');
    var wd = '<div class="mg-line"><span class="mg-line-lbl">URL</span>' +
      '<code class="mg-code" id="dav-' + ue + '">' + escHtml(davUrl) + '</code>' +
      '<button class="mg-btn mg-btn-sm mg-btn-copy" onclick="copyText(\'dav-' + ue + '\')">Copy</button></div>';
    wd += '<div class="mg-line"><span class="mg-line-lbl">Username</span><code class="mg-code">' + ue + '</code></div>';
    wd += '<div class="mg-line"><span class="mg-line-lbl">Password</span>' +
      '<span class="mg-muted">' +
      (connectable
        ? 'authenticate with an <strong>access token</strong> &mdash; generate one under <em>Connect an AI assistant</em> below' +
          (ui ? '; WebDAV also accepts this account&rsquo;s password, but a token is simpler'
              : ' (an AI account has no password)')
        // SM596: with the connect panel hidden there is nothing below to point
        // at, and a human account can authenticate with its own password.
        : 'authenticate with this account&rsquo;s password') +
      '</span></div>';
    // SM155: scope is a GROUP setting now (the domain binding). Show the
    // effective scope(s) read-only and point to Groups to change it.
    var scopeTxt = scopes.length ? scopes.join(', ') : 'whole site (minus denied paths)';
    wd += '<div class="mg-line"><span class="mg-line-lbl">Scope</span>' +
      '<span class="mg-muted">' + escHtml(scopeTxt) + ' &mdash; set on the account\'s <a href="/manager/groups">group(s)</a> (Domain binding)</span>' +
      '<span class="mg-help" title="A group\'s dav_scope confines its members\' WebDAV/API/MCP/UI access to a content root. Members of several scoped groups get the union.">&#9432;</span></div>';
    h += sec('WebDAV', wd);
  }

  // --- Connect an AI assistant (SM100: one flow - pick the client, get the one
  // credential that works; no three parallel controls to choose wrong between) ---
  // SM127: only offered for accounts that actually hold a remote-agent channel
  // (api/mcp). A manager/human account (ui, no api/mcp) is not connectable as an
  // AI - and the transport gate would refuse it anyway - so the panel is hidden,
  // removing the path by which a manager account was accidentally connected.
  // SM455: THE PICKER IS SHOWN EVEN WITHOUT A CHANNEL YET.
  //
  // It used to appear only once the account already held api or mcp - and that
  // capability comes from GROUP MEMBERSHIP, set on another page. So setting an
  // AI up was: go to Groups, add the account, come back here, discover the page
  // is showing what it loaded before the change, reload, and only then pick a
  // client. The operator did something correct, saw no effect, and had to guess
  // that a refresh was the answer - which is indistinguishable from the thing
  // they did having failed (the SM445 shape).
  //
  // Picking the client first is the operator's own suggestion, and it works
  // because the client DETERMINES the channel: a web or desktop assistant
  // speaks MCP, a script speaks the API. So one choice can grant the right
  // group and issue the right credential.
  //
  // THE GRANT STAYS VISIBLE. connectAs() names the group and what it grants and
  // asks before doing it, and it goes through the SAME group-add action the
  // Groups page uses - so the audit entry reads identically. Packaging must not
  // turn "give this agent write access" into an implied side effect of a
  // drop-down.
  // SM596: NOT shown for a human account. SM455 opened this to every account so
  // an operator could pick a client BEFORE the account held a channel - group
  // membership grants the channel, and it is set on another page, so requiring
  // it here meant setting an AI up looked like it had failed until a reload.
  // `!ui` keeps that fix whole: an AI account shows the picker with no channel
  // yet, which is the case SM455 was about. What it stops is the panel
  // appearing on an account this same sheet titles "human".
  if (connectable) {
    var needHint = (mcp || api) ? ''
      : '<p class="mg-muted" style="margin:0 0 0.4rem">This account has no remote channel yet. Choosing a client below will offer to grant the group that provides one &mdash; it will say which, and ask first.</p>';
    var conn = needHint +
      '<p class="mg-muted" style="margin:0 0 0.4rem">Pick how this account connects &mdash; we issue the one credential that works for it.</p>' +
      '<div class="mg-connect-pick">' +
        '<button class="mg-btn mg-btn-sm" onclick="connectAs(\'' + ue + '\',\'web\')">Claude.ai / ChatGPT (web)</button>' +
        '<button class="mg-btn mg-btn-sm" onclick="connectAs(\'' + ue + '\',\'desktop\')">Claude Desktop (connector)</button>' +
        '<button class="mg-btn mg-btn-sm" onclick="connectAs(\'' + ue + '\',\'code\')">Claude Code / script</button>' +
      '</div>' +
      '<div class="mg-muted mg-muted" id="connhint-' + ue + '"></div>' +
      '<div class="mg-cred-reveal" id="cred-' + ue + '" style="display:none"></div>' +
      '<div id="onb-' + ue + '" style="display:none"></div>';
    h += sec('Connect an AI assistant', conn);
  }

  // --- Groups ---
  var mine = groupsForUser(u);
  var gnames = Object.keys(allGroups).sort();

  // SM631: offer the ROLES. A backend bundle is refused by group-add
  // (assignable, SM616), so listing one here is offering a control that can
  // only fail - and with capability and channel bundles seeded there are now
  // enough of them to bury the roles an operator actually wants.
  //
  // A group already held is always shown even if it is not assignable: hiding
  // it would hide part of what this account HAS, and the operator still needs
  // to be able to take it away.
  function meta(g) { return groupMeta[g] || { label: g, description: '', assignable: true }; }
  var roles = gnames.filter(function(g) {
    return meta(g).assignable || mine.indexOf(g) !== -1;
  });
  var backend = gnames.length - roles.length;

  var grp = '<div class="mg-checks">';
  grp += roles.length ? roles.map(function(g) {
    var on = mine.indexOf(g) !== -1;
    var m  = meta(g);
    // The description IS the tooltip - the point of naming a role is that an
    // operator knows what it hands over without decoding the capability grid.
    // SM665: the tooltip always names the group, because the bracketed name
    // beside the label has gone. It was previously only named in the fallback,
    // so a group WITH a description lost its technical name entirely.
    // SM1014: the group is named @name, as on every page that names one.
    var tip = m.description ? (m.description + ' (group ' + mgGroupLabel(g) + ')')
                            : ('Group ' + mgGroupLabel(g));
    if (!m.assignable) {
      tip = 'Backend group - held, but not offered for new assignment. ' + tip;
    }
    return '<label class="mg-chk" title="' + escHtml(tip) + '">'
      + '<input type="checkbox"' + (on ? ' checked' : '')
      + ' onchange="toggleGroup(\'' + ue + '\',\'' + escHtml(g) + '\',this)"> '
      + escHtml(m.label === g ? mgGroupLabel(g) : m.label)
      + '</label>';
  }).join('') : '<span class="mg-empty">No groups yet.</span>';
  if (backend > 0) {
    grp += '<span class="mg-muted" title="Capability and channel bundles. Roles are '
        +  'composed from them, so a person is given a role and inherits the bundles '
        +  'behind it.">' + backend + ' backend group'
        +  (backend === 1 ? '' : 's') + ' not shown</span>';
  }
  grp += '</div>';
  h += sec('Groups', grp);

  // --- Capabilities (read-only; derived from group membership, SM095) ---
  var pv = '<p class="mg-muted" style="margin:0 0 0.3rem">Derived from '
    + '<b>group membership</b> (above) &mdash; edit on the '
    + '<a href="/manager/groups">Groups</a> page.</p>'
    + '<details ontoggle="loadPermGrid(\'' + ue + '\', this)">'
    + '<summary style="cursor:pointer">Show the channel &times; capability grid</summary>'
    + '<div id="permgrid-' + ue + '" style="margin-top:0.4rem">&hellip;</div></details>';
  h += sec('Capabilities', pv);

  // --- Account ---
  var ac = '<div class="mg-line"><a href="/manager/audit?user=' + encodeURIComponent(u) + '">View this account\'s audit log &rarr;</a></div>';
  ac += '<div class="mg-line"><span class="mg-line-lbl">Expires</span>' +
    '<input type="date" class="mg-inp" id="exp-' + ue + '" value="' + expiryDate(s.expires_at) + '">' +
    '<button class="mg-btn mg-btn-sm" onclick="setExpiry(\'' + ue + '\')">Set</button>' +
    '<button class="mg-btn mg-btn-sm" onclick="clearExpiry(\'' + ue + '\')">Clear</button>' +
    '<span class="mg-status" id="expmsg-' + ue + '"></span></div>';
  ac += '<div class="mg-line"><span class="mg-line-lbl">Rename</span>' +
    '<input type="text" class="mg-inp" id="rename-' + ue + '" placeholder="new username" autocomplete="off">' +
    '<button class="mg-btn mg-btn-sm" onclick="renameUser(\'' + ue + '\')">Rename</button>' +
    '<span class="mg-status" id="renmsg-' + ue + '"></span></div>';
  // Parent: any account can be placed under another (sets managed_by), so the
  // hierarchy is editable after creation, not fixed - this is how you move a user
  // below another (SM104).
  {
    var owner = parentOfSettings(s) || '(top-level - no parent)';
    // Exclude the user itself and its whole sub-tree: those targets would form a
    // cycle (and the server refuses them), so don't offer them.
    var desc = descendantsOf(u);
    // Offer the targets in TREE ORDER, indented by depth, so the hierarchy is
    // visible in the dropdown (was a flat alphabetical list). Top-level first,
    // then each account's sub-tree beneath it; the account itself and its own
    // descendants are excluded (they would form a cycle).
    // SM194: "promote to top level" (clear managed_by) is an operator-only choice
    // IN this dropdown - not a separate button - offered only when the account is
    // not already top-level. reassignUser routes the sentinel to promoteUser.
    var ropts = '<option value="">move under&hellip;</option>' +
      ( (amOperator && !s.top_level)
        ? '<option value="__promote_top__">&uarr; top level (no parent)</option>' : '' ) +
      orderedParentOptions(u, desc);
    ac += '<div class="mg-line"><span class="mg-line-lbl">Parent</span>' +
      '<code class="mg-code">' + escHtml(owner) + '</code>' +
      '<select class="mg-inp" id="reassign-' + ue + '">' + ropts + '</select>' +
      '<button class="mg-btn mg-btn-sm" onclick="reassignUser(\'' + ue + '\')">Move</button></div>';
    // SM194: scope emancipation (operator-only, the API refuses a delegate regardless).
    // Deliberately SEPARATE from the parent move: "Independent of creator" lifts the
    // immutable created_by scope ceiling; promotion (clearing managed_by) does not,
    // and is the "top level (no parent)" choice in the Parent dropdown above.
    if (amOperator) {
      // SM233: the row label names the SUBJECT (what the control governs) and the
      // checkbox names the EFFECT. "Independent of creator" named a relationship
      // and left the reader to guess what it was independent FOR. The ceiling line
      // below is what actually makes the control legible - it shows whether the
      // toggle would change anything at all.
      var ceil = s.scope_ceiling || [];
      var ceilNote = s.scope_independent
        ? '<span class="mg-muted" style="font-size:0.85em">Nothing caps this account.</span>'
        : (ceil.length
            ? '<span class="mg-muted" style="font-size:0.85em">Currently capped by: '
              + ceil.map(escHtml).join(' &rarr; ') + '</span>'
            : '<span class="mg-muted" style="font-size:0.85em">Nothing caps this account (no creator).</span>');
      // SM567: the row names the SUBJECT - this is a ceiling on the account's
      // REACH across every channel, capped by its creator's reach - and the
      // checkbox names the EFFECT of ticking it. "Content access" said neither.
      ac += '<div class="mg-line"><span class="mg-line-lbl">Scope ceiling</span>' +
        '<label class="mg-chk"><input type="checkbox"' + (s.scope_independent ? ' checked' : '') +
        ' onchange="toggleScopeIndependent(\'' + ue + '\', this.checked)"> None &mdash; its own domain grants alone decide its reach</label>' +
        '<span class="mg-help" title="Off: this account can reach at most what the account that created it can reach, and that limit follows the whole chain of creators. On: its access is decided by its own domain grants alone, so it may reach content its creator cannot. The record of who created it is unchanged either way. This is separate from the Parent setting above - moving an account to top level does not affect it.">&#9432;</span>' +
        '<span class="mg-status" id="scimsg-' + ue + '"></span></div>' +
        '<div class="mg-line"><span class="mg-line-lbl"></span>' + ceilNote + '</div>';
    }
  }
  h += sec('Account configuration', ac);

  // --- Danger zone (its own box, last): the irreversible / lock-out actions. ---
  var danger = '<div class="mg-line">' +
    '<button class="mg-btn mg-btn-sm" onclick="toggleDisabled(\'' + ue + '\',' + (disabled ? 'true' : 'false') + ')">' +
    (disabled ? 'Enable account' : 'Disable account') + '</button>' +
    '<button class="mg-btn mg-btn-sm mg-btn-danger" onclick="deleteUser(\'' + ue + '\')">Delete account</button></div>';
  h += '<div class="mg-box mg-box-danger"><div class="mg-sec">Danger zone</div>' + danger + '</div>';

  return h;
}

// --- The full-width editor sheet (SM144): configuring an account ---
// One consistent surface, the same size and position however deep the account
// sits in the tree. Driven by whichever Configure button was pressed.
var rowsByUser = {};            // username -> row, refreshed each render
var currentConfigUser = null;   // account whose sheet is open (null = closed)

// Open the editor sheet for an account, or toggle it shut if already open.
function configureUser(user) {
  if (currentConfigUser === user) { closeConfig(); return; }
  currentConfigUser = user;
  // Carry the open account in the URL so a full page refresh (F5) reopens it
  // (focusUserFromUrl reads ?user=). No navigation - just replaceState.
  try { history.replaceState(null, '', '/manager/users?user=' + encodeURIComponent(user)); } catch (e) {}
  renderConfigSheet(user);
}

// (Re)fill the sheet for the open account - also called after a reload so the
// editor reflects fresh data (a save reloads the tree underneath).
function renderConfigSheet(user) {
  var row = rowsByUser[user];
  if (!row) { closeConfig(); return; }
  var s = row.settings || {};
  var ui = (s.ui === undefined || s.ui === null) ? true : !!s.ui;
  var parent = parentOfSettings(s);
  var lineage = lineageText(user, parent, undefined);
  document.getElementById('cfg-sheet-title').innerHTML =
    'Configuring ' + escHtml(user) +
    ' <span class="mg-sheet-sub">' + (ui ? 'human' : 'AI') + ' &middot; ' + lineage + '</span>';
  document.getElementById('cfg-sheet-body').innerHTML = accountSettingsHtml(row);
  if (window.mgStartPageControl) { mgStartPageControl(document.getElementById('start-' + user), user); }
  var sheet = document.getElementById('cfg-sheet');
  sheet.hidden = false;
  document.body.classList.add('mg-sheet-open');
  var b = document.getElementById('cfg-sheet-body'); if (b) b.scrollTop = 0;
  markConfiguring(user);
}

function closeConfig() {
  currentConfigUser = null;
  var sheet = document.getElementById('cfg-sheet');
  if (sheet) sheet.hidden = true;
  var body = document.getElementById('cfg-sheet-body'); if (body) body.innerHTML = '';
  document.body.classList.remove('mg-sheet-open');
  try { history.replaceState(null, '', '/manager/users'); } catch (e) {}
  markConfiguring(null);
}

// Highlight the Configure button of the account whose sheet is open.
function markConfiguring(user) {
  var btns = document.querySelectorAll('.mg-configbtn');
  for (var i = 0; i < btns.length; i++) {
    btns[i].classList.toggle('active', !!user && btns[i].getAttribute('data-cfg') === user);
  }
}

// Esc closes; a click on the backdrop (not the panel) closes. Wired once.
document.addEventListener('keydown', function(e) {
  if (e.key === 'Escape' && currentConfigUser) closeConfig();
});

// --- per-row actions ---

// Human/AI switch for an existing account (the `ui` setting). Reloads so
// the summary tag and any form state reflect the new type.
function setUserType(user, value) {
  var ui = (value === 'human') ? 'on' : 'off';
  apiCall({ action: 'settings-set', username: user, key: 'ui', value: ui })
    .then(function(d) {
      if (!d.ok) { showStatus(d.error, true); return; }
      showStatus('"' + user + '" set to ' +
        (value === 'human' ? 'human (interactive login)' : 'AI / backend (token)') + '.');
      loadUsers();
    })
    .catch(function(e) { showStatus('Error: ' + e.message, true); });
}

function toggleGroup(user, group, el) {
  var checked = el.checked;

  // Proactive warning: removing an account from its LAST `ui`-granting group
  // takes away its manager interface / web login - it will only be reachable via
  // the API/MCP connector, and a browser sign-in lands on the "not permitted"
  // page. Confirm before committing a change that disables web login.
  if (!checked && uiGroups[group]) {
    var keepsUi = Object.keys(uiGroups).some(function(gg) {
      if (gg === group) return false;
      return (allGroups[gg] || []).indexOf(user) !== -1;
    });
    if (!keepsUi) {
      var go = window.confirm('Removing "' + user + '" from ' + mgGroupLabel(group) +
        ' will disable their manager interface (web login): ' + mgGroupLabel(group) +
        ' is their only group with Manager UI access. They will still be able to '
        + 'connect via the API / MCP connector. Continue?');
      if (!go) { el.checked = true; return; }   // operator cancelled - revert, no change
    }
  }

  var act = checked ? 'group-add' : 'group-remove';
  apiCall({ action: act, username: user, group: group })
    .then(function(d) {
      if (!d.ok) { el.checked = !checked; showStatus(d.error, true); return; }
      // keep local cache in sync so other rows reflect it without a reload
      var m = Array.isArray(allGroups[group]) ? allGroups[group] : (allGroups[group] = []);
      var idx = m.indexOf(user);
      if (checked && idx === -1) m.push(user);
      if (!checked && idx !== -1) m.splice(idx, 1);
      showStatus((checked ? 'Added ' : 'Removed ') + user + (checked ? ' to ' : ' from ') + mgGroupLabel(group) + '.');
    })
    .catch(function(e) { el.checked = !checked; showStatus('Error: ' + e.message, true); });
}

// SM155: per-account scope removed - the domain binding is a GROUP setting now
// (Groups page > Domain binding). setUserScope() is gone with it.

function savePassword(user) {
  var inp = document.getElementById('pw-' + user);
  var msg = document.getElementById('pwmsg-' + user);
  var pw = (inp && inp.value) || '';
  function say(t, ok) { if (msg) { msg.textContent = t; msg.className = 'mg-status ' + (ok ? 'mg-status-success' : 'mg-status-error'); } }
  if (!pw) { say('Enter a password.', false); return; }
  apiCall({ action: 'passwd', username: user, password: pw })
    .then(function(d) {
      if (!d.ok) { say(d.error || 'Failed', false); return; }
      if (inp) inp.value = '';
      say('Password updated.', true);
    })
    .catch(function(e) { say('Error: ' + e.message, false); });
}

// SM100: one connect entry point. Route the chosen client to the credential that
// works for it (web -> OAuth connect code, desktop -> token, code/script ->
// pairing brief) and show the reason inline, so there is no wrong-credential
// dead-end. Each branch calls the existing, unchanged flow.
// SM455: which group provides the channel each client needs.
//
// Read from the seeded role groups rather than invented here: `agent-ai` grants
// api (WebDAV/control API, what a script speaks) and `mcp-ai` grants mcp (what
// a web or desktop assistant speaks). If an operator has renamed or removed
// them, the grant step says so rather than guessing a substitute.
var CLIENT_GROUP = { web: 'mcp-ai', desktop: 'mcp-ai', code: 'agent-ai' };
var CLIENT_CHANNEL = { web: 'mcp', desktop: 'mcp', code: 'api' };

function connectAs(user, client) {
  var hint = document.getElementById('connhint-' + user);
  // The account's settings, from the same rowsByUser the page renders from -
  // there is one source and this uses it, rather than a second cache that
  // could disagree with what is on screen.
  var st   = (rowsByUser[user] || {}).settings || {};
  var need = CLIENT_CHANNEL[client];

  // Already has the channel: the flow is exactly what it was.
  if (st[need]) return connectAsChannelled(user, client);

  var group = CLIENT_GROUP[client];
  if (!allGroups.hasOwnProperty(group)) {
    if (hint) hint.textContent = 'This account needs the "' + need +
      '" channel, which the ' + mgGroupLabel(group) + ' group provides - and that group ' +
      'does not exist on this site. Create it on the Groups page, or add the ' +
      need + ' capability to a group this account is in.';
    return;
  }

  // THE PERMISSION IS NAMED, AND ASKED ABOUT. A grant is a decision, not a
  // side effect of picking a client from a list.
  mgConfirm('Add "' + user + '" to the group ' + mgGroupLabel(group) + '? That grants the "' +
    need + '" channel, which is what this client connects over. It is the same ' +
    'change as ticking the group on the Groups page, and it is audited the same way.',
    { ok: 'Grant and continue' }).then(function(okd) {
    if (!okd) return;
    apiCall({ action: 'group-add', username: user, group: group })
      .then(function(d) {
        if (!d.ok) { showStatus(d.error, true); return; }
        // Keep the local cache honest, so this page does not now disagree with
        // itself - which is the fault this whole change is about.
        var m = Array.isArray(allGroups[group]) ? allGroups[group] : (allGroups[group] = []);
        if (m.indexOf(user) === -1) m.push(user);
        if (rowsByUser[user]) {
          rowsByUser[user].settings = rowsByUser[user].settings || {};
          rowsByUser[user].settings[need] = true;
        }
        showStatus('Added ' + user + ' to ' + mgGroupLabel(group) + '.');
        connectAsChannelled(user, client);
      })
      .catch(function(e) { showStatus('Error: ' + e.message, true); });
  });
}

function connectAsChannelled(user, client) {
  var hint = document.getElementById('connhint-' + user);
  if (client === 'web') {
    if (hint) hint.textContent = 'Claude.ai and ChatGPT are OAuth-only (no token field). You get a one-time connect code to paste at the sign-in prompt.';
    showConnector(user);
  } else if (client === 'desktop') {
    if (hint) hint.textContent = 'Claude Desktop connectors take a token. This generates one (username:token) for the connector settings.';
    generateCredential(user);
  } else {
    if (hint) hint.textContent = 'Claude Code and scripts connect over WebDAV/API (not MCP). This generates a single-use pairing brief to hand to the agent.';
    showOnboarding(user);
  }
}

function generateCredential(user) {
  mgConfirm('Generate a new credential for "' + user + '"? Any existing password or credential for this account will stop working.', { ok: 'Generate' }).then(function(__ok) {
    if (!__ok) return;
    apiCall({ action: 'token', username: user })
    .then(function(d) {
      if (!d.ok) { showStatus(d.error, true); return; }
      var panel = document.getElementById('cred-' + user);
      if (panel) {
        panel.style.display = '';
        panel.innerHTML = '<strong>Credential (shown once &mdash; store it now):</strong> ' +
          '<code class="mg-cred-value">' + escHtml(d.token) + '</code> ' +
          '<button class="mg-btn mg-btn-sm mg-btn-copy" onclick="copyCred(\'' + escHtml(user) + '\')">Copy</button>';
      }
      showStatus('Credential generated for "' + user + '".');
    })
    .catch(function(e) { showStatus('Error: ' + e.message, true); });
  });
}

function copyCred(user) {
  var panel = document.getElementById('cred-' + user);
  var code = panel && panel.querySelector('.mg-cred-value');
  if (code && navigator.clipboard) navigator.clipboard.writeText(code.textContent).then(function() { showStatus('Credential copied.'); });
}

function closeOnboarding(user) {
  var box = document.getElementById('onb-' + user);
  if (box) { box.style.display = 'none'; box.innerHTML = ''; box._text = ''; }
}

// SM076: two-step, client-neutral connector setup. Step 1 is a styled
// instruction card (add the connector in any MCP web app, then enter the connect
// code at the OAuth prompt). We poll until the connection authenticates, then
// reveal Step 2 - the no-secret task prompt to paste to the assistant.
function showConnector(user) {
  var box = document.getElementById('onb-' + user);
  apiCall({ action: 'onboarding-web', username: user })
    .then(function(d) {
      if (!d.ok) { showStatus(d.error, true); return; }
      box._prompt = d.assistant_prompt;
      box._code = d.connect_code;
      box._poll = (box._poll || 0) + 1;
      box._expires = d.connect_code_expires_at || 0;
      var ue = escHtml(user), dom = escHtml(d.domain), url = escHtml(d.connector_url), code = escHtml(d.connect_code);

      // SM622: the services this flow runs on are OFF BY DEFAULT (the 0.9.0
      // killswitches), and until now nothing here said so. The panel would mint
      // a code, count down thirty minutes and poll for a connection that could
      // not happen - and the operator, looking at a code with a Regenerate
      // button beside it, blames the code. Same misreading as SM621's OAuth
      // radio, reached from a different direction.
      //
      // ABOVE the steps, not beside them: this is the thing to do FIRST, and a
      // warning under the code is a warning found after the code is used.
      var warn = '';
      var pq = d.prereqs && d.prereqs.web;
      if (pq && !pq.ready) {
        var names = { mcp_enabled: 'MCP connector', oauth_enabled: 'OAuth authorization server' };
        var off = (pq.missing || []).map(function(k) { return names[k] || k; });
        warn =
          '<div class="mg-note mg-note-warn"><strong>This will not connect yet.</strong> ' +
          'The web connector needs ' + escHtml(off.join(' and ')) +
          ', which ' + (off.length > 1 ? 'are' : 'is') + ' switched off on this site. ' +
          'Every request to ' + (off.length > 1 ? 'those endpoints returns' : 'that endpoint returns') +
          ' 404, so Claude never reaches the sign-in prompt and the code below is never asked for. ' +
          'Turn ' + (off.length > 1 ? 'them' : 'it') + ' on in <b>Config &rarr; Services</b>, then reopen this panel.' +
          '</div>';
      }

      box.style.display = '';
      box.innerHTML =
        '<div class="mg-onb-card">' +
        '<div class="mg-onb-head"><strong>Step 1 &mdash; connect your AI assistant (do this once)</strong>' +
        '<button class="mg-btn mg-btn-sm" onclick="closeOnboarding(\'' + ue + '\')">Close</button></div>' +
        warn +
        '<ol class="mg-onb-list">' +
        '<li>In your AI app, add a custom MCP connector with this URL:' +
        '<div class="mg-code-box"><div>Name&ensp;<code>' + dom + '</code></div>' +
        '<div>URL&ensp;<code>' + url + '</code></div></div>' +
        '<span class="mg-muted"><b>Claude.ai:</b> Settings &rarr; Connectors &rarr; Add custom connector. ' +
        '<b>ChatGPT:</b> Settings &rarr; Apps &rarr; Developer mode &rarr; create. ' +
        '<a href="/docs/ai-connector-setup" target="_blank">full guide</a></span></li>' +
        // SM621: Claude.ai's dialog gained an OAuth client section whose
        // RECOMMENDED default (CIMD - the server fetches Claude's client
        // details from a URL Anthropic hosts) is one this server does not
        // implement. It does RFC 7591 dynamic registration, which that dialog
        // calls "No client ID - register one automatically". An operator who
        // takes the recommendation never reaches the sign-in prompt, so the
        // connect code below has nowhere to go - and the failure looks like a
        // bad code rather than a wrong radio button. Said HERE, beside the
        // code, because that is where the operator is looking; the guide has
        // the long version.
        '<li>If Claude.ai asks for an <b>OAuth client</b>, choose ' +
        '<b>&ldquo;No client ID &mdash; register one automatically&rdquo;</b>. ' +
        'Its recommended default (Anthropic&rsquo;s hosted client metadata) is not ' +
        'supported here, and picking it means step 3 never appears. ' +
        'Leave <b>Transport</b> on <b>Streamable HTTP</b>.</li>' +
        '<li>Open a <b>new chat</b> and use this prompt: <i>&ldquo;Enable the ' + dom +
        ' connector, and verify it is active by running whoami.&rdquo;</i></li>' +
        '<li>When it asks you to sign in, paste this one-time connect code:' +
        '<div class="mg-code-box mg-code-token"><code id="cc-' + ue + '">' + code + '</code>' +
        '<button class="mg-btn mg-btn-sm mg-btn-copy" onclick="copyConnectCode(\'' + ue + '\')">Copy</button>' +
        '<button class="mg-btn mg-btn-change mg-btn-sm" id="cc-regen-' + ue + '" onclick="regenerateConnectCode(\'' + ue + '\')">Regenerate</button></div>' +
        '<span class="mg-muted" id="cc-life-' + ue + '">Single-use.</span></li>' +
        '</ol>' +
        '<div class="mg-onb-wait" id="conn-wait-' + ue + '">&#8987; waiting for the AI agent to connect&hellip;</div>' +
        '</div>' +
        '<div id="conn-step2-' + ue + '"></div>';
      showStatus('Connect code ready - follow Step 1 to connect the agent.');
      tickConnectCode(user, box._poll);
      pollConnector(user, box._poll, Date.now());
    })
    .catch(function(e) { showStatus('Error: ' + e.message, true); });
}

// SM277 (deferred half of SM200): a connect code lives 30 minutes, and the
// panel used to print that as a fixed sentence - so a code that had lapsed
// looked exactly like one that had not, and the only way to get a fresh one was
// a link buried in the prose that re-entered the whole flow. Count the life
// down, say plainly when it has gone, and put Regenerate where the operator is
// already looking.
//
// The gen check is the same superseded-panel guard pollConnector uses: a second
// Regenerate must not leave the first timer writing into the panel.
function tickConnectCode(user, gen) {
  var box = document.getElementById('onb-' + user);
  if (!box || box.style.display === 'none' || box._poll !== gen) return;
  var life = document.getElementById('cc-life-' + user);
  if (!life) return;
  var left = box._expires ? Math.round(box._expires - Date.now() / 1000) : 0;
  if (!box._expires) {
    life.innerHTML = 'Single-use, expires in 30&nbsp;min.';
  } else if (left <= 0) {
    life.innerHTML = '<b>This code has expired.</b> Regenerate to get a fresh one - ' +
      'the connector you added stays as it is.';
    var cc = document.getElementById('cc-' + user);
    if (cc) cc.classList.add('mg-code-stale');
    return;                                  // stop ticking; nothing left to count
  } else if (left < 120) {
    life.innerHTML = 'Single-use, expires in <b>' + left + '&nbsp;s</b>.';
  } else {
    life.innerHTML = 'Single-use, expires in <b>' + Math.ceil(left / 60) + '&nbsp;min</b>.';
  }
  setTimeout(function() { tickConnectCode(user, gen); }, left > 0 && left < 120 ? 1000 : 15000);
}

// Re-mint IN PLACE: swap the code, restart the clock and the poll, and leave the
// rest of the card alone. Re-running showConnector would rebuild the whole panel
// and scroll the operator back to the top of a flow they are midway through.
function regenerateConnectCode(user) {
  var box = document.getElementById('onb-' + user);
  if (!box) return;
  var btn = document.getElementById('cc-regen-' + user);
  if (btn) { btn.disabled = true; btn.textContent = 'Working...'; }
  apiCall({ action: 'onboarding-web', username: user })
    .then(function(d) {
      if (btn) { btn.disabled = false; btn.textContent = 'Regenerate'; }
      if (!d.ok && d.error) { showStatus(d.error, true); return; }
      box._prompt = d.assistant_prompt;
      box._code = d.connect_code;
      box._expires = d.connect_code_expires_at || 0;
      box._poll = (box._poll || 0) + 1;      // supersede the old timer and poll
      var cc = document.getElementById('cc-' + user);
      if (cc) { cc.textContent = d.connect_code; cc.classList.remove('mg-code-stale'); }
      var wait = document.getElementById('conn-wait-' + user);
      if (wait) wait.style.display = '';
      tickConnectCode(user, box._poll);
      pollConnector(user, box._poll, Date.now());
      showStatus('Fresh connect code issued - the previous one no longer works.');
    })
    .catch(function(e) {
      if (btn) { btn.disabled = false; btn.textContent = 'Regenerate'; }
      showStatus('Error: ' + e.message, true);
    });
}

function pollConnector(user, gen, started) {
  var box = document.getElementById('onb-' + user);
  if (!box || box.style.display === 'none' || box._poll !== gen) return;   // closed/superseded
  apiCall({ action: 'credential-status', username: user })
    .then(function(d) {
      if (!box || box.style.display === 'none' || box._poll !== gen) return;
      if (d && d.ok && d.used) { revealPrompt(user); return; }
      var wait = document.getElementById('conn-wait-' + user);
      if (Date.now() - started > 180000) {
        if (wait) wait.innerHTML = '&nbsp;not detected yet &mdash; <a href="#" onclick="pollConnector(\'' +
          escHtml(user) + '\',' + gen + ',Date.now());return false;">check again</a>';
        return;
      }
      setTimeout(function() { pollConnector(user, gen, started); }, 3000);
    })
    .catch(function() { setTimeout(function() { pollConnector(user, gen, started); }, 5000); });
}

function revealPrompt(user) {
  var box = document.getElementById('onb-' + user);
  if (!box) return;
  var wait = document.getElementById('conn-wait-' + user);
  if (wait) wait.innerHTML = '<span class="mg-onb-ok">&#10003; connected</span>';
  var s2 = document.getElementById('conn-step2-' + user);
  if (s2) {
    s2.innerHTML = '<div class="mg-onb-card mg-onb-card-go">' +
      '<div class="mg-onb-head"><strong>Step 2 &mdash; paste this to the agent</strong> ' +
      '<span class="mg-muted">(no secret &mdash; safe in chat)</span></div>' +
      '<textarea class="mg-onb" readonly rows="7">' + escHtml(box._prompt) + '</textarea>' +
      '<div class="mg-line"><button class="mg-btn mg-btn-sm mg-btn-copy" onclick="copyPrompt(\'' + escHtml(user) + '\')">Copy prompt</button></div>' +
      // SM200: the agent's tool list is fixed when a chat opens, so a connector
      // finished mid-conversation only surfaces in a fresh chat.
      '<div class="mg-muted" style="font-size:12px;margin-top:0.4rem">&#128161; If the agent ' +
      'doesn\'t see this site\'s tools, start a <b>new chat</b> and paste the prompt there - the ' +
      'tool list is fixed when a chat opens, so a connector finished mid-conversation only ' +
      'appears in a fresh chat.</div></div>';
  }
  showStatus('Connector authenticated - the agent is connected.');
}

function copyConnectCode(user) {
  var box = document.getElementById('onb-' + user);
  if (box && box._code && navigator.clipboard) navigator.clipboard.writeText(box._code).then(function() { showStatus('Connect code copied.'); });
}
function copyPrompt(user) {
  var box = document.getElementById('onb-' + user);
  if (box && box._prompt && navigator.clipboard) navigator.clipboard.writeText(box._prompt).then(function() { showStatus('Prompt copied.'); });
}

function showOnboarding(user) {
  var box = document.getElementById('onb-' + user);
  apiCall({ action: 'onboarding', username: user })
    .then(function(d) {
      if (!d.ok) { showStatus(d.error, true); return; }
      box._text = d.onboarding;
      box.style.display = '';
      box.innerHTML = '<textarea class="mg-onb" readonly rows="12">' + escHtml(d.onboarding) + '</textarea>' +
        '<div class="mg-line"><button class="mg-btn mg-btn-sm mg-btn-copy" onclick="copyOnboarding(\'' + escHtml(user) + '\')">Copy</button>' +
        '<button class="mg-btn mg-btn-sm" onclick="downloadOnb(\'' + escHtml(user) + '\')">Download .md</button>' +
        '<button class="mg-btn mg-btn-sm" onclick="closeOnboarding(\'' + escHtml(user) + '\')">Close</button></div>' +
        '<div class="mg-muted" style="font-size:0.8em;margin-top:0.25rem">Single-use, expires in 24h. ' +
        'Generating another brief mints a fresh key and <strong>invalidates this one</strong> &mdash; only the most recent works.<br>' +
        'Contains a secret: deliver it out of band to the agent that does the writes (Claude Code / a script / yourself), ' +
        'or for a chat assistant use the MCP connector (token in connector settings). ' +
        '<strong>Don\'t paste it into a shared/logged chat</strong> &mdash; a key seen in a transcript is spent; regenerate.</div>';
      showStatus('Onboarding brief generated - a fresh single-use pairing key (any previous one is now invalid).');
    })
    .catch(function(e) { showStatus('Error: ' + e.message, true); });
}

function copyOnboarding(user) {
  var box = document.getElementById('onb-' + user);
  if (box && box._text && navigator.clipboard) navigator.clipboard.writeText(box._text).then(function() { showStatus('Onboarding copied.'); });
}

function downloadOnb(user) {
  var box = document.getElementById('onb-' + user);
  if (!box || !box._text) return;
  var blob = new Blob([box._text], { type: 'text/markdown' });
  var a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = 'automated-partner-' + user + '.md';
  document.body.appendChild(a); a.click(); document.body.removeChild(a);
  URL.revokeObjectURL(a.href);
}

function toggleDisabled(user, disabled) {
  var act = disabled ? 'account-enable' : 'account-disable';
  var go = function() {
    apiCall({ action: act, username: user })
    .then(function(d) {
      if (!d.ok) { showStatus(d.error, true); return; }
      showStatus((disabled ? 'Enabled' : 'Disabled') + ' "' + user + '".');
      loadUsers();
    })
    .catch(function(e) { showStatus('Error: ' + e.message, true); });
  };
  if (disabled) { go(); return; }
  mgConfirm('Disable "' + user + '"? They will be unable to authenticate anywhere until re-enabled.', { danger: true, ok: 'Disable' })
    .then(function(__ok) { if (__ok) go(); });
}

function reassignUser(user) {
  var inp = document.getElementById('reassign-' + user);
  var to = ((inp && inp.value) || '').trim();
  if (to === '__promote_top__') { promoteUser(user); return; }  // SM194: the top-level choice
  if (!to) { showStatus('Enter a parent username to reassign to.', true); return; }
  apiCall({ action: 'account-reassign', username: user, to: to })
    .then(function(d) {
      if (!d.ok) { showStatus(d.error, true); return; }
      showStatus('Reassigned "' + user + '" to "' + to + '".');
      loadUsers();
    })
    .catch(function(e) { showStatus('Error: ' + e.message, true); });
}

// SM194: promote to top level (clears managed_by). Operator-only; the created_by
// scope ceiling is unaffected - that is emancipated separately below.
function promoteUser(user) {
  mgConfirm('Promote "' + user + '" to top level? This clears its managing parent. '
    + 'Its content access is unchanged - that is the "Content access" setting, which '
    + 'is separate.',
    { ok: 'Promote' }).then(function(__ok) {
    if (!__ok) { return; }
    apiCall({ action: 'account-promote', username: user })
      .then(function(d) {
        if (!d.ok) { showStatus(d.error, true); return; }
        showStatus('Promoted "' + user + '" to top level.');
        loadUsers();
      })
      .catch(function(e) { showStatus('Error: ' + e.message, true); });
  });
}

// SM194: toggle scope emancipation (the explicit, separate lift of the created_by
// ceiling). Operator-only. created_by is never rewritten.
function toggleScopeIndependent(user, on) {
  apiCall({ action: 'account-scope-independent', username: user, value: on ? 1 : 0 })
    .then(function(d) {
      if (!d.ok) { showStatus(d.error, true); loadUsers(); return; }  // reload to revert the checkbox
      showStatus('"' + user + '" content access is ' + (on
        ? 'no longer capped by its creator: its own domain grants alone decide its reach.'
        : 'limited again by the account that created it.'));
      loadUsers();   // SM233: refresh so the ceiling line reflects the new state
    })
    .catch(function(e) { showStatus('Error: ' + e.message, true); loadUsers(); });
}

function deleteUser(user) {
  mgConfirm('Delete user "' + user + '"? This cannot be undone.', { danger: true, ok: 'Delete' }).then(function(__ok) {
    if (!__ok) return;
    apiCall({ action: 'remove', username: user })
    .then(function(d) {
      if (!d.ok) { showStatus(d.error, true); return; }
      // SM1401: the rules the account owned, named with the remedy, when there are any.
      if (d.orphaned_rules && d.orphaned_rules.length) { showStatus('User "' + user + '" removed. ' + d.message, true); }
      else { showStatus('User "' + user + '" removed.'); }
      loadUsers();
    })
    .catch(function(e) { showStatus('Error: ' + e.message, true); });
  });
}

// SM642: display only. Nothing looks an account up by this, and no grant,
// credential or audit entry references it - which is what lets surfaces adopt
// it one at a time without any un-adopted surface being wrong.
function saveDisplayName(user) {
  var inp = document.getElementById('dn-' + user);
  var msg = document.getElementById('dnmsg-' + user);
  apiCall({ action: 'settings-set', username: user, key: 'display_name', value: (inp && inp.value) || '' })
    .then(function(d) {
      if (!d.ok) { if (msg) msg.textContent = d.error || 'Failed.'; return; }
      if (msg) msg.textContent = 'Saved.';
      if (rowsByUser[user]) rowsByUser[user].settings.display_name = (inp && inp.value) || '';
      loadUsers();
    })
    .catch(function(e) { if (msg) msg.textContent = 'Error: ' + e.message; });
}

// Save the free-text annotation (comment) for an account.
function saveComment(user) {
  var inp = document.getElementById('note-' + user);
  var msg = document.getElementById('notemsg-' + user);
  function say(t, ok) { if (msg) { msg.textContent = t; msg.className = 'mg-status ' + (ok ? 'mg-status-success' : 'mg-status-error'); } }
  apiCall({ action: 'settings-set', username: user, key: 'comment', value: (inp && inp.value) || '' })
    .then(function(d) { if (!d.ok) { say(d.error, false); return; } say('Saved.', true); })
    .catch(function(e) { say('Error: ' + e.message, false); });
}

// Save the contact email (for emailed setup/reset links).
function saveEmail(user) {
  var inp = document.getElementById('email-' + user);
  var msg = document.getElementById('emailmsg-' + user);
  function say(t, ok) { if (msg) { msg.textContent = t; msg.className = 'mg-status ' + (ok ? 'mg-status-success' : 'mg-status-error'); } }
  apiCall({ action: 'settings-set', username: user, key: 'email', value: (inp && inp.value) || '' })
    .then(function(d) { if (!d.ok) { say(d.error, false); return; } say('Saved.', true); })
    .catch(function(e) { say('Error: ' + e.message, false); });
}

// SM1363 (ruling 196): the phone text notices go to (the webhook route).
function savePhone(user) {
  var inp = document.getElementById('phone-' + user);
  var msg = document.getElementById('phonemsg-' + user);
  function say(t, ok) { if (msg) { msg.textContent = t; msg.className = 'mg-status ' + (ok ? 'mg-status-success' : 'mg-status-error'); } }
  apiCall({ action: 'settings-set', username: user, key: 'phone', value: (inp && inp.value) || '' })
    .then(function(d) { if (!d.ok) { say(d.error, false); return; } say('Saved.', true); })
    .catch(function(e) { say('Error: ' + e.message, false); });
}

// --- SM072: setup links + account expiry ---

// Mint a one-time setup link to hand to the user; reset=true also revokes
// the current credential first (Reset credential). The operator never sees
// the secret the user will set.
function setupLink(user, reset) {
  var box = document.getElementById('setup-' + user);
  function show(html) { if (box) { box.style.display = 'block'; box.innerHTML = html; } }
  apiCall({ action: 'claim-create', username: user, revoke: reset ? 1 : 0 })
    .then(function(d) {
      if (!d.ok) { show('<span class="mg-status-error">' + escHtml(d.error) + '</span>'); return; }
      var link = location.origin + '/claim?u=' + encodeURIComponent(user) + '&c=' + encodeURIComponent(d.claim);
      var what = d.purpose === 'mint-token'
        ? 'Opening the link mints this account a token.'
        : 'The user sets their own password when they open it.';
      show('<div class="mg-muted">' + (reset ? 'Current credential revoked. ' : '') + what +
        ' Single-use, expires in 24h &mdash; copy it now.</div>' +
        '<code class="mg-code" id="setuplink-' + user + '">' + escHtml(link) + '</code>' +
        '<button class="mg-btn mg-btn-sm mg-btn-copy" onclick="copyText(\'setuplink-' + user + '\')">Copy</button>');
    })
    .catch(function(e) { show('<span class="mg-status-error">Error: ' + escHtml(e.message) + '</span>'); });
}

// Cancel an outstanding setup link (clears the pending claim; the account and
// its current credential are untouched).
function cancelSetupLink(user) {
  mgConfirm('Cancel the outstanding setup link for "' + user + '"? Its URL stops working immediately. The account and its current credential are untouched.',
    { danger: true, ok: 'Cancel link' }).then(function(__ok) {
    if (!__ok) return;
    apiCall({ action: 'claim-cancel', username: user })
      .then(function(d) {
        if (!d.ok) { showStatus(d.error, true); return; }
        showStatus(d.cancelled ? ('Setup link for "' + user + '" cancelled.') : 'No outstanding link.');
        loadUsers();
      })
      .catch(function(e) { showStatus('Error: ' + e.message, true); });
  });
}

// epoch -> YYYY-MM-DD for the date input (local time).
function expiryDate(epoch) {
  if (!epoch) return '';
  var d = new Date(epoch * 1000);
  return d.getFullYear() + '-' + ('0' + (d.getMonth() + 1)).slice(-2) + '-' + ('0' + d.getDate()).slice(-2);
}

function setExpiry(user) {
  var inp = document.getElementById('exp-' + user);
  var msg = document.getElementById('expmsg-' + user);
  function say(t, ok) { if (msg) { msg.textContent = t; msg.className = 'mg-status ' + (ok ? 'mg-status-success' : 'mg-status-error'); } }
  var v = inp && inp.value;
  if (!v) { say('Pick a date, or use Clear.', false); return; }
  var epoch = Math.floor(new Date(v + 'T23:59:59').getTime() / 1000);   // end of the chosen day
  apiCall({ action: 'settings-set', username: user, key: 'expires_at', value: String(epoch) })
    .then(function(d) { if (!d.ok) { say(d.error, false); return; } say('Expires ' + v + '.', true); })
    .catch(function(e) { say('Error: ' + e.message, false); });
}

function clearExpiry(user) {
  var inp = document.getElementById('exp-' + user);
  var msg = document.getElementById('expmsg-' + user);
  apiCall({ action: 'settings-set', username: user, key: 'expires_at', value: '' })
    .then(function(d) {
      if (msg) { msg.textContent = d.ok ? 'No expiry.' : d.error; msg.className = 'mg-status ' + (d.ok ? 'mg-status-success' : 'mg-status-error'); }
      if (d.ok && inp) inp.value = '';
    })
    .catch(function(e) {});
}

// Rename an account (credentials, settings, groups, provenance all move).
function renameUser(user) {
  var inp = document.getElementById('rename-' + user);
  var msg = document.getElementById('renmsg-' + user);
  function say(t, ok) { if (msg) { msg.textContent = t; msg.className = 'mg-status ' + (ok ? 'mg-status-success' : 'mg-status-error'); } }
  var to = ((inp && inp.value) || '').trim();
  if (!to) { say('New username required.', false); return; }
  apiCall({ action: 'rename', username: user, to: to })
    .then(function(d) { if (!d.ok) { say(d.error, false); return; } say('Renamed.', true); loadUsers(); })
    .catch(function(e) { say('Error: ' + e.message, false); });
}

// Abandon a pending 2FA setup (clears the unconfirmed secret; nothing was ever
// enforced).
function cancel2fa(user) {
  apiCall({ action: 'mfa-disable', username: user })
    .then(function(d) {
      var box = document.getElementById('mfa-' + user);
      if (box) { box.style.display = 'none'; box.innerHTML = ''; }
      showStatus(d.ok ? 'Two-factor setup cancelled.' : (d.error || 'Cancel failed'), !d.ok);
      loadUsers();
    })
    .catch(function(e) { showStatus('Error: ' + e.message, true); });
}

// SM1352: every passkey of the account goes (a lost phone), and its sessions with them.
function wipePasskeys(user) {
  var msg = document.getElementById('pkmsg-' + user);
  mgConfirm('Remove all passkeys of "' + user + '"? They can add new ones on their account page, and every session of the account is signed out.', { danger: true, ok: 'Remove all passkeys' }).then(function(__ok) {
    if (!__ok) return;
    apiCall({ action: 'passkey-wipe', username: user })
    .then(function(d) {
      if (msg) { msg.textContent = d.ok ? ('Removed ' + d.removed + '.') : d.error; msg.className = 'mg-status ' + (d.ok ? 'mg-status-success' : 'mg-status-error'); }
      loadUsers();
    })
    .catch(function(e) {});
  });
}

function disable2fa(user) {
  var msg = document.getElementById('mfamsg-' + user);
  mgConfirm('Reset two-factor for "' + user + '"? They can set it up again on their account page, and their other sessions are signed out.', { danger: true, ok: 'Reset 2FA' }).then(function(__ok) {
    if (!__ok) return;
    apiCall({ action: 'mfa-disable', username: user })
    .then(function(d) {
      if (msg) { msg.textContent = d.ok ? 'Disabled.' : d.error; msg.className = 'mg-status ' + (d.ok ? 'mg-status-success' : 'mg-status-error'); }
      loadUsers();
    })
    .catch(function(e) {});
  });
}

// Add-user group picker: the same "pick none-or-many from a list" token widget
// the Groups page uses for members. newUserGroups holds the staged selection,
// as plain names (what group-add takes); SM1014: shown and offered as @name.
var newUserGroups = [];
function populateAddUserGroups() { renderNewUserGroups(); }
function renderNewUserGroups() {
  var toks = document.getElementById('new-group-tokens');
  var dl   = document.getElementById('new-group-input');
  if (!toks) return;
  toks.innerHTML = newUserGroups.length
    ? newUserGroups.map(function(g) {
        return '<span class="mg-token">' + escHtml(mgGroupLabel(g)) +
          '<button type="button" class="mg-token-x" title="Remove ' + escHtml(mgGroupLabel(g)) + '" onclick="removeNewUserGroup(\'' + escHtml(g) + '\')">&times;</button></span>';
      }).join('')
    : '<span class="mg-tokens-empty">No groups selected (optional).</span>';
  // SM305: the picker is a <select> now, so it carries a placeholder option and
  // its options are the groups NOT already staged - the same filter as before,
  // rendered into the control the rest of the manager uses.
  if (dl) {
    var avail = Object.keys(allGroups).sort().filter(function(g) { return newUserGroups.indexOf(g) === -1; });
    dl.innerHTML = '<option value="">add a group&hellip;</option>'
      + avail.map(function(g) {
          return '<option value="' + escHtml(mgGroupLabel(g)) + '">' + escHtml(mgGroupLabel(g)) + '</option>';
        }).join('');
  }
}
function addNewUserGroup(g) { if (g && allGroups[g] && newUserGroups.indexOf(g) === -1) { newUserGroups.push(g); renderNewUserGroups(); } }
function removeNewUserGroup(g) { newUserGroups = newUserGroups.filter(function(x) { return x !== g; }); renderNewUserGroups(); }
function addNewUserGroupFromInput() {
  var inp = document.getElementById('new-group-input');
  var g = mgGroupName(inp && inp.value);
  if (!g) return;
  if (!allGroups[g]) { showStatus('No such group: ' + mgGroupLabel(g), true); return; }
  addNewUserGroup(g);
  if (inp) inp.value = '';
}

// Fill the "Create under" parent dropdown from accounts that can own sub-users.
function populateAddUserParents() {
  var sel = document.getElementById('new-parent');
  if (!sel) return;
  var cur = sel.value;
  // "Managed by you" (the operator) is the default and creates the account owned
  // by you - the same place "Reassign" moves a user "under the manager". A
  // top-level account has no owner. Other listed accounts can also own sub-users.
  var opts = '';
  if (ME) opts += '<option value="' + escHtml(ME) + '">Managed by you (' + escHtml(ME) + ')</option>';
  opts += '<option value="">Top-level (standalone, no owner)</option>';
  opts += parentList.filter(function(p) { return p !== ME; })
    .map(function(p) { return '<option value="' + escHtml(p) + '">under ' + escHtml(p) + '</option>'; }).join('');
  sel.innerHTML = opts;
  // Default to "Managed by you" on first populate (cur is '' before any choice,
  // which would otherwise select Top-level).
  sel.value = ( cur || (ME ? ME : '') );
}

function addUser() {
  var username = document.getElementById('new-username').value.trim();
  var type = document.getElementById('new-type').value;            // human | ai
  var parent = document.getElementById('new-parent').value;        // '' = top-level
  // Flush a PENDING group selection: picking a group in the input and clicking
  // "Add user" without Enter/the picker's Add left the choice unstaged, so the
  // account was silently created with no groups (field report 2026-07-13). A
  // valid pending name is staged now; an unresolved one blocks the create
  // rather than being silently dropped.
  var ginp = document.getElementById('new-group-input');
  var pending = mgGroupName(ginp && ginp.value);
  if (pending) {
    if (!allGroups[pending]) { showStatus('No such group: ' + mgGroupLabel(pending) + ' - fix or clear the group box.', true); return; }
    addNewUserGroup(pending);
    ginp.value = '';
  }
  var gl = newUserGroups.slice();
  if (!username) { showStatus('Username required.', true); return; }
  // Accounts are created with no password - credentials are set afterward
  // from the card (Generate setup link, or Generate credential). A parent
  // makes this a sub-user (owned by that account); otherwise top-level.
  var req = parent
    ? { action: 'account-create', username: username, password: '', created_by: parent }
    : { action: 'add', username: username, password: '' };
  apiCall(req)
    .then(function(d) {
      if (!d.ok) { showStatus(d.error, true); return; }
      // Follow-up steps must not fail silently: a refused call is thrown so
      // the catch below reports it (it also lands in the audit trail).
      var step = function(r, what) {
        return function() {
          return apiCall(r).then(function(d2) {
            if (!d2.ok) throw new Error(what + ': ' + d2.error);
          });
        };
      };
      var chain = Promise.resolve();
      gl.forEach(function(g) { chain = chain.then(step({ action: 'group-add', username: username, group: g }, 'group ' + mgGroupLabel(g))); });
      if (type === 'ai') {
        // backend account: no interactive login - the card then leads with
        // Generate setup link / onboarding brief. Capabilities (WebDAV etc.)
        // come from its groups; there is nothing per-account to grant.
        chain = chain.then(step({ action: 'settings-set', username: username, key: 'ui', value: 'off' }, 'interactive login off'));
      }
      chain.then(function() {
        var where = parent ? (' under "' + parent + '"') : '';
        showStatus(type === 'ai'
          ? ('AI account "' + username + '" added' + where + ' - open its card to Generate a setup link or onboarding brief.')
          : ('User "' + username + '" added' + where + ' - use Generate setup link in its card so they set their own password.'));
        document.getElementById('new-username').value = '';
        newUserGroups = []; renderNewUserGroups();
        loadUsers();
      }).catch(function(e) {
        showStatus('User "' + username + '" added, but a follow-up step failed - ' + e.message, true);
        loadUsers();
      });
    })
    .catch(function(e) { showStatus('Error: ' + e.message, true); });
}

function copyText(id) {
  var el = document.getElementById(id);
  if (el && navigator.clipboard) navigator.clipboard.writeText(el.textContent).then(function() { showStatus('Copied.'); });
}

(function() {
  var findBox = document.getElementById('user-find');
  if (findBox) findBox.addEventListener('input', onUserFindInput);
})();
loadUsers();
</script>

<!-- component styles consolidated into manager.css (SM109 phase 3) -->

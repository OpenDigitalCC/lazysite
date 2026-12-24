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
<div id="user-find-open" class="mg-note mg-note-info" style="display:none;"></div>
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
on their own pages (under Access in the menu). Each account is edited on its own
page: choose Edit on its row, or find it above and open it. You can assign a user
to groups there.
</p>

<script src="/manager/assets/manager-users.js?v=[% lazysite_version %]"></script>
<script>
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
// over since. SM1653: an account is opened on its own page (/manager/user), which
// reads the one account itself; the list no longer asks for one by name.
var USERS_FIND_PAUSE = 300;
var usersFind = '';
var usersFindSeq = 0;
var usersFindTimer = null;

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

function onUserFindInput() {
  clearTimeout(usersFindTimer);
  usersFindTimer = setTimeout(function() {
    var box = document.getElementById('user-find');
    var text = box ? box.value.trim() : '';
    if (text === usersFind) return;
    usersFind = text;
    // The text changed: an answer still on its way for the old text is dropped
    // (the counter), the old cursor goes, the link to a match goes, and "Show more"
    // is hidden until the new answer is drawn.
    usersFindSeq++;
    usersLoaded = []; usersNext = ''; usersNextFind = ''; usersTotal = 0;
    showFindOpen([]);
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
  // SM1369 X2 (H-7): the labels of the capabilities the site's extensions declare,
  // which a row's role tooltip names (PERM_LABELS, core's list, does not carry them).
  loadChannelServices();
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
  var seq = ++usersFindSeq;
  // A request that fails leaves no rows of an older text under this one: the
  // list area says so, in one line of text.
  function listFailed(msg) {
    loadDone();
    showStatus(msg, true);
    if (cursor || usersDrawnFind === sentFind) return;   // the rows shown are for this text: they stay
    usersDrawnFind = null;
    usersLoaded = []; usersNext = ''; usersNextFind = ''; usersTotal = 0;
    showFindOpen([]);
    document.getElementById('user-list').innerHTML = '<div class="mg-note mg-note-warn">' + escHtml(msg) + '</div>';
    renderUsersMore();
  }
  apiCall(ask).then(function(d) {
    loadDone();
    if (seq !== usersFindSeq) return;   // a later request (another load or text) has the say: this answer is dropped
    if (!d.ok) { listFailed(d.error || 'Failed to load users.'); return; }
    // SM906 remainder, the groups, who is asking: read by the one function both pages use.
    applyUsersReply(d);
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
    return;
  }
  if (!rows.length) {
    list.innerHTML = '<div class="mg-empty" style="padding:0.75rem;">'
      + (usersFind ? 'No account name contains &ldquo;' + escHtml(usersFind) + '&rdquo;' : 'No users') + '</div>';
    showFindOpen([]);
    return;
  }
  var byUser = {};
  rows.forEach(function(r) { byUser[r.user] = r; });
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
  list.innerHTML = roots.map(function(r) { return node(r, ''); }).join('');
  showFindOpen(rows);
}

// SM1653: the account editor is its own page (/manager/user?name=NAME), reached by a
// link from a row or from a find. /manager/users?user=NAME, the SM1637 address that
// may be bookmarked or linked from mail, goes to it. True when it did. A malformed
// %-sequence names no account.
function legacyUserRedirect() {
  var m = location.search.match(/[?&]user=([^&]+)/);
  if (!m) return false;
  var u;
  try { u = decodeURIComponent(m[1]); } catch (e) { return false; }
  location.replace(accountUrl(u));
  return true;
}

// SM1653: a match of the find box opens the account page. Every row has its own link
// to it; when the text names one account (exactly, any case) or has one match, a
// line above the list says so and the Enter key goes there.
function showFindOpen(rows) {
  var box = document.getElementById('user-find-open');
  if (!box) return;
  box.textContent = '';
  box.style.display = 'none';
  if (!usersFind) return;
  var low = usersFind.toLowerCase();
  var hit = rows.filter(function(r) { return String(r.user).toLowerCase() === low; })[0]
         || (rows.length === 1 ? rows[0] : null);
  if (!hit) return;
  var a = document.createElement('a');
  a.href = accountUrl(hit.user);
  a.textContent = 'Open the account page of ' + hit.user;
  box.appendChild(a);
  box.style.display = '';
}

function onUserFindKey(e) {
  if (e.key !== 'Enter') return;
  var box = document.getElementById('user-find');
  var open = document.getElementById('user-find-open');
  var a = open && open.children[0];
  if (a && box && box.value.trim() === usersFind) location.href = a.href;
}

// SM144: the TREE ROW is for *selecting* an account. ONE line per account -
// name, role, lineage, and its Edit link, all visible at once (no
// expand-to-reveal step). Sub-users nest beneath as an indented tree; a parent
// row is a <details> so its sub-tree can be collapsed, but the row itself is
// always a single line. SM1653: Edit is a link to the account's own page
// (/manager/user), which never nests - so the tree can go arbitrarily deep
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
  // editor is ONLY the Edit link; the name no longer doubles as it (field
  // report: name-opens-modal was confusing). stopPropagation keeps the link's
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
    '<a class="mg-btn mg-btn-sm mg-configbtn" data-cfg="' + ue + '" href="' + escHtml(accountUrl(u)) + '" ' +
    'onclick="event.stopPropagation()">Edit</a>';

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

(function() {
  var findBox = document.getElementById('user-find');
  if (findBox) { findBox.addEventListener('input', onUserFindInput); findBox.addEventListener('keydown', onUserFindKey); }
})();
if (!legacyUserRedirect()) loadUsers();
</script>

<!-- component styles consolidated into manager.css (SM109 phase 3) -->

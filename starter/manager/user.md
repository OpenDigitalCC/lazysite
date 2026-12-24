---
title: User account
auth: manager
search: false
query_params:
  - name
---

<div id="status" class="mg-status"></div>

<p class="mg-card-subtitle"><a href="/manager/users">&larr; Users</a></p>

<div id="account-missing" class="mg-note mg-note-warn" style="display:none;"></div>

<!-- SM1653: the account editor is its own page. It was the full-width sheet of the
     Users list (SM144); it is opened by a link from the list or from anywhere that
     names an account, and it reads the one account it shows from the server. -->
<div id="account-card" class="mg-card">
<div class="mg-card-header"><span id="account-title" class="mg-card-title">Account</span></div>
<div id="account-body" class="mg-card-body"><div class="mg-empty">Loading...</div></div>
</div>

<script src="/manager/assets/manager-users.js?v=[% lazysite_version %]"></script>
<script>
// SM1653: the account editor is its own page, /manager/user?name=NAME. It loads from
// its address alone: it asks the server for the ONE account (users-page with `user`,
// which also answers the groups the pickers are built from and who is asking), for
// the channel services (the capability grid's dormant flags), and the start-page
// control asks for its own choices. It never asks for a page of accounts.
//
// The address carries the name through encodeURIComponent, so any account name
// (an @, dots, capitals) goes through it. A `+` in the address is a plus, not a
// space: an account name can hold one, and none holds a space.
var DAV_BASE = location.origin + '/dav';
var account = null;       // the row of the account on the page: {user, settings, roles}
var accountSubs = [];     // the names of the accounts directly under it
var accountMoveUnder = null;  // SM1656: the accounts a confined caller may move it under; null for any other
var accountLoadId = 0;    // the read in flight: an answer to an older one is dropped

function accountNameFromUrl() {
  var m = location.search.match(/[?&]name=([^&]*)/);
  if (!m) return '';
  try { return decodeURIComponent(m[1]); } catch (e) { return ''; }   // a malformed %-sequence names no account
}

// The row of `user` while it is the account on the page (the controls take a name).
function accountRow(user) { return account && account.user === user ? account : null; }

// One line in place of the editor, as text, with the way back to the list. It is for
// an account that is not there and for a read the server refused: no data of the
// account is drawn.
function showAccountProblem(text) {
  account = null;
  var note = document.getElementById('account-missing');
  note.textContent = text + ' ';
  var back = document.createElement('a');
  back.href = '/manager/users';
  back.textContent = 'Back to the list of accounts';
  note.appendChild(back);
  note.style.display = '';
  document.getElementById('account-card').style.display = 'none';
}

// Held state that decides what to do (account.settings, read by connectAs) is read
// again first when a read after a save failed and left it stale. True when the held
// state is the server's; when the read fails again it says so and the action is not done.
function freshAccount() {
  if (!accountStale) return Promise.resolve(true);
  return reloadAccount().then(function(ok) {
    if (!ok) showStatus('The account could not be read again, so nothing was done. Try again.', true);
    return ok;
  });
}

// Read the one account, then draw it. A change ends in this, so what the page shows
// after a save is what the server holds. Resolves when drawn (or when the answer was
// dropped or refused). `fresh` names fields whose text is to come from the read and
// not from what was typed (the field that was just saved).
//
// Two kinds of failure. Before the editor is on screen (the page was opened), a read
// that fails leaves a problem line and no account. With the editor on screen (a
// change was saved and the read that follows it failed) the editor stays as it is and
// the problem is a message: the change WAS saved, and the editor still holds what the
// person was doing.
// accountStale: a read after a save failed, so what is held of the account may not be
// what the server has. The next action that decides from held settings reads again first.
var accountStale = false;
function reloadAccount(fresh) {
  var name = accountNameFromUrl();
  var myId = ++accountLoadId;
  var drawn = !!account;
  function problem(text) { if (drawn) { accountStale = true; showStatus(text, true); } else showAccountProblem(text); }
  return apiCall({ action: 'users-page', user: name }).then(function(d) {
    if (myId !== accountLoadId) return false;
    if (!d.ok) { problem(d.error || 'The account could not be read.'); return false; }
    // SM1637: an account no page lists answers ok with no row.
    var row = (d.users || []).filter(function(r) { return r && r.user === name; })[0];
    if (!row) { problem('There is no account named "' + name + '".'); return false; }
    applyUsersReply(d);
    account = row;
    accountStale = false;
    accountSubs = Array.isArray(d.sub_users) ? d.sub_users : [];
    accountMoveUnder = Array.isArray(d.move_under) ? d.move_under : null;
    document.getElementById('account-missing').style.display = 'none';
    document.getElementById('account-card').style.display = '';
    renderAccount(fresh);
    return true;
  }).catch(function(e) { if (myId === accountLoadId) problem('Failed to load the account: ' + e.message); return false; });
}

// What a redraw must not destroy. The server will not show these again, so they are
// carried over as they are (moved, not rebuilt): the credential just made (cred-), the
// setup link (setup-), and the connect panel with its pairing code (onb-). (The mfa-
// element is never filled on this page: the 2FA secret is shown to the person on their
// own /account page, so it is not carried.)
var ONCE_SHOWN = ['cred-', 'setup-', 'onb-'];

// What a once-shown panel shows goes untrue when an action changes what it is about.
// One helper empties and hides the panels named, so the redraw does not carry them:
//   cred-   a password saved or a new credential made (each overwrites the credential),
//           a setup link that revokes the credential (reset), the account disabled
//   setup-  the link cancelled, the account disabled
//   onb-    the account disabled (it can use no connect code or pairing brief)
//   mfa-    2FA reset or setup cancelled
function clearOnceShown(user, prefixes) {
  prefixes.forEach(function(p) {
    var box = document.getElementById(p + user);
    if (box) { box.style.display = 'none'; box.innerHTML = ''; }
  });
}

// (Re)draw the page from `account`. ONE mechanism, used by every save: the body is
// built again from the fresh read, and then what the person had is put back, namely
// the once-shown panels above, the text typed in a field and not saved (every field
// but those named in `fresh`), which <details> were open, the focused field and its
// caret, and the scroll position.
function renderAccount(fresh) {
  var user = account.user, s = account.settings || {};
  var ui = (s.ui === undefined || s.ui === null) ? true : !!s.ui;
  var lineage = lineageText(user, parentOfSettings(s));
  var body = document.getElementById('account-body');
  fresh = fresh || {};

  var kept = {}, typed = {}, opened = [], focus = null;
  var pickEl = document.getElementById('reassign-' + user), picked = pickEl ? pickEl.value : '';
  var scrollY = window.pageYOffset || 0;
  ONCE_SHOWN.forEach(function(p) {
    var el = document.getElementById(p + user);
    if (el && el.parentNode) kept[p + user] = el;
  });
  Array.prototype.forEach.call(body.querySelectorAll('input, textarea'), function(el) {
    var type = (el.type || 'text').toLowerCase();
    if (!el.id || type === 'checkbox' || type === 'radio' || type === 'button') return;
    // A field whose own save was sent shows what the server holds, unless its text has
    // changed since the save was sent: then the newer text is kept, unsaved.
    if (Object.prototype.hasOwnProperty.call(fresh, el.id)) {
      if (el.value !== fresh[el.id]) typed[el.id] = el.value;
      return;
    }
    if (el.value !== el.defaultValue) typed[el.id] = el.value;
  });
  Array.prototype.forEach.call(body.querySelectorAll('details'), function(d, i) { if (d.open) opened.push(i); });
  var active = document.activeElement;
  if (active && active.id && body.contains(active)) {
    focus = { id: active.id, start: active.selectionStart, end: active.selectionEnd };
  }

  document.getElementById('account-title').innerHTML =
    'Configuring ' + escHtml(user) +
    ' <span class="mg-sheet-sub">' + (ui ? 'human' : 'AI') + ' &middot; ' + lineage + '</span>';
  body.innerHTML = accountSettingsHtml(account);

  Object.keys(kept).forEach(function(id) {
    var fresh_el = document.getElementById(id);
    if (fresh_el && fresh_el.parentNode) fresh_el.parentNode.replaceChild(kept[id], fresh_el);
  });
  Object.keys(typed).forEach(function(id) {
    var el = document.getElementById(id);
    if (el) el.value = typed[id];
  });
  if (picked) { var ps = document.getElementById('reassign-' + user); if (ps) ps.value = picked; }
  if (opened.length) {
    var ds = body.querySelectorAll('details');
    opened.forEach(function(i) { if (ds[i]) ds[i].open = true; });
  }
  if (window.mgStartPageControl) { mgStartPageControl(document.getElementById('start-' + user), user); }
  if (focus) {
    var fe = document.getElementById(focus.id);
    if (fe && fe.focus) {
      fe.focus();
      if (focus.start != null && fe.setSelectionRange) { try { fe.setSelectionRange(focus.start, focus.end); } catch (e) {} }
    }
  }
  if (window.scrollTo && scrollY) window.scrollTo(0, scrollY);
}

// A change was saved: draw the account again from a fresh read of it (the field that
// was saved, whose text was `sent`, shows what the server holds unless it was typed in since), then say what happened beside the control
// (the redraw replaces the line the control had). The saved text is said whether or
// not the read succeeded: the change was saved either way.
function savedAs(msgId, text, sent) {
  var fresh = {};
  if (sent !== undefined) fresh[msgId.replace(/msg-/, '-')] = sent;
  return reloadAccount(fresh).then(function() {
    var m = document.getElementById(msgId);
    if (m && text) { m.textContent = text; m.className = 'mg-status mg-status-success'; }
  });
}

// "Move under" is a <select> built by mgPrincipalSelect (SM305: a principal is named in
// a <select>, never typed). The page holds one account, so the accounts to pick from
// are not read when it opens: the first time the control is focused it asks once for
// the names (`list`, names only, no paging, no settings) and fills the options from
// them; a read that fails says so and the next focus asks again. The account itself is
// never offered, and no group is. The server still refuses an unknown parent and a
// cycle, in words the page shows.
//
// SM1656: a delegate (a caller the server confines) may move an account only under itself
// or an account it manages, so it is offered those and no others: the `move_under` the
// account's own read answers (the server works it out, less the account and its own
// sub-tree), with no `list` asked. The server says which caller it is: the key is there
// for a confined caller and absent for any other (an operator, a manage_users holder), who
// is offered every account by `list`, as before. The server refuses any other parent
// whatever the page offers.
var parentNames = null, parentLoading = false;
var PARENT_PLACEHOLDER = 'move under (choose an account)';
function parentChoices(user) {
  if (Array.isArray(accountMoveUnder)) return accountMoveUnder.slice();
  return parentNames ? parentNames.filter(function(n) { return n !== user; }) : [];
}
function parentSelectHtml(user) {
  mgSetPrincipals(parentChoices(user), []);
  return mgPrincipalSelect({ id: 'reassign-' + user, only: 'users', placeholder: PARENT_PLACEHOLDER,
    onfocus: 'loadParents(' + JSON.stringify(user) + ')' });
}
function fillParents(user) {
  var sel = document.getElementById('reassign-' + user);
  if (!sel) return;
  var keep = sel.value;
  mgSetPrincipals(parentChoices(user), []);
  sel.innerHTML = '<option value="">' + PARENT_PLACEHOLDER + '</option>' +
    mgPrincipalOptions({ only: 'users', selected: keep });
}
function loadParents(user) {
  if (Array.isArray(accountMoveUnder)) return;
  if (parentNames || parentLoading) return;
  parentLoading = true;
  var sel = document.getElementById('reassign-' + user);
  if (sel) sel.innerHTML = '<option value="">Loading...</option>';
  function failed(text) {
    parentLoading = false;
    var s = document.getElementById('reassign-' + user);
    if (s) s.innerHTML = '<option value="">' + PARENT_PLACEHOLDER + '</option>';
    showStatus('The accounts to move under could not be listed: ' + text, true);
  }
  apiCall({ action: 'list' }).then(function(d) {
    if (!d.ok || !Array.isArray(d.users)) { failed(d.error || 'no answer'); return; }
    parentLoading = false;
    parentNames = d.users.map(function(r) { return typeof r === 'string' ? r : r && r.user; })
      .filter(function(n) { return typeof n === 'string' && n.length; });
    fillParents(user);
  }).catch(function(e) { failed(e.message); });
}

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

function groupsForUser(user) {
  var out = [];
  Object.keys(allGroups).forEach(function(g) {
    var m = Array.isArray(allGroups[g]) ? allGroups[g] : [];
    if (m.indexOf(user) !== -1) out.push(g);
  });
  return out;
}

// Wrap a card section in a bounded box with a heading.
function sec(title, inner) {
  return '<div class="mg-box"><div class="mg-sec">' + title + '</div>' + inner + '</div>';
}

// The one-line "who is this" for an account. A sub-user names its parent; a
// top-level account names its role and how many sub-users hang off it (the
// sub-accounts the server named for this account).
function lineageText(user, parentName) {
  if (parentName) return 'sub-user of ' + escHtml(parentName);
  var n = accountSubs.length;
  return n > 0 ? ('top-level account · ' + n + ' sub-user' + (n > 1 ? 's' : '')) : 'top-level account';
}

// The EDITOR CONTENT (configuring): every setting for ONE account. Rendered into
// the page by renderAccount (SM1653; it was the Users list's full-width sheet,
// SM144). Only one account's settings exist in the DOM at a time, so the
// per-field ids stay unique.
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
    // SM1653: this page holds ONE account, so the places to move it under cannot be
    // listed from the rows of a loaded list as the modal did (every loaded account,
    // in tree order, its own sub-tree left out). The new parent is NAMED: the server
    // refuses a name that is no account and a name inside the account's own
    // sub-tree (a cycle), as it did for the list. The parent is picked in a <select>
    // from mgPrincipalSelect (SM305), filled when the control is first used.
    // SM194: "promote to top level" (clear managed_by) is an operator-only choice,
    // offered only when the account is not already top-level.
    ac += '<div class="mg-line"><span class="mg-line-lbl">Parent</span>' +
      '<code class="mg-code">' + escHtml(owner) + '</code>' +
      parentSelectHtml(u) +
      '<button class="mg-btn mg-btn-sm" onclick="reassignUser(\'' + ue + '\')">Move</button>' +
      ( (amOperator && !s.top_level)
        ? '<button class="mg-btn mg-btn-sm" onclick="promoteUser(\'' + ue + '\')">&uarr; Make top level (no parent)</button>' : '' ) +
      '</div>';
    // The accounts directly under this one, each a link to its own page.
    ac += '<div class="mg-line"><span class="mg-line-lbl">Sub-accounts</span>' +
      ( accountSubs.length
        ? accountSubs.map(function(x) { return '<a href="' + escHtml(accountUrl(x)) + '">' + escHtml(x) + '</a>'; }).join(', ')
        : '<span class="mg-muted">none</span>' ) +
      '</div>';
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
      reloadAccount();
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
      reloadAccount();   // SM1653: what the page shows is what the server holds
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
      clearOnceShown(user, ['cred-']);   // the password replaced the credential it showed
      say('Password updated.', true);
      savedAs('pwmsg-' + user, 'Password updated.', pw);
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
  // A read after a save failed: the settings held may not be the server's. Read the
  // account again first, and go on only when that worked.
  if (accountStale) {
    freshAccount().then(function(ok) { if (ok) connectAs(user, client); });
    return;
  }
  var hint =document.getElementById('connhint-' + user);
  // The account's settings, from the same row the page renders from -
  // there is one source and this uses it, rather than a second cache that
  // could disagree with what is on screen.
  var st   = (accountRow(user) || {}).settings || {};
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
        if (accountRow(user)) {
          accountRow(user).settings = accountRow(user).settings || {};
          accountRow(user).settings[need] = true;
        }
        showStatus('Added ' + user + ' to ' + mgGroupLabel(group) + '.');
        // the same re-read every save ends in, so the Groups ticks are what the server has
        reloadAccount().then(function() { connectAsChannelled(user, client); });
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
      // a disabled account can use no credential, setup link or connect code on show
      if (!disabled) clearOnceShown(user, ['cred-', 'setup-', 'onb-']);
      reloadAccount();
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
  if (!to) { showStatus('Choose an account to move under.', true); return; }
  apiCall({ action: 'account-reassign', username: user, to: to })
    .then(function(d) {
      if (!d.ok) { showStatus(d.error, true); return; }
      showStatus('Reassigned "' + user + '" to "' + to + '".');
      reloadAccount();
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
        reloadAccount();
      })
      .catch(function(e) { showStatus('Error: ' + e.message, true); });
  });
}

// SM194: toggle scope emancipation (the explicit, separate lift of the created_by
// ceiling). Operator-only. created_by is never rewritten.
function toggleScopeIndependent(user, on) {
  apiCall({ action: 'account-scope-independent', username: user, value: on ? 1 : 0 })
    .then(function(d) {
      if (!d.ok) { showStatus(d.error, true); reloadAccount(); return; }  // reload to revert the checkbox
      showStatus('"' + user + '" content access is ' + (on
        ? 'no longer capped by its creator: its own domain grants alone decide its reach.'
        : 'limited again by the account that created it.'));
      reloadAccount();   // SM233: refresh so the ceiling line reflects the new state
    })
    .catch(function(e) { showStatus('Error: ' + e.message, true); reloadAccount(); });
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
      location.href = '/manager/users';   // SM1653: the account is gone; the list is where a person goes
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
  var sent = (inp && inp.value) || '';
  apiCall({ action: 'settings-set', username: user, key: 'display_name', value: sent })
    .then(function(d) {
      if (!d.ok) { if (msg) msg.textContent = d.error || 'Failed.'; return; }
      if (msg) msg.textContent = 'Saved.';
      savedAs('dnmsg-' + user, 'Saved.', sent);
    })
    .catch(function(e) { if (msg) msg.textContent = 'Error: ' + e.message; });
}

// Save the free-text annotation (comment) for an account.
function saveComment(user) {
  var inp = document.getElementById('note-' + user);
  var msg = document.getElementById('notemsg-' + user);
  function say(t, ok) { if (msg) { msg.textContent = t; msg.className = 'mg-status ' + (ok ? 'mg-status-success' : 'mg-status-error'); } }
  var sent = (inp && inp.value) || '';
  apiCall({ action: 'settings-set', username: user, key: 'comment', value: sent })
    .then(function(d) { if (!d.ok) { say(d.error, false); return; } say('Saved.', true); savedAs('notemsg-' + user, 'Saved.', sent); })
    .catch(function(e) { say('Error: ' + e.message, false); });
}

// Save the contact email (for emailed setup/reset links).
function saveEmail(user) {
  var inp = document.getElementById('email-' + user);
  var msg = document.getElementById('emailmsg-' + user);
  function say(t, ok) { if (msg) { msg.textContent = t; msg.className = 'mg-status ' + (ok ? 'mg-status-success' : 'mg-status-error'); } }
  var sent = (inp && inp.value) || '';
  apiCall({ action: 'settings-set', username: user, key: 'email', value: sent })
    .then(function(d) { if (!d.ok) { say(d.error, false); return; } say('Saved.', true); savedAs('emailmsg-' + user, 'Saved.', sent); })
    .catch(function(e) { say('Error: ' + e.message, false); });
}

// SM1363 (ruling 196): the phone text notices go to (the webhook route).
function savePhone(user) {
  var inp = document.getElementById('phone-' + user);
  var msg = document.getElementById('phonemsg-' + user);
  function say(t, ok) { if (msg) { msg.textContent = t; msg.className = 'mg-status ' + (ok ? 'mg-status-success' : 'mg-status-error'); } }
  var sent = (inp && inp.value) || '';
  apiCall({ action: 'settings-set', username: user, key: 'phone', value: sent })
    .then(function(d) { if (!d.ok) { say(d.error, false); return; } say('Saved.', true); savedAs('phonemsg-' + user, 'Saved.', sent); })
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
      if (reset) clearOnceShown(user, ['cred-']);   // the reset revoked the credential it showed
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
        clearOnceShown(user, ['setup-']);   // the link it showed no longer works
        reloadAccount();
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
    .then(function(d) { if (!d.ok) { say(d.error, false); return; } say('Expires ' + v + '.', true); savedAs('expmsg-' + user, 'Expires ' + v + '.', v); })
    .catch(function(e) { say('Error: ' + e.message, false); });
}

function clearExpiry(user) {
  var inp = document.getElementById('exp-' + user);
  var msg = document.getElementById('expmsg-' + user);
  var sent = (inp && inp.value) || '';
  apiCall({ action: 'settings-set', username: user, key: 'expires_at', value: '' })
    .then(function(d) {
      if (msg) { msg.textContent = d.ok ? 'No expiry.' : d.error; msg.className = 'mg-status ' + (d.ok ? 'mg-status-success' : 'mg-status-error'); }
      if (d.ok) savedAs('expmsg-' + user, 'No expiry.', sent);
    })
    .catch(function(e) {});
}

// Rename an account (credentials, settings, groups, provenance all move).
var RENAMED_KEY = 'lazysite-account-renamed';
function renameUser(user) {
  var inp = document.getElementById('rename-' + user);
  var msg = document.getElementById('renmsg-' + user);
  function say(t, ok) { if (msg) { msg.textContent = t; msg.className = 'mg-status ' + (ok ? 'mg-status-success' : 'mg-status-error'); } }
  var to = ((inp && inp.value) || '').trim();
  if (!to) { say('New username required.', false); return; }
  apiCall({ action: 'rename', username: user, to: to })
    .then(function(d) {
      if (!d.ok) { say(d.error, false); return; }
      // SM1653: the server keeps only [a-zA-Z0-9_.-] of what was typed and answers the
      // name the account NOW has; the page of THAT name is where to go.
      var now = (typeof d.user === 'string' && d.user) ? d.user : to;
      if (now === user) {
        // nothing is left to change: what the server kept of the text is the present name
        say('Nothing changed. Only letters, digits, ".", "_" and "-" can be kept; what is left of what was typed is the present name.', false);
        return;
      }
      say('Renamed.', true);
      // The page of the new name says what was dropped. The text typed is passed in
      // sessionStorage (read once, then removed), not in the address: an address can be
      // written by anyone, and it is read again at every reload.
      try { sessionStorage.setItem(RENAMED_KEY, JSON.stringify({ to: now, typed: to })); } catch (e) {}
      location.href = accountUrl(now);
    })
    .catch(function(e) { say('Error: ' + e.message, false); });
}

// Abandon a pending 2FA setup (clears the unconfirmed secret; nothing was ever
// enforced).
function cancel2fa(user) {
  apiCall({ action: 'mfa-disable', username: user })
    .then(function(d) {
      clearOnceShown(user, ['mfa-']);
      showStatus(d.ok ? 'Two-factor setup cancelled.' : (d.error || 'Cancel failed'), !d.ok);
      reloadAccount();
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
      if (d.ok) savedAs('pkmsg-' + user, 'Removed ' + d.removed + '.');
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
      if (d.ok) {
        // the secret and codes shown for the old setup are no longer true: they are not carried
        clearOnceShown(user, ['mfa-']);
        savedAs('mfamsg-' + user, 'Disabled.');
      }
    })
    .catch(function(e) {});
  });
}

function copyText(id) {
  var el = document.getElementById(id);
  if (el && navigator.clipboard) navigator.clipboard.writeText(el.textContent).then(function() { showStatus('Copied.'); });
}

// Opening the page: the one account (and, with it, the groups and who is asking), and
// the channel services. Nothing else is asked for.
if (!accountNameFromUrl()) {
  showAccountProblem('The address names no account.');
} else {
  loadChannelServices();
  reloadAccount();
  // SM1653: arriving from a rename whose answer was not the text typed. What was typed
  // was left in sessionStorage by the page that renamed; it is read once and removed,
  // and counts only for the name in this address. Nothing in the address says it.
  var renamed = null;
  try {
    var rawRenamed = sessionStorage.getItem(RENAMED_KEY);
    if (rawRenamed !== null) { sessionStorage.removeItem(RENAMED_KEY); renamed = JSON.parse(rawRenamed); }
  } catch (e) { renamed = null; }
  if (renamed && typeof renamed === 'object' && renamed.to === accountNameFromUrl()
      && typeof renamed.typed === 'string' && renamed.typed !== renamed.to) {
    showStatus('Renamed to "' + renamed.to + '". An account name keeps only letters, digits, ".", "_" and "-", so the other characters of "' +
      renamed.typed.slice(0, 80) + (renamed.typed.length > 80 ? '...' : '') + '" were dropped.', false);
  }
}
</script>

<!-- component styles consolidated into manager.css (SM109 phase 3) -->

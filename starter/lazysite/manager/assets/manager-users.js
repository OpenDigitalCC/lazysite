// SM1653: the script the Users list (/manager/users) and the account page
// (/manager/user) share. Each page loads it with a <script src> ahead of its own
// script, as edit.md loads the editor's files, and its names are the page's globals.
//
// What is here is what BOTH pages need and was one copy in users.md before the
// account editor became its own page: the call to the manager's `users` action, the
// status line, escaping, the one answer to "is this account a child of another", the
// labels of the capabilities, and the reading of the users-page answer beyond its
// accounts (the groups, who is asking, whether that is an operator). The editor
// itself (the controls of one account) is in user.md only, and the list's own code
// (the page of accounts, the find box, the add form) is in users.md only.
var API = '/cgi-bin/lazysite-manager-api.pl';
var allGroups = {};   // {group: [members]}
var groupMeta = {};   // SM631: {group: {label, description, assignable}}
var uiGroups  = {};   // {group: true} - groups that grant the `ui` (manager) capability
var groupLabels = {}; // {group: description-or-label} - for the add-user picker
var ME = '';          // the current operator's username (from users-page) - a valid owner
var amOperator = false; // SM194: is the current user a FULL operator (manage_users)? - gates the operator-only promote / scope-independent controls (the API enforces it regardless)
var channelServices = {};   // SM180: {channel: 0|1} - is each channel's SITE service enabled
var CAP_LABELS = {};        // SM1369 X2: labels of the capabilities the site's extensions declare (served)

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

// SM1653: the address of an account's page. The name goes through encodeURIComponent,
// so any account name (an @, dots, capitals) is carried whole.
function accountUrl(name) { return '/manager/user?name=' + encodeURIComponent(name); }


// SM180: which channel services are enabled site-wide, so the per-account capability
// grid can flag a granted channel whose service is OFF as dormant.
// SM1369 X2 (H-7): and the labels of the capabilities the site's extensions
// declare, which PERM_LABELS (core's list, t/lint/19) does not carry. Fires in
// parallel with the page's own reads; the promise is for a page that waits.
function loadChannelServices() {
  return fetch(API + '?action=channel-services').then(function(r) { return window.mgJson(r); })
    .then(function(d) { channelServices = (d.ok && d.services) || {}; CAP_LABELS = (d.ok && d.labels) || {}; },
          function() { channelServices = {}; });
}

// The part of a users-page answer that is not the accounts: the groups and what
// they say, who is asking, whether that is an operator. Read the same way by the
// list (a page of accounts) and by the account page (one account). Returns the
// groups as {group: members}.
function applyUsersReply(d) {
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
  allGroups = g;
  return g;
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

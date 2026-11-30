---
title: URL remapper
auth: manager
search: false
---

<div id="status" class="mg-status"></div>

<!-- n918 (SM1525 R1, ruling 312): the manager's page for the URL remapper's
     host-redirect rules. It calls the two actions that already exist,
     remap-list and remap-save, and adds no action and no grant: both need
     Domains & site packages (manage_domains), a manager confined to a domain
     lists and saves that domain's rules only, and the extension has to be on.
     Every refusal is shown in the server's own words. -->
<div class="mg-note mg-note-info">A rule sends a path prefix, and everything under it, to a destination
you name, keeping the rest of the path and the query string. It answers <strong>only when nothing else
does</strong>: a real page and an alias both win. <code>/web</code> covers <code>/web</code> and
<code>/web/login</code>, never <code>/website-terms</code>. A rule is 302 unless it says 301. The
destination is an <code>http(s)</code> address or an absolute path on this site. Saving replaces
<strong>all</strong> of one domain's rules.</div>

<div class="mg-card" id="remap-card">
  <div class="mg-card-header">
    <span class="mg-card-title">Redirect rules</span>
    <span class="mg-card-subtitle">where a domain's old links are sent</span>
  </div>
  <div class="mg-card-body">
    <div id="remap-empty" class="mg-empty" hidden></div>
    <div id="remap-body" hidden>
      <div class="mg-field">
        <label for="remap-host">Domain</label>
        <select class="mg-inp" id="remap-host" onchange="pickHost()"></select>
      </div>
      <div class="mg-note mg-note-warn" id="remap-note" hidden></div>
      <div class="mg-note mg-note-warn" id="remap-errors" hidden></div>
      <div class="mg-table-wrap">
        <table class="mg-table">
          <thead><tr><th>Prefix</th><th>Destination</th><th>Status</th><th>Followed</th><th></th></tr></thead>
          <tbody id="remap-rows"></tbody>
        </table>
      </div>
      <div class="mg-toolbar">
        <button class="mg-btn" data-impact="edit" onclick="addRule()">Add rule</button>
        <button class="mg-btn mg-btn-primary" data-impact="commit" id="remap-save" onclick="saveRules(this)">Save rules</button>
        <button class="mg-btn" data-impact="inert" onclick="loadRemap()">Refresh</button>
        <span class="mg-dirty-note" id="dirty-remap" hidden>Unsaved changes</span>
      </div>
      <div class="mg-status" id="remap-outcome" role="status"></div>
    </div>
  </div>
</div>

<script>
var API = '/cgi-bin/lazysite-manager-api.pl';
var RULES = [];        // every rule the caller may see: { host, prefix, dest, code, hits, last_used }
var HOSTS = [];        // the hosts the caller may name
var DRAFT = [];        // the selected host's rules as edited: { prefix, destination, code }
var CURRENT = '';
var RECORDED = true;

function escHtml(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

function showStatus(msg, isError) {
  var el = document.getElementById('status');
  if (isError) {
    if (typeof mgShowWarning === 'function') mgShowWarning(msg, true);
    if (el) { el.textContent = ''; el.className = 'mg-status'; }
    return;
  }
  if (typeof mgClearWarning === 'function') mgClearWarning();
  if (!el) return;
  if (!msg) { el.textContent = ''; el.className = 'mg-status'; return; }
  el.className = 'mg-status mg-status-success';
  el.textContent = msg;
  setTimeout(function() { showStatus(''); }, 3000);
}

// The answer to an action goes where the action was taken.
function outcome(msg, isError) {
  var el = document.getElementById('remap-outcome');
  if (!el) { showStatus(msg, isError); return; }
  el.className = 'mg-status ' + (isError ? 'mg-status-error' : 'mg-status-success');
  el.textContent = msg;
}

// The page that cannot be used says why, in the server's words, instead of
// showing a card with nothing in it.
function showEmpty(msg) {
  var e = document.getElementById('remap-empty');
  e.textContent = msg;
  e.hidden = false;
  document.getElementById('remap-body').hidden = true;
}

function refusal(d, what) {
  if (d && d.error) return d.error;
  if (d && d.kind === 'forbidden') {
    return what + ' needs Domains & site packages (manage_domains), which this account does not hold.';
  }
  return what + ' was refused and the server gave no reason.';
}

function whenText(t) {
  if (!t) return 'never';
  return new Date(t * 1000).toLocaleDateString();
}

function rulesOf(host) {
  var out = [];
  for (var i = 0; i < RULES.length; i++) {
    if (RULES[i].host === host) {
      out.push({ prefix: RULES[i].prefix, destination: RULES[i].dest, code: RULES[i].code || 302,
                 hits: RULES[i].hits || 0, last: RULES[i].last_used || null });
    }
  }
  return out;
}

function hostLabel(h) {
  var n = rulesOf(h).length;
  return h + ' (' + n + (n === 1 ? ' rule' : ' rules') + ')';
}

function renderHosts() {
  var sel = document.getElementById('remap-host');
  var html = '';
  for (var i = 0; i < HOSTS.length; i++) {
    html += '<option value="' + escHtml(HOSTS[i]) + '"' + (HOSTS[i] === CURRENT ? ' selected' : '') + '>'
          + escHtml(hostLabel(HOSTS[i])) + '</option>';
  }
  sel.innerHTML = html;
}

function renderRules() {
  var el = document.getElementById('remap-rows');
  if (!DRAFT.length) {
    el.innerHTML = '<tr><td colspan="5" class="mg-empty">No rules for this domain yet.</td></tr>';
    return;
  }
  var html = '';
  for (var i = 0; i < DRAFT.length; i++) {
    var r = DRAFT[i];
    var seen = RECORDED
      ? (r.hits ? r.hits + ', last ' + whenText(r.last) : 'not yet')
      : 'not counted';
    html += '<tr>'
      + '<td><input class="mg-inp" type="text" aria-label="Prefix, rule ' + (i + 1) + '" value="' + escHtml(r.prefix) + '"'
      + ' oninput="edit(' + i + ', \'prefix\', this.value)"></td>'
      + '<td><input class="mg-inp" type="text" aria-label="Destination, rule ' + (i + 1) + '" value="' + escHtml(r.destination) + '"'
      + ' oninput="edit(' + i + ', \'destination\', this.value)"></td>'
      + '<td><select class="mg-inp" aria-label="Status, rule ' + (i + 1) + '" onchange="edit(' + i + ', \'code\', this.value)">'
      + '<option value="302"' + (+r.code === 302 ? ' selected' : '') + '>302 temporary</option>'
      + '<option value="301"' + (+r.code === 301 ? ' selected' : '') + '>301 permanent</option></select></td>'
      + '<td class="mg-row-meta">' + escHtml(seen) + '</td>'
      + '<td><button class="mg-btn mg-btn-sm" data-impact="edit"'
      + ' aria-label="Remove rule ' + (i + 1) + '" onclick="removeRule(' + i + ')">Remove</button></td>'
      + '</tr>';
  }
  el.innerHTML = html;
}

function markDirty() {
  var n = document.getElementById('dirty-remap');
  if (n) n.hidden = false;
  if (typeof mgDirtyGuard !== 'undefined') mgDirtyGuard.set('remap', 'dirty-remap');
}
function markClean() {
  var n = document.getElementById('dirty-remap');
  if (n) n.hidden = true;
  if (typeof mgDirtyGuard !== 'undefined') mgDirtyGuard.clear('remap');
}

function edit(i, key, value) {
  if (!DRAFT[i]) return;
  DRAFT[i][key] = value;
  markDirty();
}

function addRule() {
  DRAFT.push({ prefix: '', destination: '', code: 302, hits: 0, last: null });
  renderRules();
  markDirty();
}

function removeRule(i) {
  DRAFT.splice(i, 1);
  renderRules();
  markDirty();
}

function pickHost() {
  var sel = document.getElementById('remap-host');
  CURRENT = sel.value;
  DRAFT = rulesOf(CURRENT);
  markClean();
  outcome('', false);
  renderRules();
}

// remap-list answers every rule the caller may see; the domains the caller may
// name come from domains-list, so a domain with no rules yet can be given some.
function loadRemap() {
  fetch(API + '?action=remap-list', { credentials: 'same-origin' })
    .then(function(r) { return r.json(); })
    .then(function(d) {
      if (!d || !d.ok) { showEmpty(refusal(d, 'Listing the redirect rules')); return; }
      RULES = d.rules || [];
      RECORDED = !!d.recorded;
      var note = document.getElementById('remap-note');
      note.textContent = d.note || '';
      note.hidden = !d.note;
      var errs = document.getElementById('remap-errors');
      var bad = d.errors || [];
      errs.textContent = bad.length
        ? 'The rules file holds lines the engine does not apply: ' + bad.join('; ') + '. Saving a domain rewrites its lines only.'
        : '';
      errs.hidden = !bad.length;
      return fetch(API + '?action=domains-list', { credentials: 'same-origin' })
        .then(function(r) { return r.json(); })
        .then(function(dd) {
          var seen = {}, hosts = [];
          var rows = (dd && dd.ok && dd.domains) ? dd.domains : [];
          for (var i = 0; i < rows.length; i++) {
            if (rows[i].host && !seen[rows[i].host]) { seen[rows[i].host] = 1; hosts.push(rows[i].host); }
          }
          for (var j = 0; j < RULES.length; j++) {
            if (!seen[RULES[j].host]) { seen[RULES[j].host] = 1; hosts.push(RULES[j].host); }
          }
          HOSTS = hosts;
          if (!HOSTS.length) {
            showEmpty('No domain is available to this account, so there is nothing to redirect from.');
            return;
          }
          if (!CURRENT || !seen[CURRENT]) CURRENT = HOSTS[0];
          document.getElementById('remap-empty').hidden = true;
          document.getElementById('remap-body').hidden = false;
          renderHosts();
          DRAFT = rulesOf(CURRENT);
          markClean();
          renderRules();
        });
    })
    .catch(function(e) { showEmpty('Failed to load the redirect rules: ' + e.message); });
}

function saveRules(btn) {
  var rules = [];
  for (var i = 0; i < DRAFT.length; i++) {
    var p = String(DRAFT[i].prefix || '').trim();
    var t = String(DRAFT[i].destination || '').trim();
    if (!p) { outcome('Rule ' + (i + 1) + ' has no prefix, so nothing was saved.', true); return; }
    if (!t) { outcome('Rule ' + (i + 1) + ' has no destination, so nothing was saved.', true); return; }
    rules.push({ prefix: p, destination: t, code: +DRAFT[i].code || 302 });
  }
  var host = CURRENT;
  if (btn) btn.disabled = true;
  fetch(API + '?action=remap-save', {
    method: 'POST', credentials: 'same-origin',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ host: host, rules: rules })
  }).then(function(r) { return r.json(); }).then(function(d) {
    if (btn) btn.disabled = false;
    if (!d || !d.ok) { outcome(refusal(d, 'Saving the rules for ' + host), true); return; }
    outcome('Saved ' + d.rules + (d.rules === 1 ? ' rule' : ' rules') + ' for ' + host + '.', false);
    markClean();
    loadRemap();
  }).catch(function(e) {
    if (btn) btn.disabled = false;
    outcome('Saving the rules for ' + host + ' failed: ' + e.message, true);
  });
}

loadRemap();
</script>

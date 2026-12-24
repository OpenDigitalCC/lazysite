---
title: Account import
auth: manager
search: false
---

<div id="status" class="mg-status"></div>

<!-- SM1053 (P-5), ruled 2026-10-12, "Operator-run import": a partner stages a
     list of accounts (usernames, emails, groups - never a password) with
     accounts-import-stage; the operator reviews the dry run here and applies it.
     Each new account has no password and gets a claim link; its address is
     recorded, so "forgot password" sends the person their own link. Groups that
     do not exist are left out, and say so. -->
<div class="mg-note mg-note-info">A partner prepares an import; you review what it would do and apply it. New accounts have no password until the member sets one (a first sign-in fails, and the sign-in page then points to "Forgot password?" where the site can send mail): each person sets their own with the claim link shown after applying (mailed to them if you tick the box), or by using <em>forgot password</em> with the address recorded. Groups that do not exist are left out. For an account that already exists, the dry run lists each change to its address or groups, and only the changes you tick are made - never a password, an operator group or a registration group.</div>

<div class="mg-card">
<div class="mg-card-header"><span class="mg-card-title">Staged imports</span></div>
<div class="mg-card-body">
<div class="mg-list" id="imports"><div class="mg-empty">Loading...</div></div>
</div>
</div>

<div class="mg-card" id="plan-card" hidden>
<div class="mg-card-header"><span class="mg-card-title" id="plan-title">Dry run</span></div>
<div class="mg-card-body">
<!-- SM1615: the counts, the mail choice and the Apply button come before the rows, so an import of hundreds of rows is applied from where its counts are read. -->
<p class="mg-muted" id="plan-summary"></p>
<!-- n570: mailing the links is the operator's choice, made at each apply; off unless ticked. -->
<label class="mg-chk" id="apply-mail-row"><input type="checkbox" id="apply-mail"> Mail each new account its claim link, at the address its row carries</label>
<div class="mg-toolbar"><button class="mg-btn mg-btn-primary" id="apply-btn" data-impact="commit">Apply this import</button> <button class="mg-btn" id="continue-btn" data-impact="commit" hidden>Continue</button></div>
<p class="mg-muted" id="apply-progress"></p>
<div class="mg-list" id="plan-rows"></div>
</div>
</div>

<div class="mg-card" id="result-card" hidden>
<div class="mg-card-header"><span class="mg-card-title">Applied</span></div>
<div class="mg-card-body"><div class="mg-list" id="result-rows"></div></div>
</div>

<script>
var API = '/cgi-bin/lazysite-manager-api.pl';
var current = '';

function node(tag, cls, text) {
  var e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;    // staged values are a partner's: text only
  return e;
}

function fail(msg) {
  if (typeof mgShowWarning === 'function') mgShowWarning(msg, true);
}

function row(name, meta) {
  var r = node('div', 'mg-row');
  r.appendChild(node('span', 'mg-row-name', name));
  r.appendChild(node('span', 'mg-row-meta', meta));
  return r;
}

function loadImports() {
  return fetch(API + '?action=accounts-import-list', { credentials: 'same-origin' })
    .then(function(res) { return window.mgJson(res); })
    .then(function(d) {
      var list = document.getElementById('imports');
      list.textContent = '';
      if (!d.ok) { list.appendChild(node('div', 'mg-empty', d.error || 'Could not list the imports.')); return; }
      if (!(d.imports || []).length) { list.appendChild(node('div', 'mg-empty', 'Nothing is staged.')); return; }
      d.imports.forEach(function(i) {
        var when = new Date(i.staged_at * 1000).toISOString().replace('T', ' ').slice(0, 16);
        var meta = i.accounts + ' account(s) staged by ' + i.staged_by + ' at ' + when
          + (i.invalid ? ', ' + i.invalid + ' invalid row(s)' : '')
          + (i.applied_at ? ' - applied by ' + i.applied_by : '')
          + (i.started_at ? ' - ' + startedNote(i) : '');
        var r = row(i.id, meta);
        var b = node('button', 'mg-btn', 'Review');
        b.addEventListener('click', function() { review(i.id); });
        r.appendChild(b);
        // n571: remove a staged import (the operator removes any). SM1615: not one that is
        // being applied; a stopped run may be removed.
        if (!(i.started_at && !i.applied_at && !i.stopped)) {
          var x = node('button', 'mg-btn mg-btn-danger', 'Remove');
          x.setAttribute('data-impact', 'destroy');
          x.addEventListener('click', function() { removeImport(i.id); });
          r.appendChild(x);
        }
        list.appendChild(r);
      });
    })
    .catch(function(e) { fail('Could not list the imports: ' + e.message); });
}

function removeImport(id) {
  if (!confirm('Remove the staged import ' + id + '? Accounts it already created stay.')) return;
  fetch(API + '?action=accounts-import-remove', {
    method: 'POST', credentials: 'same-origin',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ id: id })
  })
    .then(function(res) { return window.mgJson(res); })
    .then(function(d) {
      if (!d.ok) { fail(d.error || 'The import was not removed.'); return; }
      if (current === id) { current = ''; document.getElementById('plan-card').hidden = true; }
      loadImports();
    })
    .catch(function(e) { fail('The import was not removed: ' + e.message); });
}

function review(id) {
  fetch(API + '?action=accounts-import-plan&id=' + encodeURIComponent(id), { credentials: 'same-origin' })
    .then(function(res) { return window.mgJson(res); })
    .then(function(d) {
      if (!d.ok) { fail(d.error || 'Could not plan the import.'); return; }
      current = d.id;
      document.getElementById('plan-card').hidden = false;
      document.getElementById('plan-title').textContent = 'Dry run: ' + d.id;
      document.getElementById('plan-summary').textContent = d.create + ' to create, '
        + (d.update || 0) + ' to update (tick each change to make it), ' + d.skip
        + ' skipped, ' + (d.invalid || []).length + ' invalid'
        + ((d.groups_missing || []).length ? '. Groups that do not exist, left out: ' + d.groups_missing.join(', ') : '')
        + (d.applied_at ? '. Already applied.' : '.')
        + (d.started_at ? ' ' + startedNote(d) + '.' : '');
      var rows = document.getElementById('plan-rows');
      rows.textContent = '';
      (d.rows || []).forEach(function(r) {
        rows.appendChild(row(r.username, r.action + (r.email ? ' - ' + r.email : '')
          + ((r.groups || []).length ? ' - joins ' + r.groups.join(', ') : '')
          + ((r.groups_missing || []).length ? ' - not ' + r.groups_missing.join(', ') : '')
          + (r.why ? ' - ' + r.why : '')
          + ((r.groups_refused || []).length ? ' - never ' + r.groups_refused.map(function(g) { return g.group + ' (' + g.why + ')'; }).join(', ') : '')));
        // n572: each change to an existing account is made only when ticked. A run that has started keeps the choices it started with.
        (d.started_at && !d.applied_at ? [] : (r.changes || [])).forEach(function(c) {
          var l = node('label', 'mg-chk');
          var b = node('input');
          b.type = 'checkbox';
          b.className = 'import-change';
          b.value = c.id;
          l.appendChild(b);
          l.appendChild(document.createTextNode(' ' + r.username + ': '
            + (c.field === 'email' ? 'address ' + (c.from || '(none)') + ' to ' + c.to
              : c.field === 'group-add' ? 'join ' + c.group : 'leave ' + c.group)));
          rows.appendChild(l);
        });
      });
      (d.invalid || []).forEach(function(r) {
        rows.appendChild(row('row ' + r.row + (r.username ? ' (' + r.username + ')' : ''), 'invalid - ' + r.error));
      });
      // SM1615: while a run is going the button is off; a stopped run is carried on with Continue.
      var going = !!d.started_at && !d.applied_at;
      document.getElementById('apply-btn').disabled = !!d.applied_at || going || !(d.create || d.update);
      var cont = document.getElementById('continue-btn');
      cont.hidden = !(going && d.stopped && d.run);
      continueRun = cont.hidden ? '' : d.run;
      // SM1615: a run goes on with the mail choice and the ticks it started with, so they are not offered again.
      document.getElementById('apply-mail-row').hidden = going;
      if (!applying) setProgress(going ? 'This run continues with the choices it started with (the mail choice and the ticked changes).' : '');
    })
    .catch(function(e) { fail('Could not plan the import: ' + e.message); });
}

// SM1615: AN APPLY IS DONE IN BATCHES THE PAGE DRIVES. Each answer says `partial` with
// `done`, `total` and `run` while rows remain, and the page asks again with the run id -
// at most APPLY_MAX_ROUNDS times, so an import that never settles cannot keep the page
// asking. `applyRun` numbers each apply: leaving the page ends a repeat at its next answer.
// What stops a repeat is not lost: the import is marked, and Continue picks it up.
var APPLY_MAX_ROUNDS = 400;
var applyRun = 0;
var continueRun = '';
var applying = false;    // an apply this page is driving is going: review() leaves its progress text alone
window.addEventListener('pagehide', function () { applyRun++; });

function startedNote(i) {
  var when = new Date(i.started_at * 1000).toISOString().replace('T', ' ').slice(0, 16);
  return (i.stopped ? 'stopped: started by ' : 'being applied: started by ') + i.started_by + ' at ' + when
    + ', ' + (i.done || 0) + ' of ' + i.total + ' accounts done';
}

function setProgress(text) {
  document.getElementById('apply-progress').textContent = text;
}

function showResult(acc, d) {
  if (typeof mgClearWarning === 'function') mgClearWarning();
  document.getElementById('result-card').hidden = false;
  var rows = document.getElementById('result-rows');
  rows.textContent = '';
  acc.created.forEach(function(c) {
    if (c.claimed_since_cut) {
      rows.appendChild(row(c.username, 'made before the run was cut off; claimed since the cut: no link needed'));
      return;
    }
    if (c.earlier) {
      rows.appendChild(row(c.username, 'made before this page was loaded - its claim link is not shown here'
        + (c.mailed ? ' (mailed)' : c.mail_error ? ' - not handed over: ' + c.mail_error + '; tell the person to use "forgot password"'
          : '; tell the person to use "forgot password" with the address recorded')));
      return;
    }
    rows.appendChild(row(c.username, (c.claim_url || c.claim_path)
      + ((c.unplaced || []).length ? ' - not placed in ' + c.unplaced.map(function(u) { return u.group; }).join(', ') : '')
      + (c.mailed ? ' - handed to the mail transport' : '') + (c.mail_error ? ' - not handed over: ' + c.mail_error : '')));
  });
  acc.failed.forEach(function(f) { rows.appendChild(row(f.username, 'not created - ' + f.error)); });
  (d.exists_after_cut || []).forEach(function(n) { rows.appendChild(row(n.username, 'needs "forgot password" - ' + n.why)); });
  (d.needs_link || []).forEach(function(n) { rows.appendChild(row(n.username, 'needs a link - ' + n.why)); });
  acc.updated.forEach(function(u) {
    rows.appendChild(row(u.username, 'updated - ' + (u.applied || []).length + ' change(s)'
      + (u.failed || []).map(function(f) { return '; not made: ' + f.id + ' - ' + f.error; }).join('')));
  });
}

// One request of the run, and then the next while the answer is partial.
function applyStep(run, body, round, acc) {
  return fetch(API + '?action=accounts-import-apply', {
    method: 'POST', credentials: 'same-origin',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body)
  })
    .then(function(res) { return window.mgJson(res); })
    .then(function(d) {
      if (run !== applyRun) return;          // the page was left, or a newer apply began
      if (d.finished) {
        // The final answer carries the whole run: the claim links stay with the batch that made the account.
        var have = {};
        acc.created.forEach(function(c) { have[c.username] = c; });
        acc.created = (d.created || []).map(function(c) { return have[c.username] || c; });
        acc.updated = d.updated || [];
        acc.failed = d.failed || [];
      } else {
        acc.created = acc.created.concat(d.created || []);
        acc.updated = acc.updated.concat(d.updated || []);
        acc.failed = acc.failed.concat(d.failed || []);
      }
      if (d.ok && d.partial) {
        showResult(acc, d);
        setProgress(d.done + ' of ' + d.total + ' accounts');
        if (round >= APPLY_MAX_ROUNDS) {
          setProgress(d.done + ' of ' + d.total + ' accounts, and the page has asked ' + round
            + ' times. Reload the page and press Continue to carry on.');
          applying = false;
          loadImports();
          return;
        }
        var next = { id: body.id, confirm: body.confirm, run: d.run };
        return applyStep(run, next, round + 1, acc);
      }
      applying = false;
      setProgress('');
      if (!d.ok && !d.finished && !acc.created.length) { fail(d.error || 'The import was not applied.'); loadImports(); review(current); return; }
      showResult(acc, d);
      if (!d.ok && d.error) fail(d.error);
      loadImports();
      review(current);
    })
    .catch(function(e) {
      if (run !== applyRun) return;
      applying = false;
      setProgress('');
      fail('The import was not applied: ' + e.message);
      loadImports();
      if (current) review(current);
    });
}

function applyImport(runId) {
  var ticked = Array.prototype.map.call(document.querySelectorAll('.import-change:checked'), function(b) { return b.value; });
  var ask = runId ? 'Continue ' + current + ': carry on with the choices it started with?'
    : 'Apply ' + current + ': create its new accounts and make the ' + ticked.length + ' ticked change(s)?';
  if (!current || !confirm(ask)) return;
  document.getElementById('apply-btn').disabled = true;
  document.getElementById('continue-btn').hidden = true;
  applying = true;
  setProgress('Starting...');
  // A continued run takes its mail choice and ticks from the file it started: only the run id is sent.
  var body = runId ? { id: current, confirm: current, run: runId }
    : { id: current, confirm: current, mail: document.getElementById('apply-mail').checked, updates: ticked };
  return applyStep(++applyRun, body, 1, { created: [], updated: [], failed: [] });
}

document.getElementById('apply-btn').addEventListener('click', function() { applyImport(''); });
document.getElementById('continue-btn').addEventListener('click', function() { applyImport(continueRun); });

loadImports();
</script>

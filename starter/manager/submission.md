---
title: Submission
auth: manager
search: false
---

<div id="status" class="mg-status"></div>

<!-- SM938 D5: ONE SUBMISSION, ADDRESSABLE. The operator's words: the bell
     "should show link to the thing that happened". A submission notice linked to
     a manager SECTION, and no page addressed a single submission, so following
     the link still left the operator to find the row. The file handler now
     reports which row it wrote, the notice links here with that store and id,
     and this page shows that row and nothing else. It reads through
     form-submission, under the same grant as the submissions table. -->
<div class="mg-card">
<div class="mg-card-header"><span class="mg-card-title" id="sub-title">Submission</span></div>
<div class="mg-card-body">
<div id="sub-body"><div class="mg-empty">Loading...</div></div>
<div class="mg-toolbar" id="sub-actions" data-can-delete="[% IF manager_caps.manage_forms AND manager_caps.read_submissions %]1[% ELSE %]0[% END %]"></div>
</div>
</div>

<script>
var API = '/cgi-bin/lazysite-manager-api.pl';
// SM1597: Delete is offered to the holder of what form-submission-delete asks of
// the cookie door (manage_forms with read_submissions), which the server renders
// into the toolbar's data-can-delete; it refuses anyone else whatever this says. The page's own store and row, kept for the delete.
var CAN_DELETE = false;    // set from the toolbar's data-can-delete when the page loads
var subFile = '', subId = '';

function showStatus(msg, isError) {
  var el = document.getElementById('status');
  if (isError) {
    if (typeof mgShowWarning === 'function') mgShowWarning(msg, true);
    if (el) { el.textContent = ''; el.className = 'mg-status'; }
    return;
  }
  if (typeof mgClearWarning === 'function') mgClearWarning();
  if (!el) return;
  el.className = msg ? 'mg-status mg-status-success' : 'mg-status';
  el.textContent = msg || '';
}

function node(tag, cls, text) {
  var e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;    // submitted values are untrusted: text only
  return e;
}

function show(message) {
  var body = document.getElementById('sub-body');
  body.textContent = '';
  body.appendChild(node('div', 'mg-empty', message));
}

function render(d) {
  var r = d.record || {};
  document.getElementById('sub-title').textContent = 'Submission: ' + (r._form || d.file);
  var body = document.getElementById('sub-body');
  body.textContent = '';
  // SM1096: each field is its own block, the name a label above the value. They
  // were two bare spans side by side, so "message" and "zz55 F9 event 2" read as
  // "messagezz55 F9 event 2" and the body did not read as a body. The value is set
  // as text (it is untrusted) and the stylesheet's pre-wrap keeps its newlines.
  var list = node('div', 'mg-list');
  (d.fields || []).forEach(function(k) {
    var row = node('div', 'mg-field');
    row.appendChild(node('div', 'mg-field-name', k));
    row.appendChild(node('div', 'mg-field-value', r[k]));
    list.appendChild(row);
  });
  body.appendChild(list);
  var meta = [];
  if (r._submitted) meta.push('Received ' + r._submitted);
  if (r._ip) meta.push('from ' + r._ip);
  if (r._quarantined) meta.push('held as suspect' + (r._spam_reason ? ' (' + r._spam_reason + ')' : ''));
  /* SM1535: the form checks its email addresses and could not say whether this one is good. */
  if (r._email_unverified) meta.push('email address not verified (' + r._email_unverified + ')');
  if (meta.length) body.appendChild(node('p', 'mg-muted', meta.join(' ')));

  var dir = d.file.replace(/\/[^\/]*$/, '');
  var a = node('a', 'mg-btn', 'All submissions in this store');
  a.href = '/manager/submissions?store=' + encodeURIComponent('/' + dir + '/');   // SM957
  document.getElementById('sub-actions').appendChild(a);

  // SM1597: the list's own delete (form-submission-delete), behind the same
  // confirmation. Built as a node so the form name stays text.
  if (CAN_DELETE) {
    var del = node('button', 'mg-btn mg-btn-danger', 'Delete');
    del.type = 'button';
    del.setAttribute('data-impact', 'destroy');
    del.setAttribute('aria-label', 'Delete this submission from "' + (r._form || d.file) + '"');
    del.addEventListener('click', function() { deleteSubmission(subFile, subId, r._form || d.file, '/' + dir + '/', del); });
    document.getElementById('sub-actions').appendChild(del);
  }
}

// SM1597: the same request, confirmation and wording as the list's
// deleteSubmissionRow (submissions.md); afterwards the page says so and goes to
// the form's list.
function deleteSubmission(filePath, rowId, formName, listDir, btn) {
  // Further clicks are ignored from here until the request ends; a declined
  // question or a failed delete gives the button back.
  if (btn && btn.disabled) return;
  if (btn) btn.disabled = true;
  var again = function() { if (btn) btn.disabled = false; };
  var go = function(ok) {
    if (!ok) { again(); return; }
    fetch(API + '?action=form-submission-delete', {
      method: 'POST', credentials: 'same-origin',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ file: filePath, id: rowId })
    }).then(function(r) { return window.mgJson(r); }).then(function(d) {
      if (!d.ok) { again(); showStatus(d.error || 'Delete failed', true); return; }
      show('Submission deleted. Returning to the list.');
      document.getElementById('sub-actions').textContent = '';
      showStatus('Submission deleted.');
      setTimeout(function() { location.assign('/manager/submissions?store=' + encodeURIComponent(listDir)); }, 1200);
    }).catch(function(e) { again(); showStatus('Delete error: ' + e.message, true); });
  };
  var msg = 'Delete this submission? It is permanently removed from "' + formName + '".';
  if (typeof mgConfirm === 'function') { mgConfirm(msg, { danger: true, ok: 'Delete' }).then(go); }
  else { go(window.confirm(msg)); }
}

(function() {
  var q = new URLSearchParams(location.search);
  var file = q.get('file') || '', id = q.get('id') || '';
  subFile = file; subId = id;
  CAN_DELETE = document.getElementById('sub-actions').getAttribute('data-can-delete') === '1';
  if (!file || !id) { show('This page shows one submission, and the link that opened it did not say which.'); return; }
  fetch(API + '?action=form-submission&file=' + encodeURIComponent(file) + '&id=' + encodeURIComponent(id),
        { credentials: 'same-origin' })
    .then(function(res) { return window.mgJson(res); })
    .then(function(d) {
      if (!d.ok) { show(d.error || 'Could not read the submission.'); return; }
      render(d);
    })
    .catch(function(e) { show('Could not read the submission: ' + e.message); });
})();
</script>

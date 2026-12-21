---
title: Appearance
auth: manager
search: false
query_params:
  - action
  - theme
---

<div id="status" class="mg-status"></div>

<!-- SM1582: a layout comes before a theme. With none installed this says so at
     the top, where a new user looks first. -->
<p id="no-layout-note" class="mg-note mg-note-info" hidden>This site has no layout yet. Install a layout from Browse the repo below, then add themes.</p>

<!-- WHAT YOU HAVE, THEN WHERE MORE COMES FROM. The catalogue and the repo
     setting used to sit above this: the page opened on a list of things the
     operator could download, and the thing they came to change - which layout
     and theme this site is using - was below it, off the bottom on a laptop.
     Ordered by how often each is wanted. -->
<div class="mg-card">
<div class="mg-card-header"><span class="mg-card-title">Installed layouts &amp; themes</span>
<button id="lzs-stop-preview" class="mg-btn mg-btn-sm" onclick="clearPreview()" style="display:none">Stop preview</button></div>
<div class="mg-card-body">
<p class="mg-card-subtitle" style="margin:0 0 8px 0;">The layout is the page structure; the theme is its colours and fonts. Activating one sets the site default for all visitors and clears the page cache. This is the single place to switch layout or theme.</p>
<p id="acts-on-note" class="mg-note mg-note-info" hidden></p>
<div id="installed">
<div class="mg-row"><span class="mg-file-name">Loading...</span></div>
</div>
</div>
</div>

<div class="mg-card">
<div class="mg-card-header">
<span class="mg-card-title">Browse the repo</span>
<button class="mg-btn mg-btn-sm" onclick="loadCatalogue()">Refresh</button>
</div>
<div class="mg-card-body">
<p class="mg-card-subtitle" style="margin:0 0 8px 0;">Layouts available in the repo. Installing a layout pulls its default theme; expand to install other themes.</p>
<div id="catalogue"><span class="mg-empty">Click Refresh to load the catalogue.</span></div>
</div>
</div>

<div class="mg-card">
<div class="mg-card-header"><span class="mg-card-title">Upload a theme</span></div>
<div class="mg-card-body">
<p class="mg-card-subtitle" style="margin:0 0 8px 0;">A .zip with <code>theme.json</code> at its root and an <code>assets/</code> subtree. Installs under each layout its <code>theme.json</code> names; every one must be installed. (Layouts install from the catalogue.)</p>
<p id="upload-layouts" class="mg-card-subtitle"></p>
<!-- .mg-line, which wraps. A file input is unusually wide and does not
     shrink, so this row as a nowrap flex put Upload 44px off the side of a
     420px screen with nothing to scroll to it. -->
<div class="mg-line">
<input type="file" id="theme-file" accept=".zip">
<button class="mg-btn" id="theme-upload-btn" onclick="uploadTheme()">Upload</button>
</div>
</div>
</div>

<div class="mg-card">
<div class="mg-card-header"><span class="mg-card-title">Layouts repo</span></div>
<div class="mg-card-body">
<p class="mg-card-subtitle" style="margin:0 0 8px 0;">Where layouts and themes are downloaded from. Leave the default, or point at your own fork. See the <a href="/docs/features/configuration/remote-layouts">docs</a>.</p>
<!-- A .mg-field stacks label above control, so four loose children made a
     column and Save rendered 560px wide, the width of the field. The control
     here is an input WITH a button: .mg-line is the row idiom for that. -->
<div class="mg-field" style="margin:0;">
<label for="layouts-repo-input">Repo</label>
<div class="mg-line">
<input type="text" id="layouts-repo-input" class="mg-inp" placeholder="OpenDigitalCC/lazysite-layouts" oninput="markRepoDirty()">
<button class="mg-btn mg-btn-primary mg-btn-sm" onclick="saveLayoutsRepo()">Save</button>
<span id="repo-dirty" class="mg-note mg-note-info" style="display:none">&#9679; Unsaved changes &mdash; click Save</span>
</div>
</div>
</div>
</div>

<script>
var API = '/cgi-bin/lazysite-manager-api.pl';
var ACTIVE_LAYOUT = '';
var ACTIVE_THEME  = '';

// SM976 F4 (ruled 2026-10-09, "Activate on its domain"): a manager confined to
// some domains changes no instance-wide setting (R1), so its Activate binds the
// layout or theme to its OWN domain - theme-activate / layout-activate with
// host, which needs no domain-management permission. themes-list-all names
// those domains as `acts_on`; it is absent for the operator and every other
// unconfined caller, whose page is unchanged.
var ACTS_ON = null;

// The host an activation is addressed to: '' for an unconfined caller (the
// instance, as before), the one domain of a manager confined to one, the domain
// it names when it has several, and null when it declines to choose.
function activationHost() {
  if (!ACTS_ON) return Promise.resolve('');
  if (!ACTS_ON.length) return Promise.reject(new Error('You reach no domain to activate on.'));
  if (ACTS_ON.length === 1) return Promise.resolve(ACTS_ON[0]);
  return mgPrompt('Activate on which of your domains? ' + ACTS_ON.join(', '), ACTS_ON[0])
    .then(function (h) {
      if (h === null || h === false) return null;
      h = String(h).trim();
      if (ACTS_ON.indexOf(h) < 0) {
        throw new Error('"' + h + '" is not one of your domains: ' + ACTS_ON.join(', ') + '.');
      }
      return h;
    });
}

// The request: kind is 'theme' or 'layout'; a host addresses that one domain.
function activateQuery(kind, name, host) {
  return '?action=' + kind + '-activate&' + kind + '=' + encodeURIComponent(name)
    + (host ? '&host=' + encodeURIComponent(host) : '');
}

function renderActsOn() {
  var el = document.getElementById('acts-on-note');
  if (!el) return;
  if (!ACTS_ON) { el.hidden = true; el.textContent = ''; return; }
  el.textContent = ACTS_ON.length
    ? 'You manage ' + ACTS_ON.join(', ') + ': Activate applies to '
      + (ACTS_ON.length === 1 ? 'that domain' : 'the one of them you choose')
      + ', not to the whole site.'
    : 'You reach no domain, so nothing here can be activated.';
  el.hidden = false;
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

function escHtml(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

// --- Load everything: active state, installed layouts, grouped themes ---
function loadAll() {
  showStatus('');
  Promise.all([
    fetch(API + '?action=themes-list-all').then(function(r){ return window.mgJson(r); }),
    fetch(API + '?action=layouts-available').then(function(r){ return window.mgJson(r); })
  ]).then(function(res) {
    var ta = res[0] || {}, la = res[1] || {};
    ACTIVE_LAYOUT = ta.active_layout || '';
    ACTIVE_THEME  = ta.active || '';
    ACTS_ON = Array.isArray(ta.acts_on) ? ta.acts_on : null;   // SM976 F4
    renderActsOn();
    var themes  = ta.themes || [];                 // [{name, layout, used_by}]
    var layouts = (la.layouts || []).slice();      // [name]
    LAYOUT_USED = la.layout_usage || {};           // SM234: layout -> [hosts]
    // SM1400: the snapshots, listed by the server as backups and never as a
    // layout or a theme - a deleted layout's snapshot was drawn as a layout here.
    BACKUPS = Array.isArray(ta.backups) ? ta.backups : [];

    // Group themes by layout; union layout names so empty layouts show too.
    // SM234: keep each theme's domain usage, keyed layout+theme, so a theme a
    // sub-domain pins can be marked in use rather than offered for deletion.
    var byLayout = {};
    THEME_USED = {};
    for (var i = 0; i < themes.length; i++) {
      (byLayout[themes[i].layout] = byLayout[themes[i].layout] || []).push(themes[i].name);
      THEME_USED[themes[i].layout + ' ' + themes[i].name] = themes[i].used_by || [];
    }
    for (var k in byLayout) { if (layouts.indexOf(k) < 0) layouts.push(k); }
    layouts.sort();

    renderInstalled(layouts, byLayout);
    renderLayoutState(layouts);
  }).catch(function(e) { showStatus('Failed to load: ' + e.message, true); });
}

// SM1582: a layout comes before a theme, so the page says where it stands. With
// none installed: the note at the top, the catalogue asked for here (no Refresh
// click), and the Upload button off - an upload with no layout always fails.
// With some: the upload card names them.
var CATALOGUE_ASKED = false;
function renderLayoutState(layouts) {
  var none = !layouts.length;
  var note = document.getElementById('no-layout-note');
  if (note) note.hidden = !none;
  var btn = document.getElementById('theme-upload-btn');
  if (btn) {
    btn.disabled = none;
    btn.title = none ? 'Install a layout first: a theme is installed under a layout.' : '';
  }
  var el = document.getElementById('upload-layouts');
  if (el) {
    el.textContent = none ? 'Installed layouts: none installed yet. Install one from Browse the repo first.'
                          : 'Installed layouts: ' + layouts.join(', ') + '.';
  }
  if (none && !CATALOGUE_ASKED) { CATALOGUE_ASKED = true; loadCatalogue(); }
}

// SM234: domain usage, captured at load. "active" means the site-wide default;
// a theme or layout a registered sub-domain pins is a DIFFERENT state - equally
// undeletable, and previously indistinguishable from a free one, so the operator
// pressed Delete and learned it was protected from the error that came back.
var LAYOUT_USED = {};   // layout -> [hosts]
var THEME_USED  = {};   // "layout theme" -> [hosts]
var BACKUPS     = [];   // SM1400: [{artifact, layout, name, path}] from themes-list-all

// The blockers, named ONCE. Field feedback on the first cut: the badge and a
// trailing meta line both said "in use by <hosts>", the long host list could not
// wrap (mg-file-meta is nowrap) so it ran off the panel, and the badge sat inside
// mg-handler-group-label, which is text-transform:uppercase - so domain names
// were SHOUTED at full length. One short badge carries it now, the full list is
// on hover, and the actions area says only why the button is absent.
function usedBadge(hosts) {
  if (!hosts || !hosts.length) return '';
  var title = hosts.join(', ');
  var text  = hosts.length === 1 ? 'in use: ' + hosts[0]
                                 : 'in use by ' + hosts.length + ' domains';
  // text-transform is reset inline: this badge is rendered inside an uppercase
  // label and a domain name in caps is both ugly and harder to read.
  return ' <span class="mg-tag" style="text-transform:none;letter-spacing:0"'
    + ' title="' + escHtml(title) + '">' + escHtml(text) + '</span>';
}

// --- Installed layouts & themes (the single switch + management control) ---
function renderInstalled(layouts, byLayout) {
  var box = document.getElementById('installed');
  if (!layouts.length) {
    box.innerHTML = '<div class="mg-row"><span class="mg-file-name mg-empty">'
      + 'No layouts installed - install one from the catalogue below.</span></div>';
    return;
  }
  // Active layout first.
  layouts = layouts.slice().sort();
  if (ACTIVE_LAYOUT && layouts.indexOf(ACTIVE_LAYOUT) >= 0) {
    layouts = [ACTIVE_LAYOUT].concat(layouts.filter(function(l){ return l !== ACTIVE_LAYOUT; }));
  }
  var html = '';
  // {layout, name, path} - collapsed into one panel below. SM1400: seeded from
  // the server's list, which holds a layout's snapshots as well as a theme's.
  var allBackups = BACKUPS.slice();
  for (var g = 0; g < layouts.length; g++) {
    var L = layouts[g], isActiveL = (L === ACTIVE_LAYOUT);
    html += '<div class="mg-handler-group" style="margin:0.5rem;">';
    html += '<div class="mg-handler-group-header">';
    html += '<span class="mg-handler-group-label">' + escHtml(L);
    if (isActiveL) html += ' <span class="mg-tag mg-tag-on">active</span>';
    var lUsed = (LAYOUT_USED[L] || []).filter(function(h){ return h !== '(default)'; });
    if (!isActiveL) html += usedBadge(lUsed);
    html += '</span><div class="mg-handler-item-actions">';
    if (isActiveL) {
      html += '<span class="mg-file-meta">active - cannot delete</span>';
    } else if (lUsed.length) {
      html += '<button class="mg-btn mg-btn-change mg-btn-sm mg-btn-change" onclick="activateLayout(\'' + escHtml(L) + '\')">Activate</button>';
      html += '<span class="mg-file-meta">cannot delete</span>';
    } else {
      html += '<button class="mg-btn mg-btn-change mg-btn-sm mg-btn-change" onclick="activateLayout(\'' + escHtml(L) + '\')">Activate</button>';
      var tc = ((byLayout[L] || []).length);
      html += '<button class="mg-btn mg-btn-sm mg-btn-danger" onclick="deleteLayout(\'' + escHtml(L) + '\',' + tc + ')">Delete</button>';
    }
    html += '</div></div>';

    var allThemes = (byLayout[L] || []).slice().sort();
    var themes = [];
    for (var bi = 0; bi < allThemes.length; bi++) {
      if (isBackupName(allThemes[bi])) {
        allBackups.push({ layout: L, name: allThemes[bi],
          path: 'lazysite/layouts/' + L + '/themes/' + allThemes[bi] });
      } else {
        themes.push(allThemes[bi]);
      }
    }
    if (!themes.length) {
      html += '<div class="mg-handler-item"><span class="mg-empty">No themes for this layout.</span></div>';
    }
    for (var i = 0; i < themes.length; i++) {
      var t = themes[i], isActiveT = (isActiveL && t === ACTIVE_THEME);
      html += '<div class="mg-handler-item"><div class="mg-handler-item-header">';
      html += '<span class="mg-handler-name">' + escHtml(t) + '</span>';
      if (isActiveT) html += '<span class="mg-tag mg-tag-on">active</span>';
      var tUsed = (THEME_USED[L + ' ' + t] || []).filter(function(h){ return h !== '(default)'; });
      if (!isActiveT) html += usedBadge(tUsed);
      html += '<span style="flex:1;"></span><div class="mg-handler-item-actions">';
      if (!isActiveT) {
        html += '<button class="mg-btn mg-btn-sm" onclick="previewTheme(\'' + escHtml(t) + '\',\'' + escHtml(L) + '\')">Preview</button>';
      }
      if (isActiveL) {
        // SM749: the theme being served is read-only everywhere; Copy is the
        // first step of the only way to change it (copy, edit, activate).
        html += '<button class="mg-btn mg-btn-sm" data-impact="commit" onclick="copyTheme(\'' + escHtml(t) + '\')">Copy</button>';
        if (isActiveT) {
          // SM976 F4: deactivating is the instance's theme; a confined manager
          // binds its own domain instead, and is not offered it.
          if (!ACTS_ON) html += '<button class="mg-btn mg-btn-sm" onclick="deactivateTheme()">Deactivate</button>';
        } else {
          html += '<button class="mg-btn mg-btn-change mg-btn-sm mg-btn-change" onclick="activateThemeOnly(\'' + escHtml(t) + '\')">Activate</button>';
          if (tUsed.length) {
            html += '<span class="mg-file-meta">cannot delete</span>';
          } else {
            html += '<button class="mg-btn mg-btn-sm mg-btn-danger" data-impact="destroy" onclick="deleteTheme(\'' + escHtml(t) + '\',\'' + escHtml(L) + '\')">Delete</button>';
          }
        }
      } else if (tUsed.length) {
        html += '<span class="mg-file-meta">cannot delete</span>';
      } else {
        // SM1385: a theme under a layout that is not active is deleted by its path.
        html += '<button class="mg-btn mg-btn-sm mg-btn-danger" data-impact="destroy" onclick="deleteTheme(\'' + escHtml(t) + '\',\'' + escHtml(L) + '\')">Delete</button>';
      }
      html += '</div></div></div>';
    }
    html += '</div>';
  }
  html += renderBackupsPanel(allBackups);
  box.innerHTML = html;
}

function isBackupName(n) { return /-backup-\d{8}T\d{6}Z/.test(n); }

// All old theme/layout snapshots folded into ONE collapsed panel: a count, a
// batch "delete all", and per-item delete. Keeps the installed list clean.
function renderBackupsPanel(backups) {
  if (!backups.length) return '';
  // Newest first: the name carries a sortable -backup-YYYYMMDDTHHMMSSZ stamp.
  var stamp = function(b) { var m = /-backup-(\d{8}T\d{6}Z)/.exec(b.name); return m ? m[1] : ''; };
  backups = backups.slice().sort(function(a, b) { return stamp(b).localeCompare(stamp(a)); });
  var h = '<details class="mg-handler-group" style="margin:0.5rem;">';
  h += '<summary style="cursor:pointer;padding:0.5rem;font-weight:600;">'
     + 'Backups (' + backups.length + ') – old theme/layout snapshots</summary>';
  h += '<div style="padding:0.3rem 0.6rem;">';
  h += '<div style="font-size:0.8rem;color:var(--mg-text-muted);margin:0 0 0.4rem;">Snapshots kept when a '
     + 'layout or theme is switched or deleted. Safe to remove; the active layout is never touched.</div>';
  h += '<button class="mg-btn mg-btn-sm mg-btn-danger" onclick="purgeAllBackups()">Delete all backups</button>';
  for (var i = 0; i < backups.length; i++) {
    var b = backups[i];
    h += '<div class="mg-handler-item"><div class="mg-handler-item-header">';
    h += '<span class="mg-handler-name">' + escHtml(b.layout) + ' / ' + escHtml(b.name) + '</span>';
    h += '<span style="flex:1;"></span><div class="mg-handler-item-actions">';
    h += '<button class="mg-btn mg-btn-sm mg-btn-danger" onclick="deleteBackup(\'' + escHtml(b.path) + '\')">Delete</button>';
    h += '</div></div></div>';
  }
  h += '</div></details>';
  return h;
}

function deleteBackup(path) {
  fetch(API + '?action=artifact-backups-delete&path=' + encodeURIComponent(path), { method: 'POST' })
    .then(function(r){ return window.mgJson(r); })
    .then(function(d){
      if (d.ok) { showStatus('Backup deleted.'); loadAll(); }
      else { showStatus(d.error || 'Delete failed.', true); }
    });
}

function purgeAllBackups() {
  mgConfirm('Delete ALL layout/theme backups? This removes every snapshot on disk '
    + '(the active layout and theme are never touched).', { ok: 'Delete all' }).then(function(ok) {
    if (!ok) return;
    fetch(API + '?action=artifact-backups-delete', { method: 'POST' })
      .then(function(r){ return window.mgJson(r); })
      .then(function(d){
        if (d.ok) { showStatus('Removed ' + d.deleted + ' backup(s).'); loadAll(); }
        else { showStatus(d.error || 'Delete failed.', true); }
      });
  });
}

function activateLayout(name) {
  // SM976 F4: the domain first, for a confined manager; '' is the instance.
  activationHost().then(function(host) {
    if (host === null) return;
    return mgConfirm('Activate layout "' + name + '"' + (host ? ' on ' + host : '')
      + '? Its default theme is used; cached pages clear.', { ok: 'Activate' }).then(function(ok) {
      if (!ok) return;
      // SM920: `layout=`, the one spelling this action takes now. It was `path=`,
      // which took precedence over `layout=` and silently won when both were sent.
      return fetch(API + activateQuery('layout', name, host), { method: 'POST' })
        .then(function(r){ return window.mgJson(r); }).then(function(d) {
          if (!d.ok) { showStatus(d.error, true); return; }
          showStatus('Layout "' + name + '" activated' + (host ? ' on ' + host : '') + '.'); loadAll();
        });
    });
  }).catch(function(e){ showStatus('Error: ' + e.message, true); });
}

function deleteLayout(name, themeCount) {
  var extra = themeCount > 0
    ? ' This also deletes its ' + themeCount + ' theme' + (themeCount === 1 ? '' : 's') + '.'
    : '';
  mgConfirm('Delete layout "' + name + '"?' + extra + ' A backup is kept. This cannot be undone from the UI.',
    { danger: true, ok: 'Delete' }).then(function(ok) {
    if (!ok) return;
    fetch(API + '?action=layout-delete&path=' + encodeURIComponent(name), { method: 'POST' })
      .then(function(r){ return window.mgJson(r); }).then(function(d) {
        if (!d.ok) { showStatus(d.error, true); return; }
        var n = (d.themes_removed || []).length;
        showStatus('Deleted layout "' + name + '"'
          + (n ? ' and ' + n + ' theme' + (n === 1 ? '' : 's') : '') + '.');
        loadAll();
      }).catch(function(e){ showStatus('Error: ' + e.message, true); });
  });
}

function activateThemeOnly(name) {
  // SM976 F4: on the confined manager's own domain; '' is the instance.
  activationHost().then(function(host) {
    if (host === null) return;
    // SM920: `theme=`, the one spelling this action takes now.
    return fetch(API + activateQuery('theme', name, host), { method: 'POST' })
      .then(function(r){ return window.mgJson(r); }).then(function(d) {
        if (!d.ok) { showStatus(d.error, true); return; }
        showStatus('Theme "' + name + '" activated' + (host ? ' on ' + host : '') + '.'); loadAll();
      });
  }).catch(function(e){ showStatus('Error: ' + e.message, true); });
}

function deactivateTheme() {
  mgConfirm('Deactivate theme and use the built-in fallback?', { ok: 'Deactivate' }).then(function(ok) {
    if (!ok) return;
    // SM247: deactivation is now explicit - an empty name alone is an error,
    // because it is what a mistyped parameter looks like. SM920: the empty
    // parameter is `theme=` now, since `path=` is retired for this action.
    fetch(API + '?action=theme-activate&theme=&deactivate=1', { method: 'POST' })
      .then(function(r){ return window.mgJson(r); }).then(function(d) {
        if (!d.ok) { showStatus(d.error, true); return; }
        showStatus('Theme deactivated.'); loadAll();
      }).catch(function(e){ showStatus('Error: ' + e.message, true); });
  });
}

function copyTheme(name) {
  mgPrompt('Copy theme "' + name + '" as:', name + '-copy').then(function(dest) {
    if (!dest) return;
    fetch(API + '?action=theme-copy&path=' + encodeURIComponent(name), { method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ new_name: dest }) })
      .then(function(r){ return window.mgJson(r); }).then(function(d) {
        if (!d.ok) { showStatus(d.error, true); return; }
        showStatus('Theme "' + name + '" copied as "' + d.name + '". Edit the copy, then activate it.'); loadAll();
      }).catch(function(e){ showStatus('Error: ' + e.message, true); });
  });
}

function deleteTheme(name, layout) {
  mgConfirm('Delete theme "' + name + '" (layout "' + layout + '")? This cannot be undone.', { danger: true, ok: 'Delete' }).then(function(ok) {
    if (!ok) return;
    // SM1385: by its path, so the layout is the one the row is under.
    fetch(API + '?action=theme-delete&path=' + encodeURIComponent('lazysite/layouts/' + layout + '/themes/' + name), { method: 'POST' })
      .then(function(r){ return window.mgJson(r); }).then(function(d) {
        if (!d.ok) { showStatus(d.error, true); return; }
        showStatus('Theme deleted.'); loadAll();
      }).catch(function(e){ showStatus('Error: ' + e.message, true); });
  });
}

function previewTheme(name, layout) {
  fetch(API + '?action=preview-grant&layout=' + encodeURIComponent(layout)
            + '&theme=' + encodeURIComponent(name), { method: 'POST' })
    .then(function(r){ return window.mgJson(r); }).then(function(d) {
      if (!d.ok) { showStatus(d.error, true); return; }
      showStatus('Previewing "' + name + '" - opening the site in a new tab.');
      syncStopPreview(); window.open('/', '_blank');
    }).catch(function(e){ showStatus('Error: ' + e.message, true); });
}

function clearPreview() {
  fetch(API + '?action=preview-clear', { method: 'POST' })
    .then(function(r){ return window.mgJson(r); }).then(function(d) {
      if (!d.ok) { showStatus(d.error, true); return; }
      showStatus('Preview cleared.'); syncStopPreview();
    }).catch(function(e){ showStatus('Error: ' + e.message, true); });
}

function syncStopPreview() {
  var on = /(?:^|;\s*)lzs_preview_active=1(?:;|$)/.test(document.cookie);
  var btn = document.getElementById('lzs-stop-preview');
  if (btn) btn.style.display = on ? '' : 'none';
}

// --- Upload a theme ---
// SM1582: the theme's zip is posted by one function so it can be posted again,
// the same bytes, once a missing layout is installed.
function postThemeZip(name, bytes) {
  return fetch(API + '?action=theme-upload&filename=' + encodeURIComponent(name),
    { method: 'POST', body: bytes }).then(function(r){ return window.mgJson(r); });
}

function themeUploaded(d, name) {
  // SM1386: installed, with any warning (stylesheets outside assets/) shown.
  if (d.warnings && d.warnings.length) {
    showStatus('Theme uploaded: ' + (d.name || name) + ' - ' + d.warnings.join('; '), true);
  } else {
    showStatus('Theme uploaded: ' + (d.name || name));
  }
}

// SM1582: the layouts a refusal says to install, one call each, in order, and
// stopping at the first that fails. Resolves { done: [names], failed: refusal|null }.
function installMissingLayouts(names) {
  var done = [];
  function next(i) {
    if (i >= names.length) return Promise.resolve({ done: done, failed: null });
    return fetch(API + '?action=layout-install', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ layout: names[i] })
    }).then(function(r){ return window.mgJson(r); }).then(function(d) {
      if (!d.ok) return { done: done, failed: d };
      done.push(names[i]);
      return next(i + 1);
    });
  }
  return next(0);
}

// SM1582 (ruled 2026-12-17): the server only offers; the page makes the two
// calls, each under its own grant. Shown to every caller the server says the
// repository offers the layout to - an operator holds the grant without listing
// it - and the server's own gate refuses a caller who lacks it.
function offerLayoutInstall(name, bytes, d) {
  var want = (d.install_with || []).map(function(c){ return c.layout; });
  if (!want.length) want = d.missing || [];
  var list = want.join(', ');
  return mgConfirm('This theme needs the layout ' + list + ', which is not installed. The repository offers '
    + (want.length === 1 ? 'it' : 'them') + '. Install ' + (want.length === 1 ? 'it' : 'each')
    + ' with its default theme, then add this theme? Nothing is activated.', { ok: 'Install and add' }).then(function(ok) {
    if (!ok) { showStatus(d.error, true); return; }
    showStatus('Installing ' + list + '...');
    return installMissingLayouts(want).then(function(res) {
      if (res.failed) {
        var f = res.failed;
        showStatus((f.error || 'Layout install failed.')
          + (f.kind === 'forbidden' ? ' Ask someone who holds manage_layouts to install it.' : '')
          + (res.done.length ? ' Installed: ' + res.done.join(', ') + '.' : '')
          + ' The theme is not installed.', true);
        loadAll();
        return;
      }
      return postThemeZip(name, bytes).then(function(d2) {
        if (!d2.ok) {
          showStatus('Layout ' + list + ' is installed, and the theme is not: ' + (d2.error || 'upload refused.'), true);
          loadAll();
          return;
        }
        themeUploaded(d2, name);
        loadAll(); loadCatalogue();
      });
    });
  });
}

function uploadTheme() {
  var fi = document.getElementById('theme-file');
  if (!fi.files.length) { showStatus('Select a .zip file first.', true); return; }
  var file = fi.files[0];
  if (!/\.zip$/i.test(file.name)) { showStatus('File must be a .zip archive.', true); return; }
  var reader = new FileReader();
  reader.onload = function(e) {
    var bytes = e.target.result;
    postThemeZip(file.name, bytes).then(function(d) {
        if (!d.ok) {
          if (d.kind === 'missing-layout' && d.offered) { return offerLayoutInstall(file.name, bytes, d); }
          showStatus(d.error, true);
          return;
        }
        themeUploaded(d, file.name);
        fi.value = ''; loadAll();
      }).catch(function(err){ showStatus('Upload failed: ' + err.message, true); });
  };
  reader.readAsArrayBuffer(file);
}

// --- Layouts repo setting ---
function loadLayoutsRepo() {
  fetch(API + '?action=layouts-repo-get').then(function(r){ return window.mgJson(r); })
    .then(function(d) {
      var input = document.getElementById('layouts-repo-input');
      if (input && d && d.ok && d.value) input.value = d.value;
    }).catch(function(){});
}

// SM118 pattern (field report): the repo field is this page's one explicit-save
// control, so flag unsaved edits via the shared mgDirtyGuard (manager layout).
// loadLayoutsRepo() populates it programmatically, which doesn't fire oninput.
function markRepoDirty()  { mgDirtyGuard.set('layouts-repo', 'repo-dirty'); }
function clearRepoDirty() { mgDirtyGuard.clear('layouts-repo'); }

function saveLayoutsRepo() {
  var input = document.getElementById('layouts-repo-input');
  if (!input) return;
  var value = (input.value || '').trim();
  fetch(API + '?action=layouts-repo-set', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ value: value })
  }).then(function(r){ return window.mgJson(r); }).then(function(d) {
    if (!d.ok) { showStatus(d.error || 'Save failed.', true); return; }
    clearRepoDirty();
    showStatus(value ? ('Layouts repo saved: ' + value) : 'Layouts repo cleared.');
  }).catch(function(e){ showStatus('Error: ' + e.message, true); });
}

// --- Browse the repo catalogue (manifest) ---
function loadCatalogue() {
  var box = document.getElementById('catalogue');
  box.innerHTML = '<span class="mg-empty">Loading catalogue...</span>';
  fetch(API + '?action=layouts-manifest').then(function(r){ return window.mgJson(r); })
    .then(function(d) {
      if (!d.ok) { box.innerHTML = ''; showStatus(d.error || 'Could not load catalogue.', true); return; }
      renderCatalogue(d.layouts || []);
    }).catch(function(e){ box.innerHTML = ''; showStatus('Error: ' + e.message, true); });
}

function renderCatalogue(layouts) {
  var box = document.getElementById('catalogue');
  if (!layouts.length) { box.innerHTML = '<span class="mg-empty">No layouts in the repo manifest.</span>'; return; }
  var html = '';
  for (var i = 0; i < layouts.length; i++) {
    var L = layouts[i];
    var cid = 'cat-' + L.name.replace(/[^A-Za-z0-9_-]/g, '_');
    html += '<div class="mg-row">';
    html += '<span class="mg-file-name">' + escHtml(L.name) + '</span>';
    if (L.version) html += '<span class="mg-tag">' + escHtml(L.version) + '</span>';
    if (L.installed) html += '<span class="mg-tag mg-tag-on">installed</span>';
    html += '<div class="mg-file-actions">';
    html += '<button class="mg-btn mg-btn-sm" onclick="toggleCat(\'' + cid + '\')">Themes</button>';
    if (L.installed) {
      html += '<button class="mg-btn mg-btn-change mg-btn-sm" onclick="installLayout(\'' + escHtml(L.name) + '\',\'\',true)">Update</button>';
    } else {
      html += '<button class="mg-btn mg-btn-change mg-btn-sm mg-btn-change" onclick="installLayout(\'' + escHtml(L.name) + '\',\'\')">Install</button>';
    }
    html += '</div></div>';
    // Per-theme rows (install a specific theme into the layout).
    html += '<div id="' + cid + '" hidden style="margin:0 0 0.5rem 1rem;">';
    var ths = L.themes || [];
    for (var j = 0; j < ths.length; j++) {
      var t = ths[j];
      html += '<div class="mg-row"><span class="mg-file-name">' + escHtml(t.name) + '</span>';
      if (t.name === L.default_theme) html += '<span class="mg-file-meta">default</span>';
      html += '<div class="mg-file-actions">';
      if (t.installed) {
        html += '<span class="mg-tag mg-tag-on">installed</span>';
      } else {
        html += '<button class="mg-btn mg-btn-change mg-btn-sm" onclick="installLayout(\''
          + escHtml(L.name) + '\',\'' + escHtml(t.name) + '\')">Install</button>';
      }
      html += '</div></div>';
    }
    html += '</div>';
  }
  box.innerHTML = html;
}

function toggleCat(id) { var el = document.getElementById(id); if (el) el.hidden = !el.hidden; }

function installLayout(layout, theme, update) {
  var label = 'layout "' + layout + '"' + (theme ? ' / theme "' + theme + '"' : ' (default theme)');
  var verb = update ? 'Update' : 'Install';
  mgConfirm(verb + ' ' + label + '? It will be installed but not activated - use its Activate button when you want to switch to it.', { ok: verb }).then(function(ok) {
    if (!ok) return;
    showStatus(verb + 'ing ' + label + '...');
    fetch(API + '?action=layout-install', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ layout: layout, theme: theme, update: update ? true : false })
    }).then(function(r){ return window.mgJson(r); }).then(function(d) {
      if (!d.ok) { showStatus(d.error || 'Install failed.', true); return; }
      var n = (d.themes_installed || []).length;
      var msg = 'Installed ' + layout + ' with ' + n + ' theme' + (n === 1 ? '' : 's');
      if (d.theme_errors && d.theme_errors.length) {
        showStatus(msg + ' - ' + d.theme_errors.join('; '), true);
      } else if (d.theme_warnings && d.theme_warnings.length) {
        // SM1386: installed, and told why it will look unstyled.
        showStatus(msg + ' - ' + d.theme_warnings.join('; '), true);
      } else {
        showStatus(msg + (d.activated ? ' and activated.' : ' - use Activate to switch to it.'));
      }
      loadAll(); loadCatalogue();
    }).catch(function(e){ showStatus('Install failed: ' + e.message, true); });
  });
}

loadAll();
loadLayoutsRepo();
syncStopPreview();
</script>

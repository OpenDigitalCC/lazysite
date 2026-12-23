---
title: Visitor statistics
auth: manager
search: false
---

<div id="status" class="mg-status"></div>

<div class="mg-card">
<div class="mg-card-header">
<span class="mg-card-title">Summary</span>
<button class="mg-btn mg-btn-sm" onclick="loadStats()">Refresh</button>
</div>
<div class="mg-card-body" id="stats-body">Loading&hellip;</div>
</div>

<div class="mg-card">
<div class="mg-card-header">
<span class="mg-card-title">Visitor journeys</span>
<button class="mg-btn mg-btn-sm" id="card-trails-toggle" aria-controls="trails-card-body"
        aria-expanded="false">Show</button>
</div>
<div class="mg-card-body" id="trails-card-body" hidden>
<div class="mg-line">
  <label for="trail-day">Day</label>
  <select id="trail-day" class="mg-inp" style="max-width:12rem"></select>
</div>
<div id="trails-body">Loading&hellip;</div>
</div>
</div>

<div class="mg-card" id="accounts-card" hidden>
<div class="mg-card-header">
<span class="mg-card-title">Visits by account</span>
</div>
<div class="mg-card-body" id="accounts-body">Loading&hellip;</div>
</div>

<script>
var API = '/cgi-bin/lazysite-manager-api.pl';
var statsScript = null;

function sesc(s) { var d = document.createElement('div'); d.textContent = (s == null ? '' : String(s)); return d.innerHTML; }
function showStatus(msg, isErr) {
  var s = document.getElementById('status');
  if (!s) return;
  s.textContent = msg;
  // SM697 follow-up: `mg-status-success`, not `mg-status-ok`. This page invented
  // a second name for the state every other page calls success - and because
  // the class is BUILT rather than written, no scan of class attributes found
  // it and the stylesheet never defined it. A successful status here has been
  // rendering unstyled.
  s.className = 'mg-status' + (isErr ? ' mg-status-error' : ' mg-status-success');
}

function fmtBytes(b) {
  b = +b || 0;
  var u = ['B', 'KB', 'MB', 'GB', 'TB'], i = 0;
  while (b >= 1024 && i < u.length - 1) { b /= 1024; i++; }
  return (i ? b.toFixed(1) : b) + ' ' + u[i];
}
function fmtNum(n) { return (+n || 0).toLocaleString(); }

// Find the stats extension (must be enabled), then run its refresh action.
function loadStats() {
  var body = document.getElementById('stats-body');
  body.textContent = 'Scanning the access log…';
  fetch(API + '?action=extension-list').then(function (r) { return window.mgJson(r); }).then(function (d) {
    if (!d.ok) { body.textContent = d.error || 'Failed to load extensions.'; return; }
    var p = (d.extensions || []).filter(function (x) { return x.id === 'stats'; })[0];
    if (!p) { body.innerHTML = 'The Visitor Stats extension is not installed.'; return; }
    if (!p._enabled) {
      body.innerHTML = 'Enable the <b>Visitor Statistics</b> extension on the '
        + '<a href="/manager/extensions">Extensions</a> page, then set its access-log path on the '
        + '<a href="/manager/extension-config">Extensions - configure</a> page.';
      return;
    }
    statsScript = p._script;
    initTrails(p);   // SM399: the descriptor already carries the days; no second round trip
    refreshStats(++statsRun, 1);
  }).catch(function (e) { body.textContent = 'Error: ' + e.message; });
}

// SM1618: A LARGE LOG IS READ IN STEPS. The refresh answers `partial: true` while
// the extension has more of the visitor log to read (each call saves its place),
// so the page asks again until the answer is whole.
//
// SM1643: THERE IS NO NUMBER OF ROUNDS AT WHICH IT GIVES UP. A fixed number (it
// was 30) stopped a log of 74 steps after 40 percent of it, in a page that then
// showed the figures of that part as the figures. The page now asks until the
// answer is whole, and says as it goes how much of the log has been read. It
// stops early only when it must - an error, an answer that read no line, a newer
// load or leaving the page - and what it shows then says how much was read and
// that it is not all. `statsRun` numbers each load: a newer Refresh, or leaving
// the page, ends an older repeat at its next answer. `statsHow` is the page's
// last account of the read, so that a failure can say where it stopped.
var statsRun = 0;
var statsHow = '';
window.addEventListener('pagehide', function () { statsRun++; });

// How much of the log a partial answer says is read: "12.3 MB of 455.0 MB (2%)".
// An answer without the log's size (an older extension) says what is left.
function statsHowMuch(ing, lines) {
  var left = +(ing && ing.remaining_bytes) || 0, total = +(ing && ing.total_bytes) || 0;
  if (!total) return fmtNum(lines) + ' lines read, ' + fmtBytes(left) + ' left';
  var done = Math.max(0, total - left);
  return fmtBytes(done) + ' of ' + fmtBytes(total) + ' (' + Math.floor(done * 100 / total) + '%)';
}

// SM1643 (review F6): THE REPEAT HAS A PACE AND A LIMIT, THOUGH NO NUMBER OF ROUNDS.
// Two steps are at least STATS_STEP_GAP ms apart, so a small `ingest_max_lines` (a step that
// reads a few lines and returns at once) cannot make the page ask without pause. The repeat
// stops, and says so, when STATS_STALL_STEPS steps in a row leave the bytes still to read
// no smaller than the step before (a log that grows as fast as it is read, or a read that
// does not advance): the figures then say how much was read and that it is not all.
// `busy` answers (another read holds the cache: the extension read nothing) are shown as
// that and repeated every STATS_BUSY_GAP ms, stopping after STATS_BUSY_STEPS in a row.
var STATS_STEP_GAP = 250, STATS_STALL_STEPS = 5, STATS_BUSY_GAP = 3000, STATS_BUSY_STEPS = 40;
function statsWait(ms) { return new Promise(function (resolve) { setTimeout(resolve, ms); }); }

function refreshStats(run, round, lines, st) {
  var body = document.getElementById('stats-body');
  lines = lines || 0;
  st = st || { left: -1, stalled: 0, busy: 0 };
  if (round === 1) statsHow = '';
  return fetch(API + '?action=extension-action&extension=stats', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ script: statsScript, action_id: 'refresh' })
  }).then(function (r) { return window.mgJson(r); }).then(function (d) {
    if (run !== statsRun) return;          // a newer load, or the page was left
    renderStats(d);
    if (!(d && d.ok && d.partial)) {
      if (round > 1) showStatus('');
      loadAccounts();                      // after the read, so two calls never write the cache at once
      return;
    }
    var ing = d.ingest || {};
    lines += +ing.lines_read || 0;
    statsHow = statsHowMuch(ing, lines);
    var left = +ing.remaining_bytes || 0;
    if (ing.busy) {
      st = { left: left, stalled: 0, busy: st.busy + 1 };
      if (st.busy >= STATS_BUSY_STEPS) {
        showStatus('Another read of the visitor log is still in progress: ' + statsHow + ' of it has been read. '
          + 'These figures cover only that part, not all of the log: press Refresh to carry on.', true);
        return;
      }
      showStatus('Another read of the visitor log is in progress: ' + statsHow + ' of it has been read; '
        + 'asking again in a few seconds. These figures cover only what has been read so far.', false);
      return statsWait(STATS_BUSY_GAP).then(function () {
        if (run !== statsRun) return;
        return refreshStats(run, round + 1, lines, st);
      });
    }
    if (!(+ing.lines_read > 0)) {
      showStatus('The visitor log is no longer being read: ' + statsHow + ' of it has been read. '
        + 'These figures cover only that part, not all of the log: press Refresh to carry on.', true);
      return;
    }
    st = { left: left, stalled: (st.left >= 0 && left >= st.left) ? st.stalled + 1 : 0, busy: 0 };
    if (st.stalled >= STATS_STALL_STEPS) {
      showStatus('The visitor log is no longer being read to its end: ' + statsHow + ' of it has been read and the '
        + 'part still to read has stopped getting smaller. These figures cover only that part, not all of the log: '
        + 'press Refresh to carry on.', true);
      return;
    }
    showStatus('Reading the visitor log: ' + statsHow + ', step ' + round
      + '. These figures cover only what has been read so far.', false);
    return statsWait(STATS_STEP_GAP).then(function () {
      if (run !== statsRun) return;
      return refreshStats(run, round + 1, lines, st);
    });
  }).catch(function (e) {
    if (run !== statsRun) return;
    if (round > 1) {
      showStatus('Error: ' + e.message + ' Only part of the visitor log has been read (' + statsHow
        + '), so the figures shown are not all of it: press Refresh to carry on.', true);
    }
    else { body.textContent = 'Error: ' + e.message; }
  });
}

function renderStats(d) {
  var body = document.getElementById('stats-body');
  if (!d || !d.ok) {
    body.innerHTML = '<p class="mg-muted">' + sesc((d && d.error) || 'No stats available.') + '</p>'
      + '<p class="mg-muted">Visits are recorded automatically (the first-party access log); '
      + 'this message appears only when that is turned off on the '
      + '<a href="/manager/extension-config">Extensions - configure</a> page and the web-server log is not readable.</p>';
    return;
  }
  var h = '';
  // SM941: NO TILE ON THIS PAGE CLAIMS TO COUNT PEOPLE ANY MORE.
  //
  // It said "human" in four places, and the engine never measured that. The
  // class was a fall-through reached when no automation rule matched - it did
  // not even consult the browser test it had already computed - so a request
  // with NO user-agent at all was counted here as a person. On one measured day
  // of a live log that was 4,227 requests, the largest single "human" agent on
  // the site, and 43% of the class was empty-UA or self-declared automation
  // including our own page fetcher.
  //
  // The release manager's instruction was to stop calling it something it is
  // not: we cannot know a request came from a person, we can know when it did
  // not, so whatever is human is somewhere inside this group. The group is
  // therefore an UPPER BOUND and the tiles say so. An operator seeing a smaller
  // honest number is the point of the change, not a cost of it.
  //
  // SM329: 'Page views' says what the number is. It used to count every image
  // and stylesheet on the page, so it fell sharply the day that was fixed - and
  // a headline number that drops without explanation reads as lost traffic. The
  // assets are shown beside it rather than dropped silently, so the subtraction
  // is visible on the page an operator actually reads.
  //
  // SM941 DOES THE SAME THING FOR 404s, FOR THE SAME REASON. Page views used to
  // include every request that missed, and on the measured site that was 8,023
  // of 15,979 - so this release roughly halves the headline. 'Not found' is the
  // tile that accounts for the drop, beside 'Images and files' which accounts
  // for SM329's. Both subtractions are visible on the page rather than only in
  // a changelog the person reading the tile will never see.
  h += '<div class="mg-stat-tiles">'
     + tile('Page views', fmtNum(d.hits),
            'Pages successfully fetched in this window, by callers we could '
          + 'not attribute to automation. Images and files, and requests that '
          + 'found nothing, are the two tiles beside this one; every other '
          + 'kind of caller is in Who’s calling below.')
  // N141B-F: "Unique visitors" COUNTED ONE CLASS ONLY, and did not say so.
  //
  // The tile showed 48 where totals.unique_visitors was 153, so the same field
  // name meant two different measurements on two surfaces. The VALUE was always
  // right - stats.pl counts one class here on purpose, because this tile sits
  // beside Page views, which counts the same class, and summing every IP would
  // put scanners in the headline. What was wrong was the label.
  //
  // SM941 AV3 settled the other half: the EXPORT was the surface summing every
  // class, which is how it came to publish more unique visitors than visits -
  // 4,359 across 4,241 on one live site, which a unique visitor cannot do. Both
  // surfaces now read the same field, so the two answers agree (SM335).
     + tile('Unattributed' + (d.anonymised ? ' *' : ''), fmtNum(d.unique_visitors),
            'Addresses we could not attribute to automation. This is the MOST '
          + 'this could be in people - anything a person did is in here, and so '
          + 'is any automation that declared nothing and behaved like a '
          + 'browser. Every caller we could name is in Who’s calling below.')
     + tile('Images and files', fmtNum(d.asset_hits || 0),
            'Images, stylesheets and downloads fetched successfully in this '
          + 'window by the same group of callers as Page views.')
  // SM1203: the installed app keeping a page for offline use. Counted beside
  // Page views and not in them; no tile when the app made none, so a site
  // without the app sees nothing new.
     + (d.app_hits ? tile('App page refreshes', fmtNum(d.app_hits),
            'Fetches the installed app made in this window to keep a page for '
          + 'offline use. Not visits.') : '')
  // SM941 AV2: THE 404s, WHERE THE OPERATOR CAN SEE THEM.
  //
  // These were inside Page views. Nobody read a page, so they are not visits -
  // but they are not nothing either: a steady count here is either a broken
  // link somebody is following or a path the site used to serve, and the
  // 'Pages that were not found' block further down this page names them.
     + tile('Not found', fmtNum(d.error_hits || 0),
            'Requests in this window that got an error rather than a page - '
          + 'mostly 404s. These used to be counted in Page views, which is why '
          + 'that number falls when this release is installed. The paths are '
          + 'listed under Pages that were not found.')
  // SM888 S3: AND THE ONE THAT COUNTS EVERYONE SAYS SO.
  //
  // Measured in stats.pl, not assumed from the row it sits in: `bytes` is
  // added for EVERY caller, before the class filter the other tiles sit
  // behind. So four tiles in this row count one group and the fifth counts
  // everyone, and nothing said which was which - an operator comparing Data
  // served against Page views is dividing by the wrong population, and on a
  // scanned site the difference is large.
  //
  // Stated rather than recomputed, for N141B-F's reason: the number is not
  // wrong, and narrowing it would quietly change what a sysop has been
  // reading. If it should be narrowed that is a decision, not a label fix.
     + tile('Data served', fmtBytes(d.bytes),
            'Total bytes sent to EVERY caller in this window - people, AI, '
          + 'bots and scanners alike. The other tiles in this row count one '
          + 'group of callers; this one counts the lot.')
     + tile('Window', d.window_days + ' days')
     + '</div>';

  // Traffic breakdown - separates people from AI / bots / noise / operator.
  if (d.classes) {
    // N141B-F: DERIVED FROM THE PAYLOAD, not listed here.
    //
    // This was a hard-coded list of five, and the engine has six classes. The
    // missing one was `scanner` - 8,714 visits, 58.7% of the traffic on the
    // instrument - so the tiles omitted the LARGEST class and the bar below
    // drew the remaining 41.3% as if it were the whole.
    //
    // stats.pl already learned this lesson and says so at the point it builds
    // the payload: it derives `classes` from @CLASSES "so a sixth class cannot
    // be left off this view the way `scanner` was left off the index". This
    // page was the view it meant. Copying the list again here is what put it
    // one release behind the engine, so the list now comes from the answer and
    // only the PRESENTATION - a human label, a colour - is held locally.
    //
    // A class with no entry below is still drawn, under its own key. An
    // unlabelled class on the page is a small untidiness; a class missing from
    // a total is a wrong number.
    //
    // SM941: `human` became `unattributed` and `no_agent` arrived beside it.
    // ON AN EXISTING SITE THIS PAGE IS NOT REPLACED BY AN UPGRADE - it installs
    // under the `seed` bucket - so the two new classes will draw under their raw
    // keys in grey until the operator takes the new page. That is the property
    // the comment above was written for and it holds: the classes still appear
    // and the percentages are still true, which is why this is a labelling lag
    // and not a wrong number.
    var LABELS = { unattributed: 'Unattributed', no_agent: 'No user-agent',
                   logged_in: 'Logged-in', ai: 'AI assistants',
                   bot: 'Bots', noise: 'Noise / probes', scanner: 'Scanners' };
    var COLOURS = { unattributed: '#2e8b57', no_agent: '#7a8b2e',
                    logged_in: '#3a7bd5', ai: '#8e44ad',
                    bot: '#d98a1f', noise: '#b03a3a', scanner: '#6b6b6b' };
    var ORDER = ['unattributed', 'no_agent', 'logged_in', 'ai', 'bot',
                 'scanner', 'noise'];
    var keys = Object.keys(d.classes).sort(function (a, b) {
      var ia = ORDER.indexOf(a), ib = ORDER.indexOf(b);
      if (ia < 0) ia = ORDER.length;
      if (ib < 0) ib = ORDER.length;
      return ia - ib || (a < b ? -1 : a > b ? 1 : 0);
    });
    var defs = keys.map(function (k) { return [k, LABELS[k] || k]; });
    // SM424: OPEN by default. This and Hits per day are the two an operator
    // opens the page for, so collapsing them by default would trade one
    // annoyance for another - the block exists so they CAN be shut, not so
    // that the answer starts hidden.
    var au = '<div class="mg-stat-tiles">';
    defs.forEach(function (p) {
      var c = d.classes[p[0]] || { hits: 0, visitors: 0 };
      au += '<div class="mg-stat-tile"><div class="mg-stat-value">' + fmtNum(c.hits) + '</div>'
          + '<div class="mg-stat-label">' + sesc(p[1])
          + ' <span class="mg-muted">(' + fmtNum(c.visitors) + ' IP' + (c.visitors === 1 ? '' : 's') + ')</span>'
          + '</div></div>';
    });
    au += '</div>';
    // Proportional split bar - a visual quick-read of the audience mix.
    // The same derived set, so the bar and the tiles above it can never
    // disagree about which classes exist - and mixTotal below sums every class
    // the engine reported, which is what makes the percentages true.
    var mix = defs.map(function (p) { return [p[0], COLOURS[p[0]] || '#8a8a8a']; });
    var mixTotal = mix.reduce(function (s, p) { return s + ((d.classes[p[0]] || {}).hits || 0); }, 0);
    if (mixTotal > 0) {
      au += '<div class="mg-split-bar" style="display:flex;height:14px;border-radius:7px;overflow:hidden;margin:0.4rem 0">';
      mix.forEach(function (p) {
        var hits = (d.classes[p[0]] || {}).hits || 0;
        if (hits <= 0) return;
        var pct = (hits / mixTotal * 100);
        var lbl = (defs.filter(function (x) { return x[0] === p[0]; })[0] || [p[0], p[0]])[1];
        au += '<span style="width:' + pct.toFixed(2) + '%;background:' + p[1] + '" '
            + 'title="' + sesc(lbl) + ': ' + fmtNum(hits) + ' (' + pct.toFixed(1) + '%)"></span>';
      });
      au += '</div>';
    }
    au += '<p class="mg-muted">Classified from the log alone (user-agent + path) - an estimate, not '
        + 'authenticated. &ldquo;Logged-in&rdquo; and &ldquo;AI&rdquo; are attributed per request, not per session.</p>';
    h += block( 'audience', 'Who\u2019s calling', au, 1 );
  }
  if (d.anonymised) h += '<p class="mg-muted">* visitor IPs are anonymised (last octet zeroed) before counting.</p>';

  // Per-day bar chart
  if (d.per_day && d.per_day.length) {
    var max = d.per_day.reduce(function (m, x) { return x.count > m ? x.count : m; }, 0) || 1;
    var pd = '<div class="mg-bars">';
    d.per_day.forEach(function (x) {
      var pct = Math.round(x.count / max * 100);
      pd += '<div class="mg-bar-row"><span class="mg-bar-label">' + sesc(x.day) + '</span>'
          + '<span class="mg-bar"><span class="mg-bar-fill" style="width:' + pct + '%"></span></span>'
          + '<span class="mg-bar-val">' + fmtNum(x.count) + '</span></div>';
    });
    h += block( 'perday', 'Hits per day', pd + '</div>', 1 );
  }

  // SM213: month-on-month trend (filled async from the durable stats index).
  // SM424: MONTH ON MONTH IS A SECOND ROUND TRIP. `analyse_visitors&index=1`
  // ran on every page load whether anyone looked at the deltas or not. It is
  // now a block like the rest, and blockLoaders fetches it the first time it
  // is opened.
  h += block( 'monthly', 'Month on month',
      '<div id="mom-block"><p class="mg-muted">Loading&hellip;</p></div>', 0 );

  h += block( 'pages', 'Top pages and referrers',
      '<div class="mg-stat-cols">'
    + pageTable('Top pages', d.top_pages)
    + refBlock(d.referrers)
    + '</div>', 1 );   // open by default: the one most operators come for

  // SM363: how people MOVED, which SM336 computed and nothing displayed.
  // `exit` is the most actionable field a content owner can have - it names
  // where the argument fails - and `depth` turns "60% bounced" into which page
  // they bounced off.
  if (d.journeys) {
    var j = d.journeys;
    var depthKeys = Object.keys(j.depth || {});
    if (d.sessions || depthKeys.length || (j.entry || []).length) {
      // SM424: ONE block for the whole subject rather than a bare heading
      // followed by a second collapsible. Depth, entry and exit answer the
      // same question - what a visit looked like - so an operator who does
      // not want that question does not want any of it.
      var vis = '<div class="mg-checks"><span class="mg-tag mg-tag-auto">visits: '
              + fmtNum(d.sessions) + '</span>';
      // A visit ends on thirty minutes of silence or a day change, so the ones
      // still open are not counted yet. Said here rather than left to look
      // like an undercount.
      depthKeys.sort().forEach(function (k) {
        vis += '<span class="mg-tag mg-tag-auto">' + sesc(k) + ' page(s): '
             + fmtNum(j.depth[k]) + '</span>';
      });
      vis += '</div><div class="mg-stat-cols">'
           + pageTable('Where visits started', j.entry)
           + pageTable('Where visits ended', j.exit)
           + '</div>';
      h += block( 'visits', 'Visits', vis, 0 );
    }
  }

  // SM363: devices, and - where the operator has switched it on - the search
  // terms visitors typed. Both were computed, stored per day and carried in
  // this payload while the page rendered neither, so an operator who enabled
  // search terms saw nothing happen and reasonably concluded it did not work.
  if (d.devices && Object.keys(d.devices).length) {
    // SM888 S3: WHAT THESE NUMBERS COUNT, stated in the block rather than in a
    // title attribute. A tile is a glance and a tooltip suits it; an opened
    // block is being read, and "mobile: 412" with no denominator invites the
    // reader to assume visitors or sessions. They are PAGE VIEWS, and from the
    // same group of callers as the Page views tile (SM941: `unattributed`, not
    // "human" - the engine never measured that), over the same window. Assets
    // are excluded on purpose (SM336 item 6),
    // because counting a stylesheet would report the device that fetched it
    // once per file the layout happens to load.
    var dev = '<p class="mg-muted">Page views in this window, by device, from '
            + 'the same callers as the Page views tile. '
            + 'Images and files are not counted.</p>'
            + '<div class="mg-checks">';
    Object.keys(d.devices).sort(function (a, b) { return d.devices[b] - d.devices[a]; })
      .forEach(function (k) {
        dev += '<span class="mg-tag mg-tag-auto">' + sesc(k) + ': ' + fmtNum(d.devices[k]) + '</span>';
      });
    h += block( 'devices', 'Devices', dev + '</div>', 0 );
  }

  // ABSENT, not empty, when the switch is off - an empty list reads as "nobody
  // searched" and the truth is "nobody was asked". So no block at all.
  //
  // sesc() on every term is load-bearing here and nowhere else on this page:
  // these are the visitor's own words, taken from a query string, and they are
  // the first field the manager renders whose content a stranger chooses. They
  // are NOT put in an href - a search term is not a URL.
  if (d.search_terms && d.search_terms.length) {
    var st = '<table class="mg-table"><thead><tr><th>Term</th><th>Searches</th></tr>'
           + '</thead><tbody>';
    d.search_terms.forEach(function (t) {
      st += '<tr><td style="word-break:break-all">' + sesc(t.key) + '</td><td>'
          + fmtNum(t.count) + '</td></tr>';
    });
    st += '</tbody></table>';
    st += '<p class="mg-muted">A term is only recorded once ' + fmtNum(3)
        + ' separate visits have used it, so a one-off is never stored.</p>';
    h += block( 'search', 'What visitors searched for', st, 0 );
  }

  // Status codes
  if (d.status) {
    var codes = Object.keys(d.status).sort();
    var sc = '<div class="mg-checks">';
    codes.forEach(function (c) { sc += '<span class="mg-tag mg-tag-auto">' + sesc(c) + ': ' + fmtNum(d.status[c]) + '</span>'; });
    h += block( 'status', 'Status codes', sc + '</div>', 0 );
  }

  // Recent server errors - synthesised categories + counts only (no raw lines,
  // addresses or paths).
  if (d.errors && d.errors.available) {
    var cats = d.errors.categories || [];
    var er = '';
    if (!cats.length) {
      er = '<p class="mg-muted">No recent errors.</p>';
    } else {
      er = '<div class="mg-checks">';
      cats.forEach(function (c) {
        er += '<span class="mg-tag mg-tag-auto">' + sesc(c.label) + ': ' + fmtNum(c.count) + '</span>';
      });
      er += '</div>';
    }
    h += block( 'errors', 'Recent server errors', er, 0 );
  }

  // N141B-F: REMOVED - "0 log lines scanned."
  //
  // This read `d.scanned_lines` and `d.capped`, and the engine has never sent
  // either: `scanned_lines` appears nowhere else in the tree. fmtNum does
  // `(+n || 0)`, so `+undefined` is NaN, NaN || 0 is 0, and the line rendered
  // the constant string "0 log lines scanned." under a panel full of numbers -
  // on every load, on every site, since it was written. `(capped)` could never
  // appear at all.
  //
  // DELETED RATHER THAN IMPLEMENTED. A provenance line is a good idea and the
  // reader would be right to want one, but the honest choice between "make the
  // engine count lines" and "stop printing a number nobody measured" is the
  // second: the first is new work, and until it is done the page should not
  // claim a measurement. A panel that states its own scan size as zero
  // undermines every figure above it.
  body.innerHTML = h;
  bindBlocks();
}

// SM213: best-effort month-on-month indicator from the durable per-day store's
// index. Silent if the operator lacks the analytics capability or there is no
// data yet - the dashboard is an indicator, not a full analytics view.
function loadMonthly() {
  var el = document.getElementById('mom-block');
  if (!el) return;
  fetch(API + '?action=analyse_visitors&index=1')
    .then(function (r) { return window.mgJson(r); })
    .then(function (d) {
      if (!d || !d.ok || !d.months || !d.months.length) return;
      var m = d.months.slice(-12);
      var max = m.reduce(function (a, x) { return x.pageviews > a ? x.pageviews : a; }, 0) || 1;
      var h = '<div class="mg-sec">Month on month <span class="mg-muted">(people pageviews)</span></div>';
      if (d.data_from) h += '<p class="mg-muted" style="margin:0 0 0.4rem">Aggregates held since ' + sesc(d.data_from) + '.</p>';
      h += '<div class="mg-bars">';
      m.forEach(function (x) {
        var pct = Math.round((x.pageviews || 0) / max * 100);
        var delta = '';
        if (x.delta_pageviews != null) {
          var up = x.delta_pageviews >= 0;
          delta = ' <span style="color:' + (up ? '#2e8b57' : '#b03a3a') + '">'
                + (up ? '▲' : '▼') + ' ' + fmtNum(Math.abs(x.delta_pageviews)) + '</span>';
        }
        h += '<div class="mg-bar-row"><span class="mg-bar-label">' + sesc(x.month) + '</span>'
           + '<span class="mg-bar"><span class="mg-bar-fill" style="width:' + pct + '%"></span></span>'
           + '<span class="mg-bar-val">' + fmtNum(x.pageviews) + delta + '</span></div>';
      });
      h += '</div>';
      el.innerHTML = h;
    })
    .catch(function () { /* best-effort: leave the block empty */ });
}

// N141B-F: an optional NOTE on the label.
//
// Several tiles measure something narrower than their label suggests - the
// visitor tile counts one class, beside a Page views that counts the same one -
// and the page had nowhere to say so. The agent's report of four unnamed denominators on one
// screen is this: the numbers were right and nothing said what each was of.
//
// A title attribute, not body text: the tiles are a glance, and a sentence
// under each would stop them being one.
function tile(label, value, note) {
  return '<div class="mg-stat-tile"' + ( note ? ' title="' + sesc(note) + '"' : '' )
       + '><div class="mg-stat-value">' + sesc(value)
       + '</div><div class="mg-stat-label">' + sesc(label) + '</div></div>';
}
// SM424: ONE BLOCK AT A TIME. The operator's report was that this page renders
// every block at once, so somebody looking for one of them scrolls past all of
// them - and the page grows with each block added.
//
// <details> rather than a JS accordion: it is keyboard-operable and readable by
// a screen reader without anything written here, and a block that fails to
// render leaves the rest of the page intact rather than taking the accordion
// with it.
//
// The open set is remembered per viewer, because an operator who checks
// Referrers every morning should not reopen it every morning. localStorage can
// throw outright (a private window, site data blocked), so every read and write
// is guarded and the page renders correctly with no stored value at all.
// NEVER STORED means the default applies, which is not the same as SHUT - a
// first visit must show what the page is for. The distinction lives here so
// the blocks inside the report and the two whole cards below cannot disagree
// about it.
function blockOpen(key, openByDefault) {
  try {
    var v = localStorage.getItem('lzs-stats-' + key);
    return (v === null) ? !!openByDefault : (v === 'open');
  } catch (e) { return !!openByDefault; }
}
function statsToggle(key, isOpen) {
  try { localStorage.setItem('lzs-stats-' + key, isOpen ? 'open' : 'shut'); }
  catch (e) { /* nothing to remember with - the block still opens */ }
}
function block(key, title, inner, openByDefault) {
  var isOpen = blockOpen(key, openByDefault);
  // The key travels in data-block; the listener is bound by bindBlocks below.
  return '<details class="mg-stat-block" data-block="' + sesc(key) + '"'
       + (isOpen ? ' open' : '')
       + '><summary class="mg-sec">' + sesc(title) + '</summary>'
       + inner + '</details>';
}

// INLINE HANDLERS ARE THE MANAGER'S CSP DEBT - a nonce does not reach an
// attribute, so anything bound that way breaks the moment the policy is
// enforced. These blocks are rebuilt on every render, so the binding happens
// after the write rather than once at load.
// A block whose contents cost a request of their own. The report itself is one
// payload assembled from buckets the ingest has already parsed, so splitting
// THAT would multiply the ingest rather than divide it - but these are separate
// calls, and they should follow the operator rather than run regardless.
var blockLoaders = { monthly: loadMonthly };
var blockLoaded  = {};
function blockMaybeLoad(key, isOpen) {
  if (!isOpen || blockLoaded[key] || !blockLoaders[key]) return;
  blockLoaded[key] = 1;
  blockLoaders[key]();
}
function bindBlocks() {
  var els = document.querySelectorAll('details[data-block]');
  Array.prototype.forEach.call(els, function (el) {
    var key = el.getAttribute('data-block');
    el.addEventListener('toggle', function () {
      statsToggle(key, el.open);
      blockMaybeLoad(key, el.open);
    });
    // A block this viewer left open is open on arrival, and no toggle event
    // fires for that - so it would sit on "Loading..." for ever.
    blockMaybeLoad(key, el.open);
  });
}

function bindCard(key, bodyId, load) {
  var btn = document.getElementById(key + '-toggle');
  if (btn) {
    btn.addEventListener('click', function () { cardToggle(key, bodyId, load); });
  }
}

// SM424: the same rule for a WHOLE CARD. Trails is its own card below the
// report, and an operator who came for hits per day scrolls past it. It
// collapses the same way, remembers the same way, and its fetch is DEFERRED to
// the first open - a card nobody expands costs no request at all, which the
// unconditional load it replaced did on every page load whether anyone looked
// or not. (The blocked-address card that shared this rule moved to Extension
// Config in SM703.)
var cardLoaded = {};
function cardSet(key, bodyId, open, load) {
  var el = document.getElementById(bodyId);
  if (!el) return;
  var btn = document.getElementById(key + '-toggle');
  el.hidden = !open;
  if (btn) {
    btn.textContent = open ? 'Hide' : 'Show';
    btn.setAttribute('aria-expanded', open ? 'true' : 'false');
  }
  if (open && !cardLoaded[key]) { cardLoaded[key] = 1; load(); }
}
function cardToggle(key, bodyId, load) {
  var el = document.getElementById(bodyId);
  if (!el) return;
  var open = el.hidden;    // hidden now means this click opens it
  statsToggle(key, open);
  cardSet(key, bodyId, open, load);
}

function pageTable(title, rows) {
  var h = '<div class="mg-stat-col"><div class="mg-sec">' + sesc(title) + '</div>';
  if (!rows || !rows.length) { return h + '<p class="mg-muted">None.</p></div>'; }
  h += '<table class="mg-table"><thead><tr><th>Page</th><th>Hits</th></tr></thead><tbody>';
  rows.forEach(function (r) {
    h += '<tr><td style="word-break:break-all">'
       + '<a href="' + encodeURI(r.key) + '" target="_blank" rel="noopener">' + sesc(r.key) + '</a>'
       + '</td><td>' + fmtNum(r.count) + '</td></tr>';
  });
  return h + '</tbody></table></div>';
}
function refBlock(ref) {
  ref = ref || { external: [], internal: 0, direct: 0 };
  var h = '<div class="mg-stat-col"><div class="mg-sec">Referrers</div>';
  h += '<div class="mg-checks" style="margin-bottom:.5rem">'
     + '<span class="mg-tag mg-tag-auto">Direct: ' + fmtNum(ref.direct) + '</span>'
     + '<span class="mg-tag mg-tag-auto">Internal: ' + fmtNum(ref.internal) + '</span></div>';
  var ext = ref.external || [];
  if (!ext.length) { return h + '<p class="mg-muted">No external referrers.</p></div>'; }
  h += '<table class="mg-table"><thead><tr><th>External referrer</th><th>Hits</th></tr></thead><tbody>';
  ext.forEach(function (r) {
    h += '<tr><td style="word-break:break-all">' + sesc(r.key) + '</td><td>' + fmtNum(r.count) + '</td></tr>';
  });
  return h + '</tbody></table></div>';
}



// SM399: the journeys panel - the ONE question the aggregates above cannot
// answer.
//
// Everything else on this page is a marginal count. "Where visits started" and
// "Where visits ended" are already rendered from the aggregates over every
// visit, so they are deliberately NOT repeated here: trails are capped and
// expire, so a second copy would disagree with the first on a busy site and an
// operator would have no way to tell which was wrong. What is left is the
// order, which no aggregate can reconstruct once the event ring rolls.
//
// NO INLINE HANDLERS. The rest of this page uses onclick attributes, which are
// the whole of what breaks under an enforcing CSP (script-src-attr, and a nonce
// does not apply to them). New UI does not add to that debt: the listeners here
// are bound from this script block, which already passes.
var trailDays = [];

function fmtGap(sec) {
  sec = +sec || 0;
  if (sec < 60) return sec + 's';
  var m = Math.floor(sec / 60);
  return m + 'm' + (sec % 60 ? ' ' + (sec % 60) + 's' : '');
}

// The day list comes from the extension descriptor, which builds it from the trail
// files that EXIST - so a day is only offered while its file is really there.
function initTrails(extension) {
  var sel = document.getElementById('trail-day');
  var body = document.getElementById('trails-body');
  if (!sel || !body) return;
  var act = (extension.actions || []).filter(function (a) { return a.id === 'trails'; })[0];
  trailDays = (act && act.choices) ? act.choices.map(function (c) { return c.id; }) : [];
  if (!trailDays.length) {
    body.innerHTML = '<p class="mg-muted">No journeys recorded yet. Visits are written when they '
      + 'finish - a visit ends on thirty minutes of silence - so a day appears here shortly after '
      + 'its first completed visit.</p>';
    sel.innerHTML = '';
  } else {
    sel.innerHTML = trailDays.map(function (d) {
      return '<option value="' + sesc(d) + '">' + sesc(d) + '</option>';
    }).join('');
    sel.addEventListener('change', function () { loadTrails(sel.value); });
  }
  // SM424: the day LIST rides along on the descriptor the summary already
  // fetched, so filling the select costs nothing and is done either way. The
  // day's journeys are a second round trip, and that one waits until somebody
  // opens the card.
  // JOURNEYS DOES NOT REMEMBER BEING OPEN, deliberately, and it is the only
  // card that does not.
  //
  // SM424 remembers each card's state so an operator who lives on one section
  // does not reopen it every visit. That is right for the cheap cards, which
  // ride on the summary the page already fetched. Journeys is a SECOND round
  // trip, and remembering it open means paying that on every page load for a
  // choice made once - which is what the release manager saw and asked for.
  //
  // So it starts closed every time, and its fetch happens when somebody opens
  // it. Closing the loop the other way - remembering the state but not
  // fetching - would show an open card with nothing in it, which is worse.
  cardSet( 'card-trails', 'trails-card-body', 0, trailsLoadCurrent );
}

function trailsLoadCurrent() {
  var sel = document.getElementById('trail-day');
  if (sel && sel.value) loadTrails(sel.value);
}

function loadTrails(day) {
  var body = document.getElementById('trails-body');
  if (!body || !statsScript || !day) return;
  body.textContent = 'Loading journeys…';
  fetch(API + '?action=extension-action&extension=stats', {
    method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ script: statsScript, action_id: 'trails', params: { choice: day } })
  }).then(function (r) { return window.mgJson(r); }).then(renderTrails)
    .catch(function (e) { body.textContent = 'Error: ' + e.message; });
}

function renderTrails(d) {
  var body = document.getElementById('trails-body');
  if (!d || !d.ok) {
    body.innerHTML = '<p class="mg-muted">' + sesc((d && d.error) || 'No journeys for that day.') + '</p>';
    return;
  }
  var h = '<div class="mg-checks">'
        + '<span class="mg-tag mg-tag-auto">visits recorded: ' + fmtNum(d.visits) + '</span>'
        + '<span class="mg-tag mg-tag-auto">kept for ' + fmtNum(d.retention_days) + ' days</span>'
        + '</div>';

  var j = d.journeys || [];
  if (j.length) {
    // Counted over the WHOLE day, not over the sample below - said on the page
    // because a reader cannot otherwise tell which of the two numbers a row is
    // derived from.
    h += '<div class="mg-sec">Routes taken (all ' + fmtNum(d.summary_covers) + ' visits)</div>';
    h += '<table class="mg-table"><thead><tr><th>Route</th><th>Visits</th></tr></thead><tbody>';
    j.forEach(function (r) {
      h += '<tr><td><code>' + sesc(r.key) + '</code></td><td>' + fmtNum(r.count) + '</td></tr>';
    });
    h += '</tbody></table>';
  }

  var t = d.trails || [];
  if (t.length) {
    h += '<div class="mg-sec">Individual visits'
       + (d.truncated ? ' - first ' + fmtNum(d.returned) + ' of ' + fmtNum(d.visits) : '')
       + '</div>';
    if (d.truncated) {
      h += '<p class="mg-muted">This list is a sample. The routes above count the whole day.</p>';
    }
    h += '<table class="mg-table"><thead><tr><th>Path taken</th><th>Pages</th>'
       + '<th>Seen as</th></tr></thead><tbody>';
    t.forEach(function (v) {
      var steps = (v.steps || []).map(function (st) {
        return '<code>' + sesc(st.p) + '</code>'
             + (st.gap != null ? ' <span class="mg-muted">(' + fmtGap(st.gap) + ')</span>' : '');
      }).join(' <span class="mg-muted">&rarr;</span> ');
      var cls = ((v.steps || [])[0] || {}).c || '';
      h += '<tr><td>' + steps + '</td><td>' + fmtNum(v.depth) + '</td><td>'
         + (cls ? '<span class="mg-tag mg-tag-auto">' + sesc(cls) + '</span>' : '')
         + '</td></tr>';
    });
    h += '</tbody></table>';
    h += '<p class="mg-muted">The time after a page is the gap before the next request, so it is '
       + 'a lower bound on how long that page was open - and there is none for the last page, '
       + 'because nothing followed it. Read it as &ldquo;at least this long before moving on&rdquo;, '
       + 'not as reading time.</p>';
  } else if (!j.length) {
    h += '<p class="mg-muted">No completed visits recorded for that day.</p>';
  }
  body.innerHTML = h;
}

// SM1219: the signed-in accounts that visited, from analyse_visitors (by_account).
// The card is shown to a holder of the analytics capability and stays hidden for
// anyone else, whose request is refused; a caller confined to some domains is
// answered for those domains only, by the same call.
function loadAccounts() {
  var card = document.getElementById('accounts-card');
  var body = document.getElementById('accounts-body');
  if (!card || !body) return;
  fetch(API + '?action=analyse_visitors&window=30&by_account=1')
    .then(function (r) { return window.mgJson(r); })
    .then(function (d) {
      if (!d || !d.ok || !d.by_account) return;
      var rows = d.by_account.accounts || [];
      card.hidden = false;
      if (!rows.length) {
        body.innerHTML = '<p class="mg-muted">No signed-in visits recorded in the last 30 days.</p>';
        return;
      }
      var h = '<table class="mg-table"><thead><tr><th>Account</th><th>Visits</th>'
            + '<th>Days</th><th>Last visit</th></tr></thead><tbody>';
      rows.forEach(function (r) {
        h += '<tr><td>' + sesc(r.account) + '</td><td>' + fmtNum(r.visits) + '</td><td>'
           + fmtNum(r.days) + '</td><td>' + sesc(r.last) + '</td></tr>';
      });
      body.innerHTML = h + '</tbody></table>';
    })
    .catch(function () { /* best-effort: the card stays hidden */ });
}

loadStats();    // asks for the accounts card itself, once the read of the log is whole
// The trails card honours what this viewer last chose and does not fetch until
// it is actually open. (The blocked-address card moved to Extension Config in
// SM703 - it is an access control, not a statistic.)
bindCard( 'card-trails',  'trails-card-body', trailsLoadCurrent );
</script>

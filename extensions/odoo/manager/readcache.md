---
title: Odoo read cache
auth: manager
search: false
---

<!-- SM1513 (ruling 373 items 6 and 8): THE ODOO EXTENSION'S READ CACHE PAGE. The extension's own purge and its stock
     map, served at /manager/odoo-readcache to a manager holding manage_odoo. The core Cache page does not list the
     purge: a generic hook for that is filed as a feature request (ruling 370). What the page asks of the API is gated
     by the API's own rows (odoo-readcache-purge, readcache-stock-map, odoo-readcache-stock-map-set), and again inside. -->
<div class="mg-toolbar">
  <a class="mg-btn mg-btn-sm" href="/manager/extension-config">Extensions - configure</a>
</div>

<div id="status" class="mg-status"></div>

<div class="mg-note mg-note-info">A bound read that names a class is kept for its time and served again. <strong>Purge</strong> moves a class's generation, so nothing made before is served: the next read fills it again. Nothing is sent to Odoo. The stock map is kept.</div>

<div class="mg-card-body">
  <h2>Purge</h2>
  <p>
    <button class="mg-btn mg-btn-sm" onclick="purgeCache('product')">Products</button>
    <button class="mg-btn mg-btn-sm" onclick="purgeCache('price')">Prices</button>
    <button class="mg-btn mg-btn-sm" onclick="purgeCache('stock')">Stock</button>
    <button class="mg-btn mg-btn-sm" onclick="purgeCache('orders')">Basket copies</button>
    <button class="mg-btn mg-btn-sm" onclick="purgeCache('all')">Everything</button>
  </p>
</div>

<div class="mg-card-body">
  <h2>Stock map</h2>
  <p class="mg-muted" id="stockmap-source">Loading&hellip;</p>
  <p>The status a visitor sees comes from the free quantity of the row and the most specific rule that names it: a variant, then a template, then a category, then the default. <code>not_available_max</code> is the quantity at or below which a row is not-available; <code>low_max</code> the quantity at or below which it is low; above it, available. The count itself is never stored or shown.</p>
  <textarea id="stockmap" class="mg-input" rows="16" style="width:100%;font-family:monospace" spellcheck="false" aria-label="The stock map"></textarea>
  <p>
    <button class="mg-btn mg-btn-sm" onclick="saveStockMap()">Save the map</button>
    <button class="mg-btn mg-btn-sm" onclick="loadStockMap()">Reload</button>
  </p>
</div>

<script>
var API = '/cgi-bin/lazysite-manager-api.pl';

function purgeCache(what) {
  var words = { product: 'every kept product answer', price: 'every kept price', stock: 'every kept stock status', orders: 'every kept basket copy', all: 'the whole read cache' };
  mgConfirm('Purge ' + words[what] + '? The next read fills it again.', { ok: 'Purge' }).then(function (ok) {
    if (!ok) return;
    fetch(API + '?action=odoo-readcache-purge', {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ what: what })
    })
      .then(function (r) { return window.mgJson(r); })
      .then(function (d) {
        if (d && d.ok) showStatus('Purged: ' + (d.purged || []).join(', ') + '.');
        else showStatus((d && d.error) || 'The cache was not purged', true);
      })
      .catch(function (e) { showStatus('Error: ' + e.message, true); });
  });
}

function loadStockMap() {
  fetch(API + '?action=odoo-readcache-stock-map').then(function (r) { return window.mgJson(r); }).then(function (d) {
    var src = document.getElementById('stockmap-source');
    if (!d || !d.ok) { src.textContent = (d && d.error) || 'Unavailable.'; return; }
    src.textContent = d.source === 'saved' ? 'This site’s saved map.' : 'No map is saved: this is the built-in default (not-available at or below ' + d.builtin.not_available_max + ', low at or below ' + d.builtin.low_max + ').';
    document.getElementById('stockmap').value = JSON.stringify(d.map, null, 2);
  }).catch(function (e) { document.getElementById('stockmap-source').textContent = 'Error: ' + e.message; });
}

function saveStockMap() {
  var text = document.getElementById('stockmap').value;
  var map;
  try { map = JSON.parse(text); } catch (e) { showStatus('The map is not JSON: ' + e.message, true); return; }
  fetch(API + '?action=odoo-readcache-stock-map-set', {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ map: map })
  })
    .then(function (r) { return window.mgJson(r); })
    .then(function (d) {
      if (d && d.ok) { showStatus('Saved. Statuses are worked out under the new map from now on.'); loadStockMap(); }
      else showStatus((d && d.error) || 'The map was not saved', true);
    })
    .catch(function (e) { showStatus('Error: ' + e.message, true); });
}

loadStockMap();
</script>

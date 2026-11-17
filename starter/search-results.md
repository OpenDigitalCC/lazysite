---
provenance: lazysite-starter
starter_role: infrastructure
title: Search Results
search: false
query_params:
  - q
tt_page_var:
  results: scan:/**/*.md filter=searchable:true match=q
---

<div id="search-container" data-query="[% query.q %]">
  <div id="search-status">[% IF results_refused %]Search not run: [% results_refused | html %].[% ELSIF !query.q.trim.length %]No search term provided.[% ELSIF !results.size %]No results for "[% query.q %]".[% ELSE %][% results.size %] result[% results.size == 1 ? '' : 's' %] for "[% query.q %]"[% END %]</div>
  <div id="search-results">
[% FOREACH r IN results %]
    <article class="search-result">
      <h2><a href="[% r.url | url_safe %]">[% IF r.title %][% r.title | html %][% ELSE %][% r.url | html %][% END %]</a></h2>
[% IF r.subtitle %]      <p class="search-subtitle">[% r.subtitle | html %]</p>[% END %]
[% IF r.snippet %]      <p class="search-excerpt">[% r.snippet | html %]</p>[% END %]
[% IF r.tags.size %]      <p class="search-tags">[% FOREACH t IN r.tags %]<span class="search-tag">[% t | html %]</span> [% END %]</p>[% END %]
[% IF r.date %]      <time class="search-date">[% r.date | html %]</time>[% END %]
    </article>
[% END %]
  </div>
</div>

<script>
// The results above are in the page already (a crawler and a visitor without
// JavaScript read them). This only marks the search words in them.
(function() {
  var box = document.getElementById('search-container');
  var query = ((box && box.dataset.query) || '').trim();
  if (!query || !window.RegExp) return;
  var terms = query.split(/\s+/).filter(Boolean).map(function(t) {
    return t.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  });
  var re = new RegExp('(' + terms.join('|') + ')', 'gi');
  var spots = box.querySelectorAll('.search-result h2 a, .search-excerpt');
  for (var i = 0; i < spots.length; i++) {
    var nodes = Array.prototype.slice.call(spots[i].childNodes);
    nodes.forEach(function(node) {
      if (node.nodeType !== 3) return;
      var parts = node.nodeValue.split(re);
      if (parts.length < 2) return;
      var frag = document.createDocumentFragment();
      parts.forEach(function(part, n) {
        if (n % 2) {
          var m = document.createElement('mark');
          m.textContent = part;
          frag.appendChild(m);
        } else if (part) {
          frag.appendChild(document.createTextNode(part));
        }
      });
      node.parentNode.replaceChild(frag, node);
    });
  }
})();
</script>

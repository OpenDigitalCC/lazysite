---
title: Site settings
auth: manager
search: false
---

[% IF manager_caps.manage_config %]
<section class="mg-config-section">
<div class="mg-note mg-note-warn" id="proxy-warning" hidden></div>
<div id="site-settings">Loading...</div>
<div id="site-status" class="mg-status"></div>
</section>
[% ELSE %]
<!-- SM775: A PAGE WHOSE READER CANNOT READ IT SAYS SO.
     This page's only content comes from config-read, which needs
     manage_config. Without it the reader was refused and the body was emptied,
     so the account saw a heading and nothing - which reads as a broken page,
     not as a refusal. The sentence names the capability, the way the
     start-page refusal does, and it is rendered by the SERVER: the page no
     longer asks for something it already knows it will be refused. -->
<section class="mg-config-section">
<!-- SM807: THE REMEDY DEPENDS ON WHO IS READING IT.
     "A user manager can grant it" is right for an account that holds no
     manage_users - it means find somebody else. Said to an account that IS a
     user manager it sends the one person who can fix this to look for the
     person who can fix this. The field put it exactly that way. -->
<div class="mg-note mg-note-info">
  Site settings are read by an account holding <strong>Configuration</strong>.
  This account does not hold it, so there is nothing here to show.
  [% IF manager_caps.manage_users %]You can grant it on the
  <a href="/manager/groups">Groups page</a>.[% ELSE %]A user manager can grant
  it on the Groups page.[% END %]
</div>
</section>
[% END %]


[% IF manager_caps.manage_config %]
<script>
// SM1192 (test plan 0.15.10, F-1): the server decides whether every visitor reaches
// this site as the front proxy (proxy_warning); this only shows its sentence, as
// text, where address rules are edited.
function showProxyWarning(msg) {
  var el = document.getElementById('proxy-warning');
  if (!el) return;
  el.textContent = msg || '';
  el.hidden = !msg;
}

var API = '/cgi-bin/lazysite-manager-api.pl';

// SM042: SITE_SCHEMA is the SOLE source of truth for the site-settings form.
// (It no longer mirrors the processor's config_schema - that pseudo-extension path
// is retired. Every settable key here MUST also be in the control API's
// config-set allow-list and config-read subset; the guarantee test
// t/lint/18-config-key-parity.t fails the build if they drift.)
var SITE_SCHEMA = [
  { key: 'site_name', placeholder: 'My Site',      label: 'Site name',             type: 'text',   required: true,
    default: 'My Site', group: 'Identity' },
  { key: 'site_url', placeholder: 'Detected from the request',       label: 'Site URL',              type: 'text',
    default: '${REQUEST_SCHEME}://${SERVER_NAME}', set_current: true,
    note: 'The default is worked out per request, so a notice sent by the scheduler or the command line has no address to use and its links fall back to bare paths. "Use this address" fills in the address this page is open at.' },
  // Layout, theme and the layouts repo are managed in ONE place - the Appearance
  // page (Installed layouts & themes), where activation also clears the page cache
  // and mirrors theme assets - so they are NOT duplicated here in settings.
  { key: 'nav_file', placeholder: 'lazysite/nav.conf',       label: 'Navigation file',       type: 'text',
    default: 'lazysite/nav.conf', group: 'Content' },
  // SM753: one setting, one reader. Backups of every kind - manual, pre-restore,
  // theme and layout snapshots - keep this many, newest first; 0 keeps all.
  { key: 'backup_retention', placeholder: '3', label: 'Backups to keep (per kind)', type: 'text',
    default: '3', group: 'Content',
    note: 'How many backups of each kind to keep - manual, pre-restore, theme and layout snapshots. The newest is never removed. 0 keeps every one.' },
  // SM929: who the engine believes the visitor is. Behind a reverse proxy every
  // address the engine records - a form submission's, the audit trail's, the login
  // and form rate-limit buckets, the bad-URL auto-blocker's - was the PROXY's, one
  // constant for every visitor the site will ever have. Naming the proxy here lets
  // the engine read the forwarded header it sets, and ONLY then.
  { key: 'trusted_proxies', placeholder: 'private ranges (10/8, 172.16/12, 192.168/16)',
    label: 'Trusted proxy addresses', type: 'text', default: '',
    group: 'Front end (reverse proxy)',
    note: 'Addresses or ranges (comma separated, CIDR allowed) of the reverse proxy in front of this site. Only a request arriving FROM one of these is allowed to say who the visitor is via X-Forwarded-For; from anywhere else the connecting address is used and the header is ignored, so a visitor cannot choose what the site records about them. Empty means the private ranges 10.0.0.0/8, 172.16.0.0/12 and 192.168.0.0/16. If your front end runs on this machine, add its address - 127.0.0.1 is NOT trusted unless you name it. Enter none to ignore forwarded headers entirely.' },
  { key: 'search_default', label: 'Pages searchable by default', type: 'toggle',
    on: 'true', off: 'false', default: 'true' },
  { key: 'asset_max_age', placeholder: '0 - re-check every time', label: 'Asset cache lifetime (seconds)', type: 'text',
    default: '', group: 'Content',
    note: 'How long a visitor\'s browser may keep stylesheets, images and fonts before re-checking. Empty or 0 (the default) means re-check on every use: theme changes and newly protected files take effect immediately, at the cost of more requests. A value like 300 lets browsers reuse assets for that many seconds - fewer requests, and a change (including protecting a file) can take up to that long to reach visitors who already fetched it.' },
  // SM095/SM138: Manager-UI access is the `ui` channel capability, granted through
  // a group on the Groups page. The legacy manager_groups conf key is retired
  // (SM138): an automatic migration grants its groups explicitly and removes the line.
  { key: 'manager',        label: 'Enable the manager UI', type: 'toggle',
    on: 'enabled', off: 'disabled', default: 'disabled', group: 'Manager user interface',
    note: 'The manager UI is the web interface you are using right now. Switch it OFF to run lazysite as a HEADLESS CMS: the /manager interface is disabled (including for you), but the site keeps serving pages and stays fully configurable over the control API, WebDAV, MCP and direct file access. To turn it back on, set "manager: enabled" in lazysite.conf.' },
  { key: 'manager_path', placeholder: '/manager',   label: 'Manager URL path',      type: 'text',
    default: '/manager',
    show_when: { key: 'manager', value: ['enabled'] } },
  // SM1140 (SM1134, ruled): who may reach the manager and its API by address, apart from
  // any group. Names of address profiles (Access, Address profiles), picked from a list
  // (SM1677: type address_profiles, drawn by mgProfileSelect); the server still checks each
  // name is a profile that exists before it writes. Which key names a profile allows or
  // denies it (SM1343).
  { key: 'manager_addresses', placeholder: 'any address', label: 'Manager only from (address profiles)', type: 'address_profiles',
    default: '', group: 'Manager user interface',
    show_when: { key: 'manager', value: ['enabled'] },
    note: 'Pick the address profiles to allow (see Access, Address profiles). When set, the manager and its API answer only to requests from those addresses, whatever groups the visitor holds; the sign-in pages are unaffected. Empty means any address. Needs trusted_proxies to cover your front end, or every visitor looks like the proxy.' },
  { key: 'manager_addresses_deny', placeholder: 'no address refused', label: 'Manager never from (address profiles)', type: 'address_profiles',
    default: '', group: 'Manager user interface',
    show_when: { key: 'manager', value: ['enabled'] },
    note: 'Pick the address profiles to deny. A request from one of these addresses is refused the manager and its API even if a profile allowed above holds it.' },
  // SM1159 (L2): where a sign-in may be made from, beside the manager's own limit. Names of
  // address profiles, as above; the server checks each name and refuses a value that would
  // shut the person setting it out of signing in.
  { key: 'signin_addresses', placeholder: 'any address', label: 'Sign-in only from (address profiles)', type: 'address_profiles',
    default: '', group: 'Manager user interface',
    note: 'Pick the address profiles to allow (see Access, Address profiles). When set, a sign-in attempt (this site\'s own and the Odoo sign-in through a page, including its code step) from any other address is refused before the password is looked at and before the sign-in rate limit counts it. A session already open is unaffected. Empty means any address. Needs trusted_proxies to cover your front end, or every visitor looks like the proxy.' },
  { key: 'signin_addresses_deny', placeholder: 'no address refused', label: 'Sign-in never from (address profiles)', type: 'address_profiles',
    default: '', group: 'Manager user interface',
    note: 'Pick the address profiles to deny. A sign-in attempt from one of these addresses is refused even if a profile allowed above holds it.' },
  // SM1191 (test plan 0.15.10 F-5): the settings SM1155 reads, so a site becomes an app
  // without shell access. The server refuses what the engine would turn the app off for
  // (config-set, _app_setting_fault) and names the key; setting a name turns the app on.
  { key: 'app_name', placeholder: 'not an app', label: 'App name', type: 'text', default: '',
    group: 'Install as an app',
    note: 'Setting a name makes this site (or the section named below) installable as an app: the engine then serves its manifest and service worker. Empty means the site is not an app. The name appears under the icon on the device.' },
  { key: 'app_short_name', placeholder: 'the app name', label: 'Short name', type: 'text', default: '',
    group: 'Install as an app',
    note: 'The label under the icon where space is short. Empty uses the app name.' },
  { key: 'app_scope', placeholder: '/ - the whole site', label: 'Scope', type: 'text', default: '',
    group: 'Install as an app',
    note: 'The part of the site the app covers: a directory path that starts and ends with a slash, such as /portal/. Empty means the whole site. A scope that is not written this way is refused rather than repaired, because an app installed over the wrong section is worse than none. It must also hold the start page.' },
  { key: 'app_start_url', placeholder: 'the scope', label: 'Start page', type: 'text', default: '',
    group: 'Install as an app',
    note: 'The page the app opens on. It must be a path inside the scope, such as /portal/home. Empty means the scope itself.' },
  { key: 'app_theme_colour', placeholder: 'no colour', label: 'Theme colour', type: 'text', default: '',
    group: 'Install as an app',
    note: 'The colour of the app\'s title bar, as #rgb or #rrggbb (for example #0a5c36). Anything else is refused.' },
  { key: 'app_background_colour', placeholder: 'no colour', label: 'Background colour', type: 'text', default: '',
    group: 'Install as an app',
    note: 'The colour shown while the app starts, as #rgb or #rrggbb.' },
  { key: 'app_icon_192', placeholder: 'no icon', label: 'Icon, 192 pixels', type: 'text', default: '',
    group: 'Install as an app',
    note: 'The path of an image this site serves, such as /icons/app-192.png (png, webp, svg or jpg). The file must already be there: a browser drops the install prompt for an icon that cannot be fetched, so a path to a missing file is refused. Upload it on Files first. Browsers want 192 and 512 pixel icons to offer the install.' },
  { key: 'app_icon_512', placeholder: 'no icon', label: 'Icon, 512 pixels', type: 'text', default: '',
    group: 'Install as an app',
    note: 'As above, for the 512 pixel icon.' },
  { key: 'app_icon_maskable', placeholder: 'no icon', label: 'Icon, maskable (optional)', type: 'text', default: '',
    group: 'Install as an app',
    note: 'An optional 512 pixel icon drawn to the edge, which the device may crop to its own shape. The file must exist.' },
  { key: 'app_icon_64', placeholder: 'no icon', label: 'Icon, 64 pixels (optional)', type: 'text', default: '',
    group: 'Install as an app',
    note: 'An optional small icon. The file must exist.' },
  { key: 'app_shell', placeholder: 'only what the start page links', label: 'Extra files kept for offline (optional)', type: 'text', default: '',
    group: 'Install as an app',
    note: 'Site paths, comma separated, that the app keeps beside the start page\'s own stylesheets and scripts so it opens without a network, such as /assets/extra.css. Each must start with a slash.' },
  { key: 'app_offline_pages', placeholder: 'no page is kept for offline', label: 'Pages kept for offline (optional)', type: 'text', default: '',
    group: 'Install as an app',
    note: 'Site paths of pages, comma separated, that the app keeps so it opens with no connection, such as /portal/, /portal/new. Each must be a page inside the scope that is the same for every visitor: a page that needs sign-in, is limited to a group, an address or a payment, shows who the viewer is, or is under an access rule is refused when you save, naming the page. A page with an Odoo binding is fine when the person\'s own data comes from the Odoo endpoint as the page runs. The copy kept is the page as a signed-out visitor sees it.' },
  { key: 'app_update', placeholder: 'now', label: 'When a new version takes over', type: 'text', default: '',
    group: 'Install as an app',
    note: 'now (the default): an installed app switches to a new version at once. wait: it switches only when the page asks, so a form being filled in is not swapped under the person. Write now or wait. With wait the page needs a few lines of script to offer a Reload (see the app documentation).' },
  // SM1118 (ruled 2026-10-20, #338): the maintenance switch. The instance switch covers
  // every domain; one domain is put in maintenance from its own sheet on the Domains page.
  // SM1297 (O-1): off clears the key (unset, the same as off), so a site switched on and
  // off reads as one that never was.
  { key: 'maintenance', label: 'Site in maintenance', type: 'toggle',
    on: 'on', off: '', default: '', group: 'Maintenance',
    note: 'On: every page request goes to the maintenance page (a 302; the page itself answers 503 with Retry-After), a posted form is refused and not stored, and MCP, the control API, WebDAV and the data endpoint answer 503, except to accounts that hold Access during maintenance (the operator group holds it by default). The sign-in pages and the maintenance page stay open so an operator can sign in. This switch covers every domain; one domain is put in maintenance on the Domains page. You need the capability yourself to switch it on. A request for a file the web server serves by name (an image, a stylesheet) is not a page request and is not affected.' },
  { key: 'maintenance_page', placeholder: '/maintenance', label: 'Maintenance page (optional)', type: 'text', default: '',
    group: 'Maintenance',
    note: 'A path on this site (the default, /maintenance, is a page the site ships and you can restyle by writing your own maintenance.md) or an https:// address elsewhere. Blank uses /maintenance.' },
  { key: 'maintenance_until', placeholder: '2026-11-01 18:30', label: 'Expected back, UTC (optional)', type: 'text', default: '',
    group: 'Maintenance',
    note: 'A UTC time, YYYY-MM-DD HH:MM. Sent to browsers and crawlers as Retry-After and shown to visitors. Blank sends an hour.' },
  // SM1325 (rulings 50, 96): the read audit. Needs Site config AND the audit trail
  // switch permission, as the trail's own switch does; off clears the key.
  { key: 'audit_reads', label: 'Record AI reads', type: 'toggle',
    on: 'on', off: '', default: '', group: 'Audit',
    note: 'On: each successful read of a page or a file by an AI connection (MCP, or a control-API token) is recorded with the account, the path and the time, in a file of its own beside the audit trail (Audit, Show: AI reads). A signed-in person\'s reads and WebDAV are not recorded. Switching it needs the audit trail switch permission as well as Site config.' },
  // SM1294 (ruling 29): the site's optional ceiling on the browser features a page may ask for.
  { key: 'permissions_policy_allow', placeholder: 'any a page asks for', label: 'Browser features pages may ask for', type: 'text',
    default: '', group: 'Browser features',
    note: 'Every browser feature such as the camera, microphone or location is denied to every page unless the page says, for example, camera: self in its front matter (https only). Blank lets a page ask for any of them. A list, comma separated, lets pages ask only for those: accelerometer, camera, display-capture, geolocation, gyroscope, magnetometer, microphone, midi, usb, xr-spatial-tracking. A page asking for another keeps it denied, and the page check warns. none lets no page ask. Payment and browsing-topics stay denied on every site and cannot be listed. This covers every domain of the site.' },
  // SM623: the service toggles are grouped BY WHAT A CLIENT NEEDS, not by the
  // order they were added. They were interleaved - WebDAV, MCP, OAuth, control
  // API, token exchange - so an operator setting up one kind of connection had
  // to know which of five unrelated-looking switches applied to it, and the two
  // that a web connector needs sat either side of one it does not.
  //
  // The grouping is the SAME split the connector panel checks (SM622): a web
  // connector runs on mcp + oauth; an agent redeems a pairing key through the
  // token exchange and then drives whichever surfaces it holds. Each group
  // carries a preset that flips exactly its own switches - which is the point,
  // because the mistake this prevents is turning on four of the five and
  // wondering why sign-in never appears.
  { key: 'mcp_enabled', label: 'MCP connector', type: 'toggle',
    on: 'enabled', off: 'disabled', default: 'disabled',
    group: 'Services: web AI connector (Claude.ai, ChatGPT)', group_preset: 'web',
    note: 'The Model Context Protocol server exposing site tools to AI agents (Claude, ChatGPT). Off by default; when off the endpoint returns 404 and lists no tools. Enable to let an agent connect.' },
  { key: 'oauth_enabled', label: 'OAuth authorization server', type: 'toggle',
    on: 'enabled', off: 'disabled', default: 'disabled',
    group: 'Services: web AI connector (Claude.ai, ChatGPT)',
    note: 'The OAuth2 server a WEB connector signs in through (dynamic client registration, authorize, token) - this is what asks for the one-time connect code. Off by default; when off every OAuth endpoint returns 404, the sign-in prompt never appears, and the connect code is never asked for. Needed for Claude.ai and ChatGPT; NOT needed for Claude Code, Claude Desktop or scripts, which present a token directly.' },
  { key: 'control_api_enabled', label: 'Control API (token access)', type: 'toggle',
    on: 'enabled', off: 'disabled', default: 'disabled',
    group: 'Services: agent and CLI access (Claude Code, Desktop, scripts)', group_preset: 'agent',
    note: 'The token-authenticated control API for partner tools and scripts (lzs_ tokens). Off by default; when off token requests are refused - the manager UI you are using now is unaffected. Enable to let API / agent tokens drive the site.' },
  { key: 'webdav_enabled', label: 'WebDAV publishing', type: 'toggle',
    on: 'enabled', off: 'disabled', default: 'disabled',
    group: 'Services: agent and CLI access (Claude Code, Desktop, scripts)',
    note: 'The /dav publishing endpoint (files, themes, layouts) for partner tools and agents. Off by default; when off, /dav returns 404 to every request.' },
  { key: 'token_exchange_enabled', label: 'Pairing key exchange and token rotation', type: 'toggle',
    on: 'enabled', off: 'disabled', default: 'disabled',
    group: 'Services: agent and CLI access (Claude Code, Desktop, scripts)',
    note: 'How an agent turns the one-time PAIRING KEY from "Generate agent brief" into a working token, and how it rotates one later. Off by default; when off the key cannot be redeemed, so a brief you issue cannot be used. Enable while provisioning agents; it can go off again afterwards, though rotation stops with it.' },
  // SM1686 (ruled 29 December 2026): the public switch and its four hourly limits, set here
  // as the door switches above are. The switch opens the MCP door to a caller with no account;
  // an empty limit leaves the engine's default (the placeholder).
  { key: 'mcp_public', label: 'Public tools (callers with no account)', type: 'toggle',
    on: 'true', off: 'false', default: 'false',
    group: 'Services: public tools for callers with no account',
    note: 'On: callers with no account may list and call the tools extensions declare public, counted by the hour for each address and for the site, while the MCP connector is on.' },
  { key: 'mcp_public_write_per_address_hour', placeholder: '10', label: 'Writes an hour, for each address', type: 'text', default: '',
    group: 'Services: public tools for callers with no account',
    note: 'A whole number from 1 to 100000; blank uses 10. Calls that change something, counted for each address (an IPv6 address by its /64).' },
  { key: 'mcp_public_write_per_hour', placeholder: '200', label: 'Writes an hour, for the site', type: 'text', default: '',
    group: 'Services: public tools for callers with no account',
    note: 'A whole number from 1 to 100000; blank uses 200. Calls that change something, counted for the whole site.' },
  { key: 'mcp_public_read_per_address_hour', placeholder: '120', label: 'Reads an hour, for each address', type: 'text', default: '',
    group: 'Services: public tools for callers with no account',
    note: 'A whole number from 1 to 100000; blank uses 120. Calls that only read, counted for each address.' },
  { key: 'mcp_public_read_per_hour', placeholder: '2000', label: 'Reads an hour, for the site', type: 'text', default: '',
    group: 'Services: public tools for callers with no account',
    note: 'A whole number from 1 to 100000; blank uses 2000. Calls that only read, counted for the whole site.' },
  // SM698: which stylesheet the manager itself wears. A NAME from a closed set,
  // resolved by the processor - the value reaches a <link href> on every manager
  // page, so a free-form string here would be a stylesheet-injection surface.
  // An unknown name falls back to `classic`, the sheet every instance had before
  // this setting existed.
  { key: 'manager_style', label: 'Manager style', type: 'select',
    options: ['classic', 'accessible', 'modern'], default: 'classic',
    group: 'Manager theme',
    preview: true,
    note: 'How the manager itself looks. This changes nothing about the site you publish - only the admin pages you are reading now. Preview a style before committing to it: the preview shows every component in that style, so a style that leaves something unstyled is visible before you choose it.' },
  { key: 'update_channel', label: 'Update channel', type: 'select',
    options: ['all', 'beta', 'stable', 'certified'], default: 'all', group: 'Updates',
    note: 'The minimum release maturity this site accepts, on the edge < beta < stable < certified ladder. "all" installs every release (early testing); "beta" takes beta and above (tested, bedding in); "stable" takes stable and certified builds - supported software; "certified" takes only builds whose compliance records were walked before the cut. Out-of-channel upgrades are skipped and logged in the audit trail. Use "stable" for customer sites.' },
];

// SM044: populated by parallel fetch of layouts-available at load time.
// Null means "not yet loaded"; [] means "loaded, but none installed".
var availableLayouts = null;

// SM277 (deferred half of SM180): the RECIPROCAL of the dormant-capability
// indicator. The Groups and Users grids answer "this grant does nothing because
// the service is off" - the grant's side. An operator standing at the switch
// needs the other direction: how many accounts lose this channel if I turn it
// off. Populated by loadCapabilityHolders(); {} until it arrives, and left {} if
// the call is refused (see below), so the page renders identically either way.
var capHolders = {};
var channelForKey = {};

// N141-01: whether each channel's service is ON, keyed by channel, straight
// from `channel-services` - which already returns it as `services` and which
// this page already fetches. It was being discarded, and the holder line below
// was written as if the answer were unavailable.
var serviceOn = {};

// The counts come from action=users/capability-holders, which sits behind
// manage_users - an operator with manage_config but not manage_users may edit
// these switches and cannot enumerate accounts. That refusal is CORRECT and the
// page must not treat it as an error: no counts is a quieter, truthful state
// than a count of zero, which would read as "nothing depends on this".
function loadCapabilityHolders() {
  fetch(API + '?action=channel-services').then(function(r) { return window.mgJson(r); })
    .then(function(d) {
      channelForKey = (d && d.ok && d.channel_for_key) || {};
      serviceOn     = (d && d.ok && d.services)        || {};
      // The users sub-dispatcher takes its action in the POST body. CSRF is
      // added by the manager's fetch wrapper, as everywhere else on this page.
      return fetch(API + '?action=users', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ action: 'capability-holders' })
      }).then(function(r) { return window.mgJson(r); });
    })
    .then(function(d) {
      if (d && d.ok && d.holders) { capHolders = d.holders; refreshServiceCounts(); }
    })
    .catch(function() { /* no counts; the switches still work */ });
}

// Rendered after the form exists, and re-rendered when the counts land, so the
// form is never blocked on a call that may be refused.
function refreshServiceCounts() {
  Object.keys(channelForKey).forEach(function(key) {
    var el = document.getElementById('cfg-holders-' + key);
    if (!el) return;
    var h = capHolders[channelForKey[key]];
    if (!h) { el.textContent = ''; return; }
    var g = h.groups, u = h.users;
    if (!g && !u) {
      el.innerHTML = '<span class="mg-muted">Held by no group &mdash; switching this '
        + 'off affects nobody today.</span>';
      return;
    }
    // Groups are named (the operator can act on them); accounts are a count
    // only - the Users page answers "which account" per account, and listing
    // them here would put a roster on the settings screen for no gain.
    // N141-01: THE TENSE FOLLOWS THE SWITCH.
    //
    // This sentence was a constant. It read "Switching this off makes those
    // grants inert" whether the service was on or off - so an operator arriving
    // at an ALREADY-DISABLED service was told what would happen if they did the
    // thing that had already been done. Measured on 0.13.16 with MCP disabled:
    // seven accounts were inert at the moment the page described them as the
    // consequence of a future decision.
    //
    // The counts stay correct either way - the grants exist, the service is what
    // changed - so this was never an arithmetic fault. It was false at exactly
    // the moment it most needed to be true: the reader of an off service is
    // asking "who is locked out RIGHT NOW", usually because something stopped
    // working, and the page held the answer and phrased it as a hypothetical.
    //
    // The Users page already gets this right one screen away - a holder's grid
    // marks the column "granted, but the service is OFF site-wide" - so the
    // product knew and only one of two screens said so.
    //
    // THREE STATES, because `services` may not have arrived or may not name this
    // channel. Unknown keeps the original wording, which is true as a general
    // statement about switching a service off; only a service KNOWN to be off
    // gets the present tense. Found walking tier-B B8.
    var on  = serviceOn[channelForKey[key]];
    var say = ( on === 0 || on === false )
      ? ' &mdash; those grants are inert while this is off.'
      : '. Switching this off makes those grants inert.';

    el.innerHTML = '<span class="mg-holder-count" title="'
      + esc(g ? 'Granted by: ' + (h.group_names || []).map(mgGroupLabel).join(', ') : '')
      + '">Held by <b>' + g + '</b> group' + (g === 1 ? '' : 's')
      + ' / <b>' + u + '</b> account' + (u === 1 ? '' : 's')
      + say + '</span>';
  });
}

function esc(s) { return (s==null?'':String(s)).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;').replace(/'/g,'&#39;'); }

// --- Site settings ---

// Snapshot of the last-loaded values, so save only writes what CHANGED.
var loadedValues = {};

function loadSiteSettings() {
  // SM042: site settings are read via the control API's config-read (a safe,
  // per-key subset) - NOT the lazysite pseudo-extension. SM044: fetch settings and
  // the layouts-available list in parallel so the layout dropdown renders with
  // real options on first paint; the theme dropdown follows once the layout is known.
  var readPromise = fetch(API + '?action=config-read')
    .then(function(r) { return window.mgJson(r); });

  var layoutsPromise = fetch(API + '?action=layouts-available')
    .then(function(r) { return window.mgJson(r); });

  // SM1677: the address profiles the four address keys are picked from. A failure
  // leaves the names unread, and a value already held stays as it is.
  var profilesPromise = mgLoadProfiles();

  Promise.all([readPromise, layoutsPromise, profilesPromise])
    .then(function(results) {
      var data = results[0];
      var layoutsResp = results[1];
      var container = document.getElementById('site-settings');
      if (!data.ok) {
        mgShowWarning(data.error || 'Failed to load site settings', true);
        container.textContent = '';
        return;
      }
      mgClearWarning();
      showProxyWarning(data.proxy_warning);    // SM1192

      availableLayouts = (layoutsResp && layoutsResp.ok && layoutsResp.layouts)
        ? layoutsResp.layouts
        : [];

      var values = data.config || {};
      loadedValues = values;
      publicOffer = data.public_offer || null;
      container.innerHTML = renderSiteForm(values);
      refreshPublicHalf();
      applyShowWhen(container);
      refreshServiceCounts();      // fills in if the counts already arrived
      loadCapabilityHolders();
      // Now that layout is known, populate theme dropdown for it.
      refreshThemeDropdown(values.layout || '', values.theme || '');
    })
    .catch(function(e) {
      mgShowWarning('Error: ' + e.message, true);
      document.getElementById('site-settings').textContent = '';
    });
}

// SM044: refresh the theme <select> based on the current layout.
// Called on initial load and on layout-field change. If the currently
// configured theme value isn't compatible with the new layout, it's
// cleared — better than silently pretending an incompatible theme
// is active.
function refreshThemeDropdown(layoutValue, preferredTheme) {
  var sel = document.querySelector('#site-form [name="theme"]');
  if (!sel) return;

  if (!layoutValue) {
    sel.innerHTML =
      '<option value="" disabled selected>'
      + '(set a layout first)</option>';
    sel.value = '';
    return;
  }

  fetch(API + '?action=themes-for-layout&layout='
        + encodeURIComponent(layoutValue))
    .then(function(r) { return window.mgJson(r); })
    .then(function(data) {
      var themes = (data && data.ok && data.themes) ? data.themes : [];
      if (!themes.length) {
        sel.innerHTML =
          '<option value="" disabled selected>'
          + '(no themes compatible with '
          + esc(layoutValue) + ')</option>';
        sel.value = '';
        return;
      }
      var html = '<option value="">(none)</option>';
      var found = false;
      for (var i = 0; i < themes.length; i++) {
        var t = themes[i];
        var selectedAttr = '';
        if (preferredTheme && t === preferredTheme) {
          selectedAttr = ' selected';
          found = true;
        }
        html += '<option value="' + esc(t) + '"' + selectedAttr + '>'
             + esc(t) + '</option>';
      }
      sel.innerHTML = html;
      if (!found) sel.value = '';
    })
    .catch(function() {
      sel.innerHTML =
        '<option value="" disabled selected>(failed to load)</option>';
    });
}

// SM044: wired into the layout dropdown's onchange in renderSiteForm.
// Uses the CURRENT theme field value as preferredTheme so operators
// get the same theme back if it's still compatible.
function onLayoutChange(select) {
  var themeSel = document.querySelector('#site-form [name="theme"]');
  var preferred = themeSel ? themeSel.value : '';
  refreshThemeDropdown(select.value, preferred);
  applyShowWhen(select.form);
}

// SM623: one button per service group, flipping exactly that group's switches.
// The sets are written out rather than derived from the schema, because the
// schema says which GROUP a toggle is in and this says what a WORKING setup
// looks like - and those are allowed to differ. t/unit/manager/124 pins them to
// each other so a toggle cannot join a group and be silently left out.
//
// Sets and marks dirty; does NOT save. The operator sees what changed and
// presses Save, so a preset can never alter a live site by itself - and turning
// a service on is exactly the kind of change that should be looked at once.
var SERVICE_PRESETS = {
  web: {
    label: 'Turn these on',
    sets: { mcp_enabled: 'enabled', oauth_enabled: 'enabled' }
  },
  agent: {
    label: 'Turn these on',
    sets: { control_api_enabled: 'enabled', webdav_enabled: 'enabled',
            token_exchange_enabled: 'enabled' }
  }
};

// SM1101: "Use this address" - fill a field with the address this page is
// open at. The release manager, 2026-10-16: "offer a 'set this' option, which
// sets it to the current ${REQUEST_SCHEME}://${SERVER_NAME}". The browser's
// own origin is that address as the visitor reached it, through any proxy, and
// carries a port only when it is not the default. Filled, not saved: the form
// is marked dirty and Save writes it, as a preset does.
function setCurrentAddress(key) {
  var form = document.getElementById('site-form');
  var el = form && form.elements[key];
  if (!el) return;
  el.value = location.protocol + '//' + location.host;
  markSiteDirty();
}

function applyPreset(name) {
  var p = SERVICE_PRESETS[name];
  if (!p) return;
  var changed = [], already = [];
  Object.keys(p.sets).forEach(function(k) {
    var h = document.getElementById('cfg-' + k);
    if (!h) return;                       // not on this page - say nothing
    if (h.value === p.sets[k]) { already.push(k); return; }
    h.value = p.sets[k];
    var row = h.closest ? h.closest('.mg-field') : null;
    var cb = row ? row.querySelector('input.mg-toggle') : null;
    if (cb) cb.checked = (p.sets[k] === 'enabled');
    changed.push(k);
  });
  var form = document.getElementById('site-form');
  if (form) applyShowWhen(form);
  if (!changed.length) {
    showStatus('Already on - nothing to change.');
    return;
  }
  markSiteDirty();
  // Name the count rather than the keys: the switches are on screen and now
  // visibly moved, so repeating their names adds nothing. What the operator
  // cannot see is that this is UNSAVED.
  showStatus(changed.length + ' switch' + (changed.length === 1 ? '' : 'es') +
    ' turned on - press Save to apply.');
}

// SM698: show a manager style before committing to it.
//
// AN IFRAME, NOT AN INJECTED STYLESHEET. Loading a candidate sheet into this
// page would restyle the manager the operator is standing in - including the
// modal doing the previewing, and the Save button they have not pressed yet.
// The iframe keeps the candidate inside the preview, where it belongs.
//
// The guide is the preview because it already shows every component in every
// state. A swatch row or a screenshot would let a style look finished while
// leaving something unstyled, which is the defect the guide exists to expose.
function previewStyle(name) {
  if (!name) return;
  var wrap = document.createElement('div');
  wrap.className = 'mg-modal';
  wrap.innerHTML =
      '<div class="mg-modal-overlay"></div>'
    + '<div class="mg-modal-in" style="width:min(64rem,94vw);height:82vh;display:flex;flex-direction:column;">'
    +   '<button type="button" class="mg-modal-close" aria-label="Close">&times;</button>'
    +   '<div class="mg-modal-msg"><strong>' + esc(name) + '</strong> &mdash; every manager component in this style. '
    +     'Nothing is saved by looking.</div>'
    +   '<iframe src="/manager/style-guide?style=' + encodeURIComponent(name) + '" '
    +     'title="Manager style preview" '
    +     'style="flex:1;width:100%;border:1px solid var(--mg-border);border-radius:4px;background:var(--mg-surface)"></iframe>'
    +   '<div class="mg-modal-actions"><button type="button" class="mg-btn">Close</button></div>'
    + '</div>';
  function shut() { if (wrap.parentNode) wrap.parentNode.removeChild(wrap); }
  wrap.querySelector('.mg-modal-overlay').onclick = shut;
  wrap.querySelector('.mg-modal-actions .mg-btn').onclick = shut;
  wrap.querySelector('.mg-modal-close').onclick = shut;
  document.body.appendChild(wrap);
}

function renderSiteForm(values) {
  var html = '<form id="site-form" onsubmit="saveSiteSettings(event)" oninput="markSiteDirty()" onchange="markSiteDirty()">';
  // Emit a group heading only when the group CHANGES, so consecutive fields in
  // one group (e.g. the Services toggles) sit under a single heading.
  var lastGroup = null;
  SITE_SCHEMA.forEach(function(f) {
    if (f.group && f.group !== lastGroup) {
      // EACH GROUP IS A CARD - the component eleven other manager pages
      // already use. This page rendered a heading and then a flat run of
      // fields, so a long settings page had no structure to scan: label,
      // input, help text, repeat, for the length of the schema. Reported as
      // "options now above each other, tis lost its structure so hard to
      // use, needs cards". Nothing new was invented for it.
      if (lastGroup !== null) html += '</div></div></div>';
      // SM-DS2: the drawn dense form. .mg-form-dense re-flows the SAME
      // .mg-field markup into a label rail, so fifteen fields scan down the
      // left edge instead of scrolling a flat column - and below 720px it
      // stacks back to label-above, the idiom this page already had.
      html += '<div class="mg-card">'
           +  '<div class="mg-card-header"><span class="mg-card-title">'
           +  esc(f.group) + '</span></div>'
           +  '<div class="mg-card-body"><div class="mg-form-dense">';
      // The preset rides on the FIRST field of its group, so the button lands
      // under the heading it belongs to.
      if (f.group_preset && SERVICE_PRESETS[f.group_preset]) {
        html += '<div class="mg-config-preset">'
             +  '<button type="button" class="mg-btn mg-btn-sm" onclick="applyPreset(\''
             +  esc(f.group_preset) + '\')">'
             +  esc(SERVICE_PRESETS[f.group_preset].label) + '</button>'
             +  '<span class="mg-muted">Sets every switch in this group. Nothing is saved until you press Save.</span>'
             +  '</div>';
      }
    }
    if (f.group) lastGroup = f.group;
    var v = values[f.key] !== undefined ? values[f.key] : (f.default || '');
    var sw = f.show_when;
    var da = sw ? ' data-show-key="'+sw.key+'" data-show-val="'+sw.value.join(',')+'"' : '';
    html += '<div class="mg-field mg-config-field"'+da+'>';
    html += '<label>' + esc(f.label) + '</label>';
    if (f.type === 'toggle') {
      // SM114: a boolean rendered as a switch. A hidden input carries the on/off
      // string so the existing form serialisation (el.value) round-trips it.
      // SM1297: a toggle may name '' as its off value - off then clears the key back
      // to unset, which `f.off || ...` read as no off value given.
      var onVal = f.on || 'enabled', offVal = (f.off !== undefined ? f.off : 'disabled');
      var isOn = (String(v) === onVal);
      html += '<input type="hidden" name="'+f.key+'" id="cfg-'+esc(f.key)+'" value="'+esc(isOn?onVal:offVal)+'">';
      html += '<label class="mg-chk"><input type="checkbox" class="mg-toggle"'+(isOn?' checked':'')
           +  ' onchange="var h=document.getElementById(\'cfg-'+esc(f.key)+'\'); h.value=this.checked?\''+onVal+'\':\''+offVal+'\'; applyShowWhen(this.form);"></label>';
    } else if (f.type === 'select') {
      html += '<select name="'+f.key+'" onchange="applyShowWhen(this.form)">';
      (f.options||[]).forEach(function(o) { html += '<option'+(v===o?' selected':'')+'>'+o+'</option>'; });
      html += '</select>';
      // SM698: a field may offer to SHOW what an option looks like before it is
      // chosen. The preview reads the select's CURRENT value, not the saved
      // one, so an operator picks an option and previews that - which is the
      // order somebody actually does it in.
      if (f.preview) {
        html += ' <button type="button" class="mg-btn mg-btn-sm" '
             +  'onclick="previewStyle(this.form.elements[\''+f.key+'\'].value)">'
             +  'Preview&hellip;</button>';
      }
    } else if (f.type === 'address_profiles') {
      // SM1677: names of address profiles are picked from the profiles that exist (the
      // shared mgProfileSelect), never typed. What is saved is the same comma list the
      // text box held, so the server's checks are unchanged.
      html += mgProfileSelect({ name: f.key, id: 'cfg-' + f.key, value: v });
    } else if (f.type === 'dropdown_layouts') {
      // SM044: populated from the layouts-available response cached
      // in availableLayouts. On change, refresh the theme dropdown
      // via onLayoutChange (which also calls applyShowWhen).
      html += '<select name="'+f.key+'" onchange="onLayoutChange(this)">';
      if (!availableLayouts || !availableLayouts.length) {
        html += '<option value="" disabled selected>'
             +  '(no layouts installed)</option>';
      } else {
        html += '<option value=""'+(v===''?' selected':'')+'>(none)</option>';
        availableLayouts.forEach(function(layoutName) {
          html += '<option value="'+esc(layoutName)+'"'
               +  (v===layoutName?' selected':'')+'>'+esc(layoutName)+'</option>';
        });
      }
      html += '</select>';
    } else if (f.type === 'dropdown_themes_for_active_layout') {
      // SM044: populated asynchronously by refreshThemeDropdown
      // after the form renders (and again on layout change). A
      // placeholder <option> carries the current value so the
      // form's value round-trips on save before the fetch returns.
      html += '<select name="'+f.key+'" onchange="applyShowWhen(this.form)">';
      html += '<option value="'+esc(v)+'" selected>'
           +  (v ? esc(v) : '(loading...)')+'</option>';
      html += '</select>';
    } else if (f.type === 'readonly_with_link') {
      // SM068: read-only display with an edit-elsewhere link.
      // Shows the current value (or "(not set)") and a small
      // link that points at f.link_href. The field is NOT
      // part of the submitted form — no <input name>, so
      // extension-save doesn't see it.
      // Show the effective value: the configured one, or the field default
      // (e.g. the standard layouts repo) so it never reads "(not set)" when
      // a sensible default is in force.
      var eff = v || f.default;
      var disp = eff ? esc(eff) : '<em class="mg-empty">(not set)</em>';
      html += '<span class="mg-readonly-value" '
           +  'style="flex:1;color:var(--mg-text);">'
           +  disp + '</span>';
      if (f.link_href) {
        html += '<a href="' + esc(f.link_href) + '" '
             +  'class="mg-btn mg-btn-sm mg-btn">'
             +  esc(f.link_label || 'Edit') + '</a>';
      }
    } else {
      // A placeholder shows only when the box is EMPTY, so it answers the
      // question an operator actually has in front of a pre-filled field:
      // what happens if I clear this? Each one names the fallback rather
      // than giving an example, which would only repeat the label.
      html += '<input type="text" name="'+f.key+'" value="'+esc(v)+'"'
           +  (f.placeholder ? ' placeholder="'+esc(f.placeholder)+'"' : '')
           +  (f.required?' required':'')+'>';
      if (f.set_current) {
        html += ' <button type="button" class="mg-btn mg-btn-sm" data-impact="edit" onclick="setCurrentAddress(\''
             +  esc(f.key) + '\')" title="' + esc(location.protocol + '//' + location.host) + '">'
             +  'Use this address</button>';
      }
    }
    if (f.note) html += '<div class="mg-config-help mg-muted">' + esc(f.note) + '</div>';
    // SM277: an anchor for the reciprocal count, emitted for every field so
    // refreshServiceCounts can fill in whichever ones map to a channel. Empty
    // until the count arrives, and it stays empty for a service with no
    // capability of its own (OAuth and the token exchange serve other channels
    // rather than being held by anyone) - which is why this is driven by the
    // server's channel_for_key map rather than by the group heading.
    html += '<div class="mg-config-help mg-holder-line" id="cfg-holders-' + esc(f.key) + '"></div>';
    // SM1686: which half of the public tools is missing; filled by refreshPublicHalf.
    if (f.key === 'mcp_public') html += '<div class="mg-config-help" id="cfg-public-half"></div>';
    html += '</div>';
  });
  // Close the last group's card before the actions, which sit outside the
  // cards because Save applies to the whole form rather than to one group.
  if (lastGroup !== null) html += '</div></div></div>';
  html += '<div class="mg-field"><label></label><button type="submit" class="mg-btn mg-btn-primary">Save</button>'
       +  ' <span id="site-dirty" class="mg-note mg-note-info" style="display:none">&#9679; Unsaved changes &mdash; click Save</span></div>';
  html += '</form>';
  return html;
}

function applyShowWhen(container) {
  if (!container) return;
  var fields = container.querySelectorAll('[data-show-key]');
  for (var i = 0; i < fields.length; i++) {
    var f = fields[i];
    var key = f.dataset.showKey;
    var vals = f.dataset.showVal.split(',');
    var ctrl = container.querySelector('[name="' + key + '"]');
    if (!ctrl) { f.style.display = 'none'; continue; }
    var cur = ctrl.value;
    var show = vals.indexOf(cur) !== -1;
    f.style.display = show ? 'flex' : 'none';
  }
}

// SM118: the settings form needs an explicit Save, so flag unsaved changes (and
// warn on leaving) via the shared mgDirtyGuard in the manager layout - the same
// guard every explicit-save manager page uses. Programmatic population doesn't
// fire these.
function markSiteDirty()  { mgDirtyGuard.set('site-settings', 'site-dirty'); refreshPublicHalf(); }

// SM1686: the public tools need two halves, the switch and an extension that offers them.
// config-read says which extensions declare public tools and whether each is on (by the
// name each declares); this says which half is missing. Core names no extension: the names
// are the extensions' own. Text only, never markup.
var publicOffer = null;
function publicHalfText(switchValue, offer) {
  if (!offer) return '';
  var on = offer.on || [], off = offer.off || [];
  var isOn = String(switchValue) === 'true';
  if (isOn && !on.length) {
    return off.length
      ? 'The switch is on, but no extension that offers public tools is on, so callers with no account are shown nothing. Turn on, on the Extensions page: ' + off.join(', ') + '.'
      : 'The switch is on, but no installed extension offers public tools, so callers with no account are shown nothing.';
  }
  if (!isOn && on.length) {
    return 'On and offering public tools: ' + on.join(', ') + '. The switch is off, so callers with no account are not shown them.';
  }
  return '';
}
function refreshPublicHalf() {
  var el = document.getElementById('cfg-public-half');
  var h = document.getElementById('cfg-mcp_public');
  if (el && h) el.textContent = publicHalfText(h.value, publicOffer);
}
function clearSiteDirty() { mgDirtyGuard.clear('site-settings'); }

// SM114: aggregate the checked group boxes into the hidden comma-separated value.
function saveSiteSettings(e) {
  e.preventDefault();
  var form = e.target;
  var values = {};
  for (var i = 0; i < form.elements.length; i++) {
    var el = form.elements[i];
    if (!el.name) continue;
    values[el.name] = el.value;
  }
  // SM114: disabling the manager locks the UI for everyone - confirm first.
  if (values.manager === 'disabled') {
    mgConfirm('Disabling the manager locks the manager UI for everyone, including you. Continue?',
      { danger: true, ok: 'Disable manager' }).then(function(ok) { if (ok) saveSiteSettings_go(values); });
    return;
  }
  saveSiteSettings_go(values);
}

function saveSiteSettings_go(values) {
  var styleChanged = ( values.manager_style !== undefined
                    && values.manager_style !== loadedValues.manager_style );
  var status = document.getElementById('site-status');
  status.className = 'mg-status';
  status.textContent = 'Saving...';

  // SM042: the whole site-settings page now persists via the control API's
  // per-key config-set (each key validated + audited by the API) - NOT the
  // lazysite pseudo-extension's extension-save. Only CHANGED, settable keys are
  // written; readonly_with_link fields (layout/theme/layouts_repo, managed on
  // Appearance) are never sent. CSRF is added by the manager's fetch wrapper.
  var settable = {};
  SITE_SCHEMA.forEach(function(f) { if (f.type !== 'readonly_with_link') settable[f.key] = true; });

  var writes = [];
  function writeKey(k, v) {
    return fetch(API + '?action=config-set', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ key: k, value: v })
    })
    .then(function(r) { return window.mgJson(r); })
    .then(function(d) { return { key: k, ok: !!d.ok, error: d.error }; });
  }
  Object.keys(values).forEach(function(k) {
    if (!settable[k]) return;
    var was = (loadedValues[k] == null ? '' : String(loadedValues[k]));
    if (String(values[k]) === was) return;   // unchanged - skip
    // SM1191: the scope and the start page are checked against each other, so
    // they are written one after the other - never in parallel, where each would
    // be judged against the other's OLD value. A start page that would be left
    // outside a moved scope is cleared first and written back after it.
    if (k === 'app_scope' || k === 'app_start_url') return;
    writes.push(writeKey(k, values[k]));
  });
  var scopeNew = values.app_scope !== undefined && String(values.app_scope) !== String(loadedValues.app_scope == null ? '' : loadedValues.app_scope);
  var startNew = values.app_start_url !== undefined && String(values.app_start_url) !== String(loadedValues.app_start_url == null ? '' : loadedValues.app_start_url);
  if (scopeNew || startNew) {
    var hadStart = String(loadedValues.app_start_url == null ? '' : loadedValues.app_start_url) !== '';
    writes.push((function() {
      var seq = [];
      if (scopeNew && startNew && hadStart) seq.push(['app_start_url', '']);
      if (scopeNew) seq.push(['app_scope', values.app_scope]);
      if (startNew) seq.push(['app_start_url', values.app_start_url]);
      var last = {};
      return seq.reduce(function(p, step) {
        return p.then(function(prev) {
          if (prev && !prev.ok) return prev;   // stop at the first refusal
          return writeKey(step[0], step[1]).then(function(r) { last = r; return r; });
        });
      }, Promise.resolve(null));
    })());
  }

  if (!writes.length) {
    clearSiteDirty();
    status.className = 'mg-status mg-status-success';
    status.textContent = 'No changes.';
    setTimeout(function() { status.textContent = ''; status.className = 'mg-status'; }, 3000);
    return;
  }

  Promise.all(writes).then(function(results) {
    var failed = results.filter(function(r) { return !r.ok; });
    if (failed.length) {
      mgShowWarning('Could not save ' + failed.map(function(r) { return r.key; }).join(', ')
        + ': ' + (failed[0].error || 'unknown'), true);
      status.textContent = ''; status.className = 'mg-status';
      return;
    }
    // Advance the snapshot so a re-save doesn't rewrite unchanged keys.
    results.forEach(function(r) { loadedValues[r.key] = values[r.key]; });
    mgClearWarning();
    clearSiteDirty();
    status.className = 'mg-status mg-status-success';
    status.textContent = 'Saved.';
    // The manager sheet is chosen server-side and linked in the layout, so a
    // style change is invisible until the page is fetched again - on the very
    // page that would show it. Reload, rather than leave an operator looking
    // at the old style wondering whether Save worked.
    if (styleChanged) {
      status.textContent = 'Saved - reloading in the new style...';
      setTimeout(function() { location.reload(); }, 600);
      return;
    }
    setTimeout(function() { status.textContent = ''; status.className = 'mg-status'; }, 3000);
  }).catch(function(e) {
    mgShowWarning('Error: ' + e.message, true);
    status.textContent = ''; status.className = 'mg-status';
  });
}

// --- Load ---

// SM042: site settings load (config-read) and save (per-key config-set) go
// straight through the control API. The old indirection - discovering the
// processor as a pseudo-extension (id 'lazysite') via extension-list, then
// extension-read/extension-save - is retired; SITE_SCHEMA below is now the sole source
// of truth for the form, and config-set's allow-list is the sole gate on writes.
loadSiteSettings();
</script>
[% END %]

<!-- config styles consolidated into manager.css (SM109 phase 3) -->

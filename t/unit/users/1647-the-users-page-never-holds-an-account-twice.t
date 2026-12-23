#!/usr/bin/perl
# SM1646: the Users page's script never holds an account twice and never shows a count above
# the total. Reported on a site of 683 accounts: "More accounts loaded: 2400 of 683 shown".
#
# starter/manager/users.md is run in node against a stand-in for the browser's document and for
# the manager API (the way t/unit/users/1638 does it: a fake clock, and answers that are held
# and released in the order the scenario chooses). The stand-in server answers users-page as the
# tool does at 683 accounts of mixed names: the plain string sort, limit and cursor, a cursor at
# or past the end an empty page with no next_cursor, `total` on every answer, `find` and `user`.
# `stuck` makes it answer the way the symptom looks: every cursor ignored, the first page again
# with a next_cursor.
#
# What each scenario drove, and what is asserted after it: usersLoaded (the page's own list) holds
# no account twice, no more than `total`, the rows drawn are one per account, and the line the page
# prints ("More accounts loaded: N of T shown") has N no larger than T.
#
#   walk        "Show more accounts" clicked to the end: 14 answers, 683 accounts, the button gone
#   dblclick    two clicks on the button before the first answer returns
#   reload_mid  a reload (loadUsers() with no cursor) made while a "Show more" answer is out, the
#               reload's answer arriving first and the older one after it
#   more_mid    the reverse: the "Show more" answer arrives after the reload's
#   find_mid    text typed in the find box while a "Show more" is out
#   reload      a reload after pages were loaded asks limit = min(500, loaded) and holds the same
#               accounts, once
#   deeplink    ?user= for an account on the last page, and for one that is not shown
#   deeplink_click  "Show more accounts" clicked while a ?user= link is being looked for
#   stuck       a server that ignores the cursor: no account twice, and the page stops asking
use strict;
use warnings;
use Test::More;
use JSON::PP   qw(encode_json decode_json);
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root run_child);

my $node = `sh -c 'command -v node 2>/dev/null'`;
chomp $node;
TestHelper::cannot_run('node is not installed; the page script cannot be run') unless length $node && -x $node;

my $page = repo_root() . '/starter/manager/users.md';
TestHelper::cannot_run("a file the repository ships is missing: $page") unless -f $page;

my $dir     = tempdir( CLEANUP => 1 );
my $harness = "$dir/harness.js";
{
    local $/;
    my $js = <DATA>;
    open my $fh, '>', $harness or die $!;
    print {$fh} $js;
    close $fh;
}

# The page text may be pointed at a copy (SM1646_PAGE) by the sabotage runs and by the run
# against main's page.
sub scenario {
    my ($name) = @_;
    my $src = $ENV{SM1646_PAGE} || $page;
    my $r   = run_child( [ $node, $harness, $src, $name ], stderr => 'inherit' );
    my $o   = eval { decode_json( $r->{out} // '' ) };
    return ref $o eq 'HASH' ? $o : { error => "no answer: " . ( $r->{out} // '' ) };
}

sub asks { my ($o) = @_; return [ grep { ( $_->{action} // '' ) eq 'users-page' } @{ $o->{requests} } ] }

# The assertions every scenario shares.
sub sound {
    my ( $o, $what ) = @_;
    is( $o->{error}, undef, "$what: the script ran" ) or return diag( explain $o );
    my %seen;
    my @twice = grep { $seen{$_}++ == 1 } @{ $o->{loaded} };
    is_deeply( \@twice, [], "$what: usersLoaded holds no account twice" );
    cmp_ok( scalar @{ $o->{loaded} }, '<=', $o->{total_in_list}, "$what: and never more than the total ($o->{total_in_list})" );
    is( $o->{raw_drawn}, scalar @{ $o->{drawn} }, "$what: the rows drawn are one per account" );
    my @bad = grep { /(\d+) of (\d+) shown/ && $1 > $2 } @{ $o->{toasts} };
    is_deeply( \@bad, [], "$what: no line says more accounts are shown than there are" );
    return 1;
}

subtest 'walk: "Show more accounts" to the end' => sub {
    my $o = scenario('walk');
    sound( $o, 'walk' ) or return;
    is( scalar @{ asks($o) }, 14, '14 answers' );
    is( scalar @{ $o->{loaded} }, 683, '683 accounts' );
    is( $o->{button_at_end}, 'none', 'the button is gone at the end' );
    is( ( $o->{toasts}[-1] // '' ), 'More accounts loaded: 683 of 683 shown.', 'and the last line says so' );
};

subtest 'dblclick: two clicks before the first answer returns' => sub {
    my $o = scenario('dblclick');
    sound( $o, 'dblclick' ) or return;
    is( scalar( grep { exists $_->{cursor} } @{ asks($o) } ), 1, 'the second click asks for nothing: one request for the page' );
    is( scalar @{ $o->{loaded} }, 100, 'two pages are held' );
};

subtest 'reload_mid: a reload while a "Show more" answer is out, its answer arriving after the reload\'s' => sub {
    my $o = scenario('reload_mid');
    sound( $o, 'reload_mid' ) or return;
    is_deeply( $o->{loaded}, $o->{first_names}, 'the reload\'s accounts stand: the older answer is dropped' );
};

subtest 'more_mid: the "Show more" answer arriving before the reload\'s' => sub {
    my $o = scenario('more_mid');
    sound( $o, 'more_mid' ) or return;
};

subtest 'find_mid: text typed while a "Show more" is out' => sub {
    my $o = scenario('find_mid');
    sound( $o, 'find_mid' ) or return;
    is_deeply( $o->{drawn}, $o->{find_names}, 'only the matches of the text are drawn' );
};

subtest 'reload: asks for as many as are loaded, holds the same accounts once' => sub {
    my $o = scenario('reload');
    sound( $o, 'reload' ) or return;
    is( $o->{reload_limit}, 150, 'limit = the number loaded' );
    ok( !exists $o->{reload_cursor}, 'with no cursor' );
    is( scalar @{ $o->{loaded} }, 150, '150 accounts held' );
    is_deeply( $o->{loaded}, $o->{first_names}, 'the first 150 of the list' );
};

subtest 'deeplink: ?user= for an account on the last page, and for one not shown' => sub {
    for my $s (qw(deeplink_last deeplink_none)) {
        my $o = scenario($s);
        sound( $o, $s ) or next;
        cmp_ok( scalar @{ asks($o) }, '<=', 15, "$s: the page asked at most once per page of the list (" . scalar @{ asks($o) } . ' requests)' );
    }
};

subtest 'deeplink_click: "Show more accounts" clicked while a ?user= link is being looked for' => sub {
    my $o = scenario('deeplink_click');
    sound( $o, 'deeplink_click' ) or return;
    cmp_ok( scalar @{ asks($o) }, '<=', 16, 'at most one request per page of the list, and the one for the account (' . scalar @{ asks($o) } . ' requests)' );
};

subtest 'stuck: a server that ignores the cursor' => sub {
    my $o = scenario('stuck');
    sound( $o, 'stuck' ) or return;
    cmp_ok( scalar @{ asks($o) }, '<=', 3, 'the page stops asking: an answer with no new account ends the list' );
    is( $o->{button_at_end}, 'none', 'and the button is gone' );
};

done_testing;

__DATA__
'use strict';
const fs = require('fs'), vm = require('vm');
const [, , pagePath, scenarioName] = process.argv;
const src = fs.readFileSync(pagePath, 'utf8');
let js = '', m; const re = /<script(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/g;
while ((m = re.exec(src))) { if (m[1].length > js.length) js = m[1]; }

// ---- the fake server: 683 accounts of mixed names, in the plain string sort ----
const raw = [];
for (let i = 1; i <= 680; i++) {
  const n = i % 5;
  raw.push(n === 0 ? 'acct' + String(i).padStart(3, '0') : n === 1 ? 'Member.Name' + String(i).padStart(3, '0')
    : n === 2 ? 'n' + String(i).padStart(3, '0') + '@example.org' : n === 3 ? (i % 10) + 'lives' + String(i).padStart(3, '0')
    : 'ZED_' + String(i).padStart(3, '0'));
}
raw.push('boss', 'op', 'dele');
const names = raw.slice().sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
const LAST = names[names.length - 1];
const requests = [];
let stuck = false;
function row(u) { return { user: u, settings: { email: u + '@example.org' }, roles: [] }; }
function usersPage(b) {
  if (b.user) return { ok: true, me: 'boss', groups: {}, users: names.includes(b.user) ? [row(b.user)] : [] };
  const find = b.find ? String(b.find).toLowerCase() : '';
  const list = find ? names.filter(n => n.toLowerCase().includes(find)) : names;
  let from = 0;
  if (b.cursor && !stuck) {
    const mm = /^c(\d+)\|(.*)$/.exec(String(b.cursor));
    if (!mm || mm[2] !== find) return { ok: false, kind: 'invalid', field: 'cursor', error: 'cursor is not one this list gave' };
    from = parseInt(mm[1], 10);
  }
  const limit = b.limit || 50;
  const to = Math.min(list.length, from + limit);
  const out = { ok: true, me: 'boss', groups: {}, users: list.slice(from, to).map(row), limit, total: list.length };
  if (to < list.length) out.next_cursor = 'c' + to + '|' + find;
  if (stuck && b.cursor) out.next_cursor = 'c' + limit + '|' + find;   // the same cursor, whatever was asked
  return out;
}

// ---- the fake clock ----------------------------------------------------------
let now = 0, tid = 0, timers = [];
function fakeSetTimeout(fn, ms) { const id = ++tid; timers.push({ id, at: now + (ms || 0), fn }); return id; }
function fakeClearTimeout(id) { timers = timers.filter(t => t.id !== id); }
const settle = async () => { for (let i = 0; i < 12; i++) await new Promise(r => setImmediate(r)); };
async function advance(ms) {
  const end = now + ms;
  for (;;) {
    const due = timers.filter(t => t.at <= end).sort((a, b) => a.at - b.at || a.id - b.id)[0];
    if (!due) break;
    timers = timers.filter(t => t !== due);
    now = Math.max(now, due.at);
    due.fn();
    await settle();
  }
  now = end;
  await settle();
}

// ---- the fake fetch ------------------------------------------------------------
let hold = false, nextReq = 0;
const held = [];
const toasts = [];
function fetchStub(url, opts) {
  let body = null;
  if (url.indexOf('action=users') !== -1 && opts && opts.body) {
    const b = JSON.parse(opts.body);
    if (requests.length > 200) throw new Error('runaway: more than 200 requests');
    const id = ++nextReq;
    requests.push(Object.assign({ id }, b));
    if (hold) return new Promise(resolve => held.push({ id, b, resolve: () => resolve(reply(usersPage(b))) }));
    body = usersPage(b);
  }
  else if (url.indexOf('channel-services') !== -1) body = { ok: true, services: {}, labels: {} };
  else if (url.indexOf('recent-changes') !== -1) body = { ok: true, changes: {} };
  else body = { ok: true };
  return Promise.resolve(reply(body));
}
function reply(body) { return { ok: true, status: 200, json: () => Promise.resolve(body) }; }
async function release(id) {
  const i = held.findIndex(h => h.id === id);
  if (i < 0) throw new Error('no held request ' + id);
  const h = held.splice(i, 1)[0];
  h.resolve();
  await settle();
}
const heldIds = (pred) => held.filter(h => pred(h.b)).map(h => h.id);

// ---- the fake document -----------------------------------------------------------
const els = {};
function mkEl(id) {
  const e = { id, _text: '', style: {}, value: '', children: [], listeners: {}, className: '', htmlSet: 0,
    addEventListener(t, f) { (this.listeners[t] = this.listeners[t] || []).push(f); },
    appendChild(c) { this.children.push(c); return c; },
    querySelector() { return null; }, querySelectorAll() { return []; },
    setAttribute() {}, removeAttribute() {}, focus() {}, scrollIntoView() {},
    classList: { add() {}, remove() {}, toggle() {}, contains() { return false; } },
    options: [], parentElement: null, dataset: {} };
  Object.defineProperty(e, 'textContent', { get() { return this._text; }, set(v) { this._text = String(v); this.children = []; } });
  let html = '';
  Object.defineProperty(e, 'innerHTML', { get() { return html; }, set(v) { html = String(v); e.htmlSet++; } });
  return e;
}
const document = {
  getElementById(id) { return els[id] || (els[id] = mkEl(id)); },
  createElement(t) { return mkEl('new-' + t); },
  querySelector(sel) {
    const mm = /\[data-user="(.*)"\]$/.exec(sel);
    if (!mm) return null;
    const name = mm[1].replace(/\\(.)/g, '$1');   // undo CSS.escape
    const html = document.getElementById('user-list').innerHTML;
    const esc = name.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;');
    return html.includes('data-user="' + esc + '"') ? mkEl('row') : null;
  },
  querySelectorAll() { return []; },
  addEventListener() {}, body: mkEl('body'), title: ''
};
const location = { search: '', pathname: '/manager/users', href: '' };
const fakeCSS = { escape(s) { return String(s).replace(/(["\\@])/g, '\\$1'); } };
const win = { mgJson: r => r.json(), CSS: fakeCSS, addEventListener() {}, location };
const sandbox = {
  document, location, window: win, CSS: fakeCSS, fetch: fetchStub, history: { replaceState() {} },
  setTimeout: fakeSetTimeout, clearTimeout: fakeClearTimeout, console, navigator: {}, Promise, JSON, Object, Array, String, Number, Math, Date, RegExp,
  encodeURIComponent, decodeURIComponent, parseInt, isNaN, Error, alert() {}, confirm() { return true; },
  mgToast(msg, kind) { toasts.push(String(msg)); }, mgGroupLabel: g => g, localStorage: { getItem() { return null; }, setItem() {} }
};
sandbox.globalThis = sandbox;
vm.createContext(sandbox);

function drawn() {
  const html = document.getElementById('user-list').innerHTML;
  const out = []; const rx = /data-user="([^"]*)"/g; let mm;
  while ((mm = rx.exec(html))) { if (!out.includes(mm[1])) out.push(mm[1]); }
  return out;
}
function rawDrawn() { return (document.getElementById('user-list').innerHTML.match(/data-user="/g) || []).length; }
const ctx = code => vm.runInContext(code, sandbox);
async function boot(search) {
  location.search = search || '';
  ctx(js.replace(/\n\s*loadUsers\(\);\s*$/, '\n'));
  ctx('configureUser = function(u) {};');
  ctx('loadUsers();');
  await settle();
}
function moreButton() { const box = document.getElementById('users-more'); return box.children[box.children.length - 1]; }
function buttonShown() { return document.getElementById('users-more').style.display; }
function clickButton(btn) { (btn.listeners.click || []).forEach(f => f({ target: btn })); }
function type(text) {
  const box = document.getElementById('user-find');
  box.value = text;
  (box.listeners.input || []).forEach(f => f({ target: box }));
}
function out(extra) {
  return Object.assign({
    requests, drawn: drawn(), raw_drawn: rawDrawn(), toasts,
    loaded: ctx('usersLoaded.map(function(r) { return r.user; })'),
    total_in_list: ctx('usersTotal') || 0
  }, extra || {});
}

const scenarios = {
  async walk() {
    await boot();
    for (let i = 0; i < 30 && buttonShown() !== 'none'; i++) { clickButton(moreButton()); await settle(); }
    return out({ button_at_end: buttonShown() });
  },
  async dblclick() {
    await boot();
    hold = true;
    const btn = moreButton();
    clickButton(btn); await settle();
    clickButton(btn); await settle();
    for (const id of heldIds(() => true)) await release(id);
    hold = false;
    await settle();
    return out();
  },
  async reload_mid() {
    await boot();
    const first_names = ctx('usersLoaded.map(function(r) { return r.user; })');
    hold = true;
    clickButton(moreButton()); await settle();
    const more = heldIds(b => !!b.cursor)[0];
    ctx('loadUsers();'); await settle();
    const reload = heldIds(b => !b.cursor)[0];
    await release(reload);
    await release(more);
    hold = false;
    return out({ first_names });
  },
  async more_mid() {
    await boot();
    hold = true;
    clickButton(moreButton()); await settle();
    const more = heldIds(b => !!b.cursor)[0];
    ctx('loadUsers();'); await settle();
    const reload = heldIds(b => !b.cursor)[0];
    await release(more);
    await release(reload);
    hold = false;
    return out();
  },
  async find_mid() {
    await boot();
    hold = true;
    clickButton(moreButton()); await settle();
    const more = heldIds(b => !!b.cursor)[0];
    type('ct1'); await advance(300);
    const find_names = names.filter(n => n.toLowerCase().includes('ct1'));
    for (const id of heldIds(b => b.find === 'ct1')) await release(id);
    await release(more);
    hold = false;
    await settle();
    return out({ find_names: find_names.slice(0, 50) });
  },
  async reload() {
    await boot();
    for (let i = 0; i < 2; i++) { clickButton(moreButton()); await settle(); }
    const first_names = names.slice(0, 150);
    const before = requests.length;
    ctx('loadUsers();'); await settle();
    const r = requests[before];
    return out({ first_names, reload_limit: r.limit, ...(r.cursor ? { reload_cursor: r.cursor } : {}) });
  },
  async deeplink_last() { await boot('?user=' + encodeURIComponent(LAST)); return out(); },
  async deeplink_none() { await boot('?user=nobody'); return out(); },
  // a ?user= link for an account that is not shown, and "Show more accounts" clicked while the
  // page is still looking for it (on a page that brings in the next page by itself, that is two
  // chains of loads, each answer of one starting the next load of the other)
  async deeplink_click() {
    hold = true;
    await boot('?user=nobody');
    await release(heldIds(b => !b.cursor && !b.user)[0]);
    const btn = moreButton();
    clickButton(btn); await settle();
    for (let i = 0; i < 120 && held.length; i++) await release(held[0].id);
    hold = false;
    await settle();
    return out();
  },
  async stuck() {
    await boot();
    stuck = true;
    for (let i = 0; i < 6 && buttonShown() !== 'none'; i++) { clickButton(moreButton()); await settle(); }
    return out({ button_at_end: buttonShown() });
  },
};

(async () => {
  try {
    const r = await scenarios[scenarioName]();
    process.stdout.write(JSON.stringify(r));
  } catch (e) {
    process.stdout.write(JSON.stringify({ error: String(e && e.stack || e), requests }));
  }
  process.exit(0);
})();

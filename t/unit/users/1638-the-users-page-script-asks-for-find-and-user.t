#!/usr/bin/perl
# SM1637: the Users page script asks the server for a text and for one account.
#
# starter/manager/users.md is run in node against a stand-in for the browser's document and for
# the manager API, and every request the page makes is recorded. The stand-in has NO real time in
# it: the script's setTimeout and clearTimeout are a fake clock the scenario advances, and the
# fetch can hold every users-page answer until the scenario releases it, in the order it chooses
# (so a slow answer that arrives after a later one is a thing the test does, not a thing it
# waits for). The fake server answers users-page as the tool does: a page, `find` filtering by
# substring, `user` one row, and a cursor refused under a find text other than the one it was
# issued for. No other test runs this page's script (t/lint/104 only parses it).
#
#   * typing in "Find an account" asks the server (`find`, after the pause), shows the matches
#     and no others, pages within them with the cursor AND the text, and clearing the box asks
#     for the ordinary list again; typing quickly asks once
#   * a cursor goes only with the text it was issued for: "Show more accounts" is gone from the
#     moment the text changes until the new answer is drawn, and a click on the old button asks
#     for nothing
#   * an answer that arrives after a later request was made is dropped: a "Show more" answer
#     after the text changed, the first find's answer after the second's, a ?user= answer after
#     a reload
#   * /manager/users?user=NAME for an account beyond the loaded part asks for it by name, once
#     (also when the selector never finds the drawn row), draws it first and opens it; a name
#     that is not shown gives one plain line; while the find box holds a text the account is
#     neither asked for nor pinned, and clearing the box brings it back; a malformed %-sequence
#     is no user
#   * a find that fails leaves no rows of the older text under the new one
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

# The page text may be pointed at a copy (SM1637_PAGE) by the sabotage runs.
sub scenario {
    my ($name) = @_;
    my $src = $ENV{SM1637_PAGE} || $page;
    my $r   = run_child( [ $node, $harness, $src, $name ], stderr => 'inherit' );
    my $o   = eval { decode_json( $r->{out} // '' ) };
    return ref $o eq 'HASH' ? $o : { error => "no answer: " . ( $r->{out} // '' ) };
}

sub asks { my ( $o, $key ) = @_; return [ grep { ( $_->{action} // '' ) eq 'users-page' } @{ $o->{requests} } ] }
sub acct { return [ map { sprintf 'acct%03d', $_ } @_ ] }

subtest 'the page loads as before: one page, no find, no user' => sub {
    my $o = scenario('load');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 1, 'one users-page request' );
    is( $a->[0]{limit}, 50, 'a page of 50' );
    ok( !exists $a->[0]{find} && !exists $a->[0]{user} && !exists $a->[0]{cursor}, 'no find, user or cursor' );
    is( scalar @{ $o->{drawn} }, 50, '50 accounts drawn' );
    ok( $o->{findBox}, 'the find box is on the page' );
    like( $o->{findLabel}, qr/Find an account/, 'and says what it is' );
};

subtest 'the find box asks the server, after the pause, and shows the matches' => sub {
    my $o = scenario('find');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( $o->{before_pause}, 1, 'nothing is asked before the pause is over (one request, the first load)' );
    my $a = asks($o);
    is( scalar @$a, 2, 'the first load, and one request for the text typed' );
    is( $a->[1]{find}, 'ct1', 'the text is sent as find' );
    ok( !exists $a->[1]{cursor}, 'from the start of the matches' );
    is_deeply( $o->{drawn}, acct( 100 .. 120 ), 'the matches are drawn, accounts that were never loaded among them, and no other' );
};

subtest 'typing quickly asks once, for the last text' => sub {
    my $o = scenario('burst');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 2, 'the first load and one request' );
    is( $a->[1]{find}, 'ct11', 'the last text' );
    is_deeply( $o->{drawn}, acct( 110 .. 119 ), 'its ten matches drawn' );
};

subtest '"Show more accounts" pages within the matches, with the text and the cursor' => sub {
    my $o = scenario('findmore');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 3, 'load, find, and one page more' );
    is( $a->[2]{find}, 'acct', 'the page more carries the same find' );
    like( $a->[2]{cursor}, qr/\|acct\z/, 'and the cursor of the matches' );
    is( scalar @{ $o->{drawn} }, 100, 'two pages of matches drawn' );
};

subtest 'clearing the box returns to the ordinary list' => sub {
    my $o = scenario('clear');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 3, 'load, find, clear' );
    ok( !exists $a->[2]{find}, 'the last request has no find' );
    is_deeply( $o->{drawn}, acct( 1 .. 50 ), 'the ordinary first page is drawn, from the start of the list' );
};

subtest 'no matches: one plain line, the text escaped' => sub {
    my $o = scenario('nomatch');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is_deeply( $o->{drawn}, [], 'nothing drawn' );
    like( $o->{listHtml}, qr/No account name contains/, 'a plain line' );
    unlike( $o->{listHtml}, qr/<b>x/, 'the text is not markup' );
    like( $o->{listHtml}, qr/&lt;b&gt;x/, '... it is escaped, as the page escapes everywhere' );
};

# A1: a cursor goes only with the text it was issued for.
subtest 'A1: a stale "Show more" button asks for nothing while the new text is in flight' => sub {
    my $o = scenario('a1');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    ok( $o->{had_button}, 'there was a "Show more accounts" button for the first text' );
    is( $o->{more_display_in_flight}, 'none', '"Show more accounts" is hidden while the new text is in flight' );
    is( $o->{requests_after_stale_click}, $o->{requests_before_stale_click}, 'a click on the old button asks for nothing' );
    is( scalar( grep { exists $_->{cursor} && ( $_->{find} // '' ) eq 'ct1' } @{ asks($o) } ), 0, 'no request carries a cursor with the new text' );
    is_deeply( $o->{drawn}, acct( 100 .. 120 ), 'the new text\'s matches are drawn once the answer is' );
    is( $o->{status_errors}, 0, 'and nothing was refused' );
};

# A2: the counter moves when the text changes; an older answer arriving later is dropped.
subtest 'A2: a "Show more" answer that arrives after the text changed is dropped' => sub {
    my $o = scenario('a2');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    ok( $o->{had_cursor_request}, 'a "Show more" request was in flight when the text was typed' );
    is_deeply( $o->{drawn}, acct( 100 .. 120 ), 'only the new text\'s matches are drawn, after both answers' );
    is_deeply( $o->{drawn_after_new}, acct( 100 .. 120 ), '... and already so when the new answer came first' );
};

subtest 'A2: ... also in the gap between the pause being over and the find being sent' => sub {
    my $o = scenario('a2timer');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( $o->{sent_before_release}, 0, 'the find was not yet sent when the old answer came' );
    is_deeply( $o->{drawn_in_gap}, acct( 1 .. 50 ), 'the old answer is not drawn: the rows are still the first text\'s first page' );
    is_deeply( $o->{drawn}, acct( 100 .. 120 ), 'and the new text\'s matches are what ends up drawn' );
};

subtest 'the first find\'s answer released after the second\'s is dropped' => sub {
    my $o = scenario('overtaken');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is_deeply( $o->{drawn_after_second}, acct( 110 .. 119 ), 'the second text\'s matches are drawn when its answer comes' );
    is_deeply( $o->{drawn}, acct( 110 .. 119 ), 'and stay so when the first text\'s answer comes after' );
};

# A3 and A4
subtest 'A3: a ?user= answer that arrives after a reload is dropped' => sub {
    my $o = scenario('a3');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    ok( !( grep { $_ eq 'acct110' } @{ $o->{drawn_after_stale} } ), 'the pinned row of the answer released after the reload was made is not drawn' );
    is( $o->{drawn}[0], 'acct110', 'the reload\'s own ask brings the account in the end' );
    is( scalar( grep { ( $_->{user} // '' ) eq 'acct110' } @{ asks($o) } ), 2, 'asked for twice: before the reload and after it' );
};

subtest 'A4: while the find box holds a text the ?user= account is not asked for or pinned' => sub {
    my $o = scenario('a4');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( $o->{user_asks_while_text}, 0, 'no request names the account while the box holds a text' );
    ok( !( grep { $_ eq 'acct110' } @{ $o->{drawn_while_text} } ), 'the account is not drawn above the matches' );
    is( $o->{note_while_text}, '', 'and there is no note' );
    is( $o->{drawn}[0], 'acct110', 'clearing the box brings the account back, on top' );
    is( scalar( grep { ( $_->{user} // '' ) eq 'acct110' } @{ asks($o) } ), 2, 'by the ordinary ask (the first, and one after the box was cleared)' );
};

# A5
subtest 'A5: a find that fails leaves no rows of the older text under the new one' => sub {
    my $o = scenario('a5');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is_deeply( $o->{drawn_before}, acct( 1 .. 50 ), 'the rows of the first text were there' );
    is_deeply( $o->{drawn}, [], 'after the failed ask no row is drawn' );
    like( $o->{listHtml}, qr/The find failed &lt;now&gt;/, 'the list area says so, as text' );
    unlike( $o->{listHtml}, qr/<now>/, '... never as markup' );
    is_deeply( $o->{drawn_after_reload_fail}, acct( 1 .. 50 ), 'a reload that fails for the text already drawn leaves its rows' );
};

# A6
subtest 'A6: a malformed percent sequence in ?user= is no user' => sub {
    my $o = scenario('a6');
    is( $o->{error}, undef, 'the page script did not throw' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 1, 'only the first load' );
    is( scalar @{ $o->{drawn} }, 50, 'and the list is drawn' );
    is( $o->{status_errors}, 0, 'with no error raised out of the render' );
};

subtest '?user= for an account beyond the loaded part asks for it by name' => sub {
    my $o = scenario('deeplink_far');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 2, 'the first load, and one request for the account' );
    is( $a->[1]{user}, 'acct110', 'asked by name' );
    ok( !( grep { exists $_->{cursor} } @$a ), 'no page after page' );
    is( $o->{drawn}[0], 'acct110', 'the account is at the top of the list' );
    is( scalar @{ $o->{drawn} }, 51, 'above the 50 loaded' );
    is_deeply( $o->{opened}, ['acct110'], 'and its editor is opened, as a deep link does' );
};

subtest '?user= for an account already loaded asks for nothing more' => sub {
    my $o = scenario('deeplink_near');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( scalar @{ asks($o) }, 1, 'only the first load' );
    is_deeply( $o->{opened}, ['acct007'], 'opened' );
};

subtest '?user= for an account that is not shown: one plain line, the list as usual' => sub {
    my $o = scenario('deeplink_none');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 2, 'asked once' );
    like( $o->{note}, qr/^No such account is shown: nobody/, 'one plain line' );
    is( $o->{noteHtmlSet}, 0, 'set as text' );
    is( scalar @{ $o->{drawn} }, 50, 'the list is as usual' );
    is_deeply( $o->{opened}, [], 'nothing opened' );
    my $x = scenario('deeplink_markup');
    like( $x->{note}, qr/^No such account is shown: <script>x/, 'a name with markup is carried as text' );
    is( $x->{noteHtmlSet}, 0, '... never through innerHTML' );
};

# B4: the guard that asks once, with a selector that never finds the row
subtest 'a pinned row the selector cannot find is asked for once, not on every render' => sub {
    my $o = scenario('blind');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( scalar( grep { ( $_->{user} // '' ) eq 'odd"name' } @{ asks($o) } ), 1, 'one fetch of the account, not two or more' );
    is( $o->{drawn}[0], 'odd&quot;name', 'it was drawn first all the same' );
    is( $o->{renders}, 2, 'the list was rendered twice (the first load, the pin)' );
};

subtest 'a name that needs escaping in a selector is found with CSS.escape and opened' => sub {
    my $o = scenario('escname');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is( scalar( grep { ( $_->{user} // '' ) eq 'odd"name' } @{ asks($o) } ), 1, 'one fetch' );
    is_deeply( $o->{opened}, ['odd"name'], 'opened' );
    ok( $o->{css_escape_called}, 'the script went through CSS.escape' );
};

done_testing;

__DATA__
'use strict';
const fs = require('fs'), vm = require('vm');
const [, , pagePath, scenarioName] = process.argv;
const src = fs.readFileSync(pagePath, 'utf8');
let js = '', m; const re = /<script(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/g;
while ((m = re.exec(src))) { if (m[1].length > js.length) js = m[1]; }

// ---- the fake server --------------------------------------------------------
const N = 120;
const names = []; for (let i = 1; i <= N; i++) names.push('acct' + String(i).padStart(3, '0'));
names.push('odd"name');
const requests = [];
function row(u) { return { user: u, settings: { email: u + '@example.org' }, roles: [] }; }
// the cursor is "c<offset>|<find, lower case>": refused under any other text
function usersPage(b) {
  if (b.user) return { ok: true, me: 'boss', groups: {}, users: names.includes(b.user) ? [row(b.user)] : [] };
  const find = b.find ? String(b.find).toLowerCase() : '';
  const list = find ? names.filter(n => n.toLowerCase().includes(find)) : names;
  let from = 0;
  if (b.cursor) {
    const mm = /^c(\d+)\|(.*)$/.exec(String(b.cursor));
    if (!mm || mm[2] !== find) return { ok: false, kind: 'invalid', field: 'cursor', error: 'cursor is not one this list gave' };
    from = parseInt(mm[1], 10);
  }
  const to = Math.min(list.length, from + (b.limit || 50));
  const out = { ok: true, me: 'boss', groups: {}, users: list.slice(from, to).map(row), limit: b.limit, total: list.length };
  if (to < list.length) out.next_cursor = 'c' + to + '|' + find;
  return out;
}

// ---- the fake clock: no real time in the page's timers ------------------------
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

// ---- the fake fetch: users-page answers may be held and released in any order ---
let hold = false, failNext = false, nextReq = 0, statusErrors = 0;
let holdAux = false;            // hold the channel-services and recent-changes answers too
const held = [], heldAux = [];
function respond(b) {
  if (failNext && !b.user && !b.cursor) { failNext = false; return { ok: false, error: 'The find failed <now>' }; }
  return usersPage(b);
}
function fetchStub(url, opts) {
  let body = null;
  if (url.indexOf('action=users') !== -1 && opts && opts.body) {
    const b = JSON.parse(opts.body);
    if (requests.length > 60) throw new Error('runaway: more than 60 requests');
    const id = ++nextReq;
    requests.push(Object.assign({ id }, b));
    if (hold) {
      return new Promise(resolve => held.push({ id, b, resolve: () => resolve(reply(respond(b))) }));
    }
    body = respond(b);
  }
  else if (url.indexOf('channel-services') !== -1) body = { ok: true, services: {}, labels: {} };
  else if (url.indexOf('recent-changes') !== -1) body = { ok: true, changes: {} };
  else body = { ok: true };
  if (holdAux) return new Promise(resolve => heldAux.push(() => resolve(reply(body))));
  return Promise.resolve(reply(body));
}
async function releaseAux() { while (heldAux.length) heldAux.shift()(); await settle(); }
function reply(body) { return { ok: true, status: 200, json: () => Promise.resolve(body) }; }
async function release(id) {
  const i = held.findIndex(h => h.id === id);
  if (i < 0) throw new Error('no held request ' + id);
  const h = held.splice(i, 1)[0];
  h.resolve();
  await settle();
}
const heldIds = (pred) => held.filter(h => pred(h.b)).map(h => h.id);

// ---- the fake document ------------------------------------------------------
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
let blind = false, renders = 0, cssEscapeCalled = false;
const document = {
  getElementById(id) { return els[id] || (els[id] = mkEl(id)); },
  createElement(t) { return mkEl('new-' + t); },
  querySelector(sel) {
    if (blind) return null;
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
const fakeCSS = { escape(s) { cssEscapeCalled = true; return String(s).replace(/(["\\])/g, '\\$1'); } };
const win = { mgJson: r => r.json(), CSS: fakeCSS, addEventListener() {}, location };
const sandbox = {
  document, location, window: win, CSS: fakeCSS, fetch: fetchStub, history: { replaceState() {} },
  setTimeout: fakeSetTimeout, clearTimeout: fakeClearTimeout, console, navigator: {}, Promise, JSON, Object, Array, String, Number, Math, Date, RegExp,
  encodeURIComponent, decodeURIComponent, parseInt, isNaN, Error, alert() {}, confirm() { return true; },
  mgToast(msg, kind) { if (kind === 'error') statusErrors++; }, mgGroupLabel: g => g, localStorage: { getItem() { return null; }, setItem() {} }
};
sandbox.globalThis = sandbox;
vm.createContext(sandbox);

const opened = [];
function drawn() {
  const html = document.getElementById('user-list').innerHTML;
  const out = []; const rx = /data-user="([^"]*)"/g; let mm;
  while ((mm = rx.exec(html))) { if (!out.includes(mm[1])) out.push(mm[1]); }
  return out;
}
const ctx = code => vm.runInContext(code, sandbox);
async function boot(search) {
  location.search = search || '';
  ctx(js.replace(/\n\s*loadUsers\(\);\s*$/, '\n'));    // define everything; the first load is started below, after the hooks
  sandbox.__opened = opened;
  ctx('configureUser = function(u) { __opened.push(u); };');
  ctx('var __ru = renderUsers; renderUsers = function(rows) { __renders(); return __ru(rows); };');
  sandbox.__renders = () => { renders++; };
  ctx('loadUsers();');
  await settle();
}
function type(text) {
  const box = document.getElementById('user-find');
  box.value = text;
  (box.listeners.input || []).forEach(f => f({ target: box }));
}
async function typeAndPause(text) { type(text); await advance(300); }
function moreButton() { const box = document.getElementById('users-more'); return box.children[box.children.length - 1]; }
function clickButton(btn) { (btn.listeners.click || []).forEach(f => f({ target: btn })); }
const reqCount = () => requests.length;
function out(extra) {
  const note = document.getElementById('user-focus-note');
  return Object.assign({
    requests, drawn: drawn(), opened, renders,
    findBox: !!els['user-find'], findLabel: (src.match(/<label for="user-find">([^<]*)</) || [])[1] || '',
    listHtml: document.getElementById('user-list').innerHTML,
    note: note._text, noteHtmlSet: note.htmlSet, status_errors: statusErrors
  }, extra || {});
}

const scenarios = {
  async load() { await boot(); return out(); },
  async find() {
    await boot();
    type('ct1'); await advance(299);
    const before_pause = requests.length;
    await advance(1);
    return out({ before_pause });
  },
  async burst() {
    await boot();
    for (const t of ['a', 'ac', 'acc', 'ct11']) { type(t); await advance(100); }
    await advance(300);
    return out();
  },
  async findmore() {
    await boot();
    await typeAndPause('acct');
    clickButton(moreButton()); await settle();
    return out();
  },
  async clear() {
    await boot();
    await typeAndPause('ct1');
    await typeAndPause('');
    return out();
  },
  async nomatch() { await boot(); await typeAndPause('<b>x'); return out(); },

  // A1: a find is in flight for the new text; the old button must ask for nothing
  async a1() {
    await boot();
    await typeAndPause('acct');                 // 120+ matches: a cursor, a button
    const btn = moreButton();
    const had_button = !!btn && btn.textContent === 'Show more accounts';
    hold = true;
    await typeAndPause('ct1');                  // the find for the new text is held
    const more_display_in_flight = document.getElementById('users-more').style.display;
    const requests_before_stale_click = reqCount();
    clickButton(btn); await settle();           // the button of the first text, clicked during the flight
    const requests_after_stale_click = reqCount();
    for (const id of heldIds(() => true)) await release(id);
    hold = false;
    return out({ had_button, more_display_in_flight, requests_before_stale_click, requests_after_stale_click });
  },

  // A2: a "Show more" answer in flight when the text changes
  async a2() {
    await boot();
    await typeAndPause('acct');
    hold = true;
    clickButton(moreButton()); await settle();  // Show more for 'acct': held
    const moreId = heldIds(b => !!b.cursor)[0];
    await typeAndPause('ct1');                  // the text changes: the find for 'ct1' is held
    const findId = heldIds(b => b.find === 'ct1')[0];
    await release(findId);                      // the new answer first
    const drawn_after_new = drawn();
    await release(moreId);                      // then the old text's "Show more" answer
    hold = false;
    return out({ had_cursor_request: moreId !== undefined, drawn_after_new });
  },
  // A2, narrowly: the "Show more" answer arrives in the gap between the text changing (the
  // pause is over) and the new find being sent (the page's other two reads are still out)
  async a2timer() {
    await boot();
    await typeAndPause('acct');
    hold = true;
    clickButton(moreButton()); await settle();
    const moreId = heldIds(b => !!b.cursor)[0];
    holdAux = true;
    type('ct1'); await advance(300);           // the pause is over; no find has been sent yet
    const sent_before_release = requests.filter(r => r.find === 'ct1').length;
    await release(moreId);                     // the old text's answer, now
    const drawn_in_gap = drawn();
    holdAux = false;
    await releaseAux();                        // the page's reads finish; its find goes out
    for (const id of heldIds(b => b.find === 'ct1')) await release(id);
    hold = false;
    return out({ sent_before_release, drawn_in_gap });
  },
  async overtaken() {
    await boot();
    hold = true;
    await typeAndPause('ct1');
    await typeAndPause('ct11');
    const first = heldIds(b => b.find === 'ct1')[0], second = heldIds(b => b.find === 'ct11')[0];
    await release(second);
    const drawn_after_second = drawn();
    await release(first);
    hold = false;
    return out({ drawn_after_second });
  },

  // A3: a ?user= answer after a reload is dropped; the reload asks again
  async a3() {
    hold = true;
    await boot('?user=acct110');
    await release(heldIds(b => b.action === 'users-page' && !b.user)[0]);       // the first load
    const pin1 = heldIds(b => b.user === 'acct110')[0];                           // the ask for the account
    ctx('loadUsers();'); await settle();                                          // a reload
    const reload = heldIds(b => !b.user)[0];
    await release(pin1);                                                          // answered after the reload was made
    const drawn_after_stale = drawn();
    await release(reload);
    const pin2 = heldIds(b => b.user === 'acct110')[0];
    if (pin2 !== undefined) await release(pin2);
    hold = false;
    return out({ drawn_after_stale });
  },

  // A4: with a text in the box the account is neither asked for nor pinned
  async a4() {
    await boot('?user=acct110');
    const asksBefore = requests.filter(r => r.user).length;
    await typeAndPause('ct0');
    const user_asks_while_text = requests.filter(r => r.user).length - asksBefore;
    const drawn_while_text = drawn();
    const note_while_text = document.getElementById('user-focus-note')._text;
    await typeAndPause('');
    return out({ user_asks_while_text, drawn_while_text, note_while_text });
  },

  // A5: a failed find leaves no rows of the older text
  async a5() {
    await boot();
    const drawn_before = drawn();
    failNext = true;
    await typeAndPause('ct1');
    const o = out({ drawn_before });
    // a reload that fails for the text already drawn keeps its rows: first draw ct1 again, then fail a reload
    await typeAndPause('');
    failNext = true;
    ctx('loadUsers();'); await settle();
    o.drawn_after_reload_fail = drawn();
    return o;
  },

  // A6
  async a6() { await boot('?user=%E0%A4%A'); return out(); },

  async deeplink_far() { await boot('?user=acct110'); return out(); },
  async deeplink_near() { await boot('?user=acct007'); return out(); },
  async deeplink_none() { await boot('?user=nobody'); return out(); },
  async deeplink_markup() { await boot('?user=%3Cscript%3Ex'); return out(); },
  async blind() { blind = true; await boot('?user=odd%22name'); return out(); },
  async escname() { await boot('?user=odd%22name'); return out({ css_escape_called: cssEscapeCalled }); },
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

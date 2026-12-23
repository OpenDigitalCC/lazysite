#!/usr/bin/perl
# SM1637: the Users page script asks the server for a text and for one account.
#
# starter/manager/users.md is run in node against a stand-in for the browser's document and for
# the manager API (a fake fetch that answers users-page the way the tool does: a page, `find`
# filtering by substring, `user` one row), and every request the page makes is recorded. No
# other test runs this page's script (t/lint/104 only parses it).
#
#   * typing in "Find an account" asks the server (`find`, after a pause), shows the matches
#     and no others (including accounts that were never loaded), pages within them with the
#     cursor AND the text, and clearing the box asks for the ordinary list again
#   * /manager/users?user=NAME for an account beyond the loaded part asks for it by name (`user`),
#     once, with no page after page, draws it and opens it
#   * a name that is not shown gives one plain line, the list as usual, and no second ask;
#     the name is put in as text, never as markup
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

sub scenario {
    my ( $name, %arg ) = @_;
    my $r = run_child( [ $node, $harness, $page, $name, encode_json( \%arg ) ], stderr => 'inherit' );
    my $o = eval { decode_json( $r->{out} // '' ) };
    return ref $o eq 'HASH' ? $o : { error => "no answer: $r->{out}" };
}

sub asks { my ($o) = @_; return [ grep { ( $_->{action} // '' ) eq 'users-page' } @{ $o->{requests} } ] }

subtest 'the page loads as before: one page, no find, no user' => sub {
    my $o = scenario('load');
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 1, 'one users-page request' );
    is( $a->[0]{limit}, 50, 'a page of 50' );
    ok( !exists $a->[0]{find} && !exists $a->[0]{user} && !exists $a->[0]{cursor}, 'no find, user or cursor' );
    is( $o->{shown}, 50, '50 accounts drawn' );
    ok( $o->{findBox}, 'the find box is on the page' );
    like( $o->{findLabel}, qr/Find an account/, 'and says what it is' );
};

subtest 'the find box asks the server and shows the matches' => sub {
    my $o = scenario( 'find', text => 'ct1' );
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 2, 'the first load, and one request for the text typed' );
    is( $a->[1]{find}, 'ct1', 'the text is sent as find' );
    ok( !exists $a->[1]{cursor}, 'from the start of the matches' );
    is_deeply( $o->{drawn}, [ map { sprintf 'acct%03d', $_ } 100 .. 120 ], 'the matches are drawn, accounts that were never loaded among them' );
    ok( !( grep { $_ eq 'acct001' } @{ $o->{drawn} } ), 'and no other' );
};

subtest 'typing quickly asks once, for the last text' => sub {
    my $o = scenario( 'burst', texts => [ 'a', 'ac', 'acc', 'ct11' ] );
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 2, 'the first load and one request' );
    is( $a->[1]{find}, 'ct11', 'the last text' );
    is( scalar @{ $o->{drawn} }, 10, 'its ten matches drawn (acct110 to acct119)' );
};

subtest '"Show more accounts" pages within the matches' => sub {
    my $o = scenario( 'findmore', text => 'acct' );
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 3, 'load, find, and one page more' );
    is( $a->[1]{find}, 'acct', 'the find' );
    is( $a->[2]{find}, 'acct', 'the page more carries the same find' );
    like( $a->[2]{cursor}, qr/./, 'and the cursor of the matches' );
    is( $o->{shown}, 100, 'two pages of matches drawn' );
};

subtest 'clearing the box returns to the ordinary list' => sub {
    my $o = scenario( 'clear', text => 'ct1' );
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 3, 'load, find, clear' );
    ok( !exists $a->[2]{find}, 'the last request has no find' );
    is( $o->{shown}, 50, 'the ordinary first page is drawn' );
    ok( ( grep { $_ eq 'acct001' } @{ $o->{drawn} } ), 'from the start of the list' );
};

subtest 'no matches: one plain line, the name as text' => sub {
    my $o = scenario( 'find', text => '<b>x' );
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    is_deeply( $o->{drawn}, [], 'nothing drawn' );
    like( $o->{listHtml}, qr/No account name contains/, 'a plain line' );
    unlike( $o->{listHtml}, qr/<b>x/, 'the text is escaped, not markup' );
    like( $o->{listHtml}, qr/&lt;b&gt;x/, '... as the page escapes everywhere' );
};

subtest '?user= for an account beyond the loaded part asks for it by name' => sub {
    my $o = scenario( 'deeplink', search => '?user=acct110' );
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 2, 'the first load, and one request for the account' );
    is( $a->[1]{user}, 'acct110', 'asked by name' );
    ok( !exists $a->[1]{cursor} && !exists $a->[1]{limit}, 'with no paging' );
    ok( !( grep { exists $_->{cursor} } @$a ), 'no page after page' );
    is( $o->{drawn}[0], 'acct110', 'the account is at the top of the list' );
    is( scalar @{ $o->{drawn} }, 51, 'above the 50 loaded' );
    is_deeply( $o->{opened}, ['acct110'], 'and its editor is opened, as a deep link does' );
    is( $o->{note}, '', 'no note' );
};

subtest '?user= for an account already loaded asks for nothing more' => sub {
    my $o = scenario( 'deeplink', search => '?user=acct007' );
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 1, 'only the first load' );
    is_deeply( $o->{opened}, ['acct007'], 'opened' );
};

subtest '?user= for an account that is not shown: one plain line, the list as usual' => sub {
    my $o = scenario( 'deeplink', search => '?user=nobody' );
    is( $o->{error}, undef, 'the script ran' ) or return diag( explain $o );
    my $a = asks($o);
    is( scalar @$a, 2, 'asked once' );
    is( $a->[1]{user}, 'nobody', 'by name' );
    like( $o->{note}, qr/^No such account is shown: nobody/, 'one plain line' );
    is( $o->{noteHtmlSet}, 0, 'set as text' );
    is( $o->{shown}, 50, 'the list is as usual' );
    is_deeply( $o->{opened}, [], 'nothing opened' );
    my $x = scenario( 'deeplink', search => '?user=%3Cscript%3Ex' );
    like( $x->{note}, qr/^No such account is shown: <script>x/, 'a name with markup is carried as text' );
    is( $x->{noteHtmlSet}, 0, '... never through innerHTML' );
};

done_testing;

__DATA__
'use strict';
const fs = require('fs'), vm = require('vm');
const [, , pagePath, scenarioName, argJson] = process.argv;
const arg = JSON.parse(argJson || '{}');
const src = fs.readFileSync(pagePath, 'utf8');
let js = '', m; const re = /<script(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/g;
while ((m = re.exec(src))) { if (m[1].length > js.length) js = m[1]; }

const N = 120;
const names = []; for (let i = 1; i <= N; i++) names.push('acct' + String(i).padStart(3, '0'));
const requests = [];
function row(u) { return { user: u, settings: { email: u + '@example.org' }, roles: [] }; }
function usersPage(b) {
  requests.push(b);
  let list = names;
  if (b.user) return { ok: true, me: 'boss', groups: {}, users: names.includes(b.user) ? [row(b.user)] : [] };
  if (b.find) list = names.filter(n => n.toLowerCase().includes(String(b.find).toLowerCase()));
  const from = b.cursor ? parseInt(String(b.cursor).replace(/^c/, ''), 10) : 0;
  const to = Math.min(list.length, from + (b.limit || 50));
  const out = { ok: true, me: 'boss', groups: {}, users: list.slice(from, to).map(row), limit: b.limit, total: list.length };
  if (to < list.length) out.next_cursor = 'c' + to;
  return out;
}

const els = {};
function mkEl(id) {
  const e = { id, innerHTML: '', _text: '', style: {}, value: '', children: [], listeners: {}, className: '', htmlSet: 0,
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
    const m = /\[data-user="(.*)"\]$/.exec(sel);
    if (!m) return null;
    const html = document.getElementById('user-list').innerHTML;
    const esc = m[1].replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;');
    return html.includes('data-user="' + esc + '"') ? mkEl('row') : null;
  },
  querySelectorAll() { return []; },
  addEventListener() {}, body: mkEl('body'), title: ''
};
const location = { search: arg.search || '', pathname: '/manager/users', href: '' };
function fetchStub(url, opts) {
  let body = null;
  if (url.indexOf('action=users') !== -1 && opts && opts.body) body = usersPage(JSON.parse(opts.body));
  else if (url.indexOf('channel-services') !== -1) body = { ok: true, services: {}, labels: {} };
  else if (url.indexOf('recent-changes') !== -1) body = { ok: true, changes: {} };
  else body = { ok: true };
  return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(body) });
}
const win = { mgJson: r => r.json(), CSS: undefined, addEventListener() {}, location };
const sandbox = {
  document, location, window: win, fetch: fetchStub, history: { replaceState() {} },
  setTimeout, clearTimeout, console, navigator: {}, Promise, JSON, Object, Array, String, Number, Math, Date, RegExp,
  encodeURIComponent, decodeURIComponent, parseInt, isNaN, Error, alert() {}, confirm() { return true; },
  mgToast() {}, mgGroupLabel: g => g, localStorage: { getItem() { return null; }, setItem() {} }
};
sandbox.globalThis = sandbox;
vm.createContext(sandbox);

const sleep = ms => new Promise(r => setTimeout(r, ms));
const opened = [];
function drawn() {
  const html = document.getElementById('user-list').innerHTML;
  const out = []; const re = /data-user="([^"]*)"/g; let m;
  while ((m = re.exec(html))) { if (!out.includes(m[1])) out.push(m[1]); }
  return out;
}
function type(text) {
  const box = document.getElementById('user-find');
  box.value = text;
  (box.listeners.input || []).forEach(f => f({ target: box }));
}
async function main() {
  vm.runInContext(js, sandbox, { filename: 'users.md' });
  sandbox.__opened = opened;
  vm.runInContext('configureUser = function(u) { __opened.push(u); };', sandbox);
  await sleep(150);
  if (scenarioName === 'find') { type(arg.text); await sleep(700); }
  if (scenarioName === 'burst') { for (const t of arg.texts) { type(t); await sleep(40); } await sleep(700); }
  if (scenarioName === 'findmore') {
    type(arg.text); await sleep(700);
    vm.runInContext('loadUsers(usersNext)', sandbox); await sleep(300);
  }
  if (scenarioName === 'clear') { type(arg.text); await sleep(700); type(''); await sleep(700); }
  if (scenarioName === 'deeplink') {
    // the page opens the account on the render that follows the first load; the deep link
    // is read from location.search by focusUserFromUrl
    await sleep(500);
  }
  const d = drawn();
  const note = document.getElementById('user-focus-note');
  const more = document.getElementById('users-more');
  process.stdout.write(JSON.stringify({
    requests, drawn: d, shown: d.length, opened,
    findBox: !!els['user-find'], findLabel: (src.match(/<label for="user-find">([^<]*)</) || [])[1] || '',
    listHtml: document.getElementById('user-list').innerHTML,
    note: note._text, noteHtmlSet: note.htmlSet,
    moreNote: more.children.length ? String(more.children[0]._text) : ''
  }));
  process.exit(0);
}
main().catch(e => { process.stdout.write(JSON.stringify({ error: String(e && e.stack || e), requests })); process.exit(0); });

#!/usr/bin/perl
# SM1597: THE SINGLE-SUBMISSION PAGE DELETES, THROUGH THE LIST'S OWN ENDPOINT.
#
# /manager/submission showed one row and offered no Delete; the operator who
# followed a spam notice had to go back to the list and find the row again. The
# page now carries a Delete that calls form-submission-delete - the action the
# list's row button calls - behind the same mgConfirm, with the manager's CSRF
# token (the layout's fetch wrapper) and the cookie door's own capability check.
#
# WHAT THIS PINS
#   - the rendered page offers Delete to an account holding manage_forms with
#     read_submissions, and not to one holding read_submissions alone;
#   - the button's code: absent without the capability, present with it, asks
#     the list's question (danger), posts the list's request to the list's
#     action, does nothing when the question is declined, shows the server's
#     error and leaves the page when the delete fails, and on success says so
#     and goes to the form's list;
#   - the endpoint behind it: a forged or missing token is refused, an account
#     without the right is refused, each leaves the row in place; an account
#     with the right deletes it, the row is gone from the store and a delete is
#     audited.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib", "$FindBin::Bin/../../../lib";
use JSON::PP    qw(encode_json decode_json);
use Digest::SHA qw(hmac_sha256_hex);
use File::Path  qw(make_path);
use File::Temp  ();
use TestHelper  qw(repo_root site_tempdir setup_test_site run_processor
    add_account grant_caps run_child);
use PageScript  qw(page_source extract_function);
use Lazysite::Handlers ();

my $root = repo_root();
my $mapi = "$root/lazysite-manager-api.pl";
my $page = "$root/starter/manager/submission.md";
for my $f ( $mapi, $page ) {
    TestHelper::cannot_run( 'a file the repository ships is missing: ' . $f ) unless -f $f;
}
chomp( my $node = `sh -c 'command -v node || command -v nodejs' 2>/dev/null` );
TestHelper::cannot_run('node is not installed: the page code cannot be driven') unless length $node && -x $node;

my $SECRET = 'c' x 64;
my $STORE  = 'lazysite/forms/submissions/contact.jsonl';

sub spit  { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { my ( $p ) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t }

my $d = site_tempdir();
setup_test_site($d);
make_path( "$d/lazysite/auth", "$d/lazysite/forms/submissions", "$d/lazysite/logs", "$d/manager" );
spit( "$d/lazysite/lazysite.conf", "site_name: T\nmanager: enabled\n" );
spit( "$d/lazysite/auth/.secret",  $SECRET );
spit( "$d/manager/submission.md", slurp($page) );    # the page's own `auth: manager` stays

# Two accounts: the one the list's delete admits (manage_forms with
# read_submissions, the cookie door's rule for form-submission-delete) and one
# that may read submissions and nothing more.
add_account( $d, 'ops' );
add_account( $d, 'reader' );
add_account( $d, 'definer' );
my $g_ops    = grant_caps( $d, 'ops',    'ui', 'manage_forms', 'read_submissions' );
my $g_reader = grant_caps( $d, 'reader', 'ui', 'read_submissions' );
my $g_definer = grant_caps( $d, 'definer', 'ui', 'manage_forms' );    # defines forms, reads no submissions

# ---- 1. what the rendered page offers ---------------------------------------
sub render_as {
    my ( $user, $group ) = @_;
    return run_processor( $d, '/manager/submission',
        HTTP_X_REMOTE_USER    => $user,
        HTTP_X_REMOTE_GROUPS  => $group,
        LAZYSITE_AUTH_TRUSTED => 1,
    );
}
like( render_as( 'ops', $g_ops ), qr/id="sub-actions" data-can-delete="1"/,
    'the page offers Delete to an account holding manage_forms with read_submissions' );
like( render_as( 'reader', $g_reader ), qr/id="sub-actions" data-can-delete="0"/,
    'and does not offer it to an account holding read_submissions alone' );
like( render_as( 'definer', $g_definer ), qr/id="sub-actions" data-can-delete="0"/,
    'nor to an account holding manage_forms without read_submissions' );

# ---- 2. the button's code ----------------------------------------------------
my $src = page_source($page);
my $fns = join "\n", map { extract_function( $src, $_, 'submission.md' ) }
    qw(node show showStatus render deleteSubmission);

my $dom = <<'JS';
function El(tag) {
  this.tag = tag; this.className = ''; this.children = []; this.href = ''; this.attrs = {};
  this.handlers = {}; this._text = '';
}
Object.defineProperty(El.prototype, 'textContent', {
  get: function () { return this._text; },
  set: function (v) { this._text = String(v); this.children = []; }
});
El.prototype.appendChild = function (c) { this.children.push(c); return c; };
El.prototype.setAttribute = function (k, v) { this.attrs[k] = String(v); };
El.prototype.addEventListener = function (e, f) { this.handlers[e] = f; };
var els = { 'sub-title': new El('span'), 'sub-body': new El('div'), 'sub-actions': new El('div'), status: new El('div') };
var document = {
  getElementById: function (id) { return els[id]; },
  createElement: function (t) { return new El(t); }
};
var API = '/api', subFile = 'lazysite/forms/submissions/contact.jsonl', subId = 'aaaaaaaaaaaaaaaa';
var ASKED = [], POSTS = [], WARNED = [], GONE = [];
var CONFIRM_ANSWER = true, REPLY = { ok: true };
function mgConfirm(msg, o) { ASKED.push({ msg: msg, danger: !!(o && o.danger), ok: o && o.ok });
  return { then: function (f) { f(CONFIRM_ANSWER); } }; }
function mgShowWarning(m) { WARNED.push(String(m)); }
var location = { assign: function (u) { GONE.push(u); } };
function setTimeout(f) { f(); }
var fetch = function (url, o) {
  POSTS.push({ url: url, method: o && o.method, body: o && o.body, ctype: o && o.headers && o.headers['Content-Type'] });
  return Promise.resolve(mgFakeResp(REPLY));
};
function tick() { return new Promise(function (r) { setImmediate(r); }); }
function out(o) { console.log(JSON.stringify(o)); }
var DATA = { file: 'lazysite/forms/submissions/contact.jsonl', fields: ['name'], record: { _form: 'contact', name: 'x' } };
function reset() { els['sub-actions'] = new El('div'); els['sub-body'] = new El('div'); ASKED = []; POSTS = []; WARNED = []; GONE = []; }
function actions() { return els['sub-actions'].children.map(function (c) { return { tag: c.tag, cls: c.className, text: c.textContent, attrs: c.attrs }; }); }
JS

my $drive = <<'JS';
(async function () {
var R = {};
CAN_DELETE = false; reset(); render(DATA);
R.without = actions();
CAN_DELETE = true; reset(); render(DATA);
R.with = actions();
var btn = els['sub-actions'].children[1];

CONFIRM_ANSWER = false; reset(); render(DATA); btn = els['sub-actions'].children[1]; btn.handlers.click();
R.declined = { asked: ASKED, posts: POSTS.length, gone: GONE.length };

CONFIRM_ANSWER = true; REPLY = { ok: false, error: 'Row not found' };
reset(); render(DATA); btn = els['sub-actions'].children[1];
var before = els['sub-body'].children.length;
btn.handlers.click();
for (var i = 0; i < 6; i++) await tick();
R.failed = { warned: WARNED, gone: GONE.length, bodyKept: els['sub-body'].children.length === before,
             buttons: els['sub-actions'].children.length };

REPLY = { ok: true };
reset(); render(DATA); btn = els['sub-actions'].children[1];
btn.handlers.click();
for (var j = 0; j < 6; j++) await tick();
R.done = { asked: ASKED, posts: POSTS, gone: GONE, body: els['sub-body'].textContent || els['sub-body'].children.map(function (c) { return c.textContent; }).join(''),
           status: els['status'].textContent, buttons: els['sub-actions'].children.length };
out(R);
})();
JS

my $dir = File::Temp->newdir;
spit( "$dir/t.js", $dom . "\n" . PageScript::layout_js('mgJson') . PageScript::fake_response_js() . "\n" . $fns . "\nvar CAN_DELETE = false;\n" . $drive );
my $raw = `\Q$node\E \Q$dir/t.js\E 2>&1`;
my $r   = eval { decode_json($raw) };
ok( $r, 'the page code runs in node' ) or diag $raw;
$r ||= {};

is( scalar @{ $r->{without} || [] }, 1, 'without the capability the toolbar holds the link to the list and no Delete' );
my @w = @{ $r->{with} || [] };
is( scalar @w, 2, 'with it the toolbar holds the link and one more control' );
is( $w[1]{tag}, 'button', 'a button' );
is( $w[1]{text}, 'Delete', 'which says Delete' );
like( $w[1]{cls}, qr/\bmg-btn-danger\b/, 'in the manager\'s danger class' );
is( $w[1]{attrs}{'data-impact'}, 'destroy', 'declared as destroying, as the other manager pages declare it' );
like( $w[1]{attrs}{'aria-label'} // '', qr/Delete this submission from "contact"/, 'with an accessible label that names the form' );

is( $r->{declined}{posts}, 0, 'declining the question sends nothing' );
is( $r->{declined}{gone},  0, '...and leaves the page' );
my $ask = ${ $r->{declined}{asked} || [] }[0] || {};
is( $ask->{msg}, 'Delete this submission? It is permanently removed from "contact".',
    'the question is the list\'s, naming the form' );
ok( $ask->{danger}, '...asked as a danger confirmation' );
is( $ask->{ok}, 'Delete', '...whose button says Delete' );

is_deeply( $r->{failed}{warned}, ['Row not found'], 'a failed delete shows the server\'s error' );
is( $r->{failed}{gone}, 0, '...and does not leave the page' );
ok( $r->{failed}{bodyKept}, '...which keeps showing the submission' );
is( $r->{failed}{buttons}, 2, '...and its buttons' );

my $post = ${ $r->{done}{posts} || [] }[0] || {};
is( $post->{url}, '/api?action=form-submission-delete', 'a confirmed delete calls the list\'s action' );
is( $post->{method}, 'POST', 'by POST' );
is( $post->{ctype}, 'application/json', 'as JSON' );
is_deeply( decode_json( $post->{body} // '{}' ),
    { file => 'lazysite/forms/submissions/contact.jsonl', id => 'aaaaaaaaaaaaaaaa' },
    'carrying the page\'s own store and row' );
like( $r->{done}{body}, qr/Submission deleted/, 'afterwards the page says so' );
is( $r->{done}{status}, 'Submission deleted.', '...in the status line too' );
is( $r->{done}{buttons}, 0, '...and offers no Delete for a row that is gone' );
is_deeply( $r->{done}{gone}, ['/manager/submissions?store=%2Flazysite%2Fforms%2Fsubmissions%2F'],
    '...and goes to the form\'s list' );

# ---- 2b. the whole page, as rendered, loaded from its own address ------------
# The rendered script runs unchanged against a recording DOM: the address gives
# the store and the row, the page reads them (the IIFE), and the button posts
# what the page read. A second click while the request is in flight sends
# nothing; a failure gives the button back.
{
    my $html = render_as( 'ops', $g_ops );
    my ($script) = grep { /var CAN_DELETE/ } $html =~ m{<script>(.*?)</script>}gs;
    ok( defined $script, 'the rendered page carries its script' ) or diag substr( $html, 0, 600 );
    my ($flag) = $html =~ /data-can-delete="(\d)"/;
    my $prelude = <<'JS';
function El(tag) { this.tag = tag; this.className = ''; this.children = []; this.href = ''; this.attrs = {}; this.handlers = {}; this._text = ''; this.disabled = false; }
Object.defineProperty(El.prototype, 'textContent', {
  get: function () { return this._text; },
  set: function (v) { this._text = String(v); this.children = []; }
});
El.prototype.appendChild = function (c) { this.children.push(c); return c; };
El.prototype.setAttribute = function (k, v) { this.attrs[k] = String(v); };
El.prototype.getAttribute = function (k) { return this.attrs[k] === undefined ? null : this.attrs[k]; };
El.prototype.addEventListener = function (e, f) { this.handlers[e] = f; };
var els = { 'sub-title': new El('span'), 'sub-body': new El('div'), 'sub-actions': new El('div'), status: new El('div') };
var document = { getElementById: function (id) { return els[id]; }, createElement: function (t) { return new El(t); } };
els['sub-actions'].attrs['data-can-delete'] = SERVER_FLAG;
var PAGE_FILE = 'lazysite/forms/submissions/contact.jsonl', PAGE_ID = 'bbbbbbbbbbbbbbbb';
var location = { search: '?file=' + encodeURIComponent(PAGE_FILE) + '&id=' + PAGE_ID, assign: function (u) { GONE.push(u); } };
var GONE = [], POSTS = [], WARNED = [], RESOLVE = null;
function setTimeout(f) { f(); }
function mgConfirm() { return Promise.resolve(true); }
function mgShowWarning(m) { WARNED.push(String(m)); }
var fetch = function (url, o) {
  if (o && o.method === 'POST') {
    POSTS.push({ url: url, body: o.body });
    return new Promise(function (res) { RESOLVE = res; });
  }
  return Promise.resolve(mgFakeResp(
    { ok: true, file: PAGE_FILE, fields: ['name'], record: { _form: 'contact', name: 'x' } }));
};
function tick() { return new Promise(function (r) { setImmediate(r); }); }
function reply(v) { RESOLVE(mgFakeResp(v)); }
JS
    my $driver = <<'JS';
(async function () {
  var R = {};
  for (var i = 0; i < 6; i++) await tick();
  var kids = els['sub-actions'].children;
  R.buttons = kids.length;
  var btn = kids[1];
  btn.handlers.click(); await tick(); await tick();
  R.afterFirst = { posts: POSTS.length, disabled: btn.disabled };
  btn.handlers.click(); btn.handlers.click(); await tick();
  R.afterMore = { posts: POSTS.length };
  reply({ ok: false, error: 'Row not found' });
  for (var j = 0; j < 6; j++) await tick();
  R.failed = { disabled: btn.disabled, warned: WARNED, gone: GONE.length };
  btn.handlers.click(); await tick(); await tick();
  R.retry = { posts: POSTS.length };
  reply({ ok: true });
  for (var k = 0; k < 6; k++) await tick();
  R.done = { posts: POSTS.map(function (p) { return { url: p.url, body: JSON.parse(p.body) }; }), gone: GONE };
  console.log(JSON.stringify(R));
})();
JS
    spit( "$dir/page.js", "var SERVER_FLAG = '" . ( $flag // '' ) . "';\n" . PageScript::layout_js('mgJson') . PageScript::fake_response_js() . $prelude . "\n" . ( $script // '' ) . "\n" . $driver );
    my $pr = `\Q$node\E \Q$dir/page.js\E 2>&1`;
    my $pj = eval { decode_json($pr) };
    ok( $pj, 'the rendered page runs in node' ) or diag $pr;
    $pj ||= {};
    is( $pj->{buttons}, 2, 'the page loaded from its address shows the link and Delete' );
    is_deeply( $pj->{afterFirst}, { posts => 1, disabled => JSON::PP::true }, 'a confirmed delete sends one request and disables the button' );
    is( $pj->{afterMore}{posts}, 1, 'further clicks while it is in flight send no second request' );
    ok( !$pj->{failed}{disabled}, 'a failed delete gives the button back' );
    is_deeply( $pj->{failed}{warned}, ['Row not found'], '...and shows the server\'s error' );
    is( $pj->{failed}{gone}, 0, '...without leaving the page' );
    is( $pj->{retry}{posts}, 2, 'and it can be tried again' );
    my $p0 = ${ $pj->{done}{posts} || [] }[0] || {};
    is( $p0->{url}, '/cgi-bin/lazysite-manager-api.pl?action=form-submission-delete', 'the request goes to the list\'s action' );
    is_deeply( $p0->{body}, { file => 'lazysite/forms/submissions/contact.jsonl', id => 'bbbbbbbbbbbbbbbb' },
        'with the store and row the page read from its own address' );
    is_deeply( $pj->{done}{gone}, ['/manager/submissions?store=%2Flazysite%2Fforms%2Fsubmissions%2F'], 'and afterwards goes to the form\'s list' );
}

# ---- 3. the endpoint behind the button --------------------------------------
my @IDS;
{
    my @lines = map { encode_json( { _form => 'contact', name => $_, _submitted => '2026-12-20T10:00:00Z' } ) . "\n" } qw(alpha bravo);
    spit( "$d/$STORE", join '', @lines );
    @IDS = map { my $l = $_; $l =~ s/\s+\z//; Lazysite::Handlers::submission_row_id($l) } @lines;
}
sub token_for { my ($user) = @_; return hmac_sha256_hex( "csrf:$user:" . int( time() / 3600 ), $SECRET ) }
my $ERR = File::Temp::tempdir( CLEANUP => 1 ) . '/stderr';

sub delete_as {
    my ( $user, $group, $id, %o ) = @_;
    my $body = encode_json( { file => $STORE, id => $id } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_AUTHORIZATION HTTP_X_CSRF_TOKEN HTTP_COOKIE)};
    $ENV{DOCUMENT_ROOT}         = $d;
    $ENV{REQUEST_METHOD}        = 'POST';
    $ENV{QUERY_STRING}          = 'action=form-submission-delete';
    $ENV{CONTENT_LENGTH}        = length $body;
    $ENV{HTTP_X_REMOTE_USER}    = $user;
    $ENV{HTTP_X_REMOTE_GROUPS}  = $group;
    $ENV{LAZYSITE_AUTH_TRUSTED} = 1;
    $ENV{HTTP_X_CSRF_TOKEN}     = $o{token} if defined $o{token};
    open my $err, '>', $ERR or die $!;
    my $out = run_child( [ $^X, $mapi ], stdin => $body, stderr => $err )->{out};
    close $err;
    my ($status) = $out =~ /^Status:\s*(\d+)/m;
    my ($jb)     = $out =~ /\r?\n\r?\n(.*)/s;
    return ( $status // 200, eval { decode_json( $jb // '' ) } // {} );
}
sub rows_left { return scalar grep {/\S/} split /\n/, slurp("$d/$STORE") }

my ( $st, $res ) = delete_as( 'ops', $g_ops, $IDS[0] );
is( $st, 403, 'a delete with no token is refused' );
is( $res->{error} // '', 'Invalid or missing CSRF token', '...as a CSRF refusal' );
is( rows_left(), 2, '...and the row is still stored' );

( $st, $res ) = delete_as( 'ops', $g_ops, $IDS[0], token => 'ab' x 32 );
is( $st, 403, 'a forged token is refused' );
is( $res->{error} // '', 'Invalid or missing CSRF token', '...as a CSRF refusal' );
is( rows_left(), 2, '...and the row is still stored' );

( $st, $res ) = delete_as( 'reader', $g_reader, $IDS[0], token => token_for('reader') );
ok( $st >= 400 && !$res->{ok}, 'an account without manage_forms is refused with a good token' ) or diag explain [ $st, $res ];
like( $res->{error} // '', qr/manage_forms|permission|capabilit|not permitted/i, '...in words that name the missing right' );
is( rows_left(), 2, '...and the row is still stored' );

( $st, $res ) = delete_as( 'definer', $g_definer, $IDS[0], token => token_for('definer') );
ok( $st >= 400 && !$res->{ok}, 'an account with manage_forms and no read_submissions is refused with a good token' ) or diag explain [ $st, $res ];
is( rows_left(), 2, '...and the row is still stored' );

( $st, $res ) = delete_as( 'ops', $g_ops, $IDS[0], token => token_for('ops') );
is( $st, 200, 'an account with the right, and a good token, is answered' ) or diag explain [ $st, $res ];
ok( $res->{ok}, '...and the delete is accepted' ) or diag explain $res;
is( rows_left(), 1, 'the store has one row fewer' );
my $store = slurp("$d/$STORE");
unlike( $store, qr/alpha/, '...the deleted row is gone' );
like( $store, qr/bravo/, '...and the other is not' );
like( slurp("$d/lazysite/logs/audit.log"), qr/\| ops \| form-submission-delete \|/, '...and the delete is audited as the list\'s is' );

( $st, $res ) = delete_as( 'ops', $g_ops, $IDS[0], token => token_for('ops') );
ok( !$res->{ok}, 'deleting it again says it is not there' );

done_testing();

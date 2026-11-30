#!/usr/bin/perl
# n918 (SM1525 R2, ruling 312): THE BACKUPS PAGE DOWNLOADS A SITE PACKAGE WITH
# THE PACKAGE'S OWN ACTION.
#
# The package rows offered Download, but the link called backup-download - the
# full-system action, which needs Site settings (manage_config) and refuses a
# package's name. A manager holding Domains & site packages could create,
# inspect, apply and delete a package and not download it, and a refusal
# replaced the page with the server's JSON. Driven through the page's own
# JavaScript in node:
#
#   - a package row's Download is the page's downloadPackage, with the package's
#     name, and a full-system row's is still backup-download;
#   - downloadPackage asks site-backup-download, by the package's name, and
#     saves what comes back under that name;
#   - a refusal, whether the answer is JSON with a status or JSON with a 200, is
#     shown in the server's words and nothing is saved;
#   - an answer that is not JSON and not a file is named by its status.
#
# Against main downloadPackage does not exist and the row calls backup-download.
use strict;
use warnings;
use Test::More;
use File::Temp ();
use JSON::PP   ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root run_child);
use PageScript ();

my $root = repo_root();
my ($node) = grep { -x } map { "$_/node" } split /:/, $ENV{PATH} // '';
($node) = grep { -x } map { "$_/nodejs" } split /:/, $ENV{PATH} // '' unless $node;
plan skip_all => 'node not installed' unless $node;

my $page = PageScript::page_source("$root/starter/manager/backups.md");
my $fns  = join "\n", map { PageScript::extract_function( $page, $_ ) }
    qw(escHtml fmtDate fmtSize pkgHost renderPackages renderBackups downloadPackage);

my $dom = <<'JS';
function El() { this.textContent = ''; this.innerHTML = ''; this.hidden = true; }
var els = { 'package-list': new El(), 'content-list': new El(), 'full-list': new El() };
var saved = [], clicks = 0, anchors = [];
var document = {
  getElementById: function (id) { return els[id] || null; },
  createElement: function () { var a = { click: function () { clicks++; anchors.push({ name: a.download, href: a.href }); } }; return a; },
  body: { appendChild: function () {}, removeChild: function () {} }
};
var URL = { createObjectURL: function (b) { return 'blob:' + b.tag; }, revokeObjectURL: function () {} };
var API = '/api', sent = [], toasts = [], reply;
function showStatus(m, e) { toasts.push([m, !!e]); }
function mgConfirm() { return Promise.resolve(true); }
function fetch(url, opt) { sent.push(url); return reply(); }
function answer(status, type, body, isJson) {
  reply = function () { return Promise.resolve({ ok: status >= 200 && status < 300, status: status,
    headers: { get: function () { return type; } },
    json: function () { return isJson ? Promise.resolve(JSON.parse(body)) : Promise.reject(new Error('not json')); },
    blob: function () { return Promise.resolve({ tag: body }); } }); };
}
function tick() { return new Promise(function (r) { setTimeout(r, 10); }); }
function out(o) { console.log(JSON.stringify(o)); }
JS

my $drive = <<'JS';
(async function () {
  var N = 'lazysite-site-shop.example-20261112T070000Z.tar.gz';
  renderPackages([{ name: N, size: 2048, mtime: 1794466800 }]);
  var pkgHtml = els['package-list'].innerHTML;
  renderBackups([{ name: 'lazysite-full-20261112T065507Z.tar.gz', size: 10, mtime: 1794466507 }], 'full-list', false);
  out({ step: 'rows', pkg: pkgHtml, full: els['full-list'].innerHTML });

  var btn = { disabled: false };
  answer(200, 'application/gzip', 'PKGBYTES', false);
  downloadPackage(N, btn);
  await tick();
  out({ step: 'ok', sent: sent.slice(), clicks: clicks, saved: anchors.slice(), toast: toasts[toasts.length - 1], disabled: btn.disabled });

  sent = []; clicks = 0; anchors = []; toasts = [];
  answer(403, 'application/json', JSON.stringify({ ok: 0, kind: 'forbidden', error: "Domain 'shop.example' is outside your assigned scope, so you cannot download its package." }), true);
  downloadPackage(N, btn);
  await tick();
  out({ step: 'refused', clicks: clicks, toast: toasts[toasts.length - 1], disabled: btn.disabled });

  toasts = [];
  answer(200, 'application/json', JSON.stringify({ ok: 0, error: 'Package not found' }), true);
  downloadPackage(N, btn);
  await tick();
  out({ step: 'json200', clicks: clicks, toast: toasts[toasts.length - 1] });

  toasts = [];
  answer(504, 'text/html', '<html>504</html>', false);
  downloadPackage(N, btn);
  await tick();
  out({ step: 'html', clicks: clicks, toast: toasts[toasts.length - 1], disabled: btn.disabled });
})();
JS

my $dir = File::Temp->newdir;
open my $fh, '>', "$dir/t.js" or die "t.js: $!";
print {$fh} $dom, $fns, "\n", $drive;
close $fh;
my $run   = run_child( [ $node, "$dir/t.js" ], stderr => 'merge' );
my @lines = split /\n/, $run->{out};
my %r     = map { my $o = eval { JSON::PP::decode_json($_) }; $o ? ( $o->{step} => $o ) : () } @lines;
diag "node said: @lines" unless keys %r == 5;

subtest 'a package row downloads as a package, a full-system row as before' => sub {
    my $s = $r{rows} or return fail('no result');
    like( $s->{pkg}, qr/downloadPackage\('lazysite-site-shop\.example-20261112T070000Z\.tar\.gz', this\)/,
        'the package row calls downloadPackage with the package name' );
    unlike( $s->{pkg}, qr/action=backup-download/, 'and no longer links the full-system action' );
    like( $s->{full}, qr/action=backup-download&name=lazysite-full-/, 'a full-system row still does' );
};

subtest 'the download asks site-backup-download by name and saves the file under it' => sub {
    my $s = $r{ok} or return fail('no result');
    is_deeply( $s->{sent}, ['/api?action=site-backup-download&name=lazysite-site-shop.example-20261112T070000Z.tar.gz'],
        'one call, with the right action and parameter' );
    is( $s->{clicks}, 1, 'one file saved' );
    is( $s->{saved}[0]{name}, 'lazysite-site-shop.example-20261112T070000Z.tar.gz', 'under the package\'s name' );
    is( $s->{saved}[0]{href}, 'blob:PKGBYTES', 'with what the server sent' );
    is_deeply( $s->{toast}, [ 'Downloaded lazysite-site-shop.example-20261112T070000Z.tar.gz.', JSON::PP::false ], 'and says so' );
    ok( !$s->{disabled}, 'the button is back at rest' );
};

subtest 'a refusal is shown in the server\'s words and nothing is saved' => sub {
    my $s = $r{refused} or return fail('no result');
    is( $s->{clicks}, 0, 'nothing saved' );
    is_deeply( $s->{toast},
        [ "Domain 'shop.example' is outside your assigned scope, so you cannot download its package.", JSON::PP::true ],
        'the refusal, word for word, as an error' );
    ok( !$s->{disabled}, 'the button is back at rest' );
    my $j = $r{json200} or return fail('no json200 result');
    is( $j->{clicks}, 0, 'a JSON answer with a 200 is a refusal too' );
    is_deeply( $j->{toast}, [ 'Package not found', JSON::PP::true ], 'shown as one' );
};

subtest 'an answer that is neither a file nor JSON is named by its status' => sub {
    my $s = $r{html} or return fail('no result');
    is( $s->{clicks}, 0, 'nothing saved' );
    is_deeply( $s->{toast},
        [ 'The download of lazysite-site-shop.example-20261112T070000Z.tar.gz failed (HTTP 504) and the server gave no reason.', JSON::PP::true ],
        'the status and the cause' );
    ok( !$s->{disabled}, 'the button is back at rest' );
};

done_testing();

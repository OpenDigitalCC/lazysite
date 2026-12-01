#!/usr/bin/perl
# SM1539 (ruling 351): WHEN THE REPLY TO AN UPLOAD IS NOT JSON, THE FILES PAGE SAYS SO.
#
# `uploadFiles` handed every reply to r.json(). A proxy in front of the engine that refuses an upload
# before the engine sees it (a 502, a 413) answers with an HTML page, and the editor was shown
# "Upload error: Unexpected token '<', "<!doctype "... is not valid JSON" - an error about the
# parser, not about the upload. Now a reply that is not JSON is shown as its HTTP status and
# "the upload was refused by the server (size limit?)"; a JSON reply (the engine's own too-large
# refusal, an ok) is read as before.
#
# The page's own script runs in node, with a fetch that answers what a proxy and the engine answer.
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

my $page = PageScript::page_source("$root/starter/manager/files.md");
my $fn   = PageScript::extract_function( $page, 'uploadFiles' );

my $dom = <<'JS';
var shown = [], API = '/api', currentDir = '/';
function showStatus(msg, bad) { shown.push({ msg: msg, bad: !!bad }); }
function mgShowWarning() {} function mgClearWarning() {}
function handleSkipped() { shown.push({ msg: 'SKIPPED', bad: false }); }
function loadDir() {}
var input = { value: 'x' };
var document = { getElementById: function () { return input; } };
function FormData() { this.append = function () {}; }
function reply(status, ct, body) {
  return { ok: status >= 200 && status < 300, status: status, statusText: '',
    headers: { get: function (h) { return /content-type/i.test(h) ? ct : null; } },
    json: function () { return Promise.resolve().then(function () { return JSON.parse(body); }); },
    text: function () { return Promise.resolve(body); } };
}
var answer;
function fetch() { return Promise.resolve(answer); }
function tick() { return new Promise(function (r) { setTimeout(r, 10); }); }
JS
my $drive = <<'JS';
var CASES = {
  proxy502: reply(502, 'text/html', '<!doctype html><h1>Internal Server Error</h1>'),
  proxy413: reply(413, 'text/html', '<html>413 Request Entity Too Large</html>'),
  ok200html: reply(200, 'text/html', '<!doctype html>'),
  engine413: reply(413, 'application/json; charset=utf-8',
    '{"ok":false,"kind":"too-large","error":"Upload exceeds limit of 10 MB. Raise manager_upload_max_mb to change it."}'),
  saved: reply(200, 'application/json', '{"ok":true,"saved":["a.txt"],"errors":[]}')
};
(async function () {
  for (var k in CASES) {
    shown = []; answer = CASES[k];
    uploadFiles([{ name: 'big.mp4' }]);
    await tick();
    console.log(JSON.stringify({ step: k, shown: shown }));
  }
})();
JS
my $dir = File::Temp->newdir;
open my $fh, '>', "$dir/t.js" or die "t.js: $!";
print {$fh} $dom, $fn, "\n", $drive;
close $fh;
my $run = run_child( [ $node, "$dir/t.js" ], stderr => 'merge' );
my %r   = map { my $o = eval { JSON::PP::decode_json($_) }; $o ? ( $o->{step} => $o->{shown} ) : () } split /\n/, $run->{out};
diag "node said: $run->{out}" unless keys %r == 5;

for my $case (qw(proxy502 proxy413 ok200html)) {
    my $m = ( $r{$case} // [] )->[0] // {};
    like( $m->{msg} // '', qr/the upload was refused by the server \(size limit\?\)/, "$case: the page says the server refused the upload" );
    unlike( $m->{msg} // '', qr/Unexpected token|not valid JSON|JSON/i, "$case: and not a parse error" );
    ok( $m->{bad}, "$case: shown as an error" );
}
like( $r{proxy502}[0]{msg} // '', qr/\b502\b/, 'a 502 names its status' );
like( $r{proxy413}[0]{msg} // '', qr/\b413\b/, 'a 413 names its status' );

is( $r{engine413}[0]{msg}, 'Upload exceeds limit of 10 MB. Raise manager_upload_max_mb to change it.',
    'the engine\'s JSON refusal is shown as its own words (the limit and the setting)' );
like( $r{saved}[0]{msg} // '', qr/Uploaded 1 file/, 'a JSON success is read as before' );

done_testing();

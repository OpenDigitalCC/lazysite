#!/usr/bin/perl
# SM1618: THE VISITOR STATISTICS PAGE ASKS AGAIN WHILE THE READ IS PARTIAL.
#
# The stats extension reads a large visitor log in steps and answers
# `partial: true` (with `ingest.remaining_bytes` and `lines_read`) until the
# read is whole. The page repeats `refresh` until it is complete, shows the
# progress, stops after STATS_MAX_ROUNDS with a message saying to press Refresh,
# stops on any error (an HTML answer reads as SM1616 says), and stops when a
# newer load starts or the page is left. Driven through the page's own
# JavaScript in node, with the real window.mgJson.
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

my $page = PageScript::page_source("$root/starter/manager/stats.md");
like( $page, qr/window\.addEventListener\('pagehide'/, 'leaving the page ends a repeat' );
my ($cap) = $page =~ /^var STATS_MAX_ROUNDS = (\d+);/m;
is( $cap, 30, 'the page asks at most 30 times' );

my $fns = join "\n", map { PageScript::extract_function( $page, $_ ) } qw(fmtBytes fmtNum showStatus refreshStats);
my ($hook) = $page =~ /^(window\.addEventListener\('pagehide'.*?\);)\s*$/m;
ok( $hook, 'the page registers a pagehide handler' ) or die 'no pagehide handler';

my $dom = <<'JS';
function El() { this.textContent = ''; this.className = ''; }
var els = { status: new El(), 'stats-body': new El() };
var document = { getElementById: function (id) { return els[id] || null; } };
var API = '/api', statsScript = 'extensions/stats.pl', STATS_MAX_ROUNDS = 30, statsRun = 0;
var calls = 0, rendered = [], queue = [], always = null;
function renderStats(d) { rendered.push(d); }
function fetch(url, opt) {
  calls++;
  var f = queue.length ? queue.shift() : always;
  return Promise.resolve(f(calls));
}
function tick() { return new Promise(function (r) { setTimeout(r, 5); }); }
function out(o) { console.log(JSON.stringify(o)); }
function part(n) { return function () { return mgFakeResp({ ok: 1, partial: true, hits: n,
  ingest: { lines_read: 40, remaining_bytes: 3000 * (3 - n), remaining_files: 1 } }); }; }
function whole(n) { return function () { return mgFakeResp({ ok: 1, hits: n }); }; }
function reset() { calls = 0; rendered = []; queue = []; always = null; els.status = new El(); els['stats-body'] = new El(); }
JS

my $drive = <<'JS';
(async function () {
  // two partial answers, then a whole one
  reset(); queue = [part(1), part(2), whole(110)];
  var p = refreshStats(++statsRun, 1);
  await p;
  out({ step: 'three', calls: calls, rendered: rendered.length, hits: rendered[rendered.length - 1].hits,
        status: els.status.textContent });

  // progress is shown between rounds
  reset(); queue = [part(1), whole(5)];
  var mid = null;
  var f0 = fetch;
  fetch = function (u, o) { var r = f0(u, o); if (calls === 2) { mid = els.status.textContent; } return r; };
  await refreshStats(++statsRun, 1);
  fetch = f0;
  out({ step: 'progress', mid: mid });

  // an answer that is always partial: the cap
  reset(); always = part(1);
  await refreshStats(++statsRun, 1);
  out({ step: 'cap', calls: calls, status: els.status.textContent, err: /mg-status-error/.test(els.status.className) });

  // an HTML answer after a partial one stops the loop, saying so
  reset(); queue = [part(1), function () { return mgFakeText('<html>504 Gateway Time-out</html>', 'text/html', 504); }];
  always = part(1);
  await refreshStats(++statsRun, 1);
  out({ step: 'html', calls: calls, status: els.status.textContent, err: /mg-status-error/.test(els.status.className),
        body: els['stats-body'].textContent });

  // an HTML answer on the first call goes in the body
  reset(); queue = [function () { return mgFakeText('<html>504</html>', 'text/html', 504); }]; always = part(1);
  await refreshStats(++statsRun, 1);
  out({ step: 'html-first', calls: calls, body: els['stats-body'].textContent });

  // the page is left (or a newer load starts) part way: no further asks
  reset(); always = part(1);
  var run = ++statsRun;
  var g = fetch;
  fetch = function (u, o) { var r = g(u, o); if (calls === 2) { handlers.pagehide(); } return r; };
  await refreshStats(run, 1);
  fetch = g;
  out({ step: 'left', calls: calls, rendered: rendered.length });
})();
JS

my $dir = File::Temp->newdir;
open my $fh, '>', "$dir/t.js" or die "t.js: $!";
print {$fh} $dom, PageScript::layout_js('mgJson'), PageScript::fake_response_js(),
    "var handlers = {}; window.addEventListener = function (t, fn) { handlers[t] = fn; };\n", $fns, "\n", $hook, "\n", $drive;
close $fh;
my $run   = run_child( [ $node, "$dir/t.js" ], stderr => 'merge' );
my @lines = split /\n/, $run->{out};
my %r     = map { my $o = eval { JSON::PP::decode_json($_) }; $o ? ( $o->{step} => $o ) : () } @lines;
diag "node said: @lines" unless keys %r == 6;

subtest 'two partial answers then a whole one: three asks and the final figures' => sub {
    my $s = $r{three} or return fail('no result');
    is( $s->{calls},    3,   'three calls' );
    is( $s->{rendered}, 3,   'the figures drawn each time' );
    is( $s->{hits},     110, 'the last drawn are the whole read' );
    is( $s->{status},   '',  'the progress message is cleared' );
};

subtest 'progress is shown while the read goes on' => sub {
    my $s = $r{progress} or return fail('no result');
    like( $s->{mid}, qr/Reading the visitor log: 40 lines in this step, 5\.9 KB left \(step 1 of up to 30\)/, 'lines and what remains' );
};

subtest 'the round cap stops and says to press Refresh' => sub {
    my $s = $r{cap} or return fail('no result');
    is( $s->{calls}, 30, 'exactly thirty asks' );
    like( $s->{status}, qr/still being read after 30 steps.*press Refresh to carry on/, 'the message' );
    ok( $s->{err}, 'shown as a warning, not as success' );
};

subtest 'an HTML answer stops the loop' => sub {
    my $s = $r{html} or return fail('no result');
    is( $s->{calls}, 2, 'no ask after it' );
    like( $s->{status}, qr/error page \(504\)/, 'read as SM1616 says, not as a parser message' );
    unlike( $s->{status}, qr/JSON|unexpected/i, 'with no parser text' );
    ok( $s->{err}, 'shown as an error' );
    my $f = $r{'html-first'} or return fail('no result');
    is( $f->{calls}, 1, 'and on the first ask too' );
    like( $f->{body}, qr/error page \(504\)/, 'where it is shown in the body' );
};

subtest 'a newer load or leaving the page ends the repeat' => sub {
    my $s = $r{left} or return fail('no result');
    is( $s->{calls}, 2, 'no ask after the page was left' );
    is( $s->{rendered}, 1, 'and the stale answer is not drawn' );
};

done_testing();

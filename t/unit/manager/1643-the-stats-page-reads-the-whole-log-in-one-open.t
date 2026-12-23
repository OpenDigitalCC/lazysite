#!/usr/bin/perl
# SM1643: THE VISITOR STATISTICS PAGE READS A LOG OF ANY SIZE TO THE END IN ONE OPEN.
#
# Until SM1643 the page asked for another step at most 30 times, so a log that took 74
# steps was read to 40 percent and the page stopped with the figures of that part. It now
# asks until the answer is whole, says how much of the log has been read at every step,
# and when it stops early (an error, an answer that read nothing, a newer load, the page
# left) what it shows says how much was read and that it is not all.
#
# The page's own functions run in node against a fake server whose answers the scenario
# chooses, one at a time and held until released (no real time, no real network). The real
# window.mgJson reads each answer.
#
#   * 74 partial answers of a 455 MB log, then a whole one: 75 asks, every status line
#     says "N MB of 455 MB (P%)" with P never falling, and the status is cleared at the end
#   * the accounts card is asked for once, after the whole answer, never between steps
#   * an error after 40 steps: nothing more is asked, the status names how much was read
#     and says it is not all
#   * a partial answer that read no line stops the repeat and says so
#   * a newer load ends an older repeat at its next answer (the held answer is not drawn)
#   * an answer without the log's size (an older extension) still says what is left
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
TestHelper::cannot_run('node is not installed; the page script cannot be run') unless $node;

my $src  = $ENV{SM1643_PAGE} || "$root/starter/manager/stats.md";    # the sabotage runs point this at a copy
my $page = PageScript::page_source($src);
my $fns  = join "\n", map { PageScript::extract_function( $page, $_ ) } qw(fmtBytes fmtNum showStatus statsHowMuch refreshStats);
my ($hook) = $page =~ /^(window\.addEventListener\('pagehide'.*?\);)\s*$/m;
ok( $hook, 'the page registers a pagehide handler' ) or die 'no pagehide handler';

my $dom = <<'JS';
function El() { this.textContent = ''; this.className = ''; }
var els = { status: new El(), 'stats-body': new El() };
var document = { getElementById: function (id) { return els[id] || null; } };
var API = '/api', statsScript = 'extensions/stats.pl', statsRun = 0, statsHow = '';
var calls = 0, rendered = [], answers = [], held = null, accountsAtCall = [], statuses = [];
function loadAccounts() { accountsAtCall.push(calls); }
function renderStats(d) { rendered.push(d); }
// each ask takes the next answer from the scenario's list; a function answer is called with the ask's number
function fetch(url, opt) {
  calls++;
  var a = answers.shift();
  if (held && calls === held.at) return new Promise(function (resolve) { held.release = function () { resolve(mgFakeResp(a)); }; });
  if (typeof a === 'function') return Promise.resolve(a(calls));
  return Promise.resolve(mgFakeResp(a));
}
var total = 455 * 1024 * 1024, step = 0;
function part(i, n, lines) {       // the i-th of n steps of a log of `total` bytes
  return { ok: 1, partial: true, ingest: { lines_read: lines === undefined ? 27000 : lines,
    remaining_bytes: Math.round(total * (1 - i / n)), remaining_files: 1, total_bytes: total } };
}
function out(o) { console.log(JSON.stringify(o)); }
function reset() { calls = 0; rendered = []; answers = []; held = null; accountsAtCall = []; statuses = [];
  els.status = new El(); els['stats-body'] = new El(); statsHow = ''; }
// record every status line the page writes
var showStatusReal = showStatus;
showStatus = function (m, e) { statuses.push(m); return showStatusReal(m, e); };
JS

my $drive = <<'JS';
(async function () {
  // 74 partial answers, then a whole one
  reset();
  for (var i = 1; i <= 74; i++) answers.push(part(i, 75));
  answers.push({ ok: 1, hits: 5 });
  await refreshStats(++statsRun, 1);
  var pcts = statuses.map(function (s) { var m = /\((\d+)%\)/.exec(s); return m ? +m[1] : null; }).filter(function (x) { return x !== null; });
  var mono = true; for (var k = 1; k < pcts.length; k++) if (pcts[k] < pcts[k - 1]) mono = false;
  out({ step: 'whole', calls: calls, rendered: rendered.length, pcts: pcts.length, mono: mono, first: statuses[0],
        last_progress: statuses[statuses.length - 2], final: els.status.textContent, accounts: accountsAtCall });

  // an error after 40 steps
  reset();
  for (var i = 1; i <= 40; i++) answers.push(part(i, 75));
  answers.push(function () { return mgFakeText('<html>504 Gateway Time-out</html>', 'text/html', 504); });
  await refreshStats(++statsRun, 1);
  out({ step: 'error', calls: calls, status: els.status.textContent, err: /mg-status-error/.test(els.status.className), accounts: accountsAtCall });

  // a partial answer that read nothing
  reset();
  answers.push(part(1, 75)); answers.push(part(2, 75, 0));
  await refreshStats(++statsRun, 1);
  out({ step: 'stall', calls: calls, status: els.status.textContent, err: /mg-status-error/.test(els.status.className), accounts: accountsAtCall });

  // a newer load while an answer is held: the held answer is dropped, and nothing more is asked
  reset();
  answers.push(part(1, 75)); answers.push(part(2, 75)); answers.push(part(3, 75));
  held = { at: 2 };
  var old = ++statsRun;
  var p = refreshStats(old, 1);
  for (var t = 0; t < 20 && !held.release; t++) await new Promise(function (r) { setTimeout(r, 2); });
  var asked_before = calls;
  ++statsRun;                                   // a newer load starts
  held.release();
  await p;
  out({ step: 'newer', asked_before: asked_before, calls: calls, rendered: rendered.length, accounts: accountsAtCall });

  // an older extension: no total_bytes
  reset();
  answers.push({ ok: 1, partial: true, ingest: { lines_read: 40, remaining_bytes: 3000, remaining_files: 1 } });
  answers.push({ ok: 1, hits: 1 });
  await refreshStats(++statsRun, 1);
  out({ step: 'older', first: statuses[0], calls: calls });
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
diag "node said: @lines" unless keys %r == 5;

subtest 'a log of 75 steps is read to the end, with its progress shown' => sub {
    my $s = $r{whole} or return fail('no result');
    is( $s->{calls},    75, 'seventy-five asks: the answer was whole at the last' );
    is( $s->{rendered}, 75, 'the figures drawn at each' );
    is( $s->{pcts},     74, 'a percentage shown at each of the 74 partial steps' );
    ok( $s->{mono}, 'and it never falls' );
    like( $s->{first}, qr/Reading the visitor log: 6\.1 MB of 455\.0 MB \(1%\), step 1\./, 'step 1 says how much of how much' );
    like( $s->{last_progress}, qr/\(98%\), step 74\. These figures cover only what has been read so far/, 'the last says the figures are of what is read' );
    is( $s->{final}, '', 'the status is cleared once the read is whole' );
};

subtest 'the accounts card is asked for once, after the whole answer' => sub {
    my $s = $r{whole} or return fail('no result');
    is_deeply( $s->{accounts}, [75], 'asked after the 75th answer and not between steps' );
    my $e = $r{error} or return fail('no result');
    is_deeply( $e->{accounts}, [], 'and not when the read stopped on an error' );
};

subtest 'an error part way says how much was read and that it is not all' => sub {
    my $s = $r{error} or return fail('no result');
    is( $s->{calls}, 41, 'nothing was asked after the error' );
    like( $s->{status}, qr/error page \(504\)/, 'the error is named' );
    like( $s->{status}, qr/Only part of the visitor log has been read \(\d+\.\d MB of 455\.0 MB \(53%\)\), so the figures shown are not all of it/,
        'with how much was read, and that the figures are not all of the log' );
    ok( $s->{err}, 'shown as an error' );
};

subtest 'a step that read nothing stops the repeat and says so' => sub {
    my $s = $r{stall} or return fail('no result');
    is( $s->{calls}, 2, 'no third ask' );
    like( $s->{status}, qr/no longer being read.*not all of the log/, 'the status says it is not being read any further, and not all' );
    ok( $s->{err},                   'shown as an error' );
    is_deeply( $s->{accounts}, [], 'the accounts card is not asked for' );
};

subtest 'a newer load ends an older repeat at its next answer' => sub {
    my $s = $r{newer} or return fail('no result');
    is( $s->{asked_before}, 2, 'the second ask was held' );
    is( $s->{calls},        2, 'nothing was asked after the newer load started' );
    is( $s->{rendered},     1, 'and the held answer was not drawn' );
    is_deeply( $s->{accounts}, [], 'nor the accounts card asked for' );
};

subtest 'an answer without the log size still says what is left' => sub {
    my $s = $r{older} or return fail('no result');
    like( $s->{first}, qr/Reading the visitor log: 40 lines read, 2\.9 KB left, step 1\./, 'lines read and what remains' );
    is( $s->{calls}, 2, 'and the repeat goes on' );
};

done_testing();

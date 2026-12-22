#!/usr/bin/perl
# SM1615: A LARGE ACCOUNT IMPORT APPLIES IN BATCHES AND IS MARKED AS IT STARTS.
#
# The apply made every account in one request, marked the import applied only
# after the last, and returned the audit rows for after the reply. A run cut
# off (the front end answers 504 after about 30 s) left accounts with no audit
# row, an import that read as not applied, and a second Apply free to start
# beside the first. The apply now works in bounded steps the page drives, writes
# a started mark into the import's own file before any account is made, advances
# an index after each row, refuses a second apply without the run id, and writes
# each account's audit row as the account is made.
#
# Driven in this process: the users tool's account-approve is a stand-in that
# records each account it makes (and can be told to stop part way, as a request
# cut off would), and the page's own JavaScript runs in node with the real
# window.mgJson.
use strict;
use warnings;
no warnings qw(once);
use Test::More;
use JSON::PP ();
use FindBin;
use File::Path qw(make_path);
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root run_child site_tempdir);
use PageScript ();

my $root = repo_root();
require Lazysite::Manager::AccountImport;
require Lazysite::Manager::Common;
require Lazysite::Auth::Acl;

my $d = site_tempdir();
make_path("$d/lazysite/auth");

my %acc;      # the accounts that exist
my %made;     # how many times each was made
my @audit;    # the rows written, in order
my ( $die_on, $die_after_make );

{
    no warnings 'redefine';
    *Lazysite::Auth::Acl::settings_dir      = sub { "$d/lazysite/auth" };
    *Lazysite::Manager::AccountImport::_now = sub { return ( {%acc}, {}, {}, {} ) };
    *Lazysite::Manager::Common::users_api   = sub {
        my ($p) = @_;
        if ( $p->{action} eq 'claim-create' ) {
            return { ok => 0, error => 'no such account' } unless $acc{ $p->{username} };
            return { ok => 1, claim => "tok-$p->{username}", purpose => 'set-password' };
        }
        die "unexpected action $p->{action}\n" unless $p->{action} eq 'account-approve';
        my $u = $p->{username};
        die "cut off before $u\n" if defined $die_on && $u eq $die_on;
        return { ok => 0, error => "User '$u' already exists" } if $acc{$u};
        $acc{$u} = 1;
        $made{$u}++;
        die "cut off after $u\n" if defined $die_after_make && $u eq $die_after_make;
        return { ok => 1, group => [], path => "/claim/$u" };
    };
}

sub _file {
    my ($id) = @_;
    return undef unless length $id;
    open my $fh, '<', "$d/lazysite/auth/import/$id.json" or return undef;
    local $/;
    return JSON::PP::decode_json(<$fh>);
}

sub _write_file {
    my ( $id, $data ) = @_;
    open my $fh, '>', "$d/lazysite/auth/import/$id.json" or die $!;
    print {$fh} JSON::PP->new->canonical->encode($data);
    close $fh;
}

sub reset_world {
    %acc   = %made = ();
    @audit = ();
    ( $die_on, $die_after_make ) = ();
}

sub stage_n {
    my ($n) = @_;
    my $r = Lazysite::Manager::AccountImport::stage(
        { accounts => [ map { { username => sprintf( 'user%03d', $_ ), email => "u$_\@example.org" } } 1 .. $n ] },
        actor => 'op' );
    ok( $r->{ok}, "$n accounts staged" ) or diag( $r->{error} // '' );
    return $r->{id};
}

sub apply_with {
    my ( $id, %o ) = @_;
    return Lazysite::Manager::AccountImport::apply( $id, $id, operator => 1, actor => $o{actor} // 'op',
        audit => sub { push @audit, [@_] }, %{ $o{with} || {} } );
}

# ---------------------------------------------------------------- 60 rows, three batches
subtest 'a 60-row import applies in three batches, each account made once' => sub {
    reset_world();
    my $id = stage_n(60);
    my $mark_at_first_account;
    {
        no warnings 'redefine';
        my $orig = \&Lazysite::Manager::Common::users_api;
        local *Lazysite::Manager::Common::users_api = sub {
            $mark_at_first_account //= _file($id);
            return $orig->(@_);
        };
        my $r1 = apply_with($id);
        ok( $r1->{ok} && $r1->{partial}, 'the first batch answers partial' );
        is( $r1->{done},  25, '25 done' );
        is( $r1->{total}, 60, 'of 60' );
        ok( length $r1->{run}, 'with a run id' );
        is( scalar @{ $r1->{created} }, 25, 'it made 25 accounts' );
        is( scalar @audit, 25, 'and wrote 25 audit rows by the time it answered' );
        my $f = _file($id);
        ok( !$f->{applied_at}, 'the import is not yet applied' );

        my $r2 = apply_with( $id, with => { run => $r1->{run} } );
        ok( $r2->{ok} && $r2->{partial}, 'the second batch answers partial' );
        is( $r2->{done}, 50,         '50 done' );
        is( $r2->{run},  $r1->{run}, 'the same run' );
        ok( !_file($id)->{applied_at}, 'still not applied' );

        my $r3 = apply_with( $id, with => { run => $r1->{run} } );
        ok( $r3->{ok} && !$r3->{partial} && $r3->{finished}, 'the third finishes' );
        is( $r3->{done},                60, '60 done' );
        is( $r3->{totals}{created},     60, 'the totals count all 60 created' );
        is( scalar @{ $r3->{created} }, 60, 'and its created list is the whole run' );
        is( scalar( grep { $_->{claim_path} } @{ $r3->{created} } ), 10, 'with claim links only for the last request' );
        is( scalar @{ $r3->{skipped} }, 0,                               'no skipped' );
        ok( _file($id)->{applied_at}, 'applied_at is set at the end' );
        is( _file($id)->{applied_by},                'op', 'by the acting account' );
        is( scalar( keys %acc ),                     60,   '60 accounts exist' );
        is( scalar( grep { $_ != 1 } values %made ), 0,    'each was made once' );
        is( scalar @audit,                           60,   'with one audit row each' );
        is( scalar( grep { $_->[0] eq 'user-account-approve' && $_->[2] } @audit ), 60, 'all of them approvals that worked' );
        like( $audit[0][3], qr/\Aaccounts import \Q$id\E; no group\z/, 'a row reads as before' );
        ok( !exists $r3->{_audit_rows}, 'no rows are left for after the reply' );
    }
    ok( $mark_at_first_account && $mark_at_first_account->{started_at}, 'the mark was in the file before the first account was made' );
    is( $mark_at_first_account->{started_by}, 'op', 'naming the acting account' );
    ok( length $mark_at_first_account->{run}, 'with a run id' );
    is( $mark_at_first_account->{next}, 0, 'and the next row as 0' );

    my $again = apply_with($id);
    is( $again->{kind}, 'conflict', 'an applied import still refuses' );
    like( $again->{error}, qr/was applied on \d{4}-\d\d-\d\d \d\d:\d\d by op/, 'saying who and when' );
};

# ---------------------------------------------------------------- the second apply
subtest 'a second apply without the run id is refused and names the starter and the time' => sub {
    reset_world();
    my $id = stage_n(60);
    my $r1 = apply_with( $id, actor => 'alice' );
    ok( $r1->{partial}, 'the first apply is part way' );
    my $made = scalar keys %acc;
    for my $try ( [ 'no run id', {} ], [ 'a wrong run id', { run => 'nope' } ] ) {
        my $r = apply_with( $id, actor => 'bob', with => $try->[1] );
        ok( !$r->{ok}, "$try->[0]: refused" );
        is( $r->{kind}, 'conflict', '...as a conflict' );
        like( $r->{error}, qr/started by alice on \d{4}-\d\d-\d\d \d\d:\d\d/, '...naming who started it and when' );
        like( $r->{error}, qr/still being applied \(25 of 60/, '...and that it is going' );
        is( scalar keys %acc, $made, '...and nothing was made' );
    }
    my $ok = apply_with( $id, actor => 'alice', with => { run => $r1->{run} } );
    ok( $ok->{ok} && $ok->{partial}, 'the run id carries it on' );
};

# ---------------------------------------------------------------- a cut-off run
subtest 'a run stopped after a few rows keeps its audit rows, reads as partly applied, and resumes' => sub {
    reset_world();
    my $id = stage_n(10);
    $die_on = 'user004';
    my $r = eval { local $Lazysite::Manager::AccountImport::BATCH_ROWS = 4; apply_with($id) };
    ok( !$r && $@ =~ /cut off before user004/, 'the request is cut off at the fourth account' );
    is( scalar( keys %acc ),                 3, 'three accounts were made' );
    is( scalar @audit,                       3, 'each has its audit row' );
    is( join( ',', map { $_->[1] } @audit ), 'user001,user002,user003', 'the right ones' );
    my $f = _file($id);
    ok( !$f->{applied_at}, 'the import is not applied' );
    is( $f->{next}, 3, 'it holds the index of the next row' );
    ok( $f->{started_at} && $f->{started_by} eq 'op' && length $f->{run}, 'and the started mark' );
    my ($ls) = grep { $_->{id} eq $id } @{ Lazysite::Manager::AccountImport::list_staged()->{imports} };
    ok( $ls->{started_at} && !$ls->{applied_at}, 'the list reads it as started, not applied' );
    is( $ls->{done},  3,  '...3' );
    is( $ls->{total}, 10, '...of 10' );
    my $plan = Lazysite::Manager::AccountImport::plan($id);
    is( $plan->{done}, 3, 'the plan says so too' );
    ok( !exists $plan->{run}, 'and does not hand out the run id of a run that may be going' );

    undef $die_on;
    local $Lazysite::Manager::AccountImport::BATCH_ROWS = 4;
    my $res = apply_with( $id, with => { run => $f->{run} } );
    ok( $res->{partial}, 'the resumed run does the next batch' );
    is( join( ',', map { $_->{username} } @{ $res->{created} } ), 'user004,user005,user006,user007', 'from the row after the last finished' );
    $res = apply_with( $id, with => { run => $f->{run} } );
    ok( $res->{finished}, 'and finishes' );
    is( scalar( keys %acc ),                     10, 'ten accounts' );
    is( scalar( grep { $_ != 1 } values %made ), 0,  'none made twice' );
    is( scalar @audit,                           10, 'ten audit rows' );
};

subtest 'an account made just before the cut counts as done, and is not made again' => sub {
    reset_world();
    my $id = stage_n(6);
    $die_after_make = 'user003';
    my $r = eval { apply_with($id) };
    ok( !$r && $@ =~ /cut off after user003/, 'cut off after the third account was made, before its row was marked' );
    is( _file($id)->{next}, 2, 'the index is at the row after the last one finished' );
    my $fm = _file($id);
    $fm->{inflight}{made} = 1; # the cut taken to be after the save that records it as made
    _write_file( $id, $fm );
    undef $die_after_make;
    my $run = _file($id)->{run};
    my $res = apply_with( $id, with => { run => $run } );
    ok( $res->{ok} && $res->{finished}, 'the resume finishes without failing' );
    is( $res->{totals}{failed}, 0, 'nothing failed' );
    is( $made{user003},         1, 'the account was made once' );
    is( scalar( grep { $_->[1] eq 'user003' && $_->[0] eq 'user-account-approve' } @audit ), 1, 'its audit row exists once' );
    is( $res->{totals}{created}, 6, 'it counts as made by this run' );
    is( ( grep { $_->{username} eq 'user003' } @{ $res->{created} } )[0]{claim_path}, '/claim?u=user003&c=tok-user003',
        'a fresh claim link is shown for it' );

    is( scalar( keys %acc ), 6, 'all six exist' );
};

subtest 'an account-approve that finds the account already there counts as done' => sub {
    reset_world();
    my $id        = stage_n(3);
    my $plan_rows = Lazysite::Manager::AccountImport::plan($id)->{rows};
    {
        no warnings 'redefine';
        my $n = 0;
        local *Lazysite::Manager::AccountImport::plan = sub { return { rows => $plan_rows } };
        $acc{user002} = 1;    # made by someone else after the plan was read
        my $r = apply_with($id);
        ok( $r->{ok} && $r->{finished}, 'the run is not failed' );
        is( $r->{totals}{failed},  0, 'no failure' );
        is( $r->{totals}{created}, 2, 'the other two were created' );
        is( $r->{totals}{skipped}, 1, 'the existing one counted as done' );
    }
};

# ---------------------------------------------------------------- a stale mark
subtest 'a stale started mark reads as stopped and Continue resumes it' => sub {
    reset_world();
    my $id = stage_n(60);
    my $r1 = apply_with($id);
    my $f  = _file($id);
    $f->{progress_at} = time - ( $Lazysite::Manager::AccountImport::STALE_SECONDS + 5 );
    $f->{started_at}  = $f->{progress_at} - 60;
    _write_file( $id, $f );

    my ($ls) = grep { $_->{id} eq $id } @{ Lazysite::Manager::AccountImport::list_staged()->{imports} };
    ok( $ls->{stopped}, 'the list says stopped' );
    my $plan = Lazysite::Manager::AccountImport::plan($id);
    ok( $plan->{stopped}, 'the plan says stopped' );
    is( $plan->{run},  $r1->{run}, 'and carries the run id for Continue' );
    is( $plan->{done}, 25,         'with how far it got' );

    my $no = apply_with($id);
    ok( !$no->{ok} && $no->{stopped}, 'without the run id it is still refused' );
    like( $no->{error}, qr/started by op on .* has stopped with 25 of 60.*Continue/, 'saying it stopped, and where' );
    is( scalar keys %acc, 25, 'nothing was made by the refusal' );

    my $r2 = apply_with( $id, with => { run => $plan->{run} } );
    ok( $r2->{ok} && $r2->{partial}, 'Continue resumes' );
    is( $r2->{done}, 50, 'from row 25' );
    my $fresh = Lazysite::Manager::AccountImport::plan($id);
    ok( !$fresh->{stopped},    'and the run reads as going again' );
    ok( !exists $fresh->{run}, 'with no run id handed out' );
};

subtest 'the import lock: while it is held, apply and remove both refuse' => sub {
    reset_world();
    my $id = stage_n(3);
    open my $lk, '>>', "$d/lazysite/auth/import/$id.lock" or die $!;
    flock( $lk, 2 | 4 ) or die 'could not take the lock';
    my $r = apply_with($id);
    ok( !$r->{ok} && $r->{kind} eq 'conflict' && $r->{error} =~ /applying this import now/, 'apply is refused' );
    is( scalar keys %acc, 0, 'and made nothing' );
    my $x = Lazysite::Manager::AccountImport::remove( $id, actor => 'op', operator => 1 );
    ok( !$x->{ok} && $x->{error} =~ /being applied/, 'remove is refused' );
    ok( _file($id),                                  'and the import is still there' );
    close $lk;
    my $y = Lazysite::Manager::AccountImport::remove( $id, actor => 'op', operator => 1 );
    ok( $y->{ok}, 'with the lock let go, remove works' );
    ok( !_file($id) && !-e "$d/lazysite/auth/import/$id.lock", 'and leaves neither file' );
};

subtest 'remove refuses a running import and removes a stopped one' => sub {
    reset_world();
    my $id = stage_n(60);
    apply_with( $id, actor => 'alice' );
    my $x = Lazysite::Manager::AccountImport::remove( $id, actor => 'op', operator => 1 );
    ok( !$x->{ok} && $x->{kind} eq 'conflict', 'a running import is not removed' );
    like( $x->{error}, qr/started by alice on \d{4}-\d\d-\d\d \d\d:\d\d.*still being applied.*nothing was removed/, 'naming who and when' );
    ok( _file($id), 'the file is still there' );
    my $f = _file($id);
    $f->{progress_at} = time - ( $Lazysite::Manager::AccountImport::STALE_SECONDS + 5 );
    _write_file( $id, $f );
    my $y = Lazysite::Manager::AccountImport::remove( $id, actor => 'op', operator => 1 );
    ok( $y->{ok}, 'a stopped one is removed' );
    ok( !_file($id) && !-e "$d/lazysite/auth/import/$id.lock", 'leaving no file' );
};

subtest 'a Continue that carries other mail and ticks is applied with the stored ones' => sub {
    reset_world();
    my $id = stage_n(30);
    my $r1 = apply_with( $id, with => { mail => 0, updates => [] } );
    is_deeply( _file($id)->{opts}, { mail => 0, updates => [] }, 'the run stored its choices' );
    my @mailed;
    {
        no warnings 'redefine';
        local *Lazysite::Manager::AccountImport::_mail_claim = sub { push @mailed, $_[0]; return '' };
        my $r2 = apply_with( $id, with => { run => $r1->{run}, mail => 1, updates => ['user001:email'] } );
        ok( $r2->{finished}, 'the run finishes' );
        ok( !exists $r2->{mail}, 'the reply carries no mail summary: the stored choice was no mail' );
    }
    is( scalar @mailed, 0, 'nothing was mailed though the Continue asked for it' );
    is_deeply( _file($id)->{opts}{updates}, [], 'and the ticks stayed as stored' );
};

subtest 'without an audit writer the rows come back in _audit_rows' => sub {
    reset_world();
    my $id = stage_n(3);
    my $r = Lazysite::Manager::AccountImport::apply( $id, $id, operator => 1, actor => 'op' );
    ok( $r->{finished}, 'finished' );
    is( scalar @{ $r->{_audit_rows} || [] }, 3,          'three rows are returned' );
    is( $r->{_audit_rows}[0][0], 'user-account-approve', 'as the dispatcher wrote them' );
    is( scalar @audit,           0,                      'and none went to a writer' );
};

subtest 'the time bound ends a batch too' => sub {
    reset_world();
    my $id = stage_n(5);
    local $Lazysite::Manager::AccountImport::BATCH_SECONDS = 0;
    my $r = apply_with($id);
    ok( $r->{partial}, 'a batch out of time answers partial' );
    is( scalar @{ $r->{created} }, 1, 'having made one row, so a run always moves on' );
};

# ---------------------------------------------------------------- the page
my $src  = "$root/starter/manager/accounts-import.md";
my $page = PageScript::page_source($src);

subtest 'Apply and the mail box come before the rows' => sub {
    my $card = ( $page =~ /(<div class="mg-card" id="plan-card".*?<div class="mg-card" id="result-card")/s )[0];
    ok( $card, 'the plan card is found' ) or return;
    my %at = map { $_ => index( $card, $_ ) } ( 'id="plan-summary"', 'id="apply-mail"', 'id="apply-btn"', 'id="plan-rows"' );
    ok( $at{$_} >= 0, "$_ is in the card" ) for sort keys %at;
    ok( $at{'id="plan-summary"'} < $at{'id="apply-mail"'}, 'the mail box follows the counts' );
    ok( $at{'id="apply-mail"'} < $at{'id="apply-btn"'}, 'the button follows the mail box' );
    ok( $at{'id="apply-btn"'} < $at{'id="plan-rows"'}, 'and the rows come after both' );
    like( $page, qr/id="continue-btn"/, 'there is a Continue button' );
};

my ($node) = grep { -x } map { "$_/node" } split /:/, $ENV{PATH} // '';
($node) = grep { -x } map { "$_/nodejs" } split /:/, $ENV{PATH} // '' unless $node;
die "node is not installed\n" unless $node;

my ($cap) = $page =~ /^var APPLY_MAX_ROUNDS = (\d+);/m;
ok( $cap, 'the page names its round limit' );
like( $page, qr/window\.addEventListener\('pagehide'/, 'leaving the page ends a repeat' );
my ($hook) = $page =~ /^(window\.addEventListener\('pagehide'.*?\);)\s*$/m;
my $fns = join "\n", map { PageScript::extract_function( $page, $_ ) } qw(node row startedNote setProgress showResult applyStep applyImport);

( my $list_fn = PageScript::extract_function( $page, 'loadImports' ) ) =~ s/function loadImports\(/function loadImportsReal(/;

my $dom = <<'JS';
function El(tag) { var tc = ''; var self = this; Object.defineProperty(this, 'textContent', { get: function () { return tc; }, set: function (v) { tc = v; self.children = []; } }); this.tag = tag; this.className = ''; this.children = []; this.hidden = false; this.disabled = false; this.checked = false; }
El.prototype.appendChild = function (c) { this.children.push(c); return c; };
El.prototype.setAttribute = function () {};
El.prototype.addEventListener = function () {};
var ids = {};
['imports', 'apply-btn', 'continue-btn', 'apply-progress', 'result-card', 'result-rows', 'apply-mail'].forEach(function (i) { ids[i] = new El('x'); });
var document = {
  getElementById: function (id) { return ids[id]; },
  createElement: function (t) { return new El(t); },
  querySelectorAll: function () { return []; }
};
var API = '/api', current = 'imp', continueRun = '', applyRun = 0, APPLY_MAX_ROUNDS = CAP;
var calls = [], queue = [], always = null, fails = [], reviews = 0, listed = 0;
function confirm() { return true; }
function fail(m) { fails.push(m); }
function loadImports() { listed++; }
function review() { reviews++; }
function fetch(url, opt) {
  calls.push(opt && opt.body ? JSON.parse(opt.body) : {});
  var f = queue.length ? queue.shift() : always;
  return Promise.resolve(f(calls.length));
}
function out(o) { console.log(JSON.stringify(o)); }
function part(n, total) { return function () { return mgFakeResp({ ok: 1, partial: 1, run: 'R1', done: n * 25, total: total || 60, created: [{ username: 'u' + n, claim_path: '/c/' + n }] }); }; }
function fin() { return function () { return mgFakeResp({ ok: 1, finished: 1, run: 'R1', done: 60, total: 60, created: [{ username: 'u1' }, { username: 'u2' }, { username: 'last', claim_path: '/c/l' }, { username: 'old', earlier: 1 }], totals: { created: 60 } }); }; }
function reset() { calls = []; queue = []; always = null; fails = []; reviews = 0; listed = 0; ids['apply-progress'].textContent = ''; ids['result-rows'] = new El('x'); }
JS

my $drive = <<'JS';
(async function () {
  // two partial answers and a final one: three calls, the run id carried
  reset(); queue = [part(1), part(2), fin()];
  var progress = [];
  var p0 = setProgress; setProgress = function (t) { progress.push(t); p0(t); };
  await applyImport('');
  setProgress = p0;
  out({ step: 'three', calls: calls.length, run1: calls[0].run || null, run2: calls[1].run, run3: calls[2].run,
        mail1: calls[0].mail, rows: ids['result-rows'].children.length, progress: progress,
        fails: fails.length, reviews: reviews });

  // the button is off while a run goes
  reset(); queue = [part(1), fin()];
  ids['apply-btn'].disabled = false; ids['continue-btn'].hidden = false;
  var pending = applyImport('');
  out({ step: 'disabled', disabled: ids['apply-btn'].disabled, cont: ids['continue-btn'].hidden });
  await pending;

  // Continue sends the run id on its first call
  reset(); queue = [fin()];
  await applyImport('RUNX');
  out({ step: 'continue', run: calls[0].run });

  // never settles: stops at the round limit and says to Continue
  reset(); always = part(1);
  await applyImport('');
  out({ step: 'cap', calls: calls.length, progress: ids['apply-progress'].textContent });

  // an HTML answer stops the repeat
  reset(); queue = [part(1), function () { return mgFakeText('<html>504 Gateway Time-out</html>', 'text/html', 504); }]; always = part(1);
  await applyImport('');
  out({ step: 'html', calls: calls.length, fails: fails, reviews: reviews });

  // the page is left part way: no further asks
  reset(); always = part(1);
  var f0 = fetch;
  fetch = function (u, o) { var r = f0(u, o); if (calls.length === 2) { handlers.pagehide(); } return r; };
  await applyImport('');
  fetch = f0;
  out({ step: 'left', calls: calls.length });

  // the list: no Remove on an import that is being applied, one on a stopped or plain one
  reset(); ids['imports'] = new El('x');
  queue = [function () { return mgFakeResp({ ok: 1, imports: [
    { id: 'run', accounts: 5, staged_by: 'p', staged_at: 1, started_at: 2, started_by: 'op', done: 1, total: 5, stopped: 0 },
    { id: 'stopped', accounts: 5, staged_by: 'p', staged_at: 1, started_at: 2, started_by: 'op', done: 1, total: 5, stopped: 1 },
    { id: 'plain', accounts: 5, staged_by: 'p', staged_at: 1 } ] }); }];
  await loadImportsReal();
  var btns = {};
  ids['imports'].children.forEach(function (r) {
    btns[r.children[0].textContent] = r.children.slice(3).map(function (b) { return b.textContent; });
  });
  out({ step: 'list', btns: btns });

  // a refusal (a second apply) is shown, and no repeat follows
  reset(); queue = [function () { return mgFakeResp({ ok: 0, kind: 'conflict', error: 'this import was started by alice on 2026-12-22 10:00' }); }];
  await applyImport('');
  out({ step: 'refused', calls: calls.length, fails: fails });
})();
JS

require File::Temp;
my $dir = File::Temp->newdir;
( my $dom_cap = $dom ) =~ s/CAP/$cap/;
open my $fh, '>', "$dir/t.js" or die "t.js: $!";
print {$fh} $dom_cap, PageScript::layout_js('mgJson'), PageScript::fake_response_js(),
    "var handlers = {}; window.addEventListener = function (t, fn) { handlers[t] = fn; };\n", $fns, "\n", $list_fn, "\n", $hook, "\n", $drive;
close $fh;
my $run   = run_child( [ $node, "$dir/t.js" ], stderr => 'merge' );
my @lines = split /\n/, $run->{out};
my %r = map { my $o = eval { JSON::PP::decode_json($_) }; $o ? ( $o->{step} => $o ) : () } @lines;
diag "node said: @lines" unless keys %r == 8;

subtest 'the page repeats while partial, shows N of M, and stops at the round limit' => sub {
    my $s = $r{three} or return fail('no result');
    is( $s->{calls}, 3, 'three asks' );
    ok( !defined $s->{run1}, 'the first carries no run id' );
    is( $s->{run2},  'R1',            'the second carries the one the answer gave' );
    is( $s->{run3},  'R1',            'and the third' );
    is( $s->{mail1}, JSON::PP::false, 'the mail choice is sent' );
    is( $s->{rows},  4, 'the whole run is shown, with the earlier account flagged' );
    ok( scalar( grep { $_ eq '25 of 60 accounts' } @{ $s->{progress} } ), 'the page shows "25 of 60 accounts"' );
    ok( scalar( grep { $_ eq '50 of 60 accounts' } @{ $s->{progress} } ), 'and "50 of 60 accounts"' );
    is( $s->{fails}, 0, 'no warning' );
    my $c = $r{cap} or return fail('no cap result');
    is( $c->{calls}, $cap, "an answer that never settles is asked $cap times" );
    like( $c->{progress}, qr/press Continue to carry on/, 'and then says to press Continue' );
};

subtest 'Apply is off while a run goes, and Continue sends the run id' => sub {
    my $s = $r{disabled} or return fail('no result');
    ok( $s->{disabled}, 'the Apply button is disabled' );
    ok( $s->{cont},     'and Continue is hidden' );
    is( $r{continue}{run}, 'RUNX', 'Continue sends the run id on its first call' );
};

subtest 'a running import has no Remove button; a stopped or plain one has' => sub {
    my $l = $r{list} or return fail('no result');
    is_deeply( $l->{btns}{run},     [],         'no Remove on the running import' );
    is_deeply( $l->{btns}{stopped}, ['Remove'], 'Remove on the stopped one' );
    is_deeply( $l->{btns}{plain},   ['Remove'], 'and on one not started' );
};

subtest 'an error, a refusal or leaving the page ends the repeat' => sub {
    my $h = $r{html} or return fail('no result');
    is( $h->{calls}, 2, 'no ask after an HTML answer' );
    like( $h->{fails}[0], qr/error page \(504\)/, 'which reads as SM1616 says' );
    my $l = $r{left} or return fail('no result');
    is( $l->{calls}, 2, 'no ask after the page was left' );
    my $f = $r{refused} or return fail('no result');
    is( $f->{calls}, 1, 'a refusal is not asked again' );
    like( $f->{fails}[0], qr/started by alice on 2026-12-22/, 'and it is shown, naming the starter' );
};

done_testing();

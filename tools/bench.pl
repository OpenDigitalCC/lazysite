#!/usr/bin/perl
# tools/bench.pl - lazysite performance benchmark + regression gate. Measures
# the hot paths - cache-hit serve, full render (cache miss) and credential
# verification - and compares to a committed baseline. Numbers are
# HOST-RELATIVE: capture on each host that gates, with --baseline (the baseline
# records host/perl/date provenance). SM1545: --check compares ONLY with a baseline
# captured on this host - dist/config/bench-baseline.json when it names this host, else
# bench-baseline.HOST.json beside it - and REFUSES, naming the capture command, on a
# host with none; --baseline writes this host's file. The gate fails on >2x the
# baseline by default; a per-op override may be set in the baseline's tolerances map.
#
#   perl tools/bench.pl            # run + print ms/op
#   perl tools/bench.pl --baseline # write dist/config/bench-baseline.json
#   perl tools/bench.pl --check    # compare to baseline; exit 1 on regression
#
# --check also runs the per-surface COUNTERS gate (SM1496): processes started, failed stat
# calls, modules loaded and CPU for each surface, against
# dist/config/bench-counters-baseline.json, through tools/bench-surfaces.sh --counters --check.
use strict;
use warnings;
use Time::HiRes qw(time);
use File::Temp  qw(tempdir);
use File::Path  qw(make_path);
use JSON::PP    qw(encode_json decode_json);
use IPC::Open2;
use FindBin;
use Sys::Hostname qw(hostname);
use POSIX         qw(strftime);

( my $ROOT = $FindBin::Bin ) =~ s{/tools$}{};
BEGIN {
    # Locate the Lazysite module tree relative to this script (run-in-place,
    # tar and Hestia installs), falling back to the system @INC (package
    # installs). No configuration needed.
    require Cwd;
    require File::Basename;
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib" ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
}
use lib "$FindBin::Bin/lib";
use BenchHost qw(baseline_for_check baseline_for_capture);   # SM1545: a baseline per host
use Lazysite::Extensions   ();
use Lazysite::Auth::Verify ();    # SM685: the credential path a request uses
my $ITER = 20;
# SM327: 1.25, and the figure is DELIBERATE rather than merely tighter.
#
# It was 2.0. Every operation had drifted 9-26% slower than the 2026-07-02
# baseline on the same host, same Perl, same iteration count, and 2x passed all
# of it comfortably - on every release including four cut in one fortnight.
#
# The attribution said the drift arrives as ACCRETION rather than one step, so a
# 2x gate cannot ever catch it: nothing single is ever large enough. 1.25 would
# have caught the one real step and will catch the next, while staying well
# clear of a measured ~1.5% noise floor.
#
# NOT TIGHTER STILL, on purpose. A flaky gate gets ignored, which is worse than
# a wide one - and these are host-relative timings that SM342 deliberately
# reports rather than fails on, precisely because a busy host and a slower
# engine look identical in milliseconds.
my $TOLERANCE        = 1.25;
my $BASELINE_DEFAULT = "$ROOT/dist/config/bench-baseline.json";
my $BASELINE = $BASELINE_DEFAULT; # SM1545: the file for THIS host, settled where it is read or written (tools/lib/BenchHost.pm)
# WORK-PLAN-0153 Q14a: --work prints the STATIC work counters - the ones read
# from the source alone () - as JSON, and exits. They are about the
# code, not the host and not a run, so a branch that changes one updates the
# baseline in the same commit (t/lint/216 holds it), instead of the gate finding
# it after landing. The log-reading counters need the fixture site, so they
# stay with the full bench and the gate; they read the fixture alone (SM1184).
my @STATIC_WORK = qw(work_users_tool_statements);
my $WORK_ONLY   = ( grep { $_ eq '--work' } @ARGV )     ? 1 : 0;
my $mode        = ( grep { $_ eq '--baseline' } @ARGV ) ? 'baseline'
    : ( grep { $_ eq '--check' } @ARGV ) ? 'check'
    :                                      'run';

my $utool = "$ROOT/tools/lazysite-users.pl";
my $proc  = "$ROOT/lazysite-processor.pl";
my $stats = Lazysite::Extensions::locate( 'stats.pl', $ROOT );    # SM340, SM1142

sub uapi {
    my ( $d, $p ) = @_;
    my ( $o, $i );
    local $SIG{PIPE} = 'IGNORE';    # SM959: a child that exits early must not kill us
    my $pid = open2( $o, $i, $^X, $utool, '--api', '--docroot', $d );
    print $i encode_json($p); close $i;
    my $out = do { local $/; <$o> }; close $o; waitpid $pid, 0;
    return eval { decode_json($out) } // {};
}
sub bench {
    my ( $n, $cb ) = @_;
    $cb->() for 1 .. 2;                         # warm up
    my $t0 = time();
    $cb->() for 1 .. $n;
    return ( ( time() - $t0 ) / $n ) * 1000;    # ms/op
}

# --- minimal site fixture ---
my $d = tempdir( CLEANUP => 1 );
make_path("$d/lazysite/auth");
open my $cf, '>', "$d/lazysite/lazysite.conf" or die $!;
print $cf "site_name: Bench\n"; close $cf;
open my $ix, '>', "$d/index.md" or die $!;
print $ix "---\ntitle: Home\n---\n\n# Hello\n\nA page with **markdown**, a [link](/about), and a list:\n\n- one\n- two\n- three\n";
close $ix;
# SM340: first-party logs, so the statistics op below measures ingestion rather
# than the "no log configured" early return. An op pointed at an empty fixture
# reports a fast, stable, meaningless number - which is the shape of defect this
# suite exists to remove, and it would be a poor way to introduce coverage for a
# bug that was itself a control doing nothing.
#
# Thirty days of traffic, because the cost being guarded is linear in RETAINED
# log volume: the defect was that every call re-ingested all of it, so a
# single-day fixture would have shown almost nothing wrong.
make_path("$d/lazysite/logs");
# SM1184: the cache directory an installed site has. The stats export keeps its
# read offsets there and writes nothing when the directory is missing, so before
# the counts moved ahead of the renders (which made it) a warm run re-read all.
make_path("$d/lazysite/cache");
{
    my $now = time();
    for my $back ( 0 .. 29 ) {
        my $when = $now - $back * 86400;
        my @lt   = localtime($when);
        my $name = sprintf '%04d%02d%02d', $lt[5] + 1900, $lt[4] + 1, $lt[3];
        open my $lf, '>', "$d/lazysite/logs/access-$name.jsonl" or die $!;
        for my $i ( 1 .. 150 ) {
            print {$lf} encode_json( {
                    # SM916: int(), and the int() is the whole fix. This file
                    # imports time() from Time::HiRes for the timing helper, so
                    # $now is a FLOAT and every `t` written here carried a
                    # fractional part. JSON renders that to as many digits as
                    # the value happens to need, so each of these 4500 lines was
                    # 9 bytes of timestamp on a lucky second and up to 15 on an
                    # ordinary one - and work_cold_log_bytes, which is the SIZE
                    # of this fixture, moved by 4500 bytes per digit for reasons
                    # that were entirely the clock's.
                    #
                    # The engine writes an integer: lazysite-processor.pl's
                    # _access_record builds '{"t":' . time() and never imports
                    # Time::HiRes, so no real access log has ever contained a
                    # fractional timestamp. The fixture was not merely unstable,
                    # it was unlike the thing it stands in for.
                    t => int( $when - $i ),
                    p => ( $i % 5 == 0  ? '/assets/img/a.jpg' : "/page-" . ( $i % 20 ) ),
                    s => ( $i % 17 == 0 ? 404                 : 200 ),
                    b => 100,
                    u => 'Mozilla/5.0 Chrome/120',
                    v => 'visitor-' . ( $i % 40 ),
                    r => ( $i % 3 == 0 ? 'https://example.net/x' : '-' ),
            } ) . "\n";
        }
        close $lf;
    }
}
open my $sc, '>', "$d/lazysite/lazysite.conf" or die $!;
print $sc "site_name: Bench\nfirst_party: true\n";
close $sc;

uapi( $d, { action => 'add', username => 'pwuser',  password => 'bench.pw-long' } );
uapi( $d, { action => 'add', username => 'tokuser', password => 'x.long-enough' } );
my $token = uapi( $d, { action => 'token', username => 'tokuser' } )->{token};
die "bench setup failed (no token)\n" unless $token;

# --- ops ---
# Two render ops (eight-dimension review D4): the warm-up writes index.html,
# so a plain re-request is a CACHE HIT and never exercises the markdown/TT
# pipeline. render_miss_ms deletes the cache before each iteration to time the
# real render; render_cache_hit_ms times the serve-from-cache path (the one
# most visitors hit).
# SM1184: THE STATS WORK IS COUNTED BEFORE ANY TIMED RUN, on the fixture alone.
# It was counted after the renders, so the cold count also read the access-log
# lines the bench's own 40 page requests had appended to today's file. Since
# SM1144 each of those lines carries the request's phase timings, whose length
# changes from run to run, so a count that must be host-independent moved by
# +3,138 bytes and stopped the 0.15.10 gate (release manager, 2026-10-19:
# "Count the fixture only"). Counted here it reads the 30 days of 150 lines
# written above and nothing a timing run wrote.
unlink "$d/lazysite/cache/stats-export.json";
my $cold = $WORK_ONLY ? {} : work_of();
my $warm = $WORK_ONLY ? {} : work_of();

local %ENV = %ENV;
$ENV{DOCUMENT_ROOT} = $d; $ENV{REQUEST_METHOD} = 'GET'; $ENV{QUERY_STRING} = '';
my %result = $WORK_ONLY ? () : (
    render_cache_hit_ms => bench( $ITER, sub {
            local $ENV{REDIRECT_URL} = '/index';
            qx($^X \Q$proc\E 2>/dev/null);
    } ),
    render_miss_ms => bench( $ITER, sub {
            unlink "$d/index.html";
            local $ENV{REDIRECT_URL} = '/index';
            qx($^X \Q$proc\E 2>/dev/null);
    } ),
    # SM685: MEASURED AS A REQUEST TAKES IT, which since SM685 is in-process.
    # These used to spawn the CLI, and the number was three-quarters compile
    # time for a script the request path no longer loads. The gauge's INTENT is
    # unchanged - what does a credential check cost - so it is still compared
    # against the stored baseline, and the fall is the fix landing. The old
    # mechanism is kept below under its own name so the CLI's cost stays
    # visible: it is still what an operator's every command pays.
    verify_token_ms => bench( $ITER, sub {
            local $Lazysite::Auth::Settings::AUTH_DIR = "$d/lazysite/auth";
            Lazysite::Auth::Verify::verify_credential( $d, 'tokuser', $token );
    } ),
    verify_password_ms => bench( $ITER, sub {
            local $Lazysite::Auth::Settings::AUTH_DIR = "$d/lazysite/auth";
            Lazysite::Auth::Verify::verify_credential( $d, 'pwuser', 'bench.pw-long' );
    } ),
    verify_token_cli_ms => bench( $ITER, sub {
            uapi( $d, { action => 'verify-credential', username => 'tokuser', secret => $token } );
    } ),

    # SM340: the statistics export. Added because it was the one hot path with
    # NO coverage here at all, and what hid there was a 3.5-second per-call cost
    # on the default surface - the export cache was written every run and never
    # read, so every call re-ingested the whole retained log. It was found by a
    # partner agent timing its own tool calls from outside, not by this gate.
    #
    # SM327 established that a 2x tolerance permits unbounded accretion. An op
    # that is not measured at all is the same argument with no tolerance to
    # argue about, so the remedy is coverage before it is a tighter number.
    #
    # THE CACHE IS LEFT IN PLACE between iterations deliberately. Clearing it
    # would time a cold rebuild every time, which is the broken behaviour, and
    # would have reported this defect as normal.
    stats_export_ms => bench( $ITER, sub {
            qx($^X \Q$stats\E --export --window 30 2>/dev/null);
    } ),
);

# SM342: WORK, alongside time.
#
# Time here is a number about this machine. The same export costs ~630 ms on
# this host and ~3.0 s of engine time on a real instance, and the gap is mostly
# contended storage - so a change that adds reads or writes is nearly free here
# and expensive in the field. A duration gate cannot see that coming.
#
# What DOES transfer is how much the operation did. "It re-read every retained
# log on every call" is the same statement on any disk, and it is what SM340
# turned out to be. So the export reports its own counters and they are recorded
# beside the timings - exact, host-independent, and comparable across machines
# in a way no millisecond figure is.
#
# TWO measurements, because one of them is the interesting one.
#
# COLD is a full ingest with no cache: how much a site's whole retained log
# costs to read. It scales with retention and is the size of the job.
#
# WARM is the next call, with nothing new in the log. It should be ZERO - the
# offsets say everything has been read, so there is nothing to do. That number
# is the SM340 detector: when the cache was never loaded, the warm read was the
# ENTIRE log, every call, on every site. A zero that becomes non-zero is that
# defect returning, and it reads the same on any disk.
#
# Not timed. This is a property of the call, not of the clock.
# Roughly, the lines perl must actually compile: everything that is not blank,
# not a comment, and not POD. Approximate on purpose - it is an INDEX of compile
# cost, not a measurement of it, and an index only has to move in the right
# direction when the cause moves.
sub _statement_count {
    my ($file) = @_;
    open my $fh, '<', $file or return 0;
    my $n   = 0;
    my $pod = 0;
    while ( my $line = <$fh> ) {
        if    ( $line =~ /\A=cut/ )      { $pod = 0; next }
        elsif ( $line =~ /\A=[a-zA-Z]/ ) { $pod = 1; next }
        next if $pod;
        next if $line =~ /\A\s*\z/;
        next if $line =~ /\A\s*#/;
        $n++;
    }
    close $fh;
    return $n;
}

sub work_of {
    local $ENV{DOCUMENT_ROOT} = $d;
    my $json = qx($^X \Q$stats\E --export --window 30 2>/dev/null);
    my $r    = eval { decode_json($json) };
    return ( $r && ref $r->{work} eq 'HASH' ) ? $r->{work} : {};
}

%result = (
    %result,
    work_cold_log_bytes    => ( $cold->{log_bytes_read}    // 0 ),
    work_cold_log_files    => ( $cold->{log_files_read}    // 0 ),
    work_warm_log_bytes    => ( $warm->{log_bytes_read}    // 0 ),
    work_warm_log_files    => ( $warm->{log_files_read}    // 0 ),
    work_warm_days_written => ( $warm->{day_files_written} // 0 ),

    # SM685: THE COUNTER THAT CAN SEE THE verify_token DRIFT.
    #
    # verify_token_ms sat at 1.48x its baseline across two releases and nothing
    # could fail a build for it, because bench gates on work counters and the
    # WORK had not changed. Profiling said why: every credential check forks a
    # fresh interpreter and compiles tools/lazysite-users.pl, and on this host
    # that compile is ~47ms of a ~62ms verification - three quarters of it.
    # Bare perl startup is under 2ms, so it is the SCRIPT, not the fork.
    #
    # So the drift was never a slower algorithm. It was ten commits of an
    # honestly growing script, each adding compile time paid on every
    # authenticated request. A timing gate would blame the machine; a work
    # counter that measures the SIZE OF THE THING BEING COMPILED blames the
    # cause, and moves only when somebody makes the script bigger.
    #
    # Statements rather than bytes or lines: comments and blank lines are free
    # at run time, and this must not discourage the commentary that makes this
    # codebase legible. A counter that punished explanation would be paid for
    # in worse code.
    work_users_tool_statements => _statement_count("$ROOT/tools/lazysite-users.pl"),
);
if ($WORK_ONLY) {
    print JSON::PP->new->canonical->encode( { map { ( $_ => $result{$_} ) } @STATIC_WORK } ), "\n";
    exit 0;
}

for my $op ( sort grep { !/^work_/ } keys %result ) {
    printf "%-22s %8.1f ms\n", $op, $result{$op};
}
# SM342: printed apart from the timings, because they are a different kind of
# number. A millisecond figure is about this machine; a count is about the code.
for my $w ( sort grep { /^work_/ } keys %result ) {
    printf "%-22s %8d\n", $w, $result{$w};
}

# SM601: THE LOAD AT CAPTURE, which the baseline has claimed to record since
# 2026-08-15 and never could - the field was written into the encode and the
# function was never defined, so `--baseline` died at the point of writing and
# the mode has been dead ever since. Nobody noticed because re-capturing is the
# only thing that calls it, and nothing re-captured until the 0.11.0 stable
# prep.
#
# It exists because a run on a loaded host and a genuinely slower engine look
# identical in the numbers - the comment beside the field says exactly that.
sub _loadavg {
    open my $fh, '<', '/proc/loadavg' or return undef;
    my $l = <$fh>;
    close $fh;
    return undef unless defined $l;
    my @f = split ' ', $l;
    return @f >= 3 ? [ map { $_ + 0 } @f[ 0 .. 2 ] ] : undef;
}

if ( $mode eq 'baseline' ) {
    $BASELINE = baseline_for_capture($BASELINE_DEFAULT);    # SM1545: this host's own file

    # SM327: RE-CAPTURING OVER A REGRESSION HAS TO BE SAID OUT LOUD.
    #
    # This is the whole filing. The baseline was dated 2026-07-02 and the
    # compliance gate warns it is stale at a stable cut, so re-capturing was the
    # queued housekeeping task. Doing it would have raised the baseline to the
    # current, slower numbers and removed any way to see the engine had got
    # slower: a warning clears, the gate goes green, and the regression becomes
    # the new definition of correct.
    #
    # That is the exact shape this project has spent a fortnight removing from
    # other people's code - a control reporting success because the bar moved -
    # and it must not be introduced into the perf gate to clear a housekeeping
    # warning.
    #
    # So a re-capture that would RAISE any op beyond tolerance refuses, and says
    # which ops and by how much. --accept-regression proceeds, and the point of
    # the flag is not to be hard to type: it is that somebody has to state that
    # these numbers are RIGHT rather than merely current, which is what a
    # baseline claims.
    if ( -f $BASELINE && !grep { $_ eq '--accept-regression' } @ARGV ) {
        my $old = eval {
            open my $of, '<', $BASELINE or die;
            local $/;
            JSON::PP->new->decode(<$of>);
        };
        my @worse;
        for my $op ( sort keys %{ $old->{ops} || {} } ) {
            next if $op =~ /^work_/;
            my $was = $old->{ops}{$op} or next;
            next unless defined $result{$op};
            my $ratio = $result{$op} / $was;
            push @worse, sprintf( '%s %.2fx (%.1f -> %.1f ms)',
                $op, $ratio, $was, $result{$op} )
                if $ratio >= ( $old->{tolerance} || $TOLERANCE );
        }
        if (@worse) {
            print {*STDERR} "bench: REFUSING to re-capture over a regression.\n";
            print {*STDERR} "bench:   $_\n" for @worse;
            print {*STDERR} "bench:\n";
            print {*STDERR} "bench: Writing this baseline would make the slower\n";
            print {*STDERR} "bench: numbers the new definition of correct, and the\n";
            print {*STDERR} "bench: stale-baseline warning would clear on the way.\n";
            print {*STDERR} "bench: Explain the drift first. If it is understood and\n";
            print {*STDERR} "bench: accepted, say so: --accept-regression\n";
            exit 1;
        }
    }

    # SM601: TEMP FILE AND RENAME, because `open '>'` truncates BEFORE the
    # encode runs - so when the encode died on the missing _loadavg it left a
    # zero-byte baseline behind. A failed capture destroyed the reference it was
    # meant to replace, and outside a git checkout that reference is simply
    # gone. The refusal path above is careful never to reach the write; this
    # makes the write itself as careful.
    my $tmp = "$BASELINE.tmp.$$";
    open my $b, '>', $tmp or die "$tmp: $!\n";
    print $b JSON::PP->new->canonical->pretty->encode( {
            _doc => "Host-relative perf baseline (ms/op). Re-capture on the CI/deploy host: tools/bench.pl --baseline. Timings are REPORTED against tolerance, never failed on (SM342); work counters fail. A per-op override may live in tolerances{op}. Re-capturing over a regression requires --accept-regression (SM327).",
            tolerance => $TOLERANCE,
            # SM-review D4: without this a figure cannot be interpreted. A run on a
            # loaded host and a genuinely slower engine look identical in the
            # numbers, and a wide tolerance passes both - so nobody ever finds out
            # which they are looking at.
            loadavg    => _loadavg(),
            iterations => $ITER,
            # Provenance (review D4): a baseline is only meaningful on the host
            # that captured it - record where/when so a cross-host comparison is
            # visible instead of silent.
            host        => hostname(),
            perl        => "$^V",
            captured_at => strftime( '%Y-%m-%dT%H:%M:%SZ', gmtime ),
            ops => { map { $_ => 0 + sprintf( '%.1f', $result{$_} ) } keys %result },
    } );
    close $b or die "$tmp: $!\n";
    rename $tmp, $BASELINE or die "$BASELINE: $!\n";
    print "wrote baseline: $BASELINE\n";
}

# SM1496: the counters gate. The wrapper pins itself to one CPU at nice 19 and refuses (exit 2) a host that
# cannot pin; that is said by name here, loudly, and is not a pass of the counters: the line says SKIPPED.
# Any other failure (a counter above its baseline, a surface that did not answer) fails the gate.
sub counters_gate {
    print "\n";
    my $rc = system( '/bin/bash', "$ROOT/tools/bench-surfaces.sh", '--counters', '--check' ) >> 8;
    if ( $rc == 2 ) {
        print "perf counters: SKIPPED - this host cannot run them (the reason is above); NOT a pass of the counters.\n";
        return 0;
    }
    return $rc ? 1 : 0;
}

if ( $mode eq 'check' ) {
# SM1545: ONLY A BASELINE CAPTURED ON THIS HOST. Another host's figures say nothing about this one,
# so the check refuses (exit 1), naming the capture command, and compares nothing.
    my ( $bfile, $refusal ) = baseline_for_check( $BASELINE_DEFAULT, '', 'perl tools/bench.pl --baseline' );
    if ( !defined $bfile ) {
        print {*STDERR} $refusal;
        exit 1;
    }
    $BASELINE = $bfile;
    open my $b, '<:raw', $BASELINE or die "$BASELINE: $!\n";
    my $base = decode_json( do { local $/; <$b> } ); close $b;
    my $tol  = $base->{tolerance} || $TOLERANCE;
    printf "baseline: captured %s on %s (perl %s), %s\n",
        $base->{captured_at} // 'unknown-date', $base->{host} // 'unknown-host',
        $base->{perl} // '?', $BASELINE;
    # SM342: TIME IS REPORTED, WORK IS CHECKED.
    #
    # The release manager's instruction, and it is the right shape: this should
    # be comparative - to see whether work has increased, or an optimisation
    # actually landed - rather than a pass/fail on a duration.
    #
    # A duration measured here says little about a contended shared disk, and
    # SM327 established that a 2x tolerance permits unbounded accretion anyway.
    # So every op's time is printed WITH its ratio to the baseline, for a human
    # to read, and no timing failure is raised. A count is different: it is
    # exact, it is the same on any machine, and an increase means the code is
    # doing more than it did. That is what fails.
    my ( @fail, @unbaselined, @slower, @faster );
    for my $op ( sort keys %result ) {
        my $b0 = $base->{ops}{$op};

        # SM340: an op with no baseline used to `next` in silence, so adding an
        # op to this file LOOKED like coverage and was not compared to anything.
        # That is the defect this gate exists to catch, living in the gate: the
        # run prints a number, the check says all ops are within tolerance, and
        # one of them was never checked. Say so instead.
        if ( !defined $b0 ) { push @unbaselined, $op; next }

        # A work counter: exact, host-independent, and the thing that decides.
        if ( $op =~ /^work_/ ) {
            push @fail,
                sprintf( "%s: %d, was %d - the code is doing MORE than it did",
                $op, $result{$op}, $b0 )
                if $result{$op} > $b0;
            push @faster,
                sprintf( "%s: %d, was %d", $op, $result{$op}, $b0 )
                if $result{$op} < $b0;
            next;
        }

        # A duration: reported with its ratio, never failed on. See above.
        my $ratio = $b0 ? ( $result{$op} / $b0 ) : 0;
        my $line  = sprintf( "  %-22s %8.1f ms  baseline %8.1f  %.2fx",
            $op, $result{$op}, $b0, $ratio );
        my $op_tol = $base->{tolerances}{$op} // $tol;
        if    ( $ratio >= $op_tol ) { push @slower, "$line   <- beyond tolerance" }
        elsif ( $ratio >= 1.15 )    { push @slower, $line }
        elsif ( $ratio <= 0.85 )    { push @faster, $line }
    }
    if (@unbaselined) {
        printf "NOT CHECKED (no baseline figure): %s\n", join( ', ', @unbaselined );
        print "  Capture one before relying on this gate for that op.\n";
    }
    if (@faster) { print "FASTER / LESS WORK than baseline:\n", map { "$_\n" } @faster }
    if (@slower) { print "SLOWER than baseline (reported, not failed):\n", map { "$_\n" } @slower }

# SM1496: the counters per surface. Run here so the one gate that runs bench.pl --check (the
# release gate, handoff --release) holds them, and before the exit below so both results show.
    my $crc = counters_gate();
    if (@fail) {
        print "WORK REGRESSION - the code is doing more than it did:\n",
            map { "  $_\n" } @fail;
        print "  A count is host-independent, so this is not a slow machine.\n";
        exit 1;
    }
    my $timed = scalar( grep { !/^work_/ } keys %result );
    my $work  = scalar( grep { /^work_/ } keys %result );
    printf "perf: %d timing(s) reported, %d work counter(s) checked%s\n",
        $timed, $work,
        ( @unbaselined ? sprintf( ', %d not checked', scalar @unbaselined ) : '' );
    exit 1 if $crc;
}

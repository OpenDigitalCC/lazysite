#!/usr/bin/perl
# SM1545: A BENCH FIGURE IS COMPARED ONLY WITH A BASELINE CAPTURED ON THE SAME HOST.
#
# The baselines (dist/config/bench-baseline.json and bench-counters-baseline.json) each name the host
# that captured them. tools/lib/BenchHost.pm picks the one that names THIS host - the shipped file, or
# the file beside it with the host in its name - and a check on a host with none REFUSES (exit 1),
# naming the baselines it found, the host each names and the command that captures one here. It never
# compares across hosts and never passes silently. A capture writes this host's file, so the shipped
# one (ai-dev's) stays. Here: the module, the counters gate driven with a stub's counters (no timing),
# and the wiring of tools/bench.pl.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP   qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();
use lib "$FindBin::Bin/../../tools/lib";
use BenchHost qw(this_host host_file named_host baseline_for_check baseline_for_capture);

sub put_json {
    my ( $file, $data ) = @_;
    open my $fh, '>', $file or die "$file: $!";
    print {$fh} encode_json($data);
    close $fh;
}
sub slurp { open my $f, '<', $_[0] or return ''; local $/; my $t = <$f>; close $f; $t }

my $me    = this_host();
my $other = "not-$me";

subtest 'the shipped baselines name the host that captured them: ai-dev' => sub {
    for my $f (qw(bench-baseline.json bench-counters-baseline.json)) {
        is( named_host("$root/dist/config/$f"), 'ai-dev', "$f names ai-dev" );
    }
};

subtest 'the baseline a check reads is the one that names this host' => sub {
    my $d   = tempdir( CLEANUP => 1 );
    my $def = "$d/bench-baseline.json";
    put_json( $def, { host => $other, ops => {} } );
    my ( $f, $msg ) = baseline_for_check( $def, '', 'perl tools/bench.pl --baseline' );
    ok( !defined $f, 'the shipped file names another host: no baseline for this one' );
    like( $msg, qr/\Q$me\E has no baseline of its own|this host is \Q$me\E and it has no baseline of its own/, 'the refusal names this host' );
    like( $msg, qr/\Q$def\E names host \Q$other\E/, '...the file it found and the host that file names' );
    like( $msg, qr/perl tools\/bench\.pl --baseline/, '...and the command that captures one here' );
    like( $msg, qr/Nothing was compared/, '...and says nothing was compared' );

    put_json( host_file( $def, $me ), { host => $me, ops => {} } );
    ( $f, $msg ) = baseline_for_check( $def, '', 'x' );
    is( $f, host_file( $def, $me ), 'this host\'s own file beside it is read' );
    like( $f, qr/bench-baseline\.\Q$me\E\.json$/, '...named for the host' );

    put_json( $def, { host => $me, ops => {} } );
    ( $f, $msg ) = baseline_for_check( $def, '', 'x' );
    is( $f, $def, 'the shipped file is read when it names this host' );

    put_json( $def, { ops => {} } );
    unlink host_file( $def, $me );
    ( $f, $msg ) = baseline_for_check( $def, '', 'x' );
    ok( !defined $f, 'a baseline that names no host is not compared with' );
    like( $msg, qr/names no host/, '...and says so' );

    unlink $def;
    ( $f, $msg ) = baseline_for_check( $def, '', 'perl tools/bench.pl --baseline' );
    ok( !defined $f, 'no file at all: refused' );
    like( $msg, qr/no baseline for host \Q$me\E .*take one with: perl tools\/bench\.pl --baseline/, '...with the command' );
};

subtest 'a capture writes this host\'s file, and leaves another host\'s baseline alone' => sub {
    my $d   = tempdir( CLEANUP => 1 );
    my $def = "$d/bench-baseline.json";
    is( baseline_for_capture($def), $def, 'no file yet: the default' );
    put_json( $def, { host => $me } );
    is( baseline_for_capture($def), $def, 'a default that names this host is rewritten' );
    put_json( $def, { host => $other } );
    is( baseline_for_capture($def), host_file( $def, $me ), 'a default that names another host is NOT overwritten: this host\'s file is' );
    is( baseline_for_capture( $def, "$d/given.json" ), "$d/given.json", 'a file asked for by name is the one written' );
    is( host_file( "$d/x.json", 'aidev-lzs-build-1' ), "$d/x.aidev-lzs-build-1.json", 'the build machine\'s file name' );
};

# --- the counters gate, driven with a stub's counters (t/tools/777's method) ---------------
TestHelper::cannot_run('taskset is not installed, so the counters wrapper cannot pin itself')
    unless grep { -x "$_/taskset" } split /:/, $ENV{PATH};
my $sh = "$root/tools/bench-surfaces.sh";
my $dd = tempdir( CLEANUP => 1 );
my $bf = "$dd/baseline.json";
my %row = ( 'page/cgi' => { execs => 1, failed_stats => 700, modules => 80, cpu_ms => 100 } );
sub counters_run {
    my (@args) = @_;
    put_json( "$dd/stub.json", { got => \%row, skip => {} } );
    local $ENV{BENCH_COUNTERS_STUB} = "$dd/stub.json";
    delete local $ENV{BENCH_SURFACES_CONSTRAINED};
    my $r = run_child( [ '/bin/bash', $sh, '--counters', '--counters-file', $bf, @args ], stderr => 'merge' );
    return ( $? >> 8, $r->{out} );
}

subtest 'the counters gate refuses a baseline from another host and compares nothing' => sub {
    my ( $rc, $out ) = counters_run('--baseline');
    is( $rc, 0, 'a baseline is captured here' ) or diag($out);
    is( decode_json( slurp($bf) )->{host}, $me, '...and names this host' );
    ( $rc, $out ) = counters_run('--check');
    is( $rc, 0, 'checked on the same host: passes' ) or diag($out);
    like( $out, qr/counter\(s\) checked on 1 surface/, '...and compared' );

    my $j = decode_json( slurp($bf) );
    $j->{host} = $other;
    put_json( $bf, $j );
    ( $rc, $out ) = counters_run('--check');
    is( $rc, 1, 'a baseline captured on another host: the check fails' ) or diag($out);
    like( $out, qr/this host is \Q$me\E and it has no baseline of its own/, 'saying this host has none' );
    like( $out, qr/\Q$bf\E names host \Q$other\E/, '...which baseline it found and the host it names' );
    like( $out, qr/bench-surfaces\.sh --counters --baseline/, '...and the capture command' );
    unlike( $out, qr/counter\(s\) checked|none above the baseline/, 'nothing was compared, and nothing passed' );
    unlike( $out, qr/page\/cgi\s+execs/, 'and nothing was even measured for it' );

    delete $j->{host};
    put_json( $bf, $j );
    ( $rc, $out ) = counters_run('--check');
    is( $rc, 1, 'a baseline that names no host is refused too' );
    like( $out, qr/names no host/, '...saying so' );
};

subtest 'tools/bench.pl compares only with this host\'s baseline' => sub {
    my $src = slurp("$root/tools/bench.pl");
    like( $src, qr/baseline_for_check\(\s*\$BASELINE_DEFAULT/, 'its check asks for the baseline of this host' );
    like( $src, qr/exit 1;/,                                   'and exits 1 on none' );
    like( $src, qr/\$BASELINE = baseline_for_capture\(/, 'a capture writes this host\'s file' );
    unlike( $src, qr/WARNING: baseline host differs/, 'the old warning that compared across hosts is gone' );
    my $surf = slurp("$root/tools/bench-surfaces.pl");
    unlike( $surf, qr/WARNING the baseline host differs/, 'so is the counters gate\'s' );
};

done_testing();

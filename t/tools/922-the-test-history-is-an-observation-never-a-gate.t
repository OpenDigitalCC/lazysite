#!/usr/bin/perl
# SM1548: the test history is an observation, never a gate. A suite's result must not depend on the
# recorder. In a scratch tree whose tools/ lacks tools/lib/TestHistory.pm (a rig that copied only some
# tools), heavy_limits leaves the formatter off, prints ONE line on stderr saying recording is off and
# why, and prove runs every test as usual. No history is written. That line is not a skip of any test.
# The same tree with the recorder copied in records as before (the control).
#
# Sabotage: make heavy_limits give `--formatter TestHistory` without the check, and the prove in the
# bare tree dies with "Can't load TestHistory" and runs nothing.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use File::Copy qw(copy);
use Cwd        qw(getcwd);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();

sub spit {
    my ( $p, $t ) = @_;
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
}

# A scratch tree: heavy-lock.sh and the per-file limit, a runner that does what suite.sh does with
# them, and two stub test files, one of which fails.
sub tree {
    my ($with_recorder) = @_;
    my $d = tempdir( CLEANUP => 1 );
    make_path( "$d/tools/lib/TestHistory", "$d/t" );
    copy( "$root/tools/$_", "$d/tools/$_" ) or die "$_: $!" for qw(heavy-lock.sh test-file-limit.sh);
    chmod 0755, "$d/tools/test-file-limit.sh";
    if ($with_recorder) {
        copy( "$root/tools/lib/$_", "$d/tools/lib/$_" ) or die "$_: $!" for qw(TestHistory.pm TestHistory/Store.pm TestHistory/Log.pm);
    }
    spit( "$d/tools/run.sh", <<'SH' );
#!/bin/bash
here=$(cd "$(dirname "$0")" && pwd)
. "$here/heavy-lock.sh"
heavy_limits 5m
cd "$here/.." || exit 2
$HEAVY_RUN prove $HEAVY_PROVE_EXEC $HEAVY_PROVE_RECORD -l t/
SH
    spit( "$d/t/a-pass.t", "use Test::More tests => 2; ok(1); ok(1);\n" );
    spit( "$d/t/b-fail.t", "use Test::More tests => 2; ok(1); ok(0);\n" );
    return $d;
}

sub run_tree {
    my ( $d, $store ) = @_;
    delete local @ENV{ grep { /^LAZYSITE_/ } keys %ENV };
    delete local $ENV{PERL5LIB};    # the real tree's tools/lib must not rescue the bare one
    local $ENV{LAZYSITE_TEST_HISTORY}    = $store;
    local $ENV{LAZYSITE_TEST_RUN_KIND}   = 'local';
    local $ENV{LAZYSITE_SUITE_JOBS}      = 1;
    return run_child( [ 'bash', "$d/tools/run.sh" ], stderr => 'merge' );
}

# No recorder in the tree.
{
    my $d     = tree(0);
    my $store = "$d/store";
    my $r     = run_tree( $d, $store );
    unlike( $r->{out}, qr/Can't locate TestHistory|Can't load TestHistory/, 'prove does not die for want of the formatter' ) or diag( $r->{out} );
    like( $r->{out}, qr/t\/a-pass\.t\s*\.+\s*ok/,        'the passing file ran' );
    like( $r->{out}, qr/t\/b-fail\.t\b.*Failed 1\/2/s,    'the failing file ran, and failed as it should' );
    is( $r->{status} >> 8, 1, 'the run fails because a test failed, not because of the recorder' );
    my @off = grep { /recording is off/ } split /\n/, $r->{out};
    is( scalar @off, 1, 'ONE line says recording is off' ) or diag( $r->{out} );
    like( $off[0] // '', qr/TestHistory\.pm is missing/, 'and why' );
    like( $off[0] // '', qr/every test still runs/,      'and that no test is skipped' );
    ok( !-e $store, 'no history is written' );
}

# A recorder that is there but does not load.
{
    my $d = tree(0);
    spit( "$d/tools/lib/TestHistory.pm", "package TestHistory;\ndie 'broken';\n1;\n" );
    my $r = run_tree( $d, "$d/store" );
    like( $r->{out}, qr/t\/a-pass\.t\s*\.+\s*ok/, 'a recorder that does not load: the tests run' ) or diag( $r->{out} );
    my @off = grep { /recording is off/ } split /\n/, $r->{out};
    is( scalar @off, 1, 'one line' );
    like( $off[0] // '', qr/does not load/, 'saying it does not load' );
    ok( !-e "$d/store", 'no history is written' );
}

# Control: the recorder copied in, the same tree records and says nothing.
{
    my $d     = tree(1);
    my $store = "$d/store";
    my $r     = run_tree( $d, $store );
    unlike( $r->{out}, qr/recording is off/, 'with the recorder in the tree there is no such line' ) or diag( $r->{out} );
    my @tsv = glob("$store/????-??.tsv");
    is( scalar @tsv, 1, 'and the history is written' );
}

done_testing();

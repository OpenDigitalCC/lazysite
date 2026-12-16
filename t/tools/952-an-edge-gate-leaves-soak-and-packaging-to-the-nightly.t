#!/usr/bin/perl
# n1004: AN EDGE OR BETA GATE LEAVES THE SOAK AND PACKAGING TIERS TO THE NIGHTLY.
#
# Owner, 16 December 2026: "waiting tests are soak, not release"; performance and quality go to soak;
# edge keeps the security tests. t/tiers/soak.list and t/tiers/packaging.list name the files; on edge
# and beta tools/release.sh gate exports LAZYSITE_SKIP_TIERS for each tier whose list the staged tree
# has, tools/test-file-limit.sh reports a listed file as skipped, the receipt's suite line says so, and
# the bench is not run. Without the variable (the nightly) every file runs.
#
# Two halves: the wrapper alone, in a scratch tree; and the REAL release.sh in the scratch repository
# of t/lib/ReleaseRig.pm, whose suite is run by the real prove through the real wrapper.
# Sabotage: drop the LAZYSITE_SKIP_TIERS loop from tools/test-file-limit.sh and the first and third
# subtests fail (the soak file runs).
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(run_cmd repo_root);
use ReleaseRig qw(spit slurp git rig_repo rig_release);

plan skip_all => 'setsid missing' unless grep { -x "$_/setsid" } split /:/, $ENV{PATH};

delete @ENV{ grep { /^LAZYSITE_(?:SUITE_|GATE_|HEAVY_|SKIP_TIERS|TIER)/ } keys %ENV };
$ENV{LAZYSITE_HOST_SHARED} = 1;

my $root = repo_root();
my $wrap = "$root/tools/test-file-limit.sh";

# ---- the wrapper -------------------------------------------------------------------
my $w = tempdir( CLEANUP => 1 );
make_path("$w/t/tiers");
spit( "$w/t/a.t", "print qq{1..1\\nok 1 - a ran\\n};\n" );
spit( "$w/t/b.t", "print qq{1..1\\nok 1 - b ran\\n};\n" );
spit( "$w/t/tiers/soak.list", "# comment\nt/a.t   # a timing check\n" );
sub wrap {
    my ( $env, $file ) = @_;
    local @ENV{ keys %$env } = values %$env;
    my $out = run_cmd( 'bash', '-c', 'cd "$1" && bash "$2" "$3" 2>&1', 'x', $w, $wrap, $file );
    return ( $? >> 8, $out );
}

subtest 'the wrapper skips a file of a named tier, and only then' => sub {
    my ( $rc, $out ) = wrap( { LAZYSITE_SKIP_TIERS => 'soak' }, 't/a.t' );
    is( $rc, 0, 'a listed file: exit 0' );
    like( $out, qr/^1\.\.0 # SKIP in the soak tier \(t\/tiers\/soak\.list\): the nightly runs it$/m, 'reported as skipped, naming the tier' );
    ( $rc, $out ) = wrap( { LAZYSITE_SKIP_TIERS => 'soak' }, 't/b.t' );
    like( $out, qr/ok 1 - b ran/, 'a file not listed runs' );
    ( $rc, $out ) = wrap( {}, 't/a.t' );
    like( $out, qr/ok 1 - a ran/, 'with no tier named, the listed file runs (the nightly)' );
};

subtest 'a bad tier name or a missing list refuses, never skips silently' => sub {
    my ( $rc, $out ) = wrap( { LAZYSITE_SKIP_TIERS => 'so/ak' }, 't/a.t' );
    is( $rc, 2, 'a name that is not lower-case letters: exit 2' );
    like( $out, qr/LAZYSITE_SKIP_TIERS names tiers in lower-case letters/, '...saying so' );
    ( $rc, $out ) = wrap( { LAZYSITE_SKIP_TIERS => 'soak packaging' }, 't/b.t' );
    is( $rc, 2, 'a tier with no list: exit 2' );
    like( $out, qr/names 'packaging', and \S+packaging\.list is missing/, '...naming it' );
};

subtest 'n1006: the skip stops at the file the wrapper runs; that file\'s own runs never see it' => sub {
    spit( "$w/t/c.t", "my \$v = exists \$ENV{LAZYSITE_SKIP_TIERS} ? 'set' : 'unset'; print qq{1..1\\nok 1 - c sees \$v\\n};\n" );
    my ( $rc, $out ) = wrap( { LAZYSITE_SKIP_TIERS => 'soak' }, 't/c.t' );
    is( $rc, 0, 'a file not listed runs' );
    like( $out, qr/ok 1 - c sees unset/, '...without LAZYSITE_SKIP_TIERS, so a prove it starts in a tree of its own has no tier to look for' );
};

# ---- the gate ----------------------------------------------------------------------
my $LOG = tempdir( CLEANUP => 1 ) . '/runs';
my %TIERED = (
    't/unit/01-a-timing-check.t' => "open my \$f, '>>', \$ENV{STUB_RUN_LOG} or die; print {\$f} \"soak\\n\"; close \$f; print qq{1..1\\nok 1\\n};\n",
    't/unit/02-a-deb-parity.t'   => "open my \$f, '>>', \$ENV{STUB_RUN_LOG} or die; print {\$f} \"packaging\\n\"; close \$f; print qq{1..1\\nok 1\\n};\n",
    't/tiers/soak.list'          => "t/unit/01-a-timing-check.t\n",
    't/tiers/packaging.list'     => "t/unit/02-a-deb-parity.t\n",
);
sub gate {
    my ( $d, @a ) = @_;
    unlink $LOG;
    my ( $rc, $out ) = rig_release( $d, { STUB_RUN_LOG => $LOG }, 'gate', '0.1.1', '--commit', git( $d, 'rev-parse', 'main' ), @a );
    return ( $rc, $out, slurp($LOG), slurp("$d/tmp/release-gate/0.1.1/receipt") );
}

subtest 'an edge gate skips both tiers, says so, and runs no bench' => sub {
    my $d = rig_repo( base => \%TIERED );
    my ( $rc, $out, $runs, $r ) = gate($d);
    is( $rc, 0, 'the gate passes' ) or return diag($out);
    like( $runs, qr/^suite$/m, 'the suite ran' );
    unlike( $runs, qr/^soak$/m, 'the soak file did not' );
    unlike( $runs, qr/^packaging$/m, 'nor the packaging file' );
    like( $out, qr/edge - the soak packaging tiers \(t\/tiers\/\) are left to the nightly/, 'the gate says so' );
    like( $r, qr/^suite=full; edge: the soak packaging tiers are left to the nightly$/m, 'and so does the receipt' );
    like( $out, qr/bench\.pl --check: left to the nightly on edge/, 'the bench is left to the nightly' );
    like( slurp("$d/tmp/release-gate/0.1.1/bench.txt"), qr/not run/, '...and its record says not run' );
};

subtest 'a beta gate does the same' => sub {
    my $d = rig_repo( base => \%TIERED );
    my ( $rc, $out, $runs, $r ) = gate( $d, '--beta' );
    is( $rc, 0, 'the gate passes' ) or return diag($out);
    unlike( $runs, qr/^(?:soak|packaging)$/m, 'neither tier ran' );
    like( $r, qr/^suite=full; beta: the soak packaging tiers are left to the nightly$/m, 'the receipt says so' );
};

subtest 'a tree with no tier lists runs everything, as before' => sub {
    my %plain = %TIERED;
    delete @plain{qw(t/tiers/soak.list t/tiers/packaging.list)};
    my $d = rig_repo( base => \%plain );
    my ( $rc, $out, $runs, $r ) = gate($d);
    is( $rc, 0, 'the gate passes' ) or return diag($out);
    like( $runs, qr/^soak$/m,      'the timing file ran' );
    like( $runs, qr/^packaging$/m, 'and the parity file' );
    like( $r, qr/^suite=full$/m, 'the receipt\'s suite line is unchanged' );
};

done_testing();

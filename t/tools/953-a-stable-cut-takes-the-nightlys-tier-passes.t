#!/usr/bin/perl
# n1005: A STABLE CUT TAKES THE NIGHTLY'S TIER PASSES.
#
# Owner, 16 December 2026: a stable cut does not itself wait for the soak and packaging tests
# (t/tiers/*.list); it must know they HAVE passed on a version. The gate leaves both tiers to the
# nightly on every channel; `release.sh build` of a stable asks the test history, through
# `tools/test-history.pl tier-evidence`, whether the nightly passed every listed file on a commit
# between the previous stable release and the gated one, and refuses when it did not. There is no
# bypass.
#
# Three parts: tier-evidence alone, against a scratch git repository and a scratch history store;
# a stable gate through the real release.sh in the scratch repository of t/lib/ReleaseRig.pm; and a
# stable build through it, refused without the evidence and made with it.
# Sabotage: make the build's evidence check always pass (or the tool report every file as passed) and
# the unit subtests and the refusal subtest fail.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(run_cmd repo_root);
use ReleaseRig qw(spit slurp git commit rig_repo rig_release rig_receipt rig_notes rig_tags);

plan skip_all => 'setsid missing' unless grep { -x "$_/setsid" } split /:/, $ENV{PATH};

delete @ENV{ grep { /^LAZYSITE_(?:SUITE_|GATE_|HEAVY_|SKIP_TIERS|TIER|TEST_HISTORY)/ } keys %ENV };
$ENV{LAZYSITE_HOST_SHARED} = 1;

my $root = repo_root();
BEGIN { unshift @INC, "$FindBin::Bin/../../tools/lib" }
require TestHistory::Store;
my $tool = "$root/tools/test-history.pl";

sub rows {
    my ( $store, @rows ) = @_;
    TestHistory::Store::append( $store, map { [ '2026-12-16T10:00:00Z', 'nightly', 'build-host', @$_[ 0, 1, 2 ], 1, '0.5' ] } @rows );
}

# ---- tier-evidence alone -----------------------------------------------------------
my $r = tempdir( CLEANUP => 1 );
git( $r, 'init', '-q', '-b', 'main' );
git( $r, 'config', 'user.email', 't@example.invalid' );
git( $r, 'config', 'user.name',  't' );
my @c;
for my $n ( 1 .. 4 ) {
    spit( "$r/f", "$n\n" );
    push @c, commit( $r, "c$n" );
}
git( $r, 'tag', 'v-since', $c[1] );                    # c2 is the previous stable release
git( $r, 'checkout', '-q', '-b', 'side', $c[1] );
spit( "$r/side", "s\n" );
my $side = commit( $r, 'side' );
git( $r, 'checkout', '-q', 'main' );
my $lists = tempdir( CLEANUP => 1 );
spit( "$lists/soak.list",      "# the timing files\nt/a.t   # one\n\nt/b.t\n" );
spit( "$lists/packaging.list", "t/c.t\n" );
my @LISTS = ( "$lists/soak.list", "$lists/packaging.list" );

sub evidence {
    my ( $store, @a ) = @_;
    my $out = run_cmd( $^X, $tool, '--store', $store, 'tier-evidence', @a );
    return ( $? >> 8, $out );
}
sub tier {
    my ( $store, $since ) = @_;
    return evidence( $store, '--repo', $r, '--target', $c[3], '--since', $since // 'v-since', @LISTS );
}

subtest 'every file passed on an ancestor since the tag: exit 0' => sub {
    my $s = tempdir( CLEANUP => 1 );
    rows( $s, [ $c[2], 't/a.t', 'pass' ], [ $c[3], 't/b.t', 'pass' ], [ $c[1], 't/c.t', 'pass' ] );
    my ( $rc, $out ) = tier($s);
    is( $rc, 0, 'exit 0' ) or diag($out);
    is( $out, "tier evidence: 3 of 3 files passed since v-since\n", 'the summary line, and no file named' );
};

subtest 'a file that passed only before the tag lacks evidence: exit 1, named' => sub {
    my $s = tempdir( CLEANUP => 1 );
    rows( $s, [ $c[2], 't/a.t', 'pass' ], [ $c[3], 't/b.t', 'pass' ], [ $c[0], 't/c.t', 'pass' ] );
    my ( $rc, $out ) = tier($s);
    is( $rc, 1, 'exit 1' );
    like( $out, qr/^no pass: t\/c\.t \(since v-since\)$/m, 'the file is named' );
    unlike( $out, qr/no pass: t\/[ab]\.t/, 'the others are not' );
    like( $out, qr/^tier evidence: 2 of 3 files passed since v-since$/m, 'the summary counts them' );
};

subtest 'a pass on a side branch, or after the target, is not evidence' => sub {
    my $s = tempdir( CLEANUP => 1 );
    rows( $s, [ $c[2], 't/a.t', 'pass' ], [ $c[2], 't/c.t', 'pass' ], [ $side, 't/b.t', 'pass' ] );
    my ( $rc, $out ) = tier($s);
    is( $rc, 1, 'exit 1' );
    like( $out, qr/^no pass: t\/b\.t /m, 'the side-branch pass does not count' );
    ( $rc, $out ) = evidence( $s, '--repo', $r, '--target', $c[2], '--since', 'v-since', @LISTS );
    like( $out, qr/^no pass: t\/b\.t /m, 'nor does it for an earlier target' );
    rows( $s, [ $c[3], 't/b.t', 'pass' ] );
    ( $rc, $out ) = evidence( $s, '--repo', $r, '--target', $c[2], '--since', 'v-since', @LISTS );
    like( $out, qr/^no pass: t\/b\.t /m, 'a pass after the target does not count' );
};

subtest 'an unknown commit is no evidence, and no crash' => sub {
    my $s = tempdir( CLEANUP => 1 );
    rows( $s, [ 'deadbeef' x 5, 't/a.t', 'pass' ], [ 'unknown', 't/b.t', 'pass' ], [ '-', 't/c.t', 'pass' ] );
    my ( $rc, $out ) = tier($s);
    is( $rc, 1, 'exit 1' );
    like( $out, qr/^tier evidence: 0 of 3 files passed since v-since$/m, 'none of the three counts' );
    unlike( $out, qr/fatal|at \S+ line \d+/, 'git said nothing, perl died nowhere' );
};

subtest 'a fail, skip or timeout row is not evidence; a pass after a fail is' => sub {
    my $s = tempdir( CLEANUP => 1 );
    rows( $s, [ $c[2], 't/a.t', 'fail' ], [ $c[2], 't/b.t', 'skip' ], [ $c[2], 't/c.t', 'timeout' ] );
    my ( $rc, $out ) = tier($s);
    is( $rc, 1, 'exit 1' );
    like( $out, qr/^tier evidence: 0 of 3 /m, 'no pass, no evidence' );
    rows( $s, [ $c[3], 't/a.t', 'pass' ] );
    ( $rc, $out ) = tier($s);
    like( $out, qr/^tier evidence: 1 of 3 /m, 'a later pass of one file counts for it' );
};

subtest 'an empty store, an empty list and a file named twice' => sub {
    my $s = tempdir( CLEANUP => 1 );
    spit( "$lists/dup.list", "t/a.t\nt/a.t\n" );
    my ( $rc, $out ) = evidence( $s, '--repo', $r, '--target', $c[3], '--since', 'v-since', "$lists/dup.list" );
    is( $rc, 1, 'no store rows: exit 1' );
    like( $out, qr/^tier evidence: 0 of 1 files/m, 'a file named twice is counted once' );
};

subtest 'bad arguments exit 2' => sub {
    my $s = tempdir( CLEANUP => 1 );
    for my $case (
        [ 'no arguments',   [] ],
        [ 'no list',        [ '--repo', $r, '--target', $c[3], '--since', 'v-since' ] ],
        [ 'no --since',     [ '--repo', $r, '--target', $c[3], @LISTS ] ],
        [ 'no --repo',      [ '--target', $c[3], '--since', 'v-since', @LISTS ] ],
        [ 'a target that is no commit', [ '--repo', $r, '--target', 'nonesuch', '--since', 'v-since', @LISTS ] ],
        [ 'a since that is no commit',  [ '--repo', $r, '--target', $c[3], '--since', 'nonesuch', @LISTS ] ],
        [ 'a list that is missing',     [ '--repo', $r, '--target', $c[3], '--since', 'v-since', "$lists/none.list" ] ],
        [ 'a ref that is an option',    [ '--repo', $r, '--target', '--help', '--since', 'v-since', @LISTS ] ],
        )
    {
        my ( $rc, $out ) = evidence( $s, @{ $case->[1] } );
        is( $rc, 2, $case->[0] ) or diag($out);
    }
};

# ---- the real release.sh -----------------------------------------------------------
my %TIERED = (
    't/unit/01-a-timing-check.t' => "open my \$f, '>>', \$ENV{STUB_RUN_LOG} or die; print {\$f} \"soak\\n\"; close \$f; print qq{1..1\\nok 1\\n};\n",
    't/unit/02-a-deb-parity.t'   => "open my \$f, '>>', \$ENV{STUB_RUN_LOG} or die; print {\$f} \"packaging\\n\"; close \$f; print qq{1..1\\nok 1\\n};\n",
    't/tiers/soak.list'          => "t/unit/01-a-timing-check.t\n",
    't/tiers/packaging.list'     => "t/unit/02-a-deb-parity.t\n",
);
my $LOG = tempdir( CLEANUP => 1 ) . '/runs';

subtest 'a stable gate skips both tiers and says so; the bench still runs' => sub {
    my $d = rig_repo( base => \%TIERED );
    unlink $LOG;
    my $hist = tempdir( CLEANUP => 1 );
    my ( $rc, $out ) = rig_release( $d, { STUB_RUN_LOG => $LOG, LAZYSITE_TEST_HISTORY => $hist }, 'gate', '0.1.1', '--commit', git( $d, 'rev-parse', 'main' ), '--final' );
    is( $rc, 0, 'the gate passes' ) or return diag($out);
    my $runs = slurp($LOG);
    like( $runs, qr/^suite$/m, 'the suite ran' );
    unlike( $runs, qr/^(?:soak|packaging)$/m, 'neither tier ran' );
    like( $out, qr/stable - the soak packaging tiers \(t\/tiers\/\) are left to the nightly/, 'the gate says so' );
    like( slurp("$d/tmp/release-gate/0.1.1/receipt"), qr/^suite=full; stable: the soak packaging tiers are left to the nightly$/m, 'and so does the receipt' );
    like( $out, qr/^==> bench\.pl --check$/m, 'the bench still runs on a stable gate' );
};

my @TOOLS = ('test-history.pl');
sub stable_build {
    my ( $d, $hist ) = @_;
    return rig_release( $d, { LAZYSITE_TEST_HISTORY => $hist }, 'build', '0.1.1', '--notes', rig_notes(), '--final' );
}

subtest 'a stable build refuses without the nightly\'s passes, naming the files, and writes nothing' => sub {
    my $d = rig_repo( base => \%TIERED, tools => \@TOOLS );
    rig_receipt( $d, channel => 'stable' );
    my $hist = tempdir( CLEANUP => 1 );
    my $main = git( $d, 'rev-parse', 'main' );
    rows( $hist, [ $main, 't/unit/01-a-timing-check.t', 'pass' ] );    # the packaging file has none
    my ( $rc, $out ) = stable_build( $d, $hist );
    is( $rc, 1, 'the build is refused' );
    like( $out, qr/no pass: t\/unit\/02-a-deb-parity\.t \(since [0-9a-f]{40}\)/, 'it names the file with no pass' );
    unlike( $out, qr/no pass: t\/unit\/01-/, 'and not the one that has one' );
    like( $out, qr/the nightly has not yet passed them/, 'it says the nightly has not passed them' );
    like( $out, qr/An edge or beta build does not need this/, 'and that edge and beta do not need it' );
    is( rig_tags($d), '', 'nothing is tagged' );
    is( git( $d, 'rev-parse', 'main' ), $main, 'main did not move' );
};

subtest 'a stable build with the passes proceeds' => sub {
    my $d = rig_repo( base => \%TIERED, tools => \@TOOLS );
    rig_receipt( $d, channel => 'stable' );
    my $hist = tempdir( CLEANUP => 1 );
    my $main = git( $d, 'rev-parse', 'main' );
    rows( $hist, [ $main, 't/unit/01-a-timing-check.t', 'pass' ], [ $main, 't/unit/02-a-deb-parity.t', 'pass' ] );
    my ( $rc, $out ) = stable_build( $d, $hist );
    is( $rc, 0, 'the build passes' ) or return diag($out);
    like( $out, qr/tier evidence: 2 of 2 files passed since/, 'it says what it found' );
    is( rig_tags($d), 'v0.1.1', 'the release is tagged' );
};

subtest 'a stable build of a tree with no tier lists is not asked; an edge build never is' => sub {
    my $d = rig_repo( tools => \@TOOLS );
    rig_receipt( $d, channel => 'stable' );
    my ( $rc, $out ) = stable_build( $d, tempdir( CLEANUP => 1 ) );
    is( $rc, 0, 'an old tree: the build passes' ) or diag($out);
    unlike( $out, qr/tier evidence/, 'and asks nothing' );
    my $e = rig_repo( base => \%TIERED, tools => \@TOOLS );
    rig_receipt($e);
    ( $rc, $out ) = rig_release( $e, { LAZYSITE_TEST_HISTORY => tempdir( CLEANUP => 1 ) }, 'build', '0.1.1', '--notes', rig_notes() );
    is( $rc, 0, 'an edge build with no passes at all: passes' ) or diag($out);
    unlike( $out, qr/tier evidence/, 'and asks nothing' );
};

subtest 'there is no bypass' => sub {
    my $d = rig_repo( base => \%TIERED, tools => \@TOOLS );
    rig_receipt( $d, channel => 'stable' );
    my ( $rc, $out ) = rig_release( $d, { LAZYSITE_TEST_HISTORY => tempdir( CLEANUP => 1 ), LAZYSITE_TIER_EVIDENCE => 'skip' },
        'build', '0.1.1', '--notes', rig_notes(), '--final' );
    is( $rc, 1, 'LAZYSITE_TIER_EVIDENCE=skip changes nothing' );
    unlike( slurp("$root/tools/release.sh"), qr/LAZYSITE_TIER_EVIDENCE/, 'and release.sh does not read it' );
};

done_testing();

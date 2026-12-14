#!/usr/bin/perl
# SM1549: THE MONTHLY TIER IS SKIPPED BY THE SUITE AND RUN BY --tier monthly.
#
# t/tiers/monthly.list names the test files the suite does not run every night (a file with no unique
# coverage and no recent failure that is still worth running now and then; a move into it needs the
# release manager's approval). It ships empty. Every runner hands prove `--exec tools/test-file-limit.sh`
# (tools/heavy-lock.sh), and that wrapper is the ONE place the list is applied: a file named there is
# reported `1..0 # SKIP`; LAZYSITE_TIER=monthly turns it round (only those files run); LAZYSITE_TIER=all runs
# everything. tools/integration-suite-remote.sh --tier monthly asks the build machine for the monthly tier
# (build-run's fourth word).
#
# Sabotage: make test-file-limit.sh ignore the list (`IN_LIST=no` always) and the "skipped" subtest fails.
use strict;
use warnings;
use Test::More;
use File::Copy qw(copy);
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);
use OvernightRig qw(scratch slurp spit);

delete @ENV{ grep { /^(?:LAZYSITE_(?:TIER|MONTHLY_LIST|NIGHTLY_|INTEGRATION_|DISPATCHER_|TEST_FILE_LIMIT)|STUB_)/ } keys %ENV };
my $root = repo_root();

subtest 'the list ships empty, with a header that says what goes there' => sub {
    my $text = slurp("$root/t/tiers/monthly.list");
    ok( length $text, 't/tiers/monthly.list exists' );
    like( $text, qr/\A#/, 'it starts with a comment' );
    like( $text, qr/release manager's\s*(?:\#\s*)?approval/i, '...that says a move needs the release manager\'s approval' );
    my @named = grep { /\S/ && !/^\s*#/ } split /\n/, $text;
    my @gone = grep { ( my $f = $_ ) =~ s/\s*#.*//; $f =~ s/\s+$//; !-f "$root/$f" } @named;
    is_deeply( \@gone, [], 'every file it names exists (it names ' . scalar(@named) . ')' );
};

# A scratch tree with the real wrapper, two test files that leave a mark when they run, and a list.
my $d = tempdir( CLEANUP => 1 );
mkdir "$d/tools";
mkdir "$d/t";
mkdir "$d/t/tiers";
copy( "$root/tools/test-file-limit.sh", "$d/tools/test-file-limit.sh" ) or die $!;
chmod 0755, "$d/tools/test-file-limit.sh";
spit( "$d/t/m.t", "open my \$f, '>>', 'ran.log'; print \$f \"m\\n\"; close \$f; print qq{1..1\\nok 1\\n};\n" );
spit( "$d/t/n.t", "open my \$f, '>>', 'ran.log'; print \$f \"n\\n\"; close \$f; print qq{1..1\\nok 1\\n};\n" );
spit( "$d/t/tiers/monthly.list", "# the monthly tier\n# t/n.t is named in this comment and must NOT be skipped\nt/m.t   # a trailing comment\n" );

# Run the wrapper for FILES (as prove would, one file each) in $d; returns the marks left and the outputs.
sub runs {
    my ( $env, @files ) = @_;
    unlink "$d/ran.log";
    local @ENV{ keys %{$env} } = values %{$env};
    my @out;
    for my $f (@files) {
        my $r = run_child( [ 'sh', '-c', "cd '$d' && exec bash tools/test-file-limit.sh '$f'" ], stderr => 'merge' );
        push @out, [ $f, $r->{status} >> 8, $r->{out} ];
    }
    return ( join( '', split( /\n/, slurp("$d/ran.log") ) ), @out );
}

subtest 'a file in the list is skipped by the suite, and the others run' => sub {
    my ( $ran, @o ) = runs( {}, 't/m.t', 't/n.t' );
    is( $ran, 'n', 'only n.t ran' );
    like( $o[0][2], qr/^1\.\.0 # SKIP in the monthly tier/m, 'm.t is reported as a skip, which prove counts as a pass' );
    is( $o[0][1], 0, 'with exit 0' );
    like( $o[1][2], qr/^ok 1$/m, 'n.t ran' );
    ( $ran, @o ) = runs( {}, "$d/t/m.t" );
    is( $ran, '', 'an absolute path is matched as well' );
    ( $ran, @o ) = runs( {}, './t/m.t' );
    is( $ran, '', '...and ./t/m.t' );
};

subtest 'LAZYSITE_TIER=monthly runs only the list; =all runs everything' => sub {
    my ( $ran, @o ) = runs( { LAZYSITE_TIER => 'monthly' }, 't/m.t', 't/n.t' );
    is( $ran, 'm', 'only m.t ran' );
    like( $o[1][2], qr/^1\.\.0 # SKIP not in the monthly tier/m, 'n.t is the skip' );
    ( $ran, @o ) = runs( { LAZYSITE_TIER => 'all' }, 't/m.t', 't/n.t' );
    is( $ran, 'mn', 'LAZYSITE_TIER=all: both ran' );
    my $other = "$d/other.list";
    spit( $other, "t/n.t\n" );
    ( $ran, @o ) = runs( { LAZYSITE_MONTHLY_LIST => $other }, 't/m.t', 't/n.t' );
    is( $ran, 'm', 'LAZYSITE_MONTHLY_LIST names another list' );
    ( $ran, @o ) = runs( { LAZYSITE_MONTHLY_LIST => "$d/no-such.list" }, 't/m.t', 't/n.t' );
    is( $ran, 'mn', 'a list that is not there skips nothing' );
};

subtest 'prove, run as every runner runs it, skips the listed file' => sub {
    unlink "$d/ran.log";
    my $r = run_child( [ 'sh', '-c', "cd '$d' && prove --exec '$d/tools/test-file-limit.sh' t/m.t t/n.t" ], stderr => 'merge', timeout => 120 );
    is( $r->{status}, 0, 'prove passes' ) or diag( $r->{out} );
    is( join( '', split( /\n/, slurp("$d/ran.log") ) ), 'n', 'only n.t ran' );
    like( $r->{out}, qr{t/m\.t \.\. skipped}, 'and prove names m.t as skipped' ) or diag( $r->{out} );
};

subtest 'every heavy runner gives prove the wrapper, so the list is applied in one place' => sub {
    my $hl = slurp("$root/tools/heavy-lock.sh");
    like( $hl, qr{HEAVY_PROVE_EXEC="--exec \$_HEAVY_LOCK_DIR/test-file-limit\.sh"}, 'heavy-lock.sh sets HEAVY_PROVE_EXEC to the wrapper' );
    for my $f (qw(suite.sh release.sh)) {
        my $t = slurp("$root/tools/$f");
        like( $t, qr/prove \$HEAVY_PROVE_EXEC/, "tools/$f runs prove with it" );
    }
};

# integration-suite-remote.sh in the n989 rig, its fake dispatcher recording the calls.
sub remote {
    my (@args) = @_;
    my $r = scratch( 't/a.t' => 'true' );
    local $ENV{PATH}                           = "$r/bin:$ENV{PATH}";
    local $ENV{STUB_CALLS}                     = "$r/calls";
    local $ENV{STUB_DIR}                       = "$r/stub";
    local $ENV{LAZYSITE_DISPATCHER_PUSH}       = "$r/stub/push";
    local $ENV{LAZYSITE_DISPATCHER_RUN}        = "$r/stub/run";
    local $ENV{LAZYSITE_DISPATCHER_WAIT}       = "$r/stub/wait";
    local $ENV{LAZYSITE_INTEGRATION_PAUSE}     = 0;
    local $ENV{LAZYSITE_INTEGRATION_WAIT_SECS} = 5;
    my $c = run_child(
        [ 'bash', "$r/tools/integration-suite-remote.sh", '--ref', 'main', '--result', "$r/res", '--out-log', "$r/out.log", '--log', "$r/log", @args ],
        stderr => 'merge'
    );
    return ( $c->{status} >> 8, $c->{out}, slurp("$r/calls"), slurp("$r/log") );
}

subtest 'integration-suite-remote.sh --tier monthly asks the build machine for the monthly tier' => sub {
    my ( $rc, $out, $calls, $log ) = remote( '--tier', 'monthly' );
    is( $rc, 0, 'exit 0' ) or diag( $out, $log );
    like( $calls, qr/^DISPATCH run --async lazysite aidev-ctr-1 lazysite-run build-run integration-\w+\.tar\.gz main 4 monthly$/m, 'build-run gets `monthly` as its fourth word' );
    like( $log, qr/monthly suite on aidev-ctr-1/, 'the log names the tier' );
    ( $rc, $out, $calls ) = remote();
    is( $rc, 0, 'without --tier: exit 0' ) or diag($out);
    like( $calls, qr/build-run integration-\w+\.tar\.gz main 4$/m, 'build-run is asked for the whole suite, no tier word' );
    ( $rc, $out, $calls ) = remote( '--tier', 'weekly' );
    is( $rc, 2, 'a tier that is not monthly is refused' );
    unlike( $calls, qr/DISPATCH/, '...before any dispatcher call' );
};

done_testing;

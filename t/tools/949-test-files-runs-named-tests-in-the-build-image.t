#!/usr/bin/perl
# n998: test-files (tools/build-host/bin) runs ONLY the named test files in lazysite's build image, the way
# gate-run runs the gate: it prints `run: ID (SHA, N files)`, `heavy: ...`, `test-files exit N after S s`, the
# log line and the log between `==== log ====` and `==== end log ====`; it writes no receipt and nothing under
# the gate's repository; it takes the gate's lock; its checkout is removed; its exit is prove's.
# Stub docker and stub bundle (t/lib/BuildHostRig.pm); NO REAL DOCKER IS CALLED.
# Sabotage: drop the `..` check from test-files and the refusal subtest fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use BuildHostRig qw(rig run_script calls slurp spit);

delete @ENV{ grep { /^(?:LAZYSITE_BUILD_|STUB_)/ } keys %ENV };
my $HEAVY = "heavy_shared() { return 1; }\nheavy_jobs() { echo \"\${LAZYSITE_SUITE_JOBS:-2}\"; }\n";

sub tf_rig {
    my $r = rig( 'tools/heavy-lock.sh' => $HEAVY );
    spit( "$r->{stub}/out.prove", "t/a.t .. ok\nAll tests successful.\n" );
    return $r;
}

subtest 'the argument checks exit 2 before any work' => sub {
    my $r  = rig();
    my $sh = $r->{sha};
    my @many = map { "t/f$_.t" } 1 .. 31;
    for my $c (
        [ [ 'x.tar.gz', 'abc', 't/a.t' ], qr/^test-files: sha must be the full 40 hex digits, not 'abc'$/, 'bad sha' ],
        [ [ 'x.tar.gz', $sh ], qr/^test-files: name at least one test file$/, 'no files' ],
        [ [ 'x.tar.gz', $sh, 'lib/Foo.t' ], qr/^test-files: not a test file path .*'lib\/Foo\.t'$/, 'a file outside t/' ],
        [ [ 'x.tar.gz', $sh, 't/../etc/x.t' ], qr/^test-files: not a test file path .*'t\/\.\.\/etc\/x\.t'$/, 'a .. path' ],
        [ [ 'x.tar.gz', $sh, 't/a.pl' ], qr/^test-files: not a test file path /, 'a non-.t file' ],
        [ [ 'x.tar.gz', $sh, @many ], qr/^test-files: at most 30 test files, not 31$/, '31 files' ],
        [ [ 'no.tar.gz', $sh, 't/a.t' ], qr/^test-files: no such archive: /, 'a missing archive' ],
        )
    {
        my ( $rc, $out, $err ) = run_script( $r, 'test-files', @{ $c->[0] } );
        is( $rc, 2, "exit 2: $c->[2]" );
        like( $err, $c->[1], 'and its message' );
        is( $out, '', 'and no output' );
    }
    is( scalar @{ calls($r) }, 0, 'docker was not called' );
    ok( !-e "$r->{work}/test-files/repo/.git", 'no repository was made' );
};

subtest 'a pass: the output lines, the docker line, and what is not written' => sub {
    my $r = tf_rig();
    my ( $rc, $out, $err ) = run_script( $r, 'test-files', 'x.tar.gz', $r->{sha}, 't/a.t', 't/b.t' );
    is( $rc, 0, 'exit 0' ) or diag( $out, $err );
    my $id12 = substr( $r->{sha}, 0, 12 );
    my @l    = split /\n/, $out;
    like( $l[0], qr/^run: \d{8}T\d{6}Z-\Q$id12\E \(\Q$r->{sha}\E, 2 files\)$/, 'run: ID (SHA, N files)' );
    is( $l[1], 'heavy: shared=no jobs=6 cpus=6', 'heavy: line' );
    like( $l[2], qr/^test-files exit 0 after \d+ s$/, 'test-files exit N after S s' );
    my ($id) = $l[0] =~ /^run: (\S+)/;
    like( $l[3], qr/^log: 2 lines; read with build-log \Q$id\E <from-line> <lines>$/, 'log: line' );
    is( join( "\n", @l[ 4 .. $#l ] ), join( "\n", '==== log ====', 't/a.t .. ok', 'All tests successful.', '==== end log ====' ), 'the log block' );

    my ($c)  = grep { join( ' ', @$_ ) =~ /prove/ } @{ calls($r) };
    my $line = join ' ', @$c;
    like( $line, qr/ --name lazysite-build-test-\Q$id\E --user build /, 'the container is lazysite-build-test-ID' );
    like( $line, qr/ -v \Q$r->{work}\E\/test-files:\Q$r->{work}\E\/test-files /, 'its own directory is mounted, not the gate directory' );
    unlike( $line, qr/\/gate:/, 'the gate directory is not mounted' );
    like( $line, qr/ env LAZYSITE_SUITE_JOBS=6 timeout --kill-after=60 3600 prove --exec tools\/test-file-limit\.sh -l -v -j2 t\/a\.t t\/b\.t$/, 'the prove line, -j2 for two files' );

    is( slurp("$r->{work}/runs/$id/suite.log"), "t/a.t .. ok\nAll tests successful.\n", 'the log is kept for build-log' );
    ok( !-e "$r->{work}/gate/repo/tmp/release-gate", 'nothing under the gate repository tmp/release-gate' );
    ok( !-e "$r->{work}/gate/repo",                  'no gate repository at all' );
    ok( !-e "$r->{work}/test-files/runs/$id",        'the run directory is removed' );
    is( scalar( () = glob("$r->{work}/test-files/runs/*") ), 0, 'no checkout is left' );
    my $wt = `git -C $r->{work}/test-files/repo worktree list`;
    unlike( $wt, qr/runs/, 'and git knows no worktree of the run' );
};

subtest '-j is the smaller of the cpus and the files' => sub {
    my $r = tf_rig();
    run_script( $r, 'test-files', 'x.tar.gz', $r->{sha}, 't/a.t' );
    my ($c) = grep { join( ' ', @$_ ) =~ /prove/ } @{ calls($r) };
    like( join( ' ', @$c ), qr/ -l -v -j1 t\/a\.t$/, 'one file: -j1' );

    my $s = tf_rig();
    local $ENV{LAZYSITE_BUILD_CPUS} = 2;
    run_script( $s, 'test-files', 'x.tar.gz', $s->{sha}, 't/a.t', 't/b.t', 't/c.t' );
    my ($d) = grep { join( ' ', @$_ ) =~ /prove/ } @{ calls($s) };
    like( join( ' ', @$d ), qr/ -j2 t\/a\.t t\/b\.t t\/c\.t$/, 'three files on two cpus: -j2' );
};

subtest 'the exit is prove\'s; a held gate lock refuses the run' => sub {
    my $r = tf_rig();
    spit( "$r->{stub}/rc.prove", "3\n" );
    my ( $rc, $out ) = run_script( $r, 'test-files', 'x.tar.gz', $r->{sha}, 't/a.t' );
    is( $rc, 3, 'the exit code is prove\'s' );
    like( $out, qr/^test-files exit 3 after \d+ s$/m, 'test-files exit 3' );
    ok( !-e "$r->{work}/test-files/runs/" . ( ( $out =~ /^run: (\S+)/m )[0] ), 'the checkout is removed after a failure too' );

    my $h = tf_rig();
    spit( "$h->{home}/work/gate/gate.lock", '' );
    open my $lock, '<', "$h->{home}/work/gate/gate.lock" or die $!;
    require Fcntl;
    flock( $lock, Fcntl::LOCK_EX() ) or die $!;
    my ( $lrc, undef, $lerr ) = run_script( $h, 'test-files', 'x.tar.gz', $h->{sha}, 't/a.t' );
    is( $lrc, 4, 'exit 4 while a gate holds the lock' );
    like( $lerr, qr/^test-files: a gate or another test run is running here; wait for it$/, 'its message' );
    is( scalar @{ calls($h) }, 0, 'docker was not called' );
};

done_testing();

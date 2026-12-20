#!/usr/bin/perl
# SM1560: build-run (tools/build-host/bin) runs the suite in lazysite's build image and prints the lines
# tools/nightly-remote.sh and tools/integration-suite-remote.sh parse: `run: ID (REF at SHA, -j N)`,
# `prove exit N after S s`, `docker smoke: ...`, `soak: ...`, Files=/Result:, Wstat lines and
# `log: N lines; read with build-log ID <from-line> <lines>`.
#
# Driven with a stub `docker` and a stub git bundle archive (t/lib/BuildHostRig.pm). NO REAL DOCKER IS CALLED.
# Sabotage: drop `--user build` from image_run in build-run and the docker-run-line subtest fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper   qw(repo_root);
use BuildHostRig qw(rig run_script calls slurp spit);

delete @ENV{ grep { /^(?:LAZYSITE_BUILD_|STUB_)/ } keys %ENV };
my $root  = repo_root();
my %SMOKE = (
    'tools/docker-smoke.sh' => "#!/bin/sh\necho SMOKE >> \"\$STUB_DIR/smoke-ran\"\necho 'docker smoke: PASS stub'\n",
    'tools/soak.sh' => "#!/bin/sh\necho 'soak: PASS never runs here'\n",
);

subtest 'the argument checks keep their words and exit 2' => sub {
    my $r     = rig();
    my @cases = (
        [ [ 'bad name!', 'claude/x', 3 ], qr/^build-run: bad archive name 'bad name!'$/ ],
        [ [ 'x.tar.gz', 'a/../b', 3 ],    qr/^build-run: bad ref 'a\/\.\.\/b'$/ ],
        [ [ 'x.tar.gz', 'claude/x', 9 ],  qr/^build-run: jobs must be 1 to 8$/ ],
        [ [ 'x.tar.gz', 'claude/x', 3, 'weekly' ], qr/^build-run: the tier is 'monthly', 'soak' or nothing$/ ],
        [ [ 'nope.tar.gz', 'claude/x', 3 ], qr/^build-run: no such archive: \Q$r->{in}\E\/nope\.tar\.gz$/ ],
    );
    for my $c (@cases) {
        my ( $rc, $out, $err ) = run_script( $r, 'build-run', @{ $c->[0] } );
        is( $rc, 2, "exit 2 for @{$c->[0]}" );
        like( $err, $c->[1], 'and its message' );
    }
    is( scalar @{ calls($r) }, 0, 'docker was not called' );
};

subtest 'the docker run line: the image, --user build, the mounts, the limits; the suite without the monthly file' => sub {
    my $r = rig(%SMOKE);
    spit( "$r->{stub}/out.prove", "Files=1, Tests=1,  0 wallclock secs\nResult: PASS\n" );
    my ( $rc, $out, $err ) = run_script( $r, 'build-run', 'x.tar.gz', 'claude/x', 3 );
    is( $rc, 0, 'exit 0' ) or diag( $out, $err );
    my ($c) = grep { grep { $_ eq 'prove' } @$_ } @{ calls($r) };
    ok( $c, 'the suite ran through docker' ) or return;
    my $line = join ' ', @$c;
    like( $line, qr/^docker run --rm --init --name lazysite-build-run-\S+ --user build --hostname aidev-ctr-1 --cpus 6 --memory 12g /, 'run --rm, --user build, 6 cpus, 12g' );
    like( $line, qr/ lazysite-build:current nice -n 10 timeout 10800 prove --timer -l -j 3 t\/a\.t$/, 'the image and the prove line, the monthly file left out' );
    my $home = $r->{work};    # the real path, which git inside the container can follow
    like( $line, qr/ -v \Q$home\E\/repo:\Q$home\E\/repo /, 'the repository is mounted at its own path' );
    like( $line, qr/ -v \Q$home\E\/runs\/\d{8}T\d{6}Z-\Q$r->{sha7}\E:\S+runs\/\S+ /, 'the run directory is mounted' );
    like( $line, qr/ -w \Q$home\E\/runs\/\S+\/tree /, 'in the checkout' );
    unlike( $line, qr/ -v \Q$r->{home}\E\/work/, 'never the path through the ~/work link, which hides the repository from git' );
    like( $line, qr/ --ulimit core=0 /, 'and no core files' );
    my @chown = grep { join( ' ', @$_ ) =~ /--user 0 .* chown -R 0:0 / } @{ calls($r) };
    ok( scalar @chown, 'and the files are handed back to the user after the run' );
    ok( -e "$r->{stub}/smoke-ran", 'the docker smoke ran on the host' );
    my @smoke_in_docker = grep { join( ' ', @$_ ) =~ /docker-smoke/ } @{ calls($r) };
    is( scalar @smoke_in_docker, 0, 'never inside the build image' );
};

subtest 'the output lines keep their exact shape' => sub {
    my $r = rig(%SMOKE);
    spit( "$r->{stub}/out.prove", "Files=1, Tests=1,  0 wallclock secs\nResult: FAIL\nt/a.t (Wstat: 256 (exited 1) Tests: 1 Failed: 1)\n" );
    spit( "$r->{stub}/rc.prove", "1\n" );
    my ( $rc, $out ) = run_script( $r, 'build-run', 'x.tar.gz', 'claude/x', 4 );
    is( $rc, 1, 'the exit code is the prove exit' );
    my @l = split /\n/, $out;
    like( $l[0], qr/^run: (\d{8}T\d{6}Z-\Q$r->{sha7}\E) \(claude\/x at \Q$r->{sha7}\E, -j 4\)$/, 'run: ID (REF at SHA, -j N)' );
    my ($id) = $l[0] =~ /^run: (\S+)/;
    like( $l[1], qr/^prove exit 1 after \d+ s$/, 'prove exit N after S s' );
    is( $l[2], 'docker smoke: PASS stub',                          'the smoke line' );
    is( $l[3], 'Files=1, Tests=1,  0 wallclock secs',              'Files=' );
    is( $l[4], 'Result: FAIL',                                     'Result:' );
    is( $l[5], 't/a.t (Wstat: 256 (exited 1) Tests: 1 Failed: 1)', 'the Wstat line' );
    like( $l[6], qr/^log: \d+ lines; read with build-log \Q$id\E <from-line> <lines>$/, 'log: N lines; read with build-log ID <from-line> <lines>' );
    like( slurp("$r->{home}/work/runs/$id/suite.log"), qr/^Result: FAIL$/m, 'suite.log holds the output' );
    like( slurp("$r->{home}/work/runs/$id/suite.log"), qr/^--- tools\/docker-smoke\.sh \(exit 0\)$/m, 'and the smoke, as before' );
    my ( $lrc, $lout ) = run_script( $r, 'build-log', $id, 1, 2 );
    is( $lrc,  0, 'build-log reads the run' );
    is( $lout, "Files=1, Tests=1,  0 wallclock secs\nResult: FAIL\n", 'its two lines' );
};

subtest 'monthly runs only the monthly file and no smoke; soak runs inside the image' => sub {
    my $r = rig(%SMOKE);
    my ( $rc, $out ) = run_script( $r, 'build-run', 'x.tar.gz', 'claude/x', 2, 'monthly' );
    is( $rc, 0, 'exit 0' );
    my ($c) = grep { grep { $_ eq 'prove' } @$_ } @{ calls($r) };
    like( join( ' ', @$c ), qr/prove --timer -l -j 2 t\/b\.t$/, 'only t/b.t' );
    ok( !-e "$r->{stub}/smoke-ran", 'no smoke in the monthly tier' );
    unlike( $out, qr/^docker smoke:/m, 'and no smoke line' );

    my $s = rig(%SMOKE);
    spit( "$s->{stub}/out.soak", "soak: [  70.3s] window restart start=+59.6s end=+61.7s\nsoak: PASS 1200 s\n" ); # a progress line first: only the verdict is reported
    my ( $src, $sout ) = run_script( $s, 'build-run', 'x.tar.gz', 'claude/x', 2, 'soak' );
    is( $src, 0, 'exit 0' );
    unlike( $sout, qr/^soak: \[/m, 'and not its progress lines' );
    like( $sout, qr/^soak: PASS 1200 s$/m, 'the soak line' );
    my ($sc) = grep { join( ' ', @$_ ) =~ /tools\/soak\.sh/ } @{ calls($s) };
    like( join( ' ', @$sc ), qr/^docker run .* lazysite-build:current timeout --kill-after=120 2400 bash tools\/soak\.sh$/, 'the soak is a docker run of the image' );
    ok( -e "$s->{stub}/smoke-ran", 'and the smoke still ran, on the host' );
};

subtest 'LAZYSITE_BUILD_IMAGE, _CPUS and _MEMORY change the run line' => sub {
    my $r = rig();
    local $ENV{LAZYSITE_BUILD_IMAGE}  = 'other:tag';
    local $ENV{LAZYSITE_BUILD_CPUS}   = 2;
    local $ENV{LAZYSITE_BUILD_MEMORY} = '3g';
    run_script( $r, 'build-run', 'x.tar.gz', 'claude/x', 1 );
    my ($c)  = grep { grep { $_ eq 'prove' } @$_ } @{ calls($r) };
    my $line = join ' ', @$c;
    like( $line, qr/ --cpus 2 --memory 3g --memory-swap 3g /, 'the limits' );
    like( $line, qr/ other:tag nice /,                        'the image' );
};

subtest 'the run container is removed by name after every end, and the run holds a lock of its own meanwhile' => sub {
    for my $c ( [ 'a pass', 0 ], [ 'a failure', 1 ], [ 'a timeout (timeout exits 124)', 124 ], [ 'a kill (timeout exits 137)', 137 ] ) {
        my ( $what, $prc ) = @$c;
        my $r = rig(%SMOKE);
        spit( "$r->{stub}/rc.prove", "$prc\n" );
        spit( "$r->{stub}/side.prove", "ls \"$r->{work}/build-run\" > \"$r->{stub}/locks-during\"\n" );
        my ( $rc, $out ) = run_script( $r, 'build-run', 'x.tar.gz', 'claude/x', 2, 'soak' );
        is( $rc, $prc, "$what: the prove exit is the exit" );
        my ($id) = $out =~ /^run: (\S+)/m;
        my @rm = map { $_->[-1] } grep { $_->[1] eq 'rm' } @{ calls($r) };
        is_deeply( [ grep { /^lazysite-build-run-/ } @rm ], ["lazysite-build-run-$id"], "$what: docker rm -f of the run container" );
        is_deeply( [ grep { /^lazysite-build-soak-/ } @rm ], ["lazysite-build-soak-$id"], "$what: and of the soak container" );
        is( slurp("$r->{stub}/locks-during"), "$id.lock\n", "$what: the run's lock existed while it ran" );
        ok( !glob("$r->{work}/build-run/*.lock"), "$what: and is gone after" );
    }
};

subtest 'when docker cannot be read at the end, the lock file stays, not held, for build-clean' => sub {
    my $r = rig(%SMOKE);
    spit( "$r->{stub}/rc.prove", "0\n" );
    spit( "$r->{stub}/ps-fails", '' );
    my ( $rc, $out ) = run_script( $r, 'build-run', 'x.tar.gz', 'claude/x', 2, 'soak' );
    is( $rc, 0, 'the run itself passes' );
    my ($id) = $out =~ /^run: (\S+)/m;
    ok( defined $id, 'the run named its id' );
    ok( -e "$r->{work}/build-run/$id.lock", 'the lock file is kept, so the container is a leftover of a finished run, not unknown' );
};

subtest 'a TERM to build-run removes the container and the lock, and exits 143 without waiting for the suite' => sub {
    my $r = rig(%SMOKE);
    spit( "$r->{stub}/side.prove", "exec sleep 8\n" );
    my $out = "$r->{dir}/term.out";
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        %ENV = ( %ENV, HOME => $r->{home}, STUB_DIR => $r->{stub}, PATH => "$r->{dir}/bin:$ENV{PATH}", LAZYSITE_TRANSFER_IN => $r->{in} );
        open STDOUT, '>', $out or die;
        open STDERR, '>&', \*STDOUT or die;
        exec 'bash', "$root/tools/build-host/bin/build-run", 'x.tar.gz', 'claude/x', 2 or die "exec: $!";
    }
    my $up = 0;
    for ( 1 .. 100 ) {    # bounded: 20 s
        if ( grep { join( ' ', @$_ ) =~ /\bprove\b/ } @{ calls($r) } ) { $up = 1; last }
        select undef, undef, undef, 0.2;
    }
    ok( $up, 'the suite container was started' ) or do { kill 'KILL', $pid; waitpid $pid, 0; return };
    my ($id) = slurp($out) =~ /^run: (\S+)/m;
    ok( -e "$r->{work}/build-run/$id.lock", 'the lock is held' );
    my $t0 = time;
    kill 'TERM', $pid;
    waitpid $pid, 0;
    is( $? >> 8, 143, 'exit 143' );
    cmp_ok( time - $t0, '<', 6, 'at once, not when the suite ends' );
    is_deeply( [ grep { /^lazysite-build-run-/ } map { $_->[-1] } grep { $_->[1] eq 'rm' } @{ calls($r) } ],
        ["lazysite-build-run-$id"], 'the container was removed by name' );
    ok( !-e "$r->{work}/build-run/$id.lock", 'and the lock file' );
};

subtest 'the six scripts carry one shared block' => sub {
    my %block;
    for my $s (qw(build-run gate-run cover-run bench-capture deb-smoke test-files)) {
        my $t = slurp("$root/tools/build-host/bin/$s");
        my ($b) = $t =~ /^(# ---- shared by.*?^# ---- end shared ----$)/ms;
        $block{$s} = $b // '';
        ok( length $block{$s}, "$s has the block" );
    }
    is( $block{$_}, $block{'build-run'}, "$_ equals build-run's" ) for qw(gate-run cover-run bench-capture deb-smoke test-files);
};

done_testing();

#!/usr/bin/perl
# build-ps and build-clean (tools/build-host/bin): build-ps lists lazysite's containers and the locks held under
# ~/work, and ends `idle` or `busy N`; build-clean removes a container whose job's lock is not held and never one
# whose lock is held. Driven with the stub docker of t/lib/BuildHostRig.pm (its `containers` file is what
# `docker ps -a --format` prints; `docker rm -f` drops a line). NO REAL DOCKER IS CALLED.
# Sabotage: make `lock_held` in build-clean's shared block answer 1 always (nothing is ever held) and the
# held-lock subtest fails, the container of a held lock being removed.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper   qw(repo_root);
use BuildHostRig qw(rig run_script calls slurp spit);
use Fcntl qw(:flock);

delete @ENV{ grep { /^(?:LAZYSITE_BUILD_|STUB_)/ } keys %ENV };
my $root = repo_root();

my $ID  = '20261219T003000Z-0123456789ab';
my $OLD = '20261215T003000Z-aaaaaaaaaaaa';

# A container line as docker prints it with the format the scripts ask for.
sub cont {
    my ( $id, $name, $status ) = @_;
    return join( "\t", $id, $name, '2026-12-19 00:30:05 +0000 UTC', $status // 'Up 3 hours' ) . "\n";
}

# hold($rig, $relative): the lock file taken as a job takes it; keep the handle to keep it held.
sub hold {
    my ( $r, $rel ) = @_;
    spit( "$r->{work}/$rel", '' );
    open my $h, '<', "$r->{work}/$rel" or die "$rel: $!";
    flock( $h, LOCK_EX | LOCK_NB ) or die "flock $rel: $!";
    return $h;
}

sub names { my ($r) = @_; return [ map { ( split /\t/ )[1] } grep { length } split /\n/, slurp("$r->{stub}/containers") ] }
sub rm_calls { my ($r) = @_; return [ map { $_->[-1] } grep { $_->[1] eq 'rm' } @{ calls($r) } ] }

subtest 'build-ps on an idle machine says idle and nothing else' => sub {
    my $r = rig();
    spit( "$r->{work}/cover/cover.lock", '' );    # a lock file nobody holds is not listed
    my ( $rc, $out, $err ) = run_script( $r, 'build-ps' );
    is( $rc,  0,        'exit 0' ) or diag($err);
    is( $out, "idle\n", 'idle, no container line, no lock line' );
    my ($ps) = grep { $_->[1] eq 'ps' } @{ calls($r) };
    ok( $ps, 'it asked docker' );
    is( scalar( grep { $_->[1] !~ /^(?:ps)$/ } @{ calls($r) } ), 0, 'and only listed (no rm, no stop)' );
    my ( $rc2, $out2 ) = run_script( $r, 'build-ps', 'x' );
    is( $rc2, 0, 'an argument changes nothing: still exit 0' );
};

subtest 'build-ps on a busy machine lists each container, each held lock and the count' => sub {
    my $r = rig();
    spit( "$r->{stub}/containers",
            cont( 'c1c1c1c1c1c1', "lazysite-build-run-$ID",   'Up 2 hours' )
          . cont( 'c2c2c2c2c2c2', "lazysite-build-cover-$OLD", 'Up 5 days' )
          . cont( 'c3c3c3c3c3c3', 'some-other-app',           'Up 9 days' ) );
    my $h1 = hold( $r, "build-run/$ID.lock" );
    my $h2 = hold( $r, 'nightly.lock' );
    spit( "$r->{work}/cover/cover.lock", '' );    # present, not held
    my ( $rc, $out, $err ) = run_script( $r, 'build-ps' );
    is( $rc, 0, 'exit 0' ) or diag($err);
    my @l = split /\n/, $out;
    is( scalar @l, 5, 'two containers, two locks, the last line' ) or diag($out);
    like( $l[0], qr/^container c1c1c1c1c1c1 lazysite-build-run-\Q$ID\E created=2026-12-19 00:30:05 \+0000 UTC status=Up 2 hours job=build-run lock=build-run\/\Q$ID\E\.lock \(held\)$/,
        'the run container: id, name, start, running time, its job and lock, held' );
    like( $l[1], qr/^container c2c2c2c2c2c2 lazysite-build-cover-\Q$OLD\E .* status=Up 5 days job=cover-run lock=cover\/cover\.lock \(not held\)$/,
        'the coverage container whose lock nobody holds is not held' );
    unlike( $out, qr/some-other-app/, 'a container that is not lazysite\'s is not listed' );
    my $locks = join "\n", @l[ 2, 3 ];    # the lock lines come in scan order, which is not asserted
    like( $locks, qr/^lock build-run\/\Q$ID\E\.lock held holder=pid $$ \(/m, 'a held lock names its holder from /proc/locks' );
    like( $locks, qr/^lock nightly\.lock held holder=pid $$ /m, 'the nightly lock too' );
    unlike( $out, qr/^lock cover\/cover\.lock/m, 'a lock nobody holds is not listed' );
    is( $l[4], 'busy 4', 'busy, the containers and the held locks counted' );
    close $h1;
    close $h2;
};

subtest 'build-ps names every container the scripts make' => sub {
    my $r     = rig();
    my %job   = (
        "lazysite-build-run-$ID"    => 'build-run',
        "lazysite-build-soak-$ID"   => 'build-run',
        "lazysite-build-cover-$ID"  => 'cover-run',
        "lazysite-build-unique-$ID" => 'cover-run',
        "lazysite-build-gate-$ID"   => 'gate-run',
        "lazysite-build-passes-$ID" => 'gate-run',
        "lazysite-build-test-$ID"   => 'gate-run',
        "lazysite-build-bench-$ID"  => 'bench-capture',
        "lazysite-deb-build-$ID"    => 'deb-smoke',
        "lazysite-deb-smoke-$ID"    => 'deb-smoke',
        'lzsmoke4242-lazysite-1'    => 'docker-smoke',
    );
    spit( "$r->{stub}/containers", join( '', map { cont( 'abcdef123456', $_ ) } sort keys %job ) );
    my ( $rc, $out ) = run_script( $r, 'build-ps' );
    for my $n ( sort keys %job ) {
        like( $out, qr/^container \S+ \Q$n\E .* job=\Q$job{$n}\E /m, "$n is $job{$n}" );
    }
    like( $out, qr/^busy 11$/m, 'all eleven counted' );
};

subtest 'build-clean removes a leftover and leaves a container whose lock is held' => sub {
    my $r = rig();
    spit( "$r->{stub}/containers",
            cont( 'a1', "lazysite-build-run-$ID" )
          . cont( 'b2', "lazysite-build-run-$OLD" )
          . cont( 'c3', "lazysite-build-cover-$OLD" )
          . cont( 'd4', "lazysite-build-gate-$ID" )
          . cont( 'e5', 'lzsmoke777-lazysite-1' )
          . cont( 'f6', 'unrelated-container' ) );
    my $run  = hold( $r, "build-run/$ID.lock" );      # the live run: its container and the docker smoke's are kept
    my $gate = hold( $r, 'gate/gate.lock' );          # the gate is going
    spit( "$r->{work}/build-run/$OLD.lock", '' );     # a finished run's lock file, not held
    spit( "$r->{work}/cover/cover.lock",    '' );     # the coverage job's, not held
    my ( $rc, $out, $err ) = run_script( $r, 'build-clean', '--dry-run' );
    is( $rc, 0, 'dry run: exit 0' ) or diag($err);
    like( $out, qr/^would remove b2 lazysite-build-run-\Q$OLD\E \(job build-run\)$/m,  'dry run names the old run' );
    like( $out, qr/^would remove c3 lazysite-build-cover-\Q$OLD\E \(job cover-run\)$/m, 'and the coverage run whose lock is free' );
    unlike( $out, qr/lazysite-build-run-\Q$ID\E|gate|lzsmoke|unrelated/, 'and nothing else' );
    like( $out, qr/^build-clean: 2 would be removed$/m, 'counted' );
    is( scalar @{ names($r) }, 6, 'nothing was removed' );
    is( scalar @{ rm_calls($r) }, 0, 'docker rm was not called' );
    ok( -e "$r->{work}/build-run/$OLD.lock", 'the stale lock file stays on a dry run' );

    ( $rc, $out, $err ) = run_script( $r, 'build-clean' );
    is( $rc, 0, 'exit 0' ) or diag($err);
    like( $out, qr/^removed b2 lazysite-build-run-\Q$OLD\E \(job build-run\)$/m,   'the old run container is removed' );
    like( $out, qr/^removed c3 lazysite-build-cover-\Q$OLD\E \(job cover-run\)$/m, 'so is the coverage one' );
    like( $out, qr/^build-clean: 2 removed$/m, 'counted' );
    is_deeply( [ sort @{ rm_calls($r) } ], [ "lazysite-build-cover-$OLD", "lazysite-build-run-$OLD" ], 'only those two were removed through docker' );
    is_deeply( [ sort @{ names($r) } ], [ sort "lazysite-build-gate-$ID", "lazysite-build-run-$ID", 'lzsmoke777-lazysite-1', 'unrelated-container' ],
        'the containers of a held lock, the smoke of a live run and the unrelated one remain' );
    ok( -e "$r->{work}/build-run/$OLD.lock", 'the finished run\'s lock file stays: build-clean never deletes a lock file' );
    ok( -e "$r->{work}/build-run/$ID.lock",   'the held one is not' );

    ( $rc, $out ) = run_script( $r, 'build-clean' );
    is( $rc, 0, 'a second run: exit 0' );
    is( $out, "build-clean: nothing left\n", 'and says nothing was left' );
    close $run;
    close $gate;
};

subtest 'with nothing held every lazysite container is a leftover, the docker smoke and an unknown name too' => sub {
    my $r = rig();
    spit( "$r->{work}/build-run/$ID.lock", '' );    # the lock file a run leaves behind; nobody holds it
    spit( "$r->{stub}/containers", cont( 'a1', "lazysite-build-run-$ID" ) . cont( 'e5', 'lzsmoke777-lazysite-1' ) . cont( 'g7', 'lazysite-build-strange' ) . cont( 'f6', 'lazysite' ) );
    my ( $rc, $out ) = run_script( $r, 'build-clean' );
    is( $rc, 0, 'exit 0' );
    like( $out, qr/^build-clean: 3 removed$/m, 'the three that are lazysite\'s' );
    is_deeply( names($r), ['lazysite'], 'a container named only `lazysite` (not a build container) is left' );

    # held: any lock keeps a name no script here makes, and a build-run lock keeps the docker smoke
    my $q = rig();
    spit( "$q->{stub}/containers", cont( 'e5', 'lzsmoke777-lazysite-1' ) . cont( 'g7', 'lazysite-build-strange' ) );
    my $h = hold( $q, 'cover/cover.lock' );
    ( $rc, $out ) = run_script( $q, 'build-clean' );
    like( $out, qr/^removed e5 lzsmoke777-lazysite-1 \(job docker-smoke\)$/m, 'the smoke goes when no run holds its lock' );
    is_deeply( names($q), ['lazysite-build-strange'], 'an unknown name stays while any lock is held' );
    close $h;
};

my $ID2 = '20261218T003000Z-bbbbbbbbbbbb';

# Every container name a job makes, with the lock file that owns it (reclaim names as the scripts give them).
my %OWNS = (
    'build-run'  => [ "lazysite-build-run-$ID", "lazysite-build-soak-$ID", "lazysite-build-run-$ID-reclaim-4242-1", 'lzsmoke777-lazysite-1' ],
    'cover'      => [ "lazysite-build-cover-$ID", "lazysite-build-unique-$ID", "lazysite-build-cover-reclaim-$ID-4242-1" ],
    'bench'      => [ "lazysite-build-bench-$ID", "lazysite-build-bench-reclaim-$ID-4242-1" ],
    'deb-smoke'  => [ "lazysite-deb-build-$ID", "lazysite-deb-smoke-$ID", "lazysite-deb-smoke-reclaim-$ID-4242-1" ],
    'gate'       => [ "lazysite-build-gate-$ID", "lazysite-build-passes-$ID", "lazysite-build-test-$ID", "lazysite-build-gate-reclaim-$ID-4242-1" ],
);
my %LOCKFILE = (
    'build-run' => "build-run/$ID.lock",
    'cover'     => 'cover/cover.lock',
    'bench'     => 'bench/bench.lock',
    'deb-smoke' => 'deb-smoke.lock',
    'gate'      => 'gate/gate.lock',
);

subtest 'holding each lock in turn keeps exactly the containers that map to it, aliases and reclaim containers included' => sub {
    for my $held ( sort keys %LOCKFILE ) {
        my $r = rig();
        spit( "$r->{work}/$_", '' ) for values %LOCKFILE;    # every job's lock file exists; one is held
        spit( "$r->{work}/build-run/$ID2.lock", '' );
        my @all = ( ( map { @$_ } values %OWNS ), "lazysite-build-run-$ID2" );
        spit( "$r->{stub}/containers", join( '', map { cont( 'id' . $_, $all[$_] ) } 0 .. $#all ) . cont( 'idx', 'unrelated-container' ) );
        my $h = hold( $r, $LOCKFILE{$held} );
        my ( $rc, $out, $err ) = run_script( $r, 'build-clean' );
        is( $rc, 0, "$held held: exit 0" ) or diag($err);
        is_deeply( [ sort @{ names($r) } ], [ sort @{ $OWNS{$held} }, 'unrelated-container' ], "$held held: its containers (@{ $OWNS{$held} }) stay, every other lazysite one goes" )
          or diag( slurp("$r->{stub}/containers") );
        is( scalar( () = $out =~ /^removed /mg ), scalar(@all) - scalar @{ $OWNS{$held} }, "$held held: the others are reported removed" );
        close $h;
    }
};

subtest 'a container whose lock cannot be read is kept (unknown counts as held), and build-ps says unknown' => sub {
    my $r = rig();    # no lock file at all: the lock state of every job is unknown
    spit( "$r->{stub}/containers", cont( 'a1', "lazysite-build-cover-$ID" ) . cont( 'b2', "lazysite-build-run-$ID" ) . cont( 'c3', "lazysite-build-gate-$ID" ) );
    my ( $rc, $out, $err ) = run_script( $r, 'build-clean' );
    is( $rc, 0, 'exit 0' ) or diag($err);
    is( $out, "build-clean: nothing left\n", 'nothing was removed' );
    is( scalar @{ names($r) }, 3, 'all three remain' );
    is( scalar @{ rm_calls($r) }, 0, 'docker rm was not called' );
    ( $rc, $out ) = run_script( $r, 'build-clean', '--dry-run' );
    unlike( $out, qr/would remove/, 'a dry run would not remove them either' );
    ( $rc, $out ) = run_script( $r, 'build-ps' );
    like( $out, qr/^container a1 lazysite-build-cover-\Q$ID\E .* \(unknown\)$/m, 'build-ps says unknown for it' );
    like( $out, qr/^busy 3$/m, 'and counts them' );
};

subtest 'a lock file is never deleted, and the probe takes no lock' => sub {
    my $r = rig();
    spit( "$r->{work}/build-run/$OLD.lock", '' );
    spit( "$r->{work}/cover/cover.lock", '' );
    spit( "$r->{work}/gate/gate.lock", '' );
    run_script( $r, 'build-clean' );
    run_script( $r, 'build-ps' );
    ok( -e "$r->{work}/build-run/$OLD.lock" && -e "$r->{work}/cover/cover.lock" && -e "$r->{work}/gate/gate.lock", 'every unheld lock file is still there' );
    # a lock this process holds with LOCK_NB is not stolen or disturbed by either tool: it can be taken again after
    my $h = hold( $r, "build-run/$ID.lock" );
    run_script( $r, 'build-ps' );
    run_script( $r, 'build-clean' );
    ok( flock( $h, LOCK_EX | LOCK_NB ), 'still held by this process after both ran' );
    for my $s (qw(build-ps build-clean)) {
        my $t = slurp("$root/tools/build-host/bin/$s");
        ( my $code = $t ) =~ s/^\s*#.*$//mg;
        unlike( $code, qr/\bflock\b/, "$s runs no flock probe" );
        unlike( $code, qr/(?<!docker )\brm -/, "$s deletes no file" );
    }
    close $h;
};

subtest 'a container the daemon already removed (docker run --rm) counts as removed, not as a failure' => sub {
    my $r = rig();
    spit( "$r->{work}/build-run/$OLD.lock", '' );
    spit( "$r->{stub}/stop-removes", '' );
    spit( "$r->{stub}/containers", cont( 'b2', "lazysite-build-run-$OLD" ) );
    my ( $rc, $out, $err ) = run_script( $r, 'build-clean' );
    is( $rc, 0, 'exit 0' ) or diag( $out, $err );
    like( $out, qr/^removed b2 lazysite-build-run-\Q$OLD\E \(job build-run\)$/m, 'reported removed' );
    like( $out, qr/^build-clean: 1 removed$/m, 'counted' );
    unlike( $err, qr/could not remove/, 'no failure said' );
    is( scalar @{ rm_calls($r) }, 1, 'docker rm was still asked, and the stub refused it with "No such container"' );
};

subtest 'a dead docker daemon: build-ps says so and exits 0, build-clean exits 1 and removes nothing' => sub {
    my $r = rig();
    spit( "$r->{work}/cover/cover.lock", '' );
    spit( "$r->{stub}/containers", cont( 'a1', "lazysite-build-cover-$OLD" ) );
    spit( "$r->{stub}/ps-fails",   '' );
    my ( $rc, $out, $err ) = run_script( $r, 'build-ps' );
    is( $rc, 0, 'build-ps: exit 0' ) or diag($err);
    like( $out, qr/^docker could not be read: Cannot connect to the Docker daemon/m, 'it says docker could not be read, with docker\'s words' );
    unlike( $out, qr/^idle$/m, 'and does not call that idle' );
    like( $out, qr/^unknown \(docker could not be read\)$/m, 'the last line is unknown' );
    ( $rc, $out, $err ) = run_script( $r, 'build-clean' );
    is( $rc, 1, 'build-clean: exit 1' );
    like( $err, qr/^build-clean: docker could not be read, nothing removed: Cannot connect/m, 'it says so' );
    unlike( $out, qr/nothing left/, 'and is not "nothing left"' );
    is( scalar( grep { $_->[1] =~ /^(?:rm|stop)$/ } @{ calls($r) } ), 0, 'no docker rm or stop was issued' );
    is( scalar @{ names($r) }, 1, 'the container list is as it was' );
};

subtest 'every docker run of a script has the job lock (fd 9) closed, and its reclaim container is named for the job' => sub {
    my $r = rig();
    my ( $rc, $out ) = run_script( $r, 'build-run', 'x.tar.gz', 'claude/x', 2 );
    is( $rc, 0, 'build-run: exit 0' );
    my ($id) = $out =~ /^run: (\S+)/m;
    my @l = grep { length } split /\n/, slurp("$r->{stub}/fd9");
    cmp_ok( scalar @l, '>=', 2, 'the suite container and a reclaim container ran' );
    is( scalar( grep { /^closed / } @l ), scalar @l, 'fd 9 was closed for each' ) or diag( join "\n", @l );
    ok( ( grep { /^closed lazysite-build-run-\Q$id\E-reclaim-\d+-\d+$/ } @l ), 'a reclaim container is named lazysite-build-run-ID-reclaim-...' );

    my $g = gate_rig();
    ( $rc, $out ) = run_script( $g, 'gate-run', 'x.tar.gz', $g->{sha}, '1.2.3', 'stable' );
    is( $rc, 0, 'gate-run: exit 0' );
    ( my $gid ) = $out =~ /^run: (\S+)/m;
    @l = grep { length } split /\n/, slurp("$g->{stub}/fd9");
    is( scalar( grep { /^closed / } @l ), scalar @l, 'gate-run: fd 9 closed for each docker run, the passes container too' ) or diag( join "\n", @l );
    ok( ( grep { /^closed lazysite-build-passes-\Q$gid\E$/ } @l ), 'the passes container ran' );
    ok( ( grep { /^closed lazysite-build-gate-reclaim-\Q$gid\E-\d+-\d+$/ } @l ), 'the gate reclaim container is named lazysite-build-gate-reclaim-ID-...' );
};

# gate_rig: a rig whose gate leaves a receipt, so gate-run goes on to the passes container.
sub gate_rig {
    my $r = rig( 'tools/heavy-lock.sh' => "heavy_shared() { return 1; }\nheavy_jobs() { echo \"\${LAZYSITE_SUITE_JOBS:-2}\"; }\n" );
    my $g = "$r->{home}/work/gate/repo/tmp/release-gate";
    spit( "$r->{stub}/side.gate", "mkdir -p \"$g/1.2.3\" \"$g/suite-passes\"\nprintf 'sha=$r->{sha}\\ntree=TREE1\\n' > \"$g/1.2.3/receipt\"\n" );
    spit( "$r->{stub}/out.passes", '' );
    return $r;
}

# term_gate($kind): gate-run started, TERM sent while the container of KIND (gate or passes) runs.
sub term_gate {
    my ($kind) = @_;
    my $r = gate_rig();
    spit( "$r->{stub}/side.$kind", ( $kind eq 'gate' ? slurp("$r->{stub}/side.gate") : '' ) . "exec sleep 8\n" );
    my $out = "$r->{dir}/term-$kind.out";
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        %ENV = ( %ENV, HOME => $r->{home}, STUB_DIR => $r->{stub}, PATH => "$r->{dir}/bin:$ENV{PATH}", LAZYSITE_TRANSFER_IN => $r->{in} );
        open STDOUT, '>', $out or die;
        open STDERR, '>&', \*STDOUT or die;
        exec 'bash', "$root/tools/build-host/bin/gate-run", 'x.tar.gz', $r->{sha}, '1.2.3', 'stable' or die "exec: $!";
    }
    my $up = 0;
    for ( 1 .. 100 ) {    # bounded: 20 s
        if ( grep { join( ' ', @$_ ) =~ /--name lazysite-build-$kind-/ } @{ calls($r) } ) { $up = 1; last }
        select undef, undef, undef, 0.2;
    }
    ok( $up, "the $kind container was started" ) or do { kill 'KILL', $pid; waitpid $pid, 0; return };
    my ($id) = slurp($out) =~ /^run: (\S+)/m;
    my $t0 = time;
    kill 'TERM', $pid;
    waitpid $pid, 0;
    is( $? >> 8, 143, "$kind: exit 143" );
    cmp_ok( time - $t0, '<', 6, "$kind: at once, not when the container ends" );
    ok( ( grep { $_ eq "lazysite-build-$kind-$id" } @{ rm_calls($r) } ), "$kind: the container was removed by name" ) or diag( join ' ', @{ rm_calls($r) } );
}

subtest 'a TERM to gate-run removes its gate container' => sub { term_gate('gate') };

subtest 'a TERM to gate-run while the passes container runs removes that one too (it is no longer in a subshell)' => sub { term_gate('passes') };

subtest 'gate-run does not start while a gate container of an earlier run is still here' => sub {
    my $r = gate_rig();
    spit( "$r->{stub}/ps", "abc123\n" );    # `docker ps -aq --filter name=lazysite-build-gate-` finds one
    my ( $rc, $out, $err ) = run_script( $r, 'gate-run', 'x.tar.gz', $r->{sha}, '1.2.3', 'stable' );
    is( $rc, 4, 'exit 4' );
    like( $err, qr/^gate-run: a gate container of an earlier run is still here; run build-clean first$/m, 'and says what to do' );
    is( scalar( grep { $_->[1] eq 'run' } @{ calls($r) } ), 0, 'no container was started' );
    my ($ps) = grep { $_->[1] eq 'ps' } @{ calls($r) };
    ok( ( grep { $_ eq 'name=lazysite-build-gate-' } @$ps ), 'it asked for the gate names, running or not' );
};

subtest 'build-clean refuses a bad argument before it calls docker' => sub {
    my $r = rig();
    my ( $rc, undef, $err ) = run_script( $r, 'build-clean', '--force' );
    is( $rc, 2, 'exit 2' );
    like( $err, qr/^build-clean: usage: build-clean \[--dry-run\]$/, 'and says the usage' );
    is( scalar @{ calls($r) }, 0, 'docker was not called' );
};

subtest 'build-ps and build-clean carry one shared block' => sub {
    my %block;
    for my $s (qw(build-ps build-clean)) {
        my $t = slurp("$root/tools/build-host/bin/$s");
        my ($b) = $t =~ /^(# ---- shared by build-ps and build-clean.*?^# ---- end shared ----$)/ms;
        $block{$s} = $b // '';
        ok( length $block{$s}, "$s has the block" );
    }
    is( $block{'build-clean'}, $block{'build-ps'}, 'the two are identical' );
};

done_testing();

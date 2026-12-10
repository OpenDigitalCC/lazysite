#!/usr/bin/perl
# SM1549: THE PER-FILE COVERAGE RUN IS FOR THE BUILD MACHINE, AND REFUSES ON A SHARED HOST.
# SM1558: IT NAMES WHAT IT MEASURES, KEEPS A STORE BETWEEN RUNS, AND STOPS CLEANLY ON ITS BUDGET.
#
# tools/coverage-per-file.sh runs every test file alone under Devel::Cover: hours of work that wedged ai-dev
# before (W-2). It asks tools/heavy-lock.sh's heavy_shared, and on a host whose name is in
# LAZYSITE_SHARED_HOSTS (ai-dev by default) it exits 2, makes nothing and starts nothing.
#
# SM1558: it measures one tier (--tier unit|tools|integration|journey|smoke) or --all or the files named, never
# lint, and there is no default. Each file's set goes into the store as soon as that file ends, with a key; a
# run is given a budget and starts no file once it is spent; a file that is current (its test file and every
# source in its set unchanged) is skipped; a run that is killed loses only the file in flight.
#
# The refusals are proved on this very host's name; the runs are proved on a scratch repository of a few tiny
# test files with the host declared unshared, so the real script, the real Devel::Cover and the real extractor
# run on fixtures and nothing else.
#
# Sabotage: delete the `heavy_shared` refusal in coverage-per-file.sh and the "refuses" subtest fails; make the
# worker ignore COVER_DEADLINE and the "budget" subtest fails.
use strict;
use warnings;
use Test::More;
use File::Copy  qw(copy);
use File::Temp  qw(tempdir);
use POSIX       qw(setsid);
use Time::HiRes qw(sleep);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper   qw(repo_root run_child);
use RecorderCopy qw(copy_recorder);

delete @ENV{ grep { /^(?:LAZYSITE_(?:HOST_SHARED|SHARED_HOSTS|SUITE_|TIER|MONTHLY|TEST_)|PERL5OPT$|COVER_)/ } keys %ENV };
my $root = repo_root();
my $tmp  = tempdir( CLEANUP => 1 );

sub spit {
    my ( $p, $t ) = @_;
    ( my $d = $p ) =~ s{/[^/]+$}{};
    system( 'mkdir', '-p', $d );
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
    return;
}

sub slurp {
    open my $f, '<', $_[0] or return '';
    local $/;
    my $t = <$f>;
    close $f;
    return $t;
}

sub scratch {
    my $d = tempdir( DIR => $tmp, CLEANUP => 1 );
    mkdir "$d/tools";
    mkdir "$d/tools/lib";
    copy( "$root/tools/$_", "$d/tools/$_" ) or die "$_: $!" for qw(coverage-per-file.sh coverage-extract.pl coverage-unique.pl coverage-store.pl heavy-lock.sh);
    copy( "$root/tools/lib/CoverStore.pm", "$d/tools/lib/CoverStore.pm" ) or die "CoverStore.pm: $!";
    chmod 0755, "$d/tools/coverage-per-file.sh";
    copy_recorder( $root, $d );
    spit( "$d/lib/Fx.pm", "package Fx;\nsub pick {\n    my (\$v) = \@_;\n    return \$v ? 'yes' : 'no';\n}\n1;\n" );
    spit( "$d/t/unit/a.t", "use lib 'lib';\nuse Fx;\nprint qq{1..1\\nok 1 - ran\\n};\nFx::pick(1);\n" );
    spit( "$d/t/unit/b.t", "use lib 'lib';\nuse Fx;\nprint qq{1..1\\nnot ok 1 - fails\\n};\nFx::pick(0);\nexit 1;\n" );
    spit( "$d/t/run-all.t", "print qq{1..0 # SKIP\\n};\n" );
    spit( "$d/t/lint/l.t",  "print qq{1..1\\nok 1 - lint\\n};\n" );
    return $d;
}

my %UNSHARED = ( LAZYSITE_HOST_SHARED => 0, LAZYSITE_SUITE_CPUS => '' );

sub per_file {
    my ( $d, $env, @args ) = @_;
    local @ENV{ keys %{$env} } = values %{$env};
    my $r = run_child( [ 'bash', "$d/tools/coverage-per-file.sh", @args ], stderr => 'merge', timeout => 300 );
    return ( $r->{status} >> 8, $r->{out} );
}

sub stamp_files {
    my ($out) = @_;
    return map { s{.*/}{}r } sort glob("$out/sets/*.stamp");
}

sub status_files {
    my ($out) = @_;
    return [ map { ( split /\t/ )[0] } split /\n/, slurp("$out/status.tsv") ];
}

subtest 'it refuses on a shared host and starts nothing' => sub {
    my $d    = scratch();
    my $host = `hostname -s`;
    chomp $host;
    for my $env ( { LAZYSITE_SHARED_HOSTS => "$host other-host" }, { LAZYSITE_HOST_SHARED => 1 } ) {
        my ( $rc, $out ) = per_file( $d, $env, '--tier', 'unit', '--out', "$d/out" );
        is( $rc, 2, 'exit 2 (' . join( '', %{$env} ) . ')' ) or diag($out);
        like( $out, qr/is shared: a per-file coverage run is for the build machine only/, '...and says why' );
        ok( !-e "$d/out", 'no output directory was made' );
    }
};

subtest 'a bad argument is refused' => sub {
    my $d = scratch();
    my ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--jobs', 'x' );
    is( $rc, 2, '--jobs x: exit 2' ) or diag($out);
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--bogus' );
    is( $rc, 2, 'an unknown option: exit 2' );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--budget', '0' );
    is( $rc, 2, '--budget 0: exit 2' );
    like( $out, qr/--budget wants a positive whole number of seconds, not '0'/, '...with its reason' );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--budget', 'soon' );
    is( $rc, 2, '--budget soon: exit 2' );
};

subtest 'a tier or --all or files must be named, lint is never measured, and nothing is made when it refuses' => sub {
    my $d = scratch();
    my ( $rc, $out ) = per_file( $d, \%UNSHARED, '--out', "$d/out" );
    is( $rc, 2, 'no tier, no --all, no file: exit 2' );
    like( $out, qr/name what to measure: --tier unit\|tools\|integration\|journey\|smoke, or --all, or test files \(there is no default\)/, '...and says there is no default' );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'lint', '--out', "$d/out" );
    is( $rc, 2, '--tier lint: exit 2' );
    like( $out, qr/lint is not measured: t\/lint covers no product code, so there is nothing for the ranking to read/, '...with the sentence that says why' );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, 't/lint/l.t', '--out', "$d/out" );
    is( $rc, 2, 'a lint file named: exit 2' );
    like( $out, qr/lint is not measured: t\/lint\/l\.t covers no product code/, '...with the sentence' );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'bogus', '--out', "$d/out" );
    is( $rc, 2, '--tier bogus: exit 2' );
    like( $out, qr/--tier is one of unit, tools, integration, journey, smoke, not 'bogus'/, '...naming the tiers' );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--all', '--out', "$d/out" );
    is( $rc, 2, '--tier with --all: exit 2' );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', 't/unit/a.t', '--out', "$d/out" );
    is( $rc, 2, '--tier with a file: exit 2' );
    ok( !-e "$d/out", 'no output directory was made by any of them' );
};

subtest 'on an unshared host each file gets its own set, key, status and no leftover DB' => sub {
    my $d = scratch();
    my ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--out', "$d/out", '--jobs', 2 );
    is( $rc, 0, 'exit 0: a failing test file does not fail the run' ) or diag($out);
    like( $out, qr/^coverage-per-file: 2 file\(s\): 0 current, 2 never measured, 0 changed; 2 at a time/m, 'it says what it found in the store' );
    like( $out, qr/^coverage-per-file: done; measured 2, already current 0, still to do 0; 1 not passing/m, 'and how many it measured, found current and has left' ) or diag($out);
    my %st = map { my @f = split /\t/; ( $f[0] => \@f ) } split /\n/, slurp("$d/out/status.tsv");
    is_deeply( [ sort keys %st ], [qw(t/unit/a.t t/unit/b.t)], 'the tier: its test files, not run-all.t, not lint, not another tier' );
    is( $st{'t/unit/a.t'}[1], 'pass', 'a passing file is pass' );
    is( $st{'t/unit/b.t'}[1], 'fail', 'a failing file is fail' );
    like( $st{'t/unit/b.t'}[2], qr/^\d+$/, 'with its seconds' );
    my $a = slurp("$d/out/sets/t__unit__a.t.tsv");
    my $b = slurp("$d/out/sets/t__unit__b.t.tsv");
    like( $a, qr/^line\tlib\/Fx\.pm\t4$/m, 'a set for the passing file: lib/Fx.pm line 4' );
    like( $b, qr/^line\tlib\/Fx\.pm\t4$/m, 'a set for the FAILING file too' );
    unlike( $a . $b, qr{\bt/|^line\tt}m, 'no t/ file is in either set' );
    like( $a, qr/^branch\tlib\/Fx\.pm\t4:0$/m, 'a branch arm that ran is in a' );
    unlike( $a, qr/^branch\tlib\/Fx\.pm\t4:1$/m, 'the other arm is not' );
    like( $b, qr/^branch\tlib\/Fx\.pm\t4:1$/m, 'b took the other arm' );
    is_deeply( [ stamp_files("$d/out") ], [qw(t__unit__a.t.stamp t__unit__b.t.stamp)], 'a key beside each set' );
    my $stamp = slurp("$d/out/sets/t__unit__b.t.stamp");
    like( $stamp, qr/^result\tfail$/m,                      'the key holds the result' );
    like( $stamp, qr/^source\tlib\/Fx\.pm\t[0-9a-f]{64}$/m, '...and the hash of a source the set touches' );
    ok( !-e "$d/out/db" || !glob("$d/out/db/*"), 'the cover DBs are deleted' );
    ok( !glob("$d/out/sets/.*.part"),            'no half-written set is left' );
    ok( -s "$d/out/logs/t__unit__b.t.log" && !-e "$d/out/logs/t__unit__a.t.log", 'the failing file keeps its output; the passing one does not' );
    my $u = run_child( [ $^X, "$root/tools/coverage-unique.pl", '--root', $d, "$d/out" ], stderr => 'merge' )->{out};
    my ($head) = split /\n/, $u;
    is( $head, '# coverage store: 2 of 2 test files measured and current, 0 stale, 0 not yet measured (unit: 2 current, 0 stale, 0 not measured)', 'the ranking reads both as current' ) or diag($u);
    my %u = map { my @f = split /\t/; ( $f[0] => \@f ) } grep { !/^#/ } split /\n/, $u;
    is_deeply( [ @{ $u{'t/unit/a.t'} }[ 3, 4 ] ], [ 0, 1 ], 'ranked: a has one unique branch arm' ) or diag($u);
    is_deeply( [ @{ $u{'t/unit/b.t'} }[ 3, 4 ] ], [ 0, 1 ], '...and so has b' );
    is( $u{'t/unit/b.t'}[5], 'fail', 'the ranking carries the result' );
};

subtest 'a file named on the command line is the only one run, and the monthly list is left out of a tier' => sub {
    my $d = scratch();
    spit( "$d/t/tiers/monthly.list", "# none yet\nt/unit/b.t\n" );
    my ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--out', "$d/o1" );
    is( $rc, 0, 'exit 0' ) or diag($out);
    is_deeply( status_files("$d/o1"), ['t/unit/a.t'], 'the tier leaves out a monthly file' );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--out', "$d/o2", 't/unit/b.t' );
    is_deeply( status_files("$d/o2"), ['t/unit/b.t'], 'a monthly file named on the command line IS run (LAZYSITE_TIER=all)' ) or diag($out);
    spit( "$d/t/tools/t.t", "use lib 'lib';\nuse Fx;\nprint qq{1..1\\nok 1 - tools\\n};\nFx::pick(1);\n" );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--all', '--out', "$d/o3" );
    is_deeply( [ sort @{ status_files("$d/o3") } ], [qw(t/tools/t.t t/unit/a.t)], '--all is every measured tier: not lint, not run-all.t, not the monthly file' ) or diag($out);
};

subtest 'a second run measures only what changed; a current file is skipped' => sub {
    my $d = scratch();
    my $o = "$d/store";
    my ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--out', $o );
    like( $out, qr/done; measured 2, already current 0, still to do 0/, 'the first run measures both' ) or diag($out);
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--out', $o );
    is( $rc, 0, 'exit 0' ) or diag($out);
    like( $out, qr/: 2 file\(s\): 2 current, 0 never measured, 0 changed;/, 'the second run finds both current' );
    like( $out, qr/done; measured 0, already current 2, still to do 0; 0 not passing/, '...and measures none' ) or diag($out);
    is( slurp("$o/status.tsv"), '', 'its status is empty' );
    # a's test file changes: only a is measured
    spit( "$d/t/unit/a.t", "use lib 'lib';\nuse Fx;\nprint qq{1..1\\nok 1 - ran again\\n};\nFx::pick(1);\n" );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--out', $o );
    like( $out, qr/: 2 file\(s\): 1 current, 0 never measured, 1 changed;/, 'a changed test file is changed' );
    is_deeply( status_files($o), ['t/unit/a.t'], 'only a was measured' );
    # the source both touch changes: both are measured
    spit( "$d/lib/Fx.pm", "package Fx;\nsub pick {\n    my (\$v) = \@_;\n    return \$v ? 'yes' : 'no';    # changed\n}\n1;\n" );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--out', $o );
    like( $out, qr/: 2 file\(s\): 0 current, 0 never measured, 2 changed;/, 'a changed source makes every file that touches it changed' );
    is_deeply( [ sort @{ status_files($o) } ], [qw(t/unit/a.t t/unit/b.t)], 'both were measured' );
    # a new test file is measured before the changed ones
    spit( "$d/t/unit/c.t", "use lib 'lib';\nuse Fx;\nprint qq{1..1\\nok 1 - c\\n};\nFx::pick(1);\n" );
    spit( "$d/lib/Fx.pm", "package Fx;\nsub pick {\n    my (\$v) = \@_;\n    return \$v ? 'yes' : 'no';    # changed again\n}\n1;\n" );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--out', $o, '--jobs', 1 );
    my @order = @{ status_files($o) };
    is( $order[0], q{t/unit/c.t}, q{never measured first (c), before the changed files} ) or diag($out);
    is_deeply( [ sort @order ], [qw(t/unit/a.t t/unit/b.t t/unit/c.t)], q{...and the changed ones after it} );
};

subtest 'the budget: no file starts once it is spent, the next run goes on, and a started file finishes' => sub {
    my $d = scratch();
    unlink "$d/t/unit/a.t", "$d/t/unit/b.t";
    spit( "$d/t/unit/s$_.t", "use lib 'lib';\nuse Fx;\nFx::pick(1);\nselect( undef, undef, undef, 3 );\nprint qq{1..1\\nok 1 - slept\\n};\n" ) for 1 .. 3;
    my $o = "$d/store";
    my ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--out', $o, '--jobs', 1, '--budget', 2 );
    is( $rc, 0, 'a spent budget is a clean stop: exit 0' ) or diag($out);
    like( $out, qr/a budget of 2 s/, 'the run says its budget' );
    like( $out, qr/the budget of 2 s is spent; the rest waits for the next run/, 'it says it stopped on the budget' );
    like( $out, qr/done; measured 1, already current 0, still to do 2;/, 'one file was started, it finished, two are left' ) or diag($out);
    is_deeply( status_files($o), ['t/unit/s1.t'], 'the file started within the budget finished and is recorded' );
    is_deeply( [ stamp_files($o) ], ['t__unit__s1.t.stamp'], '...with its set and key; the others have none' );
    ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--out', $o, '--jobs', 1, '--budget', 600 );
    like( $out, qr/: 3 file\(s\): 1 current, 2 never measured, 0 changed;/, 'the next run finds one current' );
    like( $out, qr/done; measured 2, already current 1, still to do 0;/, '...and measures the other two' ) or diag($out);
    unlike( $out, qr/is spent/, 'a budget with room does not stop' );
};

# Start the run as its own process group and wait for a condition; kill the group.
sub start_group {
    my (@cmd) = @_;
    my $pid = fork;
    die "fork: $!" unless defined $pid;
    if ( !$pid ) {
        setsid();
        open STDOUT, '>', '/dev/null';
        open STDERR, '>', '/dev/null';
        open STDIN,  '<', '/dev/null';
        exec @cmd or exit 127;
    }
    return $pid;
}

sub wait_for {
    my ( $what, $max ) = @_;
    for ( 1 .. $max * 5 ) { return 1 if $what->(); sleep 0.2 }
    return 0;
}

subtest 'a run that is killed loses only the file in flight' => sub {
    my $d = scratch();
    unlink "$d/t/unit/a.t", "$d/t/unit/b.t";
    spit( "$d/t/unit/k1.t", "use lib 'lib';\nuse Fx;\nFx::pick(1);\nprint qq{1..1\\nok 1\\n};\n" );
    spit( "$d/t/unit/k2.t", "use lib 'lib';\nuse Fx;\nFx::pick(0);\nprint qq{1..1\\nok 1\\n};\n" );
    spit( "$d/t/unit/k3.t", "use lib 'lib';\nuse Fx;\nFx::pick(1);\nopen my \$p, '>', '$d/k3.pid' or die; print {\$p} \$\$; close \$p;\nselect( undef, undef, undef, 120 );\nprint qq{1..1\\nok 1\\n};\n" );
    my $o   = "$d/store";
    my $pid = do {
        local @ENV{ keys %UNSHARED } = values %UNSHARED;
        start_group( 'bash', "$d/tools/coverage-per-file.sh", '--tier', 'unit', '--out', $o, '--jobs', 1 );
    };
    my $up = wait_for( sub { -e "$d/k3.pid" && -e "$o/sets/t__unit__k2.t.stamp" }, 120 );
    ok( $up, 'k1 and k2 are measured and k3 is running' ) or diag( slurp("$o/status.tsv") );
    kill 'KILL', -$pid;    # the run's own process group (it started it)
    waitpid $pid, 0;
    if ( open my $kp, '<', "$d/k3.pid" ) {
        my $k3 = <$kp>;
        close $kp;
        kill 'KILL', $k3 if $k3 && $k3 =~ /^\d+$/; # the test file in flight, which the run started
    }
    is_deeply( [ stamp_files($o) ], [qw(t__unit__k1.t.stamp t__unit__k2.t.stamp)], 'the files that ended have their set and key; the one in flight has none' );
    ok( !-e "$o/sets/t__unit__k3.t.tsv", '...no set for it either' );
    is_deeply( status_files($o), [qw(t/unit/k1.t t/unit/k2.t)], 'its status holds what ended' );
    my $u = run_child( [ $^X, "$root/tools/coverage-unique.pl", '--root', $d, $o ], stderr => 'merge' )->{out};
    like( $u, qr/^# coverage store: 2 of 3 test files measured and current, 0 stale, 1 not yet measured/m, 'the ranking counts the two as current and the third as not measured' ) or diag($u);
    unlike( $u, qr/k3/, 'k3 is not ranked' );
    spit( "$d/t/unit/k3.t", "use lib 'lib';\nuse Fx;\nFx::pick(1);\nprint qq{1..1\\nok 1\\n};\n" );
    my ( $rc, $out ) = per_file( $d, \%UNSHARED, '--tier', 'unit', '--out', $o );
    like( $out, qr/done; measured 1, already current 2, still to do 0;/, 'the next run measures only the file that was in flight' ) or diag($out);
    is_deeply( status_files($o), ['t/unit/k3.t'], 'which is k3' );
};

done_testing;

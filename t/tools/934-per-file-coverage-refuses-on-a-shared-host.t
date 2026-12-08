#!/usr/bin/perl
# SM1549: THE PER-FILE COVERAGE RUN IS FOR THE BUILD MACHINE, AND REFUSES ON A SHARED HOST.
#
# tools/coverage-per-file.sh runs every test file alone under Devel::Cover: hours of work that wedged ai-dev
# before (W-2). It asks tools/heavy-lock.sh's heavy_shared, and on a host whose name is in
# LAZYSITE_SHARED_HOSTS (ai-dev by default) it exits 2, makes nothing and starts nothing.
#
# The refusal is proved on this very host's name; the run itself is proved on a scratch repository of two
# tiny test files (one passes, one fails) with the host declared unshared, so the real script, the real
# Devel::Cover and the real extractor run on two fixtures and nothing else.
#
# Sabotage: delete the `heavy_shared` refusal in coverage-per-file.sh and the "refuses" subtest fails.
use strict;
use warnings;
use Test::More;
use File::Copy qw(copy);
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);
use RecorderCopy qw(copy_recorder);

delete @ENV{ grep { /^(?:LAZYSITE_(?:HOST_SHARED|SHARED_HOSTS|SUITE_|TIER|MONTHLY|TEST_)|PERL5OPT$)/ } keys %ENV };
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
    copy( "$root/tools/$_", "$d/tools/$_" ) or die "$_: $!" for qw(coverage-per-file.sh coverage-extract.pl coverage-unique.pl heavy-lock.sh);
    chmod 0755, "$d/tools/coverage-per-file.sh";
    copy_recorder( $root, $d );
    spit( "$d/lib/Fx.pm",     "package Fx;\nsub pick {\n    my (\$v) = \@_;\n    return \$v ? 'yes' : 'no';\n}\n1;\n" );
    spit( "$d/t/a.t",         "use lib 'lib';\nuse Fx;\nprint qq{1..1\\nok 1 - ran\\n};\nFx::pick(1);\n" );
    spit( "$d/t/b.t",         "use lib 'lib';\nuse Fx;\nprint qq{1..1\\nnot ok 1 - fails\\n};\nFx::pick(0);\nexit 1;\n" );
    spit( "$d/t/run-all.t",   "print qq{1..0 # SKIP\\n};\n" );
    return $d;
}

sub per_file {
    my ( $d, $env, @args ) = @_;
    local @ENV{ keys %{$env} } = values %{$env};
    my $r = run_child( [ 'bash', "$d/tools/coverage-per-file.sh", @args ], stderr => 'merge', timeout => 300 );
    return ( $r->{status} >> 8, $r->{out} );
}

subtest 'it refuses on a shared host and starts nothing' => sub {
    my $d    = scratch();
    my $host = `hostname -s`;
    chomp $host;
    for my $env ( { LAZYSITE_SHARED_HOSTS => "$host other-host" }, { LAZYSITE_HOST_SHARED => 1 } ) {
        my ( $rc, $out ) = per_file( $d, $env, '--out', "$d/out" );
        is( $rc, 2, 'exit 2 (' . join( '', %{$env} ) . ')' ) or diag($out);
        like( $out, qr/is shared: a per-file coverage run is for the build machine only/, '...and says why' );
        ok( !-e "$d/out", 'no output directory was made' );
    }
};

subtest 'a bad argument is refused' => sub {
    my $d = scratch();
    my ( $rc, $out ) = per_file( $d, { LAZYSITE_HOST_SHARED => 0 }, '--jobs', 'x' );
    is( $rc, 2, '--jobs x: exit 2' ) or diag($out);
    ( $rc, $out ) = per_file( $d, { LAZYSITE_HOST_SHARED => 0 }, '--bogus' );
    is( $rc, 2, 'an unknown option: exit 2' );
};

subtest 'on an unshared host each file gets its own set, status and no leftover DB' => sub {
    my $d = scratch();
    my ( $rc, $out ) = per_file( $d, { LAZYSITE_HOST_SHARED => 0, LAZYSITE_SUITE_CPUS => '' }, '--out', "$d/out", '--jobs', 2 );
    is( $rc, 0, 'exit 0: a failing test file does not fail the run' ) or diag($out);
    my %st = map { my @f = split /\t/; ( $f[0] => \@f ) } split /\n/, slurp("$d/out/status.tsv");
    is_deeply( [ sort keys %st ], [qw(t/a.t t/b.t)], 'the default list: every t/*.t but run-all.t' );
    is( $st{'t/a.t'}[1], 'pass', 'a passing file is pass' );
    is( $st{'t/b.t'}[1], 'fail', 'a failing file is fail' );
    like( $st{'t/b.t'}[2], qr/^\d+$/, 'with its seconds' );
    my $a = slurp("$d/out/sets/t__a.t.tsv");
    my $b = slurp("$d/out/sets/t__b.t.tsv");
    like( $a, qr/^line\tlib\/Fx\.pm\t4$/m,    'a set for the passing file: lib/Fx.pm line 4' );
    like( $b, qr/^line\tlib\/Fx\.pm\t4$/m,    'a set for the FAILING file too' );
    unlike( $a . $b, qr{\bt/|^line\tt}m, 'no t/ file is in either set' );
    like( $a, qr/^branch\tlib\/Fx\.pm\t4:0$/m, 'a branch arm that ran is in a' );
    unlike( $a, qr/^branch\tlib\/Fx\.pm\t4:1$/m, 'the other arm is not' );
    like( $b, qr/^branch\tlib\/Fx\.pm\t4:1$/m, 'b took the other arm' );
    ok( !-e "$d/out/db" || !glob("$d/out/db/*"), 'the cover DBs are deleted' );
    ok( -s "$d/out/logs/t__b.t.log" && !-e "$d/out/logs/t__a.t.log", 'the failing file keeps its output; the passing one does not' );
    my $u = run_child( [ $^X, "$root/tools/coverage-unique.pl", "$d/out" ], stderr => 'merge' )->{out};
    my %u = map { my @f = split /\t/; ( $f[0] => \@f ) } split /\n/, $u;
    is_deeply( [ @{ $u{'t/a.t'} }[ 3, 4 ] ], [ 0, 1 ], 'ranked: a has one unique branch arm' ) or diag($u);
    is_deeply( [ @{ $u{'t/b.t'} }[ 3, 4 ] ], [ 0, 1 ], '...and so has b' );
    is( $u{'t/b.t'}[5], 'fail', 'the ranking carries the result' );
};

subtest 'a file named on the command line is the only one run, and the monthly list is left out of the default list' => sub {
    my $d = scratch();
    spit( "$d/t/tiers/monthly.list", "# none yet\nt/b.t\n" );
    my ( $rc, $out ) = per_file( $d, { LAZYSITE_HOST_SHARED => 0, LAZYSITE_SUITE_CPUS => '' }, '--out', "$d/o1" );
    is( $rc, 0, 'exit 0' ) or diag($out);
    is_deeply( [ map { ( split /\t/ )[0] } split /\n/, slurp("$d/o1/status.tsv") ], ['t/a.t'], 'the default list leaves out a monthly file' );
    ( $rc, $out ) = per_file( $d, { LAZYSITE_HOST_SHARED => 0, LAZYSITE_SUITE_CPUS => '' }, '--out', "$d/o2", 't/b.t' );
    is_deeply( [ map { ( split /\t/ )[0] } split /\n/, slurp("$d/o2/status.tsv") ], ['t/b.t'], 'a monthly file named on the command line IS run (LAZYSITE_TIER=all)' ) or diag($out);
};

done_testing;

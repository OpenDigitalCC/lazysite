#!/usr/bin/perl
# SM1548: every whole-suite run records one row per test file - kind, host, commit, file, result,
# tests, seconds - in the test history (tmp/test-history/, a TSV a month), so pruning and flake-hunting
# rest on evidence. The data is prove's own: the runners give prove `--formatter TestHistory`
# (tools/lib/TestHistory.pm), which writes a row when a file's TAP ends. Nothing extra runs.
#
# Proved with a real prove over five stub test files (one passes with 2 tests, one fails, one skips,
# one passes after a second, one hangs past a 2-second file limit and is killed by the real
# tools/test-file-limit.sh), and by reading the runners.
#
# Sabotage: leave `--formatter TestHistory` off the prove line and no row is written; make the
# formatter not look at tools/test-file-limit.sh's `not ok` line and the hung file is a plain fail.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use Cwd        qw(getcwd);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();
my $d    = tempdir( CLEANUP => 1 );

sub spit {
    my ( $p, $t ) = @_;
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
}
sub slurp { open my $f, '<', $_[0] or return ''; local $/; my $t = <$f>; close $f; $t }

make_path("$d/t");
spit( "$d/t/a-pass.t", "use Test::More tests => 2; ok(1); ok(1);\n" );
spit( "$d/t/b-fail.t", "use Test::More tests => 3; ok(1); ok(0); ok(1);\n" );
spit( "$d/t/c-skip.t", "use Test::More skip_all => 'no nginx here';\n" );
spit( "$d/t/d-slow.t", "use Test::More tests => 1; select(undef, undef, undef, 1.2); ok(1);\n" );
spit( "$d/t/e-hang.t", "use Test::More tests => 1; sleep 60; ok(1);\n" );
my @files = map { "t/$_" } qw(a-pass.t b-fail.t c-skip.t d-slow.t e-hang.t);

# The runner this test runs under may have named the real store: nothing here may reach it.
delete @ENV{ grep { /^LAZYSITE_TEST_/ } keys %ENV };
local $ENV{PERL5LIB} = "$root/tools/lib" . ( $ENV{PERL5LIB} ? ":$ENV{PERL5LIB}" : '' );

sub prove_in {
    my ( $dir, $store, @files ) = @_;
    my $here = getcwd();
    chdir $dir or die "$dir: $!";
    local $ENV{LAZYSITE_TEST_HISTORY}    = $store;
    local $ENV{LAZYSITE_TEST_RUN_KIND}   = 'gate';
    local $ENV{LAZYSITE_TEST_RUN_HOST}   = 'buildbox.example.invalid';
    local $ENV{LAZYSITE_TEST_RUN_COMMIT} = '0123456789abcdef0123';
    local $ENV{LAZYSITE_TEST_FILE_LIMIT} = 2;
    my $r = run_child( [ 'prove', '--exec', "$root/tools/test-file-limit.sh", '--formatter', 'TestHistory', '-j2', @files ], stderr => 'merge' );
    chdir $here;
    return $r;
}

my $store = "$d/store";
make_path($store);

# An old row already in the store goes when a run writes.
spit( "$store/2020-01.tsv", "2020-01-02T03:04:05Z\tlocal\toldbox\tdeadbeef0000\tt/ancient.t\tpass\t1\t0.1\n" );

my $r = prove_in( $d, $store, @files );
is( $r->{status} >> 8, 1, 'prove still fails the run for the failing and the killed file' ) or diag( $r->{out} );
like( $r->{out}, qr/Test Summary Report/, 'and prints its own report as before' );
like( $r->{out}, qr/e-hang\.t/,           'and names the hung file' );

my @months = grep { !/^\.lock$/ } map { s{.*/}{}r } glob("$store/*");
is( scalar( grep { /^\d{4}-\d\d\.tsv$/ } @months ), 1, 'one TSV for the month' ) or diag("@months");
ok( !-e "$store/2020-01.tsv", 'the row older than 180 days was pruned when the run wrote' );
my ($tsv) = glob("$store/????-??.tsv");
my %row;
for my $l ( grep { length } split /\n/, slurp($tsv) ) {
    my @f = split /\t/, $l, -1;
    is( scalar @f, 8, "a row has 8 fields: $f[4]" );
    $row{ $f[4] } = { ts => $f[0], kind => $f[1], host => $f[2], commit => $f[3], result => $f[5], tests => $f[6], secs => $f[7] };
}
is_deeply( [ sort keys %row ], [ sort @files ], 'one row per test file' );
my ( $any, @others ) = values %row;
like( $any->{ts}, qr/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/, 'the time is UTC ISO' );
is( $_->{kind},   'gate',         'the run kind' )              for $any, @others;
is( $_->{host},   'buildbox',     'the host, short' )           for $any, @others;
is( $_->{commit}, '0123456789ab', 'the commit, 12 characters' ) for $any, @others;

is( $row{'t/a-pass.t'}{result}, 'pass', 'a pass' );
is( $row{'t/a-pass.t'}{tests},  2,      'with its 2 tests' );
is( $row{'t/b-fail.t'}{result}, 'fail', 'a fail' );
is( $row{'t/b-fail.t'}{tests},  3,      'with its 3 tests' );
is( $row{'t/c-skip.t'}{result}, 'skip', 'a skip' );
is( $row{'t/c-skip.t'}{tests},  0,      'with no tests' );
is( $row{'t/e-hang.t'}{result}, 'timeout', 'the file test-file-limit.sh killed is a timeout, not a plain fail' );
is( $row{'t/e-hang.t'}{tests}, '-', 'its test count unknown' );
cmp_ok( $row{'t/d-slow.t'}{secs}, '>=', 1.1, 'the seconds are wall time: the slow file took over a second' );
cmp_ok( $row{'t/d-slow.t'}{secs}, '<',  30,  '...and not the whole run' );
cmp_ok( $row{'t/e-hang.t'}{secs}, '>=', 1.9, 'the hung file took about its limit' );
like( $row{'t/a-pass.t'}{secs}, qr/^\d+\.\d{3}$/, 'seconds to the millisecond' );

# A second run appends: the store is append-only.
prove_in( $d, $store, 't/a-pass.t' );
my @lines = grep { length } split /\n/, slurp($tsv);
is( scalar @lines, 6, 'a second run appends its row, and changes none' );

# No store named: nothing is written. A store that cannot be written: one warning, the run is unharmed.
{
    my $none = "$d/none";
    my $q    = prove_in( $d, '', 't/a-pass.t' );
    is( $q->{status}, 0, 'with no store named the run passes' );
    ok( !-e $none, 'and nothing is written' );
    spit( "$d/afile", "not a directory\n" );
    $q = prove_in( $d, "$d/afile/store", 't/a-pass.t' );
    is( $q->{status}, 0, 'a store that cannot be made does not fail the run' ) or diag( $q->{out} );
    like( $q->{out}, qr/test-history: the run is not being recorded/, 'it says so, once' );
    my @w = $q->{out} =~ /not being recorded/g;
    is( scalar @w, 1, 'one warning' );
}

# The runners: every whole-suite prove line gives the formatter; the kinds are set.
{
    my %want = ( 'tools/suite.sh' => 2, 'tools/precheck.sh' => 1, 'tools/release.sh' => 3 );    # n1002: the suite, a patch gate's tests, the re-run of failed files
    for my $f ( sort keys %want ) {
        my $n = 0;
        open my $fh, '<', "$root/$f" or die "$f: $!";
        while (<$fh>) {
            next if /^\s*#/;
            $n++ if /\$HEAVY_RUN\s+prove\s+\$HEAVY_PROVE_EXEC\s+\$HEAVY_PROVE_RECORD\b/;
        }
        is( $n, $want{$f}, "$f gives its prove the history formatter ($want{$f})" );
    }
    my $suite = slurp("$root/tools/suite.sh");
    like( $suite, qr/export LAZYSITE_TEST_RUN_KIND=nightly/, 'the nightly says nightly' );
    like( $suite, qr/LAZYSITE_TEST_RUN_KIND:-branch.*LAZYSITE_TEST_RUN_KIND:-local/s, 'a tree run says branch, any other local' );
    like( slurp("$root/tools/release.sh"), qr/LAZYSITE_TEST_RUN_KIND=gate LAZYSITE_TEST_RUN_COMMIT="\$TARGET_SHA"/, 'the gate says gate, at the commit it tests' );
    like( slurp("$root/tools/handoff.sh"), qr/record-log --kind branch\b/, 'a handoff suite run (on the build machine, SM1550) says branch' );
    like( slurp("$root/tools/handoff.sh"), qr/LAZYSITE_TEST_RUN_KIND=branch bash tools\/precheck\.sh/, 'and so does its precheck' );
}

# heavy_limits names the formatter, puts tools/lib where prove looks, and says where the store is.
{
    spit( "$d/hl.sh", <<"SH" );
. "$root/tools/heavy-lock.sh"
heavy_limits 1h
echo "RECORD=\$HEAVY_PROVE_RECORD"
echo "LIB=\$PERL5LIB"
echo "STORE=\${LAZYSITE_TEST_HISTORY-unset}"
SH
    delete local $ENV{PERL5LIB};
    delete local $ENV{LAZYSITE_TEST_HISTORY};
    my $o = run_child( [ 'bash', "$d/hl.sh" ], stderr => 'merge' )->{out};
    like( $o, qr/^RECORD=--formatter TestHistory$/m, 'HEAVY_PROVE_RECORD is the formatter' );
    like( $o, qr{^LIB=\Q$root\E/tools/lib$}m,        'tools/lib is on PERL5LIB' );
    like( $o, qr{^STORE=\S+/tmp/test-history$}m, 'the store is tmp/test-history of the main checkout' );
    local $ENV{LAZYSITE_TEST_HISTORY} = '';
    $o = run_child( [ 'bash', "$d/hl.sh" ], stderr => 'merge' )->{out};
    like( $o, qr/^STORE=$/m, 'a store named empty stays empty: record nothing' );
}

done_testing();

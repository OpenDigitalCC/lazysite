#!/usr/bin/perl
# SM1557: `test-history.pl report-faults --month YYYY-MM` prints, per tier, the CPU-hours the
# history holds for the month, the faults the suite found, and faults per CPU-hour, then the test
# files that caught each fault.
#
# A fixture history and a fixture faults.tsv. Tier is the top directory under t/; a row that is not
# under t/ is its own first path part. Only kind=product with a test file counts; `field`, test and
# host faults and other months do not.
#
# Sabotage: count a kind=test row, or a `field` row, as found by the suite and the unit and tools
# faults change; take the tier from the file's last directory and the tier names change.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();
my $tool = "$root/tools/test-history.pl";
my $d    = tempdir( CLEANUP => 1 );
delete @ENV{ grep { /^LAZYSITE_TEST_/ } keys %ENV };

sub spit {
    my ( $p, $t ) = @_;
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
}
sub row { return join( "\t", @_ ) . "\n" }
sub rep {
    my @a = @_;
    my $r = run_child( [ $^X, $tool, @a ], stderr => 'merge' );
    return ( $r->{status} >> 8, $r->{out} );
}

my $store = "$d/store";
make_path($store);

# 7200 s of unit, 1800 s of tools, 1800 s of soak (a row outside t/), 100 s of lint, no time on one file.
# November holds a row that must not count in December.
spit( "$store/2026-11.tsv", row( '2026-11-30T23:00:00Z', 'nightly', 'b1', 'aaaaaaaaaaaa', 't/unit/x/1-a.t', 'pass', 1, 99999 ) );
spit(
    "$store/2026-12.tsv",
    row( '2026-12-01T01:00:00Z', 'nightly', 'b1', 'bbbbbbbbbbbb', 't/unit/x/1-a.t',  'pass', 5, 3600 )
        . row( '2026-12-02T01:00:00Z', 'nightly', 'b1', 'cccccccccccc', 't/unit/y/2-b.t',  'fail', 5, 3600 )
        . row( '2026-12-02T01:00:00Z', 'nightly', 'b1', 'cccccccccccc', 't/tools/3-c.t',   'fail', 2, 1800 )
        . row( '2026-12-03T01:00:00Z', 'nightly', 'b1', 'dddddddddddd', 'soak/load',       'pass', 1, 1800 )
        . row( '2026-12-03T01:00:00Z', 'nightly', 'b1', 'dddddddddddd', 't/lint/4-d.t',    'pass', 1, 100 )
        . row( '2026-12-03T01:00:00Z', 'nightly', 'b1', 'dddddddddddd', 't/lint/5-e.t',    'pass', '-', '-' )
        . "not a row\n"
);

spit(
    "$d/faults.tsv",
    row(qw(id date kind caught_by note))
        . row( 'n1',  '2026-12-02', 'product', 't/unit/y/2-b.t',  'found by a unit test' )
        . row( 'n2',  '2026-12-02', 'product', 't/tools/3-c.t',   'found by a tools test' )
        . row( 'n3',  '2026-12-03', 'product', 't/unit/x/1-a.t',  'a second unit fault' )
        . row( 'n4',  '2026-12-03', 'product', 'field',           'a site found it' )
        . row( 'n5',  '2026-12-03', 'test',    't/lint/4-d.t',    'the test was wrong' )
        . row( 'n6',  '2026-12-03', 'host',    't/lint/4-d.t',    'the host was wrong' )
        . row( 'n7',  '2026-11-30', 'product', 't/unit/x/1-a.t',  'found in November' )
        . row( 'n8',  '2026-12-04', 'product', 'soak/load',       'found by the soak tier' )
);

my ( $rc, $o ) = rep( '--store', $store, 'report-faults', '--month', '2026-12', '--faults', "$d/faults.tsv" );
is( $rc, 0, 'the report runs' ) or diag($o);
like( $o, qr/^faults found per CPU-hour, 2026-12/m, 'it names the month' );
like( $o, qr/^unit\s+2\.000\s+2\s+1\.000$/m,   'unit: 7200 s is 2 CPU-hours, 2 faults, 1 per CPU-hour' );
like( $o, qr/^tools\s+0\.500\s+1\s+2\.000$/m,  'tools: 1800 s is 0.5 CPU-hours, 1 fault, 2 per CPU-hour' );
like( $o, qr/^soak\s+0\.500\s+1\s+2\.000$/m,   'a row outside t/ is a tier of its own name' );
like( $o, qr/^lint\s+0\.028\s+0\s+0\.000$/m,   'lint: time but no fault is 0 per CPU-hour' );
like( $o, qr/^all\s+3\.028\s+4\s+1\.321$/m,    'the total line adds the tiers' );
unlike( $o, qr/99999|27\.7/, 'a row of another month is not counted' );
like( $o, qr/^found in the field, not by a test: 1$/m, 'a field fault is counted apart' );
unlike( $o, qr/the test was wrong|the host was wrong|found in November/, 'a test or host fault and another month are not listed' );
like( $o, qr{^  2026-12-02  n1  t/unit/y/2-b\.t  found by a unit test$}m,  'each fault the suite found is listed with the file that caught it' );
like( $o, qr{^  2026-12-04  n8  soak/load  found by the soak tier$}m,        'a soak fault is listed too' );
unlike( $o, qr/a site found it/, 'a field fault is not listed as caught by a file' );

# A tier with no history rows divides by nothing.
( $rc, $o ) = rep( '--store', "$d/nowhere", 'report-faults', '--month', '2026-12', '--faults', "$d/faults.tsv" );
is( $rc, 0, 'an empty history is not an error' );
like( $o, qr/^no history rows for this month/m, 'and says so' );
like( $o, qr/^unit\s+0\.000\s+2\s+-$/m, 'a tier with faults and no time has no rate' );

# A month with nothing.
( $rc, $o ) = rep( '--store', $store, 'report-faults', '--month', '2026-10', '--faults', "$d/faults.tsv" );
like( $o, qr/^  none$/m, 'a month with no faults says none' );

# Usage.
( $rc, $o ) = rep( '--store', $store, 'report-faults' );
is( $rc, 2, 'no month is a usage error' );
( $rc, $o ) = rep( '--store', $store, 'report-faults', '--month', '2026-13' );
is( $rc, 2, 'a bad month is a usage error' );
( $rc, $o ) = rep( '--store', $store, 'report-faults', '--month', '2026-12', '--faults', "$d/missing.tsv" );
is( $rc, 2, 'a faults file that is not there is an error, not an empty report' );

# The store is only read.
my $before = join '', map { -s $_ } sort glob("$store/*.tsv");
rep( '--store', $store, 'report-faults', '--month', '2026-12', '--faults', "$d/faults.tsv" );
is( join( '', map { -s $_ } sort glob("$store/*.tsv") ), $before, 'the report wrote nothing' );

done_testing();

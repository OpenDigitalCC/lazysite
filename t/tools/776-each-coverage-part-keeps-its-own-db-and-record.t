#!/usr/bin/perl
# SM1449 R2, the driver's side: each part of a split group is measured on its own - its
# own cover DB, its own tests, its own floor file, its own pass record - so a stop part
# way through the group loses the part it was in, a later run reuses the parts that
# passed, and a changed test re-measures one part. A group or part that took over an hour
# says so. A stub coverage.sh (t/lib/CoverageGroupsRig.pm), nothing instrumented.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use CoverageGroupsRig qw(rig parts groups digest spit slurp);

sub add_tests { my ( $d, $n ) = @_; spit( sprintf( "%s/t/unit/processor/%03d-x.t", $d, $_ ), "ok 1;\n" ) for 1 .. $n }
sub ran       { my ($d) = @_; return map { /^RAN (\S+)/ ? $1 : () } split /\n/, slurp("$d/calls") }

subtest 'every part is measured in its own DB, on its own tests, and recorded on its own' => sub {
    my $d = rig();
    add_tests( $d, 59 );    # three parts
    my ( $rc, $o ) = parts( $d, '--check' );
    is( $rc, 0, 'the run passes' ) or diag($o);
    my @ran = ran($d);
    is( scalar( grep {/^processor-[123]$/} @ran ), 3, 'the three parts were each run' );
    is( scalar( grep { $_ eq 'processor' } @ran ),  0, 'and the whole group was not' );
    my $calls = slurp("$d/calls");
    for my $p ( 1 .. 3 ) {
        like( $calls, qr/^RAN processor-$p tests=\S+ files=lazysite-processor\.pl, floor=\d+ db=cover_db-processor-$p$/m, "part $p: its own DB" );
        my $dg = digest( $d, "processor-$p" );
        ok( -f "$d/store/processor-$p/$dg.json", "part $p: its own record under its own digest" );
    }
    my %t;
    for ( $calls =~ /^RAN processor-\d tests=(\S+) /mg ) { $t{$_}++ for grep {length} split /,/ }
    is( scalar( keys %t ), 60, 'the parts ran sixty tests between them' );
    is( scalar( grep { $_ > 1 } values %t ), 0, 'none twice' );
    ( $rc, $o ) = parts( $d, '--check' );
    like( $o, qr/^coverage: SKIPPED - every group matched a recorded pass$/m, 'and a second run reuses all of them' );
};

subtest 'a part that fails stops the run by name; the parts before it stay recorded' => sub {
    my $d = rig();
    add_tests( $d, 59 );
    local $ENV{STUB_FAIL} = 'processor-2';
    my ( $rc, $o ) = parts( $d, '--check' );
    is( $rc, 1, 'exit 1' );
    like( $o, qr/^coverage: group processor-2: FAILED \(coverage.sh exit 1\); no pass recorded for [0-9a-f]{12}$/m, 'the part is named' );
    like( $o, qr/STOPPED at processor-2/, 'the summary says where it stopped' );
    ok( -f "$d/store/processor-1/" . digest( $d, 'processor-1' ) . '.json', 'the part before it is recorded' );
    ok( !glob("$d/store/processor-2/*.json"),                               'it is not' );
    unlink "$d/calls";
    {
        local $ENV{STUB_FAIL} = '';
        ( $rc, $o ) = parts( $d, '--check' );
    }
    is( $rc, 0, 'the next run passes' ) or diag($o);
    my @ran = ran($d);
    is( join( ' ', sort grep {/^processor/} @ran ), 'processor-2 processor-3', 'and measures only the parts not recorded' );
    like( $o, qr/^coverage: group processor-1: REUSED/m, 'processor-1 is reused' );
};

subtest 'a changed test re-measures one part' => sub {
    my $d = rig();
    add_tests( $d, 59 );
    my ( $rc, $o ) = parts( $d, '--check' );
    is( $rc, 0, 'first run passes' ) or diag($o);
    spit( "$d/t/unit/processor/700-new.t", "ok 1;\n" );    # 61 tests: still three parts
    unlink "$d/calls";
    ( $rc, $o ) = parts( $d, '--check' );
    is( $rc, 0, 'second run passes' ) or diag($o);
    is( scalar( grep { $_ ne 'auth' && /^processor/ } ran($d) ), 1, 'one processor part measured' );
    is( scalar( () = $o =~ /^coverage: group processor-\d: REUSED/mg ), 2, 'two reused' );
};

subtest 'a group or part that took over an hour says to split it' => sub {
    my $d = rig();
    my ( $rc, $o );
    {
        local $ENV{LAZYSITE_COVER_LONG} = -1;    # every group is "over an hour"
        ( $rc, $o ) = parts( $d, '--check' );
    }
    like( $o, qr/^coverage: group processor: took \d+s, over an hour - split it \(or give it more parts\) in %SPLIT of tools\/coverage-groups\.pl/m, 'said, naming where' );
    $d = rig();
    ( $rc, $o ) = parts( $d, '--check' );
    unlike( $o, qr/over an hour/, 'and not said of a quick run' );
};

done_testing;

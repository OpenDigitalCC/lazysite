#!/usr/bin/perl
# SM1449 R2: a coverage group that runs over an hour is split. The processor group
# (the long one) is run as parts, processor-1..N: its TESTS are dealt among them by a
# hash of the test's path, every part gates the group's whole file set and takes the
# group's floors, and each part has its own digest. A tree too small to give each part
# MINPART tests is not split. A stub tree (t/lib/CoverageGroupsRig.pm), nothing instrumented.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use CoverageGroupsRig qw(rig groups digest spit);

sub add_tests { my ( $d, $n ) = @_; spit( sprintf( "%s/t/unit/processor/%03d-x.t", $d, $_ ), "ok 1;\n" ) for 1 .. $n }
sub names     { my ($d) = @_; return join ' ', map { ( split /\t/ )[0] } split /\n/, groups( $d, '--state', "$d/store" ) }
sub tests     { my ( $d, $g ) = @_; return split /\n/, groups( $d, '--tests', $g ) }

subtest 'a small group is not split' => sub {
    my $d = rig();
    like( names($d), qr/^processor manager auth /, 'one processor group, as before' );
    is( scalar( () = names($d) =~ /processor-/g ), 0, 'no parts' );
};

subtest 'a group with tests enough runs as parts, never under MINPART tests a part' => sub {
    my $d = rig();
    add_tests( $d, 59 );    # 60 tests with the rig's own: 3 parts of 20
    like( names($d), qr/^processor-1 processor-2 processor-3 manager auth /, 'three parts, in place of the group' );
    add_tests( $d, 200 );
    like( names($d), qr/^processor-1 processor-2 processor-3 processor-4 processor-5 processor-6 manager /, 'and no more than six' );
};

subtest 'the parts together are the group: every test once, every file, every floor' => sub {
    my $d = rig();
    add_tests( $d, 99 );    # 100 tests: 5 parts
    my @whole = tests( $d, 'processor' );
    is( scalar @whole, 100, 'the group, named whole, still selects every test' );
    my @all;
    my %seen;
    for my $p ( 1 .. 5 ) {
        my @t = tests( $d, "processor-$p" );
        ok( scalar(@t) >= 1, "part $p has tests" );
        push @all, @t;
        $seen{$_}++ for @t;
        is( groups( $d, '--files', "processor-$p" ), groups( $d, '--files', 'processor' ), "part $p gates the group's own files" );
        is( groups( $d, '--floor', "processor-$p" ), groups( $d, '--floor', 'processor' ), "part $p has the group's floors" );
    }
    is_deeply( [ sort @all ], [ sort @whole ], 'the parts hold exactly the group\'s tests' );
    is( scalar( grep { $_ > 1 } values %seen ), 0, 'and no test is in two parts' );
    is( groups( $d, '--files', 'processor' ), 'lazysite-processor.pl', 'the gated set is the unsplit one' );
};

subtest 'each part has its own digest, and a new test moves one part\'s' => sub {
    my $d = rig();
    add_tests( $d, 99 );
    my %before = map { ( $_ => digest( $d, "processor-$_" ) ) } 1 .. 5;
    is( scalar( keys %{ { map { $_ => 1 } values %before } } ), 5, 'five different digests' );
    my $auth = digest( $d, 'auth' );
    spit( "$d/t/unit/processor/500-new.t", "ok 1;\n" );    # 101 tests: still 5 parts
    my %after = map { ( $_ => digest( $d, "processor-$_" ) ) } 1 .. 5;
    my @moved = grep { $before{$_} ne $after{$_} } 1 .. 5;
    is( scalar @moved, 1, 'a new test moves exactly one part\'s digest' );
    my ($p) = @moved;
    ok( scalar( grep { $_ eq 't/unit/processor/500-new.t' } tests( $d, "processor-$p" ) ), 'the part the test is in' );
    is( digest( $d, 'auth' ), $auth, 'and no other group\'s' );
};

subtest 'a part that does not exist is refused by name' => sub {
    my $d = rig();
    add_tests( $d, 59 );
    my $o = qx{\Q$^X\E \Q$d/tools/coverage-groups.pl\E --tests processor-4 2>&1};
    isnt( $? >> 8, 0, 'non-zero' );
    like( $o, qr/no part 'processor-4' \(it runs as 3 part\(s\)\)/, 'said which, and how many there are' );
    $o = qx{\Q$^X\E \Q$d/tools/coverage-groups.pl\E --tests processor-0 2>&1};
    like( $o, qr/no part 'processor-0'/, 'and part 0' );
    $o = qx{\Q$^X\E \Q$d/tools/coverage-groups.pl\E --tests auth-1 2>&1};
    like( $o, qr/no group 'auth-1'/, 'a group that is not split has no parts' );
};

done_testing;

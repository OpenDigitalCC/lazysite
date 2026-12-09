#!/usr/bin/perl
# SM1555: THE SOAK'S CHECKER, on fabricated answers (nothing is started, no load).
#
# tools/soak.pl drives a real install and hands what came back to tools/lib/SoakCheck.pm. The rules it
# applies are pinned here with answers made up for the purpose: an answer is wrong when its status or its
# body marker is not the URL's, a request with no answer is lost, and a 5xx counts only outside the window
# of a disruption the soak caused. A worker above the pool's memory limit is named, and the log line the
# soak prints is one row for the test history (soak/soak).
#
# Sabotage: make in_window return a window for every request and the "5xx outside" subtest fails; drop the
# marker comparison and the "wrong body" subtest fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
use lib "$FindBin::Bin/../../../tools/lib";
use SoakCheck        qw(check over_memory summary_line log_text);
use TestHistory::Log ();

my $n = 0;

sub ans {
    my (%o) = @_;
    $n++;
    return {
        id => $n, surface => 'page', method => 'GET', url => '/', t0 => 100 + $n, t1 => 100.01 + $n,
        status => 200, body => 'HOMEMARK', want_status => 200, want_marker => 'HOMEMARK', %o,
    };
}

subtest 'right answers are counted and nothing fails' => sub {
    my $c = check( [ ans(), ans( want_status => [ 200, 404 ], status => 404 ), ans( url => '/x', body => 'a HOMEMARK b' ) ], [], grace => 1 );
    is_deeply( [ @{$c}{qw(requests wrong lost fivexx_outside)} ], [ 3, 0, 0, 0 ], 'three requests, none wrong, lost or 5xx' );
    is( scalar @{ $c->{failures} }, 0, 'no failures listed' );
};

subtest 'a wrong body or a wrong status is wrong' => sub {
    my $c = check( [ ans( body => 'some other page' ), ans( status => 404, body => 'Not found' ), ans() ], [], grace => 1 );
    is( $c->{wrong},    2, 'the other body and the other status are wrong' );
    is( $c->{requests}, 3, 'and all three are counted' );
    like( $c->{failures}[0]{why}, qr/lacks its marker 'HOMEMARK'/, 'the body failure says which marker' );
    like( $c->{failures}[1]{why}, qr/status 404, wanted 200/, 'the status failure says what was wanted' );
};

subtest 'a request with no answer is lost' => sub {
    my $c = check( [ ans( status => 0, body => '' ), ans() ], [], grace => 1 );
    is( $c->{lost},               1,      'one lost' );
    is( $c->{wrong},              0,      'and it is not also wrong' );
    is( $c->{failures}[0]{class}, 'lost', 'listed as lost' );
};

subtest 'a 5xx inside a window is the disruption\'s, one outside is not' => sub {
    my $in = ans( status => 502, body => '', t0 => 200, t1 => 200.2 );
    my $edge = ans( status => 502, body => '', t0 => 203.5, t1 => 203.6 ); # within the grace after the end
    my $outside = ans( status => 500, body => '', t0 => 300, t1 => 300.1 );
    my $before  = ans( status => 502, body => '', t0 => 195, t1 => 195.1 );
    my $c = check( [ $in, $edge, $outside, $before ], [ { kind => 'restart', start => 199, end => 202.9 } ], grace => 1 );
    is( $c->{fivexx_outside}, 2, 'the one long after and the one long before are outside' );
    is( $c->{wrong},          0, 'a 5xx is never also counted wrong' );
    is_deeply( [ map { $_->{result}{t0} } @{ $c->{failures} } ], [ 195, 300 ], 'and they are the failures, in time order' );
    my $c2 = check( [$outside], [ { kind => 'term', start => 299.5, end => 300.5 } ], grace => 1 );
    is( $c2->{fivexx_outside}, 0, 'a request that overlaps a window is inside it' );
};

subtest 'a worker above the memory limit is named' => sub {
    is_deeply( [ over_memory( { 10 => 100, 11 => 900, 12 => 901 }, 900 ) ], [12], 'only above the limit' );
    is_deeply( [ over_memory( { 10 => 9e12 }, undef ) ], [], 'no limit, none' );
};

subtest 'the summary line and the log line' => sub {
    is( summary_line( { requests => 10, wrong => 0, lost => 0, leaked => 0, fivexx_outside => 0 }, 1200 ),
        'soak: PASS requests=10 wrong=0 lost=0 leaked=0 5xx_outside=0 seconds=1200', 'a pass' );
    is( summary_line( { requests => 10, wrong => 1, lost => 2, leaked => 3, fivexx_outside => 4 }, 7 ),
        'soak: FAIL requests=10 wrong=1 lost=2 leaked=3 5xx_outside=4 seconds=7', 'a fail' );
    like( summary_line( { requests => 1, wrong => 0, lost => 0, leaked => 1, fivexx_outside => 0 }, 1 ), qr/^soak: FAIL/, 'a leak alone fails' );

    my @pass = TestHistory::Log::parse( log_text( 1, 1200.4 ) );
    is( scalar @pass, 1, 'a pass is one row' );
    is_deeply( [ @{ $pass[0] }{qw(file result secs)} ], [ 'soak/soak', 'pass', '1200.400' ], 'named soak/soak, with its seconds' );
    my @fail = TestHistory::Log::parse( log_text( 0, 30 ) );
    is_deeply( [ @{ $fail[0] }{qw(file result)} ], [ 'soak/soak', 'fail' ], 'a failed soak is a fail row' );
    my @mixed = TestHistory::Log::parse( "t/unit/x/01-a.t .. ok\n" . log_text( 1, 5 ) );
    is_deeply( [ map { $_->{file} } @mixed ], [ 't/unit/x/01-a.t', 'soak/soak' ], 'beside the suite\'s own rows in one log' );
};

done_testing;

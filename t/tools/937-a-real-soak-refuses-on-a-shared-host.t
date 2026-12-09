#!/usr/bin/perl
# SM1555: A REAL SOAK REFUSES ON A SHARED HOST, AND ONLY THE WRAPPER STARTS ONE.
#
# A soak is a load run: 20 minutes, 8 clients. ai-dev is a shared dev server that overheats under load, so
# tools/soak.sh asks tools/heavy-lock.sh's heavy_shared and, on a shared host (LAZYSITE_HOST_SHARED=1, or the
# hostname in LAZYSITE_SHARED_HOSTS), exits 2 naming why, having started nothing. tools/soak.pl run bare,
# without the wrapper, refuses too. Nothing here starts a pool or a request: every case is a refusal.
#
# Sabotage: make the refusal in tools/soak.sh exit 0 and the "refuses" subtest fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

delete @ENV{ grep { /^(?:LAZYSITE_(?:HOST_SHARED|SHARED_HOSTS|SUITE_)|SOAK_)/ } keys %ENV };
my $root = repo_root();
my $host = `hostname -s`;
chomp $host;

sub soak {
    my ( $env, @args ) = @_;
    local @ENV{ keys %{$env} } = values %{$env};
    my $r = run_child( [ 'bash', "$root/tools/soak.sh", @args ], stderr => 'merge', timeout => 60 );
    return ( $r->{status} >> 8, $r->{out} );
}

subtest 'a real soak refuses on a shared host' => sub {
    for my $env ( { LAZYSITE_HOST_SHARED => 1 }, { LAZYSITE_SHARED_HOSTS => "$host other-host" } ) {
        my ( $rc, $out ) = soak( $env, '--seconds', 5 );
        is( $rc, 2, 'exit 2 (' . join( '', %{$env} ) . ')' ) or diag($out);
        like( $out, qr/refusing to run a real soak.*this host is shared/s, '...saying the host is shared' );
        like( $out, qr/build machine/, '...and where it runs' );
        unlike( $out, qr/window |soak: (?:PASS|FAIL)|soak\/soak/, '...and nothing ran' );
    }
};

subtest 'the dry run is the one mode a shared host may run, and an unshared host is not refused as shared' => sub {
    my ( $rc, $out ) = soak( { LAZYSITE_HOST_SHARED => 0 }, '--seconds', 'x' );
    is( $rc, 2, 'a bad --seconds is refused (without starting a soak)' );
    like( $out, qr/--seconds must be a positive number/, '...for that reason, not for the host' );
    unlike( $out, qr/this host is shared/, '...and the host was not called shared' );
};

subtest 'the worker run bare is refused' => sub {
    my $r = run_child( [ $^X, "$root/tools/soak.pl", '--dry-run' ], stderr => 'merge', timeout => 30 );
    is( $r->{status} >> 8, 2, 'exit 2' );
    like( $r->{out}, qr/run this through tools\/soak\.sh/, '...saying to use the wrapper' );
};

done_testing;

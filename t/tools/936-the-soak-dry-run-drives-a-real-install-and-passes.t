#!/usr/bin/perl
# SM1555: THE SOAK'S DRY RUN, the only mode a shared host may run.
#
# tools/soak.sh --dry-run builds the real install (the pool, the front door, nginx, a site with a page, a
# static file, the manager API, a form and WebDAV), sends it requests ONE AT A TIME for a few seconds while it
# TERMs a worker, restarts the pool and lets a request time out, and ends on one summary line. This runs it
# for 5 seconds: concurrency 1, well under the 10 the dry run is limited to. It proves the driver, not the
# install under load.
#
# Sabotage: make the answers wrong (change a marker in tools/soak.pl) and the run is FAIL, exit 1, so this
# fails; make the pool leave a worker behind and leaked= is not 0.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child cannot_run);

delete @ENV{ grep { /^(?:LAZYSITE_(?:HOST_SHARED|SHARED_HOSTS|SUITE_)|SOAK_)/ } keys %ENV };
my $root = repo_root();

ok( -x "$root/tools/soak.sh", 'tools/soak.sh is executable' );

my $r = run_child( [ 'bash', "$root/tools/soak.sh", '--dry-run', '--seconds', 5 ], stderr => 'merge', timeout => 150 );
my $rc = $r->{status} >> 8;
cannot_run("the dry run did not start (exit $rc):\n$r->{out}") if $rc == 2;

my ($line) = $r->{out} =~ /^(soak: (?:PASS|FAIL) .*)$/m;
ok( defined $line, 'the run ends on a summary line' ) or diag( $r->{out} );
cannot_run("no summary line:\n$r->{out}") unless defined $line;

like( $line, qr/^soak: PASS requests=\d+ wrong=0 lost=0 leaked=0 5xx_outside=0 seconds=\d+$/, 'PASS, nothing wrong, lost, leaked or 5xx outside a window' )
    or diag( $r->{out} );
is( $rc, 0, 'exit 0' );
my ($requests) = $line =~ /requests=(\d+)/;
cmp_ok( $requests, '>', 0, 'it sent requests' );
my ($secs) = $line =~ /seconds=(\d+)/;
cmp_ok( $secs, '<=', 10, 'and ran no more than 10 seconds' );
like( $r->{out}, qr/^soak\/soak \.\. ok\s+\d+ ms$/m, 'and prints the line the test history records' );
my @windows = $r->{out} =~ /window (term|restart|timeout) /g;
cmp_ok( scalar @windows, '>=', 1, 'at least one disruption opened a window: ' . join( ',', @windows ) );

done_testing;

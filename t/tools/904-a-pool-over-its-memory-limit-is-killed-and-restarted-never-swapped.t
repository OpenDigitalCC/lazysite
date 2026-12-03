#!/usr/bin/perl
#
# n972 / SM1512 R2, ruling 365: A LIMIT NEVER PUSHES A SITE INTO SWAP OR DISK I/O.
#
# Whenever the drop-in carries MemoryMax= it also carries MemorySwapMax=0 and a MemoryHigh= at 90% of
# the limit (MEMORY_HIGH_PERCENT in tools/pool-limits.defaults), in bytes, rounded down, so the kernel
# reclaims the pool's cache before the hard limit and a pool over it is killed, never thrashed. Both
# deploys write the same numbers (the parity harness); and the unit's Restart= brings a killed pool
# back. Nothing here loads the host: the numbers are arithmetic and the units are read as text.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp);
use TestHelper qw(repo_root);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx    = DeployParity->new;
my $cpath = $fx->path('etc/lazysite/pools/example.test.conf');
my $file  = 'etc/systemd/system/lazysite@example.test.service.d/50-limits.conf';
my %o     = ( fn => 'pool_limits', args => [$cpath], outvars => [qw(POOL_WHY POOL_UNIT_CHANGED)] );

# size => MemoryHigh= (90% in bytes, rounded down)
my %high = (
    '768M' => 724775731,        # 805306368 * 9 / 10 = 724775731.2
    '1G'   => 966367641,        # 1073741824 * .9 = 966367641.6
    '2G'   => 1932735283,
    '512K' => 471859,           # 524288 * .9 = 471859.2
    '1T'   => 989560464998,     # 1099511627776 * .9 = 989560464998.4
    '1024' => 921,              # bytes: 1024 * .9 = 921.6
    '10'   => 9,
);

subtest 'MemoryHigh= is 90% of MemoryMax=, MemorySwapMax=0 follows, in both deploys alike' => sub {
    for my $m ( sort keys %high ) {
        my $r = $fx->parity( "MEMORY_MAX=$m", %o, fixture => { pool_conf => "CPU_QUOTA=100%\nMEMORY_MAX=$m\nRELAY_NICE=10\n" } );
        is( $r->{perl}{rc}, 0, "$m: prepared" );
        like( $r->{perl}{files}{$file}, qr/\nMemoryMax=\Q$m\E\nMemoryHigh=$high{$m}\nMemorySwapMax=0\n\z/, "$m: MemoryHigh=$high{$m}, no swap" )
            or diag $r->{perl}{files}{$file};
    }
};

subtest 'the high mark is below the hard limit and swap is never allowed' => sub {
    my $r = $fx->parity( 'default', %o, fixture => { pool_conf => "DOCROOT=/d\n", limits_defaults => 1 } );
    my $f = $r->{perl}{files}{$file};
    my ( $max, $hi ) = ( 768 * 1024 * 1024, $f =~ /MemoryHigh=(\d+)/ ? $1 : 0 );
    cmp_ok( $hi, '<',  $max, 'MemoryHigh= is under MemoryMax=' );
    cmp_ok( $hi, '>=', $max * 0.89, 'by about a tenth' );
    like( $f, qr/^MemorySwapMax=0$/m, 'MemorySwapMax=0' );
    unlike( $f, qr/MemorySwapMax=[1-9]|MemorySwapMax=infinity/, 'and no other swap setting' );
};

subtest 'no MemoryMax=, no memory lines: swap is not a thing to set on its own' => sub {
    my $r = $fx->parity( 'memory off', %o, fixture => { pool_conf => "CPU_QUOTA=100%\nMEMORY_MAX=off\n" } );
    unlike( $r->{perl}{files}{$file}, qr/Memory/, 'none of MemoryMax=, MemoryHigh=, MemorySwapMax=' );
};

subtest 'the units restart a killed pool' => sub {
    for my $unit ( 'installers/systemd/lazysite@.service', 'debian/lazysite@.service' ) {
        my $t = slurp( repo_root() . "/$unit" );
        like( $t, qr/^Restart=always$/m, "$unit: Restart=always, so a pool killed at its limit comes back" );
        like( $t, qr/^RestartSec=\d+$/m, "$unit: after a short wait" );
        unlike( $t, qr/^(?:MemoryMax|MemoryHigh|MemorySwapMax|CPUQuota)=/m, "$unit: the limits are the drop-in's, not the unit's" );
    }
};

done_testing;

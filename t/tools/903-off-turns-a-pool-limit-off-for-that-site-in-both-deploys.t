#!/usr/bin/perl
#
# n972 / SM1512 R2, ruling 365: `off` TURNS A POOL LIMIT OFF FOR THAT SITE, AND IS SAID, NOT IMPLIED.
#
# An unset CPU_QUOTA=, MEMORY_MAX= or RELAY_NICE= in a pool conf is the default in
# tools/pool-limits.defaults (100%, 768M, 10). The value `off` is no limit for that key. Both deploys
# (installers/hestia/lazysite-hestia-deploy.sh and tools/lazysite-hestia-domain.pl) run against one
# fixture and are held to each other by the parity harness: the same drop-in, lines and globals, for the
# defaults, for explicit values and for `off`. And the defaults file is the one place the values live.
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
my $dir   = 'etc/systemd/system/lazysite@example.test.service.d';
my $file  = "$dir/50-limits.conf";
my %o     = ( fn => 'pool_limits', args => [$cpath], outvars => [qw(POOL_WHY POOL_UNIT_CHANGED)] );
my $with  = sub { my ($text) = @_; return ( fixture => { pool_conf => $text, limits_defaults => 1 } ) };
my $head  = "# lazysite pool limits for example.test: written by the Hestia deploy from CPU_QUOTA= and MEMORY_MAX= in $cpath.\n"
          . "# Change them there and deploy again; this file is rewritten.\n[Service]\n";

subtest 'the defaults are in one file, with the values the ruling gives' => sub {
    my $t = slurp( repo_root() . '/tools/pool-limits.defaults' );
    like( $t, qr/^CPU_QUOTA=100%$/m,        'CPU_QUOTA=100%' );
    like( $t, qr/^MEMORY_MAX=768M$/m,       'MEMORY_MAX=768M' );
    like( $t, qr/^RELAY_NICE=10$/m,         'RELAY_NICE=10' );
    like( $t, qr/^MEMORY_HIGH_PERCENT=90$/m, 'MemoryHigh at 90% of the limit' );
};

subtest 'CPU_QUOTA=off: no CPUQuota=, and the deploy says off' => sub {
    my $r = $fx->parity( 'cpu off', %o, $with->("CPU_QUOTA=off\nMEMORY_MAX=768M\nRELAY_NICE=10\n") );
    is( $r->{perl}{rc}, 0, 'prepared' );
    is( $r->{perl}{files}{$file}, "file 0644\n${head}MemoryMax=768M\nMemoryHigh=724775731\nMemorySwapMax=0\n", 'the memory limit alone' );
    unlike( $r->{perl}{files}{$file}, qr/CPUQuota/, 'no CPUQuota=' );
    $r = $fx->parity( 'cpu off, others default', %o, $with->("CPU_QUOTA=off\n") );
    is( $r->{perl}{out}, "    pool: limits not set in $cpath take the defaults: CPU_QUOTA=off, MEMORY_MAX=768M (default), RELAY_NICE=10 (default); set a value there to change one, or off to turn it off\n"
        . "    pool: limits set (MemoryMax=768M, MemoryHigh=724775731, MemorySwapMax=0) in " . $fx->path($file) . "; they take effect at the pool's next restart\n", 'off is named in the one line' );
};

subtest 'MEMORY_MAX=off: no memory lines at all, swap included' => sub {
    my $r = $fx->parity( 'memory off', %o, $with->("CPU_QUOTA=100%\nMEMORY_MAX=off\nRELAY_NICE=10\n") );
    is( $r->{perl}{files}{$file}, "file 0644\n${head}CPUQuota=100%\n", 'the CPU limit alone' );
    unlike( $r->{perl}{files}{$file}, qr/Memory/, 'no MemoryMax=, MemoryHigh= or MemorySwapMax=' );
};

subtest 'RELAY_NICE=off is the launcher\'s: accepted, and it changes no drop-in' => sub {
    my $r = $fx->parity( 'nice off', %o, $with->("CPU_QUOTA=100%\nMEMORY_MAX=768M\nRELAY_NICE=off\n") );
    is( $r->{perl}{rc}, 0, 'accepted' );
    unlike( $r->{perl}{out}, qr/take the defaults/, 'nothing is defaulted' );
    like( $r->{perl}{files}{$file}, qr/\nCPUQuota=100%\nMemoryMax=768M\n/, 'the unit limits as set' );
};

subtest 'all three off: no drop-in, no note about defaults, nothing for systemd to be told' => sub {
    my $r = $fx->parity( 'all off', %o, $with->("CPU_QUOTA=off\nMEMORY_MAX=off\nRELAY_NICE=off\n") );
    is( $r->{perl}{rc}, 0, 'prepared' );
    ok( !exists $r->{perl}{files}{$file} && !exists $r->{perl}{files}{"$dir/"}, 'nothing written' );
    is( $r->{perl}{out}, '', 'silent' );
    ok( !$r->{perl}{vars}{POOL_UNIT_CHANGED}, 'systemd not told' );
};

subtest 'a site that had the limits and now says off loses them at its next deploy' => sub {
    my $setup = sub { my ($fx2) = @_; spit( $fx2->path($file), "${head}CPUQuota=100%\nMemoryMax=768M\nMemoryHigh=724775731\nMemorySwapMax=0\n" ) };
    my $r = $fx->parity( 'both off after both on', %o, $with->("CPU_QUOTA=off\nMEMORY_MAX=off\nRELAY_NICE=10\n"), setup => $setup );
    ok( !exists $r->{perl}{files}{$file}, 'the drop-in is gone' );
    is( $r->{perl}{vars}{POOL_UNIT_CHANGED}, '1', 'and systemd is told' );
};

subtest 'a conf from before the ruling gains the defaults at its next deploy' => sub {
    my $r = $fx->parity( 'a conf with none of the keys', %o, $with->("DOCROOT=/d\nUSER=siteuser\nFRONT_DOOR=1\nWORKERS=3\n") );
    like( $r->{perl}{files}{$file}, qr/\nCPUQuota=100%\nMemoryMax=768M\nMemoryHigh=724775731\nMemorySwapMax=0\n\z/, 'the drop-in has the defaults' );
    like( $r->{perl}{out}, qr/CPU_QUOTA=100% \(default\), MEMORY_MAX=768M \(default\), RELAY_NICE=10 \(default\)/, 'and the deploy names the three' );
    is( slurp( $fx->path('etc/lazysite/pools/example.test.conf') ), "DOCROOT=/d\nUSER=siteuser\nFRONT_DOOR=1\nWORKERS=3\n", 'while the conf itself is not rewritten' )
        if -f $fx->path('etc/lazysite/pools/example.test.conf');
};

done_testing;

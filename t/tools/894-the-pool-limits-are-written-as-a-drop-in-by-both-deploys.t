#!/usr/bin/perl
#
# n969 / SM1512 R2, and n972 (ruling 365): THE POOL'S CPU AND MEMORY LIMITS ARE A DROP-IN FOR THE
# SITE'S INSTANCE, WRITTEN BY BOTH DEPLOYS ALIKE.
#
# CPU_QUOTA= and MEMORY_MAX= in the pool conf become CPUQuota=, MemoryMax=, MemoryHigh= and
# MemorySwapMax=0 in /etc/systemd/system/lazysite@DOMAIN.service.d/50-limits.conf
# (LAZYSITE_DROPIN_DIR moves it), and daemon-reload follows. A key the conf leaves unset takes the
# default in tools/pool-limits.defaults and the deploy says so (t/tools/903 holds `off`, 904 holds the
# memory lines). A value that is no percentage, size or 0-19 is refused by name, and nothing is
# written. The script (installers/hestia/lazysite-hestia-deploy.sh) and the deb's tool
# (tools/lazysite-hestia-domain.pl) run here against one fixture (t/lib/DeployParity.pm), and the
# parity harness shows the drop-in on both sides: the same file, calls, lines and globals. No systemd,
# no root and no load: `systemctl` is the fixture's stub that logs.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx    = DeployParity->new;
my $conf  = 'etc/lazysite/pools/example.test.conf';
my $cpath = $fx->path($conf);
my $dir   = 'etc/systemd/system/lazysite@example.test.service.d';
my $file  = "$dir/50-limits.conf";
my %o     = ( fn => 'pool_limits', args => [$cpath], outvars => [qw(POOL_WHY POOL_UNIT_CHANGED)] );
my $with  = sub { my ($text) = @_; return ( fixture => { pool_conf => $text, limits_defaults => 1 } ) };
my $head  = "# lazysite pool limits for example.test: written by the Hestia deploy from CPU_QUOTA= and MEMORY_MAX= in $cpath.\n"
          . "# Change them there and deploy again; this file is rewritten.\n[Service]\n";
my $fabs  = $fx->path($file);

# 768M is 805306368 bytes; 90% of it, rounded down.
my $mem768 = "MemoryMax=768M\nMemoryHigh=724775731\nMemorySwapMax=0\n";

subtest 'both set: the drop-in carries both, no swap, exactly, and says when they take effect' => sub {
    my $r = $fx->parity( 'CPU_QUOTA and MEMORY_MAX', %o, $with->("DOCROOT=/d\nCPU_QUOTA=150%\nMEMORY_MAX=768M\nRELAY_NICE=10\nWORKERS=3\n") );
    is( $r->{perl}{rc}, 0, 'prepared' );
    is( $r->{perl}{files}{$file}, "file 0644\n${head}CPUQuota=150%\n$mem768", 'the drop-in, byte for byte' ) or diag $r->{perl}{files}{$file};
    ok( exists $r->{perl}{files}{"$dir/"}, 'in the instance\'s own directory' );
    is( $r->{perl}{vars}{POOL_UNIT_CHANGED}, '1', 'systemd is to be told (daemon-reload follows in pool_on)' );
    is( $r->{perl}{out}, "    pool: limits set (CPUQuota=150%, MemoryMax=768M, MemoryHigh=724775731, MemorySwapMax=0) in $fabs; they take effect at the pool's next restart\n", 'and the deploy says when they take effect' );
    like( $r->{perl}{files}{findings}, qr/\nexample\.test\tNOTE: pool limits set \(CPUQuota=150%, MemoryMax=768M, MemoryHigh=724775731, MemorySwapMax=0\)/, 'the quiet report gets the NOTE' );
    is( $r->{perl}{calls}, '', 'no systemctl call here: pool_on reloads, and restarts the pool it restarts today' );
    is( join( ',', grep {m{^etc/systemd/system/lazysite\@example}} sort keys %{ $r->{perl}{files} } ), "$dir/,$file", 'and nothing else of the unit is written' );
};

subtest 'one of the two set, the other the default' => sub {
    my $r = $fx->parity( 'CPU_QUOTA only', %o, $with->("CPU_QUOTA=50%\nRELAY_NICE=10\n") );
    is( $r->{perl}{files}{$file}, "file 0644\n${head}CPUQuota=50%\n$mem768", 'CPUQuota= as set, the memory limit the default' );
    like( $r->{perl}{out}, qr/limits not set in \S+ take the defaults: CPU_QUOTA=50%, MEMORY_MAX=768M \(default\), RELAY_NICE=10;/, 'the default is named' );
    $r = $fx->parity( 'MEMORY_MAX only', %o, $with->("MEMORY_MAX=2G\nRELAY_NICE=10\n") );
    is( $r->{perl}{files}{$file}, "file 0644\n${head}CPUQuota=100%\nMemoryMax=2G\nMemoryHigh=1932735283\nMemorySwapMax=0\n", 'MemoryMax= as set, the CPU limit the default' );
    for my $m (qw(1024 512K 64M 2G 1T)) {
        $r = $fx->parity( "MEMORY_MAX=$m is a size", %o, $with->("MEMORY_MAX=$m\n") );
        is( $r->{perl}{rc}, 0, "$m accepted" );
    }
};

subtest 'unset: the defaults, and the deploy says so in one line naming the three values' => sub {
    my $r = $fx->parity( 'neither key', %o, $with->("DOCROOT=/d\nWORKERS=3\n") );
    is( $r->{perl}{rc}, 0, 'prepared' );
    is( $r->{perl}{files}{$file}, "file 0644\n${head}CPUQuota=100%\n$mem768", 'the drop-in carries the defaults' );
    is( $r->{perl}{vars}{POOL_UNIT_CHANGED}, '1', 'systemd is told' );
    is( $r->{perl}{out},
        "    pool: limits not set in $cpath take the defaults: CPU_QUOTA=100% (default), MEMORY_MAX=768M (default), RELAY_NICE=10 (default); set a value there to change one, or off to turn it off\n"
        . "    pool: limits set (CPUQuota=100%, MemoryMax=768M, MemoryHigh=724775731, MemorySwapMax=0) in $fabs; they take effect at the pool's next restart\n",
        'the one line naming the three values, then the drop-in line' );
    $r = $fx->parity( 'empty values are unset', %o, $with->("CPU_QUOTA=\nMEMORY_MAX=  \n") );
    like( $r->{perl}{files}{$file}, qr/\nCPUQuota=100%\nMemoryMax=768M\n/, 'an empty value is the default' );
    $r = $fx->parity( 'RELAY_NICE alone', %o, $with->("RELAY_NICE=5\n") );
    like( $r->{perl}{files}{$file}, qr/\nCPUQuota=100%\nMemoryMax=768M\n/, 'the other two are the defaults' );
    like( $r->{perl}{out}, qr/CPU_QUOTA=100% \(default\), MEMORY_MAX=768M \(default\), RELAY_NICE=5;/, 'and RELAY_NICE=5 is shown as set' );
    $r = $fx->parity( 'nothing defaulted', %o, $with->("CPU_QUOTA=150%\nMEMORY_MAX=768M\nRELAY_NICE=10\n") );
    unlike( $r->{perl}{out}, qr/take the defaults/, 'no defaults line when the conf sets all three' );
};

subtest 'a second run changes nothing; a changed value rewrites it' => sub {
    my $text  = "CPU_QUOTA=150%\nMEMORY_MAX=768M\nRELAY_NICE=10\n";
    my $setup = sub { my ($fx2) = @_; spit( $fx2->path($file), "${head}CPUQuota=150%\n$mem768" ); chmod 0644, $fx2->path($file) };
    my $r     = $fx->parity( 'the drop-in already says it', %o, $with->($text), setup => $setup );
    is( $r->{perl}{out}, '', 'silent' );
    ok( !$r->{perl}{vars}{POOL_UNIT_CHANGED}, 'and no reload' );
    $r = $fx->parity( 'the conf changes the value', %o, $with->("CPU_QUOTA=200%\nMEMORY_MAX=768M\nRELAY_NICE=10\n"), setup => $setup );
    like( $r->{perl}{files}{$file}, qr/\nCPUQuota=200%\n\QMemoryMax=768M\E\n/, 'rewritten' );
    is( $r->{perl}{vars}{POOL_UNIT_CHANGED}, '1', 'and systemd is told' );
};

subtest 'a drop-in an earlier release wrote (no MemorySwapMax) is rewritten' => sub {
    my $old = sub { my ($fx2) = @_; spit( $fx2->path($file), "${head}CPUQuota=150%\nMemoryMax=768M\n" ); chmod 0644, $fx2->path($file) };
    my $r = $fx->parity( 'the old shape', %o, $with->("CPU_QUOTA=150%\nMEMORY_MAX=768M\nRELAY_NICE=10\n"), setup => $old );
    like( $r->{perl}{files}{$file}, qr/MemorySwapMax=0\n\z/, 'now with no swap' );
    is( $r->{perl}{vars}{POOL_UNIT_CHANGED}, '1', 'and systemd is told' );
};

subtest 'both off: the drop-in is removed, the directory with it when empty, and an operator\'s own file stays' => sub {
    my $off   = "CPU_QUOTA=off\nMEMORY_MAX=off\nRELAY_NICE=10\n";
    my $setup = sub { my ($fx2) = @_; spit( $fx2->path($file), "${head}CPUQuota=150%\n" ) };
    my $r     = $fx->parity( 'both off', %o, $with->($off), setup => $setup );
    ok( !exists $r->{perl}{files}{$file}, 'the file is removed' );
    ok( !exists $r->{perl}{files}{"$dir/"}, 'and the empty directory' );
    is( $r->{perl}{vars}{POOL_UNIT_CHANGED}, '1', 'systemd is told' );
    is( $r->{perl}{out}, "    pool: limits removed ($fabs); the pool runs without them from its next restart\n", 'and the deploy says so' );

    my $keep = sub { my ($fx2) = @_; spit( $fx2->path($file), "${head}CPUQuota=150%\n" ); spit( $fx2->path("$dir/10-mine.conf"), "[Service]\nNice=5\n" ) };
    $r = $fx->parity( 'an operator\'s drop-in beside it', %o, $with->($off), setup => $keep );
    ok( !exists $r->{perl}{files}{$file}, 'ours is removed' );
    is( $r->{perl}{files}{"$dir/10-mine.conf"}, "file 0644\n[Service]\nNice=5\n", 'theirs is untouched' );
    ok( exists $r->{perl}{files}{"$dir/"}, 'and so is the directory' );

    # Only the instance's own: another site's drop-in is never touched.
    my $other = sub { my ($fx2) = @_; spit( $fx2->path('etc/systemd/system/lazysite@other.test.service.d/50-limits.conf'), "[Service]\nCPUQuota=10%\n" ) };
    $r = $fx->parity( 'another instance\'s drop-in', %o, $with->($off), setup => $other );
    is( $r->{perl}{files}{'etc/systemd/system/lazysite@other.test.service.d/50-limits.conf'}, "file 0644\n[Service]\nCPUQuota=10%\n", 'left alone' );
};

subtest 'the last line wins, and one pair of quotes and the space round a value are not part of it' => sub {
    my $r = $fx->parity( 'two lines', %o, $with->("CPU_QUOTA=50%\nCPU_QUOTA=75%\n") );
    like( $r->{perl}{files}{$file}, qr/\nCPUQuota=75%\n/, 'the last' );
    $r = $fx->parity( 'quoted and spaced', %o, $with->(qq{CPU_QUOTA="100%"\nMEMORY_MAX='1G'  \n}) );
    like( $r->{perl}{files}{$file}, qr/\nCPUQuota=100%\nMemoryMax=1G\n/, 'taken as the value' );
    $r = $fx->parity( 'a key that only ends in CPU_QUOTA', %o, $with->("X_CPU_QUOTA=50%\n") );
    like( $r->{perl}{files}{$file}, qr/\nCPUQuota=100%\n/, 'is not it: the default stands' );
};

subtest 'a bad value is refused by name, and nothing is written' => sub {
    my %bad = (
        'CPU_QUOTA=150'    => [ 'CPU_QUOTA=150',    qr/is not a percentage such as 150%/ ],
        'CPU_QUOTA=0%'     => [ 'CPU_QUOTA=0%',     qr/is not a percentage/ ],
        'CPU_QUOTA=1.5%'   => [ 'CPU_QUOTA=1.5%',   qr/is not a percentage/ ],
        'CPU_QUOTA=lots'   => [ 'CPU_QUOTA=lots',   qr/is not a percentage/ ],
        'CPU_QUOTA=-5%'    => [ 'CPU_QUOTA=-5%',    qr/is not a percentage/ ],
        'CPU_QUOTA=150 %'  => [ 'CPU_QUOTA=150 %',  qr/is not a percentage/ ],
        'CPU_QUOTA=OFF'    => [ 'CPU_QUOTA=OFF',    qr/is not a percentage.*or off/ ],
        'MEMORY_MAX=0'     => [ 'MEMORY_MAX=0',     qr/is not a size such as 768M/ ],
        'MEMORY_MAX=768MB' => [ 'MEMORY_MAX=768MB', qr/is not a size/ ],
        'MEMORY_MAX=big'   => [ 'MEMORY_MAX=big',   qr/is not a size/ ],
        'MEMORY_MAX=50%'   => [ 'MEMORY_MAX=50%',   qr/is not a size/ ],
        'MEMORY_MAX=-1'    => [ 'MEMORY_MAX=-1',    qr/is not a size/ ],
        'RELAY_NICE=20'    => [ 'RELAY_NICE=20',    qr/is not a whole number from 0 to 19/ ],
        'RELAY_NICE=-1'    => [ 'RELAY_NICE=-1',    qr/is not a whole number from 0 to 19/ ],
        'RELAY_NICE=5.5'   => [ 'RELAY_NICE=5.5',   qr/is not a whole number from 0 to 19/ ],
        'RELAY_NICE=high'  => [ 'RELAY_NICE=high',  qr/is not a whole number from 0 to 19/ ],
    );
    for my $label ( sort keys %bad ) {
        my ( $line, $why ) = @{ $bad{$label} };
        my $r = $fx->parity( "$label", %o, $with->("CPU_QUOTA=100%\n$line\n") );
        is( $r->{perl}{rc}, 1, "$label: refused" );
        like( $r->{perl}{vars}{POOL_WHY}, qr/\A\Q$line\E in \Q$cpath\E /, "$label: POOL_WHY names the setting, the value and the file" );
        like( $r->{perl}{vars}{POOL_WHY}, $why, "$label: and says what is wanted" );
        ok( !exists $r->{perl}{files}{$file}, "$label: no drop-in written" );
    }
    for my $ok ( 0, 5, 19 ) {
        my $r = $fx->parity( "RELAY_NICE=$ok", %o, $with->("RELAY_NICE=$ok\n") );
        is( $r->{perl}{rc}, 0, "RELAY_NICE=$ok is accepted" );
    }
};

subtest 'pool_prepare carries it: a bad value stops the prepare, a good one lands before the pool is started' => sub {
    my %p = ( fn => 'pool_prepare', outvars => [qw(POOL_WHY POOL_UNIT_CHANGED)] );
    my $r = $fx->parity( 'a conf with limits', %p, fixture => { pool_conf => "USER=siteuser\nFRONT_DOOR=1\nCPU_QUOTA=150%\n", hestia_tpl => 'all' } );
    is( $r->{perl}{rc}, 0, 'prepared' );
    like( $r->{perl}{files}{$file}, qr/\nCPUQuota=150%\nMemoryMax=768M\n/, 'the drop-in is there' );
    is( $r->{perl}{vars}{POOL_UNIT_CHANGED}, '1', 'and the unit is said to have changed' );
    $r = $fx->parity( 'a conf with a bad limit', %p, fixture => { pool_conf => "USER=siteuser\nFRONT_DOOR=1\nMEMORY_MAX=big\n", hestia_tpl => 'all' } );
    is( $r->{perl}{rc}, 1, 'not prepared' );
    like( $r->{perl}{vars}{POOL_WHY}, qr/^MEMORY_MAX=big in /, 'POOL_WHY names it' );
    ok( !exists $r->{perl}{files}{$file}, 'no drop-in' );
};

subtest 'pool_on reloads systemd and restarts the pool it restarts today, after the drop-in is written' => sub {
    my $unit = 'lazysite@example.test.service';
    my $r    = $fx->parity( 'a running pool, limits set', fn => 'pool_on', fixture => { pool_conf => "USER=siteuser\nFRONT_DOOR=1\nMEMORY_MAX=768M\n", hestia_tpl => 'all', tpl => 'lazysite-fcgi' },
        standin => 'ok', setup => sub { $_[0]->set_active($unit) }, repeats_collapsed => 1 );
    like( $r->{perl}{calls}, qr/systemctl daemon-reload\nsystemctl is-active --quiet \Q$unit\E\nsystemctl enable \Q$unit\E\nsystemctl restart \Q$unit\E\n/, 'daemon-reload, then the restart the deploy always did' );
    like( $r->{perl}{files}{$file}, qr/\nMemoryMax=768M\nMemoryHigh=724775731\nMemorySwapMax=0\n\z/, 'the drop-in is in place' );
    unlike( $r->{perl}{calls}, qr/systemctl (?:stop|start)\b/, 'and the pool is not otherwise stopped or started' );
};

subtest '--pool off removes the drop-in with the conf and tells systemd' => sub {
    my $unit  = 'lazysite@example.test.service';
    my $setup = sub { my ($fx2) = @_; spit( $fx2->path($file), "${head}CPUQuota=150%\n" ); $fx2->set_active($unit) };
    my $r     = $fx->parity( 'pool_off with a drop-in', fn => 'pool_off', fixture => { pool_conf => "CPU_QUOTA=150%\n", tpl => 'lazysite-app' }, setup => $setup );
    ok( !exists $r->{perl}{files}{$file} && !exists $r->{perl}{files}{"$dir/"}, 'the drop-in and its directory are gone' );
    like( $r->{perl}{calls}, qr/systemctl daemon-reload\n\z/, 'and systemd was told, last' );
    $r = $fx->parity( 'pool_off without one', fn => 'pool_off', fixture => { pool_conf => "WORKERS=3\n", tpl => 'lazysite-app' }, setup => sub { $_[0]->set_active($unit) } );
    unlike( $r->{perl}{calls}, qr/daemon-reload/, 'no reload when there was nothing to remove' );
};

done_testing;

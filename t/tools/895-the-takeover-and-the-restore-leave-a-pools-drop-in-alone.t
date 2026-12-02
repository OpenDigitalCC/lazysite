#!/usr/bin/perl
#
# n969 / SM1512 R2: A POOL'S LIMITS DROP-IN IS THE DEPLOY'S, NOT THE TAKEOVER'S.
#
# The deploys write /etc/systemd/system/lazysite@DOMAIN.service.d/50-limits.conf (CPUQuota=,
# MemoryMax=) for one site's pool (t/tools/894). The deb's takeover (SM1540 step 4) adopts the
# tarball's unit templates in that same directory (lazysite@.service and the like) and the restore
# puts them back. A drop-in directory of an instance must never be adopted, removed, moved or
# restored by either, and neither may name it in the manifest. Held on a tarball host that has the
# drop-ins of two sites beside the templates (t/lib/TakeoverHost.pm; `systemctl` is a stub that
# logs): the takeover, a second takeover, the postrm's remove and its purge, each leaves the
# drop-ins exactly as they were.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);
use TakeoverHost qw(slurp spit tarball_host new_host run_takeover run_postrm snapshot log_of);

my $ROOT = repo_root();
my $T0   = site_tempdir();
my $n    = 0;
sub tdir { my $d = "$T0/h" . ++$n; make_path($d); return $d }

my @UNITS = qw(lazysite@.service lazysited@.service lazysited@.timer);

# A tarball host that also holds the drop-ins of two pools, one with an operator's own beside ours,
# and one for the template itself (an operator's override of every instance).
sub host_with_dropins {
    my $h = tarball_host( tdir() );
    my $u = $h->{units};
    make_path( "$u/lazysite\@a.example.service.d", "$u/lazysite\@b.example.service.d", "$u/lazysite\@.service.d" );
    spit( "$u/lazysite\@a.example.service.d/50-limits.conf", "[Service]\nCPUQuota=150%\nMemoryMax=768M\n" );
    spit( "$u/lazysite\@a.example.service.d/10-mine.conf",   "[Service]\nNice=5\n" );
    spit( "$u/lazysite\@b.example.service.d/50-limits.conf", "[Service]\nMemoryMax=2G\n" );
    spit( "$u/lazysite\@.service.d/override.conf",           "[Service]\nLimitNOFILE=4096\n" );
    return $h;
}

sub dropins { my ($h) = @_; return snapshot( grep { -d $_ } glob("$h->{units}/lazysite\@*.service.d") ) }

subtest 'the takeover adopts the templates and never a drop-in' => sub {
    my $h      = host_with_dropins();
    my $before = dropins($h);
    ok( @$before >= 7, 'the fixture holds the three drop-in directories and four files' );

    my $r = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    ok( !-e "$h->{units}/$_" && -f "$h->{adopted}/$_", "$_ is adopted" ) for @UNITS;
    is_deeply( dropins($h), $before, 'every drop-in directory is exactly as it was, byte for byte and with its mode' );
    my $m = slurp("$h->{adopted}/manifest");
    unlike( $m, qr/service\.d|50-limits|override\.conf|10-mine/, 'the manifest names none of them' );
    ok( !grep( {/service\.d|limits|override|mine/} map { s{.*/}{}r } glob("$h->{adopted}/*") ), 'and nothing of them is kept in adopted/' );
    unlike( $r->{out}, qr/service\.d|50-limits|override\.conf/, 'and the takeover does not speak of them' );

    $r = run_takeover($h);
    is( $r->{out}, '', 'a second run says nothing' );
    is_deeply( dropins($h), $before, 'and the drop-ins are still as they were' );
};

subtest 'the restore puts the templates back and leaves the drop-ins' => sub {
    my $h      = host_with_dropins();
    my $before = dropins($h);
    run_takeover($h);
    unlink $h->{deb};
    my $r = run_postrm( $h, 'remove' );
    is( $r->{status}, 0, 'remove: exit 0' ) or diag $r->{err};
    ok( -f "$h->{units}/$_", "$_ is back" ) for @UNITS;
    is_deeply( dropins($h), $before, 'the drop-ins are as they were after the remove' );
    $r = run_postrm( $h, 'purge' );
    is( $r->{status}, 0, 'purge: exit 0' );
    is_deeply( dropins($h), $before, 'and after the purge' );
    unlike( $r->{out}, qr/service\.d|50-limits/, 'neither names them' );
    is( log_of($h), "daemon-reload\ndaemon-reload\n", 'and the takeover\'s reload and the restore\'s are all systemctl was asked' );
};

subtest 'a host with only drop-ins is not a tarball host and nothing is touched' => sub {
    my $h = new_host( tdir() );
    make_path("$h->{units}/lazysite\@a.example.service.d");
    spit( "$h->{units}/lazysite\@a.example.service.d/50-limits.conf", "[Service]\nCPUQuota=50%\n" );
    my $before = snapshot( "$h->{units}", "$h->{ldir}" );
    my $r      = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    is_deeply( snapshot( "$h->{units}", "$h->{ldir}" ), $before, 'the unit directory is as it was: a drop-in alone adopts nothing' );
    ok( !-e "$h->{adopted}/manifest", 'no manifest' );
};

subtest 'the maintainer scripts do not mention a drop-in directory at all' => sub {
    for my $f (qw(debian/lazysite-hestia.postinst debian/lazysite-hestia.postrm debian/lazysite-hestia.prerm debian/lazysite-common.postinst debian/lazysite-common.postrm)) {
        next unless -f "$ROOT/$f";
        unlike( slurp("$ROOT/$f"), qr/\.service\.d|50-limits/, "$f never names one" );
    }
};

done_testing;

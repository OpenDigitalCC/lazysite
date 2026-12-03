#!/usr/bin/perl
#
# n961 / SM1540 step 4: THE DEB TAKES OVER A TARBALL HOST WITHOUT INTERRUPTING IT.
#
# `lazysite-hestia-domain takeover` is what lazysite-hestia's postinst runs on every configure.
# On a host the tarball flow installed it must keep what the tarball put there (the three
# systemd units in /etc/systemd/system and the pool launcher in /usr/local/lib/lazysite/tools)
# under /var/lib/lazysite/adopted, put the deb's own in their place, tell systemd once, and
# record the adoption - and never stop, start or restart a pool or a runtime. Run a second
# time (an upgrade) it changes nothing and says nothing.
#
# The host is a temp directory holding the real files at the checkout (installers/systemd/* and
# tools/lazysite-pool.pl), and a second one that holds an OLDER tagged copy of the pool unit
# (v0.17.4, kept in t/lib/takeover-fixtures). `systemctl` is a stub that logs; the root check is
# replaced in the harness (t/lib/TakeoverHost.pm) and the real one is tested here by a run as the
# user the suite runs as.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir run_child);
use TakeoverHost qw(slurp spit sha tarball_host new_host run_takeover snapshot log_of);

my $ROOT = repo_root();
my $T0   = site_tempdir();
my $n    = 0;
sub tdir { my $d = "$T0/h" . ++$n; make_path($d); return $d }

my @UNITS = qw(lazysite@.service lazysited@.service lazysited@.timer);

subtest 'a tarball host at the checkout: everything is kept, replaced and recorded' => sub {
    my $h = tarball_host( tdir() );
    my %before = map { $_ => slurp("$h->{units}/$_") } @UNITS;
    $before{launcher} = slurp("$h->{ldir}/lazysite-pool.pl");

    my $r = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    is( $r->{err}, '', 'nothing on stderr' );

    for my $u (@UNITS) {
        ok( !-e "$h->{units}/$u" && !-l "$h->{units}/$u", "$u is removed from the unit directory" );
        ok( -f "$h->{adopted}/$u", "$u is kept" );
        is( slurp("$h->{adopted}/$u"), $before{$u}, "$u is kept byte for byte" );
    }
    ok( -l "$h->{ldir}/lazysite-pool.pl", 'the launcher is now a link' );
    is( readlink("$h->{ldir}/lazysite-pool.pl"), $h->{deb}, 'to the package\'s launcher' );
    is( slurp("$h->{adopted}/lazysite-pool.pl"), $before{launcher}, 'the tarball\'s launcher is kept byte for byte' );
    is( sprintf( '%04o', ( stat "$h->{adopted}/lazysite-pool.pl" )[2] & 07777 ), '0755', 'with its mode' );

    my $m = slurp("$h->{adopted}/manifest");
    for my $u (@UNITS) {
        my $sum = sha("$h->{adopted}/$u");
        like( $m, qr/^unit\|\Q$u\E\|\Q$h->{units}\E\/\Q$u\E\|$sum\|\n/m, "the manifest says where $u came from" );
    }
    my $lsum = sha("$h->{adopted}/lazysite-pool.pl");
    like( $m, qr/^launcher\|lazysite-pool\.pl\|\Q$h->{ldir}\E\/lazysite-pool\.pl\|$lsum\|\Q$h->{deb}\E\n/m,
        'and the launcher, with where it now points' );
    like( $m, qr/^marker\|install-origin\|\Q$h->{marker}\E\|-\|\n/m, 'and that there was no install-origin marker' );

    is( log_of($h), "daemon-reload\n", 'systemd was told once (daemon-reload), and nothing was stopped, started or restarted' );

    my $o = slurp( $h->{marker} );
    like( $o, qr/\Aorigin=deb\n/, 'the marker says deb' );
    ( my $ver = slurp("$ROOT/VERSION") ) =~ s/\s+\z//;
    like( $o, qr/^version=\Q$ver\E$/m, 'with the version' );
    like( $o, qr/^adopted-from=tarball$/m, 'and that the host was a tarball host' );
    for my $p ( map {"$h->{units}/$_"} @UNITS ) {
        like( $o, qr/^found=\Q$p\E$/m, "and lists $p" );
    }
    like( $o, qr/^found=\Q$h->{ldir}\E\/lazysite-pool\.pl$/m, 'and the launcher' );

    like( $r->{out}, qr/^==> takeover: \Q$h->{units}\E\/lazysite\@\.service was a release's copy: kept as .* and removed$/m, 'each unit is named' );
    like( $r->{out}, qr/^==> takeover: \Q$h->{ldir}\E\/lazysite-pool\.pl was a release's copy: kept as .* and replaced by a link to \Q$h->{deb}\E$/m, 'and the launcher' );
    like( $r->{out}, qr/^==> takeover: systemctl daemon-reload$/m, 'the reload is said' );
    like( $r->{out}, qr/^==> takeover: nothing was stopped or restarted: the pools and runtimes move to the package's launcher and units at the next `lazysite-hestia-domain rollout`$/m,
        'and the one closing line says the rollout moves the pools' );
    unlike( $r->{out}, qr/\bstop(?:ped)? the pool|restarted the/, 'nothing claims a restart' );
};

subtest 'a second run (an upgrade) changes nothing and says nothing' => sub {
    my $h = tarball_host( tdir() );
    run_takeover($h);
    my @roots = ( "$h->{t}/etc", "$h->{t}/usr", "$h->{t}/var" );
    my $snap  = snapshot(@roots);
    my $log   = log_of($h);
    my $r     = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' );
    is( $r->{out},    '', 'no output' );
    is( $r->{err},    '', 'no error output' );
    is_deeply( snapshot(@roots), $snap, 'no file, link or mode changed (the marker, the manifest, adopted/ and the host)' );
    is( log_of($h), $log, 'and systemctl was not called again' );
};

subtest 'an older tagged copy of a unit is taken over too' => sub {
    my $h = tarball_host( tdir() );
    my $old = "$ROOT/t/lib/takeover-fixtures/lazysite\@.service.v0.17.4";
    spit( "$h->{units}/lazysite\@.service", slurp($old), 0644 );
    isnt( sha($old), sha("$ROOT/installers/systemd/lazysite\@.service"), 'it is not the checkout\'s copy' );
    my $r = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' );
    ok( !-e "$h->{units}/lazysite\@.service", 'removed' );
    is( slurp("$h->{adopted}/lazysite\@.service"), slurp($old), 'kept byte for byte' );
    is( log_of($h), "daemon-reload\n", 'one reload' );
};

subtest 'the launcher alone, a CGI host: a unit-less tarball install is found by the launcher' => sub {
    my $h = new_host( tdir() );
    make_path( $h->{ldir} );
    spit( "$h->{ldir}/lazysite-pool.pl", slurp("$ROOT/tools/lazysite-pool.pl"), 0755 );
    spit( "$h->{ldir}/pool-limits.defaults", slurp("$ROOT/tools/pool-limits.defaults"), 0644 );    # beside the launcher (n974)
    my $r = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    ok( -l "$h->{ldir}/lazysite-pool.pl", 'linked' );
    is( log_of($h), '', 'no unit removed, so no daemon-reload' );
    unlike( $r->{out}, qr/daemon-reload/, 'and none said' );
    like( slurp( $h->{marker} ), qr/^adopted-from=tarball$/m, 'recorded' );
};

subtest 'the runtime units alone (a CGI site with a runtime) are found by their copy of a release' => sub {
    my $h = new_host( tdir() );
    for my $u (qw(lazysited@.service lazysited@.timer)) {
        spit( "$h->{units}/$u", slurp("$ROOT/installers/systemd/$u"), 0644 );
    }
    my $r = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    ok( !-e "$h->{units}/lazysited\@.service" && !-e "$h->{units}/lazysited\@.timer", 'both removed' );
    like( slurp( $h->{marker} ), qr/^adopted-from=tarball$/m, 'recorded' );
    is( log_of($h), "daemon-reload\n", 'one reload' );
};

subtest 'a marker the host already had is kept for the restore, and replaced' => sub {
    my $h = tarball_host( tdir() );
    spit( $h->{marker}, "origin=tarball\nversion=0.17.11\n" );
    my $r = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' );
    like( slurp( $h->{marker} ), qr/\Aorigin=deb\n.*^adopted-from=tarball$/ms, 'rewritten over the tarball\'s' );
    is( slurp("$h->{adopted}/install-origin"), "origin=tarball\nversion=0.17.11\n", 'the one it replaced is kept' );
    like( slurp("$h->{adopted}/manifest"), qr/^marker\|install-origin\|\Q$h->{marker}\E\|[0-9a-f]{64}\|\n/m, 'and in the manifest' );
};

subtest 'nothing is stopped, started or restarted: the verb has no such call' => sub {
    my $src = slurp("$ROOT/tools/lazysite-hestia-domain.pl");
    my ($body) = $src =~ /^(sub takeover_sha.*?)^# ---------- deploy/ms;
    ok( $body, 'found the takeover code' ) or return;
    unlike( $body, qr/'(?:stop|start|restart|reload|try-restart|enable|disable)'/, 'no systemctl verb but daemon-reload' );
    like( $body, qr/'systemctl', 'daemon-reload'/, 'that one is there' );
};

subtest 'the real root check refuses a user who is not root' => sub {
    plan skip_all => 'running as root' if $> == 0;
    my $h = tarball_host( tdir() );
    local %ENV = ( %ENV, %{ $h->{env} } );
    my $r = run_child( [ $^X, "$ROOT/tools/lazysite-hestia-domain.pl", 'takeover' ], label => 'takeover as non-root' );
    isnt( $r->{status}, 0, 'refused' );
    like( $r->{err}, qr/'takeover' must run as root/, 'says why' );
    ok( -f "$h->{units}/lazysite\@.service" && !-l "$h->{ldir}/lazysite-pool.pl", 'and touched nothing' );
};

done_testing();

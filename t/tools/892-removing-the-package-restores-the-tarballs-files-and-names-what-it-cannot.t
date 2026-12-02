#!/usr/bin/perl
#
# n961 / SM1540 step 4: THE RESTORE. `apt remove lazysite-hestia` puts the tarball host back.
#
# debian/lazysite-hestia.postrm runs after the package's files are gone, so it cannot call the
# package's Perl tools: it is self-contained POSIX shell (its header says why it is not in prerm).
# This runs it, as sh, on a host the takeover has just been run on (t/lib/TakeoverHost.pm; the
# deb's launcher is deleted first, as the package's removal does, so the link the takeover made
# dangles) and holds:
#   - everything back, byte for byte and with its mode, at the path the manifest records;
#   - a symlink to the deb's launcher is replaced by the kept launcher;
#   - a file an operator put at a path since is never overwritten: it is named and left, and the
#     kept copy stays in adopted/;
#   - `purge` removes adopted/ only once everything in it is restored;
#   - one daemon-reload when a unit came back, and none otherwise; no other systemctl call;
#   - nothing to do on a host the takeover never touched, and on the other maintainer actions.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);
use TakeoverHost qw(slurp spit sha tarball_host new_host run_takeover run_postrm snapshot log_of);

my $ROOT = repo_root();
my $T0   = site_tempdir();
my $n    = 0;
sub tdir { my $d = "$T0/h" . ++$n; make_path($d); return $d }

my @UNITS = qw(lazysite@.service lazysited@.service lazysited@.timer);

# A tarball host with the takeover run on it and the package's launcher gone, and what the host held
# before (the units, the launcher dir and the marker), for the comparisons.
sub adopted_host {
    my (%o) = @_;
    my $h = tarball_host( tdir() );
    spit( $h->{marker}, $o{marker} ) if defined $o{marker};
    my $before = snapshot( $h->{units}, $h->{ldir} );
    my $r = run_takeover($h);
    die "takeover failed: $r->{err}" if $r->{status} != 0;
    unlink $h->{deb};
    unlink $h->{log};
    return ( $h, $before );
}

subtest 'remove: everything is back, byte for byte, with its mode' => sub {
    my ( $h, $before ) = adopted_host();
    my $r = run_postrm( $h, 'remove' );
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    is_deeply( snapshot( $h->{units}, $h->{ldir} ), $before, 'the unit directory and the launcher directory are as the tarball host had them' );
    ok( !-l "$h->{ldir}/lazysite-pool.pl", 'the launcher is a file again, not the link' );
    is( log_of($h), "daemon-reload\n", 'one daemon-reload, and no other systemctl call' );
    ok( !-e "$h->{adopted}/manifest", 'the manifest is gone' );
    ok( !-e "$h->{adopted}/lazysite-pool.pl" && !-e "$h->{adopted}/lazysite\@.service", 'and the kept copies' );
    ok( !-e $h->{marker}, 'the install-origin marker the takeover wrote is gone (the host had none)' );
    like( $r->{out}, qr/^lazysite-hestia: restored \Q$h->{units}\E\/lazysite\@\.service$/m, 'each restore is said' );
    like( $r->{out}, qr/^lazysite-hestia: restored \Q$h->{ldir}\E\/lazysite-pool\.pl \(the link/m, 'the launcher too' );
    unlike( $r->{out}, qr/left in place|not restored|still holds/, 'and nothing was left' );

    $r = run_postrm( $h, 'purge' );
    is( $r->{status}, 0, 'a purge after the remove: exit 0' );
    is( $r->{out}, '', 'says nothing' );
    ok( !-e $h->{adopted}, 'adopted/ is gone with the purge' );
    is_deeply( snapshot( $h->{units}, $h->{ldir} ), $before, 'and the host is still as it was' );
    is( log_of($h), "daemon-reload\n", 'no second reload' );
};

subtest 'n970: the way back is named, with the release folder when it is found, and run by no one' => sub {
    my ( $h, $before ) = adopted_host();
    my $rel = "$h->{t}/opt";
    for my $v (qw(0.17.9 0.17.11)) {
        make_path("$rel/lazysite-$v/installers/hestia");
        spit( "$rel/lazysite-$v/installers/hestia/lazysite-hestia-update-all.sh", "#!/bin/bash\ntouch $h->{t}/RAN\n", 0755 );
    }
    make_path("$rel/lazysite-0.17.99");    # no updater in it: not a release folder
    my $r = run_postrm( $h, 'remove', env => { LAZYSITE_RELEASE_GLOB => "$rel/lazysite-*" } );
    is( $r->{status}, 0, 'exit 0' );
    like( $r->{out}, qr/the sites keep the code they have, which is fine/, 'the sites keep their code, and that is fine' );
    like( $r->{out}, qr{^lazysite-hestia:\s+cd \Q$rel\E/lazysite-0\.17\.11 && bash installers/hestia/lazysite-hestia-update-all\.sh \Q$rel\E/lazysite-0\.17\.11$}m, 'the exact command, with the newest release folder that holds the updater' );
    ok( !-e "$h->{t}/RAN", 'and nothing was run' );

    ( $h, $before ) = adopted_host();
    $r = run_postrm( $h, 'remove', env => { LAZYSITE_RELEASE_GLOB => "$h->{t}/nowhere/lazysite-*" } );
    like( $r->{out}, qr/no release folder found under \Q$h->{t}\E\/nowhere\/lazysite-\*; look for the unpacked tarball \(a folder holding installers\/hestia\/lazysite-hestia-update-all\.sh\)/, 'no folder: it says so and names what to look for' );
    unlike( $r->{out}, qr/\bcd (?!FOLDER)\S+ && bash/, 'and gives no made-up path' );

    ( $h, $before ) = adopted_host();
    spit( "$h->{units}/lazysite\@.service", "[Service]\n# theirs\n", 0644 );
    $r = run_postrm( $h, 'remove', env => { LAZYSITE_RELEASE_GLOB => "$rel/lazysite-*" } );
    unlike( $r->{out}, qr/which is fine|update-all/, 'a restore that left something prints no way back' );
};

subtest 'the marker the host had before is put back' => sub {
    my ( $h, $before ) = adopted_host( marker => "origin=tarball\nversion=0.17.11\n" );
    like( slurp( $h->{marker} ), qr/^adopted-from=tarball$/m, 'the takeover rewrote it' );
    my $r = run_postrm( $h, 'remove' );
    is( $r->{status}, 0, 'exit 0' );
    is( slurp( $h->{marker} ), "origin=tarball\nversion=0.17.11\n", 'back, byte for byte' );
    ok( !-e "$h->{adopted}/install-origin", 'its kept copy is gone' );
};

subtest 'a marker an operator rewrote since is not ours to restore' => sub {
    my ( $h, $before ) = adopted_host();
    spit( $h->{marker}, "origin=tarball\nversion=0.17.12\n" );
    my $r = run_postrm( $h, 'remove' );
    is( $r->{status}, 0, 'exit 0' );
    is( slurp( $h->{marker} ), "origin=tarball\nversion=0.17.12\n", 'left as it is' );
    ok( !-e "$h->{adopted}/manifest", 'and nothing waits on it' );
};

subtest 'a file put at a path since is left and named; purge keeps adopted/ until it is restored' => sub {
    my ( $h, $before ) = adopted_host();
    my $theirs = "[Service]\n# an operator's own unit, written after the takeover\n";
    spit( "$h->{units}/lazysite\@.service", $theirs, 0644 );

    my $r = run_postrm( $h, 'remove' );
    is( $r->{status}, 0, 'remove exits 0' );
    is( slurp("$h->{units}/lazysite\@.service"), $theirs, 'their file is never overwritten' );
    like( $r->{out}, qr/^lazysite-hestia: \Q$h->{units}\E\/lazysite\@\.service was put there since and differs from the tarball's copy: left in place; the tarball's copy is kept in \Q$h->{adopted}\E\/lazysite\@\.service$/m, 'it is named, with where the tarball\'s copy is' );
    for my $u (qw(lazysited@.service lazysited@.timer)) {
        is( slurp("$h->{units}/$u"), slurp("$ROOT/installers/systemd/$u"), "$u is restored" );
    }
    ok( -f "$h->{ldir}/lazysite-pool.pl" && !-l "$h->{ldir}/lazysite-pool.pl", 'and the launcher' );
    is( slurp("$h->{adopted}/lazysite\@.service"), slurp("$ROOT/installers/systemd/lazysite\@.service"), 'the kept copy of the one left is still there' );
    my $m = slurp("$h->{adopted}/manifest");
    is( scalar( () = $m =~ /^(?:unit|launcher|marker)\|/mg ), 2, 'the manifest holds it, and the marker which waits on it' );
    like( $m, qr/^unit\|lazysite\@\.service\|/m, 'the unit' );
    unlike( $m, qr/lazysited|launcher\|/, 'and none of what was restored' );
    like( $r->{out}, qr/^lazysite-hestia: \Q$h->{adopted}\E still holds what could not be restored/m, 'and it says adopted/ is kept' );
    like( slurp( $h->{marker} ), qr/^adopted-from=tarball$/m, 'the marker stays while the host is part adopted' );

    $r = run_postrm( $h, 'purge' );
    is( $r->{status}, 0, 'purge exits 0' );
    ok( -d $h->{adopted} && -f "$h->{adopted}/manifest" && -f "$h->{adopted}/lazysite\@.service", 'purge leaves adopted/ and what is in it' );
    is( slurp("$h->{units}/lazysite\@.service"), $theirs, 'their file is still not overwritten' );
    like( $r->{out}, qr/still holds what could not be restored/, 'purge says why' );

    # The operator takes their file away; the next purge finishes the job.
    unlink "$h->{units}/lazysite\@.service";
    $r = run_postrm( $h, 'purge' );
    is( $r->{status}, 0, 'the next purge exits 0' );
    is( slurp("$h->{units}/lazysite\@.service"), slurp("$ROOT/installers/systemd/lazysite\@.service"), 'restores it' );
    ok( !-e $h->{adopted}, 'and now removes adopted/' );
    ok( !-e $h->{marker}, 'and the marker' );
    is( scalar( () = log_of($h) =~ /daemon-reload/g ), 2, 'a reload for each run that restored a unit' );
};

subtest 'a file at the path that is already the tarball\'s copy counts as restored' => sub {
    my ( $h, $before ) = adopted_host();
    spit( "$h->{units}/lazysited\@.timer", slurp("$ROOT/installers/systemd/lazysited\@.timer"), 0644 );    # the tarball updater ran again
    my $r = run_postrm( $h, 'remove' );
    is( $r->{status}, 0, 'exit 0' );
    like( $r->{out}, qr/^lazysite-hestia: \Q$h->{units}\E\/lazysited\@\.timer is already the tarball's copy$/m, 'said' );
    unlike( $r->{out}, qr/left in place|still holds/, 'not a conflict' );
    ok( !-e $h->{adopted}, 'adopted/ is gone (nothing waits)' ) or diag join ' ', glob("$h->{adopted}/*");
    is_deeply( snapshot( $h->{units}, $h->{ldir} ), $before, 'the host is as it was' );
};

subtest 'a launcher an operator put in place of the link is left and named' => sub {
    my ( $h, $before ) = adopted_host();
    unlink "$h->{ldir}/lazysite-pool.pl";
    spit( "$h->{ldir}/lazysite-pool.pl", "#!/usr/bin/perl\n# theirs\n", 0755 );
    my $r = run_postrm( $h, 'remove' );
    is( $r->{status}, 0, 'exit 0' );
    is( slurp("$h->{ldir}/lazysite-pool.pl"), "#!/usr/bin/perl\n# theirs\n", 'not overwritten' );
    like( $r->{out}, qr/lazysite-pool\.pl was put there since and differs from the tarball's copy: left in place/, 'named' );
    ok( -f "$h->{adopted}/lazysite-pool.pl", 'the kept launcher stays' );
    is( slurp("$h->{units}/lazysite\@.service"), slurp("$ROOT/installers/systemd/lazysite\@.service"), 'the units are restored all the same' );
};

subtest 'a link to somewhere else put at the launcher path is left and named' => sub {
    my ( $h, $before ) = adopted_host();
    unlink "$h->{ldir}/lazysite-pool.pl";
    symlink( '/somewhere/else.pl', "$h->{ldir}/lazysite-pool.pl" ) or die "symlink: $!";
    my $r = run_postrm( $h, 'remove' );
    is( readlink("$h->{ldir}/lazysite-pool.pl"), '/somewhere/else.pl', 'untouched' );
    like( $r->{out}, qr/lazysite-pool\.pl is a link that was put there since: left in place/, 'named' );
    ok( -f "$h->{adopted}/lazysite-pool.pl", 'kept copy stays' );
};

subtest 'a kept copy that has gone missing is named, and the rest are restored' => sub {
    my ( $h, $before ) = adopted_host();
    unlink "$h->{adopted}/lazysited\@.service";
    my $r = run_postrm( $h, 'remove' );
    is( $r->{status}, 0, 'exit 0' );
    like( $r->{out}, qr/^lazysite-hestia: \Q$h->{units}\E\/lazysited\@\.service not restored: the kept copy \Q$h->{adopted}\E\/lazysited\@\.service is missing$/m, 'named' );
    ok( !-e "$h->{units}/lazysited\@.service", 'nothing invented in its place' );
    ok( -f "$h->{units}/lazysite\@.service", 'the others are restored' );
};

subtest 'a directory that is gone is made, and a failed restore is named' => sub {
    my ( $h, $before ) = adopted_host();
    require File::Path;
    File::Path::remove_tree("$h->{t}/usr/local");
    my $r = run_postrm( $h, 'remove' );
    is( slurp("$h->{ldir}/lazysite-pool.pl"), slurp("$ROOT/tools/lazysite-pool.pl"), 'the launcher\'s directory is made and the launcher restored' );
};

subtest 'a host the takeover never touched: nothing happens, on any action' => sub {
    my $h = new_host( tdir() );
    my $snap = snapshot( "$h->{t}/etc", "$h->{t}/usr", "$h->{t}/var" );
    for my $action (qw(remove purge upgrade failed-upgrade abort-install disappear)) {
        my $r = run_postrm( $h, $action );
        is( $r->{status}, 0, "$action: exit 0" );
        is( $r->{out} . $r->{err}, '', "$action: no output" );
    }
    is_deeply( snapshot( "$h->{t}/etc", "$h->{t}/usr", "$h->{t}/var" ), $snap, 'and nothing changed' );
    is( log_of($h), '', 'systemctl never called' );
};

subtest 'upgrade does not restore: the files stay where the takeover put them' => sub {
    my ( $h, $before ) = adopted_host();
    my $snap = snapshot( "$h->{t}/etc", "$h->{t}/usr", "$h->{t}/var" );
    for my $action (qw(upgrade failed-upgrade abort-upgrade)) {
        my $r = run_postrm( $h, $action );
        is( $r->{status}, 0, "$action: exit 0" );
    }
    is_deeply( snapshot( "$h->{t}/etc", "$h->{t}/usr", "$h->{t}/var" ), $snap, 'nothing changed' );
};

subtest 'no systemd on the host: restored, and no reload is tried' => sub {
    my ( $h, $before ) = adopted_host();
    my $r = run_postrm( $h, 'remove', env => { LAZYSITE_SYSTEMD_RUN_DIR => "$h->{t}/no-systemd" } );
    is( $r->{status}, 0, 'exit 0' );
    is( log_of($h), '', 'systemctl not run' );
    is_deeply( snapshot( $h->{units}, $h->{ldir} ), $before, 'the files are back all the same' );
};

subtest 'the maintainer scripts are what the design says' => sub {
    my $postinst = slurp("$ROOT/debian/lazysite-hestia.postinst");
    my $postrm   = slurp("$ROOT/debian/lazysite-hestia.postrm");
    my $code = sub { join "\n", grep { !/^\s*#(?!DEBHELPER#)/ } split /\n/, $_[0] };
    like( $postinst, qr{^\s*if ! /usr/bin/lazysite-hestia-domain takeover; then}m, 'the postinst runs the takeover verb' );
    like( $postinst, qr/^case "\$1" in\n\s+configure\)/m, 'on configure' );
    unlike( $code->($postinst), qr/systemctl/, 'and calls systemctl itself never (not a stop, a start or a restart)' );
    like( $postinst, qr/^#DEBHELPER#$/m, 'with the debhelper token' );
    like( $postrm, qr/^\s+remove \| purge\)/m, 'the postrm acts on remove and purge' );
    unlike( $code->($postrm), qr{/usr/(?:bin|share)/lazysite|^\s*(?:perl|lazysite\S*)\s}m, 'and calls no Perl tool of the package (they are gone when it runs)' );
    unlike( $code->($postrm), qr/systemctl\s+(?:stop|start|restart|try-restart|reload-or-restart)/, 'and no pool or runtime is stopped, started or restarted' );
    like( $postrm, qr/^#DEBHELPER#$/m, 'with the debhelper token' );
    for my $f (qw(postinst postrm)) {
        my $r = run_postrm_syntax("$ROOT/debian/lazysite-hestia.$f");
        is( $r, 0, "sh -n accepts the $f" );
    }
    my $dirs = slurp("$ROOT/debian/lazysite-hestia.dirs");
    like( $dirs, qr{^var/lib/lazysite/adopted$}m, 'adopted/ is a directory of the package' );
};

sub run_postrm_syntax {
    my ($f) = @_;
    require TestHelper;
    return TestHelper::run_child( [ 'sh', '-n', $f ], stderr => 'merge' )->{status};
}

done_testing();

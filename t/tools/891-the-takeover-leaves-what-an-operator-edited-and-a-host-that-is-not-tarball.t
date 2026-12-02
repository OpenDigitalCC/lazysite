#!/usr/bin/perl
#
# n961 / SM1540 step 4: THE TAKEOVER TAKES OVER ONLY WHAT A RELEASE SHIPPED.
#
# A unit or a launcher that matches, by sha256, no copy some tarball release shipped is the
# operator's: it stays where it is and is named in one line; what is not edited is still taken
# over. A host the tarball flow never touched gets origin=deb through the step 1 writer, no
# adopted/ entries and no daemon-reload. And the refusals the verb makes rather than do harm:
# a package whose launcher is not there to link to, a list of shipped copies that cannot be
# read, a host with no systemd.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);
use TakeoverHost qw(slurp spit sha tarball_host new_host run_takeover snapshot log_of);

my $ROOT = repo_root();
my $T0   = site_tempdir();
my $n    = 0;
sub tdir { my $d = "$T0/h" . ++$n; make_path($d); return $d }

subtest 'an edited unit is left and named; the rest are taken over' => sub {
    my $h = tarball_host( tdir() );
    my $edited = slurp("$h->{units}/lazysited\@.service") . "# an operator's edit\n";
    spit( "$h->{units}/lazysited\@.service", $edited, 0644 );
    my $r = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    is( slurp("$h->{units}/lazysited\@.service"), $edited, 'the edited unit is as it was' );
    ok( !-e "$h->{adopted}/lazysited\@.service", 'and not kept' );
    like( $r->{out}, qr/^==> takeover: \Q$h->{units}\E\/lazysited\@\.service matches no copy a release shipped \(edited\): left in place$/m, 'it is named in one line' );
    is( scalar( () = $r->{out} =~ /left in place/g ), 1, 'and only it' );
    ok( !-e "$h->{units}/lazysite\@.service" && !-e "$h->{units}/lazysited\@.timer", 'the other two units are taken over' );
    ok( -l "$h->{ldir}/lazysite-pool.pl", 'and the launcher' );
    is( log_of($h), "daemon-reload\n", 'one reload' );
    unlike( slurp("$h->{adopted}/manifest"), qr/lazysited\@\.service/, 'the manifest holds only what was kept' );
    like( slurp( $h->{marker} ), qr/^found=\Q$h->{units}\E\/lazysited\@\.service$/m, 'the marker lists what was found, the edited unit too' );

    # Run again: the edited unit is still there, still found, and nothing new is said.
    my $snap = snapshot( "$h->{t}/etc", "$h->{t}/usr", "$h->{t}/var" );
    $r = run_takeover($h);
    is( $r->{out}, '', 'a second run says nothing about it' );
    is_deeply( snapshot( "$h->{t}/etc", "$h->{t}/usr", "$h->{t}/var" ), $snap, 'and changes nothing' );
};

subtest 'an edited launcher is left and named; the units are taken over' => sub {
    my $h = tarball_host( tdir() );
    my $edited = slurp("$h->{ldir}/lazysite-pool.pl") . "# local patch\n";
    spit( "$h->{ldir}/lazysite-pool.pl", $edited, 0755 );
    my $r = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    ok( !-l "$h->{ldir}/lazysite-pool.pl", 'still a file' );
    is( slurp("$h->{ldir}/lazysite-pool.pl"), $edited, 'as it was' );
    like( $r->{out}, qr/^==> takeover: \Q$h->{ldir}\E\/lazysite-pool\.pl matches no copy a release shipped \(edited\): left in place$/m, 'named' );
    ok( !-e "$h->{adopted}/lazysite-pool.pl", 'not kept' );
    ok( !-e "$h->{units}/lazysite\@.service" && !-e "$h->{units}/lazysited\@.service" && !-e "$h->{units}/lazysited\@.timer", 'the units are taken over' );
    is( log_of($h), "daemon-reload\n", 'one reload' );
};

subtest 'everything edited: all named, nothing removed, no reload, still recorded' => sub {
    my $h = tarball_host( tdir() );
    for my $f ( map {"$h->{units}/$_"} qw(lazysite@.service lazysited@.service lazysited@.timer) ) {
        spit( $f, slurp($f) . "# edit\n", 0644 );
    }
    spit( "$h->{ldir}/lazysite-pool.pl", slurp("$h->{ldir}/lazysite-pool.pl") . "# edit\n", 0755 );
    my $r = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' );
    is( scalar( () = $r->{out} =~ /left in place/g ), 4, 'four named' );
    is( log_of($h), '', 'no reload' );
    unlike( $r->{out}, qr/nothing was stopped/, 'and no closing line, since nothing moved' );
    ok( !-d $h->{adopted} || !-f "$h->{adopted}/lazysite-pool.pl", 'nothing kept' );
    like( slurp( $h->{marker} ), qr/^adopted-from=tarball$/m, 'recorded' );
};

subtest 'a host with no tarball install: origin=deb, nothing kept, no reload' => sub {
    my $h = new_host( tdir() );
    my $r = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    my $o = slurp( $h->{marker} );
    like( $o, qr/\Aorigin=deb\n/, 'origin=deb' );
    unlike( $o, qr/adopted-from|found=/, 'and no adoption' );
    ok( !-e "$h->{adopted}/manifest", 'no manifest' );
    ok( !grep( { $_ ne 'manifest' } glob("$h->{adopted}/*") ), 'no adopted/ entries' );
    is( log_of($h), '', 'no daemon-reload' );
    like( $r->{out}, qr/^==> install origin: \Q$h->{marker}\E \(deb\)$/m, 'the step 1 writer said so' );
    unlike( $r->{out}, qr/takeover/, 'and the takeover says nothing' );

    my $snap = snapshot( "$h->{t}/etc", "$h->{t}/usr", "$h->{t}/var" );
    $r = run_takeover($h);
    is( $r->{out}, '', 'a second run says nothing' );
    is_deeply( snapshot( "$h->{t}/etc", "$h->{t}/usr", "$h->{t}/var" ), $snap, 'and changes nothing' );
};

subtest 'a host with a deb marker already: nothing is adopted, only version= follows the package (n968)' => sub {
    my $h = new_host( tdir() );
    spit( $h->{marker}, "origin=deb\nversion=0.17.0\n" );
    my $r = run_takeover( $h, version => '0.17.0' );
    is( $r->{out}, '', 'no output at the same version' );
    is( slurp( $h->{marker} ), "origin=deb\nversion=0.17.0\n", 'the marker is as it was (the step 1 writer never overwrites)' );
    $r = run_takeover( $h, version => '0.17.1' );
    is( slurp( $h->{marker} ), "origin=deb\nversion=0.17.1\n", 'an upgrade: version= follows and nothing else is added' );
};

subtest 'a unit that is neither a release copy nor names the tarball path is not a tarball install' => sub {
    my $h = new_host( tdir() );
    spit( "$h->{units}/lazysite\@.service", "[Service]\nExecStart=/usr/bin/true\n", 0644 );
    my $r = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' );
    ok( -f "$h->{units}/lazysite\@.service", 'left where it is' );
    unlike( slurp( $h->{marker} ), qr/adopted-from/, 'and not recorded as an adoption' );
    is( log_of($h), '', 'no reload' );
};

subtest 'a unit that names the tarball path but is edited: found, left, named' => sub {
    my $h = new_host( tdir() );
    spit( "$h->{units}/lazysite\@.service", "[Service]\nExecStart=/usr/bin/perl /usr/local/lib/lazysite/tools/lazysite-pool.pl --instance %i\n", 0644 );
    my $r = run_takeover($h);
    like( $r->{out}, qr/lazysite\@\.service matches no copy a release shipped \(edited\): left in place/, 'named' );
    ok( -f "$h->{units}/lazysite\@.service", 'left' );
    like( slurp( $h->{marker} ), qr/^adopted-from=tarball$/m, 'the host is recorded as adopted from the tarball flow' );
};

subtest 'the package\'s launcher is not there: the launcher is left, the units are still taken over' => sub {
    my $h = tarball_host( tdir() );
    unlink $h->{deb};
    my $r = run_takeover($h);
    is( $r->{status}, 0, 'exit 0' );
    ok( !-l "$h->{ldir}/lazysite-pool.pl", 'not linked to nothing' );
    like( $r->{out}, qr/lazysite-pool\.pl left in place: the package's launcher is not at \Q$h->{deb}\E$/m, 'named with why' );
    ok( !-e "$h->{units}/lazysite\@.service", 'the units are taken over' );
};

subtest 'the list of shipped copies cannot be read: nothing is taken over, the host is recorded' => sub {
    my $h = tarball_host( tdir() );
    my $r = run_takeover( $h, env => { LAZYSITE_TARBALL_SHIPPED => "$h->{t}/no-such-list" } );
    is( $r->{status}, 0, 'exit 0' );
    ok( -f "$h->{units}/lazysite\@.service" && !-l "$h->{ldir}/lazysite-pool.pl", 'nothing removed or linked' );
    like( $r->{out}, qr/the list of shipped copies .* cannot be read: left in place/, 'said' );
    is( log_of($h), '', 'no reload' );
};

subtest 'no systemd on the host: the files are taken over and the reload is said not to run' => sub {
    my $h = tarball_host( tdir() );
    my $r = run_takeover( $h, env => { LAZYSITE_SYSTEMD_RUN_DIR => "$h->{t}/no-systemd" } );
    is( $r->{status}, 0, 'exit 0' );
    ok( !-e "$h->{units}/lazysite\@.service", 'the unit is taken over' );
    is( log_of($h), '', 'systemctl was not run' );
    like( $r->{out}, qr/^==> takeover: no systemd here; daemon-reload not run$/m, 'and that is said' );
};

subtest 'a failing daemon-reload is said, not fatal' => sub {
    my $h = tarball_host( tdir() );
    my $r = run_takeover( $h, env => { SYSTEMCTL_STATUS => 1 } );
    is( $r->{status}, 0, 'exit 0' );
    like( $r->{out}, qr/^==> takeover: systemctl daemon-reload failed; run it by hand$/m, 'said' );
};

subtest 'the tarball updater put the units back after a takeover: the next run takes them again' => sub {
    my $h = tarball_host( tdir() );
    run_takeover($h);
    spit( "$h->{units}/lazysite\@.service", slurp("$ROOT/installers/systemd/lazysite\@.service"), 0644 );
    my $r = run_takeover($h);
    ok( !-e "$h->{units}/lazysite\@.service", 'taken over again' );
    like( $r->{out}, qr/lazysite\@\.service was a release's copy/, 'said' );
    is( log_of($h), "daemon-reload\ndaemon-reload\n", 'one more reload' );
    is( scalar( () = slurp("$h->{adopted}/manifest") =~ /^unit\|lazysite\@\.service\|/mg ), 1, 'one manifest line for it, not two' );
};

done_testing();

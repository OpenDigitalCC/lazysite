#!/usr/bin/perl
#
# n968 / SM1540 step 5 (lab proof, finding 1): after the takeover at 0.17.11 the debs were upgraded to
# 0.17.99 and /var/lib/lazysite/install-origin still said version=0.17.11, the version at takeover
# named as if it were the installed one.
#
# The rule: version= is the installed version, rewritten by the postinst's verb on every
# configure with every other line kept; adopted-version= records the version found at takeover,
# written once and never changed after; a marker written before adopted-version= existed gains it
# on the first configure afterwards, from the version= it finds, before version= is rewritten. The
# tarball flow's writer is unchanged (t/tools/870-888 hold both sides to one another).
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

subtest 'an upgrade: version= follows the package, adopted-version= stays' => sub {
    my $h = tarball_host( tdir() );
    spit( $h->{marker}, "origin=tarball\nversion=0.17.11\n" );
    my $r = run_takeover( $h, version => '0.17.11' );
    is( $r->{status}, 0, 'the takeover: exit 0' ) or diag $r->{err};
    my $first = slurp( $h->{marker} );
    like( $first, qr/^version=0\.17\.11$/m,         'version= is the installed one' );
    like( $first, qr/^adopted-version=0\.17\.11$/m, 'adopted-version= is what the host had' );
    like( $first, qr/\Aorigin=deb\nversion=0\.17\.11\nadopted-from=tarball\nadopted-version=0\.17\.11\nfound=/, 'in that order' );

    $r = run_takeover( $h, version => '0.17.99' );
    is( $r->{status}, 0, 'the upgrade: exit 0' ) or diag $r->{err};
    my $now = slurp( $h->{marker} );
    like( $now, qr/^version=0\.17\.99$/m,           'version= follows' );
    like( $now, qr/^adopted-version=0\.17\.11$/m,   'adopted-version= stays' );
    ( my $was = $first ) =~ s/^version=.*\n/version=0.17.99\n/m;
    is( $now, $was, 'and nothing else in the file changed' );
    like( $r->{out}, qr/^==> install origin: \Q$h->{marker}\E: version 0\.17\.11 -> 0\.17\.99$/m, 'it says so' );

    $r = run_takeover( $h, version => '0.18.0' );
    like( slurp( $h->{marker} ), qr/^adopted-version=0\.17\.11$/m, 'a further upgrade leaves it too' );
};

subtest 'a marker written before adopted-version= gains it, from the version= it finds' => sub {
    my $h = tarball_host( tdir() );
    run_takeover( $h, version => '0.17.11' );
    my $old = slurp( $h->{marker} );
    $old =~ s/^adopted-version=.*\n//m;
    spit( $h->{marker}, $old );
    unlike( slurp( $h->{marker} ), qr/adopted-version/, 'the marker is as an older takeover wrote it' );

    my $r = run_takeover( $h, version => '0.17.99' );
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    my $now = slurp( $h->{marker} );
    like( $now, qr/^adopted-version=0\.17\.11$/m, 'the first configure adds it, from the version= before it is rewritten' );
    like( $now, qr/^version=0\.17\.99$/m,         'and then version= follows' );
    like( $now, qr/^adopted-from=tarball\nadopted-version=0\.17\.11\nfound=/m, 'beside adopted-from=' );

    # The same again where the takeover finds nothing left (every file already taken): the verb is
    # still run on every configure and still follows.
    ok( !-e "$h->{units}/lazysite\@.service", 'no unit is left for the takeover to find' );
    $r = run_takeover( $h, version => '0.18.0' );
    like( slurp( $h->{marker} ), qr/^version=0\.18\.0$/m, 'version= follows when there is nothing to take over' );
    like( slurp( $h->{marker} ), qr/^adopted-version=0\.17\.11$/m, 'and adopted-version= is still the first' );
};

subtest 'a second configure at the same version changes nothing and says nothing' => sub {
    my $h = tarball_host( tdir() );
    run_takeover( $h, version => '0.17.99' );
    my @roots = ( "$h->{t}/etc", "$h->{t}/usr", "$h->{t}/var" );
    my $snap  = snapshot(@roots);
    my $r     = run_takeover( $h, version => '0.17.99' );
    is( $r->{status}, 0, 'exit 0' );
    is( $r->{out},    '', 'no output' );
    is_deeply( snapshot(@roots), $snap, 'no file changed' );

    # An old marker, configured twice: the first adds, the second changes nothing.
    my $old = slurp( $h->{marker} );
    $old =~ s/^adopted-version=.*\n//m;
    spit( $h->{marker}, $old );
    run_takeover( $h, version => '0.17.99' );
    my $snap2 = snapshot(@roots);
    $r = run_takeover( $h, version => '0.17.99' );
    is( $r->{out}, '', 'the second configure after the gain says nothing' );
    is_deeply( snapshot(@roots), $snap2, 'and changes nothing' );
};

subtest 'a host with no marker of its own records what it does not know as unknown' => sub {
    my $h = tarball_host( tdir() );
    run_takeover( $h, version => '0.17.99' );
    like( slurp( $h->{marker} ), qr/^adopted-version=unknown$/m, 'the tarball left no version: not guessed' );
    run_takeover( $h, version => '0.18.0' );
    like( slurp( $h->{marker} ), qr/^adopted-version=unknown$/m, 'and it stays that' );
};

subtest 'a deb-only host: version= follows, no adopted-version= is made up' => sub {
    my $h = new_host( tdir() );
    run_takeover( $h, version => '0.17.99' );
    is( slurp( $h->{marker} ), "origin=deb\nversion=0.17.99\n", 'origin=deb and the version' );
    my $r = run_takeover( $h, version => '0.18.0' );
    is( slurp( $h->{marker} ), "origin=deb\nversion=0.18.0\n", 'the next release follows' );
    unlike( slurp( $h->{marker} ), qr/adopted/, 'nothing was adopted' );
};

subtest 'a marker the tarball flow wrote and the deb did not adopt is left alone' => sub {
    my $h = new_host( tdir() );
    spit( $h->{marker}, "origin=tarball\nversion=0.17.11\n" );
    run_takeover( $h, version => '0.17.99' );
    is( slurp( $h->{marker} ), "origin=tarball\nversion=0.17.11\n", 'untouched: it is not the deb\'s to rewrite' );
};

subtest 'the package removed after an upgrade still restores the marker it kept (postrm, t/tools/892)' => sub {
    my $h = tarball_host( tdir() );
    spit( $h->{marker}, "origin=tarball\nversion=0.17.11\n" );
    run_takeover( $h, version => '0.17.11' );
    run_takeover( $h, version => '0.17.99' );
    like( slurp( $h->{marker} ), qr/^version=0\.17\.99\n.*^adopted-from=tarball\n/ms, 'upgraded' );
    my $r = run_postrm( $h, 'remove' );
    is( $r->{status}, 0, 'remove: exit 0' ) or diag $r->{err};
    is( slurp( $h->{marker} ), "origin=tarball\nversion=0.17.11\n", 'the tarball\'s marker is back, byte for byte' );

    my $g = tarball_host( tdir() );
    run_takeover( $g, version => '0.17.11' );
    run_takeover( $g, version => '0.17.99' );
    run_postrm( $g, 'remove' );
    ok( !-e $g->{marker}, 'a marker the takeover wrote on a host that had none is removed, adopted-version= or not' );
};

done_testing();

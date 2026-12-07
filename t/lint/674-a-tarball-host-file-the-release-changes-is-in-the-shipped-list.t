#!/usr/bin/perl
# n961 / SM1540 step 4: A RELEASE THAT CHANGES A FILE THE TARBALL FLOW COPIES TO A HOST MUST
# LIST ITS CHECKSUM.
#
# The deb's takeover (lazysite-hestia-domain takeover) removes a tarball host's systemd unit, or
# replaces its pool launcher, only when the file is byte for byte a copy some release shipped; one
# that is not is the operator's, and is left. The list of those copies is
# installers/hestia/tarball-shipped.sha256, made by tools/gen-tarball-shipped.pl from the release
# tags. THE FAILURE THIS HOLDS OFF is silent: a release changes installers/systemd/* or
# tools/lazysite-pool.pl, nobody regenerates the list, and from that release on every tarball
# host that deploys it is judged "edited" by the takeover and keeps its override units, so the
# deb's takeover does nothing on exactly the hosts that run the newest tarball.
#
# So: each of the four files at HEAD (the working tree) is in the list under its name, the list
# is well formed, and it ships in lazysite-hestia. LAZYSITE_SHIPPED_LINT_ROOT points the check at
# another tree with the same layout (the mutation test in t/tools/893 runs it on a scratch copy).
use strict;
use warnings;
use Test::More;
use Digest::SHA ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = length( $ENV{LAZYSITE_SHIPPED_LINT_ROOT} // '' ) ? $ENV{LAZYSITE_SHIPPED_LINT_ROOT} : repo_root();

sub sha_of {
    my ($p) = @_;
    open my $fh, '<', $p or return;
    binmode $fh;
    return Digest::SHA->new(256)->addfile($fh)->hexdigest;
}

my $list = "$root/installers/hestia/tarball-shipped.sha256";
ok( -f $list, 'the list of shipped copies exists' ) or TestHelper::cannot_run("no $list");

my ( %listed, @bad );
open my $fh, '<', $list or die "$list: $!";
while ( my $l = <$fh> ) {
    next if $l =~ /^\s*(?:#|$)/;
    my ( $sha, $name, $vers ) = split ' ', $l;
    if ( !( defined $vers && $sha =~ /^[0-9a-f]{64}$/ && $name =~ /^(?:lazysite\@\.service|lazysited\@\.service|lazysited\@\.timer|lazysite-pool\.pl)$/ ) ) {
        push @bad, $l;
        next;
    }
    $listed{$name}{$sha} = $vers;
}
close $fh;
is_deeply( \@bad, [], 'every line is SHA256, a known name and its versions' );

my %where = (
    'lazysite@.service'  => 'installers/systemd/lazysite@.service',
    'lazysited@.service' => 'installers/systemd/lazysited@.service',
    'lazysited@.timer'   => 'installers/systemd/lazysited@.timer',
    'lazysite-pool.pl'   => 'tools/lazysite-pool.pl',
);
for my $name ( sort keys %where ) {
    my $sha = sha_of("$root/$where{$name}");
    ok( defined $sha, "$where{$name} is there" ) or next;
    ok( $listed{$name}{$sha}, "$where{$name} (sha256 " . substr( $sha, 0, 12 ) . ") is in installers/hestia/tarball-shipped.sha256" )
        or diag "A release that changes $where{$name} must regenerate the list: perl tools/gen-tarball-shipped.pl --out installers/hestia/tarball-shipped.sha256";
}

open my $in, '<', "$root/debian/lazysite-hestia.install" or die "debian/lazysite-hestia.install: $!";
my $install = do { local $/; <$in> };
close $in;
like( $install, qr{^installers/hestia/tarball-shipped\.sha256\s+usr/share/lazysite-hestia\s*$}m, 'the list ships in lazysite-hestia' );

done_testing();

#!/usr/bin/perl
#
# n960 / SM1540 step 3 (ruling 358): THE DEB'S ROLLOUT DOES WHAT THE UPDATER DOES, THE FINDINGS.
#
# What the rollout collects while it runs and reports at the end - the captured run of one
# command, the findings it keeps, the sort of them into the deploy's findings and each site's
# standing check warnings, the report, the record of the last rollout each site keeps, the repair's
# settling of a site, the front end's exposure and its rebuild - run here as the shell function of
# lazysite-hestia-update-all.sh and the Perl sub of the same name in lazysite-hestia-domain against
# one fixture (t/lib/DeployParity.pm, `rollout => 1`): the same files, calls, lines, status and
# globals for each branch the function has.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Path ();
use DeployParity qw(spit slurp says captured);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new( rollout => 1 );
my $ME = scalar getpwuid($>);

# The findings file the functions collect into, in the fixture (the harness removes the one the
# script makes for itself).
sub ff { return $fx->path('findings.tsv') }

# A command that ends with a status: the shell's own, and the Perl expression that exits the same
# way.
sub status_cmd {
    my ( $sh, $pl ) = @_;
    return ( shell => $sh, perl => "exit( $pl )" );
}

sub vhost_dir { my $s = shift; return $s->path('home/siteuser/conf/web/example.test') }
my $HEAD = "# lazysite rollout record: the check findings seen at the last rollout (SM1457)\n";

subtest 'as_owner: a command as the site\'s own user' => sub {
    my $r = $fx->parity( 'another user: sudo -n -u USER', status_cmd( q{as_owner siteuser sh -c 'echo hi; exit 0'}, q{main::as_owner('siteuser', 'sh', '-c', 'echo hi; exit 0')} ) );
    is( $r->{perl}{out}, "hi\n", 'it ran' );
    like( $r->{perl}{calls}, qr/^sudo -n -u siteuser sh -c echo hi; exit 0\n\z/, 'through sudo, without a password prompt' );
    $r = $fx->parity( 'its status is the command\'s', status_cmd( q{as_owner siteuser sh -c 'exit 3'}, q{main::as_owner('siteuser', 'sh', '-c', 'exit 3')} ) );
    is( $r->{perl}{rc}, 3, 'three' );
    $r = $fx->parity( 'the user it already is: no sudo', status_cmd( qq{as_owner '$ME' sh -c 'echo me'}, qq{main::as_owner('$ME', 'sh', '-c', 'echo me')} ) );
    is( $r->{perl}{out},   "me\n", 'it ran' );
    is( $r->{perl}{calls}, '',     'and nothing called sudo' );
    $r = $fx->parity( 'a command that is not there', status_cmd( q{as_owner siteuser no-such-command-here}, q{main::as_owner('siteuser', 'no-such-command-here')} ) );
    is( $r->{perl}{rc}, 127, 'is 127, as a shell sees it' );
};
done_testing();

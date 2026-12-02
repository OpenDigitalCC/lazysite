#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE DEB'S DEPLOY DOES WHAT THE SCRIPT DOES, STEP BY STEP.
#
# `lazysite-hestia-domain deploy` is a port of installers/hestia/lazysite-hestia-deploy.sh.
# Each shell function that is not part of the FastCGI pool (that is t/tools/872 and after) is
# run here, with the Perl sub of the same name, against one fixture (t/lib/DeployParity.pm):
# the files left, the host commands called and their order, stdout, stderr, the exit status
# and the globals set must be the same, for each branch the function has. Where the deb must
# differ the test says so in a named, declared difference.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new;

# A function that answers on stdout is a Perl sub that returns the value.
sub says { my ( $fn, @a ) = @_; return ( fn => $fn, args => \@a, shell => "$fn " . join( ' ', map {"'$_'"} @a ), perl => "print main::$fn(" . join( ', ', map {"'$_'"} @a ) . "), qq(\\n); 1" ) }

subtest 'lazysite_dir: the engine tree is <docroot>-lazysite once moved out, <docroot>/lazysite before' => sub {
    my $doc = $fx->doc;
    my $r = $fx->parity( 'a site whose engine tree is inside the docroot', says( 'lazysite_dir', $doc ) );
    is( $r->{perl}{out}, "$doc/lazysite\n", 'it says <docroot>/lazysite' );

    $r = $fx->parity( 'a site whose engine tree has moved out of it (SM293)', says( 'lazysite_dir', $doc ),
        setup => sub { spit( "$doc-lazysite/lazysite.conf", "x\n" ) } );
    is( $r->{perl}{out}, "$doc-lazysite\n", 'it says <docroot>-lazysite' );

    $r = $fx->parity( 'trailing slashes are dropped first', says( 'lazysite_dir', "$doc///" ),
        setup => sub { spit( "$doc-lazysite/lazysite.conf", "x\n" ) } );
    is( $r->{perl}{out}, "$doc-lazysite\n", 'and the moved tree is still found' );
    $r = $fx->parity( 'a trailing slash on a site that has not moved', says( 'lazysite_dir', "$doc/" ) );
    is( $r->{perl}{out}, "$doc/lazysite\n", 'gives no double slash' );
};

subtest 'check_hestia_user: a name Hestia does not hold is refused, exit 2, before anything is touched' => sub {
    my $r = $fx->parity( 'a Hestia user', fn => 'check_hestia_user' );
    is( $r->{perl}{rc}, 0, 'passes' );
    is( $r->{perl}{calls}, "v-list-user siteuser\n", 'having asked Hestia, and only that' );
    is( $r->{perl}{out} . $r->{perl}{err}, '', 'silently (the answer is thrown away)' );

    $r = $fx->parity( 'a name Hestia refuses', fn => 'check_hestia_user', setup => sub { $_[0]->flag('refuse-v-list-user') } );
    is( $r->{perl}{rc}, 2, 'exit 2' );
    like( $r->{perl}{err}, qr{^lazysite-hestia-domain deploy: 'siteuser' is not a Hestia user \(\S+/bin/v-list-user refused it\)\n\z}, 'with the one line' );
    is( $r->{perl}{out}, '', 'and nothing on stdout' );
};

done_testing();

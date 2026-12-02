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

done_testing();

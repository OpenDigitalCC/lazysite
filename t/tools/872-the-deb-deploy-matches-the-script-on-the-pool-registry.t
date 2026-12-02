#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE DEB'S DEPLOY DOES WHAT THE SCRIPT DOES, THE POOL'S
# BOOKKEEPING FIRST.
#
# The FastCGI pool's small functions - where its registry entry, conf and socket are, which
# template Hestia records for the domain, the pool= key in the registry entry, the one-line
# notes - run here as the shell function and the Perl sub of the same name against one
# fixture (t/lib/DeployParity.pm), for each branch the function has: the same files, calls,
# lines, status and globals.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new;

# A shell function that answers on stdout is a Perl sub that returns the value (undef when the
# shell prints nothing).
sub says {
    my ( $fn, @a ) = @_;
    my $q = join( ' ', map {"'$_'"} @a );
    return ( shell => "$fn $q", perl => "my \$v = main::$fn($q); print qq(\$v\\n) if defined \$v; 1" );
}

subtest 'pool_registry, pool_conf, pool_sock: where the pool\'s files are' => sub {
    my $R = $fx->R;
    for my $c ( [ pool_registry => "$R/etc/lazysite/sites.d/example.test" ],
                [ pool_conf     => "$R/etc/lazysite/pools/example.test.conf" ],
                [ pool_sock     => "$R/run/example.test.sock" ] ) {
        my ( $fn, $want ) = @$c;
        my $r = $fx->parity( "$fn: from the environment", says($fn) );
        is( $r->{perl}{out}, "$want\n", "$fn is $want" );
    }
    my %dflt = ( pool_registry => '/etc/lazysite/sites.d/example.test', pool_conf => '/etc/lazysite/pools/example.test.conf', pool_sock => '/run/lazysite/example.test.sock' );
    my %env  = ( pool_registry => 'LAZYSITE_REGISTRY_DIR', pool_conf => 'LAZYSITE_POOLS_DIR', pool_sock => 'LAZYSITE_RUN_DIR' );
    for my $fn ( sort keys %dflt ) {
        my $r = $fx->parity( "$fn: the default when the knob is not set", says($fn), unset_env => [ $env{$fn} ] );
        is( $r->{perl}{out}, "$dflt{$fn}\n", "$fn is $dflt{$fn}" );
    }
    my $r = $fx->parity( 'an empty knob is not set (${VAR:-default})', says('pool_sock'), env => { LAZYSITE_RUN_DIR => '' } );
    is( $r->{perl}{out}, "/run/lazysite/example.test.sock\n", 'the default' );
};

done_testing();

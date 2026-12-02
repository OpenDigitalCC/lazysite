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

subtest 'domain_web_tpl: the template Hestia records for the domain' => sub {
    my $wc = 'hestia/data/users/siteuser/web.conf';
    my $with = sub {
        my $text = shift;
        return ( setup => sub { spit( $_[0]->path($wc), $text ) } );
    };

    my $r = $fx->parity( 'the domain\'s line', says('domain_web_tpl'), fixture => { tpl => 'lazysite-fcgi' } );
    is( $r->{perl}{out}, "lazysite-fcgi\n", 'its TPL=' );

    $r = $fx->parity( 'the right domain among several', says('domain_web_tpl'),
        $with->("DOMAIN='other.test' IP='1' TPL='default'\nDOMAIN='example.test' IP='1' TPL='lazysite-cgi' PROXY_TPL='x'\nDOMAIN='example.test' IP='1' TPL='second'\n") );
    is( $r->{perl}{out}, "lazysite-cgi\n", 'the first line for it, not the other domain\'s' );

    $r = $fx->parity( 'a domain whose name starts with this one\'s', says('domain_web_tpl'),
        $with->("DOMAIN='example.test.other' IP='1' TPL='nope'\n") );
    is( $r->{perl}{out}, '', 'is not it (the quote and the space end the name)' );

    $r = $fx->parity( 'no web.conf', says('domain_web_tpl'), setup => sub { unlink $_[0]->path($wc) or die } );
    is( $r->{perl}{out} . $r->{perl}{rc}, '0', 'nothing printed, success' );

    $r = $fx->parity( 'the domain has no line', says('domain_web_tpl'), $with->("DOMAIN='other.test' IP='1' TPL='x'\n") );
    is( $r->{perl}{out}, '', 'nothing printed' );

    $r = $fx->parity( 'a line with no TPL=', says('domain_web_tpl'), $with->("DOMAIN='example.test' IP='1' PROXY_TPL='x'\nDOMAIN='example.test' TPL='later'\n") );
    is( $r->{perl}{out}, '', 'ends the search with nothing (the shell returns at that line)' );

    $r = $fx->parity( 'an empty TPL', says('domain_web_tpl'), $with->("DOMAIN='example.test' TPL='' PROXY_TPL='x'\n") );
    is( $r->{perl}{out}, "\n", 'is a printed empty line' );

    $r = $fx->parity( 'a last line with no newline is not read', says('domain_web_tpl'), $with->("DOMAIN='example.test' IP='1' TPL='lazysite-fcgi'") );
    is( $r->{perl}{out}, '', 'as the shell\'s read loop leaves it' );

    $r = $fx->parity( 'the users directory from LAZYSITE_HESTIA_USERS, else under HESTIA', says('domain_web_tpl'),
        env => { LAZYSITE_HESTIA_USERS => '' }, fixture => { tpl => 'lazysite-app' } );
    is( $r->{perl}{out}, "lazysite-app\n", 'with the knob empty it is $HESTIA/data/users' );
};

done_testing();

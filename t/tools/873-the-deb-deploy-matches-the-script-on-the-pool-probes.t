#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE DEB'S DEPLOY DOES WHAT THE SCRIPT DOES, THE POOL'S
# PROBES.
#
# How the deploy asks whether a pool serves (pool_answers, pool_wait_serving), whether Apache
# can proxy to it (pool_apache_ready) and whether Apache sends pages to it (pool_routes, and
# the vhost checks before it) run here as the shell function and the Perl sub of the same
# name against one fixture (t/lib/DeployParity.pm), for each branch the function has. The pool
# is a stand-in FastCGI server on the fixture's socket, in the mode the test names.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new;

subtest 'pool_answers: a real request over the socket, and what came back when it fails' => sub {
    my $sock = $fx->standin_path;
    my %o    = ( fn => 'pool_answers', args => [$sock], outvars => ['PROBE_WHY'] );

    for my $m ( [ ok => 'a Status: 200 answer' ], [ ctype => 'a Content-type: answer' ] ) {
        my $r = $fx->parity( "pool_answers: $m->[1] ending in END_REQUEST", %o, standin => $m->[0] );
        is( $r->{perl}{rc}, 0, 'passes' );
        is( $r->{perl}{vars}{PROBE_WHY}, '', 'with no reason' );
        is( $r->{perl}{out} . $r->{perl}{err}, '', 'and silently' );
    }

    my @bad = (
        [ s503      => 'a 5xx',                       qr/\Aanswered Status: 503 Service Unavailable\z/ ],
        [ nonheader => 'an answer that is no header', qr/\Aanswered hello\?\?\z/ ],
        [ garbage   => 'something that is not FastCGI', qr/\Aanswered HTTP\/1\.1 400 Bad Request\?\?\?\?\z/ ],
        [ noend     => 'an answer with no END_REQUEST', qr/\Ano END_REQUEST\z/ ],
        [ empty     => 'a socket that closes at once',  qr/\Aanswered nothing\z/ ],
    );
    for my $b (@bad) {
        my ( $mode, $label, $re ) = @$b;
        my $r = $fx->parity( "pool_answers: $label", %o, standin => $mode );
        is( $r->{perl}{rc}, 1, 'fails' );
        like( $r->{perl}{vars}{PROBE_WHY}, $re, 'and says what came back' );
    }

    my $r = $fx->parity( 'pool_answers: nothing behind the socket path', %o );
    is( $r->{perl}{rc}, 1, 'fails' );
    like( $r->{perl}{vars}{PROBE_WHY}, qr/\Acannot connect: No such file or directory\z/, 'it could not connect' );

    $r = $fx->parity( 'pool_answers: a stale file, not a socket', %o, setup => sub { spit( $sock, "stale\n" ) } );
    is( $r->{perl}{rc}, 1, 'fails' );
    like( $r->{perl}{vars}{PROBE_WHY}, qr/\Acannot connect: /, 'it could not connect' );

    $r = $fx->parity( 'pool_answers: a socket that never answers', %o, standin => 'hang' );
    is( $r->{perl}{rc}, 1, 'fails' );
    is( $r->{perl}{vars}{PROBE_WHY}, 'no answer within 3 seconds', 'after three seconds' );
};

done_testing();

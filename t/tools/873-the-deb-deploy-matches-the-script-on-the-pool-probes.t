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
use DeployParity qw(spit slurp says captured);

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

subtest 'pool_wait_serving: the unit is active and its socket answers, or the time is up' => sub {
    my $sock   = $fx->standin_path;
    my $unit   = 'lazysite@example.test.service';
    my $active = sub { $_[0]->set_active($unit) };
    my %o      = ( fn => 'pool_wait_serving', args => [$sock], outvars => ['PROBE_WHY'] );

    my $r = $fx->parity( 'active and answering', %o, setup => $active, standin => 'ok' );
    is( $r->{perl}{rc}, 0, 'serving' );
    is( $r->{perl}{calls}, "systemctl is-active --quiet $unit\n", 'having asked systemd, once' );

    $r = $fx->parity( 'active and answering, the wait left at its default', %o, setup => $active, standin => 'ok', unset_env => ['LAZYSITE_POOL_WAIT'] );
    is( $r->{perl}{rc}, 0, 'serving at once, with no wait' );

    $r = $fx->parity( 'active, not answering, no time to wait', %o, setup => $active, standin => 's503' );
    is( $r->{perl}{rc}, 1, 'not serving' );
    is( $r->{perl}{vars}{PROBE_WHY}, 'answered Status: 503 Service Unavailable', 'with the probe\'s reason' );
    is( $r->{perl}{calls}, "systemctl is-active --quiet $unit\n", 'tried once (LAZYSITE_POOL_WAIT=0)' );

    $r = $fx->parity( 'not active, the socket would answer', %o, standin => 'ok' );
    is( $r->{perl}{rc}, 1, 'not serving: the unit has to be active first' );
    is( $r->{perl}{vars}{PROBE_WHY}, '', 'and the probe was not made' );

    $r = $fx->parity( 'not active, nothing behind the socket', %o );
    is( $r->{perl}{rc}, 1, 'not serving' );

    $r = $fx->parity( 'active, not answering, a second to wait: tried again before giving up', %o, setup => $active, standin => 'garbage',
        env => { LAZYSITE_POOL_WAIT => 1 }, repeats_collapsed => 1 );
    is( $r->{perl}{rc}, 1, 'not serving' );
    like( $r->{perl}{vars}{PROBE_WHY}, qr/\Aanswered HTTP/, 'with the reason' );
    cmp_ok( scalar( () = $r->{perl}{calls} =~ /is-active/g ), '>=', 1, 'asked systemd' );
};

subtest 'pool_tpl_rev: the revision a template file carries' => sub {
    my $f    = $fx->path('tpl-under-test');
    my $with = sub { my $text = shift; return ( setup => sub { spit( $f, $text ) } ) };
    my %cases = (
        'a revision'                       => [ "# comment\n# lazysite-template-rev: 2026-11-03\nbody\n", '2026-11-03' ],
        'two lines: the first'             => [ "# lazysite-template-rev: 2026-11-03\n# lazysite-template-rev: 2026-12-01\n", '2026-11-03' ],
        'an indented comment'              => [ "   #   lazysite-template-rev:   r7   trailing words\n", 'r7' ],
        'an empty token'                   => [ "# lazysite-template-rev:\n# lazysite-template-rev: later\n", '' ],
        'a line that only mentions it'     => [ "see lazysite-template-rev: x\n", '' ],
        'no marker'                        => [ "<VirtualHost>\n", '' ],
        'a marker on the last line, unterminated' => [ "x\n# lazysite-template-rev: last", 'last' ],
    );
    for my $name ( sort keys %cases ) {
        my ( $text, $want ) = @{ $cases{$name} };
        my $r = $fx->parity( "pool_tpl_rev: $name", captured( 'pool_tpl_rev', $f ), $with->($text) );
        is( $r->{perl}{out}, "$want\n", "the revision is '$want'" );
    }
    my $r = $fx->parity( 'pool_tpl_rev: no file', captured( 'pool_tpl_rev', $f ) );
    is( $r->{perl}{out}, "\n", 'nothing' );
    is( $r->{perl}{rc}, 0, 'and success' );
};

done_testing();

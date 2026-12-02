#!/usr/bin/perl
#
# n960 / SM1540 step 3 (ruling 358): THE DEB'S ROLLOUT DOES WHAT THE UPDATER DOES, THE REPORT.
#
# The check column, the two tables' lines, the hint after a rebuild, and the grouping of
# findings (one record per distinct message, with the sites it affects) run here as the shell
# function of lazysite-hestia-update-all.sh and the Perl sub of the same name in
# lazysite-hestia-domain against one fixture (t/lib/DeployParity.pm, `rollout => 1`): the same
# files, calls, lines, status and globals for each branch the function has.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Path ();
use DeployParity qw(spit slurp says captured);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new( rollout => 1 );

subtest 'check_verdict: what `lazysite check` says of one site, as the CHECK column' => sub {
    my $cli = sub {
        my ( $text, %o ) = @_;
        return ( setup => sub { $_[0]->cli_stub( check => $text, %o ) } );
    };
    my $ask = sub { return says( 'check_verdict', 'example.test' ) };
    my @c   = (
        [ 'clean',                       "...\n64 ok, 0 warning(s), 0 failure(s)\n",                  'clean' ],
        [ 'warnings',                    "10 ok, 3 warning(s), 0 failure(s)\n",                       '3 warn' ],
        [ 'failures and warnings',       "5 ok, 2 warning(s), 1 failure(s)\n",                        '1 FAIL, 2 warn' ],
        [ 'failures, no warnings',       "5 ok, 0 warning(s), 2 failure(s)\n",                        '2 FAIL, 0 warn' ],
        [ 'no summary line',             "nothing useful\n",                                          '?' ],
        [ 'no output',                   '',                                                          '?' ],
        [ 'the last of two summaries',   "1 ok, 9 warning(s), 9 failure(s)\n2 ok, 0 warning(s), 0 failure(s)\n", 'clean' ],
        [ 'text after the counts',       "7 ok, 1 warning(s), 0 failure(s) (3 skipped)\n",            '1 warn' ],
        [ 'a summary that is not at the start of a line', "  7 ok, 1 warning(s), 0 failure(s)\n",     '?' ],
        [ 'counts left empty',           " ok, 0 warning(s), 0 failure(s)\n",                         ' FAIL, 0 warn' ],
    );
    for my $c (@c) {
        my ( $what, $text, $want ) = @$c;
        my $r = $fx->parity( "check_verdict: $what", $ask->(), $cli->($text) );
        is( $r->{perl}{out}, "$want\n", "$what: '$want'" );
    }
    my $r = $fx->parity( 'a check that fails still has its summary read', $ask->(), $cli->( "4 ok, 0 warning(s), 1 failure(s)\n", rc => 1 ) );
    is( $r->{perl}{out}, "1 FAIL, 0 warn\n", 'read' );
    $r = $fx->parity( 'the summary on stderr is read too (2>&1)', $ask->(), $cli->( '', err => "4 ok, 0 warning(s), 0 failure(s)\n" ) );
    is( $r->{perl}{out}, "clean\n", 'clean' );
    $r = $fx->parity( 'the call is `perl LZS check --domain D`', $ask->(), $cli->("1 ok, 0 warning(s), 0 failure(s)\n") );
    like( $r->{perl}{calls}, qr/^perl \S+\/lazysite-cli\.pl check --domain example\.test\n\z/, 'logged once' );
    $r = $fx->parity( 'another site\'s script does not answer for this one', $ask->(),
        setup => sub { $_[0]->cli_stub( check => "9 ok, 9 warning(s), 9 failure(s)\n", domain => 'other.test' ); $_[0]->cli_stub( check => "1 ok, 0 warning(s), 0 failure(s)\n", domain => 'example.test' ) } );
    is( $r->{perl}{out}, "clean\n", 'this one\'s' );
};

subtest 'table_head: the header of the candidates table' => sub {
    my $r = $fx->parity( 'table_head', fn => 'table_head' );
    is( $r->{perl}{out}, sprintf( "  %-42s %-12s %-9s %-9s %-8s %-8s %s\n", qw(DOMAIN USER VERSION CHANNEL ENGINE VHOST SCOPE) ), 'the header' );
};

subtest 'table_row: a candidate\'s row' => sub {
    my $r = $fx->parity( 'table_row', fn => 'table_row', args => [ 'example.test', 'siteuser', '0.17.11', 'edge', 'inside', 'current', 'in scope' ] );
    is( $r->{perl}{out}, sprintf( "  %-42s %-12s %-9s %-9s %-8s %-8s %s\n", 'example.test', 'siteuser', '0.17.11', 'edge', 'inside', 'current', 'in scope' ), 'a row' );
    $r = $fx->parity( 'table_row: a long domain is not cut', fn => 'table_row', args => [ 'a-very-long-domain-name-that-is-longer-than-the-column.example.test', 'u', '1', 'c', 'e', 'v', 's' ] );
    like( $r->{perl}{out}, qr/^  a-very-long-domain-name-that-is-longer-than-the-column\.example\.test u /, 'the column stretches' );
    $r = $fx->parity( 'table_row: a percent sign in a field is text', fn => 'table_row', args => [ '100%', '%s', '-', '-', '-', '-', '%d done' ] );
    like( $r->{perl}{out}, qr/100%.*%s.*%d done\n\z/, 'it is printed, not read as a format' );
};

subtest 'sum_head: the header of the summary table' => sub {
    my $r = $fx->parity( 'sum_head', fn => 'sum_head' );
    is( $r->{perl}{out}, sprintf( "  %-42s %-9s %-9s %-16s %-8s %s\n", qw(DOMAIN FROM TO CHECK VHOST RESULT) ), 'the header' );
};

subtest 'sum_row: a site\'s row of the summary' => sub {
    my $r = $fx->parity( 'sum_row', fn => 'sum_row', args => [ 'example.test', '0.17.11', '0.17.12', '1 FAIL, 2 warn', 'current', 'FAILED (status 6)' ] );
    is( $r->{perl}{out}, sprintf( "  %-42s %-9s %-9s %-16s %-8s %s\n", 'example.test', '0.17.11', '0.17.12', '1 FAIL, 2 warn', 'current', 'FAILED (status 6)' ), 'a row' );
    $r = $fx->parity( 'sum_row: a percent sign in a field is text', fn => 'sum_row', args => [ '100%', '-', '-', '-', '-', '%s done' ] );
    like( $r->{perl}{out}, qr/100%.*%s done\n\z/, 'it is printed, not read as a format' );
};

subtest 'rebuild_hint: the line that sends an operator to a rebuild names the repair after it' => sub {
    my $r = $fx->parity( 'the CLI on PATH', says( 'rebuild_hint', '    rebuild them: --rebuild, or for each' ), fixture => { lazysite => 1 } );
    is( $r->{perl}{out}, "    rebuild them: --rebuild, or for each: v-rebuild-web-domain USER DOMAIN, then lazysite repair --domain DOMAIN (a rebuild resets the docroot permissions, SM270)\n", 'lazysite' );
    $r = $fx->parity( 'the CLI by path', says( 'rebuild_hint', 'lead' ), vars => { LZS => '/rel/tools/lazysite-cli.pl' } );
    like( $r->{perl}{out}, qr/^lead: v-rebuild-web-domain USER DOMAIN, then perl \/rel\/tools\/lazysite-cli\.pl repair --domain DOMAIN /, 'perl and the path' );
};
done_testing();

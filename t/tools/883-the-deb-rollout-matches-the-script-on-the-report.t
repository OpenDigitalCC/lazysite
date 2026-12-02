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

# group_findings reads label<TAB>message lines on stdin.
sub gf {
    my ( $lines, %o ) = @_;
    my $in = $fx->path('gf.in');
    return (
        shell => "group_findings < '$in'",
        perl  => "open my \$fh, '<', '$in' or die; main::group_findings(\$fh); 1",
        setup => sub { spit( $_[0]->path('gf.in'), join( '', map {"$_\n"} @$lines ) ) },
        vars  => { FINDINGS_FULL => $fx->path('full.txt'), %{ $o{vars} // {} } },
    );
}

subtest 'group_findings: one record per distinct message, with the sites it affects' => sub {
    my $r = $fx->parity( 'the same message on two sites', gf( [ "a.test\t[ warn ] the same words", "b.test\t[ warn ] the same words" ] ) );
    is( $r->{perl}{out}, "  [2] [ warn ] the same words\n      sites: a.test, b.test\n", 'one record, both sites' );
    $r = $fx->parity( 'a site counted once however many phases say it', gf( [ "repair a.test\t[ warn ] w", "probe a.test\t[ warn ] w", "repair a.test\t[ warn ] w", "b.test\t[ warn ] other" ] ) );
    is( $r->{perl}{out}, "  [1] [ warn ] other\n      sites: b.test\n  [1] [ warn ] w\n      sites: a.test\n", 'sorted by message, the phase dropped' );
    $r = $fx->parity( 'a log timestamp is dropped', gf( [ "a.test\t[2026-10-22 10:00:01] [ERROR] something failed", "b.test\t[2026-10-22 10:00:09] [ERROR] something failed" ] ) );
    is( $r->{perl}{out}, "  [2] [ERROR] something failed\n      sites: a.test, b.test\n", 'one message' );
    $r = $fx->parity( 'the order of a listed set is not part of the message', gf( [ "a.test\tprobe: .pdf, .txt served", "b.test\tprobe: .txt, .pdf served" ] ) );
    like( $r->{perl}{out}, qr/^  \[2\] probe: \.pdf, \.txt served\n      sites: a\.test, b\.test\n/, 'one message, sorted' );
    $r = $fx->parity( 'lines with no tab or no message are skipped', gf( [ 'no tab here', "a.test\t", "b.test\t[ warn ] kept" ] ) );
    is( $r->{perl}{out}, "  [1] [ warn ] kept\n      sites: b.test\n", 'only the last' );
    $r = $fx->parity( 'a URL is not a path', gf( [ "a.test\t[ warn ] fetch https://a.test/x failed", "b.test\t[ warn ] fetch https://b.test/x failed" ] ) );
    like( $r->{perl}{out}, qr/\[1\] \[ warn \] fetch https:\/\/a\.test\/x failed\n      sites: a\.test\n  \[1\] \[ warn \] fetch https:\/\/b\.test\/x failed/, 'two messages' );
    $r = $fx->parity( 'no input', gf( [] ) );
    is( $r->{perl}{out}, '', 'no output' );
};

subtest 'group_findings: numbers in a count clause, and paths, are not part of the message' => sub {
    my $r = $fx->parity( 'the same message with different counts', gf( [ "a.test\tcheck: 64 ok, 4 warning(s), 0 failure(s)", "b.test\tcheck: 70 ok, 2 warning(s), 1 failure(s)" ] ) );
    like( $r->{perl}{out}, qr/^  \[2\] check: N ok, N warning\(s\), N failure\(s\)\n      sites: a\.test, b\.test\n      the numbers \(N, in order\), by site: a\.test 64\/4\/0; b\.test 70\/2\/1\n/, 'one line, the numbers by site' );
    $r = $fx->parity( 'the same count twice is one message', gf( [ "a.test\tcheck: 64 ok, 4 warning(s), 0 failure(s)", "b.test\tcheck: 64 ok, 4 warning(s), 0 failure(s)" ] ) );
    like( $r->{perl}{out}, qr/^  \[2\] check: 64 ok, 4 warning\(s\), 0 failure\(s\)\n      sites: a\.test, b\.test\n/, 'as it was' );
    my @many = map { "sumaya.fund\tWARNING: both trees held 'docs/$_.md': moved to /h/sumaya/public_html-lazysite/displaced/docs/$_.md, where it can be recovered" } 1 .. 5;
    $r = $fx->parity( 'many per-file lines are one finding, the full list kept', gf( [ @many, "other.test\tWARNING: both trees held 'docs/x.md': moved to /h/other/public_html-lazysite/displaced/docs/x.md, where it can be recovered" ] ) );
    like( $r->{perl}{out}, qr/^  \[2\] WARNING: both trees held '<path>': moved to <path>, where it can be recovered\n      6 instance\(s\); the paths named are under:\n        other\.test: docs\/x\.md \| \S+\n        sumaya\.fund: docs\/ \| /, 'a count, and where each site\'s paths are' );
    like( $r->{perl}{out}, qr/\n      e\.g\. docs\/x\.md, docs\/1\.md, docs\/2\.md\n      full list: \S+\/full\.txt\n      sites: other\.test, sumaya\.fund\n/, 'three examples, the full list, the sites' );
    like( $r->{perl}{files}{'full.txt'} // '', qr/\Afile 06\d\d\n== /, 'the full list was written' );
    $r = $fx->parity( 'no full-list file is named: the group prints without it', gf( [ @many[ 0, 1 ] ], vars => { FINDINGS_FULL => '' } ) );
    unlike( $r->{perl}{out}, qr/full list:/, 'no such line' );
    like( $r->{perl}{out}, qr/2 instance\(s\)/, 'still one finding' );
    $r = $fx->parity( 'one path in a message: it is the message', gf( [ "a.test\tNOT MOVED: '/members/x.pdf' the rule is stored", "b.test\tNOT MOVED: '/members/y.pdf' the rule is stored" ] ) );
    like( $r->{perl}{out}, qr/\[2\] NOT MOVED: '<path>' the rule is stored\n      2 instance\(s\)/, 'folded, two instances' );
};
done_testing();

#!/usr/bin/perl
# n851 (SM1445 R4): `lazysite check` names every bad-URL built-in a site has switched off
# (a WARN: the blocker is weaker by exactly that, and a decision should be visible), and
# an item that names no built-in is a FAIL with the remedy (it switches nothing off; the
# engine does not guess). Silent when the key is not set. Read as the engine reads it:
# the last line wins.
#
# Sabotage: remove report_bad_url_blocker() from run_checks and every subtest that expects
# a line fails; the old check had no such line.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

my $script = repo_root() . '/tools/lazysite-check.pl';
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $script ) unless -f $script;

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

sub check {
    my ($conf) = @_;
    my $d = site_tempdir();
    make_path("$d/lazysite");
    spit( "$d/lazysite/lazysite.conf", "site_name: T\n$conf" );
    my $out = qx($^X \Q$script\E --docroot \Q$d\E 2>&1);
    return join "\n", grep { /bad-URL|bad_url_builtin_off|use one of the names|intended when the site serves/ } split /\n/, $out;
}

my $none = check('');
is( $none, '', 'no key: the check says nothing about the blocker' );

my $off = check("bad_url_builtin_off: console/, .php\n");
like( $off, qr/\[ warn \] the bad-URL blocker has built-in probe paths SWITCHED OFF for this site: console\/, \.php /,
    'a switched-off built-in is named (a warning), in the built-in order' ) or diag($off);
unlike( $off, qr/\[ FAIL \]/, 'and it is not a failure' );

my $bad = check("bad_url_builtin_off: console/, consol/\n");
like( $bad, qr/\[ FAIL \] lazysite\.conf bad_url_builtin_off names no built-in probe path: consol\//,
    'a name that is not a built-in is a failure, named' ) or diag($bad);
like( $bad, qr/switches nothing off; the blocker still counts it/, 'and it says what happens' );
like( $bad, qr/use one of the names .* console\/ /, 'and the remedy lists the names' );
like( $bad, qr/SWITCHED OFF for this site: console\//, 'the good name beside it is still named' );

my $last = check("bad_url_builtin_off: console/\nbad_url_builtin_off:\n");
is( $last, '', 'the last line wins: an empty last line switches nothing off, and nothing is said' );

done_testing;

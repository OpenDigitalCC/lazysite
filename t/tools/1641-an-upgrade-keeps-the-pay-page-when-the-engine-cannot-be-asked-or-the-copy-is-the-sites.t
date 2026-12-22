#!/usr/bin/perl
# SM1590: THE PAY PAGE STAYS SERVED ACROSS THE UPGRADE THAT MOVES IT INTO THE PAYMENTS EXTENSION: THE COPY
# IS KEPT WHEN THE ENGINE CANNOT BE ASKED, WHEN A POOL HOLDS THE OLD ENGINE AND WHEN IT IS THE SITE'S OWN;
# PAYMENTS OFF, IT GOES.
#
# Part of t/tools/998's scenarios (see its header for the change, and t/lib/PayPageUpgrade.pm for the rig:
# a reinstall of this tree over a site made as the last release left it, with a probe that asks /pay at
# every process the install starts). One file held them all until it ran past the 900 s per-file limit on
# the build machine.
#
#   * payments on, the processor cannot be run for the question: the copy stays
#   * payments on, a pool running for the site from before the engine was installed: the copy stays
#     (the pool holds the old engine); a pool started after it: the question is asked and the copy goes
#   * payments on, an edited pay.md, and one with no recorded state: kept, /pay answers at every step
#   * the dry run's words, payments on and off
#   * payments off: removed, as SM1587 decided (the site loses /pay and is told)
#
# Sabotage: the pool check removed turns the pool subtest red; a processor that cannot be asked counted
# as served turns the cannot-run subtest red.
# removed turns the failed-rebuild subtest red.
use strict;
use warnings;
use Test::More;
use File::Basename qw(dirname);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_manifest_guard);
use PayPageUpgrade qw(site lay_pay reinstall pay_now steps_ok pool_for);

# SM1590_ONLY=<regexp> runs only the subtests whose name matches (a sabotage run wants one guard's subtests)
{
    my $only = $ENV{SM1590_ONLY};
    my $real = \&Test::More::subtest;
    no warnings 'redefine';
    *subtest = sub {
        my ( $name, $code ) = @_;
        return pass("not run: $name") if defined $only && length $only && $name !~ /$only/;
        return $real->( $name, $code );
    };
}

my $MF_GUARD = repo_manifest_guard();

subtest 'payments on, the processor cannot be run for the question: the copy is kept' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    my ( $out, $rc ) = reinstall( $d, break_probe => 1 );
    chmod 0755, dirname($d) . '/cgi-bin/lazysite-processor.pl';
    ok( -f $f,                 'the copy is kept' );
    ok( !glob("$d/.pay.md.*"), 'nothing is left aside' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: the engine did not serve it from the extension with the copy moved aside \(the processor gave no output\)}, 'the output says the engine could not be asked' );
    ok( pay_now($d), '/pay answers (the copy serves it)' );
};

subtest 'payments on, a pool from before the engine was installed holds the old engine: the copy is kept' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    my ( $pools, $srv ) = pool_for( $d, 1_000_000_000 );
    my ( $out, $rc, $lines ) = reinstall( $d, pools_dir => $pools );
    steps_ok( $lines, 'pool' );
    ok( -f $f,       'the copy is kept' );
    ok( pay_now($d), '/pay still answers' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: a pool for this site is running with the engine it had before this upgrade}, 'the output says to restart the pool' );
    ok( !glob("$d/.pay.md.*"), 'nothing is left aside' );
};

subtest 'payments on, a pool started after the engine was installed: the engine is asked and the copy goes' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    my ( $pools, $srv ) = pool_for($d);
    my ( $out, $rc, $lines ) = reinstall( $d, pools_dir => $pools );
    steps_ok( $lines, 'restarted pool' );
    ok( !-e $f,      'the copy is removed' );
    ok( pay_now($d), 'and the extension answers /pay' );
    unlike( $out, qr/a pool for this site is running/, 'with no word of a pool' );
};

subtest 'payments on, an edited pay.md or one with no recorded state: kept, /pay answers at every step' => sub {
    for my $case ( [ edit => 'an edited pay.md' ], [ no_state => 'a pay.md with no recorded state' ] ) {
        my ( $opt, $what ) = @$case;
        my $d = site( on => 1 );
        my $f = lay_pay( $d, $opt => 1 );
        my ( $out, $rc, $lines ) = reinstall($d);
        steps_ok( $lines, $what );
        ok( -f $f,       "$what is kept" );
        ok( pay_now($d), "$what: /pay answers after" );
        unlike( $out, qr/MOVED PAGE/, "$what: and no moved-page line" );
    }
};

subtest 'payments off, the dry run says the copy is removed; payments on, only if the engine serves it' => sub {
    my $d = site();
    lay_pay($d);
    my ( $out, $rc ) = reinstall( $d, dry_run => 1 );
    like( $out, qr{pay\.md \(now the 'payments' extension's page: removed after the upgrade, as the extension is off}, 'off: removed' );
    my $e = site( on => 1 );
    lay_pay($e);
    ( $out, $rc ) = reinstall( $e, dry_run => 1 );
    like( $out, qr{pay\.md \(now the 'payments' extension's page: removed after the upgrade only if the engine serves it}, 'on: only if the engine serves it' );
};

subtest 'payments off: the unedited pay.md is removed and the site is told it loses /pay' => sub {
    my $d = site();
    my $f = lay_pay($d);
    my ( $out, $rc ) = reinstall($d);
    ok( !-e $f,       'removed, as SM1587 decided' );
    ok( !pay_now($d), 'and /pay answers nothing' );
    like( $out, qr{MOVED PAGE: /pay was a page of this site and is now the 'payments' extension's, which is off: /pay no longer answers}, 'and the output says so' );
};

done_testing;

#!/usr/bin/perl
# SM1590: THE PAY PAGE STAYS SERVED ACROSS THE UPGRADE THAT MOVES IT INTO THE PAYMENTS EXTENSION.
#
# SM1587 moved the pay page out of the starter into the payments extension, which serves it through
# the site_pages hook. The extension answers only from the hook index (lazysite/extensions.index.json),
# and the previous release's index has no site_pages entry for it: the index is rebuilt late in the
# install, after the installer's other steps. An upgrade that removed a site's unedited pay.md in its
# file step left /pay answering 404 from that moment until the rebuild. The installer now removes the
# copy after the rebuild, and only if the installed engine itself serves the page with the copy moved
# aside (finish_moved_pages, engine_serves_page): it runs the processor and asks.
#
# The scenarios are run as a reinstall of this tree over a site made as the last release left it: pay.md
# laid with its checksum in the install state, the extension's pages/ directory absent from the site, the
# hook index without the extension's site page. A probe, loaded into every perl process the install
# starts (PERL5OPT), asks the site's own processor for /pay at the start of that process and logs what
# it got. So /pay is asked at the start of the install, before the handler conversion, before the index
# is rebuilt and after: every step that starts a process.
#
#   * payments on, an unedited pay.md: /pay answers at every step, the copy is removed once the engine
#     serves the page, and /pay still answers after it
#   * payments on, the index rebuild fails: the copy stays, the upgrade says so, /pay answers at
#     every step, and a later upgrade that rebuilds it removes the copy
#   * payments on, payments_pay_page set to another path, and a faulty payments configuration (the
#     path function answers nothing): the copy stays and /pay stays served
#   * a run killed with the copy aside: the next upgrade puts it back first, a dry run only says so
#
# The scenarios from the processor that cannot be asked on (a pool running with the engine it had, an
# edited copy, a copy with no recorded state, the dry run, payments off) are in t/tools/1641, and those
# from a stale render on (the copy and its renders put aside while the engine is asked, a hung processor,
# a copy or render that cannot be put back, a pool holding an older engine) in t/tools/1640;
# the rig the three files use is t/lib/PayPageUpgrade.pm. One file held them all until it ran past the
# 900 s per-file limit on the build machine: each scenario provisions a site and runs a full reinstall,
# and the file holds the manifest guard (TestHelper::repo_manifest_guard) throughout, so another file
# that holds it can keep it waiting.
#
# Sabotage: the copy left in place while the engine is asked (the page served by the copy itself) turns
# the other-path and faulty-configuration subtests red; the status check removed turns the failed-rebuild
# subtest red.
# removed turns the failed-rebuild subtest red.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_manifest_guard);
use PayPageUpgrade qw(site lay_pay reinstall pay_now steps_ok lay_renders);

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

subtest 'payments on, an unedited pay.md: /pay answers at every step, the copy goes once the engine serves the page' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    ok( pay_now($d), 'before: the site\'s own copy answers /pay' );
    my ( $out, $rc, $lines ) = reinstall($d);
    cmp_ok( $rc, '!=', 1, 'reinstalled (exit 4 is the health check of a bare test site)' ) or diag $out;
    steps_ok( $lines, 'upgrade' );
    ok( !-e $f,                'the unedited pay.md is removed' );
    ok( !glob("$d/.pay.md.*"), 'and nothing is left aside' );
    ok( pay_now($d),           'after: the extension answers /pay' );
    like( $out, qr{MOVED PAGE: /pay was a page of this site and is now the 'payments' extension's, which is on: the engine served it from the extension}, 'and the output says so' );
};

subtest 'payments on, the index rebuild fails: the copy stays, the upgrade says so, a later upgrade removes it' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    my ( $out, $rc, $lines ) = reinstall( $d, fail_index => 1 );
    steps_ok( $lines, 'failed rebuild' );
    ok( -f $f, 'the copy is kept: the engine does not serve the extension\'s page' );
    ok( pay_now($d), '/pay still answers' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: the engine did not serve it from the extension.*stays on every upgrade until it does}s, 'the output says it is kept, until the engine serves the page' );
    unlike( $out, qr/which is on: the engine served it/, 'and does not say the extension serves it' );
    ( $out, $rc, $lines ) = reinstall($d);
    steps_ok( $lines, 'next upgrade' );
    ok( !-e $f,      'the next upgrade removes the copy' );
    ok( pay_now($d), 'and the extension answers /pay' );
};

# The engine decides, so what the engine refuses leaves the copy: a path function that answers another path
# or nothing, which no reading of the index can see.
for my $case (
    [ 'payments_pay_page is set to another path', "payments_pay_page: /shop/pay\n" ],
    [ 'the payments configuration is faulty (pay_path answers nothing)', "payments_order_reference: SO1\n" ],
    )
{
    my ( $what, $conf ) = @$case;
    subtest "payments on, $what: the copy is kept and /pay stays served" => sub {
        my $d = site( on => 1, payconf => $conf );
        my $f = lay_pay($d);
        my ( $out, $rc, $lines ) = reinstall($d);
        steps_ok( $lines, $what );
        ok( -f $f,       'the copy is kept: the extension does not answer /pay' );
        ok( pay_now($d), '/pay still answers' );
        like( $out, qr{MOVED PAGE: /pay is kept in place: the engine did not serve it from the extension}, 'the output says it is kept' );
        unlike( $out, qr/which is on: the engine served it/, 'and does not say the extension serves it' );
        ok( !glob("$d/.pay.md.*"), 'nothing is left aside' );
    };
}

subtest 'a run killed with the copy aside: the next upgrade puts it back first, and a dry run only says so' => sub {
    for my $case ( [ 'the engine serves the page', undef ], [ 'the engine does not', "payments_pay_page: /shop/pay\n" ] ) {
        my ( $what, $payconf ) = @$case;
        my $d = site( on => 1, payconf => $payconf );
        my $f = lay_pay($d);
        lay_renders($d);
        my $aside = "$d/.pay.md.sm1590-aside";
        rename $f,            $aside                      or die "$f: $!";
        rename "$d/pay.html", "$d/.pay.html.sm1590-aside" or die $!;
        my ( $out, $rc ) = reinstall( $d, dry_run => 1 );
        like( $out, qr{would put back: \S*/pay\.md}, "$what: a dry run says it would put the copy back" );
        ok( -e $aside && !-e $f, "$what: ...and puts nothing back" );
        ( $out, $rc ) = reinstall($d);
        like( $out, qr{restored:\s+\S*/pay\.md}, "$what: the upgrade says it put the copy back" );
        ok( !glob("$d/.pay.*"), "$what: nothing is left aside" );
        if ($payconf) {
            ok( -f $f && pay_now($d), "$what: the copy is back, kept, and answers /pay" );
        }
        else {
            ok( !-e $f && pay_now($d), "$what: the copy was handled as any other, removed, and the extension answers /pay" );
        }
    }
};

done_testing;

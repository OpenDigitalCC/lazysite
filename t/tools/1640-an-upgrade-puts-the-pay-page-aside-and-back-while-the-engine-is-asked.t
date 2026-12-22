#!/usr/bin/perl
# SM1590: THE PAY PAGE STAYS SERVED ACROSS THE UPGRADE THAT MOVES IT INTO THE PAYMENTS EXTENSION: THE COPY
# AND ITS RENDERS ARE PUT ASIDE WHILE THE ENGINE IS ASKED, AND PUT BACK.
#
# The second half of t/tools/998's scenarios (see its header for the change, and t/lib/PayPageUpgrade.pm
# for the rig: a reinstall of this tree over a site made as the last release left it, with a probe that
# asks /pay at every process the install starts). One file held them all until it ran past the 900 s
# per-file limit on the build machine.
#
#   * a stale pay.html render, which would answer 200 for a page the extension does not serve: kept
#   * the copy, its render and a host cache copy are all aside while the engine is asked, and back after
#   * the processor hangs: the question times out, the copy and renders are put back and kept
#   * a render, or the copy itself, that cannot be put back: the rest is back and the failure is named
#   * a run killed with the copy aside: the next upgrade puts it back first, a dry run only says so
#   * a pool made before the newest engine file was written, or an engine file other than the processor
#     changed in this upgrade: a running pool cannot hold this engine, so the copy is kept
#   * the dry run's words, payments on and off
#   * payments off: removed, as SM1587 decided (the site loses /pay and is told)
use strict;
use warnings;
use Test::More;
use File::Basename qw(dirname);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_manifest_guard);
use PayPageUpgrade qw(spit slurp site lay_pay reinstall pay_now pool_for lay_renders $HOST_COPY);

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

subtest 'a stale pay.html render would answer 200 for a page the extension does not serve: the copy is kept' => sub {
    my $d = site( on => 1, payconf => "payments_pay_page: /shop/pay\n" );
    my $f = lay_pay($d);
    lay_renders($d);
    my ( $out, $rc ) = reinstall($d);
    ok( -f $f, 'the copy is kept: with the copy and its render aside nothing answers /pay' );
    ok( -f "$d/pay.html",   'the render is back in place' );
    ok( -f "$d/$HOST_COPY", 'and so is the host cache copy' );
    ok( !glob("$d/.pay.*"), 'nothing is left aside' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: the engine did not serve it from the extension}, 'the output says it is kept' );
};

subtest 'the copy, its render and a host cache copy are all aside while the engine is asked, and back after' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    lay_renders($d);
    my ( $out, $rc ) = reinstall( $d, stub => 'seen' );
    my $seen = slurp( dirname($d) . '/seen.txt' );
    like( $seen, qr{^pay\.md absent aside present$}m,        'the copy was aside' );
    like( $seen, qr{^pay\.html absent aside present$}m,      'the render was aside' );
    like( $seen, qr{^\Q$HOST_COPY\E absent aside present$}m, 'the host cache copy was aside' );
    ok( -f $f && -f "$d/pay.html" && -f "$d/$HOST_COPY", 'all three are back (the stand-in answered 404)' );
    ok( !glob("$d/.pay.*") && !glob("$d/lazysite/cache/hosts/shop.example/.pay.*"), 'nothing is left aside' );
};

subtest 'the processor hangs: the question times out, the copy and renders are put back and kept' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    lay_renders($d);
    my $t0 = time;
    my ( $out, $rc ) = reinstall( $d, stub => 'hang', timeout => 2 );
    cmp_ok( time - $t0, '<', 25, 'the install did not wait for the hung processor' );
    ok( -f $f && -f "$d/pay.html" && -f "$d/$HOST_COPY", 'the copy and its renders are back' );
    ok( !glob("$d/.pay.*"),                              'nothing is left aside' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: .*\(the processor did not answer within 2 seconds\)}, 'the output says the engine did not answer in time' );
};

subtest 'a render that cannot be put back: the copy is back first, the other render too, and the failure is named' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    lay_renders($d);
    my ( $out, $rc ) = reinstall( $d, stub => 'blockrender' );
    isnt( $rc, 255, 'the installer did not die' );
    ok( -f $f,              'the copy is back' );
    ok( -f "$d/$HOST_COPY", 'the host cache copy is back although the render before it could not be' );
    ok( -e "$d/.pay.html.sm1590-aside", 'the render that could not be put back is named by its aside file' );
    like( $out, qr{could not be put back: \S*\.pay\.html\.sm1590-aside to \S*/pay\.html}, 'the output names it' );
    like( $out, qr{MOVED PAGE: /pay is kept in place}, 'and the copy is kept' );
};

subtest 'the copy itself cannot be put back: the installer says so and goes on, the renders are back' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    lay_renders($d);
    my ( $out, $rc ) = reinstall( $d, stub => 'blockcopy' );
    isnt( $rc, 255, 'the installer did not die on the missing copy' );
    unlike( $out, qr/Can't open|Cannot open|No such file/, 'and no file error' );
    ok( -f "$d/pay.html" && -f "$d/$HOST_COPY", 'the renders are back' );
    like( $out, qr{could not be put back: \S*\.pay\.md\.sm1590-aside to \S*/pay\.md}, 'the output names the copy' );
};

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

# the pool holds the whole engine, not the processor file alone
sub engine_pool_case {
    my ( $edit, $age_up ) = @_;
    my $d  = site( on => 1 );
    my $f  = lay_pay($d);
    my $ex = dirname($d) . '/cgi-bin/lazysite-processor/extensions.pm';
    ok( -f $ex, 'the engine has lazysite-processor/extensions.pm' );
    if ($edit) {
        spit( $ex, slurp($ex) . "\n# a local edit the upgrade puts right\n" );
    }
    my $t = time + 3600;
    utime( $t, $t, $ex ) if $age_up;
    my ( $pools, $srv ) = pool_for($d);
    my ( $out, $rc, $lines ) = reinstall( $d, pools_dir => $pools );
    return ( $d, $f, $out );
}

subtest 'a pool made before the newest engine file was written holds an older engine: the copy is kept' => sub {
    my ( $d, $f, $out ) = engine_pool_case( 0, 1 );
    ok( -f $f, 'the copy is kept' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: a pool for this site is running}, 'the output says to restart the pool' );
};

subtest 'an engine file other than the processor changed in this upgrade: a running pool cannot hold it, the copy is kept' => sub {
    my ( $d, $f, $out ) = engine_pool_case( 1, 0 );
    ok( -f $f, 'the copy is kept' );
    like( $out, qr{MOVED PAGE: /pay is kept in place: a pool for this site is running}, 'the output says to restart the pool' );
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

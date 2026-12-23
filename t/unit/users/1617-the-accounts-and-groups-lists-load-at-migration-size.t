#!/usr/bin/perl
# SM1617: the Users page and the Groups page load at the size a migration brings.
#
# A site on 0.17.2 reported "Failed to load users" after 682 accounts were imported (the web
# server answered 504 after about 30 s). Paging came in 0.17.10 (SM1361), and the tests that
# hold it use a handful of accounts, so no test held the TIME a first load takes at several
# hundred. This one generates 700 accounts - five groups, and the stored settings an
# imported account has (an address, a display name, a note) - and makes the calls the pages
# make on load, each within a time bound:
#
#   * the Users page: `users-page` with the page's first-load limit. starter/manager/users.md
#     asks for min(500, max(USERS_PAGE, accounts already shown)) with USERS_PAGE = 50 and
#     nothing shown yet, so 50. The answer must be a page: no more than 50 accounts, a
#     next_cursor for the rest, and the total.
#   * the Groups page: it asks `group-settings-get` (every group) and `list` (every account's
#     NAME, with no limit - starter/manager/groups.md). Both are timed. `list` with a limit is
#     extra coverage: neither page makes that call. It is timed and must page like users-page.
#
# NOT timed: the other calls a page makes on load - channel-services and recent-changes on the
# Users page; address-profiles, channel-services and recent-changes on the Groups page.
#
# The fixture's settings differ from a real import's: an import records a claim, not a
# password, and no created_by. The accounts here carry a placeholder password and no claim.
#
# The bound. Measured on the build host while it was loaded (nice 19, two cores, load 5 to 7):
# group-settings-get 0.24 s, list 0.18 s, list with a limit 0.19 s, and users-page with the
# first-load limit 9.2 s at 701 accounts before SM1626 (8.5 s at 71: a cost of the 50 rows, not
# of the account count; SM1626 healed the group store once per row). Each bound is $BOUND = 30 s: three times the slowest figure for the
# shared gate host, and the 30 s at which the web server in front gave up on 0.17.2.
use strict;
use warnings;
use Test::More;
use JSON::PP   qw(encode_json decode_json);
use File::Path qw(make_path);
use Time::HiRes qw(time);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $tool = repo_root() . '/tools/lazysite-users.pl';
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $tool ) unless -f $tool;

my $N     = 700;
my $FIRST = 50;      # USERS_PAGE in starter/manager/users.md, the first-load limit
my $BOUND = 30;      # seconds, see the header

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

sub api_timed {
    my ( $d, $p ) = @_;
    my $t0  = time;
    my $out = run_child( [ $^X, $tool, '--api', '--docroot', $d ],
        stdin => encode_json($p), stderr => 'inherit' )->{out};
    my $dt = time - $t0;
    my $r  = eval { decode_json( $out // '' ) };
    return ( ref $r eq 'HASH' ? $r : { ok => 0, _raw => $out }, $dt );
}

my $d = site_tempdir();
make_path("$d/lazysite/auth");
spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
spit( "$d/lazysite/auth/users",    "boss:x\n" );
run_child( [ $^X, $tool, '--docroot', $d, 'setup-sysop', '--user', 'boss' ], stderr => 'discard' );

my @groups = map { "team$_" } 1 .. 5;
my ( %settings, %members );
open my $u, '>>', "$d/lazysite/auth/users" or die $!;
for my $i ( 1 .. $N ) {
    my $name = sprintf 'import%04d', $i;
    print {$u} "$name:\$placeholder\$\n";
    $settings{$name} = {
        email        => "$name\@example.org",
        display_name => "Imported Member $i",
        comment      => 'imported from the previous site',
    };
    push @{ $members{ $groups[ $i % @groups ] } }, $name;
}
close $u;
spit( "$d/lazysite/auth/user-settings.json", encode_json( \%settings ) );
spit( "$d/lazysite/auth/groups", join( '', map { "$_: @{ $members{$_} }\n" } sort keys %members ) );

my ( $everyone, $t_all ) = api_timed( $d, { action => 'list', me => 'boss' } );
is( scalar @{ $everyone->{users} || [] }, $N + 1, "the fixture holds $N imported accounts and the sysop" )
    or diag explain $everyone;

subtest 'the Users page first load: users-page with the first-load limit' => sub {
    my ( $r, $dt ) = api_timed( $d, { action => 'users-page', limit => $FIRST, me => 'boss' } );
    diag sprintf 'users-page limit=%d at %d accounts: %.2f s (bound %d s)', $FIRST, $N + 1, $dt, $BOUND;
    ok( $r->{ok}, 'answered' ) or return diag( explain $r );
    cmp_ok( $dt, '<', $BOUND, "within $BOUND s" );
    cmp_ok( scalar @{ $r->{users} || [] }, '<=', $FIRST, 'a page: no more than the limit' );
    ok( defined $r->{next_cursor}, 'with a next_cursor for the rest' );
    is( $r->{total}, $N + 1, 'and the total' );
    my %seen = map { ( ref $_ ? $_->{user} : $_ ) => 1 } @{ $r->{users} };
    my @in   = grep { $seen{$_} } map { sprintf 'import%04d', $_ } 1 .. $N;
    ok( scalar @in > 0 || $seen{boss}, 'the page holds accounts of the store' );
    ok( scalar keys %{ $r->{groups} || {} } >= @groups, 'and the whole group view the pickers need' );
};

# SM1628: THE GAIN IS HELD BY A COUNT, not by the bound above. The page's first load read the
# settings and group stores once per row: for 50 rows at 701 accounts, 350 opens of
# groups-settings.json and 400 of the groups file, which is where 3.8 s of the 5.6 s went on the
# shared dev host (the filing has the figures). The rows are now derived under a hold of the
# stores, so the opens do not follow the rows. The caps are what the page does after the change
# (groups-settings.json 10, groups 3, user-settings.json 1, users 1) with room for the heal's
# own passes; they are far below 50, which is what a regression to one read per row would reach.
# An open count does not depend on how slow the build machine is.
subtest 'the Users page first load opens each store a small constant number of times (SM1628)' => sub {
    my $f = "$d/open-count.json";
    local $ENV{SM1628_OPEN_COUNT} = $f;
    my $out = run_child(
        [ $^X, '-I' . repo_root() . '/t/lib', '-MStoreOpenCount', $tool, '--api', '--docroot', $d ],
        stdin => encode_json( { action => 'users-page', limit => $FIRST, me => 'boss' } ), stderr => 'inherit' )->{out};
    my $r = eval { decode_json( $out // '' ) };
    ok( ref $r eq 'HASH' && $r->{ok}, 'answered' ) or return diag( explain $out );
    open my $fh, '<', $f or die "no open count written: $!";
    my $n = decode_json( do { local $/; <$fh> } );
    close $fh;
    diag 'opens for a page of ' . $FIRST . ': ' . join ', ', map { "$_ $n->{$_}" } sort keys %$n;
    my %cap = ( 'groups-settings.json' => 15, 'groups' => 6, 'user-settings.json' => 4, 'users' => 3 );
    cmp_ok( $n->{$_} // 0, '<=', $cap{$_}, "$_ opened at most $cap{$_} times, not once per row" ) for sort keys %cap;
};

subtest 'the Groups page load: group-settings-get and list' => sub {
    my ( $g, $tg ) = api_timed( $d, { action => 'group-settings-get', me => 'boss' } );
    diag sprintf 'group-settings-get at %d accounts: %.2f s (bound %d s)', $N + 1, $tg, $BOUND;
    ok( $g->{ok}, 'group-settings-get answered' ) or return diag( explain $g );
    cmp_ok( $tg, '<', $BOUND, "within $BOUND s" );
    ok( exists $g->{groups}{$_}, "$_ is listed" ) for @groups;

    diag sprintf 'list (no limit, as the Groups page asks) at %d accounts: %.2f s (bound %d s)', $N + 1, $t_all, $BOUND;
    cmp_ok( $t_all, '<', $BOUND, "the Groups page's own list call is within $BOUND s" );

    my ( $p, $tp ) = api_timed( $d, { action => 'list', limit => $FIRST, me => 'boss' } );
    diag sprintf 'list limit=%d at %d accounts: %.2f s (bound %d s)', $FIRST, $N + 1, $tp, $BOUND;
    ok( $p->{ok}, 'a limited list answered' ) or return diag( explain $p );
    cmp_ok( $tp, '<', $BOUND, "within $BOUND s" );
    cmp_ok( scalar @{ $p->{users} || [] }, '<=', $FIRST, 'a page: no more than the limit' );
    ok( defined $p->{next_cursor}, 'with a next_cursor for the rest' );
    is( $p->{total}, $N + 1, 'and the total' );
};

done_testing;

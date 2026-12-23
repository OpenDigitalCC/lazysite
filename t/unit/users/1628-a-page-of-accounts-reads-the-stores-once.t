#!/usr/bin/perl
# SM1628: a page of accounts reads the settings and group stores once, not once per row.
#
# SM1626 made users-page, users-detail and keys-list heal the group store once. Each row's
# derivation still opened user-settings.json, groups-settings.json and the groups file again:
# for a page of 50 at 701 accounts, 350 reads of groups-settings.json and 400 of the groups file,
# 3.8 s of a 5.6 s page spent decoding the same ten kilobytes (the filing has the figures). The
# three list actions now derive their rows under a hold of the stores
# (Lazysite::Auth::Settings::hold_stores): a successful read is kept for the list and handed to
# the next row, and nothing outlives the list.
#
# Held here:
#   1. the number of OPENS of each store for a page of 50 at 301 accounts is a small constant,
#      the same for a page of 5 as for a page of 50 (counted by t/lib/StoreOpenCount.pm at the
#      open, not timed), and the same at 301 accounts as at 9, for all three actions;
#   2. every row of the page is what settings-get gives that account (settings-get derives one
#      account per request, and is not changed): an account in a group that limits its scope, one
#      with its own override, one in a nested group, one in no group, a created_by chain;
#      keys-list's rows carry what settings-get says of the channels;
#   3. a store that is absent, unreadable or undecodable (an object expected: `[]` and `null`
#      decode and are not one) answers every row as settings-get answers that account, carries
#      the same store_readable and store_unreadable, and a page that cannot be answered is
#      refused as settings-get refuses (same kind, same message);
#   4. the opens of user-settings.json are bounded whether that file is young (written this
#      second, which the store's per-process memo never keeps) or old (which it does): the memo
#      alone would pass the old case with no hold at all;
#   5. nothing a row does changes the held stores (a digest of each, taken at each read under
#      the hold, equals the first), because read_settings and read_group_settings hand the held
#      structures out by reference. t/unit/users/1629-a-write-inside-a-hold-empties-it holds
#      the rest of the hold's contract: a write empties it, one hold at a time.
use strict;
use warnings;
use Test::More;
use JSON::PP   qw(encode_json decode_json);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $tool = repo_root() . '/tools/lazysite-users.pl';
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $tool ) unless -f $tool;
my $tlib = repo_root() . '/t/lib';

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $x = <$fh>; close $fh; return $x }

# $count accounts acct001.. and the sysop. The first five are the cases:
#   acct001  in team1: a group whose domain confines its members (a group-set limit), and which
#            grants api
#   acct002  in team2, which parent lists as a member: a nested group, so mcp comes from parent
#   acct003  in no group
#   acct004  its own override: ui off, disabled, its own token_ttl, created by acct001
#   acct005  in team1 and created by acct004: a created_by chain, its ceiling
#   acct006  in misc, and named in a domain's locked_users in lazysite.conf: limited directly,
#            not through a group (the domain does not allow misc, so the lock confines it to nothing)
#   acct007  in misc and named in the groups file, with no entry in the settings store
# (An account of two domains gets its dav_scopes in an order that differs from one process to the
# next, so no fixture account has two: the rows are compared with settings-get, a second process.)
sub fixture {
    my ($count) = @_;
    my $d = site_tempdir();
    make_path("$d/lazysite/auth");
    spit( "$d/lazysite/lazysite.conf",
        "site_name: T\nalias.a.example.org.content_root: /sites/a\nalias.a.example.org.allowed_groups: team1\n"
            . "alias.b.example.org.content_root: /sites/b\nalias.b.example.org.allowed_groups: misc\n"
            . "alias.c.example.org.content_root: /sites/c\nalias.c.example.org.locked_users: acct006\n" );
    spit( "$d/lazysite/auth/users", "boss:x\n" );
    run_child( [ $^X, $tool, '--docroot', $d, 'setup-sysop', '--user', 'boss' ], stderr => 'discard' );
    my ( %s, @team1, @team2, @misc );
    open my $fh, '>>', "$d/lazysite/auth/users" or die $!;
    for my $i ( 1 .. $count ) {
        my $name = sprintf 'acct%03d', $i;
        print {$fh} "$name:\$placeholder\$\n";
        $s{$name} = { email => "$name\@example.org", display_name => "Account $i", comment => 'c' };
        if    ( $i == 1 || $i == 5 ) { push @team1, $name }
        elsif ( $i == 2 )            { push @team2, $name }
        elsif ( $i >= 6 )            { push @misc,  $name }
    }
    close $fh;
    $s{acct004}{ui}         = 0;
    $s{acct004}{disabled}   = 1;
    $s{acct004}{token_ttl}  = 7200;
    $s{acct004}{created_by} = 'acct001';
    $s{acct005}{created_by} = 'acct004';
    delete $s{acct007};
    spit( "$d/lazysite/auth/user-settings.json", encode_json( \%s ) );
    spit( "$d/lazysite/auth/groups",
        join( '', map { "$_->[0]: " . join( ', ', @{ $_->[1] } ) . "\n" }
                grep { @{ $_->[1] } } [ team1 => \@team1 ], [ team2 => \@team2 ], [ parent => ['team2'] ], [ misc => \@misc ] ) );
    spit( "$d/lazysite/auth/groups-settings.json",
        encode_json( { team1 => { api => 1 }, parent => { mcp => 1 }, misc => {} } ) );
    return $d;
}

sub api {
    my ( $d, $p, %o ) = @_;
    my @cmd = (
        $^X,
        ( $o{count} ? ( "-I$tlib", '-MStoreOpenCount' ) : () ),
        ( $o{digest} ? ( '-I' . repo_root() . '/lib', "-I$tlib", '-MHeldProbe' ) : () ),
        $tool, '--api', '--docroot', $d
    );
    local $ENV{SM1628_OPEN_COUNT}  = $o{count}  if $o{count};
    local $ENV{SM1628_HELD_DIGEST} = $o{digest} if $o{digest};
    my $out = run_child( \@cmd, stdin => encode_json($p), stderr => 'discard' )->{out};
    my $r   = eval { decode_json( $out // '' ) };
    return ref $r eq 'HASH' ? $r : { ok => 0, _raw => $out };
}

# The settings file as a site has it a moment after it was written ('young': the store's
# per-process memo does not keep a file younger than a second) or as it is when a page is
# opened ('old': a minute back, which the memo does keep).
sub age_settings {
    my ( $d, $age ) = @_;
    my $t = $age eq 'old' ? time() - 60 : time();
    utime $t, $t, "$d/lazysite/auth/user-settings.json" or die "utime: $!";
    return;
}

sub opens {
    my ( $d, $p, $age ) = @_;
    my $f = site_tempdir() . "/count-$$.json";
    age_settings( $d, $age ) if $age;
    my $r = api( $d, $p, count => $f );
    my $n = eval { decode_json( slurp($f) ) } or die "no open count written for $p->{action}";
    return ( $n, $r );
}

my $big   = fixture(300);
my $small = fixture(8);

# A first request heals the store (a release's roles, the manager group's top-up); the counts
# below are of a request on a healed site.
api( $_, { action => 'users-page', me => 'boss', limit => 50 } ) for $big, $small;

# The bounds. The heal's own passes and the group view read groups-settings.json a handful of
# times whatever the page; the rows must add nothing.
my %CAP = ( 'groups-settings.json' => 12, 'groups' => 4, 'user-settings.json' => 3, 'users' => 2 );

# Run with the settings file young and with it old, the same bounds in each: the memo of
# read_settings keeps an old file for the process and not a young one, so the user-settings.json
# bound proves the hold only in the young case (150 opens for 50 rows without it).
for my $age (qw(young old)) {
    subtest "the stores are opened a small constant number of times, whatever the rows (settings file $age)" => sub {
        for my $act (
            [ 'users-page',   { limit => 50 }, { limit => 5 } ],
            [ 'users-detail', { limit => 50 }, { limit => 5 } ],
            [ 'keys-list',    {}, {} ],
            )
        {
            my ( $action, $page50, $page5 ) = @$act;
            my ( $n50, $r50 ) = opens( $big, { action => $action, me => 'boss', %$page50 }, $age );
            ok( $r50->{ok}, "$action answered" ) or return diag( explain $r50 );
            diag "$action at 301 accounts, settings file $age: " . join ', ', map { "$_ $n50->{$_}" } sort keys %$n50;
            for my $f ( sort keys %CAP ) {
                cmp_ok( $n50->{$f} // 0, '<=', $CAP{$f}, "$action: $f opened at most $CAP{$f} times" );
            }
            my ( $n5, $r5 ) = opens( $big, { action => $action, me => 'boss', %$page5 }, $age );
            ok( $r5->{ok}, "$action, a smaller page, answered" );
            my ( $ns, $rs ) = opens( $small, { action => $action, me => 'boss', %$page50 }, $age );
            ok( $rs->{ok}, "$action at 9 accounts answered" );
            for my $f ( sort keys %CAP ) {
                is( $n50->{$f} // 0, $ns->{$f} // 0, "$action: $f opened as often at 301 accounts as at 9" );
                is( $n50->{$f} // 0, $n5->{$f} // 0, "$action: $f opened as often for the rows of the page as for fewer" )
                    unless $action eq 'keys-list';
            }
        }
    };
}

# The hold's structures are handed to the rows by reference (copying them per row put the page
# at 0.80 s against 0.37 s, see the filing), so a row that edited what it read would change what
# the next row reads. HeldProbe digests the held structures at every read made under the hold
# and names any that differs from its first sight. The page's reads are made, and none changed.
subtest 'no row changes what the hold keeps' => sub {
    for my $act (
        [ 'users-page',   { limit => 50 } ],
        [ 'users-detail', { limit => 50 } ],
        [ 'keys-list',    {} ],
        )
    {
        my ( $action, $page ) = @$act;
        my $f = site_tempdir() . "/digest-$$.json";
        my $r = api( $big, { action => $action, me => 'boss', %$page }, digest => $f );
        ok( $r->{ok}, "$action answered" ) or return diag( explain $r );
        my $d = eval { decode_json( slurp($f) ) } or return fail("no digest written for $action");
        is( $d->{holds}, 1, "$action: one hold" );
        cmp_ok( $d->{reads}, '>', 100, "$action: the rows read the stores under it ($d->{reads} reads)" );
        is_deeply( $d->{changed}, [], "$action: no held structure differs from its first sight" );
    }
};

subtest 'every row is what settings-get gives that account' => sub {
    my $page = api( $big, { action => 'users-page', me => 'boss', limit => 50 } );
    ok( $page->{ok}, 'users-page answered' ) or return diag( explain $page );
    is( scalar @{ $page->{users} }, 50, 'a page of 50' );
    my $detail = api( $big, { action => 'users-detail', me => 'boss', limit => 50 } );
    ok( $detail->{ok}, 'users-detail answered' ) or return diag( explain $detail );
    my $keys = api( $big, { action => 'keys-list', me => 'boss' } );
    ok( $keys->{ok}, 'keys-list answered' ) or return diag( explain $keys );
    my %key = map { $_->{user} => $_ } @{ $keys->{keys} };

    my ( %one, $bad );
    for my $row ( @{ $page->{users} } ) {
        my $u   = $row->{user};
        my $one = api( $big, { action => 'settings-get', username => $u } );
        $one{$u} = $one->{settings};
        $bad++ unless is_deeply( $row->{settings}, $one->{settings}, "users-page: $u" );
    }
    for my $row ( @{ $detail->{users} } ) {
        my $u = $row->{user};
        $bad++ unless is_deeply( $row->{settings}, $one{$u}, "users-detail: $u" );
    }
    for my $u ( sort keys %one ) {
        my $e = $one{$u};
        # keys-list lists an account that could be active: a channel or the login
        unless ( $e->{api} || $e->{mcp} || $e->{webdav} || $e->{ui} ) {
            $bad++ unless ok( !$key{$u}, "keys-list: $u holds no channel and no login, so it is not listed" );
            next;
        }
        my $k = $key{$u} or do { fail("keys-list lists $u"); $bad++; next };
        $bad++ unless is_deeply(
            [ $k->{channels}, $k->{signs_in}, $k->{interactive}, $k->{disabled} ],
            [ [ grep { $e->{$_} } qw(api mcp webdav) ], $e->{ui}, $e->{ui}, $e->{disabled} ],
            "keys-list: $u"
        );
    }
    is( $bad // 0, 0, 'no row differs from settings-get' );

    # the cases are real: the rows are not all the same answer
    is_deeply( $one{acct001}{dav_scopes}, ['/sites/a'], 'acct001: its group limits it to its domain' );
    ok( $one{acct001}{api}, 'acct001: and grants api' );
    ok( $one{acct002}{mcp}, 'acct002: a nested group grants mcp' );
    is_deeply( $one{acct003}{dav_scopes}, [], 'acct003: in no group, unconfined' );
    ok( !$one{acct003}{mcp} && !$one{acct003}{api},     'acct003: and holds nothing' );
    ok( !$one{acct004}{ui}  && $one{acct004}{disabled}, 'acct004: its own override' );
    is( $one{acct004}{token_ttl}, 7200, 'acct004: its own token_ttl' );
    is_deeply( $one{acct005}{scope_ceiling}, [ 'acct004', 'acct001' ], 'acct005: a created_by chain' );
    is_deeply( $one{acct006}{dav_scopes}, ["\0sm165-locked-nowhere"], 'acct006: locked directly (locked_users) to a domain it is not allowed: confined to nothing' );
    is_deeply( $one{acct007}{dav_scopes}, ['/sites/b'], 'acct007: in misc, no entry in the settings store, the group\'s domain' );
    ok( $one{acct007}{ui}, 'acct007: and the defaults of an account with no settings entry' );
    my %distinct = map { encode_json( [ @{ $_->{dav_scopes} }, $_->{api} ? 1 : 0, $_->{mcp} ? 1 : 0, $_->{ui} ? 1 : 0 ] ) => 1 } values %one;
    cmp_ok( scalar keys %distinct, '>=', 4, 'the page holds at least four different answers' );
};

# A store that cannot be read as the tool needs. Each case on a fresh small site: the rows of
# users-page and users-detail are what settings-get gives each account, whatever that is, and a
# request that cannot be answered is refused as settings-get refuses.
my @faults = (
    [ 'groups-settings.json absent', sub { unlink "$_[0]/lazysite/auth/groups-settings.json" } ],
    [ 'groups-settings.json undecodable', sub { spit( "$_[0]/lazysite/auth/groups-settings.json", '{not json' ) } ],
    [ 'groups-settings.json unreadable', sub { chmod 0000, "$_[0]/lazysite/auth/groups-settings.json" } ],
    [ 'groups-settings.json []',   sub { spit( "$_[0]/lazysite/auth/groups-settings.json", '[]' ) } ],
    [ 'groups-settings.json null', sub { spit( "$_[0]/lazysite/auth/groups-settings.json", 'null' ) } ],
    [ 'user-settings.json undecodable', sub { spit( "$_[0]/lazysite/auth/user-settings.json", '{not json' ) } ],
    [ 'user-settings.json unreadable', sub { chmod 0000, "$_[0]/lazysite/auth/user-settings.json" } ],
    [ 'the groups file unreadable', sub { chmod 0000, "$_[0]/lazysite/auth/groups" } ],
    [ 'the groups file absent',     sub { unlink "$_[0]/lazysite/auth/groups" } ],
);
for my $f (@faults) {
    my ( $name, $break ) = @$f;
    subtest "a store that is $name: every row is what settings-get gives" => sub {
        my $d = fixture(8);
        $break->($d);
        if ( $name =~ /unreadable/ ) {
            my ($file) = $name =~ /^(\S+)/;
            my $path = $file eq 'the' ? "$d/lazysite/auth/groups" : "$d/lazysite/auth/$file";
            ok( !-r $path, 'the store is not readable by this test (it cannot run as root)' );
        }
        my %one;
        for my $u ( map { sprintf 'acct%03d', $_ } 1 .. 8 ) {
            $one{$u} = api( $d, { action => 'settings-get', username => $u } );
        }
        my $groups_view = api( $d, { action => 'group-settings-get', me => 'boss' } );
        my $flag = sub { return $_[0] ? 1 : 0 };
        for my $action (qw(users-page users-detail)) {
            my $r = api( $d, { action => $action, me => 'boss' } );
            if ( $r->{ok} ) {
                my $bad = 0;
                for my $row ( @{ $r->{users} } ) {
                    next unless exists $one{ $row->{user} };
                    $bad++ unless is_deeply( $row->{settings}, $one{ $row->{user} }{settings}, "$action: $row->{user}" );
                }
                is( $bad, 0, "$action: no row differs from settings-get" );
                # the answer's own account of the store: settings-get's store_readable, and for
                # the page the group view's store_unreadable (read after the rows, as here)
                ok( $one{acct001}{ok}, "$action answered, and settings-get answers" )
                    and is( $flag->( $r->{store_readable} ), $flag->( $one{acct001}{store_readable} ),
                    "$action: store_readable is settings-get's" );
                is( $flag->( $r->{store_unreadable} ), $flag->( $groups_view->{store_unreadable} ),
                    "$action: store_unreadable is the group view's" )
                    if $action eq 'users-page' && $groups_view->{ok};
            }
            else {
                ok( !$one{acct001}{ok}, "$action refused, as settings-get refuses" )
                    or diag( explain [ $r, $one{acct001} ] );
                is_deeply( $r, $one{acct001}, "$action: the refusal is settings-get's, kind and message" );
            }
        }
        my $keys = api( $d, { action => 'keys-list', me => 'boss' } );
        if ( $keys->{ok} ) {
            my %key = map { $_->{user} => $_ } @{ $keys->{keys} };
            my $bad = 0;
            for my $u ( sort keys %one ) {
                my $e = $one{$u}{settings} or next;
                my $k = $key{$u}           or next;
                $bad++ unless is_deeply( $k->{channels}, [ grep { $e->{$_} } qw(api mcp webdav) ], "keys-list: $u" );
            }
            is( $bad, 0, 'keys-list: no row differs from settings-get' );
            ok( $one{acct001}{ok}, 'keys-list answered, and settings-get answers' )
                and is( $flag->( $keys->{store_readable} ), $flag->( $one{acct001}{store_readable} ),
                'keys-list: store_readable is settings-get\'s' );
        }
        else {
            ok( !$one{acct001}{ok}, 'keys-list refused, as settings-get refuses' ) or diag( explain [ $keys, $one{acct001} ] );
            is_deeply( $keys, $one{acct001}, 'keys-list: the refusal is settings-get\'s, kind and message' );
        }
    };
}

done_testing;

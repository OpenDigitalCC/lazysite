#!/usr/bin/perl
# SM1637: the Users page finds one account without paging.
#
# On a site of about 690 accounts the list had to be paged through, "Show more accounts" at a
# time, to reach one account, and /manager/users?user=NAME opened nothing for an account beyond
# the loaded part. users-page now takes two optional request fields:
#
#   user  one account's name: `users` holds that one row, built as a row of an ordinary page is
#         (the same derivation, under the same hold of the stores), and nothing for a name the
#         page does not list;
#   find  a text: the page covers the accounts whose name contains it (a plain substring, any
#         case, at most 100 characters), in the same order, paged by limit and cursor, `total`
#         counting the matches; a cursor belongs to the text it was given for.
#
# Held here (the page script's half is t/unit/users/1638-the-users-page-script-asks-for-find-and-user):
#   1. `user`: the row equals the same account's row of an ordinary page, for an account on the
#      first page and for one far beyond it; the page-level fields come with it; a name no page
#      lists (unknown, or in the settings store alone) answers an empty list, ok, as an unlisted
#      name does on a page; a name that is not text is refused
#   2. `find`: only matches, in order; paged by cursor to the end with `total` the match count on
#      every page; the cursor is refused under another text, under none, and a plain accounts
#      cursor is refused under a text; an over-long text is refused (100 is allowed); regex
#      characters match themselves; case is ignored; nothing matches is an empty list
#   3. without the fields the answer is the ordinary one (empty fields are not fields)
#   4. the stores are opened a small constant number of times for `user` and for `find`, as for
#      a page (the bound of t/unit/users/1628)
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

# $count accounts acct001.. , the sysop, and Dot.User (a mixed-case name with a dot, for the
# regex-character and case cases). acct001 is in a group that limits its domain, acct002 in a
# nested one, acct004 has its own override: the rows differ from one another.
sub fixture {
    my ($count) = @_;
    my $d = site_tempdir();
    make_path("$d/lazysite/auth");
    spit( "$d/lazysite/lazysite.conf",
        "site_name: T\nalias.a.example.org.content_root: /sites/a\nalias.a.example.org.allowed_groups: team1\n" );
    spit( "$d/lazysite/auth/users", "boss:x\n" );
    run_child( [ $^X, $tool, '--docroot', $d, 'setup-sysop', '--user', 'boss' ], stderr => 'discard' );
    my ( %s, @team1, @team2, @misc );
    open my $fh, '>>', "$d/lazysite/auth/users" or die $!;
    for my $i ( 1 .. $count ) {
        my $name = sprintf 'acct%03d', $i;
        print {$fh} "$name:\$placeholder\$\n";
        $s{$name} = { email => "$name\@example.org", display_name => "Account $i", comment => 'c' };
        if    ( $i == 1 )  { push @team1, $name }
        elsif ( $i == 2 )  { push @team2, $name }
        elsif ( $i >= 6 )  { push @misc,  $name }
    }
    print {$fh} "Dot.User:\$placeholder\$\n";
    close $fh;
    $s{acct004}{ui}       = 0;
    $s{acct004}{disabled} = 1;
    $s{ghost}             = { email => 'ghost@example.org' };    # settings, and no account
    spit( "$d/lazysite/auth/user-settings.json", encode_json( \%s ) );
    spit( "$d/lazysite/auth/groups",
        join( '', map { "$_->[0]: " . join( ', ', @{ $_->[1] } ) . "\n" }
                grep { @{ $_->[1] } } [ team1 => \@team1 ], [ team2 => \@team2 ], [ parent => ['team2'] ], [ misc => \@misc ] ) );
    spit( "$d/lazysite/auth/groups-settings.json", encode_json( { team1 => { api => 1 }, parent => { mcp => 1 }, misc => {} } ) );
    return $d;
}

sub api {
    my ( $d, $p, %o ) = @_;
    my @cmd = ( $^X, ( $o{count} ? ( "-I$tlib", '-MStoreOpenCount' ) : () ), $tool, '--api', '--docroot', $d );
    local $ENV{SM1628_OPEN_COUNT} = $o{count} if $o{count};
    my $out = run_child( \@cmd, stdin => encode_json($p), stderr => 'discard' )->{out};
    my $r   = eval { decode_json( $out // '' ) };
    return ref $r eq 'HASH' ? $r : { ok => 0, _raw => $out };
}

sub names { return [ map { $_->{user} } @{ $_[0]{users} || [] } ] }

my $d = fixture(300);
api( $d, { action => 'users-page', me => 'boss', limit => 50 } );    # the first request heals the stores

# The whole list as an ordinary page gives it: the reference for every row below.
my $all = api( $d, { action => 'users-page', me => 'boss' } );
ok( $all->{ok}, 'an unpaged users-page answered' ) or diag( explain $all );
my %row = map { $_->{user} => $_ } @{ $all->{users} };
is( scalar keys %row, 302, '300 accounts, the sysop and Dot.User' );
my @order = @{ names($all) };

subtest 'user: one account\'s row, equal to the row of an ordinary page' => sub {
    my $page = api( $d, { action => 'users-page', me => 'boss', limit => 50 } );
    my %first = map { $_->{user} => 1 } @{ $page->{users} };
    ok( $first{acct003}, 'acct003 is on the first page' );
    ok( !$first{acct250}, 'acct250 is far beyond it' );
    for my $u (qw(acct003 acct004 acct001 acct002 acct250 acct300 Dot.User boss)) {
        my $r = api( $d, { action => 'users-page', me => 'boss', user => $u } );
        ok( $r->{ok}, "$u: answered" ) or return diag( explain $r );
        is( scalar @{ $r->{users} }, 1, "$u: one row" );
        is_deeply( $r->{users}[0], $row{$u}, "$u: the row of an ordinary page" );
        is_deeply( $r->{users}[0]{settings}, api( $d, { action => 'settings-get', username => $u } )->{settings},
            "$u: its settings are settings-get's" );
        is( $r->{me},   'boss',                  "$u: me comes with it" );
        is( ref $r->{groups}, 'HASH',            "$u: and the groups the page builds its pickers from" );
        is_deeply( $r->{groups}, $all->{groups}, "$u: the groups are the page's" );
        ok( !exists $r->{next_cursor}, "$u: no next_cursor" );
    }
    ok( !$row{acct004}{settings}{ui} && $row{acct004}{settings}{disabled}, 'the rows differ: acct004 has its own override' );
    is_deeply( api( $d, { action => 'users-page', me => 'boss', user => 'acct004', find => 'zzz', limit => 1, cursor => 'x' } )->{users},
        [ $row{acct004} ], 'user wins: limit, cursor and find are not read with it' );
    is_deeply( api( $d, { action => 'users-page', me => 'acct001', user => 'acct250' } )->{users},
        [ $row{acct250} ], 'a caller other than the operator gets the row the page would give' );
};

subtest 'user: a name no page lists answers nothing, as an unlisted name does' => sub {
    for my $u ( 'nobody', 'ghost', 'ACCT003', 'acct0031', 'acct00', '.*', '..', 'a/b', 'acct003 ', "acct003\n" ) {
        my $r = api( $d, { action => 'users-page', me => 'boss', user => $u } );
        ok( $r->{ok}, "'$u': ok, not an error" ) or diag( explain $r );
        is_deeply( $r->{users}, [], "'$u': no row" );
    }
    my $g = api( $d, { action => 'users-page', me => 'boss', user => 'ghost' } );
    is( ref $g->{groups}, 'HASH', 'the answer is a page-shaped one for an unlisted name too' );
    for my $bad ( [], {}, ['acct003'] ) {
        my $r = api( $d, { action => 'users-page', me => 'boss', user => $bad } );
        is( $r->{ok}, 0, 'a user that is not text is refused' );
        is( $r->{kind}, 'invalid', '... as invalid' );
        is( $r->{field}, 'user', '... naming user' );
    }
    is_deeply( api( $d, { action => 'users-page', me => 'boss', user => '' } )->{users}, $all->{users}, 'an empty user is not a user: every account' );
};

subtest 'find: only the matches, in order, with total' => sub {
    my @want = grep { index( lc $_, 'ct2' ) >= 0 } @order;
    is( scalar @want, 100, 'acct200..acct299 contain ct2' );
    my $r = api( $d, { action => 'users-page', me => 'boss', find => 'ct2' } );
    ok( $r->{ok}, 'answered' ) or return diag( explain $r );
    is_deeply( names($r), \@want, 'unpaged: the matches, in the page\'s order' );
    is( $r->{total}, 100, 'total counts the matches' );
    is_deeply( $r->{users}[0], $row{ $want[0] }, 'a match is the ordinary row' );
    is( ref $r->{groups}, 'HASH', 'the page-level fields come with it' );
    is_deeply( names( api( $d, { action => 'users-page', me => 'boss', find => 'CT2' } ) ), \@want, 'case is ignored (upper case text)' );
    is_deeply( names( api( $d, { action => 'users-page', me => 'boss', find => 'cT2' } ) ), \@want, 'case is ignored (mixed)' );
    is_deeply( names( api( $d, { action => 'users-page', me => 'boss', find => 'ACCT0' } ) ),
        [ grep { index( $_, 'acct0' ) >= 0 } @order ], 'a prefix' );
    is_deeply( names( api( $d, { action => 'users-page', me => 'boss', find => 'dot.USER' } ) ), ['Dot.User'],
        'a mixed-case account is found by any case' );
    my $none = api( $d, { action => 'users-page', me => 'boss', find => 'nomatchatall' } );
    ok( $none->{ok}, 'nothing matches: answered' );
    is_deeply( $none->{users}, [], '... an empty list' );
    is( $none->{total}, 0, '... total 0' );
    is_deeply( names( api( $d, { action => 'users-page', me => 'boss', find => '' } ) ), \@order, 'an empty find is not a find' );
};

subtest 'find: limit and cursor page the matches' => sub {
    my @want = grep { index( lc $_, 'ct2' ) >= 0 } @order;
    my ( @got, $cursor, $pages );
    my @sizes;
    while (1) {
        my $r = api( $d, { action => 'users-page', me => 'boss', find => 'ct2', limit => 30, ( defined $cursor ? ( cursor => $cursor ) : () ) } );
        ok( $r->{ok}, 'page ' . ( ++$pages ) . ' answered' ) or return diag( explain $r );
        is( $r->{total}, 100, "page $pages: total is the match count" );
        is( $r->{limit}, 30,  "page $pages: the limit used" );
        push @got,   @{ names($r) };
        push @sizes, scalar @{ $r->{users} };
        $cursor = $r->{next_cursor};
        last unless defined $cursor;
        last if $pages > 6;
    }
    is_deeply( \@sizes, [ 30, 30, 30, 10 ], 'four pages' );
    is_deeply( \@got, \@want, 'the pages together are the matches, in order, none twice' );
};

subtest 'find: a cursor belongs to the text it was given for' => sub {
    my $p2 = api( $d, { action => 'users-page', me => 'boss', find => 'ct2', limit => 10 } );
    my $c2 = $p2->{next_cursor};
    ok( $c2, 'a cursor for ct2' ) or return;
    my $p1 = api( $d, { action => 'users-page', me => 'boss', find => 'ct1', limit => 10 } );
    my $c1 = $p1->{next_cursor};
    isnt( $c1, $c2, 'the cursors differ for the two texts' );
    is_deeply( names( api( $d, { action => 'users-page', me => 'boss', find => 'CT2', limit => 10, cursor => $c2 } ) ),
        [ ( grep { index( lc $_, 'ct2' ) >= 0 } @order )[ 10 .. 19 ] ], 'the same text in another case: the same list, the cursor holds' );
    my $plain = api( $d, { action => 'users-page', me => 'boss', limit => 10 } );
    for my $case (
        [ 'another text',      { find => 'ct1', cursor => $c2 } ],
        [ 'no text',           { cursor => $c2 } ],
        [ 'a plain accounts cursor under a text', { find => 'ct2', cursor => $plain->{next_cursor} } ],
        [ 'a third text\'s cursor',                { find => 'ct3', cursor => $c2 } ],
        )
    {
        my ( $what, $req ) = @$case;
        my $r = api( $d, { action => 'users-page', me => 'boss', limit => 10, %$req } );
        is( $r->{ok},    0,         "$what: refused" );
        is( $r->{kind},  'invalid', "$what: invalid" );
        is( $r->{field}, 'cursor',  "$what: naming cursor" );
    }
    my $bad = api( $d, { action => 'users-page', me => 'boss', find => 'ct2', cursor => 'p1.zzzz' } );
    is( $bad->{field}, 'cursor', 'a cursor that is none is refused as before' );
    my $lim = api( $d, { action => 'users-page', me => 'boss', find => 'ct2', limit => 0 } );
    is( $lim->{field}, 'limit', 'a bad limit is refused as before' );
};

subtest 'find: an over-long text is refused, a long one is not' => sub {
    my $r = api( $d, { action => 'users-page', me => 'boss', find => 'a' x 101 } );
    is( $r->{ok},    0,         '101 characters: refused' );
    is( $r->{kind},  'invalid', '... invalid' );
    is( $r->{field}, 'find',    '... naming find' );
    like( $r->{error}, qr/at most 100 characters/, '... and saying the limit' );
    my $ok = api( $d, { action => 'users-page', me => 'boss', find => 'a' x 100 } );
    ok( $ok->{ok}, '100 characters: answered' );
    is_deeply( $ok->{users}, [], '... and matches nothing' );
    for my $bad ( [], {} ) {
        my $x = api( $d, { action => 'users-page', me => 'boss', find => $bad } );
        is( $x->{field}, 'find', 'a find that is not text is refused, naming find' );
    }
};

subtest 'find: the text is literal, with no pattern syntax' => sub {
    my %expect = (
        '.'         => ['Dot.User'],
        't.u'       => ['Dot.User'],
        'dot.user'  => ['Dot.User'],
        'd..user'   => [],
        '.*'        => [],
        'acct0.1'   => [],
        '^acct'     => [],
        'acct$'     => [],
        '[a-z]'     => [],
        '('         => [],
        '\\'        => [],
        '\\d'       => [],
        'ct(2)'     => [],
        '*'         => [],
        '+'         => [],
        '?'         => [],
        'acct00|boss' => [],
    );
    for my $t ( sort keys %expect ) {
        my $r = api( $d, { action => 'users-page', me => 'boss', find => $t } );
        ok( $r->{ok}, "'$t': answered" ) or next;
        is_deeply( names($r), $expect{$t}, "'$t': matches itself only" );
        is( $r->{total}, scalar @{ $expect{$t} }, "'$t': total" );
    }
};

subtest 'without the fields the answer is the ordinary one' => sub {
    my $plain  = api( $d, { action => 'users-page', me => 'boss', limit => 20 } );
    my $empties = api( $d, { action => 'users-page', me => 'boss', limit => 20, user => '', find => '' } );
    is_deeply( $empties, $plain, 'empty user and find are not fields: the same answer' );
    my $detail = api( $d, { action => 'users-detail', me => 'boss' } );
    is_deeply( [ map { $_->{settings} } @{ $all->{users} } ], [ map { $_->{settings} } @{ $detail->{users} } ],
        'the unpaged page\'s settings are users-detail\'s, row for row' );
    is( scalar @{ $all->{users} }, 302, 'every account, as before' );
    ok( !exists $all->{total} && !exists $all->{next_cursor}, 'and no paging keys, as before' );
    my $paged = api( $d, { action => 'users-page', me => 'boss', limit => 20 } );
    is( $paged->{total}, 302, 'a paged page counts every account' );
    is_deeply( names($paged), [ @order[ 0 .. 19 ] ], 'and is the first 20 in order' );
};

# The count bound of t/unit/users/1628: the stores are not read per row, for user and for find.
subtest 'the stores are opened a small constant number of times for user and for find' => sub {
    my %CAP = ( 'groups-settings.json' => 12, 'groups' => 4, 'user-settings.json' => 3, 'users' => 2 );
    my $open = sub {
        my ($req) = @_;
        my $f = site_tempdir() . "/count-$$-" . int( rand 1e9 ) . '.json';
        my $r = api( $d, { action => 'users-page', me => 'boss', %$req }, count => $f );
        my $n = eval { decode_json( slurp($f) ) } or die 'no open count written';
        return ( $n, $r );
    };
    my ( $nu, $ru ) = $open->( { user => 'acct250' } );
    ok( $ru->{ok} && @{ $ru->{users} } == 1, 'user answered one row' );
    my ( $nf, $rf ) = $open->( { find => 'ct2', limit => 50 } );
    ok( $rf->{ok} && @{ $rf->{users} } == 50, 'find answered a page of 50' );
    my ( $nf5, $rf5 ) = $open->( { find => 'ct2', limit => 5 } );
    my ( $np, $rp ) = $open->( { limit => 50 } );
    for my $f ( sort keys %CAP ) {
        cmp_ok( $nu->{$f} // 0, '<=', $CAP{$f}, "user: $f opened at most $CAP{$f} times ($nu->{$f})" );
        cmp_ok( $nf->{$f} // 0, '<=', $CAP{$f}, "find: $f opened at most $CAP{$f} times ($nf->{$f})" );
        is( $nf->{$f} // 0, $nf5->{$f} // 0, "find: $f opened as often for 50 rows as for 5" );
        is( $nf->{$f} // 0, $np->{$f} // 0,  "find: $f opened as often as for an ordinary page of 50" );
    }
};

done_testing;

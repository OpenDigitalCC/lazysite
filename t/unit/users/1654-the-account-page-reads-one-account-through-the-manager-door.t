#!/usr/bin/perl
# SM1653: the account page's one read, on the server's side. The account editor is its own page
# (/manager/user?name=NAME) and reads the ONE account it shows with users-page and `user`, which
# also answers the groups its pickers are built from and who is asking. On a site of 683 accounts:
#
#   1. through the manager door (lazysite-manager-api.pl, action=users) as the operator, as a
#      manage_users holder who is not the operator, and as a delegate (create_sub_users): one
#      row, the account's own; `me` is the caller; the groups; no paging fields (no next_cursor,
#      no total); the same row as the same account on an ordinary page of the list
#   2. `sub_users`: the names of the accounts directly under it (managed_by, else created_by; an
#      account promoted to top level, managed_by empty, is not one), in the plain string sort
#   3. a name no page lists: ok, no row, and no sub_users (nothing of what is, or was, under it)
#   4. a caller who holds neither manage_users nor create_sub_users is refused, and the refusal
#      names no account and carries no row
#   5. the reads that ask for more than the account (limit, cursor, find) are not read with `user`
#   6. a rename answers the name the account now has (`user`): the tool keeps only [a-zA-Z0-9_.-]
#      of the name asked for (tools/lazysite-users.pl, cmd_rename), so 'Robert@Example.org' is
#      'RobertExample.org', 'Jo Bloggs' is 'JoBloggs' and 'a+b' is 'ab'; the account is there under
#      that name and not under the old one; a name with nothing left is refused and has no `user`
#
# To run this against a sabotaged copy of the tool, set SM1654_TOOL to the copy's path. The tool finds
# its lib/ beside itself (<dir>/../lib), so a copy must sit in a directory <x>/tools/ with <x>/lib a
# link to the repository's lib. (The manager session helper sets LAZYSITE_USERS_TOOL itself from its
# own object on every call, so that variable cannot be used from outside.)
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root run_child grant_caps);
use ManagerSession qw(new_site);

my $root = repo_root();
my $tool = "$root/tools/lazysite-users.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $tool ) unless -f $tool;
TestHelper::cannot_run('lazysite-manager-api.pl is missing') unless -f "$root/lazysite-manager-api.pl";

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $s = new_site( root => $root );
if ( length( $ENV{SM1654_TOOL} // '' ) ) {
    TestHelper::cannot_run("SM1654_TOOL names no file: $ENV{SM1654_TOOL}") unless -f $ENV{SM1654_TOOL};
    $s->{users} = $ENV{SM1654_TOOL};
}
my $d = $s->docroot;
$s->users( 'setup-sysop', '--user', 'boss' );
$s->add_user($_) for qw(op dele plain);
grant_caps( $d, 'op',    'ui', 'manage_users' );
grant_caps( $d, 'dele',  'ui', 'create_sub_users' );
grant_caps( $d, 'plain', 'ui' );

# 679 more accounts (with the four above: 683) of mixed shape (as t/unit/users/1646): lower case, capitals, dots, an @, a
# digit first. Three of them are the account's sub-accounts, one is promoted out of it, one hangs
# from a parent that is no account.
my ( @extra, %settings );
for my $i ( 1 .. 679 ) {
    my $n = $i % 5;
    my $name =
        $n == 0 ? sprintf( 'acct%03d',          $i )
      : $n == 1 ? sprintf( 'Member.Name%03d',   $i )
      : $n == 2 ? sprintf( 'n%03d@example.org', $i )
      : $n == 3 ? sprintf( '%dlives%03d',       $i % 10, $i )
      :           sprintf( 'ZED_%03d',          $i );
    push @extra, $name;
    $settings{$name} = { email => "x$i\@example.org", display_name => "Account $i" };
}
my $parent = 'Parent.Account@Example.org';
$extra[5] = $parent;
$settings{$parent} = { email => 'p@example.org' };
my @kids = @extra[ 20, 21, 23 ];
$settings{ $extra[20] }{managed_by} = $parent;
$settings{ $extra[20] }{created_by} = $parent;
$settings{ $extra[21] }{managed_by} = $parent;
$settings{ $extra[21] }{created_by} = 'boss';
$settings{ $extra[23] }{created_by} = $parent;                 # no managed_by: the creator is the parent
$settings{ $extra[22] }{created_by} = $parent;
$settings{ $extra[22] }{managed_by} = '';                      # promoted to top level
$settings{ $extra[30] }{created_by} = 'nobody.at.all';         # a parent that is no account
{
    open my $fh, '>>', "$d/lazysite/auth/users" or die $!;
    print {$fh} "$_:\$placeholder\$\n" for @extra;
    close $fh;
}
my $sfile = "$d/lazysite/auth/user-settings.json";
my $have  = -f $sfile ? ( eval { decode_json( do { local ( @ARGV, $/ ) = $sfile; <> } ) } || {} ) : {};
$have->{$_} = $settings{$_} for keys %settings;
spit( $sfile, encode_json($have) );

sub door { my ( $who, $p ) = @_; return $s->call( $who, 'users', body => $p, groups => 1 ) }
sub names { return [ map { $_->{user} } @{ $_[0]{users} || [] } ] }

my $page = door( 'boss', { action => 'users-page' } );    # unpaged: every account
ok( $page->{ok}, 'the whole list answered' ) or diag( explain $page );
is( scalar @{ $page->{users} }, 683, 'the site holds 683 accounts' );
my ($prow) = grep { $_->{user} eq $parent } @{ $page->{users} };
ok( $prow, 'the parent is among them' );

my %want_kids = map { $_ => 1 } @kids;
my @sorted_kids = sort keys %want_kids;
is( scalar @sorted_kids, 3, 'three accounts sit directly under the parent' ) or diag( explain \@kids );

for my $who ( [ boss => 'the operator' ], [ op => 'a manage_users holder who is not the operator' ], [ dele => 'a delegate' ] ) {
    my ( $user, $label ) = @$who;
    subtest "as $label" => sub {
        my $r = door( $user, { action => 'users-page', user => $parent } );
        ok( $r->{ok}, 'answered' ) or return diag( explain $r );
        is_deeply( names($r), [$parent], 'one row, the account\'s own, among 683' );
        is_deeply( $r->{users}[0], $prow, 'the row an ordinary page of the list gives for it' );
        is( $r->{me}, $user, 'me is the caller' );
        ok( ref $r->{groups} eq 'HASH' && keys %{ $r->{groups} }, 'the groups the pickers are built from' );
        ok( !exists $r->{next_cursor} && !exists $r->{total}, 'no paging fields: it is not a page of accounts' );
        is_deeply( $r->{sub_users}, \@sorted_kids, 'sub_users: the accounts directly under it, in the plain string sort' );
        ok( !( grep { $_ eq $extra[22] } @{ $r->{sub_users} } ), 'one promoted to top level (managed_by empty) is not one' );
        ok( !( grep { $_ eq $extra[30] } @{ $r->{sub_users} } ), 'nor one under another parent' );
    };
}

subtest 'a name no page lists: ok, no row, nothing of what hung from it' => sub {
    for my $name ( 'nobody.at.all', 'ghost', 'Parent.Account@example.org' ) {
        my $r = door( 'boss', { action => 'users-page', user => $name } );
        ok( $r->{ok}, "'$name': answered" ) or next;
        is_deeply( $r->{users}, [], "'$name': no row" );
        ok( !exists $r->{sub_users}, "'$name': no sub_users" );
    }
};

subtest 'an account with nothing under it: an empty sub_users' => sub {
    my $r = door( 'boss', { action => 'users-page', user => $extra[100] } );
    ok( $r->{ok}, 'answered' ) or return diag( explain $r );
    is_deeply( $r->{sub_users}, [], 'sub_users is the empty list' );
};

subtest 'a caller who may manage neither users nor sub-users is refused, with no row and no name' => sub {
    my $r = door( 'plain', { action => 'users-page', user => $parent } );
    ok( !$r->{ok}, 'refused' );
    ok( !exists $r->{users} && !exists $r->{sub_users} && !exists $r->{groups}, 'no row, no sub-accounts, no groups' );
    unlike( encode_json($r), qr/\Q$parent\E|\Q$kids[0]\E/, 'and the refusal names no account' );
    like( $r->{error} // '', qr/./, 'in words the page shows' );
};

subtest 'a rename answers the name the account now has' => sub {
    my %acct = map { $_ => 1 } grep { /\Aacct\d+\z/ } @extra;
    my @plain = ( sort keys %acct )[ 0 .. 6 ];
    my @cases = (
        [ 'Robert@Example.org' => 'RobertExample.org' ],
        [ 'Jo Bloggs'          => 'JoBloggs' ],
        [ 'a+b'                => 'ab' ],
        [ 'x@y z+w.org'        => 'xyzw.org' ],
        [ 'Mixed.Case_1-x'     => 'Mixed.Case_1-x' ],
        [ $plain[5]            => $plain[5] ],    # to its own name
    );
    for my $i ( 0 .. $#cases ) {
        my ( $to, $now ) = @{ $cases[$i] };
        my $old = $plain[$i];
        my $r = door( 'boss', { action => 'rename', username => $old, to => $to } );
        ok( $r->{ok}, "'$to': renamed" ) or next;
        is( $r->{user}, $now, "'$to': the answer names the account '$now'" );
        my $there = door( 'boss', { action => 'users-page', user => $r->{user} } );
        is_deeply( names($there), [$now], "'$now': the account is there under that name" );
        if ( $old ne $now ) {
            my $gone = door( 'boss', { action => 'users-page', user => $old } );
            is_deeply( $gone->{users}, [], "'$old': and not under the old name" );
        }
    }
    my $none = door( 'boss', { action => 'rename', username => $plain[6], to => '@@@ +' } );
    ok( !$none->{ok}, 'a name with nothing left of it is refused' );
    ok( !exists $none->{user}, 'and answers no name' );
    like( $none->{error} // '', qr/Invalid new username/, 'in the tool\'s words' );
    my $still = door( 'boss', { action => 'users-page', user => $plain[6] } );
    is_deeply( names($still), [ $plain[6] ], 'the account keeps its name' );
};

subtest 'limit, cursor and find are not read with user' => sub {
    my $plain = door( 'boss', { action => 'users-page', user => $parent } );
    for my $extra ( { limit => 5 }, { find => 'acct' }, { cursor => 'not-a-cursor' }, { limit => 5, find => 'zzz' } ) {
        my $r = door( 'boss', { action => 'users-page', user => $parent, %$extra } );
        is_deeply( $r, $plain, 'the same answer with ' . join( ', ', sort keys %$extra ) );
    }
};

# The "Move under" select is filled by one `list` (names only), asked when the control
# is first used. At this size: every name once, small, and quick, for each caller.
subtest '"Move under" is filled by `list`: 683 names, a small answer, quickly' => sub {
    for my $who ( [ boss => 'the operator' ], [ op => 'a manage_users holder' ], [ dele => 'a delegate' ] ) {
        my ( $user, $label ) = @$who;
        my $t0 = time;
        my $r  = $s->call( $user, 'users', body => { action => 'list' } );
        my $dt = time - $t0;
        ok( $r->{ok}, "$label: the list answered" ) or diag( explain $r );
        is( scalar @{ $r->{users} || [] }, 683, "$label: every account, once" );
        ok( !ref( $r->{users}[0] ), "$label: names, not rows" );
        my $bytes = length encode_json($r);
        ok( $bytes < 40_000, "$label: a small answer ($bytes bytes)" );
        ok( $dt < 5, "$label: quickly (${dt} s)" );
        diag("list at 683 accounts, $label: $bytes bytes in ${dt} s");
    }
};

done_testing;

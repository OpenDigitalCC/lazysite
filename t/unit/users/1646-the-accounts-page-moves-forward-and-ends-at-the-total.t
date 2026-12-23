#!/usr/bin/perl
# SM1646: the Users page's server half. On a site of 683 accounts the page read "More accounts
# loaded: 2400 of 683 shown": pages that repeated accounts, a count above the total. This holds
# the SERVER's answers on a site of that size: following next_cursor with limit 50 gives every
# account exactly once, in one order that does not change between calls, and ends.
#
#   1. the tool (--api), unpaged: the list's order is the plain string sort of the account names
#      (capitals before lower case, digits first; a linked account, one with created_by or
#      managed_by, sits where its NAME puts it, not under its parent)
#   2. the tool, limit 50 and each next_cursor to the end: 14 answers, 683 distinct accounts, the
#      unpaged list's order, `total` 683 on every answer, no next_cursor on the last, and the
#      first answer a second time is the same
#   3. the same through the manager door (lazysite-manager-api.pl, action=users) as the operator,
#      as a manage_users holder who is not the operator, and as a delegate (create_sub_users)
#   4. a cursor at the end of the list, or past it, is an empty page with no next_cursor, never a
#      page of accounts already given
#   5. a reload's own ask (limit = the number loaded, no cursor) is the first N of the same list
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root run_child grant_caps);
use ManagerSession qw(new_site);
use Lazysite::Paging;

my $root = repo_root();
my $tool = "$root/tools/lazysite-users.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $tool ) unless -f $tool;
TestHelper::cannot_run('lazysite-manager-api.pl is missing') unless -f "$root/lazysite-manager-api.pl";

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $s = new_site( root => $root );
my $d = $s->docroot;
$s->users( 'setup-sysop', '--user', 'boss' );
$s->add_user($_) for qw(op dele);
grant_caps( $d, 'op',   'ui', 'manage_users' );
grant_caps( $d, 'dele', 'ui', 'create_sub_users' );

# 680 more accounts of mixed shape, written to the stores directly (no password is hashed for
# them): lower case, capitals, dots, an @, a digit first, and linked ones (created_by / managed_by).
my ( @extra, %settings );
for my $i ( 1 .. 680 ) {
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
$settings{ $extra[$_] }{created_by} = $extra[ $_ - 1 ] for grep { $_ % 17 == 0 } 1 .. $#extra;
$settings{ $extra[$_] }{managed_by} = 'boss'            for grep { $_ % 29 == 0 } 1 .. $#extra;
{
    open my $fh, '>>', "$d/lazysite/auth/users" or die $!;
    print {$fh} "$_:\$placeholder\$\n" for @extra;
    close $fh;
}
# the tool's own settings store is read as written; add ours to what the tool made
my $sfile = "$d/lazysite/auth/user-settings.json";
my $have  = -f $sfile ? ( eval { decode_json( do { local ( @ARGV, $/ ) = $sfile; <> } ) } || {} ) : {};
$have->{$_} = $settings{$_} for keys %settings;
spit( $sfile, encode_json($have) );

sub tool {
    my ($p) = @_;
    my $out = run_child( [ $^X, $tool, '--api', '--docroot', $d ], stdin => encode_json($p), stderr => 'discard' )->{out};
    my $r   = eval { decode_json( $out // '' ) };
    return ref $r eq 'HASH' ? $r : { ok => 0, _raw => $out };
}

sub door {
    my ( $who, $p ) = @_;
    return $s->call( $who, 'users', body => $p, groups => 1 );
}

sub names { return [ map { $_->{user} } @{ $_[0]{users} || [] } ] }

# Follow next_cursor to the end with $ask->($body): ( \@answers ) or dies after 40.
sub follow {
    my ( $ask, $limit ) = @_;
    my ( @answers, $cursor );
    for ( 1 .. 40 ) {
        my $r = $ask->( { action => 'users-page', limit => $limit, ( defined $cursor ? ( cursor => $cursor ) : () ) } );
        push @answers, $r;
        last unless $r->{ok} && defined $r->{next_cursor};
        $cursor = $r->{next_cursor};
    }
    return \@answers;
}

my $all = tool( { action => 'users-page', me => 'boss' } );
ok( $all->{ok}, 'an unpaged users-page answered' ) or BAIL_OUT_FREE( explain $all );
my @order = @{ names($all) };
is( scalar @order, 683, 'the site holds 683 accounts' );
is( scalar keys %{ { map { $_ => 1 } @order } }, 683, 'and the unpaged list names each once' );
is_deeply( \@order, [ sort @order ], 'the list is the plain string sort of the account names' );
is_deeply( names( tool( { action => 'users-page', me => 'boss' } ) ), \@order, 'a second unpaged call lists the same order' );

sub check_walk {
    my ( $what, $answers ) = @_;
    my @pages = map { scalar @{ $_->{users} || [] } } @$answers;
    ok( !( grep { !$_->{ok} } @$answers ), "$what: every answer ok" ) or return diag( explain $answers->[-1] );
    is( scalar @$answers, 14, "$what: 14 answers" );
    is_deeply( \@pages, [ ( 50 ) x 13, 33 ], "$what: 13 pages of 50 and one of 33" );
    my @got = map { @{ names($_) } } @$answers;
    is( scalar @got, 683, "$what: 683 rows in all" );
    is( scalar keys %{ { map { $_ => 1 } @got } }, 683, "$what: no account twice" );
    is_deeply( \@got, \@order, "$what: the list's own order" );
    ok( ( !grep { ( $_->{total} // -1 ) != 683 } @$answers ), "$what: total is 683 on every answer" );
    ok( ( !grep { !defined $_->{next_cursor} } @$answers[ 0 .. 12 ] ), "$what: every answer but the last has a next_cursor" );
    ok( !exists $answers->[-1]{next_cursor}, "$what: the last has none" );
}

subtest 'the tool: limit 50 and each next_cursor to the end' => sub {
    my $w = follow( sub { tool( { %{ $_[0] }, me => 'boss' } ) }, 50 );
    check_walk( 'tool', $w );
    is_deeply( names( tool( { action => 'users-page', me => 'boss', limit => 50 } ) ), names( $w->[0] ), 'the first page asked again is the same page' );
};

for my $who ( [ boss => 'the operator' ], [ op => 'a manage_users holder who is not the operator' ], [ dele => 'a delegate' ] ) {
    my ( $user, $label ) = @$who;
    subtest "the manager door as $label" => sub {
        my $w = follow( sub { door( $user, $_[0] ) }, 50 );
        check_walk( $user, $w );
    };
}

subtest 'a cursor at or past the end is an empty page with no next_cursor' => sub {
    for my $off ( 683, 684, 700, 5000 ) {
        my $r = tool( { action => 'users-page', me => 'boss', limit => 50, cursor => Lazysite::Paging::encode( 'accounts', $off ) } );
        ok( $r->{ok}, "offset $off: answered" ) or next;
        is_deeply( $r->{users}, [], "offset $off: no accounts" );
        ok( !exists $r->{next_cursor}, "offset $off: no next_cursor" );
        is( $r->{total}, 683, "offset $off: the total is still given" );
    }
    my $door = door( 'op', { action => 'users-page', limit => 50, cursor => Lazysite::Paging::encode( 'accounts', 683 ) } );
    is_deeply( $door->{users}, [], 'through the door too' );
    ok( !exists $door->{next_cursor}, '... with no next_cursor' );
};

subtest 'a reload asks for as many as are loaded, from the start: the first N of the same list' => sub {
    for my $n (qw(50 100 250 500)) {
        my $r = tool( { action => 'users-page', me => 'boss', limit => $n } );
        is_deeply( names($r), [ @order[ 0 .. $n - 1 ] ], "limit $n, no cursor: the first $n" );
    }
    my $big = tool( { action => 'users-page', me => 'boss', limit => 500 } );
    my $rest = tool( { action => 'users-page', me => 'boss', limit => 500, cursor => $big->{next_cursor} } );
    is_deeply( [ @{ names($big) }, @{ names($rest) } ], \@order, 'a page of 500 and the page after it are the whole list, once' );
};

sub BAIL_OUT_FREE { diag(@_); return }

done_testing;

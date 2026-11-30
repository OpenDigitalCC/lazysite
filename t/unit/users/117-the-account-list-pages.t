#!/usr/bin/perl
# n919 (SM1361, "Paging"): the accounts page. The users tool's list,
# users-detail and users-page answer one page when called with `limit` or
# `cursor` (the contract in Lazysite::Paging), and every account, as they always
# did, when called with neither. `lazysite users list --limit N --cursor TOKEN`
# is the same contract at the command line.
use strict;
use warnings;
use Test::More;
use JSON::PP   qw(decode_json encode_json);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(site_tempdir run_child run_cmd);

my $tool = "$FindBin::Bin/../../../tools/lazysite-users.pl";

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $d = site_tempdir();
make_path("$d/lazysite/auth");
spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
spit( "$d/lazysite/auth/users",    "boss:x\n" );
run_cmd( $^X, $tool, '--docroot', $d, 'setup-sysop', '--user', 'boss' );
run_cmd( $^X, $tool, '--docroot', $d, 'add', sprintf( 'user%02d', $_ ), 'pw-0123456789-abc' ) for 1 .. 8;

sub api {
    my ($p) = @_;
    my $out = run_child( [ $^X, $tool, '--api', '--docroot', $d ],
        stdin => encode_json($p), stderr => 'discard' )->{out};
    return eval { decode_json($out) } // { _raw => $out };
}

my $everyone = api( { action => 'list' } );
my @names    = @{ $everyone->{users} || [] };
is( scalar @names, 9, 'nine accounts: the sysop and eight more' ) or diag explain $everyone;

subtest 'list: no limit is unchanged' => sub {
    ok( !exists $everyone->{next_cursor} && !exists $everyone->{total} && !exists $everyone->{limit},
        'every account, and no paging keys' );
};

for my $action (qw(list users-detail users-page)) {
    subtest "$action: pages" => sub {
        my $first = api( { action => $action, limit => 4, me => 'boss' } );
        ok( $first->{ok}, 'the first page' ) or diag explain $first;
        my $who = sub { [ map { ref $_ ? $_->{user} : $_ } @{ $_[0]{users} } ] };
        is_deeply( $who->($first), [ @names[ 0 .. 3 ] ], '...is the first four accounts, in order' );
        is( $first->{total}, 9, '...with the total' );
        ok( defined $first->{next_cursor}, '...and a next_cursor' );
        my $second = api( { action => $action, limit => 4, cursor => $first->{next_cursor}, me => 'boss' } );
        is_deeply( $who->($second), [ @names[ 4 .. 7 ] ], 'the next page carries on' );
        my $third = api( { action => $action, limit => 4, cursor => $second->{next_cursor}, me => 'boss' } );
        is_deeply( $who->($third), [ $names[8] ], 'the last page is the remainder' );
        ok( !exists $third->{next_cursor}, '...with no next_cursor' );
        my $bad = api( { action => $action, limit => 4, cursor => 'not-a-cursor', me => 'boss' } );
        ok( !$bad->{ok}, 'a bad cursor is refused' );
        is( $bad->{field}, 'cursor', '...naming cursor' );
        my $other = api( { action => $action, limit => 4, cursor => 'p1.Z3JvdXBzOjQ', me => 'boss' } );
        is( $other->{field}, 'cursor', "a cursor from another list is refused by the accounts" );
        my $neg = api( { action => $action, limit => 0, me => 'boss' } );
        is( $neg->{field}, 'limit', 'a limit of 0 is refused naming limit' );
    };
}

subtest 'users-page: a page keeps the whole group view, and settings only for its accounts' => sub {
    my $all  = api( { action => 'users-page', me => 'boss' } );
    my $page = api( { action => 'users-page', limit => 2, me => 'boss' } );
    is( scalar @{ $all->{users} }, 9, 'unpaged: every account' );
    is( scalar @{ $page->{users} }, 2, 'paged: two' );
    is_deeply( [ sort keys %{ $page->{groups} } ], [ sort keys %{ $all->{groups} } ],
        'the groups the page builds its pickers from are whole' );
    is( $page->{me}, 'boss', '...and the caller is still named' );
};

subtest 'the command line takes the same parameters' => sub {
    my $out = run_cmd( $^X, $tool, '--docroot', $d, 'list', '--limit', '4' );
    my @lines = split /\n/, $out;
    like( $lines[-1], qr/\(next page: --cursor (p1\.[\w-]+)\)/, 'a page ends with the cursor for the next' );
    my ($c) = $lines[-1] =~ /--cursor (\S+)\)/;
    my $next = run_cmd( $^X, $tool, '--docroot', $d, 'list', '--limit', '4', '--cursor', $c );
    my @n    = split /\n/, $next;
    like( $n[0], qr/\A\Q$names[4]\E\b/, 'and that cursor reaches the next accounts' );
    my $plain = run_cmd( $^X, $tool, '--docroot', $d, 'list' );
    my @p     = split /\n/, $plain;
    is( scalar @p, 9, 'list with no limit prints every account' );
    unlike( $plain, qr/next page/, '...and no cursor' );
};

done_testing;

#!/usr/bin/perl
# SM1656: a delegate (a caller who manages sub-accounts and is no operator) moves an account only
# within its own sub-tree. Through the manager door (lazysite-manager-api.pl, action=users), as
# t/unit/users/1654 does:
#
#   1. a delegate moves its sub-account under itself, under another of its sub-accounts, and
#      under a sub-account of that one (depth two): each is done
#   2. a delegate's move under another delegate, under that delegate's sub-account, under an
#      operator, or under a name that is no account is refused, the account stays where it was,
#      and the last of these gets the SAME words as the others: the refusal names no account
#   3. an operator makes each of those moves; only a name that is no account is refused
#   4. a manage_users holder who is not the operator is not confined either
#   5. the CLI with --actor is confined as the door is; with no actor it is the operator on the host
#   7. move_under is answered only to a confined caller: absent for the operator, for an operator by
#      the manager flag with no manage_users, for a manage_users holder, and for the tool with no actor
#   8. a delegate that sends actor or me naming someone else is confined as itself; no one moves an
#      account under its own descendant; an empty or missing parent is refused
#   6. users-page, asked for one account, answers `move_under`: the accounts the caller may move it
#      under (the caller and its sub-tree, less the account and its own sub-tree); a delegate
#      for an account it does not manage is answered an empty list
#
# To run this against a sabotaged copy of the tool, set SM1656_TOOL to the copy's path. The tool
# finds its lib/ beside itself (<dir>/../lib), so a copy must sit in a directory <x>/tools/ with
# <x>/lib a link to the repository's lib.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root grant_caps);
use ManagerSession qw(new_site);

my $root = repo_root();
TestHelper::cannot_run('lazysite-manager-api.pl is missing') unless -f "$root/lazysite-manager-api.pl";

my $s = new_site( root => $root );
if ( length( $ENV{SM1656_TOOL} // '' ) ) {
    TestHelper::cannot_run("SM1656_TOOL names no file: $ENV{SM1656_TOOL}") unless -f $ENV{SM1656_TOOL};
    $s->{users} = $ENV{SM1656_TOOL};
}
my $d = $s->docroot;
$s->users( 'setup-sysop', '--user', 'boss' );
$s->add_user($_) for qw(d1 d2 op flagop);
grant_caps( $d, 'flagop', 'ui', 'manager' );
grant_caps( $d, 'd1', 'ui', 'create_sub_users' );
grant_caps( $d, 'd2', 'ui', 'create_sub_users' );
grant_caps( $d, 'op', 'ui', 'manage_users' );

sub door { my ( $who, $p ) = @_; return $s->call( $who, 'users', body => $p, groups => 1 ) }

sub parent_of {
    my ($name) = @_;
    my $f = "$d/lazysite/auth/user-settings.json";
    my $all = eval { decode_json( do { local ( @ARGV, $/ ) = $f; <> } ) } || {};
    my $x = $all->{$name} || {};
    return exists $x->{managed_by} ? $x->{managed_by} : $x->{created_by};
}

sub make {
    my ( $by, $name ) = @_;
    my $r = door( $by, { action => 'account-create', username => $name, password => 'Correct-Horse-Battery-9' } );
    ok( $r->{ok}, "$by made $name" ) or diag( explain $r );
    return;
}

# d1 -> s1 -> s2; d1 -> s3; d2 -> t1
make( 'd1', 's1' );
make( 'd1', 's2' );
make( 'd1', 's3' );
make( 'd2', 't1' );
my $m = door( 'd1', { action => 'account-reassign', username => 's2', to => 's1' } );
ok( $m->{ok}, 'd1 put s2 under its own s1' ) or diag( explain $m );
is( parent_of('s2'), 's1', 's2 is under s1' );
is( parent_of('s3'), 'd1', 's3 is under d1' );

sub move { my ( $who, $to ) = @_; return door( $who, { action => 'account-reassign', username => 's3', to => $to } ) }

subtest 'a delegate moves its sub-account within its own sub-tree' => sub {
    for my $c ( [ s1 => 'under another of its sub-accounts' ], [ s2 => 'under a sub-account of that one (depth two)' ], [ d1 => 'under itself' ] ) {
        my ( $to, $label ) = @$c;
        my $r = move( 'd1', $to );
        ok( $r->{ok}, "$label: done" ) or diag( explain $r );
        is( parent_of('s3'), $to, "$label: s3 is under $to" );
    }
};

subtest 'a delegate cannot move it anywhere else, and the answers are the same' => sub {
    my %err;
    for my $c (
        [ d2    => 'under another delegate' ],
        [ t1    => 'under that delegate\'s sub-account' ],
        [ boss  => 'under an operator' ],
        [ op    => 'under a manage_users holder' ],
        [ ghost => 'under a name that is no account' ],
      )
    {
        my ( $to, $label ) = @$c;
        my $r = move( 'd1', $to );
        ok( !$r->{ok}, "$label: refused" ) or diag( explain $r );
        is( parent_of('s3'), 'd1', "$label: s3 has not moved" );
        $err{$to} = $r->{error} // '';
        like( $err{$to}, qr/./, "$label: in words" );
        unlike( $err{$to}, qr/\b(?:d2|t1|boss|op|ghost)\b/, "$label: the words name no account" );
    }
    my %same = map { $_ => 1 } values %err;
    is( scalar keys %same, 1, 'the same words for every one of them, an unknown name too' ) or diag( explain \%err );
    is( parent_of('t1'), 'd2', 'and t1 has not moved either' );
};

subtest 'a delegate moves only what it manages' => sub {
    my $r = door( 'd2', { action => 'account-reassign', username => 's3', to => 'd2' } );
    ok( !$r->{ok}, 'd2 may not take d1\'s s3 under itself' );
    is( parent_of('s3'), 'd1', 's3 has not moved' );
};

subtest 'an operator, and a manage_users holder, move it anywhere that is an account' => sub {
    for my $who ( 'boss', 'op' ) {
        for my $to (qw(d2 t1 boss op s1 s2 d1)) {
            my $r = move( $who, $to );
            ok( $r->{ok}, "$who: under $to" ) or diag( explain $r );
            is( parent_of('s3'), $to, "$who: s3 is under $to" );
        }
        my $r = move( $who, 'ghost' );
        ok( !$r->{ok}, "$who: under a name that is no account is refused" );
        like( $r->{error} // '', qr/not found/, "$who: because it is not found" );
        is( parent_of('s3'), 'd1', "$who: s3 is where the last move left it" );
    }
};

subtest 'the CLI: with --actor it is confined as the door is, without it is the host operator' => sub {
    my $cmd = sub {
        my ( $to, @more ) = @_;
        return join ' ', map { quotemeta } ( $^X, $s->{users}, '--docroot', $d, 'account-reassign', 's3', '--to', $to, @more );
    };
    my $c1 = $cmd->( 'd2', '--actor', 'd1' );
    my $o1 = qx($c1 2>&1);
    isnt( $? >> 8, 0, 'with --actor d1: under d2 refused' ) or diag($o1);
    is( parent_of('s3'), 'd1', 's3 has not moved' );
    my $c2 = $cmd->( 's1', '--actor', 'd1' );
    my $o2 = qx($c2 2>&1);
    is( $? >> 8, 0, 'with --actor d1: under s1 done' ) or diag($o2);
    is( parent_of('s3'), 's1', 's3 is under s1' );
    my $c3 = $cmd->('d2');
    my $o3 = qx($c3 2>&1);
    is( $? >> 8, 0, 'with no actor: under d2 done' ) or diag($o3);
    is( parent_of('s3'), 'd2', 's3 is under d2' );
    move( 'boss', 'd1' );
};

subtest 'users-page answers move_under: where the caller may move the account' => sub {
    my $mu = sub {
        my ( $who, $acct ) = @_;
        my $r = door( $who, { action => 'users-page', user => $acct } );
        ok( $r->{ok}, "$who asking for $acct: answered" ) or diag( explain $r );
        return $r->{move_under};
    };
    is_deeply( $mu->( 'd1', 's3' ), [qw(d1 s1 s2)], 'd1, for s3: itself and its sub-accounts' );
    is_deeply( $mu->( 'd1', 's1' ), [qw(d1 s3)],    'd1, for s1: not s1, and not s2 (under s1: a cycle)' );
    is_deeply( $mu->( 'd1', 's2' ), [qw(d1 s1 s3)], 'd1, for s2: not s2' );
    is_deeply( $mu->( 'd1', 't1' ), [],             'd1, for an account it does not manage: none' );
    is_deeply( $mu->( 'd2', 's3' ), [],             'd2, for d1\'s account: none' );
    is_deeply( $mu->( 'd2', 't1' ), ['d2'],         'd2, for t1: itself' );
};

subtest 'move_under is there for a confined caller and absent for any unconfined one' => sub {
    for my $c (
        [ boss   => 'the operator (the manager flag, and manage_users)' ],
        [ flagop => 'an operator by the manager flag who holds no manage_users' ],
        [ op     => 'a manage_users holder who is not the operator' ],
      )
    {
        my ( $who, $label ) = @$c;
        my $r = door( $who, { action => 'users-page', user => 's3' } );
        ok( $r->{ok} && @{ $r->{users} || [] } == 1, "$label: the account's row is answered" ) or diag( explain $r );
        ok( !exists $r->{move_under}, "$label: and no move_under" );
    }
    my $r = door( 'd1', { action => 'users-page', user => 's3' } );
    ok( exists $r->{move_under}, 'a delegate: move_under is there' );
    # the CLI as the host's operator: the request has no actor
    my $req = "$d/sm1656-req.json";
    open my $fh, '>', $req or die $!;
    print {$fh} encode_json( { action => 'users-page', user => 's3' } );
    close $fh;
    my $cmd = join ' ', map { quotemeta } ( $^X, $s->{users}, '--api', '--docroot', $d );
    my $out = qx($cmd < \Q$req\E 2>/dev/null);
    my $cli = eval { decode_json($out) } || {};
    ok( $cli->{ok}, 'the tool, called with no actor: answered' ) or diag($out);
    ok( !exists $cli->{move_under}, 'and no move_under' );
};

subtest 'a delegate sending an actor or a me of its own is still confined as itself' => sub {
    for my $extra ( { actor => 'local' }, { actor => 'boss' }, { actor => 'd2' }, { me => 'boss' }, { actor => 'local', me => 'd2' } ) {
        my $tag = join ',', map {"$_=$extra->{$_}"} sort keys %$extra;
        my $r = door( 'd1', { action => 'account-reassign', username => 's3', to => 'd2', %$extra } );
        ok( !$r->{ok}, "$tag: a move under another delegate is refused" ) or diag( explain $r );
        is( parent_of('s3'), 'd1', "$tag: s3 has not moved" );
        my $u = door( 'd1', { action => 'users-page', user => 's3', %$extra } );
        is_deeply( $u->{move_under}, [qw(d1 s1 s2)], "$tag: move_under is d1's own" );
    }
};

subtest 'nobody moves an account under its own descendant, or under nothing' => sub {
    # d1 -> s1 -> s2: s1 under s2 is a cycle
    for my $who ( 'd1', 'boss', 'op' ) {
        my $r = door( $who, { action => 'account-reassign', username => 's1', to => 's2' } );
        ok( !$r->{ok}, "$who: s1 under its own child s2 is refused" ) or diag( explain $r );
        like( $r->{error} // '', qr/cycle/, "$who: as a cycle" );
        is( parent_of('s1'), 'd1', "$who: s1 has not moved" );
        for my $to ( '', undef ) {
            my $e = door( $who, { action => 'account-reassign', username => 's3', ( defined $to ? ( to => $to ) : () ) } );
            ok( !$e->{ok}, "$who: " . ( defined $to ? 'an empty' : 'no' ) . ' parent is refused' ) or diag( explain $e );
            is( parent_of('s3'), 'd1', "$who: s3 has not moved" );
        }
    }
};

done_testing;

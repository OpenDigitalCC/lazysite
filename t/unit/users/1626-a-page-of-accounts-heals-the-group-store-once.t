#!/usr/bin/perl
# SM1626: a page of accounts is healed once, not once per account.
#
# The users tool heals the group store (_ensure_groups_seeded: the adoptions of a release,
# the manager group's top-up, the backfills) before it reads a group. users-page and
# users-detail healed once for the request and then called effective_settings per account,
# which healed again each time: a full pass over the group store per row, 8 to 9 s for the
# fifty rows of the Users page whatever the account count. They now heal once and derive
# each account without healing (_derive_settings); cmd_keys_list the same, at its first
# listed account. settings-get, a single account, is unchanged.
#
# Held here:
#   1. the heal pass runs the same number of times for 5 accounts as for 40, and once for
#      the whole request (counted at _ensure_groups_seeded_run, not timed);
#   2. what each account gets is what settings-get gives it - the heal-then-derive path
#      that has always served one account - on a fixture with created_by chains,
#      scope_independent, managed_by and a disabled account, so scope_ceiling and the
#      provenance fields are exercised.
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

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

# A module that counts the heal passes of the process it is loaded into, and writes the
# count to the file named by SM1626_COUNT when the process ends.
my $lib = site_tempdir();
make_path("$lib/mods");
spit( "$lib/mods/HealCount1626.pm", <<'PM');
package HealCount1626;
use strict;
use warnings;
my $n = 0;
INIT {
    no warnings 'redefine';
    my $orig = \&main::_ensure_groups_seeded_run;
    *main::_ensure_groups_seeded_run = sub { $n++; goto &$orig };
}
END {
    if ( open my $fh, '>', $ENV{SM1626_COUNT} ) { print {$fh} $n; close $fh }
}
1;
PM

sub fixture {
    my ($count) = @_;
    my $d = site_tempdir();
    make_path("$d/lazysite/auth");
    spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
    spit( "$d/lazysite/auth/users",    "boss:x\n" );
    run_child( [ $^X, $tool, '--docroot', $d, 'setup-sysop', '--user', 'boss' ], stderr => 'discard' );
    my ( %s, $u );
    open my $fh, '>>', "$d/lazysite/auth/users" or die $!;
    for my $i ( 1 .. $count ) {
        my $name = sprintf 'acct%03d', $i;
        print {$fh} "$name:\$placeholder\$\n";
        $s{$name} = { email => "$name\@example.org", display_name => "Account $i", comment => 'c' };
    }
    close $fh;
    # a created_by chain three deep, one emancipated, one with its own manager, one disabled
    $s{acct001}{created_by} = 'boss';
    $s{acct002}{created_by} = 'acct001';
    $s{acct003}{created_by} = 'acct002';
    $s{acct003}{created_at} = '2026-01-02T03:04:05Z';
    $s{acct004}{created_by} = 'acct002';
    $s{acct004}{scope_independent} = 1;
    $s{acct005}{created_by} = 'acct001';
    $s{acct005}{managed_by} = 'boss';
    $s{acct005}{disabled}   = 1;
    spit( "$d/lazysite/auth/user-settings.json", encode_json( \%s ) );
    return $d;
}

sub api {
    my ( $d, $p, %o ) = @_;
    my @cmd = ( $^X, ( $o{count} ? ( "-I$lib/mods", '-MHealCount1626' ) : () ), $tool, '--api', '--docroot', $d );
    local $ENV{SM1626_COUNT} = $o{count} if $o{count};
    my $out = run_child( \@cmd, stdin => encode_json($p), stderr => 'discard' )->{out};
    my $r   = eval { decode_json( $out // '' ) };
    return ref $r eq 'HASH' ? $r : { ok => 0, _raw => $out };
}

sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $x = <$fh>; close $fh; return $x }

sub api_with {
    my ( $script, $d, $p ) = @_;
    my $out = run_child( [ $^X, $script, '--api', '--docroot', $d ], stdin => encode_json($p), stderr => 'discard' )->{out};
    my $r = eval { decode_json( $out // '' ) };
    return ref $r eq 'HASH' ? $r : { ok => 0, _raw => $out };
}

sub heals {
    my ( $d, $p ) = @_;
    my $f = "$lib/count-$$.txt";
    unlink $f;
    my $r = api( $d, $p, count => $f );
    open my $fh, '<', $f or die "no heal count written for $p->{action}: $!";
    my $n = <$fh>;
    close $fh;
    return ( $n, $r );
}

my $small = fixture(5);
my $large = fixture(40);

for my $action (qw(users-page users-detail keys-list)) {
    subtest "$action: the heal pass runs once for the request, whatever the account count" => sub {
        my ( $n5,  $r5 )  = heals( $small, { action => $action, me => 'boss' } );
        my ( $n40, $r40 ) = heals( $large, { action => $action, me => 'boss' } );
        ok( $r5->{ok} && $r40->{ok}, 'both answered' ) or return diag( explain [ $r5, $r40 ] );
        is( $n40, $n5, 'the same number of passes at 41 accounts as at 6' );
        is( $n40, 1, q{and it is one: the request heals once} );
    };
}

subtest 'users-page: a paged request heals once too' => sub {
    my ( $n, $r ) = heals( $large, { action => 'users-page', limit => 10, me => 'boss' } );
    ok( $r->{ok}, 'answered' );
    is( scalar @{ $r->{users} }, 10, 'a page of ten' );
    my ( $n1, undef ) = heals( $small, { action => 'users-page', limit => 1, me => 'boss' } );
    is( $n, $n1, 'the same passes as for a page of one' );
};

subtest 'a store the heal would change: the new tool and the one before SM1626 answer and write the same' => sub {
    # The tool as it was before SM1626 (commit cb5c57fe2), into a file of its own. It finds
    # its modules through PERL5LIB, as the new one does.
    my $old = "$lib/old-users-tool.pl";
    my $src = run_child( [ 'git', '-C', repo_root(), 'show', 'cb5c57fe2:tools/lazysite-users.pl' ], stderr => 'discard' )->{out};
    ok( length( $src // '' ) > 1000, 'the tool before SM1626 is read from git' ) or return;
    spit( $old, $src );

    # A store from before the layer roles: analysts, lead-readers and cap-audit absent, with
    # no record that they were adopted, so the heal has roles to adopt on its first pass.
    my $a = fixture(12);
    my $gsf = "$a/lazysite/auth/groups-settings.json";
    my $gs  = decode_json( slurp($gsf) );
    delete @{$gs}{qw(analysts lead-readers cap-audit)};
    delete $gs->{$_}{seeded} for grep { ref $gs->{$_} eq 'HASH' } keys %$gs;
    spit( $gsf, encode_json($gs) );
    my %gone = map { $_ => 1 } qw(analysts lead-readers cap-audit);
    my @rows = grep { length } split /\n/, slurp("$a/lazysite/auth/groups");
    spit( "$a/lazysite/auth/groups",
        join( '', map { /^([^:]+):/ && !$gone{$1} ? "$_\n" : () } @rows ) );
    unlink "$a/lazysite/auth/bundles-adopted.json";
    ok( !decode_json( slurp($gsf) )->{analysts}, 'analysts is absent before the first read' );

    my $b = site_tempdir();
    run_child( [ 'cp', '-a', "$a/.", $b ], stderr => 'discard' );

    my $out_new = api_with( $tool, $a, { action => 'users-page', me => 'boss' } );
    my $out_old = api_with( $old,  $b, { action => 'users-page', me => 'boss' } );
    ok( $out_new->{ok} && $out_old->{ok}, 'both answered' ) or return diag( explain [ $out_new, $out_old ] );
    ok( decode_json( slurp($gsf) )->{analysts}, 'the read adopted analysts: the heal had work to do' );
    is_deeply( $out_new, $out_old, 'the decoded users-page answers are equal' );
    for my $file (qw(groups-settings.json bundles-adopted.json)) {
        my ( $x, $y ) = map { -f "$_/lazysite/auth/$file" ? decode_json( slurp("$_/lazysite/auth/$file") ) : undef } ( $a, $b );
        is_deeply( $x, $y, "$file written afterwards is equal" );
    }
    is( slurp("$a/lazysite/auth/groups"), slurp("$b/lazysite/auth/groups"), 'and so are the memberships' );
};

subtest 'each account is what settings-get gives it' => sub {
    for my $action (qw(users-page users-detail)) {
        my $all = api( $large, { action => $action, me => 'boss' } );
        ok( $all->{ok}, "$action answered" ) or return diag( explain $all );
        is( scalar @{ $all->{users} }, 41, 'every account' );
        my $bad = 0;
        for my $row ( @{ $all->{users} } ) {
            my $one = api( $large, { action => 'settings-get', username => $row->{user} } );
            $bad++ unless is_deeply( $row->{settings}, $one->{settings}, "$action: $row->{user}" );
        }
        is( $bad, 0, "$action: no account differs from settings-get" );
        my %by = map { $_->{user} => $_->{settings} } @{ $all->{users} };
        is_deeply( $by{acct003}{scope_ceiling}, [ 'acct002', 'acct001', 'boss' ], 'a created_by chain gives its ceiling' );
        is_deeply( $by{acct004}{scope_ceiling}, [], 'an emancipated account has none' );
        is( $by{acct005}{managed_by}, 'boss', 'managed_by is carried' );
        ok( $by{acct005}{disabled}, 'disabled is carried' );
    }
    my $page = api( $large, { action => 'users-page', me => 'boss' } );
    ok( ref $page->{users}[0]{roles} eq 'HASH' || ref $page->{users}[0]{roles} eq 'ARRAY' || defined $page->{users}[0]{roles},
        'users-page rows still carry their roles' );
};

done_testing;

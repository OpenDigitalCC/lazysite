#!/usr/bin/perl
# n919 (SM1361, "Paging"): the lists that grow page - data rows, a row's
# changes, a form's submissions, a file's versions, the content-history file
# list and the groups - on one contract (Lazysite::Paging): `limit` (default 50,
# at most 500) and an opaque `cursor`; the reply adds next_cursor, absent at the
# end, and a total where counting is cheap.
#
# Per list: the first page, the next page, the end, a bad cursor refused by name,
# and a call with no limit answered as it always was. The accounts are held in
# t/unit/users/117; the module in t/unit/lib/329.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use Cwd        ();
use JSON::PP   qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(dav_users_tool grant_caps run_child repo_root);
use Lazysite::Git ();
no warnings "once";

BEGIN {
    unless ( eval { require DBI; require DBD::SQLite; require YAML::PP; 1 } ) {
        require Test::More;
        Test::More::plan( skip_all => 'DBI / DBD::SQLite / YAML::PP not available' );
    }
}
use Lazysite::Manager::Data   ();
use Lazysite::Manager::Common ();
use Lazysite::Manager::Extensions ();
use Lazysite::Manager::Files  ();
use Lazysite::Manager::Groups ();
use Lazysite::Handlers        ();
use Lazysite::Auth::Acl       ();

my $root = repo_root();
my $d    = Cwd::realpath( tempdir( CLEANUP => 1 ) );
make_path( "$d/lazysite/auth", "$d/lazysite/db/rebuilds", "$d/lazysite/forms/submissions" );

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

spit( "$d/lazysite/lazysite.conf", "site_name: T\ngit_history: enabled\nextensions:\n  - extensions/data.pl\n" );
dav_users_tool( $d, 'add', 'alice', 'alice-pw-0123456789' );
grant_caps( $d, 'alice', qw(ui manage_data manage_content manage_forms read_submissions) );

$Lazysite::Manager::Common::DOCROOT     = $d;
$Lazysite::Manager::Data::DOCROOT       = $d;
$Lazysite::Manager::Data::auth_user     = 'alice';
$Lazysite::Manager::Files::DOCROOT      = $d;
$Lazysite::Manager::Files::LAZYSITE_DIR = "$d/lazysite";
$Lazysite::Manager::Files::auth_user    = 'alice';
$Lazysite::Auth::Acl::DOCROOT           = $d;
$Lazysite::Manager::Extensions::DOCROOT      = $d;
$Lazysite::Manager::Extensions::LAZYSITE_DIR = "$d/lazysite";
$Lazysite::Handlers::DOCROOT      = $d;
$Lazysite::Handlers::LAZYSITE_DIR = "$d/lazysite";

# Walk a list to its end with `$call->(cursor)`, returning ( \@all_entries, $pages ).
sub walk {
    my ( $call, $key, $limit ) = @_;
    my ( @all, $cursor, $pages );
    do {
        my $r = $call->( $limit, $cursor );
        die 'a page was refused: ' . encode_json($r) unless $r->{ok};
        push @all, @{ $r->{$key} };
        $cursor = $r->{next_cursor};
        $pages++;
    } while ( defined $cursor && $pages < 50 );
    return ( \@all, $pages );
}

sub bad_cursor_refused {
    my ( $call, $what ) = @_;
    my $r = $call->( 2, 'not-a-cursor' );
    ok( !$r->{ok}, "$what: a bad cursor is refused" );
    is( $r->{field}, 'cursor', "$what: ...naming cursor" );
    my $l = $call->( 'two', undef );
    ok( !$l->{ok} && ( $l->{field} // '' ) eq 'limit', "$what: a limit that is no number is refused naming limit" );
}

# --- data rows and a row's changes ---------------------------------------
my $DESC = "title: Things\nkey: slug\nfields:\n  slug:\n    type: text\n  name:\n    type: text\n";
subtest 'set up the table' => sub {
    ok( Lazysite::Manager::Data::action_data_table_save( 'things', $DESC )->{ok}, 'descriptor' );
    ok( Lazysite::Manager::Data::action_data_migrate('things')->{ok}, 'schema' );
    for my $n ( 1 .. 7 ) {
        my $r = Lazysite::Manager::Data::action_data_row_save( 'things', undef,
            { slug => sprintf( 's%02d', $n ), name => "Thing $n" } );
        ok( $r->{ok}, "row $n" ) or diag explain $r;
    }
};

subtest 'data-rows pages' => sub {
    my $call = sub { Lazysite::Manager::Data::action_data_rows( 'things', limit => $_[0], cursor => $_[1] ) };
    my $first = $call->( 3, undef );
    ok( $first->{ok}, 'the first page' ) or diag explain $first;
    is( scalar @{ $first->{rows} }, 3, '...holds the limit' );
    is( $first->{total}, 7, '...and the table total' );
    ok( defined $first->{next_cursor}, '...and a next_cursor' );
    my $second = $call->( 3, $first->{next_cursor} );
    is( scalar @{ $second->{rows} }, 3, 'the next page' );
    isnt( $second->{rows}[0]{slug}, $first->{rows}[0]{slug}, '...is other rows' );
    my ( $all, $pages ) = walk( $call, 'rows', 3 );
    is( $pages, 3, 'three pages of 3, 3, 1' );
    is_deeply( [ map { $_->{slug} } @$all ], [ map { sprintf 's%02d', $_ } 1 .. 7 ], 'every row once, in order' );
    my $last = $call->( 3, ( walk_cursor( $call, 2 ) ) );
    is( scalar @{ $last->{rows} }, 1, 'the last page holds the remainder' );
    ok( !exists $last->{next_cursor}, '...and has no next_cursor' );
    my $plain = Lazysite::Manager::Data::action_data_rows('things');
    is( scalar @{ $plain->{rows} }, 7, 'a call with no limit answers every row, as before' );
    ok( !exists $plain->{next_cursor} && !exists $plain->{limit}, '...with no paging keys added' );
    my $off = Lazysite::Manager::Data::action_data_rows( 'things', limit => 3, offset => 3 );
    is( $off->{rows}[0]{slug}, 's04', 'offset still works, as the manager sends it' );
    is( $off->{next_cursor}, $first->{next_cursor} && $call->( 3, $first->{next_cursor} )->{next_cursor},
        '...and gives the same position as a cursor' );
    my $both = Lazysite::Manager::Data::action_data_rows( 'things', limit => 3, offset => 3, cursor => $first->{next_cursor} );
    ok( !$both->{ok} && $both->{field} eq 'cursor', 'a cursor and an offset together are refused' );
    my $big = Lazysite::Manager::Data::action_data_rows( 'things', limit => 9999 );
    is( $big->{limit}, 500, 'a limit past the maximum is clamped to 500' );
    bad_cursor_refused( $call, 'data-rows' );
};

# The cursor that leads to page N+1 of a walk.
sub walk_cursor {
    my ( $call, $steps ) = @_;
    my $c;
    $c = $call->( 3, $c )->{next_cursor} for 1 .. $steps;
    return $c;
}

subtest 'data-row-changes pages' => sub {
    my $call = sub { Lazysite::Manager::Data::action_data_row_changes( 'things', limit => $_[0], cursor => $_[1] ) };
    my $first = $call->( 3, undef );
    ok( $first->{ok}, 'the first page' ) or diag explain $first;
    is( scalar @{ $first->{changes} }, 3, '...holds the limit' );
    ok( defined $first->{next_cursor}, '...and a next_cursor' );
    my ( $all, $pages ) = walk( $call, 'changes', 3 );
    is( scalar @$all, 7, 'all seven changes, once each' );
    is( scalar( keys %{ { map { $_->{id} => 1 } @$all } } ), 7, '...no change twice' );
    is( $pages, 3, 'in three pages' );
    my $end = $call->( 7, undef );
    ok( !exists $end->{next_cursor}, 'a page that ends the list has no next_cursor' );
    my $plain = Lazysite::Manager::Data::action_data_row_changes('things');
    is( scalar @{ $plain->{changes} }, 7, 'a call with no limit is as before' );
    ok( !exists $plain->{next_cursor}, '...with no paging keys' );
    bad_cursor_refused( $call, 'data-row-changes' );
};

# --- a form's submissions ------------------------------------------------
subtest 'form-submissions pages, newest first' => sub {
    spit( "$d/lazysite/forms/enquiry.conf", "targets:\n  - handler: to-file\n" );
    spit( "$d/lazysite/forms/submissions/enquiry.jsonl",
        join( '', map { qq({"n":"$_","note":"row $_"}\n) } 1 .. 7 ) );
    my $call = sub { Lazysite::Manager::Extensions::action_form_submissions( undef, 'enquiry', $_[0], $_[1] ) };
    my $first = $call->( 3, undef );
    ok( $first->{ok}, 'the first page' ) or diag explain $first;
    is_deeply( [ map { $_->{n} } @{ $first->{rows} } ], [ 5, 6, 7 ], '...is the newest three, in file order' );
    ok( defined $first->{next_cursor}, '...with a next_cursor' );
    is( $first->{total}, 7, '...and the store total' );
    my $second = $call->( 3, $first->{next_cursor} );
    is_deeply( [ map { $_->{n} } @{ $second->{rows} } ], [ 2, 3, 4 ], 'the next page is the three before' );
    my $third = $call->( 3, $second->{next_cursor} );
    is_deeply( [ map { $_->{n} } @{ $third->{rows} } ], [1], 'the last page is the oldest' );
    ok( !exists $third->{next_cursor}, '...and has no next_cursor' );
    ok( !$third->{truncated}, '...and is not truncated' );
    my $plain = Lazysite::Manager::Extensions::action_form_submissions( undef, 'enquiry' );
    is( scalar @{ $plain->{rows} }, 7, 'a call with no limit answers the store as before' );
    ok( !exists $plain->{next_cursor} && !exists $plain->{limit}, '...with no paging keys' );
    bad_cursor_refused( $call, 'form-submissions' );
};

# --- content history: one file's versions, and the file list --------------
subtest 'git-history and the content-history file list page' => sub {
    my $init = Lazysite::Git::init( $d, 'alice' );
    ok( $init->{ok}, 'history started' ) or diag $init->{error};
    Lazysite::Git::reset_cache();
    for my $n ( 1 .. 7 ) {
        spit( "$d/page.md", "v$n\n" );
        Lazysite::Git::commit_paths( $d, 'alice', "edit $n", 'page.md' );
    }
    for my $n ( 1 .. 5 ) {
        spit( "$d/other$n.md", "o$n\n" );
        Lazysite::Git::commit_paths( $d, 'alice', "create other$n", "other$n.md" );
    }
    my $call = sub { Lazysite::Manager::Files::action_git_history( 'page.md', 'alice', $_[0], $_[1] ) };
    my $first = $call->( 3, undef );
    ok( $first->{ok} && $first->{enabled}, 'the first page' ) or diag explain $first;
    is( scalar @{ $first->{versions} }, 3, '...holds the limit' );
    like( $first->{versions}[0]{subject}, qr/edit 7/, '...newest first' );
    ok( defined $first->{next_cursor}, '...with a next_cursor' );
    my $second = $call->( 3, $first->{next_cursor} );
    like( $second->{versions}[0]{subject}, qr/edit 4/, 'the next page carries on' );
    my ( $all, $pages ) = walk( $call, 'versions', 3 );
    is( scalar @$all, 7, 'every version once' );
    is( $pages, 3, '...in three pages' );
    my $end = $call->( 7, undef );
    ok( !exists $end->{next_cursor}, 'the end has no next_cursor' );
    my $plain = Lazysite::Manager::Files::action_git_history( 'page.md', 'alice' );
    is( scalar @{ $plain->{versions} }, 7, 'a call with no limit answers as before' );
    ok( !exists $plain->{next_cursor} && !exists $plain->{limit}, '...with no paging keys' );
    my $two = Lazysite::Manager::Files::action_git_history( 'page.md', 'alice', 2 );
    ok( defined $two->{next_cursor}, 'a limit alone is a paged call' );
    bad_cursor_refused( $call, 'git-history' );

    my $sum = sub { Lazysite::Manager::Files::action_git_history_summary( [], 'alice', $_[0], $_[1] ) };
    my $s1 = $sum->( 4, undef );
    ok( $s1->{ok}, 'the file list: first page' ) or diag explain $s1;
    is( scalar @{ $s1->{files} }, 4, '...holds the limit' );
    is( $s1->{total}, 6, '...total is the files' );
    is( $s1->{summary}{files}, 6, '...and the summary still describes every file, not the page' );
    ok( defined $s1->{next_cursor}, '...with a next_cursor' );
    my $s2 = $sum->( 4, $s1->{next_cursor} );
    is( scalar @{ $s2->{files} }, 2, 'the next page is the remainder' );
    ok( !exists $s2->{next_cursor}, '...and the end has no next_cursor' );
    my $sp = Lazysite::Manager::Files::action_git_history_summary( [], 'alice' );
    is( scalar @{ $sp->{files} }, 6, 'a call with no limit lists every file, as before' );
    ok( !exists $sp->{next_cursor}, '...with no paging keys' );
    bad_cursor_refused( $sum, 'git-history-summary' );
};

# --- groups ---------------------------------------------------------------
subtest 'groups-list pages' => sub {
    my $site = Cwd::realpath( tempdir( CLEANUP => 1 ) );
    make_path("$site/lazysite/auth");
    spit( "$site/lazysite/lazysite.conf", "site_name: T\n" );
    spit( "$site/lazysite/auth/users",    "boss:x\n" );
    run_child( [ $^X, "$root/tools/lazysite-users.pl", '--docroot', $site, 'setup-sysop', '--user', 'boss' ],
        stderr => 'discard' );
    local $Lazysite::Auth::Acl::DOCROOT = $site;
    my $call = sub { Lazysite::Manager::Groups::groups_list( actor => 'boss', limit => $_[0], cursor => $_[1] ) };
    my $plain = Lazysite::Manager::Groups::groups_list( actor => 'boss' );
    my $n     = @{ $plain->{groups} };
    cmp_ok( $n, '>', 6, "a fresh site has $n groups, enough to page" );
    ok( !exists $plain->{next_cursor} && !exists $plain->{total}, 'a call with no limit has no paging keys' );
    my $first = $call->( 5, undef );
    ok( $first->{ok}, 'the first page' ) or diag explain $first;
    is( scalar @{ $first->{groups} }, 5, '...holds the limit' );
    is( $first->{total}, $n, '...and the total' );
    ok( defined $first->{next_cursor}, '...and a next_cursor' );
    my ( $all, $pages ) = walk( $call, 'groups', 5 );
    is_deeply( [ map { $_->{name} } @$all ], [ map { $_->{name} } @{ $plain->{groups} } ],
        'the pages together are the whole list, in its order' );
    is( $pages, int( ( $n + 4 ) / 5 ), '...in the pages that many take' );
    my $last = $call->( 5, $first->{next_cursor} );
    my $end  = $call->( $n, undef );
    ok( !exists $end->{next_cursor}, 'a page that ends the list has no next_cursor' );
    bad_cursor_refused( $call, 'groups-list' );
    my $acct = Lazysite::Paging::encode( 'accounts', 2 );
    my $x    = $call->( 5, $acct );
    is( $x->{field}, 'cursor', 'a cursor from the accounts is refused by the groups' );
};

done_testing;

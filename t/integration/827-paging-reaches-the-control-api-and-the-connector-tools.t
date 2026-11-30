#!/usr/bin/perl
# n919 (SM1361, "Paging"): the paging contract is on both doors, as the doors are
# really called - the control API (a signed-in manager, and through the
# `_data_rows_unknown_parameters` gate that refuses a parameter the action does
# not declare) and the connector tools (MCP, whose input schema refuses a
# property it does not declare). Each list: a first page with next_cursor, the
# next page, the end, a bad cursor refused by name, and a call with no limit
# answered as it always was.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use JSON::PP       qw(encode_json decode_json);
use File::Path     qw(make_path);
use TestHelper     qw(repo_root run_child);
use ManagerSession qw(new_site);

BEGIN {
    eval { require DBI; require DBD::SQLite; require YAML::PP; 1 }
        or plan skip_all => 'DBI/DBD::SQLite/YAML::PP not available';
}
use Lazysite::Data::Tables qw(apply_schema insert_row);

my $root = repo_root();
local $ENV{LAZYSITE_PROCESSOR} = "$root/lazysite-processor.pl";

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my @ALL = qw(ui mcp api manage_users manage_data read_submissions manage_forms manage_content);
my $s   = new_site( root => $root,
    conf => "control_api_enabled: true\nmcp_enabled: true\nextensions:\n  - extensions/data.pl\n" );
my $d = $s->docroot;
$s->add_user( 'op',  'pw-op-0123456789' );
$s->add_user( 'mcs', 'pw-mcs-0123456789' );
$s->grant( 'op',  'g-op',  [@ALL], \@ALL );
$s->grant( 'mcs', 'g-mcs', [qw(mcp manage_users manage_data read_submissions)], \@ALL );
$s->users( 'group-set', 'g-op', 'manager', 'on' );

# Seven rows in a table, seven submissions in a form's store.
make_path( "$d/lazysite/db/tables", "$d/lazysite/forms/submissions" );
spit( "$d/lazysite/db/tables/things.yaml", "title: Things\npublic: true\nkey: slug\nfields:\n  slug:\n    type: text\n" );
apply_schema( $d, 'things' );
insert_row( $d, 'things', { slug => sprintf( 's%02d', $_ ) } ) for 1 .. 7;
spit( "$d/lazysite/forms/enquiry.conf", "targets:\n  - handler: to-file\n" );
spit( "$d/lazysite/forms/submissions/enquiry.jsonl", join( '', map { qq({"n":"$_"}\n) } 1 .. 7 ) );

my $tok = do {
    my $out = run_child( [ $^X, "$root/tools/lazysite-users.pl", '--api', '--docroot', $d ],
        stdin => encode_json( { action => 'token', username => 'mcs' } ), stderr => 'discard' )->{out};
    ( eval { decode_json($out) } || {} )->{token} // '';
};

sub api { my ( $action, $query ) = @_; $query //= q(); return $s->call( 'op', $action, query => "action=$action$query" ) }

sub mcp {
    my ( $tool, $args ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/call',
            params => { name => $tool, arguments => $args } } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER LAZYSITE_AUTH_TRUSTED HTTP_COOKIE LAZYSITE_USERS_TOOL)};
    $ENV{DOCUMENT_ROOT}      = $d;
    $ENV{REQUEST_METHOD}     = 'POST';
    $ENV{CONTENT_LENGTH}     = length $body;
    $ENV{HTTP_AUTHORIZATION} = "Bearer mcs:$tok";
    my $resp = run_child( [ $^X, "$root/lazysite-mcp.pl" ], stdin => $body, stderr => 'inherit' )->{out};
    my ($jb) = $resp =~ /\r?\n\r?\n(.*)/s;
    my $j = eval { decode_json( $jb // '' ) } || {};
    return { ok => 0, error => $j->{error}{message} } if $j->{error};
    return $j->{result}{structuredContent} || { ok => 0, error => 'no structured content' };
}

# The same checks through each door; $first/$next/$plain give the call.
sub check_list {
    my ( $what, $key, $first, $next, $plain, $bad, $total ) = @_;
    my $p1 = $first->();
    ok( $p1->{ok}, "$what: the first page" ) or diag explain $p1;
    is( scalar @{ $p1->{$key} || [] }, 3, "$what: ...holds the limit" );
    ok( defined $p1->{next_cursor}, "$what: ...and a next_cursor" );
    my $p2 = $next->( $p1->{next_cursor} );
    ok( $p2->{ok}, "$what: the next page" ) or diag explain $p2;
    my $c = $p1->{next_cursor};
    my $n;
    my @seen = ( @{ $p1->{$key} } );
    while ( defined $c && $n++ < 20 ) {
        my $r = $next->($c);
        push @seen, @{ $r->{$key} || [] };
        $c = $r->{next_cursor};
    }
    is( scalar @seen, $total, "$what: the pages together hold all $total, once" );
    my $all = $plain->();
    ok( $all->{ok} && !exists $all->{next_cursor}, "$what: a call with no limit has no next_cursor" ) or diag explain $all;
    my $b = $bad->();
    ok( !$b->{ok}, "$what: a bad cursor is refused" );
    is( $b->{field}, 'cursor', "$what: ...naming cursor" );
}

subtest 'the control API' => sub {
    check_list(
        'data-rows', 'rows',
        sub { api( 'data-rows', '&table=things&limit=3' ) },
        sub { api( 'data-rows', '&table=things&limit=3&cursor=' . $_[0] ) },
        sub { api( 'data-rows', '&table=things' ) },
        sub { api( 'data-rows', '&table=things&limit=3&cursor=nonsense' ) }, 7 );
    check_list(
        'form-submissions', 'rows',
        sub { api( 'form-submissions', '&form=enquiry&limit=3' ) },
        sub { api( 'form-submissions', '&form=enquiry&limit=3&cursor=' . $_[0] ) },
        sub { api( 'form-submissions', '&form=enquiry' ) },
        sub { api( 'form-submissions', '&form=enquiry&limit=3&cursor=nonsense' ) }, 7 );
    my $groups = api('groups-list');
    my $n      = @{ $groups->{groups} || [] };
    check_list(
        'groups-list', 'groups',
        sub { api( 'groups-list', '&limit=3' ) },
        sub { api( 'groups-list', '&limit=3&cursor=' . $_[0] ) },
        sub { api('groups-list') },
        sub { api( 'groups-list', '&limit=3&cursor=nonsense' ) }, $n );
    my $u1 = api( 'users', '&limit=1' );
    ok( $u1->{ok} && @{ $u1->{users} } == 1 && defined $u1->{next_cursor}, 'users (list): one page of one, with a next_cursor' )
        or diag explain $u1;
    my $ub = api( 'users', '&limit=1&cursor=nonsense' );
    is( $ub->{field}, 'cursor', 'users: a bad cursor is refused naming cursor' );
    my $dr = api( 'data-rows', '&table=things&limit=3&bogus=1' );
    is( $dr->{kind}, 'unknown-parameter', 'data-rows still refuses a parameter it does not declare' );
};

subtest 'the connector tools' => sub {
    check_list(
        'read_data_rows', 'rows',
        sub { mcp( 'read_data_rows', { table => 'things', limit => 3 } ) },
        sub { mcp( 'read_data_rows', { table => 'things', limit => 3, cursor => $_[0] } ) },
        sub { mcp( 'read_data_rows', { table => 'things' } ) },
        sub { mcp( 'read_data_rows', { table => 'things', limit => 3, cursor => 'nonsense' } ) }, 7 );
    check_list(
        'read_form_submissions', 'rows',
        sub { mcp( 'read_form_submissions', { form => 'enquiry', limit => 3 } ) },
        sub { mcp( 'read_form_submissions', { form => 'enquiry', limit => 3, cursor => $_[0] } ) },
        sub { mcp( 'read_form_submissions', { form => 'enquiry' } ) },
        sub { mcp( 'read_form_submissions', { form => 'enquiry', limit => 3, cursor => 'nonsense' } ) }, 7 );
    # A connector grant is confined: it lists the groups it is in and the ones it created.
    mcp( 'set_group', { group => "mk$_", caps => {} } ) for 1 .. 6;
    my $groups = mcp('list_groups');
    my $n      = @{ $groups->{groups} || [] };
    check_list(
        'list_groups', 'groups',
        sub { mcp( 'list_groups', { limit => 3 } ) },
        sub { mcp( 'list_groups', { limit => 3, cursor => $_[0] } ) },
        sub { mcp('list_groups') },
        sub { mcp( 'list_groups', { limit => 3, cursor => 'nonsense' } ) }, $n );
};

done_testing;

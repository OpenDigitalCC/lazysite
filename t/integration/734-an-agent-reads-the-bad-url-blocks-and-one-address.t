#!/usr/bin/perl
# n851 (SM1445 R2): an agent holding manage_config reads the bad-URL blocker - the
# blocked addresses (when, how many hits, the path that tripped each, or who blocked it by
# hand), the site's own patterns and the built-ins switched off - and asks whether ONE
# address is blocked and why. READ ONLY: nothing unblocks, nothing resets a counter. The
# same answer over the control API (`bad-url-blocks`, with `ip`) and MCP
# (`list_bad_url_blocks`); a grant confined to some domains is refused (addresses are every
# visitor's); a blocked-address store that exists and cannot be read is a fault, never an
# empty list (ruling 206); and the hit counters, which the manager does not show, are not
# in the answer.
#
# Sabotage: restore the one-line `blocks => list_blocks(...)` branch and the per-address,
# the patterns and the fault subtests fail; the MCP subtests fail with the tool removed.
# The old code had neither the tool nor the `ip` question.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use JSON::PP     qw(encode_json decode_json);
use MIME::Base64 qw(encode_base64);
use File::Path   qw(make_path);
use TestHelper   qw(repo_root run_child);
use ManagerSession qw(new_site);
use Lazysite::BadUrl ();

my $root = repo_root();
TestHelper::cannot_run( 'a file the repository ships is missing: ' . "$root/lazysite-manager-api.pl" ) unless -f "$root/lazysite-manager-api.pl";
local $ENV{LAZYSITE_PROCESSOR} = "$root/lazysite-processor.pl";

my @ALL = qw(api ui mcp manage_users manage_config manage_content manage_domains);

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $s = new_site( root => $root,
    conf => "control_api_enabled: true\nmcp_enabled: true\nbad_url_extra: /secret-scan,/old-trap\n"
        . "bad_url_builtin_off: console/, .php\n" );
my $d = $s->docroot;
make_path( "$d/lazysite/cache", "$d/sites/mine" );
spit( "$d/sites/mine/index.md", "# mine\n" );

# One automatic block (the counter wrote it) and one by hand.
my $now = time;
spit( "$d/lazysite/cache/bad-url-blocked.json", encode_json( {
    '198.51.100.7' => { since => $now - 600, count => 12, path => '/.env' },
} ) );
Lazysite::BadUrl::block( $d, '198.51.100.9', by => 'someone' );
# The hit counters: not shown by the manager, so not by an agent.
spit( "$d/lazysite/cache/bad-url-hits.json", encode_json( { '203.0.113.5' => [ $now - 5, $now - 3 ] } ) );

$s->add_user('op');
$s->grant( 'op', 'g-op', [ 'ui', 'manage_users', 'manage_config', 'manage_domains' ], \@ALL );
my %CHAN = ( tkc => [ 'api', 'manage_config' ], mkc => [ 'mcp', 'manage_config' ], tkn => [ 'api', 'manage_content' ],
    mkn => [ 'mcp', 'manage_content' ], tks => [ 'api', 'manage_config' ], mks => [ 'mcp', 'manage_config' ] );
for my $u ( sort keys %CHAN ) {
    $s->add_user( $u, "pw-$u-0123456789" );
    $s->grant( $u, "g-$u", $CHAN{$u}, \@ALL );
}
{
    my $out = $s->call( 'op', 'domain-add', body => { host => 'mine.example.org', content_root => 'sites/mine' } );
    ok( $out->{ok}, 'setup: a domain' ) or diag explain $out;
    ok( $s->call( 'op', 'domain-set', body => { host => 'mine.example.org', key => 'allowed_groups', value => 'g-tks, g-mks' } )->{ok},
        'setup: tks and mks are confined to it' );
}

sub uapi {
    my ($p) = @_;
    my $out = run_child( [ $^X, "$root/tools/lazysite-users.pl", '--api', '--docroot', $d ],
        stdin => encode_json($p), stderr => 'inherit' )->{out};
    return eval { decode_json($out) } // {};
}
my %tok = map { $_ => ( uapi( { action => 'token', username => $_ } )->{token} // '' ) } sort keys %CHAN;

sub api {
    my ( $who, $query ) = @_;
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_X_CSRF_TOKEN LAZYSITE_USERS_TOOL)};
    $ENV{DOCUMENT_ROOT}      = $d;
    $ENV{HTTP_AUTHORIZATION} = 'Basic ' . encode_base64( "$who:$tok{$who}", '' );
    $ENV{QUERY_STRING}       = $query;
    $ENV{REQUEST_METHOD}     = 'GET';
    $ENV{CONTENT_LENGTH}     = 0;
    my ( $out, $err ) = @{ run_child( [ $^X, "$root/lazysite-manager-api.pl" ], stdin => '' ) }{qw(out err)};
    my ($jb) = $out =~ /\r?\n\r?\n(.*)/s;
    return eval { decode_json( $jb // '' ) } // { _raw => $out, _err => $err };
}

sub mcp {
    my ( $who, $tool, $args ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/call',
            params => { name => $tool, arguments => $args } } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER LAZYSITE_AUTH_TRUSTED HTTP_COOKIE LAZYSITE_USERS_TOOL)};
    $ENV{DOCUMENT_ROOT}      = $d;
    $ENV{REQUEST_METHOD}     = 'POST';
    $ENV{CONTENT_LENGTH}     = length $body;
    $ENV{HTTP_AUTHORIZATION} = "Bearer $who:$tok{$who}";
    my $resp = run_child( [ $^X, "$root/lazysite-mcp.pl" ], stdin => $body, stderr => 'inherit' )->{out};
    my ($jb) = $resp =~ /\r?\n\r?\n(.*)/s;
    my $j = eval { decode_json( $jb // '' ) } || {};
    return { ok => 0, error => $j->{error}{message} } if $j->{error};
    my $sc = $j->{result}{structuredContent};
    return $sc if ref $sc eq 'HASH';
    my $txt = $j->{result}{content}[0]{text} // '';
    return eval { decode_json($txt) } // { ok => 0, error => $txt };
}

my $api_list = api( 'tkc', 'action=bad-url-blocks' );
my $mcp_list = mcp( 'mkc', 'list_bad_url_blocks', {} );

subtest 'the list: the same on both doors' => sub {
    ok( $api_list->{ok}, 'the control API answers' ) or diag explain $api_list;
    ok( $mcp_list->{ok}, 'MCP answers' )             or diag explain $mcp_list;
    is_deeply( [ sort keys %{ $api_list->{blocks} } ], [ '198.51.100.7', '198.51.100.9' ], 'both blocked addresses' );
    is( $api_list->{blocks}{'198.51.100.7'}{count}, 12,     'the hits that tripped the counter' );
    is( $api_list->{blocks}{'198.51.100.7'}{path},  '/.env', 'and the path' );
    is( $api_list->{blocks}{'198.51.100.9'}{by},    'someone', 'a hand block says who' );
    is_deeply( $api_list->{extra},       [ '/secret-scan', '/old-trap' ], 'the site\'s own patterns' );
    is_deeply( $api_list->{builtin_off}, [ 'console/', '.php' ],          'the built-ins switched off, in the built-in order' );
    is_deeply( $mcp_list->{blocks}, $api_list->{blocks}, 'MCP lists the same blocks' );
    is_deeply( [ @{$mcp_list}{qw(extra builtin_off)} ], [ @{$api_list}{qw(extra builtin_off)} ], '...and the same settings' );
    unlike( encode_json($api_list), qr/203\.0\.113\.5|hits/, 'the hit counters, which the manager does not show, are not in it' );
};

subtest 'one address: blocked or not, and why' => sub {
    my $auto = api( 'tkc', 'action=bad-url-blocks&ip=198.51.100.7' );
    ok( $auto->{ok} && $auto->{blocked}, 'an automatic block is blocked' ) or diag explain $auto;
    is( $auto->{count}, 12, 'with its hit count' );
    like( $auto->{why}, qr/^blocked by the bad-URL counter: 12 probe hits, the last on \/\.env$/, 'and why, in a sentence' );
    ok( !exists $auto->{by}, 'no hand-block account on an automatic one' );

    my $hand = mcp( 'mkc', 'list_bad_url_blocks', { ip => '198.51.100.9' } );
    ok( $hand->{ok} && $hand->{blocked}, 'a hand block is blocked (MCP)' ) or diag explain $hand;
    is( $hand->{by}, 'someone', 'by whom' );
    like( $hand->{why}, qr/^blocked by hand by someone$/, 'and why' );

    my $none = api( 'tkc', 'action=bad-url-blocks&ip=192.0.2.1' );
    ok( $none->{ok} && !$none->{blocked}, 'an address that is not blocked is said not to be' ) or diag explain $none;
    is( $none->{why}, 'not blocked', 'and says so' );
    ok( !exists $none->{blocks}, 'and the answer is about that address only' );

    my $hits_only = api( 'tkc', 'action=bad-url-blocks&ip=203.0.113.5' );
    ok( !$hits_only->{blocked}, 'an address with hits but under the threshold is not blocked' );
    unlike( encode_json($hits_only), qr/\b2\b.*hit|hits/, 'and its hit count is not disclosed' );

    my $bad = api( 'tkc', 'action=bad-url-blocks&ip=' . '10.0.0.0%2F8' );
    ok( !$bad->{ok}, 'a range is refused: one address at a time' ) or diag explain $bad;
    like( $bad->{error} // '', qr/is not an address/, '...and says so' );
    ok( !mcp( 'mkc', 'list_bad_url_blocks', { ip => 'not an ip' } )->{ok}, 'the same on MCP' );
};

subtest 'read only: nothing here changes a block' => sub {
    my $before = Lazysite::BadUrl::list_blocks($d);
    api( 'tkc', 'action=bad-url-blocks&ip=198.51.100.7' );
    mcp( 'mkc', 'list_bad_url_blocks', { ip => '198.51.100.9' } );
    mcp( 'mkc', 'list_bad_url_blocks', {} );
    is_deeply( Lazysite::BadUrl::list_blocks($d), $before, 'the store is as it was' );
    my $tools = do {
        my $b = encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/list', params => {} } );
        local %ENV = %ENV;
        delete @ENV{qw(HTTP_X_REMOTE_USER LAZYSITE_AUTH_TRUSTED HTTP_COOKIE LAZYSITE_USERS_TOOL)};
        $ENV{DOCUMENT_ROOT} = $d; $ENV{REQUEST_METHOD} = 'POST'; $ENV{CONTENT_LENGTH} = length $b;
        $ENV{HTTP_AUTHORIZATION} = "Bearer mkc:$tok{mkc}";
        my $resp = run_child( [ $^X, "$root/lazysite-mcp.pl" ], stdin => $b, stderr => 'inherit' )->{out};
        my ($jb) = $resp =~ /\r?\n\r?\n(.*)/s;
        my $j = eval { decode_json( $jb // '' ) } || {};
        +{ map { $_->{name} => $_ } @{ $j->{result}{tools} || [] } };
    };
    ok( $tools->{list_bad_url_blocks}, 'the read is a tool the grant is offered' );
    ok( $tools->{list_bad_url_blocks}{annotations}{readOnlyHint}, '...annotated read-only' );
    ok( !( grep { /unblock/ } keys %{$tools} ), 'and no MCP tool unblocks an address' );
};

subtest 'who may read' => sub {
    ok( !api( 'tkn', 'action=bad-url-blocks' )->{ok}, 'a content-only token is refused' );
    ok( !mcp( 'mkn', 'list_bad_url_blocks', {} )->{ok}, 'and a content-only grant' );
    my $c1 = api( 'tks', 'action=bad-url-blocks' );
    ok( !$c1->{ok} && ( $c1->{error} // '' ) =~ /changes the whole instance|instance/i, 'a token confined to a domain is refused: the addresses are every visitor\'s' )
        or diag explain $c1;
    my $c2 = mcp( 'mks', 'list_bad_url_blocks', {} );
    ok( !$c2->{ok} && ( $c2->{error} // '' ) =~ /changes the whole instance|instance/i, 'and a confined MCP grant' ) or diag explain $c2;
    ok( $s->call( 'op', 'bad-url-blocks' )->{ok}, 'the manager (cookie) page still lists them' );
};

subtest 'a store that cannot be read is a fault, not an empty list' => sub {
    spit( "$d/lazysite/cache/bad-url-blocked.json", '{not json' );
    my $r = api( 'tkc', 'action=bad-url-blocks' );
    ok( !$r->{ok} && ( $r->{kind} // '' ) eq 'store-uninspectable', 'the API says the store cannot be inspected' ) or diag explain $r;
    like( $r->{error} // '', qr/not valid JSON.*bad-url-blocked\.json/, '...names the file and what is wrong' );
    my $m = mcp( 'mkc', 'list_bad_url_blocks', { ip => '198.51.100.7' } );
    ok( !$m->{ok}, 'a question about one address is not answered "not blocked" either' ) or diag explain $m;
    unlink "$d/lazysite/cache/bad-url-blocked.json";
    ok( api( 'tkc', 'action=bad-url-blocks' )->{ok}, 'an absent store is an empty list: nothing is blocked' );
};

done_testing;

#!/usr/bin/perl
# SM1499 (follow-up 2): EVERY ANSWER FROM THE MANAGER API, THE CONTROL API AND MCP
# CARRIES `Cache-Control: no-store, private`.
#
# The sites agent saw a signed-in manager-API whoami at 200 and an anonymous one at 401,
# both with no Cache-Control and no ETag: nothing told a shared cache not to keep an
# answer that is one caller's. The header is the one the manager pages send
# (lazysite-processor/output.pm). It is set in one place per door - door_headers() in
# Lazysite::Manager::Common (the manager API and the control API are one script, and its
# two emitters respond() and _emit_json() both call it) and _door_headers() in
# lazysite-mcp.pl - and this holds each door's signed-in answer, its refusals and its
# errors to it.
use strict;
use warnings;
use Test::More;
use JSON::PP     qw(encode_json decode_json);
use MIME::Base64 ();
use FindBin;
use lib "$FindBin::Bin/../lib", "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root env_passthrough run_child);
use ManagerSession;

plan skip_all => 'running as root - file modes do not bind' if $> == 0;

my $root = repo_root();
my $ms   = ManagerSession::new_site( root => $root,
    conf => "site_name: T\ncontrol_api_enabled: true\nmcp_enabled: true\n" );
my $d = $ms->docroot;

$ms->users( 'setup-sysop', '--user', 'ada' );
$ms->users( 'add',         'agent', 'pw123456789-long-enough' );
$ms->users( 'group-add',   'agent', 'agents' );
$ms->users( 'group-set',   'agents', $_, 'on' ) for qw(api mcp manage_content);
$ms->users( 'set',         'agent', 'ui', 'off' );
my ($tok) = $ms->users( 'token', 'agent' ) =~ /^(lzs_\S+)/m;
ok( $tok, 'the agent holds a real credential' ) or TestHelper::cannot_run('no token');

# One answer: ( status, header block ).
sub parse { my ($out) = @_; my ($st) = $out =~ /^Status:\s*(\d+)/m; my ($head) = split /\r?\n\r?\n/, $out // '', 2; return ( $st // 0, $head // '' ) }

sub manager {
    my ( $q, %o ) = @_;
    local %ENV = ( env_passthrough(), DOCUMENT_ROOT => $d,
        REQUEST_METHOD => $o{method} // 'GET', QUERY_STRING => $q,
        ( $o{auth} ? ( HTTP_AUTHORIZATION => $o{auth} ) : () ) );
    return parse( scalar qx($^X \Q$root/lazysite-manager-api.pl\E 2>/dev/null) );
}
my $good = 'Basic ' . MIME::Base64::encode_base64( "agent:$tok", '' );
my $bad  = 'Basic ' . MIME::Base64::encode_base64( 'agent:lzs_not-the-token', '' );

sub mcp {
    my ( $method, $params, %o ) = @_;
    my $verb = $o{verb} // 'POST';
    my $body = encode_json( { jsonrpc => '2.0', id => 1, method => $method, params => $params || {} } );
    local %ENV = ( env_passthrough(), DOCUMENT_ROOT => $d, REQUEST_METHOD => $verb,
        CONTENT_LENGTH => length $body, ( $o{auth} ? ( HTTP_AUTHORIZATION => $o{auth} ) : () ) );
    return parse( run_child( [ $^X, "$root/lazysite-mcp.pl" ], stdin => $body, stderr => 'inherit' )->{out} );
}

my $NS = qr/^Cache-Control:\s*no-store, private\r?$/mi;

sub held {
    my ( $label, $status, $head, $want ) = @_;
    is( $status, $want, "$label: HTTP $want" ) if defined $want;
    like( $head, $NS, "$label: Cache-Control: no-store, private" ) or diag $head;
    is( scalar( () = $head =~ /^Cache-Control:/mgi ), 1, "$label: and once" );
}

subtest 'the manager API and the control API (one script)' => sub {
    held( 'a signed-in token whoami',    manager( 'action=whoami', auth => $good ), 200 );
    held( 'a bad token (a refusal)',     manager( 'action=whoami', auth => $bad ),  400 );
    held( 'no credential (a refusal)',   manager('action=whoami'), 401 );
    my ( $st, $head ) = manager( 'action=no-such-action', auth => $good );
    cmp_ok( $st, '>=', 400, 'an action that does not exist is an error' );
    like( $head, $NS, 'an unknown action: Cache-Control: no-store, private' );
    ( $st, $head ) = manager( 'action=whoami', method => 'OPTIONS' );
    like( $head, $NS, 'the OPTIONS refusal, which has its own emitter: Cache-Control: no-store, private' ) or diag "status $st\n$head";
};

subtest 'MCP' => sub {
    held( 'a signed-in tool call',        mcp( 'tools/call', { name => 'whoami', arguments => {} }, auth => "Bearer agent:$tok" ), 200 );
    held( 'discovery',                    mcp( 'initialize', { protocolVersion => '2025-03-26' } ), 200 );
    held( 'a bad token (a refusal)',      mcp( 'tools/call', { name => 'whoami', arguments => {} }, auth => 'Bearer agent:lzs_not-the-token' ), 401 );
    held( 'no credential (a refusal)',    mcp( 'tools/call', { name => 'whoami', arguments => {} } ), 401 );
    my ( $st, $head ) = mcp( 'tools/call', { name => 'no_such_tool', arguments => {} }, auth => "Bearer agent:$tok" );
    like( $head, $NS, 'an unknown tool (a JSON-RPC error): Cache-Control: no-store, private' ) or diag "status $st\n$head";
    ( $st, $head ) = mcp( 'tools/list', {}, verb => 'GET' );
    like( $head, $NS, 'a method the door does not take (405): Cache-Control: no-store, private' ) or diag "status $st\n$head";
};

done_testing();

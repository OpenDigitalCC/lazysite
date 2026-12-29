#!/usr/bin/perl
# SM1686: THE ENGINE TAKES THE MANAGER'S CHANGE OF THE PUBLIC SWITCH AT ONCE.
#
# The real control API (lazysite-manager-api.pl) sets `mcp_public` and its limits with
# `config-set`, and between each change the real MCP door (lazysite-mcp.pl) and the real
# processor (/.well-known/ai-partner) are asked, each a fresh process as a request is.
# Nothing is restarted and no file is touched but through config-set.
#
# How the engine reads the switch (found, not assumed): the door reads `mcp_public` with
# Lazysite::Util::service_enabled once per request process, the processor reads it from
# its held copy of lazysite.conf, which is keyed by the file's identity and re-read when
# the file changes (SM1633), and the limits are read from the file on every charge by
# Lazysite::PublicCalls::limits. No cache outlives a request except that held copy.
#
# Held: switch on - the anonymous listing carries the public tool, the call runs, and the
# discovery document says "public_tools": true; switch back off - the listing does not,
# the call is the 401 it always was, and the document says false; a limit set by
# config-set is the limit the next anonymous call meets.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use JSON::PP       qw(decode_json encode_json);
use MIME::Base64   qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                     qw(site_tempdir repo_root run_child run_processor grant_caps);
use Lazysite::Manager::Extensions  qw(action_extension_enable action_extension_disable);
use Lazysite::Extensions::Declared qw(unmirror);

delete $ENV{LAZYSITE_LOG_LEVEL};
my $root = repo_root();
my $F    = JSON::PP::false;
my $M    = 'ProbeSwitch';

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }

my $d    = site_tempdir();
my $base = dirname($d);
make_path( "$d/lazysite/auth", "$base/extensions/probe/lib/$M" );
spit( "$d/lazysite/lazysite.conf", "site_name: T\ncontrol_api_enabled: true\nmcp_enabled: true\n" );

my $desc = {
    id => 'probe', name => 'Probe', contract => 1,
    config_file => 'lazysite/probe.conf', config_schema => [ { key => 'note', label => 'Note', type => 'text' } ],
    owns => { capabilities => [],
        hooks => { api_actions => [ {
                    name => 'probe-lookup', mcp => 'probe_lookup', handler => "${M}::Actions::lookup",
                    gate => 'PUBLIC', public_reason => 'the test says so', title => 'Look a thing up',
                    params => [ { name => 'q', in => 'query', required => 1 } ],
                    description  => 'Look a thing up by a word.',
                    input_schema => { type => 'object', properties => { q => { type => 'string' } },
                        required => ['q'], additionalProperties => $F },
                } ] } },
};
my $json = JSON::PP->new->canonical->ascii->encode($desc);
$json =~ s/'/'\\''/g;
spit( "$base/extensions/probe.pl", "#!/usr/bin/perl\nprint q'$json' if \@ARGV && \$ARGV[0] eq '--describe';\nexit 0;\n" );
chmod 0755, "$base/extensions/probe.pl" or die $!;
spit( "$base/extensions/probe/lib/$M/Actions.pm", <<"PM" );
package ${M}::Actions;
use strict; use warnings;
sub lookup { my (\$p, \$c) = \@_; return { ok => 1, q => \$p->{q} } }
1;
PM
$Lazysite::Manager::Extensions::DOCROOT = $d;
unmirror();
ok( action_extension_enable('extensions/probe.pl')->{ok}, 'the probe extension, which declares one public tool, is on' );

sub uapi {
    my ($p) = @_;
    my $out = run_child( [ $^X, "$root/tools/lazysite-users.pl", '--api', '--docroot', $d ],
        stdin => encode_json($p), stderr => 'inherit' )->{out};
    return eval { decode_json($out) } // {};
}
uapi( { action => 'add', username => 'strong', password => 'x-long-enough' } );
grant_caps( $d, 'strong', 'manage_config', 'api', 'manage_services' );
my $tok = uapi( { action => 'token', username => 'strong' } )->{token};
ok( $tok, 'a token that holds manage_config and manage_services' ) or do { done_testing(); exit };

sub config_set {
    my ( $k, $v ) = @_;
    local %ENV = %ENV;
    my $body = encode_json( { key => $k, value => $v } );
    delete $ENV{HTTP_X_REMOTE_USER};
    $ENV{DOCUMENT_ROOT}       = $d;
    $ENV{REQUEST_METHOD}      = 'POST';
    $ENV{QUERY_STRING}        = 'action=config-set';
    $ENV{CONTENT_LENGTH}      = length $body;
    $ENV{HTTP_AUTHORIZATION}  = 'Basic ' . encode_base64( "strong:$tok", '' );
    my $out = run_child( [ $^X, "$root/lazysite-manager-api.pl" ], stdin => $body )->{out};
    my ($jb) = $out =~ /\r?\n\r?\n(.*)/s;
    return eval { decode_json( $jb // '' ) } // { _raw => $out };
}

my $rpc = 0;

sub mcp {
    my ( $method, $params ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => ++$rpc, method => $method, params => $params // {} } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_AUTHORIZATION REDIRECT_HTTP_AUTHORIZATION)};
    $ENV{DOCUMENT_ROOT}  = $d;
    $ENV{REQUEST_METHOD} = 'POST';
    $ENV{CONTENT_LENGTH} = length $body;
    $ENV{REMOTE_ADDR}    = '192.0.2.77';
    $ENV{HTTP_HOST}      = 'site.example';
    my $r = run_child( [ $^X, "-I$root/lib", "$root/lazysite-mcp.pl" ], stdin => $body );
    my ($jb)     = $r->{out} =~ /\r?\n\r?\n(.*)/s;
    my ($status) = $r->{out} =~ /^Status: (\d+)/m;
    return ( eval { decode_json( $jb // '' ) } // { _raw => $r->{out} }, $status // 200 );
}

sub listed {
    my ($resp) = mcp('tools/list');
    return [ sort map { $_->{name} } @{ $resp->{result}{tools} || [] } ];
}

sub lookup {
    my ($resp, $st) = mcp( 'tools/call', { name => 'probe_lookup', arguments => { q => 'zebra' } } );
    my $t = $resp->{result}{content}[0]{text} // '';
    return ( $st, eval { decode_json($t) } // {}, $resp );
}

sub public_tools {
    my ($raw) = run_processor( $d, '/.well-known/ai-partner' ) =~ /\r?\n\r?\n(.*)/s;
    my $doc = eval { decode_json( $raw // '' ) } // {};
    return $doc->{public_tools};
}

# --- the switch is off: the door and the document are as they always were --------
{
    is_deeply( listed(), [qw(describe_capabilities whoami)], 'switch absent: the anonymous listing is the two introspection tools' );
    my ($st) = lookup();
    is( $st, 401, 'and the public tool is the 401 it always was' );
    ok( JSON::PP::is_bool( public_tools() ) && !public_tools(), 'and ai-partner says public_tools false' );
}

# --- the manager turns it on: the door opens at once ----------------------------
{
    my $r = config_set( mcp_public => 'true' );
    ok( $r->{ok}, 'config-set mcp_public true' ) or diag explain $r;
    is_deeply( listed(), [qw(describe_capabilities probe_lookup whoami)], 'the anonymous listing now carries the public tool' );
    my ( $st, $res ) = lookup();
    is( $st, 200, 'the anonymous call is answered' );
    is( $res->{q}, 'zebra', 'and the handler ran' );
    ok( JSON::PP::is_bool( public_tools() ) && public_tools(), 'and ai-partner says "public_tools": true' );
}

# --- a limit set by the manager is the limit the next call meets ---------------
{
    ok( config_set( mcp_public_read_per_hour => '2' )->{ok}, 'config-set mcp_public_read_per_hour 2' );
    my @r = map { [ lookup() ] } 1 .. 3;
    # One call was made above and counted: the second of this run is the last the hour allows.
    ok( !$r[0][2]{error} && $r[0][1]{q}, 'one more call is within the site limit' );
    ok( $r[1][2]{error}, 'the next is refused by the limit the manager set' )
        or diag explain $r[1][2];
    like( $r[1][2]{error}{message} // '', qr/limit|hour|many/i, 'and says why' );
    ok( config_set( mcp_public_read_per_hour => '' )->{ok}, 'config-set clears it' );
    is( ( lookup() )[0], 200, 'and the default limit is back at once' );
}

# --- the manager turns it off: the door closes at once --------------------------
{
    my $r = config_set( mcp_public => 'false' );
    ok( $r->{ok}, 'config-set mcp_public false' ) or diag explain $r;
    is_deeply( listed(), [qw(describe_capabilities whoami)], 'the anonymous listing is the two introspection tools again' );
    my ($st) = lookup();
    is( $st, 401, 'and the public tool is the 401' );
    ok( JSON::PP::is_bool( public_tools() ) && !public_tools(), 'and ai-partner says "public_tools": false' );
}

# --- config-read says which extensions offer public tools, as they declare --------
{
    my $read = sub {
        local %ENV = %ENV;
        delete $ENV{HTTP_X_REMOTE_USER};
        $ENV{DOCUMENT_ROOT}      = $d;
        $ENV{REQUEST_METHOD}     = 'GET';
        $ENV{QUERY_STRING}       = 'action=config-read';
        $ENV{CONTENT_LENGTH}     = 0;
        $ENV{HTTP_AUTHORIZATION} = 'Basic ' . encode_base64( "strong:$tok", '' );
        my $out = run_child( [ $^X, "$root/lazysite-manager-api.pl" ], stdin => '' )->{out};
        my ($jb) = $out =~ /\r?\n\r?\n(.*)/s;
        return eval { decode_json( $jb // '' ) } // {};
    };
    is_deeply( $read->()->{public_offer}, { on => ['Probe'], off => [] }, 'extension on: config-read names it as it declares itself' );
    ok( action_extension_disable('extensions/probe.pl')->{ok}, 'the extension is switched off' );
    is_deeply( $read->()->{public_offer}, { on => [], off => ['Probe'] }, 'extension off: config-read names it among those that are off' );
    ok( action_extension_enable('extensions/probe.pl')->{ok}, 'and on again' );
}

# --- the public tools extension's message points at the Config page ---------------
{
    my $status = sub {
        my $r = run_child( [ $^X, "-I$root/lib", "-I$root/extensions/publictools/lib", "$root/extensions/publictools.pl",
                '--action', 'status', '--docroot', $d ] );
        return eval { decode_json( $r->{out} ) } // { _raw => $r->{out} };
    };
    my $off = $status->()->{message} // '';
    like( $off, qr/mcp_public\) is off.*Config page/, 'switch off: the extension says the switch is turned on on the Config page' ) or diag $off;
    unlike( $off, qr/lazysite\.conf/, 'and does not send the operator to the conf file' );
    config_set( mcp_public => 'true' );
    like( $status->()->{message} // '', qr/mcp_public\) is on\z/, 'switch on: it says on' );
    config_set( mcp_public => 'false' );
}

# --- and on once more, to show the first opening was not luck ------------------
{
    ok( config_set( mcp_public => 'on' )->{ok}, 'config-set mcp_public on' );
    is( ( lookup() )[0], 200, 'the door is open' );
    ok( public_tools(), 'and the document says so' );
    like( slurp("$d/lazysite/lazysite.conf"), qr/^mcp_public: true$/m, 'the file holds true, whatever spelling was sent' );
}

done_testing();

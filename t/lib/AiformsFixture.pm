package AiformsFixture;

# SM1578: THE FIXTURE THE AI FORMS TESTS SHARE. A site with the engine's real
# extension enabled and its hook index built, accounts made through the users tool
# (each with a token), and the two real doors - the MCP server and the control API
# - run as children with a verified bearer, as in production. A test that only
# needs a handler's logic calls it in process with aif_ctx().
use strict;
use warnings;
use File::Path   qw(make_path);
use JSON::PP     qw(decode_json encode_json);
use MIME::Base64 qw(encode_base64);
use Exporter 'import';
use TestHelper qw(site_tempdir repo_root run_child link_engine_extensions build_site_index);

our @EXPORT_OK = qw(aif_site aif_account aif_mcp aif_tool aif_api aif_put_form aif_ctx aif_slurp aif_audit_lines
    aif_error_log aif_users aif_bug_form);

my %TOKEN;    # "$docroot\0$user" => token
our $LAST_ERR = '';

sub _spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

sub aif_slurp {
    my ($p) = @_;
    open my $fh, '<', $p or return '';
    local $/;
    my $t = <$fh>;
    close $fh;
    return $t // '';
}

# A site with the extension on. %o: conf => extra lines for lazysite.conf (the
# extension's own settings, an off switch), off => 1 to leave it off in the conf
# while the index still lists it.
sub aif_site {
    my (%o) = @_;
    my $d = site_tempdir();
    link_engine_extensions($d);
    make_path( "$d/lazysite/auth", "$d/lazysite/logs" );
    my $on = "site_name: T\ncontrol_api_enabled: true\nmcp_enabled: true\nextensions:\n  - extensions/aiforms.pl\n";
    _spit( "$d/lazysite/lazysite.conf", $on . ( $o{conf} // '' ) );
    _spit( "$d/lazysite/auth/.secret", 'c' x 64 );
    chmod 0600, "$d/lazysite/auth/.secret";
    build_site_index($d);
    return $d;
}

sub aif_users {
    my ( $d, @args ) = @_;
    my $root = repo_root();
    my $r    = run_child( [ $^X, "-I$root/lib", "$root/tools/lazysite-users.pl", '--docroot', $d, @args ], stderr => 'merge' );
    return $r->{out};
}

# An account in the given groups, each group holding the given capabilities, with
# a token. Returns the token.
sub aif_account {
    my ( $d, $user, $groups, $caps ) = @_;
    my $root = repo_root();
    aif_users( $d, 'add', $user, 'pw123456789-long-enough' );
    for my $g ( @{ $groups || [] } ) {
        aif_users( $d, 'group-add', $user, $g );
        aif_users( $d, 'group-set', $g, $_, 'on' ) for @{ $caps || [] };
    }
    my $r = run_child( [ $^X, "-I$root/lib", "$root/tools/lazysite-users.pl", '--api', '--docroot', $d ],
        stdin => encode_json( { action => 'token', username => $user } ), stderr => 'inherit' );
    my $t = eval { decode_json( $r->{out} )->{token} } // '';
    die "no token for $user\n" unless length $t;
    $TOKEN{"$d\0$user"} = $t;
    return $t;
}

my $rpc = 0;

sub aif_mcp {
    my ( $d, $who, $method, $params ) = @_;
    my $root = repo_root();
    my $body = encode_json( { jsonrpc => '2.0', id => ++$rpc, method => $method, params => $params // {} } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE LAZYSITE_USERS_TOOL)};
    $ENV{DOCUMENT_ROOT}  = $d;
    $ENV{REQUEST_METHOD} = 'POST';
    $ENV{CONTENT_LENGTH} = length $body;
    $ENV{REMOTE_ADDR}    = '203.0.113.9';
    if ( defined $who ) { $ENV{HTTP_AUTHORIZATION} = "Bearer $who:" . ( $TOKEN{"$d\0$who"} // '' ) }
    else                { delete $ENV{HTTP_AUTHORIZATION} }
    my $r = run_child( [ $^X, "-I$root/lib", "$root/lazysite-mcp.pl" ], stdin => $body );
    $LAST_ERR = $r->{err} // '';
    my ($jb) = $r->{out} =~ /\r?\n\r?\n(.*)/s;
    return eval { decode_json( $jb // '' ) } // { _raw => $r->{out}, _err => $r->{err} };
}

# One tools/call, answered as the tool's own result hash; a refusal by the door
# (no capability, unknown tool) comes back as { _rpc_error => {...} }.
sub aif_tool {
    my ( $d, $who, $name, $args ) = @_;
    my $resp = aif_mcp( $d, $who, 'tools/call', { name => $name, arguments => $args // {} } );
    return { _rpc_error => $resp->{error} } if $resp->{error};
    my $t = $resp->{result}{content}[0]{text} // '';
    return eval { decode_json($t) } // { _text => $t, _resp => $resp };
}

sub aif_api {
    my ( $d, $who, $action, $body, $query ) = @_;
    my $root = repo_root();
    my $json = defined $body ? encode_json($body) : undef;
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_X_CSRF_TOKEN LAZYSITE_USERS_TOOL)};
    $ENV{DOCUMENT_ROOT}      = $d;
    $ENV{HTTP_AUTHORIZATION} = 'Basic ' . encode_base64( "$who:" . ( $TOKEN{"$d\0$who"} // '' ), '' );
    $ENV{QUERY_STRING}       = $query // "action=$action";
    $ENV{REQUEST_METHOD}     = defined $json ? 'POST'       : 'GET';
    $ENV{CONTENT_LENGTH}     = defined $json ? length $json : 0;
    $ENV{REMOTE_ADDR}        = '203.0.113.9';
    my $r = run_child( [ $^X, "-I$root/lib", "$root/lazysite-manager-api.pl" ], stdin => ( $json // '' ) );
    $LAST_ERR = $r->{err} // '';
    my ($jb)     = $r->{out} =~ /\r?\n\r?\n(.*)/s;
    my ($status) = $r->{out} =~ /^Status: (\d+)/m;
    my $data = eval { decode_json( $jb // '' ) } // { _raw => $r->{out}, _err => $r->{err} };
    $data->{_status} = $status // 200;
    return $data;
}

# A form definition, written where the extension reads it.
sub aif_put_form {
    my ( $d, $form ) = @_;
    make_path("$d/lazysite/aiforms/forms");
    _spit( "$d/lazysite/aiforms/forms/$form->{name}.json", JSON::PP->new->canonical->encode($form) );
    return $form;
}

# The context a door builds for a handler, for a test that calls one in process.
sub aif_ctx {
    my ( $d, $user, %o ) = @_;
    return {
        docroot => $d, user => $user, groups => $o{groups} // [], caps => $o{caps} // {},
        ip => '203.0.113.9', channel => $o{channel} // 'mcp', extension => 'aiforms',
        ( defined $o{now} ? ( now => $o{now} ) : () ),
    };
}

sub aif_audit_lines { return split /\n/, aif_slurp( $_[0] . '/lazysite/logs/audit.log' ) }
# What the last door child wrote to its error stream (log_event prints there).
sub aif_error_log { return $LAST_ERR }

# A bug-report form of the shape the plan gives, open to the group `reporters`.
sub aif_bug_form {
    my (%o) = @_;
    return {
        name => $o{name} // 'bug-report', title => 'A bug in lazysite', purpose => 'Report a fault in lazysite', rev => 4,
        groups => $o{groups} // ['reporters'],
        instructions => 'Ask your person what went wrong. Leave out passwords, tokens and keys.',
        fields => [
            { name => 'version',    label => 'Version',          type => 'version',  required => 1, ask => 'Run lazysite --version.' },
            { name => 'error_text', label => 'Exact error text', type => 'longtext', required => 1, max => 4000 },
            { name => 'retries',    label => 'Times retried',    type => 'integer' },
            { name => 'repeatable', label => 'Repeatable',       type => 'bool' },
            { name => 'severity',   label => 'Severity',         type => 'choice',   choices => [qw(low medium high)] },
            { name => 'summary',    label => 'Summary',          type => 'text',     required => 1 },
        ],
        agent_instructions => 'Now answer for yourself, not your person.',
        agent_fields       => [
            { name => 'category', type => 'choice', choices => [qw(documentation install errors tools other)], required => 1 },
            { name => 'area',     type => 'text',     max => 40,   required => 1 },
            { name => 'text',     type => 'longtext', max => 4000, required => 1 },
        ],
    };
}

1;

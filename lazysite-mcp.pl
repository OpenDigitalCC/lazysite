#!/usr/bin/perl
# lazysite-mcp.pl - SM076: a remote MCP server exposing lazysite SITE
# MAINTENANCE as tools an AI client (Claude.ai custom connector, Claude
# Desktop/Code) can call. Streamable-HTTP JSON-RPC over a single endpoint
# (POST = client->server request + JSON response; GET = 405 in v1, no SSE).
#
# Auth (v1): a static bearer token presented as `Authorization: Bearer
# <partner-id>:<lzs_ token>` - the same credential the control API verifies, so
# capabilities + per-file ACLs apply identically. (OAuth 2.1 is a documented
# v2; Claude.ai connectors accept a static bearer today.) A token client is
# never a manager operator, so per-file ACLs bind it exactly as over WebDAV.
#
# The tools are thin wrappers over the shared Lazysite::* action handlers; this
# script owns only the transport, the bearer auth, and the per-tool capability
# gate. It deliberately exposes maintenance verbs (files, theming, permissions),
# not the manager-only operations (user admin, secrets).
use strict;
use warnings;
use JSON::PP       ();
use File::Basename qw(dirname);
use IPC::Open2;

BEGIN {
    require Cwd;
    require File::Basename;
    # SM1078: then the docroot's ../lib, where install.pl puts it whatever
    # --cgibin was (one rule in every script a cgi-bin runs, t/lint/263).
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    my $doc = $ENV{DOCUMENT_ROOT} || $ENV{REDIRECT_DOCUMENT_ROOT} || '';
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib", ( length $doc ? "$doc/../lib" : () ) ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
}
use Lazysite::Timing (); # SM1144: first of ours, so its load phase covers the modules below
use Lazysite::Json qw(encode_json decode_json); # n879 (SM1497): the doors' one JSON helper
use Lazysite::Util           qw(log_event);
use Lazysite::Paths          ();
use Lazysite::Audit          qw(audit_log);
use Lazysite::Capabilities   qw(describe);
use Lazysite::Auth::OAuth    ();
use Lazysite::Auth::Verify   ();              # SM685: verify in-process, no subprocess
# n879: Lazysite::Manager::Files is loaded lazily (below)
use Lazysite::Auth::Acl qw(_acl_denied);    # SM1308: read_file's question, per search hit
# n879: Lazysite::Manager::Themes is loaded lazily (below)
# n879: Lazysite::Manager::Nav is loaded lazily (below)
# n879: Lazysite::Manager::Layouts is loaded lazily (below)
# n879: Lazysite::Manager::Domains is loaded lazily (below)
# n879: Lazysite::Manager::Groups is loaded lazily (below)  # SM1050: list_groups, set_group; SM1387: delete_group
# n879: Lazysite::Manager::AddressProfiles is loaded lazily (below)    # SM1138: list_address_profiles
# n879: Lazysite::Manager::Data is loaded lazily (below)
# n879: Lazysite::Manager::PageCopy is loaded lazily (below) # SM1354: copy_page, publish_copy, discard_copy
# n879: Lazysite::Manager::SitePackage is loaded lazily (below)
# n879: Lazysite::Manager::Extensions is loaded lazily (below)
# SM918: the one notice reader, shared with the control API
# n879: Lazysite::Manager::Notices is loaded lazily (below)
# n879: Lazysite::Manager::BadUrl is loaded lazily (below) # SM1445: the blocker's list read and pattern add, one implementation with the control API
# n879: Lazysite::Handlers is loaded lazily (below)               # SM842: handlers, bindings, the schedule
# n879 (SM1497): a Manager module is compiled when an action that needs it runs, not on every call.
# The names are the ones each `use` imported; t/unit/manager checks every one is still in its module.
use Lazysite::Manager::Lazy
    'Lazysite::Handlers'                 => [qw()],
    'Lazysite::Manager::AddressProfiles' => [qw()],
    'Lazysite::Manager::BadUrl'          => [qw()],
    'Lazysite::Manager::Data'            => [qw()],
    'Lazysite::Manager::Domains'         => [qw()],
    'Lazysite::Manager::Extensions' => [qw(action_form_submissions action_form_submission action_form_list)],
    'Lazysite::Manager::Files' => [qw(action_list action_read action_save action_delete action_save_binary copy_target_refusal action_move action_acl_get action_acl_set action_acl_remove action_git_history action_git_history_summary action_git_show action_git_restore)],
    'Lazysite::Manager::Groups' => [qw()],
    'Lazysite::Manager::Layouts' => [qw(action_layouts_manifest action_layout_install action_layout_delete action_layouts_available)],
    'Lazysite::Manager::Nav'         => [qw(action_nav_read action_nav_save)],
    'Lazysite::Manager::Notices'     => [qw()],
    'Lazysite::Manager::PageCopy'    => [qw()],
    'Lazysite::Manager::SitePackage' => [qw(package_create apply_and_configure)],
    'Lazysite::Manager::Themes' => [qw(action_theme_activate action_layout_activate action_cache_invalidate _read_active_layout_and_theme action_themes_list_all action_theme_tokens action_create_theme action_theme_copy action_theme_upload _record_theme_creator theme_config_issues _layout_declared_tokens _theme_config_tokens _token_mismatch _token_warning_list)];
no warnings 'once'; # n879: the script sets variables of modules that load later; they are not declared yet
use Lazysite::Lang             qw(set_members);
use Lazysite::Validate         ();               # SM887 F2: the engine owns validation
use Lazysite::ControlApi::Actions ();            # SM943: the twins' annotations
use Lazysite::Extensions::Declared (); # SM1369 X2: the declared tools, and the runner that loads them

our $VERSION = '0.1';
my $PROTOCOL = '2025-11-25';
# Cap a single read_file response so a huge file can't produce a slow/oversized
# reply that trips the client's per-call timeout. Normal pages are a few KB.
my $MAX_READ_BYTES = 512 * 1024;

# SM556: resolved once, here, as the control API does - one spelling of the
# tree for every module's confinement check.
my $DOCROOT      = Lazysite::Paths::canonical_docroot( $ENV{DOCUMENT_ROOT} // '' );
my $LAZYSITE_DIR = Lazysite::Paths::lazysite_dir($DOCROOT);                        # SM293
Lazysite::Timing::begin();    # SM1144: where this request's time goes
Lazysite::Timing::configure($LAZYSITE_DIR);
# SM1369 X2 (H-7, H-9): the capabilities and actions the site's extensions
# declare join the tables from the extension index, before %TOOLS takes their
# twins and %ANNOTATE is derived.
Lazysite::Extensions::Declared::mirror($LAZYSITE_DIR);
# SM929: THE request address for this request - the visitor, not the front proxy.
# One reader, cached, because everything below asks the same question about one
# request. Behind a front proxy REMOTE_ADDR is a single constant for every visitor
# a site will ever have, so an address column held the infrastructure's identity
# and anything keyed on it shared one bucket with the world.
{
    my $request_ip;

    sub _request_ip {
        return $request_ip if defined $request_ip;
        require Lazysite::Util;
        $request_ip = Lazysite::Util::request_address(
            Lazysite::Util::trusted_proxy_spec($LAZYSITE_DIR) );
        return $request_ip;
    }
}

my $LOCK_DIR = "$LAZYSITE_DIR/manager/locks";
$Lazysite::Auth::OAuth::LAZYSITE_DIR = $LAZYSITE_DIR;
# Set early so verify_bearer (which runs before setup_context) can audit a connect.
$Lazysite::Audit::LAZYSITE_DIR = $LAZYSITE_DIR;

# How the current request authenticated, for whoami to surface the real session
# lifetime (an OAuth access token expires ~hourly even when the partner's static
# token_expires_at is null).
my %AUTH_INFO = ( method => 'none', expires_at => undef );

# SM1662 step 5 (C6): the scope the verified bearer holds. `mcp` for every credential but an
# OAuth access token that was issued for a narrower scope (a static user:token bearer is
# always `mcp`), set by verify_bearer for the one request this process answers. A bearer
# that does not verify, or whose token holds a scope that is not one of the three, verifies
# to nothing at all (verify_bearer returns no account), so this is only read when it did.
my $AUTH_SCOPE = 'mcp';

# --- output helpers -------------------------------------------------------

# SM1144: the Server-Timing line, with its line ending, or nothing: shown to an
# authenticated connector or when the site says server_timing: on.
sub _timing_line {
    my $l = Lazysite::Timing::header_line();
    return length $l ? "$l\r\n" : '';
}

# SM1499 (follow-up 2): THE ONE PLACE the MCP door puts its cache header, and the line
# every answer it prints ends its headers with. An answer is one connector's, whether
# it is a result, a refusal or an error: never stored or shared. The header the manager
# pages send (lazysite-processor/output.pm).
sub _door_headers {
    return "Cache-Control: no-store, private\r\n" . _timing_line();
}

sub send_json {
    my ($obj) = @_;
    my $body = encode_json($obj);
    # encode_json already emits UTF-8 bytes; print them raw. A :utf8 layer here
    # would re-encode them (so a literal +/- becomes mojibake on read/preview).
    binmode STDOUT;
    print "Status: 200 OK\r\n";
    print "Content-Type: application/json\r\n";
    print "MCP-Protocol-Version: $PROTOCOL\r\n";
    print _door_headers();
    print "\r\n";
    print $body;
    exit 0;
}

sub send_status {    # for notifications (no id) and bad methods on GET
    my ( $code, $text ) = @_;
    print "Status: $code $text\r\n";
    print _door_headers();
    print "\r\n";
    exit 0;
}

sub rpc_result { send_json( { jsonrpc => '2.0', id => $_[0], result => $_[1] } ) }

# SM278: enforce the inputSchema we publish. Every tool declares its properties
# and "additionalProperties": false, and until now that declaration was sent to
# the client at tools/list and never checked at tools/call - so an argument the
# tool does not support was silently dropped and the call reported ok. A site
# agent found this the expensive way: set_permissions with "draft": true
# returned ok:1 and stored an ACL without it, which reads as a security setting
# that succeeded and did nothing.
#
# Refusing is the honest answer for an ARGUMENT (the caller asked for something
# we do not do). Note the asymmetry with the capability model, where refusing
# loudly is also the rule - silence is what both exist to avoid.
sub validate_args {
    my ( $name, $tool, $args ) = @_;
    my $schema = $tool->{inputSchema} or return;
    my $props  = $schema->{properties} || {};

    my @unknown = sort grep { !exists $props->{$_} } keys %$args;
    if (@unknown) {
        my $known = join ', ', sort keys %$props;
        return
            "Unknown argument"
            . ( @unknown > 1 ? 's' : '' ) . ' '
            . join( ', ', map { "'$_'" } @unknown )
            . " for $name. This tool accepts: "
            . ( length $known ? $known : '(no arguments)' )
            . ". Do not retry with the same argument - it is not supported, and "
            . "passing it would have no effect.";
    }

    my @missing = sort grep { !defined $args->{$_} } @{ $schema->{required} || [] };
    return "Missing required argument"
        . ( @missing > 1 ? 's' : '' ) . ' '
        . join( ', ', map { "'$_'" } @missing )
        . " for $name."
        if @missing;

    # SM291: the declared TYPE, for booleans.
    #
    # SM278 made this validator enforce the argument NAME and `required`, and a
    # site agent measured what it still did not enforce: a value the schema
    # declares invalid was neither refused nor treated as omitted. For
    # set_permissions.draft it fell through to CLEAR - so `draft: "yes-please"`
    # published a folder that had been returning 404, and answered ok:1.
    #
    # The inversion is what makes it worth refusing rather than coercing:
    # OMITTING draft is safe and documented as safe, while a MALFORMED draft was
    # destructive. A typo is normally the safer of the two mistakes.
    #
    # Booleans only. They have a small closed set of sane spellings, so refusing
    # the rest cannot surprise a caller that was already right. Strings and
    # numbers are left alone deliberately - agents rely on existing coercion
    # there, and tightening it needs its own measurement rather than a guess.
    for my $k ( sort keys %$args ) {
        my $spec = $props->{$k} or next;
        next unless ref $spec eq 'HASH';
        next unless ( $spec->{type} // '' ) eq 'boolean';
        my $v = $args->{$k};
        next unless defined $v;    # null reads as omitted
        next if ref $v eq 'JSON::PP::Boolean';
        next if !ref $v && $v =~ /\A(?:1|0|true|false|yes|no|on|off|)\z/i;
        return
            "Argument '$k' for $name must be true or false. "
            . "It was neither, so it was REFUSED rather than guessed at: "
            . "on this tool an unrecognised value used to mean 'false', which "
            . "is the destructive direction. Send true or false, or omit '$k' "
            . "to leave the current setting alone.";
    }

    return;
}

sub rpc_error {
    my ( $id, $code, $msg ) = @_;
    send_json( { jsonrpc => '2.0', id => $id,
            error => { code => $code, message => $msg } } );
}

# SM906 T3: the bearer verified and the engine cannot tell what it may do. Not
# -32001 (that tells the agent to reissue a credential that is fine) and not
# -32002 (that tells it a capability is missing): its own code, with the
# control API's kind, store and repair in `data` so an agent can branch on it.
our $BEARER_CANNOT_TELL = '';

sub send_cannot_tell {
    my ( $id, $store ) = @_;
    my $r = Lazysite::Auth::Settings::cannot_tell_refusal($store);
    binmode STDOUT;    # encode_json emits UTF-8 bytes; do not re-encode
    print "Status: 503 Service Unavailable\r\n";
    print "Content-Type: application/json\r\n";
    print "MCP-Protocol-Version: $PROTOCOL\r\n";
    print _door_headers();
    print "\r\n";
    print encode_json( { jsonrpc => '2.0', id => $id,
            error => { code => -32003, message => $r->{error},
                data => { reason => $r->{kind}, kind => $r->{kind},
                    # SM906 T3: only what the refusal carries - the unnamed
                    # (users-store) form has no store and no repair.
                    map { exists $r->{$_} ? ( $_ => $r->{$_} ) : () } qw(store repair) } } } );
    exit 0;
}

# SM1118 (ruled 2026-10-20, #338): A SITE IN MAINTENANCE REFUSES THIS DOOR to a
# caller who does not hold `maintenance_access`: HTTP 503 with Retry-After and a
# JSON-RPC error of its own code, so an agent reads "come back later" and does not
# retry as though a capability were missing (-32002) or a credential bad (-32001).
# Asked after the bearer verified, so it is the VERIFIED account's grant that
# decides; discovery (initialize, tools/list) stays open and acts on nothing.
sub send_maintenance {
    my ( $id, $caps ) = @_;
    require Lazysite::Maintenance;
    my $st = Lazysite::Maintenance::status( lazysite_dir => $LAZYSITE_DIR, host => $ENV{HTTP_HOST} );
    return unless $st->{on};
    return if ref $caps eq 'HASH' && $caps->{maintenance_access};
    my $retry = Lazysite::Maintenance::retry_after($st);
    binmode STDOUT;    # encode_json emits UTF-8 bytes; do not re-encode
    print "Status: 503 Service Unavailable\r\n";
    print "Retry-After: $retry\r\n";
    print "Content-Type: application/json\r\n";
    print "MCP-Protocol-Version: $PROTOCOL\r\n";
    print _door_headers();
    print "\r\n";
    print encode_json( { jsonrpc => '2.0', id => $id,
            error => { code => -32004, message => Lazysite::Maintenance::message($st),
                data => { kind => 'maintenance', retry_after => $retry } } } );
    exit 0;
}

# SM076 OAuth: a tool call without valid auth returns HTTP 401 with a
# WWW-Authenticate challenge pointing at the protected-resource metadata, so an
# OAuth client (Claude.ai web) discovers the authorization server and starts the
# flow. (initialize / tools/list stay open for discovery.)
sub send_401 {
    my ($id) = @_;
    my $host = $ENV{HTTP_HOST} // $ENV{SERVER_NAME} // '';
    my $meta = "https://$host/.well-known/oauth-protected-resource";
    # SM200: a DISTINCT reason per failure so an agent (and the operator reading
    # the audit) goes straight to the cause instead of one opaque
    # sign-in-incomplete. sign-in-incomplete (no bearer at all - authorise / paste
    # the connect code) | credential-invalid (a static user:token bearer that did
    # not verify) | token-expired (a known OAuth token past its expiry - reconnect
    # or refresh) | token-invalid (an OAuth token we do not recognise - revoked, or
    # the site secret was rotated).
    my $hdr = $ENV{HTTP_AUTHORIZATION} || $ENV{REDIRECT_HTTP_AUTHORIZATION} || '';
    my ($tok) = $hdr =~ /^Bearer\s+(\S+)/;
    my ( $reason, $msg );
    if ( !defined $tok ) {
        $reason = 'sign-in-incomplete';
        $msg    = 'Connector sign-in incomplete - finish authorising the connector '
            . "(paste the operator's one-time connect code at the sign-in prompt) before "
            . 'calling tools. This is not a missing header you can fix in the prompt.';
    }
    elsif ( index( $tok, ':' ) >= 0 ) { # static user:token bearer (Code / Desktop / a script)
        $reason = 'credential-invalid';
        $msg = 'Credential did not verify (expired or revoked) - reissue the token / reconnect.';
    }
    elsif ( Lazysite::Auth::OAuth::token_status($tok) eq 'expired' ) {
        $reason = 'token-expired';
        $msg    = 'The connector access token has EXPIRED - reconnect, or let the client '
            . 'refresh it (the OAuth session is short-lived).';
    }
    else {
        $reason = 'token-invalid';
        $msg = 'The connector access token is not recognised (revoked, or the site auth '
            . 'secret was rotated, invalidating existing tokens) - reconnect the connector.';
    }
    binmode STDOUT;    # encode_json emits UTF-8 bytes; do not re-encode
    print "Status: 401 Unauthorized\r\n";
    print "WWW-Authenticate: Bearer resource_metadata=\"$meta\"\r\n";
    print "Content-Type: application/json\r\n";
    print "MCP-Protocol-Version: $PROTOCOL\r\n";
    print _door_headers();
    print "\r\n";
    print encode_json( { jsonrpc => '2.0', id => $id,
            error => { code => -32001, message => $msg, data => { reason => $reason } } } );
    exit 0;
}

# --- token auth (reuses the control-API credential verification) ----------

# MC-4: the three sibling-tool probes were the same loop written three times.
# Only the CANDIDATE LIST differs - an optional environment override, the script
# beside this one, the same one level up, and the one under the docroot's parent
# - so that is what each caller passes.
sub _sibling_tool {
    for my $c (@_) {
        return $c if defined $c && -f $c;
    }
    return undef;
}

# Run a sibling tool and hand back what it printed. Returns ( $ran, $output ):
# $ran is false ONLY when the tool could not be STARTED, which each caller
# reports in its own words - a tool that ran and printed nothing is a different
# failure from one that never ran, and merging the two would lose that.
sub _run_json_tool {
    my ( $argv, $stdin ) = @_;
    my ( $out, $in );
    local $SIG{PIPE} = 'IGNORE';    # SM959: a child that exits early must not kill us
    my $pid = eval { open2( $out, $in, $^X, @$argv ) } or return ( 0, undef );
    print {$in} $stdin if defined $stdin;
    close $in;
    my $resp = do { local $/; <$out> };
    close $out;
    waitpid $pid, 0;
    return ( 1, $resp );
}

sub _users_tool {
    # SM1640: the one rule every surface finds the account tool by.
    return Lazysite::Paths::find_users_tool( $DOCROOT, __FILE__ );
}

sub _users_api {
    my ($payload) = @_;
    my $tool = _users_tool();
    unless ($tool) {
        # SM1640: said once, with what was looked for; the caller's answer is unchanged.
        log_event( 'ERROR', '', 'account tool not found',
            action => $payload->{action} // '',
            tried => join( ' ', Lazysite::Paths::users_tool_candidates( $DOCROOT, __FILE__ ) ) );
        return undef;
    }
    my ( $ran, $resp ) = _run_json_tool(
        [ $tool, '--api', '--docroot', $DOCROOT ], encode_json($payload) );
    return undef unless $ran;
    return eval { decode_json( $resp // '{}' ) };
}

sub _stats_tool {
    my $bin = dirname( Cwd::abs_path(__FILE__) );
    require Lazysite::Extensions;
    return _sibling_tool( $ENV{LAZYSITE_STATS_TOOL},
        Lazysite::Extensions::locate( 'stats.pl', $bin, "$bin/..", "$DOCROOT/.." ) );
}

# Run the visitor-stats AI export (cached, incremental). Returns the SANITISED
# JSON the agent reasons over - aggregates + a capped event stream, never the raw
# log, log path, filesystem path, or visitor IP.
sub _stats_export {
    my ( $opt, $caps ) = @_;
    my $tool = _stats_tool()
        or return { ok => 0, error => 'stats extension not found' };
    my $window = ( defined $opt->{window} && $opt->{window} =~ /^\d+$/ ) ? $opt->{window} : 30;

    # SM213: durable-store selectors, validated + passed as exec args (no shell).
    my @sel;
    if    ( $opt->{index} ) { @sel = ('--index') }
    elsif ( defined $opt->{day} && $opt->{day} =~ /^\d{4}-\d{2}-\d{2}$/ ) {
        @sel = ( '--day', $opt->{day} );
    }
    elsif ( defined $opt->{month} && $opt->{month} =~ /^\d{4}-\d{2}$/ ) {
        @sel = ( '--month', $opt->{month} );
    }

    # SM394: one day's recorded trails, same strict shape and same exec-arg
    # handling - the value never reaches a shell.
    elsif ( defined $opt->{trails} && $opt->{trails} =~ /^\d{4}-\d{2}-\d{2}$/ ) {
        @sel = ( '--trails', $opt->{trails} );
    }

    # P15 (ruled 2026-10-12, "Record host"): whose traffic - the control API's
    # rule, Manager::Services::visitor_scope_args, asked with this grant's reach.
    require Lazysite::Manager::Services;
    my ( $scope, $no ) = Lazysite::Manager::Services::visitor_scope_args( $opt, _grant_reach($caps) );
    return $no unless $scope;

    my ( $ran, $resp ) = _run_json_tool(
        [ $tool, '--export', '--docroot', $DOCROOT, '--window', $window, @sel, @$scope ] );
    return { ok => 0, error => 'could not run the stats extension' } unless $ran;
    return eval { decode_json( $resp // '{}' ) }
        || { ok => 0, error => 'stats export produced no JSON' };
}

# Resolve the Authorization bearer to ($partner, \%caps), or () on failure.
# Two shapes: the static "<partner>:<lzs_ token>" (Claude Code / Desktop), or an
# opaque OAuth access token (Claude.ai web, SM076). Some Apache setups expose
# the forwarded header as REDIRECT_HTTP_AUTHORIZATION.
sub verify_bearer {
    $AUTH_SCOPE = 'mcp';
    my $hdr = $ENV{HTTP_AUTHORIZATION} || $ENV{REDIRECT_HTTP_AUTHORIZATION} || '';
    return () unless $hdr =~ /^Bearer\s+(\S.*)$/;
    my $cred = $1;

    my ( $user, $secret ) = split /:/, $cred, 2;
    if ( defined $user && defined $secret && $secret =~ /^lzs_/ ) {
        # SM685: in-process. AUTH_DIR is localised here because this file
        # sets it per call site rather than once at the top, and the
        # verification reads the settings store through it.
        # A deployment that NOMINATES a users tool (LAZYSITE_USERS_TOOL) has
        # nominated the authority on credentials - ask it. Otherwise verify in
        # process: SM685 takes the subprocess off the DEFAULT path, which is the
        # one every site runs. The choice is made HERE and never inside the module,
        # because the module is also loaded inside the tool - and a tool that
        # consults the variable naming itself spawns itself, without limit.
        my $v = $ENV{LAZYSITE_USERS_TOOL}
            ? _users_api(
            { action => 'verify-credential', username => $user, secret => $secret } )
            : do {
            local $Lazysite::Auth::Settings::AUTH_DIR = "$LAZYSITE_DIR/auth";
            Lazysite::Auth::Verify::verify_credential( $DOCROOT, $user, $secret );
            };
        # SM906 T3: verified, and what it may do cannot be told. Carried out to
        # tools/call, which answers it; every other caller sees a failed bearer.
        $BEARER_CANNOT_TELL = $v->{cannot_tell} if $v && !$v->{ok} && $v->{cannot_tell};
        return () unless $v && $v->{ok};
        # Audit the connector's first authentication with this credential (the
        # static-bearer "connected" moment - Claude Code / Desktop / a script).
        # Once per issuance, so it does not flood on every tool call.
        audit_log( $user, 'connect', 'bearer', _request_ip(), 'ok', 'mcp' )
            if $v->{first_use};
        %AUTH_INFO = ( method => 'bearer',
            expires_at => ( $v->{settings} ? $v->{settings}{token_expires_at} : undef ) );
        # SM1140: a group the caller's address is refused for grants nothing to this call.
        return ( $user, _narrowed_to_address( $v->{settings} || {}, $user ) );
    }

    # Opaque OAuth access token: resolve to its partner, then its capabilities
    # (partner-caps also stamps first use for the connector-setup detection).
    # SM1662 step 5: the scope the token holds goes with the partner. A token whose record
    # holds a scope that is not one of the three is no token here (the 401 of an unknown
    # one); one with none is `mcp`, as every token was before scopes.
    my ( $partner, $scope ) = Lazysite::Auth::OAuth::validate_token_scope($cred);
    return () unless defined $partner;
    my $r = _users_api( { action => 'partner-caps', username => $partner } );
    {
        local $Lazysite::Auth::Settings::AUTH_DIR = "$LAZYSITE_DIR/auth";
        $BEARER_CANNOT_TELL = Lazysite::Auth::Settings::auth_cannot_tell();
        return () if length $BEARER_CANNOT_TELL;
    }
    return () unless $r && $r->{ok};
    %AUTH_INFO = ( method => 'oauth',
        expires_at => Lazysite::Auth::OAuth::token_expiry($cred) );
    $AUTH_SCOPE = $scope;
    return ( $partner, _narrowed_to_address( $r->{settings} || {}, $partner ) );
}

# SM1140 (slice C of SM1134, ruled: machine doors too): the caller's settings cut back to
# what its groups grant from THIS request's address (Auth::Settings::narrow_caps_to_request).
sub _narrowed_to_address {
    my ( $settings, $user ) = @_;
    local $Lazysite::Auth::Settings::AUTH_DIR = "$LAZYSITE_DIR/auth";
    return Lazysite::Auth::Settings::narrow_caps_to_request( $settings, $user );
}

# Set the per-request module context once the caller is known.
# SM612: the installed build, from the install state the installer writes -
# not from a rendered page, which reports whatever built that page.
# Ruling 206 (item 20 of the 0.16.9 fault survey): an install state that will not
# open or decode answered null with no WARN, like a site from before the file
# existed. It is still null - whoami's answer shape is unchanged - and the log
# now names the fault (Services::action_version says it in the answer too).
sub _engine_version {
    my $path = "$LAZYSITE_DIR/.install-state.json";
    open my $fh, '<', $path or do {
        Lazysite::Util::cannot_read( '.install-state.json', $path ) unless $!{ENOENT};
        return undef;
    };
    my $raw = do { local $/; <$fh> };
    close $fh;
    my $d = eval { decode_json($raw) };
    return $d->{version} if ref $d eq 'HASH';
    Lazysite::Util::store_fault( category => 'mcp', store => 'lazysite/.install-state.json',
        fault => 'does not decode as a JSON object',
        doing => 'tell which lazysite version is installed',
        effect => 'The site still serves; the installer rewrites it at the next upgrade.' );
    return undef;
}

# Q16 (ruled 2026-10-12): Domains' own log copy names the account, so an MCP
# domain write logs user=<account> and commits as it (was `user=` and
# 'unknown'). Never Common's $auth_user: that is the fail-closed context the
# S2x/S3x handlers refuse on when empty, and this process sets no request.
sub setup_context {
    my ($user) = @_;
    $Lazysite::Manager::Files::DOCROOT       = $DOCROOT;
    $Lazysite::Manager::Files::LOCK_DIR      = $LOCK_DIR;
    $Lazysite::Manager::Files::auth_user     = $user;
    $Lazysite::Manager::Files::action        = 'mcp';
    $Lazysite::Manager::Themes::DOCROOT      = $DOCROOT;
    $Lazysite::Manager::Themes::LAZYSITE_DIR = $LAZYSITE_DIR;
    $Lazysite::Manager::Themes::auth_user    = $user;
    $Lazysite::Manager::Themes::action       = 'mcp';
    # SM318: the shared nav implementation, same context as every other module.
    $Lazysite::Manager::Nav::DOCROOT          = $DOCROOT;
    $Lazysite::Manager::Nav::LAZYSITE_DIR     = $LAZYSITE_DIR;
    $Lazysite::Manager::Nav::auth_user        = $user;
    $Lazysite::Manager::Layouts::DOCROOT      = $DOCROOT;
    $Lazysite::Manager::Layouts::LAZYSITE_DIR = $LAZYSITE_DIR;
    $Lazysite::Manager::Layouts::auth_user    = $user;
    $Lazysite::Manager::Layouts::action       = 'mcp';
    $Lazysite::Manager::Common::DOCROOT       = $DOCROOT;
    $Lazysite::Manager::Domains::DOCROOT      = $DOCROOT;
    $Lazysite::Manager::Domains::auth_user    = $user;
    $Lazysite::Manager::SitePackage::DOCROOT  = $DOCROOT;
    $Lazysite::Manager::Extensions::DOCROOT   = $DOCROOT;
    # SM918: the shared notice reader
    $Lazysite::Manager::Notices::DOCROOT       = $DOCROOT;
    $Lazysite::Handlers::DOCROOT               = $DOCROOT;
    $Lazysite::Manager::Data::DOCROOT          = $DOCROOT;
    $Lazysite::Manager::Data::auth_user        = $user;      # SM468: schema-history actor
    $Lazysite::Manager::Common::action         = 'mcp';
    $Lazysite::Manager::Artifact::LAZYSITE_DIR = $LAZYSITE_DIR;
    $Lazysite::Auth::Acl::DOCROOT              = $DOCROOT;
    $Lazysite::Auth::Acl::auth_user            = $user;
    $Lazysite::Auth::Acl::token_auth           = 1;               # never an operator
        # SM288: the account's REAL groups, so an @group ACL entry matches a partner
        # here exactly as it already did over WebDAV. This line used to be `= ()`
        # with the comment "token carries no groups - the safe default". It was not
        # a safe default, it was a THIRD answer: the same account in the same group
        # was allowed over WebDAV and refused here. Being a sysop is still
        # refused above - that is a capability question, and this is not.
    @Lazysite::Auth::Acl::user_groups = Lazysite::Auth::Acl::groups_for_user($user);
    return;
}

# MC-2: the four brief tools each required the module and then set the same two
# globals, two of them setting before requiring. The store is the same store for
# all four, so the context is established once, here, in the order that reads
# correctly: load the module, then tell it who is asking and where the site is.
sub _briefs {
    my ($user) = @_;
    require Lazysite::Manager::Briefs;
    no warnings 'once';    # the package is required at run time, not compiled in
    $Lazysite::Manager::Briefs::DOCROOT   = $DOCROOT;
    $Lazysite::Manager::Briefs::auth_user = $user;
    return;
}

# SM1369 X2 (H-9): a tool an extension declares, run through the loader. Who
# an agent is: its account, capabilities and groups, the request address, this
# door, and the grant's reach (E-Q1) - never a visitor. The arguments the
# schema admitted are passed by the row's parameter names.
sub _run_declared {
    my ( $action, $a, $user, $caps, $public ) = @_;
    my $spec = $Lazysite::ControlApi::Actions::ACTION{$action};
    my %p = map { $_->{name} => $a->{ $_->{name} } } grep { exists $a->{ $_->{name} } } @{ $spec->{params} || [] };
    no warnings 'once';
    # SM1662 (C3): a caller with no account is handed no account's groups and no
    # reach, and says it is public. Every other caller's context is as it was.
    return Lazysite::Extensions::Declared::run_action(
        $DOCROOT, $action, \%p,
        { user => '', caps => {}, groups => [], reach => {}, public => 1, ip => _request_ip(), channel => 'mcp' } )
        if $public;
    return Lazysite::Extensions::Declared::run_action(
        $DOCROOT, $action, \%p,
        { user => $user, caps => $caps || {}, groups => [@Lazysite::Auth::Acl::user_groups],
            ip => _request_ip(), channel => 'mcp', reach => { _grant_reach($caps) } } );
}

# --- shared site-tool helpers ---------------------------------------------
# site_backup and site_apply both resolve a configured domain and then test its
# content root against the caller's scope union. The two blocks were verbatim
# copies; only the refusal WORDING differs, so that stays at each call site.
sub _domain_row {
    my ($host) = @_;
    my ($row)  = grep { lc( $_->{host} // '' ) eq $host }
        @{ Lazysite::Manager::Domains::domains_list()->{domains} || [] };
    return $row;
}

# True when the caller may NOT reach content rooted at $croot.
#
# SM578: an unscoped caller used to be "not outside" - the same reading the
# control API carried, and wrong for the same reason. There, a cookie session
# is the operator and is exempt; HERE THERE IS NO COOKIE SESSION. Every MCP
# caller is a token or OAuth partner, so an empty dav_scopes means nobody set
# one, never "this is the operator". The operator's ruling was explicit that an
# empty scope stops meaning unconfined for a token OR MCP partner, so an
# unscoped MCP grant reaches no domain's content rather than every domain's.
#
# SM976: the reach is Lazysite::Manager::Common::caller_may_reach_domain, asked
# with the grant's scopes; a grant naming none is refused here first (SM975).
sub _croot_outside_scope {
    my ( $caps, $croot ) = @_;
    return 1 unless _names_a_scope($caps);
    return Lazysite::Manager::Common::caller_may_reach_domain( _grant_reach($caps), root => $croot )
        ? 0
        : 1;
}

# SM976: the caller, as caller_may_reach_domain takes it. Every MCP caller is a
# grant, so it is always confined, to the scopes the grant names.
sub _grant_reach {
    my ($caps) = @_;
    my $s = ref $caps eq 'HASH' ? $caps->{dav_scopes} : undef;
    return ( scopes => ( ref $s eq 'ARRAY' ? $s : [] ) );
}

# SM1050: who is asking, as Lazysite::Manager::Groups takes it. Every MCP caller
# is a token grant: confined (SM648), never the operator, holding its grant.
sub _groups_who {
    my ( $user, $caps ) = @_;
    return ( actor => $user, held => ( ref $caps eq 'HASH' ? $caps : {} ),
        confined => 1, reach => [ _grant_reach($caps) ], operator => 0 );
}

# SM976: binding a theme or layout to a domain is the domain_set write by
# another name, so it is refused as domain_set refuses: no scope, no domain
# (SM975), then the reach. Both forms skipped both checks.
sub _binding_refusal {
    my ( $caps, $host ) = @_;
    return Lazysite::Manager::Common::no_scope_refusal() unless _names_a_scope($caps);
    return _host_reach_refusal( $caps, $host );
}

# SM976: the refusal for a host this grant does not reach, or undef.
sub _host_reach_refusal {
    my ( $caps, $host ) = @_;
    return Lazysite::Manager::Common::domain_reach_refusal( _grant_reach($caps), host => $host );
}

# SM976 F2 (ruled 2026-10-09, "Confine both"): a form tool reaches only a form
# bound on pages inside the grant's scope (an unbound form is the primary's), and
# a brief tool only the brief of a page inside it, or of a row of a table that
# passes the data rule - Manager::Common's rules, which the control API asks of
# the same verbs. Asked before the form or brief is looked at.
sub _form_refusal {
    my ( $caps, $name ) = @_;
    return Lazysite::Manager::Common::form_reach_refusal( $name, _grant_reach($caps) );
}

sub _brief_refusal {
    my ( $caps, $path ) = @_;
    return Lazysite::Manager::Common::brief_reach_refusal( $path, _grant_reach($caps) );
}

# The form a submissions store belongs to: its file name (<dir>/<form>.jsonl).
sub _form_of_store {
    my ($file) = @_;
    ( my $leaf = $file // '' ) =~ s{.*/}{};
    $leaf =~ s/\.jsonl\z//;
    return $leaf;
}

# SM975: does this grant name a scope at all? One with none reaches no domain.
sub _names_a_scope {
    my ($caps) = @_;
    my $scopes = ref $caps eq 'HASH' ? $caps->{dav_scopes} : undef;
    return ( ref $scopes eq 'ARRAY' && @$scopes ) ? 1 : 0;
}

# --- tool registry --------------------------------------------------------
# Each tool: description, inputSchema (JSON Schema), cap (required capability
# or undef = any authenticated), run (coderef: \%args, $user -> result hash).

# n919 (SM1361): the one paging contract (Lazysite::Paging), worded once for
# every list tool that takes it.
sub LIMIT_DOC () { return 'How many to return in one page: 1 to 500, default 50 when a cursor is sent. Leave `limit` and `cursor` out and the list is answered as it always was. When a page is not the end of the list, the reply carries next_cursor.' }
sub CURSOR_DOC () { return 'The next_cursor of the previous reply, exactly as given (opaque - do not build one). Absent next_cursor means the end of the list. A cursor from another list, or one altered, is refused as invalid.' }

my %TOOLS = (
    whoami => {
        description => 'Report the calling partner identity, capabilities, and the active layout/theme.',
        cap => undef,
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub {
            my ( $args, $user, $caps ) = @_;
            my ( $layout, $theme ) = _read_active_layout_and_theme();
            # Echo the tool list so an agent sees every tool it may call in one
            # call (the connector loads tools a few at a time, which can hide
            # some). SM525: filtered to this session's grant, as tools/list is.
            # SM821: `capabilities` and `account` from the one builder the
            # control API's whoami uses. This returned $caps whole - the
            # resolved settings map, account record and all, under a key that
            # says capabilities.
            return { ok => 1, user => $user,
                Lazysite::Capabilities::whoami_grant($caps),
                # SM1370/SM1371: the twin of the API whoami's two blocks.
                do {
                    local $Lazysite::Auth::Settings::AUTH_DIR = "$LAZYSITE_DIR/auth";
                    Lazysite::Capabilities::whoami_roles( $user, $caps );
                },
                # SM612: THE BUILD THIS INSTANCE IS RUNNING. An agent asked to
                # re-check a previous release's finding is in the one case
                # where the build IS the question, and no token-readable
                # signal reported it: `version` is refused to token clients,
                # and the generator meta names the build that rendered a PAGE,
                # which on a cached page can be arbitrarily stale. A field
                # correction was withdrawn on the strength of that gap.
                engine_version => _engine_version(),
                # SM491: the same reachability block the API whoami carries,
                # from the same derivation - so the two surfaces cannot
                # disagree about which door is open (SM288).
                reachable => Lazysite::Capabilities::reachability($caps),
                # SM740: the twin of the API whoami's block - which false values above
                # are not withholdings, because a stronger grant satisfies them.
                implied => Lazysite::Capabilities::implications($caps),
                # SM612: the twin of the API whoami's block - which transports
                # this INSTANCE has switched on, beside what the grant holds.
                services => {
                    map {
                        $_->[0] => (
                            Lazysite::Util::service_enabled( $DOCROOT, $_->[1] )
                            ? JSON::PP::true
                            : JSON::PP::false )
                    } ( [ api => 'control_api_enabled' ], [ mcp => 'mcp_enabled' ],
                        [ webdav => 'webdav_enabled' ], [ oauth => 'oauth_enabled' ] )
                },
                active_layout => $layout, active_theme => $theme,
                tools         => _tool_names($caps),
                # SM653/SM525: the same list, split by where it can be CALLED.
                # `tools` stays the whole set so no existing reader changes.
                tools_by_reach => do {
                    # SM1392 (ruling 152): WHERE each path_only tool is callable,
                    # from the same rule - theme and layout paths through the
                    # override, or the paths the tool's own cap_path names.
                    my ( $anywhere, $path_only, $reach ) = _tool_classes($caps);
                    { anywhere => $anywhere,
                        path_only       => $path_only,
                        path_only_reach => $reach,
                        note            => @{$path_only}
                        ? 'The path_only tools are callable on theme and layout '
                            . 'paths only, through the path-aware override, or on '
                            . 'the paths path_only_reach names for each (a form\'s '
                            . 'own configuration, for manage_forms). On any '
                            . 'other path they are refused - hold the capability '
                            . 'each names to call it anywhere.'
                        : 'Every tool offered is callable on any path this grant '
                            . 'reaches.',
                    };
                },
                # How this session authenticated + when the credential expires
                # (OAuth tokens expire ~hourly and refresh transparently; a
                # static/operator credential may be permanent = null).
                auth => { method => $AUTH_INFO{method}, expires_at => $AUTH_INFO{expires_at} } };
        },
    },
    describe_capabilities => {
        description => 'Return the full capability map: the four channels (all '
            . 'enforced), every capability and what it unlocks (which MCP tools, '
            . 'control-API actions and WebDAV paths), task recipes for common jobs, '
            . 'the engine-owned paths you must not write, under "docs" an index of '
            . 'the documentation this site publishes, and - under "holds" - what '
            . 'THIS account currently has. Call this first to learn what you may do, '
            . 'then READ THE BRIEFINGS listed under docs.briefings before designing '
            . 'anything: "capabilities" is what lazysite offers and "holds" is only '
            . 'what you were granted, so a capability you lack is a grant to ask the '
            . 'sysop for, never a feature that is missing.',
        cap => undef,    # introspection: exempt from the mcp channel gate
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub {
            my ( $args, $user, $caps ) = @_;

            # SM353: `groups` too. The API's map held it and MCP's did not, so
            # the same account asking what it may do got a different answer
            # depending on how it asked - and this is the document a caller
            # reads to reason about its own grant.
            #
            # The resolution was already decided in this file. SM288 replaced
            # `user_groups = ()` here with the account's REAL groups, because a
            # token carrying no groups was not a safe default but a THIRD
            # answer: the same account in the same group was allowed over WebDAV
            # and refused over MCP. Omitting them from the capability map was
            # the same defect one layer up, so it takes the same fix.
            # SM779: the display name beside the login, read from the account
            # store the same way StartPage reads it.
            my $dn = do {
                require Lazysite::Auth::Settings;
                no warnings 'once';
                local $Lazysite::Auth::Settings::AUTH_DIR = "$LAZYSITE_DIR/auth";
                Lazysite::Auth::Settings::display_name_for($user);
            };
            my $map = describe( caps => $caps, account => $user,
                groups       => [@Lazysite::Auth::Acl::user_groups],
                display_name => $dn,
                docroot      => $DOCROOT );    # SM225: include the documentation index
            $map->{ok} = JSON::PP::true;
            return $map;
        },
    },
    # SM778: the twin of the control API's display-names. A site rendering
    # bylines had no route from a login to a display name except for its own
    # viewer, so it mirrored the names into its own table and the mirror
    # drifted. It resolves only logins the caller supplies - never a listing -
    # so it needs no capability beyond being connected, like whoami.
    display_names => {
        description => 'Resolve logins you already hold to their display names. Give the logins your page is about; you get back a map holding an entry for each one that HAS a name, and display_names_readable saying whether the account store could be read (when it is false, a missing entry means "could not tell", not "no name set"). This is not a listing of accounts - it answers only for the logins you send.',
        cap         => undef,
        inputSchema => { type => 'object',
            properties => { logins => { type => 'array', items => { type => 'string' } } },
            required   => ['logins'], additionalProperties => JSON::PP::false },
        run => sub {
            my ($args) = @_;
            my @logins = ref $args->{logins} eq 'ARRAY' ? @{ $args->{logins} } : ();
            return { ok => JSON::PP::false, error => 'logins must be an array of logins' }
                unless @logins;
            return { ok => JSON::PP::false, error => 'Too many logins in one call (200 at most)' }
                if @logins > 200;
            require Lazysite::Auth::Settings;
            no warnings 'once';
            local $Lazysite::Auth::Settings::AUTH_DIR = "$LAZYSITE_DIR/auth";
            return { ok => JSON::PP::true,
                Lazysite::Auth::Settings::display_names_block(@logins) };
        },
    },
    # SM579 phase 2: THE ONE CONNECTOR TWIN, and the decision behind it.
    #
    # Phase 1 left six connector actions API-only with "phase 2 decides the MCP
    # surface". This is that decision, and it is narrow on purpose.
    #
    # CALLING gets a twin. It is mode 2 exactly - an authenticated caller,
    # gated by the connector's own callers groups or manage_connectors - and an
    # MCP agent is an authenticated caller. The gate already exists and this
    # adds no reach: an agent that may not call is refused by the connector,
    # by name, as any other caller would be.
    #
    # CONFIGURING DOES NOT, and that is a refusal rather than an omission.
    # "The operator writes connectors; an author references one by name and can
    # never supply a URL" is the whole SSRF answer in this filing. An agent
    # that could save a connector could point this site at an internal address,
    # and an agent that could set a secret could replace a credential it is not
    # allowed to read. Those are human acts at a human surface, which is what
    # the manager page in this same phase is for.
    #
    # Reading the definitions and the call record has no twin either, for a
    # duller reason: both are gated on manage_connectors, so an agent that may
    # only CALL cannot reach either of them anyway. When an agent needs to
    # discover which connectors it may call, that is a new read designed for
    # the purpose - not manage_connectors handed to an agent so it can browse.
    connector_call => {
        description => 'Send a payload through a connector the operator has configured, and get back what the remote answered. You cannot name a URL - only a connector by its id - and the connector decides whether this account may call it and how often. Give either `payload` (the fields to send) or `row` (a key in the connector\'s own row table, whose row_map decides which columns are sent).',
        cap         => undef,
        inputSchema => { type => 'object',
            properties => {
                id      => { type => 'string' },
                payload => { type => 'object' },
                row     => { type => 'string' },
            },
            required => ['id'], additionalProperties => JSON::PP::false },
        run => sub {
            my ( $args, $user, $caps ) = @_;
            require Lazysite::Manager::Connectors;
            no warnings 'once';
            local $Lazysite::Manager::Connectors::DOCROOT = $DOCROOT;
            my @groups  = @Lazysite::Auth::Acl::user_groups;
            my $payload = ref $args->{payload} eq 'HASH' ? $args->{payload} : {};
            # SM804: the key is passed through; call() resolves it, so every
            # outcome lands in the connector's own record.
            my $row = $args->{row};
            my $r   = Lazysite::Manager::Connectors::call(
                $args->{id}, $payload,
                mode  => 'authenticated', caps => $caps, groups => \@groups,
                actor => $user,
                ( defined $row && length $row
                    ? ( row => $row, as => { user => $user, groups => \@groups } )
                    : ()
                ),
                trigger => ( defined $row && length $row ) ? 'row' : 'mcp'
            );
            $r->{ok} = $r->{ok} ? JSON::PP::true : JSON::PP::false;
            return $r;
        },
    },

    list_files => {
        path_args => [qw(path)],
        description => 'List files and folders under a site-relative directory path (default "/"; for a grant confined to a scope, the default is its scope roots). A served copy of a theme (under a lazysite-assets folder) is marked `served_copy`: its `source`, the path to write instead, and `served_by`, the hosts that serve it, each with `theme_active`. A served copy is not writable; it follows its source.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => { path => { type => 'string', description => 'Directory path, e.g. /content' } },
            additionalProperties => JSON::PP::false },
        run => sub {
            # SM1308 (ruling 47): a missing path is the scope roots of a confined
            # grant, never the docroot - the scope pass skips an argument that is
            # not given, so '/' was listed to a grant the pass refuses '/' to.
            my $p = $_[0]->{path};
            # SM1372 (ruling 137): the grant's scopes, so a listing of the docroot
            # (or of sites/) leaves out the other domains' roots it is not granted.
            my $gs = ref $_[2] eq 'HASH' ? $_[2]{dav_scopes} : undef;
            my @sc = ( scopes => ( ref $gs eq 'ARRAY' ? $gs : [] ) );
            return action_list( ( defined $p && length $p ? $p : '/' ), @sc ) unless _walk_roots( $_[2] );
            return action_list( $p, @sc ) if defined $p && length $p;
            return Lazysite::Manager::Files::action_list_scope_roots( $_[2]{dav_scopes} );
        },
    },
    read_file => {
        path_args   => [qw(path)],
        description => 'Read the contents of a text file by site-relative path. With manage_forms and not manage_content, this tool reaches a form\'s own configuration, lazysite/forms/<name>.conf, and nothing else (SM1392, ruling 152).',
        cap         => 'manage_content', path_aware => 1,
        cap_path    => { manage_forms => 'form_conf' },
        inputSchema => { type => 'object',
            properties => { path => { type => 'string' } },
            required   => ['path'], additionalProperties => JSON::PP::false },
        run => sub {
            my $out = action_read( $_[0]->{path}, $_[1] );
            # SM976 Q15j: a file that is not UTF-8 is a file it cannot read.
            if ( ref $out eq 'HASH' && $out->{ok} ) {
                my $bad = _unreadable_text( $out->{path} // $_[0]->{path}, $out->{content} );
                return $bad if $bad;
            }
            # Guard against an oversized response (slow transfer / client
            # timeout). Refuse rather than truncate - a truncated read that gets
            # written back would destroy content.
            if ( ref $out eq 'HASH' && $out->{ok} && defined $out->{content}
                && length( $out->{content} ) > $MAX_READ_BYTES ) {
                return { ok => 0, too_large => 1, kind => 'too-large', path => $_[0]->{path},
                    error => 'File too large to read through the connector ('
                        . length( $out->{content} ) . ' bytes); edit it over WebDAV instead.' };
            }
            return $out;
        },
    },
    upload_file => {
        path_args => [qw(path)],
        description => 'Upload a BINARY file (base64-encoded): a webfont, an image, a favicon.ico, a PDF, a JavaScript library. Use this whenever the bytes are not text - write_file is text-only and will corrupt them. This is how you SELF-HOST assets instead of linking a CDN or hotlinking a remote image, which the site briefings require: upload the woff2 and reference it from the theme CSS, upload the photograph and reference it from the page. Same permissions as write_file (manage_content, or manage_themes/manage_layouts for a path under a layout or theme) and the same refusals - engine-owned paths, executable extensions and your scope confinement all apply unchanged. Give `content_base64` as standard base64; the size cap is the site\'s upload limit and is named in the refusal if you exceed it.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                path => { type => 'string',
                    description => 'Site-relative destination, e.g. assets/fonts/inter.woff2 or favicon.ico' },
                content_base64 => { type => 'string',
                    description => 'The file bytes, base64-encoded' },
            },
            required             => [ 'path', 'content_base64' ],
            additionalProperties => JSON::PP::false },
        run => sub { _upload_file( $_[0], $_[1] ) },
    },
    write_file => {
        path_args => [qw(path)],
        description => 'Create or overwrite a text file with the given content. TO CHANGE A FILE ANOTHER WRITER MAY ALSO BE CHANGING, pass `base_mtime`: the `mtime` read_file returned (read_page calls it `modified`). If the file has been saved since that read, nothing is written and the answer is a conflict (kind conflict) naming the file\'s current mtime: read it again, make the change on what it holds now, and write with the new mtime. Without base_mtime the file is written whatever it holds. FOR A FORM: never hand-write <form>/<input> HTML or point at a third-party form service (Formspree, Google Forms) - that has no sysop-vetted handler and routes visitor data off-instance. Use create_form, or a native :::form block + bind_form. With manage_forms and not manage_content, this tool reaches a form\'s own configuration, lazysite/forms/<name>.conf, and nothing else (SM1392, ruling 152): its targets must name existing handlers.',
        cap         => 'manage_content', path_aware => 1,
        cap_path    => { manage_forms => 'form_conf' },
        inputSchema => { type => 'object',
            properties => { path => { type => 'string' }, content => { type => 'string' },
                base_mtime => { type => 'integer',
                    description => 'The mtime read_file returned for this file (read_page: modified). Given, the write is refused as a conflict if the file was saved since; absent, the file is written whatever it holds.' } },
            required => [ 'path', 'content' ], additionalProperties => JSON::PP::false },
        run => sub {
            my ( $a, $user ) = @_;
            # SM1327 (ruling 51 (b), T-06): A WRITE MAY NAME THE VERSION IT REPLACES.
            # write_file saved with mtime undef, which skips action_save's conflict
            # check, so an agent writing back a file it had read overwrote whatever
            # another writer had saved in between. With base_mtime the check runs;
            # without it the write is what it always was.
            my $base = $a->{base_mtime};
            if ( defined $base ) {
                return { ok => 0, kind => 'invalid', field => 'base_mtime',
                    error => 'base_mtime must be the whole number of seconds read_file returned as mtime.' }
                    if ref $base || $base !~ /\A[1-9][0-9]*\z/;
                # A base names a version, and a file that is gone is not that version:
                # action_save would create it afresh.
                my $vp = Lazysite::Manager::Common::validate_path( $a->{path} );
                return { ok => 0, conflict => 1, kind => 'conflict',
                    error => "'" . ( $a->{path} // '' ) . "' no longer exists, so it is not the version "
                        . 'base_mtime names, and nothing was written. list_files shows what is there; '
                        . 'write without base_mtime to create it.' }
                    if ref $vp eq 'HASH' && $vp->{ok} && !-f $vp->{full};
            }
            my $r = action_save( $a->{path}, $user, $a->{content}, $base );
            if ( ref $r eq 'HASH' && $r->{conflict} ) {
                return { %$r, kind => 'conflict',
                    error => "'" . ( $a->{path} // '' ) . "' was saved after the read base_mtime $base "
                        . "came from: its mtime is now $r->{mtime}, and nothing was written. Read it again, "
                        . 'make the change on what it holds now, and write with that mtime.' };
            }
            # Validate-on-write: surface front-matter / form / public-data issues
            # in the write result so the agent sees them without a second call.
            if ( ref $r eq 'HASH' && $r->{ok} ) {
                # SM205: a theme.json written this way is validated EAGERLY too
                # (mirroring the page validator), so an agent editing a theme.json
                # sees name/value/coverage warnings without needing to re-activate.
                if ( ( $a->{path} // '' ) =~ m{(?:^|/)theme\.json$}
                    && ( $a->{path} // '' ) =~ m{lazysite/layouts/} ) {
                    my $tw = _validate_theme_json( $a->{path}, $a->{content} );
                    $r->{warnings} = $tw if @{$tw};
                }
                # SM776: only a PAGE gets the page validator. A stylesheet
                # written under a theme's assets/ came back with "page has no
                # title in front matter" - harmless, and exactly the kind of
                # warning that teaches an agent to ignore warnings from this
                # tool. A page is a .md file; everything else is a file.
                elsif ( ( $a->{path} // '' ) =~ /\.md\z/i ) {
                    my $v = _validate_page( undef, $a->{content}, $user );
                    if ( ref $v eq 'HASH' ) {
                        $r->{warnings} = $v->{warnings} if $v->{warnings} && @{ $v->{warnings} };
                        $r->{issues} = $v->{issues} if $v->{issues} && @{ $v->{issues} };
                    }
                }
            }
            return $r;
        },
    },
    # SM447: the data tables. An agent populating a table is the PRIMARY use
    # of the data extension, which is why these exist rather than leaving agents
    # to drive the control API - and why the API-only gap was recorded in
    # t/lint/23 as a schedule rather than a decision.
    #
    # THEY ALL ROUTE THROUGH Lazysite::Manager::Data, the same module the
    # control API calls, which in turn calls Lazysite::Data::Tables. Three
    # surfaces, one implementation - because two surfaces each assembling the
    # data layer for themselves is how they come to disagree about the same
    # question, and t/lint/57 exists because that has happened.
    #
    # The extension's enabled gate lives in that module (SM469), so these refuse
    # when it is disabled without each tool having to remember to ask.
    list_data_tables => {
        description => 'List the data tables this site declares - each with its title, and whether its descriptor is valid. A table is declared by a YAML file at lazysite/db/tables/<name>.yaml and holds SITE data: a product list, an events calendar, a directory. Call this FIRST on any task that mentions stored records, so you learn what exists rather than guessing a name. A table whose descriptor is broken is reported WITH its error rather than omitted, because a silently shorter list is the least useful thing this could do. Read-only.',
        cap         => 'manage_data',
        inputSchema => { type => 'object', properties => {},
            additionalProperties => JSON::PP::false },
        run => sub {
            return Lazysite::Manager::Data::action_data_tables();
        },
    },
    describe_data_table => {
        description => 'The declared shape of one data table: its fields, their types, which are required, and which field is the key. Call this BEFORE writing a row - the write is refused if a value does not fit its declared type, and this is how you find out what fits. Types are text, integer, decimal, boolean, date, datetime and enum; a decimal declares how many digits and decimal places it holds, and an enum declares its permitted values. Read-only.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                table => { type => 'string', description => 'The table name, as list_data_tables reports it' },
            },
            required => ['table'], additionalProperties => JSON::PP::false },
        run => sub {
            return Lazysite::Manager::Data::action_data_table( $_[0]->{table} );
        },
    },
    read_data_table_source => {
        description => 'The descriptor of one data table as the TEXT that was written - comments, key order and spacing intact. describe_data_table returns the parsed shape, which is right for reading; this is for a read-modify-write, where the descriptor goes back through save_data_table as the same text with one change. Read-only.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                table => { type => 'string', description => 'The table name, as list_data_tables reports it' },
            },
            required => ['table'], additionalProperties => JSON::PP::false },
        run => sub {
            return Lazysite::Manager::Data::action_data_table_source( $_[0]->{table} );
        },
    },
    read_data_rows => {
        description => 'Read rows from a data table. Ordering takes a DECLARED FIELD NAME, not an expression, and a field the table does not declare is refused with a reason rather than failing at the database. The row count is always capped, so this cannot return an unbounded listing. If the table is declared but has never been migrated, this succeeds with no rows and says pending_schema - which means run migrate_data_table, not that the table is empty. Read-only.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                table => { type => 'string', description => 'The table name' },
                order_by => { type => 'string', description => 'A declared field name to sort by' },
                order => { type => 'string', description => 'asc (default) or desc' },
                limit => { type => 'integer', description => 'Rows to return, 1 to 500. Leave it and `cursor` out for the first 200 rows, as before. When rows remain past the page the reply carries next_cursor, and `total` is the rows the table holds.' },
                offset => { type => 'integer', description => 'Rows to skip. `cursor` carries the same position as a token: send one or the other.' },
                cursor => { type => 'string', description => CURSOR_DOC },
            },
            required => ['table'], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            return Lazysite::Manager::Data::action_data_rows(
                $a->{table},
                order_by => $a->{order_by},
                order    => $a->{order},
                limit    => $a->{limit},
                offset   => $a->{offset},
                cursor   => $a->{cursor},
            );
        },
    },
    save_data_table => {
        description => 'Create or replace a table DESCRIPTOR - the YAML that declares a table\'s fields and their types. This is the only way to declare a table: the descriptor lives under lazysite/, which is a protected area no general file-writing tool can reach, so it is written here where it can be CHECKED first. A descriptor that does not load is refused with the reason - the field, the rule, the value - rather than stored and failing later at first use. Writing a descriptor does NOT change the stored table: call migrate_data_table afterwards, which applies what is safe and reports what it refuses.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                table => { type => 'string', description => 'The table name - lower-case letters, digits and underscores. This becomes the filename.' },
                descriptor => { type => 'string', description => 'The descriptor as YAML text. Keys: public, where, title, key, default_order, timestamps, indexes, writable_by, and fields (a mapping of name to {type, required, default, ...}). Types: text, integer, decimal, boolean, date, datetime, enum. A decimal declares digits and places; an enum declares values; a text field may set max and widget (input or textarea). Any field may set unique: true to say no two rows share its value - empty values are exempt, and adding it to a field that already has duplicates is reported rather than attempted. default_order names the field the table is ordered by when a binding does not say, with a leading - for descending. public defaults to FALSE: until it is true, an anonymous visitor cannot read the table through a page binding or the data endpoint, and it answers as though it does not exist. where (SM982) is one condition, field = value or field != value on a declared field, naming the rows page bindings and the data endpoint show - the rest stay hidden there (the manager, API and MCP see every row).' },
            },
            required => [ 'table', 'descriptor' ], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            return Lazysite::Manager::Data::action_data_table_save( $a->{table},
                $a->{descriptor} );
        },
    },
    migrate_data_table => {
        description => 'Bring the stored table into line with its descriptor, as far as is SAFE. Adding a field is applied, and a field with a default is filled in on the rows that predate it. Changing a field\'s type, tightening it to required, or removing it are REPORTED AND REFUSED, not performed - each of those rewrites the table and a sysop decides it. Returns both what was applied and what was blocked, and the blocked list is the half that explains why a column is not there yet. Safe to run repeatedly: a table already in line is a no-op.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                table => { type => 'string', description => 'The table name' },
            },
            required => ['table'], additionalProperties => JSON::PP::false },
        run => sub {
            return Lazysite::Manager::Data::action_data_migrate( $_[0]->{table} );
        },
    },
    plan_data_migration => {
        description => 'What migrate_data_table WOULD do, with nothing done - the safety step before a migration. Returns the additive changes it would apply and the changes it would refuse (a type change, a field tightened to required, a removal), each naming the field, and when something is blocked, the rebuild pre-flight too: which columns a rebuild would lose and which rows could not satisfy the new shape. Call this after changing a descriptor and BEFORE migrate_data_table, so a refused change is read about rather than discovered. Read-only.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                table => { type => 'string', description => 'The table name' },
            },
            required => ['table'], additionalProperties => JSON::PP::false },
        run => sub {
            return Lazysite::Manager::Data::action_data_migrate_plan( $_[0]->{table} );
        },
    },
    rebuild_data_table => {
        description => 'Perform a schema change that migrate_data_table REFUSES - changing a field\'s type, tightening it to required, or removing it. All three are the same operation underneath: the table is rebuilt, which is why they are not done because a descriptor changed. CONFIRM BY NAMING EACH COLUMN whose data will be lost, in confirm_lost: call without it first to be told which those are, then call again naming them. A list rather than a yes/no on purpose - agreeing to lose one column you read about must not agree to a second you did not notice. A safety export of every row is written before anything is dropped, and its path is returned. A reply with kind "blocked" is different from one with kind "needs_confirmation": it means existing ROWS cannot satisfy the new shape - a required field some rows leave empty, a value that will not convert to the new type - and NO confirmation can clear it. Fix the rows it names, then rebuild again.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                table        => { type => 'string', description => 'The table name' },
                confirm_lost => { type => 'array', items => { type => 'string' },
                    description => 'Every column whose data you accept losing. Omit to be told which they are without changing anything.' },
            },
            required => ['table'], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            return Lazysite::Manager::Data::action_data_rebuild( $a->{table},
                $a->{confirm_lost} );
        },
    },
    read_brief => {
        path_args => [qw(path)],
        description => 'Read the authoring brief for a content path - the "why" record SM073 invented, held out of band in the engine-owned brief store since SM245 (no .brief sidecar exists any more; migrated sites moved theirs into the store). Answers exists:false with an empty brief for a path nobody has briefed.',
        cap         => 'manage_briefs',
        cap_also    => 'manage_content',
        inputSchema => { type => 'object',
            properties => { path => { type => 'string', description => 'The content path the brief is about' } },
            required => ['path'], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            if ( my $no = _brief_refusal( $_[2], $a->{path} ) ) { return $no }  # SM976 F2
            _briefs( $_[1] );
            my $r = Lazysite::Manager::Briefs::action_brief_read( $a->{path} );
            # SM976 Q15j: a store entry that is not UTF-8 left the call with no
            # body, as a page did; it answers as one the tool cannot read.
            if ( ref $r eq 'HASH' && $r->{ok} && defined $r->{path} ) {
                ( my $rel = $r->{path} ) =~ s{^/+}{};
                my $bad = _unreadable_text( $rel, $r->{brief}, what => 'The brief of',
                    remedy => 'an operator saves the store entry lazysite/briefs/' . $rel
                        . ' as UTF-8 (iconv -t UTF-8); append_brief adds to it and cannot repair it',
                    remedy_short => 'an operator saves the store entry as UTF-8' );
                return $bad if $bad;
            }
            return $r;
        },
    },
    append_brief => {
        path_args => [qw(path)],
        description => 'Append one entry to a content path\'s authoring brief (append-only, like the sidecar it replaced): what changed and why, in your words. The store stamps the date and your identity. Use this when you make a substantive change to a page you maintain.',
        cap         => 'manage_briefs',
        inputSchema => { type => 'object',
            properties => {
                path => { type => 'string', description => 'The content path the brief is about' },
                entry => { type => 'string', description => 'The entry text (one log line; 64KB cap)' },
            },
            required => [ 'path', 'entry' ], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            if ( my $no = _brief_refusal( $_[2], $a->{path} ) ) { return $no }  # SM976 F2
            _briefs( $_[1] );
            return Lazysite::Manager::Briefs::action_brief_append( $a->{path}, $a->{entry} );
        },
    },
    list_briefs => {
        description => 'List every brief in the store: path, size, mtime, and whether it is an ORPHAN (no content answers its key - the brief was written for a path that never existed, or its page predates the engine carrying briefs through renames and deletes). The discovery half of the lifecycle: read_brief needs a path you already know; this answers WHICH paths have one.',
        cap      => 'manage_briefs',
        cap_also => 'manage_content',
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub {
            _briefs( $_[1] );
            my $r = Lazysite::Manager::Briefs::action_briefs_list();
            # SM976 F2: a confined grant is shown the briefs it reaches, and no other.
            if ( ref $r eq 'HASH' && ref $r->{briefs} eq 'ARRAY' ) {
                $r->{briefs} = [ grep {
                        Lazysite::Manager::Common::caller_may_reach_brief( $_->{path}, _grant_reach( $_[2] ) )
                } @{ $r->{briefs} } ];
                $r->{count} = scalar @{ $r->{briefs} };
            }
            return $r;
        },
    },
    delete_brief => {
        path_args => [qw(path)],
        description => 'Delete one brief store entry by its content path (as list_briefs reports it). The cleanup half of the lifecycle: an orphan surfaced by list_briefs is removed with this. Deleting a live page\'s brief discards its record of intent - prefer appending a correction with append_brief. Audited as brief-delete.',
        cap         => 'purge',    # SM591: the lateral grant
        inputSchema => {
            type     => 'object',
            required => ['path'],
            properties => { path => { type => 'string', description => 'The store entry to remove' } },
            additionalProperties => JSON::PP::false,
        },
        run => sub {
            if ( my $no = _brief_refusal( $_[2], $_[0]->{path} ) ) { return $no } # SM976 F2
            _briefs( $_[1] );
            return Lazysite::Manager::Briefs::action_brief_delete( $_[0]->{path} );
        },
    },
    drop_data_table => {
        description => 'Remove a table entirely - its descriptor, its stored rows, and every value in them. THIS EXISTS BECAUSE THERE WAS NO WAY BACK: declaring a table was reachable from three surfaces and removing one from none, and the descriptor lives under lazysite/ where every write channel refuses, so a table made by mistake or for a single test was permanent. CONFIRM BY NAMING THE TABLE EXACTLY in confirm: call without it first to be told what will be lost. A safety export of every row is written before anything is dropped and its path is returned, so a mistake is recoverable even though the table is not.',
        cap         => 'housekeeping',       # SM591: the lateral grant
        inputSchema => { type => 'object',
            properties => {
                table   => { type => 'string', description => 'The table name' },
                confirm => { type => 'string',
                    description => 'The table name again, exactly. Omit to be told what dropping it would remove, without changing anything.' },
            },
            required => ['table'], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            return Lazysite::Manager::Data::action_data_table_drop( $a->{table},
                $a->{confirm} );
        },
    },
    list_data_safety_exports => {
        description => 'List the safety exports that drop_data_table and rebuild_data_table wrote under lazysite/db/rebuilds/: file, table, kind (dropped or rebuild), stamp, size, mtime. A read. These accumulate - one per drop or rebuild - and this is how you see them; delete_data_safety_export clears one you no longer need.',
        cap => 'manage_data',
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub {
            return Lazysite::Manager::Data::action_data_safety_exports();
        },
    },
    delete_data_safety_export => {
        description => 'Delete one safety export by its file name as list_data_safety_exports reports it. Permanent: the export is the only copy of the rows a drop or a lossy rebuild removed, so read it (or confirm it is a throwaway) before clearing it. Audited as data-safety-export-delete.',
        cap         => 'purge',              # SM591: the lateral grant
        inputSchema => { type => 'object',
            properties => { file => { type => 'string', description => 'The export file name, exactly as listed' } },
            required => ['file'], additionalProperties => JSON::PP::false },
        run => sub {
            return Lazysite::Manager::Data::action_data_safety_export_delete( $_[0]->{file} );
        },
    },
    read_data_safety_export => {
        description => 'Read one safety export - the rows a drop or a lossy rebuild removed - by its file name as list_data_safety_exports reports it: table, key, fields and rows. This is how you JUDGE an export before clearing it, or before offering it back with restore_data_safety_export. A read.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => { file => { type => 'string', description => 'The export file name, exactly as listed' } },
            required => ['file'], additionalProperties => JSON::PP::false },
        run => sub {
            return Lazysite::Manager::Data::action_data_safety_export_read( $_[0]->{file} );
        },
    },
    restore_data_safety_export => {
        description => 'Offer a safety export\'s rows back to the table they came from. Without apply it is a PLAN (how many rows would be inserted or updated by key, and which columns can be restored); with apply:true it writes, through the same coercion as a live write. Columns the table no longer has are reported as not_restored_columns rather than refused - a lossy rebuild export is lossy by definition; to recover those columns, re-declare them and restore again. A drop export needs its table re-declared (and migrated) first; the refusal says so. Audited as data-safety-export-restore.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                file => { type => 'string', description => 'The export file name, exactly as listed' },
                apply => { type => 'boolean', description => 'Write the rows. Omit or false to see the plan.' },
            },
            required => ['file'], additionalProperties => JSON::PP::false },
        run => sub {
            return Lazysite::Manager::Data::action_data_safety_export_restore( $_[0]->{file},
                $_[0]->{apply} ? 1 : 0 );
        },
    },
    save_data_row => {
        description => 'Insert a row, or update one by its key. WITHOUT `key` this inserts; WITH `key` it updates that row and touches only the fields you send, leaving the rest alone. Every value is checked against the descriptor and a value that does not fit is REFUSED with the field named - a decimal with too many places is refused rather than rounded, because a store that quietly rounds money is worse than one that will not take it. An unknown field name is refused rather than ignored, so a typo cannot look like a successful write.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                table => { type => 'string', description => 'The table name' },
                key => { type => 'string', description => 'The key of the row to UPDATE. Omit to insert a new row.' },
                row => { type => 'object', description => 'The field values, as an object. Send values as strings for decimal fields so no precision is lost on the way here.' },
            },
            required => [ 'table', 'row' ], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            return { ok => 0, error => 'row must be an object' }
                unless ref $a->{row} eq 'HASH';
            return Lazysite::Manager::Data::action_data_row_save( $a->{table},
                $a->{key}, $a->{row}, source => 'mcp' );
        },
    },
    delete_data_row => {
        description => 'Delete one row by its key. Deleting a row that is not there is REFUSED rather than reported as success, so a mistaken key does not read as a completed deletion. There is no bulk delete and no delete-by-filter: removing many rows is a decision a sysop makes, not one an agent reaches by accident.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                table => { type => 'string', description => 'The table name' },
                key => { type => 'string', description => 'The key of the row to delete' },
            },
            required => [ 'table', 'key' ], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            return Lazysite::Manager::Data::action_data_row_delete( $a->{table},
                $a->{key}, source => 'mcp' );
        },
    },
    # SM1355 (ruling 156): a row's availability switch, the row history and undo,
    # and the wizards that build a row one question at a time. Gated as
    # save_data_row is (manage_data); each write is recorded as from mcp.
    switch_row => {
        description => 'Switch one row of a table on or off - a dish available today, a service this week. The table names its availability field in its descriptor (`availability: <boolean field>`); describe_data_table shows it. The switch is immediate (no copy, no preview, no wizard) and is ONE recorded change: the answer names it (`change`), and undo_row_change with it puts the row back. A row already in that state is not written (`unchanged`). A page shows the switched-on rows with the binding db:<table>(available).',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                table => { type => 'string', description => 'The table name' },
                key => { type => 'string', description => 'The key of the row to switch' },
                available => { type => 'boolean', description => 'true: available now; false: not' },
            },
            required => [ 'table', 'key', 'available' ], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            return Lazysite::Manager::Data::action_data_row_switch( $a->{table}, $a->{key},
                $a->{available}, source => 'mcp' );
        },
    },
    list_row_changes => {
        description => 'The recorded changes to a table\'s rows, newest first: each with its id, when, who, from where (manager, api, mcp, endpoint, wizard:<name>), what (insert, update, delete, switch, undo) and the row before and after. Pass `key` for one row\'s changes. A change\'s id is what undo_row_change takes; `undoable` says whether it still can be. Changes are kept for the table\'s `row_history_days` (default 90, in the answer) and removed after it, a deleted row\'s included. Read-only.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                table => { type => 'string', description => 'The table name' },
                key   => { type => 'string', description => 'Optional: one row\'s key' },
                limit => { type => 'integer', description => LIMIT_DOC . ' Without limit or cursor: the newest 50, at most 200.' },
                cursor => { type => 'string', description => CURSOR_DOC },
            },
            required => ['table'], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            return Lazysite::Manager::Data::action_data_row_changes( $a->{table}, key => $a->{key},
                limit => $a->{limit}, cursor => $a->{cursor} );
        },
    },
    undo_row_change => {
        description => 'Put a row back as it was before one recorded change (from list_row_changes, or the `change` a switch, a wizard or a row save answered). An insert is undone by removing the row, a delete by putting the row back, anything else by writing back the fields it changed. The undo is itself a recorded change. REFUSED, nothing written, when the row changed after that change (`stale-change`, showing both), when it was undone already, or when it is older than the table\'s row history period (`expired-change`).',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                table  => { type => 'string',  description => 'The table name' },
                change => { type => 'integer', description => 'The change id to undo' },
            },
            required => [ 'table', 'change' ], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            return Lazysite::Manager::Data::action_data_row_undo( $a->{table}, $a->{change},
                source => 'mcp' );
        },
    },
    list_wizards => {
        description => 'The site\'s wizards: each builds or edits one row of a data table by asking one question per step. Each with its name, title, table and number of steps; one that does not load says why. Run one with run_wizard. Read-only.',
        cap => 'manage_data',
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub { Lazysite::Manager::Data::action_data_wizards() },
    },
    run_wizard => {
        description => 'Run a wizard step by step. Send the answers so far (`answers`, field => answer); the reply is the next `question` (its ask, type, help, options, whether it is required, and on an edit the row\'s `current` value) or `complete: true` with the row it would write. Ask the person each question in turn; never invent an answer. Answer null to skip an OPTIONAL step; a REQUIRED step cannot be skipped (`kind: required`, the question asked again). When complete, send the same answers with `save: true` to write the row: a new row, or with `key` an update of that row. The write is recorded as from wizard:<name>; the answer names the `change` (undo_row_change).',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                wizard => { type => 'string', description => 'The wizard name, from list_wizards' },
                key => { type => 'string', description => 'Optional: the key of the row to EDIT. Omit to build a new row.' },
                answers => { type => 'object', description => 'The answers so far, field => answer (a list for a choices step, true/false for yes/no)' },
                save => { type => 'boolean', description => 'true: write the row once every question is answered' },
            },
            required => ['wizard'], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            return Lazysite::Manager::Data::action_data_wizard_run( $a->{wizard}, key => $a->{key},
                answers => $a->{answers}, save => ( $a->{save} ? 1 : 0 ), source => 'mcp' );
        },
    },
    save_wizard => {
        description => 'Define a wizard, or replace one: `definition` is YAML naming the `table` and its `steps`, each with `field` (the table field it writes), `ask` (the question), `type` (text, price, choice, choices, yesno or date), and optionally `required`, `help`, `options` (for choice and choices) and `when` ({field: <an earlier step\'s field>, is: <answer or list>}). Checked against the table before it is stored, and refused by step and rule otherwise: a field the table requires must be asked by a required step with no `when`.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => {
                wizard => { type => 'string', description => 'The wizard name: lower-case letters, digits and _' },
                definition => { type => 'string', description => 'The wizard definition, as YAML' },
            },
            required => [ 'wizard', 'definition' ], additionalProperties => JSON::PP::false },
        run => sub { Lazysite::Manager::Data::action_data_wizard_save( $_[0]->{wizard}, $_[0]->{definition} ) },
    },
    # SM1364: the on-demand refresh of a sourced table - the schedule entry's
    # call, made as this grant's account.
    refresh_data_table => {
        description => 'Refresh a table that reads its rows from another system (its descriptor names a `source:` connector) now, instead of waiting for its schedule entry. Sends the entry\'s fixed fields through the source connector as this account - the connector\'s callers groups or manage_connectors decide whether it may - and writes the mapped columns of each item the source answers: a row it sends is updated, a new one inserted, and a row it no longer sends is removed (a recorded change undo_row_change reverses; an empty list removes nothing). A failed refresh changes nothing (the table keeps its last good rows) and says why. The answer carries `source` with `refreshed_at` and `age_seconds`, as describe_data_table does. Mapped columns are read-only on every tool; change them at the source.',
        cap         => 'manage_data',
        inputSchema => { type => 'object',
            properties => { table => { type => 'string', description => 'The sourced table' } },
            required => ['table'], additionalProperties => JSON::PP::false },
        run => sub {
            my ( $a, $user, $caps ) = @_;
            return Lazysite::Manager::Data::action_data_table_refresh( $a->{table},
                caps => $caps, groups => [@Lazysite::Auth::Acl::user_groups] );
        },
    },
    # SM1050 (P-1..P-3): the twins of groups-list and group-set, on the same
    # module. An MCP grant is always confined (SM648), so it sees the groups
    # relevant to its domains, and changes only the groups it created.
    list_groups => {
        description => 'List the groups a principal can be granted to: each with its name, the capabilities it turns on, how many accounts are directly in it, whether it is the operator group, and whether it shipped with the engine (seeded). A grant confined to some domains sees the groups those domains name in their allowed_groups, the groups it is in, and the groups it created with set_group - no others. Call this before naming a group in a permission rule or a table\'s writable_by, so a typo is not mistaken for a group that does not exist yet. Read-only.',
        cap => 'manage_users',
        inputSchema => { type => 'object', properties => {
                limit  => { type => q(integer), description => LIMIT_DOC },
                cursor => { type => q(string),  description => CURSOR_DOC },
        }, additionalProperties => JSON::PP::false },
        run => sub { Lazysite::Manager::Groups::groups_list( _groups_who( $_[1], $_[2] ), limit => $_[0]->{limit}, cursor => $_[0]->{cursor} ) },
    },
    set_group => {
        description => 'Create a group, or change one you created, and set what it may do: caps is an object of capability => true|false, e.g. {"webdav": true, "write_data": true}. A capability is turned on only if your grant holds it (the delegation limit); turning one off needs nothing. Never sets the operator flag. The whole request is checked before anything is written. It does not put anyone in the group: membership is managed by a person in the manager.',
        cap         => 'manage_users',
        inputSchema => { type => 'object',
            properties => {
                group => { type => 'string', description => 'the group name: letters, digits, _ or -' },
                caps => { type => 'object', description => 'capability => true (grant) or false (revoke)' },
            },
            required => ['group'], additionalProperties => JSON::PP::false },
        run => sub {
            Lazysite::Manager::Groups::group_set( $_[0]->{group}, $_[0]->{caps},
                _groups_who( $_[1], $_[2] ) );
        },
    },
    # SM1387: the twin of group-delete, on the same module.
    delete_group => {
        description => 'Delete a group you created with set_group, once nothing uses it. Refused while the group has a member (an account or a nested group) or anything names it - an access rule (set_permissions), a page\'s auth_groups, a domain\'s allowed_groups, a data table\'s writable_by, a form or handler, a lazysite.conf setting or another group - and the refusal names each. Remove those first. The operator group is never deleted. A token deletes only the groups it created with set_group, whatever domains its grant reaches; the operator deletes any group from the manager\'s Groups page.',
        cap         => 'manage_users',
        inputSchema => { type => 'object',
            properties => {
                group => { type => 'string', description => 'the group name' },
            },
            required => ['group'], additionalProperties => JSON::PP::false },
        run => sub {
            Lazysite::Manager::Groups::group_delete( $_[0]->{group}, _groups_who( $_[1], $_[2] ) );
        },
    },
   # SM1138 (slice A of SM1134), SM1343: the twin of address-profiles, on the same module.
   # Read-only: the profiles are changed by the operator, in the manager. An MCP grant is
   # always domain-confined (SM648), and the profiles are the instance's, so it is shown
   # the names and counts and not the addresses.
    list_address_profiles => {
        description => 'List the named address profiles an operator keeps for rules that limit access by the visitor\'s address: each with its name and how many entries it holds. A profile has no kind: a rule allows it by naming it under addresses, or denies it under addresses_deny, and deny wins. A grant not confined to some domains also sees the entries (a single address or a CIDR range, IPv4 or IPv6, each with a note) and who last changed it; a confined grant, which every MCP grant is, is not shown the site\'s addresses. Choose from this list when naming a profile in a rule: a name it does not carry is refused. Read-only; profiles are changed by the operator in the manager.',
        cap => 'manage_users',
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub { Lazysite::Manager::AddressProfiles::address_profiles( _groups_who( $_[1], $_[2] ) ) },
    },
    # n573 (SM1053, "Operator-run import"): the twin of accounts-import-stage, on
    # the same module. It stages and nothing more: the review - list, plan,
    # apply - is the operator's, in the manager, on a cookie (SM268), and has
    # no tool here.
    stage_accounts => {
        description => 'Stage a list of accounts for the site operator to create: accounts is a list of {username, email, groups}, or csv is the text "username,email,groups" with groups separated by ";". NEVER a password - a row carrying one refuses the whole list, and each person sets their own from a claim link. Creates nothing: the operator reviews a dry run in the manager and applies it, and may change existing accounts (address, groups) only as they tick. Groups that do not exist are left out. Answers the staged id, the count and the invalid rows; a list with no valid row stages nothing, keeps nothing and is refused with each invalid row named. A staged run is discarded with the control API\'s accounts-import-remove (its id), or by the operator.',
        cap         => 'manage_users',
        inputSchema => { type => 'object',
            properties => {
                accounts => { type => 'array', description => 'rows of {username, email, groups (a list)}',
                    items => { type => 'object' } },
                csv => { type => 'string', description => 'username,email,groups - groups separated by ;' },
            },
            additionalProperties => JSON::PP::false },
        run => sub {
            require Lazysite::Manager::AccountImport;
            Lazysite::Manager::AccountImport::stage( { accounts => $_[0]->{accounts}, csv => $_[0]->{csv} },
                actor => $_[1] );
        },
    },
    list_domains => {
        description => 'List the domains this instance serves - the primary site plus every configured domain, each with its content_root, layout, theme, nav and language settings, and which of those it INHERITS from the primary rather than setting itself. Call this FIRST on any task that mentions a domain, or before activate_theme / activate_layout on an instance that may serve more than one site: those are instance-wide without a host, and this is how you find out whether that matters. Read-only.',
        cap         => 'manage_domains',
        inputSchema => { type => 'object', properties => {},
            additionalProperties => JSON::PP::false },
        run => sub {
            # SM976: a grant is shown the domains it reaches, no others.
            my ( undef, undef, $caps ) = @_;
            my $r = Lazysite::Manager::Domains::domains_list();
            $r->{domains} = [ grep {
                    Lazysite::Manager::Common::caller_may_reach_domain( _grant_reach($caps),
                        host => $_->{host} )
            } @{ $r->{domains} || [] } ]
                if ref $r eq 'HASH' && $r->{ok};
            return $r;
        },
    },
    domain_set => {
        description => 'Set ONE presentation or routing key on ONE configured domain: theme, layout, site_name, site_url, nav_file, search_default, lang or lang_group. This is how a secondary domain gets its own look - binding a theme or layout here publishes that theme\'s assets and leaves every other domain, including the primary, untouched. To bind both a layout and a theme, call twice (layout first; until the theme is set, the layout call warns that the domain\'s theme is not one of the layout\'s and mirrors nothing), or call activate_layout with host, layout and theme. Does NOT create or remove domains. The host (default) is the primary site\'s row, which takes allowed_groups, locked_users and locked_groups only: grants add, so a group named on a secondary domain reaches the primary too only when the primary\'s row names it.',
        cap         => 'manage_domains',
        inputSchema => { type => 'object',
            properties => {
                host => { type => 'string', description => 'The configured domain, e.g. clienta.example, or (default) for the primary\'s row' },
                key => { type => 'string', description => 'theme | layout | site_name | site_url | nav_file | search_default | lang | lang_group | allowed_groups | locked_users | locked_groups (the last three also need manage_users)' },
                value => { type => 'string', description => 'The value; an empty string clears the override so the domain inherits the primary again. allowed_groups is a comma-separated list of groups, each @name or name and each a group on this site (stored as the name; the whole list is replaced); locked_users a comma-separated list of accounts on this site; locked_groups a list of groups whose members can reach ONLY the domains that lock them. A name the site does not have is refused' },
            },
            required => [ 'host', 'key' ], additionalProperties => JSON::PP::false },
        run => sub {
            my ( $a, undef, $caps ) = @_;
            # SM975: no scope = no domain. This tool asked nothing of the scope,
            # so a grant naming none set keys on every domain; it is refused
            # now, as site_backup and site_apply refuse it (_croot_outside_scope).
            return Lazysite::Manager::Common::no_scope_refusal() unless _names_a_scope($caps);
            # content_root is deliberately not settable here: repointing a live
            # domain's content is a migration, not a presentation tweak, and it
            # belongs with site_apply where a safety snapshot is taken.
            return { ok => 0, kind => 'refused',
                error => 'content_root cannot be set through this tool - repointing '
                    . 'a domain\'s content is a migration. Use site_apply, which '
                    . 'takes a snapshot first.' }
                if ( $a->{key} // '' ) eq 'content_root';
            # SM976: SM647 made allowed_groups and locked_users need manage_users
            # as well as manage_domains, and confined domain-set to the caller's
            # scope - on the control API. This tool asked neither, so a grant
            # scoped to one domain wrote another domain's access groups.
            return { ok => 0, kind => 'forbidden',
                error => "Setting '$a->{key}' decides WHO may reach this domain's "
                    . "content, so it requires the 'Users & groups' permission "
                    . '(manage_users) as well as domain management.' }
                if ( $a->{key} // '' ) =~ /\A(?:allowed_groups|locked_users|locked_groups)\z/
                && !$caps->{manage_users};
            if ( my $r = _host_reach_refusal( $caps, $a->{host} ) ) { return $r }
            return _domain_presentation_set( $a->{host}, $a->{key}, $a->{value} // '' );
        },
    },
    # SM466 / SM456: the field agent could not confirm what a VISITOR receives.
    #
    # Every tool it held answered a different question - preview_page renders
    # through the manager, read_page returns source, page_status reports
    # metadata. Per-Host routing is what makes those different questions rather
    # than three views of one: the layout is chosen from the Host, so a
    # docroot-shaped tool cannot report it.
    #
    # Fetching the page directly does work and is not the answer: it is egress
    # outside the grant model, and a result obtained that way cannot be
    # attributed to any capability the partner holds. A grant cannot attribute
    # its own access.
    #
    # This is the existing preview-public action - which already renders as an
    # anonymous visitor under the owning domain's Host - given an MCP door and
    # taught to report the layout and theme the visitor actually got.
    preview_public_page => {
        path_args => [qw(path)],
        description => 'Render ONE page exactly as an anonymous visitor would receive it - no session, no token, under the Host that owns the path - and report whether it is publicly visible, which layout and theme were actually used, and an excerpt. Use this to CONFIRM a change rather than assuming it: what a page should look like is a question about configuration, and what a visitor got is a question about the response, and they come apart. A page that renders through the built-in fallback reports no layout, which is itself the answer to "why does this look wrong". Read-only: nothing is published and no cache is written.',
        cap         => 'manage_content',
        inputSchema => { type => 'object',
            properties => {
                path => { type => 'string', description => 'The page path, e.g. /about or /clients/index. Omitted means the home page, "/" - the same default the control API applies, so the two surfaces answer identically.' },
            },
            additionalProperties => JSON::PP::false },
        run => sub {
            my $r = Lazysite::Manager::Domains::preview_public( $_[0]->{path} );
            # SM976 Q15j: a page that is not UTF-8 says so, as the other
            # single-page reads do; judged through action_read, so a page the
            # caller may not read is not described. SM1066: whatever the render
            # answered. This asked only after a render-failed, and a processor
            # that runs answers such a page with a 200 of mojibake or a 500, not
            # that; t/unit/mcp/31 met the rule only because its rig had no
            # processor to find. preview_public returns an excerpt already
            # decoded, so the page's own bytes are the one place to tell.
            if ( ref $r eq 'HASH' ) {
                my $src = _resolve_page_path( $_[0]->{path} // '/' );
                my $rd  = action_read( $src, $_[1] );
                if ( ref $rd eq 'HASH' && $rd->{ok} ) {
                    my $bad = _unreadable_text( $src, $rd->{content} );
                    return $bad if $bad;
                }
            }
            return $r;
        },
    },
    preview_domain => {
        description => 'Render a configured domain\'s home page exactly as an anonymous visitor would see it under that Host - its own content root, layout, theme and nav - and return the HTML. Works before DNS or TLS point at the domain, because the render is server-side, so use it to CHECK a domain you have just configured rather than guessing. Read-only: nothing is published and no cache is written.',
        cap         => 'manage_domains',
        inputSchema => { type => 'object',
            properties => { host => { type => 'string', description => 'The configured domain to render' } },
            required => ['host'], additionalProperties => JSON::PP::false },
        run => sub {
            my ( $a, undef, $caps ) = @_;
            if ( my $r = _host_reach_refusal( $caps, $a->{host} ) ) { return $r }  # SM976
            return Lazysite::Manager::Domains::domain_preview( $a->{host} );
        },
    },
    site_backup => {
        description => 'Package one configured domain\'s SITE - its content, nav, referenced theme + layout, and presentation settings - into a portable .tar.gz stored alongside the backups (download it with the backup tooling). Excludes extensions, instance settings and secrets, so it is safe to hand to a client\'s own instance. Requires manage_domains and access to that domain.',
        cap         => 'manage_domains',
        inputSchema => {
            type       => 'object',
            properties => { host => {
                    type        => 'string',
                    description => 'The configured domain to package, e.g. shop.clienta.com',
            } },
            required             => ['host'],
            additionalProperties => JSON::PP::false,
        },
        run => sub {
            my ( $a, $user, $caps ) = @_;
            my $host = lc( $a->{host} // '' );
            return { ok => 0, error => 'A host is required' } unless length $host;
            my $row = _domain_row($host);
            return { ok => 0, error => "Not a configured domain: $host" } unless $row;
            my $croot = $row->{content_root} // '';
            if ( _croot_outside_scope( $caps, $croot ) ) {
                return { ok => 0, error => "You do not have access to the content of $host." };
            }
            local $Lazysite::Manager::SitePackage::auth_user = $user;
            return package_create($host);
        },
    },
    site_apply => {
        description => 'Apply a previously created/uploaded site package (a lazysite-site-*.tar.gz already in the backups area) onto a target domain on this instance: copies its content into the domain content root, installs the bundled theme/layout if missing, places the nav, and sets the domain presentation. Omit host to apply to the default site. Requires manage_domains + access to the target. A safety snapshot of the docroot IS taken before anything is written, and its name is returned as `safety`, so an apply is always reversible - tell the sysop that name if they need to roll back. If the snapshot cannot be taken the apply is refused rather than proceeding without one.',
        cap         => 'manage_domains',
        inputSchema => {
            type       => 'object',
            properties => {
                name => { type => 'string', description => 'The package file name in the backups area (lazysite-site-*.tar.gz)' },
                host => { type => 'string', description => 'Target configured domain; omit for the default site' },
                clean => { type => 'boolean', description => 'Remove existing content under the target root first' },
                # SM263: opt IN to taking the package's identity. The default -
                # keeping the TARGET's site_url and site_name - is right for
                # migrating a package onto a new domain, which is the common
                # case; adopting the source's is right when cloning a site as-is
                # to hand over. The control API has had this since SM193 and MCP
                # had no way to ask for it at all.
                adopt_identity => { type => 'boolean',
                    description => "Take the PACKAGE's site_url and site_name instead of keeping the target domain's own. Default false: the target keeps its identity, so a clone never advertises the source's address. Set true only when the package IS the site being moved." },
            },
            required             => ['name'],
            additionalProperties => JSON::PP::false,
        },
        run => sub { _site_apply( $_[0], $_[1], $_[2] ) },
    },
    replace_text => {
        path_args => [qw(path)],
        description => 'Edit a file by replacing exact text - safer than rewriting the whole file for a small change to a page with HTML / front matter / scripts. Replaces every occurrence of "old" with "new"; errors if "old" is not present. read_file first to copy the exact text (including whitespace).',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                path => { type => 'string' },
                old => { type => 'string', description => 'exact text to find (must match including whitespace)' },
                new => { type => 'string', description => 'replacement text' },
            },
            required => [ 'path', 'old', 'new' ], additionalProperties => JSON::PP::false },
        run => sub {
            my ( $a, $user ) = @_;
            my $old = $a->{old};
            return { ok => 0, error => 'old text must not be empty' } unless defined $old && length $old;
            my $r = action_read( $a->{path}, $user );
            return $r unless ref $r eq 'HASH' && $r->{ok};
            my @parts = split /\Q$old\E/, $r->{content}, -1;
            my $count = @parts - 1;
            return { ok => 0, error => 'text not found in ' . ( $a->{path} // '' ) } unless $count;
            my $content = join( ( defined $a->{new} ? $a->{new} : '' ), @parts );
            # SM1310 (ruling 51 (a), T-06): SAVED WITH THE MODIFICATION TIME IT
            # READ, so action_save's conflict check runs. It passed undef, which
            # skips the check, and of two agents replacing text in one page at
            # once, each answered "replacements: 1" and the later save wrote the
            # page it had read over the other's change.
            my $s = action_save( $a->{path}, $user, $content, $r->{mtime} );
            if ( ref $s eq 'HASH' && $s->{conflict} ) {
                return { %$s, kind => 'conflict',
                    error => "'" . ( $a->{path} // '' ) . "' was changed by another save while "
                        . 'this one was being made, so nothing was written. Run replace_text '
                        . 'again: it reads the file afresh.' };
            }
            $s->{replacements} = $count if ref $s eq 'HASH' && $s->{ok};
            return $s;
        },
    },
    copy_file => {
        path_args => [qw(to from)],
        description => 'Copy a text file to a new path - templating a new page from an existing one. Refuses a destination that already exists (use write_file to replace a file). The destination starts with a fresh ACL.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => { from => { type => 'string' }, to => { type => 'string' } },
            required   => [ 'from', 'to' ], additionalProperties => JSON::PP::false },
        run => sub {
            my ( $a, $user ) = @_;
            my $r = action_read( $a->{from}, $user );
            return $r unless ref $r eq 'HASH' && $r->{ok};
            # SM977 (ruled 2026-10-09, "Refuse existing target"): a new path, as
            # the manager's copy and this description say - it overwrote one.
            if ( my $no = copy_target_refusal( $a->{to} ) ) { return $no }
            return action_save( $a->{to}, $user, $r->{content}, undef );
        },
    },
    get_permissions => {
        path_args => [qw(path)],
        description => 'Read the access-control list for a path (owner + per-user / @group read & write grants). For a page, asked by its path or its stem (/about for about.md), it answers the rule that governs the page; `key` names the key that holds it (and `keys` both, when the page and its stem each hold part). Call this before set_permissions to see the current state.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => { path => { type => 'string' } },
            required   => ['path'], additionalProperties => JSON::PP::false },
        run => sub { action_acl_get( $_[0]->{path}, $_[1] ) },
    },
    move_file => {
        path_args => [qw(to from)],
        description => 'Rename or move a file: re-keys its ACL and PRESERVES its content history across the move. Always use this (or rename_page for a page) to relocate a file - never write a new file at the destination and delete the old one, which starts a fresh history and loses the past.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => { from => { type => 'string' }, to => { type => 'string' } },
            required   => [ 'from', 'to' ], additionalProperties => JSON::PP::false },
        run => sub { action_move( $_[0]->{from}, $_[0]->{to}, $_[1] ) },
    },
    delete_file => {
        path_args => [qw(path)],
        description => 'Delete a file by site-relative path. A delete ends the file\'s content history thread (a later file at the same path starts clean). To RELOCATE a file, use move_file, not delete-then-recreate, so its history follows.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => { path => { type => 'string' } },
            required   => ['path'], additionalProperties => JSON::PP::false },
        run => sub { action_delete( $_[0]->{path}, $_[1] ) },
    },
    set_permissions => {
        path_args => [qw(path)],
        description => 'Set the ACL for a file OR a folder prefix: owner, read/write lists (users or @groups), the draft flag, and the address profiles that limit it by the address a visitor comes from (addresses, addresses_deny). A folder prefix (a path ending in /) gates or hides every page and asset beneath it. PARTIAL UPDATE: fields you omit keep their current value - so setting a read list on a DRAFT section leaves it draft (still a 404). The API equivalent of the Publish button is {"draft": false} alongside your grants.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                path => { type => 'string' },
                read => { type => 'string', description => 'comma-separated users / @groups' },
                write => { type => 'string' },
                draft => { type => 'boolean',
                    description => 'Hide this path outright: 404 to the public and absent from the sitemap, feeds and every listing, previewable by a signed-in editor. Omit to leave the current setting alone; false clears it and publishes.' },
                addresses => { type => 'string',
                    description => 'Comma-separated names of the address profiles to ALLOW: the path is served only to a visitor whose address is in one of them (and every enclosing folder rule that names profiles says the same). A profile has no kind of its own: the same profile may be allowed here and denied elsewhere. A name the store does not hold is refused, naming it: choose from list_address_profiles. Omit to leave the current setting alone; empty clears it.' },
                addresses_deny => { type => 'string',
                    description => 'Comma-separated names of the existing address profiles (list_address_profiles) to DENY: a visitor whose address is in one of them is refused, whatever else allows it. Omit to leave the current setting alone; empty clears it.' },
                history => { type => 'boolean',
                    description => 'SM1324: keep a version history for this protected FOLDER, in a private repository beside the private store (never the public one). History reads (list_versions, view_version, restore_version) apply the folder\'s read rule. It covers the rules nested in the folder; false on a nested rule takes that path out (ruling 100), and false on the folder stops recording. Omit to leave the current setting alone, or to inherit. What was recorded is kept; only the operator deletes it (lazysite acl purge-history). Off by default.' },
            },
            required => ['path'], additionalProperties => JSON::PP::false },
        run => sub {
            action_acl_set( $_[0]->{path}, $_[1], $_[0]->{read}, $_[0]->{write},
                undef, $_[0]->{draft},
                { addresses => $_[0]->{addresses}, addresses_deny => $_[0]->{addresses_deny},
                    history => $_[0]->{history} } );
        },
    },
    # SM1263 (ruled 2026-10-22): acl-remove's MCP twin. set_permissions with empty
    # lists leaves an owner-only rule behind; this takes the rule off, as the
    # control API's acl-remove and `lazysite acl remove` do - the same function
    # (Files::action_acl_remove), so the same owner refusal, the same "/" for the
    # site-wide rule, the same content moved back into the document root.
    remove_permissions => {
        path_args => [qw(path)],
        description => 'Remove the access rule on a file OR a folder prefix (a path ending in /), or the site-wide rule ("/"): its owner, read/write lists, draft flag and address profiles all go, and the path is then governed by whatever rule sits above it, or by none. Only the rule\'s owner (or an operator) may remove it. Removing a draft or read rule PUBLISHES what it held back. A path with no rule answers removed: 0. Use set_permissions to change a rule instead of removing it.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => { path => { type => 'string' } },
            required   => ['path'], additionalProperties => JSON::PP::false },
        run => sub { action_acl_remove( $_[0]->{path}, $_[1] ) },
    },
    list_themes => {
        description => 'List the themes installed across all layouts (with which is active), so you can discover what is available without activating each in turn.',
        cap => 'manage_themes',
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub { action_themes_list_all() },
    },
    theme_tokens => {
        description => 'Discover a layout or theme\'s design-token vocabulary WITHOUT activating anything: give theme for that theme\'s parsed config (group->key->value); give layout for its declared token block (if any) plus its default theme\'s config as exemplar values (derived:true when nothing is declared); give neither for the active layout+theme.',
        cap         => 'manage_themes',
        inputSchema => { type => 'object',
            properties => {
                theme => { type => 'string', description => 'theme name (resolved under its layout, or the active one)' },
                layout => { type => 'string', description => 'layout name; without theme, returns its token vocabulary + exemplar values' },
            },
            additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            my %p;
            $p{theme}  = $a->{theme}  if defined $a->{theme};
            $p{layout} = $a->{layout} if defined $a->{layout};
            action_theme_tokens( \%p );
        },
    },
    activate_theme => {
        description => 'Activate a theme. WITHOUT `host` this is INSTANCE-WIDE: it changes the theme of the whole site, every domain that inherits it included - on a multi-domain instance that is almost never what you want. WITH `host` it binds the theme to that one configured domain and publishes its assets, leaving every other domain untouched. Call list_domains first if you are not certain the instance serves only one site. Clears the HTML cache. A grant confined to some domains is refused the instance-wide form: it binds its own domains with host.',
        cap         => 'manage_themes',
        inputSchema => { type => 'object',
            properties => {
                theme => { type => 'string' },
                host  => { type => 'string',
                    description => 'A configured domain to bind this theme to. Omit ONLY when you mean the whole instance.' },
            },
            required => ['theme'], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            # SM238: with a host, this is a per-domain BINDING, not an instance
            # activation - so it routes through domain_set, which mirrors the
            # theme's assets under that domain's own layout (SM241) and never
            # touches the site-wide theme: key. Without a host the old
            # instance-wide behaviour is unchanged.
            if ( defined $a->{host} && length $a->{host} ) {
                if ( my $r = _binding_refusal( $_[2], $a->{host} ) ) { return $r } # SM976
                return _domain_presentation_set( $a->{host}, 'theme', $a->{theme} );
            }
            return action_theme_activate( $a->{theme}, {} );
        },
    },
    create_theme => {
        description => 'Scaffold a validated theme under a layout in ONE step (instead of the five-step create-dirs / write theme.json / remember assets/ / write CSS / activate sequence). Give layout + name + a config (group->key->value of design tokens). Omit css to copy the layout default theme\'s main.css as the starting point (the config restyles it via the var(--theme-*) fallback chain). Validates the name and config values EAGERLY (rejects with kind:"validation" before writing anything). If the layout declares a token vocabulary (SM203), returns coverage warnings (never rejects). activate:true makes it live (mirror build + cache clear), same as activate_theme. Returns created paths, warnings, and a preview URL.',
        cap         => 'manage_themes',
        inputSchema => {
            type       => 'object',
            properties => {
                layout => { type => 'string', description => 'the installed layout to create the theme under' },
                name => { type => 'string', description => 'theme name ([A-Za-z0-9_-]+)' },
                config => { type => 'object',
                    description => 'design tokens as group->key->value, e.g. {"colours":{"primary":"#0044CC"}}' },
                css => { type => 'string', description => 'optional main.css; omit to copy the layout default theme CSS' },
                activate => { type => 'boolean', description => 'activate the theme after creating it (default false)' },
                description => { type => 'string' },
                tags        => { type => 'array', items => { type => 'string' } },
            },
            required             => [ 'layout', 'name' ],
            additionalProperties => JSON::PP::false,
        },
        run => sub {
            my $a = $_[0];
            # SM976 R1: activate:true makes it the INSTANCE's theme, as
            # activate_theme without a host does, which a domain-confined grant
            # does not do. Creating it is a new theme nothing serves, and stays.
            if ( $a->{activate} ) {
                my $no = Lazysite::Manager::Common::instance_wide_refusal(
                    action => 'create_theme with activate',
                    scopes => ( ( $_[2] || {} )->{dav_scopes} || [] ) );
                return $no if $no;
            }
            my %p = ( layout => $a->{layout}, name => $a->{name} );
            $p{config}      = $a->{config}      if defined $a->{config};
            $p{css}         = $a->{css}         if defined $a->{css};
            $p{activate}    = $a->{activate}    if defined $a->{activate};
            $p{description} = $a->{description} if defined $a->{description};
            $p{tags}        = $a->{tags}        if defined $a->{tags};
            action_create_theme( \%p );
        },
    },
    copy_theme => {
        description => 'Copy an installed theme to a new name under the same layout - the FIRST step of changing a live theme. The theme being served is read-only on every surface (write_file into it is refused), so: copy_theme, edit the copy with write_file / replace_text under its path, then activate_theme. The copy carries the source\'s files and asset mirror, is named as its own theme, and is yours to delete_theme. Nothing changes on the live site until you activate.',
        cap         => 'manage_themes',
        inputSchema => {
            type       => 'object',
            properties => {
                theme => { type => 'string', description => 'the theme to copy: its directory name, or its path lazysite/layouts/<layout>/themes/<name> (which names the layout too)' },
                new_name => { type => 'string', description => 'the name for the copy ([A-Za-z0-9_-]+, lower-cased)' },
                layout => { type => 'string', description => 'the layout both live under; default the active layout' },
            },
            required             => [ 'theme', 'new_name' ],
            additionalProperties => JSON::PP::false,
        },
        run => sub {
            my $a = $_[0];
            return action_theme_copy( $a->{theme}, $a->{new_name},
                { layout => $a->{layout} } );
        },
    },
    # SM1291 (K-5): the control API's theme-upload, over MCP. The same function
    # does the work (Manager::Themes::action_theme_upload), so the checks, the
    # size limit and the refusals are one set; the audit row is theme-upload's.
    install_theme => {
        description => 'Install a theme from a ZIP archive in one call, its fonts and images with it - what the manager\'s Upload Theme does, through the same code and the same checks. The zip holds theme.json at its root (with `layouts`, every one of them installed) and the theme\'s files; an `assets/` folder in it is what browsers fetch, mirrored to /lazysite-assets/LAYOUT/THEME/, and nothing outside it is served: put main.css in assets/ (a theme with stylesheets only outside it installs with a `warnings` entry naming them, and renders unstyled). Every entry is checked before any is extracted: no absolute path, no `..`, no symbolic link, no file type a web server would run. The theme is installed under each layout it names; if one of that name is already installed it is installed BESIDE it under a dated name (YYYYMMDD-name, given as `installed_as`), never over it. Nothing is activated: check it with preview_page `theme`, then activate_theme. The archive is limited to the site\'s upload limit, named in the refusal. Give `content_base64` as standard base64.',
        cap         => 'manage_themes',
        inputSchema => {
            type       => 'object',
            properties => {
                content_base64 => { type => 'string', description => 'the zip archive, base64-encoded' },
                filename => { type => 'string', description => 'the archive\'s file name, for the record (optional)' },
            },
            required             => ['content_base64'],
            additionalProperties => JSON::PP::false,
        },
        run => sub { _install_theme( $_[0], $_[1] ) },
    },
    activate_layout => {
        description => 'Activate a layout (optionally naming a compatible theme). WITHOUT `host` this is INSTANCE-WIDE and changes the whole site. WITH `host` it binds the layout to that one configured domain and leaves the others alone. Call list_domains first if the instance may serve more than one site. A grant confined to some domains is refused the instance-wide form: it binds its own domains with host.',
        cap         => 'manage_layouts',
        inputSchema => { type => 'object',
            properties => {
                layout => { type => 'string' },
                theme  => { type => 'string' },
                host   => { type => 'string',
                    description => 'A configured domain to bind this layout to. Omit ONLY when you mean the whole instance.' },
            },
            required => ['layout'], additionalProperties => JSON::PP::false },
        run => sub {
            my $a = $_[0];
            if ( defined $a->{host} && length $a->{host} ) {
                # SM238: bind the layout, then the theme if one was named, so a
                # single call leaves the domain in a consistent, servable state
                # rather than a layout with the previous layout's theme.
                if ( my $no = _binding_refusal( $_[2], $a->{host} ) ) { return $no } # SM976
                my $r = _domain_presentation_set( $a->{host}, 'layout', $a->{layout} );
                return $r unless $r->{ok};
                return $r unless defined $a->{theme} && length $a->{theme};
                return _domain_presentation_set( $a->{host}, 'theme', $a->{theme} );
            }
            my $p = {};
            $p->{theme} = $a->{theme} if defined $a->{theme};
            return action_layout_activate( $a->{layout}, $p );
        },
    },
    list_layout_catalogue => {
        description => 'List the layouts available in the configured layouts repo (its manifest.json): each layout, its version, default theme, and its themes - annotated with what is already installed. Discover what install_layout can pull, without downloading anything.',
        cap => 'manage_layouts',
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub { action_layouts_manifest() },
    },
    install_layout => {
        description => 'Install a layout and its theme(s) from the repo on demand. Installing does NOT activate: the layout is placed on the site and nothing visitors see changes until you call activate_layout (SM176 - activating is the part that changes the live site, so it is always asked for explicitly). By default installs the layout default_theme; pass theme for a specific one, or all:true for every theme. Mirrors assets and clears the cache. Use list_layout_catalogue first to see names. To SWITCH the site to a different layout: install_layout, then activate_layout, then delete the old one if it is no longer wanted - deleting the ACTIVE layout is always refused, so never delete first.',
        cap         => 'manage_layouts',
        inputSchema => { type => 'object',
            properties => {
                layout => { type => 'string', description => 'layout name from list_layout_catalogue' },
                theme => { type => 'string', description => 'optional specific theme; default is the layout default_theme' },
                all => { type => 'boolean', description => 'install every theme for the layout' },
                update => { type => 'boolean', description => 'overwrite an already-installed layout (e.g. to push a layout fix); the old one is snapshotted, its themes/ kept' },
                activate => { type => 'boolean', description => 'activate after install (default false)' },
            },
            required => ['layout'], additionalProperties => JSON::PP::false },
        run => sub {
            my $a   = $_[0];
            my %req = ( layout => $a->{layout} );
            $req{theme}    = $a->{theme}    if defined $a->{theme};
            $req{all}      = $a->{all}      if defined $a->{all};
            $req{update}   = $a->{update}   if defined $a->{update};
            $req{activate} = $a->{activate} if defined $a->{activate};
            action_layout_install( encode_json( \%req ) );
        },
    },
    delete_layout => {
        description => 'Delete an installed layout AND its themes. Refuses the ACTIVE layout - when switching layouts, install the replacement with install_layout, activate it with activate_layout, and only then delete the old one. A recovery snapshot is kept and the web asset mirror is cleared.',
        cap         => 'manage_layouts',
        inputSchema => { type => 'object',
            properties => { layout => { type => 'string' } },
            required   => ['layout'], additionalProperties => JSON::PP::false },
        run => sub { action_layout_delete( $_[0]->{layout} ) },
    },
    delete_theme => {
        description => 'Delete a theme YOU created with create_theme. You cannot remove a theme created by anyone else, or one that predates this account - that stays an operator action from the manager. Refuses the ACTIVE theme, and any theme a configured domain is using, naming the domains. Give the name for a theme under the active layout, or its path lazysite/layouts/<layout>/themes/<name> for one under any layout; a path into a served copy (/lazysite-assets/...) is refused, naming the source. Use this to clear an experiment rather than leaving it behind: a theme you abandon stays in the site\'s theme list until someone removes it.',
        cap         => 'manage_themes',
        inputSchema => { type => 'object',
            properties => { theme => { type => 'string',
                    description => 'the theme: its name under the active layout, as given to create_theme, or its path lazysite/layouts/<layout>/themes/<name> (which names the layout too)' } },
            required => ['theme'], additionalProperties => JSON::PP::false },
        run => sub {
            my ( $a, $user ) = @_;
            # SM262: always creator-restricted here. Every MCP caller is an
            # automated one, so there is no cookie-session case to distinguish -
            # the tool grants exactly "tidy up after yourself".
            return Lazysite::Manager::Themes::action_theme_delete( $a->{theme} // '',
                { restrict_to_creator => 1, user => $user } );
        },
    },
    # SM842: HANDLERS ARE FUNCTIONS A FORM OR THE SCHEDULE CALLS BY NAME, and
    # every surface creates, edits and deletes them - this one included,
    # reversing SM799's cookie-only rule. The DESTINATION decides who may:
    # a table handler needs manage_data, a connector handler manage_connectors,
    # an email or file handler manage_forms. Any of the three opens these tools;
    # Lazysite::Handlers refuses by name what the caller's grant does not cover.
    list_handlers => {
        description => 'List the delivery handlers - the named functions a form or the schedule calls - with each one\'s type, settings, whether it is enabled, the capability that governs it (cap), and what uses it (used_by: forms and schedule entries). Also returns `types`: every handler type with its fields, which is what save_handler accepts. A handler is created by whoever holds its destination\'s capability; binding a form to one that exists needs only manage_forms.',
        cap      => 'manage_forms',
        cap_also => [ 'manage_data', 'manage_connectors', 'manage_notifications' ],
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub {
            # SM1010 R5: the grant decides which handler types are listed.
            my $r = Lazysite::Handlers::action_handler_list( caps => $_[2] );
            # SM1051: the instance's handlers and the grant's own domains', no other.
            $r->{handlers} = [ grep { Lazysite::Manager::Common::caller_may_use_handler( $_, _grant_reach( $_[2] ) ) }
                    @{ $r->{handlers} } ]
                if ref $r eq 'HASH' && ref $r->{handlers} eq 'ARRAY';
            return $r;
        },
    },
    save_handler => {
        description => 'Create or replace a delivery handler by id. `type` is one of smtp (send email: from, to, subject_prefix, attach_files), file (save to a store: path), table (a row in a declared data table: table, fields as "form_field=column,...", keep_copy), or connector (send through a configured connector: connector). THE DESTINATION DECIDES: a table handler needs manage_data, a connector handler manage_connectors, smtp and file manage_forms - and changing a handler\'s type needs both. A field the type does not declare is refused by name. There is no webhook type: outbound HTTP goes through a connector. A `domain` (SM1051) binds the handler to one configured domain: a grant confined to some domains creates, changes and deletes only handlers of its own domains, and a handler with no domain is the instance\'s.',
        cap         => 'manage_forms',
        cap_also    => [ 'manage_data', 'manage_connectors', 'manage_notifications' ],
        inputSchema => {
            type                 => 'object',
            properties           => _handler_properties(),
            required             => [ 'id', 'type', 'name' ],
            additionalProperties => JSON::PP::false,
        },
        run => sub {
            # SM1051 (P-4): a grant saves only its own domains' handlers.
            my $old = Lazysite::Handlers::find_handler( Lazysite::Handlers::read_handlers() || [], $_[0]->{id} // '' );
            if ( my $no = Lazysite::Manager::Common::handler_reach_refusal( _grant_reach( $_[2] ),
                    new => ( $_[0]->{domain} // '' ), ( $old ? ( old => ( $old->{domain} // '' ) ) : () ) ) )
            {
                return $no;
            }
            return Lazysite::Handlers::action_handler_save( $_[0], caps => $_[2] );
        },
    },
    delete_handler => {
        description => 'Delete a delivery handler. Refused while any form or schedule entry uses it (the answer names them) - unbind those first. Needs the capability of the handler\'s destination.',
        cap         => 'manage_forms',
        cap_also    => [ 'manage_data', 'manage_connectors', 'manage_notifications' ],
        destructive => 1,
        inputSchema => { type => 'object',
            properties => { id => { type => 'string', description => 'the handler id' } },
            required   => ['id'], additionalProperties => JSON::PP::false },
        run => sub {
            # SM1051 (P-4): a grant deletes only its own domains' handlers.
            my $old = Lazysite::Handlers::find_handler( Lazysite::Handlers::read_handlers() || [], $_[0]->{id} // '' );
            if ( $old
                && ( my $no = Lazysite::Manager::Common::handler_reach_refusal( _grant_reach( $_[2] ),
                        old => ( $old->{domain} // '' ) ) ) )
            {
                return $no;
            }
            return Lazysite::Handlers::action_handler_delete( $_[0]->{id}, caps => $_[2] );
        },
    },
    # SM1072 (SM1010 R3): notify-outbox-list's twin. It shows recipients, so it
    # needs manage_notifications alone, and a grant sees only the rules of its
    # own domains.
    read_notify_outbox => {
        description => 'Read the notification outbox: the events notify rules have queued and not yet sent (queued, or retrying after a transport failure, with the last error), the messages held back by a rule\'s per-recipient cap (held), and those given up (failed, with the reason), and the events sent in the last 8 days (sent, with when and how many recipients on each channel, from the ledger) - plus `waiting` when the daemon\'s notify-outbox job is not taking them. With `id`, one event and the recipients it resolves to under the rule as it stands, with what was decided for each on each channel (sent, refused, held, pending). It shows who is written to, so it needs manage_notifications, and a grant confined to some domains sees only their rules.',
        cap         => 'manage_notifications',
        inputSchema => { type => 'object',
            properties => {
                rule => { type => 'string', description => 'only this notify rule\'s events' },
                id => { type => 'string', description => 'one event id, for its recipients' },
            },
            additionalProperties => JSON::PP::false },
        run => sub {
            require Lazysite::Outbox;
            my %reach = _grant_reach( $_[2] );
            return Lazysite::Outbox::outbox_list( docroot => $DOCROOT, rule => $_[0]->{rule}, id => $_[0]->{id},
                may_see => sub {
                    !Lazysite::Manager::Common::handler_reach_refusal( %reach,
                        old => ( $_[0] ? $_[0]{domain} // '' : '' ) );
                } );
        },
    },
    # SM1107 (0.15.6 U8): notify-outbox-retry's twin. It ends the backoff of what
    # a rule has waiting; the job still sends it under the cap, so it needs
    # manage_notifications alone, and a grant reaches only its own domains' rules.
    retry_notify_outbox => {
        description => 'Retry the notification outbox now: make the events a notify rule has waiting (retrying after a transport failure, in backoff for minutes) due at once, by `rule`, or one event by `id` (from read_notify_outbox). Use it after fixing the mail transport, to test the fix without posting fresh events. It only ends the wait: the outbox job still sends them on its next tick, so a recipient\'s per-recipient cap and a held message still apply, an event already sent is not sent again, and one given up (failed) stays given up. Needs manage_notifications.',
        cap         => 'manage_notifications',
        inputSchema => { type => 'object',
            properties => {
                rule => { type => 'string', description => 'every waiting event of this notify rule' },
                id => { type => 'string', description => 'one event id' },
            },
            additionalProperties => JSON::PP::false },
        run => sub {
            require Lazysite::Outbox;
            my %reach = _grant_reach( $_[2] );
            return Lazysite::Outbox::outbox_retry( docroot => $DOCROOT, rule => $_[0]->{rule}, id => $_[0]->{id},
                may_see => sub {
                    !Lazysite::Manager::Common::handler_reach_refusal( %reach,
                        old => ( $_[0] ? $_[0]{domain} // '' : '' ) );
                } );
        },
    },
    list_schedule => {
        description => 'List the schedule: each entry names a handler, how often the timer calls it (every, in seconds) and the fixed fields it is called with (payload). Entries run as the daemon\'s job account, which must hold the capability of each handler\'s destination.',
        cap      => 'manage_forms',
        cap_also => [ 'manage_data', 'manage_connectors' ],
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub { Lazysite::Handlers::action_schedule_list( caps => $_[2] ) }, # ruling 192: the grant decides
    },
    save_schedule => {
        description => 'Create or replace a schedule entry: the timer calls `handler` every `every` seconds (at least 300) with `payload`, a flat object of fixed fields - nothing a visitor sends reaches a scheduled call. Needs the capability of the handler\'s destination. A connector handler must name a connector that permits scheduled invocation.',
        cap         => 'manage_forms',
        cap_also    => [ 'manage_data', 'manage_connectors' ],
        inputSchema => { type => 'object',
            properties => {
                id => { type => 'string', description => 'the entry id' },
                handler => { type => 'string', description => 'the handler to call, from list_handlers' },
                every => { type => 'integer', description => 'seconds between calls, at least 300' },
                payload => { type => 'object', description => 'the fields to call it with; text values only' },
                enabled => { type => 'boolean' },
            },
            required => [ 'id', 'handler', 'every' ], additionalProperties => JSON::PP::false },
        run => sub { Lazysite::Handlers::action_schedule_save( $_[0], caps => $_[2] ) },
    },
    delete_schedule => {
        description => 'Remove a schedule entry. Needs the capability of the destination of the handler it calls.',
        cap         => 'manage_forms',
        cap_also    => [ 'manage_data', 'manage_connectors' ],
        destructive => 1,
        inputSchema => { type => 'object',
            properties => { id => { type => 'string', description => 'the entry id' } },
            required   => ['id'], additionalProperties => JSON::PP::false },
        run => sub { Lazysite::Handlers::action_schedule_delete( $_[0]->{id}, caps => $_[2] ) },
    },
    read_notices => {
        description =>
            'Read the site\'s NOTICE BELL - the operator notification store (SM113): what the site '
            . 'has told its sysops, newest first, most recent 100. Each notice has ts, type and a '
            . 'message, and may carry `to` naming the account it was addressed to (SM485); a notice '
            . 'with no `to` is a site-wide broadcast. Needs the notifications capability - the same '
            . 'capability the control API\'s `notices` action needs, so the two doors agree about '
            . 'who may read the bell (SM239 parity; the capability is the gate, not the channel). '
            . 'THIS IS A STRAIGHT READ AND NOT A MAILBOX: there is no per-agent read cursor and no '
            . 'marking seen. `last_seen` is therefore 0 for a partner and `unread` equals the total, '
            . 'because marking-seen is an operator action with no MCP twin - see t/lint/23 for why. '
            . 'If `store_unreadable` is true the store exists and could not be opened, so an empty '
            . 'list is NOT a quiet site; the engine log names the file, the error and the unix user.',
        cap => 'notifications',
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub {
            my ( $args, $user, $caps ) = @_;
            return Lazysite::Manager::Notices::action_notices($user);
        },
    },
    # SM1445 R2: what the Config page shows a sysop about the bad-URL blocker, read only.
    list_bad_url_blocks => {
        description => 'Read the BAD-URL BLOCKER (SM128): the addresses it has blocked, each with when it was blocked, the probe hits that tripped it and the path of the last, or who blocked it by hand; the site\'s own extra patterns (`extra`); and the built-in probe paths this site has switched off (`builtin_off`). With `ip`, answer for ONE address instead: `blocked` true or false and `why`. READ ONLY - nothing here unblocks an address (the manager does). Addresses are visitors\', so a grant confined to some domains is refused: needs manage_config and an unconfined grant, the same as the control API\'s `bad-url-blocks`. If the call fails with kind `store-uninspectable`, the blocked-address store exists and cannot be read; an empty list is NOT returned for it, and the site check names the file.',
        cap         => 'manage_config',
        inputSchema => { type => 'object',
            properties => { ip => { type => 'string', description => 'one address (v4 or v6): is it blocked, and why. Omit to list every blocked address' } },
            additionalProperties => JSON::PP::false },
        run => sub { Lazysite::Manager::BadUrl::action_blocks( $DOCROOT, $_[0]->{ip}, scopes => ( ( $_[2] || {} )->{dav_scopes} || [] ) ) },
    },
    add_bad_url_pattern => {
        description => 'Add ONE pattern to the site\'s own list of bad-URL probe paths (`bad_url_extra`): a part of a URL path that, requested often enough from one address, blocks that address (SM128). Example: "/secret-scan" counts every request whose path contains it. The built-in list still applies and is not changed here. REFUSED, with the reason, when the pattern is shorter than 3 characters, holds a space, or sits inside an address the site serves (one of its pages, the manager, the sign-in page) - it would block the site\'s own visitors. The write is recorded in the audit trail with your account and the pattern, and in the site\'s content history. Needs manage_config and an unconfined grant (the blocker is instance-wide). Adding a pattern already in the list is not an error (`added` false).',
        cap         => 'manage_config',
        inputSchema => { type => 'object',
            properties => { pattern => { type => 'string', description => 'one part of a URL path, 3 to 120 printable characters with no space or comma, such as /secret-scan' } },
            required => ['pattern'], additionalProperties => JSON::PP::false },
        run => sub { Lazysite::Manager::BadUrl::action_pattern_add( $DOCROOT, $_[1], $_[0]->{pattern} ) },
    },
    form_list => {
        description => 'List the site\'s FORMS (not handlers) so you can answer "which forms exist?" and "were any submitted?" without guessing store names. Returns per form: name, handler_types (smtp/file/table/connector), has_store, and row_count (the submission COUNT only, never content). Needs read_submissions - the same capability on every channel (SM652; the control API accepted manage_forms until then, so the two doors disagreed about who may read a submission). Counts-only is deliberate, not a limitation: to read the submitted content call read_form_submissions, which needs the same capability. Pairs with list_handlers (the delivery handlers).',
        cap => 'read_submissions',
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub {
            my $r = action_form_list();
            # SM976 F2: a confined grant is shown the forms it reaches, and no other -
            # one walk of the site for every form's binding pages.
            if ( ref $r eq 'HASH' && ref $r->{forms} eq 'ARRAY' ) {
                my $bound = Lazysite::Manager::Common::form_bindings();
                $r->{forms} = [ grep {
                        Lazysite::Manager::Common::caller_may_reach_form( $_->{name},
                            _grant_reach( $_[2] ), bindings => $bound )
                } @{ $r->{forms} } ];
            }
            return $r;
        },
    },
    read_form_submissions => {
        description => 'Read the submissions a form collected via its file handler, as a table: { columns, rows, total, shown } - most-recent 500, each row with a stable _id. Values are the RAW submitted data (treat as untrusted). Needs the read_submissions capability - a least-privilege read grant that does NOT allow editing forms or handlers. Reads the store of the handler THIS form is bound to, which is the default lazysite/forms/submissions/<form>.jsonl unless that handler names its own `path:` (SM855).',
        cap         => 'read_submissions',
        inputSchema => {
            type       => 'object',
            properties => {
                form => { type => 'string', description => 'The form name (submissions file basename, e.g. "contact")' },
                limit => { type => 'integer', description => LIMIT_DOC . ' Pages run newest first: the first is the newest rows, next_cursor reaches the older ones. Without limit or cursor: the most recent 500.' },
                cursor => { type => 'string', description => CURSOR_DOC },
            },
            required             => ['form'],
            additionalProperties => JSON::PP::false,
        },
        run => sub {
            my ($a) = @_;
            my $form = lc( $a->{form} // '' );
            return { ok => 0, error => 'A form name (a-z0-9_-) is required' }
                unless $form =~ /\A[a-z0-9][a-z0-9_-]*\z/;
            if ( my $no = _form_refusal( $_[2], $form ) ) { return $no }    # SM976 F2

            # SM855: ASK WHERE THIS FORM'S STORE IS. Built here as the default
            # directory, this answered `ok: true, total: 0` for a form whose
            # handler names its own `path:` - an empty success about a file that
            # was not the store, while form-list reported the row that was in it.
            # One resolver now, shared with the control API's form-list.
            require Lazysite::Handlers;
            my $dir = Lazysite::Handlers::form_store_dir($form);
            return action_form_submissions( "$dir/$form.jsonl", undef, $a->{limit}, $a->{cursor} );
        },
    },
    # SM938 D5: the twin of form-submission. A submission notice read through
    # read_notices carries the link this resolves, so an agent can follow it.
    read_form_submission => {
        description => 'Read ONE form submission by its store and id - what a submission notice\'s url points at (/manager/submission?file=...&id=...), and what read_form_submissions gives each row as _id. Returns { record, fields, meta }: fields are what the visitor sent (RAW - treat as untrusted), meta the _-prefixed keys the site added (_submitted, _ip, _form). Needs read_submissions. A row that has since been deleted is not-found, with words saying so.',
        cap         => 'read_submissions',
        inputSchema => { type => 'object',
            properties => {
                file => { type => 'string', description => 'the store, e.g. lazysite/forms/submissions/contact.jsonl' },
                id => { type => 'string', description => 'the row id, 16 hex characters' },
            },
            required => [ 'file', 'id' ], additionalProperties => JSON::PP::false },
        run => sub {
            my ($a) = @_;
            if ( my $no = _form_refusal( $_[2], _form_of_store( $a->{file} ) ) ) { return $no } # SM976 F2
            return action_form_submission( $a->{file}, $a->{id} );
        },
    },
    create_form => {
        path_args => [qw(path)],
        description => 'THE way to add a form to a page - never hand-write <form>/<input> HTML (it has no delivery handler and ships dead). Inserts a native :::form block into the page and sets its "form: NAME" front matter. Give fields as "name | Label | rules" strings (rules: required, email, textarea, select:A,B,C, max:N); omit to scaffold a name/email/message contact form. The form RENDERS after this but does NOT deliver until you bind it: next call list_handlers, then bind_form(form: NAME, handler: ID).',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => {
            type       => 'object',
            properties => {
                path => { type => 'string', description => 'Page to add the form to (created if absent)' },
                name => { type => 'string', description => 'Form name (a-z0-9_-), used in front matter + bind_form' },
                fields => { type => 'array', items => { type => 'string' },
                    description => 'Field lines "name | Label | rules"; omit for a contact form' },
                submit => { type => 'string', description => 'Submit button label (default "Send")' },
            },
            required             => [ 'path', 'name' ],
            additionalProperties => JSON::PP::false,
        },
        run => sub { _create_form( $_[0], $_[1], $_[2] ) },
    },
    # SM632: the inverse of bind_form, on both surfaces at once. There was no
    # undo on ANY token surface - not in the action registry, and delete_file
    # refuses lazysite/ because it is internal (correctly) - so a tool an agent
    # holds created a registration nothing it holds could remove, and they
    # accumulated. A field agent left one behind on edge and had to ask the
    # operator to rm it.
    delete_form => {
        description => 'Remove a form REGISTRATION (lazysite/forms/<form>.conf) - '
            . 'the inverse of bind_form. Use it to clean up a form you created, or '
            . 'one whose page has gone. REFUSED while the form has stored '
            . 'submissions: those are personal data, and removing the registration '
            . 'would leave them on disk and out of every listing. Deleting '
            . 'submissions is a manager-UI operation on purpose. Confirm by passing '
            . 'confirm equal to the form name. Also removes the form\'s rules file and an '
            . 'empty submissions file; the answer lists the files removed and the files kept '
            . '(with why). Does NOT edit the page: remove the '
            . ':::form block and the "form:" front matter separately if the page '
            . 'still exists.',
        cap         => 'manage_forms',
        destructive => 1,
        inputSchema => { type => 'object',
            properties => {
                form => { type => 'string', description => 'the registered form name' },
                confirm => { type => 'string', description => 'the form name again, to confirm' },
            },
            required => [ 'form', 'confirm' ],
        },
        run => sub {
            if ( my $no = _form_refusal( $_[2], $_[0]->{form} ) ) { return $no } # SM976 F2
            require Lazysite::Manager::Extensions;
            return Lazysite::Manager::Extensions::action_form_delete(
                $_[0]->{form}, $_[0]->{confirm} );
        },
    },
    bind_form => {
        description => 'Wire a form to delivery by naming the handlers it calls. FULL FLOW to build a working form natively (do not just copy an existing page): (1) in the page Markdown add front matter "form: NAME" and a :::form block - each field is a "field_name | Label | rules" line; rules include required, email, textarea, select:A,B,C, max:N; end with "submit | Button label". Example: ":::form\\nname | Your name | required max:200\\nemail | Email | required email\\nmessage | Message | required textarea\\nsubmit | Send\\n:::". See /docs/forms for the full reference. (2) call list_handlers to see the handlers. (3) call bind_form(form: NAME, handler: ID), or handlers: [ID, ...] for several. A :::form renders but does NOT deliver until bound. A form names handlers and nothing else - there is no inline target: to deliver somewhere new, create the handler (save_handler, with the capability its destination needs) and bind that. Replaces the form\'s handler list and keeps its other settings. Writes lazysite/forms/<form>.conf.',
        cap         => 'manage_forms',
        inputSchema => { type => 'object',
            properties => {
                form => { type => 'string', description => 'the form name (the _form / front-matter form key)' },
                handler => { type => 'string', description => 'one handler id from list_handlers' },
                handlers => { type => 'array', items => { type => 'string' },
                    description => 'several handler ids, instead of handler' },
            },
            required => ['form'], additionalProperties => JSON::PP::false },
        run => sub {
            my ($a) = @_;
            if ( my $no = _form_refusal( $_[2], $a->{form} ) ) { return $no }   # SM976 F2
            return { ok => 0, kind => 'invalid', field => 'handler', error => 'give handler or handlers, not both' }
                if defined $a->{handler} && defined $a->{handlers};
            my $ids = defined $a->{handlers} ? $a->{handlers} : defined $a->{handler} ? [ $a->{handler} ] : undef;
            return { ok => 0, kind => 'invalid', field => 'handler',
                error => 'handler is required - call list_handlers to see the configured ones' }
                unless $ids;
            # SM1051: a form uses its own domains' handlers, or the instance's.
            if ( my $no = Lazysite::Manager::Common::handler_bind_refusal( $ids, _grant_reach( $_[2] ) ) ) {
                return $no;
            }
            return Lazysite::Handlers::action_form_targets_save( $a->{form}, $ids );
        },
    },
    # SM905 U5: the twin exists because the caller this row was written for IS an
    # agent. The 0.15.0 edge walk built an upload form over the API, found every
    # submission refused with "this form does not accept file uploads", and had to
    # hand-write the conf over WebDAV. Recording the control-API action as
    # API-only would have reproduced that wall one surface over.
    set_form_uploads => {
        description => 'Turn file uploads ON for a form, or off. A :::form with a `file` field RENDERS a picker and every submission is REFUSED - "this form does not accept file uploads" - until the form declares its limits, so that a form never starts accepting files by accident. Call this after bind_form. accept is a list of file EXTENSIONS matched against the filename ("png, jpg, pdf") - NOT a media type: `image/*` is refused, because the `accept:` rule in the page grammar is the media-type one and these two sit one page apart. Uploads are only STORED by a `file` handler; without one they are validated and dropped. uploads: false removes every limit, which turns uploads off. Writes lazysite/forms/<form>.conf and keeps its bindings.',
        cap         => 'manage_forms',
        inputSchema => { type => 'object',
            properties => {
                form => { type => 'string', description => 'the form name (its front-matter form key)' },
                uploads => { type => 'boolean', description => 'true turns uploads on, false removes every limit' },
                max_kb => { type => 'integer', description => 'largest size of EACH file, KiB (default 5120)' },
                max_files => { type => 'integer', description => 'files per submission (default 5)' },
                accept => { type => 'string',
                    description => 'allowed file EXTENSIONS, comma-separated ("png, jpg, pdf"). Omit for any type' },
            },
            required => [ 'form', 'uploads' ], additionalProperties => JSON::PP::false },
        run => sub {
            my ($a) = @_;
            if ( my $no = _form_refusal( $_[2], $a->{form} ) ) { return $no }   # SM976 F2
            return Lazysite::Handlers::action_form_uploads_save( $a->{form}, $a->{uploads},
                { max_kb => $a->{max_kb}, max_files => $a->{max_files}, accept => $a->{accept} } );
        },
    },
    # SM938 D4: the twin of form-notify-save, for the same reason set_form_uploads
    # exists - an agent building a form is the caller this is for.
    set_form_notify => {
        description => 'Set what a form announces when a submission arrives: notify off (no notice), on (one line in the manager bell, and XMPP/email where the site routes them), or full (the notice carries the submission itself). Writes the `notify:` line in lazysite/forms/<form>.conf and keeps its bindings. The reply\'s `announces` says where a submission notice now goes - `reaches` - and, for each endpoint it will not reach, the first thing that stops it: the site\'s notify.conf (emit/route) or the XMPP extension and its account, which this call does not change.',
        cap         => 'manage_forms',
        inputSchema => { type => 'object',
            properties => {
                form => { type => 'string', description => 'the form name (its front-matter form key)' },
                notify => { type => 'string', enum => [qw(off on full)],
                    description => 'off, on or full' },
            },
            required => [ 'form', 'notify' ], additionalProperties => JSON::PP::false },
        run => sub {
            my ($a) = @_;
            if ( my $no = _form_refusal( $_[2], $a->{form} ) ) { return $no }   # SM976 F2
            return Lazysite::Handlers::action_form_notify_save( $a->{form}, $a->{notify} );
        },
    },
    # SM1527: the spam keywords. get_spam_keywords reads; the two setters write
    # lazysite/forms/spam-keywords.json (the site list, every form's default) and a
    # form's own conf lines. A match quarantines the submission as a form's own
    # spam_keywords always did - stored, flagged, kept off the bell.
    get_spam_keywords => {
        description => 'Read the site\'s spam keyword list (lazysite/forms/spam-keywords.json: one list every form uses by default, empty unless the owner adds words) and, with form, that form\'s own spam_keywords and whether it opts out of the site list. A submission containing any word (any case, anywhere in a field) is quarantined: stored, flagged, kept off the notification bell.',
        cap         => 'manage_forms',
        inputSchema => { type => 'object',
            properties => { form => { type => 'string', description => 'optional: a form name, to add its own words and opt-out' } },
            additionalProperties => JSON::PP::false },
        run => sub {
            my ($a) = @_;
            if ( defined $a->{form} && length $a->{form} ) {
                if ( my $no = _form_refusal( $_[2], $a->{form} ) ) { return $no }
            }
            return Lazysite::Handlers::action_spam_keywords_read( $a->{form} );
        },
    },
    set_site_spam_keywords => {
        description => 'Replace the site\'s spam keyword list - the words every form checks by default (a form can opt out with set_form_spam_keywords). words is the whole list, one word per entry; [] empties it. A submission containing a word (any case, anywhere in a field) is quarantined, not refused: stored, flagged, kept off the bell. Writes lazysite/forms/spam-keywords.json.',
        cap         => 'manage_forms',
        inputSchema => { type => 'object',
            properties => { words => { type => 'array', items => { type => 'string' }, description => 'the whole list; [] empties it' } },
            required => ['words'], additionalProperties => JSON::PP::false },
        run => sub { return Lazysite::Handlers::action_spam_keywords_site_save( $_[0]{words} ) },
    },
    set_form_spam_keywords => {
        description => 'Set one form\'s own spam keywords and whether it uses the site list. site_spam_keywords off opts the form out of the site list (its own words still apply); on is the default. spam_keywords is the form\'s own list, added to the site list; [] removes it; a word cannot hold a comma. Either may be given alone. spam_own_domain on quarantines a sender at the site\'s own domain (a new form has it on), off lets it through. Writes the form\'s conf and keeps its bindings.',
        cap         => 'manage_forms',
        inputSchema => { type => 'object',
            properties => {
                form => { type => 'string', description => 'the form name (its front-matter form key)' },
                site_spam_keywords => { type => 'string', enum => [qw(on off)], description => 'on (default) or off' },
                spam_keywords => { type => 'array', items => { type => 'string' }, description => 'this form\'s own words; [] removes them' },
                spam_own_domain => { type => 'string', enum => [qw(on off)], description => 'on quarantines a sender at the site\'s own domain; off lets it through. A form made from 0.17.12 has it on' },
            },
            required => ['form'], additionalProperties => JSON::PP::false },
        run => sub {
            my ($a) = @_;
            if ( my $no = _form_refusal( $_[2], $a->{form} ) ) { return $no }
            return Lazysite::Handlers::action_form_spam_save( $a->{form}, $a->{site_spam_keywords}, $a->{spam_keywords}, $a->{spam_own_domain} );
        },
    },
    audit_site => {
        description => 'Audit the whole site: broken internal links, orphan pages (nothing links to them), pages missing a title, stale generated HTML (no source), duplicate content blocks (the same paragraph on multiple pages), broken forms (hand-authored form HTML with no handler, or a :::form never bound to a handler), raw HTML pages (a raw:/api: page declaring an HTML content type, which is served as plain text), and STARTER pages - the shipped demo content, still published and possibly still advertised in the sitemap, which is worth checking before a site goes public. Returns lists per category, plus starter_in_sitemap as a count. On a site whose auth_default is required or optional it also returns unprotected_static_files: files with no page source, which the web server hands to anyone who knows the path REGARDLESS of the site-wide auth setting - so a site that looks closed can still be publishing private assets. It also returns acl_keys_matching_nothing: per-path ACL entries whose key matches no file or folder, which is what a URL-shaped key looks like on a content-rooted domain - ACL keys are relative to the docroot, not to a domain\'s URLs, and an inert rule looks exactly like a protecting one until somebody tries the URL. The page checks walk at most 1,000 pages: "truncated" says whether they stopped there, and when they did "page_cap" is that limit and "pages" and every per-page list cover only the pages walked. A grant confined to a scope is audited within it ("scope_roots"): a link whose target is outside the scope is listed in "outside_scope_links", never as broken.',
        cap => 'manage_content',
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub { _audit_site( _walk_roots( $_[2] ) ) },
    },
    analyse_visitors => {
        description => 'Visitor-log analysis for trend reporting (read-only). Returns a SANITISED JSON: per-day and per-month totals, a people/AI-assistant/bot/noise/scanner traffic breakdown (scanner = a visitor that probed a non-existent path, so its whole session - including a spoofed referrer - is excluded from people), top pages, referrers, status codes, a not_found split (plausible missing pages vs a junk scanner-chorus count), auth_refused (paths a visitor was TURNED AWAY from rather than paths that were missing - a file here that should be public means an access rule is refusing it, which is how a mis-scoped ACL surfaces), a device breakdown, and - ONLY where the sysop has switched it on - the top internal SEARCH TERMS visitors typed, which are people\'s own words rather than facts about a page and are held to terms used by at least three separate visits, and a bounded recent event SAMPLE - never the raw log, any filesystem path, or a visitor IP (IPs are anonymised; events carry only a network-level visitor token). The aggregates are complete over data_from..window.to and durably stored one file per day (SM213); "events"/"sample" is a recent sample, not the dataset - use data_from and the sample.{from,to,count} fields to tell them apart. Selectors: index (the days+months index, plus trail_days - which days have trails), day=YYYY-MM-DD (one day\'s rollup), month=YYYY-MM (one month\'s rollup), trails=YYYY-MM-DD (one day\'s recorded visit trails - the ORDERED page sequence per visit, which the aggregates above cannot answer); otherwise a windowed view. Read /docs/ai-briefing-stats to interpret the fields, then answer the sysop\'s question (trends, month-on-month, rising/falling pages, AI-crawler share). Heuristic and not authenticated.',
        cap         => 'analytics',
        inputSchema => { type => 'object',
            properties => {
                window => { type => 'integer', description => 'Days for the windowed view (1-365, default 30).' },
                index => { type => 'boolean', description => 'Return the days + months index instead of a window.' },
                day => { type => 'string', description => 'A specific day (YYYY-MM-DD) - returns that day\'s durable rollup.' },
                month => { type => 'string', description => 'A specific month (YYYY-MM) - returns that month\'s durable rollup.' },
                host => { type => 'string', description => 'One domain\'s traffic only - a configured domain, or (default) for the primary. Counted from the raw visitor log by the domain that served each request; not with index, day, month or trails. A grant confined to some domains sees only theirs, with or without this.' },
                by_host => { type => 'boolean', description => 'Add by_host: page requests and visitor-days per serving domain over the window (only the domains this grant reaches).' },
                by_account => { type => 'boolean', description => 'Add by_account: the signed-in accounts that visited over the window and how many page requests each made (account names are personal data; only the domains this grant reaches). An anonymous visit has no account.' },
                trails => { type => 'string', description => 'A specific day (YYYY-MM-DD) - returns that day\'s recorded VISIT TRAILS: the ordered page sequence per visit, with entry, exit, distinct-page depth, the gap after each step and the visitor class at the time. Use index to see which days have trails; they expire (30 days by default) where the rollups do not.' },
            },
            additionalProperties => JSON::PP::false },
        # P15: and the grant, for its reach
        run => sub { _stats_export( $_[0], $_[2] ) },
    },
    validate_page => {
        path_args => [qw(path)],
        description => 'Check page content before saving: malformed/unterminated front matter, missing title, invalid form-field rules, and a PUBLIC-DATA warning (Wi-Fi passwords, postcodes/addresses, phone numbers) so private operational details are not published by accident. Pass content to check a draft, or path to check a saved file.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                path => { type => 'string', description => 'page to validate' },
                content => { type => 'string', description => 'draft content to validate instead of a saved file' },
            },
            additionalProperties => JSON::PP::false },
        run => sub { _validate_page( $_[0]->{path}, $_[0]->{content}, $_[1] ) },
    },
    read_nav => {
        description => 'Read a site navigation as a structured list (top-level items with optional children), plus which nav_file it came from and whether that is INHERITED from the primary site. WITHOUT `host` this reads the primary site. WITH `host` it reads that one configured domain. Call list_domains first if the instance may serve more than one site. Read this before set_nav to modify it.',
        # SM943 ruling 2 (2026-10-09): the STRUCTURED nav read needs no
        # capability beyond MCP access - the nav is public - as its twin
        # nav-read needs none beyond the control API's. Its reach is the grant's
        # own domains (SM976, Manager::Nav). set_nav stays manage_nav, as does
        # a WebDAV GET of the raw nav.conf.
        cap         => undef,
        inputSchema => { type => 'object',
            properties => {
                host => { type => 'string', description => 'configured domain to read; omit for the primary site' },
                name => { type => 'string', description => 'a named nav to read (lazysite/navs/<name>.conf), placed with [% navs.<name>.html %]; omit for the site menu. The reply lists every named nav in `navs`. Items carry `who`: the users and @groups that see the item, blank for everyone. Hiding a link is not access control: the page\'s own ACL decides who may open it.' },
            },
            additionalProperties => JSON::PP::false },
        run => sub { action_nav_read( $_[0]->{host}, name => $_[0]->{name}, _grant_reach( $_[2] ) ) }, # SM976, SM688
    },
    set_nav => {
        description => 'Replace a site navigation. items is an ordered list of { label, url } (a child list under "children" becomes an indented sub-menu; an item with no url is a section header). WITHOUT `host` this writes the PRIMARY site nav. WITH `host` it writes that one configured domain and leaves the others alone - call list_domains first if the instance may serve more than one site. Writes the domain nav_file and clears the render cache, reporting how many pages were refreshed: the nav is baked into every page, so a nav change is invisible until they re-render.',
        cap         => 'manage_nav',
        inputSchema => { type => 'object',
            properties => {
                items => { type => 'array', items => { type => 'object' } },
                host => { type => 'string', description => 'configured domain to write; omit for the primary site' },
                name => { type => 'string', description => 'write the named nav lazysite/navs/<name>.conf instead of the site menu (lowercase letters, digits, hyphens; it is the CSS class nav-<name>; primary site only, so no `host`). An empty items list removes it. Each item may carry `who`: users and @groups, comma separated, who see the item; the page ACL, not this, protects the page.' },
            },
            required => ['items'], additionalProperties => JSON::PP::false },
        run => sub { action_nav_save( $_[0]->{items}, $_[0]->{host}, name => $_[0]->{name}, _grant_reach( $_[2] ) ) }, # SM976, SM688
    },
    create_page => {
        path_args => [qw(slug)],
        description => 'Create a new page from front-matter fields (title, subtitle, register list) + Markdown body. Errors if the page already exists (use write_file to overwrite). Higher-level than assembling front matter by hand. FOR A FORM: never hand-write <form>/<input> HTML (it ships with no delivery handler - a dead form). Use the create_form tool, or put a native :::form block in the body (fields as "name | Label | rules" lines) plus "form: NAME" front matter, then wire delivery with bind_form.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                slug => { type => 'string', description => 'page path, e.g. things-to-do' },
                title    => { type => 'string' },
                subtitle => { type => 'string' },
                body     => { type => 'string', description => 'Markdown body' },
                register => { type => 'array', items => { type => 'string' }, description => 'registries by output name, e.g. ["sitemap.xml","llms.txt"] (a bare stem like "sitemap" is resolved to its template output name)' },
            },
            required => ['slug'], additionalProperties => JSON::PP::false },
        run => sub { _create_page( $_[0], $_[1] ) },
    },
    delete_page => {
        path_args => [qw(path slug)],
        description => 'Delete a page by slug or by path (either works) - its brief store entry goes with it - and report where its slug is still referenced (nav, other pages) so you can clean up. Generated indexes (sitemap/llms/feeds) refresh automatically. A delete ends the page content history thread; to RELOCATE a page use rename_page (not delete-then-recreate) so its history follows.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                slug => { type => 'string', description => 'The page slug (about, or docs/install)' },
                path => { type => 'string', description => 'Or the page path as read_page spells it (/about.md) - either identifier works' },
            },
            additionalProperties => JSON::PP::false },
        run => sub { _delete_page( $_[0], $_[1], $_[2] ) },
    },
    rename_page => {
        path_args => [qw(old new)],
        description => 'Rename / move a page: carries its brief store entry + ACL and PRESERVES its content history across the rename. Always use this to relocate a page - never write a new page at the new path and delete the old one, which loses the history. With update_links:true, rewrites internal links to the old path across pages (best-effort - verify with preview_page; nav.conf is not rewritten). The link rewrite walks at most 1,000 pages: with update_links the result says "truncated", and when it is true "page_cap" is that limit and pages past it were not rewritten. The result always reports alias_suggested - the old URL, which should be added to the new page so the retired URL keeps working; pass add_alias:true to have it written for you. A published URL that starts 404ing is the most common avoidable cost of a rename.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                old          => { type => 'string' }, new => { type => 'string' },
                update_links => { type => 'boolean' },
                add_alias    => { type => 'boolean',
                    description => 'Add the old URL to the new page\'s aliases: so the retired URL keeps working. Creates the front-matter block if the page has none. The result reports alias_added (it was written), or alias_present (it was already there), so you can tell the two apart.' },
            },
            required => [ 'old', 'new' ], additionalProperties => JSON::PP::false },
        run => sub { _rename_page( $_[0], $_[1], $_[2] ) },
    },
    list_pages => {
        description => 'List the site pages with their title, public URL, and which registries (sitemap/llms/feed) each is in. A page-level view rather than a raw file list. A grant confined to a scope is answered the pages within its scope. Walks at most 1,000 pages: "truncated" says whether it stopped there, and when it did "page_cap" is that limit and "count" covers only the pages walked, never the site\'s total.',
        cap => 'manage_content',
        inputSchema => { type => 'object', properties => {}, additionalProperties => JSON::PP::false },
        run => sub { _list_pages( _walk_roots( $_[2] ), $_[1] ) },
    },
    read_page => {
        path_args => [qw(path)],
        description => 'Read a page as structured data: parsed front matter, the Markdown body, whether it has an authoring brief, and its public URL. Higher-level than read_file for editing a page.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => { path => { type => 'string', description => 'page path, e.g. /enquire.md' } },
            required => ['path'], additionalProperties => JSON::PP::false },
        run => sub { _read_page( $_[0]->{path}, $_[1] ) },
    },
    preview_page => {
        path_args => [qw(path)],
        description => 'Render a page server-side (fresh, bypassing the cache) and return its HTML, so you can verify layout / nav / form output in-channel - no web fetch needed. Renders the public view; a protected page shows the auth gate. Pass `content` to render a DRAFT before saving it: the draft is rendered at `path`, which decides the domain, layout, theme, navigation and access rules that apply, and NOTHING is written - no file, no cache, no content history; the saved page is untouched. A draft is refused for anything a save of it at that path would be refused for (not UTF-8, a form you do not reach, a template that does not parse, raw HTML, the path\'s own write rules), and is limited to 512 KiB. Pass `theme` to render the page (or the draft) with an INSTALLED theme that is not the active one, so a theme can be checked on real pages before it is activated: it replaces the site\'s, the section\'s and the page\'s own theme for this render only, nothing is written, and it is refused for a theme that is not installed for the layout the page renders with. `theme` also needs manage_themes or manage_layouts - the capability that already lets a manager preview a theme in the browser (preview-grant). Pass a page\'s COPY path (lazysite/copies/pages/..., from copy_page) to see the copy rendered exactly as the page would be, at the page\'s path.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                path => { type => 'string', description => 'page path, e.g. /enquire - with content, where the draft is rendered (domain, layout, theme, nav, access rules)' },
                content => { type => 'string', description => 'draft page source (front matter + Markdown) to render at path instead of the saved page; nothing is saved' },
                theme => { type => 'string', description => 'an installed theme (list_themes) to render with instead of the active one; nothing is activated or written. Needs manage_themes or manage_layouts as well' },
            },
            required => ['path'], additionalProperties => JSON::PP::false },
        run => sub {
            my ( $a, $user, $caps ) = @_;
            if ( defined $a->{theme} ) {    # SM1290
                my $no = _preview_theme_refusal( $a->{theme}, $caps );
                return $no if $no;
            }
            # SM1354: a page's copy renders as a draft at its page - the page's
            # layout, theme, navigation and data - and writes nothing.
            if ( defined( my $page = Lazysite::PageCopy::original_of( $a->{path} ) ) ) {
                return { ok => 0, kind => 'invalid',
                    error => 'A copy is previewed as it is saved: send its path without content, or '
                        . 'save the change to the copy first.',
                    audit_detail => 'invalid: content beside a copy path - send one or the other' }
                    if defined $a->{content};
                my $rd = action_read( $a->{path}, $user );
                return $rd unless ref $rd eq 'HASH' && $rd->{ok};
                my $r = _preview_draft( "/$page", $rd->{content}, $user, $caps, $a->{theme} );
                return $r unless ref $r eq 'HASH' && $r->{ok};
                return { %$r, copy => $a->{path},
                    note => "the copy of /$page, rendered fresh as a public visitor at the page's path, with "
                        . 'its layout, theme and navigation; nothing was written and the page is unchanged' };
            }
            return _preview_draft( $a->{path}, $a->{content}, $user, $caps, $a->{theme} )
                if defined $a->{content};    # SM1030
            return _preview_page( $a->{path}, $user, $a->{theme} );
        },
    },
    page_status => {
        path_args => [qw(path)],
        description => 'Publish status for a page: whether the source exists, when it was last modified, whether the public HTML render is pending (cache dropped after an edit - it re-renders on the next visit), and the public URL. Use after an edit to confirm it will reach visitors.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => { path => { type => 'string', description => 'page path, e.g. /enquire.md' } },
            required => ['path'], additionalProperties => JSON::PP::false },
        run => sub { _page_status( $_[0]->{path} ) },
    },
    search_files => {
        path_args => [qw(path)],
        description => 'Search the site text files for a string (case-insensitive). Returns matching files with line numbers and snippets - use to find pages mentioning a term, links to a path, or duplicated text. Excludes the lazysite/ infrastructure and binary/asset files, and every file you may not read. A grant confined to a scope searches only within it, and by default its scope roots. "count" is how many matches this response CARRIES, never how many exist; no total is available, because the search stops early by design and counting them all would mean reading every file. When "truncated" is true, "truncated_reason" says what stopped it: "match_limit" - there are more matches, so page on with "offset" or narrow the query; "file_budget" - the tree was too large to finish, so narrow "path" instead. Paging re-walks the tree each call, so a result set that changes underneath you can skip or repeat an entry.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                query => { type => 'string', description => 'text to search for' },
                path => { type => 'string', description => 'directory to search under (default /, or your scope roots when your grant is confined to a scope)' },
                limit => { type => 'integer',
                    description => 'maximum matches to return (default 200, maximum 500)' },
                offset => { type => 'integer',
                    description => 'matches to skip, for paging past a truncated result (default 0)' },
            },
            required => ['query'], additionalProperties => JSON::PP::false },
        run => sub {
            _mcp_search( $_[0]->{query}, $_[0]->{path}, $_[0]->{limit}, $_[0]->{offset},
                roots => _walk_roots( $_[2] ), user => $_[1] );
        },
    },
    regenerate_registries => {
        description => 'Clear the generated registries - sitemap.xml, llms.txt, robots.txt and the feeds - so they rebuild from current content on the next request. Use after deleting or renaming a page when you want to VERIFY the result: a delete removes the page immediately but the registries are rebuilt asynchronously, so checking the sitemap straight afterwards can still show the old URL. Clears every content root, so a multi-domain instance is handled in one call. Fetch the registry afterwards to force the rebuild.',
        cap         => 'manage_content',
        inputSchema => { type => 'object', properties => {},
            additionalProperties => JSON::PP::false },
        run => sub {
            # SM264: the operator's preferred remedy for SM251's reported
            # confusion - an agent deletes a page, checks the sitemap, still sees
            # the URL and reasonably concludes the delete failed. On one site
            # that led to hand-editing a generated registry. Waiting is not a
            # workflow; this makes "delete then verify" complete.
            #
            # SM442: route through the SHARED action rather than rebuilding
            # the response here. This copy called the invalidator and then
            # composed its own answer, so it reported cleared_roots with no
            # cleared_files - and, worse, no shadowed_by_files at all. SM433
            # added that warning to the control API only, so an MCP caller
            # regenerating against a shadowed registry was told the clear
            # succeeded and given nothing to explain why the site did not
            # change. Two implementations of one operation drift, and the
            # drift is silent because each surface is individually consistent
            # - the reasoning SM301 and SM318 already settled for other pairs.
            return Lazysite::Manager::Files::action_regenerate_registries();
        },
    },
    invalidate_cache => {
        path_args => [qw(path)],
        description => 'Drop the cached HTML for a page so it re-renders on the next request. A normal write already clears the saved page; use this to force a refresh or to rebuild pages that embed another (pass "*" to clear every page).',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => { path => { type => 'string', description => 'Page path (e.g. /enquire), or "*" for all pages' } },
            required => ['path'], additionalProperties => JSON::PP::false },
        run => sub { action_cache_invalidate( $_[0]->{path} ) },
    },
    # SM085 over MCP: the content-history surface the control API already has
    # (git-history / git-show / git-restore), so a connector agent can inspect
    # and undo content changes. Available when the site's Content history
    # extension is enabled; list_versions says so honestly when it is not.
    list_versions => {
        path_args => [qw(path)],
        description => 'List a file\'s recorded versions (content history): newest first, each with a version id, author, date and message. Works when the site\'s Content history extension is enabled - if the result says enabled:false, versions are not being recorded and there is nothing to restore (ask the sysop to enable the extension).',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                path => { type => 'string' },
                limit => { type => 'integer', description => LIMIT_DOC . ' Without limit or cursor: the newest 50 (at most 200).' },
                cursor => { type => 'string', description => CURSOR_DOC },
            },
            required => ['path'], additionalProperties => JSON::PP::false },
        run => sub { action_git_history( $_[0]->{path}, $_[1], $_[0]->{limit}, $_[0]->{cursor} ) },
    },
    # SM199: the file-list / table-of-contents over the whole history - every
    # path under version control with per-file statistics (revision count, first
    # + latest date, last author) and a site-level summary (total files, total
    # revisions). The report/overview complement of list_versions (per file):
    # an agent can see at a glance which content is churning and which is stable.
    # Works when Content history is enabled; enabled:false means nothing recorded.
    list_content_history => {
        description => 'List every file under content history with per-file statistics: '
            . 'number of recorded versions, date of the first and latest version, and the '
            . 'last author - plus a site-level summary (total files, total revisions). This '
            . 'is the overview complement of list_versions (which lists one file\'s versions): '
            . 'use it to see where change is happening across the site. Works when the site\'s '
            . 'Content history extension is enabled - if enabled:false, nothing is being recorded.',
        cap         => 'manage_content',
        inputSchema => { type => 'object', properties => {
                limit => { type => 'integer', description => LIMIT_DOC . ' The summary always describes every file you may see, not the page.' },
                cursor => { type => 'string', description => CURSOR_DOC },
            },
            additionalProperties => JSON::PP::false },
        # SM419: the partner's resolved scope union, as the path_aware tools
        # get via the dispatcher - this tool carries no path for that block to
        # filter, so it takes the scopes directly.
        # SM1324: and the caller, so a protected folder's history is listed to
        # its readers - the summary applies the read rule to whoever it is given.
        run => sub { action_git_history_summary( ( $_[2] ? $_[2]->{dav_scopes} : undef ), $_[1], $_[0]->{limit}, $_[0]->{cursor} ) },
    },
    view_version => {
        path_args => [qw(path)],
        description => 'View one recorded version of a file: its full content at that version plus a unified diff against the current file. Get the version id from list_versions first.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                path => { type => 'string' },
                version => { type => 'string', description => 'version id from list_versions' },
            },
            required => [ 'path', 'version' ], additionalProperties => JSON::PP::false },
        run => sub { _view_version( $_[0]->{path}, $_[1], $_[0]->{version} ) },
    },
    restore_version => {
        path_args => [qw(path)],
        description => 'Restore a file to one of its recorded versions. The historic content is written back through the normal save path (page cache refreshed), and the restore itself becomes the newest recorded version - nothing is ever lost by restoring. Use list_versions / view_version first to pick the version.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                path => { type => 'string' },
                version => { type => 'string', description => 'version id from list_versions' },
            },
            required => [ 'path', 'version' ], additionalProperties => JSON::PP::false },
        run => sub { action_git_restore( $_[0]->{path}, $_[1], $_[0]->{version} ) },
    },
    # SM1354 (ruling 155): copy a page, change the copy, publish it over the page.
    # An agent proposes by copying and changing; publishing needs publish_copies,
    # which no shipped role holds, as well as manage_content.
    copy_page => {
        path_args => [qw(path)],
        description => 'Take a private copy of a page to change before it goes live. The copy is '
            . 'written at lazysite/copies/pages/<page path> (the answer names it): change it there with '
            . 'write_file or replace_text, look at it with preview_page path:<copy path> - it renders '
            . 'exactly as the page would, with its layout, theme, navigation and data - and then '
            . 'publish_copy (needs publish_copies) or discard_copy. Only people who may change the page '
            . 'can read or write its copy; it has no public address and is in no navigation, search, '
            . 'sitemap or cache. One open copy per page: a second is refused, naming the first.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => { path => { type => 'string', description => 'The page to copy, e.g. /about.md' } },
            required => ['path'], additionalProperties => JSON::PP::false },
        run => sub { Lazysite::Manager::PageCopy::action_page_copy( $_[0]->{path}, $_[1] ) },
    },
    publish_copy => {
        path_args => [qw(path)],
        description => 'Publish a page\'s open copy over the page: one recorded version naming you, '
            . 'this connector as where the change came from (and `via`, such as "wizard", when given), '
            . 'and who prepared the copy. Refused - nothing written - when the page changed after the '
            . 'copy was taken; the answer names both versions (taken_from and current). The answer '
            . 'names the version to undo to: restore_version with it puts the page back. Needs '
            . 'publish_copies (off by default; the site grants it) and manage_content.',
        cap         => 'publish_copies', path_aware => 1,
        inputSchema => { type => 'object',
            properties => {
                path => { type => 'string', description => 'The page, or its copy\'s path' },
                via => { type => 'string', description => 'Optional: what made the change, e.g. "wizard" (a lower-case word)' },
            },
            required => ['path'], additionalProperties => JSON::PP::false },
        run => sub {
            return { ok => 0, kind => 'forbidden',
                error => 'Publishing a copy needs manage_content as well as publish_copies: it is a write of the page.',
                audit_detail => 'forbidden: publish needs manage_content - ask for it' }
                unless ( $_[2] || {} )->{manage_content};
            return Lazysite::Manager::PageCopy::action_page_copy_publish( $_[0]->{path}, $_[1],
                door => 'agent', via => $_[0]->{via} );
        },
    },
    discard_copy => {
        path_args => [qw(path)],
        description => 'Throw a page\'s open copy away. The page is untouched and its content history '
            . 'shows nothing of the copy. Use it when a proposal is not wanted, or to take a fresh copy '
            . 'after a publish was refused because the page changed.',
        cap         => 'manage_content', path_aware => 1,
        inputSchema => { type => 'object',
            properties => { path => { type => 'string', description => 'The page, or its copy\'s path' } },
            required => ['path'], additionalProperties => JSON::PP::false },
        run => sub { Lazysite::Manager::PageCopy::action_page_copy_discard( $_[0]->{path}, $_[1] ) },
    },
);

# SM1369 X2 (H-9): THE TOOLS AN EXTENSION DECLARES join the table here, from the
# rows the mirror put into Lazysite::ControlApi::Actions (each row's twin, with
# its declared description and input schema, and its gate as cap / cap_also).
# One `run` for all of them: the loader, which checks the extension is on now
# and calls its own handler. A declared name that is already a tool here is
# left out with a WARN - the index build refuses the shadow; this is the second
# wall - so a hand-edited index cannot replace a core tool.
{
    my %declared = Lazysite::ControlApi::Actions::declared_tools();
    for my $tool ( sort keys %declared ) {
        my $d = $declared{$tool};
        if ( exists $TOOLS{$tool} ) {
            log_event( 'WARN', 'mcp', 'a declared tool names a core tool and was left out', tool => $tool );
            next;
        }
        my $action = $d->{action};
        $TOOLS{$tool} = {
            description => $d->{description},
            inputSchema => $d->{inputSchema},
            cap         => $d->{cap},
            ( exists $d->{cap_also} ? ( cap_also  => $d->{cap_also} ) : () ),
            ( defined $d->{title}   ? ( title     => $d->{title} )    : () ),
            ( $d->{public}          ? ( public    => 1 )              : () ),
            ( $d->{sensitive}       ? ( sensitive => 1 )              : () ),
            ( $d->{public} ? ( public_enabled => sub { Lazysite::Extensions::Declared::action_enabled( $DOCROOT, $action ) } ) : () ),
            run => sub { my ( $a, $user, $caps, $public ) = @_; _run_declared( $action, $a, $user, $caps, $public ) },
        };
    }
    # SM1369 X4 (ruling 192): a capability a declared handler type names opens the
    # handler and schedule tools too, as it opens their actions; the type decides.
    my %wide = Lazysite::ControlApi::Actions::widened_tools();
    for my $tool ( grep { exists $TOOLS{$_} } sort keys %wide ) {
        my %have = map { $_ => 1 } grep { defined } $TOOLS{$tool}{cap}, _cap_also( $TOOLS{$tool} );
        my @add = grep { !$have{$_} } @{ $wide{$tool} };
        $TOOLS{$tool}{cap_also} = [ _cap_also( $TOOLS{$tool} ), @add ] if @add;
    }
}

# Content search (grep) over site text files. Excludes the lazysite/ infra and
# binary/asset files; bounded by file + match caps so a big site can't produce a
# runaway response.
#
# SM359: WHAT IS ACTUALLY BEING PAGED, because it decided the design. This is a
# depth-first walk of the site's own content tree reading a few hundred small
# text files - 181 on lazysite.io, 442 on dito.tech - against a 2,000-file
# budget and a 200-match cap. So the FILE budget essentially never fires on a
# real site; it is there to stop a runaway tree. The MATCH cap fires constantly,
# because searching a site for a common word reaches 200 hits in the first few
# pages.
#
# That inverts the filing's priority. A caller who hits truncation here almost
# always has too broad a QUERY rather than too small a page, and the response
# could not tell them so: both limits set the same bare boolean. Naming which
# one stopped the walk is the smaller change and the more useful one.
#
# NO TOTAL, deliberately. "200 of 1,431" would be the honest thing to report and
# the scan stops AT 200, so producing that number means walking the whole tree
# and reading every file - exactly the cost the cap exists to avoid. Promising a
# figure the design cannot afford would make the response slower to be more
# impressive.
#
# NO CURSOR, also deliberately. Offset paging re-walks from the start each time
# and can skip or repeat if the tree changes underneath, which is the honest
# weakness of it. On a few hundred files the re-walk is milliseconds, and a
# cursor would mean inventing a stable index this traversal does not have - the
# stack is a LIFO, so it is deterministic for an unchanged tree and is an order,
# not an index. Said plainly in the schema rather than papered over.
# SM1372 (ruling 126): the calling grant's scopes, set for the tool call, so a
# walk that starts at the docroot (an unbound grant, or one granted the primary)
# leaves out the other domains' content roots it is not granted.
our $CALL_SCOPES;

our $SEARCH_FILE_BUDGET = 2000;
our $SEARCH_LIMIT_MAX   = 500;
our $SEARCH_LIMIT_DEF   = 200;
my %SEARCH_EXT = map { $_ => 1 } qw(md txt html htm xml json js css svg atom rss);

sub _mcp_search {
    my ( $query, $base, $limit, $offset, %o ) = @_;

    $limit  = $SEARCH_LIMIT_DEF unless defined $limit  && $limit =~ /^\d+$/ && $limit > 0;
    $offset = 0                 unless defined $offset && $offset =~ /^\d+$/;
    $limit  = $SEARCH_LIMIT_MAX if $limit > $SEARCH_LIMIT_MAX;
    return { ok => 0, error => 'query must not be empty' } unless defined $query && length $query;
    my $named = defined $base && length $base;
    $base = '/' unless $named;
    $base =~ s{^/+}{}; $base =~ s{/+$}{}; $base =~ s{\.\.}{}g;

    # SM268 04-F4: the lazysite/ exclusion below only applies while DESCENDING,
    # so naming a base INSIDE the tree skipped it entirely - and the blocklist
    # was never consulted at all. `search_files` with base lazysite/auth printed
    # user-settings.json a line at a time, a file read_file refuses outright:
    # the full capability and scope roster, to any partner holding
    # manage_content, scoped or not, as an unlimited-query oracle. The
    # searchable extension set also covers acls.json (per-file owner and
    # reader/writer lists), oauth.json and revoked.json.
    return { ok => 0,
        error => 'search does not enter the lazysite/ tree - it holds the auth '
            . 'store, ACLs and engine state, none of which is site content' }
        if Lazysite::Manager::Common::path_is_reserved($base);

    # SM1308 (ruling 47): A GRANT CONFINED TO A SCOPE SEARCHES WITHIN IT. The
    # dispatcher's scope pass skips an argument that is not given, so no `path`
    # walked the whole docroot for a grant that is refused '/' when it names it.
    # No base is its scope roots; a base it names was held to the scope by that
    # pass, and every file is asked again below, as the blocklist is.
    my $roots = ref $o{roots} eq 'ARRAY' ? $o{roots} : undef;
    my @start
        = ( $roots && !$named )
        ? ( map { "$DOCROOT/$_" } reverse @$roots )
        : ( $DOCROOT . ( length $base ? "/$base" : '' ) );
    my $qre = qr/\Q$query\E/i;
    my ( @matches, $files, $truncated, $reason, $seen );
    my @stack = @start;
    while (@stack) {
        my $dir = pop @stack;
        opendir my $dh, $dir or next;
        for my $e ( sort readdir $dh ) {
            next if $e =~ /^\./;
            my $full = "$dir/$e";
            if ( -d $full ) {
                push @stack, $full unless $e eq 'lazysite' || $e eq 'lazysite-assets';
                next;
            }
            next unless -f $full;
            my ($ext) = $e =~ /\.([^.]+)$/;
            next unless $ext && $SEARCH_EXT{ lc $ext };
            # SM268 04-F4: and the blocklist per candidate, as defence in depth -
            # the base check above is a string test, this one asks the same
            # question the read path asks about the file actually being opened.
            ( my $key = $full ) =~ s{^\Q$DOCROOT\E/?}{};
            next if Lazysite::Manager::Common::is_blocked_path($key);
            next if $roots && Lazysite::Manager::Common::outside_all_scopes( $roots, $key );
            next if !$roots && defined Lazysite::Manager::Common::foreign_root_of( $CALL_SCOPES, $key ); # SM1372
            if ( ++$files > $SEARCH_FILE_BUDGET ) {
                $truncated = 1;
                $reason    = 'file_budget';
                last;
            }
            next if _search_unreadable( $full, $key );
            open my $fh, '<:utf8', $full or next;
            my $ln = 0;
            my $asked;
            while ( my $line = <$fh> ) {
                $ln++;
                next unless $line =~ $qre;

                # SM1308 (ruling 47): AND A HIT IS ONE THE CALLER MAY READ. A
                # matched line is the file's text, so the file's rule decides it
                # as read_file's does (_acl_denied: the read list, the address
                # rule). Asked at the first match, so a file with none costs
                # nothing, and before it is counted, so paging cannot step over
                # what it was never shown.
                if ( !$asked++ && defined $o{user}
                    && _acl_denied( $key, 'read', $o{user} ) )
                {
                    last;
                }

                # SM359: count every match, return only this page's worth. The
                # walk continues one match PAST the limit so `truncated` means
                # "there is more after this page" rather than "the page is
                # full" - the two differ on the last page, which is the one a
                # caller stops on.
                $seen++;
                next if $seen <= $offset;
                if ( @matches >= $limit ) {
                    $truncated = 1;
                    $reason    = 'match_limit';
                    last;
                }
                ( my $rel = $full ) =~ s{^\Q$DOCROOT\E/?}{/};
                chomp $line;
                $line = substr( $line =~ s/^\s+//r, 0, 200 );
                push @matches, { path => $rel, line => $ln, text => $line };
            }
            close $fh;
            last if $truncated;
        }
        closedir $dh;
        last if $truncated;
    }
    return {
        ok        => 1,
        query     => $query,
        count     => scalar @matches,    # SM359: matches RETURNED, never a total
        limit     => $limit,
        offset    => $offset,
        matches   => \@matches,
        truncated => ( $truncated ? JSON::PP::true : JSON::PP::false ),

        # Present only when something stopped the walk, so its absence is not a
        # third state to interpret. `match_limit` means ask for the next page or
        # narrow the query; `file_budget` means narrow the base - the two want
        # opposite responses and used to be indistinguishable.
        ( $truncated ? ( truncated_reason => $reason ) : () ),
    };
}

# SM976 Q15i (ruled 2026-10-09, "Same rule" for search_files and the other page
# walks): A FILE THE SEARCH CANNOT DECODE IS LEFT OUT, LOGGED, AND THE REST IS
# ANSWERED. Bytes that are not valid UTF-8 (put there by git, SSH or a restore)
# read through the lax :utf8 layer into a matched line the JSON encoder dies on,
# so one such file in the base left the whole call with no JSON-RPC body
# (tmp/q15h-walkers-probe.after.out). Judged before the search reads the file,
# so a file is answered whole or not at all; a line ends at "\n", which no
# multi-byte character contains, so judging line by line is judging the file.
# True when the file is left out.
sub _search_unreadable {
    my ( $full, $rel ) = @_;
    open my $fh, '<:raw', $full or return 0;  # unopenable: the search's own open skips it
    my $at = 0;
    while ( my $line = <$fh> ) {
        my $bad = Lazysite::Manager::Common::invalid_utf8_offset($line);
        if ( defined $bad ) {
            close $fh;
            log_event( 'WARN', 'search_files', 'a page that cannot be read is left out',
                page => $rel, error => 'not valid UTF-8 (first invalid byte at offset ' . ( $at + $bad ) . ')' );
            return 1;
        }
        $at += length $line;
    }
    close $fh;
    return 0;
}

# SM976 Q15j (ruled 2026-10-10, "Fix both" (a)): A SINGLE-PAGE READ OF A PAGE
# THAT IS NOT UTF-8 ANSWERS AS A PAGE IT CANNOT READ - an error naming the
# encoding problem, the first invalid byte's offset and how to fix it
# (Manager::Common::page_read_refusal) - where read_page, read_file,
# view_version, read_brief and preview_page answered with no JSON-RPC body and
# validate_page and create_form with a bare "Tool error". Asked of text a
# handler has already read, so every refusal the read makes first (scope, ACL,
# blocked paths, not found) still answers first. undef when the text is UTF-8.
sub _unreadable_text {
    my ( $rel, $text, %o ) = @_;
    my ( $err, $why ) = Lazysite::Manager::Common::page_read_refusal( $rel, $text, %o )
        or return undef;
    ( my $r = $rel ) =~ s{^/+}{};
    return { ok => 0, kind => 'page-encoding-refused', path => "/$r", error => $err,
        audit_detail => $why,
        hint => 'Do not retry until the file is saved as UTF-8 - the error says where and how.' };
}

# Publish status for a page: is the source there, has the rendered HTML cache
# been dropped (so a visitor re-renders it fresh), and where is it public.
# SM347: ONE PATH VOCABULARY.
#
# A page created as `create_page {"slug":"zz/probe"}` is stored at
# `/zz/probe.md` and served at `/zz/probe`. Four tools accepted either form and
# two - read_page and validate_page - accepted only the stored one, so the
# natural sequence failed: create a page, read it back at the path it serves
# from, and get not-found with `retryable:false` for a page answering 200.
#
# page_status was in the accepting column for a weaker reason: it returned
# `ok:1` with `exists:false`, which is the call succeeding rather than the page
# being found. That is the worse half - a tool that says ok about a page it did
# not locate.
#
# Conservative on purpose. An exact path that exists is returned unchanged, so
# nothing addressing a file directly changes behaviour; `.md` is tried only when
# the path as given is not there. A path that resolves to nothing comes back as
# it was asked for, so the error names what the caller said rather than
# something the engine invented.
# Turn a caller's page path into the relative slug the docroot is keyed on.
# The callers deliberately differ in HOW FAR they go - only the page verbs strip
# a `.md` suffix, and only create/rename strip a trailing slash - so the extra
# steps are named options rather than folded into one chain.
sub _norm_slug {
    my ( $path, %opt ) = @_;
    my $slug = defined $path ? $path : '';
    $slug =~ s{^/+}{};
    $slug =~ s{\.\.}{}g  if $opt{dots};
    $slug =~ s{\.md\z}{} if $opt{md};
    $slug =~ s{/+\z}{}   if $opt{trail};
    return $slug;
}

sub _resolve_page_path {
    my ($path) = @_;
    return $path unless defined $path && length $path;
    my $rel = _norm_slug( $path, dots => 1 );
    return $path      if -f "$DOCROOT/$rel";
    return "/$rel.md" if $rel !~ /\.md\z/ && -f "$DOCROOT/$rel.md";
    return $path;
}

sub _page_status {
    my ($path) = @_;
    return { ok => 0, error => 'path required' } unless defined $path && length $path;
    $path = _resolve_page_path($path);    # SM347
    my $rel    = _norm_slug( $path, dots => 1 );
    my $full   = "$DOCROOT/$rel";
    my $exists = -f $full;
    my %out    = ( ok => 1, path => "/$rel",
        exists => ( $exists ? JSON::PP::true : JSON::PP::false ) );
    $out{modified} = ( stat $full )[9] if $exists;
    if ( $rel =~ /\.md$/ ) {
        ( my $html = $full ) =~ s/\.md$/.html/;
        my $cached = -f $html;
        # render_pending: the public HTML is missing or older than the source, so
        # the next visit re-renders it (a normal state right after an edit).
        $out{render_pending} =
            ( !$cached || ( $exists && ( stat $html )[9] < ( stat $full )[9] ) )
            ? JSON::PP::true : JSON::PP::false;
        $out{public_url} = _public_url($rel);

        # SM1174 (L-16): a page that opens the camera says so in its status, with
        # the condition, so "the camera does not start" is answerable from here.
        if ($exists) {
            my $src = '';
            if ( open my $fh, '<:utf8', $full ) { local $/; $src = <$fh>; close $fh }
            my ($fm) = Lazysite::Validate::split_front_matter( $src // '' );
            my $cam = Lazysite::Validate::camera_value($fm);
            # SM1266: every feature the page asks for, the camera among them, in
            # the policy's order. The camera's own two fields stay as SM1174 made them.
            # SM1294: as the response sends them - inside the site's ceiling.
            my @pp = Lazysite::Validate::permissions_allowed( $fm,
                Lazysite::Validate::site_permissions_ceiling($LAZYSITE_DIR) );
            if ( defined $cam && $cam eq 'self' && grep { $_ eq 'camera' } @pp ) {
                $out{camera} = 'self';
                $out{camera_note} = 'camera allowed on this page: it sends camera=(self) over https. '
                    . 'Over plain http the setting is ignored and the page keeps camera=(), '
                    . 'because browsers offer the camera on a secure connection only.';
            }
            if (@pp) {
                $out{permissions}      = \@pp;
                $out{permissions_note} = 'allowed on this page over https: '
                    . join( ', ', map { "$_=(self)" } @pp )
                    . '. Over plain http the page keeps them denied, and every feature it does not name '
                    . 'stays denied (=()) on every connection.';
            }
        }
    }
    return \%out;
}

# --- SM087: authenticated in-channel preview (server-side render) ----------
# MC-12 / MCO-3: lazysite.conf was opened three times in a request that audits a
# site - twice by the audit itself and once for the language note. It is not
# written during a request, so one read serves them all and the answer cannot
# change between them.
#
# Two layers, deliberately. The two scanners read DECODED text; set_members()
# parses the bytes the language-set writer wrote. Folding those into a single
# read would change what a non-ASCII value means to one of them, which is a
# behaviour change wearing a cleanup's clothes.
{
    my %CONF_TEXT;

    sub _read_conf_text {
        my ($layer) = @_;
        $layer = ':utf8' unless defined $layer;
        return $CONF_TEXT{$layer} if exists $CONF_TEXT{$layer};
        my $text = '';
        if ( open my $fh, "<$layer", "$LAZYSITE_DIR/lazysite.conf" ) {
            local $/;
            $text = <$fh>;
            close $fh;
        }
        $CONF_TEXT{$layer} = defined $text ? $text : '';
        return $CONF_TEXT{$layer};
    }
}

# SM1066: the one lookup every preview uses (Lazysite::Paths::find_processor),
# resolved from this script as it always was. undef when nothing is there.
sub _processor_tool {
    return Lazysite::Paths::find_processor( $DOCROOT, __FILE__ );
}

# SM1290 (K-4): MAY THIS CALLER PREVIEW A PAGE IN ANOTHER THEME, and is there
# such a theme? undef when it may; a refusal otherwise.
#
# THE CAPABILITY. preview_page is manage_content, and a theme preview reveals
# what that grant does not reach: which themes are installed (list_themes is
# manage_themes) and what each renders as - its tokens, its stylesheet links.
# So it also needs the capability that already lets a manager see a page in a
# theme that is not active, preview-grant's: manage_themes or manage_layouts.
#
# THE THEME. Installed under some layout here; whether it is installed for the
# layout THIS page renders with is the processor's to say, because only the
# render knows the layout (a page's `layout:`, its domain's), and it says so in
# X-Lazysite-Preview-Theme, read by _preview_theme_result.
sub _preview_theme_refusal {
    my ( $theme, $caps ) = @_;
    $caps ||= {};
    unless ( $caps->{manage_themes} || $caps->{manage_layouts} ) {
        return { ok => 0, kind => 'forbidden',
            error => 'Previewing a page in another theme needs manage_themes or manage_layouts as well as '
                . 'manage_content - the theme is something this grant cannot otherwise see. Preview without '
                . '`theme`, or ask the sysop for one of them.',
            audit_detail => 'forbidden: theme preview needs manage_themes or manage_layouts - ask for one' };
    }
    unless ( defined $theme && $theme =~ /\A[A-Za-z0-9_-]+\z/ ) {
        return { ok => 0, kind => 'invalid', error => 'theme must be an installed theme\'s name ([A-Za-z0-9_-]).',
            audit_detail => 'invalid: the theme name is not [A-Za-z0-9_-] - use a name list_themes gives' };
    }
    return undef if grep { -f $_ } glob("$LAZYSITE_DIR/layouts/*/themes/$theme/theme.json");
    return { ok => 0, kind => 'not-found', theme => $theme,
        error => "No theme '$theme' is installed. list_themes names the installed ones; a theme is installed with "
            . 'install_theme, create_theme or copy_theme before it can be previewed.',
        audit_detail => "not-found: no theme '$theme' is installed - preview an installed one" };
}

# SM1290: the processor's answer to a theme preview, from the response head.
# undef when the theme was applied; a refusal when it was not.
sub _preview_theme_result {
    my ( $theme, $head, $path ) = @_;
    my ($said) = ( $head // '' ) =~ /^X-Lazysite-Preview-Theme:\s*([^\r\n]*)/mi;
    return undef if defined $said && $said eq 'applied';
    ( my $why = $said // 'the render did not say' ) =~ s/\Arefused:?\s*//;
    return { ok => 0, kind => 'theme-not-installed', path => $path, theme => $theme,
        error => "The page was not previewed in '$theme': $why. list_themes shows which layouts each theme is "
            . 'installed for.',
        audit_detail => "theme-not-installed: $why - preview a theme installed for this page's layout" };
}

sub _preview_page {
    my ( $path, $user, $theme ) = @_;
    return { ok => 0, error => 'path required' } unless defined $path && length $path;
    ( my $slug = $path ) =~ s{^/+}{}; $slug =~ s{\.\.}{}g; $slug =~ s{\.md$}{}; $slug =~ s{/+$}{};
    my $proc = _processor_tool()
        or return { ok => 0, kind => 'not-found', error => 'processor not available' };

    # SM1031 (c): UNDER THE HOST OF THE DOMAIN THAT OWNS THE PATH, at the URL it
    # serves it at - as preview_public_page has since SM441 and a draft preview
    # always has. It inherited the MCP request's Host, so a domain's page was
    # shown in the primary's layout and theme, and a primary page asked over a
    # domain's Host was resolved against that domain's content root. SM1065:
    # one helper for every preview, so the Host and the URL cannot drift apart.
    my ( $owner, $url ) = Lazysite::Manager::Domains::served_at($slug);

    # Render fresh (no cache, no cache write), as a public visitor: every
    # credential and identity marker stripped, as the draft render strips them.
    local %ENV = %ENV;
    delete @ENV{
        grep {
            m{ \A (?: HTTP_X_REMOTE_ | HTTP_X_PAYMENT_ | LAZYSITE_AUTH_ | HTTP_COOKIE
                | HTTP_AUTHORIZATION | REDIRECT_HTTP_AUTHORIZATION | LAZYSITE_FRONT_DOOR ) }x
        } keys %ENV
    };
    $ENV{DOCUMENT_ROOT}    = $DOCROOT;
    $ENV{REDIRECT_URL}     = $url;
    $ENV{REQUEST_URI}      = $url;
    $ENV{REQUEST_METHOD}   = 'GET';
    $ENV{QUERY_STRING}     = '';
    $ENV{CONTENT_LENGTH}   = '0';
    $ENV{LAZYSITE_NOCACHE} = '1';
    # SM1031 (b): a preview is no visit - the access log records visitors, and a
    # draft render was already left out of it.
    $ENV{LAZYSITE_PREVIEW} = '1';
    if ( length $owner ) { $ENV{HTTP_HOST} = $owner }
    else                 { delete $ENV{HTTP_HOST} }
    # SM1290: render with this theme instead of the active one - read-only, as a
    # draft is (lazysite-processor/request.pm).
    if ( defined $theme ) { $ENV{LAZYSITE_PREVIEW_THEME} = $theme }
    else                  { delete $ENV{LAZYSITE_PREVIEW_THEME} }

    my $out = '';
    # Decode the rendered HTML so the JSON layer encodes it once (raw bytes here
    # would be re-encoded into mojibake).
    if ( open my $ph, '-|', $^X, $proc ) { binmode $ph, ':utf8'; local $/; $out = <$ph> // ''; close $ph }
    else { return { ok => 0, error => 'could not run the processor' } }

    my ( $head, $body ) = split /\r?\n\r?\n/, $out, 2;
    $body = '' unless defined $body;
    my ($status) = ( ( $head // '' ) =~ /Status:\s*(\d+)/i );
    $status ||= 200;
    if ( defined $theme ) {
        if ( my $no = _preview_theme_result( $theme, $head, "/$slug" ) ) { return $no }
    }

    # SM976 Q15j: a page that is not UTF-8 renders nothing (a 500) or renders
    # its bytes into HTML the JSON encoder dies on, which left the call with no
    # body. Either way the answer is the page's own: one it cannot read, named
    # with the offset, judged through action_read so a page the caller may not
    # read is not described. HTML that is still not UTF-8 (a file the page
    # renders with: none was found that does, so this is the net) is named as
    # the render's.
    my $html_bad = defined scalar Lazysite::Manager::Common::page_read_refusal( "$slug.md", $body );
    if ( $html_bad || $status >= 500 ) {
        my $src = _resolve_page_path("/$slug");
        my $rd  = action_read( $src, $user );
        if ( ref $rd eq 'HASH' && $rd->{ok} ) {
            my $bad = _unreadable_text( $src, $rd->{content} );
            return $bad if $bad;
        }
        return _unreadable_text( "$slug.md", $body, what => 'The rendered HTML of',
            remedy => 'find the file the page renders with that is not UTF-8 (an include, the layout, the '
                . 'navigation), save it as UTF-8 and write it again',
            remedy_short => 'save the file it renders with as UTF-8' )
            if $html_bad;
    }
    my $truncated = 0;
    if ( length $body > $MAX_READ_BYTES ) { $body = substr( $body, 0, $MAX_READ_BYTES ); $truncated = 1 }
    return { ok => 1, path => "/$slug", status => $status, bytes => length $body, html => $body,
        truncated => ( $truncated ? JSON::PP::true : JSON::PP::false ),
        ( length $owner  ? ( rendered_as_host => $owner ) : () ),
        ( defined $theme ? ( theme => $theme )            : () ),
        note => 'rendered fresh as a public visitor; a protected page shows the auth gate'
            . ( defined $theme ? "; in the theme '$theme', which is not activated - nothing was written" : '' ) };
}

# SM1030 (ruled 2026-10-12 by the release manager, "yes queue the preview_page
# draft change"): MCP preview_page accepts DRAFT content and renders it
# server-side against the site's real layout and theme WITHOUT writing
# anything, so an MCP-connected editor can check a page before saving it - the
# SM887 skill's job, with nothing to install.
#
# THE PATH IS REQUIRED, not defaulted to a neutral page. It decides everything
# the render is for - the owning domain (so its layout, theme and nav), the
# access rules, where includes resolve - and it is what the dispatcher's scope
# and carve-out checks are asked about. A neutral path would render every draft
# in the primary site's dress, which for a domain-confined caller is a site it
# does not reach, and would leave the scope check nothing to ask.
#
# A PREVIEW RENDERS NOTHING A SAVE WOULD REFUSE. The draft is asked what a save
# of it at that path is asked (Files::draft_refusal: the path, the content
# rules, the file ACL's write gate), plus the two a text save cannot meet but a
# draft is held to: its bytes are valid UTF-8 (page_bytes_refusal on the bytes
# it would be written as) and the carve-outs in their WRITE sense - the
# dispatcher asks them in the read sense for every preview. So what a draft can
# show is what saving it and calling preview_page would show, and no more.
#
# THE RENDER IS preview_page's: the public view, as an anonymous visitor (a
# protected draft shows the auth gate), so a db: binding renders what it renders
# for a visitor - no (mine) rows, nothing of the caller's own read rights. It
# runs under the Host of the domain that owns the path, at the URL that domain
# serves it at, and the processor refuses to render if that does not resolve to
# the named page (request.pm _draft_bind).
#
# NOTHING IS WRITTEN: the draft travels on the processor's STDIN, never through
# a file, and every writer a render reaches refuses a draft request
# (lazysite-processor/request.pm). A successful preview is a read, so it is not
# audited (SM943); a refusal is, as every read's is.
sub _draft_page_rel {
    my ($path) = @_;
    my $slug = defined $path ? $path : '';
    $slug =~ s{^/+}{};
    if ( $slug =~ s{/+\z}{} ) { $slug .= '/index' }
    else                      { 1 while $slug =~ s/\.(?:html|md|url)\z// }
    $slug = 'index' unless length $slug;
    return "$slug.md";
}

sub _preview_draft {
    my ( $path, $content, $user, $caps, $theme ) = @_;
    return { ok => 0, kind => 'invalid-path', error => 'path required: a draft is rendered at a page path' }
        unless defined $path && length $path;
    my $rel = _draft_page_rel($path);

    # The bytes a save would write: UTF-8, and no more than the connector's text
    # bound (read_file refuses a larger file; neither save nor validate_page has
    # a cap of its own to match).
    my $bytes = $content;
    utf8::encode($bytes);
    if ( length $bytes > $MAX_READ_BYTES ) {
        return { ok => 0, kind => 'too-large', too_large => 1, path => "/$rel",
            error => 'The draft is ' . length($bytes) . " bytes; a draft preview takes at most $MAX_READ_BYTES "
                . '(the connector\'s text limit, which read_file applies too). Preview a shorter draft.',
            audit_detail => "too-large: the draft is " . length($bytes) . " bytes, over $MAX_READ_BYTES - send a shorter draft" };
    }
    if ( my ( $err, $why ) = Lazysite::Manager::Common::page_bytes_refusal( $rel, $bytes ) ) {
        return { ok => 0, kind => 'page-encoding-refused', path => "/$rel", error => $err, audit_detail => $why };
    }
    if ( my $r = Lazysite::Manager::Common::carveout_refusal( $rel, 'write', $caps ) ) {
        return { ok => 0, kind => 'forbidden', path => "/$rel",
            error => "$r A draft is refused wherever a save would be.",
            audit_detail => 'forbidden: a draft at a path a save could not write - ask for the capability' };
    }
    if ( my $d = Lazysite::Manager::Files::draft_refusal( $rel, $user, $content ) ) { return $d }

    my $proc = _processor_tool()
        or return { ok => 0, kind => 'not-found', error => 'processor not available' };

    # Under the Host of the domain that owns the path, at the URL it serves it at.
    my ( $owner, $url ) = Lazysite::Manager::Domains::served_at($rel);
    $url =~ s/\.md\z//;
    $url =~ s{(\A|/)index\z}{$1};

    local %ENV = %ENV;
    delete @ENV{
        grep {
            m{ \A (?: HTTP_X_REMOTE_ | HTTP_X_PAYMENT_ | LAZYSITE_AUTH_ | HTTP_COOKIE
                | HTTP_AUTHORIZATION | REDIRECT_HTTP_AUTHORIZATION | LAZYSITE_FRONT_DOOR ) }x
        } keys %ENV
    };
    $ENV{DOCUMENT_ROOT}       = $DOCROOT;
    $ENV{REDIRECT_URL}        = $url;
    $ENV{REQUEST_URI}         = $url;
    $ENV{REQUEST_METHOD}      = 'GET';
    $ENV{QUERY_STRING}        = '';
    $ENV{CONTENT_LENGTH}      = '0';
    $ENV{LAZYSITE_NOCACHE}    = '1';
    $ENV{LAZYSITE_DRAFT_PATH} = $rel;
    if ( length $owner ) { $ENV{HTTP_HOST} = $owner }
    else                 { delete $ENV{HTTP_HOST} }
    if ( defined $theme ) { $ENV{LAZYSITE_PREVIEW_THEME} = $theme }    # SM1290
    else                  { delete $ENV{LAZYSITE_PREVIEW_THEME} }

    my ( $ran, $raw ) = _run_json_tool( [$proc], $bytes );
    return { ok => 0, error => 'could not run the processor' } unless $ran;
    $raw //= '';
    my ( $head, $body ) = split /\r?\n\r?\n/, $raw, 2;
    $head //= '';
    $body //= '';
    my ($status) = $head =~ /Status:\s*(\d+)/i;
    $status ||= 200;

    if ( $head =~ /^X-Lazysite-Draft:\s*refused/mi ) {
        ( my $why = $body ) =~ s/\s+\z//;
        return { ok => 0, kind => 'draft-not-rendered', path => "/$rel",
            error => "The draft was not rendered: $why.",
            audit_detail => "draft-not-rendered: $why - check the path names the page to preview" };
    }
    if ( defined $theme ) {
        if ( my $no = _preview_theme_result( $theme, $head, "/$rel" ) ) { return $no }
    }

    # The draft is UTF-8, so HTML that is not was put there by a file the page
    # renders with - named as the render's, as preview_page names it.
    if ( my $bad = _unreadable_text( $rel, $body, what => 'The rendered HTML of the draft of',
            remedy => 'find the file the page renders with that is not UTF-8 (an include, the layout, the '
                . 'navigation), save it as UTF-8 and write it again',
            remedy_short => 'save the file it renders with as UTF-8' ) )
    {
        return $bad;
    }
    utf8::decode($body);
    my $truncated = 0;
    if ( length $body > $MAX_READ_BYTES ) { $body = substr( $body, 0, $MAX_READ_BYTES ); $truncated = 1 }
    return { ok => 1, path => "/$rel", draft => JSON::PP::true, status => $status + 0,
        bytes => length $body, html => $body,
        truncated => ( $truncated ? JSON::PP::true : JSON::PP::false ),
        ( length $owner  ? ( rendered_as_host => $owner ) : () ),
        ( defined $theme ? ( theme            => $theme ) : () ),
        note => 'the draft rendered fresh as a public visitor at this path, against its site\'s layout, '
            . ( defined $theme ? "the theme '$theme' (not activated), " : 'theme ' )
            . 'and navigation; nothing was written and the saved page is unchanged' };
}

# --- SM087 Tier 2: page-aware helpers -------------------------------------
# SM887 F2: ONE DEFINITION, in the module that decides what a page's front
# matter is. These were the same code in two files; a checker reading the page
# differently from the thing that renders it is how a check comes to pass on a
# page the engine cannot serve.
sub _split_front_matter { return Lazysite::Validate::split_front_matter(@_) }
sub _parse_fm           { return Lazysite::Validate::parse_front_matter(@_) }

sub _public_url {
    my ($rel) = @_;
    ( my $slug = $rel ) =~ s/\.md$//;
    my $host = $ENV{HTTP_HOST} // $ENV{SERVER_NAME} // '';
    return length $host ? "https://$host/$slug" : "/$slug";
}

sub _read_page {
    my ( $path, $user ) = @_;
    $path = _resolve_page_path($path);    # SM347
    my $r = action_read( $path, $user );
    return $r unless ref $r eq 'HASH' && $r->{ok};
    if ( my $bad = _unreadable_text( $path, $r->{content} ) ) { return $bad } # SM976 Q15j
    my ( $fm, $body ) = _split_front_matter( $r->{content} );
    ( my $rel = $path ) =~ s{^/+}{};
    return { ok => 1, path => "/$rel",
        front_matter => _parse_fm($fm), body => $body,
        # SM245 retired the .brief sidecar; the engine-owned store is the
        # only place a brief lives, as read_brief's own description says.
        has_brief => ( -f "$LAZYSITE_DIR/briefs/$rel" ? JSON::PP::true : JSON::PP::false ),
        public_url => _public_url($rel), modified => $r->{mtime} };
}

# SM976 Q15j: view_version answers two texts, the recorded version and a diff
# against the current file, and either not being UTF-8 left the call with no
# body. Each is named for what it is: a recorded version that is not UTF-8 (git
# keeps the bytes it was given), or a current file that is not, which the diff
# carries. The diff alone is judged last, for bytes neither read shows.
sub _view_version {
    my ( $path, $user, $sha ) = @_;
    my $r = action_git_show( $path, $user, $sha );
    return $r unless ref $r eq 'HASH' && $r->{ok};
    my $short = substr( $r->{sha}                 // '', 0, 7 );
    my $bad   = _unreadable_text( $r->{from_path} // $r->{path}, $r->{content},
        what => "Version $short of",
        remedy => 'pick another version with list_versions (a recorded version is never rewritten), '
            . 'or save the current file as UTF-8 and write it again',
        remedy_short => 'pick another version' );
    return $bad if $bad;
    return $r unless defined scalar Lazysite::Manager::Common::page_read_refusal( $r->{path}, $r->{diff} );
    my $cur = action_read( "/$r->{path}", $user );
    if ( ref $cur eq 'HASH' && $cur->{ok} ) {
        $bad = _unreadable_text( $r->{path}, $cur->{content},
            what => 'The current version of',
            remedy => 'save the file as UTF-8 and write it again, or put a recorded version back with '
                . 'restore_version',
            remedy_short => 'save it as UTF-8, or restore a recorded version' );
        return $bad if $bad;
    }
    return _unreadable_text( $r->{path}, $r->{diff}, what => "The diff against version $short of" );
}

# Walk every .md page under the docroot, skipping only ENGINE territory: the
# reserved roots Manager::Common knows (lazysite/), the generated asset tree
# and the manager UI. SM538: this used to skip img, quotes and docs as well -
# the first site's folder names, carried since SM087 - so every documentation
# page under docs/ was invisible to list_pages, audit_site and rename_page.
my %ENGINE_DIRS = map { $_ => 1 } qw(lazysite-assets manager);

# SM976 Q15j (ruled 2026-10-10, "Fix both" (b)): THE WALK STOPS AT $PAGE_CAP
# PAGES AND SAYS SO. It returns true when a page past the cap was left unwalked,
# and every caller puts `truncated: true` and `page_cap` in its answer (and its
# tool description says so), so a count is never silently capped: list_pages'
# count and audit_site's pages stopped at 1,000 and looked like the whole site,
# and rename_page left the links in every page past it unrewritten.
our $PAGE_CAP = 1000;

# SM1308 (ruling 47): $roots, when given, are the docroot-relative folders the
# walk starts from instead of the docroot - a confined grant's scope roots
# (_walk_roots), so list_pages and rename_page's link rewrite stay inside them.
sub _each_page {
    my ( $cb, $tool, $roots ) = @_;
    my @stack = ref $roots eq 'ARRAY' ? ( map { "$DOCROOT/$_" } reverse @$roots ) : ($DOCROOT);
    my $n = 0;
    while (@stack) {
        my $dir = pop @stack;
        opendir my $dh, $dir or next;
        for my $e ( sort readdir $dh ) {
            next if $e =~ /^\./;
            my $full = "$dir/$e";
            if ( -d $full ) {
                ( my $drel = $full ) =~ s{^\Q$DOCROOT\E/+}{};
                push @stack, $full
                    unless $ENGINE_DIRS{$drel}
                    || Lazysite::Manager::Common::path_is_reserved($drel)
                    || ( !$roots && defined Lazysite::Manager::Common::foreign_root_of( $CALL_SCOPES, $drel ) );
                next;
            }
            next unless -f $full && $e =~ /\.md$/;
            ( my $rel = $full ) =~ s{^\Q$DOCROOT\E/+}{};
            return 1 if ++$n > $PAGE_CAP;
            _each_page_call( $cb, $tool, $rel, $full );
        }
        closedir $dh;
    }
    return 0;
}

# The two keys a capped walk's answer carries: `truncated` always, `page_cap`
# when the walk stopped there.
sub _page_cap_keys {
    my ($truncated) = @_;
    return ( truncated => JSON::PP::false ) unless $truncated;
    return ( truncated => JSON::PP::true, page_cap => $PAGE_CAP );
}

# SM976 Q15h (ruled 2026-10-09, "Refuse + walker skips"): a walk over every
# page's front matter (list_pages, audit_site) names itself, and then a page
# whose reading dies - bytes that are not UTF-8, put there by git or SSH, on
# which the regexes die as the processor's parse does - is left out and logged,
# so one such page cannot fail the tool for the whole site. A walk that names
# no tool (rename_page's link rewrite) is unchanged.
sub _each_page_call {
    my ( $cb, $tool, $rel, $full ) = @_;
    return $cb->( $rel, $full ) unless defined $tool;
    return if eval { $cb->( $rel, $full ); 1 };
    ( my $why = $@ ) =~ s/\s+at \S+ line \d+.*//s;
    log_event( 'WARN', $tool, 'a page that cannot be read is left out', page => $rel, error => $why );
    return;
}

# SM1308 (ruling 47): THE FOLDERS A CONFINED GRANT'S WALKS START FROM - its
# scope roots, docroot-relative, or undef for a grant with no scope, which
# reaches the whole primary site as a content path check reads it
# (Common::outside_all_scopes). list_pages, search_files and list_files took no
# path, or skipped a path not given, so the dispatcher's scope pass never saw
# them and they answered from the whole docroot (T-01). A root nested in
# another is dropped, so no page is walked twice; one that names the docroot
# itself is no confinement.
sub _walk_roots {
    my ($caps) = @_;
    my $s = ref $caps eq 'HASH' ? $caps->{dav_scopes} : undef;
    return undef unless ref $s eq 'ARRAY' && @$s;
    my @r = map { ( my $x = $_ ) =~ s{^/+|/+$}{}g; $x } @$s;
    return undef if grep { !length } @r;
    my %seen;
    @r = sort grep { !$seen{$_}++ } @r;
    my @out;
    for my $x (@r) {
        push @out, $x unless grep { index( $x, "$_/" ) == 0 } @out;
    }
    return \@out;
}

sub _list_pages {
    my ( $roots, $user ) = @_;
    my @pages;
    my $truncated = _each_page( sub {
            my ( $rel, $full ) = @_;
            # SM1312 (ruling 60): A PAGE THE CALLER MAY NOT READ IS NOT LISTED.
            # Its title is its text, so its rule decides it before it is opened,
            # as read_page's does. A page under a read rule left in the document
            # root (a section protected before 0.10.8, or a rule carrying only
            # address profiles) had its title listed to a grant read_page refuses.
            return if defined $user && _acl_denied( $rel, 'read', $user );
            open my $fh, '<:utf8', $full or return;
            local $/; my $c = <$fh>; close $fh;
            my ($fm) = _split_front_matter($c);
            my $h = _parse_fm($fm);
            push @pages, { path => "/$rel", title => ( $h->{title} // '' ),
                registers => ( ref $h->{register} eq 'ARRAY' ? $h->{register} : ( $h->{register} ? [ $h->{register} ] : [] ) ),
                public_url => _public_url($rel) };
    }, 'list_pages', $roots );
    @pages = sort { $a->{path} cmp $b->{path} } @pages;
    return { ok => 1, count => scalar @pages, pages => \@pages, _page_cap_keys($truncated) };
}

# --- SM087 Tier 2: validate a page (incl. public-data warnings) ------------
# SM205: eager validation of a theme.json written via write_file. Mirrors how
# _validate_page runs for page writes: parse the JSON, apply the shared
# name/value rules (theme_config_issues) and the SM203 declared-token coverage
# check, and return a flat list of warning strings. Warn-only - never rejects
# (the write already happened; this surfaces issues so a fix does not need a
# re-activation cycle).
sub _validate_theme_json {
    my ( $path, $content ) = @_;
    my @w;
    my $data = eval { decode_json($content) };
    if ( ref $data ne 'HASH' ) {
        return ['theme.json does not parse as a JSON object'];
    }
    my $name   = $data->{name};
    my $config = ( ref $data->{config} eq 'HASH' ) ? $data->{config} : {};
    push @w, theme_config_issues( $config, $name );

    # Coverage against the layout declared tokens, derived from the path
    # (lazysite/layouts/<layout>/themes/<theme>/theme.json).
    if ( $path =~ m{lazysite/layouts/([A-Za-z0-9_-]+)/themes/} ) {
        my $layout   = $1;
        my $declared = _layout_declared_tokens($layout);
        my $supplied = _theme_config_tokens( { config => $config } );
        my $tw       = _token_mismatch( $declared, $supplied );
        push @w, @{ _token_warning_list($tw) } if $tw;
    }
    return \@w;
}

# SM887 F2: THE CHECKS MOVED TO lib/Lazysite/Validate.pm, and this is now one
# of its callers rather than its owner.
#
# They were eight named checks and 300 lines here, reachable only by an
# authenticated MCP partner over HTTP against a live docroot. Nothing else
# could ask - not the manager editor, not the control API, not CI, not a
# pre-commit hook, not a person with a file - which is what SM887 Q5 raised and
# what the ruling answered: a validation contract the ENGINE owns, with this
# surface as one consumer.
#
# THE RETURN SHAPE HERE IS UNCHANGED. `issues` and `warnings`, with `valid`
# false iff there is an issue, is what partners already parse. Each message now
# also carries `severity` and, where a caller gave one, `file` - additive, so
# an existing reader sees exactly what it saw before.
sub _validate_page {
    my ( $path, $content, $user ) = @_;
    if ( !defined $content ) {
        return { ok => 0, error => 'path or content required' }
            unless defined $path && length $path;
        $path = _resolve_page_path($path);    # SM347
        my $r = action_read( $path, $user );
        return $r unless ref $r eq 'HASH' && $r->{ok};
        # SM976 Q15j: not "valid: true" over a page it could not read, nor a
        # tool error - the page cannot be read, and the answer says why.
        if ( my $bad = _unreadable_text( $path, $r->{content} ) ) { return $bad }
        $content = $r->{content};
    }
    my $r = Lazysite::Validate::validate_content(
        content      => $content,
        path         => $path,
        docroot      => $DOCROOT,
        lazysite_dir => $LAZYSITE_DIR,
    );

    return { ok => 1, valid => ( $r->{valid} ? JSON::PP::true : JSON::PP::false ),
        issues => $r->{issues}, warnings => $r->{warnings} };
}

# --- SM238: one presentation key on one configured domain -----------------
# SM238: bind one presentation key on one configured domain. The MCP surface had
# NO domain tools at all beyond site_backup/site_apply, while the control API
# carried the whole domain family under the same manage_domains capability - so an
# agent asked to style a secondary domain could reach only the INSTANCE-WIDE
# activate_theme/activate_layout, which would restyle every other site on the
# instance. It correctly refused to act and reported the gap instead. The safe
# scoped operation was the missing one.
#
# Routes through Domains::domain_set, so it inherits the SM241 asset mirroring
# and cannot touch the site-wide layout:/theme: keys.
sub _domain_presentation_set {
    my ( $host, $key, $value ) = @_;
    my $r = Lazysite::Manager::Domains::domain_set( $host, $key, $value );
    return $r unless ref $r eq 'HASH' && $r->{ok};
    return { %$r, scope => "domain:$host" };
}

# MC-11: the audit was 419 lines in one sub - a page walk, then five passes
# over what it collected, each with its own long rationale comment. The passes
# were already separate in everything but name (one is a bare block), so they
# are named now and the walk hands each what it needs instead of every pass
# reaching into the same nine lexicals. Same passes, same order, same bytes
# out: the ORDER is part of the answer, since a reader works down the report.

sub _audit_collect {
    my ($roots) = @_;
    my ( %exists, %para, @info, @links, @forms, @rawpages, @starter );
    my %class_used;        # SM358: class name -> the first page that uses it
    my %component_used;    # SM358 follow-up: component name -> a page invoking it
    my $truncated = _each_page( sub {
            my ( $rel, $full ) = @_;
            ( my $slug = "/$rel" ) =~ s/\.md$//;
            $exists{$slug} = 1;
            open my $fh, '<:utf8', $full or return;
            local $/; my $c = <$fh>; close $fh;
            my ( $fm, $body ) = _split_front_matter($c);
            my $h = _parse_fm($fm);
            push @info, { slug => $slug, title => ( $h->{title} // '' ) };

            # SM358: which classes this page actually puts on the page, so the
            # reveal check below can name a page rather than a stylesheet. The
            # three ways content carries one: a fenced div, a Markdown attribute
            # block, and raw HTML. First page wins - the finding needs an
            # example, not a census.
            for my $cls ( $body =~ /^:::+\s*([A-Za-z][\w-]*)/mg,
                $body =~ /\{[^}]*\.([A-Za-z][\w-]*)[^}]*\}/g,
                $body =~ /class\s*=\s*["']([^"']+)["']/g )
            {
                $class_used{$_} //= $slug for split /\s+/, $cls;
            }

            # SM358 follow-up: which COMPONENTS this page invokes.
            #
            # The check was reporting a component that APPLIES a hiding class
            # whether or not any page rendered it - so on the field instance it
            # fired with 0 of 26 pages carrying the class, naming a component
            # nothing used. That is the mechanism-versus-use distinction this
            # whole filing is about, reproduced one layer down by the fix for it.
            #
            # A page invokes a component two ways, both visible in the source
            # the walk is already reading: a `::: name` fence matching
            # components/name.tt, and a `sections:` block in front matter (D035
            # phase 3, data-driven pages). No new read, no render, no guessing -
            # which is why this is the audit becoming correct rather than a
            # second warning surface bolted beside it.
            $component_used{$_} //= $slug for $body =~ /^:::+\s*([A-Za-z][\w-]*)/mg;
            if ( $fm =~ /^sections\s*:[ \t]*\n((?:[ \t]+\S[^\n]*\n?|[ \t]*\n)*)/m ) {
                my $block = $1;
                $component_used{$_} //= $slug
                    for $block =~ /^\s*-?\s*(?:component|type)\s*:\s*([A-Za-z][\w-]*)/mg;
            }

            # SM244: starter pages carry `provenance: lazysite-starter` in their
            # front matter and NOTHING has ever read it. On a live fund's domain
            # 28 of 31 sitemap URLs were starter scaffolding, and one of them was
            # publishing demo credentials. Registration is the sharp end: a demo
            # page nobody links to is untidy, a demo page advertised to search
            # engines from a client's domain is a different matter.
            if ( ( $h->{provenance} // '' ) eq 'lazysite-starter' ) {
                my @regs = ref $h->{register} eq 'ARRAY' ? @{ $h->{register} }
                    : ( $h->{register} ? ( $h->{register} ) : () );
                push @starter, { page => $slug, registered => \@regs,
                    message => @regs
                    ? 'starter demo page, still advertised in '
                        . join( ', ', @regs )
                        . ' - remove it or unregister it before this domain is public'
                    : 'starter demo page still published (not registered)' };
            }

            # SM161: forms that ship broken - a hand-authored <form>/<input>
            # (no delivery handler), or a native :::form that was never bound to
            # a handler (renders but does not deliver).
            if ( $body =~ /<form\b/i || $body =~ /<input\b/i ) {
                push @forms, { page => $slug, kind => 'hand-authored',
                    message => 'hand-written form HTML with no handler - use a :::form + bind_form' };
            }
            # SM228: a raw/api page with a script-capable content_type serves as
            # plain text and always will. Surfacing it in the site audit is how an
            # sysop finds the ones written before the write-time refusal, and
            # how they find them all at once rather than a page at a time.
            if ( Lazysite::Manager::Common::raw_html_page_refusal($c) ) {
                push @rawpages, { page => $slug,
                    message => 'raw/api page declares an HTML content type - it is '
                        . 'served as plain text (ADR 0006). Publish it as a static '
                        . '.html file to serve it unchanged, or author it as Markdown.' };
            }
            if ( $c =~ /^:::[ \t]*form\b/m ) {
                # SM976 Q15f: the form the page binds as the processor renders it.
                my $fname = Lazysite::Manager::Common::page_form($c);
                if ( !defined $fname || !length $fname ) {
                    push @forms, { page => $slug, kind => 'unnamed',
                        message => ':::form block with no "form: NAME" - cannot be bound' };
                }
                elsif ( !-f "$LAZYSITE_DIR/forms/$fname.conf" ) {
                    push @forms, { page => $slug, kind => 'unbound', form => $fname,
                        message => "form '$fname' is not bound to a handler - it will not deliver" };
                }
            }
            while ( $body =~ /\]\(([^)\s]+)\)/g )     { push @links, [ $slug, $1 ] }
            while ( $body =~ /href=["']([^"'#?]+)/g ) { push @links, [ $slug, $1 ] }
            for my $p ( split /\n\s*\n/, $body ) {
                $p =~ s/\s+/ /g; $p =~ s/^\s+|\s+$//g;
                push @{ $para{$p} }, $slug if length $p >= 60;
            }
    }, 'audit_site', $roots );
    return { exists => \%exists, para => \%para, info => \@info,
        links      => \@links,      forms          => \@forms,
        rawpages   => \@rawpages,   starter        => \@starter,
        class_used => \%class_used, component_used => \%component_used, truncated => $truncated };
}

# SM1311 (ruling 59): for a confined grant ($roots), a link outside every scope
# root is first read as a path on a domain served from one of them (a content
# root's URLs are relative to it); failing that it is listed in @outside -
# "outside your scope" - never as broken, and never looked up, so the audit
# says nothing about whether a page outside the scope exists.
sub _audit_links {
    my ( $exists, $info, $links, $roots ) = @_;
    my %inbound;
    my ( @broken, @outside );
    my $there = sub {
        my ($t) = @_;
        return $exists->{$t} || -e "$DOCROOT$t" || -f "$DOCROOT$t.md" || -f "$DOCROOT$t.html";
    };
    for my $l (@$links) {
        my ( $from, $to ) = @$l;
        next unless $to =~ m{^/};
        next if $to     =~ m{^/(?:cgi-bin|manager|lazysite|img|lazysite-assets)/};
        ( my $t = $to ) =~ s/[#?].*$//; $t =~ s{/$}{};
        next unless length $t;
        if ( $roots && Lazysite::Manager::Common::outside_all_scopes( $roots, $t ) ) {
            my ($in) = grep { $there->("/$_$t") } @$roots;
            if ( defined $in ) { $inbound{"/$in$t"}++; next }
            push @outside, { from => $from, to => $to } if @outside < 200;
            next;
        }
        if ( $there->($t) ) {
            $inbound{$t}++;
        }
        else { push @broken, { from => $from, to => $to }; last if @broken >= 200 }
    }

    my @orphans = map { $_->{slug} } grep { $_->{slug} ne '/index' && !$inbound{ $_->{slug} } } @$info;
    my @no_title = map { $_->{slug} } grep { !length $_->{title} } @$info;
    return ( \@broken, \@orphans, \@no_title, \@outside );
}

sub _audit_hidden_by_script {
    my ( $class_used, $component_used ) = @_;
    # SM250: a theme whose CSS hides content by default and reveals it with a
    # script. Content at opacity:0 until JavaScript runs is invisible to a
    # visitor with JS blocked, to most crawlers, and to anything extracting
    # text - so it degrades badly on its own terms, before anyone breaks it.
    #
    # It is worth a MECHANICAL check because the failure is silent, total below
    # the fold, and survives the obvious verification: an agent removed the page
    # script while moving chrome into a layout and left every section of a live
    # site permanently invisible. The hero sat outside the pattern, so four
    # successive visual checks looked fine.
    #
    # Detection is deliberately rough. The pattern is distinctive, and a false
    # positive costs a sysop ten seconds while a false negative costs a live
    # site its content. A rule inside prefers-reduced-motion does NOT count as a
    # fallback - it reaches only visitors who asked for reduced motion, and
    # reading it as a neutraliser is exactly what caused the incident.
    my @hidden_by_script;
    my $ldir = "$LAZYSITE_DIR/layouts";
    my @css;
    if ( opendir my $lh, $ldir ) {
        for my $layout ( grep { !/^\./ } readdir $lh ) {
            my $tdir = "$ldir/$layout/themes";
            next unless -d $tdir;
            opendir my $th, $tdir or next;
            for my $theme ( grep { !/^\./ } readdir $th ) {
                next unless -d "$tdir/$theme";
                for my $f ( glob "$tdir/$theme/*.css $tdir/$theme/assets/*.css" ) {
                    push @css, [ "$layout/$theme", $f, $layout ];
                }
            }
            closedir $th;
        }
        closedir $lh;
    }
    my %layout_markup;    # SM358: a layout's templates, read once
    for my $c (@css) {
        my ( $name, $file, $layout ) = @$c;
        open my $fh, '<:utf8', $file or next;
        my $text = do { local $/; <$fh> };
        close $fh;
        next unless $text =~ m{ (?:opacity \s*:\s* 0 (?![.\d]) | visibility \s*:\s* hidden ) }xi;

        # A non-script path back to visible: anything inside <noscript>'s
        # stylesheet counterpart, or a plain rule restoring it outside a
        # reduced-motion block. Strip reduced-motion blocks first - they are
        # the trap, not the remedy.
        # NB: '#' delimiters, not braces. The pattern needs a literal
        # unmatched '{' in a character class, and s{...}{...} then mis-pairs
        # and swallows the rest of the sub.
        ( my $outside = $text ) =~ s#\@media[^{]*prefers-reduced-motion.*?\}\s*\}##gs;
        my $has_fallback = $outside =~ m{ \.no-js | html:not\(\.js\) | noscript }xi ? 1 : 0;
        next if $has_fallback;

        # SM358: A MECHANISM IS NOT A FINDING. Up to here the check has
        # established that a stylesheet CAN hide content behind a script. It
        # used to report that, which put an item a sysop cannot clear on
        # a list they are expected to clear: the theme is shipped, so editing
        # it is overwritten on upgrade, and on the reporting instance no page
        # used the class at all. "Learn to ignore the audit" was the only
        # available response, and an audit people learn to ignore is worse
        # than no audit.
        #
        # So the finding now requires a USE. Which classes do the hiding, and
        # does anything on this site put one on the page - a layout template,
        # or a page's own content? Both, because the SM250 incident was a
        # LAYOUT emitting the class on every section: checking content alone
        # would have missed the case this check exists for.
        #
        # WHAT DID NOT CHANGE, and the filing asked for it: a rule inside
        # prefers-reduced-motion still does not count as a fallback. The
        # filing proposed crediting it, or reporting it as mitigating. It
        # reaches only visitors who asked for reduced motion, and reading it
        # as a neutraliser is precisely what caused the incident - it is the
        # trap, not the remedy. Narrowing the finding to real uses makes it
        # actionable without weakening the test that exists because a live
        # site lost every section below the fold.
        my %hide_class;
        while ( $outside =~ /([^{}]+)\{([^{}]*)\}/g ) {
            my ( $sel, $decl ) = ( $1, $2 );
            next unless $decl =~ m{ opacity \s*:\s* 0 (?![.\d])
                | visibility \s*:\s* hidden }xi;
            $hide_class{$_} = 1 for $sel =~ /\.([A-Za-z][\w-]*)/g;
        }
        next unless %hide_class;

        # SM358 follow-up: keep each template SEPARATE, so the finding can
        # name the file that applies the class rather than the layout that
        # contains it.
        #
        # The first version concatenated them and reported `layout:lumen`.
        # On the reporting instance that was true and unhelpful: both
        # `reveal` references in layout.tt are JavaScript, four of the six
        # COMPONENTS apply the class in markup, and two are innocent. An
        # operator told "layout:lumen" has six files to read; told
        # "component:features" they have one.
        $layout_markup{$layout} //= do {
            my %by_file;
            for my $tt ( glob "$ldir/$layout/*.tt $ldir/$layout/**/*.tt" ) {
                open my $th, '<:utf8', $tt or next;
                local $/;
                my $body = <$th>;
                close $th;
                ( my $label = $tt ) =~ s{^\Q$ldir/$layout/\E}{};
                $label =~ s{\.tt\z}{};
                $by_file{ $label eq 'layout' ? "layout:$layout" : $label }
                    = $body;
            }
            \%by_file;
        };

        my ( @classes, %seen_use, @used_by );
        for my $cls ( sort keys %hide_class ) {
            my @where;
            for my $file ( sort keys %{ $layout_markup{$layout} } ) {
                next unless $layout_markup{$layout}{$file}
                    =~ /\bclass\s*=\s*["'][^"']*\b\Q$cls\E\b/;

                # A COMPONENT COUNTS ONLY IF A PAGE INVOKES IT. The layout's
                # own template renders on every page and needs no such test;
                # a component nothing renders hides nothing, and reporting
                # it put an item on the findings list that no site owner
                # could ever clear - the components ship inside the layout
                # and an edit is overwritten on reinstall.
                #
                # This is the loaded-gun case answered rather than dropped:
                # the finding now appears the moment a page starts using the
                # component, which is the moment a sysop can act on it.
                if ( my ($comp) = $file =~ m{\Acomponents/([A-Za-z][\w-]*)\z} ) {
                    next unless defined $component_used->{$comp};
                    push @where, "$layout/$file (used by $component_used->{$comp})";
                    next;
                }
                push @where, ( $file =~ /^layout:/ ? $file : "$layout/$file" );
            }
            push @where, $class_used->{$cls} if defined $class_used->{$cls};
            next unless @where;
            push @classes, $cls;
            push @used_by, grep { !$seen_use{$_}++ } @where;
        }

        # Nothing on this site puts the class on a page, so nothing is
        # hidden. Reporting it anyway is what made the finding unclearable.
        next unless @classes;

        ( my $rel = $file ) =~ s{^\Q$DOCROOT\E/+}{/};
        push @hidden_by_script, {
            theme   => $name,
            file    => $rel,
            classes => \@classes,
            used_by => [ @used_by[ 0 .. ( $#used_by > 4 ? 4 : $#used_by ) ] ],
        };
        last if @hidden_by_script >= 50;
    }
    return \@hidden_by_script;
}

sub _audit_static_exposure {
    my ($roots) = @_;
    # Stale generated HTML: a rendered .html with no .md source.
    #
    # SM260: this was `my ( @stale, @stack ) = ( (), $DOCROOT );`, which does not
    # do what it reads like. The FIRST array in a list assignment slurps every
    # remaining value, so @stale started as ($DOCROOT) and @stack empty - the
    # scan below never ran even once, and the docroot the walk was supposed to
    # START from was reported to the caller as a finding. Two defects in one
    # line: an audit that has never worked, and the server's absolute filesystem
    # path (including the hosting account name) handed to every token and MCP
    # partner. Declared separately so the shape cannot mislead again.
    my @stale;
    # SM1311: a confined grant's walk starts at its scope roots.
    my @stack = $roots ? ( map { "$DOCROOT/$_" } reverse @$roots ) : ($DOCROOT);

    # SM223: a site whose auth_default is protective still serves STATIC files to
    # anyone who knows the path. A file with no .md source is never evaluated
    # against auth_default - on Apache the [L] rewrite means the processor never
    # runs at all, and on the engine's own path check_auth sits inside a
    # source-file test - so a sysop can set auth_default: required, watch
    # every page bounce to the login form, reasonably conclude the site is
    # closed, and be publishing private assets to the open internet. Nothing in
    # the manager, the config or the logs contradicts them.
    #
    # Closing that gap is a behavioural change on upgrade and carries four open
    # decisions (SM223). The DETECTOR does not: it needs no reload, breaks
    # nothing, and is what tells a sysop their configuration and their
    # content disagree. Detect before enforce.
    my $auth_default = '';
    for my $l ( split /\n/, _read_conf_text() ) {
        if ( $l =~ /^auth_default\s*:\s*(\S+)/ ) { $auth_default = lc $1; last }
    }
    my $site_protected = ( $auth_default eq 'required' || $auth_default eq 'optional' ) ? 1 : 0;

    # Anything the web server will hand to an anonymous visitor. Deliberately
    # broad: the reported case was single-file browser applications and the
    # private material they produce, which are .html, but a PDF or an image
    # inside a private brief is the same exposure.
    my $SERVABLE = qr/\.(?:html?|pdf|docx?|xlsx?|pptx?|csv|txt|json|js|css|
        png|jpe?g|gif|webp|svg|avif|mp4|webm|mp3|zip)$/xi;

    my @unprotected;
    while (@stack) {
        my $dir = pop @stack;
        opendir my $dh, $dir or next;
        for my $e ( readdir $dh ) {
            next if $e =~ /^\./;
            my $full = "$dir/$e";
            if ( -d $full ) { push @stack, $full unless $e =~ /^(?:lazysite|lazysite-assets)$/; next }

            ( my $rel = $full ) =~ s{^\Q$DOCROOT\E/+}{/};

            if ( $e =~ /\.html$/ ) {
                ( my $src = $full ) =~ s/\.html$/.md/;
                unless ( -f $src ) { push @stale, $rel if @stale < 200 }
            }

            # A source-less servable file on a protected site. One WITH a .md
            # source is a rendered page and is gated normally, so it is not a
            # finding.
            next unless $site_protected && @unprotected < 200;
            next unless $e =~ $SERVABLE;
            ( my $md = $full ) =~ s/\.[^.]+$/.md/;
            push @unprotected, $rel unless -f $md;
        }
        closedir $dh;
    }
    return ( \@stale, \@unprotected, $auth_default );
}

# SM1311: a confined grant ($roots) is told of the rule keys inside its scope
# only, and offered only its own content roots as the repair.
sub _outside_roots { return $_[0] && Lazysite::Manager::Common::outside_all_scopes(@_) ? 1 : 0 }

sub _audit_acl_keys {
    my ($roots) = @_;
    # SM268 01-M3: an ACL key that matches nothing on disk.
    #
    # ACL keys are DOCROOT-relative; a content-rooted domain's URLs are relative
    # to its content_root. So on such a domain the intuitive key - the URL
    # segment, which is exactly what SM181's example rule uses - is inert, and
    # inert looks identical to protected until somebody tries the URL. The
    # manager and MCP write docroot-relative keys and are consistent; the
    # exposure is confined to the hand-written folder rules SM181 asks for.
    #
    # A key matching no existing path is the classic symptom, and it is cheap to
    # check. Where a content root would make it match, say so - that is the
    # actual repair, and a sysop who has just read "protects nothing" needs
    # to be told what to write instead.
    # SM917: an unreadable acls.json used to leave @acl_unmatched empty, and an
    # empty list here renders as "nothing wrong with your access rules". That is
    # the SM907 shape - a check reporting a clean bill for a store it could not
    # open - and it is worse in an audit than anywhere else, because the whole
    # point of the call is to be believed.
    #
    # Absent is a real answer and stays quiet: a site with no ACLs has no file,
    # and it has no unmatched keys either. Unreadable is reported as its own
    # state, so a reader can tell "checked, fine" from "could not check".
    my @acl_unmatched;
    my $acl_unreadable = 0;
    if ( open my $afh, '<:raw', "$LAZYSITE_DIR/auth/acls.json" ) {
        my $raw = do { local $/; <$afh> };
        close $afh;
        my $map = eval { JSON::PP::decode_json( $raw // '{}' ) };
        if ( ref $map eq 'HASH' ) {
            my @croots;
            for my $l ( split /\n/, _read_conf_text() ) {
                next unless $l =~ /^alias\.\S+\.content_root\s*:\s*(\S+)/;
                my $c = $1;
                $c =~ s{^/+|/+$}{}g;
                push @croots, $c if length $c && !_outside_roots( $roots, $c );
            }
            for my $k ( sort keys %$map ) {
                ( my $rel = $k ) =~ s{^/+|/+$}{}g;
                next unless length $rel;
                next if _outside_roots( $roots, $rel );
                next if -e "$DOCROOT/$rel";
                my @would = grep { -e "$DOCROOT/$_/$rel" } @croots;
                push @acl_unmatched, {
                    key     => $k,
                    message => @would
                    ? "matches nothing at the docroot, so it protects nothing. On "
                        . "a content-rooted domain the key must include the content "
                        . "root: try '$would[0]/$rel'."
                    : 'matches no file or folder in this site, so it protects '
                        . 'nothing. ACL keys are relative to the docroot, not to a '
                        . "domain's URLs.",
                };
                last if @acl_unmatched >= 50;
            }
        }
        # SM1024: opened and did not decode - nothing was checked, as when the
        # open fails; the empty list must not read as a clean bill.
        else {
            $acl_unreadable = 'it does not decode as a JSON object';
        }
    }
    # SM917 step 3: BOTH audiences. The returned state is for the agent reading
    # this audit; cannot_read puts the path, errno and unix user in the engine log
    # for the sysop who has to go and fix the permissions. Step 1 gave the agent
    # its answer and left the sysop with nothing, which the literal-path check
    # then reported - correctly.
    elsif ( !$!{ENOENT} ) {
        $acl_unreadable = "$!";
        Lazysite::Util::cannot_read( 'the ACL store', "$LAZYSITE_DIR/auth/acls.json" );
    }
    return ( \@acl_unmatched, $acl_unreadable );
}

sub _audit_duplicates {
    my ($para) = @_;
    my @dups;
    for my $p ( sort keys %$para ) {
        my %u = map { $_ => 1 } @{ $para->{$p} };
        next unless keys %u > 1;
        push @dups, { text => substr( $p, 0, 120 ), pages => [ sort keys %u ] };
        last if @dups >= 50;
    }
    return \@dups;
}

# SM1311 (ruling 59): A CONFINED GRANT'S AUDIT IS OF ITS SCOPE. It walked the
# whole site - every domain's titles, links, statics and rule keys - for a grant
# read_file confines to one; confining the page walk alone would have reported
# each link to a page outside the scope as broken. $roots is _walk_roots.
sub _audit_site {
    my ($roots) = @_;
    my $c = _audit_collect($roots);
    my ( $broken, $orphans, $no_title, $outside )
        = _audit_links( $c->{exists}, $c->{info}, $c->{links}, $roots );
    my $hidden = _audit_hidden_by_script( $c->{class_used}, $c->{component_used} );
    my ( $stale, $unprotected, $auth_default ) = _audit_static_exposure($roots);
    my ( $acl_unmatched, $acl_unreadable ) = _audit_acl_keys($roots);
    my $dups = _audit_duplicates( $c->{para} );

    return { ok => 1, pages => scalar @{ $c->{info} }, _page_cap_keys( $c->{truncated} ),
        broken_links  => $broken,     orphan_pages   => $orphans,
        # SM1311: for a confined grant only - its scope, and the links whose
        # target is outside it, which this audit does not judge.
        ( $roots ? ( scope_roots => $roots, outside_scope_links => $outside ) : () ),
        missing_title => $no_title,   stale_html     => $stale, duplicate_blocks => $dups,
        broken_forms  => $c->{forms}, raw_html_pages => $c->{rawpages},
        starter_pages => $c->{starter},
        # The ratio is what makes the problem obvious - no single page does.
        starter_in_sitemap => scalar( grep { grep { $_ eq 'sitemap.xml' } @{ $_->{registered} } } @{ $c->{starter} } ),

        # SM223: static files a protected site is serving to anyone. Reported
        # only when auth_default is protective, because on an open site these are
        # simply the site's assets and listing them would be noise - and a
        # finding that fires on every site trains its reader to ignore it.
        # SM250: themes whose content is invisible until a script runs.
        hidden_by_script         => $hidden,
        site_auth_default        => $auth_default,
        unprotected_static_files => $unprotected,

        # SM268 01-M3: ACL keys that match nothing, which is what a URL-shaped
        # key looks like on a content-rooted domain.
        acl_keys_matching_nothing => $acl_unmatched,

        # SM917: and whether that check could be made at all. An empty list above
        # means "checked, nothing wrong"; it used to ALSO mean "the ACL store
        # exists and I could not open it", which is a clean bill nobody earned.
        # Present only when the read actually failed, so a healthy audit is
        # unchanged and a reader who does not know the key loses nothing.
        ( $acl_unreadable
            ? ( acl_keys_unreadable => "lazysite/auth/acls.json exists and could not be "
                    . "read ($acl_unreadable), so acl_keys_matching_nothing above is EMPTY "
                    . "because nothing was checked - not because nothing is wrong." )
            : () ),
    };
}


# SM842: save_handler's input schema, built from the handler catalogue so the
# tool cannot offer a field the types do not declare or miss one they do.
sub _handler_properties {
    Lazysite::Handlers::types(); # SM1369 X3: the catalogue with this site's extension types merged in
    my %p = (
        id => { type => 'string', description => 'the handler id: letters, digits, - or _' },
        type    => { type => 'string', enum        => [@Lazysite::Handlers::TYPE_ORDER] },
        name    => { type => 'string', description => 'a label for people' },
        enabled => { type => 'boolean' },
        domain => { type => 'string', description => 'SM1051: the configured domain this handler belongs to; omit for an instance handler' },
    );
    for my $t (@Lazysite::Handlers::TYPE_ORDER) {
        for my $f ( @{ $Lazysite::Handlers::TYPES{$t}{schema} } ) {
            $p{ $f->{key} } //= { type => ( $f->{type} eq 'boolean' ? 'boolean' : 'string' ),
                description => ( $f->{label} // $f->{key} ) . " ($t)" . ( $f->{note} ? " - $f->{note}" : '' ) };
        }
    }
    return \%p;
}

# --- SM087: page-aware verbs (create / delete / rename) -------------------
sub _yaml_scalar {
    my ($v) = @_;
    $v = '' unless defined $v;
    return ( $v =~ /[:#\[\]"']/ || $v =~ /\A["'\s]/ )
        ? '"' . ( $v =~ s/"/\\"/gr ) . '"' : $v;
}

# MC-8: upload_file, site_apply and create_form each carried thirty to forty
# lines of body inside the tool table, where every other entry of comparable
# weight is a one-line call to a named sub. The table is read as a CATALOGUE -
# by agents through tools/list, and by five lint tests that parse its shape -
# and three long bodies in the middle of it made the catalogue hard to read
# and the handlers hard to find. The code is unchanged; only where it lives is.

sub _upload_file {
    my ( $a,     $user ) = @_;
    my ( $bytes, $no )   = _decode_base64_arg( $a->{content_base64} );
    return $no if $no;
    return action_save_binary( $a->{path}, $user, $bytes );
}

# SM1291 (K-5): install_theme. The archive is decoded as upload_file decodes its
# bytes, and handed to the function the manager's Upload Theme calls, so every
# check is the one that action makes (Manager::Themes::action_theme_upload). The
# install is recorded as this caller's, as create_theme and copy_theme record
# theirs, so delete_theme - which over MCP reaches only themes the caller made
# (SM262) - can take it away again.
sub _install_theme {
    my ( $a,     $user ) = @_;
    my ( $bytes, $no )   = _decode_base64_arg( $a->{content_base64} );
    return $no if $no;
    local $Lazysite::Manager::Themes::action = 'theme-upload';
    my $r = action_theme_upload( $bytes, $a->{filename} );
    return $r unless ref $r eq 'HASH' && $r->{ok};
    _record_theme_creator( $_, $r->{name}, $user ) for @{ $r->{layouts} || [] };
    $r->{next} = "preview it on a page with preview_page theme:'$r->{name}', then activate_theme '$r->{name}'";
    return $r;
}

# Standard base64 to bytes, refusing what does not decode. ( $bytes ) or
# ( undef, $refusal ).
sub _decode_base64_arg {
    my ($b64) = @_;
    $b64 //= '';
    ( my $clean = $b64 ) =~ s/\s+//g;
    # Reject what does not decode rather than writing a corrupt file:
    # decode_base64 silently ignores characters outside the alphabet, so
    # a truncated or mangled payload would otherwise land on disk looking
    # like a successful upload.
    return ( undef, { ok => 0, kind => 'bad-encoding',
            error => 'content_base64 is not valid base64 - expected only '
                . 'A-Z a-z 0-9 + / and = padding.' } )
        if $clean =~ m{[^A-Za-z0-9+/=]} || $clean =~ m{=[^=]};
    return ( undef, { ok => 0, kind => 'bad-encoding',
            error => 'content_base64 length is not a multiple of 4 - the '
                . 'payload looks truncated.' } )
        if length($clean) % 4;
    require MIME::Base64;
    my $bytes = MIME::Base64::decode_base64($clean);
    return ( undef, { ok => 0, kind => 'bad-encoding',
            error => 'content_base64 decoded to nothing.' } )
        unless length $bytes;
    return ($bytes);
}

sub _site_apply {
    my ( $a, $user, $caps ) = @_;
    my $name = $a->{name} // '';
    return { ok => 0, error => 'A package name is required' }
        unless $name =~ /\Alazysite-site-[A-Za-z0-9._-]+\.tar\.gz\z/ && $name !~ /\.\./;
    my $pkg = "$LAZYSITE_DIR/backups/$name";
    return { ok => 0, error => "Package not found: $name" } unless -f $pkg;

    my $host = lc( $a->{host} // '' );
    $host = '' if $host eq '(default)';

    # Resolve the target content root + enforce the scope union.
    my $croot = '';
    if ( length $host ) {
        my $row = _domain_row($host);
        return { ok => 0, error => "Not a configured domain: $host" } unless $row;
        $croot = $row->{content_root} // '';
        return { ok => 0, error => "$host has no content folder of its own" }
            unless length $croot;
    }
    if ( _croot_outside_scope( $caps, $croot )
        || !Lazysite::Manager::Common::caller_may_reach_domain( _grant_reach($caps), host => $host ) )
    {
        return { ok => 0, error => 'Target is outside your assigned scope.' };
    }
    local $Lazysite::Manager::SitePackage::auth_user = $user;
    return apply_and_configure( $pkg,
        host           => $host,
        clean          => ( $a->{clean}          ? 1 : 0 ),
        adopt_identity => ( $a->{adopt_identity} ? 1 : 0 ) );
}

# SM976 F2: does a form of this name exist anywhere - a registration, a
# submissions store, or a page that binds it?
sub _form_exists {
    my ($name) = @_;
    return 1 if -f "$LAZYSITE_DIR/forms/$name.conf";
    require Lazysite::Handlers;
    my $store = Lazysite::Handlers::form_store_file($name);
    return 1 if defined $store && -f $store;
    return Lazysite::Manager::Common::form_pages($name) ? 1 : 0;
}

sub _create_form {
    my ( $a, $user, $caps ) = @_;
    my $name = lc( $a->{name} // '' );
    return { ok => 0, error => 'A form name (a-z0-9_-) is required' }
        unless $name =~ /\A[a-z0-9][a-z0-9_-]*\z/;

    # SM976 F2: naming a form that already exists - registered, holding
    # submissions, or bound on any page - joins it, and binding it on one of this
    # grant's pages must not hand the grant a form it does not reach. A new name
    # is this page's alone.
    if ( _form_exists($name) ) {
        if ( my $no = _form_refusal( $caps, $name ) ) { return $no }
    }
    return { ok => 0, error => 'A page path is required' }
        unless defined $a->{path} && length $a->{path};

    my @fields = ( ref $a->{fields} eq 'ARRAY' && @{ $a->{fields} } )
        ? @{ $a->{fields} }
        : ( 'name | Your name | required max:200',
        'email | Email | required email',
        'message | Message | required textarea' );
    my $submit = $a->{submit} // 'Send';
    my $block  = ":::form\n" . join( "\n", @fields ) . "\nsubmit | $submit\n:::\n";

    # SM655: RESOLVE THE PATH, as _create_page does three subs below.
    #
    # This saved $a->{path} verbatim, so the idiomatic call - an extensionless
    # page path, which is what every other tool on this surface takes and what
    # this tool's own schema describes ("Page to add the form to") - wrote a
    # file with NO extension. The site then 404s it, and nothing else says so:
    # ok:true, page_status exists:true and read_file returning valid page source
    # all report success. Only fetching the URL reveals it.
    #
    # The irony is exact: this tool exists so agents stop hand-writing <form>
    # HTML, because that "has no delivery handler and ships dead". Called the
    # way the surface teaches, the sanctioned tool shipped dead too.
    my $slug = _norm_slug( $a->{path}, dots => 1, md => 1, trail => 1 );
    return { ok => 0, error => 'a page path is required' } unless length $slug;
    my $page = "/$slug.md";

    # SM977: THE FILE READ IS THE FILE WRITTEN. The tool adds the form to the
    # page it names (its contract: "Inserts a native :::form block into the
    # page", the path "created if absent"), so it reads $page - the file the
    # save below writes - and nothing else. It read the caller's spelling
    # instead, found no '/about', and replaced /about.md with a fresh scaffold.
    # A page that exists and cannot be read as text is refused, never
    # replaced; only "not found" means "create", and the save carries the
    # read's mtime, so an edit made since the read is not overwritten either.
    my $rd = action_read( $page, $user );
    my ( $content, $mtime ) = ( '', undef );
    if ( ref $rd eq 'HASH' && $rd->{ok} ) {
        # SM976 Q15j: a page that is not UTF-8 is refused, as one it cannot read.
        if ( my $bad = _unreadable_text( $page, $rd->{content} ) ) { return $bad }
        ( $content, $mtime ) = ( $rd->{content} // '', $rd->{mtime} );
    }
    elsif ( !( ref $rd eq 'HASH' && ( $rd->{kind} // '' ) eq 'not-found' && !-e "$DOCROOT/$slug.md" ) ) {
        return $rd if ref $rd eq 'HASH' && $rd->{kind};
        return { ok => 0, kind => 'unreadable',
            error => "$page could not be read, so no form was added to it; read_page shows why." };
    }

    # Ensure front matter carries form: NAME, then append the block. A page
    # with a different form already bound is left alone (do not silently
    # rebind).
    if ( length $content && $content =~ /\A---\s*\n(.*?)\n---\s*\n/s ) {
        my $fm = $1;
        # SM976 Q15f ("One reading, processor's"): the form the page binds is
        # the one the processor renders (Manager::Common::page_form).
        my $cur = Lazysite::Manager::Common::page_form($content);
        if ( defined $cur && lc($cur) ne $name ) {
            return { ok => 0, error => "Page already has a different form ('$cur'); "
                    . 'edit it directly or pick that name.' };
        }
        $content =~ s/\A(---\s*\n)/$1form: $name\n/ unless $fm =~ /^\s*form\s*:/m;
        $content =~ s/\s*\z/\n/;
        $content .= "\n$block";
        # A form: line the processor reads as no form (an empty or sanitised-away
        # value, or one an earlier key's value swallowed) is left alone, so the
        # page would not render this form: said rather than written.
        return { ok => 0, error => "The page's front matter has a form: line that binds no form "
                . "as the page renders; edit it directly." }
            unless lc( Lazysite::Manager::Common::page_form($content) // '' ) eq $name;
    }
    elsif ( $content =~ /\S/ ) {
        # SM977: a page with text and no front matter (front matter is
        # optional) keeps its text: the block goes after it and a front-matter
        # block naming the form goes before it. It was replaced by a scaffold.
        $content =~ s/\s*\z/\n/;
        $content = "---\nform: $name\n---\n\n$content\n$block";
        return { ok => 0, error => "The page does not read as binding '$name' once front matter is "
                . "added; edit it directly." }
            unless lc( Lazysite::Manager::Common::page_form($content) // '' ) eq $name;
    }
    else {
        # No page, or an empty one - create a fresh page.
        my $title = ucfirst($name) =~ s/[-_]+/ /gr;
        $content = "---\ntitle: $title\nform: $name\n---\n\n$block";
    }

    my $save = action_save( $page, $user, $content, $mtime );
    return $save unless ref $save eq 'HASH' && $save->{ok};
    return {
        ok => 1,
        # SM655: the path it actually wrote, not the one it was handed. A caller
        # that echoes this back - or fetches it - should get the page that
        # exists, and the two differed whenever the caller used the idiom.
        path     => "/$slug",
        form     => $name,
        delivers => JSON::PP::false,
        next     => "Form scaffolded but NOT delivering yet. Call list_handlers, "
            . "then bind_form(form: '$name', handler: <id>) to wire delivery.",
    };
}

sub _create_page {
    my ( $a, $user ) = @_;
    my $slug = $a->{slug} // '';
    $slug = _norm_slug( $slug, dots => 1, md => 1, trail => 1 );
    return { ok => 0, error => 'slug required' } unless length $slug;
    # SM852: EXISTS IN EITHER TREE. A protected page lives in the private store;
    # asking the docroot alone read it as absent, and the save below - which
    # resolves correctly - replaced the page this refusal exists to protect.
    require Lazysite::Private;
    my ( undef, $where ) = Lazysite::Private::resolve( $DOCROOT, "$slug.md" );
    return { ok => 0, kind => 'exists', error => "page already exists: /$slug (use write_file to overwrite)" }
        if $where || -e "$DOCROOT/$slug.md";
    my $fm = "---\n";
    $fm .= 'title: ' . _yaml_scalar( $a->{title} ) . "\n" if defined $a->{title} && length $a->{title};
    $fm .= 'subtitle: ' . _yaml_scalar( $a->{subtitle} ) . "\n" if defined $a->{subtitle} && length $a->{subtitle};
    # SM483: BLOCK style, because that is what the reader has always parsed -
    # the flow form this emitted made every page created here invisible to
    # every registry. And names are NORMALISED against the registries that
    # exist: the schema's old example said "sitemap" while the reader matches
    # template output names ("sitemap.xml"), so a stem is resolved to its
    # template's output name and an unknown name is kept as given.
    if ( ref $a->{register} eq 'ARRAY' && @{ $a->{register} } ) {
        my %out;
        if ( opendir my $rdh, "$LAZYSITE_DIR/templates/registries" ) {
            for my $t ( readdir $rdh ) {
                next unless $t =~ /^(.+)\.tt$/;
                my $o = $1;
                $out{$o} = $o;
                ( my $stem = $o ) =~ s/\.[^.]+$//;
                $out{$stem} //= $o;
            }
            closedir $rdh;
        }
        my @names = map { $out{$_} // $_ } @{ $a->{register} };
        $fm .= "register:\n" . join( '', map { "  - $_\n" } @names );
    }
    $fm .= "---\n";
    my $body = defined $a->{body} ? $a->{body} : '';
    $body .= "\n" unless $body eq '' || $body =~ /\n\z/;
    return action_save( "/$slug.md", $user, $fm . $body, undef );
}

sub _delete_page {
    my ( $a, $user, $caps ) = @_;

    # SM513: `slug` as before, or `path` in read_page's spelling - two page
    # tools with two identifiers was a mistake every agent made once.
    my $slug = $a->{slug} // $a->{path} // '';
    $slug = _norm_slug( $slug, dots => 1, md => 1 );
    return { ok => 0, error => 'slug or path required - the page to delete, '
            . 'as a slug (about) or a path (/about.md)' }
        unless length $slug;
    my $r = action_delete( "/$slug.md", $user );
    return $r unless ref $r eq 'HASH' && $r->{ok};
    # Report remaining references (nav, other pages).
    # MCO-4: without a limit this takes _mcp_search's DEFAULT of 200, so on a
    # site with more references than that `still_referenced_in` was silently
    # short - and the one thing the caller uses it for is deciding whether
    # deleting this page breaks anything. Ask for the ceiling the search will
    # enforce anyway.
    # SM1308: and only where this grant reaches, and only pages it may read -
    # the search's own rule, so the list names no path search_files would not.
    my $s = _mcp_search( "/$slug", undef, $SEARCH_LIMIT_MAX, 0,
        roots => _walk_roots($caps), user => $user );
    my %seen;
    $r->{still_referenced_in} = [ grep { !$seen{$_}++ } map { $_->{path} } @{ $s->{matches} || [] } ];

    # SM264: say that the registries lag, rather than leaving the caller to infer
    # it. The page 404s at once and the generated registries are cleared, but the
    # rebuild happens on the next request for one - so an agent that deletes and
    # immediately checks the sitemap sees the old URL and reasonably concludes
    # the delete failed. On one live site that led to hand-editing a generated
    # registry. A bare ok is what made that a reasonable conclusion.
    $r->{registries} = 'cleared; they rebuild on the next request for one. '
        . 'The sitemap may still show this URL until then - call '
        . 'regenerate_registries and fetch a registry if you need to verify now.';
    return $r;
}

# SM1308: a confined grant rewrites links in the pages of its own scope only;
# the walk wrote every page on the site that linked to the old path.
sub _rewrite_links {
    my ( $old, $new, $user, $roots ) = @_;
    my $changed = 0;
    my $truncated = _each_page( sub {
            my ( $rel, $full ) = @_;
            open my $fh, '<:utf8', $full or return;
            my $read_mtime = ( stat $fh )[9];
            local $/; my $c = <$fh>; close $fh;
            my $orig = $c;
            $c =~ s{(/)\Q$old\E(?=[\s)"'#?\]]|\z)}{$1$new}g;
            $c =~ s{\b\Q$old\E\.md\b}{$new.md}g;
            if ( $c ne $orig ) {
                # SM1327: saved with the time it read, so a page saved since is
                # refused (and not counted) rather than written back without it.
                my $sr = action_save( "/$rel", $user, $c, $read_mtime );
                $changed++ if ref $sr eq 'HASH' && $sr->{ok};
            }
    }, undef, $roots );
    return wantarray ? ( $changed, $truncated ) : $changed;
}

sub _rename_page {
    my ( $a, $user, $caps ) = @_;
    my ( $old, $new ) = ( $a->{old} // '', $a->{new} // '' );
    for my $s ( \$old, \$new ) { $$s = _norm_slug( $$s, dots => 1, md => 1, trail => 1 ) }
    return { ok => 0, error => 'old and new required' } unless length $old && length $new;
    my $r = action_move( "/$old.md", "/$new.md", $user );
    return $r unless ref $r eq 'HASH' && $r->{ok};
    if ( $a->{update_links} ) {
        ( $r->{links_updated}, my $truncated ) = _rewrite_links( $old, $new, $user, _walk_roots($caps) );
        %$r = ( %$r, _page_cap_keys($truncated) );
    }

    # SM243: a rename retires a URL. Every old URL is supposed to get an
    # `aliases:` entry on its successor, and today that rule is enforced by a
    # person remembering it - twenty legacy URLs were recovered by hand on one
    # site after a conversion dropped them.
    #
    # Reported by DEFAULT and written only on request. Adding the alias means
    # editing the successor page's front matter, which is a write with its own
    # failure modes; doing it silently on every rename would surprise anyone who
    # moved a page they had never published. So the result always says what the
    # alias should be, and add_alias => 1 makes it so.
    my $alias = "/$old";
    $r->{alias_suggested} = $alias;
    if ( $a->{add_alias} ) {
        my $rd = action_read( "/$new.md", $user );
        if ( ref $rd ne 'HASH' || !$rd->{ok} ) {
            # SM256: this used to fall out of the `if` silently, leaving
            # alias_added unset - indistinguishable from never having asked.
            $r->{alias_added} = JSON::PP::false;
            $r->{alias_error} = 'could not read the renamed page to add the alias'
                . ( ref $rd eq 'HASH' && $rd->{error} ? ": $rd->{error}" : '' );
        }
        else {
            my $c = $rd->{content} // '';
            my ($fm) = $c =~ m{\A---\s*\n(.*?)\n---\s*\n}s;

            if ( defined $fm && index( $fm, $alias ) >= 0 ) {
                # Already listed. That is the DESIRED end state, not a failure -
                # a second rename back and forth must not report a problem.
                $r->{alias_added}   = JSON::PP::false;
                $r->{alias_present} = JSON::PP::true;
            }
            else {
                if ( !defined $fm ) {
                    # SM256: front matter is OPTIONAL in lazysite, and a page
                    # without it is ordinary - if anything it is more likely to
                    # be an old hand-written page whose URL has been published
                    # for years, which is exactly when the alias matters most.
                    # This branch used to do nothing at all and still report
                    # ok:1 with alias_suggested set, which reads as "added".
                    $c = "---\naliases:\n  - $alias\n---\n" . $c;
                }
                elsif ( $fm =~ /^aliases\s*:/m ) {
                    $c =~ s/^(aliases\s*:[^\n]*\n)/$1  - $alias\n/m;
                }
                else {
                    $c =~ s/\A(---\s*\n)/$1aliases:\n  - $alias\n/;
                }

                # SM1327: with the time it read, as replace_text (SM1310).
                my $w = action_save( "/$new.md", $user, $c, $rd->{mtime} );
                $r->{alias_added} =
                    ( ref $w eq 'HASH' && $w->{ok} ) ? JSON::PP::true : JSON::PP::false;
                $r->{alias_error} = $w->{error}
                    if ref $w eq 'HASH' && !$w->{ok} && $w->{error};
            }
        }
    }
    return $r;
}

# MCO-1: a constant roster the dispatch reads and never writes - which refusal
# kinds are worth retrying. It was built inside the request path, inside an `if`
# that runs only on a failure, so a literal that cannot change was assembled per
# refusal. (Its sibling, the audit's skip list, is %READ below %ANNOTATE: it is
# derived from the annotations now.)
my %TRANSIENT = ( 'lock-held' => 1, 'locked' => 1, 'rate-limited' => 1, 'busy' => 1 );

# MCP tool annotation hints [readOnly, destructive, openWorld, changesAccess, sensitive].
# The first three are the MCP spec's own hints, required by ChatGPT (they drive
# its per-call approval + read/write gating) and good practice for every client.
# openWorld = the action publishes to / changes the live site.
# SM537: EVERY tool has a row - t/lint/85 refuses one that has not. The
# default in tool_list is a safety net for the dispatcher, never a value an
# entry may rely on: a read that falls to it advertises as an open-world write,
# and a drop advertises as non-destructive.
#
# SM587: the FOURTH slot is lazysite's own axis, published as
# `changesAccessHint` beside the three. HOW EITHER FLAG IS ASSIGNED is written
# once, beside %MUTATING / %DESTRUCTIVE / %CHANGES_ACCESS in
# lazysite-manager-api.pl - read it there rather than inferring a rule from the
# rows below. In one line: `destructive` asks whether a copy survives, and
# `changesAccess` asks whether the call alters who may read.
#
# SM943 stage 2: A TWIN'S HINTS ARE NOT WRITTEN HERE. A tool that is the MCP
# twin of a control-API action (`mcp => 'tool'` on its entry in
# Lazysite::ControlApi::Actions) takes its row from mcp_annotations(): readOnly
# exactly when the action does not mutate, destructive and changesAccess
# exactly when the action is, and openWorld as declared beside `mcp`. So the
# two doors cannot describe one act differently - there is one spelling of
# each fact, not two kept equal by a lint. %OWN_ANNOTATE is for the tools
# with no API twin (MCP-only, and the file tools WebDAV pairs with), and a
# row there for a twin is refused at load rather than allowed to override.
# The fourth slot may be omitted - an absent value is 0, as it is for a tool
# that moves no read boundary, which is nearly all of them.
#
# SM1662: the FIFTH slot is sensitive, which only a declared row sets (it needs
# mutates). tools/list publishes it as `sensitiveHint`, and a sensitive tool is
# published `destructiveHint` too. An absent fifth slot is 0.
my %ANNOTATE     = Lazysite::ControlApi::Actions::mcp_annotations();
my %OWN_ANNOTATE = (
    whoami                 => [ 1, 0, 0 ],
    describe_capabilities  => [ 1, 0, 0 ],
    upload_file            => [ 0, 0, 1 ],
    create_form           => [ 0, 0, 1 ],
    install_theme         => [ 0, 0, 1 ],
    list_files           => [ 1, 0, 0 ],
    read_file            => [ 1, 0, 0 ],
    search_files         => [ 1, 0, 0 ],
    page_status          => [ 1, 0, 0 ],
    preview_page         => [ 1, 0, 0 ],
    read_page            => [ 1, 0, 0 ],
    validate_page        => [ 1, 0, 0 ],
    audit_site           => [ 1, 0, 0 ],
    write_file       => [ 0, 0, 1 ],
    replace_text     => [ 0, 0, 1 ],
    copy_file        => [ 0, 0, 1 ],
    create_page      => [ 0, 0, 1 ],
    delete_page     => [ 0, 1, 1 ],
    rename_page     => [ 0, 0, 1 ],
    move_file       => [ 0, 0, 1 ],
    delete_file     => [ 0, 1, 1 ],
    theme_tokens          => [ 1, 0, 0 ],
    create_theme          => [ 0, 0, 1 ],
    invalidate_cache     => [ 0, 0, 0 ],
);
for my $t ( sort keys %OWN_ANNOTATE ) {
    die "lazysite-mcp.pl: %OWN_ANNOTATE names '$t', the MCP twin of a control-API "
        . "action - its hints come from that action's declaration\n"
        if exists $ANNOTATE{$t};
    $ANNOTATE{$t} = $OWN_ANNOTATE{$t};
}

# MCO-1 / SM943 stage 2: WHICH TOOLS THE AUDIT SKIPS. This was a hand-kept list
# of 22 reads beside the annotations. It is now the rule that list was written to
# state - a read-only tool is not audited - and the rule has no exceptions.
#
# SM943 RULING 1 (2026-10-09): "Audit is useful to see when a person or agent has
# made material behaviour changes, authentication events and errors. General site
# activity is of less interest and creates noise. Surfaces should be consistent.
# Drop all 17." The seventeen reads this trail recorded while the control API
# skipped their twins (read_form_submissions, read_data_rows, describe_capabilities
# and the rest) are skipped like every other read. A read's REFUSAL or ERROR is
# still recorded - see the audit below - as the control API records it. A twin's
# readOnly comes from its action's `mutates`, the field the API's skip list reads,
# so the two trails decide from one declaration; t/lint/23 holds them to it.
my %READ = map { $_ => 1 } grep { $ANNOTATE{$_}[0] } keys %ANNOTATE;

# SM525: whoami's tool list is tools/list's answer for the same session - one
# filtered source, so the two cannot disagree about what a grant may call.
sub _tool_names { my ($caps) = @_; return [ map { $_->{name} } @{ tool_list($caps) } ] }

# SM653: THE TWO CLASSES, REPORTED SEPARATELY.
#
# tools/list offers a themes-only grant 26 content tools it cannot call
# anywhere it would think to try - they are reachable only on theme and layout
# paths, through the path-aware override. The listing now SAYS so in each
# tool's description, which was the first remedy; this is the second, and it is
# for a reader that counts rather than reads.
#
# whoami answered one flat list, so an agent comparing "what I hold" against
# "what I can call" saw 26 tools it would be refused on every ordinary path and
# had no way to tell them from the rest. Two lists, derived from the SAME rule
# that decides callability - never a second hand-kept list of names, which
# would be wrong the first time a tool gained a capability.
sub _tool_classes {
    my ($caps) = @_;
    my ( @anywhere, @path_only, %reach );
    for my $t ( @{ tool_list($caps) } ) {
        my $name = $t->{name};
        # SM1392 (ruling 152): the rule answers WHERE a path-only tool is
        # callable (theme and layout paths, a form's own configuration, or
        # both); whoami reports that per tool as path_only_reach.
        if ( $TOOLS{$name} && ( my $where = _path_only_for( $name, $TOOLS{$name}, $caps ) ) ) {
            push @path_only, $name;
            $reach{$name} = $where;
        }
        else { push @anywhere, $name }
    }
    return ( \@anywhere, \@path_only, \%reach );
}

# SM196: which tools an AUTHENTICATED session may invoke - the same gate as
# tools/call (mcp channel + per-tool capability; path-aware tools are also
# unlocked by manage_themes/manage_layouts; an interactive manager account is
# refused on the mcp channel), minus the path argument (listing is
# path-independent). Introspection is always allowed. Used only to FILTER a
# tools/list for a session that presents a valid bearer - enforcement stays at
# tools/call.
my %INTROSPECTION_TOOLS = ( whoami => 1, describe_capabilities => 1 );

# SM653: is this tool offered ONLY because of the path-aware theme/layout
# override? If so the caller may call it on theme and layout paths and nowhere
# else, and the listing has no vocabulary for that - so the description says it.
#
# DERIVED FROM THE SAME RULE rather than a second list of tool names. A hand-kept
# list of "the path-only ones" is a sixth place to update when the rule changes
# (SM662), and it would be wrong the first time a tool gained a capability.
#
# SM1392 (ruling 152): the answer is WHERE, not yes or no. A tool reached
# through the theme/layout override is callable on theme and layout paths; one
# reached through its own `cap_path` on the paths that shape names; both, on
# both. The return is that sentence fragment (true), or 0 when the tool is
# offered on its own merits or not at all. One rule for the note in the
# listing, the whoami split and the gate's declaration.
sub _path_only_for {
    my ( $name, $tool, $caps ) = @_;
    return 0 unless $tool->{path_aware};
    my @reach;
    push @reach, 'theme and layout paths' if $caps->{manage_themes} || $caps->{manage_layouts};
    push @reach, map { _cap_path_reach( $_->[1] ) } grep { $caps->{ $_->[0] } } _cap_paths($tool);
    return 0 unless @reach;
    # Offered on its own merits? Then it is not path-only, whatever the flag.
    return 0 if !defined $tool->{cap};
    return 0 if $caps->{ $tool->{cap} };
    return 0 if grep { $caps->{$_} } _cap_also($tool);
    return join ' and ', @reach;
}

# SM1392 (ruling 152): `cap_path` - a capability that admits the tool on ONE
# PATH SHAPE, declared on the tool as { capability => shape }. The shape names
# a rule (what matches, and the words the listing uses for it), kept here so a
# tool declares a name and never a regex of its own; the gate in tools/call,
# _tool_callable and _path_only_for all read the declaration, which is what
# keeps discovery and enforcement one fact (SM210's lesson). The first shape:
# a form's own configuration, lazysite/forms/<name>.conf, which SM1371 made
# manage_forms's on every door (Manager::Common::form_conf_name decides).
#
# Assigned one shape at a time, not as a literal: t/lint/23 and 85 take every
# name opening a hash at the tool table's indent for a tool, and a literal here
# read as one called form_conf. (t/lint/39 counts braces in comments too.)
my %CAP_PATH_SHAPE;
$CAP_PATH_SHAPE{form_conf} = {
    reach => "a form's own configuration (lazysite/forms/<name>.conf)",
    match => sub { defined Lazysite::Manager::Common::form_conf_name( $_[0] ) },
};

sub _cap_paths {
    my ($tool) = @_;
    my $cp = $tool->{cap_path};
    return () unless ref $cp eq 'HASH';
    return map { [ $_, $cp->{$_} ] } sort keys %$cp;
}

sub _cap_path_reach {
    my ($shape) = @_;
    my $s = $CAP_PATH_SHAPE{$shape} or die "lazysite-mcp.pl: no cap_path shape '$shape'\n";
    return $s->{reach};
}

sub _cap_path_matches {
    my ( $shape, $path ) = @_;
    my $s = $CAP_PATH_SHAPE{$shape} or die "lazysite-mcp.pl: no cap_path shape '$shape'\n";
    return defined $path && length $path && $s->{match}->($path) ? 1 : 0;
}

# SM842: `cap_also` names one more capability, or a list of them - the handler
# tools open for any of three destination capabilities. One reader, so
# discovery and enforcement cannot disagree about the spelling.
sub _cap_also {
    my ($tool) = @_;
    my $c = $tool->{cap_also};
    return () unless defined $c;
    return ref $c eq 'ARRAY' ? @$c : ($c);
}

# SM976 Q15f (ruled 2026-10-09, "Fix: per-tool path args"): WHICH ARGUMENTS OF A
# TOOL ARE CONTENT PATHS, declared on the tool (`path_args`). One name list for
# every tool (SM661's @PATH_ARGS: path, to, from, slug, old, new) made
# replace_text's `old` and `new` - the text it finds and the text it puts in -
# paths, so a scoped grant was refused ordinary text as "outside your assigned
# scope", while rename_page's `old`/`new` are paths. The three passes in
# tools/call read this: the themes/layouts capability override, the carve-out
# pass and the scope pass. t/lint/91 holds every tool's arguments to it.
sub _path_args {
    my ($tool) = @_;
    my $p = $tool->{path_args};
    return ref $p eq 'ARRAY' ? @$p : ();
}

sub _tool_callable {
    my ( $name, $tool, $caps ) = @_;
    return 1 if $INTROSPECTION_TOOLS{$name};
    return 0 unless $caps->{mcp};                   # mcp channel required
    return 0 if $caps->{manager_ui} && $caps->{ui}; # interactive manager account: mcp-refused
    return 1 unless defined $tool->{cap};           # channel-only tool
    return 1 if $caps->{ $tool->{cap} };
    # SM576 part 1: the second capability a tool accepts, if it declares one.
    # Discovery must agree with tools/call or a grant is offered a tool it will
    # be refused, or refused one it may call - SM210's lesson either way round.
    return 1 if grep { $caps->{$_} } _cap_also($tool);
    return 1
        if $tool->{path_aware} && ( $caps->{manage_themes} || $caps->{manage_layouts} );
    # SM1392 (ruling 152): a capability the tool admits on one path shape
    # (`cap_path`) is offered the tool too - discovery agrees with the gate,
    # and the listing's description says which paths (_path_only_for).
    return 1 if grep { $caps->{ $_->[0] } } _cap_paths($tool);
    return 0;
}

# SM714: WHY a listing is short, said in the listing.
#
# tools/list over the bearer path returned whoami and describe_capabilities and
# nothing else, with no nextCursor, and the partner concluded the MCP surface
# was nearly empty. It was not: the listing is filtered to what the presenting
# credential may call (SM196/SM210), and a caller with no recognised credential,
# or an account without `mcp`, or an interactive manager account, is shown the
# introspection pair only. That is the design, and it was invisible from
# outside - the same falsehood SM653 fixed from the other end (a tool listed
# without saying where it can be called), so it is fixed the same way: in the
# description, which is what the caller reads.
sub _listing_reduced_because {
    my ( $caps, $scope ) = @_;
   # SM1662 step 5: a connection that holds a public scope is recognised, and is shown why
   # its listing is the short one in those words, never as a missing credential.
    return "this connection holds the '$scope' scope, which reaches only the public tools of "
        . 'this site, listed here, and none of the tools of the account that authorised it'
        if defined $scope;
    return 'no credential was recognised - none was sent, or the token is '
        . 'unknown, revoked or rotated out. Send a valid bearer '
        . "('<partner-id>:<lzs_ token>') and this listing shows every tool your "
        . "account's capabilities reach"
        unless defined $caps;
    return 'this is an interactive manager account (it holds ui and manager_ui), '
        . 'and MCP tools are refused to interactive accounts by design; a '
        . 'partner token belongs to a dedicated non-interactive account'
        if $caps->{manager_ui} && $caps->{ui};
    return 'your account does not hold the mcp capability, which is the channel '
        . 'grant for calling tools here. Ask the sysop to grant mcp (plus the '
        . 'capabilities for the work); call whoami to see what you hold and '
        . 'describe_capabilities to see what each grant unlocks'
        unless $caps->{mcp};
    return undef;
}

sub tool_list {
    my ( $caps, $public, $scope ) = @_;
    my $reduced = _listing_reduced_because( $caps, $scope );

    # SM196: when $caps is defined (a resolved session), filter to the tools this
    # session may invoke. SM210: when $caps is undef there is NO resolved identity
    # (anonymous, or an unrecognised/revoked/rotated-out token) - advertise only
    # the introspection subset, not the full tool vocabulary. Enforcement is
    # unchanged either way (tools/call still gates); this only aligns discovery.
    my @list;
    for my $name ( sort keys %TOOLS ) {
        my $is_public = 0;
        if ( defined $caps ) {
            next unless _tool_callable( $name, $TOOLS{$name}, $caps );
        }
        elsif ( $INTROSPECTION_TOOLS{$name} ) { }
        elsif ( $public && _public_tool_open( $TOOLS{$name} ) && ( !defined $scope || _scope_covers_public( $scope, $name, $TOOLS{$name} ) ) ) {
            $is_public = 1;    # SM1662: a public tool is listed as itself
        }
        else {
            next;
        }
        my $a = $ANNOTATE{$name} || [ 0, 0, 1, 0, 0 ];

        # SM653: the listing could say "yes" or "no" and the truth was
        # "yes, on some paths". It is said in the DESCRIPTION rather than as a
        # new annotation: a client that does not know a new hint ignores it
        # silently, and the caller this is for is a language model reading the
        # description. One place, not two.
        my $desc = $TOOLS{$name}{description};
        if ( defined $reduced && !$is_public ) {
            $desc = "THIS LISTING IS REDUCED TO INTROSPECTION: $reduced. "
                . 'The tools named in the connector instructions and in '
                . 'describe_capabilities exist on this server; they appear here once '
                . 'your credential reaches them. -- ' . $desc;
        }
        # SM1392 (ruling 152): the rule answers WHERE (theme and layout paths,
        # a form's own configuration, or both), and the note says that.
        if ( defined $caps && ( my $reach = _path_only_for( $name, $TOOLS{$name}, $caps ) ) ) {
            $desc .= ' NOTE: with your current grant this tool is callable only'
                . " on $reach; elsewhere it will be refused."
                . " Reaching other paths needs the $TOOLS{$name}{cap} capability.";
        }

        # SM1662: a row's title is published as the tool's title and as the
        # annotation's; a tool with none keeps its name there, as before.
        my $title     = $TOOLS{$name}{title};
        my $ann_title = defined $title ? $title : $name;
        push @list, {
            name         => $name,
            ( defined $title ? ( title => $title ) : () ),
            description  => $desc,
            inputSchema  => $TOOLS{$name}{inputSchema},
            outputSchema => { type => 'object' },
            annotations  => {
                title           => $ann_title,
                readOnlyHint    => $a->[0] ? JSON::PP::true : JSON::PP::false,
                destructiveHint => ( $a->[1] || $a->[4] ) ? JSON::PP::true : JSON::PP::false,
                openWorldHint   => $a->[2] ? JSON::PP::true : JSON::PP::false,

                # SM587: lazysite's own axis, named in the house style of its
                # three neighbours. A client that does not know it ignores it;
                # one that does learns that this call moves the read boundary,
                # which no MCP hint says and which `destructive` deliberately
                # does not mean.
                changesAccessHint => $a->[3] ? JSON::PP::true : JSON::PP::false,

                # SM1662: a tool that handles personal or payment data.
                sensitiveHint => $a->[4] ? JSON::PP::true : JSON::PP::false,
            },
        };
    }
    return \@list;
}

# SM1662 (C2, C3): THE PUBLIC CALLER. A caller with no account, on a site that has
# switched `mcp_public` on, may list and call the tools an extension declares
# public. It is told apart from every other caller by ONE fact, kept here: no
# Authorization header was sent at all. A header that was sent and does not
# verify is never a public caller - a broken credential is not quietly made
# anonymous - so the test is on the header, not on the outcome of verifying it.
{
    my $on;

    sub _public_switch_on {
        $on = Lazysite::Util::service_enabled( $DOCROOT, 'mcp_public' ) ? 1 : 0 unless defined $on;
        return $on;
    }
}

sub _auth_header_sent {
    return scalar grep { defined $_ && length $_ } $ENV{HTTP_AUTHORIZATION}, $ENV{REDIRECT_HTTP_AUTHORIZATION};
}

# Is this tool one a caller with no account may reach: declared public, its
# extension on now. A tool that is missing, or not public, or whose extension is
# off, is the same answer: no.
sub _public_tool_open {
    my ($tool) = @_;
    return 0 unless ref $tool eq 'HASH' && $tool->{public} && ref $tool->{public_enabled} eq 'CODE';
    return $tool->{public_enabled}->() ? 1 : 0;
}

# May a request with NO verified account be a public caller for this tool?
sub _public_caller_may {
    my ($tool) = @_;
    return 0 unless _public_switch_on();
    return 0 if _auth_header_sent();
    return _public_tool_open($tool);
}

# Does tools/list for this request carry the public tools? With the switch on and
# no header sent, which is when a call would run.
sub _public_listing { return _public_switch_on() && !_auth_header_sent() ? 1 : 0 }

# SM1662 step 5 (C6): THE SCOPE AT THE DOOR. A token of `mcp` is the account's own and goes
# the way it always went. A token of `public:write` or `public:read` is not an account's at
# all: it lists, and may call, only the public tools of extensions that are on (a read
# only, for `public:read`: no tool that mutates and none that is sensitive), and what it
# calls runs as the PUBLIC caller - no user, no capability, no group, no reach - counted
# by the same hourly limits and written to the audit log as the same `public-call`. It is
# never given the account's capabilities, groups or reach for anything.
#
# May a token of this public scope call this tool? The tool must be public with its
# extension on; `public:read` takes a read that is not sensitive.
sub _scope_covers_public {
    my ( $scope, $name, $tool ) = @_;
    return 0 unless _public_tool_open($tool);
    return 1 if $scope eq 'public:write';
    return 0 unless $scope eq 'public:read';
    return ( ( $ANNOTATE{$name} || [] )->[0] && !$tool->{sensitive} ) ? 1 : 0;
}

# The refusal of a call outside the scope: one sentence, fixed but for the scope the token
# holds, the code of a capability refusal, kind `scope`, not retryable. It is the answer to
# a tool that exists and is not public, to one that does not exist, to a public one the
# scope does not cover and to any public one with `mcp_public` off: nothing in it says
# which (SM521: no tool-name oracle for a token either).
sub _send_scope_refusal {
    my ( $id, $scope, $user ) = @_;
    audit_log( $user, 'scope-refusal', '', _request_ip(), 'fail', 'mcp', "denied: scope $scope" );
    send_json( { jsonrpc => '2.0', id => $id,
            error => { code => -32002,
                message => "This connection holds the '$scope' scope, which does not cover this call. Do not retry.",
                data => { kind => 'scope', scope => $scope, retryable => JSON::PP::false } } } );
}

# whoami and describe_capabilities for a token of a public scope: that the caller is a
# token of that scope, and what it may call. Nothing of the account that authorised it
# (not its name, groups, capabilities, reach, grant or settings), and nothing of the
# site's configuration beyond what a listing shows.
sub _scoped_introspection {
    my ( $id, $scope ) = @_;
    my @names = map { $_->{name} } @{ tool_list( undef, _public_switch_on(), $scope ) };
    _tool_answer( $id, {
            ok     => 1,
            public => JSON::PP::true,
            scope  => $scope,
            tools  => \@names,
            note => "This connection holds the '$scope' scope. It is a visitor with no account: it may call "
                . 'only the tools listed here, and carries none of the capabilities, groups or reach of the '
                . 'account that authorised it.',
    } );
}

# A request whose bearer is a token of a public scope. Exits.
sub _scoped_call {
    my ( $id, $name, $tool, $params, $user, $scope ) = @_;
    _scoped_introspection( $id, $scope ) if $INTROSPECTION_TOOLS{$name};
    _send_scope_refusal( $id, $scope, $user )
        unless _public_switch_on() && _scope_covers_public( $scope, $name, $tool );
    _public_call( $id, $name, $tool, $params );
}

# What the instructions and the discovery document add when the switch is on.
sub _mcp_public_note {
    return '' unless _public_switch_on();
    return ' This site offers PUBLIC TOOLS: with no credential at all, tools/list shows them '
        . 'beside whoami and describe_capabilities, and you may call them with no credential. '
        . 'A request that carries a credential which does not verify is refused, never '
        . 'run as public.';
}

# SM1662 (C4): the refusal of a public call by its limit, in the shape of the
# door's other refusals: a JSON-RPC error whose data names the kind and says
# whether to retry. A count that could not be taken is the other kind (a fault
# of the site, which waiting does not mend).
sub _send_public_refusal {
    my ( $id, $c ) = @_;
    if ( $c->{cannot_tell} ) {
        my $busy = $c->{busy} ? 1 : 0;
        binmode STDOUT;
        print "Status: 503 Service Unavailable\r\n";
        print "Content-Type: application/json\r\n";
        print "MCP-Protocol-Version: $PROTOCOL\r\n";
        print _door_headers();
        print "\r\n";
        print encode_json( { jsonrpc => '2.0', id => $id,
                error => { code => -32003,
                    message => ( $busy
                        ? 'Public calls are being counted for other visitors just now. Try again in a few seconds.'
                        : 'Public calls cannot be counted on this site just now, so none is accepted. Tell the site operator.' ),
                    data => { kind => ( $busy ? 'busy' : 'cannot-tell' ), retryable => ( $busy ? JSON::PP::true : JSON::PP::false ),
                        ( $busy ? ( retry_after => 10 ) : () ) } } } );
        exit 0;
    }
    my $mins = int( ( $c->{retry_after} + 59 ) / 60 );
    $mins = 1 if $mins < 1;
    send_json( { jsonrpc => '2.0', id => $id,
            error => { code => -32005,
                message => 'Too many public calls from ' . ( $c->{axis} eq 'site' ? 'all visitors to this site' : 'this address' )
                    . " in the last hour. Try again in about $mins minute" . ( $mins == 1 ? '' : 's' ) . '.',
                data => { kind => 'rate', retryable => JSON::PP::true, retry_after => $c->{retry_after} } } } );
}

# The public caller's call, from the door. Exits. Reached only when
# _public_caller_may said yes: the switch is on, no Authorization header was sent,
# and the tool is public with its extension on.
#
# EVERY PER-ACCOUNT GATE THAT RUNS BETWEEN VERIFY_BEARER AND THE RUN, read one by
# one (t/unit/mcp/1662 holds the ones that apply):
#   interactive manager account  - cannot apply: no account, no capability.
#   the `mcp` channel capability - replaced: the tool is public and its extension is on.
#   the tool's capability        - cannot apply: a public row has no capability
#                                  (declared_tools gives cap undef, check_declared reads
#                                  no gate for it), and no cap_also, no cap_path.
#   the path-aware carve-outs    - cannot apply: a declared tool is never path_aware and
#                                  has no path_args.
#   the dav scope pass           - cannot apply for the same reason; the globals it
#                                  would set are set below to the confined, empty value.
#   instance_wide                - APPLIED: refused for this caller.
#   data and file globals        - APPLIED: confined, no scope, no caps.
#   validate_args                - APPLIED, after the limit, so it cannot be used to flood.
#   maintenance                  - APPLIED, with no capability held.
sub _public_call {
    my ( $id, $name, $tool, $params ) = @_;
    Lazysite::Timing::to('render');
    my $args = $params->{arguments} || {};
    rpc_error( $id, -32602, "The arguments for $name must be a JSON object." ) unless ref $args eq 'HASH';

    my %iw      = Lazysite::ControlApi::Actions::instance_wide();
    my %twin    = Lazysite::ControlApi::Actions::mcp_twins();
    my %iw_tool = map { $twin{$_} => $_ } grep { defined $twin{$_} } keys %iw;
    rpc_error( $id, -32002,
        "'$name' changes the whole instance, and a caller with no account changes no "
            . 'instance-wide setting. Do not retry.' )
        if $iw_tool{$name};

    send_maintenance( $id, {} );

    my $ip    = _request_ip();
    my $class = ( $ANNOTATE{$name} || [] )->[0] ? 'read' : 'write';
    require Lazysite::PublicCalls;
    my $c = Lazysite::PublicCalls::charge( lazysite_dir => $LAZYSITE_DIR, ip => $ip, class => $class );
    unless ( $c->{ok} ) {
        audit_log( '', 'public-call', $name, $ip, 'fail', 'mcp', "rate limit: $c->{why}" )
            if $c->{first_refusal};

        # A count that cannot be taken is said to the audit trail once an hour.
        audit_log( '', 'public-call', $name, $ip, 'fail', 'mcp', 'the call counter cannot be used' )
            if $c->{cannot_tell} && Lazysite::PublicCalls::once_an_hour( $LAZYSITE_DIR, 'audit-cannot-tell' );
        _send_public_refusal( $id, $c );
    }

    # What the caller sent is not written down: the trail says only that it was refused.
    if ( my $bad = validate_args( $name, $tool, $args ) ) {
        audit_log( '', 'public-call', $name, $ip, 'fail', 'mcp', 'invalid arguments' );
        rpc_error( $id, -32602, $bad );
    }

    # The same context an account's call is run in, for nobody: setup_context sets
    # the site's roots and an empty actor on every manager module, and the ACL
    # module's DOCROOT, an empty user and token_auth (never an operator), and
    # no groups: the store has none for the empty name.
    setup_context('');
    no warnings 'once';

    # The data and file surfaces see a confined caller that reaches no domain.
    local $CALL_SCOPES = [];
    @Lazysite::Manager::Data::CALLER_SCOPES   = ();
    $Lazysite::Manager::Data::CALLER_CONFINED = 1;
    $Lazysite::Manager::Files::CALLER_SCOPES  = [];
    $Lazysite::Manager::Files::CALLER_CAPS    = {};
    %Lazysite::Auth::Acl::token_caps          = ();

    Lazysite::Timing::to( $READ{$name} ? 'render' : 'write' );
    my $out = eval { $tool->{run}->( $args, '', {}, 1 ) };
    if ($@) {
        # Not the error: it can carry what the call carried.
        log_event( 'ERROR', 'mcp', 'tool died', tool => $name, public => 1 );
        audit_log( '', 'public-call', $name, $ip, 'fail', 'mcp', 'crashed: the handler failed' );
        rpc_error( $id, -32603, "Tool error: $name" );
    }
    my $aok = ref $out eq 'HASH' && $out->{ok} ? 1 : 0;
    log_event( 'INFO', 'mcp', 'tool call', tool => $name, user => '', public => 1, ok => $aok );
    delete $out->{audit_target} if ref $out eq 'HASH';
    my $kind = ref $out eq 'HASH' && defined $out->{kind} && !ref $out->{kind} && $out->{kind} =~ /\A[A-Za-z0-9_-]{1,40}\z/ ? $out->{kind} : '';
    audit_log( '', 'public-call', $name, $ip, ( $aok ? 'ok' : 'fail' ), 'mcp', ( $aok ? '' : $kind ) );
    _tool_answer( $id, $out );
}

# What a tool call answers, from the result the tool gave. Shared by the account
# path and the public caller.
#
# SM101: tell the agent whether a retry could ever succeed, so it backs off on a
# permanent refusal (permission, blocked, bad path, already-exists, ...) instead
# of hammering. Only a small set of kinds is genuinely transient.
#
# SM1662 (C8): A HANDLER'S REFUSAL MAY SAY IT CAN BE RETRIED. `retryable` of 0 or 1
# in the result is the handler's own word and wins over the door's rule (which
# knows only kinds); a refusal that carries none, or one that is not 0 or 1, is
# marked by the rule as before. It names no extension: any handler may say it.
sub _handler_retryable {
    my ($out) = @_;
    my $v = $out->{retryable};
    return undef unless defined $v;
    if ( ref $v ) {
        return undef unless Scalar::Util::blessed($v) && $v->isa('JSON::PP::Boolean');
        return $v ? 1 : 0;
    }
    return $v =~ /\A[01]\z/ ? 0 + $v : undef;
}

sub _tool_answer {
    my ( $id, $out ) = @_;
    if ( ref $out eq 'HASH' && !$out->{ok} ) {
        my $own   = _handler_retryable($out);
        my $retry = defined $own ? $own : ( $TRANSIENT{ $out->{kind} // '' } ? 1 : 0 );
        $out->{retryable} = $retry ? JSON::PP::true : JSON::PP::false;
        $out->{hint} = 'Do not retry - this will not succeed unless the request changes '
            . 'or the sysop grants access.'
            if !$retry && !defined $out->{hint};
    }

    my $is_err = ( ref $out eq 'HASH' && $out->{ok} ) ? JSON::PP::false : JSON::PP::true;

    # SM353: `ok` is a boolean here too, coerced at the one point every tool
    # result passes through rather than in each handler. MCP was not internally
    # consistent either - describe_capabilities emitted true and validate_page
    # emitted 1 - so this is not the API being brought into line with MCP, it is
    # both surfaces being given a rule where there was none. Mirrors
    # Lazysite::Manager::Common::respond; t/lint/57 pins the pair.
    $out->{ok} = $out->{ok} ? JSON::PP::true : JSON::PP::false
        if ref $out eq 'HASH' && exists $out->{ok};

    # The text part is $out re-serialised to JSON. encode_json emits UTF-8 BYTES;
    # decode them back to characters so the OUTER encode_json (in send_json)
    # encodes them exactly once - otherwise non-ASCII in the text part is
    # double-encoded into mojibake (the structuredContent part is already fine).
    my $text = encode_json($out);
    utf8::decode($text);
    rpc_result( $id, {
            content           => [ { type => 'text', text => $text } ],
            structuredContent => $out,
            isError           => $is_err,
    } );
}

# --- request handling -----------------------------------------------------

# Service killswitch (0.9.0): the MCP surface is OFF unless the sysop enables
# it in lazysite.conf (mcp_enabled: true), mirroring webdav_enabled. This runs
# BEFORE any handling - including the unauthenticated discovery (GET,
# initialize, tools/list) - so a disabled instance discloses nothing. Default
# off; the sysop opts it in from the Services page.
unless ( Lazysite::Util::service_enabled( $DOCROOT, 'mcp_enabled' ) ) {
    if ( ( $ENV{REQUEST_METHOD} // '' ) eq 'POST' ) {
        my $b   = '';
        my $len = $ENV{CONTENT_LENGTH} || 0;
        read( STDIN, $b, $len ) if $len > 0;
        my $parsed = eval { decode_json($b) };
        my $rid    = ( ref $parsed eq 'HASH' ) ? $parsed->{id} : undef;
        rpc_error( $rid, -32601,
            'The MCP service is not enabled on this site. Ask the operator to enable it (Services -> MCP).' );
    }
    send_status( 404, 'Not Found' );
}

# GET has no SSE stream in v1.
if ( ( $ENV{REQUEST_METHOD} // '' ) eq 'GET' ) {
    send_status( 405, 'Method Not Allowed' );
}

my $len  = $ENV{CONTENT_LENGTH} || 0;
my $body = '';
binmode STDIN;    # raw bytes - decode_json does the UTF-8 decode (some setups
                  # otherwise apply a :utf8 layer and corrupt non-ASCII content)
read( STDIN, $body, $len ) if $len > 0;
my $req = eval { decode_json($body) };
rpc_error( undef, -32700, 'Parse error' ) unless ref $req eq 'HASH';

my $id     = $req->{id};
my $method = $req->{method} // '';

# Notifications (no id) get a 202 with no JSON-RPC body.
if ( !defined $id ) {
    send_status( 202, 'Accepted' );
}

# SM1662: `params`, when sent, is an object. Anything else was a crash here
# (a HASH read of a string or a list) before any credential was looked at; it is
# refused for every method, and what it held is not written anywhere.
rpc_error( $id, -32602, 'params must be a JSON object.' )
    if defined $req->{params} && ref $req->{params} ne 'HASH';

# SM179 P7: when this instance is a language set, append a paragraph to the
# connector instructions stating the invariant, the rule, the pointer and the
# prohibition - so an agent translates the right way instead of inventing a
# convention (hand-built switchers, translated keys/paths). Empty string when
# there is no set, so a monolingual instance's instructions are unchanged.
sub _mcp_language_note {
    my $conf  = _read_conf_text(':raw');
    my $group = ( $conf =~ /^lang_group\h*:\h*(\S+)\h*$/m ) ? $1 : '';
    return '' unless length $group;
    my @members = set_members( $conf, $group );
    return '' unless @members;
    return
        ' This instance is a LANGUAGE SET (group '
        . $group
        . '): the same site in several languages, each language rooted at its own '
        . 'content folder that MIRRORS the source-language folder file-for-file. To '
        . 'translate, copy a source file to the sibling root at the IDENTICAL path and '
        . 'translate only the language-bearing values (front-matter strings, JSON '
        . 'values, Markdown prose) - never the keys, paths or structure. Call whoami '
        . 'to see the set and which root is the source; call lang-status (control API) '
        . 'to see exactly which files are missing or stale, and re-translate that set. '
        . 'Do NOT hand-build a language switcher or hreflang tags: the layout receives '
        . 'the language set from the engine and renders them itself. You translate into '
        . 'the EXISTING sibling roots only - creating a NEW language is a sysop act '
        . '(it needs a domain configured with its own content_root plus DNS/TLS for the '
        . 'host, which are outside this tool surface), so if a target language has no '
        . 'sibling root yet, ask the sysop to add the domain rather than trying to '
        . 'create the language plane yourself.';
}

if ( $method eq 'initialize' ) {
    rpc_result( $id, {
            protocolVersion => $PROTOCOL,
            capabilities    => { tools => { listChanged => JSON::PP::false } },
            serverInfo      => { name  => 'lazysite-mcp', version => $VERSION },
            instructions    =>
                'You are connected to a lazysite site as a maintenance agent. '
                . 'tools/list shows only the tools your credential can call: if it lists '
                . 'just whoami and describe_capabilities, their descriptions say why (no '
                . 'recognised credential, an account without the mcp capability, or an '
                . 'interactive manager account) and the tools named below appear once your '
                . 'grants reach them - call whoami first. Before '
                . 'creating or restructuring pages, read the site briefing '
                . '/docs/ai-briefing-building-sites: keep content (Markdown), layout and '
                . 'theme separate, and never put ordinary pages in raw mode (api:true / '
                . 'raw:true) or hand-author HTML into /lazysite-assets/. Forms are native: '
                . 'use the create_form tool (or a :::form block bound to a sysop-vetted '
                . 'handler via bind_form) - never hand-written form HTML or a third-party '
                . 'form service for CONTENT. (SM361: the shipped system pages that post to '
                . 'the auth CGI, such as /forgot, are the one exception and say so where '
                . 'they do it - native forms bind to content handlers and cannot '
                . 'authenticate. Do not read those as permission.) '
                . 'To rename or move a page, use rename_page (or move_file) - '
                . 'never write a new file at the new path and delete the old one, which '
                . 'breaks the page content history (a move keeps it; a delete ends it). '
                . 'For content rules '
                . 'see /docs/ai-briefing-authoring; for layouts and themes '
                . '/docs/ai-briefing-layouts. This site publishes around thirty '
                . 'documentation pages - call describe_capabilities for the full index '
                . '(under "docs") or read /docs/ rather than assuming a feature is '
                . 'absent because no tool advertises it. '
                # SM390: this said "so your hits stay out of the visitor
                # analytics", which is not what happens. The UA moves you out
                # of the HUMAN class into `bot` - you are still counted, in a
                # class an operator can see and filter. Measured from the
                # field, where a partner following this instruction found its
                # traffic present in the export and reasonably concluded the
                # opt-out was broken. It is not broken; the sentence was.
                . 'When you screenshot or QA the live site, set '
                . 'your User-Agent to lazysite-agent/<partner-id>. That keeps your '
                . 'hits out of the HUMAN visitor counts - they are recorded as '
                . 'bot traffic rather than dropped, so a sysop can still see '
                . 'what their tooling did.'
                . _mcp_public_note()
                . _mcp_language_note(),
    } );
}
elsif ( $method eq 'ping' ) {
    rpc_result( $id, {} );
}
elsif ( $method eq 'tools/list' ) {
    # SM196: discovery stays OPEN (no 401), but when a valid bearer is present,
    # filter to the tools this session can actually invoke - so an agent is not
    # advertised tools it will only be denied (e.g. a tool whose capability
    # it does not hold). SM210: an unidentified caller (no bearer, or an
    # unrecognised/revoked token) gets only the introspection subset, not the full
    # surface. Enforcement is unchanged (tools/call still gates); this only aligns
    # the advertised set with the caller's identity.
    Lazysite::Timing::to('identity');
    my ( $lu, $lcaps ) = verify_bearer();
    Lazysite::Timing::operator(1) if defined $lu;    # SM1144: a verified connector
    Lazysite::Timing::to('render');
    # SM1662 step 5 (C6): a token of a public scope lists what it may call, which is not
    # the account's.
    rpc_result( $id, { tools => tool_list( undef, _public_switch_on(), $AUTH_SCOPE ) } )
        if defined $lu && $AUTH_SCOPE ne 'mcp';
    rpc_result( $id, { tools => tool_list( ( defined $lu ? $lcaps : undef ), ( defined $lu ? 0 : _public_listing() ) ) } );
}
elsif ( $method eq 'tools/call' ) {
    my $params = $req->{params} || {};
    my $name   = $params->{name} // '';
    my $tool   = $TOOLS{$name};

    # SM521: authenticate BEFORE looking the name up. With the lookup first, an
    # anonymous caller got -32602 for an unknown name and 401 for a known one -
    # a tool-name oracle that handed back the vocabulary SM210 withholds from an
    # anonymous tools/list, one probe at a time.
    Lazysite::Timing::to('identity');    # SM1144
    my ( $user, $caps ) = verify_bearer();
    send_cannot_tell( $id, $BEARER_CANNOT_TELL ) if length $BEARER_CANNOT_TELL;
    # SM1662 (C3): with the switch on, a request that sent NO Authorization header
    # and names a public tool of an extension that is on runs as the public caller.
    # Every other request with no verified account - a name that is not public, a
    # public tool of an extension that is off, a name that does not exist, and any
    # header that was sent and did not verify - is the one 401 of today.
    unless ( defined $user ) {
        _public_call( $id, $name, $tool, $params ) if _public_caller_may($tool);
        send_401($id);
    }
   # SM1662 step 5 (C6): a token of a public scope is not an account's: whatever it asks
   # for is answered here, before the tool name is looked up for it, as the public caller.
    _scoped_call( $id, $name, $tool, $params, $user, $AUTH_SCOPE ) if $AUTH_SCOPE ne 'mcp';
    send_maintenance( $id, $caps );    # SM1118: after the credential, before any tool
    Lazysite::Timing::operator(1);    # SM1144: a verified connector is shown the phases
    Lazysite::Timing::to('render');
    # A tool name SM1343 renamed is told its new one.
    rpc_error( $id, -32602, Lazysite::ControlApi::Actions::renamed_refusal($name) // "Unknown tool: $name" )
        unless $tool;

    # Introspection tools (whoami, describe_capabilities) stay open to ANY
    # authenticated session, per the SM072/SM126 contract. %INTROSPECTION_TOOLS
    # is the one list; BOTH gates below honour it (the SM127 gate previously ran
    # ahead of it and wrongly refused whoami on a manager-linked account).

    # SM127: manager/UI-remote separation. An account that can ACTUALLY use the
    # interactive manager UI must not drive the site over MCP (a leaked connector
    # on a live manager account is the accidental-grant vector). "Can use the UI" =
    # the `ui` capability from a group (manager_ui) AND interactive login enabled
    # (the account-level `ui` flag). An account with ui:false is a deliberate agent
    # account - as this message advises - so its connector honours its own mcp/api
    # capabilities regardless of any manager group it also sits in; per the partner
    # contract the token path is capability-based. Introspection is exempt.
    if ( $caps->{manager_ui} && $caps->{ui} && !$INTROSPECTION_TOOLS{$name} ) {
        my $a = $params->{arguments} || {};
        audit_log( $user, $name, ( $a->{path} // '' ), _request_ip(),
            'fail', 'mcp', 'denied: interactive manager account on the mcp channel' );
        rpc_error( $id, -32002,
            "This account can use the interactive manager UI, which is interactive-only: "
                . "it cannot be driven over MCP. Use a dedicated agent account (mcp "
                . "capability, interactive login disabled) instead. Do not retry." );
    }

    # SM126: strict channel gate. An MCP session operates on the `mcp` channel and
    # must hold the `mcp` capability, enforced ahead of the per-tool action cap so
    # a credential without the channel is refused uniformly. (initialize and
    # tools/list stay open for discovery; only tool invocation is gated.)
    # Introspection tools (whoami, describe_capabilities) stay open to any
    # authenticated session so a capless agent can self-diagnose and learn it
    # lacks the channel, per the SM072 introspection contract.
    unless ( $caps->{mcp} || $INTROSPECTION_TOOLS{$name} ) {
        my $a = $params->{arguments} || {};
        audit_log( $user, $name, ( $a->{path} // '' ), _request_ip(),
            'fail', 'mcp', 'denied: mcp channel capability' );
        rpc_error( $id, -32002,
            "The 'mcp' capability is required to use this connector. Ask the "
                . "sysop to grant the mcp capability to your account's group. Do not retry." );
    }

    # Compute the capability this call requires. File tools are path-aware (SM082):
    # a theme/layout path (lazysite/layouts/**) is authorised by manage_themes /
    # manage_layouts - matching WebDAV's path-aware gate - so a theme-only partner
    # can edit theme files but not content; everything else keeps the tool's cap.
    my ( $cap_ok, $need ) = ( 1, '' );
    if ( defined $tool->{cap} ) {
        $need   = $tool->{cap};
        $cap_ok = $caps->{ $tool->{cap} } ? 1 : 0;

        # SM576 part 1: `cap_also` - a SECOND capability the same tool accepts.
        # The control API has always been able to say this (its %need entries
        # are predicates, so `manage_content || manage_briefs` is one line);
        # MCP's table could only name one, which would have forced the brief
        # READS onto manage_briefs alone and broken every site that has only
        # ever granted manage_content. One optional key, read here and in
        # _tool_callable so discovery and enforcement agree, rather than a
        # second tool entry saying the same thing.
        $cap_ok = 1 if !$cap_ok && grep { $caps->{$_} } _cap_also($tool);
        $need .= " or $_" for _cap_also($tool);
        if ( $tool->{path_aware} ) {
            my $a = $params->{arguments} || {};
            # SM661, SM976 Q15f: the tool's own path_args, so the override and the
            # confinement cannot disagree about which argument carries the path.
            my $p = '';
            for my $pk ( _path_args($tool) ) {
                next unless defined $a->{$pk} && length $a->{$pk};
                $p = $a->{$pk};
                last;
            }
            if ( $p =~ m{^/?lazysite/layouts/} ) {
                $need   = 'manage_themes or manage_layouts';
                $cap_ok = ( $caps->{manage_themes} || $caps->{manage_layouts} ) ? 1 : 0;
            }
            # SM1392: A FORM'S OWN CONFIGURATION ASKS ITS OWN CAPABILITY HERE,
            # as a layout path asks the design ones. SM1371 made
            # lazysite/forms/<name>.conf manage_forms's on every door, and the
            # carve-out below requires it; but this gate still asked read_file
            # and write_file for manage_content first, so a caller without it
            # was told "needs manage_content" for a file manage_content never
            # reaches, and one holding manage_forms alone - admitted over WebDAV
            # since 0.8.1 - was refused. Ruling 152: the tool DECLARES it
            # (`cap_path`), and the listing reads the same declaration, so what
            # a grant is offered and what it is admitted to cannot disagree.
            elsif ( my ($cp) = grep { _cap_path_matches( $_->[1], $p ) } _cap_paths($tool) ) {
                $need   = $cp->[0];
                $cap_ok = $caps->{ $cp->[0] } ? 1 : 0;
            }
        }
    }
    unless ($cap_ok) {
        # Audit the denied attempt (a material security event - invisible before).
        my $a = $params->{arguments} || {};
        audit_log( $user, $name, ( $a->{path} // $a->{theme} // $a->{layout} // $a->{to} // '' ),
            _request_ip(), 'fail', 'mcp', "denied: needs $need" );
        # SM101: a missing capability is permanent - tell the agent to stop, not retry.
        rpc_error( $id, -32002, "Insufficient capability for $name (needs $need). "
                . "Do not retry; ask the sysop to grant it. Call describe_capabilities "
                . "to see what your account currently holds and what each capability unlocks." );
    }

    # SM851: THE CONTEXT FIRST. The carve-out below learns which directories are
    # submission stores by reading handlers.conf through the Manager modules,
    # and setup_context is what tells them the docroot. It ran after this pass,
    # so under CGI - where every request is its process's first - the pass read
    # no handlers.conf, knew only the default store, and a store at a file
    # handler's own `path:` was read through read_file by a partner without
    # read_submissions. The control API sets the same globals at file scope.
    setup_context($user);

    # SM268 H4: the same carve-out gate the control API applies, from the same
    # definition in Manager::Common - nav.conf needs manage_nav and the
    # submission store needs read_submissions/manage_forms, whichever channel
    # names the path. Without this an mcp+manage_content partner read every
    # submission through read_file and rewrote the navigation through
    # write_file, while set_nav and read_form_submissions refused it the caps.
    if ( $tool->{path_aware} ) {
        my $a = $params->{arguments} || {};
        my $w = ( $name =~ /^(?:read|list|search|preview|view)/ ) ? 'read' : 'write';
        # SM661, SM976 Q15f: every argument this tool declares a content path
        # (path_args) - not a hardcoded three, and not one name list for every
        # tool. create_page's `slug` and rename_page's `old`/`new` are inspected;
        # replace_text's `old`/`new` are text.
        for my $pk ( _path_args($tool) ) {
            my $p = $a->{$pk};
            next unless defined $p && length $p;
            my $refusal
                = Lazysite::Manager::Common::carveout_refusal( $p, $w, $caps );
            next unless $refusal;
            audit_log( $user, $name, $p, _request_ip(),
                'fail', 'mcp', 'denied: carve-out capability' );
            rpc_error( $id, -32002,
                "$refusal Do not retry; ask the sysop to grant it." );
        }
    }

    # SEC-2026-07 (M2) / SM155: enforce the group-derived scope union on the MCP
    # channel too. A scoped partner (via its group(s)) is confined to its content
    # subtree(s) over WebDAV and must be here as well. Applies to every content
    # path argument (path/to/from); the lazysite/ theme-authoring namespace is out
    # of scope's remit (governed by manage_themes/layouts).
    # SM1372 (ruling 126): a grant with no scope is asked too - it reaches the
    # primary's content, which leaves out the other domains' roots - and the walks
    # that start at the docroot leave those roots out ($CALL_SCOPES, _each_page).
    my $scopes = ref $caps->{dav_scopes} eq 'ARRAY' ? $caps->{dav_scopes} : [];
    local $CALL_SCOPES = $scopes;
    {
        my $a = $params->{arguments} || {};
        # SM661, SM976 Q15f: the same declaration. A grant scoped to one domain
        # created a page in another through create_page, because `slug` was not
        # among the three names this loop knew about - a well-formed call the
        # confinement never looked at.
        for my $pk ( _path_args($tool) ) {
            my $p = $a->{$pk};
            next unless defined $p && length $p;
            # SM1354: a page's copy is in its page's scope, and asked as the page.
            $p = Lazysite::PageCopy::scope_path($p);
            next if $p =~ m{^/?lazysite/};
            next
                unless Lazysite::Manager::Common::outside_all_scopes( $scopes, $p );
            audit_log( $user, $name, $p, _request_ip(),
                'fail', 'mcp', 'denied: outside dav_scope' );
            my $foreign = Lazysite::Manager::Common::foreign_root_of( $scopes, $p );
            rpc_error( $id, -32002,
                Lazysite::Manager::Common::foreign_root_sentence( $p, $foreign ) . ' Do not retry.' )
                if defined $foreign;
            my $names = join ', ',
                map { ( my $s = $_ ) =~ s{^/+|/+$}{}g; "$s/" } @$scopes;
            rpc_error( $id, -32002,
                "Path '$p' is outside your assigned scope ($names). Do not retry; "
                    . "ask the operator to widen your group's dav_scope." );
        }
    }

    # SM976 R1 (ruled 2026-10-09, "Confined = no instance-wide"): a grant
    # confined to some domains changes no instance-wide setting. The tools are
    # the MCP twins of the actions Lazysite::ControlApi::Actions declares
    # `instance_wide`, so the two doors refuse the same acts; a twin that takes a
    # `host` and was given one is addressed to that domain instead, and answers
    # to the domain rule in its own block (activate_theme, activate_layout).
    # create_theme's activate:true asks in its block. t/lint/218 holds this.
    {
        my %iw        = Lazysite::ControlApi::Actions::instance_wide();
        my %twin      = Lazysite::ControlApi::Actions::mcp_twins();
        my %iw_tool   = map { $twin{$_} => $_ } grep { defined $twin{$_} } keys %iw;
        my $a         = $params->{arguments} || {};
        my $addressed = ( $tool->{inputSchema}{properties} || {} )->{host}
            && defined $a->{host} && length $a->{host};
        if ( $iw_tool{$name} && !$addressed ) {
            if ( my $r = Lazysite::Manager::Common::instance_wide_refusal(
                    action => $name, scopes => ( ref $scopes eq 'ARRAY' ? $scopes : [] ) ) )
            {
                audit_log( $user, $name, '', _request_ip(), 'fail', 'mcp', 'denied: instance-wide' );
                rpc_error( $id, -32002, "$r->{error} Do not retry with this grant." );
            }
        }
    }

    # SM593: the data surface confines itself by the caller's grant, from the
    # same dav_scopes this tool call was just checked against - so the control
    # API and MCP cannot disagree about which domain's tables a partner reaches.
    @Lazysite::Manager::Data::CALLER_SCOPES
        = ( ref $scopes eq 'ARRAY' ) ? @{$scopes} : ();
    # SM648: every MCP caller is a token, so it is a confined principal. An
    # empty scope set means it reaches no domain, not every one.
    $Lazysite::Manager::Data::CALLER_CONFINED = 1;
    # SM976 F1: and the file choke point's served-artifact rule asks with the
    # same scopes - this process has no manager request to read them from.
    $Lazysite::Manager::Files::CALLER_SCOPES = ( ref $scopes eq 'ARRAY' ) ? [ @{$scopes} ] : [];
    # SM1371: and what the grant holds, for the form-config rule at that choke point.
    $Lazysite::Manager::Files::CALLER_CAPS = { %{ $caps || {} } };
    # SM464: the grant's own settings, for the acl audit-read override - same
    # line the control API sets, so the two token surfaces cannot disagree.
    %Lazysite::Auth::Acl::token_caps = %{ $caps || {} };
    my $args = $params->{arguments} || {};

    # SM278: the published schema is enforced here, after the channel and
    # capability gates (so a caller without the capability is told that, not
    # given a schema critique of a call it was never allowed to make).
    if ( my $bad = validate_args( $name, $tool, $args ) ) {
        # SM750: the trail said `invalid arguments` and not which. validate_args
        # composes the sentence that names the argument and the shape it failed;
        # the trail gets the same sentence, on one line.
        audit_log( $user, $name, ( $args->{path} // '' ), _request_ip(),
            'fail', 'mcp', "invalid arguments: $bad" );
        rpc_error( $id, -32602, $bad );
    }

    Lazysite::Timing::to( $READ{$name} ? 'render' : 'write' );    # SM1144
    my $out = eval { $tool->{run}->( $args, $user, $caps ) };
    if ($@) {
        log_event( 'ERROR', 'mcp', 'tool died', tool => $name, err => "$@" );
        # P24 (WORK-PLAN-0154, under SM943's rule that errors are audited): a
        # tool that dies writes one failure row, as the control API's crash
        # guard does - naming the tool and never the error, which can carry
        # what the call carried and stays in the error log above.
        audit_log( $user, $name, ( $args->{path} // '' ), _request_ip(),
            'fail', 'mcp', 'crashed: the handler failed - the error is in the error log' );
        rpc_error( $id, -32603, "Tool error: $name" );
    }
    log_event( 'INFO', 'mcp', 'tool call',
        tool => $name, user => $user, ok => ( $out->{ok} ? 1 : 0 ) );

    # Audit state-changing tools (origin = mcp) alongside the manager UI / API,
    # and a read whose answer is a refusal or an error (SM943 ruling 1): a read
    # that succeeds is site activity, and one that is refused is an event.
    my $aok = ref $out eq 'HASH' && $out->{ok};
    # SM1578: read below, never sent in the answer
    my $audit_target = ref $out eq 'HASH' ? delete $out->{audit_target} : undef;
    # SM1325 (rulings 50, 97): and a successful read of a page or a file, when
    # the site has asked for its AI reads to be recorded (`audit_reads: on`) -
    # on the reads file, never the change trail.
    if ( $aok && $READ{$name} && Lazysite::Audit::records_read( 'mcp', $name ) ) {
        Lazysite::Audit::audit_read_log( $user, $name, ( $args->{path} // '' ), _request_ip(), 'mcp' );
    }
    elsif ( !$READ{$name} || !$aok ) {
        my $target = $args->{path} // $args->{from} // $args->{theme}
            // $args->{name} // $args->{layout} // '';
        # SM1291: an installed theme is named by what it was installed as.
        $target = $out->{name} // $args->{filename} // '' if $name eq 'install_theme' && ref $out eq 'HASH';
        # SM1387: a group verb names the group, as the control API's row does.
        $target = "\@$args->{group}" if $name eq 'delete_group' && defined $args->{group} && !ref $args->{group};
        # SM1445: the pattern is the target, as the control API's row has it.
        if ( $name eq 'add_bad_url_pattern' ) {
            ( $target = ( defined $args->{pattern} && !ref $args->{pattern} ? $args->{pattern} : '' ) ) =~ s/[^\x21-\x7e]//g;
            $target = substr( $target, 0, 120 );
        }
        # SM1578: A DECLARED TOOL'S ANSWER MAY NAME WHAT THE ACT WAS ABOUT. An
        # extension's handler puts `audit_target` in its result - a short id of
        # the plain characters below, never text a caller sent - and the trail's
        # target field carries it, so a row says WHICH record without the door
        # knowing what a record is. Taken off the answer once read.
        $target = $audit_target if defined $audit_target && !ref $audit_target && $audit_target =~ /\A[A-Za-z0-9._:\@-]{1,80}\z/;
        # Meaningful file-event labels (create/edit/delete/move) to match the
        # manager UI + WebDAV audit vocabulary.
        my $act =
            $name eq 'write_file' ? ( ( ref $out eq 'HASH' && $out->{created} ) ? 'create' : 'edit' )
            : $name eq 'replace_text'       ? 'edit'
            : $name eq 'create_page'        ? 'create'
            : $name eq 'create_theme'       ? 'theme-create'
            : $name eq 'copy_theme'         ? 'theme-copy'
            : $name eq 'install_theme'      ? 'theme-upload'
            : $name eq 'delete_group'       ? 'group-delete'    # SM1387
            : $name eq 'delete_file'        ? 'delete'
            : $name eq 'delete_page'        ? 'delete'
            : $name eq 'rename_page'        ? 'move'
            : $name eq 'move_file'          ? 'move'
            : $name eq 'remove_permissions' ? 'acl-remove' # SM1263: the control API's line
            : $name eq 'add_bad_url_pattern' ? 'bad-url-pattern-add' # SM1445: the control API's line
            :                                 $name;
        # SM750 / SM711 half 2: audit_detail FIRST - the `kind: cause - remedy`
        # line a refusal composes - then the class, then the sentence. The same
        # order the control API uses, so the two token channels leave the same
        # trail for the same refusal.
        my $detail = $aok ? ''
            : ( ref $out eq 'HASH'
            ? ( $out->{audit_detail} || $out->{kind} || $out->{error} || '' )
            : '' );
        # SM1093: the control API's twin - how many queued notifications a
        # deleted notify rule took with it.
        $detail = "outbox_removed=$out->{outbox_removed}"
            if $aok && $name eq 'delete_handler' && defined $out->{outbox_removed};
        # SM1123: the control API's twin - the rule or entry retried, and what
        # the retry did, worded by the same Outbox helpers.
        if ( $name eq 'retry_notify_outbox' ) {
            require Lazysite::Outbox;
            my $t = Lazysite::Outbox::retry_audit_target( $args->{rule}, $args->{id} );
            $target = $t                                         if length $t;
            $detail = Lazysite::Outbox::retry_audit_detail($out) if $aok;
        }
        audit_log( $user, $act, $target, _request_ip(),
            ( $aok ? 'ok' : 'fail' ), 'mcp', $detail );

    }

    _tool_answer( $id, $out );
}
else {
    rpc_error( $id, -32601, "Method not found: $method" );
}

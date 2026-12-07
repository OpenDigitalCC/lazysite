#!/usr/bin/perl
# n879 (SM1497): THE WIRE IS HELD. The manager API (cookie and token) and MCP answer
# a representative set of calls - whoami, a listing, a read, a form list, the
# configuration, refused calls of every kind - with exactly the same bytes whether
#   A. the account's settings come from the users tool and JSON is JSON::PP
#      (what every call did before n879),
#   B. they are read in-process and JSON is the default backend (the new path), or
#   C. they are read in-process and JSON is JSON::PP.
# Keys are sorted (LAZYSITE_JSON_CANONICAL) so the bytes can be compared; the
# docroot path and clock values are masked. A second pass is the one compared, so
# the store has been healed and stamped by the first (the in-process read answers
# only then, t/unit/users/549).
#
# Also held: with the store settled, the in-process path starts fewer programs
# (strace, when it is installed).
#
# Sabotage: add `ok => 0` to the in-process settings answer in
# Common::_users_api_in_process, or drop `local ...ADDRESS_RULES = 0`, and the
# cookie cases differ; make Json::encode_json skip the whole-number-float check
# and a case carrying one differs.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib", "$FindBin::Bin/../../lib";
use TestHelper     qw(repo_root run_child);
use ManagerSession ();
use JSON::PP       qw(encode_json);
use MIME::Base64   qw(encode_base64);

my $root = repo_root();
my $s    = ManagerSession::new_site( root => $root, conf => "site_name: Wire\ncontrol_api_enabled: true\nmcp_enabled: true\n" );
my $d    = $s->docroot;
$s->users( 'setup-sysop', 'pw123456789-long-enough', '--user', 'ops', '--group', 'sysops' );
$s->add_user('ed');
$s->users( 'group-add', 'ed', 'editors' );
$s->users( 'group-set', 'editors', $_, 'on' ) for qw(ui manage_content manage_nav manage_forms);
$s->add_user('bot');
$s->users( 'group-add', 'bot', 'bots' );
$s->users( 'group-set', 'bots', $_, 'on' ) for qw(api mcp manage_content analytics manage_forms);
my ($tok) = $s->users( 'token', 'bot' ) =~ /(lzs_\S+)/;
ok( $tok, 'a token for the control-API and MCP cases' ) or TestHelper::cannot_run('no token');
{
    open my $p, '>', "$d/index.md" or die;
    print {$p} "---\ntitle: Home\n---\nHello wire.\n";
    close $p;
    open $p, '>', "$d/about.md" or die;
    print {$p} "---\ntitle: About\n---\nAbout us, with caf\xc3\xa9 and \xe2\x82\xac.\n";
    close $p;
}

sub run_api {
    my (%o) = @_;
    my $json = defined $o{body} ? encode_json( $o{body} ) : '';
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_AUTHORIZATION LAZYSITE_AUTH_TOKEN HTTP_X_REMOTE_USER LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_X_CSRF_TOKEN LAZYSITE_USERS_TOOL)};
    @ENV{qw(DOCUMENT_ROOT QUERY_STRING REQUEST_METHOD CONTENT_LENGTH)} = ( $d, $o{query}, ( defined $o{body} ? 'POST' : 'GET' ), length $json );
    $ENV{LAZYSITE_USERS_TOOL} = $s->{users} if $o{tool};
    $ENV{LAZYSITE_JSON_PP} = 1 if $o{pp};
    $ENV{LAZYSITE_JSON_CANONICAL} = 1;
    if ( defined $o{user} ) {
        @ENV{qw(HTTP_X_REMOTE_USER LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_X_CSRF_TOKEN)} =
            ( $o{user}, 1, $s->cookie_for( $o{user} ), $s->csrf_for( $o{user} ) );
    }
    $ENV{HTTP_AUTHORIZATION} = 'Basic ' . encode_base64( "bot:$tok", '' ) if $o{token};
    return run_child( [ $^X, "$root/lazysite-manager-api.pl" ], stdin => $json, stderr => 'discard' )->{out};
}

sub run_mcp {
    my (%o) = @_;
    my $json = encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/call',
            params => { name => $o{tool_name}, arguments => ( $o{args} || {} ) } } );
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_AUTHORIZATION LAZYSITE_AUTH_TOKEN HTTP_X_REMOTE_USER LAZYSITE_AUTH_TRUSTED HTTP_COOKIE LAZYSITE_USERS_TOOL)};
    @ENV{qw(DOCUMENT_ROOT REQUEST_METHOD CONTENT_LENGTH CONTENT_TYPE HTTP_AUTHORIZATION)} =
        ( $d, 'POST', length $json, 'application/json', "Bearer bot:$tok" );
    $ENV{LAZYSITE_USERS_TOOL} = $s->{users} if $o{tool};
    $ENV{LAZYSITE_JSON_PP} = 1 if $o{pp};
    $ENV{LAZYSITE_JSON_CANONICAL} = 1;
    return run_child( [ $^X, "$root/lazysite-mcp.pl" ], stdin => $json, stderr => 'discard' )->{out};
}

my @cases = (
    [ 'cookie ops whoami',         sub { run_api( @_, user => 'ops', query => 'action=whoami' ) } ],
    [ 'cookie ed whoami',          sub { run_api( @_, user => 'ed', query => 'action=whoami' ) } ],
    [ 'cookie ops list',           sub { run_api( @_, user => 'ops', query => 'action=list&path=/' ) } ],
    [ 'cookie ops pages',          sub { run_api( @_, user => 'ops', query => 'action=pages' ) } ],
    [ 'cookie ed read',            sub { run_api( @_, user => 'ed', query => 'action=read&path=/about.md' ) } ],
    [ 'cookie ops form-list',      sub { run_api( @_, user => 'ops', query => 'action=form-list' ) } ],
    [ 'cookie ops config-read',    sub { run_api( @_, user => 'ops', query => 'action=config-read' ) } ],
    [ 'cookie ed config-read (refused)', sub { run_api( @_, user => 'ed', query => 'action=config-read' ) } ],
    [ 'cookie ed users (refused)', sub { run_api( @_, user => 'ed', query => 'action=users' ) } ],
    [ 'cookie ed config-set (refused)', sub { run_api( @_, user => 'ed', query => 'action=config-set', body => { key => 'site_name', value => 'X' } ) } ],
    [ 'cookie ghost whoami (refused)', sub { run_api( @_, user => 'ghost', query => 'action=whoami' ) } ],
    [ 'cookie ops groups-list',    sub { run_api( @_, user => 'ops', query => 'action=groups-list' ) } ],
    [ 'cookie ops users',          sub { run_api( @_, user => 'ops', query => 'action=users' ) } ],
    [ 'cookie ops describe',       sub { run_api( @_, user => 'ops', query => 'action=describe-capabilities' ) } ],
    [ 'cookie ops unknown action', sub { run_api( @_, user => 'ops', query => 'action=no-such-thing' ) } ],
    [ 'anonymous whoami (refused)', sub { run_api( @_, query => 'action=whoami' ) } ],
    [ 'token bot whoami',          sub { run_api( @_, token => 1, query => 'action=whoami' ) } ],
    [ 'token bot config-read (refused)', sub { run_api( @_, token => 1, query => 'action=config-read' ) } ],
    [ 'token bot list (cookie-only)', sub { run_api( @_, token => 1, query => 'action=list&path=/' ) } ],
    [ 'mcp whoami',                sub { run_mcp( @_, tool_name => 'whoami' ) } ],
    [ 'mcp list_pages',            sub { run_mcp( @_, tool_name => 'list_pages' ) } ],
    [ 'mcp read_page',             sub { run_mcp( @_, tool_name => 'read_page', args => { path => '/about.md' } ) } ],
    [ 'mcp read_nav',              sub { run_mcp( @_, tool_name => 'read_nav' ) } ],
);

sub scrub {
    my ($t) = @_;
    $t = '' unless defined $t;
    $t =~ s/\Q$d\E/<DOCROOT>/g;
    ( my $base = $d ) =~ s{/[^/]+\z}{};
    $t =~ s/\Q$base\E/<BASE>/g;
    $t =~ s/\b1[6-9]\d{8}\b/<EPOCH>/g;
    $t =~ s/^Server-Timing: [^\n]*\n//mg;
    return $t;
}

my %mode = (
    A => [ tool => 1, pp => 1 ],
    B => [],
    C => [ pp => 1 ],
);
my %got;
for my $m ( sort keys %mode ) {
    for my $pass ( 1, 2 ) {
        for my $c (@cases) {
            my $out = scrub( $c->[1]->( @{ $mode{$m} } ) );
            $got{$m}{ $c->[0] } = $out if $pass == 2;
        }
    }
}
for my $c (@cases) {
    my $name = $c->[0];
    ok( length $got{A}{$name}, "$name: answered" );
    is( $got{B}{$name}, $got{A}{$name}, "$name: in-process, default JSON = through the tool, JSON::PP" );
    is( $got{C}{$name}, $got{A}{$name}, "$name: in-process, JSON::PP = through the tool, JSON::PP" );
}

# --- fewer programs started ------------------------------------------------------
SKIP: {
    my $strace = `command -v strace 2>/dev/null`;
    chomp $strace;
    skip 'strace is not installed', 2 unless $strace;
    my $count = sub {
        my ($tool) = @_;
        my $log = "$d/../strace.$$.log";
        local %ENV = %ENV;
        delete @ENV{qw(HTTP_AUTHORIZATION LAZYSITE_USERS_TOOL)};
        @ENV{qw(DOCUMENT_ROOT QUERY_STRING REQUEST_METHOD CONTENT_LENGTH HTTP_X_REMOTE_USER LAZYSITE_AUTH_TRUSTED)} = ( $d, 'action=whoami', 'GET', 0, 'ops', 1 );
        @ENV{qw(HTTP_COOKIE HTTP_X_CSRF_TOKEN)} = ( $s->cookie_for('ops'), $s->csrf_for('ops') );
        $ENV{LAZYSITE_USERS_TOOL} = $s->{users} if $tool;
        run_child( [ $strace, '-f', '-qq', '-s', '400', '-e', 'trace=execve', '-o', $log, $^X, "$root/lazysite-manager-api.pl" ], stderr => 'discard' );
        open my $f, '<', $log or return -1;
        my $n = () = grep { /execve\(.*lazysite-users\.pl/ } <$f>;
        close $f;
        unlink $log;
        return $n;
    };
    is( $count->(1), 1, 'through the tool, whoami starts the users tool once' );
    is( $count->(0), 0, 'in-process, whoami starts no users tool' );
}

done_testing;

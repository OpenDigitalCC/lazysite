#!/usr/bin/perl
# SM1662 step 5 (C6): A PUBLIC-SCOPE TOKEN IS GOOD AT THE MCP DOOR AND NOWHERE ELSE.
#
# A narrower token must not work anywhere as a full one. The programs that read an
# Authorization header are each run for real with the token of an account that holds every
# channel (api, webdav, mcp, manage_content), and a token of each scope:
#
#   lazysite-manager-api.pl  the control API (Basic, an lzs_ credential only)
#   lazysite-dav.pl          WebDAV (Basic, a user's credential)
#   lazysite-auth.pl         the sign-in CGI's token rotation (Basic, an lzs_ credential only)
#   lazysite-mcp.pl          the MCP door - the one program that takes an OAuth access token
#
# Every grep for the store's readers found one caller of validate_token's answer outside the
# OAuth CGI: the door. The others do not read the OAuth store at all, so a token of any scope
# is refused by them as no credential; what is held here is that the answer to a public-scope
# token is the answer to a bad credential, whole, and not a success, on each of them and
# in both of the ways a token is presented (Bearer, and Basic as user:token). At the door the
# account's own tools are refused to it (t/unit/mcp/1676 holds the rest), and
# Lazysite::Auth::OAuth::validate_token, the one function that turns a token into an
# account, answers nothing for it.
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(encode_json decode_json);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root site_tempdir grant_caps run_child);
use Lazysite::Auth::OAuth ();

my $root  = repo_root();
my $utool = "$root/tools/lazysite-users.pl";
my $mapi  = "$root/lazysite-manager-api.pl";
my $mcp   = "$root/lazysite-mcp.pl";
my $dav   = "$root/lazysite-dav.pl";
my $auth  = "$root/lazysite-auth.pl";

my $d = site_tempdir();
make_path( "$d/lazysite/auth", "$d/lazysite/logs", "$d/content" );
sub put {
    my ( $rel, $text ) = @_;
    open my $f, '>', "$d/$rel" or die "$rel: $!";
    print {$f} $text;
    close $f;
}
put( 'lazysite/lazysite.conf', "site_name: T\ncontrol_api_enabled: true\nmcp_enabled: true\nwebdav_enabled: true\noauth_enabled: true\n" );
put( 'lazysite/auth/.secret', ( 'sekret' x 6 ) . "\n" );
put( 'content/page.md', "---\ntitle: P\n---\nP.\n" );
$Lazysite::Auth::OAuth::LAZYSITE_DIR = "$d/lazysite";

sub uapi {
    my ($p) = @_;
    my $out = run_child( [ $^X, $utool, '--api', '--docroot', $d ], stdin => encode_json($p) )->{out};
    return eval { decode_json($out) } // { _raw => $out };
}

uapi( { action => 'add', username => 'full', password => 'x-long-enough-pw' } );
uapi( { action => 'settings-set', username => 'full', key => 'ui', value => 'off' } );
grant_caps( $d, 'full', qw(api webdav mcp manage_content write_content manage_nav manage_forms) );

sub program {
    my ( $script, %env ) = @_;
    my $body = delete $env{body};
    local %ENV = %ENV;
    $ENV{DOCUMENT_ROOT}       = $d;
    $ENV{LAZYSITE_USERS_TOOL} = $utool;
    $ENV{REQUEST_METHOD}      = 'GET';
    $ENV{REMOTE_ADDR}         = '127.0.0.1';
    $ENV{HTTP_HOST}           = 'site.example';
    $ENV{LAZYSITE_DAV_FAIL_DELAY} = 0;
    delete @ENV{qw(HTTP_AUTHORIZATION REDIRECT_HTTP_AUTHORIZATION HTTP_COOKIE HTTP_X_REMOTE_USER)};
    $ENV{CONTENT_LENGTH} = defined $body ? length $body : 0;
    $ENV{$_} = $env{$_} for keys %env;
    my $out = run_child( [ $^X, $script ], stdin => ( defined $body ? $body : '' ) )->{out};
    my ( $head, $b ) = $out =~ /\A(.*?)\r?\n\r?\n(.*)\z/s;
    $head //= $out;
    my ($status) = $head =~ /^Status:\s*(\d+)/m;
    my @h = sort grep { !/^Status:/ && !/^(?:Server-Timing|Date):/ } split /\r?\n/, $head;
    my $j = eval { decode_json( $b // '' ) };
    return { status => $status // 200, headers => \@h, body => ( ref $j ? $j : ( $b // '' ) ) };
}

# The ways a token is presented, for one program.
sub presentations {
    my ($token) = @_;
    return (
        bearer => "Bearer $token",
        basic  => 'Basic ' . encode_base64( "full:$token", '' ),
    );
}

my %TOKEN = (
    'public:read'  => ( Lazysite::Auth::OAuth::issue_token( 'full', 'public:read' ) )[0],
    'public:write' => ( Lazysite::Auth::OAuth::issue_token( 'full', 'public:write' ) )[0],
    'mcp'          => ( Lazysite::Auth::OAuth::issue_token( 'full', 'mcp' ) )[0],
);

my %CALL = (
    'lazysite-manager-api.pl (control API)' => sub { program( $mapi, QUERY_STRING => 'action=form-list', HTTP_AUTHORIZATION => $_[0] ) },
    'lazysite-manager-api.pl whoami'        => sub { program( $mapi, QUERY_STRING => 'action=whoami&extensions=0', HTTP_AUTHORIZATION => $_[0] ) },
    'lazysite-dav.pl GET'                   => sub { program( $dav, REQUEST_METHOD => 'GET', PATH_INFO => '/content/page.md', SCRIPT_NAME => '/dav', HTTP_AUTHORIZATION => $_[0] ) },
    'lazysite-dav.pl PROPFIND'              => sub { program( $dav, REQUEST_METHOD => 'PROPFIND', PATH_INFO => '/', SCRIPT_NAME => '/dav', HTTP_DEPTH => '0', HTTP_AUTHORIZATION => $_[0] ) },
    'lazysite-auth.pl rotate'               => sub { program( $auth, REQUEST_METHOD => 'POST', QUERY_STRING => 'action=rotate', HTTP_AUTHORIZATION => $_[0] ) },
);

for my $name ( sort keys %CALL ) {
    subtest "$name does not take a token of any scope as a credential" => sub {
        my $none = $CALL{$name}->(undef);
        ok( $none->{status} >= 400 || ( ref $none->{body} eq 'HASH' && !$none->{body}{ok} ), 'with no credential: refused' ) or diag explain $none;
        for my $scope (qw(public:read public:write)) {
            my %p = presentations( $TOKEN{$scope} );
            for my $how ( sort keys %p ) {
                my $r = $CALL{$name}->( $p{$how} );
                ok( $r->{status} >= 400 || ( ref $r->{body} eq 'HASH' && !$r->{body}{ok} ), "$scope as $how: not an answer a credential gets" )
                    or diag explain $r;
                unlike( encode_json( ref $r->{body} ? $r->{body} : { t => $r->{body} } ), qr/"user":"full"/, "$scope as $how: nothing of the account is in the answer" );
            }
        }
    };
}

subtest 'the door: a public token is refused the account\'s tools' => sub {
    my $call = sub {
        my ( $token, $name, $args ) = @_;
        my $body = encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/call', params => { name => $name, arguments => $args || {} } } );
        my $r = program( $mcp, REQUEST_METHOD => 'POST', body => $body, HTTP_AUTHORIZATION => "Bearer $token" );
        return $r->{body};
    };
    my $ok = $call->( $TOKEN{mcp}, 'list_files', { path => '/' } );
    ok( $ok->{result} && !$ok->{error}, 'an mcp token lists files (a real run)' ) or diag explain $ok;
    for my $scope (qw(public:read public:write)) {
        for my $tool (qw(list_files read_file write_file list_pages set_nav delete_file)) {
            my $r = $call->( $TOKEN{$scope}, $tool, { path => '/content/page.md', content => 'x' } );
            is( $r->{error}{data}{kind}, 'scope', "$scope: $tool is refused by scope" ) or diag explain $r;
            ok( !$r->{result}, 'with no result' );
        }
    }
    ok( -f "$d/content/page.md" && -s "$d/content/page.md" == length "---\ntitle: P\n---\nP.\n", 'and the page is as it was' );
};

subtest 'validate_token, the function that makes an account of a token, answers for mcp only' => sub {
    is( Lazysite::Auth::OAuth::validate_token( $TOKEN{mcp} ),            'full', 'mcp: the account' );
    is( Lazysite::Auth::OAuth::validate_token( $TOKEN{'public:read'} ),  undef,  'public:read: nothing' );
    is( Lazysite::Auth::OAuth::validate_token( $TOKEN{'public:write'} ), undef,  'public:write: nothing' );
    is( Lazysite::Auth::OAuth::token_status( $TOKEN{'public:read'} ), 'valid', 'while the token is still a known one (for the door\'s 401 wording)' );
};

done_testing();

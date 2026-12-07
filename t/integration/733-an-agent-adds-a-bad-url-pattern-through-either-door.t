#!/usr/bin/perl
# n851 (SM1445 R1): an agent holding manage_config adds ONE pattern to the site's own
# bad-URL list (`bad_url_extra`) over the control API (`bad-url-pattern-add`) or MCP
# (`add_bad_url_pattern`), without the manager UI. The grant is the existing manage_config -
# no new one - and a grant without it is refused. The Config page's rule applies to both
# doors: a pattern that would block the site's own pages or nearly every address is refused
# naming why, and nothing is written. Who added what is in the audit trail (the account,
# the pattern as the target, the door as the origin). The pattern is live: the guard counts
# it at once.
#
# Sabotage: remove the 'bad-url-pattern-add' branch in lazysite-manager-api.pl (or the tool
# from lazysite-mcp.pl) and the add subtests fail - the old code had neither, so every
# subtest here failed on it.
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

my @ALL = qw(api ui mcp manage_users manage_config manage_content manage_themes manage_layouts);

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t }

my $s = new_site( root => $root,
    conf => "control_api_enabled: true\nmcp_enabled: true\nbad_url_threshold: 1\n"
        . "extensions:\n  - extensions/bad-url-blocker.pl\n" );
my $d = $s->docroot;
spit( "$d/about.md", "---\ntitle: About\n---\nAbout\n" );
spit( "$d/index.md", "---\ntitle: Home\n---\nHome\n" );

$s->add_user('op');
$s->grant( 'op', 'g-op', [ 'ui', 'manage_users', 'manage_config' ], \@ALL );
my %CHAN = ( tkc => [ 'api', 'manage_config' ], mkc => [ 'mcp', 'manage_config' ], tkn => [ 'api', 'manage_content' ], mkn => [ 'mcp', 'manage_content' ] );
for my $u ( sort keys %CHAN ) {
    $s->add_user( $u, "pw-$u-0123456789" );
    $s->grant( $u, "g-$u", $CHAN{$u}, \@ALL );
}

sub uapi {
    my ($p) = @_;
    my $out = run_child( [ $^X, "$root/tools/lazysite-users.pl", '--api', '--docroot', $d ],
        stdin => encode_json($p), stderr => 'inherit' )->{out};
    return eval { decode_json($out) } // {};
}
my %tok = map { $_ => ( uapi( { action => 'token', username => $_ } )->{token} // '' ) } sort keys %CHAN;

sub api {
    my ( $who, $action, $body, $query ) = @_;
    $query //= "action=$action";
    my $json = defined $body ? encode_json($body) : undef;
    local %ENV = %ENV;
    delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED HTTP_COOKIE HTTP_X_CSRF_TOKEN LAZYSITE_USERS_TOOL)};
    $ENV{DOCUMENT_ROOT}      = $d;
    $ENV{HTTP_AUTHORIZATION} = 'Basic ' . encode_base64( "$who:$tok{$who}", '' );
    $ENV{QUERY_STRING}       = $query;
    $ENV{REQUEST_METHOD}     = defined $json ? 'POST'       : 'GET';
    $ENV{CONTENT_LENGTH}     = defined $json ? length $json : 0;
    my ( $out, $err ) = @{ run_child( [ $^X, "$root/lazysite-manager-api.pl" ], stdin => ( $json // '' ) ) }{qw(out err)};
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

sub conf_extra { return slurp("$d/lazysite/lazysite.conf") =~ /^bad_url_extra:\s*(.*?)\s*$/m ? $1 : '' }
sub audit      { return grep {/bad-url-pattern-add/} split /\n/, slurp("$d/lazysite/logs/audit.log") }

# --- the control API door -------------------------------------------------------------
subtest 'control API: a manage_config token adds a pattern' => sub {
    my $r = api( 'tkc', 'bad-url-pattern-add', { pattern => '/secret-scan' } );
    ok( $r->{ok} && $r->{added}, 'added' ) or diag explain $r;
    is_deeply( $r->{extra}, ['/secret-scan'], 'and the answer lists the site\'s patterns' );
    is( conf_extra(), '/secret-scan', 'lazysite.conf holds it' );
    my $q = api( 'tkc', 'bad-url-pattern-add', {}, 'action=bad-url-pattern-add&pattern=%2Fother-trap' );
    ok( $q->{ok} && $q->{added}, 'the query spelling works too' ) or diag explain $q;
    is( conf_extra(), '/secret-scan,/other-trap', 'one line, both patterns' );
    my $again = api( 'tkc', 'bad-url-pattern-add', { pattern => '/secret-scan' } );
    ok( $again->{ok} && !$again->{added}, 'adding it again is not an error and adds nothing' );
};

subtest 'control API: the Config page\'s rule refuses what would block the site' => sub {
    my $before = slurp("$d/lazysite/lazysite.conf");
    for my $p ( [ '/about', qr/would block the site's own address \/about/ ], [ '/', qr/too short or too plain/ ],
        [ 'ab', qr/too short/ ], [ '/a b/c', qr/holds a space/ ], [ '/x,/y', qr/one pattern at a time/ ] ) {
        my $r = api( 'tkc', 'bad-url-pattern-add', { pattern => $p->[0] } );
        ok( !$r->{ok}, "refused: $p->[0]" ) or diag explain $r;
        like( $r->{error} // '', $p->[1], '...and says why' );
    }
    my $missing = api( 'tkc', 'bad-url-pattern-add', {} );
    ok( !$missing->{ok} && ( $missing->{error} // '' ) =~ /pattern/, 'a missing pattern is named as missing' ) or diag explain $missing;
    is( slurp("$d/lazysite/lazysite.conf"), $before, 'nothing was written by any refusal' );
};

subtest 'control API: no manage_config, no add' => sub {
    my $r = api( 'tkn', 'bad-url-pattern-add', { pattern => '/nope-trap' } );
    ok( !$r->{ok}, 'a content-only token is refused' ) or diag explain $r;
    unlike( conf_extra(), qr/nope-trap/, 'and nothing was written' );
};

# --- the MCP door ---------------------------------------------------------------------
subtest 'MCP: a manage_config grant adds a pattern' => sub {
    my $r = mcp( 'mkc', 'add_bad_url_pattern', { pattern => '/mcp-trap' } );
    ok( $r->{ok} && $r->{added}, 'added' ) or diag explain $r;
    like( conf_extra(), qr/(?:^|,)\/mcp-trap(?:,|$)/, 'in lazysite.conf' );
    my $bad = mcp( 'mkc', 'add_bad_url_pattern', { pattern => '/about' } );
    ok( !$bad->{ok}, 'the same refusal as the control API' );
    like( $bad->{error} // '', qr/'pattern' is refused: '\/about' would block the site's own address \/about/, '...with the same words' );
    my $nope = mcp( 'mkn', 'add_bad_url_pattern', { pattern => '/mcp-nope' } );
    ok( !$nope->{ok}, 'a content-only grant is refused' ) or diag explain $nope;
    unlike( conf_extra(), qr/mcp-nope/, 'and nothing was written' );
};

# --- the pattern is live ----------------------------------------------------------------
subtest 'the added pattern counts at once' => sub {
    my @lines = split /^/m, slurp("$d/lazysite/lazysite.conf");
    my $hit = Lazysite::BadUrl::guard( docroot => $d, ip => '203.0.113.50', path => '/blog/secret-scan.html', conf_lines => \@lines );
    ok( $hit, 'one request at threshold 1 blocks the address' );
    my $ok = Lazysite::BadUrl::guard( docroot => $d, ip => '203.0.113.51', path => '/about', conf_lines => \@lines );
    ok( !$ok, 'and the site\'s own page does not' );
};

# --- who added what ------------------------------------------------------------------------
subtest 'the audit trail names the account, the pattern and the door' => sub {
    my @rows = audit();
    ok( ( grep { /\| tkc \| bad-url-pattern-add \| \/secret-scan \| .* \| ok \| api/ } @rows ), 'the API add: account, action, pattern, origin' )
        or diag join "\n", @rows;
    ok( ( grep { /\| mkc \| bad-url-pattern-add \| \/mcp-trap \| .* \| ok \| mcp/ } @rows ), 'the MCP add: the same words, origin mcp' )
        or diag join "\n", @rows;
    ok( ( grep { /\| tkc \| bad-url-pattern-add \| \/about \| .* \| fail \| api/ } @rows ), 'a refusal is recorded too' )
        or diag join "\n", @rows;
    ok( ( grep { /\| mkc \| bad-url-pattern-add \| \/about \| .* \| fail \| mcp/ } @rows ), '...on both doors' );
};

# --- the Config page's own save asks the same rule ---------------------------------------
subtest 'the Config page save refuses the same patterns' => sub {
    my $before = conf_extra();
    my $r = $s->call( 'op', 'extension-save', body => { script => 'extensions/bad-url-blocker.pl', values => { bad_url_extra => '/about' } } );
    ok( !$r->{ok}, 'a pattern that is a page of the site is refused on the page too' ) or diag explain $r;
    like( $r->{error} // '', qr/bad_url_extra.*refused.*would block the site's own address \/about/, '...naming the key and the address' );
    is( conf_extra(), $before, 'nothing changed' );
    my $ok = $s->call( 'op', 'extension-save', body => { script => 'extensions/bad-url-blocker.pl', values => { bad_url_extra => '/secret-scan,/ui-trap' } } );
    ok( $ok->{ok}, 'a good list is saved' ) or diag explain $ok;
    is( conf_extra(), '/secret-scan,/ui-trap', 'as written' );
};

done_testing;

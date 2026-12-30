#!/usr/bin/perl
# SM1680 (sixth pass): a section rule is a prefix key (`upcoming/` draft, `private/` a read
# list). A page beneath it is refused to an excluded caller on every door, and a store write
# for another path leaves both prefix keys in acls.json as they were. The first version of
# the canonical key function dropped the trailing slash; this pins the doors.
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(decode_json encode_json);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper        qw(repo_root run_dav run_processor run_child);
use ManagerSession    qw(new_site);
use Lazysite::Private ();

my $root = repo_root();
my $s    = new_site( root => $root, conf => "control_api_enabled: true\nwebdav_enabled: true\nmcp_enabled: true\n" );
my $d    = $s->docroot;
my $priv = Lazysite::Private::private_root($d);
my @ALL  = qw(ui manage_content webdav api mcp);

sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>:raw', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<:raw', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }

for my $u (qw(ann bob)) {
    $s->add_user($u);
    $s->grant( $u, "g-$u", [qw(ui webdav manage_content api mcp)], \@ALL );
}

my $stub = "$d/users-stub.pl";
spit( $stub, join "\n",
    '#!/usr/bin/perl',
    'use strict; use warnings; use JSON::PP qw(encode_json);',
    'my $in = do { local $/; <STDIN> };',
    'print encode_json({ ok => 1, settings => { mcp => 1, manage_content => 1 } });',
    '' );
chmod 0755, $stub;

sub mcp_call {
    my ( $user, $tool, $args ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/call', params => { name => $tool, arguments => $args } } );
    local %ENV = %ENV;
    $ENV{DOCUMENT_ROOT}       = $d;
    $ENV{REQUEST_METHOD}      = 'POST';
    $ENV{CONTENT_LENGTH}      = length $body;
    $ENV{LAZYSITE_USERS_TOOL} = $stub;
    $ENV{HTTP_AUTHORIZATION}  = "Bearer $user:lzs_tok";
    my $resp = run_child( [ $^X, "$root/lazysite-mcp.pl" ], stdin => $body, stderr => 'inherit' )->{out};
    my ($jb) = $resp =~ /\r?\n\r?\n(.*)/s;
    my $r    = ( defined $jb && length $jb ) ? eval { decode_json($jb) } : undef;
    my $sc   = $r && $r->{result} ? $r->{result}{structuredContent} : undef;
    return { ok => ( $sc && $sc->{ok} && !( $r->{result}{isError} ) ) ? 1 : 0, raw => $resp };
}

sub dav {
    my ( $user, $method, $path, %o ) = @_;
    return run_dav( $d, $method, $path,
        HTTP_AUTHORIZATION => 'Basic ' . encode_base64( "$user:pw123456789-long-enough", '' ), %o );
}

# The draft section's pages live in the private store (a draft is staged there); the gated
# section's pages stay in the docroot.
spit( "$priv/upcoming/x.md",  "---\ntitle: U\n---\nSECRET-UPCOMING\n" );
spit( "$d/private/y.md",      "---\ntitle: P\n---\nSECRET-PRIVATE\n" );
spit( "$d/pub/other.txt",     "OTHER\n" );
my %prefix = (
    'upcoming/' => { owner => 'ann', read => ['ann'], write => ['ann'], draft => JSON::PP::true },
    'private/'  => { owner => 'ann', read => ['ann'], write => ['ann'] },
);
spit( "$d/lazysite/auth/acls.json", encode_json( {%prefix} ) );

my @PAGES = ( [ 'upcoming/x.md', 'SECRET-UPCOMING' ], [ 'private/y.md', 'SECRET-PRIVATE' ] );

for my $pg (@PAGES) {
    my ( $rel, $secret ) = @$pg;
    subtest "a page beneath a section rule: $rel" => sub {
        my $r = $s->call( 'ann', 'read', groups => 1, query => "action=read&path=$rel" );
        ok( $r->{ok}, 'manager: the owner reads' ) or diag( explain $r );
        $r = $s->call( 'bob', 'read', groups => 1, query => "action=read&path=$rel" );
        ok( !$r->{ok} && ( $r->{content} // '' ) !~ /\Q$secret\E/, 'control API read: the excluded caller is refused' ) or diag( explain $r );
        $r = $s->call( 'bob', 'save', groups => 1, query => "action=save&path=$rel", body => { content => "X\n" } );
        ok( !$r->{ok}, 'control API save: refused' ) or diag( explain $r );

        $r = mcp_call( 'ann', 'read_file', { path => $rel } );
        ok( $r->{ok}, 'MCP: the owner reads' ) or diag( $r->{raw} );
        $r = mcp_call( 'bob', 'read_file', { path => $rel } );
        ok( !$r->{ok} && $r->{raw} !~ /\Q$secret\E/, 'MCP read_file: the excluded caller is refused' ) or diag( $r->{raw} );
        $r = mcp_call( 'bob', 'write_file', { path => $rel, content => "X\n" } );
        ok( !$r->{ok}, 'MCP write_file: refused' ) or diag( $r->{raw} );

        my $dav = "/$rel";
        my $g = dav( 'bob', 'GET', $dav );
        ok( $g->{code} ne '200' && $g->{body} !~ /\Q$secret\E/, 'WebDAV GET: the excluded caller is refused' ) or diag( $g->{raw} );
        my $w = dav( 'bob', 'PUT', $dav, body => "X\n" );
        is( $w->{code}, 403, 'WebDAV PUT: refused' ) or diag( $w->{raw} );
        is( dav( 'ann', 'GET', $dav )->{code}, 200, 'WebDAV: the owner reads' );

        ( my $url = "/$rel" ) =~ s/\.md\z//;
        my $out = run_processor( $d, $url, HTTP_X_REMOTE_USER => undef, HTTP_X_REMOTE_GROUPS => undef,
            LAZYSITE_AUTH_TRUSTED => undef, HTTP_COOKIE => undef );
        my ($st) = $out =~ /^Status:\s*(\d+)/m;
        unlike( $out, qr/\Q$secret\E/, 'engine page read: the public does not get the page' );
        isnt( $st // 200, 200, 'with a refusal status' ) or diag($out);
    };
}

subtest 'protected-sections lists both sections' => sub {
    my $r = $s->call( 'ann', 'protected-sections', groups => 1, query => 'action=protected-sections' );
    ok( $r->{ok}, 'the action answers' ) or diag( explain $r );
    my %by = map { ( $_->{prefix} // $_->{path} // '' ) => $_ } @{ $r->{sections} || [] };
    ok( $by{'upcoming/'} && $by{'private/'}, 'upcoming/ and private/ are both listed' ) or diag( explain $r );
};

subtest 'a store write for another path keeps both prefix keys as they were' => sub {
    my $r = $s->call( 'ann', 'acl-set', groups => 1, query => 'action=acl-set',
        body => { path => 'pub/other.txt', read => 'ann', write => 'ann' } );
    ok( $r->{ok}, 'acl-set on another path is accepted' ) or diag( explain $r );
    my $m = eval { decode_json( slurp("$d/lazysite/auth/acls.json") ) } || {};
    is_deeply( [ sort keys %$m ], [ sort( 'pub/other.txt', 'private/', 'upcoming/' ) ], 'the three keys, the two prefixes with their slash' )
        or diag( join ',', keys %$m );
    ok( $m->{'upcoming/'}{draft}, 'the draft prefix rule is unchanged' );
    is_deeply( $m->{'private/'}{read}, ['ann'], 'the read list prefix rule is unchanged' );
    my $b = $s->call( 'bob', 'read', groups => 1, query => 'action=read&path=upcoming/x.md' );
    ok( !$b->{ok}, 'the section still gates after the write' );
};

done_testing;

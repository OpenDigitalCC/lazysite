#!/usr/bin/perl
# SM1680, the manager's doors (the control API, MCP's file tools) and the engine's
# own page lookup: a path spelt with a doubled slash or a `.` segment is the file
# the canonical spelling names, so the rule of that file governs it, and a file
# written under such a spelling lands where its rule puts it.
#
# The manager derives the key from the RESOLVED path and had left the tail past
# the nearest existing folder as the request spelt it, so a new file written to
# `pub//h.txt` carried the key `pub//h.txt`: no rule matched, and a held-back
# file was written public. Here the path is made canonical before the rule is
# looked up and before any file is touched (the DAV door refuses such a
# spelling as it refuses `..`; the manager's callers send `./x` and `a//b` often
# enough that it keeps them working, as the same file).
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(decode_json encode_json);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper        qw(repo_root env_passthrough run_child run_processor);
use ManagerSession    qw(new_site);
use Lazysite::Private ();

my $root = repo_root();
my $s    = new_site( root => $root, conf => "control_api_enabled: true\nmcp_enabled: true\n" );
my $d    = $s->docroot;
my $priv = Lazysite::Private::private_root($d);

sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }
sub where {
    my ($rel) = @_;
    return join '+', ( -e "$d/$rel" ? 'public' : () ), ( -e "$priv/$rel" ? 'private' : () );
}
sub acls { my $j = slurp("$d/lazysite/auth/acls.json"); return decode_json( $j || '{}' ) }
sub anon {
    my ($uri) = @_;
    my $out = run_processor( $d, $uri, HTTP_X_REMOTE_USER => undef,
        HTTP_X_REMOTE_GROUPS => undef, LAZYSITE_AUTH_TRUSTED => undef, HTTP_COOKIE => undef );
    my ($st) = $out =~ /^Status:\s*(\d+)/m;
    return ( $st // 200, $out );
}
my $T   = JSON::PP::true;
my @ALL = qw(ui manage_content webdav api mcp);
for my $u (qw(ann bob)) {
    $s->add_user($u);
    $s->grant( $u, "g-$u", [qw(ui manage_content api)], \@ALL );
}
$s->add_user('tester');

make_path("$d/pub");
spit( "$d/pub/bp.txt", "ORIGINAL\n" );
spit( "$d/pub/pg.md",  "---\ntitle: Pg\n---\nPAGE-SECRET\n" );
sub setrule {
    my ( $path, $who ) = @_;
    my $r = $s->call( 'ann', 'acl-set', groups => 1, query => "action=acl-set&path=$path",
        body => { draft => $T, read => $who, write => $who } );
    ok( $r->{ok}, "a draft rule on $path for $who" ) or diag( explain $r );
}
setrule( 'pub/bp.txt', 'ann' );
setrule( 'pub/pg.md',  'ann' );
setrule( 'pub/h.txt',  'ann' );
setrule( 'pub/m.txt',  'tester' );
setrule( 'pub/hm.txt', 'tester' );
is( where('pub/bp.txt'), 'private', 'the held-back file is in the store' );

# Put the fixture back between spellings, so one that gets through cannot make the next
# one fail (or pass) for it.
sub reset_files {
    unlink "$d/pub/$_", "$priv/pub/$_" for qw(bp.txt h.txt m.txt);
    spit( "$priv/pub/bp.txt", "ORIGINAL\n" );
    return;
}

my @spell = ( [ 'canonical', 'pub/%s' ], [ 'doubled slash', 'pub//%s' ], [ 'dot segment', 'pub/./%s' ], [ 'leading dot', './pub/%s' ],
    [ 'leading slashes', '//pub/%s' ] );

# --- the control API ----------------------------------------------------------------
subtest 'the control API: save and read under each spelling' => sub {
    my $c = $s->call( 'bob', 'read', groups => 1, query => 'action=read&path=pub/bp.txt' );
    ok( !$c->{ok}, 'canonical: the excluded caller cannot read it' );
    for my $sp (@spell) {
        my ( $label, $fmt ) = @$sp;
        my $path = sprintf $fmt, 'bp.txt';
        reset_files();
        my $w = $s->call( 'bob', 'save', groups => 1, query => "action=save&path=$path",
            body => { content => "OVERWRITE\n" } );
        ok( !$w->{ok}, "$label: the excluded caller's save is refused" ) or diag( explain $w );
        is( slurp("$priv/pub/bp.txt"), "ORIGINAL\n", "$label: the file is unchanged" );
        ok( !-e "$d/pub/bp.txt", "$label: and there is no public copy" );
        my $r = $s->call( 'bob', 'read', groups => 1, query => "action=read&path=$path" );
        ok( !$r->{ok} && ( $r->{content} // '' ) !~ /ORIGINAL/, "$label: the excluded caller cannot read it" ) or diag( explain $r );
    }
    for my $sp (@spell) {
        my ( $label, $fmt ) = @$sp;
        my $path = sprintf $fmt, 'h.txt';
        reset_files();
        my $w = $s->call( 'ann', 'save', groups => 1, query => "action=save&path=$path",
            body => { content => "STAGED\n" } );
        is( where('pub/h.txt'), 'private', "$label: a held-back file the permitted caller saves is in the store, not public" )
            or diag( explain $w );
        ok( !grep( { m{//|(?:\A|/)\.(?:/|\z)} } keys %{ acls() } ), "$label: no key with a doubled slash or dot segment was made" );
    }
};

subtest 'the control API: acl-set and acl-get key by the canonical path' => sub {
    my $r = $s->call( 'ann', 'acl-set', groups => 1, query => 'action=acl-set&path=pub//keyed.txt',
        body => { draft => $T, read => 'ann', write => 'ann' } );
    ok( $r->{ok}, 'a rule set under a doubled-slash spelling' ) or diag( explain $r );
    ok( exists acls()->{'pub/keyed.txt'}, 'is stored under the canonical key' );
    ok( !grep( { m{//} } keys %{ acls() } ), 'and under no other' );
    my $g = $s->call( 'ann', 'acl-get', groups => 1, query => 'action=acl-get&path=pub/./keyed.txt' );
    ok( $g->{ok} && $g->{acl} && $g->{acl}{draft}, 'and is found by a dot-segment spelling' ) or diag( explain $g );
};

# --- MCP -------------------------------------------------------------------------------
my $stub = "$d/../users-stub.pl";
spit( $stub, "#!/usr/bin/perl\nuse JSON::PP qw(encode_json);\n"
        . "print encode_json({ ok => 1, settings => { manage_content => 1, api => 1, mcp => 1 } });\n" );
chmod 0755, $stub;
sub mcp {
    my ( $tool, $args ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/call',
            params => { name => $tool, arguments => $args } } );
    local %ENV = ( env_passthrough(), DOCUMENT_ROOT => $d, REQUEST_METHOD => 'POST',
        CONTENT_LENGTH     => length $body, LAZYSITE_USERS_TOOL => $stub,
        HTTP_AUTHORIZATION => 'Bearer tester:lzs_tok' );
    my $resp = run_child( [ $^X, "$root/lazysite-mcp.pl" ], stdin => $body, stderr => 'inherit' )->{out};
    my ($jb) = $resp =~ /\r?\n\r?\n(.*)/s;
    my $j = eval { decode_json( $jb // '' ) } || {};
    return { ok => 0, error => $j->{error}{message} } if $j->{error};
    return $j->{result}{structuredContent} || {};
}
subtest 'MCP write_file and read_file under each spelling' => sub {
    for my $sp (@spell) {
        my ( $label, $fmt ) = @$sp;
        my $path = '/' . sprintf $fmt, 'bp.txt';
        reset_files();
        my $w = mcp( 'write_file', { path => $path, content => "OVERWRITE\n" } );
        ok( !$w->{ok}, "$label: the excluded caller's write_file is refused" ) or diag( explain $w );
        is( slurp("$priv/pub/bp.txt"), "ORIGINAL\n", "$label: the file is unchanged" );
        my $r = mcp( 'read_file', { path => $path } );
        ok( !$r->{ok} && ( $r->{content} // '' ) !~ /ORIGINAL/, "$label: and read_file does not return it" ) or diag( explain $r );
    }
    for my $sp (@spell) {
        my ( $label, $fmt ) = @$sp;
        my $path = '/' . sprintf $fmt, 'm.txt';
        reset_files();
        my $w = mcp( 'write_file', { path => $path, content => "STAGED\n" } );
        is( where('pub/m.txt'), 'private', "$label: a held-back file the permitted caller writes is in the store, not public" )
            or diag( explain $w );
    }
};

# --- the engine's own page lookup, for reads ---------------------------------------
subtest 'the engine does not serve a held-back page under another spelling' => sub {
    is( ( anon('/pub/pg') )[0], 404, 'canonical: 404 to the public' );
    for my $uri ( '/pub//pg', '/pub/./pg', '/./pub/pg', '//pub/pg', '/pub/pg/', '/pub//pg.md', '/pub/./pg.md' ) {
        my ( $st, $out ) = anon($uri);
        isnt( $st, 200, "$uri is not served to the public ($st)" );
        unlike( $out, qr/PAGE-SECRET/, "$uri carries no bytes" );
    }
};

done_testing;

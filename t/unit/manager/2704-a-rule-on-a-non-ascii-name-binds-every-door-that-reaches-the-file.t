#!/usr/bin/perl
# SM1681 (fourth pass): store keys are the UTF-8 bytes of a name (the file system's own
# spelling), but a door that is handed the path as characters (MCP, the control API's JSON
# body) looked the rule up under the characters, so the key never matched and an excluded
# caller read, wrote, deleted, moved and copied a file whose rule held it back. Every rule
# lookup and every rule write now goes through the one function that makes a key canonical,
# which encodes a character string, so no spelling a door can send misses the rule.
# Five names: an accented letter (composed and decomposed), CJK, an emoji, and a combining
# sequence; each is tried, under a read and write list and under a draft rule (which keeps
# the file in the private store), on the MCP file tools, the control API's file actions
# (path in the query, and in a JSON body), WebDAV and the engine's page read.
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(decode_json encode_json);
use MIME::Base64 qw(encode_base64);
use Encode       qw(encode);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper        qw(repo_root run_dav run_processor run_child);
use ManagerSession    qw(new_site);
use Lazysite::Private ();

my $root = repo_root();
my $s = new_site( root => $root, conf => "control_api_enabled: true\nwebdav_enabled: true\nmcp_enabled: true\n" );
my $d    = $s->docroot;
my $priv = Lazysite::Private::private_root($d);
my @ALL  = qw(ui manage_content webdav api mcp);
my $MODE = 'listed';
my %NAME = (
    composed   => "caf\x{e9}",
    decomposed => "cafe\x{301}",
    cjk        => "\x{6587}\x{66f8}",
    emoji      => "smile\x{1F600}",
    combining  => "a\x{323}\x{308}b",
);

sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>:raw', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<:raw', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }
sub pct { my $b = encode( 'UTF-8', $_[0] ); $b =~ s/([^A-Za-z0-9._~\-])/sprintf( '%%%02X', ord $1 )/ge; return $b }
sub disk { return encode( 'UTF-8', $_[0] ) }
sub where { my $name = shift; return ( $MODE eq 'draft' ? $priv : $d ) . '/pub/' . disk($name) . '.txt' }
sub anywhere { my $rel = shift; return ( -e "$d/$rel" || -e "$priv/$rel" ) ? 1 : 0 }

for my $u (qw(ann bob)) {
    $s->add_user($u);
    $s->grant( $u, "g-$u", [qw(ui webdav manage_content api mcp)], \@ALL );
}

# MCP: a stand-in for the users tool that gives every caller the content capabilities.
my $stub = "$d/users-stub.pl";
spit( $stub, join "\n",
    '#!/usr/bin/perl',
    'use strict; use warnings; use JSON::PP qw(encode_json decode_json);',
    'my $in = do { local $/; <STDIN> };',
    'print encode_json({ ok => 1, settings => { mcp => 1, manage_content => 1 } });',
    '' );
chmod 0755, $stub;
my $mcp = "$root/lazysite-mcp.pl";

sub mcp_call {
    my ( $user, $tool, $args ) = @_;
    my $body = encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/call', params => { name => $tool, arguments => $args } } );
    local %ENV = %ENV;
    $ENV{DOCUMENT_ROOT}       = $d;
    $ENV{REQUEST_METHOD}      = 'POST';
    $ENV{CONTENT_LENGTH}      = length $body;
    $ENV{LAZYSITE_USERS_TOOL} = $stub;
    $ENV{HTTP_AUTHORIZATION}  = "Bearer $user:lzs_tok";
    my $resp = run_child( [ $^X, $mcp ], stdin => $body, stderr => 'inherit' )->{out};
    my ($jb) = $resp =~ /\r?\n\r?\n(.*)/s;
    my $r    = ( defined $jb && length $jb ) ? eval { decode_json($jb) }       : undef;
    my $sc   = $r && $r->{result}            ? $r->{result}{structuredContent} : undef;
    return { ok => ( $sc && $sc->{ok} && !( $r->{result}{isError} ) ) ? 1 : 0, sc => $sc, raw => $resp };
}

sub dav {
    my ( $user, $method, $path, %o ) = @_;
    return run_dav( $d, $method, $path,
        HTTP_AUTHORIZATION => 'Basic ' . encode_base64( "$user:pw123456789-long-enough", '' ), %o );
}

sub mread {
    my ( $user, $q ) = @_;
    return $s->call( $user, 'read', groups => 1, query => "action=read&path=$q" );
}

sub lay_out {
    my ($name) = @_;
    my $base = $MODE eq 'draft' ? $priv : $d;
    if ( $MODE eq 'draft' ) {

        # The shape the hole needs: the docroot folder exists, the file lives ONLY in the
        # private store, and no same-name copy stands in the docroot to shield the lookup.
        make_path("$d/pub");
        unlink "$d/pub/" . disk($name) . '.txt', "$d/pub/" . disk($name) . '.md';
    }
    spit( "$base/pub/" . disk($name) . '.txt', "SECRET-TXT\n" );
    spit( "$base/pub/" . disk($name) . '.md',  "---\ntitle: P\n---\nSECRET-PAGE\n" );
    my %rule = ( owner => 'ann', read => ['ann'], write => ['ann'] );
    $rule{draft} = JSON::PP::true if $MODE eq 'draft';
    spit( "$d/lazysite/auth/acls.json", encode_json( { "pub/$name.txt" => {%rule}, "pub/$name.md" => {%rule} } ) );
    unlink "$d/pub/moved.txt", "$d/pub/copied.txt", "$priv/pub/moved.txt", "$priv/pub/copied.txt";
    return;
}

for my $mode (qw(listed draft)) {
    $MODE = $mode;
    for my $label ( sort keys %NAME ) {
        my $name = $NAME{$label};
        my $txt  = "pub/$name.txt";
        my $q    = 'pub/' . pct($name) . '.txt';
        lay_out($name);

        subtest "$mode $label: MCP file tools" => sub {
            ok( !-e "$d/pub/" . disk($name) . '.txt', 'no same-name copy in the docroot' ) if $mode eq 'draft';
            my $r = mcp_call( 'ann', 'read_file', { path => $txt } );
            ok( $r->{ok}, 'the permitted caller reads' ) or diag( $r->{raw} );
            $r = mcp_call( 'bob', 'read_file', { path => $txt } );
            ok( !$r->{ok} && $r->{raw} !~ /SECRET-TXT/, 'the excluded caller does not read it' ) or diag( $r->{raw} );
            $r = mcp_call( 'bob', 'write_file', { path => $txt, content => "OVERWRITTEN\n" } );
            ok( !$r->{ok}, 'the excluded caller does not write it' ) or diag( $r->{raw} );
            is( slurp( where($name) ), "SECRET-TXT\n", 'the file is unchanged' );
            $r = mcp_call( 'bob', 'copy_file', { from => $txt, to => 'pub/copied.txt' } );
            ok( !$r->{ok} && !anywhere('pub/copied.txt'), 'the excluded caller does not copy it' ) or diag( $r->{raw} );
            $r = mcp_call( 'bob', 'move_file', { from => $txt, to => 'pub/moved.txt' } );
            ok( !$r->{ok} && !anywhere('pub/moved.txt'), 'the excluded caller does not move it' ) or diag( $r->{raw} );
            $r = mcp_call( 'bob', 'delete_file', { path => $txt } );
            ok( !$r->{ok} && -e where($name), 'the excluded caller does not delete it' ) or diag( $r->{raw} );
            lay_out($name);
            $r = mcp_call( 'ann', 'write_file', { path => $txt, content => "BY-ANN\n" } );
            ok( $r->{ok}, 'the permitted caller writes it' ) or diag( $r->{raw} );
            lay_out($name);
        };

        subtest "$mode $label: the control API, path in the query" => sub {
            ok( mread( 'ann', $q )->{ok}, 'the permitted caller reads' );
            my $r = mread( 'bob', $q );
            ok( !$r->{ok} && ( $r->{content} // '' ) !~ /SECRET-TXT/, 'the excluded caller does not' ) or diag( explain $r );
            $r = $s->call( 'bob', 'save', groups => 1, query => "action=save&path=$q", body => { content => "OVERWRITTEN\n" } );
            ok( !$r->{ok}, 'save is refused' ) or diag( explain $r );
            is( slurp( where($name) ), "SECRET-TXT\n", 'the file is unchanged' );
            $r = $s->call( 'bob', 'copy', groups => 1, query => "action=copy&path=$q&to=pub/copied.txt", body => {} );
            ok( !$r->{ok} && !anywhere('pub/copied.txt'), 'copy is refused' ) or diag( explain $r );
            $r = $s->call( 'bob', 'move', groups => 1, query => "action=move&path=$q&to=pub/moved.txt", body => {} );
            ok( !$r->{ok} && !anywhere('pub/moved.txt'), 'move is refused' ) or diag( explain $r );
            $r = $s->call( 'bob', 'delete', groups => 1, query => "action=delete&path=$q", body => {} );
            ok( !$r->{ok} && -e where($name), 'delete is refused' ) or diag( explain $r );
            lay_out($name);
        };

        subtest "$mode $label: the control API, path in a JSON body" => sub {
            my $r = $s->call( 'bob', 'acl-set', groups => 1, query => 'action=acl-set', body => { path => $txt, read => 'bob', write => 'bob' } );
            ok( !$r->{ok}, 'acl-set by the excluded caller is refused' ) or diag( explain $r );
            $r = $s->call( 'ann', 'acl-set', groups => 1, query => 'action=acl-set', body => { path => $txt, read => 'ann,bob', write => 'ann' } );
            ok( $r->{ok}, 'acl-set by the owner is accepted' ) or diag( explain $r );
            my $m = eval { decode_json( slurp("$d/lazysite/auth/acls.json") ) } || {};
            is_deeply( [ sort grep { /\.txt\z/ } keys %$m ], ["pub/$name.txt"], 'one key, the name as the file system holds it' )
                or diag( join ',', keys %$m );
            lay_out($name);
            my $g = $s->call( 'ann', 'acl-get', groups => 1, query => "action=acl-get&path=$q" );
            ok( $g->{ok} && $g->{acl} && ( $g->{acl}{owner} // '' ) eq 'ann', 'acl-get finds the rule by the query path' ) or diag( explain $g );
        };

        subtest "$mode $label: WebDAV and the engine" => sub {
            my $p = '/pub/' . disk($name);
            is( dav( 'ann', 'GET', "$p.txt" )->{code}, 200, 'DAV serves the permitted caller' );
            my $g = dav( 'bob', 'GET', "$p.txt" );
            ok( $g->{code} ne '200' && $g->{body} !~ /SECRET-TXT/, 'DAV refuses the excluded caller' ) or diag( $g->{raw} );
            my $w = dav( 'bob', 'PUT', "$p.txt", body => "OVERWRITTEN\n" );
            is( $w->{code}, 403, 'DAV refuses the excluded caller\'s PUT' ) or diag( $w->{raw} );
            is( slurp( where($name) ), "SECRET-TXT\n", 'the file is unchanged' );
            my $out = run_processor( $d, $p, HTTP_X_REMOTE_USER => undef, HTTP_X_REMOTE_GROUPS => undef,
                LAZYSITE_AUTH_TRUSTED => undef, HTTP_COOKIE => undef );
            my ($st) = $out =~ /^Status:\s*(\d+)/m;
            unlike( $out, qr/SECRET-PAGE/, 'the engine does not serve the page to the public' );
            isnt( $st // 200, 200, 'with a refusal status' ) or diag($out);
        };
    }
}

done_testing;

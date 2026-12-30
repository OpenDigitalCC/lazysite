#!/usr/bin/perl
# SM1680: an access rule is looked up under the path as the request spelt it, and
# the file system reaches the same file by other spellings. `pub//bp.txt` and
# `pub/./bp.txt` are the file `pub/bp.txt`, but the rule is keyed `pub/bp.txt`, so
# a caller the rule excludes was refused on the canonical spelling and let through
# on these (the PUT answered 201), and a held-back file written under such a
# spelling by a caller the rule does permit was written PUBLIC.
#
# The DAV door refuses a `.` segment or a doubled slash, as it has always refused
# `..` (400, before anything is looked up or touched). A leading or trailing slash
# was already stripped and is the same path; both are asserted to behave as the
# canonical spelling does. Asserted for write, for read, for MKCOL, DELETE, and
# for the Destination of COPY and MOVE.
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(decode_json);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper        qw(repo_root run_dav);
use ManagerSession    qw(new_site);
use Lazysite::Private ();

my $root = repo_root();
my $s    = new_site( root => $root,
    conf => "control_api_enabled: true\nwebdav_enabled: true\n" );
my $d    = $s->docroot;
my $priv = Lazysite::Private::private_root($d);

sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }
sub where {
    my ($rel) = @_;
    return join '+', ( -e "$d/$rel" ? 'public' : () ), ( -e "$priv/$rel" ? 'private' : () );
}
sub dav {
    my ( $user, $method, $path, %o ) = @_;
    return run_dav( $d, $method, $path,
        HTTP_AUTHORIZATION => 'Basic ' . encode_base64( "$user:pw123456789-long-enough", '' ), %o );
}
my $T   = JSON::PP::true;
my @ALL = qw(ui manage_content webdav api mcp);
for my $u (qw(dav other)) {
    $s->add_user($u);
    $s->grant( $u, "g-$u", [qw(ui webdav manage_content api)], \@ALL );
}
make_path("$d/pub");
spit( "$d/pub/bp.txt", "ORIGINAL\n" );
my $r = $s->call( 'dav', 'acl-set', groups => 1, query => 'action=acl-set&path=pub/bp.txt',
    body => { draft => $T, read => 'dav', write => 'dav' } );
ok( $r->{ok}, 'a draft rule on pub/bp.txt, read and write for dav only' ) or diag( explain $r );
$r = $s->call( 'dav', 'acl-set', groups => 1, query => 'action=acl-set&path=pub/h.txt',
    body => { draft => $T, read => 'dav', write => 'dav' } );
ok( $r->{ok}, 'and on pub/h.txt, which has no file yet' ) or diag( explain $r );

is( where('pub/bp.txt'), 'private', 'the held-back file is in the store' );
is( dav( 'other', 'PUT', '/pub/bp.txt', body => "X\n" )->{code}, 403, 'canonical: the excluded caller is refused a write' );
is( slurp("$priv/pub/bp.txt"), "ORIGINAL\n", 'and the file is unchanged' );

my @bad = ( [ 'a doubled slash', '/pub//bp.txt' ], [ 'a dot segment', '/pub/./bp.txt' ],
    [ 'a leading dot segment', '/./pub/bp.txt' ], [ 'a doubled slash before the folder', '/pub///bp.txt' ] );
for my $c (@bad) {
    my ( $label, $path ) = @$c;
    subtest "$label ($path)" => sub {
        my $w = dav( 'other', 'PUT', $path, body => "OVERWRITE\n" );
        is( $w->{code}, 400, 'a write by the excluded caller is refused as a bad path' ) or diag( $w->{raw} );
        is( slurp("$priv/pub/bp.txt"), "ORIGINAL\n", 'the held-back file is unchanged' );
        ok( !-e "$d/pub/bp.txt", 'and no public copy exists' );
        my $g = dav( 'other', 'GET', $path );
        isnt( $g->{code}, 200, 'a read by the excluded caller is not served' );
        unlike( $g->{body}, qr/ORIGINAL/, 'and carries no bytes' );
        is( dav( 'other', 'DELETE', $path )->{code}, 400, 'a DELETE is refused as a bad path' );
        ok( -e "$priv/pub/bp.txt", 'and the file is still there' );
        my $h = dav( 'dav', 'GET', $path );
        is( $h->{code}, 400, 'the permitted caller gets the same refusal: the spelling is the fault' );
    };
}

subtest 'a held-back file the permitted caller writes under a dot segment is not written public' => sub {
    for my $path ( '/pub/./h.txt', '/pub//h.txt' ) {
        my $w = dav( 'dav', 'PUT', $path, body => "STAGED\n" );
        is( $w->{code}, 400, "PUT $path is refused" ) or diag( $w->{raw} );
        is( where('pub/h.txt'), '', 'and nothing was written anywhere' );
    }
    my $ok = dav( 'dav', 'PUT', '/pub/h.txt', body => "STAGED\n" );
    is( $ok->{code}, 201, 'the canonical spelling creates it' ) or diag( $ok->{raw} . $ok->{stderr} );
    is( where('pub/h.txt'), 'private', 'in the store, not the docroot' );
};

subtest 'the canonical spelling, and the leading and trailing slash, behave as before' => sub {
    is( dav( 'other', 'PUT', $_, body => "X\n" )->{code}, 403, "$_ is refused to the excluded caller" )
        for '/pub/bp.txt', '//pub/bp.txt', '/pub/bp.txt/';
    is( dav( 'dav', 'GET', $_ )->{code}, 200, "$_ is read by the permitted caller" )
        for '/pub/bp.txt', '//pub/bp.txt', '/pub/bp.txt/';
};

subtest 'MKCOL and the Destination of COPY and MOVE' => sub {
    is( dav( 'dav', 'MKCOL', '/pub//made' )->{code}, 400, 'MKCOL with a doubled slash' );
    is( dav( 'dav', 'MKCOL', '/pub/./made' )->{code}, 400, 'MKCOL with a dot segment' );
    ok( !-e "$d/pub/made" && !-e "$priv/pub/made", 'nothing was made' );
    spit( "$d/pub/open.txt", "OPEN\n" );
    for my $dest ( '/dav/pub//h2.txt', '/dav/pub/./h2.txt', '/dav/pub/%2e/h2.txt', '/dav/pub/%2E/bp.txt', '/dav/pub//bp.txt' ) {
        for my $m (qw(COPY MOVE)) {
            my $x = dav( 'other', $m, '/pub/open.txt', HTTP_DESTINATION => "http://host$dest" );
            is( $x->{code}, 400, "$m to $dest is refused as a bad destination" ) or diag( $x->{raw} );
        }
    }
    ok( -e "$d/pub/open.txt", 'the source is still there' );
    is( slurp("$priv/pub/bp.txt"), "ORIGINAL\n", 'and the held-back file is unchanged' );
};

done_testing;

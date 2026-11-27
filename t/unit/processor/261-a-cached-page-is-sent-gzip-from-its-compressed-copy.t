#!/usr/bin/perl
# SM1498 (ruling 290): a cached page is sent gzip from a precompressed copy
# written beside the cache entry, when the client accepts it - and never for an
# answer that is not shared.
#
# The copy is written once, when the cache entry is, so a request pays a read and
# not a compression. Nothing compresses at request time. It lives in the engine's
# cache directory (lazysite/cache/enc), not beside the page in the docroot, where
# a front end would serve it by name.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use Digest::SHA qw(sha256_hex);
use IO::Uncompress::Gunzip qw(gunzip $GunzipError);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(setup_auth_site run_processor site_tempdir);

sub spit { my ( $p, $t ) = @_; open my $fh, '>:utf8', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub hdr { my ( $h, $n ) = @_; my ($v) = $h =~ /^\Q$n\E:\s*(.*?)\r?$/mi; return $v }
sub slurp { my ($p) = @_; open my $fh, '<:raw', $p or return undef; local $/; my $t = <$fh>; close $fh; return $t }

my $unit  = "A page long enough to be worth compressing, with words that repeat. Caf\x{e9} \x{2014} UTF-8.";
my $prose = join q{ }, ($unit) x 14;
my $docroot = site_tempdir();
setup_auth_site($docroot);
{
    open my $fh, '>:utf8', "$docroot/big.md" or die $!;
    print {$fh} "---\ntitle: Big\n---\n$prose\n";
    close $fh;
}
spit( "$docroot/tiny.md", "---\ntitle: Tiny\n---\nShort.\n" );
spit( "$docroot/members.md", "---\ntitle: Members\nauth: required\n---\n$prose\n" );

sub get {
    my ( $uri, %env ) = @_;
    my $out = run_processor( $docroot, $uri, %env );
    my ( $head, $body ) = split /\r?\n\r?\n/, $out, 2;
    return ( $head // '', $body // '' );
}

get('/big');    # miss: renders and writes the cache and its sidecar
my ( $ih, $ib ) = get('/big');
my ( $zh, $zb ) = get( '/big', HTTP_ACCEPT_ENCODING => 'gzip, deflate, br' );

subtest 'a client that takes gzip is sent the compressed copy' => sub {
    is( hdr( $zh, 'Content-Encoding' ), 'gzip', 'Content-Encoding: gzip' );
    is( hdr( $zh, 'Vary' ), 'Cookie, Accept-Encoding', 'Vary names the encoding' );
    is( hdr( $zh, 'Content-Length' ), length $zb, 'Content-Length is the compressed length' );
    is( hdr( $zh, 'Cache-Control' ), 'public, max-age=0, must-revalidate', 'it is the public rule' );
    ok( length $zb < length($ib) / 2, 'and much smaller (' . length($zb) . ' against ' . length($ib) . ')' );
    my $plain;
    gunzip( \$zb => \$plain ) or diag $GunzipError;
    is( $plain, $ib, 'it decompresses to exactly the page the identity answer carries' );
};

subtest 'the two representations are two entities' => sub {
    my ( $ie, $ze ) = ( hdr( $ih, 'ETag' ), hdr( $zh, 'ETag' ) );
    like( $ie, qr/\A"[0-9a-f]{32}"\z/, 'identity: a strong ETag' );
    like( $ze, qr/\A"[0-9a-f]{32}-gz"\z/, 'gzip: the same digest, marked' );
    ( my $d = $ze ) =~ s/-gz"/"/;
    is( $ie, $d, 'one digest of the page under both' );
    my $bytes = $ib;
    utf8::encode($bytes) if utf8::is_utf8($bytes);
    is( $ie, '"' . substr( sha256_hex($bytes), 0, 32 ) . '"', 'the identity ETag is the digest of the bytes sent' );
    unlike( $ih, qr/^Content-Encoding:/mi, 'identity: not compressed' );

    my ($h) = get( '/big', HTTP_ACCEPT_ENCODING => 'gzip', HTTP_IF_NONE_MATCH => $ze );
    like( $h, qr/^Status: 304/mi, 'the gzip validator is a 304 for a client that takes gzip' );
    is( hdr( $h, 'ETag' ), $ze, 'with the gzip ETag' );
    ($h) = get( '/big', HTTP_ACCEPT_ENCODING => 'gzip', HTTP_IF_NONE_MATCH => $ie );
    like( $h, qr/^Status: 304/mi, 'the identity validator is a 304 too: the page is the page' );
    ($h) = get( '/big', HTTP_IF_NONE_MATCH => $ze );
    like( $h, qr/^Status: 304/mi, 'and the gzip one for a client that no longer asks for gzip' );
    is( hdr( $h, 'ETag' ), $ie, 'which is answered with the representation it would get' );
};

subtest 'which Accept-Encoding takes it' => sub {
    for my $r ( [ 'gzip' => 1 ], [ 'GZIP' => 1 ], [ 'br, gzip;q=0.5' => 1 ], [ 'gzip;q=0' => 0 ],
        [ 'identity' => 0 ], [ 'deflate' => 0 ], [ 'x-gzip' => 0 ], [ '' => 0 ] )
    {
        my ( $ae, $want ) = @$r;
        my ($h) = get( '/big', HTTP_ACCEPT_ENCODING => $ae );
        is( ( hdr( $h, 'Content-Encoding' ) // '' ) eq 'gzip' ? 1 : 0, $want, "Accept-Encoding: '$ae' -> " . ( $want ? 'gzip' : 'identity' ) );
    }
};

subtest 'never for an answer that is not shared' => sub {
    get( '/members', HTTP_X_REMOTE_USER => 'bob' );
    my ($h) = get( '/members', HTTP_X_REMOTE_USER => 'bob', HTTP_ACCEPT_ENCODING => 'gzip' );
    unlike( $h, qr/^Content-Encoding:/mi, 'an auth: required page is not compressed' );
    like( $h, qr/^Cache-Control: no-store/mi, 'it is no-store' );
    ($h) = get( '/big', HTTP_X_REMOTE_USER => 'bob', HTTP_ACCEPT_ENCODING => 'gzip' );
    unlike( $h, qr/^Content-Encoding:/mi, 'a signed-in view of the public page is not compressed' );
    spit( "$docroot/live.md", "---\ntitle: Live\nnocache: true\n---\n$prose\n" );
    ($h) = get( '/live', HTTP_ACCEPT_ENCODING => 'gzip' );
    unlike( $h, qr/^Content-Encoding:/mi, 'nor is a page that is rendered every time' );
};

subtest 'a page that would not shrink is sent as it is' => sub {
    get('/tiny');
    my ($h) = get( '/tiny', HTTP_ACCEPT_ENCODING => 'gzip' );
    unlike( $h, qr/^Content-Encoding:/mi, 'a page under 256 bytes has no compressed copy' );
    is( hdr( $h, 'Vary' ), 'Cookie', 'and does not claim to vary on the encoding' );
    like( hdr( $h, 'ETag' ) // '', qr/\A"[0-9a-f]{32}"\z/, 'but is still validated' );
};

subtest 'the compressed copy lives in the engine cache, not the docroot' => sub {
    my @in_docroot = grep { /\.(?:gz|etag|enc)\z/ } glob("$docroot/*"), glob("$docroot/*/*");
    is_deeply( \@in_docroot, [], 'nothing beside the pages for a front end to serve' );
    my @enc = glob("$docroot/lazysite/cache/enc/*");
    ok( scalar @enc >= 2, 'the sidecars are under lazysite/cache/enc' );
    my @names = grep { !/\A[0-9a-f]{64}\z/ } map { ( split m{/}, $_ )[-1] } @enc;
    is_deeply( \@names, [], 'named by a digest, not by the page' );
};

subtest 'a sidecar that does not describe the file is never used' => sub {
    # A sibling replaced behind the sidecar's back: same size, same mtime, other
    # bytes - a new inode.
    my $html = "$docroot/big.html";
    my @st   = stat $html;
    my $old  = slurp($html);
    ( my $new = $old ) =~ s/A page long/A pane long/;
    is( length $new, length $old, 'the replacement has the same length' );
    spit( "$html.new", $new );
    utime $st[9], $st[9], "$html.new";
    rename "$html.new", $html or die $!;
    my ( $h, $b ) = get( '/big', HTTP_ACCEPT_ENCODING => 'gzip' );
    like( $b, qr/A pane long/, 'the page the cache holds is what is sent' );
    (my $hc) = get( '/big', HTTP_IF_NONE_MATCH => hdr( $ih, 'ETag' ) );
    unlike( $hc, qr/^Status: 304/mi, 'and the old page\'s ETag is not answered 304 for the new file' );
    unlike( $h, qr/^Content-Encoding:/mi, 'not the compressed copy of the page that was' );
    unlike( $h, qr/^ETag:/mi, 'and not under the old ETag' );
    like( $h, qr/^Cache-Control: no-cache, must-revalidate/mi, 'it answers as it did before there was a sidecar' );
};

subtest 'a torn sidecar is not used either' => sub {
    get( '/tiny', HTTP_IF_NONE_MATCH => '*' );
    my @side = glob("$docroot/lazysite/cache/enc/*");
    ok( scalar @side, 'there are sidecars' );
    for my $s (@side) { open my $fh, '>>', $s or die $!; print {$fh} 'x'; close $fh }
    my ($h) = get( '/tiny', HTTP_IF_NONE_MATCH => '*' );
    unlike( $h, qr/^Status: 304/mi, 'an extra byte and the sidecar no longer describes anything' );
    unlike( $h, qr/^ETag:/mi, 'so no validator is claimed' );
};

done_testing();

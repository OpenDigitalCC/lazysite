#!/usr/bin/perl
# SM1498 (ruling 290): an anonymous page is sent with max-age 0 and revalidation,
# and there is something to revalidate WITH.
#
# Before: `Cache-Control: no-cache, must-revalidate` and nothing else - no ETag,
# no Last-Modified - so every repeat view was a full request with the whole body
# (n876, measured). Now a page the shared cache holds, sent as it is cached to a
# request with no identity, carries a strong ETag of the bytes it sends and
# Last-Modified, and a request that already holds that version is answered 304
# from the cache's sidecar without the page being read.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use Digest::SHA qw(sha256_hex);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(setup_test_site run_processor site_tempdir);

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $docroot = site_tempdir();
setup_test_site($docroot);
my $prose = join ' ', ('A page long enough to be worth compressing, with words that repeat.') x 12;
spit( "$docroot/about.md", "---\ntitle: About\n---\n$prose\n" );

sub get {
    my (%env) = @_;
    my $out = run_processor( $docroot, '/about', %env );
    my ( $head, $body ) = split /\r?\n\r?\n/, $out, 2;
    return ( $head // '', $body // '' );
}
sub hdr { my ( $h, $n ) = @_; my ($v) = $h =~ /^\Q$n\E:\s*(.*?)\r?$/mi; return $v }

my ( $h1, $b1 ) = get();    # a miss: renders and writes the cache
my ( $h2, $b2 ) = get();    # a hit

subtest 'a miss and a hit both carry the public headers' => sub {
    for my $r ( [ miss => $h1 ], [ hit => $h2 ] ) {
        my ( $n, $h ) = @$r;
        is( hdr( $h, 'Cache-Control' ), 'public, max-age=0, must-revalidate', "$n: public, max-age 0, revalidate" );
        like( hdr( $h, 'ETag' ) // '', qr/\A"[0-9a-f]{32}"\z/, "$n: a strong ETag (no W/ prefix)" );
        like( hdr( $h, 'Last-Modified' ) // '', qr/\A\w{3}, \d\d \w{3} \d{4} \d\d:\d\d:\d\d GMT\z/, "$n: Last-Modified" );
        is( hdr( $h, 'Vary' ), 'Cookie, Accept-Encoding', "$n: it varies on the cookie and the encoding" );
        unlike( $h, qr/^Content-Encoding:/mi, "$n: not compressed for a client that did not ask" );
    }
    is( hdr( $h1, 'ETag' ), hdr( $h2, 'ETag' ), 'the miss and the hit are the same version' );
};

subtest 'the ETag is the digest of the bytes sent' => sub {
    my $bytes = $b2;
    utf8::encode($bytes) if utf8::is_utf8($bytes);
    is( hdr( $h2, 'ETag' ), '"' . substr( sha256_hex($bytes), 0, 32 ) . '"', 'it names exactly the body that came with it' );
};

subtest 'a request that holds this version is answered 304 with no body' => sub {
    my $etag = hdr( $h2, 'ETag' );
    my ( $h, $b ) = get( HTTP_IF_NONE_MATCH => $etag );
    like( $h, qr/^Status: 304 Not Modified/mi, 'answered 304' );
    is( length $b, 0, 'and no body' );
    is( hdr( $h, 'ETag' ), $etag, 'the 304 repeats the validator' );
    is( hdr( $h, 'Cache-Control' ), 'public, max-age=0, must-revalidate', 'and the cache rule' );
    like( $h, qr/^X-Content-Type-Options: nosniff/mi, 'and the security headers: a 304 is a response like any other' );
    unlike( $h, qr/^Content-Security-Policy/mi, 'but not a CSP, which would hash a body it does not carry' );

    ( $h, $b ) = get( HTTP_IF_NONE_MATCH => qq{W/$etag, "other"} );
    like( $h, qr/^Status: 304/mi, 'a weak copy of it, among others, matches too' );
    ( $h, $b ) = get( HTTP_IF_NONE_MATCH => '*' );
    like( $h, qr/^Status: 304/mi, '* matches a page that exists' );
    ( $h, $b ) = get( HTTP_IF_NONE_MATCH => '"0123456789abcdef0123456789abcdef"' );
    unlike( $h, qr/^Status: 304/mi, 'another version is sent in full' );
    is( $b, $b2, 'with the page' );
};

subtest 'If-Modified-Since answers 304 only when there is no If-None-Match' => sub {
    my $lm = hdr( $h2, 'Last-Modified' );
    my ($h) = get( HTTP_IF_MODIFIED_SINCE => $lm );
    like( $h, qr/^Status: 304/mi, 'a date at or after the cache file is a 304' );
    ($h) = get( HTTP_IF_MODIFIED_SINCE => 'Mon, 01 Jan 2001 00:00:00 GMT' );
    unlike( $h, qr/^Status: 304/mi, 'an older date is sent in full' );
    ($h) = get( HTTP_IF_MODIFIED_SINCE => $lm, HTTP_IF_NONE_MATCH => '"0123456789abcdef0123456789abcdef"' );
    unlike( $h, qr/^Status: 304/mi, 'a non-matching If-None-Match decides alone, whatever the date says' );
};

subtest 'the 304 does not read the page' => sub {
    plan skip_all => 'root reads a mode-000 file' if $> == 0;
    my $html = "$docroot/about.html";
    ok( -f $html, 'the cache file is there' );
    chmod 0000, $html or die $!;
    my ( $h, $b ) = get( HTTP_IF_NONE_MATCH => hdr( $h2, 'ETag' ) );
    chmod 0644, $html;
    like( $h, qr/^Status: 304/mi, 'answered from the sidecar, with the cache file unreadable' )
        or diag($h);
};

subtest 'an edit is a new version, even one of the same length, even in the same second' => sub {
    ( my $edited = $prose ) =~ s/A page long/A pane long/;
    is( length $edited, length $prose, 'the edit keeps the length' );
    spit( "$docroot/about.md", "---\ntitle: About\n---\n$edited\n" );
    my $t = time() + 3;
    utime $t, $t, "$docroot/about.md";    # newer than the cache, whatever the clock says
    my ( $h, $b ) = get( HTTP_IF_NONE_MATCH => hdr( $h2, 'ETag' ) );
    like( $h, qr/^Status: 200/mi, 'the old validator no longer matches' );
    like( $b, qr/A pane long/, 'the new page is sent' );
    isnt( hdr( $h, 'ETag' ), hdr( $h2, 'ETag' ), 'under a new ETag' );
    my ($h3) = get( HTTP_IF_NONE_MATCH => hdr( $h, 'ETag' ) );
    like( $h3, qr/^Status: 304/mi, 'which the next request can hold' );
};

subtest 'a page the cache never held answers as it did before' => sub {
    spit( "$docroot/live.md", "---\ntitle: Live\nnocache: true\n---\nRendered every time.\n" );
    my $out = run_processor( $docroot, '/live' );
    my ( $h, $b ) = split /\r?\n\r?\n/, $out, 2;
    is( hdr( $h, 'Cache-Control' ), 'no-cache, must-revalidate', 'nocache: true keeps no-cache, must-revalidate' );
    unlike( $h, qr/^(?:ETag|Last-Modified):/mi, 'and carries no validator' );
    $out = run_processor( $docroot, '/live', HTTP_IF_NONE_MATCH => '*' );
    unlike( $out, qr/^Status: 304/mi, 'and is never answered 304' );
};

done_testing();

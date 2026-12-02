#!/usr/bin/perl
# SM1541: the hash a static file is versioned by (Lazysite::StaticVersion) is
# kept by the file's identity, as the pooled worker keeps its parsed conf
# (SM1512 R3's _conf_snapshot): device, inode, size, mtime and ctime at the
# clock's own resolution. SM1533 kept it by (size, mtime in whole seconds, inode),
# so a second write of the same size inside one second left the key as it was, the
# old hash was taken for the new bytes, and an address that no longer named the
# file was kept for a year.
#
#   - a rewrite of the SAME SIZE, at once, is a new hash;
#   - a file whose bytes change under an mtime put back is seen by its ctime;
#   - a file written in the last instant is not kept, in memory or on disk;
#   - an old file is kept on disk, a later process reads it back, and an entry in
#     SM1533's format (four elements) is recomputed, not trusted.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use Digest::SHA qw(sha256_hex);
use JSON::PP ();
use Time::HiRes ();
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(run_child);
use Lazysite::StaticVersion ();

my $d = tempdir( CLEANUP => 1 );
sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or die "$p: $!"; local $/; return scalar <$fh> }
sub h12 { return substr( sha256_hex( $_[0] ), 0, 12 ) }
# Let the file's stamp grow old enough to be kept (a stamp cannot be set back: the
# ctime is the clock's, which is why it is in the key).
sub age { Time::HiRes::sleep(0.6); return }

# A fresh process asks for a hash with a cache file, so no memo of this one helps.
sub in_new_process {
    my ( $path, $cache ) = @_;
    return run_child(
        [   $^X, "-I$FindBin::Bin/../../../lib", '-MLazysite::StaticVersion', '-e',
            'print Lazysite::StaticVersion::file_hash(@ARGV) // "undef"', $path, $cache
        ],
        stderr => 'discard'
    )->{out};
}

subtest 'a same-size rewrite at once is a new hash' => sub {
    my $f = "$d/a.js";
    spit( $f, "var a = 1;\n" );
    is( Lazysite::StaticVersion::file_hash($f), h12("var a = 1;\n"), 'the first hash' );
    spit( $f, "var a = 2;\n" );    # the same size, the same instant
    is( Lazysite::StaticVersion::file_hash($f), h12("var a = 2;\n"), 'the new bytes, not the old hash' );
    ok( Lazysite::StaticVersion::hash_matches( $f, h12("var a = 2;\n") ),  'the new hash matches' );
    ok( !Lazysite::StaticVersion::hash_matches( $f, h12("var a = 1;\n") ), 'the old one does not' );
};

subtest 'bytes changed under an mtime put back are seen by the ctime' => sub {
    my $f = "$d/b.js";
    spit( $f, "var b = 1;\n" );
    age($f);
    is( Lazysite::StaticVersion::file_hash($f), h12("var b = 1;\n"), 'hashed' );
    my @st = stat $f;
    spit( $f, "var b = 2;\n" );
    utime $st[8], $st[9], $f;
    is( Lazysite::StaticVersion::file_hash($f), h12("var b = 2;\n"), 'read again: the ctime moved' );
};

subtest 'an old file is kept on disk, a new one is not, an old-format entry is not trusted' => sub {
    my $cache = "$d/static-hash.json";
    my $old   = "$d/c.js";
    spit( $old, "var c = 1;\n" );
    age($old);
    is( Lazysite::StaticVersion::file_hash( $old, $cache ), h12("var c = 1;\n"), 'hashed' );
    my $kept = JSON::PP::decode_json( slurp($cache) );
    is( scalar @{ $kept->{$old} // [] }, 6, 'kept: five key strings and the hash' );
    is( in_new_process( $old, $cache ), h12("var c = 1;\n"), 'a later process gets it from the kept file' );

    my $new = "$d/g.js";
    spit( $new, "var g = 1;\n" );
    is( Lazysite::StaticVersion::file_hash( $new, $cache ), h12("var g = 1;\n"), 'a file written just now is hashed' );
    $kept = JSON::PP::decode_json( slurp($cache) );
    ok( !exists $kept->{$new}, 'and not kept on disk: its stamp cannot yet tell two writes apart' );

    # SM1533's entry: [ size, mtime, inode, hash ], with a hash that is wrong.
    my $e = "$d/e.js";
    spit( $e, "var e = 1;\n" );
    age($e);
    my @st = stat $e;
    $kept->{$e} = [ $st[7], $st[9], $st[1], 'aaaaaaaaaaaa' ];
    spit( $cache, JSON::PP->new->canonical->encode($kept) );
    is( in_new_process( $e, $cache ), h12("var e = 1;\n"), 'an entry in the old format is recomputed' );
};

done_testing();

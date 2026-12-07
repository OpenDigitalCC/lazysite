#!/usr/bin/perl
# n983: a file nobody classified makes tools/build-manifest.pl REFUSE, and the tests that need a
# manifest then skip - so a whole suite can pass while every one of them is silent. On 7 December
# 2026 tools/nightly-remote.sh (n982) sat on main unclassified and the nightly still passed.
# This lint builds the manifest itself and fails, naming the files, when it is refused.
use strict;
use warnings;
use FindBin;
use File::Temp qw(tempdir);
use Test::More;

my $root = "$FindBin::Bin/../..";
my $tmp  = tempdir( CLEANUP => 1 );
my $out  = `$^X $root/tools/build-manifest.pl --staged $root --out $tmp/m.json 2>&1`;
my $rc   = $? >> 8;

is( $rc, 0, 'the manifest builds: every file in the tree is classified' )
    or diag( "build-manifest said:\n$out\n"
        . "Classify each file named above in dist/config/classification.json "
        . "(a development-process file goes in the excludes)." );
ok( -s "$tmp/m.json", 'and it wrote a manifest' );

done_testing();

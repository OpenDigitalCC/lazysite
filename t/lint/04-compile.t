#!/usr/bin/perl
# Eight-dimension review D1 (correctness): the framework's mechanical gate for
# this dimension is `perl -c` - a hallucinated import or symbol in a rarely
# exercised script must refuse the build, not wait for whichever test happens
# to load it. Sweeps the same production set as the perlcritic gate.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root ext_lib_modules);

my $root = repo_root();
# Review F2.2: the extensions' payload libs (extensions/<id>/lib, any depth) are production code too; they
# `use` one another, so a module of one is compiled with its own extension's lib on @INC.
my @scripts = sort ( glob("$root/*.pl $root/tools/*.pl $root/extensions/*.pl $root/lib/Lazysite/*.pm $root/lib/Lazysite/*/*.pm $root/lazysite-processor/*.pm"), ext_lib_modules($root) );
ok( scalar @scripts, 'found production scripts to compile' );

for my $s (@scripts) {
    my $inc = "-I'$root/lib'";
    $inc .= " -I'$1'" if $s =~ m{\A(\Q$root\E/extensions/[^/]+/lib)/};
    my $out = `$^X $inc -c '$s' 2>&1`;
    my $rc  = $? >> 8;
    ( my $rel = $s ) =~ s{^\Q$root\E/}{};
    is( $rc, 0, "perl -c: $rel" ) or diag($out);
    # SM557: a clean exit is not a clean compile. `local $Pkg::VAR` on a
    # package only require'd at runtime warned "used only once: possible typo"
    # on every run of the script (twice per form POST), and the exit code
    # never said so. A deliberate single mention carries `no warnings 'once'`.
    unlike( $out, qr/used only once/, "no used-only-once warning: $rel" );
}

done_testing();

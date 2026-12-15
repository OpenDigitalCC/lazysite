#!/usr/bin/perl
# n996: WHEN THE OIDC RUNNER CANNOT LOAD ITS MODULES, THE ERROR LOG SAYS WHY.
#
# extensions/oidc.pl answers {ok:0, error:"the lazysite modules could not be
# loaded"} when its require fails, and kept the reason to itself. The 0.17.14
# gate on the build machine failed t/unit/manager/582 with exactly that answer
# from the on_save hook and nothing else to go on. The reason now goes to stderr
# (the error log); the answer a caller sees is unchanged and names no path.
#
# A copy of the runner in a directory with no Lazysite tree beside it cannot
# find its modules - the state, made on purpose. Sabotage: drop the print to
# STDERR and the second test fails.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Copy qw(copy);
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
my $src  = "$root/extensions/oidc.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $src ) unless -f $src;

my $d       = tempdir( CLEANUP => 1 );
my $docroot = TestHelper::site_tempdir();
copy( $src, "$d/oidc.pl" ) or die "copy: $!";

local $ENV{PERL5LIB};
delete $ENV{PERL5LIB};
my $out = qx($^X "$d/oidc.pl" --action refresh --docroot "$docroot" 2>"$d/err");
my $err = do { open my $fh, '<', "$d/err" or die $!; local $/; <$fh> };

my $ans = eval { decode_json($out) } // {};
is_deeply( $ans, { ok => 0, error => 'the lazysite modules could not be loaded' },
    'the answer is the same sentence as before, and names no path' ) or diag($out);
like( $err, qr/^oidc: the lazysite modules could not be loaded: Can't locate \S+/m,
    'and the error log says which module could not be found' ) or diag($err);

done_testing();

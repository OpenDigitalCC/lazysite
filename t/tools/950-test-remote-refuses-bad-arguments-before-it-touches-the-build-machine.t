#!/usr/bin/perl
# n998: tools/test-remote.sh refuses a bad file list (none, more than 30, a path outside t/, a `..`
# path, a non-.t file) and an unknown flag with exit 2, before it resolves a commit or calls the
# dispatcher. The dispatcher commands here are stand-ins that record a call; none may happen.
# Sabotage: drop the `..` check from test-remote.sh and the `..` case fails.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(run_child repo_root);

my $root = repo_root();
my $d    = tempdir( CLEANUP => 1 );
my $rec  = "$d/called";
for my $n (qw(push run wait)) {
    open my $f, '>', "$d/$n" or die $!;
    print {$f} "#!/bin/sh\necho $n >> $rec\n";
    close $f;
    chmod 0755, "$d/$n";
}
local $ENV{LAZYSITE_DISPATCHER_PUSH} = "$d/push";
local $ENV{LAZYSITE_DISPATCHER_RUN}  = "$d/run";
local $ENV{LAZYSITE_DISPATCHER_WAIT} = "$d/wait";

my @many = map { "t/f$_.t" } 1 .. 31;
for my $c (
    [ [], qr/^test-remote: name at least one test file/, 'no files' ],
    [ [ '--commit', 'main' ], qr/^test-remote: name at least one test file/, 'a commit and no files' ],
    [ ['lib/Foo.t'], qr/^test-remote: not a test file path .*'lib\/Foo\.t'/, 'a file outside t/' ],
    [ ['t/../x.t'], qr/^test-remote: not a test file path .*'t\/\.\.\/x\.t'/, 'a .. path' ],
    [ ['t/a.pl'], qr/^test-remote: not a test file path /, 'a non-.t file' ],
    [ ['t/a b.t'], qr/^test-remote: not a test file path /, 'a space in the name' ],
    [ \@many, qr/^test-remote: at most 30 test files, not 31/, '31 files' ],
    [ [ '--bogus', 't/a.t' ], qr/^test-remote: unknown flag '--bogus'/, 'an unknown flag' ],
    [ [ '--commit' ], qr/^test-remote: --commit needs a value/, '--commit with no value' ],
    )
{
    my $r = run_child( [ 'bash', "$root/tools/test-remote.sh", @{ $c->[0] } ], stderr => 'pipe', timeout => 60 );
    is( $? >> 8, 2, "exit 2: $c->[2]" );
    like( $r->{err}, $c->[1], 'and its message' );
}
ok( !-e $rec, 'no dispatcher command was called' );

done_testing();

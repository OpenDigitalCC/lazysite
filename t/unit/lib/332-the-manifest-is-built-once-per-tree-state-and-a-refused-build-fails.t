#!/usr/bin/perl
# n984: the release manifest is built ONCE per tree state (t/lib/ManifestCache.pm), and a build
# the builder refuses is a FAILURE that names the cause, never a skip.
#
# Proved on a scratch tree with a small classification, so no case here waits for the real
# 26-second build:
#   - the first call builds, a second call returns the same entry without building;
#   - a changed classification, a changed tracked file and a new file each change the key, so the
#     old entry is not trusted and a fresh one is built (and the old one is removed);
#   - an entry that does not parse is rebuilt;
#   - an unclassified file makes the call DIE naming the file, and leaves no entry;
#   - cannot_run() ends a test file as a failure ("not ok", non-zero), not as a skip.
#
# Sabotage: make cached_manifest return the entry without comparing the key (return the newest
# file in the directory) and the change cases return the stale entry; make it swallow the build's
# failure and the refused case no longer dies.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use File::Copy qw(copy);
use JSON::PP ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root run_child);
use ManifestCache qw(cached_manifest manifest_cache_key);

my $repo = repo_root();

sub put {
    my ( $p, $text ) = @_;
    make_path( $p =~ s{/[^/]+\z}{}r );
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $text;
    close $fh;
}

sub slurp_json {
    my ($p) = @_;
    open my $fh, '<:raw', $p or die "$p: $!";
    local $/;
    return JSON::PP::decode_json(<$fh>);
}

my $scratch = tempdir( CLEANUP => 1 );
my $cache   = tempdir( CLEANUP => 1 );
my $tree    = "$scratch/tree";
make_path("$tree/starter");
make_path("$tree/tools");
make_path("$tree/dist/config");
copy( "$repo/tools/build-manifest.pl", "$tree/tools/build-manifest.pl" ) or die "copy: $!";
chmod 0755, "$tree/tools/build-manifest.pl";
put( "$tree/VERSION", "1.2.3\n" );
my $cfg = sub {
    my ($extra) = @_;
    return JSON::PP->new->canonical->encode( {
        rules => [ { pattern => '^tools/(.*)$', install_to => '{DOCROOT}/../tools/$1', bucket => 'tools' } ],
        exclude   => [ '^VERSION$', '^dist/', '^starter/', @{ $extra || [] } ],
        overrides => [],
    } );
};
put( "$tree/dist/config/classification.json", $cfg->() );
put( "$tree/tools/a.sh", "#!/bin/sh\necho a\n" );

my %o = ( root => $tree, cache_dir => $cache );

# 1. built once, reused
my $first = cached_manifest(%o);
ok( -s $first, 'the first call builds a manifest into the cache' );
is( scalar @{ slurp_json($first)->{files} }, 2, 'it lists what the tree holds (the builder and a.sh)' );

# Mark the entry. A rebuild writes a new file, so the mark survives only if the entry is reused.
{
    my $m = slurp_json($first);
    $m->{cache_probe} = 'reused';
    put( $first, JSON::PP->new->canonical->encode($m) );
}
my $second = cached_manifest(%o);
is( $second, $first, 'a second call over the same state returns the same entry' );
is( slurp_json($second)->{cache_probe}, 'reused', 'and does not build it again' );

# 2. a changed classification is a different key: rebuilt, old entry gone
put( "$tree/dist/config/classification.json", $cfg->( ['^never-matches$'] ) );
my $third = cached_manifest(%o);
isnt( $third, $first, 'a changed classification is a different entry' );
ok( !exists slurp_json($third)->{cache_probe}, 'built afresh, not the old entry carried over' );
ok( !-e $first, 'and the entry it replaced is removed, so the cache does not grow' );

# 3. a changed tracked file is a different key
my $before = $third;
put( "$tree/tools/a.sh", "#!/bin/sh\necho changed\n" );
my $fourth = cached_manifest(%o);
isnt( $fourth, $before, 'an edited file is a different entry' );
my ($a) = grep { $_->{path} eq 'tools/a.sh' } @{ slurp_json($fourth)->{files} };
is( $a->{size}, length "#!/bin/sh\necho changed\n", 'and the manifest describes the edited file' );

# 4. an entry that does not parse is rebuilt, not trusted
put( $fourth, '{ truncated' );
my $fifth = cached_manifest(%o);
is( $fifth, $fourth, 'a damaged entry is replaced at the same key' );
ok( slurp_json($fifth)->{files}, 'by a manifest that parses' );

# 5. a key does not move for a file the classification excludes
my $k = manifest_cache_key(%o);
put( "$tree/starter/ignored.md", "x\n" );
is( manifest_cache_key(%o), $k, 'a file the classification excludes does not change the key' );

# 6. a refused build DIES and names the file; it never returns for a caller to skip on
put( "$tree/stray/unclassified.txt", "nobody decided about this\n" );
my $got = eval { cached_manifest(%o); 1 };
my $err = $@;
ok( !$got, 'a refused build dies' );
like( $err, qr{stray/unclassified\.txt}, 'and names the unclassified file' );
like( $err, qr/refused to build the manifest/, 'and says the builder refused' );
my @left = grep { !/lock\z/ } glob("$cache/*");
is( scalar(@left), 1, 'and leaves no partial entry beside the good one' );
unlink "$tree/stray/unclassified.txt";

# 7. cannot_run ends a file as a failure, not a skip
{
    my $r = run_child(
        [ $^X, "-I$repo/t/lib", '-MTest::More', '-e',
          'use TestHelper qw(cannot_run); cannot_run("the install did not complete");' ],
        stderr => 'merge' );
    like( $r->{out}, qr/^not ok 1 - the test could not do its work: the install did not complete/m,
        'cannot_run reports a failed test that carries the cause' );
    unlike( $r->{out}, qr/skip/i, 'and does not say skip' );
    isnt( $r->{status} >> 8, 0, 'and exits non-zero' );
}

done_testing();

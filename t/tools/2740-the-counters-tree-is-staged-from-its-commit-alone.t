#!/usr/bin/perl
# THE COUNTERS TREE IS STAGED FROM ITS COMMIT ALONE, NOT FROM ITS HISTORY.
#
# tools/bench-surfaces.pl --counters measures a copy of the tree's commit in a fresh place. It once made
# that copy with `git clone`, which copies the whole history: through upload-pack, and when the tree is a
# linked work tree, the history of the repository it belongs to. On a build machine that was minutes of disk
# wait (the process in state D, 18 s of CPU in 4 minutes) for objects nothing in the measured copy reads, and
# t/tools/795 was killed at its limit. Held here:
#
#   S1  a source that is a LINKED work tree, whose repository holds several megabytes of history that its
#       tree does not (blobs committed, then removed), is staged as its tree alone: the staged place is
#       bounded by the tree's size, holds no .git, and is removed afterwards.
#
# The source's tools/bench-surfaces.pl is the real tool's text with one block added, which runs only in the
# staged copy (where BENCH_COUNTERS_CLONE_OF is set) and reports what the stage holds, so the staging code
# under test is the real one, and the run ends there. Nothing is measured. No load is made: the blobs are
# 3 MB of bytes written once.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use File::Find ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();
my $d    = tempdir( CLEANUP => 1 );

sub on_path { my $n = shift; return scalar grep { -x "$_/$n" } split /:/, $ENV{PATH} }

plan skip_all => 'git is not installed on this host' unless on_path('git');
plan skip_all => 'tar is not installed on this host' unless on_path('tar');

sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; return scalar <$fh> }

sub spit {
    my ( $path, $bytes ) = @_;
    my ($dir) = $path =~ m{\A(.*)/[^/]+\z};
    make_path($dir) if length $dir;
    open my $fh, '>:raw', $path or die "$path: $!";
    print {$fh} $bytes;
    close $fh;
    return;
}

sub tree_bytes {    # the apparent size of every file under a directory (a link is its own size, not its target's)
    my ($dir) = @_;
    my $sum = 0;
    File::Find::find( { no_chdir => 1, wanted => sub { $sum += -s _ if -f $File::Find::name && !-l $File::Find::name } }, $dir );
    return $sum;
}

sub git {
    my ( $dir, @args ) = @_;
    local $ENV{HOME}                = $d;
    local $ENV{GIT_CONFIG_NOSYSTEM} = 1;
    local $ENV{GIT_CONFIG_GLOBAL}   = '/dev/null';
    local $ENV{GIT_AUTHOR_NAME}     = local $ENV{GIT_COMMITTER_NAME}  = 'test';
    local $ENV{GIT_AUTHOR_EMAIL}    = local $ENV{GIT_COMMITTER_EMAIL} = 'test@example.invalid';
    my $r = run_child( [ 'git', '-C', $dir, @args ], stderr => 'merge' );
    return ( $r->{status} >> 8, $r->{out} );
}

# --- the source: a repository whose history holds three 1 MB blobs the tree no longer has
my $main = "$d/main";
make_path($main);
my ( $rc, $out ) = git( $main, 'init', '-q' );
is( $rc, 0, 'a repository is made' ) or diag($out);
srand(1694);
for my $n ( 1 .. 3 ) { spit( "$main/old/blob$n.bin", pack( 'N*', map { int rand 4_294_967_296 } 1 .. 262_144 ) ) }
git( $main, 'add', '-A' );
git( $main, 'commit', '-q', '-m', 'big blobs' );
git( $main, 'rm', '-q', '-r', 'old' );

# The real tool's text, with the report block added before its surfaces start (it is reached only in the stage).
my $tool = slurp("$root/tools/bench-surfaces.pl");
my $report = <<'BLOCK';
if ( defined $ENV{BENCH_COUNTERS_CLONE_OF} ) {
    require File::Find;
    my ( $bytes, $git ) = ( 0, 0 );
    File::Find::find( { no_chdir => 1, wanted => sub { $bytes += -s _ if -f $File::Find::name && !-l $File::Find::name; $git = 1 if $File::Find::name =~ m{/\.git(?:/|\z)} } }, $ROOT );
    print "staged-bytes $bytes\nstaged-git $git\n";
    exit 0;
}
BLOCK
( my $injected = $tool ) =~ s{^(# --- the surfaces -)}{$report$1}m or die "the tool no longer has its '# --- the surfaces' marker\n";
spit( "$main/tools/bench-surfaces.pl", $injected );

# The libraries it compiles against are the real tree's, by link (a link is committed as a link).
symlink( "$root/lib",       "$main/lib" )       or die "symlink: $!";
symlink( "$root/tools/lib", "$main/tools/lib" ) or die "symlink: $!";
git( $main, 'add', '-A' );
( $rc, $out ) = git( $main, 'commit', '-q', '-m', 'the tree' );
is( $rc, 0, 'the tree is committed, the blobs removed' ) or diag($out);

# The source tree is a LINKED work tree of that repository.
my $linked = "$d/linked";
( $rc, $out ) = git( $main, 'worktree', 'add', '-q', '--detach', $linked );
is( $rc, 0, 'a linked work tree is made' ) or diag($out);
ok( -f "$linked/.git", '...its .git is a file naming the repository (a linked work tree)' );
my $history = tree_bytes("$main/.git/objects");
cmp_ok( $history, '>=', 3_000_000, "...and the repository holds the blobs the tree does not ($history bytes of objects)" );
ok( !-e "$linked/old", '...and the tree has none of them' );
my $tree_size = tree_bytes($linked) - tree_bytes("$linked/.git");

# --- S1: the staged copy is the tree alone
my $place = "$d/place";
make_path($place);
{
    local $ENV{BENCH_COUNTERS_CLONE_DIR}      = $place;
    local $ENV{BENCH_SURFACES_CONSTRAINED}    = 'the test';
    local $ENV{GIT_TERMINAL_PROMPT}           = 0;
    delete local $ENV{BENCH_COUNTERS_STUB};
    delete local $ENV{BENCH_COUNTERS_CLONE_OF};
    my $r = run_child( [ $^X, "$linked/tools/bench-surfaces.pl", '--counters', '--baseline', '--counters-file', "$d/baseline.json" ], stderr => 'merge', timeout => 120 );
    ( $rc, $out ) = ( $r->{status} >> 8, $r->{out} );
}
is( $rc, 0, 'a baseline from a linked work tree is staged' ) or diag($out);
like( $out, qr{measuring a clone of the tree's commit at \Q$place\E/bench-counters-\w+/tree}, '...and says where' );
my ($bytes) = $out =~ /^staged-bytes (\d+)$/m;
my ($git)   = $out =~ /^staged-git (\d+)$/m;
ok( defined $bytes, '...and the stage reported what it holds' ) or diag($out);
cmp_ok( $bytes // 1e12, '<=', $tree_size + 4096, "...a stage no larger than the tree's own files (" . ( $bytes // '?' ) . " bytes, the tree $tree_size, the history $history)" );
is( $git, 0, '...with no .git in it' );
opendir my $dh, $place or die $!;
my @left = grep { !/^\./ } readdir $dh;
closedir $dh;
is( scalar @left, 0, '...removed afterwards' ) or diag("@left");

done_testing;

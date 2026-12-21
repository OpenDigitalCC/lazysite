#!/usr/bin/perl
# SM1594: THE POOL-LIMITS CHECK TAKES THE CONTAINER CASE ONLY FROM THE ENGINE IT RUNS FROM.
#
# With no pool conf, `lazysite check` said "pool limits: ..." as a container site when SHARED-ENGINE
# was in --cgibin or the docroot's sibling cgi-bin. The launcher reads the marker only in its own
# tree (dirname(dirname(abs_path($0)))), as report_pool_engine does (SM1592), so a marker in a
# site's cgi-bin made the check report on an engine the pool does not run: a site on a Hestia or
# tarball host (an unmarked engine) was told its CPU and memory limits were ignored. Both checks
# now take the rule from one helper, own_shared_engine. Here: an unmarked engine (the checkout)
# with a marker planted in the site's cgi-bin, and with --cgibin at a marked directory, says
# nothing of limits; a marked engine tree still says the container line.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd site_tempdir);

my $root = repo_root();

sub spew {
    my ( $path, $text ) = @_;
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $text;
    close $fh or die "$path: $!";
}

ok( !-e "$root/SHARED-ENGINE", 'the checkout is an unmarked engine tree' );

my $pools = tempdir( CLEANUP => 1 );    # no pool conf in it
my $doc   = site_tempdir();
make_path("$doc/lazysite");
spew( "$doc/lazysite/lazysite.conf", "site_name: T\n" );
( my $up = $doc ) =~ s{/[^/]+\z}{};
make_path("$up/cgi-bin");
spew( "$up/cgi-bin/SHARED-ENGINE", "planted\n" );

sub check {
    my ( $tree, @args ) = @_;
    local $ENV{LAZYSITE_POOLS_DIR}  = $pools;
    local $ENV{LAZYSITE_CPU_QUOTA}  = '150%';
    local $ENV{LAZYSITE_MEMORY_MAX} = '1G';
    local $ENV{LAZYSITE_RELAY_NICE} = '';
    local $ENV{PERL5LIB}            = "$root/lib";
    return run_cmd( $^X, "$tree/tools/lazysite-check.pl", '--docroot', $doc, @args );
}

# The marker planted in the site's own cgi-bin (the docroot's sibling).
my $out = check($root);
unlike( $out, qr/pool limits:/, 'a marker planted in the site\'s cgi-bin: no container limits line on an unmarked engine' );

# --cgibin at a marked directory.
my $marked_dir = tempdir( CLEANUP => 1 );
spew( "$marked_dir/SHARED-ENGINE", "marked\n" );
$out = check( $root, '--cgibin', $marked_dir );
unlike( $out, qr/pool limits:/, '--cgibin at a marked directory: no container limits line either' );

# A marked engine tree (as the image lays it) is the container: the line is said.
my $m = tempdir( CLEANUP => 1 );
make_path("$m/tools");
for my $n (qw(lazysite-check.pl pool-limits.defaults)) {
    open my $in, '<', "$root/tools/$n" or die "$n: $!";
    local $/;
    spew( "$m/tools/$n", scalar <$in> );
    close $in;
}
spew( "$m/SHARED-ENGINE", "this engine is shared and read-only (SM1361)\n" );
symlink( "$root/lib", "$m/lib" ) or die "symlink lib: $!";
$out = check($m);
like( $out, qr/pool limits: CPUQuota=150%, MemoryMax=1G, RELAY_NICE=10 \(default\) \(the container applies RELAY_NICE only\)/, 'a marked engine tree the check runs from: the container limits line' );

# A symlinked marker in the tree is not the marker.
unlink "$m/SHARED-ENGINE";
symlink( "$root/CHANGELOG.md", "$m/SHARED-ENGINE" ) or die $!;
unlike( check($m), qr/pool limits:/, 'a symlinked marker in the engine tree is not the marker' );

done_testing();

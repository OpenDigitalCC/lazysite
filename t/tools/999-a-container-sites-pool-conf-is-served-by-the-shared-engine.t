#!/usr/bin/perl
# SM1592: A POOL CONF LAID FOR A CONTAINER SITE IS NOT REFUSED FOR WANT OF A
# SITE ENGINE.
#
# A site in the container runs the shared engine (SM1361): the pool launcher
# takes the engine root from its OWN tree (dirname(dirname(abs_path($0))), as
# tools/lazysite-pool.pl computes it) when that tree holds SHARED-ENGINE as a
# regular file, and the site has no cgi-bin or lib beside its docroot. The odoo
# rig lays a pool conf holding only DOCROOT= so lazysited starts the Odoo
# endpoint's warm-fork parent. The check (ruling 203) looked for the engine
# beside the docroot and reported "pool engine: the site's own engine is
# missing" for both sites.
#
# Now the check reads the marker where the launcher does: in the tree the check
# itself runs from. So this test runs the check from a MARKED COPY of the engine
# root (a temp tree holding a copy of tools/lazysite-check.pl, its defaults file
# and a symlink to the repo's lib), and from the real checkout, which has no
# marker. CGIBIN=, --cgibin and the site's own cgi-bin do not decide it: a
# Hestia or tarball site is refused as before (ruling 203), whatever it holds.
use strict;
use warnings;
use Test::More;
use File::Copy qw(copy);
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

# An engine root as the image lays it, the lib by symlink: tools/, lib,
# lazysite-processor.pl and (when $marked) SHARED-ENGINE.
sub engine_root {
    my ($marked) = @_;
    my $e = tempdir( CLEANUP => 1 );
    make_path("$e/tools");
    copy( "$root/tools/lazysite-check.pl",     "$e/tools/lazysite-check.pl" )     or die "copy: $!";
    copy( "$root/tools/pool-limits.defaults", "$e/tools/pool-limits.defaults" ) or die "copy: $!";
    spew( "$e/SHARED-ENGINE", "this engine is shared and read-only (SM1361)\n" ) if $marked;
    spew( "$e/lazysite-processor.pl", "#!/usr/bin/perl\n" );
    symlink( "$root/lib", "$e/lib" ) or die "symlink lib: $!";
    return $e;
}

# A container site: the docroot only, no cgi-bin or lib beside it.
sub site {
    my $doc = site_tempdir();
    make_path("$doc/lazysite");
    spew( "$doc/lazysite/lazysite.conf", "site_name: T\n" );
    return $doc;
}

# Run the check of $tree over $doc, with a pool conf holding DOCROOT= and $extra.
sub check {
    my ( $tree, $doc, $extra, @args ) = @_;
    my $pools = tempdir( CLEANUP => 1 );
    spew( "$pools/site.conf", "DOCROOT=$doc\n" . ( $extra // '' ) );
    local $ENV{LAZYSITE_POOLS_DIR} = $pools;
    local $ENV{PERL5LIB}           = "$root/lib";    # for a tree whose own lib is taken away
    return run_cmd( $^X, "$tree/tools/lazysite-check.pl", '--docroot', $doc, @args );
}

my $own_msg = qr/pool engine: the site's own engine is missing/;

ok( !-e "$root/SHARED-ENGINE", 'the checkout holds no SHARED-ENGINE, so it is an unmarked tree' );

# --- 1. a marked tree, a DOCROOT= conf: the shared engine, ok ----------------------
my $m   = engine_root(1);
my $doc = site();
my $out = check( $m, $doc );
unlike( $out, $own_msg, 'a container site with a DOCROOT= pool conf is not refused for its own engine' );
like( $out, qr/\[\s*ok\s*\] pool engine: the shared engine \(\Q$m\E\)/, 'the check says the pool runs the shared engine' );

# --- 2. a marked tree that is not whole: FAIL, and not the per-site remedy ---------
rename "$m/lazysite-processor.pl", "$m/gone.pl" or die $!;
$out = check( $m, $doc );
like( $out, qr/\[ FAIL \] pool engine: the shared engine is missing: \Q$m\E\/lazysite-processor\.pl/, 'a shared engine with no processor is named' );
unlike( $out, qr/lazysite reinstall --docroot/, 'and the remedy is not the per-site reinstall' );
rename "$m/gone.pl", "$m/lazysite-processor.pl" or die $!;

unlink "$m/lib" or die $!;
$out = check( $m, $doc );
like( $out, qr/\[ FAIL \] pool engine: the shared engine is missing: \Q$m\E\/lib\//, 'a shared engine with no lib/Lazysite is named' );

# --- 3. a symlinked marker in the tree is not the marker: the old path --------------
my $s = engine_root(0);
symlink( "$root/CHANGELOG.md", "$s/SHARED-ENGINE" ) or die $!;
$out = check( $s, site() );
like( $out, $own_msg, 'a symlinked marker does not make the tree a shared engine' );

# --- 3a. an UNMARKED tree (the checkout) whose site plants the marker in its own cgi-bin
# The launcher of such a site has no marker in its tree and refuses with 503.
my $plant = site();
( my $up = $plant ) =~ s{/[^/]+\z}{};
make_path("$up/cgi-bin");
spew( "$up/cgi-bin/SHARED-ENGINE",        "planted\n" );
spew( "$up/cgi-bin/lazysite-processor.pl", "#!/usr/bin/perl\n" );
symlink( "$root/lib", "$up/cgi-bin/lib" ) or die $!;
$out = check( $root, $plant );
like( $out, $own_msg, 'a marker planted in the site\'s own cgi-bin is not trusted (3a)' );

# --- 3b. the unmarked checkout with --cgibin at a marked dir ------------------------
$out = check( $root, site(), '', '--cgibin', $m );
like( $out, $own_msg, '--cgibin at a marked dir does not make the tree a shared engine' );

# --- 3c. a marked dir named by CGIBIN= does not either -----------------------------
$out = check( $root, site(), "CGIBIN=$m\n" );
like( $out, $own_msg, 'CGIBIN= at a marked dir does not make the tree a shared engine' );

# --- 4. an unmarked tree, CGIBIN= and a whole own engine: ok as before (ruling 203) --
my $whole = site();
( my $wup = $whole ) =~ s{/[^/]+\z}{};
make_path("$wup/cgi-bin/lazysite-processor");
spew( "$wup/cgi-bin/lazysite-processor.pl", "#!/usr/bin/perl\n" );
symlink( "$root/lib", "$wup/lib" ) or die $!;
$out = check( $root, $whole, "CGIBIN=$wup/cgi-bin\n" );
like( $out, qr/\[\s*ok\s*\] pool engine: the site's own \(\Q$wup\E\/cgi-bin\)/, 'a whole own engine named by CGIBIN= is ok as before' );

done_testing();

#!/usr/bin/perl
# SM1522: the request that finds a registry stale serves THAT copy, however fast
# the detached rebuild is.
#
# t/unit/processor/141 proves it end to end, but only by winning a race: the
# rebuild takes a few milliseconds and the request has to open the file before
# it renames, which fails about one run in ten. Here the rebuild is made to win
# every time: the scheduler is replaced by one that renames a fresh file into
# place at once, before it returns, which is the worst case of the real thing.
# A request that opens the file after scheduling reads the fresh one; one that
# opens it before holds the stale inode and sends that.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Copy qw(copy);
use Cwd qw(realpath);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root setup_test_site site_tempdir load_processor);

my $root = repo_root();

sub t_put { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

my $d = realpath( site_tempdir() );
setup_test_site($d);
make_path("$d/lazysite/templates/registries");
copy( "$root/starter/lazysite/templates/registries/sitemap.xml.tt",
    "$d/lazysite/templates/registries/sitemap.xml.tt" ) or die $!;
t_put( "$d/about.md", "---\ntitle: About\nregister:\n  - sitemap.xml\n---\nAbout.\n" );

load_processor($d);

my $file = "$d/lazysite/cache/registries/_root/sitemap.xml";
make_path("$d/lazysite/cache/registries/_root");
t_put( $file, "OLD-REGISTRY\n" );
my $old = time() - 100_000;
utime $old, $old, $file;

my $scheduled = 0;
{
    no warnings 'redefine';
    no strict 'refs';
    *{'main::_schedule_registry_rebuild'} = sub {
        $scheduled++;
        t_put( "$file.new", "FRESH-REGISTRY\n" );
        rename "$file.new", $file or die "rename: $!";
        return 1;
    };
}

my $out = '';
{
    open my $saved, '>&', \*STDOUT or die $!;
    close STDOUT;
    open STDOUT, '>', \$out or die $!;
    main::_serve_registry('/sitemap.xml');
    close STDOUT;
    open STDOUT, '>&', $saved or die $!;
}

is( $scheduled, 1, 'the stale registry started a rebuild' );
like( $out, qr/OLD-REGISTRY/, 'and the request sent the copy it judged stale' );
unlike( $out, qr/FRESH-REGISTRY/, 'not the rebuild it had just started' );

open my $in, '<', $file or die $!;
is( do { local $/; <$in> }, "FRESH-REGISTRY\n", 'the rebuild itself did replace the file' );
close $in;

done_testing;

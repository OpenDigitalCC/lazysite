#!/usr/bin/perl
# n851 (SM1445 R4): the per-site switch-off of a built-in bad-URL probe path lives in the
# site's own lazysite.conf (`bad_url_builtin_off`, with the site's `bad_url_extra`), which
# an upgrade never rewrites once it exists - so the change survives it. Proved on a real
# install: install, switch a built-in off and add a narrower pattern, install again over the
# same site (the upgrade), and the guard still spares the switched-off path and still counts
# the narrower one.
#
# Sabotage: make install.pl re-seed lazysite.conf on every run and the key is gone, and the
# first two subtests fail. (The built-in list itself ships in the engine and is replaced by
# an upgrade; only the site's choice is kept.)
use strict;
use warnings;
use Test::More;
use File::Basename qw(dirname);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir repo_manifest_guard cannot_run);
use Lazysite::BadUrl ();

my $root = repo_root();
TestHelper::cannot_run( 'a file the repository ships is missing: ' . "$root/install.pl" ) unless -f "$root/install.pl";

my $docroot = site_tempdir();    # a level down: <tmp>/site/public_html
my $cgibin  = dirname($docroot) . '/cgi-bin';
make_path($cgibin);
# n984: set-up that cannot finish FAILS. The manifest is the shared cached build; a refused
# build dies naming the files it refused (it used to skip).
my $guard = repo_manifest_guard();

my $group = getgrgid( $) + 0 ) // ( $) + 0 );
sub install {
    my ($mode) = @_;
    my @more = $mode eq 'provision' ? ( '--domain', 'n851.example.org' ) : $mode eq 'upgrade' ? ('--force') : ();
    my $rc = system( $^X, "$root/install.pl", '--mode', $mode, '--docroot', $docroot, '--cgibin', $cgibin, '--serving-group', $group, @more );
    return $rc >> 8;    # 4: installed, and the health check named a fault the test user cannot fix
}
my $rc0 = install('provision');
cannot_run("the install did not complete (rc $rc0)") unless $rc0 == 0 || $rc0 == 4;

my $conf = "$docroot/lazysite/lazysite.conf";
cannot_run('no lazysite.conf after install') unless -f $conf;
open my $fh, '>>', $conf or die "$conf: $!";
print {$fh} "bad_url_builtin_off: console/\nbad_url_extra: /console/login\nbad_url_threshold: 1\n";
close $fh;

sub conf_lines { open my $in, '<', $conf or die $!; my @l = <$in>; close $in; return \@l }
# Each probe from its own address: with bad_url_threshold 1 an address that blocked once
# stays blocked, so a reused one would answer 'blocked' for a path that blocks nobody.
my $next_ip = 0;
sub blocked_by {
    my ($path) = @_;
    my $ip = '203.0.113.' . ( 1 + $next_ip++ );
    return Lazysite::BadUrl::guard( docroot => $docroot, ip => $ip, path => $path, conf_lines => conf_lines() ) ? 1 : 0;
}

subtest 'before the upgrade' => sub {
    is( blocked_by('/console/status'), 0, 'the switched-off built-in blocks nobody' );
    is( blocked_by('/console/login'),  1, 'the narrower pattern still blocks' );
    is( blocked_by('/vendor/x'),       1, 'the other built-ins still block' );
};

# The installer runs twice more over the same site: `upgrade` (a site already at this version
# says so and moves nothing) and `reinstall` (the engine laid again as it ships, content kept).
for my $mode (qw(upgrade reinstall)) {
    my $rc = install($mode);
    ok( $rc == 0 || $rc == 4 || $rc == 3, "install --mode $mode over the same site completes (rc $rc)" );

    subtest "after $mode" => sub {
        my $text = join '', @{ conf_lines() };
        like( $text, qr/^bad_url_builtin_off: console\/$/m, 'the site\'s switch-off is still in lazysite.conf' );
        like( $text, qr/^bad_url_extra: \/console\/login$/m, '...and so is its own pattern' );
        is( blocked_by('/console/status'), 0, 'the switched-off built-in blocks nobody' );
        is( blocked_by('/console/login'),  1, 'the narrower pattern still blocks' );
        is( blocked_by('/vendor/x'),       1, 'the other built-ins still block' );
    };
}

done_testing;

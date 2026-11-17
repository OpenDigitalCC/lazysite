#!/usr/bin/perl
# n851 (SM1445 R4): a site that really serves one of the bad-URL blocker's built-in paths
# switches that one off by name (`bad_url_builtin_off` in lazysite.conf) instead of exempting
# every visitor or turning the blocker off. The other built-ins keep counting; a site's own
# `bad_url_extra` still adds; an item that names no built-in switches nothing off (the blocker
# still counts, never counts less: ruling 206) and is refused at the Config page's save.
#
# Sabotage: take the `$off` argument out of the is_bad_url call in Lazysite::BadUrl::guard
# (or the loop over _builtins() in is_bad_url) and the "switched off" subtests fail; the old
# code had no such key, so every one of them failed there (the console/ request blocked).
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir);
use Lazysite::BadUrl qw(is_bad_url is_blocked builtin_ids builtin_off builtin_off_names validate_builtin_off);

# --- the list: one name per built-in path, made from the source the guard counts -------
my @ids = builtin_ids();
cmp_ok( scalar @ids, '>=', 30, 'the built-in list has its named entries' );
is( scalar( grep { $_ eq 'console/' } @ids ), 1, "'console/' is a name" );
is( scalar( grep { $_ eq '.docker/' } @ids ), 1, "the dot-directory group is one name each: '.docker/'" );
is( scalar( grep { $_ eq '.php' } @ids ), 1, "'.php' is a name" );
is( scalar( grep { $_ eq 'appsettings.json' } @ids ), 1, "appsettings(...).json is named 'appsettings.json'" );
is( scalar( @ids ), scalar( keys %{ { map { $_ => 1 } @ids } } ), 'no name twice' );

# Every name matches a path of its own: the names and the counted list agree.
my %sample = (
    'wp-login.php' => '/wp-login.php', 'wp-admin' => '/wp-admin/x', 'wp-includes' => '/wp-includes/a',
    'wp-content' => '/wp-content/a', 'xmlrpc.php' => '/xmlrpc.php', 'phpmyadmin' => '/phpmyadmin/',
    'pma' => '/pma/', '.env' => '/.env', '.git' => '/.git/config', '.aws' => '/.aws/credentials',
    '.ssh' => '/.ssh/id', 'vendor/' => '/vendor/x.js', 'boaform' => '/boaform/x', 'eval-stdin' => '/a/eval-stdin',
    'hnap1' => '/HNAP1', 'setup.cgi' => '/setup.cgi', 'owa/' => '/owa/x', 'autodiscover' => '/autodiscover/a',
    'actuator' => '/actuator/health', 'console/' => '/console/x', '.docker/' => '/.docker/config.json',
    '.claude/' => '/.claude/s.json', '.cursor/' => '/.cursor/m', '.kube/' => '/.kube/config',
    '.azure/' => '/.azure/t', '.vscode/' => '/.vscode/s', '.idea/' => '/.idea/d', '.terraform/' => '/.terraform/s',
    '.gnupg/' => '/.gnupg/k', 'appsettings.json' => '/appsettings.Production.json',
    'aws-exports.js' => '/src/aws-exports.js', 'wp-json/batch' => '/wp-json/batch/v1', '.php' => '/a/shell.php',
);
is_deeply( [ sort keys %sample ], [ sort @ids ], 'the sample names exactly the built-in names' );
for my $id ( sort keys %sample ) {
    ok( is_bad_url( $sample{$id} ), "$sample{$id} counts" );
    # wp-login.php and xmlrpc.php are also any .php: both entries go off for those two.
    my ($off) = builtin_off( $id =~ /\w\.php\z/ ? "$id, .php" : $id );
    ok( !is_bad_url( $sample{$id}, [], $off ), "and not once '$id' is switched off" )
        or diag("the other entries still match $sample{$id}");
}

# --- a switch-off is that one entry ---------------------------------------------------
my ($off) = builtin_off('console/, .php');
ok( !is_bad_url( '/console/', [], $off ), 'console/ off: /console/ does not count' );
ok( !is_bad_url( '/app/shell.php', [], $off ), '.php off: a .php does not count' );
ok( is_bad_url( '/vendor/x', [], $off ),   'but vendor/ still counts' );
ok( is_bad_url( '/.env', [], $off ),       'and .env still counts' );
ok( is_bad_url( '/wp-login.php', [], $off ), 'and wp-login.php counts even with .php off (its own entry)' );
ok( is_bad_url( '/console/login', ['/console/login'], $off ), 'an edit: console/ off, a narrower extra pattern still counts' );
ok( !is_bad_url( '/console/status', ['/console/login'], $off ), 'and the rest of console/ is spared' );
is_deeply( [ builtin_off_names('CONSOLE/ , .php') ], [ 'console/', '.php' ], 'names are read case-blind, in built-in order' );

# --- a damaged list leaves the blocker counting, and says what is wrong ---------------
my ( $o2, @unknown ) = builtin_off('console/, consol/, /vendor');
ok( $o2->{'console/'}, 'the good name is honoured' );
is_deeply( \@unknown, [ 'consol/', '/vendor' ], 'the items that name no built-in are returned, not dropped' );
ok( is_bad_url( '/vendor/x', [], $o2 ), 'a near-miss ("/vendor") switches nothing off: the blocker still counts it' );
like( validate_builtin_off('console/, consol/'), qr/'consol\/' names no built-in pattern; the names are: wp-login\.php .*console\//,
    'the save refuses it, naming the item and the names' );
is( validate_builtin_off('console/, .php'), '', 'a list of names is accepted' );
is( validate_builtin_off(''), '', 'and so is none' );

# --- through the guard, as the auth wrapper calls it ----------------------------------
my $d = site_tempdir();
make_path("$d/lazysite/cache");
my $n = 0;
sub hit {
    my ( $path, @conf ) = @_;
    my $ip = '203.0.113.' . ++$n;
    my $r  = Lazysite::BadUrl::guard( docroot => $d, ip => $ip, path => $path,
        conf_lines => [ "bad_url_threshold: 1\n", @conf ] );
    return ( $r ? 1 : 0, is_blocked( $d, $ip ) ? 1 : 0 );
}
is_deeply( [ hit('/console/') ], [ 1, 1 ], 'by default one /console/ probe at threshold 1 blocks the address' );
is_deeply( [ hit( '/console/', "bad_url_builtin_off: console/\n" ) ], [ 0, 0 ], 'with console/ off it blocks nobody' );
is_deeply( [ hit( '/vendor/x', "bad_url_builtin_off: console/\n" ) ], [ 1, 1 ], 'while vendor/ still blocks' );
is_deeply( [ hit( '/console/', "bad_url_builtin_off: consol/\n" ) ], [ 1, 1 ], 'a damaged name switches nothing off: /console/ still blocks' );
is_deeply( [ hit( '/console/', "bad_url_builtin_off: vendor/\n", "bad_url_builtin_off: console/\n" ) ], [ 0, 0 ], 'last line wins, as every bad_url_ key does' );
is_deeply( [ hit( '/console/login', "bad_url_builtin_off: console/\n", "bad_url_extra: /console/login\n" ) ], [ 1, 1 ],
    'console/ off + a narrower extra: the narrow path still blocks' );
is_deeply( [ hit( '/console/other', "bad_url_builtin_off: console/\n", "bad_url_extra: /console/login\n" ) ], [ 0, 0 ],
    'and the rest of console/ does not' );
is_deeply( [ hit( '/console/', "bad_url_block: disabled\n" ) ], [ 0, 0 ], 'the blocker off blocks nobody (unchanged)' );

# --- the Config page names the setting and checks it ----------------------------------
my $out = qx($^X \Q@{[ repo_root() ]}/extensions/bad-url-blocker.pl\E --describe);
like( $out, qr/"key":"bad_url_builtin_off"/, 'the descriptor carries the setting' );
like( $out, qr/Lazysite::BadUrl::validate_builtin_off/, 'and its validator' );
like( $out, qr/Lazysite::BadUrl::validate_extra/, 'and the site-pattern validator' );

done_testing;

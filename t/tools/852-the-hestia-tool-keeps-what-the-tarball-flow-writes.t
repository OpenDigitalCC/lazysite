#!/usr/bin/perl
# n957 / SM1540 step 1: THE DEB'S HESTIA TOOL REACHES PARITY WITH THE TARBALL DEPLOY.
#
# A host holds the same site tree from either flow; what differed was host-level. This
# holds the pieces of `lazysite-hestia-domain add` that step 1 brings level:
#   - the registry entry is MERGED into (pool= and any key the verb does not set are kept),
#   - the channel defaults to edge on Hestia, as the deploy's write_registry does,
#   - the pool conf carries CGIBIN= and the daemon conf ENGINE=<domain root>,
#   - lazysite-hestia Depends on the two FastCGI modules,
#   - /var/lib/lazysite/install-origin is written when absent (deb by the tool, tarball by
#     the deploy) and never over an existing one.
# `add` itself runs as root, so the tool's subs are loaded with `do` (dispatch runs only when
# the file is the program) and called on a fixture; the conf blocks are read as source, the
# way t/tools/66 and 811 read them.
use strict;
use warnings;
use Test::More import => [qw(ok is isnt like unlike is_deeply subtest done_testing diag)];    # not `fail`: the tool defines its own
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

my $ROOT = repo_root();
my $TOOL = "$ROOT/tools/lazysite-hestia-domain.pl";
my $T    = site_tempdir();

sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; return scalar <$fh> }
sub spit  { my ( $p, $b ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $b; close $fh; return }

my $src = slurp($TOOL);

subtest 'the tool can be loaded without running a verb' => sub {
    like( $src, qr/^unless \(caller\) \{/m, 'dispatch runs only when the file is the program' );
};
TestHelper::cannot_run('the tool still dispatches on load') unless $src =~ /^unless \(caller\) \{/m;

$ENV{LAZYSITE_REGISTRY_DIR}    = "$T/registry";
$ENV{LAZYSITE_INSTALL_ORIGIN}  = "$T/state/install-origin";
make_path("$T/registry");
$0 = $TOOL;    # the tool finds the payload's VERSION from where it was run
{
    local @ARGV = ();
    my $rv = do $TOOL;
    die "cannot load $TOOL: " . ( $@ || $! ) if !defined $rv && ( $@ || $! );
}

subtest 'the channel defaults to edge on Hestia' => sub {
    is( main::registry_channel( "$T/registry/none.test", '' ), 'edge', 'no entry, none asked: edge (not stable)' );
    is( main::registry_channel( "$T/registry/none.test", 'beta' ), 'beta', 'one asked for wins' );
    spit( "$T/registry/held.test", "docroot=/d\nchannel=certified\n" );
    is( main::registry_channel( "$T/registry/held.test", '' ), 'certified', 'an entry that holds one keeps it' );
    is( main::registry_channel( "$T/registry/held.test", 'stable' ), 'stable', 'and an asked one replaces it' );
};

subtest 'an existing registry entry is merged into, never overwritten' => sub {
    my $path = "$T/registry/site.test";
    my %a = ( path => $path, docroot => '/h/u/web/site.test/public_html', cgibin => '/h/u/web/site.test/cgi-bin',
        owner => 'u', channel => '', policy => '' );

    my $new = main::registry_pairs(%a);
    is( join( ' ', map { "$_->[0]=$_->[1]" } @$new ),
        'docroot=/h/u/web/site.test/public_html cgibin=/h/u/web/site.test/cgi-bin owner=u channel=edge policy=manual',
        'a new entry: the five keys, channel edge, policy manual' );

    spit( $path, "docroot=/old\ncgibin=/old/cgi\nowner=old\nchannel=stable\npolicy=auto\npool=on\nnote=kept\n" );
    my $merged = main::registry_pairs(%a);
    my %m = map { $_->[0] => $_->[1] } @$merged;
    is( $m{pool}, 'on',   'pool=on survives' );
    is( $m{note}, 'kept', 'a key the verb does not know survives' );
    is( $m{docroot}, $a{docroot}, 'the keys the verb computes are set' );
    is( $m{owner}, 'u', 'owner too' );
    is( $m{channel}, 'stable', 'the registered channel is kept when none is asked' );
    is( $m{policy},  'auto',   'and the registered policy' );
    is( join( ' ', map { $_->[0] } @$merged ), 'docroot cgibin owner channel policy pool note',
        'the five first, in the CLI\'s order, the rest after' );

    $merged = main::registry_pairs( %a, channel => 'beta', policy => 'manual' );
    %m = map { $_->[0] => $_->[1] } @$merged;
    is( $m{channel}, 'beta',   'an asked channel replaces' );
    is( $m{policy},  'manual', 'an asked policy replaces' );
    is( $m{pool},    'on',     'pool=on still survives' );

    spit( $path, "docroot=/old\npool=off\n" );
    %m = map { $_->[0] => $_->[1] } @{ main::registry_pairs(%a) };
    is( $m{pool}, 'off', 'pool=off survives' );
};

subtest 'the install-origin marker is written when absent and never overwritten' => sub {
    my $f = "$T/state/install-origin";
    ok( !-e $f, 'no marker yet' );
    ok( main::write_install_origin(), 'written' );
    my $body = slurp($f);
    like( $body, qr/^origin=deb$/m, 'origin=deb' );
    my $ver = slurp("$ROOT/VERSION");
    $ver =~ s/\s+$//;
    like( $body, qr/^version=\Q$ver\E$/m, 'and the payload version' );

    spit( $f, "origin=tarball\nversion=0.17.11\n" );
    ok( !main::write_install_origin(), 'a second call writes nothing' );
    is( slurp($f), "origin=tarball\nversion=0.17.11\n", 'a tarball marker is left as it was' );
};

subtest 'the pool conf carries CGIBIN and the daemon conf ENGINE, as the deploy writes them' => sub {
    my ($pool) = $src =~ /(my \$conf = pool_conf_path\(\$domain\);.*?write_kv_file\(.*?\n        \);)/s;
    ok( $pool, 'found the pool conf block' ) or return;
    like( $pool, qr/\[ CGIBIN\s+=> \$cgibin \]/, 'CGIBIN is the site\'s cgi-bin' );

    my ($daemon) = $src =~ /(my \$conf = daemon_conf_path\(\$domain\);.*?\n    \})/s;
    ok( $daemon, 'found the daemon conf block' ) or return;
    like( $daemon, qr/\[ ENGINE => \$domdir \]/, 'ENGINE is the domain root' );

    my $unit = slurp("$ROOT/installers/systemd/lazysited\@.service");
    like( $unit, qr/^Environment=ENGINE=\/usr\/share\/lazysite$/m, 'the unit defaults ENGINE to the payload' );
    like( $unit, qr/^EnvironmentFile=\/etc\/lazysite\/daemon\/%i\.conf$/m, 'and reads the conf, which overrides it' );
    like( $unit, qr/\$\{ENGINE\}\/tools\/lazysited\.pl/, 'the ExecStart runs ENGINE\'s lazysited.pl' );
};

subtest 'lazysite-hestia Depends on the two FastCGI modules; common keeps them as Recommends' => sub {
    my $control = slurp("$ROOT/debian/control");
    my ($hestia) = $control =~ /(Package: lazysite-hestia\n.*?)\n\n/s;
    ok( $hestia, 'found the lazysite-hestia stanza' ) or return;
    my ($deps) = $hestia =~ /^Depends:\n(.*?)^Description:/ms;
    ok( defined $deps, 'with a Depends' ) or return;
    $deps = join '', grep { !/^\s*#/ } split /^/, $deps;
    like( $deps, qr/^ libfcgi-perl,$/m, 'libfcgi-perl' );
    like( $deps, qr/^ libfcgi-procmanager-perl,$/m, 'libfcgi-procmanager-perl' );
    like( $deps, qr/lazysite-common \(= \$\{source:Version\}\)/, 'lazysite-common is as it was' );

    my ($common) = $control =~ /(Package: lazysite-common\n.*?)\n\n/s;
    my ($rec) = $common =~ /^Recommends:\n(.*?)^Suggests:/ms;
    like( $rec, qr/libfcgi-perl/, 'common still Recommends FCGI' );

    like( slurp("$ROOT/debian/lazysite-hestia.dirs"), qr{^var/lib/lazysite$}m, 'lazysite-hestia creates /var/lib/lazysite' );
    like( slurp("$ROOT/docs/reference/host-dependencies.md"), qr/libfcgi-perl \| FCGI \|.*lazysite-hestia package Depends/,
        'the host-dependencies doc says Hestia requires them' );
};

subtest 'the tarball deploy writes origin=tarball when absent' => sub {
    my $deploy = slurp("$ROOT/installers/hestia/lazysite-hestia-deploy.sh");
    my ($fn) = $deploy =~ /^(write_install_origin\(\) \{.*?^\})$/ms;
    ok( $fn, 'found write_install_origin in the deploy' ) or return;
    like( $deploy, qr/^write_install_origin$/m, 'and the deploy calls it' );

    my $dir = "$T/shell";
    make_path($dir);
    spit( "$dir/run.sh", "$fn\nwrite_install_origin\n" );
    local $ENV{STAGE} = $ROOT;
    local $ENV{LAZYSITE_INSTALL_ORIGIN} = "$dir/install-origin";
    is( system( 'bash', "$dir/run.sh" ), 0, 'runs' );
    my $body = slurp("$dir/install-origin");
    like( $body, qr/^origin=tarball$/m, 'origin=tarball' );
    my $ver = slurp("$ROOT/VERSION");
    $ver =~ s/\s+$//;
    like( $body, qr/^version=\Q$ver\E$/m, 'with the release version' );

    spit( "$dir/install-origin", "origin=deb\n" );
    system( 'bash', "$dir/run.sh" );
    is( slurp("$dir/install-origin"), "origin=deb\n", 'a deb marker is never overwritten' );
};

done_testing();

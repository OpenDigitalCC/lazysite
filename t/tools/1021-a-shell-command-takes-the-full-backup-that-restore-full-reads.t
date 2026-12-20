#!/usr/bin/perl
#
# SM1601: A SHELL COMMAND TAKES THE FULL BACKUP THAT --restore-full READS.
#
# The full backup could be taken only in the manager, or by calling the module from Perl. Now
# `lazysite backups --docroot D --create-full [--out DIR]` (tools/lazysite-cli.pl, the same file on
# the tarball route) calls Lazysite::Manager::Backups::action_backup_create('full') - the manager
# button's own code - prints the archive's path, size and sha256, and exits 0.
#
# The round trip is the proof: provision a site, put content in it, TAKE the backup with the
# command, destroy the site, and RESTORE it into a fresh docroot on both routes (install.pl
# --restore-full, and `lazysite backups --restore-full`).
use strict;
use warnings;
use Test::More;
use Digest::SHA    ();
use File::Path     qw(make_path remove_tree);
use File::Basename qw(dirname);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_manifest_guard site_tempdir);

my $ROOT    = "$FindBin::Bin/../..";
my $INSTALL = "$ROOT/install.pl";
my $CLI     = "$ROOT/tools/lazysite-cli.pl";
my $CHECK   = "$ROOT/tools/lazysite-check.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $INSTALL ) unless -f $INSTALL;
my $MF_GUARD = repo_manifest_guard();

my $GROUP = getgrgid( $) + 0 ) // ( $) + 0 );

my $sa  = site_tempdir();
my $t   = dirname( dirname $sa );
my $cga = dirname($sa) . '/cgi-bin';
make_path( $sa, $cga );

sub run {
    my ( $env, @cmd ) = @_;
    local @ENV{ keys %{ $env || {} } } = values %{ $env || {} };
    my $r = TestHelper::run_child( \@cmd, stderr => 'merge' );
    return ( $r->{out}, $r->{status} >> 8 );
}

sub slurp {
    my ($f) = @_;
    open my $fh, '<:raw', $f or die "$f: $!";
    local $/;
    return scalar <$fh>;
}

sub members {
    my ($tgz) = @_;
    my $out = TestHelper::run_child( [ 'tar', 'tzf', $tgz ], stderr => 'inherit' )->{out};
    my @m = sort split /\n/, $out;
    return @m;
}

sub fresh {
    my ($leaf) = @_;
    make_path( "$t/$leaf/public_html", "$t/$leaf/cgi-bin" );
    chmod 0755, "$t/$leaf";
    chmod 0775, "$t/$leaf/public_html";
    return ( "$t/$leaf/public_html", "$t/$leaf/cgi-bin" );
}

my ( $pout, $prc ) = run( undef, $^X, $INSTALL, '--mode', 'provision', '--docroot', $sa,
    '--cgibin', $cga, '--domain', 'temp.example.com', '--serving-group', $GROUP );
cmp_ok( $prc, '!=', 1, 'the scratch site provisions' ) or diag $pout;

my $CANARY = "---\ntitle: Canary\n---\n\nTAKE-THEN-RESTORE-CANARY\n";
open my $cf, '>', "$sa/canary.md" or die $!;
print {$cf} $CANARY;
close $cf;
make_path("$sa/blog/2026");
open my $nf, '>', "$sa/blog/2026/post.md" or die $!;
print {$nf} "---\ntitle: Post\n---\n\nnested\n";
close $nf;

# ---- take it, written outside the docroot ----
my $outdir = "$t/offsite";
my ( $tout, $trc ) = run( undef, $^X, $CLI, 'backups', '--docroot', $sa, '--create-full', '--out', $outdir );
is( $trc, 0, 'backups --create-full --out exits 0' ) or diag $tout;
my ($path) = $tout =~ /^backup:\s+(\S+)\s*$/m;
my ($size) = $tout =~ /^size:\s+(\d+) bytes\s*$/m;
my ($sha)  = $tout =~ /^sha256:\s+([0-9a-f]{64})\s*$/m;
ok( defined $path && defined $size && defined $sha, 'it prints the path, the size and the sha256' ) or diag $tout;
like( $path // '', qr{\A\Q$outdir\E/lazysite-full-\d{8}T\d{6}Z\.tar\.gz\z}, 'the archive is in the directory --out named, with the manager\'s name' );
ok( -f $path, 'the archive exists' );
is( -s $path, $size,                               'the size printed is the archive\'s' );
is( Digest::SHA::sha256_hex( slurp($path) ), $sha, 'the sha256 printed is the archive\'s' );
ok( -f "$path.sha256", 'the .sha256 sidecar is beside it, as the manager writes it' );
like( slurp("$path.sha256"), qr/\A\Q$sha\E  lazysite-full-/, 'and holds the same digest' );
unlike( join( "\n", members($path) ), qr{(?:\A|/)offsite}, 'an archive written outside the docroot holds no copy of that directory' );

# ---- the same archive as the manager's button ----
require Lazysite::Manager::Backups;
{
    no warnings 'once';
    $Lazysite::Manager::Backups::DOCROOT      = $sa;
    $Lazysite::Manager::Backups::LAZYSITE_DIR = "$sa/lazysite";
}
my $made = Lazysite::Manager::Backups::action_backup_create('full');
ok( $made->{ok}, 'the manager\'s own full backup is taken' ) or diag explain $made;
my @cmd_members = grep { m{\./(?:canary\.md|blog/2026/post\.md|lazysite/lazysite\.conf|lazysite/auth/\.secret)\z} } members($path);
my @mgr_members = grep { m{\./(?:canary\.md|blog/2026/post\.md|lazysite/lazysite\.conf|lazysite/auth/\.secret)\z} } members("$sa/lazysite/backups/$made->{name}");
ok( scalar(@cmd_members) >= 3, 'the command\'s archive holds the content, the conf and the auth store' ) or diag explain \@cmd_members;
is_deeply( \@cmd_members, \@mgr_members, 'and the same members as the manager\'s, in the same layout' );
is( ( $made->{name} =~ /\A(lazysite-full)-/ )[0], ( ( split m{/}, $path )[-1] =~ /\A(lazysite-full)-/ )[0], 'under the same name pattern' );

# ---- without --out it lands in the site's own backups, and the manager lists it ----
my ( $dout, $drc ) = run( undef, $^X, $CLI, 'backups', '--docroot', $sa, '--create-full' );
is( $drc, 0, 'backups --create-full with no --out exits 0' ) or diag $dout;
my ($dpath) = $dout =~ /^backup:\s+(\S+)\s*$/m;
like( $dpath // '', qr{\A\Q$sa\E/lazysite/backups/lazysite-full-}, 'by default it is in the site\'s lazysite/backups' );
my $listed = Lazysite::Manager::Backups::action_backup_list();
ok( scalar( grep { $_->{name} eq ( split m{/}, $dpath )[-1] } @{ $listed->{backups} } ),
    'and the manager\'s list shows it' ) or diag explain $listed;

# ---- --out inside what is archived is refused (exit 2), and nothing is made ----
require Lazysite::Private;
my %inside = (
    'the docroot'            => "$sa/exports",
    'the lazysite directory' => "$sa/lazysite/exports",
    'the private store'      => Lazysite::Private::private_root($sa) . '/exports',
);
for my $what ( sort keys %inside ) {
    my ( $o, $rc ) = run( undef, $^X, $CLI, 'backups', '--docroot', $sa, '--create-full', '--out', $inside{$what} );
    is( $rc, 2, "--out inside $what exits 2" ) or diag $o;
    like( $o, qr/inside the (?:docroot|lazysite directory|private store)/, "... and says which tree ($what)" );
    ok( !-e $inside{$what}, '... and the directory was not made' );
}
{
    symlink $sa, "$t/alias" or die $!;
    my ( $o, $rc ) = run( undef, $^X, $CLI, 'backups', '--docroot', $sa, '--create-full', '--out', "$t/alias/via-link" );
    is( $rc, 2, '--out reaching the docroot through a link is refused too' ) or diag $o;
    unlink "$t/alias";
}

# ---- usage and refusals: the CLI's own conventions ----
my ( $e1, $r1 ) = run( undef, $^X, $CLI, 'backups', '--docroot', $sa, '--out', $outdir );
is( $r1, 2, '--out without --create-full is a usage error (exit 2)' );
like( $e1, qr/--out .*--create-full/, 'and says why' );
my ( $e2, $r2 ) = run( undef, $^X, $CLI, 'backups', '--docroot', $sa, '--create-full', '--restore' );
is( $r2, 2, '--create-full with --restore is a usage error (exit 2)' );
my ( $e3, $r3 ) = run( { LAZYSITE_CLI_FAKE_ROOT => 1 }, $^X, $CLI, 'backups', '--docroot', $sa, '--create-full' );
isnt( $r3, 0, 'as root it is refused' );
like( $e3, qr/root/i, 'and says so' );
my ( $e4, $r4 ) = run( undef, $^X, $CLI, 'backups', '--docroot', "$t/no-such-site", '--create-full' );
is( $r4, 1, 'a docroot that is not there fails with exit 1' );
like( $e4, qr/--create-full/, 'naming the verb' );
my ( $help, $hr ) = run( undef, $^X, $CLI, 'help' );
like( $help, qr/--create-full \[--out DIR\]/, 'the help names the verb and its option' );

# ---- the round trip: destroy the site, restore the command's archive on both routes ----
my $kept = "$t/kept.tar.gz";
require File::Copy;
File::Copy::copy( $path, $kept ) or TestHelper::cannot_run("cannot keep the backup: $!");
remove_tree( dirname($sa), { safe => 0 } );
ok( !-e $sa, 'the site is destroyed' );

my ( $d1,    $c1 )   = fresh('r1');
my ( $r1out, $r1rc ) = run( undef, $^X, $INSTALL, '--restore-full', $kept, '--docroot', $d1,
    '--cgibin', $c1, '--domain', 'www.final.example', '--serving-group', $GROUP );
is( $r1rc, 0, 'tarball route: install.pl --restore-full of the command\'s archive exits 0' ) or diag $r1out;
is( slurp("$d1/canary.md"), $CANARY, 'tarball route: the content is back, byte for byte' );
ok( -f "$d1/blog/2026/post.md", 'tarball route: and a nested page' );
ok( -d "$d1/lazysite/auth",     'tarball route: and the auth store' );
my ( $k1, $k1rc ) = run( undef, $^X, $CHECK, '--docroot', $d1, '--cgibin', $c1, '--group', $GROUP );
like( $k1, qr/\b0 failure\(s\)/, 'tarball route: the restored site passes its own check' ) or diag $k1;

my ( $d2,    $c2 )   = fresh('r2');
my ( $r2out, $r2rc ) = run( undef, $^X, $CLI, 'backups', '--docroot', $d2, '--cgibin', $c2,
    '--restore-full', $kept, '--serving-group', $GROUP );
is( $r2rc, 0, 'package route: lazysite backups --restore-full of the command\'s archive exits 0' ) or diag $r2out;
is( slurp("$d2/canary.md"), $CANARY, 'package route: the content is back, byte for byte' );
ok( -d "$d2/lazysite/auth", 'package route: and the auth store' );

done_testing();

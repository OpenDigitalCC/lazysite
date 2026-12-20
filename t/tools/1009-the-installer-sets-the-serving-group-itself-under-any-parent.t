#!/usr/bin/perl
#
# SM1599: THE INSTALLER SETS THE SERVING GROUP AND THE SETGID BIT ITSELF.
#
# On the package route the site folder is the site user's own (`site:site`, 755 in a parent
# with no setgid), and provision and --restore-full laid the whole tree in the site user's
# group: the check failed 21 times and the restored site answered 500. The tarball route
# passed only because its parent folder was setgid to the serving group.
#
# The fixture is the one that discriminates: a parent that is NOT setgid and is owned by the
# test user's own primary group, a docroot in that primary group, and a serving group that is
# another group the user is in (`id -G`). Where the user is in no other group, the serving
# group is the primary one: the setgid bit is then the explicit act that is asserted (a
# parent with no setgid never gives it). Which group is chosen is asserted without any second
# group in t/tools/1012, which injects the groups.
use strict;
use warnings;
use Test::More;
use File::Copy     ();
use File::Find     ();
use File::Path     qw(make_path remove_tree);
use File::Basename qw(dirname);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_manifest_guard site_tempdir);

my $ROOT    = "$FindBin::Bin/../..";
my $INSTALL = "$ROOT/install.pl";
my $CHECK   = "$ROOT/tools/lazysite-check.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $INSTALL ) unless -f $INSTALL;
my $MF_GUARD = repo_manifest_guard();

my @gids    = split ' ', $);
my $primary = $gids[0];
my ($other) = grep { $_ != $primary } @gids[ 1 .. $#gids ];
my $serving = defined $other ? $other : $primary;
my $SERVING = getgrgid($serving) // $serving;

# A tree whose every level is the user's primary group, with no setgid anywhere.
my $t = site_tempdir() =~ s{/site/public_html\z}{}r;
chmod 0755, $t or die "chmod $t: $!";
sub fresh_site {
    my ($leaf) = @_;
    my $d = "$t/$leaf";
    make_path( "$d/public_html", "$d/cgi-bin" );
    chmod 0755, $d;
    chmod 0775, "$d/public_html";
    return ( "$d/public_html", "$d/cgi-bin" );
}

sub run {
    my (@cmd) = @_;
    my $r = TestHelper::run_child( \@cmd, stderr => 'merge' );
    return ( $r->{out}, $r->{status} >> 8 );
}

# Every path under $top that is not in the serving group, and every directory laid
# group-writable with no setgid bit (one the CGI would make files in under the wrong group).
sub strays {
    my ( $top, $skip ) = @_;
    my ( @wrong_group, @no_setgid );
    File::Find::find( {
            no_chdir => 1,
            wanted   => sub {
                my $p = $File::Find::name;
                return if $p eq $top || -l $p;
                return if $skip && $skip->($p);
                my @s = lstat $p;
                push @wrong_group, $p if $s[5] != $serving;
                push @no_setgid,   $p if -d _ && ( $s[2] & 0020 ) && !( $s[2] & 02000 );
            },
        },
        $top
    );
    return ( \@wrong_group, \@no_setgid );
}

# ---- provision ----
my ( $doc, $cgi ) = fresh_site('a');
is( ( stat "$t/a" )[5], $primary, 'the fixture parent is in the user\'s own primary group' );
ok( !( ( stat "$t/a" )[2] & 02000 ), 'and it has no setgid bit' );

my ( $pout, $prc ) = run( $^X, $INSTALL, '--mode', 'provision', '--docroot', $doc, '--cgibin', $cgi,
    '--domain', 'temp.example.com', '--serving-group', $SERVING );
is( $prc, 0, 'provision exits 0 (the site passes its own check)' ) or diag $pout;

subtest 'provision: everything laid is in the serving group, directories with setgid' => sub {
    my ( $wg, $ns ) = strays( $doc, undef );
    is_deeply( $wg, [], 'no path under the docroot is outside the serving group' ) or diag explain $wg;
    is_deeply( $ns, [], 'no group-writable directory lacks setgid' ) or diag explain $ns;
    my $lz = "$doc/lazysite";
    is( ( stat $lz )[5], $serving, 'lazysite/ is in the serving group' );
    ok( ( stat $lz )[2] & 02000, 'and setgid' );
    my $priv = "$doc-lazysite-private";
    is( ( stat $priv )[5], $serving, 'the private store beside the docroot is in the serving group' )
        if -d $priv;
};

subtest 'provision: the check reports 0 failures' => sub {
    my ( $out, $rc ) = run( $^X, $CHECK, '--docroot', $doc, '--cgibin', $cgi, '--group', $SERVING );
    like( $out, qr/\b0 failure\(s\)/, 'lazysite check reports 0 failures' ) or diag $out;
    is( $rc, 0, 'and exits 0' );
};

# ---- restore --restore-full into a tree of the same kind ----
open my $cf, '>', "$doc/canary.md" or die $!;
print {$cf} "---\ntitle: Canary\n---\n\nRESTORE-CANARY\n";
close $cf;
make_path("$doc/blog/2026");
open my $nf, '>', "$doc/blog/2026/post.md" or die $!;
print {$nf} "---\ntitle: Post\n---\n\nnested\n";
close $nf;

require Lazysite::Manager::Backups;
{
    no warnings 'once';
    $Lazysite::Manager::Backups::DOCROOT      = $doc;
    $Lazysite::Manager::Backups::LAZYSITE_DIR = "$doc/lazysite";
}
my $made = Lazysite::Manager::Backups::action_backup_create('full');
ok( $made->{ok}, 'a full backup is taken' ) or diag explain $made;
my $name = $made->{name} // '';
my $kept = "$t/kept";
make_path($kept);
File::Copy::copy( "$doc/lazysite/backups/$name", "$kept/$name" )
    or TestHelper::cannot_run("cannot copy the backup out: $!");
remove_tree( "$t/a", { safe => 0 } );

my ( $doc2, $cgi2 ) = fresh_site('b');
my ( $rout, $rrc ) = run( $^X, $INSTALL, '--restore-full', "$kept/$name", '--docroot', $doc2,
    '--cgibin', $cgi2, '--domain', 'www.final.example', '--serving-group', $SERVING );
is( $rrc, 0, '--restore-full exits 0 (the restored site passes its own check)' ) or diag $rout;

subtest 'restore: every extracted path is in the serving group, directories with setgid' => sub {
    ok( -f "$doc2/canary.md",         'the content came back' );
    ok( -f "$doc2/blog/2026/post.md", 'and a nested page' );
    my ( $wg, $ns ) = strays( $doc2, undef );
    is_deeply( $wg, [], 'no path under the docroot is outside the serving group' ) or diag explain $wg;
    is_deeply( $ns, [], 'no group-writable directory lacks setgid' ) or diag explain $ns;
    is( ( stat "$doc2/blog" )[5], $serving, 'a directory only the extraction made is in the serving group' );
    ok( !( ( stat "$doc2/lazysite/auth/.secret" )[5] != $serving ), 'the auth secret is in the serving group' )
        if -e "$doc2/lazysite/auth/.secret";
};

subtest 'restore: the check reports 0 failures' => sub {
    my ( $out, $rc ) = run( $^X, $CHECK, '--docroot', $doc2, '--cgibin', $cgi2, '--group', $SERVING );
    like( $out, qr/\b0 failure\(s\)/, 'lazysite check reports 0 failures' ) or diag $out;
    is( $rc, 0, 'and exits 0' );
};

# ---- a reinstall (any mode acting on an existing tree) with no group named follows the tree ----
subtest 'reinstall with no --serving-group keeps the tree\'s group on what it lays' => sub {
    chown -1, $serving, $doc2 or TestHelper::cannot_run("cannot give the docroot to the serving group: $!");
    my $gone = "$cgi2/lazysite-auth.pl";
    ok( unlink($gone), 'an engine file is removed so that the reinstall lays it again' );
    my ( $out, $rc ) = run( $^X, $INSTALL, '--mode', 'reinstall', '--docroot', $doc2, '--cgibin', $cgi2,
        '--health-check-by-caller' );
    isnt( $rc, 2, 'the reinstall is not refused for want of a group' ) or diag $out;
    ok( -f $gone, 'the file is laid again' );
    is( ( stat $gone )[5], ( stat $doc2 )[5], 'in the docroot\'s group' );
};

done_testing();

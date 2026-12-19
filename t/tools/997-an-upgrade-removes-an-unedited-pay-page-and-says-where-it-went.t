#!/usr/bin/perl
# SM1587: THE PAY PAGE LEFT THE STARTER, SO THE INSTALLER TREATS A SITE'S pay.md AS A FILE THAT LEFT THE
# MANIFEST, AND SAYS WHERE THE PAGE WENT.
#
# The manifest (T17) classifies extensions/payments/pages/pay.md under the payments extension and has no
# starter/pay.md, so a package without the extension leaves the page out whole. Against a site whose
# install state recorded a pay.md (as the last release laid it with --starter), an upgrade (T16):
#
#   * removes a pay.md never edited since it was installed, and prints a `MOVED PAGE` line that says
#     /pay is now the extension's page - with payments on, "the engine served it from the extension"; with payments
#     off, "no longer answers until the extension is turned on" (the filing's decision 3);
#   * a dry run lists the page as the extension's (with payments off, as removed because nothing would serve it), and removes nothing;
#   * keeps an edited pay.md, with the orphan warning, and prints no MOVED PAGE line;
#   * leaves a pay.md that was never in the recorded state, edited or not, and says nothing of it
#     (the filing's decision 4; UPGRADE.md names the case);
#   * says nothing of a removed page that no extension ships.
#
# The scenarios are run as a reinstall of this tree over a site whose state is made as the last release
# would have left it: the plan is the upgrade's (compute_plan, execute_plan); only the version check differs.
#
# Sabotage: drop the moved_to_extension step from compute_plan (the MOVED PAGE and dry-run assertions
# are red).
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use Digest::SHA    qw(sha256_hex);
use JSON::PP       ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root repo_manifest_guard site_tempdir run_child);

my $ROOT     = repo_root();
my $INSTALL  = "$ROOT/install.pl";
my $MF_GUARD = repo_manifest_guard();
my $GROUP    = getgrgid( $) + 0 ) // ( $) + 0 );

sub run {
    my ($cmd) = @_;
    my $r = run_child( $cmd, stderr => 'merge' );
    return ( $r->{out} // '', $r->{status} >> 8 );
}

sub spit { my ( $f, $c ) = @_; open my $fh, '>', $f or die "$f: $!"; print {$fh} $c; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return ''; local $/; return scalar <$fh> }

sub tag { return 'sha256:' . sha256_hex( $_[0] ) }

# A provisioned site (no starter), optionally with payments listed as on.
sub site {
    my (%o) = @_;
    my $d = site_tempdir();
    make_path( dirname($d) . '/cgi-bin' );
    my ( $out, $rc ) = run( [ $^X, $INSTALL, '--mode', 'provision', '--docroot', $d,
            '--cgibin', dirname($d) . '/cgi-bin', '--serving-group', $GROUP ] );
    is( $rc, 0, 'provisioned' ) or diag $out;
    ok( !-e "$d/pay.md", 'a new site has no pay.md' );
    if ( $o{on} ) {
        my $c = slurp("$d/lazysite/lazysite.conf");
        # the provisioned conf already has an `extensions:` block (the login rate limit): add to it
        unless ( $c =~ s{^extensions:\n}{extensions:\n  - extensions/payments.pl\n}m ) {
            $c .= "\n" unless $c =~ /\n\z/;
            $c .= "extensions:\n  - extensions/payments.pl\n";
        }
        spit( "$d/lazysite/lazysite.conf", $c );
    }
    return $d;
}

# What the last release left: a pay.md laid by the installer, its checksum in the state.
my $LAID = "---\nprovenance: lazysite-starter\nstarter_role: content\ntitle: Pay for your order\nauth: none\n---\n\nthe page as the last release shipped it\n";

sub lay_pay {
    my ( $d, %o ) = @_;
    my $f = "$d/pay.md";
    spit( $f, $LAID );
    unless ( $o{no_state} ) {
        my $sf = "$d/lazysite/.install-state.json";
        my $st = JSON::PP->new->decode( slurp($sf) );
        $st->{files}{$f} = tag($LAID);
        spit( $sf, JSON::PP->new->canonical->pretty->encode($st) );
    }
    spit( $f, $LAID . "\nOUR OWN WORDS\n" ) if $o{edit};
    return $f;
}

sub reinstall {
    my ( $d, @more ) = @_;
    return run( [ $^X, $INSTALL, '--mode', 'reinstall', '--docroot', $d, '--cgibin', dirname($d) . '/cgi-bin', '--serving-group', $GROUP, @more ] );
}

subtest 'T17 the manifest has the page under the payments extension and no starter pay.md' => sub {
    my $mf = JSON::PP->new->decode( slurp("$ROOT/release-manifest.json") );
    my ($e) = grep { $_->{path} eq 'extensions/payments/pages/pay.md' } @{ $mf->{files} };
    ok( $e, 'extensions/payments/pages/pay.md is in the manifest' ) or return;
    is( $e->{extension}, 'payments', 'marked as the payments extension\'s, so a package without it leaves it out whole' );
    like( $e->{install_to}, qr{\A\{DOCROOT\}/\.\./extensions/payments/pages/pay\.md\z}, 'installed beside the descriptor, not into the content root' );
    ok( !$e->{starter}, 'and is no starter page' );
    ok( !( grep { $_->{path} eq 'starter/pay.md' } @{ $mf->{files} } ), 'starter/pay.md is not in the manifest' );
};

subtest 'T16 payments off: an unedited pay.md is removed and the output says /pay goes' => sub {
    my $d = site();
    my $f = lay_pay($d);
    my ( $out, $rc ) = reinstall( $d, '--dry-run' );
    is( $rc, 0, 'dry run' ) or diag $out;
    ok( -f $f, 'a dry run removes nothing' );
    like( $out, qr{\Q$f\E \(now the 'payments' extension's page: removed after the upgrade, as the extension is off and nothing would serve it\)}, 'and lists the page as the extension\'s' );
    ( $out, $rc ) = reinstall($d);
    cmp_ok( $rc, '!=', 1, 'reinstalled (exit 4 is the health check of a bare test site)' ) or diag $out;
    ok( !-e $f, 'the unedited pay.md is removed' );
    like( $out, qr{MOVED PAGE: /pay was a page of this site and is now the 'payments' extension's, which is off: /pay no longer answers until the extension is turned on}, 'and the output says /pay goes' );
};

subtest 'T16 payments on: removed, and the output says the extension serves it' => sub {
    my $d = site( on => 1 );
    my $f = lay_pay($d);
    my ( $out, $rc ) = reinstall($d);
    cmp_ok( $rc, '!=', 1, 'reinstalled (exit 4 is the health check of a bare test site)' ) or diag $out;
    ok( !-e $f, 'the unedited pay.md is removed' );
    like( $out, qr{MOVED PAGE: /pay was a page of this site and is now the 'payments' extension's, which is on: the engine served it from the extension}, 'and says the extension serves it' );
    unlike( $out, qr/which is off/, 'and not that it is off' );
};

subtest 'T16 an edited pay.md is kept with the orphan warning, and no MOVED PAGE line' => sub {
    my $d = site();
    my $f = lay_pay( $d, edit => 1 );
    my ( $out, $rc ) = reinstall($d);
    cmp_ok( $rc, '!=', 1, 'reinstalled (exit 4 is the health check of a bare test site)' ) or diag $out;
    ok( -f $f, 'the edited page is kept' );
    like( slurp($f), qr/OUR OWN WORDS/, '...unchanged' );
    like( $out, qr{orphan \(edited post-install, left in place\): \Q$f\E}, 'with the orphan warning' );
    unlike( $out, qr/MOVED PAGE/, 'and no moved-page line: the site\'s own page keeps serving' );
};

subtest 'T16 a pay.md with no recorded state is left in place, and not mentioned' => sub {
    my $d = site();
    my $f = lay_pay( $d, no_state => 1 );
    my ( $out, $rc ) = reinstall($d);
    cmp_ok( $rc, '!=', 1, 'reinstalled (exit 4 is the health check of a bare test site)' ) or diag $out;
    ok( -f $f, 'left in place, though its bytes are as laid' );
    is( slurp($f), $LAID, '...unchanged' );
    unlike( $out, qr/MOVED PAGE|orphan/, 'and the upgrade says nothing of it' );
};

subtest 'a removed page that no extension ships says nothing of an extension' => sub {
    my $d = site();
    my $f = "$d/gone-page.md";
    spit( $f, "---\ntitle: Gone\n---\n\nbody\n" );
    my $sf = "$d/lazysite/.install-state.json";
    my $st = JSON::PP->new->decode( slurp($sf) );
    $st->{files}{$f} = tag( slurp($f) );
    spit( $sf, JSON::PP->new->canonical->pretty->encode($st) );
    my ( $out, $rc ) = reinstall($d);
    cmp_ok( $rc, '!=', 1, 'reinstalled (exit 4 is the health check of a bare test site)' ) or diag $out;
    ok( !-e $f, 'the unedited page is removed, as any is' );
    unlike( $out, qr/MOVED PAGE/, 'with no moved-page line' );
};

done_testing;

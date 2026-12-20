#!/usr/bin/perl
#
# SM1599: A SITE USER OUTSIDE THE SERVING GROUP IS REFUSED BEFORE ANYTHING IS LAID.
#
# A process that is not root can give a file only to a group it is in. Provision and
# --restore-full used to finish with 21 failures; they now stop first, lay nothing, and
# print the one root command that fixes it (`usermod -aG GROUP USER`). A group the user is in
# is not refused, and a group that does not exist is named as such.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_manifest_guard site_tempdir);

my $ROOT    = "$FindBin::Bin/../..";
my $INSTALL = "$ROOT/install.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $INSTALL ) unless -f $INSTALL;
my $MF_GUARD = repo_manifest_guard();

TestHelper::cannot_run('this test is for a site user, not root') if $> == 0;

# A named group this user is not in.
my %mine = map { $_ => 1 } split ' ', $);
my $outside;
setgrent();
while ( my @g = getgrent() ) {
    next if $mine{ $g[2] };
    $outside = $g[0];
    last;
}
endgrent();
TestHelper::cannot_run('this host has no group the test user is outside of') unless defined $outside;
my $user = getpwuid($>) // $>;

my $t = site_tempdir() =~ s{/site/public_html\z}{}r;
make_path( "$t/site/public_html", "$t/site/cgi-bin" );
my ( $doc, $cgi ) = ( "$t/site/public_html", "$t/site/cgi-bin" );

sub run {
    my (@cmd) = @_;
    my $r = TestHelper::run_child( \@cmd, stderr => 'merge' );
    return ( $r->{out}, $r->{status} >> 8 );
}

sub laid {
    my ($d) = @_;
    return -e "$d/lazysite" || -e "$d-lazysite" || -e "$d/index.md" || -e "$d/lazysite/.install-state.json";
}

my ( $out, $rc ) = run( $^X, $INSTALL, '--mode', 'provision', '--docroot', $doc, '--cgibin', $cgi,
    '--domain', 'x.example', '--serving-group', $outside );
is( $rc, 2, 'provision with a serving group the user is not in is refused (2)' ) or diag $out;
like( $out, qr/usermod -aG \Q$outside\E \Q$user\E\b/, 'it prints the one root command that fixes it' );
like( $out, qr/\bNothing was changed\b/,              'and says nothing was changed' );
ok( !laid($doc), 'nothing was laid in the docroot' );
my @cg = glob("$cgi/*");
is( scalar @cg, 0, 'nor in cgi-bin' );

# A tarball to restore: the refusal comes before the extraction, so any finished archive will do.
my $stage = "$t/stage";
make_path("$stage/lazysite");
open my $cf, '>', "$stage/lazysite/lazysite.conf" or die $!;
print {$cf} "domain: x.example\n";
close $cf;
my ( $tout, $trc ) = run( 'tar', '-czf', "$t/b.tar.gz", '-C', $stage, '.' );
is( $trc, 0, 'a small backup archive is made' ) or diag $tout;

my $doc2 = "$t/restored/public_html";
my ( $rout, $rrc ) = run( $^X, $INSTALL, '--restore-full', "$t/b.tar.gz", '--docroot', $doc2,
    '--cgibin', "$t/restored/cgi-bin", '--serving-group', $outside );
is( $rrc, 2, '--restore-full with a serving group the user is not in is refused (2)' ) or diag $rout;
like( $rout, qr/usermod -aG \Q$outside\E \Q$user\E\b/, 'it prints the same command' );
ok( !-e $doc2 && !-e "$t/restored", 'and nothing was made: no docroot, no cgi-bin' );

my ( $gout, $grc ) = run( $^X, $INSTALL, '--mode', 'provision', '--docroot', $doc, '--cgibin', $cgi,
    '--serving-group', 'no-such-group-sm1599' );
is( $grc, 2, 'a group that does not exist is refused too' );
like( $gout, qr/not a group on this host/, 'and named as such' );
ok( !laid($doc), 'with nothing laid' );

done_testing();

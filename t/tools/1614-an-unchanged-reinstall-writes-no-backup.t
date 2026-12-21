#!/usr/bin/perl
# SM1625: an install that would not change any file writes no pre-upgrade backup.
#
# The container reinstalls every site at its first start after a container start (ruling 205),
# and install.pl took a backup on every non-fresh run: 890 backups of 1.1 MB for 387 sites that
# were already at the image's version. The backup is of the recorded files as they are before
# the run lays over them; a same-version reinstall that writes no file leaves them as they were.
#
# Three runs on one site, each counting the files in lazysite/backups/:
#   1. a same-version reinstall of an untouched site: no new file, and the output says why;
#   2. the same with one shipped code file edited (the reinstall restores it): one backup;
#   3. an upgrade (the recorded version is older): one backup.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP   qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_manifest_guard serviceable_docroot);

my $ROOT     = "$FindBin::Bin/../..";
my $INSTALL  = "$ROOT/install.pl";
my $MF_GUARD = repo_manifest_guard();
TestHelper::cannot_run("install.pl is missing: $INSTALL") unless -f $INSTALL;

my $dir = tempdir( 'lazysite-sm1625-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
serviceable_docroot("$dir/site");
make_path("$dir/cgi-bin");
my $docroot = "$dir/site";
my $cgibin  = "$dir/cgi-bin";
my $state_f = "$docroot/lazysite/.install-state.json";
my $bdir    = "$docroot/lazysite/backups";

sub install {
    my ( $mode, @extra ) = @_;
    local $ENV{PERL5LIB};
    delete $ENV{PERL5LIB};
    my $r = TestHelper::run_child(
        [   $^X, $INSTALL, '--mode', $mode, '--docroot', $docroot, '--cgibin', $cgibin,
            '--serving-group', ( getgrgid( $) + 0 ) // ( $) + 0 ) ), @extra,
        ],
        stderr => 'merge',
    );
    return ( $r->{status} >> 8, $r->{out} );
}

sub backups { my @b = sort glob("$bdir/lazysite-backup-*.tar.gz"); return \@b }
sub nbackups { return scalar @{ backups() } }

sub wait_past_newest_backup_second {
    require Time::HiRes;
    require POSIX;
    my ($newest) = sort { $b cmp $a } map { m{lazysite-backup-(\d{8}-\d{6})-} ? $1 : () } @{ backups() };
    return unless defined $newest;
    Time::HiRes::sleep(0.05) while POSIX::strftime( '%Y%m%d-%H%M%S', gmtime ) le $newest;
    return;
}

my ( $rc0, $out0 ) = install( 'provision', '--starter' );
is( $rc0, 0, 'the site is provisioned' ) or diag $out0;
is( nbackups(), 0, 'a fresh install writes no backup' );

# ---- 1. same version, nothing changed ----
my ( $rc1, $out1 ) = install('reinstall');
is( $rc1, 0, 'an unchanged reinstall exits 0' ) or diag $out1;
is( nbackups(), 0, 'it writes no backup' ) or diag $out1;
like( $out1, qr/Backup: skipped - .*no file/, 'and says it skipped the backup, and why' );
unlike( $out1, qr/^Backup: \S+\.tar\.gz/m, 'and names no backup file' );

# A second one, as the next container start would run.
my ( $rc1b, $out1b ) = install('reinstall');
is( $rc1b, 0, 'a second unchanged reinstall exits 0' );
is( nbackups(), 0, 'and still writes none' );

# ---- 2. same version, one shipped code file edited ----
my $state = decode_json( do { open my $f, '<', $state_f or die $!; local $/; <$f> } );
my ($code) = grep { m{/lazysite-processor\.pl\z} || m{/lib/Lazysite/Util\.pm\z} } sort keys %{ $state->{files} };
TestHelper::cannot_run('the state records no engine file to edit') unless defined $code;
open my $ef, '>>', $code or die "$code: $!";
print {$ef} "# edited by the SM1625 test\n";
close $ef;

my ( $rc2, $out2 ) = install('reinstall');
is( $rc2, 0, 'a reinstall over an edited shipped file exits 0' ) or diag $out2;
is( nbackups(), 1, 'it writes one backup' ) or diag $out2;
like( $out2, qr/^Backup: \S+lazysite-backup-\S+\.tar\.gz/m, 'and names it' );
unlike( $out2, qr/Backup: skipped/, 'and does not say it skipped' );

# ---- 3. an upgrade ----
$state = decode_json( do { open my $f, '<', $state_f or die $!; local $/; <$f> } );
$state->{version} = '0.0.1';
open my $sf, '>', $state_f or die $!;
print {$sf} encode_json($state);
close $sf;
wait_past_newest_backup_second();

my ( $rc3, $out3 ) = install( 'upgrade', '--force' );
is( $rc3, 0, 'an upgrade exits 0' ) or diag $out3;
is( nbackups(), 2, 'it writes exactly one more backup' ) or diag $out3;
unlike( $out3, qr/Backup: skipped/, 'and does not say it skipped' );

done_testing;

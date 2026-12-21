#!/usr/bin/perl
# SM1625: an install that would not change any file writes no pre-upgrade backup.
#
# The container reinstalls every site at its first start after a container start (ruling 205),
# and install.pl took a backup on every non-fresh run: 890 backups of 1.1 MB for 387 sites that
# were already at the image's version. The backup is of the recorded files as they are before
# the run lays over them; a same-version reinstall that writes no file leaves them as they were.
#
# Two sites are run the two ways the installer is called: its own engine (the tarball route) and
# `--engine shared` with no --force (the container's call, entrypoint.sh). Each is counted by the
# files in lazysite/backups/ after a reinstall that:
#   - changes nothing                            -> none, and the output says it skipped, and why;
#   - finds a shipped site file edited           -> one;
#   - finds a shipped site file missing          -> one (with and without its state entry);
#   - removes an orphan the image no longer ships -> one;
#   - has a once-step to record, or a retired conf key to convert (steps after the plan can
#     rewrite tracked site files)                -> one.
# And an upgrade (the recorded version is older) takes one.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP   qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper    qw(repo_manifest_guard serviceable_docroot);
use PreRenameSite qw(new_site);
use PayloadStage  qw(make_stage make_writable);

my $ROOT     = "$FindBin::Bin/../..";
my $INSTALL  = "$ROOT/install.pl";
my $MF_GUARD = repo_manifest_guard();
TestHelper::cannot_run("install.pl is missing: $INSTALL") unless -f $INSTALL;

# The container's engine is an image the sites share: staged as t/tools/391 does.
my $IMAGE = make_stage( $MF_GUARD->path, image => 1 );
END { make_writable($IMAGE) if $IMAGE }


sub slurp { my ($p) = @_; open my $f, '<', $p or die "$p: $!"; local $/; return scalar <$f> }

sub spit {
    my ( $p, $c ) = @_;
    open my $f, '>', $p or die "$p: $!";
    print {$f} $c;
    close $f;
    return;
}

sub run_site {
    my ( $label, $shared ) = @_;
    my ( $docroot, $cgibin, $installer, @engine );
    if ($shared) {
        ( $docroot, undef, undef ) = new_site();
        $cgibin    = $IMAGE;
        $installer = "$IMAGE/install.pl";
        @engine    = ( '--engine', 'shared', '--health-check-by-caller' );
    }
    else {
        my $dir = tempdir( 'lazysite-sm1625-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
        serviceable_docroot("$dir/site");
        make_path("$dir/cgi-bin");
        $docroot   = "$dir/site";
        $cgibin    = "$dir/cgi-bin";
        $installer = $INSTALL;
    }
    my $state_f = "$docroot/lazysite/.install-state.json";
    my $bdir    = "$docroot/lazysite/backups";
    my $group   = getgrgid( $) + 0 ) // ( $) + 0 );
    my $asset   = "$docroot/assets/lazysite-app.js";

    my $install = sub {
        my ( $mode, @extra ) = @_;
        local $ENV{PERL5LIB};
        delete $ENV{PERL5LIB};
        my $r = TestHelper::run_child(
            [   $^X, $installer, '--mode', $mode, '--docroot', $docroot, '--cgibin', $cgibin,
                '--serving-group', $group, @engine, @extra,
            ],
            stderr => 'merge',
        );
        return ( $r->{status} >> 8, $r->{out} );
    };
    my $count = sub { my @b = glob("$bdir/lazysite-backup-*.tar.gz"); return scalar @b };
    my $wait  = sub {
        require Time::HiRes;
        require POSIX;
        my ($newest) = sort { $b cmp $a } map { m{lazysite-backup-(\d{8}-\d{6})-} ? $1 : () }
            glob("$bdir/lazysite-backup-*.tar.gz");
        return unless defined $newest;
        Time::HiRes::sleep(0.05) while POSIX::strftime( '%Y%m%d-%H%M%S', gmtime ) le $newest;
        return;
    };
    my $state = sub { return decode_json( slurp($state_f) ) };
    my $save  = sub { spit( $state_f, JSON::PP->new->canonical->encode( $_[0] ) ) };

    # One reinstall; $want is the number of backup files that must be added.
    my $step = sub {
        my ( $name, $want ) = @_;
        my $before = $count->();
        $wait->();
        my ( $rc, $out ) = $install->('reinstall');
        is( $rc, 0, "$label: $name: exits 0" ) or diag $out;
        is( $count->() - $before, $want, "$label: $name: $want backup(s)" ) or diag $out;
        if ( $want == 0 ) {
            like( $out, qr/Backup: skipped - .*no file/, "$label: $name: says it skipped, and why" );
            unlike( $out, qr/^Backup: \S+\.tar\.gz/m, "$label: $name: names no backup file" );
        }
        else {
            like( $out, qr/^Backup: \S+lazysite-backup-\S+\.tar\.gz/m, "$label: $name: names the backup" );
            unlike( $out, qr/Backup: skipped/, "$label: $name: does not say it skipped" );
        }
        return;
    };

    my ( $rc0, $out0 ) = $install->( 'provision', '--starter' );
    is( $rc0, 0, "$label: the site is provisioned" ) or diag $out0;
    is( $count->(), 0, "$label: a fresh install writes no backup" );
    ok( -f $asset, "$label: a shipped site file to work on" );

    # Retention keeps three; the counts below need every backup kept.
    spit( "$docroot/lazysite/lazysite.conf", slurp("$docroot/lazysite/lazysite.conf") . "\nbackup_retention: 0\n" );

    $step->( 'unchanged', 0 );
    $step->( 'unchanged again', 0 );

    open my $ef, '>>', $asset or die "$asset: $!";
    print {$ef} "// edited by the SM1625 test\n";
    close $ef;
    $step->( 'a shipped site file edited', 1 );

    unlink $asset or die "$asset: $!";
    $step->( 'a shipped site file removed', 1 );
    ok( -f $asset, "$label: and the reinstall put it back" );

    my $st = $state->();
    delete $st->{files}{$asset};
    $save->($st);
    unlink $asset or die "$asset: $!";
    $step->( 'a shipped site file missing and unrecorded (an install step)', 1 );

    my $orphan = "$docroot/old-page-the-image-dropped.md";
    spit( $orphan, "---\ntitle: Old\n---\nold\n" );
    $st = $state->();
    $st->{files}{$orphan} = 'sha256:' . do { require Digest::SHA; Digest::SHA::sha256_hex( slurp($orphan) ) };
    $save->($st);
    $step->( 'an orphan the image no longer ships (a remove step)', 1 );
    ok( !-e $orphan, "$label: and the orphan was removed" );

    $st = $state->();
    $st->{once} = [ grep { $_ ne 'address-profiles-converted' } @{ $st->{once} || [] } ];
    $save->($st);
    $step->( 'a once-step not yet recorded', 1 );
    $step->( 'and, once recorded, unchanged', 0 );

    my $conf = "$docroot/lazysite/lazysite.conf";
    spit( $conf, slurp($conf) . "\ndb_render_raw: false\n" );
    $step->( 'a retired conf key to convert', 1 );
    unlike( slurp($conf), qr/^db_render_raw/m, "$label: and it was converted" );
    $step->( 'and, converted, unchanged', 0 );

    # An upgrade, the one case that always backs up.
    $st = $state->();
    $st->{version} = '0.0.1';
    $save->($st);
    my $before = $count->();
    $wait->();
    my ( $rc3, $out3 ) = $install->( 'upgrade', '--force' );
    is( $rc3, 0, "$label: an upgrade exits 0" ) or diag $out3;
    is( $count->() - $before, 1, "$label: and writes exactly one backup" ) or diag $out3;
    unlike( $out3, qr/Backup: skipped/, "$label: and does not say it skipped" );
    return;
}

run_site( 'own engine', 0 );
run_site( 'shared engine', 1 );

done_testing;

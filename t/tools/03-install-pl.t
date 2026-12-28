#!/usr/bin/perl
# D021c: tests for install.pl. Each subtest spins up a temp docroot
# and cgibin, runs install.pl against the live release-manifest.json
# at the repo root, and inspects the resulting filesystem.
#
# The release-manifest.json baseline is whatever's checked in. Tests
# avoid assumptions about exact file counts by using relative
# comparisons and spot-checks.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path remove_tree);
use File::Temp     qw(tempdir);
use File::Basename qw(basename dirname);
use File::Copy     qw();
use Digest::SHA    qw(sha256_hex);
use JSON::PP       qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_manifest_guard serviceable_docroot);
use FlakeLog   qw(record_outcome);

# This file failed ONCE inside a combined lint+tools run and passed standalone
# and on the two runs after it (2026-08-14). One unreproducible failure is an
# anecdote that decays; recorded outcomes accumulate into a rate somebody can
# act on. Off unless LAZYSITE_FLAKE_LOG is set - see t/lib/FlakeLog.pm.
#
# Two things this END block must get right, both learned by getting them wrong:
# `local $?`, because the open/close inside it otherwise CLOBBERS the exit
# status and turns a passing file into a failing one; and asking Test::More's
# builder rather than reading $?, because END blocks run LIFO and Test::More's
# own END - the one that computes the status - is registered first and so runs
# LAST. At this point $? is not yet the verdict.
END {
    local $?;
    my $passing = eval { Test::More->builder->is_passing } ? 1 : 0;
    record_outcome(
        name   => 't/tools/03-install-pl.t',
        ok     => $passing,
        detail => ( $passing ? '' : 'assertions failed' ),
    );
}

my $ROOT    = "$FindBin::Bin/../..";
my $INSTALL = "$ROOT/install.pl";
# SM269 phase 1: the guard OWNS the shared repo-root manifest - it locks,
# builds if absent, and removes at scope end only if it built it. Six tests
# used to carry their own copy of that lifecycle, which is what kept racing.
my $MF_GUARD = repo_manifest_guard();

my $MANIFEST = "$ROOT/release-manifest.json";
my $BUILD_MF = "$ROOT/tools/build-manifest.pl";

die "install.pl not found at $INSTALL" unless -f $INSTALL;

# SM065: release-manifest.json is no longer tracked (it ships only
# in release tarballs). install.pl at the repo root needs a
# manifest alongside it to run. Generate one on demand so the test
# exercises a freshly-built catalogue against the current working
# tree.
#
# The file is gitignored, but if we create it during the test run
# we also delete it at END so rsync-based commit flows don't pick
# up a phantom "modified" manifest for a file that should be absent
# on main. Track whether WE built it so we don't nuke an operator's
# locally-generated copy.

sub fresh_docroot {
    my $dir = tempdir( 'lazysite-install-test-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    serviceable_docroot("$dir/site");
    make_path("$dir/cgi-bin");
    return ( "$dir/site", "$dir/cgi-bin", $dir );
}

# A site that has had its ordinary first install, for the subtests whose first
# install is only where they start (the ones that assert on a first install run
# their own, above and below). The install is run ONCE, into a directory of this
# file's own, and put back from a tarball for each subtest that asks - a fresh
# install is about two seconds and thirty subtests began with one. The state
# file names files by absolute path, so the tree is restored to the SAME path
# each time rather than copied elsewhere. Subtests run one after another, so one
# path serves them all; it is emptied before every restore.
my ( $FX, $FX_TAR );
sub installed_docroot {
    if ( !defined $FX ) {
        $FX = tempdir( 'lazysite-install-fx-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
        serviceable_docroot("$FX/site");
        make_path("$FX/cgi-bin");
        my ( $rc, $out ) = run_install( '--docroot', "$FX/site", '--cgibin', "$FX/cgi-bin" );
        die "the shared first install failed ($rc):\n$out" if $rc != 0;
        $FX_TAR = "$FX.tar";
        system( 'tar', '-C', $FX, '-cpf', $FX_TAR, '.' ) == 0 or die "tar of the shared install: $?";
    }
    else {
        remove_tree( "$FX/site", "$FX/cgi-bin" );
        die "the shared install's tree was not emptied" if -e "$FX/site" || -e "$FX/cgi-bin";
        system( 'tar', '-C', $FX, '-xpf', $FX_TAR ) == 0 or die "restore of the shared install: $?";
    }
    return ( "$FX/site", "$FX/cgi-bin", $FX );
}
END { unlink $FX_TAR if defined $FX_TAR }

# Two installs inside one second give one backup name (the name carries the
# second it was made in). Waits until the clock has passed the newest backup's
# second - which an install taking two seconds has nearly always done already -
# instead of a blind one-second sleep after each.
sub wait_for_a_new_backup_name {
    my ($docroot) = @_;
    require Time::HiRes;
    require POSIX;
    my ($newest) = sort { $b cmp $a }
        map { m{lazysite-backup-(\d{8}-\d{6})-} ? $1 : () } glob("$docroot/lazysite/backups/lazysite-backup-*.tar.gz");
    return unless defined $newest;
    Time::HiRes::sleep(0.05) while POSIX::strftime( '%Y%m%d-%H%M%S', gmtime ) le $newest;
    return;
}

# SM1625: a reinstall that would write no file takes no backup. The subtests below that need
# one edit a shipped code file first, so the reinstall restores it and has something to protect.
sub edit_engine_file {
    my ($cgibin) = @_;
    open my $fh, '>>', "$cgibin/lazysite-processor.pl" or die "edit_engine_file: $!";
    print {$fh} "# edited by the test\n";
    close $fh;
    return;
}

sub run_install {
    my @args = @_;
    # SM767: `prove -l` lends every child PERL5LIB=lib; production runs the
    # installer from a tarball with no lib in @INC. Run it as production does,
    # so a `require Lazysite::` in install.pl fails HERE and not on a host.
    local $ENV{PERL5LIB};
    delete $ENV{PERL5LIB};
    push @args, _mode_for(@args);

    # SM933 PR1: the install ends by running the health check, which compares the
    # tree against the group the web server runs as (www-data by default). A
    # fixture tree belongs to the test user's group, so every install here would
    # otherwise report group findings that are true of the fixture and false of a
    # real site - and the install would return 4. Named once, for all 71 call
    # sites, the same way t/tools/04-check.t passes --group.
    push @args, '--serving-group', ( getgrgid( $) + 0 ) // ( $) + 0 ) );
    my $cmd  = join ' ', map { quotemeta } $^X, $INSTALL, @args;
    my $out  = `$cmd 2>&1`;
    return ( $? >> 8, $out );
}

# SM892: THE DECLARATION THIS FILE'S 71 CALL SITES DO NOT MAKE.
#
# install.pl used to pick fresh / reinstall / upgrade from the state on disk,
# and every subtest below was written against that: the first install in a
# subtest is a provision, a second one at the same version is a reinstall, and
# one after a backdated state file is an upgrade. The mode is now declared by
# the caller, so these calls would all be refused for not declaring one.
#
# This derives what each call MEANT, from the same two facts install.pl used to
# read - so every subtest keeps the meaning it was written with, and the churn
# is one helper rather than seventy-one edits.
#
# IT IS NOT AN EXAMPLE TO FOLLOW, and it is deliberately here rather than in
# the product: inferring the mode is the thing SM892 removed. What guards
# against install.pl inferring again is t/tools/85, which asserts that
# provision refuses an installed site and upgrade refuses an empty one. A call
# that passes its own --mode is left alone, which is how a test states an
# intent that this cannot derive.
sub _mode_for {
    my @args = @_;
    return () if grep { $_ eq '--mode' } @args;

    # Only an install run needs one; --restore, --list-backups, --channel-check
    # and friends return before the mode is consulted.
    my %standalone = map { $_ => 1 }
        qw(--restore --list-backups --channel-check --restore-full --channel --policy);
    return () if grep { $standalone{$_} } @args;

    my ($docroot);
    for my $i ( 0 .. $#args - 1 ) {
        $docroot = $args[ $i + 1 ] if $args[$i] eq '--docroot';
    }
    return () unless defined $docroot;

    my $state = "$docroot/lazysite/.install-state.json";
    # SM1285: a provision here asks for the starter pages, which this file's
    # seed and backup subtests are about; a new site gets none without it.
    return ( '--mode', 'provision', '--starter' ) unless -f $state;

    open my $fh, '<', $state or return ( '--mode', 'provision', '--starter' );
    my $json = do { local $/; <$fh> };
    close $fh;
    my ($have) = $json =~ /"version"\s*:\s*"([^"]+)"/;

    open my $mf, '<', "$ROOT/release-manifest.json" or return ( '--mode', 'reinstall' );
    my $mjson = do { local $/; <$mf> };
    close $mf;
    my ($to) = $mjson =~ /"version"\s*:\s*"([^"]+)"/;

    return ( '--mode',
        ( defined $have && defined $to && $have eq $to ) ? 'reinstall' : 'upgrade' );
}

sub sha_file {
    my ($p) = @_;
    return '' unless -f $p;
    open my $fh, '<:raw', $p or return '';
    my $d = Digest::SHA->new('sha256');
    $d->addfile($fh);
    close $fh;
    return 'sha256:' . $d->hexdigest;
}

sub load_state {
    my ($docroot) = @_;
    my $path = "$docroot/lazysite/.install-state.json";
    return undef unless -f $path;
    open my $fh, '<:raw', $path or return undef;
    my $text = do { local $/; <$fh> };
    close $fh;
    return decode_json($text);
}

sub load_manifest {
    open my $fh, '<:raw', $MANIFEST or die $!;
    my $text = do { local $/; <$fh> };
    close $fh;
    return decode_json($text);
}

my $manifest = load_manifest();

# --- 1. Fresh install ---

subtest 'fresh install: manifest applied, state written, SHAs match' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc,      $out )    = run_install(
        '--docroot', $docroot, '--cgibin', $cgibin,
    );
    is( $rc, 0, 'exit 0' ) or diag $out;

    ok( -f "$docroot/lazysite/.install-state.json", 'state file written' );
    my $state = load_state($docroot);
    is( $state->{schema_version}, '1',                  'schema_version' );
    is( $state->{version},        $manifest->{version}, 'version matches manifest' );
    ok( scalar keys %{ $state->{files} } > 50, 'state has many files' );

    # Spot-check a code file and a seed file
    my $proc = "$cgibin/lazysite-processor.pl";
    ok( -f $proc, 'processor installed' );
    is( $state->{files}{$proc}, sha_file($proc), 'processor SHA in state' );

    my $index = "$docroot/index.md";
    ok( -f $index, 'index.md installed' );
    is( $state->{files}{$index}, sha_file($index), 'index.md SHA in state' );
};

# Runtime dirs must be setgid + group-writable so the www-data CGI can write
# them (the auth dir is the one that broke "add user: Permission denied"). The
# file-install pass creates these dirs first, so install.pl must apply the
# declared runtime mode on a fresh install even though the dir already exists.
subtest 'fresh install: runtime dirs are setgid + group-writable' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc,      $out )    = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc, 0, 'exit 0' ) or diag $out;

    my %want = (
        'lazysite/auth'          => 02770,    # private: no world access
        'lazysite/cache'         => 02775,
        'lazysite/logs'          => 02775,
        'lazysite/manager/locks' => 02775,
        'lazysite/layouts'       => 02775,
    );
    for my $rel ( sort keys %want ) {
        my $got = ( stat "$docroot/$rel" )[2] & 07777;
        is( $got, $want{$rel}, sprintf( '%s is %04o (setgid + group-write)', $rel, $want{$rel} ) );
    }
    is( ( ( stat "$docroot/lazysite/auth" )[2] & 07 ), 0, 'auth dir has no world bits' );
};

# --- 2. Upgrade with no edits: all overwritten, state refreshed ---

subtest 'upgrade (same version), no edits: all overwritten, state refreshed' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc1, undef ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc1, 0, 'fresh ok' );
    my $state1 = load_state($docroot);

    my ( $rc2, $out2 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc2, 0, 'reinstall exit 0' ) or diag $out2;

    like( $out2, qr/Installed:\s*0/,   'nothing new installed' );
    like( $out2, qr/Overwrote:\s*\d+/, 'files overwrote' );
    like( $out2, qr/Preserved:\s*0/,   'nothing preserved' );
    like( $out2, qr/Removed:\s*0/,     'nothing removed' );
    like( $out2, qr/Backup:/,          'backup path shown' );

    my $state2 = load_state($docroot);
    is_deeply( [ sort keys %{ $state2->{files} } ],
        [ sort keys %{ $state1->{files} } ],
        'file set unchanged' );
};

# --- 3. Seed edited: preserve; code edited: overwrite ---

subtest 'seed edited preserved; code edited overwritten' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();

    # Edit a seed file
    my $seed_path = "$docroot/contact.md";
    open my $sfh, '>>', $seed_path or die $!;
    print $sfh "\n# operator edit\n";
    close $sfh;
    my $seed_after_edit_sha = sha_file($seed_path);

    # Edit a code file
    my $code_path = "$cgibin/lazysite-processor.pl";
    open my $cfh, '>>', $code_path or die $!;
    print $cfh "\n# operator edit\n";
    close $cfh;

    my ( $rc, $out ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc, 0, 'reinstall exit 0' ) or diag $out;

    like( $out, qr/Preserved:\s*1/,   'one preserved' );
    like( $out, qr/Overwrote:/,       'overwrote count' );
    like( $out, qr{- \Q$seed_path\E}, 'seed path listed as preserved' );

    is( sha_file($seed_path), $seed_after_edit_sha,
        'seed file disk content unchanged' );
    unlike( slurp($code_path), qr/# operator edit/,
        'code file overwritten (operator edit gone)' );
};

# --- 4. File removed from manifest (simulate by editing state) ---

subtest 'upgrade: unedited orphan removed; edited orphan preserved' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();

    # Create two fake "previously installed" files and add them to state
    # so the next run sees them as "in stored but not in new manifest".
    my $state           = load_state($docroot);
    my $unedited_orphan = "$docroot/unedited-orphan.md";
    my $edited_orphan   = "$docroot/edited-orphan.md";
    open my $f1, '>', $unedited_orphan or die $!;
    print $f1 "orphan content\n";
    close $f1;
    open my $f2, '>', $edited_orphan or die $!;
    print $f2 "original\n";
    close $f2;

    $state->{files}{$unedited_orphan} = sha_file($unedited_orphan);
    $state->{files}{$edited_orphan}   = sha_file($edited_orphan);

    open my $sfh, '>:raw', "$docroot/lazysite/.install-state.json" or die $!;
    print $sfh JSON::PP->new->canonical(1)->pretty(1)->encode($state);
    close $sfh;

    # Edit one of them so it no longer matches the state SHA
    open my $e, '>>', $edited_orphan or die $!;
    print $e "operator edit\n";
    close $e;

    my ( $rc, $out ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc, 0, 'exit 0' ) or diag $out;

    ok( !-f $unedited_orphan, 'unedited orphan removed' );
    ok( -f $edited_orphan,    'edited orphan preserved' );
    like( $out, qr/orphan/i, 'orphan warning in output' );
};

# --- 5. Backup created on upgrade ---

subtest 'backup created, extracts, contains state file' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();
    edit_engine_file($cgibin);
    run_install( '--docroot', $docroot, '--cgibin', $cgibin );

    my @backups = glob("$docroot/lazysite/backups/lazysite-backup-*.tar.gz");
    is( scalar @backups, 1, 'one backup produced' );
    ok( -s $backups[0], 'backup non-empty' );

    my $peek = `tar tzf $backups[0] 2>&1`;
    like( $peek, qr/\.install-state\.json/, 'backup contains state file' );
    like( $peek, qr/index\.md/,             'backup contains a starter file' );

    # SM268 03-F10: the installer's own backups never got a .sha256 sidecar.
    # SM183 said "every site package and backup now gets one" and the
    # installer's did not - it cannot load Lazysite::Manager::Backups, so the
    # writer simply was not there. That also made apply_retention's
    # `unlink "$backup.sha256"` dead code: it retired a file nothing wrote.
    my $side = "$backups[0].sha256";
    ok( -f $side, 'the backup carries an integrity sidecar' );
    if ( -f $side ) {
        open my $sfh, '<', $side or die $!;
        my $line = <$sfh>;
        close $sfh;
        my ( $sha, $named ) = ( $line // '' ) =~ /\A([0-9a-f]{64})\s+(\S+)/;
        ok( defined $sha, 'in sha256sum -c format' );
        is( $named, ( $backups[0] =~ s{.*/}{}r ),
            'naming the artefact it describes - the second field is what stops '
                . 'a sidecar being read as some other file\'s' );
        my $got = `sha256sum \Q$backups[0]\E 2>/dev/null`;
        ($got) = ( $got // '' ) =~ /\A([0-9a-f]{64})/;
        is( $got, $sha, 'and the digest matches the bytes on disk' ) if defined $got;
    }
};

# --- 6. Retention: 4 runs with retention=3 -> oldest removed ---

subtest 'backup_retention: 3 keeps 3 most recent' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();
    open my $fh, '>>', "$docroot/lazysite/lazysite.conf" or die $!;
    print $fh "\nbackup_retention: 3\n";
    close $fh;

    for my $i ( 1 .. 4 ) {
        edit_engine_file($cgibin);
        run_install( '--docroot', $docroot, '--cgibin', $cgibin );
        # Force distinct timestamps so backup filenames don't collide
        wait_for_a_new_backup_name($docroot) if $i < 4;
    }

    my @backups = glob("$docroot/lazysite/backups/lazysite-backup-*.tar.gz");
    is( scalar @backups, 3, '3 backups retained' );
};

subtest 'backup_retention: 0 keeps all' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();
    open my $fh, '>>', "$docroot/lazysite/lazysite.conf" or die $!;
    print $fh "\nbackup_retention: 0\n";
    close $fh;

    for my $i ( 1 .. 3 ) {
        edit_engine_file($cgibin);
        run_install( '--docroot', $docroot, '--cgibin', $cgibin );
        wait_for_a_new_backup_name($docroot) if $i < 3;
    }

    my @backups = glob("$docroot/lazysite/backups/lazysite-backup-*.tar.gz");
    is( scalar @backups, 3, 'all 3 backups retained' );
};

# --- 7. Restore most recent ---

subtest 'restore most recent backup: files return to prior state' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();

    # Snapshot starting content of a seed file
    my $seed     = "$docroot/contact.md";
    my $original = slurp($seed);

    # Edit the seed (operator change)
    open my $e, '>', $seed or die $!;
    print $e "# operator's content\n";
    close $e;
    my $operator_content = slurp($seed);

    # Reinstall - preserves the seed, creates backup of this state
    edit_engine_file($cgibin);
    run_install( '--docroot', $docroot, '--cgibin', $cgibin );

    # Vandalise
    open my $v, '>', $seed or die $!;
    print $v "GARBAGE\n";
    close $v;

    # Restore most recent
    my ( $rc, $out ) = run_install( '--docroot', $docroot, '--restore' );
    is( $rc, 0, 'restore exit 0' ) or diag $out;

    is( slurp($seed), $operator_content, 'seed restored to operator-edited content' );
    like( $out, qr/Restore complete/, 'restore complete message' );
};

# --- 8. Restore specific backup ---

subtest 'restore --backup PATH: named tarball restored' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();

    # Edit a seed, reinstall to back up the edited state
    my $seed = "$docroot/contact.md";
    open my $e, '>', $seed or die $!;
    print $e "# mark A\n";
    close $e;
    edit_engine_file($cgibin);
    run_install( '--docroot', $docroot, '--cgibin', $cgibin );

    my @backups      = glob("$docroot/lazysite/backups/lazysite-backup-*.tar.gz");
    my $first_backup = $backups[0];

    # Change again, reinstall for a second backup
    open my $e2, '>', $seed or die $!;
    print $e2 "# mark B\n";
    close $e2;
    wait_for_a_new_backup_name($docroot);
    edit_engine_file($cgibin);
    run_install( '--docroot', $docroot, '--cgibin', $cgibin );

    # Restore the first (older) backup explicitly
    my ( $rc, $out ) = run_install(
        '--docroot', $docroot, '--restore', '--backup', $first_backup,
    );
    is( $rc, 0, 'restore exit 0' ) or diag $out;

    like( slurp($seed), qr/mark A/, 'seed restored to first-backup content' );
    unlike( slurp($seed), qr/mark B/, 'second-backup content not present' );
};

# --- 9. --list-backups ---

subtest '--list-backups shows expected output' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();
    edit_engine_file($cgibin);
    run_install( '--docroot', $docroot, '--cgibin', $cgibin );

    my ( $rc, $out ) = run_install( '--docroot', $docroot, '--list-backups' );
    is( $rc, 0, 'list-backups exit 0' ) or diag $out;
    like( $out, qr/lazysite-backup-/, 'backup file name shown' );
    like( $out, qr/Size/,             'header row' );
};

# --- 10. --dry-run makes no changes ---

subtest '--dry-run does not modify filesystem' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();

    my ( $rc, $out ) = run_install(
        '--docroot', $docroot, '--cgibin', $cgibin, '--dry-run',
    );
    is( $rc, 0, 'exit 0' ) or diag $out;
    like( $out, qr/no changes/, 'dry-run message in output' );

    ok( !-f "$docroot/lazysite/.install-state.json",
        'no state file written' );
    ok( !-f "$docroot/index.md",
        'no starter content installed' );
};

# --- 11. Manager CSS ships (manifest-tracked) to the web-served path ---

subtest 'manager CSS installs to the web-served manager/assets path' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();

    my $css = "$docroot/manager/assets/manager-classic.css";
    ok( -f $css, 'manager.css is at the web-served /manager/assets/ path' );

    # It is now shipped straight there by the manifest (code bucket), so an
    # upgrade always refreshes it. The old /lazysite/ copy is not installed and
    # any orphan from a prior install is cleaned up.
    my $state = load_state($docroot);
    ok( exists $state->{files}{$css}, 'manager.css is manifest-tracked in state' );
    ok( !-f "$docroot/lazysite/manager/assets/manager-classic.css",
        'no stale copy left under the Apache-denied /lazysite/ tree' );
};

# --- 12. cgi-bin extension endpoints link/install ---

subtest 'cgi-bin: form-handler and payment-demo reachable' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();

    ok( -e "$cgibin/form-handler.pl",
        'form-handler.pl present in cgi-bin (symlink or copy)' );
    ok( -e "$cgibin/payment-demo.pl",
        'payment-demo.pl present in cgi-bin' );
};

# --- 13. --domain seeds lazysite.conf ---

subtest '--domain seeds lazysite.conf with site_name and site_url' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    run_install(
        '--docroot', $docroot, '--cgibin', $cgibin,
        '--domain',  'example.com',
    );
    my $conf = slurp("$docroot/lazysite/lazysite.conf");
    like( $conf, qr/site_name: example\.com/, 'site_name set from --domain' );
    like( $conf, qr/example\.com/,            'domain present in site_url' );
};

# --- 14. --theme warns but does not error ---

subtest '--theme prints warning and does not abort' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc,      $out )    = run_install(
        '--docroot', $docroot, '--cgibin', $cgibin,
        '--theme',   'http://example.com/theme.tar.gz',
    );
    is( $rc, 0, 'exit 0 despite --theme' ) or diag $out;
    like( $out, qr/--theme is no longer supported/,
        'deprecation warning present' );
};

# --- 15. D013 runtime paths include layouts/ and lazysite-assets/ ---

subtest 'runtime_paths: D013 directories created' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();

    ok( -d "$docroot/lazysite/layouts", 'layouts/ dir created' );
    ok( -d "$docroot/lazysite-assets",  'lazysite-assets/ dir created' );
    ok( -d "$docroot/lazysite/auth",    'auth/ dir created' );
    ok( -d "$docroot/lazysite/cache",   'cache/ dir created' );
};

# --- edited content stays preserved across REPEATED upgrades ---
# Regression: the preserve action used to record the on-disk (user) SHA as the
# baseline, so the next upgrade saw the file as "unedited" and clobbered it.
subtest 'edited content preserved across repeated upgrades' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();

    my $index = "$docroot/index.md";
    open my $fh, '>', $index or die $!;
    print $fh "# my own homepage\n"; close $fh;
    my $mine = sha_file($index);

    my ($rc1) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc1,             0,     'first upgrade ok' );
    is( sha_file($index), $mine, 'edited index.md preserved (1st upgrade)' );

    my ($rc2) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc2,             0,     'second upgrade ok' );
    is( sha_file($index), $mine, 'edited index.md STILL preserved (2nd upgrade)' );
};

# --- an unwritable content file is non-fatal ---
subtest 'unwritable content file does not abort the install' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();

    my $about = "$docroot/about.md";
SKIP: {
        skip 'about.md not shipped', 2 unless -f $about;
        chmod 0444, $about;    # read-only: an unedited overwrite copy will fail
        my ( $rc, $out ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
        is( $rc, 0, 'install completes despite an unwritable content file' );
        like( $out, qr/skipped \(not writable/, 'reports the skipped file' );
        chmod 0644, $about;
    }
};

subtest '--verify: detects a stale/altered code file (deploy-gap detector)' => sub {
    my ( $doc, $cgi ) = fresh_docroot();
    my ($irc) = run_install( '--docroot', $doc, '--cgibin', $cgi );
    is( $irc, 0, 'fresh install succeeds' );

    my ( $vrc, $vout ) =
        run_install( '--verify', '--docroot', $doc, '--cgibin', $cgi );
    is( $vrc, 0, 'verify passes on a clean install' ) or diag $vout;
    like( $vout, qr/VERIFY OK/, 'reports OK' );

    my $proc = "$cgi/lazysite-processor.pl";
    ok( -f $proc, 'processor installed to cgi-bin' );
    open my $a, '>>', $proc or die $!;
    print $a "\n# tampered\n";
    close $a;

    my ( $vrc2, $vout2 ) =
        run_install( '--verify', '--docroot', $doc, '--cgibin', $cgi );
    isnt( $vrc2, 0, 'verify FAILS when a code file no longer matches the manifest' );
    like( $vout2, qr/VERIFY FAILED/,          'reports the failure' );
    like( $vout2, qr/lazysite-processor\.pl/, 'names the offending file' );
};

subtest 'upgrade channel: a stable site refuses an edge build' => sub {
    my ( $doc, $cgi ) = fresh_docroot();
    my ($irc) = run_install( '--docroot', $doc, '--cgibin', $cgi );
    is( $irc, 0, 'fresh install ok' );

    make_path("$doc/lazysite/logs");
    open my $cf, '>>', "$doc/lazysite/lazysite.conf" or die $!;
    print $cf "update_channel: stable\n";
    close $cf;

    # Make the install-state look older so the next run is an UPGRADE, not a
    # reinstall. The repo manifest is an 'edge' build (build-manifest default).
    my $sp = "$doc/lazysite/.install-state.json";
    {
        open my $f, '<', $sp or die $!;
        local $/; my $j = <$f>; close $f;
        $j =~ s/"version"\s*:\s*"[^"]*"/"version":"0.0.1"/;
        open my $w, '>', $sp or die $!; print {$w} $j; close $w;
    }

    # --channel-check predicts the skip WITHOUT touching the site (so the deploy
    # can bail before any chown/perm changes).
    my ($cc) = run_install( '--channel-check', '--docroot', $doc );
    is( $cc, 3, '--channel-check exits 3 for a stable site + edge build' );

    my ( $rc2, $out2 ) = run_install( '--docroot', $doc, '--cgibin', $cgi );
    is( $rc2, 3, 'edge upgrade on a stable-channel site exits 3 (skipped)' );
    like( $out2, qr/SKIPPED/i, 'reports the skip' );
    my $audit = '';
    if ( open my $a, '<', "$doc/lazysite/logs/audit.log" ) {
        local $/; $audit = <$a>; close $a;
    }
    like( $audit, qr/upgrade-skipped/, 'skip recorded in the audit log' );

    # --force overrides the channel policy: the edge upgrade proceeds.
    my ( $rc3, $out3 ) = run_install( '--docroot', $doc, '--cgibin', $cgi, '--force' );
    is( $rc3, 0, '--force upgrades a stable-channel site with an edge build' );
    like( $out3, qr/--force|override/i, '--force reports the override' );
    my $audit2 = '';
    if ( open my $a2, '<', "$doc/lazysite/logs/audit.log" ) { local $/; $audit2 = <$a2>; close $a2; }
    like( $audit2, qr/upgrade-forced/, 'forced override recorded in the audit log' );

    # Control: an 'all' site (the default) is NOT gated - the upgrade proceeds.
    open my $cf2, '>', "$doc/lazysite/lazysite.conf" or die $!;
    print $cf2 "update_channel: all\n";
    close $cf2;
    {
        open my $f, '<', $sp or die $!;
        local $/; my $j = <$f>; close $f;
        $j =~ s/"version"\s*:\s*"[^"]*"/"version":"0.0.1"/;
        open my $w, '>', $sp or die $!; print {$w} $j; close $w;
    }
    my ($rc3) = run_install( '--docroot', $doc, '--cgibin', $cgi );
    is( $rc3, 0, 'an all-channel site upgrades normally (exit 0)' );
};

subtest 'channel ladder: beta sits between edge and stable' => sub {
    my ( $doc, $cgi ) = fresh_docroot();
    my ($irc) = run_install( '--docroot', $doc, '--cgibin', $cgi );
    is( $irc, 0, 'fresh install ok' );
    make_path("$doc/lazysite/logs");

    my $sp        = "$doc/lazysite/.install-state.json";
    my $age_state = sub {
        open my $f, '<', $sp or die $!;
        local $/; my $j = <$f>; close $f;
        $j =~ s/"version"\s*:\s*"[^"]*"/"version":"0.0.1"/;
        open my $w, '>', $sp or die $!; print {$w} $j; close $w;
    };
    my $set_payload_channel = sub {
        my ($ch) = @_;
        open my $f, '<', $MANIFEST or die $!;
        local $/; my $j = <$f>; close $f;
        $j =~ s/"channel"\s*:\s*"[^"]*"/"channel" : "$ch"/;
        open my $w, '>', $MANIFEST or die $!; print {$w} $j; close $w;
    };
    my $set_site_channel = sub {
        my ($ch) = @_;
        my ($rc) = run_install( '--channel', $ch, '--docroot', $doc );
        is( $rc, 0, "site moved to the '$ch' channel" );
    };

    # A beta site refuses an edge build (the repo manifest default)...
    $set_site_channel->('beta');
    $age_state->();
    my ($cc) = run_install( '--channel-check', '--docroot', $doc );
    is( $cc, 3, '--channel-check: beta site refuses an edge build' );
    my ( $rc2, $out2 ) = run_install( '--docroot', $doc, '--cgibin', $cgi );
    is( $rc2, 3, 'edge upgrade on a beta site exits 3 (skipped)' );
    like( $out2, qr/'beta' update channel/, 'the skip names the site channel' );

    # ...but accepts a beta build...
    $set_payload_channel->('beta');
    my ($rc3) = run_install( '--docroot', $doc, '--cgibin', $cgi );
    is( $rc3, 0, 'beta upgrade on a beta site proceeds' );

    # ...while a stable site refuses that same beta build...
    $set_site_channel->('stable');
    $age_state->();
    my ($rc4) = run_install( '--docroot', $doc, '--cgibin', $cgi );
    is( $rc4, 3, 'beta upgrade on a stable site exits 3 (skipped)' );

    # ...and a beta site accepts a stable build (up-ladder is always fine).
    $set_payload_channel->('stable');
    $set_site_channel->('beta');
    my ($rc5) = run_install( '--docroot', $doc, '--cgibin', $cgi );
    is( $rc5, 0, 'stable upgrade on a beta site proceeds' );

    $set_payload_channel->('edge');    # restore the shared manifest
};

subtest '--channel sets the site update channel in lazysite.conf' => sub {
    my ( $doc, $cgi ) = fresh_docroot();
    my ($irc) = run_install( '--docroot', $doc, '--cgibin', $cgi );
    is( $irc, 0, 'fresh install ok' );
    make_path("$doc/lazysite/logs");

    my ($rc) = run_install( '--channel', 'stable', '--docroot', $doc );
    is( $rc, 0, '--channel stable exits 0' );
    like( slurp("$doc/lazysite/lazysite.conf"), qr/^update_channel:\s*stable\s*$/m,
        'update_channel: stable written' );

    # Move back to edge - replaces the line, does not duplicate it.
    my ($rc2) = run_install( '--channel', 'edge', '--docroot', $doc );
    is( $rc2, 0, '--channel edge exits 0' );
    my $conf = slurp("$doc/lazysite/lazysite.conf");
    like( $conf, qr/^update_channel:\s*edge\s*$/m, 'update_channel: edge written' );
    my @hits = ( $conf =~ /^update_channel:/mg );
    is( scalar @hits, 1, 'the key is replaced, not duplicated' );

    my ($rc3) = run_install( '--channel', 'bogus', '--docroot', $doc );
    is( $rc3, 2, 'a bad --channel value exits 2 (no change)' );

    like( slurp("$doc/lazysite/logs/audit.log"), qr/channel-set/,
        'the channel change is recorded in the audit log' );

    # Regression: the temp+rename replace must PRESERVE the conf's mode. It
    # used to leave the temp file's umask-born mode, so a site-user channel
    # sweep silently turned a group-writable 0664 conf into 0644 and the
    # manager (web-server user, no-suexec) could no longer save settings.
    # (Group preservation is best-effort chown and needs root to assert;
    # mode is deterministic, so that is what is pinned here.)
    my $confp = "$doc/lazysite/lazysite.conf";
    chmod 0664, $confp or die "chmod: $!";
    my ($rc4) = run_install( '--channel', 'beta', '--docroot', $doc );
    is( $rc4, 0, '--channel beta exits 0' );
    is( ( stat $confp )[2] & 07777, 0664,
        'the conf keeps its 0664 mode across the channel write' );
};

subtest '--restore-full migrates a full backup to a new domain' => sub {
    my $write = sub { open my $fh, '>', $_[0] or die $!; print {$fh} $_[1]; close $fh };

    my $src = tempdir( 'lazysite-full-src-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    make_path("$src/lazysite/auth");
    make_path("$src/lazysite/logs");
    $write->( "$src/lazysite/lazysite.conf", "site_name: X\ndomain: temp.example.com\n" );
    $write->( "$src/lazysite/auth/.secret",  "hmac-secret\n" );
    $write->( "$src/index.md",               "# Home\n" );
    my $arch = tempdir( 'lazysite-full-arch-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    my $tb   = "$arch/full.tar.gz";    # outside $src so tar does not read its own output
    system( 'tar', 'czf', $tb, '-C', $src, '.' ) == 0 or die "tar failed";

    my $dst = tempdir( 'lazysite-full-dst-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    # SM1439: the restore lays the engine's entry points, so it is told where.
    my $dstcgi = tempdir( 'lazysite-full-cgi-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    my ( $rc, $out ) = run_install(
        '--restore-full', $tb, '--docroot', $dst, '--cgibin', $dstcgi,
        '--domain', 'www.final.com' );
    # 0, or 4: the fixture tree is not a whole site, so the health check at the
    # end may name something. What this subtest pins is the migration itself.
    ok( $rc == 0 || $rc == 4, '--restore-full restores (exit 0, or 4 for a fixture the check faults)' )
        or diag $out;
    like( slurp("$dst/lazysite/lazysite.conf"), qr/^domain:\s*www\.final\.com\s*$/m,
        'site domain rewritten to the target (migration)' );
    ok( -f "$dst/lazysite/auth/.secret", 'auth secret restored (full migration carries accounts)' );
    ok( -f "$dst/index.md",              'content restored' );
    like( slurp("$dst/lazysite/logs/audit.log"), qr/full-restore/,
        'the full restore is recorded in the audit log' )
        if -f "$dst/lazysite/logs/audit.log";
};

# --- homepage-replacement incident regression ---
# A seed file that EXISTS on disk but is NOT tracked in the install state (e.g.
# authored via the manager / WebDAV, seeded by a different install path, or written
# before it became manifest-tracked) must be PRESERVED on upgrade - never clobbered
# with the shipped boilerplate. Before the fix, an untracked dest was planned as a
# fresh 'install' and overwrote the operator's homepage.
subtest 'untracked pre-existing seed file preserved (not clobbered) on upgrade' => sub {
    my ( $docroot, $cgibin ) = installed_docroot();

    my $index = "$docroot/index.md";
    open my $fh, '>', $index or die $!;
    print $fh "# the operator homepage\n"; close $fh;
    my $mine = sha_file($index);

    # Drop index.md from the tracked state so the upgrade sees it as untracked,
    # while it is still present on disk (the incident condition).
    my $state = load_state($docroot);
    delete $state->{files}{$index};
    open my $sfh, '>:raw', "$docroot/lazysite/.install-state.json" or die $!;
    print $sfh JSON::PP->new->canonical(1)->pretty(1)->encode($state);
    close $sfh;

    my ( $rc, $out ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc, 0, 'upgrade exit 0' ) or diag $out;
    is( sha_file($index), $mine,
        'untracked-but-present homepage preserved (not overwritten with boilerplate)' );
    like( slurp($index), qr/the operator homepage/, 'homepage content is the operator content' );

    my $state2 = load_state($docroot);
    ok( exists $state2->{files}{$index}, 'homepage adopted into state for future upgrades' );

    # And it stays preserved on the next upgrade too.
    run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( sha_file($index), $mine, 'homepage STILL preserved on a subsequent upgrade' );
};

# --- audit-completeness round: fresh install leaves a working, shared trail ---
# The 0.7.5 field defect: install created audit.log 0644 (umask default), the
# www-data CGI could never append, and every subsequent event vanished
# silently. Pin: mode 0664 with the group-write bit (the "second identity can
# append" contract, asserted via mode+group bits since tests are not root),
# the install event present WITH the seeded-channel detail, and setup-sysop
# appending its TWO events with cli origin + real attribution.
subtest 'fresh install: audit.log 0664, install event + channel, setup-sysop events' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my $old = umask 0022;    # the field umask that produced 0644
    my ( $rc, $out ) = run_install(
        '--docroot', $docroot, '--cgibin', $cgibin, '--domain', 'audit.test' );
    umask $old;
    is( $rc, 0, 'fresh install ok' ) or diag $out;

    my $log = "$docroot/lazysite/logs/audit.log";
    ok( -f $log, 'audit.log created by the install event' );
    my $mode = ( stat $log )[2] & 07777;
    is( $mode, 0664, sprintf( 'audit.log is 0664 (got %04o) despite umask 0022', $mode ) );
    ok( $mode & 0020, 'group-write bit set: the CGI identity (via the setgid ' .
            'logs dir group) can append' );

    my $audit = slurp($log);
    like( $audit, qr/\| system \| installed \| .* \| ok \| install \| update_channel: stable/,
        'install event present, carrying the seeded channel as detail' );

    # setup-sysop through the users tool (the provisioning path runs exactly
    # this): exactly two more events, origin cli, attributed to the real user.
    my @before = split /\n/, $audit;
    my $users  = "$FindBin::Bin/../../tools/lazysite-users.pl";
    my $sout   = qx{$^X "$users" --docroot "$docroot" setup-sysop --user sjm pw-test-1-long-enough 2>&1};
    my @after  = split /\n/, slurp($log);
    is( scalar @after, scalar(@before) + 2,
        'setup-sysop appended exactly TWO events' ) or diag $sout;
    # SM659: the CLI actor is `system:<unix name>` - a bare name could collide
    # with a lazysite account of the same name, and SM641's reader would then
    # render it as a link to that person. And the account is NAMED now; there
    # is no default `manager` login for the credential event to be about.
    my $me = 'system:' . ( getpwuid($<) // "uid:$<" );
    like( $after[-2], qr/\| \Q$me\E \| setup-sysop \| sysops \| .* \| ok \| cli/,
        'setup-sysop event: cli origin, SYSADMIN attribution, group target' );
    like( $after[-1], qr/\| \Q$me\E \| user-passwd \| sjm \| .* \| ok \| cli/,
        'credential-issue event for the NAMED account' );
    unlike( slurp($log), qr/pw-test-1-long-enough/, 'the password itself is not in the trail' );

    # Split-identity invariant: any secret minted so far is exactly 0660
    # (owner+group, never world) - a CLI-context mint must not lock the
    # www-data CGI out (field 500: 0600 site-user .secret).
    for my $rel ( qw(
        lazysite/auth/.secret lazysite/forms/.secret
        lazysite/manager/.csrf-secret lazysite/logs/.access-salt
        ) ) {
        next unless -f "$docroot/$rel";
        my $sm = ( stat "$docroot/$rel" )[2] & 07777;
        is( $sm, 0660, "$rel minted 0660" );
    }
};

# --- structural: every CGI-writable file from lazysite-check's 4b list is g+w ---
# Driven off the SAME qw() list the check tool uses, parsed from its source,
# so a future addition to the list is automatically covered here.
subtest 'fresh install: every 4b CGI-writable file is group-writable' => sub {
    my $check_src = slurp("$FindBin::Bin/../../tools/lazysite-check.pl");
    my ($list) = $check_src =~
        /config\/auth files the CGI overwrites in place.*?qw\(\s*(.*?)\)/s;
    ok( defined $list, '4b list parsed from tools/lazysite-check.pl' ) or return;
    my @rels = split ' ', $list;
    ok( scalar @rels >= 6, 'the 4b list has the expected breadth' )
        or diag "parsed: @rels";

    my ( $docroot, $cgibin ) = fresh_docroot();
    my $old = umask 0022;
    my ($rc) = run_install(
        '--docroot', $docroot, '--cgibin', $cgibin, '--domain', 'perm.test' );
    umask $old;
    is( $rc, 0, 'fresh install ok' );

    for my $rel (@rels) {
        my $p = "$docroot/$rel";
    SKIP: {
            # n984: a skip kept on purpose. The 4b list names files the CGI creates on first use (auth/users,
            # groups, acls, the audit-reads log); a fresh install legitimately has not made them yet.
            skip "$rel not created by a fresh install", 1 unless -f $p;
            my $mode = ( stat $p )[2] & 07777;
            ok( $mode & 0020,
                sprintf( '%s is group-writable (%04o) - the CGI can write it in place',
                    $rel, $mode ) );
        }
    }
};

# --- SM413: an upgrade invalidates rendered HTML -----------------------------
#
# The field: a homepage served a render produced under 0.10.13 through FOUR
# subsequent deployments, corrected only when an operator invalidated by hand.
# A cached page regenerates when its SOURCE changes; an upgrade changes no
# source, so a page nobody edits keeps its pre-upgrade render for ever -
# including any head-contract or security header the new build introduced.
#
# The installer already knew the rule: the ROLLBACK path dropped rendered HTML
# for exactly this reason, and the upgrade path did not. This asserts both
# directions now, and asserts the boundary as hard as the behaviour - a
# too-eager clear that took the whole cache tree, or ran on a fresh install,
# would be a different defect wearing this fix's clothes.
subtest 'an upgrade drops rendered HTML, and only that' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc1,     $out1 )   = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc1, 0, 'fresh install ok' ) or diag $out1;

    unlike( $out1, qr/Invalidated \d+ rendered page/,
        'a FRESH install reports no invalidation - there is nothing rendered '
            . 'yet, and a number that means nothing is worse than silence' );

    # Stand in for a rendered site: pages in the cache, plus a NON-render
    # neighbour that must survive.
    my $cache = "$docroot/lazysite/cache";
    make_path("$cache/hosts/example.test");
    for my $f ( "$cache/index.html", "$cache/about.html",
        "$cache/hosts/example.test/index.html" )
    {
        open my $fh, '>', $f or die $!;
        print {$fh} "<html>rendered under the OLD build</html>";
        close $fh;
    }
    open my $keep, '>', "$cache/stats-export.json" or die $!;
    print {$keep} '{"v":2}';
    close $keep;

    # A REAL upgrade, not a reinstall: same-version reruns are mode 'reinstall'
    # and deliberately do NOT invalidate - the renders already came from this
    # code, so dropping them would be churn without a reason. Backdating the
    # recorded version is what makes the next run an upgrade, which is the
    # case SM413 is about. (The first version of this subtest installed twice
    # and never reached the path it was testing.)
    # And the site must ACCEPT the build: update_channel defaults to 'stable'
    # while a locally-built manifest is 'edge', so an unforced upgrade is
    # correctly SKIPPED (rc 3) - the ladder failing closed, exactly as
    # designed. Put the fixture site on edge rather than reaching for --force,
    # which would test the override branch instead of the ordinary one.
    my $conf = "$docroot/lazysite/lazysite.conf";
    if ( -f $conf ) {
        open my $rh, '<', $conf or die $!;
        my $c = do { local $/; <$rh> };
        close $rh;
        # REPLACE, not append: the installer seeds an update_channel line and
        # the reader takes the first match, so an appended one is inert - the
        # first attempt here appended and the upgrade went on being skipped.
        $c =~ s/^update_channel:.*$/update_channel: edge/m
            or $c .= "update_channel: edge\n";
        open my $wh, '>', $conf or die $!;
        print {$wh} $c;
        close $wh;
    }

    my $sp = "$docroot/lazysite/.install-state.json";
    if ( -f $sp ) {
        open my $rh, '<', $sp or die $!;
        my $j = do { local $/; <$rh> };
        close $rh;
        $j =~ s/"version"\s*:\s*"[^"]+"/"version":"0.0.1"/;
        open my $wh, '>', $sp or die $!;
        print {$wh} $j;
        close $wh;
    }

    my ( $rc2, $out2 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc2, 0, 'upgrade ok' ) or diag $out2;

    like( $out2, qr/Invalidated 3 rendered page/,
        'the upgrade invalidates every rendered page, including per-host copies' )
        or diag($out2);
    ok( !-e "$cache/index.html", 'the homepage render is gone - the field case' );
    ok( !-e "$cache/hosts/example.test/index.html",
        'and the per-host copy with it, which is what a multi-domain site serves' );
    ok( -e "$cache/stats-export.json",
        'but non-render cache state SURVIVES - this is a re-render trigger, '
            . 'not a cache reset' );
    ok( -d "$cache", 'and the cache directory itself is still there' );

    # Honest note: a sabotage that made this fire on a FRESH install too is not
    # caught here and is not exploitable - a fresh install has no cache
    # directory, so the helper finds nothing and stays silent. The mode guard
    # earns its place for the odd real state (a docroot with renders but no
    # install state) rather than for anything this fixture can construct.
};

# --- N13-30: the retired lazysite.conf keys are converted on upgrade ----------
#
# Pre-stable, a renamed key is converted rather than kept alive by an alias. The
# upgrade renames the old upload key and deletes db_render_raw, saying what it
# did; a site that had db escaping OFF is told in the summary, because it
# renders differently from here. lazysite-check reports one put back by hand.
subtest 'upgrade: the retired conf keys are converted, and said to be' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc1, $out1 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc1, 0, 'fresh ok' ) or diag $out1;
    my $conf = "$docroot/lazysite/lazysite.conf";
    ok( -f $conf, 'the fresh install seeded a lazysite.conf' );

    open my $af, '>>', $conf or die $!;
    print {$af} "manager_upload_blocked_paths: private/stash\ndb_render_raw: true\n";
    close $af;

    my ( $rc2, $out2 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc2, 0, 'the upgrade succeeds' ) or diag $out2;
    my $after = slurp($conf);
    like( $after, qr/^manager_blocked_paths: private\/stash$/m, 'the upload key carries its value under its name' );
    unlike( $after, qr/^\s*manager_upload_blocked_paths\s*:/m, 'and the old name is gone' );
    unlike( $after, qr/^\s*db_render_raw\s*:/m, 'db_render_raw is deleted' );
    like( $out2, qr/renamed manager_upload_blocked_paths to manager_blocked_paths/, 'the upgrade says what it renamed' );
    like( $out2, qr/DB_RENDER_RAW: this site had turned off the escaping/,
        'and warns a site that had db escaping off' );

    my ( $rc3, $out3 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    unlike( $out3, qr/renamed manager_upload|DB_RENDER_RAW/, 'a second upgrade has nothing to convert and says nothing' );

    open my $bf, '>>', $conf or die $!;
    print {$bf} "manager_upload_blocked_paths: other\n";
    close $bf;
    my ( $rc4, $out4 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    $after = slurp($conf);
    like( $after, qr/^manager_blocked_paths: private\/stash$/m, 'where both are set, the key that already won is kept' );
    unlike( $after, qr/manager_upload_blocked_paths: other/, 'and the old one is dropped' );
    like( $out4, qr/dropped manager_upload_blocked_paths/, 'saying so' );

    open my $cf, '>>', $conf or die $!;
    print {$cf} "db_render_raw: true\n";
    close $cf;
    my $check = `\Q$^X\E \Q$ROOT/tools/lazysite-check.pl\E --docroot \Q$docroot\E 2>&1`;
    like( $check, qr/key\(s\) the engine no longer reads: db_render_raw/, 'lazysite-check reports one put back by hand' );
};

# --- SM798: the login rate limiter is an extension, switched on ONCE ----------
#
# The registry lists what is on, so an extension nobody listed is off - which,
# for the login rate limiter, would mean a fresh site with no rate limiting and
# every upgraded site losing it. The installer lists it on a fresh install and on
# the first upgrade that knows about it, records that it did, and never does it
# again: an operator who switched it off keeps it off.
subtest 'the login rate limit extension is switched on once, and only once' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc1, $out1 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc1, 0, 'fresh ok' ) or diag $out1;
    my $conf = "$docroot/lazysite/lazysite.conf";
    like( slurp($conf), qr/^extensions:\n(?:  - .*\n)*  - extensions\/login-rate-limit\.pl$/m,
        'a fresh site lists it in its registry' );
    ok( ( grep { $_ eq 'login-rate-limit-on' } @{ load_state($docroot)->{once} || [] } ),
        'and the install state records that it was done' );

    # The operator switches it off.
    my $off = slurp($conf) =~ s/^  - extensions\/login-rate-limit\.pl\n//mr;
    open my $w, '>', $conf or die $!;
    print {$w} $off;
    close $w;
    my ( $rc2, $out2 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc2, 0, 'the next upgrade succeeds' ) or diag $out2;
    unlike( slurp($conf), qr/login-rate-limit/, 'and leaves it off - the step is not done twice' );

    # A site from before the extension existed: no record, no listing.
    my $sp    = "$docroot/lazysite/.install-state.json";
    my $state = JSON::PP::decode_json( slurp($sp) );
    delete $state->{once};
    open my $sw, '>', $sp or die $!;
    print {$sw} JSON::PP::encode_json($state);
    close $sw;
    my ( $rc3, $out3 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc3, 0, 'an upgrade of such a site succeeds' ) or diag $out3;
    like( slurp($conf), qr/^  - extensions\/login-rate-limit\.pl$/m, 'and switches the limiter on, so it keeps rate limiting' );
    like( $out3, qr/switched on the login rate limit extension/, 'saying so' );
};

# --- SM1673 (ruled 28 December 2026): the form handler is listed ONCE, like the limiter ---
#
# The handler answers not-found when its extension is not listed, and no site has ever
# listed it, so the installer lists it on a fresh install and on the first upgrade that
# knows of it, records that it did, and never again: an operator who removes the line has
# switched the site's forms off, and the next upgrade does not put it back.
subtest 'the form handler is listed once on install, and a removed line stays removed' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc1, $out1 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc1, 0, 'fresh ok' ) or diag $out1;
    my $conf = "$docroot/lazysite/lazysite.conf";
    like( slurp($conf), qr/^  - extensions\/form-handler\.pl$/m, 'a fresh site lists the form handler' );
    is( scalar( () = slurp($conf) =~ /form-handler\.pl/g ), 1, 'once' );
    ok( ( grep { $_ eq 'form-handler-on' } @{ load_state($docroot)->{once} || [] } ),
        'and the install state records that it was done' );

    my $off = slurp($conf) =~ s/^  - extensions\/form-handler\.pl\n//mr;
    open my $w, '>', $conf or die $!;
    print {$w} $off;
    close $w;
    my ( $rc2, $out2 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc2, 0, 'the next upgrade succeeds' ) or diag $out2;
    unlike( slurp($conf), qr/form-handler/, 'and leaves it removed - the step is not done twice' );

    # A site from before the step existed: no record, no line.
    my $sp    = "$docroot/lazysite/.install-state.json";
    my $state = JSON::PP::decode_json( slurp($sp) );
    $state->{once} = [ grep { $_ ne 'form-handler-on' } @{ $state->{once} || [] } ];
    open my $sw, '>', $sp or die $!;
    print {$sw} JSON::PP::encode_json($state);
    close $sw;
    my ( $rc3, $out3 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc3, 0, 'an upgrade of such a site succeeds' ) or diag $out3;
    like( slurp($conf), qr/^  - extensions\/form-handler\.pl$/m, 'and lists the handler, so its forms keep working' );
    like( $out3, qr/switched on the form handler extension/, 'saying so' );
    my ( $rc4, $out4 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( scalar( () = slurp($conf) =~ /form-handler\.pl/g ), 1, 'and a later upgrade adds nothing' );
};

# --- SM1673, third pass: the splice ends the line it follows, and a full restore runs the once-steps ---

# What the engine reads as on, by its own reader (Lazysite::Manager::Extensions), for a docroot.
sub engine_reads {
    my ($docroot) = @_;
    require Lazysite::Manager::Extensions;
    local $Lazysite::Manager::Extensions::DOCROOT = $docroot;
    return Lazysite::Manager::Extensions::_enabled_map();
}

sub write_file {
    my ( $p, $text ) = @_;
    open my $w, '>:raw', $p or die "$p: $!";
    print {$w} $text;
    close $w;
    return;
}

# Drop named once records from a site's install state.
sub drop_once {
    my ( $docroot, @names ) = @_;
    my $sp    = "$docroot/lazysite/.install-state.json";
    my $state = JSON::PP::decode_json( slurp($sp) );
    my %gone  = map { $_ => 1 } @names;
    $state->{once} = [ grep { !$gone{$_} } @{ $state->{once} || [] } ];
    write_file( $sp, JSON::PP::encode_json($state) );
    return;
}

subtest 'the step ends the line it follows, so no entry is run into another' => sub {
    my @shapes = (
        [ 'a list whose last entry has no line end',
            "site_name: T\nextensions:\n  - extensions/login-rate-limit.pl",
            [qw(form-handler-on)], ["extensions/login-rate-limit.pl"] ],
        [ 'a bare header as the last line, with no line end',
            "site_name: T\nextensions:",
            [qw(form-handler-on)], [] ],
        [ 'the same with CRLF and no final line end',
            "site_name: T\r\nextensions:\r\n  - extensions/login-rate-limit.pl",
            [qw(form-handler-on)], ["extensions/login-rate-limit.pl"] ],
        [ 'both steps due, on a bare header with no line end',
            "site_name: T\nextensions:",
            [qw(form-handler-on login-rate-limit-on)], [] ],
    );
    for my $s (@shapes) {
        my ( $name, $conf_text, $drop, $others ) = @$s;
        my ( $docroot, $cgibin ) = fresh_docroot();
        my ( $rc1, $out1 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
        is( $rc1, 0, "$name: fresh ok" ) or diag $out1;
        write_file( "$docroot/lazysite/lazysite.conf", $conf_text );
        drop_once( $docroot, @$drop );
        my ( $rc2, $out2 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
        is( $rc2, 0, "$name: the upgrade exits 0" ) or diag $out2;
        my $read = engine_reads($docroot);
        ok( $read->{'extensions/form-handler.pl'}, "$name: the engine reads the form handler as on" )
            or diag slurp("$docroot/lazysite/lazysite.conf");
        ok( $read->{$_}, "$name: and $_ as on" ) for @$others;
        ok( $read->{'extensions/login-rate-limit.pl'}, "$name: and the rate limiter as on" )
            if grep { $_ eq 'login-rate-limit-on' } @$drop;
        my $text = slurp("$docroot/lazysite/lazysite.conf");
        unlike( $text, qr/\.pl[ \t]+- extensions|:[ \t]+- extensions/, "$name: no entry is run into another line" );
        if ( $conf_text =~ /\r\n/ ) {
            unlike( $text, qr/(?<!\r)\n/, "$name: a CRLF conf stays CRLF throughout" );
        }
    }
};

# A full backup: the docroot as the manager's "full" backup takes it.
sub full_backup_of {
    my ($docroot) = @_;
    my $arch = tempdir( 'lazysite-full-arch-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    my $tb   = "$arch/full.tar.gz";
    system( 'tar', 'czf', $tb, '-C', $docroot, '--exclude=./lazysite/backups', '.' ) == 0 or die "tar failed";
    return $tb;
}

sub restore_full_into_new {
    my ($tb) = @_;
    my $dst    = tempdir( 'lazysite-full-dst-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    my $dstcgi = tempdir( 'lazysite-full-cgi-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    my ( $rc, $out ) = run_install( '--restore-full', $tb, '--docroot', $dst, '--cgibin', $dstcgi );
    return ( $dst, $rc, $out );
}

subtest '--restore-full of a backup from before the step lists the form handler, once' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc1, $out1 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc1, 0, 'fresh ok' ) or diag $out1;
    my $conf = "$docroot/lazysite/lazysite.conf";
    write_file( $conf, slurp($conf) =~ s/^  - extensions\/form-handler\.pl\n//mr );
    drop_once( $docroot, 'form-handler-on' );
    my $tb = full_backup_of($docroot);

    my ( $dst, $rc, $out ) = restore_full_into_new($tb);
    ok( $rc == 0 || $rc == 4, 'the restore runs' ) or diag $out;
    ok( engine_reads($dst)->{'extensions/form-handler.pl'}, 'the restored site has working forms: the handler is listed' )
        or diag slurp("$dst/lazysite/lazysite.conf");
    like( $out, qr/switched on the form handler extension/, 'and the restore says so' );
    ok( ( grep { $_ eq 'form-handler-on' } @{ load_state($dst)->{once} || [] } ), 'the state records the step' );
    is( scalar( () = slurp("$dst/lazysite/lazysite.conf") =~ /form-handler\.pl/g ), 1, 'listed once' );
};

subtest '--restore-full of a backup that records the step and lacks the line keeps the forms off' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc1, $out1 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc1, 0, 'fresh ok' ) or diag $out1;
    my $conf = "$docroot/lazysite/lazysite.conf";
    write_file( $conf, slurp($conf) =~ s/^  - extensions\/form-handler\.pl\n//mr );
    my $tb = full_backup_of($docroot);

    my ( $dst, $rc, $out ) = restore_full_into_new($tb);
    ok( $rc == 0 || $rc == 4, 'the restore runs' ) or diag $out;
    ok( !engine_reads($dst)->{'extensions/form-handler.pl'}, 'the operator\'s choice stands: the handler stays off' );
    unlike( $out, qr/switched on the form handler extension/, 'and nothing says it was switched on' );
};

subtest '--restore-full names the once-steps it did not run, or runs them all' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc1, $out1 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc1, 0, 'fresh ok' ) or diag $out1;
    drop_once( $docroot, 'login-rate-limit-on', 'form-handler-on' );
    my $conf = "$docroot/lazysite/lazysite.conf";
    write_file( $conf, slurp($conf) =~ s/^  - extensions\/(?:form-handler|login-rate-limit)\.pl\n//mgr );
    my ( $dst, $rc, $out ) = restore_full_into_new( full_backup_of($docroot) );
    my $read = engine_reads($dst);
    ok( $read->{'extensions/login-rate-limit.pl'}, 'the rate limiter is listed again, as an upgrade lists it' );
    ok( $read->{'extensions/form-handler.pl'},     'and the form handler' );
};

subtest '--restore (an install backup) puts back the old state, and the conf is not part of it: the two stay consistent' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc1, $out1 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc1, 0, 'fresh ok' ) or diag $out1;
    my $conf = "$docroot/lazysite/lazysite.conf";

    # A site from before the step: no line, no record. The upgrade backs it up, then lists it.
    write_file( $conf, slurp($conf) =~ s/^  - extensions\/form-handler\.pl\n//mr );
    drop_once( $docroot, 'form-handler-on' );
    edit_engine_file($cgibin);
    my ( $rc2, $out2 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc2, 0, 'the upgrade succeeds' ) or diag $out2;
    ok( engine_reads($docroot)->{'extensions/form-handler.pl'}, 'and lists the handler' );

    my ( $rc3, $out3 ) = run_install( '--docroot', $docroot, '--restore' );
    is( $rc3, 0, '--restore succeeds' ) or diag $out3;
    # The backup holds the files the state tracks, and the state; lazysite.conf is the site's own and is not laid back.
    ok( engine_reads($docroot)->{'extensions/form-handler.pl'}, 'the conf is the site\'s own and keeps its line: the forms stay on' );
    ok( !( grep { $_ eq 'form-handler-on' } @{ load_state($docroot)->{once} || [] } ),
        'and the old state is back, without the record' );
    my ( $rc4, $out4 ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc4, 0, 'the next upgrade succeeds' ) or diag $out4;
    ok( engine_reads($docroot)->{'extensions/form-handler.pl'}, 'and the handler is listed' );
    is( scalar( () = slurp($conf) =~ /form-handler\.pl/g ), 1, 'once: the step finds the line and only records itself' );
    ok( ( grep { $_ eq 'form-handler-on' } @{ load_state($docroot)->{once} || [] } ), 'and the record is back' );
};

# --- SM865: a fresh install seeds NO account ---------------------------------
#
# The installer copied lazysite/auth/users and auth/groups from their .example
# files on a fresh install, and users.example ships exactly one entry:
#
#     manager:
#
# with groups.example putting `manager` in `members` AND `lazysite-admins`. So
# every fresh install came with a passwordless account in an admin group. The
# trailing colon means no password, and lazysite-auth.pl refuses a no-password
# login unless REMOTE_ADDR is 127.0.0.1 or ::1 - so it was not reachable
# remotely - but it is exactly the shared role account SM659 removed from
# setup-sysop, whose own comment says "role accounts are how people end up
# sharing a password, and the audit trail then says `manager` did everything".
# The two halves of the codebase disagreed, and the installer's half won on
# every new site.
#
# The release manager found it on two fresh installs and ruled: the installer
# must stop seeding it. RULED 2026-09-12.
subtest 'a fresh install creates no account at all' => sub {
    my ( $docroot, $cgibin ) = fresh_docroot();
    my ( $rc, $out ) = run_install( '--docroot', $docroot, '--cgibin', $cgibin );
    is( $rc, 0, 'the fresh install succeeds' ) or diag $out;

    my $lz = "$docroot/lazysite";
    ok( !-f "$lz/auth/users", 'no auth/users store is seeded' )
        or diag( "seeded users store contains:\n" . slurp("$lz/auth/users") );
    ok( !-f "$lz/auth/groups", 'no auth/groups store is seeded' )
        or diag( "seeded groups store contains:\n" . slurp("$lz/auth/groups") );

    # THE NAME, not just the file: a future change that seeds a different
    # example, or writes the store some other way, must not reintroduce it.
    for my $f (qw(users groups)) {
        next unless -f "$lz/auth/$f";
        unlike( slurp("$lz/auth/$f"), qr/^manager\b/m,
            "auth/$f names no `manager` account" );
    }

    # AND THE INSTALLER SAYS WHAT TO DO, because "no accounts" is a coherent
    # state (SM659) but a silent one: an operator who is not told will look for
    # a default login, which is how the seeded account got used in the first
    # place.
    like( $out, qr/setup-sysop/,
        'the summary names setup-sysop, so the operator knows how to make the first account' )
        or diag($out);

    # The .example files stay - they document the FILE FORMAT, which a sysop
    # writing one by hand needs - but they must not describe a privileged
    # account as the thing to copy.
    my $ex = "$lz/auth/users.example";
    if ( -f $ex ) {
        unlike( slurp($ex), qr/^manager\s*:/m,
            'users.example no longer offers a `manager` account to copy' );
    }
};

done_testing();

# --- helpers ---

sub slurp {
    my ($p) = @_;
    open my $fh, '<:raw', $p or return '';
    my $t = do { local $/; <$fh> };
    close $fh;
    return $t // '';
}

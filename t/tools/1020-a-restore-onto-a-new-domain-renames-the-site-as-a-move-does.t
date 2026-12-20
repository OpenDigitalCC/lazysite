#!/usr/bin/perl
#
# SM1600: A RESTORE ONTO A NEW DOMAIN RENAMES THE SITE, AS `lazysite-sites move` DOES.
#
# `--restore-full BACKUP --domain NEW` appended `domain: NEW` to lazysite.conf and left site_name
# and site_url naming the old host. The container's `lazysite-sites move` renames them: it runs
# tools/lazysite-site-move.pl rehost. The restore now runs that same verb (install.pl loads no lib,
# so it runs the tool), on both routes: install.pl directly (the tarball route) and through
# `lazysite backups` (the package route).
#
# The cycle: provision a scratch site, take a full backup with the manager's own code, restore it
# onto fresh docroots with --domain, and read lazysite.conf.
use strict;
use warnings;
no warnings 'once';
use Test::More;
use File::Copy     ();
use File::Path     qw(make_path remove_tree);
use File::Basename qw(dirname);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_manifest_guard site_tempdir);

my $ROOT    = "$FindBin::Bin/../..";
my $INSTALL = "$ROOT/install.pl";
my $CLI     = "$ROOT/tools/lazysite-cli.pl";
my $MOVE    = "$ROOT/tools/lazysite-site-move.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $INSTALL ) unless -f $INSTALL;
my $MF_GUARD = repo_manifest_guard();

my $GROUP = getgrgid( $) + 0 ) // ( $) + 0 );

my $sa   = site_tempdir();
my $t    = dirname( dirname $sa );
my $cga  = dirname($sa) . '/cgi-bin';
my $kept = "$t/kept";
make_path( $sa, $cga, $kept );

sub run {
    my (@cmd) = @_;
    my $r = TestHelper::run_child( \@cmd, stderr => 'merge' );
    return ( $r->{out}, $r->{status} >> 8 );
}

sub slurp {
    my ($f) = @_;
    open my $fh, '<', $f or die "$f: $!";
    local $/;
    return scalar <$fh>;
}

sub conf_of { return slurp("$_[0]/lazysite/lazysite.conf") }

sub key_of {
    my ( $conf, $key ) = @_;
    return $conf =~ /^\Q$key\E\s*:\s*(.*?)\s*$/m ? $1 : undef;
}

sub fresh {
    my ($leaf) = @_;
    make_path( "$t/$leaf/public_html", "$t/$leaf/cgi-bin" );
    chmod 0755, "$t/$leaf";
    chmod 0775, "$t/$leaf/public_html";
    return ( "$t/$leaf/public_html", "$t/$leaf/cgi-bin" );
}

# A full backup of $sa, by the manager's own code, kept under $kept.
sub backup_of_site {
    my ($label) = @_;
    require Lazysite::Manager::Backups;
    {
        no warnings 'once';
        $Lazysite::Manager::Backups::DOCROOT      = $sa;
        $Lazysite::Manager::Backups::LAZYSITE_DIR = "$sa/lazysite";
    }
    my $made = Lazysite::Manager::Backups::action_backup_create('full');
    ok( $made->{ok}, "a full backup is taken ($label)" ) or diag explain $made;
    my $name = $made->{name} // '';
    File::Copy::copy( "$sa/lazysite/backups/$name", "$kept/$label.tar.gz" )
        or TestHelper::cannot_run("cannot copy the backup out: $!");
    return "$kept/$label.tar.gz";
}

my ( $pout, $prc ) = run( $^X, $INSTALL, '--mode', 'provision', '--docroot', $sa,
    '--cgibin', $cga, '--domain', 'old.example.com', '--serving-group', $GROUP );
cmp_ok( $prc, '!=', 1, 'the scratch site provisions' ) or diag $pout;

my $conf0 = conf_of($sa);
is( key_of( $conf0, 'site_name' ), 'old.example.com', 'the scratch site is named for its first host' );
like( key_of( $conf0, 'site_url' ), qr{://old\.example\.com\z}, 'and its site_url names it' );

my $plain = backup_of_site('plain');

# A site whose site_name is a title and not a host: only the keys that name the old host move.
{
    my $c = slurp("$sa/lazysite/lazysite.conf");
    $c =~ s{^site_name\s*:.*$}{site_name: Old Cafe}m or die 'no site_name to change';
    open my $fh, '>', "$sa/lazysite/lazysite.conf" or die $!;
    print {$fh} $c;
    close $fh;
}
my $foreign = backup_of_site('foreign');
remove_tree( dirname($sa), { safe => 0 } );

# ---- the tarball route: install.pl --restore-full --domain ----
my ( $d1, $c1 ) = fresh('r1');
my ( $out1, $rc1 ) = run( $^X, $INSTALL, '--restore-full', $plain, '--docroot', $d1, '--cgibin', $c1,
    '--domain', 'new.example.com', '--serving-group', $GROUP );
is( $rc1, 0, 'install.pl --restore-full --domain exits 0' ) or diag $out1;
my $conf1 = conf_of($d1);
is( key_of( $conf1, 'site_name' ), 'new.example.com', 'tarball route: site_name names the new host' );
is( key_of( $conf1, 'site_url' ), '${REQUEST_SCHEME}://new.example.com', 'tarball route: site_url names the new host, the scheme variable kept' );
is( key_of( $conf1, 'domain' ), 'new.example.com', 'tarball route: domain is the new host' );
unlike( $conf1, qr/old\.example\.com/, 'tarball route: no key still names the old host' );
like( $out1, qr/rehost:\s+changed: site_name, site_url/, 'tarball route: the restore says what it rewrote' );

# ---- the package route: lazysite backups --restore-full --domain ----
my ( $d2, $c2 ) = fresh('r2');
my ( $out2, $rc2 ) = run( $^X, $CLI, 'backups', '--docroot', $d2, '--cgibin', $c2, '--restore-full', $plain,
    '--domain', 'new2.example.com', '--serving-group', $GROUP );
is( $rc2, 0, 'lazysite backups --restore-full --domain exits 0' ) or diag $out2;
my $conf2 = conf_of($d2);
is( key_of( $conf2, 'site_name' ), 'new2.example.com', 'package route: site_name names the new host' );
is( key_of( $conf2, 'site_url' ), '${REQUEST_SCHEME}://new2.example.com', 'package route: site_url names the new host' );
is( key_of( $conf2, 'domain' ), 'new2.example.com', 'package route: domain is the new host' );
like( $out2, qr/rehost:\s+changed: site_name, site_url/, 'package route: the restore says what it rewrote' );

# ---- a value that does not name the old host is left alone ----
my ( $d3, $c3 ) = fresh('r3');
my ( $out3, $rc3 ) = run( $^X, $INSTALL, '--restore-full', $foreign, '--docroot', $d3, '--cgibin', $c3,
    '--domain', 'new3.example.com', '--serving-group', $GROUP );
is( $rc3, 0, 'a restore of a site whose site_name is not a host exits 0' ) or diag $out3;
my $conf3 = conf_of($d3);
is( key_of( $conf3, 'site_url' ), '${REQUEST_SCHEME}://new3.example.com', 'site_url, which names the old host, is renamed' );
is( key_of( $conf3, 'site_name' ), 'Old Cafe', 'site_name, which does not name a host, is left as it was' );
like( $out3, qr/rehost:\s+changed: site_url\s*$/m, 'and the restore says only site_url changed' );

# ---- the same domain, and no --domain: nothing is rewritten ----
my ( $d4, $c4 ) = fresh('r4');
my ( $out4, $rc4 ) = run( $^X, $INSTALL, '--restore-full', $plain, '--docroot', $d4, '--cgibin', $c4,
    '--domain', 'old.example.com', '--serving-group', $GROUP );
is( $rc4, 0, 'a restore onto the same domain exits 0' ) or diag $out4;
is( key_of( conf_of($d4), 'site_name' ), 'old.example.com', 'the same domain: site_name is as it was' );
like( $out4, qr/changed: nothing/, 'and it says nothing changed' );

my ( $d5, $c5 ) = fresh('r5');
my ( $out5, $rc5 ) = run( $^X, $INSTALL, '--restore-full', $plain, '--docroot', $d5, '--cgibin', $c5,
    '--serving-group', $GROUP );
is( $rc5, 0, 'a restore with no --domain exits 0' ) or diag $out5;
is( key_of( conf_of($d5), 'site_name' ), 'old.example.com', 'no --domain: site_name is as it was' );
unlike( conf_of($d5), qr/^domain\s*:/m, 'and no domain key is written' );
unlike( $out5,        qr/rehost:/,      'and no rename is attempted' );

# ---- one implementation: the container's move runs the verb the restore runs ----
my $sites = slurp("$ROOT/installers/docker/lazysite-sites");
like( $sites, qr/lazysite-site-move\.pl"\s+rehost\b/, 'lazysite-sites move runs lazysite-site-move.pl rehost' );
my $inst = slurp($INSTALL);
like( $inst, qr{tools/lazysite-site-move\.pl'?;}, 'install.pl names the same tool' );
like( $inst, qr/'rehost'/,                        'and runs its rehost verb' );

# The verb on its own: the old host is read from the conf when --from is not given.
my ( $d6, $c6 ) = fresh('r6');
my ( $out6, $rc6 ) = run( $^X, $INSTALL, '--restore-full', $plain, '--docroot', $d6, '--cgibin', $c6,
    '--serving-group', $GROUP );
is( $rc6, 0, 'a restored site to rename in place' ) or diag $out6;
( $out6, $rc6 ) = run( $^X, $MOVE, 'rehost', '--docroot', $d6, '--to', 'moved.example.com' );
is( $rc6, 0, 'rehost with no --from exits 0' ) or diag $out6;
like( $out6, qr/changed: site_name, site_url/, 'and reports the keys it changed' );
is( key_of( conf_of($d6), 'site_name' ), 'moved.example.com', 'the old host was read from the conf' );

# ---- SM1600 review: the tool refuses root; the restore, as root, runs it as the conf's owner ----
sub sub_text {
    my ( $src, $name ) = @_;
    $src =~ /^(sub \Q$name\E \{.*?^\})/ms or die "no sub $name";
    return $1;
}

( $out6, $rc6 ) = do {
    local $ENV{LAZYSITE_SITE_MOVE_FAKE_ROOT} = 1;
    run( $^X, $MOVE, 'rehost', '--docroot', $d6, '--to', 'rooted.example.com' );
};
is( $rc6, 1, 'rehost refuses root' );
like( $out6, qr/refusing to run as root/, 'and says why' );
is( key_of( conf_of($d6), 'site_name' ), 'moved.example.com', 'and the conf is as it was' );
like( slurp($MOVE), qr/if \$> == 0 \|\|/, 'the refusal is not limited to some verbs' );

{
    my $code = join "\n\n", map { sub_text( $inst, $_ ) } qw(rehost_restored_site);
    my @said;
    eval "package RehostSeam; use strict; use warnings; use POSIX (); use File::Basename qw(dirname); use Cwd qw(abs_path);\n"
        . 'our ( $REHOST_AS_ROOT, $REHOST_DROP, $REHOST_TOOL, $CONF ); sub _conf_path { $CONF } sub info { push @main::said, @_ }' . "\n$code\n1;"
        or die $@;
    my $dlog = "$t/drops.log";
    $RehostSeam::CONF           = conf_of_path($d6);
    $RehostSeam::REHOST_TOOL    = $MOVE;
    $RehostSeam::REHOST_AS_ROOT = 1;
    my ( $uid, $gid ) = ( stat $RehostSeam::CONF )[ 4, 5 ];
    $RehostSeam::REHOST_DROP = sub {
        open my $fh, '>>', $dlog or return 0;
        print {$fh} "@_\n";
        close $fh;
        return 1;
    };
    @main::said = ();
    is( RehostSeam::rehost_restored_site( $d6, 'asroot.example.com' ), 1, 'as root: the rename is run' );
    is( slurp($dlog), "$uid $gid\n", 'after dropping to the uid and gid of the conf\'s owner' );
    is( key_of( conf_of($d6), 'site_name' ), 'asroot.example.com', 'and the site was renamed' );

    # the drop fails: the tool is not run, and the conf is as it was
    $RehostSeam::REHOST_DROP = sub { $! = 1; return 0 };
    my $warned = '';
    local $SIG{__WARN__} = sub { $warned .= "@_" };
    is( RehostSeam::rehost_restored_site( $d6, 'nodrop.example.com' ), 0, 'as root, when the drop fails: no rename' );
    like( $warned, qr/could not drop to uid \Q$uid\E/, 'and it says the drop failed' );
    is( key_of( conf_of($d6), 'site_name' ), 'asroot.example.com', 'the conf is as it was' );
}

sub conf_of_path { return "$_[0]/lazysite/lazysite.conf" }

# ---- the rewrite never goes through a link ----
{
    my $src = slurp($MOVE);
    my $set = sub_text( $src, 'set_host' );
    eval "package HostSeam; use strict; use warnings; use Fcntl qw(O_WRONLY O_CREAT O_EXCL O_NOFOLLOW);\n"
        . 'sub refuse { die "REFUSED: $_[0]" }' . "\n$set\n1;" or die $@;
    my ( $d7, $c7 ) = fresh('r7');
    make_path("$d7/lazysite");
    my $conf = "$d7/lazysite/lazysite.conf";
    my $mine = "site_name: a.example.test\nsite_url: https://a.example.test\n";
    open my $cf, '>', $conf or die $!;
    print {$cf} $mine;
    close $cf;
    my $victim = "$t/victim.txt";
    open my $vf, '>', $victim or die $!;
    print {$vf} "victim\n";
    close $vf;
    my $pid = 77777;
    symlink $victim, "$conf.rehost.$pid" or die $!;
    {
        local $$ = $pid;
        my $ok = eval { HostSeam::set_host( $conf, 'a.example.test', 'b.example.test' ); 1 };
        ok( !$ok && $@ =~ /REFUSED: cannot write/, 'a link planted at the temp name is refused' ) or diag $@;
    }
    is( slurp($victim), "victim\n", 'its target is unchanged' );
    is( slurp($conf),   $mine,      'and so is the conf' );
    ok( -l "$conf.rehost.$pid", 'and the link is still there' );
    unlink "$conf.rehost.$pid";

    # a lazysite.conf that is a link
    my ( $d8, $c8 ) = fresh('r8');
    make_path("$d8/lazysite");
    symlink $victim, "$d8/lazysite/lazysite.conf" or die $!;
    open $vf, '>', $victim or die $!;
    print {$vf} "site_name: a.example.test\n";
    close $vf;
    my ( $o8, $r8 ) = run( $^X, $MOVE, 'rehost', '--docroot', $d8, '--from', 'a.example.test', '--to', 'b.example.test' );
    is( $r8, 1, 'a lazysite.conf that is a link is refused' ) or diag $o8;
    like( $o8, qr/symbolic link/, 'and says so' );
    is( slurp($victim), "site_name: a.example.test\n", 'its target is unchanged' );
}

# ---- the uid drop: setuid sets real, effective AND saved; the order; the probe ----
{
    my $code = join "\n\n", map { sub_text( $inst, $_ ) } qw(_drop_ops _drop_to_owner);
    eval "package DropSeam; use strict; use warnings; use POSIX ();\n" . 'our $DROP_OPS;' . "\n$code\n1;" or die $@;

    # A kernel with a saved uid. `strict` is POSIX setuid: as root all three ids are set; else the
    # effective uid may be set to the real or the saved one. Not strict is the assignment of $< and
    # $> that the first version used: real and effective only, so the saved uid stays root.
    my $model = sub {
        my ($strict) = @_;
        my %k = ( ruid => 0, euid => 0, suid => 0, rgid => 0, egid => 0, groups => [0], calls => [] );
        my $set = sub {
            my ($u) = @_;
            if ( $k{euid} == 0 ) {
                @k{qw(ruid euid)} = ( $u, $u );
                $k{suid} = $u if $strict;
                return 1;
            }
            return 0 unless $u == $k{ruid} || $u == $k{suid};
            $k{euid} = $u;
            return 1;
        };
        my $ops = {
            setgroups => sub { push @{ $k{calls} }, 'setgroups'; $k{groups} = [ $_[0] ]; 1 },
            setgid    => sub { push @{ $k{calls} }, 'setgid'; @k{qw(rgid egid)} = ( $_[0], $_[0] ); 1 },
            setuid    => sub { push @{ $k{calls} }, 'setuid'; $set->( $_[0] ) },
            regain    => sub { push @{ $k{calls} }, 'regain'; $set->(0) },
            ids       => sub { return {%k} },
        };
        return ( $ops, \%k );
    };

    my ( $ops, $k ) = $model->(1);
    local $DropSeam::DROP_OPS = $ops;
    is( DropSeam::_drop_to_owner( 1234, 5678 ), 1, 'the drop holds where setuid sets the saved uid too' );
    is_deeply( $k->{calls}, [qw(setgroups setgid setuid regain)], 'groups, then gid, then uid, then the probe for root' );
    is_deeply( [ @$k{qw(ruid euid suid egid)} ], [ 1234, 1234, 1234, 5678 ], 'all three uids and the gid are the owner\'s' );
    is_deeply( $k->{groups}, [5678], 'and the groups are the owner\'s gid alone' );

    ( $ops, $k ) = $model->(0);
    $DropSeam::DROP_OPS = $ops;
    is( DropSeam::_drop_to_owner( 1234, 5678 ), 0, 'where the saved uid stays root, the probe regains root and the drop is refused' );
    is( $k->{calls}[-1], 'regain', 'by the probe' );

    ( $ops, $k ) = $model->(1);
    $ops->{setgid} = sub { push @{ $k->{calls} }, 'setgid'; 0 };
    $DropSeam::DROP_OPS = $ops;
    is( DropSeam::_drop_to_owner( 1234, 5678 ), 0, 'a gid that cannot be set refuses the drop' );
    ok( !grep( { $_ eq 'setuid' } @{ $k->{calls} } ), 'and the uid is never dropped first' );

    # The real primitives are the POSIX ones: setuid and setgid, not an assignment to $< and $>.
    my $real = sub_text( $inst, '_drop_ops' );
    like( $real, qr/POSIX::setuid\(\s*\$_\[0\]\s*\)/, 'the real drop calls POSIX::setuid' );
    like( $real, qr/POSIX::setgid\(\s*\$_\[0\]\s*\)/, 'and POSIX::setgid' );
    unlike( sub_text( $inst, '_drop_to_owner' ), qr/\$[<>]\s*=[^=]/, 'and assigns neither $< nor $>' );
}

# ---- the order: the rename runs after the ownership is aligned ----
{
    my $cmd = sub_text( $inst, 'cmd_restore_full' );
    my $mods   = index( $cmd, 'apply_site_modes(' );
    my $rehost = index( $cmd, 'rehost_restored_site(' );
    ok( $mods > 0 && $rehost > $mods, 'cmd_restore_full renames after apply_site_modes (which gives the conf to the docroot\'s owner)' );
    my $domain_key = index( $cmd, "_write_conf_key( \$conf, 'domain'" );
    ok( $domain_key > $rehost, 'and writes the domain key after the rename' );
}

done_testing();

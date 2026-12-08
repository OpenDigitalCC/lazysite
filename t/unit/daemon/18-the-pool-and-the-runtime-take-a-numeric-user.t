#!/usr/bin/perl
# SM1361 R1 (n959; ruling 362): THE POOL AND THE RUNTIME TAKE A NUMERIC USER.
#
# A site in the shared container is a uid with no passwd entry (the root filesystem is
# read-only), so `USER=` of the pool and `--user` of lazysited accept `uid:gid` beside a
# name. Both drop exactly as for a name: the pool binds, chowns its socket to the uid and the
# socket's group, and drops; lazysited drops to the uid and gid and no other group.
#
# The drop itself needs root, which a test never has, so what is tested is what a launcher
# decides before and after it, run for real as the test's own user: a numeric identity is read,
# root (uid or gid 0) is refused whichever way it is written, a malformed one is not a name,
# another user's is refused as a name's is (the launcher refuses to run as somebody it is
# not), the user's own starts a real pool. And the two stated decisions of the drop - the
# group list assigned and the check of what it reads - are held against the source.
#
# KEEP_SOCKET_GROUP (default 1, ruling 311 as on Hestia) is the container's switch: with 0 the
# pool keeps ONLY its own group, so a site's code is not in the group of every site's socket
# and cannot connect to another site's pool.
use strict;
use warnings;
use Test::More;
use File::Path  qw(make_path);
use File::Copy  ();
use POSIX       ();
use Cwd         ();
use Time::HiRes qw(sleep);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir);

my $root = repo_root();
my $pool = "$root/tools/lazysite-pool.pl";
my $T    = Cwd::realpath( site_tempdir() );
my $me   = $<;
my $gid  = ( split ' ', $( )[0];

sub slurp { open my $fh, '<', $_[0] or return ''; local $/; my $s = <$fh>; close $fh; return $s }

my $n = 0;

# A pool's engine root, as the image has it: its own tools, the lib and processor, the marker.
sub engine {
    my $dir = "$T/e" . ++$n;
    make_path( "$dir/engine/tools", "$dir/doc/lazysite" );
    File::Copy::copy( $pool, "$dir/engine/tools/lazysite-pool.pl" );
    chmod 0755, "$dir/engine/tools/lazysite-pool.pl";
    File::Copy::copy( "$root/tools/pool-limits.defaults", "$dir/engine/tools/pool-limits.defaults" );    # the launcher's defaults go where it goes (n974)
    symlink( "$root/lib",                   "$dir/engine/lib" );
    symlink( "$root/lazysite-processor.pl", "$dir/engine/lazysite-processor.pl" );
    symlink( "$root/lazysite-processor",    "$dir/engine/lazysite-processor" );
    open my $m, '>', "$dir/engine/SHARED-ENGINE" or die "mark: $!";
    close $m;
    return $dir;
}

# Run the launcher to the end (it must refuse): its exit code and output.
sub refuses {
    my (%env) = @_;
    my $dir = engine();
    local %ENV = ( PATH => $ENV{PATH}, DOCROOT => "$dir/doc", CGIBIN => $root, WORKERS => 1, %env );
    my $out = `timeout 20 $^X $dir/engine/tools/lazysite-pool.pl --instance probe --socket $dir/p.sock --run-dir $dir 2>&1`;
    return ( $? >> 8, $out, $dir );
}

subtest 'root is refused however it is written' => sub {
    for my $u ( '0:0', '0:1000', '1000:0', '00:00', 'root' ) {
        my ( $rc, $out, $dir ) = refuses( USER => $u );
        isnt( $rc, 0, "USER=$u is refused" );
        ok( !-e "$dir/p.sock", "USER=$u: no socket was bound first" );
    }
    my ( $rc, $out ) = refuses( USER => '0:0' );
    like( $out, qr/never run as root/, 'and the refusal says why' );
};

subtest 'a malformed identity is not read as a user' => sub {
    for my $u ( '20000', '20000:', ':20000', '20000:20000:1', '20000:abc', '-1:-1', '20000 20000', '+20000:20000' ) {
        my ( $rc, $out, $dir ) = refuses( USER => $u );
        isnt( $rc, 0, "USER='$u' is refused" );
        like( $out, qr/does not exist/, "USER='$u': it was looked for as a name, and there is none" );
        ok( !-e "$dir/p.sock", "USER='$u': nothing was bound" );
    }
};

subtest 'another user\'s identity is refused as a name\'s is' => sub {
    my $other = $me == 20000 ? 20001 : 20000;
    my ( $rc, $out, $dir ) = refuses( USER => "$other:$other" );
SKIP: {
        skip 'as root the launcher would drop to it', 2 if $> == 0;
        isnt( $rc, 0, 'refused' );
        like( $out, qr/started as \S+ but USER=\Q$other:$other\E; start as root \(the unit does\) or as \Q$other:$other\E/,
            'saying who it was started as and who the pool is for' );
    }
};

subtest 'a pool for the test\'s own numeric user starts and serves its socket' => sub {
    plan skip_all => 'the perl FCGI module is not installed, so no real pool can run'
        unless eval { require FCGI; require FCGI::ProcManager; 1 };
    plan skip_all => 'no /proc' unless -r "/proc/$$/stat";
    plan skip_all => 'running as root - the launcher would drop' if $> == 0;
    my $dir = engine();
    my $pid = fork() // TestHelper::cannot_run("fork: $!");
    if ( !$pid ) {
        local %ENV = ( PATH => $ENV{PATH}, DOCROOT => "$dir/doc", CGIBIN => $root, WORKERS => 1,
            USER => "$me:$gid", GROUP => $gid );
        open STDOUT, '>',  "$dir/pool.out" or exit 127;
        open STDERR, '>&', \*STDOUT        or exit 127;
        setpgrp( 0, 0 );
        POSIX::close($_) for 3 .. 255;
        exec( $^X, "$dir/engine/tools/lazysite-pool.pl", '--instance', 'probe', '--socket', "$dir/p.sock", '--run-dir', $dir )
            or exit 127;
    }
    for ( 1 .. 200 ) { last if -S "$dir/p.sock"; sleep 0.05 }
    ok( -S "$dir/p.sock", 'its socket is bound' ) or diag slurp("$dir/pool.out");
    is( sprintf( '%04o', ( stat "$dir/p.sock" )[2] & 07777 ), '0660', 'owner and group only' );
    sleep 0.5;
    ok( kill( 0, $pid ), 'the pool is running' ) or diag slurp("$dir/pool.out");
    my ($uids) = slurp("/proc/$pid/status") =~ /^Uid:\s+(\d+)/m;
    is( $uids, $me, 'as that uid' );
    kill 'TERM', -$pid;
    for ( 1 .. 100 ) { last if waitpid( $pid, POSIX::WNOHANG() ) == $pid; sleep 0.1 }
    kill 'KILL', -$pid if kill 0, $pid;
    waitpid $pid, 0;
};

subtest 'the drop keeps the site\'s own group and, unless told not to, the socket\'s' => sub {
    my $src = slurp($pool);
    my ( $list_sub, $ok_sub ) = ( $src =~ /^(sub drop_group_list \{.*?^\})/ms, $src =~ /^(sub group_set_ok \{.*?^\})/ms );
    ok( $list_sub && $ok_sub, 'the launcher states the group list and its check' ) or return;
    eval "package LauncherUnderTest; $list_sub\n$ok_sub\n1" or TestHelper::cannot_run("the subs do not compile: $@");
    is( LauncherUnderTest::drop_group_list( 20001, 19000 ), '20001 20001 19000', 'the site gid and the socket group' );
    is( LauncherUnderTest::drop_group_list( 20001, 20001 ), '20001 20001', 'or the site gid alone' );
    ok( LauncherUnderTest::group_set_ok( 20001, 20001, '20001 20001' ), 'the site gid alone is accepted when it is what was asked' );
    ok( !LauncherUnderTest::group_set_ok( 20001, 20001, '20001 20001 19000' ), 'and the socket group is then refused' );
    like( $src, qr/KEEP_SOCKET_GROUP/, 'the launcher reads KEEP_SOCKET_GROUP' );
    like( $src, qr/\$\) = drop_group_list\( \$gid, \$drop_group \);/, 'the drop assigns the list for the group it keeps' );
    like( $src, qr/group_set_ok\( \$gid, \$drop_group, "\$\)" \)/, 'and checks what it then reads against the same' );
    unlike( $src, qr/initgroups\s*\(|POSIX::setgroups/, 'no initgroups' );
    my ($line) = $src =~ /^(my \$drop_group\b[^\n]*)$/m;
    like( $line // '', qr/\$keep_socket_group \? \$sock_gid : \$gid/, 'it is the socket group when kept, the site\'s own when not' );
    like( $src, qr/chown \$uid, \$sock_gid, \$sock_path/, 'and the socket is chowned to the socket group either way, for the web server' );
};

subtest 'KEEP_SOCKET_GROUP is a declared boolean' => sub {
    my ( $rc, $out ) = refuses( USER => "$me:$gid", KEEP_SOCKET_GROUP => 'perhaps' );
    isnt( $rc, 0, 'an unrecognised value is refused' );
    like( $out, qr/KEEP_SOCKET_GROUP=perhaps is not a yes\/no value/, 'naming it' );
};

# ---- lazysited ------------------------------------------------------------------
my $daemon = "$root/tools/lazysited.pl";

sub daemon {
    my ($user) = @_;
    my $dir = "$T/d" . ++$n;
    make_path("$dir/site/public_html/lazysite");
    my $out = `timeout 30 $^X $daemon --docroot $dir/site/public_html --user '$user' --wanted 2>&1`;
    return ( $? >> 8, $out );
}

subtest 'lazysited takes uid:gid beside a name' => sub {
    my ( $rc, $out ) = daemon("$me:$gid");
    ok( $rc == 0 || $rc == 1, 'the test\'s own identity is accepted (it answers whether the runtime is wanted)' ) or diag "rc $rc: $out";
    unlike( $out, qr/does not exist|started as/, 'without a complaint' );

    for my $u ( '0:0', '0:5', '5:0' ) {
        ( $rc, $out ) = daemon($u);
        is( $rc, 2, "--user $u is refused" );
        like( $out, qr/never run as root|refus/i, "--user $u: because it is root" );
    }
    ( $rc, $out ) = daemon('20000');
    is( $rc, 2, 'a bare number is a name, and there is none' );
    like( $out, qr/USER 20000 does not exist/, 'it says so' );
SKIP: {
        skip 'as root the runtime would drop to it', 2 if $> == 0;
        my $other = $me == 20000 ? 20001 : 20000;
        ( $rc, $out ) = daemon("$other:$other");
        is( $rc, 2, 'another user\'s identity is refused' );
        like( $out, qr/started as \S+ but USER=\Q$other:$other\E/, 'saying who it was started as' );
    }
};

# SM1547 item 2: a pool started as root checks its docroot AFTER it drops to the site's uid. The
# site's folder is the site's own (2770), and the container's root cannot search it before the
# drop: the pool exited "DOCROOT is not a directory" for every site.
subtest 'the docroot is looked at after the drop, as the user the pool runs as' => sub {
    my $src  = slurp($pool);
    my $drop = index( $src, 'POSIX::setuid($uid)' );
    my $late = index( $src, 'unless ( -d $docroot )' );
    cmp_ok( $drop, '>', 0, 'the drop is in the launcher' );
    cmp_ok( $late, '>', $drop, 'and the check that stops the pool for a missing docroot comes after it' );
    is( scalar( () = $src =~ /bail\("DOCROOT \$docroot is not a directory"\)/g ), 1, 'and that is the only place it says so: nothing looks before the drop' );

    my ( $rc, $out, $dir ) = refuses( USER => "$me:$gid", DOCROOT => '/nonexistent/docroot' );
    is( $rc, 1, 'a pool that is its own user and has no docroot is refused' );
    like( $out, qr{lazysite-pool: DOCROOT /nonexistent/docroot is not a directory}, 'saying which docroot' );
    ok( !-e "$dir/p.sock", 'and the socket it had bound is taken away' );
};

subtest 'the runtime\'s drop keeps its own group only' => sub {
    my $src = slurp($daemon);
    like( $src, qr/\$\) = "\$gid \$gid";/, 'the gid list is the primary group, twice, and no other' );
    unlike( $src, qr/initgroups\s*\(|POSIX::setgroups/, 'no initgroups' );
};

done_testing();

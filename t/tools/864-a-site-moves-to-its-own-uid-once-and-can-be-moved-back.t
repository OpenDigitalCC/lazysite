#!/usr/bin/perl
# SM1361 R1 (n959; ruling 361): A SITE THAT WAS WWW-DATA'S MOVES TO ITS OWN UID AT ITS FIRST
# START, ONCE, AND CAN BE MOVED BACK.
#
# The first `prepare` of a site whose folder is the previous owner's walks it, gives it to
# the site's uid, re-applies the modes, and writes two files in the folder:
#
#   .owner-migrated   the uid the folder was moved to. A folder that holds it is not walked
#                     again: a second `prepare` changes nothing (a mode set by hand in
#                     between survives it) and runs no chown;
#   .pre-r1-owner     uid:gid it was the owner of before, kept for the operator.
#
# Both are written last, after the folder itself is the site's, written as new files that do
# not follow what the site left in their place (a symbolic link), and are the site's.
# `chown-back NAME` (root, through the spawner) gives the folder back to the previous owner
# - the rollback to the image before this one, which cannot read a uid it does not know - and
# takes the markers away so that this image moves it again. `lazysite-sites chown-back` stops
# the sites first and leaves them stopped.
#
# chown and the drop are stood in for and recorded (t/lib/ContainerStubs.pm); the files and
# modes are real, on a fixture the test owns, which stands in for www-data
# (LAZYSITE_LEGACY_UID and LAZYSITE_LEGACY_GID).
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use POSIX      ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper     qw(repo_root site_tempdir);
use PreRenameSite  qw(slurp spit);
use ContainerStubs ();

# n966: every container this test starts is its own process group, swept however the test ends.
END { local $?; ContainerStubs::group_sweep($_) for @main::GROUPS }

my $root  = repo_root();
my $pkg   = "$root/installers/docker";
my $spawn = "$pkg/lazysite-spawn";
my $t     = site_tempdir() =~ s{/site/public_html\z}{}r;
my %STUB  = ContainerStubs::env( $t, $spawn );
my $log   = $STUB{LAZYSITE_STUB_LOG};
my $gid   = ( split ' ', $( )[0];
my $me    = "$<:$gid";

sub calls { return ContainerStubs::calls($t) }

my $n = 0;

sub fresh_sites {
    my $d = "$t/s" . ++$n;
    make_path($d);
    return $d;
}

sub spawn {
    my ( $sites, @args ) = @_;
    local %ENV = ( %ENV, %STUB, LAZYSITE_SITES => $sites, LAZYSITE_LEGACY_UID => $<, LAZYSITE_LEGACY_GID => $gid );
    delete $ENV{PERL5LIB};
    my $cmd = join ' ', map { quotemeta } $^X, $spawn, @args;
    my $out = `$cmd 2>&1`;
    return ( $? >> 8, $out );
}

sub mode_of { return sprintf '%04o', ( lstat $_[0] )[2] & 07777 }

sub legacy_site {
    my ($sites) = @_;
    my $a = "$sites/alpha";
    make_path( "$a/html", "$a/html-lazysite/auth", "$a/html-lazysite-private" );
    chmod 02775, $a, "$a/html", "$a/html-lazysite";
    spit( "$a/html/index.md", "hello\n" );
    chmod 0664, "$a/html/index.md";
    spit( "$a/html-lazysite/auth/users", "jo:x\n" );
    return $a;
}

subtest 'the first prepare moves the folder and writes the two markers, last' => sub {
    my $s = fresh_sites();
    my $a = legacy_site($s);
    unlink $log;
    my ( $rc, $out ) = spawn( $s, 'prepare', 'alpha' );
    is( $rc,                         0,         'prepared' ) or diag $out;
    is( slurp("$a/.owner-migrated"), "20000\n", '.owner-migrated holds the uid' );
    is( slurp("$a/.pre-r1-owner"), "$me\n", '.pre-r1-owner holds what the folder belonged to' );
    my @chown = grep { /^chown / } calls();
    is_deeply(
        \@chown,
        [ "chown -R -h 20000:20000 $a/html",
            "chown -R -h 20000:20000 $a/html-lazysite",
            "chown -R -h 20000:20000 $a/html-lazysite-private",
            "chown 20000:20000 $a",
            "chown 20000:20000 $a/.pre-r1-owner",
            "chown 20000:20000 $a/.owner-migrated",
        ],
        'the trees, the folder, and only then the two markers, each given to the site'
    );
    is( mode_of("$a/.owner-migrated"), '0640', 'the markers are not world-readable' );
    is( mode_of("$a/html"),            '2770', 'and the modes were re-applied' );
};

subtest 'a second prepare walks nothing' => sub {
    my $s = fresh_sites();
    my $a = legacy_site($s);
    spawn( $s, 'prepare', 'alpha' );
    chmod 0666, "$a/html/index.md";    # a mode the walk would take away
    unlink $log;
    my ( $rc, $out ) = spawn( $s, 'prepare', 'alpha' );
    is( $rc,                         0, 'prepared again' ) or diag $out;
    is( mode_of("$a/html/index.md"), '0666', 'the walk did not run: a file keeps the mode it was given' );
    is_deeply( [ grep { /^chown / } calls() ], [], 'and nothing was chowned' );
    is( slurp("$a/.pre-r1-owner"), "$me\n", 'the record of the previous owner is not rewritten' );
};

subtest 'a marker that is not this uid\'s, or is not a file, moves the folder again' => sub {
    my $s = fresh_sites();
    my $a = legacy_site($s);
    spawn( $s, 'prepare', 'alpha' );

    spit( "$a/.owner-migrated", "20999\n" );
    chmod 0666, "$a/html/index.md";
    my ( $rc, $out ) = spawn( $s, 'prepare', 'alpha' );
    is( mode_of("$a/html/index.md"), '0660', 'another uid in the marker: walked again' );
    is( slurp("$a/.owner-migrated"), "20000\n", 'and the marker says what is so' );

    # What the site left where the marker goes: a link to a file that is not its own.
    my $outside = "$t/outside$n";
    spit( $outside, "20000\n" );
    chmod 0644, $outside;
    unlink "$a/.owner-migrated";
    symlink $outside, "$a/.owner-migrated" or die;
    chmod 0666, "$a/html/index.md";
    ( $rc, $out ) = spawn( $s, 'prepare', 'alpha' );
    is( $rc,                         0, 'prepared' ) or diag $out;
    is( mode_of("$a/html/index.md"), '0660', 'a link that reads 20000 is not a marker: walked again' );
    ok( !-l "$a/.owner-migrated" && -f "$a/.owner-migrated", 'the marker is a file of its own now' );
    is( slurp($outside),   "20000\n", 'the file the link pointed at is as it was' );
    is( mode_of($outside), '0644',    'and in the mode it had' );

    # The same for the record of the previous owner.
    unlink "$a/.pre-r1-owner", "$a/.owner-migrated";
    symlink $outside, "$a/.pre-r1-owner" or die;
    ( $rc, $out ) = spawn( $s, 'prepare', 'alpha' );
    is( slurp($outside), "20000\n", 'a link in the place of the record is not written through' );
};

subtest 'a fresh site is marked, and needs no walk' => sub {
    my $s = fresh_sites();
    spawn( $s, 'prepare', 'beta' );
    is( slurp("$s/beta/.owner-migrated"), "20000\n", 'it is marked as moved' );
    ok( !-e "$s/beta/.pre-r1-owner", 'and has no previous owner' );
    unlink $log;
    spawn( $s, 'prepare', 'beta' );
    is_deeply( [ grep { /^chown / } calls() ], [], 'the next prepare changes nothing' );
};

subtest 'chown-back gives the folder to the previous owner and takes the markers away' => sub {
    my $s = fresh_sites();
    my $a = legacy_site($s);
    spawn( $s, 'prepare', 'alpha' );
    unlink $log;
    my ( $rc, $out ) = spawn( $s, 'chown-back', 'alpha' );
    is( $rc, 0, 'chown-back' ) or diag $out;
    ok( !-e "$a/.owner-migrated" && !-e "$a/.pre-r1-owner", 'the markers are gone, so this image moves the folder again' );
    my $own = "$<:$gid";
    is_deeply(
        [ grep { /^chown / } calls() ],
        [ "chown -R -h $own $a/html", "chown -R -h $own $a/html-lazysite", "chown -R -h $own $a/html-lazysite-private", "chown $own $a" ],
        'each tree, then the folder, to the previous owner'
    );
    my ($drop) = grep { /^setpriv / } calls();
    like( $drop, qr/^setpriv --regid \Q$gid\E --groups \Q$gid\E -- /, 'as root in the folder\'s own group (the site\'s, once it is moved), so the last step can be the folder\'s own' );

    ( $rc, $out ) = spawn( $s, 'chown-back', 'ghost' );
    isnt( $rc, 0, 'a site with no uid is refused' );
    ( $rc, $out ) = spawn( $s, 'chown-back', '--all' );
    is( $rc, 0, '--all: every site in uids.conf that has a folder' ) or diag $out;
    ( $rc, $out ) = spawn( $s, 'chown-back' );
    isnt( $rc, 0, 'with no name it is refused' );
};

subtest 'chown-back is root\'s' => sub {
    my $s = fresh_sites();
    legacy_site($s);
    spawn( $s, 'prepare', 'alpha' );
    local %ENV = ( %ENV, LAZYSITE_SITES => $s, LAZYSITE_LEGACY_UID => $<, LAZYSITE_LEGACY_GID => $gid );
    delete @ENV{qw(LAZYSITE_SETPRIV LAZYSITE_CHOWN)};
    my $cmd = join ' ', map { quotemeta } $^X, $spawn, 'chown-back', 'alpha';
    my $out = `$cmd 2>&1`;
SKIP: {
        skip 'as root it is allowed', 2 if $> == 0;
        isnt( $? >> 8, 0, 'refused when it is not root, whatever it is told' );
        like( $out, qr/root/, 'and says so' );
    }
};

# ---- lazysite-sites chown-back: the sites stop, and stay stopped ------------------------------
subtest 'lazysite-sites chown-back holds the site, then gives it back, and leaves it held' => sub {
    my $s   = fresh_sites();
    my $run = "$t/run$n";
    make_path("$run/sites");
    my $a = legacy_site($s);
    spit( "$s/sites.conf", "alpha alpha.example.test\n" );
    spawn( $s, 'prepare', 'alpha' );
    unlink $log;
    local %ENV = (
        %ENV, %STUB, LAZYSITE_SITES => $s, LAZYSITE_RUN_DIR => $run, LAZYSITE_PERL => $^X, LAZYSITE_ENGINE => $root,
        LAZYSITE_LEGACY_UID => $<, LAZYSITE_LEGACY_GID => $gid,
    );
    delete $ENV{PERL5LIB};
    my $cmd = join ' ', map { quotemeta } 'bash', "$pkg/lazysite-sites", 'chown-back', 'alpha';
    my $out = `$cmd 2>&1`;
    is( $? >> 8, 0, 'chown-back' ) or diag $out;
    ok( -e "$run/hold/alpha", 'the site is held: it does not start again on this image' );
    ok( !-e "$a/.owner-migrated", 'and has no marker' );
    like( $out, qr/held/,            'saying it is held' );
    like( $out, qr/previous image/i, 'and what to do next' );
    ( $? >> 8 ) == 0 or return;
    my $cmd2 = join ' ', map { quotemeta } 'bash', "$pkg/lazysite-sites", 'chown-back';
    $out = `$cmd2 2>&1`;
    isnt( $? >> 8, 0, 'with no name it is refused' );
};

# ---- the container: a site moves at its first start, and not before ---------------------------
subtest 'the container starts idle and moves a site only when it wakes' => sub {
    my $s   = fresh_sites();
    my $a   = legacy_site($s);
    my $eng = "$t/eng$n";
    my $run = "$t/run$n";
    make_path( "$eng/tools", "$eng/installers/nginx" );
    spit( "$eng/installers/nginx/vhost-one-rule-pool.conf.example", slurp("$root/installers/nginx/vhost-one-rule-pool.conf.example") );
    spit( "$eng/VERSION",               "9.9.9\n" );
    spit( "$eng/release-manifest.json", qq({"version":"9.9.9"}) );
    spit( "$eng/install.pl",            <<"STUB" );
use strict; use warnings;
open my \$l, '>>', '$t/install$n.args'; print {\$l} "\@ARGV\\n"; close \$l;
my (\$d) = grep { \$ARGV[\$_] eq '--docroot' } 0 .. \$#ARGV;
open my \$s, '>', "\$ARGV[\$d + 1]-lazysite/.install-state.json" or die "state: \$!"; print {\$s} qq({"version":"9.9.9"}); close \$s;
STUB
    spit( "$eng/tools/lazysite-pool.pl", <<"STUB" );
use strict; use warnings; use IO::Socket::UNIX ();
\$SIG{TERM} = sub { exit 0 };
my %a = \@ARGV; my \$i = \$a{'--instance'};
my \$sock = "\$a{'--run-dir'}/\$i.sock"; unlink \$sock;
my \$l = IO::Socket::UNIX->new( Local => \$sock, Listen => 5 ) or die "listen \$sock: \$!";
while (1) { my \$c = \$l->accept or next; close \$c }
STUB
    spit( "$eng/tools/lazysited.pl", "exit 1 if grep { \$_ eq '--wanted' } \@ARGV; \$SIG{TERM} = sub { exit 0 }; sleep 1 while 1;\n" );
    spit( "$t/nginx$n", "#!/bin/bash\n[ \"\${1:-}\" = -t ] && exit 0\ntrap 'exit 0' TERM\ntrap '' HUP\nwhile :; do sleep 0.2; done\n" );
    spit( "$t/curl$n", "#!/bin/bash\nprintf 200\n" );
    spit( "$t/waker$n", "use strict; use warnings; \$SIG{TERM} = sub { exit 0 }; sleep 1 while 1;\n" );
    chmod 0755, "$t/nginx$n", "$t/curl$n";
    spit( "$a/html-lazysite/.install-state.json", qq({"version":"9.9.9"}) ); # installed, as the previous image left it
    spit( "$s/sites.conf", "alpha alpha.example.test\n" );
    unlink $log;

    # n966: the container is its own process group; stopping it clears the whole group.
    my $pid = ContainerStubs::group_start(
        sub {
            delete $ENV{PERL5LIB};
            @ENV{
                qw(LAZYSITE_SITES LAZYSITE_RUN_DIR LAZYSITE_NGINX_DIR LAZYSITE_ENGINE LAZYSITE_PERL LAZYSITE_NGINX
                    LAZYSITE_CURL LAZYSITE_WAKER LAZYSITE_POOL_WAIT LAZYSITE_ON_DEMAND LAZYSITE_SERVING_GROUP)
                }
                = ( $s, $run, "$t/ngx$n", $eng, $^X, "$t/nginx$n", "$t/curl$n", "$t/waker$n", 20, 1, $STUB{LAZYSITE_SERVING_GROUP} );
            @ENV{ keys %STUB } = values %STUB;
            open STDOUT, '>',  "$t/run$n.log";
            open STDERR, '>&', \*STDOUT;
        },
        'bash', "$pkg/entrypoint.sh", 'run'
    );
    push @main::GROUPS, $pid;
    my $stop = sub { ContainerStubs::group_stop( $pid, 20 ) };
    my $state = sub { return ( split /\t/, slurp("$run/status/alpha") // '' )[0] // '' };
    my $wait  = sub {
        my ( $want, $secs ) = @_;
        for ( 1 .. $secs * 10 ) { return 1 if $state->() eq $want; select undef, undef, undef, 0.1 }
        diag "alpha is '" . $state->() . "', not '$want'; the log:\n" . ( slurp("$t/run$n.log") // '' );
        return 0;
    };

    ok( $wait->( 'idle', 60 ), 'at container start the installed site is idle' ) or return $stop->();
    ok( !-e "$s/uids.conf",       'it has no uid yet' );
    ok( !-e "$a/.owner-migrated", 'its folder is as the previous image left it' );
    is_deeply( [ grep { m{chown -R|/alpha\b|install\.pl|--reuid 2} } calls() ], [], q(nothing was moved, and nothing run as the site) );

    # The first request: the waker writes wake/NAME and signals the supervisor.
    open my $w, '>', "$run/wake/alpha" or die $!;
    close $w;
    kill 'USR1', slurp("$run/supervisor.pid") =~ /(\d+)/;
    ok( $wait->( 'serving', 90 ), 'a request wakes it, and it serves' ) or return $stop->();
    is( slurp("$s/uids.conf"),       "alpha 20000\n", 'it has its uid' );
    is( slurp("$a/.owner-migrated"), "20000\n",       'its folder was moved' );
    ok( -e "$s/.installed/alpha", 'and the supervisor remembers it is installed (it cannot read inside the folder)' );
    like( slurp("$t/install$n.args"), qr/--mode reinstall /, 'it was brought to the image, as an installed site is' );
    my @moved = grep { /^chown -R -h 20000:20000 / } calls();
    is( scalar @moved, 3, 'each of its trees was given to 20000, once' );
    $stop->();
};

done_testing();

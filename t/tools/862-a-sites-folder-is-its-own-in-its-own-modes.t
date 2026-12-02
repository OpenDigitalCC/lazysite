#!/usr/bin/perl
# SM1361 R1 (n959; rulings 360-362): A SITE'S FOLDER IS ITS OWN, IN ITS OWN MODES.
#
# `lazysite-spawn prepare NAME` makes a site's folder belong to the site's uid (gid = uid):
#
#   - a fresh site's folder and its three trees (html, html-lazysite, html-lazysite-private)
#     are made 2770, the uid's, no world bits;
#   - a folder that was www-data's (or whoever the previous owner was) is given to the uid,
#     every file and directory in it, symbolic links as themselves and never through them;
#     directories are made 2770; regular files keep the owner's and the group's bits, and lose
#     the world's and any setuid or setgid bit. A symbolic link's target is never touched;
#   - the work is done as root with the previous owner's group (a root that holds no
#     DAC_OVERRIDE reads a 2770 directory through its group), and for a folder that is
#     already the site's, through the site's own;
#   - a folder that belongs to anyone else is refused, and nothing is changed;
#   - `init` makes the volume's own files root's, and the volume's directory traversable
#     and not listable.
#
# chown and the drop are stood in for (t/lib/ContainerStubs.pm) and recorded; the modes are
# real, on a fixture the test owns. The test user stands in for the previous owner, www-data
# (LAZYSITE_LEGACY_UID).
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper     qw(repo_root site_tempdir);
use PreRenameSite  qw(slurp spit);
use ContainerStubs ();

my $root  = repo_root();
my $spawn = "$root/installers/docker/lazysite-spawn";
my $t     = site_tempdir() =~ s{/site/public_html\z}{}r;
my %STUB  = ContainerStubs::env( $t, $spawn );
my $log   = $STUB{LAZYSITE_STUB_LOG};
my $gid   = ( split ' ', $( )[0];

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

sub file {
    my ( $p, $mode, $body ) = @_;
    spit( $p, $body // "x\n" );
    chmod $mode, $p;
}

sub dir {
    my ( $p, $mode ) = @_;
    make_path($p);
    chmod $mode, $p;
}

subtest 'a folder that was the previous owner\'s is given to the site, in the site\'s modes' => sub {
    my $s = fresh_sites();
    my $a = "$s/alpha";
    dir( $a,                         02775 );
    dir( "$a/html",                  02775 );
    dir( "$a/html/sub",              00755 );
    dir( "$a/html-lazysite",         02775 );
    dir( "$a/html-lazysite/auth",    00700 );
    dir( "$a/html-lazysite-private", 02770 );
    file( "$a/html/index.md",               0664 );
    file( "$a/html/run.sh",                 0755 );
    file( "$a/html/setuid",                 04755 );
    file( "$a/html/world",                  0666 );
    file( "$a/html-lazysite/lazysite.conf", 0644 );
    file( "$a/html-lazysite/auth/users",    0600 );
    my $out = "$t/outside$n";
    file( $out, 0666 );
    dir( "$out.d", 0777 );
    symlink $out,           "$a/html/link"     or die;
    symlink "$out.d",       "$a/html/linkdir"  or die;
    symlink "/nonexistent", "$a/html/dangling" or die;
    unlink $log;

    my ( $rc, $text ) = spawn( $s, 'prepare', 'alpha' );
    is( $rc,   0,         'prepared' ) or diag $text;
    is( $text, "20000\n", 'and the uid is printed alone' );

    for my $d ( $a, "$a/html", "$a/html/sub", "$a/html-lazysite", "$a/html-lazysite/auth", "$a/html-lazysite-private" ) {
        is( mode_of($d), '2770', "$d: 2770 (the group's, setgid, nothing for the world)" );
    }
    is( mode_of("$a/html/index.md"), '0660', '0664 -> 0660' );
    is( mode_of("$a/html/run.sh"), '0750', '0755 -> 0750: the group keeps what it had, the world loses it' );
    is( mode_of("$a/html/setuid"),                 '0750', 'a setuid bit goes' );
    is( mode_of("$a/html/world"),                  '0660', '0666 -> 0660' );
    is( mode_of("$a/html-lazysite/lazysite.conf"), '0640', '0644 -> 0640' );
    is( mode_of("$a/html-lazysite/auth/users"), '0600', 'and what was owner-only stays so' );
    is( mode_of($out),     '0666', 'a file a link points at is not touched' );
    is( mode_of("$out.d"), '0777', 'nor is a directory a link points at' );
    ok( -l "$a/html/link" && -l "$a/html/linkdir" && -l "$a/html/dangling", 'the links are still links' );

    my @c = calls();
    is_deeply(
        [ grep { /^chown / } @c ],
        [ "chown -R -h 20000:20000 $a/html",
            "chown -R -h 20000:20000 $a/html-lazysite",
            "chown -R -h 20000:20000 $a/html-lazysite-private",
            "chown 20000:20000 $a",
            "chown 20000:20000 $a/.pre-r1-owner",
            "chown 20000:20000 $a/.owner-migrated",
        ],
        'every tree is given to 20000 and the folder last, so a run that stops half way is still the old owner\'s'
    );
    ok( ( grep { $_ eq "setpriv --regid $gid --groups $gid -- $^X $spawn tree alpha 20000 @{[$<]}:$gid" } @c ),
        'the walk is run as root in the previous owner\'s group, and in no other' )
        or diag join "\n", @c;
};

subtest 'a fresh site: the folder and its three trees, the site\'s and nobody else\'s' => sub {
    my $s = fresh_sites();
    unlink $log;
    my ( $rc, $text ) = spawn( $s, 'prepare', 'beta' );
    is( $text, "20000\n", 'the first site of this volume' );
    for my $d ( '', qw(html html-lazysite html-lazysite-private) ) {
        is( mode_of("$s/beta/$d"), '2770', "beta/$d: 2770" );
    }
    my @c = calls();
    is_deeply(
        [ grep { /^chown / } @c ],
        [ "chown 20000:20000 $s/beta",
            "chown 20000:20000 $s/beta/html",
            "chown 20000:20000 $s/beta/html-lazysite",
            "chown 20000:20000 $s/beta/html-lazysite-private",
            "chown 20000:20000 $s/beta/.owner-migrated",
        ],
        'the folder is given to the uid first, and each tree made in it is the uid\'s'
    );
    ok( ( grep { $_ eq "setpriv --regid 20000 --groups 20000 -- $^X $spawn tree beta 20000 -" } @c ),
        'the trees are made as root in the site\'s own group' ) or diag join "\n", @c;
    ( $rc, $text ) = spawn( $s, 'prepare', '--bare', 'gamma' );
    is( $text, "20001\n", '--bare: the next uid' );
    is_deeply( [ glob "$s/gamma/*" ], [], '--bare: and a folder with nothing in it' );
    is( mode_of("$s/gamma"), '2770', '--bare: 2770' );
};

subtest 'a folder that is anyone else\'s is refused, and nothing is changed' => sub {
    my $s = fresh_sites();
    dir( "$s/alpha/html", 02775 );
    chmod 02775, "$s/alpha";
    unlink $log;
    my $text;
    my $rc;
    {
        local %ENV = ( %ENV, %STUB, LAZYSITE_SITES => $s, LAZYSITE_LEGACY_UID => $< + 1, LAZYSITE_LEGACY_GID => $gid );
        my $cmd = join ' ', map { quotemeta } $^X, $spawn, 'prepare', 'alpha';
        $text = `$cmd 2>&1`;
        $rc   = $? >> 8;
    }
    isnt( $rc, 0, 'refused' );
    like( $text, qr/belongs to uid \d+:\d+, which is neither 20000:20000 nor the previous owner's/, 'saying whose it is' );
    is( mode_of("$s/alpha/html"), '2775', 'and nothing was changed' );
    is_deeply( [ calls() ], [], 'no chown, no drop' );
    symlink "$t", "$s/linked" or die;
    ( $rc, $text ) = spawn( $s, 'prepare', 'linked' );
    isnt( $rc, 0, 'a site folder that is a symbolic link is refused' );
};

subtest 'init: the volume\'s own files are root\'s' => sub {
    my $s = fresh_sites();
    file( "$s/sites.conf",     0666, "a a.example.test\n" );
    file( "$s/uids.conf",      0664, "a 20000\n" );
    file( "$s/redirects.conf", 0644, "" );
    chmod 02775, $s;
    unlink $log;
    my ( $rc, $text ) = spawn( $s, 'init' );
    is( $rc,         0,      'init' ) or diag $text;
    is( mode_of($s), '0711', 'the directory is traversable by a site and listed by nobody' );
    is( mode_of("$s/$_"), '0640', "$_ is root's, the web server's group may read it, nobody else" ) for qw(sites.conf uids.conf redirects.conf);
    ok( !-e "$s/always-on.conf", 'a file that is not there is not made' );
    is_deeply(
        [ calls() ],
        [ map { "chown 0:19000 $s$_" } '', '/sites.conf', '/redirects.conf', '/uids.conf' ],
        'each is given to root and the web server\'s group'
    );
};

done_testing();

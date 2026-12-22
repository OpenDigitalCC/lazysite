#!/usr/bin/perl
#
# SM1609: A FULL RESTORE CHANGES GROUP AND MODE ON A HANDLE IT OPENED WITHOUT FOLLOWING A LINK.
#
# regroup_extracted (SM1599) checked each path with -l and then called chown and chmod BY PATH,
# which follow a link. Run as root, with the site user able to write in the docroot, a path swapped
# for a link between the check and the call would have root change the group and mode of the link's
# target. Perl has no lchown, so the change is made on a handle opened with O_NOFOLLOW.
#
# The race is made deterministic: chown and chmod are replaced by recorders that, on the first call,
# do what the site user would do in the window - move the path aside and put a link to a file
# OUTSIDE the docroot in its place - and then say which inode the call would change (a path is
# looked up now, after the swap; a handle is the file it was opened on). A fix that still acts by
# path changes the outside file and is red; one that acts on the handle never does. Nothing here
# needs a second group or root: what is asserted is the inode and the mode, not a real chgrp.
#
# The subs are taken out of install.pl as text (as t/tools/1012 does), so that what runs is the
# installer's own code.
use strict;
use warnings;
no warnings 'once';
use Test::More;
use File::Path qw(make_path);
use Cwd        qw(abs_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(site_tempdir);

my ( @LOG, $SWAP );

sub ident {
    my ($x) = @_;
    my @s = stat $x;
    return @s ? "$s[0]:$s[1]" : 'none';
}

BEGIN {
    *CORE::GLOBAL::chown = sub {
        $SWAP->() if $SWAP;
        undef $SWAP;
        push @LOG, [ chown => ident( $_[2] ) ];
        return 1;
    };
    *CORE::GLOBAL::chmod = sub {
        $SWAP->() if $SWAP;
        undef $SWAP;
        push @LOG, [ chmod => ident( $_[1] ) ];
        return CORE::chmod(@_);
    };
}

my $ROOT = "$FindBin::Bin/../..";

sub slurp {
    my ($f) = @_;
    open my $fh, '<', $f or die "$f: $!";
    local $/;
    return scalar <$fh>;
}

sub sub_text {
    my ( $src, $name ) = @_;
    $src =~ /^(sub \Q$name\E \{.*?^\})/ms or die "no sub $name in install.pl";
    return $1;
}

my $inst = slurp("$ROOT/install.pl");
my $code = join "\n\n", map { sub_text( $inst, $_ ) } qw(_nf_is_root _nf_expected _open_nofollow _nf_register_root _nf_say_why _nf_say_unreadable _chmod_nofollow _chown_nofollow _adopt_site_group _lay_dir_group regroup_extracted);
eval "package InstSeam; use strict; use warnings;\n"
    . "use Fcntl qw(O_RDONLY O_NOFOLLOW O_NONBLOCK O_NOCTTY); use Errno (); use Cwd qw(abs_path); use File::Basename qw(dirname basename);\n"
    . 'our ( $SERVING_GID, $INSTALL_DOCROOT, $GROUP_ADOPT_FAILED, $NF_PROC, $NF_AS_ROOT, $NF_WHY, %NF_SAID, %NF_ROOT );' . "\n$code\n1;" or die $@;

my $t   = site_tempdir() =~ s{/site/public_html\z}{}r;
my $doc = "$t/doc";
my $out = "$t/outside";
make_path( $doc, "$out/dir" );
chmod 0755, $doc;

sub fresh_outside {
    CORE::chmod 0770, "$out/dir";
    open my $fh, '>', "$out/file" or die $!;
    print {$fh} "outside\n";
    close $fh;
    CORE::chmod 0640, "$out/file";
    return;
}
fresh_outside();
my $out_dir_id  = ident("$out/dir");
my $out_file_id = ident("$out/file");

sub mode_of { return ( stat $_[0] )[2] & 07777 }

# A gid no one has: a chown is recorded, never done, and always asked for.
$InstSeam::INSTALL_DOCROOT = $doc;
$InstSeam::SERVING_GID     = ( split ' ', $( )[0] + 4242;

sub swapper {
    my ( $path, $to ) = @_;
    return sub { rename $path, "$path.aside" or die "aside: $!"; symlink $to, $path or die "link: $!" };
}

# ---- the window: a directory swapped for a link between the check and the call ----
subtest 'a directory swapped for a link after it was opened: the original is changed, the target is not' => sub {
    fresh_outside();
    make_path("$doc/d");
    CORE::chmod 0775, "$doc/d";
    my $orig_id = ident("$doc/d");
    @LOG  = ();
    $SWAP = swapper( "$doc/d", "$out/dir" );
    InstSeam::_lay_dir_group( "$doc/d", abs_path($doc) . '/d' );
    ok( !defined $SWAP, 'the swap happened inside the change (the recorder ran it)' );
    ok( -l "$doc/d",    'the path is now a link to the outside directory' );
    is( mode_of("$out/dir"), 0770, 'the outside directory\'s mode is unchanged (no setgid)' );
    is( ident("$out/dir"), $out_dir_id, 'and it is the same directory' );
    is_deeply( [ grep { $_->[1] eq $out_dir_id } @LOG ], [], 'no chown or chmod acted on the outside directory' ) or diag explain \@LOG;
    ok( ( mode_of("$doc/d.aside") & 02000 ), 'the directory that was opened took the setgid bit' );
    is( $LOG[-1][1], $orig_id, 'the change was made on the inode that was opened' );
};

subtest 'a file swapped for a link after it was opened: the group is asked for on the original' => sub {
    fresh_outside();
    open my $fh, '>', "$doc/f" or die $!;
    close $fh;
    my $orig_id = ident("$doc/f");
    @LOG  = ();
    $SWAP = swapper( "$doc/f", "$out/file" );
    InstSeam::_adopt_site_group( "$doc/f", abs_path($doc) . '/f' );
    ok( -l "$doc/f", 'the path is now a link to the outside file' );
    is_deeply( [ grep { $_->[1] eq $out_file_id } @LOG ], [], 'no chown acted on the outside file' ) or diag explain \@LOG;
    is_deeply( \@LOG, [ [ chown => $orig_id ] ], 'the chown was on the inode that was opened' );
    is( mode_of("$out/file"), 0640, 'the outside file\'s mode is unchanged' );
};

# ---- a link already there: left alone, nothing counted as a failure ----
subtest 'a link to a file or a directory outside the docroot is refused by the open itself' => sub {
    fresh_outside();
    symlink "$out/dir",  "$doc/ldir"  or die $!;
    symlink "$out/file", "$doc/lfile" or die $!;
    @LOG                          = ();
    $InstSeam::GROUP_ADOPT_FAILED = 0;
    InstSeam::_lay_dir_group("$doc/ldir");
    InstSeam::_adopt_site_group("$doc/lfile");
    is( InstSeam::_chmod_nofollow( 0777, "$doc/lfile" ), 0, 'a chmod of a link changes nothing' );
    is( InstSeam::_chmod_nofollow( 0777, "$doc/ldir" ), 0, 'nor of a link to a directory' );
    is_deeply( \@LOG, [], 'no chown or chmod was made' );
    is( mode_of("$out/dir"),           0770, 'the outside directory is as it was' );
    is( mode_of("$out/file"),          0640, 'the outside file is as it was' );
    is( $InstSeam::GROUP_ADOPT_FAILED, 0, 'and a link is a skip, not a failed adoption' );
};

subtest 'a link in a directory above the path is refused when the real path is held' => sub {
    fresh_outside();
    symlink $out, "$doc/up" or die $!;
    ok( -f "$doc/up/file", 'the path resolves, through the link, to a regular file' );
    my $fh = InstSeam::_open_nofollow( "$doc/up/file", abs_path($doc) . '/up/file' );
    ok( !defined $fh, 'the handle is refused: the kernel put it outside the docroot' );
    ok( defined InstSeam::_open_nofollow("$out/file"), 'with no path to hold it to, an ordinary file opens' );
};

# ---- the whole walk, over an archive that carries links ----
subtest 'regroup_extracted over an archive with links: members regrouped, the targets untouched' => sub {
    fresh_outside();
    my $stage = "$t/stage";
    make_path("$stage/d/sub");
    for my $f ( "$stage/d/f", "$stage/d/sub/g" ) {
        open my $fh, '>', $f or die $!;
        close $fh;
    }
    symlink "$out/dir",  "$stage/linkdir"  or die $!;
    symlink "$out/file", "$stage/linkfile" or die $!;
    my $tgz = "$t/with-links.tar.gz";
    system( 'tar', 'czf', $tgz, '-C', $stage, '.' ) == 0 or die 'tar failed';
    my $into = "$t/into";
    make_path($into);
    system( 'tar', 'xzf', $tgz, '-C', $into, '--no-same-owner', '--no-same-permissions' ) == 0 or die 'untar failed';
    CORE::chmod 0775, "$into/d", "$into/d/sub";
    ok( -l "$into/linkdir" && -l "$into/linkfile", 'the links were extracted as links' );
    local $InstSeam::INSTALL_DOCROOT = $into;
    @LOG = ();
    my $n = InstSeam::regroup_extracted( $tgz, $into );
    ok( $n >= 4, "the walk regrouped what it should ($n paths)" );
    is_deeply( [ grep { $_->[1] eq $out_dir_id || $_->[1] eq $out_file_id } @LOG ], [], 'nothing acted on the outside targets' )
        or diag explain \@LOG;
    is( mode_of("$out/dir"),  0770, 'the outside directory\'s mode is unchanged' );
    is( mode_of("$out/file"), 0640, 'the outside file\'s mode is unchanged' );
    ok( ( mode_of("$into/d") & 02000 ) && ( mode_of("$into/d/sub") & 02000 ), 'the extracted directories took the setgid bit' );
    ok( scalar( grep { $_->[0] eq 'chown' && $_->[1] eq ident("$into/d/f") } @LOG ), 'and a member file was given its group' );
};

# ---- review: no /proc as root is a refusal, with the reason; not a skipped check ----
subtest 'as root with no /proc, the change is refused and says why' => sub {
    fresh_outside();
    local $InstSeam::NF_AS_ROOT = 1;
    local $InstSeam::NF_PROC    = "$t/no-such-proc";
    my $err = '';
    {
        local *STDERR;
        open STDERR, '>', \$err or die;
        is( InstSeam::_chmod_nofollow( 0600, "$out/file" ),  0, 'the chmod is refused' );
        is( InstSeam::_chown_nofollow( -1, 0, "$out/file" ), 0, 'and the chown' );
    }
    is( mode_of("$out/file"), 0640, 'the file is as it was' );
    like( $err, qr/refusing to change .* as root: .*no-such-proc is not readable/, 'the reason is named, once' );
    is( scalar( () = $err =~ /refusing/g ), 1, 'said once for the one reason' );
    local $InstSeam::NF_AS_ROOT = 0;
    ok( defined InstSeam::_open_nofollow("$out/file"), 'not root: the same missing /proc does not refuse (it is only the extra check)' );
};

# ---- review: what is not a regular file or a directory is never opened ----
subtest 'a pipe is refused before it is opened (an open of one would block)' => sub {
    require POSIX;
    my $fifo = "$doc/pipe";
    POSIX::mkfifo( $fifo, 0600 ) or die "mkfifo: $!";
    my $fh = InstSeam::_open_nofollow($fifo);
    ok( !defined $fh, 'the open is refused' );
    is( InstSeam::_chmod_nofollow( 0666, $fifo ), 0,    'and no chmod is made' );
    is( mode_of($fifo),                           0600, 'its mode is as it was' );
    ok( defined InstSeam::_open_nofollow("$out/file"), 'a regular file still opens' );
    ok( defined InstSeam::_open_nofollow("$out/dir"),  'and a directory' );
};

# ---- review: a member that cannot be opened for reading is left unchanged, and named ----
subtest 'a mode-0 file or a closed directory is left as it is, with one warning naming it' => sub {
    my $mine = "$doc/closed";
    open my $fh, '>', $mine or die $!;
    close $fh;
    CORE::chmod 0000, $mine;
    make_path("$doc/closeddir");
    CORE::chmod 0000, "$doc/closeddir";
    for my $as_root ( 0, 1 ) {
        local $InstSeam::NF_AS_ROOT = $as_root;
        %InstSeam::NF_SAID = ();
        my $err = '';
        {
            local *STDERR;
            open STDERR, '>', \$err or die;
            is( InstSeam::_chmod_nofollow( 0600, $mine ),          $> == 0 ? 1 : 0, "as root=$as_root: the file is not changed by path" );
            is( InstSeam::_chmod_nofollow( 0600, $mine ),          $> == 0 ? 1 : 0, '... asked twice' );
            is( InstSeam::_chmod_nofollow( 0700, "$doc/closeddir" ), $> == 0 ? 1 : 0, '... nor the closed directory' );
        }
        if ( $> != 0 ) {
            is( mode_of($mine),          0, 'the file is as it was' );
            is( mode_of("$doc/closeddir"), 0, 'the directory is as it was' );
            is( scalar( () = $err =~ /\Q$mine\E$/mg ), 1, 'the file is named once' );
            like( $err, qr/\Q$doc\/closeddir\E/, 'and the directory is named' );
        }
    }
    CORE::chmod 0600, $mine;
    CORE::chmod 0700, "$doc/closeddir";
};

# ---- review: a path outside the docroot is held to its own tree's real path, resolved at the start ----
subtest 'a link above a path in a registered tree outside the docroot is refused' => sub {
    my $tree = "$t/tree";
    make_path("$tree/inner");
    open my $fh, '>', "$tree/inner/file" or die $!;
    close $fh;
    %InstSeam::NF_ROOT = ();
    InstSeam::_nf_register_root($tree);
    my $real = abs_path($tree);
    is( $InstSeam::NF_ROOT{$tree}, $real, 'the tree is resolved once, when registered' );
    is( InstSeam::_nf_expected("$tree/inner/file"), "$real/inner/file", 'a path in it is expected under that real path' );
    ok( defined InstSeam::_open_nofollow("$tree/inner/file"), 'and opens' );
    # a link planted above the path after the start
    rename "$tree/inner", "$tree/inner.aside" or die $!;
    symlink "$tree/inner.aside", "$tree/inner" or die $!;
    ok( -f "$tree/inner/file", 'the path still resolves, through the link' );
    ok( !defined InstSeam::_open_nofollow("$tree/inner/file"), 'but the open is refused: the kernel puts it elsewhere than the tree' );
    # a tree not made yet is its nearest existing parent's real path and the name
    InstSeam::_nf_register_root("$t/later/deeper");
    is( $InstSeam::NF_ROOT{"$t/later/deeper"}, abs_path($t) . '/later/deeper', 'a tree not made yet is held to a place' );
    %InstSeam::NF_ROOT = ();
};

# ---- scope: no chown or chmod in install.pl acts on a path ----
subtest 'every chown and chmod in install.pl is on a handle (or a helper that opens one)' => sub {
    my @lines = split /\n/, $inst;
    my @by_path;
    for my $n ( 0 .. $#lines ) {
        my $l = $lines[$n];
        next if $l        =~ /^\s*#/;
        ( my $code = $l ) =~ s/\s+#.*\z//;
        next unless $code =~ /\b(?:chmod|chown)\b/;
        next if $code =~ /_chmod_nofollow|_chown_nofollow|sub _chmod_nofollow|sub _chown_nofollow/;
        next if $code =~ /sub \{ (?:chmod|chown) /; # the by-path fallback, after an lstat, never as root
        next if $code =~ /\$(?:fh|out|tmpfh)\b/;
        push @by_path, ( $n + 1 ) . ": $code";
    }
    is_deeply( \@by_path, [], 'no chown or chmod by path' ) or diag join "\n", @by_path;
};

subtest 'a chown that must find the owner it expects reads it from the handle' => sub {
    fresh_outside();
    @LOG = ();
    is( InstSeam::_chown_nofollow( -1, 0, "$out/file", undef, $> + 1 ), 0, 'a file not owned by the expected owner is left alone' );
    is_deeply( \@LOG, [], 'no chown was made' );
    is( InstSeam::_chown_nofollow( -1, 0, "$out/file", undef, $> ), 1, 'one that is owned by it is given' );
    is( scalar(@LOG),                                               1, 'by one chown' );
    symlink "$out/file", "$doc/ownlink" or die $!;
    @LOG = ();
    is( InstSeam::_chown_nofollow( -1, 0, "$doc/ownlink", undef, $> ), 0, 'a link is not followed' );
    is_deeply( \@LOG, [], 'and no chown was made' );
};

done_testing();

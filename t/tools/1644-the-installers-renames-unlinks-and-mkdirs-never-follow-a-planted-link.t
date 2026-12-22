#!/usr/bin/perl
#
# SM1632: THE INSTALLER'S RENAMES, UNLINKS AND MKDIRS DO NOT FOLLOW A LINK A SITE USER PLANTS.
#
# SM1621 put the installer's content writes through a directory held open without following a link.
# What was left went by path: the rename of a temp file over its destination, the unlinks of orphans,
# caches and old backups, the relinks, the mkdirs, the log directory. Run as root, with a site user
# able to write in the directory, a link planted at the name or a directory swapped for a link
# between a check and the call sent root's rename, unlink or mkdir to a file outside the site.
#
# They are now three helpers beside _put_nofollow: _unlink_nofollow, _rename_nofollow and
# _symlink_nofollow. Each opens the directory with _open_nofollow and takes the name through the
# held handle (/proc/self/fd/N), the one mechanism _put_nofollow uses. A link AT the name is removed
# or renamed as a link; a link in a directory ABOVE it is refused, named on STDERR, and the run goes on.
#
# The helpers and the subs that use them are taken out of install.pl as text (as t/tools/1040 does),
# so the code that runs is the installer's own. Two kinds of proof for each operation: a link
# planted before the call (at the name, and above it), and, where a walk or a check comes first, a
# directory swapped for a link IN THE WINDOW, between the held handle and the call. In every case
# what is asserted is the file or directory OUTSIDE the site: it is unchanged. The plain case, with
# no link, is asserted to do its work.
use strict;
use warnings;
no warnings 'once';
use Test::More;
use File::Path qw(make_path);
use Cwd        qw(abs_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(site_tempdir);

my @HOOK
  ; # [ call, pattern on its first path, code ]: run once, in the window before that call

sub _window {
    my ( $call, $path ) = @_;
    return unless @HOOK && $HOOK[0][0] eq $call && $path =~ $HOOK[0][1];
    my $h = shift @HOOK;
    $h->[2]->();
    return;
}

BEGIN {
    *CORE::GLOBAL::rename =
      sub { _window( 'rename', $_[0] ); return CORE::rename( $_[0], $_[1] ) };
    *CORE::GLOBAL::symlink =
      sub { _window( 'symlink', $_[1] ); return CORE::symlink( $_[0], $_[1] ) };
    *CORE::GLOBAL::mkdir = sub {
        _window( 'mkdir', $_[0] );
        return @_ > 1 ? CORE::mkdir( $_[0], $_[1] ) : CORE::mkdir( $_[0] );
    };
    *CORE::GLOBAL::unlink = sub {
        _window( 'unlink', $_[0] // '' ) if @_;
        return @_ ? CORE::unlink(@_) : CORE::unlink($_);
    };
}

my $ROOT = "$FindBin::Bin/../..";

sub slurp {
    my ($f) = @_;
    open my $fh, '<:raw', $f or die "$f: $!";
    local $/;
    return scalar <$fh>;
}

sub put {
    my ( $f, $text ) = @_;
    open my $fh, '>:raw', $f or die "$f: $!";
    print {$fh} $text;
    close $fh;
    return;
}

sub sub_text {
    my ( $src, $name ) = @_;
    my $text =
        $src =~ /^(sub \Q$name\E \{[^\n]*\}[ \t]*)$/m ? $1
      : $src =~ /^(sub \Q$name\E \{.*?^\})/ms         ? $1
      :        die "no sub $name in install.pl";
    my $n = () = $text =~ /^sub \w+/mg;
    die "the text taken for $name holds $n subs, not one" unless $n == 1;
    return $text;
}

my $inst = slurp("$ROOT/install.pl");
my $code = join "\n\n",
  map { sub_text( $inst, $_ ) }
  qw(_nf_is_root _nf_register_root _nf_expected _open_nofollow _nf_say_why _nf_say_unreadable
  _tmp_excl _put_nofollow _put_or_refuse _say_put_refused _mkdir_nofollow _make_path_nofollow
  _held_dir _unlink_nofollow _rename_nofollow _symlink_nofollow _nf_result
  _unlink_or_refuse _rename_or_refuse _symlink_or_refuse
  _chmod_nofollow _adopt_site_group _is_symlink _refuse_symlink make_declared_path create_runtime_paths
  _replace_conf _write_conf_key _conf_path convert_address_profiles_store rewrite_template_calls
  write_backup_sha256 sha256_of remove_page_file invalidate_rendered_html apply_retention _backup_files
  audit_append extensions_rename _old_ext_dir lazysite_dir_for resolve_placeholders info
  link_extension_endpoints endpoint_links create_backup);
eval "package InstSeam; use strict; use warnings;\n"
  . "use Fcntl qw(O_RDONLY O_WRONLY O_APPEND O_CREAT O_EXCL O_NOFOLLOW O_NONBLOCK O_NOCTTY); use Errno (); use Cwd qw(abs_path);\n"
  . "use File::Basename qw(dirname basename); use File::Path qw(make_path remove_tree); use File::Find (); use Digest::SHA (); use JSON::PP (); use POSIX qw(strftime);\n"
  . 'our ( $SERVING_GID, $INSTALL_DOCROOT, $GROUP_ADOPT_FAILED, $NF_PROC, $NF_AS_ROOT, $NF_WHY, %NF_SAID, %NF_ROOT, $SHARED_ENGINE );'
  . "\n"
  . 'our ( %INSTALL_DIR_MODE, %opt, %DIRS_LEFT );' . "\n"
  . "sub mode_for { return 0644 }\n"
  . "sub _sha256_tag { return 'sha256:written' }\n"
  . "$code\n1;"
  or die $@;

my $t = site_tempdir() =~ s{/site/public_html\z}{}r;
my $n = 0;

# A fresh site (docroot, with its lazysite directory) and a fresh outside, under the temp tree.
sub site {
    my $leaf = 'c' . ++$n;
    my $d    = "$t/$leaf/doc";
    my $o    = "$t/$leaf/outside";
    make_path( "$d/lazysite", "$o/dir" );
    chmod 0755, "$t/$leaf", $d;
    put( "$o/file", "outside\n" );
    $InstSeam::INSTALL_DOCROOT = $d;
    return ( $d, $o );
}

# Run CODE with STDERR captured; return what it printed, whether it died, and what it returned.
sub said {
    my ($code) = @_;
    my $err = '';
    open my $save, '>&', \*STDERR or die $!;
    close STDERR;
    open STDERR, '>', \$err or die $!;
    my @r    = eval { $code->() };
    my $died = $@;
    close STDERR;
    open STDERR, '>&', $save or die $!;
    return ( $err, $died, @r );
}

# What a site user does in the window: the directory is moved aside and a link to OUTSIDE put in its place.
sub swap_for_link {
    my ( $dir, $outside ) = @_;
    return sub {
        CORE::rename $dir, "$dir.aside" or die "swap $dir: $!";
        CORE::symlink $outside, $dir or die "link $dir: $!";
    };
}

sub no_warn { my ($s) = @_; $s =~ s{^.*\bwarn\b.*$}{}mg; return $s }

sub names {
    my ($d) = @_;
    return [ sort map { s{.*/}{}r } glob("$d/*") ];
}

# ---- the three helpers, with no link ----
subtest 'with no link the helpers do their work' => sub {
    my ( $d, $o ) = site();
    make_path("$d/a");
    put( "$d/a/f", "one\n" );
    ok(
        InstSeam::_rename_nofollow( "$d/a/f", "$d/a/g" ),
        '_rename_nofollow renames within a directory'
    );
    is( slurp("$d/a/g"), "one\n", 'with the content' );
    ok( !-e "$d/a/f", 'and the old name is gone' );
    make_path("$d/b");
    ok( InstSeam::_rename_nofollow( "$d/a/g", "$d/b/h" ),
        'and between two directories' );
    is( slurp("$d/b/h"), "one\n", 'with the content' );
    ok( InstSeam::_symlink_nofollow( "$d/b/h", "$d/b/lnk" ),
        '_symlink_nofollow makes a link' );
    is( readlink "$d/b/lnk", "$d/b/h", 'to what was asked' );
    ok(
        InstSeam::_unlink_nofollow("$d/b/lnk"),
        '_unlink_nofollow removes a link'
    );
    ok( !-l "$d/b/lnk" && -f "$d/b/h",        'the link and not its target' );
    ok( InstSeam::_unlink_nofollow("$d/b/h"), 'and a file' );
    ok( !-e "$d/b/h",                         'which is gone' );
    my ( $ok, $why, $refused ) = InstSeam::_unlink_nofollow("$d/b/none");
    ok( !$ok && !$refused,
        'a name that is not there fails, and is not a refusal' )
      or diag $why;
};

# ---- a link at the name: removed or renamed as a link, never followed ----
subtest
'a link at the name is unlinked and renamed as a link; what it points at is untouched'
  => sub {
    my ( $d, $o ) = site();
    make_path("$d/a");
    symlink "$o/file", "$d/a/l1" or die $!;
    symlink "$o/dir",  "$d/a/l2" or die $!;
    ok( InstSeam::_unlink_nofollow("$d/a/l1"), 'a link to a file is removed' );
    ok(
        InstSeam::_unlink_nofollow("$d/a/l2"),
        'a link to a directory is removed'
    );
    ok( !-l "$d/a/l1" && !-l "$d/a/l2", 'both links are gone' );
    is( slurp("$o/file"), "outside\n", 'the file is unchanged' );
    ok( -d "$o/dir", 'the directory is there' );
    symlink "$o/file", "$d/a/l3" or die $!;
    put( "$d/a/real", "inside\n" );
    ok(
        InstSeam::_rename_nofollow( "$d/a/real", "$d/a/l3" ),
        'a file renamed onto a link replaces the link'
    );
    is( slurp("$d/a/l3"), "inside\n", 'the name now holds the file' );
    is( slurp("$o/file"), "outside\n",
        'and the file the link pointed at is unchanged' );
    symlink "$o/file", "$d/a/l4" or die $!;
    ok( InstSeam::_rename_nofollow( "$d/a/l4", "$d/a/l5" ),
        'a link renamed is moved as a link' );
    ok( -l "$d/a/l5" && !-e "$d/a/l4",
        'it is still a link, under the new name' );
    is( slurp("$o/file"), "outside\n", 'the file is unchanged' );
  };

# ---- a link above the name: refused and named ----
subtest
'a link in a directory above the name is refused, named, and nothing outside changes'
  => sub {
    my ( $d, $o ) = site();
    make_path( "$o/dir/sub", "$d/own" );
    put( "$o/dir/f",     "victim\n" );
    put( "$o/dir/sub/g", "victim two\n" );
    put( "$d/own/mine",  "mine\n" );
    symlink "$o/dir", "$d/lk" or die $!;
    my ( $err, $died, @r ) =
      said( sub { InstSeam::_unlink_or_refuse("$d/lk/f") } );
    is( $died, '', 'unlink: no death' );
    ok( !$r[0], 'unlink: reported as not done' );
    like(
        $err,
qr{refusing to remove \Q$d/lk/f\E, which a site user could point elsewhere},
        'unlink: the refusal is named'
    ) or diag $err;
    ok( -f "$o/dir/f", 'unlink: the file beyond the link is still there' );
    ( $err, $died, @r ) =
      said( sub { InstSeam::_unlink_or_refuse("$d/lk/sub/g") } );
    ok( !$r[0] && -f "$o/dir/sub/g",
        'unlink: a link two levels up: refused too' );
    ( $err, $died, @r ) =
      said( sub { InstSeam::_rename_or_refuse( "$d/lk/f", "$d/own/f" ) } );
    ok( !$r[0] && $died eq '', 'rename: from beneath a link is refused' );
    like( $err, qr{refusing to rename \Q$d/own/f\E}, 'rename: and named' )
      or diag $err;
    ok( -f "$o/dir/f" && !-e "$d/own/f", 'rename: the file did not move' );
    ( $err, $died, @r ) = said(
        sub { InstSeam::_rename_or_refuse( "$d/own/mine", "$d/lk/mine" ) } );
    ok( !$r[0] && $died eq '',
        'rename: into a directory beneath a link is refused' );
    like( $err, qr{refusing to rename \Q$d/lk/mine\E}, 'rename: and named' )
      or diag $err;
    ok( !-e "$o/dir/mine" && -f "$d/own/mine",
        'rename: nothing arrived outside, and the source stayed' );
    ( $err, $died, @r ) = said(
        sub { InstSeam::_symlink_or_refuse( "$o/file", "$d/lk/newlink" ) } );
    ok( !$r[0] && $died eq '',
        'symlink: a link made beneath a link is refused' );
    like( $err, qr{refusing to link \Q$d/lk/newlink\E}, 'symlink: and named' )
      or diag $err;
    ok(
        !-e "$o/dir/newlink" && !-l "$o/dir/newlink",
        'symlink: nothing was made outside'
    );
    is_deeply(
        names("$o/dir"),
        [ 'f', 'sub' ],
        'the outside directory holds what it held'
    );
  };

# ---- the window: a directory swapped for a link after it was held, before the call ----
subtest
'the helpers act in the directory that was opened, not the one a link now leads to'
  => sub {
    my ( $d, $o ) = site();
    make_path("$d/u");
    put( "$d/u/f",   "inside\n" );
    put( "$o/dir/f", "victim\n" );
    @HOOK = ( [ 'unlink', qr{/f\z}, swap_for_link( "$d/u", "$o/dir" ) ] );
    my ($ok) = InstSeam::_unlink_nofollow("$d/u/f");
    is( scalar(@HOOK), 0, 'unlink: the swap happened in the window' );
    ok( $ok, 'unlink: the call completes' );
    is( slurp("$o/dir/f"), "victim\n",
        'unlink: the file the link leads to is still there' );
    ok(
        !-e "$d/u.aside/f",
        'unlink: the file in the directory that was opened is the one removed'
    );

    make_path("$d/r");
    put( "$d/r/a",   "inside\n" );
    put( "$o/dir/a", "victim a\n" );
    @HOOK = ( [ 'rename', qr{/a\z}, swap_for_link( "$d/r", "$o/dir" ) ] );
    ($ok) = InstSeam::_rename_nofollow( "$d/r/a", "$d/r/b" );
    is( scalar(@HOOK), 0, 'rename: the swap happened in the window' );
    ok( $ok, 'rename: the call completes' );
    is( slurp("$o/dir/a"), "victim a\n",
        'rename: the file the link leads to is still there' );
    ok( !-e "$o/dir/b", 'rename: and nothing arrived beside it' );
    is( slurp("$d/r.aside/b"), "inside\n",
        'rename: the file moved in the directory that was opened' );

    make_path( "$d/x", "$d/y" );
    put( "$d/x/a",   "inside\n" );
    put( "$o/dir/a", "victim a\n" );
    @HOOK = ( [ 'rename', qr{/a\z}, swap_for_link( "$d/y", "$o/dir" ) ] );
    ($ok) = InstSeam::_rename_nofollow( "$d/x/a", "$d/y/b" );
    ok( $ok, 'rename between two directories: the call completes' );
    ok( !-e "$o/dir/b",
        'rename between two directories: nothing arrived outside' );
    is( slurp("$d/y.aside/b"), "inside\n",
        'the file went into the directory that was opened' );

    make_path("$d/s");
    @HOOK = ( [ 'symlink', qr{/lnk\z}, swap_for_link( "$d/s", "$o/dir" ) ] );
    ($ok) = InstSeam::_symlink_nofollow( "$o/file", "$d/s/lnk" );
    ok( $ok,              'symlink: the call completes' );
    ok( !-l "$o/dir/lnk", 'symlink: no link was made outside' );
    ok( -l "$d/s.aside/lnk",
        'symlink: it was made in the directory that was opened' );
    @HOOK = ();
  };

# ---- _replace_conf and the writers that use it ----
subtest
'_replace_conf: the conf is replaced in place, a link at it or above it is refused'
  => sub {
    my ( $d, $o ) = site();
    my $conf = "$d/lazysite/lazysite.conf";
    put( $conf, "a: 1\n" );
    chmod 0664, $conf;
    my ( $ok, $why ) = InstSeam::_write_conf_key( $conf, 'b', '2' );
    ok( $ok, 'a key is written' ) or diag $why;
    is( slurp($conf),              "a: 1\nb: 2\n", 'with the content' );
    is( ( stat $conf )[2] & 07777, 0664, 'and the mode the file had' );
    is_deeply( names("$d/lazysite"), ['lazysite.conf'],
        'no temp file is left' );

    unlink $conf;
    symlink "$o/file", $conf or die $!;
    my ( $err, $died, @r ) =
      said( sub { InstSeam::_write_conf_key( $conf, 'b', '2' ) } );
    is( $died, '', 'a link at the conf: no death' );
    ok( !$r[0], 'a link at the conf: reported as not written' );
    like( $err, qr{refusing to write \Q$conf\E}, 'a link at the conf: named' )
      or diag $err;
    is( slurp("$o/file"), "outside\n",
        'a link at the conf: the file it points at is unchanged' );

    my ( $d2, $o2 ) = site();
    put( "$o2/dir/lazysite.conf", "victim: 1\n" );
    rmdir "$d2/lazysite";
    symlink "$o2/dir", "$d2/lazysite" or die $!;
    ( $err, $died, @r ) = said(
        sub {
            InstSeam::_write_conf_key( "$d2/lazysite/lazysite.conf", 'b', '2' );
        }
    );
    ok( !$r[0] && $died eq '', 'a link above the conf: not written, no death' );
    like(
        $err,
        qr{refusing to write \Q$d2/lazysite/lazysite.conf\E},
        'a link above the conf: named'
    ) or diag $err;
    is( slurp("$o2/dir/lazysite.conf"),
        "victim: 1\n",
        'a link above the conf: the file beyond it is unchanged' );
    is_deeply( names("$o2/dir"), ['lazysite.conf'],
        'and no temp file was made there' );
  };

# ---- the address-profile conversion ----
subtest
'convert_address_profiles_store: the old file is renamed aside, links are refused'
  => sub {
    my $lists = '{"l1":{"kind":"allow","entries":["a"]}}';
    my ( $d, $o ) = site();
    make_path("$d/lazysite/auth");
    put( "$d/lazysite/auth/address-lists.json", $lists );
    chmod 0660, "$d/lazysite/auth/address-lists.json";
    my ( $changed, $warn, $done ) =
      InstSeam::convert_address_profiles_store($d);
    ok( $done && !@$warn, 'the store is converted' ) or diag explain $warn;
    ok( -f "$d/lazysite/auth/address-profiles.json",
        'the profiles file is written' );
    is( ( stat "$d/lazysite/auth/address-profiles.json" )[2] & 07777,
        0660, 'with the old file\'s mode' );
    ok(
        -f "$d/lazysite/auth/address-lists.json.converted"
          && !-e "$d/lazysite/auth/address-lists.json",
        'and the old file is renamed aside'
    );

    ( $d, $o ) = site();
    make_path("$d/lazysite/auth");
    put( "$d/lazysite/auth/address-lists.json", $lists );
    symlink "$o/file", "$d/lazysite/auth/address-lists.json.converted"
      or die $!;
    ( my $err, my $died, $changed, $warn, $done ) =
      said( sub { InstSeam::convert_address_profiles_store($d) } );
    ok( $done,
'a link at the name the old file is renamed to: the conversion completes'
    );
    is( slurp("$o/file"), "outside\n",
        'the file the link pointed at is unchanged' );
    ok( !-l "$d/lazysite/auth/address-lists.json.converted",
        'the link is replaced by the old file' );

    ( $d, $o ) = site();
    make_path("$d/lazysite/auth");
    put( "$d/lazysite/auth/address-lists.json", $lists );
    symlink "$o/new", "$d/lazysite/auth/address-profiles.json" or die $!;
    ( $err, $died, $changed, $warn, $done ) =
      said( sub { InstSeam::convert_address_profiles_store($d) } );
    ok( !$done, 'a link at the profiles file: not converted' );
    like( $err,
        qr{refusing to write \Q$d/lazysite/auth/address-profiles.json\E},
        'and named' )
      or diag $err;
    like( join( '', @$warn ), qr{cannot write}, 'and the summary says so' );
    ok( !-e "$o/new", 'the file the dangling link named was not created' );
    ok(
        -f "$d/lazysite/auth/address-lists.json",
        'the old file is left for the next run'
    );

    ( $d, $o ) = site();
    put( "$o/dir/address-lists.json", $lists );
    rmdir "$d/lazysite";
    make_path("$o/lz");
    symlink "$o/lz", "$d/lazysite" or die $!;
    make_path("$o/lz/auth");
    put( "$o/lz/auth/address-lists.json", $lists );
    ( $err, $died, $changed, $warn, $done ) =
      said( sub { InstSeam::convert_address_profiles_store($d) } );
    ok( !$done && $died eq '', 'a link above: not converted, no death' );
    like( $err, qr{refusing to write}, 'a link above: named' ) or diag $err;
    is_deeply( names("$o/lz/auth"), ['address-lists.json'],
        'a link above: nothing was written or renamed beyond it' );
  };

# ---- the template-call rewrite ----
subtest
'rewrite_template_calls: a file is rewritten in place, a link in the tree is not followed'
  => sub {
    my ( $d, $o ) = site();
    put( "$d/p.md", "{{ visitor.in_list('x') }}\n" );
    chmod 0664, "$d/p.md";
    symlink "$o/file", "$d/linked.md" or die $!;
    put( "$o/file", "visitor.in_list\n" );
    my ( $err, $died, $changed, $warn ) =
      said( sub { InstSeam::rewrite_template_calls($d) } );
    is( $died, '', 'no death' );
    is(
        slurp("$d/p.md"),
        "{{ visitor.in_profile('x') }}\n",
        'the call is renamed'
    );
    is( ( stat "$d/p.md" )[2] & 07777, 0664, 'and the mode kept' );
    is( slurp("$o/file"), "visitor.in_list\n",
        'a link in the tree is not followed: the file it points at is unchanged'
    );
    is_deeply(
        names($d),
        [qw(lazysite linked.md p.md)],
        'and no temp file is left'
    );

# a file whose name has been taken by a link between the walk and the write is refused
    my ( $ok, $why, $refused ) =
      InstSeam::_put_nofollow( "$d/linked.md", undef, "ROOT\n" );
    ok( !$ok && $refused, 'a write to a link is refused' );
    is( slurp("$o/file"), "visitor.in_list\n", 'and the file is unchanged' );
  };

# ---- the sha-side file ----
subtest
'write_backup_sha256: the sidecar is renamed into place through the held directory'
  => sub {
    my ( $d, $o ) = site();
    make_path("$d/lazysite/backups");
    my $bk = "$d/lazysite/backups/lazysite-backup-1.tar.gz";
    put( $bk, "archive\n" );
    my $sha = InstSeam::write_backup_sha256($bk);
    ok( length $sha, 'the digest is written' );
    like(
        slurp("$bk.sha256"),
        qr{\A[0-9a-f]{64}  lazysite-backup-1\.tar\.gz\n\z},
        'in the sha256sum format'
    );
    is( ( stat "$bk.sha256" )[2] & 07777, 0640, 'with mode 0640' );
    is_deeply(
        names("$d/lazysite/backups"),
        [ 'lazysite-backup-1.tar.gz', 'lazysite-backup-1.tar.gz.sha256' ],
        'no temp file is left'
    );

# a link planted at the sidecar name in the window: the name is replaced, never written through
    unlink "$bk.sha256";
    @HOOK = (
        [
            'rename', qr{\.sha256\.tmp\.},
            sub { symlink "$o/file", "$bk.sha256" or die $! }
        ]
    );
    $sha = InstSeam::write_backup_sha256($bk);
    is( scalar(@HOOK), 0, 'the link was planted in the window' );
    is( slurp("$o/file"), "outside\n",
        'the file the link pointed at is unchanged' );
    ok( !-l "$bk.sha256" && -f "$bk.sha256", 'the sidecar is a file' );
    @HOOK = ();

    my ( $d2, $o2 ) = site();
    put( "$o2/dir/lazysite-backup-2.tar.gz", "archive\n" );
    make_path("$d2/lazysite");
    symlink "$o2/dir", "$d2/lazysite/backups" or die $!;
    my ( $err, $died, @r ) = said(
        sub {
            InstSeam::write_backup_sha256(
                "$d2/lazysite/backups/lazysite-backup-2.tar.gz");
        }
    );
    is( $r[0], '', 'a link above: no digest is reported' );
    like(
        $err,
qr{refusing to write \Q$d2/lazysite/backups/lazysite-backup-2.tar.gz.sha256\E},
        'a link above: named'
    ) or diag $err;
    is_deeply(
        names("$o2/dir"),
        ['lazysite-backup-2.tar.gz'],
        'a link above: nothing was written beyond it'
    );
  };

# ---- the failed-backup file ----
subtest
'create_backup: a failed tar removes its partial file through the held directory'
  => sub {
    my ( $d, $o ) = site();
    make_path( "$d/lazysite/backups", "$t/faketar" );

    # a tar that makes the output name a link to a file outside, then fails
    put( "$t/faketar/tar",
        "#!/bin/sh\nln -s \"\$FAKE_TAR_TARGET\" \"\$3\"\nexit 2\n" );
    chmod 0755, "$t/faketar/tar";
    put( "$d/index.md", "page\n" );
    local $ENV{FAKE_TAR_TARGET} = "$o/file";
    local $ENV{PATH}            = "$t/faketar:$ENV{PATH}";
    my $state = { files => { "$d/index.md" => 'x' } };
    my ( $err, $died ) = said(
        sub {
            InstSeam::create_backup( $state, "$d/lazysite/backups",
                "$d/lazysite/.install-state.json", '9.9.9' );
        }
    );
    like( $died, qr{tar failed}, 'the failed tar aborts the backup as it did' );
    is( slurp("$o/file"), "outside\n",
        'the file the partial output pointed at is unchanged' );
    is_deeply( names("$d/lazysite/backups"), [], 'and the link is removed' );

    my ( $d2, $o2 ) = site();
    make_path("$d2/lazysite");
    symlink "$o2/dir", "$d2/lazysite/backups" or die $!;
    put( "$d2/index.md", "page\n" );
    local $ENV{FAKE_TAR_TARGET} = "$o2/file";
    ( $err, $died ) = said(
        sub {
            InstSeam::create_backup( { files => { "$d2/index.md" => 'x' } },
                "$d2/lazysite/backups", "$d2/lazysite/.install-state.json",
                '9.9.9' );
        }
    );
    like( $died, qr{tar failed},
        'with the directory a link: the backup aborts as before' );
    like(
        $err,
        qr{refusing to remove \Q$d2/lazysite/backups/lazysite-backup-\E},
        'and the refusal to remove is named'
    ) or diag $err;
    is( scalar( () = glob("$o2/dir/lazysite-backup-*") ),
        1, 'what lies beyond the link is not removed' );
  };

# ---- the retention sweep ----
subtest
'apply_retention: the oldest backups go, a link at a name goes as a link, a link above is refused'
  => sub {
    my ( $d, $o ) = site();
    my $bd = "$d/lazysite/backups";
    make_path($bd);
    for my $i ( 1 .. 3 ) {
        put( "$bd/lazysite-backup-$i.tar.gz",        "b$i\n" );
        put( "$bd/lazysite-backup-$i.tar.gz.sha256", "s$i\n" );
    }
    unlink "$bd/lazysite-backup-1.tar.gz.sha256";
    symlink "$o/file", "$bd/lazysite-backup-1.tar.gz.sha256" or die $!;
    my ( $err, $died ) = said( sub { InstSeam::apply_retention( $bd, 2 ) } );
    is( $died, '', 'no death' );
    ok(
        !-e "$bd/lazysite-backup-1.tar.gz"
          && !-l "$bd/lazysite-backup-1.tar.gz.sha256",
        'the oldest backup and its sidecar link are gone'
    );
    ok(
        -f "$bd/lazysite-backup-2.tar.gz" && -f "$bd/lazysite-backup-3.tar.gz",
        'the newer ones are kept'
    );
    is( slurp("$o/file"), "outside\n",
        'the file the sidecar link pointed at is unchanged' );

    my ( $d2, $o2 ) = site();
    make_path("$d2/lazysite");
    for my $i ( 1 .. 3 ) { put( "$o2/dir/lazysite-backup-$i.tar.gz", "b$i\n" ) }
    symlink "$o2/dir", "$d2/lazysite/backups" or die $!;
    ( $err, $died ) =
      said( sub { InstSeam::apply_retention( "$d2/lazysite/backups", 1 ) } );
    is( $died, '', 'a link above: no death' );
    like(
        $err,
qr{refusing to remove \Q$d2/lazysite/backups/lazysite-backup-1.tar.gz\E},
        'a link above: named'
    ) or diag $err;
    is( scalar( () = glob("$o2/dir/*") ),
        3, 'a link above: all three backups beyond it are still there' );
  };

# ---- remove_page_file: the file and its cached renders ----
subtest
  'remove_page_file: the page and its renders go; a link above is refused' =>
  sub {
    my ( $d, $o ) = site();
    make_path( "$d/lazysite/cache/hosts/h1/s", "$d/s" );
    put( "$d/s/p.md",                           "page\n" );
    put( "$d/s/p.html",                         "render\n" );
    put( "$d/lazysite/cache/hosts/h1/s/p.html", "host render\n" );
    InstSeam::remove_page_file( $d, "$d/s/p.md" );
    ok(
        !-e "$d/s/p.md"
          && !-e "$d/s/p.html"
          && !-e "$d/lazysite/cache/hosts/h1/s/p.html",
        'the page, its render and its host render are removed'
    );

    ( $d, $o ) = site();
    put( "$o/dir/p.md",   "victim\n" );
    put( "$o/dir/p.html", "victim render\n" );
    symlink "$o/dir", "$d/lk" or die $!;
    my ( $err, $died ) =
      said( sub { InstSeam::remove_page_file( $d, "$d/lk/p.md" ) } );
    is( $died, '', 'a link above: no death' );
    like(
        $err,
        qr{refusing to remove \Q$d/lk/p.md\E},
        'a link above: the page is named'
    ) or diag $err;
    like(
        $err,
        qr{refusing to remove \Q$d/lk/p.html\E},
        'a link above: its render is named'
    ) or diag $err;
    is_deeply(
        names("$o/dir"),
        [ 'p.html', 'p.md' ],
        'a link above: both files beyond it are still there'
    );

    ( $d, $o ) = site();
    make_path( "$d/lazysite/cache/hosts", "$o/dir/s", "$d/s" );
    put( "$o/dir/s/p.html", "victim host render\n" );
    symlink "$o/dir", "$d/lazysite/cache/hosts/h2" or die $!;
    put( "$d/s/p.md", "page\n" );
    ( $err, $died ) =
      said( sub { InstSeam::remove_page_file( $d, "$d/s/p.md" ) } );
    is(
        slurp("$o/dir/s/p.html"),
        "victim host render\n",
        'a link at a host mirror: the render beyond it is not removed'
    );
    like( $err, qr{refusing to remove \Q$d/lazysite/cache/hosts/h2/s/p.html\E},
        'and named' )
      or diag $err;
    ok( !-e "$d/s/p.md", 'the page itself is removed' );

    # a link planted at the name is removed as a link
    ( $d, $o ) = site();
    make_path("$d/s");
    symlink "$o/file", "$d/s/p.md" or die $!;
    InstSeam::remove_page_file( $d, "$d/s/p.md" );
    ok( !-l "$d/s/p.md", 'a link at the name is removed' );
    is( slurp("$o/file"), "outside\n", 'and what it pointed at is unchanged' );

    # the window: the directory swapped for a link after the held handle
    ( $d, $o ) = site();
    make_path("$d/w");
    put( "$d/w/p.md",   "page\n" );
    put( "$o/dir/p.md", "victim\n" );
    @HOOK = ( [ 'unlink', qr{/p\.md\z}, swap_for_link( "$d/w", "$o/dir" ) ] );
    InstSeam::remove_page_file( $d, "$d/w/p.md" );
    is( slurp("$o/dir/p.md"), "victim\n",
        'in the window: the file the link leads to is unchanged' );
    @HOOK = ();
  };

# ---- the cache sweep ----
subtest
'invalidate_rendered_html: renders go, a link at one goes as a link, a swap in the window is not followed'
  => sub {
    my ( $d, $o ) = site();
    make_path("$d/lazysite/cache/sub");
    put( "$d/lazysite/cache/a.html",     "a\n" );
    put( "$d/lazysite/cache/sub/b.html", "b\n" );
    put( "$d/lazysite/cache/keep.txt",   "k\n" );
    symlink "$o/file", "$d/lazysite/cache/c.html" or die $!;
    my $count = InstSeam::invalidate_rendered_html($d);
    is( $count, 3, 'three renders are removed' );
    is_deeply(
        names("$d/lazysite/cache"),
        [ 'keep.txt', 'sub' ],
        'and only the renders'
    );
    is( slurp("$o/file"), "outside\n",
        'the file a link pointed at is unchanged' );

    ( $d, $o ) = site();
    make_path("$d/lazysite/cache/sub");
    put( "$d/lazysite/cache/sub/b.html", "b\n" );
    put( "$o/dir/b.html",                "victim\n" );
    @HOOK = (
        [
            'unlink', qr{/b\.html\z},
            swap_for_link( "$d/lazysite/cache/sub", "$o/dir" )
        ]
    );
    my ( $err, $died ) = said( sub { InstSeam::invalidate_rendered_html($d) } );
    is( scalar(@HOOK), 0, 'the swap happened in the window' );
    is( slurp("$o/dir/b.html"), "victim\n",
        'the file the link leads to is unchanged' );
    @HOOK = ();
  };

# ---- the log directory and the log file ----
subtest
'audit_append: the log is written in a directory that is not a link, with none above it'
  => sub {
    my ( $d, $o ) = site();
    InstSeam::audit_append( $d, 'test', 'x', 'detail' );
    like(
        slurp("$d/lazysite/logs/audit.log"),
        qr{\| system \| test \| x \|},
        'the line is written, the directory made'
    );
    is( ( stat "$d/lazysite/logs/audit.log" )[2] & 07777,
        0664, 'with mode 0664' );

    ( $d, $o ) = site();
    symlink "$o/dir", "$d/lazysite/logs" or die $!;
    my ( $err, $died ) =
      said( sub { InstSeam::audit_append( $d, 'test', 'x', '' ) } );
    is( $died, '', 'a link at the logs directory: no death' );
    like(
        $err,
        qr{refusing to write in \Q$d/lazysite/logs\E},
        'a link at the logs directory: named'
    ) or diag $err;
    is_deeply( names("$o/dir"), [],
        'a link at the logs directory: nothing was written beyond it' );

    ( $d, $o ) = site();
    rmdir "$d/lazysite";
    make_path("$o/lz");
    symlink "$o/lz", "$d/lazysite" or die $!;
    ( $err, $died ) =
      said( sub { InstSeam::audit_append( $d, 'test', 'x', '' ) } );
    like(
        $err,
        qr{refusing to create \Q$d/lazysite/logs\E},
        'a link above: the directory is not made, and named'
    ) or diag $err;
    is_deeply( names("$o/lz"), [], 'a link above: nothing was made beyond it' );

    ( $d, $o ) = site();
    make_path("$d/lazysite/logs");
    symlink "$o/file", "$d/lazysite/logs/audit.log" or die $!;
    ( $err, $died ) =
      said( sub { InstSeam::audit_append( $d, 'test', 'x', '' ) } );
    is( slurp("$o/file"), "outside\n",
        'a link at the log file: the file it points at is unchanged' );
    like(
        $err,
        qr{audit write failed},
        'a link at the log file: the failure is said'
    ) or diag $err;
  };

# ---- extensions_rename ----
sub ext_site {
    my ( $d, $o ) = site();
    my $base = dirname_of($d);
    make_path( "$base/plugins", "$base/cgi-bin" );
    put( "$base/plugins/form-handler.pl", "#!/bin/sh\n" );
    return ( $d, $o, $base, { DOCROOT => $d } );
}
sub dirname_of { my ($p) = @_; $p =~ s{/[^/]+\z}{}; return $p }

subtest
'extensions_rename: the old directory is moved, the cgi-bin links re-pointed; links are refused'
  => sub {
    my ( $d, $o, $base, $subs ) = ext_site();
    symlink "$base/plugins/form-handler.pl", "$base/cgi-bin/form-handler.pl"
      or die $!;
    my ( $changed, $warn ) =
      InstSeam::extensions_rename( $d, "$base/cgi-bin", $subs );
    is_deeply( $warn, [], 'no warning' ) or diag explain $warn;
    ok(
        -f "$base/extensions/form-handler.pl"
          && !-e "$base/plugins/form-handler.pl",
        'the file is moved to extensions/'
    );
    is(
        readlink "$base/cgi-bin/form-handler.pl",
        "$base/extensions/form-handler.pl",
        'and the cgi-bin link is re-pointed'
    );

    # extensions/ is a link to a directory outside
    ( $d, $o, $base, $subs ) = ext_site();
    symlink "$o/dir", "$base/extensions" or die $!;
    my ( $err, $died );
    ( $err, $died, $changed, $warn ) =
      said( sub { InstSeam::extensions_rename( $d, "$base/cgi-bin", $subs ) } );
    is( $died, '', 'extensions/ a link: no death' );
    like(
        $err,
        qr{refusing to rename \Q$base/extensions/form-handler.pl\E},
        'extensions/ a link: named'
    ) or diag $err;
    like(
        join( '', @$warn ),
        qr{could not move},
        'extensions/ a link: the summary says it was not moved'
    );
    is_deeply( names("$o/dir"), [],
        'extensions/ a link: nothing arrived beyond it' );
    ok( -f "$base/plugins/form-handler.pl",
        'extensions/ a link: the file stays where it was' );

# the old directory swapped for a link in the window (rename of an entry out of it)
    ( $d, $o, $base, $subs ) = ext_site();
    put( "$o/dir/form-handler.pl", "victim\n" );
    @HOOK = (
        [
            'rename', qr{/form-handler\.pl\z},
            swap_for_link( "$base/extensions", "$o/dir" )
        ]
    );
    make_path("$base/extensions");
    ( $err, $died, $changed, $warn ) =
      said( sub { InstSeam::extensions_rename( $d, "$base/cgi-bin", $subs ) } );
    is( scalar(@HOOK), 0, 'the swap happened in the window' );
    is( slurp("$o/dir/form-handler.pl"),
        "victim\n", 'in the window: the file the link leads to is unchanged' );
    @HOOK = ();

    # the cgi-bin is a link to an outside directory holding a link into plugins
    ( $d, $o, $base, $subs ) = ext_site();
    make_path("$base/extensions");
    put( "$base/extensions/form-handler.pl", "#!/bin/sh\n" );
    rmdir "$base/cgi-bin";
    symlink "$base/plugins/form-handler.pl", "$o/dir/form-handler.pl" or die $!;
    symlink "$o/dir",                        "$base/cgi-bin"          or die $!;
    ( $err, $died, $changed, $warn ) =
      said( sub { InstSeam::extensions_rename( $d, "$base/cgi-bin", $subs ) } );
    is(
        readlink "$o/dir/form-handler.pl",
        "$base/plugins/form-handler.pl",
        'a cgi-bin that is a link: the link beyond it is not re-pointed'
    );
    like( $err, qr{refusing to remove \Q$base/cgi-bin/form-handler.pl\E},
        'and named' )
      or diag $err;
    like(
        join( '', @$warn ),
        qr{could not re-point},
        'and the summary says so'
    );
  };

# ---- link_extension_endpoints ----
subtest
  'link_extension_endpoints: the endpoint link is made through the held cgi-bin'
  => sub {
    my ( $d, $o, $base, $subs ) = ext_site();
    make_path("$base/extensions");
    put( "$base/extensions/form-handler.pl", "#!/bin/sh\n" );
    {
        local $InstSeam::SHARED_ENGINE = 0;
        my ( $err, $died ) = said(
            sub { InstSeam::link_extension_endpoints( "$base/cgi-bin", $subs ) }
        );
        is( $died, '', 'no death' );
        is(
            readlink "$base/cgi-bin/form-handler.pl",
            "$base/extensions/form-handler.pl",
            'the link is made'
        );
        is_deeply( names("$base/cgi-bin"), ['form-handler.pl'],
            'and no temporary link is left' );

        # a link at the name: replaced, as a link
        unlink "$base/cgi-bin/form-handler.pl";
        symlink "$o/file", "$base/cgi-bin/form-handler.pl" or die $!;
        ( $err, $died ) = said(
            sub { InstSeam::link_extension_endpoints( "$base/cgi-bin", $subs ) }
        );
        is(
            readlink "$base/cgi-bin/form-handler.pl",
            "$base/extensions/form-handler.pl",
            'a link at the name is replaced by the new link'
        );
        is( slurp("$o/file"), "outside\n",
            'and what it pointed at is unchanged' );

        # the cgi-bin swapped for a link to an outside directory in the window
        unlink "$base/cgi-bin/form-handler.pl";
        @HOOK = (
            [
                'symlink',
                qr{/form-handler\.pl\.lnk\.},
                swap_for_link( "$base/cgi-bin", "$o/dir" )
            ]
        );
        ( $err, $died ) = said(
            sub { InstSeam::link_extension_endpoints( "$base/cgi-bin", $subs ) }
        );
        is( scalar(@HOOK), 0, 'the swap happened in the window' );
        is_deeply( names("$o/dir"), [],
            'in the window: nothing was made in the directory the link leads to'
        );
        @HOOK = ();

# a temporary link name left in the cgi-bin by someone else: removed as a link, the target untouched
        ( $d, $o, $base, $subs ) = ext_site();
        make_path("$base/extensions");
        put( "$base/extensions/form-handler.pl", "#!/bin/sh\n" );
        symlink "$o/file", "$base/cgi-bin/form-handler.pl.lnk.$$" or die $!;
        ( $err, $died ) = said(
            sub { InstSeam::link_extension_endpoints( "$base/cgi-bin", $subs ) }
        );
        is( slurp("$o/file"), "outside\n",
            'a planted temporary link name: the file it pointed at is unchanged'
        );
        is_deeply( names("$base/cgi-bin"), ['form-handler.pl'],
            'and it is gone' );
    }
  };

# ---- directory creation ----
subtest
'make_declared_path and the runtime paths make a directory through the held parent'
  => sub {
    my ( $d, $o ) = site();
    make_path("$d/m");
    local %InstSeam::INSTALL_DIR_MODE = ( "$d/m/n" => 0755 );
    ok( InstSeam::make_declared_path("$d/m/n"),
        'a declared directory is made' );
    ok( -d "$d/m/n", 'and is there' );
    is( ( stat "$d/m/n" )[2] & 0777, 0755, 'with its declared mode' );

    ( $d, $o ) = site();
    make_path("$d/m");
    put( "$o/dir/keep", "x\n" );
    local %InstSeam::INSTALL_DIR_MODE = ( "$d/m/n" => 0755 );
    @HOOK = ( [ 'mkdir', qr{/n\z}, swap_for_link( "$d/m", "$o/dir" ) ] );
    my ( $err, $died, $r ) =
      said( sub { InstSeam::make_declared_path("$d/m/n") } );
    is( scalar(@HOOK), 0, 'the swap happened in the window' );
    is_deeply( names("$o/dir"), ['keep'],
        'in the window: no directory was made beyond the link' );
    ok( !$r && $died eq '', 'the call is refused, the run goes on' )
      or diag $died;
    like( $err, qr{refusing to create \Q$d/m/n\E}, 'and named' ) or diag $err;
    @HOOK = ();

    # the runtime paths
    ( $d, $o ) = site();
    make_path("$d/rt");
    local %InstSeam::INSTALL_DIR_MODE = ();
    my $subs  = { DOCROOT => $d };
    my @paths = ( { path => '{DOCROOT}/rt/a', mode => '0755' } );
    ( $err, $died ) =
      said( sub { InstSeam::create_runtime_paths( \@paths, $subs, 'fresh' ) } );
    is( $died, '', 'a runtime path is made' ) or diag $died;
    ok( -d "$d/rt/a", 'and is there' );

    ( $d, $o ) = site();
    make_path("$d/rt");
    put( "$o/dir/keep", "x\n" );
    $subs  = { DOCROOT => $d };
    @paths = ( { path => '{DOCROOT}/rt/a', mode => '0755' } );
    @HOOK  = ( [ 'mkdir', qr{/a\z}, swap_for_link( "$d/rt", "$o/dir" ) ] );
    ( $err, $died ) =
      said( sub { InstSeam::create_runtime_paths( \@paths, $subs, 'fresh' ) } );
    is( scalar(@HOOK), 0, 'the swap happened in the window' );
    is_deeply( names("$o/dir"), ['keep'],
        'in the window: no runtime directory was made beyond the link' );
    like( $err, qr{refusing to create \Q$d/rt/a\E}, 'and the refusal is named' )
      or diag $err;
    @HOOK = ();
  };

# ---- the code: nothing in the named subs goes by path ----
subtest
  'install.pl holds none of the by-path operations in the subs this item routed'
  => sub {
    my $c = join "\n", grep { !/^\s*#/ } split /\n/, $inst;
    for my $s (
        qw(_replace_conf convert_address_profiles_store rewrite_template_calls write_backup_sha256)
      )
    {
        unlike(
            sub_text( $c, $s ),
            qr/\brename\s*\(?\s*\$(?!\s*_)|_tmp_excl\(/,
            "$s does not rename or make a temp file by path"
        );
    }
    for my $s (
        qw(remove_page_file invalidate_rendered_html apply_retention extensions_rename link_extension_endpoints)
      )
    {
        unlike(
            no_warn( sub_text( $c, $s ) ),
            qr/(?<![\w:])(?:unlink|rename|symlink)\s*\(?\s*[\$"]/,
            "$s does not unlink, rename or link by path"
        );
    }
    unlike( sub_text( $c, 'make_declared_path' ),
        qr/(?<![\w:])mkdir\s+\$path/,
        'make_declared_path does not mkdir by path' );
    unlike( sub_text( $c, 'create_runtime_paths' ),
        qr/(?<![\w:])mkdir\s+\$path/,
        'create_runtime_paths does not mkdir by path' );
    unlike(
        sub_text( $c, 'audit_append' ),
        qr/(?<![\w:])mkdir\s+\$logdir/,
        'audit_append does not mkdir by path'
    );
    like( sub_text( $c, 'audit_append' ),
        qr/_held_dir\(\$logdir\)/,
        'and opens its log through the held directory' );
    like(
        $c,
        qr/_unlink_or_refuse\(\s*\$orphan\s*\)\s+if\s+-f\s+\$orphan/,
        'the orphaned manager asset is removed through it'
    );
    like(
        $c,
        qr/_unlink_or_refuse\(\s*\$served_orphan\s*\)/,
        'and the served one'
    );
    like(
        $c,
        qr/_unlink_or_refuse\(\s*\$out\s*\)\s+if\s+-f\s+\$out/,
        'the failed-backup file too'
    );
  };

done_testing;

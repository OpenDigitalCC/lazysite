#!/usr/bin/perl
#
# SM1621: THE INSTALLER'S CONTENT WRITES NEVER GO THROUGH A LINK A SITE USER PLANTS.
#
# SM1609 made every chown and chmod act on a handle opened without following links. The writes that
# put content in place still opened their destination by path: File::Copy::copy in install_file,
# the cgi-bin refresh, the nav.conf and lazysite.conf seeds and cmd_restore, and `open '>'` in
# write_state and write_text. Run as root, with a site user able to write in the directory, a link
# planted at the destination (or in a directory above it) sent the write to a file outside the site.
#
# They are now one helper, _put_nofollow: the directory is opened with _open_nofollow (SM1609's),
# the content is made under a new name in it (O_EXCL|O_NOFOLLOW, _tmp_excl) and renamed over the
# destination through the held directory handle. A link is refused, named, and the run goes on.
#
# Two kinds of proof. The helper and the subs that call it are taken out of install.pl as text (as
# t/tools/1022 does), so the code that runs is the installer's own, and a link is planted where the
# site user could: at the destination, above it, in the window between a check and the write, and
# at the temporary name. The steps themselves (the seeds, the state file, a restore) are then run
# by the real installer against a tree with the links already in place. In every case what is
# asserted is the file OUTSIDE the site: it is not written, and not created.
use strict;
use warnings;
no warnings 'once';
use Test::More;
use File::Path qw(make_path);
use Cwd        qw(abs_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(site_tempdir);

my @HOOK;    # run by the rename hook, once, in the window before a rename

BEGIN {
    *CORE::GLOBAL::rename = sub {
        if ( my $h = shift @HOOK ) { $h->() }
        return CORE::rename( $_[0], $_[1] );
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
# a one-line sub, else up to the first closing brace in column 0; a text that swallowed another
# sub is an error, so a change in how install.pl lays its subs fails here and not by accident
    my $text = $src =~ /^(sub \Q$name\E \{[^\n]*\}[ \t]*)$/m ? $1 : $src =~ /^(sub \Q$name\E \{.*?^\})/ms ? $1 : die "no sub $name in install.pl";
    my $n = () = $text =~ /^sub \w+/mg;
    die "the text taken for $name holds $n subs, not one" unless $n == 1;
    return $text;
}

my $inst = slurp("$ROOT/install.pl");
my $code = join "\n\n", map { sub_text( $inst, $_ ) }
    qw(_nf_is_root _nf_register_root _nf_expected _open_nofollow _nf_say_why _nf_say_unreadable
    _tmp_excl execute_plan make_declared_path _remove_tree_nofollow _mkdir_nofollow _make_path_nofollow _nf_at _held_dir _rmdir_nofollow _put_nofollow _put_or_refuse _say_put_refused write_text install_file _is_symlink _adopt_site_group _chmod_nofollow);
eval "package InstSeam; use strict; use warnings;\n"
    . "use Fcntl qw(O_RDONLY O_WRONLY O_CREAT O_EXCL O_NOFOLLOW O_NONBLOCK O_NOCTTY); use Errno (); use Cwd qw(abs_path); use File::Basename qw(dirname basename); use File::Path qw(make_path remove_tree);\n"
    . 'our ( $SERVING_GID, $INSTALL_DOCROOT, $GROUP_ADOPT_FAILED, $NF_PROC, $NF_AS_ROOT, $NF_WHY, %NF_SAID, %NF_ROOT, $WINDOW );' . "\n"
    . "sub mode_for { return 0644 }\n"
    . "sub _refuse_symlink { if (\$WINDOW) { \$WINDOW->(); undef \$WINDOW; return } die qq{Refusing to write through a symlink: \$_[0]\n} if _is_symlink(\$_[0]); return }\n"
    . "sub _sha256_tag { return 'sha256:written' }\n"
    . 'our ( %INSTALL_DIR_MODE, %opt, %DIRS_LEFT );' . "\n" # the check install_file makes first: the window opens after it
    . "$code\n1;" or die $@;

my $t   = site_tempdir() =~ s{/site/public_html\z}{}r;
my $doc = "$t/doc";
my $out = "$t/outside";
make_path( $doc, "$out/dir" );
chmod 0755, $doc;
my $OUTFILE = "$out/file";
$InstSeam::INSTALL_DOCROOT = $doc; # the tree the run works in: a link above a path is held to its real path

sub fresh_outside {
    put( $OUTFILE, "outside\n" );
    chmod 0640, $OUTFILE;
    unlink "$out/new";
    unlink glob("$out/dir/*");
    return;
}

# Run CODE with STDERR captured; return what it printed.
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

# ---- no link: what a normal write does is unchanged ----
subtest 'a write with no link in the way puts the content, keeps an existing file\'s mode, leaves no temp file' => sub {
    make_path("$doc/n");
    my ( $ok, $why ) = InstSeam::_put_nofollow( "$doc/n/new.txt", undef, "hello\n" );
    ok( $ok, 'a new file is written' ) or diag $why;
    is( slurp("$doc/n/new.txt"), "hello\n", 'with the text given' );
    put( "$doc/n/src.txt", "from a file\n" );
    put( "$doc/n/old.txt", "old\n" );
    chmod 0664, "$doc/n/old.txt";
    my $ino = ( stat "$doc/n/old.txt" )[1];
    ( $ok, $why ) = InstSeam::_put_nofollow( "$doc/n/old.txt", "$doc/n/src.txt" );
    ok( $ok, 'an existing file is replaced from a source file' ) or diag $why;
    is( slurp("$doc/n/old.txt"), "from a file\n",   'with the source\'s content' );
    is( ( stat "$doc/n/old.txt" )[2] & 07777, 0664, 'and the mode it had' );
    is_deeply( [ sort map { s{.*/}{}r } glob("$doc/n/*") ], [qw(new.txt old.txt src.txt)], 'no temporary file is left behind' );
    ok( InstSeam::write_text( "$doc/n/w.txt", "via write_text\n" ), 'write_text writes' );
    is( slurp("$doc/n/w.txt"), "via write_text\n", 'its text' );
};

# ---- a link at the destination ----
subtest 'a link at the destination is refused and named: dangling, to a file, to a directory' => sub {
    fresh_outside();
    make_path("$doc/d1");
    symlink "$out/new", "$doc/d1/dangling" or die $!;
    symlink $OUTFILE,   "$doc/d1/tofile"   or die $!;
    symlink "$out/dir", "$doc/d1/todir"    or die $!;
    for my $n (qw(dangling tofile todir)) {
        my ( $err, $died, $r ) = said( sub { InstSeam::write_text( "$doc/d1/$n", "ROOT WROTE THIS\n" ) } );
        is( $died, '', "$n: write_text does not die (the run goes on)" );
        ok( !$r, "$n: and says it wrote nothing" );
        like( $err, qr{refusing to write \Q$doc/d1/$n\E\b.*is a link}, "$n: the refusal names the path" ) or diag $err;
        ok( -l "$doc/d1/$n", "$n: the link is left as it is" );
    }
    ok( !-e "$out/new", 'the file a dangling link pointed at was not created' );
    is( slurp($OUTFILE), "outside\n", 'the file a link pointed at is unchanged' );
    is_deeply( [ glob("$out/dir/*") ], [], 'and a directory a link pointed at gained nothing' );
    is_deeply( [ grep { /\.tmp\./ } glob("$doc/d1/*") ], [], 'no temporary file is left behind' );
};

# ---- a link above the destination ----
subtest 'a link in the directory above the destination is refused and named' => sub {
    fresh_outside();
    symlink "$out/dir", "$doc/linked" or die $!;
    symlink "$out/dir", "$doc/deep"   or die $!;
    my ( $err, $died, $r ) = said( sub { InstSeam::write_text( "$doc/linked/x.txt", "ROOT\n" ) } );
    is( $died, '', 'no death' );
    ok( !$r, 'nothing written' );
    like( $err, qr{refusing to create \Q$doc/linked\E\b}, 'the refusal names the path and the directory' ) or diag $err;
    is_deeply( [ glob("$out/dir/*") ], [], 'the directory the link points at gained nothing' );
    make_path("$out/dir/sub");
    ( $err, $died, $r ) = said( sub { InstSeam::write_text( "$doc/deep/sub/y.txt", "ROOT\n" ) } );
    ok( !$r && $died eq '', 'a link two levels up: refused too' );
    like( $err, qr{refusing to create \Q$doc/deep/sub\E}, 'and named' ) or diag $err;
    ok( !-e "$out/dir/sub/y.txt", 'nothing written through it' );
    rmdir "$out/dir/sub";
};

# ---- a link above a directory the installer makes ----
subtest 'a directory below a planted link is not made: nothing is created outside' => sub {
    fresh_outside();
    symlink "$out/dir", "$doc/mk" or die $!;
    my ( $ok, $why, $refused ) = InstSeam::_mkdir_nofollow("$doc/mk/a/b");
    ok( !$ok && $refused, '_mkdir_nofollow refuses' );
    like( $why, qr{\Q$doc/mk\E}, 'and names the link' ) or diag $why;
    is_deeply( [ glob("$out/dir/*") ], [], 'nothing was made in the directory the link points at' );
    my ( $err, $died, $r ) = said( sub { InstSeam::write_text( "$doc/mk/a/b/x", "ROOT\n" ) } );
    ok( !$r && $died eq '', 'write_text under it: refused, the run goes on' );
    like( $err, qr{refusing to create \Q$doc/mk\E}, 'the refusal names the path' ) or diag $err;
    is_deeply( [ glob("$out/dir/*") ], [], 'and still nothing outside' );
    # no link: the same directories are made, with the mode make_path gives
    ok( InstSeam::_make_path_nofollow("$doc/real/a/b"), 'with no link the directories are made' );
    ok( -d "$doc/real/a/b",                             'and are there' );
    # a link two levels up, the first directory below it already made outside
    make_path("$out/dir/a");
    symlink "$out/dir", "$doc/mk2" or die $!;
    ( $ok, $why, $refused ) = InstSeam::_mkdir_nofollow("$doc/mk2/a/b/c");
    ok( !$ok && $refused,   'a link above directories that exist beyond it: refused' );
    ok( !-e "$out/dir/a/b", 'and nothing is made past it' );
    rmdir "$out/dir/a";
};

# ---- the plan: a link is "refused", not "not writable", and no sha is recorded ----
subtest 'execute_plan reports a refused link as refused and records no sha for it' => sub {
    fresh_outside();
    put( "$doc/plan.src", "SHIPPED\n" );
    make_path("$doc/pd");
    symlink $OUTFILE,   "$doc/pd/linked.md" or die $!;
    symlink "$out/dir", "$doc/pd/linkdir"   or die $!;
    my @plan = (
        { action => 'install', source => "$doc/plan.src", dest => "$doc/pd/linked.md", sha256 => 'abc', bucket => 'content' },
        { action => 'install', source => "$doc/plan.src", dest => "$doc/pd/linkdir/sub/f.md", sha256 => 'abc', bucket => 'content' },
        { action => 'install', source => "$doc/plan.src", dest => "$doc/pd/fine.md", sha256 => 'abc', bucket => 'content' },
    );
    my ( $err, $died, $files, $stats, $warn ) = said( sub { InstSeam::execute_plan( \@plan ) } );
    is( $died, '', 'the plan runs to the end' );
    is_deeply( [ grep { /^refused: a link, left as-is: / } @$warn ], [ "refused: a link, left as-is: $doc/pd/linked.md", "refused: a link, left as-is: $doc/pd/linkdir/sub/f.md" ], 'a link at the destination and a link in a parent directory are both "refused: a link"' ) or diag explain $warn;
    is_deeply( [ grep { /not writable/ } @$warn ], [], 'neither is "not writable"' );
    ok( !exists $files->{"$doc/pd/linked.md"} && !exists $files->{"$doc/pd/linkdir/sub/f.md"}, 'no sha is recorded for either' ) or diag explain $files;
    is( $files->{"$doc/pd/fine.md"}, 'sha256:written', 'the file with no link is installed and recorded' );
    is( slurp($OUTFILE), "outside\n", 'the file the link pointed at is untouched' );
    is_deeply( [ glob("$out/dir/*") ], [], 'and nothing was made in the directory the other pointed at' );
};

# ---- the cache removal of --restore-full ----
subtest 'the cache is removed only through a directory that is not a link and has none above it' => sub {
    fresh_outside();
    make_path("$out/dir/cache");
    put( "$out/dir/cache/keep.html", "precious\n" );
    symlink "$out/dir", "$doc/lz" or die $!;
    my ( $err, $died, $r ) = said( sub { InstSeam::_remove_tree_nofollow("$doc/lz/cache") } );
    ok( !$r && $died eq '', 'a cache under a link: left, the run goes on' );
    like( $err, qr{refusing to remove \Q$doc/lz/cache\E}, 'and named' ) or diag $err;
    is( slurp("$out/dir/cache/keep.html"), "precious\n", 'the cache the link leads to is untouched' );
    symlink "$out/dir/cache", "$doc/cachelink" or die $!;
    ( $err, $died, $r ) = said( sub { InstSeam::_remove_tree_nofollow("$doc/cachelink") } );
    ok( !$r && $err =~ /refusing to remove/, 'a cache that is itself a link: refused' );
    is( slurp("$out/dir/cache/keep.html"), "precious\n", 'and its target is untouched' );
    # a link inside the cache is unlinked, not followed: what it points at survives
    make_path( "$out/dir/cache", "$out/other/deep" );
    put( "$out/other/f1",      "outside one\n" );
    put( "$out/other/deep/f2", "outside two\n" );
    make_path("$doc/ic/sub/sub2");
    put( "$doc/ic/own", "mine\n" );
    symlink "$out/other",      "$doc/ic/inner"           or die $!;
    symlink "$out/other/deep", "$doc/ic/sub/sub2/deeper" or die $!;
    ok( InstSeam::_remove_tree_nofollow("$doc/ic"), 'a cache holding links is removed' );
    ok( !-e "$doc/ic" && !-l "$doc/ic/inner",       'with the links in it' );
    is( slurp("$out/other/f1"), "outside one\n", 'a file below a link in the cache survives' );
    is( slurp("$out/other/deep/f2"), "outside two\n", 'and one below a link two levels down' );
    make_path("$doc/c/sub");
    put( "$doc/c/sub/f", "x\n" );
    ok( InstSeam::_remove_tree_nofollow("$doc/c"), 'a real cache is removed' );
    ok( !-e "$doc/c",                              'with what was in it' );
    unlink "$out/dir/cache/keep.html";
    rmdir "$out/dir/cache";
};

# ---- the window: a link planted after the check, before the write ----
subtest 'install_file: a link planted after its own check is refused, the file outside is untouched' => sub {
    fresh_outside();
    put( "$doc/engine.src", "ENGINE CONTENT\n" );
    make_path("$doc/w");
    $InstSeam::WINDOW = sub { symlink $OUTFILE, "$doc/w/lib.pl" or die $! };
    my ( $err, $died ) = said( sub { InstSeam::install_file( "$doc/engine.src", "$doc/w/lib.pl" ) } );
    like( $died, qr{Refused to write \Q$doc/w/lib.pl\E}, 'install_file fails for that file (execute_plan warns or stops, as for an unwritable one)' );
    like( $err, qr{refusing to write \Q$doc/w/lib.pl\E}, 'and names the path' ) or diag $err;
    is( slurp($OUTFILE), "outside\n", 'the file the link pointed at is unchanged' );
    ok( -l "$doc/w/lib.pl", 'the link is left for the sysop' );

    $InstSeam::WINDOW = sub { symlink "$out/new", "$doc/w/dangling.pl" or die $! };
    ( $err, $died ) = said( sub { InstSeam::install_file( "$doc/engine.src", "$doc/w/dangling.pl" ) } );
    ok( !-e "$out/new", 'a dangling link in the window: the file it named is not created' );
    like( $err, qr{refusing to write \Q$doc/w/dangling.pl\E}, 'and named' );

    # no link: the same call writes
    ok( eval { InstSeam::install_file( "$doc/engine.src", "$doc/w/ok.pl" ); 1 }, 'with no link it installs' ) or diag $@;
    is( slurp("$doc/w/ok.pl"), "ENGINE CONTENT\n", 'the content' );
};

subtest 'a directory swapped for a link between the check and the rename: the file lands in the directory that was checked' => sub {
    fresh_outside();
    make_path("$doc/s");
    @HOOK = ( sub { CORE::rename "$doc/s", "$doc/s.aside" or die $!; symlink "$out/dir", "$doc/s" or die $! } );
    my ($ok) = InstSeam::_put_nofollow( "$doc/s/f.txt", undef, "inside\n" );
    is( scalar(@HOOK), 0, 'the swap happened in the window' );
    ok( -l "$doc/s", 'the directory is now a link to the outside directory' );
    ok( $ok,         'the write completes' );
    is_deeply( [ glob("$out/dir/*") ], [], 'nothing reached the outside directory' );
    is( slurp("$doc/s.aside/f.txt"), "inside\n", 'the file is in the directory that was opened' );
};

subtest 'a name planted for the temporary file is refused, not written through' => sub {
    fresh_outside();
    make_path("$doc/p");
    symlink $OUTFILE, "$doc/p/f.txt.tmp.$$" or die $!;
    my ( $err, $died, $r ) = said( sub { InstSeam::write_text( "$doc/p/f.txt", "ROOT\n" ) } );
    ok( !$r && $died eq '', 'refused, the run goes on' );
    like( $err, qr{refusing to write \Q$doc/p/f.txt\E}, 'named' ) or diag $err;
    is( slurp($OUTFILE), "outside\n", 'the file the planted name pointed at is unchanged' );
};

subtest 'a destination that is not a regular file is refused' => sub {
    make_path("$doc/q/isdir");
    my ( $err, $died, $r ) = said( sub { InstSeam::write_text( "$doc/q/isdir", "x\n" ) } );
    ok( !$r && $died eq '', 'a directory in the way: refused' );
    like( $err, qr{refusing to write \Q$doc/q/isdir\E}, 'named' );
};

# ---- the real installer: each step, with the links in place ----
my $INSTALL = "$ROOT/install.pl";
my $GROUP   = getgrgid( $) + 0 ) // ( $) + 0 );

sub run {
    my (@cmd) = @_;
    local $ENV{PERL5LIB};
    delete $ENV{PERL5LIB};
    my $r = TestHelper::run_child( [ $^X, $INSTALL, @cmd, '--serving-group', $GROUP ], stderr => 'merge' );
    return ( $r->{out}, $r->{status} >> 8 );
}

# A refused write must not change the exit status by itself: it is never 1 (the status a removed
# SM1621 step gave), and it is the baseline's, or the health check's own 4 with a named FAIL line.
# A link at a registered tree (lazysite/) makes install.pl refuse the group and mode repairs below it
# (_open_nofollow holds the path to the tree as the run found it), and what the health check then
# says depends on who the CGI is: a run as the site user passes, a root run can fail.
sub exit_is_the_checks {
    my ( $rc, $o, $base, $what ) = @_;
    isnt( $rc, 1, "$what is not 1" );
    ok( $rc == $base || ( $rc == 4 && $o =~ /^\[ FAIL \]/m ), "$what is the baseline's ($base), or 4 with the health check's own named failure" )
        or diag "rc=$rc\n$o";
    return;
}

sub plant_site {
    my ($leaf) = @_;
    make_path( "$t/$leaf/public_html/lazysite", "$t/$leaf/cgi-bin" );
    chmod 0755, "$t/$leaf";
    chmod 0775, "$t/$leaf/public_html", "$t/$leaf/public_html/lazysite";
    return ( "$t/$leaf/public_html", "$t/$leaf/cgi-bin" );
}

# the exit status an install of this tree gives with no link planted (the health check's, as before SM1621)
my $BASE_RC;
{
    my ( $db, $cb ) = plant_site('siteBase');
    my ( $o, $rc ) = run( '--mode', 'provision', '--starter', '--docroot', $db, '--cgibin', $cb, '--domain', 'x.example.com' );
    $BASE_RC = $rc;
}

for my $with_domain ( 1, 0 ) {
    my $leaf = $with_domain ? 'siteA' : 'siteB';
    subtest "a fresh install (" . ( $with_domain ? 'write_text conf' : 'seeded conf' ) . ") with links at nav.conf, lazysite.conf and the state file" => sub {
        fresh_outside();
        my ( $d, $cg ) = plant_site($leaf);
        symlink "$out/nav-target",   "$d/lazysite/nav.conf"            or die $!;
        symlink "$out/conf-target",  "$d/lazysite/lazysite.conf"       or die $!;
        symlink "$out/state-target", "$d/lazysite/.install-state.json" or die $!;
        my ( $o, $rc ) = run( '--mode', 'provision', '--starter', '--docroot', $d, '--cgibin', $cg, ( $with_domain ? ( '--domain', 'x.example.com' ) : () ) );
        like( $o, qr{refusing to write \Q$d/lazysite/nav.conf\E}, 'the nav.conf seed names the link it refused' ) or diag $o;
        like( $o, qr{refusing to write \Q$d/lazysite/lazysite.conf\E}, 'the lazysite.conf write names the link it refused' ) or diag $o;
        like( $o, qr{refusing to write \Q$d/lazysite/.install-state.json\E}, 'the state write names the link it refused' ) or diag $o;
        unlike( $o, qr{Cannot write|Could not seed|Could not install}, 'no step dies for it' ) or diag $o;
        like( $o, qr{install state was NOT saved: \Q$d/lazysite/.install-state.json\E}, 'the state refusal says the state was not saved' ) or diag $o;
        like( $o, qr{The exit status is unchanged}, 'the warning says the exit status is unchanged' );
        unlike( $o, qr{wrote:\s+lazysite/lazysite\.conf}, 'a refused lazysite.conf is not reported as written' ) if $with_domain;
        unlike( $o, qr{seeded:\s+lazysite/(?:nav|lazysite)\.conf}, 'nor is a refused seed reported as seeded' );
        for my $f (qw(nav-target conf-target state-target)) {
            ok( !-e "$out/$f", "the file the $f link named was not created" );
        }
        ok( -l "$d/lazysite/$_", "$_ is still the planted link" ) for qw(nav.conf lazysite.conf .install-state.json);
        ok( -f "$d/index.md" || -f "$d/lazysite/templates/layouts/default.tt" || glob("$d/*.md"), 'the rest of the run completed: the other files are installed' ) or diag $o;
        like( $o, qr{Install summary}, 'and the install reached its summary' ) or diag $o;
    };
}

subtest 'a refused state write alone warns and leaves the install exit status as it was' => sub {
    fresh_outside();
    my ( $d, $cg ) = plant_site('siteG');
    symlink "$out/state-target", "$d/lazysite/.install-state.json" or die $!;
    my ( $o, $rc ) = run( '--mode', 'provision', '--starter', '--docroot', $d, '--cgibin', $cg, '--domain', 'x.example.com' );
    like( $o, qr{install state was NOT saved: \Q$d/lazysite/.install-state.json\E.*The exit status is unchanged}, 'the warning names the state file and says the exit status is unchanged' ) or diag $o;
    exit_is_the_checks( $rc, $o, $BASE_RC, 'the install exit' );
    ok( !-e "$out/state-target", 'nothing was written through the link' );
};

subtest 'a restore with links at a restored file, at the state file, and a directory above another' => sub {
    fresh_outside();
    my ( $d, $cg ) = plant_site('siteC');
    my ( $o, $rc ) = run( '--mode', 'provision', '--starter', '--docroot', $d, '--cgibin', $cg, '--domain', 'x.example.com' );
    is( $rc, 0, 'the site installs' ) or diag $o;
    put( "$d/contact.md", "ORIGINAL\n" ) if -f "$d/contact.md";
    my @files = grep { -f $_ && !-l $_ } ( "$d/contact.md", "$d/index.md" );
    ok( scalar(@files) >= 1, 'a starter page exists to restore' ) or diag $o;
    my $first = $files[0];
    my $keep  = slurp($first);
    # SM1625: a reinstall that would change no file takes no backup, so remove one file the
    # installer lays: the reinstall then has work to do and takes the backup this case restores.
    ok( -f "$cg/lazysite-auth.pl", 'the installer laid lazysite-auth.pl' ) or diag $o;
    unlink "$cg/lazysite-auth.pl" or die $!;
    ( $o, $rc ) = run( '--mode', 'reinstall', '--docroot', $d, '--cgibin', $cg ); # takes a backup holding $first
    my ($bk) = glob("$d/lazysite/backups/lazysite-backup-*.tar.gz");
    ok( defined $bk, 'a backup was taken' ) or diag $o;

# the site user plants: a link at one restored file (to a file outside), at the state file
# (dangling), and swaps a directory the restore writes into for a link
    put( "$out/restored-victim", "victim\n" );
    unlink $first or die $!;
    symlink "$out/restored-victim", $first or die $!;
    unlink "$d/lazysite/.install-state.json" or die $!;
    symlink "$out/state-target", "$d/lazysite/.install-state.json" or die $!;
    # a directory the restore writes into, swapped for a link to an outside directory
    make_path("$out/mgr");
    rename "$d/manager", "$d/manager.aside" or die $!;
    symlink "$out/mgr", "$d/manager" or die $!;
    my @others = grep { -f $_ && !-l $_ && $_ ne $first } glob("$d/*.md");
    my $other  = $others[0];
    my $other_text;
    if ( defined $other ) { $other_text = slurp($other); put( $other, "VANDALISED\n" ) }

    ( $o, $rc ) = run( '--docroot', $d, '--restore', '--backup', $bk );
    like( $o, qr{refusing to write \Q$first\E}, 'the restore names the restored file whose destination is a link' ) or diag $o;
    like( $o, qr{refusing to write \Q$d/lazysite/.install-state.json\E}, 'and the state file' ) or diag $o;
    is( slurp("$out/restored-victim"), "victim\n", 'the file the link pointed at is unchanged' );
    ok( !-e "$out/state-target", 'the file the state link named was not created' );
    like( $o, qr{refusing to create \Q$d/manager\E}, 'a directory below a planted link is refused and named' ) or diag $o;
    is_deeply( [ glob("$out/mgr/*") ], [], 'and nothing was made in the directory the link points at' );
    like( $o, qr{Restore complete, (\d+) file\(s\) refused \(named above\)}, 'the restore completes and counts what it refused' ) or diag $o;
    my ($nref) = $o =~ m{Restore complete, (\d+) file\(s\) refused};
    cmp_ok( $nref // 0, '>=', 3, 'at least the file, the state file and a file below the link' );
    is( $rc,           1,           'and exits non-zero' );
    is( slurp($other), $other_text, 'a file with no link on it is restored' ) if defined $other;
};

subtest '--restore-full with lazysite a link in the docroot leaves the outside cache alone' => sub {
    fresh_outside();
    my ( $da, $ca ) = plant_site('siteD');
    my ( $o, $rc ) = run( '--mode', 'provision', '--starter', '--docroot', $da, '--cgibin', $ca, '--domain', 'x.example.com' );
    is( $rc, 0, 'a site is provisioned' ) or diag $o;
    make_path("$t/off");
    my $r = TestHelper::run_child( [ $^X, "$ROOT/tools/lazysite-cli.pl", 'backups', '--docroot', $da, '--create-full', '--out', "$t/off" ], stderr => 'merge' );
    my ($tb) = glob("$t/off/lazysite-full-*.tar.gz");
    ok( defined $tb, 'a full backup is taken' ) or diag $r->{out};
    my ( $db0, $cb0 ) = ( "$t/siteF/public_html", "$t/siteF/cgi-bin" );
    make_path( $db0, $cb0 );
    chmod 0775, $db0;
    my ( $o0, $rc0 ) = run( '--restore-full', $tb, '--docroot', $db0, '--cgibin', $cb0 );
    my $BASE_RC_FULL = $rc0;
    my ( $db, $cb ) = ( "$t/siteE/public_html", "$t/siteE/cgi-bin" );
    make_path( $db, $cb, "$out/laz/cache" );
    chmod 0775, $db;
    put( "$out/laz/cache/keep.html", "precious\n" );
    symlink "$out/laz", "$db/lazysite" or die $!;
    ( $o, $rc ) = run( '--restore-full', $tb, '--docroot', $db, '--cgibin', $cb );
    is( slurp("$out/laz/cache/keep.html"), "precious\n", 'the cache the link led to is untouched' ) or diag $o;
    is_deeply( [ sort map { s{.*/}{}r } glob("$out/laz/*") ], ['cache'], 'and nothing else was written through the link' ) or diag $o;
    like( $o, qr{refusing to}, 'a refusal is named' ) or diag $o;
    exit_is_the_checks( $rc, $o, $BASE_RC_FULL, 'the restore-full exit' );
};

# ---- the code: no write in the named subs goes by path ----
subtest 'install.pl holds no File::Copy::copy and no by-path write-open in the content writers' => sub {
    my $c = join "\n", grep { !/^\s*#/ } split /\n/, $inst;
    unlike( $c, qr/File::Copy::copy\s*\(/, 'no File::Copy::copy call is left in install.pl' );
    for my $s (qw(write_state write_text)) {
        unlike( sub_text( $c, $s ), qr/\bopen\b[^;]*['"]>/, "$s does not open its path for writing" );
    }
    for my $s (qw(install_file cmd_restore)) {
        like( sub_text( $c, $s ), qr/_put_(?:nofollow|or_refuse)\(/, "$s writes through _put_nofollow" );
    }
    like( $c, qr/_put_or_refuse\(\s*\$dst,\s*\$src\s*\)\s+or\s+next;\s*\n\s*_chmod_nofollow\(\s*0755/, 'the cgi-bin refresh\'s copy fallback writes through it' );
    like( $c, qr/_put_or_refuse\(\s*\$dst,\s*\$src\s*\)\s*\)/, 'the nav.conf seed writes through it' );
    like( sub_text( $c, "link_extension_endpoints" ), qr/_open_nofollow\(\$cgibin\).*?_say_put_refused/s, "the cgi-bin refresh refuses a cgi-bin that is, or lies under, a link, before its unlink and symlink" );
    like( $c, qr/_put_or_refuse\(\s*\$conf,\s*\$src\s*\)/, 'the lazysite.conf seed writes through it' );
};

done_testing;

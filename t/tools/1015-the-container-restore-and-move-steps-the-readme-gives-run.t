#!/usr/bin/perl
# SM1602: THE CONTAINER'S RESTORE AND MOVE STEPS THE README GIVES RUN.
#
# Gate 1 found three documented steps that failed: no restore for the volume archive;
# `docker compose cp` cannot carry a package (the read-only rootfs, a /tmp that is a tmpfs);
# `lazysite-sites import --dry-run` refuses on a new site (it ran as root). Each is run here
# as the README gives it, against the stubs the container tests use (t/tools/732: the real
# install.pl, the supervisor and `lazysite-sites`, with setpriv, chown, nginx and the pools
# stood in for). What only a real Docker daemon can prove is not claimed here.
#
#   A. the volume archive and its restore: the README's two tar commands, run for real on a
#      tree, are inverses; the restore block creates the volume first and starts after;
#   B. export NAME - writes the package to standard output (the tool's talk goes to standard
#      error), leaves nothing in the staging directory, and lets the site go again;
#   C. import --dry-run works for a site that has no folder and no uid, as the web server's
#      user and never as root, from a path and from standard input, and writes nothing;
#   D. import NAME DOMAIN - lays the package from standard input, accounts and all;
#   E. create NAME DOMAIN - reads a brief from standard input;
#   F. the README gives no `docker compose cp` for a package or a brief.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use POSIX      ();
use JSON::PP   qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper     qw(repo_root repo_manifest_guard site_tempdir);
use PreRenameSite  qw(slurp spit);
use ContainerStubs ();
use PayloadStage   qw(make_stage make_writable);

my $root = repo_root();
my $pkg  = "$root/installers/docker";
my $t    = site_tempdir() =~ s{/site/public_html\z}{}r;

my $readme  = slurp("$pkg/README.md");
my $compose = slurp("$pkg/compose.yaml");

# ---- A. the volume archive and its restore ---------------------------------------------------
subtest 'the volume archive and its restore are inverses' => sub {
    my ($project) = $compose =~ /^name:\s*(\S+)/m;
    my ($vol)     = $compose =~ /^volumes:\n\s+([\w-]+):/m;
    is( "${project}_$vol", 'lazysite_lazysite-sites', 'the volume the README names is the compose file\'s' );

    my @run = $readme =~ /^(docker run --rm [^\n]*\/b\/sites\.tgz[^\n]*)$/mg;
    is( scalar @run, 2, 'the README gives the archive and one restore, as docker run lines' ) or return;
    my ( $arch, $rest ) = @run;
    like( $arch, qr/ tar c\w*/, 'the first creates' );
    like( $rest, qr/ tar x\w*/, 'the second extracts' );
    my $mounts = sub { my ($l) = @_; return join ' ', $l =~ /(-v \S+)/g };
    is( $mounts->($rest), $mounts->($arch), 'the same volume and the same folder are mounted' );
    my $image = sub { $_[0] =~ /(debian:\S+)/ ? $1 : '' };
    is( $image->($rest), $image->($arch), 'in the same image' );
    like( $rest, qr/--numeric-owner/, 'the restore gives each file its numeric owner back' );
    like( $arch, qr/--numeric-owner/, 'as the archive stored it' );

    my ($up) = $readme =~ /(docker compose create\n.*?docker run --rm [^\n]*sites\.tgz[^\n]*\ndocker compose up -d)/s;
    ok( $up, 'the restore is: docker compose create, the extract, docker compose up -d, in that order' );

  # The two tar commands, run for real as the README gives them, with /v and /b made real.
    my ( $v, $b ) = ( "$t/vol", "$t/bak" );
    make_path( "$v/alpha/html", "$v/alpha/html-lazysite", $b );
    spit( "$v/sites.conf",                 "alpha alpha.example.test\n" );
    spit( "$v/uids.conf",                  "alpha 20000\n" );
    spit( "$v/alpha/html/index.md",        "hello\n" );
    spit( "$v/alpha/html-lazysite/secret", "s3\n" );
    chmod 0640,  "$v/sites.conf", "$v/alpha/html-lazysite/secret";
    chmod 02770, "$v/alpha",      "$v/alpha/html-lazysite";
    chmod 0600,  "$v/uids.conf";
    my $tar = sub {
        my ($l) = @_;
        $l =~ /debian:\S+ (tar .*)$/ or return;
        my $c = $1;
        $c =~ s{/b/}{$b/}g;
        $c =~ s{-C /v}{-C $v};
        return $c;
    };
    my $listing = sub { qx(cd \Q$v\E && find . -printf '%p %m %s\\n' | sort) };
    my $before  = $listing->();
    is( system( $tar->($arch) ), 0, 'the archive command runs' );
    ok( -s "$b/sites.tgz", 'and writes sites.tgz' );
    system( 'rm', '-rf', $v );
    make_path($v);
    is( system( $tar->($rest) ), 0, 'the restore command runs, into an empty volume' );
    is( $listing->(), $before, 'every file is back, with its mode (the setgid directories too) and size' );
    is( slurp("$v/alpha/html-lazysite/secret"), "s3\n", 'and its content' );
    system( 'rm', '-rf', $v );
};

# ---- the container ---------------------------------------------------------------------------
my $POOL = <<"STUB";
use strict; use warnings;
my %a = \@ARGV; my \$i = \$a{'--instance'};
use IO::Socket::UNIX ();
my \$sock = "\$a{'--run-dir'}/\$i.sock"; unlink \$sock;
my \$l = IO::Socket::UNIX->new( Local => \$sock, Listen => 5 ) or die "listen \$sock: \$!";
\$SIG{TERM} = sub { exit 0 };
while (1) { my \$c = \$l->accept or next; close \$c }
STUB
my $DAEMON = "use strict; use warnings; \$SIG{TERM} = sub { exit 0 }; sleep 1 while 1;\n";

my $MF   = repo_manifest_guard();
my %stub = ( 'tools/lazysite-pool.pl' => $POOL, 'tools/lazysited.pl' => $DAEMON );
my $image = make_stage( $MF->path, image => 1, links => [qw(form-handler payment-demo)], overlay => \%stub );
END { make_writable($_) for grep { defined } $image }

my $sites = "$t/sites";
my $run   = "$t/run";
my $stage = "$t/stage";
make_path( $sites, $stage );
spit( "$t/nginx", ContainerStubs::nginx_stub( reloads => "$t/nginx.reloads", started => "$t/nginx.started" ) );
spit( "$t/curl", "#!/bin/bash\nprintf 200\n" );
chmod 0755, "$t/nginx", "$t/curl";

my %ENVS = (
    ContainerStubs::env( $t, "$pkg/lazysite-spawn" ),
    LAZYSITE_SITES => $sites, LAZYSITE_RUN_DIR => $run, LAZYSITE_NGINX_DIR => "$t/nginx.d",
    LAZYSITE_PERL  => $^X,    LAZYSITE_NGINX   => "$t/nginx", LAZYSITE_CURL => "$t/curl",
    LAZYSITE_DAEMON_RETRY => 60, LAZYSITE_BACKOFF => 1,       LAZYSITE_CRASH_LIMIT => 2,
    LAZYSITE_ON_DEMAND    => 0,
    LAZYSITE_CATALOGUE    => "$t/no-catalogue",
    LAZYSITE_STAGE_DIR    => $stage,
);

my @STARTED;
$SIG{ALRM} = sub { die "over the test's 600 s deadline\n" };
alarm 600;
END {
    for my $p (@STARTED) { ContainerStubs::group_sweep($p) if $p }
}

sub start {
    unlink "$t/run.log";
    my $pid = ContainerStubs::group_start(
        sub {
            delete $ENV{PERL5LIB};
            @ENV{ keys %ENVS } = values %ENVS;
            $ENV{LAZYSITE_ENGINE} = $image;
            open STDOUT, '>',  "$t/run.log";
            open STDERR, '>&', \*STDOUT;
        },
        'bash', "$pkg/entrypoint.sh", 'run'
    );
    push @STARTED, $pid;
    return $pid;
}

sub stop { my ($pid) = @_; my ($exit) = ContainerStubs::group_stop( $pid, 30 ); return $exit }

# lazysite-sites, with standard input from IN and standard output to OUT (files), as
# `docker compose exec -T` is given them. Returns ( exit, stdout, stderr ).
sub sites_io {
    my ( $in, $out, @args ) = @_;
    local $ENV{PERL5LIB};
    delete $ENV{PERL5LIB};
    local @ENV{ keys %ENVS } = values %ENVS;
    local $ENV{LAZYSITE_ENGINE} = $image;
    my $cmd = join ' ', map { quotemeta } 'bash', "$pkg/lazysite-sites", @args;
    $cmd .= ' < ' . quotemeta( $in // '/dev/null' ) . ' > ' . quotemeta($out) . ' 2> ' . quotemeta("$out.err");
    system($cmd);
    return ( $? >> 8, scalar slurp($out), scalar slurp("$out.err") );
}

sub sites_cmd {
    my (@args) = @_;
    my ( $rc, $o, $e ) = sites_io( undef, "$t/cmd.out", @args );
    return ( $rc, "$o$e" );
}

sub state_of { my ($n) = @_; my $s = slurp("$run/status/$n") // ''; return ( split /\t/, $s )[0] // '' }

sub wait_state {
    my ( $n, $want, $secs ) = @_;
    for ( 1 .. ( $secs // 180 ) * 10 ) { return 1 if state_of($n) eq $want; select undef, undef, undef, 0.1 }
    diag "site $n is '" . state_of($n) . "', not '$want'; the log:\n" . ( slurp("$t/run.log") // '' );
    return 0;
}

sub staged { opendir my $dh, $stage or return ('?'); return grep { !/^\.\.?\z/ } readdir $dh }

spit( "$sites/sites.conf", "alpha alpha.example.test\n" );
my $ep = start();
ok( wait_state( 'alpha', 'serving' ), 'start: alpha serves' );
my ( $rc, $out ) = sites_cmd( 'sysop', 'alpha', 'jo' );
like( $out, qr/Sysop account 'jo'/, 'alpha: an account, so there is something to carry' );

# ---- B. export to standard output --------------------------------------------------------------
my $pk = "$t/alpha.tar.gz";
( $rc, my $so, my $se ) = sites_io( undef, $pk, 'export', 'alpha', '-' );
is( $rc, 0, 'export NAME -: exits 0' ) or diag $se;
ok( -s $pk, 'export NAME -: standard output is the package' );
is( system( 'gzip', '-tq', $pk ), 0, 'and it is a whole gzip archive' );
is( scalar qx(tar -xzOf \Q$pk\E MANIFEST.json | head -c 1), '{', 'whose first member is its manifest' );
like( $se, qr/wrote /, 'what the tool says went to standard error' );
unlike( $so, qr/^wrote /m, 'and not into the package' );
is_deeply( [ staged() ], [], 'nothing is left in the staging directory' );
ok( wait_state( 'alpha', 'serving' ), 'alpha serves again' );
( $rc, $so, $se ) = sites_io( undef, "$t/dry.out", 'export', '--dry-run', 'alpha', '-' );
is( $rc, 0, 'export --dry-run NAME -: exits 0' ) or diag $se;
like( $so, qr/carries: the accounts/, 'and lists what moves' );
is_deeply( [ staged() ], [], 'and leaves nothing staged' );

# ---- C. import --dry-run on a new site -----------------------------------------------------------
for my $form ( [ 'a path', $pk, undef ], [ 'standard input', '-', $pk ] ) {
    my ( $what, $arg, $in ) = @$form;
    unlink "$t/priv.log";
    ( $rc, $so, $se ) = sites_io( $in, "$t/imp.out", 'import', '--dry-run', 'delta', 'delta.example.test', $arg );
    is( $rc, 0, "import --dry-run on a new site ($what): exits 0" ) or diag "$so\n$se";
    like( $so, qr/dry run: nothing written/, "($what): says nothing was written" );
    like( $so, qr/\bdocroot\b.*\bfiles\b/,   "($what): lists the trees" );
    ok( !-e "$sites/delta", "($what): no folder is made" );
    unlike( slurp("$sites/sites.conf"), qr/^delta /m, "($what): and the site is not listed" );
    my @c = grep { /lazysite-site-move\.pl import .*--dry-run/ } ContainerStubs::calls($t);
    is( scalar @c, 1, "($what): the dry run is one recorded call" ) or diag join "\n", @c;
    like( $c[0] // '', qr/^setpriv --reuid 19000 --regid 19000 --groups 19000 --inh-caps -all -- /,
        "($what): run as the web server's user, which is not root (the tool refuses root)" );
    is_deeply( [ grep { /import-dry/ } do { opendir( my $dh, $run ); readdir $dh } ], [], "($what): the copy it read is gone" );
}
( $rc, $out ) = sites_cmd( 'import', '--dry-run', 'beta', 'beta.example.test', "$t/nothere.tar.gz" );
isnt( $rc, 0, 'import --dry-run: a path with no package is refused' );
( $rc, $out ) = sites_cmd( 'import', '--dry-run', 'alpha', 'beta.example.test', $pk );
isnt( $rc, 0, 'import --dry-run: a name that is a site is refused, as the real one is' );
like( $out, qr/alpha is already in/, 'import --dry-run: saying so' );

# ---- D. import from standard input ---------------------------------------------------------------
( $rc, $so, $se ) = sites_io( $pk, "$t/imp2.out", 'import', 'delta', 'delta.example.test', '-' );
is( $rc, 0, 'import NAME DOMAIN -: exits 0' ) or diag "$so\n$se";
like( $so, qr/^delta\s+serving/m,                                'the site serves' );
like( slurp("$sites/delta/html-lazysite/auth/users"), qr/^jo:/m, 'with the accounts it had' );
like( slurp("$sites/delta/html-lazysite/lazysite.conf"), qr/^site_name: delta\.example\.test$/m, 'named for its new host' );
is_deeply( [ staged() ], [], 'nothing is left in the staging directory' );
ok( !( grep { /\.tar\.gz\z/ } glob("$sites/delta/.*"), glob("$sites/delta/*") ), 'nor in the site\'s folder' );

# a package that is not one is refused, and cleaned up
spit( "$t/junk.in", "not a package\n" );
( $rc, $so, $se ) = sites_io( "$t/junk.in", "$t/junk.out", 'import', 'eps', 'eps.example.test', '-' );
isnt( $rc, 0, 'import NAME DOMAIN -: a stream that is not a package is refused' );
is_deeply( [ staged() ], [], 'and its staged copy is removed' );
sites_cmd( 'remove', 'eps' );

# ---- D2. the staging directory is private, bounded, and removed on every way out ---------------------

sub eventually {
    my ($code) = @_;
    for ( 1 .. 100 ) { return 1 if $code->(); select undef, undef, undef, 0.1 }
    return 0;
}

subtest 'a TERM while the package is being staged leaves no directory and no site' => sub {
    my $fifo = "$t/in.fifo";
    POSIX::mkfifo( $fifo, 0600 ) or die "mkfifo: $!";
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        delete $ENV{PERL5LIB};
        @ENV{ keys %ENVS } = values %ENVS;
        $ENV{LAZYSITE_ENGINE} = $image;
        open STDIN,  '<',  $fifo         or exit 127;
        open STDOUT, '>',  "$t/term.out" or exit 127;
        open STDERR, '>&', \*STDOUT;
        exec 'bash', "$pkg/lazysite-sites", 'import', 'delta2', 'delta2.example.test', '-';
        exit 127;
    }
    open my $w, '>', $fifo or die "fifo: $!";
    select( ( select($w), $| = 1 )[0] );
    print {$w} "part of a package";
    ok( eventually( sub { glob("$stage/lazysite-delta2.*/package.tar.gz") } ), 'the stream is being written into a staging directory' );
    my ($file) = glob("$stage/lazysite-delta2.*/package.tar.gz");
    my ($dir)  = $file =~ m{^(.*)/package\.tar\.gz\z};
    like( $dir // '', qr{/lazysite-delta2\.[A-Za-z0-9]{6}\z}, 'its name is made by mktemp, not from a pid' );
    is( ( stat $dir )[2] & 07777,  0700, 'the directory is mode 0700' );
    is( ( stat $file )[2] & 07777, 0600, 'the file is mode 0600' );
    is( ( stat $file )[4],         $<,   'and the site\'s user\'s own' );
    kill 'TERM', $pid;
    waitpid $pid, 0;
    close $w;
    is( $? >> 8, 143, 'the command ends on TERM' );
    is_deeply( [ staged() ], [], 'the staging directory and its partial file are gone' );
    ok( !-e "$sites/delta2", 'no folder was made for the site' );
    unlike( slurp("$sites/sites.conf"), qr/^delta2 /m, 'and it is not listed' );
};

subtest 'a stream over LAZYSITE_STAGE_MAX_BYTES is refused and removed, and leaves no site' => sub {
    local $ENVS{LAZYSITE_STAGE_MAX_BYTES} = 100;
    ( $rc, $so, $se ) = sites_io( $pk, "$t/big.out", 'import', 'delta3', 'delta3.example.test', '-' );
    is( $rc, 1, 'import NAME DOMAIN -: exits 1' );
    like( $se, qr/over LAZYSITE_STAGE_MAX_BYTES \(100 bytes\)/, 'and names the bound' );
    is_deeply( [ staged() ], [], 'nothing is left staged' );
    ok( !-e "$sites/delta3", 'no folder was made for the site' );
    ( $rc, $so, $se ) = sites_io( $pk, "$t/big2.out", 'import', '--dry-run', 'delta3', 'delta3.example.test', '-' );
    is( $rc, 1, 'import --dry-run NAME DOMAIN -: exits 1' );
    like( $se, qr/over LAZYSITE_STAGE_MAX_BYTES \(100 bytes\)/, 'and names the bound' );
    is_deeply( [ grep { /import-dry/ } do { opendir( my $dh, $run ); readdir $dh } ], [], 'the copy for the dry run is gone' );
    spit( "$t/brief-big.json", encode_json( { site_name => 'x' x 200 } ) );
    ( $rc, $so, $se ) = sites_io( "$t/brief-big.json", "$t/big3.out", 'create', 'delta3', 'delta3.example.test', '-' );
    is( $rc, 1, 'create NAME DOMAIN -: exits 1' );
    like( $se, qr/over LAZYSITE_STAGE_MAX_BYTES/, 'and names the bound' );
    sites_cmd( 'remove', 'delta3' );
};

subtest 'a staging directory that cannot be made leaves no site' => sub {
    local $ENVS{LAZYSITE_STAGE_DIR} = "$t/no-such-dir";
    ( $rc, $so, $se ) = sites_io( $pk, "$t/nodir.out", 'import', 'delta4', 'delta4.example.test', '-' );
    isnt( $rc, 0, 'import NAME DOMAIN -: exits non-zero' );
    ok( !-e "$sites/delta4", 'no folder was made for the site' );
    unlike( slurp("$sites/sites.conf"), qr/^delta4 /m, 'and it is not listed' );
};

# ---- E. create with the brief on standard input -------------------------------------------------------
spit( "$t/brief.json", encode_json( { site_name => 'Cafe Roma', pages => [ { path => 'cafe.md', content => "---\ntitle: Cafe\n---\nHello.\n" } ] } ) );
( $rc, $so, $se ) = sites_io( "$t/brief.json", "$t/cr.out", 'create', 'gamma', 'gamma.example.test', '-' );
is( $rc, 0, 'create NAME DOMAIN -: exits 0' ) or diag "$so\n$se";
like( $so, qr/made\s+page cafe\.md/, 'it made the page' );
is( slurp("$sites/gamma/html/cafe.md"), "---\ntitle: Cafe\n---\nHello.\n", 'the page is in the site' );
is_deeply( [ staged() ], [], 'nothing is left in the staging directory' );
( $rc, $so, $se ) = sites_io( "$t/brief.json", "$t/cr2.out", 'create', '--dry-run', 'gamma', 'gamma.example.test', '-' );
is( $rc, 0, 'create --dry-run NAME DOMAIN -: exits 0' ) or diag "$so\n$se";

is( stop($ep), 0, 'stop: SIGTERM ends the container cleanly' );

# ---- F. the README ------------------------------------------------------------------------------------
subtest 'the README carries no package or brief by docker compose cp' => sub {
    my @cp = grep { /^\s*docker compose cp\b/ } split /\n/, $readme;
    is_deeply( \@cp, [], 'no step runs docker compose cp' );
    like( $readme, qr/export cafe - > cafe\.tar\.gz/, 'the export step writes to a file on the host' );
    like( $readme, qr/import cafe cafe\.example\.com - < cafe\.tar\.gz/, 'the import step reads from one' );
    like( $readme, qr/create cafe cafe\.pre\.example\.com - < cafe\.json/, 'and the brief too' );
    my @exec = $readme =~ /^\s*(docker compose exec lazysite lazysite-sites (?:export|import|create)[^\n]*\s-(?:\s[<>][^\n]*)?)$/mg;
    is_deeply( \@exec, [], 'every pipe step uses -T (no terminal)' );
    like( $readme, qr/[Pp]odman is not supported/, 'it says podman is not supported' );
};

done_testing();

#!/usr/bin/perl
# SM1361 (rulings 205, 208): AN INSTANCE PER SITE - CREATE FROM A BRIEF, MOVE TO A DOMAIN.
#
# The container's supervisor (installers/docker/entrypoint.sh) and its sites
# command (installers/docker/lazysite-sites), run for real against a read-only
# image stage built from this checkout with the REAL install.pl, as t/tools/393
# does (nginx, each pool and curl are stood in for). The verbs this adds:
#
#   create  adds the site and fills it from a brief; a second create keeps what is
#           there; a refused brief says the site was added and how to go on;
#   export  stops the site while it is read and lets it go again; with a new
#           domain it hands the site over: out of sites.conf, its hosts 301 to it;
#   import  lays a package as a new site on a new domain, accounts and all;
#   move    gives a site a new main host, the old one 301s to it, the site's own
#           conf names the new host - and when the site does not serve on the new
#           host, everything is put back;
#   redirects, redirect-remove: the 301s are listed and can be dropped.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(decode_json encode_json);
use POSIX      ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper    qw(repo_root repo_manifest_guard site_tempdir);
use PreRenameSite qw(slurp spit);
use ContainerStubs ();
use PayloadStage  qw(make_stage make_writable);

my $root = repo_root();
my $pkg  = "$root/installers/docker";
my $t    = site_tempdir() =~ s{/site/public_html\z}{}r;

my $POOL = <<"STUB";
use strict; use warnings;
my %a = \@ARGV; my \$i = \$a{'--instance'};
open my \$o, '>', "$t/pool-\$i.out" or die;
print {\$o} join( ' ', \$\$, map { "\$_=" . ( \$ENV{\$_} // '' ) } qw(DOCROOT USER FRONT_DOOR CGIBIN WORKERS) ), "\\n";
close \$o;
exit 3 if -e "$t/crash-\$i";
use IO::Socket::UNIX ();
my \$sock = "\$a{'--run-dir'}/\$i.sock"; unlink \$sock;
my \$l = IO::Socket::UNIX->new( Local => \$sock, Listen => 5 ) or die "listen \$sock: \$!";
\$SIG{TERM} = sub { exit 0 };
while (1) { my \$c = \$l->accept or next; close \$c }
STUB
my $DAEMON = "use strict; use warnings; \$SIG{TERM} = sub { exit 0 }; sleep 1 while 1;\n";

my $MF    = repo_manifest_guard();
my %stub  = ( 'tools/lazysite-pool.pl' => $POOL, 'tools/lazysited.pl' => $DAEMON );
my $image = make_stage( $MF->path, image => 1, links => [qw(form-handler payment-demo)], overlay => \%stub );
END { make_writable($_) for grep {defined} $image }

my $sites = "$t/sites";
my $run   = "$t/run";
make_path($sites);
spit( "$t/nginx", "#!/bin/bash\n[ \"\${1:-}\" = -t ] && exit 0\ntrap 'echo reload >> \"$t/nginx.reloads\"' HUP\ntrap 'exit 0' TERM\n"
        . "echo \$\$ > '$t/nginx.started'\nwhile :; do sleep 0.2; done\n" );
spit( "$t/curl", "#!/bin/bash\nprintf 200\n" );
chmod 0755, "$t/nginx", "$t/curl";

my %ENVS = (
    ContainerStubs::env( $t, "$pkg/lazysite-spawn" ),
    LAZYSITE_SITES        => $sites, LAZYSITE_RUN_DIR => $run, LAZYSITE_NGINX_DIR => "$t/nginx.d",
    LAZYSITE_PERL         => $^X,    LAZYSITE_NGINX   => "$t/nginx", LAZYSITE_CURL => "$t/curl",
    LAZYSITE_DAEMON_RETRY => 60,     LAZYSITE_BACKOFF => 1, LAZYSITE_CRASH_LIMIT => 2,
    LAZYSITE_ON_DEMAND    => 0,    # SM1477: this test is about eager supervision; t/tools/738 is the on-demand one
    LAZYSITE_CATALOGUE    => "$t/no-catalogue",
);

my @STARTED;
$SIG{ALRM} = sub { die "over the test's 600 s deadline\n" };
alarm 600;
END {
    for my $p (@STARTED) {
        next unless $p && kill 0, $p;
        kill 'TERM', $p;
        for ( 1 .. 100 ) { last if waitpid( $p, POSIX::WNOHANG() ) == $p; select undef, undef, undef, 0.1 }
        kill 'KILL', $p if kill 0, $p;
    }
}

sub start {
    unlink "$t/run.log";
    my $pid = fork() // die;
    if ( !$pid ) {
        delete $ENV{PERL5LIB};
        @ENV{ keys %ENVS } = values %ENVS;
        $ENV{LAZYSITE_ENGINE} = $image;
        open STDOUT, '>', "$t/run.log";
        open STDERR, '>&', \*STDOUT;
        exec 'bash', "$pkg/entrypoint.sh", 'run';
        exit 127;
    }
    push @STARTED, $pid;
    return $pid;
}

sub stop {
    my ($pid) = @_;
    kill 'TERM', $pid;
    for ( 1 .. 300 ) { return $? >> 8 if waitpid( $pid, POSIX::WNOHANG() ) == $pid; select undef, undef, undef, 0.1 }
    kill 'KILL', $pid;
    return -1;
}

sub sites_cmd {
    my (@args) = @_;
    local $ENV{PERL5LIB};
    delete $ENV{PERL5LIB};
    local @ENV{ keys %ENVS } = values %ENVS;
    local $ENV{LAZYSITE_ENGINE} = $image;
    my $cmd = join ' ', map {quotemeta} 'bash', "$pkg/lazysite-sites", @args;
    my $out = `$cmd 2>&1`;
    return ( $? >> 8, $out );
}

sub state_of { my ($n) = @_; my $s = slurp("$run/status/$n") // ''; return ( split /\t/, $s )[0] // '' }

sub wait_state {
    my ( $n, $want, $secs ) = @_;
    for ( 1 .. ( $secs // 180 ) * 10 ) { return 1 if state_of($n) eq $want; select undef, undef, undef, 0.1 }
    diag "site $n is '" . state_of($n) . "', not '$want'; the log:\n" . ( slurp("$t/run.log") // '' );
    return 0;
}

sub eventually {
    my ($code) = @_;
    for ( 1 .. 100 ) { return 1 if $code->(); select undef, undef, undef, 0.1 }
    return 0;
}

sub brief {
    my ( $name, $b ) = @_;
    spit( "$t/$name.json", encode_json($b) );
    return "$t/$name.json";
}

spit( "$sites/sites.conf", "# the sites\nalpha alpha.example.test www.alpha.example.test\n" );
my $ep = start();
ok( wait_state( 'alpha', 'serving' ), 'start: alpha serves' );

# ---- create ---------------------------------------------------------------------
my $b1 = brief( 'b1', { site_name => 'Cafe Roma', owner => 'kim',
        pages => [ { path => 'cafe.md', content => "---\ntitle: Cafe\n---\nHello.\n" } ] } );
my ( $rc, $out ) = sites_cmd( 'create', '--dry-run', 'beta', 'beta.example.test', $b1 );
is( $rc, 0, 'create --dry-run: exits 0' ) or diag $out;
like( $out, qr/dry run: would add beta on beta\.example\.test/, 'create --dry-run: says what it would add' );
ok( !-e "$sites/beta", 'create --dry-run: adds nothing' );
( $rc, $out ) = sites_cmd( 'create', 'beta', 'beta.example.test', $b1 );
is( $rc, 0, 'create: exits 0' ) or diag $out;
like( $out, qr/^beta\s+serving/m, 'create: the site was added and serves' );
like( $out, qr/made\s+page cafe\.md/, 'create: prints what it made' );
like( $out, qr{/claim\?u=kim}, 'create: the owner gets a link' );
is( slurp("$sites/beta/html/cafe.md"), "---\ntitle: Cafe\n---\nHello.\n", 'create: the page is in the site' );
like( slurp("$sites/beta/html-lazysite/lazysite.conf"), qr/^site_name: Cafe Roma$/m, 'create: and the name' );
( $rc, $out ) = sites_cmd( 'create', 'beta', 'beta.example.test', $b1 );
is( $rc, 0, 'create again: exits 0' ) or diag $out;
unlike( $out, qr/\bmade\b|claim\?/, 'create again: makes nothing and issues no second link' );
( $rc, $out ) = sites_cmd( 'create', 'beta', 'beta.example.test', brief( 'bad', { site_nam => 'x' } ) );
isnt( $rc, 0, 'create: a refused brief exits non-zero' );
like( $out, qr/was added and the brief was refused|key this tool does not know/, 'create: and says why' );
( $rc, $out ) = sites_cmd( 'create', 'gamma', 'gamma.example.test', brief( 'bad2', { site_nam => 'x' } ) );
isnt( $rc, 0, 'create: a refused brief for a new site exits non-zero' );
like( $out, qr/gamma was added and the brief was refused\. Fix the brief and run create again/, 'create: it says the site was added and the way on' );
( $rc, $out ) = sites_cmd( 'remove', 'gamma' );
is( $rc, 0, 'remove: the half-made site goes' );

# ---- export, and the site is let go again ------------------------------------------
( $rc, $out ) = sites_cmd( 'sysop', 'alpha', 'jo' );
like( $out, qr/Sysop account 'jo'/, 'alpha: an account, so there is something to carry' );
my $file = "$t/alpha.tar.gz";
( $rc, $out ) = sites_cmd( 'export', '--dry-run', 'alpha', $file );
is( $rc, 0, 'export --dry-run: exits 0' ) or diag $out;
like( $out, qr/carries: the accounts/, 'export --dry-run: lists what moves' );
ok( !-e $file && state_of('alpha') eq 'serving', 'export --dry-run: writes nothing, stops nothing' );
( $rc, $out ) = sites_cmd( 'export', 'alpha', $file );
is( $rc, 0, 'export: exits 0' ) or diag $out;
ok( -s $file, 'export: the package is there' );
ok( wait_state( 'alpha', 'serving' ), 'export: alpha serves again' );
like( slurp("$sites/sites.conf"), qr/^alpha /m, 'export: and is still listed' );

# ---- import ----------------------------------------------------------------------------
( $rc, $out ) = sites_cmd( 'import', 'delta', 'beta.example.test', $file );
isnt( $rc, 0, 'import: a domain another site has is refused' );
like( $out, qr/beta\.example\.test is already another site's domain/, 'import: saying which' );
( $rc, $out ) = sites_cmd( 'import', 'beta', 'beta9.example.test', $file );
isnt( $rc, 0, 'import: a name that is a site is refused' );
( $rc, $out ) = sites_cmd( 'import', 'delta', 'delta.example.test', $file );
is( $rc, 0, 'import: exits 0' ) or diag $out;
like( $out, qr/^delta\s+serving/m, 'import: the site serves' );
like( slurp("$sites/delta/html-lazysite/auth/users"), qr/^jo:/m, 'import: with the accounts it had' );
like( slurp("$sites/delta/html-lazysite/lazysite.conf"), qr/^site_name: delta\.example\.test$/m, 'import: named for its new host' );
ok( -f "$sites/delta/html/manager/index.md", 'import: and brought to the image like any site' );

# ---- move to a domain ----------------------------------------------------------------------
( $rc, $out ) = sites_cmd( 'move', 'delta', 'beta.example.test' );
isnt( $rc, 0, 'move: a host another site has is refused' );
( $rc, $out ) = sites_cmd( 'move', 'delta', 'delta.example.org' );
is( $rc, 0, 'move: exits 0' ) or diag $out;
like( slurp("$sites/sites.conf"), qr/^delta delta\.example\.org$/m, 'move: the site\'s main host is the new one' );
is( slurp("$sites/redirects.conf"), "delta.example.test delta.example.org\n", 'move: the old host is a redirect' );
like( slurp("$t/nginx.d/redirect-delta.example.test.conf"),
    qr/server_name delta\.example\.test;.*return 301 https:\/\/delta\.example\.org\$request_uri;/s, 'move: nginx answers it 301' );
like( slurp("$t/nginx.d/delta.conf"), qr/server_name delta\.example\.org;/, 'move: the site\'s own block names the new host' );
like( slurp("$sites/delta/html-lazysite/lazysite.conf"), qr/^site_url: \$\{REQUEST_SCHEME\}:\/\/delta\.example\.org$/m, 'move: and its conf' );
is( state_of('delta'), 'serving', 'move: the site serves' );
like( slurp("$sites/delta/html-lazysite/auth/users"), qr/^jo:/m, 'move: nothing else changed' );
( $rc, $out ) = sites_cmd( 'add', 'eps', 'delta.example.test' );
isnt( $rc, 0, 'add: a host that redirects is not given to another site' );
( $rc, $out ) = sites_cmd('redirects');
like( $out, qr/^delta\.example\.test\s+-> delta\.example\.org$/m, 'redirects: lists it' );

# ---- a move to a host the site does not serve on is put back -----------------------------------
my $conf_before = slurp("$sites/sites.conf");
my $lz_before   = slurp("$sites/delta/html-lazysite/lazysite.conf");
my $red_before  = slurp("$sites/redirects.conf");
spit( "$t/crash-delta", '' );
( $rc, $out ) = sites_cmd( 'move', 'delta', 'delta.example.net' );
isnt( $rc, 0, 'move: a site that does not serve on the new host is refused' );
like( $out, qr/did not serve on delta\.example\.net; it is back on delta\.example\.org/, 'move: and says it is back' );
is( slurp("$sites/sites.conf"),                          $conf_before, 'move refused: sites.conf is as it was' );
is( slurp("$sites/redirects.conf"),                      $red_before,  'move refused: so are the redirects' );
is( slurp("$sites/delta/html-lazysite/lazysite.conf"),   $lz_before,   'move refused: and the site\'s conf' );
unlink "$t/crash-delta";
( $rc, $out ) = sites_cmd( 'restart', 'delta' );
like( $out, qr/^delta\s+serving/m, 'move refused: the site comes back when the fault is gone' );

# ---- hand a site over: export with a new domain -------------------------------------------------
my $file2 = "$t/delta.tar.gz";
( $rc, $out ) = sites_cmd( 'export', 'delta', $file2, 'delta.example.com' );
is( $rc, 0, 'hand over: exits 0' ) or diag $out;
like( $out, qr/delta no longer serves here; delta\.example\.org redirect to delta\.example\.com/, 'hand over: says so' );
unlike( slurp("$sites/sites.conf"), qr/^delta /m, 'hand over: the site is out of sites.conf' );
like( slurp("$sites/redirects.conf"), qr/^delta\.example\.org delta\.example\.com$/m, 'hand over: its host redirects to the new domain' );
ok( -f "$t/nginx.d/redirect-delta.example.org.conf", 'hand over: nginx answers its old host with a redirect' );
ok( !-e "$t/nginx.d/delta.conf", 'hand over: and no longer serves the site' ) or diag "delta.conf: " . ( slurp("$t/nginx.d/delta.conf") // '' ) . "\nstatus: " . ( state_of('delta') ) . "\nlog:\n" . ( slurp("$t/run.log") // '' );
ok( -d "$sites/delta/html-lazysite", 'hand over: its folder is kept' );
ok( -s $file2, 'hand over: and the package is there' );

( $rc, $out ) = sites_cmd( 'redirect-remove', 'delta.example.org' );
is( $rc, 0, 'redirect-remove: exits 0' ) or diag $out;
ok( eventually( sub { !-e "$t/nginx.d/redirect-delta.example.org.conf" } ), 'redirect-remove: nginx stops answering it' );
( $rc, $out ) = sites_cmd( 'redirect-remove', 'nothere.example.test' );
isnt( $rc, 0, 'redirect-remove: a host that does not redirect is refused' );

is( stop($ep), 0, 'stop: SIGTERM ends the container cleanly' );
done_testing();

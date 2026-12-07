#!/usr/bin/perl
# SM1534 (ruling 341): a POOLED SITE'S EVERY DYNAMIC REQUEST ARRIVES AT THE FRONT DOOR, so the
# front door says what each surface is, and keeps a lane for pages.
#
# Two things the lazysite-fcgi template's move to the pool needs of the engine, neither visible
# to a test that reaches a surface one request at a time:
#
#   1. SCRIPT_NAME AND PATH_INFO. Behind a proxy the worker is handed the web server's idea of a
#      script (the rewritten URL, or the request path), not the CGI's. WebDAV builds every href
#      from SCRIPT_NAME and takes the resource from PATH_INFO; the Odoo endpoint scopes its
#      session cookie's Path to SCRIPT_NAME (SM1532). The front door knows which surface it
#      chose, so it sets both: /dav is SCRIPT_NAME=/dav with the rest of the path, decoded as a
#      web server decodes it; a named script is /cgi-bin/<name> with no PATH_INFO.
#
#   2. THE CAP ON CONCURRENT RELAYS (SM1512 R1). A relayed request (a form post, the manager API,
#      MCP, DAV) holds the worker that took it. With two workers, two slow relays leave no worker
#      for a page. RELAY_MAX (default WORKERS less one) is the most that run at once; the next is
#      answered 503 with Retry-After and never queued; a page is still answered meanwhile.
#
# The launcher is the real one (a pool of TWO workers), the surfaces are probes in a cgi-bin, and
# the slow probe waits for a file the test writes, so nothing here depends on a sleep.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use POSIX      ();
use File::Copy ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);
use MiniFcgi   qw(fcgi_request);

plan skip_all => 'FCGI.pm not installed (the pool needs it)' unless eval { require FCGI; 1 };
plan skip_all => 'FCGI::ProcManager not installed (the pool needs it)' unless eval { require FCGI::ProcManager; 1 };

my $root = repo_root();
my $site = site_tempdir();
( my $base = $site ) =~ s{/public_html\z}{};

sub spit {
    my ( $p, $t, $m ) = @_;
    make_path( $p =~ s{/[^/]+\z}{}r );
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $t;
    close $fh;
    chmod $m, $p if $m;
    return;
}
sub slurp { open my $fh, '<', $_[0] or return ''; local $/; return scalar <$fh> // '' }

spit( "$site/lazysite/lazysite.conf", "site_name: T\n" );
spit( "$site/index.md",               "---\ntitle: Home\n---\nHOME-BODY\n" );

my $cgi = "$base/cgi-bin";
make_path($cgi);
my $release = "$base/release";
my $started = "$base/slow-started";

# Probes, named as the front door's table names a surface (lazysite-<name>.pl).
my $ENVLINE = q{print "SN=$ENV{SCRIPT_NAME} PI=$ENV{PATH_INFO} RU=$ENV{REQUEST_URI} M=$ENV{REQUEST_METHOD}\n";};
for my $name (qw(lazysite-envprobe lazysite-dav)) {
    spit( "$cgi/$name.pl", "#!$^X\nprint \"Status: 200 OK\\r\\nContent-Type: text/plain\\r\\n\\r\\n\";\n$ENVLINE\n", 0755 );
}
spit( "$cgi/lazysite-slow.pl", <<"PERL", 0755 );
#!$^X
open my \$m, '>', '$started' or die; close \$m;
for ( 1 .. 300 ) { last if -e '$release'; select( undef, undef, undef, 0.05 ) }
print "Status: 200 OK\\r\\nContent-Type: text/plain\\r\\n\\r\\nSLOW-DONE\\n";
PERL

# A launcher and engine root as t/tools/790's start_real_pool lays them out.
my %live;
my $OWNER = $$;
sub start_pool {
    my (%env) = @_;
    my $dir    = "$base/pool" . ( keys(%live) + 1 );
    my $engine = "$dir/engine";
    my $sock   = "$dir/p.sock";
    make_path( "$engine/tools", $dir );
    File::Copy::copy( "$root/tools/lazysite-pool.pl", "$engine/tools/lazysite-pool.pl" );
    chmod 0755, "$engine/tools/lazysite-pool.pl";
    File::Copy::copy( "$root/tools/pool-limits.defaults", "$engine/tools/pool-limits.defaults" );    # the launcher's defaults go where it goes (n974)
    symlink( "$root/lib",                   "$engine/lib" );
    symlink( "$root/lazysite-processor.pl", "$engine/lazysite-processor.pl" );
    symlink( "$root/lazysite-processor",    "$engine/lazysite-processor" );
    spit( "$engine/SHARED-ENGINE", '' );
    my $pid = fork() // TestHelper::cannot_run("fork: $!");
    if ( !$pid ) {
        local %ENV = ( PATH => $ENV{PATH}, DOCROOT => $site, USER => scalar( getpwuid($<) ), WORKERS => 2,
            MAX_REQUESTS => 500, CGIBIN => $cgi, SOCKET => $sock, FRONT_DOOR => 1, %env );
        open STDOUT, '>', "$dir/pool.out" or exit 127;
        open STDERR, '>&', \*STDOUT or exit 127;
        setpgrp( 0, 0 );
        POSIX::close($_) for 3 .. 255;
        exec( $^X, "$engine/tools/lazysite-pool.pl", '--instance', 'probe', '--socket', $sock, '--run-dir', $dir ) or exit 127;
    }
    $live{$pid} = 1;
    for ( 1 .. 100 ) { last if -S $sock; select( undef, undef, undef, 0.05 ) }
    return ( $pid, $sock, "$dir/pool.out" );
}

# N909: stopping a pool never blocks: TERM to the group, a bounded poll, then KILL to the group.
sub stop_pool {
    my $pid = shift;
    delete $live{$pid};
    kill 'TERM', -$pid;
    my $gone = 0;
    for ( 1 .. 100 ) {
        my $k = waitpid( $pid, POSIX::WNOHANG() );
        if ( $k == $pid || $k < 0 ) { $gone = 1; last }
        select( undef, undef, undef, 0.1 );
    }
    kill 'KILL', -$pid;
    if ( !$gone ) {
        for ( 1 .. 50 ) {
            my $k = waitpid( $pid, POSIX::WNOHANG() );
            last if $k == $pid || $k < 0;
            select( undef, undef, undef, 0.1 );
        }
    }
    return;
}
END { stop_pool($_) for grep { $OWNER == $$ } keys %live }

sub ask {
    my ( $sock, $uri, %p ) = @_;
    my $r;
    for ( 1 .. 40 ) {
        $r = eval {
            fcgi_request( $sock, { REQUEST_METHOD => 'GET', REQUEST_URI => $uri, DOCUMENT_ROOT => $site, HTTP_HOST => 'site.test',
                    REMOTE_ADDR => '198.51.100.1', HTTP_USER_AGENT => 'Mozilla/5.0 RelayTest',
                    SCRIPT_NAME => '/lazysite-pool', QUERY_STRING => ( $uri =~ /\?(.*)\z/ ? $1 : '' ), %p } );
        };
        last if $r && length( $r->{stdout} // '' );
        select( undef, undef, undef, 0.25 );
    }
    return $r // { stdout => '', stderr => '' };
}

my ( $pid, $sock, $out ) = start_pool( RELAY_WAIT => 0 );    # no wait: the cap's own answer is what the first subtests read
ok( -S $sock, 'the pool (two workers, the front door on) is up' ) or TestHelper::cannot_run( 'no pool: ' . slurp($out) );

subtest 'a surface is told its own SCRIPT_NAME and PATH_INFO, not the proxy\'s' => sub {
    my $r = ask( $sock, '/cgi-bin/lazysite-envprobe.pl?x=1' );
    like( $r->{stdout}, qr{SN=/cgi-bin/lazysite-envprobe\.pl PI= RU=/cgi-bin/lazysite-envprobe\.pl\?x=1 }, 'a named script: SCRIPT_NAME is its own path, no PATH_INFO, REQUEST_URI as sent' )
        or diag $r->{stdout};

    my $d = ask( $sock, '/dav/content/a%20b.md?x=1', REQUEST_METHOD => 'PROPFIND' );
    like( $d->{stdout}, qr{SN=/dav PI=/content/a b\.md RU=/dav/content/a%20b\.md\?x=1 M=PROPFIND}, 'WebDAV: SCRIPT_NAME=/dav, the rest decoded in PATH_INFO, the method kept' )
        or diag $d->{stdout};
    my $root_dav = ask( $sock, '/dav', REQUEST_METHOD => 'PROPFIND' );
    like( $root_dav->{stdout}, qr{SN=/dav PI= }, '/dav alone: no PATH_INFO' ) or diag $root_dav->{stdout};
};

subtest 'RELAY_MAX: the relay beyond the cap (no wait) is 503 with Retry-After, and a page is answered meanwhile' => sub {
    unlink $release, $started;
    my $kid = fork() // TestHelper::cannot_run("fork: $!");
    if ( !$kid ) {
        my $r = ask( $sock, '/cgi-bin/lazysite-slow.pl' );
        spit( "$base/slow-answer", $r->{stdout} );
        POSIX::_exit(0);
    }
    for ( 1 .. 200 ) { last if -e $started; select( undef, undef, undef, 0.05 ) }
    ok( -e $started, 'a slow relay is running and holds its worker' ) or do { spit( $release, "x\n" ); waitpid $kid, 0; return };

    my $b = ask( $sock, '/cgi-bin/lazysite-envprobe.pl' );
    like( $b->{stdout}, qr{^Status: 503 }m, 'a second relay, with the default cap of one for two workers: 503' ) or diag $b->{stdout};
    like( $b->{stdout}, qr{^Retry-After: \d+\r?$}m, 'with Retry-After' );
    unlike( $b->{stdout}, qr/SN=/, 'and nothing was run' );

    my $page = ask( $sock, '/', REDIRECT_URL => '/' );
    like( $page->{stdout}, qr/HOME-BODY/, 'a page is answered while the relay runs: the lane is free' ) or diag $page->{stdout};

    spit( $release, "go\n" );
    waitpid $kid, 0;
    like( slurp("$base/slow-answer"), qr/SLOW-DONE/, 'the slow relay finished, unharmed' );

    my $c = ask( $sock, '/cgi-bin/lazysite-envprobe.pl' );
    like( $c->{stdout}, qr/SN=\/cgi-bin\/lazysite-envprobe\.pl/, 'and the slot is free again: the next relay runs' ) or diag $c->{stdout};
};

stop_pool($pid);

# Ruling 345: a request over the cap WAITS for a slot, bounded, before the 503.
subtest 'RELAY_WAIT: a request over the cap waits for a free slot and is served; one past the wait gets the 503' => sub {
    my ( $p4, $s4 ) = start_pool( RELAY_WAIT => 2 );
    ok( -S $s4, 'a pool with RELAY_WAIT=2 is up' );
    my $hold = sub {
        unlink $release, $started;
        my $k = fork() // TestHelper::cannot_run("fork: $!");
        if ( !$k ) { ask( $s4, '/cgi-bin/lazysite-slow.pl' ); POSIX::_exit(0) }
        for ( 1 .. 200 ) { last if -e $started; select( undef, undef, undef, 0.05 ) }
        return $k;
    };

    # The first finishes inside the wait: the second is served, and only after it.
    my $k = $hold->();
    my $w = fork() // TestHelper::cannot_run("fork: $!");
    if ( !$w ) {
        my $t0 = time;
        my $r = ask( $s4, '/cgi-bin/lazysite-envprobe.pl' );
        spit( "$base/waiter-answer", $r->{stdout} . "WAITED=" . ( time - $t0 ) . "\n" );
        POSIX::_exit(0);
    }
    select( undef, undef, undef, 0.6 );
    ok( !-e "$base/waiter-answer", 'the second request is waiting, not answered' );
    spit( $release, "go\n" );
    waitpid $k, 0;
    waitpid $w, 0;
    my $ans = slurp("$base/waiter-answer");
    like( $ans, qr/SN=\/cgi-bin\/lazysite-envprobe\.pl/, 'and it is served when the first finishes' ) or diag $ans;
    unlike( $ans, qr/Status: 503/, 'not refused' );
    unlink "$base/waiter-answer";

    # The first outlasts the wait: the second gets the 503 after about the wait.
    $k = $hold->();
    my $t0 = time;
    my $b = ask( $s4, '/cgi-bin/lazysite-envprobe.pl' );
    my $took = time - $t0;
    like( $b->{stdout}, qr{^Status: 503 }m, 'a request past the wait: 503' ) or diag $b->{stdout};
    like( $b->{stdout}, qr{^Retry-After: \d+}m, 'with Retry-After' );
    cmp_ok( $took, '>=', 1, 'after it waited' );
    cmp_ok( $took, '<=', 6, 'and only about the wait' );
    spit( $release, "go\n" );
    waitpid $k, 0;
    stop_pool($p4);
};

subtest 'RELAY_MAX=0 is no cap, and a value that is not a number is refused at start' => sub {
    unlink $release, $started;
    my ( $p2, $s2 ) = start_pool( RELAY_MAX => 0 );
    ok( -S $s2, 'a pool with RELAY_MAX=0 is up' );
    my $kid = fork() // TestHelper::cannot_run("fork: $!");
    if ( !$kid ) { ask( $s2, '/cgi-bin/lazysite-slow.pl' ); POSIX::_exit(0) }
    for ( 1 .. 200 ) { last if -e $started; select( undef, undef, undef, 0.05 ) }
    my $b = ask( $s2, '/cgi-bin/lazysite-envprobe.pl' );
    like( $b->{stdout}, qr/SN=\/cgi-bin/, 'a second relay runs beside the slow one' ) or diag $b->{stdout};
    spit( $release, "go\n" );
    waitpid $kid, 0;
    stop_pool($p2);

    my ( $p3, $s3, $o3 ) = start_pool( RELAY_MAX => 'lots' );
    for ( 1 .. 40 ) { last if slurp($o3) =~ /RELAY_MAX/; select( undef, undef, undef, 0.1 ) }
    like( slurp($o3), qr/RELAY_MAX=lots is not a whole number/, 'RELAY_MAX=lots is refused, naming the setting' );
    stop_pool($p3);
};

done_testing();

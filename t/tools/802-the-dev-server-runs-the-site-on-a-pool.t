#!/usr/bin/perl
# SM1529: tools/lazysite-server.pl --pool. For local development and labs: the
# server starts lazysite-pool.pl itself and hands it every request that would have
# run a perl. Held here, against a REAL pool (skipped where FCGI is not installed):
#   - a page is answered through the pool, and a missing page is a 404 from it
#   - with the pool killed, the next request is a 503 that names the pool as down
#     (and the page is NOT rendered some other way)
#   - the server's exit (TERM, INT, HUP) leaves no pool process, no socket, no run dir -
#     and that holds when the pool is already dead (the field case: the pool's
#     status was taken by the server's own child reaper, so the stop waited its
#     full ten seconds) and when the signal comes twice
#   - a CGI the pool's front door relays (the Odoo endpoint) sees the server's
#     development environment (PERL5LIB, SSL_CERT_FILE, ...) and never an
#     identity variable
#   - the help says --pool is local development only; without it the server is the
#     server it was (the option is refused by a server that does not have it)
# Every wait is bounded; every process started is stopped on every path, the END
# block included.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp ();
use IO::Socket::INET;
use IO::Select;
use POSIX ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root setup_test_site site_tempdir run_child);

eval { require FCGI; 1 } or plan skip_all => 'the perl FCGI module is not installed, so no real pool can run';

my $root = repo_root();
( my $tmp = site_tempdir() ) =~ s{/public_html\z}{};
my ( @servers, @pools );    # process-group leaders to stop in END

END {
    local $?;    # the waits below must not change the test's exit status
    kill 'KILL', -$_ for grep { defined } @servers, @pools;
    kill 'KILL', $_  for grep { defined } @servers;
    while ( waitpid( -1, POSIX::WNOHANG() ) > 0 ) { }
}

sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }
sub nap   { select( undef, undef, undef, $_[0] ) }

our %SERVER_ENV;                # set in the server's environment, per start
our $SERVER_SCRIPT;             # a copy of the server to run instead of the tree's own
my $n = 0;
sub new_site {
    my $doc = "$tmp/site" . ++$n . "/public_html";
    make_path($doc);
    setup_test_site($doc);
    open my $fh, '>', "$doc/hello.md" or die $!;
    print {$fh} "---\ntitle: Hello\n---\nPOOL-PAGE-MARKER\n";
    close $fh;
    return $doc;
}

sub free_port {
    my $s = IO::Socket::INET->new( Listen => 1, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp' ) or die "port: $!";
    my $p = $s->sockport;
    close $s;
    return $p;
}

# Start the server in its own process group; wait (bounded) for the banner's end.
sub start_server {
    my (@args) = @_;
    my $doc  = new_site();
    my $port = free_port();
    my $out  = "$tmp/server$n.out";
    my $pid  = fork() // die "fork: $!";
    if ( !$pid ) {
        setpgrp( 0, 0 );
        open STDIN,  '<',  '/dev/null' or POSIX::_exit(127);
        open STDOUT, '>',  $out        or POSIX::_exit(127);
        open STDERR, '>&', \*STDOUT    or POSIX::_exit(127);
        POSIX::close($_) for 3 .. 255;
        $ENV{$_} = $SERVER_ENV{$_} for keys %SERVER_ENV;
        exec( $^X, $SERVER_SCRIPT // "$root/tools/lazysite-server.pl", '--port', $port, '--docroot', $doc, @args ) or POSIX::_exit(127);
    }
    push @servers, $pid;
    my $up = 0;
    for ( 1 .. 300 ) {    # 60 s
        my $t = slurp($out);
        if ( $t =~ /Press Ctrl\+C/ ) { $up = 1; last }
        last if waitpid( $pid, POSIX::WNOHANG() ) == $pid;
        nap(0.2);
    }
    my $text = slurp($out);
    my %s = ( pid => $pid, port => $port, doc => $doc, out => $out, up => $up, text => $text );
    if ( $text =~ /pool:\s+pid (\d+), socket (\S+), output (\S+)/ ) {
        @s{qw(pool_pid sock pool_out)} = ( $1, $2, $3 );
        push @pools, $1;
        ( $s{rundir} = $2 ) =~ s{/[^/]+\z}{};
    }
    return \%s;
}

# One bounded HTTP/1.0 GET: ( status line, headers+body ).
sub http_get {
    my ( $port, $path ) = @_;
    my $c = IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $port, Proto => 'tcp', Timeout => 10 ) or return ( "connect: $!", '' );
    print {$c} "GET $path HTTP/1.0\r\nHost: localhost\r\n\r\n";
    my ( $buf, $sel, $until ) = ( '', IO::Select->new($c), time + 30 );
    while ( time < $until ) {
        next unless $sel->can_read(1);
        my $r = sysread( $c, my $chunk, 65536 );
        last unless $r;
        $buf .= $chunk;
    }
    close $c;
    my ($status) = $buf =~ m{\AHTTP/1\.[01] (\d+)};
    return ( $status // 0, $buf );
}

# Stop the server by signal and wait (bounded) for it to be gone.
sub stop_server {
    my ( $s, $sig ) = @_;
    kill $sig, $s->{pid};
    for ( 1 .. 300 ) {    # 30 s: the server's own wait for the pool is 10 s
        return 1 if waitpid( $s->{pid}, POSIX::WNOHANG() ) == $s->{pid};
        nap(0.1);
    }
    return 0;
}

# As stop_server, and how long the server took: ( exited, seconds ).
sub stop_server_timed {
    my ( $s, @sigs ) = @_;
    my $t0 = time;
    kill $sigs[0], $s->{pid};
    my $second = $sigs[1];
    for ( 1 .. 300 ) {
        if ( defined $second && $_ == 20 ) { kill $second, $s->{pid}; undef $second }    # 2 s on
        return ( 1, time - $t0 ) if waitpid( $s->{pid}, POSIX::WNOHANG() ) == $s->{pid};
        nap(0.1);
    }
    return ( 0, time - $t0 );
}

sub pool_gone {
    my ($s) = @_;
    return ( !kill( 0, -$s->{pool_pid} ) && !-e $s->{sock} && !-d $s->{rundir} ) ? 1 : 0;
}

# --- the help ---
{
    my $r = run_child( [ $^X, "$root/tools/lazysite-server.pl", '--help' ], stderr => 'merge' );
    like( $r->{out}, qr/--pool\b.*?LOCAL DEVELOPMENT ONLY/s, 'the help lists --pool and says it is for local development only' );
}

# --- a page through a real pool, a 404 from it, and the pool's exit with the server ---
my $live = start_server('--pool');
ok( $live->{up}, 'the server with --pool came up' ) or TestHelper::cannot_run( "no server:\n" . $live->{text} );
ok( defined $live->{pool_pid}, 'it reports the pool it started' ) or TestHelper::cannot_run( $live->{text} );
ok( -S $live->{sock}, 'the pool\'s socket exists' );
is( ( stat $live->{rundir} )[2] & 07777, 0700, 'in a private (0700) run directory' );
ok( kill( 0, $live->{pool_pid} ), 'and the pool is running' );

{
    my ( $st, $raw ) = http_get( $live->{port}, '/hello' );
    is( $st, 200, 'a page is answered' );
    like( $raw, qr/POOL-PAGE-MARKER/, 'with the page rendered' );
    my ( $s404, $raw404 ) = http_get( $live->{port}, '/nothing-here' );
    is( $s404, 404, 'a missing page is a 404 (the engine\'s answer, via the pool)' );
}

# Kill the pool - the whole group, so no worker keeps listening - and ask again.
{
    kill 'KILL', -$live->{pool_pid};
    my ( $st, $raw ) = ( 0, '' );
    for ( 1 .. 100 ) {    # 10 s for the death to be seen
        ( $st, $raw ) = http_get( $live->{port}, '/hello' );
        last if $st == 503;
        nap(0.1);
    }
    is( $st, 503, 'with the pool killed, the next request is a 503' );
    like( $raw, qr/the pool is down/, 'whose body says the pool is down' );
    like( $raw, qr/\Q$live->{pool_out}\E/, 'and names the pool\'s output file' );
    unlike( $raw, qr/POOL-PAGE-MARKER/, 'the page is not rendered some other way' );
    my ( $again, undef ) = http_get( $live->{port}, '/hello' );
    is( $again, 503, 'and it stays a 503' );
}
ok( stop_server( $live, 'TERM' ), 'TERM ends a server whose pool is already dead' );
ok( !-d $live->{rundir}, 'and its run directory is gone' );

# --- the server's exit takes the pool with it ---
for my $sig (qw(TERM INT)) {
    my $s = start_server('--pool');
    ok( $s->{up} && defined $s->{pool_pid}, "$sig: a server with a pool came up" ) or TestHelper::cannot_run( $s->{text} );
    my ( $st, undef ) = http_get( $s->{port}, '/hello' );
    is( $st, 200, "$sig: and answers through the pool" );
    ok( kill( 0, -$s->{pool_pid} ), "$sig: the pool's group has processes" );
    ok( stop_server( $s, $sig ), "$sig: the server exits" );
    ok( pool_gone($s), "$sig: no pool process, no socket and no run directory is left" )
        or diag "group alive: " . ( kill( 0, -$s->{pool_pid} ) ? 1 : 0 ) . ", socket: " . ( -e $s->{sock} ? 1 : 0 );
}

# --- HUP stops the server and the pool as TERM and INT do ---
{
    my $s = start_server('--pool');
    ok( $s->{up} && defined $s->{pool_pid}, 'HUP: a server with a pool came up' ) or TestHelper::cannot_run( $s->{text} );
    ok( stop_server( $s, 'HUP' ), 'HUP: the server exits' );
    ok( pool_gone($s), 'HUP: no pool process, no socket and no run directory is left' )
        or diag "group alive: " . ( kill( 0, -$s->{pool_pid} ) ? 1 : 0 ) . ", socket: " . ( -e $s->{sock} ? 1 : 0 );
}

# --- the field case: the pool died, a request was answered 503, then the server is stopped ---
# The server's child reaper took the dead pool's status, so the stop never saw it exit
# and waited its full ten seconds; a caller that gave up before that left the run
# directory behind. The stop is prompt when there is nothing to wait for, and a signal
# repeated while it runs does not cut it short.
for my $sigs ( [ 'TERM' ], [ 'INT' ], [ 'HUP' ], [ 'TERM', 'TERM' ] ) {
    my $label = 'pool dead, then ' . join( ' and ', @$sigs );
    my $s = start_server('--pool');
    ok( $s->{up} && defined $s->{pool_pid}, "$label: a server with a pool came up" ) or TestHelper::cannot_run( $s->{text} );
    kill 'KILL', -$s->{pool_pid};
    my $st = 0;
    for ( 1 .. 100 ) {
        ( $st, undef ) = http_get( $s->{port}, '/hello' );
        last if $st == 503;
        nap(0.1);
    }
    is( $st, 503, "$label: the dead pool is a 503" );
    http_get( $s->{port}, '/hello' );    # one more connection: the server's reaper runs at each accept
    my ( $ok, $secs ) = stop_server_timed( $s, @$sigs );
    ok( $ok, "$label: the server exits" );
    cmp_ok( $secs, '<=', 5, "$label: promptly (it was not waiting for a pool that is already gone)" );
    ok( pool_gone($s), "$label: and no run directory is left" ) or diag "waited ${secs}s";
}

# --- the Odoo endpoint call under --pool has the server's development environment ---
# The pool's workers run with the FastCGI parameters as their whole environment, so a
# CGI the front door relays sees nothing the server's own environment held unless the
# server hands it over as parameters. The endpoint is a stand-in in a throwaway engine
# root (a copy of the server beside links to the tree), so the shipped endpoint is
# never replaced and nothing here reaches an Odoo.
{
    my $eroot = "$tmp/engine-root";
    make_path("$eroot/tools");
    opendir my $dh, $root or die "$root: $!";
    for my $e ( grep { !/\A\.\.?\z/ && $_ ne 'tools' && $_ ne 'lazysite-odoo.pl' && $_ ne '.git' } readdir $dh ) {
        symlink( "$root/$e", "$eroot/$e" ) or die "link $e: $!";
    }
    closedir $dh;
    opendir $dh, "$root/tools" or die $!;
    for my $e ( grep { !/\A\.\.?\z/ && $_ ne 'lazysite-server.pl' } readdir $dh ) {
        symlink( "$root/tools/$e", "$eroot/tools/$e" ) or die "link tools/$e: $!";
    }
    closedir $dh;
    require File::Copy;
    File::Copy::copy( "$root/tools/lazysite-server.pl", "$eroot/tools/lazysite-server.pl" ) or die "copy: $!";
    chmod 0755, "$eroot/tools/lazysite-server.pl";
    open my $so, '>', "$eroot/lazysite-odoo.pl" or die $!;
    print {$so} <<'STANDIN';
#!/usr/bin/perl
# TEST STAND-IN for the Odoo endpoint: answers with the environment it was run with.
print "Status: 200 OK\r\nContent-Type: text/plain\r\n\r\n";
print "ENV-$_=" . ( $ENV{$_} // '<unset>' ) . "\n"
    for qw(SSL_CERT_FILE SSL_CERT_DIR PERL5LIB LAZYSITE_EXTENSION_DIRS LAZYSITE_CACHE_DIR
           LAZYSITE_DEV_SERVER LAZYSITE_LOG_LEVEL REMOTE_USER HTTP_X_REMOTE_USER SM_IDENTITY);
STANDIN
    close $so;
    chmod 0755, "$eroot/lazysite-odoo.pl";

    my $extdir = "$tmp/ext-dir";
    make_path($extdir);
    local $SERVER_SCRIPT = "$eroot/tools/lazysite-server.pl";
    local %SERVER_ENV = (
        SSL_CERT_FILE   => '/nonexistent/test-ca.pem',
        PERL5LIB        => '/nonexistent/test-lib',
        LAZYSITE_CACHE_DIR => '/nonexistent/test-cache',
        REMOTE_USER     => 'someone',
        SM_IDENTITY     => 'nobody',
    );
    delete $ENV{SSL_CERT_DIR};
    for my $mode ( 'pool', 'ordinary' ) {
        my $s = start_server( $mode eq 'pool' ? '--pool' : (), '--extensions', $extdir );
        ok( $s->{up}, "$mode: the server came up" ) or TestHelper::cannot_run( $s->{text} );
        my ( $st, $raw ) = http_get( $s->{port}, '/cgi-bin/lazysite-odoo.pl' );
        is( $st, 200, "$mode: the endpoint call is answered" ) or diag $raw;
        like( $raw, qr{^ENV-SSL_CERT_FILE=/nonexistent/test-ca\.pem$}m, "$mode: the endpoint sees the server's SSL_CERT_FILE" );
        like( $raw, qr{^ENV-PERL5LIB=\S*/nonexistent/test-lib}m, "$mode: and its PERL5LIB" );
        like( $raw, qr{^ENV-LAZYSITE_EXTENSION_DIRS=\Q$extdir\E}m, "$mode: and its LAZYSITE_EXTENSION_DIRS" );
        like( $raw, qr{^ENV-LAZYSITE_DEV_SERVER=1$}m, "$mode: and LAZYSITE_DEV_SERVER" );
        like( $raw, qr{^ENV-LAZYSITE_CACHE_DIR=/nonexistent/test-cache$}m, "$mode: and its LAZYSITE_CACHE_DIR" );
        like( $raw, qr{^ENV-SSL_CERT_DIR=<unset>$}m, "$mode: a variable the server does not have is not passed" );
        like( $raw, qr{^ENV-REMOTE_USER=<unset>$}m, "$mode: REMOTE_USER is not passed" ) if $mode eq 'pool';
        like( $raw, qr{^ENV-SM_IDENTITY=<unset>$}m, "$mode: nothing outside the named list is passed" ) if $mode eq 'pool';
        ok( stop_server( $s, 'TERM' ), "$mode: the server stops" );
    }
}

# --- a pool that cannot start refuses the server, naming its output ---
{
    # The pool is run as the user running the server; an unreadable processor
    # is not what is tested, a missing FCGI is not reachable here. A docroot that
    # is not a directory is the server's own refusal, before any pool starts.
    my $r = run_child( [ $^X, "$root/tools/lazysite-server.pl", '--pool', '--docroot', "$tmp/none" ], stderr => 'merge' );
    isnt( $r->{status}, 0, 'a missing docroot under --pool still refuses to start' );
    unlike( $r->{out}, qr/pool:\s+pid/, 'and starts no pool' );
}

# --- and without --pool nothing is started ---
{
    my $s = start_server();
    ok( $s->{up}, 'the server without --pool comes up' ) or TestHelper::cannot_run( $s->{text} );
    unlike( $s->{text}, qr/pool:/, 'and starts no pool' );
    my ( $st, $raw ) = http_get( $s->{port}, '/hello' );
    is( $st, 200, 'and answers a page as before' );
    like( $raw, qr/POOL-PAGE-MARKER/, 'rendered' );
    ok( stop_server( $s, 'TERM' ), 'and stops' );
}

done_testing;

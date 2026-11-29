#!/usr/bin/perl
# SM1529: tools/lazysite-server.pl --pool. For local development and labs: the
# server starts lazysite-pool.pl itself and hands it every request that would have
# run a perl. Held here, against a REAL pool (skipped where FCGI is not installed):
#   - a page is answered through the pool, and a missing page is a 404 from it
#   - with the pool killed, the next request is a 503 that names the pool as down
#     (and the page is NOT rendered some other way)
#   - the server's exit (TERM, INT) leaves no pool process, no socket, no run dir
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
        exec( $^X, "$root/tools/lazysite-server.pl", '--port', $port, '--docroot', $doc, @args ) or POSIX::_exit(127);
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
ok( $live->{up}, 'the server with --pool came up' ) or BAIL_OUT( "no server:\n" . $live->{text} );
ok( defined $live->{pool_pid}, 'it reports the pool it started' ) or BAIL_OUT( $live->{text} );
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
    ok( $s->{up} && defined $s->{pool_pid}, "$sig: a server with a pool came up" ) or BAIL_OUT( $s->{text} );
    my ( $st, undef ) = http_get( $s->{port}, '/hello' );
    is( $st, 200, "$sig: and answers through the pool" );
    ok( kill( 0, -$s->{pool_pid} ), "$sig: the pool's group has processes" );
    ok( stop_server( $s, $sig ), "$sig: the server exits" );
    ok( pool_gone($s), "$sig: no pool process, no socket and no run directory is left" )
        or diag "group alive: " . ( kill( 0, -$s->{pool_pid} ) ? 1 : 0 ) . ", socket: " . ( -e $s->{sock} ? 1 : 0 );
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
    ok( $s->{up}, 'the server without --pool comes up' ) or BAIL_OUT( $s->{text} );
    unlike( $s->{text}, qr/pool:/, 'and starts no pool' );
    my ( $st, $raw ) = http_get( $s->{port}, '/hello' );
    is( $st, 200, 'and answers a page as before' );
    like( $raw, qr/POOL-PAGE-MARKER/, 'rendered' );
    ok( stop_server( $s, 'TERM' ), 'and stops' );
}

done_testing;

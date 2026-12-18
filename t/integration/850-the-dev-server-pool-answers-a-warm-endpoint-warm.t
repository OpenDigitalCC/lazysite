#!/usr/bin/perl
# SM1576 (step 3): THE DEV SERVER'S --pool STARTS THE WARM-FORK PARENT OF EVERY WARM
# ENDPOINT THE SITE'S EXTENSIONS DECLARE, AND NAMES NO EXTENSION.
#
# The dev server's default path runs the endpoint as a program per request, like a
# plain CGI. With --pool the pool's front door tries a warm-fork parent first, and
# nothing started one (only lazysited does). The server now starts the parents, from
# the site's hook index (hooks.endpoints, warm: 1), with Lazysite::WarmFork::Launch,
# and stops them with the pool. Held here against a REAL pool and a REAL parent, with
# a stand-in endpoint (lazysite-fake.pl, in a throwaway engine root) and the hook index
# written by hand in a temporary tree; local sockets only, nothing outside the tempdir:
#   - with --pool a call is answered by a fresh child of the parent, not by a fork
#     and exec of the pool's worker
#   - with the parent stopped, the same call is answered as before (a program per call)
#   - without --pool no parent starts, no socket exists, and the call is answered
#   - stopping the server stops the parent and removes its socket
#   - a site whose extension is not enabled gets no parent
# Every wait is bounded; every process started is stopped by pid or group, the END
# block included.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Copy ();
use IO::Socket::INET;
use IO::Select;
use POSIX ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root setup_test_site site_tempdir);

my $root = repo_root();
( my $tmp = site_tempdir() ) =~ s{/public_html\z}{};
my ( @servers, @pools, @parents );

END {
    local $?;
    kill 'KILL', -$_ for grep { defined } @servers, @pools;
    kill 'KILL', $_  for grep { defined } @servers, @parents;
    while ( waitpid( -1, POSIX::WNOHANG() ) > 0 ) { }
}

sub slurp { open my $fh, '<', $_[0] or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }
sub nap   { select( undef, undef, undef, $_[0] ) }

# The engine root: the tree linked, with a copy of the server and the stand-in endpoint.
my $eroot = "$tmp/engine-root";
make_path("$eroot/tools");
opendir my $dh, $root or die "$root: $!";
for my $e ( grep { !/\A\.\.?\z/ && $_ ne 'tools' && $_ ne '.git' } readdir $dh ) {
    symlink( "$root/$e", "$eroot/$e" ) or die "link $e: $!";
}
closedir $dh;
opendir $dh, "$root/tools" or die $!;
for my $e ( grep { !/\A\.\.?\z/ && $_ ne 'lazysite-server.pl' } readdir $dh ) {
    symlink( "$root/tools/$e", "$eroot/tools/$e" ) or die "link tools/$e: $!";
}
closedir $dh;
File::Copy::copy( "$root/tools/lazysite-server.pl", "$eroot/tools/lazysite-server.pl" ) or die "copy: $!";
chmod 0755, "$eroot/tools/lazysite-server.pl";
open my $so, '>', "$eroot/lazysite-fake.pl" or die $!;
print {$so} <<'STANDIN';
#!/usr/bin/perl
# TEST STAND-IN for a warm endpoint: says its pid and its parent's.
use strict;
use warnings;
exit main() if !caller;
sub main {
    binmode STDOUT;
    print "Status: 200 OK\r\nContent-Type: text/plain\r\n\r\n";
    print "FAKE pid=$$ ppid=" . getppid() . "\n";
    return 0;
}
1;
STANDIN
close $so;
chmod 0755, "$eroot/lazysite-fake.pl";

my $n = 0;

# A site whose hook index declares the warm endpoint; `$enabled` says whether its
# extension is on.
sub new_site {
    my ($enabled) = @_;
    my $doc = "$tmp/s" . ++$n . "/public_html";
    make_path($doc);
    setup_test_site($doc);
    open my $fh, '>>', "$doc/lazysite/lazysite.conf" or die $!;
    print {$fh} "extensions:\n  - extensions/fake.pl\n" if $enabled;
    close $fh;
    open my $ix, '>', "$doc/lazysite/extensions.index.json" or die $!;
    print {$ix} '{"format":1,"extensions":{"fake":{"key":"extensions/fake.pl","hooks":{"endpoints":[{"script":"lazysite-fake.pl","warm":1,"preload":[]}]}}}}';
    close $ix;
    return $doc;
}

sub free_port {
    my $s = IO::Socket::INET->new( Listen => 1, LocalAddr => '127.0.0.1', LocalPort => 0, Proto => 'tcp' ) or die "port: $!";
    my $p = $s->sockport;
    close $s;
    return $p;
}

sub start_server {
    my ( $enabled, @args ) = @_;
    my $doc  = new_site($enabled);
    my $port = free_port();
    my $out  = "$tmp/server$n.out";
    my $pid  = fork() // die "fork: $!";
    if ( !$pid ) {
        setpgrp( 0, 0 );
        open STDIN,  '<',  '/dev/null' or POSIX::_exit(127);
        open STDOUT, '>',  $out        or POSIX::_exit(127);
        open STDERR, '>&', \*STDOUT    or POSIX::_exit(127);
        POSIX::close($_) for 3 .. 255;
        exec( $^X, "$eroot/tools/lazysite-server.pl", '--port', $port, '--docroot', $doc, @args ) or POSIX::_exit(127);
    }
    push @servers, $pid;
    my $up = 0;
    for ( 1 .. 300 ) {    # 60 s
        if ( slurp($out) =~ /Press Ctrl\+C/ ) { $up = 1; last }
        last if waitpid( $pid, POSIX::WNOHANG() ) == $pid;
        nap(0.2);
    }
    my $text = slurp($out);
    my %s = ( pid => $pid, port => $port, doc => $doc, out => $out, up => $up, text => $text );
    if ( $text =~ /pool:\s+pid (\d+), socket (\S+)/ ) { $s{pool_pid} = $1; push @pools, $1 }
    if ( $text =~ /warm:\s+lazysite-fake\.pl: pid (\d+), socket (\S+)/ ) { @s{qw(parent_pid sock)} = ( $1, $2 ); push @parents, $1 }
    return \%s;
}

sub http_get {
    my ( $port, $path ) = @_;
    my $c = IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $port, Proto => 'tcp', Timeout => 10 ) or return ( 0, "connect: $!" );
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

sub fake_call {
    my ($s) = @_;
    my ( $st, $raw ) = http_get( $s->{port}, '/cgi-bin/lazysite-fake.pl' );
    my ( $pid, $ppid ) = $raw =~ /FAKE pid=(\d+) ppid=(\d+)/;
    return ( $st, $pid, $ppid, $raw );
}

sub stop_server {
    my ($s) = @_;
    kill 'TERM', $s->{pid};
    for ( 1 .. 300 ) {
        return 1 if waitpid( $s->{pid}, POSIX::WNOHANG() ) == $s->{pid};
        nap(0.1);
    }
    return 0;
}

# --- with --pool: a parent starts, and a call is answered by a child of it ---
{
    my $s = start_server( 1, '--pool' );
    ok( $s->{up} && defined $s->{pool_pid}, 'the server with --pool came up' ) or TestHelper::cannot_run( $s->{text} );
    ok( defined $s->{parent_pid}, 'it reports the warm-fork parent it started' ) or TestHelper::cannot_run( $s->{text} );
    like( $s->{sock}, qr{/lazysite/run/fake-endpoint\.sock\z}, 'on the socket the pool\'s worker looks for' );
    ok( -S $s->{sock}, 'the socket exists' );
    ok( kill( 0, $s->{parent_pid} ), 'and the parent is running' );
    is( ( stat $s->{sock} )[2] & 07777, 0600, 'the socket is the user\'s alone' );

    my ( $st, $pid, $ppid, $raw ) = fake_call($s);
    is( $st, 200, 'a call to the endpoint is answered' ) or diag $raw;
    is( $ppid, $s->{parent_pid}, 'by a fresh child of the parent, not by a fork and exec of the pool\'s worker' );
    isnt( $pid, $s->{parent_pid}, '...and a new process each time' );
    my ( undef, $pid2, $ppid2 ) = fake_call($s);
    is( $ppid2, $s->{parent_pid}, 'the next call is a child of the same parent' );
    isnt( $pid2, $pid, '...and another process' );

    # The parent stopped: the call is answered as before, by a program of its own.
    kill 'TERM', $s->{parent_pid};
    my $gone = 0;
    for ( 1 .. 100 ) {
        http_get( $s->{port}, '/hello' );    # the server reaps its children at each accept
        if ( !kill( 0, $s->{parent_pid} ) ) { $gone = 1; last }
        nap(0.1);
    }
    ok( $gone, 'the parent is stopped (by its pid)' );
    my ( $st3, $pid3, $ppid3, $raw3 ) = fake_call($s);
    is( $st3, 200, 'with the parent stopped the call is still answered' ) or diag $raw3;
    ok( defined $ppid3 && $ppid3 != $s->{parent_pid}, '...by a program the pool started, as before' );

    ok( stop_server($s), 'the server stops on TERM' );
    ok( !-S $s->{sock}, 'and its parent\'s socket is removed' );
}

# --- stopping the server stops the parent and removes its socket ---
{
    my $s = start_server( 1, '--pool' );
    ok( $s->{up} && defined $s->{parent_pid}, 'a second server with --pool came up with a parent' ) or TestHelper::cannot_run( $s->{text} );
    my $pp = $s->{parent_pid};
    ok( kill( 0, $pp ), 'the parent runs' );
    ok( stop_server($s), 'the server stops' );
    my $gone = 0;
    for ( 1 .. 100 ) { if ( !kill( 0, $pp ) ) { $gone = 1; last } nap(0.1) }
    ok( $gone, 'the parent it started is gone with it' );
    ok( !-e $s->{sock}, 'and its socket is removed' );
}

# --- the extension off: no parent ---
{
    my $s = start_server( 0, '--pool' );
    ok( $s->{up} && defined $s->{pool_pid}, 'a server with --pool and the extension off came up' ) or TestHelper::cannot_run( $s->{text} );
    unlike( $s->{text}, qr/warm:/, 'it starts no parent' );
    ok( !-e "$s->{doc}/lazysite/run/fake-endpoint.sock", 'and there is no socket' );
    ok( stop_server($s), 'and stops' );
}

# --- without --pool: no parent, the call is a program per request ---
{
    my $s = start_server( 1 );
    ok( $s->{up}, 'the server without --pool came up' ) or TestHelper::cannot_run( $s->{text} );
    unlike( $s->{text}, qr/warm:|pool:/, 'it starts no pool and no parent' );
    ok( !-e "$s->{doc}/lazysite/run/fake-endpoint.sock", 'and there is no socket' );
    my ( $st, $pid, $ppid, $raw ) = fake_call($s);
    is( $st, 200, 'the call is answered' ) or diag $raw;
    ok( defined $pid, 'by the endpoint run as a program' );
    ok( stop_server($s), 'and the server stops' );
}

done_testing;

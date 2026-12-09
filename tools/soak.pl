#!/usr/bin/perl
# tools/soak.pl - the load and soak driver (SM1555, SM1551 part 2).
#
# RUN IT THROUGH tools/soak.sh, which refuses a real soak on a shared host (ai-dev), constrains the
# run, and is the only thing that sets SOAK_CONSTRAINED. Run bare it refuses.
#
# It builds a real install in a temporary directory (tools/lib/InstallRig.pm, the site and pool the
# bench uses too): the pool launcher with the front door on, and nginx in front of it with the shipped
# one-rule vhost. For --seconds it sends --concurrency clients' requests over the page, static, API,
# form and WebDAV surfaces. Meanwhile, at seeded-random intervals, it
#   term     sends TERM to one pool worker (the manager respawns it),
#   restart  stops the pool and starts it again,
#   timeout  sends a request that times out (a request begun and never finished, and one the client
#            gives up on),
# and each disruption opens a window (kind, start, end) that is logged on stderr.
#
# What it checks (tools/lib/SoakCheck.pm decides the first three):
#   - every request is answered;
#   - every answer is right for its URL: the status and a body marker the soak knows in advance;
#   - no answer is a 5xx outside a window a disruption opened;
#   - at the end no process of the install is left (its process group, and any process whose command
#     line names the install's directory) and no worker holds more memory than the pool's limit
#     (tools/pool-limits.defaults).
#
#   tools/soak.sh [--seconds N] [--concurrency N] [--seed N] [--log FILE] [--dry-run]
#
# --dry-run is the one mode a shared host may run: concurrency 1, at most 10 seconds, a pause between
# requests. Output: one summary line, the first 5 failures in full, then the log line
# `soak/soak .. ok N ms` that tools/test-history.pl record-log reads. Exit 0 PASS, 1 FAIL, 2 a
# refusal or a set-up failure.
use strict;
use warnings;
use Time::HiRes      qw(time sleep);
use File::Temp       qw(tempdir);
use File::Path       qw(make_path);
use JSON::PP         qw(encode_json decode_json);
use Getopt::Long     ();
use IO::Socket::INET ();
use IO::Handle       ();
use POSIX            ();
use MIME::Base64     ();
use FindBin;

BEGIN {
    # Locate the Lazysite module tree relative to this script (run-in-place,
    # tar and Hestia installs), falling back to the system @INC (package
    # installs). No configuration needed.
    require Cwd;
    require File::Basename;
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib" ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
}

( my $ROOT = $FindBin::Bin ) =~ s{/tools\z}{};
use lib "$FindBin::Bin/lib";
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../t/lib";
use InstallRig qw(build_site start_pool stop_pool pool_limits children_of start_front stop_front put);
use SoakCheck            qw(check over_memory summary_line log_text);
use SocketRead           ();
use Lazysite::Extensions qw(extensions_dir);

my %opt = ( seconds => 1200, concurrency => 8, seed => undef, log => '', dry => 0 );
Getopt::Long::GetOptions(
    'seconds=i'     => \$opt{seconds},
    'concurrency=i' => \$opt{concurrency},
    'seed=i'        => \$opt{seed},
    'log=s'         => \$opt{log},
    'dry-run'       => \$opt{dry},
    'help'          => sub { print "see the header of tools/soak.pl\n"; exit 0 },
) or exit 2;

sub refuse {
    print {*STDERR} "soak: @_\n";
    exit 2;
}

my $mode = $ENV{SOAK_CONSTRAINED} // '';
refuse('run this through tools/soak.sh, which refuses a shared host and constrains the run. Run bare it would be an unbounded load.')
    unless $mode eq 'dry' || $mode eq 'real';
refuse('--dry-run and the wrapper disagree: run this through tools/soak.sh') if ( $mode eq 'dry' ) != ( $opt{dry} ? 1 : 0 );
refuse('--seconds must be 1 or more')     unless $opt{seconds} >= 1;
refuse('--concurrency must be 1 or more') unless $opt{concurrency} >= 1;

# The dry run is the one mode a shared host may run: one request at a time, ten seconds at most.
my $PAUSE = 0;
if ( $opt{dry} ) {
    $opt{concurrency} = 1;
    $opt{seconds}     = 10 if $opt{seconds} > 10;
    $PAUSE            = 0.1;
}
$opt{seed} //= int( time() ) % 1_000_000;
my $SECONDS = $opt{seconds};
refuse('FCGI.pm is not installed (the pool needs it)') unless eval { require FCGI; 1 };

my $T0  = time();
my $tmp = tempdir( CLEANUP => 1 );
my $PID = $$;
my ( $pool, $front, $site );
my $sock = "$tmp/soak.sock";

END {
   # Only the parent's: a client child leaving must not stop the install under the others.
    if ( defined $PID && $$ == $PID ) {
        stop_front($front) if $front;
        stop_pool($pool)   if $pool && $pool->{pid};
    }
}

sub logmsg { printf {*STDERR} "soak: [%6.1fs] %s\n", time() - $T0, join( '', @_ ) }

# --- the install ------------------------------------------------------------------------------
$site = build_site( root => $ROOT, tmp => $tmp, name => 'Soak', layout => 'soak' );
my ( $docroot, $LZ, $acct ) = @{$site}{qw(docroot lz acct)};
put( "$docroot/soak-page.md", "---\ntitle: Soak page\n---\n\nSOAKPAGE-7f3a is a page the soak asks for.\n" );
put( "$docroot/assets/soak.txt", "SOAKSTATIC-91c2\n" );

# A cgi-bin of symlinks to the surfaces, as the tests make one (a surface finds its own lib through the link).
my $cgibin = "$tmp/site/cgi-bin";
make_path($cgibin);
for my $s (qw(lazysite-processor.pl lazysite-auth.pl lazysite-manager-api.pl lazysite-data.pl lazysite-dav.pl lazysite-mcp.pl)) {
    symlink "$ROOT/$s", "$cgibin/$s" or die "symlink $s: $!";
}
symlink extensions_dir($ROOT) . '/form-handler.pl', "$cgibin/form-handler.pl" or die "symlink form-handler.pl: $!";

my $WORKERS = $opt{concurrency} + 1;
sub boot_pool {
    return start_pool(
        root => $ROOT, tmp => $tmp, docroot => $docroot, cgibin => $cgibin, sock => $sock,
        instance => 'soak', workers => $WORKERS, max_requests => 5000, errlog => "$tmp/pool-stderr.log",
    );
}
$pool = boot_pool() or refuse('the pool did not start');
my ( $f, $why ) = start_front( root => $ROOT, tmp => $tmp, docroot => $docroot, cgibin => $cgibin, sock => $sock );
refuse($why) unless $f;
$front = $f;
my $PORT = $front->{port};

# --- the surfaces: what to ask, and what the right answer is ----------------------------------
my $COOKIE   = $acct->{cookie};
my @SURFACES = (
    { surface => 'page', method => 'GET', url => '/', want_status => 200, want_marker => 'Hello' },
    { surface => 'page', method => 'GET', url => '/soak-page', want_status => 200, want_marker => 'SOAKPAGE-7f3a' },
    { surface => 'page', method => 'GET', url => '/soak-no-such-page', want_status => 404, want_marker => 'Not found' },
    { surface => 'static', method => 'GET', url => '/assets/soak.txt', want_status => 200, want_marker => 'SOAKSTATIC-91c2' },
    { surface => 'api', method => 'GET', url => '/cgi-bin/lazysite-manager-api.pl?action=whoami', want_status => 200,
        want_marker => 'bench', headers => { Cookie => $COOKIE } },
    { surface => 'form', method => 'POST', url => '/cgi-bin/form-handler.pl', want_status => 200,
        want_marker => 'An error occurred', headers => { 'Content-Type' => 'application/x-www-form-urlencoded' },
        body => '_form=soak-no-such-form&name=soak' },
    { surface => 'webdav', method => 'PROPFIND', url => '/dav/', want_status => 207, want_marker => 'multistatus',
        headers => { Authorization => $acct->{dav}, Depth => '0' } },
);

# One request. Returns ( status, body ); status 0 when nothing came back in time.
sub http_request {
    my ( $r, $deadline ) = @_;
    my $s = IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $PORT, Proto => 'tcp', Timeout => 10 )
        or return ( 0, '', "connect failed: $!" );
    my $body = $r->{body} // '';
    my %h = ( Host => 'lazysite.test', Connection => 'close', %{ $r->{headers} // {} } );
    $h{'Content-Length'} = length $body if length $body || $r->{method} eq 'POST';
    print {$s} "$r->{method} $r->{url} HTTP/1.0\r\n" . join( '', map { "$_: $h{$_}\r\n" } sort keys %h ) . "\r\n$body";
    my ( $raw, $err ) = SocketRead::read_all( $s, deadline => $deadline // 20, what => "$r->{method} $r->{url}" );
    close $s;
    return ( 0, '', defined $raw ? 'the connection closed with no answer' : "no answer: " . ( $err // 'read failed' ) )
        unless defined $raw && length $raw;
    my ( $head, $rest ) = split /\r?\n\r?\n/, $raw, 2;
    my ($st) = ( $head // '' ) =~ m{\AHTTP/\S+\s+(\d+)};
    return ( $st // 0, $rest // '' );
}

# The preflight asks each surface once, as the clients will, and refuses to start a run whose own
# expectations the install does not meet: a wrong expectation is the soak's fault, not the install's.
for my $sf (@SURFACES) {
    my ( $st, $b ) = http_request($sf);
    my @want = ref $sf->{want_status} ? @{ $sf->{want_status} } : ( $sf->{want_status} );
    refuse("preflight: $sf->{method} $sf->{url} answered $st, wanted @want\n$b")
        unless grep { $_ == $st } @want;
    refuse( "preflight: $sf->{method} $sf->{url} lacks its marker '$sf->{want_marker}'\n" . substr( $b, 0, 400 ) )
        if index( $b, $sf->{want_marker} ) < 0;
}

# --- the clients -------------------------------------------------------------------------------
my $START    = time();
my $DEADLINE = $START + $SECONDS;
my @kids;
for my $i ( 1 .. $opt{concurrency} ) {
    my $pid = fork() // refuse("fork: $!");
    if ( !$pid ) {
        srand( $opt{seed} * 1000 + $i );
        open my $out, '>', "$tmp/results-$i.jsonl" or POSIX::_exit(3);
        $out->autoflush(1);
        my $n = 0;
        while ( time() < $DEADLINE ) {
            my $sf = $SURFACES[ int rand @SURFACES ];
            my $t0 = time();
            my ( $st, $b, $why ) = http_request($sf);
            my $t1 = time();
            print {$out} encode_json( {
                    id => "$i.$n", surface => $sf->{surface}, method => $sf->{method}, url => $sf->{url},
                    t0 => $t0, t1 => $t1, status => $st, ( defined $why ? ( why => $why ) : () ),
  # the marker is looked for in the WHOLE answer (a JSON object's key order is not fixed),
  # and a result keeps it, or else the first 600 bytes for the report
                    body => ( length $sf->{want_marker} && index( $b, $sf->{want_marker} ) >= 0 ) ? $sf->{want_marker} : substr( $b, 0, 600 ),
                    want_status => $sf->{want_status}, want_marker => $sf->{want_marker},
            } ), "\n";
            $n++;
            sleep $PAUSE if $PAUSE;
        }
        close $out;
        POSIX::_exit(0);
    }
    push @kids, $pid;
}

# --- the disruptions ----------------------------------------------------------------------------
srand( $opt{seed} );
my @windows;
my @kinds = qw(term restart timeout);
{    # a seeded shuffle, so the three kinds all come early in a short run
    for my $i ( reverse 1 .. $#kinds ) { my $j = int rand( $i + 1 ); @kinds[ $i, $j ] = @kinds[ $j, $i ] }
}
my $lo = $SECONDS * 0.03;
my $hi = $SECONDS * 0.08;
$lo = 0.5     if $lo < 0.5;
$hi = $lo + 1 if $hi < $lo + 1;
my $GRACE = 1;  # a request begun in the last moment of a window is answered just after it

sub window {
    my ( $kind, $start ) = @_;
    my $w = { kind => $kind, start => $start, end => time() };
    push @windows, $w;
    logmsg( sprintf 'window %s start=+%.1fs end=+%.1fs', $kind, $start - $START, $w->{end} - $START );
    return $w;
}

sub do_term {
    my $start = time();
    my @w     = grep { $_ != $pool->{pid} } children_of( $pool->{pid} );
    kill 'TERM', $w[ int rand @w ] if @w;
    sleep 0.5;    # the manager respawns it
    return window( 'term', $start );
}

sub do_restart {
    my $start = time();
    stop_pool($pool);
    unlink $sock;
    $pool = boot_pool();
    if ($pool) {
        for ( 1 .. 100 ) {    # until the first page is answered again
            my ( $st, undef ) = http_request( $SURFACES[0], 5 );
            last if $st == 200;
            sleep 0.2;
        }
    }
    return window( 'restart', $start );
}

sub do_timeout {
    my $start = time();

    # a request begun and never finished: the connection is held and the client gives up
    if ( my $s = IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $PORT, Proto => 'tcp', Timeout => 5 ) ) {
        print {$s} "GET /soak-page HTTP/1.0\r\nHost: lazysite.test\r\n";
        sleep 1;
        close $s;
    }

    # and a whole request the client abandons before the answer can come back
    if ( my $s = IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $PORT, Proto => 'tcp', Timeout => 5 ) ) {
        print {$s} "GET /soak-page HTTP/1.0\r\nHost: lazysite.test\r\nConnection: close\r\n\r\n";
        SocketRead::read_all( $s, deadline => 0.01, what => 'an abandoned request' );
        close $s;
    }
    return window( 'timeout', $start );
}

my %DO = ( term => \&do_term, restart => \&do_restart, timeout => \&do_timeout );
my $k  = 0;
while (1) {
    my $gap = $lo + rand( $hi - $lo );
    last if time() + $gap + 1 > $DEADLINE;
    sleep $gap;
    last if time() + 1 > $DEADLINE;
    $DO{ $kinds[ $k++ % @kinds ] }->();
    last unless $pool;
}

# the clients end at the deadline; a request in flight has its own bounded wait
my $reap_by = $DEADLINE + 40;
for my $pid (@kids) {
    while ( waitpid( $pid, POSIX::WNOHANG ) == 0 ) {
        if ( time() > $reap_by ) { kill 'KILL', $pid; waitpid $pid, 0; last }
        sleep 0.2;
    }
}
my $ran = time() - $START;

# --- the end: memory while the pool is up, then nothing of the install left ---------------------
my @failures_extra;
my %rss;
if ( $pool && $pool->{pid} ) {
    for my $p ( $pool->{pid}, children_of( $pool->{pid} ) ) {
        open my $st, '<', "/proc/$p/status" or next;
        while (<$st>) { $rss{$p} = $1 * 1024 if /^VmRSS:\s+(\d+)\s+kB/ }
        close $st;
    }
}
my $limit = pool_limits($ROOT)->{MEMORY_BYTES};
my @fat   = over_memory( \%rss, $limit );
push @failures_extra, { class => 'memory', why => "worker $_ holds $rss{$_} bytes, above the pool's limit of $limit" } for @fat;

my $pgid = $pool ? $pool->{pid} : undef;
stop_pool($pool) if $pool && $pool->{pid};
stop_front($front);
$front = undef;

# What the install has left: its process group, and any process whose command line is in its directory.
sub leftovers {
    my @left;
    push @left, "process group $pgid still has a member" if defined $pgid && kill( 0, -$pgid );
    opendir my $d, '/proc' or return @left;
    for my $p ( grep { /\A\d+\z/ && $_ != $$ } readdir $d ) {
        open my $c, '<', "/proc/$p/cmdline" or next;
        my $cmd = do { local $/; <$c> } // '';
        close $c;
        $cmd =~ tr/\0/ /;
        push @left, "pid $p: $cmd" if length $cmd && index( $cmd, $tmp ) >= 0;
    }
    return @left;
}
my @left = leftovers();
for ( 1 .. 25 ) {    # a process given TERM is not gone at the instant it is signalled
    last unless @left;
    sleep 0.2;
    @left = leftovers();
}
push @failures_extra, { class => 'leaked', why => "left over: $_" } for @left;

# --- the verdict -------------------------------------------------------------------------------
my @results;
for my $i ( 1 .. $opt{concurrency} ) {
    open my $in, '<', "$tmp/results-$i.jsonl" or next;
    while ( my $l = <$in> ) {
        my $r = eval { decode_json($l) } or next;  # a line cut off by a KILL is no result
        push @results, $r;
    }
    close $in;
}
my $res = check( \@results, \@windows, grace => $GRACE );
$res->{leaked} = scalar(@left) + scalar(@fat);
my $line = summary_line( $res, $ran );
my $pass = $line =~ /^soak: PASS/ ? 1 : 0;

print "$line\n";
my @all = ( @{ $res->{failures} }, @failures_extra );
my $n   = 0;
for my $f ( @all[ 0 .. ( $#all < 4 ? $#all : 4 ) ] ) {
    $n++;
    print "failure $n: [$f->{class}] $f->{why}\n";
    if ( my $r = $f->{result} ) {
        printf "  surface=%s request=%s %s at +%.2fs status=%s\n  body: %s\n", $r->{surface}, $r->{method}, $r->{url},
            $r->{t0} - $START, $r->{status}, substr( $r->{body} // q(), 0, $ENV{SOAK_BODY_CHARS} || 300 ) =~ s/\s+/ /gr;
        print "  why: $r->{why}\n" if defined $r->{why};
    }
}
print "(" . ( @all - 5 ) . " more failures not shown)\n" if @all > 5;

# A FAIL shows the pool's own log, the only place a lost request's cause is written (SM1555's first
# build-machine run lost two whoami calls that the soak alone could not explain).
if ( !$pass && -s "$tmp/pool-stderr.log" && open my $pl, '<', "$tmp/pool-stderr.log" ) {
    my @pl = <$pl>;
    close $pl;
    my $from = @pl > 60 ? @pl - 60 : 0;
    print "==== the pool's log, last " . ( @pl - $from ) . " of " . scalar(@pl) . " lines ====\n", @pl[ $from .. $#pl ], "==== end ====\n";
}
my $logline = log_text( $pass, $ran );
print $logline;
if ( length $opt{log} ) {
    open my $lf, '>', $opt{log} or refuse("cannot write $opt{log}: $!");
    print {$lf} "$line\n$logline";
    close $lf;
}
exit( $pass ? 0 : 1 );

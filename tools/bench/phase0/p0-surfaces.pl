#!/usr/bin/perl
# tools/bench/phase0/p0-surfaces.pl - phase 0 item 2: per-surface CPU and RSS on the CGI and pool
# adapters with today's extensions, and today's pooled cache hit (CORE 5.15, MODULE-SPEC P-1).
#
#   p0-surfaces.pl --env DIR/env.json --out RESULTS_DIR [--n 30] [--warmup 3] [--hit-n 300]
#                  [--surfaces a,b] [--self-test]
#
# Against the site p0-install.pl installed. Requests are sent one at a time; the pool has one
# worker. CGI: each request is a fresh perl with P0Rss loaded, which writes the process CPU clock
# and the peak RSS at exit. Pool: the worker's CPU is the difference of /proc/PID/schedstat across
# the request; the children's CPU (relays) comes from the worker's cutime and cstime across the
# whole batch (10 ms ticks, so only the mean over the batch is reported); RSS is read from /proc.
# Run under nice by run.sh; this script itself adds no parallel work.
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use File::Basename ();
use File::Path     qw(make_path);
use Getopt::Long   ();
use IPC::Open3     ();
use JSON::PP       qw(decode_json encode_json);
use Socket         qw(AF_UNIX SOCK_STREAM sockaddr_un);
use POSIX          ();
use Symbol         ();
use P0             qw(now stats row status_row);

my %opt = ( env => '', out => '', n => 30, warmup => 3, hit_n => 300, surfaces => '', self_test => 0, suffix => '' );
Getopt::Long::GetOptions(
    'env=s' => \$opt{env}, 'out=s' => \$opt{out}, 'n=i' => \$opt{n}, 'warmup=i' => \$opt{warmup},
    'hit-n=i' => \$opt{hit_n}, 'surfaces=s' => \$opt{surfaces}, 'suffix=s' => \$opt{suffix}, 'self-test' => \$opt{self_test},
) or die "usage: p0-surfaces.pl --env FILE --out DIR [--n N] [--self-test]\n";

P0::init( out => $opt{out}, self_test => $opt{self_test} );
P0::set_suffix( $opt{suffix} );

my $HERE = $FindBin::Bin;
my $ROOT = "$HERE/../../..";    # the checkout this script is in
if ( $opt{self_test} ) {
    my $have_fcgi = eval { require FCGI; 1 } ? 'present' : 'absent (pool surfaces would be skipped)';
    unshift @INC, "$ROOT/tools/lib";
    require InstallRig;
    print "self-test ok: p0-surfaces.pl loads InstallRig; FCGI $have_fcgi\n";
    exit 0;
}

die "p0-surfaces: --env and --out are required\n" unless length $opt{env} && length $opt{out};
my $E = decode_json( do { open my $f, '<', $opt{env} or die "$opt{env}: $!\n"; local $/; <$f> } );
$ROOT = $E->{root};
unshift @INC, "$ROOT/tools/lib";
require InstallRig;

my $docroot = $E->{docroot};
my $cgibin  = $E->{cgibin};
my $tmp = File::Basename::dirname( $E->{site} ) . "/surfaces-tmp"; # short path: a unix socket name is limited to about 100 bytes
make_path($tmp);

my %base = (
    DOCUMENT_ROOT  => $docroot,
    REQUEST_METHOD => 'GET',
    QUERY_STRING   => '',
    REMOTE_ADDR    => '127.0.0.1',
    HTTP_HOST      => 'localhost',
);

# name => { script, env, stdin, wrapped, uri, ok (statuses accepted), needs }
my %SURF = (
    'page' => { script => 'lazysite-processor.pl', uri => '/', env => { %base, REDIRECT_URL => '/', REQUEST_URI => '/' } },
    'page-ref' => { script => 'lazysite-processor.pl', uri => '/p0-ref',
        env => { %base, REDIRECT_URL => '/p0-ref', REQUEST_URI => '/p0-ref' } },
    'page-signed-in' => { script => 'lazysite-processor.pl', wrapped => 1, uri => '/',
        env => { %base, REDIRECT_URL => '/', REQUEST_URI => '/', HTTP_COOKIE => $E->{cookie} } },
    'manager-page' => { script => 'lazysite-processor.pl', wrapped => 1, uri => '/manager/',
        env => { %base, REDIRECT_URL => '/manager/', REQUEST_URI => '/manager/', HTTP_COOKIE => $E->{cookie} } },
    'manager-api' => { script => 'lazysite-manager-api.pl', wrapped => 1,
        uri => '/cgi-bin/lazysite-manager-api.pl?action=whoami',
        env => { %base, QUERY_STRING => 'action=whoami', REQUEST_URI => '/cgi-bin/lazysite-manager-api.pl?action=whoami',
            HTTP_COOKIE => $E->{cookie} } },
    'control-api' => { script => 'lazysite-manager-api.pl', uri => '/cgi-bin/lazysite-manager-api.pl?action=whoami',
        env => { %base, QUERY_STRING => 'action=whoami', REQUEST_URI => '/cgi-bin/lazysite-manager-api.pl?action=whoami',
            HTTP_AUTHORIZATION => $E->{control} } },
    'mcp' => { script => 'lazysite-mcp.pl', uri => '/cgi-bin/lazysite-mcp.pl',
        env => { %base, REQUEST_METHOD => 'POST', REQUEST_URI => '/cgi-bin/lazysite-mcp.pl',
            HTTP_AUTHORIZATION => "Bearer agent:$E->{token}" },
        stdin => encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/call',
                params => { name => 'whoami', arguments => {} } } ) },
    'dav' => { script => 'lazysite-dav.pl', uri => '/dav/',
        env => { %base, REQUEST_METHOD => 'PROPFIND', PATH_INFO => '/', SCRIPT_NAME => '/dav', REQUEST_URI => '/dav/',
            HTTP_AUTHORIZATION => $E->{dav}, HTTP_DEPTH => '0', LAZYSITE_DAV_FAIL_DELAY => 0 } },
    'data' => { script => 'lazysite-data.pl', uri => '/cgi-bin/lazysite-data.pl?csrf=1', needs => 'sqlite',
        env => { %base, QUERY_STRING => 'csrf=1', REQUEST_URI => '/cgi-bin/lazysite-data.pl?csrf=1',
            HTTP_COOKIE => $E->{cookie} } },
    'odoo' => { script => 'lazysite-odoo.pl', wrapped => 1, uri => '/cgi-bin/lazysite-odoo.pl?csrf=1',
        env => { %base, QUERY_STRING => 'csrf=1', REQUEST_URI => '/cgi-bin/lazysite-odoo.pl?csrf=1' } },
);
# Why a pooled request to these costs a child process (read from the source, not inferred): the one-rule front door
# routes /cgi-bin/lazysite-*.pl to surface "cgi" (lazysite-processor/front-door.pm:162-169) and /dav to the DAV CGI (:183-185);
# _front_door hands any surface that is not a page it can render in the worker to _front_relay (:898), which forks and
# execs a fresh perl on the CGI program (_front_relay_run, :589). The manager API is relayed on its own branch (:895)
# because it "cannot run in the worker: it is a top-level script that answers by exit" (:850-852).
my $RELAY_NOTE = 'RELAYED to a fresh perl child, so the pooled cost is the child\'s: front-door.pm:162-169 (route to a cgi surface) and :183-185 (dav), :895/:898 (_front_relay), :589 (fork then exec of a new perl); the manager API cannot run in a worker (:850-852). The worker figure is routing and body handling only';
my %RELAYED = map { $_ => 1 } qw(manager-api control-api mcp dav data);
my @ORDER = qw(page page-ref page-signed-in manager-page manager-api control-api mcp dav data odoo);
my %only = map { ( $_ => 1 ) } grep { length } split /,/, $opt{surfaces};
@ORDER = grep { !%only || $only{$_} } @ORDER;

sub parse_status {
    my ($raw)  = @_;
    my ($head) = split /\r?\n\r?\n/, $raw, 2;
    return 200 unless defined $head;
    my ($st) = $head =~ /^Status:\s*(\d+)/m;
    return $st // 200;
}

# One CGI request. Returns { status, wall_ms, cpu_ms, rss_kb } or undef on a start failure.
my $rss_n = 0;
sub run_cgi {
    my ($s)    = @_;
    my %env    = %{ $s->{env} };
    my $script = "$cgibin/$s->{script}";
    if ( $s->{wrapped} ) {
        $env{LAZYSITE_PROCESSOR} = $script;
        $script = "$cgibin/lazysite-auth.pl";
    }
    my $rssf = "$tmp/rss-" . $rss_n++ . '.txt';
    unlink $rssf;
    $env{CONTENT_LENGTH} = length $s->{stdin} if defined $s->{stdin};
    $env{PATH}           = $ENV{PATH};
    $env{P0_RSS_OUT}     = $rssf;
    $env{PERL5OPT}       = "-I$HERE/lib -MP0Rss";
    local %ENV = %env;
    my $t0  = now();
    my $err = Symbol::gensym();
    my $pid = IPC::Open3::open3( my $in, my $out, $err, $^X, $script );
    binmode $in;
    print {$in} $s->{stdin} if defined $s->{stdin};
    close $in;
    my $o = do { local $/; <$out> } // '';
    { local $/; my $e = <$err>; }
    waitpid $pid, 0;
    my $wall = ( now() - $t0 ) * 1000;
    my ( $cpu, $hwm, $inc ) = ( 0, 0, 0 );
    my $lines = 0;
    if ( open my $f, '<', $rssf ) {
        while (<$f>) {
            my ( undef, $c, $h, undef, $ic ) = split ' ';
            next unless defined $h && $c >= 0;
            $cpu += $c;
            $hwm = $h  if $h > $hwm;
            $inc = $ic if defined $ic && $ic > $inc;
            $lines++;
        }
        close $f;
    }
    unlink $rssf;
    return { status => parse_status($o), wall_ms => $wall, cpu_ms => $lines ? $cpu * 1000 : undef, rss_kb => $lines ? $hwm : undef, inc => $inc };
}

# --- a minimal FastCGI client -----------------------------------------------------------
sub _rec {
    my ( $type, $c ) = @_;
    my $pad = ( 8 - ( length($c) % 8 ) ) % 8;
    return pack( 'CCnnCC', 1, $type, 1, length $c, $pad, 0 ) . $c . ( "\0" x $pad );
}

sub _nv {
    my ( $n, $v ) = @_;
    return join '', ( map { $_ < 128 ? pack( 'C', $_ ) : pack( 'N', $_ | 0x80000000 ) } length $n, length $v ), $n, $v;
}

sub fcgi_request {
    my ( $path, $params, $body ) = @_;
    $body //= '';
    socket( my $sk, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!";
    connect( $sk, sockaddr_un($path) )        or die "connect $path: $!";
    binmode $sk;
    local $SIG{PIPE} = 'IGNORE';
    my $req = _rec( 1, pack( 'nCx5', 1, 0 ) )
        . _rec( 4, join '', map { _nv( $_, $params->{$_} // '' ) } sort keys %{$params} )
        . _rec( 4, '' )
        . ( length $body ? _rec( 5, $body ) : '' )
        . _rec( 5, '' );
    my $off = 0;
    while ( $off < length $req ) {
        my $w = syswrite( $sk, $req, length($req) - $off, $off );
        die "syswrite: $!" unless defined $w;
        $off += $w;
    }
    my ( $out, $buf ) = ( '', '' );
    while (1) {
        my $r = sysread( $sk, $buf, 65536, length $buf );
        last if !defined $r || $r == 0;
        while ( length $buf >= 8 ) {
            my ( undef, $type, undef, $clen, $plen ) = unpack 'CCnnC', $buf;
            last if length $buf < 8 + $clen + $plen;
            my $c = substr $buf, 8, $clen;
            $buf = substr $buf, 8 + $clen + $plen;
            $out .= $c if $type == 6;
            if ( $type == 3 ) { close $sk; return $out }
        }
    }
    close $sk;
    return $out;
}

sub run_pool {
    my ( $s, $sock ) = @_;
    my %p = %{ $s->{env} };
    $p{SCRIPT_NAME} //= $s->{uri};
    $p{CONTENT_LENGTH} = length $s->{stdin} if defined $s->{stdin};
    my $t0  = now();
    my $raw = fcgi_request( $sock, \%p, $s->{stdin} );
    return { status => parse_status($raw), wall_ms => ( now() - $t0 ) * 1000 };
}

sub schedstat_ns {
    my ($pid) = @_;
    open my $f, '<', "/proc/$pid/schedstat" or return undef;
    my $l = <$f>;
    close $f;
    return defined $l && $l =~ /^(\d+)/ ? $1 : undef;
}

# utime+stime of the children a process has waited for, in seconds (10 ms ticks).
sub child_cpu_s {
    my ($pid) = @_;
    open my $f, '<', "/proc/$pid/stat" or return 0;
    my $l = <$f>;
    close $f;
    return 0 unless defined $l;
    my @f = split ' ', substr( $l, rindex( $l, ')' ) + 2 ); # from state (field 3): index 0 = state
    my $tck = POSIX::sysconf( POSIX::_SC_CLK_TCK() ) || 100;
    return ( ( $f[13] // 0 ) + ( $f[14] // 0 ) ) / $tck;    # cutime, cstime
}

sub mem_kb {
    my ($pid) = @_;
    my %m;
    if ( open my $f, '<', "/proc/$pid/status" ) {
        while (<$f>) { $m{rss} = $1 if /^VmRSS:\s+(\d+)/; $m{hwm} = $1 if /^VmHWM:\s+(\d+)/ }
        close $f;
    }
    if ( open my $f, '<', "/proc/$pid/smaps_rollup" ) {
        while (<$f>) {
            $m{pss}     = $1                        if /^Pss:\s+(\d+)/;
            $m{private} = ( $m{private} // 0 ) + $1 if /^Private_(?:Clean|Dirty):\s+(\d+)/;
        }
        close $f;
    }
    return \%m;
}

my $have_fcgi = eval { require FCGI; require FCGI::ProcManager; 1 } ? 1 : 0;
my $pool_why = $have_fcgi ? '' : 'FCGI or FCGI::ProcManager is not installed (Debian: libfcgi-perl libfcgi-procmanager-perl); the pool surfaces are skipped';

# The pool's workers: the launcher binds its socket first and execs the processor, whose
# FCGI::ProcManager forks the workers a moment later, so poll for them (a first run found none).
sub workers_of {
    my ($pool) = @_;
    for ( 1 .. 150 ) {
        my @w = InstallRig::children_of( $pool->{pid} );
        return @w if @w;
        last unless kill 0, $pool->{pid};
        select( undef, undef, undef, 0.1 );    ## no critic (ProhibitSleepViaSelect)
    }
    return ();
}

# What the log keeps when a pool fails: the launcher's command line, its state and the last 40 lines of its stderr.
sub pool_diag {
    my ( $pool, $why ) = @_;
    my $cmd = '';
    if ( $pool && $pool->{pid} && open my $c, '<', "/proc/$pool->{pid}/cmdline" ) {
        local $/;
        $cmd = join ' ', split /\0/, ( <$c> // '' );
        close $c;
    }
    my $state = '';
    if ( $pool && $pool->{pid} && open my $s, '<', "/proc/$pool->{pid}/status" ) {
        while (<$s>) { $state = $1 if /^State:\s*(.+)/ }
        close $s;
    }
    my @tail;
    if ( open my $e, '<', "$tmp/pool.err" ) { @tail = <$e>; close $e; @tail = @tail[ -40 .. -1 ] if @tail > 40 }
    my $launch = "env DOCROOT=$docroot CGIBIN=$cgibin WORKERS=1 FRONT_DOOR=1 SOCKET=$tmp/pool.sock $^X $tmp/engine/tools/lazysite-pool.pl --instance bench --socket $tmp/pool.sock --run-dir $tmp";
    print "POOL DIAG: $why\n  launcher command line: $launch\n  launcher process: pid "
        . ( $pool && $pool->{pid} ? $pool->{pid} : 'none (gone)' ) . ", cmdline [$cmd], state [$state]\n"
        . "  last " . scalar(@tail) . " lines of stderr ($tmp/pool.err):\n"
        . join( '', map { "    $_" } @tail ) . "\n";
    my $short = join ' | ', map { s/\s+\z//r } grep { /\S/ } @tail[ ( @tail > 3 ? $#tail - 2 : 0 ) .. $#tail ];
    return "$why; launcher [$cmd] state [$state]; stderr tail: $short";
}

sub with_pool {
    my ($code) = @_;
    my $sock = "$tmp/pool.sock";
    unlink $sock;
    unlink "$tmp/pool.err";
    my $pool = InstallRig::start_pool(
        root => $ROOT, tmp => $tmp, docroot => $docroot, cgibin => $cgibin, sock => $sock,
        engine => "$tmp/engine", workers => 1, max_requests => 1_000_000, errlog => "$tmp/pool.err",
    );
    die pool_diag( undef, 'the pool did not start (no socket within 5 s, or the launcher exited)' ) . "\n" unless $pool;
    my @r   = eval { $code->( $pool, $sock ) };
    my $err = $@;
    if ( $err =~ /no pool worker found/ ) { $err = pool_diag( $pool, 'no pool worker found' ) . "\n" }
    InstallRig::stop_pool($pool);
    unlink $sock;
    die $err if $err;
    return \@r;
}

# ---- the CGI page's CPU, split (perl start, compile, the rest) ----------------------------
sub child_ms { # mean CPU of a child run (10 ms ticks, so the mean over reps is what counts)
    my ( $reps, $env, @cmd ) = @_;
    local %ENV = %{$env};
    my @c0 = times;
    for ( 1 .. $reps ) {
        my $err = Symbol::gensym();
        my $pid = IPC::Open3::open3( my $in, my $out, $err, @cmd );
        close $in;
        { local $/; my $o = <$out>; my $e = <$err>; }
        waitpid $pid, 0;
    }
    my @c1 = times;
    return ( $c1[2] + $c1[3] - $c0[2] - $c0[3] ) * 1000 / $reps;
}

sub cgi_breakdown {
    my ( $s, $full_mean, $inc ) = @_;
    my %env     = ( %{ $s->{env} }, PATH => $ENV{PATH} );
    my $start   = child_ms( 40, { PATH => $ENV{PATH} }, $^X, '-e', '1' );
    my $compile = child_ms( 10, \%env, $^X, '-c', "$cgibin/$s->{script}" );
    row( item => 'surface.page.cgi.breakdown', status => 'info', n => 1, mean => $full_mean, unit => 'ms',
        note => sprintf( 'GET / by CGI, mean CPU %.0f ms = perl start %.1f ms (perl -e 1, mean of 40) + compile of the processor and its modules %.0f ms (perl -c, mean of 10, includes the start) + the rest %.0f ms (render, runtime requires, I/O); %d modules in %%INC at exit; children-time ticks are 10 ms so each part is a mean',
            $full_mean, $start, $compile, $full_mean - $compile, $inc ) );
    return;
}

sub do_cgi {
    my ( $name, $s ) = @_;
    my $w     = $opt{warmup};
    my $first = run_cgi($s);
    if ( $first->{status} >= 400 ) {
        status_row( "surface.$name.cgi", 'failed', "answered $first->{status}; not measured" );
        return;
    }
    run_cgi($s) for 2 .. $w;
    my @res = map { run_cgi($s) } 1 .. $opt{n};
    my $note = "$s->{uri}; status $first->{status}; CPU is the process CPU clock to the end of the process";
    my $st = stats( map { $_->{cpu_ms} } @res );
    row( item => "surface.$name.cgi.cpu", stats => $st, unit => 'ms', warmup => $w,
        reps => $opt{n}, note => $note . '; first (cold-cache) request cpu_ms=' . sprintf( '%.1f', $first->{cpu_ms} // -1 ) );
    row( item => "surface.$name.cgi.rss_peak", stats => stats( map { $_->{rss_kb} } @res ), unit => 'kB', warmup => $w,
        reps => $opt{n}, note => 'VmHWM at process end' );
    row( item => "surface.$name.cgi.wall", stats => stats( map { $_->{wall_ms} } @res ), unit => 'ms', warmup => $w,
        reps => $opt{n}, note => 'client wall time including process start' );
    if ( $name eq 'page' && defined $st->{mean} ) {
        eval { cgi_breakdown( $s, $st->{mean}, $res[-1]{inc} // 0 ); 1 }
            or status_row( 'surface.page.cgi.breakdown', 'failed', "$@" );
    }
    return;
}

sub do_pool {
    my ( $name, $s ) = @_;
    my $w   = $opt{warmup};
    my $res = with_pool( sub {
            my ( $pool, $sock ) = @_;
            my @w = workers_of($pool);
            die "no pool worker found\n" unless @w;
            my $idle = mem_kb( $w[0] );
            my $f    = run_pool( $s, $sock );
            return { failed => "answered $f->{status}" } if $f->{status} >= 400;
            run_pool( $s, $sock ) for 2 .. $w;
            my $first_mem = mem_kb( $w[0] );
            my ( @cpu, @wall );
            my $c0 = child_cpu_s( $w[0] );
            for ( 1 .. $opt{n} ) {
                my $t0 = 0;
                $t0 += schedstat_ns($_) // 0 for @w;
                my $x  = run_pool( $s, $sock );
                my $t1 = 0;
                $t1 += schedstat_ns($_) // 0 for @w;
                push @cpu, ( $t1 - $t0 ) / 1e6;
                push @wall, $x->{wall_ms};
            }
            my $kids = ( child_cpu_s( $w[0] ) - $c0 ) / $opt{n} * 1000;
            return { cpu => \@cpu, wall => \@wall, kids => $kids, idle => $idle, first => $first_mem,
                after => mem_kb( $w[0] ), master => mem_kb( $pool->{pid} ), status => $f->{status} };
    } );
    my $r = $res->[0];
    if ( $r->{failed} ) { status_row( "surface.$name.pool", 'failed', "$r->{failed}; not measured" ); return }
    row( item => "surface.$name.pool.cpu_worker", stats => stats( @{ $r->{cpu} } ), unit => 'ms', warmup => $w, reps => $opt{n},
        note => 'worker on-CPU time across the request (schedstat); excludes relay children, see cpu_children' . ( $RELAYED{$name} ? "; $RELAY_NOTE" : q() ) );
    row( item => "surface.$name.pool.cpu_children", n => $opt{n}, mean => $r->{kids}, unit => 'ms', warmup => $w, reps => $opt{n},
        note => 'children the worker waited for (relays), mean per request over the batch, 10 ms ticks; 0 means none or below tick' . ( $RELAYED{$name} ? "; $RELAY_NOTE" : q() ) );
    row( item => "surface.$name.pool.wall", stats => stats( @{ $r->{wall} } ), unit => 'ms', warmup => $w, reps => $opt{n},
        note => 'client wall time over the unix socket' . ( $RELAYED{$name} ? "; $RELAY_NOTE" : q() ) );
    for my $k ( [ idle => 'worker_idle' ], [ first => 'worker_after_first' ], [ after => 'worker_after_n' ] ) {
        my $m = $r->{ $k->[0] };
        row( item => "surface.$name.pool.rss_$k->[1]", n => 1, mean => $m->{rss}, p50 => $m->{rss}, p95 => $m->{rss}, unit => 'kB',
            note => "VmRSS; Pss=" . ( $m->{pss} // '?' ) . ' kB, private=' . ( $m->{private} // '?' ) . ' kB (smaps_rollup)' );
    }
    row( item => "surface.$name.pool.rss_master", n => 1, mean => $r->{master}{rss}, p50 => $r->{master}{rss},
        p95 => $r->{master}{rss}, unit => 'kB', note => 'the pool master after the batch; Pss=' . ( $r->{master}{pss} // '?' ) . ' kB' );
    return;
}

sub do_hit {
    my $s   = $SURF{'page-ref'};
    my $res = with_pool( sub {
            my ( $pool, $sock ) = @_;
            my @w = workers_of($pool);
            die "no pool worker found\n" unless @w;
            my $miss_t0 = schedstat_ns( $w[0] ) // 0;
            my $f       = run_pool( $s, $sock );
            my $miss    = ( ( schedstat_ns( $w[0] ) // 0 ) - $miss_t0 ) / 1e6;
            return { failed => "answered $f->{status}" } if $f->{status} >= 400;
            run_pool( $s, $sock ) for 1 .. 20; # warm-up: the worker's caches, the page cache
            my ( @cpu, @wall );
            for ( 1 .. $opt{hit_n} ) {
                my $t0 = schedstat_ns( $w[0] ) // 0;
                my $x  = run_pool( $s, $sock );
                push @cpu, ( ( schedstat_ns( $w[0] ) // 0 ) - $t0 ) / 1e6;
                push @wall, $x->{wall_ms};
            }
            return { cpu => \@cpu, wall => \@wall, miss => $miss, cached => ( -e "$docroot/p0-ref.html" ? 1 : 0 ) };
    } );
    my $r = $res->[0];
    if ( $r->{failed} ) { status_row( 'cache_hit.pool', 'failed', $r->{failed} ); return }
    my $st = stats( @{ $r->{cpu} } );
    row( item => 'cache_hit.pool.cpu', stats => $st, unit => 'ms', warmup => 21, reps => $opt{hit_n},
        note => sprintf( 'GET /p0-ref, anonymous, one worker; first (miss) request cpu %.2f ms; cache file beside the page: %s; 1.2x ceiling on p95 = %.3f ms',
            $r->{miss}, $r->{cached} ? 'yes' : 'NOT FOUND (the figure may not be a hit)', 1.2 * $st->{p95} ) );
    row( item => 'cache_hit.pool.wall', stats => stats( @{ $r->{wall} } ), unit => 'ms', warmup => 21, reps => $opt{hit_n},
        note => 'client wall time, unix socket' );
    return;
}

for my $name (@ORDER) {
    my $s = $SURF{$name};
    if ( ( $s->{needs} // '' ) eq 'sqlite' && !$E->{sqlite} ) {
        status_row( "surface.$name", 'skipped', 'DBI, DBD::SQLite or YAML::PP is not installed' );
        next;
    }
    eval { do_cgi( $name, $s ); 1 } or status_row( "surface.$name.cgi", 'failed', "$@" =~ s/\s+\z//r );
    if ( !$have_fcgi ) { status_row( "surface.$name.pool", 'skipped', $pool_why ); next }
    eval { do_pool( $name, $s ); 1 } or status_row( "surface.$name.pool", 'failed', "$@" =~ s/\s+\z//r );
}

# ---- today's pooled cache hit (the baseline of the 1.2x ceiling of CORE 5.15) -------------
if ( !$have_fcgi || ( %only && !$only{'page-ref'} ) ) {
    status_row( 'cache_hit.pool', 'skipped', $have_fcgi ? 'page-ref not selected' : $pool_why );
}
else {
    eval { do_hit(); 1 } or status_row( 'cache_hit.pool', 'failed', "$@" =~ s/\s+\z//r );
}
exit 0;

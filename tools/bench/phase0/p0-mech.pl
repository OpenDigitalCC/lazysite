#!/usr/bin/perl
# tools/bench/phase0/p0-mech.pl - phase 0 items that measure a MECHANISM on its own, because the
# refactored code that will carry it does not exist yet: the clock reads (MODULE-SPEC 11.3 RE-1),
# the `ualarm` deadline (CORE 5.17), the per-call counters (RE-1, RE-2), core's dispatch parts
# (P-13), the breaker slot file (CORE 5.17), `$ctx->rate` (MODULE-SPEC 8.5), the `CORE::GLOBAL`
# tripwire (17.2), the `page.output` differential scan (S-8), the load-time optree walk (17.1)
# and the deny-set `stat` at 100,000 files (CORE 5.16), plus the added work of the hit path
# (CORE 5.15). Each row says `mechanism-only`: what is timed is a stand-in written from the
# spec's description, in plain Perl, alone; it is the floor of the real cost, not the cost.
#
#   p0-mech.pl --root CHECKOUT --scratch DIR --out RESULTS_DIR [--items a,b,...] [--self-test]
#   items: clock ualarm counters dispatch breaker rate tripwire differential optree denyset needs
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use Digest::SHA  qw(hmac_sha256);
use Fcntl        qw(:flock);
use POSIX        ();
use File::Path   qw(make_path remove_tree);
use File::Find   ();
use Getopt::Long ();
use IPC::Open3   ();
use Symbol       ();
use Time::HiRes  qw(clock_gettime CLOCK_MONOTONIC ualarm);
use P0           qw(now stats row status_row time_calls);

my %opt = ( root => '', scratch => '', out => '', items => 'clock,ualarm,counters,dispatch,breaker,rate,tripwire,differential,optree,denyset,needs',
    self_test => 0, deny_files => 100_000 );
Getopt::Long::GetOptions( 'root=s' => \$opt{root}, 'scratch=s' => \$opt{scratch}, 'out=s' => \$opt{out},
    'items=s' => \$opt{items}, 'deny-files=i' => \$opt{deny_files}, 'self-test' => \$opt{self_test} )
    or die "usage: p0-mech.pl --root DIR --scratch DIR --out DIR [--items a,b] [--self-test]\n";
P0::init( out => $opt{out}, self_test => $opt{self_test} );
my %want = map { ( $_ => 1 ) } split /,/, $opt{items};
my $ST   = $opt{self_test};

my $scratch = $opt{scratch};
if ($ST) {
    require File::Temp;
    $scratch         = File::Temp::tempdir( CLEANUP => 1 );
    $opt{root}       = "$FindBin::Bin/../../.." unless length $opt{root};
    $opt{deny_files} = 200;
}
die "p0-mech: --root, --scratch and --out are required\n" unless length $opt{root} && length $scratch && ( $ST || length $opt{out} );
make_path($scratch);

# A thread-CPU clock, where the kernel has one (it is a system call, not a vDSO read).
my ( $TCPU, $PCPU );
BEGIN {
    $TCPU = eval { Time::HiRes::CLOCK_THREAD_CPUTIME_ID() };
    $PCPU = eval { Time::HiRes::CLOCK_PROCESS_CPUTIME_ID() };
}

# bench( item, note, \&code, %o ): time the code per call in microseconds and write the row.
sub bench {
    my ( $item, $note, $code, %o ) = @_;
    my $warm = $o{warmup} // 300;
    my @t = time_calls( $code, warmup => $warm, reps => $o{reps} // 1500, budget_s => $o{budget_s} // 8 );
    row( item => $item, stats => stats(@t), unit => 'us', status => $o{status} // 'mechanism-only', warmup => $warm,
        reps => scalar(@t), note => $note . '; per call, batch means when under 5 us' );
    return stats(@t);
}

# ------------------------------------------------------------------ clock reads
my %CLK;
if ( $want{clock} ) {
    my $m = bench( 'clock.monotonic', 'clock_gettime(CLOCK_MONOTONIC), Perl call included (study host: 0.13 us)', sub { clock_gettime(CLOCK_MONOTONIC) }, status => 'measured' );
    $CLK{mono} = $m->{mean};
    if ( defined $TCPU ) {
        my $t = bench( 'clock.thread_cpu', 'clock_gettime(CLOCK_THREAD_CPUTIME_ID) (study host: 2.1 us)', sub { clock_gettime($TCPU) }, status => 'measured' );
        $CLK{tcpu} = $t->{mean};
    }
    else { status_row( 'clock.thread_cpu', 'skipped', 'CLOCK_THREAD_CPUTIME_ID is not available to Time::HiRes here' ) }
    if ( defined $PCPU ) { bench( 'clock.process_cpu', 'clock_gettime(CLOCK_PROCESS_CPUTIME_ID), for comparison', sub { clock_gettime($PCPU) }, status => 'measured' ) }
    bench( 'clock.times', 'times (10 ms resolution; RE-1 does not use it): cost only', sub { my @x = times; @x }, status => 'measured' );
    bench( 'clock.empty_loop', 'the call overhead of the timing loop itself: an empty sub', sub { 1 }, status => 'measured' );
    my $clk_tick = POSIX::sysconf( POSIX::_SC_CLK_TCK() );
    row( item => 'clock.clk_tck', status => 'measured', n => 1, mean => $clk_tick, p50 => $clk_tick, p95 => $clk_tick, unit => 'ticks/s',
        note => 'CLK_TCK: 100 means `times` resolves 10 ms' );
}

# ------------------------------------------------------------------ ualarm
if ( $want{ualarm} ) {
    local $SIG{ALRM} = sub { die "deadline\n" };
    bench( 'ualarm.arm_cancel', 'ualarm(100000) then ualarm(0): arm and clear an interval timer, never firing (CORE 5.17 deadline stack)',
        sub { ualarm(100_000); ualarm(0) } );
# Latency of a deadline that fires: a 5 ms timer against a sleep (select), so no CPU is burned.
    my @late;
    my $n = $ST ? 1 : 60;
    for ( 1 .. $n ) {
        my $t0 = now();
        eval {
            local $SIG{ALRM} = sub { die "deadline\n" };
            ualarm(5_000);
            Time::HiRes::usleep(500_000);
            ualarm(0);
        };
        push @late, ( now() - $t0 ) * 1e6 - 5_000;
    }
    row( item => 'ualarm.fire_latency', status => 'mechanism-only', stats => stats(@late), unit => 'us', warmup => 0, reps => scalar(@late),
        note => 'time from a 5 ms ualarm to the handler running in the interrupted select, minus 5000 us; a deadline that lands inside a long CPU loop waits for the next op boundary and is NOT measured here (it would need a busy loop)' );
}

# ------------------------------------------------------------------ counters (RE-1, RE-2)
my %W;
sub mono { return clock_gettime(CLOCK_MONOTONIC) }
sub measured_call {
    my ( $key, $code ) = @_;
    my $w0 = clock_gettime(CLOCK_MONOTONIC);
    my $c0 = defined $TCPU ? clock_gettime($TCPU) : 0;
    my @r  = $code->();
    my $c1 = defined $TCPU ? clock_gettime($TCPU) : 0;
    my $w1 = clock_gettime(CLOCK_MONOTONIC);
    my $s  = $W{$key} ||= [ 0, 0, 0, 0, 0 ];
    $s->[0]++;
    $s->[1] += $c1 - $c0;
    $s->[2] = $c1 - $c0 if $c1 - $c0 > $s->[2];
    $s->[3] += $w1 - $w0;
    return @r;
}
my $SAMPLE = 0;
sub sampled_call {  # the hot and post classes: wall every call, thread CPU one call in 16
    my ( $key, $code ) = @_;
    my $w0   = clock_gettime(CLOCK_MONOTONIC);
    my $take = ( ++$SAMPLE % 16 ) == 0 && defined $TCPU;
    my $c0   = $take ? clock_gettime($TCPU) : 0;
    my @r    = $code->();
    my $c1   = $take ? clock_gettime($TCPU) : 0;
    my $w1   = clock_gettime(CLOCK_MONOTONIC);
    my $s    = $W{$key} ||= [ 0, 0, 0, 0, 0 ];
    $s->[0]++;
    if ($take) { $s->[1] += $c1 - $c0; $s->[2] = $c1 - $c0 if $c1 - $c0 > $s->[2]; $s->[4]++ }
    $s->[3] += $w1 - $w0;
    return @r;
}

if ( $want{counters} ) {
    my $body = sub { 1 };
    my $bare = bench( 'counters.bare_call', 'a call of an empty handler, no wrapper', sub { $body->() } );
    my $full = bench( 'counters.measured_call', 'RE-1/RE-2 wrapper for warm, cold, background: 2 monotonic + 2 thread-CPU reads, per-(module,point) counters in a hash',
        sub { measured_call( 'mod/point', $body ) } );
    my $samp = bench( 'counters.sampled_call', 'the wrapper for hot and post: monotonic every call, thread CPU one call in 16',
        sub { sampled_call( 'mod/point', $body ) } );
    row( item => 'counters.overhead_measured', status => 'mechanism-only', n => 1, mean => $full->{mean} - $bare->{mean},
        p50 => $full->{p50} - $bare->{p50}, p95 => $full->{p95} - $bare->{p95}, unit => 'us',
        note => 'wrapper cost = measured_call minus bare_call (study host estimate: about 4.5 us)' );
    row( item => 'counters.overhead_sampled', status => 'mechanism-only', n => 1, mean => $samp->{mean} - $bare->{mean},
        p50 => $samp->{p50} - $bare->{p50}, p95 => $samp->{p95} - $bare->{p95}, unit => 'us',
        note => 'wrapper cost = sampled_call minus bare_call (study host estimate: about 0.3 us)' );
}

# ------------------------------------------------------------------ the breaker slot file
my $BREAKER = "$scratch/breaker.slots";
my $SLOTFMT = 'Q Q L L Q L C x3 Q L L x8'; # gen, window start, calls, faults, cpu sum, cpu max, state, until, trips, open s
my $SLOTLEN = 64;
sub make_breaker {
    open my $f, '>:raw', $BREAKER or die "$BREAKER: $!\n";
    print {$f} pack( q(a4 L Q), q(LZBS), 1, 7 ); # 16-byte header: magic, version, generation
    print {$f} pack( $SLOTFMT, 7, 1_700_000_000, 0, 0, 0, 0, 0, 0, 0, 0 ) for 1 .. 500;
    close $f;
    return;
}

if ( $want{breaker} ) {
    make_breaker();
    my $slot = 123;
    my $off  = 16 + $slot * $SLOTLEN;
    # Dispatch's read: one stat of the file, nothing more when its mtime has not changed.
    my $last = '';
    bench( 'breaker.read_unchanged', 'stat of breaker.slots, mtime unchanged: the cost on every dispatch (CORE 5.17)',
        sub { my @s = stat $BREAKER; my $sig = $s[9] . ':' . $s[7]; $last = $sig } );
    open my $h, '+<:raw', $BREAKER or die $!;
    bench( 'breaker.read_after_change', 'stat plus one positioned read (sysseek, sysread 64 bytes, unpack), handle kept open: when the mtime moved',
        sub { my @s = stat $BREAKER; sysseek $h, $off, 0; my $b; sysread( $h, $b, $SLOTLEN ); my @v = unpack $SLOTFMT, $b; @v } );
    bench( 'breaker.flush_delta_pool', 'a pool worker adding its deltas: flock, positioned read, add, positioned write, unlock, handle kept open',
        sub {
            flock $h, LOCK_EX;
            sysseek $h, $off, 0;
            my $b; sysread( $h, $b, $SLOTLEN );
            my @v = unpack $SLOTFMT, $b;
            $v[2] += 3;
            $v[4] += 120;
            sysseek $h, $off, 0;
            syswrite $h, pack( $SLOTFMT, @v ), $SLOTLEN;
            flock $h, LOCK_UN;
        } );
    close $h;
    bench( 'breaker.flush_delta_cgi_open', 'the same as a CGI request does at its end: open, flock, read, write, unlock, close (warm file cache, fresh handle)',
        sub {
            open my $g, '+<:raw', $BREAKER or die $!;
            flock $g, LOCK_EX;
            sysseek $g, $off, 0;
            my $b; sysread( $g, $b, $SLOTLEN );
            my @v = unpack $SLOTFMT, $b;
            $v[2] += 3;
            sysseek $g, $off, 0;
            syswrite $g, pack( $SLOTFMT, @v ), $SLOTLEN;
            flock $g, LOCK_UN;
            close $g;
        } );
  # Under CGI every request is a fresh perl: the first touch of the file in a new process.
    my $code = 'use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC); use Fcntl qw(:flock); my ($f,$off)=@ARGV; '
        . 'my $t0=clock_gettime(CLOCK_MONOTONIC); my @st=stat $f; open my $h,"+<:raw",$f or die; sysseek $h,$off,0; sysread $h,my $b,64; my @v=unpack "Q Q L L Q L C x3 Q L L x8",$b; '
        . 'my $t1=clock_gettime(CLOCK_MONOTONIC); flock $h,LOCK_EX; sysseek $h,$off,0; sysread $h,$b,64; @v=unpack "Q Q L L Q L C x3 Q L L x8",$b; $v[2]++; sysseek $h,$off,0; syswrite $h,pack("Q Q L L Q L C x3 Q L L x8",@v),64; flock $h,LOCK_UN; close $h; '
        . 'my $t2=clock_gettime(CLOCK_MONOTONIC); printf "%.2f %.2f\n",($t1-$t0)*1e6,($t2-$t1)*1e6;';
    my ( @rd, @fl );
    for ( 1 .. ( $ST ? 1 : 80 ) ) {
        my $err = Symbol::gensym();
        my $pid = IPC::Open3::open3( my $in, my $out, $err, $^X, '-e', $code, $BREAKER, $off );
        close $in;
        my $l = <$out>;
        { local $/; my $e = <$err>; }
        waitpid $pid, 0;
        next unless defined $l && $l =~ /^([\d.]+) ([\d.]+)/;
        push @rd, $1;
        push @fl, $2;
    }
    row( item => 'breaker.cgi_first_touch_read', status => 'mechanism-only', stats => stats(@rd), unit => 'us', warmup => 0, reps => scalar(@rd),
        note => 'a fresh perl: stat, open, positioned read of one slot, timed inside the process from after startup; the file is in the page cache (not a cold disk)' );
    row( item => 'breaker.cgi_first_touch_flush', status => 'mechanism-only', stats => stats(@fl), unit => 'us', warmup => 0, reps => scalar(@fl),
        note => 'a fresh perl: flock, read, write, unlock of one slot after the read above' );
}

# ------------------------------------------------------------------ $ctx->rate hit
if ( $want{rate} ) {
    my $file  = "$scratch/rate-bucket";
    my $slots = 1000;
    my $len = 32; # key hash (8), window start (8), current count (4), previous count (4), pad
    open my $c, '>:raw', $file or die $!;
    print {$c} "\0" x ( 16 + $slots * $len );
    close $c;
    my $secret = 'x' x 32;
    my $window = 60;
    my $limit  = 1_000_000;
    my $fh;
    my $hit = sub {
        my ($key) = @_;
        my $h     = unpack 'Q', hmac_sha256( $key, $secret );
        my $slot  = $h % $slots;
        my $off   = 16 + $slot * $len;
        my $nowt  = time;
        my $win   = $nowt - ( $nowt % $window );
        flock $fh, LOCK_EX;
        sysseek $fh, $off, 0;
        my $b; sysread( $fh, $b, $len );
        my ( $kh, $ws, $cur, $prev ) = unpack 'Q Q L L', $b;
        if ( $kh != $h ) { ( $kh, $ws, $cur, $prev ) = ( $h, $win, 0, 0 ) }
        elsif ( $ws != $win ) { $prev = $ws + $window == $win ? $cur : 0; $cur = 0; $ws = $win }
        $cur++;
        my $est = $cur + $prev * ( 1 - ( $nowt - $win ) / $window );
        sysseek $fh, $off, 0;
        syswrite $fh, pack( 'Q Q L L x8', $kh, $ws, $cur, $prev ), $len;
        flock $fh, LOCK_UN;
        return ( $est <= $limit ? 1 : 0, 0, int $est );
    };
    open $fh, '+<:raw', $file or die $!;
    my $i = 0;
    bench( 'rate.keyed_hash', 'hmac_sha256 of a key to pick the slot (Digest::SHA, core)', sub { unpack 'Q', hmac_sha256( 'address-203.0.113.9', $secret ) } );
    bench( 'rate.hit', 'a hit: keyed hash, flock, positioned read, sliding-window estimate, positioned write, unlock; handle kept open (MODULE-SPEC 8.5 estimate: tens of us)',
        sub { $hit->( 'k' . ( $i++ % 200 ) ) } );
    close $fh;
    bench( 'rate.hit_cgi_open', 'a hit with a fresh handle: open, hit, close (a CGI request is the first and only hit of its process)',
        sub { open $fh, '+<:raw', $file or die $!; $hit->('k1'); close $fh } );
}

# ------------------------------------------------------------------ core dispatch parts (P-13)
my %DISP;
if ( $want{dispatch} ) {
    my $dir = "$scratch/storage";
    make_path($dir);
    open my $sf, '>', "$dir/one" or die $!;
    close $sf;
    my @prefixes = map { "/section$_/" } 1 .. 10;
    my %flags    = ( maintenance => 0, x402 => 1 );
    my $ctx_new  = sub {
        return bless {
            request => { path => '/section11/page', method => 'GET', host => 'localhost' }, module => 'mod', point => 'request.gate',
            identity => undef, config => {}, storage => $dir, cap => { 'hook.gate' => 1 }, deadline => undef, trace => [], rate => undef, log => undef,
        }, 'P0::Ctx';
    };
    $DISP{ctx} = bench( 'dispatch.ctx_construct', 'context construction: one blessed hash of 12 fields', $ctx_new );
    my $path = '/section11/page';
    my $when = sub {
        return 0 unless $flags{x402};
        for my $p (@prefixes) { return 1 if index( $path, $p ) == 0 }
        return 0;
    };
    $DISP{when} = bench( 'dispatch.when_eval', '`when` evaluation: a state-flag lookup and ten path-prefix compares', $when );
    $DISP{stat} = bench( 'dispatch.storage_nonempty_stat', 'the `storage_nonempty` stat of one file in the area (memoised in the pool; here every call)',
        sub { my @s = stat "$dir/one"; $s[7] } );
    my $body = sub { 1 };
    $DISP{count} = bench( 'dispatch.clock_and_counters', 'clock reads and counters of one call (RE-1, as counters.measured_call)', sub { measured_call( 'm/p', $body ) } );
    make_breaker() unless -f $BREAKER;
    my @sb;
    $DISP{slot} = bench( 'dispatch.breaker_slot_read', 'the breaker read of one dispatch: one stat, mtime unchanged', sub { @sb = stat $BREAKER; $sb[9] } );
    my $total = bench( 'dispatch.mock_total', 'all five parts in sequence for ONE hook handler: a floor for core\'s dispatch cost per handler (P-13), without ordering, `on-error`, the real context services or the handler call',
        sub { $ctx_new->(); $when->(); my @s = stat "$dir/one"; measured_call( 'm/p', $body ); my @t = stat $BREAKER; 1 } );
}

# ------------------------------------------------------------------ the tripwire (17.2)
if ( $want{tripwire} ) {
    no warnings 'redefine';
    my $code_src = 'sub { open( my $fh, "<", "/dev/null" ) or die "open: $!"; close $fh; 1 }';
    my $req_src   = 'sub { require strict; 1 }';
    my $bare_open = eval $code_src or die $@;    ## no critic (ProhibitStringyEval)
    my $bare_req  = eval $req_src  or die $@;    ## no critic (ProhibitStringyEval)
    my $OWN       = 0;
    my $walk      = sub {
        return if $OWN;
        my $i = 0;
        while ( defined( my $p = caller( $i++ ) ) ) {
            die "refused\n" if index( $p, 'Lazysite::Mod::' ) == 0;
        }
        return;
    };
    {
        no warnings q(once);
        *CORE::GLOBAL::open = sub (*;$@) {
            $walk->();
            return @_ == 2 ? CORE::open( $_[0], $_[1] ) : @_ == 1 ? CORE::open( $_[0] ) : CORE::open( $_[0], $_[1], @_[ 2 .. $#_ ] );
        };
        *CORE::GLOBAL::require = sub {
            $walk->();
            my $f = $_[0];
            return CORE::require($f);
        };
    }
    my $trip_open = eval $code_src or die $@;    ## no critic (ProhibitStringyEval)
    my $trip_req  = eval $req_src  or die $@;    ## no critic (ProhibitStringyEval)
    $trip_open->() or die 'the tripwire open override does not work';
    # Refused: a frame in a module package. Built by a sub compiled in that package.
    my $mod_call = eval 'package Lazysite::Mod::Probe; sub { my $c = shift; eval { $c->(); 1 } ? 0 : 1 }' or die $@; ## no critic (ProhibitStringyEval)
        # Timed at a stack depth: recurse to the depth, then time the call there.
    my $at_depth;
    $at_depth = sub {
        my ( $d, $item, $note, $code ) = @_;
        return bench( $item, $note, $code ) if $d <= 0;
        return $at_depth->( $d - 1, $item, $note, $code );
    };
    for my $depth ( 3, 25 ) {
        my $b1 = $at_depth->( $depth, "tripwire.open.bare.depth$depth", 'open and close of /dev/null, no override, call stack about this deep', $bare_open );
        my $t1 = $at_depth->( $depth, "tripwire.open.override.depth$depth", 'the same with a CORE::GLOBAL::open override that walks caller() for a Lazysite::Mod:: frame', $trip_open );
        row( item => "tripwire.open.added.depth$depth", status => 'mechanism-only', n => 1, mean => $t1->{mean} - $b1->{mean},
            p50 => $t1->{p50} - $b1->{p50}, p95 => $t1->{p95} - $b1->{p95}, unit => 'us', note => 'override minus bare: the stack walk per overridden call at this depth' );
        my $b2 = $at_depth->( $depth, "tripwire.require.bare.depth$depth", 'require of a loaded module, no override', $bare_req );
        my $t2 = $at_depth->( $depth, "tripwire.require.override.depth$depth", 'the same with a CORE::GLOBAL::require override', $trip_req );
        row( item => "tripwire.require.added.depth$depth", status => 'mechanism-only', n => 1, mean => $t2->{mean} - $b2->{mean},
            p50 => $t2->{p50} - $b2->{p50}, p95 => $t2->{p95} - $b2->{p95}, unit => 'us', note => 'override minus bare' );
    }
    bench( 'tripwire.open.refused', 'a refused open: the walk finds a Lazysite::Mod:: frame and dies, caught by the caller (the cost of a denied call)',
        sub { $mod_call->($trip_open) } );
# The override stays in this process, so later items run last or in children; remove it now.
    delete $CORE::GLOBAL::{open};
    delete $CORE::GLOBAL::{require};
}

# ------------------------------------------------------------------ page.output differential (S-8)
if ( $want{differential} ) {
    my $unit = "<div class=\"card\"><h3 id=\"s1\">Heading</h3><p>Some <a href=\"/page\">text</a> with <strong>bold</strong> and <img src=\"/a.png\" alt=\"x\" width=\"10\"></p>"
        . "<form action=\"/contact\" method=\"post\"><input type=\"text\" name=\"n\"><button type=\"submit\">Send</button></form></div>\n";
    my $scan = sub {
        my ($html)  = @_;
        my $scripts = () = $html =~ /<script\b/gix;
        my $events  = () = $html =~ /\son[a-z]+\s*=/gix;
        my $schemes = () = $html =~ /\b(?:href|src|action|formaction)\s*=\s*["']?\s*(?!https?:|mailto:|\/|\#)[a-z][a-z0-9+.-]*:/gix;
        return [ $scripts, $events, $schemes ];
    };
    my $differential = sub {
        my ( $in,     $out )   = @_;
        my ( $before, $after ) = ( $scan->($in), $scan->($out) );
        return ( $after->[0] > $before->[0] || $after->[1] > $before->[1] || $after->[2] > $before->[2] ) ? 0 : 1;
    };
    for my $kb ( 5, 20, 100 ) {
        my $in  = $unit x int( $kb * 1024 / length $unit );
        my $out = $in . '<p>added by the filter</p>';
        bench( "page_output.differential.${kb}kb", "a regex stand-in for the differential check: count script elements, event attributes and URL schemes outside the allowlist in the page before and after the filter, refuse if any rose; page about $kb KB (a lower bound: the real check also sanitises)",
            sub { $differential->( $in, $out ) }, reps => 600, budget_s => 6 );
    }
}

# ------------------------------------------------------------------ the load-time optree walk (17.1)
if ( $want{optree} ) {
    my $root  = $opt{root};
    my @files = ("$root/lib/Lazysite/Remap.pm");
    unshift @INC, "$root/lib";
    require Lazysite::Extensions;
    my $xd = Lazysite::Extensions::extensions_dir($root);
    File::Find::find( { no_chdir => 1, wanted => sub { push @files, $File::Find::name if /\.pm\z/ && $File::Find::name =~ m{/lib/} } }, $xd )
        if -d $xd;
    @files = grep { -f } sort @files;
    @files = @files[ 0 .. 2 ]  if $ST && @files > 3;
    @files = @files[ 0 .. 59 ] if @files > 60;
    my $child = <<'CHILD';
use strict; use warnings; use B; use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);
my ($path, $reps) = @ARGV;
my %REF = map { $_ => 1 } qw(open sysopen open_dir readdir unlink rename mkdir rmdir chmod chown utime symlink link readlink truncate glob stat lstat
  ftrread ftrwrite ftrexec fteread ftewrite fteexec ftis ftsize ftmtime ftatime ftctime ftrowned fteowned ftzero ftsock ftchr ftblk ftfile ftdir ftpipe ftsuid ftsgid ftsvtx ftlink fttty fttext ftbinary
  socket connect bind listen accept send recv system exec backtick fork wait kill syscall entereval require dofile);
my ($ops, %R); sub B::OP::p0w { $ops++; my $n = $_[0]->name; $R{$n}++ if $REF{$n}; }
my $src = do { local (@ARGV, $/) = ($path); <> };
my ($pkg) = $src =~ /^\s*package\s+([\w:]+)\s*;/m or do { print "NOPKG\n"; exit 0 };
my $t0 = clock_gettime(CLOCK_MONOTONIC);
eval { require $path; 1 } or do { my $e = $@; $e =~ s/\s+/ /g; print "COMPILE_FAIL $e\n"; exit 0 };
my $t1 = clock_gettime(CLOCK_MONOTONIC);
my @cv;
{ no strict 'refs';
  for my $n (sort keys %{"${pkg}::"}) {
    next unless defined &{"${pkg}::$n"};
    my $o = B::svref_2object(\&{"${pkg}::$n"});
    next unless $o->isa('B::CV') && ${$o->ROOT} && $o->FILE eq $path;
    push @cv, $o;
  } }
my @w;
for my $r (1 .. $reps) {
  $ops = 0; %R = ();
  my $a = clock_gettime(CLOCK_MONOTONIC);
  B::walkoptree($_->ROOT, 'p0w') for @cv;
  push @w, (clock_gettime(CLOCK_MONOTONIC) - $a) * 1e3;
}
my @s = sort { $a <=> $b } @w;
printf "OK %d %d %.3f %.4f %.4f %s\n", scalar(@cv), $ops, ($t1-$t0)*1e3, $w[0], $s[int(@s/2)], join(',', map { "$_=$R{$_}" } sort keys %R) || '-';
CHILD
    my ( @compile, @first, @med, @per_op );
    my ( $tot_ops, $nfiles, $fails ) = ( 0, 0, 0 );
    my %refused;
    my $t_end = now() + ( $ST ? 30 : 240 );
    for my $f (@files) {
        last if now() > $t_end;
        ( my $lib = $f ) =~ s{/lib/.*}{/lib};
        my $err = Symbol::gensym();
        my $pid = IPC::Open3::open3( my $in, my $out, $err, $^X, "-I$root/lib", "-I$lib", '-e', $child, $f, ( $ST ? 2 : 20 ) );
        close $in;
        my $l = <$out>;
        { local $/; my $e = <$err>; }
        waitpid $pid, 0;
        if ( !defined $l || $l !~ /^OK (\d+) (\d+) ([\d.]+) ([\d.]+) ([\d.]+) (\S+)/ ) { $fails++; next }
        my ( $ncv, $ops, $comp, $first, $med, $ref ) = ( $1, $2, $3, $4, $5, $6 );
        next unless $ops;
        $nfiles++;
        $tot_ops += $ops;
        push @compile, $comp;
        push @first,   $first;
        push @med,     $med;
        push @per_op,  $med * 1e6 / $ops;    # ns per op
        for my $p ( grep { length } split /,/, $ref eq '-' ? '' : $ref ) { my ( $k, $v ) = split /=/, $p; $refused{$k} += $v }
    }
    if ( !$nfiles ) { status_row( 'optree.walk', 'failed', "no file could be compiled and walked ($fails failed)" ) }
    else {
        my $names = join ', ', map { "$_=$refused{$_}" } sort { $refused{$b} <=> $refused{$a} } keys %refused;
        row( item => 'optree.walk_median', status => 'mechanism-only', stats => stats(@med), unit => 'ms', warmup => 0, reps => $nfiles,
            note => "B::walkoptree over every named sub of $nfiles module files (lib/Lazysite/Remap.pm and the extensions' payload libs), median of repeated walks per file; $tot_ops ops in all; refused-op hits by name (17.1 list, names only, argument checks not applied: the false-positive spike's raw count): " . ( length $names ? $names : 'none' ) );
        row( item => 'optree.walk_first', status => 'mechanism-only', stats => stats(@first), unit => 'ms', warmup => 0, reps => $nfiles,
            note => 'the first walk of each file (cold op memory)' );
        row( item => 'optree.walk_per_op', status => 'mechanism-only', stats => stats(@per_op), unit => 'ns', warmup => 0, reps => $nfiles,
            note => 'walk median divided by ops in the file' );
        row( item => 'optree.compile', status => 'mechanism-only', stats => stats(@compile), unit => 'ms', warmup => 0, reps => $nfiles,
            note => "require of each file in a fresh perl ($fails of " . scalar(@files) . ' files failed to compile or had no named subs); the walk is added to this at load' );
    }
}

# ------------------------------------------------------------------ the deny-set stat (CORE 5.16) and the hit path's added work (CORE 5.15)
if ( $want{denyset} ) {
    my $sizes  = $ST ? [ 20, 200 ] : [ 1_000, 10_000, $opt{deny_files} ];
    my $future = time + 3600;
    my $deny_p95;
    my $flags = "$scratch/flags.json";
    open my $fl, '>', $flags or die $!;
    print {$fl} '{}';
    close $fl;
    for my $size ( @{$sizes} ) {
        my $d = "$scratch/deny-$size";
        make_path($d);
        my $t0 = now();
        for my $i ( 1 .. $size ) {
            my $p = sprintf '%s/%032x', $d, $i * 2654435761;
            open my $f, '>', $p or die "$p: $!";
            print {$f} "mod reason\n";
            close $f;
            utime $future, $future, $p;
        }
        my $mk      = now() - $t0;
        my @present = map { sprintf '%s/%032x', $d, $_ * 2654435761 } 1 .. 64;
        my @absent  = map { sprintf '%s/%032x', $d, ( $_ * 2654435761 ) + 1 } 1 .. 64;
        my ( $pi, $ai ) = ( 0, 0 );
        my $pr = bench( "denyset.stat_present.$size", "stat of a listed address's file, $size files in one directory, dentries cached (created $size files in " . sprintf( '%.1f', $mk ) . ' s)',
            sub { my @s = stat $present[ $pi++ % 64 ]; $s[9] } );
        my $ab = bench( "denyset.stat_absent.$size", "stat of an address not listed (the usual request), $size files, dentries cached; after a reboot or cache drop the first lookups cost a disk read and are NOT measured (dropping caches needs root)",
            sub { my @s = stat $absent[ $ai++ % 64 ]; $s[9] } );
        $deny_p95 = $ab->{p95} if $size == $sizes->[-1];
        remove_tree($d) unless $size == $sizes->[-1];
    }
    # The rest of the hit path's added work, memoised decision file and ten gate prefixes.
    my $f1 = bench( 'hit_addons.stat_flags_json', 'one stat of flags.json (the decision file\'s flags identity, HP-2)', sub { my @s = stat $flags; $s[9] } );
    my $dec = "$scratch/decisions";
    open my $df, '>', $dec or die $!;
    print {$df} "lazysite-hot 2 1 1 x\n";
    close $df;
    my $f2 = bench( 'hit_addons.stat_decision_file', 'one stat of the decision file to confirm the memoised copy (the pool\'s per-hit check)', sub { my @s = stat $dec; $s[9] } );
    my @pre  = map { "/section$_/" } 1 .. 10;
    my $path = '/docs/reference/page';
    my $f3 = bench( 'hit_addons.ten_prefix_check', 'HP-3: the request path against ten request.gate prefixes', sub { for my $p (@pre) { return 1 if index( $path, $p ) == 0 } 0 } );
    my $sum = ( $f1->{p95} + $f2->{p95} + $f3->{p95} + ( $deny_p95 // 0 ) ) / 1000;
    row( item => 'hit_addons.total_p95', status => 'mechanism-only', n => 1, mean => $sum, p50 => $sum, p95 => $sum, unit => 'ms',
        note => 'sum of the p95s above and the deny-set stat at the largest size, in ms: the added work per hit that CORE 5.15 lists, to be set against today\'s pooled hit (cache_hit.pool.cpu) and its 1.2x ceiling by p0-summary.pl' );
}

# ------------------------------------------------------------------ what needs the refactored code
if ( $want{needs} ) {
    my @needs = (
        [ 'core_dispatch.real', 'P-13: core\'s own dispatch cost per handler with the real context, `when`, ordering, on-error and the handler call; dispatch.mock_total is the floor' ],
        [ 'counters.real', 'RE-1/RE-2 counters inside the real dispatcher, including the window flush; counters.measured_call and counters.sampled_call are the mechanism' ],
        [ 'tripwire.real', 'the 17.2 overrides installed by core before any module compiles, with core\'s own-call flag and the ten overridden ops; tripwire.* measures open and require only' ],
        [ 'optree.walk_at_load', 'the 17.1 loader repeating the walk with the argument checks (non-constant require, entersub names, ENV, method_named); optree.* is the by-name walk' ],
        [ 'page_output.differential_real', 'the S-8 sanitiser and the real differential check over parsed HTML; page_output.differential.* is a regex stand-in' ],
        [ 'breaker.slot_real_under_cgi', 'the real breaker.slots file written by core with registry generations; breaker.* is the file layout of CORE 5.17 as a stand-in' ],
        [ 'rate.real', 'the real $ctx->rate with max_keys, per-bucket window keys and shared flock; rate.* is the mechanism of MODULE-SPEC 8.5' ],
        [ 'cache_hit.all_mechanisms', 'the pooled hit with decision file, deny-set, ten gate prefixes and a visitor token in the page against the 1.2x ceiling (CORE 5.15, C-29); only today\'s hit and the added work are measured' ],
        [ 'crossing.isolation', 'the isolation crossing against the 6 ms ceiling: the phase-0 isolation spike (MIGRATION phase 0 item 5), on a lab host with root, not this script' ],
    );
    status_row( $_->[0], 'needs-phase-1', $_->[1] ) for @needs;
}
exit 0;

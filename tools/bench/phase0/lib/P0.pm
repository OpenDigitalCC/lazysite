package P0;

# Shared helpers of the phase-0 measurement scripts (tools/bench/phase0/): the
# clock, the statistics, the host facts and the one results writer. Core-only Perl.
#
# A script calls P0::init( out => DIR, self_test => 0|1 ), then P0::row() once per
# measured quantity. Every row goes to DIR/results.jsonl (one JSON object per line)
# and DIR/results.tsv (the same, flat). In self-test mode nothing is written and
# every timed loop is reduced to one pass: the script proves it runs, not what it costs.
use strict;
use warnings;
use Exporter 'import';
use JSON::PP    ();
use POSIX       ();
use Time::HiRes qw(clock_gettime CLOCK_MONOTONIC);

our @EXPORT_OK = qw(now stats row time_calls percentile host_facts self_test status_row);

my ( $OUT, $SELF, %HOST, $JSONL, $TSV );
my $SUFFIX   = q();
my @TSV_COLS = qw(item status n mean p50 p95 unit warmup reps note);

sub init {
    my (%o) = @_;
    $SELF = $o{self_test} ? 1 : 0;
    $OUT  = $o{out};
    return if $SELF;
    die "P0::init: out is required\n" unless defined $OUT && length $OUT;
    mkdir $OUT                        unless -d $OUT;
    my $new_tsv = !-s "$OUT/results.tsv";
    open $JSONL, '>>', "$OUT/results.jsonl" or die "$OUT/results.jsonl: $!\n";
    open $TSV,   '>>', "$OUT/results.tsv"   or die "$OUT/results.tsv: $!\n";
    $JSONL->autoflush(1);
    $TSV->autoflush(1);
    print {$TSV} join( "\t", @TSV_COLS, 'host' ), "\n" if $new_tsv;
    return;
}

sub self_test { return $SELF }

# set_suffix( ".ext0" ): appended to every item name written from here on (a run in another condition).
sub set_suffix { $SUFFIX = $_[0] // q(); return }

sub now { return clock_gettime(CLOCK_MONOTONIC) }

# percentile( \@sorted, 0.95 ): nearest rank.
sub percentile {
    my ( $s, $q ) = @_;
    return undef unless @{$s};
    my $i = POSIX::ceil( $q * @{$s} ) - 1;
    $i = 0 if $i < 0;
    return $s->[$i];
}

# stats( @values ) -> { n, mean, p50, p95, min, max }
sub stats {
    my @v = sort { $a <=> $b } grep { defined } @_;
    return { n => 0 } unless @v;
    my $sum = 0;
    $sum += $_ for @v;
    return {
        n    => scalar @v,
        mean => $sum / @v,
        p50  => percentile( \@v, 0.50 ),
        p95  => percentile( \@v, 0.95 ),
        min  => $v[0],
        max  => $v[-1],
    };
}

# time_calls( \&code, warmup => N, reps => N, budget_s => S, unit_us => 1 )
# -> list of per-call wall times in MICROSECONDS, one per repetition.
# A call under about 5 us is timed in batches (the clock read is itself 0.1 to 0.2 us), and a
# repetition is then the batch's mean: the p95 of batch means understates the tail of single
# calls, which the README says. Stops early when budget_s seconds are spent.
sub time_calls {
    my ( $code, %o ) = @_;
    my $warm   = $SELF ? 1 : ( $o{warmup} // 200 );
    my $reps   = $SELF ? 1 : ( $o{reps}   // 1000 );
    my $budget = $o{budget_s} // 20;
    $code->() for 1 .. $warm;
    # Estimate one call, to size a batch.
    my $t0  = now();
    my $est = 50;
    $code->() for 1 .. $est;
    my $per = ( now() - $t0 ) / $est * 1e6;                        # us per call
    my $k   = $per >= 5 ? 1 : int( 500 / ( $per || 0.05 ) ) + 1;
    $k = 1       if $SELF;
    $k = 200_000 if $k > 200_000;
    my @out;
    my $t_end = now() + $budget;
    for ( 1 .. $reps ) {
        my $a = now();
        $code->() for 1 .. $k;
        push @out, ( now() - $a ) / $k * 1e6;
        last if now() > $t_end;
    }
    return @out;
}

sub _read1 {
    my ($f) = @_;
    open my $fh, '<', $f or return '';
    local $/;
    my $t = <$fh>;
    close $fh;
    return $t // '';
}

sub host_facts {
    return \%HOST if %HOST;
    my $cpu     = _read1('/proc/cpuinfo');
    my ($model) = $cpu                        =~ /^model name\s*:\s*(.+?)\s*$/m;
    my $ncpu    = () = $cpu                   =~ /^processor\s*:/mg;
    my ($mem)   = _read1('/proc/meminfo')     =~ /^MemTotal:\s+(\d+)\s+kB/m;
    my ($load)  = _read1('/proc/loadavg')     =~ /^(\S+\s+\S+\s+\S+)/;
    my ($aff)   = _read1('/proc/self/status') =~ /^Cpus_allowed_list:\s*(\S+)/m;
    my $deb     = _read1('/etc/debian_version');
    $deb =~ s/\s+\z//;
    my @u    = POSIX::uname();
    my $nice = eval { getpriority( 0, 0 ) };
    %HOST = (
        kernel        => $u[2],
        machine       => $u[4],
        cpu_model     => $model // 'unknown',
        vcpus         => $ncpu,
        mem_kb        => $mem  // 0,
        loadavg_start => $load // '',
        cpus_allowed  => $aff  // '',
        nice          => $nice // '',
        debian        => $deb,
        perl          => sprintf( '%vd', $^V ),
        hypervisor    => ( $cpu =~ /^flags\s*:.*\bhypervisor\b/m ? 'yes' : 'no' ),
        clocksource => _first_line('/sys/devices/system/clocksource/clocksource0/current_clocksource'),
        commit     => $ENV{P0_COMMIT}  // '',
        version    => $ENV{P0_VERSION} // '',
        workdir_fs => $ENV{P0_FSTYPE}  // q(),
    );
    return \%HOST;
}

sub _first_line {
    my $t = _read1( $_[0] );
    $t =~ s/\s.*//s;
    return $t;
}

sub _fmt {
    my ($v) = @_;
    return '' unless defined $v;
    return $v unless $v =~ /\A-?\d+(?:\.\d+)?(?:e[-+]?\d+)?\z/i;
    return sprintf( '%.4g', $v );
}

# row( item => 'clock.monotonic', status => 'measured', stats => {...} | n/mean/p50/p95, unit => 'us', note => '...' )
# status is one of: measured, mechanism-only, needs-phase-1, skipped, failed.
sub row {
    my (%r) = @_;
    if ( my $s = delete $r{stats} ) { @r{qw(n mean p50 p95 min max)} = @{$s}{qw(n mean p50 p95 min max)} }
    $r{status} //= 'measured';
    $r{item} .= $SUFFIX;
    if ($SELF) {
        print "self-test ok: $r{item} ($r{status})\n";
        return;
    }
    $r{host} = host_facts();
    my $j = JSON::PP->new->canonical->utf8;
    print {$JSONL} $j->encode( \%r ), "\n";
    my $h = join ';', map { "$_=$r{host}{$_}" } qw(kernel cpu_model vcpus mem_kb perl nice loadavg_start);
    print {$TSV} join( "\t", ( map { _fmt( $r{$_} ) } @TSV_COLS ), $h ), "\n";
    printf "%-34s %-15s n=%-6s mean=%-9s p50=%-9s p95=%-9s %s\n", $r{item}, $r{status}, _fmt( $r{n} ),
        _fmt( $r{mean} ), _fmt( $r{p50} ), _fmt( $r{p95} ), $r{unit} // '';
    return;
}

# status_row( item, status, note ): an item with no figure (needs phase 1, skipped, failed).
sub status_row {
    my ( $item, $status, $note ) = @_;
    return row( item => $item, status => $status, note => $note );
}

1;

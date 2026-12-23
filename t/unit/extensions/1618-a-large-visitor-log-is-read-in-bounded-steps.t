#!/usr/bin/perl
# SM1618: a large visitor-log read saved its progress only at the end, so a read
# that outlasted the front end's timeout was lost and the next call met the same
# work. The ingest now works in bounded steps: a budget per call (stats.conf
# `ingest_max_lines` for an exact count, `ingest_seconds` for time), the byte
# offsets saved with the cache when it is spent, and a reply that says the read
# is partial and how much remains.
#
# The reference for every comparison is ONE unbounded read of the same logs: the
# answer after the last step must equal it, or the steps lost or doubled a line.
use strict;
use warnings;
use Test::More;
use JSON::PP   qw(decode_json encode_json);
use POSIX      qw(strftime);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $extension = repo_root() . '/extensions/stats.pl';
ok( -f $extension, 'the stats extension is present' );

my ( $OLD_DAY_LINES, $NEW_DAY_LINES, $BUDGET ) = ( 60, 50, 40 );
my $BASE = time() - 600;

sub fixture {
    my ($conf) = @_;
    my $d = site_tempdir();
    make_path("$d/lazysite/cache");
    make_path("$d/lazysite/logs");
    open my $cf, '>', "$d/lazysite/lazysite.conf" or die $!;
    print $cf "site_url: https://demo.example.io\nfirst_party: true\n";
    close $cf;
    if ($conf) {
        open my $sf, '>', "$d/lazysite/stats.conf" or die $!;
        print $sf $conf;
        close $sf;
    }
    return $d;
}

# The same lines in every fixture: an older day (closed) and today.
sub fill {
    my ($d) = @_;
    my $now = $BASE;    # one instant for every fixture, or the events differ by a second
    my @plan = ( [ $now - 3 * 86400, $OLD_DAY_LINES, 'o' ], [ $now, $NEW_DAY_LINES, 'n' ] );
    for my $p (@plan) {
        my ( $when, $n, $tag ) = @$p;
        my $day = strftime( '%Y%m%d', gmtime($when) );
        open my $fh, '>>', "$d/lazysite/logs/access-$day.jsonl" or die $!;
        for my $i ( 1 .. $n ) {
            print $fh encode_json( {
                    t  => $when + $i,
                    p  => '/page-' . ( $i % 7 ),
                    s  => 200,
                    b  => 100 + $i,
                    ua => 'Mozilla/5.0 Chrome/120',
                    v  => "$tag-visitor-$i",
                    r  => '-',
            } ) . "\n";
        }
        close $fh;
    }
    return;
}

sub export {
    my ($d) = @_;
    local $ENV{DOCUMENT_ROOT} = $d;
    my $out = qx($^X \Q$extension\E --export --window 30 2>/dev/null);
    return decode_json($out);
}

sub read_cache {
    my ($d) = @_;
    open my $fh, '<', "$d/lazysite/cache/stats-export.json" or return undef;
    local $/;
    return decode_json(<$fh>);
}

# The answer with what is allowed to differ taken out: the clock, and the
# work counters and partial fields (which are the point of the difference, asserted separately).
sub settled {
    my ($v) = @_;
    my %c = %$v;
    delete @c{qw(generated partial ingest work)};
    return \%c;
}

sub log_files { my ($d) = @_; return sort glob "$d/lazysite/logs/access-*.jsonl" }

subtest 'a log larger than the budget is read over several calls' => sub {
    my $ref = fixture( 'ingest_seconds: 0' . "\n" );
    fill($ref);
    my $unbounded = export($ref);
    ok( !exists $unbounded->{partial}, 'an unbounded read is not partial' );
    is( $unbounded->{totals}{pageviews}, $OLD_DAY_LINES + $NEW_DAY_LINES, 'and counts every line' );

    my $d = fixture("ingest_max_lines: $BUDGET\n");
    fill($d);
    my @files = log_files($d);
    my $total = 0;
    $total += -s $_ for @files;

    my $one = export($d);
    ok( $one->{partial}, 'the first call says the read is partial' );
    is( $one->{ingest}{lines_read}, $BUDGET, 'having taken exactly the line budget' );
    ok( $one->{ingest}{remaining_bytes} > 0, 'and says how much remains' );
    is( $one->{totals}{pageviews}, $BUDGET, 'its figures cover only what was read' );

    my $c1       = read_cache($d);
    my ($first)  = map { ( $_ =~ m{([^/]+)$} )[0] } $files[0];
    my $want_off = 0;
    {
        open my $fh, '<', $files[0] or die $!;
        for ( 1 .. $BUDGET ) { my $l = <$fh>; $want_off += length $l }
    }
    is( $c1->{files}{$first}, $want_off,
        'the offset was saved at the end of the last line taken, on a line boundary' );
    is( $one->{ingest}{remaining_bytes}, $total - $want_off, 'remaining bytes is the whole log less that offset' );

    my $two = export($d);
    ok( $two->{partial}, 'the second call is partial too' );
    is( $two->{ingest}{lines_read}, $BUDGET, 'it took the next budget, from the saved offset' );
    ok( $two->{ingest}{remaining_bytes} < $one->{ingest}{remaining_bytes}, 'with less remaining' );
    is( $two->{totals}{pageviews}, 2 * $BUDGET, 'and its figures add the new lines to the saved ones' );

    my $three = export($d);
    ok( !exists $three->{partial}, 'the last call is not partial' );
    ok( !exists $three->{ingest},  'and carries no remaining count' );
    is( $three->{totals}{pageviews}, $OLD_DAY_LINES + $NEW_DAY_LINES, 'every line counted once across the calls' );
    is_deeply( settled($three), settled($unbounded),
        'the last answer equals one unbounded read' )
        or diag( explain( [ settled($three), settled($unbounded) ] ) );
};

subtest 'a call stopped at the budget leaves a cache the next call continues from' => sub {
    my $d = fixture("ingest_max_lines: $BUDGET\n");
    fill($d);
    my $one = export($d);
    ok( $one->{partial}, 'stopped at the budget' );

    my $c = read_cache($d);
    ok( $c && ( $c->{v} // 0 ) == 3, 'a cache was written, at v3 (the split core: SM1643 F3)' );
    my ($old) = log_files($d);
    ok( -s $old > ( $c->{files}{ ( $old =~ m{([^/]+)$} )[0] } // 0 ) && $c->{files}{ ( $old =~ m{([^/]+)$} )[0] } > 0,
        'its offset is part way into the first file' );

    # The closed day is half read: it must not be written as the day's final
    # record, or its remaining lines would never reach it.
    my $closed = join '-', $old =~ m{access-(\d{4})(\d{2})(\d{2})};
    ok( !-f "$d/lazysite/stats/daily/$closed.json", 'no durable day file is written for a day read in part' );
    ok( !$c->{final} || !%{ $c->{final} }, 'and no day is marked final' );

    my $guard = 0;
    my $r;
    while ( $guard++ < 10 ) {
        $r = export($d);
        last unless $r->{partial};
    }
    ok( !$r->{partial},                            'later calls finish the read' );
    ok( -f "$d/lazysite/stats/daily/$closed.json", 'and the closed day is written once it is whole' );
    my $day = decode_json( do { open my $fh, '<', "$d/lazysite/stats/daily/$closed.json" or die $!; local $/; <$fh> } );
    my $pv = $day->{day}{pageviews} // $day->{pageviews};
    is( $pv, $OLD_DAY_LINES, 'with every line of that day in it' );
};

subtest 'a call that finds nothing new answers unchanged' => sub {
    my $d = fixture("ingest_max_lines: $BUDGET\n");
    fill($d);
    my $r;
    for ( 1 .. 3 ) { $r = export($d) }
    ok( !$r->{partial}, 'the read is complete' );
    my $before_cache = read_cache($d);

    my $again = export($d);
    ok( !exists $again->{partial}, 'the next call is not partial' );
    is_deeply( settled($again), settled($r), 'and its answer is unchanged' );
    my $after_cache = read_cache($d);
    is_deeply( $after_cache->{files}, $before_cache->{files}, 'with the offsets where they were' );
    is_deeply( $after_cache->{days}, $before_cache->{days}, 'and the day buckets as they were' );
};

subtest 'a line added after a partial read is picked up when the read finishes' => sub {
    my $d = fixture("ingest_max_lines: $BUDGET\n");
    fill($d);
    my $one = export($d);
    ok( $one->{partial}, 'partial first' );
    my ($last_file) = ( log_files($d) )[-1];
    open my $fh, '>>', $last_file or die $!;
    print $fh encode_json( { t => time() - 5, p => '/late', s => 200, b => 1, ua => 'Mozilla/5.0 Chrome/120', v => 'late-visitor', r => '-' } ) . "\n";
    close $fh;
    my $r;
    $r = export($d) for 1 .. 4;
    ok( !$r->{partial}, 'finished' );
    is( $r->{totals}{pageviews}, $OLD_DAY_LINES + $NEW_DAY_LINES + 1, 'every line, the late one included' );
};

subtest 'the time budget stops a read at a real deadline, on a fake clock' => sub {
    # No busy loop and no sleeping: the extension is run under a stand-in for
    # `time` that moves one second on every call, so a budget of two seconds is
    # spent after the first clock check past the start. The clock is read every
    # 64 lines, so the stop falls on a multiple of 64 lines.
    my $lines = 300;
    my $d     = fixture("ingest_seconds: 2\n");
    my $now   = $BASE;
    my $day   = strftime( '%Y%m%d', gmtime($now) );
    open my $fh, '>', "$d/lazysite/logs/access-$day.jsonl" or die $!;
    for my $i ( 1 .. $lines ) {
        print $fh encode_json( { t => $now + $i, p => '/page-' . ( $i % 7 ), s => 200, b => 10,
                ua => 'Mozilla/5.0 Chrome/120', v => "t-visitor-$i", r => '-' } ) . "\n";
    }
    close $fh;
    my $ref = fixture("ingest_seconds: 0\n");
    open my $rf,  '>', "$ref/lazysite/logs/access-$day.jsonl" or die $!;
    open my $src, '<', "$d/lazysite/logs/access-$day.jsonl"   or die $!;
    print $rf $_ while <$src>;
    close $rf;
    close $src;

    my $slow = sub {
        my ($dir) = @_;
        local $ENV{DOCUMENT_ROOT} = $dir;
        my $code = q{BEGIN { my $t = CORE::time(); *CORE::GLOBAL::time = sub { return $t += 1 } } @ARGV = ('--export', '--window', '30'); do $ENV{STATS_PL} or die $@ || $!;};
        local $ENV{STATS_PL} = $extension;
        return decode_json(qx($^X -e \Q$code\E 2>/dev/null));
    };
    my $unbounded = export($ref);
    my $one       = $slow->($d);
    ok( $one->{partial}, 'a read that outlasts its seconds stops and says it is partial' )
        or diag explain $one;
    my $n = $one->{ingest}{lines_read};
    ok( $n > 0 && $n < $lines, "having taken some lines but not all ($n of $lines)" );
    is( $n % 64, 0, 'at a clock check, which is every 64 lines' );
    my $c = read_cache($d);
    ok( $c && $c->{files}{"access-$day.jsonl"} > 0, 'its offset was saved with the cache' );

    my $r     = $one;
    my $steps = 1;
    while ( $r->{partial} && $steps++ < 10 ) { $r = $slow->($d) }
    ok( !$r->{partial}, 'later calls on the same clock finish the read' );
    is_deeply( settled($r), settled($unbounded), 'and the answer equals one unbounded read' );
};

subtest 'the server-log ingest is bounded the same way' => sub {
    my $d   = fixture("ingest_max_lines: 25\n");
    my $log = "$d/access.log";
    open my $fh, '>', $log or die $!;
    my $now = time() - 600;
    for my $i ( 1 .. 60 ) {
        my $stamp = strftime( '%d/%b/%Y:%H:%M:%S +0000', gmtime( $now + $i ) );
        print $fh qq{198.51.$i.7 - - [$stamp] "GET /page-} . ( $i % 5 ) . qq{ HTTP/1.1" 200 512 "-" "Mozilla/5.0 Chrome/120"\n};
    }
    close $fh;
    local $ENV{LAZYSITE_ACCESS_LOG} = $log;
    my $ref_dir = fixture("ingest_seconds: 0\n");
    my $unbounded = do { local $ENV{DOCUMENT_ROOT} = $ref_dir; decode_json(qx($^X \Q$extension\E --export --window 30 2>/dev/null)) };
    is( $unbounded->{source}, 'server-log', 'the fixture reads the server log' );

    my $one = export($d);
    ok( $one->{partial}, 'a bounded server-log read is partial' );
    is( $one->{ingest}{lines_read}, 25, 'at the line budget' );
    my $r = $one;
    my $n = 1;
    while ( $r->{partial} && $n++ < 6 ) { $r = export($d) }
    ok( !$r->{partial}, 'and finishes' );
    is_deeply( settled($r), settled($unbounded), 'equal to one unbounded read' );
};

sub run_args {
    my ( $d, @args ) = @_;
    local $ENV{DOCUMENT_ROOT} = $d;
    my $out = run_child( [ $^X, $extension, @args ], stderr => 'discard' )->{out};
    return decode_json( length $out ? $out : '{}' );
}

sub fp_line {
    my ( $when, $i ) = @_;
    return encode_json( { t => $when + $i, p => '/page-' . ( $i % 7 ), s => 200, b => 10,
            ua => 'Mozilla/5.0 Chrome/120', v => "x-visitor-$i", r => '-' } ) . "\n";
}

sub sl_line {
    my ( $when, $i ) = @_;
    my $stamp = strftime( '%d/%b/%Y:%H:%M:%S +0000', gmtime( $when + $i ) );
    return qq{198.51.$i.7 - - [$stamp] "GET /page-} . ( $i % 5 ) . qq{ HTTP/1.1" 200 512 "-" "Mozilla/5.0 Chrome/120"\n};
}

subtest 'a selector export after a partial read says it is partial' => sub {
    my $d = fixture("ingest_max_lines: $BUDGET\n");
    fill($d);
    for my $sel ( ['--index'], [ '--day', strftime( '%Y-%m-%d', gmtime($BASE) ) ], [ '--month', strftime( '%Y-%m', gmtime($BASE) ) ] ) {
        my $r = run_args( $d, '--export', @$sel, '--window', 30 );
        ok( $r->{partial}, "$sel->[0] carries the partial marker" ) or diag explain $r;
        ok( $r->{ingest}{remaining_bytes} > 0, 'and what remains' );
        last;    # one call is one step: a second selector call would read the next step
    }
};

subtest 'the rollup job reads to the end in one pass' => sub {
    my $d = fixture("ingest_max_lines: $BUDGET\n");
    fill($d);
    my $r = run_args( $d, '--export', '--index', '--no-budget', '--docroot', $d );
    ok( !$r->{partial}, 'no partial marker' ) or diag explain $r;
    is( scalar @{ $r->{days} || [] }, 2, 'both days are in the index, so the day files were closed' );
    my $w = export($d);
    ok( !$w->{partial}, 'and the next read has nothing left' );
    is( $w->{totals}{pageviews}, $OLD_DAY_LINES + $NEW_DAY_LINES, 'every line counted' );
    my $job = repo_root() . '/lib/Lazysite/Daemon/Jobs.pm';
    my $src = do { open my $fh, '<', $job or die $!; local $/; <$fh> };
    like( $src, qr/'--export',\s*'--index',\s*'--no-budget'/, 'the job passes --no-budget' );
};

subtest 'a recount finishes in one pass under a tiny line budget' => sub {
    my $d = fixture("ingest_max_lines: 5\n");
    fill($d);
    my $r = run_args( $d, '--recount', '--apply' );
    ok( $r->{ok},       'the recount ran' ) or diag explain $r;
    ok( !$r->{partial}, 'and was not partial' );
    my $total = 0;
    for my $f ( glob "$d/lazysite/stats/daily/*.json" ) {
        my $j = decode_json( do { open my $fh, '<', $f or die $!; local $/; <$fh> } );
        $total += $j->{pageviews} // $j->{day}{pageviews} // 0;
    }
    is( $total, $OLD_DAY_LINES + $NEW_DAY_LINES, 'every line is in the rebuilt day files' );
};

subtest 'an incomplete trailing line is read once it is complete (first-party)' => sub {
    my $d   = fixture("ingest_seconds: 0\n");
    my $day = strftime( '%Y%m%d', gmtime($BASE) );
    my $log = "$d/lazysite/logs/access-$day.jsonl";
    open my $fh, '>', $log or die $!;
    print $fh fp_line( $BASE, $_ ) for 1 .. 5;
    my $last = fp_line( $BASE, 6 );
    print $fh substr( $last, 0, 20 );
    close $fh;
    is( export($d)->{totals}{pageviews}, 5, 'the unfinished line is not counted' );
    open $fh, '>>', $log or die $!;
    print $fh substr( $last, 20 );
    close $fh;
    is( export($d)->{totals}{pageviews}, 6, 'and is counted once it is whole' );
};

subtest 'a file cut shorter between steps is read again from the start (first-party)' => sub {
    my $d = fixture("ingest_max_lines: $BUDGET\n");
    fill($d);
    my $one = export($d);
    ok( $one->{partial}, 'partial first' );
    my ($old) = log_files($d);
    open my $fh, '>', $old or die $!;
    print $fh fp_line( $BASE - 3 * 86400, $_ ) for 1 .. 10;
    close $fh;
    my $r = $one;
    my $n = 0;
    while ( $r->{partial} && $n++ < 6 ) { $r = export($d) }
    ok( !$r->{partial}, 'the read finishes' );
    my $c = read_cache($d);
    is( $c->{files}{ "access-" . strftime( '%Y%m%d', gmtime( $BASE - 3 * 86400 ) ) . ".jsonl" }, -s $old, 'the cut file is read to its new end' );
};

subtest 'an incomplete trailing line is read once it is complete (server log)' => sub {
    my $d   = fixture("ingest_seconds: 0\n");
    my $log = "$d/access.log";
    local $ENV{LAZYSITE_ACCESS_LOG} = $log;
    open my $fh, '>', $log or die $!;
    print $fh sl_line( $BASE, $_ ) for 1 .. 5;
    my $last = sl_line( $BASE, 6 );
    print $fh substr( $last, 0, 30 );
    close $fh;
    is( export($d)->{totals}{pageviews}, 5, 'the unfinished line is not counted' );
    my $c = read_cache($d);
    is( $c->{offset}, ( -s $log ) - 30, 'the offset stops at the end of the last whole line' );
    open $fh, '>>', $log or die $!;
    print $fh substr( $last, 30 );
    close $fh;
    is( export($d)->{totals}{pageviews}, 6, 'and it is counted once whole' );
};

subtest 'a log cut shorter between steps starts again (server log)' => sub {
    my $d   = fixture("ingest_max_lines: 25\n");
    my $log = "$d/access.log";
    local $ENV{LAZYSITE_ACCESS_LOG} = $log;
    open my $fh, '>', $log or die $!;
    print $fh sl_line( $BASE, $_ ) for 1 .. 60;
    close $fh;
    my $one = export($d);
    ok( $one->{partial}, 'partial first' );
    open $fh, '>', $log or die $!;
    print $fh sl_line( $BASE, $_ ) for 1 .. 10;
    close $fh;
    my $r = export($d);
    ok( !$r->{partial}, 'the cut log is read whole' );
    is( $r->{totals}{pageviews}, 10, 'counting only what it now holds' );
};

done_testing();

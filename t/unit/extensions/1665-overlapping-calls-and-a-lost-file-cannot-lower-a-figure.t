#!/usr/bin/perl
# SM1643 (review F1, F2, F4, F5): TWO CALLS AT ONCE, AND A FILE THAT GOES, CANNOT LOWER A FIGURE.
#
# The split cache keeps each day's visitor sets, and the visits waiting for their trail file, in
# files of their own that a call reads when it needs them. Two overlapping calls (a second tab, the
# daily job beside a page call) could then produce wrong figures that reach the durable day and month
# files: a set file replaced by one call's save and removed was read by another call as an EMPTY
# set. This test drives the interleavings itself, with no timing and no load.
#
#   F1a  the lock: a call that cannot get it ingests nothing, writes nothing, and says another read
#        is in progress, in the shape the page already repeats on (partial); the lock file is made with
#        the cache's mode and stays
#   F1b  with NO lock in the way: a set file a running call has named is replaced (as a second save
#        would: a new file, the core updated, the old file unlinked) between the call's load and its
#        read of the day. The call reloads and answers with the new file's visitors, never fewer; when
#        the file is gone with nothing in its place it stops with an error and writes nothing
#   F5   a set file with an unknown version, no header, cut mid-line, cut at a line, a count that is
#        wrong, a line that is no record, mode 000, or a directory in its place is a failed load:
#        an error, nothing written, the cache kept, and the figures come back when the file does
#   F2   a call killed between its trail flush and its core save leaves a core whose every named file is
#        still there; the next call does not discard the cache (a day whose log is gone is kept, the
#        offsets are kept); a trail file that goes is an error and not a discard
#   F4   the orphan sweep removes what the saved core does not name and nothing else: an old named file
#        stays, an old unnamed one goes, a fresh unnamed one stays, and a call without the exclusive
#        lock sweeps nothing
#
# The pauses use the test seam of the extension (LAZYSITE_STATS_TEST_PAUSE, read once; see
# _test_pause in extensions/stats.pl): at a named point the call writes <prefix>.reached and waits
# for <prefix>.go.
use strict;
use warnings;
use Test::More;
use JSON::PP    ();
use Digest::MD5 ();
use File::Find  ();
use File::Path  qw(make_path);
use Fcntl       qw(:flock);
use POSIX       qw(strftime);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir run_child wait_until reap_child);

my $ext = repo_root() . '/extensions/stats.pl';
ok( -f $ext, 'the extension is present' ) or TestHelper::cannot_run("missing $ext");

my $json = JSON::PP->new->canonical;
my $NOW  = time();

# ---- the site ------------------------------------------------------------------------------
sub slurp {
    my ($p) = @_;
    open my $fh, '<', $p or die "$p: $!";
    binmode $fh;
    local $/;
    my $t = <$fh>;
    close $fh;
    return $t;
}

sub spit {
    my ( $p, $t ) = @_;
    open my $fh, '>', $p or die "$p: $!";
    binmode $fh;
    print {$fh} $t;
    close $fh;
    return;
}

sub day_file {
    my ( $d, $k ) = @_;    # k days ago
    my $start = int( ( $NOW - $k * 86400 ) / 86400 ) * 86400 + 3600;
    return ( "$d/lazysite/logs/access-" . strftime( '%Y%m%d', gmtime $start ) . '.jsonl', $start, strftime( '%Y-%m-%d', gmtime $start ) );
}

# $n lines for the day k days ago, from the $first-th: visitor tokens k<K>-v<N>
sub log_lines {
    my ( $d, $k, $n, $first ) = @_;
    my ( $f, $start ) = day_file( $d, $k );
    open my $fh, '>>', $f or die "$f: $!";
    for my $i ( $first .. $first + $n - 1 ) {
        print {$fh} $json->encode( { t => $start + $i * 11, p => '/page-' . ( $i % 9 ), s => 200, ch => 'page', h => 'demo.example.io',
                ua => 'Mozilla/5.0 Chrome/131.0', v => "k$k-v" . ( $i % 13 ), b => 500 + $i } ), "\n";
    }
    close $fh;
    return $f;
}

# $extra: stats.conf lines
sub site {
    my ($extra) = @_;
    my $d = site_tempdir();
    make_path("$d/lazysite/cache");
    make_path("$d/lazysite/logs");
    spit( "$d/lazysite/lazysite.conf", "site_url: https://demo.example.io\nfirst_party: true\n" );
    spit( "$d/lazysite/stats.conf", "ingest_seconds: 4\n" . ( $extra // '' ) ); # a lock wait of one second
    return $d;
}

sub whole_site {
    my $d = site();
    log_lines( $d, $_, 40, 0 ) for reverse 0 .. 4;
    return $d;
}

sub ask {
    my ( $d, @args ) = @_;
    my $r = run_child( [ $^X, $ext, @args, '--docroot', $d ], stderr => 'discard' );
    my $o = eval { JSON::PP::decode_json( $r->{out} // '' ) };
    return ref $o ? $o : { _unreadable => $r->{out} };
}

sub core_of {
    my ($d) = @_;
    return JSON::PP::decode_json( slurp("$d/lazysite/cache/stats-export.json") );
}

sub write_core {
    my ( $d, $core ) = @_;
    spit( "$d/lazysite/cache/stats-export.json.new", $json->encode($core) );
    rename "$d/lazysite/cache/stats-export.json.new", "$d/lazysite/cache/stats-export.json" or die "rename: $!";
    return;
}

sub sets_dir { return "$_[0]/lazysite/cache/stats-export-sets" }

# every file the cache and the durable store hold, by path, with its digest: what "wrote nothing" compares
sub tree {
    my ($d) = @_;
    my %t;
    for my $root ( "$d/lazysite/cache", "$d/lazysite/stats" ) {
        next unless -d $root;
        File::Find::find(
            { no_chdir => 1,
                wanted => sub {
                    return unless -f $File::Find::name;
                    return if $File::Find::name =~ /stats-export\.lock\z/;
                    ( my $rel = $File::Find::name ) =~ s{\A\Q$d\E/}{};
                    $t{$rel} = Digest::MD5::md5_hex( slurp($File::Find::name) );
                },
            },
            $root
        );
    }
    return \%t;
}

# the names a core names: set files and trail files
sub named {
    my ($core) = @_;
    return ( values %{ $core->{setf} || {} }, map { @$_ } values %{ $core->{trailf} || {} } );
}

# ---- a call that stops at a named point ----------------------------------------------------
my $PAUSES = 0;

sub paused_call {
    my ( $d, $seam, @args ) = @_;
    my $prefix = "$d/pause-" . ++$PAUSES;
    local $ENV{LAZYSITE_STATS_TEST_PAUSE} = "$seam:$prefix";
    my $pid = fork;
    die "fork: $!" unless defined $pid;
    if ( !$pid ) {
        open STDOUT, '>', "$prefix.out" or POSIX::_exit(127);
        open STDERR, '>', '/dev/null'   or POSIX::_exit(127);
        { no warnings 'exec'; exec {$^X} $^X, $ext, @args, '--docroot', $d; }
        POSIX::_exit(127);
    }
    return { pid => $pid, prefix => $prefix };
}

# true once the call is waiting at its seam; false if it ended without getting there
sub waiting {
    my ($c) = @_;
    return wait_until( sub { -e "$c->{prefix}.reached" }, 60, $c->{pid} );
}

# let it go on; its answer
sub release {
    my ($c) = @_;
    spit( "$c->{prefix}.go", "go\n" );
    reap_child( $c->{pid} );
    my $o = eval { JSON::PP::decode_json( slurp("$c->{prefix}.out") ) };
    return ref $o ? $o : { _unreadable => slurp("$c->{prefix}.out") };
}

sub kill_it {
    my ($c) = @_;
    kill 'KILL', $c->{pid};
    reap_child( $c->{pid} );
    return;
}

# ==========================================================================================
subtest 'F1a: a call that cannot get the lock reads nothing, writes nothing, and says so' => sub {
    my $d    = whole_site();
    my $base = ask( $d, '--export', '--window', 30 );
    ok( $base->{ok} && !$base->{partial}, 'a whole answer first' ) or diag explain $base;
    my $lock = "$d/lazysite/cache/stats-export.lock";
    ok( -f $lock, 'the lock file is made beside the cache' );
    is( sprintf( '%04o', ( stat $lock )[2] & 07777 ), sprintf( '%04o', ( stat "$d/lazysite/cache/stats-export.json" )[2] & 07777 ),
        'with the mode the cache file has' );

    log_lines( $d, 0, 20, 100 );    # lines waiting to be read
    open my $held, '+<', $lock or die "$lock: $!";
    flock( $held, LOCK_EX ) or die "flock: $!";
    my $before = tree($d);

    my $busy = ask( $d, '--export', '--window', 30 );
    ok( $busy->{ok},           'the call answers' ) or diag explain $busy;
    ok( $busy->{partial},      'in the partial shape the page repeats on' );
    ok( $busy->{ingest}{busy}, 'and says another read holds the lock' );
    like( $busy->{ingest}{note}, qr/Another read of the visitor log is in progress/, 'in words' );
    cmp_ok( $busy->{ingest}{remaining_bytes}, '>', 0, 'with what is still unread' );
    is( $busy->{totals}{pageviews}, $base->{totals}{pageviews}, 'the figures are what was saved' );
    is( $busy->{totals}{unique_visitors}, $base->{totals}{unique_visitors}, 'the visitors too' );
    is_deeply( tree($d), $before, 'and nothing was written, nowhere' );

    my $scan = ask( $d, '--scan' );
    ok( $scan->{partial} && $scan->{ingest}{busy}, 'the page\'s scan says the same' ) or diag explain $scan;
    is_deeply( tree($d), $before, 'and writes nothing' );

    flock( $held, LOCK_UN );
    close $held;
    my $after = ask( $d, '--export', '--window', 30 );
    ok( $after->{ok} && !$after->{partial}, 'with the lock free the call reads and is whole' ) or diag explain $after;
    cmp_ok( $after->{totals}{pageviews}, '>', $base->{totals}{pageviews}, 'and counts the lines that were waiting' );
    ok( -f $lock, 'the lock file is still there: it is never removed' );
};

# The second review: a lock file this call may not open for writing (another unix user made
# it) is still a lock, taken on a read-only handle; and a lock that cannot be had at all is
# said on STDERR and the call goes on, as every call did before the lock existed.
subtest 'the lock holds through a read-only lock file, and a call says so when there is no lock to be had' => sub {
    plan skip_all => 'root opens any file for writing' if $> == 0;
    my $d    = whole_site();
    my $base = ask( $d, '--export', '--window', 30 );
    my $lock = "$d/lazysite/cache/stats-export.lock";
    chmod 0444, $lock or die "chmod: $!";
    log_lines( $d, 0, 20, 100 );
    open my $held, '<', $lock or die "$lock: $!";
    flock( $held, LOCK_EX ) or die "flock: $!";
    my $busy = ask( $d, '--export', '--window', 30 );
    ok( $busy->{ingest}{busy}, 'a call that can only read the lock file still waits on it and is busy' ) or diag explain $busy;
    flock( $held, LOCK_UN );
    close $held;
    my $after = ask( $d, '--export', '--window', 30 );
    ok( $after->{ok} && !$after->{partial}, 'with the lock free it reads and is whole' ) or diag explain $after;

    # no lock to be had: the file cannot be opened at all
    chmod 0000, $lock or die "chmod: $!";
    log_lines( $d, 0, 20, 100 );
    my $err = "$d/stderr.txt";
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        open STDERR, '>', $err or exit 9;
        open STDOUT, '>', '/dev/null' or exit 9;
        exec $^X, $ext, '--export', '--window', 30, '--docroot', $d;
        exit 9;
    }
    waitpid $pid, 0;
    is( $? >> 8, 0, 'a call with no lock to be had still answers' );
    like( slurp($err), qr/stats: no lock on .*stats-export\.lock .*runs without one/, 'and says once on STDERR that it ran without one' );
    chmod 0644, $lock;
    my $last = ask( $d, '--export', '--window', 30 );
    cmp_ok( $last->{totals}{pageviews}, '>', $after->{totals}{pageviews}, 'and it read the waiting lines' ) or diag explain $last;
};

# ==========================================================================================
# A set file replaced as a second call's save would replace it: a new file under a new name, the
# core naming it, the old file unlinked.
sub replace_set_file {
    my ( $d, $day ) = @_;
    my $core = core_of($d);
    my $old  = $core->{setf}{$day} or die "no set file for $day";
    my @l    = split /\n/, slurp( sets_dir($d) . "/$old" );
    my $head = shift @l;
    my ($n)  = ( pop @l ) =~ /(\d+)/;
    push @l, "i\tzz-extra-visitor", "cunattributed\tzz-extra-visitor";
    my $new = "$day.1.99999.1.set";
    spit( sets_dir($d) . "/$new", join( "\n", $head, @l, 'end' . "\t" . ( $n + 2 ) ) . "\n" );
    $core->{setf}{$day} = $new;
    write_core( $d, $core );
    unlink sets_dir($d) . "/$old";
    return;
}

subtest 'F1b: a set file replaced under a running call is read afresh, never as an empty set' => sub {
    my $d    = whole_site();
    my $base = ask( $d, '--export', '--window', 30 );
    my ( undef, undef, $day ) = day_file( $d, 2 );
    ok( $base->{ok} && !$base->{partial}, 'a whole read first' );
    my $c = paused_call( $d, 'after-load', '--export', '--window', 30 );
    ok( waiting($c), 'the call has loaded the core and waits before it reads any set file' ) or return;

    replace_set_file( $d, $day );    # no lock is taken: a second save is just files
    my $o = release($c);
    ok( $o->{ok}, 'the call answers' ) or diag explain $o;
    is( $o->{totals}{unique_visitors}, $base->{totals}{unique_visitors} + 1,
        'with the visitors of the file that replaced the one it had named: one more, never fewer' );
    is( $o->{totals}{pageviews}, $base->{totals}{pageviews}, 'and the same page views' );
    my $core = core_of($d);
    is( ( grep { $_ eq "$day.1.99999.1.set" } named($core) ) ? 1 : 0, 1, 'and its core names the new file, so nothing was written over it from the old one' );
    my $again = ask( $d, '--export', '--window', 30 );
    is( $again->{totals}{unique_visitors}, $o->{totals}{unique_visitors}, 'the next call agrees' );

# the file goes and nothing takes its place: two tries, then an error, and nothing written
    my $d2 = whole_site();
    my $b2 = ask( $d2, '--export', '--window', 30 );
    my ( undef, undef, $day2 ) = day_file( $d2, 2 );
    my $name = core_of($d2)->{setf}{$day2};
    my $text = slurp( sets_dir($d2) . "/$name" );
    my $c2   = paused_call( $d2, 'after-load', '--export', '--window', 30 );
    ok( waiting($c2), 'a second call waits at its seam' ) or return;
    unlink sets_dir($d2) . "/$name";
    my $snap = tree($d2);
    my $o2   = release($c2);
    ok( !$o2->{ok}, 'a file its core names is gone: it stops with an error' ) or diag explain $o2;
    like( $o2->{error} // '', qr/cannot be read/, 'which names what could not be read' );
    is_deeply( tree($d2), $snap, 'no day, month, index, set or core file was written' );
    spit( sets_dir($d2) . "/$name", $text );
    my $back = ask( $d2, '--export', '--window', 30 );
    is( $back->{totals}{unique_visitors}, $b2->{totals}{unique_visitors}, 'the cache was kept: with the file back the figures are the same' );
};

# ==========================================================================================
subtest 'F5: a set file that is not whole is a failed load: an error, nothing written, the cache kept' => sub {
    my $d    = whole_site();
    my $base = ask( $d, '--export', '--window', 30 );
    my ( undef, undef, $day ) = day_file( $d, 2 );
    my $name = core_of($d)->{setf}{$day};
    my $path = sets_dir($d) . "/$name";
    my $text = slurp($path);
    like( $text, qr/\Alzsets\t1\n/, 'a set file starts with a line naming its format and version' );
    like( $text, qr/\nend\t\d+\n\z/, 'and ends with a line counting its records' );

    my @lines = split /\n/, $text, -1;
    pop @lines;    # the empty piece after the last newline
    my %broken = (
        'an unknown version' => sub { join( "\n", "lzsets\t2", @lines[ 1 .. $#lines ] ) . "\n" },
        'no header'          => sub { join( "\n", @lines[ 1 .. $#lines ] ) . "\n" },
        'cut in the middle of a line' => sub { substr( $text, 0, int( length($text) / 2 ) ) },
        'cut at a line (no count)' => sub { join( "\n", @lines[ 0 .. $#lines - 1 ] ) . "\n" },
        'a count that is wrong' => sub { join( "\n", @lines[ 0 .. $#lines - 1 ], "end\t1" ) . "\n" },
        'a line that is no record' => sub { join( "\n", @lines[ 0 .. $#lines - 1 ], 'not a record', $lines[-1] ) . "\n" },
        'empty' => sub { '' },
    );
    for my $how ( sort keys %broken ) {
        spit( $path, $broken{$how}->() );
        my $snap = tree($d);
        my $o    = ask( $d, '--export', '--window', 30 );
        ok( !$o->{ok}, "$how: an error" ) or diag explain $o;
        like( $o->{error} // '', qr/cannot be read|cut short|header|no record/, "$how: that says what is wrong with the file" );
        is_deeply( tree($d), $snap, "$how: nothing was written" );
        spit( $path, $text );
        my $back = ask( $d, '--export', '--window', 30 );
        is( $back->{totals}{unique_visitors}, $base->{totals}{unique_visitors}, "$how: and with the file back, the cache is as it was" );
    }

# not readable at all: mode 000 (a read stops there for every user but root), and a directory in
# the file's place (which stops a read for root too)
    {
        my $core = slurp("$d/lazysite/cache/stats-export.json");
        chmod 0000, $path;
        my $o = ask( $d, '--export', '--window', 30 );
        chmod 0644, $path;
        if ( $> == 0 ) { pass('mode 000 stops no read by root: the directory case below covers this process') }
        else {
            ok( !$o->{ok}, 'mode 000: an error' ) or diag explain $o;
            like( $o->{error} // '', qr/cannot be read/, 'mode 000: that says it cannot be read' );
            is( slurp("$d/lazysite/cache/stats-export.json"), $core, 'mode 000: the core was not rewritten' );
        }
    }
    {
        rename $path, "$path.keep" or die "rename: $!";
        mkdir $path or die "mkdir: $!";
        my $snap = tree($d);
        my $o    = ask( $d, '--export', '--window', 30 );
        ok( !$o->{ok}, 'a directory in the file\'s place: an error' ) or diag explain $o;
        is_deeply( tree($d), $snap, 'and nothing was written' );
        rmdir $path;
        rename "$path.keep", $path or die "rename: $!";
        my $back = ask( $d, '--export', '--window', 30 );
        is( $back->{totals}{unique_visitors}, $base->{totals}{unique_visitors}, 'put back, the cache is as it was' );
    }
};

# ==========================================================================================
# A read of many steps: 200 visitors of yesterday, two lines each, a hundred lines a step; the
# visits that close in a step wait in trail files named by the core.
sub add_big_day {
    my ($d) = @_;
    my ( $f, $start ) = day_file( $d, 1 );
    open my $fh, '>>', $f or die "$f: $!";
    for my $i ( 0 .. 199 ) {
        for my $j ( 0, 1 ) {
            print {$fh} $json->encode( { t => $start + $i * 300 + $j * 5, p => '/page-' . ( ( $i + $j ) % 7 ), s => 200, ch => 'page',
                    h => 'demo.example.io', ua => 'Mozilla/5.0 Chrome/131.0', v => "big-v$i", b => 10 } ), "\n";
        }
    }
    close $fh;
    return $f;
}

sub big_site {
    my $d = site("ingest_seconds: 0\ningest_max_lines: 100\n");
    log_lines( $d, 3, 30, 0 );
    my $f = add_big_day($d);
    return ( $d, $f );
}

subtest 'F2: a call killed between its trail flush and its core save leaves a cache the next call keeps' => sub {
    my $d = site("ingest_seconds: 0\ningest_max_lines: 100\n");
    log_lines( $d, 3, 30, 0 );
    my ( $oldest, undef, $oldday ) = day_file( $d, 3 );
    my $first = ask( $d, '--scan' );
    ok( $first->{ok} && !$first->{partial}, 'the oldest day is read whole' ) or diag explain $first;
    unlink $oldest;    # its log is gone (retention): only the cache holds that day now
    my $f = add_big_day($d);

# steps until one reaches the point between its flush and its save (the last step of the read)
    my $c;
    for ( 1 .. 30 ) {
        $c = paused_call( $d, 'save-final', '--scan' );
        last if waiting($c);
        $c = undef;
    }
    ok( $c, 'a step reached the point between the trail flush and the save of the core' ) or return;
    my $core  = core_of($d);
    my @trail = map { @$_ } values %{ $core->{trailf} || {} };
    cmp_ok( scalar @trail, '>', 0, 'the core on disk names trail files (the earlier steps\' visits wait in them)' );
    my @gone = grep { !-f sets_dir($d) . "/$_" } named($core);
    is_deeply( \@gone, [], 'and every file it names is still there: the flush has not removed them before the core that no longer names them' );
    my $offset = $core->{files}{ ( $f =~ m{([^/]+)\z} )[0] };
    ok( $core->{days}{$oldday}, 'the day whose log is gone is in it' );
    kill_it($c);

    my $o;
    for ( 1 .. 30 ) { $o = ask( $d, '--scan' ); last unless $o->{partial} }
    ok( $o->{ok} && !$o->{partial}, 'the next calls read on to the end' ) or diag explain $o;
    my $core2 = core_of($d);
    ok( $core2->{days}{$oldday}, 'the day whose log is gone is kept: the cache was not discarded and rebuilt' );
    cmp_ok( $core2->{files}{ ( $f =~ m{([^/]+)\z} )[0] }, '>=', $offset, 'and the offset it had reached is kept' );
    is( $o->{classes}{unattributed}{hits}, 30 + 400, 'every line is counted once: the oldest day\'s 30 and yesterday\'s 400' );
    my @missing = grep { !-f sets_dir($d) . "/$_" } named($core2);
    is_deeply( \@missing, [], 'every file the new core names is there' );
};

subtest 'F2: a trail file that is gone or cut is an error and not a discard' => sub {
    my ( $d, $f ) = big_site();
    my $o;
    for ( 1 .. 3 ) { $o = ask( $d, '--scan' ) }
    ok( $o->{partial}, 'the read is part way' ) or diag explain $o;
    my $core  = core_of($d);
    my @trail = map { @$_ } values %{ $core->{trailf} || {} };
    cmp_ok( scalar @trail, '>', 0, 'the core names trail files' ) or return;
    my $path = sets_dir($d) . "/$trail[0]";
    my $text = slurp($path);
    my $snap;

    unlink $path;
    $snap = tree($d);
    $o    = ask( $d, '--scan' );
    ok( !$o->{ok}, 'a trail file gone: an error' ) or diag explain $o;
    like( $o->{error} // '', qr/cannot be read/, 'which says so' );
    is_deeply( tree($d), $snap, 'nothing was written, the core is as it was' );

# a file cut inside its last row: it is found where the rows are read (the flush at the end of
# the read; reading every trail file at every load would undo the split), and then it is an
# error with nothing written
    spit( $path, $text );
    spit( $path, substr( $text, 0, length($text) - 7 ) );
    for ( 1 .. 30 ) {
        $snap = tree($d);
        $o    = ask( $d, '--scan' );
        last unless $o->{ok} && $o->{partial};
    }
    ok( !$o->{ok}, 'a trail file cut inside a row: the read stops with an error where the rows are read' ) or diag explain $o;
    like( $o->{error} // '', qr/cut short or malformed/, 'which says the file is cut' );
    is_deeply( tree($d), $snap, 'and that call wrote nothing' );
    spit( $path, $text );
    my $end;
    for ( 1 .. 30 ) { $end = ask( $d, '--scan' ); last unless $end->{partial} }
    ok( $end->{ok} && !$end->{partial}, 'with the file back the read goes on to the end' ) or diag explain $end;
    my $tr = ask( $d, '--export', '--window', 30, '--trails', ( day_file( $d, 1 ) )[2] );
    cmp_ok( scalar @{ $tr->{trails} || [] }, '>', 150, 'and the day\'s trails are written' );
};

# ==========================================================================================
subtest 'F4: the sweep removes what the saved core does not name, and only that, and only under the lock' => sub {
    my $d = whole_site();
    ask( $d, '--export', '--window', 30 );
    my $dir   = sets_dir($d);
    my $core  = core_of($d);
    my @named = named($core);
    cmp_ok( scalar @named, '>=', 4, 'the core names set files' );
    my $two_hours = $NOW - 7200;
    # a clock that stepped forward: every file the core names is two hours old
    utime $two_hours, $two_hours, map { "$dir/$_" } @named;
# what a crashed call leaves: unnamed files, one old and one fresh, and an old unnamed trail file
    spit( "$dir/2026-01-01.1.1.1.set",          "x\n" );
    spit( "$dir/trails-2026-01-01.1.1.2.jsonl", "{}\n" );
    spit( "$dir/2026-01-02.1.1.3.set",          "x\n" );
    utime $two_hours, $two_hours, "$dir/2026-01-01.1.1.1.set", "$dir/trails-2026-01-01.1.1.2.jsonl";

    # a call without the exclusive lock sweeps nothing, whatever it sees
    my $lock = "$d/lazysite/cache/stats-export.lock";
    open my $held, '+<', $lock or die "$lock: $!";
    flock( $held, LOCK_EX ) or die;
    log_lines( $d, 0, 10, 200 );
    my $busy = ask( $d, '--export', '--window', 30 );
    ok( $busy->{ingest}{busy}, 'a call that cannot take the lock is busy' );
    ok( -f "$dir/2026-01-01.1.1.1.set" && -f "$dir/trails-2026-01-01.1.1.2.jsonl", 'and removed no old unnamed file' );
    flock( $held, LOCK_UN );
    close $held;

    my $o = ask( $d, '--export', '--window', 30 );
    ok( $o->{ok} && !$o->{partial}, 'a call that holds the lock reads and saves' ) or diag explain $o;
    my %after = map { ( $_ => 1 ) } map { ( split m{/}, $_ )[-1] } glob("$dir/*");
    ok( !$after{'2026-01-01.1.1.1.set'},          'the old unnamed set file is removed' );
    ok( !$after{'trails-2026-01-01.1.1.2.jsonl'}, 'and the old unnamed trail file' );
    ok( $after{'2026-01-02.1.1.3.set'}, 'a fresh unnamed file stays (it may be a running call\'s)' );
    my $core2 = core_of($d);
    my %still = map  { ( $_ => 1 ) } named($core2);
    my @lost  = grep { !-f "$dir/$_" } keys %still;
    is_deeply( \@lost, [], 'every file the core names is there, two hours old or not' );
    my @kept_old = grep { -f "$dir/$_" && ( stat "$dir/$_" )[9] <= $two_hours + 5 } @named;
    cmp_ok( scalar @kept_old, '>=', 3, 'and the ones that were two hours old (a clock step forward) are still there, unchanged' );
};

done_testing();

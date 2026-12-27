#!/usr/bin/perl
# SM1662 step 2 (C4): THE COUNTER OF A PUBLIC CALLER'S CALLS, Lazysite::PublicCalls.
#
# It counts the calls of the last hour for an address and for the site, by class
# (a read, a write), under one lock for the count and the record, so two calls at
# one moment cannot both pass at the limit. It refuses through
# Lazysite::Egress::within_caps. A counter that cannot be read or written refuses
# the call: a limit honoured only while its record is readable is not a limit.
#
# Time is passed in (`now`), so an hour passing is shown without waiting for it.
use strict;
use warnings;
use Test::More;
use File::Path  qw(make_path);
use POSIX       ();
use File::Temp  ();
use Time::HiRes ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper            qw(site_tempdir);
use Lazysite::PublicCalls ();
use Lazysite::Util        ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

sub spit { my ( $p, $c ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

sub site {
    my ($conf) = @_;
    my $d      = site_tempdir();
    my $lz     = "$d/lazysite";
    make_path($lz);
    spit( "$lz/lazysite.conf", $conf // "site_name: T\n" );
    return $lz;
}

my $NOW = 1_800_000_000 - ( 1_800_000_000 % 3600 ) + 100;    # a little into an hour

sub charge {
    my ( $lz, %a ) = @_;
    return Lazysite::PublicCalls::charge( lazysite_dir => $lz, now => $NOW, ip => '192.0.2.1', class => 'write', %a );
}

subtest 'the address is counted as the audit log has it, and an IPv6 address by its /64' => sub {
    my $k = \&Lazysite::PublicCalls::address_key;
    is( $k->('192.0.2.1'), '192.0.2.1', 'IPv4 as it is' );
    is( $k->('2001:db8:1:2:aaaa:bbbb:cccc:dddd'), $k->('2001:db8:1:2:1:2:3:4'), 'two addresses in one /64 are one key' );
    isnt( $k->('2001:db8:1:2::1'), $k->('2001:db8:1:3::1'), 'and a neighbouring /64 is another' );
    is( $k->('::ffff:192.0.2.9'), '192.0.2.9', 'an IPv4-mapped address is its IPv4 address' );
    is( $k->(''),                 'unknown', 'no address is one bucket, not no bucket' );
    is( $k->(undef),              'unknown', 'and so is an undefined one' );
    like( $k->("evil\taddr\nx"), qr/\A[\x21-\x7e]+\z/, 'an address that is not one cannot carry a tab or a newline into the file' );
    ok( length( $k->( 'x' x 500 ) ) <= 64, 'and its length is bounded' );
};

subtest 'the four limits: defaults, the operator\'s values, and a value that is not 1 to 100000' => sub {
    my $lz = site();
    is_deeply( Lazysite::PublicCalls::limits($lz),
        { write => { address => 10, site => 200 }, read => { address => 120, site => 2000 } },
        'the defaults are 10, 200, 120 and 2000' );
    $lz = site( "mcp_public_write_per_address_hour: 3\nmcp_public_write_per_hour: 7\n"
            . "mcp_public_read_per_address_hour: 11\nmcp_public_read_per_hour: 100000\n" );
    is_deeply( Lazysite::PublicCalls::limits($lz),
        { write => { address => 3, site => 7 }, read => { address => 11, site => 100000 } },
        'the operator\'s values are read' );
    for my $bad ( '0', '100001', '1000000', '99999999', '-5', 'many', '2.5', '1e3', '12 # note', '' ) {
        $lz = site("mcp_public_write_per_address_hour: $bad\n");
        is( Lazysite::PublicCalls::limits($lz)->{write}{address}, 10, "'$bad' falls back to the default, never to no limit" );
    }
    my $none = POSIX::strftime( '%Y', gmtime ) . '/no-such-dir';
    is( Lazysite::PublicCalls::limits($none)->{read}{site}, 2000, 'a site with no conf has the defaults' );
};

subtest 'the eleventh write in an hour from one address is refused; a read is not a write' => sub {
    my $lz = site();
    for my $n ( 1 .. 10 ) {
        my $r = charge($lz);
        ok( $r->{ok}, "write $n passes" ) or diag explain $r;
    }
    my $r = charge($lz);
    ok( !$r->{ok}, 'the eleventh is refused' );
    like( $r->{why}, qr/write.*cap|per-address.*cap|cap/i, 'with the reason within_caps gives' );
    like( $r->{why}, qr/mcp_public_write_per_address_hour/, 'naming the setting to raise' );
    ok( $r->{retry_after} >= 1 && $r->{retry_after} <= 3600, 'and how long until one leaves the hour' );
    ok( $r->{first_refusal}, 'the first refusal says it is the first' );
    my $again = charge($lz);
    ok( !$again->{ok} && !$again->{first_refusal}, 'the second refusal in the hour says it is not' );
    ok( charge( $lz, ip => '192.0.2.2' )->{ok}, 'another address is not affected' );
    ok( charge( $lz, class => 'read' )->{ok}, 'a read from the refused address passes: the classes are counted apart' );
};

subtest 'an hour on, the count is gone and the refusal is first again' => sub {
    my $lz = site("mcp_public_write_per_address_hour: 2\n");
    charge($lz) for 1 .. 2;
    ok( !charge($lz)->{ok},                       'refused at 2' );
    ok( !charge( $lz, now => $NOW + 1800 )->{ok}, 'and still refused half an hour on' );
    my $r = charge( $lz, now => $NOW + 3700 );
    ok( $r->{ok}, 'a call passes once the first two are more than an hour old' ) or diag explain $r;
    $r = charge( $lz, now => $NOW + 3701 );
    ok( $r->{ok}, 'and the second' );
    $r = charge( $lz, now => $NOW + 3702 );
    ok( !$r->{ok},           'then refused again' );
    ok( $r->{first_refusal}, 'and that refusal is the first of its hour' );
};

subtest 'the site limit, across addresses' => sub {
    my $lz = site("mcp_public_write_per_hour: 3\n");
    ok( charge( $lz, ip => "192.0.2.$_" )->{ok}, "address $_ passes" ) for 1 .. 3;
    my $r = charge( $lz, ip => '192.0.2.4' );
    ok( !$r->{ok}, 'the fourth address is refused by the site limit' );
    like( $r->{why}, qr/mcp_public_write_per_hour/, 'naming that setting' );
    ok( charge( $lz, ip => '192.0.2.4', class => 'read' )->{ok}, 'while a read passes' );
};

subtest 'the read limits, small' => sub {
    my $lz = site("mcp_public_read_per_address_hour: 2\nmcp_public_read_per_hour: 3\n");
    ok( charge( $lz, class => 'read' )->{ok}, 'read 1' );
    ok( charge( $lz, class => 'read' )->{ok}, 'read 2' );
    my $r = charge( $lz, class => 'read' );
    ok( !$r->{ok}, 'read 3 from one address is refused' );
    like( $r->{why}, qr/mcp_public_read_per_address_hour/, 'by the address limit' );
    ok( charge( $lz, class => 'read', ip => '192.0.2.2' )->{ok}, 'a second address reads' );
    $r = charge( $lz, class => 'read', ip => '192.0.2.3' );
    ok( !$r->{ok}, 'and the site limit stops a third' );
    like( $r->{why}, qr/mcp_public_read_per_hour/, 'by the site limit' );
};

subtest 'two addresses in one IPv6 /64 share a count' => sub {
    my $lz = site("mcp_public_write_per_address_hour: 2\n");
    ok( charge( $lz, ip => '2001:db8:1:2::1' )->{ok}, 'first' );
    ok( charge( $lz, ip => '2001:db8:1:2:ffff::9' )->{ok}, 'second, another address in the /64' );
    ok( !charge( $lz, ip => '2001:db8:1:2:1234::5' )->{ok}, 'a third in the /64 is refused' );
    ok( charge( $lz, ip => '2001:db8:1:3::1' )->{ok},       'the next /64 is not' );
};

subtest 'a counter that cannot be read or written refuses (fail closed)' => sub {
    my $lz = site();
    ok( charge($lz)->{ok}, 'a call passes first' );
    my $file = Lazysite::PublicCalls::counter_path($lz);
    ok( -f $file, 'the counter is a file under logs/' );
    like( $file, qr{/logs/[^/]+\z}, 'beside the audit log, not under auth/' );
    is( ( stat $file )[2] & 0007, 0, 'and not readable by others' );

    # A line that is not a record: the count cannot be taken.
    my $keep = do { open my $fh, '<', $file or die; local $/; <$fh> };
    spit( $file, $keep . "not a record\n" );
    my $r = charge($lz);
    ok( !$r->{ok}, 'a line that is not a record refuses' );
    like( $r->{why}, qr/cannot tell how much/, 'with within_caps\' words for an uncountable axis' );
    spit( $file, $keep );
    ok( charge($lz)->{ok}, 'and repairing it restores the service' );

    # The counter is a directory: it cannot be opened, whatever the user is.
    unlink $file or die;
    mkdir $file  or die;
    $r = charge($lz);
    ok( !$r->{ok}, 'a counter that cannot be opened refuses' );
    like( $r->{why}, qr/cannot tell how much/, 'in the same words' );
    ok( $r->{cannot_tell},    'and says that the count could not be taken' );
    ok( !$r->{first_refusal}, 'and is not marked as a limit refusal' );
    rmdir $file or die;

    # The logs directory is a file: it cannot be made.
    my $lz2 = site();
    spit( "$lz2/logs", 'x' );
    $r = charge($lz2);
    ok( !$r->{ok}, 'a site whose logs directory cannot be made refuses' );
};

subtest 'the file stays bounded: an hour old is pruned, and refusals are not recorded as calls' => sub {
    my $lz = site("mcp_public_write_per_address_hour: 2\n");
    charge($lz) for 1 .. 5;
    my $file  = Lazysite::PublicCalls::counter_path($lz);
    my @lines = do { open my $fh, '<', $file or die; <$fh> };
    is( scalar( grep { /\AC\t/ } @lines ), 2, 'five attempts left two call records' );
    is( scalar( grep { /\AR\t/ } @lines ), 1, 'and one refusal mark' );
    charge( $lz, now => $NOW + 7200 );
    @lines = do { open my $fh, '<', $file or die; <$fh> };
    is( scalar( grep { /\AC\t/ } @lines ), 1, 'two hours on only the new call remains' );
    is( scalar( grep { /\AR\t/ } @lines ), 0, 'and the old refusal mark is gone' );
};

subtest 'two calls at one moment cannot both pass at the limit' => sub {
    my $lz = site("mcp_public_write_per_address_hour: 3\n");
    my @kids;
    for my $n ( 1 .. 8 ) {
        pipe( my $r, my $w ) or die;
        my $pid = fork;
        die "fork: $!" unless defined $pid;
        if ( !$pid ) {
            close $r;
            my $x = Lazysite::PublicCalls::charge( lazysite_dir => $lz, now => $NOW, ip => '192.0.2.1', class => 'write' );
            print {$w} ( $x->{ok} ? 'ok' : 'no' );
            close $w;
            POSIX::_exit(0);
        }
        close $w;
        push @kids, [ $pid, $r ];
    }
    my $pass = 0;
    for my $k (@kids) {
        my $v = do { my $fh = $k->[1]; local $/; <$fh> };
        waitpid $k->[0], 0;
        $pass++ if ( $v // '' ) eq 'ok';
    }
    is( $pass, 3, 'eight at once against a limit of three: exactly three pass' );
};

subtest 'the count and the record are made while the lock is held: a call waits for it' => sub {
    my $lz   = site();
    my $file = Lazysite::PublicCalls::counter_path($lz);
    ok( charge($lz)->{ok}, 'a first call makes the counter' );

    # Hold the lock the counter takes (the sidecar beside the file), as a call
    # in the middle of its count would.
    my $held = Lazysite::Util::store_lock($file) or die "lock: $!";
    pipe( my $r, my $w )                         or die;
    my $pid = fork;
    die "fork: $!" unless defined $pid;
    if ( !$pid ) {
        close $r;
        close $held; # the child's copy of the lock descriptor; the parent's still holds it
        my $x = Lazysite::PublicCalls::charge( lazysite_dir => $lz, now => $NOW, ip => '192.0.2.9', class => 'write' );
        print {$w} ( $x->{ok} ? 'ok' : 'no' );
        close $w;
        POSIX::_exit(0);
    }
    close $w;
    Time::HiRes::sleep(1.5);
    is( waitpid( $pid, POSIX::WNOHANG() ), 0, 'a call made while the lock is held has not finished' );
    close $held;
    my $v = do { local $/; <$r> };
    waitpid $pid, 0;
    is( $v, 'ok', 'it finishes, and passes, once the lock is let go' );
};

subtest 'many calls released at one moment against a limit of three: three pass' => sub {
    my $lz = site("mcp_public_write_per_address_hour: 3\n");
    pipe( my $gate_r, my $gate_w ) or die;
    my @kids;
    for my $n ( 1 .. 24 ) {
        pipe( my $r, my $w ) or die;
        my $pid = fork;
        die "fork: $!" unless defined $pid;
        if ( !$pid ) {
            close $r;
            close $gate_w;
            my $go = <$gate_r>;    # the start gun: every child leaves together
            my $x = Lazysite::PublicCalls::charge( lazysite_dir => $lz, now => $NOW, ip => '192.0.2.1', class => 'write' );
            print {$w} ( $x->{ok} ? 'ok' : 'no' );
            close $w;
            POSIX::_exit(0);
        }
        close $w;
        push @kids, [ $pid, $r ];
    }
    close $gate_r;
    close $gate_w;
    my $pass = 0;
    for my $k (@kids) {
        my $v = do { my $fh = $k->[1]; local $/; <$fh> };
        waitpid $k->[0], 0;
        $pass++ if ( $v // '' ) eq 'ok';
    }
    is( $pass, 3, 'twenty-four released together: exactly three pass' );
};


# What the engine writes to its error stream while a block runs.
sub stderr_of {
    my ($code) = @_;
    my ( undef, $tmp ) = File::Temp::tempfile( UNLINK => 1 );
    open my $save, '>&', \*STDERR or die;
    open STDERR,   '>',  $tmp     or die;
    local $ENV{LAZYSITE_LOG_LEVEL} = 'WARN';
    $code->();
    close STDERR;
    open STDERR, '>&', $save or die;
    open my $fh, '<',  $tmp  or die;
    local $/;
    my $text = <$fh> // '';
    close $fh;
    unlink $tmp;
    return $text;
}

subtest 'a last line with no newline is a cut-short write: it is dropped and the file is made whole' => sub {
    my $lz   = site();
    my $file = Lazysite::PublicCalls::counter_path($lz);
    make_path("$lz/logs");
    spit( $file, "C\t$NOW\twrite\t192.0.2.1\nC\t$NOW\twri" );
    my $r = charge( $lz, ip => '192.0.2.2' );
    ok( $r->{ok}, 'the call passes: the torn line is not a refusal for ever' ) or diag explain $r;
    my $text = do { open my $fh, '<', $file or die; local $/; <$fh> };
    like( $text, qr/\n\z/, 'the file ends in a newline again' );
    is_deeply( [ split /\n/, $text ], [ "C\t$NOW\twrite\t192.0.2.1", "C\t$NOW\twrite\t192.0.2.2" ], 'the whole lines are kept, the torn one is gone, the new call is recorded' );
    ok( charge( $lz, ip => '192.0.2.3' )->{ok}, 'and the next call passes' );

    # A line with no newline that is complete still counts as torn: only the
    # newline says a write finished.
    spit( $file, "C\t$NOW\twrite\t192.0.2.1" );
    $r = charge( $lz, ip => '192.0.2.4' );
    ok( $r->{ok}, 'a single unfinished line is dropped too' );
    is( scalar( () = do { open my $fh, '<', $file or die; local $/; <$fh> } =~ /\n/g ), 1, 'and the file holds the one new line' );

    # A whole line that is not a record is still a fault.
    spit( $file, "C\t$NOW\twrite\t192.0.2.1\nnot a record\n" );
    ok( !charge($lz)->{ok}, 'a whole line that is not a record still refuses' );
};

subtest 'a read error part way through the file refuses; it is not the end of the file' => sub {
SKIP: {
        skip '/proc/self/mem is the one file whose read fails here', 2 unless -e '/proc/self/mem';
        my $lz   = site();
        my $file = Lazysite::PublicCalls::counter_path($lz);
        make_path("$lz/logs");
        symlink '/proc/self/mem', $file or skip "symlink: $!", 2;
        my $r = charge($lz);
        ok( !$r->{ok} && $r->{cannot_tell}, 'a counter that cannot be read refuses as one that cannot be counted' ) or diag explain $r;
        unlink $file;
        ok( charge($lz)->{ok}, 'and a readable one passes' );
    }
};

subtest 'a counter larger than its bound refuses without being read' => sub {
    my $lz   = site();
    my $file = Lazysite::PublicCalls::counter_path($lz);
    make_path("$lz/logs");
    spit( $file, '' );
    truncate $file, 16 * 1024 * 1024 + 1 or die $!;
    my $r = charge($lz);
    ok( !$r->{ok} && $r->{cannot_tell}, 'refused' ) or diag explain $r;
    like( $r->{why}, qr/cannot tell how much/, 'as a count that cannot be taken' );
    truncate $file, 0 or die $!;
    ok( charge($lz)->{ok}, 'and an empty one passes' );
};

subtest 'the lock is waited for a while and then the call is told to try again' => sub {
    my $lz   = site();
    my $file = Lazysite::PublicCalls::counter_path($lz);
    ok( charge($lz)->{ok}, 'a first call makes the counter' );
    my $held = Lazysite::Util::store_lock($file) or die "lock: $!";
    my $t0   = Time::HiRes::time();
    my $r    = charge( $lz, lock_wait => 1 );
    my $took = Time::HiRes::time() - $t0;
    ok( !$r->{ok}, 'refused' );
    ok( $r->{cannot_tell} && $r->{busy}, 'as busy: a count not taken because another holds the lock' ) or diag explain $r;
    ok( $took >= 0.9 && $took < 5, "after waiting about the time asked (took $took)" );
    close $held;
    ok( charge($lz)->{ok}, 'and with the lock let go it passes' );
    my $other = charge( site(), lock_wait => 1 );
    ok( $other->{ok} && !$other->{busy}, 'a call with no contention is not busy' );
};

subtest 'a trouble with the counter or the settings is written to the log once an hour, not once a call' => sub {
    my $lz = site("mcp_public_write_per_address_hour: abc\n");
    my $e  = stderr_of( sub { Lazysite::PublicCalls::limits( $lz, $NOW ) for 1 .. 5 } );
    is( scalar( () = $e =~ /mcp_public_write_per_address_hour is not a whole number/g ), 1, 'a bad setting is said once for five calls' ) or diag $e;
    $e = stderr_of( sub { Lazysite::PublicCalls::limits( $lz, $NOW + 3600 ) } );
    is( scalar( () = $e =~ /is not a whole number/g ), 1, 'and again an hour on' ) or diag $e;
    is( Lazysite::PublicCalls::limits( $lz, $NOW )->{write}{address}, 10, 'the default is still used' );

    my $lz2  = site();
    my $file = Lazysite::PublicCalls::counter_path($lz2);
    make_path("$lz2/logs");
    mkdir $file or die;
    $e = stderr_of( sub { charge($lz2) for 1 .. 5 } );
    my @lines = grep { /\S/ } split /\n/, $e;
    is( scalar(@lines), 2, 'a counter that cannot be opened: the store reader\'s line and the counter\'s, once for five calls' ) or diag $e;
    $e = stderr_of( sub { charge( $lz2, now => $NOW + 3600 ) for 1 .. 3 } );
    is( scalar( grep { /\S/ } split /\n/, $e ), 2, 'and the same two lines an hour on' ) or diag $e;
    rmdir $file;
    spit( $file, "not a record\n" );
    $e = stderr_of( sub { charge( $lz2, now => $NOW + 7200 ) for 1 .. 4 } );
    is( scalar( grep { /not a record|cannot be used/ } split /\n/, $e ), 2, 'a counter holding a line that is not a record is said once too' ) or diag $e;
    ok( Lazysite::PublicCalls::once_an_hour( $lz2, 'k-one', $NOW ), 'once_an_hour: true the first time' );
    ok( !Lazysite::PublicCalls::once_an_hour( $lz2, 'k-one', $NOW ), 'false the second' );
    ok( Lazysite::PublicCalls::once_an_hour( $lz2, 'k-two', $NOW ), 'a different kind has its own' );
    ok( Lazysite::PublicCalls::once_an_hour( $lz2, 'k-one', $NOW + 3600 ), 'and an hour on it is true again' );
};

done_testing();

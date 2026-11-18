#!/usr/bin/perl
# SM1158 follow-up (ruling 281, item 2): ONE PAYER STARTS ONE PAYMENT AT A TIME.
# Two `?start=1` requests from one payer used to each pass the open-attempt scan
# and each make a provider session. A start now holds an exclusive flock (one
# of 64 files, chosen by the payer's hash) from before the scan until its attempt
# is opened or refused.
#
#   L1  a start that finds the lock held waits, and when the holder has made the
#       payer's open attempt and let go, FINDS IT and reuses it: the provider is
#       not asked (a real second process, forked, waiting on the lock)
#   L2  a start that cannot get the lock in its wait is refused, named
#       (unavailable / busy), says to try again, asks the provider nothing and
#       makes no attempt; the call record says `lock busy`; it does not run
#       unlocked
#   L3  a payer whose lock is free is not held by another payer's start; and the
#       lock files are the fixed few (no file per payer)
#   L5  two starts at the same instant (a slow provider, two forked processes)
#       make one session between them and leave one open attempt
#   L4  after the lock is let go the same start goes through
#
# Sabotage: take no lock in the start route (L1 and L2 go red); take the lock
# after the open-attempt scan, or let go of it before the scan (L5); let a timeout fall through to run unlocked
# (L2).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use Time::HiRes ();
use IO::Select;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper ();
use PayTest qw(pay_site hit visitor start);
use Lazysite::Payments::Record ();

$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';

sub creates { my ($s) = @_; return scalar grep { $_->{path} eq '/v1/checkout/sessions' } $s->{fake}->requests }
sub attempts { my ($s) = @_; my ($all) = Lazysite::Payments::Record::all_attempts( $s->{lz} ); return @$all }
sub calls { my ($s) = @_; open my $fh, '<', "$s->{lz}/payments/calls.jsonl" or return (); return map { decode_json($_) } <$fh> }

# A payer's actor and cookie, with one finished start behind them so the actor is
# known; the attempt is then ended so the payer has none open.
sub payer {
    my ($s) = @_;
    my ( $cookie, $token ) = visitor($s);
    my ( $st, $r ) = start( $s, $cookie, $token );
    is( $st, 200, 'the payer\'s first start' ) or diag explain $r;
    my ($a) = attempts($s);
    Lazysite::Payments::Record::expired_by_us( $s->{lz}, $a->{id}, ip => '', actor => $a->{actor} );
    return ( $cookie, $token, $a->{actor} );
}

subtest 'L1: a second start waits for the first and finds its open attempt' => sub {
    my $s = pay_site();
    my ( $cookie, $token, $actor ) = payer($s);
    my $before = creates($s);
    my $lock = Lazysite::Payments::Record::start_lock( $s->{lz}, $actor );
    ok( $lock, 'the first start holds the payer\'s lock' );
    pipe( my $rd, my $wr ) or die $!;
    my $pid = fork // die "fork: $!";
    if ( !$pid ) {
        close $rd;
        close $lock;    # the fork shares the open lock; only the parent's handle may hold it
        my ( $st, $r ) = start( $s, $cookie, $token );
        print {$wr} JSON::PP::encode_json( { st => $st, r => $r, creates => creates($s) - $before } ), "\n";
        close $wr;
        exit 0;
    }
    close $wr;
    Time::HiRes::sleep(0.8);
    ok( !IO::Select->new($rd)->can_read(0), 'the second start is waiting, not answered' );
    # The first start makes its open attempt, then lets go.
    my ($att) = Lazysite::Payments::Record::new_attempt( $s->{lz}, provider => 'stripe', mode => 'test', order_ref => 'SO0042',
        amount => 1999, currency => 'EUR', actor => $actor, ip => '' );
    Lazysite::Payments::Record::opened( $s->{lz}, $att->{id}, session => 'cs_test_first', url => 'https://checkout.stripe.com/c/pay/cs_test_first' );
    close $lock;
    my $got = IO::Select->new($rd)->can_read(10) ? <$rd> : '';
    waitpid $pid, 0;
    my $res = eval { decode_json( $got || '{}' ) } || {};
    is( $res->{st}, 200, 'the second start is answered' ) or diag $got;
    is( $res->{r}{url}, 'https://checkout.stripe.com/c/pay/cs_test_first', 'with the first start\'s page' );
    is( $res->{creates}, 0, 'and the provider was not asked for a second session' );
};

subtest 'L2: a start that cannot get the lock is refused, named, and runs nothing' => sub {
    my $s = pay_site();
    my ( $cookie, $token, $actor ) = payer($s);
    my $creates = creates($s);
    my $n       = () = attempts($s);
    my $lock    = Lazysite::Payments::Record::start_lock( $s->{lz}, $actor );
    ok( $lock, 'the lock is held' );
    local $Lazysite::Payments::Record::START_LOCK_WAIT = 0.3;
    my $t0 = Time::HiRes::time();
    my ( $st, $r ) = start( $s, $cookie, $token );
    my $took = Time::HiRes::time() - $t0;
    is( $st, 503, 'refused 503' ) or diag explain $r;
    is( $r->{kind},   'unavailable', 'unavailable' );
    is( $r->{reason}, 'busy',        'busy' );
    like( $r->{error}, qr/try again/, 'it says to try again' );
    cmp_ok( $took, '<', 5, 'after the short wait, not a hang' );
    is( creates($s), $creates, 'the provider was not asked' );
    is( scalar( () = attempts($s) ), $n, 'no attempt was made' );
    my ($last) = grep { ( $_->{phase} // '' ) eq 'lock' } calls($s);
    is( $last->{outcome}, 'busy', 'the call record says the lock was busy' );
    close $lock;
    ( $st, $r ) = start( $s, $cookie, $token );
    is( $st, 200, 'L4: once the lock is let go the same start goes through' ) or diag explain $r;
    is( creates($s), $creates + 1, 'one session' );
};

subtest 'L3: another payer is not held, and the lock files are a fixed few' => sub {
    my $s = pay_site();
    my ( $c1, $t1, $actor1 ) = payer($s);
    my ( $c2, $t2, $actor2 ) = payer($s);
    my $lock = Lazysite::Payments::Record::start_lock( $s->{lz}, $actor1 );
    local $Lazysite::Payments::Record::START_LOCK_WAIT = 0.3;
    my $other = Lazysite::Payments::Record::start_lock( $s->{lz}, $actor2, wait => 0.2 );
    SKIP: {
        skip 'the two payers share one of the 64 locks by chance', 1 unless $other;
        ok( $other, 'a second payer takes its own lock while the first is held' );
    }
    close $other if $other;
    opendir my $d, "$s->{lz}/payments" or die $!;
    my @locks = grep { /\Astart-\d+\.lock\z/ } readdir $d;
    cmp_ok( scalar @locks, '<=', 64, 'the lock files are at most 64' );
    close $lock;
};

subtest 'L5: two starts at the same instant make one session' => sub {
    my $s = pay_site();
    my ( $cookie, $token ) = visitor($s);
    # The provider is slow to answer, so a start that did not wait would still be
    # inside its create when the other scanned.
    $s->{fake}->tweak( sub { Time::HiRes::sleep(0.7); return $_[1] } );
    my @kids;
    for my $n ( 1 .. 2 ) {
        pipe( my $rd, my $wr ) or die $!;
        my $pid = fork // die "fork: $!";
        if ( !$pid ) {
            close $rd;
            my ( $st, $r ) = start( $s, $cookie, $token );
            print {$wr} JSON::PP::encode_json( { st => $st, creates => creates($s) } ), "\n";
            close $wr;
            exit 0;
        }
        close $wr;
        push @kids, [ $pid, $rd ];
    }
    my @res;
    for my $k (@kids) {
        my $line = readline $k->[1];
        waitpid $k->[0], 0;
        push @res, eval { decode_json( $line // '{}' ) } || {};
    }
    is_deeply( [ map { $_->{st} } @res ], [ 200, 200 ], 'both starts are answered 200' );
    is( $res[0]{creates} + $res[1]{creates}, 1, 'the provider was asked for one session between them' );
    my @open = grep { $_->{state} eq 'open' } attempts($s);
    is( scalar @open, 1, 'and the payer has one open attempt' );
    is( scalar( () = attempts($s) ), 1, 'and one attempt in all' );
};

done_testing;

#!/usr/bin/perl
# SM1158 S3 / T2: THE SAME EVENT DELIVERED TWICE, THEN TWICE AT ONCE FROM TWO
# FORKED PROCESSES. The marker's exclusive create is the whole of the
# idempotency: of every delivery of one event id, exactly one applies and the
# others answer `duplicate`, however they interleave. Repeated over many events
# and many processes so a race that is rare per event is met.
#
# Sabotage: replace the O_EXCL create of the marker in Record::apply_event with a
# test-then-create (-e, then open >) and this goes red: two processes both apply,
# the attempt carries the event twice and two audit lines are written.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use FakeStripe qw(event_json);
use Lazysite::Payments::Provider ();
use Lazysite::Payments::Record   ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my $lz = tempdir( CLEANUP => 1 ) . '/lazysite';
mkdir $lz;

sub new_open {
    my ($n) = @_;
    my ($rec) = Lazysite::Payments::Record::new_attempt( $lz, provider => 'stripe', mode => 'test', order_ref => "SO$n", amount => 1999, currency => 'eur',
        actor => 'visitor:0123456789abcdef' );
    return $rec->{id};
}
sub apply { my ($e) = @_; return Lazysite::Payments::Record::apply_event( $lz, provider => 'stripe', mode => 'test', ev => $e ) }
sub ev { my ( $e, $w ) = $P->parse_event( event_json(@_) ); die $w unless $e; return $e }
sub audit_lines { open my $fh, '<', "$lz/logs/audit.log" or return (); return grep { / \| payment \| / } <$fh> }

subtest 'the same event twice in one process' => sub {
    my $id = new_open(1);
    my $e  = ev( attempt => $id, id => 'evt_seq' );
    is( apply($e)->{outcome}, 'applied',   'first: applied' );
    is( apply($e)->{outcome}, 'duplicate', 'second: duplicate' );
};

subtest 'the same event at once, from several forked processes, many times over' => sub {
    my ( $events, $procs ) = ( 25, 4 );
    my @ids = map { new_open( 100 + $_ ) } 1 .. $events;
    my $out = "$lz/results";
    mkdir $out;
    my @kids;
    for my $p ( 1 .. $procs ) {
        my $pid = fork // die $!;
        if ( !$pid ) {
            # every process delivers every event, all starting together
            my $go = time + 1;
            select undef, undef, undef, 0.2;
            open my $fh, '>', "$out/$p" or die $!;
            for my $i ( 0 .. $#ids ) {
                my $r = apply( ev( attempt => $ids[$i], id => "evt_race$i" ) );
                print {$fh} "$i $r->{outcome}\n";
            }
            close $fh;
            exit 0;
        }
        push @kids, $pid;
    }
    waitpid $_, 0 for @kids;
    my %by;
    for my $p ( 1 .. $procs ) {
        open my $fh, '<', "$out/$p" or die $!;
        while (<$fh>) { my ( $i, $o ) = split; $by{$i}{$o}++ }
        close $fh;
    }
    my $bad = 0;
    for my $i ( 0 .. $events - 1 ) {
        my $a = $by{$i}{applied} // 0;
        my $d = $by{$i}{duplicate} // 0;
        $bad++ unless $a == 1 && $d == $procs - 1;
    }
    is( $bad, 0, "of $procs deliveries of each of $events events, exactly one applied and the rest were duplicates" );
    my $twice = 0;
    for my $id (@ids) {
        my ($r) = Lazysite::Payments::Record::get( $lz, $id );
        $twice++ unless $r->{state} eq 'paid' && @{ $r->{events} } == 1;
    }
    is( $twice, 0, 'every attempt is paid with its event listed once' );
    my $paid_lines = grep { / \| paid \| / } audit_lines();
    is( $paid_lines, $events + 1, 'and one `paid` audit line per event (and the sequential one before)' );
    opendir my $md, "$lz/payments/events/stripe" or die $!;
    is( scalar( grep { /^evt_race/ } readdir $md ), $events, 'one marker per event' );
};

done_testing();

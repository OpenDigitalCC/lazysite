#!/usr/bin/perl
# SM1158 S3: THE ATTEMPT AND ITS STATE MACHINE. One record per attempt, written
# whole under the attempt's lock, with no card data and no customer detail; it
# moves started -> open -> paid | processing | failed | expired (or `refused`),
# only by the steps the table allows, and each change is one `payment` line in
# the shared audit trail.
#
#   * new_attempt validates what it is given and writes state `started`
#   * an id that is not 32 hex digits names nothing (no path can be made of it)
#   * the record carries exactly the filing's fields and no personal ones
#   * open / refused are start steps: only from `started`, audited
#   * move_ok is the table: paid is reachable from every live state, and
#     nothing leaves paid
#   * page_code: the return page's code, `cancelled` only for an attempt not yet
#     reported on, never over a final state
#   * update() is under a lock: two processes adding to one attempt both land
#
# Sabotage: let move_ok allow a move out of `paid` (the paid-is-final subtest
# goes red); drop the flock in update() (the two-writers subtest loses an event).
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP   qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use Lazysite::Payments::Record ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
my $lz = tempdir( CLEANUP => 1 ) . '/lazysite';
mkdir $lz;
my $ACTOR = 'visitor:0123456789abcdef';
my %NEW   = ( provider => 'stripe', mode => 'test', order_ref => 'SO0042', amount => 1999, currency => 'eur', actor => $ACTOR, ip => '203.0.113.5' );

sub audit_lines { open my $fh, '<', "$lz/logs/audit.log" or return (); my @l = grep { / \| payment \| / } <$fh>; return @l }

subtest 'a new attempt is validated and written whole' => sub {
    my ( $rec, $why ) = Lazysite::Payments::Record::new_attempt( $lz, %NEW, now => 1_700_000_000 );
    ok( $rec, 'made' ) or diag $why;
    like( $rec->{id}, qr/\A[0-9a-f]{32}\z/, 'its id is 128 random bits, hex' );
    is( $rec->{state}, 'started', 'started' );
    is( $rec->{currency}, 'EUR', 'the currency is upper-cased' );
    is_deeply( [ sort keys %$rec ],
        [ sort qw(id provider mode order_ref amount currency actor state events flags created updated) ],
        'the record holds the filing\'s fields and nothing about the payer or a card' );
    my $f = "$lz/payments/attempts/$rec->{id}.json";
    ok( -f $f, 'the file is payments/attempts/<id>.json under the site\'s state directory' );
    is( sprintf( '%04o', ( stat $f )[2] & 07777 ), '0660', 'group-writable, never world-readable' );
    my ( $got, $st ) = Lazysite::Payments::Record::get( $lz, $rec->{id} );
    is( $st, 'ok', 'read back' );
    is_deeply( $got, $rec, 'whole' );
    like( ( audit_lines() )[-1] // '', qr/ \| \Q$ACTOR\E \| payment \| \Q$rec->{id}\E \| 203\.0\.113\.5 \| started \| payments \| mode=test/, 'one audit line for the start' );
    for my $bad (
        [ provider => 'Stripe' ], [ mode => 'staging' ], [ order_ref => '' ], [ order_ref => "a b" ], [ amount => 0 ], [ amount => '19.99' ],
        [ amount => -5 ], [ currency => 'EURO' ], [ actor => 'bob' ], [ actor => 'visitor:XYZ' ],
        )
    {
        my ( $r, $w ) = Lazysite::Payments::Record::new_attempt( $lz, %NEW, @$bad );
        ok( !$r && length $w, "refused: $bad->[0] = '$bad->[1]'" );
    }
};

subtest 'an id that is not 32 hex digits names nothing' => sub {
    for my $id ( '../../etc/passwd', '0' x 31, '0' x 33, 'G' x 32, "a" x 32 . "\n", undef, '' ) {
        my ( $r, $st ) = Lazysite::Payments::Record::get( $lz, $id );
        ok( !$r && $st eq 'absent', 'nothing for ' . ( defined $id ? "'" . ( $id =~ s/\n/\\n/gr ) . "'" : 'undef' ) );
    }
    my ( $r, $w ) = Lazysite::Payments::Record::update( $lz, '../x', sub { 1 } );
    ok( !$r, 'and an update of one is refused' );
    # a record sitting where a traversal would reach it is not read through an id
    open my $leak, '>', "$lz/payments/leak.json" or die $!;
    print {$leak} '{"id":"../leak"}';
    close $leak;
    my ( $got, $gst ) = Lazysite::Payments::Record::get( $lz, '../leak' );
    ok( !$got && $gst eq 'absent', 'an id that climbs out of the attempts directory reads nothing there' );
    ( $got, $w ) = Lazysite::Payments::Record::update( $lz, '../leak', sub { $_[0]{x} = 1; 1 } );
    ok( !$got, 'nor writes there' );
    open $leak, '<', "$lz/payments/leak.json" or die $!;
    is( do { local $/; <$leak> }, '{"id":"../leak"}', 'the file outside is as it was' );
    my ( undef, $st ) = Lazysite::Payments::Record::get( $lz, 'f' x 32 );
    is( $st, 'absent', 'as absent' );
};

subtest 'a record that cannot be read is said to be unreadable, not absent' => sub {
    my ($rec) = Lazysite::Payments::Record::new_attempt( $lz, %NEW );
    my $f = "$lz/payments/attempts/$rec->{id}.json";
    open my $fh, '>', $f or die $!;
    print {$fh} "{not json";
    close $fh;
    my ( $r, $st ) = Lazysite::Payments::Record::get( $lz, $rec->{id} );
    is( $st, 'unreadable', 'unreadable' );
    open $fh, '>', $f or die $!;
    print {$fh} qq({"id":"@{[ 'e' x 32 ]}"});
    close $fh;
    ( $r, $st ) = Lazysite::Payments::Record::get( $lz, $rec->{id} );
    is( $st, 'unreadable', 'and a record that is not the attempt it is named for is too' );
};

subtest 'the start steps: open and refused, only from started, each audited' => sub {
    my ($a) = Lazysite::Payments::Record::new_attempt( $lz, %NEW );
    my $n = () = audit_lines();
    my ( $o, $why ) = Lazysite::Payments::Record::opened( $lz, $a->{id}, session => 'cs_test_x1', url => 'https://checkout.stripe.com/c/pay/x', ip => '198.51.100.1' );
    ok( $o, 'opened' ) or diag $why;
    is( $o->{state}, 'open', 'open' );
    is( $o->{session_id}, 'cs_test_x1', 'with the session id' );
    is( $o->{url}, 'https://checkout.stripe.com/c/pay/x', 'and the address of the hosted page, for a reuse' );
    is( scalar( () = audit_lines() ), $n + 1, 'one audit line' );
    like( ( audit_lines() )[-1], qr/ \| open \| payments \| from=started mode=test/, 'naming the state it left' );
    my ( $r2, $w2 ) = Lazysite::Payments::Record::opened( $lz, $a->{id}, session => 'cs_test_x2', url => 'https://checkout.stripe.com/c/pay/y' );
    ok( !$r2, 'an open attempt cannot be opened again' );
    like( $w2, qr/open cannot become open/, 'and says why' );
    my ($b) = Lazysite::Payments::Record::new_attempt( $lz, %NEW );
    my ( $rf, $wf ) = Lazysite::Payments::Record::refused( $lz, $b->{id}, refusal => 'egress' );
    is( $rf->{state}, 'refused', 'a refused start' );
    is( $rf->{refusal}, 'egress', 'with its kind' );
    my ( $r3 ) = Lazysite::Payments::Record::opened( $lz, $b->{id}, session => 'cs_test_x3', url => 'https://checkout.stripe.com/c/pay/z' );
    ok( !$r3, 'a refused attempt is never opened afterwards' );
};

subtest 'the table: paid is reachable from every live state and nothing leaves paid' => sub {
    my $ok = \&Lazysite::Payments::Record::move_ok;
    for my $from (qw(started open processing failed expired)) {
        ok( $ok->( $from, 'paid' ), "$from -> paid (money taken is always recorded)" );
    }
    for my $to (qw(started open processing failed expired refused paid)) {
        ok( !$ok->( 'paid', $to ), "paid -> $to is not a move" );
    }
    ok( !$ok->( 'refused', 'paid' ), 'a refused attempt never had a session: no payment can be its own' );
    ok( $ok->( 'open', 'processing' ) && $ok->( 'processing', 'failed' ) && $ok->( 'open', 'expired' ), 'the forward moves' );
    ok( !$ok->( 'failed', 'processing' ) && !$ok->( 'expired', 'open' ) && !$ok->( 'open', 'started' ), 'and no move back' );
    ok( !$ok->( 'open', 'nonsense' ) && !$ok->( undef, 'paid' ), 'an unknown state is no move' );
};

subtest 'the return page code: cancelled only before the provider has reported' => sub {
    my $c = \&Lazysite::Payments::Record::page_code;
    is( $c->( { state => $_ } ), $_, "$_ is its own code" ) for qw(paid processing failed expired refused);
    is( $c->( { state => 'started' } ), 'processing', 'started: processing (the webhook has not arrived)' );
    is( $c->( { state => 'open' } ),    'processing', 'open: processing' );
    is( $c->( { state => 'open' }, 1 ), 'cancelled',  'open with the cancel flag: cancelled' );
    is( $c->( { state => 'started' }, 1 ), 'cancelled', 'started with it: cancelled' );
    is( $c->( { state => $_ }, 1 ), $_, "$_ with the flag: the record wins" ) for qw(paid processing failed expired refused);
    is( $c->(undef), 'unknown', 'no record: unknown' );
    is( $c->( { state => 'weird' } ), 'unknown', 'a state the table does not have: unknown' );
};

subtest 'update() is under the attempt\'s lock: two writers both land' => sub {
    my ($a) = Lazysite::Payments::Record::new_attempt( $lz, %NEW );
    my @kids;
    for my $k ( 1 .. 6 ) {
        my $pid = fork // die $!;
        if ( !$pid ) {
            for my $i ( 1 .. 5 ) {
                Lazysite::Payments::Record::update( $lz, $a->{id}, sub { push @{ $_[0]{events} }, { id => "k${k}e$i" }; 1 } );
            }
            exit 0;
        }
        push @kids, $pid;
    }
    waitpid $_, 0 for @kids;
    my ($r) = Lazysite::Payments::Record::get( $lz, $a->{id} );
    is( scalar @{ $r->{events} }, 30, 'six processes, five changes each: thirty events, none lost' );
    my ( $none, $why ) = Lazysite::Payments::Record::update( $lz, $a->{id}, sub { die "boom\n" } );
    ok( !$none, 'a change that dies is a refusal' );
    my ($again) = Lazysite::Payments::Record::get( $lz, $a->{id} );
    is( scalar @{ $again->{events} }, 30, 'and leaves the record as it was' );
};

done_testing();

#!/usr/bin/perl
# SM1158 S3: THE CALL RECORD, THE CAP COUNT AND THE PRUNING.
#
#   * calls.jsonl takes one fixed-field line per event and per call out
#     (at id attempt actor ip provider mode kind event_type phase outcome ms)
#     and the sink REFUSES any other key, so a secret, a signature or a body can
#     never be added by mistake and become a permanent record
#   * count_starts counts the accepted starts of the last hour, by actor and by
#     site, and says it CANNOT COUNT (undef) when the record is unreadable or
#     holds a line that is not a record - the caps then refuse (T13)
#   * prune removes by age, keeps an attempt whose hand-off is not done however
#     old, leaves an unreadable attempt alone, removes old markers and call lines
#   * prune_due runs once a day
#   * last_webhooks: the moment a verified delivery was last seen, per mode
#
# Sabotage: drop the stray-key check from record_call (the stray-key subtest
# goes red); count from a record that cannot be read as zero (the unreadable
# subtest goes red); let prune delete a pending hand-off (the keep subtest).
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

$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';
my $lz = tempdir( CLEANUP => 1 ) . '/lazysite';
mkdir $lz;
my $CALLS = "$lz/payments/calls.jsonl";
my $NOW   = 1_800_000_000;
sub lines { open my $fh, '<', $CALLS or return (); return map { decode_json($_) } <$fh> }
sub reset_calls { unlink $CALLS }

subtest 'a line carries the fixed fields and no others' => sub {
    ok( Lazysite::Payments::Record::record_call( $lz, at => $NOW, id => 'evt_1', attempt => 'a' x 32, actor => 'webhook:stripe', ip => '203.0.113.9',
            provider => 'stripe', mode => 'test', kind => 'webhook', event_type => 'checkout.session.completed', phase => 'apply',
            outcome => 'applied', ms => 12 ), 'written' );
    my @l = lines();
    is( scalar @l, 1, 'one line' );
    is( $l[0]{outcome}, 'applied', 'readable' );
    is( sprintf( '%04o', ( stat $CALLS )[2] & 07777 ), '0660', 'not world-readable' );
    for my $stray (qw(secret signature body header payload sig token)) {
        ok( !Lazysite::Payments::Record::record_call( $lz, kind => 'webhook', $stray => 'x' ), "a `$stray` field is refused" );
    }
    ok( !Lazysite::Payments::Record::record_call( $lz, kind => [ 'x' ] ), 'a reference is refused' );
    is( scalar( () = lines() ), 1, 'and nothing was written by the refusals' );
    Lazysite::Payments::Record::record_call( $lz, kind => 'start', outcome => 'x' x 500 );
    is( length( ( lines() )[-1]{outcome} ), 200, 'a long value is cut' );
    my @no = grep { !defined $_ } map { values %$_ } lines();
    is( scalar @no, 0, 'and an undefined one is left out, not written as null' );
    reset_calls();
};

subtest 'the starts of the last hour are counted by actor and by site' => sub {
    my ( $A, $B ) = ( 'visitor:aaaaaaaaaaaaaaaa', 'visitor:bbbbbbbbbbbbbbbb' );
    my $w = sub { my ( $actor, $at, $outcome, $kind ) = @_; Lazysite::Payments::Record::record_call( $lz, kind => $kind // 'start', actor => $actor, outcome => $outcome, at => $at ) };
    $w->( $A, $NOW - 10,   'accepted' ) for 1 .. 3;
    $w->( $B, $NOW - 20,   'accepted' ) for 1 .. 2;
    $w->( $A, $NOW - 3601, 'accepted' );    # outside the hour
    $w->( $A, $NOW - 5,    'rate' );        # refused by the cap itself: not counted
    $w->( $A, $NOW - 5,    'ok', 'create' ); # another kind of line
    my ( $mine, $all ) = Lazysite::Payments::Record::count_starts( $lz, $A, $NOW );
    is( $mine, 3, 'this actor: three' );
    is( $all,  5, 'the site: five' );
    my ( $none, $site ) = Lazysite::Payments::Record::count_starts( $lz, 'visitor:cccccccccccccccc', $NOW );
    is_deeply( [ $none, $site ], [ 0, 5 ], 'an actor with none: zero of the site\'s five' );
    reset_calls();
    is_deeply( [ Lazysite::Payments::Record::count_starts( $lz, $A, $NOW ) ], [ 0, 0 ], 'no record yet: zero, which is a true count' );
};

subtest 'a record that cannot be read is no count' => sub {
    Lazysite::Payments::Record::record_call( $lz, kind => 'start', actor => 'visitor:aaaaaaaaaaaaaaaa', outcome => 'accepted', at => $NOW );
    open my $fh, '>>', $CALLS or die $!;
    print {$fh} "this is not a record\n";
    close $fh;
    my @c = Lazysite::Payments::Record::count_starts( $lz, 'visitor:aaaaaaaaaaaaaaaa', $NOW );
    is_deeply( \@c, [ undef, undef ], 'a line that is not a record: undef, undef' );
    reset_calls();
    Lazysite::Payments::Record::record_call( $lz, kind => 'start', actor => 'visitor:aaaaaaaaaaaaaaaa', outcome => 'accepted', at => $NOW );
    chmod 0000, $CALLS;
    SKIP: {
        skip 'a root process reads any file', 1 if $> == 0;
        @c = Lazysite::Payments::Record::count_starts( $lz, 'visitor:aaaaaaaaaaaaaaaa', $NOW );
        is_deeply( \@c, [ undef, undef ], 'a record that will not open: undef, undef' );
    }
    chmod 0660, $CALLS;
    reset_calls();
};

subtest 'pruning is by age, keeps an unfinished hand-off, leaves what it cannot read' => sub {
    my $day = 86400;
    my $mk  = sub {
        my ( $order, $age_days, $handoff ) = @_;
        my ($r) = Lazysite::Payments::Record::new_attempt( $lz, provider => 'stripe', mode => 'test', order_ref => $order, amount => 100, currency => 'eur',
            actor => 'visitor:0123456789abcdef', now => $NOW - $age_days * $day );
        if ($handoff) { Lazysite::Payments::Record::update( $lz, $r->{id}, sub { $_[0]{handoff} = { state => $handoff, attempts => 1 }; 1 }, now => $NOW - $age_days * $day ) }
        return $r->{id};
    };
    my $old    = $mk->( 'O1', 500 );
    my $young  = $mk->( 'O2', 100 );
    my $done   = $mk->( 'O3', 500, 'done' );
    my $pend   = $mk->( 'O4', 500, 'pending' );
    my $failed = $mk->( 'O5', 500, 'failed' );
    my $junk   = 'd' x 32;
    open my $fh, '>', "$lz/payments/attempts/$junk.json" or die $!;
    print {$fh} 'garbage';
    close $fh;
    my $md = "$lz/payments/events/stripe";
    mkdir "$lz/payments/events";
    mkdir $md;
    for my $e ( [ evt_old => 500 ], [ evt_new => 5 ] ) {
        open my $m, '>', "$md/$e->[0]" or die $!;
        close $m;
        utime $NOW - $e->[1] * $day, $NOW - $e->[1] * $day, "$md/$e->[0]";
    }
    Lazysite::Payments::Record::record_call( $lz, kind => 'webhook', at => $NOW - 500 * $day, outcome => 'old' );
    Lazysite::Payments::Record::record_call( $lz, kind => 'webhook', at => $NOW - 5 * $day,   outcome => 'new' );
    my $n = Lazysite::Payments::Record::prune( $lz, keep_days => 400, now => $NOW );
    is_deeply( $n, { attempts => 2, events => 1, calls => 1 }, 'two attempts, one marker, one call line removed' );
    my $has = sub { ( Lazysite::Payments::Record::get( $lz, $_[0] ) )[1] };
    is( $has->($old),    'absent', 'the old attempt is gone' );
    is( $has->($done),   'absent', 'and the old one whose hand-off is done' );
    is( $has->($young),  'ok',     'a young one stays' );
    is( $has->($pend),   'ok',     'an old attempt whose hand-off is pending stays: money was taken' );
    is( $has->($failed), 'ok',     'and so does one whose hand-off failed' );
    ok( -e "$lz/payments/attempts/$junk.json", 'an attempt that cannot be read is left alone' );
    ok( !-e "$lz/payments/attempts/$old.lock", 'a removed attempt\'s lock file goes with it' );
    ok( !-e "$md/evt_old" && -e "$md/evt_new", 'the old marker is gone, the new one stays' );
    is_deeply( [ map { $_->{outcome} } lines() ], ['new'], 'the old call line is gone, the new one stays' );
    my $again = Lazysite::Payments::Record::prune( $lz, keep_days => 400, now => $NOW );
    is_deeply( $again, { attempts => 0, events => 0, calls => 0 }, 'a second prune finds nothing' );
};

subtest 'prune_due runs once a day' => sub {
    my $first = Lazysite::Payments::Record::prune_due( $lz, keep_days => 400, now => $NOW );
    is( ref $first, 'HASH', 'the first call prunes' );
    is( Lazysite::Payments::Record::prune_due( $lz, keep_days => 400, now => time ), undef, 'the next, the same day, does not' );
    utime time - 2 * 86400, time - 2 * 86400, "$lz/payments/pruned";
    is( ref Lazysite::Payments::Record::prune_due( $lz, keep_days => 400, now => time ), 'HASH', 'two days on it does' );
};

subtest 'the last verified delivery per mode' => sub {
    is_deeply( Lazysite::Payments::Record::last_webhooks($lz), { test => undef, live => undef }, 'none seen' );
    ok( Lazysite::Payments::Record::seen_webhook( $lz, 'test', 1_700_000_100 ), 'a test delivery seen' );
    is_deeply( Lazysite::Payments::Record::last_webhooks($lz), { test => 1_700_000_100, live => undef }, 'per mode' );
    ok( !Lazysite::Payments::Record::seen_webhook( $lz, 'staging', 5 ), 'a mode that is not one is refused' );
    Lazysite::Payments::Record::seen_webhook( $lz, 'live', 1_700_000_200 );
    is( Lazysite::Payments::Record::last_webhooks($lz)->{live}, 1_700_000_200, 'live too' );
};

subtest 'payments-status says when a verified delivery last arrived, per mode' => sub {
    require Lazysite::Payments::Actions;
    my $doc = tempdir( CLEANUP => 1 );
    mkdir "$doc/lazysite";
    my $s = Lazysite::Payments::Actions::status( {}, { docroot => $doc } );
    is_deeply( $s->{last_webhook}, { test => undef, live => undef }, 'none yet: null for each mode' );
    Lazysite::Payments::Record::seen_webhook( "$doc/lazysite", 'live', 1_700_000_300 );
    $s = Lazysite::Payments::Actions::status( {}, { docroot => $doc } );
    is_deeply( $s->{last_webhook}, { test => undef, live => 1_700_000_300 }, 'the live one seen' );
    unlike( JSON::PP->new->encode($s), qr/sk_|whsec_/, 'and the status carries no key' );
};

done_testing();

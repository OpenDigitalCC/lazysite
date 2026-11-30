#!/usr/bin/perl
# SM1158 S4 / T1, T3, T4, T5, T6, T7, T8, T9, T10 (through the endpoint): THE
# WEBHOOK, a new unauthenticated door, answers to its signature alone.
# `POST lazysite-pay.pl?webhook=stripe`, run in-process with the raw body on
# STDIN and `Stripe-Signature` in the environment, signed in the test with
# Digest::SHA - nothing reaches a network.
#
#   T1   a signed paid completion: 200; attempt paid; hand-off pending; one
#        marker; one audit line; the call record's line
#   T3   one byte of the body changed after signing: 400, and nothing written
#        but the call-record line (no marker, no attempt change, no audit line)
#   T4   signed with another secret; no header; a malformed header: 400, each
#        named in the answer and in the call record
#   T5   a signature 400 s old, and 400 s in the future: 400; 200 s old passes; the tolerance set
#        to 600 then passes
#   T6   two v1 values, only the second valid (a secret being rolled): 200
#   T7   a test event against a live attempt, and livemode disagreeing with
#        the secret that verified it: 400, named, no marker
#   T8   a session this site did not make; an unhandled type; a refund: 200,
#        recorded unknown-attempt / ignored with the type
#   T9   unpaid then async succeeded; async failed; expired
#   T10  an amount that differs, a second payment: the flags, on the record
#   and: over 256 KB is 413 unread; the live secret verifies a live delivery
#   and the mode it verified is the one recorded; GET is refused; the
#   extension off answers nothing; a provider name it does not have is
#   not-found; no webhook secret set is a configuration fault (503); a secret
#   in the wrong slot is refused; the answer says nothing of the secret
#
# Sabotage: compare the signature without the tolerance (T5); skip the livemode
# check (T7); verify with a plain `eq` against the first v1 only (T6); let the
# webhook route write a marker before verifying (T3's "nothing written").
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper ();
use FakeStripe qw(event_json signed_header);
use PayTest    qw(pay_site hit visitor start webhook webhook_secret);
use Lazysite::Payments::Record ();

my $site = pay_site();
my $lz   = $site->{lz};
my %WH   = webhook_secret();
sub calls { open my $fh, '<', "$lz/payments/calls.jsonl" or return (); return map { decode_json($_) } <$fh> }
sub markers { opendir my $d, "$lz/payments/events/stripe" or return (); return sort grep { !/^\./ } readdir $d }
sub audit_lines { open my $fh, '<', "$lz/logs/audit.log" or return (); return grep { / \| payment \| / } <$fh> }
sub get { my ($r) = Lazysite::Payments::Record::get( $lz, $_[0] ); return $r }
my $ORD = 0;
sub attempt {
    my (%o) = @_;
    my ($r) = Lazysite::Payments::Record::new_attempt( $lz, provider => 'stripe', mode => $o{mode} // 'test', order_ref => $o{order_ref} // 'SO' . ++$ORD,
        amount => 1999, currency => 'EUR', actor => 'visitor:0123456789abcdef' );
    Lazysite::Payments::Record::opened( $lz, $r->{id}, session => 'cs_test_s' . $ORD, url => 'https://checkout.stripe.com/c/pay/s' );
    return $r->{id};
}

subtest 'T1: a signed paid completion is applied' => sub {
    my $id = attempt();
    my ( $st, $r ) = webhook( $site, event => { attempt => $id, id => 'evt_t1', payment => 'pi_t1' } );
    is( $st, 200, 'answered 200' );
    is( $r->{outcome}, 'applied', 'applied' );
    my $a = get($id);
    is( $a->{state}, 'paid', 'the attempt is paid' );
    is( $a->{handoff}{state}, 'pending', 'hand-off pending' );
    is_deeply( [ markers() ], ['evt_t1'], 'one marker' );
    is( scalar( () = audit_lines() ), 3, 'three audit lines: started, open, paid' );
    my @c = grep { $_->{kind} eq 'webhook' } calls();
    is( $c[-1]{outcome}, 'applied', 'the call record says applied' );
    is( $c[-1]{event_type}, 'checkout.session.completed', 'with the event type' );
    is( $c[-1]{attempt}, $id, 'and the attempt' );
    is( $c[-1]{mode}, 'test', 'and the mode that verified it' );
    is( $c[-1]{actor}, 'webhook:stripe', 'by the webhook' );
    ok( Lazysite::Payments::Record::last_webhooks($lz)->{test}, 'and the last delivery seen is stamped' );
    ( $st, $r ) = webhook( $site, event => { attempt => $id, id => 'evt_t1', payment => 'pi_t1' } );
    is( $st, 200, 'T2 (one process): the same event again is 200' );
    is( $r->{outcome}, 'duplicate', 'duplicate' );
};

subtest 'T2: twice at once, from two forked processes, through the endpoint' => sub {
    my $n  = 12;
    my @id = map { attempt() } 1 .. $n;
    my $out = "$site->{d}/race";
    mkdir $out;
    my @kids;
    for my $p ( 1 .. 2 ) {
        my $pid = fork // die $!;
        if ( !$pid ) {
            open my $fh, '>', "$out/$p" or die $!;
            for my $i ( 0 .. $#id ) {
                my ( $st, $r ) = webhook( $site, event => { attempt => $id[$i], id => "evt_race$i" } );
                print {$fh} "$i $st $r->{outcome}\n";
            }
            close $fh;
            exit 0;
        }
        push @kids, $pid;
    }
    waitpid $_, 0 for @kids;
    my %by;
    for my $p ( 1 .. 2 ) {
        open my $fh, '<', "$out/$p" or die $!;
        while (<$fh>) { my ( $i, $st, $o ) = split; $by{$i}{$o}++; $by{$i}{status}{$st}++ }
        close $fh;
    }
    my $bad = grep { !( ( $by{$_}{applied} // 0 ) == 1 && ( $by{$_}{duplicate} // 0 ) == 1 && ( $by{$_}{status}{200} // 0 ) == 2 ) } 0 .. $n - 1;
    is( $bad, 0, "each of $n events delivered by two processes: one applied, one duplicate, both answered 200" );
    is( scalar( grep { get($_)->{state} eq 'paid' && @{ get($_)->{events} } == 1 } @id ), $n, 'every attempt paid once' );
};

subtest 'T3: one byte changed after signing' => sub {
    my $id   = attempt();
    my $body = event_json( attempt => $id, id => 'evt_t3' );
    my $sig  = signed_header( $body, time, $WH{test} );
    ( my $bad = $body ) =~ s/evt_t3/evt_t4/;
    my $n = () = calls();
    my $a = () = audit_lines();
    my ( $st, $r ) = webhook( $site, body => $bad, sig => $sig );
    is( $st, 400, 'answered 400' );
    is( $r->{reason}, 'bad-signature', 'named' );
    is_deeply( [ grep { /evt_t[34]/ } markers() ], [], 'no marker' );
    is( get($id)->{state}, 'open', 'the attempt is untouched' );
    is( scalar( () = audit_lines() ), $a, 'no audit line' );
    my @c = calls();
    is( scalar @c, $n + 1, 'exactly one new call-record line' );
    is( $c[-1]{outcome}, 'bad-signature', 'naming the refusal' );
    is( $c[-1]{phase}, 'verify', 'at the verification' );
    ok( !defined $c[-1]{mode} && !defined $c[-1]{attempt}, 'and naming no mode or attempt: nothing was believed' );
};

subtest 'T4: another secret, no header, a malformed header' => sub {
    my $body = event_json( id => 'evt_t4a' );
    my ( $st, $r ) = webhook( $site, body => $body, sig => signed_header( $body, time, 'whsec_SomebodyElsesSecretXX' ) );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'bad-signature' ], 'another secret: bad-signature' );
    ( $st, $r ) = webhook( $site, body => $body, sig => undef );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'missing-header' ], 'no header: missing-header' );
    ( $st, $r ) = webhook( $site, body => $body, sig => 'v1=' . ( 'a' x 64 ) );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'malformed-header' ], 'no timestamp: malformed-header' );
    ( $st, $r ) = webhook( $site, body => $body, sig => 'gibberish' );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'malformed-header' ], 'gibberish: malformed-header' );
    is_deeply( [ map { $_->{outcome} } ( calls() )[ -4 .. -1 ] ], [qw(bad-signature missing-header malformed-header malformed-header)], 'each named in the record' );
    is_deeply( [ grep { /evt_t4a/ } markers() ], [], 'and nothing was applied' );
};

subtest 'T5: the tolerance' => sub {
    my $id = attempt();
    my ( $st, $r ) = webhook( $site, t => time - 400, event => { attempt => $id, id => 'evt_t5a' } );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'outside-tolerance' ], '400 s old: refused' );
    ( $st, $r ) = webhook( $site, t => time + 400, event => { attempt => $id, id => 'evt_t5a' } );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'outside-tolerance' ], '400 s in the future: refused' );
    ( $st, $r ) = webhook( $site, t => time - 200, event => { attempt => $id, id => 'evt_t5a' } );
    is( $st, 200, '200 s old: inside the default 300' );
    my $wide = pay_site( payments_signature_tolerance => 600 );
    my $id2  = do { my ($x) = Lazysite::Payments::Record::new_attempt( $wide->{lz}, provider => 'stripe', mode => 'test', order_ref => 'SOW', amount => 1999,
            currency => 'EUR', actor => 'visitor:0123456789abcdef' ); Lazysite::Payments::Record::opened( $wide->{lz}, $x->{id}, session => 'cs_test_w', url => 'https://checkout.stripe.com/c/pay/w' ); $x->{id} };
    ( $st, $r ) = webhook( $wide, t => time - 400, event => { attempt => $id2, id => 'evt_t5b' } );
    is( $st, 200, 'the tolerance set to 600: 400 s old passes' );
};

subtest 'T6: a secret being rolled signs with two' => sub {
    my $id = attempt();
    my ( $st, $r ) = webhook( $site, secrets => [ 'whsec_TheOldOneNotOurs0000', $WH{test} ], event => { attempt => $id, id => 'evt_t6' } );
    is( $st, 200, 'the second v1 is the valid one: 200' );
    is( get($id)->{state}, 'paid', 'applied' );
    ( $st, $r ) = webhook( $site, secrets => [ 'whsec_NotOursAtAll0000001', 'whsec_NorIsThisOne000000x' ], event => { attempt => $id, id => 'evt_t6b' } );
    is( $st, 400, 'neither valid: refused' );
};

subtest 'T7: the modes are checked, and before any marker' => sub {
    my $live = attempt( mode => 'live' );
    my @m = markers();
    my ( $st, $r ) = webhook( $site, mode => 'test', event => { attempt => $live, id => 'evt_t7a' } );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'mode-mismatch' ], 'a test-mode event against a live attempt: 400, named' );
    my $t = attempt();
    ( $st, $r ) = webhook( $site, mode => 'test', event => { attempt => $t, id => 'evt_t7b', livemode => 1 } );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'mode-mismatch' ], 'livemode true but verified by the test secret: 400, named' );
    ( $st, $r ) = webhook( $site, mode => 'live', event => { attempt => $t, id => 'evt_t7c', livemode => 0 } );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'mode-mismatch' ], 'livemode false but verified by the live secret: 400, named' );
    is_deeply( [ markers() ], \@m, 'no marker was written by any of them' );
    is( get($t)->{state}, 'open', 'the attempt is untouched' );
    ( $st, $r ) = webhook( $site, mode => 'live', event => { attempt => $live, id => 'evt_t7d', livemode => 1 } );
    is( $st, 200, 'a live event signed by the live secret against a live attempt applies' );
    is( get($live)->{state}, 'paid', 'paid' );
    my @c = grep { $_->{kind} eq 'webhook' } calls();
    is( $c[-1]{mode}, 'live', 'and the call record names the live mode' );
    ok( Lazysite::Payments::Record::last_webhooks($lz)->{live}, 'the live delivery is stamped' );
};

subtest 'T8: not ours, not handled, a refund' => sub {
    my ( $st, $r ) = webhook( $site, event => { attempt => 'e' x 32, id => 'evt_t8a' } );
    is_deeply( [ $st, $r->{outcome} ], [ 200, 'unknown-attempt' ], 'a session this site did not make: 200, unknown-attempt' );
    ( $st, $r ) = webhook( $site, event => { attempt => 'e' x 32, id => 'evt_t8a' } );
    is_deeply( [ $st, $r->{outcome} ], [ 200, 'duplicate' ], 'and its retry is a duplicate' );
    my $id = attempt();
    ( $st, $r ) = webhook( $site, event => { attempt => $id, id => 'evt_t8b', type => 'customer.created' } );
    is_deeply( [ $st, $r->{outcome} ], [ 200, 'ignored' ], 'an unhandled type: 200, ignored' );
    # ruling 332 (2026-11-30): a refund is no longer ignored - it is recorded against
    # the attempt that holds the payment (t/unit/payments/91); a dispute is still unhandled.
    ( $st, $r ) = webhook( $site, event => { attempt => $id, id => 'evt_t8c', type => 'charge.dispute.created' } );
    is_deeply( [ $st, $r->{outcome} ], [ 200, 'ignored' ], 'a dispute: ignored' );
    ( $st, $r ) = webhook( $site, event => { id => 'evt_t8d', type => 'charge.refunded', payment => 'pi_nobody' } );
    is_deeply( [ $st, $r->{outcome} ], [ 200, 'unknown-attempt' ], 'a refund for a payment no attempt of this site holds: 200, unknown-attempt' );
    my @c = grep { $_->{kind} eq 'webhook' } calls();
    is_deeply( [ map { $_->{event_type} } @c[ -3, -2, -1 ] ], [ 'customer.created', 'charge.dispute.created', 'charge.refunded' ], 'with its type in the record' );
    is( get($id)->{state}, 'open', 'the attempt is untouched' );
};

subtest 'T9: unpaid then succeeded; failed; expired' => sub {
    my $a = attempt();
    my ( $st, $r ) = webhook( $site, event => { attempt => $a, id => 'evt_t9a', payment_status => 'unpaid' } );
    is( $r->{outcome}, 'applied', 'unpaid applied' );
    is( get($a)->{state}, 'processing', 'processing' );
    webhook( $site, event => { attempt => $a, id => 'evt_t9b', type => 'checkout.session.async_payment_succeeded' } );
    is( get($a)->{state}, 'paid', 'then paid' );
    my $b = attempt();
    webhook( $site, event => { attempt => $b, id => 'evt_t9c', type => 'checkout.session.async_payment_failed' } );
    is( get($b)->{state}, 'failed', 'failed' );
    my $c = attempt();
    webhook( $site, event => { attempt => $c, id => 'evt_t9d', type => 'checkout.session.expired' } );
    is( get($c)->{state}, 'expired', 'expired' );
};

subtest 'T10: the flags, through the endpoint' => sub {
    my $a = attempt( order_ref => 'SOFLAG' );
    webhook( $site, event => { attempt => $a, id => 'evt_t10a', amount => 5 } );
    is_deeply( get($a)->{flags}, ['amount-mismatch'], 'a paid amount that differs' );
    my $b = attempt( order_ref => 'SOFLAG2' );
    my $c = attempt( order_ref => 'SOFLAG2' );
    webhook( $site, event => { attempt => $b, id => 'evt_t10b' } );
    webhook( $site, event => { attempt => $c, id => 'evt_t10c' } );
    is_deeply( get($c)->{flags}, ['second-payment'], 'a second paid attempt for one order' );
};

subtest 'the door itself: size, method, provider, secrets, switch' => sub {
    my ( $st, $r ) = hit( $site, method => 'POST', qs => 'webhook=stripe', body => 'x', length => 256 * 1024 + 1, sig => 't=1,v1=' . ( 'a' x 64 ) );
    is( $st, 413, 'over 256 KB: 413' );
    my @c = calls();
    is( $c[-1]{outcome}, 'too-large', 'recorded as too-large' );
    ( $st, $r ) = hit( $site, method => 'GET', qs => 'webhook=stripe' );
    is( $st, 405, 'a GET is refused' );
    ( $st, $r ) = hit( $site, method => 'POST', qs => 'webhook=paypal', body => '{}' );
    is( $st, 404, 'a provider this site does not have: 404' );
    is( $r->{kind}, 'not-found', 'not-found' );
    my $body = event_json( id => 'evt_t11' );
    ( $st, $r ) = hit( $site, method => 'POST', qs => 'webhook=stripe', body => $body, length => length($body) + 5, sig => signed_header( $body, time, $WH{test} ) );
    is( $st, 400, 'a body shorter than it said: 400' );
    unlike( join( '', map { $_ // '' } webhook( $site, event => { id => 'evt_t12' } ) ), qr/whsec_|sk_test_|sk_live_/, 'an answer carries no secret' );
    my $ds = pay_site();
    unlink "$ds->{lz}/payments/keys/stripe-test-webhook.key", "$ds->{lz}/payments/keys/stripe-live-webhook.key";
    ( $st, $r ) = webhook( $ds, event => { id => 'evt_t13' } );
    is_deeply( [ $st, $r->{kind} ], [ 503, 'payments-config' ], 'no webhook secret set at all: a configuration fault (503), so the provider retries' );
    my $ws = pay_site();
    Lazysite::Payments::Keys::set( $ws->{lz}, $ws->{class}, 'test', 'webhook', $WH{test} );
    open my $kf, '>', "$ws->{lz}/payments/keys/stripe-test-webhook.key" or die $!;
    print {$kf} 'sk_test_NotAWebhookSecret';
    close $kf;
    chmod 0600, "$ws->{lz}/payments/keys/stripe-test-webhook.key";
    ( $st, $r ) = webhook( $ws, event => { id => 'evt_t14' } );
    is_deeply( [ $st, $r->{kind} ], [ 503, 'payments-config' ], 'a secret in the wrong slot is a fault, never used' );
    my $off = pay_site();
    open my $cf, '>', "$off->{lz}/lazysite.conf" or die $!;
    print {$cf} "site_name: Shop\n";
    close $cf;
    ( $st, $r ) = webhook( $off, event => { id => 'evt_t15' } );
    is_deeply( [ $st, $r->{kind} ], [ 403, 'disabled' ], 'the extension off: nothing answers' );
    ok( !-e "$off->{lz}/payments/events", 'and nothing was written' );
};

subtest 'a configuration the engine cannot read whole, and live over plain http, are refused' => sub {
    my $bad = pay_site( payments_mode => 'prod' );
    my ( $st, $r ) = webhook( $bad, event => { id => 'evt_c1' } );
    is_deeply( [ $st, $r->{kind} ], [ 503, 'payments-config' ], 'a fault in the config: refused, never defaulted' );
    my $live = pay_site( payments_mode => 'live' );
    ( $st, $r ) = webhook( $live, mode => 'live', event => { id => 'evt_c2', livemode => 1 } );
    is_deeply( [ $st, $r->{kind} ], [ 503, 'payments-config' ], 'live mode over plain http: refused' );
    like( $r->{error}, qr/https/, 'saying why' );
    ( $st, $r ) = webhook( $live, mode => 'live', event => { id => 'evt_c3', livemode => 1 }, hit => { https => 1 } );
    is( $st, 200, 'over https: taken' );
};

done_testing();

#!/usr/bin/perl
# n962 (ruling 353, boom 0.51, pay pack 1.1.0): THE HAND-OFF CALLS pay.settle WITH THE ORDER'S ACCESS TOKEN,
# kept with the attempt, as the Odoo service credential alone.
#
#   * the token is stored in the attempt's own file, as private as the file, in no other file, and is
#     never in a log line, a message or a reason; it is dropped once the hand-off no longer needs it
#   * the call: role record (pay.settle), the token in the engine's parameters and in no request input,
#     the context of a scheduled call with no person in it; a binding for another operation is refused
#     and nothing is sent to it
#   * recorded, created 1 and created 0, is success
#   * an apply that lists a change as unknown is retried, the same call, bounded; no second transaction
#   * every refusal kind of the list is handled and named: a person's is held with its reason and a
#     sentence, a configuration fault names its key, usage is logged at ERROR, not-found never echoes
#   * an attempt with no stored token is not sent: it is held, to be recorded in Odoo by hand
#   * `lazysite check` has one line: whether the hand-off can run (the service credential is set)
#
# Sabotage: send the token in `input` and not the engine's parameters (the call-shape subtest goes red); leave the
# token in the file after a flag (the dropped subtest goes red); give an attempt with no token a call (the no-token
# subtest goes red); print the Odoo message unscrubbed (the not-found and usage subtests go red).
use strict;
use warnings;
use Test::More;
use File::Find ();
use File::Temp ();
use JSON::PP   qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root);
use FakeStripe qw(event_json);
use FakeOomPay ();
use PayTest    qw(pay_site);
use Lazysite::Payments::Check    ();
use Lazysite::Payments::Handoff  ();
use Lazysite::Payments::Oom      ();
use Lazysite::Payments::Record   ();
use Lazysite::Payments::Provider ();

# Everything the engine prints is kept, so a token in a log line is found whatever wrote it.
$ENV{LAZYSITE_LOG_LEVEL} = 'DEBUG';
my ( $LOGFH, $LOG ) = File::Temp::tempfile( UNLINK => 1 );
close $LOGFH;
open my $SAVE, '>&', \*STDERR or die "dup: $!";
close STDERR;
open STDERR, '>', $LOG or die "log: $!";
sub log_text {
    STDERR->flush;
    open my $fh, '<', $LOG or return '';
    local $/;
    my $t = <$fh>;
    return $t // '';
}

my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my %CFG = ( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
    payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record', payments_choices_binding => 'shop-choices',
    payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );

my $oom;
my $N  = 0;
my $T0 = 1_700_000_000;
sub fresh { $oom = FakeOomPay->new; no warnings 'once'; $Lazysite::Payments::Oom::CALLER = $oom->caller_sub; return $oom }
fresh();

sub paid {
    my ( $s, %o ) = @_;
    my $n     = ++$N;
    my $ord   = sprintf 'S8%04d', $n;
    my $order = $oom->add_order($ord);
    my ($rec) = Lazysite::Payments::Record::new_attempt( $s->{lz}, provider => 'stripe', mode => 'test', order_ref => $ord, amount => 1999, currency => 'EUR',
        actor => 'visitor:0123456789abcdef', now => $T0, version => $oom->version_of($order), ( $o{no_token} ? () : ( access_token => $order->{token} ) ) );
    Lazysite::Payments::Record::opened( $s->{lz}, $rec->{id}, session => "cs_test_t$n", url => 'https://checkout.stripe.com/c/pay/t', now => $T0 );
    my ( $e, $w ) = $P->parse_event( event_json( attempt => $rec->{id}, id => "evt_t$n", session => "cs_test_t$n", payment => "pi_t$n" ) );
    die $w unless $e;
    Lazysite::Payments::Record::apply_event( $s->{lz}, provider => 'stripe', mode => 'test', ev => $e, now => $T0 );
    return ( $rec->{id}, $ord, "pi_t$n", $order->{token} );
}
sub get { my ( $s, $id ) = @_; my ($r) = Lazysite::Payments::Record::get( $s->{lz}, $id ); return $r }
sub run { my ( $s, $now ) = @_; return Lazysite::Payments::Handoff::run( docroot => $s->{d}, now => $now // $T0 + 10 ) }
sub records { return scalar $oom->calls_of('record') }

# The files under a tree that hold a text.
sub files_with {
    my ( $dir, $text ) = @_;
    my @hit;
    File::Find::find( { no_chdir => 1, wanted => sub {
                return unless -f $File::Find::name;
                open my $fh, '<:raw', $File::Find::name or return;
                local $/;
                my $t = <$fh> // '';
                push @hit, $File::Find::name if index( $t, $text ) >= 0;
            } }, $dir );
    return sort @hit;
}

subtest 'the token is kept in the attempt\'s file, as private as it, and in no other' => sub {
    my $s = pay_site(%CFG);
    my ( $id, undef, $pi, $tok ) = paid($s);
    my $file = Lazysite::Payments::Record::attempts_dir( $s->{lz} ) . "/$id.json";
    is( get( $s, $id )->{access_token}, $tok, 'the attempt holds the order\'s token' );
    is_deeply( [ files_with( $s->{d}, $tok ) ], [$file], 'and the attempt\'s file is the one file that does' );
    my ( $id2 ) = paid( $s, no_token => 1 );
    my $mode = ( stat $file )[2] & 07777;
    is( $mode, ( stat( Lazysite::Payments::Record::attempts_dir( $s->{lz} ) . "/$id2.json" ) )[2] & 07777, 'the file has the mode every attempt file has' );
    is( $mode & 0007, 0, 'and it is closed to other users' );
    ok( !exists get( $s, $id2 )->{access_token}, 'a start with no token stores none' );
    my ($bad) = Lazysite::Payments::Record::new_attempt( $s->{lz}, provider => 'stripe', mode => 'test', order_ref => 'S1', amount => 100, currency => 'EUR',
        actor => 'visitor:0123456789abcdef', access_token => "has a space\n" );
    ok( !exists $bad->{access_token}, 'a token that is not visible ASCII with no space is not stored' );
    my ( $r, $why ) = Lazysite::Payments::Record::set_token( $s->{lz}, $id2, 'tok-late' );
    is( $r && $r->{access_token}, 'tok-late', 'an attempt with none is given the token of the start that reuses it' );
    ( $r, $why ) = Lazysite::Payments::Record::set_token( $s->{lz}, $id2, 'tok-other' );
    is( get( $s, $id2 )->{access_token}, 'tok-late', 'and one that has a token keeps it' );
};

subtest 'the call: pay.settle, the token in the engine\'s parameters, as the service credential alone' => sub {
    fresh();
    my $s = pay_site(%CFG);
    my ( $id, $ord, $pi, $tok ) = paid($s);
    run($s);
    is( records(), 1, 'one call' );
    my ($c) = $oom->calls_of('record');
    is( $c->{engine}{access_token}, $tok, 'the engine\'s parameters carry the order\'s token' );
    is_deeply( $c->{input}, {}, 'no request input carries it' );
    is_deeply( [ sort keys %{ $c->{engine} } ],
        [ sort qw(provider provider_id order version amount currency payment_intent charge checkout_session balance_transaction fee fee_currency net paid_at livemode postings access_token) ],
        'pay.record\'s parameters plus access_token, and no other' );
    is_deeply( [ sort keys %{ $c->{ctx} } ], ['mode'], 'the context is a scheduled call and nothing of a person' );
    is( $c->{ctx}{mode}, 'scheduled', 'scheduled' );
    is( get( $s, $id )->{handoff}{state}, 'done', 'done' );

    # a binding that runs another operation is the site's to change, and nothing is sent to it
    require Lazysite::Odoo;
    my $sent = 0;
    my $n    = records();
    my ($id2) = paid($s);
    {
        no warnings qw(redefine once);
        local $Lazysite::Payments::Oom::CALLER = undef;
        local *Lazysite::Odoo::find_binding = sub { return ( { id => 'shop-record', operation => 'pay.record' }, '' ) };
        local *Lazysite::Odoo::call         = sub { $sent++; return { ok => 1 } };
        run( $s, $T0 + 20 );
    }
    is( $sent, 0, 'a binding for pay.record is sent nothing' );
    my $h = get( $s, $id2 )->{handoff};
    is_deeply( [ @$h{qw(state kind reason setting)} ], [ 'flagged', 'config', 'wrong-operation', 'payments_handoff_binding' ], 'it is a configuration fault naming the setting' );
    like( $h->{message}, qr/pay\.settle.*boom 0\.51.*pay pack 1\.1\.0/s, 'and says what the hand-off needs' );
};

subtest 'recorded, created 1 and created 0, is success' => sub {
    my $o = fresh();
    my $s = pay_site(%CFG);
    my ( $id, $ord, $pi ) = paid($s);
    run($s);
    my $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state answered)} ], [ 'done', 'recorded' ], 'created 1: done' );
    ok( !$h->{repeat}, 'a first record is not a repeat' );
    is( scalar( () = $o->tx ), 1, 'one transaction' );
    Lazysite::Payments::Record::handoff_update( $s->{lz}, $id, sub { { state => 'pending', attempts => 0 } } );
    run($s);
    $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state answered repeat)} ], [ 'done', 'recorded', 1 ], 'created 0: done, and said to be a repeat' );
    is( scalar( () = $o->tx ), 1, 'still one transaction' );
};

subtest 'an apply that lists a change as unknown is retried, the same call, bounded; one transaction' => sub {
    my $o = fresh();
    my $s = pay_site(%CFG);
    my ( $id, $ord, $pi ) = paid($s);
    $o->lose_answer(1);    # Odoo made the transaction; the answer never came
    my $t = $T0 + 10;
    run( $s, $t );
    my $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state last next)} ], [ 'failed', 'unknown-change', $t + 300 ], 'failed with the reason, tried again in five minutes' );
    is( scalar( () = $o->tx ), 1, 'Odoo did make it' );
    run( $s, $t + 300 );
    $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state answered repeat)} ], [ 'done', 'recorded', 1 ], 'the retry finds it done: recorded, created 0' );
    is( scalar( () = $o->tx ), 1, 'and there is still one transaction' );
    my ( $a, $b ) = map { ( $o->calls_of('record') )[$_]{engine} } 0, 1;
    my @same = qw(provider provider_id order version amount currency payment_intent postings access_token);
    is_deeply( { %$b{@same} }, { %$a{@same} }, 'the same call' );

    $o = fresh();
    $o->lose_answer( 1, 0 );    # the write was not made
    $s = pay_site(%CFG);
    ( $id, $ord, $pi ) = paid($s);
    run( $s, $t );
    is( scalar( () = $o->tx ), 0, 'nothing in Odoo after the lost write' );
    run( $s, $t + 300 );
    is( get( $s, $id )->{handoff}{state}, 'done', 'the retry makes it' );
    is( scalar( () = $o->tx ), 1, 'one transaction' );

    # the bound: the schedule of a retry (5 minutes, 15 minutes, an hour, then hourly), for three days, then held
    $o = fresh();
    $o->lose_answer( 100000, 0 );
    $s = pay_site(%CFG);
    ( $id, $ord, $pi ) = paid($s);
    run( $s, $t );
    my $guard = 0;
    while ( ( get( $s, $id )->{handoff}{state} // '' ) eq 'failed' ) {
        last if ++$guard > 200;
        run( $s, get( $s, $id )->{handoff}{next} );
    }
    $h = get( $s, $id )->{handoff};
    ok( $guard < 200, 'the retrying ends' );
    is_deeply( [ @$h{qw(state reason last)} ], [ 'flagged', 'retries-exhausted', 'unknown-change' ], 'held for a person with the last reason' );
    cmp_ok( records(), '<=', 80, 'in a bounded number of calls (' . records() . ')' );
    ok( !exists get( $s, $id )->{access_token}, 'and the token is dropped' );
};

# Every refusal of the list, in the order boom 0.51 gives them, and what the hand-off does with it.
my @PERSON = qw(conflict not-found changed amount-mismatch cancelled already-paid not-a-quotation expired nothing-to-pay);
my @CONFIG = (
    [ 'no-service-credential', undef,                                  qr/odoo_service_login/,  qr/odoo_service_login and odoo_service_key_file/ ],
    [ 'not-permitted',         'pay.settle: pay_settle = off',         qr/pay_settle/,          qr/pay_settle = off/ ],
    [ 'not-permitted',         undef,                                  qr/payment\.provider/,   qr/read-only access to payment\.provider/ ],
    [ 'no-provider',           undef,                                  qr/payments_provider_id/, qr/not a Stripe payment provider/ ],
    [ 'provider-disabled',     undef,                                  qr/payments_provider_id/, qr/is disabled/ ],
    [ 'no-payment-method',     undef,                                  qr/payments_provider_id/, qr/no card payment method/ ],
    [ 'postings-mismatch',     'journal_id: given 6, the provider\'s journal is 7', qr/payments_journal_id/, qr/journal_id: given 6/ ],
    [ 'not-applicable',        undef,                                  qr/Odoo connection/,     qr/Odoo 18\.0/ ],
);

subtest 'a person\'s refusal is held with its reason and a sentence, sent once, never retried' => sub {
    for my $code (@PERSON) {
        my $o = fresh();
        my $s = pay_site(%CFG);
        my ($id) = paid($s);
        $o->fail( { ok => 0, kind => 'refused', code => $code } );
        run($s);
        my $h = get( $s, $id )->{handoff};
        is_deeply( [ @$h{qw(state reason)} ], [ 'flagged', $code ], "$code: flagged with its reason" );
        ok( !defined $h->{kind}, "$code: not a configuration fault" );
        like( $h->{message} // '', qr/\S{3,}.* .*\S/, "$code: and the person is told what it is" );
        run( $s, $T0 + 7 * 86400 );
        is( records(), 1, "$code: sent once" );
        ok( !exists get( $s, $id )->{access_token}, "$code: the token is dropped, it is not needed again" );
    }
};

subtest 'a configuration refusal names its key, and is tried again at the hour' => sub {
    for my $case (@CONFIG) {
        my ( $code, $said, $setting, $fix ) = @$case;
        my $o = fresh();
        my $s = pay_site(%CFG);
        my ($id) = paid($s);
        $o->fail( { ok => 0, kind => 'refused', code => $code, ( defined $said ? ( message => $said ) : () ) } );
        run($s);
        my $h = get( $s, $id )->{handoff};
        my $name = $code . ( defined $said ? ' (' . ( $said =~ /pay_settle/ ? 'pay_settle = off' : 'named' ) . ')' : '' );
        is_deeply( [ @$h{qw(state kind reason)} ], [ 'flagged', 'config', $code ], "$name: flagged as a configuration fault" );
        like( $h->{setting}, $setting, "$name: the setting is named" );
        like( $h->{message}, $fix,     "$name: and what to change" );
        is( $h->{config_next}, $T0 + 10 + 3600, "$name: tried again in an hour" );
    }
    my $o = fresh();
    my $s = pay_site(%CFG);
    my ($id) = paid($s);
    $o->service(0);
    run($s);
    my $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state kind reason)} ], [ 'flagged', 'config', 'no-service-credential' ], 'through the stand-in: no service credential' );
    like( $h->{message}, qr/set odoo_service_login and odoo_service_key_file/, 'it says to set both' );
    $o->service(1);
    $o->pay_settle(0);
    run( $s, $T0 + 10 + 3600 );
    $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state kind reason)} ], [ 'flagged', 'config', 'not-permitted' ], 'through the stand-in: pay_settle = off' );
    like( $h->{setting}, qr/pay_settle/, 'it names pay_settle' );
    $o->pay_settle(1);
    run( $s, $T0 + 10 + 7200 );
    is( get( $s, $id )->{handoff}{state}, 'done', 'and when the operator fixes it the next try records the payment' );
    ok( !exists get( $s, $id )->{handoff}{kind}, 'with the flag cleared' );
};

subtest 'usage is a bug of ours, logged at ERROR; the token is in no log line, message or reason' => sub {
    my $o = fresh();
    my $s = pay_site(%CFG);
    my ( $id, undef, undef, $tok ) = paid($s);
    my $before = length log_text();
    $o->fail( { ok => 0, kind => 'refused', code => 'usage', error => "usage: access_token $tok is not accepted" } );
    run($s);
    my $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state reason)} ], [ 'flagged', 'usage' ], 'held' );
    like( $h->{message}, qr/bug in the hand-off/, 'and said to be a bug' );
    my $new = substr( log_text(), $before );
    like( $new, qr/\[ERROR\].*a bug in the payments hand-off.*reason=usage/, 'logged at ERROR' );
    unlike( $new, qr/\Q$tok\E/, 'the token is not in it' );
    like( $new, qr/\[token\]/, 'where Odoo\'s text had it, it is replaced' );

    # not-found: whatever Odoo says, the token is never echoed
    $o = fresh();
    $s = pay_site(%CFG);
    ( $id, undef, undef, $tok ) = paid($s);
    $before = length log_text();
    $o->fail( { ok => 0, kind => 'refused', code => 'not-found', error => "no such order for $tok", message => "no such order for $tok" } );
    run($s);
    $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state reason)} ], [ 'flagged', 'not-found' ], 'not-found is held' );
    unlike( JSON::PP->new->canonical->encode($h), qr/\Q$tok\E/, 'the hand-off record does not hold the token' );
    ok( !exists get( $s, $id )->{access_token}, 'nor does the attempt, any more' );
    unlike( substr( log_text(), $before ), qr/\Q$tok\E/, 'nor does the log' );
    my $r = Lazysite::Payments::Oom::record( $s->{d}, 'b', { access_token => $tok } );
    unlike( JSON::PP->new->canonical->encode($r), qr/\Q$tok\E/, 'nor the answer of the hand-off\'s own call' );

    # a config refusal whose Odoo text carries it
    $o = fresh();
    $o->fail( { ok => 0, kind => 'refused', code => 'no-provider', message => "provider for $tok" } );
    $r = Lazysite::Payments::Oom::record( $s->{d}, 'b', { access_token => $tok } );
    is( $r->{kind}, 'config', 'a configuration refusal' );
    unlike( JSON::PP->new->canonical->encode($r), qr/\Q$tok\E/, 'its text is scrubbed of the token' );
};

subtest 'an attempt with no stored token is not sent, and is held to be recorded in Odoo by hand' => sub {
    my $o = fresh();
    my $s = pay_site(%CFG);
    my ($id) = paid( $s, no_token => 1 );
    my $r = run($s);
    is( records(), 0, 'pay.settle was not called' );
    is( $r->{detail}{flagged}, 1, 'the run counts it as held' );
    my $h = get( $s, $id )->{handoff};
    is_deeply( [ @$h{qw(state reason)} ], [ 'flagged', 'no-access-token' ], 'flagged, with the reason' );
    like( $h->{message}, qr/record the payment in Odoo by hand/, 'which says it is recorded by hand' );
    ok( !defined $h->{kind}, 'a person\'s to do, not a setting' );
    run( $s, $T0 + 7 * 86400 );
    is( records(), 0, 'and never tried again' );
    like( log_text(), qr/a payment is flagged for a person.*reason=no-access-token/s, 'it is named in the log' );
};

subtest 'the token stays while the posting is followed and goes when it ends' => sub {
    my $o = fresh();
    my $s = pay_site(%CFG);
    my ( $id, undef, $pi, $tok ) = paid($s);
    run($s);
    is( get( $s, $id )->{access_token}, $tok, 'recorded, not yet posted: the poll needs it, so it is kept' );
    $o->post_process($pi);
    run( $s, $T0 + 10 + 900 );
    is( get( $s, $id )->{handoff}{posted}, 1, 'posted' );
    ok( !exists get( $s, $id )->{access_token}, 'and the token is dropped' );
    is_deeply( [ files_with( $s->{d}, $tok ) ], [], 'it is in no file of the site' );
};

subtest 'lazysite check says in one line whether the hand-off can run' => sub {
    my $s = pay_site(%CFG);
    my $odoo = "$s->{lz}/odoo.conf";
    sub conf { my ( $f, $c ) = @_; open my $fh, '>', $f or die "$f: $!"; print {$fh} $c; close $fh }
    my $say = sub { return Lazysite::Payments::Check::run( $s->{d}, $s->{lz} ) };

    my $rows = $say->();
    is( scalar @$rows, 1, 'one line' );
    is( $rows->[0]{level}, 'FAIL', 'no service credential: it cannot run' );
    like( $rows->[0]{text}, qr/cannot run.*odoo_service_login and odoo_service_key_file/, 'naming both keys' );
    like( $rows->[0]{fix},  qr/set odoo_service_login and odoo_service_key_file/, 'and what to set' );

    conf( $odoo, "odoo_service_login: shop-service\n" );
    is( $say->()->[0]{level}, 'FAIL', 'half set: it cannot run' );

    conf( $odoo, "odoo_service_login: shop-service\nodoo_service_key_file: /srv/keys/shop-service.key\n" );
    $rows = $say->();
    is( scalar @$rows, 1, 'one line' );
    is( $rows->[0]{level}, 'OK', 'both set: it can run' );
    like( $rows->[0]{text}, qr/can run.*service credential is set/, 'and says why' );
    unlike( $rows->[0]{text}, qr{shop-service\.key}, 'it does not name the key file' );

    my $fixed = pay_site( payments_order_reference => 'SO1', payments_order_amount => 100, payments_order_currency => 'EUR' );
    $rows = Lazysite::Payments::Check::run( $fixed->{d}, $fixed->{lz} );
    is_deeply( [ $rows->[0]{level}, scalar @$rows ], [ 'OK', 1 ], 'a site with a fixed order has no hand-off, one OK line' );
    like( $rows->[0]{text}, qr/not in use/, 'and says so' );

    # through the real tool
    my $root = repo_root();
    my $script = "$root/tools/lazysite-check.pl";
    local @ENV{qw(LAZYSITE_EXTENSION_DIRS LAZYSITE_DEV_SERVER)};
    delete @ENV{qw(LAZYSITE_EXTENSION_DIRS LAZYSITE_DEV_SERVER)};
    unlink $odoo;
    my $out = qx($^X -I\Q$root/lib\E \Q$script\E --docroot \Q$s->{d}\E 2>&1);
    like( $out, qr/payments hand-off cannot run: the Odoo service credential is not set/, 'the tool prints the line' );
    conf( $odoo, "odoo_service_login: shop-service\nodoo_service_key_file: /srv/keys/shop-service.key\n" );
    $out = qx($^X -I\Q$root/lib\E \Q$script\E --docroot \Q$s->{d}\E 2>&1);
    like( $out, qr/payments hand-off can run: the Odoo service credential is set/, 'and the other' );
    is( scalar( () = $out =~ /payments hand-off/g ), 1, 'once' );
};

subtest 'no token any test used is in anything the run logged' => sub {
    unlike( log_text(), qr/tok-S8\d{4}/, 'the log holds no order token' );
    unlike( log_text(), qr/tok-late/, 'or the one set later' );
};

done_testing();

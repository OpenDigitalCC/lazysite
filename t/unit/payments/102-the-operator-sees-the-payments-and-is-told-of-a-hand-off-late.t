#!/usr/bin/perl
# SM1158 S7: THE OPERATOR'S VIEW OF THE PAYMENTS, and the notice and the health lines that say
# when something is wrong.
#
#   * payments-list: the attempts by state, the hand-off's states, the flags and the late count;
#     the failures and the flagged ones named; the last webhook seen per mode; a filtered, paged
#     list. It shows no order token, no actor and no event
#   * payments-calls: the call record newest first, filtered by attempt and by kind; the hand-off
#     writes its own line (kind handoff); a record that cannot be read is refused
#   * the notice: a payment taken more than a day ago that Odoo has not been told of is one bell
#     notice naming the order and the attempt, once
#   * the health lines: each only when it finds something, so a healthy site is the one line it was
#   * the page: the extension's own manager page asks for exactly these two actions
#
# Sabotage: show the attempt's token in the list (the first subtest is red); notice again on every
# run (the notice subtest is red); let the list answer a state it was not asked for.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                   qw(repo_root);
use FakeStripe                   qw(event_json);
use FakeOomPay                   ();
use PayTest                      qw(pay_site);
use Lazysite::Payments::Actions  ();
use Lazysite::Payments::Check    ();
use Lazysite::Payments::Handoff  ();
use Lazysite::Payments::Keys     ();
use Lazysite::Payments::Oom      ();
use Lazysite::Payments::Provider ();
use Lazysite::Payments::Record   ();

$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';
my ($P) = Lazysite::Payments::Provider::class_for('stripe');
my %CFG = ( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
    payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record', payments_choices_binding => 'shop-choices',
    payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );
my $T0  = 1_700_000_000;
my $DAY = 86400;
my $oom = FakeOomPay->new;
{
    no warnings 'once';
    $Lazysite::Payments::Oom::CALLER = $oom->caller_sub;
}
my $N = 0;

# A paid attempt on an Odoo order, as the webhook leaves it: ( id, order, token ).
sub paid {
    my ( $s, %o ) = @_;
    my $n     = ++$N;
    my $ord   = sprintf 'S9%04d', $n;
    my $order = $oom->add_order($ord);
    my ($rec) = Lazysite::Payments::Record::new_attempt( $s->{lz}, provider => 'stripe', mode => 'test', order_ref => $ord, amount => 1999, currency => 'EUR',
        actor => 'visitor:0123456789abcdef', now => $o{now} // $T0, version => $oom->version_of($order), access_token => $order->{token} );
    Lazysite::Payments::Record::opened( $s->{lz}, $rec->{id}, session => "cs_test_o$n", url => 'https://checkout.stripe.com/c/pay/o', now => $o{now} // $T0 );
    my ($e) = $P->parse_event( event_json( attempt => $rec->{id}, id => "evt_o$n", session => "cs_test_o$n", payment => "pi_o$n", amount => $o{event_amount} // 1999 ) );
    Lazysite::Payments::Record::apply_event( $s->{lz}, provider => 'stripe', mode => 'test', ev => $e, now => $o{now} // $T0 );
    return ( $rec->{id}, $ord, $order->{token} );
}
sub get { my ( $s, $id ) = @_; my ($r) = Lazysite::Payments::Record::get( $s->{lz}, $id ); return $r }
sub ctx { my ( $s, %o ) = @_; return { docroot => $s->{d}, user => 'op', %o } }
sub list { my ( $s, $p, %o ) = @_; return Lazysite::Payments::Actions::list( $p // {}, ctx( $s, %o ) ) }
sub calls { my ( $s, $p, %o ) = @_; return Lazysite::Payments::Actions::calls( $p // {}, ctx( $s, %o ) ) }
sub notices {
    my ($s) = @_;
    open my $fh, '<', "$s->{lz}/logs/notices.jsonl" or return ();
    return map { decode_json($_) } <$fh>;
}

# One site, seeded: an open attempt, a refused one, a paid one handed over, a paid one whose hand-off
# failed, a paid one flagged for a person, and a paid one whose amount differed.
my $s = pay_site(%CFG);
make_path("$s->{lz}/logs");
my ( $open_id, $refused_id );
{
    my ($o) = Lazysite::Payments::Record::new_attempt( $s->{lz}, provider => 'stripe', mode => 'test', order_ref => 'S-OPEN', amount => 500, currency => 'EUR',
        actor => 'visitor:0123456789abcdef', now => $T0 + 1 );
    Lazysite::Payments::Record::opened( $s->{lz}, $o->{id}, session => 'cs_test_open', url => 'https://checkout.stripe.com/c/pay/x', now => $T0 + 1 );
    $open_id = $o->{id};
    my ($r) = Lazysite::Payments::Record::new_attempt( $s->{lz}, provider => 'stripe', mode => 'test', order_ref => 'S-REFUSED', amount => 600, currency => 'EUR',
        actor => 'visitor:0123456789abcdef', now => $T0 + 2 );
    Lazysite::Payments::Record::refused( $s->{lz}, $r->{id}, refusal => 'provider-refused', now => $T0 + 2 );
    $refused_id = $r->{id};
}
my ( $done_id, $done_ord )                  = paid( $s, now => $T0 + 3 );
my ( $failed_id, $failed_ord, $failed_tok ) = paid( $s, now => $T0 + 4 );
my ( $held_id, $held_ord )                  = paid( $s, now => $T0 + 5 );
my ( $odd_id, $odd_ord )                    = paid( $s, now => $T0 + 6 );
Lazysite::Payments::Record::update( $s->{lz}, $odd_id, sub { $_[0]{flags} = ['amount-mismatch'], 1 } );

# the hand-off, by the job: the first is recorded, the second fails (Odoo down), the third is
# refused for a person; the fourth is left pending (its turn has not come)
{
    $oom->fail( { ok => 0, kind => 'transport-failure' } );
    Lazysite::Payments::Record::handoff_update( $s->{lz}, $odd_id, sub { +{ %{ $_[0] }, next => $T0 + 10 * $DAY } }, now => $T0 + 7 );
    Lazysite::Payments::Record::handoff_update( $s->{lz}, $done_id, sub { +{ %{ $_[0] }, next => $T0 + 10 * $DAY } }, now => $T0 + 7 );
    Lazysite::Payments::Record::handoff_update( $s->{lz}, $held_id, sub { +{ %{ $_[0] }, next => $T0 + 10 * $DAY } }, now => $T0 + 7 );
    my $r = Lazysite::Payments::Handoff::run( docroot => $s->{d}, now => $T0 + 20 );
    is_deeply( [ @{ $r->{detail} }{qw(due retried)} ], [ 1, 1 ], 'the job tried the one attempt that was due, and it failed' );
    $oom->fail(undef);
    Lazysite::Payments::Record::handoff_update( $s->{lz}, $done_id, sub { +{ %{ $_[0] }, next => 0 } }, now => $T0 + 30 );
    $r = Lazysite::Payments::Handoff::run( docroot => $s->{d}, now => $T0 + 30 );
    is( $r->{detail}{done}, 1, 'then one is recorded in Odoo' );
    Lazysite::Payments::Record::handoff_update( $s->{lz}, $held_id, sub { +{ %{ $_[0] }, state => 'flagged', reason => 'changed', message => 'the quotation changed after it was paid', attempts => 1, since => $T0 + 5, at => $T0 + 31 } }, now => $T0 + 31 );
}
Lazysite::Payments::Record::seen_webhook( $s->{lz}, 'test', $T0 + 100 );

subtest 'payments-list: the attempts by state, the hand-offs, the flags, the failures and the last webhook' => sub {
    my $r = list( $s, {}, now => $T0 + 3600 );
    ok( $r->{ok}, 'answers' ) or diag explain $r;
    is_deeply( $r->{counts}{state}, { open => 1, refused => 1, paid => 4 }, 'attempts by state' );
    is( $r->{counts}{total}, 6, 'the total' );
    is_deeply( $r->{counts}{handoff}, { done => 1, failed => 1, flagged => 1, pending => 1 }, 'the hand-off states' );
    is_deeply( $r->{counts}{flags}, { 'amount-mismatch' => 1 }, 'the flags' );
    is( $r->{counts}{late}, 0, 'none is late inside a day' );
    is_deeply( [ sort map { $_->{id} } @{ $r->{failures} } ], [ sort $failed_id, $held_id ], 'the failures are the failed and the held, and no other' );
    my ($f) = grep { $_->{id} eq $held_id } @{ $r->{failures} };
    is( $f->{handoff}{message}, 'the quotation changed after it was paid', 'a held hand-off says why, in words' );
    is_deeply( $r->{last_webhook}, { test => $T0 + 100, live => undef }, 'the last webhook seen, per mode' );
    is( $r->{matched},         6,       'every attempt matches with no filter' );
    is( $r->{attempts}[0]{id}, $odd_id, 'newest first' );

    my $text = encode_json($r);
    unlike( $text, qr/\Q$failed_tok\E/,                'no order token in the answer' );
    unlike( $text, qr/access_token|visitor:|"events"/, 'no token field, no actor, no events' );
};

subtest 'payments-list: filters and paging, and what is refused' => sub {
    is_deeply( [ map { $_->{id} } @{ list( $s, { state => 'open' } )->{attempts} } ], [$open_id], 'by state' );
    is( list( $s, { state => 'paid' } )->{matched}, 4, 'paid: four' );
    is_deeply( [ map { $_->{id} } @{ list( $s, { handoff => 'failed' } )->{attempts} } ], [$failed_id], 'by hand-off state' );
    is_deeply( [ map { $_->{id} } @{ list( $s, { handoff => 'none' } )->{attempts} } ], [ $refused_id, $open_id ], 'hand-off none: the attempts that are not an Odoo order paid' );
    is_deeply( [ map { $_->{id} } @{ list( $s, { flag => 'amount-mismatch' } )->{attempts} } ], [$odd_id], 'by flag' );
    is_deeply( [ map { $_->{id} } @{ list( $s, { order => $failed_ord } )->{attempts} } ], [$failed_id], 'by order reference' );
    my $late = list( $s, { handoff => 'late' }, now => $T0 + 3 * $DAY );
    is_deeply( [ sort map { $_->{id} } @{ $late->{attempts} } ], [ sort $odd_id, $held_id, $failed_id ], 'late: paid more than a day ago and not handed over' );
    ok( !( grep { $_->{id} eq $done_id } @{ $late->{attempts} } ), 'a recorded payment is never late' );
    is( $late->{counts}{late}, 3, 'and the count says so' );

    my $p1 = list( $s, { limit => 2 } );
    my $p2 = list( $s, { limit => 2, offset => 2 } );
    is_deeply( [ scalar @{ $p1->{attempts} }, scalar @{ $p2->{attempts} }, $p1->{matched} ], [ 2, 2, 6 ], 'a page of two, and the next' );
    isnt( $p1->{attempts}[0]{id}, $p2->{attempts}[0]{id}, 'a different two' );
    is( list( $s, { limit => 100000 } )->{limit}, 200, 'the page is capped at 200' );

    for my $bad ( [ state => 'paidish' ], [ handoff => 'later' ], [ flag => 'Bad Flag' ], [ order => "a b" ], [ limit => 'many' ], [ offset => '-1' ] ) {
        my $r = list( $s, { $bad->[0] => $bad->[1] } );
        is_deeply( [ $r->{ok}, $r->{kind}, $r->{field} ], [ 0, 'invalid', $bad->[0] ], "$bad->[0]: refused, naming the field" );
    }
};

subtest 'payments-calls: the hand-off\'s own calls, and the filters' => sub {
    my $r = calls($s);
    ok( $r->{ok}, 'answers' ) or diag explain $r;
    my @h = grep { $_->{kind} eq 'handoff' } @{ $r->{calls} };
    is( scalar @h, 2, 'the two hand-offs the job made are in the record' );
    my ($d) = grep { $_->{attempt} eq $done_id } @h;
    is( $d->{outcome}, 'done', 'a recorded hand-off says done' );
    my ($x) = grep { $_->{attempt} eq $failed_id } @h;
    ok( $x && $x->{outcome} =~ /\Aretried:/, 'a failed hand-off says that it is to be retried' );
    is( $d->{actor}, 'job:payments-handoff', 'made by the job' );
    ok( defined $d->{ms}, 'with its time' );
    is_deeply( [ map { $_->{attempt} } @{ calls( $s, { attempt => $done_id } )->{calls} } ], [$done_id], 'by attempt' );
    is( scalar @{ calls( $s, { kind => 'handoff' } )->{calls} }, 2, 'by kind' );
    is( scalar @{ calls( $s, { kind => 'handoff', limit => 1 } )->{calls} }, 1, 'a limit' );
    is( calls( $s, { kind => 'handoff', limit => 1 } )->{matched}, 2, 'and the count that matched' );
    my @at = map { $_->{at} } @{ $r->{calls} };
    is_deeply( \@at, [ sort { $b <=> $a } @at ], 'newest first' );
    my $text = encode_json($r);
    unlike( $text, qr/access_token|secret|signature/i, 'no secret field in any line' );
    for my $bad ( [ attempt => 'xyz' ], [ kind => 'a b' ], [ limit => 'x' ] ) {
        my $e = calls( $s, { $bad->[0] => $bad->[1] } );
        is_deeply( [ $e->{ok}, $e->{kind}, $e->{field} ], [ 0, 'invalid', $bad->[0] ], "$bad->[0]: refused" );
    }
    my $s2   = pay_site(%CFG);
    my $file = "$s2->{lz}/payments/calls.jsonl";
    make_path("$s2->{lz}/payments");
    open my $fh, '>', $file or die $!;
    print {$fh} "not json\n";
    close $fh;
    my $bad = calls($s2);
    is_deeply( [ $bad->{ok}, $bad->{kind} ], [ 0, 'unavailable' ], 'a record that cannot be read is refused, not shown as empty' );
};

subtest 'the notice: a payment Odoo has not been told of for a day is one bell notice, naming the order and the attempt' => sub {
    my $n = pay_site(%CFG);
    make_path("$n->{lz}/logs");
    $oom->fail( { ok => 0, kind => 'transport-failure' } );
    my ( $id, $ord, $tok ) = paid( $n, now => $T0 );
    my ( $ok_id, undef ) = paid( $n, now => $T0 );
    Lazysite::Payments::Handoff::run( docroot => $n->{d}, now => $T0 + 10 );
    $oom->fail(undef);
    is( scalar( () = notices($n) ), 0, 'nothing is said inside the first day' );
    $oom->fail( { ok => 0, kind => 'transport-failure' } );
    Lazysite::Payments::Handoff::run( docroot => $n->{d}, now => $T0 + $DAY - 100 );
    is( scalar( () = notices($n) ), 0, 'nor just before it' );
    Lazysite::Payments::Handoff::run( docroot => $n->{d}, now => $T0 + $DAY + 3600 );
    my @say = notices($n);
    is( scalar @say, 2, 'a day on: one notice for each of the two attempts' ) or diag explain \@say;
    my ($mine) = grep { $_->{message} =~ /\Q$ord\E/ } @say;
    ok( $mine, 'it names the order' );
    like( $mine->{message}, qr/\Q$id\E/, 'and the attempt' );
    is( $mine->{type}, 'service-degraded',           'as a service notice' );
    is( $mine->{url},  '/manager/payments-attempts', 'linking the Payments page' );
    unlike( encode_json( \@say ), qr/\Q$tok\E|access_token/, 'carrying no token' );
    ok( defined get( $n, $id )->{handoff}{notified}, 'the attempt records that the operator was told' );
    Lazysite::Payments::Handoff::run( docroot => $n->{d}, now => $T0 + $DAY + 7200 );
    Lazysite::Payments::Handoff::run( docroot => $n->{d}, now => $T0 + 2 * $DAY );
    is( scalar( () = notices($n) ), 2, 'later runs say nothing more of them' );
    $oom->fail(undef);
    Lazysite::Payments::Handoff::run( docroot => $n->{d}, now => $T0 + 2 * $DAY + 3600 );
    is( get( $n, $id )->{handoff}{state}, 'done', 'and the job still recovers them when Odoo answers' );
};

subtest 'the health lines: each only when it finds something' => sub {
    my $c    = pay_site(%CFG);
    my $rows = Lazysite::Payments::Check::run( $c->{d}, $c->{lz} );
    is( scalar @$rows, 1, 'a healthy site is the one line it was' );

    my ($cls) = Lazysite::Payments::Provider::class_for('stripe');
    Lazysite::Payments::Keys::clear( $c->{lz}, $cls, 'test', 'webhook' );
    $rows = Lazysite::Payments::Check::run( $c->{d}, $c->{lz} );
    my ($w) = grep { $_->{text} =~ /webhook cannot be verified/ } @$rows;
    ok( $w && $w->{level} eq 'FAIL', 'no webhook signing secret for the mode: FAIL' ) or diag explain $rows;
    like( $w->{text}, qr/no test webhook signing secret/, 'naming the mode' ) if $w;
    unlike( encode_json($rows), qr/whsec_/, 'and no secret' );

    my $live = pay_site( %CFG, payments_mode => 'live' );
    open my $fh, '>', "$live->{lz}/lazysite.conf" or die $!;
    print {$fh} "site_name: Shop\nsite_url: http://shop.example.test\nextensions:\n  - extensions/payments.pl\n";
    close $fh;
    $rows = Lazysite::Payments::Check::run( $live->{d}, $live->{lz} );
    my ($h) = grep { $_->{text} =~ /plain http/ } @$rows;
    ok( $h && $h->{level} eq 'FAIL', 'live mode on an http:// site: FAIL' ) or diag explain $rows;
    open $fh, '>', "$live->{lz}/lazysite.conf" or die $!;
    print {$fh} "site_name: Shop\nsite_url: https://shop.example.test\nextensions:\n  - extensions/payments.pl\n";
    close $fh;
    ok( !( grep { $_->{text} =~ /plain http/ } @{ Lazysite::Payments::Check::run( $live->{d}, $live->{lz} ) } ), 'over https it says nothing' );

    # no webhook for seven days while attempts are opening
    my $q = pay_site(%CFG);
    my ($a) = Lazysite::Payments::Record::new_attempt( $q->{lz}, provider => 'stripe', mode => 'test', order_ref => 'S-NEW', amount => 500, currency => 'EUR',
        actor => 'visitor:0123456789abcdef' );
    Lazysite::Payments::Record::opened( $q->{lz}, $a->{id}, session => 'cs_test_new', url => 'https://checkout.stripe.com/c/pay/n' );
    $rows = Lazysite::Payments::Check::run( $q->{d}, $q->{lz} );
    my ($nw) = grep { $_->{text} =~ /no payments webhook has been seen in test mode at all/ } @$rows;
    ok( $nw && $nw->{level} eq 'WARN', 'attempts opening and no webhook ever seen: WARN' ) or diag explain $rows;
    Lazysite::Payments::Record::seen_webhook( $q->{lz}, 'test', time - 8 * $DAY );
    ok( ( grep { $_->{text} =~ /for more than seven days/ } @{ Lazysite::Payments::Check::run( $q->{d}, $q->{lz} ) } ), 'one seen eight days ago: WARN' );
    Lazysite::Payments::Record::seen_webhook( $q->{lz}, 'test', time - 3600 );
    is( scalar @{ Lazysite::Payments::Check::run( $q->{d}, $q->{lz} ) }, 1, 'one seen an hour ago: nothing said' );

    # a hand-off failed for more than a day
    my $late = pay_site(%CFG);
    my ($lid) = paid( $late, now => time - 3 * $DAY );
    Lazysite::Payments::Record::seen_webhook( $late->{lz}, 'test', time );
    $rows = Lazysite::Payments::Check::run( $late->{d}, $late->{lz} );
    my ($l) = grep { $_->{text} =~ /taken more than a day ago/ } @$rows;
    ok( $l && $l->{level} eq 'FAIL', 'a payment Odoo has not been told of for a day: FAIL' ) or diag explain $rows;
    like( $l->{text}, qr/\A1 payment taken more than a day ago has not been recorded in Odoo/, 'counting it' ) if $l;
};

subtest 'the page asks for these two actions, and the extension declares it under manage_payments' => sub {
    my $root = repo_root();
    my $desc = decode_json( scalar qx{$^X -I$root/lib $root/extensions/payments.pl --describe} );
    is_deeply( $desc->{owns}{hooks}{panels}, [ { page => 'attempts.md', label => 'Payments', cap => 'manage_payments' } ], 'the page is declared, under manage_payments' );
    my %rows = map { $_->{name} => $_ } @{ $desc->{owns}{hooks}{api_actions} };
    for my $name (qw(payments-list payments-calls)) {
        ok( $rows{$name}, "$name is declared" );
        is_deeply( [ $rows{$name}{gate}, $rows{$name}{cookie_cap}, exists $rows{$name}{mutates} ? 1 : 0, exists $rows{$name}{mcp} ? 1 : 0 ],
            [ ['manage_payments'], 'manage_payments', 0, 0 ], "$name: a read under manage_payments, with no MCP twin" );
    }
    my $page = do { local $/; open my $fh, '<', "$root/extensions/payments/manager/attempts.md" or die "page: $!"; <$fh> };
    like( $page, qr/^auth: manager$/m,         'a manager page' );
    like( $page, qr/action: 'payments-list'/,  'asking for the attempts' );
    like( $page, qr/action: 'payments-calls'/, 'and the calls' );
    for my $want ( 'Attempts by state', 'Hand-off failures', 'Flags', 'Last webhook seen', 'Calls' ) {
        like( $page, qr/<h2>\Q$want\E<\/h2>/, "it has its \"$want\" section" );
    }
    unlike( $page, qr/access_token|<script src=|https?:\/\//, 'it holds no token, no script from elsewhere and no address' );
};

done_testing();

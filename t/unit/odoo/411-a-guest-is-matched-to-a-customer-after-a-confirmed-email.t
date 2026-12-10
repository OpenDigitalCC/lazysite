#!/usr/bin/perl
# SM1480 ruling 372 (items 2, 4 and 6), plan section 7 (steps C1 to C5): A GUEST IS MATCHED TO THE CUSTOMER WHO
# HOLDS THEIR EMAIL ADDRESS, AFTER THE ADDRESS IS CONFIRMED BY A CODE AND THE ORDER PAID.
#
# Lazysite::Odoo::Basket::Confirm (the code) and Lazysite::Odoo::Basket::Match (the action), driven at the
# module with a fixed clock, FakeOomShop as the Odoo and a captured mail (the transport seam
# $Lazysite::Outbox::MAIL_SENDER, the sink t/unit/notify/08 and 09 use). Nothing here reaches an Odoo, a mail
# server or a network.
#
#   * the code: six digits, fifteen minutes, three tries, one mail per address in ten minutes
#   * the address is kept in the record, mode 0600, and wiped when the code is checked or the record ends
#   * no match before payment: nothing is mailed and nothing is asked of Odoo
#   * a code for another visitor's record does nothing
#   * matched, none and ambiguous each answer one plain sentence; matched drops the copy; none and ambiguous
#     change nothing in Odoo; ambiguous is a WARN line staff can read, without the address
#   * no answer and no log line names a partner or holds the address, the code or the token
#   * service-only (the binding ran as the connection login) is said as unavailable and the match can be asked again
#   * a second match after matched is done and asks Odoo nothing; an order Odoo cancelled is never matched
#
# Sabotage: make Confirm::check accept any code (the three-tries and wrong-code subtests go red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../../extensions/odoo/lib";
use lib "$FindBin::Bin/../../../extensions/payments/lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper                      qw(site_tempdir);
use OdooTest                        qw(quiet);
use FakeOomShop                     ();
use Lazysite::Outbox                ();
use Lazysite::Odoo::Basket::Store   ();
use Lazysite::Odoo::Basket::Lines   ();
use Lazysite::Odoo::Basket::Move    ();
use Lazysite::Odoo::Basket::Copy    ();
use Lazysite::Odoo::Basket::Confirm ();
use Lazysite::Odoo::Basket::Match   ();
use Lazysite::Odoo::Basket::Prune   ();

my $S       = 'Lazysite::Odoo::Basket::Store';
my $M       = 'Lazysite::Odoo::Basket::Match';
my $NOW     = 1_800_000_000;
my $docroot = site_tempdir();
my $lz      = "$docroot/lazysite";
mkdir $lz;

my $fake = FakeOomShop->new;
$fake->add_variant( 12, name => 'Rice', price => '3.20', stock => 10, uom => 'kg' );
$fake->install;
my %BIND = ( create => 'b-create', read => 'b-read', set => 'b-set', payable => 'b-pay', match => 'b-match' );
my %FORM = ( name => 'A. Customer', email => 'a@example.org', street => '1 High St', city => 'Leeds', zip => 'LS1 1AA', country => 'GB' );

# the mail sink: every message the code's mail would have sent
my @MAIL;
my $BROKEN = 0;
$Lazysite::Outbox::MAIL_SENDER = sub {
    my ( $dr, $msg ) = @_;
    die "connection refused for $msg->{to}\n" if $BROKEN;
    push @MAIL, { %$msg };
    return 1;
};

my $LOG = '';
sub rec_of { my ($k) = @_; my ($r) = $S->can('peek')->( $lz, $S->can('id_for')->($k) ); return $r }
sub file_of { my ($k) = @_; my $f = "$lz/odoo/basket/" . $S->can('id_for')->($k) . '.json'; open my $fh, '<', $f or die "$f: $!"; local $/; return scalar <$fh> }

# a guest with a quotation; paid when asked
sub guest {
    my ( $k, %o ) = @_;
    my %form = ( %FORM, ( defined $o{email} ? ( email => $o{email} ) : () ) );
    Lazysite::Odoo::Basket::Lines::change( $lz, key => $k, op => 'add', variant => 12, quantity => '2', now => $NOW );
    my $a = Lazysite::Odoo::Basket::Move::contact( $lz, docroot => $docroot, key => $k, contact => \%form, bindings => \%BIND, now => $NOW );
    die 'no quotation: ' . encode_json($a) unless $a->{ok} && $a->{basket}{state} eq 'quotation';
    my $name = $a->{basket}{order};
    if ( $o{paid} ) { $fake->pay($name); Lazysite::Odoo::Basket::Copy::order_event( $lz, $name, 'paid' ) }
    return $name;
}

sub act {
    my ( $k, %o ) = @_;
    my ( $log, $a ) = quiet( sub { $M->can('action')->( $lz, docroot => $docroot, key => $k, bindings => \%BIND, ctx => {}, now => $NOW, %o ) } );
    $LOG .= $log;
    return $a;
}
sub last_code { my ($m) = reverse @MAIL; return undef unless $m; my ($c) = $m->{text} =~ /code is (\d{6})\./; return $c }

my $KA = 'guest-a-' . ( 'a' x 30 );

subtest 'the address is kept in the record, mode 0600, and the rest of the contact is not' => sub {
    my $name = guest( $KA, email => 'Ann@Example.org' );
    my $r    = rec_of($KA);
    is( $r->{email}, 'Ann@Example.org', 'the address is held' );
    is( $r->{contact}, undef, 'the rest of the contact is Odoo\'s' );
    my $id = $S->can('id_for')->($KA);
    is( sprintf( '%04o', ( stat "$lz/odoo/basket/$id.json" )[2] & 07777 ), '0600', 'the file is 0600' );
    ok( !defined $r->{paid}, 'not paid' );
    $fake->customers( 'ann@example.org' => 1 );
    $S->can('remove')->( $lz, $id );
};

subtest 'no match before payment: nothing is mailed and Odoo is not asked' => sub {
    my $k = 'guest-pre-' . ( 'b' x 30 );
    guest( $k, email => 'pre@example.org' );
    @MAIL = ();
    $fake->reset_calls;
    for my $o ( {}, { code => '123456' } ) {
        my $a = act( $k, %$o );
        ok( !$a->{ok}, 'refused' ) or diag explain $a;
        is( $a->{kind}, 'invalid', 'as not valid' );
        ok( !$a->{match}, 'and no step is offered' );
    }
    is( scalar @MAIL, 0, 'no mail' );
    is( scalar $fake->calls_for('match'), 0, 'no call to Odoo' );
    my $g = Lazysite::Odoo::Basket::Copy::view( $lz, docroot => $docroot, key => $k, bindings => \%BIND, now => $NOW );
    ok( !$g->{match}, 'the read offers none' );
    # a basket that was cancelled ends unpaid: its address goes and no match is ever offered
    my $name = rec_of($k)->{order};
    $fake->cancel($name);
    my $g2 = Lazysite::Odoo::Basket::Copy::view( $lz, docroot => $docroot, key => $k, bindings => \%BIND, now => $NOW + 2000 );
    ok( $g2->{ended}, 'a cancelled order ends the record' );
    is( rec_of($k)->{email}, undef, 'and the address is wiped at the record\'s end' );
    is( rec_of($k)->{match_token}, undef, 'with no token kept for a match' );
    ok( !act($k)->{ok}, 'a match on it is refused' );
    is( scalar @MAIL, 0, 'and nothing was mailed' );
};

subtest 'a paid order is offered the match; a code is mailed once, six digits, kept as a hash' => sub {
    my $name = guest( $KA, email => 'ann@example.org', paid => 1 );
    my $r    = rec_of($KA);
    is( $r->{state}, 'ended', 'ended by payment' );
    ok( $r->{paid}, 'paid' );
    is( $r->{email}, 'ann@example.org', 'the address is held' );
    is( $r->{token}, undef, 'the access token is forgotten as before' );
    ok( defined $r->{match_token}, 'and held, for the match only, under its own name' );
    my $g = Lazysite::Odoo::Basket::Copy::view( $lz, docroot => $docroot, key => $KA, bindings => \%BIND, now => $NOW );
    is_deeply( $g->{match}, { step => 'send' }, 'the read offers a code' );
    unlike( encode_json($g), qr/ann\@example|\Q$r->{match_token}\E/, 'and says neither the address nor the token' );
    @MAIL = ();
    my $a = act($KA);
    ok( $a->{ok}, 'a code was asked for' ) or diag explain $a;
    is( $a->{match}{step}, 'code', 'the step is to type it' );
    is( scalar @MAIL, 1, 'one mail' );
    is( $MAIL[0]{to}, 'ann@example.org', 'to the address the guest gave' );
    my $code = last_code();
    like( $code, qr/\A[0-9]{6}\z/, 'six digits' );
    my $c = rec_of($KA)->{confirm};
    is( $c->{exp}, $NOW + 900, 'fifteen minutes' );
    is( $c->{tries}, 0, 'no tries yet' );
    unlike( file_of($KA), qr/\Q$code\E/, 'the record holds a hash of the code and never the code' );
    unlike( encode_json($a), qr/\Q$code\E|ann\@example/, 'the answer holds neither the code nor the address' );
};

subtest 'one mail per address in ten minutes, by address and not by visitor' => sub {
    @MAIL = ();
    my $a = act( $KA, now => $NOW + 599 );
    ok( !$a->{ok}, 'a second mail within ten minutes is refused' );
    is( $a->{kind}, 'rate', 'as a rate' );
    is( scalar @MAIL, 0, 'and none went' );
    my $k2 = 'guest-two-' . ( 'c' x 30 );
    guest( $k2, email => 'ANN@example.org', paid => 1 );
    $a = act( $k2, now => $NOW + 100 );
    is( $a->{kind}, 'rate', 'another visitor with the same address, in another case, is held by the same bound' );
    is( scalar @MAIL, 0, 'no mail' );
    $a = act( $KA, now => $NOW + 601 );
    ok( $a->{ok}, 'after ten minutes a mail goes' ) or diag explain $a;
    is( scalar @MAIL, 1, 'one' );
    is( rec_of($KA)->{confirm}{exp}, $NOW + 601 + 900, 'with its own fifteen minutes' );
    my $dir = "$lz/odoo/basket/mail";
    my @f   = glob "$dir/*";
    ok( @f, 'the bound is a file named by a hash' );
    unlike( join( ' ', @f ), qr/ann|example/i, 'never by the address' );
    is( sprintf( '%04o', ( stat $f[0] )[2] & 07777 ), '0600', 'mode 0600' );
    $S->can('remove')->( $lz, $S->can('id_for')->($k2) );
};

subtest 'three wrong codes end the attempt' => sub {
    my $good = last_code();
    my $bad  = $good eq '000000' ? '111111' : '000000';
    my $now  = $NOW + 700;
    my $a    = act( $KA, code => $bad, now => $now );
    ok( !$a->{ok}, 'a wrong code is refused' );
    is( $a->{match}{left}, 2, 'two tries are left' );
    $a = act( $KA, code => $bad, now => $now );
    is( $a->{match}{left}, 1, 'one' );
    $a = act( $KA, code => $bad, now => $now );
    ok( !$a->{ok}, 'the third is refused' );
    like( $a->{error}, qr/third try/, 'and says it was the last' );
    is( rec_of($KA)->{confirm}, undef, 'no code is live' );
    $a = act( $KA, code => $good, now => $now );
    ok( !$a->{ok}, 'the right code no longer works' );
    ok( !rec_of($KA)->{email_confirmed}, 'the address is not confirmed' );
    is( scalar $fake->calls_for('match'), 0, 'and Odoo was not asked' );
    $a = act( $KA, code => 'abc', now => $now );
    is( $a->{kind}, 'invalid', 'a code that is not six digits is refused' );
};

subtest 'a code lasts fifteen minutes' => sub {
    @MAIL = ();
    my $t0 = $NOW + 5000;
    my $a  = act( $KA, now => $t0 );
    ok( $a->{ok}, 'a new code' ) or diag explain $a;
    my $code = last_code();
    $a = act( $KA, code => $code, now => $t0 + 900 );
    ok( !$a->{ok}, 'at fifteen minutes it has run out' );
    like( $a->{error}, qr/run out/, 'and says so' );
    is( rec_of($KA)->{confirm}, undef, 'and is gone' );
    ok( !rec_of($KA)->{email_confirmed}, 'unconfirmed' );
    # one second short of it
    my $t1 = $t0 + 5000;
    act( $KA, now => $t1 );
    my $c2 = last_code();
    $a = act( $KA, code => $c2, now => $t1 + 899 );
    ok( $a->{ok}, 'one second before it ends, the code is good' ) or diag explain $a;
    $fake->customers( 'ann@example.org' => 0 );
    $S->can('remove')->( $lz, $S->can('id_for')->($KA) );
};

subtest 'a code for another visitor\'s record does nothing' => sub {
    my $ka = 'guest-x-' . ( 'd' x 30 );
    my $kb = 'guest-y-' . ( 'e' x 30 );
    guest( $ka, email => 'xa@example.org', paid => 1 );
    guest( $kb, email => 'yb@example.org', paid => 1 );
    @MAIL = ();
    $fake->reset_calls;
    act( $ka, now => $NOW + 100 );
    my $code_a = last_code();
    act( $kb, now => $NOW + 100 );
    my $code_b = last_code();
    my $try = $code_a eq $code_b ? '999999' : $code_a;
    $try = '999998' if $try eq $code_b;
    my $a = act( $kb, code => $try, now => $NOW + 110 );
    ok( !$a->{ok}, 'the other visitor\'s code is refused' );
    ok( !rec_of($kb)->{email_confirmed}, 'and confirms nothing' );
    is( rec_of($kb)->{confirm}{tries}, 1, 'it spent a try of its own record' );
    is( rec_of($ka)->{confirm}{tries}, 0, 'and none of the other\'s' );
    is( scalar $fake->calls_for('match'), 0, 'no call to Odoo' );
    $S->can('remove')->( $lz, $S->can('id_for')->($_) ) for $ka, $kb;
};

subtest 'matched, none and ambiguous: one plain sentence each, naming no one' => sub {
    my %want = ( matched => 1, none => 0, ambiguous => 2 );
    my %say;
    my $i = 0;
    for my $o (qw(matched none ambiguous)) {
        $i++;
        my $email = "case$i\@example.org";
        $fake->customers( $email => $want{$o} );
        $fake->guests_left( $email => 2 );
        my $k    = "guest-$o-" . ( 'f' x 30 );
        my $name = guest( $k, email => $email, paid => 1 );
        @MAIL = ();
        $fake->reset_calls;
        my $t = $NOW + 10_000 * $i;
        act( $k, now => $t );
        my $code = last_code();
        is( scalar $fake->calls_for('match'), 0, "$o: the code is mailed first, and Odoo is not asked yet" );
        my $a = act( $k, code => $code, now => $t + 5 );
        ok( $a->{ok}, "$o: answered" ) or diag explain $a;
        is( $a->{match}{outcome}, $o, "$o: the outcome" );
        $say{$o} = $a->{match}{message};
        my ($call) = $fake->calls_for('match');
        is( $call->{engine}{order}, $fake->order($name)->{id}, "$o: the engine gave the order's integer id" );
        is( $call->{engine}{access_token}, $fake->order($name)->{token}, "$o: and the token" );
        is_deeply( $call->{input}, {}, "$o: and nothing of the browser's" );
        my $r = rec_of($k);
        is( $r->{match_outcome}, $o, "$o: the record says what was answered" );
        is( $r->{email}, undef, "$o: the address is wiped when the code is checked" );
        is( $r->{match_token}, undef, "$o: and the token is done with" );
        is( $r->{copy}, undef, "$o: the copy is dropped" );
        is( $r->{matched}, ( $o eq 'matched' ? 1 : undef ), "$o: matched is set only for a match" );
        unlike( file_of($k), qr/\Q$email\E/, "$o: the address is in no file" );
        my $json = encode_json($a);
        my $pid = 7000 + $fake->order($name)->{id};
        unlike( $json, qr/\Q$email\E|\Q$code\E|\b$pid\b|\Q$fake->{orders}{$name}{token}\E|partner/i, "$o: the answer names no customer, id, address or token" );
        is( $fake->order($name)->{owner}, ( $o eq 'matched' ? 'customer' : 'guest' ), "$o: only a match writes the order" );
        my $g = Lazysite::Odoo::Basket::Copy::view( $lz, docroot => $docroot, key => $k, bindings => \%BIND, now => $t + 6 );
        is( $g->{match}{step}, 'done', "$o: a read says it is done" );
        is( $g->{match}{message}, $say{$o}, "$o: with the same sentence" );
    }
    is( scalar( keys %{ { map { $_ => 1 } values %say } } ), 3, 'three different sentences' );
    like( $LOG, qr/more than one customer and stays a guest/, 'ambiguous is a line staff can read' );
    like( $LOG, qr/order=S\d{5}/, 'naming the order' );
    unlike( $LOG, qr/\@example|partner/, 'and never the address or a partner' );
};

subtest 'service-only is said as unavailable, and the match can be asked again' => sub {
    my $k     = 'guest-svc-' . ( 'g' x 30 );
    my $email = 'svc@example.org';
    $fake->customers( $email => 1 );
    my $name = guest( $k, email => $email, paid => 1 );
    my $t    = $NOW + 90_000;
    act( $k, now => $t );
    my $code = last_code();
    $fake->match_login('connection');
    my $a = act( $k, code => $code, now => $t + 5 );
    ok( !$a->{ok}, 'refused' );
    is( $a->{kind}, 'unavailable', 'as unavailable' );
    like( $a->{error}, qr/not available just now/, 'and says the match is unavailable' );
    my $r = rec_of($k);
    ok( $r->{email_confirmed}, 'the address stays confirmed' );
    is( $r->{email}, undef, 'and is wiped' );
    ok( defined $r->{match_token}, 'the token is kept for the retry' );
    my $g = Lazysite::Odoo::Basket::Copy::view( $lz, docroot => $docroot, key => $k, bindings => \%BIND, now => $t + 6 );
    is( $g->{match}{step}, 'retry', 'a read offers to ask again' );
    $fake->match_login('service');
    @MAIL = ();
    $a = act( $k, now => $t + 60 );
    ok( $a->{ok}, 'asked again with no code' ) or diag explain $a;
    is( $a->{match}{outcome}, 'matched', 'matched' );
    is( scalar @MAIL, 0, 'and no mail went' );
    unlike( $LOG, qr/\Q$email\E/, 'no log line holds the address' );
};

subtest 'a second match after matched is done and asks Odoo nothing' => sub {
    my $k = 'guest-svc-' . ( 'g' x 30 );
    $fake->reset_calls;
    @MAIL = ();
    my $a = act( $k, now => $NOW + 99_000 );
    ok( $a->{ok}, 'ok' );
    is( $a->{match}{outcome}, 'matched', 'the same answer' );
    is( scalar $fake->calls_for('match'), 0, 'no call' );
    is( scalar @MAIL, 0, 'no mail' );
    # Odoo saying not-a-guest (it moved the order itself) is done too
    my $k2    = 'guest-ng-' . ( 'h' x 30 );
    my $email = 'ng@example.org';
    $fake->customers( $email => 1 );
    my $name = guest( $k2, email => $email, paid => 1 );
    act( $k2, now => $NOW + 100_000 );
    my $code = last_code();
    $fake->order($name)->{owner} = 'customer';
    $a = act( $k2, code => $code, now => $NOW + 100_005 );
    ok( $a->{ok}, 'not-a-guest from Odoo is treated as already done' ) or diag explain $a;
    is( rec_of($k2)->{matched}, 1, 'and recorded' );
};

subtest 'a mail that cannot go leaves no code and does not spend the bound' => sub {
    my $k = 'guest-mail-' . ( 'i' x 30 );
    guest( $k, email => 'mail@example.org', paid => 1 );
    my $t = $NOW + 200_000;
    $BROKEN = 1;
    my $a = act( $k, now => $t );
    $BROKEN = 0;
    ok( !$a->{ok}, 'refused' );
    is( $a->{kind}, 'unavailable', 'as unavailable' );
    is( rec_of($k)->{confirm}, undef, 'no code is live' );
    unlike( $LOG, qr/mail\@example|refused for/, 'and the log holds neither the address nor the transport\'s words' );
    @MAIL = ();
    $a = act( $k, now => $t + 1 );
    ok( $a->{ok}, 'a retry at once is not held by the bound' ) or diag explain $a;
    is( scalar @MAIL, 1, 'one mail' );
};

subtest 'an address that is not exactly one is never mailed' => sub {
    my $k = 'guest-bad-' . ( 'j' x 30 );
    guest( $k, email => 'ok@example.org', paid => 1 );
    $S->can('update')->( $lz, $S->can('id_for')->($k), sub { $_[0]{email} = 'a@example.org,b@example.org'; 1 } );
    @MAIL = ();
    my $a = act( $k, now => $NOW + 300_000 );
    ok( !$a->{ok}, 'refused' );
    is( scalar @MAIL, 0, 'nothing mailed' );
};

subtest 'an order Odoo cancelled is never matched' => sub {
    my $k = 'guest-can-' . ( 'k' x 30 );
    my $name = guest( $k, email => 'can@example.org', paid => 1 );
    $fake->customers( 'can@example.org' => 1 );
    my $t = $NOW + 400_000;
    act( $k, now => $t );
    my $code = last_code();
    $fake->order($name)->{state} = 'cancelled';
    $fake->reset_calls;
    my $a = act( $k, code => $code, now => $t + 5 );
    ok( !$a->{ok}, 'refused' );
    is( $a->{kind}, 'unavailable', 'as unavailable' );
    ok( !rec_of($k)->{match_outcome}, 'and not matched' );
};

subtest 'a record with no order id is skipped and the log says so' => sub {
    my $k = 'guest-old-' . ( 'l' x 30 );
    my $name = guest( $k, email => 'old@example.org', paid => 1 );
    $S->can('update')->( $lz, $S->can('id_for')->($k), sub { $_[0]{order_id} = undef; 1 } );
    my $t = $NOW + 500_000;
    act( $k, now => $t );
    my $code = last_code();
    $fake->reset_calls;
    my $before = length $LOG;
    my $a = act( $k, code => $code, now => $t + 5 );
    ok( !$a->{ok}, 'refused' );
    is( scalar $fake->calls_for('match'), 0, 'Odoo was not asked' );
    like( substr( $LOG, $before ), qr/case=no-order-id/, 'the log names the case' );
};

subtest 'the address goes when the record ends, by the prune' => sub {
    my $k = 'guest-prune-' . ( 'm' x 30 );
    guest( $k, email => 'prune@example.org', paid => 1 );
    my $id = $S->can('id_for')->($k);
    ok( -e "$lz/odoo/basket/$id.json", 'the record is there' );
    my $n = Lazysite::Odoo::Basket::Prune::run_if_due( $lz, now => time + 2 * 86400 );
    ok( $n && $n->{ended} >= 1, 'the prune removed the ended record' ) or diag explain $n;
    ok( !-e "$lz/odoo/basket/$id.json", 'with the address in it' );
    my @m = glob "$lz/odoo/basket/mail/*";
    is( scalar @m, 0, 'and the per-address bounds a day old' );
};

subtest 'no log line of all of the above holds an address, a code or a token' => sub {
    unlike( $LOG, qr/[A-Za-z0-9._-]+\@example\.org/, 'no address' );
    unlike( $LOG, qr/tok-S\d+-secret/, 'no token' );
    unlike( $LOG, qr/code is \d{6}/, 'no code' );
};

done_testing;

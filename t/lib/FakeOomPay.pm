package FakeOomPay;

# SM1158 S5/S6: THE STAND-IN FOR OOM'S pay.* OPERATIONS, answering as OOM's spec
# pay-48 says (OOM docs/specs/pay-48.md, read-only), and in the
# shape Lazysite::Odoo::call answers - so the extension's own reading of an answer
# (Lazysite::Payments::Oom) is what a test exercises. Nothing here reaches an Odoo
# or a network; it is installed as $Lazysite::Payments::Oom::CALLER.
#
#   pay.payable  order + access_token (or, with none, the visitor's basket):
#                  a wrong token or no such order -> refused / not-found (the same
#                  answer, so a token cannot probe which orders exist); otherwise a
#                  report { payable, refusal (not-found cancelled already-paid
#                  expired nothing-to-pay not-a-quotation), amount (decimal string),
#                  currency, partner_name, version (v1: and a SHA-256) }
#   pay.choices  as OOM answers it (commit 8bf607d):
#                  journals      { id, name, type }
#                  method_lines  { id, name, journal_id, payment_provider_id }  (that name only; the
#                                provider id is null for a line with none)
#                  providers     { id, name, code, state, journal_id } when `providers_readable`,
#                                else null with `providers_reason` (the service login, Sales User
#                                plus Billing, cannot read payment.provider on 18.0)
#   pay.settle   (role `record`; boom 0.51, pay pack 1.1.0) amount, fee and net decimal strings; paid_at
#                  ISO 8601 UTC; livemode a JSON boolean; any other form is refused `usage`, naming the field.
#                provider provider_id order version amount currency payment_intent
#                  postings (journal_id, payment_method_line_id) access_token ... every one
#                  required, none defaulted (a missing one is refused `usage`);
#                  the service credential alone: service(0) refuses no-service-credential,
#                  pay_settle(0) refuses not-permitted naming pay_settle;
#                  idempotent on (provider, payment_intent), whatever the token: the same ->
#                  answered `recorded` again (created 0), changing nothing; a different amount,
#                  currency or order for it -> refused / conflict; then the token: a wrong token,
#                  another order's, none held and a missing order all -> refused / not-found; the
#                  version recomputed -> refused / changed; the amount or currency not the order's
#                  -> refused / amount-mismatch; an order not payable -> its S-1 reason.
#                  lose_answer(N [, wrote]) answers N calls as an apply whose answer never came
#                  (apply-incomplete, one change unknown), the write made when `wrote` (default)
#
# THE VERSION is v1: and the hex SHA-256 of a canonical JSON document of the order's
# amounts and its lines (keys sorted): changing a line, a price, a quantity or a tax
# changes it, and changing nothing does not.
use strict;
use warnings;
use JSON::PP    ();
use Digest::SHA qw(sha256_hex);

sub new {
    my ( $class, %o ) = @_;
    return bless { orders => {}, tx => [], calls => [], fail => undef, providers_readable => 1,
        provider => { readable => 1, stripe => 1, state => 'test', journal => 6, line => 11, card => 1 }, %o }, $class;
}

# provider( key => value ) sets what the stand-in's Odoo holds of the provider: readable, stripe,
# state (test | enabled | disabled), journal, line (its one inbound method line), card.
sub provider { my ( $self, %o ) = @_; @{ $self->{provider} }{ keys %o } = values %o; return $self }

# post_process( $payment_intent ) is Odoo's cron posting the payment: post_processed turns true.
sub post_process {
    my ( $self, $pi ) = @_;
    $_->{post_processed} = 1 for grep { $_->{payment_intent} eq $pi } @{ $self->{tx} };
    return $self;
}

# add_order( 'S00042', token => 'tok', amount => '19.99', currency => 'EUR', state => 'draft'
#   [, visitor => key, lines => [...], validity => 'ok'|'expired', paid => 0|1 ] )
sub add_order {
    my ( $self, $name, %o ) = @_;
    $self->{orders}{$name} = { name => $name, id => 9000 + ++$self->{seq}, token => 'tok-' . $name, amount => '19.99', currency => 'EUR', state => 'draft', paid => 0,
        partner_name => 'A. Customer', lines => [ { id => 1, product => 7, qty => 1, price => '19.99', tax => [1] } ], %o };
    return $self->{orders}{$name};
}

# The order with this integer id (shop.confirm takes the id; pay.settle, pay.payable and shop.confirm_paid the name).
sub order_by_id { my ( $self, $id ) = @_; my ($o) = grep { $_->{id} == $id } values %{ $self->{orders} }; return $o }

sub order { return $_[0]{orders}{ $_[1] } }

sub version_of {
    my ( $self, $o ) = @_;
    my $doc = { currency => $o->{currency}, total => $o->{amount}, lines => [ map { { %$_ } } sort { $a->{id} <=> $b->{id} } @{ $o->{lines} } ] };
    return 'v1:' . sha256_hex( JSON::PP->new->canonical->encode($doc) );
}

# $fake->fail( { ok => 0, kind => 'transport-failure' } ) answers that for every call until fail(undef).
sub fail { $_[0]{fail} = $_[1]; return $_[0] }

# $fake->hold_until($path): the hand-off's call (role `record`) waits until that file exists, so a test can show an
# answer was sent while Odoo was still being asked. Bounded: 20 seconds, then it goes on. hold_until(undef) lets calls through.
sub hold_until { $_[0]{hold} = $_[1]; return $_[0] }
sub calls      { return @{ $_[0]{calls} } }
sub tx         { return @{ $_[0]{tx} } }
sub calls_of { my ( $self, $role ) = @_; return grep { $_->{role} eq $role } @{ $self->{calls} } }

sub caller_sub {
    my ($self) = @_;
    return sub {
        my ( $role, $input, $engine, $ctx ) = @_;
        push @{ $self->{calls} }, { role => $role, input => $input, engine => $engine, ctx => $ctx };
        if ( defined $self->{hold} && $role eq 'record' ) {
            for ( 1 .. 400 ) { last if -e $self->{hold}; select( undef, undef, undef, 0.05 ) }
        }
        return $self->{fail} if ref $self->{fail} eq 'HASH';
        return $self->${\ ( $role eq q(link) ? q(link_role) : $role )}( $input, $engine, $ctx );
    };
}

# A refusal's own code, with the field it names, as OOM answers a malformed call.
sub _usage { my ($field) = @_; return { ok => 0, kind => 'refused', code => 'usage', error => "usage: $field", field => $field } }

# What JSON would write as a string: a value that was ever a number is not one.
sub _is_string { my ($v) = @_; return JSON::PP->new->encode( [$v] ) =~ /\A\["/ ? 1 : 0 }

sub _refused {
    my ( $code, %x ) = @_;
    return { ok => 0, kind => 'refused', code => $code, error => 'the call was refused before it was answered', %x };
}

# What Lazysite::Odoo gives for a recorded payment: the custom change's `returned` (README, pay.record).
sub _recorded {
    my ( $self, $tx, $created ) = @_;
    my $ret = { outcome => 'recorded', created => $created, transaction => $tx->{id}, state => 'done', provider_reference => $tx->{payment_intent},
        post_processed => ( $tx->{post_processed} ? JSON::PP::true() : JSON::PP::false() ) };
    return { ok => 1, applied => 1, ( $created ? () : ( repeat => 1 ) ), plan => "p$tx->{id}", recorded => { transaction => $tx->{id} },
        result => { total => 1, counts => { custom => 1 }, changes => [ { seq => 1, bucket => 'custom', outcome => 'done', returned => $ret } ] } };
}

sub _find {
    my ( $self, $input, $ctx ) = @_;
    my $name = $input->{order};
    if ( !defined $name ) {    # the visitor's basket
        my ($o) = grep { defined $_->{visitor} && defined $ctx->{visitor_key} && $_->{visitor} eq $ctx->{visitor_key} } values %{ $self->{orders} };
        return $o;
    }
    my $o = $self->{orders}{$name} or return undef;
    return undef unless defined $input->{access_token} && $input->{access_token} eq $o->{token};
    return $o;
}

sub _reason {
    my ( $self, $o ) = @_;
    return 'cancelled'       if $o->{state} eq 'cancel';
    return 'not-a-quotation' if $o->{state} !~ /\A(?:draft|sent)\z/;
    return 'already-paid'    if $o->{paid};
    return 'expired'         if ( $o->{validity} // '' ) eq 'expired';
    return 'nothing-to-pay'  if $o->{amount} =~ /\A0+(?:\.0+)?\z/;
    return undef;
}

sub payable {
    my ( $self, $input, $engine, $ctx ) = @_;
    my $o   = $self->_find( $input, $ctx ) or return _refused('not-found');
    my $why = $self->_reason($o);
    my %rep = ( order => $o->{name}, payable => ( defined $why ? JSON::PP::false() : JSON::PP::true() ), state => $o->{state} );
    if ( defined $why ) { $rep{refusal} = $why; return { ok => 1, report => \%rep } }
    @rep{qw(amount currency partner_name version)} = ( $o->{amount}, $o->{currency}, $o->{partner_name}, $self->version_of($o) );
# boom 0.54: the basket path (no order named) adds the found order's token. Off unless the stand-in
# is made with basket_token => 1 (the order's own token) or => any other value, sent as given.
    $rep{access_token} = ( $self->{basket_token} eq '1' ? $o->{token} : $self->{basket_token} ) if !defined $input->{order} && defined $self->{basket_token};
    return { ok => 1, report => \%rep };
}

sub choices {
    my ($self) = @_;
    my %rep = (
        journals => [ { id => 6, name => 'Stripe', type => 'bank' }, { id => 7, name => 'Bank', type => 'bank' } ],
        method_lines => [
            { id => 11, name => 'Stripe', journal_id => 6, payment_provider_id => 3 },
            { id => 12, name => 'Manual', journal_id => 7, payment_provider_id => undef },
        ] );
    if ( $self->{providers_readable} ) {
        $rep{providers} = [ { id => 3, name => 'Stripe', code => 'stripe', state => 'test', journal_id => 6 } ];
    }
    else {
        @rep{qw(providers providers_reason)} = ( undef, 'You are not allowed to access \'Payment Provider\' (payment.provider) records.' );
    }
    return { ok => 1, report => \%rep };
}

# ---- pay.link (boom 0.62, pay pack 1.3.0), role `link` --------------------------------------------------------
# Answers the url as the README builds it, in the custom change's `returned` (the secret fields come back to the
# requester): https://<domain><path>?order=<name>&access_token=<token>, values percent-encoded. An order with no
# token is given one; one that holds it is answered the same. Refusals follow the payable reasons. Knobs:
# website_domain(undef) is `no-domain`, link_login('connection') is `service-only`.
sub website_domain { $_[0]{domain} = $_[1]; $_[0]{domain_set} = 1; return $_[0] }
sub link_login     { $_[0]{link_login} = $_[1]; return $_[0] }

sub link_role {
    my ( $self, $input, $e, $ctx ) = @_;
    return _usage('order') unless defined $input->{order} && !ref $input->{order};
    return _usage('path') unless defined $input->{path} && $input->{path} =~ m{\A/[^?#\s]*\z};
    return _refused('service-only') if ( $self->{link_login} // 'service' ) ne 'service';
    my $domain = $self->{domain_set} ? $self->{domain} : 'shop.example.test';
    return _refused('no-domain') unless defined $domain && length $domain;
    my $o = $self->{orders}{ $input->{order} } or return _refused('not-found');
    my $why = $self->_reason($o);
    return _refused($why) if defined $why;
    $o->{token} //= 'tok-' . $o->{name};
    my $enc = sub { my $s = shift; $s =~ s/([^A-Za-z0-9._~-])/sprintf '%%%02X', ord $1/ge; $s };
    my $url = "https://$domain$input->{path}?order=" . $enc->( $o->{name} ) . '&access_token=' . $enc->( $o->{token} );
    return { ok => 1, applied => 1, plan => "l$o->{id}", result => { total => 1, counts => { custom => 1 },
            changes => [ { seq => 1, bucket => 'link', outcome => 'done', returned => { order => $o->{name}, url => $url, access_token => $o->{token} } } ] } };
}

my @REQUIRED = qw(provider provider_id order version amount currency payment_intent postings access_token);

# service( 0 ) takes the service credential away; pay_settle( 0 ) is `pay_settle = off`;
# lose_answer( N ) makes the next N record calls do their write and then answer as an apply whose
# answer never came: not ok, kind apply-incomplete, one change unknown.
sub service     { $_[0]{service}    = $_[1]; return $_[0] }
sub pay_settle  { $_[0]{pay_settle} = $_[1]; return $_[0] }
sub lose_answer { $_[0]{lose} = $_[1]; $_[0]{lose_write} = $_[2] // 1; return $_[0] }

# The one operation, role `record` (the extension's name for the hand-off), is pay.settle (boom 0.51): pay.record's
# parameters plus the order's `access_token`, the service credential alone. The refusals come in the order the
# release note gives them.
sub record {
    my ( $self, $input, $e, $ctx ) = @_;
    for my $f (@REQUIRED) {
        return _usage($f) unless defined $e->{$f} && ( ref $e->{$f} || length $e->{$f} );
    }
    return _usage('access_token') if ref $e->{access_token};
    return _refused('no-service-credential') unless $self->{service} // 1;
    return _refused( 'not-permitted', message => 'pay.settle is switched off on this instance: pay_settle = off' ) unless $self->{pay_settle} // 1;
    if ( $self->{lose} && $self->{lose}-- > 0 ) {
        my $r = ( $self->{lose_write} // 1 ) ? $self->_settle($e) : { ok => 1 };
        return { ok => 0, applied => 0, kind => 'apply-incomplete', unknown => 1, error => 'a change was sent and no answer came' } if $r->{ok};
        return $r;
    }
    return $self->_settle($e);
}

sub _settle {
    my ( $self, $e ) = @_;
    for my $k (qw(journal_id payment_method_line_id)) {
        return _usage("postings.$k") unless ref $e->{postings} eq 'HASH' && defined $e->{postings}{$k};
    }
    for my $f (qw(amount fee net)) {    # decimal STRINGS, never JSON numbers
        return _usage($f) if defined $e->{$f} && ( ref $e->{$f} || !_is_string( $e->{$f} ) || $e->{$f} !~ /\A-?[0-9]+(?:\.[0-9]+)?\z/ );
    }
    return _usage('paid_at') if defined $e->{paid_at} && ( ref $e->{paid_at} || $e->{paid_at} !~ /\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z/ );
    return _usage('livemode') if defined $e->{livemode} && !( ref $e->{livemode} && JSON::PP::is_bool( $e->{livemode} ) );

    # idempotency first, whatever the token, the version or the order's state now
    my ($have) = grep { $_->{provider} eq $e->{provider} && $_->{payment_intent} eq $e->{payment_intent} } @{ $self->{tx} };
    if ($have) {
        return _refused('conflict') if $have->{amount} ne $e->{amount} || $have->{currency} ne $e->{currency} || $have->{order} ne $e->{order};
        return $self->_recorded( $have, 0 );
    }

# a wrong token, an order holding no token, another order's token and a missing order all give one answer
    my $o = $self->{orders}{ $e->{order} };
    return _refused('not-found') unless $o && defined $o->{token} && $o->{token} eq $e->{access_token};
    my $pv = $self->{provider};
    return _refused('not-permitted') unless $pv->{readable};
    return _refused('no-provider')   unless $pv->{stripe} && $e->{provider_id} == 3;
    return _refused('changed') if $self->version_of($o) ne $e->{version};
    return _refused('amount-mismatch') if $o->{amount} ne $e->{amount} || uc $o->{currency} ne uc $e->{currency};
    if ( my $why = $self->_reason($o) ) { return _refused($why) }
    return _refused('provider-disabled') if $pv->{state} eq 'disabled';
    my @bad = (
        $e->{postings}{journal_id} != $pv->{journal} ? "journal_id: given $e->{postings}{journal_id}, the provider's journal is $pv->{journal}" : (),
        $e->{postings}{payment_method_line_id} != $pv->{line}
        ? "payment_method_line_id: given $e->{postings}{payment_method_line_id}, the provider's method line is $pv->{line}" : () );
    return _refused( 'postings-mismatch', message => join( '; ', @bad ) ) if @bad;
    return _refused('no-payment-method') unless $pv->{card};
    my $id = 100 + @{ $self->{tx} };
    push @{ $self->{tx} }, { id => $id, %$e{qw(provider provider_id order amount currency payment_intent postings)},
        map { defined $e->{$_} ? ( $_ => $e->{$_} ) : () } qw(charge checkout_session balance_transaction fee fee_currency net paid_at livemode) };
    $o->{paid} = 1;
    $o->{state} = 'sale' if $self->{cron_first};    # Odoo's post-processing cron confirms the order as soon as the payment is there
    return $self->_recorded( $self->{tx}[-1], 1 );
}

# ---- shop.confirm_paid (boom 0.63, shop pack 1.11.0), role `confirm` ------------------------------------
#
# The operation the hand-off uses unless `new( confirm_op => 'shop.confirm' )` says the site is on boom 0.62 (the
# test sets $Lazysite::Payments::Oom::CONFIRM_OPERATION to $fake->confirm_op beside the CALLER). It runs as the
# service login for no person. The engine gives `order` (the order NAME), `access_token` and `assign_to` / `notify`
# when the site set them; a `paid` is refused `usage` (it has none). A wrong token or no such order is
# `refused/not-yours` (one answer). A draft or sent order is confirmed once (`confirmed_now` 1); a `sale` order is
# NEVER confirmed again and is read as it stands (`confirmed_now` 0: cron_first(1) makes pay.settle's success
# confirm the order, as Odoo's cron does); a cancelled or done order is `refused/not-a-basket`. A short order is
# `oversold`, confirmed and flagged with one activity: a repeat finds it (`already_flagged` 1, no second one).
# confirm_refuse('not-permitted') answers that refusal code for every call (or no-service-credential).
# `notify` sends mail only when this call confirmed the order. lose_confirm(N) is as for shop.confirm.
#
# ---- shop.confirm with `paid` (boom 0.62, shop pack 1.10.0), role `confirm` ------------------------------
#
# Called as ( 'confirm', \%input, \%engine, \%ctx ) like `record`. The engine gives `order` (the INTEGER id:
# a name is refused `usage`), `access_token`, `paid`, and `assign_to` / `notify` when the site set them.
# The request runs as the visitor login with the guest's token, so it is a person (the access token path);
# `confirm_needs_person(1)` makes it the service login, which has none (`refused/no-person`).
# An order that is not a draft is `refused/not-a-basket` (Odoo's cron got there first: cron_first(1) makes
# pay.settle's success confirm the order). An order with `short` set (variant => quantity short) is OVERSOLD with
# paid: it stays confirmed, the lines are named, and a To Do activity is made unless confirm_flag_refused(1)
# (then `flagged` 0 and `flag_note`). `assign_to_unknown(1)` is an assign_to Odoo refuses (`usage`).
# lose_confirm(N) makes the next N calls do their write and answer as an apply whose answer never came.
sub cron_first          { $_[0]{cron_first}          = $_[1] // 1; return $_[0] }
sub confirm_needs_person { $_[0]{needs_person}        = $_[1] // 1; return $_[0] }
sub confirm_flag_refused { $_[0]{flag_refused}        = $_[1] // 1; return $_[0] }
sub assign_to_unknown   { $_[0]{assign_unknown}      = $_[1] // 1; return $_[0] }
sub lose_confirm        { $_[0]{lose_confirm}        = $_[1] // 1; $_[0]{lose_confirm_wrote} = $_[2] // 0; return $_[0] }
sub no_mail             { $_[0]{no_mail}             = $_[1] // 1; return $_[0] }

# short( 'S90001', 7 => '2' ): the order's lines are short of stock by that much
sub short { my ( $self, $name, %v ) = @_; $self->{orders}{$name}{short} = {%v}; return $self }

sub confirm_op     { return $_[0]{confirm_op} // 'shop.confirm_paid' }
sub confirm_refuse { $_[0]{confirm_refuse} = $_[1]; return $_[0] }

sub confirm_paid {
    my ( $self, $e ) = @_;
    return _refused( $self->{confirm_refuse} ) if defined $self->{confirm_refuse};
    return _usage('order') unless defined $e->{order} && !ref $e->{order} && length $e->{order};
    return _usage('access_token') unless defined $e->{access_token} && length $e->{access_token};
    return _usage('paid') if exists $e->{paid};
    my $o = $self->order( $e->{order} );
    return _refused('not-yours') unless $o && $o->{token} eq $e->{access_token};
    return _refused('not-a-basket') unless $o->{state} =~ /\A(?:draft|sent|sale)\z/;
    return _usage('assign_to') if defined $e->{assign_to} && $self->{assign_unknown};
    my $now = $o->{state} ne 'sale' ? 1 : 0;
    if ( $self->{lose_confirm} && $self->{lose_confirm}-- > 0 ) {
        if ( $self->{lose_confirm_wrote} ) {
            $o->{state} = 'sale';
            $o->{confirms}++ if $now;
            $o->{activity} ||= { assign_to => $e->{assign_to} } if %{ $o->{short} || {} };
        }
        return { ok => 0, applied => 0, kind => 'apply-incomplete', unknown => 1, error => 'a change was sent and no answer came' };
    }
    if ($now) { $o->{state} = 'sale'; $o->{confirms}++ }
    $o->{reads}++;
    my %short = %{ $o->{short} || {} };
    my %ret = ( outcome => ( %short ? 'oversold' : 'confirmed' ), order => $o->{id}, name => $o->{name}, state => $o->{state}, confirmed_now => $now, cancelled => 0,
        fully_reserved => ( %short ? 0 : 1 ), lines => [ map { { variant => $_ + 0, short => $short{$_} } } sort { $a <=> $b } keys %short ] );
    if (%short) {
        if ( $o->{activity} ) { @ret{qw(flagged already_flagged)} = ( 1, 1 ) }
        else {
            $ret{flagged} = $self->{flag_refused} ? 0 : 1;
            $ret{flag_note} = 'the To Do activity could not be made: refused by Odoo' if $self->{flag_refused};
            $o->{activity} = { assign_to => $e->{assign_to} } unless $self->{flag_refused};
        }
    }
    $ret{notified} = $self->{no_mail} ? 0 : 1 if $e->{notify} && $now;
    return { ok => 1, applied => 1, plan => "c$o->{id}", result => { total => 1, counts => { custom => 1 }, changes => [ { seq => 1, bucket => 'confirm', outcome => 'done', returned => \%ret } ] } };
}

sub confirm {
    my ( $self, $input, $e, $ctx ) = @_;
    return $self->confirm_paid($e) if $self->confirm_op eq 'shop.confirm_paid';
    return _usage('order') unless defined $e->{order} && !ref $e->{order} && $e->{order} =~ /\A[1-9][0-9]*\z/;
    return _usage('access_token') unless defined $e->{access_token} && length $e->{access_token};
    return _refused('no-person') if $self->{needs_person};
    my $o = $self->order_by_id( $e->{order} );
    return _refused('not-yours') unless $o && $o->{token} eq $e->{access_token};
    return _refused('not-a-basket') if $o->{state} ne 'draft';
    return _usage('assign_to') if defined $e->{assign_to} && $self->{assign_unknown};
    my $wrote = sub {
        $o->{state} = 'sale';
        $o->{confirms}++;
    };
    if ( $self->{lose_confirm} && $self->{lose_confirm}-- > 0 ) {
        $wrote->() if $self->{lose_confirm_wrote};
        return { ok => 0, applied => 0, kind => 'apply-incomplete', unknown => 1, error => 'a change was sent and no answer came' };
    }
    my %short = %{ $o->{short} || {} };
    my $over = %short && $e->{paid} ? 1 : 0;
    my $cancel = %short && !$e->{paid} ? 1 : 0;    # without paid a short order is cancelled (the pack's own rule)
    $wrote->();
    $o->{state} = 'cancel' if $cancel;
    my %ret = ( outcome => ( $over ? 'oversold' : $cancel ? 'short' : 'confirmed' ), order => $o->{id}, name => $o->{name}, state => $o->{state}, cancelled => $cancel,
        fully_reserved => ( %short ? 0 : 1 ), lines => [ map { { variant => $_ + 0, short => $short{$_} } } sort { $a <=> $b } keys %short ] );
    if ($over) {
        $ret{flagged} = $self->{flag_refused} ? 0 : 1;
        $ret{flag_note} = 'the To Do activity could not be made: refused by Odoo' if $self->{flag_refused};
        $o->{activity} = { assign_to => $e->{assign_to} } unless $self->{flag_refused};
    }
    $ret{notified} = $self->{no_mail} ? 0 : 1 if $e->{notify};
    return { ok => 1, applied => 1, plan => "c$o->{id}", result => { total => 1, counts => { custom => 1 }, changes => [ { seq => 1, bucket => 'confirm', outcome => 'done', returned => \%ret } ] } };
}

1;

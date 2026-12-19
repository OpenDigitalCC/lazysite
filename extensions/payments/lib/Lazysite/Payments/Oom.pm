package Lazysite::Payments::Oom;

# SM1158 S5/S6: THE PAYMENTS EXTENSION'S SIDE OF THE OOM WIRE (OOM spec pay-48).
#
# Three operations, each run through a binding the site names (a handler of type
# odoo) by Lazysite::Odoo::call - the one function that sends - so the gate, the
# caps, the call record and the connection are the Odoo extension's, not copied:
#
#   pay.payable  (A1, read)   is this order payable, for how much, at which version
#   pay.choices  (read)       what the settings may select the postings from
#   pay.settle   (A2, write)  record a provider payment against an order; idempotent. Role `record`
#                             here. boom 0.51, pay pack 1.1.0 (ruling 353): pay.record's parameters
#                             plus the order's `access_token`, run as the SERVICE CREDENTIAL ALONE
#                             (SM1538: odoo_service_login, odoo_service_key_file), for no person
#   shop.confirm_paid (SM1480) the stock checked again once the payment is recorded, an order Odoo cannot fill
#                             confirmed and flagged for staff. Role `confirm` here. boom 0.63, shop pack 1.11.0
#                             (ruling 372 item 3): run as the SERVICE CREDENTIAL ALONE, for no person, so it
#                             also confirms a customer's basket and reads an order Odoo's cron confirmed first.
#                             `shop.confirm` with `paid` (boom 0.62) is still accepted, for a site on boom 0.62.
#
# THE ANSWERS ARE READ BY NAME AND A MISSING FIELD IS REFUSED BY NAME, as the
# provider's are: an answer that lacks what is needed is `bad-answer`, never a
# guess. What the extension decides from an answer is decided here, once:
#
#   payable   { ok, payable, refusal, order, amount, currency, partner_name, version }
#             or { ok => 0, kind => not-found | unavailable, reason }
#   record    { ok => 1, outcome => 'recorded', [post_processed] }   Odoo has it (idempotent: a repeat
#                                  too); post_processed is Odoo's cron having posted it (0 or 1)
#             { ok => 0, kind => 'person', reason }  this order's payment cannot be recorded; a retry cannot cure it
#             { ok => 0, kind => 'config', reason, setting, message }  the site's or Odoo's set-up is wrong,
#                                  so every payment meets it; only a change of setting cures it
#             { ok => 0, kind => 'retry',  reason }  anything else: try again later
#
# THE PARAMETERS OF pay.record ARE THE ENGINE'S, NEVER A REQUEST'S: they go to
# Lazysite::Odoo::call as `engine_params`, which that function accepts only for the
# operations Lazysite::Odoo::Binding::ENGINE_PARAMS lists and only for the names
# listed. The postings (journal, payment method line) come from the site's
# payments config and have no default: a call without them is `usage` in OOM and
# a missing key here (Lazysite::Payments::Config::missing_postings).
use strict;
use warnings;

# FOR TESTS ONLY: a code ref standing in for Lazysite::Odoo::call, called as
# ( $role, \%input, \%engine_params, \%ctx ) with $role payable | choices | record,
# answering what Lazysite::Odoo::call answers. Nothing in production sets it.
our $CALLER;

# FOR TESTS ONLY: the operation the stand-in's confirm binding runs, when $CALLER is set (no binding is looked
# up then). Undef is shop.confirm_paid.
our $CONFIRM_OPERATION;

# The operations the confirm role accepts: boom 0.63's, and boom 0.62's while a site is on it.
my %CONFIRM_OPS = map { $_ => 1 } qw(shop.confirm_paid shop.confirm);

# confirm_operation( $docroot, $binding ) -> 'shop.confirm_paid' | 'shop.confirm' | undef (no binding, or one for another
# operation, which confirm() then refuses by name). The hand-off asks it to choose the engine's parameters.
sub confirm_operation {
    my ( $docroot, $binding ) = @_;
    return $CONFIRM_OPERATION // 'shop.confirm_paid' if $CALLER;
    return undef unless defined $binding && length $binding;
    require Lazysite::Odoo;
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $docroot;
    my ($b) = Lazysite::Odoo::find_binding($binding);
    return undef unless ref $b eq 'HASH' && $CONFIRM_OPS{ $b->{operation} // '' };
    return $b->{operation};
}

# EVERY REFUSAL CODE OF THE PAY PACK, AS OOM'S README (packs/pay/README.md, "Refusals") LISTS IT, AND WHAT
# THE EXTENSION DOES WITH IT. A code that is not here is a retry (t/unit/payments/97 fails when the
# README lists a code that is missing). The kinds:
#
#   person       the payment cannot be recorded as it stands, and the cause is THIS order or this call:
#                the quotation is not the one that was charged (changed), the books hold another payment
#                for it (conflict), the amount is not the order's (amount-mismatch), the order cannot be
#                paid any more (not-found, cancelled, already-paid, expired, nothing-to-pay,
#                not-a-quotation). Money has been taken: a person decides, one payment at a time.
#                `usage` is a malformed call (a money field in the wrong form, a missing key): OOM names
#                the field, and the same call a second time is refused the same way.
#   config       the SITE's or ODOO's set-up is wrong, so every payment meets the same refusal and no
#                retry can cure it, so it is off the retry schedule (Handoff tries it hourly for seven days), and it carries the setting to fix (`setting`)
#                and a sentence that says what to change (`fix`), so the operator sees one fault and
#                not one per order.
#   unavailable  not a pay.record refusal (no-website belongs to the basket of pay.payable): anything of
#                this kind that reaches pay.record is a retry.
my %PERSON_SAY = (
    'changed' => 'the order was changed after the customer was shown it, so Odoo will not record the payment against it: record the payment in Odoo by hand',
    'conflict' => 'Odoo already holds this payment for another amount, currency or order: a person must settle which is right in Odoo',
    'amount-mismatch' => 'the amount or currency paid is not the order\'s in Odoo: a person must decide in Odoo what to do with the payment',
    'not-found' => 'Odoo has no order that answers to the stored access token (the order is gone, or its token was changed): record the payment in Odoo by hand',
    'cancelled' => 'the order was cancelled in Odoo and cannot take the payment: a person decides in Odoo what to do with it',
    'already-paid' => 'Odoo says the order is already paid: a person decides in Odoo what to do with this second payment',
    'expired' => 'the quotation expired in Odoo and cannot take the payment: a person decides in Odoo what to do with it',
    'nothing-to-pay' => 'the order has nothing to pay in Odoo: a person decides in Odoo what to do with the payment',
    'not-a-quotation' => 'the order is no longer a quotation in Odoo: a person decides in Odoo what to do with the payment',
    'usage' => 'a bug in the hand-off: pay.settle refused the parameters it was sent; it is logged at ERROR and the payment must be recorded in Odoo by hand',
);
my %REFUSAL = (
    ( map { $_ => { kind => 'person', say => $PERSON_SAY{$_} } } sort keys %PERSON_SAY ),
    'not-permitted' => { kind => 'config', setting => "Odoo: the service login's group on payment.provider",
        fix => 'the service login cannot read payment.provider: in Odoo make a group with read-only access to payment.provider and add the service login to it '
            . '(if Odoo\'s message names pay_settle, the cause is pay_settle = off: see the pay_settle refusal)' },
# `not-permitted` with pay_settle = off: the message names the key (boom 0.51), so classify() picks this one
    'not-permitted/pay_settle' => { kind => 'config', setting => 'pay_settle (the Odoo ops config of this instance)',
        fix => 'pay.settle is switched off on this Odoo instance (pay_settle = off): set pay_settle on in the ops config, then the held payments are tried again' },
# the binding runs another operation (pay.record, before 0.17.12): the hand-off needs pay.settle
    'wrong-operation' => { kind => 'config', setting => 'payments_handoff_binding',
        fix => 'payments_handoff_binding names a binding for an operation other than pay.settle: the hand-off needs boom 0.51 and the pay pack 1.1.0, and a binding for pay.settle with apply immediate and the scheduled mode' },
    'no-provider' => { kind => 'config', setting => 'payments_provider_id',
        fix => 'payments_provider_id is not a Stripe payment provider of this Odoo: choose the Stripe method line again (payments-postings-set)' },
    'provider-disabled' => { kind => 'config', setting => 'payments_provider_id',
        fix => 'the Odoo payment provider payments_provider_id names is disabled: enable it in Odoo, in test or enabled state' },
    'no-payment-method' => { kind => 'config', setting => 'payments_provider_id',
        fix => 'the Odoo payment provider payments_provider_id names has no card payment method: give the provider its journal and an inbound payment method line in Odoo' },
    'postings-mismatch' => { kind => 'config', setting => 'payments_journal_id and payments_payment_method_line_id',
        fix => "payments_journal_id and payments_payment_method_line_id are not the Odoo provider's own: choose the Stripe method line again (payments-postings-set)" },
    'not-applicable' => { kind => 'config', setting => 'the Odoo connection',
        fix => 'the Odoo behind this binding is not Odoo 18.0, or lacks the payment, sale, account_payment or website_sale module: the pay pack runs on Odoo 18.0 only' },
    'no-service-credential' => { kind => 'config', setting => 'odoo_service_login and odoo_service_key_file',
        fix => 'the Odoo connection names no service credential: set odoo_service_login and odoo_service_key_file on the Odoo page (the Odoo extension guide says which groups that login holds; it is never an administrator)' },
# pay.settle never gives no-person (boom 0.51); it stays mapped for an older pack that does
    'no-person' => { kind => 'config', setting => "the pay.record binding's credential",
        fix => 'pay.record needs a signed-in customer and the scheduled hand-off runs with none: record the payment in Odoo by hand until OOM supports a pay.record with no signed-in customer' },
    'no-website' => { kind => 'unavailable' },
);

# classify( $code [, $message] ) -> { kind, setting, fix } for a pay.* refusal code; an unknown code is a retry.
# `not-permitted` whose message names pay_settle is the switch, not the payment.provider group.
sub classify {
    my ( $code, $message ) = @_;
    $code //= '';
    return $REFUSAL{'not-permitted/pay_settle'} if $code eq 'not-permitted' && defined $message && !ref $message && $message =~ /\bpay_settle\b/;
    return $REFUSAL{$code} // { kind => 'retry' };
}

# The refusals of A1 that name why an order is not payable, as the report says them.
my %REASON = map { $_ => 1 } qw(not-found cancelled already-paid expired nothing-to-pay not-a-quotation);

sub _send {
    my ( $docroot, $binding, $role, $input, $engine, %ctx ) = @_;
    return $CALLER->( $role, $input, $engine, \%ctx ) if $CALLER;
    return { ok => 0, kind => 'no-binding', error => "no Odoo binding is set for $role" } unless defined $binding && length $binding;
    require Lazysite::Odoo;
    no warnings 'once';
    local $Lazysite::Odoo::DOCROOT = $docroot;
    my ( $b, $why ) = Lazysite::Odoo::find_binding($binding);
    return { ok => 0, kind => 'no-binding', error => $why } unless $b;

# ruling 353: the hand-off runs pay.settle. A binding for any other operation (pay.record, which
# takes no access token) is the site's to change; nothing is sent to it.
    return { ok => 0, kind => 'refused', code => 'wrong-operation', error => 'the hand-off binding does not run pay.settle' }
        if $role eq 'record' && ( $b->{operation} // '' ) ne 'pay.settle';
    return { ok => 0, kind => 'refused', code => 'wrong-operation', error => 'the confirm binding does not run shop.confirm_paid (or shop.confirm)' }
        if $role eq 'confirm' && !$CONFIRM_OPS{ $b->{operation} // '' };

# SM1480 (review): shop.confirm_paid runs as the service login and does not look for a payment, so it is sent through
# a binding that only the hand-off can reach (scheduled mode, nothing of the order mapped from a request) and no other.
    if ( $role eq 'confirm' ) {
        require Lazysite::Odoo::Binding;
        my $why = Lazysite::Odoo::Binding::confirm_paid_problem($b);
        return { ok => 0, kind => 'refused', code => 'wrong-operation', error => $why } if length $why;
    }
# SM1513 (plan 4.8): the payment start is never answered from the read cache, whatever its binding names
    return Lazysite::Odoo::call( $b, $input, %ctx, no_readcache => 1, ( %$engine ? ( engine_params => $engine ) : () ) );
}

sub _bool { my ($v) = @_; return ( ref $v ? ( $v ? 1 : 0 ) : ( defined $v && $v =~ /\A(?:1|true)\z/i ? 1 : 0 ) ) }

sub _fault {
    my ($r) = @_;
    return { ok => 0, kind => 'unavailable', reason => $r->{kind} // 'refused', ( defined $r->{code} ? ( code => $r->{code} ) : () ) };
}

# payable( $docroot, $binding, \%input, %ctx ) - the request's own fields (order,
# access_token) go in \%input, mapped by the binding; %ctx is the call's context
# (mode, visitor_key, actor, ip, host ...).
# SM1480: `engine => { order, access_token }` in %ctx gives them as the engine's own parameters (a
# guest's quotation, whose token the basket holds), not the request's.
sub payable {
    my ( $docroot, $binding, $input, %ctx ) = @_;
    my $engine = ref $ctx{engine} eq 'HASH' ? delete $ctx{engine} : {};
    my $r      = _send( $docroot, $binding, 'payable', $input, $engine, %ctx );
    return { ok => 0, kind => 'not-found' } if ref $r eq 'HASH' && !$r->{ok} && ( $r->{kind} // '' ) eq 'refused' && ( $r->{code} // '' ) eq 'not-found';
    return _fault($r) unless ref $r eq 'HASH' && $r->{ok};
    my $rep = $r->{report};
    return { ok => 0, kind => 'unavailable', reason => 'bad-answer', detail => 'no report' } unless ref $rep eq 'HASH';
    return { ok => 0, kind => 'unavailable', reason => 'bad-answer', detail => "the answer lacks 'payable'" } unless defined $rep->{payable};
    my %out = ( ok => 1, payable => _bool( $rep->{payable} ) );
    $out{order} = $rep->{order} if defined $rep->{order} && !ref $rep->{order} && $rep->{order} =~ /\A[\x21-\x7e]{1,128}\z/;
    if ( !$out{payable} ) {
        my $why = $rep->{refusal};
        return { ok => 0, kind => 'unavailable', reason => 'bad-answer', detail => "the answer lacks 'refusal'" }
            unless defined $why && !ref $why && $REASON{$why};
        return { ok => 0, kind => 'not-found' } if $why eq 'not-found';
        $out{refusal} = $why;
        return \%out;
    }
    for my $f (qw(amount currency version)) {
        return { ok => 0, kind => 'unavailable', reason => 'bad-answer', detail => "the answer lacks '$f'" } unless defined $rep->{$f} && !ref $rep->{$f} && length $rep->{$f};
    }
    return { ok => 0, kind => 'unavailable', reason => 'bad-answer', detail => "'version' is not v1: and a SHA-256" } unless $rep->{version} =~ /\Av1:[0-9a-f]{64}\z/;
    return { ok => 0, kind => 'unavailable', reason => 'bad-answer', detail => "'currency' is not a code" } unless $rep->{currency} =~ /\A[A-Za-z]{3}\z/;
    @out{qw(amount currency version)} = ( "$rep->{amount}", uc $rep->{currency}, $rep->{version} );
    $out{partner_name} = $rep->{partner_name} if defined $rep->{partner_name} && !ref $rep->{partner_name};
    # boom 0.54: a basket answer (no order named) carries the found order's
    # portal token. Anything that is not a printable-ASCII string is dropped,
    # not refused: the attempt then has no token.
    $out{access_token} = $rep->{access_token} if defined $rep->{access_token} && !ref $rep->{access_token} && $rep->{access_token} =~ /\A[\x21-\x7e]{1,128}\z/;
    return \%out;
}

# choices( $docroot, $binding, %ctx ) -> { ok, journals, method_lines, providers, providers_reason }
# or a refusal. The shapes are OOM's (pay-48, confirmed by OOM in commit 8bf607d):
#   journals      [ { id, name, type } ]
#   method_lines  [ { id, name, journal_id, payment_provider_id } ]   the only name: there is no
#                 `payment_method_lines`
#   providers     [ { id, name, code, state, journal_id } ], or null when the service login cannot
#                 read payment.provider (Odoo 18.0: administrators only), with `providers_reason`
#                 carrying Odoo's refusal. Nothing depends on reading them: a method line carries
#                 its provider's id.
# A method line's `payment_provider_id` is undef when Odoo gives none (false or null): the line has
# no provider and the postings refuse it by name.
sub choices {
    my ( $docroot, $binding, %ctx ) = @_;
    my $r = _send( $docroot, $binding, 'choices', {}, {}, %ctx );
    return _fault($r) unless ref $r eq 'HASH' && $r->{ok};
    my $rep = $r->{report};
    return { ok => 0, kind => 'unavailable', reason => 'bad-answer', detail => 'no report' } unless ref $rep eq 'HASH';
    my $id = sub { defined $_[0] && !ref $_[0] && $_[0] =~ /\A[0-9]{1,9}\z/ ? $_[0] + 0 : undef };
    my $text = sub { defined $_[0] && !ref $_[0] ? "$_[0]" : '' };
    my $list = sub {
        my ( $v, $row ) = @_;
        return undef unless ref $v eq 'ARRAY';
        return [ map { $row->($_) } grep { ref $_ eq 'HASH' && defined $id->( $_->{id} ) } @$v ];
    };
    my $j = $list->( $rep->{journals}, sub { my ($h) = @_; { id => $id->( $h->{id} ), name => $text->( $h->{name} ), type => $text->( $h->{type} ) } } );
    my $m = $list->( $rep->{method_lines}, sub {
            my ($h) = @_;
            { id => $id->( $h->{id} ), name => $text->( $h->{name} ), journal_id => $id->( $h->{journal_id} ),
                payment_provider_id => $id->( $h->{payment_provider_id} ) } } );
    return { ok => 0, kind => 'unavailable', reason => 'bad-answer', detail => "the answer lacks 'journals' or 'method_lines'" } unless $j && $m;
    my $p = $list->( $rep->{providers}, sub {
            my ($h) = @_;
            { id => $id->( $h->{id} ), name => $text->( $h->{name} ), code => $text->( $h->{code} ), state => $text->( $h->{state} ),
                journal_id => $id->( $h->{journal_id} ) } } );
    return { ok => 1, journals => $j, method_lines => $m, providers => $p,
        ( $p ? () : ( providers_reason => $text->( $rep->{providers_reason} ) ) ) };
}

# SM1480 decision 5, ruling 372 (plan D2): pay.link, boom 0.62, pay pack 1.3.0. A staff action makes the address of
# the site's pay page for a quotation, with its access token (made when the order has none). It runs as the
# service login alone (binding credential: service, apply: immediate): the url and the token are SECRET report
# fields, in the answer to this request only.
#
#   link( $docroot, $binding, { order => NAME, path => '/pay' [, website => ID] }, %ctx )
#   { ok => 1, url => 'https://...' }          the link, never logged or written
#   { ok => 0, kind => 'refused', reason => cancelled | already-paid | not-a-quotation | expired | nothing-to-pay
#                                         | not-found | no-domain | service-only | ..., message => words for the operator }
#   { ok => 0, kind => 'unavailable', reason }  anything else
my %LINK_WORDS = (
    'cancelled'       => 'the quotation is cancelled',
    'already-paid'    => 'the order is already paid',
    'not-a-quotation' => 'the order is no longer a quotation',
    'expired'         => 'the quotation has expired: renew it in Odoo first',
    'nothing-to-pay'  => 'the order has nothing to pay',
    'not-found'       => 'no order has that name',
    'no-domain' => 'the Odoo website has no domain: set it in Odoo (Website settings) to this site\'s host',
    'service-only' => 'Odoo ran pay.link as a login that is no service login: the binding needs credential: service',
);

sub pay_link {
    my ( $docroot, $binding, $input, %ctx ) = @_;
    my $r = _send( $docroot, $binding, 'link', $input, {}, %ctx );
    return { ok => 0, kind => 'unavailable', reason => 'bad-answer' } unless ref $r eq 'HASH';
    if ( $r->{ok} ) {
        my $ret;
        for my $c ( ref $r->{result} eq 'HASH' && ref $r->{result}{changes} eq 'ARRAY' ? @{ $r->{result}{changes} } : () ) {
            if ( ref $c eq 'HASH' && ref $c->{returned} eq 'HASH' && defined $c->{returned}{url} ) { $ret = $c->{returned}; last }
        }
        return { ok => 0, kind => 'unavailable', reason => 'bad-answer' }
            unless $ret && !ref $ret->{url} && $ret->{url} =~ m{\Ahttps?://[\x21-\x7e]{1,2000}\z};
        return { ok => 1, url => $ret->{url} };
    }
    my $code = $r->{code} // '';
    if ( ( $r->{kind} // '' ) eq 'refused' && exists $LINK_WORDS{$code} ) {
        return { ok => 0, kind => 'refused', reason => $code, message => $LINK_WORDS{$code} };
    }
    return { ok => 0, kind => 'unavailable', reason => length $code ? $code : ( $r->{kind} // 'refused' ) };
}

# SM1480 decision 8, ruling 372 (item 3, plan B2): THE STOCK CHECKED AGAIN AT PAID, through payments_confirm_binding.
#
# shop.confirm_paid (boom 0.63, shop pack 1.11.0) is the operation. The hand-off calls it straight after pay.settle
# is recorded, through a binding with the connection credential, the scheduled mode and apply: immediate. The
# operation runs as the service login for no person (`service_only`), so the Odoo ops config must name it in
# `service_only_allow`, which the Odoo extension writes whenever the site has a service credential. The parameters
# are the engine's, never a request's: `order` (the order's NAME, as pay.settle takes it), `access_token` and, only
# when the site set them, `assign_to` and `notify`. There is no `paid`. A draft or sent order is confirmed once; an
# order Odoo's cron confirmed first is never confirmed again and its reservation is read as it stands
# (`confirmed_now` 0), so a signed-in customer's basket and a cron-first order are checked as a guest's is.
#
# `shop.confirm` with `paid` (boom 0.62, shop pack 1.10.0; `order` the INTEGER id) is still accepted, for a site that
# is on boom 0.62: it acts for a person, so it is a guest's only, and an order the cron confirmed first is
# `not-a-basket`.
#
# Read from the custom entry's `returned`: outcome (confirmed, oversold, or short, which shop.confirm's `paid`
# never gives), confirmed_now (shop.confirm_paid: 1 when this call confirmed the order), flagged (the staff activity
# was made), already_flagged (a repeat found the activity made earlier), flag_note (Odoo's words when it was not),
# lines (what is short, a variant and a quantity), notified.
#
#   { ok => 1, outcome => confirmed | oversold, flagged => 0|1, [ flag_note ], [ short => [ { variant, short } ] ],
#     [ notified => 0|1 ], [ confirmed_now => 0|1 ], [ already_flagged => 1 ] }
#   { ok => 0, kind => 'not-draft' }       shop.confirm only: Odoo's cron confirmed the order first, so the stock was not
#                                          checked again at paid
#   { ok => 0, kind => 'config', reason, setting, message }   the site's set-up is wrong (not-permitted, no-service-credential,
#                                          no-person, an assign_to Odoo refuses)
#   { ok => 0, kind => 'person', reason }  the order cannot be confirmed as it stands (not-yours, and with shop.confirm_paid
#                                          not-a-basket: it is cancelled or done; a usage fault of ours)
#   { ok => 0, kind => 'retry', reason }   anything else: asked again
my %CONFIRM_CONFIG = (
    'not-permitted' => { setting => 'service_only_allow',
        fix => 'Odoo refused shop.confirm_paid: the Odoo ops config does not allow it to run as the service login. lazysite writes service_only_allow when the Odoo service login is set (odoo_service_login and odoo_service_key_file) and the installed boom is 0.63 or later: set them, and update boom' },
    'no-person' => { setting => 'payments_confirm_binding',
        fix => 'shop.confirm (boom 0.62) ran as a login that is no person (the service login): a shop.confirm binding runs as the visitor login, with the connection credential, and a site on boom 0.63 names a shop.confirm_paid binding in payments_confirm_binding instead, which runs as the service login for no person' },
    'no-service-credential' => { setting => 'odoo_service_login and odoo_service_key_file',
        fix => 'the Odoo connection names no service credential: set odoo_service_login and odoo_service_key_file on the Odoo page' },
    'not-applicable' => { setting => 'the Odoo connection',
        fix => 'the Odoo behind this binding is not Odoo 18.0 or lacks a module the shop pack needs' },
    'wrong-operation' => { setting => 'payments_confirm_binding',
        fix => 'payments_confirm_binding names a binding for an operation other than shop.confirm_paid (boom 0.63, shop pack 1.11.0) or shop.confirm (boom 0.62): it needs the scheduled mode and apply: immediate' },
);

sub confirm {
    my ( $docroot, $binding, $fields, %ctx ) = @_;
    my $tok = ref $fields eq 'HASH' && defined $fields->{access_token} && !ref $fields->{access_token} ? $fields->{access_token} : '';
    my $scrub = sub {
        my ($t) = @_;
        return $t unless defined $t && length $tok;
        $t =~ s/\Q$tok\E/[token]/g;
        return $t;
    };
    my $paid_op = ( confirm_operation( $docroot, $binding ) // '' ) eq 'shop.confirm_paid' ? 1 : 0;
    my $r = _send( $docroot, $binding, 'confirm', {}, $fields, %ctx );
    return { ok => 0, kind => 'retry', reason => 'bad-answer' } unless ref $r eq 'HASH';
    if ( $r->{ok} ) {
        my $ret;
        for my $c ( ref $r->{result} eq 'HASH' && ref $r->{result}{changes} eq 'ARRAY' ? @{ $r->{result}{changes} } : () ) {
            if ( ref $c eq 'HASH' && ref $c->{returned} eq 'HASH' && defined $c->{returned}{outcome} ) { $ret = $c->{returned}; last }
        }
        return { ok => 0, kind => 'retry', reason => 'bad-answer' } unless $ret && !ref $ret->{outcome} && $ret->{outcome} =~ /\A(?:confirmed|oversold)\z/;
        my %out = ( ok => 1, outcome => $ret->{outcome}, flagged => ( $ret->{outcome} eq 'oversold' ? _bool( $ret->{flagged} ) : 0 ) );
        $out{flag_note} = substr( $scrub->( $ret->{flag_note} ), 0, 300 ) if defined $ret->{flag_note} && !ref $ret->{flag_note} && length $ret->{flag_note};
        $out{notified} = _bool( $ret->{notified} ) if defined $ret->{notified};
        $out{confirmed_now} = _bool( $ret->{confirmed_now} ) if $paid_op && defined $ret->{confirmed_now};
        $out{already_flagged} = 1 if $paid_op && $out{flagged} && _bool( $ret->{already_flagged} );
        if ( ref $ret->{lines} eq 'ARRAY' ) {
            my @s = map { { variant => $_->{variant} + 0, short => "$_->{short}" } }
                grep { ref $_ eq 'HASH' && defined $_->{variant} && !ref $_->{variant} && $_->{variant} =~ /\A[0-9]{1,12}\z/ && defined $_->{short} && !ref $_->{short} && $_->{short} =~ /\A[0-9]+(?:\.[0-9]+)?\z/ && $_->{short} > 0 }
                @{ $ret->{lines} };
            $out{short} = [ @s[ 0 .. ( $#s < 49 ? $#s : 49 ) ] ] if @s;
        }
        return \%out;
    }
    my $kind = $r->{kind} // '';
    my $code = $r->{code} // '';
    return { ok => 0, kind => 'retry', reason => 'unknown-change' } if $kind eq 'apply-incomplete' && $r->{unknown};
    if ( $kind eq 'refused' ) {
        return { ok => 0, kind => 'not-draft' } if $code eq 'not-a-basket' && !$paid_op;
        return { ok => 0, kind => 'person', reason => $code, message => 'Odoo will not confirm this order: it is cancelled or done, so it is for a person to settle in Odoo' }
            if $code eq 'not-a-basket';
        if ( my $c = $CONFIRM_CONFIG{$code} ) { return { ok => 0, kind => 'config', reason => $code, setting => $c->{setting}, message => $c->{fix} } }
        return { ok => 0, kind => 'person', reason => $code, message => 'Odoo will not confirm this order as the customer\'s own: it was left as it was and is for a person to settle in Odoo' }
            if $code eq 'not-yours' || $code eq 'not-found';
    }
    if ( $code eq 'usage' || $kind eq 'invalid' ) {
        my $msg = $scrub->( $r->{error} // $r->{message} );
        return { ok => 0, kind => 'config', reason => 'usage', setting => 'payments_oversold_assign_to',
            message => 'Odoo refused the login payments_oversold_assign_to names (it must be an active internal user, not a portal or public login): fix the setting' }
            if defined $msg && $msg =~ /assign_to/;
        return { ok => 0, kind => 'person', reason => 'usage', bug => 1, ( defined $msg ? ( detail => $msg ) : () ), message => 'a bug in the hand-off: ' . ( $paid_op ? 'shop.confirm_paid' : 'shop.confirm' ) . ' refused what it was sent' };
    }
    return { ok => 0, kind => 'retry', reason => length $code ? $code : ( length $kind ? $kind : 'refused' ) };
}

# What Odoo's cron has done with the transaction. pay.record's answer carries `post_processed` in the
# custom change's `returned` (README: false until the cron has posted the payment; a retry with the same
# PaymentIntent answers `recorded` with the current value, so a retry is how it is read). An answer
# without it says nothing: no `post_processed` key, and nothing is concluded.
sub _posting {
    my ($r) = @_;
    my $res = ref $r->{result} eq 'HASH' ? $r->{result} : {};
    for my $c ( ref $res->{changes} eq 'ARRAY' ? @{ $res->{changes} } : () ) {
        next unless ref $c eq 'HASH' && ref $c->{returned} eq 'HASH' && defined $c->{returned}{post_processed};
        return ( post_processed => _bool( $c->{returned}{post_processed} ) );
    }
    return ();
}

# record( $docroot, $binding, \%fields, %ctx ) - %fields is every parameter pay.settle
# takes (pay.record's, plus `access_token`), in OOM's words: the provider module's
# handoff_fields builds all but the token, which the hand-off adds from the attempt.
# It runs as the service credential, planned and applied in one call (an immediate binding).
# The answer is read as custom[0].returned (_posting). The token is never in what comes back:
# every text that leaves here is scrubbed of it.
#
#   { ok => 1, outcome => 'recorded', [ repeat ], [ post_processed ] }   `created` 1 or 0 alike
#   { ok => 0, kind => 'person', reason, message, [ bug => 1, detail ] } held for a human; `usage` is `bug`
#   { ok => 0, kind => 'config', reason, setting, message }              the operator fixes a setting
#   { ok => 0, kind => 'retry',  reason }  anything else, among it an apply that is not ok and lists a
#                                          change as unknown (reason `unknown-change`): the same call is
#                                          made again, and OOM never makes a second transaction for it
sub record {
    my ( $docroot, $binding, $fields, %ctx ) = @_;
    my $tok = ref $fields eq 'HASH' && defined $fields->{access_token} && !ref $fields->{access_token} ? $fields->{access_token} : '';
    my $scrub = sub {
        my ($t) = @_;
        return $t unless defined $t && length $tok;
        $t =~ s/\Q$tok\E/[token]/g;
        return $t;
    };
    my $r = _send( $docroot, $binding, 'record', {}, $fields, %ctx );
    return { ok => 0, kind => 'retry', reason => 'bad-answer' } unless ref $r eq 'HASH';
    return { ok => 1, outcome => 'recorded', ( $r->{repeat} ? ( repeat => 1 ) : () ), _posting($r) } if $r->{ok};
    my $kind = $r->{kind} // '';
    my $code = $r->{code} // '';
    return { ok => 1, outcome => 'recorded', repeat => 1 } if $kind eq 'applied';

# A change that was sent and whose answer never came: not known to have failed, and not made twice.
    return { ok => 0, kind => 'retry', reason => 'unknown-change' } if $kind eq 'apply-incomplete' && $r->{unknown};
    if ( $kind eq 'refused' ) {
        my $msg = defined $r->{message} && !ref $r->{message} && length $r->{message} ? $scrub->( $r->{message} ) : undef;
        my $c = classify( $code, $msg );
        if ( $c->{kind} eq 'person' ) {
            my %p = ( ok => 0, kind => 'person', reason => $code, message => $c->{say} );
            if ( $code eq 'usage' ) { # our bug: the hand-off sent something OOM would not take
                $p{bug} = 1;
                my $d = $scrub->( $r->{error} );
                $p{detail} = $d if defined $d && !ref $d;
            }
            return \%p;
        }
        if ( $c->{kind} eq 'config' ) {
            my $said = defined $msg ? " (Odoo says: $msg)" : '';
            return { ok => 0, kind => 'config', reason => $code, setting => $c->{setting}, message => "$c->{fix}$said" };
        }
    }
    return { ok => 0, kind => 'retry', reason => length $code ? $code : ( length $kind ? $kind : 'refused' ) };
}

1;

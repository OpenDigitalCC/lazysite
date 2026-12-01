package Lazysite::Payments::Oom;

# SM1158 S5/S6: THE PAYMENTS EXTENSION'S SIDE OF THE OOM WIRE (OOM spec pay-48).
#
# Three operations, each run through a binding the site names (a handler of type
# odoo) by Lazysite::Odoo::call - the one function that sends - so the gate, the
# caps, the call record and the connection are the Odoo extension's, not copied:
#
#   pay.payable  (A1, read)   is this order payable, for how much, at which version
#   pay.choices  (read)       what the settings may select the postings from
#   pay.record   (A2, write)  record a provider payment against an order; idempotent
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
my %REFUSAL = (
    ( map { $_ => { kind => 'person' } } qw(changed conflict amount-mismatch not-found cancelled already-paid expired nothing-to-pay not-a-quotation usage) ),
    'not-permitted' => { kind => 'config', setting => "Odoo: the service login's group on payment.provider",
        fix => 'the service login cannot read payment.provider: in Odoo make a group with read-only access to payment.provider and add the service login to it' },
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
    'no-person' => { kind => 'config', setting => "the pay.record binding's credential",
        fix => 'pay.record needs a signed-in customer and the scheduled hand-off runs with none: record the payment in Odoo by hand until OOM supports a pay.record with no signed-in customer' },
    'no-website' => { kind => 'unavailable' },
);

# classify( $code ) -> { kind, setting, fix } for a pay.* refusal code; an unknown code is a retry.
sub classify { my ($code) = @_; return $REFUSAL{ $code // '' } // { kind => 'retry' } }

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
    return Lazysite::Odoo::call( $b, $input, %ctx, ( %$engine ? ( engine_params => $engine ) : () ) );
}

sub _bool { my ($v) = @_; return ( ref $v ? ( $v ? 1 : 0 ) : ( defined $v && $v =~ /\A(?:1|true)\z/i ? 1 : 0 ) ) }

sub _fault {
    my ($r) = @_;
    return { ok => 0, kind => 'unavailable', reason => $r->{kind} // 'refused', ( defined $r->{code} ? ( code => $r->{code} ) : () ) };
}

# payable( $docroot, $binding, \%input, %ctx ) - the request's own fields (order,
# access_token) go in \%input, mapped by the binding; %ctx is the call's context
# (mode, visitor_key, actor, ip, host ...).
sub payable {
    my ( $docroot, $binding, $input, %ctx ) = @_;
    my $r = _send( $docroot, $binding, 'payable', $input, {}, %ctx );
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

# record( $docroot, $binding, \%fields, %ctx ) - %fields is every parameter pay.record
# takes, in OOM's words (the provider module's handoff_fields builds them).
sub record {
    my ( $docroot, $binding, $fields, %ctx ) = @_;
    my $r = _send( $docroot, $binding, 'record', {}, $fields, %ctx );
    return { ok => 0, kind => 'retry', reason => 'bad-answer' } unless ref $r eq 'HASH';
    return { ok => 1, outcome => 'recorded', ( $r->{repeat} ? ( repeat => 1 ) : () ), _posting($r) } if $r->{ok};
    my $kind = $r->{kind} // '';
    my $code = $r->{code} // '';
    return { ok => 1, outcome => 'recorded', repeat => 1 } if $kind eq 'applied';
    if ( $kind eq 'refused' ) {
        my $c = classify($code);
        return { ok => 0, kind => 'person', reason => $code } if $c->{kind} eq 'person';
        if ( $c->{kind} eq 'config' ) {
            my $said = defined $r->{message} && !ref $r->{message} && length $r->{message} ? " (Odoo says: $r->{message})" : '';
            return { ok => 0, kind => 'config', reason => $code, setting => $c->{setting}, message => "$c->{fix}$said" };
        }
    }
    return { ok => 0, kind => 'retry', reason => length $code ? $code : ( length $kind ? $kind : 'refused' ) };
}

1;

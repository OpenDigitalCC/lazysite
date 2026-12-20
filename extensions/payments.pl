#!/usr/bin/perl

# SM1158: the payments extension - a site takes a card payment through a hosted
# page, and the facts of what was paid are the site's to hand on.
#
# BUILT TO THE FILING'S RULINGS R1-R5. A provider seam (one module per provider,
# Stripe first); the visitor is sent to the provider's hosted page and no card
# data ever reaches the site (R3); the secrets are the shared store's, one file
# each (R2); a small direct client over core and already-recommended modules
# (R4); Odoo stays private and is told by a named OOM operation (R5, S6).
#
# SHIPPED WITH THE ENGINE, OFF BY DEFAULT (ruling 280). It is a `contract`
# extension: born disabled, and it executes only while it is listed. What it
# declares is the whole of what core knows of it - its capability, its three
# control-API actions and the refusal kinds they carry.
#
# S1 is the configuration, the capability and the four secrets; S3 the record;
# S4 the page endpoint (lazysite-pay.pl): the start route, the status route for
# the return page and the provider's signed webhook, an unauthenticated door
# (ADR 0007, docs/SECURITY.md), declared in `owns.endpoints`.

use strict;
use warnings;
use JSON::PP qw(encode_json);

BEGIN {
    # As the Odoo extension: find the Lazysite tree beside this script, and leave
    # --describe answerable when it is not found. Its own modules are in its
    # payload lib, beside this file, found by the one resolver.
    require Cwd;
    require File::Basename;
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib" ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
    eval { require Lazysite::Extensions; Lazysite::Extensions::add_payload_lib( Cwd::abs_path(__FILE__) ); 1 };
}

exit run(@ARGV) if !caller;

sub describe {
    return {
        id          => 'payments',
        name        => 'Payments',
        description => 'A site takes a card payment through the provider\'s hosted page '
            . '(Stripe first): the visitor is sent there and back, no card data reaches '
            . 'the site, and the provider\'s signed notice says what was paid. Off by default.',
        version     => '0.1',
        config_file => 'lazysite/payments.conf',

        # SM409: born disabled, executes only while listed.
        contract => 1,

        config_schema => [
            { key => 'payments_provider', label => 'Payment provider', type => 'text', default => 'stripe',
                validate => 'Lazysite::Payments::Config::validate_provider',
                note     => 'The one provider in use. stripe is the only one built.' },
            { key => 'payments_mode', label => 'Test or live', type => 'text', default => 'test',
                validate => 'Lazysite::Payments::Config::validate_mode',
                note => 'test or live. Switching it changes which pair of secrets is read, and nothing else; '
                    . 'an attempt keeps the mode it was made in. Live is refused on a site served over plain '
                    . 'http:// (a TLS front end must set HTTPS for the engine to know the site is secured).' },
            { key => 'payments_return_page', label => 'Return page', type => 'text', default => '/payment',
                validate => 'Lazysite::Payments::Config::validate_return',
                note => 'The page on this site the visitor comes back to from the provider. A path, never a URL.' },
            { key => 'payments_signature_tolerance', label => 'Webhook signature tolerance (seconds)', type => 'text',
                default => '300', validate => 'Lazysite::Payments::Config::validate_tolerance',
                note => 'How far the time in a signed notice may differ from now, either way (60 to 600). '
                    . 'A notice outside it is refused.' },
            { key => 'payments_rate_per_visitor_hour', label => 'Cap: payment starts per visitor per hour', type => 'text',
                default => '10', validate => 'Lazysite::Payments::Config::validate_rate',
                note    => 'A whole number from 1 to 100000.' },
            { key => 'payments_rate_per_hour', label => 'Cap: payment starts per site per hour', type => 'text',
                default => '200', validate => 'Lazysite::Payments::Config::validate_rate',
                note    => 'A whole number from 1 to 100000.' },
            { key => 'payments_keep_days', label => 'Keep attempt records (days)', type => 'text', default => '400',
                validate => 'Lazysite::Payments::Config::validate_keep',
                note     => 'How long a payment attempt\'s record is kept (7 to 3650).' },
            { key => 'payments_provider_timeout', label => 'Provider call timeout (seconds)', type => 'text', default => '20',
                validate => 'Lazysite::Payments::Config::validate_timeout',
                note => 'How long a call to the payment provider may take before it is given up and the visitor is told to try '
                    . 'again (1 to 60). A shorter time answers a failed call sooner.' },
            { key => 'payments_order_reference', label => 'The fixed order: reference', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_reference',
                note => 'Until orders come from Odoo, a payment can be started for this one order only: its '
                    . 'reference, amount and currency are set here and never taken from a request. Set all three or none.' },
            { key => 'payments_order_amount', label => 'The fixed order: amount (minor units)', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_amount',
                note     => 'Whole minor units: 1999 is 19.99.' },
            { key => 'payments_order_currency', label => 'The fixed order: currency', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_currency',
                note     => 'A three-letter ISO 4217 code, such as EUR.' },
            { key => 'payments_order_binding', label => 'Odoo binding: is this order payable (pay.payable)', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_binding',
                note => 'The id of the Odoo binding that runs pay.payable. With it a start pays for the order Odoo says is '
                    . 'payable, for the amount Odoo gives, and the fixed order above is not used (set one, not both).' },
            { key => 'payments_handoff_binding', label => 'Odoo binding: record the payment (pay.settle)', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_binding',
                note => 'The id of the Odoo binding that runs pay.settle (boom 0.51, pay pack 1.1.0), with apply: immediate and the '
                    . 'scheduled mode. It runs as the Odoo service credential (odoo_service_login and odoo_service_key_file).' },
            { key => 'payments_choices_binding', label => 'Odoo binding: what to post to (pay.choices)', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_binding',
                note => 'The id of the Odoo binding that runs pay.choices. The settings offer the three numbers below from it.' },
            { key => 'payments_confirm_binding', label => 'Odoo binding: check the stock again at paid (shop.confirm_paid)', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_binding',
                note => 'The id of the Odoo binding that runs shop.confirm_paid (boom 0.63, shop pack 1.11.0), with the scheduled mode and apply: immediate. '
                    . 'It runs as the Odoo service credential (odoo_service_login and odoo_service_key_file), for a guest\'s order and a signed-in customer\'s, '
                    . 'and an order Odoo\'s own cron confirmed first is read, not confirmed again. Straight after a payment is recorded the stock is checked again; an order '
                    . 'Odoo cannot fill is confirmed and flagged for staff, never refunded. A site still on boom 0.62 names a shop.confirm binding (the connection login) instead, '
                    . 'which checks a guest\'s order only. Blank: no check.' },
            { key => 'payments_oversold_assign_to', label => 'Odoo login the oversold order\'s activity goes to', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_login',
                note => 'An active internal Odoo user (not a portal or public login). Blank: the order\'s salesperson, then the sales team\'s leader, then the service login.' },
            { key => 'payments_confirm_notify', label => 'Send Odoo\'s order confirmation mail at paid', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_onoff',
                note => 'on or off (default off). It needs an outgoing mail server in Odoo.' },
            { key => 'payments_link_binding', label => 'Odoo binding: make a pay link (pay.link)', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_binding',
                note => 'The id of the Odoo binding that runs pay.link (boom 0.62, pay pack 1.3.0) with credential: service and apply: immediate. Staff make a link for a quotation on the Payments page and send it; blank: no links.' },
            { key => 'payments_pay_page', label => 'The pay page a link opens', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_pay_page',
                note => 'A path on this site, default /pay: it starts with / and has no query, fragment or space. The extension serves its pay page there while it is on (letters, digits, hyphens and underscores, such as /pay or /shop/pay: any other path serves no page). The Odoo website\'s domain must be this site\'s host.' },
            { key => 'payments_provider_id', label => 'Odoo payment provider (id)', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_odoo_id',
                note => 'The Odoo payment.provider the payment is recorded under. No default: a site that has not set it, and the two below, starts no payment.' },
            { key => 'payments_journal_id', label => 'Odoo journal (id)', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_odoo_id',
                note     => 'The account.journal the payment posts to. No default.' },
            { key => 'payments_payment_method_line_id', label => 'Odoo payment method line (id)', type => 'text',
                validate => 'Lazysite::Payments::Config::validate_odoo_id',
                note => 'The account.payment.method.line the payment uses. No default.' },
        ],

        owns => {
            config_keys => [ qw(payments_provider payments_mode payments_return_page payments_signature_tolerance
                    payments_rate_per_visitor_hour payments_rate_per_hour payments_keep_days payments_provider_timeout
                    payments_order_reference payments_order_amount payments_order_currency
                    payments_order_binding payments_handoff_binding payments_choices_binding
                    payments_confirm_binding payments_oversold_assign_to payments_confirm_notify
                    payments_link_binding payments_pay_page
                    payments_provider_id payments_journal_id payments_payment_method_line_id) ],

            # NO `storage`, deliberately, as the Odoo extension: lazysite/payments/
            # holds secrets and money records that a site package must not carry
            # to another site.

            # SM1158 S4: the page endpoint - a visitor starts a payment, the
            # provider's signed notice arrives, the return page asks what became
            # of it. It verifies its own caller and its webhook route is public
            # (ADR 0007, docs/SECURITY.md).
            endpoints => ['lazysite-pay.pl'],

            # SM1158: where the money goes and who holds the keys is authority of
            # its own, so its capability is its own (the Odoo extension's
            # manage_odoo is the precedent). Operator-only by default.
            capabilities => [qw(manage_payments)],

            hooks => hooks(),
        },

        actions => [ { id => 'status', label => 'Status', run => 'action', read => 1 }, ],
    };
}

# What this extension declares to core (SM1369 X2): the capability's metadata,
# three control-API actions with their handlers in the payload lib, and the
# refusal kind its answers carry. No MCP twin on any: setting a credential is an
# operator's act.
sub hooks {
    my $F   = JSON::PP::false();
    my $str = sub { { type => 'string' } };
    return {
        capability_info => {
            manage_payments => {
                section => 'Site',
                label   => 'Payments',
                title => 'Configure payments: the mode, the provider\'s secrets and the payment settings of the '
                    . 'payments extension.',
                grants => 'Set and clear the payments provider\'s secret key and webhook signing secret for the test '
                    . 'and the live mode (never read one back), and read the payments configuration and which '
                    . 'secrets are set, and read the payment attempts and the call record (never a secret, a token or an event body), and copy the extension\'s pay page into the site\'s own content. Where the money goes and who holds the keys is authority of its own, so '
                    . 'this is held by the operator group by default and given to no other.',
                unlocks => { ui => [ 'the payments extension\'s settings and Status (Extensions)', 'the Payments page: attempts, hand-off failures, flags and the call record (/manager/payments-attempts)' ] },
            },
        },

        api_actions => [
            { name => 'payments-status', handler => 'Lazysite::Payments::Actions::status',
                gate => ['manage_payments'], cookie_cap => 'manage_payments', params => [] },
            { name => 'payments-secret-set', handler => 'Lazysite::Payments::Actions::secret_set',
                gate => ['manage_payments'], cookie_cap => 'manage_payments', instance_wide => 1, mutates => 1,
                params => [
                    { name => 'mode', in => 'body', required => 1, note => 'test or live' },
                    { name => 'kind', in => 'body', required => 1, note => 'secret (the API key) or webhook (the signing secret)' },
                    { name => 'secret', in => 'body', required => 1 },
                ] },
            # SM1158 S6: one run of the hand-off to Odoo, by hand; the daemon's
            # payments-handoff job runs the same function every five minutes.
            { name => 'payments-handoff-run', handler => 'Lazysite::Payments::Actions::handoff_run',
                gate => ['manage_payments'], cookie_cap => 'manage_payments', instance_wide => 1, mutates => 1, params => [] },

# SM1158 S7: the operator's view, read-only. Attempts by state with filters, and the call record.
            { name => 'payments-list', handler => 'Lazysite::Payments::Actions::list',
                gate   => ['manage_payments'], cookie_cap => 'manage_payments',
                params => [
                    { name => 'state', in => 'query', note => 'only attempts in this state: started, open, paid, processing, failed, expired or refused' },
                    { name => 'handoff', in => 'query', note => 'only attempts whose hand-off to Odoo is pending, done, failed or flagged, or none (not an Odoo order), or late (more than a day)' },
                    { name => 'flag', in => 'query', note => 'only attempts carrying this flag, such as amount-mismatch or second-payment' },
                    { name => 'order', in => 'query', note => 'only attempts for this order reference' },
                    { name => 'limit', in => 'query', note => 'attempts to list, 1 to 200 (default 50)' },
                    { name => 'offset', in => 'query', note => 'attempts to skip, for the next page' },
                ] },
            { name => 'payments-calls', handler => 'Lazysite::Payments::Actions::calls',
                gate   => ['manage_payments'], cookie_cap => 'manage_payments',
                params => [
                    { name => 'attempt', in => 'query', note => 'only the calls for this attempt id' },
                    { name => 'kind', in => 'query', note => 'only this kind: webhook, start, create, expire or handoff' },
                    { name => 'outcome', in => 'query', note => 'only this outcome' },
                    { name => 'limit', in => 'query', note => 'calls to list, 1 to 500 (default 100), newest first' },
                ] },
            # SM1158 S6 (ruling 338): what the settings offer the postings from.
            { name => 'payments-link', handler => 'Lazysite::Payments::Actions::pay_link',
                gate => ['manage_payments'], cookie_cap => 'manage_payments', instance_wide => 1, mutates => 1,
                params => [
                    { name => 'order', in => 'body', note => 'the quotation\'s name, such as S00042' },
                    { name => 'website', in => 'body', note => 'the Odoo website whose domain the link is on (default the first)' },
                ] },
# SM1587: copy the extension's pay page into the site's own content, to word it the site's way.
# Written through the manager's own page save; does nothing when a page is already there.
            { name => 'payments-pay-page-copy', handler => 'Lazysite::Payments::Pages::copy',
                gate => ['manage_payments'], cookie_cap => 'manage_payments', instance_wide => 1, mutates => 1, params => [] },
            { name => 'payments-choices', handler => 'Lazysite::Payments::Actions::choices',
                gate => ['manage_payments'], cookie_cap => 'manage_payments', params => [] },
            { name => 'payments-postings-set', handler => 'Lazysite::Payments::Actions::postings_set',
                gate => ['manage_payments'], cookie_cap => 'manage_payments', instance_wide => 1, mutates => 1,
                params => [
                    { name => 'payment_method_line_id', in => 'body', required => 1, note => 'a method line payments-choices offered; its payment provider is the one set' },
                    { name => 'journal_id', in => 'body', required => 1, note => 'the journal of that method line' },
                ] },
            { name => 'payments-secret-clear', handler => 'Lazysite::Payments::Actions::secret_clear',
                gate => ['manage_payments'], cookie_cap => 'manage_payments', instance_wide => 1, mutates => 1,
                destructive => 1,
                params      => [
                    { name => 'mode', in => 'body', required => 1, note => 'test or live' },
                    { name => 'kind', in => 'body', required => 1, note => 'secret or webhook' },
                ] },
        ],

# SM1158 S7: the operator's Payments page - attempts by state, hand-off failures, flags and the
# last webhook per mode - is the extension's own manager page (as the Odoo extension's), served at
# /manager/payments-attempts to a holder of manage_payments and linked from its card.
        panels => [ { page => 'attempts.md', label => 'Payments', cap => 'manage_payments' } ],

# SM1587: the pay page a staff link opens ships with this extension (pages/pay.md in the payload)
# and is served, while the extension is on, at the path payments_pay_page names (default /pay). A
# page of the site's own at that path wins.
# SM1589: the path is read from lazysite/payments.conf, which core watches to keep the answer.
        site_pages => [ { page => 'pay.md', path => 'Lazysite::Payments::Pages::pay_path', depends => ['payments.conf'] } ],

   # SM1369 X5 (H-4): the endpoint is held to the request kit by t/lint/351.
   # SM1515 R1: it is warm - the pool's front door hands it to its warm-fork parent, the
   # payments-endpoint service below, when one is listening - and the parent compiles what
   # the start and the webhook load on the way (the provider module, which loads its
   # transport at the call, and LWP, TLS and the hashing under it). A child is forked per
   # request, so no connection is shared: only the compile is held.
        endpoints => [
            { script => 'lazysite-pay.pl', warm => 1,
                preload => [ qw(Lazysite::Payments::Stripe LWP::UserAgent LWP::Protocol::https IO::Socket::SSL
                        Net::SSLeay HTTP::Request JSON::PP Digest::SHA) ] },
        ],

# SM1515 R1: the endpoint's warm-fork parent, run by lazysited behind a one-rule pool (the front door; the split templates do not route it)
# extension's), by the generic launcher.
        services => [
            { name => 'payments-endpoint', wanted => 'Lazysite::Daemon::Service::PaymentsEndpoint::wanted',
                run => 'Lazysite::Daemon::Service::PaymentsEndpoint::run' },
        ],

# SM1369 X6 (H-6), n962: what `lazysite check` says of the extension - one line, whether the
# hand-off can run (the Odoo service credential is set). It asks Odoo nothing.
        checks => ['Lazysite::Payments::Check::run'],

        # The payments-config kind: the configured provider is not one this
        # extension has, a fault in the config to be fixed there.
        # SM1158 S5: `changed` (the quotation is not the one the visitor saw) and
        # `not-payable` (Odoo says the order cannot be paid) are the start's own.
        refusal_kinds => { 'payments-config' => '503 Service Unavailable', 'changed' => '409 Conflict', 'not-payable' => '409 Conflict' },
    };
}

sub run {
    my (@argv) = @_;
    my %opt;
    for my $i ( 0 .. $#argv ) {
        $opt{describe} = 1 if $argv[$i] eq '--describe';
        $opt{status} = 1 if $argv[$i] eq '--action' && ( $argv[ $i + 1 ] // '' ) eq 'status';
        $opt{status}  = 1                     if $argv[$i] eq '--scan';
        $opt{docroot} = $argv[ $i + 1 ] // '' if $argv[$i] eq '--docroot';
    }
    if ( $opt{describe} ) {
        print encode_json( describe() );
        return 0;
    }
    if ( $opt{status} ) {
        print encode_json( status( $opt{docroot} // $ENV{DOCUMENT_ROOT} // '' ) );
        return 0;
    }
    print encode_json( { ok => 0, error => 'usage: --describe | --action status --docroot DIR' } );
    return 1;
}

# What an operator needs before trusting it: is the configuration sound, and
# which of the four secrets are set. REPORTS, never repairs, and never shows a key.
sub status {
    my ($docroot) = @_;
    my %out       = ( ok => 1 );
    my $have      = eval { require Lazysite::Payments::Actions; 1 };
    unless ($have) {
        $out{message} = 'Payments: the lazysite modules could not be loaded';
        return \%out;
    }
    my $s = Lazysite::Payments::Actions::status( {}, { docroot => $docroot } );
    $out{has_secret} = $s->{has_secret};
    $out{config}     = $s->{config};
    my $problem = $s->{config}{problem};
    my $set     = 0;
    $set += grep { $_ } map { values %$_ } values %{ $s->{has_secret} || {} };
    $out{message} = 'Payments: '
        . ( $problem ? "the configuration is faulty - $problem" : "mode $s->{mode}, provider $s->{provider}, $set of 4 secrets set" );
    return \%out;
}

1;

package Lazysite::Payments::Handoff;

# SM1158 S6: THE HAND-OFF TO ODOO, run by the daemon's `payments-handoff` job
# (every five minutes), never inside a request: the webhook answers the provider
# at once and Odoo being down cannot make the provider resend.
#
# A run does two things, in this order:
#
#   1. THE SWEEP (SM1531, T22). An attempt left `open` past the time a payment
#      event is expected is brought to what the PROVIDER says (its session is
#      read), through the same apply the webhook uses. A paid event that was lost
#      altogether is found here.
#   2. THE HAND-OFF. Each paid attempt whose Odoo order and version are known and
#      whose hand-off is pending or failed and due: the payment's facts are read
#      from the PROVIDER (a webhook is a trigger, never the evidence), and
#      pay.record is called (OOM pay-48) with every field it takes, the site's
#      postings and provider id from its configuration (no default), and the
#      payment's provider id.
#
# WHAT THE ANSWER DECIDES (Lazysite::Payments::Oom::record):
#   recorded  -> `done`. An answer that says Odoo has it already is `done`.
#   person    -> `flagged`, with the reason. `changed`, `conflict` and
#                `amount-mismatch` are NEVER retried: money was taken for
#                something Odoo does not hold, and a person decides.
#   config    -> `flagged`, kind `config`, with the reason, the setting to fix and
#                what to change. The site's or Odoo's set-up is wrong (not-permitted,
#                no-provider, provider-disabled, no-payment-method,
#                postings-mismatch ...): every payment meets the same refusal, so it
#                is NEVER retried and it is logged ERROR, naming the setting, each time
#                it is met. A person fixes the setting once; the flagged payments are
#                the ones to hand over again.
#   retry     -> `failed`, retried at 5 minutes, 15 minutes, an hour, then hourly,
#                for THREE DAYS from the payment; after that `flagged` with
#                `retries-exhausted` and the last reason. Retrying is safe: the
#                operation is idempotent on the payment's provider id.
# An attempt whose hand-off is not done is kept by the prune however old it is.
use strict;
use warnings;
use Lazysite::Util               qw(log_event);
use Lazysite::Payments::Config   ();
use Lazysite::Payments::Keys     ();
use Lazysite::Payments::Money    ();
use Lazysite::Payments::Oom      ();
use Lazysite::Payments::Provider ();
use Lazysite::Payments::Record   ();

our $RETRY_WINDOW = 3 * 86400;   # how long a failed hand-off is retried
our $NOTICE_AFTER = 86400;       # after this long a hand-off not done is named in the log
our @BACKOFF      = ( 300, 900, 3600 );    # then hourly
our $PER_RUN      = 25;                    # attempts handed off in one run

sub backoff { my ($n) = @_; return $BACKOFF[ $n - 1 ] // 3600 }

# run( docroot => D [, now => N] ) -> { ok, detail => { swept, due, done, retried, flagged } }
sub run {
    my (%o)     = @_;
    my $docroot = $o{docroot} // '';
    my $now     = $o{now}     // time;
    require Lazysite::Paths;
    my $lz = Lazysite::Paths::lazysite_dir($docroot);
    my ( $cfg, $why ) = Lazysite::Payments::Config::load($lz);
    return { ok => 0, error => "the payments configuration is faulty: $why" } unless $cfg;
    my ( $class, $pwhy ) = Lazysite::Payments::Provider::class_for( $cfg->{payments_provider} );
    return { ok => 0, error => "the payments provider is not usable: $pwhy" } unless $class;
    my %n = ( swept => 0, due => 0, done => 0, retried => 0, flagged => 0 );

    # 1. the sweep
    if ( $class->can('retrieve_session') ) {
        my $before = scalar @{ Lazysite::Payments::Record::open_unsettled( $lz, now => $now ) };
        my $left = Lazysite::Payments::Record::reconcile_open( $lz, now => $now, ask => sub { _ask( $lz, $class, $_[0] ) } );
        $n{swept} = $before - $left;
    }

    # 2. the hand-off
    my $due = $class->can('handoff_fields') ? Lazysite::Payments::Record::handoff_due( $lz, now => $now ) : [];
    $n{due} = scalar @$due;
    splice @$due, $PER_RUN if @$due > $PER_RUN;
    for my $att (@$due) {
        my $r = hand_off( $docroot, $lz, $cfg, $class, $att, now => $now );
        $n{ $r->{result} }++ if exists $n{ $r->{result} };
    }

    # Named, so a payment nobody has told Odoo of is not silent: past a day.
    my ($all) = Lazysite::Payments::Record::all_attempts($lz);
    my @late = grep {
        $_->{state} eq 'paid' && defined $_->{order_version} && ref $_->{handoff} eq 'HASH'
            && ( $_->{handoff}{state} // '' ) ne 'done' && ( $_->{handoff}{since} // $_->{updated} // $now ) < $now - $NOTICE_AFTER
    } @$all;
    log_event( 'WARN', 'payments', 'payments taken more than a day ago that Odoo has not been told of',
        count => scalar @late, attempts => join( ',', map { $_->{id} } @late[ 0 .. ( $#late < 19 ? $#late : 19 ) ] ) ) if @late;
    return { ok => 1, detail => \%n };
}

# The provider's read of an attempt's session, in the mode the attempt was made in.
sub _ask {
    my ( $lz, $class, $att ) = @_;
    my ( $key, $st ) = Lazysite::Payments::Keys::get( $lz, $class, $att->{mode}, 'secret' );
    return { ok => 0, kind => 'no-key' } unless defined $key;
    return $class->retrieve_session( invoke_mode => 'scheduled', mode => $att->{mode}, secret => $key, session => $att->{session_id} );
}

# One attempt's hand-off. { result => done | retried | flagged | held, reason }
sub hand_off {
    my ( $docroot, $lz, $cfg, $class, $att, %o ) = @_;
    my $now = $o{now} // time;
    my $id  = $att->{id};

    my $fail = sub {    # a try that did not end it: retried, or out of time
        my ($reason) = @_;
        my $result;
        Lazysite::Payments::Record::handoff_update(
            $lz, $id,
            sub {
                my ( $h, $r ) = @_;

                # `since` is when the payment was taken: the attempt's own time when
                # it was paid, noted at the first try, and the three days count from it.
                my $since = $h->{since} // $r->{updated} // $now;
                my $n     = ( $h->{attempts} // 0 ) + 1;
                if ( $now - $since > $RETRY_WINDOW ) {
                    $result = 'flagged';
                    return { %$h, state => 'flagged', since => $since, attempts => $n, reason => 'retries-exhausted', last => $reason, at => $now };
                }
                $result = 'retried';
                return { %$h, state => 'failed', since => $since, attempts => $n, last => $reason, next => $now + backoff($n), at => $now };
            },
            now => $now
        );
        return { result => $result // 'held', reason => $reason };
    };
    my $flag = sub {    # for a person: never retried
        my ($reason) = @_;
        Lazysite::Payments::Record::handoff_update( $lz, $id,
            sub { my ($h) = @_; return { %$h, state => 'flagged', attempts => ( $h->{attempts} // 0 ) + 1, reason => $reason, at => $now } }, now => $now );
        log_event( 'WARN', 'payments', 'a payment is flagged for a person: Odoo cannot take it', attempt => $id, order => $att->{order_ref}, reason => $reason );
        return { result => 'flagged', reason => $reason };
    };

    my $config = sub {    # the set-up is wrong for every payment: never retried, the setting named
        my ($r) = @_;
        Lazysite::Payments::Record::handoff_update( $lz, $id,
            sub {
                my ($h) = @_;
                return { %$h, state => 'flagged', kind => 'config', attempts => ( $h->{attempts} // 0 ) + 1, reason => $r->{reason},
                    setting => $r->{setting}, message => $r->{message}, at => $now };
            },
            now => $now );
        log_event( 'ERROR', 'payments', 'payments cannot be recorded in Odoo until a setting is fixed: ' . $r->{message},
            attempt => $id, order => $att->{order_ref}, reason => $r->{reason}, setting => $r->{setting} );
        return { result => 'flagged', reason => $r->{reason} };
    };

    # What is not in place is the site's to fix, and the payment waits for it.
    return $fail->('no-handoff-binding') unless defined $cfg->{payments_handoff_binding};
    my $miss = Lazysite::Payments::Config::missing_postings($cfg);
    return $fail->( 'no-' . $miss->[0] ) if @$miss;
    return $flag->('no-payment-id') unless defined $att->{payment_id};

    my ( $key, $kst ) = Lazysite::Payments::Keys::get( $lz, $class, $att->{mode}, 'secret' );
    return $fail->("secret-$kst") unless defined $key;
    my $p = $class->retrieve_payment( invoke_mode => 'scheduled', mode => $att->{mode}, secret => $key, payment => $att->{payment_id} );
    return $fail->( 'provider-' . ( $p->{kind} // 'refused' ) ) unless $p->{ok};
    return $fail->('not-succeeded') unless ( $p->{status} // '' ) eq 'succeeded';
    return $flag->('mode-mismatch') if ( $p->{livemode} ? 'live' : 'test' ) ne $att->{mode};

    my $amount = Lazysite::Payments::Money::to_decimal( $p->{amount}, $p->{currency} );
    return $flag->('currency') unless defined $amount;
    my %f = ( order => $att->{order_ref}, version => $att->{order_version}, amount => $amount, currency => $p->{currency},
        session => $att->{session_id}, facts => $p );
    if ( defined $p->{fee} ) {
        my ( $fee, $net ) = map { Lazysite::Payments::Money::to_decimal( $p->{$_}, $p->{fee_currency} ) } qw(fee net);
        return $flag->('currency') unless defined $fee && defined $net;
        @f{qw(fee fee_currency net)} = ( $fee, $p->{fee_currency}, $net );
    }
    if ( defined $p->{paid_at} && $p->{paid_at} =~ /\A[0-9]{1,12}\z/ ) {
        my @t = gmtime $p->{paid_at};
        $f{paid_at} = sprintf '%04d-%02d-%02dT%02d:%02d:%02dZ', $t[5] + 1900, $t[4] + 1, @t[ 3, 2, 1, 0 ];
    }
    my $fields = $class->handoff_fields( %f,
        provider_id => $cfg->{payments_provider_id} + 0,
        postings => { journal_id => $cfg->{payments_journal_id} + 0, payment_method_line_id => $cfg->{payments_payment_method_line_id} + 0 } );

    my $r = Lazysite::Payments::Oom::record( $docroot, $cfg->{payments_handoff_binding}, $fields, mode => 'scheduled' );
    if ( $r->{ok} ) {
        Lazysite::Payments::Record::handoff_update( $lz, $id,
            sub { my ($h) = @_; return { %$h, state => 'done', attempts => ( $h->{attempts} // 0 ) + 1, at => $now, answered => $r->{outcome}, ( $r->{repeat} ? ( repeat => 1 ) : () ) } },
            now => $now );
        return { result => 'done' };
    }
    return $config->($r) if $r->{kind} eq 'config';
    return $flag->( $r->{reason} // 'refused' ) if $r->{kind} eq 'person';
    return $fail->( $r->{reason} // 'retry' );
}

1;

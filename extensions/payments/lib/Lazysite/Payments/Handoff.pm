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
#      pay.settle is called (boom 0.51, pay pack 1.1.0; ruling 353) with every field
#      pay.record took, the site's postings and provider id from its configuration
#      (no default), the payment's provider id, and the order's access token that was
#      kept with the attempt. It runs as the Odoo service credential alone and plans and
#      applies in one call. AN ATTEMPT WITH NO STORED TOKEN (made under 0.17.11, or a
#      start that had none) IS NOT SENT: it is held (`flagged`, reason `no-access-token`)
#      to be recorded in Odoo by hand, as ruling 353 says.
#
# WHAT THE ANSWER DECIDES (Lazysite::Payments::Oom::record):
#   recorded  -> `done`. An answer that says Odoo has it already is `done`
#                (`created` 1 or 0 alike).
#   person    -> `flagged`, with the reason and a sentence for the operator. `changed`,
#                `conflict`, `amount-mismatch` and `not-found` are NEVER retried: money was
#                taken for something Odoo does not hold, and a person decides. `usage` is a
#                bug of ours: the same, and logged at ERROR. The token is never in a reason,
#                a message or a log line.
#   unknown   -> an apply that is not ok and lists a change as unknown is `retry` (reason
#                `unknown-change`): the same call is made again at the retry schedule below,
#                bounded by its three days. pay.settle never makes a second transaction.
#   config    -> `flagged`, kind `config`, with the reason, the setting to fix and
#                what to change. The site's or Odoo's set-up is wrong (not-permitted,
#                no-provider, provider-disabled, no-payment-method,
#                postings-mismatch ...): every payment meets the same refusal, so it
#                is logged ERROR, naming the setting, each time it is met, and is not
#                retried at the retry schedule. The payment is taken, though, and
#                pay.record is idempotent on the PaymentIntent, so a config-flagged
#                hand-off is tried again HOURLY for at most SEVEN DAYS (`config_next`):
#                the operator fixes the setting once, and the next try records the
#                payment and clears the flag. After seven days `config_gave_up` and a
#                WARN: a person must record the payment in Odoo.
#   retry     -> `failed`, retried at 5 minutes, 15 minutes, an hour, then hourly,
#                for THREE DAYS from the payment; after that `flagged` with
#                `retries-exhausted` and the last reason. Retrying is safe: the
#                operation is idempotent on the payment's provider id.
#   recorded, not yet posted: Odoo's cron posts the payment (usually within ten
#                minutes) and pay.record reports `post_processed`. The hand-off is
#                `done` at once, with `posted` 0; this job then asks again by calling
#                pay.record with the same PaymentIntent, which answers `recorded`
#                with the current value: at 15 minutes, then hourly, until `posted`
#                is 1 or a day has gone by (`post_window`). After the day it stops
#                and logs a WARN, because Odoo's post-processing cron is not running.
#                Nothing waits for it: the attempt, its return page and the done are
#                the site's own record, and the posting and the order's confirmation
#                are Odoo's.
# An attempt whose hand-off is not done is kept by the prune however old it is.
use strict;
use warnings;
use Time::HiRes                  ();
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
our $POST_WINDOW = 86400; # how long a recorded payment is asked again whether Odoo has posted it
our @POST_POLL     = ( 900, 3600 );  # then hourly
our $CONFIG_EVERY  = 3600;           # a config-flagged hand-off is tried again this often
our $CONFIG_WINDOW = 7 * 86400;      # ... for this long, from its first refusal
our $PER_RUN       = 25;             # attempts handed off in one run
our $CONFIRM_TRIES = 3; # SM1480: the stock check at paid is tried this often when Odoo does not answer
our $NOTICE_PER_RUN = 10;    # notices of a late hand-off one run may send
our $CALL_KIND = 'handoff'; # the call record's kind for a hand-off's try (payments-calls kind=handoff)

our $ABANDON_GUARD = 25 * 86400; # SM1480 A4: a paid attempt Odoo has not been told of for this long is at risk of shop.abandoned (30 days)

# The paid attempts whose hand-off is not done and is older than the guard (the same lateness as above).
sub abandon_risk {
    my ( $all, $now ) = @_;
    return grep { Lazysite::Payments::Record::handoff_late( $_, $now, $ABANDON_GUARD ) } @{ $all || [] };
}

sub backoff   { my ($n) = @_; return $BACKOFF[ $n - 1 ]   // 3600 }
sub post_poll { my ($n) = @_; return $POST_POLL[ $n - 1 ] // 3600 }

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
        my $left = Lazysite::Payments::Record::reconcile_open( $lz, now => $now, ask => sub { _ask( $lz, $class, $_[0], $cfg ) } );
        $n{swept} = $before - $left;
    }

    # 2. the hand-off
    my $due = $class->can('handoff_fields') ? Lazysite::Payments::Record::handoff_due( $lz, now => $now ) : [];
    $n{due} = scalar @$due;
    splice @$due, $PER_RUN if @$due > $PER_RUN;
    for my $att (@$due) {
        my $r = _one( $docroot, $lz, $cfg, $class, $att->{id}, $now );
        $n{ $r->{result} }++ if exists $n{ $r->{result} };
    }

    # Named, so a payment nobody has told Odoo of is not silent: past a day.
    my ($all) = Lazysite::Payments::Record::all_attempts($lz);
    my @late = grep { Lazysite::Payments::Record::handoff_late( $_, $now, $NOTICE_AFTER ) } @$all;
    log_event( 'WARN', 'payments', 'payments taken more than a day ago that Odoo has not been told of',
        count => scalar @late, attempts => join( ',', map { $_->{id} } @late[ 0 .. ( $#late < 19 ? $#late : 19 ) ] ) ) if @late;
    _notify_late( $docroot, $lz, $now, \@late ) if @late;

# SM1480 decision 7 (ruling 372, A4): Odoo's shop.abandoned cancels a quotation untouched for 30 days
# that carries no payment, and an attempt still `flagged` has none in Odoo (pay.settle never made it).
# Five days before that, the log names the attempts it could happen to. Nothing is stopped: a person decides.
    my @risk = abandon_risk( $all, $now );
    log_event( 'WARN', 'payments', 'a payment was taken that Odoo has not been told of, and shop.abandoned may cancel its order within five days',
        count => scalar @risk, attempts => join( ',', map { $_->{id} } @risk[ 0 .. ( $#risk < 19 ? $#risk : 19 ) ] ) ) if @risk;
    return { ok => 1, detail => \%n };
}

# SM1158 S7: THE BELL. A payment taken more than a day ago that Odoo has not been told of is one
# notice to the operator, naming the order and the attempt, once (the attempt records that it was
# told: `handoff.notified`), through the manager's own notice store (Lazysite::Notify) and whatever
# endpoints the site routes `service-degraded` to. The cause is on the Payments page; the notice
# carries no secret and no reason text of Odoo's. At most $NOTICE_PER_RUN a run.
sub _notify_late {
    my ( $docroot, $lz, $now, $late ) = @_;
    require Lazysite::Notify;
    my $told = 0;
    for my $att (@$late) {
        next if defined $att->{handoff}{notified};
        last if $told >= $NOTICE_PER_RUN;
        my $message = sprintf 'A card payment for order %s (attempt %s) was taken more than a day ago and Odoo has not been told of it. Open the Payments page to see why.',
            $att->{order_ref}, $att->{id};
        next unless Lazysite::Notify::notify( $docroot, { type => 'service-degraded', message => $message, url => '/manager/payments-attempts' } );
        $told++;
        my $updated = $att->{updated};    # kept as the day's start when no try noted one
        Lazysite::Payments::Record::update(
            $lz, $att->{id},
            sub {
                my ($r) = @_;
                return 0 unless ref $r->{handoff} eq 'HASH';
                $r->{handoff}{since} //= $updated // $now;
                $r->{handoff}{notified} = $now;
                return 1;
            },
            now => $now
        );
    }
    return $told;
}

# run_attempt( docroot => D, attempt => ID [, now => N] ) -> { ok, result }
# SM1158: ONE ATTEMPT'S HAND-OFF ON DEMAND. The webhook that records a payment as paid starts
# this for that attempt in a process of its own (never inside the request that answers the
# provider), so Odoo is told within seconds and not at the job's next turn. It is the job's
# own step for one attempt - the same lock, the same due test, the same retries - so an attempt
# that fails here is `failed` with its `next` set and the job retries it as it would any other,
# and the job stays the catch-up for whatever this missed. `result` is what hand_off says
# (done, retried, flagged, held), `busy` when another run holds the attempt, `skipped` when its
# turn has not come or it is not one that is handed off.
sub run_attempt {
    my (%o) = @_;
    my $docroot = $o{docroot} // '';
    require Lazysite::Paths;
    my $lz = Lazysite::Paths::lazysite_dir($docroot);
    my ( $cfg, $why ) = Lazysite::Payments::Config::load($lz);
    return { ok => 0, error => "the payments configuration is faulty: $why" } unless $cfg;
    my ( $class, $pwhy ) = Lazysite::Payments::Provider::class_for( $cfg->{payments_provider} );
    return { ok => 0, error => "the payments provider is not usable: $pwhy" } unless $class;
    my $r = _one( $docroot, $lz, $cfg, $class, $o{attempt}, $o{now} // time );
    return { ok => 1, %$r };
}

# One attempt, under its hand-off lock, read afresh and asked whether its turn has come.
sub _one {
    my ( $docroot, $lz, $cfg, $class, $id, $now ) = @_;
    my $t0 = Time::HiRes::time();
    my $lock = Lazysite::Payments::Record::handoff_lock( $lz, $id ) or return { result => 'busy' };
    my ($att) = Lazysite::Payments::Record::get( $lz, $id );
    my $r =
        $att && $class->can('handoff_fields') && Lazysite::Payments::Record::handoff_is_due( $att, $now )
        ? hand_off( $docroot, $lz, $cfg, $class, $att, now => $now )
        : { result => 'skipped' };
    close $lock;

# SM1158 S7: the call the hand-off made, in the call record the operator reads (payments-calls)
    Lazysite::Payments::Record::record_call( $lz, kind => $CALL_KIND, phase => 'record', attempt => $id, provider => $att->{provider}, mode => $att->{mode},
        actor => 'job:payments-handoff', outcome => ( defined $r->{reason} ? "$r->{result}:$r->{reason}" : $r->{result} ), ms => int( 1000 * ( Time::HiRes::time() - $t0 ) ) )
        if $att && $r->{result} ne 'skipped';
    return $r;
}

# The provider's read of an attempt's session, in the mode the attempt was made in.
sub _ask {
    my ( $lz, $class, $att, $cfg ) = @_;
    my ( $key, $st ) = Lazysite::Payments::Keys::get( $lz, $class, $att->{mode}, 'secret' );
    return { ok => 0, kind => 'no-key' } unless defined $key;
    return $class->retrieve_session( timeout => $cfg->{payments_provider_timeout}, invoke_mode => 'scheduled', mode => $att->{mode}, secret => $key, session => $att->{session_id} );
}

# SM1480 decision 8, ruling 372 (item 3, plan B4 and B5): THE STOCK CHECKED AGAIN AT PAID.
#
# confirm_step( $docroot, $lz, $cfg, $att, $now [, $tries] ) -> the attempt's `handoff.confirm` record, or undef
# when the site has no payments_confirm_binding (nothing is called and nothing is recorded: the hand-off is as it
# was). It is called once, straight after pay.settle answered `recorded`, and the record it returns is what
# makes it once: a hand-off whose `confirm` is set never calls the confirm operation again except to retry a lost
# answer.
#
#   done        enough stock: confirmed
#   already     (shop.confirm_paid) Odoo's post-processing cron confirmed the order first: it was not confirmed
#               again, and the stock was read as Odoo reserved it (`confirmed_now` 0). Nothing was cancelled
#   oversold    confirmed (or found confirmed) and FLAGGED (`flagged` 1 when staff were given an activity, 0 and
#               `flag_note` when Odoo refused it; `already_flagged` when a repeat found the activity made); `short`
#               names the variants and how much each falls short. Nothing is cancelled, refunded or voided:
#               decision 8
#   not-draft   (shop.confirm only) the cron confirmed the order first, so the stock was not checked again at paid
#   flagged     the call is refused for the site's set-up (`config`, the setting named) or for a person to settle;
#               never retried at the schedule
#   retry       the answer was lost or Odoo is unreachable: asked again at the hand-off's backoff, at most 3 times
#   skipped     no call was made: `no-order-id` (shop.confirm only: an attempt made before the id was kept, or a
#               pay link's), `signed-in` (shop.confirm only: a customer's basket) or `no-access-token`
#
# THE SERVICE-LOGIN PATH (ruling 372 item 3). The binding runs shop.confirm_paid (boom 0.63), which is for no person:
# it takes the order by NAME and its token, for a guest's basket, a signed-in customer's basket (the token pay.payable
# returned is on the attempt) and an order the cron confirmed first, so none of those is skipped. A site still on boom
# 0.62 has a binding for shop.confirm, which acts for a person and so keeps its limits: a guest's basket only, by the
# integer order id, and an order the cron confirmed first is `not-draft`.
sub confirm_step {
    my ( $docroot, $lz, $cfg, $att, $now, $tries ) = @_;
    return undef unless defined $cfg->{payments_confirm_binding};
    my $id   = $att->{id};
    my $skip = sub {
        my ($why) = @_;
        log_event( 'WARN', 'payments', "the stock was not checked again at paid: $why", attempt => $id, order => $att->{order_ref} ) if $why eq 'no-order-id';
        return { state => 'skipped', reason => $why, at => $now };
    };
    my $paid = ( Lazysite::Payments::Oom::confirm_operation( $docroot, $cfg->{payments_confirm_binding} ) // 'shop.confirm_paid' ) eq 'shop.confirm_paid';
    unless ($paid) {
        return $skip->('signed-in') if ( $att->{actor} // '' ) =~ /\Aaccount:/;
        return $skip->('no-order-id') unless defined $att->{order_id} && !ref $att->{order_id} && $att->{order_id} =~ /\A[1-9][0-9]{0,17}\z/;
    }
    return $skip->('no-order-id') unless defined $att->{order_ref} && !ref $att->{order_ref} && $att->{order_ref} =~ /\A[\x21-\x7e]{1,128}\z/;
    return $skip->('no-access-token') unless Lazysite::Payments::Record::valid_token( $att->{access_token} );

    my %e = $paid
        ? ( order => $att->{order_ref}, access_token => $att->{access_token} )
        : ( order => $att->{order_id} + 0, access_token => $att->{access_token}, paid => 1 );
    $e{assign_to} = $cfg->{payments_oversold_assign_to} if defined $cfg->{payments_oversold_assign_to} && length $cfg->{payments_oversold_assign_to};
    $e{notify} = 1 if Lazysite::Payments::Config::notify_on( $cfg->{payments_confirm_notify} );
    my $r = Lazysite::Payments::Oom::confirm( $docroot, $cfg->{payments_confirm_binding}, \%e, mode => 'scheduled' );
    my $n = ( $tries // 0 ) + 1;

    if ( $r->{ok} ) {
        my %c = ( state => $r->{outcome} eq 'oversold' ? 'oversold' : 'done', at => $now, flagged => $r->{flagged}, tries => $n );
        @c{qw(flag_note short notified confirmed_now already_flagged)} = @$r{qw(flag_note short notified confirmed_now already_flagged)};

# the cron confirmed the order first: nothing was confirmed again, and the stock was read as it stands
        if ( defined $c{confirmed_now} && !$c{confirmed_now} && $c{state} eq 'done' ) {
            $c{state} = 'already';
            log_event( 'INFO', 'payments', 'Odoo\'s cron confirmed the order before the payment was handed off: it was not confirmed again, and what Odoo reserved was read as it stands',
                attempt => $id, order => $att->{order_ref} );
        }
        delete @c{ grep { !defined $c{$_} } keys %c };
        log_event( 'WARN', 'payments',
            'an order was paid for and is oversold: Odoo confirmed it and ' . ( $r->{flagged} ? 'flagged it for staff' : 'could NOT flag it for staff, so a person must look at it in Odoo' ),
            attempt => $id, order => $att->{order_ref}, lines => scalar @{ $r->{short} || [] } ) if $c{state} eq 'oversold';
        return \%c;
    }
    if ( $r->{kind} eq 'not-draft' ) {
        log_event( 'WARN', 'payments', 'Odoo\'s cron confirmed the order before the stock was checked again at paid: it was not re-checked and nothing can be done here',
            attempt => $id, order => $att->{order_ref} );
        return { state => 'not-draft', at => $now, tries => $n };
    }
    if ( $r->{kind} eq 'config' || $r->{kind} eq 'person' ) {
        log_event( 'ERROR', 'payments', 'the stock could not be checked again at paid until a setting is fixed: ' . $r->{message},
            attempt => $id, order => $att->{order_ref}, reason => $r->{reason}, ( defined $r->{setting} ? ( setting => $r->{setting} ) : () ) );
        return { state => 'flagged', kind => $r->{kind}, reason => $r->{reason}, at => $now, tries => $n,
            ( defined $r->{setting} ? ( setting => $r->{setting} ) : () ), message => $r->{message} };
    }
    if ( $n >= $CONFIRM_TRIES ) {
        log_event( 'WARN', 'payments', 'the stock could not be checked again at paid: Odoo did not answer, and the attempt is given up on',
            attempt => $id, order => $att->{order_ref}, reason => $r->{reason} );
        return { state => 'gave-up', reason => $r->{reason}, at => $now, tries => $n };
    }
    return { state => 'retry', reason => $r->{reason}, at => $now, tries => $n, next => $now + backoff($n) };
}

# A confirm that was `retry`, tried again on its own (its answer was lost). The same step; the result replaces the record.
sub confirm_again {
    my ( $docroot, $lz, $cfg, $att, $now ) = @_;
    my $prev = $att->{handoff}{confirm};
    my $cs = confirm_step( $docroot, $lz, $cfg, $att, $now, $prev->{tries} ) // { state => 'skipped', reason => 'no-binding', at => $now };
    Lazysite::Payments::Record::handoff_update( $lz, $att->{id},
        sub {
            my ( $h, $rec ) = @_;
            my %h         = ( %$h, confirm => $cs );
            my $following = defined $h{posted} && !$h{posted} && !$h{post_gave_up};
            delete $rec->{access_token} unless $following || $cs->{state} eq 'retry';
            return \%h;
        },
        now => $now );
    return { result => 'polled' };
}

# One attempt's hand-off. { result => done | retried | flagged | held, reason }
sub hand_off {
    my ( $docroot, $lz, $cfg, $class, $att, %o ) = @_;
    my $now = $o{now} // time;
    my $id  = $att->{id};

# A hand-off that is `done` and not yet posted is asked again, to read post_processed. Whatever
# stops that try changes nothing but the time of the next one: the hand-off stays done.
    my $poll  = ( $att->{handoff}{state} // '' ) eq 'done';
    my $later = sub {
        my ($reason) = @_;
        Lazysite::Payments::Record::handoff_update( $lz, $id,
            sub {
                my ($h) = @_;
                my %h = ( %$h, post_tries => ( $h->{post_tries} // 0 ) + 1, post_last => $reason );
                if ( $now - ( $h{post_since} //= $now ) > $POST_WINDOW ) { delete $h{post_next}; $h{post_gave_up} = 1 }
                else { $h{post_next} = $now + post_poll( $h{post_tries} + 1 ) }
                return \%h;
            },
            now => $now );
        return { result => 'held', reason => $reason };
    };

# A confirm whose answer was lost is asked again on its own: pay.settle is not called for it.
    return confirm_again( $docroot, $lz, $cfg, $att, $now )
        if $poll && ref $att->{handoff}{confirm} eq 'HASH' && ( $att->{handoff}{confirm}{state} // '' ) eq 'retry' && ( $att->{handoff}{confirm}{next} // 0 ) <= $now;

    my $clear = sub { my %h = %{ $_[0] }; delete @h{qw(kind setting message config_next config_since config_tries)}; return \%h };
    my $fail = sub {    # a try that did not end it: retried, or out of time
        my ($reason) = @_;
        return $later->($reason) if $poll;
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
                    delete $r->{access_token}; # never retried again: the secret is no longer needed
                    return { %{ $clear->($h) }, state => 'flagged', since => $since, attempts => $n, reason => 'retries-exhausted', last => $reason, at => $now };
                }
                $result = 'retried';
                return { %{ $clear->($h) }, state => 'failed', since => $since, attempts => $n, last => $reason, next => $now + backoff($n), at => $now };
            },
            now => $now
        );
        return { result => $result // 'held', reason => $reason };
    };
    my $flag = sub { # for a person: never retried. $o{message}: what the person is told; $o{bug}: ours, at ERROR
        my ( $reason, %o ) = @_;
        my $msg = defined $o{message} && !ref $o{message} && length $o{message} ? $o{message} : undef;
        if ( $poll && $o{bug} ) {
            log_event( 'ERROR', 'payments', 'a bug in the payments hand-off: Odoo refused what it was sent', attempt => $id, order => $att->{order_ref}, reason => $reason,
                ( defined $o{detail} ? ( detail => $o{detail} ) : () ) );
        }
        return $later->($reason) if $poll;
        Lazysite::Payments::Record::handoff_update( $lz, $id,
            sub {
                my ( $h, $r ) = @_;
                delete $r->{access_token}; # never retried: the secret is no longer needed
                return { %{ $clear->($h) }, state => 'flagged', attempts => ( $h->{attempts} // 0 ) + 1, reason => $reason, at => $now,
                    ( defined $msg ? ( message => $msg ) : () ) };
            },
            now => $now );
        log_event( $o{bug} ? 'ERROR' : 'WARN', 'payments',
            ( $o{bug} ? 'a bug in the payments hand-off: Odoo refused what it was sent' : 'a payment is flagged for a person: Odoo cannot take it' ),
            attempt => $id, order => $att->{order_ref}, reason => $reason,
            ( defined $msg ? ( message => $msg ) : () ), ( defined $o{detail} ? ( detail => $o{detail} ) : () ) );
        return { result => 'flagged', reason => $reason };
    };

    my $config = sub { # the set-up is wrong for every payment: never retried, the setting named
        my ($r) = @_;
        return $later->( $r->{reason} ) if $poll;
        my $gave_up;
        Lazysite::Payments::Record::handoff_update( $lz, $id,
            sub {
                my ( $h, $rec ) = @_;
                my %h = ( %$h, state => 'flagged', kind => 'config', attempts => ( $h->{attempts} // 0 ) + 1, reason => $r->{reason},
                    setting => $r->{setting}, message => $r->{message}, at => $now, config_tries => ( $h->{config_tries} // 0 ) + 1 );
                $h{config_since} //= $h{since} // $now;
                if ( $now - $h{config_since} > $CONFIG_WINDOW ) { delete $h{config_next}; $h{config_gave_up} = 1; $gave_up = 1; delete $rec->{access_token} }
                else { $h{config_next} = $now + $CONFIG_EVERY }
                return \%h;
            },
            now => $now );
        log_event( 'ERROR', 'payments', 'payments cannot be recorded in Odoo until a setting is fixed: ' . $r->{message},
            attempt => $id, order => $att->{order_ref}, reason => $r->{reason}, setting => $r->{setting} );
        log_event( 'WARN', 'payments', 'a payment was taken and Odoo has refused it for seven days: a person must record it in Odoo',
            attempt => $id, order => $att->{order_ref}, reason => $r->{reason}, setting => $r->{setting} ) if $gave_up;
        return { result => 'flagged', reason => $r->{reason} };
    };

    # What is not in place is the site's to fix, and the payment waits for it.
    return $fail->('no-handoff-binding') unless defined $cfg->{payments_handoff_binding};
    my $miss = Lazysite::Payments::Config::missing_postings($cfg);
    return $fail->( 'no-' . $miss->[0] ) if @$miss;
    return $flag->('no-payment-id') unless defined $att->{payment_id};

# Ruling 353: pay.settle needs the order's access token, which is kept with the attempt. One made
# under 0.17.11 has none and is not sent: it is recorded in Odoo by hand.
    return $flag->( 'no-access-token', message => 'this attempt holds no access token for the order (made before the token was kept), so pay.settle cannot take it: record the payment in Odoo by hand' )
        unless Lazysite::Payments::Record::valid_token( $att->{access_token} );

    my ( $key, $kst ) = Lazysite::Payments::Keys::get( $lz, $class, $att->{mode}, 'secret' );
    return $fail->("secret-$kst") unless defined $key;
    my $p = $class->retrieve_payment( timeout => $cfg->{payments_provider_timeout}, invoke_mode => 'scheduled', mode => $att->{mode}, secret => $key, payment => $att->{payment_id} );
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

    $fields->{access_token} = $att->{access_token}; # a secret: in this call's request alone, never a line or a message
    my $r = Lazysite::Payments::Oom::record( $docroot, $cfg->{payments_handoff_binding}, $fields, mode => 'scheduled' );
    undef $fields;
    if ( $r->{ok} ) {
        my $pp = $r->{post_processed};              # undef: the answer did not say

# SM1480 decision 8 (ruling 372, B4): the order is Odoo's now, and the stock is checked again at paid, once,
# while it is still a draft. A repeat poll of pay.settle never makes the call.
        my $cs = $poll ? undef : confirm_step( $docroot, $lz, $cfg, $att, $now );
        Lazysite::Payments::Record::handoff_update( $lz, $id,
            sub {
                my ( $h, $rec ) = @_;
                my %h = %{ $clear->($h) };
                delete @h{qw(post_next post_last)};
                delete $h{reason} if ( $h->{kind} // '' ) eq 'config';
                delete $h{config_gave_up};
                if ($poll) { $h{post_tries} = ( $h{post_tries} // 0 ) + 1 }
                else { %h = ( %h, state => 'done', attempts => ( $h{attempts} // 0 ) + 1, at => $now, answered => $r->{outcome}, ( $r->{repeat} ? ( repeat => 1 ) : () ) ) }
                if ( defined $pp ) {
                    $h{posted} = $pp ? 1 : 0;
                    $h{post_since} //= $now;
                    if    ($pp) { delete @h{qw(post_tries)} }
                    elsif ( $now - $h{post_since} > $POST_WINDOW ) {
                        $h{post_gave_up} = 1;
                        log_event( 'WARN', 'payments', "a payment is recorded in Odoo and a day later Odoo has not posted it: check that Odoo's post-processing cron is active",
                            attempt => $id, order => $att->{order_ref} );
                    }
                    else { $h{post_next} = $now + post_poll( ( $h{post_tries} // 0 ) + 1 ) }
                }

# The token is asked for again only while the posting is followed (each ask is a call of pay.settle).
                delete $rec->{access_token} unless ( defined $pp && !$pp && !$h{post_gave_up} ) || ( $cs && $cs->{state} eq 'retry' );
                $h{confirm} = $cs if $cs;
                return \%h;
            },
            now => $now );
        return { result => $poll ? 'polled' : 'done' };
    }
    return $config->($r) if $r->{kind} eq 'config';
    return $flag->( $r->{reason} // 'refused', message => $r->{message}, bug => $r->{bug}, detail => $r->{detail} ) if $r->{kind} eq 'person';
    return $fail->( $r->{reason} // 'retry' );
}

1;

package Lazysite::Payments::Record;

# SM1158 S3: THE RECORD. One file per ATTEMPT (a visitor pressing Pay once for
# one order) in lazysite/payments/attempts/<id>.json, written under that
# attempt's lock; one marker per provider EVENT in
# lazysite/payments/events/<provider>/<event id>; one fixed-field line per event
# and per call out in lazysite/payments/calls.jsonl; one `payment` line per state
# change in the shared audit trail.
#
# A file per attempt, as the Odoo plans are, and not the data extension's tables:
# a payment record is engine state, not site content. Like the secrets' store it
# is outside every site package (the descriptor declares no `storage`).
#
# IT HOLDS NO CARD DATA (none reaches the site) AND NO CUSTOMER NAME, EMAIL OR
# ADDRESS: the customer is Odoo's partner, and the provider's own record is the
# provider's. Never a provider's secret, a signature, or the body of an event, in
# a file or a line.
#
# THE ONE SECRET IT DOES HOLD (ruling 353, n962) is the Odoo order's `access_token`,
# kept in the attempt file so the hand-off can send it to `pay.settle`. It grants
# payment of that one order and nothing else. It is in the attempt file alone (mode
# 0660, as the file), never in an event marker, the call record, the audit trail or
# a log line; the status route returns a code and never the record. It is dropped
# from the file as soon as the hand-off no longer needs it (Handoff does that in the
# same change that ends the hand-off).
#
# IDEMPOTENCY IS KEYED ON THE PROVIDER'S EVENT ID, AND THE ATTEMPT'S OWN `events`
# LIST IS THE AUTHORITY FOR "ALREADY APPLIED" (SM1531, ruling 332). Applying an
# event begins with an exclusive create (O_CREAT|O_EXCL) of its marker, which the
# file system makes atomic. The marker is created PENDING and is made final only
# AFTER the attempt has been changed, under the attempt's lock, which is also
# where the event's id is looked for in the attempt's list. So a failed change
# removes the marker, and a crash between the marker and the change leaves a
# pending marker that the provider's resend does not take for "applied": it
# looks in the attempt, finds the event absent, and applies it. A marker with no
# `pending` key (one made before this) is final. Money is never lost to a
# marker written ahead of the work it stands for.
#
# THE STATE MACHINE. started -> open -> paid | processing | failed | expired, and
# `refused` when the start was refused before the provider was called. A state
# is moved only by an event or a start step that the table below allows; `paid`
# is reachable from every state a payment can be in (money taken is always
# recorded, even after a late `failed`), and nothing leaves `paid`.
use strict;
use warnings;
use Errno              qw(EEXIST);
use Fcntl              qw(:flock O_WRONLY O_CREAT O_EXCL);
use File::Path         qw(make_path);
use JSON::PP           ();
use Time::HiRes        ();
use Lazysite::Util     qw(log_event write_private_atomic secure_write_perms);
use Lazysite::Endpoint ();

my $ID       = qr/\A[0-9a-f]{32}\z/;
my $PROVIDER = qr/\A[a-z][a-z0-9]{0,15}\z/;
my $EVENT_ID = qr/\A[A-Za-z0-9_]{1,200}\z/;
my $ACTOR    = qr/\A(?:visitor:[0-9a-f]{16}|account:[A-Za-z0-9_.\@:-]{1,64})\z/;

our @STATES = qw(started open paid processing failed expired refused);

# The states each outcome may move an attempt FROM. Anything else is
# `out-of-order`: recorded, answered 200, and the attempt left as it is.
my %FROM = (
    open       => [qw(started)],
    refused    => [qw(started)],
    processing => [qw(started open)],
    failed     => [qw(started open processing)],
    expired    => [qw(started open processing)],
    paid       => [qw(started open processing failed expired)],
);

our $EVENTS_KEPT = 50;    # events one attempt's record lists

sub root         { my ($lz) = @_; return "$lz/payments" }
sub attempts_dir { my ($lz) = @_; return root($lz) . '/attempts' }
sub events_dir   { my ( $lz, $provider ) = @_; return root($lz) . "/events/$provider" }
sub calls_file   { my ($lz) = @_; return root($lz) . '/calls.jsonl' }

sub _mkdir {
    my ($dir) = @_;
    return 1 if -d $dir;
    my $old = umask 007;
    my $ok  = eval { make_path( $dir, { mode => 0770 } ); 1 };
    umask $old;
    return $ok && -d $dir ? 1 : 0;
}

sub valid_id { my ($id) = @_; return defined $id && !ref $id && $id =~ $ID ? 1 : 0 }

# ---- the state machine ------------------------------------------------------

# 1 when an attempt in state $from may move to state $to.
sub move_ok {
    my ( $from, $to ) = @_;
    return 0 unless defined $from && defined $to && $FROM{$to};
    return ( grep { $_ eq $from } @{ $FROM{$to} } ) ? 1 : 0;
}

# What the return page says of an attempt, as a CODE (the wording is the page's,
# SM1124): paid, processing, cancelled, expired, failed, refused or unknown.
# `cancelled` is the visitor's own word, a flag on the cancel link; it chooses
# `cancelled` over `processing` for an attempt the provider has not yet reported
# on (started or open), and it never changes the record.
sub page_code {
    my ( $rec, $cancelled ) = @_;
    return 'unknown' unless ref $rec eq 'HASH' && defined $rec->{state};
    my $s = $rec->{state};
    return $s if $s =~ /\A(?:paid|processing|failed|expired|refused)\z/;
    return $cancelled ? 'cancelled' : 'processing' if $s eq 'started' || $s eq 'open';
    return 'unknown';
}

# ---- the attempt ------------------------------------------------------------

# new_attempt( $lz, provider, mode, order_ref, amount, currency, actor [, now] )
#   -> ( $record, '' ) or ( undef, why ). State `started`.
sub new_attempt {
    my ( $lz, %a ) = @_;
    return ( undef, 'no provider' ) unless defined $a{provider} && $a{provider} =~ $PROVIDER;
    return ( undef, 'mode is test or live' ) unless defined $a{mode} && $a{mode} =~ /\A(?:test|live)\z/;
    return ( undef, 'no order reference' ) unless defined $a{order_ref} && $a{order_ref} =~ /\A[\x21-\x7e]{1,128}\z/;
    return ( undef, 'the amount must be whole minor units above zero' ) unless defined $a{amount} && $a{amount} =~ /\A[1-9][0-9]{0,11}\z/;
    return ( undef, 'the currency must be a three-letter code' ) unless defined $a{currency} && $a{currency} =~ /\A[A-Za-z]{3}\z/;
    return ( undef, 'the actor must be visitor:<hash> or account:<name>' ) unless defined $a{actor} && $a{actor} =~ $ACTOR;
    my $dir = attempts_dir($lz);
    return ( undef, 'the attempts directory cannot be made' ) unless _mkdir($dir);
    return ( undef, 'the order\'s version is v1: and a SHA-256' ) if defined $a{version} && $a{version} !~ /\Av1:[0-9a-f]{64}\z/;
    my $now = $a{now}                           // time;
    my $id = Lazysite::Endpoint::random_hex(16) // return ( undef, 'no random source on this host' );
    my %rec = (
        id => $id, provider => $a{provider}, mode => $a{mode}, order_ref => $a{order_ref},
        amount => $a{amount} + 0, currency => uc $a{currency}, actor => $a{actor},
        state  => 'started', events => [], flags => [], created => $now, updated => $now,
       # SM1158 S5 (ruling 332): the version of the quotation this attempt was started on.
        ( defined $a{version} ? ( order_version => $a{version} ) : () ),
      # ruling 353: the order's access token, for pay.settle; none when the start had none
        ( valid_token( $a{access_token} ) ? ( access_token => $a{access_token} ) : () ),
# SM1480 ruling 372 (A0): Odoo's integer id of the order, for the shop operations that take the id
        ( defined $a{order_id} && !ref $a{order_id} && $a{order_id} =~ /\A[1-9][0-9]{0,17}\z/ ? ( order_id => $a{order_id} + 0 ) : () ),
    );
    my ( $ok, $why ) = _write( $lz, \%rec );
    return ( undef, $why ) unless $ok;
    _audit( $lz, \%rec, undef, 'started', ip => $a{ip}, now => $now );
    return ( \%rec, '' );
}

# An order's access token as this record keeps it: visible ASCII, no space, 1 to 256.
sub valid_token { my ($t) = @_; return defined $t && !ref $t && $t =~ /\A[\x21-\x7e]{1,256}\z/ ? 1 : 0 }

# set_token( $lz, $id, $token ) -> ( $record, '' ) or ( undef, why ). Gives an attempt
# that has none (made before the token was kept) the token of the start that reused it.
sub set_token {
    my ( $lz, $id, $token ) = @_;
    return ( undef, 'not an access token' ) unless valid_token($token);
    return update( $lz, $id, sub { my ($r) = @_; return 0 if defined $r->{access_token}; $r->{access_token} = $token; return 1 } );
}

sub _file { my ( $lz, $id ) = @_; return attempts_dir($lz) . "/$id.json" }

# ( $record, 'ok' ), ( undef, 'absent' ), ( undef, 'unreadable' ). An id that is
# not 32 hex digits names nothing.
sub get {
    my ( $lz, $id ) = @_;
    return ( undef, 'absent' ) unless valid_id($id);
    my $f = _file( $lz, $id );
    open my $fh, '<:raw', $f or return ( undef, $!{ENOENT} ? 'absent' : 'unreadable' );
    local $/;
    my $raw = <$fh>;
    close $fh;
    my $rec = defined $raw ? eval { JSON::PP->new->decode($raw) } : undef;
    return ( undef, 'unreadable' ) unless ref $rec eq 'HASH' && ( $rec->{id} // '' ) eq $id;
    return ( $rec, 'ok' );
}

sub _write {
    my ( $lz, $rec ) = @_;
    my ( $ok, $why ) = write_private_atomic( _file( $lz, $rec->{id} ), JSON::PP->new->canonical->encode($rec) . "\n", 0660 );
    secure_write_perms( _file( $lz, $rec->{id} ), 0660 ) if $ok;
    return ( $ok, $why );
}

# update( $lz, $id, sub { my ($rec) = @_; ...mutate...; return 1 to save } [, now => N] )
#   -> ( $record, '' ) or ( undef, why ). The whole read-change-write is under the
# attempt's lock, so two processes changing one attempt are applied one after the
# other and neither's change is lost.
sub update {
    my ( $lz, $id, $cb, %o ) = @_;
    return ( undef, 'no such attempt' ) unless valid_id($id);
    my $lockf = attempts_dir($lz) . "/$id.lock";
    my $old   = umask 007;
    my $ok    = sysopen( my $lock, $lockf, O_WRONLY | O_CREAT, 0660 );
    umask $old;
    return ( undef, 'the attempt\'s lock cannot be taken' ) unless $ok;
    unless ( flock $lock, LOCK_EX ) { close $lock; return ( undef, 'the attempt\'s lock cannot be taken' ) }
    my ( $rec, $st ) = get( $lz, $id );
    my ( $out, $why );
    if ( !$rec ) { ( $out, $why ) = ( undef, $st eq 'absent' ? 'no such attempt' : 'the attempt\'s record cannot be read' ) }
    else {
        my $save = eval { $cb->($rec) };
        if    ( !defined $save && $@ ) { ( $out, $why ) = ( undef, 'the change failed' ) }
        elsif ($save) {
            $rec->{updated} = $o{now} // time;
            my ( $w, $e ) = _write( $lz, $rec );
            ( $out, $why ) = $w ? ( $rec, '' ) : ( undef, $e );
        }
        else { ( $out, $why ) = ( $rec, '' ) }
    }
    close $lock;
    return ( $out, $why );
}

# Every attempt record, as a list of hashes. ( \@records, $unreadable_count ).
sub all_attempts {
    my ($lz) = @_;
    my $dir = attempts_dir($lz);
    opendir my $dh, $dir or return ( [], $!{ENOENT} ? 0 : 1 );
    my ( @rec, $bad );
    for my $f ( sort readdir $dh ) {
        next unless $f =~ /\A([0-9a-f]{32})\.json\z/;
        my ( $r, $st ) = get( $lz, $1 );
        if ($r) { push @rec, $r } else { $bad++ }
    }
    closedir $dh;
    return ( \@rec, $bad // 0 );
}

# The open attempt this payer already has for an order, in a mode: the one a
# second start reuses. undef when there is none. When the caller gives a
# `version`, only an attempt started on that same version of the quotation is
# found (SM1158 ruling 332: an open attempt is reused only for the same version;
# one on an older version is for the caller to end).
sub open_attempt {
    my ( $lz, %a ) = @_;
    my ($all) = all_attempts($lz);
    my @hit = sort { $b->{created} <=> $a->{created} }
        grep {
        $_->{state} eq 'open' && ( $_->{order_ref} // '' ) eq $a{order_ref} && ( $_->{actor} // '' ) eq $a{actor}
            && ( $_->{mode} // '' ) eq $a{mode} && ( $_->{provider} // '' ) eq $a{provider}
            && ( !defined $a{version} || ( $_->{order_version} // '' ) eq $a{version} )
        } @$all;
    return $hit[0];
}

# The attempt that holds a provider's payment id, in a mode (a refund names the
# payment, not the attempt). ( $record, '' ), ( undef, '' ) when none, or
# ( undef, 'unreadable' ) when none was found and a record could not be read.
sub attempt_for_payment {
    my ( $lz,  %a )   = @_;
    my ( $all, $bad ) = all_attempts($lz);
    my ($hit) = grep {
        defined $_->{payment_id} && $_->{payment_id} eq $a{payment} && ( $_->{provider} // '' ) eq $a{provider} && ( $_->{mode} // '' ) eq $a{mode}
    } @$all;
    return ( $hit,  '' ) if $hit;
    return ( undef, $bad ? 'unreadable' : '' );
}

# THE START LOCK. Two starts by one payer must not both pass the open-attempt
# scan and each make a provider session, so a start holds an exclusive flock from
# before the scan until it has opened or refused its attempt. The lock is one of
# $START_LOCKS files chosen by the payer's hash: a fixed few, so they never pile
# up and need no pruning, and two payers share one only by chance. The wait is
# short ($START_LOCK_WAIT seconds); a start that cannot get the lock in time is
# refused, never run unlocked. Returns the handle (held until it is closed or
# dropped), or ( undef, why ).
our $START_LOCKS     = 64;
our $START_LOCK_WAIT = 10;

sub start_lock {
    my ( $lz, $actor, %o ) = @_;
    my $wait = $o{wait} // $START_LOCK_WAIT;
    return ( undef, 'the payments directory cannot be made' ) unless _mkdir( root($lz) );
    require Digest::SHA;
    my $n   = hex( substr( Digest::SHA::sha1_hex( $actor // '' ), 0, 8 ) ) % $START_LOCKS;
    my $f   = root($lz) . "/start-$n.lock";
    my $old = umask 007;
    my $ok  = sysopen( my $fh, $f, O_WRONLY | O_CREAT, 0660 );
    umask $old;
    return ( undef, 'the start lock cannot be opened' ) unless $ok;
    my $until = Time::HiRes::time() + $wait;
    while (1) {
        return $fh if flock $fh, LOCK_EX | LOCK_NB;
        if ( Time::HiRes::time() >= $until ) { close $fh; return ( undef, 'timeout' ) }
        Time::HiRes::sleep(0.05);
    }
}

# A start's own steps: the provider's session is made (state open, the session's
# id and the address its hosted page is at), or the start is refused before it
# could be (state refused, the kind of the refusal). Each is one state change,
# audited.
sub opened {
    my ( $lz, $id, %a ) = @_;
    return _step( $lz, $id, 'open', %a, set => { session_id => $a{session}, url => $a{url} } );
}

sub refused {
    my ( $lz, $id, %a ) = @_;
    return _step( $lz, $id, 'refused', %a, set => { refusal => $a{refusal} } );
}

sub expired_by_us {
    my ( $lz, $id, %a ) = @_;
    return _step( $lz, $id, 'expired', %a, set => {} );
}

sub _step {
    my ( $lz, $id, $to, %a ) = @_;
    my $from;
    my ( $rec, $why ) = update(
        $lz, $id,
        sub {
            my ($r) = @_;
            return 0 unless move_ok( $r->{state}, $to );
            $from = $r->{state};
            $r->{state} = $to;
            for my $k ( keys %{ $a{set} || {} } ) {
                $r->{$k} = $a{set}{$k} if defined $a{set}{$k};
            }
            return 1;
        },
        now => $a{now}
    );
    return ( undef, $why )                                                  unless $rec;
    return ( undef, "an attempt in state $rec->{state} cannot become $to" ) unless defined $from;
    _audit( $lz, $rec, $from, $to, ip => $a{ip}, now => $a{now}, actor => $a{actor} );
    return ( $rec, '' );
}

# ---- the event --------------------------------------------------------------

# apply_event( $lz, provider => id, mode => the mode whose secret verified it,
#              ev => the normalised event, ip, now )
# Answers a hash:
#   { ok => 1, outcome => applied | no-change | out-of-order | duplicate | ignored | unknown-attempt,
#     attempt, state, flags }
#   { ok => 0, reason => mode-mismatch | unavailable }   - nothing written (for
#     mode-mismatch), or the provider is to be answered so that it retries
#
# The order is the filing's: the modes are compared BEFORE any marker is written
# (T7); the marker is created exclusively and pending; a duplicate applies
# nothing; an event that names no attempt this site made in that mode is recorded
# and answered so the provider stops retrying; the attempt is changed under its
# lock, the event's id is looked for in its list there, and only then is the
# marker made final. A change that fails removes the marker (SM1531).
sub apply_event {
    my ( $lz, %a ) = @_;
    my ( $ev, $mode, $provider ) = @a{qw(ev mode provider)};
    return { ok => 0, reason => 'unavailable' }
        unless ref $ev eq 'HASH' && defined $mode && $mode =~ /\A(?:test|live)\z/ && defined $provider && $provider =~ $PROVIDER
        && defined $ev->{id} && $ev->{id} =~ $EVENT_ID;

    # T7: the event's own mode is the verifying secret's, and the attempt's is too.
    return { ok => 0, reason => 'mode-mismatch', detail => 'the event\'s mode is not the mode of the secret that signed it' }
        if ( $ev->{livemode} ? 'live' : 'test' ) ne $mode;
    my ( $rec, $st );
    if ( defined $ev->{attempt} ) {
        ( $rec, $st ) = get( $lz, $ev->{attempt} );
        return { ok => 0, reason => 'unavailable' } if $st eq 'unreadable';
        return { ok => 0, reason => 'mode-mismatch', detail => 'the attempt was made in the other mode' }
            if $rec && ( $rec->{mode} // '' ) ne $mode;
    }
    elsif ( ( $ev->{outcome} // '' ) eq 'refunded' && defined $ev->{payment} ) {

        # A refund names the payment. One that no readable attempt holds, while an
        # attempt cannot be read, is not known to be foreign: refused, so it is resent.
        my $why;
        ( $rec, $why ) = attempt_for_payment( $lz, provider => $provider, mode => $mode, payment => $ev->{payment} );
        return { ok => 0, reason => 'unavailable' } if !$rec && $why eq 'unreadable';
    }

    # The marker, exclusively, before anything is changed.
    my $mdir = events_dir( $lz, $provider );
    return { ok => 0, reason => 'unavailable' } unless _mkdir($mdir);
    my $now   = $a{now} // time;
    my $old   = umask 007;
    my $mfile = "$mdir/$ev->{id}";
    my $made  = sysopen( my $mfh, $mfile, O_WRONLY | O_CREAT | O_EXCL, 0660 );
    my $merr  = $!;
    umask $old;
    my $mine = $made ? 1 : 0;    # this call made the marker, so a failure here removes it
    my $nothing_to_apply = ( $ev->{outcome} // '' ) eq 'ignored' || !$rec;
    if ( !$made ) {
        if ( $merr + 0 != EEXIST ) {
            log_event( 'ERROR', 'payments', 'an event marker cannot be made', error => "$merr" );
            return { ok => 0, reason => 'unavailable' };
        }
        # A final marker is a duplicate. A pending one is the work of a call that
        # did not finish (or is still running): the attempt's own list decides.
        return { ok => 1, outcome => 'duplicate', ( $rec ? ( attempt => $rec->{id} ) : () ) }
            if $nothing_to_apply || !_marker_pending($mfile);
    }
    else {
        print {$mfh} JSON::PP->new->canonical->encode( { id => $ev->{id}, kind => $ev->{kind}, at => $now, ( $nothing_to_apply ? () : ( pending => 1 ) ) } ), "\n";
        close $mfh;
    }

    return { ok => 1, outcome => 'ignored' } if ( $ev->{outcome} // '' ) eq 'ignored';
    return { ok => 1, outcome => 'unknown-attempt' } unless $rec;

    my ( $outcome, $from );
    my ( $new, $why ) = update(
        $lz, $rec->{id},
        sub {
            my ($r) = @_;
            my $to = $ev->{outcome};
            $from = $r->{state};
            if ( grep { ( $_->{id} // '' ) eq $ev->{id} } @{ $r->{events} || [] } ) { $outcome = 'duplicate'; return 0 }
            push @{ $r->{events} }, { id => $ev->{id}, type => $ev->{kind}, created => $ev->{created}, at => $now };
            splice @{ $r->{events} }, 0, @{ $r->{events} } - $EVENTS_KEPT if @{ $r->{events} } > $EVENTS_KEPT;
            if ( $to eq 'refunded' ) {

                # SM1158 ruling 332: the provider's word that money went back, kept
                # against the attempt as what it says and never as a state of the
                # attempt (nothing leaves `paid`). The total refunded only grows, so a
                # delivery out of order that says less is listed and changes nothing.
                # NEVER starts a refund: that is Odoo's.
                my $prev = ref $r->{refund} eq 'HASH' ? $r->{refund}{amount} // 0 : 0;
                if    ( $from ne 'paid' )          { $outcome = 'out-of-order' }
                elsif ( $ev->{refunded} <= $prev ) { $outcome = 'no-change' }
                else {
                    $outcome = 'applied';
                    $r->{refund} = { state => $ev->{refund_state}, amount => $ev->{refunded}, event => $ev->{id}, at => $now, created => $ev->{created} };
                    $r->{flags} = [ @{ $r->{flags} || [] }, 'refund-mismatch' ]
                        if uc( $ev->{currency} // '' ) ne uc $r->{currency} && !grep { $_ eq 'refund-mismatch' } @{ $r->{flags} || [] };
                }
                return 1;
            }
            if    ( $from eq $to )           { $outcome = 'no-change' }
            elsif ( !move_ok( $from, $to ) ) { $outcome = 'out-of-order' }
            else {
                $outcome = 'applied';
                $r->{state} = $to;
                $r->{session_id} //= $ev->{session} if defined $ev->{session};
                $r->{payment_id} //= $ev->{payment} if defined $ev->{payment};
                if ( $to eq 'paid' ) {
                    my @f = @{ $r->{flags} || [] };
                    push @f, 'amount-mismatch' if _amount_differs( $r, $ev );
                    push @f, 'second-payment'  if _other_paid( $lz, $r );
                    my %seen;
                    $r->{flags}   = [ grep { !$seen{$_}++ } @f ];
                    $r->{handoff} = { state => 'pending', attempts => 0 };
                }
            }
            return 1;
        },
        now => $now
    );
    if ( !$new ) {
        unlink $mfile if $mine;    # a resend must be able to apply it
        return { ok => 0, reason => 'unavailable' };
    }
    _audit( $lz, $new, $from, ( $ev->{outcome} eq 'refunded' ? "refund-$new->{refund}{state}" : $new->{state} ), ip => $a{ip}, now => $now, event => $ev->{id}, actor => "webhook:$provider" )
        if $outcome eq 'applied';
    _basket_event( $lz, $new, $ev ) if $outcome eq 'applied';
    _marker_final( $mfile, { id => $ev->{id}, kind => $ev->{kind}, at => $now } );
    return { ok => 1, outcome => $outcome, attempt => $new->{id}, state => $new->{state}, flags => [ @{ $new->{flags} || [] } ] };
}

# SM1480 (plan section 5, event 4): A PAYMENT EVENT FOR AN ORDER TELLS THE BASKET THAT HOLDS IT.
# The Odoo extension's basket record for the order (found through its by-order pointer, since an
# attempt names the order and never the visitor) drops its cached copy, and a `paid` event ends it.
# Nothing here can fail the event: a site with no Odoo extension has no basket, and a basket that
# cannot be told is rebuilt at its next read or by the copy's own ceiling.
sub _basket_event {
    my ( $lz, $att, $ev ) = @_;
    my $what = ( $ev->{outcome} // '' ) eq 'refunded' ? 'refunded' : $att->{state};
    my $told = eval { require Lazysite::Odoo::Basket::Copy; Lazysite::Odoo::Basket::Copy::order_event( $lz, $att->{order_ref}, $what ); 1 };
    log_event( 'WARN', 'payments', 'a basket could not be told of a payment event', order => $att->{order_ref} ) if !$told && $@ !~ /Can't locate/;
    return;
}

# Is this marker one a call left pending (made, and its change not yet recorded)?
sub _marker_pending {
    my ($f) = @_;
    open my $fh, '<:raw', $f or return 0;
    local $/;
    my $raw = <$fh>;
    close $fh;
    my $m = defined $raw ? eval { JSON::PP->new->decode($raw) } : undef;
    return ref $m eq 'HASH' && $m->{pending} ? 1 : 0;
}

# The change is recorded: the marker is rewritten without `pending`. If that fails
# the marker stays pending, and a resend finds the event in the attempt's list
# and answers `duplicate`, so nothing is applied twice and nothing is lost.
sub _marker_final {
    my ( $f, $body ) = @_;
    my ($ok) = write_private_atomic( $f, JSON::PP->new->canonical->encode($body) . "\n", 0660 );
    log_event( 'WARN', 'payments', 'an event marker could not be made final', event => $body->{id} ) unless $ok;
    return $ok ? 1 : 0;
}

# A paid event whose amount or currency is not the attempt's, or that does not
# say: money was taken for something other than what was asked, or cannot be
# told to be what was asked.
sub _amount_differs {
    my ( $r, $ev ) = @_;
    return 1 unless defined $ev->{amount} && defined $ev->{currency};
    return ( $ev->{amount} != $r->{amount} || uc $ev->{currency} ne uc $r->{currency} ) ? 1 : 0;
}

# Another attempt for the same order, in the same provider and mode, already paid.
sub _other_paid {
    my ( $lz,  $r )   = @_;
    my ( $all, $bad ) = all_attempts($lz);
    log_event( 'WARN', 'payments', 'an attempt record could not be read while looking for a second payment', count => $bad ) if $bad;
    return scalar grep {
        $_->{id} ne $r->{id} && $_->{state} eq 'paid' && ( $_->{order_ref} // '' ) eq $r->{order_ref}
            && ( $_->{provider} // '' ) eq $r->{provider} && ( $_->{mode} // '' ) eq $r->{mode}
    } @$all;
}

# ---- the call record --------------------------------------------------------

# The fields a line may carry, and no others: the sink refuses a stray key as
# Lazysite::Odoo::record_call does, so nothing sensitive can be added by
# mistake and become a permanent record.
my %CALL_FIELD = map { $_ => 1 } qw(at id attempt actor ip provider mode kind event_type phase outcome ms);

sub record_call {
    my ( $lz, %rec ) = @_;
    my @stray = grep { !$CALL_FIELD{$_} } sort keys %rec;
    if (@stray) {
        log_event( 'ERROR', 'payments', 'a call record carried a field it may not', fields => join( ',', @stray ) );
        return 0;
    }
    for my $k ( keys %rec ) {
        return 0 if ref $rec{$k};
        delete $rec{$k} unless defined $rec{$k};
        $rec{$k} = substr( $rec{$k}, 0, 200 ) if defined $rec{$k} && $k ne 'at' && $k ne 'ms';
    }
    $rec{at} //= time;
    return 0 unless _mkdir( root($lz) );
    my $f   = calls_file($lz);
    my $old = umask 007;
    my $ok  = open my $fh, '>>:raw', $f;
    umask $old;
    unless ($ok) { log_event( 'WARN', 'payments', 'cannot append the call record', error => "$!" ); return 0 }
    flock $fh, LOCK_EX;
    print {$fh} JSON::PP->new->canonical->encode( \%rec ), "\n";
    close $fh;
    secure_write_perms( $f, 0660 );
    return 1;
}

# ONE LINE'S BOUND FOR AN UNVERIFIED CALL. A webhook call whose signature is
# missing or bad comes from anyone, and each one writes a line, so the line is
# bounded: every field is cut to $UNVERIFIED_FIELD_BYTES bytes of printable ASCII
# (anything else becomes `?`, so a character is a byte). 64 is room for an IPv6
# address (45) and the longest refusal name, and keeps a whole line near 1 KB.
# The record has no total-size bound: it is pruned by age only (prune), so this
# is the per-line bound. A verified call is not cut here (record_call's 200).
our $UNVERIFIED_FIELD_BYTES = 64;

sub record_unverified_call {
    my ( $lz, %rec ) = @_;
    for my $k ( keys %rec ) {
        next if ref $rec{$k} || !defined $rec{$k} || $k eq 'at' || $k eq 'ms';
        ( my $v = $rec{$k} ) =~ s/[^\x20-\x7e]/?/g;
        $rec{$k} = substr( $v, 0, $UNVERIFIED_FIELD_BYTES );
    }
    return record_call( $lz, %rec );
}

# The lines of the call record, oldest first: ( \@rows, '' ), or ( undef, why )
# when it exists and cannot be read in full (a line that is not a record
# included), so a count taken from it is not a count.
sub read_calls {
    my ($lz) = @_;
    my $f = calls_file($lz);
    open my $fh, '<:raw', $f or return $!{ENOENT} ? ( [], '' ) : ( undef, 'the call record cannot be opened' );
    my @rows;
    while ( my $l = <$fh> ) {
        my $r = eval { JSON::PP->new->decode($l) };
        return ( undef, 'the call record holds a line that is not a record' ) unless ref $r eq 'HASH';
        push @rows, $r;
    }
    close $fh;
    return ( \@rows, '' );
}

# The starts counted for the caps: ( $by_this_actor, $by_the_site ) in the hour
# up to $now, or ( undef, undef ) when the record cannot be read (Egress's
# within_caps then refuses: an uncountable cap is not a cap that has not been
# reached). A start the cap itself refused is not counted.
sub count_starts {
    my ( $lz, $actor, $now ) = @_;
    $now //= time;
    my ( $rows, $why ) = read_calls($lz);
    return ( undef, undef ) unless $rows;
    my ( $mine, $all ) = ( 0, 0 );
    for my $r (@$rows) {
        next unless ( $r->{kind} // '' ) eq 'start' && ( $r->{outcome} // '' ) eq 'accepted';
        next unless defined $r->{at} && $r->{at} =~ /\A\d+\z/ && $r->{at} > $now - 3600;
        $all++;
        $mine++ if defined $actor && ( $r->{actor} // '' ) eq $actor;
    }
    return ( $mine, $all );
}

# ---- the shared audit trail -------------------------------------------------

# One `payment` line per state change: who, which attempt, from where, the state
# it became, and the state it left and the event that moved it. Never an amount's
# payer, a secret, a signature or a body.
sub _audit {
    my ( $lz, $rec, $from, $to, %o ) = @_;
    eval {
        require Lazysite::Audit;
        no warnings 'once';
        local $Lazysite::Audit::LAZYSITE_DIR = $lz;
        Lazysite::Audit::audit_log(
            $o{actor} // $rec->{actor} // '', 'payment', $rec->{id}, $o{ip} // '', $to, 'payments',
            join( ' ', grep { length } ( defined $from ? "from=$from" : () ), "mode=$rec->{mode}",
                ( defined $o{event} ? "event=$o{event}" : () ) )
        );
        1;
    };
    return;
}

# ---- what the operator sees -------------------------------------------------

# A verified delivery was seen in a mode: the moment, kept in one small file per
# mode, so the status can say when a webhook last arrived without reading a log.
sub seen_webhook {
    my ( $lz, $mode, $now ) = @_;
    return 0 unless defined $mode && $mode =~ /\A(?:test|live)\z/ && _mkdir( root($lz) );
    my ($ok) = write_private_atomic( root($lz) . "/webhook-seen-$mode", ( $now // time ) . "\n", 0660 );
    return $ok ? 1 : 0;
}

# { test => epoch|undef, live => epoch|undef }
sub last_webhooks {
    my ($lz) = @_;
    my %out;
    for my $m (qw(test live)) {
        my $v;
        if ( open my $fh, '<', root($lz) . "/webhook-seen-$m" ) {
            chomp( $v = <$fh> // '' );
            close $fh;
        }
        $out{$m} = defined $v && $v =~ /\A[0-9]{1,12}\z/ ? $v + 0 : undef;
    }
    return \%out;
}

# ---- pruning ----------------------------------------------------------------

# prune( $lz, keep_days => N [, now] ) -> { attempts, events, calls }: counts removed.
# By AGE and nothing else, except that an attempt whose hand-off to Odoo is not
# done is kept however old it is: money was taken for it and nobody has said so
# to the books. An attempt that cannot be read is left alone and counted.
sub prune {
    my ( $lz, %o ) = @_;
    my $now = $o{now} // time;
    my $cut = $now - ( $o{keep_days} // 400 ) * 86400;
    my %n   = ( attempts => 0, events => 0, calls => 0 );
    my $ad  = attempts_dir($lz);
    if ( opendir my $dh, $ad ) {
        for my $f ( sort readdir $dh ) {
            next unless $f =~ /\A([0-9a-f]{32})\.json\z/;
            my ( $r, $st ) = get( $lz, $1 );
            next unless $r;
            my $at = $r->{updated} // $r->{created};
            next unless defined $at             && $at < $cut;
            next if ref $r->{handoff} eq 'HASH' && ( $r->{handoff}{state} // '' ) ne 'done';
            unlink "$ad/$1.json" and $n{attempts}++;
            unlink "$ad/$1.lock", "$ad/$1.handoff.lock";
        }
        closedir $dh;
    }
    my $ed = root($lz) . '/events';
    if ( opendir my $pd, $ed ) {
        for my $p ( sort grep { $_ =~ $PROVIDER } readdir $pd ) {
            opendir my $dh, "$ed/$p" or next;
            for my $f ( grep { $_ =~ $EVENT_ID } readdir $dh ) {
                my $m = ( stat "$ed/$p/$f" )[9];
                next unless defined $m && $m < $cut;
                unlink "$ed/$p/$f" and $n{events}++;
            }
            closedir $dh;
        }
        closedir $pd;
    }
    $n{calls} = _prune_calls( $lz, $cut );
    return \%n;
}

# The call record by age: a line that cannot be dated is kept.
sub _prune_calls {
    my ( $lz, $cut ) = @_;
    my $f = calls_file($lz);
    open my $in, '<:raw', $f or return 0;
    my ( @keep, $dropped );
    while ( my $l = <$in> ) {
        my $r = eval { JSON::PP->new->decode($l) };
        if ( ref $r eq 'HASH' && defined $r->{at} && $r->{at} =~ /\A\d+\z/ && $r->{at} < $cut ) { $dropped++; next }
        push @keep, $l;
    }
    close $in;
    return 0 unless $dropped;
    my ($ok) = write_private_atomic( $f, join( '', @keep ), 0660 );
    return $ok ? $dropped : 0;
}

# ---- the sweep: an attempt left open ----------------------------------------

our $OPEN_STALE = 3600; # seconds an `open` attempt may wait for its event before it is named
our $OPEN_NAMED = 20;    # attempts named in one log line

# open_unsettled( $lz [, older_than => seconds, now => N] ) -> \@attempts
# Attempts with a provider session that are still `open` past the time a payment
# event is expected. The provider is not asked here (SM1158 S5/S6, the read of a
# session, are not built): this names them, so that money taken and an event lost
# are not both silent.
sub open_unsettled {
    my ( $lz, %o ) = @_;
    my $now   = $o{now} // time;
    my $cut   = $now - ( $o{older_than} // $OPEN_STALE );
    my ($all) = all_attempts($lz);
    return [ sort { $a->{created} <=> $b->{created} }
        grep { ( $_->{state} // '' ) eq 'open' && defined $_->{session_id} && ( $_->{updated} // $_->{created} // $now ) < $cut } @$all ];
}

# reconcile_open( $lz [, now, older_than] ) -> the count named. One WARN line in
# the log, and none when there is nothing to name.
sub reconcile_open {
    my ( $lz, %o ) = @_;
    my $list = open_unsettled( $lz, %o );
    return 0 unless @$list;
    my $now = $o{now} // time;
    my ( @left, $asked );

    # SM1158 S6: given a way to ask the provider (`ask`, a code ref called with the
    # attempt and answering the seam's retrieve_session), each attempt is brought to
    # what the provider says. The answer goes through apply_event as an event of its
    # own (id read_<attempt>_<state>), so the marker rules, the state table, the
    # flags and the hand-off are the webhook's. An attempt the provider still calls
    # open, or cannot be asked about, is named, as it was before.
    if ( ref $o{ask} eq 'CODE' ) {
        $asked = 1;
        for my $att (@$list) {
            my $a = eval { $o{ask}->($att) };
            if ( ref $a eq 'HASH' && $a->{ok} && ( $a->{state} // '' ) =~ /\A(?:paid|processing|expired)\z/ ) {
                my $ev = { id => "read_$att->{id}_$a->{state}", livemode => $a->{livemode}, created => $now, kind => 'provider-read',
                    outcome => $a->{state}, attempt => $att->{id}, session => $att->{session_id}, payment => $a->{payment},
                    amount => $a->{amount}, currency => $a->{currency} };
                my $r = apply_event( $lz, provider => $att->{provider}, mode => $att->{mode}, ev => $ev, now => $now );
                if ( $r->{ok} && $r->{outcome} =~ /\A(?:applied|no-change|duplicate)\z/ ) {
                    log_event( 'INFO', 'payments', 'an attempt left open was settled from the provider\'s own record', attempt => $att->{id}, state => $a->{state} );
                    next;
                }
            }
            push @left, $att;
        }
    }
    else { @left = @$list }
    return 0 unless @left;
    my @ids = map { $_->{id} } @left;
    splice @ids, $OPEN_NAMED if @ids > $OPEN_NAMED;
    log_event( 'WARN', 'payments',
        $asked ? 'attempts left open past the time a payment event is expected; the provider does not say they were paid or ended'
        : 'attempts left open past the time a payment event is expected; the provider has not been asked whether they were paid',
        count => scalar @left, attempts => join( ',', @ids ) );
    return scalar @left;
}

# ---- the hand-off's own record ----------------------------------------------

# The attempts whose payment Odoo has not yet been told of and whose turn has
# come: paid, hand-off pending or failed, `next` not in the future; and the ones Odoo
# holds whose posting is not yet seen (`done`, `post_next` due). Oldest first.
sub handoff_due {
    my ( $lz, %o ) = @_;
    my $now = $o{now} // time;
    my ($all) = all_attempts($lz);
    return [ sort { $a->{created} <=> $b->{created} } grep { handoff_is_due( $_, $now ) } @$all ];
}

# Is this attempt's turn for the hand-off come? ONE predicate for the job's list and for the
# on-demand start the webhook makes (SM1158), so the two can never disagree.
sub handoff_is_due {
    my ( $att, $now ) = @_;
    return 0 unless ref $att eq 'HASH' && ( $att->{state} // '' ) eq 'paid' && defined $att->{order_version} && ref $att->{handoff} eq 'HASH';
    my $h = $att->{handoff};
    my $s = $h->{state} // '';
    return 1 if $s =~ /\A(?:pending|failed)\z/ && ( $h->{next} // 0 ) <= $now;

 # recorded in Odoo, not yet posted by Odoo's cron: asked again when `post_next` falls due
    return 1 if $s eq 'done' && defined $h->{post_next} && !$h->{posted} && $h->{post_next} <= $now;

# SM1480 (ruling 372): the stock check at paid was asked and its answer lost: asked again when `confirm.next` falls due
    return 1 if $s eq 'done' && ref $h->{confirm} eq 'HASH' && ( $h->{confirm}{state} // '' ) eq 'retry' && ( $h->{confirm}{next} // 0 ) <= $now;

    # refused for the site's or Odoo's set-up: tried again when `config_next` falls due
    return 1 if $s eq 'flagged' && ( $h->{kind} // '' ) eq 'config' && defined $h->{config_next} && $h->{config_next} <= $now;
    return 0;
}

# SM1158 S7: A PAYMENT TAKEN MORE THAN A DAY AGO THAT ODOO HAS NOT BEEN TOLD OF. One definition for
# the job's log line and notice, the operator's list and the health check, so they never disagree.
# A paid attempt on an Odoo order whose hand-off is not `done`, counted from when the payment
# was taken (`handoff.since`, noted at the first try; else the attempt's last change).
sub handoff_late {
    my ( $att, $now, $after ) = @_;
    return 0 unless ref $att eq 'HASH' && ( $att->{state} // '' ) eq 'paid' && defined $att->{order_version} && ref $att->{handoff} eq 'HASH';
    return 0 if ( $att->{handoff}{state} // '' ) eq 'done';
    my $since = $att->{handoff}{since} // $att->{updated} // $now;
    return $since < $now - ( $after // 86400 ) ? 1 : 0;
}

# SM1158: ONE ATTEMPT'S HAND-OFF AT A TIME. The webhook starts an attempt's hand-off the moment
# it is paid, and the five-minute job may come to the same attempt: whoever holds this lock
# makes the call and the other leaves the attempt to it. A non-blocking exclusive flock on a
# file of its own (the attempt's own lock is taken inside the hand-off's writes). The handle
# is the lock: closing it, or the process ending, releases it. undef when it is held.
sub handoff_lock {
    my ( $lz, $id ) = @_;
    return undef unless valid_id($id) && _mkdir( attempts_dir($lz) );
    my $old = umask 007;
    my $ok = sysopen( my $fh, attempts_dir($lz) . "/$id.handoff.lock", O_WRONLY | O_CREAT, 0660 );
    umask $old;
    return undef unless $ok;
    return flock( $fh, LOCK_EX | LOCK_NB ) ? $fh : undef;
}

# Change an attempt's hand-off under its lock: set( \%handoff ) -> the new hand-off
# hash. The change is audited as `handoff-<state>`. ( $record, '' ) or ( undef, why ).
sub handoff_update {
    my ( $lz, $id, $cb, %o ) = @_;
    my $state;
    my ( $rec, $why ) = update(
        $lz, $id,
        sub {
            my ($r) = @_;
            return 0 unless $r->{state} eq 'paid' && ref $r->{handoff} eq 'HASH';
            my $h = $cb->( $r->{handoff}, $r );
            return 0 unless ref $h eq 'HASH';
            $r->{handoff} = $h;
            $state = $h->{state};
            return 1;
        },
        now => $o{now}
    );
    return ( undef, $why ) unless $rec;
    _audit( $lz, $rec, undef, "handoff-$state", now => $o{now}, actor => 'job:payments-handoff' ) if defined $state;
    return ( $rec, '' );
}

# Prune at most once a day: the stamp is a file's modification time, so the
# common request costs one stat.
sub prune_due {
    my ( $lz, %o ) = @_;
    my $now   = $o{now} // time;
    my $stamp = root($lz) . '/pruned';
    my $m     = ( stat $stamp )[9];
    return undef if defined $m && $m > $now - 86400;
    return undef unless _mkdir( root($lz) );
    write_private_atomic( $stamp, "$now\n", 0660 );
    reconcile_open( $lz, now => $now );
    return prune( $lz, %o );
}

1;

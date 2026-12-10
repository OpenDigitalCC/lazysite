package Lazysite::Odoo::Basket::Prune;

# SM1480 ruling 336, ruling 371 (plan section 3, "The 7 days and how they are
# enforced", layer 2): THE HOURLY PRUNE OF THE BASKET STORE, off the request path.
#
# Layer 1 is in Lazysite::Odoo::Basket::Store: every read and write of a record
# compares `expires` with the clock and unlinks one that is past it. This is the
# second layer, so the rule holds even if one fails: it removes the records that
# nobody read again, the quotation records idle for 30 days (the cookie's own
# life, ruling 371 question 2), the ended ones after 24 hours (question 13), and
# the lock files and half-written temps left by records that are gone.
#
# IT COPIES THE PLAN PRUNE (n987, Lazysite::Odoo::prune_claim and prune_run)
# EXACTLY, so it keeps every property that one was measured to have:
#   - a stamp file (basket/prune.stamp) decides: one stat. A stamp newer than $EVERY
#     seconds means nothing is due and nothing else is read.
#   - only the process that wins an exclusive NON-BLOCKING flock on the stamp prunes;
#     a busy lock means another is pruning (skip, never wait).
#   - the stamp's mtime is set BEFORE the pass, so a pass that crashes or is killed is
#     not tried again on every request.
#   - one pass removes at most $MAX entries (500), so a backlog clears over the next
#     passes, an hour apart, and never as one long pause.
#   - it never dies into the caller: the pass is in an eval and one line is logged on
#     error. A record that cannot be read is left alone and counted, never removed.
# The claim is cheap and is made in the request. The pass runs in a detached process
# (a double fork) started by lazysite-odoo.pl, so no warm-fork parent and no CGI waits
# for it; its own log is lazysite/logs/odoo-basket-prune.log.
#
# WHAT IT NEVER REMOVES: a record in `lines` or `creating` that is inside its hold; a
# `quotation` record inside its idle days; an unreadable or unknown-shaped record.
# Each removal is made by Lazysite::Odoo::Basket::Store::drop, which reads the record
# again under its lock before it decides, so a record a writer has just renewed is
# not taken with the old one.
use strict;
use warnings;
use Fcntl                         qw(:flock O_RDWR O_CREAT);
use Lazysite::Util                qw(log_event);
use Lazysite::Odoo::Basket::Store ();

our $EVERY               = 3600;
our $MAX                 = 500;
our $QUOTATION_IDLE_DAYS = 30;
our $ENDED_KEEP          = 86400;
our $LOCK_KEEP           = 86400;

sub stamp { my ($lz) = @_; return Lazysite::Odoo::Basket::Store::root($lz) . '/prune.stamp' }

# claim( $lz [, now => N] ) -> the locked stamp handle, or () when nothing is due,
# the lock is busy or the claim failed (logged, never dies). The lock is held while
# the handle is open, in whichever process holds it.
sub claim {
    my ( $lz, %o ) = @_;
    my $now = $o{now} // time;
    my $fh;
    eval {
        my $stamp = stamp($lz);
        return unless -d Lazysite::Odoo::Basket::Store::root($lz);
        my @st = stat $stamp;
        return if @st && $st[9] > $now - $EVERY;    # the cheap decision: one stat

        sysopen my $h, $stamp, O_RDWR | O_CREAT, 0600 or die "cannot open $stamp: $!\n";
        return unless flock $h, LOCK_EX | LOCK_NB;    # another process is pruning
        @st = stat $h;    # it may have finished while this one opened
        return if $st[9] > $now - $EVERY && $st[7] > 0;
        truncate $h, 0;
        syswrite $h, "$now\n" or die "cannot write $stamp: $!\n";  # stamp BEFORE the pass
        $fh = $h;
    };
    if ( my $e = $@ ) {
        $e =~ s/\s+\z//;
        log_event( 'ERROR', 'odoo-basket', 'the basket prune failed', error => "$e" );
        return;
    }
    return $fh;
}

# run( $lz, $fh [, now => N, max => N] ) -> \%counts, or undef on failure (logged,
# never dies). $ENV{LAZYSITE_ODOO_PRUNE_TEST_DELAY}, seconds up to 30, is the plan
# prune's test double (a sleep, not load); a CGI request cannot set it.
sub run {
    my ( $lz, $fh, %o ) = @_;
    my $now = $o{now} // time;
    my $max = $o{max} // $MAX;
    my %n = map { $_ => 0 } qw(scanned expired idle ended locks temp corrupt removed mail);
    my $ok = eval {
        my $delay = $ENV{LAZYSITE_ODOO_PRUNE_TEST_DELAY};
        if ( defined $delay && $delay =~ /\A\d{1,2}(?:\.\d+)?\z/ && $delay <= 30 ) {
            require Time::HiRes;
            Time::HiRes::sleep($delay);
        }
        my $names = Lazysite::Odoo::Basket::Store::names($lz);
        die "the basket directory cannot be listed\n" unless $names;
        my %has_record = map { /\A([0-9a-f]{64})\.json\z/ ? ( $1 => 1 ) : () } @$names;

        for my $id ( sort keys %has_record ) {
            last if $n{removed} >= $max;
            $n{scanned}++;
            my ( $rec, $st ) = Lazysite::Odoo::Basket::Store::peek( $lz, $id );
            if ( !$rec ) { $n{corrupt}++ if $st eq 'unreadable' || $st eq 'shape'; next }
            my $why = _why( $rec, $now ) or next;
            next unless Lazysite::Odoo::Basket::Store::drop( $lz, $id, sub { _why( $_[0], $now ) eq $why } );
            delete $has_record{$id};
            $n{$why}++;
            $n{removed}++;
        }

# The per-address bounds of the confirmation mails (Confirm): a day is long past their ten minutes.
        require Lazysite::Odoo::Basket::Confirm;
        $n{mail} = Lazysite::Odoo::Basket::Confirm::prune_mail( $lz, $now, $max - $n{removed} );
        $n{removed} += $n{mail};

        # What a removed record leaves: its lock, and a temp a crash left half-written.
        my $dir = Lazysite::Odoo::Basket::Store::root($lz);
        for my $f (@$names) {
            last if $n{removed} >= $max;
            my ( $id, $kind );
            if ( $f =~ /\A([0-9a-f]{64})\.lock\z/ ) { ( $id, $kind ) = ( $1, 'locks' ) }
            elsif ( $f =~ /\A([0-9a-f]{64})\.json\.tmp\.\d+\z/ ) { ( $id, $kind ) = ( $1, 'temp' ) }
            else                                                 { next }
            next if $kind eq 'locks' && $has_record{$id};
            my @st = stat "$dir/$f";
            next unless @st && $st[9] < $now - $LOCK_KEEP;
            if ( $kind eq 'locks' ) {
                open my $l, '>>', "$dir/$f" or next;
                next unless flock $l, LOCK_EX | LOCK_NB;
                next if -e "$dir/$id.json";
                unlink "$dir/$f" or next;
                close $l;
            }
            else { unlink "$dir/$f" or next }
            $n{$kind}++;
            $n{removed}++;
        }
        1;
    };
    unless ($ok) {
        my $e = $@ || 'unknown';
        $e =~ s/\s+\z//;
        log_event( 'ERROR', 'odoo-basket', 'the basket prune failed', error => "$e" );
        return undef;
    }
    log_event( 'WARN', 'odoo-basket', 'basket records could not be read and were left alone', count => $n{corrupt} )
        if $n{corrupt};
    return \%n;
}

# Why a record is due for removal: `expired` (the hold ended), `idle` (a quotation
# record nobody has used in 30 days), `ended` (paid or cancelled, past the day the
# return page needs it), or '' for keep.
sub _why {
    my ( $rec, $now ) = @_;
    return 'expired' if Lazysite::Odoo::Basket::Store::held_out( $rec, $now );
    my $at = $rec->{updated} // $rec->{created} // $now;
    my $s  = $rec->{state}   // '';
    return 'idle'  if $s eq 'quotation' && $at < $now - $QUOTATION_IDLE_DAYS * 86400;
    return 'ended' if $s eq 'ended'     && $at < $now - $ENDED_KEEP;
    return '';
}

# Claim and run in this process (a caller that has no reason to detach, and tests).
sub run_if_due {
    my ( $lz, %o ) = @_;
    my $fh = claim( $lz, %o ) or return undef;
    my $n  = run( $lz, $fh, %o );
    close $fh;
    return $n;
}

1;

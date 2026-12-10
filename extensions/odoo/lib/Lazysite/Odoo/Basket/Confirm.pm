package Lazysite::Odoo::Basket::Confirm;

# SM1480 ruling 372 (item 4), plan section 7 step C1: THE CODE THAT CONFIRMS A GUEST'S EMAIL ADDRESS.
#
# The shop pack's guest_match "takes the site's word" that a guest owns the address they gave and does
# not check it, so the site's proof has to be real. The proof is a code lazysite mails to the address the
# guest gave and the guest types back on the site:
#
#   six digits, fifteen minutes, three tries, and one mail per address in ten minutes.
#
# This module never touches Odoo. It reads and writes the guest's basket record (Lazysite::Odoo::Basket::Store)
# and sends one mail through lazysite's own path (Lazysite::Outbox, whose transport seam is
# $Lazysite::Outbox::MAIL_SENDER: it checks the address first with Lazysite::Mail::one_address). No new mail
# path is added.
#
# WHAT THE RECORD HOLDS while a code is live: `confirm` = { h => a hash of the code, exp => time, tries => N }.
# The code itself is never kept (a hash of it, with the record's own name, is), and is in the mail and nowhere
# else. A right code clears `confirm` and the held `email` and sets `email_confirmed`. Three wrong codes, or
# fifteen minutes, clear `confirm` and no code is live: a new one is asked for (and the per-address bound
# applies to it).
#
# THE PER-ADDRESS BOUND is a file, lazysite/odoo/basket/mail/<sha256 of the address in lower case>, holding the
# time of the last mail, mode 0600, taken under its own lock so two requests cannot both pass. It is
# per ADDRESS and not per visitor: a visitor key costs nothing to make, and the bound is what stops the site
# being used to mail one person over and over. The file names a hash and never the address.
#
# NEVER IN AN ANSWER OR A LOG: the code, the address.
use strict;
use warnings;
use Fcntl                         qw(:flock O_RDWR O_CREAT);
use File::Path                    qw(make_path);
use Digest::SHA                   qw(sha256_hex);
use Lazysite::Util                qw(log_event const_eq write_private_atomic);
use Lazysite::Endpoint            ();
use Lazysite::Odoo::Basket::Store ();

our $CODE_TTL = 900;    # fifteen minutes
our $TRIES    = 3;
our $MAIL_GAP = 600;    # one mail per address in ten minutes

sub _mail_dir { my ($lz) = @_; return Lazysite::Odoo::Basket::Store::root($lz) . '/mail' }
sub _hash { my ( $id, $code ) = @_; return sha256_hex("odoo-basket-code|$id|$code") }

# A six-digit code from the system's random source, every code as likely as any other, or undef.
sub new_code {
    for ( 1 .. 8 ) {
        my $hex = Lazysite::Endpoint::random_hex(4) // return undef;
        my $n   = hex $hex;
        next if $n >= 4_294_000_000; # whole multiples of 1,000,000 only: no code is likelier than another
        return sprintf( '%06d', $n % 1_000_000 );
    }
    return undef;
}

sub valid_code { my ($c) = @_; return defined $c && !ref $c && $c =~ /\A[0-9]{6}\z/ ? 1 : 0 }

# ---- the per-address bound ---------------------------------------------------

# claim_mail( $lz, $address, $now ) -> ( 1, $was ) when a mail may go now (and the bound is taken), or
# ( 0, $was ) when one went less than ten minutes ago. ( undef ) when the bound cannot be kept: the mail is
# not sent then, as the egress rule has it (a counter that cannot be read never reads as "none").
sub claim_mail {
    my ( $lz, $address, $now ) = @_;
    my $dir = _mail_dir($lz);
    my $old = umask 077;
    my $ok  = eval { make_path( $dir, { mode => 0700 } ); 1 };
    umask $old;
    return undef unless $ok && -d $dir;
    my $file = "$dir/" . sha256_hex( lc $address );
    $old = umask 077;
    my $got = sysopen( my $fh, $file, O_RDWR | O_CREAT, 0600 );
    umask $old;
    return undef unless $got;
    return undef unless flock $fh, LOCK_EX;
    local $/;
    my $raw = <$fh>;
    my $was = defined $raw && $raw =~ /\A([0-9]{1,12})\s*\z/ ? $1 + 0 : 0;
    if ( $was && $now - $was < $MAIL_GAP ) { close $fh; return ( 0, $was ) }
    seek $fh, 0, 0;
    truncate $fh, 0;
    print {$fh} "$now\n";
    close $fh;
    return ( 1, $was );
}

# release_mail( $lz, $address, $was ): the mail was not sent, so the bound goes back to what it was.
sub release_mail {
    my ( $lz, $address, $was ) = @_;
    my $file = _mail_dir($lz) . '/' . sha256_hex( lc $address );
    return $was ? write_private_atomic( $file, "$was\n", 0600 ) : unlink($file);
}

# ---- sending -----------------------------------------------------------------

# send_mail( $docroot, $to, $code, from => $addr ) -> 1, or ( 0, why ) with a fixed `why`. The address is checked first.
sub send_mail {
    my ( $docroot, $to, $code, %o ) = @_;
    require Lazysite::Mail;
    my ( $one, $bad ) = Lazysite::Mail::one_address($to);
    return ( 0, 'address' ) unless defined $one;
    require Lazysite::Outbox;
    no warnings 'once';
    my $minutes = int( $CODE_TTL / 60 );
    my $sent    = eval {
        $Lazysite::Outbox::MAIL_SENDER->(
            $docroot,
            { to => $one,
                from    => $o{from} // '',
                subject => 'Your confirmation code',
                text => "Your confirmation code is $code.\n\nType it on the page you were on to confirm this email address. "
                    . "It works for $minutes minutes, and for three tries.\n\nIf you did not ask for this code, you can ignore this message.\n",
            }
        );
        1;
    };
    return 1 if $sent;
    return ( 0, 'transport' );
}

# ---- the code ------------------------------------------------------------------

# start( $lz, $id, docroot => , now => [, from => ] ) -> { ok => 1 } | { ok => 0, why => ... }
# `why`: no-record, not-open (the record is not one a match is offered for), done (already confirmed), rate
# (a mail went to the address in the last ten minutes), mail (it could not be sent), io.
# The caller says whether a match is open (Match::open_record); this reads the address from the record.
sub start {
    my ( $lz, $id, %o ) = @_;
    my $now = $o{now} // time;
    my ( $rec, $st ) = Lazysite::Odoo::Basket::Store::get( $lz, $id, now => $now );
    return { ok => 0, why => 'no-record' } unless $rec;
    my $addr = $rec->{email};
    return { ok => 0, why => 'no-email' } unless defined $addr && !ref $addr && length $addr;
    require Lazysite::Mail;
    my ($one) = Lazysite::Mail::one_address($addr);
    return { ok => 0, why => 'no-email' } unless defined $one;
    my ( $took, $was ) = claim_mail( $lz, $one, $now );
    return { ok => 0, why => 'io' }   unless defined $took;
    return { ok => 0, why => 'rate' } unless $took;
    my $code = new_code();
    unless ( defined $code ) { release_mail( $lz, $one, $was ); return { ok => 0, why => 'io' } }
    my $saved = 0;
    Lazysite::Odoo::Basket::Store::update(
        $lz, $id,
        sub {
            my ($x) = @_;
            return 0 unless defined $x->{email} && $x->{email} eq $addr;
            $x->{confirm} = { h => _hash( $id, $code ), exp => $now + $CODE_TTL, tries => 0 };
            $saved        = 1;
            return 1;
        },
        now => $now
    );
    unless ($saved) { release_mail( $lz, $one, $was ); return { ok => 0, why => 'io' } }
    my ( $sent, $why ) = send_mail( $o{docroot}, $one, $code, from => $o{from} );
    unless ($sent) {
        release_mail( $lz, $one, $was );
        Lazysite::Odoo::Basket::Store::update( $lz, $id, sub { my ($x) = @_; return 0 unless defined $x->{confirm}; $x->{confirm} = undef; return 1 }, now => $now );
        log_event( 'WARN', 'odoo-basket', 'a confirmation code could not be mailed', why => $why );
        return { ok => 0, why => 'mail' };
    }
    return { ok => 1, expires => $now + $CODE_TTL };
}

# check( $lz, $id, $code, now => ) -> { ok => 1 } | { ok => 0, why => ..., left => N }
# `why`: invalid (not six digits: no try is spent), no-code (none is live), expired, wrong (left says the tries
# that remain), ended (the third wrong code), no-record. A right code clears the code and the held address
# and sets `email_confirmed`.
sub check {
    my ( $lz, $id, $code, %o ) = @_;
    my $now = $o{now} // time;
    return { ok => 0, why => 'invalid' } unless valid_code($code);
    my %res;
    my ( $rec, $why ) = Lazysite::Odoo::Basket::Store::update(
        $lz, $id,
        sub {
            my ($x) = @_;
            my $c = $x->{confirm};
            unless ( ref $c eq 'HASH' && defined $c->{h} ) { $res{why} = 'no-code'; return 0 }
            if ( $now >= ( $c->{exp} // 0 ) ) { $x->{confirm} = undef; $res{why} = 'expired'; return 1 }
            if ( ( $c->{tries} // 0 ) >= $TRIES ) { $x->{confirm} = undef; $res{why} = 'ended'; return 1 }
            if ( const_eq( _hash( $id, $code ), $c->{h} ) ) {
                $x->{confirm}         = undef;
                $x->{email}           = undef;
                $x->{email_confirmed} = $now + 0;
                $res{ok}              = 1;
                return 1;
            }
            $c->{tries}++;
            if ( $c->{tries} >= $TRIES ) { $x->{confirm} = undef; $res{why} = 'ended'; $res{left} = 0 }
            else { $res{why} = 'wrong'; $res{left} = $TRIES - $c->{tries} }
            return 1;
        },
        now => $now
    );
    return { ok => 0, why => 'no-record' } unless $rec || $res{why};
    return { ok => 1 } if $res{ok};
    return { ok => 0, why => $res{why} // 'no-record', ( defined $res{left} ? ( left => $res{left} ) : () ) };
}

# The mail bounds' files older than a day are of no use; the prune clears them.
sub prune_mail {
    my ( $lz, $now, $max ) = @_;
    my $dir = _mail_dir($lz);
    opendir my $dh, $dir or return 0;
    my $n = 0;
    for my $f ( grep { /\A[0-9a-f]{64}\z/ } readdir $dh ) {
        last if defined $max && $n >= $max;
        my @st = stat "$dir/$f";
        next unless @st && $st[9] < $now - 86400;
        $n++ if unlink "$dir/$f";
    }
    closedir $dh;
    return $n;
}

1;

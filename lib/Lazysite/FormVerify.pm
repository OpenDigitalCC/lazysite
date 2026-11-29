package Lazysite::FormVerify;

# SM761: A CONFIRMED OPT-IN FOR A FORM - the confirm link is the only path to the
# payload.
#
# A form whose conf names `verify_field` does not deliver a submission when it is
# posted. The submission is HELD here, the site mails the address in that field a
# minimal message with a link, and the handlers the form names run only when the
# link is followed. Until then the held submission is in this store and nowhere
# else: not in a submissions file, not in a table, not in a notice.
#
# THE TOKEN. 256 random bits, handed out once, in the mail. The store keeps only
# its SHA-256, so a read of the store gives nobody a link that works. It is
# SINGLE-USE (taking it removes the entry, so a second click finds nothing) and it
# EXPIRES (verify_expiry_hours, 24 by default, 168 at most).
#
# ONE OPEN HOLD PER (FORM, ADDRESS). A second submission for the same pair inside
# the cooldown is not mailed again (the first link is still good); after it, it
# replaces the first hold and its link, so an old link is not a second key.
#
# BOUNDED. The store holds at most 500 entries site-wide and one entry at most
# 64 KB, so a flood of submissions is a refusal and not a growing
# file; the per-address and per-site mail caps (SM877, shared) bound the mail.
#
# THE CONSENT RECORD. A confirmation is the evidence that the owner of the address
# asked, so it is kept deliberately: consent.jsonl holds the time, the form, the
# page it was posted from, the address, and a hash of the words the visitor was
# sent. That is the one place this site keeps an address on purpose, and it is
# written only by a click.
#
# A store that exists and will not read is a FAULT (ruling 206), never an empty
# one: nothing is held and nothing confirmed until it is repaired.
use strict;
use warnings;
use Digest::SHA    qw(sha256_hex);
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use Fcntl          qw(:flock);
use JSON::PP       ();
use Lazysite::Util qw(cannot_read const_eq secure_write_perms store_fault store_lock write_private_atomic);
use Lazysite::Paths ();

our $VERSION = '1.0';

my $DEFAULT_HOURS   = 24;
my $MAX_HOURS       = 168;
my $COOLDOWN        = 600;
my $MAX_PENDING     = 500;
my $MAX_ENTRY_BYTES = 65536;
my $TOKEN_RE        = qr/\A[0-9abcdef]{64}\z/;

sub max_pending { return $MAX_PENDING }

sub _lz          { return Lazysite::Paths::lazysite_dir( $_[0] ) }
sub store_file   { return _lz( $_[0] ) . '/forms/verify.jsonl' }
sub consent_file { return _lz( $_[0] ) . '/forms/consent.jsonl' }

# The hours a hold lives: the conf's number, whole, 1 to MAX_HOURS; anything else
# is the default, said so by the caller's validation (form_conf_problems).
sub hours {
    my ($v) = @_;
    return $DEFAULT_HOURS unless defined $v && $v =~ /\A\d{1,3}\z/ && $v >= 1 && $v <= $MAX_HOURS;
    return 0 + $v;
}

# [ entries ] or undef when the store is there and will not read (a fault).
sub _read {
    my ($docroot) = @_;
    my $f = store_file($docroot);
    open my $fh, '<:raw', $f or return $!{ENOENT} ? [] : cannot_read( 'the confirmation store', $f );
    my ( @e, $n );
    while ( my $line = <$fh> ) {
        $n++;
        next unless $line =~ /\S/;
        my $r = eval { JSON::PP::decode_json($line) };
        unless ( ref $r eq 'HASH' && defined $r->{h} && defined $r->{form} && defined $r->{exp} ) {
            close $fh;
            store_fault( category => 'forms', store => 'lazysite/forms/verify.jsonl',
                fault => "holds a line that is not a held submission (line $n)",
                doing => 'hold or confirm a form submission',
                effect => 'Every confirmed opt-in form refuses submissions and confirmations until it is repaired.' );
            return undef;
        }
        push @e, $r;
    }
    close $fh;
    return \@e;
}

sub _write {
    my ( $docroot, $entries ) = @_;
    my $f = store_file($docroot);
    eval { make_path( dirname($f) ) unless -d dirname($f); 1 } or return ( 0, 'cannot create the forms directory' );
    my $body = join '', map { JSON::PP->new->canonical->encode($_) . "\n" } @$entries;
    my ( $ok, $why ) = write_private_atomic( $f, $body, 0660 );
    secure_write_perms( $f, 0660 ) if $ok;
    return ( $ok, $why );
}

# Hold one submission. ( $token ) or ( undef, $reason ) where $reason is one of
#   cooldown     an open hold for this form and address is younger than COOLDOWN
#   full         the store is at MAX_PENDING
#   too-large    the submission does not fit an entry
#   fault        the store would not read or write
# %a: form, key (the address's hash), fields, ip, page, sent (a hash of the words
# the visitor was sent), hours, now
sub hold {
    my ( $docroot, %a ) = @_;
    my $now   = $a{now} // time;
    my $entry = {
        form   => $a{form},
        key    => $a{key},
        t      => $now,
        exp    => $now + 3600 * hours( $a{hours} ),
        ip     => $a{ip}   // '',
        page   => $a{page} // '',
        sent   => $a{sent} // '',
        fields => $a{fields},
    };
    return ( undef, 'too-large' ) if length( JSON::PP->new->canonical->encode($entry) ) > $MAX_ENTRY_BYTES;

    my $f = store_file($docroot);
    eval { make_path( dirname($f) ) unless -d dirname($f); 1 } or return ( undef, 'fault' );
    my $lock = store_lock($f)  or return ( undef, 'fault' );
    my $all  = _read($docroot) or return ( undef, 'fault' );

    my @live = grep { $_->{exp} > $now } @$all;
    for my $e (@live) {
        return ( undef, 'cooldown' )
            if $e->{form} eq $a{form} && ( $e->{key} // '' ) eq $a{key} && $now - $e->{t} < $COOLDOWN;
    }
    @live = grep { !( $_->{form} eq $a{form} && ( $_->{key} // '' ) eq $a{key} ) } @live;
    return ( undef, 'full' ) if @live >= $MAX_PENDING;

    require Lazysite::Auth::Credential;
    my $token = Lazysite::Auth::Credential::generate_random_hex(32);
    $entry->{h} = sha256_hex($token);
    push @live, $entry;
    my ( $ok, $why ) = _write( $docroot, \@live );
    return ( undef, 'fault' ) unless $ok;
    return ($token);
}

# Forget a hold whose message was never sent, so it is not a link nobody has.
sub drop {
    my ( $docroot, $token ) = @_;
    my $f    = store_file($docroot);
    my $lock = store_lock($f)  or return 0;
    my $all  = _read($docroot) or return 0;
    my $h    = sha256_hex( $token // '' );
    my @keep = grep { !const_eq( $_->{h}, $h ) } @$all;
    return 1 if @keep == @$all;
    return ( _write( $docroot, \@keep ) )[0];
}

# Look a token up without using it: ( 'ok', $entry ), ( 'expired', $entry ),
# ( 'unknown' ), or ( 'fault' ). Nothing is changed - a mail scanner that fetches
# the link must not confirm anyone.
sub peek {
    my ( $docroot, $token, $now ) = @_;
    $now //= time;
    return ('unknown') unless defined $token && $token =~ $TOKEN_RE;
    my $all = _read($docroot) or return ('fault');
    my $h   = sha256_hex($token);
    for my $e (@$all) {
        next unless const_eq( $e->{h}, $h );
        return ( $e->{exp} > $now ? 'ok' : 'expired', $e );
    }
    return ('unknown');
}

# Use a token: ( 'ok', $entry ), ( 'expired', $entry ), ( 'unknown' ), ( 'fault' ).
# The entry is REMOVED under the lock, so two clicks confirm once; an expired one
# is removed too, and said.
sub take {
    my ( $docroot, $token, $now ) = @_;
    $now //= time;
    return ('unknown') unless defined $token && $token =~ $TOKEN_RE;
    my $f = store_file($docroot);
    eval { make_path( dirname($f) ) unless -d dirname($f); 1 } or return ('fault');
    my $lock = store_lock($f)  or return ('fault');
    my $all  = _read($docroot) or return ('fault');
    my $h    = sha256_hex($token);
    my ( $found, @keep );
    for my $e (@$all) {
        if ( !$found && const_eq( $e->{h}, $h ) ) { $found = $e; next }
        push @keep, $e if $e->{exp} > $now;
    }
    return ('unknown') unless $found;
    my ($ok) = _write( $docroot, \@keep );
    return ('fault') unless $ok;
    return ( $found->{exp} > $now ? 'ok' : 'expired', $found );
}

# Put a taken entry back, when what it confirmed could not be delivered: the link
# works again and the submission is not lost. ( 1 ) or ( 0 ).
sub restore {
    my ( $docroot, $entry ) = @_;
    my $f    = store_file($docroot);
    my $lock = store_lock($f)  or return 0;
    my $all  = _read($docroot) or return 0;
    return 1 if grep { const_eq( $_->{h}, $entry->{h} ) } @$all;
    return ( _write( $docroot, [ @$all, $entry ] ) )[0];
}

# The consent record: ( 1 ) or ( 0, $why ). Appended under a lock.
sub consent {
    my ( $docroot, %a ) = @_;
    my $f = consent_file($docroot);
    eval { make_path( dirname($f) ) unless -d dirname($f); 1 } or return ( 0, 'cannot create the forms directory' );
    my $_store_umask = Lazysite::Util::store_umask(); # SM1518: a store file is born 0660 at most, whatever the web server's umask
    open my $fh, '>>:utf8', $f or return ( 0, "the consent record could not be opened: $!" );
    flock $fh, LOCK_EX;
    my $ok = print {$fh} JSON::PP->new->canonical->encode( {
            t       => $a{now} // time,
            form    => $a{form},
            page    => $a{page}    // '',
            address => $a{address} // '',
            sent    => $a{sent}    // '',
            ip      => $a{ip}      // '',
    } ) . "\n";
    close $fh or $ok = 0;
    secure_write_perms( $f, 0660 );
    return $ok ? (1) : ( 0, 'the consent record could not be written' );
}

# A hash of what the visitor was sent, kept in the consent record.
sub words_hash { return substr sha256_hex( $_[0] // '' ), 0, 16 }

1;

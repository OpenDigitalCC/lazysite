package Lazysite::Payments::Keys;

# SM1158 S1 (R2): THE PAYMENTS EXTENSION'S SECRETS, four per provider, each its
# own file under lazysite/payments/keys/ in the one shared store
# (Lazysite::Secrets, owner `payments`): 0600 from the moment it exists, alone
# in its file, never listed, never returned, never logged.
#
# THE KEY'S PREFIX MUST MATCH ITS SLOT, at set and again at use. What a slot
# takes is the provider's to say (key_ok), so no prefix is named here. A key
# placed in the wrong file by hand is refused at use as surely as one set
# through the action, so a live key never runs in test mode and the reverse.
use strict;
use warnings;
use Lazysite::Secrets ();
use Lazysite::Util    qw(log_event);

my $OWNER = 'payments';

sub modes { return qw(test live) }
sub kinds { return qw(secret webhook) }

sub _slot {
    my ( $class, $mode, $kind ) = @_;
    return undef unless defined $mode && $mode =~ /\A(?:test|live)\z/ && defined $kind && $kind =~ /\A(?:secret|webhook)\z/;
    return $class->secret_name( $mode, $kind );
}

# 1, 0 or undef (the file is there and this process cannot open it).
sub has {
    my ( $lz, $class, $mode, $kind ) = @_;
    my $name = _slot( $class, $mode, $kind ) // return 0;
    return Lazysite::Secrets::has( $lz, $OWNER, $name );
}

# ( 1, '' ) or ( 0, why ). The value is never in the answer.
sub set {
    my ( $lz, $class, $mode, $kind, $value ) = @_;
    my $name = _slot( $class, $mode, $kind ) // return ( 0, 'mode is test or live, kind is secret or webhook' );
    my ( $ok, $why ) = $class->key_ok( $mode, $kind, $value );
    return ( 0, $why ) unless $ok;
    ( $ok, $why ) = Lazysite::Secrets::put( $lz, $OWNER, $name, $value );
    return ( 0, $why ) unless $ok;
    log_event( 'INFO', 'payments', 'payments secret set', secret => $name );
    return ( 1, '' );
}

sub clear {
    my ( $lz, $class, $mode, $kind ) = @_;
    my $name = _slot( $class, $mode, $kind ) // return ( 0, 'mode is test or live, kind is secret or webhook' );
    my ( $ok, $why ) = Lazysite::Secrets::clear( $lz, $OWNER, $name );
    return ( 0, $why ) unless $ok;
    log_event( 'INFO', 'payments', 'payments secret cleared', secret => $name );
    return ( 1, '' );
}

# ( $value, 'ok' ), ( undef, 'absent' ), ( undef, 'unreadable' ) or
# ( undef, 'wrong-slot' ): the use of a secret. The last is a file that holds a
# key the slot does not take; it is a fault to be fixed (set the slot again),
# never a key to use anyway.
sub get {
    my ( $lz, $class, $mode, $kind ) = @_;
    my $name = _slot( $class, $mode, $kind ) // return ( undef, 'absent' );
    my ( $v, $state ) = Lazysite::Secrets::get( $lz, $OWNER, $name );
    return ( undef, $state ) unless $state eq 'ok';
    my ($ok) = $class->key_ok( $mode, $kind, $v );
    return $ok ? ( $v, 'ok' ) : ( undef, 'wrong-slot' );
}

1;

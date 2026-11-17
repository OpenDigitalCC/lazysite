package Lazysite::Payments::Stripe;

# SM1158 R1 / S1 / S2: THE STRIPE PROVIDER, the first and only module behind
# the provider seam (Lazysite::Payments::Provider).
#
# EVERYTHING THE EXTENSION KNOWS ABOUT STRIPE IS IN THIS FILE (T23, t/lint/670):
# the key prefixes, the endpoints, the field and event names, the signature
# header. The rest of the extension speaks the seam's words - a mode (test|live),
# a kind (secret|webhook), a normalised event - and names no provider.
#
# THE STRIPE PARTICULARS HERE ARE FROM THE API'S PUBLISHED SHAPE AND WERE NOT
# RE-CHECKED AGAINST THE LIVE DOCUMENTATION (this host has no network, and no
# test is allowed one). They are proved by the edge test with Stripe's own test
# keys, after S6 (SM1158, Test plan).
#
# This part (S1): which secret belongs in which slot.
use strict;
use warnings;

sub id { return 'stripe' }

# The four secrets, each its own file under lazysite/payments/keys/ (R2).
sub secret_name {
    my ( $class, $mode, $kind ) = @_;
    return undef unless defined $mode && $mode =~ /\A(?:test|live)\z/ && defined $kind && $kind =~ /\A(?:secret|webhook)\z/;
    return "stripe-$mode-$kind";
}

# ( 1, '' ) or ( 0, why ): the value belongs in that slot. A secret key starts
# sk_<mode>_ or, for a restricted key (recommended), rk_<mode>_; a webhook's
# signing secret starts whsec_ in either mode. The refusal names the slot and
# what it takes, and never repeats the value.
sub key_ok {
    my ( $class, $mode, $kind, $value ) = @_;
    return ( 0, 'the mode must be test or live' ) unless defined $mode && $mode =~ /\A(?:test|live)\z/;
    return ( 0, 'the kind must be secret or webhook' ) unless defined $kind && $kind =~ /\A(?:secret|webhook)\z/;
    return ( 0, 'a key is required' ) unless defined $value && !ref $value && length $value;
    return ( 0, 'a key is longer than 512 characters' ) if length $value > 512;
    return ( 0, 'a key is printable characters with no spaces' ) unless $value =~ /\A[\x21-\x7e]+\z/;
    if ( $kind eq 'webhook' ) {
        return ( 0, "the $mode webhook signing secret must start whsec_" ) unless $value =~ /\Awhsec_./;
        return ( 1, '' );
    }
    my $other = $mode eq 'test' ? 'live' : 'test';
    return ( 0, "this is a $other key: the $mode secret key must start sk_${mode}_ or rk_${mode}_" )
        if $value =~ /\A[sr]k_\Q$other\E_/;
    return ( 0, "the $mode secret key must start sk_${mode}_ or rk_${mode}_" )
        unless $value =~ /\A[sr]k_\Q$mode\E_./;
    return ( 1, '' );
}

1;

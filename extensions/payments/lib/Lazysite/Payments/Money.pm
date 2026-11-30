package Lazysite::Payments::Money;

# SM1158 S5/S6: AMOUNTS BETWEEN THE TWO WIRES. Odoo states an amount as a
# DECIMAL STRING in a currency (OOM pay-48: `amount`, "decimal string, the
# order's amount_total"); a payment provider and the attempt's record state it
# in WHOLE MINOR UNITS. This is the one place the two meet, in strings and
# integers only: a float never holds money.
#
# A currency with no decimals (JPY) has an exponent of 0, one with two (EUR) an
# exponent of 2. A currency of three decimals (KWD) is refused by name: the
# provider takes it only in tens of a thousandth, and nothing here guesses at
# that. Every other code is read as two decimals, which is what ISO 4217 says of
# all but the two lists below.
use strict;
use warnings;

my %ZERO = map { $_ => 1 } qw(BIF CLP DJF GNF JPY KMF KRW MGA PYG RWF UGX UYI VND VUV XAF XOF XPF);
my %THREE = map { $_ => 1 } qw(BHD IQD JOD KWD LYD OMR TND);

# 0 or 2, or undef for a currency this extension does not convert.
sub exponent {
    my ($cur) = @_;
    return undef unless defined $cur && !ref $cur && $cur =~ /\A[A-Za-z]{3}\z/;
    $cur = uc $cur;
    return undef if $THREE{$cur};
    return $ZERO{$cur} ? 0 : 2;
}

# to_minor( '19.99', 'EUR' ) -> ( 1999, '' ) or ( undef, why ). More decimals than
# the currency has is refused unless the extra ones are zeros; an amount of zero
# or one over twelve digits is refused.
sub to_minor {
    my ( $dec, $cur ) = @_;
    my $e = exponent($cur);
    return ( undef, 'the currency is not one this extension converts' ) unless defined $e;
    return ( undef, 'the amount is not a decimal number' ) unless defined $dec && !ref $dec && $dec =~ /\A([0-9]{1,12})(?:\.([0-9]{1,12}))?\z/;
    my ( $whole, $frac ) = ( $1, $2 // '' );
    my $extra = length $frac > $e ? substr( $frac, $e ) : '';
    return ( undef, 'the amount has more decimals than the currency' ) if $extra =~ /[1-9]/;
    $frac = substr( $frac, 0, $e );
    $frac .= '0' x ( $e - length $frac );
    my $minor = $whole . $frac;
    $minor =~ s/\A0+(?=[0-9])//;
    return ( undef, 'the amount must be above zero' ) unless $minor =~ /\A[1-9][0-9]{0,11}\z/;
    return ( $minor + 0, '' );
}

# to_decimal( 1999, 'EUR' ) -> '19.99'. undef when the currency is not converted
# or the value is not whole minor units.
sub to_decimal {
    my ( $minor, $cur ) = @_;
    my $e = exponent($cur);
    return undef unless defined $e && defined $minor && !ref $minor && $minor =~ /\A-?[0-9]{1,12}\z/;
    my $neg = $minor =~ s/\A-// ? '-' : '';
    return $neg . $minor                                   if $e == 0;
    $minor = ( '0' x ( $e + 1 - length $minor ) ) . $minor if length $minor <= $e;
    return $neg . substr( $minor, 0, length($minor) - $e ) . '.' . substr( $minor, -$e );
}

1;

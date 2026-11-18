#!/usr/bin/perl
# SM1158 S2 / T23: THE PROVIDER'S WIRE IS IN ITS MODULE AND NOWHERE ELSE.
#
# The payments extension has a seam: one module per provider behind one
# interface (Lazysite::Payments::Provider). A provider's endpoints, its field and
# event names, its key prefixes and its signature header are that module's own,
# so that a second provider is a second module and no other file changes. This
# holds the line: no file of the extension but the Stripe module names a Stripe
# host, path, key prefix, header, field or event; the endpoint (lazysite-pay.pl,
# S4) and every other module speak the seam's words.
#
# A plain `stripe` is not a wire name: it is the provider's id, in the config's
# default and the descriptor's prose. What is banned is how Stripe is spoken to.
# Comments are left out, as lint 240 and 321 leave them: prose may name the
# boundary it describes, code may not.
#
# THE SCAN IS PROVED BOTH WAYS. It must find tokens in the Stripe module itself
# (a scan that matches nothing would pass on every file, the vacuous green), and
# a token planted in another module's text must fail it.
use strict;
use warnings;
use Test::More;
use File::Find ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();

# The wire names. `livemode` is not here: it is the seam's own word for the
# test-or-live flag on a normalised event.
my @TOKENS = (
    qr/stripe\.com/i, qr{/v1/}, qr/Stripe-Signature/i, qr/\b[sr]k_/, qr/\bwhsec_/,
    qr/checkout\.session/, qr/payment_intent/, qr/client_reference_id/, qr/balance_transaction/, qr/payment_status/,
    qr/latest_charge/, qr/unit_amount/, qr/price_data/, qr/line_items/, qr/Idempotency-Key/i, qr/\bamount_total\b/,
);

# The names a text carries in its code: comment lines and POD are dropped.
sub wire_names {
    my ($text) = @_;
    my ( @found, $pod );
    for my $line ( split /\n/, $text ) {
        if    ( $line =~ /^=(?:pod|head\d|over|item|back|begin|for|encoding)\b/ ) { $pod = 1; next }
        elsif ( $line =~ /^=cut\b/ )                                              { $pod = 0; next }
        next if $pod;
        ( my $code = $line ) =~ s/^\s*#.*\z//;
        for my $re (@TOKENS) { push @found, "$&" if $code =~ $re }
    }
    return @found;
}

sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; return scalar <$fh> }

# What the seam covers: the descriptor, the payload lib but for the provider's own
# module, and the endpoint when it exists.
my $own = "$root/extensions/payments/lib/Lazysite/Payments/Stripe.pm";
my @files = grep { -f } "$root/extensions/payments.pl", "$root/lazysite-pay.pl";
File::Find::find( { no_chdir => 1, wanted => sub { push @files, $File::Find::name if -f $_ && /\.(?:pm|pl)\z/ && $_ ne $own } },
    "$root/extensions/payments" );

ok( scalar(@files) >= 5, 'the extension has files to hold the line on (' . scalar(@files) . ')' );
ok( -f $own, 'the Stripe module is where the seam says' );

subtest 'the scan is not vacuous: it finds the wire in the Stripe module' => sub {
    my %seen = map { $_ => 1 } wire_names( slurp($own) );
    ok( ( grep { /stripe\.com/ } keys %seen ), 'it finds a Stripe host' );
    ok( ( grep { /Stripe-Signature/i } keys %seen ), 'it finds the signature header' );
    ok( ( grep { /\b[sr]k_/ } keys %seen ), 'it finds a key prefix' );
    ok( ( grep { /whsec_/ } keys %seen ), 'it finds the webhook secret prefix' );
    ok( ( grep { /payment_intent|client_reference_id|price_data/ } keys %seen ), 'it finds the field names' );
    ok( ( grep { /checkout\.session/ } keys %seen ), 'it finds the event names' );
};

subtest 'no other file of the extension names the wire' => sub {
    for my $f ( sort @files ) {
        my @w = wire_names( slurp($f) );
        ( my $rel = $f ) =~ s{\A\Q$root\E/}{};
        is_deeply( \@w, [], "$rel names no provider wire name" );
    }
};

subtest 'a name planted in another module fails the scan' => sub {
    my ($victim) = grep { /Keys\.pm\z/ } @files;
    my $clean = slurp($victim);
    is_deeply( [ wire_names($clean) ], [], 'the module is clean as it stands' );
    for my $plant (
        'my $u = "https://api.stripe.com/v1/charges";',                       'my $h = "Stripe-Signature";',
        'return 1 if $k =~ /^sk_live_/;',                                     'my $e = "checkout.session.completed";',
        'my $f = $obj->{payment_intent};',                                    'my %p = ( client_reference_id => 1 );',
        'my $k = "whsec_x";',                                                 '$h{"Idempotency-Key"} = 1;',
    ) {
        my @w = wire_names("$clean\n$plant\n");
        ok( scalar @w, "planted: $plant" );
    }
    is_deeply( [ wire_names("$clean\n# the stripe.com host is the provider module's\n") ], [], 'a comment naming it is prose, not code' );
    is_deeply( [ wire_names("$clean\n=head1 NOTES\n\nUses api.stripe.com.\n\n=cut\n") ], [], 'and so is POD' );
    is_deeply( [ wire_names("$clean\nmy \$provider = 'stripe';\n") ], [], 'the provider\'s id alone is not a wire name' );
};

done_testing();

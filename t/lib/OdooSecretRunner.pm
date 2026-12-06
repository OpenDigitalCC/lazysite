package OdooSecretRunner;

# SM1546: WHAT OOM 0.60'S RUNNER DOES WITH A CUSTOM CHANGE'S `secret`, ON THE
# SNAPSHOT THAT PREDATES IT.
#
# t/vendor/oom is OOM 0.44. boom 0.60 (the release shop.guest_basket needs) lets
# apply_custom answer `secret => { name => value }` beside `returned`: its Runner
# keeps the secret out of the journal and puts it in the IN-MEMORY result's custom
# entry, `returned` merged with it and `secret => [names]` naming them, and the
# result it saves leaves them out (Odoo::Ops::Result::to_hash_kept). The snapshot's
# Runner knows none of that. This wraps Runner->apply to do the same for the test
# operation, so the extension is exercised against the 0.60 contract: the journal
# the (unchanged) Runner writes has no secret, the result in memory has it.
#
# Only for the test operation shopsec.guest's class, and only in a test.
use strict;
use warnings;

my $installed;

sub install {
    return if $installed++;
    require Odoo::Ops::Runner;
    require LazysiteTest::OdooSecret::Guest;
    no warnings 'redefine';
    my $orig = \&Odoo::Ops::Runner::apply;
    *Odoo::Ops::Runner::apply = sub {
        my @held;
        my $oc = \&LazysiteTest::OdooSecret::Guest::apply_custom;
        local *LazysiteTest::OdooSecret::Guest::apply_custom = sub {
            my $out = $oc->(@_);
            push @held, delete $out->{secret} if ref $out eq 'HASH' && ref $out->{secret} eq 'HASH';
            return $out;
        };
        my $res = $orig->(@_);
        if ( @held && ref $res && $res->can('custom') ) {
            my ($c) = grep { ( $_->{kind} // '' ) eq 'guest-basket' } @{ $res->custom || [] };
            if ($c) {
                my %s = map { %$_ } @held;
                $c->{returned} = { %{ ref $c->{returned} eq 'HASH' ? $c->{returned} : {} }, %s };
                $c->{secret}   = [ sort keys %s ];
            }
        }
        return $res;
    };
    return;
}

1;

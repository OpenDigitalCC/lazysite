package LazysiteTest::OdooOps::PaySettle;

# Test pack (SM1158 S6, n962): a fixture in the SHAPE of OOM's pay.settle (boom 0.51): a WRITE
# operation whose parameters are the engine's - the provider, the order and its
# version, the amount, the payment's id, `postings`, a JSON parameter no request can
# feed, and the order's `access_token`, a secret. It writes one row of the fixture's fake model,
# with the posting's journal in the quantity, so a test can see what reached Odoo. Fake model
# names, as the rest of the pack: this is a fixture of the shape and not of OOM's pack.
use strict;
use warnings;
use parent -norequire, 'Odoo::Ops::Operation';
BEGIN { eval { require Odoo::Ops::Operation; 1 } }    # absent: the file still compiles

sub op_name { 'pay.settle' }
sub summary { 'Record a provider payment against an order, as the service credential' }

sub params {
    return {
        provider       => { type => 'str',  required => 1 },
        provider_id    => { type => 'int',  required => 1 },
        order          => { type => 'str',  required => 1 },
        version        => { type => 'str',  required => 1 },
        amount         => { type => 'str',  required => 1 },
        currency       => { type => 'str',  required => 1 },
        payment_intent => { type => 'str',  required => 1 },
        postings       => { type => 'json', required => 1 },
        access_token   => { type => 'str',  required => 1 },
        fee            => { type => 'str' },
        livemode       => { type => 'bool' },
    };
}
sub read_scope  { return {} }
sub write_scope { return { 'x.basket' => ['create'] } }

sub plan {
    my ($self) = @_;
    my $plan = $self->new_plan( input_count => 1 );
    my $p = $self->param('postings');
    $plan->add( bucket => 'recorded', action => 'create', model => 'x.basket',
        vals => { basket_key => $self->param('payment_intent'), product_id => $self->param('provider_id'),
            qty => ( ref $p eq 'HASH' ? $p->{journal_id} : 0 ) } );
    return $plan;
}

1;

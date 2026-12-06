package LazysiteTest::OdooSecret::Guest;

# Test pack (SM1546): a WRITE whose one custom change answers a value the
# operation marks secret, in the shape of boom's shop.guest_basket: `returned`
# carries the order and its name, `secret` carries the access token. It touches no
# Odoo. $TOKEN is set by the test.
use strict;
use warnings;
use parent -norequire, 'Odoo::Ops::Operation';
BEGIN { eval { require Odoo::Ops::Operation; 1 } }    # absent: the file still compiles

our $TOKEN = 'unset';

sub op_name     { 'shopsec.guest' }
sub summary     { 'Open a guest basket and answer its access token' }
sub params      { return { name => { type => 'str', required => 1 } } }
sub read_scope  { return {} }
sub write_scope { return {} }
sub writes      { 1 }
sub buckets     { return [ { name => 'opened', meaning => 'a guest basket' } ] }
sub holds       { return [] }

sub plan {
    my ($self) = @_;
    my $plan = $self->new_plan( input_count => 1 );
    $plan->add( bucket => 'opened', action => 'custom', handler => $self->op_name, kind => 'guest-basket',
        model => 'x.basket', id => 1, key => 'guest:1', vals => { name => $self->param('name') } );
    return $plan;
}

sub apply_custom {
    my ( $class, $client, $c ) = @_;
    return { id => 1, reported => 'create', returned => { order => 7, name => $c->{vals}{name} },
        secret => { access_token => $TOKEN } };
}

sub undo_custom { return ( {}, undef ) }

1;

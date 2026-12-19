package LazysiteTest::OdooOps::ShopAbandoned;

# Test pack (SM1480, ruling 372): a fixture in the SHAPE of OOM's shop.abandoned (boom 0.62, shop
# 1.10.0): a WRITE operation that takes `website`, `days` and `limit`, plans one `cancel-abandoned`
# change for each quotation the test names, and answers each as the README does:
# `returned` { order, name, cancelled (1 or 0), skipped (the reason, when 0), state, was }.
# It runs as the service login itself: a request as any other login is `refused/service-only`, as
# the pack's `service_only` check refuses a portal or public login. The vendored OOM is 0.65 (SM1588) and has
# no shop pack, which is why the shape is a fixture (basket plan, section 13).
#
# KNOBS (package variables the test sets):
#   $STAFF    the one login that is not a portal or public login
#   @ORDERS   the quotations Odoo would find: { id, name, partner, changed }; `changed` makes the
#             apply skip it ("it was written since the plan")
#   @SEEN     what each plan was run as: { login, key_file, days, limit }
use strict;
use warnings;
use parent -norequire, 'Odoo::Ops::Operation';
BEGIN { eval { require Odoo::Ops::Operation; 1 } }    # absent: the file still compiles

our $STAFF = 'shop-service';
our @ORDERS;
our @SEEN;

sub op_name { 'shop.abandoned' }
sub summary { 'Cancel the website\'s quotations untouched for days and carrying no payment' }

sub params {
    return {
        website => { type => 'int' },
        days    => { type => 'int', default => 30 },
        limit   => { type => 'int', default => 200 },
    };
}
sub read_scope  { return {} }
sub write_scope { return { 'x.basket' => ['create'] } }
sub buckets     { return [ { name => 'cancel', meaning => 'an untouched, unpaid quotation is cancelled' } ] }
sub holds       { return [] }

sub plan {
    my ($self) = @_;
    my $cfg   = $self->ctx->config;
    my $login = $cfg->get('login') // '';
    push @SEEN, { login => $login, key_file => $cfg->get('api_key_file') // '', days => $self->param('days'), limit => $self->param('limit') };
    Odoo::Error->throw( kind => 'refused', code => 'service-only', message => 'shop.abandoned runs as the service login: a visitor\'s or a customer\'s login may not run it',
        fix => 'run it from the site\'s server with its service credential' ) if $login ne $STAFF;
    my $days = $self->param('days');
    my $lim  = $self->param('limit');
    Odoo::Error->throw( kind => 'usage', message => 'days is at least 1' )       if $days < 1;
    Odoo::Error->throw( kind => 'usage', message => 'limit is 1 to 1000' )       if $lim < 1 || $lim > 1000;
    my $plan = $self->new_plan( input_count => scalar @ORDERS );
    my $n    = 0;
    for my $o (@ORDERS) {
        last if ++$n > $lim;
        $plan->add( bucket => 'cancel', action => 'custom', handler => 'shop.abandoned', kind => 'cancel-abandoned',
            model => 'x.basket', id => $o->{id}, key => "order:$o->{id}",
            vals => { name => $o->{name}, partner => $o->{partner} // '', changed => $o->{changed} ? 1 : 0 } );
    }
    return $plan;
}

sub apply_custom {
    my ( $class, $client, $c ) = @_;
    my $v = $c->{vals};
    return { id => $c->{id}, returned => { order => $c->{id}, name => $v->{name}, cancelled => 0, skipped => 'it was written since the plan', state => 'draft' } }
        if $v->{changed};
    return { id => $c->{id}, returned => { order => $c->{id}, name => $v->{name}, cancelled => 1, state => 'cancel', was => 'draft' } };
}

sub undo_custom { return ( {}, undef ) }

1;

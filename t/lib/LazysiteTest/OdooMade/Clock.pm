package LazysiteTest::OdooMade::Clock;

# Test pack (n923b): a clock-in that holds when the person sent no position, as an attendance
# write does: `position` is optional, and its absence is a held change, not an empty plan.
use strict;
use warnings;
use parent -norequire, 'Odoo::Ops::Operation';
BEGIN { eval { require Odoo::Ops::Operation; 1 } }    # absent: the file still compiles

sub op_name     { 'test.clock' }
sub summary     { 'Clock in; held without a position, for tests' }
sub pack        { undef }
sub params      { return { name => { type => 'str', required => 1 }, position => { type => 'str' } } }
sub read_scope  { return { 'res.partner' => ['search_read'] } }
sub write_scope { return { 'res.partner' => ['create'] } }
sub writes      { 1 }
sub buckets     { return [ { name => 'made', meaning => 'a clock-in made' }, { name => 'nopos', meaning => 'held for want of a position' } ] }
sub holds       { return [ { bucket => 'nopos', meaning => 'no position was sent' } ] }

sub plan {
    my ($self) = @_;
    my $plan = $self->new_plan( input_count => 1 );
    my $pos  = $self->param('position');
    if ( defined $pos && length $pos ) {
        $plan->add( bucket => 'made', action => 'create', model => 'res.partner', key => 'clock:new', ref => 'new', unique_by => 'name', vals => { name => $self->param('name') } );
    }
    else {
        $plan->add( bucket => 'nopos', action => 'hold', key => 'clock:hold', reason => 'no position was sent', vals => {} );
    }
    return $plan;
}

1;

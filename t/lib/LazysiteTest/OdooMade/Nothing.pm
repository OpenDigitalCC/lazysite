package LazysiteTest::OdooMade::Nothing;

# Test pack (n923b): a write whose plan holds no change at all, so what it applies answers no
# change and no count - the answer a pooled site's held write came back as.
use strict;
use warnings;
use parent -norequire, 'Odoo::Ops::Operation';
BEGIN { eval { require Odoo::Ops::Operation; 1 } }    # absent: the file still compiles

sub op_name     { 'test.nothing' }
sub summary     { 'A write that plans nothing, for tests' }
sub pack        { undef }
sub params      { return { name => { type => 'str', required => 1 } } }
sub read_scope  { return { 'res.partner' => ['search_read'] } }
sub write_scope { return { 'res.partner' => ['create'] } }
sub writes      { 1 }
sub buckets     { return [ { name => 'made', meaning => 'a partner made' } ] }

sub plan {
    my ($self) = @_;
    return $self->new_plan( input_count => 0 );
}

1;

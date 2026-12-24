package LazysiteTest::OdooVary::Snap;

# Test pack (SM1658): a read operation whose parameters a test changes while the
# process runs, as a pack's code changes between two releases at the same OOM
# version. $EXTRA is merged into the declaration; $DROP names declared
# parameters to leave out. Fake model names: fixture, in the shape a pack takes.
use strict;
use warnings;
use parent -norequire, 'Odoo::Ops::Operation';
BEGIN { eval { require Odoo::Ops::Operation; 1 } }    # absent: the file still compiles

our $EXTRA = {};
our $DROP  = [];
our $RUNS  = 0;     # how many times the operation's report was made
our $HOOK;          # a code ref called each time the declaration is asked for

sub op_name    { 'vary.snap' }
sub summary    { 'A snapshot whose parameters change between releases' }
sub read_scope { return { 'x.product' => ['search_read'] } }

sub params {
    $HOOK->() if $HOOK;
    my %p = ( limit => { type => 'int', default => 20 }, %{$EXTRA} );
    delete @p{ @{$DROP} };
    return \%p;
}

sub report {
    my ($self) = @_;
    $RUNS++;
    my $rows = $self->model('x.product')
        ->search_read( [], ['name'], limit => $self->param('limit') );
    return { rows => $rows, fields => [qw(name)], max_age => $self->param('max_age') };
}

1;

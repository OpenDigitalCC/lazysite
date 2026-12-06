package LazysiteTest::OdooSecret::Password;

# Test pack (SM1546): an operation APPLIED AT ONCE that takes a secret of the
# request, in the shape of boom's shop.password and OOM's core.credential: one
# declared parameter (the token), the password a secret named by secret_names and
# given only to perform(). It touches no Odoo; it keeps what perform was given in
# @SEEN, so a test can tell the value arrived and that it was never kept anywhere
# else.
use strict;
use warnings;
use parent -norequire, 'Odoo::Ops::Operation';
BEGIN { eval { require Odoo::Ops::Operation; 1 } }    # absent: the file still compiles

our @SEEN;

sub op_name      { 'shopsec.password' }
sub summary      { 'Set a password from a mailed token, at once' }
sub immediate    { 1 }
sub writes       { 0 }
sub read_scope   { return {} }
sub write_scope  { return {} }
sub params       { return { token => { type => 'str', required => 1 } } }
sub secret_names { return ('password') }

sub run {
    require Odoo::Error;
    Odoo::Error->throw( kind => 'usage', message => 'shopsec.password is applied at once and keeps nothing',
        fix => 'call perform with the secret in memory' );
}

sub perform {
    my ( $self, %secret ) = @_;
    push @SEEN, { token => $self->param('token'), %secret };
    # a fault whose message repeats the secret, as an operation or Odoo could write one
    die "refused for $secret{password}\n" if $self->param('token') eq 'leak';
    return { ok => 1, verified => ( defined $secret{password} && length $secret{password} ? 1 : 0 ) };
}

1;

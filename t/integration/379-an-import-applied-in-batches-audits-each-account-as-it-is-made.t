#!/usr/bin/perl
# SM1615: THROUGH THE MANAGER API, a 60-row import applies over three requests;
# the per-account audit rows are in the trail after the first partial reply (not
# only after the last), the run id is accepted through the API, and the
# dispatcher writes exactly one accounts-import-apply row for the whole apply.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper     qw(repo_root);
use ManagerSession qw(new_site);

my $root = repo_root();
TestHelper::cannot_run( 'a file the repository ships is missing: ' . "$root/lazysite-manager-api.pl" ) unless -f "$root/lazysite-manager-api.pl";
local $ENV{LAZYSITE_PROCESSOR} = "$root/lazysite-processor.pl";

my @ALL = qw(ui api manage_users manage_content);
my $s   = new_site( root => $root, conf => "control_api_enabled: true\n" );
my $d   = $s->docroot;
$s->add_user( 'op', 'pw-op-0123456789' );
$s->grant( 'op', 'g-op', [qw(ui manage_users manage_content)], \@ALL );
$s->users( 'group-set', 'g-op', 'manager', 'on' );    # SM991: the operator

sub api {
    my ( $action, $body ) = @_;
    return $s->call( 'op', $action, ( defined $body ? ( body => $body ) : () ), query => "action=$action" );
}
sub audit { open my $fh, '<', "$d/lazysite/logs/audit.log" or return (); return <$fh> }

my $staged = api( 'accounts-import-stage',
    { accounts => [ map { { username => sprintf( 'bt%03d', $_ ), email => "bt$_\@example.org" } } 1 .. 60 ] } );
ok( $staged->{ok}, 'sixty accounts staged' ) or diag( $staged->{error} // '' );
my $id = $staged->{id};

my $r1 = api( 'accounts-import-apply', { id => $id, confirm => $id } );
ok( $r1->{ok} && $r1->{partial}, 'the first request is partial' ) or diag( $r1->{error} // '' );
is( $r1->{done}, 25, '25 done' );
ok( length( $r1->{run} // '' ), 'it names the run' );
my @rows1 = grep { /user-account-approve/ } audit();
is( scalar @rows1, 25, 'the 25 per-account audit rows are in the trail before the apply has finished' );
is( scalar( grep { /accounts-import-apply/ } audit() ), 0, 'and the dispatcher has written no apply row yet' );

my $no = api( 'accounts-import-apply', { id => $id, confirm => $id } );
ok( !$no->{ok} && $no->{kind} eq 'conflict', 'a second apply without the run id is refused' );
like( $no->{error}, qr/started by op on /, 'naming who started it' );

my $r2 = api( 'accounts-import-apply', { id => $id, confirm => $id, run => $r1->{run} } );
ok( $r2->{ok} && $r2->{partial}, 'the run id is accepted through the API' ) or diag( $r2->{error} // '' );
is( $r2->{done},                                       50, '50 done' );
is( scalar( grep { /user-account-approve/ } audit() ), 50, 'fifty rows by then' );

my $r3 = api( 'accounts-import-apply', { id => $id, confirm => $id, run => $r1->{run} } );
ok( $r3->{ok} && $r3->{finished}, 'the third request finishes' ) or diag( $r3->{error} // '' );
is( scalar @{ $r3->{created} }, 60, 'its answer carries the whole run' );
is( scalar( grep { /user-account-approve/ } audit() ), 60, 'sixty per-account rows' );
my @apply = grep { /accounts-import-apply.*\| ok \|/ } audit();
is( scalar @apply, 1, 'exactly one accounts-import-apply row for the whole apply (the refused second apply has its own, failed, row)' );
like( $apply[0], qr/created 60/, 'carrying the totals' );
is( scalar( grep { /accounts-import-apply.*\| fail \|/ } audit() ), 1, 'and the one refusal is recorded as a failure' );

done_testing();

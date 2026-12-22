#!/usr/bin/perl
# SM1615: THROUGH THE MANAGER API, a 60-row import applies over several requests;
# the per-account audit rows are in the trail after each partial reply (not only
# after the last), the run id is accepted through the API, and the dispatcher
# writes exactly one accounts-import-apply row for the whole apply.
#
# A request stops at 25 rows or 10 seconds, whichever comes first, so how many
# rows one request does depends on the host: the build machine did 18 where
# ai-dev did 25. The assertions are on what holds either way: each partial reply
# does between 1 and 25 rows, the audit trail holds exactly as many account rows
# as the reply says are done, and the run ends with all 60.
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
sub approve_rows { return scalar grep { /user-account-approve/ } audit() }

my $staged = api( 'accounts-import-stage',
    { accounts => [ map { { username => sprintf( 'bt%03d', $_ ), email => "bt$_\@example.org" } } 1 .. 60 ] } );
ok( $staged->{ok}, 'sixty accounts staged' ) or diag( $staged->{error} // '' );
my $id = $staged->{id};

my $r1 = api( 'accounts-import-apply', { id => $id, confirm => $id } );
ok( $r1->{ok} && $r1->{partial}, 'the first request is partial' ) or diag( $r1->{error} // '' );
ok( ( $r1->{done} // 0 ) >= 1 && ( $r1->{done} // 0 ) <= 25, 'it did between 1 and 25 rows' ) or diag( "done: " . ( $r1->{done} // 'none' ) );
ok( length( $r1->{run} // '' ), 'it names the run' );
is( approve_rows(), $r1->{done}, 'the per-account audit rows of the rows done are in the trail before the apply has finished' );
is( scalar( grep { /accounts-import-apply/ } audit() ), 0, 'and the dispatcher has written no apply row yet' );

my $no = api( 'accounts-import-apply', { id => $id, confirm => $id } );
ok( !$no->{ok} && $no->{kind} eq 'conflict', 'a second apply without the run id is refused' );
like( $no->{error}, qr/started by op on /, 'naming who started it' );

# Carry the run on with its id until it finishes; 60 requests is far more than any host needs.
my ( $last, $prev, $bad ) = ( $r1, $r1->{done} // 0, 0 );
for ( 1 .. 60 ) {
    my $r = api( 'accounts-import-apply', { id => $id, confirm => $id, run => $r1->{run} } );
    unless ( $r->{ok} ) { diag( $r->{error} // 'no answer' ); $bad++; last }
    $last = $r;
    last unless $r->{partial};
    my $done = $r->{done} // 0;
    $bad++ unless $done > $prev && $done - $prev <= 25 && approve_rows() == $done;
    $prev = $done;
}
is( $bad, 0, 'the run id is accepted through the API, and after each partial reply the trail holds a row per account done' );
ok( $last->{finished}, 'the run finishes' ) or diag( $last->{error} // '' );
is( scalar @{ $last->{created} || [] }, 60, 'its answer carries the whole run' );
is( approve_rows(),                     60, 'sixty per-account rows' );
my @apply = grep { /accounts-import-apply.*\| ok \|/ } audit();
is( scalar @apply, 1, 'exactly one accounts-import-apply row for the whole apply (the refused second apply has its own, failed, row)' );
like( $apply[0] // '', qr/created 60/, 'carrying the totals' );
is( scalar( grep { /accounts-import-apply.*\| fail \|/ } audit() ), 1, 'and the one refusal is recorded as a failure' );

done_testing();

#!/usr/bin/perl
# SM1578 (slice 3): WITHDRAWING THE GROUP OR THE CAPABILITY REFUSES THE NEXT CALL AND
# THE RECORDS REMAIN.
#
# The approved person's group stays a manual matter (the owner's decision 1), so
# withdrawing is the operator removing the account from the group or the capability
# from the group; the very next call is refused by the door, no cached grant, and
# nothing is deleted: the records stay in lazysite/aiforms/records for staff, and the
# account's thread is there to read again when the access is given back.
#
# Sabotage: cache the caller's capabilities in the server across calls (or skip the
# group check in Actions::_form_for) and a withdrawn caller still submits - this fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_account aif_tool aif_put_form aif_bug_form aif_users);

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my $d = aif_site();
aif_account( $d, 'rita', ['reporters'], [qw(mcp aiforms_submit)] );
aif_account( $d, 'sam',  ['triage'],    [qw(mcp aiforms_manage)] );
aif_put_form( $d, aif_bug_form() );
sub send_one {
    return aif_tool( $d, 'rita', 'aiforms_submit', { form => 'bug-report',
            fields => { version => '1.2.3', error_text => 'boom', summary => 's' }, agent => { category => 'errors', area => 'a', text => 't' } } );
}
sub on_disk { return scalar( () = glob("$d/lazysite/aiforms/records/*.json") ) }

my $first = send_one();
ok( $first->{ok}, 'a report is stored while the access holds' ) or diag explain $first;

subtest 'withdrawing the form\'s group answers "no such form" and keeps what was sent' => sub {
    aif_put_form( $d, { %{ aif_bug_form() }, groups => ['somebody-else'], rev => 5 } );
    my $r = send_one();
    is( $r->{kind}, 'not-found', 'the next submit is refused, as for a form that is not there' );
    is( aif_tool( $d, 'rita', 'aiforms_list_forms' )->{count}, 0, 'the form is no longer listed to her' );
    is( on_disk(), 1, 'and the earlier record is still there' );
    ok( aif_tool( $d, 'rita', 'aiforms_read_record', { id => $first->{id} } )->{ok}, 'and she may still read her own record' );
    aif_put_form( $d, { %{ aif_bug_form() }, rev => 6 } );
    ok( send_one()->{ok}, 'with the group given back, she submits again' );
    is( on_disk(), 2, 'two records now' );
};

subtest 'withdrawing the capability refuses the next call at the door' => sub {
    aif_users( $d, 'group-set', 'reporters', 'aiforms_submit', 'off' );
    my $r = aif_tool( $d, 'rita', 'aiforms_submit', { form => 'bug-report', fields => {}, agent => {} } );
    ok( $r->{_rpc_error}, 'the next call is refused' ) or diag explain $r;
    like( $r->{_rpc_error}{message}, qr/aiforms_submit/, 'naming the capability' );
    is( on_disk(), 2, 'and the records remain' );
    my $staff = aif_tool( $d, 'sam', 'aiforms_list_records' );
    is( $staff->{matched}, 2, 'staff still see both' );
    aif_users( $d, 'group-set', 'reporters', 'aiforms_submit', 'on' );
    ok( aif_tool( $d, 'rita', 'aiforms_my_records' )->{count} == 2, 'with it given back, she has her records' );
};

done_testing();

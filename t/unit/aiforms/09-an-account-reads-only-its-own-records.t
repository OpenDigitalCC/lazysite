#!/usr/bin/perl
# SM1578 (slice 2): AN ACCOUNT READS ONLY ITS OWN RECORDS.
#
# Through the real MCP server. Two reporters each submit; each sees only their own
# in aiforms_my_records; reading the other's id answers "No such record" - the same
# answer, in the same words, as for an id that was never made, so ids cannot be
# found by asking. Staff (aiforms_manage) see every record through the staff
# tools, and the person's capability reaches none of them. An id that is no id
# (a path) names nothing.
#
# Sabotage: take the account comparison out of Actions::read_record and rita reads
# tess's record - this fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_account aif_tool aif_put_form aif_bug_form);

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my $d = aif_site();
aif_account( $d, 'rita', ['reporters'], [qw(mcp aiforms_submit)] );
aif_account( $d, 'tess', ['reporters'], [qw(mcp aiforms_submit)] );
aif_account( $d, 'sam',  ['triage'],    [qw(mcp aiforms_manage)] );
aif_put_form( $d, aif_bug_form() );

sub send_report {
    my ( $who, $what ) = @_;
    return aif_tool( $d, $who, 'aiforms_submit', { form => 'bug-report',
            fields => { version => '1.2.3', error_text => "$what error", summary => "$what summary" }, agent => { category => 'errors', area => 'a', text => "$what agent" } } );
}

my $rita = send_report( 'rita', 'ritas' );
my $tess = send_report( 'tess', 'tesss' );
ok( $rita->{ok} && $tess->{ok}, 'two reports stored' ) or diag explain [ $rita, $tess ];

subtest 'each sees only their own list' => sub {
    my $r = aif_tool( $d, 'rita', 'aiforms_my_records' );
    is_deeply( [ map { $_->{id} } @{ $r->{records} } ], [ $rita->{id} ], 'rita sees hers' );
    my $t = aif_tool( $d, 'tess', 'aiforms_my_records' );
    is_deeply( [ map { $_->{id} } @{ $t->{records} } ], [ $tess->{id} ], 'tess sees hers' );
};

subtest 'another account\'s id is "no such record", in the words of an id never made' => sub {
    my $own   = aif_tool( $d, 'rita', 'aiforms_read_record', { id => $rita->{id} } );
    ok( $own->{ok}, 'her own is read' ) or diag explain $own;
    is( $own->{record}{fields}{error_text}, 'ritas error', 'with its text' );
    is_deeply( $own->{record}{agent}, { category => 'errors', area => 'a', text => 'ritas agent' }, 'and the agent part' );
    my $theirs = aif_tool( $d, 'rita', 'aiforms_read_record', { id => $tess->{id} } );
    my $none   = aif_tool( $d, 'rita', 'aiforms_read_record', { id => '20200101T000000Z-0123456789abcdef' } );
    ok( !$theirs->{ok} && !$none->{ok}, 'both refused' );
    is( $theirs->{kind}, 'not-found', 'as not found' );
    is( $theirs->{error}, $none->{error}, 'in the same words' );
    is( $theirs->{audit_detail}, $none->{audit_detail}, 'and the same audit detail' );
    unlike( join( '', %$theirs ), qr/tesss/, 'with nothing of tess\'s report' );
    my $path = aif_tool( $d, 'rita', 'aiforms_read_record', { id => '../../auth/users' } );
    is( $path->{kind}, 'not-found', 'an id that is no id names nothing' );
};

subtest 'the filters narrow the person\'s own list only' => sub {
    my $r = aif_tool( $d, 'rita', 'aiforms_my_records', { status => 'closed' } );
    is( $r->{count}, 0, 'none closed' );
    $r = aif_tool( $d, 'rita', 'aiforms_my_records', { form => 'bug-report', since => 1 } );
    is( $r->{count}, 1, 'by form and since' );
    $r = aif_tool( $d, 'rita', 'aiforms_my_records', { status => 'done' } );
    ok( $r->{_rpc_error} || ( !$r->{ok} && $r->{kind} eq 'invalid' ), 'a status that is none is refused' ) or diag explain $r;
};

subtest 'staff see every record, and the person\'s capability reaches the staff tools not at all' => sub {
    my $l = aif_tool( $d, 'sam', 'aiforms_list_records' );
    ok( $l->{ok}, 'listed' ) or diag explain $l;
    is( $l->{matched}, 2, 'both records' );
    is_deeply( [ sort map { $_->{account} } @{ $l->{records} } ], [qw(rita tess)], 'of both accounts' );
    ok( !exists $l->{records}[0]{fields}, 'the list carries no field text' );
    my $one = aif_tool( $d, 'sam', 'aiforms_read_record_staff', { id => $tess->{id} } );
    ok( $one->{ok}, 'staff read any record' ) or diag explain $one;
    is( $one->{record}{account}, 'tess', 'naming its account' );
    ok( $one->{untrusted}, 'and marking it untrusted' );
    my $by_rita = aif_tool( $d, 'rita', 'aiforms_list_records' );
    ok( $by_rita->{_rpc_error}, 'the person\'s capability does not reach the staff list' );
    my $f = aif_tool( $d, 'sam', 'aiforms_list_records', { account => 'rita' } );
    is( $f->{matched}, 1, 'staff may filter by account' );
};

done_testing();

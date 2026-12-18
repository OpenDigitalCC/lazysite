#!/usr/bin/perl
# SM1578 (slice 3): STAFF READ EVERY RECORD AND THE AGENT NOTES COUNT BY CATEGORY AND
# AREA.
#
# Through the real MCP server. Three reporters send reports on the bug-report form
# with agent parts of different categories and areas. Staff list all three, filter by
# status, read any one whole; `aiforms_agent_notes` counts, for each choice field of
# the agent part (category, and area when it is a choice), how many records gave each
# value, and filters by `since`; free text is not counted; a form that does not
# exist is "no such form"; the person's capability reaches none of it.
#
# Sabotage: count the wrong field (or all records, ignoring `since`) in
# Actions::agent_notes and the counts here are wrong - this fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_account aif_tool aif_put_form aif_bug_form);

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my $d = aif_site();
aif_account( $d, $_, ['reporters'], [qw(mcp aiforms_submit)] ) for qw(rita tess ivy);
aif_account( $d, 'sam', ['triage'], [qw(mcp aiforms_manage)] );
my $form = aif_bug_form();
for my $f ( @{ $form->{agent_fields} } ) { $f->{type} = 'choice', $f->{choices} = [qw(docs api upload other)] if $f->{name} eq 'area' }
aif_put_form( $d, $form );

sub report {
    my ( $who, $cat, $area ) = @_;
    my $r = aif_tool( $d, $who, 'aiforms_submit', { form => 'bug-report',
            fields => { version => '1.2.3', error_text => "from $who", summary => 's' }, agent => { category => $cat, area => $area, text => "free text of $who" } } );
    ok( $r->{ok}, "${who}'s report is stored" ) or diag explain $r;
    return $r->{id};
}
my %id;
$id{rita} = report( 'rita', 'errors',        'upload' );
$id{tess} = report( 'tess', 'errors',        'docs' );
$id{ivy}  = report( 'ivy',  'documentation', 'docs' );

subtest 'staff list and read every record' => sub {
    my $l = aif_tool( $d, 'sam', 'aiforms_list_records', { form => 'bug-report' } );
    is( $l->{matched}, 3, 'all three' );
    is_deeply( [ sort map { $_->{account} } @{ $l->{records} } ], [qw(ivy rita tess)], 'of three accounts' );
    ok( aif_tool( $d, 'sam', 'aiforms_set_status', { id => $id{tess}, status => 'closed' } )->{ok}, 'one is closed' );
    is( aif_tool( $d, 'sam', 'aiforms_list_records', { status => 'closed' } )->{matched}, 1, 'filtered by status' );
    is( aif_tool( $d, 'sam', 'aiforms_list_records', { status => 'received' } )->{matched}, 2, 'the others by theirs' );
    is( aif_tool( $d, 'sam', 'aiforms_list_records', { account => 'ivy' } )->{records}[0]{id}, $id{ivy}, 'by account' );
    my $pg = aif_tool( $d, 'sam', 'aiforms_list_records', { limit => 1, offset => 1 } );
    is( scalar( @{ $pg->{records} } ) . '/' . $pg->{matched}, '1/3', 'with a page: one of three' );
    for my $who (qw(rita tess ivy)) {
        my $s = aif_tool( $d, 'sam', 'aiforms_read_record_staff', { id => $id{$who} } );
        is( $s->{record}{fields}{error_text}, "from $who", "${who}'s record, whole" );
        is( $s->{record}{agent}{text}, "free text of $who", "${who}'s agent part" );
    }
};

subtest 'the agent notes count by category and area' => sub {
    my $n = aif_tool( $d, 'sam', 'aiforms_agent_notes', { form => 'bug-report' } );
    ok( $n->{ok}, 'counted' ) or diag explain $n;
    is( $n->{records}, 3, 'three records with an agent part' );
    is_deeply( $n->{counts}{category}, { errors => 2, documentation => 1 }, 'by category' );
    is_deeply( $n->{counts}{area},     { upload => 1, docs => 2 },          'by area' );
    ok( !exists $n->{counts}{text}, 'free text is not counted' );
    my $since = aif_tool( $d, 'sam', 'aiforms_agent_notes', { form => 'bug-report', since => time + 3600 } );
    is( $since->{records}, 0, 'a later `since` counts none' );
    is( aif_tool( $d, 'sam', 'aiforms_agent_notes', { form => 'nope' } )->{kind}, 'not-found', 'a form that is not there' );
    is( aif_tool( $d, 'sam', 'aiforms_agent_notes', { form => '../x' } )->{kind}, 'invalid', 'a name that is no name' );
};

subtest 'the person\'s capability reaches none of it' => sub {
    for my $t (qw(aiforms_agent_notes aiforms_list_records aiforms_read_record_staff aiforms_reply aiforms_set_status)) {
        ok( aif_tool( $d, 'rita', $t, { form => 'bug-report', id => $id{rita}, text => 'x', status => 'closed' } )->{_rpc_error}, "$t is refused to a reporter" );
    }
};

done_testing();

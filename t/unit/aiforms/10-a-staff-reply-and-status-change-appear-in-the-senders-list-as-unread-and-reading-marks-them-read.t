#!/usr/bin/perl
# SM1578 (slice 3): A STAFF REPLY AND STATUS CHANGE APPEAR IN THE SENDER'S LIST AS
# UNREAD, AND READING MARKS THEM READ.
#
# Through the real MCP server. A reporter submits; staff reply (and in the same call
# ask a question) and later file it with a reference. The reporter's own list shows
# the status and the count of unread replies; another reporter's list shows
# nothing of it; reading the record shows the thread and the reference and clears
# the count; a second reply makes the count one again. A reference goes only with
# `filed`, a status that is none is refused, and a reply to a record that is not
# there is "no such record".
#
# Sabotage: take the `seen_by_sender` update out of Actions::read_record and the
# count never clears - this fails.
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

my $r = aif_tool( $d, 'rita', 'aiforms_submit', { form => 'bug-report',
        fields => { version => '1.2.3', error_text => 'boom', summary => 's' }, agent => { category => 'errors', area => 'a', text => 't' } } );
ok( $r->{ok}, 'a report is stored' ) or diag explain $r;
my $id = $r->{id};
sub mine { return aif_tool( $d, 'rita', 'aiforms_my_records' )->{records}[0] }

subtest 'a reply with a question shows as one unread reply and the status asking' => sub {
    my $a = aif_tool( $d, 'sam', 'aiforms_reply', { id => $id, text => 'Which theme was it?', status => 'asking' } );
    ok( $a->{ok}, 'staff reply' ) or diag explain $a;
    is( $a->{status}, 'asking', 'the status moved with it' );
    my $m = mine();
    is( $m->{status},         'asking', 'the sender\'s list shows the status' );
    is( $m->{unread_replies}, 1,        'and one unread reply' );
    is( $m->{messages},       1,        'in a thread of one' );
    is( aif_tool( $d, 'tess', 'aiforms_my_records' )->{count}, 0, 'another reporter\'s list shows nothing of it' );
};

subtest 'reading marks the thread read' => sub {
    my $g = aif_tool( $d, 'rita', 'aiforms_read_record', { id => $id } );
    ok( $g->{ok}, 'read' ) or diag explain $g;
    is_deeply( [ map { $_->{role} . ': ' . $_->{text} } @{ $g->{record}{thread} } ], ['staff: Which theme was it?'], 'the thread, by role' );
    ok( !exists $g->{record}{thread}[0]{by}, 'the sender is not shown which staff account wrote it' );
    is( mine()->{unread_replies}, 0, 'and the unread count is cleared' );
};

subtest 'a second reply and a status change are unread again' => sub {
    ok( aif_tool( $d, 'sam', 'aiforms_reply', { id => $id, text => 'Never mind, found it.' } )->{ok}, 'a plain reply' );
    my $f = aif_tool( $d, 'sam', 'aiforms_set_status', { id => $id, status => 'filed', reference => 'issue 4412' } );
    ok( $f->{ok}, 'filed with a reference' ) or diag explain $f;
    my $m = mine();
    is( $m->{status},         'filed', 'the list shows filed' );
    is( $m->{unread_replies}, 1,       'one unread reply' );
    my $g = aif_tool( $d, 'rita', 'aiforms_read_record', { id => $id } );
    is( $g->{record}{reference}, 'issue 4412', 'the reference is on the record' );
    is( mine()->{unread_replies}, 0, 'read again, cleared' );
};

subtest 'bad status changes and bad ids are refused' => sub {
    is( aif_tool( $d, 'sam', 'aiforms_set_status', { id => $id, status => 'done' } )->{kind}, 'invalid', 'a status that is none' );
    is( aif_tool( $d, 'sam', 'aiforms_set_status', { id => $id, status => 'closed', reference => 'x' } )->{kind}, 'invalid', 'a reference without filed' );
    is( aif_tool( $d, 'sam', 'aiforms_set_status', { id => $id, status => 'filed', reference => "a\nb" } )->{kind}, 'invalid', 'a reference with a line break' );
    is( aif_tool( $d, 'sam', 'aiforms_reply', { id => '20200101T000000Z-0123456789abcdef', text => 'hi' } )->{kind}, 'not-found', 'a reply to no record' );
    is( aif_tool( $d, 'sam', 'aiforms_reply', { id => $id, text => '   ' } )->{kind}, 'invalid', 'an empty reply' );
    ok( aif_tool( $d, 'rita', 'aiforms_reply', { id => $id, text => 'hi' } )->{_rpc_error}, 'the sender cannot reply as staff' );
};

done_testing();

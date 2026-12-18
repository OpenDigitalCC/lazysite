#!/usr/bin/perl
# SM1578 (slice 2): THE AUDIT LINE NAMES THE ACCOUNT, THE ACTION AND THE RECORD,
# AND NEVER A FIELD VALUE.
#
# Through the real MCP server, at the most verbose log level. A submit leaves one
# audit row: the account, the tool, the record's id as its target, the channel
# `mcp` and the request address, status ok. A refused submit leaves one row with
# status fail whose detail is the class and the declared field names, never a
# value; a submit that could not be saved (the records directory made unwritable)
# is a fail row, and what the handler's failure wrote to the error stream carries
# no value either. Reading one's own record is audited as a change (it marks the
# thread read), by id. The same holds through the control API's door: its row
# names the action and the record.
#
# The marker is in every value the AI sends; it must be in no audit row, no
# log line, and no refusal.
#
# Sabotage: take `audit_target` out of Actions::submit's answer and the row's
# target is empty - this fails; put a value in a refusal's audit_detail and the
# marker check fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_account aif_tool aif_api aif_put_form aif_bug_form aif_audit_lines aif_error_log);

$ENV{LAZYSITE_LOG_LEVEL} = 'DEBUG';

my $MARK = 'ZEBRA-MARKER-8841';
my $d = aif_site();
aif_account( $d, 'rita', ['reporters'], [qw(mcp api aiforms_submit)] );
aif_account( $d, 'sam',  ['triage'],    [qw(mcp api aiforms_manage)] );
aif_put_form( $d, aif_bug_form() );

sub body {
    return { form => 'bug-report', fields => { version => '1.2.3', error_text => "$MARK in the error", summary => "$MARK summary", @_ },
        agent => { category => 'errors', area => "$MARK area", text => "$MARK agent" } };
}
sub rows { return grep { /\| aiforms[_-]/ } aif_audit_lines($d) }

my $ok = aif_tool( $d, 'rita', 'aiforms_submit', body() );
ok( $ok->{ok}, 'a submit is stored' ) or diag explain $ok;

subtest 'a stored submit is one row: account, action, record, channel, address' => sub {
    my @r = rows();
    is( scalar @r, 1, 'one row' ) or diag join "\n", @r;
    like( $r[0], qr/\| rita \| aiforms_submit \| \Q$ok->{id}\E \| 203\.0\.113\.9 \| ok \| mcp\z/, 'naming the account, the tool, the record and the address' );
};

subtest 'a refused submit is a fail row naming fields, never a value' => sub {
    my $r = aif_tool( $d, 'rita', 'aiforms_submit', body( version => "not-$MARK", severity => "bad-$MARK", extra => $MARK ) );
    is( $r->{kind}, 'invalid', 'refused' );
    my ($row) = ( rows() )[-1];
    like( $row, qr/\| rita \| aiforms_submit \| \S* ?\| 203\.0\.113\.9 \| fail \| mcp \| invalid: version,severity \+unknown\z/, 'the class and the declared names' )
        or diag $row;
    unlike( join( "\n", $r->{error}, map { join '', $_->{say}, $_->{field} } @{ $r->{fields} } ), qr/\Q$MARK\E/, 'and the answer does not echo what was sent' );
};

subtest 'reading one\'s own record is audited by id' => sub {
    my $r = aif_tool( $d, 'rita', 'aiforms_read_record', { id => $ok->{id} } );
    ok( $r->{ok}, 'read' );
    my ($row) = ( rows() )[-1];
    like( $row, qr/\| rita \| aiforms_read_record \| \Q$ok->{id}\E \| /, 'a row naming the record' ) or diag $row;
    my $none = aif_tool( $d, 'rita', 'aiforms_read_record', { id => '20200101T000000Z-0123456789abcdef' } );
    ( $row ) = ( rows() )[-1];
    like( $row, qr/\| fail \| mcp \| not-found: no such record\z/, 'and a refused read says why, without a value' ) or diag $row;
};

subtest 'a submit that could not be saved is a fail row, and no log line carries a value' => sub {
    chmod 0500, "$d/lazysite/aiforms/records" or die $!;
    my $r = aif_tool( $d, 'rita', 'aiforms_submit', body() );
    chmod 0770, "$d/lazysite/aiforms/records";
    if ( $> == 0 ) { pass('root can write a mode 0500 directory; nothing to check') }
    else {
        is( $r->{kind}, 'not-saved', 'refused as not saved' ) or diag explain $r;
        my ($row) = ( rows() )[-1];
        like( $row, qr/\| fail \| mcp \| not-saved: record\z/, 'a fail row' ) or diag $row;
    }
    ok( index( aif_error_log(), $MARK ) < 0, 'the error stream of that call has none of the values' ) or diag aif_error_log();
};

subtest 'through the control API the row names the action and the record' => sub {
    my $r = aif_api( $d, 'rita', 'aiforms-read-record', { id => $ok->{id} } );
    ok( $r->{ok}, 'read through the API' ) or diag explain $r;
    ok( !exists $r->{audit_target}, 'the audit target is not in the answer' );
    my ($row) = ( rows() )[-1];
    like( $row, qr/\| rita \| aiforms-read-record \| \Q$ok->{id}\E \| 203\.0\.113\.9 \| ok \| api\z/, 'the API row' ) or diag $row;
};

subtest 'no row and no stream, in any of it, holds a value the AI sent' => sub {
    my $all = join "\n", aif_audit_lines($d);
    ok( index( $all, $MARK ) < 0, 'the whole audit trail is free of the marker' ) or diag $all;
    ok( index( aif_error_log(), $MARK ) < 0, 'and so is the error stream of the last call' );
    my $staff = aif_tool( $d, 'sam', 'aiforms_record_delete', { id => $ok->{id} } );
    ok( $staff->{ok}, 'staff delete the record' ) or diag explain $staff;
    my ($row) = ( rows() )[-1];
    like( $row, qr/\| sam \| aiforms_record_delete \| \Q$ok->{id}\E \| /, 'the delete is audited by id' ) or diag $row;
    my @left = glob("$d/lazysite/aiforms/records/*");
    is( scalar @left, 0, 'and neither the record nor its lock is left' ) or diag "@left";
};

done_testing();

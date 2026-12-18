#!/usr/bin/perl
# SM1578 (slice 2): A COMPLETE SUBMIT STORES ONE RECORD NAMING THE ACCOUNT, THE
# FORM'S REVISION, AND THE AGENT'S PART APART FROM THE PERSON'S.
#
# Through the real MCP server as a child: the account is the one the door verified
# from the bearer - an argument that names another account is refused at the
# door's schema, and the handler takes none - the record carries the form's
# revision (so a later change to the form leaves old records valid), the person's
# fields and the agent's answers in separate places, a status of `received`, an
# empty thread, and NOT the request address. The record is one file, mode 0660,
# nowhere a web server serves. The answer is the id, which is also the audit row's
# target, and a thank-you, nothing more.
#
# Sabotage: take the stamp of the verified account out of Actions::submit and the
# record names no account - this fails.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_account aif_tool aif_put_form aif_bug_form aif_slurp);

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my $d = aif_site();
aif_account( $d, 'rita', ['reporters'], [qw(mcp aiforms_submit)] );
aif_put_form( $d, aif_bug_form() );

my %good = (
    form   => 'bug-report',
    fields => { version => '0.17.13', error_text => 'it said: no such theme', summary => 'theme upload fails', retries => 2, repeatable => JSON::PP::true(), severity => 'high' },
    agent  => { category => 'documentation', area => 'theme upload', text => 'the docs did not say the zip needs a theme.json' },
);

subtest 'a complete submit is stored and answered with its id' => sub {
    my $r = aif_tool( $d, 'rita', 'aiforms_submit', \%good );
    ok( $r->{ok}, 'stored' ) or diag explain $r;
    like( $r->{id}, qr/\A\d{8}T\d{6}Z-[0-9a-f]{16}\z/, 'an id: the time and sixteen random hex characters' );
    is( $r->{status}, 'received', 'status received' );
    ok( !exists $r->{audit_target}, 'the audit target is read by the door and not sent' );
    my @files = glob("$d/lazysite/aiforms/records/*.json");
    is( scalar @files, 1, 'one record file' );
    is( $files[0], "$d/lazysite/aiforms/records/$r->{id}.json", 'named by its id' );
    is( sprintf( '%04o', ( stat $files[0] )[2] & 07777 ), '0660', 'private to the site\'s user and group' );
};

subtest 'the record names the account, the form revision and keeps the parts apart' => sub {
    my ($f) = glob("$d/lazysite/aiforms/records/*.json");
    my $rec = decode_json( aif_slurp($f) );
    is( $rec->{account}, 'rita',       'the verified account' );
    is( $rec->{form},    'bug-report', 'the form' );
    is( $rec->{form_rev}, 4,           'the revision it was checked against' );
    is( $rec->{status},  'received',   'status' );
    is_deeply( $rec->{thread}, [], 'no thread yet' );
    is( $rec->{fields}{version}, '0.17.13', 'the person\'s part' );
    is( $rec->{fields}{retries}, 2,         'an integer stored as a number' );
    is( $rec->{fields}{repeatable}, 1,      'a bool stored as 1' );
    is_deeply( $rec->{agent}, $good{agent}, 'the agent\'s part, apart' );
    ok( !exists $rec->{fields}{category}, 'and not among the person\'s fields' );
    ok( !exists $rec->{ip} && aif_slurp($f) !~ /203\.0\.113\.9/, 'no request address: the audit trail has it' );
    ok( $rec->{created} > 1_700_000_000 && $rec->{created} == $rec->{updated}, 'created and updated stamped' );
    is( $rec->{seen_by_sender}, 0, 'nothing read by the sender yet' );
};

subtest 'the account is the door\'s, never an argument\'s' => sub {
    my $r = aif_tool( $d, 'rita', 'aiforms_submit', { %good, account => 'mallory' } );
    ok( $r->{_rpc_error}, 'an argument naming an account is refused by the schema' ) or diag explain $r;
    my @all = map { decode_json( aif_slurp($_) )->{account} } glob("$d/lazysite/aiforms/records/*.json");
    is_deeply( \@all, ['rita'], 'and no record was made for anyone else' );
};

subtest 'the person may read it back at once' => sub {
    my $m = aif_tool( $d, 'rita', 'aiforms_my_records' );
    ok( $m->{ok}, 'listed' ) or diag explain $m;
    is( $m->{count}, 1, 'one record' );
    is( $m->{records}[0]{status}, 'received', 'with its status' );
    is( $m->{records}[0]{unread_replies}, 0, 'and no reply waiting' );
};

done_testing();

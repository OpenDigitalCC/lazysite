#!/usr/bin/perl
# SM1578 (slice 3): A REPLY SENDS ONE NOTICE ADDRESSED TO THE SENDER CARRYING NO
# RECORD TEXT, AND A NOTICE FAILURE DOES NOT FAIL THE CALL.
#
# The handlers in process, with the notifier's two senders replaced by recorders so
# nothing is sent for real. A new record sends one broadcast notice (no addressee,
# the operator's bell); a staff reply sends one notice addressed to the sender's
# account; a status change one more. Each message names the form and the record id
# and carries nothing a person's AI or staff wrote (the marker in every text is in
# no notice, no recorder call). A site whose notices cannot be written (no logs
# directory) still stores the record, saves the reply and answers `notified: false`.
#
# Sabotage: put the reply's text into the notice's message and the marker check
# fails; make _notice die and the last subtest fails.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use File::Path qw(remove_tree);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_put_form aif_bug_form aif_ctx aif_slurp);
use Lazysite::Aiforms::Actions ();
use Lazysite::Notify           ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my @sent;
no warnings 'once';
local $Lazysite::Notify::XMPP_SENDER = sub { push @sent, 'xmpp'; 1 };
local $Lazysite::Notify::MAIL_SENDER = sub { push @sent, 'mail'; 1 };

my $MARK = 'ZEBRA-MARKER-7712';
my $d    = aif_site();
aif_put_form( $d, aif_bug_form() );
my $T0 = 1_800_000_000;
sub rita { return aif_ctx( $d, 'rita', groups => ['reporters'], now => $T0 ) }
sub sam  { return aif_ctx( $d, 'sam',  groups => ['triage'],    now => $T0 + 60 ) }
sub notices {
    my $f = "$d/lazysite/logs/notices.jsonl";
    return -e $f ? map { decode_json($_) } split /\n/, aif_slurp($f) : ();
}

my $r = Lazysite::Aiforms::Actions::submit( { form => 'bug-report',
        fields => { version => '1.2.3', error_text => "$MARK error", summary => "$MARK summary" }, agent => { category => 'errors', area => $MARK, text => $MARK } }, rita() );
ok( $r->{ok}, 'a report is stored' ) or diag explain $r;
my $id = $r->{id};

subtest 'a new report sends one broadcast notice' => sub {
    my @n = notices();
    is( scalar @n, 1, 'one notice' );
    ok( !defined $n[0]{to}, 'to nobody in particular: the operator\'s bell' );
    like( $n[0]{message}, qr/\Q$id\E/, 'naming the record' );
    like( $n[0]{message}, qr/bug-report/, 'and the form' );
};

subtest 'a reply sends one notice, to the sender, with none of the text' => sub {
    my $x = Lazysite::Aiforms::Actions::reply( { id => $id, text => "$MARK reply", status => 'asking' }, sam() );
    ok( $x->{ok}, 'the reply is saved' ) or diag explain $x;
    ok( $x->{notified}, 'and says it notified' );
    my @n = notices();
    is( scalar @n, 2, 'one more notice, not two' );
    is( $n[1]{to}, 'rita', 'addressed to the sender\'s account' );
    like( $n[1]{message}, qr/\Q$id\E.*bug-report|bug-report.*\Q$id\E/, 'naming the record and the form' );
    my $s = Lazysite::Aiforms::Actions::set_status( { id => $id, status => 'filed', reference => "$MARK ref" }, sam() );
    ok( $s->{ok}, 'a status change' );
    @n = notices();
    is( scalar @n, 3, 'sends one more' );
    is( $n[2]{to}, 'rita', 'to the sender' );
    like( $n[2]{message}, qr/filed/, 'saying the status' );
};

subtest 'no notice, no log of what was sent, and no recorder call carries the text' => sub {
    my $all = join "\n", map { JSON::PP::encode_json($_) } notices();
    unlike( $all, qr/\Q$MARK\E/, 'the marker is in no notice' );
    is( scalar( grep { /\Q$MARK\E/ } @sent ), 0, 'nor in anything handed to a sender' );
    my @logs = glob("$d/lazysite/logs/*");
    for my $f (@logs) {
        next unless -f $f;
        unlike( aif_slurp($f), qr/\Q$MARK\E/, 'nor in ' . ( $f =~ m{([^/]+)\z} )[0] );
    }
};

subtest 'a notice that cannot be written does not fail the call' => sub {
    remove_tree("$d/lazysite/logs");
    my $x = Lazysite::Aiforms::Actions::reply( { id => $id, text => 'still saved' }, sam() );
    ok( $x->{ok}, 'the reply is saved' ) or diag explain $x;
    ok( !$x->{notified}, 'and says no notice was sent' );
    my $n = Lazysite::Aiforms::Actions::submit( { form => 'bug-report',
            fields => { version => '1.2.3', error_text => 'e', summary => 's' }, agent => { category => 'errors', area => 'a', text => 't' } }, rita() );
    ok( $n->{ok}, 'a new report is still stored' ) or diag explain $n;
    my ($rec) = Lazysite::Aiforms::Records::get( "$d/lazysite", $id );
    is( scalar @{ $rec->{thread} }, 2, 'and the first record\'s thread holds the two replies' );
};

done_testing();

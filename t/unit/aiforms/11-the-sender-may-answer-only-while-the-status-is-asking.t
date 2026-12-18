#!/usr/bin/perl
# SM1578 (slice 3): THE SENDER MAY ANSWER ONLY WHILE THE STATUS IS ASKING.
#
# Through the real MCP server. A report that is `received` takes no answer (refused
# as `not-asking`, 409). Once staff set `asking`, the sender's answer is added to the
# thread as the sender's, the status goes back to `received` for staff, and a second
# answer is refused until staff ask again. Another account cannot answer it ("no
# such record"), an answer carrying a key is refused naming the field and storing
# nothing, an over-long answer is refused, the thread has a limit, and the answers
# an hour are limited with the wait said.
#
# Sabotage: take the status check out of Actions::answer and the first subtest's
# answer is stored - this fails.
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
sub conf { open my $fh, '>', "$d/lazysite/aiforms.conf" or die $!; print {$fh} $_[0]; close $fh }
sub report {
    my ($who) = @_;
    my $r = aif_tool( $d, $who, 'aiforms_submit', { form => 'bug-report',
            fields => { version => '1.2.3', error_text => 'boom', summary => 's' }, agent => { category => 'errors', area => 'a', text => 't' } } );
    return $r->{id};
}
sub thread { return aif_tool( $d, 'rita', 'aiforms_read_record', { id => $_[0] } )->{record}{thread} }

my $id = report('rita');

subtest 'a received report takes no answer' => sub {
    my $a = aif_tool( $d, 'rita', 'aiforms_answer', { id => $id, text => 'unasked' } );
    ok( !$a->{ok}, 'refused' );
    is( $a->{kind},              'not-asking', 'as not-asking' );
    is( scalar @{ thread($id) }, 0,            'and the thread is empty' );
};

subtest 'once staff ask, the sender answers once' => sub {
    ok( aif_tool( $d, 'sam', 'aiforms_reply', { id => $id, text => 'Which theme?', status => 'asking' } )->{ok}, 'staff ask' );
    my $a = aif_tool( $d, 'rita', 'aiforms_answer', { id => $id, text => 'The default one.' } );
    ok( $a->{ok}, 'the answer is taken' ) or diag explain $a;
    is( $a->{status}, 'received', 'and the status is back with staff' );
    is_deeply( [ map { $_->{role} . ': ' . $_->{text} } @{ thread($id) } ], [ 'staff: Which theme?', 'sender: The default one.' ], 'the thread holds both' );
    is( aif_tool( $d, 'rita', 'aiforms_answer', { id => $id, text => 'again' } )->{kind}, 'not-asking', 'a second answer is refused until staff ask again' );
};

subtest 'only the sender, and nothing secret or too long' => sub {
    ok( aif_tool( $d, 'sam', 'aiforms_set_status', { id => $id, status => 'asking' } )->{ok}, 'staff ask again' );
    my $other = aif_tool( $d, 'tess', 'aiforms_answer', { id => $id, text => 'mine now' } );
    is( $other->{kind}, 'not-found', 'another account is told there is no such record' );
    my $key = join '', 'gh', 'p_', 'abcdefghijklmnopqrstuvwxyz0123456789';
    my $s = aif_tool( $d, 'rita', 'aiforms_answer', { id => $id, text => "it is $key" } );
    is( $s->{kind},             'invalid', 'an answer with a token is refused' );
    is( $s->{fields}[0]{field}, 'text',    'naming the field' );
    unlike( join( '', %$s, map { %$_ } @{ $s->{fields} } ), qr/\Q$key\E/, 'and not echoing it' );
    is( aif_tool( $d, 'rita', 'aiforms_answer', { id => $id, text => 'x' x 4001 } )->{kind}, 'too-large', 'over 4,000 characters is refused' );
    is( scalar @{ thread($id) }, 2, 'none of them was stored (the thread is still the question and its answer)' ) or diag explain thread($id);
};

subtest 'the thread has a limit and answers an hour are limited' => sub {
    conf("aiforms_thread_max: 10\naiforms_answers_per_hour: 2\n");
    my $b = report('tess');
    my $n = 0;
    for my $i ( 1 .. 2 ) {
        aif_tool( $d, 'sam', 'aiforms_reply', { id => $b, text => "q$i", status => 'asking' } );
        $n++ if aif_tool( $d, 'tess', 'aiforms_answer', { id => $b, text => "a$i" } )->{ok};
    }
    is( $n, 2, 'two answers an hour are allowed' );
    aif_tool( $d, 'sam', 'aiforms_reply', { id => $b, text => 'q3', status => 'asking' } );
    my $r = aif_tool( $d, 'tess', 'aiforms_answer', { id => $b, text => 'a3' } );
    is( $r->{kind}, 'rate-limited', 'the third in an hour is refused' );
    ok( $r->{retryable}, 'as retryable' );
    like( $r->{error}, qr/try again in \d+ minute/, 'with the wait' );
    conf("aiforms_thread_max: 2\n");
    my $c = report('tess');
    aif_tool( $d, 'sam', 'aiforms_reply', { id => $c, text => 'q1', status => 'asking' } );
    ok( aif_tool( $d, 'tess', 'aiforms_answer', { id => $c, text => 'a1' } )->{ok}, 'the second message of two is taken' );
    my $full = aif_tool( $d, 'sam', 'aiforms_reply', { id => $c, text => 'q2', status => 'asking' } );
    is( $full->{kind}, 'limit-reached', 'a third message is refused: the thread is full' );
    conf('');
};

done_testing();

#!/usr/bin/perl
# SM1578 (slice 2): THE ELEVENTH SUBMIT IN AN HOUR IS REFUSED WITH THE WAIT, AND
# ANOTHER ACCOUNT IS NOT AFFECTED.
#
# The handler in process with the clock handed in. Ten submits to one form in an
# hour are stored and the eleventh is `rate-limited` with the minutes to wait; an
# hour later a submit is stored again; the day's limit (30 by default, set low
# here) holds across hours; another account, and the same account on another
# form, are not held by it. A submit refused as invalid does not use the
# allowance. An account at its open-record cap (50 by default, set low here) is
# refused until staff close one. The MCP door marks the refusal retryable.
#
# Sabotage: take the take_submit call out of Actions::submit and the eleventh is
# stored - this fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_account aif_tool aif_put_form aif_bug_form aif_ctx);
use Lazysite::Aiforms::Actions ();
use Lazysite::Aiforms::Records ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my $T0 = 1_800_000_000;
my $d  = aif_site();
aif_put_form( $d, aif_bug_form() );
aif_put_form( $d, { %{ aif_bug_form( name => 'bug-two' ) }, title => 'Another' } );
sub conf { open my $fh, '>', "$d/lazysite/aiforms.conf" or die $!; print {$fh} $_[0]; close $fh }
sub ctx { my ( $who, $now ) = @_; return aif_ctx( $d, $who, groups => ['reporters'], now => $now ) }
sub sub_ok {
    my ( $who, $now, $form ) = @_;
    return Lazysite::Aiforms::Actions::submit( { form => $form // 'bug-report',
            fields => { version => '0.17.13', error_text => 'e', summary => 's' }, agent => { category => 'errors', area => 'a', text => 't' } }, ctx( $who, $now ) );
}

subtest 'the eleventh in an hour is refused with the wait, and an hour later it is allowed' => sub {
    for my $i ( 1 .. 10 ) {
        my $r = sub_ok( 'rita', $T0 + $i * 10 );
        ok( $r->{ok}, "submit $i stored" ) or diag explain $r;
    }
    my $r = sub_ok( 'rita', $T0 + 200 );
    ok( !$r->{ok}, 'the eleventh is refused' );
    is( $r->{kind}, 'rate-limited', 'as rate-limited' );
    is( $r->{retry_after_minutes}, 57, 'with the minutes until the first leaves the hour' );
    like( $r->{error}, qr/try again in 57 minute/, 'in words' );
    is( scalar( () = glob("$d/lazysite/aiforms/records/*.json") ), 10, 'and nothing was stored for it' );
    $r = sub_ok( 'rita', $T0 + 10 + 3601 );
    ok( $r->{ok}, 'after the first one leaves the hour, a submit is stored' ) or diag explain $r;
};

subtest 'another account and another form are not held by it' => sub {
    my $r = sub_ok( 'tess', $T0 + 200 );
    ok( $r->{ok}, 'another account is not affected' ) or diag explain $r;
    $r = sub_ok( 'rita', $T0 + 3000, 'bug-two' );
    ok( $r->{ok}, 'the same account on another form is not held (the limit is per account and form)' ) or diag explain $r;
};

subtest 'an invalid submit does not use the allowance' => sub {
    conf("aiforms_open_records: 1000\n");
    my $before = 0;
    for my $i ( 1 .. 30 ) {
        my $r = Lazysite::Aiforms::Actions::submit( { form => 'bug-report', fields => {} }, ctx( 'ivy', $T0 + $i ) );
        $before++ if $r->{kind} eq 'invalid';
    }
    is( $before, 30, 'thirty invalid submits are all refused as invalid, never as rate-limited' );
    my $ok = 0;
    for my $i ( 1 .. 10 ) { $ok++ if sub_ok( 'ivy', $T0 + 100 + $i )->{ok} }
    is( $ok, 10, 'and ten good ones still get through' );
    ok( !sub_ok( 'ivy', $T0 + 200 )->{ok}, 'the eleventh good one does not' );
    conf('');
};

subtest 'the day\'s limit holds across hours' => sub {
    conf("aiforms_submits_per_day: 3\naiforms_open_records: 1000\n");
    for my $i ( 1 .. 3 ) { ok( sub_ok( 'dan', $T0 + $i * 4000 )->{ok}, "day submit $i" ) }
    my $r = sub_ok( 'dan', $T0 + 4 * 4000 );
    is( $r->{kind}, 'rate-limited', 'the fourth in a day is refused' );
    like( $r->{error}, qr/this day/, 'saying it is the day' );
    ok( sub_ok( 'dan', $T0 + 3 * 4000 + 86400 + 1 )->{ok}, 'the window moves: a day later it is allowed' );
    conf('');
};

subtest 'an account at its open-record cap is refused until one is closed' => sub {
    conf("aiforms_open_records: 3\naiforms_submits_per_hour: 100\naiforms_submits_per_day: 1000\n");
    my @ids;
    for my $i ( 1 .. 3 ) {
        my $r = sub_ok( 'olly', $T0 + $i );
        ok( $r->{ok}, "open record $i" ) or diag explain $r;
        push @ids, $r->{id};
    }
    my $r = sub_ok( 'olly', $T0 + 10 );
    is( $r->{kind}, 'limit-reached', 'the fourth is refused' );
    ok( sub_ok( 'tess', $T0 + 11 )->{ok}, 'another account is not held by it' );
    Lazysite::Aiforms::Records::update( "$d/lazysite", $ids[0], sub { $_[0]{status} = 'closed'; 1 } );
    $r = sub_ok( 'olly', $T0 + 12 );
    ok( $r->{ok}, 'with one closed, another is allowed' ) or diag explain $r;
    conf('');
};

subtest 'over MCP the rate refusal is marked retryable, and the others are not' => sub {
    aif_account( $d, 'mia', ['reporters'], [qw(mcp aiforms_submit)] );
    conf("aiforms_submits_per_hour: 1\n");
    my %a = ( form => 'bug-report', fields => { version => '1.2.3', error_text => 'e', summary => 's' }, agent => { category => 'errors', area => 'a', text => 't' } );
    ok( aif_tool( $d, 'mia', 'aiforms_submit', \%a )->{ok}, 'the first goes through' );
    my $r = aif_tool( $d, 'mia', 'aiforms_submit', \%a );
    is( $r->{kind}, 'rate-limited', 'the second is rate-limited' );
    ok( $r->{retryable}, 'and marked retryable' );
    my $bad = aif_tool( $d, 'mia', 'aiforms_submit', { form => 'bug-report', fields => {} } );
    ok( !$bad->{retryable}, 'an invalid submit is not' );
    conf('');
};

done_testing();

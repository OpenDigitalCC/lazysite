#!/usr/bin/perl
# SM1158 S6 (OOM pay-48): THE ENGINE GIVES AN OPERATION IT RUNS FOR ITSELF ITS OWN
# PARAMETERS, and a refusal's code travels.
#
# The payments hand-off records a payment through `pay.settle` (n962), whose parameters
# are facts the engine holds, and one of them (`postings`) is json, which a request
# can never feed. For the operations Lazysite::Odoo::Binding::ENGINE_PARAMS lists:
#
#   * a binding for it is saved and run without covering those parameters
#   * a binding that maps, fixes or visits one is refused: one source per parameter
#   * assemble takes them from `engine`, including a json one, and no name that the
#     operation does not declare or the table does not list
#   * for any OTHER operation `engine` gives nothing: it is not a way round the
#     parameter-injection line
# and Lazysite::Odoo::fault carries OOM's own refusal CODE (pay-48: changed,
# conflict, amount-mismatch ...) as `code`, only when it is a plain word.
#
# Sabotage: let assemble take any name from `engine` (the other-operation subtest
# goes red); stop covering the engine's names (the first subtest goes red).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use OdooTest qw(oom_or_skip);

BEGIN { oom_or_skip() }
use Odoo::Error;
use Lazysite::Odoo ();
use Lazysite::Odoo::Binding ();

$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';

{
    package FakePayRecord;
    sub writes { 1 }
    sub params {
        return {
            provider => { type => 'str', required => 1 }, provider_id => { type => 'int', required => 1 }, order => { type => 'str', required => 1 },
            version => { type => 'str', required => 1 }, amount => { type => 'str', required => 1 }, currency => { type => 'str', required => 1 },
            payment_intent => { type => 'str', required => 1 }, postings => { type => 'json', required => 1 }, access_token => { type => 'str', required => 1 },
            note => { type => 'str' },
        };
    }
    package FakeShopAdd;
    sub writes { 1 }
    sub params { return { product => { type => 'int', required => 1 }, filter => { type => 'json' } } }
}

sub parse { return Lazysite::Odoo::Binding::parse( { id => 'b', operation => 'pay.settle', modes => 'scheduled', apply => 'immediate', @_ } ) }
my %ENGINE = ( provider => 'stripe', provider_id => 3, order => 'S1', version => 'v1:' . ( '0' x 64 ), amount => '1.00', currency => 'EUR',
    payment_intent => 'pi_1', postings => { journal_id => 6, payment_method_line_id => 11 }, access_token => 'tok-S1' );

subtest 'a binding for pay.settle need not cover the engine\'s parameters' => sub {
    my ($b) = parse();
    is( Lazysite::Odoo::Binding::check_against( $b, 'FakePayRecord' ), '', 'saved and run with no params, no fixed' );
    my ($n) = parse( params => 'memo=note' );
    is( Lazysite::Odoo::Binding::check_against( $n, 'FakePayRecord' ), '', 'and a parameter of its own beside them' );
};

subtest 'a binding may not set one of them: one source' => sub {
    for my $case ( [ params => 'o=order' ], [ fixed => 'postings={}' ], [ fixed => 'provider_id=3' ], [ params => 'x=payment_intent' ], [ params => 't=access_token' ] ) {
        my ($b) = parse(@$case);
        like( Lazysite::Odoo::Binding::check_against( $b, 'FakePayRecord' ), qr/is the engine's own/, "refused: @$case" );
    }
};

subtest 'assemble takes them from the engine, a json one too' => sub {
    my ($b) = parse();
    my ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakePayRecord', {}, engine => {%ENGINE} );
    ok( $p, 'assembled' ) or diag $why;
    is_deeply( $p->{postings}, { journal_id => 6, payment_method_line_id => 11 }, 'the json parameter is the engine\'s' );
    is( $p->{payment_intent}, 'pi_1', 'and the rest' );
    ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakePayRecord', {}, engine => { %ENGINE, note => 'x' } );
    like( $why, qr/does not give pay\.settle a parameter 'note'/, 'a name the table does not list is refused' );
    is( $p, undef, 'and nothing is assembled' );
    ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakePayRecord', {}, engine => {%ENGINE} );
    is( $p->{access_token}, 'tok-S1', 'the order\'s access token is the engine\'s too' );
    my %less = %ENGINE;
    delete $less{postings};
    ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakePayRecord', {}, engine => \%less );
    like( $why, qr/postings/, 'the operation\'s own required check still names a missing one' );
    ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakePayRecord', { order => 'S9' }, engine => {%ENGINE} );
    ok( $p && $p->{order} eq 'S1', 'a request field that is not mapped never reaches it' );
};

subtest 'for any other operation the engine gives nothing' => sub {
    my ($b) = Lazysite::Odoo::Binding::parse( { id => 'c', operation => 'shop.add', params => 'p=product', modes => 'public' } );
    my ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeShopAdd', { p => 3 }, engine => { filter => '[]' } );
    like( $why, qr/does not give shop\.add a parameter 'filter'/, 'refused: engine is not a way round the injection line' );
    ( $p, $why ) = Lazysite::Odoo::Binding::assemble( $b, 'FakeShopAdd', { p => 3 } );
    ok( $p, 'and without it the binding is as it was' );
};

subtest 'a refusal\'s code travels, only as a word' => sub {
    for my $code (qw(changed conflict amount-mismatch not-found)) {
        my $f = Lazysite::Odoo::fault( Odoo::Error->new( kind => 'refused', code => $code, message => 'Odoo said S00042 at /srv/x' ) );
        is_deeply( [ @$f{qw(ok kind code)} ], [ 0, 'refused', $code ], "$code" );
        unlike( $f->{error}, qr{S00042|/srv/x}, '... and Odoo\'s own text is not in the answer' );
    }
    my $f = Lazysite::Odoo::fault( Odoo::Error->new( kind => 'refused', code => 'Bad Code; rm', message => 'x' ) );
    ok( !exists $f->{code}, 'a code that is not a plain word is dropped' );
    $f = Lazysite::Odoo::fault( Odoo::Error->new( kind => 'refused', code => 'applied', message => 'x' ) );
    is_deeply( [ @$f{qw(kind code)} ], [ 'applied', 'applied' ], 'a mapped refusal keeps its kind' );
    $f = Lazysite::Odoo::fault( Odoo::Error->new( kind => 'transport', code => 'timeout', message => 'x' ) );
    ok( !exists $f->{code}, 'only a refusal carries a code' );
};

done_testing();

#!/usr/bin/perl
# n986 (ruling 370): A SURFACE DECLARES ITS OWN TIMING PHASES; CORE NAMES NONE OF THEM.
#
# Lazysite::Timing's phase list is the six every surface shares. A surface that
# can say what its `call` was made of (the Odoo endpoint: plan, plan-store, prune,
# approve, apply) declares them with register_phases(@names) when its module loads,
# and core holds no feature's names. What a surface relies on, stated as behaviour:
# a valid name is accepted and entered like a built-in one, in Server-Timing and in
# the access log's `tm`, after the built-in ones in the order registered; an
# invalid name is refused with a message that names it and costs a figure only; a
# name already known is a no-op; and the built-in list is unchanged.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use Lazysite::Timing ();

my @BUILTIN = qw(config identity load render call write);
is_deeply( \@Lazysite::Timing::PHASES, \@BUILTIN, 'before any registration the list is the six built-in phases, naming no feature' );

# --- valid names are accepted --------------------------------------------------
my @r = Lazysite::Timing::register_phases( 'zz-first', 'zz-second', 'a1' );
is_deeply( \@r, [], 'valid names (lower-case, digits, -) are accepted with no refusal' );
is_deeply( \@Lazysite::Timing::PHASES, [ @BUILTIN, 'zz-first', 'zz-second', 'a1' ], 'and follow the built-in ones in the order given' );

# --- the same name again, or a built-in one, is a no-op ----------------------------
@r = Lazysite::Timing::register_phases( 'zz-first', 'call', 'write' );
is_deeply( \@r, [], 'a name already known is no refusal' );
is_deeply( \@Lazysite::Timing::PHASES, [ @BUILTIN, 'zz-first', 'zz-second', 'a1' ], '...and changes nothing' );

# --- invalid names are refused, naming the name ---------------------------------------
my $long = 'x' x 33;
for my $bad ( 'Upper', 'under_score', 'has space', '', $long, 'semi;colon', 'dot.name' ) {
    my @m = Lazysite::Timing::register_phases($bad);
    is( scalar @m, 1, "'" . substr( $bad, 0, 12 ) . "' is refused" );
    like( $m[0] // '', qr/\Qphase name '$bad' is refused\E/, '...with a message that names it' );
}
my @undef = Lazysite::Timing::register_phases(undef);
is( scalar @undef, 1, 'undef is refused' );
is( scalar( () = Lazysite::Timing::register_phases( 'x' x 32 ) ), 0, 'a name of exactly 32 characters is accepted' );
is( scalar @Lazysite::Timing::PHASES, 10, 'and no refused name was added' );
is_deeply( [ Lazysite::Timing::register_phases( 'zz-ok', 'BAD', 'zz-ok2' ) ], [ "phase name 'BAD' is refused: lower-case letters, digits and - only, 1 to 32 characters" ],
    'a refused name does not stop the valid ones beside it' );
ok( ( grep { $_ eq 'zz-ok2' } @Lazysite::Timing::PHASES ), '...which were registered' );

# --- entered and reported exactly like a built-in phase -------------------------------
my ( $header, $logobj );
{
    my $clock = 1000;
    no warnings 'redefine';
    local *Lazysite::Timing::_now = sub { return $clock };
    Lazysite::Timing::begin();
    $clock += 0.01;
    Lazysite::Timing::to('zz-second');
    $clock += 0.02;
    Lazysite::Timing::to('call');
    $clock += 0.03;
    Lazysite::Timing::to('zz-first');
    $clock += 0.04;
    Lazysite::Timing::to('not-registered');    # unknown: ignored
    $clock += 0.05;
    Lazysite::Timing::finish();
    Lazysite::Timing::operator(1);
    $header = Lazysite::Timing::header_line();
    $logobj = Lazysite::Timing::log_object();
}
my %p = map { $_->[0] => $_->[1] } Lazysite::Timing::phases();
cmp_ok( abs( $p{'zz-second'} - 20 ), '<', 0.001, 'a registered phase takes the time spent in it' );
cmp_ok( abs( $p{'zz-first'} - 90 ), '<', 0.001, '...and the unknown name changed nothing: its time stays in the phase before' );
ok( !exists $p{'not-registered'}, 'an unregistered name is not a phase' );
is_deeply( [ map { $_->[0] } Lazysite::Timing::phases() ], [qw(config call zz-first zz-second)],
    'the output order is the built-in phases, then the registered ones in registration order, whatever order they were entered in' ) or diag explain [ Lazysite::Timing::phases() ];
like( $header, qr/\AServer-Timing: config;dur=[\d.]+, call;dur=[\d.]+, zz-first;dur=[\d.]+, zz-second;dur=[\d.]+\z/,
    'Server-Timing names them' );
like( $logobj, qr/\A\{"config":[\d.]+,"call":[\d.]+,"zz-first":[\d.]+,"zz-second":[\d.]+\}\z/,
    'and so does the access log object' );

# --- what the auth wrapper hands across is still believed only if it is a known phase
$ENV{LAZYSITE_TIMING_HANDOVER} = 'zz-first=5.00;bogus=1.00';
Lazysite::Timing::begin();
Lazysite::Timing::finish();
%p = map { $_->[0] => $_->[1] } Lazysite::Timing::phases();
is( $p{'zz-first'}, 5, 'a handed-over figure for a registered phase is taken' );
ok( !exists $p{bogus}, '...and one for an unknown phase is not' );

# --- SM1576: the phase in progress is readable, so a surface can return to it
Lazysite::Timing::to('zz-first');
is( Lazysite::Timing::current(), 'zz-first', 'current() names the phase in progress' );
Lazysite::Timing::to('not-registered');
is( Lazysite::Timing::current(), 'zz-first', '...and an unknown name does not change it' );

done_testing;

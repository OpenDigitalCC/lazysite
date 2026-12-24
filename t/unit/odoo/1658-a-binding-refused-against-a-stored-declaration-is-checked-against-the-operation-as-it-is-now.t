#!/usr/bin/perl
# SM1658: A BINDING A STORED DECLARATION REFUSES IS CHECKED ONCE AGAINST THE
# OPERATION AS IT IS NOW.
#
# The stored declaration (lazysite/odoo/decl/<binding>.json) is current while the
# OOM version, odoo_packs and odoo_pack_dirs match. A pack's code that changes at
# the same three (an operation gains a parameter) is invisible to that stamp, and
# a binding naming the new parameter was refused on every call. Now a binding that
# fails against a declaration read from the store is read again from the operation,
# the declaration stored, and the binding checked again; refused only if it fails
# against that. A refusal confirmed that way is remembered beside the declaration
# for 60 seconds, so a binding that is wrong costs one read a minute.
#
# One process: odoo_daemon is on and no daemon runs, so a call is made in-process
# on the fake shop with the declaration read from the store (decl: stored). The
# operation is a fixture whose parameters a test changes (LazysiteTest::OdooVary::Snap).
use strict;
use warnings;
use Test::More;
use JSON::PP ();
use FindBin;

BEGIN { our $SKEW = 0; *CORE::GLOBAL::time = sub () { CORE::time() + $main::SKEW } }

use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use OdooTest qw(oom_or_skip shop_ready bind quiet);

BEGIN { oom_or_skip() }
use Lazysite::Odoo ();
use Lazysite::Odoo::Decl ();
use LazysiteTest::OdooVary::Snap ();

my ( $d, $fake ) = shop_ready( conf => { odoo_packs => 'LazysiteTest::OdooVary', odoo_daemon => 'on' } );

# Every time a binding's declaration is read again from the operation (what
# binding_class and the recheck do), counted. A call that runs in-process, as
# these do with no daemon, loads the class once more to RUN it (Decl::real); that
# is the run, not the check, so it is counted apart.
my $loads = 0;
my $runs_loaded = 0;
{
    no warnings 'redefine';
    my $orig = \&Lazysite::Odoo::_read_decl_again;
    *Lazysite::Odoo::_read_decl_again = sub { $loads++; return $orig->(@_) };
    my $oc = \&Lazysite::Odoo::operation_class;
    *Lazysite::Odoo::operation_class = sub { $runs_loaded++; return $oc->(@_) };
}

my $MAX_AGE = { max_age => { type => 'int' } };
sub decl_file    { return "$d/lazysite/odoo/decl/$_[0].json" }
sub recheck_file { return "$d/lazysite/odoo/decl/$_[0].recheck.json" }
sub read_json  { open my $fh, '<', $_[0] or return undef; local $/; return JSON::PP::decode_json(<$fh>) }
sub write_json { open my $fh, '>', $_[0] or die "$_[0]: $!"; print {$fh} JSON::PP->new->canonical->encode( $_[1] ); close $fh }
sub last_call  { my $r = Lazysite::Odoo::read_calls() || []; return $r->[0] }

# A binding saved while the operation took $extra; then the stored declaration
# is made what it was BEFORE the pack changed: without the parameter $lose.
sub bound_then_pack_changes {
    my ( $id, $fixed, $extra, $lose ) = @_;
    local $LazysiteTest::OdooVary::Snap::EXTRA = $extra;
    bind( $d, id => $id, operation => 'vary.snap', modes => 'public', fixed => $fixed );
    my $x = read_json( decl_file($id) );
    delete $x->{params}{$lose} if defined $lose;
    write_json( decl_file($id), $x );
    return;
}

sub call_it {
    my ($id) = @_;
    my ($b) = Lazysite::Odoo::find_binding($id);
    my ( $log, $r ) = quiet( sub { Lazysite::Odoo::call( $b, {}, mode => 'public', ip => '192.0.2.7' ) } );
    return ( $r, $log );
}

subtest 'an operation that gained a parameter: the first call reads it again and runs, the second does not' => sub {
    bound_then_pack_changes( 'snap', 'max_age=60', $MAX_AGE, 'max_age' );
    ok( !exists read_json( decl_file('snap') )->{params}{max_age}, 'the stored declaration has no max_age' );
    local $LazysiteTest::OdooVary::Snap::EXTRA = $MAX_AGE;    # the pack as it is now
    $LazysiteTest::OdooVary::Snap::RUNS = 0;
    $loads = 0;

    my ($r1) = call_it('snap');
    ok( $r1->{ok}, 'the binding naming the new parameter is answered' ) or diag explain $r1;
    is( $r1->{report}{max_age}, 60, 'and the operation saw max_age' );
    is( $LazysiteTest::OdooVary::Snap::RUNS, 1, 'the operation ran' );
    is( last_call()->{decl}, 'rechecked', 'the call record says rechecked' );
    is( $loads, 1, 'the operation was read from the registry once' );
    ok( exists read_json( decl_file('snap') )->{params}{max_age}, 'the declaration is stored again, with max_age' );
    ok( !-e recheck_file('snap'), 'and nothing is held against the binding' );

    my ($r2) = call_it('snap');
    ok( $r2->{ok}, 'the second call is answered' ) or diag explain $r2;
    is( last_call()->{decl}, 'stored', 'on the stored declaration' );
    is( $loads, 1, 'and the operation was not read from the registry again' );
};

subtest 'a binding that fits its stored declaration reads no operation and no recheck record' => sub {
    local $LazysiteTest::OdooVary::Snap::EXTRA = {};
    bind( $d, id => 'fits', operation => 'vary.snap', modes => 'public', fixed => 'limit=5' );
    $loads = $runs_loaded = 0;
    {
        my ($b) = Lazysite::Odoo::find_binding('fits');
        my ($conn) = Lazysite::Odoo::connection();
        my ( $class, undef, $how ) = Lazysite::Odoo::binding_class( $b, $conn );
        is( $how, 'stored', 'the check is made on the stored declaration' );
        is( Lazysite::Odoo::Binding::check_against( $b, $class ), '', 'which the binding fits' );
        is( $runs_loaded, 0, 'and the operation class was not loaded for it' );
    }
    my @opened;
    {
        no warnings 'redefine';
        my $orig = \&Lazysite::Odoo::Decl::refusal_held;
        local *Lazysite::Odoo::Decl::refusal_held = sub { push @opened, 'refusal_held'; return $orig->(@_) };
        call_it('fits') for 1 .. 3;
    }
    is( $loads, 0, 'three calls, no read of the operation' );
    is_deeply( \@opened, [], 'and the recheck record was never looked at' );
    is( last_call()->{decl}, 'stored', 'on the stored declaration' );
};

subtest 'a binding wrong either way is refused, read once, then not for 60 seconds, then once more' => sub {
    my $ghost = { ghost => { type => 'int' } };
    bound_then_pack_changes( 'wrong', 'ghost=1', $ghost, 'ghost' );    # saved when the pack had it, then it went
    $loads = 0;

    my ( $r1 ) = call_it('wrong');
    ok( !$r1->{ok} && $r1->{kind} eq 'binding', 'refused' ) or diag explain $r1;
    like( $r1->{error}, qr/does not fit its operation: parameter 'ghost'/, 'saying which parameter' );
    is( last_call()->{decl}, 'rechecked', 'the record says rechecked' );
    is( $loads, 1, 'the operation was read from the registry once' );
    my $m = read_json( recheck_file('wrong') );
    ok( $m && $m->{at} && $m->{stamp}{oom}, 'the refusal is remembered beside the declaration, with its stamp and time' ) or diag explain $m;

    my ( $r2 ) = call_it('wrong');
    ok( !$r2->{ok}, 'refused again' );
    is( last_call()->{decl}, 'stored', 'on the stored declaration' );
    is( $loads, 1, 'with no second read inside the minute' );

    $main::SKEW += 30;
    call_it('wrong');
    is( $loads, 1, '30 seconds on: still held' );

    $main::SKEW += 31;
    my ( $r3 ) = call_it('wrong');
    ok( !$r3->{ok}, 'refused' );
    is( $loads, 2, '61 seconds on: read once more' );
    is( last_call()->{decl}, 'rechecked', 'and said so' );
    call_it('wrong');
    is( $loads, 2, 'and held again' );

    # A binding saved again is checked afresh; a deleted one leaves no record.
    ok( -e recheck_file('wrong'), 'the record is there' );
    Lazysite::Odoo::forget_decl('wrong');
    ok( !-e recheck_file('wrong') && !-e decl_file('wrong'), 'deleting the binding takes both away' );
};

subtest 'a parameter the pack dropped, still in the stored declaration: the operation refuses it, cleanly' => sub {
    bound_then_pack_changes( 'dropped', 'max_age=60', $MAX_AGE, undef );    # stored with max_age: current when saved
    ok( exists read_json( decl_file('dropped') )->{params}{max_age}, 'the stored declaration lists max_age' );
    local $LazysiteTest::OdooVary::Snap::EXTRA = {};    # the pack as it is now: max_age is gone
    $LazysiteTest::OdooVary::Snap::RUNS = 0;
    $loads = 0;

    my ( $r, $log ) = call_it('dropped');
    is( last_call()->{decl}, 'stored', 'the binding passed against the stored declaration' );
    is( $loads, 0, 'with no read of the operation' );
    ok( !$r->{ok}, 'the call is refused' ) or diag explain $r;
    like( $r->{error} // '', qr/unknown parameter 'max_age'/, 'by the operation, naming the parameter' ) or diag explain $r;
    is( $LazysiteTest::OdooVary::Snap::RUNS, 0, 'the operation did not run' );
    ok( ( $r->{kind} // '' ) =~ /\A[a-z-]+\z/, 'with a refusal kind the caller can read: ' . ( $r->{kind} // 'none' ) );
    diag 'the caller sees: ' . JSON::PP->new->canonical->encode( { map { $_ => $r->{$_} } grep { defined $r->{$_} } qw(ok kind error) } );
};

done_testing();

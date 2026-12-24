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
my $fail_read   = 0;       # the operation cannot be read again (absent, OOM missing, a registry error)
my $hold_path;             # the hold of the binding under test, when a test watches it
my @hold_at_read;          # whether that hold existed when the re-read started
{
    no warnings 'redefine';
    my $orig = \&Lazysite::Odoo::_read_decl_again;
    *Lazysite::Odoo::_read_decl_again = sub {
        $loads++;
        push @hold_at_read, ( defined $hold_path && -e $hold_path ? 1 : 0 );
        return $orig->(@_);
    };
    my $oc = \&Lazysite::Odoo::operation_class;
    *Lazysite::Odoo::operation_class = sub {
        $runs_loaded++;
        return ( undef, "no operation 'vary.snap' is installed" ) if $fail_read;
        return $oc->(@_);
    };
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
    $loads     = 0;
    $hold_path = recheck_file('snap');
    @hold_at_read = ();
    my @in_load;
    local $LazysiteTest::OdooVary::Snap::HOOK = sub { push @in_load, ( -e $hold_path ? 1 : 0 ) };

    my ( $r1, $log1 ) = call_it('snap');
    is( $hold_at_read[0], 1, 'the hold was written before the operation was read again' );
    is( $in_load[0],      1, 'and was there when the operation\'s declaration was first asked for' );
    like( $log1, qr/stored declaration was out of date/, 'the event log says the stored declaration was out of date' );
    ok( $r1->{ok}, 'the binding naming the new parameter is answered' ) or diag explain $r1;
    is( $r1->{report}{max_age}, 60, 'and the operation saw max_age' );
    is( $LazysiteTest::OdooVary::Snap::RUNS, 1, 'the operation ran' );
    is( last_call()->{decl}, 'rechecked', 'the call record says rechecked' );
    is( $loads, 1, 'the operation was read from the registry once' );
    ok( exists read_json( decl_file('snap') )->{params}{max_age}, 'the declaration is stored again, with max_age' );
    ok( !-e recheck_file('snap'), 'and a binding that fits is left with no hold' );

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

    my ( $r1, $log1 ) = call_it('wrong');
    like( $log1, qr/refused by the operation as it is now/, 'the event log says the operation as it is now refuses it' );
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

# A binding refused on its stored declaration, the hold written by its first call.
sub held_binding {
    my ($id) = @_;
    bound_then_pack_changes( $id, 'ghost=1', { ghost => { type => 'int' } }, 'ghost' );
    $hold_path = recheck_file($id);
    $loads     = 0;
    call_it($id);
    is( $loads, 1, "$id: the first call reads the operation" );
    ok( -e $hold_path, "$id: and leaves a hold" );
    call_it($id);
    is( $loads, 1, "$id: the second call, inside the minute, reads nothing" );
    return;
}

subtest 'saving the binding ends the hold' => sub {
    held_binding('saved');
    my ($conn) = Lazysite::Odoo::connection();
    ok( Lazysite::Odoo::store_decl( 'saved', 'LazysiteTest::OdooVary::Snap', 'vary.snap', $conn ), 'the binding is saved again' );
    ok( !-e recheck_file('saved'), 'and the hold is gone' );
};

subtest 'a changed operation, OOM version, packs or pack dirs ends the hold' => sub {
    held_binding('stamped');
    my %change = (
        'operation' => sub { $_[0]{operation} = 'other.op' },
        'OOM version' => sub { $_[0]{stamp}{oom} = '0.01' },
        'packs'       => sub { $_[0]{stamp}{packs} = ['Some::Other::Pack'] },
        'pack_dirs'   => sub { $_[0]{stamp}{pack_dirs} = ['/nowhere/at/all'] },
    );
    for my $what ( 'operation', 'OOM version', 'packs', 'pack_dirs' ) {
        my $m = read_json( recheck_file('stamped') );
        $change{$what}->($m);
        write_json( recheck_file('stamped'), $m );
        my $before = $loads;
        call_it('stamped');
        is( $loads, $before + 1, "a hold made for another $what is not honoured: the operation is read again" );
        call_it('stamped');
        is( $loads, $before + 1, "and the hold that read wrote is" );
    }
};

subtest 'a hold dated in the future is not honoured' => sub {
    held_binding('future');
    my $m = read_json( recheck_file('future') );
    $m->{at} = time + 3600;
    write_json( recheck_file('future'), $m );
    my $before = $loads;
    call_it('future');
    is( $loads, $before + 1, 'the operation is read again' );
};

subtest 'a corrupt hold, one with no time and one with a time that is not a number are not holds' => sub {
    held_binding('broken');
    my $good = read_json( recheck_file('broken') );
    my %bad = (
        'a corrupt file'           => sub { open my $fh, '>', recheck_file('broken') or die $!; print {$fh} '{"at": 17, "sta'; close $fh },
        'a record with no time'    => sub { my %m = %$good; delete $m{at}; write_json( recheck_file('broken'), \%m ) },
        'a time that is not a number' => sub { my %m = %$good; $m{at} = 'soon'; write_json( recheck_file('broken'), \%m ) },
    );
    for my $what ( sort keys %bad ) {
        $bad{$what}->();
        my $before = $loads;
        call_it('broken');
        is( $loads, $before + 1, "$what is not a hold: the operation is read again" );
    }
};

subtest 'a store that cannot be written is not read again' => sub {
    bound_then_pack_changes( 'locked', 'ghost=1', { ghost => { type => 'int' } }, 'ghost' );
    my $dir = "$d/lazysite/odoo/decl";
    mkdir recheck_file('locked') or die "mkdir: $!";    # a directory where the hold goes: the hold cannot be written, as root or not
    chmod 0555, $dir if $> != 0;                         # and, as anyone else, the directory is read-only too
    $hold_path = recheck_file('locked');
    $loads     = 0;
    my @logs;
    my @r;
    for ( 1 .. 4 ) {
        my ( $r, $log ) = call_it('locked');
        push @r, $r;
        push @logs, $log;
    }
    chmod 0755, $dir;
    rmdir recheck_file('locked');
    is( $loads, 0, 'four refused calls made no read of the operation' );
    ok( !grep( { $_->{ok} || ( $_->{kind} // '' ) ne 'binding' } @r ), 'each is refused on the stored declaration' ) or diag explain \@r;
    is( last_call()->{decl}, 'stored', 'the record says stored' );
    like( $logs[0], qr/no longer read again: the Odoo store cannot be written/, 'the event log says so' );
    is( scalar( grep { /no longer read again/ } @logs ), 1, 'once for the process' );
};

subtest 'a read that cannot be made is held like a refusal, and the log says which it was' => sub {
    bound_then_pack_changes( 'unread', 'ghost=1', { ghost => { type => 'int' } }, 'ghost' );
    $hold_path = recheck_file('unread');
    $loads     = 0;
    $fail_read = 1;
    my ( $r1, $log1 ) = call_it('unread');
    $fail_read = 0;
    ok( !$r1->{ok} && $r1->{kind} eq 'binding', 'the binding is refused' ) or diag explain $r1;
    like( $log1, qr/could not be read again/, 'the event log says the operation could not be read again' );
    unlike( $log1, qr/refused by the operation as it is now/, 'and not that the operation refused it' );
    ok( -e $hold_path, 'a hold is kept' );
    is( $loads, 1, 'after one read' );
    call_it('unread');
    is( $loads, 1, 'and the next call inside the minute makes none' );
};

done_testing();

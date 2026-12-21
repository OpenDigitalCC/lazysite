#!/usr/bin/perl
# SM1581: an `apply: immediate` write is ONE request to oomd, `run-apply`, where oomd's
# health lists it (boom 0.65), and the three requests (run, approve, apply) where it does
# not. The vendored oomd (boom 0.65,
# SM1588) offers run-apply: the last subtest runs the real one, the others play a daemon through
# t/lib/OdooRunApplyClient.pm, which wraps the real vendored client: the plan, the
# approval and the result are made by the real OOM against its fake Odoo.
use strict;
use warnings;
use Test::More;
use JSON::PP ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root);
use OdooTest   qw(oom_or_skip bind quiet);

BEGIN { oom_or_skip() }
use OdooDaemonTest         qw(oomd_site oomd_env oomd_start oomd_stop oomd_up wait_until);
use Lazysite::Odoo         ();
use Lazysite::Odoo::Daemon ();
use Lazysite::Odoo::Visitor         ();
use Lazysite::Timing                ();
use Lazysite::Daemon::Service::Oomd ();
use OdooRunApplyClient;

my $state = oomd_env();
my $PACK = 'LazysiteTest::OdooMade'; # quoted alone so tools/precheck-areas.pl sees the test use it
my $FAIL_PACK = 'LazysiteTest::OdooFail';
$ENV{ODOO_OPS_NAMESPACES} = "$PACK,$FAIL_PACK";
$ENV{PERL5LIB} .= ':' . repo_root() . '/t/lib';
my $d = oomd_site( odoo_packs => "$PACK,$FAIL_PACK" );
$Lazysite::Odoo::DOCROOT          = $d;
$Lazysite::Odoo::Visitor::DOCROOT = $d;

bind( $d, id => 'make_now', operation => 'test.make', modes => 'public,authenticated', callers => 'staff',
    apply => 'immediate', params => 'name=name', rate_per_visitor_hour => 500, rate_per_hour => 5000 );
bind( $d, id => 'clock_now', operation => 'test.clock', modes => 'authenticated', callers => 'staff',
    apply => 'immediate', params => 'name=name' );
bind( $d, id => 'timeout_now', operation => 'test.timeout', modes => 'authenticated', callers => 'staff',
    apply => 'immediate' );
bind( $d, id => 'anon_now', operation => 'test.make', modes => 'public', apply => 'immediate', anonymous => 1,
    params => 'name=name' );
bind( $d, id => 'make_later', operation => 'test.make', modes => 'authenticated', callers => 'staff',
    params => 'name=name' );

my %SAM = ( mode => 'authenticated', actor => 'sam', caps => {}, groups => ['staff'], ip => '192.0.2.7' );
my ($VA) = Lazysite::Odoo::Visitor::mint();

sub call_b {
    my ( $id, $in, %ctx ) = @_;
    my ( undef, $r ) = quiet( sub {
            my ($b) = Lazysite::Odoo::find_binding($id);
            Lazysite::Odoo::call( $b, $in, %SAM, %ctx );
    } );
    return $r;
}
sub partners {
    open my $fh, '<', "$state/state.json" or return 2;
    my $s = JSON::PP->new->decode( do { local $/; <$fh> } );
    return scalar keys %{ $s->{data}{'res.partner'} // {} };
}
sub plan_dirs { opendir my $dh, "$d/lazysite/odoo/plans" or return 0; return scalar grep { /\A[0-9a-f]{32}\z/ } readdir $dh }
sub slurp_json {
    my ($f) = @_;
    open my $fh, '<:raw', $f or return undef;
    my $raw = do { local $/; <$fh> };
    return JSON::PP->new->decode($raw);
}
sub meta_of { my ($pid) = @_; return slurp_json("$d/lazysite/odoo/plans/$pid/meta.json") }
sub slurp { my ($f) = @_; open my $fh, '<:raw', $f or return ''; local $/; return <$fh> // '' }

my $svc = oomd_start( sub { Lazysite::Daemon::Service::Oomd::run( docroot => $d ) } );
ok( wait_until( sub { oomd_up($d) }, 30, $svc ), 'the real oomd is up' )
    or TestHelper::cannot_run( 'oomd did not start: ' . Lazysite::Daemon::Service::Oomd::failure_reason($d) );

# The client the extension builds is the stand-in, wrapping the real one.
my $REAL = \&Lazysite::Odoo::Daemon::client;
my $STAND;
{
    no warnings 'redefine';
    *Lazysite::Odoo::Daemon::client = sub {
        my @r = $REAL->(@_);
        return @r unless $STAND && $r[0];
        $STAND->{real} = $r[0];
        return ( $STAND, '' );
    };
}
sub stand {
    my (%o) = @_;
    %Lazysite::Odoo::Daemon::ASKED = ();    # the offer is asked again
    $STAND = OdooRunApplyClient->new( phases => [qw(run check apply revert resume approve run-apply)], %o );
    return $STAND;
}

subtest 'an immediate write on a daemon that lists run-apply makes exactly one request' => sub {
    my $s  = stand();
    my $n0 = partners();
    my $r  = call_b( 'make_now', { name => 'OneRequest' } );
    is( Lazysite::Odoo::last_via(), 'daemon', 'it went through oomd' );
    ok( $r->{ok} && $r->{applied}, 'applied' ) or diag explain $r;
    is_deeply( $s->sent, ['run-apply'], 'one request, and no run, approve or apply' );
    is( partners(), $n0 + 1, 'one new record in the fake Odoo' );
};

subtest 'a daemon with no phases, or without run-apply, gets run, approve, apply in that order' => sub {
    for my $case ( [ 'no phases at all' => undef ], [ 'phases without run-apply' => [qw(run check apply revert resume approve)] ] ) {
        my ( $what, $ph ) = @$case;
        my $s  = stand( phases => $ph );
        my $n0 = partners();
        my $r  = call_b( 'make_now', { name => "Three $what" } );
        ok( $r->{ok} && $r->{applied}, "$what: applied" ) or diag explain $r;
        is_deeply( $s->sent, [qw(run approve apply)], "$what: the three requests, in order" );
        is( partners(), $n0 + 1, "$what: one record" );
    }
};

subtest 'the two paths give the same answer for the same write' => sub {
    stand( phases => [] );
    my $three = call_b( 'make_now', { name => 'SameAnswer' } );
    stand();
    my $one = call_b( 'make_now', { name => 'SameAnswer2' } );
    for my $r ( $three, $one ) { ok( $r->{ok} && $r->{applied}, 'applied' ) or diag explain $r }
    ok( !exists $three->{repeat} && !exists $one->{repeat}, 'repeat is absent on both' );
    is_deeply( [ sort keys %$one ], [ sort keys %$three ], 'the answers have the same keys' );
    for my $k (qw(total counts)) { is_deeply( $one->{result}{$k}, $three->{result}{$k}, "result $k is the same" ) }
    is( scalar @{ $one->{result}{changes} }, scalar @{ $three->{result}{changes} }, 'and the same number of changes' );
    is_deeply( [ sort keys %{ $one->{result}{created} // {} } ], [ sort keys %{ $three->{result}{created} // {} } ],
        'and the same kind of thing made' );
    like( $one->{plan}, qr/\A[0-9a-f]{32}\z/, 'a plan handle as before' );
};

subtest 'the local record is a meta.json from the answer, with no plan.json' => sub {
    my $s = stand();
    my $r = call_b( 'make_now', { name => 'Recorded' }, idem_key => 'record-item-0001-a' );
    ok( $r->{applied}, 'applied' ) or diag explain $r;
    my $m = meta_of( $r->{plan} );
    is( $m->{binding},   'make_now',    'binding' );
    is( $m->{operation}, 'test.make',   'operation' );
    is( $m->{owner},     'account:sam', 'owner' );
    ok( $m->{created} > 0, 'created' );
    like( $m->{run_id}, qr/\A[A-Za-z0-9][\w.-]*\z/, 'the daemon\'s run id' );
    is( $m->{run_apply}, 1, 'marked as a run-apply write' );
    my $plan = slurp_json("$d/lazysite/odoo/runs/$m->{run_id}/plan.json");
    is( $m->{fingerprint}, $plan->{fingerprint}, 'the fingerprint is the daemon\'s' );
    like( $m->{idem}, qr/\Alz1-[0-9a-f]{64}\z/, 'a caller\'s key is recorded, derived' );
    ok( !-e "$d/lazysite/odoo/plans/$r->{plan}/plan.json", 'no local plan.json' );
    my $k = call_b( 'make_now', { name => 'Keyless' } );
    ok( !exists meta_of( $k->{plan} )->{idem}, 'a keyless write records no key' );
};

subtest 'a keyless write sends a one-use key of lazysite\'s making, kept nowhere' => sub {
    my $s = stand();
    call_b( 'make_now', { name => 'KeylessA' } );
    call_b( 'make_now', { name => 'KeylessB' } );
    my @keys = map { $_->{idem} } grep { $_->{phase} eq 'run-apply' } @{ $s->requests };
    is( scalar @keys, 2, 'two requests' );
    like( $_, qr/\Alz1-r[0-9a-f]{32}\z/, 'a key beginning lz1-r' ) for @keys;
    isnt( $keys[0], $keys[1], 'two writes send two keys' );
    my $rows = JSON::PP->new->encode( Lazysite::Odoo::read_calls() );
    my $meta = join '', map { slurp($_) } glob "$d/lazysite/odoo/plans/*/meta.json";
    for my $k (@keys) {
        unlike( $rows, qr/\Q$k\E/, 'the key is in no call record' );
        unlike( $meta, qr/\Q$k\E/, 'and not in a meta.json' );
    }
};

subtest 'a caller\'s key sends the derived key; a repeat answers the first result and makes nothing twice' => sub {
    my $s    = stand();
    my $n0   = partners();
    my $a    = call_b( 'make_now', { name => 'Keyed' }, idem_key => 'keyed-item-0002-b' );
    my $b    = call_b( 'make_now', { name => 'Keyed' }, idem_key => 'keyed-item-0002-b' );
    my @keys = map { $_->{idem} } @{ $s->requests };
    is( scalar @keys, 2, 'two requests, both run-apply' );
    like( $keys[0], qr/\Alz1-[0-9a-f]{64}\z/, 'the derived key' );
    is( $keys[1], $keys[0], 'the same key again' );
    ok( $a->{applied} && !$a->{repeat}, 'the first is not a repeat' ) or diag explain $a;
    ok( $b->{ok} && $b->{applied} && $b->{repeat}, 'the second is a repeat' ) or diag explain $b;
    is( $b->{plan}, $a->{plan}, 'of the same plan' );
    is_deeply( $b->{result}{created}, $a->{result}{created}, 'with the first result' );
    is( partners(), $n0 + 1, 'nothing made twice' );
};

subtest 'a key the three requests hold stays on three requests though the daemon offers run-apply' => sub {
    my $s3 = stand( phases => [] );
    my $a = call_b( 'make_now', { name => 'ThreeFirst' }, idem_key => 'stay-three-0003-c' );
    is_deeply( $s3->sent, [qw(run approve apply)], 'first, three requests' );
    my $s1 = stand();
    my $n0 = partners();
    my $b = call_b( 'make_now', { name => 'ThreeFirst' }, idem_key => 'stay-three-0003-c' );
    is_deeply( $s1->sent, ['run'], 'the repeat of that key sends run alone, as the three-request path does' ) or diag explain $b;
    ok( $b->{repeat} && $b->{applied}, 'and answers the first result' ) or diag explain $b;
    is( partners(), $n0, 'nothing made again' );
};

subtest 'oomd\'s idem-phase refusal is a named refusal and nothing else is sent' => sub {
    my $s = stand( refuse_before => [ 'refused', 'idem-phase', 'idem key was bound by a run' ] );
    my $r = call_b( 'make_now', { name => 'PhaseClash' }, idem_key => 'phase-clash-0004-d' );
    is( $r->{kind}, 'refused', 'refused' ) or diag explain $r;
    like( $r->{error}, qr/made the other way/, 'saying the key was used the other way' );
    is_deeply( $s->sent, ['run-apply'], 'only the one request, no run, approve or apply after it' );
};

subtest 'usage, idem-mismatch and read-only are what the extension says today, and leave no plan folder' => sub {
    my $dirs = plan_dirs();
    for my $c ( [ usage => 'usage', 'invalid' ], [ refused => 'idem-mismatch', 'refused' ], [ refused => 'read-only', 'read-only' ] ) {
        my ( $k, $code, $want ) = @$c;
        my $s = stand( refuse_before => [ $k, $code, 'a message' ] );
        my $r = call_b( 'make_now', { name => "Refused $code" } );
        is( $r->{kind}, $want, "$code is $want" ) or diag explain $r;
        is_deeply( $s->sent, ['run-apply'], "$code: one request" );
    }
    is( plan_dirs(), $dirs, 'no plan folder was left' );
};

subtest 'a partial apply is apply-incomplete, an unknown change is recorded and resumes through the daemon' => sub {
    my $s = stand();
    my $r = call_b('timeout_now');
    is_deeply( $s->sent, ['run-apply'], 'one request' );
    is( $r->{kind},    'apply-incomplete', 'apply-incomplete' ) or diag explain $r;
    is( $r->{unknown}, 1,                  'unknown' );
    like( $r->{run} // '', qr/\A[0-9a-f]{32}\z/, 'the run is named' );
    ok( exists $r->{may_assume},         'may_assume is given' );
    ok( meta_of( $r->{run} )->{unknown}, 'meta.json records it unknown' );
    my ( undef, $x ) = quiet( sub { Lazysite::Odoo::resume( $r->{run}, %SAM, assume_done => ['submit:81'] ) } );
    is( Lazysite::Odoo::last_via(), 'daemon', 'the resume went through the daemon' );
    ok( $x->{ok}, 'settled by its journal' ) or diag explain $x;
};

subtest 'a plan with nothing to apply answers the held result built from the daemon\'s plan.json, with no approval' => sub {
    my $s = stand();
    my $r = call_b( 'clock_now', { name => 'Nobody' } );
    is_deeply( $s->sent, ['run-apply'], 'one request' );
    ok( $r->{ok} && $r->{applied}, 'answered' ) or diag explain $r;
    is( $r->{result}{counts}{held},        1, 'one held change' ) or diag explain $r;
    is( $r->{result}{changes}[0]{outcome}, 'held',                 'named held' );
    is( $r->{result}{changes}[0]{reason},  'no position was sent', 'with its reason' );
    my $m   = meta_of( $r->{plan} );
    my $run = slurp_json("$d/lazysite/odoo/runs/$m->{run_id}/run.json");
    ok( !$run->{approval}, 'no approval is in the run record' ) or diag explain $run;
    ok( !-e "$d/lazysite/odoo/plans/$r->{plan}/plan.json", 'and no local plan.json was needed' );
};

subtest 'an apply refused after the approval is refused as it says; the same key again is idem-unapplied' => sub {
    my $s  = stand( apply_refuses => [ 'refused', 'stale', 'the plan is stale' ] );
    my $n0 = partners();
    my $r = call_b( 'make_now', { name => 'Unapplied' }, idem_key => 'unapplied-item-5-e' );
    is( $r->{kind}, 'stale', 'the first time: the apply\'s own refusal' ) or diag explain $r;
    is( partners(), $n0,     'nothing made' );
    $s->{apply_refuses} = undef;
    $s->reset_log;
    my $q = call_b( 'make_now', { name => 'Unapplied' }, idem_key => 'unapplied-item-5-e' );
    is( $q->{kind}, 'refused', 'the same key again is refused' ) or diag explain $q;
    like( $q->{error}, qr/approved and not applied/, 'saying the first write was approved and not applied' );
    like( $q->{error}, qr/new key/, 'and that a new key makes a new request' );
    is( $q->{code}, 'idem-unapplied', 'by name' );
    is_deeply( $s->sent, ['run-apply'], 'one request, and no apply' );
    is( partners(), $n0, 'still nothing made' );
    my $new = call_b( 'make_now', { name => 'Unapplied' }, idem_key => 'unapplied-item-5-f' );
    ok( $new->{applied}, 'a new key makes a new request' ) or diag explain $new;
    is( partners(), $n0 + 1, 'and writes' );
};

subtest 'a timeout is transport-failure with no plan folder, and the caller\'s repeat writes the record it lacks' => sub {
    my $dirs = plan_dirs();
    my $s    = stand( transport => 1 );
    my $r = call_b( 'make_now', { name => 'TimedOut' }, idem_key => 'timed-out-item-6-g' );
    is( $r->{kind},  'transport-failure', 'transport-failure' ) or diag explain $r;
    is( plan_dirs(), $dirs,               'no plan folder' );
    $s = stand( lose_answer => 1 );
    my $n0 = partners();
    my $l = call_b( 'make_now', { name => 'AnswerLost' }, idem_key => 'lost-answer-item-7-h' );
    is( $l->{kind},  'transport-failure', 'a lost answer is transport-failure' );
    is( partners(),  $n0 + 1,             'though oomd made the record' );
    is( plan_dirs(), $dirs,               'and lazysite wrote none' );
    $s->{lose_answer} = 0;
    my $again = call_b( 'make_now', { name => 'AnswerLost' }, idem_key => 'lost-answer-item-7-h' );
    ok( $again->{applied} && $again->{repeat}, 'the repeat answers the first answer' ) or diag explain $again;
    is( partners(), $n0 + 1, 'nothing made twice' );
    ok( meta_of( $again->{plan} )->{run_apply}, 'and the meta.json it lacked is written' );
};

subtest 'an old daemon\'s "unknown phase" sends three requests and is remembered; another usage is a refusal' => sub {
    my $s = stand( unknown_phase => 1 );
    my $r = call_b( 'make_now', { name => 'OldDaemon' } );
    ok( $r->{ok} && $r->{applied}, 'applied' ) or diag explain $r;
    is_deeply( $s->sent, [qw(run-apply run approve apply)], 'run-apply was tried once, then the three requests' );
    $s->reset_log;
    call_b( 'make_now', { name => 'OldDaemon2' } );
    is_deeply( $s->sent, [qw(run approve apply)], 'and it is not tried again' );
    my $u = stand( refuse_before => [ 'usage', 'usage', 'the params are wrong' ] );
    my $x = call_b( 'make_now', { name => 'OtherUsage' } );
    is( $x->{kind}, 'invalid', 'any other usage is a refusal' );
    is_deeply( $u->sent, ['run-apply'], 'and is not retried down the other path' );
};

subtest 'an anonymous binding\'s spent run-apply write leaves no visitor hash in its records' => sub {
    my $s = stand();
    my $r = call_b( 'anon_now', { name => 'AnonSecretName' }, mode => 'public', actor => '', visitor_key => $VA, ip => '192.0.2.9' );
    ok( $r->{applied}, 'applied' ) or diag explain $r;
    is_deeply( $s->sent, ['run-apply'], 'by one request' );
    my $m    = meta_of( $r->{plan} );
    my $hash = ( $s->requests->[0]{actor} // '' ) =~ /\Avisitor:(\w+)\z/ ? $1 : '';
    ok( length $hash, 'the request\'s actor was the visitor\'s label' );
    for my $f ( "$d/lazysite/odoo/plans/$r->{plan}/meta.json", map { "$d/lazysite/odoo/runs/$m->{run_id}/$_" } qw(plan.json run.json result.json) ) {
        next unless -f $f;
        unlike( slurp($f), qr/\Q$hash\E/,      "no visitor hash in $f" ) if length $hash;
        unlike( slurp($f), qr/AnonSecretName/, "no parameter value in $f" );
    }
};

subtest 'the one request is the person\'s label with a note naming the binding, on the plan, approval and apply' => sub {
    my $s = stand();
    my $r = call_b( 'make_now', { name => 'WhoActed' } );
    my $q = $s->requests->[0];
    is( $q->{actor}, 'account:sam', 'the actor is the person\'s label as run sends it' );
    is( $q->{note}, 'apply: immediate on the binding make_now', 'the note names the binding' );
    my $m   = meta_of( $r->{plan} );
    my $run = slurp_json("$d/lazysite/odoo/runs/$m->{run_id}/run.json");
    is( $run->{approval}{by}, 'account:sam', 'oomd\'s approval is by the person' ) or diag explain $run;
};

# SM1593: the call record says which path a write took.
subtest 'the call record says run-apply for the one request and apply for the three' => sub {
    my $last = sub { return Lazysite::Odoo::read_calls()->[0] };
    stand();
    call_b( 'make_now', { name => 'RecOne' } );
    is( $last->()->{phase}, 'run-apply', 'a one-request write is recorded as run-apply' );
    is( $last->()->{via},   'daemon',    'through oomd' );
    stand( phases => [] );
    call_b( 'make_now', { name => 'RecThree' } );
    is( $last->()->{phase}, 'apply', 'the three requests keep apply for the last one' );
    stand( unknown_phase => 1 );
    call_b( 'make_now', { name => 'RecOld' } );
    is( $last->()->{phase}, 'apply', 'an old daemon\'s fall-back to three requests is recorded as apply' );
    stand( transport => 1 );
    call_b( 'make_now', { name => 'RecLost' } );
    is( $last->()->{phase}, 'run-apply', 'a one-request write that failed is still recorded as run-apply' );
    stand();
    call_b( 'make_later', { name => 'RecPlan' } );
    is( $last->()->{phase}, 'plan', 'a plan alone is still plan' );
};

subtest 'the access log\'s phases for a one-request write name run-apply and none of plan, approve, apply' => sub {
    stand();
    Lazysite::Timing::begin();
    call_b( 'make_now', { name => 'Timed' } );
    Lazysite::Timing::finish();
    my %ph = map { $_->[0] => 1 } Lazysite::Timing::phases();
    ok( $ph{'run-apply'}, 'run-apply was entered' ) or diag join ',', sort keys %ph;
    ok( !$ph{$_}, "$_ was not" ) for qw(plan approve apply);
};

subtest 'a plan that waits, and its confirm, are the three requests as before' => sub {
    my $s = stand();
    my $p = call_b( 'make_later', { name => 'Later' } );
    ok( $p->{planned}, 'planned' ) or diag explain $p;
    is_deeply( $s->sent, ['run'], 'the plan is one run' );
    my ( undef, $c ) = quiet( sub { Lazysite::Odoo::confirm( $p->{plan}, %SAM ) } );
    ok( $c->{applied}, 'confirmed' ) or diag explain $c;
    is_deeply( $s->sent, [qw(run approve apply)], 'and the confirm is approve and apply' );
};

subtest 'the real oomd (boom 0.65) lists run-apply and answers one request, with no stand-in' => sub {
    $STAND = undef;                        # the extension's own client, as built
    %Lazysite::Odoo::Daemon::ASKED = ();
    my ($c) = $REAL->($d);
    ok( $c, 'the extension builds a client for the real oomd' );
    ok( ( grep { $_ eq 'run-apply' } @{ $c->health->{phases} // [] } ), 'the real oomd\'s health lists run-apply' );
    my $n0 = partners();
    my $r = call_b( 'make_now', { name => 'RealRunApply' }, idem_key => 'real-run-apply-0008-i' );
    is( Lazysite::Odoo::last_via(), 'daemon', 'it went through the real oomd' );
    ok( $r->{ok} && $r->{applied}, 'applied' ) or diag explain $r;
    is( partners(), $n0 + 1, 'one new record in the fake Odoo' );
    my $m = meta_of( $r->{plan} );
    is( $m->{run_apply}, 1, 'the record is marked as a run-apply write' );
    is( Lazysite::Odoo::read_calls()->[0]{phase}, 'run-apply', 'and the call record says run-apply' );
    my $run = slurp_json("$d/lazysite/odoo/runs/$m->{run_id}/run.json");
    is( $run->{approval}{by}, 'account:sam', 'the real oomd\'s approval is by the person' ) or diag explain $run;
    my $again = call_b( 'make_now', { name => 'RealRunApply' }, idem_key => 'real-run-apply-0008-i' );
    ok( $again->{applied} && $again->{repeat}, 'the same key again answers the first result' ) or diag explain $again;
    is( partners(), $n0 + 1, 'nothing made twice' );
    my $nothing = call_b( 'clock_now', { name => 'RealNobody' } );
    ok( $nothing->{ok} && $nothing->{applied}, 'a plan with nothing to apply is answered' ) or diag explain $nothing;
    is( $nothing->{result}{counts}{held}, 1, 'as the held result' ) or diag explain $nothing;
};

oomd_stop($svc);
done_testing;

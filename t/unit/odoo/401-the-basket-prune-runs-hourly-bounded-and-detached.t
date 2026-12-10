#!/usr/bin/perl
# SM1480 ruling 336, ruling 371 (plan section 3, test case 5): THE BASKET PRUNE.
#
# The second layer of the 7 days: the hourly pass removes the records nobody read
# again. It copies n987's plan prune, and holds the same properties:
#
#   * the stamp decides: nothing is due within the hour, and nothing is read
#   * only the winner of a non-blocking flock prunes; a busy lock is skipped
#   * the stamp is written before the pass, so a crash is not retried every request
#   * a pass removes at most 500 entries; the rest wait for the next
#   * a record that cannot be read, or has a shape the code does not know, is left
#     alone and counted
#   * what it removes: a `lines` or `creating` record past its hold, a `quotation`
#     record idle 30 days, an `ended` record past a day, an old orphan lock and a
#     crash's temp file; and nothing inside its hold
#   * it runs in a detached process of its own: the request's process returns at
#     once, owns no child afterwards, and the pass logs one line in its own file
#   * the endpoint claims it only once the basket modules are loaded
#
# Sabotage: let the pass remove a record without the held_out/idle test (the keep
# subtest goes red); drop the $max test (the bound subtest goes red); stamp after
# the pass instead of before (the crash subtest goes red).
use strict;
use warnings;
use Test::More;
use Fcntl       qw(:flock);
use POSIX       qw(WNOHANG);
use Time::HiRes ();
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../../extensions/odoo/lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper                    qw(repo_root site_tempdir);
use Lazysite::Odoo::Basket::Store ();

my $root = repo_root();
my $S    = 'Lazysite::Odoo::Basket::Store';
my $P    = 'Lazysite::Odoo::Basket::Prune';
my $NOW  = 1_800_000_000;
my $DAY  = 86400;
$ENV{LAZYSITE_LOG_LEVEL} = 'FATAL';

my $docroot = site_tempdir();
my $lz      = "$docroot/lazysite";
mkdir $lz;
my $DIR = "$lz/odoo/basket";

sub id_n { return $S->can('id_for')->("key $_[0]") }

# a record made at $at, and moved to $state by a callback at $upd
sub make {
    my ( $n, %o ) = @_;
    my $id = id_n($n);
    my ($r) = $S->can('update')->(
        $lz, $id,
        sub {
            my ($x) = @_;
            push @{ $x->{lines} }, { variant => 1, quantity => '1' };
            1;
        },
        create => { visitor => 'a' x 16 },
        now    => $o{at} // $NOW
    );
    die "make $n failed" unless $r;
    if ( $o{state} ) {
        $S->can('update')->(
            $lz, $id,
            sub {
                my ($x) = @_;
                $x->{state} = $o{state};
                $x->{lines} = []   if $o{state} =~ /quotation|ended/;
                $x->{order} = 'S1' if $o{state} =~ /quotation|ended/;
                1;
            },
            now => $o{upd} // $o{at} // $NOW
        );
    }
    return $id;
}
sub present { return -e "$DIR/$_[0].json" ? 1 : 0 }

make(0);    # makes the directory
require "$root/lazysite-odoo.pl";

subtest 'the endpoint claims the basket prune only once the basket modules are loaded' => sub {
    local $ENV{DOCUMENT_ROOT} = $docroot;
    ok( !$INC{'Lazysite/Odoo/Basket/Prune.pm'}, 'the prune module is not loaded yet' );
    main::_basket_housekeeping();
    ok( !-e "$DIR/prune.stamp", 'so no stamp was made and nothing was read' );
};

require Lazysite::Odoo::Basket::Prune;

subtest 'the stamp decides, and only the winner of the lock prunes' => sub {
    unlink "$DIR/prune.stamp";
    is( $P->can('claim')->( "$lz/nowhere", now => $NOW ), undef, 'no store, nothing due' );
    my $fh = $P->can('claim')->( $lz, now => $NOW );
    ok( $fh,                   'no stamp: a claim' );
    ok( -s "$DIR/prune.stamp", 'the stamp is written at the claim, before any pass' );
    is( $P->can('claim')->( $lz, now => $NOW + 10 ), undef, 'a second claim in the hour finds nothing due' );
    close $fh;

    # an old stamp whose lock is held: skip, never wait
    utime $NOW - 2 * 3600, $NOW - 2 * 3600, "$DIR/prune.stamp";
    my $first = $P->can('claim')->( $lz, now => $NOW );
    ok( $first, 'an old stamp: a claim' );
    utime $NOW - 2 * 3600, $NOW - 2 * 3600, "$DIR/prune.stamp";
    my $t0 = Time::HiRes::time();
    is( $P->can('claim')->( $lz, now => $NOW ), undef, 'while another holds the lock a claim is refused' );
    cmp_ok( Time::HiRes::time() - $t0, '<', 1, 'without waiting' );
    close $first;
};

subtest 'a pass that crashes is not retried on every request' => sub {
    utime 0, 0, "$DIR/prune.stamp";
    my $fh = $P->can('claim')->( $lz, now => time );
    ok( $fh, 'claimed' );
    close $fh;    # the pass never ran
    is( $P->can('claim')->( $lz, now => time + 5 ), undef, 'the stamp already says it ran, so nothing is due for an hour' );
};

subtest 'what is removed and what is kept' => sub {
    my %id = (
        fresh_lines   => make( 1, at => $NOW - 2 * $DAY ),
        expired_lines => make( 2, at => $NOW - 8 * $DAY ),
        expired_create => make( 3, at => $NOW - 9 * $DAY, state => 'creating', upd => $NOW - 8 * $DAY ),
        idle_quotation => make( 4, at => $NOW - 33 * $DAY, state => 'quotation', upd => $NOW - 31 * $DAY ),
        used_quotation => make( 5, at => $NOW - 12 * $DAY, state => 'quotation', upd => $NOW - 10 * $DAY ),
        ended_old => make( 6, at => $NOW - 5 * $DAY, state => 'ended', upd => $NOW - 2 * $DAY ),
        ended_new => make( 7, at => $NOW - 5 * $DAY, state => 'ended', upd => $NOW - 3600 ),
        edge_lines => make( 8, at => $NOW - 7 * $DAY + 60 ),
    );
    my $bad = $S->can('id_for')->('corrupt');
    open my $c, '>', "$DIR/$bad.json" or die $!;
    print {$c} 'not json';
    close $c;
    my $odd = $S->can('id_for')->('odd');
    open my $o, '>', "$DIR/$odd.json" or die $!;
    print {$o} qq({"v":2,"id":"$odd"});
    close $o;
    my $gone = $S->can('id_for')->('gone');
    my $lock = "$DIR/$gone.lock";
    my $temp = "$DIR/$id{fresh_lines}.json.tmp.4242";
    for my $f ( $lock, $temp ) { open my $h, '>', $f or die $!; close $h; utime $NOW - 3 * $DAY, $NOW - 3 * $DAY, $f }
    my $young = "$DIR/" . $S->can('id_for')->('young') . '.lock';
    open my $y, '>', $young or die $!;
    close $y;
    utime $NOW - 60, $NOW - 60, $young;

    my $n = $P->can('run')->( $lz, undef, now => $NOW );
    ok( $n, 'a pass ran' );
    for my $k (qw(fresh_lines used_quotation ended_new edge_lines)) { ok( present( $id{$k} ), "$k is kept" ) }
    for my $k (qw(expired_lines expired_create idle_quotation ended_old)) { ok( !present( $id{$k} ), "$k is removed" ) }
    is( $n->{expired}, 2, 'two held out' );
    is( $n->{idle},    1, 'one idle quotation' );
    is( $n->{ended},   1, 'one ended' );
    ok( -e "$DIR/$bad.json", 'an unreadable record is left alone' );
    ok( -e "$DIR/$odd.json", 'and so is one of a shape the code does not know' );
    is( $n->{corrupt}, 2, 'both counted' );
    ok( !-e $lock, 'an old lock with no record is removed' );
    ok( !-e $temp, 'an old temp is removed' );
    ok( -e $young, 'a lock made a minute ago is kept' );
    is( $n->{locks}, 5, 'the locks of the four removed records, and the orphan' );
    is( $n->{temp},  1, 'one temp counted' );
    my $held = do { my $x = $id{used_quotation}; "$DIR/$x.lock" };
    ok( -e $held, 'the lock of a record that stays is kept' );
    my $m = $P->can('run')->( $lz, undef, now => $NOW );
    is( $m->{removed}, 0, 'a second pass finds nothing more' );
    unlink "$DIR/$bad.json", "$DIR/$odd.json";
};

subtest 'a pass removes at most 500 and the rest wait' => sub {
    my @old = map { make( 1000 + $_, at => $NOW - 9 * $DAY ) } 1 .. 520;
    my $n   = $P->can('run')->( $lz, undef, now => $NOW );
    is( $n->{removed},                     500, 'one pass removes 500' );
    is( $n->{expired},                     500, 'all of them records' );
    is( ( grep { present($_) } @old ) + 0, 20,  'and 20 wait' );
    $n = $P->can('run')->( $lz, undef, now => $NOW );
    is( $n->{expired},                     20, 'the next pass takes the rest' );
    is( ( grep { present($_) } @old ) + 0, 0,  'none left' );
    my @more = map { make( 3000 + $_, at => $NOW - 9 * $DAY ) } 1 .. 10;
    my $few  = $P->can('run')->( $lz, undef, now => $NOW, max => 3 );
    is( $few->{removed},                    3, 'and the bound is a parameter' );
    is( ( grep { present($_) } @more ) + 0, 7, 'so seven wait' );
};

subtest 'a pass that cannot list the store says so and does not die' => sub {
    local $ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
    chmod 0000, $DIR;
    my $f = "$docroot/err.txt";
    open my $save, '>&', \*STDERR or die;
    open STDERR,   '>',  $f       or die;
    my $n = eval { $P->can('run')->( $lz, undef, now => $NOW ) };
    open STDERR, '>&', $save or die;
    chmod 0700, $DIR;
    ok( !$@, 'it did not die' );
    is( $n, undef, 'it returns nothing' );
    open my $in, '<', $f or die;
    my $log = do { local $/; <$in> };
    like( $log, qr/the basket prune failed/, 'and logs one line' );
};

subtest 'the pass is a detached process: the request returns at once and owns no child' => sub {
    local $ENV{DOCUMENT_ROOT} = $docroot;
    my $marker = "$docroot/ran.txt";
    unlink $marker;
    utime 0, 0, "$DIR/prune.stamp";
    my $fh = $P->can('claim')->( $lz, now => time );
    ok( $fh, 'claimed' );
    my $t0 = Time::HiRes::time();
    main::_detach_prune(
        $fh,
        sub {
            Time::HiRes::sleep(1);
            open my $m, '>', $marker or return undef;
            print {$m} "ran\n";
            close $m;
            return 7;
        },
        'odoo-basket', 'the basket prune ran', 'odoo-basket-prune.log'
    );
    my $took = Time::HiRes::time() - $t0;
    cmp_ok( $took, '<', 0.9, "the request's process returned in ${took}s, inside the pass" );
    ok( !-e $marker, 'the pass was still running' );
    is( waitpid( -1, WNOHANG ), -1, 'and this process has no child, running or left to reap' );
    my $lock_held = sub {
        open my $s, '<', "$DIR/prune.stamp" or return 0;
        return flock( $s, LOCK_EX | LOCK_NB ) ? ( flock( $s, LOCK_UN ) && 0 ) : 1;
    };
    ok( $lock_held->(), 'it holds the stamp\'s lock while it runs' );
    for ( 1 .. 100 ) { last if -e $marker && !$lock_held->(); select( undef, undef, undef, 0.05 ) }
    ok( -e $marker, 'it ran to the end' );
    is( waitpid( -1, WNOHANG ), -1, 'and still no child of ours' );
    my $log  = "$lz/logs/odoo-basket-prune.log";
    my $text = do { open my $l, '<', $log or die "no log: $!"; local $/; <$l> };
    like( $text, qr/the basket prune ran.*removed=7/, 'one line in its own log file' );
    ok( !-e "$lz/logs/odoo-prune.log" || !-s "$lz/logs/odoo-prune.log", 'not in the plan prune\'s' );
};

subtest 'the endpoint hands a due basket prune to the detached pass' => sub {
    local $ENV{DOCUMENT_ROOT} = $docroot;
    my $id = make( 2000, at => time - 9 * $DAY );
    utime 0, 0, "$DIR/prune.stamp";
    main::_basket_housekeeping();
    is( waitpid( -1, WNOHANG ), -1, 'no child left to reap' );
    my $ok;
    for ( 1 .. 100 ) { if ( !present($id) ) { $ok = 1; last } select( undef, undef, undef, 0.05 ) }
    ok( $ok, 'the expired record is removed by the pass' );
    my $before = ( stat "$DIR/prune.stamp" )[9];
    main::_basket_housekeeping();
    is( ( stat "$DIR/prune.stamp" )[9], $before, 'a second request in the hour does nothing' );
};

done_testing;

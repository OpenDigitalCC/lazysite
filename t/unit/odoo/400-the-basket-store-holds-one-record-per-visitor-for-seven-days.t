#!/usr/bin/perl
# SM1480 decision 4, ruling 336, ruling 371 (plan section 3, test cases 1 to 4 and 6):
# THE BASKET STORE.
#
#   * a record is one file per visitor key, named by a hash of the key, made on
#     the first line and read back whole; a variant that is not an integer, a
#     quantity that is not text of a number, a 51st line and a record over 16 KB
#     are refused and the stored record is left as it was
#   * the file is mode 0600 in a 0700 directory, and a token held in it appears
#     in no log line the store writes, even when the record cannot be read
#   * a record in `lines` or `creating` is gone 7 days after its first line was
#     added: read at created + 7 days + 1 second it is absent and its file is
#     gone; a `quotation` record is not expired by that rule; the site's days
#     lower the 7 and never raise it
#   * the clock is absolute: a line added on day 6 does not move `expires`
#   * two processes adding to one record under the lock lose no update; a lock
#     that is not free in the wait is `busy`; the site's record cap is `full`
#   * an unreadable record is `unreadable` and named in the log, never `absent`
#
# Sabotage: make get() skip the held_out check (the expiry subtest goes red);
# move `expires` on every write (the absolute-clock subtest goes red); drop the
# lock from update() (the two-processes subtest goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(site_tempdir);
use lib "$FindBin::Bin/../../../extensions/odoo/lib";
use Lazysite::Odoo::Basket::Store ();

my $S   = 'Lazysite::Odoo::Basket::Store';
my $lz  = site_tempdir() . '/lazysite';
my $NOW = 1_800_000_000;
my $DAY = 86400;
mkdir $lz;

my $KEY = 'k' x 43;
my $ID  = $S->can('id_for')->($KEY);
my $TOK = 'tok-SECRET-0123456789abcdef';

sub add_line {
    my ( $variant, $q ) = @_;
    return sub { my ($r) = @_; push @{ $r->{lines} }, { variant => $variant, quantity => $q }; return 1 };
}
sub mk { my (%o) = @_; return $S->can('update')->( $lz, $ID, add_line( 12, '2' ), create => { visitor => 'a' x 16 }, now => $NOW, %o ) }

# capture what the store logs while a block runs
sub logged {
    my ($code) = @_;
    my $f = "$lz/stderr.txt";
    open my $save, '>&', \*STDERR or die;
    open STDERR,   '>',  $f       or die;
    local $ENV{LAZYSITE_LOG_LEVEL} = 'DEBUG';
    $code->();
    open STDERR, '>&', $save or die;
    open my $in, '<',  $f    or die;
    local $/;
    return <$in> // '';
}

subtest 'the record is one file named by a hash of the key' => sub {
    like( $ID, qr/\A[0-9a-f]{64}\z/, 'the name is 64 hex digits' );
    unlike( $ID, qr/\Q$KEY\E/, 'and is not the key' );
    is( $S->can('id_for')->(undef), undef, 'no key names nothing' );
    is( $S->can('id_for')->(''),    undef, 'an empty key names nothing' );
    my ( $r, $why ) = $S->can('get')->( $lz, $ID, now => $NOW );
    is( $why, 'absent', 'nothing before the first line' );
    ( $r, $why ) = mk();
    ok( $r, "the first line makes the record ($why)" );
    is( $r->{state},   'lines',         'in state lines' );
    is( $r->{rev},     1,               'revision 1' );
    is( $r->{created}, $NOW,            'created is the first line' );
    is( $r->{expires}, $NOW + 7 * $DAY, 'held 7 days' );
    is_deeply( $r->{lines}, [ { variant => 12, quantity => '2' } ], 'the line' );
    my ( $g, $gw ) = $S->can('get')->( $lz, $ID, now => $NOW + 5 );
    is( $gw, 'ok', 'read back' );
    is_deeply( $g->{lines}, $r->{lines}, 'whole' );
    is( $g->{visitor}, 'a' x 16, 'it names the visitor as the payments attempt does' );
    ok( !exists $g->{key}, 'and holds no key' );
    my ($v) = $S->can('visitor_for')->($KEY);
    like( $v, qr/\A[0-9a-f]{16}\z/, 'the visitor tag is 16 hex' );
};

subtest 'a line is an integer variant and a quantity of text, at most 50, in at most 16 KB' => sub {
    my $before = do { open my $f, '<', "$lz/odoo/basket/$ID.json" or die; local $/; <$f> };
    for my $bad ( [ 'x', '1' ], [ '1.5', '1' ], [ '0', '1' ], [ '-3', '1' ], [ '12', 'two' ], [ '12', '' ], [ '12', '0' ], [ '12', '-1' ], [ '99999999999', '1' ] ) {
        my ( $r, $why ) = $S->can('update')->( $lz, $ID, add_line(@$bad), now => $NOW );
        ok( !$r, "variant '$bad->[0]' quantity '$bad->[1]' is refused" );
        like( $why, qr/\Ainvalid: bad line\z/, '... as a bad line' );
    }
    my ( $r, $why ) = $S->can('update')->( $lz, $ID, add_line( 12, '1' ), now => $NOW );
    like( $why, qr/a variant twice/, 'a variant twice in one record is refused' );
    ( $r, $why ) = $S->can('update')->( $lz, $ID, add_line( 13, '1.25' ), now => $NOW );
    ok( $r, 'a decimal quantity is text and is kept' );
    is( $r->{lines}[-1]{quantity}, '1.25', 'as text' );
    ( $r, $why ) = $S->can('update')->(
        $lz, $ID,
        sub { my ($x) = @_; push @{ $x->{lines} }, { variant => $_, quantity => '1' } for 100 .. 200; 1 },
        now => $NOW
    );
    like( $why, qr/more than 50 lines/, 'a 51st line is refused' );
    ( $r, $why ) = $S->can('update')->( $lz, $ID, sub { my ($x) = @_; $x->{contact} = { name => 'n' x 20000 }; 1 }, now => $NOW );
    is( $why, 'too large', 'a record over 16 KB is refused' );
    my ($again) = $S->can('get')->( $lz, $ID, now => $NOW );
    is( scalar @{ $again->{lines} }, 2, 'and the stored record is as it was before the refusals' );
    ( $r, $why ) = $S->can('update')->( $lz, $ID, sub { die "boom\n" }, now => $NOW );
    is( $why, 'change failed', 'a callback that dies changes nothing' );
    ( $r, $why ) = $S->can('update')->( $lz, $ID, sub { 0 }, now => $NOW );
    ok( $r, 'a callback that returns false leaves the record, unsaved' );
    is( $r->{rev}, $again->{rev}, 'no new revision' );
    my ($vok) = $S->can("validate")->( { %$again, v => 2 } );
    ok( !$vok, 'a shape the code does not know is not written' );
};

subtest 'the file is 0600 in a 0700 directory and the token is in no log line' => sub {
    my $f = "$lz/odoo/basket/$ID.json";
    is( sprintf( '%04o', ( stat $f )[2] & 07777 ), '0600', 'the record is 0600' );
    is( sprintf( '%04o', ( stat "$lz/odoo/basket" )[2] & 07777 ), '0700', 'the directory is 0700' );
    is( sprintf( '%04o', ( stat "$lz/odoo/basket/by-order" )[2] & 07777 ), '0700', 'so is by-order' );
    is( sprintf( '%04o', ( stat "$lz/odoo/basket/$ID.lock" )[2] & 07777 ), '0600', 'and the lock' );
    my $log = logged(
        sub {
            $S->can('update')->( $lz, $ID, sub { my ($r) = @_; $r->{state} = 'quotation'; $r->{lines} = []; $r->{order} = 'S00042'; $r->{token} = $TOK; 1 }, now => $NOW );
            $S->can('get')->( $lz, $ID, now => $NOW );
            $S->can('update')->( $lz, $ID, sub { die "token $TOK\n" }, now => $NOW );
            chmod 0000, $f;
            my ( $r, $why ) = $S->can('get')->( $lz, $ID, now => $NOW );
            is( $why, 'unreadable', 'an unopenable record is unreadable, not absent' );
            chmod 0600, $f;
            open my $out, '>', $f or die;
            print {$out} '{"id":"' . $ID . '","token":"' . $TOK . '", broken';
            close $out;
            ( $r, $why ) = $S->can('get')->( $lz, $ID, now => $NOW );
            is( $why, 'unreadable', 'a record that is not JSON is unreadable' );
        }
    );
    unlike( $log, qr/\Q$TOK\E/, 'the token appears in no log line' );
    like( $log, qr/\Q$ID.json\E/, 'the unreadable record is named' );
    unlink $f;
};

subtest 'a lines record is gone 7 days after its first line, and a quotation is not' => sub {
    my ( $r, $why ) = mk();
    ok( $r, 'made' );
    my $f = "$lz/odoo/basket/$ID.json";
    my ( $g, $gw ) = $S->can('get')->( $lz, $ID, now => $NOW + 7 * $DAY - 1 );
    is( $gw, 'ok', 'held one second before' );
    ( $g, $gw ) = $S->can('get')->( $lz, $ID, now => $NOW + 7 * $DAY + 1 );
    ok( !$g, 'absent at created + 7 days + 1 second' );
    is( $gw, 'expired', 'and says why' );
    ok( !-e $f, 'and its file is gone' );

    mk();
    $S->can('update')->( $lz, $ID, sub { $_[0]{state} = 'creating'; $_[0]{contact} = { email => 'a@example.org' }; 1 }, now => $NOW + $DAY );
    ( $g, $gw ) = $S->can('get')->( $lz, $ID, now => $NOW + 7 * $DAY + 1 );
    is( $gw, 'expired', 'a record being created is held no longer' );
    ok( !-e $f, 'its file is gone' );

    mk();
    $S->can('update')->( $lz, $ID, sub { $_[0]{state} = 'quotation'; $_[0]{lines} = []; $_[0]{order} = 'S00042'; 1 }, now => $NOW + $DAY );
    ( $g, $gw ) = $S->can('get')->( $lz, $ID, now => $NOW + 40 * $DAY );
    is( $gw,         'ok',     'a quotation record is not expired by the 7 days' );
    is( $g->{order}, 'S00042', 'it keeps its order' );
    unlink $f;

    ( $r, $why ) = mk( hold_days => 3 );
    is( $r->{expires}, $NOW + 3 * $DAY, 'the site may lower the days' );
    unlink $f;
    ( $r, $why ) = mk( hold_days => 30 );
    is( $r->{expires},                 $NOW + 7 * $DAY, 'and never raise them' );
    is( $S->can('hold_days')->(0),     7,               'zero is the default' );
    is( $S->can('hold_days')->('abc'), 7,               'text is the default' );
    is( $S->can('hold_days')->(undef), 7,               'unset is the default' );
    is( $S->can('hold_days')->(1),     1,               'one is valid' );
    unlink $f;

    # an add after the hold ended starts a fresh record, and says so
    mk();
    my ( $n, $nw, $info ) = $S->can('update')->( $lz, $ID, add_line( 20, '1' ), create => { visitor => 'a' x 16 }, now => $NOW + 8 * $DAY );
    ok( $n,               'an add after day 7 makes a fresh record' );
    ok( $info->{expired}, 'and says the hold ended' );
    is( $n->{created}, $NOW + 8 * $DAY, 'its clock starts then' );
    is_deeply( $n->{lines}, [ { variant => 20, quantity => '1' } ], 'with only the new line' );
    unlink $f;

    ( $n, $nw, $info ) = $S->can('update')->( $lz, $ID, add_line( 20, '1' ), now => $NOW );
    is( $nw, 'absent', 'a change with no create option on an absent record is absent' );
};

subtest 'the clock is absolute: a line on day 6 does not move expires' => sub {
    unlink "$lz/odoo/basket/$ID.json";
    my ($first) = mk();
    my ($late) = $S->can('update')->( $lz, $ID, add_line( 14, '1' ), now => $NOW + 6 * $DAY );
    is( $late->{expires}, $first->{expires}, 'expires is where the first line put it' );
    is( $late->{created}, $first->{created}, 'created is set once' );
    is( $late->{updated}, $NOW + 6 * $DAY,   'updated moves' );
    my ( $g, $gw ) = $S->can('get')->( $lz, $ID, now => $NOW + 7 * $DAY + 1 );
    is( $gw, 'expired', 'the basket touched daily still ends on day 7' );
};

subtest 'two processes adding to one record lose no update; a held lock is busy' => sub {
    unlink "$lz/odoo/basket/$ID.json";
    mk();
    my @pid;
    for my $base ( 100, 200 ) {
        my $pid = fork;
        die "fork: $!" unless defined $pid;
        if ( !$pid ) {
            my $bad = 0;
            for my $i ( 1 .. 12 ) {
                my ($r) = $S->can('update')->( $lz, $ID, add_line( $base + $i, '1' ), now => $NOW + $i );
                $bad++ unless $r;
            }
            exit( $bad ? 1 : 0 );
        }
        push @pid, $pid;
    }
    my $failed = 0;
    for my $p (@pid) { waitpid $p, 0; $failed++ if $? }
    is( $failed, 0, 'every update was applied' );
    my ($g) = $S->can('get')->( $lz, $ID, now => $NOW );
    is( scalar @{ $g->{lines} }, 25, 'the first line and 24 more: none lost' );
    is( $g->{rev},               25, 'one revision for each' );

    my ($held) = $S->can('_lock')->( $lz, $ID, 1 );
    ok( $held, 'the lock is taken here' );
    my ( $r, $why ) = $S->can('update')->( $lz, $ID, add_line( 999, '1' ), now => $NOW, wait => 0.2 );
    is( $why, 'busy', 'another update that cannot get it in its wait is busy' );
    close $held;
    ( $r, $why ) = $S->can('update')->( $lz, $ID, add_line( 999, '1' ), now => $NOW, wait => 0.2 );
    ok( $r, 'and goes through once it is free' );
};

subtest 'the site caps its records' => sub {
    my $n = $S->can('count')->($lz);
    cmp_ok( $n, '>=', 1, "the store counts its records ($n)" );
    my $other = $S->can('id_for')->('another key');
    my ( $r, $why ) = $S->can('update')->( $lz, $other, add_line( 1, '1' ), create => { visitor => 'b' x 16 }, now => $NOW, max_records => $n );
    is( $why, 'full', 'a new record at the cap is full' );
    ok( !-e "$lz/odoo/basket/$other.json", 'and none was made' );
    ( $r, $why ) = $S->can('update')->( $lz, $ID, add_line( 998, '1' ), create => { visitor => 'a' x 16 }, now => $NOW, max_records => $n );
    ok( $r, 'a change to a record that exists is not refused by the cap' );
    ( $r, $why ) = $S->can('update')->( $lz, $other, add_line( 1, '1' ), create => { visitor => 'b' x 16 }, now => $NOW, max_records => $n + 5 );
    ok( $r, 'below the cap a new one is made' );
    is( $S->can('count')->("$lz/nowhere"), 0, 'a store never made holds none' );
};

subtest 'an id that is not 64 hex digits names nothing' => sub {
    for my $bad ( undef, '', '../../etc/passwd', 'A' x 64, 'a' x 63, "a" x 64 . "\n" ) {
        my ( $r, $why ) = $S->can('get')->( $lz, $bad );
        is( $why, 'absent', 'get: ' . ( defined $bad ? ( $bad =~ s/\n/\\n/gr ) : 'undef' ) );
        ( $r, $why ) = $S->can('update')->( $lz, $bad, sub { 1 }, create => {} );
        is( $why, 'absent', 'update names nothing either' );
    }
};

done_testing;

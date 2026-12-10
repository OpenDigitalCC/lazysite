#!/usr/bin/perl
# SM1480 decision 4, ruling 336, ruling 371 (plan section 4, test cases 8 to 12): THE MOVE FROM
# LINES TO A QUOTATION, against the stand-in FakeOomShop (nothing here reaches an Odoo).
#
#   * 8  guest contact: the record is `creating` (with the contact and an idem) BEFORE Odoo is
#        asked; the idem is the call's idempotency key; the order's access token is caught from the
#        one answer and stored; the contact is wiped; the by-order pointer names the record; the
#        answer, a log line and the call context name no token; an email or phone alone only keeps
#        the contact with the lines
#   * 9  each refusal returns the record to `lines` with the contact kept; a refusal Odoo cannot be
#        told apart from a lost answer keeps the idem
#   * 10 the lost-answer hazard: Odoo applied, the answer or the store write was lost, the retry
#        answers the same order and no token; the failure is logged BY NAME and the record is
#        recoverable by a fresh contact
#   * 11 member: the first add makes the quotation through the session binding; a sign-in after
#        held lines runs basket_from ONCE; the held rows become `held` notices once
#   * 12 a guest who signs in keeps the guest quotation and gets the `guest-basket` notice
#
# Sabotage: write the record after the Odoo call instead of before it (the write-ahead subtest goes
# red); keep the token out of the record (the token subtest goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP qw(encode_json decode_json);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../../extensions/odoo/lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper                    qw(site_tempdir);
use FakeOomShop                   ();
use Lazysite::Odoo::Basket::Store ();
use Lazysite::Odoo::Basket::Lines ();
use Lazysite::Odoo::Basket::Move  ();

my $S       = 'Lazysite::Odoo::Basket::Store';
my $L       = 'Lazysite::Odoo::Basket::Lines';
my $M       = 'Lazysite::Odoo::Basket::Move';
my $NOW     = 1_800_000_000;
my $docroot = site_tempdir();
my $lz      = "$docroot/lazysite";
mkdir $lz;
my $DIR = "$lz/odoo/basket";

my $fake = FakeOomShop->new;
$fake->add_variant( 12, name => 'Rice',  price => '3.20', stock => 10, uom => 'kg' );
$fake->add_variant( 13, name => 'Beans', price => '1.10', stock => 2 );
$fake->add_variant( 14, name => 'Gone',  price => '9.99', stock => 0 );
$fake->install;

my %BIND = ( create => 'b-create', member_create => 'b-mcreate', member_set => 'b-mset', member_read => 'b-mread' );
my %FORM = ( name => 'A. Customer', email => 'a@example.org', street => '1 High St', city => 'Leeds', zip => 'LS1 1AA', country => 'gb', phone => '+44 113 496 0000' );

sub rec_of { my ($k) = @_; my ($r) = $S->can('peek')->( $lz, $S->can('id_for')->($k) ); return $r }
sub lines_for {
    my ( $k, @pairs ) = @_;
    while ( my ( $v, $q ) = splice @pairs, 0, 2 ) {
        my $ans = $L->can('change')->( $lz, key => $k, op => 'add', variant => $v, quantity => $q, now => $NOW );
        die "add failed: " . encode_json($ans) unless $ans->{ok};
    }
}
sub contact { my ( $k, %o ) = @_; return $M->can('contact')->( $lz, docroot => $docroot, key => $k, contact => $o{form} // {%FORM}, bindings => \%BIND, now => $o{now} // $NOW ) }
sub logged {
    my ($code) = @_;
    my $f = "$docroot/stderr.txt";
    open my $save, '>&', \*STDERR or die;
    open STDERR,   '>',  $f       or die;
    local $ENV{LAZYSITE_LOG_LEVEL} = 'DEBUG';
    $code->();
    open STDERR, '>&', $save or die;
    open my $in, '<',  $f    or die;
    local $/;
    return <$in> // '';
}

subtest 'a contact is written ahead, the token is caught, and the contact is wiped' => sub {
    my $k = 'guest-one-' . ( 'a' x 30 );
    lines_for( $k, 12 => '2', 13 => '1' );
    my ( %seen, $log );
    $fake->hook(
        sub {
            my ( $role, $in, $ctx ) = @_;
            return unless $role eq 'create';
            my $r = rec_of($k);
            %seen = ( state => $r->{state}, idem => $r->{idem}, email => ( $r->{contact} || {} )->{email}, key => $ctx->{idem_key}, lines => scalar @{ $r->{lines} } );
        }
    );
    my $ans;
    $log = logged( sub { $ans = contact($k) } );
    $fake->hook(undef);
    is( $seen{state}, 'creating',      'the record said `creating` when Odoo was asked' );
    is( $seen{email}, 'a@example.org', 'with the contact held' );
    is( $seen{lines}, 2,               'and the lines still there' );
    like( $seen{idem}, qr/\A[0-9a-f]{32}\z/, 'and 128 random bits as idem' );
    is( $seen{key}, $seen{idem}, 'the idem is the call\'s Idempotency-Key' );
    ok( $ans->{ok}, 'the move answered ok' ) or diag explain $ans;
    is( $ans->{basket}{state}, 'quotation', 'a quotation' );
    my $name = $ans->{basket}{order};
    like( $name, qr/\AS\d{5}\z/, 'with the order\'s name' );
    is( scalar @{ $ans->{basket}{lines} }, 2, 'the answer shows the lines' );
    my $r = rec_of($k);
    my $o = $fake->order($name);
    is( $r->{state}, 'quotation', 'the record is a quotation' );
    is( $r->{token}, $o->{token}, 'it holds the token Odoo gave once' );
    is( $r->{order}, $name,       'and the order' );
    is( $r->{order_id}, $o->{id}, 'and its integer id, which the shop operations take (ruling 372 A0)' );
    like( $r->{order_id}, qr/\A[1-9][0-9]*\z/, 'an integer' );
    is( $r->{as},    'guest',     'as a guest' );
    is_deeply( $r->{lines}, [], 'no lines' );
    is( $r->{contact}, undef, 'and no contact: Odoo holds the partner now' );
    ok( !exists $r->{idem}, 'and no idem' );
    my $id = $S->can('id_for')->($k);
    my ( $pid, $pst ) = $S->can('id_for_order')->( $lz, $name );
    is( $pid, $id, 'the by-order pointer names the record' );
    my $call = ( $fake->calls_for('create') )[-1];
    is( $call->{input}{country}, 'GB', 'the country went in upper case' );
    is_deeply( $call->{input}{lines}, [ { variant => 12, quantity => '2' }, { variant => 13, quantity => '1' } ], 'the lines went as text' );
    my $json = encode_json($ans);
    unlike( $json, qr/\Q$o->{token}\E/,               'the token is not in the answer' );
    unlike( $json, qr/a\@example\.org|High St|Leeds/, 'nor is the contact' );
    unlike( $log,  qr/\Q$o->{token}\E|a\@example\.org|High St/, 'nor in a log line' );
    my $calls = encode_json( [ map { $_->{ctx} } $fake->calls ] );
    unlike( $calls, qr/\Q$o->{token}\E/, 'nor in what the call was given as context' );
    my $file = do { open my $f, '<', "$DIR/$id.json" or die; local $/; <$f> };
    is( sprintf( '%04o', ( stat "$DIR/$id.json" )[2] & 07777 ), '0600', 'the file holding the token is 0600' );
    like( $file, qr/\Q$o->{token}\E/, 'and it is the one place the token is' );
    is( $M->can('contact')->( $lz, docroot => $docroot, key => $k, contact => {%FORM}, bindings => \%BIND, now => $NOW )->{kind}, 'not-lines', 'a second contact on a quotation is not a pre-contact basket' );
};

subtest 'an email or a phone alone is kept with the lines and makes nothing' => sub {
    my $k = 'guest-two-' . ( 'b' x 30 );
    lines_for( $k, 12 => '1' );
    $fake->reset_calls;
    my $ans = contact( $k, form => { email => 'b@example.org' } );
    ok( $ans->{ok}, 'ok' );
    is( $ans->{basket}{state},                     'lines', 'still lines' );
    is( scalar( () = $fake->calls_for('create') ), 0,       'Odoo was not asked' );
    is_deeply( rec_of($k)->{contact}, { email => 'b@example.org' }, 'the contact is in the record' );
    $ans = contact( $k, form => { phone => '+44 113 496 0000' } );
    is_deeply( rec_of($k)->{contact}, { email => 'b@example.org', phone => '+44 113 496 0000' }, 'a second piece is merged' );
    is( $fake->calls_for('create') + 0, 0, 'still nothing made' );
    $ans = contact( $k, form => { name => 'B', street => '2 Low Rd', city => 'York', zip => 'YO1 1AA', country => 'GB' } );
    ok( $ans->{ok} && $ans->{basket}{state} eq 'quotation', 'the whole form, with what was held, makes the quotation' ) or diag explain $ans;
    is( ( $fake->calls_for('create') )[0]{input}{email}, 'b@example.org', 'using the email given earlier' );
};

subtest 'a contact that is not valid reaches nothing' => sub {
    my $k = 'guest-three-' . ( 'c' x 30 );
    lines_for( $k, 12 => '1' );
    $fake->reset_calls;
    for my $case ( [ 'no way to reach' => { name => 'N' } ], [ 'bad email' => { email => 'nope' } ], [ 'angle bracket' => { email => 'a@example.org', name => '<b>x' } ],
        [ 'control character' => { email => 'a@example.org', city => "Le\x01eds" } ], [ 'too long' => { email => 'a@example.org', street => 'x' x 129 } ],
        [ 'bad country' => { email => 'a@example.org', country => 'GBR' } ], [ 'bad phone' => { phone => 'call me' } ], [ 'a reference' => { email => ['x'] } ] )
    {
        my $ans = contact( $k, form => $case->[1] );
        is( $ans->{kind}, 'invalid', $case->[0] );
    }
    is( $M->can('contact')->( $lz, docroot => $docroot, key => $k, contact => 'x', bindings => \%BIND )->{kind}, 'invalid', 'not a hash' );
    is( scalar $fake->calls, 0, 'no call was made' );
    my $empty = contact( 'guest-empty-' . ( 'e' x 30 ) );
    is( $empty->{kind}, 'invalid', 'a contact with nothing in the basket is invalid' );
    like( $empty->{error}, qr/Add something/, 'and says why' );
    is( scalar $fake->calls, 0, 'and asks nothing' );
};

subtest 'each refusal returns the record to lines with the contact kept' => sub {
    my $k = 'guest-four-' . ( 'd' x 30 );
    lines_for( $k, 12 => '1', 14 => '1' );
    $fake->reset_calls;
    my $ans = contact($k);
    is( $ans->{kind}, 'stock',        'a line out of stock is `stock`' );
    is( $ans->{code}, 'out-of-stock', 'naming which' );
    my $r = rec_of($k);
    is( $r->{state},          'lines',         'the record is lines again' );
    is( $r->{contact}{email}, 'a@example.org', 'the contact is kept for a retry' );
    ok( !defined $r->{idem}, 'and no idem: Odoo did not apply it' );
    is( scalar @{ $r->{lines} }, 2, 'the lines are kept' );
    $L->can('change')->( $lz, key => $k, op => 'remove', variant => 14, now => $NOW );
    $fake->fail_role( create => { ok => 0, kind => 'refused', code => 'usage', error => 'the street is wrong' } );
    $ans = contact($k);
    is( $ans->{kind}, 'invalid', '`usage` is invalid' );
    unlike( encode_json($ans), qr/the street is wrong/, 'Odoo\'s words are not passed on' );
    is( rec_of($k)->{state}, 'lines', 'lines again' );
    $fake->fail_role( create => { ok => 0, kind => 'transport-failure', error => 'down' } );
    $ans = contact($k);
    is( $ans->{kind}, 'unavailable', 'a transport failure is unavailable' );
    my $kept = rec_of($k);
    is( $kept->{state}, 'lines', 'lines again' );
    like( $kept->{idem}, qr/\A[0-9a-f]{32}\z/, 'but the idem is kept: Odoo may have applied it' );
    $fake->fail_role( create => undef );
    $fake->reset_calls;
    $ans = contact($k);
    ok( $ans->{ok}, 'the retry succeeds' );
    is( ( $fake->calls_for('create') )[0]{ctx}{idem_key}, $kept->{idem}, 'with the same idempotency key' );
    # a record being created a moment ago is busy
    my $bk = 'guest-five-' . ( 'f' x 30 );
    lines_for( $bk, 12 => '1' );
    $S->can('update')->( $lz, $S->can('id_for')->($bk), sub { $_[0]{state} = 'creating'; $_[0]{creating_at} = $NOW - 5; $_[0]{idem} = 'i' x 32; 1 }, now => $NOW );
    is( contact($bk)->{kind}, 'busy', 'a create in flight is busy' );
    $fake->reset_calls;
    my $late = $M->can('contact')->( $lz, docroot => $docroot, key => $bk, contact => {%FORM}, bindings => \%BIND, now => $NOW + 120 );
    ok( $late->{ok}, 'one that has been in flight a minute is taken to have died, and is tried again' );
};

subtest 'a lost answer is logged by name and recovered by a fresh contact' => sub {
    my $k = 'guest-six-' . ( 'g' x 30 );
    lines_for( $k, 12 => '1' );
    $fake->reset_calls;
    $fake->lose_answer(1);
    my $before = scalar $fake->orders;
    my $ans    = contact($k);
    is( $ans->{kind}, 'unavailable', 'Odoo applied and the answer never came: unavailable' );
    is( scalar( $fake->orders ), $before + 1, 'and the quotation exists in Odoo' );
    my $idem = rec_of($k)->{idem};
    ok( $idem, 'the record keeps the idem' );
    my $log;
    $log = logged( sub { $ans = contact($k) } );
    is( $ans->{kind}, 'unavailable', 'the retry (same idem) answers the same order and no token' );
    is( scalar( $fake->orders ), $before + 1, 'no second quotation was made by the retry' );
    like( $log, qr/basket quotation unreachable: Odoo made it and no access token came back/, 'the failure is logged by name' );
    my ($orphan) = grep { ( $_->{owner} // '' ) eq 'guest' } $fake->newest;
    like( $log, qr/order=\Q$orphan->{name}\E/, 'naming the order' );
    unlike( $log, qr/\Q$orphan->{token}\E|a\@example\.org/, 'and never the token or the contact' );
    my $r = rec_of($k);
    is( $r->{state}, 'lines', 'the record is lines again' );
    ok( !defined $r->{idem}, 'with no idem' );
    is( $r->{contact}{email}, 'a@example.org', 'and the contact kept' );
    $ans = contact($k);
    ok( $ans->{ok}, 'a fresh contact makes a second quotation' );
    is( scalar( $fake->orders ), $before + 2, 'two exist in Odoo; the first is for Odoo\'s abandoned job' );

    # the store write fails after Odoo applied
    my $k2 = 'guest-seven-' . ( 'h' x 30 );
    lines_for( $k2, 13 => '1' );
    my $n0 = scalar $fake->orders;
    local $Lazysite::Odoo::Basket::Move::AFTER_CREATE = sub { chmod 0500, $DIR };
    $log = logged( sub { $ans = contact($k2) } );
    chmod 0700, $DIR;
    $Lazysite::Odoo::Basket::Move::AFTER_CREATE = undef;
    is( $ans->{kind},            'unavailable', 'the failed write is unavailable' );
    is( scalar( $fake->orders ), $n0 + 1,       'Odoo made the quotation' );
    like( $log, qr/basket quotation unreachable: Odoo made it and the record could not be written/, 'logged by name' );
    my ($made) = $fake->newest;
    like( $log, qr/order=\Q$made->{name}\E/, 'with the order\'s name' );
    unlike( $log, qr/\Q$made->{token}\E/, 'never the token' );
    is( rec_of($k2)->{state}, 'creating', 'the record is as it was written ahead' );
    $ans = $M->can('contact')->( $lz, docroot => $docroot, key => $k2, contact => {%FORM}, bindings => \%BIND, now => $NOW + 120 );
    is( $ans->{kind},         'unavailable', 'the retry has no token to take' );
    is( rec_of($k2)->{state}, 'lines',       'and the record is recoverable' );
    $ans = contact($k2);
    ok( $ans->{ok}, 'by a fresh contact' );
};

subtest 'a signed-in person has a quotation from the first line' => sub {
    my $k = 'member-one-' . ( 'm' x 30 );
    my %who = ( docroot => $docroot, key => $k, bindings => \%BIND, ctx => { odoo_session => 'sess-A' }, now => $NOW );
    $fake->reset_calls;
    my $ans = $M->can('member_change')->( $lz, %who, op => 'add', variant => 12, quantity => '2' );
    ok( $ans->{ok}, 'the first add' ) or diag explain $ans;
    is( $ans->{basket}{state},              'quotation', 'is a quotation' );
    is( $ans->{basket}{as},                 'account',   'as an account' );
    is( $ans->{basket}{lines}[0]{quantity}, '2',         'with the line' );
    is( $ans->{basket}{lines}[0]{name},     'Rice',      'as Odoo reports it' );
    is( $ans->{basket}{totals}{total},      '7.68',      'and the totals Odoo gives' );
    is( $ans->{basket}{totals}{complete},   1,           'complete' );
    my $r = rec_of($k);
    is( $r->{state}, 'quotation', 'the record is a quotation' );
    ok( !defined $r->{token}, 'with no token' );
    is( $r->{as}, 'account', 'as an account' );
    is( $r->{order_id}, $fake->order( $r->{order} )->{id}, 'it keeps the order\'s integer id from shop.basket\'s report (ruling 372 A0)' );
    $ans = $M->can('member_change')->( $lz, %who, op => 'add', variant => 12, quantity => '1' );
    is( $ans->{basket}{lines}[0]{quantity}, '3', 'an add adds to what Odoo holds' );
    $ans = $M->can('member_change')->( $lz, %who, op => 'remove', variant => 12 );
    is( scalar @{ $ans->{basket}{lines} }, 0, 'a remove empties it' );
    $fake->fail_role( member_set => { ok => 0, kind => 'refused', code => 'insufficient-stock' } );
    $ans = $M->can('member_change')->( $lz, %who, op => 'add', variant => 13, quantity => '9' );
    is( $ans->{kind}, 'stock', 'a stock refusal is `stock`' );
    $fake->fail_role( member_set => undef );
};

subtest 'a sign-in after held lines moves them once and says what Odoo held' => sub {
    my $k = 'member-two-' . ( 'n' x 30 );
    lines_for( $k, 12 => '1', 14 => '1' );
    $fake->reset_calls;
    my %who = ( docroot => $docroot, key => $k, bindings => \%BIND, ctx => { odoo_session => 'sess-B' }, session => 1, now => $NOW );
    my $none = $M->can('sync')->( $lz, %who, session => 0 );
    is( $none->{moved},      0, 'with no session nothing moves' );
    is( scalar $fake->calls, 0, 'and Odoo is not asked' );
    my $s = $M->can('sync')->( $lz, %who );
    is( $s->{moved}, 1, 'the first call that sees both moves the lines' );
    is( scalar( () = $fake->calls_for('member_create') ), 1, 'with one shop.basket_from' );
    is_deeply( [ map { "$_->{kind}:$_->{variant}" } @{ $s->{notices} } ], ['held:14'], 'the row Odoo held is a notice' );
    is( $s->{answer}{basket}{state}, 'quotation', 'the answer is the quotation' );
    is( $s->{answer}{basket}{as},    'account',   'as an account' );
    is_deeply( [ map { $_->{variant} } @{ $s->{answer}{basket}{lines} } ], [12], 'holding the line that could be had' );
    my $r = rec_of($k);
    is( $r->{state}, 'quotation', 'the record follows' );
    is_deeply( $r->{lines}, [], 'with no lines' );
    my $again = $M->can('sync')->( $lz, %who );
    is( $again->{moved}, 0, 'a second call moves nothing' );
    is_deeply( $again->{notices}, [], 'and does not say it again' );
    is( scalar( () = $fake->calls_for('member_create') ), 1, 'and asked Odoo nothing' );

    # a person who already has a basket: the held lines are added to it
    my $k2 = 'member-three-' . ( 'o' x 30 );
    my %w2 = ( %who, key => $k2, ctx => { odoo_session => 'sess-A' } );
    $M->can('member_change')->( $lz, %w2, key => 'member-seed-' . ( 'p' x 30 ), op => 'add', variant => 12, quantity => '2' );
    lines_for( $k2, 12 => '1' );
    $s = $M->can('sync')->( $lz, %w2 );
    ok( $s->{moved}, 'moved' );
    is( $s->{answer}{basket}{lines}[0]{quantity}, '3', 'onto the basket the person already had: 2 + 1' );
    $fake->fail_role( member_create => { ok => 0, kind => 'transport-failure' } );
    my $k3 = 'member-four-' . ( 'q' x 30 );
    lines_for( $k3, 13 => '1' );
    $s = $M->can('sync')->( $lz, %who, key => $k3 );
    is( $s->{moved},          0,             'a failed move moves nothing' );
    is( $s->{answer}{kind},   'unavailable', 'and says so' );
    is( rec_of($k3)->{state}, 'lines',       'the lines are still held' );
    $fake->fail_role( member_create => undef );
};

subtest 'a guest who signs in keeps the guest quotation and is told' => sub {
    my $k = 'guest-eight-' . ( 'r' x 30 );
    lines_for( $k, 12 => '1' );
    my $made = contact($k);
    ok( $made->{ok}, 'a guest quotation' );
    my $before = rec_of($k);
    $fake->reset_calls;
    my %who = ( docroot => $docroot, key => $k, bindings => \%BIND, ctx => { odoo_session => 'sess-C' }, session => 1, now => $NOW );
    for ( 1 .. 2 ) {
        my $s = $M->can('sync')->( $lz, %who );
        is( $s->{moved}, 0, 'nothing moves' );
        is_deeply( [ map { $_->{kind} } @{ $s->{notices} } ], ['guest-basket'], 'the page is told, every call while it stands' );
    }
    is( scalar $fake->calls, 0, 'Odoo is not asked' );
    is_deeply( rec_of($k), $before, 'and the record is as it was' );
};

done_testing;

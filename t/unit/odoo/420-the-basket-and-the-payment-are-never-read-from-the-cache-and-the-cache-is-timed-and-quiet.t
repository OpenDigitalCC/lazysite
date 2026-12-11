#!/usr/bin/perl
# SM1513 (ruling 327, ruling 373; plan sections 4.8, 4.10 and 7, cases R38 to R41, R43 and R44): THE BASKET AND THE PAYMENT ARE NEVER
# READ FROM THE CACHE, AND THE CACHE IS TIMED AND QUIET.
#
#   * R38 a basket role binding, and the payments bindings, are read live whatever their definition names: the basket's
#         send_op and the payments client pass no_readcache, and a classed binding then reaches the engine every time;
#         `lazysite check` says when a basket role names a class and when basket_binding_read is unset
#   * R39 the payment start's stock refusal is unchanged with the read cache on and holding a stale "available" entry
#   * R40 a hit has a `cache` phase and reached no engine; a miss has the cache and the call phase; a binding with no
#         class has the call phase and no cache phase
#   * R41 the Server-Timing description of `cache` is hit, miss, stale or skip
#   * R43 the report carries cached_at and age on a hit and cached 0 live
#   * R44 no entry value, no key beyond its first 8 characters and no parameter value is in a log line, the audit line or the
#         call record
#
# Sabotage: drop no_readcache from Basket::_send (R38 goes red); log the whole key in ReadCache (R44 goes red).
use strict;
use warnings;
use Test::More;
use JSON::PP ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper                       qw(repo_root);
use OdooTest                         qw(oom_or_skip shop_ready bind);
use FakeReadSource                   ();
use Lazysite::Odoo::ReadCache::Store ();

BEGIN { oom_or_skip() }
use Lazysite::Odoo              ();
use Lazysite::Odoo::Basket      ();
use Lazysite::Odoo::Basket::Pay ();
use Lazysite::Odoo::Check       ();
use Lazysite::Timing            ();

my $root = repo_root();

sub slurp { my ($f) = @_; open my $fh, '<', $f or die "$f: $!"; local $/; return scalar <$fh> }

# the whole of what this process wrote to STDERR while the block ran
sub said {
    my ($code) = @_;
    my $buf = '';
    open my $save, '>&', \*STDERR or die $!;
    close STDERR;
    open STDERR, '>', \$buf or die $!;
    my @r = eval { $code->() };
    my $e = $@;
    close STDERR;
    open STDERR, '>&', $save or die $!;
    die $e if $e;
    return ( $buf, @r );
}

my ( $site, $oomfake ) = shop_ready();
bind( $site, id => 'cached', operation => 'shop.products', modes => 'public,scheduled', cache => 'price', params => 'n=limit' );
bind( $site, id => 'plain', operation => 'shop.products', modes => 'public', params => 'n=limit' );
bind( $site, id => 'shopread', operation => 'shop.products', modes => 'public', cache => 'price', params => 'n=limit' );
local $Lazysite::Odoo::DOCROOT = $site;
my $CONF = slurp("$site/lazysite/odoo.conf");
sub conf_with { my (%kv) = @_; open my $o, '>', "$site/lazysite/odoo.conf" or die $!; print {$o} $CONF, map { "$_: $kv{$_}\n" } sort keys %kv; close $o; return }
Lazysite::Timing::operator(1);

# as the endpoint starts a request: a stopwatch, the operator, and the `call` phase opened before the engine runs
sub start {
    Lazysite::Timing::begin();
    Lazysite::Timing::operator(1);
    Lazysite::Timing::to('call');
    return;
}

sub call {
    my ( $id, %o ) = @_;
    my ($b) = Lazysite::Odoo::find_binding($id);
    Lazysite::Odoo::reset_via();
    start();
    return Lazysite::Odoo::call( $b, { n => 2 }, ip => '203.0.113.5', mode => 'public', %o );
}

sub phases {
    Lazysite::Timing::finish();
    return { map { $_->[0] => $_->[1] } Lazysite::Timing::phases() } }

subtest 'R40 R41 R43 the cache phase, its description and the report of a hit' => sub {
    my $m = call('cached');
    ok( $m->{ok}, 'a first read' ) or diag explain $m;
    my $ph = phases();
    ok( defined $ph->{cache}, 'a miss has a cache phase' );
    ok( defined $ph->{call},  'and a call phase' );
    like( Lazysite::Timing::header_line(), qr/cache;desc="miss";dur=/, 'R41 described miss' );
    is( $m->{report}{cached}, 0, 'R43 live says cached 0' );
    ok( !exists $m->{report}{cached_at}, 'and carries no cached_at' );

    my $h = call('cached');
    is( $h->{report}{cached}, 1, 'a second read is a hit' );
    $ph = phases();
    ok( defined $ph->{cache}, 'R40 a hit has a cache phase' );
    cmp_ok( $ph->{call} // 0, '<', 50, 'and the call phase is only what the endpoint opened before it (it reaches no engine)' );
    is( Lazysite::Odoo::last_via(), undef, 'it reached no engine' );
    like( Lazysite::Timing::header_line(), qr/cache;desc="hit";dur=/, 'R41 described hit' );
    like( $h->{report}{cached_at}, qr/\A\d{9,12}\z/, 'R43 cached_at is when it was read' );
    like( $h->{report}{age},       qr/\A\d{1,7}\z/,  'and age is seconds' );
    ok( !$h->{report}{stale}, 'not stale' );

    my $p = call('plain');
    $ph = phases();
    ok( !defined $ph->{cache}, 'R40 a binding that names no class has no cache phase' );
    ok( defined $ph->{call},   'and has its call phase' );
    unlike( Lazysite::Timing::header_line(), qr/cache/, 'and says nothing of a cache' );

    # skip: a request value that is not bounded reads live
    require Lazysite::Odoo::ReadCache;
    my $nb = { id => 'cached', operation => 'shop.products', params => { n => 'limit' }, fixed => {}, cache => ['price'] };
    start();
    my $s = Lazysite::Odoo::ReadCache::begin( binding => $nb, params => { limit => "2;3 'x'" }, lz => "$site/lazysite", conn => { url => 'u', db => 'd', login => 'l' }, mode => 'public' );
    is( $s->{state}, 'skip', 'a value that is not bounded reads live' );
    like( Lazysite::Timing::header_line(), qr/cache;desc="skip";dur=/, 'R41 described skip when it is read live and not kept' ) or diag Lazysite::Timing::header_line();

    # stale: the refill lock held elsewhere, the entry expired
    my $lz    = "$site/lazysite";
    my @files = glob("$lz/odoo/readcache/*/*.json");
    ok( scalar @files, 'entries on disk' );
    for my $f (@files) {
        my $raw = JSON::PP::decode_json( slurp($f) );
        $raw->{at} -= 7200;
        open my $o, '>', $f or die $!;
        print {$o} JSON::PP->new->canonical->encode($raw);
        close $o;
        chmod 0600, $f;
        ( my $lock = $f ) =~ s/\.json\z/.lock/;
        open my $lk, '>>', $lock or die $!;
        flock $lk, 2 | 4;
        $oomfake->{_held} //= [];
        push @{ $oomfake->{_held} }, $lk;
    }
    my $st = call('cached');
    like( Lazysite::Timing::header_line(), qr/cache;desc="stale";dur=/, 'R41 described stale' );
    is( $st->{report}{stale}, 1, 'a stale hit says so' );
    close $_ for @{ delete $oomfake->{_held} };
};

subtest 'R38 a basket role and the payment are read live whatever the binding names' => sub {
    my $reached = 0;
    for ( 1 .. 3 ) {
        Lazysite::Odoo::reset_via();
        my $r = Lazysite::Odoo::Basket::send_op( $site, 'shopread', 'read', {}, {}, mode => 'public' );
        $reached++ if defined Lazysite::Odoo::last_via();
        ok( !( ref $r eq 'HASH' && ref $r->{report} eq 'HASH' && $r->{report}{cached} ), "read $_: not from the cache" );
    }
    is( $reached, 3, 'a basket role whose binding names a class reached the engine every time' );
    like( slurp("$root/extensions/payments/lib/Lazysite/Payments/Oom.pm"), qr/Lazysite::Odoo::call\( \$b, \$input, %ctx, no_readcache => 1/, 'the payments client passes no_readcache' );
    like( slurp("$root/extensions/odoo/lib/Lazysite/Odoo/Basket.pm"), qr/Lazysite::Odoo::call\( \$b, \$input, %ctx, no_readcache => 1/, 'and so does the basket' );

    # lazysite check says so
    conf_with( basket_binding_create => 'plain', basket_binding_read => 'shopread', basket_binding_payable => 'plain' );
    my @said;
    Lazysite::Odoo::Check::basket( $site, sub { push @said, [@_] } );
    my @w = grep { $_->[0] eq 'WARN' && $_->[1] =~ /names a read cache class/ } @said;
    is( scalar @w, 1, 'check warns once, for the role that names a class' );
    like( $w[0][1] || '', qr/basket_binding_read/, 'naming the role' );
    conf_with( basket_binding_create => 'plain' );
    @said = ();
    Lazysite::Odoo::Check::basket( $site, sub { push @said, [@_] } );
    ok( ( grep { $_->[0] eq 'WARN' && $_->[1] =~ /no basket_binding_read.*skips its stock check/ } @said ), 'and when basket_binding_read is unset, that the payment start skips its stock check' );
    conf_with( basket_binding_create => 'plain', basket_binding_read => 'plain' );
    @said = ();
    Lazysite::Odoo::Check::basket( $site, sub { push @said, [@_] } );
    ok( !( grep { $_->[1] =~ /no basket_binding_read|read cache class/ } @said ), 'and says neither when both are as they should be' );
};

subtest 'R39 the payment start refuses for stock whatever the cache holds' => sub {
    conf_with( basket_binding_read => 'shopread' );
    # the cache holds a (stale) available entry for the site
    call('cached');
    local $Lazysite::Odoo::Basket::CALLER = sub {
        my ($role) = @_;
        return { ok => 1, report => { lines => [ { variant => 12, orderable => 0, reason => 'out-of-stock' }, { variant => 13, orderable => 1 } ] } };
    };
    my $r = Lazysite::Odoo::Basket::Pay::check( $site, { as => 'guest', order => 'S1', token => 't' }, ctx => {} );
    is( $r->{ok},   0,       'refused' );
    is( $r->{kind}, 'stock', 'for stock' );
    is_deeply( $r->{lines}, [ { variant => 12, reason => 'out-of-stock' } ], 'naming the line and the reason' );
};

subtest 'R44 no entry value, no whole key, no parameter value in a log, an audit line or a call record' => sub {
    my ( $log, $first ) = said( sub { call('cached') } );
    my ( $log2, $hit )  = said( sub { call('cached') } );
    my $lz = "$site/lazysite";
    my @keys = map { m{/([0-9a-f]{64})\.json\z} ? $1 : () } glob("$lz/odoo/readcache/*/*.json");
    ok( scalar @keys, 'there is an entry' );
    my @values;
    my $walk;
    $walk = sub {
        my ($n) = @_;
        if    ( ref $n eq 'HASH' )  { $walk->($_) for values %$n }
        elsif ( ref $n eq 'ARRAY' ) { $walk->($_) for @$n }
        elsif ( defined $n && !ref $n && length $n >= 4 && $n !~ /\A[\d.]+\z/ ) { push @values, "$n" }
    };
    $walk->( $hit->{report}{rows} );
    ok( scalar @values, 'the answer holds values to look for' );
    my $audit = '';
    for my $f ( Lazysite::Odoo::calls_file(), Lazysite::Odoo::recent_file() ) {
        $audit .= slurp($f) if defined $f && -e $f;
    }
    my $all = "$log\n$log2\n$audit";
    for my $k (@keys) {
        unlike( $all, qr/\Q$k\E/, 'no whole key anywhere' );
    }
    for my $v (@values) {
        next if $v =~ /\A(?:cached|shop|plain|public|answered|hit|miss)\z/;
        unlike( $all, qr/"\Q$v\E"|\Q$v\E=/, "the value '$v' is in no log line or record" );
    }
    unlike( $all, qr/n=2|"n":2|"n":"2"/, 'and no parameter value' );
};

done_testing;

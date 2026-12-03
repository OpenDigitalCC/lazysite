#!/usr/bin/perl
# n973: A SITE'S odoo.conf CAN SWITCH ON OOM'S DATA CACHE.
#
# A binding can carry `fixed: "max_age=60"` and OOM's operations accept max_age, but
# OOM answers from its data cache only when its config says data_cache = 1, and the
# extension passed neither data_cache nor data_cache_max_mb. So max_age did nothing on
# any site. `odoo_data_cache` and `odoo_data_cache_max_mb` are read from odoo.conf and
# passed to OOM's Config in both in-process contexts (the connection user's and a
# person's own session) and to oomd's own conf. Unset passes nothing (OOM's default,
# off); a bad value is refused by name and never reaches OOM. No Odoo: the vendored
# OOM, and a stub for the one signal read.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use OdooTest qw(oom_or_skip shop_ready write_conf);

BEGIN { oom_or_skip() }
use Lazysite::Odoo ();
use Odoo::Ops::Config  ();
use Odoo::Ops::Context ();
use Lazysite::Odoo::Daemon ();
use Lazysite::Odoo::Check ();

my ( $d, $fake ) = shop_ready();
my $xdg = tempdir( CLEANUP => 1 );
local $ENV{XDG_CACHE_HOME} = $xdg;

sub conn_with {
    my (%kv) = @_;
    write_conf( $d,
        odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection',
        odoo_packs => OdooTest::shop_namespace(), %kv );
    my ( $c, $why ) = Lazysite::Odoo::connection();
    return ( $c, $why );
}

sub contexts {
    my ($c) = @_;
    return (
        'the connection user\'s' => Lazysite::Odoo::context($c),
        'a person\'s session'    => Lazysite::Odoo::context( $c, session => 'abcdefgh12345678' ),
    );
}

subtest 'unset: nothing is passed and OOM\'s own default (off) stands' => sub {
    my ($c) = conn_with();
    ok( !exists $c->{data_cache} && !exists $c->{data_cache_max_mb}, 'the connection carries neither' );
    my %ctx = contexts($c);
    for my $n ( sort keys %ctx ) {
        my $cfg = $ctx{$n}->config;
        ok( !exists $cfg->{data_cache} && !exists $cfg->{data_cache_max_mb}, "$n Config was given neither" );
        ok( !$cfg->data_cache, "$n Config: data cache off" );
        is( $cfg->data_cache_max_mb, 200, "$n Config: OOM's 200" );
    }
    my ( $text, $why ) = Lazysite::Odoo::Daemon::render_conf($d);
    unlike( $text // '', qr/^data_cache/m, 'oomd\'s conf carries neither' ) or diag $why;
};

subtest 'set: both in-process Configs and oomd\'s conf carry them' => sub {
    my ($c) = conn_with( odoo_data_cache => 1, odoo_data_cache_max_mb => 50 );
    is( $c->{data_cache},        1,  'the connection carries data_cache' );
    is( $c->{data_cache_max_mb}, 50, 'and the size' );
    my %ctx = contexts($c);
    for my $n ( sort keys %ctx ) {
        ok( $ctx{$n}->config->data_cache, "$n Config: data cache on" );
        is( $ctx{$n}->config->data_cache_max_mb, 50, "$n Config: 50 MB" );
    }
    my ($text) = Lazysite::Odoo::Daemon::render_conf($d);
    like( $text // '', qr/^data_cache = 1$/m,        'oomd\'s conf: data_cache' );
    like( $text // '', qr/^data_cache_max_mb = 50$/m, 'oomd\'s conf: the size' );

    my ($z) = conn_with( odoo_data_cache => 0 );
    is( $z->{data_cache}, 0, '0 is a value, not unset' );
    ok( !Lazysite::Odoo::context($z)->config->data_cache, '...and is off' );
    my ($zt) = Lazysite::Odoo::Daemon::render_conf($d);
    like( $zt // '', qr/^data_cache = 0$/m, 'oomd\'s conf says 0' );
    unlike( $zt // '', qr/^data_cache_max_mb/m, 'and no size when none was set' );
};

subtest 'a bad value is refused by name and never reaches OOM' => sub {
    for my $bad ( '2', 'yes', '-1', '1.5', 'on' ) {
        my ( $c, $why ) = conn_with( odoo_data_cache => $bad );
        ok( !$c, "odoo_data_cache '$bad' is refused" );
        like( $why // '', qr/odoo_data_cache must be 0 or 1/, '...naming the setting' );
        my ( $text, $rwhy ) = Lazysite::Odoo::Daemon::render_conf($d);
        ok( !defined $text, '...and oomd\'s conf is not written' );
    }
    for my $bad ( '0', '-5', '1.5', '10MB', 'big', '1048577' ) {
        my ( $c, $why ) = conn_with( odoo_data_cache_max_mb => $bad );
        ok( !$c, "odoo_data_cache_max_mb '$bad' is refused" );
        like( $why // '', qr/odoo_data_cache_max_mb must be a whole number of megabytes above 0/, '...naming the setting' );
    }
};

subtest 'lazysite check refuses a bad value by name and says what is on' => sub {
    my @f;
    my $run = sub {
        my (%kv) = @_;
        write_conf( $d, odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection', %kv );
        my @out;
        Lazysite::Odoo::Check::data_cache( $d, sub { my ( $l, $t, $x ) = @_; push @out, { level => $l, text => $t, fix => $x } } );
        return @out;
    };
    is( scalar( () = $run->() ), 0, 'unset: nothing is said' );
    my @bad = $run->( odoo_data_cache => 'yes' );
    is( $bad[0]{level}, 'FAIL', 'a bad odoo_data_cache is a FAIL' );
    like( $bad[0]{text}, qr/odoo_data_cache must be 0 or 1/, '...by name' );
    @bad = $run->( odoo_data_cache => 1, odoo_data_cache_max_mb => 'big' );
    is( $bad[0]{level}, 'FAIL', 'a bad odoo_data_cache_max_mb is a FAIL' );
    like( $bad[0]{text}, qr/odoo_data_cache_max_mb must be a whole number/, '...by name' );
    my @on = $run->( odoo_data_cache => 1, odoo_data_cache_max_mb => 50 );
    is( $on[0]{level}, 'OK', 'on is an OK' );
    like( $on[0]{text}, qr/data cache is on.*50 MB/, '...naming the size' );
    my @off = $run->( odoo_data_cache_max_mb => 50 );
    like( $off[0]{text}, qr/the data cache is off, so a binding's max_age does nothing/, 'a size with the cache off says max_age does nothing' );
};

subtest 'a second read within max_age is answered from the cache, with no Odoo' => sub {
    # OOM keeps no cache for a context handed a transport double (shop_ready's), so
    # this one runs with none; its one signal read goes to the stub below.
    no warnings 'once';
    local $Lazysite::Odoo::TRANSPORT = undef;
    my ($c) = conn_with( odoo_data_cache => 1 );
    my $ctx = Lazysite::Odoo::context($c);
    my @signal_reads;
    my $stub = bless {}, 'N973::Client';
    {
        no warnings 'once';
        *N973::Client::execute_kw = sub {
            my ( $self, $model, $method ) = @_;
            push @signal_reads, "$model.$method";
            return [ { __count => 3, 'write_date' => '2020-01-01 00:00:00' } ];
        };
    }
    $ctx->{client} = $stub;
    my $data = $ctx->data_cache;
    ok( $data->enabled, 'the context\'s data cache is on' );
    my $fetches = 0;
    my $read = sub {
        $data->read( model => 'product.template', domain => [], fields => [ 'id', 'name' ], max_age => 60,
            fetch => sub { $fetches++; [ { id => 1, name => 'A' } ] } );
    };
    my $first = $read->();
    ok( !$first->{cached}, 'the first read reaches Odoo' );
    my $second = $read->();
    ok( $second->{cached}, 'the second, within max_age, is served from the cache' );
    is( $fetches, 1, 'Odoo was read once' );
    is( $second->{rows}[0]{name}, 'A', 'with the same rows' );

    # with the cache off, max_age does nothing
    my ($o) = conn_with();
    my $off = Lazysite::Odoo::context($o);
    $off->{client} = $stub;
    my $offd = $off->data_cache;
    ok( !$offd->enabled, 'unset: the data cache is off' );
    my $n = 0;
    for ( 1 .. 2 ) {
        my $r = $offd->read( model => 'product.template', domain => [], fields => [ 'id', 'name' ], max_age => 60,
            fetch => sub { $n++; [ { id => 1, name => 'A' } ] } );
        ok( !$r->{cached}, 'unset: a read with max_age is live' );
    }
    is( $n, 2, 'unset: every read reaches Odoo' );
};

subtest 'on: the cache lives in the site\'s own directory, 0700, never a home directory' => sub {
    my ($c) = conn_with( odoo_data_cache => 1 );
    my $want = Lazysite::Odoo::store_dir() . '/cache';
    my %ctx  = contexts($c);
    for my $n ( sort keys %ctx ) {
        is( $ctx{$n}->config->cache_dir, $want, "$n Config: cache_dir is the site's lazysite/odoo/cache" );
    }
    ok( -d $want, 'the directory was made' );
    is( sprintf( '%04o', ( stat $want )[2] & 07777 ), '0700', 'with the modes OOM makes its own (0700)' );
    my ($text) = Lazysite::Odoo::Daemon::render_conf($d);
    like( $text // '', qr/^cache_dir = \Q$want\E$/m, 'and it is the directory oomd is given' );
    my ($u) = conn_with();
    ok( !defined Lazysite::Odoo::context($u)->config->cache_dir, 'unset: no cache_dir is passed' );
};

subtest 'on but the directory cannot be made: the cache stays off for the request' => sub {
    my ($c) = conn_with( odoo_data_cache => 1 );
    my $dir = Lazysite::Odoo::store_dir() . '/cache';
    require File::Path;
    File::Path::remove_tree($dir);
    open my $fh, '>', $dir or die "cannot place a file at $dir: $!";
    close $fh;
    my %ctx = contexts($c);
    for my $n ( sort keys %ctx ) {
        ok( !$ctx{$n}->config->data_cache, "$n Config: data cache off" );
    }
    my @out;
    Lazysite::Odoo::Check::data_cache( $d, sub { my ( $l, $t ) = @_; push @out, "$l $t" } );
    unlink $dir;
    is( scalar @out, 1, 'the check says one thing' );
    like( $out[0] // '', qr/^WARN .*cannot be made or written, so it stays off/, '...a WARN that the cache stays off' );
};

subtest 'an entry is keyed by url, db and login: nobody is served another\'s' => sub {
    require Odoo::Cache::Data;
    my ($c) = conn_with( odoo_data_cache => 1 );
    my $dir = Lazysite::Odoo::data_cache_dir();
    ok( length $dir, 'the site cache directory' );
    my $sig = sub { [ { __count => 3, write_date => '2020-01-01 00:00:00' } ] };
    my $reader = sub {
        my ( $url, $db, $login ) = @_;
        my $n    = 0;
        my $data = Odoo::Cache::Data->new(
            dir => $dir, url => $url, db => $db, login => $login, lang => 'en_GB',
            rpc => sub { $sig->() }, max_mb => 50 );
        return sub {
            my $r = $data->read( model => 'product.template', domain => [], fields => [ 'id', 'name' ], max_age => 60,
                fetch => sub { $n++; [ { id => 1, name => "for $login on $db at $url" } ] } );
            return ( $r, $n );
        };
    };
    my $u = 'https://odoo.example';
    my $alice = $reader->( $u, 'shopdb', 'alice@example.com' );
    my $bob   = $reader->( $u, 'shopdb', 'bob@example.com' );
    my $conn  = $reader->( $u, 'shopdb', 'site-connection' );
    my ($a1) = $alice->();
    ok( !$a1->{cached}, 'alice\'s first read reaches Odoo' );
    my ($a2) = $alice->();
    ok( $a2->{cached}, 'her second is served from the cache' );
    my ( $b1, $bn ) = $bob->();
    ok( !$b1->{cached}, 'bob is not served alice\'s entry' );
    like( $b1->{rows}[0]{name}, qr/^for bob\@/, '...he reads his own' );
    my ($k1) = $conn->();
    ok( !$k1->{cached}, 'the connection user is not served a person\'s entry' );
    my ($a3) = $alice->();
    like( $a3->{rows}[0]{name}, qr/^for alice\@/, 'alice still has her own' );

    # the same login on another database, or at another Odoo, is another cache
    my $other_db  = $reader->( $u, 'otherdb', 'alice@example.com' );
    my $other_url = $reader->( 'https://other.example', 'shopdb', 'alice@example.com' );
    my ($d1) = $other_db->();
    ok( !$d1->{cached}, 'the same login on another database is not served alice\'s entry' );
    my ($l1) = $other_url->();
    ok( !$l1->{cached}, 'the same login at another Odoo is not served it either' );

    # two sites never share a directory
    my $d2 = tempdir( CLEANUP => 1 );
    my $site2 = Odoo::Cache::Data->new( dir => $d2, url => $u, db => 'shopdb', login => 'alice@example.com',
        rpc => sub { $sig->() } );
    my $m = 0;
    my $s2 = $site2->read( model => 'product.template', domain => [], fields => [ 'id', 'name' ], max_age => 60,
        fetch => sub { $m++; [ { id => 1, name => 'site two' } ] } );
    ok( !$s2->{cached}, 'a second site\'s own directory holds none of the first site\'s entries' );
};

done_testing();

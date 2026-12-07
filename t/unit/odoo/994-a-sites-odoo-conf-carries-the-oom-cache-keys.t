#!/usr/bin/perl
# n988: A SITE'S odoo.conf CARRIES THE OOM CACHE KEYS, ON BOTH PATHS.
#
# data_cache, data_cache_max_mb, cache_ttl_fields_unstamped, cache_ttl_stamp_denied and
# cache_stamp_conf are read from lazysite/odoo.conf and handed to OOM in the oomd config
# lazysite writes and in the in-process Config (the connection user's and a person's own
# session). An unset key is in neither, so OOM's own default applies. A bad value is
# refused naming the key and its line; cache_stamp_conf is a plain NAME (OOM takes a
# path, lazysite resolves the name inside the site's own tree) and a URL, a user:pass or
# a path is refused without the value being echoed. `lazysite check` says which keys are
# set. The vendored OOM is 0.44 and does not know the two lifetimes, so the in-process
# Config is read as the hash it was handed; no Odoo is called.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper ();
use OdooTest qw(oom_or_skip shop_ready write_conf);

BEGIN { oom_or_skip() }
use Odoo::Ops::Config      ();
use Odoo::Ops::Context     ();
use Lazysite::Odoo         ();
use Lazysite::Odoo::Daemon ();
use Lazysite::Odoo::Check  ();

my ( $d, $fake ) = shop_ready();
my $xdg = TestHelper::site_tempdir();
local $ENV{XDG_CACHE_HOME} = $xdg;

my @KEYS = qw(data_cache data_cache_max_mb cache_ttl_fields_unstamped cache_ttl_stamp_denied cache_stamp_conf);

sub conn_with {
    my (%kv) = @_;
    write_conf( $d,
        odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection',
        odoo_packs => OdooTest::shop_namespace(), %kv );
    return Lazysite::Odoo::connection();
}

sub contexts {
    my ($c) = @_;
    return (
        'the connection user\'s' => Lazysite::Odoo::context($c),
        'a person\'s session'    => Lazysite::Odoo::context( $c, session => 'abcdefgh12345678' ),
    );
}

sub oomd_text {
    my ( $text, $why ) = Lazysite::Odoo::Daemon::render_conf($d);
    return $text // "(refused: $why)";
}

subtest 'unset: no key is in the connection, an in-process Config or the oomd config' => sub {
    my ($c) = conn_with();
    ok( $c, 'the connection loads' );
    ok( !exists $c->{$_}, "the connection carries no $_" ) for @KEYS;
    my %ctx = contexts($c);
    for my $n ( sort keys %ctx ) {
        my $cfg = $ctx{$n}->config;
        ok( !exists $cfg->{$_}, "$n Config was given no $_" ) for @KEYS;
    }
    my $text = oomd_text();
    unlike( $text, qr/^\Q$_\E\b/m, "oomd's conf has no $_" ) for @KEYS;
};

subtest 'each key set round-trips into the in-process Configs and the oomd config' => sub {
    my %want = (
        data_cache                 => [ 1,    '1' ],
        data_cache_max_mb          => [ 50,   '50' ],
        cache_ttl_fields_unstamped => [ 3600, '3600' ],
        cache_ttl_stamp_denied     => [ 0,    '0' ],
    );
    for my $k ( sort keys %want ) {
        my ( $v, $out ) = @{ $want{$k} };
        my ($c) = conn_with( $k => $v );
        is( $c->{$k}, $out, "$k is in the connection" );
        my %ctx = contexts($c);
        for my $n ( sort keys %ctx ) {
            is( $ctx{$n}->config->{$k}, $out, "$n Config carries $k" );
            ok( !exists $ctx{$n}->config->{cache_stamp_conf}, "...and no cache_stamp_conf, which is unset" );
        }
        like( oomd_text(), qr/^\Q$k\E = \Q$out\E$/m, "oomd's conf carries $k = $out" );
        my ($p) = conn_with( "odoo_$k" => $v );
        is( $p->{$k}, $out, "the odoo_ spelling of $k is read too" );
    }

    my ($c)    = conn_with( cache_stamp_conf => 'ops-reader' );
    my $path = Lazysite::Odoo::store_dir() . '/ops/ops-reader.conf';
    is( $c->{cache_stamp_conf}, 'ops-reader', 'the connection holds the NAME' );
    my %ctx = contexts($c);
    is( $ctx{$_}->config->{cache_stamp_conf}, $path, "$_ Config carries the resolved path" ) for sort keys %ctx;
    like( oomd_text(), qr/^cache_stamp_conf = \Q$path\E$/m, 'oomd\'s conf carries the path the name resolves to, inside the site' );

    my ($all) = conn_with(
        data_cache => 1, data_cache_max_mb => 20, cache_ttl_fields_unstamped => 3600,
        cache_ttl_stamp_denied => 3600, cache_stamp_conf => 'ops-reader' );
    my $text = oomd_text();
    like( $text, qr/^\Q$_\E = /m, "all five at once: $_ is written" ) for @KEYS;
};

subtest 'a bad value of each kind is refused naming the key and its line' => sub {
    my %bad = (
        data_cache                 => [ '2', 'yes', '-1' ],
        data_cache_max_mb          => [ '0', '10MB', '1048577' ],
        cache_ttl_fields_unstamped => [ '-1', '1.5', 'hour', '2592001' ],
        cache_ttl_stamp_denied     => [ '-1', '1.5', 'hour', '2592001' ],
        cache_stamp_conf           => [ '/etc/ops.conf', '../ops', 'a.conf', 'ops reader' ],
    );
    for my $k ( sort keys %bad ) {
        for my $v ( @{ $bad{$k} } ) {
            my ( $c, $why ) = conn_with( $k => $v );
            ok( !$c, "$k '$v' is refused" );
            like( $why // '', qr/\A\Q$k\E must be/, '...naming the key' );
            like( $why // '', qr/\(line \d+ of lazysite\/odoo\.conf\)/, '...and the line' );
            like( oomd_text(), qr/\A\(refused: /, '...and oomd\'s conf is not written' );
        }
    }
    my ( $c, $why ) = conn_with( odoo_cache_ttl_stamp_denied => 'x' );
    like( $why // '', qr/odoo_cache_ttl_stamp_denied must be a whole number of seconds/, 'the spelling the line uses is the one named' );
    ( $c, $why ) = conn_with( data_cache => 1, odoo_data_cache => 0 );
    ok( !$c, 'one key in both spellings with different values is refused' );
    like( $why // '', qr/data_cache and odoo_data_cache are both set/, '...naming both' );
    ( $c, $why ) = conn_with( data_cache => 1, odoo_data_cache => 1 );
    ok( $c, 'both spellings with the same value are accepted' );
};

subtest 'cache_stamp_conf: a URL or a user:pass is refused and never echoed' => sub {
    for my $v ( 'https://user:s3cretpw@ops.example/conf', 'admin:s3cretpw', 'user@host', 'ops.example:8069', 'file:///etc/ops' ) {
        my ( $c, $why ) = conn_with( cache_stamp_conf => $v );
        ok( !$c, "'$v' is refused" );
        like( $why // '', qr/\Acache_stamp_conf must be the plain name of an ops config/, '...as not a name' );
        unlike( $why // '', qr/s3cretpw|ops\.example|user\@host|etc\/ops/, '...and the value is not in the message' );
    }
    my ( $c, $why ) = conn_with( cache_stamp_conf => 'ops-reader_2' );
    ok( $c, 'a plain name is accepted' ) or diag $why;
};

subtest 'lazysite check says which keys are set, and notes the daemon gap' => sub {
    my $run = sub {
        my (%kv) = @_;
        write_conf( $d, odoo_url => 'https://odoo.example', odoo_db => 'shopdb', odoo_login => 'site-connection', %kv );
        my @out;
        Lazysite::Odoo::Check::cache_keys( $d, sub { my ( $l, $t, $x ) = @_; push @out, { level => $l, text => $t, fix => $x } } );
        return @out;
    };
    is( scalar( () = $run->() ), 0, 'nothing set and the daemon off: nothing is said' );

    my @s = $run->( data_cache => 1, cache_ttl_fields_unstamped => 3600, cache_stamp_conf => 'ops-reader', odoo_daemon => 'on' );
    my ($line) = grep { $_->{text} =~ /sets these OOM cache keys/ } @s;
    ok( $line, 'one line says which keys the site sets' );
    like( $line->{text}, qr/data_cache = 1/,                       '...data_cache' );
    like( $line->{text}, qr/cache_ttl_fields_unstamped = 3600/,    '...the lifetime' );
    like( $line->{text}, qr/cache_stamp_conf = ops-reader/,        '...the stamp config by its name' );
    unlike( $line->{text}, qr/cache_ttl_stamp_denied/,             '...and not a key that is unset' );
    ok( ( grep { $_->{level} eq 'WARN' && $_->{text} =~ /ops-reader.*is not there/ } @s ), 'a stamp config whose file is absent is a WARN' );
    ok( !( grep { $_->{text} =~ /neither cache_stamp_conf nor/ } @s ), 'with a stamp config set the daemon note is not made' );

    my $ops = Lazysite::Odoo::store_dir() . '/ops';
    require File::Path;
    File::Path::make_path($ops);
    open my $fh, '>', "$ops/ops-reader.conf" or die "ops config: $!";
    close $fh;
    @s = $run->( cache_stamp_conf => 'ops-reader' );
    ok( !( grep { $_->{level} eq 'WARN' } @s ), 'the file there: no WARN' );
    unlink "$ops/ops-reader.conf";

    my @n = $run->( odoo_daemon => 'on' );
    my ($note) = grep { $_->{text} =~ /neither cache_stamp_conf nor cache_ttl_fields_unstamped is set/ } @n;
    ok( $note, 'daemon on and neither key set: the gap is named' );
    like( $note->{text}, qr/does not ask Odoo/, '...with what the check cannot tell' );
    my @o = $run->( odoo_daemon => 'on', cache_ttl_fields_unstamped => 3600 );
    ok( !( grep { $_->{text} =~ /neither cache_stamp_conf nor/ } @o ), 'either key set: not named' );

    my @f = $run->( cache_ttl_stamp_denied => 'soon' );
    is( $f[0]{level}, 'FAIL', 'a bad value is a FAIL' );
    like( $f[0]{text}, qr/cache_ttl_stamp_denied must be a whole number of seconds.*line \d+/, '...naming the key and the line' );

    my @v = $run->( cache_ttl_stamp_denied => 3600 );
    ok( ( grep { $_->{level} eq 'WARN' && $_->{text} =~ /older than 0\.50 does not know them/ } @v ),
        'the vendored OOM (0.44) does not know the lifetimes: WARN' );
};

done_testing;

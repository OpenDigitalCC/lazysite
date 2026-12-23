#!/usr/bin/perl
# SM1633: a pooled worker decodes the group store, and parses the groups file, once per
# identity of each file, for a signed-in request too.
#
# SM1622 held the store-fault gate's verdict. A signed-in request still decoded
# groups-settings.json with the pure-Perl JSON::PP on every ask, several times in one
# request: the manager capabilities are asked one by one (render.pm, 14 of them), each
# ask decoded the store and then walked the groups through _group_closure, which read
# the store and parsed auth/groups again. 51 decodes and 18 reads of the groups file for
# one signed-in page. The worker now holds both under the file's identity
# (lazysite-processor.pl, _conf_json_hash and _conf_group_map, on the snapshot of
# _conf_snapshot) and hands every caller a NEW copy.
#
# Every request here goes through handle_one_request(), as the accept loop runs it, in
# one process: one worker. WHAT IS COUNTED is calls of JSON::PP::decode_json on the store's
# text (a wrapper installed after the processor loads, so a decode made anywhere on the
# path is seen), and reads of a path ending auth/groups (an `open` hook installed before
# the processor is compiled). A hold that serves a stale answer fails the value
# assertions; no hold fails the counts; a hold that hands out its own structure fails
# subtest 5.
use strict;
use warnings;

our @GROUPS_READS;

BEGIN {
    *CORE::GLOBAL::open = sub (*;$@) {
        no strict 'refs';
        require Symbol;
        my ( $mode, $path ) = @_ >= 3 ? ( $_[1], $_[2] ) : ( $_[1], undef );
        if ( @_ >= 3 && defined $path && !ref $path && $path =~ m{auth/groups\z} && $mode =~ /\A\+?</ ) {
            push @main::GROUPS_READS, $path;
        }
        if ( defined $_[0] && !ref $_[0] ) {
            my $h = Symbol::qualify_to_ref( $_[0], scalar caller );
            return @_ == 2 ? CORE::open( $h, $_[1] ) : @_ == 3 ? CORE::open( $h, $_[1], $_[2] ) : CORE::open( $h, $_[1], $_[2], @_[ 3 .. $#_ ] );
        }
        return @_ == 2 ? CORE::open( $_[0], $_[1] ) : @_ == 3 ? CORE::open( $_[0], $_[1], $_[2] ) : CORE::open( $_[0], $_[1], $_[2], @_[ 3 .. $#_ ] );
    };
}

use Test::More;
use FindBin;
use Time::HiRes ();
use lib "$FindBin::Bin/../lib";
use TestHelper qw(setup_auth_site site_tempdir repo_root);

my $root    = repo_root();
my $docroot = site_tempdir();
setup_auth_site($docroot);
my $GS = "$docroot/lazysite/auth/groups-settings.json";
my $GF = "$docroot/lazysite/auth/groups";

sub put { my ( $p, $c ) = @_; open my $fh, '>:raw', $p or die "$p: $!"; print {$fh} $c; close $fh; return }
sub put_at { my ( $p, $c, $t ) = @_; put( $p, $c ); Time::HiRes::utime( $t, $t, $p ) or die "utime: $!"; return }

# The store: `direct` holds manage_content itself; `site-admins` holds nothing and reaches
# `ch-ui`'s capabilities because the groups file names it a member of ch-ui; `nodir` holds
# manage_nav without `directory_grants` (a proxy-named group does not grant it); `extra`
# is nested two levels, so a copy that is only one level deep is caught.
sub store {
    my ($content) = @_;
    return '{"direct":{"manage_content":' . $content . ',"directory_grants":1,"label":"D","extra":{"list":[1,2],"deep":{"k":"v"}}},'
        . '"ch-ui":{"ui":1,"manage_config":1,"directory_grants":1},'
        . '"site-admins":{"directory_grants":1},'
        . '"nodir":{"manage_nav":1},'
        . '"empty":{}}';
}
my $NESTED = "ch-ui: site-admins\nsite-admins: carol\n";

put( "$docroot/who.md", "---\ntitle: Who\nnocache: true\n---\nHello visitor.\n" );
{
    open my $cf, '>>', "$docroot/lazysite/lazysite.conf" or die $!;
    print {$cf} "server_timing: on\n";
    close $cf;
}

delete @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS LAZYSITE_AUTH_TRUSTED)};
local $ENV{DOCUMENT_ROOT}  = $docroot;
local $ENV{REQUEST_METHOD} = 'GET';
local $ENV{QUERY_STRING}   = '';
local $ENV{REMOTE_ADDR}    = '127.0.0.1';
local $ENV{REDIRECT_URL}   = '/__load__';

sub capture {
    my ($code) = @_;
    my $out = "$docroot/out.$$";
    open my $so, '>&', \*STDOUT    or die;
    open my $se, '>&', \*STDERR    or die;
    open STDOUT, '>',  $out        or die;
    open STDERR, '>',  '/dev/null' or die;
    $code->();
    open STDOUT, '>&', $so or die;
    open STDERR, '>&', $se or die;
    open my $fh, '<', $out or die;
    local $/;
    return scalar(<$fh>) // '';
}

# What a call wrote to STDERR (the log lines), and what it returned.
sub logged {
    my ($code) = @_;
    my $err = "$docroot/err.$$";
    open my $se, '>&', \*STDERR or die;
    open STDERR, '>', $err or die;
    my @r = $code->();
    open STDERR, '>&', $se or die;
    open my $fh, '<', $err or die;
    local $/;
    my $log = scalar(<$fh>) // '';
    close $fh;
    return ( $log, @r );
}

# Written before the processor loads and aged past the quarter second a stamp is not held
# for, so the first request below is held however loaded the host is.
put( $GS, store(1) );
put( $GF, $NESTED );
Time::HiRes::sleep(0.4);

capture( sub { do "$root/lazysite-processor.pl"; die $@ if $@ } );
sub request { my ( $uri, %h ) = @_; local @ENV{ keys %h } = values %h; local $ENV{REDIRECT_URL} = $uri; capture( sub { main::handle_one_request() } ) }
sub alice { return request( $_[0], HTTP_X_REMOTE_USER => 'alice', HTTP_X_REMOTE_GROUPS => 'site-admins' ) }

my $DECODES = 0;
my $CAP_ASKS = 0;
{
    no warnings 'redefine';
    my $real = \&JSON::PP::decode_json;
    *JSON::PP::decode_json = sub { $DECODES++ if defined $_[0] && $_[0] =~ /"direct"|"empty"/; return $real->(@_) };
    my $cap = \&main::_groups_grant_cap;
    *main::_groups_grant_cap = sub { $CAP_ASKS++; return $cap->(@_) };
}
sub decodes { return $DECODES }
sub reads   { return scalar @GROUPS_READS }
sub settle  { Time::HiRes::sleep(0.35); return }

sub cap    { return main::_groups_grant_cap(@_) }
sub forget { main::_conf_forget(); return }

# The directory the direct calls use is the one the last request set.
alice('/who');
no warnings 'once';
is( $main::LAZYSITE_DIR, "$docroot/lazysite", 'the worker knows the site (direct calls below use its own paths)' );

# --- 1. one decode and one parse for the request, none for the next ----------------------

subtest 'a signed-in request that renders the manager caps decodes once; the next not at all' => sub {
    forget();
    my ( $d0, $r0, $a0 ) = ( decodes(), reads(), $CAP_ASKS );
    like( alice('/who'), qr/Hello visitor/, 'the first signed-in request is served' );
    my ( $d1, $r1, $a1 ) = ( decodes() - $d0, reads() - $r0, $CAP_ASKS - $a0 );
    cmp_ok( $a1, '>=', 14, "it asked the capability question $a1 times (the manager caps loop ran)" );
    # The positive control: on a cold worker the counters see EXACTLY one decode and one read,
    # so a counter that no longer counts (the wrapper or the hook not reached) fails here.
    is( $d1, 1, 'and decoded the store exactly once on the cold worker (51 before)' );
    is( $r1, 1, 'and read auth/groups exactly once on the cold worker (18 before)' );
    my ( $d2, $r2, $a2 ) = ( decodes(), reads(), $CAP_ASKS );
    like( alice('/who'), qr/Hello visitor/, 'a second one is served' );
    cmp_ok( $CAP_ASKS - $a2, '>=', 14, 'it asked the capability question again' );
    is( decodes(), $d2, '... and decoded the store 0 times' );
    is( reads(),   $r2, '... and read auth/groups 0 times' );
    my $p = $main::GROUP_PARSES;
    alice('/who') for 1 .. 10;
    is( $main::GROUP_PARSES, $p, 'ten more signed-in requests parse the groups file 0 times' );
};

# --- 2. the answers are right --------------------------------------------------------------

subtest 'the answers: direct, nested, none, and a proxy identity with and without directory_grants' => sub {
    forget();
    is( cap( 'manage_content', 'direct' ),      1, 'a group that holds the capability directly: granted' );
    is( cap( 'manage_config',  'site-admins' ), 1, 'a member of a group nested in ch-ui holds ch-ui\'s capability: granted' );
    is( cap( 'manage_config',  'empty' ),       0, 'a group with none: not granted' );
    is( cap( 'manage_content', 'nobody' ),      0, 'a group the store does not know: not granted' );
    is( cap( 'manage_content' ),                0, 'no groups: not granted' );
    is_deeply( [ sort( main::_group_closure('site-admins') ) ], [ 'ch-ui', 'site-admins' ], 'the closure of site-admins reaches ch-ui' );

    {
        local @ENV{qw(HTTP_X_REMOTE_USER HTTP_X_REMOTE_GROUPS)} = ( 'alice', 'nodir,direct' );
        is( main::_request_identity()->{source}, 'proxy', 'the identity is a trusted proxy\'s' );
        is_deeply( [ main::_cap_groups( 'nodir', 'direct' ) ], ['direct'], 'a proxy-named group without directory_grants grants nothing; the marked one does' );
        is( cap( 'manage_nav', main::_cap_groups('nodir') ), 0, 'the unmarked group does not grant manage_nav through the proxy' );
        is( cap( 'manage_content', main::_cap_groups('direct') ), 1, 'the marked group grants manage_content through the proxy' );
    }
    is( cap( 'manage_nav', 'nodir' ), 1, 'the same group, handed whole (an account\'s own), grants manage_nav' );
    is( main::_site_grants_manager(), 1, 'a store where a group holds ui: the site is secured' );
    is_deeply( main::_group_settings()->{direct}{extra}, { list => [ 1, 2 ], deep => { k => 'v' } }, 'the settings come back whole, nested values too' );
};

# --- 3. the store rewritten is seen by the next request ------------------------------------

subtest 'a store or groups file rewritten is seen, at the same size and at another' => sub {
    my $base = int( Time::HiRes::time() ) - 100 + 0.1;
    forget();
    put_at( $GS, store(1), $base );
    settle();
    is( cap( 'manage_content', 'direct' ), 1, 'the store as written: granted' );
    my $d = decodes();
    cap( 'manage_content', 'direct' ) for 1 .. 3;
    is( decodes(), $d, 'and held: three more asks decode nothing' );

    put_at( $GS, store(0), $base );    # one byte changed: the size and the mtime are the same
    is( length store(0), length store(1), 'the rewrite is the same size' );
    is( cap( 'manage_content', 'direct' ), 0, 'held, then rewritten at the same size and mtime: the very next ask sees the capability gone' );

    # The racy window: both writes inside the quarter second, so only the stamp can tell.
    put_at( $GS, store(1), $base );
    is( cap( 'manage_content', 'direct' ), 1, 'racy window: written back, seen' );
    put_at( $GS, store(0), $base );
    is( cap( 'manage_content', 'direct' ), 0, 'racy window: rewritten again at the same size, seen' );

    settle();
    cap( 'manage_content', 'direct' );
    my $gone = store(1);
    $gone =~ s/"manage_content":1,//;
    cmp_ok( length $gone, '<', length store(1), 'a different size: the capability key removed' );
    put( $GS, $gone );
    is( cap( 'manage_content', 'direct' ), 0, 'a smaller store: seen' );
    put( $GS, store(1) . ' ' );
    is( cap( 'manage_content', 'direct' ), 1, 'a larger store: seen' );

    # The groups file, the same two ways.
    put_at( $GF, $NESTED, $base );
    settle();
    is( cap( 'manage_config', 'site-admins' ), 1, 'the nesting as written: granted' );
    my $p = $main::GROUP_PARSES;
    cap( 'manage_config', 'site-admins' ) for 1 .. 3;
    is( $main::GROUP_PARSES, $p, 'and held: three more asks parse nothing' );
    ( my $same = $NESTED ) =~ s/ch-ui: site-admins/ch-ui: site-adminx/;
    put_at( $GF, $same, $base );
    is( cap( 'manage_config', 'site-admins' ), 0, 'the nesting broken at the same size and mtime: seen' );
    put( $GF, $NESTED . "other: carol\n" );
    is( cap( 'manage_config', 'site-admins' ), 1, 'the nesting back, a longer file: seen' );
    put_at( $GF, $NESTED, $base );
    settle();
};

# --- 4. a store that cannot be used: each caller answers as before ---------------------

subtest 'an undecodable, a non-object, an unreadable and an absent store: the answers are as before' => sub {
    put( $GS, store(1) );
    settle();
    is( cap( 'manage_content', 'direct' ), 1, 'the store is good' );

    for my $bad ( [ 'undecodable', '{"direct":{"manage_content":1' ], [ 'non-object', '["direct"]' ], [ 'null', 'null' ] ) {
        my ( $name, $text ) = @$bad;
        put( $GS, $text );
        settle();
        for my $round ( 1, 2 ) {
            my ( $log, $r ) = logged( sub { cap( 'manage_content', 'direct' ) } );
            is( $r, undef, "$name, ask $round: _groups_grant_cap cannot tell (undef)" );
            ( $log, $r ) = logged( sub { main::_site_grants_manager() } );
            is( $r, 1, "$name, ask $round: _site_grants_manager says secured" );
            like( $log, qr/\[WARN\].*groups-settings\.json does not decode - treating the site as secured/, "$name, ask $round: and the WARN is logged again" );
            is_deeply( main::_group_settings(), {}, "$name, ask $round: _group_settings is {}" );
        }
        like( alice('/who'), qr/Status: 503/, "$name: a signed-in request is refused (the store fault)" );
    }

    put( $GS, store(1) );
    settle();
    is( cap( 'manage_content', 'direct' ), 1, 'the store repaired: granted again' );

  SKIP: {
        skip 'running as root: chmod 000 does not refuse the open', 11 if $> == 0;
    chmod 0000, $GS or die "chmod: $!";
    for my $round ( 1, 2 ) {
        my ( $log, $r ) = logged( sub { cap( 'manage_content', 'direct' ) } );
        is( $r, undef, "unreadable, ask $round: _groups_grant_cap cannot tell, not served from the hold" );
        ( $log, $r ) = logged( sub { main::_site_grants_manager() } );
        is( $r, 1, "unreadable, ask $round: _site_grants_manager says secured" );
        like( $log, qr/\[WARN\].*cannot read groups-settings\.json - treating the site as secured/, "unreadable, ask $round: and the WARN is logged" );
        is_deeply( main::_group_settings(), {}, "unreadable, ask $round: _group_settings is {}" );
    }
    chmod 0644, $GS or die "chmod: $!";
    settle();
    is( cap( 'manage_content', 'direct' ), 1, 'readable again: granted' );

    chmod 0000, $GF or die "chmod: $!";
    is_deeply( { main::_group_membership_map() }, {}, 'an unreadable groups file: an empty map, not the held one' );
    chmod 0644, $GF or die "chmod: $!";
    settle();
    is_deeply( { main::_group_membership_map() }, { 'ch-ui' => ['site-admins'], 'site-admins' => ['carol'] }, 'readable again: the map is back' );
    }

    unlink $GS or die "unlink: $!";
    my ( $log, $r ) = logged( sub { cap( 'manage_content', 'direct' ) } );
    is( $r, 0, 'absent: _groups_grant_cap says 0, a site with no groups' );
    ( $log, $r ) = logged( sub { main::_site_grants_manager() } );
    is( $r, 0, 'absent: _site_grants_manager says unsecured' );
    is( $log, '', 'absent: nothing logged' );
    is_deeply( main::_group_settings(), {}, 'absent: _group_settings is {}' );
    unlink $GF or die "unlink: $!";
    is_deeply( { main::_group_membership_map() }, {}, 'an absent groups file: an empty map' );
    put( $GS, store(1) );
    put( $GF, $NESTED );
    settle();
};

# --- 5. a caller that edits what it was handed changes nothing for the next ------------

subtest 'what a caller edits is its own copy' => sub {
    settle();
    cap( 'manage_content', 'direct' );    # held
    my $h = main::_conf_json_hash( "$docroot/lazysite/auth/groups-settings.json", ':raw' );
    is( ref $h, 'HASH', 'the helper hands out a hash' );
    delete $h->{direct}{manage_content};
    $h->{direct}{extra}{list}[0] = 99;
    $h->{direct}{extra}{deep}{k} = 'edited';
    push @{ $h->{direct}{extra}{list} }, 3;
    $h->{added} = 1;
    delete $h->{'ch-ui'};
    my $again = main::_conf_json_hash( "$docroot/lazysite/auth/groups-settings.json", ':raw' );
    is_deeply(
        $again->{direct}{extra},
        { list => [ 1, 2 ], deep => { k => 'v' } },
        'the next copy has the nested values the file has'
    );
    is( $again->{direct}{manage_content}, 1, 'and the capability' );
    ok( !exists $again->{added}, 'and no key the first caller added' );
    ok( exists $again->{'ch-ui'}, 'and the group the first caller deleted' );
    isnt( $h->{direct}, $again->{direct}, 'the copies share no inner hash' );
    isnt( $h->{direct}{extra}{list}, $again->{direct}{extra}{list}, 'nor the inner arrays' );

    my $s = main::_group_settings();
    $s->{direct}{manage_content} = 0;
    $s->{direct}{extra}{deep}{k} = 'edited';
    is( cap( 'manage_content', 'direct' ), 1, '_group_settings edited: the next _groups_grant_cap still grants' );
    is( main::_group_settings()->{direct}{extra}{deep}{k}, 'v', '... and the next _group_settings has the file\'s value' );

    my %m = main::_group_membership_map();
    push @{ $m{'ch-ui'} }, 'intruder';
    $m{'ch-ui'}[0] = 'changed';
    delete $m{'site-admins'};
    $m{new} = ['x'];
    is_deeply(
        { main::_group_membership_map() },
        { 'ch-ui' => ['site-admins'], 'site-admins' => ['carol'] },
        'the membership map edited: the next one is the file\'s'
    );
    is( cap( 'manage_config', 'site-admins' ), 1, '... and the nesting still resolves' );

    my $mm = main::_conf_group_map( "$docroot/lazysite/auth/groups", ':utf8' );
    $mm->{'ch-ui'}[0] = 'changed';
    is( main::_conf_group_map( "$docroot/lazysite/auth/groups", ':utf8' )->{'ch-ui'}[0], 'site-admins', 'the helper\'s map: the same' );

    is( main::_conf_json_hash( "$docroot/lazysite/auth/nothing.json", ':raw' ), undef, 'a file that is not there: undef, for the caller\'s own open' );
    put( "$docroot/lazysite/auth/array.json", '[1]' );
    is( main::_conf_json_hash( "$docroot/lazysite/auth/array.json", ':raw' ), '', 'a file that is not an object: defined and false' );
};

# --- 6. the racy rule, at its seam -----------------------------------------------------------

subtest 'a held copy is racy until its stamp is old enough to tell two writes apart' => sub {
    my $now = 1_800_000_000.5;
    ok( main::_conf_racy( 1_800_000_000, 1_800_000_001, 1 ),  'a whole-second stamp 1 s old: racy (a coarse filesystem)' );
    ok( !main::_conf_racy( 1_800_000_000, 1_800_000_003, 1 ), 'a whole-second stamp 3 s old: not racy' );
    ok( !main::_conf_racy( 1_800_000_000.2, 1_800_000_000.5, 1 ), 'a fractional stamp 0.3 s old: not racy' );
    ok( main::_conf_racy( 1_800_000_000.4, 1_800_000_000.5, 1 ), 'a fractional stamp 0.1 s old: racy' );
    ok( main::_conf_racy( $now + 5, $now, 1 ), 'a stamp in the future: racy' );
    ok( main::_conf_racy( $now - 1.5, $now, 0 ),      'no HiRes, 1.5 s old: racy' );
    ok( !main::_conf_racy( $now - 2.5, $now, 0 ),     'no HiRes, 2.5 s old: not racy' );
};

done_testing();

#!/usr/bin/perl
# SM1622: a pooled worker does not decode groups-settings.json on every request.
#
# The store-fault gate (gates.pm, _group_store_fault) asked of every request, signed
# in or not, whether groups-settings.json decodes as an object, and answered by reading
# the file and decoding it with the pure-Perl JSON::PP each time: 9.6 ms of the 10.8 ms
# `config` phase of a pooled anonymous cache hit. The worker now holds the verdict under
# the file's identity (lazysite-processor.pl, _conf_json_kind, on the same snapshot as
# the held lazysite.conf: device, inode, size, mtime, ctime; a file stamped in the last
# quarter second is not held).
#
# Every request here goes through handle_one_request(), as the accept loop runs it, in
# one process: one worker. WHAT IS COUNTED is calls of JSON::PP::decode_json on the store's
# text (counted by a wrapper installed after the processor loads, so a decode made anywhere
# on the path is seen, not only one made through the hold). A hold that serves a stale
# verdict fails the value assertions (the 503s); no hold fails the counts.
use strict;
use warnings;
use Test::More;
use FindBin;
use Time::HiRes ();
use lib "$FindBin::Bin/../lib";
use TestHelper qw(setup_auth_site site_tempdir repo_root);

my $root    = repo_root();
my $docroot = site_tempdir();
setup_auth_site($docroot);
my $GS = "$docroot/lazysite/auth/groups-settings.json";

sub put { my ( $p, $c ) = @_; open my $fh, '>:raw', $p or die "$p: $!"; print {$fh} $c; close $fh; return }

put( "$docroot/who.md", "---\ntitle: Who\n---\nHello visitor.\n" );

# server_timing on, so the response carries the phases the worker spent (item 3 below).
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

# Written before the processor loads, and aged past the quarter second a stamp is not held
# for, so the first request below is held however loaded the host is.
put( $GS, '{"members":{"ui":0}}' );
Time::HiRes::sleep(0.35);

capture( sub { do "$root/lazysite-processor.pl"; die $@ if $@ } );
sub request { my ( $uri, %h ) = @_; local @ENV{ keys %h } = values %h; local $ENV{REDIRECT_URL} = $uri; capture( sub { main::handle_one_request() } ) }
sub anon  { return request( $_[0] ) }
sub alice { return request( $_[0], HTTP_X_REMOTE_USER => 'alice', HTTP_X_REMOTE_GROUPS => 'members' ) }
# Counted at the decoder itself: every call whose text is a store this test writes (they all
# carry "members" or "replaced"), wherever on the render path it is made.
my $DECODES = 0;
{
    no warnings 'redefine';
    my $real = \&JSON::PP::decode_json;
    *JSON::PP::decode_json = sub { $DECODES++ if defined $_[0] && $_[0] =~ /"members"|replaced/; return $real->(@_) };
}
sub decodes { return $DECODES }
sub settle { Time::HiRes::sleep(0.35); return }

# --- 1. an unchanged store is decoded once across N requests ----------------------------

subtest 'an unchanged group store is decoded once across N requests in one worker' => sub {
    my $before = decodes();
    like( anon('/who'), qr/Hello visitor/, 'the first request serves the page' );
    my $took = decodes() - $before;
    ok( $took <= 1, "and decoded the store $took time(s): at most once" );
    my $at = decodes();
    my @bad;
    for ( 1 .. 25 ) { push @bad, 1 unless anon('/who') =~ /Hello visitor/ }
    is( scalar @bad, 0, '25 anonymous requests are all served' );
    is( decodes(), $at, '... and none of them decoded the store again (were one decode each before)' );
};

# --- 2. a changed store is seen on the next request ------------------------------------

subtest 'a store that stops being an object is seen on the next request, at the same size too' => sub {
    my $good = '{"members":{"ui":0}}';
    my $bad  = '["members",{"ui":0}]';    # the same length: only the key can tell them apart
    is( length $bad, length $good, 'the broken store is the same size as the good one' );
    my $base = int( Time::HiRes::time() ) - 100 + 0.1;
    put( $GS, $good );
    Time::HiRes::utime( $base, $base, $GS ) or die "utime: $!";
    like( alice('/who'), qr/Status: 200/, 'the good store: the signed-in request is served' );
    settle();
    anon('/who');
    my $held = decodes();
    anon('/who');
    is( decodes(), $held, 'and it is held: the next request decodes nothing' );

    put( $GS, $bad );
    Time::HiRes::utime( $base, $base, $GS ) or die "utime: $!";
    my $out = alice('/who');
    like( $out, qr/Status: 503/, 'the very next signed-in request is refused: the edit is seen' );
    like( $out, qr/fault on the host/, 'with the one refusal' );
    like( anon('/who'), qr/Hello visitor/, 'an anonymous request holds no group and is served' );
    settle();
    anon('/who');
    $held = decodes();
    like( alice('/who'), qr/Status: 503/, 'the broken store is held as broken: still refused' );
    anon('/who') for 1 .. 3;
    is( decodes(), $held, '... without decoding it again' );

    put( $GS, '{"members":{"ui":0}' );    # truncated
    settle();
    like( alice('/who'), qr/Status: 503/, 'a truncated store is refused' );

    put( $GS, $good );
    settle();
    like( alice('/who'), qr/Status: 200/, 'the store repaired: served again' );
};

# --- 3. a store replaced by rename, removed, or unreadable --------------------------------

subtest 'a store replaced, removed or made unreadable is seen' => sub {
    put( "$GS.new", '["replaced"]' );
    rename "$GS.new", $GS or die "rename: $!";
    like( alice('/who'), qr/Status: 503/, 'a store replaced by rename (a new inode) is seen' );

    # The inode case: a same-size replacement renamed over the store, both given the same old
    # mtime and settled. The valid object becomes the same-length non-object. (The ctime of
    # a renamed-in file is its own, so this does not isolate the inode; 838 pins the key.)
    {
        my $good = '{"members":{"ui":0}}';
        my $bad  = '["members",{"ui":0}]';
        my $old  = int( Time::HiRes::time() ) - 200 + 0.1;
        put( $GS, $good );
        Time::HiRes::utime( $old, $old, $GS ) or die "utime: $!";
        settle();
        like( alice('/who'), qr/Status: 200/, 'the same-size case: the object is served' );
        my ( undef, $ino ) = stat $GS;
        put( "$GS.new", $bad );
        Time::HiRes::utime( $old, $old, "$GS.new" ) or die "utime: $!";
        rename "$GS.new", $GS or die "rename: $!";
        settle();
        isnt( ( stat $GS )[1], $ino, 'the replacement has another inode' );
        is( ( stat $GS )[7], length $good, 'at the same size' );
        like( alice('/who'), qr/Status: 503/, 'the same-size, same-mtime replacement by rename is seen' );
    }

    unlink $GS or die "unlink: $!";
    like( alice('/who'), qr/Status: 200/, 'a removed store is a site with no groups: no fault' );
    my $at = decodes();
    anon('/who') for 1 .. 5;
    is( decodes(), $at, 'and an absent store costs no decode' );

    put( $GS, '{"members":{"ui":0}}' );
    settle();
    like( alice('/who'), qr/Status: 200/, 'a store that comes back is served' );
    ok( $> != 0, 'the test is not running as root' );
    chmod 0000, $GS or die "chmod: $!";
    like( alice('/who'), qr/Status: 503/, 'a store made unreadable (ctime moved) is refused, not served from the hold' );
    chmod 0644, $GS or die "chmod: $!";
    settle();
    like( alice('/who'), qr/Status: 200/, 'and served again once it can be read' );
};

# --- 4. the phase is timed -------------------------------------------------------------

subtest 'the page hit reports its config phase, and the hold keeps it small' => sub {
    settle();
    anon('/who') for 1 .. 3;    # the worker is warm
    my $r = anon('/who');
    my ($st) = $r =~ /^Server-Timing:\s*(.*?)\r?$/m;
    ok( defined $st, 'the response carries Server-Timing' ) or return;
    my ($cfg) = $st =~ /(?:\A|,\s*)config;dur=([\d.]+)/;
    ok( defined $cfg, "and names the config phase ($st)" ) or return;
    my $at = decodes();
    my @cfg;
    for ( 1 .. 5 ) {
        my ($c) = anon('/who') =~ /config;dur=([\d.]+)/;
        push @cfg, $c // 1e9;
    }
    is( decodes(), $at, 'the five warm hits decoded nothing, whatever the clock says' );
    @cfg = sort { $a <=> $b } @cfg;
    # The bound is generous (a loaded host): the decode of a real store was ~10 ms of it, and
    # this store is a few bytes. A bound is no proof of the hold; the count above is.
    ok( $cfg[2] < 200, "the median config phase is $cfg[2] ms, in the hundreds of ms at most" );
};

done_testing();

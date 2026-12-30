#!/usr/bin/perl
# SM1681 (fourth pass): a rule key in the store is the UTF-8 bytes of a name (the file
# system's own spelling). A door that holds a path as CHARACTERS (MCP's JSON, the control
# API's JSON body) and asks a lookup function with it asked for a key the store does not
# hold, so the rule did not apply and an excluded caller was let through. Every lookup and
# every rule write goes through `_acl_norm`, which now returns the canonical key, so a
# character string, its bytes, a doubled slash and a dot segment all name the same rule.
use strict;
use warnings;
use utf8;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(encode_json);
use Encode     qw(encode);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper          qw(site_tempdir);
use Lazysite::Auth::Acl qw(load_acls save_acls _acl_norm _acl_allows _acl_denied gating_for);

my %NAME = (
    composed   => "caf\x{e9}",
    decomposed => "cafe\x{301}",
    cjk        => "\x{6587}\x{66f8}",
    emoji      => "smile\x{1F600}",
    combining  => "a\x{323}\x{308}b",
);
my $d = site_tempdir();
make_path("$d/lazysite/auth");
$Lazysite::Auth::Acl::DOCROOT     = $d;
$Lazysite::Auth::Acl::auth_user   = 'bob';
$Lazysite::Auth::Acl::token_auth  = 1;
@Lazysite::Auth::Acl::user_groups = ();

sub store {
    my ($name) = @_;
    open my $fh, '>:raw', "$d/lazysite/auth/acls.json" or die $!;
    print {$fh} encode_json( { "pub/$name.txt" => { owner => 'ann', read => ['ann'], write => ['ann'] } } );
    close $fh;
    Lazysite::Auth::Acl::_acls_cache_clear();
    return;
}

for my $label ( sort keys %NAME ) {
    my $name = $NAME{$label};
    utf8::upgrade($name); # as JSON decodes it: a character string, flagged even when it is Latin-1
    my $bytes     = encode( 'UTF-8', $name );
    my @spellings = (
        [ 'as characters'        => "pub/$name.txt" ],
        [ 'as bytes'             => "pub/$bytes.txt" ],
        [ 'with a leading slash' => "/pub/$name.txt" ],
        [ 'with a doubled slash' => "pub//$name.txt" ],
        [ 'with a dot segment'   => "pub/./$name.txt" ],
    );
    subtest "$label: each spelling asks for the one key" => sub {
        store($name);
        for my $sp (@spellings) {
            my ( $how, $path ) = @$sp;
            is( _acl_norm($path) =~ s{^/}{}r, "pub/$bytes.txt", "_acl_norm $how" );
            ok( !_acl_allows( $path, 'read', 'bob' ), "$how: the excluded account is not allowed to read" );
            ok( !_acl_allows( $path, 'write', 'bob' ), "$how: nor to write" );
            ok( _acl_allows( $path, 'read', 'ann' ),   "$how: the owner is allowed" );
            ok( _acl_denied( $path, 'read', 'bob' ), "$how: _acl_denied refuses the excluded account" );
            ok( !_acl_denied( $path, 'read', 'ann' ), "$how: and not the owner" );
            is( gating_for( $d, $path ), 'gated', "$how: the path is gated" );
        }
    };

    subtest "$label: a write asks for the same key" => sub {
        store($name);
        ok( save_acls( { %{ load_acls() }, 'other.txt' => { owner => 'ann' } } ), 'the store is written again' );
        is_deeply( [ sort grep { /pub/ } keys %{ load_acls() } ], ["pub/$bytes.txt"], 'one key, the UTF-8 bytes' );
        my $r = Lazysite::Auth::Acl::rekey_path( "pub/$name.txt", "pub/moved-$label.txt" );
        ok( $r, 'a rule is carried by a name sent as characters' );
        my $m = load_acls();
        ok( exists $m->{"pub/moved-$label.txt"} && !exists $m->{"pub/$bytes.txt"}, 'it moved' ) or diag( join ',', keys %$m );
        store($name);
        ok( Lazysite::Auth::Acl::forget_path("pub/$name.txt"), 'a rule is removed by a name sent as characters' );
        ok( !exists load_acls()->{"pub/$bytes.txt"}, 'and it is gone' );
    };
}

done_testing;

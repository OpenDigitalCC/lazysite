#!/usr/bin/perl
# SM1680 (sixth pass): a section rule is a PREFIX key, one that ends in a slash
# (`upcoming/`, `private/`), and it gates every page beneath the folder. The canonical key
# function made the key from its segments and dropped the trailing slash, so on the first
# version of the branch `protected-sections` found no section, a stored prefix key was
# merged into (or rewritten as) the file key of the same stem, and a lookup asked for
# `upcoming` where the store held `upcoming/`. A prefix key now keeps its slash through
# every canonical function, in Auth::Acl and in the processor's copy, on lookup, write,
# merge and rewrite.
use strict;
use warnings;
use utf8;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(decode_json encode_json);
use Encode     qw(encode);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper          qw(site_tempdir repo_root);
use Lazysite::Auth::Acl qw(load_acls save_acls _acl_norm _acl_allows _acl_denied gating_for);

# The processor's own copy: a `package main` file, loaded as the render path loads it.
require( repo_root() . '/lazysite-processor/acl.pm' );

my $cafe = "caf\x{e9}";
utf8::upgrade($cafe);
my $cafe_b = encode( 'UTF-8', $cafe );

my @CASES = (
    [ 'upcoming/'     => 'upcoming/' ],
    [ 'upcoming//'    => 'upcoming/' ],
    [ './upcoming/'   => 'upcoming/' ],
    [ '/upcoming/'    => 'upcoming/' ],
    [ 'a//b/./c/'     => 'a/b/c/' ],
    [ 'upcoming'      => 'upcoming' ],
    [ 'upcoming/x.md' => 'upcoming/x.md' ],
    [ '/'             => '/' ],
    [ "$cafe/"        => "$cafe_b/" ],
    [ "$cafe_b/"      => "$cafe_b/" ],
);

subtest 'canonical_acl_key and the processor copy keep a trailing slash' => sub {
    for my $c (@CASES) {
        my ( $in, $want ) = @$c;
        my $name = $in =~ s/[^\x20-\x7e]/?/gr;
        my $got = Lazysite::Auth::Acl::canonical_acl_key($in);
        is( $got, $want, "canonical_acl_key('$name')" );
        is( main::_canon_acl_key($in), $want, "processor _canon_acl_key('$name')" );
    }
};

subtest 'canonical_acl_map keeps a prefix and a file of the same stem apart' => sub {
    my $m = {
        'upcoming/'  => { owner => 'ann', draft => JSON::PP::true },
        'upcoming'   => { owner => 'ann', read  => ['ann'] },
        'upcoming//' => { owner => 'ann', draft => JSON::PP::true },
        'private/'   => { owner => 'ann', read  => ['ann'] },
    };
    for my $pair ( [ 'module', \&Lazysite::Auth::Acl::canonical_acl_map ], [ 'processor', \&main::_canon_acl_map ] ) {
        my ( $how, $fn ) = @$pair;
        my ($out) = $fn->($m);
        is_deeply( [ sort keys %$out ], [ 'private/', 'upcoming', 'upcoming/' ], "$how: three keys, slashes kept" );
        ok( $out->{'upcoming/'}{draft}, "$how: the prefix rule is the draft rule" );
        ok( !$out->{'upcoming'}{conflict} && !$out->{'upcoming/'}{conflict}, "$how: no conflict was made of two different keys" );
    }
};

my $d = site_tempdir();
make_path("$d/lazysite/auth");
$Lazysite::Auth::Acl::DOCROOT     = $d;
$Lazysite::Auth::Acl::auth_user   = 'bob';
$Lazysite::Auth::Acl::token_auth  = 1;
@Lazysite::Auth::Acl::user_groups = ();

sub put_store {
    my ($map) = @_;
    open my $fh, '>:raw', "$d/lazysite/auth/acls.json" or die $!;
    print {$fh} encode_json($map);
    close $fh;
    Lazysite::Auth::Acl::_acls_cache_clear();
    return;
}

sub keys_on_disk {
    open my $fh, '<:raw', "$d/lazysite/auth/acls.json" or die $!;
    local $/;
    my $t = <$fh>;
    close $fh;
    return [ sort keys %{ decode_json($t) } ];
}

my %PREFIX = (
    'upcoming/' => { owner => 'ann', read => ['ann'], write => ['ann'], draft => JSON::PP::true },
    'private/'  => { owner => 'ann', read => ['ann'], write => ['ann'] },
);

subtest 'a lookup under a prefix key, whatever the spelling of the page path' => sub {
    put_store( {%PREFIX} );
    for my $p ( 'upcoming/x.md', '/upcoming/x.md', 'upcoming//x.md', './upcoming/x.md', 'upcoming/deep/two.md',
        'private/y.md', '/private//y.md' )
    {
        ok( !_acl_allows( $p, 'read', 'bob' ), "bob is refused '$p'" );
        ok( _acl_denied( $p, 'read', 'bob' ), "_acl_denied names the refusal for '$p'" );
    }
    ok( _acl_allows( 'upcoming/x.md', 'read', 'ann' ), 'the owner is let in' );
    ok( _acl_allows( 'other/z.md',    'read', 'bob' ), 'a path outside both sections is open' );
    is( gating_for( $d, 'upcoming/x.md' ), 'gated', 'gating_for finds the prefix rule for a page beneath it' );
};

subtest 'the store written again keeps the prefix keys byte for byte' => sub {
    put_store( {%PREFIX} );
    my $map = load_acls();
    is_deeply( [ sort keys %$map ], [ 'private/', 'upcoming/' ], 'load_acls reads both prefix keys with their slash' );
    $map->{'pub/other.txt'} = { owner => 'ann', read => ['ann'] };
    ok( save_acls($map), 'save_acls writes' );
    is_deeply( keys_on_disk(), [ 'private/', 'pub/other.txt', 'upcoming/' ], 'acls.json holds the keys as they were' );
    my $text = decode_json( Lazysite::Auth::Acl::_acl_map_as_text($map) );
    ok( exists $text->{'upcoming/'} && exists $text->{'private/'}, '_acl_map_as_text writes the prefix keys' );
    ok( !exists $text->{'upcoming'}, 'and no key without the slash' );
};

subtest 'a non-ASCII prefix' => sub {
    put_store( { "$cafe/" => { owner => 'ann', read => ['ann'] } } );
    ok( !_acl_allows( "$cafe/x.md",   'read', 'bob' ), 'bob is refused a page beneath it, named as characters' );
    ok( !_acl_allows( "$cafe_b/x.md", 'read', 'bob' ), 'and named as bytes' );
    my $map = load_acls();
    $map->{'pub/other.txt'} = { owner => 'ann' };
    save_acls($map);
    is_deeply( keys_on_disk(), [ "$cafe/", 'pub/other.txt' ], 'the stored key keeps its slash' );
};

subtest 'a prefix and a file of the same stem survive a write as two keys' => sub {
    put_store( { 'upcoming/' => { owner => 'ann', draft => JSON::PP::true }, 'upcoming' => { owner => 'ann', read => ['ann'] } } );
    my $map = load_acls();
    save_acls($map);
    is_deeply( keys_on_disk(), [ 'upcoming', 'upcoming/' ], 'both keys are written back' );
};

done_testing;

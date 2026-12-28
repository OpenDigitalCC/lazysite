#!/usr/bin/perl
# SM1674: Lazysite::Auth::OAuth::save_store wrote the store as characters while
# load_store reads UTF-8. A client name with a letter between U+0080 and U+00FF
# and none above (`café`) was written as one raw byte, the file no longer
# decoded, and the store then read as empty: every client and grant on the site
# gone after one registration. What is written must read back.
use strict;
use warnings;
use utf8;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir);

my $root;
BEGIN { $root = repo_root() }
use lib "$root/lib";
require Lazysite::Auth::OAuth;

my $d = site_tempdir();
make_path("$d/lazysite/auth");
{
    no warnings 'once';
    $Lazysite::Auth::OAuth::LAZYSITE_DIR = "$d/lazysite";
}
my $store = "$d/lazysite/auth/oauth.json";

sub raw_store {
    open my $fh, '<:raw', $store or die "store: $!";
    local $/;
    my $r = <$fh>;
    close $fh;
    return $r;
}

# A client and a grant that exist before the name arrives.
my $first = Lazysite::Auth::OAuth::register_client( ['https://a.example/cb'], 'plain' );
my ( $access, $refresh ) = Lazysite::Auth::OAuth::issue_token('agent1');
is( Lazysite::Auth::OAuth::validate_token($access), 'agent1', 'the grant works before' );

my @name = (
    # Latin-1 only first: a wider character anywhere in the store makes Perl write
    # all of it as UTF-8, which would hide the fault for the names after it.
    [ 'a letter below U+0100'  => "caf\x{e9}" ],
    [ 'a name of Latin-1 only' => "\x{e9}\x{e8}\x{fc}" ],
    [ 'a letter above U+00FF'  => "\x{4e2d}\x{6587}" ],
    [ 'both in one name'       => "caf\x{e9} \x{4e2d}" ],
);
my %id;
for my $pair (@name) {
    my ( $what, $name ) = @$pair;
    $id{$what} = Lazysite::Auth::OAuth::register_client( ['https://b.example/cb'], $name );
    my $m = eval { JSON::PP::decode_json( raw_store() ) };
    ok( ref $m eq 'HASH', "$what: the store on disk is still UTF-8 JSON" ) or diag $@;
    is( Lazysite::Auth::OAuth::get_client( $id{$what} )->{client_name}, $name,
        "$what: the name reads back as the same characters" );
    ok( Lazysite::Auth::OAuth::get_client($first), "$what: the first client is still there" );
    is( Lazysite::Auth::OAuth::validate_token($access), 'agent1', "$what: the grant still works" );
}

# The grant can still be refreshed, and a further client registered.
my ($access2) = Lazysite::Auth::OAuth::refresh_access($refresh);
ok( defined $access2 && length $access2, 'the refresh token still gives a new access token' );
my $last = Lazysite::Auth::OAuth::register_client( ['https://c.example/cb'], 'after' );
ok( Lazysite::Auth::OAuth::get_client($last), 'a further client registers' );
is( scalar( keys %{ Lazysite::Auth::OAuth::load_store()->{clients} } ), 6, 'and all six clients are in the store' );

# The encoder is the one that pairs with the decoder.
{
    open my $fh, '<', "$root/lib/Lazysite/Auth/OAuth.pm" or die $!;
    my $src = do { local $/; <$fh> };
    close $fh;
    unlike( $src, qr/JSON::PP->new->canonical->encode\(/, 'save_store does not encode to characters' );
}

done_testing;

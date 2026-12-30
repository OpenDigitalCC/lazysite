#!/usr/bin/perl
# SM1681: `acl-set` on a path with a non-ASCII character (an e-acute, sent as %C3%A9) left
# acls.json in a state that does not decode as UTF-8, so every door then refused every
# path (ruling 206: a store that will not read is a fault, refused, never open). The store
# is read as UTF-8 characters and was written as Latin-1 bytes, so any key above 0x7f
# that had been through a read came out as one invalid byte; the request's own path is
# bytes, so the first write stored the wrong characters and the key never matched the file.
# A non-ASCII path now stores as the UTF-8 name, reads back as the same name on every
# door, and a write that would not decode is refused before it is made.
use strict;
use warnings;
use utf8;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(decode_json);
use MIME::Base64 qw(encode_base64);
use Encode       qw(encode);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper     qw(repo_root run_dav run_processor);
use ManagerSession qw(new_site);

my $root = repo_root();
my $s = new_site( root => $root, conf => "control_api_enabled: true\nwebdav_enabled: true\n" );
my $d   = $s->docroot;
my @ALL = qw(ui manage_content webdav api mcp);
sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>:raw', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<:raw', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }
sub dav {
    my ( $user, $method, $path, %o ) = @_;
    return run_dav( $d, $method, $path,
        HTTP_AUTHORIZATION => 'Basic ' . encode_base64( "$user:pw123456789-long-enough", '' ), %o );
}
for my $u (qw(ann bob)) {
    $s->add_user($u);
    $s->grant( $u, "g-$u", [qw(ui webdav manage_content api)], \@ALL );
}
my $name = "caf\x{e9}.txt";
my $disk = encode( 'UTF-8', $name );
spit( "$d/pub/$disk",     "ACCENT-SECRET\n" );
spit( "$d/pub/plain.txt", "PLAIN\n" );
my $store = "$d/lazysite/auth/acls.json";

sub set_rule {
    my ( $q, $who ) = @_;
    return $s->call( 'ann', 'acl-set', groups => 1, query => "action=acl-set&path=$q", body => { read => $who, write => $who } );
}

subtest 'the store stays decodable after rules on a non-ASCII path and on another' => sub {
    ok( set_rule( 'pub/caf%C3%A9.txt', 'ann' )->{ok}, 'acl-set on the accented path' );
    ok( set_rule( 'pub/plain.txt', 'ann' )->{ok}, 'a second rule rewrites the store' );
    my $raw = slurp($store);
    my $ok  = eval { decode_json($raw); 1 };
    ok( $ok, 'acls.json decodes as UTF-8' ) or diag($@);
    my $m = $ok ? decode_json($raw) : {};
    ok( exists $m->{"pub/$name"}, 'the key is the name as the file system holds it' ) or diag( join ',', keys %$m );
};

subtest 'the rule governs the file on every door' => sub {
    my $r = $s->call( 'bob', 'read', groups => 1, query => 'action=read&path=pub/caf%C3%A9.txt' );
    ok( !$r->{ok} && ( $r->{content} // '' ) !~ /ACCENT-SECRET/, 'the manager refuses the excluded account' ) or diag( explain $r );
    my $g = dav( 'bob', 'GET', "/pub/$disk" );
    ok( $g->{code} =~ /\A40[13]/ && $g->{body} !~ /ACCENT-SECRET/, 'WebDAV refuses the excluded account' ) or diag( explain $g );
    my $a = dav( 'ann', 'GET', "/pub/$disk" );
    like( $a->{body}, qr/ACCENT-SECRET/, 'and serves the account the rule names' );
    my $p = dav( 'bob', 'GET', '/pub/plain.txt' );
    ok( $p->{code} =~ /\A40[13]/, 'the other rule still holds' ) or diag( explain $p );
};

subtest 'acl-get and acl-remove find the rule by the same name' => sub {
    my $r = $s->call( 'ann', 'acl-get', groups => 1, query => 'action=acl-get&path=pub/caf%C3%A9.txt' );
    ok( $r->{ok} && $r->{acl} && ( $r->{acl}{owner} // '' ) eq 'ann', 'acl-get returns the rule' ) or diag( explain $r );
    my $x = $s->call( 'ann', 'acl-remove', groups => 1, query => 'action=acl-remove&path=pub/caf%C3%A9.txt', body => {} );
    ok( $x->{ok}, 'acl-remove answers ok' ) or diag( explain $x );
    my $raw = slurp($store);
    my $m   = eval { decode_json($raw) } || {};
    ok( !exists $m->{"pub/$name"}, 'and the key is gone' ) or diag( join ',', keys %$m );
    ok( eval { decode_json($raw); 1 }, 'the store still decodes' );
};

subtest 'a write that would not decode is refused before it is made' => sub {
    require Lazysite::Auth::Acl;
    $Lazysite::Auth::Acl::DOCROOT = $d;
    my $before = slurp($store);
    my $bad    = "pub/bad\xff.txt";    # bytes that are not UTF-8
    my $got = Lazysite::Auth::Acl::save_acls( { $bad => { owner => 'ann', read => ['ann'] } } );
    ok( !$got, 'save_acls refuses a key that is not text' );
    is( slurp($store), $before, 'and leaves the store as it was' );
    ok( eval { decode_json( slurp($store) ); 1 }, 'which still decodes' );
};

subtest 'an existing store that does not decode is still refused on every door' => sub {
    spit( $store, "{\"pub/caf\xe9.txt\":{\"owner\":\"ann\",\"read\":[\"ann\"]}}" );
    my $g = dav( 'ann', 'GET', '/pub/plain.txt' );
    ok( $g->{code} ne '200' && $g->{body} !~ /PLAIN/, 'WebDAV refuses (not open)' ) or diag( explain $g );
    my $r = $s->call( 'ann', 'read', groups => 1, query => 'action=read&path=pub/plain.txt' );
    ok( !$r->{ok}, 'the manager refuses' ) or diag( explain $r );
    my $w = set_rule( 'pub/plain.txt', 'ann' );
    ok( !$w->{ok}, 'acl-set refuses to write over it' ) or diag( explain $w );
};

subtest 'acl-set on a path that is not valid UTF-8 says so and writes nothing' => sub {
    spit( $store, '{}' );
    my $before = slurp($store);
    my $r      = set_rule( 'pub/bad%FF.txt', 'ann' );
    ok( !$r->{ok}, 'acl-set is refused' ) or diag( explain $r );
    like( $r->{error} // '', qr/not valid UTF-8/, 'and says the path is not valid UTF-8' ) or diag( explain $r );
    is( slurp($store), $before, 'the store is as it was' );
};

done_testing;

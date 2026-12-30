#!/usr/bin/perl
# SM1680: rules already stored under a key that is not the canonical spelling of its path
# (`pub//keyed.txt`, as the old manager wrote them) governed nothing: the excluded caller
# read the file through the manager and DAV and overwrote it by PUT (204), `acl-get`
# found no rule under either spelling, and `acl-remove pub//keyed.txt` answered ok and
# left the key. The store is read canonically: every key is made canonical in memory by
# the one function the doors use, so an old key governs its file again, the next write
# of the store writes canonical keys, and removal takes the rule under any spelling.
# Two stored keys that become one are merged by the more restrictive outcome; a pair
# with none refuses the path to every account.
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(decode_json encode_json);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper     qw(repo_root run_dav run_processor run_child);
use ManagerSession qw(new_site);

my $root = repo_root();
my $s    = new_site( root => $root, conf => "control_api_enabled: true\nwebdav_enabled: true\n" );
my $d    = $s->docroot;
my $T    = JSON::PP::true;
my @ALL  = qw(ui manage_content webdav api mcp);
sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }
sub acls { my $j = slurp("$d/lazysite/auth/acls.json"); return decode_json( $j || '{}' ) }
sub dav {
    my ( $user, $method, $path, %o ) = @_;
    return run_dav( $d, $method, $path,
        HTTP_AUTHORIZATION => 'Basic ' . encode_base64( "$user:pw123456789-long-enough", '' ), %o );
}
sub mread {
    my ( $user, $path ) = @_;
    return $s->call( $user, 'read', groups => 1, query => "action=read&path=$path" );
}
for my $u (qw(ann bob)) {
    $s->add_user($u);
    $s->grant( $u, "g-$u", [qw(ui webdav manage_content api)], \@ALL );
}
make_path("$d/pub");
spit( "$d/pub/keyed.txt", "KEYED-SECRET\n" );
spit( "$d/pub/pg.md",     "---\ntitle: Pg\n---\nPAGE-SECRET\n" );
for my $f (qw(c.txt m.txt dr.txt)) { spit( "$d/pub/$f", "BYTES-$f\n" ) }

sub store { spit( "$d/lazysite/auth/acls.json", encode_json( $_[0] ) ) }
my $orphans = {
    'pub//keyed.txt' => { owner => 'ann', read => ['ann'], write => ['ann'] },
    'pub/./pg.md'    => { owner => 'ann', read => ['ann'], write => ['ann'] },
};
store($orphans);

subtest 'an orphaned rule governs its file on every door' => sub {
    my $r = mread( 'bob', 'pub/keyed.txt' );
    ok( !$r->{ok} && ( $r->{content} // '' ) !~ /KEYED-SECRET/, 'the manager refuses the excluded reader' ) or diag( explain $r );
    ok( mread( 'ann', 'pub/keyed.txt' )->{ok}, 'and reads for the account the rule names' );
    my $g = dav( 'bob', 'GET', '/pub/keyed.txt' );
    isnt( $g->{code}, 200, 'DAV does not serve it to the excluded caller' );
    unlike( $g->{body}, qr/KEYED-SECRET/, 'no bytes' );
    my $w = dav( 'bob', 'PUT', '/pub/keyed.txt', body => "OVERWRITE\n" );
    is( $w->{code}, 403, 'DAV refuses the excluded caller\'s PUT (it answered 204)' ) or diag( $w->{raw} );
    is( slurp("$d/pub/keyed.txt"), "KEYED-SECRET\n", 'and the file is unchanged' );
    my $out = run_processor( $d, '/pub/pg', HTTP_X_REMOTE_USER => undef, HTTP_X_REMOTE_GROUPS => undef,
        LAZYSITE_AUTH_TRUSTED => undef, HTTP_COOKIE => undef );
    my ($st) = $out =~ /^Status:\s*(\d+)/m;
    isnt( $st // 200, 200, 'the engine does not serve the page to the public' );
    unlike( $out, qr/PAGE-SECRET/, 'no bytes' );
};

subtest 'acl-get finds the rule under either spelling' => sub {
    for my $p ( 'pub/keyed.txt', 'pub//keyed.txt' ) {
        my $g = $s->call( 'ann', 'acl-get', groups => 1, query => "action=acl-get&path=$p" );
        ok( $g->{ok} && $g->{acl} && ( $g->{acl}{owner} // '' ) eq 'ann', "acl-get $p" ) or diag( explain $g );
    }
};

subtest 'removal takes the rule under any stored spelling' => sub {
    my $x = $s->call( 'ann', 'acl-remove', groups => 1, query => 'action=acl-remove&path=pub//keyed.txt', body => {} );
    ok( $x->{ok} && $x->{removed}, 'acl-remove pub//keyed.txt reports it removed one' ) or diag( explain $x );
    ok( !grep( {/keyed/} keys %{ acls() } ), 'and no key for it is left in the store' ) or diag( join ',', keys %{ acls() } );
    is( dav( 'bob', 'PUT', '/pub/keyed.txt', body => "OPEN\n" )->{code}, 204, 'the path is open again, as removal means' );
};

subtest 'the next write of the store writes canonical keys' => sub {
    store($orphans);
    my $r = $s->call( 'ann', 'acl-set', groups => 1, query => 'action=acl-set&path=pub/other.txt',
        body => { read => 'ann', write => 'ann' } );
    ok( $r->{ok}, 'a rule set elsewhere' ) or diag( explain $r );
    my @keys = sort keys %{ acls() };
    ok( !grep( { m{//|/\./} } @keys ), 'the store holds no non-canonical key afterwards' ) or diag( "@keys" );
    ok( exists acls()->{'pub/pg.md'} && exists acls()->{'pub/keyed.txt'}, 'the old rules are kept under their canonical keys' ) or diag( "@keys" );
};

subtest 'two stored keys that become one are merged by the more restrictive outcome' => sub {
    store(
        {
            'pub/c.txt'  => { owner => 'o', read => ['ann'] },
            'pub//c.txt' => { owner => 'o', read => ['bob'] },
            'pub/m.txt'  => { owner => 'o', read => [ 'ann', 'bob' ] },
            'pub//m.txt' => { owner => 'o', read => ['bob'] },
            'pub/dr.txt'  => { owner => 'ann', read => [ 'ann', 'bob' ] },
            'pub//dr.txt' => { owner => 'ann', draft => $T },
        }
    );
    ok( !mread( 'ann', 'pub/c.txt' )->{ok} && !mread( 'bob', 'pub/c.txt' )->{ok},
        'no common reader: the path is refused to both accounts' );
    ok( !mread( 'ann', 'pub/m.txt' )->{ok}, 'the intersection of the read lists: ann is out' );
    ok( mread( 'bob', 'pub/m.txt' )->{ok}, 'and bob, in both, is in' );
    my $g = $s->call( 'ann', 'acl-get', groups => 1, query => 'action=acl-get&path=pub/dr.txt' );
    ok( $g->{ok} && $g->{acl} && $g->{acl}{draft}, 'draft on either key makes the path a draft' ) or diag( explain $g );
    is_deeply( [ sort @{ $g->{acl}{read} || [] } ], [ 'ann', 'bob' ], 'with the one read list that was given' );
};

subtest 'lazysite check names the stored keys that are not canonical' => sub {
    store(
        {
            'pub//keyed.txt' => { owner => 'ann', read => ['ann'] },
            'pub/c.txt'      => { owner => 'o',   read => ['ann'] },
            'pub//c.txt'     => { owner => 'o',   read => ['bob'] },
        }
    );
    my $res = run_child( [ $^X, "$root/tools/lazysite-check.pl", '--docroot', $d ] );
    my $txt = ( $res->{out} // '' ) . ( $res->{err} // '' );
    like( $txt, qr{not the canonical spelling of its path: 'pub//keyed\.txt' \(read as 'pub/keyed\.txt'\)}, 'a key read as another is named' ) or diag( substr( $txt, 0, 3000 ) );
    like( $txt, qr{one path \('pub/c\.txt'\) with rules that have no common outcome}, 'and a pair with no common outcome is a FAIL' );
};

done_testing;

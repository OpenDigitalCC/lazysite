#!/usr/bin/perl
# SM1680: a symlink in the docroot to a folder that holds a rule is a second spelling of
# that folder on the DAV door. With `lnk -> pub` and a rule on `pub/bp.txt`, the
# excluded caller's `PUT /lnk/bp.txt` answered 201 and wrote `pub/bp.txt` public
# (the rule was looked up as `lnk/bp.txt`), the permitted caller's `PUT /lnk/h.txt`
# landed public, and COPY with a Destination through the link did the same. The rule key
# is now derived from the real location of the parent folder, as the manager derives it,
# for every verb and for the Destination, so the rule of the real file governs however
# the request reaches it. A path whose real location is outside the docroot stays refused.
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(decode_json);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper        qw(repo_root run_dav);
use ManagerSession    qw(new_site);
use Lazysite::Private ();

my $root = repo_root();
my $s    = new_site( root => $root, conf => "control_api_enabled: true\nwebdav_enabled: true\n" );
my $d    = $s->docroot;
my $priv = Lazysite::Private::private_root($d);
my $T    = JSON::PP::true;
my @ALL  = qw(ui manage_content webdav api mcp);
sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }
sub where { my ($rel) = @_; return join '+', ( -e "$d/$rel" ? 'public' : () ), ( -e "$priv/$rel" ? 'private' : () ) }
sub dav {
    my ( $user, $method, $path, %o ) = @_;
    return run_dav( $d, $method, $path,
        HTTP_AUTHORIZATION => 'Basic ' . encode_base64( "$user:pw123456789-long-enough", '' ), %o );
}
for my $u (qw(dav other)) {
    $s->add_user($u);
    $s->grant( $u, "g-$u", [qw(ui webdav manage_content api)], \@ALL );
}
make_path("$d/pub");
spit( "$d/pub/bp.txt", "ORIGINAL\n" );
for my $p (qw(pub/bp.txt pub/h.txt pub/h2.txt)) {
    my $r = $s->call( 'dav', 'acl-set', groups => 1, query => "action=acl-set&path=$p",
        body => { draft => $T, read => 'dav', write => 'dav' } );
    ok( $r->{ok}, "a draft rule on $p for dav only" ) or diag( explain $r );
}
symlink( 'pub', "$d/lnk" ) or die $!;
my $out = "$d/../outside-$$";
make_path($out);
symlink( $out, "$d/away" ) or die $!;
is( where('pub/bp.txt'), 'private', 'the held-back file is in the store' );

subtest 'the canonical spelling, as before' => sub {
    is( dav( 'other', 'PUT', '/pub/bp.txt', body => "X\n" )->{code}, 403, 'the excluded caller is refused' );
    is( dav( 'dav', 'GET', '/pub/bp.txt' )->{code}, 200, 'the permitted caller reads it' );
};

subtest 'through the link, the excluded caller is refused as on the real path' => sub {
    my $w = dav( 'other', 'PUT', '/lnk/bp.txt', body => "OVERWRITE\n" );
    is( $w->{code}, 403, 'PUT /lnk/bp.txt' ) or diag( $w->{raw} );
    is( slurp("$priv/pub/bp.txt"), "ORIGINAL\n", 'the held-back file is unchanged' );
    ok( !-e "$d/pub/bp.txt", 'and no public copy was made' );
    my $g = dav( 'other', 'GET', '/lnk/bp.txt' );
    isnt( $g->{code}, 200, 'GET /lnk/bp.txt is not served' );
    unlike( $g->{body}, qr/ORIGINAL/, 'and carries no bytes' );
    is( dav( 'other', 'DELETE', '/lnk/bp.txt' )->{code}, 403, 'DELETE /lnk/bp.txt' );
    ok( -e "$priv/pub/bp.txt", 'the file is still there' );
    my $c = dav( 'other', 'COPY', '/pub/bp.txt', HTTP_DESTINATION => 'http://h/dav/lnk/bp.txt' );
    isnt( $c->{code}, 201, 'a COPY onto it through the link is refused' );
    spit( "$d/pub/open.txt", "OPEN\n" );
    $c = dav( 'other', 'COPY', '/pub/open.txt', HTTP_DESTINATION => 'http://h/dav/lnk/bp.txt' );
    is( $c->{code}, 403, 'a COPY of another file onto it through the link' ) or diag( $c->{raw} );
    is( slurp("$priv/pub/bp.txt"), "ORIGINAL\n", 'the held-back file is unchanged' );
};

subtest 'through the link, a held-back file is written where its rule puts it' => sub {
    my $w = dav( 'dav', 'PUT', '/lnk/h.txt', body => "STAGED\n" );
    is( $w->{code}, 201, 'PUT /lnk/h.txt by the permitted caller' ) or diag( $w->{raw} . $w->{stderr} );
    is( where('pub/h.txt'), 'private', 'in the store, not in the docroot' );
    spit( "$d/pub/src.txt", "SRC\n" );
    my $c = dav( 'dav', 'COPY', '/pub/src.txt', HTTP_DESTINATION => 'http://h/dav/lnk/h2.txt' );
    like( $c->{code}, qr/\A20[14]\z/, 'COPY with a Destination through the link' ) or diag( $c->{raw} . $c->{stderr} );
    is( where('pub/h2.txt'), 'private', 'in the store, not in the docroot' );
};

subtest 'a path whose real location is outside the docroot stays refused' => sub {
    my $w = dav( 'dav', 'PUT', '/away/x.txt', body => "X\n" );
    ok( $w->{code} == 403, 'PUT through a link that leaves the docroot' ) or diag( $w->{raw} );
    ok( !-e "$out/x.txt", 'and nothing was written outside' );
};

done_testing;

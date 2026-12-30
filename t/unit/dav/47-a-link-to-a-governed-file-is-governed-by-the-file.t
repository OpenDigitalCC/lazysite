#!/usr/bin/perl
# SM1680 (fourth pass): a symlink in the docroot to a SINGLE governed file. The rule was
# looked up under the link's own name only, and the request resolved to the real file, so
# an excluded caller read it (GET 200), deleted it (DELETE 204 removed the governed target,
# not the link) and moved or copied it to a public name. When the name is a link, the rules
# of the link's own name and of every file it leads to (each hop, down to the real file)
# all apply: the request is refused if any of them refuses it, which is the more restrictive
# of the rules. DELETE of a link removes the link, never the target; MOVE of a link moves
# the link. A link to a file outside the docroot stays refused. Creating a name over a link
# is refused whatever the rule says (SM1679).
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(decode_json encode_json);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper     qw(repo_root run_dav);
use ManagerSession qw(new_site);

my $root = repo_root();
my $s = new_site( root => $root, conf => "control_api_enabled: true\nwebdav_enabled: true\n" );
my $d   = $s->docroot;
my @ALL = qw(ui manage_content webdav api mcp);
my $LOCKBODY = '<?xml version="1.0"?><D:lockinfo xmlns:D="DAV:"><D:lockscope><D:exclusive/></D:lockscope><D:locktype><D:write/></D:locktype></D:lockinfo>';

sub spit { my ( $p, $t ) = @_; make_path( $p =~ s{/[^/]+\z}{}r ); open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }
sub dav {
    my ( $user, $method, $path, %o ) = @_;
    return run_dav( $d, $method, $path,
        HTTP_AUTHORIZATION => 'Basic ' . encode_base64( "$user:pw123456789-long-enough", '' ), %o );
}
for my $u (qw(ann bob)) {
    $s->add_user($u);
    $s->grant( $u, "g-$u", [qw(ui webdav manage_content api)], \@ALL );
}
my $outside = "$d/../outside-$$.txt";
spit( $outside, "OUTSIDE-SECRET\n" );

sub reset_site {
    unlink "$d/moved.txt", "$d/copied.txt";
    spit( "$d/pub/bp.txt",   "FILE-SECRET\n" );
    spit( "$d/pub/pg.md",    "---\ntitle: P\n---\nPAGE-SECRET\n" );
    spit( "$d/pub/open.txt", "OPEN-BYTES\n" );
    for my $l (qw(flnk flnk2 plnk olnk away)) { unlink "$d/$l" }
    symlink( 'pub/bp.txt',   "$d/flnk" )  or die $!;
    symlink( 'flnk',         "$d/flnk2" ) or die $!;
    symlink( 'pub/pg.md',    "$d/plnk" )  or die $!;
    symlink( 'pub/open.txt', "$d/olnk" )  or die $!;
    symlink( $outside,       "$d/away" )  or die $!;
    return;
}
reset_site();
for my $p (qw(pub/bp.txt pub/pg.md)) {
    my $r = $s->call( 'ann', 'acl-set', groups => 1, query => "action=acl-set&path=$p", body => { read => 'ann', write => 'ann' } );
    ok( $r->{ok}, "a rule on $p for ann only" ) or diag( explain $r );
}

# A rule keyed on the link's own name: the manager keys by the real path, so it is hand-written.
{
    my $store = "$d/lazysite/auth/acls.json";
    my $m     = decode_json( slurp($store) );
    $m->{olnk} = { owner => 'ann', read => ['ann'], write => ['ann'] };
    spit( $store, encode_json($m) );
}

my %SECRET = ( flnk => 'FILE-SECRET', flnk2 => 'FILE-SECRET', plnk => 'PAGE-SECRET' );
my %REAL   = ( flnk => 'pub/bp.txt',  flnk2 => 'pub/bp.txt',  plnk => 'pub/pg.md' );
my $DEST   = sub { return ( HTTP_DESTINATION => "http://h/dav/$_[0]" ) };

for my $l (qw(flnk plnk flnk2)) {
    subtest "$l: the excluded caller is refused on every verb" => sub {
        reset_site();
        for my $m (qw(GET HEAD)) {
            my $r = dav( 'bob', $m, "/$l" );
            ok( $r->{code} !~ /\A2/ && $r->{body} !~ /$SECRET{$l}/, "$m is refused" ) or diag( $r->{raw} );
        }
        my $p = dav( 'bob', 'PROPFIND', "/$l", HTTP_DEPTH => 0 );
        ok( $p->{code} !~ /\A2/, 'PROPFIND is refused' ) or diag( $p->{raw} );
        my $x = dav( 'bob', 'DELETE', "/$l" );
        is( $x->{code}, 403, 'DELETE is refused' ) or diag( $x->{raw} );
        ok( -l "$d/$l" && -e "$d/$REAL{$l}", 'the link and the file are both still there' );
        $x = dav( 'bob', 'MOVE', "/$l", $DEST->('moved.txt') );
        is( $x->{code}, 403, 'MOVE as source is refused' ) or diag( $x->{raw} );
        ok( !-e "$d/moved.txt" && !-l "$d/moved.txt" && -l "$d/$l", 'and nothing moved' );
        $x = dav( 'bob', 'COPY', "/$l", $DEST->('copied.txt') );
        is( $x->{code}, 403, 'COPY as source is refused' ) or diag( $x->{raw} );
        ok( !-e "$d/copied.txt", 'and nothing was copied to a public name' );
        $x = dav( 'bob', 'LOCK', "/$l", body => $LOCKBODY );
        is( $x->{code}, 403, 'LOCK is refused' ) or diag( $x->{raw} );
        $x = dav( 'bob', 'PUT', "/$l", body => "OVERWRITE\n" );
        is( $x->{code}, 403, 'PUT is refused' ) or diag( $x->{raw} );
        like( slurp("$d/$REAL{$l}"), qr/$SECRET{$l}/, 'the file is unchanged' );
        $x = dav( 'bob', 'COPY', '/pub/open.txt', $DEST->($l) );
        is( $x->{code}, 403, 'a COPY onto the link name is refused' ) or diag( $x->{raw} );
        like( slurp("$d/$REAL{$l}"), qr/$SECRET{$l}/, 'the file is unchanged' );
    };

    subtest "$l: the permitted caller" => sub {
        reset_site();
        my $g = dav( 'ann', 'GET', "/$l" );
        is( $g->{code}, 200, 'GET reads through the link' );
        like( $g->{body}, qr/$SECRET{$l}/, 'the file\'s bytes' );
        my $c = dav( 'ann', 'COPY', "/$l", $DEST->('copied.txt') );
        ok( $c->{code} =~ /\A20[14]\z/ && -f "$d/copied.txt" && !-l "$d/copied.txt", 'COPY makes a plain file' ) or diag( $c->{raw} );
        like( slurp("$d/copied.txt") // '', qr/$SECRET{$l}/, 'with the file\'s bytes' );
        unlink "$d/copied.txt";
        my $m = dav( 'ann', 'MOVE', "/$l", $DEST->('moved.txt') );
        ok( $m->{code} =~ /\A20[14]\z/, 'MOVE is allowed' ) or diag( $m->{raw} );
        ok( -l "$d/moved.txt" && !-e "$d/$l" && !-l "$d/$l", 'it moved the link' );
        like( slurp("$d/$REAL{$l}"), qr/$SECRET{$l}/, 'and the real file is where it was' );
        reset_site();
        my $x = dav( 'ann', 'DELETE', "/$l" );
        is( $x->{code}, 204, 'DELETE answers 204' ) or diag( $x->{raw} );
        ok( !-l "$d/$l" && !-e "$d/$l", 'the link is gone' );
        ok( -f "$d/$REAL{$l}" && slurp("$d/$REAL{$l}") =~ /$SECRET{$l}/, 'and the real file is still there, unchanged' );
    };
}

subtest 'the rule on the link\'s own name counts too' => sub {
    reset_site();
    my $g = dav( 'bob', 'GET', '/olnk' );
    ok( $g->{code} !~ /\A2/ && $g->{body} !~ /OPEN-BYTES/, 'the file has no rule, the link name has one: refused' ) or diag( $g->{raw} );
    is( dav( 'bob', 'GET', '/pub/open.txt' )->{code}, 200, 'the file by its own name is open' );
    is( dav( 'ann', 'GET', '/olnk' )->{code}, 200, 'and the named account is let in' );
    my $x = dav( 'bob', 'DELETE', '/olnk' );
    is( $x->{code}, 403, 'DELETE of the link by the excluded account is refused' );
};

subtest 'a link to a file outside the docroot is refused, as before' => sub {
    reset_site();
    my $g = dav( 'ann', 'GET', '/away' );
    ok( $g->{code} !~ /\A2/ && $g->{body} !~ /OUTSIDE-SECRET/, 'GET' ) or diag( $g->{raw} );
    my $x = dav( 'ann', 'DELETE', '/away' );
    ok( -e $outside, 'DELETE leaves the file outside alone' ) or diag( $x->{raw} );
};

unlink $outside;
done_testing;

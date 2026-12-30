#!/usr/bin/perl
# SM1679: a file created under an access rule that was set before the file exists.
#
# The way a page is staged so it is never public: set a rule that holds it back
# (`draft`, or a read list) on a path that has no file yet, then PUT the file over
# WebDAV. On 0.14.4 that worked. Since SM981 ("Land where save would") a NEW path
# a relocating rule governs is written to the private store, whatever the trees
# say - and the DAV door looked for the PARENT folder in that store too. The
# folder is in the docroot (that is where the site's folders are), not in the store,
# so the PUT answered 409 "Parent collection missing" for a folder that exists.
# Editing a staged file that already existed was untouched, because the store
# already held the folder.
#
# Asserted through the real doors: the control API's acl-set and acl-remove, the DAV
# CGI for PUT/MKCOL, and the processor for what an anonymous caller reads.
use strict;
use warnings;
use Test::More;
use File::Path   qw(make_path);
use JSON::PP     qw(decode_json encode_json);
use MIME::Base64 qw(encode_base64);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper        qw(repo_root run_dav run_processor);
use ManagerSession    qw(new_site);
use Lazysite::Private ();

my $root = repo_root();
my $s    = new_site( root => $root,
    conf => "control_api_enabled: true\nwebdav_enabled: true\nsite_url: https://t.example\n" );
my $d    = $s->docroot;
my $priv = Lazysite::Private::private_root($d);

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or return undef; local $/; my $t = <$fh>; close $fh; return $t }
sub where {
    my ($rel) = @_;
    return join '+', ( -e "$d/$rel" ? 'public' : () ), ( -e "$priv/$rel" ? 'private' : () );
}
sub acls { my $j = slurp("$d/lazysite/auth/acls.json"); return decode_json( $j || '{}' ) }
sub anon {
    my ($uri) = @_;
    my $out = run_processor( $d, $uri, HTTP_X_REMOTE_USER => undef,
        HTTP_X_REMOTE_GROUPS => undef, LAZYSITE_AUTH_TRUSTED => undef, HTTP_COOKIE => undef );
    my ($st) = $out =~ /^Status:\s*(\d+)/m;
    return ( $st // 200, $out );
}
sub dav {
    my ( $method, $path, %o ) = @_;
    return run_dav( $d, $method, $path,
        HTTP_AUTHORIZATION => 'Basic ' . encode_base64( 'dav:pw123456789-long-enough', '' ), %o );
}
sub aclset {
    my ( $path, $body ) = @_;
    return $s->call( 'dav', 'acl-set', groups => 1, query => "action=acl-set&path=$path", body => $body );
}
sub aclremove {
    my ($path) = @_;
    return $s->call( 'dav', 'acl-remove', groups => 1, query => "action=acl-remove&path=$path", body => {} );
}
my $T = JSON::PP::true;

my @ALL = qw(ui manage_content webdav api mcp);
$s->add_user('dav');
$s->grant( 'dav', 'publishers', [qw(ui webdav manage_content api)], \@ALL );

make_path( "$d/news/deep", "$d/lazysite/templates/registries" );
spit( "$d/index.md",     "---\ntitle: Home\n---\nHome.\n" );
spit( "$d/news/deep/x.md", "---\ntitle: X\n---\nX\n" );
spit( "$d/lazysite/templates/registries/sitemap.xml.tt",
    '[% FOREACH p IN pages %][% p.url %]' . "\n" . '[% END %]' );

# --- the reported sequence -----------------------------------------------------
subtest 'the reported sequence: a rule on a path with no file, then the PUT' => sub {
    my $r = aclset( 'news/zz-probe.txt', { draft => $T } );
    ok( $r->{ok}, 'acl-set is accepted' ) or diag( explain $r );
    ok( !-e "$d/news/zz-probe.txt", 'and there is no file' );
    my $p = dav( 'PUT', '/news/zz-probe.txt', body => "STAGED-BYTES\n" );
    is( $p->{code}, 201, 'the PUT creates it' ) or diag( $p->{raw} . $p->{stderr} );
    is( where('news/zz-probe.txt'), 'private', 'in the private store, never in the docroot' );
    is( ( anon('/news/zz-probe.txt') )[0], 404, 'an anonymous GET is refused straight after' );
    is( dav( 'MKCOL', '/news' )->{code}, 405, 'MKCOL of the folder still says it exists' );
    my $q = dav( 'PUT', '/news/zz-probe-2.txt', body => "OPEN\n" );
    is( $q->{code}, 201, 'a PUT with no rule is still 201' );
    is( where('news/zz-probe-2.txt'), 'public', 'in the docroot' );
    my $g = dav( 'GET', '/news/zz-probe.txt' );
    is( $g->{code}, 200, 'the account that may write reads it back' );
    is( $g->{body}, "STAGED-BYTES\n", 'with its bytes' );
};

# --- each shape ------------------------------------------------------------------
subtest 'each rule shape, at the docroot and one and two levels down' => sub {
    my @cases = (
        [ 'draft, docroot',       'zz-root.txt',           { draft => $T } ],
        [ 'draft, one level',     'news/a-draft.txt',      { draft => $T } ],
        [ 'draft, two levels',    'news/deep/b-draft.txt', { draft => $T } ],
        [ 'groups, one level',    'news/c-group.txt',      { read => '@publishers', write => '@publishers' } ],
        [ 'groups, two levels',   'news/deep/d-group.txt', { read => '@publishers', write => '@publishers' } ],
        [ 'read list, one level', 'news/e-read.txt',       { read => 'dav', write => 'dav' } ],
    );
    for my $c (@cases) {
        my ( $label, $path, $body ) = @$c;
        my $r = aclset( $path, $body );
        ok( $r->{ok}, "$label: acl-set accepted" ) or diag( explain $r );
        my $p = dav( 'PUT', "/$path", body => "BYTES-$label\n" );
        is( $p->{code}, 201, "$label: PUT is 201" ) or diag( $p->{raw} . $p->{stderr} );
        is( where($path), 'private', "$label: held back in the private store" );
        my ( $ast, $aout ) = anon("/$path");
        ok( $ast == 404 || $ast == 302 || $ast == 401 || $ast == 403, "$label: an anonymous GET is refused ($ast)" );
        unlike( $aout, qr/BYTES-/, "$label: and carries no bytes" );
    }
};

subtest 'an address rule relocates nothing: the file lands in the docroot, and the address decides' => sub {
    $s->users( 'address-profile-set', 'near', '--entry', '127.0.0.1' );
    $s->users( 'address-profile-set', 'far',  '--entry', '203.0.113.0/24' );
    for my $case ( [ 'near', 201 ], [ 'far', 403 ] ) {
        my ( $profile, $want ) = @$case;
        my $r = aclset( "news/f-$profile.txt", { addresses => [$profile], write => 'dav' } );
        ok( $r->{ok}, "a rule limited to the $profile address profile" ) or diag( explain $r );
        my $p = dav( 'PUT', "/news/f-$profile.txt", body => "ADDR\n" );
        is( $p->{code}, $want, $profile eq 'near'
            ? 'the caller is at 127.0.0.1, inside the profile: 201, not the 409 of the missing folder'
            : 'the caller is outside the profile: the rule\'s own 403, not 409' ) or diag( $p->{raw} );
    }
    is( where('news/f-near.txt'), 'public', 'an address rule does not hold a file back, so it is in the docroot' );
    is( where('news/f-far.txt'),  '',       'and the refused one was not written' );
};

subtest 'a directory rule against a file rule' => sub {
    my $r = aclset( 'news/sec', { draft => $T } );
    ok( $r->{ok}, 'a draft rule on a folder that does not exist yet' ) or diag( explain $r );
    my $m = dav( 'MKCOL', '/news/sec' );
    is( $m->{code}, 201, 'MKCOL of it is 201 (its parent is in the docroot)' ) or diag( $m->{raw} . $m->{stderr} );
    ok( -d "$priv/news/sec" && !-e "$d/news/sec", 'the folder is created where the rule puts it' );
    my $p = dav( 'PUT', '/news/sec/a.txt', body => "IN-SEC\n" );
    is( $p->{code}, 201, 'a PUT into it is 201' ) or diag( $p->{raw} );
    is( where('news/sec/a.txt'), 'private', 'held back' );
    is( ( anon('/news/sec/a.txt') )[0], 404, 'and refused to an anonymous GET' );
    $p = dav( 'PUT', '/news/sec/deeper/b.txt', body => "X\n" );
    is( $p->{code}, 409, 'a parent that is in neither tree is still 409' );
};

subtest 'a parent that truly does not exist is still 409, rule or not' => sub {
    is( dav( 'PUT', '/news/nowhere/x.txt', body => "X\n" )->{code}, 409, 'no rule' );
    aclset( 'news/nowhere2/x.txt', { draft => $T } );
    is( dav( 'PUT', '/news/nowhere2/x.txt', body => "X\n" )->{code}, 409, 'a rule on the file' );
    aclset( 'news/nowhere3', { draft => $T } );
    is( dav( 'PUT', '/news/nowhere3/y/x.txt', body => "X\n" )->{code}, 409, 'a rule on the missing folder' );
    is( where('news/nowhere/x.txt') . where('news/nowhere2/x.txt') . where('news/nowhere3/y/x.txt'), '',
        'and nothing was created' );
    ok( !-e "$priv/news/nowhere2" && !-e "$d/news/nowhere2", 'not even the missing parent' );
};

subtest 'a caller the rule does not let write is refused as before' => sub {
    $s->add_user('other');
    $s->grant( 'other', 'others', [qw(ui webdav manage_content api)], \@ALL );
    my $r = $s->call( 'other', 'acl-set', groups => 1, query => 'action=acl-set&path=news/locked.txt',
        body => { draft => $T, write => 'other' } );
    ok( $r->{ok}, 'a rule owned by another account' ) or diag( explain $r );
    my $p = dav( 'PUT', '/news/locked.txt', body => "NO\n" );
    ok( $p->{code} == 403 || $p->{code} == 404, 'the PUT is refused' ) or diag( $p->{raw} );
    isnt( $p->{code}, 201, 'not created' );
    is( where('news/locked.txt'), '', 'nothing landed' );
};

# --- the page cache and the listings --------------------------------------------
subtest 'a staged page is not served, cached or listed to the public' => sub {
    my $r = aclset( 'news/zz-page.md', { draft => $T } );
    ok( $r->{ok}, 'a rule on a page that has no file' );
    my $p = dav( 'PUT', '/news/zz-page.md',
        body => "---\ntitle: Staged\nregister:\n  - sitemap.xml\n---\nSTAGED-PAGE-TEXT\n" );
    is( $p->{code}, 201, 'the PUT is 201' ) or diag( $p->{raw} . $p->{stderr} );
    my ( $st, $out ) = anon('/news/zz-page');
    is( $st, 404, 'an anonymous GET is 404 straight after' );
    unlike( $out, qr/STAGED-PAGE-TEXT/, 'and carries no bytes' );
    # an authorised render may write a cache copy; the public still must not read it
    run_processor( $d, '/news/zz-page', LAZYSITE_AUTH_TRUSTED => '1', HTTP_X_REMOTE_USER => 'dav',
        HTTP_X_REMOTE_GROUPS => 'publishers' );
    ok( !-e "$d/news/zz-page.html", 'no cached copy sits in the docroot' );
    ( $st, $out ) = anon('/news/zz-page');
    is( $st, 404, 'an anonymous GET is 404 after an authorised render' );
    unlike( $out, qr/STAGED-PAGE-TEXT/, 'with no bytes' );
    my ( undef, $map ) = anon('/sitemap.xml');
    unlike( $map, qr{/news/zz-page}, 'it is not in the sitemap' );
};

# --- taking a rule off a path that has no file ----------------------------------
subtest 'acl-remove clears a rule for a path with no file' => sub {
    my $r = aclset( 'news/gone.txt', { draft => $T } );
    ok( $r->{ok} && exists acls()->{'news/gone.txt'}, 'the rule is set' ) or diag( explain $r );
    my $x = aclremove('news/gone.txt');
    ok( $x->{ok}, 'acl-remove is accepted' ) or diag( explain $x );
    is( $x->{removed}, 1, 'and says it removed one' );
    ok( !exists acls()->{'news/gone.txt'}, 'the entry is gone' );
    my $p = dav( 'PUT', '/news/gone.txt', body => "OPEN-NOW\n" );
    is( $p->{code}, 201, 'a PUT afterwards is an ordinary one' );
    is( where('news/gone.txt'), 'public', 'in the docroot' );
};

done_testing;

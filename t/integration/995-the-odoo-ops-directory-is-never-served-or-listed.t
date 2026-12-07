#!/usr/bin/perl
# n988: lazysite/odoo/ops/ - where an operator places the ops config an
# odoo_cache_stamp_conf NAME resolves to - IS NEVER SERVED OR LISTED.
#
# The file holds a login and the path of its key file. It sits in the engine tree
# like lazysite/odoo.conf and lazysite/auth/, and is held by the same four things:
# the processor refuses every /lazysite/ path (403), the manager's file actions
# refuse the reserved tree (list and read), WebDAV denies all of lazysite/ but
# layouts/, and the shipped front-end templates deny /lazysite/ (t/lint/34, 42).
# This drives the first three against the real scripts, with a sentinel in the file.
# Patterned on t/integration/01-page-render.t, 05-files-upload-download.t and
# t/unit/dav/08-layout-authz.t.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root env_passthrough run_processor setup_dav_site grant_caps run_dav);

my $root = repo_root();
my $s    = setup_dav_site( conf => "webdav_enabled: true\nsite_name: T\n" );
my $d    = $s->{docroot};
my $auth = $s->{auth};

make_path("$d/lazysite/odoo/ops");
open my $fh, '>', "$d/lazysite/odoo/ops/x.conf" or die "ops config: $!";
print {$fh} "url = https://odoo.example\ndb = d\nlogin = OPSLOGINSENTINEL\napi_key_file = /srv/keys/OPSKEYSENTINEL\n";
close $fh;
chmod 0600, "$d/lazysite/odoo/ops/x.conf";

my $SENTINEL = qr/OPSLOGINSENTINEL|OPSKEYSENTINEL/;

subtest 'the processor refuses it' => sub {
    for my $uri ( '/lazysite/odoo/ops/x.conf', '/lazysite/odoo/ops/', '/lazysite/odoo/ops', '/lazysite/odoo/' ) {
        my $out = run_processor( $d, $uri );
        like( $out, qr/Status: 403/, "$uri -> 403" );
        unlike( $out, $SENTINEL, "$uri: nothing of the file is in the answer" );
    }
};

sub api {
    my ($qs) = @_;
    local %ENV = (
        env_passthrough(),
        DOCUMENT_ROOT         => $d,
        REQUEST_METHOD        => 'GET',
        QUERY_STRING          => $qs,
        HTTP_X_REMOTE_USER    => 'testmgr',
        LAZYSITE_AUTH_TRUSTED => 1,
    );
    my $out = qx($^X \Q$root/lazysite-manager-api.pl\E 2>/dev/null);
    return $out;
}

subtest 'the manager does not list or read it' => sub {
    for my $p ( '/lazysite/odoo/ops', '/lazysite/odoo', '/lazysite' ) {
        my $out = api("action=list&path=$p");
        unlike( $out, $SENTINEL, "list $p: nothing of the file" );
        unlike( $out, qr/"name"\s*:\s*"x\.conf"/, "list $p: no entry for x.conf" );
        ( my $body = $out ) =~ s/\A.*?\r?\n\r?\n//s;
        my $j = eval { decode_json($body) } || {};
        # the engine directory's own path is answered with an empty listing (its
        # entries are hidden), the folders below it are refused: neither names odoo.
        ok( !$j->{ok} || ( $p eq '/lazysite' && !@{ $j->{entries} || [] } ), "list $p is refused or shows nothing" ) or diag $out;
        unlike( $out, qr/"name"\s*:\s*"(?:odoo|ops)"/, "list $p: no entry for odoo or ops" );
    }
    my $root_list = api('action=list&path=/');
    unlike( $root_list, qr{odoo/ops|x\.conf}, 'the docroot listing offers neither the directory nor the file' );
    my $read = api('action=read&path=/lazysite/odoo/ops/x.conf');
    unlike( $read, $SENTINEL, 'read of the file gives none of it' );
    ( my $rb = $read ) =~ s/\A.*?\r?\n\r?\n//s;
    my $rj = eval { decode_json($rb) } || {};
    ok( !$rj->{ok}, 'read is refused' ) or diag $read;
};

grant_caps( $d, 'deploy', 'manage_themes' );
grant_caps( $d, 'deploy', 'manage_layouts' );

subtest 'WebDAV offers neither the directory nor the file' => sub {
    sub dav { my ( $m, $p, %o ) = @_; return run_dav( $d, $m, $p, HTTP_AUTHORIZATION => $auth, %o ) }
    for my $p ( '/lazysite/odoo/ops', '/lazysite/odoo/ops/x.conf', '/lazysite/odoo', '/lazysite' ) {
        my $r = dav( 'PROPFIND', $p, HTTP_DEPTH => '1' );
        is( $r->{code}, 403, "PROPFIND $p -> 403" );
    }
    my $g = dav( 'GET', '/lazysite/odoo/ops/x.conf' );
    is( $g->{code}, 403, 'GET of the file -> 403' );
    unlike( $g->{body} // '', $SENTINEL, '...and none of it is in the answer' );
    my $p = dav( 'PUT', '/lazysite/odoo/ops/y.conf', body => 'x' );
    is( $p->{code}, 403, 'PUT into the directory -> 403' );
    ok( !-e "$d/lazysite/odoo/ops/y.conf", '...and nothing was written' );
    my $root_list = dav( 'PROPFIND', '/', HTTP_DEPTH => '1' );
    unlike( $root_list->{body} // '', qr{odoo/ops|x\.conf}, 'the root listing offers neither' );
};

done_testing;

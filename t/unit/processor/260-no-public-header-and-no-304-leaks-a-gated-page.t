#!/usr/bin/perl
# SM1498 (ruling 290): THE OTHER HALF. A public page now carries a validator and
# answers 304; everything that is not the same bytes for everyone must keep the
# headers it had, and no conditional request may be answered 304 for it.
#
# One probe per class of response the filing names: signed in, ACL-governed,
# gated by `auth:`, a form with a token, a gated nav item (SM688), a request that
# carries a session cookie or credentials. Each is asked three ways - plainly,
# with gzip, and conditionally with the public page's own ETag, `*` and date -
# because a 304 or a gzip copy is how a gated page would leak if the public
# branch reached it.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(setup_auth_site run_processor site_tempdir);

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub hdr { my ( $h, $n ) = @_; my ($v) = $h =~ /^\Q$n\E:\s*(.*?)\r?$/mi; return $v }

my $prose = join ' ', ('A page long enough to be worth compressing, with words that repeat.') x 12;

my $docroot = site_tempdir();
setup_auth_site($docroot);
make_path("$docroot/sec");
spit( "$docroot/pub.md",      "---\ntitle: Public\n---\n$prose\n" );
spit( "$docroot/sec/page.md", "---\ntitle: Section\n---\n$prose\n" );
spit( "$docroot/members.md",  "---\ntitle: Members\nauth: required\n---\n$prose\n" );
spit( "$docroot/apply.md",    "---\ntitle: Apply\nform: apply\n---\n$prose\n\n::: form\nname | Name | required\nsubmit | Send\n:::\n" );
spit( "$docroot/lazysite/auth/acls.json", '{ "sec": { "read": ["alice"] } }' );

my %alice = ( HTTP_X_REMOTE_USER => 'alice', HTTP_X_REMOTE_GROUPS => 'admins' );
my %bob   = ( HTTP_X_REMOTE_USER => 'bob',   HTTP_X_REMOTE_GROUPS => 'members' );

sub get {
    my ( $uri, %env ) = @_;
    my $out = run_processor( $docroot, $uri, %env );
    my ( $head, $body ) = split /\r?\n\r?\n/, $out, 2;
    return ( $head // '', $body // '' );
}

# The control: the same server, an anonymous visitor, a public page - public.
get('/pub');    # fill the cache
my ( $ph, $pb ) = get( '/pub', HTTP_ACCEPT_ENCODING => 'gzip' );
my $etag = hdr( $ph, 'ETag' );
my $lm   = hdr( $ph, 'Last-Modified' );
like( $etag // '', qr/\A"[0-9a-f]{32}(?:-gz)?"\z/, 'CONTROL: an anonymous visitor to a public page is given a validator' )
    or diag($ph);
is( hdr( $ph, 'Content-Encoding' ), 'gzip', 'CONTROL: and the compressed copy, when it asks' );
$etag =~ s/-gz"\z/"/ if defined $etag;

# What each response may not carry, and what may not answer it.
sub assert_not_public {
    my ( $what, $uri, %env ) = @_;
    my ( $h, $b ) = get( $uri, %env );
    my ($status) = $h =~ /^Status:\s*(\d+)/mi;
    $status //= 200;
    subtest "$what: not public" => sub {
        unlike( $h, qr/^Cache-Control:[^\n]*\bpublic\b/mi, 'no public Cache-Control' ) or diag($h);
        unlike( $h, qr/^(?:ETag|Last-Modified):/mi, 'no validator' );
        unlike( $h, qr/^Content-Encoding:/mi, 'no compressed copy' );
        for my $cond ( [ 'its own public ETag' => HTTP_IF_NONE_MATCH => $etag ],
            [ '*' => HTTP_IF_NONE_MATCH => '*' ],
            [ 'the public date' => HTTP_IF_MODIFIED_SINCE => $lm ] )
        {
            my ( $name, @c ) = @$cond;
            my ( $ch, $cb ) = get( $uri, %env, @c );
            unlike( $ch, qr/^Status:\s*304/mi, "never 304 to $name" ) or diag($ch);
        }
        my ( $gh, $gb ) = get( $uri, %env, HTTP_ACCEPT_ENCODING => 'gzip' );
        unlike( $gh, qr/^Content-Encoding:/mi, 'never gzip when asked' );
    };
    return ( $h, $b, $status );
}

# --- signed in --------------------------------------------------------------

{
    my ( $h, $b, $s ) = assert_not_public( 'a signed-in view of a public page', '/pub', %bob );
    is( hdr( $h, 'Cache-Control' ), 'no-cache, must-revalidate', 'it keeps the header it had: no-cache, must-revalidate' );
    is( hdr( $h, 'Vary' ), 'Cookie', 'and Vary: Cookie' );
}
assert_not_public( 'a request with the sign-in marker cookie', '/pub', HTTP_COOKIE => 'lzs_session=1' );
assert_not_public( 'a request with a session cookie', '/pub', HTTP_COOKIE => 'lazysite_auth=nobody:1:zz' );
assert_not_public( 'a request carrying credentials', '/pub', HTTP_AUTHORIZATION => 'Basic Zm9vOmJhcg==' );

# --- gated by the ACL, by auth:, by a form token -------------------------------

{
    my ( $h, $b, $s ) = assert_not_public( 'an ACL-governed page, to a reader the ACL passes', '/sec/page', %alice );
    is( $s, 200, 'it was served to her' );
    like( $b, qr/A page long enough/, 'with its body' );
    like( $h, qr/^Cache-Control: no-store, private/mi, 'no-store, private, as before' );
}
{
    my ( $h, undef, $s ) = assert_not_public( 'an ACL-governed page, to an anonymous visitor', '/sec/page' );
    isnt( $s, 200, 'refused' );
}
{
    my ( $h, $b, $s ) = assert_not_public( 'an auth: required page, signed in', '/members', %bob );
    is( $s, 200, 'served' );
    like( $h, qr/^Cache-Control: no-store, private/mi, 'no-store, private, as before' );
}
{
    my ( $h, $b, $s ) = assert_not_public( 'a form page', '/apply' );
    is( $s, 200, 'served' );
    like( $h, qr/^Cache-Control: no-store, private/mi, 'no-store, private, as before' );
    like( $b, qr/name="ts"|name="_ts"|type="hidden"/, 'with its per-response token minted' );
}

# --- a gated nav item (SM688) ---------------------------------------------------

{
    my $d = site_tempdir();
    setup_auth_site($d);
    spit( "$d/lazysite/layouts/test/layout.tt",
        '<!DOCTYPE html><html><head><title>[% page_title %]</title></head><body>'
            . '<ul>[% FOREACH item IN nav %]<li><a href="[% item.url | url_safe %]">[% item.label %]</a></li>[% END %]</ul>'
            . '[% content %]</body></html>' );
    spit( "$d/lazysite/nav.conf", "Home | /\nPayroll | /payroll | who: alice\n" );
    spit( "$d/public.md", "---\ntitle: Public\n---\n$prose\n" );
    spit( "$d/lazysite/auth/acls.json", '{}' );
    my $get = sub {
        my (%env) = @_;
        my $out = run_processor( $d, '/public', %env );
        my ( $h, $b ) = split /\r?\n\r?\n/, $out, 2;
        return ( $h // '', $b // '' );
    };
    my ( $h0, $b0 ) = $get->();
    my ( $hc, undef ) = $get->( HTTP_IF_NONE_MATCH => '*' );
    unlike( $hc, qr/^Status:\s*304/mi, 'an anonymous conditional request for a page with a gated item is not 304' );
    like( $hc, qr/^Cache-Control: no-store, private/mi, 'it stays no-store, private' );
    my ( $h1, $b1 ) = $get->( HTTP_X_REMOTE_USER => 'alice', HTTP_X_REMOTE_GROUPS => 'other', HTTP_IF_NONE_MATCH => '*' );
    for my $r ( [ anonymous => $h0 ], [ 'the named user' => $h1 ] ) {
        my ( $who, $h ) = @$r;
        subtest "a page with a gated nav item, $who" => sub {
            like( $h, qr/^Cache-Control: no-store, private/mi, 'no-store, private, as before' );
            unlike( $h, qr/^(?:ETag|Last-Modified|Content-Encoding):/mi, 'no validator, not compressed' );
            unlike( $h, qr/^Status:\s*304/mi, 'not 304' );
        };
    }
    like( $b1, qr/Payroll/, 'and the named user still sees the item the cache does not hold' );
}

# --- the one place that says public ------------------------------------------------

subtest 'only output.pm names the public rule' => sub {
    my $root = "$FindBin::Bin/../../..";
    my @hits;
    for my $f ( glob("$root/lazysite-processor/*.pm"), "$root/lazysite-processor.pl" ) {
        open my $fh, '<', $f or next;
        local $/;
        my $t = <$fh>;
        close $fh;
        my $code = join "", grep { !/^\s*#/ } split /^/m, $t;
        push @hits, $f if $f !~ m{/output\.pm\z} && $code =~ /public, max-age=0/;
    }
    is_deeply( \@hits, [], 'no other file in the processor emits Cache-Control: public, max-age=0' );
};

done_testing();

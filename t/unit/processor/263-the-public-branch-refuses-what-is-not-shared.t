#!/usr/bin/perl
# SM1498 (ruling 290): the public branch of output_page, driven directly.
#
# t/unit/processor/260 asks whole requests; this asks the one place that decides.
# output_page is handed an ENTRY (the cached page's validators) only by callers
# that have already judged the page shareable, and it judges again: each thing
# that makes a response per viewer is one condition of the public test, and each
# is tried here alone, with the entry present, so that taking any one out of the
# test fails a line. A condition that only the callers enforce would look right in
# 260 and be one edit from a leak.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempfile);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(setup_test_site load_processor site_tempdir);
require Lazysite::Maintenance;

my $docroot = site_tempdir();
setup_test_site($docroot);
load_processor($docroot);

my $entry_for = sub { { digest => 'a' x 64, mtime => 1700000000, gzlen => 0, fh => undef, hdr => 0 } };

# Run output_page with STDOUT captured; returns what it wrote.
sub sent {
    my (%o) = @_;
    my ( $fh, $name ) = tempfile( UNLINK => 1 );
    open( my $saved, '>&', \*STDOUT ) or die $!;
    open( STDOUT, '>&', $fh ) or die $!;
    {
        local %ENV = ( %ENV, %{ $o{env} || {} } );
        delete @ENV{ @{ $o{unset} || [] } };
        local %main::AUTH_CONTEXT = %{ $o{auth} || {} };
        local %main::MAINT        = %{ $o{maint} || {} };
        my $content = $o{content} // "<html><body>shared</body></html>";
        main::output_page( $content, 'text/html; charset=utf-8', $o{ttl}, $o{protected}, $o{status}, $o{extra}, undef,
            exists $o{entry} ? $o{entry} : $entry_for->() );
    }
    STDOUT->flush;
    open( STDOUT, '>&', $saved ) or die $!;
    close $saved;
    close $fh;
    open my $in, '<', $name or die $!;
    local $/;
    return scalar <$in>;
}
sub not_public {
    my ( $out, $what ) = @_;
    unlike( $out, qr/^Cache-Control:[^\n]*\bpublic\b/mi, "$what: no public Cache-Control" ) or diag($out);
    unlike( $out, qr/^(?:ETag|Last-Modified):/mi, "$what: no validator" );
    unlike( $out, qr/^Status: 304/mi, "$what: not 304" );
}
my %cond = ( HTTP_IF_NONE_MATCH => '*' );

my $out = sent( env => {}, unset => [ 'HTTP_COOKIE', 'HTTP_AUTHORIZATION', 'HTTP_IF_NONE_MATCH' ] );
like( $out, qr/^Cache-Control: public, max-age=0, must-revalidate/mi, 'CONTROL: nothing in the way, so it is public' );
like( $out, qr/^ETag: "a{32}"/mi, 'with the entry\'s validator' );
like( $out, qr/^Last-Modified: Tue, 14 Nov 2023 22:13:20 GMT/mi, 'and its date' );

$out = sent( env => \%cond, unset => [ 'HTTP_COOKIE', 'HTTP_AUTHORIZATION' ] );
like( $out, qr/^Status: 304 Not Modified/mi, 'CONTROL: and a conditional request for it is 304' );

my %un = ( unset => [ 'HTTP_COOKIE', 'HTTP_AUTHORIZATION' ] );
subtest 'one condition at a time, each with the entry present' => sub {
    not_public( sent( %un, protected => 1, env => \%cond ), 'a response marked protected (no-store, private)' );
    like( sent( %un, protected => 1 ), qr/^Cache-Control: no-store, private/mi, 'it is no-store, private' );
    not_public( sent( %un, env => \%cond, content => "<form>$main::FORM_TS_PLACEHOLDER $main::FORM_TK_PLACEHOLDER</form>" ), 'a page with a form token' );
    not_public( sent( %un, env => \%cond, status => '404 Not Found' ), 'a 404' );
    not_public( sent( %un, env => \%cond, status => '403 Forbidden' ), 'a 403' );
    not_public( sent( %un, env => \%cond, extra => ['X-Payment-Response: ok'] ), 'a response with a caller-supplied header' );
    not_public( sent( %un, env => \%cond, auth => { authenticated => 1, auth_user => 'bob' } ), 'a signed-in request' );
    not_public( sent( %un, env => \%cond, auth => { auth_user => 'bob' } ), 'a request with a user and no flag' );
    not_public( sent( %un, env => \%cond, maint => { page => 1 } ), 'the maintenance page' );
    not_public( sent( %un, env => \%cond, maint => { holder => 1 } ), 'a maintenance holder\'s view' );
    not_public( sent( env => { %cond, HTTP_COOKIE => 'lzs_session=1' }, unset => ['HTTP_AUTHORIZATION'] ), 'a request with the marker cookie' );
    not_public( sent( env => { %cond, HTTP_COOKIE => 'a=b; lazysite_auth=x:1:y' }, unset => ['HTTP_AUTHORIZATION'] ), 'a request with the session cookie among others' );
    not_public( sent( env => { %cond, HTTP_AUTHORIZATION => 'Bearer t' }, unset => ['HTTP_COOKIE'] ), 'a request with credentials' );
    not_public( sent( %un, env => { %cond, REQUEST_METHOD => 'POST' } ), 'a POST' );
    not_public( sent( %un, env => \%cond, entry => undef ), 'a response with no entry' );
};

subtest 'an unrelated cookie does not make a request someone' => sub {
    $out = sent( env => { HTTP_COOKIE => 'theme=dark; _ga=1' }, unset => [ 'HTTP_AUTHORIZATION', 'HTTP_IF_NONE_MATCH' ] );
    like( $out, qr/^Cache-Control: public, max-age=0, must-revalidate/mi, 'still public' );
};

subtest 'a page ttl keeps its own window' => sub {
    $out = sent( %un, ttl => 120, env => {} );
    like( $out, qr/^Cache-Control: public, max-age=120$/mi, 'public, max-age=120' );
    like( $out, qr/^ETag:/mi, 'with its validator' );
};

subtest 'a sidecar describes one file: its inode, mtime and size, all three' => sub {
    my $html = "$docroot/sidecar-probe.html";
    my $page = join( ' ', ('A page long enough to be worth compressing.') x 12 );
    open my $fh, '>', $html or die $!;
    print {$fh} $page;
    close $fh;
    my @st = stat $html;
    ok( main::write_enc_sidecar( $html, $page, \@st ), 'a sidecar is written for the file' );
    ok( main::_enc_entry( $html, \@st ), 'and found for the same file' );
    for my $f ( [ inode => 1 ], [ mtime => 9 ], [ size => 7 ] ) {
        my @other = @st;
        $other[ $f->[1] ]++;
        is( main::_enc_entry( $html, \@other ), undef, "not for a file whose $f->[0] differs" );
    }
    is( main::_enc_entry( $html, [] ), undef, 'nor for no file' );
};

done_testing();

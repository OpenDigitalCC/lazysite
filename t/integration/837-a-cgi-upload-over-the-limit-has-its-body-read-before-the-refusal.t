#!/usr/bin/perl
# SM1539 (ruling 351): ON THE PLAIN CGI PATH A REFUSED UPLOAD'S BODY IS READ BEFORE THE REFUSAL IS WRITTEN.
#
# The manager API's `file-upload` size gate (SM019) answered an over-limit upload before reading its
# body and exited. Under a web server's CGI handler the server is still writing that body into the
# script's stdin: the script has gone, the write fails (a broken pipe, a reset), and the server in
# front answers its own HTML error - the 502 an editor saw on edge (0.17.10, where /cgi-bin ran as CGI
# behind Hestia's nginx), with the Files page reading `<!doctype` as JSON. A pooled site is not
# affected the same way (t/integration/836: the relay reads the body, the FastCGI library discards
# what is left), so this is the non-pooled path.
#
# The server's side is run_child, which writes the whole body into the script's stdin and reports how
# much the script took. Against a script that answers before it reads, the write stops short and
# stdin_error is set; the script now takes every byte, then answers.
use strict;
use warnings;
use Test::More;
use File::Path  qw(make_path);
use JSON::PP    qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root env_passthrough run_child site_tempdir);

my $root    = repo_root();
my $docroot = site_tempdir();
make_path("$docroot/lazysite/themes");
open my $cf, '>', "$docroot/lazysite/lazysite.conf" or die $!;
print {$cf} "site_name: T\n";
close $cf;

sub env_for {
    my (%extra) = @_;
    return (
        env_passthrough(),
        DOCUMENT_ROOT         => $docroot,
        HTTP_X_REMOTE_USER    => 'testmgr',
        LAZYSITE_AUTH_TRUSTED => 1,
        %extra,
    );
}

my $token = do {
    local %ENV = env_for( REQUEST_METHOD => 'GET', QUERY_STRING => 'action=csrf-token' );
    my $out = run_child( [ $^X, "$root/lazysite-manager-api.pl" ], stderr => 'discard' )->{out};
    $out =~ s/\A.*?\r?\n\r?\n//s;
    decode_json($out)->{token};
};
is( length( $token // '' ), 64, 'a csrf token is obtained' );

sub upload {
    my ($size) = @_;
    my $b    = 'TeStBoUnDaRy951';
    my $body = "--$b\r\nContent-Disposition: form-data; name=\"overwrite\"\r\n\r\n0\r\n"
        . "--$b\r\nContent-Disposition: form-data; name=\"file\"; filename=\"big.bin\"\r\n"
        . "Content-Type: application/octet-stream\r\n\r\n" . ( 'x' x $size ) . "\r\n--$b--\r\n";
    local %ENV = env_for(
        REQUEST_METHOD    => 'POST',
        QUERY_STRING      => 'action=file-upload&path=/',
        CONTENT_TYPE      => "multipart/form-data; boundary=$b",
        CONTENT_LENGTH    => length $body,
        HTTP_X_CSRF_TOKEN => $token,
    );
    my $run = run_child( [ $^X, "$root/lazysite-manager-api.pl" ], stdin => $body, stderr => 'discard' );
    $run->{length} = length $body;
    my ( $head, $jb ) = $run->{out} =~ /\A(.*?)\r?\n\r?\n(.*)\z/s;
    $run->{head}   = $head // '';
    $run->{status} = ( $run->{head} =~ /^Status:\s*(\d+)/m )[0];
    $run->{json}   = eval { decode_json( $jb // '' ) } || {};
    return $run;
}

my $MB = 1024 * 1024;

subtest 'an upload over manager_upload_max_mb: every byte is taken, then the JSON refusal is written' => sub {
    my $r = upload( 12 * $MB );
    ok( !$r->{stdin_error}, 'the server\'s write of the body did not fail (no broken pipe)' )
        or diag( $r->{stdin_error} // '' );
    is( $r->{written}, $r->{length}, 'the script took the whole body: ' . $r->{length} . ' bytes' );
    is( $r->{status}, 413, 'status 413' );
    is( $r->{json}{kind}, 'too-large', 'a too-large refusal' ) or diag( $r->{out} );
    like( $r->{json}{error} // '', qr/10 MB/, 'naming the limit' );
    like( $r->{json}{error} // '', qr/manager_upload_max_mb/, 'and the setting' );
    ok( !-e "$docroot/big.bin", 'and nothing was written' );
};

subtest 'an upload inside the limit is saved as before' => sub {
    my $r = upload(2048);
    is( $r->{json}{ok}, JSON::PP::true, 'saved' ) or diag( $r->{out} );
    ok( -f "$docroot/big.bin", 'the file is there' );
};

done_testing();

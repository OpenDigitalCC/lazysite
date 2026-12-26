#!/usr/bin/perl
# SM1668 point 5: THE TRAILING-SLASH 301 LOGS THE PATH AND NOT THE QUERY STRING.
#
# SM1649 sends `<path>/` to `<path>` with the query string kept, and wrote an INFO
# line (`trailing slash redirect to=<target>`) whose target carried the visitor's
# query string, for every such request from anyone. The Location header is the
# same as before; the log line now holds the path, and nothing of the query.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(setup_minimal_site site_tempdir run_child processor_path);

my $docroot = site_tempdir();
setup_minimal_site($docroot);
{
    open my $fh, '>', "$docroot/list.md" or die "list.md: $!";
    print {$fh} "---\ntitle: List\n---\n\nThe list page.\n";
    close $fh or die "list.md: $!";
}

# the response and what the engine wrote to STDERR
sub ask {
    my ( $uri, $qs ) = @_;
    local %ENV = %ENV;
    $ENV{DOCUMENT_ROOT}  = $docroot;
    $ENV{REDIRECT_URL}   = $uri;
    $ENV{REQUEST_METHOD} = 'GET';
    $ENV{QUERY_STRING}   = $qs;
    delete $ENV{LAZYSITE_LOG_LEVEL};
    delete $ENV{LAZYSITE_LOG_FORMAT};
    my $r     = run_child( [ $^X, processor_path() ], stderr => 'pipe' );
    my ($loc) = $r->{out} =~ /^Location:\s*(.*?)\r?$/m;
    my ($log) = grep { /trailing slash redirect/ } split /\n/, $r->{err};
    return ( $loc // '', $log // '', $r->{out}, $r->{err} );
}

subtest 'a request with a query string: the same Location, a log line with no query' => sub {
    my ( $loc, $log, $out, $err ) = ask( '/list/', 'q=secret-token&page=2' );
    is( $loc, '/list?q=secret-token&page=2', 'the Location keeps the query string as before' );
    like( $out, qr/\AStatus: 301/, 'it is the 301' );
    ok( length $log, 'the INFO line is written' ) or diag $err;
    like( $log, qr/trailing slash redirect to=\/list\z/, 'it names the path' );
    unlike( $log, qr/\?/,                     'it holds no question mark' );
    unlike( $log, qr/secret-token|page=2|q=/, 'and nothing of the query' );
};

subtest 'a short query string' => sub {
    my ( $loc, $log ) = ask( '/list/', 'a=1' );
    is( $loc, '/list?a=1', 'the Location is unchanged' );
    unlike( $log, qr/\?|a=1/, 'the log line carries no query' );
};

subtest 'a request with no query string: the line is as it was' => sub {
    my ( $loc, $log ) = ask( '/list/', '' );
    is( $loc, '/list', 'the Location is the path' );
    like( $log, qr/trailing slash redirect to=\/list\z/, 'and the line names it' );
};

done_testing;

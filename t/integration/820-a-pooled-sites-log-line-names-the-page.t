#!/usr/bin/perl
# SM1511: a pooled site's log lines name the page.
#
# 0.17.6's lazysite-fcgi template hands a page to the pool with
# `RewriteRule ^ /lazysite-pool [PT,L]`. That is not an internal redirect, so Apache
# sets no REDIRECT_URL and the page is only in REQUEST_URI (query string and all).
# Every engine log call read REDIRECT_URL alone, so each line named its page `-`
# and the page that needed fixing could not be found from the log.
#
# The request below is delivered exactly as that rewrite delivers it: REQUEST_URI
# set, REDIRECT_URL absent, a query string carrying a token and an address. The page
# is one whose render logs a WARN (a code span inside a loop, SM931).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(setup_minimal_site site_tempdir processor_path run_child);
use Lazysite::Util ();

my $docroot = site_tempdir();
setup_minimal_site($docroot);
open my $fh, '>', "$docroot/rows.md" or die $!;
print {$fh} <<'MD';
---
title: Rows
nocache: true
---

[% FOREACH p IN [ { t => 'a' }, { t => 'b' } ] %]
<code>[% p.t %]</code>
[% END %]
MD
close $fh;

sub request {
    my (%env) = @_;
    local %ENV = %ENV;
    delete $ENV{REDIRECT_URL};
    delete $ENV{REQUEST_URI};
    $ENV{DOCUMENT_ROOT}   = $docroot;
    $ENV{REQUEST_METHOD}  = 'GET';
    $ENV{LAZYSITE_LOG_LEVEL} = 'WARN';
    $ENV{$_} = $env{$_} for keys %env;
    return run_child( [ $^X, processor_path() ] );
}

my $QS = 'token=s3cret-t0ken&ip=203.0.113.9';

subtest 'the pool rewrite: REQUEST_URI only, with a query string' => sub {
    my $r = request( REQUEST_URI => "/rows?$QS", QUERY_STRING => $QS );
    like( $r->{err}, qr/\[WARN\] \[[^\]]*\] \[\/rows\] the render multiplied a protected code block/,
        'the WARN line names the page, /rows' )
        or diag( $r->{err} );
    unlike( $r->{err}, qr/s3cret-t0ken|203\.0\.113\.9/,
        'the query string - a token, an address - never reaches the log' );
    unlike( $r->{err}, qr/\[-\] the render multiplied/, 'and the page is not `-`' );
};

subtest 'a web server that sets REDIRECT_URL is named as before' => sub {
    my $r = request( REDIRECT_URL => '/rows', REQUEST_URI => "/rows?$QS", QUERY_STRING => $QS );
    like( $r->{err}, qr/\[\/rows\] the render multiplied/, 'the WARN line names /rows' );
};

subtest 'the helper for the modules answers the same' => sub {
    local %ENV = %ENV;
    delete $ENV{REDIRECT_URL};
    delete $ENV{REQUEST_URI};
    is( Lazysite::Util::request_page(), '-', 'no page named: -' );
    $ENV{REQUEST_URI} = "/a/b?$QS";
    is( Lazysite::Util::request_page(), '/a/b', 'REQUEST_URI, query cut off' );
    $ENV{REDIRECT_URL} = '/c';
    is( Lazysite::Util::request_page(), '/c', 'REDIRECT_URL first' );
};

done_testing;

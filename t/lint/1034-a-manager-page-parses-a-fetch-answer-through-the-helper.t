#!/usr/bin/perl
# SM1616: a manager page reads a fetch answer through window.mgJson, never `r.json()`.
#
# A bare r.json() on a proxy's 502/504 page, a sign-in page or an empty body shows the
# parser's own text ("unexpected character at line 1 column 1"). The helper in the manager
# layout turns that into a message in words. This fails a shipped manager page, or an
# extension's manager page, that calls .json() on a response outside the helper.
#
# The two calls below are deliberate and read the status themselves: the package download
# (a refusal is JSON or a file, with its own words) and the upload (SM1539 checks the type
# first and names the size limit).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root  = repo_root();
my @pages = sort ( glob("$root/starter/manager/*.md"), glob("$root/extensions/*/manager/*.md") );
cmp_ok( scalar @pages, '>=', 25, 'the canary: found the manager pages' );

my %allowed = (
    'starter/manager/backups.md' => 1,    # downloadPackage: reads a refusal's JSON, with fallbacks
    'starter/manager/files.md'   => 1,    # uploadFiles: checks the content type itself (SM1539)
);

for my $p (@pages) {
    ( my $rel = $p ) =~ s{^\Q$root\E/}{};
    open my $fh, '<', $p or die "$p: $!";
    my $n = 0;
    my @at;
    while ( my $l = <$fh> ) {
        next if $l =~ /mgJson/ || $l =~ m{^\s*(?://|\*)};
        if ( $l =~ /\b(?:r|res|resp|response)\.json\(\)/ ) { $n++; push @at, $. }
    }
    close $fh;
    is( $n, $allowed{$rel} // 0, "$rel: .json() calls outside window.mgJson" )
        or diag( "lines: @at - use window.mgJson(r) (SM1616)" );
}

done_testing();

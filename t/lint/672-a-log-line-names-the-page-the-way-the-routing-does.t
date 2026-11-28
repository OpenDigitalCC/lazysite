#!/usr/bin/perl
# SM1511: A LOG LINE NAMES THE PAGE THE WAY THE ROUTING PICKS IT, and there is one
# definition of that.
#
# 0.17.6's pool rewrite (`RewriteRule ^ /lazysite-pool [PT,L]`) is not an internal
# redirect, so Apache sets no REDIRECT_URL; the page is in REQUEST_URI. The routing
# already knew (`REDIRECT_URL // REQUEST_URI`) but 84 log calls read REDIRECT_URL
# alone, so on a pooled site every engine line named its page `-`.
#
# THE ONE DEFINITION. `_request_page` in lazysite-processor/request.pm (the render
# path loads no module, ADR 0001) and `request_page` in Lazysite::Util (for the
# modules, Fetch among them) say the same thing; the same brake as t/lint/203.
#
# THE REFUSAL. A log call may not pass `$ENV{REDIRECT_URL} // '-'` as its page
# again: that is the spelling that named a pooled site's pages `-`.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root);

my $root = repo_root();

sub body_of {
    my ( $file, $name ) = @_;
    open my $fh, '<', "$root/$file" or die "$file: $!";
    my @lines = <$fh>;
    close $fh;
    my ( $in, $depth, @body ) = ( 0, 0 );
    for my $l (@lines) {
        if ( !$in && $l =~ /^\s*sub \Q$name\E\b/ ) { $in = 1 }
        next unless $in;
        push @body, $l;
        $depth++ while $l =~ /\{/g;
        $depth-- while $l =~ /\}/g;
        last if $depth <= 0 && @body > 1;
    }
    return join '', @body;
}

my %PAGE = (
    'lazysite-processor/request.pm' => body_of( 'lazysite-processor/request.pm', '_request_page' ),
    'lib/Lazysite/Util.pm'          => body_of( 'lib/Lazysite/Util.pm',          'request_page' ),
);

for my $file ( sort keys %PAGE ) {
    my $b = $PAGE{$file};
    ok( length $b, "$file: the request-page sub was found" ) or next;
    like( $b, qr/\$ENV\{REDIRECT_URL\}.*\$ENV\{REQUEST_URI\}/s,
        "$file: REDIRECT_URL, else REQUEST_URI - as the routing picks" );
    like( $b, qr/s\/\\\?\.\*\\z\/\/s/,
        "$file: the query string is cut off REQUEST_URI, so a token or an address never reaches a log" );
    like( $b, qr/return '-'/, "$file: `-` when the request names no page" );
}

sub norm {
    my ($b) = @_;
    $b =~ s/^\s*#.*$//mg;
    $b =~ s/\bsub\s+_?request_page\b/sub request_page/;
    $b =~ s/\s+/ /g;
    $b =~ s/\A\s+|\s+\z//g;
    return $b;
}
is( norm( $PAGE{'lazysite-processor/request.pm'} ), norm( $PAGE{'lib/Lazysite/Util.pm'} ),
    'the two request-page bodies are the SAME decision, line for line' );

# No log call passes REDIRECT_URL-or-dash as its page, anywhere in the runtime.
my @files = grep { !m{\At/} } split /\0/, `git -C '$root' ls-files -z -- '*.pl' '*.pm'`;
my @bad;
for my $f (@files) {
    open my $fh, '<', "$root/$f" or next;
    my $n = 0;
    while ( my $l = <$fh> ) {
        $n++;
        next if $l =~ /^\s*#/;
        push @bad, "$f:$n" if $l =~ /\$ENV\{REDIRECT_URL\}\s*\/\/\s*['"]-['"]/;
    }
    close $fh;
}
is( scalar @bad, 0, 'no log call names its page with REDIRECT_URL alone' )
    or diag( "  Use _request_page() (the processor) or request_page() (Lazysite::Util):\n  "
        . join( "\n  ", @bad ) );

done_testing;

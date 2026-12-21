#!/usr/bin/perl
# SM1616: the manager's shared JSON helper (mgJson, in the manager layout) turns an answer that is
# not JSON into a message in words - the status and what to do - never the parser's own text.
# Driven under node (t/lib/mgjson-harness.js) with fake responses; the helper's source is cut
# out of the shipped layout, so the test reads what a page gets.
use strict;
use warnings;
use Test::More;
use JSON::PP ();
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root);

my $root   = repo_root();
my $layout = "$root/starter/lazysite/manager/layout.tt";
my $har    = "$root/t/lib/mgjson-harness.js";
my $node   = `sh -c 'command -v node || command -v nodejs' 2>/dev/null`;
chomp $node;
TestHelper::cannot_run('node is needed to drive the helper') unless length $node;
TestHelper::cannot_run("a file the repository ships is missing: $layout") unless -f $layout;
TestHelper::cannot_run("a file the repository ships is missing: $har")    unless -f $har;

my $src = do { open my $fh, '<', $layout or die $!; local $/; <$fh> };
my ($code) = $src =~ /(function mgJsonFailure.*?window\.mgJson = function \(r\) \{.*?\n    \};\n)/s;
ok( defined $code, 'the helper is in the manager layout' ) or die "no helper";

my $dir = tempdir( CLEANUP => 1 );
my $js  = "$dir/helper.js";
open my $o, '>', $js or die $!;
print {$o} $code;
close $o;

my $raw = `$node $har $js 2>&1`;
my %r   = $raw =~ /^\{/ ? %{ _decode($raw) } : ();
sub _decode { require JSON::PP; return JSON::PP::decode_json( $_[0] ) }
ok( scalar keys %r, 'the harness ran' ) or diag($raw);

is( $r{json_ok}{value}{n}, 3, 'a JSON success is returned as before' );
is( $r{json_error}{value}{error}, 'no', 'a JSON error body is returned as before, for the page to show' );
is( $r{json_no_ctype}{value}{ok}, 1, 'a JSON body without a content type is still read (guarded parse)' );

is( $r{scalar_noct}{value}, JSON::PP::true, 'a scalar body with no content type is still read' );
is( $r{scalar_text}{value}, 5, 'a scalar body as text/plain is still read' );
is( $r{bom_json}{value}{ok}, 1, 'a BOM-prefixed JSON body is read' );
like( $r{empty_204}{error} // '', qr/empty answer \(204\)/, 'a 204 with no body says the answer was empty' );
like( $r{html_500_pw}{error} // '', qr/error page \(500\)/, 'a 500 page with a password field names the status' );
unlike( $r{html_500_pw}{error} // '', qr/sign in/, 'and does not say to sign in' );

like( $r{html_504}{error} // '', qr/\(504\)/, 'an HTML 504 names the status' );
like( $r{html_504}{error} // '', qr/took too long.*may still be running/s,
    'and says the request may still be running' );
like( $r{html_502}{error} // '', qr/error page \(502\).*Try again.*server log/s,
    'an HTML 502 names the status and what to do' );
like( $r{html_500}{error} // '', qr/error page \(500\)/, 'a 500 page names the status' );
like( $r{empty_200}{error} // '', qr/empty answer \(200\)/, 'an empty body is said to be empty' );
like( $r{empty_504}{error} // '', qr/\(504\)/, 'an empty 504 still names the status' );
like( $r{signin_html}{error} // '', qr/sign in again/, 'a sign-in page says to sign in again' );
like( $r{expired_401}{error} // '', qr/sign in again/, 'a 401 says to sign in again' );
is( $r{html_502}{status}, 502, 'the error carries the status for a caller that wants it' );
like( $r{json_bad_body}{error} // '', qr/not data \(200\)/, 'JSON content type with a broken body is reported' );

for my $k ( grep { exists $r{$_}{error} } sort keys %r ) {
    unlike( $r{$k}{error}, qr/Unexpected token|JSON\.parse|unexpected character|<html|<!doctype/i,
        "$k: the parser's text and the page's markup never reach the operator" );
}

done_testing();

#!/usr/bin/perl
# SM414: SEARCH RESULTS ARE IN THE HTML THE SERVER SENDS.
#
# /search-results?q=... used to be byte-identical for a real query and a
# nonsense one: the page never read q, and an inline script fetched the whole
# search index and filtered it in the browser. A crawler and a visitor without
# JavaScript saw an empty shell.
#
# The shipped starter page now binds `results: scan:... match=q`, and the engine
# scores the pages for the query it was asked.
#
# THE ASSERTION SHAPE IS THE FILING'S OWN LESSON: compare the real query's body
# with the nonsense query's body. A check that the body "matches /authoring/"
# passes on the navigation menu.
use strict;
use warnings;
use utf8;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use Encode     qw(decode encode);
use File::Copy qw(copy);
use File::Find ();
use TestHelper qw(setup_minimal_site run_processor site_tempdir repo_root);

binmode Test::More->builder->$_, ':encoding(UTF-8)'
    for qw(output failure_output todo_output);

my $ROOT    = repo_root();
my $docroot = site_tempdir();
setup_minimal_site($docroot);
copy( "$ROOT/starter/search-results.md", "$docroot/search-results.md" ) or die "copy: $!";

sub page {
    my ( $name, $fm, $body ) = @_;
    open my $fh, '>:utf8', "$docroot/$name.md" or die $!;
    print {$fh} "---\n$fm---\n$body\n";
    close $fh;
}

page( 'guide',   "title: Gardening guide\nsubtitle: Soil and seeds\ntags:\n  - plants\n", "How to prepare a bed for planting." );
page( 'notes',   "title: Notes\n", "A long note about the gardening year, mostly about weather." );
page( 'hidden',  "title: Gardening secrets\nsearch: false\n", "Gardening that is kept out of search." );
page( 'cafe',    "title: Café menu\n", "Crème brûlée and 日本 tea." );
page( 'markup',  "title: Markup\n", "See [the gardening link](/elsewhere) and `code` here." );

sub count_files {
    my $n = 0;
    File::Find::find( { wanted => sub { $n++ if -f $_ }, no_chdir => 1 }, "$docroot/lazysite" );
    return $n;
}

sub fetch {
    my ($qs) = @_;
    my $out = run_processor( $docroot, '/search-results', QUERY_STRING => $qs ) // '';
    my ( $head, $body ) = split /\r?\n\r?\n/, $out, 2;
    return decode( 'UTF-8', $body // '' );
}

sub results_of {
    my ($html) = @_;
    my ($s) = $html =~ m{<div id="search-results">(.*?)</div>\s*</div>}s;
    return $s // '';
}

sub status_of {
    my ($html) = @_;
    my ($s) = $html =~ m{<div id="search-status">(.*?)</div>}s;
    return $s // '';
}

# --- the differential: a real query and a nonsense one are different pages ---
my $real  = fetch('q=gardening');
my $none  = fetch('q=zzzznonsensezzzz');
isnt( $real, $none, 'a real query and a nonsense one are different bodies' );
like( results_of($real), qr{<a href="/guide">Gardening guide</a>}, 'the matching page is a link in the HTML' );
like( results_of($real), qr{<a href="/notes">Notes</a>},           'a body match is listed' );
unlike( results_of($real), qr{Gardening secrets}, 'a page with search: false is not listed' );
is( results_of($none) =~ /search-result/ ? 1 : 0, 0, 'the nonsense query lists nothing' );
like( status_of($none), qr/No results for "zzzznonsensezzzz"/, 'and says so' );
like( status_of($real), qr/^\s*3 results for "gardening"/, 'the count is stated' );

# title (10) outranks subtitle/tag, which outrank a body-only match
my @order = results_of($real) =~ m{<h2><a href="([^"]+)"}g;
is( $order[0], '/guide', 'the best match is first' );

# the snippet is plain text around the hit, markup stripped
like( results_of($real), qr{<p class="search-excerpt">[^<]*gardening link[^<]*</p>}, 'the snippet is plain text' );
unlike( results_of($real), qr{\]\(/elsewhere\)}, 'Markdown link syntax is stripped from the snippet' );

# non-ASCII
like( results_of( fetch( 'q=' . enc('brûlée') ) ), qr{href="/cafe"}, 'a non-ASCII term finds its page' );
like( results_of( fetch( 'q=' . enc('日本') ) ),   qr{href="/cafe"}, 'a CJK term finds its page' );

sub enc { my $b = encode( 'UTF-8', shift ); $b =~ s/([^A-Za-z0-9\-_.~])/sprintf('%%%02X', ord $1)/ge; return $b }

# --- no term ---
like( status_of( fetch('') ),    qr/No search term provided/, 'no query says so' );
like( status_of( fetch('q=') ),  qr/No search term provided/, 'an empty query says so' );
like( status_of( fetch('q=%20%20') ), qr/No search term provided/, 'a blank query says so' );

# --- a hostile term is escaped, and is plain text to the matcher ---
my $hostile = fetch( 'q=' . enc('<script>alert(1)</script>') );
unlike( $hostile, qr{<script>alert\(1\)</script>}, 'a script in the term is not echoed' );
like( status_of($hostile), qr/No results for/, 'and is an ordinary search' );
my $tmpl = fetch( 'q=' . enc('[% 7 * 7 %]') );
unlike( status_of($tmpl), qr/\b49\b/, 'template syntax in the term is not run' );
my $re = fetch( 'q=' . enc('.*') );
is( results_of($re) =~ /search-result/ ? 1 : 0, 0, 'a regular expression is matched as text' );
my $re2 = fetch( 'q=' . enc('(((') );
like( status_of($re2), qr/No results/, 'an unbalanced pattern is only text' );

# --- the bounds ---
my $long = fetch( 'q=' . ( 'a' x 201 ) );
like( status_of($long), qr/Search not run: the search term is longer than 200 characters/, 'a term over 200 characters is refused, and says so' );
is( results_of($long) =~ /search-result/ ? 1 : 0, 0, 'and lists nothing' );
my $edge = fetch( 'q=' . ( 'a' x 200 ) );
unlike( status_of($edge), qr/Search not run/, 'a term of 200 characters is searched' );
my $many = fetch( 'q=' . join( '+', map {"w$_"} 1 .. 9 ) );
like( status_of($many), qr/Search not run: the search has more than 8 words/, 'nine words are refused, and it says so' );
unlike( status_of( fetch( 'q=' . join( '+', map {"w$_"} 1 .. 8 ) ) ), qr/Search not run/, 'eight words are searched' );

# --- the page cache ---
# The page with no query is cached once, as it was; a query is never written
# to the cache, so no number of distinct queries can grow it.
fetch('');
my $before = count_files();
fetch("q=distinct$_") for 1 .. 12;
fetch('q=gardening');
is( count_files(), $before, 'twelve distinct queries and a real one add nothing to the cache' );
like( status_of( fetch('') ), qr/No search term provided/, 'the cached query-free page is still the query-free page' );
like( results_of( fetch('q=gardening') ), qr{href="/guide"}, 'and a query is still answered live beside it' );

done_testing;

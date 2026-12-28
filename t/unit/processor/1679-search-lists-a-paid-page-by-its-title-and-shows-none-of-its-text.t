#!/usr/bin/perl
# SM1672 (ruled 28 December 2026, "list, no excerpt"): A PAGE MARKED `payment: required`
# STILL APPEARS IN THE SITE'S SEARCH, WITH ITS TITLE, SUBTITLE AND DATE, SO IT CAN BE
# FOUND AND BOUGHT. NO TEXT OF ITS BODY IS SHOWN TO A CALLER WHO HAS NOT PAID.
#
# Run through the engine as the search tests run it (the starter's /search-results and
# /search-index, copied into a temporary site):
#   - a paid page whose body alone holds a word is NOT found by that word, so a match
#     cannot reveal what the body holds; nor by a word that only a body heading holds;
#   - it is found by a word of its title, of its subtitle and of its tags, and the answer
#     carries its title, subtitle and date and no text of its body anywhere;
#   - an ordinary page is unchanged: found by a body word, with its excerpt;
#   - /search-index (a scan of every searchable page, the same fields) holds no body text
#     of the paid page, and the ordinary page's excerpt is still there;
#   - a caller who sends the payment proof the engine reads is shown no excerpt either (the
#     scan has no payment check of its own, and builds none).
use strict;
use warnings;
use Test::More;
use File::Copy qw(copy);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(setup_minimal_site run_processor site_tempdir repo_root);

my $ROOT = repo_root();
my $d    = site_tempdir();
setup_minimal_site($d);
copy( "$ROOT/starter/search-results.md", "$d/search-results.md" ) or die "copy: $!";
copy( "$ROOT/starter/search-index.md",   "$d/search-index.md" )   or die "copy: $!";

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

spit( "$d/paid.md", <<'MD' );
---
title: Almanac of the Year
subtitle: A guide for buyers
date: 2026-11-05
tags:
  - heron
payment: required
payment_amount: 0.05
payment_currency: USD
payment_network: base
payment_address: 0x0000000000000000000000000000000000000000
---

The quokka lives behind the payment.

## Wombat chapter

Secret prose about the quokka and the wombat.
MD
spit( "$d/open.md", "---\ntitle: Open Notes\nsubtitle: Free to read\ndate: 2026-10-01\n---\n\nThe quokka lives in the open.\n" );

sub search { my ( $q, %env ) = @_; return run_processor( $d, '/search-results', QUERY_STRING => "q=$q", %env ) // '' }
sub hit_urls { my ($o) = @_; return [ $o =~ m{<article class="search-result">\s*<h2><a href="([^"]*)"}g ] }

subtest 'a body word alone does not find the paid page' => sub {
    my $o = search('quokka');
    is_deeply( hit_urls($o), ['/open'], 'only the ordinary page is found by a body word' ) or diag $o;
    like( $o, qr{<p class="search-excerpt">[^<]*quokka lives in the open}, 'and it shows its excerpt, as before' );
    unlike( $o, qr/behind the payment|Secret prose/, 'none of the paid page text is in the answer' );
    my $w = search('wombat');
    is_deeply( hit_urls($w), [], 'a word only a body heading holds finds nothing' ) or diag $w;
};

subtest 'a title, subtitle or tag word finds it, with no body text' => sub {
    for my $q (qw(almanac buyers heron)) {
        my $o = search($q);
        is_deeply( hit_urls($o), ['/paid'], "'$q' finds the paid page" ) or diag $o;
        like( $o, qr{Almanac of the Year}, "'$q': its title is shown" );
        like( $o, qr{<p class="search-subtitle">A guide for buyers</p>}, "'$q': its subtitle is shown" );
        like( $o, qr{<time class="search-date">2026-11-05</time>},       "'$q': its date is shown" );
        unlike( $o, qr/<p class="search-excerpt">/,                    "'$q': no excerpt is cut" );
        unlike( $o, qr/quokka|wombat|Wombat|behind the payment|Secret prose/, "'$q': no text of its body is anywhere in the answer" );
    }
};

subtest 'the search index carries no body text of the paid page' => sub {
    my $o = run_processor( $d, '/search-index' ) // '';
    like( $o, qr{"title"\s*:\s*"Almanac of the Year"}, 'the paid page is listed by its title' );
    like( $o, qr{"subtitle"\s*:\s*"A guide for buyers"}, 'and its subtitle' );
    unlike( $o, qr/behind the payment|Secret prose|wombat|Wombat/, 'no text of its body is in the index' );
    like( $o, qr/The quokka lives in the open/, 'the ordinary page keeps its excerpt' );
};

subtest 'a caller sending the payment proof is shown no excerpt either' => sub {
    my $o = search( 'almanac', HTTP_X_PAYMENT_VERIFIED => '1', HTTP_X_PAYMENT_PAYER => '0xabc' );
    is_deeply( hit_urls($o), ['/paid'], 'the paid page is listed' ) or diag $o;
    unlike( $o, qr/<p class="search-excerpt">|quokka|behind the payment/, 'with no excerpt: the scan builds no payment check of its own' );
    my $b = search( 'quokka', HTTP_X_PAYMENT_VERIFIED => '1' );
    is_deeply( hit_urls($b), ['/open'], 'and a body word still does not find it' );
};

done_testing;

#!/usr/bin/perl
# SM1669: AN LLMS.TXT LINK IS WHOLE WHEN THE PAGE FILE'S NAME HOLDS A SPACE OR A BRACKET.
#
# Held here:
#   * a page file named with a space, `(`, `)`, `<`, `>`, `"`, `#`, `?`, `%`, `&`,
#     a backslash or a non-ASCII letter gives one entry whose address holds
#     only characters a Markdown link's parentheses carry unchanged;
#   * that address, percent-decoded, is the page's source address: the engine
#     answers it with the page's Markdown. Not asked for a name holding `<`,
#     `>`, `"` or a backslash, which the engine answers no request for
#     (sanitise_uri), nor for `?`, which this harness reads as a query;
#   * a page with a plain name, and an index page, link as before;
#   * the page's `url` still reaches a site's own template as written, and a
#     page's own `src_link:` key does not replace the computed one.
use strict;
use warnings;
use utf8;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use File::Copy     qw(copy);
use FindBin;
use lib "$FindBin::Bin/../../lib", "$FindBin::Bin/../../../lib";
use TestHelper qw(setup_test_site site_tempdir run_processor repo_root);

binmode Test::More->builder->$_, ':utf8' for qw(output failure_output todo_output);

sub spit {
    my ( $p, $t ) = @_;
    my $bytes = $p;
    utf8::encode($bytes);
    make_path( dirname($bytes) );
    open my $fh, '>:utf8', $bytes or die "$p: $!";
    print {$fh} $t;
    close $fh;
    return;
}

sub body { my ($o) = @_; $o =~ s/\A.*?\r?\n\r?\n//s; return $o }

sub unescape {
    my ($s) = @_;
    $s =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
    return $s;
}

my $root = repo_root();

sub site {
    my $d = site_tempdir();
    setup_test_site($d);
    make_path("$d/lazysite/templates/registries");
    copy( "$root/starter/lazysite/templates/registries/llms.txt.tt", "$d/lazysite/templates/registries/llms.txt.tt" )
        or die $!;
    return $d;
}

# name of the file (no .md) => the address the entry must carry.
my %want = (
    'two words'  => 'two%20words.md',
    'a(b)c'      => 'a%28b%29c.md',
    'c<d>e'      => 'c%3Cd%3Ee.md',
    'q"r'        => 'q%22r.md',
    'h#i'        => 'h%23i.md',
    'j?k'        => 'j%3Fk.md',
    'p%20q'      => 'p%2520q.md',
    'b\\s'       => 'b%5Cs.md',
    'sq[x]'      => 'sq%5Bx%5D.md',
    "caf\x{e9}"  => 'caf%C3%A9.md',
    'plain-name' => 'plain-name.md',
    'a&b=c,d'    => 'a%26b=c,d.md',
    'x&amp;y'    => 'x%26amp;y.md',
);

my $d = site();
my %title;
my $n = 0;
for my $name ( sort keys %want ) {
    $title{$name} = 'Page' . ++$n . 'x';
    spit( "$d/$name.md", "---\ntitle: $title{$name}\n---\nBody of $title{$name}\n" );
}
spit( "$d/sub dir/index.md", "---\ntitle: Folderhome\n---\nF\n" );

my $txt = body( run_processor( $d, '/llms.txt' ) );
utf8::decode($txt);
my @entries = grep { /\A- \[/ } split /\n/, $txt;

subtest 'each page has one entry, whose address is whole' => sub {
    for my $name ( sort keys %want ) {
        my @l = grep { /\A- \[\Q$title{$name}\E\]/ } @entries;
        is( scalar(@l), 1, "$name: one entry" ) or diag($txt);
        is( $l[0], "- [$title{$name}](http://localhost/$want{$name})", "$name: the address" );
    }
    my ($f) = grep { /\A- \[Folderhome\]/ } @entries;
    is( $f, '- [Folderhome](http://localhost/sub%20dir/index.md)', 'an index page in a folder named with a space' );
};

subtest 'no address holds a character that ends or breaks a Markdown link' => sub {
    for my $l (@entries) {
        my ($addr) = $l =~ m{\A- \[[^\]]*\]\((.*)\)\z};
        ok( defined $addr, 'the line is one link and nothing else' ) or diag($l);
        unlike( $addr // '', qr{[^A-Za-z0-9\-._~/:!\$'*+,;=\@%]}, 'only characters a link carries unchanged' ) or diag($l);
    }
};

subtest 'the address, decoded, is answered with the page\'s Markdown' => sub {
    for my $name ( grep { !/[<>"\\?]/ } sort keys %want ) {
        my $path = '/' . unescape( $want{$name} );
        my $o    = run_processor( $d, $path );
        like( $o, qr{Body of \Q$title{$name}\E}, "$name: the source is served" ) or diag( substr( $o, 0, 300 ) );
    }
};

subtest 'a site\'s own template still reads the url as written, and a page\'s own src_link key loses' => sub {
    my $own = site();
    spit( "$own/two words.md", "---\ntitle: Raw\nsrc_link: mine\n---\nR\n" );
    spit( "$own/lazysite/templates/registries/llms.txt.tt",
        "[% FOREACH page IN pages %]ROW [% page.url %]|[% page.src_link %]\n[% END %]" );
    my $o = body( run_processor( $own, '/llms.txt' ) );
    like( $o, qr{^ROW /two words\|/two%20words\.md$}m, 'url as written; src_link computed' ) or diag($o);
    like( $o, qr{^ROW /\|/index\.md$}m, 'the home page\'s source is index.md' ) or diag($o);
};

done_testing;

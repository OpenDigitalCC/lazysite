#!/usr/bin/perl
# SM1669: THE SHIPPED REGISTRY TEMPLATES WRITE A PAGE'S VALUES CLEANED AND ESCAPED.
#
# Held here:
#   * a title holding `](http://other.example/)` gives one entry, whose link is
#     the page's own address; `[` and `]` in a title give a line with one link;
#   * a description with a carriage return, a Unicode line separator, a NEL or a
#     vertical tab gives no extra line, and no control character reaches the file;
#   * a description keeps its brackets (it is outside the link) and is cut at 500,
#     a title at 200;
#   * a page file named with `&`, `<`, `>` or `"` gives a sitemap whose `&` is
#     only ever `&amp;` (or another of the five entities) and whose <loc> holds
#     no `<`, `>` or `"`;
#   * the page's own `title` and `meta_desc` still reach a site's own template as
#     written, and a page's own `title_line:` key does not replace the computed one.
# No XML parser is used by any test in this tree, so well-formedness is checked
# from the escaped text itself: every `&` begins one of the five entities and a
# <loc> value holds no `<`, `>` or `"`.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use File::Copy     qw(copy);
use FindBin;
use lib "$FindBin::Bin/../../lib", "$FindBin::Bin/../../../lib";
use TestHelper qw(setup_test_site site_tempdir run_processor repo_root);

sub spit {
    my ( $p, $t ) = @_;
    make_path( dirname($p) );
    open my $fh, '>:utf8', $p or die "$p: $!";
    print {$fh} $t;
    close $fh;
    return;
}

sub body { my ($o) = @_; $o =~ s/\A.*?\r?\n\r?\n//s; return $o }

my $root = repo_root();

sub site {
    my $d = site_tempdir();
    setup_test_site($d);
    make_path("$d/lazysite/templates/registries");
    for my $n (qw(sitemap.xml llms.txt)) {
        copy( "$root/starter/lazysite/templates/registries/$n.tt", "$d/lazysite/templates/registries/$n.tt" )
            or die $!;
    }
    return $d;
}

my $d = site();
spit( "$d/link.md", "---\ntitle: \"Click](http://other.example/) now\"\n---\nL\n" );
spit( "$d/brk.md",  "---\ntitle: \"A [b] c\"\n---\nB\n" );
spit( "$d/ctl.md",
    "---\ntitle: \"Ctl\x{2028}title\"\nmeta_desc: \"D\r- [Forged](http://evil.example/)\x{2028}more\x{85}and\x{0B}end\"\n---\nC\n" );
spit( "$d/bslash.md", "---\ntitle: Ends in slash\\\n---\nB\n" );
spit( "$d/tick.md",   "---\ntitle: A `code` b\n---\nT\n" );
spit( "$d/auto.md",   "---\ntitle: <http://other.example/>\n---\nA\n" );
spit( "$d/cut.md",    "---\ntitle: \"" . ( 'T' x 199 ) . " UUUUU\"\n---\nC\n" );
spit( "$d/descmd.md", "---\ntitle: Descmd\nmeta_desc: \"x\\y `z` w\"\n---\nD\n" );
spit( "$d/dbrk.md", "---\ntitle: Dbrk\nmeta_desc: \"see [the page](http://localhost/x) here\"\n---\nD\n" );
spit( "$d/sub.md", "---\ntitle: Sub\nsubtitle: \"Fallback\rline\"\n---\nS\n" );
spit( "$d/long.md", "---\ntitle: \"" . ( 'T' x 300 ) . "\"\nmeta_desc: \"" . ( 'd' x 600 ) . "\"\n---\nL\n" );
spit( "$d/a&b.md",  "---\ntitle: Amp\n---\nA\n" );
spit( "$d/c<d.md",  "---\ntitle: Lt\n---\nA\n" );
spit( "$d/g>h.md",  "---\ntitle: Gt\n---\nA\n" );
spit( "$d/e\"f.md", "---\ntitle: Quote\n---\nA\n" );

my $txt = body( run_processor( $d, '/llms.txt' ) );
my $map = body( run_processor( $d, '/sitemap.xml' ) );

subtest 'a title that closes the link early is one entry, linking to the page itself' => sub {
    my @l = grep { /link\.md/ } split /\n/, $txt;
    is( scalar(@l), 1, 'one line names the page' ) or diag($txt);
    like( $l[0], qr{\A- \[Click\(http://other\.example/\) now\]\(http://localhost/link\.md\)\z}, 'the link is the page\'s own address' );
    my $n = () = $l[0] =~ m{\]\(}g;
    is( $n, 1, 'one `](` in the line' );
    unlike( $txt, qr{\]\(http://other\.example}, 'no entry links to the other address' );
};

subtest 'brackets in a title leave a line with exactly one link' => sub {
    my ($l) = grep { /brk\.md/ } split /\n/, $txt;
    is( $l, '- [A b c](http://localhost/brk.md)', 'the brackets are gone' );
    my $open = () = $l =~ m{\[}g;
    my $join = () = $l =~ m{\]\(}g;
    is_deeply( [ $open, $join ], [ 1, 1 ], 'exactly one `[` and one `](`' );
};

subtest 'a description with a line break of any kind adds no line' => sub {
    my @all   = split /\n/, $txt, -1;
    my @entry = grep { /\A- \[/ } @all;
    my @ctl   = grep { /ctl\.md/ } @all;
    is( scalar(@ctl), 1, 'one line for the page' );
    like( $ctl[0], qr{\A- \[Ctl title\]\(http://localhost/ctl\.md\): D - \[Forged\]\(http://evil\.example/\) more and end\z},
        'the break characters are one space each' )
        or diag( $ctl[0] );
    unlike( $txt, qr{^- \[Forged\]}m, 'the forged entry does not start a line' );
    my $pages = () = $txt =~ m{\]\(http://localhost/[^)]*\.md\)}g;
    is( scalar(@entry), $pages, 'every entry line is a page of the site' );
    unlike( $txt, qr{[\r\x{0B}\x{85}\x{2028}\x{2029}]}, 'no line-break character is in the file' );
};

subtest 'a backslash, a backtick or an angle-bracket autolink in a title cannot change the link' => sub {
    my %want = (
        bslash => '- [Ends in slash](http://localhost/bslash.md)',
        tick   => '- [A code b](http://localhost/tick.md)',
        auto   => '- [http://other.example/](http://localhost/auto.md)',
    );
    for my $p ( sort keys %want ) {
        my @l = grep { /\Q$p\E\.md/ } split /\n/, $txt;
        is( scalar(@l), 1,         "$p: one entry" );
        is( $l[0],      $want{$p}, "$p: cleaned" );
        my $n = () = ( $l[0] // '' ) =~ m{\]\(}g;
        is( $n, 1, "$p: one link" );
        like( $l[0] // '', qr{\]\(http://localhost/\Q$p\E\.md\)\z}, "$p: the link is the page's own address" );
    }
    my ($cut) = grep { /cut\.md/ } split /\n/, $txt;
    is( $cut, '- [' . ( 'T' x 199 ) . '](http://localhost/cut.md)', 'a title cut at 200 has no trailing space' );
    like( $txt, qr{^- \[Descmd\]\(http://localhost/descmd\.md\): xy z w$}m, 'a description loses its backslash and backticks' );
};

subtest 'a description keeps its brackets and is cut at 500; a title is cut at 200' => sub {
    like( $txt, qr{: see \[the page\]\(http://localhost/x\) here$}m, 'brackets kept in a description' );
    my ($l) = grep { /long\.md/ } split /\n/, $txt;
    like( $l, qr{\A- \[T{200}\]\(http://localhost/long\.md\): d{500}\z}, 'title 200, description 500' );
    like( $txt, qr{^- \[Sub\]\(http://localhost/sub\.md\): Fallback line$}m, 'the subtitle fallback is cleaned too' );
};

subtest 'the sitemap writes an address escaped' => sub {
    my @locs = ( $map =~ m{<loc>(.*?)</loc>}sg );
    ok( scalar(@locs) >= 9, 'every page has a <loc> (' . scalar(@locs) . ')' );
    like( $map, qr{<loc>http://localhost/a&amp;b</loc>},  '& is &amp;' );
    like( $map, qr{<loc>http://localhost/c&lt;d</loc>},   '< is &lt;' );
    like( $map, qr{<loc>http://localhost/g&gt;h</loc>},   '> is &gt;' );
    like( $map, qr{<loc>http://localhost/e&quot;f</loc>}, '" is &quot;' );
    is( scalar( grep { /[<>"]/ } @locs ), 0, 'no <loc> holds a raw <, > or "' );
    ( my $rest = $map ) =~ s/&(?:amp|lt|gt|quot|apos|#\d+);//g;
    unlike( $rest, qr{&}, 'every & begins an entity' );
    my $open  = () = $map =~ m{<url>}g;
    my $close = () = $map =~ m{</url>}g;
    is( $open, $close, '<url> elements balance' );
};

subtest 'a site\'s own template still reads the raw values, and the new fields are named so no page key replaces them' => sub {
    my $own = site();
    spit( "$own/raw.md", "---\ntitle: \"Click](http://other.example/) now\"\nmeta_desc: \"a\rb\"\n---\nR\n" );
    spit( "$own/keyed.md", "---\ntitle: Real [x]\ntitle_line: mine\ndesc_line: also mine\nmeta_desc: Real desc\n---\nK\n" );
    spit( "$own/lazysite/templates/registries/llms.txt.tt",
        "[% FOREACH page IN pages %]ROW [% page.url %]|[% page.title %]|[% page.title_line %]|[% page.meta_desc.length %]|[% page.desc_line %]\n[% END %]" );
    my $o = body( run_processor( $own, '/llms.txt' ) );
    like( $o, qr{^ROW /raw\|Click\]\(http://other\.example/\) now\|Click\(http://other\.example/\) now\|3\|a b$}m,
        'title and meta_desc as written (3 characters, with the CR); the cleaned fields beside them' )
        or diag($o);
    like( $o, qr{^ROW /keyed\|Real \[x\]\|Real x\|9\|Real desc$}m, 'a page\'s own title_line: and desc_line: keys do not replace the computed ones' )
        or diag($o);
};

subtest 'an alternate link\'s hreflang and href are written escaped' => sub {
    my $a = site_tempdir();
    make_path( "$a/lazysite/templates/registries", "$a/sites/en", "$a/sites/de" );
    copy( "$root/starter/lazysite/templates/registries/sitemap.xml.tt", "$a/lazysite/templates/registries/sitemap.xml.tt" )
        or die $!;
    spit( "$a/lazysite/lazysite.conf",
        "site_name: T\nlang: en\nlang_group: providers\nsite_url: https://en.example\ncontent_root: sites/en\n"
            . "alias_hosts: de.example\nalias.de.example.lang: d\"e&f\nalias.de.example.lang_group: providers\n"
            . "alias.de.example.site_url: https://de.example\nalias.de.example.content_root: sites/de\n" );
    for my $r (qw(en de)) {
        spit( "$a/sites/$r/a&b.md", "---\ntitle: ab\nregister:\n  - sitemap.xml\n---\nB\n" );
        spit( "$a/sites/$r/index.md", "---\ntitle: home\n---\nH\n" );
    }
    my $x = body( run_processor( $a, '/sitemap.xml', HTTP_HOST => 'en.example' ) );
    like( $x, qr{<loc>https://en\.example/a&amp;b</loc>}, 'the page\'s <loc> is escaped' ) or diag($x);
    like( $x, qr{<xhtml:link rel="alternate" hreflang="d&quot;e&amp;f" href="https://de\.example/a&amp;b"/>},
        'a lang with " and & and a url with & are escaped in hreflang and href' )
        or diag($x);
    my @attr = ( $x =~ m{<xhtml:link [^>]*>}g );
    ok( scalar(@attr) >= 2, 'the alternates are there' );
    is( scalar( grep { /="[^"]*"[^ >\/]/ } @attr ), 0, 'no attribute is closed early' );
};

done_testing;

#!/usr/bin/perl
# SM1665: THE SITEMAP CARRIES <lastmod>, AND llms.txt CARRIES A PAGE'S DATE AND
# AUTHOR.
#
# Held here:
#   * the sitemap writes <lastmod> in W3C form (YYYY-MM-DD) for a page, and it is
#     the page's modified date - the value its own page_modified_iso has;
#   * llms.txt carries no internal reference ("SM825") and does not call every
#     site "documentation";
#   * a page with a date and an author shows both, one without shows neither
#     (the file's mtime is NOT shown as a date: `date:` was never written);
#   * dated pages come first, newest first, then the undated in their order;
#   * an author holding a line break and a list item is one line, not a second
#     entry; a `date: yesterday` is undated;
#   * a site's own template still wins - nothing is forced on it.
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
    my (%o) = @_;
    my $d = site_tempdir();
    setup_test_site($d);
    make_path("$d/lazysite/templates/registries");
    for my $n (qw(sitemap.xml llms.txt)) {
        copy( "$root/starter/lazysite/templates/registries/$n.tt", "$d/lazysite/templates/registries/$n.tt" )
            or die $!;
    }
    open my $cf, '>>', "$d/lazysite/lazysite.conf" or die $!;
    print {$cf} "site_name: Field Notes\n";
    close $cf;

    spit( "$d/zeta.md",   "---\ntitle: Zeta undated\n---\nZ\n" );
    spit( "$d/old.md",    "---\ntitle: Old post\ndate: 2024-03-09\nauthor: Ada Lovelace\n---\nO\n" );
    spit( "$d/new.md",    "---\ntitle: New post\ndate: 2026-12-01\nauthor: Grace Hopper\n---\nN\n" );
    spit( "$d/mid.md",    "---\ntitle: Mid post\ndate: 2025-06-15\n---\nM\n" );
    spit( "$d/alpha.md",  "---\ntitle: Alpha undated\nauthor: Only Author\n---\nA\n" );
    spit( "$d/when.md",   "---\ntitle: Vague date\ndate: yesterday\n---\nV\n" );
    # An author with a line break and a list item in it. The front-matter reader
    # splits on "\n", so the breaks that reach a value are the others: a carriage
    # return, and the Unicode line separator.
    spit( "$d/forge.md",
        "---\ntitle: Forger\nauthor: \"Eve\r- [Forged entry](http://evil.example/x)\"\n---\nF\n" );
    spit( "$d/forge2.md",
        "---\ntitle: Forger two\nauthor: \"Mallory\x{2028}- [Second forgery](http://evil.example/y)\"\n---\nF\n" );

    # A date that is not one: month 13 and day 00.
    spit( "$d/badmonth.md", "---\ntitle: Bad month\ndate: 2026-13-45\n---\nB\n" );
    spit( "$d/badday.md",   "---\ntitle: Bad day\ndate: 2026-12-00\n---\nB\n" );
    # An author with format characters, brackets and a no-break space.
    spit( "$d/marks.md",
        "---\ntitle: Marks\nauthor: \"Ad\x{200B}a\x{200D}\x{FEFF}\x{202E} [link](http://evil.example)\x{A0}end\"\n---\nM\n" );

    # A known modified date for one page.
    my $when = 1735732800;    # 2025-01-01 12:00:00 UTC; the same local day in any zone
    utime $when, $when, "$d/old.md" or die $!;
    return ( $d, $when );
}

my ( $d, $when ) = site();
my @t     = localtime($when);
my $local = sprintf( '%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3] );

my $map = body( run_processor( $d, '/sitemap.xml' ) );
my $txt = body( run_processor( $d, '/llms.txt' ) );

subtest 'the sitemap carries <lastmod> in W3C form, the page\'s modified date' => sub {
    like( $map, qr{<loc>http://localhost/old</loc>\s*<lastmod>\Q$local\E</lastmod>}, 'the page\'s mtime, as YYYY-MM-DD' );
    my @all = ( $map =~ m{<lastmod>([^<]*)</lastmod>}g );
    ok( scalar(@all) >= 8, 'every page has one (' . scalar(@all) . ')' ) or diag($map);
    is( scalar( grep { !/\A\d{4}-\d{2}-\d{2}\z/ } @all ), 0, 'each is W3C date form' );
    my @urls = ( $map =~ m{<loc>}g );
    is( scalar(@all), scalar(@urls), 'one <lastmod> per <loc>; no page was added' );
    unlike( $map, qr{<lastmod>\s*</lastmod>}, 'no empty one' );
};

subtest 'llms.txt: no internal reference, and not "documentation" for every site' => sub {
    unlike( $txt, qr{SM\d+}, 'no SMnnn reference in the public text' );
    unlike( $txt, qr{documentation and site pages}, 'the opening line is not about documentation' );
    like( $txt, qr{^> The pages of Field Notes\.}m, 'it names the site' );
};

subtest 'llms.txt: a date and an author show where the page has them' => sub {
    like( $txt, qr{^- \[New post\]\(http://localhost/new\.md\) \(2026-12-01, by Grace Hopper\)$}m, 'date and author' );
    like( $txt, qr{^- \[Mid post\]\(http://localhost/mid\.md\) \(2025-06-15\)$}m,                  'date alone' );
    like( $txt, qr{^- \[Alpha undated\]\(http://localhost/alpha\.md\) \(by Only Author\)$}m,       'author alone' );
    like( $txt, qr{^- \[Zeta undated\]\(http://localhost/zeta\.md\)$}m,                            'neither: as before, no mtime shown' );
};

subtest 'llms.txt: dated pages newest first, then the undated in their order' => sub {
    my @titles = ( $txt =~ m{^- \[([^\]]+)\]\(}mg );
    my @dated  = grep { /post\z/ } @titles;
    is_deeply( [ @titles[ 0 .. 2 ] ], [ 'New post', 'Mid post', 'Old post' ], 'the dated pages lead, newest first' )
        or diag("@titles");
    my @rest = @titles[ 3 .. $#titles ];
    my @idx  = map { my $t = $_; ( grep { $rest[$_] eq $t } 0 .. $#rest )[0] } ( 'Alpha undated', 'Vague date', 'Zeta undated' );
    ok( ( grep { !defined } @idx ) == 0, 'the undated pages follow' ) or diag("@titles");
    is_deeply( [ sort { $a <=> $b } @idx ], \@idx, 'in the order the list had them (alpha, when, zeta by file name)' )
        or diag("@titles");
};

subtest 'llms.txt: a value from front matter cannot forge an entry' => sub {
    my @entries = ( $txt =~ m{^- \[}mg );
    unlike( $txt, qr{^- \[(?:Forged entry|Second forgery)\]}m, 'no forged entry starts a line' );
    unlike( $txt, qr{^\s*- \[Forged}m, 'not indented either' );
    like( $txt, qr{^- \[Forger\]\(http://localhost/forge\.md\) \(by Eve - Forged entry\(http://evil\.example/x\)\)$}m,
        'a carriage return in an author stays on its own entry\'s line' );
    like( $txt, qr{^- \[Forger two\]\(http://localhost/forge2\.md\) \(by Mallory - Second forgery\(http://evil\.example/y\)\)$}m,
        'and so does a Unicode line separator' );
    unlike( $txt, qr{[\r\x{2028}\x{2029}]|\xE2\x80[\xA8\xA9]},'no line-break character of any kind is in the file but the newline' );
    my $links = () = $txt =~ m{\]\(http://localhost/[^)]*\.md\)}g;
    is( scalar(@entries), $links, 'every entry line is a page of the site' );
};

subtest 'llms.txt: a date that is not a date is undated' => sub {
    like( $txt, qr{^- \[Vague date\]\(http://localhost/when\.md\)$}m, 'date: yesterday shows no date' );
    unlike( $txt, qr{yesterday}, 'and the word is not published' );
    my @titles = ( $txt =~ m{^- \[([^\]]+)\]\(}mg );
    my ($pos) = grep { $titles[$_] eq 'Vague date' } 0 .. $#titles;
    ok( $pos >= 3, 'it sorts with the undated pages' );
};

subtest 'a date with month 13 or day 00 is undated' => sub {
    like( $txt, qr{^- \[Bad month\]\(http://localhost/badmonth\.md\)$}m, 'month 13 shows no date' );
    like( $txt, qr{^- \[Bad day\]\(http://localhost/badday\.md\)$}m,     'day 00 shows no date' );
    unlike( $txt, qr{2026-13-45|2026-12-00}, 'and neither value is published' );
};

subtest 'an author: format characters, brackets and a no-break space' => sub {
    like( $txt, qr{^- \[Marks\]\(http://localhost/marks\.md\) \(by Ada link\(http://evil\.example\) end\)$}m,
        'zero-width, bidi and BOM characters and brackets gone; the no-break space is a space' )
        or diag($txt);
    unlike( $txt, qr{\[link\]}, 'no live Markdown link from an author' );
    unlike( $txt, qr{\xE2\x80[\x8B\x8D\xAE]|\xEF\xBB\xBF|\xC2\xA0}, 'none of the bytes of those characters is in the file' );
};

subtest 'a page\'s own byline:, modified: and dated: keys reach a site\'s own template unchanged' => sub {
    my ($own) = site();
    spit( "$own/own.md", "---\ntitle: Own keys\nbyline: Ada\nmodified: m-own\ndated: d-own\n---\nO\n" );
    spit( "$own/lazysite/templates/registries/llms.txt.tt",
        "[% FOREACH page IN pages %]ROW [% page.title %]|[% page.byline %]|[% page.modified %]|[% page.dated %]\n[% END %]" );
    my $o_txt = body( run_processor( $own, '/llms.txt' ) );
    like( $o_txt, qr{^ROW Own keys\|Ada\|m-own\|d-own$}m, 'the page\'s keys are its own' ) or diag($o_txt);
};

subtest 'a site\'s own template still wins' => sub {
    my ($own) = site();
    spit( "$own/lazysite/templates/registries/llms.txt.tt",
        "OWN [% site_name %]\n[% FOREACH page IN pages %]* [% page.title %]\n[% END %]" );
    spit( "$own/lazysite/templates/registries/sitemap.xml.tt",
        "<urlset>[% FOREACH page IN pages %]<u>[% page.url %]</u>[% END %]</urlset>" );
    my $o_txt = body( run_processor( $own, '/llms.txt' ) );
    my $o_map = body( run_processor( $own, '/sitemap.xml' ) );
    like( $o_txt, qr{\AOWN Field Notes\n}, 'its llms.txt is what is served' );
    unlike( $o_txt, qr{\(by }, 'with none of the shipped additions' );
    like( $o_map, qr{<u>/old</u>}, 'and its sitemap' );
    unlike( $o_map, qr{lastmod}, 'with no lastmod it did not write' );
};

done_testing;

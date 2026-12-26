#!/usr/bin/perl
# SM1669: THE SHIPPED FEEDS WRITE A PAGE'S VALUES ESCAPED, AND NO CONTROL CHARACTER
# XML FORBIDS.
#
# Held here, for the shipped feed.rss.tt and feed.atom.tt:
#   * a title and a subtitle holding `&`, `<`, `>`, `"`, `]]>` and a form feed give
#     a feed in which every `&` begins one of the five entities, no element text
#     holds a raw `<` or `]]>`, and no character XML 1.0 forbids appears;
#   * a page file named with `&` gives a link, a guid (RSS) and an id (Atom) that
#     are the page's own address with the `&` escaped;
#   * the site's name with `&` and `<` is escaped in the channel;
#   * a date the engine cannot format passes through as written, escaped, with the
#     forbidden control characters removed;
#   * a title with square brackets keeps them (the feeds do not use `title_line`);
#   * a site's own feed template reading `page.title` still gets the raw title.
# No test in this tree uses an XML parser, so well-formedness is checked from the
# escaped text itself.
use strict;
use warnings;
use Test::More;
use File::Path     qw(make_path);
use File::Basename qw(dirname);
use File::Copy     qw(copy);
use FindBin;
use lib "$FindBin::Bin/../../lib", "$FindBin::Bin/../../../lib";
use TestHelper qw(setup_test_site site_tempdir run_processor repo_root processor_path run_child);

sub spit {
    my ( $p, $t ) = @_;
    make_path( dirname($p) );
    open my $fh, '>:utf8', $p or die "$p: $!";
    print {$fh} $t;
    close $fh;
    return;
}

sub body { my ($o) = @_; $o //= ''; $o =~ s/\A.*?\r?\n\r?\n//s; return $o }

my $root = repo_root();

sub site {
    my $d = site_tempdir();
    setup_test_site($d);
    spit( "$d/lazysite/lazysite.conf", "site_name: Tom & Jerry <Ltd>\nsite_url: http://localhost\nlayout: test\n" );
    make_path("$d/lazysite/templates/registries");
    for my $n (qw(feed.rss feed.atom)) {
        copy( "$root/starter/lazysite/templates/registries/$n.tt", "$d/lazysite/templates/registries/$n.tt" )
            or die $!;
    }
    return $d;
}

my $reg = "register:\n  - feed.rss\n  - feed.atom\n";
my $ff  = "\x{0C}";

my $d = site();
spit( "$d/hostile.md",
    "---\ntitle: A & B <i> \"q\" ]]> x${ff}y\nsubtitle: S & T <b> \"u\" ]]> m${ff}n\ndate: 2026-08-14\n$reg---\nH\n" );
spit( "$d/brk.md",   "---\ntitle: A [b] c\ndate: 2026-08-13\n$reg---\nB\n" );
spit( "$d/a&b.md",   "---\ntitle: Amp\ndate: 2026-08-12\n$reg---\nA\n" );
spit( "$d/prose.md", "---\ntitle: Prose\ndate: last${ff}week <x> & y\n$reg---\nP\n" );

my %feed = (
    rss  => body( scalar run_processor( $d, '/feed.rss' ) ),
    atom => body( scalar run_processor( $d, '/feed.atom' ) ),
);

# What is between two tags, for one entry: the text of <title> inside item/entry.
sub entry_of {
    my ( $x, $tag, $title_like ) = @_;
    while ( $x =~ m{<$tag>(.*?)</$tag>}gs ) {
        my $b = $1;
        return $b if $b =~ $title_like;
    }
    return '';
}

for my $kind (qw(rss atom)) {
    my $x     = $feed{$kind};
    my $item  = $kind eq 'rss' ? 'item'        : 'entry';
    my $descr = $kind eq 'rss' ? 'description' : 'summary';

    subtest "$kind: a hostile title and subtitle are escaped and carry no forbidden character" => sub {
        ok( length $x, 'the feed was served' ) or diag($x);
        my $e = entry_of( $x, $item, qr/A &amp; B/ );
        like( $e, qr{<title>A &amp; B &lt;i&gt; &quot;q&quot; \]\]&gt; xy</title>}, 'the title: every character of the five escaped, the form feed gone' )
            or diag($x);
        like( $e, qr{<$descr>S &amp; T &lt;b&gt; &quot;u&quot; \]\]&gt; mn</$descr>}, 'the subtitle likewise' )
            or diag($x);
        unlike( $x, qr/\]\]>/,                        'no `]]>` in the feed' );
        unlike( $x, qr/[\x00-\x08\x0B\x0C\x0E-\x1F]/, 'no character XML 1.0 forbids' );
        ( my $rest = $x ) =~ s/&(?:amp|lt|gt|quot|apos|#\d+);//g;
        unlike( $rest, qr/&/, 'every & begins an entity' );
        my @text = $x =~ m{>([^<]*)<}g;
        is( scalar( grep { /</ } @text ), 0, 'no element text holds a raw <' );
    };

    subtest "$kind: the entry's link is the page's own address, escaped" => sub {
        my $e = entry_of( $x, $item, qr/<title>Amp</ );
        ok( length $e, 'the page named with & is listed' ) or diag($x);
        if ( $kind eq 'rss' ) {
            like( $e, qr{<link>http://localhost/a&amp;b</link>}, 'link' );
            like( $e, qr{<guid>http://localhost/a&amp;b</guid>}, 'guid' );
        }
        else {
            like( $e, qr{<link href="http://localhost/a&amp;b"/>}, 'link href' );
            like( $e, qr{<id>http://localhost/a&amp;b</id>},       'id' );
        }
    };

    subtest "$kind: the channel's name is escaped" => sub {
        like( $x, qr{<title>Tom &amp; Jerry &lt;Ltd&gt;</title>}, 'the feed title' ) or diag($x);
        unlike( $x, qr/Tom & Jerry/, 'no raw name' );
    };

    subtest "$kind: a date the engine cannot format is escaped and cleaned" => sub {
        my $e   = entry_of( $x, $item, qr/<title>Prose</ );
        my $tag = $kind eq 'rss' ? 'pubDate' : 'updated';
        like( $e, qr{<$tag>lastweek &lt;x&gt; &amp; y</$tag>}, 'as written, escaped, the form feed gone' )
            or diag($x);
    };

    subtest "$kind: a title with square brackets keeps them" => sub {
        my $e = entry_of( $x, $item, qr/A \[b\] c/ );
        like( $e, qr{<title>A \[b\] c</title>}, 'the brackets stay' ) or diag($x);
    };
}

subtest 'a site\'s own feed template still reads the raw title' => sub {
    my $own = site();
    spit( "$own/h.md", "---\ntitle: A & B <i> x${ff}y\ndate: 2026-08-14\n$reg---\nH\n" );
    spit( "$own/lazysite/templates/registries/feed.rss.tt",
        "[% FOREACH page IN pages %]ROW [% page.title %]|[% page.title_xml %]\n[% END %]" );
    my $o = body( scalar run_processor( $own, '/feed.rss' ) );
    like( $o, qr/^ROW A & B <i> x\x{0C}y\|A & B <i> xy$/m, 'title as written; title_xml beside it, the form feed removed' )
        or diag($o);
};

subtest 'a lone surrogate in a title reaches no feed and no warning' => sub {
    my $s = site();

    # The bytes ED A0 80, written as bytes: the lax :utf8 layer the page reader
    # opens files with reads them as U+D800, which XML 1.0 forbids.
    my $f = "$s/sur.md";
    open my $fh, '>:raw', $f or die "$f: $!";
    print {$fh} "---\ntitle: S\xED\xA0\x80S\nsubtitle: T\xED\xA0\x80T\ndate: 2026-08-14\n$reg---\nS\n";
    close $fh;

    for my $uri (qw(/feed.rss /feed.atom)) {
        local %ENV = %ENV;
        @ENV{qw(DOCUMENT_ROOT REDIRECT_URL REQUEST_METHOD QUERY_STRING)} = ( $s, $uri, 'GET', '' );
        my $r = run_child( [ $^X, processor_path() ] );
        my $x = body( $r->{out} );
        like( $x, qr{<title>SS</title>}, "$uri: the title is written with the surrogate gone" ) or diag($x);
        unlike( $x, qr/[\x{D800}-\x{DFFF}]|\xED\xA0\x80/, "$uri: no surrogate in the output" );
        is( $r->{err}, '', "$uri: nothing on STDERR from the render" );
    }
};

subtest 'a site address holding & is escaped once in the Atom feed' => sub {
    my $s = site();
    spit( "$s/lazysite/lazysite.conf", "site_name: T\nsite_url: http://localhost/p?a=1&b=2\nlayout: test\n" );
    spit( "$s/one.md", "---\ntitle: One\ndate: 2026-08-14\n$reg---\nO\n" );
    my $x = body( scalar run_processor( $s, '/feed.atom' ) );
    like( $x, qr{<link href="http://localhost/p\?a=1&amp;b=2"/>}, 'the channel link' ) or diag($x);
    like( $x, qr{<link href="http://localhost/p\?a=1&amp;b=2/feed\.atom" rel="self"/>}, 'the self link' );
    unlike( $x, qr/&amp;amp;/, 'escaped once' );
};

done_testing;

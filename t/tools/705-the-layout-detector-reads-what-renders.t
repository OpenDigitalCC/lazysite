#!/usr/bin/perl
# SM911: THE LAYOUT DETECTOR READS WHAT THE LAYOUT RENDERS, not the text of it.
#
# The activation report's `renders` (nav, meta_title, meta_desc, content) was a regex
# over the layout source. LD1 widened it to the name anywhere in a tag, which accepted the
# loop form the docs recommend, but a regex still reads text: it counted a variable only
# tested in an IF, one in a `[%-# ... %]` comment, and one assigned and never used; and it
# missed one rendered by a partial the layout INCLUDEs. The answer now comes from the
# compiled template (Template::Parser), asking whether the variable reaches the output.
#
#   * the documented "Minimum layout.tt", taken from the shipped briefing itself: all true;
#   * the loop, the assignment-then-use, a filter, a partial: true;
#   * a layout that really lacks nav (only tests it, comments it, assigns it, has a
#     look-alike name, a nav in a string): false - and false for meta too;
#   * a layout the parser cannot read is refused with the parser's words.
#
# Sabotage: put the old regex back in _validate_layout_dir - the IF-only, the `[%-#`
# comment, the unused assignment and the partial cases fail.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir);
use Lazysite::Manager::Themes ();

my $i = 0;

sub layout_dir {
    my (%files) = @_;
    my $dir = site_tempdir( leaf => 'layout-' . ++$i );
    for my $name ( keys %files ) {
        open my $fh, '>', "$dir/$name" or die "$dir/$name: $!";
        print {$fh} $files{$name};
        close $fh;
    }
    return $dir;
}

sub verdict {
    my ( $src, %more ) = @_;
    return Lazysite::Manager::Themes::_validate_layout_dir( layout_dir( 'layout.tt' => $src, %more ) );
}

sub renders_of { return verdict(@_)->{renders} || {} }

subtest 'the documented minimum layout renders all of it' => sub {
    my $doc = do {
        open my $fh, '<', repo_root() . '/starter/lazysite/templates/docs/ai-briefing-layouts.md' or die $!;
        local $/;
        <$fh>;
    };
    $doc =~ /^## Minimum layout\.tt\n\n((?:    .*\n|\n)+)/m or TestHelper::cannot_run('the briefing has no Minimum layout.tt');
    ( my $src = $1 ) =~ s/^    //mg;
    my $r = renders_of($src);
    is( $r->{nav},        1, 'nav (IF nav.size, then the FOREACH loop)' );
    is( $r->{meta_title}, 1, 'meta_title' );
    is( $r->{meta_desc},  1, 'meta_desc' );
    is( $r->{content},    1, 'content' );
};

subtest 'forms an author writes that do render' => sub {
    is( renders_of('<nav>[% nav %]</nav>')->{nav}, 1, 'the bare variable' );
    is( renders_of('[% nav | html %]')->{nav},     1, 'through a filter' );
    is( renders_of('[% FOREACH item IN nav %]<a>x</a>[% END %]')->{nav}, 1, 'the loop alone' );
    my $m = renders_of('[% t = page_meta_title || page_title %]<title>[% t %]</title>'
            . '[% d = page_meta_desc || page_subtitle %]<meta content="[% d %]">');
    is( $m->{meta_title}, 1, 'an assignment that is then output: title' );
    is( $m->{meta_desc},  1, 'and description' );

    my $p = renders_of( '<body>[% INCLUDE navpart.tt %]</body>', 'navpart.tt' => '<ul>[% nav %]</ul>' );
    is( $p->{nav}, 1, 'rendered by a partial in the layout directory' );
    my $a = renders_of( '[% INCLUDE navpart.tt links=nav %]', 'navpart.tt' => '<ul>[% links %]</ul>' );
    is( $a->{nav}, 1, 'handed to a partial under another name that the partial renders' );
};

subtest 'a layout that really lacks it is caught' => sub {
    my $none = renders_of('<body>[% content %]</body>');
    is( $none->{nav},        0, 'no nav at all' );
    is( $none->{meta_title}, 0, 'no meta_title' );
    is( $none->{meta_desc},  0, 'no meta_desc' );
    is( $none->{content},    1, 'while the content it does render is reported' );

    is( renders_of('[% IF nav %]<p>has a menu</p>[% END %]<body>[% content %]</body>')->{nav}, 0,
        'tested in an IF and never output' )
        or diag('The regex counted any mention; the template does not render it.');
    is( renders_of('[%-# nav %]<body>[% content %]</body>')->{nav}, 0, 'a `[%-#` comment' );
    is( renders_of('[% saved = nav %]<body>[% content %]</body>')->{nav}, 0, 'assigned and never used' );
    is( renders_of('<div>[% navbar_html %][% navigation %]</div>')->{nav}, 0, 'a longer name' );
    is( renders_of(q{[% "nav" %]})->{nav}, 0, 'the word in a string' );
    is( renders_of( '<body>[% INCLUDE plain.tt %]</body>', 'plain.tt' => '<p>hello</p>' )->{nav}, 0,
        'a partial that renders none of it' );
    is( renders_of( '[% INCLUDE plain.tt links=nav %]', 'plain.tt' => '<p>[% other %]</p>' )->{nav}, 0,
        'handed to a partial that never renders that argument' );
};

subtest 'a layout that does not compile is refused, with the parser words' => sub {
    my $v = verdict('[% IF nav %]<p>no end</p>');
    is( $v->{valid}, 0, 'invalid' );
    like( $v->{errors}[0], qr/does not compile/, 'and says why' );
};

subtest 'the activation warning follows the measure' => sub {
    my $root = repo_root();
    open my $fh, '<', "$root/lib/Lazysite/Manager/Themes.pm" or die $!;
    local $/;
    my $code = <$fh>;
    like( $code, qr/exists \$renders->\{nav\}\s*&&\s*!\$renders->\{nav\}/,
        'it fires only on a measured false, not on an absent measure' );
};

done_testing();

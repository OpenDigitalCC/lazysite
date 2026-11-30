#!/usr/bin/perl
# n943 (R1, edge 0.17.10): THE URL REMAPPER PAGE RENDERS AS HTML, ALL OF IT.
#
# starter/manager/remap.md indented its card's markup. Text::MultiMarkdown ended its HTML block
# after the `remap-note` div, read the indented `remap-errors` div as the first
# line of an indented code block and printed the rest of the card (the rule table, the toolbar, the dirty marker) as escaped
# text. #remap-errors and #remap-rows did not exist and loadRemap threw at
# `errs.textContent`. t/unit/manager/988 only matched `id="remap-rows"`, which
# the escaped text also contains.
#
# Rendered through the real processor, a shipped manager page must hold the
# elements its script looks up, as elements, and no markup inside <pre><code>.
# Against the page as 0.17.10 shipped it, the remapper fails both.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root run_processor site_tempdir setup_test_site);

my $root = repo_root();

sub render_page {
    my ($name) = @_;
    open my $in, '<', "$root/starter/manager/$name.md" or die "read $name: $!";
    my $src = do { local $/; <$in> };
    close $in;
    $src =~ s/^auth:.*\n//m;    # the gate is the dispatcher's; this fixture has no session
    my $d = site_tempdir();
    setup_test_site($d);
    open my $out, '>', "$d/n943-$name.md" or die "write: $!";
    print {$out} $src;
    close $out;
    return run_processor( $d, "/n943-$name" );
}

my $html = render_page('remap');
for my $id (qw(remap-errors remap-rows remap-save remap-host remap-note dirty-remap remap-outcome)) {
    like( $html, qr/<[a-z]+\b[^>]*\bid="\Q$id\E"/, "#$id is an element on the rendered remapper page" );
}
unlike( $html, qr/<pre><code>[^<]*&lt;(?:div|table|tbody|button|span)\b/,
    'no markup of the remapper page is printed inside <pre><code>' );

# The same trap on every other shipped manager page: a code block that holds
# the escaped opening of a block element is markup the renderer swallowed.
# (style-guide.md shows markup on purpose, inside <pre class="mg-code">.)
opendir my $dh, "$root/starter/manager" or die $!;
my @pages = sort grep { s/\.md$// } readdir $dh;
closedir $dh;
for my $p ( grep { $_ ne 'remap' } @pages ) {
    my $h = render_page($p);
    unlike( $h, qr/<pre><code>[^<]*&lt;\/?(?:div|table|tbody|thead|button|select|span)\b/,
        "$p: no markup swallowed into <pre><code>" );
}
done_testing();

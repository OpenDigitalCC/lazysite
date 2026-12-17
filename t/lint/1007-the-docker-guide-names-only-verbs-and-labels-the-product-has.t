#!/usr/bin/perl
# SM1580 / SM1582: THE DOCKER GUIDE STARTS FROM NOTHING, AND NAMES ONLY VERBS
# AND LABELS THE PRODUCT HAS.
#
# Lint 138 reads the verbs of lazysite-users.pl. The Docker guide's commands are
# the verbs of a second tool, installers/docker/lazysite-sites, and its steps
# after the first account name controls in the manager. Nothing read either: a
# verb renamed in the tool, or a button renamed in the page, would leave the
# guide telling a newcomer to press something that is not there.
#
# So, from the guide, in the code spans and fenced blocks and the verbs table:
#   - every `lazysite-sites VERB` is a verb of the tool's case ladder;
#   - every verb in the table of the sites is too;
#   - the guide starts from nothing (a Start from nothing section) and reaches
#     `sysop`, the first account;
#   - the First sign-in steps run in the order sign in, install a layout, add a
#     theme, and each manager label they name (the Appearance page, Browse the
#     repo, Refresh, Install, Themes, Upload a theme, Installed layouts &
#     themes, Activate) is in the manager's own page or menu.
# The ladder is read from the tool, never from a second list.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();

sub slurp {
    my ($p) = @_;
    open my $fh, '<', $p or return undef;
    local $/;
    return <$fh>;
}

# --- what the tool dispatches -------------------------------------------------
my $tool = slurp("$root/installers/docker/lazysite-sites");
ok( defined $tool, 'lazysite-sites is readable' ) or do { done_testing(); exit };
my %VERB;
$VERB{$1} = 1 while $tool =~ /^\s+([a-z][a-z-]*)\)\s+cmd_[a-z_]+/mg;
cmp_ok( scalar keys %VERB, '>=', 12, 'the case ladder was parsed (12+ verbs found)' )
    or diag('If this drops the ladder changed shape and every check below is vacuous.');
ok( $VERB{sysop}, 'sysop is a verb of the tool' );

my $guide = slurp("$root/installers/docker/README.md");
ok( defined $guide, 'the Docker guide is readable' ) or do { done_testing(); exit };

# --- every verb the guide names -----------------------------------------------
my %named;
my @spans = $guide =~ /`([^`\n]+)`/g;
push @spans, grep { /docker compose exec lazysite lazysite-sites/ } split /\n/, $guide;
for my $s (@spans) {
    $named{$1}++ while $s =~ /\blazysite-sites\s+(?:--?[a-z-]+\s+)*([a-z][a-z-]*)/g;
}
cmp_ok( scalar keys %named, '>=', 5, 'the guide names several lazysite-sites verbs' );
my @bad = grep { !$VERB{$_} } sort keys %named;
is_deeply( \@bad, [], 'every lazysite-sites verb the guide names is one the tool has' )
    or diag( 'Not in the tool: ' . join( ', ', @bad ) );

# --- the verbs table ----------------------------------------------------------
my ($table) = $guide =~ /^## The sites\n(.*?)(?=^## )/ms;
ok( defined $table, 'the guide has the table of the sites' ) or do { done_testing(); exit };
my @rows;
for my $l ( split /\n/, $table ) {
    next unless $l =~ /^\|\s*`/;
    my ($cell) = split /(?<!\\)\|/, substr( $l, 1 ), 2;
    push @rows, $cell =~ /`([a-z][a-z-]*)[\s`]/g;
}
cmp_ok( scalar @rows, '>=', 12, 'the table lists the verbs' );
my @table_bad = grep { !$VERB{$_} } @rows;
is_deeply( \@table_bad, [], 'every verb in the table is one the tool has' )
    or diag( 'Not in the tool: ' . join( ', ', @table_bad ) );

# --- it starts from nothing and reaches the first account ---------------------
my ($start) = $guide =~ /^## Start from nothing\n(.*?)(?=^## The sites)/ms;
ok( defined $start && length $start, 'the guide has a Start from nothing section' )
    or do { done_testing(); exit };
( my $start_flat = $start ) =~ s/\s+/ /g;
like( $start, qr{\bdownload/},              'it sends the reader to download/' );
like( $start, qr/sha256sum -c \S+\.sha256/, 'it checks the tarball before building' );
like( $start, qr/docker compose build/,     'it builds' );
like( $start, qr/docker compose up -d/,     'it starts' );
like( $start, qr/lazysite-sites add /,      'it adds a site' );
like( $start, qr/lazysite-sites sysop /,    'it makes the first account' );
like( $start_flat, qr/should work, and the project does not test it/, 'it says what Docker Desktop is' );

# --- the first sign-in, and the labels it names -------------------------------
my ($signin) = $guide =~ /^## First sign-in\n(.*?)(?=^## )/ms;
ok( defined $signin && length $signin, 'the guide has a First sign-in section' )
    or do { done_testing(); exit };
( my $flat = $signin ) =~ s/\s+/ /g;

my @at = map { index( $flat, $_ ) } ( '**Sign in.**', '**Install a layout.**', '**Add a theme.**' );
ok( ( !grep { $_ < 0 } @at ) && $at[0] < $at[1] && $at[1] < $at[2],
    'the steps run: sign in, install a layout, add a theme' );

my $layout_tt = slurp("$root/starter/lazysite/manager/layout.tt");
my $page      = slurp("$root/starter/manager/appearance.md");
ok( defined $layout_tt && defined $page, 'the manager menu and the Appearance page are readable' )
    or do { done_testing(); exit };

like( $layout_tt, qr{label:\s*'Appearance',\s*url:\s*'/manager/appearance'}, 'the menu has Appearance at /manager/appearance' );
like( $flat, qr{Appearance page \(`/manager/appearance`\)}, 'the guide names that page and its path' );

# A card title is a span; a button's label is its text. Each is read from the page.
for my $card ( 'Browse the repo', 'Upload a theme', 'Installed layouts &amp; themes' ) {
    like( $page, qr{<span class="mg-card-title">\Q$card\E</span>}, "the page has the card '$card'" );
    ( my $shown = $card ) =~ s/&amp;/&/;
    ok( index( $flat, $shown ) >= 0, "the guide names '$shown'" );
}
for my $button (qw(Refresh Install Themes Activate)) {
    like( $page, qr{>\Q$button\E</button>}, "the page has a $button button" );
    like( $flat, qr{\b\Q$button\E\b},       "the guide names $button" );
}
like( $page, qr{layout-install}, 'the Install button calls layout-install' );
like( $page, qr{It will be installed but not activated},
    'the page says an install does not activate it, as the guide does' );
like( $flat, qr{does not activate it},      'the guide says so' );
like( $page, qr{theme\.json},               'the Upload a theme card names theme.json' );
like( $flat, qr{`theme\.json` at its root}, 'the guide says what the zip holds' );

done_testing();

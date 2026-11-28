#!/usr/bin/perl
# N13-43, SM1510: every Hestia template says which revision it is, and the revision
# moves exactly when the template's content does.
#
# A template change reaches a site only when Hestia rebuilds that site's vhost,
# and nothing said which sites had been: SM797's re-render was an instruction in
# UPGRADE.md that an operator had to apply by memory. The rollout table now
# reports VHOST per site - current, or rebuild - by comparing the revision in
# each file Hestia rendered with the revision of the template that rendered it
# (`# lazysite-template-rev: X`, carried through Hestia's substitution as a
# comment; the one definition is installers/hestia/lazysite-hestia-vhost.sh).
# That comparison is only as good as the revision, in BOTH directions:
#
#   - a template whose content changed since the last release tag has another
#     revision than that tag carried - or every site reads "current" while
#     rendering the old rules, the report being wrong in the direction that costs
#     something;
#   - a template whose content did NOT change has the revision that tag carried -
#     or every site reads "rebuild" for a release that changed nothing it renders.
#     0.17.6 moved all ten revisions although only lazysite-fcgi's content changed,
#     and a rollout asked 33 sites for a rebuild that only 1 needed (SM1510).
#
# The revision belongs to a template, not to a release: lazysite-fcgi may carry a
# later one than lazysite-proxy. The .tpl and .stpl of one template (plain and SSL)
# are one template and carry one revision.
#
# The content compared is the file without its revision line. The baseline is the
# latest release tag: from 0.17.6, whose own revision bump is the one that stands.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root  = repo_root();
my @files = sort map { s{\A\Q$root/\E}{}r }
    ( glob("$root/installers/hestia/*.tpl"), glob("$root/installers/hestia/*.stpl") );
cmp_ok( scalar @files, '>=', 10, 'the canary: found the Hestia templates' );

sub rev_of {
    my ($text) = @_;
    return ( $text // '' ) =~ /^[ \t]*#[ \t]*lazysite-template-rev:[ \t]*(\S+)/m ? $1 : undef;
}
sub without_rev { my ($t) = @_; $t =~ s/^[ \t]*#[ \t]*lazysite-template-rev:.*\n//mg; return $t }
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; my $s = <$fh>; close $fh; return $s }

my %rev     = map  { $_ => rev_of( slurp("$root/$_") ) } @files;
my @missing = grep { !defined $rev{$_} } @files;
is_deeply( \@missing, [], 'every Hestia template carries its revision' );

# One template = its plain and its SSL file.
my %pair;
for my $rel (@files) { ( my $name = $rel ) =~ s/\.s?tpl\z//; push @{ $pair{$name} }, $rel }
my @split = grep { my %v = map { ( $rev{$_} // '' ) => 1 } @{ $pair{$_} }; keys %v > 1 } sort keys %pair;
is_deeply( \@split, [], 'the plain and the SSL file of one template carry the same revision' )
    or diag explain { map { $_ => { map { $_ => $rev{$_} } @{ $pair{$_} } } } @split };

SKIP: {
    skip 'no git here (a release tarball)', 3 unless -e "$root/.git";
    my $tag = `git -C \Q$root\E describe --tags --abbrev=0 2>/dev/null`;
    chomp $tag;
    skip 'no release tag to compare with', 3 unless length $tag;

    my ( @changed_same_rev, @same_moved_rev, @compared );
    for my $name ( sort keys %pair ) {
        my ( $body_changed, $rev_moved, $known ) = ( 0, 0, 0 );
        for my $rel ( @{ $pair{$name} } ) {
            my $then = `git -C \Q$root\E show \Q$tag:$rel\E 2>/dev/null`;
            next unless length $then;    # new since the tag: nothing to compare with
            $known = 1;
            $body_changed ||= without_rev($then) ne without_rev( slurp("$root/$rel") );
            $rev_moved    ||= ( rev_of($then) // '' ) ne ( $rev{$rel} // '' );
        }
        next unless $known;
        push @compared, $name;
        push @changed_same_rev, $name if $body_changed && !$rev_moved;
        push @same_moved_rev,   $name if !$body_changed && $rev_moved;
    }
    cmp_ok( scalar @compared, '>=', 5, "the canary: $tag has the templates to compare with" );
    is_deeply( \@changed_same_rev, [], "a template whose content changed since $tag has a new revision" )
        or diag( "Bump `# lazysite-template-rev:` in both files of: @changed_same_rev. Without it the rollout "
            . 'reports every site current while it renders the old rules.' );
    is_deeply( \@same_moved_rev, [], "a template whose content did not change since $tag keeps its revision" )
        or diag( "Put back `# lazysite-template-rev:` in both files of: @same_moved_rev. A revision that moves "
            . 'without a content change asks every site for a rebuild that changes nothing.' );
}

done_testing();

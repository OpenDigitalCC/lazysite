#!/usr/bin/perl
# SM1613: `lazysite check` tells a rules file whose :::form block is on a page (a
# form with no delivery target, so no NAME.conf) from one whose form is gone.
# The first is an INFO naming the page, never "left by a form delete"; the second
# is the SM1509 warning with its rm. The page is found from the `page` the render
# records in the file: one read of the file and of that page's source.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

my $script = repo_root() . '/tools/lazysite-check.pl';
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $script ) unless -f $script;

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $d = site_tempdir();
make_path("$d/lazysite/forms/submissions");
spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );

sub out { return qx($^X \Q$script\E --docroot \Q$d\E 2>&1) }
sub rules { my ( $n, $page, $root ) = @_; spit( "$d/lazysite/forms/$n.rules", '{"form":"' . $n . '","version":1,"fields":[]' . ( defined $page ? ',"page":"' . $page . '"' : '' ) . ( defined $root ? ',"page_root":"' . $root . '"' : '' ) . '}' ) }

# On a page: the page still has the block and the form key.
spit( "$d/home.md", "---\ntitle: H\nform: partner-proof\n---\n\n:::form\nname | Name\n:::\n" );
rules( 'partner-proof', 'home.md' );
# Gone: the page of the first no longer has a block; the second's page is missing; the third records none.
spit( "$d/old.md", "---\ntitle: O\nform: dropped\n---\n\nNo form here now.\n" );
rules( 'dropped',  'old.md' );
rules( 'nopage',   'missing.md' );
rules( 'norecord', undef );
rules( 'norecord-found', undef );
spit( "$d/found.md", "---\ntitle: F\nform: norecord-found\n---\n\n:::form\nname | Name\n:::\n" );
make_path("$d/content");
spit( "$d/content/c.md", "---\ntitle: C\nform: croot\n---\n\n:::form\nname | Name\n:::\n" );
rules( 'croot', 'c.md', 'content' );
rules( 'escape',   '../../etc/passwd' );

my $r = out();
like( $r, qr/\[ info \] 2 form rules file\(s\) belong to a form block on a page, a form with no delivery target: .*partner-proof\.rules \(page home\.md\)/,
    'a rules file whose block is on a page is named as such, with its page' ) or diag($r);
like( $r, qr{croot\.rules \(page content/c\.md\)}, 'a content_root page is found under its root and is not a leftover' ) or diag($r);
like( $r, qr/kept current by the page, not left by a form delete/, 'and is not called a leftover' );
unlike( $r, qr{rm -- '[^']*(?:partner-proof|croot)}, 'and no rm is offered for either' );
like( $r, qr/\[ warn \] 3 form file\(s\) belong to no registered form/, 'the three whose recorded page is gone are the leftovers' ) or diag($r);
for my $n (qw(dropped nopage escape)) {
    like( $r, qr{rm -- '\Q$d\E/lazysite/forms/\Q$n\E\.rules'}, "$n: left by a delete, with its rm" );
}
my ($warn) = grep { /belong to no registered form/ } split /\n/, $r;
unlike( $warn // '', qr/partner-proof|croot|norecord/, 'the leftover warning names neither a live form nor a file with no page recorded' );
like( $warn // '', qr/left by a form delete/, 'the leftover warning keeps its wording' );

# A file that records no page: its own class, no rm, and the search says where the form is.
my ($nr) = grep { /record no page/ } split /\n/, $r;
like( $nr // '', qr/\[ info \] 2 form rules file\(s\) record no page \(written before this release\)/, 'files with no page recorded have their own class' ) or diag($r);
like( $nr // '', qr{norecord-found\.rules \(on page found\.md\)}, 'one is found on a page by the search' );
like( $nr // '', qr{norecord\.rules \(no page found\)}, 'one has no page found' );
like( $nr // '', qr/rewritten with its page the next time that page is viewed; delete one only if no page holds form NAME/, 'worded for what it is' );
unlike( $r, qr{rm -- '[^']*norecord}, 'and no rm is offered for either' );

# Only live ones: no warning at all.
unlink map {"$d/lazysite/forms/$_.rules"} qw(dropped nopage norecord norecord-found escape);
my $live = out();
unlike( $live, qr/belong to no registered form/, 'with only live forms there is no leftover warning' ) or diag($live);
like( $live, qr/\[ info \] 2 form rules file\(s\)/, 'and they are still noted' );

# The page loses its block: the same file is now a leftover.
spit( "$d/home.md", "---\ntitle: H\n---\n\nGone.\n" );
like( out(), qr/\[ warn \] 1 form file\(s\) belong to no registered form: .*partner-proof\.rules/, 'once its block is gone the file is a leftover' );

done_testing;

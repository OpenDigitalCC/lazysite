#!/usr/bin/perl
# SM1616: a manager page reads a fetch answer through window.mgJson, never `r.json()`.
#
# A bare r.json() on a proxy's 502/504 page, a sign-in page or an empty body shows the
# parser's own text ("unexpected character at line 1 column 1"). The helper in the manager
# layout turns that into a message in words. This fails any manager source that calls
# .json() on a response outside the helper: the shipped manager pages, the manager layout,
# the manager's asset scripts, and every extension's manager pages (the manager serves an
# extension's pages from extensions/<id>/manager/).
#
# Every line that mentions .json() counts, on any identifier (r, res, await x.json()), a line
# that also names mgJson included. Comment lines are skipped. The allowlist below is by file
# and a pattern of the line, each with its reason.
use strict;
use warnings;
use Test::More;
use File::Find ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();

my @files = (
    glob("$root/starter/manager/*.md"),
    glob("$root/starter/lazysite/manager/layout.tt"),
    glob("$root/starter/lazysite/manager/assets/*.js"),
);
File::Find::find(
    {   no_chdir => 1,
        wanted   => sub {
            push @files, $File::Find::name
                if -f $_ && $_ =~ /\.(?:md|js|tt)\z/ && $_ =~ m{/extensions/[^/]+/(?:[^/]+/)*manager/};
        },
    },
    "$root/extensions"
);
@files = sort @files;
cmp_ok( scalar @files, '>=', 30, 'the canary: found the manager sources' );
ok( ( grep { m{/extensions/[^/]+/manager/} } @files ), 'the canary: found extension manager pages' );

# file => [ [ line pattern, reason ] ]
my %allowed = (
    'starter/manager/backups.md' => [
        [ qr/return r\.json\(\)\.then\(function\(d\)/, 'downloadPackage reads a refusal body itself, with fallbacks for a non-JSON one' ],
    ],
    'starter/manager/files.md' => [
        [ qr/^\s+return r\.json\(\);\s*$/, 'uploadFiles checks the content type first and names the size limit (SM1539)' ],
    ],
    # The helper's own definition: its text-then-parse path is the one allowed reader.
    'starter/lazysite/manager/layout.tt' => [],
);

my $found = 0;
for my $p (@files) {
    ( my $rel = $p ) =~ s{^\Q$root\E/}{};
    open my $fh, '<', $p or die "$p: $!";
    my @bad;
    while ( my $l = <$fh> ) {
        next if $l =~ m{^\s*(?://|\*|<!--|\#)};
        next unless $l =~ /\.json\(\)/;
        next if $l =~ m{^\s*//};
        $found++;
        next if grep { $l =~ $_->[0] } @{ $allowed{$rel} || [] };
        push @bad, $.;
    }
    close $fh;
    is( scalar @bad, 0, "$rel: no .json() outside the helper" )
        or diag( "lines: @bad - use window.mgJson(r) (SM1616)" );
}
cmp_ok( $found, '>=', 2, 'the canary: the two allowlisted calls are still found (the allowlist is not stale)' );

done_testing();

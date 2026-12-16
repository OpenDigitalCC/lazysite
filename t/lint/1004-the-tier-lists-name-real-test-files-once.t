#!/usr/bin/perl
# n1004: THE TIER LISTS NAME REAL TEST FILES, EACH ONCE, IN ONE TIER.
#
# t/tiers/soak.list and t/tiers/packaging.list are what an edge or beta gate leaves to the nightly
# (tools/release.sh, tools/test-file-limit.sh); t/tiers/monthly.list what every runner leaves to the
# monthly run. A name that matches no file would skip nothing and say nothing; a file in two lists
# would be counted twice. And an edge release is deployed live, so no security test is in soak.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
my %seen;
for my $tier (qw(soak packaging monthly)) {
    my $f = "$root/t/tiers/$tier.list";
    ok( -f $f, "t/tiers/$tier.list is there" ) or next;
    open my $fh, '<', $f or die "$f: $!";
    my $n = 0;
    while ( my $l = <$fh> ) {
        $l =~ s/\s*#.*//;
        $l =~ s/\s+\z//;
        next unless length $l;
        $n++;
        like( $l, qr{\At/[\w./-]+\.t\z}, "$tier: '$l' is a test path" );
        ok( -f "$root/$l", "$tier: $l exists" );
        ok( !$seen{$l}, "$tier: $l is in no other list" . ( $seen{$l} ? " (also $seen{$l})" : '' ) );
        $seen{$l} = $tier;
        unlike( $l, qr/security|csrf|acl|auth\b|login|xss|inject/i, "$tier: $l is not a security test" ) if $tier eq 'soak';
    }
    ok( $n, "t/tiers/$tier.list names files" ) unless $tier eq 'monthly';
}

done_testing();

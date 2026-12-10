#!/usr/bin/perl
# SM1562: install.pl's print_dep_check names the optional Perl modules the engine uses and the Debian
# package for each. A deb install runs no install.pl, so lazysite-common must name the same packages
# itself, in Depends, Recommends or Suggests; otherwise a clean deb host gets no word of a module a
# starter page needs (the search index answered its raw template without
# libtemplate-plugin-json-escape-perl). This reads both lists and fails on a package in the first and
# not the second.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();

sub slurp { open my $f, '<', $_[0] or return ''; local $/; my $t = <$f>; close $f; $t }

# Packages print_dep_check names that lazysite-common does not carry, each with its reason. Empty: every
# one is carried.
my %EXCEPTION = ();

my ($check) = slurp("$root/install.pl") =~ /^sub print_dep_check \{(.*?)^\}/ms;
my @named = ( $check // '' ) =~ /\[\s*'[\w:]+',\s*'([a-z0-9][a-z0-9+.-]+)'/g;
cmp_ok( scalar @named, '>=', 2, 'found the packages install.pl names (' . scalar(@named) . ')' );

my ($stanza) = slurp("$root/debian/control") =~ /^(Package: lazysite-common\n.*?)(?:\n\n|\z)/ms;
ok( $stanza, 'debian/control has the lazysite-common stanza' );
( my $flat = $stanza // '' ) =~ s/^#.*\n//mg;

my %carried;
for my $field (qw(Depends Recommends Suggests)) {
    my ($body) = $flat =~ /^\Q$field\E:\s*\n?(.*?)(?=^\S|\z)/ms;
    next unless defined $body;
    for my $item ( split /,/, $body ) {
        $item =~ s/\(.*?\)//g;
        $item =~ s/\$\{[^}]*\}//g;
        $carried{$_} = $field for grep { length } split /\s*\|\s*|\s+/, $item;
    }
}
cmp_ok( scalar keys %carried, '>=', 8, 'read the stanza\'s relations (' . scalar( keys %carried ) . ' packages)' );

for my $pkg (@named) {
    next if $EXCEPTION{$pkg};
    ok( $carried{$pkg}, "install.pl's $pkg is in lazysite-common's Depends, Recommends or Suggests" );
}
like( $_, qr/.{30}/, 'an exception has its why' ) for values %EXCEPTION;
is_deeply( [ grep { $EXCEPTION{$_} && $carried{$_} } sort keys %EXCEPTION ], [], 'no exception is a package the stanza carries' );

done_testing();

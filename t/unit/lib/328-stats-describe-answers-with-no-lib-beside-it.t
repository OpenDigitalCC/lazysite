#!/usr/bin/perl
# SM1524: `extensions/stats.pl --describe` answers where no lib sits beside it.
#
# The bench lays a site out so the script has no lib/Lazysite at $bin/lib,
# $bin/../lib or $bin/../../lib. The descriptor used to list the trail days,
# which loaded Lazysite::Paths, so it died before printing and the extension
# list dropped stats. A copy of the script in a bare directory stands for that.
use strict;
use warnings;
use Test::More;
use File::Copy qw(copy);
use File::Path qw(make_path);
use JSON::PP ();
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $root = repo_root();
my $d    = site_tempdir();
make_path("$d/bare");
copy( "$root/extensions/stats.pl", "$d/bare/stats.pl" ) or die $!;

# -I is not given and PERL5LIB is cleared: nothing may supply the tree.
delete local $ENV{PERL5LIB};
my $r = run_child( [ $^X, "$d/bare/stats.pl", '--describe' ], stderr => 'discard' );
my $out    = $r->{out};
my $status = $?;

is( $status, 0, 'describe exits 0 with no lib beside the script' );
ok( length($out), 'and prints something' );
my $desc = eval { JSON::PP::decode_json( $out // '' ) };
ok( $desc, 'a valid descriptor' ) or diag( $@ // '' );
is( $desc->{id}, 'stats', 'for stats' ) if $desc;

my ($trails) = $desc ? grep { $_->{id} eq 'trails' } @{ $desc->{actions} } : ();
is_deeply( $trails && $trails->{choices}, [], 'with no trail days offered' );

done_testing;

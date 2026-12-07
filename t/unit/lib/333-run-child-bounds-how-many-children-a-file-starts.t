#!/usr/bin/perl
# n984: run_child bounded how long one child may run, but not how many a test file starts.
# It now keeps a count and a rate per test file (t/lib/TestHelper.pm, child_start_bounds):
#   - more than BURST starts inside WINDOW seconds: the next start waits PAUSE seconds;
#   - more than MAX starts in the file: the start is refused and the test dies, saying so.
# Both are overridable (LAZYSITE_TEST_CHILD_MAX, _BURST, _WINDOW, _PAUSE), and the defaults are
# above anything a current file does (measured: see CHANGELOG n984).
#
# Each case runs a small perl program that uses run_child, itself started by run_child, with the
# bounds set small - so nothing here starts more than a dozen processes.
#
# Sabotage: delete the call to _bound_child_starts in run_child and the ceiling case does not die.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();

sub prog {
    my ( $n, %env ) = @_;
    local @ENV{ keys %env } = values %env;
    return run_child(
        [ $^X, "-I$root/t/lib", '-e',
          "use TestHelper qw(run_child); for my \$i (1 .. $n) { run_child([\$^X, '-e', '1']) } print qq(started $n\\n);" ],
        stderr => 'merge', timeout => 60 );
}

# The ceiling: the file dies on its (MAX+1)th start, with the message.
{
    my $r = prog( 5, LAZYSITE_TEST_CHILD_MAX => 3, LAZYSITE_TEST_CHILD_PAUSE => 0 );
    isnt( $r->{status} >> 8, 0, 'past the ceiling the test file dies' );
    like( $r->{out}, qr/run_child has started 4 child processes in this test file and the ceiling is 3/,
        'and says how many it started and what the ceiling is' );
    like( $r->{out}, qr/LAZYSITE_TEST_CHILD_MAX/, 'and names the variable that raises it' );
    like( $r->{out}, qr/refusing to start '-e'|refusing to start 'perl -e'|refusing to start/, 'and the start it refused' );
    unlike( $r->{out}, qr/started 5/, 'the loop did not run on' );
}

# At the ceiling exactly is allowed.
{
    my $r = prog( 3, LAZYSITE_TEST_CHILD_MAX => 3 );
    is( $r->{status} >> 8, 0, 'MAX starts are allowed' );
    like( $r->{out}, qr/started 3/, 'and complete' );
}

# 0 means no ceiling.
{
    my $r = prog( 4, LAZYSITE_TEST_CHILD_MAX => 0 );
    is( $r->{status} >> 8, 0, 'a ceiling of 0 is no ceiling' );
}

# The rate: BURST starts in WINDOW, then a pause. 5 starts with BURST 3 pause once (1 s here).
{
    my $t0 = time;
    my $r  = prog( 5, LAZYSITE_TEST_CHILD_BURST => 3, LAZYSITE_TEST_CHILD_WINDOW => 30,
        LAZYSITE_TEST_CHILD_PAUSE => 1, LAZYSITE_TEST_CHILD_STATS => 1 );
    is( $r->{status} >> 8, 0, 'a burst is paused, not refused' );
    like( $r->{out}, qr/run_child: 5 starts, peak 4 in one window, 1 pauses?/, 'the file reports one pause' )
        or diag $r->{out};
}

# At the defaults a quick loop of 20 starts is not paused: no current test is slowed.
{
    my $r = prog( 20, LAZYSITE_TEST_CHILD_STATS => 1 );
    is( $r->{status} >> 8, 0, 'twenty starts at the defaults complete' );
    like( $r->{out}, qr/, 0 pauses/, 'without a pause' ) or diag $r->{out};
}

# The defaults themselves, read from the helper.
{
    my %b = TestHelper::child_start_bounds();
    is( $b{max},   2000, 'default ceiling' );
    is( $b{burst}, 60,   'default burst' );
    is( $b{window}, 2,   'default window (s)' );
    is( $b{pause},  1,   'default pause (s)' );
    local $ENV{LAZYSITE_TEST_CHILD_MAX} = 'lots';
    is( { TestHelper::child_start_bounds() }->{max}, 2000, 'a value that is not a number leaves the default' );
}

done_testing();

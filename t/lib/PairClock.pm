package PairClock;
# Loaded into a CHILD process with -MPairClock by a test that asks two programs
# the same question and compares the answers
# (t/unit/extensions/1644-the-split-cache-moves-no-figure.t). The visitor
# statistics end a quiet visit against the clock, so two programs asked a moment
# apart can differ by the one visit whose thirty minutes ran out between them.
# With LAZYSITE_TEST_PAIR_NOW set, time() answers that instant for the whole
# run, so both of a pair read one clock. Unset, time() is the real one.
use strict;
use warnings;

BEGIN {
    my $now = $ENV{LAZYSITE_TEST_PAIR_NOW};
    if ( defined $now && $now =~ /\A[0-9]+\z/ ) {
        no warnings 'once';
        *CORE::GLOBAL::time = sub () { $now };
    }
}
1;

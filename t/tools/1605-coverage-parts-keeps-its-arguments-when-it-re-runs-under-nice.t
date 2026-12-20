#!/usr/bin/env perl
# SM1605: run alone (outside the gate), tools/coverage-parts.sh re-runs itself under
# `nice -n 19 ionice -c3`. Its argument loop had shifted every argument away by then, so
# `--group daemon --check` became a bare run that measured every group. The arguments
# as given are kept before the loop and handed to the re-run.
#
# Stand-ins: `nice` and `ionice` are shell stubs that log what they were asked and exec on,
# the preflight guard says yes, and coverage.sh is the rig's stub that logs the group it was
# asked to run. Nothing is instrumented.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use CoverageGroupsRig qw(rig spit slurp);
use TestHelper qw(run_cmd);

my $d = rig();
make_path("$d/bin");
spit( "$d/bin/nice",   "#!/bin/sh\necho \"nice \$*\" >>\"\$NICE_LOG\"\nshift 2\nexec \"\$@\"\n" );
spit( "$d/bin/ionice", "#!/bin/sh\necho \"ionice \$*\" >>\"\$NICE_LOG\"\nshift 1\nexec \"\$@\"\n" );
spit( "$d/tools/preflight.sh", "#!/bin/sh\necho ok\nexit 0\n" );
chmod 0755, "$d/bin/nice", "$d/bin/ionice";

# The gate's own environment is NOT set: this is the run by hand.
delete local @ENV{ grep { /^LAZYSITE_(?:COVER|HEAVY)_/ } keys %ENV };
local $ENV{PERL5OPT}              = '';
local $ENV{HARNESS_PERL_SWITCHES} = '';
local $ENV{PATH}                  = "$d/bin:$ENV{PATH}";
local $ENV{NICE_LOG}              = "$d/nice.log";
local $ENV{STUB_CALLS}            = "$d/calls";
local $ENV{LAZYSITE_HEAVY_LOCK}   = "$d/heavy.lock";

my $o  = run_cmd( 'bash', "$d/tools/coverage-parts.sh", '--store', "$d/store", '--group', 'auth', '--check' );
my $rc = $? >> 8;
is( $rc, 0, 'a one-group run outside the gate exits 0' ) or diag($o);
like( slurp("$d/nice.log"), qr/^nice -n 19 ionice -c3 bash \S*coverage-parts\.sh --store \S+ --group auth --check$/m,
    'it re-ran itself under nice with the arguments it was given (--store, --group, --check)' );
my $calls = slurp("$d/calls");
is( scalar( () = $calls =~ /^RAN /mg ), 1, 'and measured one group' ) or diag( $calls, $o );
like( $calls, qr/^RAN auth /m, 'the one asked for' );
unlike( $o, qr/group processor/, 'and never began the others' );

# No argument at all still re-runs (the empty list is not an error under set -u).
unlink "$d/nice.log", "$d/calls";
$o  = run_cmd( 'bash', "$d/tools/coverage-parts.sh", '--store', "$d/store2" );
$rc = $? >> 8;
is( $rc, 0, 'a run with only --store exits 0' ) or diag($o);
like( slurp("$d/nice.log"), qr/bash \S*coverage-parts\.sh --store \S+store2$/m, 'the re-run carries --store alone' );
is( scalar( () = slurp("$d/calls") =~ /^RAN /mg ), 2, 'and, with no --group, measures every gated group' );

# An option that takes a value, given none, is a usage error (2), not a crash under set -u (1).
for my $opt (qw(--group --store)) {
    $o  = run_cmd( 'bash', "$d/tools/coverage-parts.sh", '--check', $opt );
    $rc = $? >> 8;
    is( $rc, 2, "$opt with no value exits 2" ) or diag($o);
    like( $o, qr/coverage-parts: $opt needs a /, 'and says what it needs' );
}

done_testing;

#!/usr/bin/env perl
# SM1083: when `cover` is killed (exit 137/143) coverage.sh says
# "coverage: KILLED (memory/signal)" (exit 6), not a test failure and not a
# shortfall; release.sh names that verdict. A stub cover; no instrumented run.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Copy qw(copy);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd);
use RecorderCopy qw(copy_recorder);

my $root = repo_root();
# SM1083: the gate exports LAZYSITE_STAGE_DIR (and may export other LAZYSITE_*
# settings) into the staged tree it tests; 157 read the gate's stage as "the
# default" on 0.15.5. The scripts under test see only what this file gives them.
delete @ENV{ grep { /^LAZYSITE_(?:STAGE_|PF_|HEAVY_|COVER_|NIGHTLY_)/ } keys %ENV };
my $tmp = tempdir( CLEANUP => 1 );
mkdir "$tmp/bin";
mkdir "$tmp/db";

# SM1442: coverage.sh runs from a fixture root, not the real tree. It takes its
# root from its own path, and before the report step it digests every input that
# decides coverage (tools/coverage-inputs.pl, PPI over ~1,100 files): 262 s of
# CPU on a cold cache, against the suite's 300 s per-test deadline, for a claim
# about one exit code. In a root with no coverage-inputs.pl the digest is empty
# and the stage goes on to the report step, which is all this file is about.
# The three scripts are the real ones, copied.
mkdir "$tmp/fx";
mkdir "$tmp/fx/tools";
for my $s (qw(coverage.sh heavy-lock.sh preflight.sh)) {
    copy( "$root/tools/$s", "$tmp/fx/tools/$s" ) or die "copy $s: $!";
}
copy_recorder( $root, "$tmp/fx" );    # SM1548
for my $rc ( 143, 137, 1 ) {
    open my $f, '>', "$tmp/bin/cover" or die;
    print {$f} "#!/bin/sh\nexit $rc\n";
    close $f;
    chmod 0755, "$tmp/bin/cover";
    local $ENV{PATH}                       = "$tmp/bin:$ENV{PATH}";
    local $ENV{LAZYSITE_COVER_REPORT_ONLY} = 1;
    local $ENV{LAZYSITE_COVER_FORCE}       = 1;
    local $ENV{LAZYSITE_COVER_DB}          = "$tmp/db";
    local $ENV{LAZYSITE_COVER_SUITE_LOG}   = "$tmp/x-suite.txt";
    my $o = run_cmd( 'bash', "$tmp/fx/tools/coverage.sh", '--check' );
    my $x = $? >> 8;
    if ( $rc == 1 ) {
        like( $o, qr/THE REPORT STEP FAILED/, 'an ordinary cover failure is still the report-step failure' );
        unlike( $o, qr/KILLED/, 'and is not called killed' );
    }
    else {
        like( $o, qr/^coverage: KILLED \(memory\/signal\) - cover exit $rc/m, "cover exit $rc is KILLED" ) or diag($o);
        like( $o, qr/not a test failure and not a shortfall/, 'said plainly' );
        is( $x, 6, 'exit 6' );
    }
}
my $rel = run_cmd( 'grep', '-c', 'verdict KILLED', "$root/tools/release.sh" );
is( $rel + 0, 1, 'release.sh reports the KILLED verdict' );
done_testing;

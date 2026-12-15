#!/usr/bin/perl
# n984: every test file a suite runner runs has its own time limit. On 18 November 2025 one hung
# file cost a whole night, because the only limit was the whole run's. tools/test-file-limit.sh is
# given to `prove --exec` by every runner (tools/heavy-lock.sh sets HEAVY_PROVE_EXEC; tools/heavy-run.sh
# adds it to a prove it is handed). A file past LAZYSITE_TEST_FILE_LIMIT (default 900 s) is killed
# and is a FAILED TEST that names the file; the run goes on with the next.
#
# Proved here with stub files and a 2-second limit - never by waiting 900 s:
#   - a stub that sleeps past the limit is reported as failed, by name, and the run exits non-zero;
#   - a passing stub BEFORE and AFTER it still ran and passed (the run did not stop);
#   - the hung stub's own child is gone (the whole process group is killed);
#   - a limit that is not a positive number is refused;
#   - every runner passes HEAVY_PROVE_EXEC to prove, and heavy-run.sh adds it to `prove`.
#
# Sabotage: run the file without `timeout` and the hung stub is waited for (the test's own
# 60 s run_child bound fires) and is not named.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root = repo_root();
my $wrap = "$root/tools/test-file-limit.sh";
ok( -x $wrap, 'tools/test-file-limit.sh exists and is executable' ) or TestHelper::cannot_run('no wrapper');

my $d = tempdir( CLEANUP => 1 );
make_path("$d/t");
sub stub {
    my ( $name, $body ) = @_;
    open my $fh, '>', "$d/t/$name" or die $!;
    print {$fh} "#!/usr/bin/perl\nuse strict; use warnings;\n$body\n";
    close $fh;
    chmod 0755, "$d/t/$name";
}
stub( '1-first.t', 'print "1..1\nok 1 - first\n";' );
# Starts a child that would outlive it, then sleeps far past the limit.
stub( '2-hangs.t', 'print "1..1\n"; $| = 1; my $pid = fork; if (!$pid) { exec "sleep", "300" } open my $p, ">", "$ENV{STUB_PIDFILE}"; print {$p} "$pid\n"; close $p; sleep 300; print "ok 1 - never\n";' );
stub( '3-last.t',  'print "1..1\nok 1 - last\n";' );

my $pidfile = "$d/child.pid";
{
    local $ENV{LAZYSITE_TEST_FILE_LIMIT} = 2;
    local $ENV{STUB_PIDFILE}             = $pidfile;
    my $t0 = time;
    my $r  = run_child(
        [ 'prove', '--exec', $wrap, "$d/t/1-first.t", "$d/t/2-hangs.t", "$d/t/3-last.t" ],
        stderr => 'merge', timeout => 60 );
    my $took = time - $t0;
    my $out  = $r->{out};
    isnt( $r->{status} >> 8, 0, 'a run with a hung file exits non-zero' );
    like( $out, qr/2-hangs\.t .*(?:Failed|Dubious|not ok|Wstat)/s, 'the hung file is reported as a failure' );
    like( $out, qr{2-hangs\.t ran past its 2 s limit}, 'the report names the file and the limit' );
    like( $out, qr/1-first\.t \.+ ok/,  'the file before it passed' );
    like( $out, qr/3-last\.t \.+ ok/,   'the run went on: the file after it ran and passed' );
    unlike( $out, qr/1-first\.t .*(?:Failed|not ok)/, 'and the passing files are not named as failures' );
    cmp_ok( $took, '<', 40, 'it took about the limit, not the 300 s the stub asked for' );

    my $pid = do { open my $fh, '<', $pidfile or die "no pidfile: $!"; local $/; my $p = <$fh>; $p =~ s/\s+//g; $p };
    select undef, undef, undef, 0.5;
    ok( $pid && !kill( 0, $pid ), "the hung file's own child (pid $pid) was killed with it" );
    kill 'KILL', $pid if $pid && kill( 0, $pid );
}

# The limit has a default, and a bad value is refused rather than ignored.
{
    local $ENV{LAZYSITE_TEST_FILE_LIMIT} = 'soon';
    my $r = run_child( [ $wrap, "$d/t/1-first.t" ], stderr => 'merge' );
    is( $r->{status} >> 8, 2, 'a limit that is not a number is refused (exit 2)' );
    like( $r->{out}, qr/LAZYSITE_TEST_FILE_LIMIT must be a positive number/, 'and says why' );
}
{
    local $ENV{LAZYSITE_TEST_FILE_LIMIT};
    delete $ENV{LAZYSITE_TEST_FILE_LIMIT};
    open my $fh, '<', $wrap or die $!;
    my $src = do { local $/; <$fh> };
    like( $src, qr/LIMIT=900/, 'the default limit is 900 seconds' );
    like( $src, qr/LIMIT=3600/, 'and 3600 under Devel::Cover, whose children run several times slower' );
}

# Every runner passes it to prove. A prove line without it is a file with no limit.
{
    my @missing;
    for my $f ( qw(tools/suite.sh tools/precheck.sh tools/release.sh tools/coverage.sh scripts/pre-review.sh) ) {
        open my $fh, '<', "$root/$f" or die "$f: $!";
        my $n = 0;
        while (<$fh>) {
            next if /^\s*#/;
            next unless /\$HEAVY_RUN\s+prove\b/;
            $n++;
            push @missing, "$f:$.: $_" unless /\$HEAVY_RUN\s+prove\s+\$HEAVY_PROVE_EXEC\b/;
        }
        push @missing, "$f: no `\$HEAVY_RUN prove` line at all" unless $n;
    }
    is_deeply( \@missing, [], 'every runner gives its prove the per-file limit' )
        or diag( join '', @missing );
}

# n999: a program the test starts finds lib/ too, through PERL5LIB, as under plain `prove -l`.
# Every 0.17.14 gate failed t/unit/manager/582 without it: its hook, a separate perl, could not load
# a Lazysite module. Sabotage: drop the PERL5LIB export from the wrapper and this fails.
{
    my $w = "$d/inc";
    make_path("$w/lib/N999", "$w/t");
    open my $fh, '>', "$w/lib/N999/Probe.pm" or die $!;
    print {$fh} "package N999::Probe;\n1;\n";
    close $fh;
    open $fh, '>', "$w/t/child.t" or die $!;
    print {$fh} 'my $o = qx($^X -MN999::Probe -e "print q(loaded)" 2>&1); print "1..1\n", ( $o eq "loaded" ? "ok 1" : "not ok 1 - $o" ), "\n";', "\n";
    close $fh;
    local $ENV{PERL5LIB};
    delete $ENV{PERL5LIB};
    local $ENV{HARNESS_PERL_SWITCHES};
    delete $ENV{HARNESS_PERL_SWITCHES};
    my $r = run_child( [ 'bash', '-c', 'cd "$1" && exec "$2" t/child.t', 'x', $w, $wrap ], stderr => 'merge' );
    like( $r->{out}, qr/^ok 1$/m, "a child perl of the test loads a module from the run's lib/" ) or diag( $r->{out} );
}

# heavy-run.sh (the Makefile's door): a stub prove shows the words it was handed.
{
    my $bin = "$d/bin";
    make_path($bin);
    open my $fh, '>', "$bin/prove" or die $!;
    print {$fh} "#!/bin/sh\necho \"PROVE-ARGS: \$*\"\n";
    close $fh;
    chmod 0755, "$bin/prove";
    local $ENV{PATH} = "$bin:$ENV{PATH}";
    my $r = run_child( [ 'bash', "$root/tools/heavy-run.sh", 'prove', '-lj2', 't/lint/04-compile.t' ], stderr => 'merge' );
    like( $r->{out}, qr{PROVE-ARGS: --exec \S+/tools/test-file-limit\.sh -lj2 t/lint/04-compile\.t},
        'tools/heavy-run.sh gives a prove the per-file limit' );
    $r = run_child( [ 'bash', "$root/tools/heavy-run.sh", 'true' ], stderr => 'merge' );
    is( $r->{status} >> 8, 0, 'and leaves a command that is not prove alone' );
}

done_testing();

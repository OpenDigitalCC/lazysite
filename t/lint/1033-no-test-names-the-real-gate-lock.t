#!/usr/bin/perl
# SM1595: a test never takes, waits on or releases the real gate's lock, or any lock a real
# gate or build uses. tools/gate-main.sh finds its state through git's common dir, which is
# the main checkout even from a worktree, so a test that ran it from the real tree took
# tmp/release-gate/.gate-main.lock and the heavy lock (tools/heavy-lock.sh): it failed while
# a real gate ran (t/tools/168, 18 December 2026) and left a receipt directory in the real
# tmp/release-gate.
#
# A test gives the gate its own: LAZYSITE_GATE_STATE_ROOT (tmp/release-gate), LAZYSITE_HEAVY_LOCK
# (the heavy lock) and LAZYSITE_GATE_TEST=1. gate-main.sh and gate-remote.sh honour them only so
# (the marker, and a path under the temp dir); release.sh refuses LAZYSITE_GATE_STATE_ROOT
# outright (t/tools/1032 proves each refusal). Those refusals are the guard. This lint is the
# tripwire: it reads every test file and every helper under t/lib (*.pm, *.sh) and fails,
# naming file and line, when
#   1. a line names a lock file of the real gate or the build (.gate-main.lock,
#      lazysite-heavy.lock, agent-heavy.lock) through the real tree;
#   2. a file runs tools/gate-main.sh or tools/gate-remote.sh from the real tree - by name, or
#      through a variable assigned that path (a path built with catfile, FindBin or the root
#      variable) - and does not set all three variables;
#   3. a file runs tools/release.sh from the real tree with the verb gate, build or publish
#      and is not one of the listed files that are refused before any state is read;
#   4. a file calls heavy_lock and does not set LAZYSITE_HEAVY_LOCK;
#   5. a seam variable is set to a path in the real tree.
# The seam is read file-wide, not per subtest: a test sets it once in the helper every subtest
# calls (as t/tools/168 does), so a per-block reading would see no assignment at the call. A copy
# of a script in a scratch repository ("$d/tools/gate-main.sh") has its own git dir and is not
# named by (2). A line that is an assertion (like, is, ok ...) is only a message and is skipped.
use strict;
use warnings;
use Test::More;
use File::Find ();
use FindBin;

my $root = "$FindBin::Bin/../..";

my $real_tree = qr{ \$root\b | \$ROOT\b | \$\{root\} | repo_root | FindBin | catfile | File::Spec | abs_path | /srv/projects | \$common | \.git/ | git[_-]?common }x;
my $lock_name = qr{ \.gate-main\.lock | lazysite-heavy\.lock | agent-heavy\.lock }x;
my $gate_name = qr{ gate-(?:main|remote)\.sh }x;
my $rel_name  = qr{ release\.sh }x;
my $run_verb = qr{ \bbash\b | \bsh\b | \brun_(?:cmd|child|in)\b | \bsystem\b | \bexec\b | \bqx\b | ` }x;
my $assertion = qr{ ^\s* (?: like | unlike | ok | is | isnt | is_deeply | cmp_ok | diag | note | pass | fail | subtest ) \b }x;
my $not_a_run = qr{ \b(?: copy | move | slurp | spit | file_contains | cannot_run )\s*\( | open\s+(?:my\s+)?\$\w+\s*,\s*['"]< }x;

# Files that run the real release.sh with a verb and are refused before any state is read:
# a flag it does not know, or a stage dir it cannot use.
my %refused_early = (
    't/tools/102-a-gate-reuses-a-coverage-pass-it-kept.t' => 'release.sh gate --rehearse: unknown flag',
    't/tools/184-a-stage-another-user-cannot-remove-does-not-stop-a-run.t' => 'release.sh gate with a stage dir it cannot write',
);

sub scan {
    my ( $path, $rel ) = @_;
    open my $fh, '<', $path or return;
    my @lines = <$fh>;
    close $fh;
    my $text = join '', @lines;
    my %has = map { $_ => ( $text =~ /\b$_\b/ ? 1 : 0 ) } qw(LAZYSITE_GATE_STATE_ROOT LAZYSITE_GATE_TEST LAZYSITE_HEAVY_LOCK);
    my $all = $has{LAZYSITE_GATE_STATE_ROOT} && $has{LAZYSITE_GATE_TEST} && $has{LAZYSITE_HEAVY_LOCK};
    my @bad;
    my ( %gate_var, %rel_var );
    for my $i ( 0 .. $#lines ) {
        my $line = $lines[$i];
        next if $line =~ /^\s*#/;
        my $at        = "$rel:" . ( $i + 1 ) . ': ' . ( $line =~ s/^\s+|\s+$//gr );
        my $is_assert = $line =~ $assertion;

        push @bad, "names a real lock file: $at" if !$is_assert && $line =~ $lock_name && $line =~ $real_tree;

        # a variable assigned the path of a gate script in the real tree
        if ( !$is_assert && $line !~ $not_a_run && $line =~ $real_tree && $line =~ /^\s*(?:my\s+|our\s+)?(\$\w+)\s*=/ ) {
            my $v = $1;
            $gate_var{$v} = 1 if $line =~ $gate_name;
            $rel_var{$v}  = 1 if $line =~ $rel_name;
        }
        push @bad, "calls heavy_lock without LAZYSITE_HEAVY_LOCK: $at"
            if !$is_assert && $line =~ /\bheavy_lock\s+\S/ && !$has{LAZYSITE_HEAVY_LOCK};

        if ( !$is_assert && $line =~ /\bLAZYSITE_(?:GATE_STATE_ROOT|HEAVY_LOCK)\b\W{0,12}(?:=|=>)\s*["']?([^;]*)/ ) {
            my $val = $1;
            push @bad, "points a seam variable at the real tree: $at" if $val =~ $real_tree && $val !~ /\$tmp|\$d\b|\$dir|tempdir/;
        }

        next if $is_assert || $line =~ $not_a_run || $line !~ $run_verb;

        my $gate_run = $line =~ $gate_name && $line =~ $real_tree;
        $gate_run ||= scalar grep { $line =~ /\Q$_\E\b/ } keys %gate_var;
        push @bad, "runs the real gate script without LAZYSITE_GATE_STATE_ROOT, LAZYSITE_GATE_TEST and LAZYSITE_HEAVY_LOCK: $at"
            if $gate_run && !$all;

        my $rel_run = $line =~ $rel_name && $line =~ $real_tree;
        $rel_run ||= scalar grep { $line =~ /\Q$_\E\b/ } keys %rel_var;
        push @bad, "runs the real release.sh gate, build or publish: $at"
            if $rel_run && $line =~ /['"](?:gate|build|publish)['"]/ && !$refused_early{$rel};

    }
    return @bad;
}

my ( @bad, $files );
File::Find::find(
    {
        no_chdir => 1,
        wanted   => sub {
            return unless -f && ( /\.t\z/ || ( $File::Find::name =~ m{/t/lib/} && /\.(?:pm|sh)\z/ ) );
            return if $File::Find::name =~ m{/t/lint/1033-};
            return if $File::Find::name =~ m{/t/tools/1032-}; # runs the real scripts to prove each refusal
            ( my $rel = $File::Find::name ) =~ s{^\Q$root\E/}{};
            $files++;
            push @bad, scan( $_, $rel );
        },
    },
    "$root/t"
);

cmp_ok( $files, '>', 500, 'the test files and helpers were read' );
is( scalar @bad, 0, 'no test names, takes or waits on the real gate lock or the heavy lock' )
    or diag( join "\n", 'Give the test its own state root and heavy lock (LAZYSITE_GATE_STATE_ROOT, LAZYSITE_HEAVY_LOCK, LAZYSITE_GATE_TEST=1):', @bad );

# The lint sees what it is for: each pattern, in a throwaway file, is caught; a scratch copy is not.
{
    require File::Temp;
    my $d   = File::Temp::tempdir( CLEANUP => 1 );
    my $try = sub {
        my ($body) = @_;
        open my $o, '>', "$d/x.t" or die $!;
        print {$o} $body;
        close $o;
        return scalar scan( "$d/x.t", 't/tools/9999-x.t' );
    };
    ok( $try->( q{my $x = `bash $root/tools/gate-main.sh --version 1.2.3`;} . "\n" ), 'a script run by name from the root is caught' );
    ok( $try->(qq{my \$g = "\$root/tools/gate-main.sh";\nmy \$o = run_cmd( 'bash', \$g );\n}), 'a script held in a variable is caught' );
    ok( $try->(qq{my \$g = File::Spec->catfile( \$root, 'tools', 'gate-remote.sh' );\nrun_cmd( 'bash', \$g );\n}), 'a catfile path is caught' );
    ok( $try->( q{run_cmd( 'bash', "$root/tools/release.sh", 'build', '1.2.3' );} . "\n" ), 'release.sh build from the root is caught' );
    ok( $try->( q{my $l = "$root/tmp/release-gate/.gate-main.lock";} . "\n" ), 'a real lock file is caught' );
    ok( !$try->( q{run_cmd( 'bash', "$d/tools/gate-main.sh", '--version', '1' );} . "\n" ), 'a scratch copy is not caught' );
    ok( !$try->( q{like( $out, qr/release.sh build in $root/, 'a message' );} . "\n" ), 'an assertion message is not caught' );
    ok( !$try->( q{$ENV{LAZYSITE_GATE_STATE_ROOT} = $t; $ENV{LAZYSITE_GATE_TEST} = 1; $ENV{LAZYSITE_HEAVY_LOCK} = $h;} . "\n"
                . q{run_cmd( 'bash', "$root/tools/gate-main.sh" );} . "\n" ), 'a run with the seam is not caught' );
}

done_testing();

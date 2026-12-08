#!/usr/bin/perl
# tools/integration.pl - the overnight run tests what is about to land (SM1062).
#
#   perl tools/integration.pl --queue FILE --results FILE --requeue FILE
#
# Run by tools/overnight.sh with tonight's queue (lines `WORKTREE TIP [FLAG]`).
# The release manager ruled on 2026-10-12: "maybe the suite runs on its own
# branch, not main, then the review process checks that in to main". So, in
# order:
#
#   1. RELEASE. Every queued worktree, and any worktree holding a branch of a
#      queued stack, is detached at main (the main checkout returns to main), so
#      vcs-review can offer the branches. One with uncommitted changes is left
#      as it is and its stack is NOT READY.
#   2. PRECHECK each stack as tools/handoff.sh does - the mangled-literal check,
#      then tools/precheck.sh - but ON THE INTEGRATION TREE, after the stack's
#      commits are cherry-picked onto it (SM1080): every branch, lowest first,
#      against the tree before its commits. A stack based on an older main
#      would otherwise fail on what main has fixed since. A failure leaves the
#      stack out, NOT READY, and the tree goes back to what it was before it.
#   3. BUILD the integration tree in tmp/wt-integration, a detached worktree,
#      fresh from main: each stack's commits that `git cherry` says are not yet
#      applied are cherry-picked in queue order, onto main and the stacks before
#      it. vcs-review lands by cherry-pick too, so landing the stacks in this
#      order makes main this tree. A stack that does not apply is reported
#      "CONFLICT with <earlier stack>: files" (or with main) and left out; the
#      rest continue. The tip is kept as review/assess/integration, a name
#      vcs-review never offers (it skips review/assess/).
#   4. ONE WHOLE SUITE on that tip, ON THE BUILD MACHINE (n989, home-tech W-2 to
#      W-5): tools/integration-suite-remote.sh bundles the tip, pushes it, starts
#      build-run, waits (inside the $LAZYSITE_NIGHTLY_LIMIT, default 5h, and 3 h
#      at most) and reads the machine's log back. The dev VM does only the
#      bundle and the wait; the suite has no ai-dev limit there. THERE IS NO
#      LOCAL FALLBACK: when the machine cannot be reached the verdict is "NO
#      VERDICT: the build machine ... gave no answer ... the suite was NOT run
#      on this machine", the stacks go back on the queue, and the run exits 4.
#      What stays on this host, being light git work: the queue, the merge of
#      the stacks, each stack's targeted precheck (tools/precheck.sh: compiles
#      and lints what changed and runs the tests that cover it, two jobs at
#      nice 19 on CPUs 0,1 - a medium run, not the whole suite), the conflicts,
#      the landing decisions and the attribution below.
#   5. THE VERDICT, in the results file. GREEN: "LAND IN THIS ORDER:" and a
#      READY FOR REVIEW line per branch, as handoff.sh prints it. RED: each
#      failing test file is run again alone on main, on each stack applied
#      alone on main, and (when no single stack fails it) on each pair, and is
#      put down to "main itself", "stack X" or "stacks X+Y together (clash)".
#      Only the stacks it names are NOT READY. Those re-runs are single test
#      files, one at a time, here, at nice 19 on CPUs 0,1 (tools/heavy-run.sh):
#      per failing file at most 2 + N + N(N-1)/2 for N stacks, and at most
#      $LAZYSITE_ATTRIBUTE_RUNS (default 24) in the night. When that budget is
#      spent the rest are "not attributed" and every stack is implicated, so a
#      night that fails many files never becomes a long run on the dev VM. The
#      verdict carries the build machine's run id ("BUILD RUN: ..."). A red
#      night, or any CONFLICT,
#      also files DATE-overnight-integration-red|green.md in the inbox
#      ($LAZYSITE_NIGHTLY_INBOX overrides); a green night files nothing there.
#
# Exit 0 GREEN; 1 RED; 3 nothing to integrate (the caller runs the plain
# nightly on main); 4 no verdict (the build machine gave no answer); 2 a bad argument.
use strict;
use warnings;
use Cwd          qw(abs_path);
use File::Path   qw(make_path);
use Getopt::Long ();
use POSIX        qw(strftime);

my ( $QUEUE, $RESULTS, $REQUEUE );
Getopt::Long::GetOptions(
    'queue=s'   => \$QUEUE,
    'results=s' => \$RESULTS,
    'requeue=s' => \$REQUEUE,
) or exit 2;
if ( !$QUEUE || !$RESULTS || !$REQUEUE ) {
    print STDERR "integration: --queue, --results and --requeue are all needed\n";
    exit 2;
}

my $BASE  = 'main';
my $INTEG = 'review/assess/integration';
my $ROOT  = abs_path( $0 =~ m{^(.*)/tools/[^/]+$} ? $1 : '.' );
my $STATE = state_dir();
my $DAY   = strftime( '%Y-%m-%d', localtime );
my $D     = "$STATE/tmp/overnight";
my $WT    = "$STATE/tmp/wt-integration";
my $LOG   = "$D/integration-$DAY.log";
my $INBOX = $ENV{LAZYSITE_NIGHTLY_INBOX} // "$STATE/inbox";
my $LIMIT = $ENV{LAZYSITE_NIGHTLY_LIMIT} // '5h';
my $END   = time + seconds($LIMIT);
my $BUDGET = $ENV{LAZYSITE_ATTRIBUTE_RUNS} // 24; # n989: single-file re-runs allowed here in the night
my $REMOTE_MAX = 3 * 3600;    # n989: the longest wait for the build machine
make_path($D);

my @OUT;                      # the verdict lines, in the order they are decided
my $CONFLICT = 0;

sub say_line { push @OUT, @_ }

sub seconds {
    my ($l) = @_;
    my %unit = ( '' => 1, s => 1, m => 60, h => 3600, d => 86400 );
    return $l =~ /\A(\d+)([smhd]?)\z/ ? $1 * $unit{$2} : 5 * 3600;
}

# --- running things ------------------------------------------------------------
# Every command's output goes to the run's log; what is wanted back is captured.
sub run_in {
    my ( $dir, $env, @cmd ) = @_;
    my $pid = fork;
    die "integration: cannot fork: $!\n" unless defined $pid;
    if ( !$pid ) {
        open STDIN,  '<',  '/dev/null'         or exit 127;
        open STDOUT, '>>', $LOG // '/dev/null' or exit 127;
        open STDERR, '>&', \*STDOUT            or exit 127;
        chdir $dir or exit 127 if defined $dir;
        @ENV{ keys %$env } = values %$env if $env;
        exec @cmd or exit 127;
    }
    waitpid $pid, 0;
    return $?;
}
sub run { return run_in( undef, undef, @_ ) }

sub capture {
    my (@cmd) = @_;
    my $pid   = open my $ph, '-|';
    die "integration: cannot fork: $!\n" unless defined $pid;
    if ( !$pid ) {
        open STDIN,  '<',  '/dev/null'         or exit 127;
        open STDERR, '>>', $LOG // '/dev/null' or exit 127;
        exec @cmd or exit 127;
    }
    my $o = do { local $/; <$ph> } // '';
    close $ph;
    chomp $o;
    return $? == 0 ? $o : undef;
}

sub git    { my ( $dir, @a ) = @_; return capture( 'git', '-C', $dir, @a ) }
sub git_ok { my ( $dir, @a ) = @_; return run( 'git', '-C', $dir, @a ) == 0 }
sub lines  { my ($t) = @_; return grep { length } split /\n/, $t            // '' }
sub short  { my ($r) = @_; return git( $STATE, 'rev-parse', '--short', $r ) // '?' }
sub is_anc { my ( $a, $b ) = @_; return git_ok( $STATE, 'merge-base', '--is-ancestor', $a, $b ) }
sub dirty { my ($dir) = @_; my $s = git( $dir, 'status', '--porcelain' ); return !defined $s || $s ne '' }
sub same { my ( $a, $b ) = @_; return ( abs_path($a) // $a ) eq ( abs_path($b) // $b ) }
sub left { return $END - time }

sub state_dir {
    my $common = capture( 'git', '-C', $ROOT, 'rev-parse', '--path-format=absolute', '--git-common-dir' );
    if ( !defined $common ) {
        print STDERR "integration: $ROOT is not in a git repository\n";
        exit 2;
    }
    return $common =~ s{/[^/]+/?\z}{}r;
}

# --- the queue and its stacks --------------------------------------------------
# A stack is the local branches between main and TIP, lowest first, each sitting
# on the one below it - the stack tools/handoff.sh --stack main would check.
sub stack_of {
    my ($tip) = @_;
    my @in;
    for my $b ( lines( git( $STATE, 'for-each-ref', '--format=%(refname:short)', 'refs/heads' ) ) ) {
        next if $b eq $BASE || $b eq $INTEG;
        next unless is_anc( $b, $tip );
        next if is_anc( $b, $BASE );
        my $n = git( $STATE, 'rev-list', '--count', "$BASE..$b" ) // 0;
        push @in, [ $n, ( $b eq $tip ? 1 : 0 ), $b ];
    }
    my @br = map { $_->[2] } sort { $a->[0] <=> $b->[0] || $a->[1] <=> $b->[1] || $a->[2] cmp $b->[2] } @in;
    return ( undef, "every commit of $tip is on $BASE" )        unless @br;
    return ( undef, "$tip is not the top of a stack on $BASE" ) unless $br[-1] eq $tip;
    # The lowest branch may sit on an older main - main moves in the day, and the
    # cherry-pick below is what finds out whether that matters.
    my ( $prev, @parents ) = ($BASE);
    for my $b (@br) {
        return ( undef, "$b does not sit on $prev - not a stack" ) unless $prev eq $BASE || is_anc( $prev, $b );
        push @parents, $prev;
        $prev = $b;
    }
    return ( \@br, \@parents );
}

sub not_ready {
    my ( $s, $why ) = @_;
    $s->{out} = 1;
    say_line( "NOT READY: $_ " . short($_) . " - $why" ) for @{ $s->{branches} || [ $s->{tip} ] };
    return;
}

sub read_queue {
    my ( @stacks, %seen );
    open my $q, '<', $QUEUE or return ();
    while ( my $line = <$q> ) {
        chomp $line;
        my ( $wt, $tip, $flag ) = split ' ', $line;
        next unless defined $tip;
        next if $seen{$tip}++;
        my $s = { line => $line, wt => $wt, tip => $tip, flag => $flag // '' };
        push @stacks, $s;
        if ( !defined git( $STATE, 'rev-parse', '--verify', '--quiet', "refs/heads/$tip" ) ) {
            $s->{out} = 1;
            say_line("NOT RUN: $tip - there is no such branch");
            next;
        }
        my ( $br, $why ) = stack_of($tip);
        if ( !$br ) {
            $s->{out} = 1;
            say_line("NOT RUN: $tip - $why");
            next;
        }
        $s->{branches} = $br;
        $s->{parents}  = $why;    # stack_of returns the parents when it found a stack
    }
    close $q;
    return @stacks;
}

# --- 1. release the worktrees --------------------------------------------------
sub worktrees {
    my ( @wt, $cur );
    for my $l ( lines( git( $STATE, 'worktree', 'list', '--porcelain' ) ) ) {
        if ( $l =~ /\Aworktree (.+)/ ) { push @wt, $cur = { path => $1, branch => '' } }
        elsif ( $l =~ m{\Abranch refs/heads/(.+)} && $cur ) { $cur->{branch} = $1 }
    }
    return @wt;
}

sub release {
    my ($s)  = @_;
    my %mine = map { $_ => 1 } @{ $s->{branches} };
    my @hold = grep { $mine{ $_->{branch} } || ( $s->{wt} && same( $_->{path}, $s->{wt} ) ) } worktrees();
    for my $h (@hold) {
        next if same( $h->{path}, $WT );
        my $what = $h->{branch} ? "$h->{branch} is" : 'it is';
        if ( dirty( $h->{path} ) ) {
            return not_ready( $s, "uncommitted changes in $h->{path}; $what left checked out there" );
        }
        my @to = same( $h->{path}, $STATE ) ? ($BASE) : ( '--detach', $BASE );
        if ( !git_ok( $h->{path}, 'checkout', '-q', @to ) ) {
            return not_ready( $s, "could not release $h->{path}; $what still checked out there" );
        }
    }
    return 1;
}

# --- the integration worktree --------------------------------------------------
sub reset_wt {
    my ($ref) = @_;
    run( 'git', '-C', $WT, 'cherry-pick', '--abort' )
        if -e "$WT/.git" && defined git( $WT, 'rev-parse', '-q', '--verify', 'CHERRY_PICK_HEAD' );
    git_ok( $WT, 'checkout', '-q', '-f', '--detach', $ref ) or die "integration: cannot move $WT to $ref\n";
    git_ok( $WT, 'clean', '-fdq' );
    make_path("$WT/tmp");
    return 1;
}

sub setup_wt {
    git_ok( $STATE, 'worktree', 'prune' );
    if ( !-e "$WT/.git" ) {
        git_ok( $STATE, 'worktree', 'add', '-q', '--detach', $WT, $BASE )
            or die "integration: cannot create $WT\n";
    }
    return reset_wt($BASE);
}

# Commits in FROM..TO not yet applied on the worktree's HEAD, oldest first: what
# vcs-review would still land (it skips what `git cherry` marks as applied by
# patch-id against the tree). SM1081: the range is the branch's OWN commits -
# the tip of the branch below it (or the stack's base on main) to its tip -
# never main..tip. (For the lowest branch, main..tip and base..tip are the same
# commits: nothing on the branch and on main is missing from their merge base.) A pick that auto-merged (its context moved on main) has a new
# patch-id, so over main..tip `git cherry` offered the lower branch's commits
# again for every branch above it; the third copy collided and the stack was
# reported CONFLICT with main (n566/n567/n568, 2026-10-15).
sub pending {
    my ( $to, $from ) = @_;
    return map { /\A\+ (\S+)/ ? $1 : () } lines( git( $WT, 'cherry', 'HEAD', $to, $from ) );
}

# Apply a stack's pending commits on the worktree's HEAD. Returns () on success,
# or the files a commit conflicted on (the commit's sha when it named none).
sub apply_stack { return apply_commits( $_[0]{tip}, $BASE ) }

sub apply_commits {
    my ( $ref, $from ) = @_;
    my $before = git( $WT, 'rev-parse', 'HEAD' );
    for my $c ( pending( $ref, $from ) ) {
        next if git_ok( $WT, 'cherry-pick', '--allow-empty', '--keep-redundant-commits', $c );
        my @u = lines( git( $WT, 'diff', '--name-only', '--diff-filter=U' ) );
        run( 'git', '-C', $WT, 'cherry-pick', '--abort' );
        git_ok( $WT, 'reset', '-q', '--hard', $before );
        return @u ? @u : ( '(commit ' . substr( $c, 0, 12 ) . ' did not apply; see the log)' );
    }
    return ();
}

# --- 2. precheck, on the integration tree (SM1080) -----------------------------
my $MANGLED = join '', 'gh', '\.', '0721', '03'; # spelt apart, as handoff.sh avoids matching itself

# The branch's commits are on the worktree's HEAD; $prev is the tree before them.
# Returns the reason it fails, or nothing.
sub precheck_branch {
    my ( $s, $b, $prev ) = @_;
    my $diff = git( $WT, 'diff', "$prev...HEAD" ) // '';
    return 'the diff carries the mangled literal (gh, a dot, 072103)'
        if grep { /\A\+(?!\+\+)/ && /$MANGLED/ } split /\n/, $diff;
    return 'it has no tools/precheck.sh' unless -f "$WT/tools/precheck.sh";
    # SM1087: the tip is a branch name, and a house branch name has a slash
    # (claude/n599-...). Used as-is it named a directory that does not exist, so
    # the shell could not open the log and every such stack read as a failed
    # precheck (2026-10-16). The name is flattened for the file only.
    ( my $tag = $s->{tip} ) =~ s{[^A-Za-z0-9._-]+}{-}g;
    my $log = "$D/precheck-$DAY-$tag.log";
    my $rc  = run_in( undef, undef, 'sh', '-c', 'exec bash "$1" "$2" >>"$3" 2>&1',
        'precheck', "$WT/tools/precheck.sh", $prev, $log );
    return $rc == 0 ? () : "precheck failed on the integration tree after its commits ($log)";
}

# Say where a stack was based, and how far behind main that is.
sub say_base {
    my ($s)  = @_;
    my $low  = $s->{branches}[0];
    my $base = git( $STATE, 'merge-base', $BASE,     $low )           // return;
    my $by   = git( $STATE, 'rev-list',   '--count', "$base..$BASE" ) // 0;
    say_line( $by
        ? "BASE: $s->{tip} sits on @{[ short($base) ]}; stack base is older than $BASE by $by commits - "
            . 'its commits are cherry-picked onto the integration tree and prechecked there'
        : "BASE: $s->{tip} sits on $BASE @{[ short($base) ]}" );
    return;
}

# --- 3. build ------------------------------------------------------------------
sub build {
    my (@stacks) = @_;
    reset_wt($BASE);
    my @in;
    for my $s (@stacks) {
        if ( !pending( $s->{tip}, $BASE ) ) {
            say_line("NOTHING TO APPLY: $s->{tip} - every commit is on $BASE or in an earlier stack tonight");
            $s->{out} = 1;
            next;
        }
        say_base($s);
        my $before = git( $WT, 'rev-parse', 'HEAD' );
        my @files;
        my $failed;
        for my $i ( 0 .. $#{ $s->{branches} } ) {
            my $b    = $s->{branches}[$i];
            my $prev = git( $WT, 'rev-parse', 'HEAD' );
            # SM1081: this branch's own commits only - from the branch below it.
            @files = apply_commits( $b, $i ? $s->{branches}[ $i - 1 ] : $BASE );
            if (@files) {
                git_ok( $WT, 'reset', '-q', '--hard', $before );
                last;
            }
            next if $prev eq git( $WT, 'rev-parse', 'HEAD' );
            my $why = precheck_branch( $s, $b, $prev ) or next;
            git_ok( $WT, 'reset', '-q', '--hard', $before );
            $failed = [ $i, $why ];
            last;
        }
        if ($failed) {
            my @br = @{ $s->{branches} };
            say_line( "NOT READY: $br[$_] " . short( $br[$_] ) . ' - '
                    . ( $_ == $failed->[0] ? $failed->[1] : "the stack stops at $br[$failed->[0]]" ) )
                for 0 .. $#br;
            $s->{out} = 1;
            next;
        }
        if (@files) {
            my %f    = map { $_ => 1 } @files;
            my @with = map { $_->{tip} } grep {
                my $t = $_;
                grep { $t->{touched}{$_} } keys %f
            } @in;
            my $with = @with ? join( '+', @with ) : $BASE;
            say_line("CONFLICT with $with: $s->{tip} left out - @files");
            not_ready( $s, "CONFLICT with $with: @files" );
            $CONFLICT = 1;
            next;
        }
        my $after = git( $WT, 'rev-parse', 'HEAD' );
        $s->{touched} = { map { $_ => 1 } lines( git( $WT, 'diff', '--name-only', $before, $after ) ) };
        push @in, $s;
    }
    return @in;
}

# --- 5. attribution ------------------------------------------------------------
# Does FILE fail in the tree of main plus these stacks (applied in this order)?
# 1 yes, 0 no (or the file is not in that tree), undef when the tree cannot be
# made or the run's time is up.
sub fails_with {
    my ( $file, $tree, @stacks ) = @_;
    return undef if left() <= 60;
    return undef if $BUDGET-- <= 0;   # n989: the night's re-runs on this host are bounded
    reset_wt($tree);
    for my $s (@stacks) {
        return undef if apply_stack($s);
    }
    return 0 unless -f "$WT/$file";
    my $t = left() < 1200 ? left() : 1200;
    return run_in( $WT, undef, 'bash', "$ROOT/tools/heavy-run.sh", '--limit', "${t}s", 'prove', '-l', $file ) == 0 ? 0 : 1;
}

sub attribute {
    my ( $file, $tip, @in ) = @_;
    my $all = fails_with( $file, $tip );
    return ( "not attributed - the re-run budget or the run's $LIMIT limit was reached", @in ) unless defined $all;
    return ('not reproduced - it passed when run again on the integration tip') unless $all;
    my $main = fails_with( $file, $BASE );
    return ( "not attributed - the re-run budget or the run's $LIMIT limit was reached", @in ) unless defined $main;
    return ('main itself') if $main;
    my $gave_up = 0; # n989: a re-run that was not made (the budget, the time) is not a pass
    my @alone = grep { my $r = fails_with( $file, $BASE, $_ ); $gave_up ||= !defined $r; $r } @in;
    return ( join( '; ', map { "stack $_->{tip}" } @alone ), @alone ) if @alone;
    my @pairs;
    for my $i ( 0 .. $#in - 1 ) {
        for my $j ( $i + 1 .. $#in ) {
            my $r = fails_with( $file, $BASE, @in[ $i, $j ] );
            $gave_up ||= !defined $r;
            push @pairs, [ @in[ $i, $j ] ] if $r;
        }
    }
    my %hit;
    $hit{ $_->{tip} } = $_ for map { @$_ } @pairs;
    return ( join( '; ', map { "stacks $_->[0]{tip}+$_->[1]{tip} together (clash)" } @pairs ), values %hit )
        if @pairs;
    return ( "not attributed - the re-run budget or the run's $LIMIT limit was reached", @in ) if $gave_up;
    return ( 'stacks ' . join( '+', map { $_->{tip} } @in ) . ' together (clash)', @in );
}

# n989: the build machine's prove log, read back by tools/integration-suite-remote.sh.
my $SUITE_LOG = "$D/integration-suite-$DAY.log";
my $SUITE_RES = "$D/integration-suite-$DAY.result";

# Run the whole suite of the integration tip on the build machine. Returns the result file's fields.
sub remote_suite {
    my $secs = left() < $REMOTE_MAX ? left() : $REMOTE_MAX;
    $secs = 1 if $secs < 1;
    unlink $SUITE_RES;
    my $rc = run( 'bash', "$ROOT/tools/integration-suite-remote.sh", '--ref', $INTEG, '--result', $SUITE_RES,
        '--out-log', $SUITE_LOG, '--log', $LOG, '--max-secs', int($secs) );
    my %r;
    if ( open my $h, '<', $SUITE_RES ) {
        while ( my $l = <$h> ) { chomp $l; $r{$1} = $2 if $l =~ /\A(\w+)=(.*)\z/ }
        close $h;
    }
    $r{status} //= 'noresult';
    $r{reason} //= 'tools/integration-suite-remote.sh gave no result (exit ' . ( $rc >> 8 ) . '); the suite did NOT run';
    return %r;
}

sub failing_files {
    my %seen;
    open my $f, '<', $SUITE_LOG or return ();
    my @files = grep { !$seen{$_}++ } map { m{\A(t/\S+\.t)\s+\(Wstat:} ? $1 : () } <$f>;
    close $f;
    return @files;
}

# --- the run -------------------------------------------------------------------
sub finish {
    my ( $rc, $colour ) = @_;
    open my $r, '>>', $RESULTS or die "integration: $RESULTS: $!\n";
    print {$r} map { "$_\n" } @OUT;
    close $r;
    if ( $colour && ( $colour eq 'red' || $colour eq 'no-verdict' || $CONFLICT ) ) {
        make_path($INBOX);
        my $file = "$INBOX/$DAY-overnight-integration-$colour.md";
        open my $m, '>', $file or die "integration: $file: $!\n";
        print {$m} "# Overnight integration $DAY: $colour"
            . ( $CONFLICT ? ', with a conflict' : '' ) . "\n\n"
            . "tools/overnight.sh built $INTEG from $BASE and tonight's queue, and ran the\n"
            . "whole suite on it, on the build machine. The verdict lines, as in $RESULTS:\n\n"
            . join( '', map { "    $_\n" } @OUT )
            . "\nThe run's log: $LOG\n";
        close $m;
    }
    exit $rc;
}

open my $lg, '>>', $LOG or die "integration: $LOG: $!\n";
print {$lg} strftime( '%F %T', localtime ) . " integration run, queue $QUEUE\n";
close $lg;

my @stacks = read_queue();
unshift @OUT,
    ( "== integration on $BASE " . short($BASE) . ': ' . join( ' ', map { $_->{tip} } @stacks ) );
my @live = grep { !$_->{out} } @stacks;
@live = grep { release($_) } @live;
# Every queued worktree is released, whatever became of its stack.
for my $s ( grep { $_->{out} && $_->{wt} && -d $_->{wt} } @stacks ) {
    next if same( $s->{wt}, $STATE ) || same( $s->{wt}, $WT ) || dirty( $s->{wt} );
    git_ok( $s->{wt}, 'checkout', '-q', '--detach', $BASE );
}
setup_wt();
my @in = build(@live);

if ( !@in ) {
    reset_wt($BASE);
    say_line('NOTHING INTEGRATED: the plain nightly suite runs on main instead');
    finish( 3, 'green' );
}

my $tip = git( $WT, 'rev-parse', 'HEAD' );
git_ok( $STATE, 'branch', '-f', $INTEG, $tip );
my $TIP = short($tip);

my %suite = remote_suite();
my $rc    = $suite{status} eq 'ok' ? 0
    : $suite{status} eq 'timeout' ? 124
    : $suite{status} eq 'failed'  ? ( $suite{prove_exit} || 1 )
    :                               undef;
my $machine = $suite{machine} || 'the build machine';

# n989: NO LOCAL FALLBACK. No answer from the build machine is no verdict, never a suite run here.
if ( !defined $rc ) {
    open my $q, '>>', $REQUEUE or die "integration: $REQUEUE: $!\n";
    print {$q} map { "$_->{line}\n" } @in;
    close $q;
    say_line( "NO VERDICT: the build machine gave no answer ($suite{status}): $suite{reason}; "
            . 'the suite was NOT run on this machine; '
            . join( ' ', map { $_->{tip} } @in )
            . ' went back on the queue for the next night' );
    finish( 4, 'no-verdict' );
}
say_line( 'BUILD RUN: ' . ( $suite{run} ? "run $suite{run}" : 'no run id' ) . " on $machine, whole suite of $INTEG $TIP" );

if ( $rc == 0 ) {
    say_line("GREEN: the whole suite passed on $INTEG $TIP");
    say_line('LAND IN THIS ORDER:');
    my $n = 0;
    say_line( sprintf '  %d. %s %s (%s)', ++$n, $_->{tip}, short( $_->{tip} ), "@{ $_->{branches} }" )
        for @in;
    for my $s (@in) {
        say_line("READY FOR REVIEW: $_ @{[ short($_) ]} (precheck passed; suite passed on $INTEG $TIP)")
            for @{ $s->{branches} };
    }
    reset_wt($tip);
    finish( 0, 'green' );
}

# RED.
my %why;    # stack tip -> the reasons it is NOT READY
my @files = failing_files();
if ( $rc == 124 || $rc == 137 ) {
    say_line("RED: the whole suite did not finish on the build machine within its wait, on $INTEG $TIP");
    push @{ $why{ $_->{tip} } }, "the suite did not finish on the build machine within its wait" for @in;
}
elsif ( !@files ) {
    say_line("RED: the whole suite failed (exit $rc) on $INTEG $TIP and named no file");
    push @{ $why{ $_->{tip} } }, "the integration suite failed and named no file" for @in;
}
else {
    say_line( "RED: the whole suite failed on $INTEG $TIP - " . scalar(@files) . ' file(s)' );
    for my $f (@files) {
        my ( $cause, @hit ) = attribute( $f, $tip, @in );
        say_line("FAIL $f: $cause");
        push @{ $why{ $_->{tip} } }, "$f fails ($cause)" for @hit;
    }
}
for my $s (@in) {
    if ( $why{ $s->{tip} } ) {
        not_ready( $s, join '; ', @{ $why{ $s->{tip} } } );
        next;
    }
    say_line("READY FOR REVIEW: $_ @{[ short($_) ]} (precheck passed; not implicated in the red integration run)")
        for @{ $s->{branches} };
}
reset_wt($tip);
finish( 1, 'red' );

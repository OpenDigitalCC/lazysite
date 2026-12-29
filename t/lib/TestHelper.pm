package TestHelper;
# Shared setup + subprocess helpers for the lazysite test suite.
use strict;
use warnings;
use File::Temp   qw(tempdir);
use Fcntl        qw(:flock O_WRONLY O_CREAT);
use File::Path   qw(make_path);
use File::Copy   ();
use POSIX        ();
use Time::HiRes  ();
use File::Basename qw(dirname);                   # SM1369 X2: link_engine_extensions
use Digest::SHA  qw(sha256_hex);
use Scalar::Util qw(weaken);
use FindBin;
use Exporter 'import';

our @EXPORT_OK = qw(
    gate_caps gate_predicates mirror_engine
    site_tempdir link_engine_extensions build_site_index index_extensions
    repo_root processor_path
    load_processor silence_stdout
    setup_test_site setup_minimal_site setup_auth_site setup_search_site
    run_processor run_script run_dav
    setup_dav_site dav_users_tool setup_multi_domain_site
    grant_caps add_account revoke_caps
    env_passthrough list_form_handler bound_form_token
    repo_manifest_guard repo_root_lock cannot_run
    run_cmd run_child child_timeout feed_child reap_child
    time_scale wait_until
    preserve_tracked
    changelog_text ext_lib_modules
    serviceable_docroot
);

# n977: A DOCROOT FIXTURE STANDS IN FOR THE PLATFORM'S, SO IT CARRIES THE
# PLATFORM'S MODE. The installer never creates the docroot on a real host - Hestia
# does - and install.pl ends by running the health check, which fails a docroot the
# CGI cannot write to (SM270). A bare make_path leaves the docroot at 0777 & ~umask:
# 0775 under the dev host's umask 002, 0755 under 022, and the same install then
# exited 4 on one and 0 on the other. The mode a serviceable lazysite docroot has is
# the one classification.json declares for {DOCROOT} and the check repairs to:
# 2775. Returns the path, so it can stand where make_path's result was used.
sub serviceable_docroot {
    my ($path) = @_;
    make_path($path);
    chmod 02775, $path or die "chmod $path: $!";
    return $path;
}

# SM1369 X7 (ruling 135): AN IN-TREE EXTENSION'S OWN MODULES are in its payload
# lib (extensions/<id>/lib), not in core's lib/, so `prove -l` no longer finds
# them. A test that loads one by name - most of t/unit/odoo - finds it here, as it
# found core's through -l: each payload lib is APPENDED, as the X1 rule appends
# (Lazysite::Extensions::add_payload_lib), so core's lib still resolves first.
# Only this test process: a child a test runs (a CGI, a tool, install.pl) reaches
# the payload by the product's own rule, which is what t/lint/335 and the
# upgrade journey test (t/tools/335) hold - so this runs in the test file's own
# process only ($0 a .t), never in a child that loads a test helper (OdooInject).
if ( $0 =~ /\.t\z/ ) {
    require Cwd;
    my $me   = Cwd::abs_path(__FILE__) // __FILE__;
    my $repo = $me =~ s{/t/lib/TestHelper\.pm\z}{}r;
    if ( opendir my $xd, "$repo/extensions" ) {
        for my $s ( sort grep { /\A[a-z][a-z0-9-]*\z/ } readdir $xd ) {
            my $lib = "$repo/extensions/$s/lib";
            push @INC, $lib if -f "$repo/extensions/$s.pl" && -d $lib && !-l $lib && !grep { !ref && $_ eq $lib } @INC;
        }
        closedir $xd;
    }
}

# Run a command and capture its output. LIST FORM - no shell, ever.
#
# WHY THIS EXISTS. Tests kept building a shell string and interpolating into it,
# which works until an argument contains a space and then fails in the most
# misleading way available: the command is silently re-split into different
# words, the tool under test receives nonsense, and EVERY assertion in the file
# fails at once. That reads exactly like the feature being broken.
#
# It has cost two debugging sessions in one day. `lazysite acl` looked entirely
# broken because "--docroot is required" came back for every call; the front
# door looked entirely broken because no route reached any surface. Both times
# the tool was fine and the harness was wrong, and both times the honest signal
# - "everything failed at once" - pointed at the product.
#
# Returns the combined stdout+stderr, with the exit status in $?, because a test
# that ignores stderr cannot tell a refusal from a crash.
sub run_cmd {
    my (@argv) = @_;
    return run_child( \@argv, stderr => 'merge' )->{out};
}

# SM1245: run a child and collect what it writes, never deadlocking on its pipes
# and never waiting for it without a limit.
#
# WHY THIS EXISTS. Each suite had its own copy of open3 + "read stdout to EOF,
# then stderr" (or never read stderr at all). A child that fills the stderr pipe
# (64 KiB) blocks writing it while the parent blocks reading stdout, and neither
# moves again. t/unit/dav/33 sat 95 minutes in the 2026-10-20 14:30 suite run on
# a lazysite-dav.pl child; nothing bounded it but the run's 5 h limit.
#
# So the three streams are served together (IO::Select): stdin is written while
# stdout and stderr are read, so no pipe can fill while the other end waits. A
# child still running after the timeout is killed and the TEST DIES NAMING
# ITSELF, the child and how long it waited - a failure, rather than a hang that
# names nothing.
#
#   run_child( [ $^X, $script, @args ], %opt )
#     stdin   => bytes fed to the child (default none: it reads EOF)
#     stderr  => 'pipe' (default; returned in err) | 'merge' (into out)
#                | 'inherit' (the test's own stderr) | 'discard' | a handle (to it)
#     timeout => seconds (default child_timeout())
#     label   => what the failure calls the child (default its script's name)
#   -> { out, err, status, written, stdin_error }, with the wait status in $?
#      as well. written is how much of stdin the child took; stdin_error why it
#      stopped short (EPIPE: the child exited without reading the rest).
#
# The argv is never given to a shell, as with run_cmd.
sub run_child {
    my ( $argv, %opt ) = @_;
    die "run_child: the command is an array of words\n"
        unless ref $argv eq 'ARRAY' && @$argv;
    my $mode    = $opt{stderr} // 'pipe';
    die "run_child: stderr => '$mode' is none of pipe, merge, inherit, discard or a handle\n"
        unless ref $mode || $mode =~ /^(?:pipe|merge|inherit|discard)\z/;
    my $timeout = $opt{timeout} // child_timeout();
    my $label   = $opt{label} // _child_label($argv);
    _bound_child_starts($label);
    my $stdin   = defined $opt{stdin} ? "$opt{stdin}" : '';
    # What print would have sent down a handle without layers.
    utf8::downgrade( $stdin, 1 ) or utf8::encode($stdin);

    require IO::Select;
    require IO::Handle;
    require POSIX;
    require Time::HiRes;
    pipe( my $in_r,  my $in_w )  or die "run_child: pipe: $!";
    pipe( my $out_r, my $out_w ) or die "run_child: pipe: $!";
    my ( $err_r, $err_w );
    if ( $mode eq 'pipe' ) { pipe( $err_r, $err_w ) or die "run_child: pipe: $!" }

    # Unflushed TAP would otherwise be written twice: once by us, once by the
    # child as it reopens STDOUT.
    STDOUT->flush;
    STDERR->flush;
    my $pid = fork;
    die "run_child: cannot fork: $!" unless defined $pid;
    if ( !$pid ) {
        close $in_w;
        close $out_r;
        close $err_r if $err_r;
        open STDIN,  '<&', $in_r  or POSIX::_exit(127);
        open STDOUT, '>&', $out_w or POSIX::_exit(127);
        if    ( ref $mode )           { open STDERR, '>&', $mode      or POSIX::_exit(127) }
        elsif ( $mode eq 'pipe' )    { open STDERR, '>&', $err_w     or POSIX::_exit(127) }
        elsif ( $mode eq 'merge' )   { open STDERR, '>&', \*STDOUT   or POSIX::_exit(127) }
        elsif ( $mode eq 'discard' ) { open STDERR, '>',  '/dev/null' or POSIX::_exit(127) }
        { no warnings q(exec); exec { $argv->[0] } @$argv; }
        print STDERR "run_child: cannot run $argv->[0]: $!\n";
        POSIX::_exit(127);    # never the test's END blocks, in a copy of the test
    }
    close $in_r;
    close $out_w;
    close $err_w if $err_w;

    local $SIG{PIPE} = 'IGNORE';    # a child that stops reading is not our death
    my %got  = ( out => '', err => '' );
    my %name = ( fileno($out_r) => 'out', ( $err_r ? ( fileno($err_r) => 'err' ) : () ) );
    my $rsel = IO::Select->new( $out_r, $err_r ? $err_r : () );
    my $wsel = IO::Select->new;
    my $off  = 0;
    my $stdin_error;
    if ( length $stdin ) { $in_w->blocking(0); $wsel->add($in_w) }
    else                 { close $in_w }

    my $t0       = Time::HiRes::time();
    my $deadline = $t0 + $timeout;
    while ( $rsel->count || $wsel->count ) {
        my $left = $deadline - Time::HiRes::time();
        _child_timed_out( $pid, $label, $t0, \%got ) if $left <= 0;
        my ( $r, $w ) = IO::Select->select( $rsel, ( $wsel->count ? $wsel : undef ), undef, $left );
        for my $fh ( @{ $w || [] } ) {
            my $n = syswrite $fh, $stdin, 65536, $off;
            next if !defined $n && ( $!{EAGAIN} || $!{EINTR} );
            $off += $n if defined $n;
            $stdin_error = "$!" unless defined $n;
            if ( !defined $n || $off >= length $stdin ) {    # done, or the child closed it
                $wsel->remove($fh);
                close $fh;
            }
        }
        for my $fh ( @{ $r || [] } ) {
            my $n = sysread $fh, my $chunk, 65536;
            next if !defined $n && $!{EINTR};
            if ( !$n ) { $rsel->remove($fh); close $fh; next }
            $got{ $name{ fileno $fh } } .= $chunk;
        }
    }

    # Both streams are closed, but a child can close them and carry on.
    my $status = _reap( $pid, $label, $t0, $deadline, \%got );
    return { out => $got{out}, err => $got{err}, status => $status,
        written => $off, stdin_error => $stdin_error };
}

# SM1245: for the few tests that drive a child themselves - they signal it, or
# read it while it runs, so they hold its pid - the same limit, the same failure.
#
#   feed_child( $fh, $bytes, %opt )  writes without blocking for ever; returns
#                                    the bytes written (short if the child left)
#   reap_child( $pid, %opt )         waitpid, bounded; returns the wait status
#
# %opt: timeout, label, as run_child. Give the child's stdout and stderr to
# files (open3's '>&' . fileno $fh), not to pipes nobody reads while it runs.
sub feed_child {
    my ( $fh, $bytes, %opt ) = @_;
    require IO::Select;
    require Time::HiRes;
    my $deadline = Time::HiRes::time() + ( $opt{timeout} // child_timeout() );
    local $SIG{PIPE} = 'IGNORE';
    my $was = $fh->blocking(0);
    my $sel = IO::Select->new($fh);
    my $off = 0;
    while ( $off < length $bytes ) {
        my $left = $deadline - Time::HiRes::time();
        die sprintf "%s: child %s took %d of %d bytes of its input in %ds\n", $0,
            $opt{label} // 'stdin', $off, length $bytes, ( $opt{timeout} // child_timeout() )
            if $left <= 0;
        next unless $sel->can_write($left);
        my $n = syswrite $fh, $bytes, 65536, $off;
        next if !defined $n && ( $!{EAGAIN} || $!{EINTR} );
        last unless $n;
        $off += $n;
    }
    $fh->blocking($was);
    return $off;
}

sub reap_child {
    my ( $pid, %opt ) = @_;
    require Time::HiRes;
    my $t0 = Time::HiRes::time();
    return _reap( $pid, $opt{label} // "pid $pid", $t0, $t0 + ( $opt{timeout} // child_timeout() ),
        { err => '' } );
}

sub _reap {
    my ( $pid, $label, $t0, $deadline, $got ) = @_;
    require POSIX;
    while (1) {
        my $w = waitpid $pid, POSIX::WNOHANG();
        return $? if $w == $pid || $w == -1;
        _child_timed_out( $pid, $label, $t0, $got ) if Time::HiRes::time() >= $deadline;
        Time::HiRes::sleep(0.02);
    }
}

# n984: HOW MANY CHILDREN A TEST FILE STARTS, AND HOW FAST. run_child bounded how long one
# child may run (above) but not how many a file starts: on 7 December the process counter rose
# by over 100 a second for twenty minutes, and nothing in the suite could say whether a loop
# of starts was the cause. Two bounds, both counted per test file (per process):
#
#   a rate     more than BURST starts inside WINDOW seconds: the next start waits PAUSE seconds
#              first (the window then begins afresh). A loop that starts children flat out is
#              slowed to BURST per (WINDOW + PAUSE), which no sequential test notices.
#   a ceiling  more than MAX starts in the file: the start is refused and the test DIES, naming
#              the ceiling and the command. A test that needs more starts fewer and does more in each.
#
# The defaults sit well above what the heaviest current files start (measured; the heaviest,
# t/unit/manager/228, starts about 120). Overrides, for a file that has a reason:
#   LAZYSITE_TEST_CHILD_MAX     (default 2000; 0 = no ceiling)
#   LAZYSITE_TEST_CHILD_BURST   (default 60)
#   LAZYSITE_TEST_CHILD_WINDOW  seconds (default 2)
#   LAZYSITE_TEST_CHILD_PAUSE   seconds (default 1)
#   LAZYSITE_TEST_CHILD_STATS=1 prints the file's starts, peak rate and pauses at its end (stderr).
my ( $child_starts, $child_pauses, $child_peak, @child_times ) = ( 0, 0, 0 );

sub child_start_bounds {
    my $env = sub {
        my ( $k, $d ) = @_;
        return ( $ENV{$k} // '' ) =~ /^\d+(?:\.\d+)?\z/ ? $ENV{$k} + 0 : $d;
    };
    return (
        max    => $env->( 'LAZYSITE_TEST_CHILD_MAX',    2000 ),
        burst  => $env->( 'LAZYSITE_TEST_CHILD_BURST',  60 ),
        window => $env->( 'LAZYSITE_TEST_CHILD_WINDOW', 2 ),
        pause  => $env->( 'LAZYSITE_TEST_CHILD_PAUSE',  1 ),
    );
}

sub _bound_child_starts {
    my ($label) = @_;
    require Time::HiRes;
    my %b = child_start_bounds();
    $child_starts++;
    die sprintf(
        "%s: run_child has started %d child processes in this test file and the ceiling is %d "
            . "(LAZYSITE_TEST_CHILD_MAX); refusing to start '%s'. A test that needs more starts "
            . "fewer and does more in each, or raises the ceiling for itself.\n",
        $0, $child_starts, $b{max}, $label )
        if $b{max} && $child_starts > $b{max};
    my $now = Time::HiRes::time();
    @child_times = grep { $_ > $now - $b{window} } @child_times;
    push @child_times, $now;
    $child_peak = @child_times if @child_times > $child_peak;
    if ( @child_times > $b{burst} ) {
        $child_pauses++;
        Time::HiRes::sleep( $b{pause} );
        @child_times = ();
    }
    return;
}

END {
    printf STDERR "# run_child: %d starts, peak %d in one window, %d pauses (%s)\n",
        $child_starts, $child_peak, $child_pauses, $0
        if ( $ENV{LAZYSITE_TEST_CHILD_STATS} // '' ) eq '1' && $child_starts;
}

# SM1610: ONE FACTOR FOR EVERY BOUND A TEST PUTS ON A TIME OR A DAEMON. Under
# Devel::Cover every Perl process starts and runs several times slower (the
# instrument writes its data first), so a bound that is generous plainly is
# short there, and a test that waits on a socket, a pid file or a log line fails
# for the machine's pace and not for the code's. time_scale() is that factor: 4
# when Devel::Cover is loaded or named in PERL5OPT / HARNESS_PERL_SWITCHES (what
# tools/coverage.sh sets), else 1. LAZYSITE_TEST_TIME_SCALE overrides it (a
# positive number), for a slower host or to prove a bound.
sub time_scale {
    my $v = $ENV{LAZYSITE_TEST_TIME_SCALE};
    if ( defined $v && length $v ) {
        if ( $v =~ /\A\d+(?:\.\d+)?\z/ && $v > 0 ) {
            if ( $v > 20 ) {    # a typo must not make a hung wait last for ever
                warn "TestHelper: LAZYSITE_TEST_TIME_SCALE=$v is above 20; using 20\n";
                return 20;
            }
            return $v + 0;
        }
        warn "TestHelper: LAZYSITE_TEST_TIME_SCALE='$v' is not a positive number; ignored\n";
    }
    my $covered = $INC{'Devel/Cover.pm'}
        || grep { /Devel::Cover/ } grep { defined } @ENV{qw(PERL5OPT HARNESS_PERL_SWITCHES)};
    return $covered ? 4 : 1;
}

# Wait for the EVENT a test asserts: CODE is called until it returns true (that
# value is returned) or SECS x time_scale() pass (0 is returned, so the caller's
# assertion fails and names what did not come). An optional PID - the process the
# event is waited FOR - ends the wait at once, with 0, when it has exited and been
# reaped here. Never a fixed pause followed by a check.
sub wait_until {
    my ( $code, $secs, $pid ) = @_;
    my $until = Time::HiRes::time() + ( $secs // 20 ) * time_scale();
    while ( Time::HiRes::time() < $until ) {
        my $r = $code->();
        return $r if $r;
        return 0 if $pid && waitpid( $pid, POSIX::WNOHANG() ) == $pid;
        Time::HiRes::sleep(0.05);
    }
    return 0;
}

# SM1245: how long a test waits for one child. A test's child is one CGI request
# or one tool run: five minutes leaves room for a loaded host at prove -j4 and
# still ends a hang; twenty under Devel::Cover, which makes every Perl child
# several times slower. LAZYSITE_TEST_CHILD_TIMEOUT overrides both.
sub child_timeout {
    return $ENV{LAZYSITE_TEST_CHILD_TIMEOUT} if ( $ENV{LAZYSITE_TEST_CHILD_TIMEOUT} // '' ) =~ /^\d+(\.\d+)?\z/;
    my $covered = $INC{'Devel/Cover.pm'}
        || grep { /Devel::Cover/ } grep { defined } @ENV{qw(PERL5OPT HARNESS_PERL_SWITCHES)};
    return $covered ? 1200 : 300;
}

# The name a timeout gives the child: the script perl runs, or the program.
sub _child_label {
    my ($argv) = @_;
    my @w = @$argv;
    if ( $w[0] eq $^X || $w[0] =~ m{(?:^|/)perl[\d.]*\z} ) {
        shift @w;
        return "perl $w[0]" if @w && $w[0] =~ /^-[eE]\z/;
        shift @w while @w > 1 && $w[0] =~ /^-/;
    }
    return ( $w[0] // $argv->[0] ) =~ s{.*/}{}r;
}

sub _child_timed_out {
    my ( $pid, $label, $t0, $got ) = @_;
    my $waited = Time::HiRes::time() - $t0;
    kill 'TERM', $pid;
    my $grace = Time::HiRes::time() + 5;
    until ( waitpid( $pid, POSIX::WNOHANG() ) ) {
        if ( Time::HiRes::time() >= $grace ) { kill 'KILL', $pid; waitpid $pid, 0; last }
        Time::HiRes::sleep(0.05);
    }
    my $tail = substr( $got->{err}, -400 );
    die sprintf "%s: child %s (pid %d) was still running after %ds and was killed%s\n",
        $0, $label, $pid, $waited + 0.5,
        length $tail ? "; its stderr ended:\n$tail" : '';
}

# SM269 phase 1: OWN the shared release-manifest.json, rather than lock beside
# six copies of its lifecycle.
#
# install.pl resolves its manifest as abs_path(dirname($0))/release-manifest.json
# - beside itself, by design, because that is where it sits in a release tarball.
# Six tests therefore need one at the repo root, and each had grown its own copy
# of the same three steps: build if absent, remember whether I built it, unlink
# at END if I did.
#
# Six copies of one lifecycle is what kept producing ordering bugs. A lock alone
# did not fix it: the lock serialises the tests, but each test still decides
# independently when to create and destroy a file they all share, and an END
# block firing at the wrong moment relative to another test's body is exactly the
# race the lock was supposed to remove. So the guard now owns all three steps.
#
# Hold it for as long as you need the manifest. It locks on construction, builds
# if absent, and removes at destruction ONLY if it was the one that built it - so
# an operator's own manifest is never deleted.
# The repo-root lock, on its own, for a test that DIRTIES THE SHARED REPO ROOT
# rather than building a manifest from it.
#
# WHY THIS IS SEPARATE AND EXPORTED. t/tools/01's SM271 subtest writes an
# deliberately-unclassified file into the real repo root to prove that
# build-manifest refuses it. While that file exists, EVERY concurrent
# build-manifest run over the same root refuses too - including the one inside
# repo_manifest_guard, which then dies before its caller has emitted any TAP at
# all. Under `prove -j4` over 427 files that surfaced as t/tools/03 exiting 2
# with no plan: a file that passes alone, passes in its own directory, and
# fails perhaps once in a full run.
#
# It was recorded as a suspected flake in t/tools/03 on 2026-08-14 and the note
# there says an unreproducible failure is an anecdote that decays. It was never
# flaky in the sense of "random": it failed whenever the two windows overlapped.
#
# The lock is the same one repo_manifest_guard takes, deliberately - a second
# lock would not exclude anything. Hold the returned guard for as long as the
# root is dirty, and let it go out of scope to release.
sub repo_root_lock {
    my $lock = repo_root() . '/.manifest-test.lock';
    ## no critic (RequireBriefOpen) - the handle IS the lock; it lives in the guard.
    open my $fh, '>>', $lock or die "cannot open $lock: $!";
    flock( $fh, LOCK_EX ) or die "cannot lock $lock: $!";
    return TestHelper::RootLock->new($fh);
}

{
    package TestHelper::RootLock;
    sub new { my ( $c, $fh ) = @_; return bless { fh => $fh }, $c; }
    sub DESTROY {
        my ($self) = @_;
        close $self->{fh} if $self->{fh};
        return;
    }
}

# n984: A TEST THAT CANNOT DO ITS WORK FAILS; IT NEVER SKIPS. A skip is for a
# host that lacks something the test is not about (docker, apache, root). When the
# test's own set-up fails - the manifest will not build, the install does not
# finish, the server it started does not answer - that is a defect in the tree or
# the rig, and a skip reports it as a pass: on 7 December 2026 a whole suite passed
# while every test that builds a manifest was silent. This plans one test, fails
# it with the cause, and ends the file, so the failure carries the file's name.
sub cannot_run {
    my ($why) = @_;
    require Test::More;
    my $tb = Test::More->builder;
    # A file that already ran assertions has no plan to add to: it is closed with
    # done_testing after the failure. One that has not planned plans the one failure.
    my $ran = $tb->current_test;
    Test::More::plan( tests => 1 ) unless $tb->has_plan || $ran;
    Test::More::fail( "the test could not do its work: $why" );
    Test::More::diag( "A test that cannot do its work FAILS (n984): $why" );
    Test::More::done_testing() unless $tb->has_plan;
    exit 1;
}

sub repo_manifest_guard {
    my $root = repo_root();
    my $lock = "$root/.manifest-test.lock";
    ## no critic (RequireBriefOpen) - the handle IS the lock; it lives in the guard.
    open my $fh, '>>', $lock or die "cannot open $lock: $!";
    flock( $fh, LOCK_EX ) or die "cannot lock $lock: $!";

    my $mf    = "$root/release-manifest.json";
    my $built = 0;

    # A PRE-EXISTING manifest is never trusted, and that is the whole fix.
    #
    # release-manifest.json is a gitignored BUILD artefact. It is left behind by
    # any local release build and by an earlier test run that died before its
    # guard could clean up, and its CONTENT can describe a tree that no longer
    # exists. Tests here compare files against it, so a stale one produces drift
    # that has nothing to do with what they are testing - which is exactly how
    # t/tools/03's deploy-gap assertion appeared to fail intermittently. It was
    # never intermittent: it failed whenever a stale manifest happened to be
    # lying around and passed whenever one did not.
    #
    # An mtime check is not good enough - the first attempt at this used one,
    # and `cp` of an old manifest gives it a new mtime with stale content, which
    # is precisely the case that arises when someone restores a backup. So: set
    # any existing manifest aside, ALWAYS build a fresh one, and put the
    # original back afterwards. Costs about a second per guard and removes the
    # entire class.
    my $saved;
    if ( -f $mf ) {
        # OUT of the repo: the manifest builder refuses any unclassified file
        # in the tree, so a set-aside copy beside it fails the very build we
        # are about to run.
        $saved = "/tmp/lazysite-manifest-saved-$$.json";
        # move(), not rename(): /tmp is a different filesystem from /srv on
        # this host, and rename() cannot cross one.
        File::Copy::move( $mf, $saved )
            or die "TestHelper: cannot set aside $mf: $!";
    }

    # n984: the manifest is built once per tree state (t/lib/ManifestCache.pm), and
    # a refused build DIES here, naming the files the builder refused. A caller
    # never skips on it: a suite that cannot build its manifest is a failed suite.
    # Loaded here, not at the top: a scratch tree that copies this file but not
    # ManifestCache.pm still works for everything that never needs the manifest.
    my $cached = eval { require ManifestCache; ManifestCache::cached_manifest( root => $root ) };
    my $why    = $@;
    if ( !defined $cached || !File::Copy::copy( $cached, $mf ) || !-s $mf ) {
        File::Copy::move( $saved, $mf ) if $saved && -f $saved;
        die "TestHelper: no release manifest for $root: "
            . ( length $why ? $why : "cannot copy the cached $cached to $mf: $!\n" );
    }
    $built = 1;

    return TestHelper::ManifestGuard->new( $fh, $mf, $built, $saved );
}

{
    package TestHelper::ManifestGuard;

    sub new {
        my ( $c, $fh, $mf, $built, $saved ) = @_;
        return bless { fh => $fh, mf => $mf, built => $built, saved => $saved },
            $c;
    }

    # The manifest path, for a test that wants to read it.
    sub path { return $_[0]->{mf} }

    sub DESTROY {
        my ($self) = @_;
        # Remove BEFORE releasing the lock, or the next waiter can see a file
        # that is about to vanish - which is the original race in miniature.
        unlink $self->{mf} if $self->{built} && -f $self->{mf};
        # Put the developer's own build artefact back, if we set one aside.
        File::Copy::move( $self->{saved}, $self->{mf} )
            if $self->{saved} && -f $self->{saved};
        close $self->{fh} if $self->{fh};    # flock releases on close
        return;
    }
}

# SM1673 (ruled by the owner, 28 December 2026): THE FORM HANDLER IS ON WHEN IT IS LISTED. A site
# the installer made lists `extensions/form-handler.pl` in lazysite.conf; a test site built by
# hand lists it through this, called before the handler is run. It adds the entry when it is not
# there (under an existing `extensions:` list, or as a new one) and touches nothing else.
sub list_form_handler {
    my ($docroot) = @_;
    my $conf = "$docroot/lazysite/lazysite.conf";
    make_path("$docroot/lazysite");
    my @lines;
    if ( open my $in, '<', $conf ) { @lines = <$in>; close $in }
    return if grep { /^\s+-\s+extensions\/form-handler\.pl\s*$/ } @lines;
    my ($at) = grep { $lines[$_] =~ /^extensions\s*:\s*$/ } 0 .. $#lines;
    if ( defined $at ) { splice @lines, $at + 1, 0, "  - extensions/form-handler.pl\n" }
    else {
        $lines[-1] .= "\n" if @lines && $lines[-1] !~ /\n\z/;
        push @lines, "extensions:\n", "  - extensions/form-handler.pl\n";
    }
    open my $out, '>', $conf or die "$conf: $!";
    print {$out} @lines;
    close $out;
    return;
}

# SM1673: THE TOKEN A FORM POST CARRIES, MADE BY THE HANDLER'S OWN FUNCTION. The token of the
# old kind (an HMAC of the stamp alone) is taken only for a stamp earlier than the moment the
# handler first ran on the site, so a test that posts with one passes or fails by how long the
# test has been running. A test that posts as a browser would posts this: the token for the
# secret, the stamp, the form name (`_form`) and the page (`_page`, '' when the post carries
# none). The function is lifted from extensions/form-handler.pl and compiled, so the encoding
# is the product's and is written nowhere else (t/unit/forms/1690 holds that the render makes
# the same token).
my $FORM_TOKEN_READY;

sub bound_form_token {
    my ( $secret, $ts, $form, $page ) = @_;
    unless ($FORM_TOKEN_READY) {
        my $path = repo_root() . '/extensions/form-handler.pl';
        open my $in, '<', $path or die "TestHelper: cannot read $path: $!\n";
        local $/;
        my $src = <$in>;
        close $in;
        my ($bytes) = $src =~ /^(sub _token_bytes \{.*?^\})/ms;
        my ($token) = $src =~ /^(sub form_token \{.*?^\})/ms;
        die "TestHelper: $path has no form_token or _token_bytes\n" unless $bytes && $token;
        eval "package TestHelper::FormToken; use strict; use warnings; use Digest::SHA qw(hmac_sha256_hex); $bytes\n$token\n1"
            or die "TestHelper: cannot compile form_token: $@";
        $FORM_TOKEN_READY = 1;
    }
    return TestHelper::FormToken::form_token( $ts, $secret, $form, $page // '' );
}

# Coverage passthrough (review D3): a test that rebuilds %ENV from scratch for
# a CGI child drops PERL5OPT, so tools/coverage.sh's Devel::Cover
# instrumentation never reaches the child and the CGI reports "not measured".
# Splice this into the front of the rebuilt list:
#   local %ENV = ( env_passthrough(), DOCUMENT_ROOT => ..., ... );
# (The RHS is evaluated against the ORIGINAL %ENV before the assignment, so
# this is safe inside the `local %ENV = (...)` idiom.) Empty outside coverage
# runs, so normal prove behaviour is unchanged.
sub env_passthrough {
    # SM1369 X3: and the two the dev server's rule reads (OdooTest::enable_odoo
    # sets them), so a child finds the checkout's extensions - the hooks' code -
    # as the test process does. Empty when no test set them.
    return map { $_ => $ENV{$_} } grep { defined $ENV{$_} } qw(PERL5OPT PERL5LIB LAZYSITE_DEV_SERVER LAZYSITE_EXTENSION_DIRS);
}

# SM095: capabilities live on GROUPS now, not on accounts. Grant some to a user by
# putting them in a per-user role group carrying those caps; revoke by clearing
# them. Writes the auth files DIRECTLY (no users-tool subprocess) - the suite makes
# thousands of these, and forking the tool each time exhausts resources.
# SM754: a docroot for a test, ONE LEVEL DOWN from the temporary directory that
# CLEANUP removes.
#
# The engine writes beside a docroot by design - the private store at
# <docroot>-lazysite-private (t/lint/51), the Hestia layout's extensions/ tools/
# lib/ at ../ - and File::Temp cleans only the directory it made. A bare
# tempdir() docroot therefore leaks its siblings into /tmp: 15,386 entries and
# 356 MB on the dev host when this was written, and one of them - a leaked
# /tmp/extensions/stats.pl - made a "extension not found" assertion pass for the
# wrong reason (t/unit/daemon/05, where this was first done by hand).
#
# Returns the docroot path; everything the engine writes beside it lands
# inside the tempdir and goes with it. Pass a name for the leaf (default
# public_html, the Hestia shape) when a test cares what the docroot is called.
# extensions => 1 puts real copies of the repo's extensions at DOCROOT/../extensions,
# where the extension registry looks. A test that asks what an extension owns or whether
# it is enabled needs them; under a bare tempdir() that path is /tmp/extensions, and
# such tests passed on whatever another test had left in /tmp - until a reboot
# cleared it. Copies, not symlinks: the registry refuses a symlinked extension
# (SM152).
sub site_tempdir {
    my (%o) = @_;
    my $t   = File::Temp::tempdir( CLEANUP => 1 );
    my $d   = "$t/site/" . ( $o{leaf} // 'public_html' );
    # n977: the docroot's mode must not be the umask's. 0775, what this tree had
    # under the dev host's umask 002, and NOT 02775: setgid is inherited by every
    # directory made beneath it, which t/unit/payments/76 and 78 (a 0700 store)
    # correctly refuse. serviceable_docroot (02775) is for the install fixtures.
    make_path($d);
    chmod 0775, $d or die "chmod $d: $!";
    if ( $o{extensions} ) {
        my $src = repo_root() . '/extensions';
        make_path("$t/site/extensions");
        opendir my $pd, $src or die "$src: $!";
        for my $f ( grep { /\A[A-Za-z0-9_.-]+\.pl\z/ } readdir $pd ) {
            File::Copy::copy( "$src/$f", "$t/site/extensions/$f" ) or die "copy $f: $!";
            # SM1369 X7: and its payload beside it, as the installer lays it out, so a
            # descriptor run from the copy finds its own modules (extensions/<id>/lib).
            ( my $stem = $f ) =~ s/\.pl\z//;
            _copy_tree( "$src/$stem", "$t/site/extensions/$stem" ) if -d "$src/$stem" && !-l "$src/$stem";
        }
        closedir $pd;
    }
    return $d;
}

# SM1369 X2: THE ENGINE'S EXTENSIONS BESIDE A TEST SITE, by one link. A test
# that enables an in-tree extension by hand (writing lazysite.conf) and then
# reaches one of its declared actions through a door needs the extension in
# the site's registry (DOCROOT/../extensions) with its payload lib, because the
# loader finds the handler there and nowhere else. A LINKED DIRECTORY, not
# copies: the registry refuses a linked descriptor file (SM152) and the loader a
# linked payload (X1), and neither is - the directory above them is. The index
# records the payload lib by this path and the loader compares the real file,
# so the engine's own copy on the test process's @INC is not a second one.
sub link_engine_extensions {
    my ($docroot) = @_;
    my $base      = dirname($docroot);
    my $dir       = "$base/extensions";
    return $dir if -e $dir;
    symlink repo_root() . '/extensions', $dir or die "link $dir: $!";
    return $dir;
}

# SM1369 X2: build a test site's extension index as install.pl builds one - in
# a child with the engine's lib and nothing else on @INC, so what is indexed is
# what a door will read. Dies when the build could not write; returns its lines.
sub build_site_index {
    my ($docroot) = @_;
    my $root      = repo_root();
    my $r         = run_child(
        [ $^X, "-I$root/lib", '-MLazysite::Manager::Extensions', '-e',
            'exit Lazysite::Manager::Extensions::rebuild_hook_index_main(@ARGV)', $docroot ],
        stderr => 'inherit' );
    die "the extension index of $docroot was not built: $r->{out}\n" if $r->{status};
    return $r->{out};
}

# SM1369 X5: THE HOOK INDEX A FIXTURE SITE NEEDS before the processor serves,
# injects, includes or renders anything an extension declares (its assets, its
# components, its template variables). On a real site the manager writes it on
# enable, disable, save and upgrade; a test that writes `extensions:` into the
# conf by hand builds it here, from the copies site_tempdir(extensions => 1)
# laid at DOCROOT/../extensions (made here when the test did not ask for them).
# Returns what rebuild_hook_index returns.
sub index_extensions {
    my ($docroot) = @_;
    my $base = $docroot;
    $base =~ s{/[^/]+/?\z}{};
    unless ( -d "$base/extensions" ) {
        my $src = repo_root() . '/extensions';
        make_path("$base/extensions");
        opendir my $pd, $src or die "$src: $!";
        for my $f ( grep { /\A[A-Za-z0-9_.-]+\.pl\z/ } readdir $pd ) {
            File::Copy::copy( "$src/$f", "$base/extensions/$f" ) or die "copy $f: $!";
            ( my $stem = $f ) =~ s/\.pl\z//;
            _copy_tree( "$src/$stem", "$base/extensions/$stem" ) if -d "$src/$stem" && !-l "$src/$stem";
        }
        closedir $pd;
    }
    require Lazysite::Manager::Extensions;
    no warnings 'once';
    local $Lazysite::Manager::Extensions::DOCROOT = $docroot;
    # The build checks that a hook's module is found nowhere on @INC but the
    # fixture's own payload lib (C-3). This process carries the repository's
    # in-tree payload libs on @INC for its own `use` lines (above); a site's
    # processes never do, so they are left out of the build's view.
    local @INC = grep { ref || !m{/extensions/[A-Za-z0-9_-]+/lib\z} } @INC;
    return Lazysite::Manager::Extensions::rebuild_hook_index();
}

sub _copy_tree {
    my ( $from, $to ) = @_;
    make_path($to);
    opendir my $dh, $from or die "$from: $!";
    for my $e ( grep { !/\A\.\.?\z/ } readdir $dh ) {
        next if -l "$from/$e";
        if    ( -d "$from/$e" ) { _copy_tree( "$from/$e", "$to/$e" ) }
        elsif ( -f "$from/$e" ) { File::Copy::copy( "$from/$e", "$to/$e" ) or die "copy $from/$e: $!" }
    }
    closedir $dh;
    return;
}

sub grant_caps {
    my ( $docroot, $user, @caps ) = @_;
    my $group = "role-$user";
    _gc_add_member( $docroot, $group, $user );
    _gc_set_caps( $docroot, $group, { map { $_ => 1 } @caps } );
    return $group;
}

# An account that EXISTS: a line in lazysite/auth/users. grant_caps writes only
# the group side, which is enough for a capability lookup and not for anything
# that asks whether the account is real (the scheduler's job identity does,
# SM755). The credential is a placeholder; nothing in a unit test logs in as it.
sub add_account {
    my ( $docroot, $user ) = @_;
    my $dir = "$docroot/lazysite/auth";
    make_path($dir) unless -d $dir;
    open my $fh, '>>', "$dir/users" or die "users: $!";
    print {$fh} "$user:x\n";
    close $fh;
    return;
}

sub revoke_caps {
    my ( $docroot, $user, @caps ) = @_;
    _gc_set_caps( $docroot, "role-$user", { map { $_ => 0 } @caps } );
    return;
}

sub _gc_groups_file { "$_[0]/lazysite/auth/groups" }
sub _gc_gs_file     { "$_[0]/lazysite/auth/groups-settings.json" }

sub _gc_read_groups {
    my ($docroot) = @_;
    my %g;
    open my $fh, '<', _gc_groups_file($docroot) or return %g;
    while (<$fh>) {
        chomp; s/^\s+|\s+$//g; next if /^#/ || !length;
        my ( $grp, $mem ) = split /:\s*/, $_, 2;
        next unless defined $mem;
        $g{$grp} = [ map { s/^\s+|\s+$//gr } split /,/, $mem ];
    }
    close $fh;
    return %g;
}

sub _gc_add_member {
    my ( $docroot, $group, $user ) = @_;
    my %g = _gc_read_groups($docroot);
    $g{$group} ||= [];
    push @{ $g{$group} }, $user unless grep { $_ eq $user } @{ $g{$group} };
    open my $w, '>', _gc_groups_file($docroot) or die "groups: $!";
    for my $grp ( sort keys %g ) {
        print {$w} "$grp: " . join( ', ', @{ $g{$grp} } ) . "\n" if @{ $g{$grp} };
    }
    close $w;
}

sub _gc_set_caps {
    my ( $docroot, $group, $caps ) = @_;
    require JSON::PP;
    my $f  = _gc_gs_file($docroot);
    my $gs = {};
    if ( open my $fh, '<', $f ) {
        local $/;
        $gs = eval { JSON::PP::decode_json(<$fh>) } || {};
        close $fh;
    }
    $gs->{$group} ||= { label => $group };
    for my $k ( keys %$caps ) {
        if ( $caps->{$k} ) { $gs->{$group}{$k} = 1 }
        else               { delete $gs->{$group}{$k} }
    }
    open my $w, '>', $f or die "groups-settings: $!";
    print {$w} JSON::PP::encode_json($gs);
    close $w;
}

# SM662: THE GATE TABLE, READ ONCE.
#
# %need used to hold predicates - sub { $_[0]->{manage_data} } - so every suite
# that wanted to know which capability an action needs wrote its own regex over
# the sub body, and six of them did, slightly differently. The table is
# declarative now (an arrayref is ANY-OF, 'ALWAYS' means none), so the answer
# is data and this is the one place that extracts it.
#
# Returns: ( action => { cap => 1, ... } ), an EMPTY hash meaning the action
# needs no capability.
# SM662 / A1: THE GATE IS A MODULE NOW, so this reads the module.
#
# It used to string-eval the %need_caps literal out of the CGI's source, and
# `or return ()` on no match - which was survivable while the table lived there
# and is a trap now that it can move: six lint suites read the gate through this
# helper, and an empty answer makes every one of them pass on nothing. So a
# missing or empty table DIES here. A vacuous gate check is worse than no gate
# check, because it reports success.
#
# The independence the old comment claimed - "rebuilt here rather than imported,
# so a fault in the script's own rebuild cannot cancel itself out" - is kept by
# t/lint/98, which asserts the CGI declares no gate of its own and consumes this
# one. That is the property; reading the same declaration twice was never it.
# SM1369 X2: THE MERGED TABLE. The actions and capabilities the in-tree
# extensions declare join core's tables from an index built in memory from
# their descriptors (Manager::Extensions::engine_hook_index), exactly as a
# site's index fills a door's tables - so a lint reading the gate, the twins or
# the capability map reads what both doors decide with, extension rows
# included. Once per process; the index is returned for a lint that wants it.
my $ENGINE_INDEX;

sub mirror_engine {
    return $ENGINE_INDEX if $ENGINE_INDEX;
    require Lazysite::Manager::Extensions;
    $ENGINE_INDEX = Lazysite::Manager::Extensions::mirror_engine_index();
    return $ENGINE_INDEX;
}

sub gate_caps {
    my ($src) = @_;    # kept for signature compatibility; the module is the source
    require Lazysite::ControlApi::Actions;
    mirror_engine();
    my $decl = Lazysite::ControlApi::Actions::need_caps();
    die "TestHelper::gate_caps: the gate table is empty or unreachable - every "
        . "check that reads it would pass on nothing\n"
        unless ref $decl eq 'HASH' && %{$decl};
    my %out;
    for my $act ( keys %{$decl} ) {
        my $d = $decl->{$act};
        $out{$act} = ( !ref $d && $d eq 'ALWAYS' )
            ? {}
            : { map { $_ => 1 } @{ $d || [] } };
    }
    return %out;
}

# The same table as PREDICATES, for a caller that wants to run the gate rather
# than read it. Rebuilt here rather than imported from the script under test,
# so a fault in the script's own rebuild cannot cancel itself out.
sub gate_predicates {
    my ($src) = @_;
    my %caps = gate_caps($src);
    my %need;
    for my $act ( keys %caps ) {
        my @c = keys %{ $caps{$act} };
        $need{$act} = @c
            ? sub { my $h = shift; scalar grep { $h->{$_} } @c }
            : sub { 1 };
    }
    return %need;
}

# SM946: THE ONE READER OF THE CHANGELOG. CHANGELOG.md holds the current minor
# line and Unreleased; earlier releases are in docs/releases/CHANGELOG-archive.md.
# A check about the current entries reads the live file (the default); a check
# about history - every tag has a section, everything shipped is marked shipped -
# passes history => 1 and gets both, live first.
sub changelog_text {
    my (%o) = @_;
    my $root = repo_root();
    my @f = ("$root/CHANGELOG.md");
    push @f, "$root/docs/releases/CHANGELOG-archive.md" if $o{history};
    my $t = '';
    for my $f (@f) {
        open my $fh, '<:utf8', $f or die "$f: $!";
        local $/;
        $t .= <$fh> . "\n";
        close $fh;
    }
    return $t;
}

sub repo_root {
    my $bin = $FindBin::Bin;
    for my $up ( '.', '..', '../..', '../../..' ) {
        my $p = "$bin/$up/lazysite-processor.pl";
        if ( -f $p ) {
            my $r = "$bin/$up";
            require Cwd;
            return Cwd::abs_path($r);
        }
    }
    die "TestHelper: cannot find repo root from $bin\n";
}

# Every module of an in-tree extension's payload lib (extensions/<id>/lib), at any
# depth: the production Perl the quality gates sweep beside lib/ (review F2.2).
sub ext_lib_modules {
    my ($root) = @_;
    require File::Find;
    my @pm;
    for my $lib ( sort glob("$root/extensions/*/lib") ) {
        next unless -d $lib;
        File::Find::find( { no_chdir => 1, wanted => sub { push @pm, $File::Find::name if -f $_ && /\.pm\z/ } }, $lib );
    }
    return sort @pm;
}

sub processor_path {
    return repo_root() . "/lazysite-processor.pl";
}

# Load the processor into the current Perl process so its subs become
# callable as main::func(). The processor calls main() at the bottom,
# which will produce a 404 for the test URL - we silence STDOUT around
# the `do` so that noise doesn't pollute the TAP stream.
sub load_processor {
    my ($docroot) = @_;
    $ENV{DOCUMENT_ROOT} = $docroot;
    $ENV{REDIRECT_URL}  = '/__testhelper_nonexistent__';
    $ENV{REQUEST_METHOD} //= 'GET';
    $ENV{QUERY_STRING}   //= '';

    my $proc = processor_path();
    my $result;

    open( my $null, '>', '/dev/null' ) or die "open /dev/null: $!\n";
    # Save and redirect STDOUT/STDERR at the fd level so bare print and
    # log_event() inside the processor go to /dev/null during load.
    # Test::Builder stashes its own dup at import time and is unaffected.
    open( my $saved,  '>&', \*STDOUT ) or die "dup STDOUT: $!\n";
    open( my $savede, '>&', \*STDERR ) or die "dup STDERR: $!\n";
    open( STDOUT,     '>&', $null )    or die "redir STDOUT: $!\n";
    open( STDERR,     '>&', $null )    or die "redir STDERR: $!\n";

    {
        # `do` inherits the caller's package. The processor has no
        # `package` declaration of its own, so without this block its
        # subs would be defined in TestHelper::* instead of main::*.
        package main;
        $result = do $proc;
    }
    my $err = $@;

    open( STDOUT, '>&', $saved )  or warn "restore STDOUT: $!\n";
    open( STDERR, '>&', $savede ) or warn "restore STDERR: $!\n";
    close $saved;
    close $savede;
    close $null;

    die "TestHelper: processor load failed: $err\n" if $err;
    return 1;
}

sub silence_stdout(&) {
    my ($code) = @_;
    open( my $null,  '>',  '/dev/null' ) or die $!;
    open( my $saved, '>&', \*STDOUT )    or die $!;
    open( STDOUT,    '>&', $null )       or die $!;
    my $r = eval { $code->() };
    my $e = $@;
    open( STDOUT, '>&', $saved );
    close $saved;
    close $null;
    die $e if $e;
    return $r;
}

# --- Fixture builders ---

sub setup_minimal_site {
    my ($docroot) = @_;
    make_path("$docroot/lazysite");

    open my $cf, '>', "$docroot/lazysite/lazysite.conf" or die $!;
    print $cf "site_name: Test\nsite_url: http://localhost\n";
    close $cf;

    open my $idx, '>', "$docroot/index.md" or die $!;
    print $idx "---\ntitle: Home\n---\nHome page.\n";
    close $idx;

    open my $nf, '>', "$docroot/404.md" or die $!;
    print $nf "---\ntitle: Not Found\n---\nNot found.\n";
    close $nf;
}

sub setup_test_site {
    my ($docroot) = @_;
    make_path("$docroot/lazysite/cache");
    make_path("$docroot/lazysite/templates");
    # D013: layouts live at lazysite/layouts/NAME/layout.tt; write a
    # 'test' layout and point the conf at it. Themes are optional;
    # this fixture renders without a theme.
    make_path("$docroot/lazysite/layouts/test");

    open my $cf, '>', "$docroot/lazysite/lazysite.conf" or die $!;
    print $cf "site_name: Test\nsite_url: http://localhost\nlayout: test\n";
    close $cf;

    open my $vf, '>', "$docroot/lazysite/layouts/test/layout.tt" or die $!;
    print $vf '<!DOCTYPE html><html><head><title>[% page_title %]</title></head>'
        . '<body>[% content %]</body></html>';
    close $vf;

    open my $idx, '>', "$docroot/index.md" or die $!;
    print $idx "---\ntitle: Home\n---\nHome page.\n";
    close $idx;

    open my $nf, '>', "$docroot/404.md" or die $!;
    print $nf "---\ntitle: Not Found\n---\nNot found.\n";
    close $nf;

    open my $api, '>', "$docroot/api-test.md" or die $!;
    print $api "---\ntitle: API\napi: true\n---\n{\"status\": \"ok\"}\n";
    close $api;

    open my $raw, '>', "$docroot/raw-test.md" or die $!;
    print $raw "---\ntitle: Raw\nraw: true\n---\nRaw content.\n";
    close $raw;
}

sub setup_auth_site {
    my ($docroot) = @_;
    setup_test_site($docroot);
    make_path("$docroot/lazysite/auth");

    open my $uf, '>', "$docroot/lazysite/auth/users" or die $!;
    print $uf "alice:" . sha256_hex('password') . "\n";
    print $uf "bob:" . sha256_hex('bobpass') . "\n";
    close $uf;

    open my $gf, '>', "$docroot/lazysite/auth/groups" or die $!;
    print $gf "admins: alice\nmembers: alice, bob\n";
    close $gf;

    open my $pf, '>', "$docroot/protected.md" or die $!;
    print $pf "---\ntitle: Protected\nauth: required\n---\nProtected.\n";
    close $pf;

    open my $af, '>', "$docroot/admins-only.md" or die $!;
    print $af "---\ntitle: Admins\nauth: required\nauth_groups:\n  - admins\n---\nAdmin.\n";
    close $af;

    open my $lf, '>', "$docroot/login.md" or die $!;
    print $lf "---\ntitle: Login\nauth: none\n---\nLogin.\n";
    close $lf;

    open my $cf, '>>', "$docroot/lazysite/lazysite.conf" or die $!;
    # C-1 / D017: tests simulate an upstream auth proxy that sets
    # HTTP_X_REMOTE_* env vars. With auth_proxy_trusted: true the
    # processor trusts those without the LAZYSITE_AUTH_TRUSTED sentinel.
    print $cf "auth_redirect: /login\nauth_proxy_trusted: true\nauth_proxy_trusted_from: 127.0.0.1\n";
    close $cf;
}

sub setup_search_site {
    my ($docroot) = @_;
    setup_test_site($docroot);
    make_path("$docroot/lazysite/templates/registries");

    # Writeable: generates a search-index.json-like array of pages.
    open my $tf, '>', "$docroot/lazysite/templates/registries/search-index" or die $!;
    print $tf <<'EOF';
[%- FOREACH p IN pages %]
[%- IF p.searchable -%]
{"title":"[% p.title %]","url":"[% p.url %]"}
[%- END -%]
[% END %]
EOF
    close $tf;

    open my $s1, '>', "$docroot/searchable.md" or die $!;
    print $s1 "---\ntitle: Searchable Post\nregister:\n  - search-index\nsearch: true\n---\nFindable.\n";
    close $s1;

    open my $s2, '>', "$docroot/hidden.md" or die $!;
    print $s2 "---\ntitle: Hidden Post\nregister:\n  - search-index\nsearch: false\n---\nHidden.\n";
    close $s2;
}

# Run the processor as a subprocess and capture CGI output (headers+body).
sub run_processor {
    my ( $docroot, $uri, %override ) = @_;
    my $proc = processor_path();
    local %ENV = %ENV;
    $ENV{DOCUMENT_ROOT}  = $docroot;
    $ENV{REDIRECT_URL}   = $uri;
    $ENV{REQUEST_METHOD} = 'GET' unless defined $ENV{REQUEST_METHOD};
    $ENV{QUERY_STRING}   = ''    unless defined $ENV{QUERY_STRING};

    # SM1129: a site that trusts a proxy's identity headers names WHICH peer in
    # auth_proxy_trusted_from, and the tests stand in for that proxy on loopback.
    # Only for such a site, so no other test's address changes under it.
    if ( !defined $ENV{REMOTE_ADDR} && open my $cf, '<', "$docroot/lazysite/lazysite.conf" ) {
        local $/;
        $ENV{REMOTE_ADDR} = '127.0.0.1' if ( <$cf> // '' ) =~ /^auth_proxy_trusted_from\s*:/m;
        close $cf;
    }

    # User overrides last
    for my $k ( keys %override ) {
        if ( defined $override{$k} ) {
            $ENV{$k} = $override{$k};
        } else {
            delete $ENV{$k};
        }
    }
    return run_child( [ $^X, $proc ], stderr => 'discard' )->{out};
}

# Run any script at repo root (e.g. lazysite-manager-api.pl) as subprocess.
sub run_script {
    my ( $rel_script, %opts ) = @_;
    my $root   = repo_root();
    my $script = "$root/$rel_script";
    local %ENV = %ENV;
    for my $k ( keys %{ $opts{env} || {} } ) {
        $ENV{$k} = $opts{env}{$k};
    }
    # open2 left the child's stderr on the test's; qx sent it to /dev/null.
    return run_child( [ $^X, $script ], stdin => $opts{stdin},
        stderr => defined $opts{stdin} ? 'inherit' : 'discard' )->{out};
}

# SM070: drive lazysite-dav.pl as a CGI subprocess.
#   run_dav($docroot, $method, $path, %opt)
# %opt keys are passed through as CGI environment variables
# (HTTP_AUTHORIZATION, HTTP_DEPTH, HTTP_DESTINATION, REMOTE_ADDR, ...),
# except `body`, which is fed on STDIN. CONTENT_LENGTH is derived from
# the body unless given. The failed-auth sleep is disabled by default
# so the suite stays fast. Returns a hashref:
#   { code, headers (lc-keyed hashref), body, raw, stderr }
sub run_dav {
    my ( $docroot, $method, $path, %opt ) = @_;
    my $body = delete $opt{body};
    $body = '' unless defined $body;

    my $script = repo_root() . "/lazysite-dav.pl";
    local %ENV = %ENV;
    $ENV{DOCUMENT_ROOT}           = $docroot;
    $ENV{REQUEST_METHOD}          = $method;
    $ENV{PATH_INFO}               = $path;
    $ENV{SCRIPT_NAME}             = '/dav'      unless exists $opt{SCRIPT_NAME};
    $ENV{REMOTE_ADDR}             = '127.0.0.1' unless exists $opt{REMOTE_ADDR};
    $ENV{LAZYSITE_DAV_FAIL_DELAY} = 0 unless exists $opt{LAZYSITE_DAV_FAIL_DELAY};
    $ENV{CONTENT_LENGTH}          = length($body)
        if length($body) && !exists $opt{CONTENT_LENGTH};

    for my $k ( keys %opt ) {
        if ( defined $opt{$k} ) { $ENV{$k} = $opt{$k} }
        else                    { delete $ENV{$k} }
    }

    my $res  = run_child( [ $^X, $script ], stdin => $body );
    my $out  = $res->{out};
    my $eout = $res->{err};

    my ($code) = $out =~ /^Status:\s*(\d+)/;
    my ( $hblock, $rbody ) = split /\r\n\r\n/, $out, 2;
    my %headers;
    for my $line ( split /\r\n/, $hblock // '' ) {
        next unless $line =~ /^([^:]+):\s*(.*)$/;
        my ( $k, $v ) = ( lc $1, $2 );
        $headers{$k} = exists $headers{$k} ? "$headers{$k}\n$v" : $v;
    }
    return {
        code    => $code,
        headers => \%headers,
        body    => $rbody // '',
        raw     => $out,
        stderr  => $eout,
    };
}

# SM070: run tools/lazysite-users.pl quietly, returning its exit code.
sub dav_users_tool {
    my ( $docroot, @args ) = @_;
    my $root = repo_root();
    run_child( [ $^X, "$root/tools/lazysite-users.pl", '--docroot', $docroot, @args ] );
    return $? >> 8;
}

# SM070: build a docroot with WebDAV enabled and one webdav-capable
# user, returning { docroot, user, password, auth }. Options: user,
# password, webdav ('on'/'off'), scope, conf (full conf body), no_user.
sub setup_dav_site {
    my (%o) = @_;
    require MIME::Base64;
    my $d = tempdir( CLEANUP => 1 );
    make_path("$d/lazysite/auth");
    make_path("$d/content");

    my $conf = defined $o{conf} ? $o{conf} : "webdav_enabled: true\n";
    open my $cf, '>', "$d/lazysite/lazysite.conf" or die "conf: $!";
    print $cf $conf;
    close $cf;

    my $user = defined $o{user}     ? $o{user}     : 'deploy';
    my $pass = defined $o{password} ? $o{password} : 'secret-long-enough';    # SM1041
    unless ( $o{no_user} ) {
        dav_users_tool( $d, 'add', $user, $pass );
        # SM095: webdav is a group capability now. Default a content-publishing
        # role (webdav + content/nav/forms - the old webdav->content inheritance);
        # pass caps => [...] for a different set, or webdav => 'off' for none.
        if ( ( $o{webdav} // 'on' ) ne 'off' ) {
            my @caps = $o{caps} ? @{ $o{caps} }
                :   qw(webdav manage_content manage_nav manage_forms);
            grant_caps( $d, $user, @caps );
        }
        # SM165: confinement is on the DOMAIN now. Register a domain rooted at the
        # requested content root and allowed to this user's role group, so the
        # member is confined to it (replaces the SM155 group dav_scope). The
        # scope value is normalised to a docroot-relative content root.
        if ( defined $o{scope} ) {
            ( my $cr = $o{scope} ) =~ s{^/+}{};
            $cr =~ s{/+$}{};
            open my $ap, '>>', "$d/lazysite/lazysite.conf" or die "conf: $!";
            print $ap "alias_hosts: scoped.test\n";
            print $ap "alias.scoped.test.content_root: $cr\n";
            print $ap "alias.scoped.test.allowed_groups: role-$user\n";
            close $ap;
        }
    }
    my $auth = 'Basic ' . MIME::Base64::encode_base64( "$user:$pass", '' );
    return { docroot => $d, user => $user, password => $pass, auth => $auth };
}

# ---------------------------------------------------------------------
# A MULTI-DOMAIN instance, because a single-site fixture cannot fail the
# way this software actually fails.
#
# Ten defects surfaced in one week of real multi-site use, every suite
# green throughout, and each needed TWO SITES ON ONE INSTANCE to appear:
#
#   SM436  a domain configured under a name no request carries served the
#          PRIMARY's site - needs a domain that is not the default
#   SM440  an alias 301'd into a 404 on its own host, and SERVED that
#          site's page under a NEIGHBOUR's domain - needs a neighbour
#   SM441  a page previewed in the default theme - needs a domain whose
#          presentation differs from the primary's
#   SM443  a per-domain nav save replaced the shared one - needs a domain
#          that inherits and one that does not
#
# On one site the docroot IS the content root, the Host always matches,
# and "the primary" and "this domain" are the same thing - so the bugs
# are unreachable and the tests pass truthfully while describing a shape
# the estate no longer has.
#
# SM440's filing puts the requirement plainly: the regression test has to
# be one a single-site instance CANNOT pass. This builds that instance.
#
# Returns { docroot, domains => { key => {host, root, ...} } }. Every
# domain gets a real content root with an index page, so a render or a
# walk finds something.
#
#   primary    the docroot itself - content root '', the default site
#   alpha      its own content root, its own layout/theme/nav
#   beta       its own content root, INHERITS presentation and nav
#   alpha_sub  content root NESTED inside alpha's, for longest-match
#   alpha_near an UNREGISTERED sibling whose name PREFIXES alpha's
#
# The last two are the ones that catch containment. A prefix sibling that
# is itself registered proves nothing: longest-match picks it whether the
# containment test is boundary-safe or not, which let a bare
# index($rel,$root)==0 sabotage pass three separate times in this repo
# before the fixtures were corrected. alpha_near is deliberately NOT a
# domain - only correct containment leaves it belonging to the primary.
sub setup_multi_domain_site {
    my (%o) = @_;
    my $d = tempdir( CLEANUP => 1 );
    make_path( "$d/lazysite", "$d/lazysite/auth", "$d/lazysite/cache" );

    my %dom = (
        primary => { host => 'primary.test', root => '' },
        alpha   => { host => 'alpha.test', root => 'sites/alpha',
            layout   => 'alpha-layout', theme => 'alpha-theme',
            nav_file => 'lazysite/nav-alpha.conf' },
        beta      => { host => 'beta.test',      root => 'sites/beta' },
        alpha_sub => { host => 'sub.alpha.test', root => 'sites/alpha/inner' },
    );

    my $conf = "site_name: Primary\n"
        . "site_url: \${REQUEST_SCHEME}://\${SERVER_NAME}\n"
        . "layout: base\ntheme: base\n"
        . 'alias_hosts: '
        . join( ', ', map { $dom{$_}{host} } qw(alpha beta alpha_sub) ) . "\n";
    for my $k (qw(alpha beta alpha_sub)) {
        my $h = $dom{$k}{host};
        $conf .= "alias.$h.content_root: $dom{$k}{root}\n";
        $conf .= "alias.$h.site_url: https://$h\n";
        $conf .= "alias.$h.site_name: \u$k\n";
        for my $key (qw(layout theme nav_file)) {
            next unless defined $dom{$k}{$key};
            $conf .= "alias.$h.$key: $dom{$k}{$key}\n";
        }
    }
    $conf .= $o{extra_conf} if defined $o{extra_conf};

    open my $cf, '>', "$d/lazysite/lazysite.conf" or die "conf: $!";
    print {$cf} $conf;
    close $cf;

    open my $nv, '>', "$d/lazysite/nav.conf" or die "nav: $!";
    print {$nv} "Home | /\n";
    close $nv;

    # A content root per domain, plus the UNREGISTERED prefix sibling and a
    # page at the docroot, so containment has something to get wrong.
    for my $rel ( 'sites/alpha', 'sites/alpha/inner', 'sites/beta',
        'sites/alpha-near' )
    {
        make_path("$d/$rel");
        open my $ix, '>', "$d/$rel/index.md" or die "index: $!";
        print {$ix} "---\ntitle: $rel\n---\n\nbody\n";
        close $ix;
    }
    open my $ix, '>', "$d/index.md" or die "index: $!";
    print {$ix} "---\ntitle: Primary\n---\n\nbody\n";
    close $ix;

    $dom{alpha_near} = { host => undef, root => 'sites/alpha-near' };
    return { docroot => $d, domains => \%dom, conf => $conf };
}

# SM894: ONE OWNER FOR "THIS TEST EDITS A TRACKED FILE".
#
# Three tests write files that are tracked in git - VERSION, SIGNOFF.md,
# RELIABILITY.md, the practice briefing - because the tool under test really
# reads them and mocking the switch would test the mock. Each carried its own
# copy of the backup-and-restore lifecycle: two in END blocks, one inline, all
# three keeping the backup in /tmp. An END block covers a die and does not cover
# a signal; the inline one covered neither; and a run that was killed mid-test
# left VERSION at 99.0.0, which then failed t/lint/63 on every later run -
# including the one somebody started to find out what was wrong.
#
# So: preserve_tracked(@paths) copies each file under the repo's own tmp/
# (never /tmp, which every job on the host shares), writes a MARKER beside the
# backup naming the test that took it, and returns a guard. The file is put
# back when the guard goes out of scope (DESTROY - a die, an early return), at
# exit (END - covers everything DESTROY missed), and on INT, TERM and HUP (a
# handler that restores and then re-raises, so the exit status still says what
# happened). SIGKILL cannot be caught; for that case the backup and its marker
# OUTLIVE the test, and tools/tracked-tree-check.pl - run by handoff.sh after
# the precheck's tests (and the suite, with --full) - names the file and the
# test that left it.
#
# A forked child never restores its parent's files: the guard remembers the
# pid that took the backup, and run_cmd's exec-failure `exit 127` would
# otherwise run END in the child.
our @PRESERVED;
our %LOCKS_HELD;    # paths this process holds a preserve lock on
my $SIGNALS_INSTALLED = 0;

sub preserve_dir {
    return $ENV{LAZYSITE_PRESERVE_DIR} if length( $ENV{LAZYSITE_PRESERVE_DIR} // '' );
    return repo_root() . '/tmp/preserve';
}

sub preserve_tracked {
    my (@paths) = @_;
    my $dir = preserve_dir();
    make_path($dir) unless -d $dir;
    # Two tests that rewrite the same tracked file must not overlap: under
    # prove -j each reads the other's mutation (t/tools/52 and 57 both rewrite
    # SIGNOFF.md). An exclusive lock per path, taken in sorted order and held
    # until restore, serialises them. The lock files live beside the backups,
    # not among them: what is left in the preserve dir is a restore that never ran.
    my $lockdir = "$dir.locks";
    make_path($lockdir) unless -d $lockdir;
    my @locks;
    for my $p ( sort @paths ) {
        next if $LOCKS_HELD{$p};
        ( my $key = $p ) =~ s{[^A-Za-z0-9._-]}{_}g;
        open my $lk, '>>', "$lockdir/$key" or die "preserve_tracked: lock $p: $!\n";
        flock( $lk, LOCK_EX ) or die "preserve_tracked: lock $p: $!\n";
        $LOCKS_HELD{$p} = 1;
        push @locks, { path => $p, fh => $lk };
    }
    my @entries;
    for my $p (@paths) {
        die "preserve_tracked: $p is not a file\n" unless -f $p;
        ( my $base = $p ) =~ s{.*/}{};
        my $bak = "$dir/$base.$$." . scalar(@PRESERVED) . '.' . scalar(@entries);
        File::Copy::copy( $p, $bak ) or die "preserve_tracked: cannot copy $p: $!\n";
        open my $m, '>', "$bak.owner" or die "preserve_tracked: $bak.owner: $!\n";
        print {$m} "$0\n$p\n";
        close $m;
        push @entries, { path => $p, bak => $bak };
    }
    my $g = bless { entries => \@entries, locks => \@locks, pid => $$, done => 0 }, 'TestHelper::Preserved';
    # WEAK, or the list itself keeps the guard alive and DESTROY never runs at
    # the brace - the first draft did exactly that, and its own test caught it:
    # "restores when it goes out of scope" read MUTATED. The list exists for
    # END and the signal handler, which must reach a guard the test still
    # holds; a guard the test has let go has already restored itself.
    push @PRESERVED, $g;
    weaken $PRESERVED[-1];
    _install_restore_signals();
    return $g;
}

sub _restore_all { $_->restore for grep { defined } @PRESERVED; return }

sub _install_restore_signals {
    return if $SIGNALS_INSTALLED++;
    for my $sig (qw(INT TERM HUP)) {
        my $prev = $SIG{$sig};
        $SIG{$sig} = sub {
            _restore_all();
            $SIG{$sig} = ( ref $prev eq 'CODE' ) ? $prev : 'DEFAULT';
            kill $sig, $$;
        };
    }
    return;
}

END { _restore_all() }

package TestHelper::Preserved;

# The content as it was when the backup was taken - for a test that edits a
# copy of the original rather than the file as it now stands.
sub original {
    my ( $self, $path ) = @_;
    for my $e ( @{ $self->{entries} } ) {
        next unless !defined $path || $e->{path} eq $path;
        open my $fh, '<', $e->{bak} or return undef;
        local $/;
        my $t = <$fh>;
        close $fh;
        return $t;
    }
    return undef;
}

sub restore {
    my ($self) = @_;
    return if $self->{done};
    return if $self->{pid} != $$;    # a forked child leaves its parent's files alone
    for my $e ( @{ $self->{entries} } ) {
        next unless -f $e->{bak};
        File::Copy::copy( $e->{bak}, $e->{path} );
        unlink $e->{bak}, "$e->{bak}.owner";
    }
    for my $l ( @{ $self->{locks} || [] } ) {
        delete $TestHelper::LOCKS_HELD{ $l->{path} };
        close $l->{fh};
    }
    $self->{done} = 1;
    return;
}

sub DESTROY { $_[0]->restore }

package TestHelper;

1;

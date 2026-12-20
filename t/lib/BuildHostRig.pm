package BuildHostRig;

# SM1560: a scratch container host for driving tools/build-host/bin/* without a real docker. NO REAL DOCKER
# IS CALLED: `docker` on PATH is a stand-in that appends every call to $STUB/calls as one line of
# US-separated (\x1f) words and answers from files in $STUB:
#
#   out.KIND   what the container prints            rc.KIND   its exit code (default 0)
#   side.KIND  a shell script run in the container's -w directory (what the container would have written)
#   ps         what `docker ps -q` prints
#   ps-fails   (a file) `docker ps` fails as with a dead daemon
#   stop-removes (a file) `docker stop NAME` drops the container, as --rm does; `docker rm -f` of a name not listed
#              fails with docker's "No such container" (it always does)
#   fd9        one line a `docker run`: `open NAME` or `closed NAME`, whether the script's fd 9 reached the docker child
#   containers what `docker ps -a --format` prints, a tab line each: ID, NAME, CREATED, STATUS; `docker rm -f NAME` drops its line            digest    what `docker inspect` prints
#
# KIND is read from the command run in the container: prove, soak, gate, cover, unique, bench, passes,
# versions, debbuild (tools/build-deb.sh), debsmoke (the clean container), chown (the reclaim), or build / push for the image build.
#
# The archive is a real git bundle of a small repository in a gzip tar, as dispatcher-push delivers one.
use strict;
use warnings;
use Exporter   qw(import);
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use TestHelper qw(run_child);

our @EXPORT_OK = qw(rig run_script calls slurp spit git);

sub spit {
    my ( $p, $t, $mode ) = @_;
    ( my $d = $p ) =~ s{/[^/]+\z}{};
    make_path($d);
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
    chmod $mode, $p if $mode;
    return;
}

sub slurp {
    open my $f, '<', $_[0] or return '';
    local $/;
    my $t = <$f>;
    close $f;
    return $t;
}

sub git {
    my ( $d, @a ) = @_;
    my $o = run_child( [ 'git', '-C', $d, @a ], stderr => 'merge' )->{out};
    die "git @a: exit $?\n$o" if $?;
    chomp $o;
    return $o;
}

my $DOCKER = <<'PERL';
#!/usr/bin/perl
use strict;
use warnings;
my $stub = $ENV{STUB_DIR};
my @a    = @ARGV;
open my $c, '>>', "$stub/calls" or die "$stub/calls: $!";
print {$c} join( "\x1f", map { s/\n/\\n/gr } 'docker', @a ), "\n";
close $c;
my $sub = $a[0] // '';
sub slurp { open my $f, '<', $_[0] or return ''; local $/; my $t = <$f>; close $f; $t }
if ( $sub eq 'ps' ) {
    if ( -e "$stub/ps-fails" ) {    # a dead daemon: `docker ps` fails with the client's own words
        print {*STDERR} "Cannot connect to the Docker daemon at unix:///run/user/2002/docker.sock. Is the docker daemon running?\n";
        exit 1;
    }
    # `ps --format ...` lists the containers file (one tab line a container: ID, NAME, CREATED, STATUS); `ps -q` the ps file
    print slurp( ( grep { /^--format/ } @a ) ? "$stub/containers" : "$stub/ps" );
    exit 0;
}
if ( $sub eq 'rm' ) {    # `rm -f NAME` drops the container from the list; a name not in it is docker's "No such container"
    my $name = $a[-1];
    my @all  = split /^/, slurp("$stub/containers");
    my @keep = grep { ( split /\t/ )[1] ne $name } @all;
    if ( @keep == @all ) {
        print {*STDERR} "Error response from daemon: No such container: $name\n";
        exit 1;
    }
    open my $o, '>', "$stub/containers" or die;
    print {$o} @keep;
    close $o;
    exit 0;
}
if ( $sub eq 'stop' ) {    # with $stub/stop-removes the container, started --rm, is gone once stopped
    if ( -e "$stub/stop-removes" ) {
        my @keep = grep { ( split /\t/ )[1] ne $a[-1] } split /^/, slurp("$stub/containers");
        open my $o, '>', "$stub/containers" or die;
        print {$o} @keep;
        close $o;
    }
    exit 0;
}
if ( $sub eq 'run' ) {    # is the job lock (fd 9 of the script) open in this docker child?
    open my $fd, '>>', "$stub/fd9" or die;
    my ($n) = map { $a[ $_ + 1 ] } grep { $a[$_] eq '--name' } 0 .. $#a - 1;
    print {$fd} ( -e "/proc/$$/fd/9" ? 'open' : 'closed' ), ' ', ( $n // '-' ), "\n";
    close $fd;
}
if ( $sub eq 'inspect' ) { print slurp("$stub/digest"); exit 0 }
my $kind;
if ( $sub eq 'build' ) { $kind = 'build' }
elsif ( $sub eq 'push' ) { $kind = 'push' }
elsif ( $sub eq 'run' ) {
    my $line = join ' ', @a;
    $kind =
        $line =~ /\bchown -R\b/                ? 'chown'
      : $line =~ /tools\/build-deb\.sh/       ? 'debbuild'
      : $line =~ /deb-smoke-inside\.sh/        ? 'debsmoke'
      : $line =~ /\bprove\b/                   ? 'prove'
      : $line =~ /tools\/soak\.sh/             ? 'soak'
      : $line =~ /tools\/release\.sh gate/     ? 'gate'
      : $line =~ /coverage-per-file\.sh/       ? 'cover'
      : $line =~ /coverage-unique\.pl/         ? 'unique'
      : $line =~ /bench\.pl --baseline/        ? 'bench'
      : $line =~ /MJSON::PP/                   ? 'passes'
      : $line =~ /lazysite-tool-versions/      ? 'versions'
      :                                          'other';
}
exit 0 unless defined $kind;
my $wd = '';
for my $i ( 0 .. $#a - 1 ) { $wd = $a[ $i + 1 ] if $a[$i] eq '-w' }
if ( length $wd && -f "$stub/side.$kind" ) { system( 'sh', "$stub/side.$kind" ) if chdir $wd }
print slurp("$stub/out.$kind");
my $rc = slurp("$stub/rc.$kind");
chomp $rc;
exit( length $rc ? $rc : 0 );
PERL

# rig(%files): a home, the transfer directory with one archive (x.tar.gz, branch claude/x), the stub docker.
# %files adds to / replaces the files of the repository the archive carries.
sub rig {
    my (%files) = @_;
    my $d       = tempdir( CLEANUP => 1 );
    my %repo    = (
        't/a.t'                => "print qq(ok\\n);\n",
        't/b.t'                => "print qq(ok\\n);\n",
        't/tiers/monthly.list' => "# the monthly tier\nt/b.t   # slow\n",
        %files,
    );
    my $r = "$d/repo";
    make_path($r);
    git( $r, 'init',   '-q',         '-b', 'main' );
    git( $r, 'config', 'user.email', 't@example.invalid' );
    git( $r, 'config', 'user.name',  't' );
    for my $p ( sort keys %repo ) { spit( "$r/$p", $repo{$p}, $p =~ /\.sh\z/ ? 0755 : 0 ) }
    git( $r, 'add',      '-A' );
    git( $r, 'commit',   '-q', '-m', 'base' );
    git( $r, 'checkout', '-q', '-b', 'claude/x' );
    git( $r, 'tag',      'v0.0.1' );
    make_path( "$d/in", "$d/home", "$d/stub", "$d/bin", "$d/data/work" );
# ~/work is a link to the data disk, as on aidev-ctr-1: the scripts must mount the real path.
    symlink "$d/data/work", "$d/home/work" or die "symlink: $!";
    git( $r, 'bundle', 'create', '-q', "$d/x.bundle", '--all' );
    my $o = run_child( [ 'tar', '-czf', "$d/in/x.tar.gz", '-C', $d, 'x.bundle' ], stderr => 'merge' )->{out};
    die "tar: $o" if $?;
    spit( "$d/bin/docker", $DOCKER, 0755 );
    return {
        dir   => $d,
        home  => "$d/home",
        work  => "$d/data/work",
        in    => "$d/in",
        stub  => "$d/stub",
        sha   => git( $r, 'rev-parse', 'HEAD' ),
        sha7  => git( $r, 'rev-parse', '--short',    'HEAD' ),
        sha12 => git( $r, 'rev-parse', '--short=12', 'HEAD' ),
    };
}

# run_script($rig, $script, @args): the script of tools/build-host/bin run with the rig's home, the stub
# docker first on PATH and the transfer directory named. Returns ( exit, stdout, stderr ).
sub run_script {
    my ( $rig, $script, @args ) = @_;
    my $root = TestHelper::repo_root();
    local $ENV{HOME}                 = $rig->{home};
    local $ENV{STUB_DIR}             = $rig->{stub};
    local $ENV{PATH}                 = "$rig->{dir}/bin:$ENV{PATH}";
    local $ENV{LAZYSITE_TRANSFER_IN} = $rig->{in};
    my $r = run_child( [ 'bash', "$root/tools/build-host/bin/$script", @args ], stderr => 'pipe', timeout => 120 );
    return ( $? >> 8, $r->{out}, $r->{err} );
}

# calls($rig): the docker calls so far, each an array ref of words.
sub calls {
    my ($rig) = @_;
    return [ map { [ split /\x1f/, $_, -1 ] } grep { length } split /\n/, slurp("$rig->{stub}/calls") ];
}

1;

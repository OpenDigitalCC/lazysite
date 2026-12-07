#!/usr/bin/perl
# n969 / SM1512 R2: THE WORK A RELAY RUNS IS LOWER IN PRIORITY THAN THE PAGES THE WORKER ANSWERS.
#
# RELAY_NICE=0..19 in the pool conf is the nice value of the child a relayed request (the manager, a
# form, a signed-in page, MCP, DAV) runs in. The relay runs in a child the worker forks, never in the
# worker, so only the child is lowered and the worker, which answers the cached pages, is not: an
# unprivileged process cannot raise its priority again, and a worker lowered per relay could not be
# put back. Measured with getpriority on the process that runs the relay (a probe script that reports
# its own) and on the pool's workers, never with CPU load (ruling 363).
#
# The value is an absolute nice value, as systemd's Nice= is: a child already at or above it is left
# alone. A suite run under `nice -n 19` (the house rule) starts every process at 19, so no relay can
# be seen to rise above its worker there: the asserts that need room say so and run on a host run at
# a lower nice; the rest (the worker is never touched, the child is never lowered below its
# parent's, the decision itself) hold either way.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use POSIX      ();
use File::Copy ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd site_tempdir);
use MiniFcgi   qw(fcgi_request);

plan skip_all => 'FCGI.pm not installed (the pool needs it)' unless eval { require FCGI; 1 };
plan skip_all => 'FCGI::ProcManager not installed (the pool needs it)' unless eval { require FCGI::ProcManager; 1 };

my $root = repo_root();
my $site = site_tempdir();
( my $base = $site ) =~ s{/public_html\z}{};

sub spit {
    my ( $p, $t, $m ) = @_;
    make_path( $p =~ s{/[^/]+\z}{}r );
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $t;
    close $fh;
    chmod $m, $p if $m;
    return;
}
sub slurp { open my $fh, '<', $_[0] or return ''; local $/; return scalar <$fh> // '' }

spit( "$site/lazysite/lazysite.conf", "site_name: T\n" );
spit( "$site/index.md",               "---\ntitle: Home\n---\nHOME-BODY\n" );
my $cgi = "$base/cgi-bin";
make_path($cgi);
spit( "$cgi/lazysite-nice.pl", "#!$^X\nprint \"Status: 200 OK\\r\\nContent-Type: text/plain\\r\\n\\r\\n\";\nprint 'NICE=' . getpriority( 0, 0 ) . \"\\n\";\n", 0755 );

my %live;
my $OWNER = $$;
sub start_pool {
    my (%env) = @_;
    my $nodefaults = delete $env{NODEFAULTS};    # n974: a launcher with no defaults file beside it
    my $dir    = "$base/pool" . ( keys(%live) + 1 ) . '-' . int( rand 1e6 );
    my $engine = "$dir/engine";
    my $sock   = "$dir/p.sock";
    make_path( "$engine/tools", $dir );
    File::Copy::copy( "$root/tools/lazysite-pool.pl", "$engine/tools/lazysite-pool.pl" );
    File::Copy::copy( "$root/tools/pool-limits.defaults", "$engine/tools/pool-limits.defaults" ) unless $nodefaults;    # the launcher's defaults (ruling 365)
    chmod 0755, "$engine/tools/lazysite-pool.pl";
    symlink( "$root/lib",                   "$engine/lib" );
    symlink( "$root/lazysite-processor.pl", "$engine/lazysite-processor.pl" );
    symlink( "$root/lazysite-processor",    "$engine/lazysite-processor" );
    spit( "$engine/SHARED-ENGINE", '' );
    my $pid = fork() // TestHelper::cannot_run("fork: $!");
    if ( !$pid ) {
        local %ENV = ( PATH => $ENV{PATH}, DOCROOT => $site, USER => scalar( getpwuid($<) ), WORKERS => 2,
            MAX_REQUESTS => 500, CGIBIN => $cgi, SOCKET => $sock, FRONT_DOOR => 1, %env );
        open STDOUT, '>', "$dir/pool.out" or exit 127;
        open STDERR, '>&', \*STDOUT or exit 127;
        setpgrp( 0, 0 );
        POSIX::close($_) for 3 .. 255;
        exec( $^X, "$engine/tools/lazysite-pool.pl", '--instance', 'probe', '--socket', $sock, '--run-dir', $dir ) or exit 127;
    }
    $live{$pid} = 1;
    for ( 1 .. 100 ) { last if -S $sock; select( undef, undef, undef, 0.05 ) }
    return ( $pid, $sock, "$dir/pool.out" );
}

sub stop_pool {
    my $pid = shift;
    delete $live{$pid};
    kill 'TERM', -$pid;
    my $gone = 0;
    for ( 1 .. 100 ) {
        my $k = waitpid( $pid, POSIX::WNOHANG() );
        if ( $k == $pid || $k < 0 ) { $gone = 1; last }
        select( undef, undef, undef, 0.1 );
    }
    kill 'KILL', -$pid;
    if ( !$gone ) {
        for ( 1 .. 50 ) {
            my $k = waitpid( $pid, POSIX::WNOHANG() );
            last if $k == $pid || $k < 0;
            select( undef, undef, undef, 0.1 );
        }
    }
    return;
}
END { stop_pool($_) for grep { $OWNER == $$ } keys %live }

sub ask {
    my ( $sock, $uri ) = @_;
    my $r;
    for ( 1 .. 40 ) {
        $r = eval {
            fcgi_request( $sock, { REQUEST_METHOD => 'GET', REQUEST_URI => $uri, DOCUMENT_ROOT => $site, HTTP_HOST => 'site.test',
                    REMOTE_ADDR => '198.51.100.1', HTTP_USER_AGENT => 'Mozilla/5.0 NiceTest', SCRIPT_NAME => '/lazysite-pool',
                    QUERY_STRING => '', REDIRECT_URL => $uri } );
        };
        last if $r && length( $r->{stdout} // '' );
        select( undef, undef, undef, 0.25 );
    }
    return $r // { stdout => '', stderr => '' };
}

# The pool's workers: the processes whose parent is the pool's own process.
sub workers_of {
    my ($pool) = @_;
    my @w;
    opendir my $d, '/proc' or return @w;
    for my $p ( grep {/\A\d+\z/} readdir $d ) {
        my $st = slurp("/proc/$p/stat");
        next unless $st =~ /\)\s+\S\s+(\d+)\s/;
        push @w, $p if $1 == $pool;
    }
    return @w;
}

my $mine = getpriority( 0, 0 );
my $room = $mine < 19;
diag( $room ? "this process runs at nice $mine: the relay can be seen to rise" : 'this process runs at nice 19 (the house rule): a relay cannot be seen to rise above its worker here' );

subtest 'the decision: only ever up, never down, and unset is no change' => sub {
    my $ok = eval { require "$root/lazysite-processor/front-door.pm"; 1 };
    ok( $ok, 'the front door part loads on its own' ) or diag $@;
    plan skip_all => 'front-door.pm did not load' unless $ok;
    is( main::_relay_nice_target( 0,  10 ), 10,    'from 0 to 10' );
    is( main::_relay_nice_target( 5,  10 ), 10,    'from 5 to 10' );
    is( main::_relay_nice_target( 10, 10 ), undef, 'already at it: left' );
    is( main::_relay_nice_target( 15, 10 ), undef, 'already beyond it: never lowered (an unprivileged process cannot raise it again)' );
    is( main::_relay_nice_target( 19, 19 ), undef, 'at 19: left' );
    is( main::_relay_nice_target( 0, undef ), undef, 'unset: no change' );
    is( main::_relay_nice_target( 0, 0 ), undef, 'RELAY_NICE=0 changes nothing' );
};

my $default = do { my $t = slurp("$root/tools/pool-limits.defaults"); $t =~ /^RELAY_NICE=(\d+)$/m ? $1 : die 'no RELAY_NICE default' };
my $dwant   = $mine >= $default ? $mine : $default;    # an absolute value: a child already at or above it is left alone

my ( $unset_pid, $unset_sock ) = start_pool();
subtest "unset: the default ($default) applies, ruling 365" => sub {
    ok( -S $unset_sock, 'the pool is up' );
    my $r = ask( $unset_sock, '/cgi-bin/lazysite-nice.pl' );
    like( $r->{stdout}, qr/NICE=(\d+)/, 'the probe answered' ) or diag $r->{stdout};
    my ($n) = $r->{stdout} =~ /NICE=(\d+)/;
    is( $n, $dwant, "at the default $default, or the parent's own value when that is already higher" );
    for my $w ( workers_of($unset_pid) ) { is( getpriority( 0, $w ), $mine, "worker $w (the hot path) is not touched by the default" ) }
};
stop_pool($unset_pid);

my ( $off_pid, $off_sock ) = start_pool( RELAY_NICE => 'off' );
subtest 'off: the relay runs at the priority it always did' => sub {
    ok( -S $off_sock, 'the pool is up with RELAY_NICE=off' );
    my $r = ask( $off_sock, '/cgi-bin/lazysite-nice.pl' );
    my ($n) = $r->{stdout} =~ /NICE=(\d+)/;
    is( $n, $mine, 'at its worker\'s (and this process\'s) own nice value' );
};
stop_pool($off_pid);

my ( $empty_pid, $empty_sock ) = start_pool( RELAY_NICE => '' );
subtest 'empty is unset: the default' => sub {
    my $r = ask( $empty_sock, '/cgi-bin/lazysite-nice.pl' );
    my ($n) = $r->{stdout} =~ /NICE=(\d+)/;
    is( $n, $dwant, 'at the default' );
};
stop_pool($empty_pid);

my $want = $room ? ( $mine + 5 > 19 ? 19 : $mine + 5 ) : 19;
my ( $pid, $sock, $out ) = start_pool( RELAY_NICE => $want );
ok( -S $sock, "a pool with RELAY_NICE=$want is up" ) or TestHelper::cannot_run( 'no pool: ' . slurp($out) );

subtest "RELAY_NICE=$want: the relay's child is at it, the workers are not" => sub {
    my $r = ask( $sock, '/cgi-bin/lazysite-nice.pl' );
    my ($n) = $r->{stdout} =~ /NICE=(\d+)/;
    ok( defined $n, 'the probe answered' ) or diag $r->{stdout};
    is( $n, $want, "the process that ran the relay is at nice $want (getpriority)" ) if $room;
    cmp_ok( $n // -99, '>=', $mine, 'and never below what it started at' );
    SKIP: {
        skip 'run at nice 19: there is no room above the worker to see the rise', 1 unless $room;
        cmp_ok( $n, '>', $mine, 'and above its worker\'s' );
    }
    my @w = workers_of($pid);
    cmp_ok( scalar @w, '>=', 1, 'the pool has workers to look at' );
    for my $w (@w) { is( getpriority( 0, $w ), $mine, "worker $w (the hot path) is still at nice $mine" ) }
    my $page = ask( $sock, '/' );
    like( $page->{stdout}, qr/HOME-BODY/, 'a page is answered by a worker' );
    for my $w ( workers_of($pid) ) { is( getpriority( 0, $w ), $mine, "and after the page and the relay, worker $w is unchanged" ) }
    my $again = ask( $sock, '/cgi-bin/lazysite-nice.pl' );
    my ($n2) = $again->{stdout} =~ /NICE=(\d+)/;
    is( $n2, $n, 'a second relay is at the same value: the worker was not lowered by the first' );
};
stop_pool($pid);

subtest 'a bad value stops the pool at start, naming it; CPU_QUOTA and MEMORY_MAX are checked and ignored in the container' => sub {
    my %want = (
        RELAY_NICE => [ '20',    qr/RELAY_NICE=20 is not a whole number from 0 to 19/ ],
        CPU_QUOTA  => [ '150',   qr/CPU_QUOTA=150 is not a percentage such as 150%/ ],
        MEMORY_MAX => [ '768MB', qr/MEMORY_MAX=768MB is not a size such as 768M/ ],
    );
    for my $k ( sort keys %want ) {
        my ( $v, $re ) = @{ $want{$k} };
        my ( $p, $s, $o ) = start_pool( $k => $v );
        for ( 1 .. 40 ) { last if slurp($o) =~ /\Q$k\E/; select( undef, undef, undef, 0.1 ) }
        like( slurp($o), $re, "$k=$v is refused, naming the setting" );
        stop_pool($p);
    }
    my ( $p, $s, $o ) = start_pool( CPU_QUOTA => '150%', MEMORY_MAX => '768M' );
    for ( 1 .. 40 ) { last if slurp($o) =~ /MEMORY_MAX/; select( undef, undef, undef, 0.1 ) }
    like( slurp($o), qr/CPU_QUOTA is set but this pool runs in the container, which has no systemd to apply it: ignored/, 'CPU_QUOTA in the container is said to be ignored' );
    like( slurp($o), qr/MEMORY_MAX is set but this pool runs in the container/, 'and MEMORY_MAX' );
    ok( -S $s, 'and the pool starts' );
    stop_pool($p);

    # Only a value someone set is said to be ignored: the defaults, and `off`, are not warned about.
    ( $p, $s, $o ) = start_pool();
    ok( -S $s, 'a pool with nothing set starts' );
    unlike( slurp($o), qr/ignored/, 'and says nothing of CPU_QUOTA or MEMORY_MAX' );
    stop_pool($p);
    ( $p, $s, $o ) = start_pool( CPU_QUOTA => 'off', MEMORY_MAX => 'off', RELAY_NICE => 'off' );
    ok( -S $s, 'a pool with all three off starts' );
    unlike( slurp($o), qr/ignored/, 'and says nothing' );
    stop_pool($p);
};

# n974: the launcher never refuses to start for want of its defaults file. Limits are applied by
# systemd from the deploys' drop-in, so only the default relay priority is lost, and said once.
subtest 'a launcher with no defaults file beside it serves, and logs the one line' => sub {
    my ( $p, $s, $o ) = start_pool( NODEFAULTS => 1 );
    ok( -S $s, 'the pool started' );
    my $r = ask( $s, '/' );
    like( $r->{stdout}, qr/HOME-BODY/, 'and served the page' );
    my @lines = grep {/pool-limits\.defaults/} split /\n/, slurp($o);
    is( scalar @lines, 1, 'one line names the file' ) or diag slurp($o);
    like( $lines[0] // '', qr/pool-limits\.defaults is missing: the default relay priority is not applied \(a relay runs at the worker's own priority/, 'and what is not applied' );
    stop_pool($p);

    ( $p, $s, $o ) = start_pool( NODEFAULTS => 1, RELAY_NICE => '5' );
    ok( -S $s, 'a RELAY_NICE someone set still starts it' );
    stop_pool($p);

    ( $p, $s, $o ) = start_pool( NODEFAULTS => 1, RELAY_NICE => '99' );
    like( slurp($o), qr/RELAY_NICE=99 is not a whole number from 0 to 19/, 'a bad value someone set is still refused, by name' );
    stop_pool($p);
};

subtest 'a defaults file with the keys has no such line' => sub {
    my ( $p, $s, $o ) = start_pool();
    ok( -S $s, 'the pool started' );
    unlike( slurp($o), qr/pool-limits\.defaults/, 'and says nothing of the file' );
    stop_pool($p);
};

done_testing();

#!/usr/bin/perl
# n969 / SM1512 R2, and n972 (ruling 365): `lazysite check` says what limits the pool has, and whether systemd has them.
#
# One line, "pool limits: ...": what CPU_QUOTA=, MEMORY_MAX= and RELAY_NICE= say in the pool conf, an
# unset key being the default in tools/pool-limits.defaults and `off` no limit; on a systemd host
# whether the drop-in the deploy writes says the same (a WARN naming the deploy when it does not, since
# systemd applies the drop-in and never the conf); a FAIL for a value that is no percentage, size, 0-19
# or off (the pool refuses to start on it); and, for a site in the shared container (an engine marked
# SHARED-ENGINE, no pool conf, the settings in LAZYSITE_* variables), a WARN that CPU_QUOTA and
# MEMORY_MAX someone set are ignored there, and no warning for the defaults. No systemd and no root: the
# drop-in directory is LAZYSITE_DROPIN_DIR and the pool's cgroup is LAZYSITE_POOL_CGROUP_DIR (t/tools/905
# holds what is read from it).
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd site_tempdir);

my $root   = repo_root();
my $script = "$root/tools/lazysite-check.pl";

my $doc = site_tempdir();
make_path("$doc/lazysite/auth");
open my $cf, '>', "$doc/lazysite/lazysite.conf" or die $!;
print {$cf} "site_name: T\n";
close $cf;

my $pools   = tempdir( CLEANUP => 1 );
my $dropins = tempdir( CLEANUP => 1 );
my $engine  = tempdir( CLEANUP => 1 );
my $nocg    = tempdir( CLEANUP => 1 ) . '/no-such-cgroup';

sub check {
    my (%env) = @_;
    local $ENV{LAZYSITE_POOLS_DIR}       = $pools;
    local $ENV{LAZYSITE_DROPIN_DIR}      = $dropins;
    local $ENV{LAZYSITE_POOL_CGROUP_DIR} = $nocg;
    local @ENV{ keys %env } = values %env;
    return run_cmd( $^X, $script, '--docroot', $doc );
}

sub conf {
    my (@lines) = @_;
    open my $fh, '>', "$pools/mine.example.conf" or die $!;
    print {$fh} join( '', map {"$_\n"} "DOCROOT=$doc", @lines );
    close $fh;
}

sub dropin {
    my ($body) = @_;
    make_path("$dropins/lazysite\@mine.example.service.d");
    open my $fh, '>', "$dropins/lazysite\@mine.example.service.d/50-limits.conf" or die $!;
    print {$fh} $body;
    close $fh;
}
sub no_dropin { unlink "$dropins/lazysite\@mine.example.service.d/50-limits.conf" }

my $mem768 = "MemoryMax=768M\nMemoryHigh=724775731\nMemorySwapMax=0\n";

# --- no pool, no container: nothing to say ------------------------------------------------
unlike( check(), qr/pool limits:/, 'a site with no pool says nothing of limits' );

# --- a pool with no limit set: the defaults ----------------------------------------------
conf('WORKERS=3');
my $out = check();
like( $out, qr/pool limits: the conf says CPUQuota=100% \(default\), MemoryMax=768M \(default\), RELAY_NICE=10 \(default\) but the drop-in on disk has no limits/, 'no key set: the three defaults, said to be defaults, and a host with no drop-in for them is told so' );

# --- the drop-in carries the defaults -------------------------------------------------------
dropin("[Service]\nCPUQuota=100%\n$mem768");
$out = check();
like( $out, qr/pool limits: CPUQuota=100% \(default\), MemoryMax=768M \(default\), RELAY_NICE=10 \(default\) \(the drop-in \S+50-limits\.conf matches\)/, 'the drop-in says the same: OK' );
unlike( $out, qr/pool limits: the conf says/, 'no warning' );

# --- limits in the conf and no drop-in: the unit does not have them ------------------------
no_dropin();
conf( 'CPU_QUOTA=150%', 'MEMORY_MAX=768M' );
$out = check();
like( $out, qr/pool limits: the conf says CPUQuota=150%, MemoryMax=768M, RELAY_NICE=10 \(default\) but the drop-in on disk has no limits/, 'a conf with limits and no drop-in is a WARN' );
like( $out, qr/lazysite-hestia-domain deploy USER DOMAIN, or lazysite-hestia-deploy\.sh USER DOMAIN/, '...naming the deploy that writes it' );
like( $out, qr/next restarts/, '...and when it takes effect' );

# --- the drop-in matches -----------------------------------------------------------------
dropin("[Service]\nCPUQuota=150%\n$mem768");
$out = check();
like( $out, qr/pool limits: CPUQuota=150%, MemoryMax=768M, RELAY_NICE=10 \(default\) \(the drop-in \S+50-limits\.conf matches\)/, 'the drop-in says the same: OK' );
unlike( $out, qr/pool limits: the conf says/, 'no warning' );

# --- they differ ---------------------------------------------------------------------------
dropin("[Service]\nCPUQuota=100%\n$mem768");
like( $out = check(), qr/the conf says CPUQuota=150%, MemoryMax=768M, RELAY_NICE=10 \(default\) but the drop-in on disk has CPUQuota=100%, MemoryMax=768M, MemorySwapMax=0/, 'a drop-in with another value is a WARN naming both' );

# --- a drop-in without the swap line (an earlier release's) differs ---------------------------
dropin("[Service]\nCPUQuota=150%\nMemoryMax=768M\n");
like( check(), qr/the conf says .* but the drop-in on disk has CPUQuota=150%, MemoryMax=768M \(/, 'a drop-in that allows swap is not the one the conf asks for' );

# --- off: no limit, and the drop-in has none ------------------------------------------------
no_dropin();
conf( 'CPU_QUOTA=off', 'MEMORY_MAX=off', 'RELAY_NICE=off' );
like( check(), qr/pool limits: CPUQuota=off, MemoryMax=off, RELAY_NICE=off(?:;|$)/m, 'all three off: said as off, with no drop-in to compare' );
unlike( check(), qr/the conf says/, '...and no warning' );
dropin("[Service]\nCPUQuota=150%\n$mem768");
like( check(), qr/the conf says CPUQuota=off, MemoryMax=off, RELAY_NICE=off but the drop-in on disk has CPUQuota=150%/, 'off in the conf and a limit on disk is a WARN' );
no_dropin();

# --- RELAY_NICE is the launcher's and has no drop-in ----------------------------------------
conf( 'CPU_QUOTA=off', 'MEMORY_MAX=off', 'RELAY_NICE=10' );
like( check(), qr/pool limits: CPUQuota=off, MemoryMax=off, RELAY_NICE=10;/, 'RELAY_NICE alone: set, nothing to compare, no warning' );
unlike( check(), qr/the conf says/, '...' );

# --- bad values are named -------------------------------------------------------------------
for my $line ( 'CPU_QUOTA=150', 'CPU_QUOTA=0%', 'CPU_QUOTA=OFF', 'MEMORY_MAX=768MB', 'MEMORY_MAX=0', 'RELAY_NICE=20', 'RELAY_NICE=-1', 'RELAY_NICE=high' ) {
    conf($line);
    like( check(), qr/pool limits: \Q$line\E is not a (?:percentage|size|whole number).*\(in the pool conf mine\.example\.conf\)/, "$line is named" );
}
conf('CPU_QUOTA=150');
{
    my $o = check();
    like( $o, qr/FAIL.*pool limits: CPU_QUOTA=150 /, 'at the FAIL level' );
    like( $o, qr/The pool refuses to start on it/, 'with what it does' );
}

# --- the container: no pool conf, an engine marked SHARED-ENGINE, the settings in the environment ---
unlink "$pools/mine.example.conf";
# SM1594: the marker counts only in the engine tree the check runs from (as the launcher reads its
# own), so the container is a marked copy of that tree, not a marker in --cgibin.
my $marked = tempdir( CLEANUP => 1 );
make_path("$marked/tools");
for my $n (qw(lazysite-check.pl pool-limits.defaults)) {
    open my $in,  '<', "$root/tools/$n"      or die "$n: $!";
    open my $out, '>', "$marked/tools/$n"    or die "$n: $!";
    local $/;
    print {$out} scalar <$in>;
    close $out or die $!;
    close $in;
}
open my $m, '>', "$marked/SHARED-ENGINE" or die $!;
close $m;
symlink( "$root/lib", "$marked/lib" ) or die "symlink lib: $!";
sub container {
    my (%env) = @_;
    local $ENV{LAZYSITE_POOLS_DIR} = $pools;
    local @ENV{qw(LAZYSITE_CPU_QUOTA LAZYSITE_MEMORY_MAX LAZYSITE_RELAY_NICE)} = ( '', '', '' );
    local @ENV{ keys %env } = values %env;
    local $ENV{PERL5LIB} = "$root/lib";
    return run_cmd( $^X, "$marked/tools/lazysite-check.pl", '--docroot', $doc );
}
$out = container();
like( $out, qr/pool limits: RELAY_NICE=10 \(default\)$/m, 'the container with nothing set: only RELAY_NICE, the default' );
unlike( $out, qr/\[ warn \] pool limits/, 'and the defaults are not warned about' );
$out = container( LAZYSITE_CPU_QUOTA => '150%', LAZYSITE_MEMORY_MAX => '768M' );
like( $out, qr/pool limits: CPUQuota=150%, MemoryMax=768M, RELAY_NICE=10 \(default\) \(the container applies RELAY_NICE only\)/, 'CPU and memory someone set in the container: a WARN that says so' );
like( $out, qr/The container has no systemd, so CPU_QUOTA and MEMORY_MAX are ignored there/, '...and why' );
$out = container( LAZYSITE_CPU_QUOTA => 'off', LAZYSITE_MEMORY_MAX => 'off' );
unlike( $out, qr/\[ warn \] pool limits/, 'off in the container is not a warning' );
$out = container( LAZYSITE_RELAY_NICE => '10' );
like( $out, qr/pool limits: RELAY_NICE=10$/m, 'RELAY_NICE set: shown as set, and not a warning' );
unlike( $out, qr/the container applies RELAY_NICE only/, '...' );
like( container( LAZYSITE_RELAY_NICE => '30' ), qr/pool limits: RELAY_NICE=30 is not a whole number from 0 to 19.*\(in the container's/, 'a bad value in the container is named' );

done_testing;

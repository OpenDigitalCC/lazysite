#!/usr/bin/perl
# n969 / SM1512 R2: `lazysite check` says what limits the pool has, and whether systemd has them.
#
# One line, "pool limits: ...": what CPU_QUOTA=, MEMORY_MAX= and RELAY_NICE= set in the pool conf; on a
# systemd host whether the drop-in the deploy writes says the same (a WARN naming the deploy when it
# does not, since systemd applies the drop-in and never the conf); a FAIL for a value that is no
# percentage, size or 0-19 (the pool refuses to start on it); and, for a site in the shared
# container (an engine marked SHARED-ENGINE, no pool conf, the settings in LAZYSITE_* variables), a
# WARN that CPU_QUOTA and MEMORY_MAX are ignored there. No systemd and no root: the drop-in directory
# is LAZYSITE_DROPIN_DIR.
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

sub check {
    my (%env) = @_;
    local $ENV{LAZYSITE_POOLS_DIR}  = $pools;
    local $ENV{LAZYSITE_DROPIN_DIR} = $dropins;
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

# --- no pool, no container: nothing to say ------------------------------------------------
unlike( check(), qr/pool limits:/, 'a site with no pool says nothing of limits' );

# --- a pool with no limit set ------------------------------------------------------------
conf( 'WORKERS=3' );
like( check(), qr/pool limits: none set/, 'no limit set: "none set"' );

# --- limits in the conf and no drop-in: the unit does not have them ------------------------
conf( 'CPU_QUOTA=150%', 'MEMORY_MAX=768M' );
my $out = check();
like( $out, qr/pool limits: the conf says CPUQuota=150%, MemoryMax=768M but the drop-in on disk has no limits/, 'a conf with limits and no drop-in is a WARN' );
like( $out, qr/lazysite-hestia-domain deploy USER DOMAIN, or lazysite-hestia-deploy\.sh USER DOMAIN/, '...naming the deploy that writes it' );
like( $out, qr/next restarts/, '...and when it takes effect' );

# --- the drop-in matches -----------------------------------------------------------------
dropin("[Service]\nCPUQuota=150%\nMemoryMax=768M\n");
$out = check();
like( $out, qr/pool limits: CPUQuota=150%, MemoryMax=768M \(the drop-in \S+50-limits\.conf matches\)/, 'the drop-in says the same: OK' );
unlike( $out, qr/pool limits: the conf says/, 'no warning' );

# --- they differ ---------------------------------------------------------------------------
dropin("[Service]\nCPUQuota=100%\nMemoryMax=768M\n");
like( check(), qr/the conf says CPUQuota=150%, MemoryMax=768M but the drop-in on disk has CPUQuota=100%, MemoryMax=768M/, 'a drop-in with another value is a WARN naming both' );

# --- unset in the conf, set on disk --------------------------------------------------------
conf( 'WORKERS=3' );
like( check(), qr/the conf says none set but the drop-in on disk has CPUQuota=100%, MemoryMax=768M/, 'a limit removed from the conf and still on disk is a WARN' );
no_dropin();
like( check(), qr/pool limits: none set$/m, 'and none on either side is clean' );

# --- RELAY_NICE is the launcher's and has no drop-in ----------------------------------------
conf( 'RELAY_NICE=10' );
like( check(), qr/pool limits: RELAY_NICE=10$/m, 'RELAY_NICE alone: set, nothing to compare, no warning' );
unlike( check(), qr/the conf says/, '...' );

# --- bad values are named -------------------------------------------------------------------
for my $line ( 'CPU_QUOTA=150', 'CPU_QUOTA=0%', 'MEMORY_MAX=768MB', 'MEMORY_MAX=0', 'RELAY_NICE=20', 'RELAY_NICE=-1', 'RELAY_NICE=high' ) {
    conf($line);
    my ($k) = split /=/, $line;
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
open my $m, '>', "$engine/SHARED-ENGINE" or die $!;
close $m;
sub container {
    my (%env) = @_;
    local $ENV{LAZYSITE_POOLS_DIR} = $pools;
    local @ENV{qw(LAZYSITE_CPU_QUOTA LAZYSITE_MEMORY_MAX LAZYSITE_RELAY_NICE)} = ( '', '', '' );
    local @ENV{ keys %env } = values %env;
    return run_cmd( $^X, $script, '--docroot', $doc, '--cgibin', $engine );
}
like( container(), qr/pool limits: none set/, 'the container with nothing set: none set' );
$out = container( LAZYSITE_CPU_QUOTA => '150%', LAZYSITE_MEMORY_MAX => '768M' );
like( $out, qr/pool limits: CPUQuota=150%, MemoryMax=768M \(the container applies RELAY_NICE only\)/, 'CPU and memory in the container: a WARN that says so' );
like( $out, qr/The container has no systemd, so CPU_QUOTA and MEMORY_MAX are ignored there/, '...and why' );
$out = container( LAZYSITE_RELAY_NICE => '10' );
like( $out, qr/pool limits: RELAY_NICE=10$/m, 'RELAY_NICE alone applies, and is not a warning' );
unlike( $out, qr/the container applies RELAY_NICE only/, '...' );
like( container( LAZYSITE_RELAY_NICE => '30' ), qr/pool limits: RELAY_NICE=30 is not a whole number from 0 to 19 \(in the container's/, 'a bad value in the container is named' );

done_testing;

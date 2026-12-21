#!/usr/bin/perl
# SM1595: a test of the gate runs against a state root of its own. tools/gate-main.sh takes
# its lock under the main checkout's tmp/release-gate (it finds the checkout through git's
# common dir, even from a worktree), and takes the heavy lock under the same git dir. A test
# that ran the script from the real tree took those real locks: while a real gate held
# one, t/tools/168 failed 7 of 8 (18 December 2026), and each run left a receipt directory
# in the real tmp/release-gate.
#
# LAZYSITE_GATE_STATE_ROOT (tools/gate-main.sh, gate-remote.sh, release.sh) names the root
# that tmp/release-gate lives under; LAZYSITE_HEAVY_LOCK (tools/heavy-lock.sh, since SM1083)
# names the heavy lock. Unset, a real gate locks exactly as before.
#
# The proof is the real files: their inode, mtime and size are read before the real script
# runs from the real tree with the two variables set, and are the same after. Nothing here
# takes, waits on or releases any real lock.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd);

my $root = repo_root();

sub slurp {
    my ($f) = @_;
    open my $fh, '<:raw', $f or return '';
    local $/;
    return <$fh> // '';
}

# The real gate state, as gate-main.sh finds it: the parent of git's common dir.
my $common = run_cmd( 'git', '-C', $root, 'rev-parse', '--path-format=absolute', '--git-common-dir' );
chomp $common;
ok( length $common && -d $common, 'the real common git dir is found' ) or diag $common;
( my $real_state = $common ) =~ s{/[^/]+/?\z}{};
my $real_gate = "$real_state/tmp/release-gate";

# What a test run must leave alone: the two lock files (inode, size, mtime). The gate directory's
# listing is not compared: a real gate running meanwhile changes it.
sub fingerprint {
    my @out;
    for my $f ( "$real_gate/.gate-main.lock", "$common/lazysite-heavy.lock" ) {
        my @s = stat $f;
        push @out, @s ? join( ' ', $f, @s[ 1, 7, 9 ] ) : "$f absent";
    }
    return join "\n", @out;
}

my $tmp = tempdir( CLEANUP => 1 );
open my $mi, '>', "$tmp/meminfo" or die $!;
print {$mi} "MemAvailable: 6815744 kB\nSwapTotal: 8388604 kB\nSwapFree: 5806876 kB\n";
close $mi;

sub gate {
    my (@args) = @_;
    local $ENV{LAZYSITE_PF_MEMINFO}      = "$tmp/meminfo";
    local $ENV{LAZYSITE_PF_MIN_DISK_KB}  = 999_999_999_999;
    local $ENV{LAZYSITE_STAGE_DIR}       = "$tmp/stage";
    local $ENV{LAZYSITE_GATE_TEST}       = 1;
    local $ENV{LAZYSITE_GATE_STATE_ROOT} = "$tmp/state";
    local $ENV{LAZYSITE_HEAVY_LOCK}      = "$tmp/heavy.lock";
    delete local $ENV{LAZYSITE_HEAVY_HELD};
    my $cmd = join ' ', map { "\Q$_\E" } 'bash', "$root/tools/gate-main.sh",
        '--version', '9.9.8', '--stage-dir', "$tmp/stage", @args;
    my $out = `$cmd 2>&1`;
    return ( $? >> 8, $out );
}

my $before = fingerprint();
my ( $rc, $out ) = gate();
is( $rc, 3, 'the real script, run from the real tree, reached its guard' ) or diag $out;
my $after = fingerprint();
is( $after, $before, 'the real gate lock, the real heavy lock and the real tmp/release-gate are untouched' )
    or diag "before:\n$before\nafter:\n$after";
ok( -e "$tmp/state/tmp/release-gate/.gate-main.lock", 'the gate took the lock under the test\'s own state root' );
ok( -d "$tmp/state/tmp/release-gate/9.9.8", 'and made its receipt directory there' );
ok( -e "$tmp/heavy.lock",   'and the heavy lock at the path the test gave' );
ok( !-e "$real_gate/9.9.8", 'no 9.9.8 directory was made in the real tmp/release-gate' );

# SM1595: the variables are for a test only. A real gate refuses them (exit 2, naming the
# variable) before it locks or reads anything: without the test marker, outside the temp
# dir, or with a '..'. release.sh never reads the state root: it refuses it, whatever the
# marker, before it reads a receipt.
sub run_with {
    my ( $script, $env, @args ) = @_;
    local @ENV{ keys %$env } = values %$env;
    delete local $ENV{LAZYSITE_HEAVY_HELD};
    my $cmd = join ' ', map { "\Q$_\E" } 'bash', "$root/tools/$script", @args;
    my $o   = `$cmd 2>&1`;
    return ( $? >> 8, $o );
}
my $own     = "$tmp/own";
my $before2 = fingerprint();
for my $case (
    [ 'no test marker', { LAZYSITE_GATE_STATE_ROOT => $own }, qr/LAZYSITE_GATE_STATE_ROOT is set and LAZYSITE_GATE_TEST is not 1/ ],
    [ 'a path outside the temp dir', { LAZYSITE_GATE_TEST => 1, LAZYSITE_GATE_STATE_ROOT => '/srv/projects/x' }, qr/LAZYSITE_GATE_STATE_ROOT=\S+ is not under/ ],
    [ 'a path with ..', { LAZYSITE_GATE_TEST => 1, LAZYSITE_GATE_STATE_ROOT => "$tmp/../x" }, qr/LAZYSITE_GATE_STATE_ROOT=\S+ has a '\.\.'/ ],
    [ 'a heavy lock with no marker', { LAZYSITE_HEAVY_LOCK => "$tmp/h.lock" }, qr/LAZYSITE_HEAVY_LOCK is set and LAZYSITE_GATE_TEST is not 1/ ],
    [ 'a heavy lock outside the temp dir', { LAZYSITE_GATE_TEST => 1, LAZYSITE_HEAVY_LOCK => '/srv/projects/h.lock' }, qr/LAZYSITE_HEAVY_LOCK=\S+ is not under/ ],
) {
    my ( $what, $env, $re ) = @$case;
    my ( $rc, $o ) = run_with( 'gate-main.sh', $env, '--version', '9.9.7' );
    is( $rc, 2, "gate-main.sh refuses $what" ) or diag $o;
    like( $o, $re, 'naming the variable' );
    ( $rc, $o ) = run_with( 'gate-remote.sh', $env, '9.9.7' ) if $env->{LAZYSITE_GATE_STATE_ROOT};
    is( $rc, 2, "gate-remote.sh refuses $what" ) or diag $o if $env->{LAZYSITE_GATE_STATE_ROOT};
}
is( fingerprint(), $before2, 'the refusals left the real lock files alone' );
for my $verb ( 'build', 'gate', 'publish' ) {
    for my $env ( { LAZYSITE_GATE_STATE_ROOT => $own }, { LAZYSITE_GATE_TEST => 1, LAZYSITE_GATE_STATE_ROOT => $own } ) {
        my ( $rc, $o ) = run_with( 'release.sh', $env, $verb, '9.9.7' );
        is( $rc, 2, "release.sh $verb refuses the state root" . ( $env->{LAZYSITE_GATE_TEST} ? ' even for a test' : '' ) ) or diag $o;
        like( $o, qr/LAZYSITE_GATE_STATE_ROOT is set/, 'naming it' );
        unlike( $o, qr/receipt/i, 'before any receipt is read' );
    }
}

# The seam is on every script that takes the real state, before the path is used.
for my $case (
    [ 'tools/gate-main.sh', qr/^STATE_ROOT=\$\{LAZYSITE_GATE_STATE_ROOT:-\$STATE_ROOT\}$/m, qr/^GATE_DIR=/m ],
    [ 'tools/gate-remote.sh', qr/^STATE=\$\{LAZYSITE_GATE_STATE_ROOT:-\$STATE\}$/m, qr/^GATE_DIR=/m ],
) {
    my ( $f, $seam, $use ) = @$case;
    my $src = slurp("$root/$f");
    ok( $src =~ $seam, "$f reads LAZYSITE_GATE_STATE_ROOT" ) or next;
    my $at = $-[0];
    $src =~ $use;
    cmp_ok( $at, '<', $-[0], "$f reads it before it builds the gate path" );
}

like( slurp("$root/tools/release.sh"), qr{^if \[ -n "\$\{LAZYSITE_GATE_STATE_ROOT:-\}" \]; then$}m, 'release.sh refuses the variable' );
unlike( slurp("$root/tools/release.sh"), qr{STATE_ROOT=\$\{LAZYSITE_GATE_STATE_ROOT}, 'and never reads it into its state' );

like( slurp("$root/tools/release.sh"), qr{^if \[ -n "\$\{LAZYSITE_GATE_STATE_ROOT:-\}" \]; then$}m, 'release.sh refuses the variable' );
unlike( slurp("$root/tools/release.sh"), qr{STATE_ROOT=\$\{LAZYSITE_GATE_STATE_ROOT}, 'and never reads it into its state' );

# A real gate, with the variable unset, still locks where it did.
like( slurp("$root/tools/gate-main.sh"), qr{^exec 9>"\$GATE_DIR/\.gate-main\.lock"$}m, 'gate-main.sh still locks under GATE_DIR' );
like( slurp("$root/tools/gate-remote.sh"), qr{^exec 9>"\$GATE_DIR/\.gate-main\.lock"$}m, 'gate-remote.sh takes the same lock' );

done_testing();

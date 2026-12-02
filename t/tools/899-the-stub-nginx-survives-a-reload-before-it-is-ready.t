#!/usr/bin/perl
# n967: the stub nginx of the container tests, and the flake it had. The supervisor sends
# the nginx it started a HUP (a reload) once it has written the first server blocks; in
# about 1 run in 20 that landed while the stub was still starting, before its trap, and the
# stub died of the signal ("nginx exited (129)") and took the container with it.
#
# The window is widened here without any load: LAZYSITE_STUB_NGINX_DELAY makes the stub
# wait after its traps and before it starts, and the HUP is sent into that wait. The old
# layout (traps after the start-up) is built here as the contrast and dies every time.
use strict;
use warnings;
use FindBin qw($RealBin);
use lib "$RealBin/../lib";
use Test::More;
use File::Temp qw(tempdir);
use Time::HiRes qw(sleep);
use ContainerStubs ();

my $t = tempdir( CLEANUP => 1 );

sub spit {
    my ( $p, $s ) = @_;
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $s;
    close $fh;
    chmod 0755, $p;
}

sub slurp {
    open my $fh, '<', $_[0] or return '';
    local $/;
    return scalar <$fh>;
}

# Run $stub, send it a HUP while it is still in its start-up wait, return its wait status
# (or undef if it was still alive after the wait).
sub hup_early {
    my ($stub) = @_;
    local $ENV{LAZYSITE_STUB_NGINX_DELAY} = 1.5;
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        exec $stub or die "exec: $!";
    }
    sleep 0.5;
    kill 'HUP', $pid;
    my $st;
    for ( 1 .. 40 ) {
        if ( waitpid( $pid, 1 ) == $pid ) { $st = $?; last }
        sleep 0.1;
    }
    if ( !defined $st ) {
        kill 'TERM', $pid;
        waitpid( $pid, 0 );
    }
    return $st;
}

# The contrast: what the stubs were, traps after the start-up.
spit( "$t/old", "#!/bin/bash\n[ -n \"\${LAZYSITE_STUB_NGINX_DELAY:-}\" ] && sleep \"\$LAZYSITE_STUB_NGINX_DELAY\"\ntrap '' HUP\nwhile :; do sleep 0.2; done\n" );
my $st = hup_early("$t/old");
ok( defined $st && ( $st & 127 ) == 1, 'a stub that sets its trap late dies of the HUP that arrives first' );

spit( "$t/ignore", ContainerStubs::nginx_stub() );
is( hup_early("$t/ignore"), undef, 'the shared stub ignores a HUP that arrives before it has started' );

spit( "$t/count", ContainerStubs::nginx_stub( reloads => "$t/reloads", started => "$t/started" ) );
is( hup_early("$t/count"), undef, 'the counting stub survives it too' );
like( slurp("$t/reloads"), qr/^reload$/m, 'and counts the reload it was sent' );

done_testing;

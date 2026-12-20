package Lazysite::Daemon::Service::PaymentsEndpoint;

# SM1515 R1: THE PAYMENTS ENDPOINT'S WARM-FORK PARENT, AS A SERVICE UNDER lazysited (beside the Odoo one).
#
# A thin parent over the program Lazysite::WarmFork is, as
# Lazysite::Daemon::Service::Oomd is over oomd (and the Odoo endpoint's service is over the same program):
#
#   * it runs while the daemon extension (the supervisor's own gate) AND the payments
#     extension are enabled, the site runs a one-rule pool (the only front end that
#     hands the parent a call) and the endpoint and a socket path are found. wanted()
#     is the one place that says so; with any missing NO PROCESS EXISTS and the
#     pool's front door runs the endpoint as a CGI, as before.
#   * the program starts in a FRESH perl (exec), never as a fork of the
#     supervisor, so what the parent holds is exactly what it loaded: code
#     (t/lint/272), never the supervisor's configuration reads;
#   * it waits for `lazysite-warm-fork ready <socket>`; SIGTERM is passed on and
#     waited for; a crash is the supervisor's (this exits non-zero, and the backoff
#     and `failed` ceiling apply as for the scheduler and oomd);
#   * RESTARTED ON UPGRADE: the program exits 75 when a file it loaded has changed
#     on disk (an upgrade of the engine), and this starts a new one at once, which
#     is not counted as a failure.
#
# THE RUN USER is whatever lazysited runs as (SM760): the request path's user, the
# user the pool's workers run as, who are the program's only clients through the
# 0700 run directory.
use strict;
use warnings;
use POSIX                    ();
use Time::HiRes              ();
use File::Basename           ();
use File::Path               qw(make_path);
use Lazysite::Util           qw(log_event);
use Lazysite::Paths          ();
use Lazysite::WarmFork::Wire ();
use Lazysite::WarmFork::Launch (); # SM1576: the start, the wait and the stop, for any endpoint

our $VERSION = '0.1';

# A test replaces these.
our $SCRIPT;                       # the endpoint; else found (script_for)
our $READY_WAIT = 30;              # seconds the program has to say it is ready
our $STOP_WAIT  = 10;
our @PROGRAM_ARGS;    # more arguments for the program (a test's --check-every, --settle)

# SM1369 X5, H-5 (n782): the endpoint this parent serves, as the extension
# declares it (hooks.endpoints, warm: 1): its socket is named for it, and the
# modules it declares to preload are handed to the program.
our $ENDPOINT = 'lazysite-pay.pl';

# The endpoint the web server would run: the site's cgi-bin beside the docroot
# (every shipped layout), else the engine tree this module was loaded from (a
# source tree, the deb's /usr/share/lazysite). undef when neither has it.
sub script_for {
    my ($root) = @_;
    return $SCRIPT if defined $SCRIPT;
    my @c = ("$root/../cgi-bin/lazysite-pay.pl");
    if ( my $me = $INC{'Lazysite/Daemon/Service/PaymentsEndpoint.pm'} ) {
        my $engine = File::Basename::dirname($me) . '/../../../../../..'; # extensions/payments/lib/Lazysite/Daemon/Service
        push @c, "$engine/lazysite-pay.pl";
    }
    for my $c (@c) {
        next unless -f $c && -r _;
        require Cwd;
        return Cwd::abs_path($c);
    }
    return undef;
}

# The gate. The parent runs only where a request can reach it. Only the one-rule pool's front door
# (FRONT_DOOR=1 in the pool conf; Lazysite::Paths::pool_front_door_for) routes /cgi-bin/lazysite-pay.pl
# to a warm parent: the split templates send the pool only the Odoo endpoint's path and everything
# else to fcgiwrap, so a parent there would be waited on by nobody. (The Odoo endpoint'"'"'s service
# gates on any pool conf, because the split templates do route its path to the pool.) The payments
# extension is enabled, the endpoint is found, and the socket path fits. A plain-CGI site or a
# split-template site has no front door, so no parent. Reads only; asked every few seconds by the
# supervisor.
sub wanted {
    my ($root) = @_;
    return 0 unless Lazysite::Paths::pool_front_door_for($root);
    require Lazysite::Manager::Extensions;
    no warnings 'once';
    local $Lazysite::Manager::Extensions::DOCROOT = $root;
    return 0 unless Lazysite::Manager::Extensions::extension_enabled('extensions/payments.pl');
    return 0 unless defined script_for($root);
    my ($sock) = Lazysite::WarmFork::Wire::socket_for( Lazysite::Paths::lazysite_dir($root), $ENDPOINT );
    return defined $sock ? 1 : 0;
}

# The modules the extension declares for the parent to compile beside the
# endpoint's own (hooks.endpoints, preload), from the site's hook index: the
# OOM client its daemon path uses. Code only (t/lint/272); each is skipped by
# the program when it does not load.
sub _declared_preload {
    my ($root) = @_;
    require Lazysite::Extensions::Hooks;
    my $ep = Lazysite::Extensions::Hooks::warm_endpoint( Lazysite::Paths::lazysite_dir($root), $ENDPOINT );
    return $ep && ref $ep->{preload} eq 'ARRAY' ? @{ $ep->{preload} } : ();
}

sub run {
    my (%a)  = @_;
    my $root = $a{docroot};
    my $term = 0;
    local $SIG{TERM} = sub { $term = 1 };
    local $SIG{INT}  = sub { $term = 1 };
    local $SIG{HUP}  = 'IGNORE';    # the children read the config per request

    my $script = script_for($root);
    my ( $sock, $why ) = Lazysite::WarmFork::Wire::socket_for( Lazysite::Paths::lazysite_dir($root), $ENDPOINT );
    unless ( defined $script && defined $sock ) {
        log_event( 'ERROR', 'warm-fork', 'the payments endpoint cannot be warm-forked',
            reason => defined $script ? $why : 'lazysite-pay.pl is not found' );
        return 1;
    }
    ( my $dir = $sock ) =~ s{/[^/]+\z}{};
    my $um = umask 077;
    make_path( $dir, { mode => 0700 } );
    umask $um;
    chmod 0700, $dir;

    while (1) {
        my ( $pid, $r ) = Lazysite::WarmFork::Launch::start(
            docroot => $root, script => $script, socket => $sock,
            preload => [ _declared_preload($root) ], args => [@PROGRAM_ARGS] );
        unless ($pid) { log_event( 'ERROR', 'warm-fork', 'could not start the warm-fork parent' ); return 1 }
        unless ( Lazysite::WarmFork::Launch::wait_ready( $pid, $r, sub { $term }, wait => $READY_WAIT ) ) {
            Lazysite::WarmFork::Launch::stop( $pid, wait => $STOP_WAIT );
            return 0 if $term;
            log_event( 'ERROR', 'warm-fork', 'the warm-fork parent did not say it was ready' );
            return 1;
        }
        my $code;
        while ( !$term ) {
            my $buf;
            1 while sysread( $r, $buf, 4096 );
            if ( waitpid( $pid, POSIX::WNOHANG() ) == $pid ) { $code = $? >> 8; last }
            Time::HiRes::sleep(0.2);
        }
        if ($term) { Lazysite::WarmFork::Launch::stop( $pid, wait => $STOP_WAIT ); return 0 }
        if ( $code == 75 ) {
            log_event( 'INFO', 'warm-fork', 'the warm-fork parent restarted for a changed engine' );
            next;
        }
        log_event( 'WARN', 'warm-fork', 'the warm-fork parent exited', exit => $code );
        return 1;
    }
}

1;

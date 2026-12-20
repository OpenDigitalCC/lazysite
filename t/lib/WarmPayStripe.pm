package WarmPayStripe;

# SM1515 R1 (t/integration/851): THE FAKE STRIPE FOR A WARM-FORK PARENT. A test's stand-in,
# preloaded into the payments endpoint's warm-fork parent (`--preload WarmPayStripe`), so that
# what a forked child calls as the provider is the FakeStripe of the test plan and nothing
# reaches a network. It runs only in a test's parent, never in an engine.
#
# Loaded in the PARENT: it notes the parent's pid, and puts a transport where the provider
# module (Lazysite::Payments::Stripe) looks for one. Called in a CHILD: the transport answers
# from a FakeStripe and appends one line to the log - the child's pid and its parent's, and
# which of the modules the parent was told to compile were already in %INC (a child that had to
# load one would show it as missing only if the parent had not).
use strict;
use warnings;
use JSON::PP ();
use FakeStripe;
use FakeOomPay;
require Lazysite::Payments::Stripe;
require Lazysite::Payments::Oom;

my $LOG = $ENV{WARMPAY_LOG};
die "WARMPAY_LOG is not set\n" unless defined $LOG && length $LOG;

my @WATCH = qw(LWP/UserAgent.pm LWP/Protocol/https.pm IO/Socket/SSL.pm Net/SSLeay.pm HTTP/Request.pm
    JSON/PP.pm Digest/SHA.pm Lazysite/Payments/Stripe.pm);

# The session id of a process (field 6 of /proc/PID/stat), for a test that asks whether it leads a session of its own.
sub _sid {
    my ($pid) = @_;
    open my $fh, '<', "/proc/$pid/stat" or return -1;
    my $s = <$fh>;
    close $fh;
    my ($rest) = $s =~ /\)\s+(.*)\z/s;
    return ( split ' ', $rest )[3];
}

sub _append {
    my ( $file, $text ) = @_;
    open my $fh, '>>', $file or die "$file: $!";
    print {$fh} $text;
    close $fh;
    return;
}

_append( "$LOG.parent", "$$\n" );

no warnings 'once';
$Lazysite::Payments::Stripe::TRANSPORT = sub {
    my ($req) = @_;
    my $answer = FakeStripe->new( n => $$ )->handle($req);
    _append( $LOG, JSON::PP->new->canonical->encode( { pid => $$, ppid => getppid(),
                url => $req->{url}, loaded => { map { $_ => ( exists $INC{$_} ? 1 : 0 ) } @WATCH } } ) . "\n" );
    return $answer;
};

# The stand-in Odoo of the hand-off (FakeOomPay, as t/unit/payments/96 uses it): the one order
# S70001, whose pay.settle call waits for the file named by WARMPAY_HOLD (a test's lever: it shows
# an answer was sent while Odoo was still being asked). Every call is logged, with the pid that
# made it and its parent's, beside the provider's log.
my $OOM = FakeOomPay->new;
$OOM->add_order('S70001');
$OOM->hold_until( $ENV{WARMPAY_HOLD} ) if defined $ENV{WARMPAY_HOLD} && length $ENV{WARMPAY_HOLD};
my $INNER = $OOM->caller_sub;
$Lazysite::Payments::Oom::CALLER = sub {
    my ($role) = @_;
    _append( "$LOG.oom", "start $$ " . getppid() . ' ' . _sid('self') . " $role\n" );
    my $r = $INNER->(@_);
    _append( "$LOG.oom", "end $$ $role\n" );
    return $r;
};

1;

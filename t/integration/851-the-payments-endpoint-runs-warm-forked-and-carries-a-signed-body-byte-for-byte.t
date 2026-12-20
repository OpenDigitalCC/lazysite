#!/usr/bin/perl
# SM1515 R1: THE PAYMENTS ENDPOINT RUNS WARM-FORKED, and the webhook's raw signed body crosses
# the warm wire byte for byte.
#
# lazysite-pay.pl is declared `warm => 1` with a preload list, and the payments extension declares
# a service (payments-endpoint) that runs the endpoint's warm-fork parent through the generic
# launcher (Lazysite::WarmFork::Launch), beside the Odoo one. The parent forks a fresh child per
# request, so no TLS connection is held across requests; what is held is the compile of the
# provider module, LWP, LWP::Protocol::https, IO::Socket::SSL, Net::SSLeay, HTTP::Request,
# JSON::PP and Digest::SHA.
#
# THE ARRANGEMENT: the real service (Lazysite::Daemon::Service::PaymentsEndpoint::run) starts a
# real parent on the site's socket, with the test's stand-in provider (t/lib/WarmPayStripe.pm,
# FakeStripe) preloaded into it (as -MWarmPayStripe would load it, so the precheck
# selects this test for the helper); the test speaks FastCGI to the socket as the pool's front door
# does. Local sockets only; nothing reaches a network and no Stripe is real.
#
#   - the declaration: the hook index says the endpoint is warm, with the preload list
#   - a start works warm: answered by a child of the parent, the provider called from the child
#     with the compile already in %INC (LWP, TLS and the rest were the parent's)
#   - the webhook through the warm path answers what the in-process run answers, case for case
#     (t/integration/807 and 808's: a signed paid completion, a duplicate, one byte changed,
#     another secret, no header, a malformed header, a stale signature, a secret being rolled)
#   - THE RAW BODY: a delivery whose bytes are awkward (CRLF and blank lines around it, UTF-8,
#     a 100 KB padded body that crosses many FastCGI records, a trailing newline) is
#     signed in the test and verified in the child; one bit changed is refused; a body ending
#     in a NUL holds its signature and is then refused as malformed-event (not bad-signature);
#     a body over the cap is 413 unread
#   - the gate: a parent is wanted only behind the one-rule pool's front door (FRONT_DOOR=1 in the
#     pool conf); no conf, or a conf without it (a split-template site), wants none
#   - a paid webhook starts the Odoo hand-off detached: Stripe's answer is back while the hand-off
#     (held by the fake Odoo) is still running, exactly one runs, it finishes after the child has
#     gone, and the answer is not sent twice
#   - THE FRONT DOOR'S REAL PATH: a signed webhook through a pool worker with the front door on
#     (its _read_request_body, its %ENV, _front_warm) into the warm parent, as nginx delivers it, and
#     a body shorter than its Content-Length refused 400 there; no CGI runs
#   - the parent exits and the service starts a new one when a file it compiled changes
#
# Sabotage: replace the detach in lazysite-pay.pl by an in-line hand-off (the promptness assertion
# goes red); add a byte to the body in the warm wire (the raw-body subtest goes red); remove the
# `warm` declaration from extensions/payments.pl (the declaration subtest goes red).
use strict;
use warnings;
use Test::More;
use File::Path  qw(make_path);
use File::Copy  ();
use JSON::PP    qw(decode_json);
use POSIX       ();
use Time::HiRes ();
use Socket      qw(AF_UNIX SOCK_STREAM sockaddr_un);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../extensions/payments/lib";
use TestHelper                  qw(repo_root env_passthrough);
use MiniFcgi                    qw(fcgi_request);
use FakeOomPay                  ();
use FakeStripe                  qw(event_json signed_header);
use PayTest                     qw(pay_site hit visitor start webhook webhook_secret);
use Lazysite::Paths             ();
use Lazysite::WarmFork::Wire    ();
use Lazysite::Extensions::Hooks ();
use Lazysite::Payments::Record  ();
use Lazysite::Daemon::Service::PaymentsEndpoint ();

my $root = repo_root();
my $site = pay_site();
my $d    = $site->{d};
my $lz   = $site->{lz};
( my $base = $d ) =~ s{/public_html\z}{};
my %WH = webhook_secret();

sub sid_of {
    my ($pid)  = @_;
    my $s      = slurp("/proc/$pid/stat");
    my ($rest) = $s =~ /\)\s+(.*)\z/s;
    return ( split ' ', $rest )[3];
}
sub slurp { open my $fh, '<:raw', $_[0] or return ''; local $/; my $t = <$fh>; close $fh; return $t // '' }
sub nap { Time::HiRes::sleep( $_[0] ) }
sub wait_until {
    my ( $code, $secs ) = @_;
    my $until = Time::HiRes::time() + $secs;
    while ( Time::HiRes::time() < $until ) { my $r = $code->(); return $r if $r; nap(0.2) }
    return 0;
}

# --- the stand-in provider, a copy in the test's own lib (the restart subtest touches it) ---
my $plib = "$base/plib";
make_path($plib);
File::Copy::copy( "$root/t/lib/WarmPayStripe.pm", "$plib/WarmPayStripe.pm" ) or die "copy: $!";
my $LOG = "$base/warm-stripe.log";
$ENV{WARMPAY_LOG}  = $LOG;
$ENV{WARMPAY_HOLD} = "$base/hold";    # the fake Odoo's pay.settle waits for this file
$ENV{PERL5LIB} = join ':', $plib, "$root/t/lib", ( defined $ENV{PERL5LIB} ? $ENV{PERL5LIB} : () );

sub log_lines { return map { decode_json($_) } grep { length } split /\n/, slurp($LOG) }
sub parent_pids { return grep { length } split /\n/, slurp("$LOG.parent") }

# --- the service starts the parent ---------------------------------------------------------
my ($sock) = Lazysite::WarmFork::Wire::socket_for( Lazysite::Paths::lazysite_dir($d), 'lazysite-pay.pl' );
like( $sock, qr{/lazysite/run/pay-endpoint\.sock\z}, 'the parent\'s socket is named for the endpoint' );
no warnings 'once';
$Lazysite::Daemon::Service::PaymentsEndpoint::SCRIPT = "$root/lazysite-pay.pl";
@Lazysite::Daemon::Service::PaymentsEndpoint::PROGRAM_ARGS = ( '--preload', 'WarmPayStripe', '--check-every', 1, '--settle', 1 );

# The gate, before anything runs: a pool conf is what makes a parent wanted.
subtest 'the gate wants a parent only behind the one-rule pool\'s front door' => sub {
    my $pools = "$base/pools";
    make_path($pools);
    local $ENV{LAZYSITE_POOLS_DIR} = $pools;
    ok( !Lazysite::Daemon::Service::PaymentsEndpoint::wanted($d), 'no pool conf: no parent is wanted' );
    open my $fh, '>', "$pools/site.conf" or die $!;
    print {$fh} "DOCROOT=$d\nUSER=nobody\n";
    close $fh;
    ok( !Lazysite::Daemon::Service::PaymentsEndpoint::wanted($d), 'a pool conf without FRONT_DOOR (a split-template site, whose pool is sent only the Odoo path): none wanted' );
    open $fh, '>', "$pools/site.conf" or die $!;
    print {$fh} "DOCROOT=$d\nUSER=nobody\nFRONT_DOOR=0\n";
    close $fh;
    ok( !Lazysite::Daemon::Service::PaymentsEndpoint::wanted($d), 'FRONT_DOOR=0: none wanted' );
    open $fh, '>', "$pools/site.conf" or die $!;
    print {$fh} "DOCROOT=$d\nUSER=nobody\nFRONT_DOOR=1\n";
    close $fh;
    ok( Lazysite::Daemon::Service::PaymentsEndpoint::wanted($d), 'FRONT_DOOR=1: wanted' );
    unlink "$pools/site.conf";
};

my @pids;
END {
    local $?;
    kill 'TERM', $_ for grep { defined } @pids;
    waitpid $_, 0 for grep { defined } @pids;
}
my $svc = fork() // die "fork: $!";
if ( !$svc ) {
    POSIX::_exit( Lazysite::Daemon::Service::PaymentsEndpoint::run( docroot => $d ) );
}
push @pids, $svc;

sub parent_up {
    return 0 unless -S $sock;
    require Socket;
    socket( my $s, Socket::AF_UNIX(), Socket::SOCK_STREAM(), 0 ) or return 0;
    return connect( $s, Socket::sockaddr_un($sock) ) ? 1 : 0;
}
ok( wait_until( \&parent_up, 60 ), 'the warm-fork parent is up, started by its service' )
    or TestHelper::cannot_run('the warm-fork parent did not start');
my ($parent) = parent_pids();
ok( $parent && kill( 0, $parent ), 'and the preloaded stand-in noted its pid (the parent\'s)' );

# One request over the warm wire: ( status, decoded body, raw head, raw body ).
sub warm {
    my (%o) = @_;
    my $body = defined $o{json} ? JSON::PP::encode_json( $o{json} ) : $o{body} // '';
    utf8::downgrade($body);
    my $res = Lazysite::WarmFork::Wire::request(
        $sock,
        { DOCUMENT_ROOT => $o{docroot} // $d,
            REQUEST_METHOD     => $o{method} // 'GET',
            QUERY_STRING       => $o{qs}     // '',
            CONTENT_LENGTH     => $o{length} // length $body,
            REMOTE_ADDR        => '203.0.113.5',
            LAZYSITE_LOG_LEVEL => 'FATAL',
            ( defined $o{json}   ? ( CONTENT_TYPE          => 'application/json' ) : () ),
            ( defined $o{cookie} ? ( HTTP_COOKIE           => $o{cookie} )         : () ),
            ( defined $o{sig}    ? ( HTTP_STRIPE_SIGNATURE => $o{sig} )            : () ),
        },
        $body,
        timeout => 60 );
    die "the warm parent was not reached: $res->{why}\n" unless $res->{connected};
    my ( $head, $json ) = split /\r\n\r\n/, $res->{out} // '', 2;
    my ($st) = ( $head // '' ) =~ /Status:\s*(\d+)/;
    return ( $st // 0, ( eval { decode_json( $json // '' ) } || {} ), $head // '', $json // '' );
}

# --- the declaration ----------------------------------------------------------------------
subtest 'the endpoint is declared warm, with the preload list' => sub {
    my $ep = Lazysite::Extensions::Hooks::warm_endpoint( $lz, 'lazysite-pay.pl' );
    ok( $ep, 'the hook index says lazysite-pay.pl is a warm endpoint' ) or return;
    my %pre = map { $_ => 1 } @{ $ep->{preload} || [] };
    for my $m (qw(LWP::UserAgent LWP::Protocol::https IO::Socket::SSL Net::SSLeay HTTP::Request JSON::PP Digest::SHA Lazysite::Payments::Stripe)) {
        ok( $pre{$m}, "it preloads $m" );
    }
};

# --- a start works warm --------------------------------------------------------------------
subtest 'a start is answered warm: a child of the parent, the compile already held' => sub {
    my ( $st, $r, $head ) = warm( qs => 'csrf=1' );
    is( $st, 200, '?csrf=1 is answered' ) or diag $head;
    my ($cookie) = $head =~ /Set-Cookie: (lzs_payments_visitor=[^;]+)/;
    ok( $cookie && $r->{visitor_token}, 'with a visitor cookie and token' );
    my $n0 = () = log_lines();
    ( $st, $r, $head ) = warm( method => 'POST', qs => 'start=1', cookie => $cookie, json => { visitor_token => $r->{visitor_token} } );
    is( $st, 200, 'the start is answered' ) or diag explain [ $head, $r ];
    like( $r->{url} // '', qr{\Ahttps://checkout\.stripe\.com/}, 'with the hosted page' );
    my @l = log_lines();
    is( scalar @l, $n0 + 1, 'the provider was called once, from the child' );
    my $c = $l[-1];
    is( $c->{ppid}, $parent, 'the child\'s parent is the warm-fork parent' );
    isnt( $c->{pid}, $parent, '...and it is a process of its own' );
    is( $c->{url}, 'https://api.stripe.com/v1/checkout/sessions', 'the call is the session create' );
    my @missing = grep { !$c->{loaded}{$_} } sort keys %{ $c->{loaded} };
    is_deeply( \@missing, [], 'LWP, TLS, HTTP::Request, JSON::PP, Digest::SHA and the provider module were all in %INC: the parent\'s compile' );
    my ($all) = Lazysite::Payments::Record::all_attempts($lz);
    ok( scalar( grep { ( $_->{state} // '' ) eq 'open' } @$all ), 'the attempt is on record, open' );
    ( undef, undef, $head ) = warm( method => 'POST', qs => 'start=1', cookie => $cookie, json => { visitor_token => $r->{visitor_token} } );
    my @l2 = log_lines();
    isnt( $l2[-1]{pid}, $c->{pid}, 'the next start is another child (no connection or state is shared)' ) if @l2 > @l;
};

# --- the webhook, warm -----------------------------------------------------------------------
my $ORD = 0;
sub attempt {
    my ($r) = Lazysite::Payments::Record::new_attempt( $lz, provider => 'stripe', mode => 'test', order_ref => 'SO' . ++$ORD,
        amount => 1999, currency => 'EUR', actor => 'visitor:0123456789abcdef' );
    Lazysite::Payments::Record::opened( $lz, $r->{id}, session => 'cs_test_w' . $ORD, url => 'https://checkout.stripe.com/c/pay/w' );
    return $r->{id};
}
sub state_of { my ($r) = Lazysite::Payments::Record::get( $lz, $_[0] ); return $r->{state} }
sub markers { opendir my $dh, "$lz/payments/events/stripe" or return (); return sort grep { !/^\./ } readdir $dh }

# The same delivery through the warm wire: ( status, decoded ).
sub warm_hook {
    my (%o)  = @_;
    my $body = $o{body} // event_json( %{ $o{event} || {} } );
    my $t    = $o{t}    // time;
    my @sec  = $o{secrets}    ? @{ $o{secrets} } : ( $WH{test} );
    my $sig  = exists $o{sig} ? $o{sig}          : signed_header( $body, $t, @sec );
    my ( $st, $r ) = warm( method => 'POST', qs => 'webhook=stripe', body => $body, sig => $sig );
    return ( $st, $r );
}

subtest 'the 807 and 808 webhook cases answer the same through the warm path' => sub {
    my $id = attempt();
    my ( $st, $r ) = warm_hook( event => { attempt => $id, id => 'evt_w1', payment => 'pi_w1' } );
    is( $st,           200, 'T1: a signed paid completion: 200' ) or diag explain $r;
    is( $r->{outcome}, 'applied', 'applied' );
    is( state_of($id), 'paid',    'the attempt is paid' );
    is_deeply( [ grep { /evt_w1/ } markers() ], ['evt_w1'], 'one marker' );
    ( $st, $r ) = warm_hook( event => { attempt => $id, id => 'evt_w1', payment => 'pi_w1' } );
    is_deeply( [ $st, $r->{outcome} ], [ 200, 'duplicate' ], 'the same event again: duplicate' );

    my $id3  = attempt();
    my $body = event_json( attempt => $id3, id => 'evt_w3' );
    ( my $bad = $body ) =~ s/evt_w3/evt_w4/;
    ( $st, $r ) = warm_hook( body => $bad, sig => signed_header( $body, time, $WH{test} ) );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'bad-signature' ], 'T3: one byte changed after signing: bad-signature' );
    is( state_of($id3), 'open', 'the attempt is untouched' );
    is_deeply( [ grep { /evt_w[34]/ } markers() ], [], 'and there is no marker' );

    my $b4 = event_json( id => 'evt_w4a' );
    ( $st, $r ) = warm_hook( body => $b4, sig => signed_header( $b4, time, 'whsec_SomebodyElsesSecretXX' ) );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'bad-signature' ], 'T4: another secret: bad-signature' );
    ( $st, $r ) = warm_hook( body => $b4, sig => undef );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'missing-header' ], 'no header: missing-header' );
    ( $st, $r ) = warm_hook( body => $b4, sig => 'v1=' . ( 'a' x 64 ) );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'malformed-header' ], 'no timestamp: malformed-header' );

    ( $st, $r ) = warm_hook( body => $b4, t => time - 400 );
    is( $st, 400, 'T5: a signature 400 s old: 400' );
    ( $st, $r ) = warm_hook( event => { attempt => attempt(), id => 'evt_w5' }, t => time - 200 );
    is( $st, 200, '200 s old passes' );

    my $id6 = attempt();
    my $b6  = event_json( attempt => $id6, id => 'evt_w6' );
    ( $st, $r ) = warm_hook( body => $b6, sig => signed_header( $b6, time, 'whsec_NotTheSecretOneXXXXXXX', $WH{test} ) );
    is_deeply( [ $st, $r->{outcome} ], [ 200, 'applied' ], 'T6: two v1 values, the second valid (a secret being rolled): applied' );

    my ( $gs, $g ) = warm( method => 'GET', qs => 'webhook=stripe' );
    is( $gs, 405, 'a GET to the webhook is refused' );
    my ( $ns, $n ) = warm( method => 'POST', qs => 'webhook=nobody', body => $b4, sig => signed_header( $b4, time, $WH{test} ) );
    is( $ns, 404, 'a provider name it does not have is not-found' ) or diag explain $n;
};

subtest 'the same cases answer the same in-process and warm' => sub {
    my @cases = (
        [ 'a good delivery' => sub { my $b = event_json( id => 'evt_cmp1', attempt => attempt() ); return ( $b, signed_header( $b, time, $WH{test} ) ) } ],
        [ 'a changed byte' => sub { my $b = event_json( id => 'evt_cmp2' ); ( my $x = $b ) =~ s/evt_cmp2/evt_cmp3/; return ( $x, signed_header( $b, time, $WH{test} ) ) } ],
        [ 'no header' => sub { return ( event_json( id => 'evt_cmp4' ), undef ) } ],
    );
    for my $c (@cases) {
        my ( $name, $mk )  = @$c;
        my ( $body, $sig ) = $mk->();
        my ( $ws, $wr ) = warm( method => 'POST', qs => 'webhook=stripe', body => $body, sig => $sig );
        my ( $is, $ir ) = hit( $site, method => 'POST', qs => 'webhook=stripe', body => $body, sig => $sig );
        # a good delivery is applied by whoever comes first; the other sees a duplicate
        my $same = $name eq 'a good delivery' ? ( $ws == $is && $ws == 200 ) : ( $ws == $is && ( $wr->{reason} // '' ) eq ( $ir->{reason} // '' ) );
        ok( $same, "$name: the same status ($ws) and reason" ) or diag explain [ $wr, $ir ];
    }
};

# THE PROOF THE WARM WIRE CARRIES A SIGNED BODY BYTE FOR BYTE: Stripe signs the bytes it sends and
# the check is over exactly those. Awkward bytes, signed here, must verify in the child.
subtest 'a signed body crosses the warm wire byte for byte' => sub {
# Each case builds the delivery for an event id: UTF-8 as raw bytes, CR and LF, tabs, a NUL
# in a string, and a body of 100 KB that crosses many FastCGI records.
    my $mk = sub {
        my ($id) = @_;
        my $j = event_json( attempt => attempt(), id => $id );
        $j =~ s/\}\z/,"note":"caf\xc3\xa9 \xe2\x82\xac"}/ or die 'no brace';
        return $j;
    };
    my %case = (
        'CRLF and blank lines around it' => sub { return "\r\n\r\n" . $mk->( $_[0] ) . "\r\n\r\n" },
        'UTF-8 and a trailing newline' => sub { return $mk->( $_[0] ) . "\n" },
        'tabs, CR and LF between the tokens' => sub { my $j = $mk->( $_[0] ); $j =~ s{,"}{,\t\r\n"}g; return $j },
        'a 100 KB body over many records' => sub { my $j = $mk->( $_[0] ); $j =~ s/\A\{/'{' . ( ' ' x 100_000 )/e; return $j },
    );
    my $i = 0;
    for my $name ( sort keys %case ) {
        my $b = $case{$name}->( 'evt_raw' . ++$i );
        utf8::downgrade($b);
        my ( $st, $r ) = warm_hook( body => $b );
        is_deeply( [ $st, $r->{outcome} // $r->{reason} // '' ], [ 200, 'applied' ], "$name (" . length($b) . ' bytes): verifies and applies' )
            or diag explain $r;
        my $flip = $b;
        substr( $flip, length($flip) - 9, 1 ) ^= "\x01"; # one bit, near the end of the bytes
        isnt( $flip, $b, '...a copy with one bit changed' );
        ( $st, $r ) = warm( method => 'POST', qs => 'webhook=stripe', body => $flip, sig => signed_header( $b, time, $WH{test} ) );
        is_deeply( [ $st, $r->{reason} // '' ], [ 400, 'bad-signature' ], "$name: one bit changed after signing is refused" );
    }
# A NUL is not JSON, so a body that carries one is refused as malformed - AFTER its signature held
# (a signature failure would say bad-signature): the byte was in what was signed and what was checked.
    my $nul = $mk->('evt_rawnul') . "\0";
    my ( $ns, $nr ) = warm_hook( body => $nul );
    is_deeply( [ $ns, $nr->{reason} ], [ 400, 'malformed-event' ], 'a body ending in a NUL verifies (it is refused as malformed, not as bad-signature)' );
    my $big = 'x' x ( 256 * 1024 + 1 );
    my ($st) = warm( method => 'POST', qs => 'webhook=stripe', body => $big, sig => signed_header( $big, time, $WH{test} ) );
    is( $st, 413, 'a body over the cap is 413' );
    my ( $s2, $r2 ) = warm( method => 'POST', qs => 'webhook=stripe', body => 'abc', length => 10, sig => 'v1=x' );
    is( $s2, 400, 'a body shorter than its Content-Length is refused' );
    like( $r2->{error} // '', qr/where Content-Length said/, '...by that' );
};

# A PAID WEBHOOK STARTS THE HAND-OFF DETACHED (Util::detach), from the warm child. The stand-in
# Odoo (t/lib/WarmPayStripe.pm) holds pay.settle until the test makes a file, so the hand-off is
# still running when Stripe's answer is back, and its calls are logged with the process that made them.
subtest 'a paid webhook answers Stripe at once and the hand-off runs once, detached' => sub {
    my $hs = pay_site( payments_order_reference => undef, payments_order_amount => undef, payments_order_currency => undef,
        payments_order_binding => 'shop-payable', payments_handoff_binding => 'shop-record',
        payments_provider_id => 3, payments_journal_id => 6, payments_payment_method_line_id => 11 );
    my $oom = FakeOomPay->new;
    my $o   = $oom->add_order('S70001');
    my ($rec) = Lazysite::Payments::Record::new_attempt( $hs->{lz}, provider => 'stripe', mode => 'test', order_ref => 'S70001',
        amount => 1999, currency => 'EUR', actor => 'visitor:0123456789abcdef', version => $oom->version_of($o), access_token => $o->{token} );
    Lazysite::Payments::Record::opened( $hs->{lz}, $rec->{id}, session => 'cs_test_h1', url => 'https://checkout.stripe.com/c/pay/h' );
    my $body = event_json( attempt => $rec->{id}, id => 'evt_h1', session => 'cs_test_h1', payment => 'pi_h1' );
    my $t0  = Time::HiRes::time();
    my $res = Lazysite::WarmFork::Wire::request( $sock, {
            DOCUMENT_ROOT => $hs->{d}, REQUEST_METHOD => 'POST', QUERY_STRING => 'webhook=stripe', CONTENT_LENGTH => length $body,
            REMOTE_ADDR => '203.0.113.5', LAZYSITE_LOG_LEVEL => 'FATAL', HTTP_STRIPE_SIGNATURE => signed_header( $body, time, $WH{test} ) },
        $body, timeout => 60 );
    my $took = Time::HiRes::time() - $t0;
    ok( $res->{connected} && $res->{complete}, 'the warm parent took it and the answer is complete' ) or diag explain $res;
    my $out = $res->{out} // '';
    like( $out, qr/\AStatus: 200/,       'answered 200' );
    like( $out, qr/"outcome":"applied"/, 'applied' );
    cmp_ok( $took, '<', 8, "the answer is back promptly (${took}s), while the hand-off is held" );
    is( scalar( () = $out =~ /^Status:/mg ), 1, 'one response, not a second from the detached copy' );
    my ( $head, $json ) = split /\r\n\r\n/, $out, 2;
    my ($cl) = $head =~ /Content-Length: (\d+)/;
    is( length( $json // '' ), $cl, 'and it is exactly its Content-Length long' );

    my $oomlog = "$LOG.oom";
    my @starts;
    ok( wait_until( sub { @starts = grep { /^start .* record$/ } split /\n/, slurp($oomlog); scalar @starts }, 30 ), 'the hand-off started (pay.settle was asked)' );
    my ( undef, $hpid, $hppid, $hsid ) = split ' ', $starts[0];
    isnt( $hpid, $parent, '...in a process of its own, not the parent' );
    is( $hsid, $hpid, 'it leads a session of its own (setsid), not the child\'s' );
    isnt( $hsid, sid_of($parent), '...a different session from the warm parent\'s, which every child shares' );
    ok( kill( 0, $hpid ), 'and it is still alive now that the request\'s child has exited' );
    my @ends = grep { /^end .* record$/ } split /\n/, slurp($oomlog);
    is( scalar @ends, 0, 'and it had not finished when the answer was back: it is held' );
    my ($held) = Lazysite::Payments::Record::get( $hs->{lz}, $rec->{id} );
    isnt( $held->{handoff}{state} // '', 'done', 'the attempt is not yet handed over' );

    open my $fh, '>', $ENV{WARMPAY_HOLD} or die $!;
    close $fh;
    ok( wait_until( sub { scalar grep { /^end .* record$/ } split /\n/, slurp($oomlog) }, 30 ), 'the hand-off finishes once Odoo answers, after the request is long over' );
    ok( wait_until( sub { my ($a) = Lazysite::Payments::Record::get( $hs->{lz}, $rec->{id} ); ( $a->{handoff}{state} // '' ) eq 'done' }, 30 ), 'and the attempt is done' );
    is( scalar( grep { /^start .* record$/ } split /\n/, slurp($oomlog) ), 1, 'exactly one hand-off ran' );
    unlink $ENV{WARMPAY_HOLD};
};

# THE FRONT DOOR'S REAL PATH, as nginx's one rule delivers it: a pool worker with the front door
# on reads the body (_read_request_body), keeps the request's environment and hands both to the
# warm parent (_front_warm). A shim stands where the CGI would be, so a fall-through to the CGI is seen.
subtest 'a signed webhook through the front door reaches the warm parent and verifies' => sub {
    my $cgibin = "$base/cgi-bin";
    make_path($cgibin);
    my $RAN = "$base/pay-cgi-ran.log";
    open my $sh, '>', "$cgibin/lazysite-pay.pl" or die $!;
    print {$sh} "#!/usr/bin/perl\nopen my \$fh, '>>', '$RAN' or die;\nprint {\$fh} \"ran\\n\";\nclose \$fh;\nexec \$^X, '$root/lazysite-pay.pl';\n";
    close $sh;
    chmod 0755, "$cgibin/lazysite-pay.pl";
    symlink "$root/lazysite-processor.pl", "$cgibin/lazysite-processor.pl" or die "symlink: $!";
    my $psock = "$base/pool.sock";
    socket( my $lsock, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!";
    CORE::bind( $lsock, sockaddr_un($psock) )    or die "bind: $!";
    listen( $lsock, 5 )                          or die "listen: $!";
    my $pool = fork() // die "fork: $!";
    if ( $pool == 0 ) {
        %ENV = ( env_passthrough(), PATH => $ENV{PATH}, DOCUMENT_ROOT => $d, LAZYSITE_FCGI_WORKERS => 1,
            LAZYSITE_FCGI_MAX_REQUESTS => 500, LAZYSITE_FRONT_DOOR => 1, LAZYSITE_CGIBIN => $cgibin );
        POSIX::dup2( fileno($lsock), 0 ) or die "dup2: $!";
        open STDERR, '>', "$base/worker-stderr.log" or die $!;
        exec $^X, "$root/lazysite-processor.pl";
        die "exec: $!";
    }
    close $lsock;
    push @pids, $pool;

    my $door = sub {
        my ( $body, %o ) = @_;
        my $r = fcgi_request( $psock, {
                REQUEST_METHOD => 'POST', QUERY_STRING => 'webhook=stripe', CONTENT_LENGTH => $o{length} // length $body,
                CONTENT_TYPE => 'application/json', REMOTE_ADDR => '198.51.100.1', HTTP_HOST => 'site.test', DOCUMENT_ROOT => $d,
                SCRIPT_NAME => '/cgi-bin/lazysite-pay.pl', REDIRECT_URL => '/cgi-bin/lazysite-pay.pl',
                REQUEST_URI => '/cgi-bin/lazysite-pay.pl?webhook=stripe',
                ( defined $o{sig} ? ( HTTP_STRIPE_SIGNATURE => $o{sig} ) : () ) }, $body );
        my $out = $r->{stdout} // '';
        my ($st) = $out =~ /\AStatus:\s*(\d+)/;
        my ( undef, $json ) = split /\r?\n\r?\n/, $out, 2;
        return ( $st // 0, ( eval { decode_json( $json // '' ) } || {} ), $out );
    };

    my $id = attempt();
    my $b  = event_json( attempt => $id, id => 'evt_door1', payment => 'pi_door1' );
    $b =~ s/\}\z/,"note":"caf\xc3\xa9 \xe2\x82\xac"}/ or die 'no brace';
    $b = "\r\n$b\r\n\r\n";
    utf8::downgrade($b);
    my ( $st, $r, $raw ) = $door->( $b, sig => signed_header( $b, time, $WH{test} ) );
    is( $st, 200, 'a signed delivery with CRLF and UTF-8 bytes through the front door is answered 200' ) or diag $raw;
    is( $r->{outcome},      'applied', 'it verified and applied' );
    is( state_of($id),      'paid',    'the attempt is paid' );
    is( length slurp($RAN), 0,         'and no CGI ran: the warm parent answered' );

    my $b2 = event_json( id => 'evt_door2' );
    ( $st, $r ) = $door->( $b2, sig => signed_header( $b2, time, $WH{test} ) =~ s/([0-9a-f])\z/$1 eq '0' ? '1' : '0'/er );
    is_deeply( [ $st, $r->{reason} ], [ 400, 'bad-signature' ], 'a damaged signature is refused on that path' );

    ( $st, $r, $raw ) = $door->( 'abc', length => 10, sig => 'v1=x' );
    is( $st, 400, 'a body shorter than its Content-Length is refused 400 on that path' ) or diag $raw;
    like( $r->{error} // '', qr/where Content-Length said/, '...by that' );
    is( length slurp($RAN), 0, 'still no CGI' );
};

# --- an engine change restarts the parent ----------------------------------------------------
subtest 'the parent exits and the service starts a new one when a file it compiled changes' => sub {
    my $old = $parent;
    my $f   = "$plib/WarmPayStripe.pm";
    my $t   = slurp($f);
    open my $fh, '>:raw', $f or die $!;
    print {$fh} $t . "\n# changed\n";
    close $fh;
    my $new;
    ok( wait_until( sub { my ($p) = reverse parent_pids(); $new = $p; $p && $p ne $old && parent_up() }, 60 ), 'a new parent answers on the socket' );
    ok( !kill( 0, $old ), 'the old parent has gone' );
    my ($st) = warm( qs => 'csrf=1' );
    is( $st, 200, 'and it answers' );
    kill 'TERM', $svc;
    waitpid $svc, 0;
    @pids = grep { $_ != $svc } @pids;   # the pool worker stays on the list: END stops it
    ok( wait_until( sub { !-e $sock }, 20 ), 'with the service stopped, the parent and its socket are gone' );
};

done_testing;

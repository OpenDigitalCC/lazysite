#!/usr/bin/perl
# SM1535 (ruling 342): A FORM CHECKS THAT AN EMAIL ADDRESS CAN BE DELIVERED TO.
#
# Lazysite::EmailCheck against a stand-in DNS server and a stand-in SMTP server on
# 127.0.0.1 (t/lib/EmailCheckStandIn.pm): the real Net::DNS runs, timeouts and all,
# and no real network is used. What it holds:
#
#   - each REFUSAL: no such domain, no mail host, a null MX, and a 550, 551 or 553
#     for the recipient;
#   - each UNVERIFIED reason: timeout, temporary, private-address, rate-capped,
#     servfail and no-resolver - and that none of them refuses;
#   - the session is an ordinary MTA's (ruling 350): EHLO, STARTTLS when offered and
#     EHLO again, MAIL FROM (the site's sender), ONE RCPT TO (a 250 is verified), RSET,
#     QUIT, and never DATA; port 25 only; the mail hosts are tried in preference
#     order, two at most;
#   - the ADDRESS GUARD: no connection to a loopback, private, link-local, CGNAT,
#     multicast, unspecified or documentation address, v4 or v6, v4-mapped included,
#     with the test seam off; and the per-host bound, one session in five minutes and
#     twenty a day;
#   - the BUDGET: a server that stalls holds the whole check to six seconds and a
#     little, across every address;
#   - the CACHE (a refused and an accepted answer for a day, an unverified one not)
#     and the CAP (five a hour per address, no network call over it).
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use JSON::PP   ();
use Time::HiRes ();
use FindBin;
use lib "$FindBin::Bin/../../lib", "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root run_child);

plan skip_all => 'Net::DNS is not installed' unless eval { require Net::DNS; 1 };

use EmailCheckStandIn;
require Lazysite::EmailCheck;

my $root = repo_root();

my %zone = (
    'mx1.test'       => { A  => ['127.0.0.1'] },
    'mx2.test'       => { A  => ['127.0.0.2'] },
    'ok.test'        => { MX => [ [ 10, 'mx1.test' ], [ 20, 'mx2.test' ] ] },
    'order.test'     => { MX => [ [ 20, 'mx2.test' ], [ 10, 'mx1.test' ] ] },
    'three.test'     => { MX => [ [ 10, 'dead1.test' ], [ 20, 'dead2.test' ], [ 30, 'mx1.test' ] ] },
    'dead1.test'     => {},
    'dead2.test'     => {},
    'catchall.test'  => { MX => [ [ 10, 'mx1.test' ] ] },
    'nomx.test'      => { A    => ['192.0.2.1'] },
    'aaaaonly.test'  => { AAAA => ['2001:db8::1'] },
    'nothing.test'   => {},
    'nullmx.test'    => { MX => [ [ 0, '.' ] ] },
    'servfail.test'  => { rcode => 'SERVFAIL' },
    'stall.test'     => { stall => 1 },
    # Mail hosts the guard must refuse, each a different kind of non-public address.
    'p-loop.test'    => { MX => [ [ 10, 'h-loop.test' ] ] },
    'h-loop.test'    => { A => ['127.0.0.1'] },
    'p-ten.test'     => { MX => [ [ 10, 'h-ten.test' ] ] },
    'h-ten.test'     => { A => ['10.1.2.3'] },
    'p-ll4.test'     => { MX => [ [ 10, 'h-ll4.test' ] ] },
    'h-ll4.test'     => { A => ['169.254.10.20'] },
    'p-loop6.test'   => { MX => [ [ 10, 'h-loop6.test' ] ] },
    'h-loop6.test'   => { AAAA => ['::1'] },
    'p-ll6.test'     => { MX => [ [ 10, 'h-ll6.test' ] ] },
    'h-ll6.test'     => { AAAA => ['fe80::1'] },
    'p-map.test'     => { MX => [ [ 10, 'h-map.test' ] ] },
    'h-map.test'     => { AAAA => ['::ffff:127.0.0.1'] },
    'p-two.test'     => { MX => [ [ 10, 'h-ten.test' ], [ 20, 'h-two.test' ] ] },
    'h-two.test'     => { A => ['192.168.1.1'] },
);

my $dns  = EmailCheckStandIn::start_dns( \%zone );
my $smtp = EmailCheckStandIn::start_smtp( EmailCheckStandIn::default_rule() );

%Lazysite::EmailCheck::RESOLVER_ARGS = ( nameservers => ['127.0.0.1'], port => $dns->port );
$Lazysite::EmailCheck::SMTP_PORT     = $smtp->port;
# The stand-ins are on 127.0.0.1, so the address guard is off for the file - the test
# seam, the only way it is off - and switched on again where the guard is the subject.
$Lazysite::EmailCheck::ALLOW_PRIVATE     = 1;
$Lazysite::EmailCheck::HOST_MIN_INTERVAL = 0;
# Short per-step timeouts, so a stalled step is quick; the budget test sets its own.
$Lazysite::EmailCheck::DNS_TIMEOUT   = 0.6;
$Lazysite::EmailCheck::STEP_TIMEOUT  = 0.6;

my $cache = tempdir( 'cache-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
my @logged;

sub chk {
    my ( $level, @addresses ) = @_;
    @logged = ();
    return Lazysite::EmailCheck::check(
        addresses => \@addresses,
        level     => $level,
        cache_dir => $cache,
        helo      => 'www.example.org',
        mail_from => 'no-reply@example.org',
        log       => sub { push @logged, "$_[0]: $_[1]" },
    );
}

sub fresh { unlink glob("$cache/*"); $dns->forget; $smtp->forget }

# ---------------------------------------------------------------------------
subtest 'the domain check: what refuses' => sub {
    fresh();
    my $r = chk( domain => 'a@nosuch.test' );
    is( $r->{result}, 'refused', 'a domain that does not exist is refused (NXDOMAIN)' );
    is( $r->{reason}, 'nxdomain', '...with its reason for the log' );

    $r = chk( domain => 'a@nothing.test' );
    is( $r->{result}, 'refused', 'a domain with no MX, A or AAAA is refused' );
    is( $r->{reason}, 'no-mail-host', '...with its reason' );
    my @q = grep { /nothing\.test/ } $dns->lines;
    is_deeply( \@q, [ 'MX nothing.test', 'A nothing.test', 'AAAA nothing.test' ],
        'it looked for MX, then A, then AAAA' );

    $r = chk( domain => 'a@nullmx.test' );
    is( $r->{result}, 'refused', 'a null MX (RFC 7505) is refused' );
    is( $r->{reason}, 'null-mx', '...with its reason' );
};

subtest 'the domain check: what passes' => sub {
    fresh();
    is( chk( domain => 'a@ok.test' )->{result},       'ok', 'a domain with MX records' );
    is( chk( domain => 'a@nomx.test' )->{result},     'ok', 'no MX, an A record: the domain is its own mail host' );
    is( chk( domain => 'a@aaaaonly.test' )->{result}, 'ok', 'no MX, no A, an AAAA record' );
    is( chk( domain => 'a@OK.test' )->{result},       'ok', 'the domain is read in lower case' );
    is( $smtp->count, 0, 'the domain level never connects to a mail server' );
};

subtest 'unverified, never refused: servfail, timeout, no address' => sub {
    fresh();
    my $r = chk( domain => 'a@servfail.test' );
    is( $r->{result}, 'unverified', 'SERVFAIL does not refuse' );
    is( $r->{reason}, 'servfail',   '...it gives servfail' );

    my $t0 = Time::HiRes::time();
    $r = chk( domain => 'a@stall.test' );
    is( $r->{result}, 'unverified', 'a resolver that does not answer does not refuse' );
    is( $r->{reason}, 'timeout',    '...it gives timeout' );
    cmp_ok( Time::HiRes::time() - $t0, '<', 3, '...and the query was bounded by its own timeout' );

    $r = chk( domain => 'not an address' );
    is( $r->{result}, 'unverified', 'a value that is no address is not looked up' );
    is( $dns->count(qr/not an address/), 0, '...and nothing was asked for it' );
};

subtest 'the mailbox check: what refuses (550, 551, 553)' => sub {
    for my $case ( [ nobody => 550 ], [ gone => 551 ], [ elsewhere => 553 ] ) {
        fresh();
        my $r = chk( mailbox => "$case->[0]\@ok.test" );
        is( $r->{result}, 'refused', "a $case->[1] for the recipient refuses" );
        is( $r->{reason}, 'no-such-user', '...with its reason' );
    }
};

subtest 'the mailbox check: a real mailbox passes, in one polite session' => sub {
    fresh();
    my $r = chk( mailbox => 'alice@ok.test' );
    is( $r->{result}, 'ok', 'a 250 for the recipient: the address is good' );
    my @l = $smtp->lines;
    is_deeply(
        [ map { s/\A\S+ //r } grep { !/\ACONNECT/ } @l ],
        [ 'EHLO www.example.org', 'MAIL FROM:<no-reply@example.org>', 'RCPT TO:<alice@ok.test>', 'RSET', 'QUIT' ],
        'EHLO with the site\'s name, MAIL FROM the sender, ONE RCPT, RSET, QUIT',
    );
    is( scalar( grep { /\bDATA\b/ } @l ), 0, 'DATA is never sent' );
};

subtest 'the mailbox check: unverified reasons' => sub {
    fresh();
    my $r = chk( mailbox => 'greylist@ok.test' );
    is( $r->{result}, 'unverified', 'a 450 does not refuse' );
    is( $r->{reason}, 'temporary',  '...it gives temporary' );

    fresh();
    $r = chk( mailbox => 'blocked@ok.test' );
    is( $r->{result}, 'unverified', 'any other answer (a 554) does not refuse' );
    is( $r->{reason}, 'temporary',  '...it gives temporary' );

    fresh();
    $r = chk( mailbox => 'anyone@catchall.test' );
    is( $r->{result}, 'ok', 'a 250 is accepted as verified, even from a server that would say it to anyone' );
    is( scalar( grep { /RCPT TO/ } $smtp->lines ), 1, '...and only one RCPT is asked (no random-name probe)' );

    fresh();
    $r = chk( mailbox => 'stallrcpt@ok.test' );
    is( $r->{result}, 'unverified', 'a server that stops answering does not refuse' );
    is( $r->{reason}, 'timeout',    '...it gives timeout' );

    fresh();
    $r = chk( mailbox => 'alice@servfail.test' );
    is( $r->{reason}, 'servfail', 'a domain the resolver could not answer for never reaches SMTP' );
    is( $smtp->count, 0, '...no connection was made' );
};

subtest 'the mail hosts: preference order, at most two' => sub {
    fresh();
    chk( mailbox => 'alice@order.test' );
    my ($first) = $smtp->lines;
    is( $first, 'CONNECT 127.0.0.1', 'the lower preference (mx1, 127.0.0.1) is asked first' );
    is( $smtp->count(qr/\ACONNECT/), 1, '...and the session was enough, so the other was not asked' );

    fresh();
    my $r = chk( mailbox => 'alice@three.test' );
    is( $r->{result}, 'unverified', 'two hosts that cannot be reached, a third that could: unverified' );
    is( $smtp->count(qr/\ACONNECT/), 0, 'only two hosts are tried, so the third was never connected to' );
    is( $dns->count(qr/\A(?:A|AAAA) dead[12]\.test\z/), 4, '...the two were looked up (A then AAAA each)' );
    is( $dns->count(qr/\ASRV\b/), 0, 'no SRV record was asked for: this is delivery, not submission' );
};

# ---------------------------------------------------------------------------
subtest 'the address guard: no connection to a non-public address' => sub {
    local $Lazysite::EmailCheck::ALLOW_PRIVATE = 0;    # the seam OFF: the product's own behaviour
    for my $c (
        [ 'p-loop.test'  => '127.0.0.1' ],
        [ 'p-ten.test'   => '10.1.2.3' ],
        [ 'p-ll4.test'   => '169.254.10.20' ],
        [ 'p-loop6.test' => '::1' ],
        [ 'p-ll6.test'   => 'fe80::1' ],
        [ 'p-map.test'   => '::ffff:127.0.0.1' ],
        )
    {
        fresh();
        my $r = chk( mailbox => "alice\@$c->[0]" );
        is( $r->{result}, 'unverified',      "a mail host at $c->[1] is not connected to" );
        is( $r->{reason}, 'private-address', '...the reason is private-address' );
        is( $smtp->count, 0, '...no connection was made' );
    }

    fresh();
    my $r = chk( mailbox => 'alice@p-two.test' );
    is( $r->{reason}, 'private-address', 'two hosts, neither public: private-address' );
    is( $dns->count(qr/\A(?:A|AAAA) h-two\.test\z/), 2, '...and the next mail host was tried (looked up) after the first' );
    is( $smtp->count, 0, '...with no connection' );

    for my $ip (qw(127.0.0.1 127.1.2.3 10.0.0.1 172.16.5.5 172.31.255.255 192.168.0.1 169.254.0.1 100.64.0.1
        100.127.255.254 0.0.0.0 224.0.0.1 239.1.1.1 255.255.255.255 240.0.0.1 192.0.2.1 198.51.100.1 203.0.113.1
        198.18.0.1 ::1 :: fe80::1 fc00::1 fd00::1 ff02::1 2001:db8::1 ::ffff:127.0.0.1 ::ffff:10.0.0.1
        ::ffff:192.168.1.1 64:ff9b::7f00:1 2002:7f00:1::1 not-an-ip))
    {
        ok( !Lazysite::EmailCheck::public_address($ip), "$ip is not public" );
    }
    for my $ip (qw(8.8.8.8 93.184.216.34 172.32.0.1 100.128.0.1 ::ffff:8.8.8.8 2606:4700::1111 2001:4860:4860::8888)) {
        ok( Lazysite::EmailCheck::public_address($ip), "$ip is public" );
    }
};

# ---------------------------------------------------------------------------
subtest 'an ordinary MTA: STARTTLS when offered, then EHLO again, with no certificate check' => sub {
    my $d = tempdir( 'tls-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    my $rc = run_child( [ 'openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', "$d/k.pem", '-out', "$d/c.pem",
            '-days', '2', '-subj', '/CN=not-the-mail-host.invalid' ], stderr => 'discard' )->{status};
    if ( $rc != 0 ) { ok( 1, 'skipped: no openssl to make a certificate' ); return }
    my $tls = EmailCheckStandIn::start_smtp( EmailCheckStandIn::default_rule( starttls => 1 ),
        starttls => 1, tls => { cert => "$d/c.pem", key => "$d/k.pem" } );
    local $Lazysite::EmailCheck::SMTP_PORT = $tls->port;
    fresh();
    my $r = chk( mailbox => 'alice@ok.test' );
    is( $r->{result}, 'ok', 'a self-signed certificate for another name does not stop the check' );
    my @l = map { s/\A\S+ //r } grep { !/\ACONNECT/ } $tls->lines;
    is_deeply(
        \@l,
        [ 'EHLO www.example.org', 'STARTTLS', 'TLS-STARTED', 'EHLO www.example.org',
            'MAIL FROM:<no-reply@example.org>', 'RCPT TO:<alice@ok.test>', 'RSET', 'QUIT' ],
        'EHLO, STARTTLS, the handshake, EHLO again, then the same session',
    ) or diag explain \@l;

    fresh();
    $tls->forget;
    $r = chk( mailbox => 'nobody@ok.test' );
    is( $r->{result}, 'refused', 'a 550 over TLS refuses as it does in the clear' );
    $tls->stop;
};

# ---------------------------------------------------------------------------
subtest 'the per-host bound: one session in five minutes, twenty a day' => sub {
    fresh();
    local $Lazysite::EmailCheck::HOST_MIN_INTERVAL = 300;
    is( chk( mailbox => 'alice@catchall.test' )->{result}, 'ok', 'the first session with a mail host' );
    my $n = $smtp->count(qr/\ACONNECT/);
    my $r = chk( mailbox => 'bob@catchall.test' );
    is( $r->{result}, 'unverified',  'a second address at the same host within five minutes is not asked' );
    is( $r->{reason}, 'rate-capped', '...it gives rate-capped' );
    is( $smtp->count(qr/\ACONNECT/), $n, '...and no connection was made' );

    # Five minutes on: the stamp is old, the host may be asked again.
    for my $f ( glob("$cache/host-*.json") ) {
        my $rec = JSON::PP::decode_json( do { local ( @ARGV, $/ ) = $f; <> } );
        $rec->{sessions} = [ map { $_ - 301 } @{ $rec->{sessions} } ];
        open my $o, '>', $f or die $!;
        print {$o} JSON::PP::encode_json($rec);
        close $o;
    }
    is( chk( mailbox => 'bob@catchall.test' )->{result}, 'ok', 'after five minutes it is asked again' );

    fresh();
    local $Lazysite::EmailCheck::HOST_MIN_INTERVAL = 0;
    local $Lazysite::EmailCheck::HOST_PER_DAY      = 3;
    my @got = map { chk( mailbox => "u$_\@catchall.test" )->{reason} } 1 .. 5;
    is_deeply( \@got, [ '', '', '', 'rate-capped', 'rate-capped' ], 'three sessions a day, then rate-capped' );
    is( $smtp->count(qr/\ACONNECT/), 3, '...and only three connections were made' );
    my ($hf) = glob("$cache/host-*.json");
    like( $hf, qr/host-[0-9a-f]{32}\.json\z/, 'counted in a file per mail host in the cache directory' );
};

# ---------------------------------------------------------------------------
subtest 'the cache: a refused and an accepted answer, not an unverified one' => sub {
    fresh();
    chk( domain => 'a@ok.test' );
    my $n = $dns->count;
    chk( domain => 'b@ok.test' );
    is( $dns->count, $n, 'an accepted domain is answered from the cache (another address, no lookup)' );
    my ($file) = glob("$cache/domain-*.json");
    ok( $file, 'a JSON file per domain in the cache directory' );
    unlike( do { local ( @ARGV, $/ ) = $file; <> }, qr/\@/, '...which holds no address' );

    chk( domain => 'a@nosuch.test' );
    $n = $dns->count;
    is( chk( domain => 'c@nosuch.test' )->{result}, 'refused', 'a refused domain is answered...' );
    is( $dns->count, $n, '...from the cache too' );

    chk( domain => 'a@servfail.test' );
    $n = $dns->count;
    chk( domain => 'b@servfail.test' );
    cmp_ok( $dns->count, '>', $n, 'an unverified answer is NOT cached: the resolver is asked again' );

    # A day old is stale.
    for my $f ( glob("$cache/domain-*.json") ) {
        my $rec = JSON::PP::decode_json( do { local ( @ARGV, $/ ) = $f; <> } );
        $rec->{t} = time() - 25 * 3600;
        open my $o, '>', $f or die $!;
        print {$o} JSON::PP::encode_json($rec);
        close $o;
    }
    $n = $dns->count;
    chk( domain => 'd@ok.test' );
    cmp_ok( $dns->count, '>', $n, 'a cached answer older than 24 hours is asked for again' );
};

subtest 'the cache: a mailbox answer is per address' => sub {
    fresh();
    chk( mailbox => 'alice@ok.test' );
    my $n = $smtp->count;
    is( chk( mailbox => 'alice@ok.test' )->{result}, 'ok', 'the same address again' );
    is( $smtp->count, $n, '...needs no new session' );
    chk( mailbox => 'bob@ok.test' );
    cmp_ok( $smtp->count, '>', $n, 'another address at the same domain is asked' );
    chk( mailbox => 'nobody@ok.test' );
    $n = $smtp->count;
    is( chk( mailbox => 'nobody@ok.test' )->{result}, 'refused', 'a refused mailbox' );
    is( $smtp->count, $n, '...is cached too' );
    my ($m) = glob("$cache/mailbox-*.json");
    ok( $m, 'a file per address' );
    like( $m, qr/mailbox-[0-9a-f]{32}\.json\z/, '...named by a hash, not by the address' );
};

subtest 'the cap: five checks an address an hour, then no network call' => sub {
    fresh();
    my @reasons;
    for my $i ( 1 .. 5 ) {
        push @reasons, chk( domain => 'x@servfail.test' )->{reason};
    }
    is_deeply( \@reasons, [ ('servfail') x 5 ], 'five checks of one address are made' );
    my $n = $dns->count;
    my $r = chk( domain => 'x@servfail.test' );
    is( $r->{result}, 'unverified',  'the sixth is not refused' );
    is( $r->{reason}, 'rate-capped', '...it is rate-capped' );
    is( $dns->count, $n, '...and no query was made' );

    is( chk( domain => 'y@servfail.test' )->{reason}, 'servfail', 'another address has its own five' );

    # Old stamps fall away.
    my @caps = glob("$cache/cap-*.json");
    for my $f (@caps) {
        my $rec = JSON::PP::decode_json( do { local ( @ARGV, $/ ) = $f; <> } );
        next unless @{ $rec->{checks} } >= 5;
        $rec->{checks} = [ map { time() - 3700 } @{ $rec->{checks} } ];
        open my $o, '>', $f or die $!;
        print {$o} JSON::PP::encode_json($rec);
        close $o;
    }
    is( chk( domain => 'x@servfail.test' )->{reason}, 'servfail', 'stamps older than an hour are not counted' );

    fresh();
    chk( domain => 'z@ok.test' ) for 1 .. 7;
    is( chk( domain => 'z@ok.test' )->{result}, 'ok', 'a cached answer needs no network, so it is not capped' );
};

# ---------------------------------------------------------------------------
subtest 'the budget: a server that stalls holds the whole check to six seconds and a little' => sub {
    fresh();
    local $Lazysite::EmailCheck::DNS_TIMEOUT  = 2;    # the shipped values
    local $Lazysite::EmailCheck::STEP_TIMEOUT = 3;
    is( $Lazysite::EmailCheck::BUDGET, 6, 'the budget is six seconds' );
    my $t0 = Time::HiRes::time();
    my $r = chk( domain => map { "u$_\@stall.test" } 1 .. 6 );
    my $took = Time::HiRes::time() - $t0;
    cmp_ok( $took, '<', 6.6, "six addresses against a resolver that never answers: back in $took s" );
    cmp_ok( $took, '>', 3,   '...having waited on it' );
    is( $r->{result}, 'unverified', 'unverified' );
    is( $r->{reason}, 'timeout',    '...with the reason timeout' );

    # An SMTP server that greets and then says nothing: two hosts, each its own step timeout.
    my $silent = EmailCheckStandIn::start_smtp( sub { return undef } );
    local $Lazysite::EmailCheck::SMTP_PORT = $silent->port;
    fresh();
    $t0 = Time::HiRes::time();
    $r  = chk( mailbox => map { "q$_\@ok.test" } 1 .. 4 );
    $took = Time::HiRes::time() - $t0;
    cmp_ok( $took, '<', 6.6, "a mail server that stalls after its greeting: back in $took s" );
    is( $r->{result}, 'unverified', 'unverified' );
    like( $r->{reason}, qr/\A(?:timeout|temporary)\z/, '...and it is not a refusal' );
    $silent->stop;
};

# ---------------------------------------------------------------------------
subtest 'several addresses: a refusal wins, then the first unverified reason' => sub {
    fresh();
    is( chk( domain => 'a@ok.test', 'b@nosuch.test' )->{result}, 'refused', 'one refused address refuses the submission' );
    is( chk( domain => 'a@ok.test', 'b@servfail.test' )->{reason}, 'servfail', 'else an unverified one is reported' );
    my $r = chk( domain => 'a@ok.test', 'b@nomx.test' );
    is( $r->{result}, 'ok', 'all good' );
    is( chk( domain => )->{result}, 'ok', 'no address, nothing to check' );
};

subtest 'no resolver: Net::DNS cannot be loaded' => sub {
    # A child, because Net::DNS is already loaded in this process and the
    # once-per-process log is this process's too.
    my $dir    = tempdir( 'noresolver-XXXXXX', TMPDIR => 1, CLEANUP => 1 );
    my $code   = <<'PERL';
use strict; use warnings;
BEGIN { unshift @INC, sub { die "Can't locate Net/DNS.pm (stood in for)\n" if $_[1] eq 'Net/DNS.pm'; return } }
use Lazysite::EmailCheck;
my @log;
my @r = map { Lazysite::EmailCheck::check( addresses => ['a@example.org'], level => 'domain',
        cache_dir => $ARGV[0], log => sub { push @log, "$_[0]: $_[1]" } ) } 1 .. 2;
print join( ',', map { "$_->{result}/$_->{reason}" } @r ), "\n";
print scalar(@log), "\n", $log[0] // '', "\n";
PERL
    my $res = run_child( [ $^X, "-I$root/lib", '-e', $code, $dir ] );
    my ( $verdicts, $n, $line ) = split /\n/, $res->{out};
    is( $verdicts, 'unverified/no-resolver,unverified/no-resolver', 'every check is accepted unverified, reason no-resolver' );
    is( $n, 1, 'and an ERROR is logged once per process, not once per check' );
    like( $line, qr/\AERROR: .*Net::DNS.*libnet-dns-perl/, '...naming the module and the Debian package' );
};

done_testing;

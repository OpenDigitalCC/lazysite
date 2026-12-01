#!/usr/bin/perl
# SM1535 (ruling 342): A FORM CHECKS THAT AN EMAIL ADDRESS CAN BE DELIVERED TO.
#
# Lazysite::EmailCheck against a stand-in DNS server and a stand-in SMTP server on
# 127.0.0.1 (t/lib/EmailCheckStandIn.pm): the real Net::DNS runs, timeouts and all,
# and no real network is used. What it holds:
#
#   - each REFUSAL: no such domain, no mail host, a null MX, and a 550, 551 or 553
#     for the recipient;
#   - each UNVERIFIED reason: timeout, temporary, accepts-all, rate-capped, servfail
#     and no-resolver - and that none of them refuses;
#   - the session is EHLO, MAIL FROM (the site's sender), RCPT TO, a random RCPT at
#     the same domain, RSET, QUIT, and never DATA; the mail hosts are tried in
#     preference order, two at most;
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
);

my $dns  = EmailCheckStandIn::start_dns( \%zone );
my $smtp = EmailCheckStandIn::start_smtp( EmailCheckStandIn::default_rule() );

%Lazysite::EmailCheck::RESOLVER_ARGS = ( nameservers => ['127.0.0.1'], port => $dns->port );
$Lazysite::EmailCheck::SMTP_PORT     = $smtp->port;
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
    is( $r->{result}, 'ok', 'the server accepts alice and refuses a random name: the address is good' );
    my @l = $smtp->lines;
    is_deeply(
        [ map { s/\A\S+ //r } grep { !/\ACONNECT/ } @l ],
        [ 'EHLO www.example.org', 'MAIL FROM:<no-reply@example.org>', 'RCPT TO:<alice@ok.test>',
            ( grep { /RCPT TO:<lz[0-9a-f]{16}\@ok\.test>/ } map { s/\A\S+ //r } @l ), 'RSET', 'QUIT' ],
        'EHLO with the site\'s name, MAIL FROM the sender, RCPT, a random RCPT at the same domain, RSET, QUIT',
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
    is( $r->{result}, 'unverified', 'a server that accepts every address proves nothing' );
    is( $r->{reason}, 'accepts-all', '...it gives accepts-all' );
    is( scalar( grep { /RCPT TO/ } $smtp->lines ), 2, '...after asking about a random name too' );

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

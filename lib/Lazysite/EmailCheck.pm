package Lazysite::EmailCheck;

# SM1535 (ruling 342): CAN THIS ADDRESS BE DELIVERED TO?
#
# A form that sets `email_check: domain|mailbox` asks this module, once a
# submission is otherwise going to be accepted (after the honeypot, the time
# token, the rate limit and the spam checks), whether each email address in it
# is one a message could reach.
#
#   domain    the address's domain has a mail server: MX records, else A, else
#             AAAA. Refused: the domain does not exist (NXDOMAIN), publishes no
#             MX, A or AAAA, or publishes a null MX (RFC 7505).
#   mailbox   the domain check, then the domain's own mail server is asked, as an
#             ordinary MTA delivering to it would (ruling 350): SMTP on port 25
#             only (no SRV lookup, no 465 or 587: those are for authenticated
#             submission), EHLO with the site's domain, STARTTLS whenever the
#             server offers it (opportunistic: the certificate is not verified,
#             as between MTAs) and EHLO again, MAIL FROM (the address the site's
#             notify mail is sent as), ONE RCPT TO the address. A 250 is accepted
#             as verified. Then RSET and QUIT. DATA is never sent. Refused: a
#             550, 551 or 553 for the address.
#
#             NO CONNECTION IS MADE TO A NON-PUBLIC ADDRESS (loopback, private,
#             link-local, CGNAT, multicast, unspecified, documentation and every
#             other range that is not the public internet, v4 and v6, v4-mapped
#             included), checked on the address the name resolved to immediately
#             before connecting: a visitor who controls a domain's DNS must not be
#             able to aim the server at its own network. Such a host gives
#             `private-address` and the next mail host is tried.
#
# A REFUSAL IS A DEFINITE ANSWER ONLY. SERVFAIL, a timeout, a 4xx, a greylisting
# server, a resolver that is not there, a refused connection: none
# is proof either way, so the submission is accepted and stored with
# `_email_unverified` holding the reason, which the owner can read. The visitor is
# told one thing only, that the address cannot receive mail, and nothing about
# the probe.
#
# BOUNDS (the reason this is safe to run on a visitor's request):
#   - one budget for the whole call across every address (6 s): each DNS query
#     and each SMTP step has its own shorter timeout inside it, so a stalled
#     server never holds a worker past it;
#   - an answer is cached for 24 hours in the site's cache directory, a file per
#     domain and per address (the address is hashed, never written), refused and
#     accepted alike; an unverified answer is never cached;
#   - at most 5 checks per address per hour, counted in the same directory; over
#     the cap the answer is `rate-capped` and no network call is made;
#   - infrequent toward any one mail server (ruling 350): each mail host, by its
#     MX name, gets at most one SMTP session per 5 minutes and 20 a day from the
#     site, counted in the same directory; over that, `rate-capped` and no
#     connection.
#
# Net::DNS is loaded only when a check runs (a form that asks for none costs no
# module load). Without it the answer is `no-resolver`, logged once per process.
use strict;
use warnings;
use Time::HiRes ();
use JSON::PP    ();
use Digest::SHA qw(sha256_hex);
use Fcntl       qw(:flock O_RDWR O_CREAT);
use File::Path  qw(make_path);
use IO::Select  ();
use Socket      qw(inet_pton AF_INET AF_INET6);

# The tests' seams, in the manner of $Lazysite::Notify::MAIL_SENDER: package
# variables a test sets before the first check, and nothing in the product reads
# an environment variable or a conf key for them.
#   %RESOLVER_ARGS  given to Net::DNS::Resolver->new (nameservers, port)
#   $SMTP_PORT      the port a mail server is asked on
our %RESOLVER_ARGS;
our $SMTP_PORT = 25;

# The bounds, as package variables so the tests can read them and the docs name them.
our $BUDGET            = 6;           # seconds, the whole call
our $DNS_TIMEOUT       = 2;           # seconds, one query
our $CONNECT_TIMEOUT   = 3;           # seconds, one connection
our $STEP_TIMEOUT      = 3;           # seconds, one SMTP command
our $CACHE_SECONDS     = 24 * 3600;
our $CAP_PER_HOUR      = 5;
our $MAX_MX_HOSTS      = 2;
our $HOST_MIN_INTERVAL = 300;         # seconds between two sessions with one mail host
our $HOST_PER_DAY      = 20;          # sessions with one mail host in 24 hours

# THE TEST SEAM FOR THE ADDRESS GUARD, set only by t/lib/EmailCheckStandIn/Inject.pm
# (the tests' stand-in servers are on 127.0.0.1). It is a package variable nothing in
# the product sets: no config key and no environment variable a site can write reaches it.
our $ALLOW_PRIVATE = 0;

my $LOGGED_NO_RESOLVER;    # once per process

# check( %a ) -> { result => 'ok'|'refused'|'unverified', reason => STRING, address => the
# address that decided it }
#
#   addresses   the values to check (an array ref), already known to be addresses
#   level       'domain' or 'mailbox'
#   cache_dir   the site's cache directory for this; made when missing
#   helo        the name EHLO gives (the site's domain)
#   mail_from   the address MAIL FROM gives
#   log         a code ref ( $level, $message ), optional
#
# The reason of `unverified` is one of: timeout temporary private-address rate-capped
# servfail no-resolver. The reason of `refused` is for the log only: nxdomain
# no-mail-host null-mx no-such-user.
sub check {
    my (%a) = @_;
    my $log = ref $a{log} eq 'CODE' ? $a{log} : sub { };
    my $ctx = {
        deadline  => Time::HiRes::time() + $BUDGET,
        level     => ( $a{level} // '' ) eq 'mailbox' ? 'mailbox' : 'domain',
        cache_dir => $a{cache_dir},
        helo      => _helo( $a{helo} ),
        mail_from => _mail_from( $a{mail_from} ),
        log       => $log,
        stamped   => {},
        cache_ok  => 1,
    };

    my $result = { result => 'ok', reason => '' };

    # No alarm: every step below is bounded by what is left of the budget on its own
    # (a query by the resolver's per-attempt wait, a connection by its Timeout, an SMTP
    # step by select), so nothing waits past the deadline, and a signal handler in a
    # worker that has others (the pool's, the server's) is not this module's to take.
    my $done = eval { $result = _check_all( $ctx, $a{addresses} || [] ); 1 };
    if ( !$done ) {
        my $err = $@ // '';
        $err =~ s/\s+\z//;
        $log->( 'WARN', "the email-address check stopped: $err" );
        $result = { result => 'unverified', reason => 'temporary', address => '' };
    }
    return $result;
}

# Each address in turn; the first refusal ends it, else the first unverified
# reason is the one reported.
sub _check_all {
    my ( $ctx, $addresses ) = @_;
    my ( %seen, $unverified );
    for my $addr ( @{$addresses} ) {
        next unless defined $addr && !ref $addr && length $addr;
        my $key = lc $addr;
        next if $seen{$key}++;
        my $r = _check_one( $ctx, $addr );
        return $r          if $r->{result} eq 'refused';
        $unverified //= $r if $r->{result} eq 'unverified';
    }
    return $unverified if $unverified;
    return { result => 'ok', reason => '', address => '' };
}

sub _check_one {
    my ( $ctx,   $addr )   = @_;
    my ( $local, $domain ) = _split($addr);
    return _verdict( 'unverified', 'temporary', $addr ) unless defined $domain;
    return _verdict( 'unverified', 'timeout',   $addr ) if _left($ctx) <= 0;

    my $d = _domain( $ctx, $addr, $domain );
    return _verdict( $d->{result}, $d->{reason}, $addr ) unless $d->{result} eq 'ok';
    return _verdict( 'ok',         '', $addr ) unless $ctx->{level} eq 'mailbox';

    my $m = _mailbox( $ctx, $addr, $local, $domain, $d->{hosts} );
    return _verdict( $m->{result}, $m->{reason}, $addr );
}

sub _verdict { return { result => $_[0], reason => $_[1], address => $_[2] } }

# local@domain, the domain lowercased and cut of a trailing dot; the domain
# undefined when it is not one a DNS name can be made of (the type=email test has
# already been passed by the handler; this is the second look before a value goes
# into a DNS query and an SMTP command).
sub _split {
    my ($addr) = @_;
    return unless $addr =~ /\A([^\s\@<>"(),;:\\\x00-\x1f\x7f]+)\@([A-Za-z0-9.-]+)\z/;
    my ( $local, $domain ) = ( $1, lc $2 );
    $domain =~ s/\.\z//;
    return
        unless $domain =~ /\A [a-z0-9] (?: [a-z0-9-]* [a-z0-9] )? (?: \. [a-z0-9] (?: [a-z0-9-]* [a-z0-9] )? )+ \z/x
        && length $domain <= 253;
    return ( $local, $domain );
}

sub _helo {
    my ($h) = @_;
    $h = '' unless defined $h && !ref $h;
    $h =~ s/[^A-Za-z0-9.-]//g;
    return length $h ? $h : 'localhost';
}

sub _mail_from {
    my ($f) = @_;
    $f = '' unless defined $f && !ref $f;
    return $f =~ /\A[^\s<>"(),;:\\\x00-\x1f\x7f]+\@[A-Za-z0-9.-]+\z/ ? $f : '';
}

sub _left { return $_[0]{deadline} - Time::HiRes::time() }

# --- the cache and the cap -----------------------------------------------------

sub _file {
    my ( $ctx, $kind, $what ) = @_;
    return unless defined $ctx->{cache_dir} && length $ctx->{cache_dir};
    return "$ctx->{cache_dir}/$kind-" . substr( sha256_hex( lc $what ), 0, 32 ) . '.json';
}

sub _dir_ready {
    my ($ctx) = @_;
    return 0 unless $ctx->{cache_ok} && defined $ctx->{cache_dir};
    return 1 if -d $ctx->{cache_dir};
    eval { make_path( $ctx->{cache_dir}, { mode => 0770 } ); 1 };
    return 1 if -d $ctx->{cache_dir};
    $ctx->{cache_ok} = 0;
    $ctx->{log}->( 'WARN', "the email-address check cannot make its cache directory $ctx->{cache_dir} - "
            . 'answers are not cached and the per-address cap is not counted' );
    return 0;
}

# A cached answer, or undef: fresh (24 hours), well-formed, and not from the future.
sub _cache_get {
    my ( $ctx, $kind, $what ) = @_;
    my $path = _file( $ctx, $kind, $what ) or return;
    open my $fh, '<:raw', $path or return;
    my $raw = do { local $/; <$fh> };
    close $fh;
    my $rec = eval { JSON::PP::decode_json($raw) };
    return unless ref $rec eq 'HASH' && defined $rec->{t} && $rec->{t} =~ /\A\d+\z/;
    my $age = time() - $rec->{t};
    return if $age < -60 || $age >= $CACHE_SECONDS;
    return unless ( $rec->{result} // '' ) =~ /\A(?:ok|refused)\z/;
    return $rec;
}

# Atomic: a reader sees the old file or the new, never half of one.
sub _cache_put {
    my ( $ctx, $kind, $what, $rec ) = @_;
    return unless _dir_ready($ctx);
    my $path = _file( $ctx, $kind, $what ) or return;
    my $tmp  = "$path.$$.tmp";
    my $ok   = eval {
        open my $fh, '>:raw', $tmp or die "$!\n";
        print {$fh} JSON::PP::encode_json( { %{$rec}, t => time() } ) or die "$!\n";
        close $fh                                                     or die "$!\n";
        rename $tmp, $path or die "$!\n";
        1;
    };
    unlink $tmp unless $ok;
    return;
}

# THE CAP: one stamp per address per run that needs the network, kept for an hour.
# Returns 1 when the address may be checked now (and the stamp is taken), 0 when
# it has had its checks. A cache directory that cannot be written cannot count, and
# the check goes on uncounted (logged once): the order, the budget and the cache
# still bound it, and a form that could never verify a visitor is the worse fault.
sub _cap_take {
    my ( $ctx, $addr ) = @_;
    return $ctx->{stamped}{ lc $addr } if exists $ctx->{stamped}{ lc $addr };
    my $take = sub {
        return 1 unless _dir_ready($ctx);
        my $path = _file( $ctx, 'cap', $addr )           or return 1;
        sysopen( my $fh, $path, O_RDWR | O_CREAT, 0660 ) or return 1;
        flock $fh, LOCK_EX or return 1;
        my $raw    = do { local $/; <$fh> };
        my $rec    = eval { JSON::PP::decode_json( $raw // '' ) };
        my $now    = time();
        my @stamps = grep { /\A\d+\z/ && $now - $_ < 3600 && $_ <= $now + 60 }
            @{ ref $rec eq 'HASH' && ref $rec->{checks} eq 'ARRAY' ? $rec->{checks} : [] };
        return 0 if @stamps >= $CAP_PER_HOUR;
        push @stamps, $now;
        seek $fh, 0, 0;
        truncate $fh, 0;
        print {$fh} JSON::PP::encode_json( { checks => \@stamps } );
        close $fh;
        return 1;
    };
    return $ctx->{stamped}{ lc $addr } = $take->();
}

# --- the domain ---------------------------------------------------------------

sub _resolver {
    my ($ctx) = @_;
    return $ctx->{res} if $ctx->{res};
    my $res = eval {
        require Net::DNS;
        Net::DNS::Resolver->new( %RESOLVER_ARGS, defnames => 0, dnsrch => 0, retry => 1,
            persistent_udp => 0, persistent_tcp => 0 );
    };
    if ( !$res ) {
        unless ( $LOGGED_NO_RESOLVER++ ) {
            ( my $why = $@ || 'no resolver' ) =~ s/\s+\z//;
            $why =~ s/\s+at\s+\S+\s+line\s+\d+.*//s;
            $ctx->{log}->( 'ERROR', 'a form asks for an email-address check and Net::DNS cannot be '
                    . "loaded (Debian: libnet-dns-perl), so every such submission is accepted unverified: $why" );
        }
        return;
    }
    return $ctx->{res} = $res;
}

# One query, bounded by its own timeout and by what is left of the budget.
# Returns ( $packet, '' ) or ( undef, $reason ).
sub _query {
    my ( $ctx, $name, $type ) = @_;
    my $left = _left($ctx);
    return ( undef, 'timeout' ) if $left <= 0.05;
    my $res = _resolver($ctx) or return ( undef, 'no-resolver' );
    my $t   = $left < $DNS_TIMEOUT ? $left : $DNS_TIMEOUT;
    my $pkt = eval {
      # retrans is the wait for one attempt and retry is 1, so it is the wait; udp_timeout
      # alone is not (Net::DNS 1.56 still waited its default five seconds).
        $res->retrans($t);
        $res->udp_timeout($t);
        $res->tcp_timeout($t);
        $res->send( $name, $type );
    };
    return ( $pkt, '' ) if $pkt;
    my $err = $res->errorstring // '';
    return ( undef, ( $err =~ /time/i || _left($ctx) <= 0.05 ) ? 'timeout' : 'servfail' );
}

# The answer for a domain: { result => ok|refused|unverified, reason, hosts => [...] }.
sub _domain {
    my ( $ctx, $addr, $domain ) = @_;
    if ( my $c = _cache_get( $ctx, 'domain', $domain ) ) {
        return { result => $c->{result}, reason => $c->{reason} // '', hosts => $c->{hosts} || [] };
    }
    return { result => 'unverified', reason => 'rate-capped' } unless _cap_take( $ctx, $addr );

    my $r = _domain_lookup( $ctx, $domain );
    _cache_put( $ctx, 'domain', $domain,
        { result => $r->{result}, reason => $r->{reason}, hosts => $r->{hosts} || [], domain => $domain } )
        if $r->{result} eq 'ok' || $r->{result} eq 'refused';
    return $r;
}

sub _domain_lookup {
    my ( $ctx, $domain ) = @_;
    my ( $pkt, $why )    = _query( $ctx, $domain, 'MX' );
    return { result => 'unverified', reason => $why } unless $pkt;

    my $rcode = $pkt->header->rcode;
    return { result => 'refused',    reason => 'nxdomain' } if $rcode eq 'NXDOMAIN';
    return { result => 'unverified', reason => 'servfail' } unless $rcode eq 'NOERROR';

    my @mx = grep { $_->type eq 'MX' } $pkt->answer;
    if (@mx) {
        # RFC 7505: a single MX of "." with preference 0 says the domain takes no mail.
        return { result => 'refused', reason => 'null-mx' }
            if @mx == 1 && $mx[0]->preference == 0 && $mx[0]->exchange =~ /\A\.?\z/;
        my @hosts = map { my $h = lc $_->exchange; $h =~ s/\.\z//; $h }
            sort { $a->preference <=> $b->preference || lc $a->exchange cmp lc $b->exchange } @mx;
        return { result => 'ok', reason => '', hosts => \@hosts };
    }

    # No MX: the domain itself is the mail host if it has an address (RFC 5321 5.1).
    for my $type (qw(A AAAA)) {
        my ( $p, $w ) = _query( $ctx, $domain, $type );
        return { result => 'unverified', reason => $w } unless $p;
        my $rc = $p->header->rcode;
        return { result => 'refused',    reason => 'nxdomain' } if $rc eq 'NXDOMAIN';
        return { result => 'unverified', reason => 'servfail' } unless $rc eq 'NOERROR';
        return { result => 'ok',         reason => '', hosts => [$domain] }
            if grep { $_->type eq $type } $p->answer;
    }
    return { result => 'refused', reason => 'no-mail-host' };
}

# The first mail host of a domain, for `lazysite check` (which asks whether port
# 25 can be reached). Returns ( $host, '' ) or ( undef, $why ).
sub first_mx {
    my ( $domain, %a ) = @_;
    my $ctx = { deadline => Time::HiRes::time() + ( $a{budget} // 5 ), log => ( $a{log} || sub { } ) };
    my $r = _domain_lookup( $ctx, lc $domain );
    return ( $r->{hosts}[0], '' ) if $r->{result} eq 'ok' && @{ $r->{hosts} || [] };
    return ( undef, $r->{reason} || $r->{result} );
}

# --- the mailbox --------------------------------------------------------------

sub _mailbox {
    my ( $ctx, $addr, $local, $domain, $hosts ) = @_;
    if ( my $c = _cache_get( $ctx, 'mailbox', $addr ) ) {
        return { result => $c->{result}, reason => $c->{reason} // '' };
    }
    return { result => 'unverified', reason => 'rate-capped' } unless _cap_take( $ctx, $addr );

    my $last  = 'temporary';
    my $tried = 0;
    for my $host ( @{ $hosts || [] } ) {
        last if $tried++ >= $MAX_MX_HOSTS;
        return { result => 'unverified', reason => 'timeout' } if _left($ctx) <= 0.05;
        my $r = _ask_host( $ctx, $host, $addr );
        if ( $r->{done} ) {
            _cache_put( $ctx, 'mailbox', $addr, { result => $r->{result}, reason => $r->{reason} } )
                if $r->{result} eq 'ok' || $r->{result} eq 'refused';
            return { result => $r->{result}, reason => $r->{reason} };
        }
        $last = $r->{reason};
    }
    return { result => 'unverified', reason => $last };
}

# Is this a public internet address? Anything else is never connected to (ruling 350).
# Only global unicast is public: v4 outside 0/8, 10/8, 100.64/10, 127/8, 169.254/16,
# 172.16/12, 192.0.0/24, 192.0.2/24, 192.88.99/24, 192.168/16, 198.18/15,
# 198.51.100/24, 203.0.113/24 and 224/4 up (multicast, reserved, broadcast); v6 only
# inside 2000::/3 and outside the documentation prefixes, with an address that
# EMBEDS a v4 one (::ffff:a.b.c.d, 64:ff9b::/96, 2002::/16) judged by that v4 address.
# What cannot be parsed is not public.
sub public_address {
    my ($ip) = @_;
    return 0 unless defined $ip && !ref $ip;
    if ( my $b = inet_pton( AF_INET, $ip ) ) { return _public_v4( unpack 'C4', $b ) }
    my $b = inet_pton( AF_INET6, $ip ) or return 0;
    my @w = unpack 'n8',  $b;
    my @o = unpack 'C16', $b;
    # ::ffff:0:0/96 (v4-mapped) and 64:ff9b::/96 (NAT64) carry a v4 address.
    return _public_v4( @o[ 12 .. 15 ] )
        if ( !( grep { $_ } @w[ 0 .. 4 ] ) && $w[5] == 0xffff )
        || ( $w[0] == 0x64 && $w[1] == 0xff9b && !( grep { $_ } @w[ 2 .. 5 ] ) );
    # 6to4 carries one too, in its second and third words.
    return _public_v4( @o[ 2 .. 5 ] ) if $w[0] == 0x2002;
    return 0 unless ( $w[0] & 0xe000 ) == 0x2000;                    # 2000::/3 only
    return 0 if $w[0] == 0x2001 && $w[1] == 0x0db8;                  # documentation
    return 0 if $w[0] == 0x2001 && $w[1] == 0x0002 && $w[2] == 0;    # benchmarking
    return 0 if $w[0] == 0x2001 && $w[1] < 0x0200;    # 2001::/23 protocol assignments
    return 0 if $w[0] == 0x3fff && ( $w[1] & 0xf000 ) == 0;    # documentation 3fff::/20
    return 1;
}

sub _public_v4 {
    my ( $a, $b, $c ) = @_;
    return 0 if $a == 0 || $a == 10 || $a == 127 || $a >= 224;
    return 0 if $a == 100 && ( $b & 0xc0 ) == 64;              # CGNAT
    return 0 if $a == 169 && $b == 254;
    return 0 if $a == 172 && ( $b & 0xf0 ) == 16;
    return 0 if $a == 192 && $b == 168;
    return 0 if $a == 192 && $b == 0  && ( $c == 0 || $c == 2 );
    return 0 if $a == 192 && $b == 88 && $c == 99;
    return 0 if $a == 198 && ( $b & 0xfe ) == 18;
    return 0 if $a == 198 && $b == 51 && $c == 100;
    return 0 if $a == 203 && $b == 0  && $c == 113;
    return 1;
}

# THE PER-HOST BOUND: one SMTP session per five minutes and twenty a day to any one mail
# host (by its MX name), counted per site in the cache directory. Takes the stamp when
# it allows. A cache directory that cannot be written cannot count, and the check goes
# on uncounted (logged once, as the per-address cap does).
sub _host_take {
    my ( $ctx, $host ) = @_;
    return 1 unless _dir_ready($ctx);
    my $path = _file( $ctx, 'host', $host )          or return 1;
    sysopen( my $fh, $path, O_RDWR | O_CREAT, 0660 ) or return 1;
    flock $fh, LOCK_EX or return 1;
    my $raw    = do { local $/; <$fh> };
    my $rec    = eval { JSON::PP::decode_json( $raw // '' ) };
    my $now    = time();
    my @stamps = grep { /\A\d+\z/ && $now - $_ < 86400 && $_ <= $now + 60 }
        @{ ref $rec eq 'HASH' && ref $rec->{sessions} eq 'ARRAY' ? $rec->{sessions} : [] };
    return 0 if @stamps >= $HOST_PER_DAY;
    return 0 if $HOST_MIN_INTERVAL > 0 && grep { $now - $_ < $HOST_MIN_INTERVAL } @stamps;
    push @stamps, $now;
    seek $fh, 0, 0;
    truncate $fh, 0;
    print {$fh} JSON::PP::encode_json( { sessions => \@stamps, host => $host } );
    close $fh;
    return 1;
}

# One mail host. { done => 1, result, reason } when it gave an answer about the
# recipient, { done => 0, reason } when it could not be asked (so the next host is).
sub _ask_host {
    my ( $ctx, $host, $addr ) = @_;
    my @addrs;
    my $why = 'temporary';
    if ( $host =~ /\A[0-9.]+\z/ || $host =~ /:/ ) { @addrs = ($host) }
    else {
        for my $type (qw(A AAAA)) {
            my ( $p, $w ) = _query( $ctx, $host, $type );
            if ( !$p ) { $why = $w; next }
            push @addrs, map { $_->address } grep { $_->type eq $type } $p->answer;
        }
    }
    return { done => 0, reason => $why } unless @addrs;

    # THE GUARD, on the address about to be connected to and not on the name.
    my ($ip) = $ALLOW_PRIVATE ? @addrs : grep { public_address($_) } @addrs;
    return { done => 0, reason => 'private-address' } unless defined $ip;

    return { done => 0, reason => 'rate-capped' } unless _host_take( $ctx, $host );

    my $left = _left($ctx);
    return { done => 0, reason => 'timeout' } if $left <= 0.05;
    require IO::Socket::IP;
    my $sock = IO::Socket::IP->new(
        PeerHost => $ip,
        PeerPort => $SMTP_PORT,
        Timeout  => ( $left < $CONNECT_TIMEOUT ? $left : $CONNECT_TIMEOUT ),
    );
    return { done => 0, reason => ( _left($ctx) <= 0.05 ? 'timeout' : 'temporary' ) } unless $sock;

    my $s   = { sock => $sock, buf => '', ctx => $ctx, host => $host };
    my $out = eval { _dialogue( $s, $addr ) };
    my $err = $@;
    # Close politely when there is time; never wait on it.
    if ( $s->{open} && !$err ) {
        eval { _say( $s, 'RSET' ); _hear( $s, 1 ); _say( $s, 'QUIT' ); _hear( $s, 1 ); };
    }
    eval { $s->{sock}->close( SSL_no_shutdown => 1 ) } if $s->{tls};
    close $s->{sock} unless $s->{tls};
    unless ($out) {
        my $reason = $err =~ /timed out/ ? 'timeout' : 'temporary';
        # Past the recipient's answer the host HAS answered: another is not asked.
        return { done => $s->{answered} ? 1 : 0, result => 'unverified', reason => $reason };
    }
    return $out;
}

sub _dialogue {
    my ( $s, $addr ) = @_;
    my $ctx = $s->{ctx};

    my ($code) = _hear($s);
    return { done => 0, reason => 'temporary' } unless defined $code && $code == 220;
    _say( $s, "EHLO $ctx->{helo}" );
    ( $code, my $caps ) = _hear($s);
    return { done => 0, reason => 'temporary' } unless defined $code && $code == 250;

    # Opportunistic TLS, as between MTAs: whenever it is offered, with no check of the
    # certificate (a self-signed or mismatched one is the ordinary case), then EHLO again.
    if ( $caps =~ /^250[- ]STARTTLS\b/mi && eval { require IO::Socket::SSL; 1 } ) {
        _say( $s, 'STARTTLS' );
        ($code) = _hear($s);
        if ( defined $code && $code == 220 ) {
            my $left = _left($ctx);
            die "timed out\n" if $left <= 0.05;
            my $ok = IO::Socket::SSL->start_SSL(
                $s->{sock},
                SSL_verify_mode => IO::Socket::SSL::SSL_VERIFY_NONE(),
                SSL_hostname    => $s->{host},
                Timeout         => ( $left < $STEP_TIMEOUT ? $left : $STEP_TIMEOUT ),
            );
            die "tls failed\n" unless $ok;
            $s->{tls} = 1;
            $s->{buf} = '';
            $s->{sock}->blocking(0);
            _say( $s, "EHLO $ctx->{helo}" );
            ($code) = _hear($s);
            return { done => 0, reason => 'temporary' } unless defined $code && $code == 250;
        }
    }
    $s->{open} = 1;
    _say( $s, 'MAIL FROM:<' . $ctx->{mail_from} . '>' );
    ($code) = _hear($s);
    return { done => 1, result => 'unverified', reason => 'temporary' } unless defined $code && $code == 250;

# ONE recipient, and its answer is the answer: a 250 is accepted as verified (ruling 350).
    _say( $s, "RCPT TO:<$addr>" );
    ($code) = _hear($s);
    $s->{answered} = 1;
    return { done => 1, result => 'unverified', reason => 'temporary' } unless defined $code;
    return { done => 1, result => 'refused', reason => 'no-such-user' } if $code == 550 || $code == 551 || $code == 553;
    return { done => 1, result => 'ok',         reason => '' } if $code == 250;
    return { done => 1, result => 'unverified', reason => 'temporary' };
}

sub _say {
    my ( $s, $line ) = @_;
    my $data = "$line\r\n";
    my $off  = 0;
    while ( $off < length $data ) {
        my $left = _left( $s->{ctx} );
        die "timed out\n" if $left <= 0;
        my $sel = IO::Select->new( $s->{sock} );
        die "timed out\n" unless $sel->can_write( $left < $STEP_TIMEOUT ? $left : $STEP_TIMEOUT );
        my $n = syswrite( $s->{sock}, $data, length($data) - $off, $off );
        if ( !defined $n ) {
            next if $!{EAGAIN} || $!{EWOULDBLOCK} || $!{EINTR};
            die "write failed\n";
        }
        $off += $n;
    }
    return;
}

# The reply of one SMTP exchange: ( code, all its lines ), a multi-line reply read to its
# last line, bounded by the step timeout and by what is left of the budget. $short asks
# for at most a second, for the goodbye.
sub _hear {
    my ( $s, $short ) = @_;
    my $ctx  = $s->{ctx};
    my $step = $short ? 1 : $STEP_TIMEOUT;
    my $stop = Time::HiRes::time() + $step;
    $stop = $ctx->{deadline} if $ctx->{deadline} < $stop;
    my $sel = IO::Select->new( $s->{sock} );
    my $all = '';
    while (1) {
        while ( $s->{buf} =~ s/\A([^\n]*)\n// ) {
            my $l = $1;
            $l =~ s/\r\z//;
            $all .= "$l\n";
            return ( $1 + 0, $all ) if $l =~ /\A(\d{3})(?: |\z)/;
            # a continuation line (nnn-text) is read past
        }
        my $left = $stop - Time::HiRes::time();
        die "timed out\n" if $left <= 0;
        # Bytes TLS has already taken off the wire are not visible to select.
        unless ( $s->{tls} && $s->{sock}->pending ) {
            die "timed out\n" unless $sel->can_read($left);
        }
        my $n = sysread( $s->{sock}, my $chunk, 4096 );
        if ( !defined $n ) {
            next if $!{EAGAIN} || $!{EWOULDBLOCK} || $!{EINTR};
            die "closed\n";
        }
        die "closed\n" unless $n;
        $s->{buf} .= $chunk;
        die "reply too long\n" if length $s->{buf} > 65536;
    }
}

1;

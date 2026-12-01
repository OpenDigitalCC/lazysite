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
#   mailbox   the domain check, then the domain's own mail server is asked over
#             plain SMTP on port 25: EHLO, MAIL FROM (the address the site's
#             notify mail is sent as), RCPT TO the address. On 250 a second RCPT
#             to a random local part at the same domain is asked, and a 250 for
#             that means the server accepts everything (`accepts-all`: nothing
#             was learned). Then RSET and QUIT. DATA is never sent. Refused: a
#             550, 551 or 553 for the address.
#
# A REFUSAL IS A DEFINITE ANSWER ONLY. SERVFAIL, a timeout, a 4xx, a greylisting
# server, a catch-all, a resolver that is not there, a refused connection: none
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
#     the cap the answer is `rate-capped` and no network call is made.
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

# The tests' seams, in the manner of $Lazysite::Notify::MAIL_SENDER: package
# variables a test sets before the first check, and nothing in the product reads
# an environment variable or a conf key for them.
#   %RESOLVER_ARGS  given to Net::DNS::Resolver->new (nameservers, port)
#   $SMTP_PORT      the port a mail server is asked on
our %RESOLVER_ARGS;
our $SMTP_PORT = 25;

# The bounds, as package variables so the tests can read them and the docs name them.
our $BUDGET          = 6;           # seconds, the whole call
our $DNS_TIMEOUT     = 2;           # seconds, one query
our $CONNECT_TIMEOUT = 3;           # seconds, one connection
our $STEP_TIMEOUT    = 3;           # seconds, one SMTP command
our $CACHE_SECONDS   = 24 * 3600;
our $CAP_PER_HOUR    = 5;
our $MAX_MX_HOSTS    = 2;

my $LOGGED_NO_RESOLVER;             # once per process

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
# The reason of `unverified` is one of: timeout temporary accepts-all rate-capped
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
        my $r = _ask_host( $ctx, $host, $addr, $domain );
        if ( $r->{done} ) {
            _cache_put( $ctx, 'mailbox', $addr, { result => $r->{result}, reason => $r->{reason} } )
                if $r->{result} eq 'ok' || $r->{result} eq 'refused';
            return { result => $r->{result}, reason => $r->{reason} };
        }
        $last = $r->{reason};
    }
    return { result => 'unverified', reason => $last };
}

# One mail host. { done => 1, result, reason } when it gave an answer about the
# recipient, { done => 0, reason } when it could not be asked (so the next host is).
sub _ask_host {
    my ( $ctx, $host, $addr, $domain ) = @_;
    my $ip = $host;
    unless ( $host =~ /\A[0-9.]+\z/ || $host =~ /:/ ) {
        $ip = undef;
        my $why = 'temporary';
        for my $type (qw(A AAAA)) {
            my ( $p, $w ) = _query( $ctx, $host, $type );
            if ( !$p ) { $why = $w; last }
            my ($rr) = grep { $_->type eq $type } $p->answer;
            if ($rr) { $ip = $rr->address; last }
        }
        return { done => 0, reason => $why } unless defined $ip;
    }

    my $left = _left($ctx);
    return { done => 0, reason => 'timeout' } if $left <= 0.05;
    require IO::Socket::IP;
    my $sock = IO::Socket::IP->new(
        PeerHost => $ip,
        PeerPort => $SMTP_PORT,
        Timeout  => ( $left < $CONNECT_TIMEOUT ? $left : $CONNECT_TIMEOUT ),
    );
    return { done => 0, reason => ( _left($ctx) <= 0.05 ? 'timeout' : 'temporary' ) } unless $sock;

    my $s   = { sock => $sock, buf => '', ctx => $ctx };
    my $out = eval { _dialogue( $s, $addr, $domain ) };
    my $err = $@;
    # Close politely when there is time; never wait on it.
    if ( $s->{open} && !$err ) {
        eval { _say( $s, 'RSET' ); _hear( $s, 1 ); _say( $s, 'QUIT' ); _hear( $s, 1 ); };
    }
    close $sock;
    unless ($out) {
        my $reason = $err =~ /timed out/ ? 'timeout' : 'temporary';
        # Past the recipient's answer the host HAS answered: another is not asked.
        return { done => $s->{answered} ? 1 : 0, result => 'unverified', reason => $reason };
    }
    return $out;
}

sub _dialogue {
    my ( $s, $addr, $domain ) = @_;
    my $ctx = $s->{ctx};

    my ($code) = _hear($s);
    return { done => 0, reason => 'temporary' } unless defined $code && $code == 220;
    _say( $s, "EHLO $ctx->{helo}" );
    ($code) = _hear($s);
    return { done => 0, reason => 'temporary' } unless defined $code && $code == 250;
    $s->{open} = 1;
    _say( $s, 'MAIL FROM:<' . $ctx->{mail_from} . '>' );
    ($code) = _hear($s);
    return { done => 1, result => 'unverified', reason => 'temporary' } unless defined $code && $code == 250;

    _say( $s, "RCPT TO:<$addr>" );
    ($code) = _hear($s);
    $s->{answered} = 1;
    return { done => 1, result => 'unverified', reason => 'temporary' } unless defined $code;
    return { done => 1, result => 'refused', reason => 'no-such-user' } if $code == 550 || $code == 551 || $code == 553;
    return { done => 1, result => 'unverified', reason => 'temporary' } unless $code == 250;

    # A server that says yes to anything has told us nothing about this address.
    my $probe = 'lz' . join( '', map { sprintf '%02x', int rand 256 } 1 .. 8 ) . "\@$domain";
    _say( $s, "RCPT TO:<$probe>" );
    ($code) = _hear($s);
    return { done => 1, result => 'unverified', reason => 'accepts-all' } if defined $code && $code == 250;
    return { done => 1, result => 'ok', reason => '' };
}

sub _say {
    my ( $s, $line ) = @_;
    my $data = "$line\r\n";
    my $left = _left( $s->{ctx} );
    die "timed out\n" if $left <= 0;
    my $sel = IO::Select->new( $s->{sock} );
    die "timed out\n" unless $sel->can_write( $left < $STEP_TIMEOUT ? $left : $STEP_TIMEOUT );
    my $n = syswrite( $s->{sock}, $data );
    die "write failed\n" unless defined $n && $n == length $data;
    return;
}

# The reply code of one SMTP reply (a multi-line reply is read to its last line),
# bounded by the step timeout and by what is left of the budget. $short asks for
# at most a second, for the goodbye.
sub _hear {
    my ( $s, $short ) = @_;
    my $ctx  = $s->{ctx};
    my $step = $short ? 1 : $STEP_TIMEOUT;
    my $stop = Time::HiRes::time() + $step;
    $stop = $ctx->{deadline} if $ctx->{deadline} < $stop;
    my $sel = IO::Select->new( $s->{sock} );
    while (1) {
        while ( $s->{buf} =~ s/\A([^\n]*)\n// ) {
            my $l = $1;
            $l =~ s/\r\z//;
            return $1 + 0 if $l =~ /\A(\d{3})(?: |\z)/;
            # a continuation line (nnn-text) is read past
        }
        my $left = $stop - Time::HiRes::time();
        die "timed out\n" if $left <= 0;
        die "timed out\n" unless $sel->can_read($left);
        my $n = sysread( $s->{sock}, my $chunk, 4096 );
        die "closed\n" unless $n;
        $s->{buf} .= $chunk;
        die "reply too long\n" if length $s->{buf} > 65536;
    }
}

1;

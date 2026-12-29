package Lazysite::PublicCalls;

# SM1662 step 2 (C4): THE COUNT OF A PUBLIC CALLER'S CALLS, AND THE LIMIT ON THEM.
#
# A caller with no account may call a tool an extension declares public, when the
# site has switched `mcp_public` on. Nothing about that caller is known but the
# address it came from, so what bounds it is a count: the calls of the last hour
# for the address and for the site, by class. A read is a call that does not
# mutate; a write is one that does, a sensitive write included. The limits are the
# operator's (lazysite.conf), whole numbers from 1 to 100000, and a value that is
# none of that takes the default, never "no limit".
#
#   mcp_public_write_per_address_hour   10
#   mcp_public_write_per_hour           200
#   mcp_public_read_per_address_hour    120
#   mcp_public_read_per_hour            2000
#
# THE DECISION is Lazysite::Egress::within_caps, which words the refusal and
# names the setting to raise. THE COUNTING is here, because only this module
# knows where its records are (that module's own contract).
#
# THE RECORD is a file of the engine's own, lazysite/logs/public-calls.tsv, one
# line to a call: `C <tab> epoch <tab> class <tab> address`. The count and the
# write are done under one lock, a sidecar that never moves (Util::store_lock), so
# two calls at one moment cannot both pass at the limit. A call that passes is
# recorded at once; a call that is refused is not, so a flood past the limit grows
# nothing but at most one mark (`R`) for each address, class and hour - the mark
# is what lets the refusal reach the audit log once, not once a request, and the
# marks are held to MAX_MARKS an hour so an address-spraying flood cannot grow the
# file either. A line more than an hour old is dropped whenever the file is
# written, so the file holds at most the hour's passed calls.
#
# AN ADDRESS is the plain address the audit log stores, and an IPv6 address is
# counted by its /64, so a visitor with a whole /64 is one visitor.
#
# FAILS CLOSED. A counter that cannot be opened, locked, read, or that holds a line
# that is not a record, is a count that cannot be taken: `used` is undef and
# within_caps refuses, saying so. An absent file is a site with no calls yet.
use strict;
use warnings;
use Fcntl            qw(:flock O_RDWR O_CREAT);
use Socket           qw(AF_INET AF_INET6 inet_pton inet_ntop);
use Lazysite::Util   ();
use Lazysite::Egress ();

our $VERSION = '1';

my %DEFAULT = (
    write => { address => 10,  site => 200 },
    read  => { address => 120, site => 2000 },
);
my %SETTING = (
    write => { address => 'mcp_public_write_per_address_hour', site => 'mcp_public_write_per_hour' },
    read => { address => 'mcp_public_read_per_address_hour', site => 'mcp_public_read_per_hour' },
);
my $MAX_MARKS = 500;

# The counter file is read whole, so it is held to a size: at the largest
# settings (100000 writes and 100000 reads an hour) a line is under 40 bytes, so
# 16 MiB is more than the file can honestly be, and a file past it refuses.
my $MAX_BYTES = 16 * 1024 * 1024;

# The lock is waited for this many seconds; a call that cannot have it is told
# to try again (retryable), not made to hang.
my $LOCK_WAIT = 10;

# A line the counter's own trouble writes to the log is written once an hour,
# not once a call: `warn_hourly` keeps a small sidecar, one line to a kind and
# hour. It is best effort and unlocked; a doubled line is the worst it does.
sub warn_hourly {
    my ( $dir, $kind, $message, $now ) = @_;
    return 0 unless once_an_hour( $dir, $kind, $now );
    Lazysite::Util::log_event( 'WARN', 'public-calls', $message );
    return 1;
}

# True the first time a kind is asked in an hour, false after: the caller says
# the thing once (a log line, an audit line).
sub once_an_hour {
    my ( $dir, $kind, $now ) = @_;
    $now //= time;
    my $hour = int( $now / 3600 );
    my $file = "$dir/logs/public-calls-logged.tsv";
    my @keep;
    my $seen = 0;
    if ( -e $file ) {
        open my $fh, '<', $file or do {
            Lazysite::Util::cannot_read( 'the public call log marks', $file );
            return 1;
        };
        while ( my $l = <$fh> ) {
            chomp $l;
            next unless $l =~ /\A(\d{1,12})\t([a-z-]{1,40})\z/ && $1 == $hour;
            push @keep, $l;
            $seen = 1 if $2 eq $kind;
        }
        close $fh;
    }
    return 0 if $seen;
    push @keep, "$hour\t$kind";
    if ( -d "$dir/logs" || mkdir "$dir/logs" ) {
        my $_umask = Lazysite::Util::store_umask();
        if ( open my $w, '>', $file ) {
            print {$w} map { "$_\n" } @keep;
            close $w;
        }
    }
    return 1;
}

sub counter_path {
    my ($lazysite_dir) = @_;
    return "$lazysite_dir/logs/public-calls.tsv";
}

# lazysite.conf as text. A site with none has the defaults; one that exists and
# will not open is said, in the one way a store reader says it.
sub _conf_text {
    my ($lazysite_dir) = @_;
    return '' unless defined $lazysite_dir && length $lazysite_dir;
    my $path = "$lazysite_dir/lazysite.conf";
    open my $fh, '<', $path or do {
        Lazysite::Util::cannot_read( 'lazysite.conf', $path );
        return '';
    };
    local $/;
    my $text = <$fh> // '';
    close $fh;
    return $text;
}

# The four limits, from lazysite.conf: { write => { address, site }, read => { ... } }.
sub limits {
    my ( $lazysite_dir, $now ) = @_;
    my $text = _conf_text($lazysite_dir);
    my %out;
    for my $class ( sort keys %SETTING ) {
        for my $axis ( sort keys %{ $SETTING{$class} } ) {
            my $key = $SETTING{$class}{$axis};
            my $v   = Lazysite::Util::conf_text_value( $text, $key );
            if ( defined $v && $v =~ /\A[1-9][0-9]{0,5}\z/ && $v <= 100_000 ) {
                $out{$class}{$axis} = 0 + $v;
                next;
            }
            warn_hourly( $lazysite_dir, "setting-$class-$axis",
                "$key is not a whole number from 1 to 100000, so the default $DEFAULT{$class}{$axis} is used", $now )
                if defined $v && length $v;
            $out{$class}{$axis} = $DEFAULT{$class}{$axis};
        }
    }
    return \%out;
}

# The key an address is counted under: IPv4 as it is, IPv6 by its /64, an
# IPv4-mapped address as its IPv4 address, anything else as printable ASCII of
# bounded length, and no address as one bucket of its own.
sub address_key {
    my ($ip) = @_;
    $ip = '' unless defined $ip;
    $ip =~ s/\A\s+|\s+\z//g;
    return 'unknown' unless length $ip;
    if ( $ip =~ /:/ ) {
        my $bin = inet_pton( AF_INET6, $ip );
        if ( defined $bin && length $bin == 16 ) {
            return inet_ntop( AF_INET, substr( $bin, 12, 4 ) )
                if substr( $bin, 0, 12 ) eq ( "\0" x 10 ) . "\xff\xff";
            return 'v6:' . unpack( 'H16', substr( $bin, 0, 8 ) ) . '/64';
        }
    }
    elsif ( $ip =~ /\A\d{1,3}(?:\.\d{1,3}){3}\z/ ) {
        my $bin = inet_pton( AF_INET, $ip );
        return inet_ntop( AF_INET, $bin ) if defined $bin;
    }
    ( my $raw = $ip ) =~ s/[^\x21-\x7e]//g;
    $raw = substr( $raw, 0, 48 );
    return length $raw ? "raw:$raw" : 'unknown';
}

# charge( lazysite_dir, ip, class, [now], [limits] )
#   -> { ok, why, retry_after, first_refusal }
#
# Counts, decides and records in one hold of the lock. `first_refusal` is true
# for a refusal by a limit that is the first of its address, class and hour: the
# one the caller writes to the audit log.
sub charge {
    my (%a)   = @_;
    my $dir   = $a{lazysite_dir};
    my $class = $a{class} // '';
    my $now   = $a{now}   // time;
    my $key   = address_key( $a{ip} );
    my $lim   = $a{limits} // limits( $dir, $now );
    my $set   = $SETTING{$class};

    # Which counts could not be taken: the refusal within_caps words.
    my $busy;
    my $cannot = sub {
        my ($why) = @_;
        warn_hourly( $dir, 'counter', "the call counter cannot be used: $why", $now );
        my ( $ok, $words ) = Lazysite::Egress::within_caps(
            what => 'public caller',
            axes => [ { name => 'per-address', limit => 1, used => undef, window => 'hour' } ],
        );
        return { ok => $ok, why => $words, retry_after => 60, first_refusal => 0, cannot_tell => 1, busy => $busy };
    };
    return $cannot->('the class is neither read nor write') unless $set && ref $lim eq 'HASH' && ref $lim->{$class} eq 'HASH';

    my $file = counter_path($dir);
    ( my $logs = $file ) =~ s{/[^/]+\z}{};
    unless ( -d $logs || mkdir $logs ) {
        return $cannot->("lazysite/logs cannot be made: $!");
    }
    my $lock = Lazysite::Util::store_lock( $file, $a{lock_wait} // $LOCK_WAIT );
    unless ($lock) {
        $busy = $!{ETIMEDOUT} ? 1 : 0;
        return $cannot->( $busy ? 'its lock is held too long' : "its lock cannot be taken: $!" );
    }

    my $_umask = Lazysite::Util::store_umask();
    my $fh;
    unless ( sysopen $fh, $file, O_RDWR | O_CREAT, 0660 ) {
        Lazysite::Util::cannot_read( 'the public call counter', $file )
            if once_an_hour( $dir, 'counter-open', $now );
        return $cannot->("$file will not open: $!");
    }

    my $hour = int( $now / 3600 );
    my ( @keep, $dropped, $marks, $here_marked );
    my ( %used, %oldest );
    my $n    = 0;
    my $size = ( -s $fh ) || 0;
    if ( $size > $MAX_BYTES ) {
        close $fh;
        return $cannot->("the counter is $size bytes, past the $MAX_BYTES it may be");
    }
    my ( $buf, $got ) = ( '', 0 );
    while (1) {
        my $r = sysread $fh, $buf, 65536, length $buf;
        unless ( defined $r ) {
            close $fh;
            return $cannot->("the counter cannot be read: $!");
        }
        last unless $r;
        $got += $r;
        if ( $got > $MAX_BYTES ) {
            close $fh;
            return $cannot->("the counter is past the $MAX_BYTES it may be");
        }
    }

    # A last line with no newline is a write that was cut short: it is dropped,
    # and the file is written whole again below.
    if ( length $buf && substr( $buf, -1 ) ne "\n" ) {
        $buf =~ s/[^\n]*\z//;
        $dropped = 1;
    }
    for my $line ( split /\n/, $buf ) {
        $n++;
        my ( $kind, $t, $c, $k ) = split /\t/, $line, 5;
        unless ( defined $k && $line =~ /\A[CR]\t\d{1,12}\t(?:read|write)\t[\x21-\x7e]{1,64}\z/ ) {
            close $fh;
            Lazysite::Util::store_fault( category => 'public-calls', store => 'lazysite/logs/public-calls.tsv',
                fault  => "holds a line that is not a record (line $n)",
                doing  => 'count the public calls of the last hour',
                effect => 'Every public call is refused until it is repaired.' )
                if once_an_hour( $dir, 'counter-line', $now );
            return $cannot->("line $n is not a record");
        }
        if ( $kind eq 'C' ) {
            if ( $t <= $now - 3600 ) { $dropped = 1; next }
            push @keep, $line;
            $used{$c}{site}++;
            $oldest{$c}{site} = $t if !defined $oldest{$c}{site} || $t < $oldest{$c}{site};
            if ( $k eq $key ) {
                $used{$c}{address}++;
                $oldest{$c}{address} = $t if !defined $oldest{$c}{address} || $t < $oldest{$c}{address};
            }
        }
        else {
            if ( $t < $hour ) { $dropped = 1; next }
            push @keep, $line;
            $marks++;
            $here_marked = 1 if $t == $hour && $c eq $class && $k eq $key;
        }
    }

    my ( $ok, $why ) = Lazysite::Egress::within_caps(
        what => 'public caller',
        axes => [
            { name => "per-address $class", limit => $lim->{$class}{address}, used => $used{$class}{address} // 0,
                window => 'hour', setting => $set->{address} },
            { name => "per-site $class", limit => $lim->{$class}{site}, used => $used{$class}{site} // 0,
                window => 'hour', setting => $set->{site} },
        ],
    );

    my %r = ( ok => $ok ? 1 : 0, why => $why, retry_after => 0, first_refusal => 0 );
    my $add;
    if ($ok) {
        $add = join "\t", 'C', $now, $class, $key;
    }
    else {
        my $axis = ( $used{$class}{address} // 0 ) >= $lim->{$class}{address} ? 'address' : 'site';
        $r{axis} = $axis;
        my $from = $oldest{$class}{$axis} // $now;
        my $wait = $from + 3600 - $now;
        $r{retry_after} = $wait < 1 ? 1 : $wait;
        if ( !$here_marked && ( $marks // 0 ) < $MAX_MARKS ) {
            $add = join "\t", 'R', $hour, $class, $key;
            $r{first_refusal} = 1;
        }
    }

    if ($dropped) {
        my $tmp = "$file.$$.tmp";
        my $w;
        unless ( sysopen $w, $tmp, O_RDWR | O_CREAT | Fcntl::O_EXCL(), 0660 ) {
            close $fh;
            return $cannot->("the counter cannot be rewritten: $!");
        }
        my $wrote = print {$w} map { "$_\n" } @keep, ( defined $add ? ($add) : () );
        $wrote = close($w) && $wrote;
        unless ( $wrote && rename $tmp, $file ) {
            unlink $tmp;
            close $fh;
            return $cannot->("the counter cannot be rewritten: $!");
        }
    }
    elsif ( defined $add ) {
        seek $fh, 0, 2;
        my $wrote = print {$fh} "$add\n";
        $wrote = $fh->flush && $wrote;
        unless ($wrote) {
            close $fh;
            return $cannot->("the counter cannot be written: $!");
        }
    }
    close $fh;
    return \%r;
}

1;

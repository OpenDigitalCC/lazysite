package Lazysite::Odoo::ReadCache::Sweep;

# SM1513 (plan section 4.9; ruling 373 item 9): THE HOURLY SWEEP OF THE READ CACHE, off the request path.
#
# It is the basket prune's shape (Lazysite::Odoo::Basket::Prune, itself the plan prune n987 copied), because that shape
# was measured to have the properties wanted:
#   - a stamp file (readcache/sweep.stamp) decides: one stat. A stamp newer than $EVERY seconds means nothing is due.
#   - only the process that wins an exclusive NON-BLOCKING flock on the stamp sweeps; a busy lock means another is
#     sweeping (skip, never wait).
#   - the stamp's mtime is set BEFORE the pass, so a pass that crashes or is killed is not tried again on every request.
#   - one pass removes at most $MAX entries (500), so a backlog clears over the next passes, an hour apart, never as one
#     long pause.
#   - it never dies into the caller: the pass is in an eval and one line is logged on error. A file that cannot be read
#     is left alone and counted, never removed.
# The claim is cheap and is made in the request; the pass runs in a detached process (a double fork) started by
# lazysite-odoo.pl, so no warm-fork parent and no CGI waits for it; its log is lazysite/logs/odoo-readcache-sweep.log.
#
# WHAT IT REMOVES, in this order within one pass and the one bound:
#   expired    an entry past the lifetime of its classes (or whose class is now off)
#   purged     an entry filled under an older generation than the class has now
#   temp       a .tmp file an interrupted write left, older than an hour
#   locks      a refill lock file nobody holds and nobody has used for an hour
#   oldest     entries, oldest first, until the cache is within readcache_max_mb and readcache_max_entries
# It then writes the exact count of what is held, which the fills keep approximately in between.
use strict;
use warnings;
use Fcntl                            qw(:flock O_RDWR O_CREAT);
use JSON::PP                         ();
use Lazysite::Util                   qw(log_event);
use Lazysite::Odoo::ReadCache::Class ();
use Lazysite::Odoo::ReadCache::Store ();

our $EVERY     = 3600;
our $MAX       = 500;
our $TEMP_KEEP = 3600;
our $LOCK_KEEP = 3600;

my $S = 'Lazysite::Odoo::ReadCache::Store';
my $J = JSON::PP->new->utf8;

sub stamp { my ($lz) = @_; return $S->can('root')->($lz) . '/sweep.stamp' }

# claim( $lz [, now => N] ) -> the locked stamp handle, or () when nothing is due, the lock is busy or the claim
# failed (logged, never dies). The lock is held while the handle is open, in whichever process holds it.
sub claim {
    my ( $lz, %o ) = @_;
    my $now = $o{now} // time;
    my $fh;
    eval {
        my $stamp = stamp($lz);
        return unless -d $S->can('root')->($lz);
        my @st = stat $stamp;
        return if @st && $st[9] > $now - $EVERY;      # the cheap decision: one stat
        sysopen my $h, $stamp, O_RDWR | O_CREAT, 0600 or die "cannot open $stamp: $!\n";
        return unless flock $h, LOCK_EX | LOCK_NB;    # another process is sweeping
        @st = stat $h;
        return if $st[9] > $now - $EVERY && $st[7] > 0;
        truncate $h, 0;
        syswrite $h, "$now\n" or die "cannot write $stamp: $!\n";  # stamp BEFORE the pass
        $fh = $h;
    };
    if ( my $e = $@ ) {
        $e =~ s/\s+\z//;
        log_event( 'ERROR', 'odoo-readcache', 'the read cache sweep failed', error => "$e" );
        return;
    }
    return $fh;
}

# run( $lz, $fh [, now, max, settings] ) -> \%counts, or undef on failure (logged, never dies).
# $ENV{LAZYSITE_ODOO_PRUNE_TEST_DELAY}, seconds up to 30, is the prunes' test double (a sleep, not load).
sub run {
    my ( $lz, $fh, %o ) = @_;
    my $now = $o{now}      // time;
    my $max = $o{max}      // $MAX;
    my $set = $o{settings} // Lazysite::Odoo::ReadCache::Class::settings_from_file($lz);
    my %n  = map { $_ => 0 } qw(scanned expired purged temp locks oldest corrupt removed);
    my $ok = eval {
        my $delay = $ENV{LAZYSITE_ODOO_PRUNE_TEST_DELAY};
        if ( defined $delay && $delay =~ /\A\d{1,2}(?:\.\d+)?\z/ && $delay <= 30 ) {
            require Time::HiRes;
            Time::HiRes::sleep($delay);
        }
        my $shards = $S->can('shards')->($lz);
        die "the read cache directory cannot be listed\n" unless $shards;
        my %gen = map { $_ => scalar $S->can('gen')->( $lz, $_ ) } qw(product price stock);
        my @keep;    # [ mtime, key, size ] of what stays
        my ( $held, $bytes ) = ( 0, 0 );
        for my $sh (@$shards) {
            my $names = $S->can('names')->( $lz, $sh ) or next;
            my $dir   = $S->can('root')->($lz) . "/$sh";
            my %has   = map { /\A([0-9a-f]{64})\.json\z/ ? ( $1 => 1 ) : () } @$names;
            for my $f (@$names) {
                if ( $f =~ /\A([0-9a-f]{64})\.json\z/ ) {
                    my $key = $1;
                    $n{scanned}++;
                    my @st = stat "$dir/$f" or next;
                    my ( $e, $est ) = $S->can('get')->( $lz, $key );
                    if ( !$e ) { $n{corrupt}++ if $est eq 'unreadable' || $est eq 'shape' || $est eq 'foreign'; $held++; $bytes += $st[7]; next }
                    my $why = _why( $e, $set, \%gen, $now );
                    if ( length $why && $n{removed} < $max && $S->can('drop')->( $lz, $key ) ) { $n{$why}++; $n{removed}++; next }
                    $held++;
                    $bytes += $st[7];
                    push @keep, [ $st[9], $key, $st[7] ];
                }
                elsif ( $f =~ /\A[0-9a-f]{64}\.json\.tmp\.\d+\z/ ) {
                    my @st = stat "$dir/$f";
                    next unless @st && $st[9] < $now - $TEMP_KEEP && $n{removed} < $max;
                    next unless unlink "$dir/$f";
                    $n{temp}++;
                    $n{removed}++;
                }
                elsif ( $f =~ /\A([0-9a-f]{64})\.lock\z/ ) {
                    next if $has{$1};
                    my @st = stat "$dir/$f";
                    next unless @st && $st[9] < $now - $LOCK_KEEP && $n{removed} < $max;
                    open my $l, '>>', "$dir/$f" or next;
                    next unless flock $l, LOCK_EX | LOCK_NB;
                    next if -e "$dir/$1.json";
                    next unless unlink "$dir/$f";
                    close $l;
                    $n{locks}++;
                    $n{removed}++;
                }
            }
        }

        # within the caps: the oldest go first
        my $cap_b = $set->{max_mb} * 1048576;
        my $cap_n = $set->{max_entries};
        for my $k ( sort { $a->[0] <=> $b->[0] || $a->[1] cmp $b->[1] } @keep ) {
            last if $held <= $cap_n && $bytes <= $cap_b;
            last if $n{removed} >= $max;
            next unless $S->can('drop')->( $lz, $k->[1] );
            $held--;
            $bytes -= $k->[2];
            $n{oldest}++;
            $n{removed}++;
        }
        $S->can('count_set')->( $lz, $held, $bytes );
        1;
    };
    unless ($ok) {
        my $e = $@ || 'unknown';
        $e =~ s/\s+\z//;
        log_event( 'ERROR', 'odoo-readcache', 'the read cache sweep failed', error => "$e" );
        return undef;
    }
    log_event( 'WARN', 'odoo-readcache', 'read cache entries could not be read and were left alone', count => $n{corrupt} ) if $n{corrupt};
    return \%n;
}

# Why an entry is due for removal: `expired`, `purged`, or '' for keep.
sub _why {
    my ( $e, $set, $gen, $now ) = @_;
    my $names = ref $e->{classes} eq 'ARRAY' ? $e->{classes} : [];
    for my $c (@$names) {
        return 'purged' if !defined $gen->{$c} || !defined $e->{gen}{$c} || $e->{gen}{$c} != $gen->{$c};
    }
    my $life = Lazysite::Odoo::ReadCache::Class::lifetime( $set, $names );
    return 'expired' if !$life || $now - $e->{at} >= $life || $now < $e->{at};
    return '';
}

# Claim and run in this process (a caller that has no reason to detach, and tests).
sub run_if_due {
    my ( $lz, %o ) = @_;
    my $fh = claim( $lz, %o ) or return undef;
    my $n  = run( $lz, $fh, %o );
    close $fh;
    return $n;
}

1;

package Lazysite::Odoo::ReadCache::Store;

# SM1513 (plan sections 4.1, 4.7 and 4.9): THE READ CACHE'S FILES, ITS GENERATIONS AND ITS LOCKS.
#
# lazysite/odoo/readcache/            mode 0700, the extension's own store beside odoo/cache (OOM's) and
#                                     odoo/basket (the basket's). Nothing here is one visitor's.
#   <aa>/<key>.json                   one entry (0600), written atomically; <aa> is the key's first two characters
#   <aa>/<key>.lock                   the refill lock (a non-blocking flock; a holder that dies releases it)
#   gen/<class>                       a class's generation, a count; a purge adds 1 (product price stock orders)
#   count                             how many entries and bytes are held, kept by the fills and rewritten by the sweep
#   stock-map.json                    the site's stock map (Lazysite::Odoo::ReadCache::Map)
#   sweep.stamp                       the hourly sweep's stamp (Lazysite::Odoo::ReadCache::Sweep)
#
# THE ENTRY: { v:1, key, classes:[...], at, gen:{class:N}, answer:{ report, fields?, refused? } }. It holds an
# answer already projected (a stock status and no count), the connection user's view and nothing of a visitor.
#
# THE STORE RULE (lib/Lazysite/Stores.pm, SM770, lint 121): a reader never turns a file it cannot open into an
# empty answer in silence. An unopenable entry is `unreadable` and says so through cannot_read; only an absent file
# is `absent`. A file that is not this process's own, or is readable by group or other, is `foreign` and is a miss
# (as OOM's own data cache treats one). Held by the unit test, as the basket's is (lazysite/odoo is not in the core
# catalogue, and naming an extension there is the coupling lint 321 forbids).
#
# Every function takes the site's lazysite directory; every one that reads the clock takes `now`.
use strict;
use warnings;
use Fcntl          qw(:flock O_WRONLY O_RDWR O_CREAT);
use File::Path     qw(make_path);
use JSON::PP       ();
use Lazysite::Util qw(log_event write_private_atomic cannot_read);

our @GEN_CLASSES = qw(product price stock orders);

my $KEY = qr/\A[0-9a-f]{64}\z/;
my $J   = JSON::PP->new->canonical->utf8;

sub root       { my ($lz) = @_; return "$lz/odoo/readcache" }
sub valid_key  { my ($k)  = @_; return defined $k && !ref $k && $k =~ $KEY ? 1 : 0 }
sub shard_dir  { my ( $lz, $key ) = @_; return root($lz) . '/' . substr( $key, 0, 2 ) }
sub entry_file { my ( $lz, $key ) = @_; return shard_dir( $lz, $key ) . "/$key.json" }
sub lock_file  { my ( $lz, $key ) = @_; return shard_dir( $lz, $key ) . "/$key.lock" }

# The directories, made when they are not there; 1 when they are usable.
sub ensure {
    my ($lz) = @_;
    my $old  = umask 077;
    my $ok   = eval { make_path( root($lz) . '/gen', { mode => 0700 } ); 1 };
    umask $old;
    return $ok && -d root($lz) . '/gen' ? 1 : 0;
}

sub _shard {
    my ( $lz, $key ) = @_;
    my $d = shard_dir( $lz, $key );
    return 1 if -d $d;
    my $old = umask 077;
    my $ok  = eval { make_path( $d, { mode => 0700 } ); 1 };
    umask $old;
    return $ok && -d $d ? 1 : 0;
}

# ---- an entry --------------------------------------------------------------------------------------

# get( $lz, $key ) -> ( \%entry, 'ok' ) | ( undef, 'absent' | 'unreadable' | 'foreign' | 'shape' )
sub get {
    my ( $lz, $key ) = @_;
    return ( undef, 'absent' ) unless valid_key($key);
    my $f = entry_file( $lz, $key );
    open my $fh, '<:raw', $f or do {
        return ( undef, 'absent' ) if $!{ENOENT};
        cannot_read( 'a read cache entry', $f );
        return ( undef, 'unreadable' );
    };
    my @st = stat $fh;
    unless ( @st && $st[4] == $> && !( $st[2] & 077 ) ) { close $fh; return ( undef, 'foreign' ) }
    my $raw = do { local $/; <$fh> };
    close $fh;
    my $e = eval { $J->decode( $raw // '' ) };
    return ( undef, 'shape' ) unless ref $e eq 'HASH' && ( $e->{v} // '' ) eq '1' && ( $e->{key} // '' ) eq $key;
    return ( undef, 'shape' ) unless ref $e->{answer} eq 'HASH' && defined $e->{at} && $e->{at} =~ /\A\d{1,12}\z/ && ref $e->{classes} eq 'ARRAY' && ref $e->{gen} eq 'HASH';
    return ( $e, 'ok' );
}

# The size and mtime of an entry's file, or () when it is not there.
sub stat_entry { my ( $lz, $key ) = @_; my @st = stat entry_file( $lz, $key ); return @st ? ( $st[7], $st[9] ) : () }

# put( $lz, $key, \%entry ) -> ( 1, '', $bytes ) | ( 0, why )
sub put {
    my ( $lz, $key, $e ) = @_;
    return ( 0, 'bad key' )                   unless valid_key($key);
    return ( 0, 'cannot make the directory' ) unless ensure($lz) && _shard( $lz, $key );
    my $json = $J->encode($e);
    my ( $ok, $why ) = write_private_atomic( entry_file( $lz, $key ), $json, 0600 );
    return ( 0, $why ) unless $ok;
    return ( 1, '', length $json );
}

sub drop { my ( $lz, $key ) = @_; return valid_key($key) && unlink( entry_file( $lz, $key ) ) ? 1 : 0 }

# ---- generations ---------------------------------------------------------------------------------

sub gen_file { my ( $lz, $class ) = @_; return root($lz) . "/gen/$class" }

# gen( $lz, $class ) -> the number (0 when never purged), or undef when it cannot be read.
sub gen {
    my ( $lz, $class ) = @_;
    return undef unless defined $class && grep { $_ eq $class } @GEN_CLASSES;
    my $f = gen_file( $lz, $class );
    open my $fh, '<:raw', $f or do {
        return 0 if $!{ENOENT};
        cannot_read( 'a read cache generation', $f );
        return undef;
    };
    my $n = <$fh>;
    close $fh;
    return 0 unless defined $n;
    return $n =~ /\A(\d{1,12})\s*\z/ ? $1 + 0 : undef;
}

# bump( $lz, $class ) -> the new generation, or undef. One atomic write, whatever the number of entries.
sub bump {
    my ( $lz, $class ) = @_;
    return undef unless defined $class && grep { $_ eq $class } @GEN_CLASSES;
    return undef unless ensure($lz);
    my $old = umask 077;
    my $ok = sysopen( my $lk, gen_file( $lz, $class ) . '.lock', O_WRONLY | O_CREAT, 0600 );
    umask $old;
    return undef unless $ok;
    flock $lk, LOCK_EX;
    my $n = gen( $lz, $class );
    my $new;
    if ( defined $n ) {
        my ($w) = write_private_atomic( gen_file( $lz, $class ), ( $n + 1 ) . "\n", 0600 );
        $new = $w ? $n + 1 : undef;
    }
    close $lk;
    return $new;
}

# ---- the refill lock -----------------------------------------------------------------------------

# lock_try( $lz, $key ) -> the locked handle, or undef when another process holds it (or it cannot be made).
sub lock_try {
    my ( $lz, $key ) = @_;
    return undef unless valid_key($key) && ensure($lz) && _shard( $lz, $key );
    my $old = umask 077;
    my $ok  = sysopen( my $fh, lock_file( $lz, $key ), O_WRONLY | O_CREAT, 0600 );
    umask $old;
    return undef unless $ok;
    return $fh if flock $fh, LOCK_EX | LOCK_NB;
    close $fh;
    return undef;
}

# ---- how much is held ------------------------------------------------------------------------------

sub count_file { my ($lz) = @_; return root($lz) . '/count' }

# count( $lz ) -> ( $entries, $bytes ), ( 0, 0 ) when there is no record yet, () when it cannot be read.
sub count {
    my ($lz) = @_;
    open my $fh, '<:raw', count_file($lz) or do {
        return ( 0, 0 ) if $!{ENOENT};
        cannot_read( 'the read cache count', count_file($lz) );
        return ();
    };
    my $l = <$fh>;
    close $fh;
    return ( $1 + 0, $2 + 0 ) if defined $l && $l =~ /\A(\d{1,12}) (\d{1,15})\s*\z/;
    return ( 0,      0 );
}

# count_add( $lz, $entries, $bytes ) : the counter, moved by a fill (the sweep sets it exactly).
sub count_add {
    my ( $lz, $de, $db ) = @_;
    return unless ensure($lz);
    my $old = umask 077;
    my $ok  = sysopen( my $lk, count_file($lz) . '.lock', O_WRONLY | O_CREAT, 0600 );
    umask $old;
    return unless $ok;
    flock $lk, LOCK_EX;
    my ( $n, $b ) = count($lz);
    if ( defined $n ) {
        $n += $de;
        $b += $db;
        $n = 0 if $n < 0;
        $b = 0 if $b < 0;
        write_private_atomic( count_file($lz), "$n $b\n", 0600 );
    }
    close $lk;
    return;
}

sub count_set {
    my ( $lz, $n, $b ) = @_;
    return unless ensure($lz);
    my $old = umask 077;
    my $ok  = sysopen( my $lk, count_file($lz) . '.lock', O_WRONLY | O_CREAT, 0600 );
    umask $old;
    return unless $ok;
    flock $lk, LOCK_EX;
    write_private_atomic( count_file($lz), "$n $b\n", 0600 );
    close $lk;
    return;
}

# The shard directories' names, or undef when the directory cannot be listed (absent is empty).
sub shards {
    my ($lz) = @_;
    opendir my $dh, root($lz) or return $!{ENOENT} ? [] : undef;
    my @n = sort grep { /\A[0-9a-f]{2}\z/ } readdir $dh;
    closedir $dh;
    return \@n;
}

sub names {
    my ( $lz, $shard ) = @_;
    opendir my $dh, root($lz) . "/$shard" or return $!{ENOENT} ? [] : undef;
    my @n = sort grep { !/\A\./ } readdir $dh;
    closedir $dh;
    return \@n;
}

1;

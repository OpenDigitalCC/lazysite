package Lazysite::Odoo::Basket::Store;

# SM1480 decision 4, ruling 336, ruling 371 (the plan: docs/plans/2026-12-10-the-
# basket-before-and-after-a-contact.md, section 3): THE ONE STORE OF A BASKET.
#
# Before a visitor gives a contact nothing holds their basket, so this does: one
# small JSON file per visitor key in lazysite/odoo/basket/<id>.json, written
# under that record's own lock and replaced atomically, as the payments record
# is (Lazysite::Payments::Record) and for the same reasons - it is engine state,
# not site content, outside every site package, and the warm-fork parent holds
# code only and every request runs in a fresh child, so memory cannot hold a
# basket between requests. A file is the only thing that works on every path.
#
# THE NAME is sha256("odoo-basket|" . the visitor key), 64 hex digits. It is
# derived and never the key itself (a record names a hash of the key, as the
# kit's visitor_id does). The cookie that carries the key is signed, so a value
# the server did not mint names nothing.
#
# THE STATES. `lines`: no quotation yet; the record holds the lines. `creating`:
# a quotation is being made (the write-ahead state; the contact and an
# idempotency value are held). `quotation`: the basket IS an Odoo quotation; the
# record holds its name, a guest's access token and the cached copy, and no
# lines and no contact. `ended`: the quotation was paid or cancelled.
#
# THE 7 DAYS (ruling 336, absolute: ruling 371 question 4). A record in `lines` or
# `creating` is gone 7 days after its first line was added. The clock is
# `created`, set once; touching the basket never moves `expires`. The site
# setting basket_hold_days may lower the 7 and never raise it. It is enforced
# here, at read: every read and write compares `expires` with the clock, and a
# record past it is unlinked on the spot and treated as absent. (The hourly
# prune, Lazysite::Odoo::Basket::Prune, removes the ones nobody read.) A
# `quotation` or `ended` record holds no lines and no contact; it is a pointer, a
# secret and a cache, and it is pruned by idleness.
#
# THE ONE SECRET it holds is a guest's `token`, the quotation's access token. It
# is in the file alone, mode 0600 in a 0700 directory, and never in a log line, a
# call record, an audit line, an answer or a page. This module logs a file and an
# error and never a record's content.
#
# THE STORE RULE (lib/Lazysite/Stores.pm, SM770, lint 121): a reader never turns
# a file it cannot open into an empty answer in silence. An unopenable record is
# `unreadable` and says so through cannot_read; only an absent file is `absent`.
# (lazysite/odoo is not in the core catalogue: naming an extension there is the
# coupling lint 321 forbids. The rule is kept here and held by the unit test.)
#
# TESTS: every function that reads the clock takes `now`, as the payments record
# does.
use strict;
use warnings;
use Fcntl              qw(:flock O_WRONLY O_CREAT);
use File::Path         qw(make_path);
use JSON::PP           ();
use Digest::SHA        qw(sha256_hex);
use Time::HiRes        ();
use Lazysite::Util     qw(log_event write_private_atomic cannot_read);
use Lazysite::Endpoint ();

our $HOLD_DAYS_MAX = 7;
our $MAX_LINES     = 50;
our $MAX_BYTES     = 16384;
our $LOCK_WAIT     = 5;
our $MAX_RECORDS   = 50000;

my $ID = qr/\A[0-9a-f]{64}\z/;

our @STATES = qw(lines creating quotation ended);

sub root     { my ($lz) = @_; return "$lz/odoo/basket" }
sub by_order { my ($lz) = @_; return root($lz) . '/by-order' }
sub _file    { my ( $lz, $id ) = @_; return root($lz) . "/$id.json" }
sub _lockf   { my ( $lz, $id ) = @_; return root($lz) . "/$id.lock" }

# The directories, made when they are not there; 1 when they are usable.
sub ensure { my ($lz) = @_; return _mkdirs($lz) }

sub valid_id { my ($id) = @_; return defined $id && !ref $id && $id =~ $ID ? 1 : 0 }

# The record's name for a visitor key, or undef for no key.
sub id_for {
    my ($key) = @_;
    return undef unless defined $key && !ref $key && length $key;
    return sha256_hex( 'odoo-basket|' . $key );
}

# What the payments attempt calls the same visitor (16 hex), so a payment event
# can find a basket.
sub visitor_for {
    my ($key) = @_;
    return Lazysite::Endpoint::visitor_id($key);
}

# The days a basket is held before a quotation: 1 to 7, and 7 for anything else
# or anything higher. The setting lowers the figure and never raises it.
sub hold_days {
    my ($v) = @_;
    return $HOLD_DAYS_MAX unless defined $v && !ref $v && $v =~ /\A\d+\z/ && $v >= 1;
    return $v > $HOLD_DAYS_MAX ? $HOLD_DAYS_MAX : $v + 0;
}

sub _mkdirs {
    my ($lz) = @_;
    my $old  = umask 077;
    my $ok   = eval { make_path( by_order($lz), { mode => 0700 } ); 1 };
    umask $old;
    return $ok && -d by_order($lz) ? 1 : 0;
}

# ---- the record's shape -----------------------------------------------------

# A line is a variant id (an integer) and a quantity (text, as OOM takes it).
sub valid_line {
    my ($l) = @_;
    return 0 unless ref $l eq 'HASH';
    my $v = $l->{variant};
    my $q = $l->{quantity};
    return 0 unless defined $v && !ref $v && $v =~ /\A[1-9][0-9]{0,9}\z/ && $v <= 2147483647;
    return 0 unless defined $q && !ref $q && $q =~ /\A(?:0|[1-9][0-9]{0,8})(?:\.[0-9]{1,6})?\z/ && $q =~ /[1-9]/;
    return 1;
}

# ( 1, '' ) or ( 0, why ). The shape a record must have to be written.
sub validate {
    my ($rec) = @_;
    return ( 0, 'not a record' )  unless ref $rec eq 'HASH';
    return ( 0, 'unknown shape' ) unless ( $rec->{v} // '' ) eq '1';
    return ( 0, 'bad id' )        unless valid_id( $rec->{id} );
    return ( 0, 'bad state' ) unless defined $rec->{state} && grep { $_ eq $rec->{state} } @STATES;
    for my $k (qw(created updated expires rev)) {
        return ( 0, "bad $k" ) unless defined $rec->{$k} && $rec->{$k} =~ /\A\d{1,12}\z/;
    }
    return ( 0, 'lines is a list' ) unless ref $rec->{lines} eq 'ARRAY';
    return ( 0, "more than $MAX_LINES lines" ) if @{ $rec->{lines} } > $MAX_LINES;
    my %seen;
    for my $l ( @{ $rec->{lines} } ) {
        return ( 0, 'bad line' ) unless valid_line($l);
        return ( 0, 'a variant twice' ) if $seen{ $l->{variant} }++;
    }
    return ( 0, 'quotation state holds no lines' )
        if $rec->{state} =~ /\A(?:quotation|ended)\z/ && @{ $rec->{lines} };
    return ( 1, '' );
}

# A fresh record for a key, at `now`.
sub new_record {
    my ( $id, %o ) = @_;
    my $now  = $o{now} // time;
    my $days = hold_days( $o{hold_days} );
    return {
        v       => 1,        id => $id, visitor => $o{visitor} // '', state => 'lines',
        created => $now + 0, updated => $now + 0, expires => $now + $days * 86400, rev => 0,
        lines => [], contact => undef, as => 'guest', order => undef, order_id => undef, token => undef,
        version => undef, copy            => undef,
        email   => undef, email_confirmed => undef, matched => undef,
    };
}

# 1 when a record in `lines` or `creating` is past its 7 days (or fewer).
sub held_out {
    my ( $rec, $now ) = @_;
    return 0 unless ref $rec eq 'HASH' && ( $rec->{state} // '' ) =~ /\A(?:lines|creating)\z/;
    return defined $rec->{expires}     && $now >= $rec->{expires} ? 1 : 0;
}

# ---- reading ----------------------------------------------------------------

# _read_file( $path ) -> ( $record, 'ok' ) | ( undef, 'absent' | 'unreadable' | 'shape' )
sub _read_file {
    my ( $f, $id ) = @_;
    open my $fh, '<:raw', $f or do {
        my $enoent = $!{ENOENT};
        cannot_read( 'a basket record', $f ) unless $enoent;
        return ( undef, $enoent ? 'absent' : 'unreadable' );
    };
    local $/;
    my $raw = <$fh>;
    close $fh;
    my $rec = defined $raw ? eval { JSON::PP->new->decode($raw) } : undef;
    unless ( ref $rec eq 'HASH' && ( $rec->{id} // '' ) eq $id ) {
        log_event( 'WARN', 'odoo-basket', 'a basket record is not readable as a record', file => $f );
        return ( undef, 'unreadable' );
    }
    return ( undef, 'shape' ) unless ( $rec->{v} // '' ) eq '1';
    return ( $rec,  'ok' );
}

# get( $lz, $id [, now => N] ) -> ( $record, 'ok' ) or ( undef, why ), why being
# `absent`, `expired` (the hold ended; the record is gone), `unreadable` or `shape`.
# The 7 days are enforced here: a record past its `expires` is unlinked and absent.
sub get {
    my ( $lz, $id, %o ) = @_;
    return ( undef, 'absent' ) unless valid_id($id);
    my $now = $o{now} // time;
    my ( $rec, $st ) = _read_file( _file( $lz, $id ), $id );
    return ( undef, $st ) unless $rec;
    if ( held_out( $rec, $now ) ) {
        _expire( $lz, $id, $now );
        return ( undef, 'expired' );
    }
    return ( $rec, 'ok' );
}

# Unlinks a record that is past its hold, under its lock and after a second
# look, so a record a writer has just replaced is not removed with the old one.
# A lock that is not free is left to the holder, who sees the expiry itself.
sub _expire {
    my ( $lz, $id, $now ) = @_;
    return drop( $lz, $id, sub { held_out( $_[0], $now ) } );
}

# drop( $lz, $id, sub { my ($rec) = @_; return 1 to remove it } ) -> 1 when removed.
# The record is read again under its lock before the callback decides, and a lock
# that is not free is left to its holder (the prune never waits).
sub drop {
    my ( $lz, $id, $cb ) = @_;
    return 0 unless valid_id($id);
    my ($lock) = _lock( $lz, $id, 0 );
    return 0 unless $lock;
    my ( $rec, $st ) = _read_file( _file( $lz, $id ), $id );
    my $gone = $rec && $cb->($rec) && unlink( _file( $lz, $id ) ) ? 1 : 0;
    close $lock;
    return $gone;
}

# A record as it is on disk, with no expiry applied: for the prune, which decides
# what is old itself. ( $record, 'ok' ) or ( undef, absent | unreadable | shape ).
sub peek {
    my ( $lz, $id ) = @_;
    return ( undef, 'absent' ) unless valid_id($id);
    return _read_file( _file( $lz, $id ), $id );
}

# The names in the store's directory: ( \@names ) or ( undef ) when it cannot be
# listed. A directory that is not there is empty.
sub names {
    my ($lz) = @_;
    opendir my $dh, root($lz) or return $!{ENOENT} ? [] : undef;
    my @n = sort grep { !/\A\./ } readdir $dh;
    closedir $dh;
    return \@n;
}

# ---- the lock ---------------------------------------------------------------

# The record's exclusive lock, waiting up to $wait seconds. The handle, or
# ( undef, 'busy' | 'absent' | 'io' ).
sub _lock {
    my ( $lz, $id, $wait, $make ) = @_;
    my $old    = umask 077;
    my $ok     = sysopen( my $fh, _lockf( $lz, $id ), O_WRONLY | O_CREAT, 0600 );
    my $enoent = $!{ENOENT};
    umask $old;
    unless ($ok) { return ( undef, $enoent && !$make ? 'absent' : 'io' ) }
    my $until = Time::HiRes::time() + $wait;
    while (1) {
        return $fh if flock $fh, LOCK_EX | LOCK_NB;
        if ( Time::HiRes::time() >= $until ) { close $fh; return ( undef, 'busy' ) }
        Time::HiRes::sleep(0.02);
    }
}

# ---- changing ---------------------------------------------------------------

# update( $lz, $id, sub { my ( $rec, $new ) = @_; ...; return 1 to save }, %o )
#   -> ( $record, '', \%info ) or ( undef, why )
#
# The whole read-change-write is under the record's lock, so two processes
# changing one basket are applied one after the other and neither's change is
# lost. Options:
#   create    => { visitor => 16 hex }  make the record when it is absent (or
#                its hold ended), at `now`; the callback gets it with $new true
#   now, hold_days, max_records, wait
# `why` is `busy` (the lock was not got in `wait` seconds), `full` (the site's
# record cap), `absent`, `unreadable`, `shape`, `invalid: ...` (the callback made
# a record that may not be stored), `too large`, `io` or `change failed`.
# `info` says `expired` when a record's hold ended in this call, and `new` when
# the record was made in it.
sub update {
    my ( $lz, $id, $cb, %o ) = @_;
    return ( undef, 'absent' ) unless valid_id($id);
    my $now  = $o{now}  // time;
    my $wait = $o{wait} // $LOCK_WAIT;
    my $make = ref $o{create} eq 'HASH' ? $o{create} : undef;
    if ($make) { return ( undef, 'io' ) unless _mkdirs($lz) }
    my ( $lock, $lwhy ) = _lock( $lz, $id, $wait, $make ? 1 : 0 );
    return ( undef, $lwhy ) unless $lock;
    my ( $out, $why, %info );
    my ( $rec, $st ) = _read_file( _file( $lz, $id ), $id );
    if ( $rec && held_out( $rec, $now ) ) {
        unlink _file( $lz, $id );
        $info{expired} = 1;
        ( $rec, $st ) = ( undef, $make ? 'absent' : 'expired' );
    }
    my $new = 0;
    if ( !$rec && $st eq 'absent' && $make ) {
        if ( _count( $lz, $o{max_records} // $MAX_RECORDS ) ) { close $lock; return ( undef, 'full' ) }
        $rec = new_record( $id, now => $now, hold_days => $o{hold_days}, visitor => $make->{visitor} );
        $new = $info{new} = 1;
    }
    if ( !$rec ) { $why = $st eq 'ok' ? 'absent' : $st }
    else {
        my $save = eval { $cb->( $rec, $new ) };
        if    ( !defined $save && $@ ) { $why = 'change failed' }
        elsif ($save) {
            $rec->{rev}++ unless $o{keep_rev};
            $rec->{updated} = $now + 0;
            my ( $ok, $e ) = _write( $lz, $rec );
            if   ($ok) { $out = $rec }
            else       { $why = $e }
        }
        else { $out = $rec if !$new; $why = 'absent' if $new && !$out }
    }
    close $lock;
    return $out ? ( $out, '', \%info ) : ( undef, $why // 'absent', \%info );
}

# True when the store already holds $max or more records.
sub _count {
    my ( $lz, $max ) = @_;
    my $n = count($lz);
    return defined $n && $n >= $max ? 1 : 0;
}

# The number of records held (undef when the directory cannot be listed).
sub count {
    my ($lz) = @_;
    opendir my $dh, root($lz) or return $!{ENOENT} ? 0 : undef;
    my $n = grep { /\A[0-9a-f]{64}\.json\z/ } readdir $dh;
    closedir $dh;
    return $n;
}

sub _write {
    my ( $lz, $rec ) = @_;
    my ( $ok, $why ) = validate($rec);
    return ( 0, "invalid: $why" ) unless $ok;
    my $json = JSON::PP->new->canonical->encode($rec) . "\n";
    return ( 0, 'too large' ) if length $json > $MAX_BYTES;
    ( $ok, $why ) = write_private_atomic( _file( $lz, $rec->{id} ), $json, 0600 );
    return ( $ok ? 1 : 0, $why );
}

# ---- the pointer from an order's name to its record --------------------------

# by-order/<name> holds the record's name, so a payment event for an order (which names
# the order, never the visitor) can find the basket it belongs to. The file is the 64
# hex digits and a newline, mode 0600; the order's name is the file's, so it is checked
# to be a plain one.
sub valid_order { my ($n) = @_; return defined $n && !ref $n && $n =~ /\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/ ? 1 : 0 }

# SM1480 (ruling 372, A0): Odoo's integer id of the order. The shop pack's operations (shop.line,
# shop.basket, shop.confirm ...) take the order as that integer; pay.payable and pay.settle take its
# name. The record keeps both.
sub valid_order_id { my ($n) = @_; return defined $n && !ref $n && $n =~ /\A[1-9][0-9]{0,17}\z/ ? 1 : 0 }

# shop_engine( $rec ) -> { order, access_token } for a guest quotation, the order being the integer
# id; a record made before the id was kept has none, and gives the name as it always did.
sub shop_engine {
    my ($rec) = @_;
    return {} unless ref $rec eq 'HASH' && ( $rec->{as} // '' ) eq 'guest' && defined $rec->{order} && defined $rec->{token};
    return { order => ( valid_order_id( $rec->{order_id} ) ? $rec->{order_id} + 0 : $rec->{order} ), access_token => $rec->{token} };
}

sub set_pointer {
    my ( $lz, $name, $id ) = @_;
    return 0 unless valid_order($name) && valid_id($id);
    return 0 unless _mkdirs($lz);
    my ($ok) = write_private_atomic( by_order($lz) . "/$name", "$id\n", 0600 );
    return $ok ? 1 : 0;
}

# ( $id, 'ok' ), ( undef, 'absent' ) or ( undef, 'unreadable' ).
sub id_for_order {
    my ( $lz, $name ) = @_;
    return ( undef, 'absent' ) unless valid_order($name);
    my $f = by_order($lz) . "/$name";
    open my $fh, '<:raw', $f or do {
        my $enoent = $!{ENOENT};
        cannot_read( 'a basket pointer', $f ) unless $enoent;
        return ( undef, $enoent ? 'absent' : 'unreadable' );
    };
    local $/;
    my $raw = <$fh>;
    close $fh;
    my $id = defined $raw ? $raw =~ s/\s+\z//r : '';
    return ( undef, 'unreadable' ) unless valid_id($id);
    return ( $id,   'ok' );
}

sub clear_pointer {
    my ( $lz, $name ) = @_;
    return 0 unless valid_order($name);
    return unlink( by_order($lz) . "/$name" ) ? 1 : 0;
}

# Takes a record away (the visitor's lines are gone or the quotation ended).
sub remove {
    my ( $lz, $id ) = @_;
    return 0 unless valid_id($id);
    my ($lock) = _lock( $lz, $id, $LOCK_WAIT );
    return 0 unless $lock;
    my $gone = unlink( _file( $lz, $id ) ) ? 1 : 0;
    close $lock;
    return $gone;
}

1;

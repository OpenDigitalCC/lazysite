package Lazysite::Aiforms::Records;

# SM1578: THE RECORDS, one file each in lazysite/aiforms/records/, the payments
# record's design (a file per record under its own exclusive lock, written whole
# and atomically):
#
#   lazysite/aiforms/records/<id>.json    the record, with its thread
#   lazysite/aiforms/records/<id>.lock    its lock, made exclusively when the id is claimed
#
# AN ID IS THE TIME PLUS SIXTEEN RANDOM HEX CHARACTERS, CLAIMED EXCLUSIVELY
# (O_EXCL on its lock file), so two submits in one second make two records: the
# fault of the core feedback tool, whose name was the time to the second and the
# account, written with a plain open, is not repeated.
#
# A WRITE IS TO A TEMPORARY FILE AND A RENAME, under the record's lock, so a crash
# leaves the old record or the new one and never half of one. Readers match only
# `<id>.json`, so a temporary file a crash left behind is never read as a record.
#
# THE RECORD'S TEXT IS DATA. It is stored and returned as a value in a structured
# result, never put into a page, a notice, the audit trail or a log line.
use strict;
use warnings;
use Errno                    qw(EEXIST);
use Fcntl                    qw(:flock O_WRONLY O_RDWR O_CREAT O_EXCL);
use JSON::PP                 ();
use POSIX                    ();
use Lazysite::Aiforms::Store ();
use Lazysite::Endpoint       ();
use Lazysite::Util           qw(cannot_read secure_write_perms);

# A test seam: called with the temporary file's path after it is written and before
# it is renamed into place. A test that dies there stands for a crash at that moment.
our $BEFORE_RENAME;

my $ID = qr/\A[0-9]{8}T[0-9]{6}Z-[0-9a-f]{16}\z/;

our @STATUSES = qw(received asking accepted filed closed);

sub dir { my ($lz) = @_; return Lazysite::Aiforms::Store::root($lz) . '/records' }

sub valid_id { my ($id) = @_; return defined $id && !ref $id && $id =~ $ID ? 1 : 0 }

sub valid_status { my ($s) = @_; return defined $s && !ref $s && ( grep { $_ eq $s } @STATUSES ) ? 1 : 0 }

sub _file { my ( $lz, $id ) = @_; return dir($lz) . "/$id.json" }
sub _lock { my ( $lz, $id ) = @_; return dir($lz) . "/$id.lock" }

sub new_id {
    my ($now) = @_;
    my $rand = Lazysite::Endpoint::random_hex(8);
    return undef unless defined $rand;
    return POSIX::strftime( '%Y%m%dT%H%M%SZ', gmtime($now) ) . "-$rand";
}

# ( $record, 'ok' ), ( undef, 'absent' ), ( undef, 'unreadable' ). An id that is not
# an id names nothing.
sub get {
    my ( $lz, $id ) = @_;
    return ( undef, 'absent' ) unless valid_id($id);
    my $f = _file( $lz, $id );
    my $fh;
    unless ( open $fh, '<:raw', $f ) {
        return ( undef, 'absent' ) if $!{ENOENT};
        cannot_read( 'an AI forms record', $f );
        return ( undef, 'unreadable' );
    }
    local $/;
    my $raw = <$fh>;
    close $fh;
    my $rec = defined $raw ? eval { JSON::PP->new->decode($raw) } : undef;
    return ( undef, 'unreadable' ) unless ref $rec eq 'HASH' && ( $rec->{id} // '' ) eq $id;
    return ( $rec, 'ok' );
}

# The write: temporary file, then rename. ( 1, '' ) or ( 0, why ).
sub _write {
    my ( $lz, $rec ) = @_;
    my $path = _file( $lz, $rec->{id} );
    my $tmp  = "$path.tmp.$$";
    my $old  = umask 0117;
    my $ok   = sysopen( my $fh, $tmp, O_WRONLY | O_CREAT | O_EXCL, 0660 );
    umask $old;
    unless ($ok) {
        unlink $tmp if $!{EEXIST}; # a temporary file left by a crash of this very pid number
        return ( 0, 'the record cannot be written' );
    }
    binmode $fh;
    my $json = JSON::PP->new->canonical->encode($rec) . "\n";
    unless ( print {$fh} $json and close $fh ) {
        unlink $tmp;
        return ( 0, 'the record cannot be written' );
    }
    unless ( eval { $BEFORE_RENAME->($tmp) if $BEFORE_RENAME; 1 } and rename $tmp, $path ) {
        unlink $tmp;
        return ( 0, 'the record cannot be written' );
    }
    secure_write_perms( $path, 0660 );
    return ( 1, '' );
}

# create( $lz, \%record, $now ) -> ( $record_with_its_id, '' ) or ( undef, why ).
# The id is claimed by an exclusive create of its lock; a clash takes another id.
sub create {
    my ( $lz, $rec, $now ) = @_;
    return ( undef, 'the records directory cannot be made' ) unless Lazysite::Aiforms::Store::mkdir_private( dir($lz) );
    for ( 1 .. 6 ) {
        my $id  = new_id($now) // return ( undef, 'no random source on this host' );
        my $old = umask 0117;
        my $ok = sysopen( my $lock, _lock( $lz, $id ), O_WRONLY | O_CREAT | O_EXCL, 0660 );
        my $err = $!;
        umask $old;
        unless ($ok) {
            next if $err == EEXIST;
            return ( undef, 'the record cannot be claimed' );
        }
        close $lock;
        my %r = ( %$rec, id => $id );
        my ( $w, $why ) = _write( $lz, \%r );
        unless ($w) { unlink _lock( $lz, $id ); return ( undef, $why ) }
        return ( \%r, '' );
    }
    return ( undef, 'the record cannot be claimed' );
}

# update( $lz, $id, sub { my ($rec) = @_; ...change it...; return 1 to save } [, now => N] )
#   -> ( $record, '' ) or ( undef, why ). The whole read-change-write is under the
# record's lock, so two processes changing one record are applied one after the other
# and neither's change is lost. The callback answers false to leave it as it was, and
# a callback that dies leaves it as it was.
sub update {
    my ( $lz, $id, $cb, %o ) = @_;
    return ( undef, 'no such record' ) unless valid_id($id);
    my $old = umask 0117;
    my $ok  = sysopen( my $lock, _lock( $lz, $id ), O_WRONLY | O_CREAT, 0660 );
    umask $old;
    return ( undef, 'the record\'s lock cannot be taken' ) unless $ok;
    unless ( flock $lock, LOCK_EX ) { close $lock; return ( undef, 'the record\'s lock cannot be taken' ) }
    my ( $rec, $st ) = get( $lz, $id );
    my ( $out, $why );
    if ( !$rec ) {
        # A lock file with no record behind it is not a record: take it away.
        unlink _lock( $lz, $id ) if $st eq 'absent';
        ( $out, $why ) = ( undef, $st eq 'absent' ? 'no such record' : 'the record cannot be read' );
    }
    else {
        my $save = eval { $cb->($rec) };
        if    ( !defined $save && $@ ) { ( $out, $why ) = ( undef, 'the change failed' ) }
        elsif ($save) {
            $rec->{updated} = $o{now} // time;
            my ( $w, $e ) = _write( $lz, $rec );
            ( $out, $why ) = $w ? ( $rec, '' ) : ( undef, $e );
        }
        else { ( $out, $why ) = ( $rec, '' ) }
    }
    close $lock;
    return ( $out, $why );
}

# Every record, oldest first: ( \@records, $unreadable_count ).
sub all {
    my ($lz) = @_;
    my $dir = dir($lz);
    my $dh;
    unless ( opendir $dh, $dir ) {
        return ( [], 0 ) if $!{ENOENT};
        cannot_read( 'the AI forms records directory', $dir );
        return ( [], 1 );
    }
    my ( @rec, $bad );
    for my $f ( sort readdir $dh ) {
        next unless $f =~ /\A([0-9]{8}T[0-9]{6}Z-[0-9a-f]{16})\.json\z/;
        my ( $r, $st ) = get( $lz, $1 );
        if ($r) { push @rec, $r } else { $bad++ }
    }
    closedir $dh;
    return ( \@rec, $bad // 0 );
}

# One account's records, oldest first: ( \@records, $unreadable_count ).
sub for_account {
    my ( $lz,  $account ) = @_;
    my ( $all, $bad )     = all($lz);
    return ( [ grep { ( $_->{account} // '' ) eq $account } @$all ], $bad );
}

# How many of an account's records are not closed.
sub open_count {
    my ( $lz, $account ) = @_;
    my ($mine) = for_account( $lz, $account );
    return scalar grep { ( $_->{status} // '' ) ne 'closed' } @$mine;
}

# remove( $lz, $id ) -> ( 1, '' ) or ( 0, why ): the record and its lock, under the lock.
sub remove {
    my ( $lz, $id ) = @_;
    return ( 0, 'no such record' ) unless valid_id($id);
    my $old = umask 0117;
    my $ok  = sysopen( my $lock, _lock( $lz, $id ), O_WRONLY | O_CREAT, 0660 );
    umask $old;
    return ( 0, 'the record\'s lock cannot be taken' ) unless $ok;
    unless ( flock $lock, LOCK_EX ) { close $lock; return ( 0, 'the record\'s lock cannot be taken' ) }
    my ( $rec, $st )  = get( $lz, $id );
    my ( $out, $why ) = ( 1, '' );
    if ( !$rec && $st eq 'absent' ) { ( $out, $why ) = ( 0, 'no such record' ) }
    elsif ( !unlink( _file( $lz, $id ) ) && -e _file( $lz, $id ) ) { ( $out, $why ) = ( 0, 'the record cannot be removed' ) }
    unlink _lock( $lz, $id ) if $out || $st eq 'absent';
    close $lock;
    return ( $out, $why );
}

1;

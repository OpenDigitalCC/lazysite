package Lazysite::Aiforms::Rate;

# SM1578: THE ABUSE LIMITS' STATE, the extension's own because the MCP door has no
# per-account limit to reuse (plan section 6).
#
#   lazysite/aiforms/rate/<account>.json
#
# holds the times of the account's recent submits (per form) and thread answers,
# nothing else. An account's file is read, pruned to the last day, tested and
# rewritten under its own exclusive lock, so two calls at once are counted one
# after the other; no state is kept in memory, so a warm worker shares nothing
# between visitors.
#
# check() asks and does not count; count() records one use. A submit is checked
# BEFORE it is stored and counted ONLY WHEN IT WAS STORED, so a submit refused as
# invalid does not use the allowance. The refusal says how many minutes to wait.
use strict;
use warnings;
use Fcntl                    qw(:flock O_RDWR O_CREAT);
use JSON::PP                 ();
use Lazysite::Aiforms::Store ();
use Lazysite::Util           qw(cannot_read write_private_atomic secure_write_perms);

my $ACCOUNT = qr/\A[A-Za-z0-9_.-]{1,64}\z/;

sub dir { my ($lz) = @_; return Lazysite::Aiforms::Store::root($lz) . '/rate' }
sub file { my ( $lz, $account ) = @_; return dir($lz) . "/$account.json" }

# ( $state, '' ) or ( undef, why ). Held open under the caller's lock; see _locked.
sub _read {
    my ($path) = @_;
    my $fh;
    unless ( open $fh, '<:raw', $path ) {
        return ( {}, '' ) if $!{ENOENT};
        cannot_read( 'the AI forms rate state', $path );
        return ( undef, 'the rate state cannot be read' );
    }
    local $/;
    my $raw = <$fh>;
    close $fh;
    return ( {}, '' ) unless defined $raw && length $raw;
    my $s = eval { JSON::PP->new->decode($raw) };
    return ( undef, 'the rate state is not readable' ) unless ref $s eq 'HASH';
    return ( $s,    '' );
}

# Run $cb->( \%state ) under the account's lock; it answers true to save the
# state. ( $cb's answer, '' ) or ( undef, why ).
sub _locked {
    my ( $lz, $account, $now, $cb ) = @_;
    return ( undef, 'not an account name' ) unless defined $account && $account =~ $ACCOUNT;
    return ( undef, 'the rate directory cannot be made' ) unless Lazysite::Aiforms::Store::mkdir_private( dir($lz) );
    my $path = file( $lz, $account );
    my $old  = umask 007;
    my $ok   = sysopen( my $lock, "$path.lock", O_RDWR | O_CREAT, 0660 );
    umask $old;
    return ( undef, 'the rate lock cannot be taken' ) unless $ok;
    unless ( flock $lock, LOCK_EX ) { close $lock; return ( undef, 'the rate lock cannot be taken' ) }
    my ( $state, $why ) = _read($path);
    unless ($state) { close $lock; return ( undef, $why ) }
    my $day = $now - 86400;
    $state->{submits} = {} unless ref $state->{submits} eq 'HASH';
    for my $form ( keys %{ $state->{submits} } ) {
        my @keep = grep { !ref && /\A[0-9]+\z/ && $_ > $day } @{ ref $state->{submits}{$form} eq 'ARRAY' ? $state->{submits}{$form} : [] };
        if (@keep) { $state->{submits}{$form} = \@keep } else { delete $state->{submits}{$form} }
    }
    $state->{answers} = [ grep { !ref && /\A[0-9]+\z/ && $_ > $day } @{ ref $state->{answers} eq 'ARRAY' ? $state->{answers} : [] } ];
    my ( $out, $save ) = $cb->($state);
    if ($save) {
        my ( $w, $e ) = write_private_atomic( $path, JSON::PP->new->canonical->encode($state) . "\n", 0660 );
        secure_write_perms( $path, 0660 ) if $w;
        unless ($w) { close $lock; return ( undef, $e ) }
    }
    close $lock;
    return ( $out, '' );
}

# Minutes until the oldest of @stamps leaves a window of $span seconds.
sub _wait_minutes {
    my ( $stamps, $span, $now ) = @_;
    my ($oldest) = sort { $a <=> $b } @$stamps;
    my $s = ( $oldest + $span ) - $now;
    $s = 1 if $s < 1;
    return int( ( $s + 59 ) / 60 );
}

# take_submit( $lz, $account, $form, \%cfg, $now )
#   -> ( 1 ) when the submit is allowed, and counted in the same hold of the lock
#      ( 0, $minutes, $window ) when the account is over its hour or its day
#      ( undef, why ) when the state cannot be told.
sub take_submit {
    my ( $lz, $account, $form, $cfg, $now ) = @_;
    my ( $r, $why ) = _locked(
        $lz, $account, $now,
        sub {
            my ($s)   = @_;
            my @times = @{ $s->{submits}{$form} || [] };
            my @hour  = grep { $_ > $now - 3600 } @times;
            return [ 0, _wait_minutes( \@hour, 3600, $now ), 'hour' ] if @hour >= $cfg->{aiforms_submits_per_hour};
            return [ 0, _wait_minutes( \@times, 86400, $now ), 'day' ] if @times >= $cfg->{aiforms_submits_per_day};
            push @{ $s->{submits}{$form} }, $now;
            return ( [1], 1 );
        }
    );
    return ( undef, $why ) unless $r;
    return @$r;
}

# take_answer( $lz, $account, \%cfg, $now ): the same, for a thread answer.
sub take_answer {
    my ( $lz, $account, $cfg, $now ) = @_;
    my ( $r, $why ) = _locked(
        $lz, $account, $now,
        sub {
            my ($s) = @_;
            my @hour = grep { $_ > $now - 3600 } @{ $s->{answers} };
            return [ 0, _wait_minutes( \@hour, 3600, $now ), 'hour' ] if @hour >= $cfg->{aiforms_answers_per_hour};
            push @{ $s->{answers} }, $now;
            return ( [1], 1 );
        }
    );
    return ( undef, $why ) unless $r;
    return @$r;
}

# Give back one submit's count: a submit that took its allowance and was then not
# stored (the store failed) does not stay against the account.
sub refund_submit {
    my ( $lz, $account, $form, $now ) = @_;
    my ( $r, $why ) = _locked(
        $lz, $account, $now,
        sub {
            my ($s) = @_;
            my $l = $s->{submits}{$form} or return ( 1, 0 );
            pop @$l;
            delete $s->{submits}{$form} unless @$l;
            return ( 1, 1 );
        }
    );
    return $r ? 1 : 0;
}
1;

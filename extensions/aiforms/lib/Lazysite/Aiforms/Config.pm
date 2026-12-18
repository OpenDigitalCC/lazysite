package Lazysite::Aiforms::Config;

# SM1578: THE AI FORMS EXTENSION'S SETTINGS - the abuse limits of plan section 6,
# each a setting the site may change (the owner's decision 5), read once, whole.
#
# lazysite/aiforms.conf holds `key: value` lines (the extension's `config_file`,
# written by the Extensions page's save). A value the file holds that is not one of
# the key's values is a FAULT, not a default: load() refuses by naming the key, and
# the handlers answer cannot-tell with it. A guess at what the operator meant would
# be a guess at how much a person's AI may write to the site.
#
#   aiforms_submits_per_hour    submits an account may make to one form in an hour   10
#   aiforms_submits_per_day     submits an account may make to one form in a day     30
#   aiforms_answers_per_hour    thread answers an account may add in an hour         20
#   aiforms_open_records        records an account may hold that are not closed      50
#   aiforms_field_max           the most characters a field may hold                 8000
#   aiforms_record_max          the most characters in all of a record's fields      32000
#   aiforms_message_max         the most characters in one thread message            4000
#   aiforms_thread_max          the most messages on one thread                      100
use strict;
use warnings;
use Lazysite::Util qw(cannot_read);

our %DEFAULT = (
    aiforms_submits_per_hour => 10,
    aiforms_submits_per_day  => 30,
    aiforms_answers_per_hour => 20,
    aiforms_open_records     => 50,
    aiforms_field_max        => 8000,
    aiforms_record_max       => 32000,
    aiforms_message_max      => 4000,
    aiforms_thread_max       => 100,
);

# The range each key accepts: [ low, high ].
my %RANGE = (
    aiforms_submits_per_hour => [ 1,    1000 ],
    aiforms_submits_per_day  => [ 1,    10000 ],
    aiforms_answers_per_hour => [ 1,    1000 ],
    aiforms_open_records     => [ 1,    10000 ],
    aiforms_field_max        => [ 100,  50000 ],
    aiforms_record_max       => [ 1000, 200000 ],
    aiforms_message_max      => [ 100,  20000 ],
    aiforms_thread_max       => [ 1,    1000 ],
);

our @KEYS = sort keys %DEFAULT;

sub conf_file { my ($lz) = @_; return "$lz/aiforms.conf" }

# ( $hashref, '' ) or ( undef, why ). The hashref holds every key, defaults applied.
sub load {
    my ($lz) = @_;
    my $path = conf_file($lz);
    my %kv;
    if ( open my $fh, '<:utf8', $path ) {
        while ( my $l = <$fh> ) {
            chomp $l;
            $l =~ s/^\s+|\s+$//g;
            next if $l =~ /^#/ || !length $l;
            my ( $k, $v ) = split /\s*:\s*/, $l, 2;
            $kv{$k} = $v // '' if defined $k && length $k;
        }
        close $fh;
    }
    elsif ( !$!{ENOENT} ) {
        cannot_read( 'the AI forms extension config', $path );
        return ( undef, 'the AI forms config exists and cannot be read by this process; see the event log' );
    }
    my %c;
    for my $k (@KEYS) {
        my $v = $kv{$k};
        if ( !defined $v || !length $v ) {
            $c{$k} = $DEFAULT{$k};
            next;
        }
        my $why = check( $k, $v );
        return ( undef, "$k: $why" ) if length $why;
        $c{$k} = $v + 0;
    }
    return ( \%c, '' );
}

# '' when the value is one the key may hold, else the sentence saying why not.
sub check {
    my ( $k, $v ) = @_;
    my $r = $RANGE{$k} or return 'is not a key of this extension';
    my ( $lo, $hi ) = @$r;
    return "must be a whole number from $lo to $hi" unless defined $v && $v =~ /\A[0-9]{1,9}\z/ && $v >= $lo && $v <= $hi;
    return '';
}

# The save-time validators the descriptor's fields name (the Extensions page
# calls each as validate_x( $value, $lazysite_dir ) and refuses on a sentence).
sub validate_submits_per_hour { return check( 'aiforms_submits_per_hour', $_[0] ) }
sub validate_submits_per_day  { return check( 'aiforms_submits_per_day',  $_[0] ) }
sub validate_answers_per_hour { return check( 'aiforms_answers_per_hour', $_[0] ) }
sub validate_open_records     { return check( 'aiforms_open_records',     $_[0] ) }
sub validate_field_max        { return check( 'aiforms_field_max',        $_[0] ) }
sub validate_record_max       { return check( 'aiforms_record_max',       $_[0] ) }
sub validate_message_max      { return check( 'aiforms_message_max',      $_[0] ) }
sub validate_thread_max       { return check( 'aiforms_thread_max',       $_[0] ) }

1;

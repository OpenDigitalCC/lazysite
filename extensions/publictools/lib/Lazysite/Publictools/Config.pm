package Lazysite::Publictools::Config;

# SM1662 step 3: THE PUBLIC TOOLS EXTENSION'S SETTINGS, read once, whole.
#
# lazysite/publictools.conf holds `key: value` lines (the extension's `config_file`,
# written by the Extensions page's save). Every key has a default and a HARD
# MAXIMUM; a value outside its range is a FAULT, not a default, so the answer is the
# refusal "cannot tell" and never a guess at how much a caller with no account may
# read. The settings are bounds, never widenings: no setting can name a page, a
# table or a form.
#
#   publictools_page_chars    most characters of a page's prose a read returns        20000
#   publictools_rows          most rows one table read returns                          50
#   publictools_child_seconds how long the engine may take to answer one request        10
#   publictools_output_kb     most kilobytes read from the engine's answer            1024
#   publictools_forms         the forms a caller with no account may submit (step 4)  (none)
#
# THE ONE SETTING THAT NAMES SOMETHING is publictools_forms (step 4): the names of the
# forms the operator offers to a visitor's AI, separated by commas or spaces. It is a list
# of names and nothing else, empty by default (the submit tool then refuses every call), at
# most 50 names of at most 64 letters, digits, underscores and hyphens each (the form
# handler's own alphabet for a form name). A malformed list is a fault like any other
# setting: never read in part.
use strict;
use warnings;
use Lazysite::Util qw(cannot_read);

our %DEFAULT = (
    publictools_page_chars    => 20000,
    publictools_rows          => 50,
    publictools_child_seconds => 10,
    publictools_output_kb     => 1024,
    publictools_forms         => [],
);

my $MAX_FORMS     = 50;
my $MAX_FORM_NAME = 64;

# The range each key accepts: [ low, high ]. The high end is the hard maximum.
my %RANGE = (
    publictools_page_chars    => [ 500, 100000 ],
    publictools_rows          => [ 1,   200 ],
    publictools_child_seconds => [ 1,   30 ],
    publictools_output_kb     => [ 16,  4096 ],
);

our @KEYS = sort keys %DEFAULT;

sub conf_file { my ($lz) = @_; return "$lz/publictools.conf" }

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
        cannot_read( 'the public tools extension config', $path );
        return ( undef, 'the public tools config exists and cannot be read by this process; see the event log' );
    }
    my %c;
    for my $k (@KEYS) {
        my $v = $kv{$k};
        if ( !defined $v || !length $v ) {
            $c{$k} = ref $DEFAULT{$k} ? [ @{ $DEFAULT{$k} } ] : $DEFAULT{$k};
            next;
        }
        my $why = check( $k, $v );
        return ( undef, "$k: $why" ) if length $why;
        $c{$k} = $k eq 'publictools_forms' ? [ form_names($v) ] : $v + 0;
    }
    return ( \%c, '' );
}

# The names in a forms list, in order, once each.
sub form_names {
    my ($v) = @_;
    my %seen;
    return grep { !$seen{$_}++ } grep { length } split /[\s,]+/, ( defined $v ? $v : '' );
}

# '' when the value is a list of form names, else the sentence saying why not.
sub check_forms {
    my ($v) = @_;
    my $say = "must be form names separated by commas or spaces: at most $MAX_FORMS names, each of letters, digits, underscores and hyphens, at most $MAX_FORM_NAME characters";
    return $say unless defined $v && !ref $v && $v !~ /[^A-Za-z0-9_\s,-]/;
    my @names = form_names($v);
    return $say if @names > $MAX_FORMS;
    return $say if grep { length $_ > $MAX_FORM_NAME } @names;
    return '';
}

# '' when the value is one the key may hold, else the sentence saying why not.
sub check {
    my ( $k, $v ) = @_;
    return check_forms($v) if $k eq 'publictools_forms';
    my $r = $RANGE{$k} or return 'is not a key of this extension';
    my ( $lo, $hi ) = @$r;
    return "must be a whole number from $lo to $hi" unless defined $v && $v =~ /\A[0-9]{1,9}\z/ && $v >= $lo && $v <= $hi;
    return '';
}

# The save-time validators the descriptor's fields name (the Extensions page
# calls each as validate_x( $value, $lazysite_dir ) and refuses on a sentence).
sub validate_page_chars    { return check( 'publictools_page_chars',    $_[0] ) }
sub validate_rows          { return check( 'publictools_rows',          $_[0] ) }
sub validate_child_seconds { return check( 'publictools_child_seconds', $_[0] ) }
sub validate_output_kb     { return check( 'publictools_output_kb',     $_[0] ) }
sub validate_forms         { return check( 'publictools_forms',         $_[0] ) }

1;

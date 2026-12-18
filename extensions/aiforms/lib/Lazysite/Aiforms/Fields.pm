package Lazysite::Aiforms::Fields;

# SM1578: A FORM IS DECLARED, NOT CODED - and what a submit says is checked against
# the declaration, every field at once.
#
# The types (plan section 3):
#
#   text      one line, at most 200 characters
#   longtext  free text, at most the field's `max` and never more than the site's
#             aiforms_field_max (8,000 by default)
#   choice    one of the field's `choices`
#   bool      true or false (also 1, 0, "true", "false")
#   integer   a whole number, up to twelve digits
#   version   N.N.N
#
# check_part() answers the clean values and EVERY problem, so a person's AI is told
# in one answer all it must put right. A problem names the field and what is wrong
# with it and NEVER echoes the value: the refusal, the audit line and the log must
# not carry what the AI sent (a refused secret is the case this exists for).
# Unknown field names are refused, not stored.
use strict;
use warnings;
use JSON::PP                   ();
use Lazysite::Aiforms::Secrets ();

our $TEXT_MAX = 200;

sub types { return qw(text longtext choice bool integer version) }

# A field name as a declaration may spell it, and as an argument may be named.
sub valid_name { my ($n) = @_; return defined $n && !ref $n && $n =~ /\A[a-z][a-z0-9_]{0,39}\z/ ? 1 : 0 }

# A caller-supplied name, made safe to show back: the characters of a field name,
# at most forty.
sub shown_name {
    my ($n) = @_;
    return '' unless defined $n && !ref $n;
    ( my $s = substr( $n, 0, 40 ) ) =~ s/[^A-Za-z0-9_]/?/g;
    return $s;
}

# check_part( \@declared_fields, \%given, \%config, $part )
#   -> ( \%clean, \@problems, $chars )
# $part is 'fields' or 'agent', which only labels the problems. @problems holds
# { field, part, problem, say } - `field` is a declared name, or an unknown one
# made safe to show; `problem` is a short code; `say` the sentence for the AI.
sub check_part {
    my ( $defs, $given, $cfg, $part ) = @_;
    $defs  = [] unless ref $defs eq 'ARRAY';
    $given = {} unless ref $given eq 'HASH';
    my ( %clean, @bad );
    my $chars = 0;
    my %declared = map { $_->{name} => $_ } grep { ref $_ eq 'HASH' && defined $_->{name} } @$defs;
    for my $name ( sort keys %$given ) {
        next if $declared{$name};
        push @bad, { field => shown_name($name), part => $part, problem => 'unknown', unknown => 1,
            say => 'is not a field of this form' };
    }
    for my $f ( grep { ref $_ eq 'HASH' && defined $_->{name} } @$defs ) {
        my $name = $f->{name};
        my $v    = $given->{$name};
        my $has  = exists $given->{$name} && defined $v && !( !ref $v && $v eq '' );
        unless ($has) {
            push @bad, { field => $name, part => $part, problem => 'missing', say => 'is required' } if $f->{required};
            next;
        }
        my ( $val, $problem, $say, $n ) = _one( $f, $v, $cfg );
        if ($problem) { push @bad, { field => $name, part => $part, problem => $problem, say => $say }; next }
        # Anything free-form is also held to the credential shapes.
        if ( $f->{type} =~ /\A(?:text|longtext)\z/ && ( my $class = Lazysite::Aiforms::Secrets::scan($val) ) ) {
            push @bad, { field => $name, part => $part, problem => 'credential',
                say => "looks like it holds $class - take it out and send again, and leave passwords, tokens and keys out of everything" };
            next;
        }
        $clean{$name} = $val;
        $chars += $n;
    }
    return ( \%clean, \@bad, $chars );
}

# One value against its declaration: ( value, undef, undef, chars ) or ( undef, code, sentence ).
sub _one {
    my ( $f, $v, $cfg ) = @_;
    my $type = $f->{type} // 'text';
    return ( undef, 'type', 'must be a single value, not a list or a mapping' ) if ref $v && !JSON::PP::is_bool($v);
    if ( $type eq 'text' || $type eq 'longtext' ) {
        return ( undef, 'type', 'must be text' ) if ref $v;
        my $s = "$v";
        if ( $type eq 'text' ) {
            return ( undef, 'one-line', 'must be one line, with no line break or control character' ) if $s =~ /[\x00-\x1f\x7f]/;
        }
        else {
            return ( undef, 'control-characters', 'must not carry control characters other than line breaks and tabs' )
                if $s =~ /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/;
        }
        my $max = $cfg->{aiforms_field_max};
        $max = $TEXT_MAX if $type eq 'text' && $TEXT_MAX < $max;
        $max = $f->{max} + 0 if defined $f->{max} && !ref $f->{max} && $f->{max} =~ /\A[1-9][0-9]*\z/ && $f->{max} < $max;
        return ( undef, 'too-long', "is too long: at most $max characters" ) if length $s > $max;
        return ( $s, undef, undef, length $s );
    }
    if ( $type eq 'choice' ) {
        return ( undef, 'type', 'must be one of the choices' ) if ref $v;
        my @ok = grep { defined && !ref } @{ ref $f->{choices} eq 'ARRAY' ? $f->{choices} : [] };
        return ( undef, 'not-a-choice', 'must be one of: ' . join( ', ', @ok ) ) unless grep { $_ eq "$v" } @ok;
        return ( "$v", undef, undef, length "$v" );
    }
    if ( $type eq 'bool' ) {
        return ( 1, undef, undef, 1 ) if JSON::PP::is_bool($v) ? $v : $v =~ /\A(?:1|true)\z/i;
        return ( 0, undef, undef, 1 ) if JSON::PP::is_bool($v) ? !$v : $v =~ /\A(?:0|false)\z/i;
        return ( undef, 'not-a-bool', 'must be true or false' );
    }
    if ( $type eq 'integer' ) {
        return ( undef, 'not-an-integer', 'must be a whole number of at most twelve digits' )
            unless !ref $v && "$v" =~ /\A-?[0-9]{1,12}\z/;
        return ( $v + 0, undef, undef, length "$v" );
    }
    if ( $type eq 'version' ) {
        return ( undef, 'not-a-version', 'must be a version such as 0.17.13' ) unless !ref $v && "$v" =~ /\A[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}\z/;
        return ( "$v", undef, undef, length "$v" );
    }
    return ( undef, 'type', 'has a type this form does not know' );
}

# One sentence for a refusal naming every problem: `version is required; area is too long`.
sub sentence {
    my ($problems) = @_;
    return join '; ', map { ( $_->{part} eq 'agent' ? 'agent ' : '' ) . "$_->{field} $_->{say}" } @$problems;
}

1;

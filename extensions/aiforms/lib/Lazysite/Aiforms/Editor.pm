package Lazysite::Aiforms::Editor;

# SM1578: THE OPERATOR'S SIDE OF A FORM - copy a template, save a definition, take a
# form away. Staff tools (gate aiforms_manage), driven by the manager page and open to
# a staff AI the same way.
#
# A definition is checked whole before it is written and only the keys this module
# knows are kept, so a saved form is never more than it says. Saving a form that
# exists raises its revision by one, so a record made against an older one still says
# which it was. Taking a form away leaves its records where they are.
use strict;
use warnings;
use JSON::PP                     ();
use Lazysite::Aiforms::Fields    ();
use Lazysite::Aiforms::Store     ();
use Lazysite::Aiforms::Templates ();

sub _lz { return Lazysite::Aiforms::Store::lz( $_[0]{docroot} ) }

sub _refuse {
    my ( $kind, $error, %more ) = @_;
    return { ok => 0, kind => $kind, error => $error, %more };
}

sub _text {
    my ( $v, $max ) = @_;
    return defined $v && !ref $v && length $v <= $max && $v !~ /[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/ ? 1 : 0;
}

# One field definition, or the problem with it.
sub _field {
    my ( $f, $where, $seen ) = @_;
    return ( undef, "$where: a field is an object" ) unless ref $f eq 'HASH';
    my $n = $f->{name};
    return ( undef, "$where: a field name is lowercase letters, digits and underscores, starting with a letter" ) unless Lazysite::Aiforms::Fields::valid_name($n);
    return ( undef, "$where: the field name $n is used twice" ) if $seen->{$n}++;
    my $type = $f->{type};
    return ( undef, "$where: $n has a type that is none of " . join( ', ', Lazysite::Aiforms::Fields::types() ) )
        unless defined $type && !ref $type && grep { $_ eq $type } Lazysite::Aiforms::Fields::types();
    my %out = ( name => $n, type => $type );
    for my $k (qw(label ask)) {
        next unless defined $f->{$k};
        return ( undef, "$where: $n $k is a line of text of at most 300 characters" ) unless _text( $f->{$k}, 300 );
        $out{$k} = $f->{$k};
    }
    $out{required} = 1 if $f->{required};
    if ( defined $f->{max} ) {
        return ( undef, "$where: $n max is a whole number from 1 to 8000" )
            unless !ref $f->{max} && "$f->{max}" =~ /\A[0-9]{1,4}\z/ && $f->{max} >= 1 && $f->{max} <= 8000;
        $out{max} = $f->{max} + 0;
    }
    if ( $type eq 'choice' ) {
        my $c = $f->{choices};
        return ( undef, "$where: $n is a choice and needs from 1 to 30 choices, each a short line of text" )
            unless ref $c eq 'ARRAY' && @$c >= 1 && @$c <= 30 && !grep { !_text( $_, 80 ) || !length } @$c;
        $out{choices} = [@$c];
    }
    return ( \%out );
}

sub _fields {
    my ( $list, $where, $min, $max ) = @_;
    return ( undef, "$where is a list of from $min to $max fields" ) unless ref $list eq 'ARRAY' && @$list >= $min && @$list <= $max;
    my ( %seen, @out );
    for my $f (@$list) {
        my ( $ok, $why ) = _field( $f, $where, \%seen );
        return ( undef, $why ) unless $ok;
        push @out, $ok;
    }
    return ( \@out );
}

# The definition, checked: ( \%clean ) or ( undef, why ).
sub check {
    my ($f) = @_;
    return ( undef, 'form is an object' ) unless ref $f eq 'HASH';
    return ( undef, 'name is lowercase letters, digits and hyphens, starting with a letter (at most 40)' )
        unless Lazysite::Aiforms::Store::valid_name( $f->{name} );
    my %out = ( v => 1, name => $f->{name} );
    for my $k ( [ title => 120 ], [ purpose => 300 ], [ instructions => 4000 ], [ agent_instructions => 4000 ] ) {
        my ( $key, $max ) = @$k;
        next unless defined $f->{$key};
        return ( undef, "$key is text of at most $max characters" ) unless _text( $f->{$key}, $max );
        $out{$key} = $f->{$key};
    }
    return ( undef, 'title is required' ) unless length( $out{title} // '' );
    my $g = $f->{groups};
    $g = [] unless defined $g;
    return ( undef, 'groups is a list of up to 20 group names' )
        unless ref $g eq 'ARRAY' && @$g <= 20 && !grep { !defined $_ || ref $_ || !/\A[A-Za-z0-9_.-]{1,64}\z/ } @$g;
    $out{groups} = [@$g];
    my ( $fields, $why ) = _fields( $f->{fields}, 'fields', 1, 40 );
    return ( undef, $why ) unless $fields;
    $out{fields} = $fields;
    my ( $agent, $awhy ) = _fields( $f->{agent_fields} // [], 'agent_fields', 0, 20 );
    return ( undef, $awhy ) unless $agent;
    $out{agent_fields} = $agent;
    return ( \%out );
}

# aiforms_template_list: what can be copied.
sub template_list {
    my ( $p, $ctx ) = @_;
    return {
        ok => 1,
        templates => [ map { my $t = Lazysite::Aiforms::Templates::get($_); { name => $_, title => $t->{title}, purpose => $t->{purpose} } } Lazysite::Aiforms::Templates::names() ],
    };
}

# aiforms_template_copy { template, name, groups? }: a form of the site's own, made
# from a template, under a name not yet used. Offered to the groups named, none by
# default.
sub template_copy {
    my ( $p, $ctx ) = @_;
    my $form = Lazysite::Aiforms::Templates::get( $p->{template} ) or return _refuse( 'not-found', 'No such template', audit_detail => 'not-found: no such template' );
    $form->{name}   = $p->{name};
    $form->{groups} = $p->{groups} if defined $p->{groups};
    my ( $clean, $why ) = check($form);
    return _refuse( 'invalid', ucfirst $why, audit_detail => 'invalid: form' ) unless $clean;
    my ( $have, $st ) = Lazysite::Aiforms::Store::read_form( _lz($ctx), $clean->{name} );
    return _refuse( 'invalid', "A form named $clean->{name} already exists; save over it, or choose another name.", audit_detail => 'invalid: name in use' )
        if $have || $st eq 'unreadable';
    $clean->{rev} = 1;
    my ( $ok, $e ) = Lazysite::Aiforms::Store::write_form( _lz($ctx), $clean );
    return _refuse( 'not-saved', 'The form could not be saved.', audit_detail => 'not-saved: form' ) unless $ok;
    return { ok => 1, name => $clean->{name}, rev => 1, audit_target => $clean->{name} };
}

# aiforms_form_read { name }: one form's whole definition, for the editor.
sub form_read {
    my ( $p, $ctx ) = @_;
    return _refuse( 'not-found', 'No such form', audit_detail => 'not-found: no such form' ) unless Lazysite::Aiforms::Store::valid_name( $p->{name} );
    my ( $form, $st ) = Lazysite::Aiforms::Store::read_form( _lz($ctx), $p->{name} );
    return _refuse( 'cannot-tell', 'This form cannot be read just now.', audit_detail => 'cannot-tell: form unreadable' ) if !$form && $st eq 'unreadable';
    return _refuse( 'not-found', 'No such form', audit_detail => 'not-found: no such form' ) unless $form;
    return { ok => 1, form => $form };
}

# aiforms_form_save { form }: a whole definition, checked and written; a form that
# exists has its revision raised by one.
sub form_save {
    my ( $p,     $ctx ) = @_;
    my ( $clean, $why ) = check( $p->{form} );
    return _refuse( 'invalid', ucfirst $why, audit_detail => 'invalid: form' ) unless $clean;
    my ( $have, $st ) = Lazysite::Aiforms::Store::read_form( _lz($ctx), $clean->{name} );
    return _refuse( 'cannot-tell', 'The form on file cannot be read; it was not replaced.', audit_detail => 'cannot-tell: form unreadable' )
        if !$have && $st eq 'unreadable';
    $clean->{rev} = $have ? ( ( $have->{rev} // 1 ) + 1 ) : 1;
    my ( $ok, $e ) = Lazysite::Aiforms::Store::write_form( _lz($ctx), $clean );
    return _refuse( 'not-saved', 'The form could not be saved.', audit_detail => 'not-saved: form' ) unless $ok;
    return { ok => 1, name => $clean->{name}, rev => $clean->{rev}, created => $have ? JSON::PP::false : JSON::PP::true, audit_target => $clean->{name} };
}

# aiforms_form_delete { name }: take a form away. Its records stay.
sub form_delete {
    my ( $p, $ctx ) = @_;
    return _refuse( 'not-found', 'No such form', audit_detail => 'not-found: no such form' ) unless Lazysite::Aiforms::Store::valid_name( $p->{name} );
    my $path = Lazysite::Aiforms::Store::forms_dir( _lz($ctx) ) . "/$p->{name}.json";
    return _refuse( 'not-found', 'No such form', audit_detail => 'not-found: no such form' ) unless -e $path;
    return _refuse( 'not-saved', 'The form could not be removed.', audit_detail => 'not-saved: form' ) unless unlink $path;
    return { ok => 1, name => $p->{name}, deleted => JSON::PP::true, audit_target => $p->{name} };
}

1;

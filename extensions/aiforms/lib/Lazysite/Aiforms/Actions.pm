package Lazysite::Aiforms::Actions;

# SM1578: THE AI FORMS EXTENSION'S CONTROL-API ACTIONS AND MCP TOOLS, as core runs
# them (Lazysite::Extensions::Hooks::call_hook loads this module from the payload
# lib, only while the extension is on, and calls the function as
# function( \%params, \%ctx )).
#
# WHO THE CALLER IS COMES FROM THE DOOR, NEVER FROM THE ARGUMENTS. ctx carries
# the verified account (user), its capabilities (caps) and its real groups
# (groups). A form is reached through a group the form names; a caller outside
# the group is told the form does not exist, in the words used for a name that
# is not there, so form names cannot be found by asking.
#
# NOTHING DIES WITH A VALUE IN ITS MESSAGE. The door writes a handler's death to
# the error log with its text; every check here answers a refusal instead.
use strict;
use warnings;
use Lazysite::Aiforms::Store ();

sub _lz {
    my ($ctx) = @_;
    return Lazysite::Aiforms::Store::lz( $ctx->{docroot} );
}

sub _refuse {
    my ( $kind, $error, %more ) = @_;
    return { ok => 0, kind => $kind, error => $error, %more };
}

# One answer for "no such form", whether the name is not a form or the caller is
# not in its group.
sub _no_form {
    my ($name) = @_;
    my $shown = defined $name && !ref $name ? substr( $name, 0, 60 ) : '';
    $shown =~ s/[^A-Za-z0-9._-]/?/g;
    return _refuse( 'not-found', "No such form: $shown", audit_detail => 'not-found: no such form' );
}

# The form, when the caller may use it: ( $form ) or ( undef, $refusal ).
sub _form_for {
    my ( $ctx, $name ) = @_;
    return ( undef, _no_form($name) ) unless Lazysite::Aiforms::Store::valid_name($name);
    my ( $form, $st ) = Lazysite::Aiforms::Store::read_form( _lz($ctx), $name );
    if ( !$form && $st eq 'unreadable' ) {
        return ( undef,
            _refuse( 'cannot-tell', 'This form cannot be read just now; tell the operator.', audit_detail => 'cannot-tell: form unreadable' ) );
    }
    return ( undef, _no_form($name) ) unless $form && Lazysite::Aiforms::Store::form_open_to( $form, $ctx->{groups} );
    return ($form);
}

# What of a field the caller's AI is told: named, copied one by one, so a key
# added to a definition later is never shown by accident.
sub _field_view {
    my ($f) = @_;
    return {
        ( map { defined $f->{$_} && !ref $f->{$_} ? ( $_ => $f->{$_} ) : () } qw(name label type required max ask) ),
        ( ref $f->{choices} eq 'ARRAY' ? ( choices => [ grep { defined && !ref } @{ $f->{choices} } ] ) : () ),
    };
}

sub _fields_view {
    my ($list) = @_;
    return [ map { _field_view($_) } grep { ref $_ eq 'HASH' } @{ ref $list eq 'ARRAY' ? $list : [] } ];
}

# aiforms_list_forms: the forms the caller may use - name, title, one-line purpose.
sub list_forms {
    my ( $p,     $ctx ) = @_;
    my ( $forms, $bad ) = Lazysite::Aiforms::Store::all_forms( _lz($ctx) );
    my @out = map {
        { name => $_->{name},
            title => $_->{title} // $_->{name},
            purpose => $_->{purpose} // $_->{title} // $_->{name},
        }
    } grep { Lazysite::Aiforms::Store::form_open_to( $_, $ctx->{groups} ) } @$forms;
    return { ok => 1, forms => \@out, count => scalar @out };
}

# aiforms_get_form { form }: the instructions and the fields, in two parts - the
# person's report, and what the AI is asked of its own experience.
sub get_form {
    my ( $p,    $ctx )     = @_;
    my ( $form, $refusal ) = _form_for( $ctx, $p->{form} );
    return $refusal unless $form;
    my $agent_fields = _fields_view( $form->{agent_fields} );
    return {
        ok   => 1,
        form => {
            name         => $form->{name},
            title        => $form->{title}        // $form->{name},
            rev          => $form->{rev}          // 1,
            instructions => $form->{instructions} // '',
            fields       => _fields_view( $form->{fields} ),
            ( @$agent_fields
                ? ( agent => { instructions => $form->{agent_instructions} // '', fields => $agent_fields } )
                : () ),
        },
    };
}

# aiforms_form_list: for staff, every form with who may use it and how many
# fields it has.
sub form_list {
    my ( $p,     $ctx ) = @_;
    my ( $forms, $bad ) = Lazysite::Aiforms::Store::all_forms( _lz($ctx) );
    my @out = map {
        { name => $_->{name},
            title => $_->{title} // $_->{name},
            rev   => $_->{rev}   // 1,
            groups => [ grep { defined && !ref } @{ ref $_->{groups} eq 'ARRAY' ? $_->{groups} : [] } ],
            fields => scalar @{ ref $_->{fields} eq 'ARRAY' ? $_->{fields} : [] },
        }
    } @$forms;
    return { ok => 1, forms => \@out, count => scalar @out, ( $bad ? ( unreadable => $bad ) : () ) };
}

1;

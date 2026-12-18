package Lazysite::Aiforms::Store;

# SM1578: THE AI FORMS EXTENSION'S STORE, under lazysite/aiforms/ and nowhere else.
#
#   lazysite/aiforms/forms/<name>.json      one form definition
#
# A file per form, read whole. The extension declares no `storage`, so a site
# package never carries this directory to another site (the reason payments gives
# for its own store): what a person's AI reported is that site's, not the
# package's. Nothing here is served by the web server: lazysite/ is not.
#
# A READER NEVER TURNS AN UNOPENABLE FILE INTO AN EMPTY ANSWER IN SILENCE
# (lint 121's rule, kept here although the lint reads core's lib): a file that
# exists and cannot be opened is `unreadable` and says so in the event log, and
# a file that is not a form is `unreadable` too. Only an absent file is `absent`.
use strict;
use warnings;
use File::Path      qw(make_path);
use JSON::PP        ();
use Lazysite::Paths ();
use Lazysite::Util  qw(cannot_read write_private_atomic secure_write_perms);

my $NAME = qr/\A[a-z][a-z0-9-]{0,39}\z/;

sub valid_name { my ($n) = @_; return defined $n && !ref $n && $n =~ $NAME ? 1 : 0 }

sub lz { my ($docroot) = @_; return Lazysite::Paths::lazysite_dir($docroot) }

sub root      { my ($lz) = @_; return "$lz/aiforms" }
sub forms_dir { my ($lz) = @_; return root($lz) . '/forms' }

sub mkdir_private {
    my ($dir) = @_;
    return 1 if -d $dir;
    my $old = umask 007;
    my $ok  = eval { make_path( $dir, { mode => 0770 } ); 1 };
    umask $old;
    return $ok && -d $dir ? 1 : 0;
}

# ---- the forms --------------------------------------------------------------

# ( $form, 'ok' ), ( undef, 'absent' ) or ( undef, 'unreadable' ). A name that is
# not a form name names nothing.
sub read_form {
    my ( $lz, $name ) = @_;
    return ( undef, 'absent' ) unless valid_name($name);
    my $f = forms_dir($lz) . "/$name.json";
    my $fh;
    unless ( open $fh, '<:raw', $f ) {
        return ( undef, 'absent' ) if $!{ENOENT};
        cannot_read( 'an AI form definition', $f );
        return ( undef, 'unreadable' );
    }
    local $/;
    my $raw = <$fh>;
    close $fh;
    my $form = defined $raw ? eval { JSON::PP->new->decode($raw) } : undef;
    return ( undef, 'unreadable' ) unless ref $form eq 'HASH' && ( $form->{name} // '' ) eq $name;
    return ( $form, 'ok' );
}

# Every form on the site, by name: ( \@forms, $unreadable_count ).
sub all_forms {
    my ($lz) = @_;
    my $dir = forms_dir($lz);
    my $dh;
    unless ( opendir $dh, $dir ) {
        cannot_read( 'the AI forms directory', $dir );
        return ( [], $!{ENOENT} ? 0 : 1 );
    }
    my ( @forms, $bad );
    for my $f ( sort readdir $dh ) {
        next unless $f =~ /\A([a-z][a-z0-9-]{0,39})\.json\z/;
        my ( $form, $st ) = read_form( $lz, $1 );
        if ($form) { push @forms, $form }
        else       { $bad++ }
    }
    closedir $dh;
    return ( \@forms, $bad // 0 );
}

# 1 when the caller's groups include one the form names. A form that names none
# is no one's: a form is reached through a group, never by default.
sub form_open_to {
    my ( $form, $groups ) = @_;
    return 0 unless ref $form eq 'HASH' && ref $form->{groups} eq 'ARRAY' && ref $groups eq 'ARRAY';
    my %mine = map { $_ => 1 } grep { defined && !ref } @$groups;
    return ( grep { defined && !ref && $mine{$_} } @{ $form->{groups} } ) ? 1 : 0;
}

# Write one form, whole and atomic. ( 1, '' ) or ( 0, why ).
sub write_form {
    my ( $lz, $form ) = @_;
    return ( 0, 'not a form name' ) unless ref $form eq 'HASH' && valid_name( $form->{name} );
    my $dir = forms_dir($lz);
    return ( 0, 'the forms directory cannot be made' ) unless mkdir_private($dir);
    my $path = "$dir/$form->{name}.json";
    my ( $ok, $why ) = write_private_atomic( $path, JSON::PP->new->canonical->encode($form) . "\n", 0660 );
    secure_write_perms( $path, 0660 ) if $ok;
    return ( $ok, $why );
}

1;

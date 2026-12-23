package StoreOpenCount;
# SM1628: loaded into tools/lazysite-users.pl with -MStoreOpenCount. Counts how many times
# the process opens each store file of the account system (lazysite/auth/users,
# user-settings.json, groups, groups-settings.json), and writes the counts as JSON to the file
# named by SM1628_OPEN_COUNT when the process ends. A count of file opens does not depend on
# how fast the host is, which is why t/unit/users/1617 and 1628 bound the Users page with it
# and not with a clock.
use strict;
use warnings;
use Symbol ();

my %n;

BEGIN {
    no warnings 'once';
    *CORE::GLOBAL::open = sub (*;$@) {
        my ( undef, $mode, @args ) = @_;
        if ( @args && defined $args[0] && !ref $args[0]
            && $args[0] =~ m{/lazysite/auth/(users|user-settings\.json|groups|groups-settings\.json)\z} )
        {
            $n{$1}++;
        }
     # a lexical or a glob is opened in place (the caller's variable is $_[0]); a bareword
     # arrives as a name, which belongs to the caller's package
        if ( !defined $_[0] || ref $_[0] || ref \$_[0] eq 'GLOB' ) {
            return @args ? CORE::open( $_[0], $mode, @args ) : CORE::open( $_[0], $mode );
        }
        my $h = Symbol::qualify_to_ref( $_[0], scalar caller );
        return @args ? CORE::open( $h, $mode, @args ) : CORE::open( $h, $mode );
    };
}

END {
    local $?;
    my $f = $ENV{SM1628_OPEN_COUNT} or return;
    require JSON::PP;
    if ( CORE::open( my $fh, '>', $f ) ) { print {$fh} JSON::PP::encode_json( \%n ); close $fh }
}

1;

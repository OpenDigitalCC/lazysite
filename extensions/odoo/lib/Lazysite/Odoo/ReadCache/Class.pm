package Lazysite::Odoo::ReadCache::Class;

# SM1513 (ruling 327, ruling 373; plan section 4.2, 4.4 and 4.6): THE CLASSES OF THE SHOP READ CACHE,
# their lifetimes and the site's settings that change them.
#
# A binding is cached only when its definition names a class (`cache: price,stock`). There are three:
#
#   product   name, description, images, category      ruling 327 default 3600 seconds
#   price     a price on a list or a product page      ruling 327 default  600 seconds
#   stock     a stock STATUS, never a count            ruling 327 default  300 seconds
#
# (A fourth category, `orders`, is the basket's cached copy and never a class of a read: it is a
# purge category, and its generation is shared with Lazysite::Odoo::Basket::Copy.)
#
# THE SETTINGS, in lazysite/odoo.conf, each blank for its default:
#
#   readcache               0 or 1, default 1: 0 makes every read live (a binding that names a class
#                           is then neither looked up nor stored). 1 is inert until a binding names a class.
#   readcache_ttl_product   whole seconds, default 3600; 0 turns the class off (a binding naming it is live)
#   readcache_ttl_price     whole seconds, default 600
#   readcache_ttl_stock     whole seconds, default 300
#   readcache_max_mb        most megabytes held, default 200 (OOM's own data cache default)
#   readcache_max_entries   most entries held; PROVISIONAL default 5000 until SM1516 measures it
#
# Nothing here reads a file but odoo.conf, and nothing holds state between calls.
use strict;
use warnings;

our @CLASSES        = qw(product price stock);
our %DEFAULT_TTL    = ( product => 3600, price => 600, stock => 300 );
our $DEFAULT_MAX_MB = 200;
our $DEFAULT_MAX_ENTRIES = 5000; # PROVISIONAL (ruling 373 item 9): set from SM1516's measurement
our $TTL_CEILING         = 31 * 86400;
our @KEYS = qw(readcache readcache_ttl_product readcache_ttl_price readcache_ttl_stock readcache_max_mb readcache_max_entries);

my %CLASS = map { $_ => 1 } @CLASSES;

sub is_class { my ($c) = @_; return defined $c && !ref $c && $CLASS{$c} ? 1 : 0 }

# parse_list( 'price, stock' ) -> ( \@sorted_unique, '' ) or ( undef, why ). Blank is no class.
sub parse_list {
    my ($text) = @_;
    $text = '' unless defined $text;
    return ( [], '' ) if ref $text eq 'ARRAY' && !@$text;
    my @in = ref $text eq 'ARRAY' ? @$text : split /\s*,\s*/, $text =~ s/\A\s+|\s+\z//gr;
    my %seen;
    for my $c ( grep { defined && length } @in ) {
        return ( undef, "cache: '$c' is not a class (product, price or stock)" ) unless is_class($c);
        $seen{$c} = 1;
    }
    return ( [ grep { $seen{$_} } @CLASSES ], '' );
}

# settings( \%kv [, \%line_of_key] ) -> { on, ttl => {class => seconds}, max_mb, max_entries, problems => [ {key,why,line} ] }
# A value the cache would not take is a problem naming its key and line, and the default is used.
sub settings {
    my ( $kv, $lines ) = @_;
    $kv    = {} unless ref $kv eq 'HASH';
    $lines = {} unless ref $lines eq 'HASH';
    my %s = ( on => 1, ttl => {%DEFAULT_TTL}, max_mb => $DEFAULT_MAX_MB, max_entries => $DEFAULT_MAX_ENTRIES, problems => [] );
    my $bad = sub { my ( $k, $why ) = @_; push @{ $s{problems} }, { key => $k, why => $why, line => $lines->{$k} } };
    for my $k (@KEYS) {
        next unless defined $kv->{$k};
        my $v = $kv->{$k};
        $v =~ s/\A\s+|\s+\z//g;
        next unless length $v;
        if ( $k eq 'readcache' ) {
            if ( $v =~ /\A[01]\z/ ) { $s{on} = $v + 0 }
            else                    { $bad->( $k, "'$v' is not 0 or 1" ) }
        }
        elsif ( $k =~ /\Areadcache_ttl_(product|price|stock)\z/ ) {
            my $class = $1;
            if ( $v !~ /\A\d{1,9}\z/ ) { $bad->( $k, "'$v' is not a whole number of seconds" ) }
            elsif ( $v > $TTL_CEILING ) { $bad->( $k, "$v is more than $TTL_CEILING seconds (31 days)" ) }
            else                        { $s{ttl}{$class} = $v + 0 }
        }
        elsif ( $k eq 'readcache_max_mb' ) {
            if ( $v =~ /\A[1-9]\d{0,5}\z/ ) { $s{max_mb} = $v + 0 }
            else { $bad->( $k, "'$v' is not a whole number of megabytes above 0" ) }
        }
        elsif ( $k eq 'readcache_max_entries' ) {
            if ( $v =~ /\A[1-9]\d{0,8}\z/ ) { $s{max_entries} = $v + 0 }
            else { $bad->( $k, "'$v' is not a whole number of entries above 0" ) }
        }
    }
    return \%s;
}

# The settings of a site's lazysite directory, read from odoo.conf as the engine reads it
# ("key: value", # for a comment). A file that is not there or cannot be read gives the defaults:
# the engine's own connection() refuses a call whose odoo.conf it cannot read, so no read is
# served from the cache on a site whose configuration is broken.
sub settings_from_file {
    my ($lz) = @_;
    my ( %kv, %line );
    my $path = "$lz/odoo.conf";
    if ( open my $fh, '<:utf8', $path ) {
        while ( my $l = <$fh> ) {
            chomp $l;
            $l =~ s/^\s+|\s+$//g;
            next if $l =~ /^#/ || !length $l;
            my ( $k, $v ) = split /\s*:\s*/, $l, 2;
            next unless defined $k && length $k;
            $kv{$k}   = $v // '';
            $line{$k} = $.;
        }
        close $fh;
    }
    return settings( \%kv, \%line );
}

# The seconds an entry naming these classes lives: the SHORTEST of their lifetimes (a mixed answer is never
# staler than its freshest class), or 0 when the cache is off or any named class is off.
sub lifetime {
    my ( $set, $names ) = @_;
    return 0 unless $set->{on} && ref $names eq 'ARRAY' && @$names;
    my $min;
    for my $c (@$names) {
        my $t = $set->{ttl}{$c};
        return 0 unless $t;
        $min = $t if !defined $min || $t < $min;
    }
    return $min;
}

1;

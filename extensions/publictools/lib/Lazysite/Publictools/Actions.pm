package Lazysite::Publictools::Actions;

# SM1662 step 3: THE PUBLIC TOOLS EXTENSION'S FIVE READ TOOLS, as core runs them
# (Lazysite::Extensions::Hooks::call_hook loads this module from the payload lib,
# only while the extension is on, and calls the function as
# function( \%params, \%ctx )).
#
# THESE TOOLS ANSWER FOR A VISITOR WITH NO ACCOUNT, WHOEVER ASKS. A verified
# account may call them too, and then ctx carries its user; nothing here reads it,
# its groups or its capabilities. The answer is what the web face shows an
# anonymous browser, so an account that holds rights to a gated page is answered
# exactly as the public is: the page is not found.
#
# THE EXTENSION HOLDS NO RULE ABOUT WHAT IS PUBLIC. A page is read by asking the
# site's own engine for it as an anonymous browser would (Lazysite::Publictools::
# Child); anything but a 200 is "no such page", with no reason and no difference
# between absent, needs sign-in, payment, draft, address rule or ACL rule. A table
# is readable when Lazysite::Data::Access::may_read says so for a caller with no
# user and no groups, which is what a page binding asks.
#
# NOTHING DIES WITH A VALUE IN ITS MESSAGE and nothing here logs: the door writes a
# handler's death to the error log, and what a caller sent is not its business.
# Every refusal is a fixed sentence that does not repeat an argument.
#
# EVERY ANSWER IS BOUNDED: hits, rows, tables, characters and bytes are cut at a
# stated number, and an answer that was cut says so.
use strict;
use warnings;
use Encode                         ();
use JSON::PP                       ();
use Lazysite::Paths                ();
use Lazysite::Publictools::Child   ();
use Lazysite::Publictools::Config  ();
use Lazysite::Util                 ();

my $MAX_HITS       = 20;     # the engine's own cap on a search (SEARCH_MAX_HITS)
my $MAX_Q_CHARS    = 200;    # and its limits on the words asked (SEARCH_MAX_CHARS, _TERMS)
my $MAX_Q_TERMS    = 8;
my $MAX_PAGE_CHARS = 200;    # a page address
my $MAX_TABLES     = 100;
my $MAX_CELL       = 500;    # characters of one cell
my $MAX_ROWS_BYTES = 100_000;    # what one table read carries, over all its rows

sub _refuse {
    my ( $kind, $error, %more ) = @_;
    return { ok => 0, kind => $kind, error => $error, %more };
}

# The one answer for a page that cannot be read, whatever the reason.
sub _no_page  { return _refuse( 'not-found', 'There is no such page.' ) }
sub _no_table { return _refuse( 'not-found', 'There is no such table.' ) }

sub _bad { my ($what) = @_; return _refuse( 'invalid', $what ) }

# ( \%config ) or ( undef, $refusal ).
sub _config {
    my ($ctx) = @_;
    my ( $c, $why ) = Lazysite::Publictools::Config::load( Lazysite::Paths::lazysite_dir( $ctx->{docroot} ) );
    return ($c) if $c;
    return ( undef, _refuse( 'cannot-tell', 'The public tools are misconfigured on this site; tell the operator.' ) );
}

# What the engine's refusal to answer in time or in bounds says. Never a value.
sub _child_refusal {
    my ($r) = @_;
    return _refuse( 'unavailable', 'The site did not answer in time. Try again in a little while.', retryable => 1 )
        if ( $r->{why} // '' ) eq 'timeout';
    return _refuse( 'unavailable', 'The site cannot answer this just now.', retryable => 0 );
}

sub _too_large { return _refuse( 'too-large', 'The answer is larger than this tool reads.', retryable => 0 ) }

sub _ask {
    my ( $ctx, $cfg, %o ) = @_;
    return Lazysite::Publictools::Child::request(
        docroot   => $ctx->{docroot},
        addr      => $ctx->{ip},
        seconds   => $cfg->{publictools_child_seconds},
        max_bytes => $cfg->{publictools_output_kb} * 1024,
        %o,
    );
}

# --- text helpers --------------------------------------------------------------

sub _chars {
    my ($bytes) = @_;
    return Encode::decode( 'UTF-8', $bytes // '' );
}

sub _clean {
    my ( $s, $max ) = @_;
    $s = '' unless defined $s;
    $s =~ s/[\p{Cc}\p{Cf}\x{2028}\x{2029}]+/ /g;
    $s =~ s/\s+/ /g;
    $s =~ s/\A\s+|\s+\z//g;
    $s = substr( $s, 0, $max ) if length $s > $max;
    return $s;
}

my %ENT = ( amp => '&', lt => '<', gt => '>', quot => '"', apos => "'" );

sub _plain {
    my ( $html, $max ) = @_;
    $html = '' unless defined $html;
    $html =~ s/<[^>]*>//g;
    $html =~ s{&(?:(amp|lt|gt|quot|apos)|\#x([0-9A-Fa-f]{1,6})|\#([0-9]{1,7}));}{
        defined $1 ? $ENT{$1} : do { my $n = defined $2 ? hex $2 : $3; $n > 0 && $n < 0x110000 ? chr $n : ' ' }
    }gex;
    return _clean( $html, $max );
}

sub _encode_query {
    my ($chars) = @_;
    my $bytes = Encode::encode( 'UTF-8', $chars );
    $bytes =~ s/([^A-Za-z0-9\-._~])/sprintf '%%%02X', ord $1/ge;
    return $bytes;
}

sub _whole_number {
    my ( $v, $lo, $hi ) = @_;
    return undef unless defined $v && !ref $v && $v =~ /\A[0-9]{1,9}\z/;
    return undef if $v < $lo || $v > $hi;
    return 0 + $v;
}

# --- publictools_search ------------------------------------------------------------

sub search {
    my ( $p, $ctx ) = @_;
    my $q = $p->{q};
    return _bad('q must be a text of search words.') unless defined $q && !ref $q;
    $q =~ s/\A\s+|\s+\z//g;
    return _bad("q must be from 1 to $MAX_Q_CHARS characters.") unless length $q && length $q <= $MAX_Q_CHARS;
    return _bad('q must not hold a control character.') if $q =~ /[\p{Cc}\p{Cf}\x{2028}\x{2029}]/;
    my @words = split /\s+/, $q;
    return _bad("q must be at most $MAX_Q_TERMS words.") if @words > $MAX_Q_TERMS;

    my ( $cfg, $bad ) = _config($ctx);
    return $bad unless $cfg;
    my $r = _ask( $ctx, $cfg, path => '/search-results', query => 'q=' . _encode_query($q) );
    return _child_refusal($r) unless $r->{ok};
    return _refuse( 'not-found', 'Search is not available on this site.' ) unless $r->{status} == 200;
    return _too_large() if $r->{oversize};

    my $html = _chars( $r->{body} );
    my @hits;
    while ( $html =~ m{<article class="search-result">(.*?)</article>}sg ) {
        my $a = $1;
        $a =~ m{<h2>\s*<a href="([^"]*)">(.*?)</a>\s*</h2>}s or next;
        my ( $href, $title ) = ( _plain( $1, 300 ), _plain( $2, 200 ) );
        next unless $href =~ m{\A/(?!/)[^\s]*\z};
        my ($sub) = $a =~ m{<p class="search-subtitle">(.*?)</p>}s;
        my ($ex)  = $a =~ m{<p class="search-excerpt">(.*?)</p>}s;
        my ($dt)  = $a =~ m{<time class="search-date">(.*?)</time>}s;
        my $desc = length( _plain( $ex, 400 ) ) ? _plain( $ex, 400 ) : _plain( $sub, 400 );
        push @hits, { address => $href, title => $title, description => $desc, date => _plain( $dt, 40 ) };
        last if @hits >= $MAX_HITS;
    }
    return { ok => 1, hits => \@hits, count => scalar @hits };
}

# --- publictools_read_page ----------------------------------------------------------

# The page's request path from the address a caller gave, or undef. A site-relative
# path of safe characters: no scheme, host, query, fragment, `..`, dot segment,
# NUL or control character, bounded. It never becomes a file path here.
sub _page_path {
    my ($page) = @_;
    return undef unless defined $page && !ref $page;
    return undef if length $page > $MAX_PAGE_CHARS;
    return undef if $page =~ /\.\./;
    return undef unless $page =~ m{\A/[A-Za-z0-9_~./-]*\z} || $page =~ m{\A[A-Za-z0-9_~][A-Za-z0-9_~./-]*\z};
    $page = "/$page" unless $page =~ m{\A/};
    return '/' if $page eq '/';
    return undef if $page =~ m{//} || $page =~ m{/\z};
    for my $seg ( split m{/}, $page ) {
        next unless length $seg;
        return undef if $seg =~ /\A\./;
    }

    # The source alternate is asked by adding .md; a name that already ends in an
    # extension the engine reads as a page's own is not a page address.
    return undef if $page =~ /\.(?:md|html|url)\z/i;
    return $page;
}

sub read_page {
    my ( $p, $ctx ) = @_;
    my $page = _page_path( $p->{page} );
    return _bad('page must be a site-relative address such as /about, with no query, no .. and no scheme.') unless defined $page;

    my ( $cfg, $bad ) = _config($ctx);
    return $bad unless $cfg;
    my $r = _ask( $ctx, $cfg, path => ( $page eq '/' ? '/index.md' : "$page.md" ), query => '' );
    return _child_refusal($r) unless $r->{ok};
    return _no_page() unless $r->{status} == 200 && ( $r->{headers}{'content-type'} // '' ) =~ m{\Atext/markdown\b}i;
    return _too_large() if $r->{oversize};

    my $text = _chars( $r->{body} );
    my %k;
    if ( $text =~ s/\A---\n(.*?)\n---\n//s ) {
        my $fm = $1;
        for my $line ( split /\n/, $fm ) {
            next unless $line =~ /\A(title|subtitle|date|author):\s*"(.*)"\z/;
            my ( $key, $v ) = ( $1, $2 );
            $v =~ s/\\(["\\])/$1/g;
            $k{$key} = _clean( $v, 300 );
        }
    }
    $text =~ s/\A\s+//;
    $text =~ s/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]//g;
    my $cut = 0;
    if ( length $text > $cfg->{publictools_page_chars} ) {
        $text = substr( $text, 0, $cfg->{publictools_page_chars} );
        $cut  = 1;
    }
    return {
        ok        => 1,
        address   => $page,
        title     => $k{title}    // '',
        subtitle  => $k{subtitle} // '',
        date      => $k{date}     // '',
        author    => $k{author}   // '',
        text      => $text,
        truncated => $cut ? JSON::PP::true() : JSON::PP::false(),
    };
}

# --- tables ---------------------------------------------------------------------------

# A table's descriptor when this caller may read it, else undef. The caller has no
# user and no groups: what a page binding is asked of a visitor. Needs the data
# extension on, as a page's binding does.
sub _readable_table {
    my ( $ctx, $name ) = @_;
    return undef unless defined $name && !ref $name && $name =~ /\A[a-z][a-z0-9_]{0,63}\z/;
    my $lz = Lazysite::Paths::lazysite_dir( $ctx->{docroot} );
    require Lazysite::Extensions::Hooks;
    return undef unless Lazysite::Extensions::Hooks::enabled_keys($lz)->{'extensions/data.pl'};
    return undef unless eval { require Lazysite::Data::Tables; require Lazysite::Data::Access; 1 };
    my $d = Lazysite::Data::Tables::load_table( $ctx->{docroot}, $name );
    return undef unless ref $d eq 'HASH' && $d->{ok};
    return undef unless Lazysite::Data::Access::may_read( $ctx->{docroot}, $d, { user => '', groups => [] } );
    return $d;
}

sub _columns {
    my ($d) = @_;
    return [ sort keys %{ ref $d->{fields} eq 'HASH' ? $d->{fields} : {} } ];
}

sub list_tables {
    my ( $p, $ctx ) = @_;
    my @out;
    my $lz = Lazysite::Paths::lazysite_dir( $ctx->{docroot} );
    require Lazysite::Extensions::Hooks;
    if ( Lazysite::Extensions::Hooks::enabled_keys($lz)->{'extensions/data.pl'} && eval { require Lazysite::Data::Tables; 1 } ) {
        for my $name ( @{ Lazysite::Data::Tables::list_tables( $ctx->{docroot} ) } ) {
            my $d = _readable_table( $ctx, $name ) or next;
            push @out, { name => $name, columns => _columns($d) };
            last if @out >= $MAX_TABLES;
        }
    }
    return { ok => 1, tables => \@out, count => scalar @out };
}

sub read_table {
    my ( $p, $ctx ) = @_;
    my ( $cfg, $bad ) = _config($ctx);
    return $bad unless $cfg;
    my $max = $cfg->{publictools_rows};
    my $limit = defined $p->{limit} ? _whole_number( $p->{limit}, 1, $max ) : ( $max < 20 ? $max : 20 );
    return _bad("limit must be a whole number from 1 to $max.") unless defined $limit;
    my $offset = defined $p->{offset} ? _whole_number( $p->{offset}, 0, 1_000_000 ) : 0;
    return _bad('offset must be a whole number from 0 to 1000000.') unless defined $offset;

    my $d = _readable_table( $ctx, $p->{table} ) or return _no_table();
    my $ask = $limit + 1;
    my $r = Lazysite::Data::Tables::resolve_binding( $ctx->{docroot}, "$d->{table}(limit=$ask,offset=$offset)",
        { user => '', groups => [] } );
    return _no_table() if ref $r eq 'HASH' && !$r->{ok} && ( $r->{kind} // '' ) eq 'no_such_table';
    return _refuse( 'unavailable', 'This table cannot be read just now.', retryable => 0 ) unless ref $r eq 'HASH' && $r->{ok};

    my @cols = @{ _columns($d) };
    my @rows = @{ ref $r->{rows} eq 'ARRAY' ? $r->{rows} : [] };
    my $more = @rows > $limit ? 1 : 0;
    splice @rows, $limit if @rows > $limit;
    my ( @out, $bytes );
    $bytes = 0;
    for my $row (@rows) {
        my %cell;
        for my $c (@cols) {
            my $v = ref $row eq 'HASH' ? $row->{$c} : undef;
            $cell{$c} = ( defined $v && !ref $v ) ? _clean_cell($v) : undef;
        }
        my $size = length JSON::PP->new->canonical->encode( \%cell );
        if ( $bytes + $size > $MAX_ROWS_BYTES ) { $more = 1; last }
        $bytes += $size;
        push @out, \%cell;
    }
    return {
        ok      => 1,
        table   => $d->{table},
        columns => \@cols,
        rows    => \@out,
        limit   => $limit,
        offset  => $offset,
        more    => $more ? JSON::PP::true() : JSON::PP::false(),
    };
}

sub _clean_cell {
    my ($v) = @_;
    return $v if $v =~ /\A-?[0-9]{1,15}(?:\.[0-9]{1,10})?\z/;
    $v =~ s/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]//g;
    $v = substr( $v, 0, $MAX_CELL ) if length $v > $MAX_CELL;
    return $v;
}

# --- publictools_site -------------------------------------------------------------------

sub site {
    my ( $p, $ctx ) = @_;
    my $lz = Lazysite::Paths::lazysite_dir( $ctx->{docroot} );
    my $text = '';
    if ( open my $fh, '<:utf8', "$lz/lazysite.conf" ) {    # the site's own config, not a store
        local $/;
        $text = <$fh> // '';
        close $fh;
    }
    my %conf = map { ( $_ => ( Lazysite::Util::conf_text_value( $text, $_ ) // '' ) ) }
        qw(site_name site_type site_address site_phone site_email site_hours site_url);

    # The address as the processor expands it: a conf value that holds a template
    # is expanded only when the request can complete it.
    my $url = $conf{site_url};
    $url = Lazysite::Util::env_interpolation_complete($url) ? Lazysite::Util::interpolate_env($url) : '' if length $url;
    $url =~ s{/+\z}{};
    $url = '' unless $url =~ m{\Ahttps?://}i;

    # The organisation entry as the page's JSON-LD carries it: only when the site
    # states a detail beyond its name (_organisation_entry in the processor).
    my $org;
    my @detail = qw(site_type site_address site_phone site_email site_hours);
    if ( grep { length $conf{$_} } @detail ) {
        my %site = map { ( $_ => $conf{$_} ) } ( 'site_name', @detail );
        $site{site_url} = $url;
        require Lazysite::Extensions::Hooks;
        delete $site{site_hours} unless Lazysite::Extensions::Hooks::enabled_keys($lz)->{'extensions/data.pl'};
        ($org) = eval { require Lazysite::Data::StructuredData; Lazysite::Data::StructuredData::organisation( $ctx->{docroot}, \%site ) };
    }
    return { ok => 1, organisation => $org, site_url => $url };
}

1;

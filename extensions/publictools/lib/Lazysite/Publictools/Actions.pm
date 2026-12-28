package Lazysite::Publictools::Actions;

# SM1662 steps 3 and 4: THE PUBLIC TOOLS EXTENSION'S FIVE READ TOOLS AND ITS ONE FORM TOOL, as core runs them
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
use Encode                        ();
use JSON::PP                      ();
use Lazysite::Paths               ();
use Lazysite::Publictools::Child  ();
use Lazysite::Publictools::Config ();
use Lazysite::Util                ();
use Time::HiRes                   ();

my $MAX_HITS       = 20;    # the engine's own cap on a search (SEARCH_MAX_HITS)
my $MAX_Q_CHARS    = 200;   # and its limits on the words asked (SEARCH_MAX_CHARS, _TERMS)
my $MAX_Q_TERMS    = 8;
my $MAX_PAGE_CHARS = 200;   # a page address
my $MAX_TABLES     = 100;
my $MAX_CELL       = 500;   # characters of one cell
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
    return '/'   if $page eq '/';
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
    my ( $p,   $ctx ) = @_;
    my ( $cfg, $bad ) = _config($ctx);
    return $bad unless $cfg;
    my $max = $cfg->{publictools_rows};
    my $limit = defined $p->{limit} ? _whole_number( $p->{limit}, 1, $max ) : ( $max < 20 ? $max : 20 );
    return _bad("limit must be a whole number from 1 to $max.") unless defined $limit;
    my $offset = defined $p->{offset} ? _whole_number( $p->{offset}, 0, 1_000_000 ) : 0;
    return _bad('offset must be a whole number from 0 to 1000000.') unless defined $offset;

    my $d   = _readable_table( $ctx, $p->{table} ) or return _no_table();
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
    my $lz   = Lazysite::Paths::lazysite_dir( $ctx->{docroot} );
    my $text = '';
    if ( open my $fh, '<:utf8', "$lz/lazysite.conf" ) { # the site's own config, not a store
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

# --- publictools_submit_form (step 4) -----------------------------------------------------
#
# A BROWSER'S TWO REQUESTS, MADE BY THE TOOL. A visitor's browser GETs the page that holds a
# form (the engine mints the form's time token into it) and POSTs the fields to the form
# handler. The tool does the same, as children (Lazysite::Publictools::Child): it asks the
# engine for the RENDERED page as an anonymous browser would, reads the form's hidden
# protocol fields and its action out of the HTML it gets back, waits out the handler's
# three seconds floor, and POSTs the protocol fields exactly as the page gave them with the
# caller's fields. The form handler is NOT changed and applies every rule it applies to a
# browser: the honeypot, the token, maintenance, the rate limit per form and address, the
# form's own validation, the spam assessment, the confirmation hold, the delivery.
#
# WHAT THE TOOL ADDS IS ONLY WHAT NARROWS IT. The operator lists the forms offered (a form
# that is not listed is answered as a page that does not exist); the caller cannot set a
# name that begins with an underscore (the protocol is the page's); the action must be the
# site's own handler path; no cookie and no identity reach the handler, so no waiver and no
# actor; and the answer is one of a small fixed set, never the handler's raw output.

my $MAX_FIELDS      = 50;
my $MAX_FIELD_NAME  = 64;
my $MAX_FIELD_VALUE = 5000;      # characters of one value
my $MAX_FIELDS_ALL  = 50_000;    # characters of every name and value together
my $MAX_SAID        = 300;       # characters of a handler's sentence passed on
my $HANDLER_PATH    = '/cgi-bin/form-handler.pl';
my $FLOOR_SECONDS = 3;   # the handler refuses a token younger than this (check_timestamp)
my $FLOOR_MARGIN  = 0.15;
my $FLOOR_MAX_WAIT = 4;

my $BAD_FIELDS = 'fields must be an object of at most 50 fields, each named with letters, digits, underscore, dot or hyphen, '
    . 'not starting with an underscore, each holding a text of at most 5000 characters.';

# ( \%fields ) or ( undef ). Nothing here repeats a value.
sub _submit_fields {
    my ($f) = @_;
    return undef unless ref $f eq 'HASH';
    return undef if keys %$f > $MAX_FIELDS;
    my $all = 0;
    for my $k ( keys %$f ) {
        return undef unless length $k <= $MAX_FIELD_NAME && $k =~ /\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/;
        my $v = $f->{$k};
        return undef unless _is_text($v);
        return undef if length $v > $MAX_FIELD_VALUE;
        return undef if $v =~ /[\x00-\x08\x0B\x0C\x0E-\x1F\x7F\x{2028}\x{2029}\x{FFFE}\x{FFFF}]/x;
        return undef if $v =~ /\p{Cs}/;
        $all += length($k) + length($v);
    }
    return undef if $all > $MAX_FIELDS_ALL;
    return $f;
}

# A string the caller sent as a string: not a number, a boolean, a list or null.
sub _is_text {
    my ($v) = @_;
    return 0 unless defined $v && !ref $v;
    # JSON::PP writes a number as one and a string as a string: a value that is written as
    # anything but a string was not sent as one.
    return JSON::PP->new->encode( [$v] ) =~ /\A\["/ ? 1 : 0;
}

# The text of an HTML attribute value or a hidden input's value, as the browser reads it.
sub _unescape {
    my ($s) = @_;
    $s = '' unless defined $s;
    $s =~ s{&(?:(amp|lt|gt|quot|apos)|\#x([0-9A-Fa-f]{1,6})|\#([0-9]{1,7}));}{
        defined $1 ? $ENT{$1} : do { my $n = defined $2 ? hex $2 : $3; $n > 0 && $n < 0x110000 ? chr $n : '' }
    }gex;
    return $s;
}

sub _attrs {
    my ($tag) = @_;
    my %a;
    while ( $tag =~ / ([A-Za-z_:][A-Za-z0-9_:.-]*) \s*=\s* (?: "([^"]*)" | '([^']*)' ) /gx ) {
        $a{ lc $1 } //= _unescape( defined $2 ? $2 : $3 );
    }
    return \%a;
}

# The forms of the page that are the engine's own: those that hold the `_form` protocol
# field. The layout's search box and any other form are not what this tool submits.
sub _page_forms {
    my ($html) = @_;
    $html =~ s/<!--.*?-->//gs;
    my @forms;
    while ( $html =~ m{<form\b([^>]*)>(.*?)</form\s*>}sgi ) {
        my ( $open, $inner ) = ( $1, $2 );
        my %hidden;
        my $has = 0;
        while ( $inner =~ m{<input\b([^>]*)>}sgi ) {
            my $a = _attrs($1);
            next unless defined $a->{name};
            $has = 1 if $a->{name} eq '_form';
            next unless ( lc( $a->{type} // '' ) eq 'hidden' ) && $a->{name} =~ /\A_(?:form|page|ts|tk)\z/;
            $hidden{ $a->{name} } //= $a->{value} // '';
        }
        next unless $has;
        push @forms, { attr => _attrs($open), hidden => \%hidden };
    }
    return @forms;
}

sub _form_urlencode {
    my ($chars) = @_;
    my $bytes = Encode::encode( 'UTF-8', $chars );
    $bytes =~ s/([^A-Za-z0-9\-._~])/sprintf '%%%02X', ord $1/ge;
    return $bytes;
}

# What the handler's own table of sentences (extensions/form-handler.pl, %REFUSAL_SAID) can
# say, as the kind the tool answers. The handler's JSON carries a sentence and no code, so the
# sentence is matched WHOLE against the table's own wording (t/unit/extensions/1678 reads the
# table from the handler's source and holds this list to it, code by code). A template's
# {field}, {retry}, {unit} and {n} are the table's own slots. A sentence that matches none is
# `unavailable` and is not passed on.
my @SAID = (
    [ maintenance => 'This site is in maintenance, so the form was not sent and nothing was stored. Please try again later.', 1 ],
    [ rate => 'Too many submissions of this form from your address in the last hour. Please try again in about {retry} {unit}.', 1 ],
    [ invalid => 'Please fill in the form before submitting.',   0 ],
    [ invalid => q{The '{field}' field is required.},            0 ],
    [ invalid => q{The '{field}' field needs an email address.}, 0 ],
    [ invalid => q{The '{field}' field needs a web address.},    0 ],
    [ invalid => q{The '{field}' field needs a number.},         0 ],
    [ invalid => q{The '{field}' field is too long (limit {n} KB). Nothing was saved - shorten it and send the form again.}, 0 ],
    [ invalid => q{The '{field}' field is too long (limit {n}).},            0 ],
    [ invalid => q{The '{field}' field must be {n} or less.},                0 ],
    [ invalid => q{The '{field}' field must be {n} or more.},                0 ],
    [ invalid => q{The '{field}' field is not in the expected format.},      0 ],
    [ invalid => q{The '{field}' field must be one of the choices offered.}, 0 ],
    [ invalid => 'That email address cannot receive mail. Please check it.', 0 ],
    [ unavailable => 'This form is not accepting submissions right now. Please contact the site owner.', 0 ],
    [ unavailable =>
            'This form is not accepting submissions right now (nothing accepted the submission: its delivery is switched off or refused it - the site owner can see why in the event log). Please contact the site owner.',
        0
    ],
);

# A template as a pattern that must match a whole sentence. {field} is the first capture and
# {retry} the first capture of the rate sentence; the others are not captured.
my %SLOT = (
    '\{field\}' => '([A-Za-z0-9_.-]{1,64})',
    '\{retry\}' => '([0-9]{1,6})',
    '\{unit\}'  => '(?:minutes?)',
    '\{n\}'     => '(?:-?[0-9.]{1,30})',
);
@SAID = map {
    my ( $kind, $t, $retry ) = @{$_};
    my $q = quotemeta $t;
    $q =~ s/\Q$_\E/$SLOT{$_}/g for keys %SLOT;
    [ $kind, qr/\A$q\z/, $retry ]
} @SAID;

# The handler's refusal sentences that are the TOOL'S fault, not the caller's (the token is
# the page's): too quick, expired, and the plain "An error occurred" every token failure and
# the honeypot share. Each is answered as unavailable, retryable, in the tool's own words.
my %OUR_FAULT = map { $_ => 1 } (
    'That was too quick - please try again in a moment.',
    'This form was open too long and has expired - please reload the page and send it again.',
    'An error occurred - please try again.',
);

my $HELD_SAID = 'Thank you - we have sent a message to your email address. Open the link in it to complete your request.';

# The tool's answer for the handler's JSON answer (already decoded), bounded.
sub _handler_answer {
    my ($j) = @_;
    return _unavailable_now() unless ref $j eq 'HASH';
    if ( $j->{ok} ) {
        my $m = defined $j->{message} && !ref $j->{message} ? $j->{message} : '';
        return { ok => 1, outcome => 'held', message => 'A message was sent to the address given. Nothing is delivered until the link in it is followed.' }
            if $m eq $HELD_SAID;
        return { ok => 1, outcome => 'accepted', message => 'The form was submitted.' };
    }
    my $e = defined $j->{error} && !ref $j->{error} ? $j->{error} : '';
    $e =~ s/\A\s+|\s+\z//g;
    return _unavailable_now() if !length $e || length $e > 600;
    return _refuse( 'unavailable', 'The form could not be sent just now. Try again.', outcome => 'refused', retryable => 1 ) if $OUR_FAULT{$e};
    for my $s (@SAID) {
        my ( $kind, $re, $retry ) = @$s;
        next unless $e =~ $re;
        my $one = $1;
        my $say = _clean( $e, $MAX_SAID );
        return _refuse( $kind, $say, outcome => 'refused', retryable => $retry, retry_after => 0 + $one, retry_unit => 'minutes' ) if $kind eq 'rate';
        return _refuse( $kind, $say, outcome => 'refused', retryable => $retry, ( defined $one ? ( field => $one ) : () ) ) if $kind eq 'invalid';
        return _refuse( $kind, $say, outcome => 'refused', retryable => $retry );
    }
    return _unavailable_now();
}

sub _unavailable_now {
    return _refuse( 'unavailable', 'The site cannot take this form just now.', outcome => 'refused', retryable => 0 );
}

sub submit_form {
    my ( $p, $ctx ) = @_;
    my $page = _page_path( $p->{page} );
    return _bad('page must be a site-relative address such as /contact, with no query, no .. and no scheme.') unless defined $page;
    my $fields = _submit_fields( $p->{fields} );
    return _bad($BAD_FIELDS) unless $fields;

    my ( $cfg, $bad ) = _config($ctx);
    return $bad unless $cfg;

   # Nothing is listed, nothing is offered: the same answer as a page that does not exist.
    my %listed = map { $_ => 1 } @{ $cfg->{publictools_forms} };
    return _no_page() unless %listed;

    # SM1673: with the form handler switched off (not listed under `extensions:`,
    # the engine's own reading) the site takes no form, so every call is answered
    # as a page that does not exist and nothing is asked of the site, as the
    # handler itself answers not found.
    {
        require Lazysite::Manager::Extensions;
        no warnings 'once';
        local $Lazysite::Manager::Extensions::DOCROOT = $ctx->{docroot};
        return _no_page() unless Lazysite::Manager::Extensions::extension_enabled('extensions/form-handler.pl');
    }

    # The form handler, found as the site's own finder finds it (the dev extension dirs, a
    # shared engine, the site's extensions directory beside its docroot).
    require Lazysite::Extensions;
    my $handler = Lazysite::Extensions::locate( 'form-handler.pl', "$ctx->{docroot}/.." );
    return _unavailable_now() unless defined $handler;

   # 1. The page, as an anonymous browser asks for it. Anything but a 200 is no such page.
    my $r = _ask( $ctx, $cfg, path => $page, query => '' );
    return _child_refusal($r) unless $r->{ok};
    return _no_page() unless $r->{status} == 200 && ( $r->{headers}{'content-type'} // '' ) =~ m{\Atext/html\b}i;
    return _too_large() if $r->{oversize};

    my @forms = _page_forms( _chars( $r->{body} ) );
    return _refuse( 'no-form', 'This page holds no form.', retryable => 0 ) unless @forms;
    return _refuse( 'several-forms', 'This page holds more than one form, and this tool submits a page with one.', retryable => 0 ) if @forms > 1;
    my $form = $forms[0];
    my $h    = $form->{hidden};

    # A form that is not listed is a page that does not exist.
    my $name = $h->{_form};
    return _no_page() unless defined $name && $name =~ /\A[A-Za-z0-9_-]{1,64}\z/ && $listed{$name};

    # It must post to the site's own handler, by the path the engine writes.
    my $act = $form->{attr}{action};
    return _refuse( 'unavailable', 'This form cannot be submitted through this tool.', outcome => 'refused', retryable => 0 )
        unless defined $act && $act eq $HANDLER_PATH && lc( $form->{attr}{method} // '' ) eq 'post';
    my ( $ts, $tk ) = ( $h->{_ts}, $h->{_tk} );
    return _unavailable_now() unless defined $ts && $ts =~ /\A[0-9]{1,12}\z/ && defined $tk && $tk =~ /\A[0-9a-f]{64}\z/;

# 2. The handler refuses a token younger than its floor: wait until this one is old enough.
    my $wait = $ts + $FLOOR_SECONDS + $FLOOR_MARGIN - Time::HiRes::time();
    $wait = $FLOOR_MAX_WAIT if $wait > $FLOOR_MAX_WAIT;
    Time::HiRes::sleep($wait) if $wait > 0;

   # 3. The POST, as a browser makes it: the protocol fields as the page gave them, the
   # honeypot empty, and the caller's fields, which can name nothing that begins with `_`.
    my $page_field = defined $h->{_page} ? $h->{_page} : '';
    my @pairs = ( [ _form => $name ], [ _page => $page_field ], [ _ts => $ts ], [ _tk => $tk ], [ _hp => '' ] );
    push @pairs, map { [ $_ => $fields->{$_} ] } sort keys %$fields;
    my $body = join '&', map { _form_urlencode( $_->[0] ) . '=' . _form_urlencode( $_->[1] ) } @pairs;

    my $post = _ask(
        $ctx, $cfg,
        script       => $handler,
        method       => 'POST',
        path         => $HANDLER_PATH,
        query        => '',
        body         => $body,
        content_type => 'application/x-www-form-urlencoded',
        accept       => 'application/json',
    );

    # A POST that timed out may have been delivered: it is never told to be sent again.
    unless ( $post->{ok} ) {
        return _refuse( 'unavailable', 'The site did not confirm the form. It may or may not have been received; do not send it again without asking the person.',
            outcome => 'refused', retryable => 0 )
            if ( $post->{why} // '' ) eq 'timeout';
        return _unavailable_now();
    }
    return _unavailable_now() if $post->{oversize} || $post->{status} != 200;
    return _unavailable_now() unless ( $post->{headers}{'content-type'} // '' ) =~ m{\Aapplication/json\b}i;
    my $j = eval { JSON::PP->new->utf8->decode( $post->{body} ) };
    return _handler_answer($j);
}

1;

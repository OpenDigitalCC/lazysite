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
    return $s if index( $s, '&' ) < 0;
    $s =~ s{&(?:(amp|lt|gt|quot|apos)|\#x([0-9A-Fa-f]{1,6})|\#([0-9]{1,7}));}{
        defined $1 ? $ENT{$1} : do { my $n = defined $2 ? hex $2 : $3; $n > 0 && $n < 0x110000 ? chr $n : '' }
    }gex;
    return $s;
}

# THE PAGE, READ BY THE BROWSER'S RULES FOR TAGS, COMMENTS, RAW TEXT AND SCRIPTS, IN ONE PASS. The page
# is a stranger's text: every step below moves forward and never looks back, so the cost is the length
# of the page, whatever it holds (an unclosed tag repeated a hundred thousand times costs no more than
# a closed one), and no step holds more memory than a bound allows.
#   - white space is the HTML white space and nothing else: tab, line feed, form feed, carriage return
#     and space (Perl's `\s` also matches a vertical tab, which a browser does not take as white space,
#     so `</title\x0B>` is not the end of a title and `<script\x0B>` is not a script);
#   - a tag name ends only at white space, `/` or `>` (`<input_` is another element than `<input>`);
#   - a tag is read ONE ATTRIBUTE AT A TIME (quote-aware: double, single and unquoted values; a `>`
#     inside a quoted value is not the end of the tag), each step a single pattern that holds no
#     repeated group, so a tag of any length holds no more memory than its longest value: Perl keeps
#     several hundred bytes for each repetition of a group, which a pattern over the whole tag made a
#     gigabyte of a 4 MB tag. There is no bound on a tag's length;
#   - only the attributes that are kept are stored (entities decoded in names and values), and only
#     for the tags that are kept;
#   - a comment is skipped, and so is the content of the raw text elements:
#     <script> (with the HTML rule for escaped script data, so `<!--<script></script>x-->` is all
#     script, and `-->` or the `>` of `<!-->` returns to script data from either escaped state),
#     <style>, <noscript>, <textarea>, <title>, <xmp>, <iframe>, <noembed> and <noframes>, each up to
#     its own end tag, and <plaintext> to the end of the page; everything inside a <template> is
#     skipped too: a browser makes no field of any of it;
#   - a scan that stops before the end of the page (a tag that does not end, a quote that never closes,
#     a comment, a bogus comment or a raw text element with no end) has read only part of what a browser
#     reads, so the page is UNREADABLE: _page_forms returns undef and the listing and the submission
#     both refuse, whatever forms were seen before. The one exception is <plaintext>, which is the
#     browser's own rule: the rest of the page is text, and the forms closed before it are kept.
# THE FORM IS NOT KEPT AS TOKENS. Each kept tag is handed to the form's model (_form_event) as it is
# read, and the model holds at most $MAX_SCAN_FIELDS fields, $MAX_SCAN_NAMES names, $MAX_SCAN_CHOICES
# choices to a chooser and $MAX_SCAN_OPTS in all, $MAX_SCAN_LABELS labels, and two forms. The scan goes
# on to the form's end past those, to find the protocol fields, the action and a second form; a form
# that passed ANY of them is marked `over`, is listed from its page alone (the rules file is not used)
# and its answer says `truncated`.
# There is no bound on a form's size or a tag's beyond the page's own, which the engine's child already
# holds to `publictools_output_kb` (at most 4096 KB).
my $MAX_LABEL_RAW    = 2000;
my $MAX_SCAN_FIELDS  = 500;
my $MAX_SCAN_NAMES   = 2000;
my $MAX_SCAN_CHOICES = 1000;
my $MAX_SCAN_OPTS    = 20_000;
my $MAX_SCAN_LABELS  = 2000;
my $MAX_FORMS_KEPT   = 2;

# Raw text elements: the end tag that closes each (the content up to it is not markup).
my %RAW_END = map { $_ => qr{</\Q$_\E(?=[\t\n\f\r\x20/>])}ia } qw(style noscript textarea title xmp iframe noembed noframes);

# The attributes the scan keeps (the others are read and dropped), none longer than 6 letters.
my %KEEP_ATTR = map { $_ => 1 } qw(name type value id for class action method);

# The elements the scan does anything with, and those whose attributes it keeps.
my %CARE = map { $_ => 1 } qw(script plaintext template form input select label textarea option span style noscript title xmp iframe noembed noframes);
my %WANT = map { $_ => 1 } qw(form input select label textarea option span);

# The forms of the page that are the engine's own: those that hold the `_form` protocol
# field. The layout's search box and any other form are not what this tool submits.
# Returns an array reference of the forms, or undef when the scan stopped before the end of the page
# (see above): a page that could not be read to its end lists no form at all.
sub _page_forms {
    my ($html) = @_;

# Scanned as bytes: a string of characters makes every offset a walk from the start of the page.
# The values kept are decoded back to characters one at a time.
    utf8::encode($html) if utf8::is_utf8($html);
    my ( @forms, $form );
    my $tdepth = 0;
    my $p      = 0;
TOKEN: while (1) {
        pos($html) = $p;
        last unless $html =~ m{<(?=[A-Za-z/!?])}g;
        my $lt = $-[0];
        if ( $form && $form->{lin} && !$tdepth && $lt > $p && length( $form->{ltext} ) < $MAX_LABEL_RAW ) {
            my $tx = substr( $html, $p, $lt - $p );
            utf8::decode($tx);
            _form_event( $form, 't', $tx );
        }
        $p = $lt;
        my $c = substr( $html, $p + 1, 1 );
        if ( $c eq '!' || $c eq '?' ) {
            if ( substr( $html, $p, 4 ) eq '<!--' ) {
                if    ( substr( $html, $p + 4, 1 ) eq '>' )  { $p += 5 }
                elsif ( substr( $html, $p + 4, 2 ) eq '->' ) { $p += 6 }
                else {
                    my $e = index( $html, '-->', $p + 4 );
                    return undef if $e < 0;
                    $p = $e + 3;
                }
            }
            else {
                my $e = index( $html, '>', $p );
                return undef if $e < 0;
                $p = $e + 1;
            }
            next TOKEN;
        }
        if ( $c eq '/' ) {
            pos($html) = $p;
            unless ( $html =~ m{\G</([A-Za-z][^\t\n\f\r\x20/>]*+)}gc ) {

      # `</` and a character that is no letter: `</>` is nothing, anything else is a bogus
      # comment up to the next `>`.
                if ( substr( $html, $p + 2, 1 ) eq '>' ) { $p += 3; next TOKEN }
                my $b = index( $html, '>', $p + 2 );
                return undef if $b < 0;
                $p = $b + 1;
                next TOKEN;
            }
            my $name = lc $1;
            my $e    = index( $html, '>', pos($html) );
            return undef if $e < 0;
            $p = $e + 1;
            if ( $name eq 'template' ) { $tdepth-- if $tdepth; next TOKEN }
            next TOKEN if $tdepth || !$form;
            if ( $name eq 'form' ) {
                push @forms, _finish_form($form) if $form->{has} && @forms < $MAX_FORMS_KEPT;
                undef $form;
                next TOKEN;
            }
            if ( $name eq 'select' ) { _form_event( $form, '/select' ) }
            elsif ( $name eq 'label' || $name eq 'span' ) { _form_event( $form, "/$name" ) if $form->{lin} }
            next TOKEN;
        }

# The tag, one attribute at a time from its name. A step is one pattern with no repeated group, so
# nothing is held for a tag beyond the attributes that are kept. A tag that does not end (end of the
# page, or a quote that never closes) makes the page unreadable.
        pos($html) = $p;
        $html =~ m{\G<([A-Za-z][^\t\n\f\r\x20/>]*+)}gcxa or return undef;
        my $name = lc $1;
        my $want = $WANT{$name};
        my %at;
        my $closed;
        while ( $html =~ m{\G[\t\n\f\r\x20/]*+(?:(>)|([^\t\n\f\r\x20/>][^\t\n\f\r\x20/>=]*+)(?:[\t\n\f\r\x20]*+(=)[\t\n\f\r\x20]*+)?)}gcxa ) {
            if ( defined $1 ) { $closed = 1; last }
            my ( $k, $eq ) = ( $2, $3 );
            my $v;
            if ( defined $eq ) {
                $html =~ m{\G(?:"([^"]*+)"|'([^']*+)'|(?!["'])([^\t\n\f\r\x20>]*+))}gcxa or last;
                $v = defined $1 ? $1 : defined $2 ? $2 : $3;
            }
            next unless $want && length($k) <= 6;
            my $lk = lc $k;
            next    unless $KEEP_ATTR{$lk} && !exists $at{$lk};
            $v = '' unless defined $v;
            utf8::decode($v);
            $at{$lk} = _unescape($v);
        }
        return undef unless $closed;
        $p = pos($html);
        next TOKEN unless $CARE{$name};

       # A raw text element: the content is not markup; the scan goes on from its end tag.
        if ( $name eq 'script' ) {
            my $st = 0; # 0 script data, 1 escaped (after <!--), 2 double escaped (<script inside)
            my $end;
            pos($html) = $p;
            while ( $html =~ m{(<!--(-?>)?)|(-->)|(<script(?=[\t\n\f\r\x20/>]))|(</script(?=[\t\n\f\r\x20/>]))}gixa ) {
                if ( defined $5 ) {
                    if   ( $st == 2 ) { $st  = 1 }
                    else              { $end = $-[0]; last }
                }
                elsif ( defined $4 ) { $st = 2 if $st == 1 }

# `-->`, and the `>` of `<!-->` and `<!--->`, return to script data from either escaped state
                elsif ( defined $3 || defined $2 ) { $st = 0 }
                elsif ( !$st )                     { $st = 1 }
            }
            return undef unless defined $end;
            $p = $end;
            next TOKEN;
        }
        if ( $name eq 'plaintext' ) { last TOKEN }
        if ( my $re = $RAW_END{$name} ) {
            pos($html) = $p;
            return undef unless $html =~ /$re/g;
            my $end = $-[0];
            _form_event( $form, 'textarea', \%at ) if $name eq 'textarea' && $form && !$tdepth;
            $p = $end;
            next TOKEN;
        }
        if ( $name eq 'template' ) { $tdepth++; next TOKEN }
        next TOKEN if $tdepth;
        if ( $name eq 'form' ) { $form = _new_form( \%at ) unless $form; next TOKEN }
        next TOKEN unless $form;
        if ( $name eq 'input' || $name eq 'select' || $name eq 'label' || $name eq 'textarea' ) { _form_event( $form, $name, \%at ) }
        elsif ( $name eq 'option' && $form->{insel} ) { _form_event( $form, 'option', \%at ) }
        elsif ( $name eq 'span' && $form->{lin} ) { _form_event( $form, 'span', \%at ) }
    }
    return \@forms;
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

my $BAD_PAGE_SUBMIT = 'page must be a site-relative address such as /contact, with no query, no .. and no scheme.';

# THE SHARED FRONT OF publictools_submit_form AND publictools_form_fields (SM1662 step 6): the
# configuration, the operator's list, the handler-on check, the page fetched as an anonymous
# browser, the single own form, its listing, its own action and its token. A form this accepts is
# one a submission would be accepted for, and every refusal is the one submit gives, word for
# word. ( \%opened ) or ( undef, $refusal ). Nothing here repeats a value.
sub _open_form {
    my ( $page, $ctx ) = @_;
    my ( $cfg,  $bad ) = _config($ctx);
    return ( undef, $bad ) unless $cfg;

   # Nothing is listed, nothing is offered: the same answer as a page that does not exist.
    my %listed = map { $_ => 1 } @{ $cfg->{publictools_forms} };
    return ( undef, _no_page() ) unless %listed;

    # SM1673: with the form handler switched off (not listed under `extensions:`,
    # the engine's own reading) the site takes no form, so every call is answered
    # as a page that does not exist and nothing is asked of the site, as the
    # handler itself answers not found.
    {
        require Lazysite::Manager::Extensions;
        no warnings 'once';
        local $Lazysite::Manager::Extensions::DOCROOT = $ctx->{docroot};
        return ( undef, _no_page() ) unless Lazysite::Manager::Extensions::extension_enabled('extensions/form-handler.pl');
    }

    # The form handler, found as the site's own finder finds it (the dev extension dirs, a
    # shared engine, the site's extensions directory beside its docroot).
    require Lazysite::Extensions;
    my $handler = Lazysite::Extensions::locate( 'form-handler.pl', "$ctx->{docroot}/.." );
    return ( undef, _unavailable_now() ) unless defined $handler;

    # The page, as an anonymous browser asks for it. Anything but a 200 is no such page.
    my $r = _ask( $ctx, $cfg, path => $page, query => '' );
    return ( undef, _child_refusal($r) ) unless $r->{ok};
    return ( undef, _no_page() ) unless $r->{status} == 200 && ( $r->{headers}{'content-type'} // '' ) =~ m{\Atext/html\b}i;
    return ( undef, _too_large() ) if $r->{oversize};

# A page the scan could not read to its end is read by no one: a browser may see a form, or a
# second one, that the scan did not reach. Not a form, not a "no form": the fixed answer.
    my $read = _page_forms( _chars( $r->{body} ) );
    return ( undef, _refuse( 'unavailable', 'This form cannot be submitted through this tool.', outcome => 'refused', retryable => 0 ) ) unless $read;
    my @forms = @$read;
    return ( undef, _refuse( 'no-form', 'This page holds no form.', retryable => 0 ) ) unless @forms;
    return ( undef, _refuse( 'several-forms', 'This page holds more than one form, and this tool submits a page with one.', retryable => 0 ) )
        if @forms > 1;
    my $form = $forms[0];
    my $h    = $form->{hidden};

    # A form that is not listed is a page that does not exist.
    my $name = $h->{_form};
    return ( undef, _no_page() ) unless defined $name && $name =~ /\A[A-Za-z0-9_-]{1,64}\z/ && $listed{$name};

    # It must post to the site's own handler, by the path the engine writes.
    my $act = $form->{attr}{action};
    return ( undef, _refuse( 'unavailable', 'This form cannot be submitted through this tool.', outcome => 'refused', retryable => 0 ) )
        unless defined $act && $act eq $HANDLER_PATH && lc( $form->{attr}{method} // '' ) eq 'post';
    my ( $ts, $tk ) = ( $h->{_ts}, $h->{_tk} );
    return ( undef, _unavailable_now() ) unless defined $ts && $ts =~ /\A[0-9]{1,12}\z/ && defined $tk && $tk =~ /\A[0-9a-f]{64}\z/;
    return ( { cfg => $cfg, handler => $handler, name => $name, hidden => $h, ts => $ts, tk => $tk, fields => $form->{fields}, all => $form->{all}, over => $form->{over} } );
}

sub submit_form {
    my ( $p, $ctx ) = @_;
    my $page = _page_path( $p->{page} );
    return _bad($BAD_PAGE_SUBMIT) unless defined $page;
    my $fields = _submit_fields( $p->{fields} );
    return _bad($BAD_FIELDS) unless $fields;

    my ( $o, $refusal ) = _open_form( $page, $ctx );
    return $refusal unless $o;
    my ( $cfg, $handler, $name, $h, $ts, $tk ) = @{$o}{qw(cfg handler name hidden ts tk)};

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

# --- publictools_form_fields (step 6) ------------------------------------------------------
#
# WHAT A CALLER MAY FILL IN A LISTED FORM, BEFORE IT SUBMITS. The front of publictools_submit_form
# is shared (_open_form), so this answers only for a form a submission would be accepted for, and
# says "no such page" in the very words submit does wherever submit does. The rules are those the
# form handler validates against: the rules file the engine writes beside the form's conf at
# render (lazysite/forms/<form>.rules, the source of validate_fields in the handler), and nothing
# of the conf itself, which holds delivery, mail, spam and rate settings. The label is the one
# thing the rules file does not carry; it is read from the page just fetched.
#
# NOT LISTED, whatever the file says: a name that begins with an underscore (the protocol is
# the page's), a hidden field, a file field, a name the tool could not send, a name seen twice.

my $MAX_LABEL        = 100;
my $MAX_PATTERN      = 300;
my $MAX_CHOICES      = 30;
my $MAX_CHOICE       = 100;
my $MAX_RULES_BYTES  = 1_000_000;
my $MAX_ANSWER_BYTES = 60_000;
# The types the handler checks a value against (validate_fields): an address, a web address and a
# number. Any other type is listed as text, whatever the page's input says: a telephone number is
# held to its pattern, and a date or a password to nothing at all.
my %TYPES = map { $_ => 1 } qw(email url number);

# THE ONE SOURCE FILE THE ENGINE SERVES AN ADDRESS FROM. The engine's own rule (sanitise_uri in
# lazysite-processor/pipeline.pm, then `"$croot/$base.md"` in the processor's main): `/` is
# `index.md`, and `/x` is `x.md` and nothing else. `x/index.md` is what `/x/` is served from, an
# address this tool never asks for (_page_path refuses a trailing slash), and the engine does not
# fall back from `/x` to it. A directory with no `x.md` is therefore not a page for `/x`.
sub _page_source {
    my ($page) = @_;
    return 'index.md' if $page eq '/';
    ( my $p = $page ) =~ s{\A/}{};
    return "$p.md";
}

# THE CONTENT ROOT OF THE HOST ASKED FOR, as the rules file records it in `page_root`: '' for a host
# with none (the docroot's own tree), or the root relative to the docroot; undef when it cannot be
# established with certainty. This is a MARKED COPY of the engine's reading, because the processor's
# own cannot be loaded here (it is a program, and ADR 0001 keeps the render path module-free) and the
# engine states nothing of its source in the answer it gives. t/unit/extensions/1695 holds it to the
# engine: for each host it asks the real engine to write the file and compares what the engine wrote.
# What it copies, in the engine's order:
#   - the host: the request's Host as Lazysite::Util::request_host reads it (the engine's
#     `_request_host`, pinned by lint 203); a host that is not in `alias_hosts` is the primary host;
#   - the conf's reading (`_conf_parsed`): `^(\w+)\h*:\h*(.+)$` for the base keys, the last line
#     winning, and `^alias\.(\S+)\.(\w+)\h*:\h*(.+)$` for a host's overrides; `content_root` is one of
#     the keys an alias may override (ALIAS_OVERRIDE_KEYS), and a declared host's own line replaces the
#     base one;
#   - confine_content_root: slashes trimmed, nothing empty, no NUL, no `..`, none of `<>"'\`, a
#     directory that exists, whose realpath is the docroot's or inside it and is not the lazysite/
#     tree. A root the engine would refuse is a request it refuses, so no page is fetched and none is
#     listed; here it is undef all the same;
#   - _form_page_rel (lazysite-processor/forms.pm): `page_root` is the confined root's path under the
#     docroot as the engine was given it (DOCUMENT_ROOT), and nothing is recorded for a root that is
#     not under that path. A host with no content root has none.
# Two hosts cannot both write "no page_root" for different trees: no root is the docroot's own tree,
# an alias that does not override the root inherits the base one, and the conf cannot blank it.
sub _host_page_root {
    my ($ctx) = @_;
    my $doc = $ctx->{docroot};
    return undef unless defined $doc && length $doc;
    ( my $docs = $doc ) =~ s{/+\z}{};
    my $lz = Lazysite::Paths::lazysite_dir($doc);
    open my $fh, '<:utf8', "$lz/lazysite.conf" or return undef;
    my $text = do { local $/; <$fh> };
    close $fh;
    return undef unless defined $text;

    my ( %defs, @alias );
    while ( $text =~ /^(\w+)\h*:\h*(.+)$/mg )               { $defs{$1} = $2 }
    while ( $text =~ /^alias\.(\S+)\.(\w+)\h*:\h*(.+)$/mg ) { push @alias, [ lc $1, $2, $3 ] }
    my $croot = $defs{content_root};
    if ( defined $defs{alias_hosts} ) {
        my $host = Lazysite::Util::request_host();
        my %declared;
        for my $h ( split /,/, lc $defs{alias_hosts} ) {
            $h =~ s/^\s+|\s+$//g;
            $declared{$h} = 1 if length $h;
        }
        if ( length $host && $declared{$host} ) {
            for my $row (@alias) {
                my ( $h, $key, $val ) = @$row;
                $croot = $val if $h eq $host && $key eq 'content_root';
            }
        }
    }
    return '' unless defined $croot && length $croot;

    # confine_content_root
    ( my $rel = $croot ) =~ s{^/+|/+$}{}g;
    return '' unless length $rel;
    return undef if $rel =~ /\0/ || $rel =~ m{(?:^|/)\.\.(?:/|$)} || $rel =~ m{[<>"'\\]};
    my $target = "$doc/$rel";
    return undef unless -d $target;
    require Cwd;
    my $droot = Cwd::realpath($doc)    // return undef;
    my $abs   = Cwd::realpath($target) // return undef;
    return undef unless $abs eq $droot || index( $abs, "$droot/" ) == 0;
    my $lzreal = Cwd::realpath($lz);
    return undef if defined $lzreal && ( $abs eq $lzreal || index( $abs, "$lzreal/" ) == 0 );

    # _form_page_rel
    return '' if $abs eq $docs;
    return undef unless index( $abs, "$docs/" ) == 0;
    return substr( $abs, length($docs) + 1 );
}

# The form's declared rules, or undef when the file is absent, unreadable, not as the handler
# reads it, or NOT CERTAINLY WRITTEN BY THE PAGE ASKED FOR ON THE HOST ASKED FOR. The file is keyed
# by the form's name, so every page and host that carries one name shares it, and the last to render
# owns it; a gated page's fields, choices and patterns must never be returned for another page.
# The file is used only when BOTH hold: its `page` entry is the one source the engine serves this
# address from (_page_source), and its `page_root` is the content root of this host (_host_page_root;
# an absent `page_root` is the docroot's own tree). Anything else, and any doubt, is undef, and the
# listing then comes from the page alone. What this rests on: the engine records `page` and
# `page_root` from the source it rendered (forms.pm _form_page_rel), and the two readings above
# match the engine's, which t/unit/extensions/1695 holds. Never dies; never repeats a value.
sub _rules_file {
    my ( $ctx, $name, $page ) = @_;
    my $path = Lazysite::Paths::lazysite_dir( $ctx->{docroot} ) . "/forms/$name.rules";
    return undef unless -f $path && -s _ <= $MAX_RULES_BYTES;
    open my $fh, '<:raw', $path or return undef;
    my $raw = do { local $/; <$fh> };
    close $fh;
    my $spec = eval { JSON::PP::decode_json($raw) };
    return undef unless ref $spec eq 'HASH' && ref $spec->{fields} eq 'ARRAY';
    my $src = $spec->{page};
    return undef unless defined $src && !ref $src && length $src;
    return undef unless $src eq _page_source($page);
    my $pr = $spec->{page_root};
    return undef if defined $pr && ref $pr;
    $pr = '' unless defined $pr;
    my $mine = _host_page_root($ctx);
    return undef unless defined $mine && $pr eq $mine;
    return $spec->{fields};
}

# Can a caller send this name through publictools_submit_form?
sub _sendable_name { my ($n) = @_; return defined $n && !ref $n && length $n <= $MAX_FIELD_NAME && $n =~ /\A[A-Za-z0-9][A-Za-z0-9_.-]*\z/ ? 1 : 0 }

# Is this pattern one the handler holds a value to? As validate_fields decides it: the browser's
# own judgement (html_pattern_problem) must be a defined empty answer, and the pattern must
# compile as Perl. A pattern that fails either is ignored by the handler, so it is not listed.
sub _enforced_pattern {
    my ($p) = @_;
    return 0 unless defined $p && !ref $p && length $p;
    my $problem = eval { require Lazysite::Validate; Lazysite::Validate::html_pattern_problem($p) };
    return 0 unless defined $problem && !length $problem;
    return 0 unless eval { qr/\A(?:$p)\z/ };
    return 1;
}

# The option values of a chooser, as the handler compares them (value_is_offered), bounded: one that
# cleaning or cutting would change is left out, and the caller is told choices were left out.
sub _choice_list {
    my ($values) = @_;
    my @all      = grep { defined $_ && !ref $_ && length $_ } @$values;
    my @c        = grep { _clean( $_, $MAX_CHOICE ) eq $_ } @all;
    my $cut      = ( @c < @all || @c > $MAX_CHOICES ) ? 1 : 0;
    splice @c, $MAX_CHOICES if @c > $MAX_CHOICES;
    return ( \@c, $cut );
}

# A field as the page alone shows it: name, label, type and, for a chooser, its option values.
sub _field_from_page {
    my ($pf) = @_;
    my %o = ( name => $pf->{name}, label => $pf->{label}, type => $pf->{type} );
    if ( $pf->{type} eq 'choice' ) {
        my ( $c, $cut ) = _choice_list( $pf->{choices} );
        $o{choices}           = $c;
        $o{choices_truncated} = JSON::PP::true() if $cut || $pf->{over};
    }
    return \%o;
}

sub _field_from_rule {
    my ( $f, $label ) = @_;
    my $chooser = ref $f->{options} eq 'ARRAY' && @{ $f->{options} };
    my $type = $chooser ? 'choice' : ( defined $f->{type} && !ref $f->{type} && $TYPES{ $f->{type} } ? $f->{type} : 'text' );
    my %o = ( name => $f->{name}, label => $label, type => $type, required => ( $f->{required} ? JSON::PP::true() : JSON::PP::false() ) );
    if ($chooser) {
# A choice is listed byte for byte as the handler compares it (value_is_offered): one that
# cleaning or cutting would change is left out, and the listing says choices were left out.
        my ( $c, $cut ) = _choice_list( $f->{options} );
        my @c = @$c;
        $o{choices} = \@c;
        $o{multiple} = ( ( $f->{choice} // 'one' ) eq 'many' ) ? JSON::PP::true() : JSON::PP::false();
        $o{choices_truncated} = JSON::PP::true() if $cut;
        $o{quantities}        = JSON::PP::true() if $f->{qty};
        return \%o;
    }
    my $bound = defined $f->{bound} && !ref $f->{bound} ? $f->{bound} : '';
    my $num = sub { my ($v) = @_; return defined $v && !ref $v && $v =~ /\A-?[0-9]{1,15}(?:\.[0-9]{1,10})?\z/ ? 0 + $v : undef };
    if ( $bound eq 'length' ) {
        my $m = $num->( $f->{max} );
        $o{max_length} = $m if defined $m;
    }
    elsif ( $bound eq 'value' ) {
        my ( $lo, $hi ) = ( $num->( $f->{min} ), $num->( $f->{max} ) );
        $o{min} = $lo if defined $lo;
        $o{max} = $hi if defined $hi;
    }
    if ( _enforced_pattern( $f->{pattern} ) ) {

     # Listed as written or not at all: a pattern that cleaning or cutting would change is
     # left out, and the listing says so.
        my $p = $f->{pattern};
        if ( length $p > $MAX_PATTERN || $p =~ /[\p{Cc}\p{Cf}\x{2028}\x{2029}]/ ) { $o{pattern_omitted} = JSON::PP::true() }
        else { $o{pattern} = $p }
    }
    return \%o;
}

# THE FIELDS THE FETCHED PAGE'S OWN FORM SHOWS A VISITOR, and nothing else: name, label, type and,
# for a chooser, its option values. The page is the authority for WHAT is listed; the rules file
# (_rules_file) only adds limits to it, and only when it agrees with the page (_rules_agree).
# Built as the page is read (_page_forms hands each kept tag to _form_event), so what a browser makes
# no field of is not here, and the model holds no more than the scan's bounds allow.
# Not listed: a name the tool could not send, one beginning with an underscore, a hidden, file or
# button input, a quantity input of a checklist, and a name seen twice.
#
# It also holds every name the form carries, listed or not (a hidden or file input, an underscore
# name, a name the tool could not send, a repeat; not a button, a protocol field or a quantity box),
# one for each element and one for each radio or checkbox group: what the rules file is compared
# with name for name, so that nothing it holds that the page does not show goes unnoticed.
# A label is its own text and its inner tags' text, and the engine's required mark (a span of class
# `required`) is not part of it.
my %PROTOCOL = map { $_ => 1 } qw(_form _page _ts _tk _hp);

sub _new_form {
    my ($attr) = @_;
    return { attr => $attr, hidden => {}, has => 0, fields => [], all => [], at => {}, group => {}, labels => {}, nopts => 0, over => 0, sel => undef, insel => 0, lin => 0, lfor => undef, ltext => '', spans => [] };
}

# One choice of a chooser, within the scan's bounds.
sub _add_choice {
    my ( $f, $fld, $v ) = @_;
    return unless defined $v && length $v && $fld && ref $fld->{choices};
    if ( @{ $fld->{choices} } >= $MAX_SCAN_CHOICES || $f->{nopts} >= $MAX_SCAN_OPTS ) { $fld->{over} = $f->{over} = 1; return }
    push @{ $fld->{choices} }, $v;
    $f->{nopts}++;
    return;
}

# A new listed field, within the scan's bound; undef (and the form marked `over`) past it.
sub _add_field {
    my ( $f, $fld ) = @_;
    if ( @{ $f->{fields} } >= $MAX_SCAN_FIELDS ) { $f->{over} = 1; return }
    push @{ $f->{fields} }, $fld;
    $f->{at}{ $fld->{name} } = $fld;
    return $fld;
}

sub _form_event {
    my ( $f, $k, $a ) = @_;
    if ( $k eq 't' ) {
        $f->{ltext} .= $a if $f->{lin} && length $f->{ltext} < $MAX_LABEL_RAW && !grep { $_ } @{ $f->{spans} };
    }
    elsif ( $k eq 'label' ) { @$f{qw(lin lfor ltext spans)} = ( 1, $a->{for}, '', [] ) }
    elsif ( $k eq 'span' ) { push @{ $f->{spans} }, ( grep { $_ eq 'required' } split /[\t\n\f\r ]+/, $a->{class} // '' ) ? 1 : 0 }
    elsif ( $k eq '/span' ) { pop @{ $f->{spans} } }
    elsif ( $k eq '/label' ) {
        my $for = $f->{lfor};
        if ( defined $for && length $for && !exists $f->{labels}{$for} ) {

      # A label past the bound is lost, and the form says so: its field is listed from the
      # page alone with `truncated`, never with an empty label that looks complete.
            if ( keys %{ $f->{labels} } >= $MAX_SCAN_LABELS ) { $f->{over} = 1 }
            else { ( my $t = $f->{ltext} ) =~ tr/<>//d; $f->{labels}{$for} = _plain( $t, $MAX_LABEL ) }
        }
        $f->{lin} = 0;
    }
    elsif ( $k eq '/select' ) { $f->{insel} = 0; undef $f->{sel} }
    elsif ( $k eq 'option' )  { _add_choice( $f, $f->{sel}, $a->{value} ) }
    elsif ( $k eq 'input' || $k eq 'select' || $k eq 'textarea' ) {
        my $n  = $a->{name};
        my $it = lc( $a->{type} // 'text' );
        if ( $k eq 'input' && defined $n ) {
            $f->{has} = 1                          if $n eq '_form';
            $f->{hidden}{$n} //= $a->{value} // '' if $it eq 'hidden' && $n =~ /\A_(?:form|page|ts|tk)\z/;
        }
        $f->{insel} = 1 if $k eq 'select';
        undef $f->{sel};
        return if $k eq 'input'  && $it =~ /\A(?:submit|button|image|reset)\z/;
        return unless defined $n && length $n;
        return if $PROTOCOL{$n} || $n =~ /~qty~/;
        my $group = $k eq 'input' && $it =~ /\A(?:radio|checkbox)\z/;
        unless ( $group && $f->{group}{$n} ) {

     # Past the bound the name is not kept (the rules file is not compared, as the form is
     # `over`), but the field is still read: it is listed from the page alone.
            if ( @{ $f->{all} } >= $MAX_SCAN_NAMES ) { $f->{over} = 1 }
            else {
                push @{ $f->{all} }, $n;
                $f->{group}{$n} = 1 if $group;
            }
        }
        if ( $k eq 'select' ) {

# The options of a select that is not listed (a repeat, a name not sendable) are swallowed.
            $f->{sel} = { choices => [] };
            return unless _sendable_name($n) && $n !~ /\A_/ && !exists $f->{at}{$n};
            my $fld = _add_field( $f, { name => $n, lk => ( $a->{id} // $n ), type => 'choice', choices => [] } ) or return;
            $f->{sel} = $fld;
            return;
        }
        return unless _sendable_name($n) && $n !~ /\A_/;
        return if $k eq 'input' && $it =~ /\A(?:hidden|file)\z/;
        if ($group) {
            my $fld = $f->{at}{$n};
            $fld ||= _add_field( $f, { name => $n, lk => $n, type => 'choice', choices => [] } );
            return unless $fld;
            _add_choice( $f, $fld, $a->{value} );
            return;
        }
        return if exists $f->{at}{$n};
        _add_field( $f, { name => $n, lk => ( $a->{id} // $n ), type => ( $k eq 'textarea' ? 'text' : $TYPES{$it} ? $it : 'text' ) } );
    }
    return;
}

# A form's model when it is closed: its labels put on its fields, and what the scan used to build it let go.
sub _finish_form {
    my ($f) = @_;
    for my $fld ( @{ $f->{fields} } ) { $fld->{label} = $f->{labels}{ delete $fld->{lk} } // '' }
    return { attr => $f->{attr}, hidden => $f->{hidden}, fields => $f->{fields}, all => $f->{all}, over => $f->{over} };
}

# The rules file's fields that a visitor fills, by name, in the file's order: the same exclusions as
# the page's (a name the tool could not send, an underscore, a file, a hidden field, a repeat).
sub _rule_fields {
    my ($rules) = @_;
    my ( @out, %seen );
    for my $f ( map { ref $_ eq 'HASH' ? $_ : () } @$rules ) {
        my $n = $f->{name};
        next unless _sendable_name($n) && $n !~ /\A_/;
        next if $f->{file} || ( defined $f->{type} && $f->{type} eq 'hidden' );
        next if $seen{$n}++;
        push @out, $f;
    }
    return \@out;
}

# The same names, listed or not: every name the file holds, or undef when an entry is not a field
# with a name (a file of that shape is not one the engine wrote).
sub _rule_names {
    my ($rules) = @_;
    my @n;
    for my $f (@$rules) {
        return unless ref $f eq 'HASH' && defined $f->{name} && !ref $f->{name} && length $f->{name};
        push @n, $f->{name};
    }
    return \@n;
}

# Two lists of names are one set of names if neither repeats a name and they hold the same names.
sub _same_names {
    my ( $x, $y ) = @_;
    return 0 unless $x && $y && @$x == @$y;
    my %x;
    $x{$_}++ for @$x;
    return 0 if grep { $_ > 1 } values %x;
    my %y;
    $y{$_}++ for @$y;
    return 0 if grep { $_ > 1 } values %y;
    return 0 if grep { !$x{$_} } keys %y;
    return 1;
}

# Does the rules file describe THIS page's form? Only then is it used. The file is keyed by the form's
# name and written at every render of every block of that name, whoever views the page, so a block
# the template hides from this viewer still wrote it. It must agree with what the page shows: the
# same names (all of them, the underscore, hidden and file names too, none of them repeated on either
# side), the same set of fields a visitor fills, and for a chooser the same option values in the same
# order (a field that is a chooser on one side only is a difference). Any difference, and the page
# alone is listed.
sub _rules_agree {
    my ( $page_fields, $page_all, $rules ) = @_;
    return 0 unless _same_names( $page_all, _rule_names($rules) );
    my $rule_fields = _rule_fields($rules);
    return 0 unless @$page_fields == @$rule_fields;
    my %rule = map { $_->{name} => $_ } @$rule_fields;
    return 0 unless keys %rule == @$rule_fields;
    for my $pf (@$page_fields) {
        my $rf = $rule{ $pf->{name} } or return 0;
        return 0 if $pf->{over};
        my @opts = ref $rf->{options} eq 'ARRAY' ? grep { defined $_ && !ref $_ && length $_ } @{ $rf->{options} } : ();
        my $page_choice = $pf->{type} eq 'choice';
        return 0 if $page_choice != ( @opts ? 1 : 0 );
        next unless $page_choice;
        my @pv = @{ $pf->{choices} };
        return 0 unless @pv == @opts;
        for my $i ( 0 .. $#pv ) { return 0 unless $pv[$i] eq $opts[$i] }
    }
    return 1;
}

# The bytes an entry takes in the answer, as the answer is sent: UTF-8.
sub _answer_bytes {
    my ($e) = @_;
    return length Encode::encode( 'UTF-8', JSON::PP->new->canonical->encode($e) );
}

sub form_fields {
    my ( $p, $ctx ) = @_;
    my $page = _page_path( $p->{page} );
    return _bad($BAD_PAGE_SUBMIT) unless defined $page;
    my ( $o, $refusal ) = _open_form( $page, $ctx );
    return $refusal unless $o;

# What is listed is what the fetched page's own form shows. The rules file adds limits to it, and
# only a file that agrees with the page in every name and every option value.
    my ( $shown, $all ) = ( $o->{fields}, $o->{all} );
    my $rules = _rules_file( $ctx, $o->{name}, $page );
    my %rule;
    if ($rules) {
        if ( !$o->{over} && _rules_agree( $shown, $all, $rules ) ) { %rule = map { $_->{name} => $_ } @{ _rule_fields($rules) } }
        else                                                       { $rules = undef }
    }
    my ( @out, $cut );
    my $size = 0;
    for my $pf (@$shown) {
        my $e = $rule{ $pf->{name} } ? _field_from_rule( $rule{ $pf->{name} }, $pf->{label} ) : _field_from_page($pf);
        my $s = _answer_bytes($e);
        if ( @out >= $MAX_FIELDS || $size + $s > $MAX_ANSWER_BYTES ) { $cut = 1; last }
        $size += $s;
        push @out, $e;
    }
    return {
        ok             => 1,
        form           => $o->{name},
        rules_declared => $rules ? JSON::PP::true() : JSON::PP::false(),
        fields         => \@out,
        count          => scalar @out,
        truncated      => ( $cut || $o->{over} ) ? JSON::PP::true() : JSON::PP::false(),
    };
}

1;

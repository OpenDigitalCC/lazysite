#!/usr/bin/perl
# extensions/publictools.pl - the public tools extension (SM1662, steps 3 and 4).
#
# A site offers its AI-using visitors five read tools that need no account: search
# the site, read a page, list the tables a visitor may read, read one, and say what
# the site is. Core carries the door (the `mcp_public` switch, the limit, the audit
# line); this extension carries the tools, and nothing in core names it (ruling 370).
#
# IT HOLDS NO RULE OF ITS OWN ABOUT WHAT IS PUBLIC. A page is read by asking the
# site's own engine, as a child process, the request an anonymous browser would
# make: no cookie, no credential, the caller's address as the peer. What comes back
# is by construction what the web face returns, through the page's own gates, the
# ACL store, drafts and `search: false`; anything but a 200 is "no such page". A
# table is readable when the engine's own rule for a visitor with no account says
# so (`public: true` on the descriptor, and no read list that excludes them).
#
# THE TOOLS ANSWER THE SAME FOR EVERY CALLER. A verified account that calls them is
# answered as a visitor with no account: they never use the account's rights.
#
# A CONTRACT extension: off until an operator switches it on. It adds no capability
# and no way to make an account. The seven rows are `PUBLIC`: callable with no
# credential once the operator has also switched `mcp_public` on.
#
# STEP 4 ADDS ONE TOOL THAT WRITES: publictools_submit_form submits a form the operator has
# listed (`publictools_forms`), as the form's own page would, by the same two requests a
# browser makes; the form handler is not changed and every rule it applies to a browser
# applies to the tool. Its row is `mutates` (class write, charged to the door's write
# limit before it runs) and is not `sensitive`.
#
# STEP 6 ADDS publictools_form_fields: the fields of a listed form, from the rules the form handler validates
# against, so a caller knows what to send. A read; the same checks as the form tool, the same not-found.
#
# The work lives in Lazysite::Publictools::*, in this extension's payload lib
# (extensions/publictools/lib).
use strict;
use warnings;
use JSON::PP qw(encode_json);

BEGIN {
    require Cwd;
    require File::Basename;
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib" ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }

    # Its own modules are in its payload lib, beside this file; --describe needs none.
    eval { require Lazysite::Extensions; Lazysite::Extensions::add_payload_lib( Cwd::abs_path(__FILE__) ); 1 };
}

exit run(@ARGV) if !caller;

sub describe {
    return {
        id   => 'publictools',
        name => 'Public tools',
        description => 'Six read tools and one form tool for an AI, with no account: search the site, read a page, list the '
            . 'tables a visitor may read, read one, say what the site is, and list the fields of a form; and one that submits a form the '
            . 'operator has listed, as the form\'s own page would. They answer what a visitor with '
            . 'no account sees on the web: a page that needs a sign-in, a payment, a group, an address, or is a '
            . 'draft, is answered as a page that does not exist; search lists what the site\'s own search lists, and lists '
            . 'a page behind a payment by its title only, which cannot be read. They are offered to a caller with no '
            . 'credential only when the site\'s public tools switch (mcp_public) is also on. Off by default.',
        version => '0.1',

        # SM409: born disabled, executes only while listed.
        contract => 1,

        config_file   => 'lazysite/publictools.conf',
        config_schema => [
            { key => 'publictools_page_chars', label => 'Most characters of a page\'s text one read returns', type => 'text', default => '20000',
                validate => 'Lazysite::Publictools::Config::validate_page_chars',
                note => 'From 500 to 100000. A longer page is cut here, and the answer says it was cut.' },
            { key => 'publictools_rows', label => 'Most rows one table read returns', type => 'text', default => '50',
                validate => 'Lazysite::Publictools::Config::validate_rows',
                note => 'From 1 to 200. A table with more says so, and the caller asks for the next rows.' },
            { key => 'publictools_child_seconds', label => 'Most seconds the site may take to answer one request', type => 'text', default => '10',
                validate => 'Lazysite::Publictools::Config::validate_child_seconds',
                note => 'From 1 to 30. Past it the request is stopped and the caller is told to try again.' },
            { key => 'publictools_output_kb', label => 'Most kilobytes read from the site\'s answer', type => 'text', default => '1024',
                validate => 'Lazysite::Publictools::Config::validate_output_kb',
                note => 'From 16 to 4096. A larger answer is refused, never read in part.' },
            { key => 'publictools_forms', label => 'Forms an AI may submit', type => 'text', default => '',
                validate => 'Lazysite::Publictools::Config::validate_forms',
                note => 'The names of the forms, separated by commas or spaces. Empty offers none. A form is submitted with its own rules, rate limit and delivery, as a visitor\'s browser would.' },
        ],

        owns => {
            config_keys => [qw(publictools_page_chars publictools_rows publictools_child_seconds publictools_output_kb publictools_forms)],

            # NO `storage`, deliberately: the extension keeps nothing.
            capabilities => [],
            hooks        => hooks(),
        },

        actions => [ { id => 'status', label => 'Status', run => 'action', read => 1 }, ],
    };
}

# What this extension declares to core: seven PUBLIC rows, six reads and one write.
sub hooks {
    my $F    = JSON::PP::false();
    my $str  = sub { { type => 'string',  description => $_[0] } };
    my $int  = sub { { type => 'integer', description => $_[0] } };
    my $none = { type => 'object', properties => {}, additionalProperties => $F };

    return {
        api_actions => [
            { name => 'publictools-search', mcp => 'publictools_search', handler => 'Lazysite::Publictools::Actions::search',
                gate => 'PUBLIC', public_reason => 'it finds only what the site\'s own search shows a visitor with no account',
                title => 'Search the site',
                params => [ { name => 'q', in => 'query', required => 1, note => 'the words to look for' } ],
                description => 'Search this site\'s pages for some words, as a visitor with no account would. Returns at most 20 hits, '
                    . 'each with its address, title, a short description and its date. Then read a hit with publictools_read_page. '
                    . 'A page that needs a sign-in is not listed. A page behind a payment is listed by its title only, '
                    . 'and cannot be read.',
                input_schema => {
                    type => 'object', properties => { q => $str->('the words to look for: up to 8 words and 200 characters') },
                    required => ['q'], additionalProperties => $F,
                },
            },
            { name => 'publictools-read-page', mcp => 'publictools_read_page', handler => 'Lazysite::Publictools::Actions::read_page',
                gate => 'PUBLIC', public_reason => 'it returns only what the site\'s own web face shows a visitor with no account',
                title => 'Read a page',
                params => [ { name => 'page', in => 'query', required => 1, note => 'the page\'s address on this site' } ],
                description => 'Read one page of this site, as a visitor with no account would: its title, subtitle, date, author and its text. '
                    . 'Send the page\'s address on this site, such as /about, as search returns it. A page you may not read, and a page that '
                    . 'does not exist, are both answered as not found. A long page is cut, and the answer says so.',
                input_schema => {
                    type => 'object', properties => { page => $str->('the page\'s address on this site, such as /about') },
                    required => ['page'], additionalProperties => $F,
                },
            },
            { name => 'publictools-list-tables', mcp => 'publictools_list_tables', handler => 'Lazysite::Publictools::Actions::list_tables',
                gate => 'PUBLIC', public_reason => 'it lists only the tables the site has published to visitors with no account',
                title  => 'List the data tables',
                params => [],
                description => 'List the data tables this site has published to anyone: each one\'s name and columns. Read one with publictools_read_table.',
                input_schema => $none,
            },
            { name => 'publictools-read-table', mcp => 'publictools_read_table', handler => 'Lazysite::Publictools::Actions::read_table',
                gate => 'PUBLIC', public_reason => 'it returns only the rows of a published table that the site\'s own pages show a visitor with no account',
                title  => 'Read a data table',
                params => [
                    { name => 'table', in => 'query', required => 1, note => 'the table\'s name, from publictools_list_tables' },
                    { name => 'limit', in => 'query', note => 'rows to return' },
                    { name => 'offset', in => 'query', note => 'rows to skip, for the next page of rows' },
                ],
                description => 'Read the rows of one published data table, as a visitor with no account would see them. Send the table\'s name; '
                    . 'limit and offset page through a long table. The answer says whether more rows exist. A table that is not published '
                    . 'is answered as a table that does not exist.',
                input_schema => {
                    type       => 'object',
                    properties => {
                        table => $str->('the table\'s name'),
                        limit => $int->('rows to return, at least 1; the site sets the most'),
                        offset => $int->('rows to skip'),
                    },
                    required => ['table'], additionalProperties => $F,
                },
            },
            { name => 'publictools-site', mcp => 'publictools_site', handler => 'Lazysite::Publictools::Actions::site',
                gate => 'PUBLIC', public_reason => 'it returns the organisation details the site already publishes in the JSON-LD of its home page',
                title  => 'About this site',
                params => [],
                description => 'Say what this site is: its organisation entry (name, kind, address, telephone, email and opening hours, as the '
                    . 'site publishes them) and its web address.',
                input_schema => $none,
            },
            { name => 'publictools-form-fields', mcp => 'publictools_form_fields', handler => 'Lazysite::Publictools::Actions::form_fields',
                gate => 'PUBLIC', public_reason => 'it lists only the fields a visitor\'s browser is shown in a form the operator listed, with the limits the form declares',
                title => 'List a form\'s fields',
                params => [ { name => 'page', in => 'query', required => 1, note => 'the address of the page that holds the form' } ],
                description => 'List the fields of a form on this site that you may submit: send the address of the page that holds it, such as /contact. '
                    . 'The answer gives the form\'s name and, for each field a person fills, its name, label, type, whether it is required and the limits '
                    . 'the site applies (a most length, a least and most for a number, a pattern, the choices to pick from; a checklist takes several '
                    . 'choices joined by "; "). Then send the values with publictools_submit_form, which is the call that sends anything. '
                    . 'File uploads are not offered. A form the site does not offer, a page you may not read and a page that does not exist are all answered as not found.',
                input_schema => {
                    type => 'object', properties => { page => $str->('the address of the page that holds the form, such as /contact') },
                    required => ['page'], additionalProperties => $F,
                },
            },
            { name => 'publictools-submit-form', mcp => 'publictools_submit_form', handler => 'Lazysite::Publictools::Actions::submit_form',
                gate => 'PUBLIC', mutates => 1,
                public_reason => 'it submits only a form the operator listed, through the same checks, rate limit and delivery the form applies to a browser',
                title  => 'Submit a form',
                params => [
                    { name => 'page', in => 'body', required => 1, note => 'the address of the page that holds the form' },
                    { name => 'fields', in => 'body', required => 1, note => 'the form\'s fields, each name with its text' },
                ],
                description => 'Submit a form on this site, as a visitor\'s browser would. Send the address of the page that holds the form '
                    . '(read it with publictools_read_page first to learn its fields) and the fields as an object of names to texts. '
                    . 'The site\'s own rules apply: required fields, formats, a limit on how often one address may submit, and a hold for a '
                    . 'confirmation message where the form asks for one. The answer says accepted, held (a message was sent to the address '
                    . 'given and nothing is delivered until its link is followed) or refused, with a reason and, for an invalid field, its name. '
                    . 'Only forms the site offers can be submitted; any other is answered as not found. The call waits about three seconds. '
                    . 'File uploads are not offered. Submit only what the person you act for has asked you to send.',
                input_schema => {
                    type       => 'object',
                    properties => {
                        page => $str->('the address of the page that holds the form, such as /contact'),
                        fields => {
                            type => 'object', additionalProperties => { type => 'string' },
                            description => 'the form\'s fields: at most 50, each name of letters, digits, underscore, dot or hyphen, each value a text of at most 5000 characters',
                        },
                    },
                    required => [ 'page', 'fields' ], additionalProperties => $F,
                },
            },
        ],
    };
}

sub run {
    my (@argv) = @_;
    my %opt;
    for my $i ( 0 .. $#argv ) {
        $opt{describe} = 1 if $argv[$i] eq '--describe';
        $opt{status} = 1 if $argv[$i] eq '--action' && ( $argv[ $i + 1 ] // '' ) eq 'status';
        $opt{status}  = 1                     if $argv[$i] eq '--scan';
        $opt{docroot} = $argv[ $i + 1 ] // '' if $argv[$i] eq '--docroot';
    }
    if ( $opt{describe} ) {
        print encode_json( describe() );
        return 0;
    }
    if ( $opt{status} ) {
        print encode_json( status( $opt{docroot} // $ENV{DOCUMENT_ROOT} // '' ) );
        return 0;
    }
    print encode_json( { ok => 0, error => 'usage: --describe | --action status --docroot DIR' } );
    return 1;
}

# What an operator needs before trusting it: whether the settings are readable and
# whether the site's public switch is on. REPORTS only; never reads a page or a row.
sub status {
    my ($docroot) = @_;
    my %out       = ( ok => 1 );
    my $have = eval { require Lazysite::Publictools::Config; require Lazysite::Util; require Lazysite::Paths; 1 };
    unless ($have) {
        $out{message} = 'Public tools: the lazysite modules could not be loaded';
        return \%out;
    }
    my ( $cfg, $why ) = Lazysite::Publictools::Config::load( Lazysite::Paths::lazysite_dir($docroot) );
    my $on = Lazysite::Util::service_enabled( $docroot, 'mcp_public' ) ? 1 : 0;
    $out{public_switch} = $on ? JSON::PP::true() : JSON::PP::false();
    $out{message}       = $cfg
        ? 'Public tools: the settings are valid; the public tools switch (mcp_public) is '
            . ( $on ? 'on' : 'off, and is turned on on the manager\'s Config page' )
        : "Public tools: a setting is wrong ($why)";
    return \%out;
}

1;

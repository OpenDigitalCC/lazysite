#!/usr/bin/perl
# extensions/publictools.pl - the public tools extension (SM1662, step 3).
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
# and no way to make an account. The five rows are `PUBLIC`: callable with no
# credential once the operator has also switched `mcp_public` on.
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
        description => 'Five read tools for an AI, with no account: search the site, read a page, list the '
            . 'tables a visitor may read, read one, and say what the site is. They answer what a visitor with '
            . 'no account sees on the web: a page that needs a sign-in, a payment, a group, an address, or is a '
            . 'draft, is answered as a page that does not exist; search lists what the site\'s own search lists. They are offered to a caller with no '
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
        ],

        owns => {
            config_keys => [qw(publictools_page_chars publictools_rows publictools_child_seconds publictools_output_kb)],

            # NO `storage`, deliberately: the extension keeps nothing.
            capabilities => [],
            hooks        => hooks(),
        },

        actions => [ { id => 'status', label => 'Status', run => 'action', read => 1 }, ],
    };
}

# What this extension declares to core: five PUBLIC rows, each a read.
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
                    . 'A page that needs a sign-in is not listed. A page behind a payment may be listed, as the site\'s own search lists it, '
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
        ? 'Public tools: the settings are valid; the public tools switch (mcp_public) is ' . ( $on ? 'on' : 'off' )
        : "Public tools: a setting is wrong ($why)";
    return \%out;
}

1;

#!/usr/bin/perl
# extensions/robots.pl - the robots extension (SM1645).
#
# A site sets its position on AI readers - may training crawlers read it, may AI
# search indexers read it, may agent fetchers (an assistant fetching for a person)
# read it - and robots.txt follows.
# The extension writes one marked block into the robots.txt of each content root of
# the site from that position, a list of crawler names that ships with each release
# (every name a vendor's own, with the page it was read on), and the site's own
# configured address. Every line outside the block is the operator's and is never
# changed.
#
# A CONTRACT extension: it declares `contract`, so it is off until an operator
# switches it on, and switched off it does nothing - the manager refuses its
# actions, and the write action asks lazysite.conf itself, because a save of the
# settings runs it as a hook, and a hook is not gated.
#
# The work lives in Lazysite::Robots, in this extension's payload lib
# (extensions/robots/lib). This file is the unit: what it is, what it owns, and the
# actions it offers.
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

    # Its own modules are in its payload lib, beside this file; --describe needs
    # none of them.
    eval { require Lazysite::Extensions; Lazysite::Extensions::add_payload_lib( Cwd::abs_path(__FILE__) ); 1 };
}

exit run(@ARGV) if !caller;

# The one note every setting carries (the settings page shows it beside each).
sub _note {
    return 'This setting governs robots.txt only. robots.txt is a request that a '
        . 'crawler may ignore, and several vendors say their agent fetcher may not '
        . 'follow it. Nothing here blocks a visitor at the server.';
}

sub describe {
    return {
        id          => 'robots',
        name        => 'Robots (AI readers)',
        description => 'Sets the site\'s position on AI readers and writes robots.txt from it. '
            . 'Three choices: whether training crawlers may read the site (default no), '
            . 'whether AI search indexers - a vendor\'s index for its AI search results - may '
            . '(default yes) and whether agent fetchers - an assistant fetching a page for a '
            . 'person - may (default yes). The extension writes one marked block, from a BEGIN to an END '
            . 'lazysite robots line, into the robots.txt of every content root of the site; '
            . 'those files are in the document root, outside the extension\'s own storage. '
            . 'The crawler names come from a list that ships with each release and cites '
            . 'each vendor\'s own page; it is never fetched. Every line outside the block is '
            . 'yours and is never changed. A robots.txt that has no block is treated as hand-written and is '
            . 'left alone until you choose to add the block, replace the file (a copy of it is kept '
            . 'in the extension\'s storage) or leave it. '
            . 'Switching the extension off removes the block and deletes a file left empty.',
        contract      => 1,
        config_file   => 'lazysite/robots/robots.conf',
        config_schema => [
            {
                key     => 'allow_training',
                label   => 'Allow AI training crawlers',
                type    => 'boolean',
                default => 'false',
                note    => _note(),
            },
            {
                key     => 'allow_search',
                label   => 'Allow AI search indexers',
                type    => 'boolean',
                default => 'true',
                note    => _note(),
            },
            {
                key     => 'allow_agents',
                label   => 'Allow AI agent fetchers',
                type    => 'boolean',
                default => 'true',
                note    => _note(),
            },
        ],
        owns => {
            storage      => ['lazysite/robots/'],
            capabilities => [],
        },
        actions => [
            { id => 'status', label => 'Status of each robots.txt', run => 'action', read => 1,
                note => 'For each content root: no file, written, out of date against the settings, '
                    . 'or hand-written (with the lines that would be added).' },
            { id => 'write', label => 'Write robots.txt now', run => 'action',
                note => 'Writes the block into each content root. A hand-written file with no block is not changed.' },
            {
                id      => 'adopt',
                label   => 'Hand-written robots.txt',
                run     => 'action',
                choices => [
                    { id => 'add', label => 'Add the block at the end and keep my lines' },
                    { id => 'replace', label => 'Replace the file with the block alone (a copy is kept)' },
                    { id => 'leave', label => 'Leave these files to me' },
                    { id => 'ask',   label => 'Decide again: forget every Leave' },
                ],
                note => 'Lists the hand-written robots.txt files waiting for a choice and what each choice does; '
                    . 'the choice you press applies to all of them at once.',
            },
            { id => 'remove', label => 'Remove the block', run => 'action', hidden => JSON::PP::true() },
        ],
        on_enable  => 'write',
        on_save    => 'write',
        on_disable => 'remove',
    };
}

sub run {
    my (@argv) = @_;
    my %opt;
    for my $i ( 0 .. $#argv ) {
        $opt{describe} = 1 if $argv[$i] eq '--describe';
        $opt{docroot}  = $argv[ $i + 1 ] // '' if $argv[$i] eq '--docroot';
        $opt{action}   = $argv[ $i + 1 ] // '' if $argv[$i] eq '--action';
        $opt{choice}   = $argv[ $i + 1 ] // '' if $argv[$i] eq '--choice';
    }
    if ( $opt{describe} ) {
        print encode_json( describe() );
        return 0;
    }
    my $docroot = $opt{docroot} // $ENV{DOCUMENT_ROOT} // '';
    my $what    = $opt{action}  // '';
    my %do      = (
        status => sub { Lazysite::Robots::do_status($docroot) },
        write  => sub { Lazysite::Robots::do_write($docroot) },
        adopt  => sub { Lazysite::Robots::do_adopt( $docroot, $opt{choice} ) },
        remove => sub { Lazysite::Robots::do_remove($docroot) },
    );
    if ( !$do{$what} ) {
        print encode_json( { ok => 0, error => 'usage: --describe | --action status|write|adopt|remove [--choice add|replace|leave|ask] --docroot DIR' } );
        return 0;
    }
    require Lazysite::Robots;
    my $r = eval { $do{$what}->() } // { ok => 0, error => ( $@ =~ s/\n\z//r ) || 'the action failed' };
    print encode_json($r);
    return 0;
}

1;

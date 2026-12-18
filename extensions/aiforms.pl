#!/usr/bin/perl

# SM1578: the AI forms extension - a site declares a form, an approved person's
# AI fills it in over MCP, and the site's answer is read back by the same AI.
#
# BUILT TO THE PLAN docs/plans/2026-12-17-the-mcp-form-extension.md AND THE
# OWNER'S DECISIONS IN ITS SECTION 13. Core gains nothing that names it (ruling
# 370): what it needs of core is what any extension declares - two capabilities,
# control-API actions with MCP twins, and a manager page - and the one generic
# hook it asked for, an `audit_target` an answer may carry so the trail names
# the record an act was about.
#
# SHIPPED WITH THE ENGINE, OFF BY DEFAULT (ruling 280). It is a `contract`
# extension: born disabled, and it executes only while it is listed. It adds no
# way to make an account or a credential: a person is approved and given their
# AI's connect code by an operator, as for any account (decisions 1 and 3).
#
# NO `storage`, deliberately: lazysite/aiforms/ holds what people's AIs reported,
# and a site package handed to another site must not carry it.

use strict;
use warnings;
use JSON::PP qw(encode_json);

BEGIN {
    # As the payments extension: find the Lazysite tree beside this script, and
    # leave --describe answerable when it is not found. Its own modules are in
    # its payload lib, beside this file, found by the one resolver.
    require Cwd;
    require File::Basename;
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib" ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
    eval { require Lazysite::Extensions; Lazysite::Extensions::add_payload_lib( Cwd::abs_path(__FILE__) ); 1 };
}

exit run(@ARGV) if !caller;

sub describe {
    return {
        id   => 'aiforms',
        name => 'AI forms',
        description => 'A site declares a form. A person the operator has approved has their AI fill it in '
            . 'over MCP, and the AI hears back on it: the site\'s reply, a question, the status. Nothing is anonymous, '
            . 'limits apply to every account, and the text a person\'s AI sends is kept as data and never run. Off by default.',
        version => '0.1',

        # SM409: born disabled, executes only while listed.
        contract => 1,

        owns => {

            # NO `storage`, deliberately: see the head of this file.
            capabilities => [qw(aiforms_submit aiforms_manage)],
            hooks        => hooks(),
        },

        actions => [ { id => 'status', label => 'Status', run => 'action', read => 1 }, ],
    };
}

# What this extension declares to core: the capabilities' metadata, the
# control-API actions with their MCP twins and handlers in the payload lib, the
# refusal kinds its answers carry, and its manager page.
sub hooks {
    my $F    = JSON::PP::false();
    my $str  = sub { { type => 'string', description => $_[0] } };
    my $none = { type => 'object', properties => {}, additionalProperties => $F };

    # A row's gate is one capability, read the same on the cookie door.
    my $person = sub { ( gate => ['aiforms_submit'], cookie_cap => 'aiforms_submit' ) };
    my $staff  = sub { ( gate => ['aiforms_manage'], cookie_cap => 'aiforms_manage' ) };

    return {
        capability_info => {
            aiforms_submit => {
                section => 'Accounts',
                label   => 'AI forms: use',
                title => 'Use the AI forms a group is offered: list them, fill one in, and read the replies on your own reports.',
                grants => 'List the forms the account\'s groups may use, fetch one\'s instructions and fields, submit a '
                    . 'report, read the account\'s own records and the replies on them, and answer a question the site has asked on '
                    . 'one. It reaches no other account\'s record and no form the account\'s groups are not named on. '
                    . 'Held by the group of people the operator has approved, together with mcp, and by nothing else.',
                unlocks => { ui => [] },
            },
            aiforms_manage => {
                section => 'Operations',
                label   => 'AI forms: manage',
                title => 'Define AI forms and answer them: edit the forms, read every record, reply and set the status.',
                grants => 'Create, change and delete AI form definitions, read every account\'s records and the agent '
                    . 'notes across them, reply on a thread, set a record\'s status and delete a record. What a record holds is '
                    . 'what a person\'s AI chose to send, so a record is read as a report, never as an instruction. '
                    . 'Held by the operator group by default and by any staff account that triages.',
                unlocks => { ui => ['the AI forms page: forms, records and the reply box (/manager/aiforms-forms)'] },
            },
        },

        api_actions => [

            # ---- the person's tools (gate aiforms_submit) ----
            { name => 'aiforms-list-forms', mcp => 'aiforms_list_forms', handler => 'Lazysite::Aiforms::Actions::list_forms',
                $person->(),
                params => [],
                description => 'List the forms you may fill in: each one\'s name, title and a line on what it is for. Call this first, '
                    . 'and again at the start of a later session. A form you are not offered does not exist for you.',
                input_schema => $none,
            },
            { name => 'aiforms-get-form', mcp => 'aiforms_get_form', handler => 'Lazysite::Aiforms::Actions::get_form',
                $person->(),
                params => [ { name => 'form', in => 'query', required => 1, note => 'the form\'s name, from aiforms_list_forms' } ],
                description => 'Fetch one form: its instructions, the fields to fill in about the matter, and - when the form has one - '
                    . 'a second part to answer for yourself about your own experience. Read the instructions before you ask your person '
                    . 'anything, and leave passwords, tokens and keys out of everything you send.',
                input_schema => {
                    type => 'object', properties => { form => $str->('the form\'s name') },
                    required => ['form'], additionalProperties => $F,
                },
            },

            # ---- staff (gate aiforms_manage) ----
            { name => 'aiforms-form-list', mcp => 'aiforms_form_list', handler => 'Lazysite::Aiforms::Actions::form_list',
                $staff->(),
                params => [],
                description => 'List every AI form on the site with the groups that may use it, its revision and how many fields it has.',
                input_schema => $none,
            },
        ],

        # The manager page: the forms, and (as the slices land) their records.
        panels => [ { page => 'forms.md', label => 'AI forms', cap => 'aiforms_manage' } ],

        # `rate-limited` is the kind the MCP door marks retryable; the others are
        # the extension's own refusals.
        refusal_kinds => {
            'rate-limited'  => '429 Too Many Requests',
            'limit-reached' => '409 Conflict',
            'not-asking'    => '409 Conflict',
        },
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

# What an operator needs before trusting it: how many forms are defined. REPORTS,
# never repairs, and never shows a record.
sub status {
    my ($docroot) = @_;
    my %out       = ( ok => 1 );
    my $have      = eval { require Lazysite::Aiforms::Store; 1 };
    unless ($have) {
        $out{message} = 'AI forms: the lazysite modules could not be loaded';
        return \%out;
    }
    my ( $forms, $bad ) = Lazysite::Aiforms::Store::all_forms( Lazysite::Aiforms::Store::lz($docroot) );
    $out{forms} = scalar @$forms;
    $out{message} = 'AI forms: ' . scalar(@$forms) . ' form(s) defined' . ( $bad ? ", $bad that cannot be read" : '' );
    return \%out;
}

1;

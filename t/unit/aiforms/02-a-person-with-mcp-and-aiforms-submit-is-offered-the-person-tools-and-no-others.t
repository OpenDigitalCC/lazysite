#!/usr/bin/perl
# SM1578 (slice 1): A PERSON WHO HOLDS mcp AND aiforms_submit IS OFFERED THE
# PERSON'S TOOLS AND NO OTHERS - and the first MCP twin of a shipped extension to
# run end to end through the real door.
#
# Through the real MCP server as a child, with a verified bearer:
#
#   * `tools/list` for a reporter shows the person's tools and none of the staff's;
#   * a staff account (aiforms_manage, no aiforms_submit) is offered the staff tools
#     and not the person's;
#   * an account holding mcp alone sees neither; an anonymous caller sees only the
#     introspection tools;
#   * calling a staff tool as a reporter is refused at the door, naming the
#     capability, and the attempt is audited;
#   * a reporter whose group reaches no domain at all (no dav_scope) can still list
#     and fetch a form: the tools are not instance-wide, so the confined-grant
#     refusal does not apply.
#
# Sabotage: gate aiforms_list_forms on aiforms_manage in aiforms.pl and a reporter
# is not offered it - this fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_account aif_mcp aif_tool aif_put_form aif_bug_form aif_audit_lines);

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my $d = aif_site();
aif_account( $d, 'rita',  ['reporters'], [qw(mcp aiforms_submit)] );
aif_account( $d, 'sam',   ['triage'],    [qw(mcp aiforms_manage)] );
aif_account( $d, 'plain', ['plainmcp'],  [qw(mcp)] );
aif_put_form( $d, aif_bug_form() );

sub names {
    my ($who) = @_;
    my $r = aif_mcp( $d, $who, 'tools/list' );
    return sort map { $_->{name} } @{ $r->{result}{tools} || [] };
}
sub mine { return grep {/\Aaiforms_/} @_ }

subtest 'a reporter is offered the person\'s tools and no staff tool' => sub {
    my @t = mine( names('rita') );
    is_deeply( \@t, [qw(aiforms_answer aiforms_get_form aiforms_list_forms aiforms_my_records aiforms_read_record aiforms_submit)], 'the six person tools' ) or diag explain \@t;
};

subtest 'staff are offered the staff tools and not the person\'s' => sub {
    my @t = mine( names('sam') );
    is_deeply( \@t, [qw(aiforms_agent_notes aiforms_form_delete aiforms_form_list aiforms_form_read aiforms_form_save aiforms_list_records aiforms_read_record_staff aiforms_record_delete aiforms_reply aiforms_set_status aiforms_template_copy aiforms_template_list)], 'the twelve staff tools' ) or diag explain \@t;
};

subtest 'mcp alone sees neither, and an anonymous caller only introspection' => sub {
    is_deeply( [ mine( names('plain') ) ], [], 'a caller holding mcp alone is offered none' );
    my @anon = names(undef);
    is_deeply( [ mine(@anon) ], [], 'an anonymous caller is offered none' );
    ok( ( grep { $_ eq 'whoami' } @anon ) && ( grep { $_ eq 'describe_capabilities' } @anon ), 'only the introspection tools' );
};

subtest 'a staff tool called by a reporter is refused at the door, naming the capability, and audited' => sub {
    my $r = aif_tool( $d, 'rita', 'aiforms_form_list' );
    ok( $r->{_rpc_error}, 'refused' ) or diag explain $r;
    like( $r->{_rpc_error}{message}, qr/aiforms_manage/, 'naming the capability' );
    ok( ( grep { /\| rita \| aiforms_form_list \|/ && /\| fail \|/ } aif_audit_lines($d) ), 'the refusal is in the audit trail' )
        or diag join "\n", aif_audit_lines($d);
    my $s = aif_tool( $d, 'sam', 'aiforms_list_forms' );
    ok( $s->{_rpc_error}, 'and a staff account with no aiforms_submit cannot call the person\'s tool' );
};

subtest 'a person with no domain reach can list and fetch a form' => sub {
    my $who = aif_tool( $d, 'rita', 'whoami' );
    my $scopes = $who->{dav_scopes} // $who->{scopes} // [];
    is( scalar @{ ref $scopes eq 'ARRAY' ? $scopes : [] }, 0, 'the account has no domain scope at all' );
    my $l = aif_tool( $d, 'rita', 'aiforms_list_forms' );
    ok( $l->{ok}, 'the list is answered, not refused as instance-wide' ) or diag explain $l;
    is( $l->{count}, 1, 'one form' );
    my $g = aif_tool( $d, 'rita', 'aiforms_get_form', { form => 'bug-report' } );
    ok( $g->{ok}, 'the form is fetched' ) or diag explain $g;
};

done_testing();

#!/usr/bin/perl
# SM1578 (slice 4): A FORM IS COPIED FROM A TEMPLATE, SAVED WITH A NEW REVISION AND
# REMOVED, AND ITS RECORDS STAY.
#
# Through the real MCP server as staff. The lazysite bug-report template is listed and
# copied under a name of the operator's choosing, offered to no group until one is
# named; a name in use is refused, never overwritten. The copy is a form a reporter
# can fill in once the group is set (version, exact error text, repeatable; and the
# agent's own category, area and text). A saved definition is checked whole (every
# problem refused with what to put right, nothing written); saving over a form raises
# its revision by one, and a record made earlier keeps the revision it was made
# against. Removing a form leaves its records readable. The person's capability
# reaches none of these tools.
#
# Sabotage: take the revision raise out of Editor::form_save and the revision stays 1;
# let check() pass a field type that is none and the invalid subtest fails.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_account aif_tool aif_slurp);

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my $d = aif_site();
aif_account( $d, 'rita', ['reporters'], [qw(mcp aiforms_submit)] );
aif_account( $d, 'sam',  ['triage'],    [qw(mcp aiforms_manage)] );
sub staff { return aif_tool( $d, 'sam', @_ ) }

subtest 'the lazysite bug-report template is listed and copied' => sub {
    my $l = staff('aiforms_template_list');
    is_deeply( [ map { $_->{name} } @{ $l->{templates} } ], ['lazysite-bug-report'], 'one template' ) or diag explain $l;
    my $c = staff( 'aiforms_template_copy', { template => 'lazysite-bug-report', name => 'bug-report' } );
    ok( $c->{ok}, 'copied' ) or diag explain $c;
    is( $c->{rev}, 1, 'at revision 1' );
    my $r = staff( 'aiforms_form_read', { name => 'bug-report' } );
    is_deeply( $r->{form}{groups}, [], 'offered to no group yet' );
    is( aif_tool( $d, 'rita', 'aiforms_list_forms' )->{count}, 0, 'so the reporter sees nothing' );
    ok( ( grep { $_->{name} eq 'error_text' && $_->{required} } @{ $r->{form}{fields} } ), 'the exact error text is asked, and required' );
    ok( ( grep { $_->{name} eq 'category' && $_->{type} eq 'choice' } @{ $r->{form}{agent_fields} } ), 'and the agent is asked for a category' );
    is( staff( 'aiforms_template_copy', { template => 'lazysite-bug-report', name => 'bug-report' } )->{kind}, 'invalid', 'a name in use is refused' );
    is( staff( 'aiforms_template_copy', { template => 'nope', name => 'x' } )->{kind}, 'not-found', 'a template that is not there' );
    is( staff( 'aiforms_template_copy', { template => 'lazysite-bug-report', name => '../x' } )->{kind}, 'invalid', 'a name that is no name' );
};

subtest 'saving a definition offers it, and raises the revision' => sub {
    my $form = staff( 'aiforms_form_read', { name => 'bug-report' } )->{form};
    $form->{groups} = ['reporters'];
    my $s = staff( 'aiforms_form_save', { form => $form } );
    ok( $s->{ok}, 'saved' ) or diag explain $s;
    is( $s->{rev}, 2, 'the revision went up by one' );
    ok( !$s->{created}, 'and says the form existed' );
    my $f = aif_tool( $d, 'rita', 'aiforms_get_form', { form => 'bug-report' } );
    is( $f->{form}{rev}, 2, 'the reporter is told revision 2' );
    my $sub = aif_tool( $d, 'rita', 'aiforms_submit', { form => 'bug-report',
            fields => { summary => 's', version => '0.17.13', error_text => 'it broke' }, agent => { category => 'errors', area => 'x', text => 't' } } );
    ok( $sub->{ok}, 'a reporter submits to the copy' ) or diag explain $sub;
    my ($file) = glob("$d/lazysite/aiforms/records/*.json");
    is( decode_json( aif_slurp($file) )->{form_rev}, 2, 'the record carries the revision' );
    $form->{title} = 'A fault in lazysite, third edition';
    is( staff( 'aiforms_form_save', { form => $form } )->{rev}, 3, 'saved again, revision 3' );
    is( decode_json( aif_slurp($file) )->{form_rev}, 2, 'the earlier record still says 2' );
    my $new = { %$form, name => 'second-form' };
    my $n = staff( 'aiforms_form_save', { form => $new } );
    ok( $n->{created}, 'a new name makes a new form, revision 1' );
    is( $n->{rev}, 1, 'at 1' );
};

subtest 'a definition that is wrong is refused whole and nothing is written' => sub {
    my $base = staff( 'aiforms_form_read', { name => 'bug-report' } )->{form};
    my $count = sub { scalar( () = glob("$d/lazysite/aiforms/forms/*.json") ) };
    my $before = $count->();
    my %bad = (
        'a name with capitals'     => { %$base, name  => 'Bug' },
        'no title'                 => { %$base, title => '' },
        'a field type that is none' => { %$base, name => 'x1', fields => [ { name => 'a', type => 'blob' } ] },
        'a repeated field name'    => { %$base, name => 'x2', fields => [ { name => 'a', type => 'text' }, { name => 'a', type => 'text' } ] },
        'a choice with no choices' => { %$base, name => 'x3', fields => [ { name => 'a', type => 'choice' } ] },
        'no fields'                => { %$base, name => 'x4', fields => [] },
        'a max over 8000'          => { %$base, name => 'x5', fields => [ { name => 'a', type => 'text', max => 9000 } ] },
        'groups that is not a list' => { %$base, name => 'x6', groups => 'reporters' },
    );
    for my $why ( sort keys %bad ) {
        my $r = staff( 'aiforms_form_save', { form => $bad{$why} } );
        is( $r->{kind}, 'invalid', "$why: refused" ) or diag explain $r;
    }
    is( $count->(), $before, 'no form file was written' );
};

subtest 'removing a form leaves its records' => sub {
    my $d1 = staff( 'aiforms_form_delete', { name => 'second-form' } );
    ok( $d1->{ok}, 'second-form removed' ) or diag explain $d1;
    is( staff( 'aiforms_form_delete', { name => 'second-form' } )->{kind}, 'not-found', 'and gone' );
    ok( staff( 'aiforms_form_delete', { name => 'bug-report' } )->{ok}, 'the form with a record is removed too' );
    is( aif_tool( $d, 'rita', 'aiforms_list_forms' )->{count}, 0, 'the reporter is offered nothing' );
    is( scalar( () = glob("$d/lazysite/aiforms/records/*.json") ), 1, 'the record is still on disk' );
    is( aif_tool( $d, 'rita', 'aiforms_my_records' )->{count}, 1, 'and still hers' );
    is( staff('aiforms_list_records')->{matched}, 1, 'and staff\'s' );
};

subtest 'the person\'s capability reaches none of the form tools' => sub {
    for my $t (qw(aiforms_template_list aiforms_template_copy aiforms_form_read aiforms_form_save aiforms_form_delete)) {
        ok( aif_tool( $d, 'rita', $t, { template => 'lazysite-bug-report', name => 'zz', form => {} } )->{_rpc_error}, "$t is refused to a reporter" );
    }
};

done_testing();

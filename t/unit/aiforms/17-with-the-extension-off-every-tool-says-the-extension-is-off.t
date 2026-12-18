#!/usr/bin/perl
# SM1578 (slice 1): WITH THE EXTENSION OFF, EVERY TOOL SAYS THE EXTENSION IS OFF.
#
# The extension is installed and its declaration indexed, but lazysite.conf does
# not list it (a disable whose index rebuild failed, or the born-off state). From
# the MCP door and from the control API, each of the extension's actions answers
# kind `disabled` - "This extension (AI forms) is off" - and runs nothing: no
# directory is made under lazysite/aiforms/, no record is written. The tool listing
# does not change with the toggle (a capability stays grantable and a tool known),
# which is the declared view's job. Turned on again, the same call is answered.
#
# Sabotage: take the enabled check out of Declared::run_action and the "off" subtest
# runs the handler and lists the form - this fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_account aif_mcp aif_tool aif_api aif_put_form aif_bug_form);

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';

my $d = aif_site();
aif_account( $d, 'rita', ['reporters'], [qw(mcp api aiforms_submit)] );
aif_account( $d, 'sam',  ['triage'],    [qw(mcp api aiforms_manage)] );
aif_put_form( $d, aif_bug_form() );

my $ON = "site_name: T\ncontrol_api_enabled: true\nmcp_enabled: true\nextensions:\n  - extensions/aiforms.pl\n";
my $OFF = "site_name: T\ncontrol_api_enabled: true\nmcp_enabled: true\n";
sub conf { my ($c) = @_; open my $fh, '>', "$d/lazysite/lazysite.conf" or die $!; print {$fh} $c; close $fh }

subtest 'on, a person is answered' => sub {
    my $l = aif_tool( $d, 'rita', 'aiforms_list_forms' );
    ok( $l->{ok} && $l->{count} == 1, 'the form is listed' ) or diag explain $l;
};

subtest 'off in the conf while the index still lists it: every tool, on both doors, says off' => sub {
    conf($OFF);
    for my $c ( [ rita => 'aiforms_list_forms', {} ], [ rita => 'aiforms_get_form', { form => 'bug-report' } ], [ sam => 'aiforms_form_list', {} ] ) {
        my ( $who, $tool, $args ) = @$c;
        my $r = aif_tool( $d, $who, $tool, $args );
        ok( !$r->{ok}, "$tool over MCP: refused" ) or diag explain $r;
        is( $r->{kind}, 'disabled', "$tool: as disabled" );
        like( $r->{error}, qr/This extension \(AI forms\) is off/, "$tool: saying so" );
        ok( !exists $r->{forms} && !exists $r->{form}, "$tool: and carrying no form" );
    }
    my $api = aif_api( $d, 'rita', 'aiforms-list-forms' );
    is( $api->{kind}, 'disabled', 'the control API says off too' );
    like( $api->{error}, qr/is off/, 'in the same words' );
    ok( !-e "$d/lazysite/aiforms/records", 'and nothing was made for a record' );
};

subtest 'the listing does not change with the toggle, and on again it answers' => sub {
    my $r = aif_mcp( $d, 'rita', 'tools/list' );
    ok( ( grep { $_->{name} eq 'aiforms_list_forms' } @{ $r->{result}{tools} || [] } ), 'the tool is still listed while off' );
    conf($ON);
    my $l = aif_tool( $d, 'rita', 'aiforms_list_forms' );
    ok( $l->{ok} && $l->{count} == 1, 'on again, it is answered' ) or diag explain $l;
};

done_testing();

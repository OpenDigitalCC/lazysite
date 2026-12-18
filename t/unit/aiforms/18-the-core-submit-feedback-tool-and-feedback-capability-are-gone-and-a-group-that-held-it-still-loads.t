#!/usr/bin/perl
# SM1578 (slice 5): THE CORE submit_feedback TOOL AND feedback CAPABILITY ARE GONE, AND
# A GROUP THAT HELD IT STILL LOADS.
#
# The owner's decision 4: AI forms replaces the core feedback tool in the same
# release. So that nothing is left half-removed, this shows each place it lived:
#   * the MCP door no longer has the tool (an unknown tool, for every caller, and
#     nothing is written under lazysite/feedback/);
#   * the capability is in no list the engine keeps (the grantable keys, the
#     capability map, the grid labels);
#   * and THE MIGRATION POINT the plan could not verify: a group on a site that
#     upgrades may still hold `feedback: 1` in its settings file. The file loads, the
#     group's other capabilities are unchanged, the retired key is not a capability
#     the account holds, and the tool the capability once opened is not callable.
#   * the files an earlier release left in lazysite/feedback/ are not touched.
#
# Sabotage: put `feedback` back in @CAP_KEYS in lib/Lazysite/Auth/Settings.pm and the
# second subtest fails; give the group file a value that breaks the loader and the
# third subtest fails.
use strict;
use warnings;
use Test::More;
use JSON::PP qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use AiformsFixture qw(aif_site aif_account aif_tool aif_slurp);
use TestHelper qw(repo_root run_child);
use Lazysite::Auth::Settings ();
use Lazysite::Capabilities   ();

$ENV{LAZYSITE_LOG_LEVEL} = 'ERROR';
my $root = repo_root();

subtest 'the engine keeps no feedback capability and no feedback tool' => sub {
    ok( !( grep { $_ eq 'feedback' } @Lazysite::Auth::Settings::CAP_KEYS ), 'feedback is not a grantable capability key' );
    ok( !( grep { $_ eq 'feedback' } Lazysite::Capabilities::capability_keys() ), 'nor a key the capability map knows' );
    my $mcp = aif_slurp("$root/lazysite-mcp.pl");
    unlike( $mcp, qr/submit_feedback|_submit_feedback/, 'lazysite-mcp.pl names no submit_feedback' );
    unlike( aif_slurp("$root/starter/manager/groups.md"),  qr/'feedback'/, 'the groups page has no feedback row' );
    unlike( aif_slurp("$root/starter/manager/users.md"),   qr/feedback:/,  'the users page has no feedback label' );
    unlike( aif_slurp("$root/docs/reference/capability-map.md"), qr/^feedback \|/m, 'the capability map has no feedback row' );
};

my $d = aif_site();
aif_account( $d, 'rita', ['ops'], [qw(mcp manage_content)] );

subtest 'the tool is an unknown tool for everyone, and nothing is written' => sub {
    my $r = aif_tool( $d, 'rita', 'submit_feedback', { summary => 'hello' } );
    ok( $r->{_rpc_error}, 'refused' ) or diag explain $r;
    is( $r->{_rpc_error}{code}, -32602, 'as an unknown tool' );
    ok( !-e "$d/lazysite/feedback", 'and no feedback directory was made' );
};

subtest 'a group that held the capability still loads, and keeps what else it held' => sub {
    my $p = "$d/lazysite/auth/groups-settings.json";
    my $s = decode_json( aif_slurp($p) );
    ok( ref $s->{ops} eq 'HASH' && $s->{ops}{manage_content}, 'the group holds manage_content before' ) or diag encode_json($s);
    $s->{ops}{feedback} = 1;
    open my $fh, '>', $p or die $!;
    print {$fh} JSON::PP->new->canonical->encode($s);
    close $fh;

    my $gr = run_child( [ $^X, "-I$root/lib", "$root/tools/lazysite-users.pl", '--api', '--docroot', $d ],
        stdin => encode_json( { action => 'group-settings-get' } ), stderr => 'merge' );
    my $got = eval { decode_json( $gr->{out} ) } || {};
    ok( $got->{ok} && $got->{groups}{ops}{caps}{manage_content}, 'the users tool reads the file with the retired key in it' ) or diag $gr->{out};
    my $who = aif_tool( $d, 'rita', 'whoami' );
    ok( $who->{ok}, 'the account still signs in over MCP' ) or diag explain $who;
    ok( $who->{capabilities}{manage_content}, 'and still holds manage_content' ) or diag explain $who;
    ok( !$who->{capabilities}{feedback}, 'and holds no feedback capability' ) or diag explain $who->{capabilities};
    my $call = aif_tool( $d, 'rita', 'submit_feedback', { summary => 'still here?' } );
    is( $call->{_rpc_error}{code}, -32602, 'the tool it once opened is not there' );
    my $page = aif_tool( $d, 'rita', 'list_pages' );
    ok( $page->{ok} || $page->{pages} || !$page->{_rpc_error}, 'and its other tools work' ) or diag explain $page;
};

subtest 'files an earlier release left are not touched' => sub {
    mkdir "$d/lazysite/feedback" or die $!;
    my $f = "$d/lazysite/feedback/20260101-000000-rita.json";
    open my $fh, '>', $f or die $!;
    print {$fh} '{"summary":"an old report"}';
    close $fh;
    aif_tool( $d, 'rita', 'whoami' );
    aif_tool( $d, 'rita', 'submit_feedback', { summary => 'x' } );
    is( aif_slurp($f), '{"summary":"an old report"}', 'the old file is as it was' );
    my @left = glob("$d/lazysite/feedback/*");
    is( scalar @left, 1, 'and nothing new is beside it' );
};

done_testing();

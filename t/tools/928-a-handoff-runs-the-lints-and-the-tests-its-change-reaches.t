#!/usr/bin/perl
# SM1550: A HANDOFF RUNS ALL OF t/lint/ AND THE TESTS ITS CHANGE REACHES, AND SAYS WHICH AND WHY.
#
# tools/handoff.sh gives tools/precheck.sh LAZYSITE_PRECHECK_HANDOFF=1. The precheck then selects, by the
# one map (tools/precheck-areas.pl, through tools/precheck-select.sh --widen):
#   - a change to one extension's file: that extension's tests and all of t/lint/, nothing unrelated;
#   - a change under lib/, or t/lib/, or to a runner (tools/suite.sh, tools/heavy-*.sh ...): the whole
#     suite, with "widened to the whole suite: PATH is REASON";
#   - a path the map does not know: the whole suite, the same way;
# and prints the selection with each test's reason and writes it to tmp/handoff-selection.txt and,
# beside the test history, selections/COMMIT.txt.
#
# Driven through the real precheck.sh, precheck-select.sh and precheck-areas.pl in a scratch repository,
# with a `prove` on PATH that records what it was asked to run. No real suite runs.
#
# Sabotage: make widen_reason in tools/precheck-areas.pl ignore lib/ and the lib/ subtest fails.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Copy qw(copy);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd run_child);
use RecorderCopy qw(copy_recorder);

my $root = repo_root();

# The runner this test runs under may have named the real store: nothing here may reach it.
delete @ENV{ grep { /^LAZYSITE_(?:TEST_|PRECHECK_)/ } keys %ENV };

sub spit {
    my ( $p, $t ) = @_;
    ( my $d = $p ) =~ s{/[^/]+$}{};
    make_path($d);
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
}
sub slurp { open my $f, '<', $_[0] or return ''; local $/; my $t = <$f>; close $f; $t }

sub git {
    my ( $d, @a ) = @_;
    my $o = run_child( [ 'git', '-C', $d, @a ], stderr => 'inherit' )->{out};
    die "git @a: exit $?" if $?;
    chomp $o;
    return $o;
}

my %TREE = (
    't/lint/01-a-lint.t'                     => "1;\n",
    't/lint/53-a-changelog-lint.t'           => "1;\n",
    't/unit/odoo/01-an-odoo-test.t'          => "1;\n",
    't/unit/payments/01-a-payments-test.t'   => "1;\n",
    't/unit/lib/01-a-lib-test.t'             => "1;\n",
    't/unit/tools/01-a-tools-test.t'         => "1;\n",
    'extensions/odoo/lib/Engine.pm'          => "package Engine;\n1;\n",
    'lib/Lazysite/Thing.pm'                  => "package Lazysite::Thing;\n1;\n",
    'tools/suite.sh'                         => "true\n",
    'tools/heavy-extra.sh'                   => "true\n",
    't/lib/Helper.pm'                        => "package Helper;\n1;\n",
    'docs/DEVELOPER.md'                      => "# a document\n",
);

# A scratch tree with the real precheck, BASE on main and CHANGE committed on a branch. Returns
# { ran => {file => 1}, out => the precheck's output, dir => the tree, commit => the branch's SHA }.
sub handoff_precheck {
    my ($change) = @_;
    my $d = tempdir( CLEANUP => 1 );
    git( $d, 'init',   '-q',         '-b', 'main' );
    git( $d, 'config', 'user.email', 't@example.invalid' );
    git( $d, 'config', 'user.name',  't' );
    make_path( "$d/tools", "$d/tmp" );
    copy( "$root/tools/$_", "$d/tools/$_" ) or die "$_: $!" for qw(precheck.sh precheck-areas.pl precheck-select.sh heavy-lock.sh);
    copy_recorder( $root, $d );
    spit( "$d/$_", $TREE{$_} ) for keys %TREE;
    spit( "$d/bin/prove", qq{#!/bin/sh\necho "\$*" > "\$STUB_CALLS"\necho "Files=1, Tests=1"\n} );
    chmod 0755, "$d/bin/prove";
    spit( "$d/.gitignore", "tmp/\nbin/\ncalls\nstore/\n" );
    git( $d, 'add',      '-A' );
    git( $d, 'commit',   '-q', '-m', 'base' );
    git( $d, 'checkout', '-q', '-b', 'claude/the-change' );
    spit( "$d/$_", $change->{$_} ) for keys %$change;
    git( $d, 'add',    '-A' );
    git( $d, 'commit', '-q', '-m', 'the change' );

    local $ENV{PATH}                       = "$d/bin:$ENV{PATH}";
    local $ENV{STUB_CALLS}                 = "$d/calls";
    local $ENV{LAZYSITE_PRECHECK_HANDOFF}  = 1;
    local $ENV{LAZYSITE_TEST_HISTORY}      = "$d/store";
    my $out = run_cmd( 'bash', "$d/tools/precheck.sh", 'main' );
    is( $? >> 8, 0, 'the precheck passed' ) or diag($out);
    return { ran => { map { $_ => 1 } split ' ', slurp("$d/calls") }, out => $out, dir => $d, commit => git( $d, 'rev-parse', '--short=12', 'HEAD' ) };
}

# A widened selection lists every test in the selection file; its whole-suite part runs on the build machine
# (tools/handoff.sh, t/tools/930), so here prove is given the lints only.
sub whole_suite_selected {
    my ( $r, $what ) = @_;
    my $sel = slurp("$r->{dir}/tmp/handoff-selection.txt");
    like( $sel, qr{^t/unit/payments/01-a-payments-test\.t\t}m, "$what: the selection holds every test" );
    like( $sel, qr{^t/unit/odoo/01-an-odoo-test\.t\t}m, "$what: unrelated areas too" );
    ok( $r->{ran}{'t/lint/01-a-lint.t'}, "$what: the lints run here" );
    ok( !$r->{ran}{'t/unit/payments/01-a-payments-test.t'}, "$what: the suite is not run here" );
    return;
}

subtest "a change to one extension's file selects that extension's tests and all of t/lint/" => sub {
    my $r = handoff_precheck( { 'extensions/odoo/lib/Engine.pm' => "package Engine;\n2;\n" } );
    ok( $r->{ran}{'t/unit/odoo/01-an-odoo-test.t'}, 'the extension tests ran' );
    ok( $r->{ran}{'t/lint/01-a-lint.t'} && $r->{ran}{'t/lint/53-a-changelog-lint.t'},
        'and every lint, the changelog lint too though CHANGELOG.md did not change' );
    ok( !$r->{ran}{'t/unit/payments/01-a-payments-test.t'}, 'but not another extension' );
    ok( !$r->{ran}{'t/unit/lib/01-a-lib-test.t'},           'nor the library tests' );
    ok( !$r->{ran}{'t/unit/tools/01-a-tools-test.t'},       'nor the tools tests' );
    unlike( $r->{out}, qr/widened/, 'and it did not widen' );
    like( $r->{out}, qr{t/unit/odoo/01-an-odoo-test\.t  \(covers extensions/odoo/lib/Engine\.pm}, 'the selection printed says why the test is there' );
};

subtest 'a change under lib/ widens to the whole suite and says why' => sub {
    my $r = handoff_precheck( { 'lib/Lazysite/Thing.pm' => "package Lazysite::Thing;\n2;\n" } );
    like( $r->{out}, qr{widened to the whole suite: lib/Lazysite/Thing\.pm is shared library code}, 'the reason names the path' );
    whole_suite_selected( $r, 'a library change' );
};

subtest 'a test helper, and a runner or harness file, widen too' => sub {
    for my $path ( 't/lib/Helper.pm', 'tools/suite.sh', 'tools/heavy-extra.sh' ) {
        my $r = handoff_precheck( { $path => $TREE{$path} . ( $path =~ /\.pm$/ ? "2;\n" : "# changed\n" ) } );
        like( $r->{out}, qr{widened to the whole suite: \Q$path\E is }, "$path widens" );
        whole_suite_selected( $r, $path );
    }
};

subtest 'a path the map does not know widens' => sub {
    my $r = handoff_precheck( { 'starter/unmapped.dat' => "data\n" } );
    like( $r->{out}, qr{widened to the whole suite: starter/unmapped\.dat is a path the area map does not know}, 'it says so' );
    whole_suite_selected( $r, 'an unknown path' );
};

subtest 'a document alone does not widen' => sub {
    my $r = handoff_precheck( { 'docs/DEVELOPER.md' => "# a document\nchanged\n" } );
    unlike( $r->{out}, qr/widened/, 'a markdown file is read by the lints only' );
    ok( !$r->{ran}{'t/unit/payments/01-a-payments-test.t'}, 'no test of an area ran' );
};

subtest 'the selection is written with its reasons, beside the handoff record and the test history' => sub {
    my $r = handoff_precheck( { 'extensions/odoo/lib/Engine.pm' => "package Engine;\n3;\n" } );
    my $own = slurp("$r->{dir}/tmp/handoff-selection.txt");
    like( $own, qr/^branch: claude\/the-change$/m, 'the branch' );
    like( $own, qr/^commit: \Q$r->{commit}\E$/m, 'the commit' );
    like( $own, qr/^merge-base: [0-9a-f]{40}$/m, 'the merge base it was chosen against' );
    like( $own, qr{^t/lint/01-a-lint\.t\ta lint: all of t/lint/ always runs$}m, 'a lint, with its reason' );
    like( $own, qr{^t/unit/odoo/01-an-odoo-test\.t\tcovers extensions/odoo/lib/Engine\.pm \(area row extensions/odoo/lib/\)$}m,
        'a reached test, with the path that reached it' );
    is( slurp("$r->{dir}/store/selections/$r->{commit}.txt"), $own, 'the test history keeps the same file under the commit' );

    my $w = handoff_precheck( { 'lib/Lazysite/Thing.pm' => "package Lazysite::Thing;\n3;\n" } );
    my $wide = slurp("$w->{dir}/tmp/handoff-selection.txt");
    like( $wide, qr{^# widened to the whole suite: lib/Lazysite/Thing\.pm is }m, 'a widened selection says why in the file' );
    like( $wide, qr{^t/unit/payments/01-a-payments-test\.t\twhole suite: lib/Lazysite/Thing\.pm widened it$}m, 'and gives each test that reason' );
};

subtest 'without the handoff flag the precheck is as it was: no widening, no record' => sub {
    my $sel = run_cmd( 'bash', "$root/tools/precheck-select.sh", 'lib/Lazysite/Thing.pm' );
    unlike( $sel, qr{^t/unit/(?:odoo|payments|tools)/}m, 'precheck-select.sh alone (a patch gate) does not widen on lib/' );
};

done_testing();

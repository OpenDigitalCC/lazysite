#!/usr/bin/perl
# SM1545: THE BUILD CHECKS THE RECEIPT; IT DOES NOT TRUST IT.
#
# A gate receipt - from a local gate or from the build machine (tools/gate-remote.sh) - must
# name the commit SHA, the tree hash, the version, the channel and the host it was gated on.
# `release.sh build` refuses one whose sha, tree, version or channel is not what it is about to
# use, or that names no host, and the refusal names the field that differs. The real release.sh
# runs in the scratch repository of t/lib/ReleaseRig.pm (its gate steps are stand-ins).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use ReleaseRig qw(spit slurp git commit rig_repo rig_release rig_receipt rig_notes);

sub build {
    my ( $d, @extra ) = @_;
    return rig_release( $d, {}, 'build', '0.1.1', '--notes', rig_notes(), @extra );
}

# Refused with exit 1, naming FIELD, and nothing was tagged.
sub refused {
    my ( $label, $d, $field, @extra ) = @_;
    my ( $rc, $out ) = build( $d, @extra );
    is( $rc, 1, "$label: the build is refused" ) or diag($out);
    like( $out, qr/(?:does not match this build: its|the gate receipt's) \Q$field\E differs/, "$label: the refusal names the field $field" ) or diag($out);
    is( git( $d, 'tag', '-l', 'v0.1.1' ), '', "$label: nothing was tagged" );
}

subtest 'a gate leaves a receipt that names the commit, the tree and the host, and the build takes it' => sub {
    my $d    = rig_repo();
    my $main = git( $d, 'rev-parse', 'main' );
    my ( $rc, $out ) = rig_release( $d, {}, 'gate', '0.1.1', '--commit', $main );
    is( $rc, 0, 'a local gate passes' ) or return diag($out);
    my $r = slurp("$d/tmp/release-gate/0.1.1/receipt");
    like( $r, qr/^sha=\Q$main\E$/m, 'the receipt names the commit' );
    like( $r, qr/^tree=\Q${\ git( $d, 'rev-parse', 'main^{tree}' )}\E$/m, '...and its tree' );
    like( $r, qr/^host=\S+$/m, '...and the host' );
    ( $rc, $out ) = build($d);
    is( $rc, 0, 'a local gate receipt is checked the same way, and passes' ) or diag($out);
};

subtest 'a receipt with a different sha is refused, naming sha' => sub {
    my $d = rig_repo();
    rig_receipt( $d, sha => 'deadbeef' x 5, tree => '0' x 40 );
    refused( 'no such commit', $d, 'sha' );
    # A receipt for a commit main has moved past by more than release material.
    $d = rig_repo();
    rig_receipt($d);
    spit( "$d/lib-change.txt", "code\n" );
    commit( $d, 'a change the gate did not see' );
    refused( 'main moved on', $d, 'sha' );
};

subtest 'a receipt with a different tree is refused, naming tree' => sub {
    my $d = rig_repo();
    rig_receipt( $d, tree => '0' x 40 );
    refused( 'another tree', $d, 'tree' );
    rig_receipt( $d, tree => undef );
    refused( 'no tree', $d, 'tree' );
};

subtest 'a receipt for another version is refused, naming version' => sub {
    my $d = rig_repo();
    rig_receipt( $d, dir => '0.1.1', version => '0.1.2' );
    refused( 'another version', $d, 'version' );
};

subtest 'a receipt for another channel is refused, naming channel' => sub {
    my $d = rig_repo();
    rig_receipt( $d, channel => 'beta' );
    refused( 'another channel', $d, 'channel' );
};

subtest 'a receipt that names no host is refused, naming host' => sub {
    my $d = rig_repo();
    rig_receipt( $d, host => undef );
    refused( 'no host', $d, 'host' );
};

subtest 'a receipt that does not say pass is refused, naming result' => sub {
    my $d = rig_repo();
    rig_receipt( $d, result => 'fail' );
    refused( 'result', $d, 'result' );
};

done_testing();

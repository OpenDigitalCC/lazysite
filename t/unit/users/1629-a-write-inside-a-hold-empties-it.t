#!/usr/bin/perl
# SM1628: a write inside a hold of the stores empties the hold, and a hold is one at a time.
#
# Lazysite::Auth::Settings::hold_stores keeps what a successful read of the settings store, the
# group store and the groups file returned, for the list that opened it. A write made while it
# is open must not leave the list reading the superseded file: _write_json_atomic (behind
# write_group_settings and write_settings) and the tool's write_groups each empty it. Nothing
# held the two emptying lines: with both removed every other test passed.
#
# Held here, in the tool's own process (t/lib/HeldProbe.pm runs the scenario in place of the
# first step of a users-page request):
#   1. under a hold, read, write through write_group_settings, read again: the second read
#      sees the write;
#   2. the same through write_settings;
#   3. the same through the tool's write_groups, for both readers of the groups file
#      (Verify::read_groups and Settings::_groups_membership);
#   4. a second hold_stores while one is open dies, naming the function; the guard's end leaves
#      nothing held, and a hold can be opened again after;
#   5. a member list handed out by _groups_membership is the caller's own.
use strict;
use warnings;
use Test::More;
use JSON::PP   qw(encode_json decode_json);
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $root = repo_root();
my $tool = "$root/tools/lazysite-users.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $tool ) unless -f $tool;

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub slurp { my ($p) = @_; open my $fh, '<', $p or return ''; local $/; my $x = <$fh>; close $fh; return $x }

my $d = site_tempdir();
make_path("$d/lazysite/auth");
spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
spit( "$d/lazysite/auth/users",    "boss:x\n" );
run_child( [ $^X, $tool, '--docroot', $d, 'setup-sysop', '--user', 'boss' ], stderr => 'discard' );
spit( "$d/lazysite/auth/users",
    "boss:x\nacct001:\$placeholder\$\nacct009:\$placeholder\$\n" );
spit( "$d/lazysite/auth/user-settings.json",
    encode_json( { acct001 => { email => 'acct001@example.org' } } ) );
spit( "$d/lazysite/auth/groups",                "team1: acct001\n" );
spit( "$d/lazysite/auth/groups-settings.json", encode_json( { team1 => { api => 1 } } ) );

my $f = "$d/scenario.json";
local $ENV{SM1628_HELD_WRITES} = $f;
my $out = run_child(
    [ $^X, '-I' . "$root/lib", '-I' . "$root/t/lib", '-MHeldProbe', $tool, '--api', '--docroot', $d ],
    stdin => encode_json( { action => 'users-page', me => 'boss' } ), stderr => 'inherit' )->{out};
my $r = eval { decode_json( slurp($f) ) };
ok( ref $r eq 'HASH', 'the scenario ran in the tool\'s process' ) or diag( 'no scenario output: ' . ( $out // '' ) );
$r = {} unless ref $r eq 'HASH';

is( $r->{gs_before}, 1, 'group settings: the first read sees team1 granting api' );
is( $r->{gs_after},  0, 'group settings: after write_group_settings the second read sees the write' );
is( $r->{set_before}, 'acct001@example.org', 'settings: the first read sees the address' );
is( $r->{set_after},  'changed@example.org',  'settings: after write_settings the second read sees the write' );
is( $r->{groups_before},   'acct001',          'groups file: the first read sees acct001' );
is( $r->{verify_after},    'acct001,acct009',  'groups file: after write_groups Verify::read_groups sees the write' );
is( $r->{membership_after}, 'acct001,acct009', 'groups file: after write_groups _groups_membership sees the write' );
is( $r->{nested_died}, 1, 'a second hold_stores while one is open dies' );
like( $r->{nested_message} // '', qr/hold_stores/, 'and names the function' );
is( $r->{membership_own_copy}, 1, 'a member list handed out by _groups_membership is the caller\'s own' );
is( $r->{held_after_guard},  0, 'the guard\'s end leaves nothing held' );
is( $r->{second_hold_opens}, 1, 'a hold can be opened again after' );
is( $r->{held_after_second}, 0, 'and that one leaves nothing held either' );

done_testing;

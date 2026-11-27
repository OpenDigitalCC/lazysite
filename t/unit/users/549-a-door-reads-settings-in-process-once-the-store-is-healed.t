#!/usr/bin/perl
# n879 (SM1497): a door answers `settings-get` and `groups` in its own process
# once the users tool has healed the group store and stamped it
# (Auth::Verify::heal_state), and asks the tool - which heals - whenever that
# stamp is missing or stale. Held here:
#   1. the in-process answer is the tool's answer, whole, for a known account,
#      an unknown one and the group map;
#   2. it starts no tool (users-tool runner replaced by one that dies);
#   3. the stamp is written by an --api READ verb and not by the CLI;
#   4. a group edit, an upgrade (install state), a new extension capability,
#      an operator-named tool and a missing store each send the call back to
#      the tool, which stamps again;
#   5. a store the tool has never healed is healed on the first read, as before.
#
# Sabotage: make heal_stamp_current return 1 always and 4 fails; drop the
# $HEAL_STAMP_OK test in tools/lazysite-users.pl and 3 fails.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use JSON::PP   qw(decode_json encode_json);
use FindBin;
use lib "$FindBin::Bin/../../../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(site_tempdir run_child repo_root);
use Lazysite::Manager::Common ();
use Lazysite::Auth::Verify    ();

my $root   = repo_root();
my $script = "$root/tools/lazysite-users.pl";
my $JS     = JSON::PP->new->canonical;

my $d    = site_tempdir();
my $site = "$d/..";
make_path("$d/lazysite/auth");
make_path("$site/tools");
symlink $script, "$site/tools/lazysite-users.pl" or die "link: $!";
open my $cf, '>', "$d/lazysite/lazysite.conf" or die $!;
print {$cf} "site_name: T\n";
close $cf;
my $stamp = "$d/lazysite/auth/groups-healed";

sub cli { run_child( [ $^X, $script, '--docroot', $d, @_ ], stderr => 'inherit' )->{out} }
sub tool_api {
    my ($req) = @_;
    my $out = run_child( [ $^X, $script, '--docroot', $d, '--api' ], stdin => encode_json($req), stderr => 'inherit' )->{out} // '';
    my ($json) = $out =~ /(\{.*\})/s;
    return eval { decode_json($json) } || { ok => 0, error => "unparsed: $out" };
}

cli( 'setup-sysop', '--user', 'op', 'secretpw1234' );
cli( 'add', 'alice', 'another-long-password-1' );
cli( 'group-add', 'alice', 'editors' );
cli( 'group-set', 'editors', 'manage_content', 'on' );
ok( !-e $stamp, '3. the CLI writes no stamp' );

{
    no warnings 'once';
    $Lazysite::Manager::Common::DOCROOT      = $d;
    $Lazysite::Manager::Common::LAZYSITE_DIR = "$d/lazysite";
    $Lazysite::Auth::Settings::AUTH_DIR      = "$d/lazysite/auth";
}
delete $ENV{LAZYSITE_USERS_TOOL};
my $ran = 0;
{
    no warnings 'redefine';
    my $real = \&Lazysite::Manager::Common::_users_tool_run;
    *Lazysite::Manager::Common::_users_tool_run = sub { $ran++; goto &$real };
}
sub asked_the_tool { my ($code) = @_; $ran = 0; my $r = $code->(); return ( $ran, $r ) }
sub norm { my ($r) = @_; return $JS->encode($r) }

# --- 5. never healed: the first read is the tool's, and stamps -----------------
my ( $n, $r ) = asked_the_tool( sub { Lazysite::Manager::Common::users_api( { action => 'settings-get', username => 'alice' } ) } );
is( $n, 1, '5. an unstamped store is read by the tool' );
ok( -e $stamp, '3. an --api read verb leaves the stamp' );
ok( $r->{ok} && $r->{settings}{manage_content}, 'and the answer carries the grant' );

# --- 1, 2: in-process, and the same answer -------------------------------------
for my $case (
    [ 'a known account', { action => 'settings-get', username => 'alice' } ],
    [ 'the sysop',       { action => 'settings-get', username => 'op' } ],
    [ 'an unknown account', { action => 'settings-get', username => 'ghost' } ],
    [ 'no account named',   { action => 'settings-get' } ],
    [ 'the group map',      { action => 'groups' } ],
    )
{
    my ( $name, $req ) = @$case;
    my ( $count, $mine ) = asked_the_tool( sub { Lazysite::Manager::Common::users_api($req) } );
    is( $count, 0, "2. $name: no tool started" );
    my $theirs = tool_api($req);
    is( norm($mine), norm($theirs), "1. $name: the answer is the tool's, whole" );
}

# --- 4. each change sends it back to the tool ----------------------------------
sub goes_back_to_the_tool {
    my ($why) = @_;
    my ( $count, $r ) = asked_the_tool( sub { Lazysite::Manager::Common::users_api( { action => 'settings-get', username => 'alice' } ) } );
    is( $count, 1, "4. $why: the tool is asked" );
    ( $count, undef ) = asked_the_tool( sub { Lazysite::Manager::Common::users_api( { action => 'settings-get', username => 'alice' } ) } );
    is( $count, 0, "4. $why: and the stamp is written again, so the next read is in-process" );
    return $r;
}
cli( 'group-set', 'editors', 'manage_nav', 'on' );
my $after_edit = goes_back_to_the_tool('a group edit');
ok( $after_edit->{settings}{manage_nav}, '4. the answer after the edit has the new grant' );

utime( time + 5, time + 5, "$d/lazysite/.install-state.json" ) if -e "$d/lazysite/.install-state.json";
open my $is, '>', "$d/lazysite/.install-state.json" or die;
print {$is} '{"version":"9.9.9"}';
close $is;
goes_back_to_the_tool('an upgrade (install state)');

{
    # The door and the tool must hold the same capability list for the stamp to speak for the
    # tool's heal: a door that sees a key the tool did not stamp for asks the tool, every time.
    no warnings 'once';
    push @Lazysite::Auth::Settings::CAP_KEYS, 'n879_extension_cap';
    my ( $c1 ) = asked_the_tool( sub { Lazysite::Manager::Common::users_api( { action => 'settings-get', username => 'alice' } ) } );
    my ( $c2 ) = asked_the_tool( sub { Lazysite::Manager::Common::users_api( { action => 'settings-get', username => 'alice' } ) } );
    is( "$c1,$c2", '1,1', '4. a capability list the tool did not stamp for: the tool, each time' );
    pop @Lazysite::Auth::Settings::CAP_KEYS;
    my ( $c3 ) = asked_the_tool( sub { Lazysite::Manager::Common::users_api( { action => 'settings-get', username => 'alice' } ) } );
    is( $c3, 0, '4. and the list agreed again, the stamp speaks' );
}

{
    local $ENV{LAZYSITE_USERS_TOOL} = $script;
    my ( $count, $x ) = asked_the_tool( sub { Lazysite::Manager::Common::users_api( { action => 'settings-get', username => 'alice' } ) } );
    is( $count, 1, '4. an operator-named tool is always asked' );
}

{
    open my $c, '>>', "$d/lazysite/lazysite.conf" or die;
    print {$c} "manager_groups: legacy-admins\n";
    close $c;
    goes_back_to_the_tool('the legacy conf key');
}

# a verb that is not one of the two is the tool's
{
    my ( $count, $x ) = asked_the_tool( sub { Lazysite::Manager::Common::users_api( { action => 'list' } ) } );
    is( $count, 1, 'any other verb is the tool\'s' );
}

# --- no auth directory: the tool, which makes it -------------------------------
{
    my $d2 = site_tempdir();
    make_path("$d2/../tools");
    symlink $script, "$d2/../tools/lazysite-users.pl";
    no warnings 'once';
    local $Lazysite::Manager::Common::DOCROOT      = $d2;
    local $Lazysite::Manager::Common::LAZYSITE_DIR = "$d2/lazysite";
    my ( $count, $x ) = asked_the_tool( sub { Lazysite::Manager::Common::users_api( { action => 'groups' } ) } );
    is( $count, 1, 'a site with no auth directory is the tool\'s' );
}

done_testing;

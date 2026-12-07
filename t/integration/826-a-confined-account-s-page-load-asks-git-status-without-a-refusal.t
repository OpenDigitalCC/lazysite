#!/usr/bin/perl
# SM1528 (R2, R3): A CONFINED ACCOUNT'S MANAGER PAGES DO NOT CALL A REFUSED ACTION.
#
# files.md and edit.md ask `git-status` on every page load, to know whether the
# per-file History control is offered. `git-status` names no path, so the scope
# check read the '/' every action defaults to, and refused it for any account
# whose dav_scope does not cover '/': "denied: outside dav_scope" in the audit
# trail on every page load, with no action by the user. It is answered now - the
# same site-level fact, asked by nobody's path - and an unconfined account's
# answer is as it was.
#
# And the refusal a scope gives on a files action says it is the account's scope,
# names it, and tells the account whom to ask (R3).
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use JSON::PP   qw(encode_json decode_json);
use File::Path qw(make_path);
use TestHelper qw(repo_root run_child);
use ManagerSession qw(new_site);

my $root = repo_root();
TestHelper::cannot_run( 'a file the repository ships is missing: ' . "$root/lazysite-manager-api.pl" ) unless -f "$root/lazysite-manager-api.pl";
local $ENV{LAZYSITE_PROCESSOR} = "$root/lazysite-processor.pl";

my @ALL = qw(api ui webdav manage_domains manage_users manage_content);
my %CAPS = (
    op  => [qw(ui manage_domains manage_users manage_content)],
    cks => [qw(ui manage_content)],
);

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

my $s = new_site( root => $root, conf => "control_api_enabled: true\n" );
my $d = $s->docroot;
make_path( "$d/sites/mine", "$d/sites/other" );
spit( "$d/sites/$_/page.md", "# $_\n" ) for qw(mine other);
spit( "$d/index.md",         "# primary\n" );
for my $u ( sort keys %CAPS ) {
    $s->add_user( $u, "pw-$u-0123456789" );
    $s->grant( $u, "g-$u", $CAPS{$u}, \@ALL );
}
for my $set (
    [ 'domain-add', { host => 'mine.example.org',  content_root => 'sites/mine' } ],
    [ 'domain-set', { host => 'mine.example.org', key => 'allowed_groups', value => 'g-cks' } ],
    )
{
    my $r = $s->call( 'op', $set->[0], body => $set->[1] );
    ok( $r->{ok}, "set up: $set->[0]" ) or diag( $r->{error} // '' );
}

# A page load: the confined account asks git-status and nothing else it did not choose.
my $git = $s->call( 'cks', 'git-status', query => 'action=git-status' );
ok( $git->{ok}, 'a confined account\'s git-status is answered, not refused for its scope' )
    or diag( 'It answered: ' . ( $git->{error} // '' ) );
unlike( $git->{error} // '', qr/outside your assigned scope/, '...and says nothing of a scope' );
ok( exists $git->{enabled}, '...and carries `enabled`, the one fact the History control reads' );
is_deeply( [ sort keys %$git ], [qw(enabled ok)], '...and nothing else: no commit count, health or lock about the whole site' );
for my $k (qw(commits verdict healthy initialised git_available recording_failed lock_present)) {
    ok( !exists $git->{$k}, "...no '$k' for a confined caller" );
}

# The unconfined operator is as it was: every field.
my $opg = $s->call( 'op', 'git-status', query => 'action=git-status' );
ok( $opg->{ok}, 'the unconfined account\'s git-status is answered' );
is_deeply( [ sort keys %$opg ], [qw(commits enabled git_available healthy initialised lock_present ok recording_failed verdict)],
    '...with every field it always had' );

# The scope still confines what it confined: a path outside it is refused, in the
# new words (R3: the account's scope, named, and whom to ask).
my $out = $s->call( 'cks', 'list', query => 'action=list&path=/sites/other' );
ok( !$out->{ok}, 'a folder outside the scope is still refused' );
is( $out->{kind}, 'forbidden', '...with the unchanged kind' );
like( $out->{error} // '', qr{Path '/sites/other' is outside your assigned scope \(sites/mine/\)}, '...naming the path and the scope' );
like( $out->{error} // '', qr/That scope is set on your account by the site owner: ask them to widen it/, '...saying whose scope it is and whom to ask' );
like( $out->{error} // '', qr/whole new site.*Domains -> Add domain is an operator action/, '...and that a whole new site is an operator action' );

# And the account's own folder, with a space in its name, lists after it is made.
my $mk = $s->call( 'cks', 'mkdir', query => 'action=mkdir&path=/sites/mine/Alone%20Together', body => {} );
ok( $mk->{ok}, 'a confined account makes a folder with a space' ) or diag( $mk->{error} // '' );
my $ls = $s->call( 'cks', 'list', query => 'action=list&path=/sites/mine/Alone%20Together' );
ok( $ls->{ok}, '...and opens it' ) or diag( $ls->{error} // '' );

done_testing();

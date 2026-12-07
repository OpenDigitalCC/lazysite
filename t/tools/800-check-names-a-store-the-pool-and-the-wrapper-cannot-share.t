#!/usr/bin/perl
# Rulings 310 and 311: on a site with a pool conf, the stores (lazysite/auth, lazysite/forms)
# belong to the site user, the pool's USER or the web server's user, and to the conf's GROUP
# (www-data on Hestia), setgid 2770 / 0660, so the pool (its user and that group) and the
# web server's wrapper both read and write them. `lazysite check` names a path that is not
# so, and `--fix` puts it in the conf's group.
#
# Run unprivileged, so the group case is the one --fix can take: the conf's GROUP is a group
# the test user is in (users, gid 100) and the stores start in the user's own group. A store
# owned by a user nobody expects is named (the owner is given with --owner, since a test
# cannot make a root-owned file).
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir run_cmd);

my $script = repo_root() . '/tools/lazysite-check.pl';
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $script ) unless -f $script;
plan skip_all => 'running as root' if $> == 0;

# A group other than the user's own that the user is in.
my ($grp) = grep { $_ != $( + 0 && defined getgrgid($_) } split ' ', $);
plan skip_all => 'the test user is in no second group' unless defined $grp;
my $gname = getgrgid($grp);
my $me    = getpwuid($>);

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub gid_of { return ( stat $_[0] )[5] }

my $d = site_tempdir();
make_path("$d/lazysite/auth");
make_path("$d/lazysite/forms/submissions");
spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
my $f1 = "$d/lazysite/forms/submissions/contact.jsonl";
my $f2 = "$d/lazysite/auth/groups-settings.json";
spit( $_, "x\n" ) for $f1, $f2;
chmod 0660, $f1, $f2;
chmod 02770, "$d/lazysite/auth", "$d/lazysite/forms", "$d/lazysite/forms/submissions";

my $pools = "$d-pools";
make_path($pools);
spit( "$pools/example.test.conf", "DOCROOT=$d\nUSER=$me\nGROUP=$gname\n" );
$ENV{LAZYSITE_POOLS_DIR} = $pools;

sub run_check { return run_cmd( $^X, $script, '--docroot', $d, @_ ) }

my $out = run_check();
like( $out, qr/store path\(s\) are not in group \Q$gname\E, which the pool conf names/, 'a store outside the conf\'s group is named' ) or diag $out;
like( $out, qr{lazysite/forms/submissions/contact\.jsonl}, 'with the file' );
like( $out, qr{lazysite/auth/groups-settings\.json}, 'and the other' );
unlike( $out, qr/the stores are owned by .* and belong to group/, 'the all-clear is not given' );

run_check('--fix');
is( gid_of($f1), $grp, 'fix: the submissions file is in the conf\'s group' );
is( gid_of($f2), $grp, 'fix: so is the auth file' );
is( gid_of("$d/lazysite/forms/submissions"), $grp, 'fix: and the directory' );
is( sprintf( '%04o', ( stat "$d/lazysite/forms/submissions" )[2] & 07777 ), '2770', 'which stays 2770' );

$out = run_check();
like( $out, qr/the stores are owned by \S+ or \S+ and belong to group \Q$gname\E, as the pool conf says/, 'the next check is clear' ) or diag $out;
unlike( $out, qr/do not belong to the site's own group|does not belong to the site's own group/, 'and the group is not called a shared group' );

# An owner nobody expects.
spit( "$pools/example.test.conf", "DOCROOT=$d\nUSER=nobody\nGROUP=$gname\n" );
$out = run_check( '--owner', 'daemon' );
like( $out, qr/store path\(s\) are owned by a user that is neither daemon nor the pool's nobody/, 'a store owned by another user is named' ) or diag $out;

# Ruling 313: the web server's own user is NOT exempt. A file the wrapper (www-data) created is named
# until --fix gives it to the site user; here the web user is made the owner of the files (this test
# user stands in for www-data) and the site user and the pool user are others.
{
    local $ENV{LAZYSITE_WEB_USER} = $me;
    $out = run_check( '--owner', 'daemon' );
    like( $out, qr/store path\(s\) are owned by a user that is neither daemon nor the pool's nobody \(a file the web server's wrapper created is named until --fix runs\)/,
        'a store owned by the web server\'s user is named too' ) or diag $out;
    $out = run_check( '--owner', 'daemon', '--fix' );
    like( $out, qr/(?:fixed|not fixed): chgrp \Q$gname\E \S*lazysite\/(?:auth|forms)/, '--fix tries to give it to the site user and the conf\'s group (an unprivileged run cannot chown)' ) or diag $out;
}

# No pool conf: this check says nothing.
unlink "$pools/example.test.conf";
$out = run_check();
unlike( $out, qr/the pool conf|as the pool conf says/, 'a site with no pool conf is not asked about one' );

done_testing();

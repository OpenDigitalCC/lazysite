#!/usr/bin/perl
# SM1361 R1 (n959; rulings 360, 362): NO POOL OR RUNTIME IS STARTED WITHOUT A UID, AND NOTHING
# THAT RUNS A SITE'S CODE RUNS AS ROOT.
#
# In the shared container the supervisor is root, and a pool or a runtime started as root
# drops to the user it is told (USER=uid:gid, --user uid:gid). The old arrangement told it a
# name (www-data) from the environment; a pool started by any path that forgets to say who,
# or says root, would run a site as root, or as everybody's user. So the one place that says
# who is lazysite-spawn, from uids.conf, and this holds the start paths to it, by reading
# them:
#
#   - in entrypoint.sh and lazysite-sites, lazysite-pool.pl and lazysited.pl are named only on
#     a line that goes through `lazysite-spawn pool NAME --` or `... daemon NAME --`;
#   - neither script names USER=, --user, or a group for them;
#   - the spawner's `pool` and `daemon` verbs take the uid from uid_known (a name that has
#     none is refused, and none is allocated there), and neither runs the program as a
#     named or numeric user of its own choosing;
#   - the spawner's one drop (run_as) is given a uid from uid_known or the web server's
#     fixed one, never root, and every call of it passes both;
#   - the Dockerfile and compose.yaml start no pool or runtime of their own.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();
my $pkg  = "$root/installers/docker";

sub slurp {
    my ($p) = @_;
    open my $fh, '<', $p or die "$p: $!";
    local $/;
    my $t = <$fh>;
    close $fh;
    return $t;
}

sub code {    # a script without its comment lines
    my ($t) = @_;
    return join '', grep { !/^\s*#/ } split /^/m, $t;
}

my %src = map { $_ => code( slurp("$pkg/$_") ) } qw(entrypoint.sh lazysite-sites lazysite-spawn Dockerfile compose.yaml);

# ---- the supervisor and the sites command ----
for my $f (qw(entrypoint.sh lazysite-sites)) {
    my @lines = grep { /lazysite-pool\.pl|lazysited\.pl/ } split /^/m, $src{$f};
    for my $l (@lines) {
        ( my $one = $l ) =~ s/^\s+|\s+$//g;
        like( $l, qr/"\$\{SPAWNER\[\@\]\}" (?:pool|daemon) "\$(?:name|1)" -- /, "$f: '$one' goes through the spawner's pool or daemon verb, with the site's name" );
    }
    my @named = grep { /lazysite-pool\.pl|lazysited\.pl|\bUSER=|\bGROUP=|SITE_USER/ || /--user\b/ && /lazysited\.pl/ } split /^/m, $src{$f};
    is_deeply( [ grep { !/"\$\{SPAWNER\[\@\]\}" (?:pool|daemon) "\$(?:name|1)" -- / } @named ], [], "$f names no user or group for a pool or a runtime" );
}
ok( scalar( () = $src{'entrypoint.sh'} =~ /lazysite-pool\.pl/g ) >= 1, 'the supervisor does start a pool (so the rows above hold something)' );
ok( scalar( () = $src{'entrypoint.sh'} =~ /lazysited\.pl/g ) >= 1, 'and a runtime' );

# ---- the spawner ----
my $sp = $src{'lazysite-spawn'};
for my $verb (qw(pool daemon)) {
    my ($block) = $sp =~ /^if \( \$verb eq '\Q$verb\E' \) \{\n(.*?)^\}\n/ms;
    ok( defined $block, "the spawner has a $verb verb" ) or next;
    like( $block, qr/my \$uid = uid_known\(\$name\);/, "$verb: the uid is uid_known's, which refuses a name that has none" );
    unlike( $block, qr/uid_of\(/, "$verb: and never allocates one" );
    unlike( $block, qr/\$ENV\{\$?(?:USER|GROUP)\}\s*\/\/|=\s*(?:'root'|0\b)/, "$verb: and takes no identity from anywhere else" );
}
my ($pool) = $sp =~ /^if \( \$verb eq 'pool' \) \{\n(.*?)^\}\n/ms;
like( $pool // '', qr/\@ENV\{qw\(USER GROUP KEEP_SOCKET_GROUP\)\} = \( "\$uid:\$uid", FRONT, 0 \);/, 'the pool is told uid:gid, the web server\'s group, and not to keep it' );

my @drops = $sp =~ /^\s*(?:run_as\(|exec\( \{ \$SETPRIV \})[^\n]*$/mg;
my @calls = grep { /run_as\(/ } split /^/m, $sp;
ok( scalar @calls >= 2, 'the spawner calls run_as for a site and for the web server' );
for my $c (@calls) {
    next if $c =~ /^sub run_as/;
    like( $c, qr/run_as\( (?:\$uid, \$uid|FRONT, FRONT),/, 'run_as is given both a uid and a gid, both a site\'s or both the web server\'s' )
        or diag $c;
}
unlike( $sp, qr/run_as\(\s*0\b/, 'and never root' );
like( $sp, qr/UID_MIN => 20000, UID_MAX => 59999, FRONT => 19000/, 'a site\'s uid is from the range above the web server\'s' );

# ---- nothing else starts one ----
for my $f (qw(Dockerfile compose.yaml)) {
    unlike( $src{$f}, qr/lazysite-pool|lazysited/, "$f starts no pool or runtime of its own" );
}

done_testing();

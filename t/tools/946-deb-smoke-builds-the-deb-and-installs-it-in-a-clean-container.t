#!/usr/bin/perl
# SM1556: deb-smoke (tools/build-host/bin) builds the debs from a commit in lazysite's build image, installs
# them in a fresh debian:13 container and prints `run: ID (REF at SHA)`, `deb smoke: PASS` or
# `deb smoke: FAIL STEP: REASON`, and `log: N lines; read with build-log ID <from-line> <lines>`.
# tools/deb-smoke-inside.sh is the half that runs in the container: its steps, in order, with each of its
# commands a stub on PATH.
# The site step follows the install guide's nginx path (SM1570): the site user, provision (exit 0 or 4), as root
# usermod and `lazysite check --fix`, the registry entry. The inside script is tested here with a raw-template
# /search-index answer (SM1562) as a failure it names.
# Stub docker and stub bundle (t/lib/BuildHostRig.pm) and stub commands; NO REAL DOCKER IS CALLED and the
# inside script never runs for real.
# Sabotage: make deb-smoke-inside.sh's JSON check always succeed and the 'a body that is not JSON' subtest fails.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper   qw(repo_root run_child site_tempdir);
use BuildHostRig qw(rig run_script calls slurp spit);

delete @ENV{ grep { /^(?:LAZYSITE_(?:BUILD|SMOKE)_|STUB_|DEB_SMOKE_)/ } keys %ENV };
my $root = repo_root();

# ---- the host script ----

my $BUILD_SIDE = "mkdir -p ../debs\n: > ../debs/lazysite-common_1.0_all.deb\n: > ../debs/lazysite-nginx_1.0_all.deb\n";
my $STEPS_OK = join '', map { "step $_: ok\n" } qw(apt site vhost serve fetch remove);

sub smoke_rig {
    my $r = rig();
    spit( "$r->{stub}/side.debbuild", $BUILD_SIDE );
    spit( "$r->{stub}/out.debbuild",  "==> OK (2 package(s))\n" );
    spit( "$r->{stub}/out.debsmoke",  $STEPS_OK . "deb-smoke-inside: all steps ok\n" );
    return $r;
}

subtest 'the argument and archive checks keep their words and exit 2' => sub {
    my $r = rig();
    spit( "$r->{in}/junk.tar.gz", "not a tar\n" );
    my @cases = (
        [ [ 'bad name!', 'claude/x' ], qr/^deb-smoke: bad archive name 'bad name!'$/ ],
        [ [ 'x.tar.gz',  'a/../b' ],   qr/^deb-smoke: bad ref 'a\/\.\.\/b'$/ ],
        [ [ 'nope.tar.gz', 'claude/x' ], qr/^deb-smoke: no such archive: \Q$r->{in}\E\/nope\.tar\.gz$/ ],
        [ [ 'junk.tar.gz', 'claude/x' ], qr/^deb-smoke: junk\.tar\.gz is not a gzip tar$/m ],
        [ [ 'x.tar.gz', 'claude/none' ], qr/^deb-smoke: claude\/none is not in the bundle$/m ],
    );
    for my $c (@cases) {
        my ( $rc, undef, $err ) = run_script( $r, 'deb-smoke', @{ $c->[0] } );
        is( $rc, 2, "exit 2 for @{$c->[0]}" );
        like( $err, $c->[1], 'and its message' );
    }
    is( scalar @{ calls($r) }, 0, 'docker was not called' );
};

subtest 'a pass: the build in the build image, then the clean container, and the three output lines' => sub {
    my $r = smoke_rig();
    my ( $rc, $out, $err ) = run_script( $r, 'deb-smoke', 'x.tar.gz', 'claude/x' );
    is( $rc, 0, 'exit 0' ) or diag( $out, $err );
    my @l = split /\n/, $out;
    is( scalar @l, 3, 'three lines, no more' );
    like( $l[0], qr/^run: (\d{8}T\d{6}Z-\Q$r->{sha7}\E) \(claude\/x at \Q$r->{sha7}\E\)$/, 'run: ID (REF at SHA)' );
    my ($id) = $l[0] =~ /^run: (\S+)/;
    is( $l[1], 'deb smoke: PASS', 'deb smoke: PASS' );
    my $log = "$r->{work}/runs/$id/deb-smoke.log";
    my $n   = () = slurp($log) =~ /\n/g;
    is( $l[2], "log: $n lines; read with build-log $id <from-line> <lines>", 'log: N lines; read with build-log ID <from-line> <lines>' );
    like( slurp($log), qr/^run: \Q$id\E /, 'the log holds the whole output, the run line first' );
    like( slurp($log), qr/^deb smoke: PASS$/m, 'and the verdict' );
    like( slurp($log), qr/^step fetch: ok$/m,  'and the container\'s step lines' );

    my $w       = $r->{work};
    my $run     = "$w/runs/$id";
    my @calls   = @{ calls($r) };
    my ($build) = grep { join( ' ', @$_ ) =~ /tools\/build-deb\.sh/ } @calls;
    my ($smoke) = grep { join( ' ', @$_ ) =~ /deb-smoke-inside\.sh/ } @calls;
    ok( $build && $smoke, 'both docker runs happened' ) or return;
    my $b = join ' ', @$build;
    like( $b, qr/^docker run --rm --init --name lazysite-deb-build-\Q$id\E --user build --hostname aidev-ctr-1 --cpus 6 --memory 12g --memory-swap 12g /, 'the build: run --rm, --user build, the limits' );
    like( $b, qr/ -v \Q$w\E\/repo:\Q$w\E\/repo /, 'the repository is mounted at its real path' );
    like( $b, qr/ -v \Q$run\E:\Q$run\E /, 'the run directory is mounted at its real path' );
    like( $b, qr/ -w \Q$run\E\/tree /,    'in the checkout' );
    like( $b, qr/ lazysite-build:current env BUILD_AREA=\Q$run\E\/build PACKAGES_DIR=\Q$run\E\/debs timeout --kill-after=60 1800 bash tools\/build-deb\.sh$/, 'the image and the build line, the debs into the run directory' );
    unlike( $b, qr/ -v \Q$r->{home}\E\/work/, 'never the path through the ~/work link' );
    my $s = join ' ', @$smoke;
    is( $s,
        "docker run --rm --init --name lazysite-deb-smoke-$id --hostname deb-smoke --cpus 6 --memory 12g --memory-swap 12g -e DEB_SMOKE_CONTAINER=1"
            . " -v $run/debs:/debs:ro -v $run/tree/tools/deb-smoke-inside.sh:/deb-smoke-inside.sh:ro debian:13 bash /deb-smoke-inside.sh",
        'the clean container: debian:13, --rm, the limits, the debs and the script read-only, root (no --user), the default network' );
    unlike( $s, qr/--user|--network|--privileged/, 'no user, network or privilege flag' );
    ok( ( grep { $calls[$_] == $build } 0 .. $#calls )[0] < ( grep { $calls[$_] == $smoke } 0 .. $#calls )[0], 'the build comes first' );
    my ( $lrc, $lout ) = run_script( $r, 'build-log', $id, 1, 1 );
    is( $lrc,  0,                                     'build-log reads the run' );
    is( $lout, "run: $id (claude/x at $r->{sha7})\n", 'its first line' );
};

subtest 'a FAIL names the step and the reason, and exits 1' => sub {
    my $r = smoke_rig();
    spit( "$r->{stub}/out.debsmoke", "step apt: ok\nstep site: ok\nstep vhost: ok\nstep serve: ok\nstep fetch: FAIL /search-index answered text/html, not application/json (SM1562: x)\n" );
    spit( "$r->{stub}/rc.debsmoke", "1\n" );
    my ( $rc, $out ) = run_script( $r, 'deb-smoke', 'x.tar.gz', 'claude/x' );
    is( $rc, 1, 'exit 1' );
    my @l = split /\n/, $out;
    is( $l[1], 'deb smoke: FAIL fetch: /search-index answered text/html, not application/json (SM1562: x)', 'deb smoke: FAIL STEP: REASON' );
    like( $l[2], qr/^log: \d+ lines; read with build-log \S+ <from-line> <lines>$/, 'and the log line still follows' );
    unlike( $out, qr/PASS/, 'no PASS' );

    my $b = smoke_rig();
    spit( "$b->{stub}/rc.debbuild",   "2\n" );
    spit( "$b->{stub}/out.debbuild",  "dpkg-buildpackage: error: boom\n" );
    spit( "$b->{stub}/side.debbuild", "" );
    my ( $brc, $bout ) = run_script( $b, 'deb-smoke', 'x.tar.gz', 'claude/x' );
    is( $brc, 1, 'a failed build exits 1' );
    like( $bout, qr/^deb smoke: FAIL build: tools\/build-deb\.sh exited 2: dpkg-buildpackage: error: boom$/m, 'FAIL build, with the last line' );
    is( scalar( grep { join( ' ', @$_ ) =~ /deb-smoke-inside/ } @{ calls($b) } ), 0, 'and the clean container never ran' );

    my $n = smoke_rig();
    spit( "$n->{stub}/side.debbuild", "mkdir -p ../debs\n: > ../debs/lazysite-common_1.0_all.deb\n" );
    my ( $nrc, $nout ) = run_script( $n, 'deb-smoke', 'x.tar.gz', 'claude/x' );
    is( $nrc, 1, 'a build with no nginx deb exits 1' );
    like( $nout, qr/^deb smoke: FAIL build: tools\/build-deb\.sh made no lazysite-nginx deb$/m, 'and says which deb is missing' );

    my $t = smoke_rig();
    spit( "$t->{stub}/out.debsmoke", "step apt: ok\nstep site: ok\n" );
    spit( "$t->{stub}/rc.debsmoke",  "124\n" );
    my ( $trc, $tout ) = run_script( $t, 'deb-smoke', 'x.tar.gz', 'claude/x' );
    is( $trc, 1, 'a container the timeout stopped exits 1' );
    like( $tout, qr/^deb smoke: FAIL run: the container passed 1500 s and was stopped \(last step ok: site\)$/m, 'FAIL run, with the last step that was ok' );

    my $e = smoke_rig();
    spit( "$e->{stub}/out.debsmoke", "step apt: ok\n" );
    my ( $erc, $eout ) = run_script( $e, 'deb-smoke', 'x.tar.gz', 'claude/x' );
    is( $erc, 1, 'a container that ends 0 without the last step is a FAIL, never a PASS' );
    like( $eout, qr/^deb smoke: FAIL run: the container exited 0 without finishing the steps \(last step ok: apt\): step apt: ok$/m, 'and says so' );
};

subtest 'LAZYSITE_BUILD_* and LAZYSITE_SMOKE_* change the runs' => sub {
    my $r = smoke_rig();
    local $ENV{LAZYSITE_SMOKE_IMAGE}  = 'debian:14';
    local $ENV{LAZYSITE_SMOKE_SECS}   = 99;
    local $ENV{LAZYSITE_BUILD_CPUS}   = 2;
    local $ENV{LAZYSITE_BUILD_MEMORY} = '3g';
    run_script( $r, 'deb-smoke', 'x.tar.gz', 'claude/x' );
    my ($s) = grep { join( ' ', @$_ ) =~ /deb-smoke-inside/ } @{ calls($r) };
    like( join( ' ', @$s ), qr/ --cpus 2 --memory 3g --memory-swap 3g .* debian:14 bash \/deb-smoke-inside\.sh$/, 'the limits and the image' );
};

subtest 'a second run is refused while one holds the lock' => sub {
    my $r = smoke_rig();
    spit( "$r->{home}/work/deb-smoke.lock", '' );
    open my $lock, '<', "$r->{home}/work/deb-smoke.lock" or die $!;
    require Fcntl;
    flock( $lock, Fcntl::LOCK_EX() ) or die $!;
    my ( $rc, $out, $err ) = run_script( $r, 'deb-smoke', 'x.tar.gz', 'claude/x' );
    is( $rc, 4, 'exit 4' );
    like( $err, qr/^deb-smoke: another deb smoke is running here; wait for it$/, 'its message' );
    is( $out,                  '', 'nothing on stdout' );
    is( scalar @{ calls($r) }, 0,  'and docker was not called' );
};

# ---- the inside script, every command a stub ----

# inside($opt): a scratch tree with stub commands first on PATH. The stubs log `NAME ARGS` to calls.
# fail.NAME or fail.NAME.FIRSTARG makes that command print its content and exit 1; do.NAME or
# do.NAME.FIRSTARG is a shell script it runs; curl answers from curl/PATH-WITH-UNDERSCORES.{code,type,body}.
my $STUB = <<'SH';
#!/bin/sh
n=$(basename "$0")
echo "$n $*" >> "$T/calls"
for f in "$T/fail.$n.$1" "$T/fail.$n"; do
  if [ -f "$f" ]; then cat "$f" >&2; exit 1; fi
done
for f in "$T/do.$n.$1" "$T/do.$n"; do
  if [ -f "$f" ]; then . "$f"; break; fi
done
exit 0
SH
my $CURL = <<'SH';
#!/bin/sh
echo "curl $*" >> "$T/calls"
[ -f "$T/fail.curl" ] && exit 7
out=; fmt=; for a in "$@"; do
  [ "$prev" = -o ] && out=$a
  [ "$prev" = -w ] && fmt=$a
  prev=$a
  url=$a
done
key=$(echo "${url#http://127.0.0.1}" | tr / _)
[ -n "$out" ] && { if [ -f "$T/curl/$key.body" ]; then cat "$T/curl/$key.body" > "$out"; else : > "$out"; fi; }
[ -n "$fmt" ] && printf '%s %s' "$(cat "$T/curl/$key.code" 2> /dev/null || echo 404)" "$(cat "$T/curl/$key.type" 2> /dev/null || echo text/plain)"
exit 0
SH
my $SUDO = "#!/bin/sh\necho \"sudo \$*\" >> \"\$T/calls\"\nshift 2\nexec \"\$@\"\n";
my $ID   = "#!/bin/sh\necho \"id \$*\" >> \"\$T/calls\"\nexit 1\n";
my $FCGI = "#!/bin/sh\necho \"fcgiwrap \$*\" >> \"\$T/calls\"\n: > \"\${2#unix:}\"\n";

sub inside_rig {
    my %o = @_;
    my $t = site_tempdir();
    mkdir "$t/$_"            for qw(bin debs www nginx nginx/sites-enabled registry curl tmp);
    spit( "$t/debs/$_", '' ) for qw(lazysite-common_1.0_all.deb lazysite-nginx_1.0_all.deb);
    spit( "$t/bin/$_", $STUB, 0755 ) for qw(apt-get lazysite lazysite-nginx-vhost nginx useradd usermod chown);
    spit( "$t/bin/curl",     $CURL, 0755 );
    spit( "$t/bin/sudo",     $SUDO, 0755 );
    spit( "$t/bin/id",       $ID,   0755 );
    spit( "$t/bin/fcgiwrap", $FCGI, 0755 );
# what `lazysite provision` leaves: the docroot with a home page, a static file and the search page
    my $site = "$t/www/smoke.test/public_html";
    spit( "$t/do.lazysite.provision", "mkdir -p $site/assets && echo hello > $site/index.md && echo x > $site/assets/a.css\n" );
    my %c = (
        '_'             => [ 200, 'text/html; charset=utf-8', "<html></html>\n" ],
        '_assets_a.css' => [ 200, 'text/css',                 "x\n" ],
        '_search-index' => [ 200, 'application/json; charset=utf-8', '{"pages":[{"title":"Home"}]}' ],
    );
    for my $k ( keys %c ) {
        spit( "$t/curl/$k.code", $c{$k}[0] );
        spit( "$t/curl/$k.type", $c{$k}[1] );
        spit( "$t/curl/$k.body", $c{$k}[2] );
    }
    return $t;
}

sub run_inside {
    my ( $t, %env ) = @_;
    local $ENV{T}                   = $t;
    local $ENV{PATH}                = "$t/bin:$ENV{PATH}";
    local $ENV{TMPDIR}              = "$t/tmp";
    local $ENV{DEB_SMOKE_CONTAINER} = 1;
    local $ENV{DEB_SMOKE_DEBS}      = "$t/debs";
    local $ENV{DEB_SMOKE_WWW}       = "$t/www";
    local $ENV{DEB_SMOKE_NGINX}     = "$t/nginx";
    local $ENV{DEB_SMOKE_SOCKET}    = "$t/fcgiwrap.sock";
    local $ENV{DEB_SMOKE_SOCKDIR}   = "$t/fcgiwrap.d";
    local $ENV{DEB_SMOKE_REGISTRY}  = "$t/registry";
    local $ENV{DEB_SMOKE_TRIES}     = 300;
    local $ENV{DEB_SMOKE_POLL}      = 0.01;
    local @ENV{ keys %env }         = values %env;
    my $r = run_child( [ 'bash', "$root/tools/deb-smoke-inside.sh" ], stderr => 'merge', timeout => 60 );
    return ( $? >> 8, $r->{out} );
}

sub steps { return [ $_[0] =~ /^(step \S+: (?:ok|FAIL).*)$/mg ] }

sub calls_of {
    my ($t) = @_;
    return [ grep { length } split /\n/, slurp("$t/calls") ];
}

subtest 'the six steps run in order, each says ok, and the commands are the install guide\'s' => sub {
    my $t = inside_rig();
    my ( $rc, $out ) = run_inside($t);
    is( $rc, 0, 'exit 0' ) or diag $out;
    is_deeply( steps($out), [ map { "step $_: ok" } qw(apt site vhost serve fetch remove) ], 'the step lines, in order' );
    my @c    = @{ calls_of($t) };
    my $d    = "$t/www/smoke.test/public_html";
    my @want = (
        qr/^apt-get update$/,
        qr/^apt-get install -y -o APT::Install-Recommends=true \Q$t\E\/debs\/lazysite-common_1\.0_all\.deb \Q$t\E\/debs\/lazysite-nginx_1\.0_all\.deb$/,
        qr/^apt-get install -y --no-install-recommends curl$/,
        qr/^id siteuser$/,
        qr/^useradd --create-home --shell \/bin\/bash siteuser$/,
        qr/^chown siteuser:siteuser \Q$t\E\/www\/smoke\.test$/,
        qr/^sudo -u siteuser lazysite provision --docroot \Q$d\E --cgibin \Q$t\E\/www\/smoke\.test\/cgi-bin --domain smoke\.test$/,
        qr/^lazysite provision --docroot /,
        qr/^usermod -aG siteuser www-data$/,
        qr/^lazysite check --docroot \Q$d\E --fix$/,
        qr/^lazysite-nginx-vhost add smoke\.test --docroot \Q$d\E$/,
        qr/^chown www-data:www-data \Q$t\E\/fcgiwrap\.d$/,
        qr/^sudo -u www-data fcgiwrap -s unix:\Q$t\E\/fcgiwrap\.d\/socket$/,
        qr/^fcgiwrap -s unix:/,
        qr/^nginx -t$/,
        qr/^nginx\s*$/,
        qr/^curl .* http:\/\/127\.0\.0\.1\/$/,
        qr/^curl .* -H Host: smoke\.test http:\/\/127\.0\.0\.1\/$/,
        qr/^curl .* -H Host: smoke\.test http:\/\/127\.0\.0\.1\/assets\/a\.css$/,
        qr/^curl .* -H Host: smoke\.test http:\/\/127\.0\.0\.1\/search-index$/,
        qr/^apt-get remove -y lazysite-nginx lazysite-common$/,
    );
    my $i = 0;
    for my $w (@want) {
        my $found = 0;
        $found = 1 if $i <= $#c && do { my $j = $i; $j++ while $j <= $#c && $c[$j] !~ $w; $i = $j + 1 if $j <= $#c; $j <= $#c };
        ok( $found, "in order: $w" ) or diag join "\n", @c;
    }
    is( scalar( grep { /^apt-get install/ } @c ), 2, 'two installs: the two debs with their Recommends, then curl alone, the smoke\'s own tool' );
    ok( -l "$t/nginx/sites-enabled/smoke.test.conf", 'the enable step the vhost command prints was done' );
    is( slurp("$t/registry/smoke.test"),
        "docroot=$d\ncgibin=$t/www/smoke.test/cgi-bin\nowner=siteuser\nchannel=edge\npolicy=manual\n",
        'the registry entry provision prints, written as root (guide step 4)' );
};

subtest 'the first failure ends the run: later steps print nothing and run nothing' => sub {
    my $t = inside_rig();
    spit( "$t/fail.lazysite-nginx-vhost.add", "lazysite-nginx-vhost: refused\n" );
    my ( $rc, $out ) = run_inside($t);
    is( $rc, 1, 'exit 1' );
    is_deeply( steps($out), [ 'step apt: ok', 'step site: ok', 'step vhost: FAIL lazysite-nginx-vhost add smoke.test --docroot ' . "$t/www/smoke.test/public_html" . ' exited 1: lazysite-nginx-vhost: refused' ], 'ok, ok, FAIL and nothing after' );
    my $c = join "\n", @{ calls_of($t) };
    unlike( $c, qr/fcgiwrap|^nginx|^curl|apt-get remove/m, 'no daemon started, nothing fetched, nothing removed' );

    my $a = inside_rig();
    spit( "$a/fail.apt-get.update", "E: Failed to fetch\n" );
    my ( $arc, $aout ) = run_inside($a);
    is( $arc, 1, 'apt update failing: exit 1' );
    is_deeply( steps($aout), ['step apt: FAIL apt-get update exited 1: E: Failed to fetch'], 'only the apt step, FAIL' );
    unlike( join( "\n", @{ calls_of($a) } ), qr/useradd|lazysite/, 'and the site was never made' );

    my $m = inside_rig();
    unlink "$m/debs/lazysite-nginx_1.0_all.deb";
    my ( $mrc, $mout ) = run_inside($m);
    is( $mrc, 1, 'a missing deb: exit 1' );
    like( $mout, qr/^step apt: FAIL want one lazysite-common and one lazysite-nginx deb in \S+, found 1 and 0$/m, 'says which' );

    my $s = inside_rig();
    spit( "$s/do.lazysite.provision", "mkdir -p $s/none\n" );
    my ( $src, $sout ) = run_inside($s);
    is( $src, 1, 'provision that leaves no docroot: exit 1' );
    like( $sout, qr/^step site: FAIL provision left no docroot at /m, 'step site FAIL' );
};

subtest 'site follows the install guide: provision may exit 4, the root steps must succeed' => sub {
    my $t = inside_rig();
    spit( "$t/do.lazysite.provision", "mkdir -p $t/www/smoke.test/public_html/assets && echo x > $t/www/smoke.test/public_html/assets/a.css\nexit 4\n" );
    my ( $rc, $out ) = run_inside($t);
    is( $rc, 0, 'provision exiting 4 (installed, not serviceable yet) is the clean host; the run goes on' ) or diag $out;
    is_deeply( steps($out), [ map { "step $_: ok" } qw(apt site vhost serve fetch remove) ], 'every step ok' );

    my $p = inside_rig();
    spit( "$p/do.lazysite.provision", "echo 'lazysite: boom'\nexit 1\n" );
    my ( $prc, $pout ) = run_inside($p);
    is( $prc, 1, 'provision exiting 1: exit 1' );
    like( $pout, qr/^step site: FAIL lazysite provision exited 1: .*boom$/m, 'step site FAIL names the exit' );
    unlike( join( "\n", @{ calls_of($p) } ), qr/^usermod|check/m, 'and no root step ran' );

    for my $c (
        [ 'usermod', 'fail.usermod', qr/^step site: FAIL usermod -aG siteuser www-data exited 1: /m ],
        [ 'check --fix', 'fail.lazysite.check', qr/^step site: FAIL lazysite check --docroot \S+ --fix exited 1: /m ],
        )
    {
        my $f = inside_rig();
        spit( "$f/$c->[1]", "refused\n" );
        my ( $frc, $fout ) = run_inside($f);
        is( $frc, 1, "$c->[0] failing: exit 1" );
        like( $fout, $c->[2], "$c->[0]: the FAIL line" );
        unlike( join( "\n", @{ calls_of($f) } ), qr/^lazysite-nginx-vhost/m, "$c->[0]: the vhost step never ran" );
    }
    my $r = inside_rig();
    rmdir "$r/registry";
    my ( $rrc, $rout ) = run_inside($r);
    is( $rrc, 1, 'a registry that cannot be written: exit 1' );
    like( $rout, qr/^step site: FAIL cannot write the registry entry /m, 'named' );
};

subtest 'serve waits within a bound and fails when a daemon does not come up' => sub {
    my $t = inside_rig();
    spit( "$t/bin/fcgiwrap", "#!/bin/sh\necho \"fcgiwrap \$*\" >> \"\$T/calls\"\necho 'bind: Permission denied' >&2\n", 0755 );
    my ( $rc, $out ) = run_inside( $t, DEB_SMOKE_TRIES => 2 );
    is( $rc, 1, 'no socket: exit 1' );
    like( $out, qr/^step serve: FAIL the fcgiwrap socket \S+ did not come up within 2 tries$/m, 'the socket named, the bound named' );
    like( $out, qr/^  \| bind: Permission denied$/m, 'fcgiwrap\'s own log is shown' );
    ok( !-l "$t/fcgiwrap.sock", 'no link made to a socket that never came' );
    unlike( join( "\n", @{ calls_of($t) } ), qr/^nginx/m, 'nginx never started' );

    my $n = inside_rig();
    spit( "$n/fail.curl", '' );
    my ( $nrc, $nout ) = run_inside( $n, DEB_SMOKE_TRIES => 2 );
    is( $nrc, 1, 'nginx not answering: exit 1' );
    like( $nout, qr/^step serve: FAIL nginx on 127\.0\.0\.1:80 did not come up within 2 tries$/m, 'named' );
};

subtest 'fetch: a wrong status, a wrong type and a body that is not JSON each fail the step' => sub {
    for my $c (
        [ 'the home page not 200', '_', '404', 'text/html', '', qr/^step fetch: FAIL \/ answered 404, not 200$/m ],
        [ 'the home page not HTML', '_', '200', 'application/json', '{}', qr/^step fetch: FAIL \/ answered application\/json, not HTML$/m ],
        [ 'the static file missing', '_assets_a.css', '404', 'text/html', '', qr/^step fetch: FAIL the static file \/assets\/a\.css answered 404, not 200$/m ],
        [ 'search-index not 200', '_search-index', '500', 'text/html', '', qr/^step fetch: FAIL \/search-index answered 500, not 200$/m ],
        [ 'search-index raw template (SM1562)', '_search-index', '200', 'text/html; charset=utf-8', "[% x %]\n", qr/^step fetch: FAIL \/search-index answered text\/html; charset=utf-8, not application\/json \(SM1562: /m ],
        [ 'a body that is not JSON', '_search-index', '200', 'application/json', '{"pages": [oops', qr/^step fetch: FAIL \/search-index body is not JSON$/m ],
        [ 'an empty body', '_search-index', '200', 'application/json', '', qr/^step fetch: FAIL \/search-index body is not JSON$/m ],
        )
    {
        my ( $name, $key, $code, $type, $body, $re ) = @$c;
        my $t = inside_rig();
        spit( "$t/curl/$key.code", $code );
        spit( "$t/curl/$key.type", $type );
        spit( "$t/curl/$key.body", $body );
        my ( $rc, $out ) = run_inside($t);
        is( $rc, 1, "$name: exit 1" );
        like( $out, $re, "$name: the FAIL line" );
        unlike( $out, qr/^step remove:/m, "$name: and remove did not run" );
    }
    my $t = inside_rig();
    spit( "$t/curl/_search-index.body", '[]' );
    my ( $rc, $out ) = run_inside($t);
    is( $rc, 0, 'a body that is JSON (an empty list) passes' ) or diag $out;
};

subtest 'remove: the site files must all still be there after apt remove' => sub {
    my $d = 'www/smoke.test/public_html';
    for my $c (
        [ 'the docroot is gone', "rm -rf \$T/$d", qr/^step remove: FAIL apt remove took the docroot /m ],
        [ 'a file is gone', "rm \$T/$d/index.md", qr/^step remove: FAIL apt remove changed the site's files: /m ],
        [ 'apt remove fails', undef, qr/^step remove: FAIL apt-get remove -y lazysite-nginx lazysite-common exited 1: E: held$/m ],
        )
    {
        my $t = inside_rig();
        if   ( defined $c->[1] ) { spit( "$t/do.apt-get.remove",   "$c->[1]\n" ) }
        else                     { spit( "$t/fail.apt-get.remove", "E: held\n" ) }
        my ( $rc, $out ) = run_inside($t);
        is( $rc, 1, "$c->[0]: exit 1" );
        like( $out, $c->[2], "$c->[0]: the FAIL line" );
    }
};

subtest 'it refuses to run unless it is told it is in the container' => sub {
    my $t = inside_rig();
    my $r;
    {
        local $ENV{T}              = $t;
        local $ENV{PATH}           = "$t/bin:$ENV{PATH}";
        local $ENV{DEB_SMOKE_DEBS} = "$t/debs";
        delete local $ENV{DEB_SMOKE_CONTAINER};
        $r = run_child( [ 'bash', "$root/tools/deb-smoke-inside.sh" ], stderr => 'merge', timeout => 60 );
    }
    is( $? >> 8, 2, 'exit 2' );
    like( $r->{out}, qr/^deb-smoke-inside: refusing to run outside a container$/m, 'its message' );
    is( slurp("$t/calls"), '', 'and no command ran' );
};

subtest 'the docs name the script and the SM1562 note' => sub {
    my $doc = slurp("$root/docs/development.md");
    like( $doc, qr/`deb-smoke ARCHIVE REF`/, 'development.md names the script' );
    like( $doc, qr/SM1562/,                  'and the SM1562 note' );
};

done_testing();

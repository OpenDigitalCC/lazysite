#!/usr/bin/perl
# SM1547: THE DOCKER SMOKE BUILDS THE IMAGE, STARTS IT WITH THE SHIPPED COMPOSE FILE AND ONE SITE,
# FETCHES A PAGE AND A STATIC FILE, AND REMOVES WHAT IT MADE.
#
# tools/docker-smoke.sh is run for real against a stand-in `docker` on PATH (Docker is never run
# here, and never on ai-dev): the stand-in records every call and answers a fetch the way nginx in
# the container would. What is proved is the script's own conduct:
#
#   - it builds, starts, adds the site, fetches the page, fetches the static file and tears down,
#     in that order, using the shipped installers/docker/compose.yaml and $DOCKER_HOST as set;
#   - the last line is `docker smoke: PASS` (exit 0) when both answer 200 with the expected body;
#   - a wrong body, a wrong status, a failed build and a failed start each give
#     `docker smoke: FAIL <why>` as the last line (exit 1), and the container and the image it
#     made are still removed;
#   - on a host in LAZYSITE_SHARED_HOSTS it refuses before it calls docker at all.
#
# Sabotage: remove the `heavy_shared` refusal from docker-smoke.sh and the "refuses" subtest fails;
# drop the `teardown` before the failing verdict and the "removes" subtests fail.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_child);

my $root  = repo_root();
my $smoke = "$root/tools/docker-smoke.sh";
my $tmp   = tempdir( CLEANUP => 1 );
my $bin   = "$tmp/bin";
make_path($bin);

sub spit {
    my ( $p, $t ) = @_;
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
    return;
}

sub slurp {
    open my $f, '<', $_[0] or return '';
    local $/;
    my $t = <$f>;
    close $f;
    return $t;
}

# The stand-in: records "DOCKER_HOST=... args", and answers what the script asks of it.
spit( "$bin/docker", <<'FAKE' );
#!/bin/bash
printf 'DOCKER_HOST=%s %s\n' "${DOCKER_HOST:-}" "$*" >> "$FAKE_DOCKER_LOG"
case "$1" in
    build) exit "${FAKE_BUILD_RC:-0}" ;;
    image) exit 0 ;;
    compose)
        shift
        while [ $# -gt 0 ] && [ "$1" != up ] && [ "$1" != exec ] && [ "$1" != down ] && [ "$1" != logs ]; do shift; done
        verb=$1
        case "$verb" in
            up) exit "${FAKE_UP_RC:-0}" ;;
            down) exit 0 ;;
            logs)
                printf '%s\n' 'lazysite-1  | 127.0.0.1 - - [08/Dec/2026:17:24:40 +0000] "GET /smoke-page HTTP/1.1" 503 62 "-" "curl/8.14.1"' \
                    'lazysite-1  | lazysite: site smoke: refused - install.pl provision failed (exit 255)' \
                    'lazysite-1  | build-manifest: REFUSING - 3 unclassified file(s):' \
                    'lazysite-1  | lazysite-pool: smoke: a pool line' \
                    'lazysite-1  | 127.0.0.1 - - [08/Dec/2026:17:24:42 +0000] "GET /smoke-page HTTP/1.1" 503 62 "-" "curl/8.14.1"'
                exit 0
                ;;
            exec)
                case "$*" in
                    *"lazysite-sites status"*)
                        printf 'SITE STATE HTTP WHY\nsmoke refused 503 install.pl provision failed\n'
                        exit 1
                        ;;
                    *curl*)
                        for last; do :; done
                        case "$last" in
                            */smoke-page) printf '%s\n%s' "${FAKE_PAGE_BODY:-smoke page ok}" "${FAKE_PAGE_CODE:-200}" ;;
                            */smoke.txt) printf '%s\n%s' "${FAKE_STATIC_BODY:-smoke static ok}" "${FAKE_STATIC_CODE:-200}" ;;
                            *) printf 'nothing\n404' ;;
                        esac
                        exit 0
                        ;;
                esac
                exit 0
                ;;
        esac
        ;;
esac
exit 0
FAKE
chmod 0755, "$bin/docker";

my $n = 0;

# Run the smoke with the stand-in first on PATH: ( exit code, output lines, the docker calls ).
sub smoke {
    my (%env) = @_;
    my $log = "$tmp/calls." . ++$n;
    spit( $log, '' );
    my %e = (
        PATH                   => "$bin:$ENV{PATH}",
        FAKE_DOCKER_LOG        => $log,
        LAZYSITE_HOST_SHARED   => 0,
        LAZYSITE_SMOKE_TRIES   => 2,
        LAZYSITE_SMOKE_SLEEP   => 0,
        LAZYSITE_SMOKE_PORT    => 28080,
        DOCKER_HOST            => 'unix:///run/user/2002/docker.sock',
        %env,
    );
    local @ENV{ keys %e } = values %e;
    delete @ENV{ grep { $e{$_} eq '__unset__' } keys %e };
    my $r     = run_child( [ '/bin/bash', $smoke ], stderr => 'merge' );
    my @lines = split /\n/, $r->{out};
    return ( $r->{status} >> 8, \@lines, [ grep {length} split /\n/, slurp($log) ] );
}

# The index of the first call that matches, or -1.
sub at {
    my ( $calls, $re ) = @_;
    for my $i ( 0 .. $#$calls ) { return $i if $calls->[$i] =~ $re }
    return -1;
}

# ---- a pass -----------------------------------------------------------------------------
my ( $rc, $out, $calls ) = smoke();
is( $rc, 0, 'a good run exits 0' ) or diag join "\n", @$out;
is( $out->[-1], 'docker smoke: PASS', 'and its last line is PASS' );

my @order = (
    [ build => qr/^\S+ build -f \S*installers\/docker\/Dockerfile -t lazysite-smoke:\d+ / ],
    [ up    => qr/ compose -p lzsmoke\d+ -f \S*installers\/docker\/compose\.yaml up -d --no-build/ ],
    [ add   => qr/ exec -T lazysite lazysite-sites add smoke smoke\.example\.test/ ],
    [ write => qr/ exec -T lazysite perl \S*lazysite-spawn run smoke -- sh -c / ],
    [ page  => qr/ exec -T lazysite curl .*-H Host: smoke\.example\.test http:\/\/127\.0\.0\.1:8080\/smoke-page/ ],
    [ file  => qr/ exec -T lazysite curl .*-H Host: smoke\.example\.test http:\/\/127\.0\.0\.1:8080\/smoke\.txt/ ],
    [ down  => qr/ compose -p lzsmoke\d+ -f \S*compose\.yaml down -v/ ],
    [ rmi   => qr/ image rm -f lazysite-smoke:\d+/ ],
);
my @idx = map { at( $calls, $_->[1] ) } @order;
for my $i ( 0 .. $#order ) { cmp_ok( $idx[$i], '>=', 0, "it calls: $order[$i][0]" ) or diag join "\n", @$calls }
is_deeply( [ sort { $a <=> $b } @idx ], \@idx, 'in the order: build, up, add, write, page, file, down, image rm' );
like( $calls->[0], qr/^DOCKER_HOST=unix:\/\/\/run\/user\/2002\/docker\.sock /, 'it runs on the DOCKER_HOST it is given (the rootless daemon)' );
is( scalar( grep { !/^DOCKER_HOST=unix:\/\/\/run\/user\/2002\/docker\.sock / } @$calls ), 0, 'every call carries it' );
my ($img) = $calls->[ $idx[0] ] =~ /-t (lazysite-smoke:\d+)/;
like( $calls->[ $idx[1] ], qr/ compose -p lzsmoke\d+ /, 'the project is its own (nothing of an operator\'s is touched)' );
is( scalar( grep { /image rm -f \Q$img\E$/ } @$calls ), 1, 'the image it built is the one it removes' );

# ---- what goes wrong gives FAIL, and still removes what was made ---------------------------
my %bad = (
    'a wrong static body'  => [ { FAKE_STATIC_BODY => 'something else' }, qr/smoke\.txt answered 200 after 2 tries, not 200 with 'smoke static ok'/ ],
    'a 404 for the page'   => [ { FAKE_PAGE_CODE => 404 },                qr/smoke-page answered 404 after 2 tries/ ],
    'a 502 for the static' => [ { FAKE_STATIC_CODE => 502 },              qr/smoke\.txt answered 502/ ],
);
for my $what ( sort keys %bad ) {
    my ( $env, $why ) = @{ $bad{$what} };
    my ( $rc2, $o2, $c2 ) = smoke(%$env);
    is( $rc2, 1, "$what: exits 1" );
    like( $o2->[-1], qr/^docker smoke: FAIL /,  "$what: the last line is FAIL" );
    like( $o2->[-1], $why,                        "$what: and says why" );
    cmp_ok( at( $c2, qr/ compose .* down -v/ ), '>=', 0, "$what: the container is removed" );
    cmp_ok( at( $c2, qr/ image rm -f lazysite-smoke:/ ), '>=', 0, "$what: and the image" );
}
{
    # SM1547 item 4: a FAIL says the cause before it tears down, and the verdict is still last.
    my ( $rc2, $o2, $c2 ) = smoke( FAKE_PAGE_CODE => 503 );
    my $all = join "\n", @$o2;
    like( $all, qr/docker smoke: status: smoke refused 503 install\.pl provision failed/, 'a FAIL prints lazysite-sites status from inside the container' );
    like( $all, qr/docker smoke: log: lazysite-1  \| lazysite: site smoke: refused - install\.pl provision failed \(exit 255\)/, 'and the supervisor\'s line' );
    like( $all, qr/docker smoke: log: lazysite-1  \| lazysite-pool: smoke: a pool line/, 'and the pool\'s line' );
    like( $all, qr/docker smoke: container: lazysite-1  \| build-manifest: REFUSING/, 'and the last lines of the log that are not access lines' );
    unlike( $all, qr/(?:log|container): [^\n]*"GET \/smoke-page/, 'with no access line among them' );
    cmp_ok( at( $c2, qr/ exec -T lazysite lazysite-sites status/ ), '<', at( $c2, qr/ down -v/ ), 'read before the container is removed' );
    like( $o2->[-1], qr/^docker smoke: FAIL /, 'the verdict is still the last line' );
}
{
    my ( $rc2, $o2, $c2 ) = smoke( FAKE_BUILD_RC => 1 );
    is( $rc2, 1, 'a failed build: exits 1' );
    like( $o2->[-1], qr/^docker smoke: FAIL the image did not build/, 'a failed build: the last line says so' );
    is( at( $c2, qr/ up -d/ ), -1, 'a failed build: nothing is started' );
    cmp_ok( at( $c2, qr/ image rm -f / ), '>=', 0, 'a failed build: a half-made image is still removed' );
}
{
    my ( $rc2, $o2, $c2 ) = smoke( FAKE_UP_RC => 1 );
    is( $rc2, 1, 'a failed start: exits 1' );
    like( $o2->[-1], qr/^docker smoke: FAIL the container did not start/, 'a failed start: the last line says so' );
    cmp_ok( at( $c2, qr/ down -v/ ), '>=', 0, 'a failed start: what compose made is removed' );
}

# ---- it refuses on a shared host, before it calls docker -------------------------------------
{
    my ( $rc2, $o2, $c2 ) = smoke( LAZYSITE_HOST_SHARED => 1 );
    is( $rc2, 1, 'refuses on a shared host: exits 1' );
    like( $o2->[-1], qr/^docker smoke: FAIL refused: this is a shared host/, 'refuses on a shared host: the last line says so' );
    is( scalar @$c2, 0, 'refuses on a shared host: docker is never called' );
}
{
    my $h = `hostname -s`;
    chomp $h;
    my ( $rc2, $o2, $c2 ) = smoke( LAZYSITE_HOST_SHARED => '__unset__', LAZYSITE_SHARED_HOSTS => "other $h" );
    is( $rc2, 1, 'refuses on a host named in LAZYSITE_SHARED_HOSTS: exits 1' );
    like( $o2->[-1], qr/^docker smoke: FAIL refused/, 'refuses on a host named in LAZYSITE_SHARED_HOSTS: says so' );
    is( scalar @$c2, 0, 'refuses on a host named in LAZYSITE_SHARED_HOSTS: docker is never called' );
}

# ---- no docker on the machine ----------------------------------------------------------------
{
    my $nd = "$tmp/nodocker";
    make_path($nd);
    symlink( $_, "$nd/" . ( $_ =~ s{.*/}{}r ) ) for grep { -x } qw(/usr/bin/dirname /bin/dirname);
    my ( $rc2, $o2 ) = smoke( PATH => $nd );
    is( $rc2, 1, 'no docker: exits 1' );
    like( $o2->[-1], qr/^docker smoke: FAIL docker is not installed/, 'no docker: says so' );
}

done_testing;

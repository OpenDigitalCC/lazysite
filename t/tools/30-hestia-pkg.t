#!/usr/bin/perl
# SM139 increment 4: static checks that keep the lazysite-hestia package
# honest without a Hestia host. The shipped Apache templates parse (balanced
# sections, the FallbackResource contract, the fcgi socket path matching the
# lazysite@.service/pool-launcher convention), lazysite-hestia-domain
# behaves at the CLI edge (--help, unknown verbs, input validation before
# privilege), the pool-conf writer emits only keys the pool launcher
# actually consumes, and debian/ declares the packaging relations.
use strict;
use warnings;
use Test::More;
use File::Basename qw(basename);
use File::Path     qw(make_path);
use File::Temp     qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $ROOT   = repo_root();
my $HESTIA = "$ROOT/installers/hestia";
my $TOOL   = "$ROOT/tools/lazysite-hestia-domain.pl";
my $POOL   = "$ROOT/tools/lazysite-pool.pl";
my $UNIT   = "$ROOT/debian/lazysite\@.service";

sub slurp {
    my ($path) = @_;
    open my $fh, '<', $path or return '';
    local $/;
    my $text = <$fh>;
    close $fh;
    return $text;
}

# Run the domain tool; returns (exit_code, combined_output).
sub run_tool {
    my ( $env, @args ) = @_;
    local %ENV = %ENV;
    delete $ENV{$_} for qw(
        LAZYSITE_HESTIA_HOME LAZYSITE_REGISTRY_DIR
        LAZYSITE_POOLS_DIR   LAZYSITE_WEB_GROUP
    );
    $ENV{$_} = $env->{$_} for keys %$env;
    my $cmd = join ' ', map { quotemeta } $^X, $TOOL, @args;
    my $out = `$cmd 2>&1`;
    return ( $? >> 8, $out );
}

# --- the socket-path convention, from the sources that define it -------------
# The pool launcher's default run dir and the unit's RuntimeDirectory= are
# the convention the fcgi vhost templates must encode; read them rather
# than hard-coding, so a relocation fails here loudly.
my $pool_src = slurp($POOL);
my ($rundir) = $pool_src =~ /rundir\s*=>\s*'([^']+)'/;
ok( $rundir, "pool launcher declares a default run dir ($rundir)" );
my $unit_src = slurp($UNIT);
my ($rtd) = $unit_src =~ /^RuntimeDirectory=(\S+)/m;
is( "/run/$rtd", $rundir, 'unit RuntimeDirectory= matches the launcher run dir' );

# --- the pool's front door carries the auth the wrapper gave (SM1534, ruling 341) --
# The fcgi templates no longer rewrite /cgi-bin/ to the wrapper: they proxy it to the pool,
# whose front door (Lazysite::FrontDoor::route, with its module-free copy in the worker, held
# equal by t/lint/42) decides each URL. So the check that no script is reachable but through
# the wrapper is made on that route: the two scripts that carry a signed-in identity (the
# page processor and the manager API) are always wrapped, a session or a protected file is
# wrapped, and every other named script is one that authenticates itself.
{
    unshift @INC, "$ROOT/lib";
    require Lazysite::FrontDoor;
    my $dr = tempdir( CLEANUP => 1 );
    make_path("$dr/lazysite/auth");
    open my $acl, '>', "$dr/lazysite/auth/acls.json" or die $!;
    print {$acl} "{}\n";
    close $acl;
    open my $st, '>', "$dr/file.css" or die $!;
    print {$st} "x\n";
    close $st;
    my %unwrapped_ok = map { $_ => 1 } qw(
        lazysite-auth.pl lazysite-dav.pl lazysite-data.pl lazysite-front.pl lazysite-mcp.pl
        lazysite-oauth.pl lazysite-odoo.pl lazysite-oidc.pl lazysite-pay.pl
    );
    subtest 'the pool front door wraps what carries an identity' => sub {
        my @scripts = map { basename($_) } glob("$ROOT/lazysite-*.pl");
        ok( scalar @scripts, 'the shipped scripts are found' );
        for my $s (@scripts) {
            my $d = Lazysite::FrontDoor::route( { docroot => $dr, uri => "/cgi-bin/$s", method => 'GET', cookie => '' } );
            is( $d->{surface}, 'cgi', "$s: routed as a cgi surface" );
            if ( $s =~ /\Alazysite-(?:processor|manager-api)\.pl\z/ ) {
                ok( $d->{wrapped}, "$s: always through the auth wrapper" );
            }
            else {
                ok( $unwrapped_ok{$s}, "$s: run unwrapped only because it authenticates itself (listed)" )
                    or diag("a new script routed outside the wrapper: decide it, then list it here");
                ok( !$d->{wrapped}, "$s: the list above is the routed truth" );
            }
        }
        my $acl_static = Lazysite::FrontDoor::route( { docroot => $dr, uri => '/file.css', method => 'GET', cookie => '' } );
        ok( $acl_static->{wrapped}, 'a static file on a site with an ACL store goes through the wrapper' );
        my $sess = Lazysite::FrontDoor::route( { docroot => $dr, uri => '/about', method => 'GET', cookie => 'lazysite_auth=abc' } );
        ok( $sess->{wrapped}, 'a request carrying the session cookie goes through the wrapper' );
        my $deny = Lazysite::FrontDoor::route( { docroot => $dr, uri => '/lazysite/auth/users.json', method => 'GET', cookie => '' } );
        is( $deny->{surface}, 'denied', 'the engine tree is denied' );
        my $other = Lazysite::FrontDoor::route( { docroot => $dr, uri => '/cgi-bin/anything-else.pl', method => 'GET', cookie => '' } );
        isnt( $other->{surface}, 'cgi', 'an unnamed /cgi-bin/ file is not run as a script' );
    };
}

# --- templates parse and carry the load-bearing directives -------------------
for my $pattern (qw(cgi fcgi)) {
    for my $ext (qw(tpl stpl)) {
        my $path = "$HESTIA/lazysite-$pattern.$ext";
        subtest basename($path) => sub {
            ok( -f $path, 'template shipped' ) or return;
            my $text = slurp($path);

            # Balanced Apache container sections.
            for my $tag (qw(VirtualHost Directory Location FilesMatch IfModule)) {
                my $open  = () = $text =~ /^\s*<\Q$tag\E[\s>"]/mg;
                my $close = () = $text =~ m{^\s*</\Q$tag\E>}mg;
                is( $open, $close, "balanced <$tag> sections ($open)" );
            }

            # Exactly one FallbackResource: the single page-routing entry point.
            my @fb = $text =~ /^\s*FallbackResource\s+(\S+)/mg;
            is( scalar @fb, 1, 'exactly one FallbackResource' );

            # Client-supplied trust headers are stripped at the door.
            like( $text, qr/^\s*RequestHeader unset X-Remote-User/m,
                'strips X-Remote-User' );

            # The auth wrapper fronts the real cgi-bin scripts in both patterns.
            if ( $pattern eq 'cgi' ) {
                like( $text,
                    qr{RewriteRule \^/cgi-bin/.*lazysite-auth\.pl}m,
                    'cgi-bin scripts fronted by the auth wrapper' );
            }
            else {
                # SM1534 (ruling 341): the pool template has no such rewrite, because Apache
                # runs no CGI. The wrapper is the pool's front door, which decides each
                # /cgi-bin/ URL (the route is held below). What this holds is that nothing
                # else can reach a script: no ScriptAlias, no ExecCGI, and /cgi-bin/ and
                # /dav are proxy locations to the pool's socket and nothing else.
                my $code = join "\n", grep { !/^\s*#/ } split /\n/, $text;
                unlike( $code, qr/^\s*ScriptAlias(?:Match)?\b/m, 'no ScriptAlias: Apache starts no script directly' );
                unlike( $code, qr/\bExecCGI\b/,                  'no ExecCGI: Apache runs no CGI' );
                unlike( $code, qr/^\s*AddHandler\s+\S*cgi/mi,    'no CGI handler is added' );
                for my $loc ( '/cgi-bin/', '/dav' ) {
                    like( $code,
                        qr{<Location "\Q$loc\E">\s*SetHandler\s+"proxy:unix:\Q$rundir\E/%domain%\.sock\|fcgi://localhost/"\s*</Location>},
                        "$loc is a proxy location to the pool socket, so its front door decides every request" );
                }
                # No rewrite hands a /cgi-bin/ or /dav request to a file path of the web server's own.
                my @bad = grep { m{^\s*RewriteRule\s+\S*(?:cgi-bin|/dav)\S*\s+(?!/lazysite-pool\b|/cgi-bin/lazysite-auth\.pl\b)\S} }
                    split /\n/, $code;
                is_deeply( \@bad, [], 'no rewrite serves a /cgi-bin/ or /dav request any other way' );
            }

            if ( $pattern eq 'cgi' ) {
                # The runbook CRITICAL: pages route through auth, never the
                # processor directly (or logins silently never take effect).
                is( $fb[0], '/cgi-bin/lazysite-auth.pl',
                    'CGI pattern: FallbackResource -> the auth wrapper' );
                unlike( $text, qr/proxy:unix:/,
                    'CGI pattern has no pool proxying' );
            }
            else {
                is( $fb[0], '/lazysite-pool',
                    'FCGI pattern: FallbackResource -> the pool location' );
                # Socket path follows the unit/launcher convention:
                # RUNDIR/<instance>.sock with instance = the Hestia %domain%.
                like( $text,
                    qr{SetHandler\s+"proxy:unix:\Q$rundir\E/%domain%\.sock\|fcgi://localhost/"},
                    "pool socket is $rundir/%domain%.sock via mod_proxy_fcgi" );
                # Session-bearing requests must stay on the CGI auth path -
                # the pool is anonymous by design (performance.md).
                like( $text, qr/^\s*RewriteCond %\{HTTP_COOKIE\} lazysite_auth=/m,
                    'session cookie carve-out to the CGI auth wrapper' );
            }

            # tpl/stpl pairing: SSL directives only in the .stpl.
            if ( $ext eq 'stpl' ) {
                like( $text, qr/^\s*SSLEngine on/m, 'stpl enables SSL' );
            }
            else {
                unlike( $text, qr/^\s*SSLEngine on/m, 'tpl carries no SSL engine' );
            }
        };
    }
}

# --- lazysite-hestia-domain: CLI edge behaviour ------------------------------
subtest 'domain tool dispatch and validation' => sub {
    my ( $rc, $out ) = run_tool( {}, '--help' );
    is( $rc, 0, '--help: exit 0' );
    like( $out, qr/Usage: lazysite-hestia-domain VERB/, 'usage shown' );
    like( $out, qr/^\s{2}$_( |$)/m, "usage lists '$_'" ) for qw(add remove list);

    ( $rc, $out ) = run_tool( {}, 'frobnicate' );
    is( $rc, 2, 'unknown verb: exit 2' );
    like( $out, qr/unknown verb 'frobnicate'/, 'unknown verb named' );

    ( $rc, $out ) = run_tool( {} );
    is( $rc, 2, 'no verb: exit 2' );

    # Input validation fires BEFORE the root gate (usable error messages
    # for the operator regardless of privilege).
    ( $rc, $out ) = run_tool( {}, 'add', 'user', 'bad domain!' );
    is( $rc, 1, 'add with a bad domain: refused' );
    like( $out, qr/invalid domain/, 'names the domain problem' );

    ( $rc, $out ) = run_tool( {}, 'add', 'user', 'ok.example', '--channel', 'nightly' );
    is( $rc, 1, 'add with a bad channel: refused' );
    like( $out, qr/--channel must be/, 'names the channel problem' );

  SKIP: {
        skip 'running as root: cannot test the non-root refusal', 4 if $> == 0;
        for my $args ( [ 'add', 'user', 'ok.example' ], [ 'remove', 'ok.example' ] ) {
            ( $rc, $out ) = run_tool( {}, @$args );
            is( $rc, 1, "$args->[0] as non-root: refused" );
            like( $out, qr/must run as root/, 'refusal explains the root design' );
        }
    }

    # list needs no root and delegates to the CLI's fleet listing.
    my $reg = tempdir( CLEANUP => 1 );
    ( $rc, $out ) = run_tool( { LAZYSITE_REGISTRY_DIR => $reg }, 'list' );
    is( $rc, 0, 'list: exit 0' );
    like( $out, qr/no sites registered/, 'list delegates to lazysite sites' );
};

# --- pool-conf writer emits only keys the pool launcher consumes -------------
subtest 'pool conf keys match the launcher' => sub {
    my $tool_src = slurp($TOOL);
    # The writer builds the pool conf from [ KEY => value ] pairs; the
    # registry entry uses lowercase keys, so uppercase pairs ARE the pool
    # conf schema.
    my %emitted = map { $_ => 1 } $tool_src =~ /\[\s*([A-Z][A-Z_]+)\s*=>/g;
    # n957: ENGINE= is the daemon conf's key (lazysited@.service reads it; t/tools/66).
    delete $emitted{ENGINE};
    ok( %emitted, 'found the pool-conf key pairs in the writer' );
    ok( $emitted{DOCROOT}, 'DOCROOT= emitted (launcher requires it)' );
    ok( $emitted{USER},    'USER= emitted (launcher requires it)' );

    my %consumed = map { $_ => 1 } $pool_src =~ /\$ENV\{([A-Z][A-Z_]+)\}/g;
    for my $k ( sort keys %emitted ) {
        ok( $consumed{$k}, "emitted key $k= is consumed by lazysite-pool.pl" );
    }
};

# --- debian packaging declares the relations ---------------------------------
subtest 'debian/ metadata' => sub {
    my $control = slurp("$ROOT/debian/control");
    my ($stanza) = $control =~ /(^Package: lazysite-hestia\n.*?)(?:\n\n|\z)/ms;
    ok( $stanza, 'control has a lazysite-hestia stanza' ) or return;
    like( $stanza, qr/^Architecture: all$/m, 'Architecture: all' );
    like( $stanza, qr/^ lazysite-common \(= \$\{source:Version\}\),$/m,
        'strict same-version dependency on lazysite-common' );
    like( $stanza, qr/^ sudo,$/m, 'depends on sudo (the drop mechanism)' );

    my $install = slurp("$ROOT/debian/lazysite-hestia.install");
    # SM283: 'proxy' is in this list because the package shipping only the
    # Apache half is the whole defect. The nginx proxy answers static requests
    # before Apache is involved, so a template set that covers one layer covers
    # none of the deployment.
    for my $pattern (qw(cgi fcgi proxy)) {
        for my $ext (qw(tpl stpl)) {
            like( $install,
                qr{^installers/hestia/lazysite-$pattern\.$ext\s+usr/share/lazysite-hestia/templates$}m,
                "ships lazysite-$pattern.$ext to the templates dir" );
        }
    }

    # The operator has to put the proxy template in Hestia's OTHER template
    # directory and apply it with a different command; a README that describes
    # only the Apache half is how the layer goes missing on a live host.
    my $readme = slurp("$ROOT/debian/lazysite-hestia.README.Debian");
    like( $readme, qr{templates/web/nginx},
        'README.Debian names the nginx proxy template directory' );
    like( $readme, qr{v-change-web-domain-proxy-tpl},
        'README.Debian gives the proxy apply command' );
    like( $readme, qr{x-lazysite-front}i,
        'README.Debian gives the probe that says which front end replied' );

    like( slurp("$ROOT/debian/rules"),
        qr{install -D -m 0755 tools/lazysite-hestia-domain\.pl debian/lazysite-hestia/usr/bin/lazysite-hestia-domain},
        'rules installs /usr/bin/lazysite-hestia-domain' );

    like( slurp("$ROOT/debian/lazysite-hestia.manpages"),
        qr{^debian/man1/lazysite-hestia-domain\.1$}m,
        'man page listed for the domain tool' );
    like( slurp("$ROOT/tools/gen-manpages.pl"),
        qr{'lazysite-hestia-domain'}, 'gen-manpages.pl renders its POD' );

    ok( -f "$ROOT/debian/lazysite-hestia.README.Debian",
        'README.Debian shipped for the hestia package' );

    # POD is valid so the man page actually builds.
    my $pod = `podchecker \Q$TOOL\E 2>&1`;
    like( $pod, qr/pod syntax OK/, 'lazysite-hestia-domain POD valid' );
};

done_testing();

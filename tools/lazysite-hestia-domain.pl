#!/usr/bin/perl
# tools/lazysite-hestia-domain.pl - HestiaCP panel-side integrator (SM139
# increment 4). The lazysite-hestia deb installs this as
# /usr/bin/lazysite-hestia-domain.
#
# The hook-shaped provisioning command: it runs AS ROOT by design, because
# it is the panel-side integrator - the piece that does the few things only
# root can do on a Hestia box (lay out the 0551-locked domain root, hand
# the docroot to the web-server group, write the host-side registry, pool
# and daemon files, enable the systemd units) and then DROPS to the site
# user for everything that writes into the site tree. The drop is explicit
# and early: after the bounded root layout pass, every site-tree write
# happens under `sudo -n -u <panel-user>`, keeping the SM139 principle
# intact - no root writes into site trees.
#
# Verbs:
#   add USER DOMAIN [--channel edge|beta|stable|certified] [--policy auto|manual] [--fcgi]
#                   [--workers N] [--max-requests N] [--daemon] [--starter]
#   deploy USER DOMAIN [--sysop NAME] [--channel edge|beta|stable|certified] [--pool on|off]
#   rollout [--list] [--verbose|-v] [--templates] [--rebuild] [--rebuild-exposed] [--proxy]
#           [--reapply-acls] [--reapply-acls-dry-run] [--force-security]
#   takeover
#   remove DOMAIN
#   list
#
# `add` deliberately does NOT apply the Hestia web template
# (v-change-web-domain-tpl) itself: template application forces a vhost
# rebuild and is the operator's panel action - see README.Debian in the
# lazysite-hestia package for the 3-step onboarding. `deploy` is the one
# command that does all of it (SM1540): a port of the tarball's
# lazysite-hestia-deploy.sh that runs from the debs, for a new site or an
# existing one from either flow.
#
# Core-only Perl; no CPAN deps.

use strict;
use warnings;
use Cwd            qw(abs_path);
use File::Basename qw(dirname);
use File::Compare  ();
use File::Copy     ();
use File::Find     ();
use Getopt::Long   ();
use POSIX          ();

Getopt::Long::Configure( 'no_ignore_case', 'bundling_override' );

# Host-layout defaults, each overridable by environment for non-standard
# hosts (Hestia's HOMEDIR is configurable) and for the test suite.
my $HOME_BASE = length( $ENV{LAZYSITE_HESTIA_HOME} // '' )
    ? $ENV{LAZYSITE_HESTIA_HOME}
    : '/home';
my $REGISTRY_DIR = length( $ENV{LAZYSITE_REGISTRY_DIR} // '' )
    ? $ENV{LAZYSITE_REGISTRY_DIR}
    : '/etc/lazysite/sites.d';
# n975: where `remove` leaves its record that it took lazysite off a domain (one file per domain).
my $REMOVED_DIR = length( $ENV{LAZYSITE_REMOVED_DIR} // '' )
    ? $ENV{LAZYSITE_REMOVED_DIR}
    : '/var/lib/lazysite/removed';
my $POOLS_DIR = length( $ENV{LAZYSITE_POOLS_DIR} // '' )
    ? $ENV{LAZYSITE_POOLS_DIR}
    : '/etc/lazysite/pools';
my $DAEMON_DIR = length( $ENV{LAZYSITE_DAEMON_DIR} // '' )
    ? $ENV{LAZYSITE_DAEMON_DIR}
    : '/etc/lazysite/daemon';
# SM760: the web server's CGI user, which is the runtime's user on the plain
# CGI flow (see `add --daemon`).
# SM1196: where Hestia keeps its template trees, and where this release's own
# copies are. Overridable so the hints below can be tested on fixtures.
my $TPL_BASE = length( $ENV{LAZYSITE_HESTIA_TEMPLATES} // '' )
    ? $ENV{LAZYSITE_HESTIA_TEMPLATES}
    : '/usr/local/hestia/data/templates/web';
my $TPL_SRC_DIR = length( $ENV{LAZYSITE_TEMPLATE_SRC} // '' )
    ? $ENV{LAZYSITE_TEMPLATE_SRC}
    : '/usr/share/lazysite-hestia/templates';
my $WEB_USER = length( $ENV{LAZYSITE_WEB_USER} // '' ) ? $ENV{LAZYSITE_WEB_USER} : 'www-data';
my $WEB_GROUP = length( $ENV{LAZYSITE_WEB_GROUP} // '' )
    ? $ENV{LAZYSITE_WEB_GROUP}
    : 'www-data';

# n957 (SM1540): the install-origin marker, a key=value file recording which flow
# installed the host (origin=deb|tarball). LAZYSITE_INSTALL_ORIGIN moves it for tests.
my $ORIGIN_FILE = length( $ENV{LAZYSITE_INSTALL_ORIGIN} // '' )
    ? $ENV{LAZYSITE_INSTALL_ORIGIN}
    : '/var/lib/lazysite/install-origin';

# n958 (SM1540 step 2): the release `deploy` installs from (the deb's payload).
my $RELEASE_DIR = length( $ENV{LAZYSITE_RELEASE_DIR} // '' )
    ? $ENV{LAZYSITE_RELEASE_DIR}
    : '/usr/share/lazysite';

# n958 (SM1540 step 2): where the pool sockets are (the pool's own default, /run/lazysite).
my $RUN_DIR = length( $ENV{LAZYSITE_RUN_DIR} // '' )
    ? $ENV{LAZYSITE_RUN_DIR}
    : '/run/lazysite';

# n961 (SM1540 step 4): the takeover of a tarball host. Where the tarball flow put its units
# and its pool launcher, where the deb's launcher is, where what was taken over is kept, and
# the list of the copies the tarball releases shipped (tools/gen-tarball-shipped.pl).
# LAZYSITE_UNIT_DIR is the deb's own unit directory in `deploy`, so the tarball's has its own name.
my $TARBALL_UNIT_DIR = length( $ENV{LAZYSITE_TARBALL_UNIT_DIR} // '' )
    ? $ENV{LAZYSITE_TARBALL_UNIT_DIR}
    : '/etc/systemd/system';
my $TARBALL_LAUNCHER_DIR = length( $ENV{LAZYSITE_POOL_LAUNCHER_DIR} // '' )
    ? $ENV{LAZYSITE_POOL_LAUNCHER_DIR}
    : '/usr/local/lib/lazysite/tools';
my $ADOPTED_DIR = length( $ENV{LAZYSITE_ADOPTED_DIR} // '' )
    ? $ENV{LAZYSITE_ADOPTED_DIR}
    : '/var/lib/lazysite/adopted';
my $SHIPPED_FILE = length( $ENV{LAZYSITE_TARBALL_SHIPPED} // '' )
    ? $ENV{LAZYSITE_TARBALL_SHIPPED}
    : '/usr/share/lazysite-hestia/tarball-shipped.sha256';
my $DEB_LAUNCHER = length( $ENV{LAZYSITE_DEB_LAUNCHER} // '' )
    ? $ENV{LAZYSITE_DEB_LAUNCHER}
    : "$RELEASE_DIR/tools/lazysite-pool.pl";

# n981: set before the dispatch below, which runs at this point of the file.
our ( $PRIOR_TPL, $PRIOR_PROXY ) = ( '', '' );

# Dispatch runs only when this file is the program; a test that loads it with `do`
# gets the subs and no verb (caller is empty only for the program itself).
unless (caller) {
    my $verb = shift @ARGV;
    $verb = defined $verb ? $verb : '';

    if    ( $verb eq '' )                                     { usage(2) }
    elsif ( $verb eq 'help' || $verb =~ /^-{0,2}help$|^-h$/ ) { usage(0) }
    elsif ( $verb eq 'add' )                                  { exit cmd_add() }
    elsif ( $verb eq 'deploy' )                               { exit cmd_deploy() }
    elsif ( $verb eq 'rollout' )                              { exit cmd_rollout() }
    elsif ( $verb eq 'takeover' )                             { exit cmd_takeover() }
    elsif ( $verb eq 'remove' )                               { exit cmd_remove() }
    elsif ( $verb eq 'list' )                                 { exit cmd_list() }
    else {
        print {*STDERR} "lazysite-hestia-domain: unknown verb '$verb'\n\n";
        usage(2);
    }
}

# ---------- usage / errors ----------

sub usage {
    my ($rc) = @_;
    my $fh = ( $rc // 0 ) == 0 ? *STDOUT : *STDERR;
    print {$fh} <<'USAGE';
Usage: lazysite-hestia-domain VERB [options]

HestiaCP panel-side integrator for lazysite domains. Runs as root (the
panel context) and drops to the site user for every site-tree write.

Verbs:
  add USER DOMAIN [--channel edge|beta|stable|certified] [--policy auto|manual] [--fcgi]
                  [--workers N] [--max-requests N] [--daemon] [--starter]
        Prepare the Hestia domain layout as root (locked domain root,
        docroot group/setgid), then provision the site AS THE PANEL USER
        (sudo -u USER lazysite provision), register it in
        /etc/lazysite/sites.d/, and with --fcgi write
        /etc/lazysite/pools/DOMAIN.conf and enable lazysite@DOMAIN.
        ALWAYS writes /etc/lazysite/daemon/DOMAIN.conf and enables
        lazysited@DOMAIN.timer, the site's persistent runtime (SM666).
        That does nothing until the site's sysop also enables the
        `daemon` extension - the unit is the host's switch, the extension the
        site's - so a site not using it costs one short-lived process
        every five minutes and shows as `inactive (dead)`, which is the
        correct resting state and not a fault. --daemon is accepted and
        ignored; it used to be how you asked for this.
        The channel is edge unless --channel says otherwise or the site's
        registry entry already holds one, as the tarball deploy does. An
        existing registry entry is merged into, never overwritten: keys
        this verb does not set (pool=) are kept. It writes the install-origin
        marker (origin=deb) when none exists.
        --starter adds lazysite's starter pages (demos, sample contact
        and members pages); a new site has none without it (SM1285),
        and has the /docs manual and a minimal home page either way.
        Afterwards apply BOTH templates yourself - the Apache one that
        carries the access rules, and the nginx proxy in front of it,
        which otherwise answers static requests before Apache sees them:
          v-change-web-domain-tpl       USER DOMAIN lazysite-cgi|lazysite-fcgi yes
          v-change-web-domain-proxy-tpl USER DOMAIN lazysite-proxy
  deploy USER DOMAIN [--sysop NAME] [--channel edge|beta|stable|certified] [--pool on|off]
        The whole install or upgrade of a Hestia domain, in one command, from
        the release this package ships (/usr/share/lazysite) and the templates
        under /usr/share/lazysite-hestia/templates: a new site, or an existing
        one from either flow (the tarball's included), which is adopted and
        upgraded rather than refused. It applies the lazysite-app template and
        the nginx proxy on a first deploy, installs or upgrades the site as
        USER, sets the layout and permissions the CGI needs, writes the
        registry entry, puts the site on the FastCGI pool (a lazysite-app
        site, with no option; --pool off is the per-site opt-out and --pool on
        clears it), provisions the persistent runtime, runs the health check
        with --fix, and with --sysop NAME makes that person the first operator
        and prints their claim link. It ends with one summary. Before a pool
        is started the site's own processor is compiled as USER, and a perl
        module it lacks is named with its Debian package; a pool that does not
        start leaves the site on lazysite-app, serving, with a FAIL line that
        names the cause (the unit's last journal lines when it did not answer).
        Exit status: 0 installed and serviceable; 1 the install or its
        verification failed; 2 a mistake in the invocation; 4 skipped by the
        site's update channel; 5 installed, and the health check still names a
        failure; 6 installed and serving on lazysite-app, but the pool did not
        start.
        Environment: LAZYSITE_FORCE_SECURITY=1 (a security release past the
        channel), LAZYSITE_APPLY_TEMPLATE=1 (re-apply lazysite-app),
        LAZYSITE_STARTER=1 (the starter pages on a new site),
        LAZYSITE_RELOAD_NGINX=1 (reload nginx after an upgrade).
  rollout [--list] [--verbose|-v] [--templates] [--rebuild] [--rebuild-exposed] [--proxy]
          [--reapply-acls] [--reapply-acls-dry-run] [--force-security]
        Update every lazysite site on the host from the release this package
        ships (/usr/share/lazysite): the deb host's replacement for the
        tarball's lazysite-hestia-update-all.sh, with the same options, table,
        summary and exit statuses. Each site's update is the deploy above.
        --list shows the table and changes nothing; --templates refreshes
        Hestia's lazysite templates; --rebuild (implies --templates) rebuilds
        the vhosts; --rebuild-exposed rebuilds only the vhosts that pass
        X-Forwarded-For through; --proxy (implies --templates) moves each site
        onto the lazysite-proxy nginx template; --reapply-acls and
        --reapply-acls-dry-run re-apply or only check the stored access rules;
        --force-security passes a release that declares itself
        security-critical past the sites' update channels.
        Exit status: 0 every site updated and nothing found; 1 the rollout
        failed (a site's install, a proxy move or a template refresh) and a
        retry is meaningful; 2 it succeeded and the fleet has findings, or a
        site is installed and not serviceable, and a human is needed (or a
        mistake in the invocation); 3 the proxy template is not staged.
  takeover
        Run by the package's postinst, not by hand: on a host the tarball
        flow installed, keep the units it put in /etc/systemd/system and its
        pool launcher under /var/lib/lazysite/adopted (when each is an
        unedited copy of one a release shipped), remove the units, link the
        launcher to this package's, daemon-reload, and record it in
        /var/lib/lazysite/install-origin. Nothing is stopped or restarted:
        the pools move at the next `rollout`. Changes nothing a second time.
        The package's postrm puts it all back on `apt remove`.
  remove DOMAIN
        Stop and disable the lazysite@DOMAIN pool and the lazysited@DOMAIN
        runtime (whichever exist), remove their configs and the registry
        entry, and takes the domain off lazysite completely: it puts back
        the Hestia web template (and the nginx proxy template) the domain
        had before its first `deploy`, which the deploy recorded in the
        registry entry as prior_template= and prior_proxy=:
          v-change-web-domain-tpl       USER DOMAIN TEMPLATE yes
          v-change-web-domain-proxy-tpl USER DOMAIN TEMPLATE
        and says what it set. A domain with no recorded template (deployed
        before this was kept, or already on a lazysite template at its first
        deploy) keeps its template: remove says so and names the command to
        run (default is the usual choice). A Hestia command that fails is
        reported with the command to run by hand, and the rest of the removal
        goes on. NEVER deletes the docroot - the site files stay.
  list
        List registered lazysite sites (alias for `lazysite sites`).
  help
        This help.

Environment (host-layout overrides):
  LAZYSITE_HESTIA_HOME    Hestia home base (default /home)
  LAZYSITE_REGISTRY_DIR   site registry (default /etc/lazysite/sites.d)
  LAZYSITE_POOLS_DIR      pool configs (default /etc/lazysite/pools)
  LAZYSITE_DAEMON_DIR     daemon configs (default /etc/lazysite/daemon)
  LAZYSITE_HESTIA_TEMPLATES  Hestia web template root (default
                          /usr/local/hestia/data/templates/web)
  LAZYSITE_TEMPLATE_SRC   this release's template copies (default
                          /usr/share/lazysite-hestia/templates)
  LAZYSITE_INSTALL_ORIGIN the install-origin marker (default
                          /var/lib/lazysite/install-origin)
  LAZYSITE_RELEASE_DIR    the release `deploy` installs from (default
                          /usr/share/lazysite)
  LAZYSITE_TARBALL_UNIT_DIR  where the tarball flow put its units, for
                          `takeover` (default /etc/systemd/system)
  LAZYSITE_POOL_LAUNCHER_DIR  where it put the pool launcher (default
                          /usr/local/lib/lazysite/tools)
  LAZYSITE_ADOPTED_DIR    where `takeover` keeps what it took over (default
                          /var/lib/lazysite/adopted)
  LAZYSITE_TARBALL_SHIPPED  the list of the copies the tarball releases shipped
                          (default /usr/share/lazysite-hestia/tarball-shipped.sha256)
  LAZYSITE_DEB_LAUNCHER   this package's launcher (default RELEASE_DIR/tools/lazysite-pool.pl)
  LAZYSITE_HESTIA        where Hestia is, for `deploy` (default
                          /usr/local/hestia)
  LAZYSITE_WEB_GROUP      web-server group (default www-data)
  LAZYSITE_WEB_USER       web-server CGI user (default www-data) - the runtime's
                          user for `add --daemon` without --fcgi

Full documentation: man lazysite-hestia-domain.
USAGE
    exit( $rc // 0 );
}

sub fail {
    my ($msg) = @_;
    $msg =~ s/\n?$/\n/;
    print {*STDERR} "lazysite-hestia-domain: $msg";
    exit 1;
}

sub require_root {
    my ($what) = @_;
    return if $> == 0;
    fail( "'$what' must run as root: it is the panel-side integrator (it\n"
            . "prepares the Hestia-owned domain layout and the host registry/pool\n"
            . "files), and it DROPS to the site user for every site-tree write.\n"
            . 'Re-run with sudo.' );
}

sub run_or_fail {
    my (@cmd) = @_;
    my $rc = system(@cmd);
    return if $rc == 0;
    my $why = $rc == -1 ? "cannot run: $!" : 'exit ' . ( $rc >> 8 );
    fail( "command failed ($why): " . join( ' ', @cmd ) );
}

# ---------- shared helpers ----------

# The lazysite CLI lives next to this command in every install shape:
#   /usr/bin/lazysite-hestia-domain      -> /usr/bin/lazysite       (deb)
#   TREE/tools/lazysite-hestia-domain.pl -> TREE/tools/lazysite-cli.pl
sub cli_path {
    my $bin = dirname( abs_path($0) );
    for my $cand ( "$bin/lazysite", "$bin/lazysite-cli.pl" ) {
        return $cand if -f $cand;
    }
    fail( "cannot locate the `lazysite` CLI next to $bin\n"
            . '(is lazysite-common installed?)' );
}

# Domain names become file names (registry, pool conf, unit instance) and
# path components - allow only the safe hostname alphabet.
sub check_domain {
    my ($domain) = @_;
    fail('DOMAIN is required') unless length( $domain // '' );
    # SM791: \A...\z, not ^...$. Perl's $ matches BEFORE a trailing newline, so
    # "example.com\n" passed this check - and a newline in the domain is the
    # only route by which one could reach a value in write_kv_file, which
    # writes KEY=VALUE lines into a root-owned systemd EnvironmentFile. Not
    # exploitable as it stands (the alphabet has no '=' and no space, so an
    # injected tail is a bare path systemd ignores), which is exactly why it is
    # cheap to close.
    fail("invalid domain '$domain' (allowed: [A-Za-z0-9._-], no leading dot/dash)")
        if $domain !~ /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/;
    return $domain;
}

sub pool_conf_path {
    my ($domain) = @_;
    return "$POOLS_DIR/$domain.conf";
}

sub daemon_conf_path {
    my ($domain) = @_;
    return "$DAEMON_DIR/$domain.conf";
}

# ---------- add ----------

sub cmd_add {
    my %o = (
        channel      => '',
        policy       => '',
        fcgi         => 0,
        daemon       => 0,
        workers      => 3,
        max_requests => 500,
        starter      => 0,
    );
    # GetOptions first (it permutes options out of @ARGV), positionals after,
    # so `add --fcgi USER DOMAIN` and `add USER DOMAIN --fcgi` both work.
    Getopt::Long::GetOptions(
        'channel=s'      => \$o{channel},
        'policy=s'       => \$o{policy},
        'fcgi'           => \$o{fcgi},
        'daemon'         => \$o{daemon},
        'workers=i'      => \$o{workers},
        'max-requests=i' => \$o{max_requests},
        'starter'        => \$o{starter},        # SM1285 (ruling 33): opt-in
    ) or usage(2);
    my ( $user, $domain ) = @ARGV;
    fail('add needs USER and DOMAIN: lazysite-hestia-domain add USER DOMAIN')
        unless length( $user // '' ) && length( $domain // '' );
    check_domain($domain);
    # SM1256: the ladder's four rungs (ADR 0010), as `lazysite provision`, which
    # this passes the value on to, accepts them. `certified` was refused here
    # alone, so a Hestia site could not be provisioned on it in one step.
    fail("--channel must be 'edge', 'beta', 'stable' or 'certified'")
        if length $o{channel} && $o{channel} !~ /^(?:edge|beta|stable|certified)$/;
    fail("--policy must be 'auto' or 'manual'")
        if length $o{policy} && $o{policy} !~ /^(?:auto|manual)$/;
    require_root('add');

    my ( $uid, $ugid ) = ( getpwnam $user )[ 2, 3 ];
    fail("panel user '$user' does not exist") unless defined $uid;
    fail("panel user must not be root (SM139: sites are never owned by root)")
        if $uid == 0;
    my $web_gid = getgrnam($WEB_GROUP);
    fail( "web-server group '$WEB_GROUP' does not exist "
            . '(set LAZYSITE_WEB_GROUP for a non-Apache-standard host)' )
        unless defined $web_gid;

    my $domdir  = "$HOME_BASE/$user/web/$domain";
    my $docroot = "$domdir/public_html";
    my $cgibin  = "$domdir/cgi-bin";
    fail( "no Hestia domain at $domdir - create the domain in Hestia first\n"
            . "(v-add-web-domain $user $domain), then re-run this command" )
        unless -d $domdir;
    fail("no docroot at $docroot") unless -d $docroot;

    # --- root layout pass (bounded; the only root actions on the tree) ---
    # The Hestia domain root is mode 0551: the owner cannot create entries
    # in it, so the sibling trees install.pl populates (extensions/, tools/,
    # lib/) must be pre-created by root, owned by the user.
    print "==> preparing domain layout (as root)\n";
    for my $sib (qw(extensions tools lib)) {
        my $d = "$domdir/$sib";
        if ( !-d $d ) {
            mkdir $d or fail("mkdir $d: $!");
        }
        chown $uid, $ugid, $d or fail("chown $d: $!");
    }
    if ( !-d $cgibin ) {
        mkdir $cgibin or fail("mkdir $cgibin: $!");
    }
    # The CGI runs as the web-server user (SuexecUserGroup is off in the
    # shipped templates) and writes rendered .html across the docroot:
    # hand the tree to <user>:<web-group> with setgid dirs so everything
    # the site user provisions below inherits the web group - ownership
    # correct by construction, no chown-after repair pass.
    for my $top ( $docroot, $cgibin ) {
        File::Find::find(
            {
                no_chdir => 1,
                wanted   => sub {
                    my $p = $File::Find::name;
                    return if -l $p;    # never chase symlinks out of the tree
                    chown $uid, $web_gid, $p or fail("chown $p: $!");
                    if ( -d _ ) {
                        chmod 02775, $p or fail("chmod $p: $!");
                    }
                },
            },
            $top
        );
    }

    # --- THE DROP: every site-tree write below runs as the panel user ---
    print "==> provisioning $domain from the host payload (as $user)\n";
    my @prov = ( 'sudo', '-n', '-u', $user, '--', $^X, cli_path(),
        'provision', '--docroot', $docroot, '--cgibin', $cgibin,
        '--domain',  $domain );
    # n957 (SM1540): on Hestia the channel is edge unless asked for (or already
    # registered), as the tarball deploy does (lazysite-hestia-deploy.sh write_registry);
    # provision is told the same value so the site's conf and the entry agree.
    my $channel = registry_channel( "$REGISTRY_DIR/$domain", $o{channel} );
    push @prov, '--channel', $channel;
    push @prov, '--policy',  $o{policy} if length $o{policy};
    push @prov, '--starter' if $o{starter};
    run_or_fail(@prov);

    # Secrets dirs: group-writable, off the world, so the web-server CGI
    # can mint auth/.secret and the rate-limit DBs (login depends on it).
    # Mode-only adjustments, same as the old template rebuild hook.
    # SM850: built by hand on purpose - this core-only root tool loads no
    # Lazysite module, and the tree is the one the install above just laid out
    # in a fresh docroot, which is always inside it (t/lint/37 names it).
    for my $sec ( "$docroot/lazysite/auth", "$docroot/lazysite/forms" ) {
        next unless -d $sec;
        chmod 02770, $sec or fail("chmod $sec: $!");
    }

    # --- host-side registration (root territory: /etc/lazysite) ---
    # The unprivileged provision run above cannot write the root-owned
    # registry (it prints the entry instead); this integrator IS the admin,
    # so record the site for fleet tooling (lazysite upgrade --all / sites).
    # Key set matches the CLI's reader: docroot/cgibin/owner/channel/policy.
    # channel/policy are provision-time caches; without --channel the conf
    # seeded by `provision --domain` says update_channel: stable, so cache
    # that, not 'edge'.
    # n957 (SM1540): an entry that exists is MERGED into, never overwritten: the
    # keys this verb does not set (pool=, from either flow) are kept.
    write_kv_file(
        "$REGISTRY_DIR/$domain",
        registry_pairs(
            path    => "$REGISTRY_DIR/$domain",
            docroot => $docroot,
            cgibin  => $cgibin,
            owner   => $user,
            channel => $o{channel},
            policy  => $o{policy},
        ),
        ''
    );
    print "==> registered: $REGISTRY_DIR/$domain\n";
    write_install_origin();

    # --- FastCGI pool (production shape; plain CGI needs none of this) ---
    if ( $o{fcgi} ) {
        my $conf = pool_conf_path($domain);
        write_kv_file(
            $conf,
            [
                [ DOCROOT => $docroot ],
                [ USER    => $user ],
                [ GROUP   => $WEB_GROUP ],

                # n957 (SM1540): the site's cgi-bin, as the tarball deploy writes it.
                [ CGIBIN       => $cgibin ],
                [ WORKERS      => $o{workers} ],
                [ MAX_REQUESTS => $o{max_requests} ],

                # SM1534 (ruling 341): the lazysite-fcgi template sends the pool every
                # dynamic request, and the pool's front door tells the surfaces apart.
                [ FRONT_DOOR => 1 ],
            ],
            "# lazysite FastCGI pool for $domain - consumed by lazysite\@.service\n"
                . "# via tools/lazysite-pool.pl. After editing:\n"
                . "#   systemctl restart lazysite\@$domain\n"
        );
        print "==> pool config: $conf\n";
        enable_unit( 'lazysite', $domain,
            "pool enabled: lazysite\@$domain (socket /run/lazysite/$domain.sock)" );
    }

    # --- persistent runtime (SM666) - the host's half of two switches ---
    # The conf carries the same two keys the pool's does, because the unit
    # has the same problem: systemd cannot template User= from an instance
    # name that is a domain. lazysited drops to USER before loading any
    # daemon code. The OTHER switch is the `daemon` extension, the site's own
    # and born disabled (ADR 0009); with the extension off the unit starts,
    # exits 0 and stays quiet, which is why it is safe to enable here.
    # SM893: ARMED FOR EVERY SITE, ruled by the release manager 2026-09-15.
    #
    # This used to be `if ( $o{daemon} )` - opt-in, on a flag somebody had to
    # remember. The Hestia deploy path already armed every site on every run,
    # so the two flows disagreed: a tarball site got the host half whether it
    # wanted it or not, and a deb site got it only if the operator typed
    # --daemon. A sysop who then enabled the extension on such a site got a
    # runtime that never ran and nothing that said why.
    #
    # Arming everyone is safe for the reason written below and already
    # demonstrated by the tarball flow: with the extension off the unit starts,
    # exits 0 and stays quiet. The cost is one short-lived process every five
    # minutes per site that is not using it; the benefit is that enabling the
    # extension is all a sysop ever has to do.
    #
    # `--daemon` is still accepted and now means nothing. It is not removed,
    # because runbooks and scripts pass it, and a flag that errors is a worse
    # welcome than a flag that is already true.
    {
        my $conf = daemon_conf_path($domain);
        # SM760: USER= is the unix user the REQUEST PATH writes as - the
        # pool's USER with --fcgi (the pool serves requests as the panel
        # user), the web server's CGI user otherwise. The runtime reads what
        # the request path writes and vice versa, and a 0660 file owned by
        # one is closed to the other; the first version wrote the panel user
        # unconditionally and the runtime could not read a groups-settings
        # file www-data had just rewritten.
        my $runtime_user = $o{fcgi} ? $user : $WEB_USER;
        write_kv_file(
            $conf,
            [
                [ DOCROOT => $docroot ],
                [ USER    => $runtime_user ],

             # n957 (SM1540): the site's own engine, as the tarball deploy writes it
             # (lazysited@.service defaults ENGINE to the deb payload; this overrides it).
                [ ENGINE => $domdir ],
            ],
            "# lazysite persistent runtime for $domain - consumed by\n"
                . "# lazysited\@.service via tools/lazysited.pl. After editing:\n"
                . "#   systemctl restart lazysited\@$domain\n"
        );
        print "==> daemon config: $conf\n";
        # SM757: the TIMER is what is enabled - it starts the service, and
        # re-starts it every five minutes while it is not running, so a sysop
        # enabling the extension (no root) is picked up without an operator.
        enable_unit( 'lazysited', "$domain.timer",
            "runtime enabled: lazysited\@$domain.timer - it starts the runtime "
                . 'within five minutes of the sysop enabling the daemon extension '
                . 'and naming a daemon_job_user holding run_jobs' );
    }

    print "\nDone. Now apply the matching web template in Hestia:\n"
        . '    v-change-web-domain-tpl '
        . "$user $domain "
        . ( $o{fcgi} ? 'lazysite-fcgi' : 'lazysite-cgi' )
        . " yes\n";
    my $applying = $o{fcgi} ? 'lazysite-fcgi' : 'lazysite-cgi';
    template_hint($applying);

    # SM1685: and the template pair the domain is on now, when it is another lazysite one
    # (lazysite-app, or the plain lazysite template): its copy goes stale the same way.
    my ($on_now) = hestia_domain_templates( $user, $domain );
    template_hint($on_now) if $on_now =~ /\Alazysite(?:-app)?\z/;

    # SM283. Printed as a second step rather than folded into the line above,
    # because it is a second LAYER: the web template is Apache's and carries
    # lazysite's access rules, while nginx sits in front of it and answers
    # static requests by extension. Leave the domain on a stock proxy and a
    # protected section gates its pages while publishing its images and PDFs.
    print "\nAnd the proxy template, so the front end respects the same rules:\n"
        . "    v-change-web-domain-proxy-tpl $user $domain lazysite-proxy\n"
        . "    curl -sI https://$domain/ | grep -i x-lazysite-front"
        . "    # confirms which front end replied\n";
    proxy_template_hint();
    return 0;
}

# n957 (SM1540): the entries of an existing registry file, in file order, as
# [ key, value ] pairs. No file reads as none; a line without '=' or a comment is skipped.
sub read_kv_pairs {
    my ($path) = @_;
    my @pairs;
    open my $fh, '<', $path or return @pairs;
    while ( my $line = <$fh> ) {
        chomp $line;
        next if $line =~ /^\s*#/ || $line !~ /=/;
        my ( $k, $v ) = split /=/, $line, 2;
        $k =~ s/^\s+|\s+$//g;
        $v =~ s/^\s+|\s+$//g;
        push @pairs, [ $k, $v ] if length $k;
    }
    close $fh;
    return @pairs;
}

# The channel `add` registers and provisions: the one asked for, else the one the
# entry already holds, else edge (the tarball deploy's default; the generic CLI's
# is unchanged and is not this tool's concern).
sub registry_channel {
    my ( $path, $asked ) = @_;
    return $asked if length( $asked // '' );
    my ($held) = grep { $_->[0] eq 'channel' && length $_->[1] } read_kv_pairs($path);
    return $held ? $held->[1] : 'edge';
}

# The registry entry `add` writes, as pairs. docroot, cgibin and owner are what add
# computed; channel and policy are the ones asked for, else the entry's own, else edge
# and manual. Every other key already in the entry (pool=) is kept, after the five.
sub registry_pairs {
    my (%a)     = @_;
    my @held    = read_kv_pairs( $a{path} );
    my %held    = map { $_->[0] => $_->[1] } @held;
    my $channel = registry_channel( $a{path}, $a{channel} );
    my $policy  = length( $a{policy} // '' ) ? $a{policy}
        : length( $held{policy} // '' ) ? $held{policy}
        :                                 'manual';
    my @pairs = (
        [ docroot => $a{docroot} ],
        [ cgibin  => $a{cgibin} ],
        [ owner   => $a{owner} ],
        [ channel => $channel ],
        [ policy  => $policy ],
    );
    my %five = map { $_ => 1 } qw(docroot cgibin owner channel policy);
    push @pairs, grep { !$five{ $_->[0] } } @held;
    return \@pairs;
}

# The release the marker records: the payload's VERSION, beside the CLI (a source
# tree), under ../share/lazysite (the deb's /usr/bin) or at /usr/share/lazysite.
sub payload_version {
    my $bin = dirname( abs_path($0) // $0 );
    for my $f ( "$bin/../VERSION", "$bin/../share/lazysite/VERSION", '/usr/share/lazysite/VERSION' ) {
        next unless -f $f;
        open my $fh, '<', $f or next;
        my $v = <$fh>;
        close $fh;
        next unless defined $v;
        $v =~ s/\s+$//;
        return $v if length $v;
    }
    return '';
}

# The install-origin marker: origin=deb and the version, written when the file is
# absent and never over an existing one (from either flow). A failure to write it
# is said and does not fail the verb.
sub write_install_origin {
    return 0 if -e $ORIGIN_FILE;
    my $dir = dirname($ORIGIN_FILE);
    if ( !-d $dir ) {

    # n958: as the script (`mkdir -p ... || return 0`), a directory that cannot be made is
    # no failure and no noise; make_path would die.
        require File::Path;
        File::Path::make_path( $dir, { error => \my $err } );
        return 0 if $err && @$err;
    }
    my $ver = payload_version();
    my $tmp = "$ORIGIN_FILE.tmp.$$";
    if ( open my $fh, '>', $tmp ) {
        print {$fh} "origin=deb\n";
        print {$fh} "version=$ver\n" if length $ver;
        close $fh;
        chmod 0644, $tmp;
        if ( !-e $ORIGIN_FILE && rename $tmp, $ORIGIN_FILE ) {
            print "==> install origin: $ORIGIN_FILE (deb)\n";
            return 1;
        }
        unlink $tmp;
        return 0;
    }
    print {*STDERR} "lazysite-hestia-domain: could not write $ORIGIN_FILE: $!\n";
    return 0;
}

# Atomic-ish key=value file write (tmp + rename), shared by the registry
# entry and the pool config. $header is prepended verbatim ('' for none).
sub write_kv_file {
    my ( $path, $pairs, $header ) = @_;
    my $dir = dirname($path);
    fail("$dir does not exist (is lazysite-common installed?)") unless -d $dir;
    my $tmp = "$path.tmp.$$";
    open my $fh, '>', $tmp or fail("write $tmp: $!");
    print {$fh} $header if length $header;

    # SM791: A VALUE MAY NOT SPLIT THE LINE. This writes the root-owned
    # EnvironmentFile that lazysited@.service consumes, and it is shared with
    # the registry and pool writers - so the guard belongs here rather than in
    # each caller, where the next caller may not have the domain alphabet
    # protecting it. A value carrying a newline AND an '=' would let systemd
    # honour a setting nobody wrote.
    for my $p (@$pairs) {
        fail("refusing to write $path: the value for '$p->[0]' contains a line break")
            if defined $p->[1] && $p->[1] =~ /[\r\n]/;
    }
    print {$fh} "$_->[0]=$_->[1]\n" for @$pairs;
    close $fh or fail("close $tmp: $!");
    rename $tmp, $path or do {
        unlink $tmp;
        fail("rename $tmp -> $path: $!");
    };
    return;
}

# Enable + start a templated unit (lazysite@ for the pool, lazysited@ for the
# runtime) for the domain. On a systemd-less host (containers, test rigs)
# print the command instead of failing the whole onboarding.
sub enable_unit {
    my ( $unit, $domain, $done_msg ) = @_;
    my $systemctl = first_existing( '/usr/bin/systemctl', '/bin/systemctl' );
    if ( !defined $systemctl ) {
        print "==> systemctl not found - enable the unit yourself:\n"
            . "    systemctl enable --now $unit\@$domain\n";
        return;
    }
    run_or_fail( $systemctl, 'enable', '--now', "$unit\@$domain" );
    print "==> $done_msg\n";
    return;
}

sub first_existing {
    my (@paths) = @_;
    for my $p (@paths) {
        return $p if -x $p;
    }
    return undef;
}

# SM1196: is Hestia's copy of template NAME in DIR missing, stale or current?
# Hestia renders a vhost from ITS copy, which is put there once by hand, so an
# upgrade that refreshes /usr/share/lazysite-hestia/templates leaves it old and
# every rebuild re-renders the old template (edge, 2026-10-19: no X-Forwarded-For
# in the installed lazysite-proxy, so the vhost passed the client's through).
# 'stale' = either file of the pair differs from this release's copy; with no
# release copy to compare, an installed .tpl is called current (the old test).
sub template_state {
    my ( $dir, $name ) = @_;
    return 'missing' unless -f "$dir/$name.tpl";
    for my $ext (qw(tpl stpl)) {
        my $shipped = "$TPL_SRC_DIR/$name.$ext";
        next unless -f $shipped;
        return 'stale' unless -f "$dir/$name.$ext" && File::Compare::compare( $shipped, "$dir/$name.$ext" ) == 0;
    }
    return 'current';
}

# Point the operator at the shipped template copies if Hestia does not have
# them yet (the one-off host step from README.Debian), or has an OLD copy of
# them (SM1196). Advisory only.
# SM1236: the CLI as this host runs it, for a hint. LAZYSITE_CLI is set by the
# CLI and the Hestia updater; otherwise `lazysite` when it is on PATH, otherwise
# the CLI beside this tool by path (the tarball puts no `lazysite` on PATH).
sub cli_spelling {
    return $ENV{LAZYSITE_CLI} if length( $ENV{LAZYSITE_CLI} // '' );
    for my $d ( split /:/, $ENV{PATH} // '' ) {
        return 'lazysite' if length $d && -x join( '/', $d, 'lazysite' );
    }
    require Cwd;
    require File::Basename;
    my $cli = File::Basename::dirname( Cwd::abs_path($0) // $0 ) . '/lazysite-cli.pl';
    return -f $cli ? "perl $cli" : 'lazysite';
}

sub template_hint {
    my ($tpl) = @_;
    my $hestia_tpl = "$TPL_BASE/apache2/php-fpm";
    return unless -d $hestia_tpl;    # no Hestia here (tests) - stay quiet
    my $state = template_state( $hestia_tpl, $tpl );
    return if $state eq 'current';
    if ( $state eq 'stale' ) {
        print "NOTE: $tpl in $hestia_tpl is STALE: it differs from this release's copy,\n"
            . "      so Hestia renders a vhost that is not this release's on every rebuild.\n"
            . "      This release's copy answers 404 for /lazysite/ (SM1685); a copy that\n"
            . "      differs, older or edited by hand, may answer 403 there. One command\n"
            . "      replaces it (the old copy is kept as NAME.EXT.bak-TIMESTAMP) and\n"
            . "      rebuilds every domain on it:\n"
            . "    lazysite-hestia-domain rollout --rebuild\n"
            . "      or by hand, refresh it, then rebuild every domain on it:\n"
            . "    cp /usr/share/lazysite-hestia/templates/$tpl.* $hestia_tpl/\n"
            . "    v-rebuild-web-domain USER DOMAIN\n"
            # SM1236: a rebuild resets the docroot permissions (SM270).
            . '    ' . cli_spelling() . " repair --domain DOMAIN\n";
        return;
    }
    print "NOTE: $tpl is not installed in $hestia_tpl yet; copy it first:\n"
        . "    cp /usr/share/lazysite-hestia/templates/$tpl.* $hestia_tpl/\n";
    return;
}

# The same hint for the nginx proxy layer (SM283), which lives in a DIFFERENT
# Hestia template directory - copying the web templates does not put it there.
sub proxy_template_hint {
    my $hestia_tpl = "$TPL_BASE/nginx";
    return unless -d $hestia_tpl;    # no Hestia here (tests) - stay quiet
    my $state = template_state( $hestia_tpl, 'lazysite-proxy' );
    return if $state eq 'current';
    if ( $state eq 'stale' ) {
        print "NOTE: lazysite-proxy in $hestia_tpl is STALE: it differs from this\n"
            . "      release's copy (an old one passes a visitor's X-Forwarded-For\n"
            . "      through, SM929). This release's copy answers 404 for /lazysite/\n"
            . "      (SM1685); a copy that differs, older or edited by hand, may answer\n"
            . "      403 there. One command replaces it (the old copy is kept as\n"
            . "      NAME.EXT.bak-TIMESTAMP) and rebuilds every domain on it:\n"
            . "    lazysite-hestia-domain rollout --rebuild\n"
            . "      or by hand, refresh it, then rebuild every domain on it:\n"
            . "    cp /usr/share/lazysite-hestia/templates/lazysite-proxy.* $hestia_tpl/\n"
            . "    v-rebuild-web-domain USER DOMAIN\n"
            . '    ' . cli_spelling() . " repair --domain DOMAIN\n";
        return;
    }
    print "NOTE: lazysite-proxy is not installed in $hestia_tpl yet; copy it\n"
        . "      first, or the front end serves gated static files directly:\n"
        . "    cp /usr/share/lazysite-hestia/templates/lazysite-proxy.* $hestia_tpl/\n";
    return;
}

# ---------- remove ----------

sub cmd_remove {
    Getopt::Long::GetOptions() or usage(2);
    my ($domain) = @ARGV;
    check_domain($domain);
    require_root('remove');

    my $did = 0;
    for my $u (
        [ 'lazysite',  pool_conf_path($domain),   'pool' ],
        [ 'lazysited', daemon_conf_path($domain), 'daemon' ],
        )
    {
        my ( $unit, $conf, $what ) = @$u;
        next unless -f $conf;

        # Best-effort stop: the unit may never have been enabled, or the
        # host may not run systemd - the config removal below is what
        # permanently retires it (ConditionPathExists in both units).
        my $systemctl = first_existing( '/usr/bin/systemctl', '/bin/systemctl' );
        if ( defined $systemctl ) {
            # SM757: the runtime's timer first, or it would start the service
            # again five minutes after this stopped it.
            system( $systemctl, 'disable', '--now', "$unit\@$domain.timer" ) == 0
                or print "==> ($what timer was not enabled)\n"
                if $unit eq 'lazysited';
            system( $systemctl, 'disable', '--now', "$unit\@$domain" ) == 0
                or print "==> ($what unit was not running/enabled)\n";
        }
        unlink $conf or fail("unlink $conf: $!");
        print "==> $what config removed: $conf\n";
        $did++;
    }
    my $entry = "$REGISTRY_DIR/$domain";
    my %held  = map { $_->[0] => $_->[1] } read_kv_pairs($entry);
    if ( !$did && !-f $entry ) {
        fail( "nothing registered for '$domain' (no $entry, no pool or "
                . 'daemon config) - nothing removed' );
    }

    # n970: the domain goes back to the Hestia templates it had before
    # the first deploy, from what the entry recorded; read before the
    # entry goes. A failed command is said, with the command to run by
    # hand, and the rest of the removal goes on.
    remove_put_back_templates( $domain, \%held );

    if ( -f $entry ) {
        unlink $entry or fail("unlink $entry: $!");
        print "==> deregistered: $entry\n";
        $did++;
    }

# n975: the record that lazysite was taken off this domain, so that a later deploy knows the
# missing entry is this removal and not a site deployed before the registry existed.
    remove_write_record( $domain, \%held );

    # The docroot is deliberately untouched: removal takes the domain off
    # lazysite's fleet tooling, it does not destroy the sysop's site.
    print "\nSite files under the docroot were NOT touched.\n";
    return 0;
}

# n975: /var/lib/lazysite/removed/DOMAIN: removed=<UTC time>, prior_template=, prior_proxy= (as put
# back) and owner=. A record that cannot be written is said, and the removal is done all the same.
sub remove_write_record {
    my ( $domain, $held ) = @_;
    my @t = gmtime;
    my @pairs = ( [ removed => sprintf( '%04d-%02d-%02dT%02d:%02d:%02dZ', $t[5] + 1900, $t[4] + 1, $t[3], $t[2], $t[1], $t[0] ) ] );
    for my $k (qw(prior_template prior_proxy owner)) {
        push @pairs, [ $k => $held->{$k} ] if length( $held->{$k} // '' );
    }
    my $path = "$REMOVED_DIR/$domain";
    require File::Path;
    eval { File::Path::make_path($REMOVED_DIR); 1 };
    my $tmp = "$path.tmp.$$";
    my $ok  = 0;
    if ( -d $REMOVED_DIR && open my $fh, '>', $tmp ) {
        print {$fh} "$_->[0]=$_->[1]\n" for grep { $_->[1] !~ /[\r\n]/ } @pairs;
        $ok = close($fh) && chmod( 0644, $tmp ) && rename( $tmp, $path );
        unlink $tmp unless $ok;
    }
    print "==> removal record: $path\n" if $ok;
    print "==> removal record could NOT be written ($path); a later deploy will not know lazysite was removed\n" unless $ok;
    return $ok ? 1 : 0;
}

# n970: put back the web template (and the nginx proxy template) the domain had before the first
# deploy switched it, through Hestia's own commands:
#   v-change-web-domain-tpl       USER DOMAIN TEMPLATE yes
#   v-change-web-domain-proxy-tpl USER DOMAIN TEMPLATE
# (the two the deploy uses to switch it). With no template recorded (a site deployed before this
# was kept, or one that was already on a lazysite template at its first deploy) nothing is changed
# and the command is named, with Hestia's `default` as the usual choice.
sub remove_put_back_templates {
    my ( $domain, $held ) = @_;
    my $hestia = length( $ENV{LAZYSITE_HESTIA} // '' ) ? $ENV{LAZYSITE_HESTIA} : '/usr/local/hestia';
    my $user  = $held->{owner}          // '';
    my $web   = $held->{prior_template} // '';
    my $proxy = $held->{prior_proxy}    // '';
    my $who   = length $user ? $user : 'USER';
    if ( !length $web && !length $proxy ) {
        print "==> web template: none recorded for $domain, so none was changed (it was deployed before\n"
            . "    the template was kept, or it was already on a lazysite template). To take the domain off\n"
            . "    lazysite completely, switch it in Hestia (default is the usual choice):\n"
            . "    $hestia/bin/v-change-web-domain-tpl $who $domain default yes\n";
        return 0;
    }
    if ( !length $user ) {
        print "==> web template: the entry has no owner=, so Hestia cannot be asked. Run, with the domain's user:\n";
        print "    $hestia/bin/v-change-web-domain-tpl USER $domain $web yes\n" if length $web;
        print "    $hestia/bin/v-change-web-domain-proxy-tpl USER $domain $proxy\n" if length $proxy;
        return 0;
    }
    my @steps;
    push @steps, [ 'web template', "$hestia/bin/v-change-web-domain-tpl", $web, 'yes' ] if length $web;
    push @steps, [ 'proxy template', "$hestia/bin/v-change-web-domain-proxy-tpl", $proxy ] if length $proxy;
    my $failed = 0;
    for my $s (@steps) {
        my ( $what, $cmd, $tpl, @extra ) = @$s;
        my @cmd = ( $cmd, $user, $domain, $tpl, @extra );
        if ( sh_status(@cmd) == 0 ) {
            print "==> $what: set back to '$tpl' ($cmd $user $domain $tpl" . ( @extra ? " @extra" : '' ) . ")\n";
        }
        else {
            $failed++;
            print "==> $what: could NOT be set back to '$tpl'; the removal goes on. Run by hand:\n"
                . "    $cmd $user $domain $tpl" . ( @extra ? " @extra" : '' ) . "\n";
        }
    }
    return $failed ? 1 : 0;
}

# ---------- list ----------

sub cmd_list {
    # Delegate to the CLI's fleet listing - one source of truth for the
    # registry format. No root needed.
    my $rc = system( $^X, cli_path(), 'sites' );
    exit 127 if $rc == -1;
    return $rc >> 8;
}

# ---------- takeover (SM1540 step 4) ----------
#
# The postinst's half of a tarball host becoming a deb host, and the half that cannot
# interrupt serving: no stop, start or restart of any pool or runtime, ever. The tarball
# flow put four files on the host, copied verbatim from its release: the three systemd units
# (lazysite@.service, lazysited@.service, lazysited@.timer) in /etc/systemd/system, which
# override the deb's, and the pool launcher in /usr/local/lib/lazysite/tools. Each is taken
# over only when its sha256 is on the list of copies a release shipped
# (installers/hestia/tarball-shipped.sha256, made by tools/gen-tarball-shipped.pl): it is
# kept under /var/lib/lazysite/adopted with a manifest line saying where it came from, and
# then the unit is removed or the launcher replaced by a link to the deb's. A file that
# matches no shipped copy is the operator's: it stays and is named. The pools and runtimes
# that are running carry on with the code they loaded; the next `rollout` restarts each and
# proves it. The restore is the package's postrm (debian/lazysite-hestia.postrm), in POSIX
# shell, because postrm runs after this tool is gone.
#
# The manifest, ADOPTED/manifest, has one line per kept file: KIND|NAME|PATH|SHA256|LINK.
# KIND is unit, launcher (LINK is where the launcher's path now points) or marker (the
# install-origin file as it was; SHA256 is `-` when there was none).

# The sha256 of a file, or undef when it cannot be read.
sub takeover_sha {
    my ($path) = @_;
    require Digest::SHA;
    open my $fh, '<', $path or return;
    binmode $fh;
    my $sum = Digest::SHA->new(256)->addfile($fh)->hexdigest;
    close $fh;
    return $sum;
}

# name => { sha256 => 1 } from the list of shipped copies; undef when it cannot be read.
sub takeover_shipped {
    open my $fh, '<', $SHIPPED_FILE or return;
    my %shipped;
    while ( my $line = <$fh> ) {
        next if $line =~ /^\s*(?:#|$)/;
        my ( $sha, $name ) = split ' ', $line;
        next unless defined $name && $sha =~ /^[0-9a-f]{64}$/;
        $shipped{$name}{$sha} = 1;
    }
    close $fh;
    return \%shipped;
}

# What the tarball flow left: the launcher (unless it already links to the deb's) and each
# unit that names /usr/local/lib/lazysite or is a copy a release shipped. Each is a hash of
# what (unit or launcher), name and path. A unit of ours in /etc/systemd/system that is neither (an edited runtime
# unit names no path of the tarball's) does not make the host a tarball host, but on one it
# overrides the package's unit all the same, so it is found as well, to be named.
sub takeover_find {
    my ($shipped) = @_;
    my @found;
    my $launcher = "$TARBALL_LAUNCHER_DIR/lazysite-pool.pl";
    if ( -l $launcher ) {
        push @found, { what => 'launcher', name => 'lazysite-pool.pl', path => $launcher }
            if readlink($launcher) ne $DEB_LAUNCHER;
    }
    elsif ( -e $launcher ) {
        push @found, { what => 'launcher', name => 'lazysite-pool.pl', path => $launcher };
    }
    my @others;
    for my $name (qw(lazysite@.service lazysited@.service lazysited@.timer)) {
        my $path = "$TARBALL_UNIT_DIR/$name";
        next if -l $path || !-f $path;
        my $sha           = takeover_sha($path);
        my $names_tarball = 0;
        if ( open my $fh, '<', $path ) {
            while ( my $line = <$fh> ) {
                if ( index( $line, '/usr/local/lib/lazysite' ) >= 0 ) { $names_tarball = 1; last }
            }
            close $fh;
        }
        my $it = { what => 'unit', name => $name, path => $path };
        my $is_tarballs = $names_tarball || ( defined $sha && $shipped && $shipped->{$name}{$sha} );
        push @{ $is_tarballs ? \@found : \@others }, $it;
    }
    push @found, @others if @found;
    return @found;
}

# The manifest's lines, without the newline.
sub takeover_manifest_read {
    open my $fh, '<', "$ADOPTED_DIR/manifest" or return ();
    my @lines = grep { length && !/^#/ } map { s/\n\z//r } <$fh>;
    close $fh;
    return @lines;
}

# Replace the manifest's line for KIND and NAME with this one (or add it), atomically.
sub takeover_manifest_set {
    my ( $kind, $name, $path, $sha, $link ) = @_;
    my @lines = grep { ( split /\|/, $_, 3 )[0] ne $kind || ( split /\|/, $_, 3 )[1] ne $name } takeover_manifest_read();
    push @lines, join '|', $kind, $name, $path, $sha, $link // '';
    my $tmp = "$ADOPTED_DIR/manifest.tmp.$$";
    open my $fh, '>', $tmp or return 0;
    print {$fh} "# KIND|NAME|PATH|SHA256|LINK - what lazysite-hestia-domain takeover kept (SM1540)\n";
    print {$fh} "$_\n" for @lines;
    close $fh or return 0;
    return rename $tmp, "$ADOPTED_DIR/manifest";
}

# Keep a copy of PATH under ADOPTED/NAME, with its mode and time, and prove it by checksum.
sub takeover_keep {
    my ( $path, $name, $sha ) = @_;
    my $kept = "$ADOPTED_DIR/$name";
    my $tmp  = "$kept.tmp.$$";
    File::Copy::copy( $path, $tmp ) or return "cannot copy $path to $tmp: $!";
    my @st = stat $path;
    chmod $st[2] & 07777, $tmp;
    utime $st[8], $st[9], $tmp;
    if ( ( takeover_sha($tmp) // '' ) ne $sha ) {
        unlink $tmp;
        return "the copy of $path did not match it";
    }
    rename $tmp, $kept or do { unlink $tmp; return "cannot keep $kept: $!" };
    return '';
}

# Take one found file over. Returns ( took, line ): took is 1 when the unit was removed or the
# launcher linked, and the line says what was done or why it was left.
sub takeover_one {
    my ( $it, $shipped ) = @_;
    my ( $kind, $name, $path ) = @$it{qw(what name path)};
    if ( $path =~ /[|\n]/ ) {
        return ( 0, "$path has a '|' or a newline in its name: left in place" );
    }
    if ( $kind eq 'launcher' && -l $path ) {
        return ( 0, "$path is a link to " . readlink($path) . ": left in place" );
    }
    if ( !$shipped ) {
        return ( 0, "$path: the list of shipped copies ($SHIPPED_FILE) cannot be read: left in place" );
    }
    my $sha = takeover_sha($path);
    if ( !defined $sha ) {
        return ( 0, "$path cannot be read: left in place" );
    }
    if ( !$shipped->{$name}{$sha} ) {
        return ( 0, "$path matches no copy a release shipped (edited): left in place" );
    }
    if ( $kind eq 'launcher' && !-f $DEB_LAUNCHER ) {
        return ( 0, "$path left in place: the package's launcher is not at $DEB_LAUNCHER" );
    }
    require File::Path;
    File::Path::make_path( $ADOPTED_DIR, { mode => 0755, error => \my $err } );
    return ( 0, "$path left in place: cannot make $ADOPTED_DIR" ) if $err && @$err;
    my $bad = takeover_keep( $path, $name, $sha );
    return ( 0, "$path left in place: $bad" ) if length $bad;
    takeover_manifest_set( $kind, $name, $path, $sha, $kind eq 'launcher' ? $DEB_LAUNCHER : '' )
        or return ( 0, "$path left in place: cannot write $ADOPTED_DIR/manifest" );
    if ( $kind eq 'unit' ) {
        unlink $path or return ( 0, "$path kept in $ADOPTED_DIR but not removed: $!" );
        return ( 1, "$path was a release's copy: kept as $ADOPTED_DIR/$name and removed" );
    }
    my $tmp = "$path.tmp.$$";
    unlink $tmp;
    if ( !symlink( $DEB_LAUNCHER, $tmp ) || !rename( $tmp, $path ) ) {
        my $why = $!;
        unlink $tmp;
        return ( 0, "$path kept in $ADOPTED_DIR but not replaced: $why" );
    }
    return ( 1, "$path was a release's copy: kept as $ADOPTED_DIR/$name and replaced by a link to $DEB_LAUNCHER" );
}

# The install-origin marker of an adopted host: the deb, its version, where the host came from
# and what was found.
#
# n968: version= is the installed version (origin_follow_version keeps it so on every configure);
# adopted-version= is the version the host had when the deb took it over, written here and never
# changed after. `unknown` when the host's own marker did not say.
sub takeover_marker_body {
    my ( $adopted, @paths ) = @_;
    my $ver  = payload_version();
    my $body = "origin=deb\n";
    $body .= "version=$ver\n" if length $ver;
    $body .= "adopted-from=tarball\n";
    $body .= "adopted-version=" . ( length( $adopted // '' ) ? $adopted : 'unknown' ) . "\n";
    $body .= "found=$_\n" for sort @paths;
    return $body;
}

# n968: the version at takeover, from the marker the host had. Ours already says (adopted-version=),
# an older one of ours (no adopted-version=) says it in version= as the takeover wrote it, and the
# tarball's own marker says it in version=. Empty when none does.
sub takeover_adopted_version {
    my ($had) = @_;
    return $1 if $had =~ /^adopted-version=(.+)$/m;
    return $1 if $had =~ /^version=(.+)$/m;
    return '';
}

# n968: the marker's version= follows the installed version on every configure, every other line
# kept as it is; a marker of ours written before adopted-version= existed gains it first, from the
# version= it finds. Only a marker the deb owns (origin=deb) is touched. Returns the old and new
# version when version= changed, a true value when only adopted-version= was added, else 0.
sub origin_follow_version {
    open my $in, '<', $ORIGIN_FILE or return 0;
    my $had = do { local $/; <$in> };
    close $in;
    return 0 unless defined $had && $had =~ /^origin=deb$/m;
    my $ver   = payload_version();
    my $body  = $had;
    my ($old) = $body =~ /^version=(.*)$/m;
    my $added = 0;
    if ( $body =~ /^adopted-from=tarball$/m && $body !~ /^adopted-version=/m ) {
        my $av = length( $old // '' ) ? $old : 'unknown';
        $body =~ s/^(adopted-from=tarball\n)/${1}adopted-version=$av\n/m;
        $added = 1;
    }
    if ( length $ver ) {
        if   ( defined $old ) { $body =~ s/^version=.*$/version=$ver/m }
        else                  { $body =~ s/^(origin=deb\n)/${1}version=$ver\n/ }
    }
    return 0 if $body eq $had;
    my $tmp = "$ORIGIN_FILE.tmp.$$";
    if ( open my $fh, '>', $tmp ) {
        print {$fh} $body;
        close $fh;
        chmod 0644, $tmp;
        if ( rename $tmp, $ORIGIN_FILE ) {
            return [ $old // '', $ver ] if length $ver && ( $old // '' ) ne $ver;
            return $added;
        }
        unlink $tmp;
    }
    print {*STDERR} "lazysite-hestia-domain: could not write $ORIGIN_FILE: $!\n";
    return 0;
}

sub origin_follow_line {
    my ($r) = @_;
    return () unless $r;
    return ( "==> install origin: $ORIGIN_FILE: version " . ( length $r->[0] ? $r->[0] : '(none)' ) . " -> $r->[1]" ) if ref $r;
    return ("==> install origin: $ORIGIN_FILE: adopted-version recorded");
}

# The one place the marker is rewritten over an existing one. The marker it replaces is kept
# in ADOPTED (once) so the restore can put it back.
sub takeover_write_marker {
    my ($body) = @_;
    my $dir = dirname($ORIGIN_FILE);
    if ( !-d $dir ) {
        require File::Path;
        File::Path::make_path( $dir, { error => \my $err } );
        return 0 if $err && @$err;
    }
    if ( !grep { ( split /\|/, $_, 3 )[0] eq 'marker' } takeover_manifest_read() ) {
        require File::Path;
        File::Path::make_path( $ADOPTED_DIR, { mode => 0755 } );
        if ( -f $ORIGIN_FILE ) {

            # A marker that already says it was adopted is ours, not the host's own.
            my $own = 0;
            if ( open my $fh, '<', $ORIGIN_FILE ) { $own = grep { /^adopted-from=/ } <$fh>; close $fh }
            my $sha = takeover_sha($ORIGIN_FILE) // '-';
            if ( !$own && !takeover_keep( $ORIGIN_FILE, 'install-origin', $sha ) ) {
                takeover_manifest_set( 'marker', 'install-origin', $ORIGIN_FILE, $sha, '' );
            }
        }
        else {
            takeover_manifest_set( 'marker', 'install-origin', $ORIGIN_FILE, '-', '' );
        }
    }
    my $tmp = "$ORIGIN_FILE.tmp.$$";
    if ( open my $fh, '>', $tmp ) {
        print {$fh} $body;
        close $fh;
        chmod 0644, $tmp;
        return 1 if rename $tmp, $ORIGIN_FILE;
        unlink $tmp;
    }
    print {*STDERR} "lazysite-hestia-domain: could not write $ORIGIN_FILE: $!\n";
    return 0;
}

# The verb. With no tarball install (or nothing of it left) it is the step 1 writer, which never
# writes over a marker that is there; otherwise it takes over what it can and says what it did,
# and says nothing when a second run changes nothing.
sub cmd_takeover {
    Getopt::Long::GetOptions() or usage(2);
    usage(2) if @ARGV;
    require_root('takeover');

    my $shipped = takeover_shipped();
    my @found   = takeover_find($shipped);
    if ( !@found ) {
        write_install_origin();
        print "$_\n" for origin_follow_line( origin_follow_version() );
        return 0;
    }

    my ( @lines, $changed, $units_removed );
    for my $it (@found) {
        my ( $took, $line ) = takeover_one( $it, $shipped );
        push @lines, "==> takeover: $line";
        next unless $took;
        $changed++;
        $units_removed++ if $it->{what} eq 'unit';
    }

    my $had = '';
    if ( open my $fh, '<', $ORIGIN_FILE ) { local $/; $had = <$fh>; close $fh }
    my $body = takeover_marker_body( takeover_adopted_version($had), map { $_->{path} } @found );
    my %was = map { $_ => 1 } grep { /^found=/ } split /\n/, $had;
    my %now = map { $_ => 1 } grep { /^found=/ } split /\n/, $body;
    my $settled = $had =~ /^adopted-from=tarball$/m && join( "\n", sort keys %was ) eq join( "\n", sort keys %now );
    my $wrote = 0;
    if ( !$settled || $changed ) {
        $wrote = takeover_write_marker($body);
        push @lines, "==> takeover: install origin: $ORIGIN_FILE (deb, adopted from the tarball flow)" if $wrote;
    }
    my @followed = origin_follow_line( origin_follow_version() );
    push @lines, @followed;
    $wrote ||= @followed;

    if ($units_removed) {
        my $run = length( $ENV{LAZYSITE_SYSTEMD_RUN_DIR} // '' ) ? $ENV{LAZYSITE_SYSTEMD_RUN_DIR} : '/run/systemd/system';
        if ( _command_v('systemctl') && -d $run ) {
            if ( system( 'systemctl', 'daemon-reload' ) == 0 ) {
                push @lines, '==> takeover: systemctl daemon-reload';
            }
            else {
                push @lines, '==> takeover: systemctl daemon-reload failed; run it by hand';
            }
        }
        else {
            push @lines, '==> takeover: no systemd here; daemon-reload not run';
        }
    }
    if ($changed) {
        push @lines, '==> takeover: nothing was stopped or restarted: the pools and runtimes move to the package\'s '
            . 'launcher and units at the next `lazysite-hestia-domain rollout`';
    }

    # A second configure (an upgrade) that changes nothing says nothing: the files an
    # operator edited are named when they are first found, not on every upgrade.
    print "$_\n" for ( $changed || $wrote ) ? @lines : ();
    return 0;
}

# ---------- deploy (SM1540 step 2, ruling 358) ----------
#
# A port of installers/hestia/lazysite-hestia-deploy.sh, function by function: each sub has
# the shell function's name and a comment naming the function and its line, takes the same
# inputs (the globals below are the script's variables, with the script's names), makes the
# same decisions and prints the same lines, in the same order. Behaviour differs only where
# the deb differs from the tarball (the release is /usr/share/lazysite and the templates
# /usr/share/lazysite-hestia/templates; the deb package ships the launcher and the units) and
# where a ruling says so (F1, ruling 356); each such difference is stated in the sub and held
# by t/tools/87x, which runs the shell function and this sub against one fixture
# (t/lib/DeployParity.pm).
#
# A shell function that answers on stdout (lazysite_dir, domain_web_tpl ...) is a sub that
# returns the value; one that returns a status is a sub that returns true for 0.

our ( $U, $DOMAIN, $DOM, $DOC, $CGI, $LZ, $STAGE, $STAGE_ARG, $HESTIA, $CHANNEL, $SYSOP, $POOL_REQ, $LZS_CLI );
our ( $DEPLOY_PROG, $DEPLOY_USAGE );

# The pool's globals (the script's POOL_WHY and the rest): why it could not be switched on, whether
# the deploy manages it, what the probes said, whether the unit changed, whether it failed
# (ruling 356) and the unit's journal then.
our ( $POOL_WHY, $POOL_HANDLED, $PROBE_WHY, $ROUTE_WHY, $POOL_UNIT_CHANGED, $POOL_FAILED, $POOL_JOURNAL );

# The template refresh's state (the updater's TPL_NEW, TPL_STAMP, TPL_FAILURES, TPL_CHANGED): whether
# to install a template Hestia lacks, the stamp the backups carry (empty: now), the refreshes that did
# not take, and the template names that were replaced. The deploy sets TPL_NEW itself; `rollout`
# sets it from --templates. (No initialisers: the verb is dispatched before they would run.)
our ( $TPL_NEW, $TPL_STAMP, $TPL_FAILURES, @TPL_CHANGED );

# BEGIN, because the verb is dispatched above, before the statements below this one run when the
# file is the program (a test that loads it with `do` runs them all).
BEGIN {
    $DEPLOY_PROG = 'lazysite-hestia-domain deploy';
    $DEPLOY_USAGE = "usage: $DEPLOY_PROG USER DOMAIN [--sysop NAME] [--channel edge|beta|stable|certified] [--pool on|off]";
    $POOL_WHY     = '';
    $POOL_HANDLED = 0;
    $POOL_FAILED  = 0;
    $POOL_JOURNAL = '';
}

# port of lazysite-hestia-deploy.sh lazysite_dir (line 74), and of lazysite-hestia-update-all.sh
# lazysite_dir (line 238), which states the same rule (t/lint/37 holds the copies to it)
# SM850: where a site's engine tree is - <docroot>-lazysite once it has been moved out of the
# document root (SM293), <docroot>/lazysite before. Returns the path.
sub lazysite_dir {
    my ($d) = @_;
    $d =~ s{/+\z}{};
    return -d "$d-lazysite" ? "$d-lazysite" : "$d/lazysite";
}

# The status a shell would see for a command: its exit code, 127 when it cannot be run, 128+N
# when a signal ended it. Output is flushed first so the lines keep the script's order.
sub sh_status {
    my (@cmd) = @_;
    local $| = 1;
    my $rc = system(@cmd);
    return 127                 if $rc == -1;
    return 128 + ( $rc & 127 ) if $rc & 127;
    return $rc >> 8;
}

# `cmd >/dev/null 2>&1`: the status of a command whose output is thrown away.
sub sh_status_quiet {
    my (@cmd) = @_;
    local $| = 1;
    open my $so, '>&', \*STDOUT    or return 127;
    open my $se, '>&', \*STDERR    or return 127;
    open STDOUT, '>',  '/dev/null' or return 127;
    open STDERR, '>&', \*STDOUT    or return 127;
    my $rc = sh_status(@cmd);
    open STDOUT, '>&', $so or return 127;
    open STDERR, '>&', $se or return 127;
    return $rc;
}

# port of lazysite-hestia-deploy.sh check_hestia_user (line 148)
# n808: USER is asked of Hestia, so a name Hestia does not hold is refused (exit 2) before
# the template, the install or the registry is touched.
sub check_hestia_user {
    return 1 if sh_status_quiet( "$HESTIA/bin/v-list-user", $U ) == 0;
    print {*STDERR} "$DEPLOY_PROG: '$U' is not a Hestia user ($HESTIA/bin/v-list-user refused it)\n";
    exit 2;
}

# port of lazysite-hestia-deploy.sh apply_proxy_template (line 155)
# lazysite-proxy is the nginx template that hands a protected section's static files back to
# Apache. Hestia has it only once the template is copied in. (The script names its copy
# command from the unpacked release; here the source is this release's template directory,
# $TPL_SRC_DIR, which on a deb host is /usr/share/lazysite-hestia/templates.)
sub apply_proxy_template {

# F1: the template goes into Hestia first, so that it is there to be applied (the deploy wants
# it installed, which the updater's rule only does when told to).
    if ( -d "$TPL_BASE/nginx" ) {
        local $TPL_NEW = 1;
        refresh_template( "$TPL_BASE/nginx", 'lazysite-proxy', qw(tpl stpl) );
    }
    if ( -f "$TPL_BASE/nginx/lazysite-proxy.tpl" ) {
        print "==> applying lazysite-proxy nginx template (first-time setup)\n";
        sh_status( "$HESTIA/bin/v-change-web-domain-proxy-tpl", $U, $DOMAIN, 'lazysite-proxy' ) == 0
            or print "  (could not apply lazysite-proxy - run: $HESTIA/bin/v-change-web-domain-proxy-tpl $U $DOMAIN lazysite-proxy)\n";
    }
    else {
        print "==> lazysite-proxy is not installed in Hestia, so the nginx front end keeps its stock proxy\n";
        print "    (static files in a protected section are then served before lazysite sees the request).\n";
        print "    Copy it in, then apply it:\n";
        print "      cp $TPL_SRC_DIR/lazysite-proxy.tpl $TPL_SRC_DIR/lazysite-proxy.stpl $TPL_BASE/nginx/\n";
        print "      $HESTIA/bin/v-change-web-domain-proxy-tpl $U $DOMAIN lazysite-proxy\n";
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh set_site_url (line 172)
# site_url: an absolute address, set through install.pl when the conf has none.
# `${REQUEST_SCHEME}://${SERVER_NAME}` (the seeded template) is not one: only a web request
# can expand it, so a claim link made here had no host.
sub set_site_url {
    my $conf = "$LZ/lazysite.conf";
    return 1 unless -f $conf;
    my $cur = '';
    if ( open my $fh, '<', $conf ) {
        while ( my $line = <$fh> ) {
            chomp $line;
            next unless $line =~ s/^site_url:\s*//;
            $cur = $line;
            last;
        }
        close $fh;
    }
    if ( index( $cur, '$' ) < 0 && $cur =~ m{\Ahttps?://} ) {
        print "==> site_url is already $cur - left as it is\n";
        return 1;
    }
    print "==> setting site_url to https://$DOMAIN\n";
    sh_status( 'sudo', '-u', $U, 'perl', "$STAGE/install.pl", '--site-url', "https://$DOMAIN", '--docroot', $DOC ) == 0
        or print "  (could not set site_url - run: sudo -u $U perl $STAGE/install.pl --site-url https://$DOMAIN --docroot $DOC)\n";
    return 1;
}

# port of lazysite-hestia-deploy.sh set_site_channel (line 187)
# --channel C is the site's update channel; `lazysite provision` sets the conf key only when
# it is given, and so does this.
sub set_site_channel {
    return 1 unless length( $CHANNEL // '' );
    print "==> update channel: $CHANNEL\n";
    sh_status( 'sudo', '-u', $U, 'perl', "$STAGE/install.pl", '--channel', $CHANNEL, '--docroot', $DOC ) == 0
        or print "  (could not set the channel - run: sudo -u $U perl $STAGE/install.pl --channel $CHANNEL --docroot $DOC)\n";
    return 1;
}

our ( $REGISTRY_PATH, $REGISTRY_NOTE );

# n970: the Hestia web template and nginx proxy template a domain had BEFORE the first deploy put it
# on lazysite's, kept in the registry entry as prior_template= and prior_proxy= so `remove` can put
# them back. $PRIOR_TPL and $PRIOR_PROXY hold what is to be (or already is) in the entry.
# (The shell script has the same pair: note_prior_templates in lazysite-hestia-deploy.sh.)

# The templates Hestia's own record (USER's web.conf, one DOMAIN='...' line per domain, keys
# TPL='...' and PROXY='...') holds for DOMAIN: ( web template, proxy template ), '' for what is
# not there. The proxy key is read as PROXY, which Hestia's own panel reads, and as PROXY_TPL, the
# spelling the lister reads; a value of yes or no is a switch, not a template name.
sub hestia_domain_templates {
    my ( $user, $domain ) = @_;
    my $wc = "$HESTIA/data/users/$user/web.conf";
    open my $fh, '<', $wc or return ( '', '' );
    while ( my $line = <$fh> ) {
        chomp $line;
        next unless index( $line, "DOMAIN='$domain' " ) == 0;
        close $fh;
        my $proxy = _list_field( $line, 'PROXY' );
        $proxy = _list_field( $line, 'PROXY_TPL' ) unless length $proxy && $proxy !~ /\A(?:yes|no)\z/;
        $proxy = '' if $proxy =~ /\A(?:yes|no)\z/;
        return ( _list_field( $line, 'TPL' ), $proxy );
    }
    close $fh;
    return ( '', '' );
}

# n970: before the first deploy switches the domain, keep the templates it had. A value already in
# the entry is never replaced; a domain already on a lazysite template has nothing to put back.
sub note_prior_templates {
    my $path = "$REGISTRY_DIR/$DOMAIN";
    my %held = map { $_->[0] => $_->[1] } read_kv_pairs($path);
    ( $PRIOR_TPL, $PRIOR_PROXY ) = ( $held{prior_template} // '', $held{prior_proxy} // '' );
    my ( $web, $proxy ) = hestia_domain_templates( $U, $DOMAIN );
    my @new;
    if ( !length $PRIOR_TPL && length $web && !grep { $web eq $_ } qw(lazysite lazysite-app lazysite-cgi lazysite-fcgi) ) {
        $PRIOR_TPL = $web;
        push @new, [ prior_template => $web ];
    }
    if ( !length $PRIOR_PROXY && length $proxy && $proxy ne 'lazysite-proxy' ) {
        $PRIOR_PROXY = $proxy;
        push @new, [ prior_proxy => $proxy ];
    }
    return 1 unless @new;
    print "==> recorded the templates the domain had, for remove to put back:" . join( '', map { " $_->[0]=$_->[1]" } @new ) . "\n";
    return 1 unless -e $path;    # write_registry makes the entry and carries them
    open my $in, '<', $path or return 1;
    local $/;
    my $body = <$in>;
    close $in;
    $body .= "\n" if length $body && $body !~ /\n\z/;
    $body .= "$_->[0]=$_->[1]\n" for @new;
    my $tmp = "$path.tmp.$$";
    open my $fh, '>', $tmp or return 1;
    print {$fh} $body;
    close $fh;
    chmod 0644, $tmp;
    rename $tmp, $path or unlink $tmp;
    return 1;
}

# port of lazysite-hestia-deploy.sh write_registry (line 198)
# The registry entry `lazysite provision` writes (registry_record in tools/lazysite-cli.pl:
# docroot, cgibin, owner, channel, policy, in that order). That verb refuses root and this
# runs as root, so the five lines are written here. An existing entry is never overwritten
# (`add` merges into one; the deploy leaves it). Sets $REGISTRY_PATH and $REGISTRY_NOTE.
sub write_registry {
    my $dir = $REGISTRY_DIR;
    $REGISTRY_PATH = "$dir/$DOMAIN";
    if ( -e $REGISTRY_PATH ) {
        $REGISTRY_NOTE = 'already present, left unchanged';
        return 1;
    }
    require File::Path;
    File::Path::make_path($dir);
    my $tmp = "$REGISTRY_PATH.tmp.$$";
    open my $fh, '>', $tmp or fail("write $tmp: $!");
    print {$fh} "docroot=$DOC\n";
    print {$fh} "cgibin=$CGI\n";
    print {$fh} "owner=$U\n";
    print {$fh} 'channel=' . ( length( $CHANNEL // '' ) ? $CHANNEL : 'edge' ) . "\n";
    print {$fh} "policy=manual\n";
    print {$fh} "prior_template=$PRIOR_TPL\n" if length( $PRIOR_TPL   // '' );
    print {$fh} "prior_proxy=$PRIOR_PROXY\n"  if length( $PRIOR_PROXY // '' );
    close $fh or fail("close $tmp: $!");
    chmod 0644, $tmp;
    rename $tmp, $REGISTRY_PATH unless -e $REGISTRY_PATH;    # mv -n
    unlink $tmp;
    $REGISTRY_NOTE = 'written';
    return 1;
}

# `out="$(cmd 2>&1)"`: a command's stdout and stderr together, trailing newlines dropped, and
# its status. Returns ( $out, $rc ). sh_capture_stdout is `out="$(cmd 2>/dev/null)"`. The command
# may be a code reference, run in a child whose return value is its status (the rollout runs the
# deploy so, where the script runs a script); with `_sh_capture( FILE, ... )` the errors go to
# FILE (`2>FILE`).
sub sh_capture        { return _sh_capture( 1, @_ ) }
sub sh_capture_stdout { return _sh_capture( 0, @_ ) }

sub _sh_capture {
    my ( $merge, @cmd ) = @_;
    local $| = 1;
    pipe( my $r, my $w ) or fail("pipe: $!");
    my $pid = fork;
    fail("fork: $!") unless defined $pid;
    if ( !$pid ) {
        close $r;
        open STDOUT, '>&', $w or exit 127;
        if    ( $merge eq '1' ) { open STDERR, '>&', $w          or exit 127 }
        elsif ( $merge eq '0' ) { open STDERR, '>',  '/dev/null' or exit 127 }
        else                    { open STDERR, '>',  $merge      or exit 127 }
        if ( ref $cmd[0] eq 'CODE' ) {
            my $rc = $cmd[0]->();
            STDOUT->flush;
            STDERR->flush;
            POSIX::_exit( ( $rc // 0 ) & 255 );
        }
        { no warnings 'exec'; exec @cmd; }
        exit 127;
    }
    close $w;
    my $out = do { local $/; <$r> };
    close $r;
    waitpid $pid, 0;
    my $rc = $? & 127 ? 128 + ( $? & 127 ) : $? >> 8;
    $out = '' unless defined $out;
    $out =~ s/\n+\z//;
    return ( $out, $rc );
}

our $CLAIM_URL;

# port of lazysite-hestia-deploy.sh run_setup_sysop (line 223)
# setup-sysop NAME as the site user, after the health check passed. Sets $CLAIM_URL to the
# full https://DOMAIN/claim?... link. On a site that already has accounts it does what
# setup-sysop does there and says so.
sub run_setup_sysop {
    $CLAIM_URL = '';
    if ( -s "$LZ/auth/users" ) {
        print "==> this site already has accounts. setup-sysop makes '$SYSOP' an operator here too\n";
        print "    and issues a new single-use link; if '$SYSOP' already exists, their password is\n";
        print "    cleared until they follow it.\n";
    }
    else {
        print "==> setup-sysop for '$SYSOP' (as $U)\n";
    }
    my ( $out, $rc ) = sh_capture( 'sudo', '-u', $U, 'perl', "$DOM/tools/lazysite-users.pl", '--docroot', $DOC, 'setup-sysop', '--user', $SYSOP );
    print "$out\n";
    if ( $rc != 0 ) {
        print {*STDERR} "ERROR: setup-sysop for '$SYSOP' failed (exit $rc). The site is deployed; run it by hand:\n";
        print {*STDERR} "  sudo -u $U perl $DOM/tools/lazysite-users.pl --docroot $DOC setup-sysop --user $SYSOP\n";
        return 0;
    }
    my ($path) = $out =~ m{(/claim\?\S*)};
    $CLAIM_URL = "https://$DOMAIN$path" if defined $path && length $path;
    return 1;
}

# port of lazysite-hestia-deploy.sh print_summary (line 250)
# One summary at the end: where the site is, how to get in, what was registered, and how to
# probe the front end.
sub print_summary {
    print "\n";
    print "==> $DOMAIN is deployed\n";
    print "    site:      https://$DOMAIN/\n";
    print "    manager:   https://$DOMAIN/manager/\n";
    if ($POOL_FAILED) {
        print "    pool:      FAIL - " . ( length( $POOL_WHY // '' ) ? $POOL_WHY : 'the pool could not be started' )
            . "; the site is serving on lazysite-app (plain CGI)\n";
    }
    if ( length( $SYSOP // '' ) && length( $CLAIM_URL // '' ) ) {
        print "    claim:     $CLAIM_URL\n";
        print "               (single-use link for '$SYSOP' to set their own password)\n";
        print "               it is a credential for 24 hours: do not paste it into a ticket or a log\n";
    }
    elsif ( length( $SYSOP // '' ) ) {
        print "    claim:     none - setup-sysop for '$SYSOP' did not finish (see above)\n";
    }
    else {
        print "    claim:     none - no sysop yet; rerun with:  $DEPLOY_PROG $U $DOMAIN"
            . ( length( $STAGE_ARG // '' ) ? " $STAGE_ARG" : '' ) . " --sysop NAME\n";
    }
    my $reg = "$REGISTRY_DIR/$DOMAIN";
    if ( length( $REGISTRY_NOTE // '' ) ) {
        print "    registry:  $reg ($REGISTRY_NOTE)\n";
    }
    elsif ( -e $reg ) {
        print "    registry:  $reg (present, unchanged: only a first-time deploy writes it)\n";
    }
    else {
        print "    registry:  none for this site (only a first-time deploy writes one)\n";
    }
    print "    probe:     curl -sI https://$DOMAIN/ | grep -i x-lazysite-front        # X-Lazysite-Front: hestia-proxy/acl\n";
    print "               grep -n X-Forwarded-For $TPL_BASE/nginx/lazysite-proxy.*tpl   # trusted_proxies: the front end must overwrite it\n";
    return 1;
}

# n881: THE FastCGI POOL (ruling 292: on by default for a lazysite-app site). The subs below
# read the globals above and the knobs the tests move: LAZYSITE_REGISTRY_DIR,
# LAZYSITE_POOLS_DIR, LAZYSITE_HESTIA_USERS, LAZYSITE_UNIT_DIR, LAZYSITE_RUN_DIR,
# LAZYSITE_APACHE_DIR, LAZYSITE_VHOST_DIR, LAZYSITE_POOL_WAIT, LAZYSITE_FINDINGS_FILE.

# port of lazysite-hestia-deploy.sh pool_registry, pool_conf, pool_sock (lines 285-287)
sub pool_registry { return "$REGISTRY_DIR/$DOMAIN" }
sub pool_conf     { return "$POOLS_DIR/$DOMAIN.conf" }
sub pool_sock     { return "$RUN_DIR/$DOMAIN.sock" }

# port of lazysite-hestia-deploy.sh domain_web_tpl (line 290)
# The site's web template as Hestia records it (web.conf, TPL=). Returns the name; undef when
# the shell prints nothing (no web.conf, no line for the domain, a line with no TPL=). Like
# the shell's `while read`, a last line with no newline is not read.
sub domain_web_tpl {
    my $users = length( $ENV{LAZYSITE_HESTIA_USERS} // '' ) ? $ENV{LAZYSITE_HESTIA_USERS} : "$HESTIA/data/users";
    my $wc = "$users/$U/web.conf";
    return undef unless -f $wc;
    open my $fh, '<', $wc or return undef;
    while ( my $line = <$fh> ) {
        last unless $line =~ s/\n\z//;
        next unless index( $line, "DOMAIN='$DOMAIN' " ) == 0;
        my $at = index( " $line", " TPL='" );
        return undef if $at < 0;
        my $v = substr( " $line", $at + length " TPL='" );
        $v =~ s/'.*//s;
        return $v;
    }
    return undef;
}

# port of lazysite-hestia-deploy.sh registry_pool_get (line 305)
# pool= in the site's registry entry: on (the deploy switched it on), off (the operator's
# opt-out), or nothing. Returns the last pool= value; undef where the shell prints nothing.
sub registry_pool_get {
    my $f = pool_registry();
    return undef unless -f $f;
    open my $fh, '<', $f or return undef;
    my $last;
    while ( my $line = <$fh> ) {
        chomp $line;
        $last = $1 if $line =~ /^pool=(.*)\z/s;
    }
    close $fh;
    return $last;
}

# port of lazysite-hestia-deploy.sh registry_pool_set (line 314)
# registry_pool_set VALUE - set the key; an empty VALUE removes it. A site with no entry gets
# one first (the same five lines a first deploy writes, channel from the site's own conf),
# because the key has to live somewhere every upgrade reads. (The shell writes that entry in a
# subshell, so $REGISTRY_PATH and $REGISTRY_NOTE are not left changed; neither are they here.)
sub registry_pool_set {
    my ($val) = @_;
    $val = '' unless defined $val;
    my $f = pool_registry();
    if ( !-f $f ) {
        return 1 unless length $val;
        my $ch = '';
        if ( open my $fh, '<', "$LZ/lazysite.conf" ) {
            while ( my $line = <$fh> ) {
                chomp $line;
                next unless $line =~ s/^update_channel:\s*//;
                $ch = $line;
                last;
            }
            close $fh;
        }
        $ch = '' unless $ch =~ /\A(?:edge|beta|stable|certified)\z/;
        local ( $CHANNEL, $REGISTRY_PATH, $REGISTRY_NOTE ) = ( length( $CHANNEL // '' ) ? $CHANNEL : $ch, $REGISTRY_PATH, $REGISTRY_NOTE );
        write_registry();
    }
    my $tmp = "$f.tmp.$$";
    open my $out, '>', $tmp or fail("write $tmp: $!");
    if ( open my $in, '<', $f ) {
        while ( my $line = <$in> ) {
            next if $line =~ /^pool=/;
            $line .= "\n" unless $line =~ /\n\z/;    # grep ends every line it prints
            print {$out} $line;
        }
        close $in;
    }
    print {$out} "pool=$val\n" if length $val;
    close $out or fail("close $tmp: $!");
    chmod 0644, $tmp;
    rename $tmp, $f or fail("rename $tmp -> $f: $!");
    return 1;
}

# port of lazysite-hestia-deploy.sh pool_note (line 332)
# One line for the console and, when the updater gave a findings file
# (LAZYSITE_FINDINGS_FILE), one NOTE for its quiet report.
sub pool_note {
    my ($msg) = @_;
    print "    pool: $msg\n";
    if ( length( $ENV{LAZYSITE_FINDINGS_FILE} // '' ) ) {
        if ( open my $fh, '>>', $ENV{LAZYSITE_FINDINGS_FILE} ) {
            print {$fh} "$DOMAIN\tNOTE: pool $msg\n";
            close $fh;
        }
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh pool_answers (line 347)
# Does the socket serve? A real request, as a front end sends one: HEAD / with the params
# Apache's mod_proxy_fcgi passes, and the house agent User-Agent so the engine's own visitor
# log records it as bot traffic, not a visit. It passes on an answer that starts with a Status:
# or Content-type: header, is not a 5xx, and ends in END_REQUEST. A management record is not a
# test: the launcher's FCGI workers never answer GET_VALUES (found on the first real host),
# and a socket file alone proves nothing (the launcher binds it before it execs the worker and
# leaves it behind). On failure $PROBE_WHY says what came back (a Status line, or the first
# bytes). (The shell runs this as a child perl; here it runs in this process, with the
# same requests, reads and checks.)
sub pool_answers {
    my ($sock) = @_;
    require Socket;
    $PROBE_WHY = '';
    my $why = sub {
        my ($m) = @_;
        $m =~ s/[^\x20-\x7e]/?/g;
        $PROBE_WHY = substr( $m, 0, 80 );
        return 0;
    };
    my $rec = sub { my ( $t, $c ) = @_; return pack( 'CCnnCC', 1, $t, 1, length $c, 0, 0 ) . $c };
    my $len = sub { return length( $_[0] ) < 128 ? chr( length $_[0] ) : pack( 'N', length( $_[0] ) | 0x80000000 ) };
    my $nv = sub { my ( $n, $v ) = @_; return $len->($n) . $len->($v) . $n . $v };
    my %p  = (
        REQUEST_METHOD    => 'HEAD',
        REQUEST_URI       => '/',
        SCRIPT_NAME       => '/lazysite-pool',
        SCRIPT_FILENAME   => "$DOC/lazysite-pool",
        DOCUMENT_ROOT     => $DOC,
        SERVER_NAME       => $DOMAIN,
        HTTP_HOST         => $DOMAIN,
        SERVER_PORT       => 80,
        SERVER_PROTOCOL   => 'HTTP/1.1',
        REMOTE_ADDR       => '127.0.0.1',
        GATEWAY_INTERFACE => 'CGI/1.1',
        HTTP_USER_AGENT   => 'lazysite-agent/deploy-probe',
    );
    my $s;
    socket( $s, Socket::AF_UNIX(), Socket::SOCK_STREAM(), 0 ) or return $why->("no socket: $!");
    connect( $s, Socket::sockaddr_un($sock) ) or return $why->("cannot connect: $!");
    local $SIG{PIPE} = 'IGNORE';
    my ( $buf, $out, $end ) = ( '', '', 0 );
    my $timed_out = 0;
    {
        local $SIG{ALRM} = sub { $timed_out = 1; die "alarm\n" };
        my $ok = eval {
            alarm 3; # network-bound: the pool's own socket, probed for three seconds as the script does
            my $req = $rec->( 1, pack( 'nCx5', 1, 0 ) ) . $rec->( 4, join '', map { $nv->( $_, $p{$_} ) } sort keys %p ) . $rec->( 4, '' ) . $rec->( 5, '' );
            syswrite( $s, $req ) or die "cannot write: $!\n";
            while ( !$end ) {
                my $n = sysread( $s, $buf, 65536, length $buf );
                last unless defined $n && $n > 0;
                while ( length $buf >= 8 ) {
                    my ( undef, $t, undef, $l, $pad ) = unpack( 'CCnnC', $buf );
                    last if length $buf < 8 + $l + $pad;
                    my $c = substr( $buf, 8, $l );
                    $buf = substr( $buf, 8 + $l + $pad );
                    $out .= $c if $t == 6;
                    if ( $t == 3 ) { $end = 1; last }
                }
            }
            1;
        };
        my $err = $@;
        alarm 0;
        close $s;
        return $why->('no answer within 3 seconds') if $timed_out;
        if ( !$ok ) {
            $err =~ s/\n\z//;
            return $why->($err);
        }
    }
    if ( $out !~ /\A(?:Status:\s*(\d+)[^\r\n]*|Content-type:)/i ) {
        return $why->( 'answered ' . ( length $out ? $out : length $buf ? $buf : 'nothing' ) );
    }
    my $st = $1;
    return $why->( 'answered ' . ( $out =~ /\A([^\r\n]*)/ )[0] ) if defined $st && $st >= 500;
    return $why->('no END_REQUEST') unless $end;
    return 1;
}

# port of lazysite-hestia-deploy.sh pool_wait_serving (line 385)
# Wait (LAZYSITE_POOL_WAIT seconds, default 15) for the unit to be active and its socket to
# answer; try once more a second after each failure until the time is up.
sub pool_wait_serving {
    my ($sock) = @_;
    my $max    = length( $ENV{LAZYSITE_POOL_WAIT} // '' ) ? $ENV{LAZYSITE_POOL_WAIT} : 15;
    my $deadline = time + $max;
    while (1) {
        return 1 if sh_status( 'systemctl', 'is-active', '--quiet', "lazysite\@$DOMAIN.service" ) == 0 && pool_answers($sock);
        return 0 unless time < $deadline;
        sleep 1;
    }
}

# port of lazysite-hestia-deploy.sh pool_tpl_rev (line 396)
# The template revision a file carries (`# lazysite-template-rev: X`): the first such line's
# token, or '' (also for a file that is not there).
sub pool_tpl_rev {
    my ($file) = @_;
    return '' unless -f $file;
    open my $fh, '<', $file or return '';
    while ( my $line = <$fh> ) {
        chomp $line;
        return $1 if $line =~ /^\s*#\s*lazysite-template-rev:\s*(\S*)/;
    }
    return '';
}

# port of lazysite-hestia-deploy.sh pool_install_templates (line 404)
# lazysite-fcgi.tpl/.stpl and its rebuild hook into Hestia's apache2/php-fpm templates:
# missing, or older than the release's (no revision counts as older). The old copy is kept as
# NAME.EXT.bak-STAMP, as the updater keeps it (SM1196). The release's copies are read from
# $TPL_SRC_DIR (the script reads them from the unpacked release, installers/hestia). Revisions
# are compared as strings, byte by byte.
sub pool_install_templates {
    my $dir = "$TPL_BASE/apache2/php-fpm";
    require POSIX;
    my $stamp = POSIX::strftime( '%Y%m%d%H%M%S', localtime );
    if ( !-d $dir ) {
        $POOL_WHY = "Hestia has no $dir to put the lazysite-fcgi template in";
        return 0;
    }
    for my $ext (qw(tpl stpl sh)) {
        my $s = "$TPL_SRC_DIR/lazysite-fcgi.$ext";
        my $t = "$dir/lazysite-fcgi.$ext";
        if ( !-f $s ) {
            $POOL_WHY = "the release has no $s";
            return 0;
        }
        if ( -f $t ) {
            next if File::Compare::compare( $s, $t ) == 0;
            my ( $sr, $tr ) = ( pool_tpl_rev($s), pool_tpl_rev($t) );
            next if length $tr && length $sr && !( $tr lt $sr );
            if ( sh_status( 'cp', '-p', $t, "$t.bak-$stamp" ) != 0 ) {
                $POOL_WHY = "could not back up $t";
                return 0;
            }
        }
        my $mode = $ext eq 'sh' ? '755' : '644';
        if ( sh_status( 'install', '-m', $mode, $s, $t ) != 0 ) {
            $POOL_WHY = "could not write $t";
            return 0;
        }
        print "    installed: $t\n";
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh pool_apache_ready (line 427)
# Apache must have mod_proxy and mod_proxy_fcgi BEFORE the template is applied: a vhost that
# names proxy:unix: on an Apache without them fails its configuration test and the whole
# host's Apache stays down. A module that is not enabled is enabled with a2enmod; one that
# cannot be is named in $POOL_WHY.
sub pool_apache_ready {
    my $dir = length( $ENV{LAZYSITE_APACHE_DIR} // '' ) ? $ENV{LAZYSITE_APACHE_DIR} : '/etc/apache2';
    for my $m (qw(proxy proxy_fcgi)) {
        next if -e "$dir/mods-enabled/$m.load";
        next if sh_status_quiet( 'a2enmod', '-q', $m ) == 0;
        $POOL_WHY = "Apache module $m is not enabled and a2enmod could not enable it (run: a2enmod proxy proxy_fcgi)";
        return 0;
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh pool_vhost_dir (line 439)
# SM1499 (follow-up 2): WHERE HESTIA KEEPS THE VHOSTS IT RENDERED FOR THIS DOMAIN
# (apache2.conf and apache2.ssl.conf, the same files the updater's VHOST column reads).
# LAZYSITE_VHOST_DIR moves it. The shell's default is under /home; here it is under Hestia's
# home base, $HOME_BASE (LAZYSITE_HESTIA_HOME, as `add` uses), which is /home unless moved.
sub pool_vhost_dir {
    return length( $ENV{LAZYSITE_VHOST_DIR} // '' ) ? $ENV{LAZYSITE_VHOST_DIR} : "$HOME_BASE/$U/conf/web/$DOMAIN";
}

# port of lazysite-hestia-vhost.sh lzs_vhost_rev (line 29)
# SM1510: the one definition of a stale Hestia vhost lives in installers/hestia/lazysite-hestia-vhost.sh,
# which the updater and the deploy both source. The tool has no such file to source, so it is
# ported here, once, for the deploy and the rollout. The template revision a file carries, or
# '': the same rule as pool_tpl_rev (the shell states it in two files).
sub lzs_vhost_rev { return pool_tpl_rev(@_) }

# port of lazysite-hestia-vhost.sh lzs_vhost_verdict (line 38)
# lzs_vhost_verdict VHOSTDIR WEBREV PROXYREV
#   current  every lazysite-rendered file carries the revision of its template
#   rebuild  one carries another revision, or none (rendered before the marker)
#   -        no rendered vhost found in VHOSTDIR
# The Apache files are read against the web template's revision, the nginx files against the
# proxy template's, and an nginx file with no marker is not lazysite's and is skipped. As in
# the shell, "an nginx file" is judged by `*/nginx*` on the WHOLE path, so a vhost directory
# whose own path has a component beginning nginx has its Apache files judged as nginx ones.
sub lzs_vhost_verdict {
    my ( $dir, $web, $proxy ) = @_;
    my ( $seen, $stale ) = ( 0, 0 );
    for my $f ( "$dir/apache2.ssl.conf", "$dir/apache2.conf", "$dir/nginx.ssl.conf", "$dir/nginx.conf" ) {
        next unless -f $f;
        my $rev = lzs_vhost_rev($f);
        my $want;
        if ( $f =~ m{/nginx} ) {
            next unless length $rev;
            $want = $proxy;
        }
        else {
            $want = $web;
        }
        $seen  = 1;
        $stale = 1 unless length( $want // '' ) && $rev eq $want;
    }
    return '-' unless $seen;
    return $stale ? 'rebuild' : 'current';
}

# port of lazysite-hestia-deploy.sh pool_vhost_stale (line 447)
# Is the vhost Hestia rendered for this site made from older templates than the release's?
# Hestia keeps a rendered vhost until a rebuild, so a template installed over the old one
# reaches no site by itself (and edge's was patched by hand). The definition of "older" is
# the updater's VHOST column's (lzs_vhost_verdict, SM1510): the Apache files are read against
# lazysite-fcgi's revision, the nginx files against lazysite-proxy's. A site with no rendered
# file to read is not judged stale here; the routing check is what tells. The release's
# revisions are those of $TPL_SRC_DIR.
sub pool_vhost_stale {
    my $web   = pool_tpl_rev("$TPL_SRC_DIR/lazysite-fcgi.stpl");
    my $proxy = pool_tpl_rev("$TPL_SRC_DIR/lazysite-proxy.stpl");
    return lzs_vhost_verdict( pool_vhost_dir(), $web, $proxy ) eq 'rebuild' ? 1 : 0;
}

# port of lazysite-hestia-deploy.sh pool_rebuild_vhost (line 462)
# SM1510: bring every file the updater checks onto the release's templates. Hestia's
# v-change-web-domain-tpl renders the Apache files only, so a site already on the pool kept its
# nginx files (lazysite-proxy) and the rollout still said "rebuild" for it; v-rebuild-web-domain
# renders the Apache and the nginx files from the templates Hestia holds, on the template the
# domain already has.
sub pool_rebuild_vhost {
    if ( sh_status( "$HESTIA/bin/v-rebuild-web-domain", $U, $DOMAIN, 'yes' ) != 0 ) {
        $POOL_WHY = "Hestia refused to rebuild the vhost from the release's templates";
        return 0;
    }
    pool_note("vhost rebuilt from the release's templates");
    return 1;
}

# port of lazysite-hestia-deploy.sh pool_routes (line 478)
# Does Apache, asked for / the way nginx asks it, send the page to the pool? The pool answering
# on its socket (pool_answers) proves nothing about the vhost: on the first real host every page
# got Apache's stock 403 or 404 while the pool answered 200 over its socket. So the request is
# made of Apache itself, at the address and port its rendered vhost listens on (the
# <VirtualHost IP:PORT> line, SSL first), with the house probe User-Agent and a short timeout.
# It passes on a 2xx or 3xx whose body is not an error page (a <title> that is a status or an
# 's and Hestia's stock pages). Anything else - 403, 404, a 5xx, no answer, no vhost to read -
# fails, and $ROUTE_WHY says which. A probe that could not run is not a pass.
sub pool_routes {
    my $dir = pool_vhost_dir();
    $ROUTE_WHY = '';
    my $tried = 0;
    for my $file ( "$dir/apache2.ssl.conf", "$dir/apache2.conf" ) {
        next unless -f $file;
        my $scheme = $file =~ /\.ssl\.conf\z/ ? 'https' : 'http';
        my ( $ip, $port ) = ( '', '' );
        if ( open my $fh, '<', $file ) {
            while ( my $line = <$fh> ) {
                chomp $line;
                next unless $line =~ /^\s*<VirtualHost\s+(.*):([0-9]+)>/;
                ( $ip, $port ) = ( $1, $2 );
                last;
            }
            close $fh;
        }
        next unless length $ip && length $port;
        $ip    = '127.0.0.1' if $ip eq '*';
        $tried = 1;
        my ( $out, $rc ) = sh_capture_stdout(
            'curl', '-sk', '--max-time', '10', '-A', 'lazysite-agent/deploy-probe',
            '--resolve', "$DOMAIN:$port:$ip", '-w', '\n%{http_code}', "$scheme://$DOMAIN:$port/"
        );
        my ( $code, $body ) = ( $out, $out );
        if ( ( my $i = rindex( $out, "\n" ) ) >= 0 ) {
            $code = substr( $out, $i + 1 );
            $body = substr( $out, 0, $i );
        }
        if ( $rc != 0 || $code !~ /\A[0-9]{3}\z/ || $code eq '000' ) {
            $ROUTE_WHY = "Apache did not answer at $scheme://$DOMAIN:$port/ (address $ip, curl exit $rc)";
            return 0;
        }
        if ( $code !~ /\A[23]/ ) {
            $ROUTE_WHY = "Apache answered $code for $scheme://$DOMAIN:$port/, so its vhost does not send pages to the pool";
            return 0;
        }
        if ( grep { /<title>\s*(?:[45][0-9]{2}\b|forbidden|not found|index of)/i } split /\n/, $body ) {
            $ROUTE_WHY = "Apache answered $code for $scheme://$DOMAIN:$port/ with an error page, so its vhost does not send pages to the pool";
            return 0;
        }
        last;    # the SSL vhost when there is one, else the plain one: one question
    }
    if ( !$tried ) {
        $ROUTE_WHY = "no rendered Apache vhost with a <VirtualHost IP:PORT> line under $dir to ask";
        return 0;
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh pool_conf_migrate_user (line 520)
# Ruling 310: THE POOL RUNS AS THE SITE'S OWN USER, as `add --fcgi` writes it. Until 0.17.8 the
# script wrote USER=www-data, so a conf already on the host says www-data: that exact value is
# the old default and moves to the site user (the stores are chowned to the site user by the
# permission pass of every deploy, and the running pool is restarted by pool_on). Any other
# USER= is an operator's choice and is never touched. A second run finds the site user there
# and changes nothing.
sub pool_conf_migrate_user {
    my ($conf) = @_;
    my $cur = '';
    if ( open my $fh, '<', $conf ) {
        while ( my $line = <$fh> ) {
            chomp $line;
            next unless $line =~ s/^USER=//;
            $cur = $line;
            last;
        }
        close $fh;
    }
    return 1 unless $cur eq 'www-data';
    return 1 if $U eq 'www-data';
    _rewrite_conf( $conf, sub { s/^USER=www-data$/USER=$U/ } );
    pool_note("now runs as $U, the site's own user (was www-data; ruling 310)");
    return 1;
}

# `sed EXPR FILE > FILE.tmp.PID; chmod --reference=FILE FILE.tmp.PID; mv -f FILE.tmp.PID FILE`:
# each line is handed to $edit in $_ with its newline (or none, on an unterminated last line,
# which sed leaves unterminated).
sub _rewrite_conf {
    my ( $conf, $edit ) = @_;
    my $tmp = "$conf.tmp.$$";
    open my $in,  '<', $conf or fail("read $conf: $!");
    open my $out, '>', $tmp  or fail("write $tmp: $!");
    while (<$in>) {
        $edit->();
        print {$out} $_;
    }
    close $in;
    close $out or fail("close $tmp: $!");
    my $mode = ( stat $conf )[2];
    chmod( ( defined $mode ? $mode & 07777 : 0644 ), $tmp );
    rename $tmp, $conf or fail("rename $tmp -> $conf: $!");
    return;
}

# port of lazysite-hestia-deploy.sh pool_conf_front_door (line 541)
# SM1534 (ruling 341): THE POOL ROUTES EVERY REQUEST. The lazysite-fcgi template sends the pool
# every dynamic request, the form handler, the manager API, MCP and DAV among them, and it is the
# pool's front door (FRONT_DOOR=1) that tells them apart. A conf written by an older deploy has no
# FRONT_DOOR= line (the pool then renders pages and nothing else), so it gets one; a line that
# says no is changed too, since the template cannot work with it and the site would answer every
# form post with a page-not-found. Done before the pool is restarted, and so before the vhost is
# rebuilt: a front door answers pages exactly as the old pool did, so a vhost still on the old
# template is served meanwhile. A second run finds FRONT_DOOR=1 there and changes nothing. A
# line is added to the end of the file as the script adds it, with no check that the last line
# ends in a newline.
sub pool_conf_front_door {
    my ($conf) = @_;
    my ( $cur, $has ) = ( '', 0 );
    if ( open my $fh, '<', $conf ) {
        while ( my $line = <$fh> ) {
            chomp $line;
            next unless $line =~ /^FRONT_DOOR=(.*)\z/s;
            $has = 1;
            $cur = lc $1;
        }
        close $fh;
    }
    return 1 if $cur =~ /\A(?:1|true|yes|on)\z/;
    if ($has) {
        _rewrite_conf( $conf, sub { s/^FRONT_DOOR=.*$/FRONT_DOOR=1/ } );
    }
    else {
        open my $fh, '>>', $conf or fail("append to $conf: $!");
        print {$fh} "FRONT_DOOR=1\n";
        close $fh or fail("close $conf: $!");
    }
    pool_note("now routes every request itself (FRONT_DOOR=1; ruling 341)");
    return 1;
}

# port of lazysite-hestia-deploy.sh pool_dropin_dir, pool_dropin_file, pool_conf_value,
# pool_limits and pool_limits_off
# SM1512 R2 (n969): THE POOL'S CPU AND MEMORY LIMITS. CPU_QUOTA= (a percentage such as 150%) and
# MEMORY_MAX= (a size such as 768M) in the site's pool conf become CPUQuota= and MemoryMax= in a
# drop-in for THAT INSTANCE ONLY, $LAZYSITE_DROPIN_DIR (default /etc/systemd/system - NOT the
# unit directory above, which on a deb host is the package's /usr/lib/systemd/system)
# /lazysite@DOMAIN.service.d/50-limits.conf, and daemon-reload follows ($POOL_UNIT_CHANGED).
# With MemoryMax= it also carries MemorySwapMax=0 and MemoryHigh= (MEMORY_HIGH_PERCENT of it).
# RULING 365: a key the conf leaves unset takes the default from tools/pool-limits.defaults
# (pool_default), and the deploy says so in one line; the value `off` is no limit. With both
# limits off the file is removed, and its directory when that is empty; another drop-in an
# operator keeps there is never touched. A value that is not a
# percentage or a size is refused by name ($POOL_WHY) before anything is written. RELAY_NICE= is
# the launcher's, and only checked here. The deb and the script write the same file, byte for
# byte: t/tools/894 runs both against one fixture.
sub pool_dropin_dir { return ( length( $ENV{LAZYSITE_DROPIN_DIR} // '' ) ? $ENV{LAZYSITE_DROPIN_DIR} : '/etc/systemd/system' ) . "/lazysite\@$DOMAIN.service.d" }
sub pool_dropin_file { return pool_dropin_dir() . '/50-limits.conf' }

# The last KEY= line's value in a pool conf (systemd's EnvironmentFile: the last wins), the
# whitespace round it and one pair of quotes taken off.
sub pool_conf_value {
    my ( $conf, $key ) = @_;
    my $v = '';
    if ( open my $fh, '<', $conf ) {
        while ( my $line = <$fh> ) {
            chomp $line;
            $v = $1 if $line =~ /^\Q$key\E=(.*)\z/s;
        }
        close $fh;
    }
    $v =~ s/\A\s+//;
    $v =~ s/\s+\z//;
    if    ( $v =~ /\A"(.*)"\z/s ) { $v = $1 }
    elsif ( $v =~ /\A'(.*)'\z/s ) { $v = $1 }
    return $v;
}

# A default from the release's tools/pool-limits.defaults (the one place the launcher, both
# deploys and `lazysite check` read them from; ruling 365). Empty when the file or the key is absent.
sub pool_default {
    my ($key) = @_;
    open my $fh, '<', "$STAGE/tools/pool-limits.defaults" or return '';
    my $v = '';
    while ( my $l = <$fh> ) { if ( $l =~ /^\Q$key\E=(.*?)\s*\z/ ) { $v = $1; last } }
    close $fh;
    return $v;
}

# MemoryHigh= for a MemoryMax= of $mem (a whole number and K, M, G or T) at $pct percent of it, in
# bytes, rounded down: the same sums as the script's pool_mem_high.
sub pool_mem_high {
    my ( $mem, $pct ) = @_;
    return '' unless $mem =~ /\A([0-9]+)([KMGT]?)\z/;
    require Math::BigInt;
    my %x = ( '' => 1, K => 1024, M => 1024**2, G => 1024**3, T => 1024**4 );
    my $b = Math::BigInt->new($1)->bmul( $x{$2} );
    my $q = $b->bmul($pct)->bdiv(100);
    return "$q";
}

sub pool_limits {
    my ($conf) = @_;
    my ( $dcpu, $dmem, $dnice, $dpct ) = map { pool_default($_) } qw(CPU_QUOTA MEMORY_MAX RELAY_NICE MEMORY_HIGH_PERCENT);
    if ( !length $dcpu || !length $dmem || !length $dnice || !length $dpct ) {
        $POOL_WHY = "the release's tools/pool-limits.defaults is missing or lacks CPU_QUOTA, MEMORY_MAX, RELAY_NICE or MEMORY_HIGH_PERCENT";
        return 0;
    }
    my $cpu  = pool_conf_value( $conf, 'CPU_QUOTA' );
    my $mem  = pool_conf_value( $conf, 'MEMORY_MAX' );
    my $nice = pool_conf_value( $conf, 'RELAY_NICE' );
    if ( length $cpu && $cpu ne 'off' && $cpu !~ /\A[1-9][0-9]{0,4}%\z/ ) {
        $POOL_WHY = "CPU_QUOTA=$cpu in $conf is not a percentage such as 150% (or off; unset = the default $dcpu)";
        return 0;
    }
    if ( length $mem && $mem ne 'off' && $mem !~ /\A[1-9][0-9]{0,14}[KMGT]?\z/ ) {
        $POOL_WHY = "MEMORY_MAX=$mem in $conf is not a size such as 768M (a whole number, then K, M, G or T; or off; unset = the default $dmem)";
        return 0;
    }
    if ( length $nice && $nice ne 'off' && $nice !~ /\A(?:[0-9]|1[0-9])\z/ ) {
        $POOL_WHY = "RELAY_NICE=$nice in $conf is not a whole number from 0 to 19 (or off; unset = the default $dnice)";
        return 0;
    }

 # Ruling 365: an unset key is the default, `off` is no limit. Say which are the defaults.
    my ( $defaulted, @shown ) = (0);
    for my $k ( [ \$cpu, $dcpu, 'CPU_QUOTA' ], [ \$mem, $dmem, 'MEMORY_MAX' ], [ \$nice, $dnice, 'RELAY_NICE' ] ) {
        my ( $ref, $def, $name ) = @{$k};
        if ( length ${$ref} ) { push @shown, "$name=${$ref}" }
        else { ${$ref} = $def; $defaulted = 1; push @shown, "$name=$def (default)" }
    }
    pool_note( "limits not set in $conf take the defaults: " . join( ', ', @shown ) . '; set a value there to change one, or off to turn it off' )
        if $defaulted;
    $cpu = '' if $cpu eq 'off';
    $mem = '' if $mem eq 'off';
    my ( $dir, $file ) = ( pool_dropin_dir(), pool_dropin_file() );
    if ( !length $cpu && !length $mem ) {
        return 1 unless -f $file;
        if ( !unlink $file ) { $POOL_WHY = "could not remove $file"; return 0 }
        rmdir $dir;
        $POOL_UNIT_CHANGED = 1;
        pool_note("limits removed ($file); the pool runs without them from its next restart");
        return 1;
    }
    my ( $body, $what ) = ( "# lazysite pool limits for $DOMAIN: written by the Hestia deploy from CPU_QUOTA= and MEMORY_MAX= in $conf.\n"
            . "# Change them there and deploy again; this file is rewritten.\n[Service]\n", '' );
    if ( length $cpu ) { $body .= "CPUQuota=$cpu\n"; $what = "CPUQuota=$cpu" }
    if ( length $mem ) {

# No swap (ruling 365): a pool over its limit is killed and restarted, never thrashed.
# MemoryHigh= sits a little below MemoryMax= so the kernel reclaims the cache before the hard limit.
        $body .= "MemoryMax=$mem\n";
        $what .= ( length $what ? ', ' : '' ) . "MemoryMax=$mem";
        my $high = pool_mem_high( $mem, $dpct );
        if ( length $high && $high ne '0' ) { $body .= "MemoryHigh=$high\n"; $what .= ", MemoryHigh=$high" }
        $body .= "MemorySwapMax=0\n";
        $what .= ', MemorySwapMax=0';
    }
    if ( -f $file && open my $in, '<', $file ) {
        local $/;
        my $old = <$in>;
        close $in;
        return 1 if defined $old && $old eq $body;
    }
    require File::Path;
    File::Path::make_path($dir);
    if ( !-d $dir ) { $POOL_WHY = "could not create $dir"; return 0 }
    my $tmp = "$file.tmp.$$";
    if ( !open my $out, '>', $tmp ) { $POOL_WHY = "could not write $file"; return 0 }
    else {
        print {$out} $body;
        close $out or do { $POOL_WHY = "could not write $file"; return 0 };
    }
    chmod 0644, $tmp;
    if ( !rename $tmp, $file ) { $POOL_WHY = "could not write $file"; return 0 }
    $POOL_UNIT_CHANGED = 1;
    pool_note("limits set ($what) in $file; they take effect at the pool's next restart");
    return 1;
}

# --pool off: the instance's drop-in goes with its conf.
sub pool_limits_off {
    my ( $dir, $file ) = ( pool_dropin_dir(), pool_dropin_file() );
    return 1 unless -f $file;
    unlink $file;
    rmdir $dir;
    sh_status_quiet( 'systemctl', 'daemon-reload' );
    return 1;
}

# port of lazysite-hestia-deploy.sh pool_prepare (line 560)
# Everything the pool needs on the host, from the release: the pool conf (written once; a conf
# already there keeps what an operator tuned, apart from the two migrations) and the Hestia
# template. Sets $POOL_UNIT_CHANGED. THE DEB DIFFERS in one respect, by design: the script
# installs the launcher (root-owned, outside any site's tree - it runs as root until the socket
# is bound) and the lazysite@.service unit from the release, and the deb package ships both
# (/usr/share/lazysite/tools/lazysite-pool.pl, /usr/lib/systemd/system/lazysite@.service), so
# this checks that they are there and installs neither; the unit is never changed here, so
# $POOL_UNIT_CHANGED stays 0 and no daemon-reload is needed. $UNIT_DIR is LAZYSITE_UNIT_DIR.
sub pool_prepare {
    my $udir = length( $ENV{LAZYSITE_UNIT_DIR} // '' ) ? $ENV{LAZYSITE_UNIT_DIR} : '/usr/lib/systemd/system';
    $POOL_UNIT_CHANGED = 0;
    if ( sh_status_quiet( 'perl', '-MFCGI', '-e1' ) != 0 ) {
        $POOL_WHY = 'the perl FCGI module is not installed (apt install libfcgi-perl libfcgi-procmanager-perl)';
        return 0;
    }
    return 0 unless pool_apache_ready();
    return 0 unless pool_processor_compiles();
    if ( !-f "$STAGE/tools/lazysite-pool.pl" ) {
        $POOL_WHY = 'the release has no tools/lazysite-pool.pl';
        return 0;
    }
    if ( !-f "$udir/lazysite\@.service" ) {
        $POOL_WHY = "the lazysite\@.service unit is not installed under $udir (is lazysite-common installed?)";
        return 0;
    }
    my $conf = pool_conf();
    if ( !-f $conf ) {
        require File::Path;
        File::Path::make_path( dirname($conf) );
        my $tmp = "$conf.tmp.$$";
        open my $fh, '>', $tmp or fail("write $tmp: $!");
        print {$fh} "# lazysite FastCGI pool for $DOMAIN - written by $DEPLOY_PROG\n";
        print {$fh} "# (deb flow); consumed by lazysite\@.service. WORKERS=3 (ruling 345): the relay cap is two, one worker stays for pages.\n";
        print {$fh} "DOCROOT=$DOC\n";
        print {$fh} "USER=$U\n";
        print {$fh} "GROUP=$WEB_GROUP\n";
        print {$fh} "CGIBIN=$CGI\n";
        print {$fh} "FRONT_DOOR=1\n";
        print {$fh} "WORKERS=3\n";
        close $fh or fail("close $tmp: $!");
        rename $tmp, $conf or fail("rename $tmp -> $conf: $!");
    }
    else {
        pool_conf_migrate_user($conf);
        pool_conf_front_door($conf);
    }
    return 0 unless pool_limits($conf);
    return 0 unless pool_install_templates();
    return 1;
}

# port of lazysite-hestia-deploy.sh pool_fail (line 604)
# A pool that cannot serve: the site is put (back) on lazysite-app, the pool stopped so it does
# not restart-loop, and ONE line says why. Never a switch to a pool that is not serving.
sub pool_fail {
    my $tpl = domain_web_tpl() // '';
    if ( $tpl eq 'lazysite-fcgi' ) {
        sh_status( "$HESTIA/bin/v-change-web-domain-tpl", $U, $DOMAIN, 'lazysite-app', 'yes' ) == 0
            or print "  (could not put lazysite-app back - run: $HESTIA/bin/v-change-web-domain-tpl $U $DOMAIN lazysite-app yes)\n";
    }
    registry_pool_set('');
    sh_status_quiet( 'systemctl', 'disable', '--now', "lazysite\@$DOMAIN.service" );
    $POOL_FAILED = 1;
    print "FAIL: pool: $DOMAIN: " . ( length( $POOL_WHY // '' ) ? $POOL_WHY : 'the pool could not be started' )
        . "; the site stays on lazysite-app (plain CGI). Fix that and run this deploy again.\n";
    if ( length( $POOL_JOURNAL // '' ) ) {
        print "    the unit's last journal lines (journalctl -u lazysite\@$DOMAIN):\n";
        print "      $_\n" for split /\n/, $POOL_JOURNAL;
    }
    return 0;
}

# port of lazysite-hestia-deploy.sh pool_on (line 617)
# Switch the pool on: prepare the host, start (or restart) the unit, wait until it ANSWERS on its
# socket, and only then move the site to lazysite-fcgi - and say it is on only once Apache,
# asked for /, sends the page to the pool. Anything that fails is pool_fail: the site stays on
# lazysite-app. An upgrade replaces files under a worker that holds the engine it started with
# (N141-05): a running pool is restarted, a stopped one is started.
sub pool_on {
    my $tpl  = domain_web_tpl() // '';
    my $sock = pool_sock();
    if ( !pool_prepare() ) { pool_fail(); return 0 }
    sh_status( 'systemctl', 'daemon-reload' ) if $POOL_UNIT_CHANGED && $POOL_UNIT_CHANGED eq '1';
    if ( sh_status( 'systemctl', 'is-active', '--quiet', "lazysite\@$DOMAIN.service" ) == 0 ) {
        sh_status_quiet( 'systemctl', 'enable', "lazysite\@$DOMAIN.service" );
        if ( sh_status( 'systemctl', 'restart', "lazysite\@$DOMAIN.service" ) != 0 ) {
            $POOL_WHY = "could not restart lazysite\@$DOMAIN";
            pool_fail();
            return 0;
        }
    }
    elsif ( sh_status_quiet( 'systemctl', 'enable', '--now', "lazysite\@$DOMAIN.service" ) != 0 ) {
        $POOL_WHY = "could not start lazysite\@$DOMAIN";
        pool_fail();
        return 0;
    }
    if ( !pool_wait_serving($sock) ) {
        $POOL_WHY = "the pool did not answer on $sock" . ( length( $PROBE_WHY // '' ) ? " ($PROBE_WHY)" : '' );
        pool_journal();
        pool_fail();
        return 0;
    }
    if ( $tpl eq 'lazysite-fcgi' ) {

     # SM1499 (follow-up 2): a site already on the pool keeps the vhost Hestia rendered
     # until it is rebuilt, so a newer lazysite-fcgi template (installed by the step above
     # or by the updater before this ran) reaches it only if the deploy asks.
        if ( pool_vhost_stale() ) {
            if ( !pool_rebuild_vhost() ) { pool_fail(); return 0 }
        }
        if ( !pool_routes() ) { $POOL_WHY = $ROUTE_WHY; pool_fail(); return 0 }
        registry_pool_set('on');
        print "    FastCGI pool restarted on the new release\n";
        return 1;
    }
    if ( sh_status( "$HESTIA/bin/v-change-web-domain-tpl", $U, $DOMAIN, 'lazysite-fcgi', 'yes' ) != 0 ) {
        $POOL_WHY = 'Hestia refused the change to lazysite-fcgi';
        pool_fail();
        return 0;
    }

   # SM1510: the change rendered the Apache files; the nginx files are the ones it leaves.
    if ( pool_vhost_stale() ) {
        if ( !pool_rebuild_vhost() ) { pool_fail(); return 0 }
    }

  # SM1499 (follow-up 2): and only now is the site said to be on the pool: Apache is asked
  # for / and must send it there.
    if ( !pool_routes() ) { $POOL_WHY = $ROUTE_WHY; pool_fail(); return 0 }
    registry_pool_set('on');
    pool_note("switched on: lazysite-fcgi, socket $sock");
    return 1;
}

# port of lazysite-hestia-deploy.sh pool_off (line 661)
# --pool off: the per-site opt-out. The registry records pool=off first (so every later upgrade
# keeps it), lazysite-app is put back when the site is on lazysite-fcgi (a refusal leaves the
# pool running, and says so), the unit is stopped and disabled when it is active or enabled, and
# the pool's conf and socket are removed.
sub pool_off {
    my $was = 0;
    my $tpl = domain_web_tpl() // '';
    registry_pool_set('off');
    if ( $tpl eq 'lazysite-fcgi' ) {
        if ( sh_status( "$HESTIA/bin/v-change-web-domain-tpl", $U, $DOMAIN, 'lazysite-app', 'yes' ) != 0 ) {
            print "WARN: pool: $DOMAIN: could not put lazysite-app back; the pool is left running (run: $HESTIA/bin/v-change-web-domain-tpl $U $DOMAIN lazysite-app yes)\n";
            return 0;
        }
        $was = 1;
    }
    if ( sh_status( 'systemctl', 'is-active', '--quiet', "lazysite\@$DOMAIN.service" ) == 0
        || sh_status_quiet( 'systemctl', 'is-enabled', '--quiet', "lazysite\@$DOMAIN.service" ) == 0 )
    {
        sh_status_quiet( 'systemctl', 'disable', '--now', "lazysite\@$DOMAIN.service" );
        $was = 1;
    }
    unlink pool_conf(), pool_sock();
    pool_limits_off();
    pool_note('switched off: lazysite-app restored (opt-out kept in the registry; --pool on clears it)') if $was;
    return 1;
}

# port of lazysite-hestia-deploy.sh pool_sync (line 682)
# What a deploy does about the pool. In scope: a site on lazysite-app, or on lazysite-fcgi with
# pool= in its registry entry (the deploy put it there). Any other template is not this deploy's
# to change. The pool is on unless the registry says off; --pool (POOL_REQ) overrides either.
sub pool_sync {
    $POOL_HANDLED = 0;
    my $tpl = domain_web_tpl()    // '';
    my $reg = registry_pool_get() // '';
    if    ( $tpl eq 'lazysite-app' )  { }
    elsif ( $tpl eq 'lazysite-fcgi' ) { $tpl = 'other' unless length $reg }
    else                              { $tpl = 'other' }
    if ( $tpl eq 'other' ) {
        print "==> --pool $POOL_REQ ignored: $DOMAIN is not on the lazysite-app template, and the pool is only managed there\n"
            if length( $POOL_REQ // '' );
        return 1;
    }
    my $want = 'on';
    $want         = 'off'     if $reg eq 'off';
    $want         = $POOL_REQ if length( $POOL_REQ // '' );
    $POOL_HANDLED = 1;
    print "==> FastCGI pool ($want)\n";
    return $want eq 'on' ? pool_on() : pool_off();
}

# ---- the verb: `lazysite-hestia-domain deploy USER DOMAIN [options]`
#
# The script's steps that are not functions - its arguments, the channel check, the template,
# the install, the permission pass, the runtime, the check - are ported below, in the script's
# order, each under a comment naming the lines it comes from; cmd_deploy composes them. The
# deb differs from the tarball here in what is given, not in what is done: the release is the
# package's (/usr/share/lazysite, $RELEASE_DIR, LAZYSITE_RELEASE_DIR for the tests), so there
# is no STAGE_DIR argument.

# `printf '%s' "$value" | grep -Eq PATTERN`: grep matches by line, so a value with a line that
# matches passes. The script's checks are made this way; the port keeps it.
sub _grep_q {
    my ( $re, $value ) = @_;
    return scalar( grep { $_ =~ $re } split /\n/, $value ) ? 1 : 0;
}

# port of lazysite-hestia-deploy.sh (lines 80-119, the arguments and what is refused before
# anything is touched). Sets $U $DOMAIN $SYSOP $CHANNEL $POOL_REQ; exits 2 with a message on
# a refusal. There is no STAGE_DIR: a third word is a usage error.
sub deploy_args {
    my (@argv) = @_;
    ( $SYSOP, $CHANNEL, $POOL_REQ, $STAGE_ARG ) = ( '', '', '', '' );
    my @pos;
    my $need = sub {
        my ( $opt, $what ) = @_;
        print {*STDERR} "$DEPLOY_PROG: $opt needs $what\n$DEPLOY_USAGE\n";
        exit 2;
    };
    while (@argv) {
        my $a = shift @argv;
        if ( $a eq '--sysop' ) { $need->( '--sysop', 'a name' ) unless @argv; $SYSOP = shift @argv }
        elsif ( $a =~ /\A--sysop=(.*)\z/s ) { $SYSOP = $1 }
        elsif ( $a eq '--channel' ) { $need->( '--channel', 'a value' ) unless @argv; $CHANNEL = shift @argv }
        elsif ( $a =~ /\A--channel=(.*)\z/s ) { $CHANNEL = $1 }
        elsif ( $a eq '--pool' ) { $need->( '--pool', 'on or off' ) unless @argv; $POOL_REQ = shift @argv }
        elsif ( $a =~ /\A--pool=(.*)\z/s ) { $POOL_REQ = $1 }
        elsif ( $a =~ /\A-/ ) {
            print {*STDERR} "$DEPLOY_PROG: unknown option '$a'\n$DEPLOY_USAGE\n";
            exit 2;
        }
        else { push @pos, $a }
    }
    ( $U, $DOMAIN ) = ( $pos[0] // '', $pos[1] // '' );
    if ( !( length $U && length $DOMAIN && @pos <= 2 ) ) {
        print {*STDERR} "$DEPLOY_USAGE\n";
        exit 2;
    }

  # Refused before anything is touched: a name or channel the tools would refuse after the
  # install has run.
    if ( $CHANNEL !~ /\A(?:|edge|beta|stable|certified)\z/ ) {
        print {*STDERR} "$DEPLOY_PROG: --channel must be edge, beta, stable or certified (got '$CHANNEL')\n";
        exit 2;
    }
    if ( $POOL_REQ !~ /\A(?:|on|off)\z/ ) {
        print {*STDERR} "$DEPLOY_PROG: --pool must be on or off (got '$POOL_REQ')\n";
        exit 2;
    }
    if ( length $SYSOP && !_grep_q( qr/\A[A-Za-z0-9_.-]+\z/, $SYSOP ) ) {
        print {*STDERR} "$DEPLOY_PROG: --sysop NAME may hold letters, digits, '.', '_' and '-' only (got '$SYSOP')\n";
        exit 2;
    }

# n808: USER and DOMAIN become path parts (/home/USER/web/DOMAIN) and the registry file's
# name, so they are refused unless plain, before anything is touched: a host name of
# letters, digits, dots and hyphens with no leading dot or hyphen (no slash, no space), and
# a user name of letters, digits, '.', '_' and '-' with no leading dot or hyphen. That USER
# is a Hestia user is asked of Hestia itself (check_hestia_user).
    if ( !_grep_q( qr/\A[A-Za-z0-9][A-Za-z0-9.-]*\z/, $DOMAIN ) ) {
        print {*STDERR} "$DEPLOY_PROG: DOMAIN must be a plain host name: letters, digits, dots and hyphens, no slash or space, no leading dot or hyphen (got '$DOMAIN')\n";
        exit 2;
    }
    if ( !_grep_q( qr/\A[A-Za-z0-9_][A-Za-z0-9_.-]*\z/, $U ) ) {
        print {*STDERR} "$DEPLOY_PROG: USER must be a Hestia user name: letters, digits, '.', '_' and '-', no slash or space, no leading dot or hyphen (got '$U')\n";
        exit 2;
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh (line 120)
# Its own sub so the tests, which are not root, can stand in for it where they run the whole verb.
sub deploy_require_root {
    return 1 if $> == 0;
    print {*STDERR} "$DEPLOY_PROG: must run as root (it sets ownership/perms)\n";
    exit 1;
}

# port of lazysite-hestia-deploy.sh (lines 121-135)
# SM892 D4: the release is where install.pl is, and the script drives it directly with an
# explicit --mode. SM1236: the CLI as this host runs it, for the hints below.
sub deploy_release {
    $STAGE = $RELEASE_DIR;
    if ( !-f "$STAGE/install.pl" ) {
        print {*STDERR} "$DEPLOY_PROG: no install.pl under STAGE '$STAGE'\n";
        exit 2;
    }
    if ( length( $ENV{LAZYSITE_CLI} // '' ) ) { $LZS_CLI = $ENV{LAZYSITE_CLI} }
    elsif ( grep { length $_ && -x "$_/lazysite" } split /:/, $ENV{PATH} // '' ) { $LZS_CLI = 'lazysite' }
    else { $LZS_CLI = "perl $STAGE/tools/lazysite-cli.pl" }
    return 1;
}

our ( $MODE, $INSTALL_UNSERVICEABLE, $OLD_EXT, @FORCE_ARGS, $NOT_ON );

# `command -v NAME`: is there an executable of that name on PATH.
sub _command_v {
    my ($name) = @_;
    return scalar grep { length $_ && -x "$_/$name" } split /:/, $ENV{PATH} // '';
}

# A command the script runs under `set -e`: its failure ends the script with that status.
sub _need {
    my ($rc) = @_;
    exit $rc if $rc != 0;
    return 1;
}

# port of lazysite-hestia-deploy.sh (lines 729-750)
# Update-channel pre-check, BEFORE we touch anything. If this site is on the 'stable' channel
# and the build is 'edge', the upgrade will be skipped - so bail now, before applying the
# template or normalising ownership. A skip MUST be a true no-op: doing the pre-install chown
# but then exiting on the skip (before the corrective permission pass) left skipped sites
# half-configured and 500ing. Read-only (lazysite.conf + manifest); run as root so it can
# always read them. SM1307: install.pl refuses --force-security (exit 2) for a payload that
# does not declare security_critical; nothing has been touched, so stop here.
sub deploy_channel_check {
    @FORCE_ARGS = ( ( $ENV{LAZYSITE_FORCE_SECURITY} // '' ) eq '1' ) ? ('--force-security') : ();
    my $cc = sh_status( 'perl', "$STAGE/install.pl", '--channel-check', '--docroot', $DOC, @FORCE_ARGS );
    if ( @FORCE_ARGS && $cc != 0 && $cc != 3 ) {
        print {*STDERR} "==> --force-security refused by install.pl (exit $cc). Nothing touched.\n";
        exit 2;
    }
    if ( $cc == 3 ) {
        print "==> upgrade SKIPPED: stable channel, edge build. Nothing touched.\n";
        exit 4;
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh (lines 752-765)
# Apply the web template on FIRST-TIME setup only. An upgrade (the site already has a lazysite
# install marker) must NOT touch the Hestia web template - that would change Hestia state,
# force a vhost rebuild, and re-assert lazysite-app on a domain whose template was
# deliberately changed (e.g. reverted to keep an original static/SSI/PHP site working). Set
# LAZYSITE_APPLY_TEMPLATE=1 to force.
sub deploy_template {

# n975: A DOMAIN `remove` TOOK LAZYSITE OFF IS PUT BACK ON. `remove` leaves the engine in the
# docroot and a record in $REMOVED_DIR; a deploy that finds an install marker, no registry entry
# and that record does what a first deploy does: it notes the templates, writes the entry,
# switches the templates, and the pool follows. The docroot's content and engine are kept (the
# install mode stays `upgrade`). No entry and no record is a site deployed before the registry
# existed: it is deployed as it always was, with no template switch and no entry.
    $NOT_ON = ( -f "$LZ/.install-state.json" && !-e "$REGISTRY_DIR/$DOMAIN" && -e "$REMOVED_DIR/$DOMAIN" ) ? 1 : 0;
    print "==> $DOMAIN: lazysite was removed from it (the engine is in the docroot, no registry entry), so it is put back on\n"
        if $NOT_ON;
    if ( length( $ENV{LAZYSITE_APPLY_TEMPLATE} // '' ) || !-f "$LZ/.install-state.json" || $NOT_ON ) {
        print "==> applying lazysite-app web template (first-time setup)\n";

     # F1: the template, and the hook that makes extensions/ and tools/ in the 0551 domain
     # root, go into Hestia first; without them Hestia refuses the change, or applies a
     # template that does none of its work.
        deploy_refresh_templates( "$TPL_BASE/apache2/php-fpm", 'lazysite-app', qw(tpl stpl sh) ) or exit 1;
        note_prior_templates();
        _need( sh_status( "$HESTIA/bin/v-change-web-domain-tpl", $U, $DOMAIN, 'lazysite-app', 'yes' ) );
        apply_proxy_template();
    }
    else {
        print "==> existing lazysite install - leaving the Hestia web template unchanged\n";
        print "    (set LAZYSITE_APPLY_TEMPLATE=1 to re-apply lazysite-app + rebuild the vhost)\n";
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh (lines 767-788)
# A previous install.pl run directly as root can leave the install targets owned by root, which
# the user-run install.pl below then cannot overwrite ("Permission denied", failed upgrade).
# This runs as root, so make the domain user own everything install.pl writes BEFORE running
# it: the docroot, the cgi-bin, and the sibling lib/ extensions/ tools/ trees. SM1142 (R4):
# extensions/ is made HERE, on every run - an existing site never has the web template
# re-applied, and the 0551 domain root stops the site user creating it. A moved engine tree is
# written by install.pl too, so it is on the list; and the directory the extensions were called
# before the rename, which install.pl moves the files out of, must be the site user's to move
# them. (The sibling names are spelled as `add` spells them, a loop over names, not a path
# this tool resolves: it is core-only and loads no Lazysite module.)
sub deploy_ownership {
    print "==> normalising ownership to $U:$WEB_GROUP (so the user-run install can write)\n";
    _need( sh_status( 'mkdir', '-p', "$DOM/$_" ) ) for qw(extensions);
    for my $tgt ( $DOC, $LZ, $CGI, map { "$DOM/$_" } qw(lib extensions tools) ) {
        sh_status_quiet( 'chown', '-R', "$U:$WEB_GROUP", $tgt ) if -e $tgt;
    }

    # old-name: begin (SM1142, the deploy names the directory the upgrade empties)
    $OLD_EXT = "$DOM/plugins";

    # old-name: end
    sh_status_quiet( 'chown', '-R', "$U:$WEB_GROUP", $OLD_EXT ) if -d $OLD_EXT;
    return 1;
}

# port of lazysite-hestia-deploy.sh (lines 790-855)
# SM892: DECLARE WHICH OF THE TWO THIS IS. install.pl no longer infers it, and this already
# knows the answer - the state file is the same fact the installer used to read for itself.
# SM1220 (#356): install.pl's own health check is left out (--health-check-by-caller): as the
# site user it cannot read the web server group's private store, so the final check below,
# which runs as root after the permission pass, is the deploy's one verdict. SM1285 (ruling
# 33): a new site gets no starter pages unless LAZYSITE_STARTER=1 asks. Exit 3 from install.pl
# is the site's update channel refusing the build (a deliberate no-op, this exits 4); its 4 is
# "installed, and not serviceable" (SM933), which is not this deploy's 4 - the files ARE
# installed, so the rest runs, and the final check decides (exit 5 if it still fails).
sub deploy_install {
    $MODE = -f "$LZ/.install-state.json" ? 'upgrade' : 'provision';
    print "==> install.pl --mode $MODE (as $U)\n";
    my @starter = ( $MODE eq 'provision' && ( $ENV{LAZYSITE_STARTER} // '' ) eq '1' ) ? ('--starter') : ();
    my $irc = sh_status( 'sudo', '-u', $U, 'perl', "$STAGE/install.pl", '--mode', $MODE, '--docroot', $DOC, '--cgibin', $CGI,
        '--health-check-by-caller', @FORCE_ARGS, @starter );
    if ( $irc == 3 ) {
        print "==> upgrade SKIPPED: this site is on the 'stable' update channel and this\n";
        print "    release is an 'edge' build. Nothing changed (logged in the site audit).\n";
        exit 4;
    }
    elsif ( $irc == 4 ) {

# SM1205: A PROGRESS LINE, NOT A FINDING (the updater's findings report keys on lines
# that begin WARN). One line, no level marker; the final check below says what became of it.
        $INSTALL_UNSERVICEABLE = 1;
        print "==> install.pl's own health check named a failure before the permission pass and the repair (exit 4); the final check below decides\n";
    }
    elsif ( $irc != 0 ) {
        print {*STDERR} "ERROR: install failed (exit $irc)\n";
        exit $irc;
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh (lines 846-866)
# SM1142: the old directory, emptied by the install's extensions-rename, is removed only when
# empty. Then verify the installed code actually matches the release before trusting the
# stamped version: it catches a partial/stale deploy instead of letting it pass silently.
sub deploy_verify {
    if ( -d $OLD_EXT ) {
        if ( rmdir $OLD_EXT ) {
            print "==> removed the emptied $OLD_EXT (SM1142)\n";
        }
        else {
            print "==> $OLD_EXT is not empty - left in place; nothing reads it (see the install summary above)\n";
        }
    }
    print "==> verifying installed code matches the release manifest\n";
    if ( sh_status( 'sudo', '-u', $U, 'perl', "$STAGE/install.pl", '--verify', '--docroot', $DOC, '--cgibin', $CGI ) != 0 ) {
        print {*STDERR} "ERROR: post-deploy verification FAILED - installed code does not match the\n";
        print {*STDERR} "       release, so the reported version would not reflect the running code.\n";
        print {*STDERR} "       Check permissions / a stale cgi-bin copy, then re-run the deploy.\n";
        exit 1;
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh (lines 878-911)
# The permission pass. The compiled-template cache is regenerated on demand and mirrors
# absolute paths in deeply-nested directories, so it is dropped first to keep the sweep fast.
# chown -RP recurses without following symlinks; the batched `find -exec ... +` is one chmod
# per many paths, not one per file. A moved engine tree is not under $DOC, so it gets the same
# pass on its own. SM1518: below auth/ and forms/ a directory is the site's and the pool's, and
# no one else's; secrets are 660, readable by the web server group only.
sub deploy_permissions {
    print "==> permissions (CGI runs as www-data)\n";
    sh_status_quiet( 'rm', '-rf', "$LZ/cache/tt" );
    for my $tree ( $DOC, ( $LZ eq "$DOC-lazysite" ? ($LZ) : () ) ) {
        _need( sh_status( 'chown', '-RP', "$U:$WEB_GROUP", $tree ) );
        _need( sh_status( 'find', $tree, '-type', 'd', '-exec', 'chmod', '2775', '{}', '+' ) );
        _need( sh_status( 'find', $tree, '-type', 'f', '-exec', 'chmod', '664', '{}', '+' ) );
    }
    print "    permissions set\n";
    _need( sh_status( 'chmod', '2770', "$LZ/auth" ) )  if -d "$LZ/auth";
    _need( sh_status( 'chmod', '2770', "$LZ/forms" ) ) if -d "$LZ/forms";
    for my $sd ( "$LZ/auth", "$LZ/forms" ) {
        _need( sh_status( 'find', $sd, '-type', 'd', '-exec', 'chmod', '2770', '{}', '+' ) ) if -d $sd;
    }
    for my $sec (qw(auth/.secret forms/.secret manager/.csrf-secret auth/oauth.json auth/user-settings.json)) {
        _need( sh_status( 'chmod', '660', "$LZ/$sec" ) ) if -f "$LZ/$sec";
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh (lines 913-926)
# Optional: reload nginx after an upgrade. nginx serves the static manager assets directly and,
# IF open_file_cache is enabled, can briefly serve a stale size for a just-rewritten file. It is
# off by default in nginx and self-heals when on, so this is opt-in (LAZYSITE_RELOAD_NGINX=1).
sub deploy_reload_nginx {
    return 1 unless length( $ENV{LAZYSITE_RELOAD_NGINX} // '' ) && _command_v('systemctl');
    print "==> reloading nginx (LAZYSITE_RELOAD_NGINX set)\n";
    sh_status_quiet( 'systemctl', 'reload', 'nginx' ) == 0
        or sh_status_quiet( 'systemctl', 'reload-or-restart', 'nginx' ) == 0
        or print "  (could not reload nginx automatically - run: systemctl reload nginx)\n";
    return 1;
}

# port of lazysite-hestia-deploy.sh (lines 928-975)
# index.html is handled by the template hook: it clears only an index.html that was rendered
# from a PRE-EXISTING index.md - never real content - so lazysite can overlay an existing
# static site safely. A site with no accounts is a coherent state, not a half-built one (SM864):
# the deploy says so and prints the command; it runs no bootstrap, because setup-sysop REQUIRES
# a username and a deploy cannot know who the first person is.
sub deploy_notes {
    print "\n";
    print "Deployed lazysite to $DOMAIN.\n";
    if ( -f "$DOC/index.html" && -f "$DOC/index.md" ) {
        print "Note: the homepage ('/') must route through the processor so the manager\n";
        print "bar shows on it. The current lazysite web template does this (index.html\n";
        print "is no longer a DirectoryIndex). If '/' shows no manager bar while other\n";
        print "pages do, this vhost is on an OLDER template - re-apply it:\n";
        print "    v-rebuild-web-domain $U $DOMAIN\n";

    # SM1236: a rebuild resets the docroot permissions (SM270); the repair puts them back.
        print "    $LZS_CLI repair --domain $DOMAIN\n";
    }
    if ( !-f "$LZ/auth/groups-settings.json" && !length $SYSOP ) {
        print "==> no accounts on this site yet - that is expected on a first deploy\n";
        print "    Create the first sysop when the person is ready to collect their link:\n";
        print "      sudo -u $U perl $DOM/tools/lazysite-users.pl \\\n";
        print "           --docroot $DOC setup-sysop --user <name>\n";
        print "    It issues a single-use link for them to set their own password, so no\n";
        print "    password is chosen for them or sent to them. There is no default login.\n";
        print "    Or rerun this deploy with --sysop NAME, which does the same and prints the link:\n";
        print "      $DEPLOY_PROG $U $DOMAIN" . ( length( $STAGE_ARG // '' ) ? " $STAGE_ARG" : '' ) . " --sysop <name>\n";
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh (lines 977-1080)
# SM757: THE PERSISTENT RUNTIME, PROVISIONED HERE, EVERY TIME. The host half of the daemon's two
# switches is done on every deploy and upgrade, automatically, and never by hand:
#   - /etc/lazysite/daemon/<domain>.conf names the docroot, the unix user the request path
#     writes as (SM760: the pool's USER=, else the CGI's) and ENGINE=<domain root>, so the
#     runtime runs the SITE's own tools/ and lib/;
#   - the TIMER is enabled: it starts the service every five minutes while the service is not
#     running, so a sysop enabling the extension in the manager - which has no root - is
#     picked up within five minutes;
#   - a runtime that is RUNNING is restarted, so an upgrade takes effect the way a pool
#     restart does, without anybody remembering to.
# The extension stays the site's switch. Nothing here writes into the site tree. THE DEB DIFFERS
# in one respect: the script installs the lazysited@ service and timer units into
# /etc/systemd/system from the release; the deb package ships them in /usr/lib/systemd/system,
# so none is installed here and no daemon-reload follows. The pool is settled FIRST, so the
# runtime conf reads the pool conf's USER= as it now stands; a pool that cannot serve is a WARN
# line and the site stays on lazysite-app (until ruling 356's commit, it is never a failed deploy).
# N141-05: a pool this deploy does not manage (a site on another template) is restarted here
# when it is running, since a pooled worker holds the engine it loaded at start.
sub deploy_runtime {
    my $run = length( $ENV{LAZYSITE_SYSTEMD_RUN_DIR} // '' ) ? $ENV{LAZYSITE_SYSTEMD_RUN_DIR} : '/run/systemd/system';
    if ( !( _command_v('systemctl') && -d $run ) ) {
        print "==> persistent runtime: no systemd on this host - not provisioned (the daemon extension will report it)\n";
        return 1;
    }
    pool_sync();
    print "==> persistent runtime (SM757): conf, unit, timer\n";
    require File::Path;
    File::Path::make_path($DAEMON_DIR);
    my $dconf = daemon_conf_path($DOMAIN);
    my $dtmp  = "$dconf.tmp.$$";
    my $runtime_user = length( $ENV{LAZYSITE_CGI_USER} // '' ) ? $ENV{LAZYSITE_CGI_USER} : $WEB_USER;
    my $pconf = pool_conf();
    if ( -f $pconf && open my $pf, '<', $pconf ) {
        while ( my $line = <$pf> ) {
            chomp $line;
            next unless $line =~ s/^USER=//;
            $runtime_user = $line if length $line;
            last;
        }
        close $pf;
    }
    open my $fh, '>', $dtmp or fail("write $dtmp: $!");
    print {$fh} "# lazysite persistent runtime for $DOMAIN - written by $DEPLOY_PROG\n";
    print {$fh} "# (deb flow) on every deploy; consumed by lazysited\@.service.\n";
    print {$fh} "DOCROOT=$DOC\n";
    print {$fh} "USER=$runtime_user\n";
    print {$fh} "ENGINE=$DOM\n";
    close $fh or fail("close $dtmp: $!");
    rename $dtmp, $dconf or fail("rename $dtmp -> $dconf: $!");
    sh_status_quiet( 'systemctl', 'enable', '--now', "lazysited\@$DOMAIN.timer" ) == 0
        or print "  (could not enable lazysited\@$DOMAIN.timer - run: systemctl enable --now lazysited\@$DOMAIN.timer)\n";
    if ( sh_status( 'systemctl', 'is-active', '--quiet', "lazysited\@$DOMAIN.service" ) == 0 ) {
        if ( sh_status( 'systemctl', 'restart', "lazysited\@$DOMAIN.service" ) == 0 ) { print "    runtime restarted on the new release\n" }
        else { print "  (could not restart lazysited\@$DOMAIN - run: systemctl restart lazysited\@$DOMAIN)\n" }
    }
    else {
        print "    runtime provisioned; it starts within five minutes of the daemon extension being enabled\n";
    }
    if ( $POOL_HANDLED != 1
        && sh_status_quiet( 'systemctl', 'list-unit-files', 'lazysite@*.service' ) == 0
        && sh_status( 'systemctl', 'is-active', '--quiet', "lazysite\@$DOMAIN.service" ) == 0 )
    {
        if ( sh_status( 'systemctl', 'restart', "lazysite\@$DOMAIN.service" ) == 0 ) { print "    FastCGI pool restarted on the new release\n" }
        else { print "  (could not restart lazysite\@$DOMAIN - run: systemctl restart lazysite\@$DOMAIN)\n" }
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh (lines 1082-1104)
# Run as root with --fix so it can repair both modes and ownership if anything is still off.
# Q16f: ITS VERDICT IS THIS DEPLOY'S. The check exits non-zero only on a FAIL left in the
# post-fix tree - SM933's "not serviceable" - and that is exit 5, distinct from the channel
# skip (4) and a failed install (anything else), so the updater reports it as a site that
# needs a human.
sub deploy_check {
    print "==> verifying install (permissions + health, auto-repair)\n";
    my $chk = sh_status( 'perl', "$DOM/tools/lazysite-check.pl", '--docroot', $DOC, '--cgibin', $CGI, '--fix' );
    if ( $chk != 0 ) {
        print {*STDERR} "NOT SERVICEABLE: $DOMAIN installed, and its health check still names a failure\n";
        print {*STDERR} "  after the repair (see above). Run: " . ( length( $LZS_CLI // '' ) ? $LZS_CLI : 'lazysite' ) . " check --domain $DOMAIN\n";
        exit 5;
    }
    if ($INSTALL_UNSERVICEABLE) {
        print "==> the install-time health check failure was cleared by the permission pass and the repair; the final check passes\n";
    }
    return 1;
}

# port of lazysite-hestia-deploy.sh (lines 724-1112): the deploy, composed in the script's order.
# Returns the exit status (0 installed and serviceable; 1 the install or its verification
# failed; 2 a mistake in the invocation; 4 skipped by the site's update channel; 5 installed
# and not serviceable, a human is needed); the steps exit for the others as the script does.
sub cmd_deploy {
    $| = 1;
    deploy_args(@ARGV);
    deploy_require_root();
    deploy_release();
    $HESTIA = length( $ENV{LAZYSITE_HESTIA} // '' ) ? $ENV{LAZYSITE_HESTIA} : '/usr/local/hestia';
    $DOM = "$HOME_BASE/$U/web/$DOMAIN";
    $DOC = "$DOM/public_html";
    $CGI = "$DOM/cgi-bin";

# n808: the user is Hestia's, asked before the docroot is looked for or anything is touched.
    check_hestia_user();
    if ( !-d $DOC ) {
        print {*STDERR} "$DEPLOY_PROG: no docroot at $DOC\n";
        exit 1;
    }
    $LZ = lazysite_dir($DOC);
    deploy_channel_check();
    deploy_template();
    deploy_ownership();
    deploy_install();
    deploy_verify();
    write_install_origin();

    # n807: a first-time deploy finishes a working site: its address, its channel, its
    # registry entry. Before the permission pass, so the pass covers what they wrote.
    if ( $MODE eq 'provision' ) {
        set_site_url();
        set_site_channel();
        write_registry();
    }
    elsif ($NOT_ON) {
        my $ch = ''; # n975: put back on: the entry only (the site's address and channel are in its own conf)
        if ( open my $fh, '<', "$LZ/lazysite.conf" ) {
            while ( my $line = <$fh> ) {
                chomp $line;
                next unless $line =~ s/^update_channel:\s*//;
                $ch = $line;
                last;
            }
            close $fh;
        }
        $ch      = ''  unless $ch =~ /\A(?:edge|beta|stable|certified)\z/;
        $CHANNEL = $ch unless length( $CHANNEL // '' );
        write_registry();
    }

    # n975: the entry is written, so the record of the removal has done its work.
    unlink "$REMOVED_DIR/$DOMAIN" if $NOT_ON && -e "$REGISTRY_DIR/$DOMAIN";
    deploy_permissions();
    deploy_reload_nginx();
    deploy_notes();
    deploy_runtime();
    deploy_check();

    # n807: the first operator, once the site is known to be serviceable.
    my $sysop_rc = 0;
    if ( length $SYSOP ) { run_setup_sysop() or $sysop_rc = 1 }
    print_summary();

# SM1540 (ruling 356): the site is serviceable, on lazysite-app, but the pool it was meant to
# be on did not start: that is a failed deploy, and says so by its status (6; the summary
# says why). A failed first operator's status (1) gives way to it.
    return 6 if $POOL_FAILED;
    return $sysop_rc;
}

# F1 (n945, SM1540): THE DEPLOY PUTS THE TEMPLATES IT APPLIES INTO HESTIA FIRST.
#
# The n945 lab proof: on a host where Hestia had no lazysite-app template, the deploy failed at
# `v-change-web-domain-tpl ... lazysite-app` and nothing said why; the deb ships the templates under
# /usr/share/lazysite-hestia/templates and leaves it to the operator to copy them after every
# upgrade (README.Debian), and its package had no lazysite-app at all. Before a template is
# applied, it is now copied into Hestia's template directory by the rule the updater uses
# (lazysite-hestia-update-all.sh refresh_template): a template Hestia lacks is installed, one that
# differs from the release's is replaced, and the old copy is kept beside it as NAME.EXT.bak-STAMP.
# lazysite-app and lazysite-proxy are copied here; lazysite-fcgi has its own copy step,
# pool_install_templates, which is older, runs before the pool is switched on, and keeps a copy of
# a NEWER revision. The release's copies are read from $TPL_SRC_DIR.

# port of lazysite-hestia-update-all.sh refresh_template (line 395)
# SM1196: HESTIA'S INSTALLED COPY OF A TEMPLATE FOLLOWS THE RELEASE. refresh_template DIR NAME
# EXT... compares each NAME.EXT of the release ($TPL_SRC_DIR; the script's TPL_SRC) with Hestia's
# copy in DIR and replaces it when it differs, the old one kept beside it as NAME.EXT.bak-STAMP
# ($TPL_STAMP, or now when it is empty); a template Hestia has no copy of is installed only when
# $TPL_NEW is 1 (--templates and its kin: a host that never copied the cgi/fcgi templates is not
# given them by a rollout). Prints "    installed: PATH" or "    refreshed: PATH (differed from the
# release; old copy kept as BAK)" for each, and a FAILURE line for one it could not back up or
# write (counted in $TPL_FAILURES); a name it replaced is added to @TPL_CHANGED. A file the
# release does not have is skipped. Like the shell function it always succeeds: what failed is
# in $TPL_FAILURES. The deploy (F1) sets $TPL_NEW itself, since it wants a template installed.
sub refresh_template {
    my ( $dir, $name, @exts ) = @_;
    require POSIX;
    require File::Copy;
    my $stamp = length( $TPL_STAMP // '' ) ? $TPL_STAMP : POSIX::strftime( '%Y%m%d%H%M%S', localtime );
    for my $ext (@exts) {
        my $s = "$TPL_SRC_DIR/$name.$ext";
        my $t = "$dir/$name.$ext";
        next unless -f $s;
        if ( !-f $t ) {
            next unless ( $TPL_NEW // 0 ) eq '1';
        }
        elsif ( File::Compare::compare( $s, $t ) == 0 ) {
            next;
        }
        my $tmp  = "$t.tmp-$$";
        my $mode = $ext eq 'sh' ? 0755 : 0644;
        my $bak  = '';
        if ( -f $t ) {
            $bak = "$t.bak-$stamp";
            if ( sh_status_quiet( 'cp', '-p', $t, $bak ) != 0 ) {
                print "FAILURE: could not back up $t to $bak - the template was NOT refreshed; copy $s over it by hand, then rebuild the domains on it\n";
                $TPL_FAILURES = ( $TPL_FAILURES // 0 ) + 1;
                next;
            }
        }
        if ( File::Copy::copy( $s, $tmp ) && chmod( $mode, $tmp ) && rename( $tmp, $t ) ) {
            print length $bak
                ? "    refreshed: $t (differed from the release; old copy kept as $bak)\n"
                : "    installed: $t\n";
            push @TPL_CHANGED, $name unless in_list( $name, @TPL_CHANGED );
        }
        else {
            unlink $tmp;
            unlink $bak if length $bak;
            print "FAILURE: could not write $t - the template was NOT refreshed, so a rebuild renders the old one; copy $s over it by hand, then rebuild the domains on it\n";
            $TPL_FAILURES = ( $TPL_FAILURES // 0 ) + 1;
        }
    }
    return 1;
}

# refresh_template for a template the deploy cannot go on without (lazysite-app): Hestia must have
# the directory, and the release every file; either missing is a FAILURE line and false, and so
# is a refresh that did not take (the sub counts those in $TPL_FAILURES).
sub deploy_refresh_templates {
    my ( $dir, $name, @exts ) = @_;
    if ( !-d $dir ) {
        print "FAILURE: Hestia has no $dir to put the $name template in - is this a Hestia host?\n";
        return 0;
    }
    for my $ext (@exts) {
        next if -f "$TPL_SRC_DIR/$name.$ext";
        print "FAILURE: the release has no $TPL_SRC_DIR/$name.$ext, so $name cannot be put into Hestia (is lazysite-hestia installed in full?)\n";
        return 0;
    }
    local $TPL_NEW = 1;
    my $before = $TPL_FAILURES // 0;
    refresh_template( $dir, $name, @exts );
    return ( $TPL_FAILURES // 0 ) == $before ? 1 : 0;
}

# SM1540, ruling 356: A POOL THAT DOES NOT START IS A FAILED DEPLOY, AND SAYS WHY. (The same
# change is made to the tarball script in the same commit: the three subs below are the script's
# perl_module_package, pool_processor_compiles and pool_journal.)

# perl_module_package MODULE: the Debian package of a perl module, by the Debian convention
# (Foo::Bar is libfoo-bar-perl), with the few names that do not follow it. A name apt does not
# know is for the operator to look up (apt-file search Foo/Bar.pm).
sub perl_module_package {
    my ($m) = @_;
    return 'libwww-perl'         if $m eq 'LWP' || $m =~ /\ALWP::/;
    return 'libdbd-sqlite3-perl' if $m eq 'DBD::SQLite';
    ( my $p = $m ) =~ s/::/-/g;
    return 'lib' . lc($p) . '-perl';
}

# THE SITE'S OWN PROCESSOR MUST COMPILE, AS THE SITE USER, BEFORE A POOL IS STARTED. A pool whose
# workers crash-loop on a module the host lacks (n945: the check named one module, FCGI, and the
# site went on CGI with one WARN and a deploy that "succeeded") is found here, by compiling the
# processor the pool will run - perl -c loads every module it needs - and naming the first one
# that is missing, with its package. Any other compile error is quoted. Sets $POOL_WHY.
sub pool_processor_compiles {
    my $proc = "$CGI/lazysite-processor.pl";
    my ( $out, $rc ) = sh_capture( 'sudo', '-u', $U, 'perl', '-c', $proc );
    return 1 if $rc == 0;
    my ($mod) = $out =~ /^Can't locate (\S*)\.pm in \@INC/m;
    if ( defined $mod && length $mod ) {
        $mod =~ s{/}{::}g;
        $POOL_WHY = "the site's own processor does not compile as $U: the perl module $mod is missing (apt install " . perl_module_package($mod) . ')';
    }
    else {
        my ($first) = split /\n/, $out, 2;
        $POOL_WHY = "the site's own processor does not compile as $U (" . ( $first // '' ) . ')';
    }
    return 0;
}

# THE POOL'S UNIT SAYS WHY IT DID NOT ANSWER: its last ten journal lines go into $POOL_JOURNAL,
# for pool_fail to quote.
sub pool_journal {
    $POOL_JOURNAL = '';
    if ( _command_v('journalctl') ) {
        my ($out) = sh_capture( 'journalctl', '-u', "lazysite\@$DOMAIN.service", '-n', '10', '--no-pager', '-o', 'cat' );
        my @l = split /\n/, $out;
        @l = @l[ -10 .. -1 ] if @l > 10;
        $POOL_JOURNAL = join "\n", @l;
    }
    else {
        $POOL_JOURNAL = '(journalctl is not on this host)';
    }
    return 1;
}

# (the deploy ports end here)

# ---------- rollout: the port of lazysite-hestia-update-all.sh (n960, SM1540 step 3) ----------
#
# `rollout` is the host-wide update: every lazysite site on the host, from the release this
# package ships. Each sub below has the name of the shell function it ports, the same inputs,
# the same decisions and the same output lines (ruling 358); t/tools/881-889 run each against
# the script's own function on one fixture.

# port of lazysite-hestia-update-all.sh in_list (line 231)
# in_list WORD LIST... - succeeds (true) when WORD is one of LIST.
sub in_list {
    my ( $x, @list ) = @_;
    for my $e (@list) { return 1 if $e eq $x }
    return 0;
}

# port of lazysite-hestia-update-all.sh engine_state (line 248)
# SM850: where the engine tree is, as the ENGINE column says it: inside, outside (migrated),
# BOTH - a half-finished migration, always a fault - or none. Returns the word.
sub engine_state {
    my ($d) = @_;
    $d =~ s{/+\z}{};
    my $in  = -d "$d/lazysite" ? 1 : 0;
    my $out = -d "$d-lazysite" ? 1 : 0;
    return 'inside'  if $in  && !$out;
    return 'outside' if !$in && $out;
    return 'BOTH'    if $in  && $out;
    return 'none';
}

# port of lazysite-hestia-update-all.sh template_rev (line 262)
# The template revision a file carries (`# lazysite-template-rev: X`), or ''. The same rule as
# the deploy's pool_tpl_rev and the vhost library's lzs_vhost_rev (the shell states it three
# times), so the one sub answers for all three.
sub template_rev { return pool_tpl_rev(@_) }

# The places the updater reads Hestia's registry from, and the release's own CLI (set by
# `rollout`; a test sets them).
our ( $USERS_DIR, $LZS );

# port of lazysite-hestia-update-all.sh domain_uses_template (line 434)
# domain_uses_template USER DOMAIN NAME - true when Hestia's registry has the domain on web
# template NAME or on proxy template NAME. (Ported ahead of vhost_state, which asks it.) As in
# the shell, a line counts when DOMAIN='DOMAIN' is followed somewhere by TPL='NAME' (which a
# PROXY_TPL='NAME' also holds), and a last line with no newline is not read.
sub domain_uses_template {
    my ( $u, $d, $name ) = @_;
    my $wc = "$USERS_DIR/$u/web.conf";
    return 0 unless -f $wc;
    open my $fh, '<', $wc or return 0;
    while ( my $line = <$fh> ) {
        last unless $line =~ s/\n\z//;
        return 1 if $line =~ /DOMAIN='\Q$d\E'.*TPL='\Q$name\E'/;
    }
    return 0;
}

# The revisions of the release's templates, read once by `rollout` (the web template, the
# pooled site's, the nginx proxy's).
our ( $STAGED_REV, $STAGED_REV_FCGI, $STAGED_REV_PROXY );

# port of lazysite-hestia-update-all.sh vhost_state (line 280)
# The VHOST column: is the vhost Hestia RENDERED for this domain from the template revision this
# release ships? current | rebuild | - (SM1510: the definition is lzs_vhost_verdict). A site on
# lazysite-fcgi (Hestia's registry, read each time) has Apache files from lazysite-fcgi,
# another site's from lazysite-app; its nginx files are lazysite-proxy's.
sub vhost_state {
    my ( $u, $d ) = @_;
    my $web = $STAGED_REV;
    $web = $STAGED_REV_FCGI if domain_uses_template( $u, $d, 'lazysite-fcgi' );
    return lzs_vhost_verdict( "$HOME_BASE/$u/conf/web/$d", $web, $STAGED_REV_PROXY );
}

# port of lazysite-hestia-update-all.sh vhost_xff_state (line 299)
# SM1194: DOES THE RENDERED NGINX VHOST APPEND TO, OR PASS THROUGH, THE CLIENT'S
# X-Forwarded-For? Before SM929 the proxy template set none, so nginx handed the client's own
# header to the engine unchanged; since SM929 it sets $proxy_add_x_forwarded_for, which
# APPENDS the real peer. The engine reads the chain from the right, so an appended header is
# safe and a passed-through one is whatever the visitor typed.
#   appends  every lazysite-rendered nginx file sets it from the peer
#   passes   one has no (uncommented) X-Forwarded-For line, or sets it to the client's own header
#   -        no lazysite-rendered nginx file (Apache appends it itself)
# A file counts only when it carries the lazysite marker, as in vhost_state.
sub vhost_xff_state {
    my ( $u, $d ) = @_;
    my $dir = "$HOME_BASE/$u/conf/web/$d";
    my ( $seen, $bad ) = ( 0, 0 );
    for my $f ( "$dir/nginx.ssl.conf", "$dir/nginx.conf" ) {
        next unless -f $f;
        next unless length template_rev($f);
        $seen = 1;
        my $ok = 0;
        if ( open my $fh, '<', $f ) {
            while ( my $line = <$fh> ) {
                chomp $line;
                next unless $line =~ /^\s*proxy_set_header\s+X-Forwarded-For\s/;
                if ( index( $line, '$http_x_forwarded_for' ) >= 0 ) {
                    $ok = 0;
                    last;
                }
                $ok = 1 if index( $line, '$proxy_add_x_forwarded_for' ) >= 0 || index( $line, '$remote_addr' ) >= 0;
            }
            close $fh;
        }
        $bad = 1 unless $ok == 1;
    }
    return '-' unless $seen;
    return $bad ? 'passes' : 'appends';
}

# port of lazysite-hestia-update-all.sh site_trust_kind (line 323)
# How does the site's lazysite.conf trust a front end's X-Forwarded-For?
# none | default (absent or empty: the private ranges) | list. Argument: the site's docroot.
sub site_trust_kind {
    my ($doc) = @_;
    my $conf = lazysite_dir($doc) . '/lazysite.conf';
    return 'default' unless -f $conf;
    my $v = '';
    if ( open my $fh, '<', $conf ) {
        while ( my $line = <$fh> ) {
            chomp $line;
            $v = $1 if $line =~ /^trusted_proxies\s*:\s*(.*\S)\s*$/;
        }
        close $fh;
    }
    return 'default' unless length $v;
    return 'none' if $v eq 'none';
    return 'list';
}

# port of lazysite-hestia-update-all.sh cli_cmd (line 509)
# SM1236: THE COMMAND THAT RUNS ON THIS HOST. Every hint said `lazysite ...`, and the tarball
# puts no `lazysite` on PATH (the .deb does). So a hint names `lazysite` when it is there and
# the release's own CLI by path otherwise, which runs from any directory. Returns the words.
# (Ported ahead of xff_fix_words and rebuild_hint, which name it.)
sub cli_cmd {
    return 'lazysite' if _command_v('lazysite');
    return 'perl ' . ( length( $LZS // '' ) ? $LZS : 'tools/lazysite-cli.pl' );
}

# Whether this run was given --rebuild-exposed, which changes what a finding says to do.
our $DO_REBUILD_EXPOSED;

# port of lazysite-hestia-update-all.sh xff_fix_words (line 349)
# SM1265: how the FAILURE says to fix it. Without --rebuild-exposed it names that flag first -
# the one that rebuilds only these sites, inside the run. With it, the site was rebuilt and still
# passes the header through, so the rebuild rendered an old template: the line says to look at
# Hestia's copy. Returns the words. (Ported ahead of xff_reason, which uses it.)
sub xff_fix_words {
    if ( ( $DO_REBUILD_EXPOSED // 0 ) eq '1' ) {
        return "this run rebuilt the vhost (--rebuild-exposed) and it still passes the header through, so Hestia's copy of lazysite-proxy is not the release's - compare it with the release's and rebuild again";
    }
    return 're-run with --rebuild-exposed, which rebuilds only the exposed sites before the deploy and repairs them (or --rebuild for every site, or v-rebuild-web-domain USER DOMAIN and then '
        . cli_cmd()
        . ' repair --domain DOMAIN, which puts back the permissions a rebuild resets)';
}

# port of lazysite-hestia-update-all.sh xff_reason (line 336)
# The words of the failure, without the site (the findings report groups by message and lists the
# sites itself). Argument: the trust kind. Returns the words.
sub xff_reason {
    my ($kind) = @_;
    my $why =
        $kind eq 'default'
        ? 'trusted_proxies is not set, so the private ranges are trusted by default'
        : 'trusted_proxies is set to a list';
    return "the front end passes the client's X-Forwarded-For through, so trusted_proxies lets any visitor choose their address ($why); fix: "
        . xff_fix_words()
        . ', then probe: a request with X-Forwarded-For: 192.0.2.55 must not be seen as 192.0.2.55; until then set trusted_proxies: none (do not remove the line - removing it restores the default trust)';
}

# port of lazysite-hestia-update-all.sh xff_exposure (line 362)
# xff_exposure USER DOMAIN DOCROOT - returns the FAILURE line (no newline) when this site trusts
# forwarded addresses behind a front end that passes them through, and undef otherwise (the
# shell prints nothing). Only `none` trusts nothing; absent and empty mean the private ranges
# (Lazysite::Util parse_trusted_proxies), which include the address of an ordinary front end.
sub xff_exposure {
    my ( $u, $d, $doc ) = @_;
    return undef unless vhost_xff_state( $u, $d ) eq 'passes';
    my $kind = site_trust_kind($doc);
    return undef if $kind eq 'none';
    return "FAILURE: $d: " . xff_reason($kind);
}

# port of lazysite-hestia-update-all.sh domains_on_template (line 448)
# domains_on_template NAME - every "user/domain" on this host that Hestia records as using
# template NAME (web or proxy), whatever its channel: a refreshed template reaches all of them at
# their next rebuild. Returns the list, in the order of the users' directories (sorted bytewise;
# the shell's glob sorts by the locale's collation, which is the same for the plain names Hestia
# allows).
sub domains_on_template {
    my ($name) = @_;
    require File::Glob;
    my @found;
    for my $wc ( sort( File::Glob::bsd_glob( "$USERS_DIR/*/web.conf", File::Glob::GLOB_NOSORT() ) ) ) {
        ( my $u = $wc ) =~ s{/web\.conf\z}{};
        $u =~ s{.*/}{};
        open my $fh, '<', $wc or next;
        while ( my $line = <$fh> ) {
            last unless $line =~ s/\n\z//;
            next unless index( $line, "TPL='$name'" ) >= 0;
            ( my $d = $line ) =~ s/\A.*?DOMAIN='//s;
            $d =~ s/'.*//s;
            push @found, "$u/$d" if length $d;
        }
        close $fh;
    }
    return @found;
}

# port of lazysite-hestia-update-all.sh check_verdict (line 464)
# The CHECK column: `lazysite check` for one site, after the rollout's repair - read-only - as
# clean, or its warning and failure counts ("?" when it printed no summary line). The lines behind
# the counts are the check's own report, one command away. Returns the words. The summary line is
# the last "N ok, N warning(s), N failure(s)" at the start of a line; its three numbers are read as
# the shell's `read -r ok w f` reads them, so a line with a count left empty reads as the shell does.
sub check_verdict {
    my ($d)    = @_;
    my ($out)  = sh_capture( 'perl', $LZS, 'check', '--domain', $d );
    my $counts = '';
    for my $line ( split /\n/, $out ) {
        $counts = "$1 $2 $3" if $line =~ /^([0-9]*) ok, ([0-9]*) warning\(s\), ([0-9]*) failure\(s\)/;
    }
    my @read = split ' ', $counts, 3;
    my ( $ok, $w, $f ) = map { $_ // '' } @read[ 0 .. 2 ];
    return '?' unless length $ok;
    return 'clean'   if $f eq '0' && $w eq '0';
    return "$w warn" if $f eq '0';
    return "$f FAIL, $w warn";
}

## no critic (ProhibitConstantPragma, RequireExtendedFormatting) - the rollout's constants (the verb is dispatched before a file-level initialiser runs) and its long regexes, ported as the script has them

# ENGINE and VHOST (N13-41, N13-43): where each site's engine tree is, and whether its rendered
# vhost carries this release's template. CHECK (N13-42): what `lazysite check` says of each site
# after the rollout. All three used to be steps an operator had to remember to run; the table
# answers them. The format is a constant, since the verb is dispatched before a file-level
# initialiser would run.
use constant TBL_FMT => "  %-42s %-12s %-9s %-9s %-8s %-8s %s\n";

# port of lazysite-hestia-update-all.sh table_head (line 497)
sub table_head { printf( TBL_FMT(), qw(DOMAIN USER VERSION CHANNEL ENGINE VHOST SCOPE) ); return 1 }

# port of lazysite-hestia-update-all.sh table_row (line 498)
# table_row DOMAIN USER VERSION CHANNEL ENGINE VHOST SCOPE. The script stops on a call with fewer
# than seven fields (its `set -u` meets the unbound argument) and no caller makes one; this pads a
# short call with empty fields, which the parity test leaves alone.
sub table_row {
    my @f = ( @_, ('') x 7 );
    printf( TBL_FMT(), @f[ 0 .. 6 ] );
    return 1;
}

use constant SUM_FMT => "  %-42s %-9s %-9s %-16s %-8s %s\n";

# port of lazysite-hestia-update-all.sh sum_head (line 501)
sub sum_head { printf( SUM_FMT(), qw(DOMAIN FROM TO CHECK VHOST RESULT) ); return 1 }

# port of lazysite-hestia-update-all.sh sum_row (line 502)
sub sum_row {
    my @f = ( @_, ('') x 6 );
    printf( SUM_FMT(), @f[ 0 .. 5 ] );
    return 1;
}

# port of lazysite-hestia-update-all.sh rebuild_hint (line 521)
# SM1236: A REBUILD IS FOLLOWED BY A REPAIR. v-rebuild-web-domain re-applies Hestia's own
# permissions (docroot 2751, lazysite/git 2775 - SM270), so a hint that sends an operator to it
# names the repair that puts them back. Argument: the lead-in. Returns the line (no newline).
sub rebuild_hint {
    my ($lead) = @_;
    return "$lead: v-rebuild-web-domain USER DOMAIN, then " . cli_cmd() . ' repair --domain DOMAIN (a rebuild resets the docroot permissions, SM270)';
}

# Where a finding that collapsed many paths keeps the full list (SM1235), and the findings file
# the rollout collects into. Not initialised here: the verb is dispatched before it would run.
our ( $FINDINGS_FULL, $FINDINGS_FILE );

# port of lazysite-hestia-update-all.sh group_findings (line 607)
# group_findings [HANDLE] - the lines of HANDLE (default STDIN) are label<TAB>message; the output
# is one record per distinct message: "[N] message" then "sites: a, b, c", N being the number of
# DISTINCT SITES. (The shell function runs a Perl program of its own over its stdin; this is that
# program.) SM889's residue: the site is the LAST WORD of the label, and a site is counted once
# per message whatever the phase; the records are ordered on input (by message, then site) and
# printed in that order. SM1235: A MESSAGE THAT DIFFERS ONLY BY A PATH IS ONE FINDING - each
# message is normalised before grouping (an absolute path, and a quoted name with a slash or an
# extension, become <path>; a leading log timestamp is dropped), and a group of more than one
# distinct message prints once: the count, the directories its paths are under per site, three
# examples, and the file holding the full list ($FINDINGS_FULL, written only when a group needs
# it). SM1478: THE ORDER OF A LISTED SET, AND A NUMBER IN A COUNT CLAUSE, ARE NOT PART OF THE
# MESSAGE; the numbers are kept per site and shown under the one message.
sub group_findings {
    my ($in) = @_;
    $in = \*STDIN unless defined $in;
    my $full = $FINDINGS_FULL // '';
    my ( %seen, %group, %sites );
    while ( my $line = <$in> ) {
        chomp $line;
        my ( $label, $msg ) = split /\t/, $line, 2;
        next unless defined $msg && length $msg;

        # "phase site" -> "site": the site is the LAST word of the label.
        my $site = ( split / /, $label )[-1] // $label;
        $msg =~ s/\A\[\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\] //;
        $msg =~ s{(\.[A-Za-z0-9]+(?:, \.[A-Za-z0-9]+)+)}{ join ', ', sort split /, /, $1 }ge;
        next if $seen{"$site\t$msg"}++;
        my @v;
        ( my $pkey = $msg ) =~ s{(^|[\s"(=\[])(/[^\s'",;()\[\]]*[^\s'",;()\[\].:])|'([^'\s]*/[^'\s]*|[^'\s/]+\.[A-Za-z0-9]{1,8})'}{
            defined $2 ? do { push @v, $2; "$1<path>" } : do { push @v, $3; "'<path>'" } }ge;
        my @c;
        ( my $key = $pkey ) =~ s{\b(\d+)(?= (?:ok\b|(?:[\w:.-]+ ){0,2}[\w:.-]*\(s\)|director(?:y|ies)\b|warnings?\b|failures?\b))}{ push @c, $1; 'N' }ge;
        push @{ $group{$key} }, [ $site, $msg, \@v, \@c, $pkey ];
        $sites{$key}{$site} = 1;
    }

    # The longest common directory of a set of paths ("" when none).
    my $under = sub {
        my @p = @_;
        return $p[0] if !grep { $_ ne $p[0] } @p;
        my $c = $p[0];
        for my $x (@p) { chop $c while length $c && index( $x, $c ) != 0 }
        $c =~ s{[^/]*\z}{};
        return $c;
    };
    for my $key ( sort keys %group ) {
        my @rows  = sort { $a->[0] cmp $b->[0] || $a->[1] cmp $b->[1] } @{ $group{$key} };
        my @names = sort keys %{ $sites{$key} };
        my $n     = scalar @names;
        my %ptuple = map { join( "\0", @{ $_->[2] } ) => 1 } @rows;
        my %ctuple = map { join( "\0", @{ $_->[3] } ) => 1 } @rows;
        if ( keys(%ptuple) == 1 ) {
            if ( keys(%ctuple) == 1 ) {
                printf "  [%d] %s\n      sites: %s\n", $n, $rows[0][1], join( ', ', @names );
                next;
            }

            # The same message with different numbers: one line, the numbers by site.
            my ( %by, @by );
            for my $r (@rows) {
                my $t = join '/', @{ $r->[3] };
                push @by, "$r->[0] $t" unless $by{ $r->[0] }{$t}++;
            }
            printf "  [%d] %s\n      sites: %s\n      the numbers (N, in order), by site: %s\n",
                $n, $key, join( ', ', @names ), join( '; ', @by );
            next;
        }
        printf "  [%d] %s\n", $n, ( keys(%ctuple) == 1 ? $rows[0][4] : $key );
        printf "      %d instance(s); the paths named are under:\n", scalar @rows;
        for my $s (@names) {
            my @mine  = grep { $_->[0] eq $s } @rows;
            my $slots = @{ $mine[0][2] };
            my @u;
            for my $i ( 0 .. $slots - 1 ) {
                my $d = $under->( map { $_->[2][$i] // '' } @mine );
                push @u, length $d ? $d : '(various)';
            }
            printf "        %s: %s\n", $s, join( ' | ', @u );
        }
        my ( %ex, @ex );
        for my $r (@rows) {
            my $e = $r->[2][0];
            next if !defined $e || $ex{$e}++;
            push @ex, $e;
            last if @ex == 3;
        }
        printf "      e.g. %s\n", join( ', ', @ex ) if @ex;
        if ( length $full && open my $fh, '>>', $full ) {
            print {$fh} "== $key\n";
            print {$fh} "$_->[0]\t$_->[1]\n" for @rows;
            close $fh;
            printf "      full list: %s\n", $full;
        }
        printf "      sites: %s\n", join( ', ', @names );
    }
    return 1;
}

# SM1457: THE ROLLOUT'S RECORD of each site's check findings, written and read in the site's own
# engine tree, beside .install-state.json (where install state lives; no other location), as the
# site's own user - never root, which would leave a root-owned file in a tree the CGI writes
# (SM139). (The script's ROLLOUT_RECORD, set above as_owner.)
use constant ROLLOUT_RECORD => '.rollout-check-findings';

# port of lazysite-hestia-update-all.sh as_owner (line 729)
# as_owner USER COMMAND... - run as the site's user (the SM139 principle): the command itself when
# it is that user already, `sudo -n -u USER` otherwise. Returns the command's status, as a shell
# would see it (0 is success).
sub as_owner {
    my ( $u, @cmd ) = @_;
    my $me = ( getpwuid($>) )[0];
    return sh_status(@cmd) if defined $me && $u eq $me;
    return sh_status( 'sudo', '-n', '-u', $u, @cmd );
}

# port of lazysite-hestia-update-all.sh split_findings (line 739)
# split_findings WORKDIR - sort the findings file ($FINDINGS_FILE) into WORKDIR: reported.tsv (the
# deploy's findings, label<TAB>message, causes collapsed), all.txt (every line, for the full
# list), stats (standing warnings, sites, sites with no record), content (the sites whose own
# content the check has things to say about) and rec/SITE (the record to write). WORKDIR/paths
# holds site<TAB>record<TAB>write. (The shell function runs a Perl program of its own; this is that
# program, and a failure of it is a false return, as the program's non-zero exit is.)
sub split_findings {
    my ($work) = @_;
    my $ok = eval { _split_findings( $work, $FINDINGS_FILE ); 1 };
    if ( !$ok ) {
        print {*STDERR} $@;
        return 0;
    }
    return 1;
}

sub _split_findings {
    my ( $work, $findings ) = @_;
    my $HEADER = '# lazysite rollout record: the check findings seen at the last rollout (SM1457)';
    my ( %path, %write );
    if ( open my $ph, '<', "$work/paths" ) {
        while ( my $l = <$ph> ) {
            chomp $l;
            my ( $d, $p, $w ) = split /\t/, $l;
            next unless defined $d && length $d;
            $path{$d}  = $p if defined $p && length $p;
            $write{$d} = 1  if $w;
        }
        close $ph;
    }

    # ( \%baseline | undef, $error ): no record is (undef, ''), a damaged one an error.
    my $read_record = sub {
        my ($p) = @_;
        return ( undef, '' ) unless defined $p && -e $p;
        open my $fh, '<', $p or return ( undef, "cannot read $p: $!" );
        my $first = <$fh>;
        chomp $first if defined $first;
        return ( undef, "$p does not start with its header line" ) unless defined $first && $first eq $HEADER;
        my %b;
        while ( my $l = <$fh> ) { chomp $l; $b{$l} = 1 if length $l }
        return ( \%b, '' );
    };
    my ( @reported, @all, %seen, %check, @check_order );
    open my $in, '<', $findings or die "$findings: $!";
    while ( my $line = <$in> ) {
        chomp $line;
        my ( $label, $msg ) = split /\t/, $line, 2;
        next unless defined $msg && length $msg;
        my $site = ( split / /, $label )[-1] // $label;
        $msg =~ s/\A\[\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\] //;
        my $is_check = $label =~ /\Acheck / ? 1 : 0;
        next if $seen{"$is_check\t$site\t$msg"}++;
        if ($is_check) {
            push @check_order,       $site unless $check{$site};
            push @{ $check{$site} }, $msg;
        }
        else {
            push @reported, [ $label, $msg ];
            push @all, [ $site, 'deploy', $msg ];
        }
    }
    close $in;
    my ( $standing, %standing_site, %norecord );
    for my $site ( sort @check_order ) {
        my @msgs = @{ $check{$site} };
        my ( $base, $err ) = $read_record->( $path{$site} );
        if ($err) {
            push @reported,
                [ $site,
                "the rollout's record of this site's check findings is damaged ($err) - its check findings are shown in full this time; remove the file and the next rollout starts a new baseline"
                ];
            for my $m (@msgs) {
                push @reported, [ "check $site", $m ];
                push @all, [ $site, 'changed', $m ];
            }
            next;
        }
        for my $m (@msgs) {
            if ( !$base || $base->{$m} ) {
                $standing++;
                $standing_site{$site} = 1;
                $norecord{$site}      = 1 unless $base;
                push @all, [ $site, 'standing', $m ];
            }
            else {
                push @reported, [ "check $site", $m ];
                push @all, [ $site, 'changed', $m ];
            }
        }
    }

    # The record for the next rollout: every check finding seen this time.
    mkdir "$work/rec";
    for my $site ( sort keys %write ) {
        open my $fh, '>', "$work/rec/$site" or die "$work/rec/$site: $!";
        print {$fh} "$HEADER\n";
        my %u;
        print {$fh} "$_\n" for grep { !$u{$_}++ } sort @{ $check{$site} || [] };
        close $fh;
    }

# ONE CAUSE, ONE FINDING (R2). A directory the upgrade could not read is named by several
# walks, each in its own words - the check's walks, the installer's address-profile walk, a
# move beneath it - and each is a line. They are one cause: the directory, its owner and the
# way out. The full list keeps every original line.
    my $dirs_named = sub {
        my ($msg) = @_;
        my @d;
        while ( $msg =~ /could not read \d+ director(?:y|ies) as \S+: (.*?) - (?:nothing|so) /g ) {
            my $list = $1;
            while ( $list =~ m{(/[^\s,()]+) \(([^()]*Permission denied[^()]*)\)}g ) { push @d, $1 }
        }
        push @d, $1 while $msg =~ /Can't opendir\((.*?)\): Permission denied/g;
        return @d;
    };

# SM1478: A SITE'S OWN CONTENT WARNINGS ARE NOT THE UPGRADE'S RESULT. The check's findings about
# a site's pages, accounts and settings - the same kind whether or not this rollout changed
# them - fold into ONE line naming the sites (lazysite check --domain D shows each). WHAT STAYS
# LISTED is declared, not guessed: UPGRADE_RE is what an upgrade finds (a refused or unreadable
# path, a probe result, a root that did not answer, a content history that failed, a failure)
# and always stays; CONTENT_RE is the known content warnings. A check line in neither is
# UNKNOWN and stays listed: a new kind of finding is never hidden by this. The full list keeps
# every line.
    my $UPGRADE_RE = qr/Permission denied|could not (?:read|move|run|write)|not writable|\brefus|\bNOT CONFIRMED|\bEXPOSED|SERVED ANONYMOUSLY|still being served|probe could not run|ACL PROBE|did not answer|ROUTING CHECK SKIPPED|content history|commit(?:s|ted)? (?:failed|did not)|\bFAIL(?:URE|ED)?\b|\[ *fail *\]|\bERROR\b|\[ *error *\]/i;
    my $CONTENT_RE = qr/have no description|have no title|share a title|account called|trusted_proxies|is not declared|names no domain|\| html|shadows? |names no icons/;
    my ( %content_site, @unfolded );
    for my $r (@reported) {
        if ( $r->[0] =~ /\Acheck / && $r->[1] !~ $UPGRADE_RE && $r->[1] =~ $CONTENT_RE ) {
            $content_site{ ( split / /, $r->[0] )[-1] } = 1;
            next;
        }
        push @unfolded, $r;
    }
    @reported = @unfolded;

    # The check that named a directory, in its own words, for the line below.
    my $what_of = sub {
        my ($msg) = @_;
        return '' unless $msg =~ /\A(?:\[ *\w+ *\] )?(?:the )?(.+?):? could not (?:read|move)\b/ && length $1 < 60;
        my $w = $1;
        return $w eq uc $w ? lc $w : $w;
    };
    my ( %cause, %by, @keep );
    for my $r (@reported) {
        my @d = $dirs_named->( $r->[1] );
        my $w = $what_of->( $r->[1] );
        my $s = ( split / /, $r->[0] )[-1];
        if (@d) {
            for my $d (@d) { $cause{$s}{$d} = 1; $by{$s}{$d}{$w} = 1 if length $w }
            next;
        }
        push @keep, $r;
    }
    my @rest;
    for my $r (@keep) {
        my $site = ( split / /, $r->[0] )[-1];
        my $w    = $what_of->( $r->[1] );
        if ( $r->[1] =~ /Permission denied/ ) {
            my @p = $r->[1] =~ m{(?:^|[\s"(=\[:'])(/[^\s'",;()\[\]]*[^\s'",;()\[\].:])}g;
            if (@p) {
                for my $p (@p) {
                    my ($cover) = grep { $p eq $_ || index( $p, "$_/" ) == 0 } sort keys %{ $cause{$site} || {} };
                    my $d = defined $cover ? $cover : -d $p ? $p : dirname($p);
                    $cause{$site}{$d} = 1;
                    $by{$site}{$d}{$w} = 1 if length $w;
                }
                next;
            }
        }
        push @rest, $r;
    }
    for my $site ( sort keys %cause ) {
        my @all_dirs = sort keys %{ $cause{$site} };
        my @dirs = grep { my $d = $_; !grep { $_ ne $d && index( $d, "$_/" ) == 0 } @all_dirs } @all_dirs;
        for my $d (@dirs) {
            my @st    = stat $d;
            my $owner = @st ? ( ( getpwuid $st[4] )[0] // "uid $st[4]" ) : undef;
            my %w;
            for my $x (@all_dirs) {
                next unless $x eq $d || index( $x, "$d/" ) == 0;
                $w{$_} = 1 for keys %{ $by{$site}{$x} || {} };
            }
            push @rest,
                [ $site,
                $d
                    . ( defined $owner ? " is owned by $owner and" : '' )
                    . ' the upgrade could not read or move under it (Permission denied) - run the upgrade again as root or as '
                    . ( defined $owner ? $owner : 'the user that owns it' )
                    . ( %w ? '; checks that could not look: ' . join( ', ', sort keys %w ) : '' ) ];
        }
    }
    open my $o, '>', "$work/reported.tsv" or die $!;
    print {$o} "$_->[0]\t$_->[1]\n" for @rest;
    close $o;
    open my $al, '>', "$work/all.txt" or die $!;
    print {$al} join( "\t", @$_ ), "\n" for sort { $a->[0] cmp $b->[0] || $a->[1] cmp $b->[1] || $a->[2] cmp $b->[2] } @all;
    close $al;
    open my $s, '>', "$work/stats" or die $!;
    printf {$s} "%d %d %d\n", $standing // 0, scalar keys %standing_site, scalar keys %norecord;
    open my $cs, '>', "$work/content" or die $!;
    print {$cs} "$_\n" for sort keys %content_site;
    close $cs;
    close $s;
    return 1;
}

# The sites of this run, the arrays the script keeps side by side (the Nth user, docroot and
# version go with the Nth domain), the `--verbose` switch, and the sites whose repair came back
# clean (RECORD_OK: each has had its check read in full, so its record can be written).
our ( @DOMAINS, @USERS, @DOCS, @VERS, %RECORD_OK, $VERBOSE );

# port of lazysite-hestia-update-all.sh report_findings (line 939)
# report_findings - print the deploy's findings once, with the sites each affects, then ONE line
# for the standing check warnings (SM1457) and one for the sites whose own content the check has
# things to say about (SM1478). Silent when there is nothing, because a heading over an empty
# list is the kind of line this change exists to remove. --verbose prints every line, as it always
# did, and reads and writes no record.
sub report_findings {
    return 1 unless length( $FINDINGS_FILE // '' );
    require File::Path;
    require File::Temp;
    require POSIX;
    my ( $work, $reported ) = ( '', $FINDINGS_FILE );
    my ( $n_standing, $n_sites, $n_norec ) = ( 0, 0, 0 );
    if ( ( $VERBOSE // 0 ) ne '1' ) {
        $work = eval { File::Temp::tempdir( 'lzs-report.XXXXXX', TMPDIR => 1 ) };
        return 1 unless defined $work && length $work;
        if ( open my $ph, '>', "$work/paths" ) {
            for my $i ( 0 .. $#DOMAINS ) {
                my $d = $DOMAINS[$i];
                next unless length( $DOCS[$i] // '' );
                print {$ph} join( "\t", $d, lazysite_dir( $DOCS[$i] ) . '/' . ROLLOUT_RECORD(), $RECORD_OK{$d} ? 1 : '' ), "\n";
            }
            close $ph;
        }
        if ( split_findings($work) ) {
            $reported = "$work/reported.tsv";
            if ( open my $sf, '<', "$work/stats" ) {
                my $l = <$sf>;
                close $sf;
                ( $n_standing, $n_sites, $n_norec ) = map { $_ // '' } split ' ', $l // '', 3;
            }

     # Each site's record, written as the site's own user. A record that cannot be written
     # is a fault with its remedy, not a silent skip.
            for my $i ( 0 .. $#DOMAINS ) {
                my $d = $DOMAINS[$i];
                next unless -f "$work/rec/$d";
                my $u  = $USERS[$i];
                my $rp = lazysite_dir( $DOCS[$i] // '' ) . '/' . ROLLOUT_RECORD();
                my ( $err, $rc ) = sh_capture( sub { _write_record_as_owner( $u, "$work/rec/$d", $rp ) } );
                next if $rc == 0;
                my ($first) = split /\n/, $err, 2;
                if ( open my $rf, '>>', $reported ) {
                    print {$rf} "$d\tthe rollout could not write its record of this site's check findings to $rp (" . ( $first // '' ) . ") - until it can, every warning is counted as standing again; make that directory writable by $u, or run the upgrade again as root or as $u\n";
                    close $rf;
                }
            }
        }
        else {
            print {*STDERR} "  (the rollout could not sort its findings; every one is shown)\n";
            $reported = $FINDINGS_FILE;
        }
    }

# SM1235: where a finding that collapsed many paths keeps the full list. It outlives the run
# (the findings file does not), and the finding names it.
    if ( !length( $FINDINGS_FULL // '' ) ) {
        my $dir = length( $ENV{LAZYSITE_FINDINGS_DIR} // '' ) ? $ENV{LAZYSITE_FINDINGS_DIR} : length( $ENV{TMPDIR} // '' ) ? $ENV{TMPDIR} : '/tmp';
        $FINDINGS_FULL = "$dir/lazysite-rollout-findings-" . POSIX::strftime( '%Y%m%d%H%M%S', localtime ) . "-$$.txt";
    }
    if ( length $work && -s "$work/all.txt" ) {
        if ( open my $ff, '>', $FINDINGS_FULL ) {
            print {$ff} "== every finding of this rollout: site, which (deploy: the deploy's own; changed: a check finding that is new since the last rollout; standing: unchanged), message\n";
            if ( open my $af, '<', "$work/all.txt" ) { print {$ff} $_ while <$af>; close $af }
            close $ff;
        }
    }
    if ( -s $reported ) {
        print "\n";
        print "==> findings (one line per distinct message, with the sites it affects)\n";
        if ( open my $rfh, '<', $reported ) { group_findings($rfh); close $rfh }
    }
    if ( $n_standing > 0 ) {
        print "\n" unless -s $reported;
        printf "  %d standing check warning%s on %d site%s - unchanged since the last rollout; full list: %s%s\n",
            $n_standing, ( $n_standing == 1 ? '' : 's' ), $n_sites, ( $n_sites == 1 ? '' : 's' ), $FINDINGS_FULL,
            ( $n_norec > 0 ? sprintf( ' (%d site%s with no earlier rollout record: counted as standing)', $n_norec, ( $n_norec == 1 ? '' : 's' ) ) : '' );
    }

# SM1478: the sites whose own content the check has things to say about, as one line. Not the
# upgrade's result; the check shows each.
    if ( length $work && -s "$work/content" ) {
        my @content;
        if ( open my $cf, '<', "$work/content" ) { chomp( @content = <$cf> ); close $cf }
        my $n_content = @content;
        print "\n" unless -s $reported || $n_standing > 0;
        printf "  %d site%s %s content warnings - %s check --domain DOMAIN shows each: %s (full list: %s)\n",
            $n_content, ( $n_content == 1 ? '' : 's' ), ( $n_content == 1 ? 'has' : 'have' ), cli_cmd(), join( ', ', @content ), $FINDINGS_FULL;
    }
    File::Path::remove_tree($work) if length $work;
    return 1;
}

# `{ as_owner U tee REC.new < SRC > /dev/null && as_owner U mv -f REC.new REC; }`: one site's
# record, written as the site's own user. Run in a child with the output and errors of both
# commands going to the caller's capture; its status is the first failure's.
sub _write_record_as_owner {
    my ( $u, $src, $rp ) = @_;
    open STDIN,  '<',  $src        or return 1;
    open my $so, '>&', \*STDOUT    or return 1;
    open STDOUT, '>',  '/dev/null' or return 1;
    my $rc = as_owner( $u, 'tee', "$rp.new" );
    open STDOUT, '>&', $so or return 1;
    return $rc if $rc != 0;
    return as_owner( $u, 'mv', '-f', "$rp.new", $rp );
}

# port of lazysite-hestia-update-all.sh record_xff_exposure (line 1008)
# SM1194: record_xff_exposure USER DOMAIN DOCROOT - add the exposure, if any, to the findings
# (label = the site, message = the reason) - or print it when there is no findings file - and
# succeed (true) when there was one, so the caller can count it and fail the rollout's exit status.
sub record_xff_exposure {
    my ( $u, $d, $doc ) = @_;
    my $out = xff_exposure( $u, $d, $doc );
    return 0 unless defined $out && length $out;
    if ( length( $FINDINGS_FILE // '' ) ) {
        ( my $reason = $out ) =~ s/\AFAILURE: \Q$d\E: //;
        if ( open my $fh, '>>', $FINDINGS_FILE ) { print {$fh} "$d\tFAILURE: $reason\n"; close $fh }
    }
    else {
        print "$out\n";
    }
    return 1;
}

# The sites `--rebuild-exposed` rebuilt (the script's AUTO_REBUILT).
our @AUTO_REBUILT;

# port of lazysite-hestia-update-all.sh rebuild_exposed (line 1026)
# SM1265: for --rebuild-exposed: v-rebuild-web-domain each in-scope site whose vhost passes
# X-Forwarded-For through to a site that trusts forwarded addresses (xff_exposure), and no other.
# Called before the deploy, so the deploy's permission pass and the health phase's repair follow,
# as they do for --rebuild (SM270). Each is logged as auto-rebuilt, on the transcript and among the
# findings. @AUTO_REBUILT lists them.
sub rebuild_exposed {
    @AUTO_REBUILT = ();
    for my $i ( 0 .. $#DOMAINS ) {
        my ( $d, $u ) = ( $DOMAINS[$i], $USERS[$i] );
        my $exposed = xff_exposure( $u, $d, $DOCS[$i] // '' );
        next unless defined $exposed && length $exposed;
        if ( sh_status_quiet( "$HESTIA/bin/v-rebuild-web-domain", $u, $d ) == 0 ) {
            print "    auto-rebuilt: $d (its front end passed the client's X-Forwarded-For through; the deploy and the repair follow)\n";
            push @AUTO_REBUILT, $d;
            if ( length( $FINDINGS_FILE // '' ) && open my $fh, '>>', $FINDINGS_FILE ) {
                print {$fh} "$d\tNOTE: auto-rebuilt by --rebuild-exposed: its front end passed the client's X-Forwarded-For through to a site that trusts forwarded addresses\n";
                close $fh;
            }
        }
        else {
            print {*STDERR} "    REBUILD FAILED: $d (user $u) - still exposed; the deploy will still run\n";
        }
    }
    return 1;
}

# port of lazysite-hestia-update-all.sh xff_summary_line (line 1044)
# The summary line for N exposed sites; silent for none.
sub xff_summary_line {
    my ($n) = @_;
    return 1 unless ( $n // 0 ) > 0;
    printf "  vhost:  %d site(s) FAILURE: a front end that passes the client's X-Forwarded-For through trusts it by default (trusted_proxies is not \"none\") - any visitor can choose their address (see findings)\n", $n;
    return 1;
}

# SM889: WHAT COUNTS AS A FINDING. A line must LOOK like a finding: a level marker, or a word at
# the start of its own clause - not any sentence containing "cannot" or "missing" somewhere in the
# middle. The case of the level markers is load-bearing: matching `warn` case-insensitively would
# match "warning" inside any sentence, which is how the old pattern caught prose. `Permission
# denied` is capitalised because that is what strerror produces. (The script's NOISE_RE, an
# extended regular expression; a Perl pattern means the same.)
use constant NOISE_RE =>
    qr/(\[ *(warn|fail|error) *\]|^\s*(WARN|WARNING|ERROR|FAIL|FAILED|CRITICAL|EXPOSED)\b|\b(WARN|ERROR|FAIL|FAILED|CRITICAL|EXPOSED):|not writable|[Pp]ermission denied|refused|refusing)/;

# port of lazysite-hestia-update-all.sh collect_findings (line 1067)
# collect_findings LABEL OUTPUT - keep the lines of OUTPUT that look like a finding (NOISE_RE),
# for the report at the end. SM889: COLLECTED, not printed. Each finding is stored as
# label<TAB>message and reported once at the end with the sites it affects - see report_findings.
# Leading and trailing space is trimmed so the same message indented differently by two phases
# still groups. SM1457: AND TAGGED BY SOURCE. A line the CHECK produced is labelled "check SITE"
# and a line a deploy step produced "SITE", so the report can count the check's standing warnings
# instead of listing them. The source is the phase: the repair and probe phases print the check's
# lines and only those; the deploy's own transcript is steps until the heading it introduces its
# final check with, and the check's after it. Two designated markers stay the deploy's whatever
# printed them: a check that SKIPPED ("ROUTING CHECK SKIPPED: the site root did not answer") and a
# check FAIL. With no findings file the lines are printed with the label, as they were.
sub collect_findings {
    my ( $label, $out ) = @_;
    $out //= '';
    my @lines = split /\n/, $out, -1;
    @lines = ('') unless @lines;
    if ( length( $FINDINGS_FILE // '' ) ) {
        my ($site) = $label =~ /([^ ]*)\z/;
        my $first  = $label =~ /\A(?:repair|probe) / ? 'check' : 'step';
        my $mark   = 0;
        for my $n ( 1 .. @lines ) {
            if ( $lines[ $n - 1 ] eq '==> verifying install (permissions + health, auto-repair)' ) { $mark = $n; last }
        }
        for my $n ( 1 .. @lines ) {
            my $line = $lines[ $n - 1 ];
            next unless $line =~ NOISE_RE();
            $line             =~ s/\A\s+//;
            $line             =~ s/\s+\z//;
            next unless length $line;
            my $kind = $first;
            $kind = 'check' if $mark && $n > $mark;
            $kind = 'step' if index( $line, 'ROUTING CHECK SKIPPED:' ) >= 0 || $line =~ /\A\[ FAIL \]/;
            if ( open my $fh, '>>', $FINDINGS_FILE ) {
                print {$fh} ( $kind eq 'check' ? "check $site" : $label ) . "\t$line\n";
                close $fh;
            }
        }
    }
    else {
        for my $line ( grep { $_ =~ NOISE_RE() } @lines ) { print "  [$label] $line\n" }
    }
    return 1;
}

# The per-site results of this run: how many sites updated (the script's `ok`), what each site's
# result was (RESULTS, by the site's place in DOMAINS), and the sites that were skipped by their
# channel, failed, or were installed and not serviceable.
our ( $OK, @RESULTS, @SKIPPED, @FAILED, @UNSERVICEABLE );

# port of lazysite-hestia-update-all.sh settle_after_repair (line 1104)
# SM1239: settle_after_repair INDEX - the repair of site INDEX left no failure, so a NOT
# SERVICEABLE from its deploy is not the site's verdict. The 0.16.0 rollout reported two sites NOT
# SERVICEABLE and, in the same run, "repair: 32 clean, 0 need a human"; a later repair of each
# found no failure. NOT SERVICEABLE was the deploy's exit 5 - its own final check, run by the
# deploy straight after the install and its restarts - and the summary kept it whatever the repair,
# run later on every in-scope site, then found. The verdict is now the LAST check's: a site whose
# repair exits 0 is updated, with a finding saying the deploy's check failed and the repair after
# it passed (the deploy's output, printed whole above, says what failed). A site whose repair does
# not pass stays NOT SERVICEABLE.
sub settle_after_repair {
    my ($i) = @_;
    return 1 unless ( $RESULTS[$i] // '' ) eq 'NOT SERVICEABLE';
    $RESULTS[$i]   = 'updated (repaired)';
    $OK            = ( $OK // 0 ) + 1;
    @UNSERVICEABLE = grep { $_ ne $DOMAINS[$i] } @UNSERVICEABLE;
    if ( length( $FINDINGS_FILE // '' ) && open my $fh, '>>', $FINDINGS_FILE ) {
        print {$fh} "$DOMAINS[$i]\tNOTE: the deploy's final check named a failure (its output is above) and the repair after it left none - the site is serviceable\n";
        close $fh;
    }
    return 1;
}

# port of lazysite-hestia-update-all.sh run_quiet (line 1130)
# run_quiet LABEL COMMAND... - runs the command with its output captured. On success, prints only
# the lines that look like a warning or a failure, each tagged with the site it came from so a
# filtered line is still attributable. On FAILURE, prints everything it captured - the detail of a
# failure is the one thing never worth suppressing, and a summary that says "failed" without
# saying why just moves the operator's work to a second run. With --verbose the command runs as it
# is and its output is not captured. Returns the command's own exit status, unchanged (0 is
# success): every caller here branches on it. COMMAND is a command and its arguments, or a code
# reference (the deploy, run in a child so that its exits are its status).
sub run_quiet {
    my ( $label, @cmd ) = @_;
    if ( ( $VERBOSE // 0 ) eq '1' ) {
        return _run_status(@cmd);
    }
    my ( $out, $rc ) = sh_capture(@cmd);
    if ( $rc != 0 ) {
        printf "\n--- %s: FAILED (status %s), full output ---\n", $label, $rc;
        print "$out\n";
        print "--- end $label ---\n";
    }
    else {
        collect_findings( $label, $out );
    }
    return $rc;
}

# A command (or a code reference run in a child), its output where it was, and its status as a
# shell would see it.
sub _run_status {
    my (@cmd) = @_;
    return sh_status(@cmd) unless ref $cmd[0] eq 'CODE';
    local $| = 1;
    my $pid = fork;
    return 127 unless defined $pid;
    if ( !$pid ) {
        my $rc = $cmd[0]->();
        STDOUT->flush;
        STDERR->flush;
        POSIX::_exit( ( $rc // 0 ) & 255 );
    }
    waitpid $pid, 0;
    return $? & 127 ? 128 + ( $? & 127 ) : $? >> 8;
}

# What the last probe said (the script's PROBE_VERDICT, PROBE_RESIDUE, PROBE_TOOL_FAILED).
our ( $PROBE_VERDICT, $PROBE_RESIDUE, $PROBE_TOOL_FAILED );

# port of lazysite-hestia-update-all.sh probe_site (line 1175)
# SM1237: probe_site DOMAIN - run `lazysite probe` for one site and say what it found:
# $PROBE_VERDICT is ok, exposed or none, and for none the reason is a finding of its own ("probe
# could not run: <why>"), grouped with the others. The reason the probe gives (`<site>: NOT
# CONFIRMED: <reason>`) is what the report carries, and a probe that could not run is filtered like
# a success: its reason is the finding. The other non-pass is a probe COMMAND that did not finish
# (the CLI refused, exit 1 with no exposure, or died): counted as could-not-run, with its last line
# as the reason and its whole output printed, and it still marks the fleet for a human
# ($PROBE_TOOL_FAILED). SM1453: the probe ran and found only the front end's cache holding files
# it refuses - a verdict, counted clean and said apart ($PROBE_RESIDUE).
sub probe_site {
    my ($d) = @_;
    my ( $out, $rc ) = sh_capture( 'perl', $LZS, 'probe', '--domain', $d );
    print "$out\n" if ( $VERBOSE // 0 ) eq '1';
    $PROBE_VERDICT = 'none';
    $PROBE_RESIDUE = '';
    my $failed = 0;
    if ( $rc == 0 ) {
        $PROBE_VERDICT = 'ok';
        $PROBE_RESIDUE = 1 if grep { index( $_, 'cache residue, clears itself' ) >= 0 } split /\n/, $out;
    }
    elsif ( $rc == 1 && grep { index( $_, 'SERVED ANONYMOUSLY' ) >= 0 } split /\n/, $out ) {
        $PROBE_VERDICT = 'exposed';
    }
    my $why = '';
    if ( $PROBE_VERDICT eq 'none' ) {
        ($why) = map { /\A {2}[^ ]*: NOT CONFIRMED: (.*)\z/s ? $1 : () } split /\n/, $out;
        $why //= '';
        if ( $rc != 3 || !length $why ) {
            my @nonblank = grep { !/\A\s*\z/ } split /\n/, $out;
            my $last     = @nonblank ? $nonblank[-1] : '';
            $last =~ s/\A\s+//;
            $why = "the probe command did not finish (status $rc)" . ( length $last ? ": $last" : '' );
            $PROBE_TOOL_FAILED = 1;
            $failed            = 1;
        }
    }
    if ( ( $VERBOSE // 0 ) ne '1' ) {
        if ( $PROBE_VERDICT eq 'exposed' || $failed ) {
            printf "\n--- probe %s: status %s, full output ---\n%s\n--- end probe %s ---\n", $d, $rc, $out, $d;
        }
        else {
            collect_findings( "probe $d", $out );
        }
    }
    if ( length $why ) {
        if ( length( $FINDINGS_FILE // '' ) ) {
            if ( open my $fh, '>>', $FINDINGS_FILE ) { print {$fh} "$d\tprobe could not run: $why\n"; close $fh }
        }
        else {
            print "  [probe $d] probe could not run: $why\n";
        }
    }
    return 1;
}

# What the last ACL dry run said (the script's DRY_VERDICT) and the tool it runs (ACLTOOL).
our ( $DRY_VERDICT, $ACLTOOL );

# port of lazysite-hestia-update-all.sh acl_dry_run_site (line 1227)
# SM1238: acl_dry_run_site DOMAIN USER DOCROOT - the SM296 dry run for one site, as its own user.
# $DRY_VERDICT is found (a NOT MOVED line), settled (none) or failed (the tool exited non-zero; its
# output is printed whole). Each "NOT MOVED: <path>" becomes a finding labelled with the site -
# which SM1235 groups, so a site with forty of them is one finding with examples.
sub acl_dry_run_site {
    my ( $d, $u, $dr ) = @_;
    my ( $out, $rc ) = sh_capture( 'sudo', '-u', $u, 'perl', $ACLTOOL, 'reapply', '--docroot', $dr, '--actor', 'local' );
    print "$out\n" if ( $VERBOSE // 0 ) eq '1';
    if ( $rc != 0 ) {
        $DRY_VERDICT = 'failed';
        printf "\n--- acl dry run %s: FAILED (status %s), full output ---\n%s\n--- end acl dry run %s ---\n", $d, $rc, $out, $d
            unless ( $VERBOSE // 0 ) eq '1';
        return 1;
    }
    my $n = 0;
    for my $line ( split /\n/, $out ) {
        next unless $line =~ /\ANOT MOVED: /;
        $n++;
        if ( length( $FINDINGS_FILE // '' ) ) {
            if ( open my $fh, '>>', $FINDINGS_FILE ) {
                print {$fh} "$d\t$line - its access rule is stored and its files are still in the document root (the SM296 state); --reapply-acls moves them\n";
                close $fh;
            }
        }
        else {
            print "  [acl $d] $line\n";
        }
    }
    $DRY_VERDICT = $n > 0 ? 'found' : 'settled';
    return 1;
}

# port of lazysite-hestia-update-all.sh ver_of (line 1257)
# ver_of FILE - the "version" of an install-state.json, or "?" (a file that is not there, one that
# is not JSON, or has no version; a file with nothing in it is not JSON either). Returns the answer.
sub ver_of {
    my ($f) = @_;
    return '?' unless -f $f;
    my $v = eval {
        open my $fh, '<', $f or die "cannot read $f\n";
        local $/;
        my $text = <$fh>;
        close $fh;
        require JSON::PP;
        my $d = eval { JSON::PP::decode_json( $text // '' ) };
        return ( $d && $d->{version} ) ? $d->{version} : '?';
    };
    return defined $v ? $v : '?';
}

# port of lazysite-hestia-list.sh (the --plain listing, lines 84-189)
# The tarball's updater asks lazysite-hestia-list.sh which domains are lazysite sites; the deb does
# not ship that script, so its answer is made here. hestia_list( TEMPLATE_ONLY, TPL ) returns one
# [ USER, DOMAIN, DOCROOT ] per site, in the script's order: the domains Hestia's own record
# (USERS_DIR/*/web.conf: TPL='...' and PROXY_TPL='...') puts on a lazysite template - a web
# template lazysite, lazysite-app, lazysite-cgi or lazysite-fcgi, or the lazysite-proxy nginx
# template, or with TPL the template of that name as a web or a proxy template - then, unless
# TEMPLATE_ONLY, the trees that carry an install marker (public_html/lazysite/.install-state.json,
# or public_html-lazysite/ once the engine tree has moved out, SM850) that no template names. The
# docroot is HOME_BASE/USER/web/DOMAIN/public_html. The home base is $HOME_BASE (the script reads
# LAZYSITE_HOME_BASE); a last line of a web.conf with no newline is not read, as the script's
# `while read` does not read it.
sub hestia_list {
    my ( $tpl_only, $tpl ) = @_;
    $tpl //= '';
    require File::Glob;
    my ( @tpl_keys, %seen_tpl );
    for my $wc ( sort( File::Glob::bsd_glob( "$USERS_DIR/*/web.conf", File::Glob::GLOB_NOSORT() ) ) ) {
        ( my $u = $wc ) =~ s{/web\.conf\z}{};
        $u =~ s{.*/}{};
        open my $fh, '<', $wc or next;
        while ( my $line = <$fh> ) {
            last unless $line =~ s/\n\z//;
            my ( $wt, $pt ) = ( _list_field( $line, 'TPL' ), _list_field( $line, 'PROXY_TPL' ) );
            next unless _is_lazysite_tpl( $wt, $pt, $tpl );
            ( my $d = $line ) =~ s/\ADOMAIN='//;
            $d =~ s/'.*//s;
            next unless length $d;
            push @tpl_keys, "$u/$d";
            $seen_tpl{"$u/$d"} = 1;
        }
        close $fh;
    }
    my ( @mark_keys, %seen_mark );
    for my $state (
        sort( File::Glob::bsd_glob( "$HOME_BASE/*/web/*/public_html/lazysite/.install-state.json", File::Glob::GLOB_NOSORT() ) ),
        sort( File::Glob::bsd_glob( "$HOME_BASE/*/web/*/public_html-lazysite/.install-state.json", File::Glob::GLOB_NOSORT() ) )
        )
    {
        ( my $rel = $state ) =~ s{\A\Q$HOME_BASE\E/}{};
        ( my $u   = $rel )   =~ s{/.*}{}s;
        ( my $d   = $rel )   =~ s{\A.*?/web/}{}s;
        $d =~ s{/.*}{}s;
        next if $seen_mark{"$u/$d"};
        push @mark_keys, "$u/$d";
        $seen_mark{"$u/$d"} = 1;
    }
    my @all = @tpl_keys;
    push @all, grep { !$seen_tpl{$_} } @mark_keys unless $tpl_only;
    return map { my ( $u, $d ) = split m{/}, $_, 2; [ $u, $d, "$HOME_BASE/$u/web/$d/public_html" ] } @all;
}

# The value of KEY='...' in a web.conf line, or ''. The space before KEY is load-bearing: TPL= is
# also the tail of PROXY_TPL= and BACKEND_TPL=, and matching the bare substring read a proxy
# template as the web template. (The lister's `field`.)
sub _list_field {
    my ( $line, $key ) = @_;
    my $v = " $line";
    return '' unless $v =~ s/\A.*? \Q$key\E='//s;
    $v =~ s/'.*//s;
    return $v;
}

# Does this domain use a template that is matched? With TPL, the template of that name as a web or
# a proxy template; without, any lazysite template. (The lister's `is_lazysite_tpl`.)
sub _is_lazysite_tpl {
    my ( $web, $proxy, $tpl ) = @_;
    return ( $web eq $tpl || $proxy eq $tpl ) ? 1 : 0 if length $tpl;
    return 1 if grep { $web eq $_ } qw(lazysite lazysite-app lazysite-cgi lazysite-fcgi);
    return 1 if $proxy eq 'lazysite-proxy';
    return 0;
}

# What this verb is called in the messages that quote it (the script's $0).
our $ROLLOUT_PROG;
BEGIN { $ROLLOUT_PROG = 'lazysite-hestia-domain rollout' }

# The domains on the lazysite template with no registered site (SM1537): their user, docroot and
# version, kept in step as DOMAINS, USERS, DOCS and VERS are.
our ( @ORPH_D, @ORPH_U, @ORPH_DOC, @ORPH_V );
use constant ORPH_NOTE => 'orphaned (on the lazysite template, no registered site)';

# port of lazysite-hestia-update-all.sh split_orphans (line 1336)
# SM1537: A DOMAIN ON THE TEMPLATE WITH NO REGISTERED SITE IS NOT A SITE TO UPDATE. A site that
# was deleted while its Hestia domain stayed on the lazysite template was installed, probed and
# failed ("no registered site named ..."), and its failure failed the whole rollout. Each
# candidate is checked against the site registry - the CLI's own read of it (`sites
# --registered`), not a second one here - before anything is installed. An orphan is listed
# apart, counted, named in one finding with the Hestia remedy, and left alone: no template is
# changed and nothing is deleted. Decided by the registry ONLY (R4): a registered site whose
# install fails still fails the rollout. A registry that cannot be read is no answer, and "every
# domain is an orphan" is the wrong one: the run stops here (exit 1), before any install. A
# registry that is readable and holds no entry (a host whose sites were never registered) decides
# nothing either, so no domain is called an orphan then.
sub split_orphans {
    require File::Temp;
    my %registered;
    my ( $efh, $err ) = eval { File::Temp::tempfile( 'lzs-registry.XXXXXX', TMPDIR => 1 ) };
    if   ( defined $efh ) { close $efh }
    else                  { $err = '/dev/null' }
    my ( $out, $rc ) = _sh_capture( $err, 'perl', $LZS, 'sites', '--registered' );
    if ( $rc != 0 ) {
        print {*STDERR} "$ROLLOUT_PROG: the site registry cannot be read, so no domain can be told from an orphan - nothing was installed:\n";
        if ( open my $ef, '<', $err ) { print {*STDERR} "    $_" while <$ef>; close $ef }
        unlink $err unless $err eq '/dev/null';
        exit 1;
    }
    unlink $err unless $err eq '/dev/null';
    return 1    unless length $out;
    for my $i ( split /\n/, $out ) { $registered{$i} = 1 if length $i }
    my ( @ku, @kd, @kdoc, @kv );
    for my $i ( 0 .. $#DOMAINS ) {
        if ( $registered{ $DOMAINS[$i] } ) {
            push @ku,   $USERS[$i];
            push @kd,   $DOMAINS[$i];
            push @kdoc, $DOCS[$i];
            push @kv,   $VERS[$i];
        }
        else {
            push @ORPH_U,   $USERS[$i];
            push @ORPH_D,   $DOMAINS[$i];
            push @ORPH_DOC, $DOCS[$i];
            push @ORPH_V,   $VERS[$i];
        }
    }
    @USERS   = @ku;
    @DOMAINS = @kd;
    @DOCS    = @kdoc;
    @VERS    = @kv;
    if ( @ORPH_D && length( $FINDINGS_FILE // '' ) && open my $fh, '>>', $FINDINGS_FILE ) {
        for my $i ( 0 .. $#ORPH_D ) {
            print {$fh} "$ORPH_D[$i]\t" . ORPH_NOTE() . " - its site was deleted and its web domain was not; change the domain's web template in Hestia (v-change-web-domain-tpl USER DOMAIN default) or delete the domain (v-delete-web-domain USER DOMAIN). This rollout changes neither\n";
        }
        close $fh;
    }
    return 1;
}

# What this run was asked for (the script's LIST, VERBOSE, DO_TPL, DO_REBUILD, DO_REBUILD_EXPOSED,
# DO_PROXY, FORCE_SECURITY, DO_REAPPLY and DO_REAPPLY_DRY), the usage line, and the release.
our ( $LIST, $DO_TPL, $DO_REBUILD, $DO_PROXY, $FORCE_SECURITY, $DO_REAPPLY, $DO_REAPPLY_DRY, $ROLLOUT_USAGE );
BEGIN { $ROLLOUT_USAGE = "usage: $ROLLOUT_PROG [--list] [--verbose|-v] [--templates] [--rebuild] [--rebuild-exposed] [--proxy] [--reapply-acls] [--reapply-acls-dry-run] [--force-security]" }

# port of lazysite-hestia-update-all.sh (lines 145-185, the arguments and what is refused before
# anything is looked at)
# Sets the switches above ($DO_REBUILD and $DO_PROXY imply --templates, as in the script); exits 2
# with a message on a refusal. There is no STAGE_DIR: the release is the package's
# ($RELEASE_DIR), so a word that is not an option is a usage error, where the script takes it for
# the release's directory (and a word that only looks like an option is that too).
sub rollout_args {
    my (@argv) = @_;
    ( $LIST, $VERBOSE, $DO_TPL, $DO_REBUILD, $DO_REBUILD_EXPOSED, $DO_PROXY, $FORCE_SECURITY, $DO_REAPPLY, $DO_REAPPLY_DRY ) = (0) x 9;
    my @args;
    for my $a (@argv) {
        if    ( $a eq '--list' )                  { $LIST               = 1 }
        elsif ( $a eq '--verbose' || $a eq '-v' ) { $VERBOSE            = 1 }
        elsif ( $a eq '--templates' )             { $DO_TPL             = 1 }
        elsif ( $a eq '--rebuild' )               { $DO_REBUILD         = 1; $DO_TPL = 1 }
        elsif ( $a eq '--rebuild-exposed' )       { $DO_REBUILD_EXPOSED = 1 }
        elsif ( $a eq '--proxy' )                 { $DO_PROXY           = 1; $DO_TPL = 1 }
        elsif ( $a eq '--reapply-acls' )          { $DO_REAPPLY         = 1 }
        elsif ( $a eq '--reapply-acls-dry-run' )  { $DO_REAPPLY_DRY     = 1 }
        elsif ( $a eq '--force-security' )        { $FORCE_SECURITY     = 1 }
        else                                      { push @args, $a }
    }
    if (@args) {
        print {*STDERR} "$ROLLOUT_PROG: unknown argument '$args[0]'\n$ROLLOUT_USAGE\n";
        exit 2;
    }
    $STAGE = $RELEASE_DIR;

    # SM1265: --list promises to change nothing, and --rebuild-exposed changes vhosts.
    if ( $LIST && $DO_REBUILD_EXPOSED ) {
        print {*STDERR} "$ROLLOUT_PROG: --rebuild-exposed rebuilds vhosts and --list changes nothing - give one or the other\n";
        exit 2;
    }

# SM1307: --force-security is refused before anything else for a payload that does not
# declare itself security-critical. Read from the manifest the per-site deploy installs, so
# the refusal and install.pl's agree.
    if ($FORCE_SECURITY) {
        my $critical = eval {
            require JSON::PP;
            open my $fh, '<', "$STAGE/release-manifest.json" or die "no manifest\n";
            local $/;
            my $m = JSON::PP->new->decode(<$fh>);
            close $fh;
            $m->{security_critical} ? 1 : 0;
        };
        if ( !$critical ) {
            print {*STDERR} "$ROLLOUT_PROG: --force-security refused: $STAGE/release-manifest.json does not declare\n";
            print {*STDERR} "$ROLLOUT_PROG: \"security_critical\": true. The override is only as strong as the release's\n";
            print {*STDERR} "$ROLLOUT_PROG: own declaration; nothing was touched.\n";
            exit 2;
        }
    }
    return 1;
}

# port of lazysite-hestia-update-all.sh (line 187)
# Its own sub so the tests, which are not root, can stand in for it where they run the whole verb.
sub rollout_require_root {
    return 1 if $> == 0;
    print {*STDERR} "$ROLLOUT_PROG: must run as root\n";
    exit 1;
}

# Where Hestia keeps the web templates the rollout refreshes (the script's TPLDIR, PROXYTPLDIR and
# PROXY_TPL).
our ( $TPLDIR, $PROXYTPLDIR, $PROXY_TPL );

# port of lazysite-hestia-update-all.sh (lines 188-209 and 1264-1265)
# The release is the package's, $STAGE; its own CLI is the health phase's and every hint's
# (SM1236). The script's three refusals - no deploy script, no vhost library, no lister under STAGE
# - are one here, that there is no release (no install.pl), since the deploy, the one definition of
# a stale vhost and the lister are this tool's own subs. Hestia is $HESTIA (LAZYSITE_HESTIA) and
# its template directories the tool's ($TPL_BASE); the users' registry is LAZYSITE_HESTIA_USERS or
# under Hestia. The child tools are told the CLI's spelling through LAZYSITE_CLI, so their hints
# agree with this run's.
sub rollout_host {
    if ( !-f "$STAGE/install.pl" ) {
        print {*STDERR} "$ROLLOUT_PROG: no install.pl under STAGE '$STAGE'\n";
        exit 2;
    }
    $LZS = "$STAGE/tools/lazysite-cli.pl";
    $HESTIA = length( $ENV{LAZYSITE_HESTIA} // '' ) ? $ENV{LAZYSITE_HESTIA} : '/usr/local/hestia';
    $TPLDIR      = "$TPL_BASE/apache2/php-fpm";
    $PROXYTPLDIR = "$TPL_BASE/nginx";
    $PROXY_TPL   = 'lazysite-proxy';
    $USERS_DIR = length( $ENV{LAZYSITE_HESTIA_USERS} // '' ) ? $ENV{LAZYSITE_HESTIA_USERS} : "$HESTIA/data/users";
    $ENV{LAZYSITE_CLI} = cli_cmd() unless length( $ENV{LAZYSITE_CLI} // '' );
    return 1;
}

# The process that owns the findings file (the children the deploy runs in must not remove it).
our $ROLLOUT_PID;

# port of lazysite-hestia-update-all.sh (lines 558-569)
# Findings are collected and reported TOGETHER at the end, grouped by what they say, rather than
# printed as they occur: the 0.14.2 run printed the same ~45-word probe warning 21 times and the same
# ~90-word ACL paragraph 8 times. Those are not 29 findings; they are two conditions with a set of
# sites each. The collection is a temporary file; it is removed when the run ends (the script's EXIT
# trap), and an empty name (no temporary file could be made) turns the collecting off.
sub rollout_findings_file {
    require File::Temp;
    my ( $fh, $path ) = eval { File::Temp::tempfile( 'lzs-findings.XXXXXX', TMPDIR => 1 ) };
    if ( defined $fh ) {
        close $fh;
        $FINDINGS_FILE = $path;
        $ROLLOUT_PID   = $$;
    }
    else {
        $FINDINGS_FILE = '';
    }
    return 1;
}

END {
    unlink $FINDINGS_FILE if defined $ROLLOUT_PID && $$ == $ROLLOUT_PID && length( $FINDINGS_FILE // '' );
}

# The domains the rollout found, and why a domain is not among them: excluded (a marker, and the
# template moved away) and the new version (the script's EXCLUDED, EXC_D, EXC_U, EXC_DOC, EXC_V,
# NEWVER).
our ( @EXCLUDED, @EXC_D, @EXC_U, @EXC_DOC, @EXC_V, $NEWVER );

# port of lazysite-hestia-update-all.sh (lines 1266-1318 and 1366-1381)
# DISCOVER LAZYSITE SITES. Hestia-authoritative: a domain is updated only when its Hestia web
# template is lazysite-app (hestia_list, which is the lister's --template-only --tpl
# lazysite-app); n881 (ruling 292): or lazysite-fcgi with a pool= key in its registry entry, the
# template the deploy itself moves a site to when it switches the pool on - on by default. A
# domain that carries an install marker but is no longer on the template is excluded: reported,
# never deployed to. SM850: each site's DOCROOT is the list's, carried through every phase rather
# than rebuilt from a /home pattern, and its engine tree is asked of lazysite_dir. Then the
# orphans (split_orphans), the release's version, and the answer when there is nothing to do.
sub rollout_discover {
    ( @USERS, @DOMAINS, @DOCS, @VERS, @EXCLUDED, @EXC_D, @EXC_U, @EXC_DOC, @EXC_V ) = ();
    for my $s ( hestia_list( 1, 'lazysite-app' ) ) {
        my ( $u, $d, $doc ) = @$s;
        next unless length $d;
        push @USERS,   $u;
        push @DOMAINS, $d;
        push @DOCS,    $doc;
        push @VERS,    ver_of( lazysite_dir($doc) . '/.install-state.json' );
    }
    for my $s ( hestia_list( 1, 'lazysite-fcgi' ) ) {
        my ( $u, $d, $doc ) = @$s;
        next unless length $d;
        next unless _grep_file( qr/^pool=/, "$REGISTRY_DIR/$d" );
        push @USERS,   $u;
        push @DOMAINS, $d;
        push @DOCS,    $doc;
        push @VERS,    ver_of( lazysite_dir($doc) . '/.install-state.json' );
    }

  # Marker-only domains = the union minus the template set: excluded from the update, but
  # surfaced so the operator can reconcile template vs marker. SM1249: the union is every
  # lazysite template and the markers, so a domain on lazysite-cgi, lazysite-fcgi or
  # lazysite-proxy alone - a site this deploy does not manage - is listed as excluded too.
    my %in_tpl = map { ( "$USERS[$_]/$DOMAINS[$_]" => 1 ) } 0 .. $#DOMAINS;
    for my $s ( hestia_list( 0, '' ) ) {
        my ( $u, $d, $doc ) = @$s;
        next unless length $d;
        next if $in_tpl{"$u/$d"};
        push @EXCLUDED, "$d (user $u)";
        push @EXC_D,    $d;
        push @EXC_U,    $u;
        push @EXC_DOC,  $doc;
        push @EXC_V,    ver_of( lazysite_dir($doc) . '/.install-state.json' );
    }
    @ORPH_D = @ORPH_U = @ORPH_DOC = @ORPH_V = ();
    split_orphans();
    $NEWVER = ver_of("$STAGE/release-manifest.json");
    if ( $NEWVER eq '?' ) {
        $NEWVER = 'unknown';
        if ( -f "$STAGE/VERSION" && open my $fh, '<', "$STAGE/VERSION" ) {
            local $/;
            $NEWVER = <$fh> // '';
            close $fh;
            $NEWVER =~ s/\n+\z//;
        }
    }

 # The table is rendered ONCE, after the channel check has run - so a candidate appears on
 # exactly one line carrying everything known about it.
    if ( !@DOMAINS && !@EXCLUDED && !@ORPH_D ) {
        print "No lazysite site found on this host.\n";
        exit 0;
    }
    return 1;
}

# Does any line of the file match? (`grep -q PATTERN FILE 2>/dev/null`: a file that cannot be read
# has none.)
sub _grep_file {
    my ( $re, $file ) = @_;
    open my $fh, '<', $file or return 0;
    while ( my $line = <$fh> ) {
        chomp $line;
        return 1 if $line =~ $re;
    }
    return 0;
}

# The sites that are in scope, and what is known of each candidate for the table: the in-scope
# lists (kept in step), the sites out of scope, the ones forced in, and each candidate's channel,
# scope, engine and vhost words.
our ( @IN_USERS, @IN_DOMAINS, @IN_DOCS, @IN_VERS, @OUT_OF_SCOPE, @FORCED, @CHANS, @SCOPES, @ENGINES, @VHOSTS );

# port of lazysite-hestia-update-all.sh (lines 1383-1452)
# SCOPE: which sites is this release actually FOR? (SM345) A release is for the sites whose
# update_channel accepts it. Everything after this - proxy assignment, vhost rebuild, deploy,
# repair, probe - must act ONLY on those: `repair` WRITES, and an edge rollout that repaired a
# stable site made a change to a site running older code by a release that was never meant to
# reach it. The channel decision is NOT re-implemented here: `install.pl --channel-check` answers
# it, reads only lazysite.conf and the manifest, changes nothing, and is the same code the
# per-site deploy obeys. SM1307: out of scope by its channel, and this is a security release run
# with --force-security: install.pl says whether the override holds for this payload (it answers 0
# only when the manifest declares security_critical). SM356: say which channel each site is
# actually on. The release's template revisions are read from the template directory
# ($TPL_SRC_DIR, which is the release's own installers/hestia when it has one, as the script's
# TPL_SRC is chosen below).
sub rollout_scope {
    @IN_USERS = @IN_DOMAINS = @IN_DOCS = @IN_VERS = @OUT_OF_SCOPE = @FORCED = @CHANS = @SCOPES = @ENGINES = @VHOSTS = ();
    rollout_template_source();
    $STAGED_REV       = template_rev("$TPL_SRC_DIR/lazysite-app.stpl");
    $STAGED_REV_FCGI  = template_rev("$TPL_SRC_DIR/lazysite-fcgi.stpl");
    $STAGED_REV_PROXY = template_rev("$TPL_SRC_DIR/lazysite-proxy.stpl");
    for my $i ( 0 .. $#DOMAINS ) {
        my ( $d, $u, $dr ) = ( $DOMAINS[$i], $USERS[$i], $DOCS[$i] );
        push @ENGINES, engine_state($dr);
        push @VHOSTS,  vhost_state( $u, $d );
        if ( !-d $dr ) {

         # No docroot: leave it to the deploy loop to report properly rather than silently
         # dropping it here. Its row still gets a channel and a scope.
            push @IN_USERS,   $u;
            push @IN_DOMAINS, $d;
            push @IN_DOCS,    $dr;
            push @IN_VERS,    $VERS[$i];
            push @CHANS,      '?';
            push @SCOPES,     'in scope (no docroot)';
            next;
        }
        my $cc = sh_status_quiet( 'perl', "$STAGE/install.pl", '--channel-check', '--docroot', $dr );
        my $forced = 0;
        if ( $cc == 3 && $FORCE_SECURITY && sh_status_quiet( 'perl', "$STAGE/install.pl", '--channel-check', '--force-security', '--docroot', $dr ) == 0 ) {
            $forced = 1;
            $cc     = 0;
            push @FORCED, $d;
        }
        if ( $cc == 3 ) {
            push @OUT_OF_SCOPE, $d;
        }
        else {
            push @IN_USERS,   $u;
            push @IN_DOMAINS, $d;
            push @IN_DOCS,    $dr;
            push @IN_VERS,    $VERS[$i];
        }
        my $ch = '';
        if ( open my $fh, '<', lazysite_dir($dr) . '/lazysite.conf' ) {
            while ( my $line = <$fh> ) {
                chomp $line;
                if ( $line =~ /^\s*update_channel\s*:\s*(\S*)/ ) { $ch = $1; last }
            }
            close $fh;
        }
        push @CHANS, length $ch ? $ch : '(unset)';
        if ($forced) {
            push @SCOPES, 'in scope (forced: security release)';
            if ( length( $FINDINGS_FILE // '' ) && open my $ff, '>>', $FINDINGS_FILE ) {
                print {$ff} "$d\tNOTE: forced in by --force-security: its update_channel (" . ( length $ch ? $ch : '(unset)' ) . ") refuses this '$NEWVER' build, which declares itself security-critical\n";
                close $ff;
            }
        }
        else {
            push @SCOPES, $cc == 3 ? 'out of scope' : 'in scope';
        }
    }
    return 1;
}

# port of lazysite-hestia-update-all.sh (lines 1510-1515, the choice of where the release's
# templates are read from)
# The release's own copy is installers/hestia (the unpacked tarball) or, on a host with only the
# debs, the package's template directory ($TPL_SRC_DIR as the environment and the default set it).
sub rollout_template_source {
    $TPL_SRC_DIR = "$STAGE/installers/hestia" if -f "$STAGE/installers/hestia/lazysite-proxy.tpl";
    return 1;
}

# port of lazysite-hestia-update-all.sh (lines 1454-1486)
# ONE TABLE: every candidate, what it runs, what it is set to, and whether this release is for it.
# Everything an operator needs to answer "what is about to happen, and to what" without reading
# further. Marker present, template moved away: never silently deployed to - the operator
# reconciles template against marker, and until they do this domain is reported and left alone.
# SM1537: on the template, no registered site: listed, never installed. With --list the run ends
# here, having changed nothing (exit 0). The script's last hint names its lister; this tool has
# none, so the hint names this verb's own --list.
sub rollout_table {
    print "\n";
    printf "==> lazysite fleet update to %s\n", $NEWVER;
    print "\n";
    table_head();
    for my $i ( 0 .. $#DOMAINS ) {
        table_row( $DOMAINS[$i], $USERS[$i], $VERS[$i], $CHANS[$i] // '?', $ENGINES[$i] // '?', $VHOSTS[$i] // '?', $SCOPES[$i] // '?' );
    }
    for my $i ( 0 .. $#EXC_D ) {
        table_row( $EXC_D[$i], $EXC_U[$i], $EXC_V[$i], '-', engine_state( $EXC_DOC[$i] ), '-', 'excluded (not on lazysite-app)' );
    }
    for my $i ( 0 .. $#ORPH_D ) {
        table_row( $ORPH_D[$i], $ORPH_U[$i], $ORPH_V[$i], '-', engine_state( $ORPH_DOC[$i] ), '-', ORPH_NOTE() );
    }
    print "\n";
    printf "  %d candidate(s): %d in scope, %d out of scope, %d excluded, %d orphaned\n",
        scalar(@DOMAINS) + scalar(@EXC_D) + scalar(@ORPH_D), scalar(@IN_DOMAINS), scalar(@OUT_OF_SCOPE), scalar(@EXC_D), scalar(@ORPH_D);
    printf "  Forced in (--force-security; the release declares security_critical): %s\n", join( ' ', @FORCED ) if @FORCED;
    print "  Out of scope: update_channel does not accept this build - no template change, no rebuild, no repair, no probe.\n" if @OUT_OF_SCOPE;
    print "  Excluded: re-set the template or remove the stale marker to reconcile ($ROLLOUT_PROG --list shows each).\n" if @EXC_D;
    exit 0 if $LIST;
    return 1;
}

# port of lazysite-hestia-update-all.sh (lines 1488-1504)
# From here on, these are THE sites: the in-scope ones. The docroots and FROM versions travel with
# the domains (the summary used to index the whole candidate list's versions by an in-scope
# position, so an out-of-scope site earlier in the list shifted every FROM that followed it). When
# no site accepts this release, there is nothing to do (exit 0), after the orphans' findings.
sub rollout_in_scope {
    @DOMAINS = @IN_DOMAINS;
    @USERS   = @IN_USERS;
    @DOCS    = @IN_DOCS;
    @VERS    = @IN_VERS;
    if ( !@DOMAINS ) {
        print "\n";
        print "==> no site on this host accepts this release. Nothing to do.\n";
        report_findings() if @ORPH_D;
        exit 0;
    }
    print "\n";
    printf "==> IN SCOPE: %d site(s)\n", scalar @DOMAINS;
    return 1;
}

# The domains that render a replaced template until their vhost is rebuilt (the script's
# NEED_REBUILD, as "user/domain").
our @NEED_REBUILD;

# port of lazysite-hestia-update-all.sh (lines 1506-1570)
# SM1196: refresh Hestia's copies of the lazysite templates. Before ANY rebuild: a rebuild reads
# Hestia's copy, so the copy has to be the release's first. Order: refresh, then rebuild, then the
# rendered-file X-Forwarded-For check in the summary (SM1194). SM345: this one CANNOT be scoped -
# the web template is a SHARED file; every domain assigned to it renders from whatever version is
# there at the next rebuild of its vhost - and that is said out loud. SM283: the nginx PROXY
# template is a different layer, in a different directory, and getting it wrong is a disclosure.
# Every domain on a replaced template renders the old one until it is rebuilt.
sub rollout_templates {
    require POSIX;
    $TPL_STAMP    = POSIX::strftime( '%Y%m%d%H%M%S', localtime );
    $TPL_FAILURES = 0;
    @TPL_CHANGED  = ();
    $TPL_NEW      = $DO_TPL;
    print "\n";
    print "==> comparing Hestia's lazysite templates with the release's ($TPL_SRC_DIR)\n";
    if ( -d $TPLDIR ) {
        if (@OUT_OF_SCOPE) {
            print "    NOTE: these templates are SHARED and cannot be scoped to a channel.\n";
            printf "    %d out-of-scope site(s) also use them and will render the new\n", scalar @OUT_OF_SCOPE;
            print "    version the next time their vhost is rebuilt, by anything.\n";
            print "    Refresh the templates on the channel you are promoting TO.\n";
        }
        refresh_template( $TPLDIR, 'lazysite-app', qw(tpl stpl sh) );

   # The Apache cgi/fcgi templates (the deb flow) are refreshed where they were copied and
   # never installed by a rollout.
        local $TPL_NEW = 0;
        refresh_template( $TPLDIR, 'lazysite-cgi',  qw(tpl stpl) );
        refresh_template( $TPLDIR, 'lazysite-fcgi', qw(tpl stpl sh) );
    }
    if ( -d $PROXYTPLDIR ) {
        if ( -f "$TPL_SRC_DIR/$PROXY_TPL.tpl" ) {
            refresh_template( $PROXYTPLDIR, $PROXY_TPL, qw(tpl stpl) );
        }
        else {
            print {*STDERR} "    NOTE: STAGE has no $PROXY_TPL template (pre-SM283 release)\n";
        }
    }
    print "    all current - nothing to refresh.\n" unless @TPL_CHANGED || $TPL_FAILURES > 0;
    @NEED_REBUILD = ();
    for my $t (@TPL_CHANGED) {
        next unless length $t;
        for my $k ( domains_on_template($t) ) {
            push @NEED_REBUILD, $k unless in_list( $k, @NEED_REBUILD );
        }
    }
    if (@NEED_REBUILD) {
        print "    these domains render the replaced template until their vhost is rebuilt:\n";
        print "      $_\n" for @NEED_REBUILD;
        print rebuild_hint('    rebuild them: --rebuild, or for each') . "\n" unless $DO_REBUILD;
    }
    return 1;
}

# How many domains the rollout moved onto the proxy template, and the ones it could not (the
# script's PROXY_MOVED and PROXY_FAILED).
our ( $PROXY_MOVED, @PROXY_FAILED );

# port of lazysite-hestia-update-all.sh (lines 1572-1593)
# SM283: move each domain onto the proxy template. Opt-in, because this changes a template
# ASSIGNMENT. v-change-web-domain-proxy-tpl rebuilds the vhost itself, so no separate rebuild is
# needed for this step. The template must be staged in Hestia (exit 3 when it is not).
sub rollout_proxy {
    $PROXY_MOVED  = 0;
    @PROXY_FAILED = ();
    return 1 unless $DO_PROXY;
    if ( !-f "$PROXYTPLDIR/$PROXY_TPL.tpl" ) {
        print {*STDERR} "$ROLLOUT_PROG: $PROXY_TPL is not staged in $PROXYTPLDIR - cannot apply it\n";
        exit 3;
    }
    print "==> putting each domain on the $PROXY_TPL nginx proxy template\n";
    for my $i ( 0 .. $#DOMAINS ) {
        my ( $d, $u ) = ( $DOMAINS[$i], $USERS[$i] );
        if ( sh_status_quiet( "$HESTIA/bin/v-change-web-domain-proxy-tpl", $u, $d, $PROXY_TPL ) == 0 ) {
            print "    proxy template applied: $d\n";
            $PROXY_MOVED++;
        }
        else {
            print {*STDERR} "    PROXY TEMPLATE FAILED: $d (user $u)\n";
            push @PROXY_FAILED, "$d (user $u)";
        }
    }
    return 1;
}

# port of lazysite-hestia-update-all.sh (lines 1595-1635)
# SM270: rebuild each vhost, BEFORE deploying. Deliberately between the template refresh and the
# deploy: the refresh puts the new template in place, the rebuild renders it (resetting docroot
# permissions on the way), and the deploy's permission sweep then repairs what the rebuild reset.
# Any other order leaves the site unwritable. SM1196: a domain on a refreshed template that this
# run does not manage (the cgi/fcgi flow) renders the old one just the same; this run neither
# deploys nor repairs it, so it says what to run (SM1236). SM1265: with --rebuild-exposed (and not
# --rebuild, which has just rebuilt every vhost) only the exposed vhosts are rebuilt, at the same
# place in the order for the same reason.
sub rollout_rebuild {
    if ($DO_REBUILD) {
        print "==> rebuilding vhosts (picks up the refreshed template)\n";
        for my $i ( 0 .. $#DOMAINS ) {
            my ( $d, $u ) = ( $DOMAINS[$i], $USERS[$i] );
            if ( sh_status_quiet( "$HESTIA/bin/v-rebuild-web-domain", $u, $d ) == 0 ) {
                print "    rebuilt: $d\n";
            }
            else {
                print {*STDERR} "    REBUILD FAILED: $d (user $u) - deploy will still run\n";
            }
        }
        for my $k (@NEED_REBUILD) {
            next unless length $k;
            my ( $ku, $kd ) = split m{/}, $k, 2;
            next if in_list( $kd, @DOMAINS );
            if ( sh_status_quiet( "$HESTIA/bin/v-rebuild-web-domain", $ku, $kd ) == 0 ) {
                print "    rebuilt: $kd\n";
                print "    rebuilt outside this rollout - now run: " . cli_cmd() . " repair --domain $kd (a rebuild resets the docroot permissions, SM270)\n";
            }
            else {
                print {*STDERR} "    REBUILD FAILED: $kd (user $ku)\n";
            }
        }
    }
    @AUTO_REBUILT = ();
    if ( $DO_REBUILD_EXPOSED && !$DO_REBUILD ) {
        print "==> rebuilding the vhosts that pass X-Forwarded-For through (--rebuild-exposed)\n";
        rebuild_exposed();
        print "    none of the in-scope sites is exposed - nothing rebuilt.\n" unless @AUTO_REBUILT;
    }
    return 1;
}

# port of lazysite-hestia-update-all.sh (lines 1637-1677)
# DEPLOY EACH. Per-site exit: 0 = updated, 4 = skipped by the site's update channel (stable site,
# edge release), 5 = installed and NOT serviceable (the health check still fails after the
# deploy's repair), anything else = failed - Q16f: 4 USED TO MEAN TWO THINGS (install.pl exits 4
# for "installed, not serviceable", SM933), and a site that upgraded and failed its health check
# was listed as "skipped (channel)"; the deploy maps it to 5 at its boundary, and 5 is its own
# column: the site took the release and needs a human, so it is not a skip and not a retryable
# install failure (exit 2 at the end, not 1). Any status the deploy does not say is "FAILED
# (status N)" - ruling 356's 6, installed and serving on lazysite-app with the pool not started,
# among them. SM1307: the per-site deploy passes --force-security to install.pl. n881: the deploy
# puts its pool notes in the findings file, so the quiet report carries one line for a pool
# switched on or off.
#
# The per-site deploy is this tool's own `deploy` (cmd_deploy), run in a child process so that its
# exits are its status and its output is what run_quiet captures, where the script runs
# lazysite-hestia-deploy.sh. A site's failure is reported and the run continues.
sub rollout_deploy {
    $ENV{LAZYSITE_FORCE_SECURITY} = 1 if $FORCE_SECURITY;
    $OK = 0;
    ( @SKIPPED, @FAILED, @UNSERVICEABLE, @RESULTS ) = ();
    for my $i ( 0 .. $#DOMAINS ) {
        my ( $d, $u ) = ( $DOMAINS[$i], $USERS[$i] );
        $ENV{LAZYSITE_FINDINGS_FILE} = $FINDINGS_FILE // '';
        my $rc = run_quiet(
            $d,
            sub {
                local @ARGV = ( $u, $d );
                return cmd_deploy();
            }
        );
        if ( $rc == 0 ) {
            $OK++;
            push @RESULTS, 'updated';
        }
        elsif ( $rc == 4 ) {
            push @SKIPPED, $d;
            push @RESULTS, 'skipped (channel)';
        }
        elsif ( $rc == 5 ) {
            push @UNSERVICEABLE, $d;
            push @RESULTS,       'NOT SERVICEABLE';
        }
        else {
            push @FAILED,  $d;
            push @RESULTS, "FAILED (status $rc)";
        }
    }
    return 1;
}

# What the re-apply and the dry run did (the script's REAPPLIED, REAPPLY_FAILED, DRY_FOUND,
# DRY_FAILED, DRY_SETTLED).
our ( $REAPPLIED, @REAPPLY_FAILED, @DRY_FOUND, @DRY_FAILED, $DRY_SETTLED );

# port of lazysite-hestia-update-all.sh (lines 1679-1727)
# Re-apply access rules so protected content leaves the docroot - the upgrade step that no package
# can perform (--reapply-acls). Runs only on sites that ACTUALLY UPGRADED: a site skipped by its
# update channel is still on its old version, where the private store may not exist at all, and one
# that failed to upgrade is no better. Each site is swept AS ITS OWN USER (the SM139 principle:
# root would leave root-owned files in a tree the CGI must write). SM889 residue: THROUGH
# run_quiet, like every other per-site phase - a genuine refusal still matches NOISE_RE and is
# collected, a failure still prints its whole output, and the one aggregate line says how many
# were re-applied.
sub rollout_reapply {
    $REAPPLIED      = 0;
    @REAPPLY_FAILED = ();
    if ($DO_REAPPLY) {
        $ACLTOOL = "$STAGE/tools/lazysite-acl.pl";
        if ( !-f $ACLTOOL ) {
            print {*STDERR} "==> re-apply: $ACLTOOL missing in the staged release; skipping.\n";
        }
        else {
            print "\n";
            print "==> re-applying access rules (moves protected content out of the docroot)\n";
            for my $i ( 0 .. $#DOMAINS ) {
                my ( $d, $u ) = ( $DOMAINS[$i], $USERS[$i] );
                next if in_list( $d, @SKIPPED );
                next if in_list( $d, @FAILED );

                # The list's docroot for this site, carried from discovery.
                my $dr = $DOCS[$i];
                if ( !-d $dr ) {
                    print {*STDERR} "    no docroot at $dr; skipping $d\n";
                    next;
                }
                if ( run_quiet( $d, 'sudo', '-u', $u, 'perl', $ACLTOOL, 'reapply', '--docroot', $dr, '--actor', 'local', '--apply' ) == 0 ) {
                    $REAPPLIED++;
                }
                else {
                    push @REAPPLY_FAILED, $d;
                }
            }
            printf "==> re-applied on %d site(s).  Failed %d.\n", $REAPPLIED, scalar @REAPPLY_FAILED;
            print 'REAPPLY FAILED: ' . join( ' ', @REAPPLY_FAILED ) . "\n" if @REAPPLY_FAILED;
        }
    }
    else {
        print "==> access rules: not re-applied (no --reapply-acls); content protected before 0.10.9 keeps its files in the docroot.\n";
    }
    return 1;
}

# port of lazysite-hestia-update-all.sh (lines 1729-1758)
# SM1238: the SM296 dry run, per site. The same sites and the same user as the apply above; it
# moves nothing. A NOT MOVED line is a finding, and the run exits 2 if there is one.
sub rollout_acl_dry_run {
    @DRY_FOUND   = ();
    @DRY_FAILED  = ();
    $DRY_SETTLED = 0;
    return 1 unless $DO_REAPPLY_DRY;
    $ACLTOOL = "$STAGE/tools/lazysite-acl.pl";
    if ( !-f $ACLTOOL ) {
        print {*STDERR} "==> acl dry run: $ACLTOOL missing in the staged release; skipping.\n";
        return 1;
    }
    print "\n";
    print "==> acl dry run (SM296): which stored rules still have their files in the document root\n";
    for my $i ( 0 .. $#DOMAINS ) {
        my ( $d, $u ) = ( $DOMAINS[$i], $USERS[$i] );
        next if in_list( $d, @SKIPPED );
        next if in_list( $d, @FAILED );
        my $dr = $DOCS[$i];
        if ( !-d $dr ) {
            print {*STDERR} "    no docroot at $dr; skipping $d\n";
            next;
        }
        acl_dry_run_site( $d, $u, $dr );
        if    ( $DRY_VERDICT eq 'found' )  { push @DRY_FOUND, $d }
        elsif ( $DRY_VERDICT eq 'failed' ) { push @DRY_FAILED, $d }
        else                               { $DRY_SETTLED++ }
    }
    printf "==> acl dry run: %d site(s) with content not moved, %d settled, %d could not run.\n", scalar @DRY_FOUND, $DRY_SETTLED, scalar @DRY_FAILED;
    printf "  NOT MOVED on: %s (each path is under findings; --reapply-acls moves them)\n", join( ' ', @DRY_FOUND ) if @DRY_FOUND;
    printf "  DRY RUN FAILED: %s\n", join( ' ', @DRY_FAILED ) if @DRY_FAILED;
    return 1;
}

# What the repair and the probe found (the script's _rep_clean, _rep_fixed, _rep_human, REPAIR_RC,
# _probe_ok, _probe_bad, _probe_none, _probe_residue, ACL_PROBE_RC).
our ( $REP_CLEAN, $REP_HUMAN, $REPAIR_RC, $PROBE_OK, $PROBE_BAD, $PROBE_NONE, $PROBE_RESIDUE_COUNT, $ACL_PROBE_RC );

# port of lazysite-hestia-update-all.sh (lines 1760-1819)
# Health repair and the outside-in probe, via the CLI. SM321: they are `lazysite repair` and
# `lazysite probe`, addressing sites through the registry or this host's own site list; this
# sequences them. SM345: --domain per IN-SCOPE site, never --all - `repair` WRITES, and an edge
# rollout that addressed every site repaired sites sitting on stable; a site is either in scope
# for this release or it is left alone. SM1457: a site whose repair came back clean has had its
# check read in full, so its record (the baseline for the next rollout) can be written.
# SM912 P2: THREE COLUMNS, because the probe has three answers: clean, exposed, and could not run
# (SM1237: probe_site reads the verdict from the probe's own words and puts the reason for each
# could-not-run among the findings). DO_ACL_PROBE=0 skips the probe (SM317).
sub rollout_health {
    return 1 unless -f $LZS;
    print "==> health: repair, then probe (in-scope sites only)\n";
    ( $REP_CLEAN, $REP_HUMAN ) = ( 0, 0 );
    %RECORD_OK = ();
    for my $i ( 0 .. $#DOMAINS ) {
        my $rc = run_quiet( "repair $DOMAINS[$i]", 'perl', $LZS, 'repair', '--domain', $DOMAINS[$i] );
        if ( $rc == 0 ) {
            $REP_CLEAN++;
            $RECORD_OK{ $DOMAINS[$i] } = 1;
            settle_after_repair($i);
        }
        else {
            $REP_HUMAN++;
            $REPAIR_RC = 1;
        }
    }
    my $probe = length( $ENV{DO_ACL_PROBE} // '' ) ? $ENV{DO_ACL_PROBE} : 1;
    if ( $probe eq '1' ) {
        ( $PROBE_OK, $PROBE_BAD, $PROBE_NONE, $PROBE_RESIDUE_COUNT ) = ( 0, 0, 0, 0 );
        for my $i ( 0 .. $#DOMAINS ) {
            $PROBE_TOOL_FAILED = '';
            probe_site( $DOMAINS[$i] );
            if ( $PROBE_VERDICT eq 'ok' ) {
                $PROBE_OK++;
                $PROBE_RESIDUE_COUNT++ if length $PROBE_RESIDUE;
            }
            elsif ( $PROBE_VERDICT eq 'exposed' ) {
                $PROBE_BAD++;
                $ACL_PROBE_RC = 1;
            }
            else {
                $PROBE_NONE++;
                $ACL_PROBE_RC = 1 if length $PROBE_TOOL_FAILED;
            }
        }
    }
    return 1;
}

# What the summary counted (the script's _chk_clean, _chk_warn, _vh_rebuild, _xff_bad).
our ( $CHK_CLEAN, $CHK_WARN, $VH_REBUILD, $XFF_BAD );

# port of lazysite-hestia-update-all.sh (lines 1821-1895)
# The lists printed AFTER the repair, which can clear a NOT SERVICEABLE (SM1239); the front end's
# line (SM283); and the SUMMARY: the same candidates, with what actually happened to each. CHECK
# and VHOST as they stand AFTER the rollout: the check is read-only and runs once per in-scope
# site that installed (Q16f: a site that installed and is not serviceable is checked too - it runs
# this release, and its check is the finding); the vhost is re-read, because --rebuild and --proxy
# render it again on the way. Then the repair, probe, check and vhost lines, the X-Forwarded-For
# finding's, and the findings (report_findings).
sub rollout_summary {
    print 'SKIPPED (stable site, edge release not installed): ' . join( ' ', @SKIPPED ) . "\n" if @SKIPPED;
    print 'FAILED to upgrade: ' . join( ' ', @FAILED ) . "\n" if @FAILED;
    print 'NOT SERVICEABLE (installed; the health check still fails - needs a human): ' . join( ' ', @UNSERVICEABLE ) . "\n" if @UNSERVICEABLE;
    print 'FORCED IN (security release, --force-security, past their update_channel): ' . join( ' ', @FORCED ) . "\n" if @FORCED;
    print "\n";
    if ($DO_PROXY) {
        printf "==> front end: %d domain(s) now on the %s proxy template\n", $PROXY_MOVED, $PROXY_TPL;
        if (@PROXY_FAILED) {
            print "  NOT MOVED: $_\n" for @PROXY_FAILED;
            print "  These still serve gated static files directly (SM283).\n";
        }
    }
    else {
        print "==> front end: not checked or changed (no --proxy); a domain not on $PROXY_TPL serves protected statics publicly (SM283).\n";
    }

    # --- SUMMARY: the same candidates, with what actually happened to each ---
    print "\n";
    printf "==> SUMMARY: %s\n", $NEWVER;
    print "\n";
    sum_head();
    ( $CHK_CLEAN, $CHK_WARN, $VH_REBUILD, $XFF_BAD ) = ( 0, 0, 0, 0 );
    for my $i ( 0 .. $#DOMAINS ) {
        my $chk = '-';
        my $res = $RESULTS[$i] // '';
        if ( -f $LZS && ( $res eq 'updated' || $res eq 'updated (repaired)' || $res eq 'NOT SERVICEABLE' ) ) {
            $chk = check_verdict( $DOMAINS[$i] );
            if   ( $chk eq 'clean' ) { $CHK_CLEAN++ }
            else                     { $CHK_WARN++ }
        }
        my $vh = vhost_state( $USERS[$i], $DOMAINS[$i] );
        $VH_REBUILD++ if $vh eq 'rebuild';
        $XFF_BAD++    if record_xff_exposure( $USERS[$i], $DOMAINS[$i], $DOCS[$i] // '' );
        sum_row( $DOMAINS[$i], ( length( $VERS[$i] // '' ) ? $VERS[$i] : '?' ), $NEWVER, $chk, $vh, ( length $res ? $res : '?' ) );
    }
    sum_row( $_, '-', '-', '-', '-', 'not in scope (untouched)' ) for @OUT_OF_SCOPE;
    for my $i ( 0 .. $#EXC_D ) {
        sum_row( $EXC_D[$i], $EXC_V[$i], '-', '-', '-', 'excluded (untouched)' );
    }
    for my $i ( 0 .. $#ORPH_D ) {
        sum_row( $ORPH_D[$i], $ORPH_V[$i], '-', '-', '-', ORPH_NOTE() );
    }
    print "\n";
    printf "  %d updated, %d failed, %d not serviceable, %d skipped, %d out of scope, %d excluded, %d orphaned\n",
        $OK, scalar @FAILED, scalar @UNSERVICEABLE, scalar @SKIPPED, scalar @OUT_OF_SCOPE, scalar @EXC_D, scalar @ORPH_D;
    printf "  repair: %d clean, %d need a human\n", $REP_CLEAN // 0, $REP_HUMAN // 0 if defined $REP_CLEAN;
    if ( defined $PROBE_OK ) {
        printf "  probe:  %d clean%s, %d exposed, %d could not run%s\n",
            $PROBE_OK // 0,
            ( ( $PROBE_RESIDUE_COUNT // 0 ) > 0 ? sprintf( ' (%d cache residue, clears itself)', $PROBE_RESIDUE_COUNT ) : '' ),
            $PROBE_BAD // 0, $PROBE_NONE // 0,
            ( ( $PROBE_NONE // 0 ) > 0 ? ' (the reason for each is under findings: "probe could not run")' : '' );
    }
    printf "  check:  %d clean, %d with warnings or failures (%s check --domain D shows each)\n", $CHK_CLEAN, $CHK_WARN, cli_cmd() if -f $LZS;
    printf "  vhost:  %d site(s) render an older template - rebuild them to take this release's front-end rules (--rebuild, or v-rebuild-web-domain USER DOMAIN then %s repair --domain DOMAIN)\n", $VH_REBUILD, cli_cmd() if $VH_REBUILD > 0;
    xff_summary_line($XFF_BAD);
    report_findings();
    print "  (quiet report; re-run with --verbose for every phase in full)\n" unless $VERBOSE;
    return 1;
}

# port of lazysite-hestia-update-all.sh (lines 1897-1947)
# SM344: TWO different facts, and they had one bit between them. 1 = THIS ROLLOUT FAILED: a
# site's install or proxy move or template refresh did not work; a retry is meaningful, because the
# thing that failed is the thing being retried. 2 = the rollout SUCCEEDED and the FLEET HAS
# FINDINGS: sites need repair, or the probe found content served that the engine refuses, or the
# dry run found content not moved, or a vhost exposes X-Forwarded-For; those are conditions the
# sites were in before this ran and are in afterwards; a retry changes nothing and a human is
# needed. SM317's requirement is kept exactly: an exposure is still non-zero, so a caller reading
# only $? cannot miss it. Q16f: a site that installed and is not serviceable is a finding of THIS
# rollout that needs a human - 2, not 1: re-running the install does not make the health check
# pass. Returns the exit status.
sub rollout_verdict {
    if ( @FAILED || @PROXY_FAILED || ( $TPL_FAILURES // 0 ) > 0 ) {
        print "\n";
        printf "ROLLOUT FAILED: %d site(s) failed to install, %d proxy move(s) failed, %d template refresh(es) failed.\n", scalar @FAILED, scalar @PROXY_FAILED, $TPL_FAILURES // 0;
        print "  A retry is meaningful - the operation that failed is the one being retried.\n";
        return 1;
    }
    if (@UNSERVICEABLE) {
        print "\n";
        printf "ROLLOUT INSTALLED, %d SITE(S) NOT SERVICEABLE: the release is in\n", scalar @UNSERVICEABLE;
        print "  place on them and their health check still fails after the repair:\n";
        print "    $_\n" for @UNSERVICEABLE;
        print '  They need a human (' . cli_cmd() . " check --domain D names each failure);\n";
        print "  re-running this deploy will not change them, and neither will cutting\n";
        print "  another version.\n";
        return 2;
    }
    if ( ( $REPAIR_RC // 0 ) != 0 || ( $ACL_PROBE_RC // 0 ) != 0 || ( $XFF_BAD // 0 ) != 0 || @DRY_FOUND || @DRY_FAILED ) {
        print "\n";
        print "ROLLOUT SUCCEEDED, FLEET HAS FINDINGS: every site that accepted this\n";
        print "  release installed and verified. The findings above are conditions the\n";
        print "  fleet was already in - re-running this deploy will not change them, and\n";
        print "  neither will cutting another version. They need a human.\n";
        return 2;
    }
    return 0;
}

# port of lazysite-hestia-update-all.sh (lines 145-1947): the rollout, composed in the script's
# order. Returns the exit status (0 every site updated and nothing found; 1 the rollout failed, a
# site's install, a proxy move or a template refresh, and a retry is meaningful; 2 it succeeded and
# the fleet has findings, or a site is installed and not serviceable, and a human is needed); the
# steps exit for the others as the script does (2 a mistake in the invocation, 1 not root, 3 the
# proxy template not staged, 0 nothing to do or --list).
sub cmd_rollout {
    $| = 1;
    rollout_args(@ARGV);
    rollout_require_root();
    rollout_host();
    rollout_findings_file();
    rollout_discover();
    rollout_scope();
    rollout_table();
    rollout_in_scope();
    rollout_templates();
    rollout_proxy();
    rollout_rebuild();
    rollout_deploy();
    rollout_reapply();
    rollout_acl_dry_run();
    rollout_health();
    rollout_summary();
    return rollout_verdict();
}

## use critic

# (the rollout ports end here)

__END__

=head1 NAME

lazysite-hestia-domain - HestiaCP panel-side provisioning for lazysite domains

=head1 SYNOPSIS

  lazysite-hestia-domain add USER DOMAIN [--channel edge|beta|stable|certified]
                             [--policy auto|manual] [--fcgi]
                             [--workers N] [--max-requests N] [--daemon] [--starter]
  lazysite-hestia-domain deploy USER DOMAIN [--sysop NAME]
                             [--channel edge|beta|stable|certified] [--pool on|off]
  lazysite-hestia-domain rollout [--list] [--verbose|-v] [--templates] [--rebuild]
                             [--rebuild-exposed] [--proxy] [--reapply-acls]
                             [--reapply-acls-dry-run] [--force-security]
  lazysite-hestia-domain remove DOMAIN
  lazysite-hestia-domain list

=head1 DESCRIPTION

The Hestia integration command shipped by the C<lazysite-hestia> package
(SM139 increment 4). It is B<root-run by design>: it is the panel-side
integrator, doing the few things only root can do on a Hestia host and
then B<dropping to the site user> (C<sudo -n -u USER>) for everything
that writes into the site tree - the SM139 principle (no root writes
into site trees) holds throughout, so ownership in the site tree is
correct by construction.

It replaces the hand-run C<installers/hestia> deploy scripts of the
tarball era; the runbook (F<installers/hestia/INSTALL-RUNBOOK.md>)
describes the full packaged onboarding.

=head1 VERBS

=over 4

=item B<add> USER DOMAIN [--channel edge|beta|stable|certified] [--policy auto|manual] [--fcgi] [--workers N] [--max-requests N] [--daemon] [--starter]

Onboard an existing Hestia web domain (create it in Hestia first). As
root it prepares the panel-specific layout: the C<extensions/>, C<tools/>
and C<lib/> siblings inside the 0551-locked domain root, and the docroot
and cgi-bin handed to C<USER:www-data> with setgid dirs so files the
site user creates inherit the web group. It then drops to USER and runs
C<lazysite provision --docroot ... --cgibin ... --domain DOMAIN>
(passing C<--channel>/C<--policy> through, and C<--starter> to add
lazysite's starter pages, which a new site otherwise has none of - SM1285),
tightens the secrets dirs
(C<lazysite/auth>, C<lazysite/forms>) to 2770, and writes the site
registry entry at F</etc/lazysite/sites.d/DOMAIN>.

With C<--fcgi> it also writes F</etc/lazysite/pools/DOMAIN.conf>
(C<DOCROOT=>, C<USER=>, C<GROUP=>, C<WORKERS=>, C<MAX_REQUESTS=> - the
keys C<lazysite-pool.pl> consumes) and runs
C<systemctl enable --now lazysite@DOMAIN>, giving the domain a
persistent FastCGI pool on F</run/lazysite/DOMAIN.sock>.

A pool conf may also set C<CPU_QUOTA=> (a percentage such as C<150%>),
C<MEMORY_MAX=> (a size such as C<768M>) and C<RELAY_NICE=> (0 to 19). The
C<deploy> verb checks them, writes C<CPUQuota=> and C<MemoryMax=> into
F</etc/systemd/system/lazysite@DOMAIN.service.d/50-limits.conf> (and removes
that file when neither is set), and runs C<systemctl daemon-reload>; the
limits take effect when the pool next restarts. C<RELAY_NICE=> is the
launcher's. Unset is no limit.

With C<--daemon> it also writes F</etc/lazysite/daemon/DOMAIN.conf>
(C<DOCROOT=>, C<USER=> - the keys C<lazysited@.service> consumes) and
runs C<systemctl enable --now lazysited@DOMAIN>, giving the domain its
persistent runtime (SM666). This is the host's half of two switches:
the runtime does nothing until the site's sysop enables the C<daemon>
extension on the Extension Manager page and names a C<daemon_job_user>
holding C<run_jobs>. With the extension off the unit starts, exits 0 and
stays quiet, so enabling it at onboarding costs nothing.

It finishes by printing the two template-application commands
(C<v-change-web-domain-tpl USER DOMAIN lazysite-cgi|lazysite-fcgi yes>
and C<v-change-web-domain-proxy-tpl USER DOMAIN lazysite-proxy>);
applying them is deliberately left to the sysop because each forces
a Hestia vhost rebuild.

Both are needed, and the second is the one that is easy to skip. On
Hestia the request path is nginx to Apache. lazysite's access rules
live in the Apache template, while Hestia's stock nginx proxy serves a
fixed list of static B<extensions> straight off the docroot - so a
protected section gates its pages and publishes its images, PDFs and
archives, with nothing in the manager or the audit trail to say so
(SM283). C<lazysite-proxy> hands those requests back to Apache
whenever the site has an ACL store, and leaves a site without one
serving statics directly as before.

=item B<deploy> USER DOMAIN [--sysop NAME] [--channel edge|beta|stable|certified] [--pool on|off]

The whole install or upgrade of a Hestia domain in one command, run from the debs
(SM1540): a port of the tarball's F<lazysite-hestia-deploy.sh>, which it replaces, with
the release at F</usr/share/lazysite> and the Hestia templates at
F</usr/share/lazysite-hestia/templates>. A new domain is installed; an existing one,
from either flow (the tarball's included), is adopted and upgraded, not refused.

On a first deploy it applies the C<lazysite-app> web template and the C<lazysite-proxy>
nginx template; then, every time, it makes the site user own what the install writes,
runs C<install.pl> as that user (C<--mode provision> or C<upgrade>), checks the installed
code against the release's manifest, writes the install-origin marker, and, on a first
deploy, sets C<site_url> to C<https://DOMAIN>, the update channel (with C<--channel>)
and the registry entry. It sets the directory modes the CGI needs, puts a
C<lazysite-app> site on the FastCGI pool (no option is needed; the pool conf, the
templates, a pool that answers on its socket and an Apache that sends pages to it are
all checked before the site is moved, and a pool that fails leaves the site on
C<lazysite-app> with one line saying why: before a pool is started the site's own
processor is compiled as the site user and a perl module it lacks is named with its Debian
package, and when the pool does not answer the unit's last journal lines are quoted),
provisions the persistent runtime, runs the
health check with C<--fix>, and with C<--sysop NAME> makes that person the first
operator and prints a full C<https://DOMAIN/claim?...> link. C<--pool off> is the
per-site opt-out, kept in the registry entry; C<--pool on> clears it.

Exit status: 0 installed and serviceable; 1 the install or its verification failed;
2 a mistake in the invocation (or the user is not a Hestia user); 4 skipped by the
site's update channel, nothing touched; 5 installed, and the health check still names
a failure after its repair (a human is needed); 6 installed and serving on C<lazysite-app>,
but the FastCGI pool did not start (the summary says FAIL and why; ruling 356).
C<LAZYSITE_FORCE_SECURITY=1> passes a
security release past the channel, C<LAZYSITE_APPLY_TEMPLATE=1> re-applies
C<lazysite-app> on an existing site, C<LAZYSITE_STARTER=1> adds the starter pages to a new
one, and C<LAZYSITE_RELOAD_NGINX=1> reloads nginx afterwards.

=item B<rollout> [--list] [--verbose|-v] [--templates] [--rebuild] [--rebuild-exposed] [--proxy] [--reapply-acls] [--reapply-acls-dry-run] [--force-security]

Update every lazysite site on the host from the release this package ships
(F</usr/share/lazysite>): the deb host's replacement for the tarball's
C<lazysite-hestia-update-all.sh>, with its options, its table and summary
and its exit statuses. It finds the sites Hestia puts on the lazysite
template (and names the ones with an install marker and no template, and
the ones with no registered site, which it leaves alone), says which of
them this release is for (the update channel decides; C<--force-security>
passes a security-critical release past it), and runs the B<deploy> verb
for each, then C<lazysite repair> and C<lazysite probe> per site, and ends
with one summary and the findings grouped by what they say.
C<--list> shows the table and changes nothing; C<--templates> refreshes
Hestia's lazysite templates (a shared file, so it cannot be scoped);
C<--rebuild> (which implies C<--templates>) rebuilds the vhosts before the
deploy; C<--rebuild-exposed> rebuilds only the vhosts that pass
X-Forwarded-For through; C<--proxy> (which implies C<--templates>) puts each
site on the C<lazysite-proxy> nginx template; C<--reapply-acls> and
C<--reapply-acls-dry-run> re-apply, or only check, the stored access rules.
Exit status: 0 every site updated and nothing found; 1 the rollout failed (a
site's install, a proxy move or a template refresh) and a retry is
meaningful; 2 it succeeded and the fleet has findings, or a site is installed
and not serviceable, and a human is needed (also a mistake in the
invocation); 3 the proxy template is not staged.

=item B<takeover>

Run by the package's postinst on every C<configure>, not by hand. On a host the tarball flow
installed (the pool launcher at F</usr/local/lib/lazysite/tools/lazysite-pool.pl>, or a
C<lazysite@.service>, C<lazysited@.service> or C<lazysited@.timer> in F</etc/systemd/system>
that names F</usr/local/lib/lazysite> or is a copy a release shipped) it records
C<origin=deb>, the installed version (C<version=>, rewritten on every run), C<adopted-from=tarball>,
the version it found (C<adopted-version=>, written once) and what it found in
F</var/lib/lazysite/install-origin>, then does only what cannot interrupt serving: each of those
four files that is, by sha256, a copy some tarball release shipped (the list is
F</usr/share/lazysite-hestia/tarball-shipped.sha256>) is kept under
F</var/lib/lazysite/adopted> with a line in its C<manifest> saying where it came from, and then
the unit is removed or the launcher is replaced by a link to the package's. One
C<systemctl daemon-reload> follows when a unit was removed. A file that matches no shipped copy is
the operator's, stays, and is named. No pool or runtime is stopped, started or restarted: they move
to the package's launcher and units at the next B<rollout>. Run again it changes nothing and says
nothing. On a host with no tarball install it only writes the marker (C<origin=deb>) when there is
none. The package's postrm puts the kept files back when the package is removed. Root only.

=item B<remove> DOMAIN

Stop and disable the C<lazysite@DOMAIN> pool and the C<lazysited@DOMAIN>
runtime, whichever are configured, delete their configs and the
registry entry, and put the domain back on the Hestia web template and
nginx proxy template it had before its first C<deploy> (n970). The deploy
records them in the registry entry as C<prior_template=> and
C<prior_proxy=> (the first time only: a recorded value is never replaced,
and a domain already on a lazysite template at its first deploy records
none); C<remove> sets them back with
C<v-change-web-domain-tpl USER DOMAIN TEMPLATE yes> and
C<v-change-web-domain-proxy-tpl USER DOMAIN TEMPLATE>, and says what it
set. With nothing recorded it changes no template, says so, and names
C<v-change-web-domain-tpl USER DOMAIN default yes> as the usual choice. A
failing Hestia command is reported with the command to run by hand, and the
removal goes on. The docroot is B<never> deleted - the site's files stay in
place and become inert once the domain is off lazysite's template.

=item B<list>

List the registered sites; a pass-through to C<lazysite sites>.

=back

=head1 ENVIRONMENT

C<LAZYSITE_HESTIA_HOME> (Hestia home base, default C</home> - match a
custom Hestia C<HOMEDIR>), C<LAZYSITE_REGISTRY_DIR> (default
C</etc/lazysite/sites.d>), C<LAZYSITE_POOLS_DIR> (default
C</etc/lazysite/pools>), C<LAZYSITE_DAEMON_DIR> (default
C</etc/lazysite/daemon>), C<LAZYSITE_INSTALL_ORIGIN> (the install-origin marker, default
C</var/lib/lazysite/install-origin>), C<LAZYSITE_WEB_GROUP> (default C<www-data>),
C<LAZYSITE_RELEASE_DIR> (the release C<deploy> installs from, default
C</usr/share/lazysite>) and C<LAZYSITE_HESTIA> (where Hestia is, default
C</usr/local/hestia>). For B<takeover>: C<LAZYSITE_TARBALL_UNIT_DIR> (default
C</etc/systemd/system>), C<LAZYSITE_POOL_LAUNCHER_DIR> (default
C</usr/local/lib/lazysite/tools>), C<LAZYSITE_ADOPTED_DIR> (default
C</var/lib/lazysite/adopted>), C<LAZYSITE_TARBALL_SHIPPED> (the list of shipped copies) and
C<LAZYSITE_DEB_LAUNCHER> (default C<RELEASE_DIR/tools/lazysite-pool.pl>).

=head1 EXIT STATUS

0 on success; 1 on refusals and failures; 2 on usage errors.

=head1 SEE ALSO

lazysite(1), and F</usr/share/doc/lazysite-hestia/README.Debian> for the
3-step domain onboarding and the shipped web templates.

=cut

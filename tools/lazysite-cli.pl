#!/usr/bin/perl
# tools/lazysite-cli.pl - the `lazysite` host CLI (SM139 increments 1+2).
#
# A thin dispatcher over the existing tools: provision/upgrade wrap
# install.pl, check/users/dev pass through to the tools/ scripts. The deb
# (lazysite-common) installs this as /usr/bin/lazysite next to the engine
# payload at /usr/share/lazysite; run from a git checkout or an unpacked
# tarball it finds the payload relative to $0 instead, so both worlds get
# the same front door.
#
# The one load-bearing principle (SM139): no root writes into site trees.
# provision and single-site upgrade REFUSE to run as root. The verbs that may
# run as root are the ones that DROP to each site's owner (sudo -u) before
# touching a site tree: `upgrade --all`, `migrate-engine-tree --all` and
# `probe`. Ownership is correct by construction - no chown-after pass, no
# lazysite-check --fix as a routine step.
#
# Site registry: provision records each site as one INI-ish file at
# /etc/lazysite/sites.d/<domain> (docroot=, cgibin=, owner=, channel=) so
# `upgrade --all` and fleet tooling can enumerate sites without guessing
# paths. Registration is best-effort: when the registry directory is
# missing or not writable (deb installs create it root-owned), provisioning
# still succeeds and the file for the admin to drop in is printed.
#
# Core-only Perl; no CPAN deps.

use strict;
use warnings;
use Cwd            qw(abs_path);
use File::Basename qw(basename dirname);
use Getopt::Long   ();
use JSON::PP       ();

my $DEFAULT_REGISTRY_DIR = '/etc/lazysite/sites.d';

Getopt::Long::Configure( 'no_ignore_case', 'bundling_override' );

my $verb = shift @ARGV;

# SM1236: the tools this runs spell their hints the way the operator reached
# this one (invoked_as), unless a caller - the Hestia updater - already said.
$ENV{LAZYSITE_CLI} = invoked_as() unless length( $ENV{LAZYSITE_CLI} // '' );
$verb = defined $verb ? $verb : '';

if    ( $verb eq '' )                                     { usage(2) }
elsif ( $verb eq 'help' || $verb =~ /^-{0,2}help$|^-h$/ ) { usage(0) }
elsif ( $verb eq 'provision' )                            { exit cmd_provision() }
elsif ( $verb eq 'upgrade' )                              { exit cmd_upgrade() }
elsif ( $verb eq 'reinstall' )                            { exit cmd_reinstall() }
elsif ( $verb eq 'backups' )                              { exit cmd_backups() }
elsif ( $verb eq 'starter' )                              { exit cmd_starter() }
elsif ( $verb eq 'channel' || $verb eq 'policy' )         { exit cmd_site_setting($verb) }
elsif ( $verb eq 'sites' )                                { exit cmd_sites() }
elsif ( $verb eq 'check' ) {
    my $targets = extract_site_targets( \@ARGV );
    $targets
        ? run_tool_per_site( 'tools/lazysite-check.pl', $targets, \@ARGV )
        : run_tool( 'tools/lazysite-check.pl', @ARGV );
}
elsif ( $verb eq 'repair' ) { cmd_repair() }
elsif ( $verb eq 'probe' )  { cmd_probe() }
elsif ( $verb eq 'users' ) {

    # SM625: `users` was the last verb with no fleet addressing. SM321 gave
    # --domain/--all to `check` and `acl` because a sysop holds a site's
    # NAME, not its docroot; `repair`, `probe` and `migrate-engine-tree` have it
    # too. This one was left a pure pass-through - and it is the verb that
    # settles a capability decision, which is exactly the thing that arrives
    # across a whole fleet at once when a release adds capabilities to a group
    # that was seeded before them. Twenty-six sites, one decision, and the only
    # way to apply it was a shell loop.
    my $targets = extract_site_targets( \@ARGV );
    $targets
        ? run_tool_per_site( 'tools/lazysite-users.pl', $targets, \@ARGV )
        : run_tool( 'tools/lazysite-users.pl', @ARGV );
}
elsif ( $verb eq 'acl' ) {
    my $targets = extract_site_targets( \@ARGV );
    $targets
        ? run_tool_per_site( 'tools/lazysite-acl.pl', $targets, \@ARGV )
        : run_tool( 'tools/lazysite-acl.pl', @ARGV );
}
# SM842: handlers, form bindings, the schedule - and `convert`, which a fleet
# can run with --all when an upgrade reported something left unconverted.
elsif ( $verb eq 'handlers' ) {
    my $targets = extract_site_targets( \@ARGV );
    $targets
        ? run_tool_per_site( 'tools/lazysite-handlers.pl', $targets, \@ARGV )
        : run_tool( 'tools/lazysite-handlers.pl', @ARGV );
}
# SM887 F2: validation is an engine capability, so it has a verb like any
# other. No --domain/--all fan-out: this takes FILES, and a site-wide sweep is
# `lazysite check`'s job, not a second one that would drift from it.
elsif ( $verb eq 'validate' ) { run_tool( 'tools/lazysite-validate.pl', @ARGV ) }
elsif ( $verb eq 'migrate-engine-tree' ) { exit cmd_migrate_engine_tree() }
elsif ( $verb eq 'dev' )                 { run_tool( 'tools/lazysite-server.pl', @ARGV ) }
elsif ( $verb eq 'demo' )                { exit cmd_demo() }
elsif ( $verb eq 'version' )             { exit cmd_version() }
else {
    print {*STDERR} "lazysite: unknown verb '$verb'\n\n";
    usage(2);
}

# ---------- usage / errors ----------

sub usage {
    my ($rc) = @_;
    my $fh = ( $rc // 0 ) == 0 ? *STDOUT : *STDERR;
    print {$fh} <<'USAGE';
Usage: lazysite VERB [options]

Host-side lazysite management. The engine payload is located relative
to this executable: /usr/share/lazysite for the deb install, the
checkout/tarball root when run from a source tree.

Verbs:
  provision --docroot D --cgibin C [--domain NAME] [--channel edge|beta|stable|certified]
            [--policy auto|manual] [--dry-run] [--serving-group G] [--starter]
        Install a site that does not exist yet, from the host payload.
        Runs as the SITE USER, never root (ownership correct by
        construction), and records the site in the registry at
        /etc/lazysite/sites.d/. REFUSES a site that is already
        installed, and names the verb you wanted.
        (You install the PACKAGE; you provision a SITE.)
        --installdir DIR stands for --docroot DIR/public_html
        --cgibin DIR/cgi-bin (the HestiaCP layout) on this verb and
        the two below; it does not combine with either.
        ENDS BY RUNNING THE HEALTH CHECK and prints the verdict: a
        fresh site either says it passed or names its own fault, and
        the verb exits 4 when the files are installed and the site is
        not serviceable (`lazysite check --docroot D --fix` repairs
        what it may). --serving-group names the group the web server
        runs as, which is what the check compares the tree against;
        it defaults to www-data where that group exists. The same is
        true of the two verbs below. The install gives the serving
        group to everything it lays and the setgid bit to the
        directories, whatever the parent folder's group and mode; the
        site user must therefore be IN that group, and when it is not
        the verb stops before laying anything and prints the one
        command, run as root, that fixes it (usermod -aG GROUP USER).
        A new site has the system pages, the /docs manual (the engine
        serves it on every site) and a minimal home page it replaces
        by writing its own. --starter adds lazysite's own starter
        pages - the demos, sample contact and members pages and the
        starter's welcome page; the choice is recorded in the site's
        install state, so upgrades honour it without the flag.
        --no-starter is accepted and is the default.
  upgrade --docroot D [--cgibin C] [--force] [--dry-run] [--serving-group G]
        Move an installed site to the payload's version, as the site
        user. --cgibin defaults to the site's registry entry; a site
        with no entry (provisioned before the registry existed, or on
        a host where /etc/lazysite/sites.d was not writable) needs
        --cgibin as well, and the verb says so. REFUSES a docroot with
        nothing installed, and refuses when the site is already at
        this version - that is `reinstall`.
        --dry-run reports the plan and changes nothing - run it before
        committing an upgrade. Single-site only; it does not combine
        with --all.
  reinstall --docroot D [--cgibin C] [--dry-run] [--serving-group G]
        Re-lay this version's files over a site that already has it,
        leaving content, accounts and config alone. For a site whose
        engine files were edited or lost. REFUSES when the versions
        differ - changing version is an upgrade.
        (Not `repair`, which touches no files and fixes ownership,
        modes and missing directories instead.)
  backups --docroot D [--restore [--backup PATH]]
          [--restore-full FILE [--domain NAME] --cgibin C [--serving-group G]]
          [--create-full [--out DIR]]
        List the backups taken before each upgrade and reinstall, or
        put one back. --restore alone takes the most recent;
        --backup PATH takes that one. Restoring runs as the SITE
        USER, never root. It leaves runtime state (accounts, cache,
        logs) alone and invalidates the rendered HTML afterwards.
        --restore-full takes a manager "full" backup instead, and
        --domain rewrites the site's domain as it lands - the
        temporary-domain to final-domain migration path. That tarball
        carries the auth secrets, which is why it is a command here
        and not a button in the manager. It is the whole procedure:
        it lays the cgi-bin entry points from this release (so it
        needs --cgibin, or --installdir DIR for DIR/public_html and
        DIR/cgi-bin), applies the group and modes as provision does
        (--serving-group names the web server's group), and ends
        with the health check.
        --create-full takes that full backup: the one the manager's
        full-backup button takes, by the same code, as the SITE USER.
        It prints the archive's path, size and sha256 and exits 0
        (1, with the cause, when it could not be taken). It is written
        to the site's own lazysite/backups unless --out DIR names
        another directory, which is made when it does not exist and
        must be outside the docroot, the lazysite directory and the
        private store (exit 2 otherwise). The
        pair: take, then `backups --restore-full FILE` on the new
        site. The archive carries the auth secrets: keep it so.
  starter --docroot D (--list | --remove-unmodified [--dry-run])
        lazysite's starter pages on this site - the demos, the sample
        contact and members pages and the starter's welcome page, which a
        new site gets only with provision --starter. --list names each
        as unmodified or edited, by provenance: its
        `provenance: lazysite-starter` stamp, and its bytes against the
        checksum the install recorded (or the shipped one).
        --remove-unmodified removes the unmodified ones with their
        cached renders, and never an edited one; --dry-run says what it
        would remove. Runs as the SITE USER, never root.
  channel edge|beta|stable|certified --docroot D | --domain NAME | --all
        Set which builds a site accepts. The ladder is
        edge < beta < stable < certified: a site takes builds at its
        own maturity or above. To READ what a site is on, `sites`.
  policy auto|manual --docroot D | --domain NAME | --all
        Whether `upgrade --all` may touch this site. 'manual' is the
        default and means only a deliberate per-site upgrade does.
  upgrade --all [--force | --force-security]
        Upgrade every registered site. As root, drops to each site's
        owner via sudo -u; as a normal user, refuses unless every
        registered site belongs to you. Sites with update_policy
        'manual' (the default) are skipped unless --force is given;
        each site's update_channel is then enforced by the installer.
        --force-security overrides BOTH channel and policy, and is
        accepted only when the payload's release manifest declares
        "security_critical": true.
  sites
        List registered sites: owner, channel, policy, installed
        version, docroot. `sites --registered` prints only the names of
        the registry's entries, one per line (the Hestia updater asks it
        which domains have a registered site).
  check [args...]        Health/permissions doctor (lazysite-check.pl).
                         Takes --domain NAME or --all instead of --docroot:
                         the registry holds each site's docroot and cgibin, so
                         name the site rather than reconstructing its paths.
  users [args...]        Auth user management (lazysite-users.pl). Also takes
                         --domain NAME or --all, so one decision can be applied
                         across the fleet:
                           sudo lazysite users --all group-set \\
                             lazysite-admins housekeeping on
                         Every site gets the SAME command - which is what you
                         want for a capability decision, and is not what you
                         want for `add`. Preview with --all on a read-only
                         subcommand (`groups`, `list`) first.
  validate [--docroot D] [--json] [--strict] FILE...
        Check page SOURCE against the engine's own rules - front matter,
        unclosed component fences, template parse errors, form rules and
        delivery, HTML that belongs in a layout, values that should
        probably not be public. Exits 1 on an issue, so it can gate a
        publish. --docroot when there is a site: two checks need one and
        say so when it is missing rather than passing silently.
  repair --docroot D | --domain NAME | --all [--dry-run]
        Run the doctor, apply its safe fixes, then CHECK AGAIN and
        report the state AFTER the repair, per site.
  probe --docroot D | --domain NAME | --all
        Ask each site's live front door whether a protected path is
        actually refused. As root, drops to the site's owner.
  migrate-engine-tree --docroot D | --all [--apply] [--min-version V]
        Move a site's lazysite/ tree OUT of the document root, to
        <docroot>-lazysite. Reports what it would do unless --apply is
        given. --all walks the registry; as root it drops to each
        site's owner. --min-version skips sites below that version, so
        a fleet can be migrated as the release rolls through its
        channels. Reversible with --back.
  acl [args...]          Per-path access (also --domain NAME | --all):
                         who may read or write a file,
        a folder, or the whole site (lazysite-acl.pl). Same rules and
        same store as the manager, the control API and MCP.
  handlers [args...]     Delivery handlers, form bindings and the schedule
                         (also --domain NAME | --all), and `convert`, the
        upgrade's conversion (lazysite-handlers.pl). Same rules as the
        manager, the control API and MCP.
  dev [args...]          Local dev server (lazysite-server.pl).
  demo [--port N] [--dir PATH]
        Instant try-it: fresh-install a scratch site (default
        ~/lazysite-demo) as the current user and serve it on the dev
        server (default port 8080). Never runs as root. Re-running
        reuses the site; remove it with rm -rf when done.
  version                Payload version, channel and location.
  help                   This help.

Examples:
  sudo -u siteuser lazysite provision \
      --docroot /home/siteuser/web/example.com/public_html \
      --cgibin  /home/siteuser/web/example.com/cgi-bin \
      --domain  example.com
  lazysite check --docroot /var/www/html --fix
  sudo lazysite upgrade --all

Full documentation: perldoc lazysite (or man lazysite).
USAGE
    exit( $rc // 0 );
}

sub fail {
    my ($msg) = @_;
    $msg =~ s/\n?$/\n/;
    print {*STDERR} "lazysite: $msg";
    exit 1;
}

# A mistake in the INVOCATION, as opposed to something that went wrong while
# working. Exit 2, the same as an unknown verb, because it is the same class of
# mistake made at the same moment by the same person - and the same code every
# other lazysite tool uses for it.
sub usage_error {
    my ($msg) = @_;
    $msg =~ s/\n?$/\n/;
    print {*STDERR} "lazysite: $msg";
    exit 2;
}

# ---------- payload / identity helpers ----------

# Locate the engine payload relative to $0 (no configuration, works from
# every install shape):
#   /usr/bin/lazysite                 -> ../share/lazysite  (deb)
#   CHECKOUT/tools/lazysite-cli.pl    -> ..                 (git / tarball)
#   PAYLOAD/tools/lazysite-cli.pl     -> ..                 (payload direct)
my $PAYLOAD_ROOT;

sub payload_root {
    return $PAYLOAD_ROOT if defined $PAYLOAD_ROOT;
    my $bin = dirname( abs_path($0) );
    for my $cand ( "$bin/..", $bin, "$bin/../share/lazysite" ) {
        my $abs = abs_path($cand);
        next unless defined $abs && -d $abs;
        if ( -f "$abs/install.pl" && -f "$abs/VERSION" ) {
            $PAYLOAD_ROOT = $abs;
            return $abs;
        }
    }
    fail( 'cannot locate the engine payload (install.pl + VERSION) near '
            . "$bin - expected /usr/share/lazysite or a source checkout" );
}

# SM899 R1: HOW THE OPERATOR REACHED THIS, so a hint can be typed back.
#
# Every refusal names the command to run instead, and every one of them said
# `lazysite ...`. On a tarball host there is no `lazysite` on PATH - the
# operator got here as `perl /tmp/lazysite-0.14.3/tools/lazysite-cli.pl`, and
# the first thing they asked after reading the hint was where that command
# existed. install.sh already spells its signpost the way it was reached; this
# is the same rule for the verbs. Typed as `lazysite` (the deb's /usr/bin
# entry, or any link by that name) it is `lazysite`; reached by path it is
# `perl` and the absolute path, which works from any directory.
sub invoked_as {
    return 'lazysite' if basename($0) eq 'lazysite';
    my $me = abs_path($0) // $0;
    return "perl $me";
}

# The payload's release manifest, decoded; undef for a bare checkout (no
# manifest built). Shared by version, --force-security and the sites verb.
sub payload_manifest {
    my $path = payload_root() . '/release-manifest.json';
    open my $fh, '<:raw', $path or return undef;
    my $text = do { local $/; <$fh> };
    close $fh;
    my $m = eval { JSON::PP::decode_json($text) };
    return ref $m eq 'HASH' ? $m : undef;
}

sub current_user {
    my $name = getpwuid($>);
    return defined $name ? $name : "uid$>";
}

sub running_as_root {
    # LAZYSITE_CLI_FAKE_ROOT is a TEST-ONLY override so the suite can
    # exercise the root-refusal paths without uid 0. Never set it in
    # production; it only ever makes the CLI MORE restrictive.
    return 1 if $ENV{LAZYSITE_CLI_FAKE_ROOT};
    return $> == 0 ? 1 : 0;
}

sub refuse_root {
    my ($what) = @_;
    return unless running_as_root();
    fail( "refusing to run '$what' as root.\n"
            . "lazysite never writes into a site tree as root: root-owned files in a\n"
            . "site tree are exactly the breakage this CLI exists to prevent (SM139).\n"
            . "Run it as the site user instead:\n"
            . '  sudo -u SITEUSER ' . invoked_as() . " $what ...\n"
            . "(The verbs that may run as root are the ones that drop to each\n"
            . "site's owner first: 'upgrade --all', 'migrate-engine-tree --all'\n"
            . "and 'probe'.)" );
}

sub run_or_fail {
    my (@cmd) = @_;
    my $rc = system(@cmd);
    return if $rc == 0;
    my $why = $rc == -1 ? "cannot run: $!" : 'exit ' . ( $rc >> 8 );
    fail( "command failed ($why): " . join( ' ', @cmd ) );
}

# SM899 R2: THE INSTALLER'S REFUSAL IS THE WHOLE ANSWER.
#
# install.pl exits 2 for a declaration that is wrong about the site ("ALREADY
# INSTALLED, at 0.14.3 - to move it forward: ... upgrade ...") and 3 for a
# clean channel skip, and in both cases it has already said everything on
# stderr. run_or_fail then added "command failed (exit 2): /usr/bin/perl
# .../install.pl --docroot ... --mode provision" - which told the operator they
# had run something wrong, and pointed them at a file they never typed. The
# 0.14.3 W1 transcript ends on exactly that line.
#
# So the three verbs that declare a mode go through this instead: exit 0
# returns; 2 and 3 are forwarded as they are, with nothing appended, because a
# refusal by design is not a failed command; anything else IS one, and gets
# run_or_fail's line, which is right for a crash.
#
# One edge, known and accepted: a perl `die` exits with $! when it is set, so
# an installer that died on ENOENT also exits 2. Its own words ("Cannot create
# directory ...: No such file or directory") are already on stderr; what is
# lost is only the line that repeated the argv.
# Returns the installer's own verdict: 0 healthy, 4 installed-but-not-serviceable.
# Anything else is a failure and never returns.
sub run_installer {
    my (@cmd) = @_;
    my $rc = system(@cmd);
    return 0 if $rc == 0;
    if ( $rc != -1 ) {
        my $code = $rc >> 8;
        exit $code if $code == 2 || $code == 3;

        # SM933 PR1: 4 means the files ARE installed and the health check named a
        # failure. That is NOT a failed command - the caller must finish its
        # bookkeeping (the channel and policy passes, and the registry entry: the
        # site exists and an operator has to be able to address it to repair it)
        # and then carry the 4 out as its own status. Treating it as a failure
        # here would leave an installed site that `lazysite sites` cannot see,
        # which is a worse state than the one the check was added to report.
        return 4 if $code == 4;
    }
    my $why = $rc == -1 ? "cannot run: $!" : 'exit ' . ( $rc >> 8 );
    fail( "command failed ($why): " . join( ' ', @cmd ) );
}

# Pass-through verbs: exec-style dispatch to a payload tool, exit status
# forwarded verbatim.
sub run_tool {
    my ( $rel, @args ) = @_;
    my $tool = payload_root() . "/$rel";
    fail("payload tool missing: $tool") unless -f $tool;
    my $rc = system( $^X, _lib_arg(), $tool, @args );
    exit 127 if $rc == -1;
    exit( $rc >> 8 );
}

# SM321: tell the child where the engine's modules are.
#
# The tools `require Lazysite::Paths` and friends without a `use lib` of their
# own, so they depend on @INC - and neither the payload's lib/ nor an unpacked
# tarball's is in it. Running one produced
#
#   Can't locate Lazysite/Paths.pm in @INC
#
# which is what an operator met when told to run `lazysite check --fix` after a
# rollout, and what they had to work around by hand with -I and a full path.
# payload_root() has always known where lib/ is; run_tool simply never passed it
# on. One argument, and the documented command becomes the one that works.
sub _lib_arg {
    my $lib = payload_root() . '/lib';
    return -d $lib ? ( '-I', $lib ) : ();
}

# The installer invocation. Four callers assembled the same interpreter, the
# same payload path and the same pair of path options; --force is the only
# flag any of them added.
#
# SM892: AND THE MODE, WHICH IS NOW REQUIRED. install.pl no longer decides
# whether it is installing, upgrading or reinstalling - the verb the operator
# typed does, and this is where the verb becomes the declaration. A caller that
# forgets it gets a refusal from install.pl naming the three verbs, rather than
# an install it did not ask for.
# SM1599: the group a provision or a restore NAMES when none is given: the web server's
# (www-data), only for a docroot not yet made or in its owner's own primary group (the case that
# left the tree in the wrong group); a docroot in another group was chosen and is left alone.
# install.pl applies the same rule to its own default (install.pl _default_group_applies); the
# verb still names the group so that a site user outside it is refused before anything is laid,
# which a direct install.pl run with no flag (the tarball route, and every test) must not do.
sub _default_serving_group {
    my ($docroot) = @_;
    my $web = length( $ENV{LAZYSITE_WEB_GROUP} // '' ) ? $ENV{LAZYSITE_WEB_GROUP} : 'www-data';
    return '' unless defined( ( getgrnam $web )[2] );
    my @st = stat $docroot;
    return $web unless @st;
    my $primary = ( getpwuid $st[4] )[3];
    return defined $primary && $st[5] == $primary ? $web : '';
}

sub _install_argv {
    my ( $docroot, $cgibin, %o ) = @_;
    fail('_install_argv: mode is required (provision|upgrade|reinstall)')
        unless defined $o{mode} && length $o{mode};
    my @cmd = ( $^X, payload_root() . '/install.pl',
        '--docroot',    $docroot, '--cgibin', $cgibin, '--mode', $o{mode},
        '--invoked-as', invoked_as() );
    push @cmd, '--force' if $o{force};
    # SM892 D5: the install page (/docs/install) has documented `--dry-run` as the
    # thing to run before committing an upgrade since the installer was the operator's
    # command. The verb had no way to ask for it, so repointing that document at
    # the verb would have meant either dropping the advice or naming install.pl
    # in it - and naming the implementation is the second spelling coming back.
    push @cmd, '--dry-run' if $o{dry_run};
    # SM933 PR1: the install ends by running the health check, and the check
    # compares the tree against the group the web server runs as. Its default is
    # right on this platform and wrong on a host serving under another group -
    # and since the verdict now decides the exit status, the verb has to be able
    # to say so. Omitted means the installer's own default, unchanged.
    my $serving = length( $o{serving_group} // '' ) ? $o{serving_group} : '';
    $serving = _default_serving_group($docroot) if !length $serving && $o{mode} eq 'provision';
    push @cmd, '--serving-group', $serving if length $serving;
    # SM939 E2: only provision offers it - after that the install state carries
    # the choice, so an upgrade does not need (or get) a flag to keep it.
    push @cmd, '--no-starter' if $o{no_starter};
    push @cmd, '--starter'    if $o{starter};      # SM1285: opt-in
    return @cmd;
}

# As root, drop to the site's owner before a command touches a site tree.
# sudo -n never prompts, so a host without the sudoers entry fails loudly
# rather than hanging.
sub _as_owner {
    my ( $owner, @cmd ) = @_;
    return ( 'sudo', '-n', '-u', $owner, '--', @cmd );
}

# Three verbs walk the registry, and each said this when it was empty.
sub _no_sites_registered {
    print 'lazysite: no sites registered in ' . registry_dir() . "\n";
    return 0;
}

# SM321: address a site by the one token the sysop holds - its NAME.
#
# `lazysite check` and `lazysite acl` were pure pass-throughs, so they never saw
# the registry and the sysop had to supply a docroot and a cgibin. On the
# Hestia layout that means knowing the site user too, and reconstructing
# /home/<user>/web/<domain>/public_html by hand - four things the system already
# knows, to name one thing the sysop does.
#
# The registry has held docroot and cgibin per site all along; `upgrade --all`
# and `migrate-engine-tree --all` already read it. This is those verbs'
# addressing, applied to the two that were left out - not a new mechanism.
#
# Resolution happens HERE rather than in each tool, so the tools stay per-site
# and unchanged. A tool that grew its own discovery would be a second copy of the
# registry reader, which is the shape SM318 and SM304 were both filed about.
# SM329: fall back to the host's OWN idea of its sites.
#
# The registry at /etc/lazysite/sites.d is written by `provision`, which the deb
# path runs and the HESTIA TARBALL PATH NEVER DOES - install.pl says so outright:
# "lazysite has no central site registry - the host knows the sites". So SM321's
# --domain addressing worked on a deb install and was useless on the deployment
# shape this project actually uses, which is the one the complaint came from.
#
# lazysite-hestia-list.sh already discovers every site authoritatively, from the
# Hestia web template rather than a marker file, and prints user/domain/docroot.
# Two discovery mechanisms existed and the CLI consulted the one that was empty.
#
# It reads /usr/local/hestia/data/users, so it needs ROOT. A non-root caller gets
# told that rather than "no registered site named X", which would send them
# looking for a registry entry that was never going to exist.
sub _discover_hestia_sites {
    my (%o) = @_;
    my $lister = payload_root() . '/installers/hestia/lazysite-hestia-list.sh';
    return [] unless -f $lister;

    my @out = qx(bash \Q$lister\E --plain --template-only 2>/dev/null);
    if ( $? != 0 || !@out ) {
        if ( !running_as_root() && !$o{quiet} ) {
            fail( 'the Hestia site list needs root (it reads '
                    . "/usr/local/hestia/data/users).\n"
                    . '  Re-run with sudo, or pass --docroot explicitly.' );
        }
        return [];
    }

    my @sites;
    for my $line (@out) {
        chomp $line;
        my ( $user, $domain, $docroot ) = split /\t/, $line;
        next unless defined $docroot && length $docroot && -d $docroot;
        ( my $siteroot = $docroot ) =~ s{/public_html/?\z}{};
        push @sites, {
            name    => $domain,
            docroot => $docroot,
            cgibin  => "$siteroot/cgi-bin",
            owner   => $user,
        };
    }
    return \@sites;
}

# n807 (SM1427): `docroot => 1` makes --docroot D a third way to name the site, for the
# verbs whose usage line says "--docroot D | --domain NAME | --all" and whose
# per-site code reads only the target (repair, probe). A site with no registry
# entry has no --domain to give, and the usage promised --docroot. The verbs that
# hand --docroot straight to their tool (check, acl, users, handlers) do not ask
# for it, so they keep passing it through.
# n807 (SM1427): THE SITES A FLEET VERB MEANS BY --all (and by --domain): the registry
# entries AND the Hestia-listed sites, merged by docroot, the registry entry winning
# where a site is in both (its channel and policy). Until now the Hestia list was
# read only when the registry was EMPTY, so registering one site - which the Hestia
# deploy now does for a new one - hid every unregistered site on the host from
# check, repair, probe, upgrade, users and sites --all.
#
# With no registry the answer is the Hestia list alone, as it was (and a non-root
# caller is told the list needs root). With a registry the list is best effort and
# silent: a deb host with no Hestia, or a non-root caller who cannot read it, gets
# the registry exactly as before.
sub _all_sites {
    my $reg = read_registry();
    return _discover_hestia_sites() unless @$reg;
    my $found = _discover_hestia_sites( quiet => 1 );
    my %have  = map { ( abs_path( $_->{docroot} ) // $_->{docroot} ) => 1 } @$reg;
    return [ @$reg, grep { !$have{ abs_path( $_->{docroot} ) // $_->{docroot} } } @$found ];
}

sub extract_site_targets {
    my ( $argv, %opt ) = @_;
    my ( @rest, $all, $name, $docroot );
    while ( defined( my $a = shift @$argv ) ) {
        if    ( $a eq '--all' )             { $all = 1 }
        elsif ( $a eq '--domain' )          { $name = shift @$argv }
        elsif ( $a =~ /\A--domain=(.+)\z/ ) { $name = $1 }
        elsif ( $opt{docroot} && $a eq '--docroot' )          { $docroot = shift @$argv }
        elsif ( $opt{docroot} && $a =~ /\A--docroot=(.+)\z/ ) { $docroot = $1 }
        else                                { push @rest, $a }
    }
    @$argv = @rest;
    fail('--docroot, --domain and --all are alternatives: give one')
        if defined $docroot && ( $all || defined $name );
    return _target_for_docroot($docroot) if defined $docroot;
    return undef unless $all || defined $name;

    fail('--all and --domain are mutually exclusive') if $all && defined $name;

    my $sites = _all_sites();
    unless (@$sites) {
        fail( 'no sites registered in ' . registry_dir()
                . ", and no Hestia site list available - give --docroot instead" );
    }

    return $sites if $all;

    my ($hit) = grep { $_->{name} eq $name } @$sites;
    unless ($hit) {
        fail( "no registered site named '$name'. Known: "
                . join( ', ', map { $_->{name} } @$sites ) );
    }
    return [$hit];
}

# The one site a --docroot names, as a target. A registered site at that docroot is
# used as it is (its name is the host, which the probe needs; the Hestia list is
# not consulted - it needs root, and a docroot was given);
# an unregistered one is described from the path: the name site_name_for gives,
# the cgi-bin beside the docroot if there is one, the owner from the tree.
sub _target_for_docroot {
    my ($given) = @_;
    fail('--docroot needs a directory') unless length $given;
    fail("not a directory: $given")     unless -d $given;
    my $docroot = abs_path($given) // $given;
    my $sites   = read_registry();
    my ($hit) = grep { ( abs_path( $_->{docroot} ) // $_->{docroot} ) eq $docroot } @$sites;
    return [$hit] if $hit;
    my $cgibin = dirname($docroot) . '/cgi-bin';
    my $site   = {
        name    => site_name_for( undef, $docroot ),
        docroot => $docroot,
        cgibin  => ( -d $cgibin ? $cgibin : '' ),
    };
    $site->{owner} = site_owner($site);
    return [$site];
}

# The per-site tools that take --cgibin, named once. run_tool_per_site hands the
# registry's cgibin only to these: lazysite-users.pl and lazysite-acl.pl do not
# take it (users read it as its command, acl refused it as an unknown option),
# so passing it to every tool failed `users --domain NAME` and `users --all` on
# every site that has a cgibin, which is every Hestia site (n931). The tool is
# keyed by the path the caller names. A tool that learns --cgibin is added here.
# BEGIN: the verbs dispatch at the top of this file, before this line would run.
my %TOOL_TAKES_CGIBIN;
BEGIN {
    %TOOL_TAKES_CGIBIN = map { $_ => 1 } qw(
        tools/lazysite-check.pl
        tools/lazysite-handlers.pl
        install.pl
    );
}

# The per-site tools that read their FIRST argument as the subcommand and parse
# options only after it. run_tool_per_site puts `--docroot D` ahead of the caller's
# arguments, which suits the tools that take options anywhere; for these it made
# `--docroot` the subcommand, so `lazysite acl --domain NAME list` never applied
# the domain (n937). They are handed the caller's subcommand first, then the
# per-site options, then the rest. A caller who gave no subcommand (the first
# argument is an option, such as --help) is passed through as it was.
my %TOOL_VERB_FIRST;
BEGIN { %TOOL_VERB_FIRST = map { $_ => 1 } qw( tools/lazysite-acl.pl ) }

# Run a per-site tool once per target, and report per site.
#
# The exit status is the WORST outcome, not the last one - a fleet command that
# returned the final site's status would report success whenever the last site
# happened to be healthy, which is the class of defect this project keeps
# filing. Sites are not stopped on failure: one broken site should not hide the
# state of the rest.
sub run_tool_per_site {
    my ( $rel, $targets, $args ) = @_;
    my $tool = payload_root() . "/$rel";
    fail("payload tool missing: $tool") unless -f $tool;

    my @rest = @$args;
    my @verb = $TOOL_VERB_FIRST{$rel} && @rest && $rest[0] !~ /\A-/ ? splice( @rest, 0, 1 ) : ();

    my $worst = 0;
    my ( @ok, @bad, @unchecked );
    for my $s (@$targets) {
        my @a = ( @verb, '--docroot', $s->{docroot} );
        push @a, '--cgibin', $s->{cgibin}
            if $TOOL_TAKES_CGIBIN{$rel} && length( $s->{cgibin} // '' );
        print "\n== $s->{name}\n" if @$targets > 1;
        my $rc = system( $^X, _lib_arg(), $tool, @a, @rest );
        $rc    = $rc == -1 ? 127 : ( $rc >> 8 );
        $worst = $rc if $rc > $worst;
        # SM562: exit 2 is "could not check at all" (lazysite-check's contract;
        # a usage refusal elsewhere) - a refusal, not a finding. Labelling it
        # "with findings" sent operators hunting for a content problem on a
        # site the tool had never looked at.
        if    ( $rc == 2 ) { push @unchecked, $s->{name} }
        elsif ($rc)        { push @bad,       $s->{name} }
        else               { push @ok,        $s->{name} }
    }

    if ( @$targets > 1 ) {
        printf "\n== %d ok, %d with findings, %d could not check.\n",
            scalar @ok, scalar @bad, scalar @unchecked;
        printf "   findings on: %s\n",     join( ', ', @bad )       if @bad;
        printf "   could not check: %s\n", join( ', ', @unchecked ) if @unchecked;
    }
    exit $worst;
}

# ---------- registry ----------

sub registry_dir {
    # LAZYSITE_REGISTRY_DIR relocates the registry (tests, non-FHS hosts);
    # default is the deb-shipped /etc/lazysite/sites.d.
    my $dir = $ENV{LAZYSITE_REGISTRY_DIR};
    return defined $dir && length $dir ? $dir : $DEFAULT_REGISTRY_DIR;
}

# Registry file name: --domain when given, else derived from the docroot
# (skipping generic web-root basenames), sanitised to [A-Za-z0-9._-].
sub site_name_for {
    my ( $domain, $docroot ) = @_;
    my $name = defined $domain ? $domain : '';
    if ( !length $name ) {
        $name = basename($docroot);
        $name = basename( dirname($docroot) )
            if $name =~ /^(?:public_html|htdocs|html|www)$/
            && length( dirname($docroot) ) > 1;
    }
    $name =~ s/[^A-Za-z0-9._-]+/-/g;
    $name =~ s/^[.-]+//;
    return length $name ? $name : 'site';
}

# Best-effort registration: write when the directory exists AND is
# writable; otherwise print the file the admin should drop there. Never
# fails provisioning.
sub registry_record {
    my (%e)  = @_;
    my $dir  = registry_dir();
    my $path = "$dir/$e{name}";
    my $body = join '', map { "$_=" . ( $e{$_} // '' ) . "\n" }
        qw(docroot cgibin owner channel policy);

    # n957 (SM1540): pool= is the Hestia flows' own key (on/off; absent = unset).
    # It is written, after the five, only when the caller carries it, so a tool
    # that rewrites an entry never drops it.
    $body .= "pool=$e{pool}\n" if defined $e{pool} && $e{pool} =~ /^(?:on|off)$/;

    if ( -d $dir && -w $dir ) {
        my $tmp = "$path.tmp.$$";
        my $ok  = open my $fh, '>', $tmp;
        if ($ok) {
            print {$fh} $body;
            close $fh;
            $ok = rename $tmp, $path;
            unlink $tmp unless $ok;
        }
        if ($ok) {
            print "lazysite: site registered: $path\n";
            return;
        }
    }
    print "lazysite: registry not writable ($dir); the site is provisioned but not\n"
        . "registered for fleet upgrades. Ask the admin to create $path containing:\n";
    print $body =~ s/^/    /mgr;
    return;
}

# All registry entries, tolerating missing/garbled files: an entry without
# a usable docroot is skipped with a warning, never fatal.
sub read_registry {
    my $dir = registry_dir();
    my @sites;
    opendir my $dh, $dir or return \@sites;
    my @names = sort grep { !/^\./ && !/\.tmp\.\d+$/ && lc $_ ne 'readme' } readdir $dh;
    closedir $dh;
    for my $name (@names) {
        my $path = "$dir/$name";
        next unless -f $path;
        my %e  = ( name => $name );
        my $ok = open my $fh, '<', $path;
        if ( !$ok ) {
            warn "lazysite: registry entry '$name' unreadable, skipped: $!\n";
            next;
        }
        while ( my $line = <$fh> ) {
            chomp $line;
            next if $line =~ /^\s*#/ || $line !~ /=/;
            my ( $k, $v ) = split /=/, $line, 2;
            $k =~ s/^\s+|\s+$//g;
            $v =~ s/^\s+|\s+$//g;
            $e{$k} = $v if $k =~ /^(?:docroot|cgibin|owner|channel|policy)$/;
            # n957 (SM1540): pool= is on or off; any other value reads as unset.
            $e{$k} = $v if $k eq 'pool' && $v =~ /^(?:on|off)$/;
        }
        close $fh;
        if ( !length( $e{docroot} // '' ) || !-d $e{docroot} ) {
            warn "lazysite: registry entry '$name' has no usable docroot=, skipped\n";
            next;
        }
        push @sites, \%e;
    }
    return \@sites;
}

sub site_owner {
    my ($s) = @_;
    return $s->{owner} if length( $s->{owner} // '' );
    my $uid  = ( stat $s->{docroot} )[4];
    my $name = defined $uid ? getpwuid($uid) : undef;
    return defined $name ? $name : '';
}

# One "key: value" scalar out of a site's lazysite.conf; undef when the conf
# (or the key) is missing/unreadable.
sub site_conf_value {
    my ( $docroot, $key ) = @_;
    _load_paths();
    my $conf = Lazysite::Paths::lazysite_dir($docroot) . "/lazysite.conf";
    open my $fh, '<', $conf or return undef;
    while ( my $l = <$fh> ) {
        next unless $l =~ /^\s*\Q$key\E\s*:\s*(\S+)/;
        close $fh;
        return $1;
    }
    close $fh;
    return undef;
}

# The site's effective update policy: 'auto' opts in to fleet upgrades,
# anything else is 'manual' (the default). The conf key (update_policy, set
# by install.pl --policy) is authoritative; the registry's cached policy= is
# the fallback when the conf has no key.
sub site_update_policy {
    my ($s) = @_;
    my $v = site_conf_value( $s->{docroot}, 'update_policy' );
    $v = $s->{policy} unless defined $v && length $v;
    return lc( $v // '' ) eq 'auto' ? 'auto' : 'manual';
}

# The site's installed engine version, from .install-state.json; '' when not
# discoverable (never fatal - the sites listing shows '-').
sub site_version {
    my ($docroot) = @_;
    _load_paths();
    my $path = Lazysite::Paths::lazysite_dir($docroot) . "/.install-state.json";
    open my $fh, '<:raw', $path or return '';
    my $text = do { local $/; <$fh> };
    close $fh;
    my $s = eval { JSON::PP::decode_json($text) };
    return ref $s eq 'HASH' ? ( $s->{version} // '' ) : '';
}

# ---------- verbs ----------

sub cmd_provision {
    my %o = (
        docroot    => '', cgibin  => '', domain  => '', installdir    => '',
        channel    => '', policy  => '', dry_run => 0,  serving_group => '',
        no_starter => 0,  starter => 0,
    );
    Getopt::Long::GetOptions(
        'no-starter'      => \$o{no_starter},   # SM939 E2 / R15; the default since SM1285
        'starter'         => \$o{starter},      # SM1285 (ruling 33): opt-in
        'docroot=s'       => \$o{docroot},
        'cgibin=s'        => \$o{cgibin},
        'installdir=s'    => \$o{installdir},
        'domain=s'        => \$o{domain},
        'channel=s'       => \$o{channel},
        'policy=s'        => \$o{policy},
        'dry-run'         => \$o{dry_run},
        'serving-group=s' => \$o{serving_group},
    ) or usage(2);
    refuse_root('provision');
    _paths_from_installdir( \%o, 'provision' );
    usage_error('provision needs --docroot and --cgibin (or --installdir)')
        unless length $o{docroot} && length $o{cgibin};
    fail("--channel must be 'edge', 'beta', 'stable' or 'certified'")
        if length $o{channel} && $o{channel} !~ /^(?:edge|beta|stable|certified)$/;
    fail("--policy must be 'auto' or 'manual'")
        if length $o{policy} && $o{policy} !~ /^(?:auto|manual)$/;

    my $root = payload_root();
    my @cmd  = _install_argv( $o{docroot}, $o{cgibin},
        mode          => 'provision',
        dry_run       => $o{dry_run},
        serving_group => $o{serving_group},
        no_starter    => $o{no_starter},
        starter       => $o{starter} );
    push @cmd, '--domain', $o{domain} if length $o{domain};
    my $health = run_installer(@cmd);

    # A dry run stops at the plan. The three passes below all WRITE - two conf
    # keys and a registry file - and a preview that leaves a registry entry
    # behind for a site that was never installed is the shape SM892 is about:
    # the operator finding out afterwards what the command decided to do.
    if ( $o{dry_run} ) {
        print "lazysite: --dry-run, so nothing was written"
            . " (no channel, no policy, no registry entry).\n";
        return 0;
    }

    # install.pl --channel / --policy are standalone maintenance ops (set
    # the conf key, no install), so they run as second passes.
    run_or_fail( $^X, "$root/install.pl",
        '--channel', $o{channel}, '--docroot', $o{docroot} )
        if length $o{channel};
    run_or_fail( $^X, "$root/install.pl",
        '--policy', $o{policy}, '--docroot', $o{docroot} )
        if length $o{policy};

    my $docroot = abs_path( $o{docroot} ) // $o{docroot};
    my $cgibin  = abs_path( $o{cgibin} )  // $o{cgibin};
    registry_record(
        name    => site_name_for( $o{domain}, $docroot ),
        docroot => $docroot,
        cgibin  => $cgibin,
        owner   => current_user(),
        channel => length $o{channel} ? $o{channel} : 'edge',
        policy  => length $o{policy}  ? $o{policy}  : 'manual',
    );

    # The registry entry exists and the channel and policy are set, so the site
    # is addressable - and the health verdict is carried out verbatim, because a
    # caller that reads the exit status is the reader SM933 is about.
    return $health;
}

sub cmd_upgrade {
    my %o = (
        docroot => '', cgibin         => '', all     => 0, installdir    => '',
        force   => 0,  force_security => 0,  dry_run => 0, serving_group => '',
    );
    Getopt::Long::GetOptions(
        'docroot=s'       => \$o{docroot},
        'cgibin=s'        => \$o{cgibin},
        'installdir=s'    => \$o{installdir},
        'all'             => \$o{all},
        'force'           => \$o{force},
        'force-security'  => \$o{force_security},
        'dry-run'         => \$o{dry_run},
        'serving-group=s' => \$o{serving_group},
    ) or usage(2);
    # --dry-run is a single-site preview. Across a fleet it would report 26
    # plans and change nothing, which reads as a completed upgrade run to
    # anybody skimming - and 'preview looks like apply' is the failure this
    # whole filing is about.
    usage_error('--dry-run is a single-site preview; it does not combine with --all')
        if $o{dry_run} && $o{all};
    # --force-security is only as strong as the release's own declaration: it
    # is honoured (as a full channel+policy override, i.e. --force) ONLY when
    # the payload manifest carries "security_critical": true. Verified up
    # front, before any site is touched.
    if ( $o{force_security} ) {
        my $m = payload_manifest();
        fail( "--force-security refused: the payload has no release manifest at\n"
                . payload_root()
                . "/release-manifest.json, so it cannot declare itself\n"
                . 'security-critical. Build/install a packaged release, or use --force.' )
            unless $m;
        fail( "--force-security refused: payload "
                . ( $m->{version} // 'unknown' )
                . ' (channel: '
                . ( $m->{channel} // 'edge' )
                . ") does not declare\n"
                . '"security_critical": true in its release manifest. The override is only as'
                . "\nstrong as the release's own declaration; for a routine out-of-channel\n"
                . 'upgrade use --force.' )
            unless $m->{security_critical};
        print "lazysite: payload " . ( $m->{version} // 'unknown' )
            . " declares security_critical: overriding channel and policy\n";
        $o{force} = 1;
    }
    return cmd_upgrade_all( \%o ) if $o{all};

    refuse_root('upgrade');
    _paths_from_installdir( \%o, 'upgrade' );
    usage_error('upgrade needs --docroot (or --installdir, or --all)') unless length $o{docroot};
    my $docroot = _resolve_docroot( \%o );
    my $cgibin  = _cgibin_for( $docroot, $o{cgibin} );

    my $health = run_installer( _install_argv( $docroot, $cgibin,
            mode          => 'upgrade',
            force         => $o{force},
            dry_run       => $o{dry_run},
            serving_group => $o{serving_group} ) );

    # Nothing was replaced, so nothing is holding the previous engine. Saying
    # "restart these" after a preview would teach the operator that the line
    # means nothing, which is how the runbook's own restart line came to be
    # ignored for four releases.
    _say_what_needs_restarting($docroot) unless $o{dry_run};

    # SM933 PR1: the restart advice still stands when the health check failed -
    # the engine WAS replaced - so the verdict is carried after it, not instead.
    return $health;
}

# SM892 Q4, as ruled: "reinstall (that doesn't affect content) makes sense -
# upgrade of the same version is confusing. reinstall is distinctly different,
# could be a verb to fix up a problem without version change."
#
# It re-lays the PAYLOAD - engine code, manager, templates - at the version the
# site already has, and leaves content, accounts and config alone. That
# behaviour is not new: it is what the installer already did when somebody
# re-ran it at the same version, which was the only way to reach it. What is
# new is that an operator can ASK, and that the request is checked - a site on
# a different version is refused and told to upgrade.
#
# IT IS NOT `repair`. Repair touches no files: it runs the health checks and
# applies their safe fixes to ownership, modes and missing directories. This
# one puts the shipped files back. A site whose engine was edited wants this;
# a site whose permissions drifted wants repair.
sub cmd_reinstall {
    my %o = ( docroot => '', cgibin => '', installdir => '', dry_run => 0,
        serving_group => '' );
    Getopt::Long::GetOptions(
        'docroot=s'       => \$o{docroot},
        'cgibin=s'        => \$o{cgibin},
        'installdir=s'    => \$o{installdir},
        'dry-run'         => \$o{dry_run},
        'serving-group=s' => \$o{serving_group},
    ) or usage(2);

    refuse_root('reinstall');
    _paths_from_installdir( \%o, 'reinstall' );
    usage_error('reinstall needs --docroot (or --installdir)') unless length $o{docroot};
    my $docroot = _resolve_docroot( \%o );
    my $cgibin  = _cgibin_for( $docroot, $o{cgibin} );

    my $health = run_installer( _install_argv( $docroot, $cgibin,
            mode          => 'reinstall',
            dry_run       => $o{dry_run},
            serving_group => $o{serving_group} ) );

    # The same reason upgrade says it: a worker holding engine code in memory
    # goes on serving the code this just replaced. And the same reason upgrade
    # stays quiet on a preview: nothing was replaced.
    _say_what_needs_restarting($docroot) unless $o{dry_run};
    return $health;    # SM933 PR1, as upgrade does
}

# SM892 D5: the recovery side of the same operation, given a verb for the same
# reason the other three got one.
#
# `install.sh --restore` and `install.sh --list-backups` were documented in
# starter/lazysite/templates/docs/install.md, and install.sh is now a signpost that refuses
# everything - so those two blocks had to point somewhere. The choice was
# between naming install.pl in an operator document, which D3 says stop doing,
# and giving the operation a verb. A doc that reaches for the implementation
# because the CLI has no word for the job is how the second spelling comes
# back.
#
# The backups themselves are not new and are not written here: install.pl takes
# one before every upgrade and reinstall, keeps `backup_retention` of them
# (default 3), and this reads and restores what it wrote.
sub cmd_backups {
    my %o = ( docroot => '', restore => 0, backup => '', restore_full => '', domain => '',
        cgibin => '', installdir => '', serving_group => '', create_full => 0, out => '' );
    Getopt::Long::GetOptions(
        'docroot=s'       => \$o{docroot},
        'cgibin=s'        => \$o{cgibin},
        'installdir=s'    => \$o{installdir},
        'serving-group=s' => \$o{serving_group},
        'restore'         => \$o{restore},
        'backup=s'        => \$o{backup},
        'restore-full=s'  => \$o{restore_full},
        'domain=s'        => \$o{domain},
        'create-full'     => \$o{create_full},
        'out=s'           => \$o{out},
    ) or usage(2);

    _paths_from_installdir( \%o, 'backups' );
    usage_error('backups needs --docroot (or --installdir)') unless length $o{docroot};
    usage_error('--cgibin, --installdir and --serving-group go with --restore-full, which lays the site')
        if ( length $o{cgibin} || length $o{installdir} || length $o{serving_group} )
        && !length $o{restore_full};
    usage_error('--out names where --create-full writes, so it needs --create-full')
        if length $o{out} && !$o{create_full};
    usage_error('--create-full takes a backup; do not also pass --restore, --backup, --restore-full or --domain')
        if $o{create_full}
        && ( $o{restore} || length $o{backup} || length $o{restore_full} || length $o{domain} );
    usage_error('--backup names the tarball to restore, so it needs --restore')
        if length $o{backup} && !$o{restore};
    usage_error('--restore-full takes the tarball itself; do not also pass --restore')
        if length $o{restore_full} && $o{restore};
    usage_error( '--domain rewrites the site domain of a --restore-full, '
            . 'so it needs one' )
        if length $o{domain} && !length $o{restore_full};

    # Listing is read-only and safe as anyone who can read the tree. Restoring
    # WRITES into the site, and doing that as root leaves root-owned files the
    # site user cannot then overwrite - the failure `provision` refuses root to
    # avoid. So the refusal is on the writing half only.
    refuse_root('backups --restore') if $o{restore} || length $o{restore_full};
    refuse_root('backups --create-full') if $o{create_full};

    my $docroot = _resolve_docroot( \%o );
    return _create_full_backup( $docroot, $o{out} ) if $o{create_full};
    my @cmd     = ( $^X, payload_root() . '/install.pl', '--docroot', $docroot );
    if ( length $o{restore_full} ) {
        push @cmd, '--restore-full',  $o{restore_full};
        push @cmd, '--domain',        $o{domain} if length $o{domain};
        push @cmd, '--cgibin',        _cgibin_for( $docroot, $o{cgibin} );
        # SM1599: the restore lays a tree too: the group is named, as provision names it.
        my $serving = length $o{serving_group} ? $o{serving_group} : _default_serving_group($docroot);
        push @cmd, '--serving-group', $serving if length $serving;
        push @cmd, '--invoked-as',    invoked_as();
        # SM1439: the restore ends on the health check, so 4 (restored, and not
        # serviceable yet) is carried out as the status, as the install verbs do.
        return run_installer(@cmd);
    }
    push @cmd, $o{restore} ? '--restore' : '--list-backups';
    push @cmd, '--backup', $o{backup} if length $o{backup};
    run_or_fail(@cmd);
    return 0;
}

# SM1601: take the full backup that --restore-full reads. Not a second implementation of it:
# the manager's own action_backup_create('full') (lib/Lazysite/Manager/Backups.pm) is called,
# so the archive, its name, its staging, its rename and its .sha256 are the manager button's.
# The only addition is where it may be written (--out). Exit 0 and the path, size and sha256 on
# stdout; 1 with the cause on stderr.
# The real path of a path that may not exist yet: the nearest existing ancestor's, then the rest.
sub _resolved_path {
    my ($p) = @_;
    my @tail;
    while ( !-e $p && $p =~ m{/} && $p ne '/' ) {
        $p =~ s{/([^/]*)\z}{};
        unshift @tail, $1;
        $p = '/' if $p eq '';
    }
    my $r = abs_path($p) // $p;
    return join( '/', $r eq '/' ? '' : $r, @tail );
}

# --out is refused inside what the archive holds (it would carry itself), not excluded.
sub _create_full_backup {
    my ( $docroot, $out ) = @_;
    fail("--create-full: $docroot is not a directory") unless -d $docroot;
    my %opt;
    unshift @INC, payload_root() . '/lib';
    require Lazysite::Paths;
    require Lazysite::Private;
    if ( length $out ) {
        my $dir = $out =~ m{\A/} ? $out : ( abs_path('.') // '.' ) . "/$out";
        $dir =~ s{/+\z}{};
        my $want = _resolved_path($dir);
        for my $tree ( [ 'the docroot', $docroot ], [ 'the private store', Lazysite::Private::private_root($docroot) ],
            [ 'the lazysite directory', Lazysite::Paths::lazysite_dir($docroot) ] )
        {
            next unless defined $tree->[1] && length $tree->[1];
            my $t = _resolved_path( $tree->[1] );
            usage_error("--out $out is inside $tree->[0] ($t); name a directory outside the site")
                if $want eq $t || index( $want, "$t/" ) == 0;
        }
        unless ( -d $dir ) {
            require File::Path;
            File::Path::make_path($dir);
            fail("--create-full: cannot make the directory $dir: $!") unless -d $dir;
        }
        $opt{out_dir} = abs_path($dir) // $dir;
    }
    require Lazysite::Manager::Backups;
    {
        no warnings 'once';
        $Lazysite::Manager::Backups::DOCROOT      = $docroot;
        $Lazysite::Manager::Backups::LAZYSITE_DIR = Lazysite::Paths::lazysite_dir($docroot);
    }
    my $r = Lazysite::Manager::Backups::action_backup_create( 'full', %opt );
    unless ( ref $r eq 'HASH' && $r->{ok} && length( $r->{name} // '' ) ) {
        my $why = ref $r eq 'HASH' ? ( $r->{error} // 'Backup failed' ) : 'Backup failed';
        $why .= " ($r->{detail})" if ref $r eq 'HASH' && length( $r->{detail} // '' );
        fail($why);
    }
    my $path = ( $opt{out_dir} // Lazysite::Paths::lazysite_dir($docroot) . '/backups' ) . "/$r->{name}";
    print "backup: $path\n";
    print "size:   $r->{size} bytes\n";
    print "sha256: " . ( $r->{sha256} // '' ) . "\n";
    return 0;
}

# SM1286 (ruling 34): list the starter pages a site has, or remove the ones it
# never edited. The work is install.pl's (--list-starter / --remove-starter),
# which already holds the manifest, the install state and the page-removal
# step an upgrade uses; this is the verb an operator types.
sub cmd_starter {
    my %o = ( docroot => '', installdir => '', cgibin => '', list => 0, remove => 0, dry_run => 0 );
    Getopt::Long::GetOptions(
        'docroot=s'         => \$o{docroot},
        'installdir=s'      => \$o{installdir},
        'list'              => \$o{list},
        'remove-unmodified' => \$o{remove},
        'dry-run'           => \$o{dry_run},
    ) or usage(2);
    _paths_from_installdir( \%o, 'starter' );
    usage_error('starter needs --docroot (or --installdir)') unless length $o{docroot};
    usage_error('starter needs one of --list or --remove-unmodified') unless $o{list} xor $o{remove};
    usage_error('--dry-run goes with --remove-unmodified; --list changes nothing anyway')
        if $o{dry_run} && !$o{remove};
    # Listing reads; removing deletes in the site tree, which root never does.
    refuse_root('starter --remove-unmodified') if $o{remove};

    my @cmd = ( $^X, payload_root() . '/install.pl', '--docroot', _resolve_docroot( \%o ),
        $o{remove} ? '--remove-starter' : '--list-starter' );
    push @cmd, '--dry-run' if $o{dry_run};
    run_or_fail(@cmd);
    return 0;
}

# SM892 D5: the update channel and the update policy, which four documents told
# the operator to set by running install.pl.
#
# That is not a second spelling of install or upgrade, so the ruling's U3 does
# not reach it - but D3 does: install.pl is the implementation the CLI drives,
# and an operator-facing document that reaches past the CLI to the
# implementation is how the CLI comes to be the second-best way to do things.
#
# --all is the substantive gain over what those documents said. install.pl's own
# comment offered a shell loop over docroots, because "lazysite has no central
# site registry - the host knows the sites". It has had one since SM139, and
# `upgrade --all`, `check --all` and `repair --all` all read it. A channel
# decision is exactly the kind that arrives for a whole fleet at once.
sub cmd_site_setting {
    my ($verb) = @_;
    my %ok = (
        channel => [ 'edge beta stable certified', qr/\A(?:edge|beta|stable|certified)\z/ ],
        policy => [ 'auto manual', qr/\A(?:auto|manual)\z/ ],
    );
    my ( $words, $pattern ) = @{ $ok{$verb} };

    # BEFORE GetOptions, which is where --all and --domain are consumed - the
    # same order the pass-through verbs use.
    my $targets = extract_site_targets( \@ARGV );
    my %o       = ( docroot => '' );
    Getopt::Long::GetOptions( 'docroot=s' => \$o{docroot} ) or usage(2);

    my $value = shift @ARGV;
    usage_error( "$verb needs the value to set (" . join( '|', split ' ', $words )
            . "). To READ what a site is on, use `" . invoked_as() . ' sites`.' )
        unless defined $value && length $value;
    fail("$verb must be one of: $words") unless $value =~ $pattern;
    usage_error("$verb takes one value, not: $value @ARGV") if @ARGV;

    return run_tool_per_site( 'install.pl', $targets, [ "--$verb", $value ] )
        if $targets;

    usage_error("$verb needs --docroot, --domain NAME or --all")
        unless length $o{docroot};
    run_or_fail( $^X, payload_root() . '/install.pl',
        '--docroot', _resolve_docroot( \%o ), "--$verb", $value );
    return 0;
}

sub _resolve_docroot {
    my ($o) = @_;
    return abs_path( $o->{docroot} ) // $o->{docroot};
}

# SM899: ONE PATH FOR THE PAIR. On a HestiaCP host a site is always
# DIR/public_html and DIR/cgi-bin under /home/<user>/web/<domain>, and the
# operator running the 0.14.3 walk typed both, twice, and asked for the one
# that implies them: "it would be easier to just specify installdir which can
# then assume the docroot and cgi paths." Mis-pairing a docroot with another
# site's cgi-bin is the mistake this removes.
#
# It is a spelling of --docroot and --cgibin, not a third thing, so giving it
# alongside either is refused: two statements of one path is how a wrong one
# goes unnoticed.
sub _paths_from_installdir {
    my ( $o, $verb ) = @_;
    return unless length( $o->{installdir} // '' );
    usage_error("$verb: --installdir names both paths; do not also pass --docroot or --cgibin")
        if length( $o->{docroot} // '' ) || length( $o->{cgibin} // '' );
    my $dir = abs_path( $o->{installdir} ) // $o->{installdir};
    $dir =~ s{/+\z}{};
    $o->{docroot} = "$dir/public_html";
    $o->{cgibin}  = "$dir/cgi-bin";
    return;
}

# The cgi-bin from the registry when the caller did not give one. Extracted
# because upgrade and reinstall both need it and a second copy of a lookup is
# how two verbs come to disagree about where a site is.
sub _cgibin_for {
    my ( $docroot, $given ) = @_;
    my $cgibin = $given;
    if ( !length $cgibin ) {
        for my $s ( @{ read_registry() } ) {
            my $sd = abs_path( $s->{docroot} ) // $s->{docroot};
            next unless $sd eq $docroot;
            $cgibin = $s->{cgibin} // '';
            last;
        }
    }
    fail( "cannot determine the cgi-bin for $docroot (no registry entry in "
            . registry_dir()
            . ') - pass --cgibin, or --installdir DIR where the site is DIR/public_html and DIR/cgi-bin' )
        unless length $cgibin;
    return $cgibin;
}

# N142A: THIS PATH CANNOT RESTART, AND SAYS SO RATHER THAN LEAVING IT UNSAID.
# A single-site upgrade refuses root, and restarting a systemd unit needs it -
# so the one thing this cannot do is the thing that decides whether the work
# takes effect for a pooled or long-running site. Silence here is what left two
# sites serving a previous engine after an upgrade that reported success.
#
# Printed only when there is something to restart: a site with no units is told
# nothing, because a reminder that never applies is one people learn to skip.
#
# SM892: SHARED WITH `reinstall`, which replaces the same files for the same
# reason. A worker holding engine code in memory does not care which verb put
# the new code on disk.
sub _say_what_needs_restarting {
    my ($docroot) = @_;
    return unless -d '/run/systemd/system' && _have('systemctl');
    my $domain = _domain_for_docroot($docroot);
    return unless length $domain;
    my @live = grep { system( 'systemctl', 'is-active', '--quiet', $_ ) == 0 }
        map { "$_\@$domain.service" } qw(lazysited lazysite);
    return unless @live;
    print "lazysite: this site keeps engine code between requests. "
        . "Until these restart it goes on\n"
        . "  serving the PREVIOUS engine. As root:\n";
    print "    systemctl restart $_\n" for @live;
    return;
}

# The registry entry name is the domain, which is what the units are
# instantiated on. Returns '' when the docroot is not registered - in which
# case there is nothing to name and nothing to say.
sub _domain_for_docroot {
    my ($docroot) = @_;
    for my $s ( @{ read_registry() } ) {
        my $sd = abs_path( $s->{docroot} // '' ) // ( $s->{docroot} // '' );
        return $s->{name} if length $sd && $sd eq $docroot;
    }
    return '';
}

# N142A: AN UPGRADED SITE RUNS THE CODE IT WAS UPGRADED TO.
#
# N141-05 fixed this for lazysite-hestia-deploy.sh and stopped there, which was
# the wrong place to stop: INSTALL-RUNBOOK.md marks that script superseded by
# the packages, so the path most sites actually take is `lazysite upgrade`, and
# it restarted nothing at all. The site agent asking an operator to restart the
# daemon by hand after 0.14.1 is what surfaced it.
#
# WHY THE PACKAGE DOES NOT DO THIS, and is right not to. The deb's postinst says
# so: "It does NOT restart instances - which sites restart, and when, is the
# operator's call... a package upgrade must not take a fleet's runtimes down at
# once." That reasoning is about a FLEET-WIDE package operation. `upgrade` is a
# PER-SITE operation, and restarting the worker of the site just upgraded is the
# narrowest possible action - it is the same argument N141-05 made, applied
# where it bites.
#
# BOTH UNITS, because both hold engine code between requests: `lazysited@`, the
# persistent runtime (SM757), and `lazysite@`, the FastCGI pool. A pooled worker
# loads the engine once and serves many requests from it, so without this an
# upgrade replaces the files and the worker goes on running what it already had
# - which is how two sites reported `generator lazysite 0.13.13` on a 0.14.0
# engine, on a freshly rendered 404.
#
# GUARDED THE SAME WAY as the deploy script: restarted only when the unit is
# actually running, so an ordinary CGI site is untouched and silent. An
# unconditional restart would fail noisily on most sites and teach operators to
# skip the output.
sub _restart_site_workers {
    my ($domain) = @_;
    return () unless defined $domain && length $domain;
    return () unless -d '/run/systemd/system';
    return () unless _have('systemctl');

    my @restarted;
    for my $unit ( "lazysited\@$domain.service", "lazysite\@$domain.service" ) {
        next if system( 'systemctl', 'is-active', '--quiet', $unit ) != 0;
        if ( system( 'systemctl', 'restart', $unit ) == 0 ) {
            push @restarted, $unit;
        }
        else {
            warn "lazysite: could not restart $unit - run: "
                . "systemctl restart $unit\n";
        }
    }
    return @restarted;
}

sub _have {
    my ($bin) = @_;
    for my $d ( split /:/, ( $ENV{PATH} // '' ) ) {
        return 1 if length $d && -x "$d/$bin";
    }
    return 0;
}

sub cmd_upgrade_all {
    my ($o) = @_;
    my $sites = read_registry();
    if ( !@$sites ) {
        # SM1307: a Hestia host keeps no registry (provision writes it, and the
        # tarball path never runs provision), so "no sites registered", exit 0,
        # read as a fleet with nothing to do - and a security release pushed
        # this way reached none of its sites. The Hestia updater is that fleet's
        # path; say so, and fail.
        my $lister = payload_root() . '/installers/hestia/lazysite-hestia-list.sh';
        # Hestia's per-user registry, at the lister's knob (LAZYSITE_HESTIA_USERS).
        my $hestia_users = $ENV{LAZYSITE_HESTIA_USERS} || '/usr/local/hestia/data/users';
        if ( -f $lister && -d $hestia_users ) {
            # SM1316: no stage argument - the updater's stage defaults to the
            # release it runs from, which $updater already names.
            my $updater = payload_root() . '/installers/hestia/lazysite-hestia-update-all.sh';
            fail( 'no sites registered in ' . registry_dir() . ", and this is a Hestia host:\n"
                    . "its sites are upgraded by the Hestia updater, not by upgrade --all. As root:\n"
                    . "  bash $updater"
                    . ( $o->{force_security} ? ' --force-security' : '' ) . "\n"
                    . ( $o->{force_security}
                    ? "(--force-security takes a security release past each site's update_channel.)"
                    : "(add --force-security for a security release, to pass each site's update_channel.)" ) );
        }
        return _no_sites_registered();
    }
    $sites = _all_sites();
    my $me      = current_user();
    my $is_root = running_as_root();
    if ( !$is_root ) {
        my @foreign = grep { site_owner($_) ne $me } @$sites;
        fail( "upgrade --all as '$me' refused: "
                . join( ', ', map { $_->{name} } @foreign )
                . " belong(s) to other users.\n"
                . 'Run as root (drops to each owner per site) or upgrade your own '
                . 'sites individually.' )
            if @foreign;
    }

    # SM933 PR1 adds a FOURTH outcome, and it needs its own bucket rather than
    # being folded into one of the three. A site that upgraded and then failed its
    # health check is not `done` - saying "upgraded 26 sites" when one of them
    # serves 500s is the reported defect at fleet scale - and it is not `failed`
    # either, because the files DID land and the site needs repair rather than a
    # re-run. SM626's lesson is the same one: a bucket that mixes two states an
    # operator must respond to differently is a bucket that cannot be acted on.
    my ( @done, @skipped, @failed, @unhealthy );
    for my $s (@$sites) {
        my $owner = site_owner($s);
        if ( !length $owner || $owner eq 'root' ) {
            warn "lazysite: $s->{name}: unusable owner '"
                . ( $owner || '?' )
                . "' (never upgrades as root), skipped\n";
            push @failed, $s->{name};
            next;
        }
        if ( !length( $s->{cgibin} // '' ) ) {
            warn "lazysite: $s->{name}: registry entry has no cgibin=, skipped\n";
            push @failed, $s->{name};
            next;
        }
        # Per-site update policy (SM139): 'manual' (the default) keeps the
        # fleet run off this site; --force / --force-security override.
        # 'auto' sites still pass through the installer's channel gate below.
        if ( !$o->{force} && site_update_policy($s) ne 'auto' ) {
            print "== $s->{name}: update_policy is 'manual' - skipped "
                . "(use --force, or upgrade it individually)\n";
            push @skipped, $s->{name};
            next;
        }
        my @cmd = _install_argv( $s->{docroot}, $s->{cgibin},
            mode          => 'upgrade',
            force         => $o->{force},
            serving_group => $o->{serving_group} );
        # The only place root is allowed: drop to the site's owner per site.
        @cmd = _as_owner( $owner, @cmd ) if $is_root && $owner ne $me;
        print "== $s->{name}: $s->{docroot} (as $owner)\n";
        my $rc = system(@cmd);
        if ( $rc == 0 ) {
            push @done, $s->{name};

            # N142A: the site now HAS the new code; make it RUN it. Only as
            # root - a systemd unit is a system service, and the upgrade
            # itself ran as the site's owner. A non-root --all upgrades only
            # the caller's own sites, where it cannot restart anything, so it
            # says so once at the end rather than per site.
            my @r = $is_root ? _restart_site_workers( $s->{name} ) : ();
            print "   restarted: " . join( ', ', @r ) . "\n" if @r;
        }
        elsif ( $rc != -1 && ( $rc >> 8 ) == 4 ) {
            # Installed, and the health check named a failure. The code IS in
            # place, so the restart still applies - a worker holding the old
            # engine is a second fault on top of the first.
            # SM1236: the repair (check, --fix, check again) as this host runs it,
            # rather than `lazysite check --fix`, which a tarball host has no
            # `lazysite` for and which is the repair without its re-check.
            print "== $s->{name}: upgraded, and NOT serviceable - see its health "
                . 'check above (' . invoked_as() . " repair --domain $s->{name})\n";
            push @unhealthy, $s->{name};
            my @r = $is_root ? _restart_site_workers( $s->{name} ) : ();
            print "   restarted: " . join( ', ', @r ) . "\n" if @r;
        }
        elsif ( $rc != -1 && ( $rc >> 8 ) == 3 ) {
            # install.pl exit 3 = clean channel skip (the site's
            # update_channel refused this payload; already explained and
            # audited by the installer). Not a failure.
            print "== $s->{name}: skipped by its update_channel (see above)\n";
            push @skipped, $s->{name};
        }
        else { push @failed, $s->{name} }
    }
    print 'lazysite: upgraded ' . @done . ' site(s)'
        . ( @skipped ? ', skipped ' . @skipped . ' (' . join( ', ', @skipped ) . ')' : '' )
        . ( @unhealthy
        ? ', NOT SERVICEABLE: ' . join( ', ', @unhealthy )
        : '' )
        . ( @failed ? ', FAILED: ' . join( ', ', @failed ) : '' ) . "\n";

    # A failed upgrade outranks an unhealthy one: it is the stronger statement
    # about the run. Both are non-zero, and they are different numbers so a
    # deploy script can tell "re-run this" from "repair this".
    return 1 if @failed;
    return 4 if @unhealthy;
    return 0;
}

# List the registered sites: name, owner, channel, policy, installed version,
# docroot. Channel and policy show the LIVE conf value when the site's
# lazysite.conf is readable, falling back to the registry's cached value; the
# version comes from the site's .install-state.json ('-' when undiscoverable).

# SM293 step 2b: move a site's engine tree out of the document root.
#
# `lazysite/` holds config, credentials, the audit log, session state, form
# submissions and pre-install snapshots, and inside the docroot it is kept
# unreachable only by a `deny /lazysite/` in every shipped front-end template -
# configuration lazysite ships, cannot test where it is installed, and mostly
# cannot see. SM283's proxy would have served
# lazysite/backups/preinstall-*.tar.gz on any host whose static list includes
# `gz`: the whole site, including the account store.
#
# The engine ASKS where its tree is (SM293 step 2a), so this command is the whole
# migration: one rename, atomic within a filesystem, reversible with --back, and
# idempotent so a fleet run is safe to repeat and safe on a mixed fleet.
#
# DRY RUN BY DEFAULT. This moves live credentials; --apply is the deliberate act,
# matching lazysite-fix-perms. --min-version is how a fleet follows a release
# through its channels: migrate what is new enough, leave the rest, run it again
# after the next roll-out.
# SM321: repair and probe as VERBS, not as blocks inside a Hestia script.
#
# Both were added to installers/hestia/lazysite-hestia-update-all.sh, because
# that is where the per-site loop already lived. The consequence is that they
# exist ONLY there: an operator on any other layout cannot run them at all, and
# one on Hestia cannot run them for a single site without running the whole
# rollout. Neither operation is Hestia-specific.
#
# Now that the CLI addresses sites (--domain / --all, with the Hestia fallback
# described at extract_site_targets), they belong here and the rollout script
# calls them.

# What each site's public URL is. The registry and the Hestia lister both key a
# site by its domain, so the name IS the host.
sub _site_url {
    my ($s) = @_;
    return "https://$s->{name}/";
}

# n808: run a command WITHOUT a shell and return its output, stderr merged into stdout, with
# $? set as qx sets it (-1 when it could not start). A docroot or cgi-bin is a path, and a
# path is an argument, never shell text.
sub _capture {
    my (@cmd) = @_;
    my $pid = open( my $fh, '-|' );
    return do { $? = -1; '' } unless defined $pid;
    if ( !$pid ) {
        open STDERR, '>&', \*STDOUT or exit 127;
        exec { $cmd[0] } @cmd or exit 127;
    }
    my $out = do { local $/; <$fh> };
    close $fh;
    return $out // '';
}

# Run the doctor, repair what it finds, then CHECK AGAIN.
#
# The re-check is the point. This project's recurring defect is a control
# reporting success without doing the work, and "we ran --fix" is a claim about
# an action while "the site is clean afterwards" is a claim about the outcome.
# Only the second is printed.
sub cmd_repair {
    # Addressing first: --domain and --all are consumed here, so the verb's own
    # option parser never sees them. The other order makes GetOptions reject the
    # addressing it was given.
    my $targets = extract_site_targets( \@ARGV, docroot => 1 );
    $targets ||= _targets_or_fail();

    my %o;
    Getopt::Long::GetOptionsFromArray( \@ARGV, 'dry-run' => \$o{dry_run} )
        or fail('bad options for repair');

    my $tool    = payload_root() . '/tools/lazysite-check.pl';
    my $users   = payload_root() . '/tools/lazysite-users.pl';
    my $me      = current_user();
    my $is_root = running_as_root();

    # SM626: a pending DECISION is not an unfixed DEFECT, and counting them
    # together made the tally useless. A fleet of 26 healthy sites - 43 ok, zero
    # failures each - reported as "0 clean, 0 repaired, 26 need a human",
    # because every one carried the same warning: a group seeded before this
    # release has not been told what to do about the capabilities the release
    # added. A warning that needs a human's decision cannot be repaired, and
    # pinned every site into the worst bucket, where a genuine unfixable failure
    # would be indistinguishable from it. SM1273: that one on a MANAGER group is
    # no longer such a warning - the top-up below grants it - so a site whose
    # only gap was that lands in repaired; a decision still left lands here.
    my ( @clean, @repaired, @stuck, @decide );
    my $decide_changes = 0;

    for my $s (@$targets) {
        my @base = ( '--docroot', $s->{docroot} );
        push @base, '--cgibin', $s->{cgibin} if length( $s->{cgibin} // '' );

        my $before = _capture( $^X, _lib_arg(), $tool, @base );
        my @issues = grep { /\[ (?:warn|FAIL) \]/ } split /\n/, $before;
        unless (@issues) { push @clean, $s->{name}; next }

        print "== $s->{name}\n";
        print "  $_\n" for @issues;

        my @topup = _topup_commands( $s, $users, $me, $is_root );
        if ( $o{dry_run} ) {
            print "  -> would repair (--dry-run)\n";
            print "  -> would run the capability top-up: $_->[1]\n" for @topup;
            push @stuck, $s->{name};
            next;
        }

        print "  -> repairing\n";
        # The repair's own report is read as well as shown: it says how many
        # changes it applied, which the tally below repeats (n800).
        my $fixed = _capture( $^X, _lib_arg(), $tool, @base, '--fix' );
        $? == -1 ? warn "  could not run the repair\n" : print $fixed;
        my ($applied) = $fixed =~ /^\(--fix applied (\d+) change/m;

        # SM1273 (ruling 25, 2026-10-23): the SM645 top-up, before the re-check.
        # A manager group missing a capability this release added is granted it
        # on the next use of the users tool (SM1272), and repair is that use: one
        # group-reach per manager group, as the site's owner. The top-up fills
        # only what has no decision, so a capability declined (0) stays declined.
        # A call that fails is reported, and the repair goes on.
        for my $t (@topup) {
            my ( $g, $shown, @cmd ) = @$t;
            my $out = qx(@{[ join ' ', map { quotemeta } @cmd ]} 2>&1);
            my $rc  = $? == -1 ? 127 : ( $? >> 8 );
            next unless $rc;
            my ($last) = reverse grep { length } split /\n/, $out // '';
            print "  -> the capability top-up for $g did not run (exit $rc): $shown"
                . ( defined $last ? " - $last" : '' ) . "\n";
        }

        my $after = _capture( $^X, _lib_arg(), $tool, @base );
        my @left = grep { /\[ (?:warn|FAIL) \]/ } split /\n/, $after;

        # Split by SEVERITY, from the doctor's own marker. A FAIL after a repair
        # is something the repair could not do; a warn is, by the doctor's
        # contract, a thing it was never going to do. Reading the marker rather
        # than matching the capability sentence keeps this from rotting the next
        # time that wording changes.
        my @fails = grep { /\[ FAIL \]/ } @left;
        # SM1304: a symbolic link in the served asset mirror is a warn the
        # repair never touches, and it is not a decision either: it may have
        # served the session secret. It needs a human, so the site is not
        # counted as repaired, and the fleet run says so.
        push @fails, grep { /\[ warn \] SYMBOLIC LINK in the served asset mirror/ } @left;
        if (@fails) {
            push @stuck, $s->{name};
            print "  -> STILL FAILING:\n";
            print "     $_\n" for @left;
        }
        elsif (@left) {
            push @decide, $s->{name};
            $decide_changes += $applied // 0;
            # n814 (SM1437): "repaired" only when a change was applied - the
            # doctor's --fix count or the capability top-up.
            print( ( $applied || @topup ) ? "  -> repaired. " : "  -> nothing to repair. ",
                "Left for you to decide, not a fault:\n" );
            print "     $_\n" for @left;
        }
        else {
            push @repaired, $s->{name};
            print "  -> repaired; the site is clean.\n";
        }
    }

    # n800: a site with a warning left always counts as awaiting a decision (the
    # warning is the doctor's, and repair never settles one), so the line says
    # when the repair did apply changes to it.
    printf "\n%d clean, %d repaired, %d awaiting your decision%s, %d need a human.\n",
        scalar @clean, scalar @repaired, scalar @decide,
        $decide_changes ? " ($decide_changes change" . ( $decide_changes == 1 ? '' : 's' ) . ' applied)' : '',
        scalar @stuck;
    printf "AWAITING YOUR DECISION: %s\n", join( ', ', @decide ) if @decide;
    printf "NEEDS A HUMAN: %s\n",          join( ', ', @stuck )  if @stuck;

    # SM626: exit non-zero for a FAILURE, not for a pending decision. A fleet
    # run in a script should not go red because nobody has ruled on a capability
    # yet - that is a standing state, not an incident, and a check that cries
    # wolf every run is one nobody reads.
    exit( @stuck ? 1 : 0 );
}

# SM1273: the top-up commands for a site, one per manager group:
# [ group, the command as shown, the command as run ]. As root it drops to the
# site's owner (_as_owner, as probe and `upgrade --all` do), so the group store
# is written by the account that owns it. A group store that cannot be read
# names no manager group; that is said, and nothing is run.
sub _topup_commands {
    my ( $s, $users, $me, $is_root ) = @_;
    _load_paths();
    my $file = Lazysite::Paths::lazysite_dir( $s->{docroot} ) . '/auth/groups-settings.json';
    my $gs;
    if ( open my $fh, '<:raw', $file ) {
        my $text = do { local $/; <$fh> };
        close $fh;
        $gs = eval { JSON::PP::decode_json($text) };
    }
    elsif ( !$!{ENOENT} ) {
        print "  -> the capability top-up was not run: cannot read $file ($!)\n";
        return;
    }
    return unless ref $gs eq 'HASH';
    my $owner = site_owner($s);
    my @out;
    for my $g ( sort grep { ref $gs->{$_} eq 'HASH' && $gs->{$_}{manager} } keys %$gs ) {
        my @cmd = ( $^X, _lib_arg(), $users, '--docroot', $s->{docroot}, 'group-reach', $g );
        @cmd = _as_owner( $owner, @cmd )
            if $is_root && defined $owner && length $owner && $owner ne $me;
        push @out, [ $g, join( ' ', @cmd ), @cmd ];
    }
    return @out;
}

# Ask the FRONT END whether it honours an ACL, from outside.
#
# THREE outcomes, and the pass is a POSITIVE signal. Deriving it from the absence
# of failure is what SM319 corrected: run_acl_probe has five outcomes and four of
# them are not a pass, so anything that has not said it confirmed something falls
# to "not confirmed" - the safe direction, and one that needs no maintenance as
# the probe grows.
sub cmd_probe {
    my $targets = extract_site_targets( \@ARGV, docroot => 1 );
    $targets ||= _targets_or_fail();

    my $tool = payload_root() . '/tools/lazysite-check.pl';
    my ( @verified, @cache, @exposed, @unconfirmed, %why_sites, @whys );

    my $me      = current_user();
    my $is_root = running_as_root();

    for my $s (@$targets) {
        my @base = ( '--docroot', $s->{docroot}, '--check-acl', _site_url($s) );

        # SM426: DROP TO THE SITE'S OWNER, exactly as `upgrade --all` does.
        #
        # The probe refuses as root, and the refusal is right: protecting
        # content there would leave root-owned files in the site tree (SM377).
        # But the refusal ended a routine root deploy with "run the probe as
        # the site user" - so the one check that measures gating from OUTSIDE,
        # anonymously, the way a visitor meets it, is the one an automated
        # deploy never gets. An instruction printed at the end of a deploy is a
        # step that does not happen: SM366 records that the probe has never
        # been run from the field at all.
        #
        # Nothing new is invented here. The registry already records owner= per
        # site and `upgrade --all` already drops to it with sudo -n; this is
        # the same drop on the one command that declined to use it.
        #
        # sudo -n never prompts, so a host without the sudoers entry FAILS
        # rather than hanging - and the probe's own skip and stated cause come
        # through unchanged, which is what SM385 requires of a summary.
        my $owner = site_owner($s);
        my @cmd   = ( $^X, _lib_arg(), $tool, @base );
        @cmd = _as_owner( $owner, @cmd )
            if $is_root && defined $owner && length $owner && $owner ne $me;

        my $shell = join ' ', map { quotemeta } @cmd;
        my $out   = qx($shell 2>&1);
        my $crc   = $? == -1 ? 127 : ( $? >> 8 );

        # MATCH THE PROBE'S OWN VERDICT, not any [ FAIL ] in the report.
        #
        # lazysite-check reports on much more than the ACL probe, so a site with
        # an unrelated failure - missing system pages, a stale registry - was
        # being announced as SERVING PROTECTED CONTENT ANONYMOUSLY. Found by
        # running it: a fixture with no web server at all, whose probe had
        # actually been SKIPPED, was classified as exposed on the strength of an
        # unrelated finding.
        #
        # That is SM319's defect in the other direction. There the pass was an
        # absence; here the failure was a level rather than a statement. Both
        # ends must be positive signals from the probe itself.
        if ( $out =~ /a file the engine refuses is served to anonymous visitors/ ) {
            push @exposed, $s->{name};
            print "  $s->{name}: SERVED ANONYMOUSLY\n";
            print "    $_\n" for grep { /\[ (?:warn|FAIL) \]/ } split /\n/, $out;
        }
        # SM377: the confirmation line changed wording when the probe stopped
        # claiming to have tested the FRONT END. It is a designated marker and
        # the pass is derived from matching it, so the two move together or
        # every pass silently becomes 'not confirmed'. t/tools/41 pins both.
        elsif ( $out =~ /protected content is not reachable anonymously/ ) {
            push @verified, $s->{name};
            print "  $s->{name}: front end honours the rule\n";
        }

        # SM1453: THE CHECK'S THIRD VERDICT, read as a verdict. The probe RAN and
        # nothing reaches past the gate: a file the engine refuses is still served
        # because the front end's cache holds descriptors for files fetched while
        # the folder was public, and a file created after the gate is refused
        # (SM331, SM368, SM377). That is not "could not run" - it measured - and
        # it is not an exposure, which stays exit 1 only (SM912). It counts with
        # the verified (exit 0) and is said apart, so an operator is not sent
        # looking for a cause. The marker is the check's own wording; t/tools/683
        # builds the verdict FROM lazysite-check.pl so the two cannot drift.
        elsif ( $out =~ /a file the engine refuses is still being served to anonymous visitors/ ) {
            push @verified, $s->{name};
            push @cache,    $s->{name};
            print "  $s->{name}: cache residue, clears itself (nothing reaches past the gate)\n";
        }
        else {
            push @unconfirmed, $s->{name};
            my $why = _probe_unconfirmed_reason( $out, $crc );
            $why_sites{$why} or push @whys, $why;    # first sighting keeps its order
            push @{ $why_sites{$why} }, $s->{name};
            print "  $s->{name}: NOT CONFIRMED: $why\n";
            print "    $_\n" for grep { /\[ warn \]/ } split /\n/, $out;
        }
    }

    printf "\n%d verified, %d exposed, %d not confirmed.\n",
        scalar @verified, scalar @exposed, scalar @unconfirmed;
    printf "%d of the verified: cache residue, clears itself (%s).\n", scalar @cache, join( ', ', @cache )
        if @cache;

    if (@exposed) {
        printf "SERVED ANONYMOUSLY DESPITE AN ACL: %s\n", join ', ', @exposed;
        print "Protected content on these is reachable without signing in.\n";
    }
    if (@unconfirmed) {
        printf "NOT CONFIRMED: %s\n", join ', ', @unconfirmed;
        print "Nothing was established either way.\n";

        # SM385: THE PROBE SAID WHY. Use it.
        #
        # This printed one guess - "usual cause is a docroot or ACL store the
        # probe could not write: run lazysite repair" - whatever the reason
        # actually was. SM377 added a new skip (running as root, where
        # protecting content would leave root-owned files in the site tree) and
        # this summary went on recommending a repair that fixes nothing,
        # directly under a line stating the real cause.
        #
        # Sending a sysop after the wrong thing is the defect SM368 is
        # about, and it is worse in a summary than in a detail line, because the
        # summary is what a deploy log reader sees.
        #
        # SM1237: AND EVERY SITE HAS ONE. The guess above survived as the
        # fallback for a probe that named no skip - which is every probe that
        # reached the fetch and got nothing back, and every check that did not
        # run at all. Each reason now comes from what the check printed, or
        # from the check failing to run, and is listed with its sites.
        for my $r (@whys) {
            print "  - $r (" . join( ', ', @{ $why_sites{$r} } ) . ")\n";
        }
    }

    # Absence of evidence is not evidence of exposure, so a site that could not
    # be measured does not fail the command. The exposure case does.
    #
    # SM912 P2: AND A THIRD ANSWER, because two were not enough for the caller.
    # The reasoning above is right and was all the exit code carried, so
    # "nothing exposed" and "nothing measured" left this command identically -
    # and the fleet script reads the exit code and nothing else, so it counted a
    # skipped probe in the clean column. The tool said SKIPPED loudly in its own
    # output the whole time; what it could not do was say so to a program.
    #
    # 1 stays exposure ONLY, so no caller that treats non-zero as "exposed"
    # becomes wrong. 3 is the new one: nothing exposed, and at least one target
    # could not be measured.
    exit 1 if @exposed;
    exit 3 if @unconfirmed;
    exit 0;
}

# SM1237: WHY a probe confirmed nothing, from the check's own output. In order:
# the designated skip marker and its cause (SM319); the probe's own non-pass
# verdicts - no usable answer, or some file types it could not vouch for; and,
# when the check printed neither, that it gave no verdict at all, with its exit
# status and its last line, which is what a check that could not start leaves.
# Never a guess at the cause: SM385's rule, applied to the case it missed.
sub _probe_unconfirmed_reason {
    my ( $out, $rc ) = @_;
    return $1 if $out =~ /ACL PROBE SKIPPED:\s*(.+?)\s*$/m;
    return $1
        if $out =~ /^\[[ ]warn[ ]\][ ](the[ ]ACL[ ]probe[ ](?:got[ ]no[ ]usable[ ]answer|could[ ]not[ ]vouch[ ]for)[^\n]*?)\s*$/mx;
    my ($last) = reverse grep { /\S/ } split /\n/, $out // '';
    $last = '' unless defined $last;
    $last =~ s/\A\s+|\s+\z//g;
    return "the check gave no probe verdict (exit $rc)" . ( length $last ? ": $last" : ', and no output' );
}

sub _targets_or_fail {
    my $sites = _all_sites();
    fail('give --domain NAME, --all, or run where sites are discoverable')
        unless @$sites;
    return $sites;
}

# SM366: locate the Lazysite module tree relative to this script (run-in-place,
# tarball and Hestia installs), falling back to the system @INC (package
# installs), then load the resolver. The same bootstrap lazysite-users.pl has
# always carried; without it this tool cannot start anywhere the modules are not
# already on @INC, which is every install that is not a package.
#
# Called by the verbs that read a site's engine tree - Lazysite::Paths is the
# only module this tool loads - at runtime, beside the load it exists for,
# rather than in a BEGIN that fired on `lazysite version`. SM850: those verbs
# ask it where the tree is, so a site that moved it out of the docroot is read
# where it lives.
sub _load_paths {
    return if $INC{'Lazysite/Paths.pm'};
    require Cwd;
    require File::Basename;
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    # SM1571: /usr/bin/lazysite finds the deb's modules at ../share/lazysite/lib.
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib", "$bin/../share/lazysite/lib" ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
    require Lazysite::Paths;
    return;
}

sub cmd_migrate_engine_tree {
    my %o = ( apply => 0, back => 0, all => 0 );
    Getopt::Long::GetOptions(
        'docroot=s'     => \$o{docroot},
        'all'           => \$o{all},
        'apply'         => \$o{apply},
        'back'          => \$o{back},
        'min-version=s' => \$o{min_version},
    ) or usage(2);

    usage_error('give --docroot D or --all') unless $o{all} || $o{docroot};
    fail('--docroot and --all are mutually exclusive') if $o{all} && $o{docroot};

    _load_paths();

    my @targets;
    if ( $o{all} ) {
        my $sites = read_registry();
        return _no_sites_registered() if !@$sites;
        @targets = @$sites;
    }
    else {
        @targets = ( { name => $o{docroot}, docroot => $o{docroot} } );
    }

    my $me      = current_user();
    my $is_root = running_as_root();
    my ( @done, @skipped, @failed );

    for my $s (@targets) {
        my $doc = $s->{docroot};
        my $ver = site_version($doc);

        # The version gate. A site the release has not reached yet is running
        # code that computes "<docroot>/lazysite" and would not find a moved
        # tree - migrating it would take it offline.
        if ( defined $o{min_version} && length $o{min_version} ) {
            if ( !defined $ver || !length $ver ) {
                print "== $s->{name}: version unknown - skipped "
                    . "(cannot prove it can find a moved tree)\n";
                push @skipped, $s->{name};
                next;
            }
            if ( version_lt( $ver, $o{min_version} ) ) {
                print "== $s->{name}: $ver is below $o{min_version} - skipped\n";
                push @skipped, $s->{name};
                next;
            }
        }

        my $what = $o{back} ? 'move back into' : 'move out of';
        if ( !$o{apply} ) {
            my $note = $o{back}
                ? 'would move back into the document root'
                : 'would move out of the document root';
            my $state =
                Lazysite::Paths::stray_lazysite($doc) ? 'IN BOTH PLACES - refuses'
                : -d Lazysite::Paths::external_lazysite_dir($doc) ? 'already outside'
                : -d Lazysite::Paths::internal_lazysite_dir($doc) ? $note
                :   'no engine tree found';
            printf "== %-28s %s  [%s]\n", $s->{name}, $state,
                ( defined $ver && length $ver ? $ver : 'version unknown' );
            push @skipped, $s->{name};
            next;
        }

        # SM139: never as root into a site tree. As root, drop to the owner.
        my $owner = $o{all} ? site_owner($s) : $me;
        if ( $is_root && $o{all} && ( !length $owner || $owner eq 'root' ) ) {
            warn "lazysite: $s->{name}: unusable owner - skipped\n";
            push @failed, $s->{name};
            next;
        }
        if ( $is_root && $owner ne $me ) {
            my $root = payload_root();
            my @cmd  = _as_owner( $owner,
                $^X,         "$root/tools/lazysite-cli.pl", 'migrate-engine-tree',
                '--docroot', $doc, '--apply', ( $o{back} ? ('--back') : () ) );
            print "== $s->{name}: $what the document root (as $owner)\n";
            my $rc = system(@cmd);
            if   ( $rc == 0 ) { push @done,   $s->{name} }
            else              { push @failed, $s->{name} }
            next;
        }
        if ( $is_root && !$o{all} ) {
            fail( "refusing to migrate as root.\n"
                    . "  This moves the site's own credentials; root-owned files in a\n"
                    . "  site tree are what break the manager afterwards (SM139).\n"
                    . "    sudo -u SITEUSER lazysite migrate-engine-tree --docroot $doc --apply" );
        }

        my ( $ok, $note ) = $o{back}
            ? Lazysite::Paths::migrate_back($doc)
            : Lazysite::Paths::migrate_out($doc);
        if ($ok) {
            print "== $s->{name}: $note\n";
            push @done, $s->{name};
        }
        else {
            warn "lazysite: $s->{name}: $note\n";
            push @failed, $s->{name};
        }
    }

    print 'lazysite: '
        . ( $o{apply} ? 'migrated ' . @done . ' site(s)'     : 'dry run - nothing moved' )
        . ( @skipped  ? ', ' . @skipped . ' skipped'         : '' )
        . ( @failed   ? ', FAILED: ' . join( ', ', @failed ) : '' ) . "\n";
    print "Re-run with --apply to make the change.\n" if !$o{apply};
    return @failed ? 1 : 0;
}

# Numeric-segment version compare: is $a strictly older than $b?
sub version_lt {
    my ( $a, $b ) = @_;
    my @a = ( $a =~ /(\d+)/g );
    my @b = ( $b =~ /(\d+)/g );
    for my $i ( 0 .. 2 ) {
        my ( $x, $y ) = ( $a[$i] // 0, $b[$i] // 0 );
        return 1 if $x < $y;
        return 0 if $x > $y;
    }
    return 0;
}

sub cmd_sites {
    # SM1537: `sites --registered` prints the NAME of every registered site, one
    # per line, and nothing else - the registry read (read_registry) and not the
    # merged fleet list. The Hestia updater asks it which domains on the lazysite
    # template have a registered site. A registry that cannot be read is an error
    # (exit 1, the cause on stderr), so a caller never mistakes it for an empty one.
    if ( @ARGV && $ARGV[0] eq '--registered' ) {
        my $dir = registry_dir();
        fail("cannot read the site registry $dir: not a directory") unless -d $dir;
        fail("cannot read the site registry $dir: permission denied") unless -r $dir && -x $dir;
        print "$_->{name}\n" for @{ read_registry() };
        return 0;
    }
    my $sites = read_registry();
    return _no_sites_registered() if !@$sites;
    $sites = _all_sites();
    my @rows;
    for my $s (@$sites) {
        my $channel = site_conf_value( $s->{docroot}, 'update_channel' );
        $channel = $s->{channel} unless defined $channel && length $channel;
        push @rows,
            [
            $s->{name},
            site_owner($s) || '-',
            $channel || '-',
            site_update_policy($s),
            site_version( $s->{docroot} ) || '-',
            $s->{docroot},
            ];
    }
    my @head = qw(SITE OWNER CHANNEL POLICY VERSION DOCROOT);
    my @w    = map { length } @head;
    for my $r (@rows) {
        for my $i ( 0 .. 4 ) {
            $w[$i] = length $r->[$i] if length $r->[$i] > $w[$i];
        }
    }
    my $fmt = join( '  ', map { "%-${_}s" } @w[ 0 .. 4 ] ) . "  %s\n";
    printf $fmt, @head;
    printf $fmt, @$_ for @rows;
    return 0;
}

# The zero-argument try-it path: fresh-install a scratch site from the
# payload (install.pl, exactly what provision wraps) and exec the dev
# server on it. No new server or installer logic lives here - the verb is
# defaults + the existing code paths. The site is deliberately NOT
# registered in the fleet registry: it is a throwaway.
sub cmd_demo {
    my %o = ( port => 8080, dir => '' );
    Getopt::Long::GetOptions(
        'port=i' => \$o{port},
        'dir=s'  => \$o{dir},
    ) or usage(2);
    refuse_root('demo');
    fail("--port must be 1-65535, not '$o{port}'")
        if $o{port} !~ /^\d+$/ || $o{port} < 1 || $o{port} > 65535;

    my $dir = $o{dir};
    if ( !length $dir ) {
        my $base
            = length( $ENV{HOME}   // '' ) ? $ENV{HOME}
            : length( $ENV{TMPDIR} // '' ) ? $ENV{TMPDIR}
            :                                '/tmp';
        $dir = "$base/lazysite-demo";
    }
    my $docroot = "$dir/public_html";
    my $cgibin  = "$dir/cgi-bin";
    my $root    = payload_root();

    _load_paths();
    if ( -f ( Lazysite::Paths::lazysite_dir($docroot) . "/.install-state.json" ) ) {
        print "lazysite: reusing the demo site at $dir\n";
    }
    else {
        require File::Path;
        File::Path::make_path( $docroot, $cgibin );
        fail("cannot create the demo site directories under $dir")
            unless -d $docroot && -d $cgibin;
        print "lazysite: fresh-installing a demo site at $dir\n";
        # SM1285: a demo site is the one that wants the demo pages.
        my $own = ( split ' ', $( )[0];    # SM1599: the demo group is the user's own
        run_installer( _install_argv( $docroot, $cgibin, mode => 'provision', starter => 1, serving_group => scalar( getgrgid $own ) // $own ) );
    }

    my @serve = ( $^X, "$root/tools/lazysite-server.pl",
        '--port', $o{port}, '--docroot', $docroot );
    print "\nDemo site:  $dir\n"
        . "Serving on: http://localhost:$o{port}/\n"
        . "Remove it:  rm -rf $dir\n"
        . "(Ctrl-C stops the server; the site stays for next time.)\n\n";
    # LAZYSITE_DEMO_NO_SERVE is a TEST-ONLY seam: the suite verifies the
    # install round-trip without inheriting a listening server process.
    if ( $ENV{LAZYSITE_DEMO_NO_SERVE} ) {
        print 'lazysite: LAZYSITE_DEMO_NO_SERVE set - would exec: '
            . join( ' ', @serve ) . "\n";
        return 0;
    }
    exec @serve
        or fail("cannot exec the dev server: $!");
    return 1;    # unreached (fail exits); keeps the verb shape uniform
}

sub cmd_version {
    my $root    = payload_root();
    my $version = 'unknown';
    if ( open my $fh, '<', "$root/VERSION" ) {
        chomp( $version = <$fh> // 'unknown' );
        close $fh;
    }
    my $m       = payload_manifest();
    my $channel = 'unpackaged (no release manifest)';
    $channel = $m->{channel} if $m && length( $m->{channel} // '' );
    $channel .= ', security-critical' if $m && $m->{security_critical};
    print "lazysite $version (channel: $channel, payload: $root)\n";
    return 0;
}

__END__

=head1 NAME

lazysite - host-side management CLI for lazysite sites

=head1 SYNOPSIS

  lazysite provision --docroot D --cgibin C [--domain NAME] [--channel edge|beta|stable|certified]
                     [--policy auto|manual]
  lazysite provision --installdir DIR [...]
  lazysite upgrade --docroot D [--cgibin C] [--force]
  lazysite upgrade --installdir DIR [--force]
  lazysite upgrade --all [--force | --force-security]
  lazysite reinstall --docroot D [--cgibin C] | --installdir DIR
  lazysite sites
  lazysite check [args...]
  lazysite users [args...]
  lazysite acl [args...]
  lazysite handlers [args...]
  lazysite repair --docroot D | --domain NAME | --all [--dry-run]
  lazysite probe --docroot D | --domain NAME | --all
  lazysite migrate-engine-tree --docroot D | --all [--apply] [--back] [--min-version V]
  lazysite dev [args...]
  lazysite demo [--port N] [--dir PATH]
  lazysite version
  lazysite help

=head1 DESCRIPTION

C<lazysite> is the host-side front door to the lazysite engine payload: a
thin dispatcher over C<install.pl> and the C<tools/> scripts. Installed by
the C<lazysite-common> deb it lives at C</usr/bin/lazysite> with the payload
at C</usr/share/lazysite>; run from a git checkout or unpacked tarball it
locates the payload relative to its own path, so both install shapes behave
identically.

The load-bearing principle (SM139): B<no root writes into site trees>.
C<provision> and single-site C<upgrade> refuse to run as root and tell you
to re-run as the site user; files are then created with the correct
ownership from the start, and no chown-after repair pass is needed. The
exceptions are the verbs that drop to each site's owner (C<sudo -u>) before
touching a site tree: C<upgrade --all>, C<migrate-engine-tree --all> and
C<probe>.

=head1 VERBS

=over 4

=item B<provision> --docroot D --cgibin C [--domain NAME] [--channel edge|beta|stable|certified] [--policy auto|manual] [--starter]

Fresh-install a site from the host payload (wraps C<install.pl>). Refuses
to run as root. C<--domain> seeds the site URL and names the registry
entry; C<--channel> pins the site's C<update_channel> after the install;
C<--policy> sets the site's C<update_policy> (C<auto> opts the site in to
fleet-wide C<upgrade --all> runs; C<manual>, the default, leaves upgrades
to the sysop). On success the site is recorded in the registry (see
L</REGISTRY>).

A new site has the system pages, the F</docs> manual (the engine serves it on
every site) and a minimal home page it replaces by writing its own.
C<--starter> adds lazysite's starter pages - the demos and the sample contact
and members pages - and the choice is kept for upgrades (SM1285).
C<--no-starter> is accepted and is the default.

C<--installdir DIR> stands for C<--docroot DIR/public_html --cgibin
DIR/cgi-bin> - the HestiaCP layout, where the pair is always derived from
one directory - on this verb, C<upgrade> and C<reinstall>. It does not
combine with either option it stands for.

=item B<upgrade> --docroot D [--cgibin C] [--force]

Upgrade one site from the host payload, as the site user (refuses root).
When C<--cgibin> is omitted it is taken from the site's registry entry; a
site with no entry - provisioned before the registry existed, or on a host
where F</etc/lazysite/sites.d> was not writable - needs C<--cgibin> (or
C<--installdir>), and the verb says so rather than guessing.
C<--force> overrides the site's update-channel policy (recorded in the
site's audit log by C<install.pl>).

A refusal from the installer - a declaration that is wrong about the site,
or a clean update-channel skip - is passed through as it stands, with its
own exit status (2 and 3 respectively) and nothing appended: the refusal
names what to run instead, spelt the way this command was reached
(C<lazysite ...> from the package, C<perl .../tools/lazysite-cli.pl ...>
from an unpacked tarball).

=item B<upgrade> --all [--force | --force-security]

Iterate the registry and upgrade every registered site. Run as root it
drops to each site's owner via C<sudo -n -u OWNER>; run as a normal user
it refuses unless every registered site belongs to the caller. Entries
with a missing docroot, a missing C<cgibin=>, or owner C<root> are skipped
with a warning. Exits non-zero if any site failed.

Two per-site gates apply (SM139). B<Policy>: a site whose C<update_policy>
is C<manual> (the default when the key is absent) is skipped - the fleet
run, typically cron-driven, never touches it unless C<--force> is given.
B<Channel>: an C<auto>-policy site still takes an upgrade only when its
C<update_channel> accepts the payload's release channel; that gate lives
in C<install.pl> (a clean exit-3 skip, audited in the site's log), and the
CLI reports it as a skip, not a failure.

C<--force> overrides both gates (the installer records the channel
override in the site's audit log). C<--force-security> also overrides
both, but is accepted B<only> when the payload's F<release-manifest.json>
declares C<"security_critical": true> (stamped at build time with
C<tools/build-manifest.pl --security-critical>); otherwise it refuses
before touching any site - the override is only as strong as the
release's own declaration. This is the fleet answer to "a security fix
must reach every site now".

=item B<sites>

List the registered sites, one line each: name, owner, channel, policy,
installed version and docroot. Channel and policy show the live
C<lazysite.conf> value when readable (falling back to the registry's
cached value); the version is read from each site's
F<lazysite/.install-state.json> (C<-> when not discoverable).

=item B<check> [args...]

Pass-through to C<tools/lazysite-check.pl> (health/permissions doctor),
e.g. C<lazysite check --docroot D --fix> or C<lazysite check --dependencies>.

=item B<users> [args...]

Pass-through to C<tools/lazysite-users.pl> (built-in auth user management),
e.g. C<lazysite users --docroot D list>, C<lazysite acl --docroot D list>.

=item B<acl> [args...]

Pass-through to C<tools/lazysite-acl.pl> (per-path access: who may read or
write a file, a folder, or the whole site). Takes C<--domain NAME> or
C<--all> in place of C<--docroot>, resolved from the registry. Same rules
and same store as the manager, the control API and MCP.

=item B<handlers> [args...]

Pass-through to C<tools/lazysite-handlers.pl>: the delivery handlers a form or
the schedule calls, which forms call which, and the schedule - and
C<convert>, the conversion an upgrade runs (SM842). Takes C<--domain NAME> or
C<--all> in place of C<--docroot>. A write needs C<--actor>.

=item B<repair> --docroot D | --domain NAME | --all [--dry-run]

Run the doctor, apply the fixes it can apply, then run it B<again> and
report the state after the repair - "the site is clean afterwards", not
"we ran --fix". Before the second run it gives each manager group the
capabilities this release added that it has no decision on (the users tool's
top-up, run as the site's owner); a capability declined stays declined.
C<--dry-run> reports what would be repaired and the top-up it would run, and
changes nothing.

=item B<starter> --docroot D (--list | --remove-unmodified [--dry-run])

The site's starter pages: lazysite's demos, sample contact and members
pages and the starter's welcome page, which a new site gets only with
C<provision --starter> (SM1285). C<--list> names each as unmodified or
edited, by provenance - its C<provenance: lazysite-starter> stamp, and its
bytes against the checksum the install recorded or the one shipped.
C<--remove-unmodified> removes the unmodified ones and their cached renders
and never an edited one; C<--dry-run> says what it would remove. Removing
runs as the site user and refuses root. A menu entry left linking a removed
page is named, not edited (SM1286).

=item B<probe> --docroot D | --domain NAME | --all

Ask each site's live front door whether a protected path is actually
refused, rather than whether the configuration says it should be. Run as
root it drops to the site's owner.

=item B<migrate-engine-tree> --docroot D | --all [--apply] [--back] [--min-version V]

Move a site's F<lazysite/> tree out of the document root to
F<E<lt>docrootE<gt>-lazysite> (SM293). Reports what it would do unless
C<--apply> is given; C<--back> reverses the move. C<--all> walks the
registry and, as root, drops to each site's owner. C<--min-version V>
skips sites below that version, so a fleet can be migrated as the release
rolls through its channels.

=item B<dev> [args...]

Pass-through to C<tools/lazysite-server.pl>, the local development server,
e.g. C<lazysite dev --docroot D --auto-index>.

=item B<demo> [--port N] [--dir PATH]

The zero-argument try-it path: fresh-install a scratch site from the host
payload (the same C<install.pl> run that C<provision> wraps) into
C<--dir> - default F<~/lazysite-demo>, or F<$TMPDIR/lazysite-demo>
without a HOME - as the B<current user> (root is refused, like every
site-tree write), then exec the dev server on C<--port> (default 8080)
and print the URL, where the site lives and how to remove it
(C<rm -rf> the directory). Re-running reuses an existing demo site
instead of reinstalling. The demo site is not recorded in the fleet
registry - it is a throwaway.

=item B<version>

Print the payload version (from C<VERSION>), its release channel (from
C<release-manifest.json>; C<unpackaged> for a bare checkout) and the
payload location.

=back

=head1 REGISTRY

C<provision> records each site as one file at
C</etc/lazysite/sites.d/E<lt>domainE<gt>> in an INI-ish key=value format:

  docroot=/home/user/web/example.com/public_html
  cgibin=/home/user/web/example.com/cgi-bin
  owner=user
  channel=edge
  policy=manual

The deb ships the directory root-owned, so an unprivileged provision run
usually cannot write it: in that case provisioning still succeeds and the
CLI prints the exact file for the admin to drop in place. Reads tolerate
missing or garbled entries (skipped with a warning, never fatal).

C<channel=> and C<policy=> are provision-time caches for fleet tooling;
the authoritative values are the site's own C<update_channel> and
C<update_policy> keys in F<lazysite.conf> (set with C<install.pl
--channel> / C<--policy>), which C<upgrade --all> and C<sites> prefer
whenever the conf is readable.

=head1 ENVIRONMENT

=over 4

=item LAZYSITE_REGISTRY_DIR

Override the registry directory (default C</etc/lazysite/sites.d>). Used
by the test suite and useful on non-FHS hosts.

=item LAZYSITE_CLI_FAKE_ROOT

B<Test-only.> When set, the CLI behaves as if it were running as uid 0 so
the test suite can exercise the root-refusal paths. It only ever makes the
CLI more restrictive; never set it in production.

=item LAZYSITE_DEMO_NO_SERVE

B<Test-only.> When set, C<demo> stops after the install and prints the
dev-server command it would have exec'd, so the test suite can verify the
round-trip without a listening server process. Never set it in
production.

=back

=head1 EXIT STATUS

0 on success; 1 on refusals and failures; 2 on usage errors. Pass-through
verbs forward the wrapped tool's exit status verbatim.

=head1 SEE ALSO

install.pl (lazysite-install(1)), lazysite-check(1), lazysite-users(1),
and F</usr/share/doc/lazysite-common/README.Debian> for the FastCGI pool
unit pattern (lazysite@.service).

=cut

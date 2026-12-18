#!/usr/bin/perl
# lazysite dev server - local development only, not for production use
use strict;
use warnings;
use IO::Socket::INET;
use File::Basename qw(dirname basename);
use Cwd            qw(abs_path);
use Encode;
use POSIX ();

# SM293: this server is standalone by design, but a third copy of "where does
# lazysite/ live" is exactly the drift that makes one directory mean two things,
# so it loads the resolver instead. Not the render path, so ADR 0001 does not
# apply here.
#
# Loaded at COMPILE time, and located from __FILE__ rather than $0. The test
# harness pulls this file in with require(), which both leaves $0 as the TEST
# script - so a $0-derived lib path points at the wrong tree - and returns before
# the main body runs, so a runtime require() here never executed and every call
# died with "Undefined subroutine".
use lib File::Basename::dirname( Cwd::abs_path(__FILE__) ) . '/../lib';
BEGIN {
    # SM366: locate the Lazysite module tree relative to this script
    # (run-in-place, tarball and Hestia installs), falling back to the system
    # @INC (package installs). The same bootstrap lazysite-users.pl has always
    # carried; without it this tool cannot start anywhere the modules are not
    # already on @INC, which is every install that is not a package.
    require Cwd;
    require File::Basename;
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib" ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
}

use Lazysite::Paths ();
use Lazysite::Extensions ();

# --- Module check ---

# SM887 F1: LWP::UserAgent WAS IN THIS LIST AND IS NOT USED ANYWHERE.
#
# Not by this file - there is no other mention of it - and not eagerly by the
# processor either: `require LWP::UserAgent` happens inside fetch_url /
# fetch_oembed, deliberately deferred (P-1), so a page with no remote include
# never loads it. The dev server was refusing to start over a module nothing in
# the request path had asked for.
#
# FOUND BY RUNNING IT, in a clean Ubuntu 24.04 container with the deb installed
# the way the packaging says: libwww-perl is a RECOMMENDS, so a
# --no-install-recommends install has everything the engine declares it needs
# and the dev server still would not come up. The message even told the
# operator to `sudo apt-get install libwww-perl`, which is advice to fix a
# problem they do not have.
#
# The rest of this list is real: the server binds a socket, and the processor
# it drives hard-depends on Template Toolkit and MultiMarkdown.
my @required = (
    [ 'IO::Socket::INET',    'libio-socket-inet6-perl' ],
    [ 'Text::MultiMarkdown', 'libtext-multimarkdown-perl' ],
    [ 'Template',            'libtemplate-perl' ],
    [ 'JSON::PP',            'libjson-perl' ],
);

my @missing;
for my $pair (@required) {
    my ( $mod, $pkg ) = @$pair;
    # L-11: block-form eval with explicit path munging (no stringy eval)
    eval {
        ( my $file = $mod ) =~ s{::}{/}g;
        require "$file.pm";    ## no critic (Modules::RequireBarewordIncludes)
    };
    push @missing, [ $mod, $pkg ] if $@;
}


if (@missing) {
    print "lazysite-server: missing required Perl modules:\n\n";
    printf "  %-30s (package: %s)\n", $_->[0], $_->[1] for @missing;
    print "\nOn Debian/Ubuntu:\n\n";
    print "  sudo apt-get install "
        . join( " \\\n    ", map { $_->[1] } @missing ) . "\n\n";
    print "On other systems, search your package manager for the module name.\n";
    exit 1;
}

# --- Optional modules ---

my @optional = (
    [ 'Template::Plugin::JSON::Escape', 'libtemplate-plugin-json-escape-perl',
        'Required for search index (search-index.md)' ],
);

my @opt_missing;
for my $pair (@optional) {
    my ( $mod, $pkg, $note ) = @$pair;
    eval "require $mod"; ## no critic (ProhibitStringyEval) - dynamic optional-module probe, dev server only
    push @opt_missing, [ $mod, $pkg, $note ] if $@;
}

if (@opt_missing) {
    print "lazysite-server: optional modules not installed:\n\n";
    printf "  %-40s %s\n", $_->[0], $_->[2] for @opt_missing;
    print "\n  sudo apt-get install "
        . join( " ", map { $_->[1] } @opt_missing ) . "\n\n";
}

my $has_hires = eval { require Time::HiRes; 1 };

my $LOG_COMPONENT = 'dev-server';

# SM051: ignore SIGPIPE so the server survives mid-response client
# disconnects (browser tab closed, navigation away, DevTools abort).
# Without this the write syscall gets SIGPIPE on the broken pipe and
# the server process exits 141. Ignoring the signal makes the write
# return EPIPE which the regular IO error path handles.
$SIG{PIPE} = 'IGNORE';

# SM091: exit cleanly on Ctrl-C / kill so the END block runs (removing the
# temporary browse cache and the error file). A signal otherwise terminates the
# process without running END, leaving /tmp/lazysite-browse-<pid> behind.
# SM1529 (n922): HUP too - its default is to end the process with no END, which left
# the pool's run directory behind.
$SIG{INT} = $SIG{TERM} = $SIG{HUP} = sub { exit 0 };

# --- Defaults ---

my $SCRIPT_DIR = dirname( abs_path($0) );
my $PORT       = 8080;
# SEC-2026-07 (H7): bind loopback by default - this is a local dev tool with no
# authentication on its static handler, so it must not be reachable off-host
# unless the operator explicitly opts in with --host (e.g. 0.0.0.0 for a LAN demo).
my $BIND         = '127.0.0.1';
my $DOCROOT      = abs_path("$SCRIPT_DIR/../starter");
my $PROCESSOR    = abs_path("$SCRIPT_DIR/../lazysite-processor.pl");
my $nocache      = 1;
my $auto_index   = 0;     # SM091: generate index + breadcrumb nav for an arbitrary tree
my $seed         = 1;     # seed scaffolding into a lazysite docroot (off for browsing)
my $ERR_FILE     = "/tmp/lazysite-server-$$.err";
my $LOG_FILE     = '';
my $BROWSE_CACHE = '';    # SM091: off-docroot cache base, set in --auto-index mode
my @EXTENSION_DIRS;       # SM1222: --extensions DIR, repeatable, in the order given
my $USE_POOL = 0;         # SM1529: --pool, local development only

# SM1529 (n922): THE DEVELOPMENT ENVIRONMENT a CGI run under --pool is given. The
# ordinary path runs a CGI as a child of this process, so it holds this server's
# whole environment; a pool worker's environment is the request's FastCGI parameters
# and nothing else, so the relayed CGI (the Odoo endpoint among them) saw neither the
# CA the Odoo call needs (SSL_CERT_FILE) nor the engine's library (PERL5LIB). These
# are handed over as parameters, each only when this server has it set. The one list,
# also the pool process's own environment. Never an identity variable (REMOTE_USER,
# the X-Remote-* headers, the payment headers): who a request is comes from the trust
# source, which clears what it did not set (SM794).
my @POOL_DEV_ENV = qw(
    PERL5LIB SSL_CERT_FILE SSL_CERT_DIR
    LAZYSITE_EXTENSION_DIRS LAZYSITE_CACHE_DIR
    LAZYSITE_DEV_SERVER LAZYSITE_LOG_LEVEL LAZYSITE_LOG_FORMAT
);
my %POOL;    # SM1529: the pool this server started: pid, dir, sock, out, parent
my %WARM;           # SM1576: the warm-fork parents this server started: pid => socket
my $WARM_PARENT;    # the server process that started them

END {
    # SM1529 R4: the PARENT stops the pool it started. A connection's child leaves
    # with POSIX::_exit and never reaches here; the pid test is the second guard.
    stop_warm_parents() if %WARM      && $WARM_PARENT == $$;
    stop_pool()      if $POOL{pid} && $POOL{parent} == $$;
    unlink $ERR_FILE if -f $ERR_FILE;
    if ( $BROWSE_CACHE && -d $BROWSE_CACHE ) {
        require File::Path;
        File::Path::remove_tree($BROWSE_CACHE);
    }
}

# --- Parse arguments ---

my $show_help = 0;

while (@ARGV) {
    my $arg = shift @ARGV;
    if    ( $arg eq '--port' )       { $PORT       = shift @ARGV; }
    elsif ( $arg eq '--host' )       { $BIND       = shift @ARGV; }
    elsif ( $arg eq '--docroot' )    { $DOCROOT    = abs_path( shift @ARGV ); }
    elsif ( $arg eq '--processor' )  { $PROCESSOR  = abs_path( shift @ARGV ); }
    elsif ( $arg eq '--extensions' ) { push @EXTENSION_DIRS, shift(@ARGV) // ''; }
    elsif ( $arg eq '--cache' )      { $nocache                 = 0; }
    elsif ( $arg eq '--auto-index' ) { $auto_index              = 1; }
    elsif ( $arg eq '--no-seed' )    { $seed                    = 0; }
    elsif ( $arg eq '--pool' )       { $USE_POOL                = 1; }
    elsif ( $arg eq '--debug' )      { $ENV{LAZYSITE_LOG_LEVEL} = 'DEBUG'; }
    elsif ( $arg eq '--log' )        { $LOG_FILE                = shift @ARGV; }
    elsif ( $arg eq '--help' )       { $show_help               = 1; }
    else {
        print STDERR "lazysite-server: unknown option: $arg\n";
        exit 1;
    }
}

if ($show_help) {
    print <<'HELP';
lazysite dev server - local development only, not for production use

Usage: perl tools/lazysite-server.pl [options]

Options:
  --port      PORT    Port to listen on (default: 8080)
  --host      ADDR    Address to bind (default: 127.0.0.1 - loopback only;
                      pass 0.0.0.0 to expose on the LAN for a demo)
  --docroot   PATH    Document root (default: ../starter)
  --processor PATH    Processor path (default: ../lazysite-processor.pl)
  --extensions DIR    Also look for extensions in DIR; repeat for several. Searched
                      in the order given, before the docroot's extensions/; a name
                      in two directories is served from the first. Each must be a
                      real directory (a symlink is refused), and a symlinked
                      script inside is skipped. Dev server only.
  --cache             Respect cache files (default: always regenerate)
  --auto-index        Generate a directory index + breadcrumb nav for any tree
                      that has no index.md (writes nothing to the docroot)
  --no-seed           Never seed lazysite scaffolding into the docroot
  --pool              Run the site on a FastCGI pool the server starts itself,
                      instead of a new perl per request. LOCAL DEVELOPMENT ONLY
                      (a lab timing the pool), not a way to serve a site on a
                      host. Needs the perl FCGI module. A pool that is down is a
                      503 that says so; the server never falls back to a new
                      perl. The pool stops with the server. The warm-fork
                      parent of each warm endpoint the site's extensions
                      declare is started with it and stopped with it, so such
                      a call has no program start either.
  --debug             Enable DEBUG level logging
  --log       FILE    Write log lines to file in addition to terminal
  --help              Show this help

No arguments needed to browse the starter site:

  cd /path/to/lazysite
  perl tools/lazysite-server.pl
  open http://localhost:8080/

To serve your own site:

  perl tools/lazysite-server.pl --docroot /path/to/your/public_html

To browse any tree of Markdown (no install, no cache, no theme, no index
files, nothing written back) - e.g. a docs/ folder or notes corpus:

  perl tools/lazysite-server.pl --docroot /path/to/tree --auto-index

Scaffolding is only ever seeded into a real lazysite docroot (one with a
lazysite/ dir or lazysite.conf.example); an arbitrary tree is left untouched.
--auto-index implies a read-only browse and never seeds.
HELP
    exit 0;
}

# Modulino guard: when loaded with require (a test wanting the pure helpers
# such as parse_cgi_headers), stop here - before path validation, seeding, the
# socket bind or the accept loop. Run directly as a script, caller() is false
# and we proceed. The subs below are already compiled and callable either way.
return 1 if caller;

# --- Validate paths ---

unless ( -d $DOCROOT ) {
    print STDERR "lazysite-server: docroot not found: $DOCROOT\n";
    exit 1;
}

# SM293: where this site keeps its engine tree - beside the docroot once
# migrated, inside it before. Computed HERE rather than beside $DOCROOT because
# --docroot is parsed above; deriving it earlier would pin it to the default
# starter tree and the seeding below would write into the wrong place.
#
my $LAZYSITE_DIR = Lazysite::Paths::lazysite_dir($DOCROOT);

unless ( -f $PROCESSOR ) {
    print STDERR "lazysite-server: processor not found: $PROCESSOR\n";
    exit 1;
}

# SM1222: each --extensions directory is checked before anything starts.
my @EXT_REPORT;
if (@EXTENSION_DIRS) {
    my @real;
    for my $given (@EXTENSION_DIRS) {
        my ( $dir, $err ) = check_extension_dir($given);
        if ( defined $err ) {
            print STDERR "lazysite-server: --extensions $given: $err\n";
            exit 1;
        }
        push @real, $dir;
    }
    @EXTENSION_DIRS = @real;
    @EXT_REPORT = extension_report( \@EXTENSION_DIRS, Lazysite::Extensions::extensions_dir("$DOCROOT/..") );

    # The CGIs this server runs read these; an installed engine is never started
    # here, so for it neither is set and its lookup is unchanged. PERL5LIB gives
    # a script that lives outside the tree the engine's lib/ it cannot find itself.
    $ENV{LAZYSITE_DEV_SERVER}     = 1;
    $ENV{LAZYSITE_EXTENSION_DIRS} = join ':', @EXTENSION_DIRS;
    my @libs = ( abs_path("$SCRIPT_DIR/../lib") );
    push @libs, $ENV{PERL5LIB} if length( $ENV{PERL5LIB} // '' );
    $ENV{PERL5LIB} = join ':', @libs;
}

# --- MIME types ---

my %MIME = (
    css   => 'text/css; charset=utf-8',
    js    => 'text/javascript; charset=utf-8',
    png   => 'image/png',
    jpg   => 'image/jpeg',
    jpeg  => 'image/jpeg',
    gif   => 'image/gif',
    svg   => 'image/svg+xml',
    ico   => 'image/x-icon',
    woff  => 'font/woff',
    woff2 => 'font/woff2',
    txt   => 'text/plain; charset=utf-8',
    xml   => 'application/xml; charset=utf-8',
    json  => 'application/json; charset=utf-8',
    pdf   => 'application/pdf',
    # SM1112: media and its captions, the same set as the processor's
    # %STATIC_CT (t/lint/264 holds every map together).
    mp4  => 'video/mp4',
    m4v  => 'video/mp4',
    webm => 'video/webm',
    ogv  => 'video/ogg',
    mp3  => 'audio/mpeg',
    ogg  => 'audio/ogg',
    oga  => 'audio/ogg',
    opus => 'audio/ogg',
    wav  => 'audio/wav',
    m4a  => 'audio/mp4',
    flac => 'audio/flac',
    vtt  => 'text/vtt; charset=utf-8',
);

# --- Seed scaffolding (only into a real lazysite docroot) ---

# SM091: seed auth/forms/conf scaffolding ONLY when the docroot is actually a
# lazysite site (it has a lazysite/ dir or a lazysite.conf.example). Pointed at an
# arbitrary tree - or in --auto-index browse mode, or with --no-seed - the server
# writes nothing into the docroot.
my $is_lazysite_docroot = ( -d $LAZYSITE_DIR )
    || ( -f "$DOCROOT/lazysite.conf.example" );
my $do_seed = $seed && !$auto_index && $is_lazysite_docroot;

# In browse mode, keep the processor's compile/layout cache off the docroot so
# rendering a page writes nothing into the tree being browsed.
$BROWSE_CACHE = "/tmp/lazysite-browse-$$" if $auto_index;

# --- Seed auth files from examples if needed ---

my $auth_dir = "$LAZYSITE_DIR/auth";
if ($do_seed) {
    require File::Path;
    File::Path::make_path($auth_dir) unless -d $auth_dir;
    for my $base (qw(users groups)) {
        my $example = "$auth_dir/$base.example";
        my $target  = "$auth_dir/$base";
        if ( -f $example && !-f $target ) {
            require File::Copy;
            File::Copy::copy( $example, $target );
            print "  seeded: lazysite/auth/$base\n";
        }
    }
}

# --- Seed lazysite.conf if missing ---

my $conf_target = "$LAZYSITE_DIR/lazysite.conf";
my $conf_source = "$DOCROOT/lazysite.conf.example";
if ( $do_seed && !-f $conf_target && -f $conf_source ) {
    require File::Copy;
    require File::Path;
    File::Path::make_path($LAZYSITE_DIR);
    File::Copy::copy( $conf_source, $conf_target );
    print "  seeded: lazysite/lazysite.conf\n";
}

# Copy the manager stylesheets to the web-accessible path.
#
# SM698: EVERY shipped sheet, not just the active one. The dev server does not
# know which style the conf names, and copying only one would make a style
# switch appear to do nothing here while working on a real install - a
# difference between the dev server and production is the worst kind of bug to
# chase, because the code is right in both.
{
    if ($do_seed) {
        require File::Path;
        require File::Copy;
        File::Path::make_path("$DOCROOT/manager/assets")
            unless -d "$DOCROOT/manager/assets";
        # EVERYTHING under assets/, not just manager-*.css. The install
        # manifest ships the whole directory (classification rule
        # ^starter/lazysite/manager/assets/), so a dev server that copied only
        # the sheets served a DIFFERENT set of files from production - and the
        # first thing that fell through the gap was fonts.css and its 21 faces,
        # which made the fonts look broken locally and fine on a real install.
        for my $src ( glob("$LAZYSITE_DIR/manager/assets/*") ) {
            my ($base) = $src =~ m{([^/]+)\z};
            if ( -d $src ) {
                File::Path::make_path("$DOCROOT/manager/assets/$base");
                for my $f ( glob("$src/*") ) {
                    my ($fb) = $f =~ m{([^/]+)\z};
                    File::Copy::copy( $f, "$DOCROOT/manager/assets/$base/$fb" );
                }
            }
            else {
                File::Copy::copy( $src, "$DOCROOT/manager/assets/$base" );
            }
        }
    }
}

# Seed form config from .example files if missing
if ($do_seed) {
    my $forms_dir = "$LAZYSITE_DIR/forms";
    require File::Path;
    File::Path::make_path($forms_dir) unless -d $forms_dir;
    require File::Copy;
    for my $base (qw(contact handlers smtp)) {
        my $target  = "$forms_dir/$base.conf";
        my $example = "$forms_dir/$base.conf.example";
        if ( !-f $target && -f $example ) {
            File::Copy::copy( $example, $target );
            print "  seeded: lazysite/forms/$base.conf\n";
        }
    }
}

my $nav_target = "$LAZYSITE_DIR/nav.conf";
my $nav_source = "$DOCROOT/nav.conf.example";
if ( $do_seed && !-f $nav_target && -f $nav_source ) {
    require File::Copy;
    File::Copy::copy( $nav_source, $nav_target );
    print "  seeded: lazysite/nav.conf\n";
}

# --- Seed log config from lazysite.conf (env var takes priority) ---

{
    my $conf_path = "$LAZYSITE_DIR/lazysite.conf";
    if ( -f $conf_path && open my $fh, '<', $conf_path ) {
        while (<$fh>) {
            if ( /^\s*log_level\s*:\s*(\S+)/ && !$ENV{LAZYSITE_LOG_LEVEL} ) {
                $ENV{LAZYSITE_LOG_LEVEL} = $1;
            }
            if ( /^\s*log_format\s*:\s*(\S+)/ && !$ENV{LAZYSITE_LOG_FORMAT} ) {
                $ENV{LAZYSITE_LOG_FORMAT} = $1;
            }
        }
        close $fh;
    }
}

# --- Start server ---

my $cache_label = $nocache ? 'disabled (pass --cache to enable)' : 'enabled';

my $manager_enabled = 0;
if ( open my $cfh, '<', "$LAZYSITE_DIR/lazysite.conf" ) {
    while (<$cfh>) { $manager_enabled = 1 if /^(?:manager|editor)\s*:\s*enabled/i }
    close $cfh;
}

# SM1222: a supervisor or test reading the startup lines through a pipe sees them at once.
$| = 1;
print "lazysite dev server\n";
print "  processor: $PROCESSOR\n";
print "  docroot:   $DOCROOT\n";
print "  url:       http://localhost:$PORT/\n";
print "  cache:     $cache_label\n";
print "  auto-index: " . ( $auto_index ? "on (generated index + breadcrumb nav)" : "off" ) . "\n";
print "  extensions: $_\n" for @EXT_REPORT;
print "  seeding:   " .  ( $do_seed ? "on" : "off (docroot left untouched)" ) . "\n";
print "  manager:   " .  ( $manager_enabled ? "enabled" : "disabled" ) . "\n";
print "  log level: " .  ( $ENV{LAZYSITE_LOG_LEVEL}  // 'INFO' ) . "\n";
print "  log format: " . ( $ENV{LAZYSITE_LOG_FORMAT} // 'text' ) . "\n";
start_pool()                                                    if $USE_POOL;
start_warm_parents()                                            if $USE_POOL;
print "  log file:  " . ( $LOG_FILE || 'terminal only' ) . "\n" if $LOG_FILE;
print "\nPress Ctrl+C to stop.\n\n";

my $server = IO::Socket::INET->new(
    LocalAddr => $BIND,
    LocalPort => $PORT,
    Proto     => 'tcp',
    Listen    => 5,
    ReuseAddr => 1,
) or die "lazysite-server: cannot bind to $BIND:$PORT: $!\n";

# --- Main loop ---

# SM1151 (P5/Q4, oom-lab finding): one connection at a time made a page's
# parallel requests queue behind the accept loop - the lab's page with four
# assets took four request-times, so its timings measured the queue, not the
# engine. Each connection is now handled in a forked child, up to
# $MAX_CONN at once (the browser's own parallelism is 6; 8 is headroom, and
# it bounds the processes a runaway client can make). Dev only: the CGI,
# FastCGI and pool paths are untouched.
#
# The child leaves with POSIX::_exit: the END block above would otherwise
# remove the temporary browse cache and the error file out from under the
# parent and the other children. The error file is per child for the same
# reason - $ERR_FILE was named for the parent's pid, so two children would
# have shared (and truncated) one stderr capture.
my $MAX_CONN = $ENV{LAZYSITE_DEV_MAX_CONN} || 8;
my %kids;

# SM1181 S5: the guard dev_bad_url runs, loaded once here so each connection's
# child inherits it rather than compiling it per request.
require Lazysite::BadUrl;
require Lazysite::Util;

sub reap_children {
    my ($block) = @_;
    while ( ( my $pid = waitpid( -1, $block ? 0 : POSIX::WNOHANG() ) ) > 0 ) {
        # SM1529 (n922): the pool is this process's child too. Its exit is noted, not
        # lost: stop_pool reaps nothing it was not told about, and a pool that died
        # before the stop made the stop wait its full ten seconds for a status this
        # loop had already taken.
        if ( $POOL{pid} && $pid == $POOL{pid} ) { $POOL{reaped} = 1; next }
        delete $kids{$pid};
        $block = 0;    # one blocking wait frees a slot; sweep the rest without blocking
    }
}

while ( my $client = $server->accept() ) {
    reap_children(0);
    reap_children(1) while keys %kids >= $MAX_CONN;

    my $pid = fork();
    if ( !defined $pid ) {    # no process to spare: serve it here, as before
        handle_request($client);
        close $client;
        next;
    }
    if ( !$pid ) {
        $SIG{INT} = $SIG{TERM} = $SIG{HUP} = 'DEFAULT';
        close $server;
        $ERR_FILE = "/tmp/lazysite-server-$$.err";
        handle_request($client);
        close $client;
        unlink $ERR_FILE if -f $ERR_FILE;
        STDOUT->flush;
        STDERR->flush;
        POSIX::_exit(0);
    }
    $kids{$pid} = 1;
    close $client;
}

# --- SM1529: the pool (--pool, local development only) ---

# The pool is lazysite-pool.pl, run as the user running this server (it skips its
# privilege drop then), with FRONT_DOOR=1 so its worker routes every request. The
# launcher serves the engine tree beside it unless its root carries SHARED-ENGINE,
# and a source tree has no installed layout, so - as tools/bench-surfaces.pl does -
# it runs from a throwaway engine root: a copy of the launcher, the library and the
# processor linked, the mark. The root, the socket and the pool's output file sit
# in one private (0700) run directory under the temp dir: the docroot's own
# lazysite/run/ is not used, because a --auto-index or --no-seed docroot is never
# written to and a deep docroot path would overrun a Unix socket's 103 bytes.
sub start_pool {
    require File::Temp;
    require Time::HiRes;
    require File::Path;
    require File::Copy;
    unless ( eval { require FCGI; 1 } ) {
        print STDERR "lazysite-server: --pool needs the perl FCGI module (Debian: libfcgi-perl)\n";
        exit 1;
    }
    require Lazysite::WarmFork::Wire;

    my $tmp = ( length( $ENV{TMPDIR} // '' ) && length( $ENV{TMPDIR} ) < 60 && -d $ENV{TMPDIR} ) ? $ENV{TMPDIR} : '/tmp';
    my $dir = File::Temp::tempdir( 'lazysite-pool-XXXXXX', DIR => $tmp, CLEANUP => 0 );
    chmod 0700, $dir;
    %POOL = ( dir => $dir, sock => "$dir/pool.sock", out => "$dir/pool.out", parent => $$ );

    my $engine = "$dir/engine";
    my $root   = abs_path("$SCRIPT_DIR/..");
    File::Path::make_path("$engine/tools");
    File::Copy::copy( "$SCRIPT_DIR/lazysite-pool.pl", "$engine/tools/lazysite-pool.pl" )
        or die "lazysite-server: cannot copy the pool launcher: $!\n";
    chmod 0755, "$engine/tools/lazysite-pool.pl";

    # The launcher's defaults (ruling 365) go where the launcher goes (n974).
    File::Copy::copy( "$SCRIPT_DIR/pool-limits.defaults", "$engine/tools/pool-limits.defaults" )
        or die "lazysite-server: cannot copy the pool launcher's defaults: $!\n";
    symlink( "$root/lib", "$engine/lib" );
    symlink( $PROCESSOR,  "$engine/lazysite-processor.pl" );
    my $parts = dirname($PROCESSOR) . '/lazysite-processor';
    symlink( $parts, "$engine/lazysite-processor" ) if -d $parts;
    open my $mark, '>', "$engine/SHARED-ENGINE" or die "lazysite-server: $engine/SHARED-ENGINE: $!\n";
    close $mark;

    my %penv = (
        PATH       => $ENV{PATH} // '/usr/bin:/bin',
        DOCROOT    => $DOCROOT,
        USER       => scalar( getpwuid($<) ),
        WORKERS    => 2,
        FRONT_DOOR => 1,
        CGIBIN     => $root,
        SOCKET     => $POOL{sock},
        ( map { defined $ENV{$_} ? ( $_ => $ENV{$_} ) : () }
                qw(HOME TMPDIR LANG), @POOL_DEV_ENV ),
    );

    STDOUT->flush;
    STDERR->flush;
    my $pid = fork();
    die "lazysite-server: cannot fork the pool: $!\n" unless defined $pid;
    if ( !$pid ) {
        # Its own process group (the whole pool is stopped by group), and no
        # inherited descriptor beyond stdio: a caller's lock must not outlive us.
        setpgrp( 0, 0 );
        local %ENV = %penv;
        open STDIN,  '<',  '/dev/null' or POSIX::_exit(127);
        open STDOUT, '>',  $POOL{out}  or POSIX::_exit(127);
        open STDERR, '>&', \*STDOUT    or POSIX::_exit(127);
        POSIX::close($_) for 3 .. 255;
        { no warnings 'exec';
            exec( $^X, "$engine/tools/lazysite-pool.pl", '--instance', 'devserver', '--socket', $POOL{sock}, '--run-dir', $dir ); }
        POSIX::_exit(127);
    }
    $POOL{pid} = $pid;
    setpgrp( $pid, $pid );   # as the child does, so the group exists whichever runs first

    # Bounded wait for the pool to answer (the workers need a moment to load the engine).
    my $why = 'it did not answer within 30 seconds';
    for ( 1 .. 150 ) {
        if ( waitpid( $pid, POSIX::WNOHANG() ) == $pid ) {
            $POOL{reaped} = 1;
            $why = 'it exited (status ' . ( $? >> 8 ) . ')';
            last;
        }
        if ( -S $POOL{sock} ) {
            my $r = Lazysite::WarmFork::Wire::request(
                $POOL{sock},
                { REQUEST_METHOD => 'HEAD',
                    REDIRECT_URL     => '/',
                    REQUEST_URI      => '/',
                    QUERY_STRING     => '',
                    DOCUMENT_ROOT    => $DOCROOT,
                    HTTP_HOST        => 'localhost',
                    REMOTE_ADDR      => '127.0.0.1',
                    HTTP_USER_AGENT  => 'lazysite-agent/dev-server-pool',
                    LAZYSITE_NOCACHE => $nocache,
                    ( $BROWSE_CACHE ? ( LAZYSITE_CACHE_DIR => "$BROWSE_CACHE/cache" ) : () ),
                },
                '',
                timeout => 5
            );
            if ( $r->{connected} && $r->{complete} ) {
                print "  pool:      pid $pid, socket $POOL{sock}, output $POOL{out}\n";
                print "  pool:      the site runs on the pool; no perl per request (local development only)\n";
                return;
            }
        }
        Time::HiRes::sleep(0.2);
    }
    print STDERR "lazysite-server: --pool: the pool did not come up ($why). Its output: $POOL{out}\n";
    if ( open my $o, '<', $POOL{out} ) {
        my @l = <$o>;
        close $o;
        splice @l, 0, @l - 10 if @l > 10;
        print STDERR "  | $_" for @l;
    }
    # The run directory holds the evidence; the process is stopped, the files stay.
    stop_pool( keep => 1 );
    exit 1;
}

# R4: TERM the pool's process group, wait a bounded ~10 s (WNOHANG), then KILL the
# group, reap, and remove the socket and the run directory.
sub stop_pool {
    my (%o) = @_;
    require Time::HiRes;
    local $?;    # END calls this; a wait here must not change the exit status
    my $pid = $POOL{pid} or return;
    # A signal that comes while the pool is being stopped must not cut the stop short
    # (a second Ctrl-C or TERM from an impatient caller ran exit, and END, again, and
    # left the run directory behind): the stop is bounded and is finished.
    local @SIG{qw(INT TERM HUP)} = ('IGNORE') x 3;
    kill 'TERM', -$pid;
    for ( 1 .. 100 ) {
        $POOL{reaped} = 1 if !$POOL{reaped} && waitpid( $pid, POSIX::WNOHANG() ) == $pid;
        last if $POOL{reaped} && !kill( 0, -$pid ); # the master reaped and no worker left in the group
        Time::HiRes::sleep(0.1);
    }
    kill 'KILL', -$pid;
    if ( !$POOL{reaped} ) {
        kill 'KILL', $pid;
        waitpid( $pid, 0 );
        $POOL{reaped} = 1;
    }
    unlink $POOL{sock} if defined $POOL{sock} && -S $POOL{sock};
    if ( !$o{keep} && defined $POOL{dir} && -d $POOL{dir} ) {
        require File::Path;
        File::Path::remove_tree( $POOL{dir} );
    }
    delete $POOL{pid};
    return;
}

# SM1576: --pool also starts the WARM-FORK PARENT of every warm endpoint the site's
# enabled extensions declare (hooks.endpoints, warm: 1), as the supervisor's service
# does on a host, so the pool's front door hands a call to a fresh child of a parent
# that compiled the endpoint once, and no perl starts per call. It names no
# extension: the endpoint's script comes from the hook index and is the file beside
# tools/ that the CGI path would run. The socket is where the pool's worker looks for
# it (the site's lazysite/run); a socket path past the Unix limit, or a script not
# found, leaves that endpoint to run as a program per call, said on the banner. The
# default path (no --pool) starts nothing. The parents are stopped with the pool.
sub start_warm_parents {
    require Lazysite::Extensions::Hooks;
    require Lazysite::WarmFork::Launch;
    require Lazysite::WarmFork::Wire;
    require File::Path;
    my $root = abs_path("$SCRIPT_DIR/..");
    for my $ep ( Lazysite::Extensions::Hooks::warm_endpoints($LAZYSITE_DIR) ) {
        my $script = "$root/$ep->{script}";
        my ( $sock, $why ) = Lazysite::WarmFork::Wire::socket_for( $LAZYSITE_DIR, $ep->{script} );
        if ( !-f $script || !-r _ ) {
            print "  warm:      $ep->{script} is not beside tools/; its calls run as a program each\n";
            next;
        }
        if ( !defined $sock ) {
            print "  warm:      $ep->{script}: $why; its calls run as a program each\n";
            next;
        }
        ( my $dir = $sock ) =~ s{/[^/]+\z}{};
        my $um = umask 077;
        File::Path::make_path( $dir, { mode => 0700 } );
        umask $um;
        chmod 0700, $dir;
        my ( $pid, $rd ) = Lazysite::WarmFork::Launch::start(
            docroot => $DOCROOT,       script => $script, socket => $sock,
            preload => $ep->{preload}, args   => [] );
        unless ($pid) {
            print "  warm:      $ep->{script}: the parent could not be started; its calls run as a program each\n";
            next;
        }
        if ( Lazysite::WarmFork::Launch::wait_ready( $pid, $rd, undef ) ) {
            $WARM{$pid} = $sock;
            $WARM_PARENT = $$;
            print "  warm:      $ep->{script}: pid $pid, socket $sock\n";
        }
        else {
            Lazysite::WarmFork::Launch::stop($pid);
            unlink $sock if -S $sock;
            print "  warm:      $ep->{script}: the parent did not say it was ready; its calls run as a program each\n";
        }
    }
    return;
}

# Stop every parent this server started, by pid, and remove its socket.
sub stop_warm_parents {
    require Lazysite::WarmFork::Launch;
    local $?;
    local @SIG{qw(INT TERM HUP)} = ('IGNORE') x 3;
    for my $pid ( sort { $a <=> $b } keys %WARM ) {
        Lazysite::WarmFork::Launch::stop($pid);
        my $sock = delete $WARM{$pid};
        unlink $sock if defined $sock && -S $sock;
        ( my $dir = $sock // '' ) =~ s{/[^/]+\z}{};
        rmdir $dir if length $dir && -d $dir;    # only when empty
    }
    return;
}

# --- Request handler ---

# Parse a CGI response header block into ($status, $content_type, \@extra).
# RI-001: @extra is an ordered list of [name, value] pairs, so a header
# name that repeats (e.g. two Set-Cookie headers from lazysite-auth.pl -
# the session cookie plus the SM099 display marker) is preserved rather
# than collapsed to the last value by a name-keyed hash.
sub parse_cgi_headers {
    my ($header_block) = @_;
    my $status         = '200 OK';
    my $content_type   = 'text/html; charset=utf-8';
    my @extra;
    for my $line ( split /\r?\n/, $header_block ) {
        if ( $line =~ /^Status:\s*(.+)/i ) {
            $status = $1;
        }
        elsif ( $line =~ /^Content-type:\s*(.+)/i ) {
            $content_type = $1;
        }
        elsif ( $line =~ /^Content-Length:/i ) {
            # SM1113: the engine's static serve now sends its own, and this
            # server writes one from the body it relays. Passing both on gave
            # two Content-Length lines, which nginx refuses as a 502
            # (t/integration/43 found it). The relayed body is the truth here,
            # as it is for Apache, which also sets its own.
            next;
        }
        elsif ( $line =~ /^([^:]+):\s*(.+)/ ) {
            push @extra, [ $1, $2 ];
        }
    }
    return ( $status, $content_type, \@extra );
}

# SM1222: one --extensions argument -> ( absolute path, undef ) or ( undef,
# reason ). The directory must exist and be a real directory: a symlink in the
# last place is refused (the same rule the registry applies to the scripts in
# it, and for the same reason - what is served is what is on disk where it was
# named). A colon cannot be carried in the list the CGIs read.
sub check_extension_dir {
    my ($given) = @_;
    return ( undef, 'a directory is required' ) unless length $given;
    return ( undef, 'a colon cannot be in the path' ) if $given =~ /:/;
    ( my $trim = $given ) =~ s{(?<=.)/+\z}{};
    my $parent = abs_path( dirname($trim) );
    return ( undef, 'not found' ) unless defined $parent;
    my $abs = ( $parent eq '/' ? '' : $parent ) . '/' . basename($trim);
    return ( undef, 'is a symlink, which is refused (name the real directory)' ) if -l $abs;
    return ( undef, 'not found' ) unless -d $abs;
    return ( $abs,  undef );
}

# SM1222: the startup lines for the directories (already checked), in the order
# searched: what each holds, a symlinked script skipped, and any name held by
# more than one directory with the one that wins. $beside is the docroot's own
# extensions/, searched after them.
sub extension_report {
    my ( $dirs, $beside ) = @_;
    my ( @lines, %first );
    for my $d ( @{$dirs}, ( defined $beside && -d $beside ? ( abs_path($beside) // $beside ) : () ) ) {
        my ( @names, @links );
        if ( opendir my $dh, $d ) {
            for my $f ( sort grep { /\A[A-Za-z0-9_.-]+\.pl\z/ } readdir $dh ) {
                if    ( -l "$d/$f" ) { push @links, $f }
                elsif ( -f "$d/$f" ) { push @names, $f }
            }
            closedir $dh;
        }
        my $tag = ( $d eq ( abs_path($beside) // '' ) ) ? "$d (beside the docroot, last)" : $d;
        push @lines, "$tag: " . ( @names ? join( ', ', @names ) : 'no scripts' );
        push @lines, "$d: skipped, a symlink: " . join( ', ', @links ) if @links;
        for my $n (@names) {
            if ( defined $first{$n} ) {
                push @lines, "$n is in $first{$n} and $d: $first{$n} wins (first searched)";
            }
            else { $first{$n} = $d }
        }
    }
    return @lines;
}

# The CGI a /cgi-bin/ request runs: ($path, $name, $direct). The default is the
# processor, with no name. /cgi-bin/lazysite-*.pl names a script beside the
# tools/ directory, run behind the auth wrapper when the site has accounts.
#
# P8 (WORK-PLAN-0154): /cgi-bin/form-handler.pl is the extension an installed site
# links into cgi-bin (install.pl post_install_steps), so every native form posts
# there - and this server answered 404. It runs DIRECT ($direct = 1), as it does
# installed: a plain CGI outside the auth wrapper, reading no identity (SM402).
sub cgi_target_for {
    my ( $uri, $script_dir, $processor ) = @_;
    if ( $uri =~ m{^/cgi-bin/(lazysite-[\w-]+\.pl)} ) {
        my $rel = $1;
        my $cgi = abs_path("$script_dir/../$rel");
        return ( ( $cgi && -f $cgi ) ? $cgi : $processor, $rel, 0 );
    }
    if ( $uri =~ m{\A/cgi-bin/(form-handler\.pl)\z} ) {
        my $rel = $1;
        # SM1142: the one resolver, which takes the --extensions directories
        # first (a real file, no symlink; SM1222).
        my $found = Lazysite::Extensions::locate( $rel, "$script_dir/.." );
        my $cgi   = defined $found ? abs_path($found) : undef;
        return ( $cgi, $rel, 1 ) if $cgi && -f $cgi;
    }
    return ( $processor, undef, 0 );
}

# SM1181 S5 (SM1082 C2, R6 ruled yes): THE SURFACES THAT VERIFY THEIR OWN CALLERS.
#
# The Odoo and data endpoints verify the session cookie themselves (SM411), MCP
# its bearer (SM076) and OAuth its client and grant, and none reads what the auth
# wrapper writes (the data endpoint clears and rewrites it; MCP strips it). No
# shipped front end wraps them - every template wraps the processor and the
# manager API only - but this server wrapped every lazysite-*.pl on a site with
# accounts, so here the four ran as two programs where production runs one: the
# lab's ~210 ms `?csrf=1` floor (lazysite/inbox/2026-10-19-what-lazysite-adds-
# to-an-odoo-call.md). They now run direct, as installed. (The list is in the
# sub, not a file-scope hash, so a test that require()s this file - stopping at
# the modulino guard - asks the same question.)
sub self_verifying {
    my ($rel) = @_;
    return ( defined $rel && $rel =~ /\Alazysite-(?:odoo|data|mcp|oauth)\.pl\z/ ) ? 1 : 0;
}

# SM1181 S5: the bad-URL guard (SM128) for a request this server runs without the
# wrapper - the wrapper's guard, Lazysite::BadUrl::guard (S1), with the wrapper's
# inputs: this request's lazysite.conf lines and THE visitor address under
# trusted_proxies (SM929; absent is the default range, empty trusts nothing).
# Called inside the request's environment, which holds REMOTE_ADDR and HTTP_HOST.
# 1 = refuse.
sub dev_bad_url {
    my ($uri) = @_;
    require Lazysite::BadUrl;
    require Lazysite::Util;
    my @lines;
    if ( open my $fh, '<:utf8', "$LAZYSITE_DIR/lazysite.conf" ) {
        @lines = <$fh>;
        close $fh;
    }
    my $spec;
    for (@lines) {
        if (/^trusted_proxies\s*:\s*(.*?)\s*$/) { $spec = $1; last }
    }
    no warnings 'once';
    local $Lazysite::Util::COMPONENT = $LOG_COMPONENT;
    return Lazysite::BadUrl::guard( docroot => $DOCROOT, path => $uri,
        ip => Lazysite::Util::request_address($spec), conf_lines => \@lines );
}

sub handle_request {
    my ($client) = @_;

    # SM019c: byte semantics for all socket I/O. Without this, any
    # inherited or default PerlIO layer could decode/encode bytes
    # on write, which double-encodes binary CGI bodies (zip, image).
    binmode $client;

    my $t0 = $has_hires ? Time::HiRes::time() : 0;

    # Read request line
    my $request_line = <$client>;
    return unless defined $request_line;
    $request_line =~ s/\r?\n$//;

    # Read headers
    my %req_headers;
    my $content_length   = 0;
    my $content_type_req = '';
    while ( my $header = <$client> ) {
        last if $header =~ /^\r?\n$/;
        if ( $header =~ /^([^:]+):\s*(.+?)\r?\n?$/ ) {
            $req_headers{ lc($1) } = $2;
        }
    }
    $content_length   = $req_headers{'content-length'} || 0;
    $content_type_req = $req_headers{'content-type'}   || '';

    # Read POST body
    my $post_body = '';
    if ( $content_length > 0 ) {
        read( $client, $post_body, $content_length );
    }

    # Parse method and URI
    my ( $method, $raw_uri ) = $request_line =~ m{^(\S+)\s+(\S+)};
    return unless defined $method && defined $raw_uri;

    # Strip query string for file lookup, capture for CGI env
    my $query_string = '';
    ( my $uri = $raw_uri ) =~ s/\?(.*)$// && ( $query_string = $1 );

    # Normalise: / -> /index for processor, but check static first
    my $file_path = $DOCROOT . $uri;

    # SEC-2026-07 (H7): the dev server's own static/auto-index handlers run
    # BEFORE the processor's confinement, so without this an unauthenticated GET
    # for /lazysite/auth/users, /lazysite/auth/.secret, a log, or
    # ../../etc/passwd (curl --path-as-is) was served raw. Confine to the
    # docroot and deny the lazysite/ management tree + dotfiles, matching the
    # production Apache/nginx vhosts. Denied -> 404 (no existence oracle).
    if ( $method eq 'GET' && -e $file_path && !_dev_path_ok( $uri, $file_path ) ) {
        serve_denied( $client, $uri, $t0 );
        return;
    }

    # Static file serving
    if ( $method eq 'GET' && _dev_serve_direct( $file_path, $DOCROOT ) ) {
        serve_static( $client, $file_path, $method, $uri, $t0, $query_string, \%req_headers );
        return;
    }

    # A DIRECTORY WITHOUT ITS TRAILING SLASH REDIRECTS, as Apache's mod_dir
    # does by default on a real deployment. Without it /docs/features answered
    # 404 here while /docs/features/ served, and the same URL worked in
    # production - so a link that is fine on a live site looked broken locally,
    # which is the wrong way round for a development server to be wrong.
    #
    # Same class as the asset copy above: a dev server that serves a DIFFERENT
    # set of responses from production sends you hunting for product faults
    # that are its own.
    if ( $method eq 'GET' && $uri !~ m{/$} && $uri !~ m{\?} ) {
        ( my $dpath = $uri ) =~ s{/+$}{};
        my $dir_fs = length $dpath ? "$DOCROOT$dpath" : $DOCROOT;
        if ( -d $dir_fs && !-f "$dir_fs.md" ) {
            my $to = $uri . '/';
            print {$client} "HTTP/1.1 301 Moved Permanently\r\n"
                . "Location: $to\r\n"
                . "Content-Length: 0\r\n"
                . "Connection: close\r\n\r\n";
            log_event( 'INFO', $uri, 'request',
                method => $method, status => '301 Moved Permanently',
                ms     => int( ( time() - $t0 ) * 1000 ) );
            return;
        }
    }

    # SM091: --auto-index. A GET for a directory with no index.md (and no
    # same-named <dir>.md) gets a generated listing instead of a 404, so an
    # arbitrary tree of Markdown is browsable. Nothing is written to the docroot.
    if ( $auto_index && $method eq 'GET' ) {
        ( my $dpath = $uri ) =~ s{/+$}{};
        my $dir_fs = length $dpath ? "$DOCROOT$dpath" : $DOCROOT;
        if ( -d $dir_fs && !-f "$dir_fs/index.md" && !-f "$dir_fs.md" ) {
            serve_auto_index( $client, $dir_fs, $uri, $t0 );
            return;
        }
    }

    # Determine which script to run
    my $auth_script = abs_path("$SCRIPT_DIR/../lazysite-auth.pl");
    my $manager_api = abs_path("$SCRIPT_DIR/../lazysite-manager-api.pl");
    my $auth_users  = "$LAZYSITE_DIR/auth/users";
    my $use_auth    = -f $auth_users && -f $auth_script;

    # Pick the ultimate target CGI. Default is the processor; /cgi-bin/*.pl
    # overrides with the explicit script.
    my ( $target, $target_rel, $direct ) = cgi_target_for( $uri, $SCRIPT_DIR, $PROCESSOR );

    # SM070: /dav routes straight to lazysite-dav.pl, bypassing the auth
    # wrapper - the WebDAV endpoint performs its own HTTP Basic auth and
    # must not see cookie-derived X-Remote-* headers. PATH_INFO is the
    # part after /dav, url-decoded to match what Apache's ScriptAlias
    # would hand a CGI; SCRIPT_NAME is the mount point.
    my $is_dav        = 0;
    my $dav_path_info = '';
    if ( $uri eq '/dav' || $uri =~ m{^/dav/} ) {
        my $dav_script = abs_path("$SCRIPT_DIR/../lazysite-dav.pl");
        if ( $dav_script && -f $dav_script ) {
            $is_dav        = 1;
            $target        = $dav_script;
            $dav_path_info = $uri;
            $dav_path_info =~ s{^/dav}{};
            $dav_path_info =~ s/%([0-9A-Fa-f]{2})/chr hex $1/ge;
        }
    }

    # Under `use_auth` mode, always run lazysite-auth.pl first so that
    # HTTP_X_REMOTE_USER / _GROUPS are set from the signed cookie before
    # the target CGI (processor OR manager-api OR any other cgi-bin
    # script) runs. The auth wrapper exec()s whatever LAZYSITE_PROCESSOR
    # points at, so we thread the real target through that env var.
    #
    # Exception: requests *to* lazysite-auth.pl itself (login/logout
    # endpoints) must go direct, or we'd exec ourselves recursively.
    #
    # SM1181 S5 (R6): and the surfaces that verify their own callers run direct
    # too (self_verifying below). Wrapping them made this server wider than any
    # production front end and cost the lab's Odoo call a second program.
    my $script = $target;
    my $self_verifying = $target ne $PROCESSOR && self_verifying($target_rel);
    if ( $use_auth && !$is_dav && !$direct && !$self_verifying ) {
        my $target_is_auth = defined $target_rel && $target_rel eq 'lazysite-auth.pl';
        $script = $auth_script unless $target_is_auth;
    }

    # Build CGI environment
    my %env = (
        DOCUMENT_ROOT      => $DOCROOT,
        REDIRECT_URL       => $uri,
        REQUEST_URI        => $raw_uri,
        REQUEST_METHOD     => $method,
        QUERY_STRING       => $query_string,
        CONTENT_LENGTH     => $content_length,
        CONTENT_TYPE       => $content_type_req,
        REQUEST_SCHEME     => 'http',
        SERVER_NAME        => 'localhost',
        SERVER_PORT        => $PORT,
        REMOTE_ADDR        => $client->peerhost || '127.0.0.1',
        LAZYSITE_NOCACHE   => $nocache,
        LAZYSITE_PROCESSOR => $target,    # real CGI target (auth wrapper execs this)
        ( $BROWSE_CACHE ? ( LAZYSITE_CACHE_DIR => "$BROWSE_CACHE/cache" ) : () ),
        ( $ENV{LAZYSITE_LOG_LEVEL} ? ( LAZYSITE_LOG_LEVEL => $ENV{LAZYSITE_LOG_LEVEL} ) : () ),
        ( $ENV{LAZYSITE_LOG_FORMAT} ? ( LAZYSITE_LOG_FORMAT => $ENV{LAZYSITE_LOG_FORMAT} ) : () ),
    );

    # Forward every request header to the CGI env per the CGI/1.1
    # convention: `X-Foo-Bar: baz` becomes HTTP_X_FOO_BAR=baz. The two
    # exceptions are Content-Length and Content-Type, which go in as
    # CONTENT_LENGTH / CONTENT_TYPE without the HTTP_ prefix - those
    # are already set above from the parsed values. Previously only
    # Cookie was forwarded, which silently dropped X-CSRF-Token (and
    # anything else the client sent), breaking the manager API's CSRF
    # verification on POST.
    for my $h ( keys %req_headers ) {
        next if $h eq 'content-length' || $h eq 'content-type';
        ( my $env_key = uc($h) ) =~ tr/-/_/;
        $env{"HTTP_$env_key"} = $req_headers{$h};
    }

    if ($is_dav) {
        $env{PATH_INFO}   = $dav_path_info;
        $env{SCRIPT_NAME} = '/dav';
    }

    local @ENV{ keys %env } = values %env;

    # SM1181 S5: the wrapper ran the bad-URL guard (SM128) for these requests
    # before it exec'd them; with no wrapper, this server runs the same guard, on
    # the same condition (a site with accounts, where the wrapper ran at all).
    if ( $use_auth && $self_verifying && dev_bad_url($uri) ) {
        print $client "HTTP/1.0 403 Forbidden\r\n"
            . "Content-Type: text/plain; charset=utf-8\r\n"
            . "Content-Length: 14\r\n"
            . "Connection: close\r\n\r\n"
            . "403 Forbidden\n";
        log_event( 'INFO', $uri, 'request', method => $method, status => '403 Forbidden',
            ms => $has_hires ? int( ( Time::HiRes::time() - $t0 ) * 1000 ) : 0 );
        return;
    }

    my $output;
    if ($USE_POOL) {
        # SM1529 R2/R3: the pool answers, with the CGI environment built above; no
        # perl is run here, and a pool that does not answer is never covered by one.
        # This request's own values win; the rest of the development environment is
        # handed over as the ordinary path's child would hold it (@POOL_DEV_ENV).
        my %params = %env;
        for my $name (@POOL_DEV_ENV) {
            next                         if exists $params{$name};
            $params{$name} = $ENV{$name} if length( $ENV{$name} // '' );
        }
        my $r = Lazysite::WarmFork::Wire::request( $POOL{sock}, \%params, $post_body, timeout => 120 );
        unless ( $r->{connected} && $r->{complete} ) {
            my $why  = $r->{why} // ( $r->{timed_out} ? 'timed out' : 'no answer' );
            my $body = "503 Service Unavailable: the pool is down ($why).\n"
                . "lazysite-server --pool never runs the site any other way. Pool output: $POOL{out}\n";
            print $client "HTTP/1.0 503 Service Unavailable\r\n"
                . "Content-Type: text/plain; charset=utf-8\r\n"
                . "Content-Length: " . length($body) . "\r\n"
                . "Connection: close\r\n\r\n"
                . $body;
            log_event( 'ERROR', $uri, 'pool down', method => $method, status => '503 Service Unavailable', error => $why );
            return;
        }
        $output = $r->{out};
    }
    elsif ( length $post_body ) {
        my $post_file = "/tmp/lazysite-post-$$.dat";
        # L-7: previously this open() was unchecked - silent data loss if
        # /tmp was full. Now 500s back to the client on failure.
        my $pf;
        unless ( open( $pf, '>:raw', $post_file ) ) {
            my $err = $!;
            log_event( 'ERROR', $uri, 'cannot write POST tempfile',
                path => $post_file, error => $err );
            print $client "HTTP/1.0 500 Internal Server Error\r\n";
            print $client "Content-Type: text/plain\r\n\r\n";
            print $client "500 Internal Server Error\n";
            return;
        }
        print $pf $post_body;
        close $pf;
        $output = qx(cat \Q$post_file\E | perl \Q$script\E 2>$ERR_FILE);
        unlink $post_file;
    }
    else {
        $output = qx(perl \Q$script\E 2>$ERR_FILE);
    }

    # Display stderr log lines with colour
    if ( -s $ERR_FILE and open my $err, '<', $ERR_FILE ) {
        while ( my $line = <$err> ) {
            chomp $line;
            display_log_line($line);
            if ( $LOG_FILE && open my $lf, '>>', $LOG_FILE ) {
                print $lf "$line\n";
                close $lf;
            }
        }
        close $err;
    }

    # Parse CGI response - split headers from body at blank line.
    # RI-001: keep the extra headers as an ordered LIST of [name, value]
    # pairs, not a name-keyed hash. A CGI legitimately emits the same
    # header name more than once - lazysite-auth.pl sends two Set-Cookie
    # headers (the HttpOnly session cookie plus the SM099 display marker);
    # a hash collapsed them to one, dropping the real auth cookie (and, on
    # logout, dropping the cookie-clearing header). A real web server emits
    # every repeat; so does the dev server now.
    my $status       = '200 OK';
    my $content_type = 'text/html; charset=utf-8';
    my @extra_headers;

    if ( $output =~ s/\A(.*?)\r?\n\r?\n//s ) {
        ( $status, $content_type, my $extra ) = parse_cgi_headers($1);
        @extra_headers = @{$extra};
    }

    # Send HTTP response.
    #
    # SM019c: qx() already returns raw bytes from the CGI process
    # (no utf8 flag set), so passing them through Encode::encode_utf8
    # double-encodes every high byte and corrupts binary responses
    # (zip download, image/* downloads). For text responses the
    # CGI already emits UTF-8 bytes via its own ':utf8' layer, so
    # passing the raw bytes through is correct in both cases.
    # Force-clear any utf8 flag defensively via the ::bytes scope
    # so length() gives byte count even if some future change taints
    # $output with the flag.
    my $body = $output;

    # SM091: --auto-index also injects a breadcrumb nav at the top of each
    # rendered page, so any note links back up to its folder and the root
    # without a nav.conf and without writing anything.
    if ( $auto_index && $content_type =~ /html/i && !grep { lc $_->[0] eq 'content-encoding' } @extra_headers && $body =~ /<body[^>]*>/i ) { # SM1498: not a gzip body
        my $crumb = breadcrumb_html($uri);
        $body =~ s{(<body[^>]*>)}{$1\n$crumb}i;
    }

    my $length = do { use bytes; length($body) };

    # Content-Type from the CGI may declare its own charset (most
    # do for text, none for binary). Forward it verbatim.

    print $client "HTTP/1.0 $status\r\n";
    print $client "Content-Type: $content_type\r\n";
    for my $h (@extra_headers) {
        print $client "$h->[0]: $h->[1]\r\n";
    }
    print $client "Content-Length: $length\r\n";
    print $client "Connection: close\r\n";
    print $client "\r\n";
    print $client $body;

    # Log
    my $ms = $has_hires ? int( ( Time::HiRes::time() - $t0 ) * 1000 ) : 0;
    log_event( 'INFO', $uri, 'request', method => $method, status => $status, ms => $ms );
}

# SEC-2026-07 (H7): is this filesystem path safe for the dev server to expose?
# Rejects traversal, anything under the lazysite/ management tree (secrets,
# hashes, ACLs, logs), and dotfiles/dotdirs - parity with the production vhosts.
# Confinement is by realpath so a symlink out of the docroot is caught too.
# Should the dev server answer this GET from disk itself, or hand it to the CGI
# path? Extracted as a predicate so it can be tested without a port, the way
# _dev_path_ok already is.
#
# Two reasons to decline:
#
#   * a source file, or a .html that HAS a .md/.url source - the processor owns
#     the render, and serving the cached .html here would skip it.
#   * SM223: the site has an ACL store. Serving an existing file here, before the
#     processor, is the same structural gap the production vhosts had - the
#     engine never sees the request, so no ACL it holds can apply, and a private
#     PDF is handed to anyone who knows its path. Falling through instead reaches
#     the CGI path, which under use_auth runs lazysite-auth.pl first, so the
#     processor gets a TRUSTED identity and can make the read decision.
#
# A site with no acls.json keeps direct static serving exactly as before, which
# is the same "pay nothing unless you asked for this" property the vhost rules
# have.
sub _dev_serve_direct {
    my ( $file_path, $docroot ) = @_;
    return 0 unless -f $file_path;
    return 0 if $file_path =~ /\.(?:md|url|tt|conf|brief)$/;
    return 0
        if $file_path =~ /\.html$/
        && ( -f ( $file_path =~ s/\.html$/.md/r )
        || -f ( $file_path =~ s/\.html$/.url/r ) );
    # SM293: resolved, not rebuilt - on a migrated site the ACL store is beside
    # the docroot, and a literal path here would report "no ACL store" and hand
    # every protected static straight to the visitor (SM223's whole condition).
    return 0 if -f ( Lazysite::Paths::lazysite_dir($docroot) . '/auth/acls.json' );
    return 1;
}

sub _dev_path_ok {
    my ( $uri, $fs, $docroot ) = @_;
    $docroot //= $DOCROOT;
    return 0 if $uri =~ m{(?:^|/)\.\.(?:/|$)};    # traversal (defense in depth)
    my $real  = abs_path($fs)      // return 0;
    my $droot = abs_path($docroot) // return 0;
    return 0 unless $real eq $droot || index( $real, "$droot/" ) == 0;
    ( my $rel = substr( $real, length $droot ) ) =~ s{^/+}{};
    return 0 if $rel =~ m{\Alazysite(?:/|\z)};    # management tree
    return 0 if $rel =~ m{(?:\A|/)\.[^/]};        # dotfile / dotdir
    return 1;
}

sub serve_denied {
    my ( $client, $uri, $t0 ) = @_;
    my $body = "Not found\n";
    print $client "HTTP/1.0 404 Not Found\r\n";
    print $client "Content-Type: text/plain\r\n";
    print $client "Content-Length: " . length($body) . "\r\n";
    print $client "Connection: close\r\n\r\n";
    print $client $body;
    my $ms = $has_hires ? int( ( Time::HiRes::time() - $t0 ) * 1000 ) : 0;
    log_event( 'WARN', $uri, 'request', status => '404 Not Found', ms => $ms,
        denied => 1 );
}

# SM1498 (ruling 290), SM1533: the engine's rules for a static, for the files this
# server hands over itself. The processor's _static_versioned and this are two
# statements of one rule: the mirror's fingerprint, the installed engine version
# (or, with none installed, the dev version of R3) on the five core assets, and -
# the part that is one piece of code - a `v=` that is the file's own 12-hex hash,
# asked of Lazysite::StaticVersion, as the processor asks it. t/tools/779 drives
# this and the processor on one table of URLs and compares the answers. A static
# the ACL store governs never reaches this: _dev_serve_direct sends it to the
# processor, which never gives it a long header.
sub _dev_static_versioned {
    my ( $real, $uri, $query, $ldir ) = @_;
    my ($v) = ( $query // '' ) =~ /(?:\A|&)v=([A-Za-z0-9._-]{1,64})(?:&|\z)/ or return 0;
    my $hfile = ( $ldir // '' ) . '/cache/static-hash.json';
    require Lazysite::StaticVersion;
    if ( $uri =~ m{\A/lazysite-assets/} ) {
        if ( $real =~ m{\A(.*?/lazysite-assets)/([A-Za-z0-9_-]+)(?:/([A-Za-z0-9_-]+))?/}x ) {
            my ( $root, $layout, $theme ) = ( $1, $2, $3 );
            for my $dir ( grep { defined } ( defined $theme ? "$root/$layout/$theme" : undef ), "$root/$layout" ) {
                open my $fh, '<', "$dir/.fingerprint" or next;
                my $fp = <$fh> // '';
                close $fh;
                return 1 if $fp =~ /\A([0-9a-f]{12})\s*\z/ && $1 eq $v;
            }
        }
    }
    elsif ( $uri eq '/assets/lazysite-chrome.css'
        || $uri eq '/assets/lazysite-chrome.js'
        || $uri eq '/assets/lazysite-data.js'
        || $uri eq '/assets/lazysite-account.js'
        || $uri eq '/assets/lazysite-app.js' )
    {
        my $ver = '';
        if ( open my $fh, '<', ( $ldir // '' ) . "/.install-state.json" ) {
            local $/;
            my $j = <$fh>;
            close $fh;
            require JSON::PP;
            my $d = eval { JSON::PP::decode_json($j) };
            $ver = $d->{version} if ref $d eq 'HASH' && defined $d->{version};
        }
        return 1 if length $ver && $ver eq $v;
        if ( !length $ver && $v =~ /\Adev-[0-9a-f]{12}\z/ ) {
            ( my $droot = $real ) =~ s/\Q$uri\E\z//;
            my $dev = Lazysite::StaticVersion::dev_version( $droot, $hfile );
            return 1 if length $dev && $dev eq $v;
        }
    }
    return Lazysite::StaticVersion::hash_matches( $real, $v, $hfile );
}

sub _dev_http_date {
    my ($t) = @_;
    my @d   = qw(Sun Mon Tue Wed Thu Fri Sat);
    my @m   = qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec);
    my @g   = gmtime $t;
    return sprintf '%s, %02d %s %04d %02d:%02d:%02d GMT', $d[ $g[6] ], $g[3], $m[ $g[4] ], $g[5] + 1900, @g[ 2, 1, 0 ];
}

# Does the request's If-None-Match (or, without one, If-Modified-Since) name this
# version of the file? Environment-free so the harness can drive it.
sub _dev_not_modified {
    my ( $etag, $mtime, $inm, $ims ) = @_;
    if ( defined $inm ) {
        for my $cand ( split /\s*,\s*/, $inm ) {
            $cand =~ s/\A\s+|\s+\z//g;
            return 1 if $cand eq '*' || $cand eq $etag;
        }
        return 0;
    }
    if ( defined $ims && $ims =~ /\A\s*\w{3},[ ](\d\d)[ ](\w{3})[ ](\d{4})[ ](\d\d):(\d\d):(\d\d)[ ]GMT\s*\z/x ) {
        my %mon = ( Jan => 0, Feb => 1, Mar => 2, Apr => 3, May => 4, Jun => 5, Jul => 6, Aug => 7, Sep => 8, Oct => 9, Nov => 10, Dec => 11 );
        return 0 unless exists $mon{$2};
        require Time::Local;
        my $since = eval { Time::Local::timegm( $6, $5, $4, $1, $mon{$2}, $3 ) };
        return 1 if defined $since && $mtime <= $since;
    }
    return 0;
}

sub serve_static {
    my ( $client, $file_path, $method, $uri, $t0, $query, $req_headers ) = @_;
    $req_headers ||= {};

    # Determine MIME type
    my $ext = '';
    $ext = lc($1) if $file_path =~ /\.(\w+)$/;
    my $content_type = $MIME{$ext} || 'application/octet-stream';

    # Read file
    open my $fh, '<:raw', $file_path or do {
        print $client "HTTP/1.0 500 Internal Server Error\r\n";
        print $client "Content-Type: text/plain\r\n";
        print $client "Connection: close\r\n";
        print $client "\r\n";
        print $client "Cannot read file\n";

        my $ms = $has_hires ? int( ( Time::HiRes::time() - $t0 ) * 1000 ) : 0;
        log_event( 'ERROR', $uri, 'request', method => $method, status => '500 Internal Server Error', ms => $ms, error => $! );
        return;
    };
    # SM1498: a validator, and the engine's Cache-Control (max-age 0 with
    # revalidation, a year only for a versioned URL), as the engine's own static
    # serve sends - the dev server must not answer a request differently from
    # the production path it stands in for.
    my @st      = stat($fh);
    my $etag    = sprintf( 'W/"%x-%x"', $st[9], $st[7] );
    my $lastmod = _dev_http_date( $st[9] );
    my $cc = _dev_static_versioned( $file_path, $uri, $query, $LAZYSITE_DIR ) ? 'public, max-age=31536000, immutable' : 'no-cache, must-revalidate';
    if ( _dev_not_modified( $etag, $st[9], $req_headers->{"if-none-match"}, $req_headers->{"if-modified-since"} ) ) {
        close $fh;
        print $client "HTTP/1.0 304 Not Modified\r\n";
        print $client "ETag: $etag\r\n";
        print $client "Last-Modified: $lastmod\r\n";
        print $client "Cache-Control: $cc\r\n";
        print $client "Connection: close\r\n";
        print $client "\r\n";
        my $ms = $has_hires ? int( ( Time::HiRes::time() - $t0 ) * 1000 ) : 0;
        log_event( 'INFO', $uri, 'request', method => $method, status => '304 Not Modified', ms => $ms, static => 1 );
        return;
    }
    local $/;
    my $body = <$fh>;
    close $fh;

    my $length = length($body);

    print $client "HTTP/1.0 200 OK\r\n";
    print $client "Content-Type: $content_type\r\n";
    print $client "ETag: $etag\r\n";
    print $client "Last-Modified: $lastmod\r\n";
    print $client "Cache-Control: $cc\r\n";
    print $client "Vary: Cookie\r\n" if $ext eq 'html' || $ext eq 'htm';
    print $client "Content-Length: $length\r\n";
    print $client "Connection: close\r\n";
    print $client "\r\n";
    print $client $body;

    my $ms = $has_hires ? int( ( Time::HiRes::time() - $t0 ) * 1000 ) : 0;
    log_event( 'INFO', $uri, 'request', method => $method, status => '200 OK', ms => $ms, static => 1 );
}

# --- SM091: auto-index (generated directory listing + breadcrumb nav) ---

sub _auto_esc {
    my ($s) = @_;
    $s = '' unless defined $s;
    $s =~ s/&/&amp;/g;
    $s =~ s/</&lt;/g;
    $s =~ s/>/&gt;/g;
    $s =~ s/"/&quot;/g;
    return $s;
}

# Friendly label for a note: its front-matter title, else the slug.
sub _auto_title {
    my ($file) = @_;
    open my $fh, '<', $file or return undef;
    my ( $n, $title ) = ( 0, undef );
    while ( my $l = <$fh> ) {
        last if $n++ > 10 || ( $n > 1 && $l =~ /^---\s*$/ );
        if ( $l =~ /^title:\s*"?(.*?)"?\s*$/ ) { $title = $1; last }
    }
    close $fh;
    return ( defined $title && length $title ) ? $title : undef;
}

# index / area / page trail, links to each ancestor directory's index.
sub breadcrumb_html {
    my ($uri) = @_;
    ( my $p = $uri ) =~ s{/+$}{};
    $p =~ s{^/+}{};
    my @parts = length $p ? split m{/}, $p : ();
    my $crumb = '<nav class="ls-crumb"><a href="/">&#127968; index</a>';
    my $acc   = '';
    for my $i ( 0 .. $#parts ) {
        $acc .= '/' . $parts[$i];
        ( my $label = $parts[$i] ) =~ s/\.md$//;
        if ( $i == $#parts ) {
            $crumb .= ' &rsaquo; <span class="here">' . _auto_esc($label) . '</span>';
        }
        else {
            $crumb .= ' &rsaquo; <a href="' . _auto_esc($acc) . '/">'
                . _auto_esc($label) . '</a>';
        }
    }
    return $crumb . '</nav>';
}

# HTML for a directory index. Reads the filesystem only; returns undef if the
# directory cannot be opened. Pure enough to unit-test.
sub render_auto_index {
    my ( $dir_fs, $uri ) = @_;
    opendir my $dh, $dir_fs or return undef;
    my ( @dirs, @notes, $has_readme );
    for my $e ( sort readdir $dh ) {
        next if $e =~ /^\./;
        next if $e eq 'lazysite' || $e eq 'manager';
        if    ( -d "$dir_fs/$e" ) { push @dirs, $e }
        elsif ( $e =~ /\.md$/ && $e ne 'index.md' ) {
            if ( $e eq 'README.md' ) { $has_readme = 1 }
            else                     { push @notes, $e }
        }
    }
    closedir $dh;

    ( my $base = $uri ) =~ s{/+$}{};    # '' at root, '/auth' otherwise
    my $name = ( $base =~ m{([^/]+)$} ) ? $1 : 'index';

    my $h = breadcrumb_html($uri);
    $h .= '<h1>' . _auto_esc($name) . "</h1>\n";
    $h .= qq{<p class="ls-note">Generated index - no <code>index.md</code> here }
        . qq{(lazysite dev server, <code>--auto-index</code>).</p>\n};
    if ($has_readme) {
        $h .= qq{<p class="ls-overview"><a href="$base/README">}
            . qq{&#128196; Overview (README)</a></p>\n};
    }
    if (@dirs) {
        $h .= "<h2>Folders</h2>\n<ul class=\"ls-list\">\n";
        $h .= qq{  <li><a href="$base/$_/">&#128193; } . _auto_esc($_) . "/</a></li>\n"
            for @dirs;
        $h .= "</ul>\n";
    }
    if (@notes) {
        $h .= "<h2>Pages</h2>\n<ul class=\"ls-list\">\n";
        for my $note (@notes) {
            ( my $slug = $note ) =~ s/\.md$//;
            my $label = _auto_title("$dir_fs/$note") // $slug;
            $h .= qq{  <li><a href="$base/$slug">} . _auto_esc($label) . '</a> '
                . '<span class="ls-fn">' . _auto_esc($note) . "</span></li>\n";
        }
        $h .= "</ul>\n";
    }
    $h .= "<p><em>empty directory</em></p>\n" unless @dirs || @notes || $has_readme;

    return _auto_page( $name, $h );
}

sub _auto_page {
    my ( $title, $inner ) = @_;
    my $t = _auto_esc($title);
    return <<"HTML";
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>$t - index</title>
<style>
  body { font-family: system-ui, sans-serif; max-width: 800px; margin: 2rem auto;
         padding: 0 1rem; color: #333; line-height: 1.5; }
  h1 { margin: 0.2rem 0 0.6rem; } h2 { margin-top: 1.4rem; color: #555; }
  a { color: #0066cc; text-decoration: none; } a:hover { text-decoration: underline; }
  .ls-crumb { font-size: 0.85rem; padding: 0.4rem 0; border-bottom: 1px solid #eee;
              margin-bottom: 1rem; color: #888; }
  .ls-crumb .here { color: #333; font-weight: 600; }
  .ls-note { color: #888; font-size: 0.85rem; }
  .ls-overview { font-size: 1.05rem; }
  .ls-list { list-style: none; padding-left: 0; }
  .ls-list li { padding: 0.2rem 0; }
  .ls-fn { color: #aaa; font-size: 0.8rem; font-family: monospace; margin-left: 0.4rem; }
  code { background: #f4f4f4; padding: 0.1rem 0.3rem; border-radius: 3px; }
</style>
</head>
<body>
$inner</body>
</html>
HTML
}

sub serve_auto_index {
    my ( $client, $dir_fs, $uri, $t0 ) = @_;
    my $html = render_auto_index( $dir_fs, $uri );
    unless ( defined $html ) {
        print $client "HTTP/1.0 500 Internal Server Error\r\n";
        print $client "Content-Type: text/plain\r\nConnection: close\r\n\r\n";
        print $client "cannot read directory\n";
        return;
    }
    my $length = do { use bytes; length($html) };
    print $client "HTTP/1.0 200 OK\r\n";
    print $client "Content-Type: text/html; charset=utf-8\r\n";
    print $client "Cache-Control: no-cache, must-revalidate\r\n";
    print $client "Content-Length: $length\r\n";
    print $client "Connection: close\r\n\r\n";
    print $client $html;
    my $ms = $has_hires ? int( ( Time::HiRes::time() - $t0 ) * 1000 ) : 0;
    log_event( 'INFO', $uri, 'auto-index', status => '200 OK', ms => $ms );
}

# --- Logging ---

my %LEVEL_COLOUR = (
    DEBUG => "\033[0;37m",
    INFO  => "\033[0;32m",
    WARN  => "\033[0;33m",
    ERROR => "\033[0;31m",
);
my $RESET = "\033[0m";

sub display_log_line {
    my ($line) = @_;
    return unless length $line;
    my $colour = '';
    if    ( $line =~ /\[DEBUG\]/ ) { $colour = $LEVEL_COLOUR{DEBUG} }
    elsif ( $line =~ /\[INFO\]/ )  { $colour = $LEVEL_COLOUR{INFO} }
    elsif ( $line =~ /\[WARN\]/ )  { $colour = $LEVEL_COLOUR{WARN} }
    elsif ( $line =~ /\[ERROR\]/ ) { $colour = $LEVEL_COLOUR{ERROR} }
    if    ( -t STDOUT && $colour ) {
        print "$colour$line$RESET\n";
    } else {
        print "$line\n";
    }
}

sub log_event {
    my ( $level, $context, $message, %extra ) = @_;
    my $min_level = $ENV{LAZYSITE_LOG_LEVEL} // 'INFO';
    my %rank      = ( DEBUG => 0, INFO => 1, WARN => 2, ERROR => 3 );
    return if ( $rank{$level} // 1 ) < ( $rank{$min_level} // 1 );
    use POSIX qw(strftime);
    my $ts     = strftime( '%Y-%m-%d %H:%M:%S', localtime );
    my $format = $ENV{LAZYSITE_LOG_FORMAT} // 'text';
    if ( $format eq 'json' ) {
        my $pairs = join ',',
            map { '"' . _json_str($_) . '":"' . _json_str( $extra{$_} ) . '"' }
            keys %extra;
        my $json = '{"ts":"' . $ts . '"'
            . ',"level":"' . _json_str($level) . '"'
            . ',"component":"' . _json_str($LOG_COMPONENT) . '"'
            . ',"context":"' . _json_str($context) . '"'
            . ',"message":"' . _json_str($message) . '"'
            . ( $pairs ? ",$pairs" : '' )
            . '}';
        print STDERR "$json\n";
    }
    else {
        my $extras = join ' ',
            map { "$_=" . $extra{$_} } keys %extra;
        my $line = "[$ts] [$level] [$LOG_COMPONENT] [$context] $message";
        $line .= " $extras" if $extras;
        print STDERR "$line\n";
    }
}

sub _json_str {
    my ($s) = @_;
    $s //= '';
    $s =~ s/\\/\\\\/g;
    $s =~ s/"/\\"/g;
    $s =~ s/\n/\\n/g;
    $s =~ s/\r/\\r/g;
    $s =~ s/\t/\\t/g;
    return $s;
}

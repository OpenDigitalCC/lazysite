#!/usr/bin/perl
# tools/lazysite-pool.pl - per-site FastCGI pool launcher (SM139, packaging
# the SM142 persistent runtime).
#
# Why this exists: systemd cannot template User= from an instance name
# (%i is a domain, not an account), so lazysite@.service starts THIS
# launcher as root with the pool's identity loaded from
# /etc/lazysite/pools/%i.conf (EnvironmentFile: DOCROOT=, USER=, and
# optionally GROUP=, WORKERS=, MAX_REQUESTS=, SOCKET=). The launcher:
#
#   1. binds the unix listen socket (/run/lazysite/<instance>.sock),
#   2. chowns/chmods it so the web server group can connect,
#   3. drops privileges to USER (no root remains in the request path),
#   4. puts the listen socket on fd 0 - the spawn-fcgi convention the
#      processor's SM142 dual-mode dispatch detects - and execs THE SITE'S
#      OWN lazysite-processor.pl, from its cgi-bin (ruling 203), or answers
#      503 when the site's engine tree is missing.
#
# Nothing here writes into the site tree (the SM139 principle); the only
# root actions are the bind and the privilege drop. Run unprivileged as
# the target USER it skips the drop, so a pool can be started by hand for
# debugging.
#
# Core-only Perl; no CPAN deps (FCGI/FCGI::ProcManager are loaded by the
# processor itself, lazily).

use strict;
use warnings;
use Cwd            qw(abs_path);
use File::Basename qw(dirname);
use File::Path     qw(make_path);
use Getopt::Long   ();
use POSIX          ();
use Socket         qw(AF_UNIX SOCK_STREAM SOMAXCONN sockaddr_un);

my %opt = ( instance => '', socket => '', rundir => '/run/lazysite', help => 0 );
Getopt::Long::GetOptions(
    'instance=s' => \$opt{instance},
    'socket=s'   => \$opt{socket},
    'run-dir=s'  => \$opt{rundir},
    'help'       => \$opt{help},
) or usage(2);
usage(0) if $opt{help};

sub usage {
    my ($rc) = @_;
    print <<'USAGE';
Usage: lazysite-pool.pl --instance NAME [--socket PATH] [--run-dir DIR]

Bind a FastCGI listen socket, drop privileges, exec the lazysite
processor with the socket on fd 0. Pool identity comes from the
environment (systemd EnvironmentFile=/etc/lazysite/pools/NAME.conf):

  DOCROOT=       site public_html (required)
  USER=          account the pool runs as (required): a name, or uid:gid
                 (numbers, for a user with no passwd entry; never 0)
  GROUP=         group that may connect to the socket (default www-data):
                 a name or a gid
  KEEP_SOCKET_GROUP=
                 1 (default) = the pool keeps GROUP as a supplementary group
                 beside its own; 0 = its own group only (the shared container)
  WORKERS=       FCGI::ProcManager prefork size (default 2)
  MAX_REQUESTS=  worker recycles after N requests (default 500)
  SOCKET=        socket path (default RUNDIR/NAME.sock)
  FRONT_DOOR=    1 = the worker routes every request (one vhost rule)
  CGIBIN=        the site's cgi-bin: the processor the pool runs and the
                 surfaces for relayed requests (default ../cgi-bin)
  RELAY_TIMEOUT= seconds a relayed surface may take (default 120)
  RELAY_MAX=     most relayed requests (forms, the manager API, MCP, DAV)
                 that run at once; one more is answered 503 with Retry-After
                 and never queued (default: WORKERS less one, at least 1, so
                 a worker is always free for pages; 0 = no cap)
  RELAY_WAIT=    seconds a request over the cap waits for a free slot before
                 the 503 (default 5; 0 = answer 503 at once)
  RELAY_NICE=    0 to 19: the nice value the work a relay runs (the manager,
                 forms, signed-in pages, MCP, DAV) is run at, so the shop's
                 cached pages outrank it (default: tools/pool-limits.defaults,
                 10; off = no change)
  CPU_QUOTA=     a percentage such as 150%: the systemd CPUQuota= of the site's
                 pool (a systemd host; the deploy writes the unit's drop-in and
                 the limit takes effect at the pool's next restart; default:
                 tools/pool-limits.defaults, 100%; off = no limit)
  MEMORY_MAX=    a size such as 768M: the systemd MemoryMax= of the site's pool,
                 with no swap (as CPU_QUOTA; default: tools/pool-limits.defaults,
                 768M; off = no limit)
USAGE
    exit( $rc // 0 );
}

# Ruling 311: the value assigned to $) at the drop - the effective gid, then the
# groups to keep: the primary group and the socket's group, once each.
sub drop_group_list {
    my ( $primary, $extra ) = @_;
    return $primary == $extra ? "$primary $primary" : "$primary $primary $extra";
}

# Is what $) now reads exactly that set? $) is the effective gid, then the
# supplementary groups; the effective gid is the primary group, and the groups are
# the primary and the socket's group and nothing else.
sub group_set_ok {
    my ( $primary, $extra, $got ) = @_;
    my ( $egid, @sup ) = split ' ', $got // '';
    return 0 unless defined $egid && $egid == $primary;
    my %want = map { $_ => 1 } ( $primary, $extra );
    my %have = map { $_ => 1 } @sup;
    return 0 unless join( ',', sort { $a <=> $b } keys %want ) eq join( ',', sort { $a <=> $b } keys %have );
    return 1;
}


sub bail {
    my ($msg) = @_;
    print {*STDERR} "lazysite-pool: $msg\n";
    exit 1;
}

bail('--instance NAME is required') unless length $opt{instance};
bail('instance name must be [A-Za-z0-9._-]')
    if $opt{instance} !~ /^[A-Za-z0-9._-]+$/;

my $docroot = $ENV{DOCROOT};
my $user    = $ENV{USER};
my $group   = length( $ENV{GROUP} // '' ) ? $ENV{GROUP} : 'www-data';
bail('DOCROOT= not set (missing/incomplete /etc/lazysite/pools/*.conf?)')
    unless length( $docroot // '' );
# SM1547 item 2: a pool looks at its docroot AFTER it has dropped to the site's uid (below),
# never before. The site's folder is the site's own (2770, its uid and group), and root, in the
# container with no DAC_OVERRIDE or DAC_READ_SEARCH, cannot search it: checked before the drop,
# every pool of the shared container exited "DOCROOT is not a directory".
bail('USER= not set (missing/incomplete /etc/lazysite/pools/*.conf?)')
    unless length( $user // '' );
bail('USER=root refused: lazysite pools never run as root (SM139)')
    if $user eq 'root';

# SM309: FRONT_DOOR is a declared boolean, so an unrecognised value is refused
# rather than guessed at - and refused HERE, beside the other configuration
# checks, before anything has been created.
#
# This was `length($ENV{FRONT_DOOR}) && $ENV{FRONT_DOOR} ne '0'` at the point of
# use, so every non-empty value except '0' enabled the mode: FRONT_DOOR=false,
# no and off all meant yes. That is the class 0.10.9 removed from the MCP
# surface, where an unrecognised value for a declared boolean is now refused
# outright instead of coerced - the fixture-E finding, where `draft` with an
# unrecognised value read as CLEAR and published protected content while
# returning ok:1. The pool conf is the one place an operator writes such a value
# BY HAND, into a file, with no validation and no feedback, so it has the
# strongest case for the same treatment.
#
# Validating at the point of USE was not enough: the launcher binds and chowns
# its socket first, so a bad value was not reported until after those side
# effects, and on a host where the socket setup itself failed it was never
# reported at all. Configuration is checked before anything is created.
#
# Defaulting silently to off would be a second version of the same defect - a
# control doing something other than what was written and saying nothing. A pool
# that refuses to start is visible; one running in a mode nobody chose is not,
# and the other half of SM309 exists because that state was undetectable from
# outside.
sub pool_bool {
    my ( $name, $raw ) = @_;
    return 0 unless defined $raw;
    my $v = lc $raw;
    $v =~ s/\A\s+|\s+\z//g;
    return 0 if $v eq '';
    return 1 if $v =~ /\A(?:1|true|yes|on)\z/;
    return 0 if $v =~ /\A(?:0|false|no|off)\z/;
    bail( "$name=$raw is not a yes/no value. Use 1, true, yes or on to switch "
            . 'it on; 0, false, no or off to switch it off. It is refused '
            . 'rather than guessed at, because guessing wrong here changes how '
            . 'every request is routed and nothing would say so.' );
}

my $front_door = pool_bool( 'FRONT_DOOR', $ENV{FRONT_DOOR} );

# KEEP_SOCKET_GROUP (default 1, ruling 311): the drop keeps the pool conf's GROUP as a
# supplementary group, beside the site's own. The shared container sets it to 0 (ruling
# 362): its sockets are all in one group (the web server's), and a pool that kept that group
# could connect to every other site's socket. The socket is chowned to GROUP either way.
my $keep_socket_group = length( $ENV{KEEP_SOCKET_GROUP} // '' ) ? pool_bool( 'KEEP_SOCKET_GROUP', $ENV{KEEP_SOCKET_GROUP} ) : 1;

# Ruling 362: a numeric identity, `uid:gid`, for a user with no passwd entry (a site in the
# shared container: its root filesystem is read-only and holds no account for it). Never
# root, by uid or by gid. Anything that is not exactly two numbers is looked for as a name.
my ( $uid, $gid, $numeric );
if ( $user =~ /\A([0-9]{1,10}):([0-9]{1,10})\z/ ) {
    ( $uid, $gid, $numeric ) = ( $1 + 0, $2 + 0, 1 );
    bail("USER=$user refused: lazysite pools never run as root (uid or gid 0)")
        if $uid == 0 || $gid == 0;
}
else {
    ( $uid, $gid ) = ( getpwnam $user )[ 2, 3 ];
    bail("USER $user does not exist") unless defined $uid;
}
my $sock_gid = $group =~ /\A[0-9]+\z/ ? $group + 0 : getgrnam($group);
$sock_gid = $gid unless defined $sock_gid;
my $drop_group = $keep_socket_group ? $sock_gid : $gid;

# --socket wins, then the pool conf's SOCKET= (documented in the unit and
# in usage above - it was advertised but never read before SM139 i4), then
# the /run/lazysite/<instance>.sock convention the vhost templates encode.
my $sock_path
    = length $opt{socket}          ? $opt{socket}
    : length( $ENV{SOCKET} // '' ) ? $ENV{SOCKET}
    :                                "$opt{rundir}/$opt{instance}.sock";

# The unit's RuntimeDirectory= creates /run/lazysite; cover the by-hand
# case too.
my $sock_dir = dirname($sock_path);
make_path($sock_dir) unless -d $sock_dir;

# --- bind the listen socket (as whoever we started as) ---
unlink $sock_path if -S $sock_path;    # stale socket from a previous run
socket( my $sock, AF_UNIX, SOCK_STREAM, 0 )
    or bail("socket: $!");
bind( $sock, sockaddr_un($sock_path) )
    or bail("bind $sock_path: $!");
listen( $sock, SOMAXCONN )
    or bail("listen $sock_path: $!");

# Web server connects via group access: USER:GROUP 0660.
if ( $> == 0 ) {
    chown $uid, $sock_gid, $sock_path
        or bail("chown $sock_path: $!");
}
chmod 0660, $sock_path
    or bail("chmod $sock_path: $!");

# --- drop privileges ---
if ( $> == 0 ) {
    # Ruling 311: the site user's primary group plus ONE supplementary group, the
    # pool conf's GROUP (www-data on Hestia, the socket's group). The stores are
    # setgid www-data, so every store file is group www-data and the pool (this
    # user + www-data) and the web server's CGI wrapper (www-data) both read and
    # write it. No initgroups: the site user's other groups are not carried over.
    # Real+effective gid first, then uid; verify the drop stuck and the group set
    # is exactly that.
    #
    # Ruling 362: the shared container's pools keep the primary group alone
    # (KEEP_SOCKET_GROUP=0): $drop_group is then the primary group again.
    $) = drop_group_list( $gid, $drop_group );
    $( = $gid;
    POSIX::setuid($uid) or bail("setuid $uid: $!");
    bail('privilege drop failed (still root after setuid)') if $> == 0 || $< == 0;
    bail("group drop failed: groups are '$)', not the primary group $gid and group $drop_group only")
        unless group_set_ok( $gid, $drop_group, "$)" );
}
else {
    my $me = getpwuid($>);
    my $ok = $numeric ? $> == $uid : defined $me && $me eq $user;
    bail( 'started as '
            . ( defined $me ? $me : "uid$>" )
            . " but USER=$user; start as root (the unit does) or as $user" )
        unless $ok;
}

# The docroot, as the user the pool runs as (SM1547 item 2). The socket made above is taken
# away when it is not there, so a pool that did not start leaves none behind.
unless ( -d $docroot ) {
    unlink $sock_path;
    bail("DOCROOT $docroot is not a directory");
}

# --- environment for the worker (SM142 knobs) ---
$ENV{DOCUMENT_ROOT}         = $docroot;
$ENV{LAZYSITE_FCGI_WORKERS} = length( $ENV{WORKERS} // '' )           ? $ENV{WORKERS} : 2;
$ENV{LAZYSITE_FCGI_MAX_REQUESTS} = length( $ENV{MAX_REQUESTS} // '' ) ? $ENV{MAX_REQUESTS} : 500;

# SM294: front-door mode. With FRONT_DOOR=1 in the pool conf the worker routes
# every request itself, so the vhost needs one rule instead of a dozen - the
# arrangement SM248, SM268 H17 and SM283 each came out of. Off by default: an
# existing pool must behave exactly as it did.
#
# Everything set here is read ONCE by the worker at startup, because FCGI.pm
# replaces %ENV on every request with that request's parameters. t/lint/43 pins
# that, and it is why these are pool settings rather than per-request ones.
# SM309: the value was validated with the rest of the configuration, above.
$ENV{LAZYSITE_FRONT_DOOR} = 1 if $front_door;

# Where the other surfaces live, for the requests the worker cannot answer as
# itself (another surface, or anything needing the auth wrapper). The
# conventional layout is cgi-bin beside the docroot, which is what every shipped
# installer produces; CGIBIN= overrides it. SM1226: in both modes, because the
# split templates send the Odoo endpoint to the pool too, and a worker with no
# warm-fork parent to hand it to runs it from here.
$ENV{LAZYSITE_CGIBIN} =
    length( $ENV{CGIBIN} // '' )
    ? $ENV{CGIBIN}
    : dirname($docroot) . '/cgi-bin';
$ENV{LAZYSITE_RELAY_TIMEOUT} = $ENV{RELAY_TIMEOUT}
    if length( $ENV{RELAY_TIMEOUT} // '' );

# SM1534 (SM1512 R1): THE LANE FOR THE HOT PATH. A relayed request (a form post, the manager
# API, MCP, DAV) holds the worker that accepted it for as long as its child runs, so a pool
# whose workers were all in relays would answer no page. The cap keeps one worker out of
# them: WORKERS less one by default (at least 1), and the request beyond it is answered 503
# with Retry-After, never queued. RELAY_MAX=0 is no cap. A value that is not a whole number
# is refused here, with the rest of the configuration, not guessed at.
{
    my $raw = $ENV{RELAY_MAX};
    if ( defined $raw && length $raw ) {
        bail("RELAY_MAX=$raw is not a whole number (0 = no cap)") unless $raw =~ /\A\s*\d+\s*\z/;
        $ENV{LAZYSITE_RELAY_MAX} = ( $raw =~ s/\s+//gr ) + 0;
    }
    else {
        my $w = $ENV{LAZYSITE_FCGI_WORKERS} + 0;
        $ENV{LAZYSITE_RELAY_MAX} = $w > 2 ? $w - 1 : 1;
    }

# Ruling 345: a request over the cap waits up to RELAY_WAIT seconds (default 5, at most 30) for a slot.
    my $wait = $ENV{RELAY_WAIT};
    if ( defined $wait && length $wait ) {
        bail("RELAY_WAIT=$wait is not a whole number of seconds (0 = no wait)") unless $wait =~ /\A\s*\d+\s*\z/;
        $wait = ( $wait =~ s/\s+//gr ) + 0;
    }
    else { $wait = 5 }
    $ENV{LAZYSITE_RELAY_WAIT} = $wait > 30 ? 30 : $wait;
}

# SM1512 R2 (n969): THE PRIORITY OF THE WORK A RELAY RUNS. RELAY_NICE=0..19 is the nice value
# the child of a relayed request (the manager, a form, a signed-in page, MCP, DAV) is run at,
# so on a loaded host the shop's cached pages, answered by the worker itself and never niced,
# outrank an operator's page. Unset is the default (ruling 365), `off` no change. It applies wherever the pool runs
# (systemd and the container). CPU_QUOTA= and MEMORY_MAX= are the unit's limits, not the
# launcher's: the deploy writes them into the instance's drop-in and systemd applies them. They
# are validated here too, so a conf with a bad value stops the pool at start naming it, never
# half-applied; and under the shared container, which has no systemd, they are said to be
# ignored. The rules are the deploys' and `lazysite check`'s (t/tools/894 holds the four to one).
{
# RULING 365: an unset or empty key is the default in tools/pool-limits.defaults (beside this
# launcher: the one place the deploys and `lazysite check` read too); `off` is no limit.
    my %def;
    if ( open my $df, '<', dirname( abs_path($0) ) . '/pool-limits.defaults' ) {
        while ( my $l = <$df> ) { $def{$1} = $2 if $l =~ /^([A-Z_]+)=(.*?)\s*\z/ }
        close $df;
    }
# n974: the launcher never refuses to start for want of this file. CPU_QUOTA and MEMORY_MAX are
# applied by systemd from the drop-in the deploys write, so only RELAY_NICE needs it here; a
# missing file or key costs the default relay priority, said once, and the pool starts.
    my @lacks = grep { !length( $def{$_} // '' ) } qw(CPU_QUOTA MEMORY_MAX RELAY_NICE);
    if (@lacks) {
        print {*STDERR} "lazysite-pool: $opt{instance}: " . dirname( abs_path($0) ) . '/pool-limits.defaults ' . ( %def ? 'lacks ' . join( ', ', @lacks ) : 'is missing' )
            . ": the default relay priority is not applied (a relay runs at the worker's own priority unless RELAY_NICE is set)\n";
    }
    my $nice_default = length( $def{RELAY_NICE} // '' ) ? $def{RELAY_NICE} : 'none';
    my $nice         = $ENV{RELAY_NICE};
    if ( defined $nice && $nice =~ /\S/ ) {
        ( my $n = $nice ) =~ s/\A\s+|\s+\z//g;
        bail("RELAY_NICE=$nice is not a whole number from 0 to 19 (or off; unset = the default $nice_default)") unless $n eq 'off' || $n =~ /\A(?:[0-9]|1[0-9])\z/;
        $ENV{LAZYSITE_RELAY_NICE} = $n + 0 unless $n eq 'off';
    }
    elsif ( length( $def{RELAY_NICE} // '' ) ) {
        bail("the default RELAY_NICE=$def{RELAY_NICE} in pool-limits.defaults is not a whole number from 0 to 19") unless $def{RELAY_NICE} =~ /\A(?:[0-9]|1[0-9])\z/;
        $ENV{LAZYSITE_RELAY_NICE} = $def{RELAY_NICE} + 0;
    }
    my $cpu = $ENV{CPU_QUOTA};
    if ( defined $cpu && $cpu =~ /\S/ ) {
        ( my $c = $cpu ) =~ s/\A\s+|\s+\z//g;
        bail( "CPU_QUOTA=$cpu is not a percentage such as 150% (or off; unset = the default " . ( $def{CPU_QUOTA} // 'none' ) . ')' ) unless $c eq 'off' || $c =~ /\A[1-9][0-9]{0,4}%\z/;
    }
    my $mem = $ENV{MEMORY_MAX};
    if ( defined $mem && $mem =~ /\S/ ) {
        ( my $m = $mem ) =~ s/\A\s+|\s+\z//g;
        bail( "MEMORY_MAX=$mem is not a size such as 768M (a whole number, then K, M, G or T; or off; unset = the default " . ( $def{MEMORY_MAX} // 'none' ) . ')' )
            unless $m eq 'off' || $m =~ /\A[1-9][0-9]{0,14}[KMGT]?\z/;
    }
    my $own_root = dirname( dirname( abs_path($0) ) );
    if ( -f "$own_root/SHARED-ENGINE" && !-l "$own_root/SHARED-ENGINE" ) {

 # Only a value someone set is said to be ignored; the defaults are not warned about here.
        for my $k (qw(CPU_QUOTA MEMORY_MAX)) {
            print {*STDERR} "lazysite-pool: $opt{instance}: $k is set but this pool runs in the container, which has no systemd to apply it: ignored\n"
                if defined $ENV{$k} && $ENV{$k} =~ /\S/ && $ENV{$k} !~ /\A\s*off\s*\z/;
        }
    }
}

# --- which engine serves this site (ruling 203) ---
#
# The pool runs THE SITE'S OWN ENGINE: the processor in its cgi-bin (the same
# directory the relays above use, and the copy the manager, auth and DAV CGIs
# run) and the lib beside its docroot, where install.pl lays it. It used to exec
# the package's processor beside this launcher, so after a package upgrade the
# site had not yet taken, the pool rendered with the new engine and every other
# surface with the old one: one site, two engine versions. Now a site moves to
# a new engine through its own `upgrade`, and only then.
#
# A site whose tree is missing or unreadable is a fault (ruling 206). The pool
# refuses it, answering 503 and logging what is missing, and never falls back
# to the package's engine: that is the skew this exists to remove. `lazysite
# check` names the same fault and its remedy. Checked after the privilege
# drop, so "readable" means readable by the account that runs it.
#
# The one exception is a shared read-only engine (SM1361, rulings 200-202): a
# container whose image is the engine and whose site holds no engine copy. The
# image marks its engine root with SHARED-ENGINE (the name
# Lazysite::Extensions::$SHARED_MARK reads); on such an engine the engine's own
# processor IS the site's, as before. It is read from this launcher's own tree,
# never from the site's, so a site cannot plant it.
my $engine_root = dirname( dirname( abs_path($0) ) );
my $shared_mark = "$engine_root/SHARED-ENGINE";
my $processor;
if ( -f $shared_mark && !-l $shared_mark ) {
    $processor = "$engine_root/lazysite-processor.pl";
    bail("processor not found at $processor") unless -f $processor;
}
else {
    $processor = "$ENV{LAZYSITE_CGIBIN}/lazysite-processor.pl";
    my $parts = "$ENV{LAZYSITE_CGIBIN}/lazysite-processor";
    my $lib   = dirname($docroot) . '/lib/Lazysite';
    my @missing;
    push @missing, $processor unless -f $processor && -r _;
    push @missing, "$parts/"  unless -d $parts     && -r _ && -x _;
    push @missing, "$lib/"    unless -d $lib       && -r _ && -x _;
    refuse_site(@missing) if @missing;
}

# --- fd 0 = listen socket (spawn-fcgi convention), exec the processor ---
#
# SM1518: the workers create files under 007, so a store file one makes with a bare
# open is 0660 or narrower, never 0644. The unit says UMask=0007 too; this covers a
# pool started any other way (the container entrypoint, a hand start). The socket's
# mode was set above, explicitly, and the engine's own writers that must be readable
# by the web server (the page cache) set their own umask around the write.
umask 007;
open STDIN, '<&', $sock
    or bail("dup listen socket to fd 0: $!");
exec( $^X, $processor ) or bail("exec $processor: $!");

# The site's engine tree is missing or unreadable: answer every request 503 and
# say why in the log, once, at start. The visitor is told only that the site is
# unavailable; the paths are the sysop's. FCGI.pm is what the worker itself
# needs, so a host that has none cannot run a pool either way.
sub refuse_site {
    my (@missing) = @_;
    print {*STDERR} "lazysite-pool: $opt{instance}: the site's own engine is missing or "
        . 'unreadable (' . join( ', ', @missing ) . '). Refusing every request with 503; '
        . "the package's engine is never used for a site (ruling 203). Repair: lazysite "
        . "reinstall --docroot $docroot (or upgrade, if the site is behind), then "
        . "systemctl restart lazysite\@$opt{instance}. lazysite check names this too.\n";
    open STDIN, '<&', $sock
        or bail("dup listen socket to fd 0: $!");
    my $req = eval { require FCGI; FCGI::Request() }
        or bail('FCGI.pm is not installed, so the pool cannot answer at all');
    while ( $req->Accept() >= 0 ) {
        print "Status: 503 Service Unavailable\r\n"
            . "Content-Type: text/plain; charset=utf-8\r\n"
            . "Retry-After: 300\r\n\r\n"
            . "This site is unavailable while its installation is repaired.\n";
    }
    exit 0;
}

__END__

=head1 NAME

lazysite-pool.pl - per-site FastCGI pool launcher for lazysite

=head1 SYNOPSIS

  lazysite-pool.pl --instance example.com [--socket PATH] [--run-dir DIR]

=head1 DESCRIPTION

Started (normally by the C<lazysite@.service> systemd template unit, as
root) with the pool's identity in the environment, it binds the unix
listen socket, makes it connectable by the web server group, drops
privileges to the site user and execs the site's own
C<lazysite-processor.pl> (from C<CGIBIN>, with the lib beside the
docroot) with the socket on fd 0 - the spawn-fcgi convention the
processor's SM142 dual-mode dispatch detects. The processor then services
requests from a persistent accept loop (one pool per site, the PHP-FPM
model). The package's processor is never run for a site: a site whose
engine tree is missing or unreadable is answered 503 and logged until it
is repaired.

systemd cannot set C<User=> from a template instance name, which is why
the drop happens here rather than in the unit; see the comments in
C<lazysite@.service> and F<README.Debian> in the C<lazysite-common>
package.

=head1 ENVIRONMENT

C<DOCROOT> (required), C<USER> (required, never C<root>: a name, or
C<uid:gid> for a user with no passwd entry), C<GROUP>
(socket group, default C<www-data>), C<KEEP_SOCKET_GROUP> (default 1; 0 keeps
the pool's own group only), C<WORKERS> (default 2),
C<MAX_REQUESTS> (default 500), C<SOCKET> (socket path, default
RUNDIR/NAME.sock; C<--socket> wins over it), C<RELAY_NICE> (0 to 19, the
nice value of a relayed request's work; unset is the default in
F<pool-limits.defaults> beside this launcher, C<off> is no change), and
C<CPU_QUOTA> and C<MEMORY_MAX> (the unit's C<CPUQuota=> and C<MemoryMax=>,
which the Hestia deploys write into the instance's drop-in; checked here and
ignored under the container), all normally from
F</etc/lazysite/pools/E<lt>instanceE<gt>.conf> via the unit's
C<EnvironmentFile=>.

=head1 SEE ALSO

lazysite(1), and C<docs/architecture/performance.md> for the SM142
FastCGI design and measurements.

=cut

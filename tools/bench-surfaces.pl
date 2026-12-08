#!/usr/bin/perl
# tools/bench-surfaces.pl - where each surface's time goes, per phase.
#
# SM1144 (SM1082 track T0). The sites agent measured an Odoo read at about 550 ms
# and a persistent-runtime plan hangs on that figure; the plan wants before-figures
# for every surface and a regression gate, taken without adding load to a shared
# host. This sends N requests, one at a time, to each surface the engine answers,
# reads the Server-Timing header each one carries (lib/Lazysite/Timing.pm), and
# reports the median and the 90th percentile of every phase - config, identity,
# load, render, call, write - and of the whole request.
#
# RUN IT THROUGH tools/bench-surfaces.sh, which pins it to one CPU at the lowest
# priority and is the only thing that sets BENCH_SURFACES_CONSTRAINED. Run bare it
# refuses: a benchmark that competes with the host's other work measures the host.
# It is sequential by construction (one blocking request at a time, no fork loop,
# no parallelism) and the pool it may start (--with-pool) has ONE worker.
#
#   tools/bench-surfaces.sh                    # N=3 against a throwaway site, CGI path
#   tools/bench-surfaces.sh --n 20             # a figure to quote
#   tools/bench-surfaces.sh --surface page,odoo
#   tools/bench-surfaces.sh --with-pool --cold-workers
#                                              # the pool recycles after ONE request, so every pooled
#                                              # request is a fresh worker's first: the cost of a worker
#                                              # start and respawn (SM1169, SM1082 C1), not of a warm one
#   tools/bench-surfaces.sh --with-pool        # and through a one-worker pool of its own
#   tools/bench-surfaces.sh --surface odoo-oomd --with-pool --with-warm-fork
#                                              # SM1226: and the Odoo endpoint's warm-fork parent,
#                                              # straight to its socket (`fork`) and through the pool
#   tools/bench-surfaces.sh --docroot D --socket S   # an existing pooled site: the
#                                                    # surfaces that need no login
#   tools/bench-surfaces.sh --json             # machine-readable
#   tools/bench-surfaces.sh --counters [--check | --baseline [--accept-regression]]
#                                              # SM1496: the counters (processes started, failed stats, modules
#                                              # loaded, CPU) per surface; --check is the gate, see the counters block
#   tools/bench-surfaces.sh --odoo-margin --margin-docroot D --margin-binding ID [--margin-query q=v] [--margin-ms 20]
#                                              # SM1180, advisory: the endpoint against a direct oomd call; WARN above the margin
#
# A throwaway site is built under a temporary directory and removed at the end:
# server_timing is on in it, an operator, a connector and a WebDAV account exist
# in it, and nothing outside it is written. With --docroot the site is read only
# as a client would: it needs `server_timing: on` in its lazysite.conf (or the
# header is not sent to an anonymous request and there is nothing to read), and
# only the surfaces an anonymous request reaches are measured.
use strict;
use warnings;
use Time::HiRes  qw(time sleep);
use File::Temp   qw(tempdir);
use File::Path   qw(make_path);
use File::Copy   ();
use JSON::PP     qw(encode_json decode_json);
use IPC::Open3   ();
use Symbol       ();
use Socket       qw(AF_UNIX SOCK_STREAM sockaddr_un);
use Digest::SHA  qw(hmac_sha256_hex);
use MIME::Base64 ();
use Getopt::Long ();
use POSIX        ();
use FindBin;

( my $ROOT = $FindBin::Bin ) =~ s{/tools\z}{};
BEGIN {
    # Locate the Lazysite module tree relative to this script (run-in-place,
    # tar and Hestia installs), falling back to the system @INC (package
    # installs). No configuration needed.
    require Cwd;
    require File::Basename;
    my $bin = File::Basename::dirname( Cwd::abs_path(__FILE__) );
    for my $cand ( "$bin/lib", "$bin/../lib", "$bin/../../lib" ) {
        if ( -d "$cand/Lazysite" ) { unshift @INC, $cand; last }
    }
}
use lib "$FindBin::Bin/lib";
use BenchHost qw(baseline_for_check baseline_for_capture);   # SM1545: a baseline per host
my $COUNTERS_CAPTURE = 'tools/bench-surfaces.sh --counters --baseline';
use Lazysite::Paths      ();
use Lazysite::Extensions ();

my %opt = ( n => 3, surface => '', json => 0, docroot => '', socket => '', with_pool => 0, cold_workers => 0, with_warm_fork => 0,
    odoo_margin => 0, margin_ms => 20, margin_docroot => '', margin_binding => '', margin_query => '',
    counters => 0, check => 0, baseline => 0, accept_regression => 0, counters_file => '' );
my @ORIG_ARGV = @ARGV;    # SM1508: the clone is run with the same arguments
Getopt::Long::GetOptions(
    'n=i'               => \$opt{n},
    'surface=s'         => \$opt{surface},
    'json'              => \$opt{json},
    'docroot=s'         => \$opt{docroot},
    'socket=s'          => \$opt{socket},
    'with-pool'         => \$opt{with_pool},
    'cold-workers'      => \$opt{cold_workers},
    'with-warm-fork'    => \$opt{with_warm_fork},
    'odoo-margin'       => \$opt{odoo_margin},
    'margin-ms=f'       => \$opt{margin_ms},
    'margin-docroot=s'  => \$opt{margin_docroot},
    'margin-binding=s'  => \$opt{margin_binding},
    'margin-query=s'    => \$opt{margin_query},
    'counters'          => \$opt{counters},
    'check'             => \$opt{check},
    'baseline'          => \$opt{baseline},
    'accept-regression' => \$opt{accept_regression},
    'counters-file=s'   => \$opt{counters_file},
    'help' => sub { print "see the header of tools/bench-surfaces.pl\n"; exit 0 },
) or exit 2;

die "bench-surfaces: run this through tools/bench-surfaces.sh, which pins it to one CPU at the "
    . "lowest priority. Run bare it would compete with the host's other work.\n"
    unless $ENV{BENCH_SURFACES_CONSTRAINED};
die "bench-surfaces: --n must be 1 or more\n" unless $opt{n} >= 1;
die "bench-surfaces: --cold-workers sets the pool --with-pool starts, so it needs --with-pool\n"
    if $opt{cold_workers} && !$opt{with_pool};
die "bench-surfaces: --socket needs --docroot (the site it belongs to)\n"
    if length $opt{socket} && !length $opt{docroot};
die "bench-surfaces: --check and --baseline belong to --counters\n"
    if ( $opt{check} || $opt{baseline} ) && !$opt{counters};
die "bench-surfaces: --check and --baseline are two different runs; give one\n" if $opt{check} && $opt{baseline};
die "bench-surfaces: --counters builds its own site, so it cannot be combined with --docroot\n"
    if $opt{counters} && length $opt{docroot};

# --- where the counters are taken (SM1508) ------------------------------------------
# The processor looks for Lazysite/Timing.pm in $bin/lib, $bin/../lib, $bin/../../lib and
# DOCUMENT_ROOT/../lib, and every candidate is stat'ed, so the number of FAILED stats depends on
# whether a lib sits one or two levels above the tree. A baseline taken in a worktree nested in
# another checkout counted one failed stat fewer than the gate does in its stage. So the counters
# are taken where the gate takes them: in a clone of the tree's commit in a fresh directory outside
# any checkout, and a place that would count differently is refused, naming the path.
#   --baseline          always measures a clone of HEAD (a baseline is a property of a commit)
#   --check             measures in place when the place is clean (the gate's stage is), else a clone
# BENCH_COUNTERS_CLONE_DIR is the directory the clone is made in (default /var/tmp).
sub place_problem { # why a tree at $tree would count differently from the gate's stage, or ''
    my ($tree) = @_;
    ( my $up  = $tree ) =~ s{/[^/]*\z}{};
    ( my $up2 = $up )   =~ s{/[^/]*\z}{};
    for my $dir ( $up, $up2 ) {
        my $lib = ( length $dir ? $dir : '' ) . '/lib';
        return "$lib/Lazysite/Timing.pm exists, so the processor's lib search succeeds there" if -f "$lib/Lazysite/Timing.pm";
    }
    my $top = -d $up ? `git -C \Q$up\E rev-parse --show-toplevel 2>/dev/null` : '';
    chomp $top;
    return "the tree sits inside another git work tree ($top)" if length $top && $? == 0;
    return '';
}

if ( $opt{counters} && !defined $ENV{BENCH_COUNTERS_STUB} ) {
    my $real = Cwd::realpath($ROOT);
    if ( !defined $ENV{BENCH_COUNTERS_CLONE_OF} ) {
        my $in_git = -e "$real/.git";
        die "bench-surfaces: --baseline measures a clone of the tree's commit, and $real is not a git checkout\n"
            if $opt{baseline} && !$in_git;
        if ( $in_git && ( $opt{baseline} || place_problem($real) ) ) {
            die "bench-surfaces: git is not installed on this host, so a clone of the tree cannot be taken\n"
                unless grep { -x "$_/git" } split /:/, $ENV{PATH} // q();
            my $base = Cwd::realpath( $ENV{BENCH_COUNTERS_CLONE_DIR} // '/var/tmp' ) // '';
            die "bench-surfaces: " . ( $ENV{BENCH_COUNTERS_CLONE_DIR} // '/var/tmp' ) . " is not a directory to clone into\n" unless -d $base;
            my $dir  = tempdir( 'bench-counters-XXXXXX', DIR => $base, CLEANUP => 1 );
            my $tree = "$dir/tree";
            if ( my $why = place_problem($tree) ) {
                die "bench-surfaces: refusing to take the counters in $tree: $why.\n"
                    . "bench-surfaces: a counter taken there would differ from the gate's. Set BENCH_COUNTERS_CLONE_DIR to a directory outside any checkout (default /var/tmp).\n";
            }
            print "bench-counters: measuring a clone of the tree's commit at $tree, as the gate stages it\n";
            my $dirty = `git -C \Q$real\E status --porcelain --untracked-files=no 2>/dev/null`;
            print "bench-counters: NOTE uncommitted changes in $real are not in the clone and are not measured\n" if length $dirty;
            system( 'git', 'clone', '--quiet', $real, $tree ) == 0 or die "bench-surfaces: cannot clone $real into $tree\n";
            local $ENV{BENCH_COUNTERS_CLONE_OF} = $real;
            my @pass = @ORIG_ARGV;
# SM1545: the clone's own dist/config is not the repository's: say which file is this host's.
            if ( !length $opt{counters_file} ) {
                my $def = "$real/dist/config/bench-counters-baseline.json";
                my $file;
                if ( $opt{baseline} ) { $file = baseline_for_capture($def) }
                else {
                    my $refusal;
                    ( $file, $refusal ) = baseline_for_check( $def, '', $COUNTERS_CAPTURE );
                    if ( !defined $file ) { print {*STDERR} $refusal; exit 1 }
                }
                push @pass, '--counters-file', $file;
            }
            my $rc = system( $^X, "$tree/tools/bench-surfaces.pl", @pass ) >> 8;
            exit $rc;
        }
    }
    if ( my $why = place_problem($real) ) {
        die "bench-surfaces: refusing to take the counters in $real: $why.\n"
            . "bench-surfaces: a counter taken here would differ from the gate's. From a git checkout, run it from a clean clone: "
            . "git clone $real /var/tmp/bench-clone; /var/tmp/bench-clone/tools/bench-surfaces.sh --counters --baseline --counters-file "
            . baseline_for_capture("$real/dist/config/bench-counters-baseline.json") . "\n";
    }
}

# --- the surfaces ------------------------------------------------------------
# name => the request that reaches it. `wrapped` runs the auth wrapper first, as
# the web server's rewrite does. `needs` names what the surface needs of the site
# (a login, SQLite), so a site that cannot give it is skipped and the skip said.
my @ALL = qw(page page-signed-in manager mcp data odoo odoo-direct dav odoo-oomd);

# SM1164 D5 / SM1226: measured only when named (--surface odoo-oomd), because it
# starts a daemon. An Odoo endpoint call END TO END: a public read binding
# (core.read of res.partner), answered by the REAL oomd from the repository's
# vendored OOM (t/vendor/oom, SM1081: never the host's) against OOM's own fake
# Odoo (Odoo::Test::CliFake: no network, never a real Odoo). The report splits
# each request into what starting a program costs (load + other), what the
# endpoint itself does (config, identity, render) and what oomd took (call).
my %NAMED_ONLY = ( 'odoo-oomd' => 1 );

# --- the site -----------------------------------------------------------------
my $tmp;
my ( $docroot, $LZ, %acct );
my $own_site = !length $opt{docroot};

sub users_api {
    my ($p) = @_;
    my $err = Symbol::gensym();
    my $pid = IPC::Open3::open3( my $in, my $out, $err, $^X, "$ROOT/tools/lazysite-users.pl", '--api', '--docroot', $docroot );
    print {$in} encode_json($p);
    close $in;
    my $o = do { local $/; <$out> } // '';
    { local $/; my $e = <$err>; }
    waitpid $pid, 0;
    return eval { decode_json($o) } // {};
}

sub users_cli {
    my (@a) = @_;
    my $err = Symbol::gensym();
    my $pid = IPC::Open3::open3( my $in, my $out, $err, $^X, "$ROOT/tools/lazysite-users.pl", '--docroot', $docroot, @a );
    close $in;
    my $o = do { local $/; <$out> };
    { local $/; my $e = <$err>; }
    waitpid $pid, 0;
    return $? >> 8;
}

sub put {
    my ( $path, $text ) = @_;
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $text;
    close $fh;
}

sub build_site {
    $tmp     = tempdir( CLEANUP => 1 );
    $docroot = "$tmp/site/public_html";
    my $ext = Lazysite::Extensions::extensions_dir("$tmp/site");
    make_path( $docroot, $ext );
    $LZ = Lazysite::Paths::lazysite_dir($docroot);    # asked, never built (t/lint/37)
    make_path( "$LZ/auth", "$LZ/cache", "$LZ/layouts/bench" );
# The extensions the registry looks for beside the docroot (copies: SM152 refuses a symlink).
    my $shipped = Lazysite::Extensions::extensions_dir($ROOT);
    opendir my $pd, $shipped or die "$shipped: $!";
    for my $f ( grep { /\A[A-Za-z0-9_.-]+\.pl\z/ } readdir $pd ) {
        File::Copy::copy( "$shipped/$f", "$ext/$f" );
    }
    closedir $pd;

    my $sqlite = eval { require DBI; require DBD::SQLite; require YAML::PP; 1 } ? 1 : 0;
    put( "$LZ/lazysite.conf",
        "site_name: Bench\nsite_url: http://localhost\nlayout: bench\nserver_timing: on\n"
            . "manager: enabled\ncontrol_api_enabled: true\nmcp_enabled: true\nwebdav_enabled: true\n"
            . "extensions:\n  - extensions/odoo.pl\n" . ( $sqlite ? "  - extensions/data.pl\n" : '' ) );
    put( "$LZ/layouts/bench/layout.tt",
        '<!DOCTYPE html><html><head><title>[% page_title %]</title></head><body>[% content %]</body></html>' );
    put( "$docroot/index.md",
        "---\ntitle: Home\n---\n\n# Hello\n\nA page with **markdown**, a [link](/about), and a list:\n\n- one\n- two\n- three\n" );
    put( "$docroot/404.md", "---\ntitle: Not Found\n---\nNot found.\n" );
# SM1496: the manager's own page and layout, as an install lays them (the manager-page counters)
    make_path( "$docroot/manager", "$LZ/manager" );
    File::Copy::copy( "$ROOT/starter/manager/index.md", "$docroot/manager/index.md" );
    File::Copy::copy( "$ROOT/starter/lazysite/manager/layout.tt", "$LZ/manager/layout.tt" );

# n936: the install state an install writes (install.pl write_state: schema_version, version,
# installed_at, files). A real site has one, so the processor's _asset_version reads the version
# from it and never takes SM1533's dev-hash branch (a checkout run in place); without it this
# bench measured that branch, which no install runs. The version is the tree's own, as the
# installer takes it from the manifest (tools/build-manifest.pl: the VERSION file).
    {
        open my $vf, '<', "$ROOT/VERSION" or die "$ROOT/VERSION: $!";
        chomp( my $ver = <$vf> // '' );
        close $vf;
        $ver =~ s/^\s+|\s+$//g;
        die "bench-surfaces: $ROOT/VERSION is empty\n" unless length $ver;
        put( "$LZ/.install-state.json",
            JSON::PP->new->utf8(1)->pretty(1)->indent_length(2)->canonical(1)->encode( {
                    schema_version => '1',
                    version        => $ver,
                    installed_at   => POSIX::strftime( '%Y-%m-%dT%H:%M:%SZ', gmtime ),
                    files          => {},
            } ) );
    }

    # The secret before anything is signed or verified (an absent one signs nothing).
    put( "$LZ/auth/.secret", 'b' x 64 );
    chmod 0600, "$LZ/auth/.secret";
    $acct{secret} = 'b' x 64;

    # An operator (setup-sysop grants the manager's capabilities), a connector
    # with the mcp capability and nothing else, and a WebDAV publisher.
    users_cli( 'setup-sysop', '--user',  'bench', 'bench-pw-0123456789' );
    users_cli( 'add',         'agent',   'agent-pw-0123456789' );
    users_cli( 'group-add',   'agent',   'g-agent' );
    users_cli( 'group-set',   'g-agent', 'mcp', 'on' );
    $acct{token} = users_api( { action => 'token', username => 'agent' } )->{token} // '';
    users_cli( 'add',       'davuser', 'dav-pw-0123456789' );
    users_cli( 'group-add', 'davuser', 'g-dav' );
    users_cli( 'group-set', 'g-dav',   $_, 'on' ) for qw(webdav manage_content);
    $acct{dav} = 'Basic ' . MIME::Base64::encode_base64( 'davuser:dav-pw-0123456789', '' );

    my $payload = 'bench:' . int( time() ) . ':';
    $acct{cookie} = 'lazysite_auth=' . $payload . ':' . hmac_sha256_hex( $payload, $acct{secret} );

    if ($sqlite) {
        make_path("$LZ/db/tables");
        put( "$LZ/db/tables/notes.yaml",
            "public: true\nkey: code\nfields:\n  code:\n    type: text\n    required: true\n" );
        unshift @INC, "$ROOT/lib";
        require Lazysite::Data::Tables;
        Lazysite::Data::Tables::apply_schema( $docroot, 'notes' );
    }
    $acct{sqlite} = $sqlite;
    return;
}

# --- the Odoo endpoint through oomd (SM1164 D5) ---------------------------------------
# The vendored OOM, its fake Odoo, a connection, a key, one public read binding and
# oomd started by the extension's own service (Lazysite::Daemon::Service::Oomd), as
# t/lib/OdooDaemonTest.pm arranges it for the suite. Returns undef, or why not.
my ( $oomd_pid, %OOMD_ENV );

sub oomd_ready {
    my $vendor = "$ROOT/t/vendor/oom";
    return 'the vendored OOM (t/vendor/oom/bin/oomd) is not in this tree' unless -f "$vendor/bin/oomd";
    make_path("$tmp/xdg");
    chmod 0700, "$tmp/xdg";
    %OOMD_ENV = (
        PERL5LIB => join( ':', "$vendor/lib", "$vendor/t/lib", "$ROOT/lib" ),
        OOM_OPS_TEST_TRANSPORT => 'Odoo::Test::CliFake',
        OOM_OPS_TEST_STATE     => "$tmp/oom-state.json",
        ODOO_OOM_PACK_DIRS     => "$vendor/no-packs-here",    # SM1185: no host packs
        ODOO_OOM_SHARE         => '',                         # SM1216: no host data
        XDG_RUNTIME_DIR        => "$tmp/xdg",
        XDG_STATE_HOME         => "$tmp/xdg",
        XDG_CACHE_HOME         => "$tmp/cache",
    );
    @ENV{ keys %OOMD_ENV } = values %OOMD_ENV;
    unshift @INC, "$vendor/lib", "$vendor/t/lib";
    put( "$LZ/odoo.conf",
        join '', map { "$_\n" } 'odoo_url: https://odoo.example', 'odoo_db: local16', 'odoo_login: tester',
        'odoo_daemon: required', 'odoo_daemon_workers: 1' );
    no warnings 'once';
    Lazysite::Extensions::require_payload('Lazysite::Odoo::Secret');
    local $Lazysite::Odoo::Secret::DOCROOT = $docroot;
    my ( $ok, $why ) = Lazysite::Odoo::Secret::set_key( 'connection', 'k3y-for-the-bench' );
    return "the connection key was not set: $why" unless $ok;
    require Lazysite::Handlers;
    local $Lazysite::Handlers::DOCROOT = $docroot;
    my $r = Lazysite::Handlers::action_handler_save(
        { type => 'odoo', name => 'partners', id => 'partners', operation => 'core.read', modes => 'public',
            fixed => 'model=res.partner,fields=name' },
        unconstrained => 1 );
    return "the binding was not saved: $r->{error}" unless $r->{ok};

    Lazysite::Extensions::require_payload('Lazysite::Daemon::Service::Oomd');
    $Lazysite::Daemon::Service::Oomd::COMMAND = [ $^X, "$vendor/bin/oomd" ];
    my $pid = fork() // return "fork: $!";
    if ( !$pid ) {
        require POSIX;
        open STDOUT, '>', '/dev/null' or POSIX::_exit(127);
        open STDERR, '>', '/dev/null' or POSIX::_exit(127);
        my $rc = eval { Lazysite::Daemon::Service::Oomd::run( docroot => $docroot ) };
        require POSIX;
        POSIX::_exit( defined $rc ? $rc : 1 );
    }
    $oomd_pid = $pid;
    Lazysite::Extensions::require_payload('Lazysite::Odoo::Daemon');
    my ($sock) = Lazysite::Odoo::Daemon::socket_for($docroot);
    for ( 1 .. 300 ) {
        my $h = eval { require Odoo::Ops::Daemon::Path; Odoo::Ops::Daemon::Path->health( socket => $sock, timeout => 2 ) };
        return undef if ref $h eq 'HASH';
        sleep 0.1;
    }
    return 'oomd did not answer its health verb';
}

sub stop_oomd {
    return unless $oomd_pid;
    kill 'TERM', $oomd_pid;
    for ( 1 .. 400 ) { last if waitpid( $oomd_pid, 1 ) == $oomd_pid; sleep 0.1 } # 1 = WNOHANG
    kill 'KILL', $oomd_pid if kill 0, $oomd_pid;
    $oomd_pid = undef;
    return;
}

# --- the oomd margin check (SM1180) ---------------------------------------------------
# ADVISORY, never in the suite. The inbox (2026-10-19) asked that lazysite add at most
# ~10-20 ms to what oomd takes: "a timing check for the endpoint against oomd for one
# fixed operation, failing above a set margin". For one public read binding on an
# existing site whose oomd is running, this times the endpoint (one CGI request of
# lazysite-odoo.pl) against a direct oomd client call (a fresh perl that loads the
# light client and asks, as the lab's 61 ms), and prints a WARN line - exit 0 - when the
# endpoint adds more than the margin. BENCH_MARGIN_STUB="endpoint_ms,direct_ms" replaces
# the two measurements, so a test can drive the verdict without timing anything.
sub margin_check {
    my ( $e, $d );
    if ( defined $ENV{BENCH_MARGIN_STUB} ) {
        ( $e, $d ) = split /,/, $ENV{BENCH_MARGIN_STUB};
    }
    else {
        die "bench-surfaces: --odoo-margin needs --margin-docroot (a site with a running oomd) and "
            . "--margin-binding (a public read binding on it)\n"
            unless length $opt{margin_docroot} && length $opt{margin_binding};
        $docroot = $opt{margin_docroot};
        Lazysite::Extensions::require_payload('Lazysite::Odoo');
        Lazysite::Extensions::require_payload('Lazysite::Odoo::Daemon');
        no warnings 'once';
        $Lazysite::Odoo::DOCROOT = $docroot;
        my ( $b, $why ) = Lazysite::Odoo::find_binding( $opt{margin_binding} );
        die "bench-surfaces: $why\n" unless $b;
        my %q = map { split /=/, $_, 2 } grep { length } split /&/, $opt{margin_query};
        my %params = %{ $b->{fixed} };
        $params{ $b->{params}{$_} } = $q{$_} for grep { exists $b->{params}{$_} } keys %q;
        my ($sock) = Lazysite::Odoo::Daemon::socket_for($docroot);
        my %e      = base_env();
        my $s      = { script => 'lazysite-odoo.pl', pass_env => 1, anon => 1,
            env => { %e, QUERY_STRING => "binding=$opt{margin_binding}&$opt{margin_query}",
                REQUEST_URI => '/cgi-bin/lazysite-odoo.pl' } };
        my $code = 'use strict; use warnings; require Odoo::Ops::Client::Daemon; require JSON::PP; '
            . 'my ($sock,$op,$p)=@ARGV; Odoo::Ops::Client::Daemon->new(socket=>$sock,fallback=>0)'
            . '->run($op,JSON::PP::decode_json($p),credential=>{label=>"conn"},actor=>"bench"); 1';
        my $direct = sub {
            my $t0 = time();
            system( $^X, '-e', $code, $sock, $b->{operation}, JSON::PP::encode_json( \%params ) ) == 0
                or die "bench-surfaces: the direct oomd call failed (is oomd running at $sock?)\n";
            return ( time() - $t0 ) * 1000;
        };
        run_cgi($s);
        $direct->();    # warm
        my ( @ev, @dv );
        for ( 1 .. $opt{n} ) {
            my $r = run_cgi($s);
            die "bench-surfaces: the endpoint did not answer 200 for the binding (status $r->{status})\n"
                unless $r->{status} == 200;
            push @ev, $r->{total};
            push @dv, $direct->();
        }
        ( $e, $d ) = ( median(@ev), median(@dv) );
    }
    my $add = $e - $d;
    printf "bench-margin: endpoint %.1f ms, direct oomd client %.1f ms, the endpoint adds %.1f ms (margin %g ms)\n",
        $e, $d, $add, $opt{margin_ms};
    printf "bench-margin: WARN the endpoint adds %.1f ms to what oomd takes, more than the %g ms margin\n",
        $add, $opt{margin_ms}
        if $add > $opt{margin_ms};
    return;
}

my %COUNTER_MARGIN = ( execs => 0, modules => 0, failed_stats => 0, cpu_pct => 40, cpu_floor_ms => 5 );
my @COUNTERS      = qw(execs failed_stats modules cpu_ms);
my @STRACED       = qw(execs failed_stats modules);
my $STRACE_EVENTS = 'execve,stat,lstat,newfstatat,statx,openat,open';

# The cases: name => [ surface spec name, path, expected status ]. Each is a request the
# engine answers, so a refusal or an error page (a 503 from a pool that did not start, a 403
# from a login that failed) is an error of the run, never a small counter.
my @COUNTER_CASES = (
    [ 'page',           'cgi',  200, 'anonymous page, CGI' ],
    [ 'page',           'pool', 200, 'anonymous page, pool worker' ],
    [ 'page-signed-in', 'cgi',  200, 'signed-in page, CGI' ],
    [ 'manager-page',   'cgi',  200, 'manager page, CGI' ],
    [ 'manager',        'cgi',  200, 'manager API whoami, cookie' ],
    [ 'control-api',    'cgi',  200, 'control API call, token' ],
    [ 'odoo',           'cgi',  200, 'Odoo endpoint csrf' ],
);

# The counters of a stub, for the tests that drive the verdict without measuring anything: the path of a JSON
# file {"got": {surface/path: {counter: n}}, "skip": {counter: reason}}. Taken before the site is built.
if ( $opt{counters} && defined $ENV{BENCH_COUNTERS_STUB} ) { exit counters_run() }

if ( $opt{odoo_margin} ) { margin_check(); exit 0 }

if ($own_site) { build_site() }
else {
    $docroot = $opt{docroot};
    die "bench-surfaces: $docroot is not a directory\n" unless -d $docroot;
    $LZ = Lazysite::Paths::lazysite_dir($docroot);
    my $conf = do { open my $fh, '<', "$LZ/lazysite.conf" or die "$LZ/lazysite.conf: $!\n"; local $/; <$fh> };
    die "bench-surfaces: $LZ/lazysite.conf does not say `server_timing: on`, so an anonymous request "
        . "is sent no Server-Timing header and there is nothing to read. Turn it on for the measurement and off after.\n"
        unless $conf =~ /^server_timing\h*:\h*(?:on|true|yes|1|enabled)\h*$/mi;
}

# --- requests ----------------------------------------------------------------
sub base_env {
    return (
        DOCUMENT_ROOT  => $docroot,
        REQUEST_METHOD => 'GET',
        QUERY_STRING   => '',
        REMOTE_ADDR    => '127.0.0.1',
        HTTP_HOST      => 'localhost',
    );
}

# name => { script, env, stdin, wrapped, uri, anon }
sub spec_for {
    my ($name) = @_;
    my %e      = base_env();
    my %s      = (
        'page' => { script => 'lazysite-processor.pl', anon => 1, uri => '/',
            env => { %e, REDIRECT_URL => '/', REQUEST_URI => '/' } },
        'page-signed-in' => { script => 'lazysite-processor.pl', wrapped => 1, uri => '/',
            env => { %e, REDIRECT_URL => '/', REQUEST_URI => '/', HTTP_COOKIE => $acct{cookie} } },
        'manager' => { script => 'lazysite-manager-api.pl', wrapped => 1, uri => '/cgi-bin/lazysite-manager-api.pl?action=whoami',
            env => { %e, QUERY_STRING => 'action=whoami', REQUEST_URI => '/cgi-bin/lazysite-manager-api.pl?action=whoami',
                HTTP_COOKIE => $acct{cookie} } },
        'mcp' => { script => 'lazysite-mcp.pl', uri => '/cgi-bin/lazysite-mcp.pl',
            env => { %e, REQUEST_METHOD => 'POST', REQUEST_URI => '/cgi-bin/lazysite-mcp.pl',
                HTTP_AUTHORIZATION => "Bearer agent:$acct{token}" },
            stdin => encode_json( { jsonrpc => '2.0', id => 1, method => 'tools/call',
                    params => { name => 'whoami', arguments => {} } } ) },
        'data' => { script => 'lazysite-data.pl', uri => '/cgi-bin/lazysite-data.pl?table=notes',
            env => { %e, QUERY_STRING => 'table=notes', REQUEST_URI => '/cgi-bin/lazysite-data.pl?table=notes',
                HTTP_COOKIE => $acct{cookie} }, needs => 'sqlite' },
        'odoo' => { script => 'lazysite-odoo.pl', wrapped => 1, anon => 1, uri => '/cgi-bin/lazysite-odoo.pl?csrf=1',
            env => { %e, QUERY_STRING => 'csrf=1', REQUEST_URI => '/cgi-bin/lazysite-odoo.pl?csrf=1' } },
        'odoo-direct' => { script => 'lazysite-odoo.pl', anon => 1, uri => '/cgi-bin/lazysite-odoo.pl?csrf=1',
            env => { %e, QUERY_STRING => 'csrf=1', REQUEST_URI => '/cgi-bin/lazysite-odoo.pl?csrf=1' } },
# SM1496: the two surfaces the counters add. The manager's own page (the wrapper, then the
# processor rendering /manager/), and a control-API call carrying the operator's token.
        'manager-page' => { script => 'lazysite-processor.pl', wrapped => 1, uri => '/manager/',
            env => { %e, REDIRECT_URL => '/manager/', REQUEST_URI => '/manager/', HTTP_COOKIE => $acct{cookie} } },
        'control-api' => { script => 'lazysite-manager-api.pl', uri => '/cgi-bin/lazysite-manager-api.pl?action=whoami',
            env => { %e, QUERY_STRING => 'action=whoami', REQUEST_URI => '/cgi-bin/lazysite-manager-api.pl?action=whoami',
                HTTP_AUTHORIZATION => $acct{control} } },
        'dav' => { script => 'lazysite-dav.pl', uri => '/dav/',
            env => { %e, REQUEST_METHOD => 'PROPFIND', PATH_INFO => '/', SCRIPT_NAME => '/dav', REQUEST_URI => '/dav/',
                HTTP_AUTHORIZATION => $acct{dav}, HTTP_DEPTH => '0', LAZYSITE_DAV_FAIL_DELAY => 0 } },
        # the OOM environment rides in the request, so the pool's relayed child (whose
        # environment is the request's parameters) finds the vendored OOM too
        'odoo-oomd' => { script => 'lazysite-odoo.pl', anon => 1, pass_env => 1, needs => 'oomd',
            uri => '/cgi-bin/lazysite-odoo.pl?binding=partners',
            env => { %e, %OOMD_ENV, QUERY_STRING => 'binding=partners', SCRIPT_NAME => '/cgi-bin/lazysite-odoo.pl',
                REQUEST_URI => '/cgi-bin/lazysite-odoo.pl?binding=partners', REDIRECT_URL => '/cgi-bin/lazysite-odoo.pl' } },
    );
    return $s{$name};
}

sub parse_response {
    my ( $raw, $ms ) = @_;
    my ($head) = split /\r?\n\r?\n/, $raw, 2;
    $head //= '';
    my ($st) = $head =~ /^Status:\s*(\d+)/m;
    my ( %ph, %desc );
    if ( $head =~ /^Server-Timing:\s*(.*?)\r?$/m ) {
        for my $m ( split /,\s*/, $1 ) {
            next unless $m =~ /\A([a-z]+)(?:;desc="([A-Za-z0-9._-]+)")?;dur=([\d.]+)\z/;
            $ph{$1}   = $3 + 0;
            $desc{$1} = $2 if defined $2;    # SM1164: call;desc="oomd"
        }
    }
    return { status => $st // 200, total => $ms, phases => \%ph, desc => \%desc };
}

# One CGI request: a process, as the web server would start one.
sub run_cgi {
    my ( $s, @prefix ) = @_; # @prefix: a command that runs the program (strace, for the counters)
    my %env    = %{ $s->{env} };
    my $script = "$ROOT/$s->{script}";
    if ( $s->{wrapped} ) {
        $env{LAZYSITE_PROCESSOR} = $script;
        $script = "$ROOT/lazysite-auth.pl";
    }
    $env{CONTENT_LENGTH} = length $s->{stdin} if defined $s->{stdin};
    $env{PATH}           = $ENV{PATH};
    $env{PERL5LIB} = $ENV{PERL5LIB} if $s->{pass_env} && defined $ENV{PERL5LIB}; # SM1180: OOM may live on PERL5LIB
    local %ENV = %env;
    my $t0  = time();
    my $err = Symbol::gensym();
    my $pid = IPC::Open3::open3( my $in, my $out, $err, @prefix, $^X, $script );
    binmode $in;
    print {$in} $s->{stdin} if defined $s->{stdin};
    close $in;
    my $o = do { local $/; <$out> } // '';
    my $e = do { local $/; <$err> };         # drained so a chatty child cannot block
    waitpid $pid, 0;
    return parse_response( $o, ( time() - $t0 ) * 1000 );
}

# --- a minimal FastCGI client (the one in t/lib is for the suite) ----------------
sub _rec {
    my ( $type, $c ) = @_;
    my $pad = ( 8 - ( length($c) % 8 ) ) % 8;
    return pack( 'CCnnCC', 1, $type, 1, length $c, $pad, 0 ) . $c . ( "\0" x $pad );
}

sub _nv {
    my ( $n, $v ) = @_;
    return join '', ( map { $_ < 128 ? pack( 'C', $_ ) : pack( 'N', $_ | 0x80000000 ) } length $n, length $v ), $n, $v;
}

sub fcgi_request {
    my ( $path, $params, $body ) = @_;
    $body //= '';
    socket( my $sk, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!";
    connect( $sk, sockaddr_un($path) )        or die "connect $path: $!";
    binmode $sk;
    local $SIG{PIPE} = 'IGNORE';
    my $req = _rec( 1, pack( 'nCx5', 1, 0 ) )
        . _rec( 4, join '', map { _nv( $_, $params->{$_} // '' ) } sort keys %$params )
        . _rec( 4, '' )
        . ( length $body ? _rec( 5, $body ) : '' )
        . _rec( 5, '' );
    my $off = 0;
    while ( $off < length $req ) {
        my $w = syswrite( $sk, $req, length($req) - $off, $off );
        die "syswrite: $!" unless defined $w;
        $off += $w;
    }
    my ( $out, $buf ) = ( '', '' );
    while (1) {
        my $r = sysread( $sk, $buf, 65536, length $buf );
        last if !defined $r || $r == 0;
        while ( length $buf >= 8 ) {
            my ( undef, $type, undef, $clen, $plen ) = unpack 'CCnnC', $buf;
            last if length $buf < 8 + $clen + $plen;
            my $c = substr $buf, 8, $clen;
            $buf = substr $buf, 8 + $clen + $plen;
            $out .= $c if $type == 6;
            if ( $type == 3 ) { close $sk; return $out }
        }
    }
    close $sk;
    return $out;
}

sub run_pool {
    my ( $s, $sock ) = @_;
    my %p = %{ $s->{env} };
    $p{SCRIPT_NAME} //= $s->{uri};
    $p{CONTENT_LENGTH} = length $s->{stdin} if defined $s->{stdin};
    my $t0  = time();
    my $raw = fcgi_request( $sock, \%p, $s->{stdin} );
    return parse_response( $raw, ( time() - $t0 ) * 1000 );
}

# --- a pool of our own: one worker, started and stopped here --------------------
my ( $pool_pid, $pool_traced );
sub start_pool {
    my (@prefix) = @_;    # a command that runs the launcher (strace, for the counters)
    my $sock     = "$tmp/bench.sock";
    $sock = "$tmp/bench-traced.sock" if @prefix;
# The launcher serves a site from its own engine tree unless its engine root carries
# SHARED-ENGINE, and a source tree has no installed layout, so a bare run answers 503. The
# bench makes a throwaway engine root: a copy of the launcher (it finds its root from its own
# path), the library and the processor linked, and the mark. Nothing is written to the tree.
    my $engine = "$tmp/engine" . ( @prefix ? '-traced' : '' );
    make_path("$engine/tools");
    File::Copy::copy( "$ROOT/tools/lazysite-pool.pl", "$engine/tools/lazysite-pool.pl" );
    chmod 0755, "$engine/tools/lazysite-pool.pl";
    File::Copy::copy( "$ROOT/tools/pool-limits.defaults", "$engine/tools/pool-limits.defaults" );
    symlink( "$ROOT/lib",                   "$engine/lib" );
    symlink( "$ROOT/lazysite-processor.pl", "$engine/lazysite-processor.pl" );
    put( "$engine/SHARED-ENGINE", '' );
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        my $user = getpwuid($<) // $ENV{USER} // 'nobody';
        local %ENV = ( PATH => $ENV{PATH}, DOCROOT => $docroot, USER => $user, WORKERS => 1, MAX_REQUESTS => ( $opt{cold_workers} ? 1 : 500 ),
            FRONT_DOOR => 1, CGIBIN => $ROOT, SOCKET => $sock );
        open STDOUT, '>', '/dev/null' or exit 127;
        open STDERR, '>', '/dev/null' or exit 127;
# Its own process group, so stop_pool can end every worker; and no inherited descriptor beyond
# stderr: a caller's flock (agent-heavy.lock) is held by whoever has the descriptor open, and a
# worker that outlives the bench must not hold it.
        setpgrp( 0, 0 );
        require POSIX;
        POSIX::close($_) for 3 .. 255;
        exec( @prefix, $^X, "$engine/tools/lazysite-pool.pl", '--instance', 'bench', '--socket', $sock, '--run-dir', $tmp )
            or exit 127;
    }
    $pool_pid    = $pid;
    $pool_traced = scalar @prefix;
    for ( 1 .. 100 ) {
        return $sock if -S $sock;
        sleep 0.05;
    }
    stop_pool();
    return undef;
}

sub stop_pool {
    return unless $pool_pid;
    # Under strace the pid is strace's, and a TERM to strace detaches and leaves the pool
    # running: stop what it traces first, then wait for strace to see it go.
    kill 'TERM', ( $pool_traced ? children_of($pool_pid) : () ), $pool_pid;
    kill 'TERM', -$pool_pid;    # the whole group: the workers too
    my $gone = 0;
    for ( 1 .. 100 ) {
        $gone = waitpid( $pool_pid, 1 ) == $pool_pid ? 1 : 0;    # 1 = WNOHANG
        last if $gone;
        sleep 0.1;
    }
    kill 'KILL', -$pool_pid;    # any worker left after the master went
    if ( !$gone ) { kill 'KILL', $pool_pid; waitpid $pool_pid, 0 }
    $pool_pid = $pool_traced = undef;
    return;
}

# The processes whose parent is $pid (a pool's workers, a traced launcher).
sub children_of {
    my ($pid) = @_;
    my @kids;
    if ( open my $c, '<', "/proc/$pid/task/$pid/children" ) {
        my $l = <$c>;
        close $c;
        @kids = split ' ', $l // '';
        return @kids if @kids;
    }
    opendir my $d, '/proc' or return ();
    for my $p ( grep { /\A\d+\z/ } readdir $d ) {
        open my $s, '<', "/proc/$p/stat" or next;
        my $l = <$s>;
        close $s;
        next unless defined $l;
        my @f = split ' ', substr( $l, rindex( $l, ')' ) + 1 );    # state, ppid, ...
        push @kids, $p if @f > 1 && $f[1] == $pid;
    }
    return @kids;
}
END { stop_pool() }

# --- the Odoo endpoint's warm-fork parent (SM1226), started by its own service -----
my $warm_pid;
sub start_warm {
    Lazysite::Extensions::require_payload('Lazysite::Daemon::Service::OdooEndpoint');
    require Lazysite::WarmFork::Wire;
    no warnings 'once';
    my $script = $Lazysite::Daemon::Service::OdooEndpoint::SCRIPT = "$ROOT/lazysite-odoo.pl";
    my ($sock) = Lazysite::WarmFork::Wire::socket_for( $LZ, $script );
    return undef unless defined $sock;
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        require POSIX;
        open STDOUT, '>', '/dev/null' or POSIX::_exit(127);
        open STDERR, '>', '/dev/null' or POSIX::_exit(127);
        my $rc = eval { Lazysite::Daemon::Service::OdooEndpoint::run( docroot => $docroot ) };
        require POSIX;
        POSIX::_exit( defined $rc ? $rc : 1 );
    }
    $warm_pid = $pid;
    for ( 1 .. 300 ) {
        return $sock if -S $sock && eval { fcgi_probe($sock) };
        sleep 0.05;
    }
    stop_warm();
    return undef;
}

sub fcgi_probe {
    my ($sock) = @_;
    socket( my $s, AF_UNIX, SOCK_STREAM, 0 ) or return 0;
    return connect( $s, sockaddr_un($sock) ) ? 1 : 0;
}

sub stop_warm {
    return unless $warm_pid;
    kill 'TERM', $warm_pid;
    waitpid $warm_pid, 0;
    $warm_pid = undef;
    return;
}
END { stop_warm() }

# --- statistics ----------------------------------------------------------------
sub median {
    my @v = sort { $a <=> $b } @_;
    return undef unless @v;
    return @v % 2 ? $v[ $#v / 2 ] : ( $v[ @v / 2 - 1 ] + $v[ @v / 2 ] ) / 2;
}

sub p90 {
    my @v = sort { $a <=> $b } @_;
    return undef unless @v;
    my $i = int( 0.9 * @v + 0.999999 ) - 1;
    $i = $#v if $i > $#v;
    return $v[$i];
}

sub summarise {
    my ( $name, $path, @res ) = @_;
    my %by;
    for my $r (@res) {
        push @{ $by{total} }, $r->{total};
        my $sum = 0;
        for my $k ( keys %{ $r->{phases} } ) {
            push @{ $by{$k} }, $r->{phases}{$k};
            $sum += $r->{phases}{$k};
        }
        # What no phase accounts for: the interpreter starting, the response
        # leaving, the process exiting.
        push @{ $by{other} }, $r->{total} - $sum;
    }
    my %out = ( surface => $name, path => $path, n => scalar @res, status => $res[-1]{status} );
    for my $k ( keys %by ) {
        $out{phases}{$k} = { median => median( @{ $by{$k} } ), p90 => p90( @{ $by{$k} } ) };
    }
 # SM1164 D5: where an Odoo call's time went, per request then the median - starting
 # the program (load and what no phase accounts for), the endpoint's own work
 # (config, identity, render, write) and the call (oomd's answer, as the endpoint saw it).
    if ( grep { exists $_->{phases}{call} } @res ) {
        my %split;
        for my $r (@res) {
            my $p   = $r->{phases};
            my $sum = 0;
            $sum += $_ for values %$p;
            push @{ $split{start} }, ( $p->{load} // 0 ) + ( $r->{total} - $sum );
            push @{ $split{endpoint} }, ( $p->{config} // 0 ) + ( $p->{identity} // 0 ) + ( $p->{render} // 0 ) + ( $p->{write} // 0 );
            push @{ $split{call} }, $p->{call} // 0;
        }
        $out{split}{$_} = median( @{ $split{$_} } ) for keys %split;
        $out{call_via} = $res[-1]{desc}{call} // '';
    }
    return \%out;
}

# --- the counters (SM1496, SM1082 T0, n876 item 9) --------------------------------------
# A gate that holds on a noisy host. Wall time here is the host's (a 9.5 ms pooled request
# had a 61 ms p90); what a request STARTS and LOADS is the engine's, and does not move with
# the load average. For each surface this takes
#
#   execs         processes started (successful execve) - 1 for a plain CGI request, 2 behind
#                 the auth wrapper, 0 for a request a pool worker answers itself
#   failed_stats  stat calls that failed (the module search along @INC, existence probes)
#   modules       distinct .pm files opened - a CGI request loads all of them; a pooled request
#                 reports those loaded AFTER the worker's first request, which is 0 when the
#                 worker preloaded what it needs
#   cpu_ms        user + system CPU of the request, the median of N runs (a pool: the least of at least
#                 five requests' on-CPU time, from /proc/PID/schedstat)
#
# The first three come from strace (-f, a seccomp filter so only the calls named are
# stopped on) and are exact. Where strace is not installed, or the kernel will not let it
# trace, they are SKIPPED BY NAME and only cpu_ms is taken; a skipped counter is never a
# pass. CPU is taken in a separate, untraced run: tracing changes it. The baseline is
# dist/config/bench-counters-baseline.json; --counters --check fails when a counter is
# above it by its margin, --counters --baseline writes it.
sub strace_probe {
    my $bin = '';
    for my $d ( split /:/, $ENV{PATH} // q() ) {
        next unless -x "$d/strace";
        $bin = "$d/strace";
        last;
    }
    return ( undef, 'strace is not installed on this host' ) unless length $bin;
 # --seccomp-bpf keeps the calls that are not named out of the tracer; a kernel without it
 # is traced the slow way, and a kernel that refuses ptrace is named.
    for my $opts ( [ '-f', '-qq', '--seccomp-bpf' ], [ '-f', '-qq' ] ) {
        my $out = "$tmp/strace-probe";
        unlink $out;
        system( $bin, @$opts, '-o', $out, '-e', 'trace=execve', $^X, '-e', '1' );
        next unless -s $out && slurp_from( $out, 0 ) =~ /execve\(.*\)\s+=\s+0/;
        return ( [ $bin, @$opts, '-s', '512', '-e', "trace=$STRACE_EVENTS" ], undef );
    }
    return ( undef, 'strace is installed but cannot trace here (ptrace is refused)' );
}

# Counts from strace text.
sub parse_trace {
    my ($text) = @_;
    my ( $execs, $failed, %mod ) = ( 0, 0 );
    my $stat = qr/(?:stat|lstat|newfstatat|statx|stat64|lstat64|fstatat64)/;
    for my $l ( split /\n/, $text ) {
        if ( $l =~ /\bexecve\(.*\)\s+=\s+0\s*$/ ) { $execs++; next }
        if ( $l =~ /(?:\b|<\.\.\. )$stat(?:\(| resumed>).*\)\s+=\s+-1 E\w+/ ) { $failed++; next }
        if ( $l =~ /\bopen(?:at)?\(.*"([^"]+\.pm)".*\)\s+=\s+\d+\s*$/ ) { $mod{$1} = 1 }
    }
    return { execs => $execs, failed_stats => $failed, modules => scalar keys %mod };
}

sub slurp_from {
    my ( $file, $from ) = @_;
    open my $f, '<', $file or return '';
    seek $f, $from, 0;
    local $/;
    my $t = <$f>;
    return $t // '';
}

# A traced file is written as the program runs: wait until it stops growing.
sub settled_size {
    my ($file) = @_;
    my ( $last, $same ) = ( -1, 0 );
    for ( 1 .. 100 ) {
        my $now = -s $file // 0;
        $same = $now == $last ? $same + 1 : 0;
        return $now if $same >= 2;
        $last = $now;
        sleep 0.05;
    }
    return $last;
}

sub cpu_ticks { # the on-CPU nanoseconds of a process, or undef where there is no schedstat
    my ($pid) = @_;
    open my $f, '<', "/proc/$pid/schedstat" or return undef;
    my $l = <$f>;
    return undef unless defined $l && $l =~ /^(\d+)/;
    return $1;
}

sub counters_main {
    if ( defined $ENV{BENCH_COUNTERS_STUB} ) {
        my $j = decode_json( do { open my $f, '<', $ENV{BENCH_COUNTERS_STUB} or die "$ENV{BENCH_COUNTERS_STUB}: $!\n"; local $/; <$f> } );
        return ( $j->{got} || {}, $j->{skip} || {} );
    }
    # --surface a,b limits the run to those surfaces (a test, or a look at one)
    my %only = map { ( $_ => 1 ) } grep { length } split /,/, $opt{surface};
    for my $o ( keys %only ) { die "bench-surfaces: unknown counters surface '$o' (known: " . join( ', ', map { $_->[0] } @COUNTER_CASES ) . ")\n" unless grep { $_->[0] eq $o } @COUNTER_CASES }
    my @cases = grep { !%only || $only{ $_->[0] } } @COUNTER_CASES;
    $acct{control} = 'Basic ' . MIME::Base64::encode_base64( 'bench:' . ( users_api( { action => 'token', username => 'bench' } )->{token} // '' ), '' );
    my ( $strace, $why_not ) = strace_probe();
    my %got;     # "surface/path" => { counter => value|undef }
    my %skip;    # counter => reason
    $skip{$_} = $why_not for grep { !$strace } @STRACED;

    # --- CGI cases
    for my $c (@cases) {
        my ( $name, $path, $want, $label ) = @$c;
        next unless $path eq 'cgi';
        my $spec = spec_for($name);
        my $r    = run_cgi($spec);    # warm: the page cache and the compiled templates
        die "bench-surfaces: $label ($name) answered $r->{status}, not $want, so it is not measured\n" if $r->{status} != $want;
        my @cpu;
        for ( 1 .. $opt{n} ) {
            my $c0 = (times)[2] + (times)[3];
            my $x  = run_cgi($spec);
            push @cpu, ( (times)[2] + (times)[3] - $c0 ) * 1000;
            die "bench-surfaces: $label ($name) answered $x->{status}, not $want, when it was measured\n" if $x->{status} != $want;
        }
        my %row = ( cpu_ms => median(@cpu) );
        if ($strace) {
            my $file = "$tmp/trace-$name-$path";
            my $x    = run_cgi( $spec, @$strace, '-o', $file );
            die "bench-surfaces: $label ($name) answered $x->{status}, not $want, under strace\n" if $x->{status} != $want;
            my $t = slurp_from( $file, 0 );
            die "bench-surfaces: strace recorded no process start for $label ($name); its counts would be false zeros\n"
                unless $t =~ /\bexecve\(/;
            @row{@STRACED} = @{ parse_trace($t) }{@STRACED};
        }
        $got{"$name/$path"} = \%row;
    }

    # --- the pool: a worker answering a request
    my @pooled = grep { $_->[1] eq q(pool) } @cases;
    if (@pooled) {
        my $why  = '';
        my $sock = start_pool();
        if ( !$sock ) { $why = 'the pool did not start' }
        else {
            for my $c (@pooled) {
                my ( $name, $path, $want, $label ) = @$c;
                my $spec = spec_for($name);
                my $r    = run_pool( $spec, $sock );    # the worker's first request
                die "bench-surfaces: $label ($name) answered $r->{status}, not $want, so it is not measured\n" if $r->{status} != $want;
                my @w = children_of($pool_pid);
# Each request's on-CPU time on its own, and the LEAST of them: a pooled request is a few
# milliseconds, and a contended host adds to one request what it adds to none of the others
# (6.7 and 31 ms were both seen for the same request). The least is what the request costs.
                my $have = 1;
                my @one;
                my $sum = sub { my $t = 0; for my $w (@w) { my $n = cpu_ticks($w); if ( defined $n ) { $t += $n } else { $have = 0 } } return $t };
                for ( 1 .. ( $opt{n} < 5 ? 5 : $opt{n} ) ) {
                    my $t0 = $sum->();
                    my $x  = run_pool( $spec, $sock );
                    die "bench-surfaces: $label ($name) answered $x->{status}, not $want, when it was measured\n" if $x->{status} != $want;
                    push @one, ( $sum->() - $t0 ) / 1e6;
                }
                @one = sort { $a <=> $b } @one;
                $got{"$name/$path"} = { cpu_ms => ( $have && @w ? $one[0] : undef ) };
                $skip{cpu_ms} = 'the pool worker has no /proc/PID/schedstat on this kernel' unless $have && @w;
            }
        }
        stop_pool();
        die "bench-surfaces: $why, so the pooled counters cannot be taken\n" if length $why;
        if ($strace) {
            my $file = "$tmp/trace-pool";
            $sock = start_pool( @$strace, '-o', $file );
            die "bench-surfaces: the traced pool did not start\n" unless $sock;
            for my $c (@pooled) {
                my ( $name, $path, $want, $label ) = @$c;
                my $spec = spec_for($name);
                my $r    = run_pool( $spec, $sock );
                die "bench-surfaces: $label ($name) answered $r->{status}, not $want, so it is not measured\n" if $r->{status} != $want;
                my $from = settled_size($file);
                $r = run_pool( $spec, $sock );
                die "bench-surfaces: $label ($name) answered $r->{status}, not $want, under strace\n" if $r->{status} != $want;
                my $to = settled_size($file);
                my $t  = slurp_from( $file, $from );
                $t = substr( $t, 0, $to - $from ) if $to - $from < length $t;
                die "bench-surfaces: strace recorded nothing for $label ($name); its counts would be false zeros\n" unless $to > $from;
                @{ $got{"$name/$path"} }{@STRACED} = @{ parse_trace($t) }{@STRACED};
            }
            stop_pool();
        }
    }
    return ( \%got, \%skip );
}

# SM1545: the file a capture writes is THIS host's (--counters-file when given); the file a check reads is the
# one that names this host, settled by counters_run before anything is measured.
sub counters_default { return "$ROOT/dist/config/bench-counters-baseline.json" }
sub counters_file { return baseline_for_capture( counters_default(), $opt{counters_file} ) }

sub counters_labels { return map { ( "$_->[0]/$_->[1]" => $_->[3] ) } @COUNTER_CASES }

sub counters_print {
    my ( $got, $skip ) = @_;
    my %label = counters_labels();
    printf "bench-counters: %d surfaces; execs, failed stats, modules loaded, cpu ms (user+sys)\n", scalar keys %$got;
    for my $k ( sort keys %$got ) {
        my $r = $got->{$k};
        printf "  %-22s %-30s %s\n", $k, $label{$k},
            join '  ', map { defined $r->{$_} ? sprintf( $_ eq 'cpu_ms' ? '%s %.2f' : '%s %d', $_, $r->{$_} ) : "$_ skipped" } @COUNTERS;
    }
    print "bench-counters: SKIPPED $_: $skip->{$_}\n" for sort keys %$skip;
    return;
}

sub counters_baseline_write {
    my ( $got, $skip ) = @_;
    if (%$skip) {
        my $first = ( sort keys %$skip )[0];
        die "bench-surfaces: not writing a baseline that lacks " . join( ', ', sort keys %$skip )
            . " ($skip->{$first}); a baseline is taken where every counter can be\n";
    }
    my $file = counters_file();
    if ( -f $file && !$opt{accept_regression} ) {
        my $old = eval { decode_json( do { open my $f, '<', $file or die; local $/; <$f> } ) } || {};
        my @worse = counters_compare( $old, $got, {} );
        if (@worse) {
            print {*STDERR} "bench-counters: REFUSING to re-baseline over a rise.\n";
            print {*STDERR} "bench-counters:   $_\n" for @worse;
            print {*STDERR} "bench-counters: A baseline that moves up makes the slower engine the definition of correct.\n";
            print {*STDERR} "bench-counters: If the rise is understood and intended, say so: --counters --baseline --accept-regression\n";
            exit 1;
        }
    }
    my $load = do { open my $f, '<', '/proc/loadavg' or die "/proc/loadavg: $!\n"; my $l = <$f>; [ map { $_ + 0 } ( split ' ', $l )[ 0 .. 2 ] ] };
    require Sys::Hostname;
    require POSIX;
    my %surf;
    for my $k ( keys %$got ) {
        $surf{$k} = { map { ( $_ => 0 + sprintf( $_ eq 'cpu_ms' ? '%.1f' : '%d', $got->{$k}{$_} ) ) } @COUNTERS };
    }
    my $tmpf = "$file.tmp.$$";
    open my $o, '>', $tmpf or die "$tmpf: $!\n";
    print {$o} JSON::PP->new->canonical->pretty->encode( {
            _doc => 'Per-surface work counters (SM1496). Exact for execs, failed_stats and modules; cpu_ms may rise by margins.cpu_pct percent '
                . '(and margins.cpu_floor_ms) before the gate fails. A counter above its baseline fails tools/bench.pl --check and '
                . 'tools/bench-surfaces.sh --counters --check, naming the surface and counter. Re-baseline on a quiet host, from a tip '
                . 'whose counters are right: tools/bench-surfaces.sh --counters --baseline (a rise over the old baseline needs '
                . '--accept-regression). A change that LOWERS a counter re-baselines in its own commit.',
            captured_at => POSIX::strftime( '%Y-%m-%dT%H:%M:%SZ', gmtime ),
            host        => Sys::Hostname::hostname(),
            perl        => "$^V",
            loadavg     => $load,
            requests    => $opt{n},
            margins     => \%COUNTER_MARGIN,
            surfaces    => \%surf,
    } );
    close $o or die "$tmpf: $!\n";
    rename $tmpf, $file or die "$file: $!\n";
    print "bench-counters: wrote $file\n";
    return;
}

# The failures of $got against the baseline $base: a list of "surface counter: now N, baseline M ...".
sub counters_compare {
    my ( $base, $got, $report ) = @_;
    my $m = { %COUNTER_MARGIN, %{ $base->{margins} || {} } };
    my @fail;
    for my $k ( sort keys %{ $base->{surfaces} || {} } ) {
        my $now = $got->{$k} or next;
        for my $c (@COUNTERS) {
            my ( $b, $v ) = ( $base->{surfaces}{$k}{$c}, $now->{$c} );
            next unless defined $b && defined $v;
            if ( $c eq 'cpu_ms' ) {
                my $limit = $b * ( 1 + $m->{cpu_pct} / 100 ) + $m->{cpu_floor_ms};
                push @fail, sprintf( '%s cpu_ms: %.1f, baseline %.1f, allowed %.1f (+%d%% and %g ms)', $k, $v, $b, $limit, $m->{cpu_pct}, $m->{cpu_floor_ms} )
                    if $v > $limit;
            }
            else {
                my $limit = $b + $m->{$c};
                push @fail, sprintf( '%s %s: %d, baseline %d%s', $k, $c, $v, $b, $m->{$c} ? " (allowed +$m->{$c})" : ' (exact)' )
                    if $v > $limit;
            }
            push @{ $report->{lower} }, sprintf( '%s %s: %s, baseline %s', $k, $c, $v, $b ) if $v < $b && $c ne 'cpu_ms';
        }
    }
    return @fail;
}

sub counters_check {
    my ( $got, $skip, $file ) = @_;
    my $base = decode_json( do { open my $f, '<:raw', $file or die "$file: $!\n"; local $/; <$f> } );
    printf "bench-counters: baseline captured %s on %s (perl %s), %s\n", $base->{captured_at} // '?', $base->{host} // '?', $base->{perl} // '?', $file;
    my %rep;
    my @fail    = counters_compare( $base, $got, \%rep );
    my @unbase  = grep { !$base->{surfaces}{$_} } sort keys %$got;
    my @missing = grep { !$got->{$_} } sort keys %{ $base->{surfaces} };
    print "bench-counters: NOT CHECKED, no baseline for: @unbase\n"        if @unbase;
    print "bench-counters: NOT CHECKED, not measured this run: @missing\n" if @missing;
    print "bench-counters: SKIPPED $_ (every surface): $skip->{$_}\n" for sort keys %$skip;
    print "bench-counters: LOWER than baseline (re-baseline in the same commit):\n", map { "  $_\n" } @{ $rep{lower} } if $rep{lower};
    if (@fail) {
        print "bench-counters: REGRESSION - a request starts or loads more than it did:\n", map { "  $_\n" } @fail;
        print "bench-counters: These are counts, not times: a slow host does not raise them (cpu_ms has its margin).\n";
        print "bench-counters: If the rise is intended, re-baseline on a quiet host: tools/bench-surfaces.sh --counters --baseline --accept-regression\n";
        return 1;
    }
    my $checked = 0;
    for my $k ( keys %$got ) { next unless $base->{surfaces}{$k}; $checked += grep { defined $got->{$k}{$_} && defined $base->{surfaces}{$k}{$_} } @COUNTERS }
    printf "bench-counters: %d counter(s) checked on %d surface(s), none above the baseline%s\n", $checked, scalar( keys %$got ),
        %$skip ? '; ' . join( ', ', sort keys %$skip ) . ' SKIPPED (named above)' : '';
    return 0;
}

sub counters_run {
    die "bench-surfaces: --counters takes no --with-pool or --with-warm-fork; it measures its own fixed set\n"
        if $opt{with_pool} || $opt{with_warm_fork};
# SM1545: a check compares only with a baseline captured on this host. Settled BEFORE the run: a host
# with none is refused (exit 1, the capture command named), and nothing is measured for nothing.
    my $check_file;
    if ( $opt{check} ) {
        my $refusal;
        ( $check_file, $refusal ) = baseline_for_check( counters_default(), $opt{counters_file}, $COUNTERS_CAPTURE );
        if ( !defined $check_file ) { print {*STDERR} $refusal; return 1 }
    }
    my ( $got, $skip ) = counters_main();
    counters_print( $got, $skip );
    counters_baseline_write( $got, $skip )            if $opt{baseline};
    return counters_check( $got, $skip, $check_file ) if $opt{check};
    return 0;
}
exit counters_run() if $opt{counters};

# --- run -----------------------------------------------------------------------
my @want = length $opt{surface} ? split( /,/, $opt{surface} ) : grep { !$NAMED_ONLY{$_} } @ALL;
for my $w (@want) { die "bench-surfaces: unknown surface '$w' (known: @ALL)\n" unless grep { $_ eq $w } @ALL }
my $oomd_skip;
if ( grep { $_ eq 'odoo-oomd' } @want ) {
    die "bench-surfaces: odoo-oomd builds its site and starts oomd, so it cannot be combined with --docroot\n"
        unless $own_site;
    $oomd_skip = oomd_ready();
}
END { stop_oomd() }

my $pool_sock = $opt{socket};
if ( $opt{with_pool} ) {
    die "bench-surfaces: --with-pool builds its own site, so it cannot be combined with --docroot\n" unless $own_site;
    $pool_sock = start_pool();
    warn "bench-surfaces: the pool did not start; the CGI path only\n" unless $pool_sock;
}
my $warm_sock;
if ( $opt{with_warm_fork} ) {
    die "bench-surfaces: --with-warm-fork builds its own site, so it cannot be combined with --docroot\n" unless $own_site;
    $warm_sock = start_warm();
    warn "bench-surfaces: the warm-fork parent did not start\n" unless $warm_sock;
}

my ( @report, @skipped );
for my $name (@want) {
    my $spec = spec_for($name);
    if ( !$own_site && !$spec->{anon} ) {
        push @skipped, "$name (needs a login; a site that is not the throwaway one is measured as a client)";
        next;
    }
    if ( ( $spec->{needs} // '' ) eq 'sqlite' && !$acct{sqlite} ) {
        push @skipped, "$name (DBD::SQLite or YAML::PP is not installed)";
        next;
    }
    if ( ( $spec->{needs} // '' ) eq 'oomd' && defined $oomd_skip ) {
        push @skipped, "$name ($oomd_skip)";
        next;
    }
    # Pooled sites answer these themselves or relay them; a site not run as a
    # pool has no socket and is measured as CGI only.
    my @paths = ( [ cgi => sub { run_cgi($spec) } ] );
    push @paths, [ pool => sub { run_pool( $spec, $pool_sock ) } ] if $pool_sock && ( $own_site || $spec->{anon} );
    push @paths, [ fork => sub { run_pool( $spec, $warm_sock ) } ] if $warm_sock && $spec->{script} eq 'lazysite-odoo.pl';
    for my $p (@paths) {
        my ( $label, $run ) = @$p;
        $run->(); # warm: the first request writes the page cache and the compiled templates
        my @res = map { $run->() } 1 .. $opt{n};
        push @report, summarise( $name, $label, @res );
    }
}

my @ORDER = qw(config identity load render call write other);
if ( $opt{json} ) {
    print JSON::PP->new->canonical->pretty->encode( { n => $opt{n}, engine => $ROOT, surfaces => \@report, skipped => \@skipped } );
}
else {
    printf "bench-surfaces: %d request%s per surface, sequential, one CPU, nice 19; ms, median/p90\n",
        $opt{n}, $opt{n} == 1 ? '' : 's';
    for my $r (@report) {
        my $p = $r->{phases};
        my @cells = map { sprintf '%s %.1f/%.1f', $_, $p->{$_}{median}, $p->{$_}{p90} } grep { $p->{$_} } @ORDER;
        printf "%-15s %-4s status %-3s total %.1f/%.1f   %s\n", $r->{surface}, $r->{path}, $r->{status},
            $p->{total}{median}, $p->{total}{p90}, join( '  ', @cells );
        printf "%-15s %-4s split  start %.1f (load+other)  endpoint %.1f (config+identity+render+write)  call %.1f (%s)\n",
            '', '', @{ $r->{split} }{qw(start endpoint call)}, length $r->{call_via} ? "via $r->{call_via}" : 'via ?'
            if $r->{split};
    }
    print "skipped: $_\n" for @skipped;
}
exit 0;

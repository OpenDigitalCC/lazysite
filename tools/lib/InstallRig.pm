package InstallRig;

# SM1555: the throwaway install the bench (tools/bench-surfaces.pl) and the soak (tools/soak.pl)
# both drive: a site built as an install lays one (the manager, an operator, a connector, a WebDAV
# publisher, a data table), a pool of the engine's own launcher on a socket, and nginx in front of
# it with the shipped one-rule vhost. One copy, so the two cannot drift: the bench measures what
# the soak stresses.
#
# Nothing here writes outside the directory it is given. A caller that starts a pool or nginx
# stops it (stop_pool, stop_front) and the process group it was started in is the proof.
use strict;
use warnings;
use Exporter 'import';
use File::Path   qw(make_path);
use File::Copy   ();
use JSON::PP     qw(encode_json decode_json);
use IPC::Open3   ();
use Symbol       ();
use POSIX        ();
use Digest::SHA  qw(hmac_sha256_hex);
use MIME::Base64 ();
use Time::HiRes  qw(sleep);

our @EXPORT_OK = qw(build_site users_cli users_api start_pool stop_pool pool_limits children_of
    start_front stop_front put);

sub put {
    my ( $path, $text ) = @_;
    make_path( $path =~ s{/[^/]+\z}{}r );
    open my $fh, '>', $path or die "$path: $!";
    print {$fh} $text;
    close $fh;
    return;
}

sub users_api {
    my ( $root, $docroot, $p ) = @_;
    my $err = Symbol::gensym();
    my $pid = IPC::Open3::open3( my $in, my $out, $err, $^X, "$root/tools/lazysite-users.pl", '--api', '--docroot', $docroot );
    print {$in} encode_json($p);
    close $in;
    my $o = do { local $/; <$out> } // '';
    { local $/; my $e = <$err>; }
    waitpid $pid, 0;
    return eval { decode_json($o) } // {};
}

sub users_cli {
    my ( $root, $docroot, @a ) = @_;
    my $err = Symbol::gensym();
    my $pid = IPC::Open3::open3( my $in, my $out, $err, $^X, "$root/tools/lazysite-users.pl", '--docroot', $docroot, @a );
    close $in;
    my $o = do { local $/; <$out> };
    { local $/; my $e = <$err>; }
    waitpid $pid, 0;
    return $? >> 8;
}

# build_site( root => REPO, tmp => DIR, name => 'Bench', layout => 'bench' ) -> { docroot, lz, acct }
# The site under DIR/site/public_html, with its extensions beside it. The layout is the caller's to
# fill beyond the one line it needs, and so are its pages beyond the home page.
sub build_site {
    my (%o)  = @_;
    my $ROOT = $o{root};
    my $tmp  = $o{tmp};
    my $name = $o{name}   // 'Bench';
    my $lay  = $o{layout} // 'bench';
    require Lazysite::Paths;
    require Lazysite::Extensions;
    my $docroot = "$tmp/site/public_html";
    my $ext     = Lazysite::Extensions::extensions_dir("$tmp/site");
    make_path( $docroot, $ext );
    my $LZ = Lazysite::Paths::lazysite_dir($docroot);    # asked, never built (t/lint/37)
    make_path( "$LZ/auth", "$LZ/cache", "$LZ/layouts/$lay" );

# The extensions the registry looks for beside the docroot (copies: SM152 refuses a symlink).
    my $shipped = Lazysite::Extensions::extensions_dir($ROOT);
    opendir my $pd, $shipped or die "$shipped: $!";
    for my $f ( grep { /\A[A-Za-z0-9_.-]+\.pl\z/ } readdir $pd ) {
        File::Copy::copy( "$shipped/$f", "$ext/$f" );
    }
    closedir $pd;

    my %acct;
    my $sqlite = eval { require DBI; require DBD::SQLite; require YAML::PP; 1 } ? 1 : 0;
    put( "$LZ/lazysite.conf",
        "site_name: $name\nsite_url: http://localhost\nlayout: $lay\nserver_timing: on\n"
            . "manager: enabled\ncontrol_api_enabled: true\nmcp_enabled: true\nwebdav_enabled: true\n"
            . "extensions:\n  - extensions/odoo.pl\n  - extensions/form-handler.pl\n" . ( $sqlite ? "  - extensions/data.pl\n" : '' ) );
    put( "$LZ/layouts/$lay/layout.tt",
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
# from it and never takes SM1533's dev-hash branch (a checkout run in place). The version is the
# tree's own, as the installer takes it from the manifest (tools/build-manifest.pl: VERSION).
    {
        open my $vf, '<', "$ROOT/VERSION" or die "$ROOT/VERSION: $!";
        chomp( my $ver = <$vf> // '' );
        close $vf;
        $ver =~ s/^\s+|\s+$//g;
        die "install rig: $ROOT/VERSION is empty\n" unless length $ver;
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

   # An operator (setup-sysop grants the manager's capabilities), a connector with the mcp
   # capability and nothing else, and a WebDAV publisher.
    my $cli = sub { users_cli( $ROOT, $docroot, @_ ) };
    $cli->( 'setup-sysop', '--user',  'bench', 'bench-pw-0123456789' );
    $cli->( 'add',         'agent',   'agent-pw-0123456789' );
    $cli->( 'group-add',   'agent',   'g-agent' );
    $cli->( 'group-set',   'g-agent', 'mcp', 'on' );
    $acct{token} = users_api( $ROOT, $docroot, { action => 'token', username => 'agent' } )->{token} // '';
    $cli->( 'add',       'davuser', 'dav-pw-0123456789' );
    $cli->( 'group-add', 'davuser', 'g-dav' );
    $cli->( 'group-set', 'g-dav',   $_, 'on' ) for qw(webdav manage_content);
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
    return { docroot => $docroot, lz => $LZ, acct => \%acct };
}

# pool_limits( ROOT ) -> { MEMORY_MAX => bytes, ... }: tools/pool-limits.defaults, the one place the
# pool's limits are written (SM1512 R2). MEMORY_MAX is returned in bytes, `off` as undef.
sub pool_limits {
    my ($root) = @_;
    my %l;
    open my $fh, '<', "$root/tools/pool-limits.defaults" or die "$root/tools/pool-limits.defaults: $!";
    while ( my $line = <$fh> ) { $l{$1} = $2 if $line =~ /^([A-Z_]+)=(.*?)\s*\z/ }
    close $fh;
    my $m    = $l{MEMORY_MAX} // '';
    my %mult = ( K => 1024, M => 1024**2, G => 1024**3 );
    $l{MEMORY_BYTES} = $m =~ /\A(\d+)([KMG])?\z/ ? $1 * ( $mult{ $2 // '' } // 1 ) : undef;
    return \%l;
}

# start_pool( root, tmp, docroot, cgibin, sock, [ workers, max_requests, prefix => [..] ] ) -> { pid, sock } | undef
# The pool of the engine's own launcher, in its own process group, with the front door on.
# The launcher serves a site from its own engine tree unless its engine root carries
# SHARED-ENGINE, and a source tree has no installed layout, so a bare run answers 503. So a
# throwaway engine root: a copy of the launcher (it finds its root from its own path), the
# library and the processor linked, and the mark. Nothing is written to the tree.
sub start_pool {
    my (%o)    = @_;
    my $ROOT   = $o{root};
    my $tmp    = $o{tmp};
    my @prefix = @{ $o{prefix} // [] };
    my $sock   = $o{sock};
    my $engine = $o{engine} // "$tmp/engine";
    make_path("$engine/tools");
    File::Copy::copy( "$ROOT/tools/lazysite-pool.pl", "$engine/tools/lazysite-pool.pl" );
    chmod 0755, "$engine/tools/lazysite-pool.pl";
    File::Copy::copy( "$ROOT/tools/pool-limits.defaults", "$engine/tools/pool-limits.defaults" );
    symlink( "$ROOT/lib", "$engine/lib" ) unless -e "$engine/lib";
    symlink( "$ROOT/lazysite-processor.pl", "$engine/lazysite-processor.pl" ) unless -e "$engine/lazysite-processor.pl";
    put( "$engine/SHARED-ENGINE", '' );
    my $pid = fork() // die "fork: $!";
    if ( !$pid ) {
        my $user = getpwuid($<) // $ENV{USER} // 'nobody';
        local %ENV = (
            PATH         => $ENV{PATH},
            DOCROOT      => $o{docroot},
            USER         => $user,
            WORKERS      => $o{workers}      // 1,
            MAX_REQUESTS => $o{max_requests} // 500,
            FRONT_DOOR   => 1,
            CGIBIN       => $o{cgibin},
            SOCKET       => $sock,
        );
        open STDOUT, '>', '/dev/null'               or exit 127;
        open STDERR, '>', $o{errlog} // '/dev/null' or exit 127;

# Its own process group, so stop_pool can end every worker; and no inherited descriptor
# beyond stderr: a caller's flock (agent-heavy.lock) is held by whoever has the descriptor
# open, and a worker that outlives its caller must not hold it.
        setpgrp( 0, 0 );
        POSIX::close($_) for 3 .. 255;
        exec( @prefix, $^X, "$engine/tools/lazysite-pool.pl", '--instance', $o{instance} // 'bench', '--socket', $sock, '--run-dir', $tmp )
            or exit 127;
    }
    my $pool = { pid => $pid, sock => $sock, traced => scalar @prefix };
    for ( 1 .. 100 ) {
        return $pool if -S $sock;
        sleep 0.05;
    }
    stop_pool($pool);
    return undef;
}

# stop_pool( $pool ): TERM the launcher and its group, wait, KILL what is left. The pool's
# `traced` flag: under strace the pid is strace's, and a TERM to strace detaches and leaves the pool
# running, so what it traces is stopped first.
sub stop_pool {
    my ($pool) = @_;
    return unless $pool && $pool->{pid};
    my $pid = $pool->{pid};
    kill 'TERM', ( $pool->{traced} ? children_of($pid) : () ), $pid;
    kill 'TERM', -$pid;    # the whole group: the workers too
    my $gone = 0;
    for ( 1 .. 100 ) {
        $gone = waitpid( $pid, 1 ) == $pid ? 1 : 0;    # 1 = WNOHANG
        last if $gone;
        sleep 0.1;
    }
    kill 'KILL', -$pid;    # any worker left after the master went
    if ( !$gone ) { kill 'KILL', $pid; waitpid $pid, 0 }
    $pool->{pid} = undef;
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

# start_front( root, tmp, docroot, cgibin, sock ) -> { prefix, port, bin, pidfile } | (undef, why)
# nginx on a free port with the shipped one-rule pool vhost, every request to the pool's socket
# (t/lib/NginxHarness.pm renders and starts it, as t/integration/845 does).
sub start_front {
    my (%o) = @_;
    require File::Temp;
    my $ROOT = $o{root};
    local @INC = ( @INC, "$ROOT/t/lib" );
    require NginxHarness;
    my $bin = NginxHarness::nginx_bin();
    return ( undef, 'nginx is not installed' ) unless $bin;
    my $prefix = "$o{tmp}/nginx";
    make_path($prefix);
    my $port = NginxHarness::free_port();
    my $conf = NginxHarness::render(
        "$ROOT/installers/nginx/vhost-one-rule-pool.conf.example",
        'unix:/run/lazysite/__DOMAIN__.sock' => "unix:$o{sock}",
        '__DOMAIN__'                         => 'lazysite.test',
        '__DOCROOT__'                        => $o{docroot},
        '__CGIBIN__'                         => $o{cgibin},
        '__PORT__'                           => $port,
        '%%LOGDIR%%'                         => "$prefix/logs/",
    );
    NginxHarness::write_conf( $prefix, $conf );
    my ( $rc, $out ) = NginxHarness::start_nginx( $bin, $prefix );
    return ( undef, "nginx did not start: $out" ) unless $rc == 0;
    return { prefix => $prefix, port => $port, bin => $bin, pidfile => "$prefix/nginx.pid" };
}

sub stop_front {
    my ($front) = @_;
    return unless $front;
    require NginxHarness;
    NginxHarness::stop_nginx( $front->{bin}, $front->{prefix} );
    return;
}

1;

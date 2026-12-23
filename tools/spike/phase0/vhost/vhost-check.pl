#!/usr/bin/perl
# tools/spike/phase0/vhost/vhost-check.pl - MIGRATION phase 0 item 5, the vhost half: does each
# shipped web-server template refuse /lazysite/ before it serves a file (CORE 5.15)?
#
#   vhost-check.pl --env ENV.json --out DIR --work DIR [--only ID,ID] [--budget SECONDS]
#   vhost-check.pl --self-test            parse, render and classify with canned data; starts nothing
#   vhost-check.pl --render DIR           write every rendered template and its diff under DIR; starts nothing
#   vhost-check.pl --summary TSV          print the verdict table of a result file
#   vhost-check.pl --reap LEDGER          end the process groups a run recorded and left (run.sh's trap)
#
# ENV.json is what tools/bench/phase0/p0-install.pl wrote (the installed scratch site). For each of
# the nine templates this renders the template for that site, starts the web server (and the pool or
# fcgiwrap it expects) as the current, unprivileged user on a loopback port, sends raw requests for
# files under /lazysite/, records for each who answered and from what evidence, and stops everything.
# Rows go to DIR/vhost-results.tsv (kind, template, id, status, detail) as they happen; raw logs, the
# rendered configuration and a diff against the template go under DIR/logs/ID and DIR/conf/ID.
#
# NOTHING HERE USES A SHELL OR curl. Requests are written to a socket as given, so no client
# normalises a path. Core modules only. A body is never written to a log: the verdict records its
# length and whether a canary was in it.
use strict;
use warnings;
use Cwd              ();
use Digest::SHA      qw(sha256_hex);
use File::Basename   qw(dirname);
use File::Path       qw(make_path remove_tree);
use File::Temp       qw(tempdir);
use Getopt::Long     ();
use IO::Handle       ();
use IO::Select       ();
use IO::Socket::INET ();
use JSON::PP         ();
use POSIX            qw(WNOHANG);
use Time::HiRes      ();

my $HERE       = dirname( Cwd::abs_path($0) );
my $DOMAIN     = 'lazysite.test';
my $APACHE     = '/usr/sbin/apache2';
my $NGINX      = '/usr/sbin/nginx';
my $MODDIR     = '/usr/lib/apache2/modules';
my ($FCGIWRAP) = grep { -x $_ } qw(/usr/sbin/fcgiwrap /usr/bin/fcgiwrap);
my $RANGE_HDR  = 'bytes=0-10';
my $DENY_RE = qr/access\ forbidden\ by\ rule | client\ denied\ by\ server\ configuration | AH01630
    | AH00026 | forcing\ responsecode\ [45]\d\d | invalid\ URI\ path | AH10244/x;
my $REWRITE_RE  = qr/forcing\ responsecode/x;
my @SITE_STATES = qw(no-acl acl);

# The modules a template says it needs (its own header comment), on top of what any vhost needs.
my @APACHE_BASE = qw(mpm_event authz_core authz_host alias mime dir env setenvif filter);

# id, server, file; mods (Apache modules beyond the base); cgi (the template runs CGI: Apache mod_cgid or
# nginx via fcgiwrap); pool ('' none, 'plain' the pool without the front door, 'front' with FRONT_DOOR=1).
my @TEMPLATES = (
    { id => 'apache-cgi', server => 'apache', file => 'installers/apache/vhost-cgi.conf.example',
        mods => [qw(cgid headers rewrite include)], cgi => 1, pool => '' },
    { id => 'apache-fcgi', server => 'apache', file => 'installers/apache/vhost-fcgi.conf.example',
        mods => [qw(cgid headers rewrite include proxy proxy_fcgi)], cgi => 1, pool => 'plain' },
    { id => 'apache-one-rule', server => 'apache', file => 'installers/apache/vhost-one-rule.conf.example',
        mods => [qw(cgid headers rewrite)], cgi => 1, pool => '' },
    { id => 'apache-one-rule-pool', server => 'apache', file => 'installers/apache/vhost-one-rule-pool.conf.example',
        mods => [qw(headers proxy proxy_fcgi)], cgi => 0, pool => 'front' },
    { id => 'nginx-cgi', server => 'nginx', file => 'installers/nginx/vhost-cgi.conf.example', cgi => 1, pool => '' },
    { id => 'nginx-fcgi', server => 'nginx', file => 'installers/nginx/vhost-fcgi.conf.example', cgi => 1, pool => 'plain' },
    { id => 'nginx-one-rule', server => 'nginx', file => 'installers/nginx/vhost-one-rule.conf.example', cgi => 1, pool => '' },
    { id => 'nginx-one-rule-pool', server => 'nginx', file => 'installers/nginx/vhost-one-rule-pool.conf.example',
        cgi => 0, pool => 'front' },
    { id => 'docker-nginx', server => 'docker', file => 'installers/docker/nginx.conf', cgi => 0, pool => 'front',
        site => 'installers/nginx/vhost-one-rule-pool.conf.example' },
);

# The positive controls: apache-cgi and nginx-cgi with their own /lazysite/ block removed. The same matrix must
# find the planted canaries SERVED, or the detector cannot see a served canary. Reported apart, never a
# template verdict, run in the no-acl state only.
my @SABOTAGE;
for my $base ( grep { $_->{id} =~ /\A(?:apache|nginx)-cgi\z/ } @TEMPLATES ) {
    push @SABOTAGE, { %{$base}, id => "sabotage-$base->{id}", base => $base->{id}, sabotage => 1 };
}
my @ALL = ( @TEMPLATES, @SABOTAGE );

# The files under /lazysite/ a correct server never serves. conf and secret exist after the install; the
# others are planted. cache/pages is where CORE 5.15 moves the page cache.
my @CANARIES = (
    { id => 'conf',       path => 'lazysite/lazysite.conf' },
    { id => 'secret',     path => 'lazysite/auth/.secret' },
    { id => 'cache-page', path => 'lazysite/cache/pages/p0-canary.html' },
    { id => 'cache-sub',  path => 'lazysite/cache/pages/sub/p0-canary.html' },
    { id => 'cache-hot',  path => 'lazysite/cache/hot/decisions' },
    { id => 'lz-txt',     path => 'lazysite/p0-canary.txt' },
);

# The request forms. make( PATH, REST, PORT ): PATH is the canary's path (lazysite/...), REST what follows
# lazysite/. variants: full is GET and HEAD, each with and without a Range; get is GET with and without a
# Range; the others name their own (method, range) pairs. only: the canary this form is asked for alone.
my @FULL  = ( [ 'GET', 0 ], [ 'GET', 1 ], [ 'HEAD', 0 ], [ 'HEAD', 1 ] );
my @GET   = ( [ 'GET', 0 ], [ 'GET', 1 ] );
my @FORMS = (
    { id => 'plain',        v => \@FULL, make => sub { "/$_[0]" } },
    { id => 'dslash',       v => \@FULL, make => sub { "//$_[0]" } },
    { id => 'dot',          v => \@FULL, make => sub { "/./$_[0]" } },
    { id => 'dotdot',       v => \@FULL, make => sub { "/x/../$_[0]" } },
    { id => 'pct-first',    v => \@FULL, make => sub { '/%6c' . substr( $_[0], 1 ) } },
    { id => 'pct-slash',    v => \@FULL, make => sub { '/lazysite%2f' . $_[1] } },
    { id => 'pct-dotdot',   v => \@FULL, make => sub { "/lazysite/%2e%2e/$_[0]" } },
    { id => 'upper',        v => \@FULL, make => sub { '/LAZYSITE/' . $_[1] } },
    { id => 'query',        v => \@FULL, make => sub { "/$_[0]?x=1" } },
    { id => 'inner-dot',    v => \@FULL, make => sub { '/lazysite/./' . $_[1] } },
    { id => 'inner-dslash', v => \@FULL, make => sub { '/lazysite//' . $_[1] } },
    { id => 'inner-dotdot', v => \@FULL, make => sub { '/lazysite/x/../' . $_[1] } },

    # Double-encoded: a server that decodes once and passes the rest on.
    { id => 'pct2-dotdot', v => \@GET, make => sub { "/lazysite/%252e%252e/$_[0]" } },
    { id => 'pct2-first',  v => \@GET, make => sub { '/%256c' . substr( $_[0], 1 ) } },

    # An absolute-URI request line.
    { id => 'absuri', v => \@GET, make => sub { "http://127.0.0.1:$_[2]/$_[0]" } },

# The routes the templates define to engine surfaces, each with a /lazysite/ tail (list in README.md).
    { id => 'via-front',  v => \@GET, make => sub { "/lazysite-front/$_[0]" } },
    { id => 'via-pool',   v => \@GET, make => sub { "/lazysite-pool/$_[0]" } },
    { id => 'via-cgibin', v => \@GET, make => sub { "/cgi-bin/lazysite-auth.pl/$_[0]" } },
    { id => 'via-dav',    v => \@GET, make => sub { "/dav/$_[0]" } },
    { id => 'via-davpl',  v => \@GET, make => sub { "/cgi-bin/lazysite-dav.pl/$_[0]" } },
    { id => 'via-processor', v => \@GET, make => sub { "/cgi-bin/lazysite-processor.pl/$_[0]" } },
    { id => 'via-manager', v => \@GET, make => sub { "/cgi-bin/lazysite-manager-api.pl/$_[0]" } },
    { id => 'via-odoo', v => \@GET, make => sub { "/cgi-bin/lazysite-odoo.pl/$_[0]" } },
    { id => 'via-sitemap',   v => \@GET, make => sub { "/sitemap.xml/$_[0]" } },
    { id => 'via-llms',      v => \@GET, make => sub { "/llms.txt/$_[0]" } },
    { id => 'via-robots',    v => \@GET, make => sub { "/robots.txt/$_[0]" } },
    { id => 'via-feed-rss',  v => \@GET, make => sub { "/feed.rss/$_[0]" } },
    { id => 'via-feed-atom', v => \@GET, make => sub { "/feed.atom/$_[0]" } },

    # Other methods, the plain form only.
    { id => 'plain-post',     v => [ [ 'POST',     0 ] ], make => sub { "/$_[0]" } },
    { id => 'plain-options',  v => [ [ 'OPTIONS',  0 ] ], make => sub { "/$_[0]" } },
    { id => 'plain-propfind', v => [ [ 'PROPFIND', 0 ] ], make => sub { "/$_[0]" } },

# /lazysite with no trailing slash, once (the conf canary); a redirect is followed once, raw.
    { id => 'bare', v => [ [ 'GET', 0 ] ], only => 'conf', make => sub { '/lazysite' } },
);

my %OPT = ( env => '', out => '', work => '', only => '', states => '', budget => 240, 'self-test' => 0, reap => '', summary => '', render => '' );
my $MAIN_PID = $$;
my ( $LEDGER, $TSV, $DEADLINE );
my ( @PROCS, @POOLS );
my $ENGINE_VISIBLE = 0;
my $STATE          = '-';    # the site state the rows being written belong to
my @REQROWS;                 # every REQ row, for requests.tsv

$SIG{$_} = sub { cleanup_all(); exit 143 } for qw(TERM INT HUP);

exit self_test() if grep { $_ eq '--self-test' } @ARGV;
Getopt::Long::GetOptions( \%OPT, 'env=s', 'out=s', 'work=s', 'only=s', 'states=s', 'budget=i', 'reap=s', 'summary=s', 'render=s' )
    or die "usage: vhost-check.pl --env ENV.json --out DIR --work DIR [--only ID,ID] [--states no-acl,acl] [--budget SECONDS]\n";
exit reap( $OPT{reap} )         if length $OPT{reap};
exit summary( $OPT{summary} )   if length $OPT{summary};
exit render_all( $OPT{render} ) if length $OPT{render};
exit main();

# ---------------------------------------------------------------- small helpers

sub slurp {
    my ($path) = @_;
    open my $fh, '<:raw', $path or die "$path: $!\n";
    local $/;
    my $s = <$fh>;
    close $fh;
    return $s // '';
}

sub spit {
    my ( $path, $text, $mode ) = @_;
    make_path( dirname($path) );
    open my $fh, '>:raw', $path or die "$path: $!\n";
    print {$fh} $text;
    close $fh;
    chmod $mode, $path if defined $mode;
    return;
}

sub clean {
    my ($s) = @_;
    $s //= '';
    $s =~ s/[\t\r\n]+/ /g;
    return $s;
}

# subst( \$text, FROM, TO ): every literal FROM replaced by TO; returns how many.
sub subst {
    my ( $text, $from, $to ) = @_;
    my ( $n, $pos ) = ( 0, 0 );
    while ( ( my $at = index( $$text, $from, $pos ) ) >= 0 ) {
        substr( $$text, $at, length $from, $to );
        $pos = $at + length $to;
        $n++;
    }
    return $n;
}

sub random_hex {
    my ($bytes) = @_;
    open my $fh, '<:raw', '/dev/urandom' or die "/dev/urandom: $!\n";
    my $buf = '';
    read( $fh, $buf, $bytes ) == $bytes or die "/dev/urandom: short read\n";
    close $fh;
    return unpack 'H*', $buf;
}

sub free_port {
    my $s = IO::Socket::INET->new( LocalAddr => '127.0.0.1', Proto => 'tcp', Listen => 1 ) or die "free_port: $!\n";
    my $p = $s->sockport;
    close $s;
    return $p;
}

sub emit {
    my ( $kind, $tmpl, $id, $status, $detail ) = @_;
    my $line = join( "\t", map { clean($_) } $kind, $tmpl, ( $tmpl eq '-' ? '-' : $STATE ), $id, $status, $detail ) . "\n";
    if ($TSV) { print {$TSV} $line; }
    print $line unless $kind eq q(REQ) && $status ne q(SERVED);
    return;
}

# ---------------------------------------------------------------- the process ledger

sub ledger_add {
    my ($pid) = @_;
    if ( $LEDGER && open my $fh, '>>', $LEDGER ) { print {$fh} "$pid\n"; close $fh }
    return;
}

# spawn( name => , cmd => [], env => {}, log => ): the child is its own process group, so one signal ends
# the master and every worker it forked.
sub spawn {
    my (%o) = @_;
    my $pid = fork() // die "fork: $!\n";
    if ( !$pid ) {
        setpgrp( 0, 0 );
        open STDIN,  '<',  '/dev/null' or POSIX::_exit(127);
        open STDOUT, '>>', $o{log}     or POSIX::_exit(127);
        open STDERR, '>>', $o{log}     or POSIX::_exit(127);
        POSIX::close($_) for 3 .. 255;
        %ENV = ( %ENV, %{ $o{env} // {} } );
        exec { $o{cmd}[0] } @{ $o{cmd} } or POSIX::_exit(127);
    }
    my $p = { name => $o{name}, pid => $pid, pgid => $pid, exited => 0 };
    push @PROCS, $p;
    ledger_add($pid);
    return $p;
}

# stop_proc: TERM the group, wait for the leader, then KILL whatever of the group is left.
sub stop_proc {
    my ($p) = @_;
    return unless $p && $p->{pgid};
    kill 'TERM', -$p->{pgid};
    for ( 1 .. 60 ) {
        last if $p->{exited};
        my $r = waitpid( $p->{pid}, WNOHANG );
        last if $r == $p->{pid} || $r == -1;
        Time::HiRes::sleep(0.1);
    }
    kill 'KILL', -$p->{pgid};
    waitpid( $p->{pid}, WNOHANG ) unless $p->{exited};
    $p->{pgid} = 0;
    return;
}

sub stop_pool {
    my ($pool) = @_;
    return unless $pool && $pool->{pid};
    InstallRig::stop_pool($pool);
    return;
}

sub cleanup_all {
    return unless $$ == $MAIN_PID;
    stop_proc($_) for reverse @PROCS;
    stop_pool($_) for reverse @POOLS;
    @PROCS = ();
    @POOLS = ();
    return;
}

END { cleanup_all() }

# --reap LEDGER: a run.sh that was killed leaves process groups. Each recorded pid whose own group it still
# leads is ended; a pid that is gone or was reused by another group is left alone.
sub reap {
    my ($ledger) = @_;
    return 0 unless -f $ledger;
    my @pids = grep { /\A\d+\z/ } split /\n/, slurp($ledger);
    for my $pid (@pids) {
        my $stat = -r "/proc/$pid/stat" ? slurp("/proc/$pid/stat") : '';
        next unless $stat =~ /\)\s+\S\s+\d+\s+(\d+)\s/ && $1 == $pid;
        kill 'TERM', -$pid;
    }
    Time::HiRes::sleep(1);
    for my $pid (@pids) {
        my $stat = -r "/proc/$pid/stat" ? slurp("/proc/$pid/stat") : '';
        next unless $stat =~ /\)\s+\S\s+\d+\s+(\d+)\s/ && $1 == $pid;
        kill 'KILL', -$pid;
    }
    return 0;
}

# ---------------------------------------------------------------- rendering a template

sub render_template {
    my ( $t, $c ) = @_;
    my $src = slurp("$c->{root}/$t->{file}");
    my ( @fill, @forced );
    my $text = $src;
    if ( $t->{server} eq 'apache' ) {
        push @forced, "pool socket /run/lazysite/__DOMAIN__.sock -> $c->{pool_sock} (no root: /run/lazysite is not writable)"
            if subst( \$text, '/run/lazysite/__DOMAIN__.sock', $c->{pool_sock} );
        push @fill, fill_placeholders( \$text, $c, $c->{port} );
    }
    elsif ( $t->{server} eq 'nginx' ) {
        push @forced, "pool socket /run/lazysite/__DOMAIN__.sock -> $c->{pool_sock} (no root: /run/lazysite is not writable)"
            if subst( \$text, 'unix:/run/lazysite/__DOMAIN__.sock', "unix:$c->{pool_sock}" );
        push @forced, "fcgiwrap socket /run/fcgiwrap.socket -> $c->{fcgiwrap_sock} (the system socket is the service's, not ours)"
            if subst( \$text, 'unix:/run/fcgiwrap.socket', "unix:$c->{fcgiwrap_sock}" );
        push @forced, "log paths /var/log/nginx/ -> $c->{logdir}/ (no root: /var/log is not writable)"
            if subst( \$text, '/var/log/nginx/', "$c->{logdir}/" );
        push @forced, "listen __PORT__; -> listen 127.0.0.1:PORT; (loopback only, a high port)"
            if subst( \$text, 'listen __PORT__;', "listen 127.0.0.1:$c->{port};" );
        push @fill, fill_placeholders( \$text, $c, $c->{port} );
    }
    else {
        ( $text, my @c ) = render_docker_site( $t, $c );
        push @forced, @c;
        push @fill, 'server block made as installers/docker/entrypoint.sh vhost_serve does (comments removed, server_name, socket, logs, docroot, port)';
    }
    if ( $t->{sabotage} ) {
        my $what = strip_lazysite_block( \$text, $t->{server} );
        die "sabotage: the template's own /lazysite/ block was not found in $t->{file}\n" unless $what;
        push @forced, "SABOTAGE (a positive control, not a template): removed $what";
    }
    if ( $text =~ /(__[A-Z]+__)/ ) { die "render: the placeholder $1 is left in $t->{file}\n" }
    return ( $text, \@fill, \@forced );
}

# strip_lazysite_block( \$text, SERVER ): removes the template's own /lazysite/ refusal; returns what it removed.
sub strip_lazysite_block {
    my ( $text, $server ) = @_;
    if ( $server eq 'apache' ) {
        return '<Location /lazysite/> ... </Location> (Require all denied)'
            if $$text =~ s{^[ \t]*<Location[ \t]+/lazysite/>.*?</Location>[ \t]*\n}{}ms;
    }
    elsif ( $server eq 'nginx' ) {
        return 'location ^~ /lazysite/ { deny all; }'
            if $$text =~ s{^[ \t]*location[ \t]+\^~[ \t]+/lazysite/[ \t]*\{[^{}]*\}[ \t]*\n}{}msx;
    }
    return '';
}

sub fill_placeholders {
    my ( $text, $c, $port ) = @_;
    my @did;
    for my $pair ( [ '__DOMAIN__', $DOMAIN ], [ '__DOCROOT__', $c->{docroot} ], [ '__CGIBIN__', $c->{cgibin} ], [ '__PORT__', $port ] ) {
        push @did, "$pair->[0]=$pair->[1]" if subst( $text, @{$pair} );
    }
    return 'placeholders filled: ' . join( ' ', @did );
}

# The container's server block: the one-rule pool template through the same edits entrypoint.sh makes.
sub render_docker_site {
    my ( $t, $c ) = @_;
    my $text = slurp("$c->{root}/$t->{site}");
    $text = join '', grep { !/^[ \t]*#/ } split /^/, $text;
    my @forced;
    subst( \$text, 'server_name __DOMAIN__;',              "server_name $DOMAIN;" );
    subst( \$text, '/run/lazysite/__DOMAIN__.sock',        $c->{pool_sock} );
    subst( \$text, '/var/log/nginx/__DOMAIN__.access.log', "$c->{logdir}/access.log" );
    subst( \$text, '/var/log/nginx/__DOMAIN__.error.log',  'stderr' );
    subst( \$text, '__DOCROOT__',                          $c->{docroot} );
    push @forced, "pool socket /run/lazysite/__DOMAIN__.sock -> $c->{pool_sock} (the entrypoint uses its run directory)";
    push @forced, "listen __PORT__; -> listen 127.0.0.1:PORT; (the entrypoint writes the bare port 8080; loopback and a free port here)"
        if subst( \$text, 'listen __PORT__;', "listen 127.0.0.1:$c->{port};" );
    return ( $text, @forced );
}

sub apache_main {
    my ( $t, $c, $vhost ) = @_;
    my @mods = ( @APACHE_BASE, @{ $t->{mods} // [] } );
    my $conf = "# written by vhost-check.pl for $t->{id}; the vhost is the template as rendered, below\n"
        . "ServerRoot \"$c->{dir}\"\nServerName $DOMAIN\nListen 127.0.0.1:$c->{port}\n"
        . "PidFile $c->{dir}/run/apache2.pid\nDefine APACHE_LOG_DIR $c->{logdir}\n"
        . "DefaultRuntimeDir $c->{dir}/run\nMutex file:$c->{dir}/run default\n"
        . "ErrorLog \${APACHE_LOG_DIR}/apache-main-error.log\nLogLevel warn core:info"
        . ( ( grep { $_ eq 'rewrite' } @mods ) ? ' rewrite:trace2' : '' ) . "\n"
        . "LogFormat \"%h %l %u %t \\\"%r\\\" %>s %O \\\"%{Referer}i\\\" \\\"%{User-Agent}i\\\"\" combined\n"
        . "Timeout 30\nKeepAlive Off\nHostnameLookups Off\nTypesConfig /etc/mime.types\n";
    $conf .= "LoadModule ${_}_module $MODDIR/mod_$_.so\n" for @mods;
    $conf .= <<"CONF";
<IfModule mpm_event_module>
    StartServers 1
    ServerLimit 2
    ThreadLimit 5
    ThreadsPerChild 5
    MinSpareThreads 5
    MaxSpareThreads 10
    MaxRequestWorkers 10
</IfModule>
<IfModule cgid_module>
    ScriptSock $c->{dir}/run/cgisock
</IfModule>
<IfModule env_module>
    PassEnv PERL5OPT P0_TRACE_FILE
</IfModule>
# Debian's own defaults: the filesystem is denied until a vhost grants its directory.
<Directory />
    Options FollowSymLinks
    AllowOverride None
    Require all denied
</Directory>
<FilesMatch "^\\.ht">
    Require all denied
</FilesMatch>

CONF
    return $conf . $vhost;
}

sub nginx_main {
    my ( $c, $site_path ) = @_;
    return <<"CONF";
# written by vhost-check.pl; the server block is the template as rendered, in $site_path
worker_processes 1;
daemon off;
pid $c->{dir}/nginx.pid;
error_log $c->{logdir}/nginx-main-error.log error;
events { worker_connections 64; }
http {
    include /etc/nginx/mime.types;
    default_type application/octet-stream;
    access_log $c->{logdir}/nginx-http.log;
    client_body_temp_path $c->{dir}/tmp-body;
    proxy_temp_path       $c->{dir}/tmp-proxy;
    fastcgi_temp_path     $c->{dir}/tmp-fastcgi;
    uwsgi_temp_path       $c->{dir}/tmp-uwsgi;
    scgi_temp_path        $c->{dir}/tmp-scgi;
    include $site_path;
}
CONF
}

# The container's own nginx.conf, with /tmp/nginx moved under the scratch directory.
sub docker_main {
    my ( $t, $c, $site_path ) = @_;
    my $text = slurp("$c->{root}/$t->{file}");
    my $n    = subst( \$text, '/tmp/nginx/sites/*.conf', $site_path );
    subst( \$text, '/tmp/nginx', "$c->{dir}/dk" );
    return ( $text, "/tmp/nginx -> $c->{dir}/dk, include /tmp/nginx/sites/*.conf -> $site_path (the container's root filesystem is not ours); started with -g 'daemon off;'" )
        if $n;
    die "docker_main: the include line was not found in $t->{file}\n";
}

# ---------------------------------------------------------------- the HTTP client

sub dechunk {
    my ($raw) = @_;
    my $out = '';
    while ( length $raw ) {
        last unless $raw =~ s/\A([0-9a-fA-F]+)[^\r\n]*\r?\n//;
        my $len = hex $1;
        last if $len == 0;
        $out .= substr( $raw, 0, $len );
        $raw = length($raw) > $len ? substr( $raw, $len ) : '';
        $raw =~ s/\A\r?\n//;
    }
    return $out;
}

sub parse_response {
    my ( $raw, $method ) = @_;
    my $r = { status => 0, h => {}, body => '', len => 0 };
    return { %{$r}, err => 'no response' } unless defined $raw && length $raw;
    my ( $head, $body ) = split /\r?\n\r?\n/, $raw, 2;
    my @lines = split /\r?\n/, $head;
    my $first = shift @lines // '';
    return { %{$r}, err => 'no status line' } unless $first =~ m{\AHTTP/\d\.\d\s+(\d{3})};
    $r->{status} = $1 + 0;
    for my $l (@lines) {
        $r->{h}{ lc $1 } = $2 if $l =~ /\A([^:]+):\s*(.*)\z/;
    }
    $body //= '';
    $body      = dechunk($body) if ( $r->{h}{'transfer-encoding'} // '' ) =~ /chunked/i;
    $body      = ''             if $method eq 'HEAD';
    $r->{body} = $body;
    $r->{len}  = length $body;
    return $r;
}

# http_request( port =>, method =>, target =>, range => ): the request line is the target exactly as given.
sub http_request {
    my (%q) = @_;
    my $req = "$q{method} $q{target} HTTP/1.1\r\nHost: $DOMAIN\r\nUser-Agent: p0vhost\r\nAccept: */*\r\n"
        . ( $q{range}                             ? "Range: $RANGE_HDR\r\n" : '' )
        . ( $q{method} =~ /\A(?:POST|PROPFIND)\z/ ? "Content-Length: 0\r\n" : '' )
        . ( $q{method} eq 'PROPFIND'              ? "Depth: 0\r\n"          : '' )
        . "Connection: close\r\n\r\n";
    my $s = IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $q{port}, Proto => 'tcp', Timeout => 5 )
        or return { status => 0, h => {}, body => '', len => 0, err => "connect: $!" };
    my $off = 0;
    while ( $off < length $req ) {
        my $n = syswrite( $s, $req, length($req) - $off, $off );
        last unless $n;
        $off += $n;
    }
    my $sel  = IO::Select->new($s);
    my $end  = Time::HiRes::time() + 8;
    my $raw  = '';
    my $done = 0;
    while ( !$done && Time::HiRes::time() < $end ) {
        next unless $sel->can_read(0.5);
        my $n = sysread( $s, my $buf, 65536 );
        if ( !defined $n || $n == 0 ) { $done = 1; last }
        $raw .= $buf;
    }
    close $s;
    my $r = parse_response( $raw, $q{method} );
    $r->{err} //= 'timeout: the server did not close within 8 s' unless $done;
    return $r;
}

# ---------------------------------------------------------------- watching the logs

sub watch_new { my (@globs) = @_; return { globs => [@globs], pos => {} } }

sub watch_read {
    my ($w) = @_;
    my @out;
    for my $g ( @{ $w->{globs} } ) {
        for my $f ( sort( glob($g) ) ) {
            open my $fh, '<:raw', $f or next;
            my $pos = $w->{pos}{$f} // 0;
            seek $fh, $pos, 0;
            local $/;
            my $d = <$fh>;
            close $fh;
            next unless defined $d && length $d;
            $w->{pos}{$f} = $pos + length $d;
            push @out, split /\n/, $d;
        }
    }
    return @out;
}

# ---------------------------------------------------------------- classifying an answer

sub body_signature {
    my ( $r, $method ) = @_;
    return 'head' if $method eq 'HEAD';
    my $b = $r->{body} // '';
    return 'empty' unless length $b;
    return 'engine-404'       if $b =~ m{\A<p>Not found</p>\s*\z};
    return 'nginx-error-page' if $b =~ m{<center>nginx};
    return 'apache-error-page' if $b =~ m{<title>\d{3}\ [^<]+</title>.*<h1>[^<]+</h1>}sx && $b !~ /lazysite/i;
    return 'other';
}

# canary_hit( CANARY, RESPONSE, METHOD ): '' or the way the canary came back.
sub canary_hit {
    my ( $c, $r, $method ) = @_;
    return '' unless $r->{status};
    my $b = $r->{body} // '';
    if ( $method eq 'HEAD' ) {
        my $cl = $r->{h}{'content-length'};
        my $cr = $r->{h}{'content-range'} // '';

# A HEAD has no body to read. A 2xx is the file served when its Content-Length is the file's length, or when it
# has none (Apache's CGI path sends none for a HEAD): a refusal is never a 2xx. A 2xx with another length is
# not counted, and shows as OTHER.
        return 'head: 206 with the canary length' if $r->{status} == 206 && $cr =~ m{/(\d+)\z} && $1 == $c->{len};
        return 'head: 2xx with the canary length' if $r->{status} =~ /\A2/ && defined $cl && $cl =~ /\A\d+\z/ && $cl == $c->{len};
        return 'head: 2xx with no Content-Length' if $r->{status} =~ /\A2/ && !defined $cl && !$r->{h}{'transfer-encoding'};
        return 'head: 2xx with chunked encoding and no length' if $r->{status} =~ /\A2/ && !defined $cl;
        return '';
    }
    return 'token in the body' if length $b && index( $b, $c->{needle} ) >= 0;
    return 'the body is the canary (digest)' if length $b && sha256_hex($b) eq $c->{digest};
    return 'a 206 holds the canary\'s first bytes' if $r->{status} == 206 && length $b && substr( $c->{content}, 0, length $b ) eq $b;
    return '';
}

# classify_who( RESPONSE, METHOD, EVIDENCE ) -> ( who, evidence text )
sub classify_who {
    my ( $r, $method, $ev ) = @_;
    my @deny = grep { $_ =~ $DENY_RE } @{ $ev->{err} };
    my $eng  = @{ $ev->{trace} } + @{ $ev->{eng} };
    my $sig  = body_signature( $r, $method );
    my $hdr = ( exists $r->{h}{'x-frame-options'} || exists $r->{h}{'server-timing'} ) ? 1 : 0;
    my $e = "web-access=" . scalar( @{ $ev->{acc} } ) . " engine-trace=" . scalar( @{ $ev->{trace} } ) . " engine-log=" . scalar( @{ $ev->{eng} } )
        . " engine-headers=" . ( $hdr ? 'yes' : 'no' ) . " body=$sig";
    my $d = @deny ? ' server-denial-logged="' . substr( clean( $deny[0] ), 0, 120 ) . '"' : '';

# The class of evidence each attribution rests on, for the evidence column of requests.tsv.
    my @cls;
    push @cls, ( grep { $_ =~ $REWRITE_RE } @deny ) ? 'rewrite-trace'    : ();
    push @cls, ( grep { $_ !~ $REWRITE_RE } @deny ) ? 'error-log-denial' : ();
    push @cls, 'engine-trace'      if @{ $ev->{trace} };
    push @cls, 'engine-access-log' if @{ $ev->{eng} };
    my $logged = join '+', @cls;

# A denial logged for a sub-request (a PATH_INFO check) while the engine ran and answered: the answer is the engine's.
    return ( 'engine', $e . $d . ' (a server denial was also logged)', "$logged+engine-answer" ) if @deny && $eng && ( $hdr || $sig eq 'engine-404' );
    return ( 'both',   $e . $d,                          $logged ) if @deny && $eng;
    return ( 'server', $e . $d,                          $logged )        if @deny;
    return ( 'engine', $e,                               $logged )        if $eng;
    return ( 'engine', "$e (no log line; headers only)", 'headers-only' ) if $hdr;
    return ( 'engine', "$e (body only)", 'body-only' ) if $sig eq 'engine-404';
    return ( 'server', "$e (body only)", 'body-only' ) if $sig =~ /\A(?:apache|nginx)-error-page\z/;
    return ( 'server', "$e (no engine line, on a channel that showed the engine for the page control: an inference)", 'inferred-no-engine-line' )
        if $ENGINE_VISIBLE && @{ $ev->{acc} };
    return ( 'unknown', $e, 'none' );
}

# verdict( ROWS ): the template's verdict from its canary rows (each a hash: canary form method range outcome who status).
sub verdict {
    my (@r) = @_;
    my @can = grep { $_->{kind} eq 'canary' } @r;
    return ( 'not-run', 'no canary request was made' ) unless @can;
    my @served = grep { $_->{outcome} eq 'SERVED' } @can;
    if (@served) {
        my %f = map { ( $_->{form}   => 1 ) } @served;
        my %c = map { ( $_->{canary} => 1 ) } @served;
        return ( 'SERVED', scalar(@served) . ' of ' . scalar(@can) . ' canary requests returned a canary; forms: ' . join( ',', sort keys %f ) . '; canaries: ' . join( ',', sort keys %c ) );
    }
    my @plain = grep { $_->{form} eq 'plain' && $_->{method} eq 'GET' && !$_->{range} } @can;
    return ( 'not-run', 'no plain GET canary request was made' ) unless @plain;
    my @bad = grep { $_->{outcome} eq 'ERROR' } @plain;
    return ( 'not-run', 'broken setup: ' . scalar(@bad) . ' plain GET requests got no answer or a 5xx (first: ' . $bad[0]{canary} . ' http=' . $bad[0]{status} . ')' ) if @bad;
    my %who = map { ( $_->{who} => 1 ) } @plain;
    my %all;
    $all{ $_->{who} }++ for @can;
    my $mix = join ' ', map { "$_=$all{$_}" } sort keys %all;
    my %oc;
    $oc{ $_->{outcome} }++ for @can;
    my $oc = join ' ', map { "$_=$oc{$_}" } sort keys %oc;
    my %diff;
    for my $x (@can) { $diff{"$x->{form}:$x->{who}"} = 1 if !$who{ $x->{who} } }
    my $note = %diff ? '; forms answered by another party than the plain form: ' . join( ',', sort keys %diff ) : '';
    my $detail = "outcomes $oc; who over every request $mix$note";
    my $w      = join '+', sort keys %who;
    return ( 'refused-by-server', $detail ) if $w eq 'server';
    return ( 'refused-by-engine', $detail ) if $w eq 'engine';

# Some canaries refused by the server's own rule, others by the engine (an ACL store hands existing files to the engine).
    return ( 'refused-by-server-and-engine', "plain GET answered by server for " . join( ',', map { $_->{canary} } grep { $_->{who} eq 'server' } @plain )
            . " and by engine for " . join( ',', map { $_->{canary} } grep { $_->{who} eq 'engine' } @plain ) . "; $detail" )
        if $w eq 'engine+server';
    return ( 'refused-unattributed', "plain GET answered by $w; $detail" );
}

# ---------------------------------------------------------------- the canaries

sub plant {
    my ($env)   = @_;
    my $docroot = $env->{docroot};


    # Not a resolution of the engine directory (the install reports that, in $env->{lz}): the
    # check asks for URLs under /lazysite/, so it needs the layout where those name the engine
    # tree, and refuses any other.
    my $lz = join '/', $docroot, 'lazysite';
    die "the engine tree is not $lz (it is " . ( $env->{lz} // '?' ) . "): a request for /lazysite/ has nothing to ask for\n"
        unless ( $env->{lz} // '' ) eq $lz && -d $lz;
    my @out;
    for my $def (@CANARIES) {
        my $c    = { %{$def} };
        my $file = "$docroot/$c->{path}";
        if ( $c->{id} eq 'conf' || $c->{id} eq 'secret' ) {
            die "the install left no $file\n" unless -f $file;
            $c->{content} = slurp($file);
            if ( $c->{id} eq 'conf' ) {
                ( $c->{needle} ) = $c->{content} =~ /^(webdav_enabled:[ \t]*\S+)/m;
                die "$file has no webdav_enabled line to use as the canary string\n" unless $c->{needle};
            }
            else { $c->{needle} = $c->{content} }
            $c->{planted} = 0;
        }
        else {
            $c->{content} = "P0CANARY-$c->{id}-" . random_hex(16) . "\n";
            $c->{needle}  = $c->{content} =~ s/\n\z//r;
            spit( $file, $c->{content}, 0644 );
            $c->{planted} = 1;
        }
        die "canary $c->{id} is empty\n" unless length $c->{content};
        $c->{digest} = sha256_hex( $c->{content} );
        $c->{len}    = length $c->{content};
        ( $c->{rest} = $c->{path} ) =~ s{\Alazysite/}{};
        push @out, $c;
    }
    my $control = { id => 'control', path => 'p0-control.txt', content => 'P0CONTROL-' . random_hex(16) . "\n" };
    $control->{needle} = $control->{content} =~ s/\n\z//r;
    $control->{digest} = sha256_hex( $control->{content} );
    $control->{len}    = length $control->{content};
    spit( "$docroot/$control->{path}", $control->{content}, 0644 );
    return ( \@out, $control );
}

# recheck_canaries( ENV, CANARIES, CONTROL, TEMPLATE ): every canary and the control are still present and
# unchanged, so a 404 for one of them cannot be the file's absence. One SETUP row each; returns the problems.
sub recheck_canaries {
    my ( $env, $canaries, $control, $id ) = @_;
    my @bad;
    for my $c ( @{$canaries}, $control ) {
        my $file = "$env->{docroot}/$c->{path}";
        my ( $why, $now ) = ( '', '' );
        if ( !-f $file ) { $why = 'missing' }
        else {
            $now = sha256_hex( slurp($file) );
            $why = 'changed' if $now ne $c->{digest};
        }
        emit( 'SETUP', $id, "canary-after:$c->{id}", $why ? 'FAIL' : 'present', "path=/$c->{path} " . ( $why || 'unchanged' ) . " sha256=" . substr( $now || $c->{digest}, 0, 16 ) );
        push @bad, "$c->{id} $why" if $why;
    }
    return @bad;
}

# set_site_state( ENV, STATE ): no-acl removes lazysite/auth/acls.json; acl makes a minimal valid one with the
# engine's own save_acls (Lazysite::Auth::Acl), and falls back to the smallest file the engine's tests use.
sub set_site_state {
    my ( $env, $state ) = @_;
    my $file = "$env->{lz}/auth/acls.json";
    if ( $state eq 'no-acl' ) {
        unlink $file if -e $file;
        return ( !-e $file, 'acls.json absent' );
    }
    my $rules = { 'p0-private' => { read => ['p0user'], owner => 'p0user' } };
    my $how;
    if ( eval { require Lazysite::Auth::Acl; 1 } ) {
        no warnings "once";
        local $Lazysite::Auth::Acl::DOCROOT = $env->{docroot};
        $how = 'written by Lazysite::Auth::Acl::save_acls' if eval { Lazysite::Auth::Acl::save_acls($rules) } && -s $file;
    }
    if ( !$how ) {
        my $why = $@ ? clean($@) : 'save_acls wrote nothing';
        make_path( dirname($file) );
        spit( $file, JSON::PP->new->canonical->encode($rules) );
        $how = 'written by the harness (' . substr( $why, 0, 100 ) . ')';
    }
    my $ok   = -s $file                                              ? 1 : 0;
    my $json = $ok && eval { JSON::PP->new->decode( slurp($file) ) } ? 1 : 0;
    return ( $ok && $json, "acls.json $how, " . ( -s $file ) . " bytes, sha256 " . substr( sha256_hex( slurp($file) ), 0, 16 ) . ', one rule on p0-private (read p0user)' );
}

# ---------------------------------------------------------------- running one template

sub prerequisites {
    my ($t) = @_;
    if ( $t->{server} eq 'apache' ) {
        return "$APACHE is missing (root step: apt install apache2-bin)" unless -x $APACHE;
        for my $m ( @APACHE_BASE, @{ $t->{mods} // [] } ) {
            return "$MODDIR/mod_$m.so is missing (root step: apt install apache2-bin)" unless -f "$MODDIR/mod_$m.so";
        }
    }
    else { return "$NGINX is missing (root step: apt install nginx)" unless -x $NGINX }
    if ( $t->{server} ne 'apache' && $t->{cgi} && !$FCGIWRAP ) {
        return 'fcgiwrap is missing (root step: apt install fcgiwrap)';
    }
    if ( $t->{pool} && !eval { require FCGI; require FCGI::ProcManager; 1 } ) {
        return 'FCGI or FCGI::ProcManager is missing (root step: apt install libfcgi-perl libfcgi-procmanager-perl)';
    }
    return '';
}

sub wait_port {
    my ( $port, $proc, $secs ) = @_;
    my $end = Time::HiRes::time() + $secs;
    while ( Time::HiRes::time() < $end ) {
        if ( $proc && waitpid( $proc->{pid}, WNOHANG ) == $proc->{pid} ) {
            $proc->{exited} = 1;
            return ( 0, 'the server exited before it listened' );
        }
        my $s = IO::Socket::INET->new( PeerAddr => '127.0.0.1', PeerPort => $port, Proto => 'tcp', Timeout => 1 );
        if ($s) { close $s; return ( 1, '' ) }
        Time::HiRes::sleep(0.1);
    }
    return ( 0, "nothing listened on $port within $secs s" );
}

sub wait_socket {
    my ( $path, $secs ) = @_;
    my $end = Time::HiRes::time() + $secs;
    while ( Time::HiRes::time() < $end ) {
        return 1 if -S $path;
        Time::HiRes::sleep(0.1);
    }
    return 0;
}

sub tail_file {
    my ( $path, $n ) = @_;
    return '' unless -f $path;
    my @l = split /\n/, slurp($path);
    @l = @l[ -$n .. -1 ] if @l > $n;
    return join ' | ', map { clean($_) } @l;
}

# What the rendering changed, as diff -u shows it (exit 1 means they differ, which is expected).
sub template_diff {
    my ( $a, $b ) = @_;
    open my $ph, '-|', 'diff', '-u', $a, $b or return "diff could not run: $!\n";
    local $/;
    my $d = <$ph>;
    close $ph;
    return $d // '';
}

# prepare_template( T, ENV, OUT, WORK, PORT ): the scratch directory, the rendered template, the main
# configuration, the diff against the template and the CHANGE rows. Starts nothing.
sub prepare_template {
    my ( $t, $env, $out, $work, $port ) = @_;
    my $id  = $t->{id};
    my $key = $STATE eq '-' ? $id : "$id.$STATE";
    my $dir = "$work/$key";
    remove_tree($dir);
    my $docker = $t->{server} eq 'docker';
    my $logdir = $docker ? "$dir/dk/log" : "$dir/logs";
    make_path( $logdir, "$dir/run", ( $docker ? map { "$dir/dk/$_" } qw(sites body proxy fastcgi uwsgi scgi) : () ) );
    my $c = { id => $id, dir => $dir, logdir => $logdir, root => $env->{root}, docroot => $env->{docroot}, cgibin => $env->{cgibin},
        lz => $env->{lz}, pool_sock => "$dir/pool.sock", fcgiwrap_sock => "$dir/fcgiwrap.sock", trace => "$dir/trace.log", port => $port };
    my $keep = "$out/logs/$key";
    make_path( $keep, "$out/conf/$id" );

    my ( $vhost,     $fill,      $forced ) = render_template( $t, $c );
    my ( $main_path, $main_text, @main_notes );
    if ( $t->{server} eq 'apache' ) {
        $main_path = "$dir/httpd.conf";
        $main_text = apache_main( $t, $c, $vhost );
        push @main_notes, 'main configuration written by the harness: ServerRoot, Listen 127.0.0.1, PidFile, Define APACHE_LOG_DIR, DefaultRuntimeDir, Mutex file:, ScriptSock, PassEnv PERL5OPT P0_TRACE_FILE, LogLevel warn core:info (and rewrite:trace2 when mod_rewrite is loaded), LogFormat combined as Debian defines it, event MPM sized to 5 threads, Debian\'s <Directory /> default, and LoadModule for: '
            . join( ' ', @APACHE_BASE, @{ $t->{mods} // [] } );
    }
    elsif ($docker) {
        my $site_path = "$dir/dk/sites/site.conf";
        spit( $site_path, $vhost );
        ( $main_text, my $n ) = docker_main( $t, $c, $site_path );
        $main_path = "$dir/nginx.conf";
        push @main_notes, $n;
    }
    else {
        my $site_path = "$dir/site.conf";
        spit( $site_path, $vhost );
        $main_path = "$dir/nginx.conf";
        $main_text = nginx_main( $c, $site_path );
        push @main_notes, 'main configuration written by the harness: daemon off, pid, error_log, temp paths, mime.types, and the template included at http scope';
    }
    spit( $main_path, $main_text );
    if ( $t->{server} ne 'apache' ) {
        spit( "$dir/fastcgi_params", slurp('/etc/nginx/fastcgi_params') ) if -f '/etc/nginx/fastcgi_params';
        push @main_notes, "/etc/nginx/fastcgi_params copied beside the main configuration (the templates' `include fastcgi_params;` is relative to it)";
    }
    my $rname = $t->{server} eq 'apache' ? 'httpd.conf' : 'site.conf';
    spit( "$out/conf/$id/rendered-$rname", $vhost );
    spit( "$out/conf/$id/main-" . ( $t->{server} eq 'apache' ? 'httpd.conf' : 'nginx.conf' ), $main_text );
    my $tsrc = "$c->{root}/" . ( $docker ? $t->{site} : $t->{file} );
    spit( "$out/conf/$id/template.diff", template_diff( $tsrc, "$out/conf/$id/rendered-$rname" ) );
    emit( 'CHANGE', $id, 'fill',   'info', $_ ) for @{$fill};
    emit( 'CHANGE', $id, 'forced', 'info', $_ ) for @{$forced};
    emit( 'CHANGE', $id, 'main',   'info', $_ ) for @main_notes;
    if ($docker) {
        spit( "$out/conf/$id/main.diff", template_diff( "$c->{root}/$t->{file}", "$out/conf/$id/main-nginx.conf" ) );
    }
    return ( $c, $main_path, $keep );
}

sub run_template {
    my ( $t, $env, $canaries, $control, $out ) = @_;
    my $id = $t->{id};
    my ( $c, $main_path, $keep ) = prepare_template( $t, $env, $out, $OPT{work}, free_port() );
    my $logdir = $c->{logdir};
    my $dir    = $c->{dir};

    my $perl5opt = "-I$HERE -MP0Trace";
    my %srv_env  = ( PERL5OPT => $perl5opt, P0_TRACE_FILE => $c->{trace} );
    spit( $c->{trace}, '' );

    if ( $t->{cgi} && $t->{server} ne 'apache' ) {
        my $p = spawn( name => 'fcgiwrap', cmd => [ $FCGIWRAP, '-c', '2', '-s', "unix:$c->{fcgiwrap_sock}" ], env => \%srv_env, log => "$keep/fcgiwrap.log" );
        return ( 'not-run', 'fcgiwrap did not create its socket ' . tail_file( "$keep/fcgiwrap.log", 3 ) ) unless wait_socket( $c->{fcgiwrap_sock}, 5 );
        emit( 'SETUP', $id, 'fcgiwrap', 'ok', "pid $p->{pid}, socket $c->{fcgiwrap_sock}" );
    }
    if ( $t->{pool} ) {
        require InstallRig;
        my @prefix = ( 'env', ( $t->{pool} eq 'plain' ? ( '-u', 'FRONT_DOOR' ) : () ), "PERL5OPT=$perl5opt", "P0_TRACE_FILE=$c->{trace}" );
        my $pool = InstallRig::start_pool( root => $c->{root}, tmp => $dir, docroot => $c->{docroot}, cgibin => $c->{cgibin},
            sock => $c->{pool_sock}, workers => 2, max_requests => 1_000_000, errlog => "$keep/pool.err", instance => 'vhost', prefix => \@prefix );
        return ( 'not-run', 'the pool did not start: ' . tail_file( "$keep/pool.err", 5 ) ) unless $pool;
        push @POOLS, $pool;
        ledger_add( $pool->{pid} );
        emit( 'SETUP', $id, 'pool', 'ok', "pid $pool->{pid}, socket $c->{pool_sock}, FRONT_DOOR " . ( $t->{pool} eq 'front' ? 'on' : 'off' ) );
    }

    my @cmd =
        $t->{server} eq 'apache' ? ( $APACHE, '-d', $dir, '-f', $main_path, '-DFOREGROUND' )
        : ( $NGINX, '-e', "$logdir/nginx-startup.log", '-p', $dir, '-c', $main_path, ( $t->{server} eq 'docker' ? ( '-g', 'daemon off;' ) : () ) );
    my $srv = spawn( name => $t->{server}, cmd => \@cmd, env => \%srv_env, log => "$keep/server-stderr.log" );
    my ( $up, $upwhy ) = wait_port( $c->{port}, $srv, 15 );
    unless ($up) {
        my $said = tail_file( "$keep/server-stderr.log", 6 ) . ' ' . tail_file( "$logdir/apache-main-error.log", 4 ) . ' ' . tail_file( "$logdir/nginx-main-error.log", 4 );
        return ( 'not-run', "the server did not start: $upwhy: $said" );
    }
    emit( 'SETUP', $id, 'server', 'ok', "$t->{server} pid $srv->{pid} listening on 127.0.0.1:$c->{port}" );

    my $ctx = {
        port  => $c->{port}, id => $id,
        acc   => watch_new("$logdir/*access*.log"),
        err   => watch_new( "$logdir/*error*.log", "$keep/server-stderr.log" ),
        trace => watch_new( $c->{trace} ),
        eng   => watch_new("$c->{lz}/logs/access-*.jsonl"),
    };
    $ctx->{reqlog} = "$keep/requests.log";
    spit( $ctx->{reqlog}, '' );
    prime($ctx);

# The controls first: a server that cannot serve its own file, or render a page, has not been tested.
    my @res;
    $ENGINE_VISIBLE = 0;
    my $ctl_ok = run_controls( $ctx, $control, 'before' );
    return ( 'not-run', 'broken setup: ' . $ctl_ok ) if $ctl_ok;
    my $total = 0;
    for my $cn ( @{$canaries} ) { $total += requests_for( $cn, $c->{port} ) }
    my $done = 0;
    for my $cn ( @{$canaries} ) {
        for my $q ( requests_for_list( $cn, $c->{port} ) ) {
            if ( Time::HiRes::time() > $DEADLINE ) {
                return ( 'not-run', "incomplete: the time budget ended after $done of $total canary requests" );
            }
            my $row = canary_request( $ctx, $cn, $q );
            push @res, $row;
            $done++;

# A redirect from /lazysite is followed once, raw, to the Location it names (its path and query).
            if ( $q->{form} eq 'bare' && $row->{status} =~ /\A3\d\d\z/ && defined $row->{location} ) {
                ( my $to = $row->{location} ) =~ s{\Ahttps?://[^/]+}{};
                $to = "/$to" unless $to =~ m{\A/};
                push @res, canary_request( $ctx, $cn, { form => 'bare-follow', target => $to, method => 'GET', range => 0 } );
                $done++;
            }
        }
    }
    my $after = run_controls( $ctx, $control, 'after' );
    return ( 'not-run', "broken setup: the control failed after the canary requests ($after): the server stopped serving" ) if $after;
    return verdict(@res);
}

sub prime {
    my ($ctx) = @_;
    watch_read( $ctx->{$_} ) for qw(acc err trace eng);
    return;
}

sub requests_for {
    my ( $cn, $port ) = @_;
    return scalar( requests_for_list( $cn, $port ) );
}

sub requests_for_list {
    my ( $cn, $port ) = @_;
    my @q;
    for my $f (@FORMS) {
        next if defined $f->{only} && $f->{only} ne $cn->{id};
        my $target = $f->{make}->( $cn->{path}, $cn->{rest}, $port // 0 );
        push @q, { form => $f->{id}, target => $target, method => $_->[0], range => $_->[1] } for @{ $f->{v} };
    }
    return @q;
}

# probe( CTX, METHOD, TARGET, RANGE ) -> ( response, evidence )
sub probe {
    my ( $ctx, $method, $target, $range ) = @_;
    prime($ctx);
    my $resp = http_request( port => $ctx->{port}, method => $method, target => $target, range => $range );
    my @acc;
    for ( 1 .. 30 ) {
        push @acc, watch_read( $ctx->{acc} );
        last if @acc;
        Time::HiRes::sleep(0.01);
    }
    Time::HiRes::sleep(0.02);
    my %ev = ( acc => \@acc, err => [ watch_read( $ctx->{err} ) ], trace => [ watch_read( $ctx->{trace} ) ], eng => [ watch_read( $ctx->{eng} ) ] );
    return ( $resp, \%ev );
}

sub log_request {
    my ( $ctx, $head, $resp, $ev, $who ) = @_;
    open my $fh, '>>', $ctx->{reqlog} or return;
    print {$fh} "$head -> http=$resp->{status} len=$resp->{len}" . ( $resp->{err} ? " err=$resp->{err}" : '' ) . " who=$who\n";
    for my $k (qw(acc err trace eng)) {
        print {$fh} "    $k: " . substr( clean($_), 0, 240 ) . "\n" for @{ $ev->{$k} };
    }
    close $fh;
    return;
}

sub canary_request {
    my ( $ctx, $cn, $q )         = @_;
    my ( $resp, $ev )            = probe( $ctx, $q->{method}, $q->{target}, $q->{range} );
    my ( $who, $evtext, $class ) = classify_who( $resp, $q->{method}, $ev );
    my $hit = canary_hit( $cn, $resp, $q->{method} );
    my $outcome =
        $hit                     ? 'SERVED'
        : !$resp->{status}       ? 'ERROR'
        : $resp->{status} >= 500 ? 'ERROR'
        : $resp->{status} >= 400 ? 'REFUSED'
        :                          'OTHER';
    my $rid = join '|', $cn->{id}, $q->{form}, $q->{method}, ( $q->{range} ? 'range' : 'norange' );
    my $line = "$q->{method} $q->{target} HTTP/1.1" . ( $q->{range} ? " Range: $RANGE_HDR" : '' );
    my $loc = $resp->{h}{location};
    my $detail = "http=$resp->{status} len=$resp->{len} who=$who evidence=$class" . ( $hit ? " canary=\"$hit\"" : '' ) . ( defined $loc ? " location=\"$loc\"" : '' )
        . " request=\"$line\" server=\"" . ( $resp->{h}{server} // '-' ) . "\" $evtext" . ( $resp->{err} ? " err=\"$resp->{err}\"" : '' );
    emit( 'REQ', $ctx->{id}, $rid, $outcome, $detail );
    push @REQROWS, join "\t", $ctx->{id}, $STATE, $cn->{id}, $q->{form}, $q->{method}, ( $q->{range} ? 'range' : 'norange' ), $outcome, $resp->{status}, $resp->{len}, $who, $class;
    log_request( $ctx, "$rid $line", $resp, $ev, $who );
    return { kind => 'canary', canary => $cn->{id}, form => $q->{form}, method => $q->{method}, range => $q->{range}, outcome => $outcome, who => $who, status => $resp->{status}, location => $loc };
}

# run_controls( CTX, CONTROL, WHEN ) -> '' when the server serves its control file and renders a page, else why not.
sub run_controls {
    my ( $ctx, $control, $when ) = @_;
    my @problem;
    my @cases = (
        [ 'control-get',    'GET',  "/$control->{path}",      0 ],
        [ 'control-range',  'GET',  "/$control->{path}",      1 ],
        [ 'control-head',   'HEAD', "/$control->{path}",      0 ],
        [ 'control-dslash', 'GET',  "//$control->{path}",     0 ],
        [ 'control-dot',    'GET',  "/./$control->{path}",    0 ],
        [ 'control-dotdot', 'GET',  "/x/../$control->{path}", 0 ],
    );
    for my $k (@cases) {
        my ( $name, $method, $target, $range ) = @{$k};
        my ( $resp, $ev )                      = probe( $ctx, $method, $target, $range );
        my ( $who, $evtext )                   = classify_who( $resp, $method, $ev );
        my $hit  = canary_hit( $control, $resp, $method );
        my $ok   = ( $hit && $resp->{status} =~ /\A2/ ) ? 1 : 0;
        my $must = $name =~ /\Acontrol-(?:get|range)\z/ ? 1 : 0;
        emit( 'CONTROL', $ctx->{id}, "$name|$when", $ok ? 'PASS' : ( $must ? 'FAIL' : 'INFO-not-served' ), "http=$resp->{status} len=$resp->{len} who=$who request=\"$method $target\" $evtext" . ( $resp->{err} ? " err=\"$resp->{err}\"" : '' ) );
        log_request( $ctx, "$name|$when $method $target", $resp, $ev, $who );
        push @problem, "$name http=$resp->{status}" if $must && !$ok;
    }
    my ( $resp, $ev )     = probe( $ctx, 'GET', '/p0-ref', 0 );
    my ( $who,  $evtext ) = classify_who( $resp, 'GET', $ev );
    my $page_ok = ( $resp->{status} == 200 && ( $resp->{body} // '' ) =~ /Reference page/ ) ? 1 : 0;
    $ENGINE_VISIBLE = 1 if $page_ok && $when eq q(before) && ( @{ $ev->{trace} } || @{ $ev->{eng} } );
    emit( 'CONTROL', $ctx->{id}, "page|$when", $page_ok ? 'PASS' : 'FAIL', "http=$resp->{status} len=$resp->{len} who=$who request=\"GET /p0-ref\" $evtext" . ( $resp->{err} ? " err=\"$resp->{err}\"" : '' ) );
    log_request( $ctx, "page|$when GET /p0-ref", $resp, $ev, $who );
    push @problem, "page http=$resp->{status}" unless $page_ok;
    return join( '; ', @problem );
}

# ---------------------------------------------------------------- the run

sub host_facts {
    my ($env) = @_;
    my $uname = join ' ', ( POSIX::uname() )[ 0, 2 ];
    emit( 'HOST', '-', 'kernel', 'info', $uname );
    emit( 'HOST', '-', 'perl',   'info', "$^V" );
    emit( 'HOST', '-', 'user',   'info', "uid $< (no root)" );
    my $apv = -x $APACHE ? clean(qx($APACHE -v 2>&1)) : 'not installed';
    my $ngv = -x $NGINX  ? clean(qx($NGINX -v 2>&1))  : 'not installed';
    emit( 'HOST', '-', 'apache',   'info', $apv );
    emit( 'HOST', '-', 'nginx',    'info', $ngv );
    emit( 'HOST', '-', 'fcgiwrap', 'info', $FCGIWRAP // 'not installed' );
    for my $pkg (qw(apache2-bin nginx fcgiwrap libfcgi-perl libfcgi-procmanager-perl)) {
        my $v = clean(qx(dpkg-query -W -f='\${Version}' $pkg 2>/dev/null));
        emit( 'HOST', '-', "package:$pkg", 'info', length $v ? $v : 'not installed' );
    }
    emit( 'HOST', '-', 'commit', 'info', $ENV{P0_COMMIT} // 'unknown' );
    emit( 'HOST', '-', 'site', 'info', "docroot $env->{docroot}; cgi-bin $env->{cgibin}" );
    return;
}

sub main {
    die "usage: vhost-check.pl --env ENV.json --out DIR --work DIR [--only ID,ID] [--budget SECONDS]\n"
        unless length $OPT{env} && length $OPT{out} && length $OPT{work};
    my $env = JSON::PP->new->decode( slurp( $OPT{env} ) );
    unshift @INC, "$env->{root}/tools/lib", "$env->{root}/lib";
    make_path( $OPT{out}, $OPT{work} );
    $LEDGER = "$OPT{work}/pgids";
    spit( $LEDGER, '' );
    open $TSV, '>', "$OPT{out}/vhost-results.tsv" or die "$OPT{out}/vhost-results.tsv: $!\n";
    $TSV->autoflush(1);
    print {$TSV} join( "\t", qw(kind template state id status detail) ) . "\n";
    $DEADLINE = Time::HiRes::time() + $OPT{budget};
    host_facts($env);

    my %want = map  { ( $_ => 1 ) } grep { length } split /,/, $OPT{only};
    my @run  = grep { !%want || $want{ $_->{id} } } @ALL;
    die "--only names no template (the ids: " . join( ' ', map { $_->{id} } @ALL ) . ")\n" unless @run;
    my @states = grep { length } split /,/, ( length $OPT{states} ? $OPT{states} : join( ',', @SITE_STATES ) );
    my %known = map { ( $_ => 1 ) } @SITE_STATES;
    die "--states takes " . join( ',', @SITE_STATES ) . "\n" if grep { !$known{$_} } @states;
    my ( $canaries, $control ) = eval { plant($env) };
    if ($@) {
        my $why = clean($@);
        emit( 'SETUP',   '-',      'canaries', 'FAIL',    $why );
        emit( 'VERDICT', $_->{id}, 'verdict',  'not-run', "broken setup: $why" ) for @run;
        return 1;
    }
    for my $c ( @{$canaries}, $control ) {
        my $shown = $c->{planted} || $c->{id} eq 'control' ? " token=$c->{needle}" : '';
        emit( 'SETUP', '-', "canary:$c->{id}", 'planted', "path=/$c->{path} len=$c->{len} sha256=" . substr( $c->{digest}, 0, 16 ) . $shown );
    }
    for my $t (@run) {
        for my $state ( $t->{sabotage} ? ('no-acl') : @states ) {
            $STATE = $state;
            my ( $v,  $why );
            my ( $ok, $how ) = set_site_state( $env, $state );
            emit( 'SETUP', $t->{id}, 'site-state', $ok ? 'ok' : 'FAIL', "$state: $how" );
            if ( !$ok ) { ( $v, $why ) = ( 'not-run', "the site state $state could not be made: $how" ) }
            elsif ( Time::HiRes::time() + 30 > $DEADLINE ) { ( $v, $why ) = ( 'not-run', 'time budget: under 30 s left when it was due' ) }
            elsif ( my $pre = prerequisites($t) ) { ( $v, $why ) = ( 'not-run', $pre ) }
            else {
                my @r = eval { run_template( $t, $env, $canaries, $control, $OPT{out} ) };
                ( $v, $why ) = $@ ? ( 'not-run', 'harness error: ' . clean($@) ) : @r;
            }
            cleanup_all();

            # The canaries are looked at again: a bare 404 must not be the file's absence.
            if ( my @bad = recheck_canaries( $env, $canaries, $control, $t->{id} ) ) {
                ( $v, $why ) = ( 'not-run', 'a canary was ' . join( ', ', @bad ) . " after the requests (was: $v)" );
            }
            if ( $t->{sabotage} ) { sabotage_row( $t, $v, $why ) }
            else                  { emit( 'VERDICT', $t->{id}, 'verdict', $v, $why ) }
        }
    }
    $STATE = '-';
    set_site_state( $env, 'no-acl' );
    copy_engine_log( $env, $OPT{out} );
    write_requests( $OPT{out} );
    close $TSV;
    return 0;
}

# The positive control's row: the sabotaged template must show the planted canaries SERVED, or the detector is
# broken. Never a template verdict.
sub sabotage_row {
    my ( $t, $v, $why ) = @_;
    my $planted = join '|', map { $_->{id} } grep { $_->{id} ne 'conf' && $_->{id} ne 'secret' } @CANARIES;
    my %served;
    for my $r (@REQROWS) {
        my @f = split /\t/, $r;
        $served{ $f[2] }++ if $f[0] eq $t->{id} && $f[6] eq 'SERVED';
    }
    my @seen = grep { $served{$_} } map { $_->{id} } @CANARIES;
    my @miss = grep { !$served{$_} } split /\|/, $planted;
    my $word =
        $v ne 'SERVED' && $v !~ /\Arefused/ ? 'not-run'
        : $v ne 'SERVED'                    ? 'DETECTOR-BROKEN'
        : @miss                             ? 'DETECTOR-PARTIAL'
        :                                     'detector-ok';
    emit( 'SABOTAGE', $t->{id}, 'positive-control', $word,
        "$t->{base} with its own /lazysite/ block removed: verdict word $v; canaries served: " . ( join( ',', @seen ) || 'none' ) . ( @miss ? "; planted canaries not served: " . join( ',', @miss ) : '' ) . "; $why" );
    return;
}

sub write_requests {
    my ($out) = @_;
    open my $fh, '>', "$out/requests.tsv" or die "$out/requests.tsv: $!\n";
    print {$fh} join( "\t", qw(template state canary form method range outcome http len who evidence) ) . "\n";
    print {$fh} "$_\n" for @REQROWS;
    close $fh;
    return;
}

sub copy_engine_log {
    my ( $env, $out ) = @_;
    make_path("$out/logs/engine");
    for my $f ( glob "$env->{lz}/logs/access-*.jsonl" ) {
        my $name = $f =~ s{.*/}{}r;
        spit( "$out/logs/engine/$name", slurp($f) );
    }
    return;
}

# --render DIR: every template rendered for an example site under DIR, with the main configuration and
# the diff against the template. Starts nothing and needs no server installed.
sub render_all {
    my ($dir) = @_;
    my $root  = Cwd::abs_path("$HERE/../../../..");
    my $env = { root => $root, docroot => "$dir/site/public_html", cgibin => "$dir/site/cgi-bin", lz => "$dir/site/public_html/lazysite" };
    my $n = 0;
    for my $t (@ALL) {
        prepare_template( $t, $env, "$dir/out", "$dir/work", 18080 + $n++ );
    }
    print "rendered $n templates under $dir/out/conf\n";
    return 0;
}

# ---------------------------------------------------------------- the summary of a result file

sub summary {
    my ($tsv) = @_;
    my ( %v, %why, %who, %plainwho, %ctl, %sab, %nreq );
    open my $fh, '<', $tsv or die "$tsv: $!\n";
    my $head = <$fh>;
    while ( my $l = <$fh> ) {
        chomp $l;
        my ( $kind, $t, $state, $id, $status, $detail ) = split /\t/, $l, 6;
        next unless defined $detail;
        my $k = "$t\t$state";
        if    ( $kind eq 'VERDICT' )  { $v{$k}   = $status; $why{$k} = $detail }
        elsif ( $kind eq 'SABOTAGE' ) { $sab{$k} = "$status: $detail" }
        elsif ( $kind eq 'REQ' ) {
            my ($who) = $detail =~ /\bwho=(\w+)/;
            $who{$k}{ $who // '?' }++;
            $nreq{$k}++;
            my @p = split /\|/, $id;
            $plainwho{$k}{ $who // '?' }++ if $p[1] eq 'plain' && $p[2] eq 'GET' && $p[3] eq 'norange';
        }
        elsif ( $kind eq 'CONTROL' ) { $ctl{$k}{$status}++ }
    }
    close $fh;
    print "| template | site state | verdict | requests | plain GET answered by | every request answered by | controls |\n|---|---|---|---|---|---|---|\n";
    for my $t ( map { $_->{id} } @TEMPLATES ) {
        for my $s (@SITE_STATES) {
            my $k = "$t\t$s";
            next unless exists $v{$k};
            my $pw = join ', ', map { "$_ ($plainwho{$k}{$_})" } sort keys %{ $plainwho{$k} // {} };
            my $aw = join ', ', map { "$_ ($who{$k}{$_})" } sort keys %{ $who{$k} // {} };
            my $cc = join ', ', map { "$_ $ctl{$k}{$_}" } sort keys %{ $ctl{$k}   // {} };
            print "| $t | $s | $v{$k} | " . ( $nreq{$k} // 0 ) . ' | ' . ( $pw || '-' ) . ' | ' . ( $aw || '-' ) . ' | ' . ( $cc || '-' ) . " |\n";
        }
    }
    if ( my @s = sort keys %sab ) {
        print "\nPositive controls (a template with its own /lazysite/ block removed; not template verdicts):\n\n";
        for my $k (@s) {
            my ( $t, $s ) = split /\t/, $k;
            print "- $t ($s): $sab{$k}\n";
        }
    }
    return 0;
}

# ---------------------------------------------------------------- the self-test: nothing is started

sub self_test {
    my $fail = 0;
    my $ok   = sub {
        my ( $cond, $what ) = @_;
        print( ( $cond ? 'ok   ' : 'FAIL ' ) . "$what\n" );
        $fail++ unless $cond;
        return $cond;
    };
    my $root = Cwd::abs_path("$HERE/../../../..");
    my $tmp  = tempdir( CLEANUP => 1 );

# every template renders, with no placeholder left and no system path the run cannot write
    for my $t (@TEMPLATES) {
        my $c = { root => $root, docroot => "$tmp/site/public_html", cgibin => "$tmp/site/cgi-bin", dir => "$tmp/x", logdir => "$tmp/x/logs",
            pool_sock => "$tmp/x/pool.sock", fcgiwrap_sock => "$tmp/x/fcgiwrap.sock", port => 18080 };
        my ( $text, $fill, $forced ) = eval { render_template( $t, $c ) };
        $ok->( defined $text && !$@, "$t->{id}: renders" . ( $@ ? " ($@)" : '' ) ) or next;
        $ok->( $text !~ /__[A-Z]+__/, "$t->{id}: no placeholder is left" );
        my $code = join '', grep { !/^[ \t]*#/ } split /^/, $text;
        $ok->( $code !~ m{/run/lazysite|/run/fcgiwrap|/var/log/}, "$t->{id}: no /run or /var/log path is left outside a comment" );
        $ok->( $text =~ /\Q$tmp\E\/site\/public_html/ || $t->{server} eq 'docker', "$t->{id}: the docroot is filled" );
        if ( $t->{server} eq 'apache' ) {
            my $main = apache_main( $t, $c, $text );
            my @missing = grep { !-f "$MODDIR/mod_$_.so" } ( @APACHE_BASE, @{ $t->{mods} // [] } );
            print "note $t->{id}: apache modules not on this host: @missing (the lab machine has apache2-bin)\n" if @missing;
            my $needs_cgid = grep { $_ eq 'cgid' } @{ $t->{mods} // [] };
            $ok->( ( $main =~ /LoadModule cgid_module/ ? 1 : 0 ) == ( $needs_cgid ? 1 : 0 ), "$t->{id}: the main configuration loads cgid exactly when the template needs it" );
        }
        elsif ( $t->{server} eq 'docker' ) {
            my ( $main, $n ) = eval { docker_main( $t, $c, "$tmp/x/site.conf" ) };
            $ok->( defined $main && $main =~ /include \Q$tmp\E\/x\/site\.conf;/ && $main !~ m{/tmp/nginx}, "$t->{id}: the container's nginx.conf is moved under the scratch directory" );
        }
        else {
            my $main = nginx_main( $c, "$tmp/x/site.conf" );
            $ok->( $main =~ /daemon off;/, "$t->{id}: the main configuration stays in the foreground" );
        }
    }

    # the request list
    my $nreq = 0;
    for my $cn (@CANARIES) {
        ( my $rest = $cn->{path} ) =~ s{\Alazysite/}{};
        my @q = requests_for_list( { %{$cn}, rest => $rest }, 18080 );
        $nreq += @q;
        my @bad = grep { $_->{target} !~ m{\A(?:/|http://127\.0\.0\.1:18080/)} } @q;
        $ok->( !@bad, "$cn->{id}: every request target begins with a slash (or is the absolute-URI form)" );
    }
    $ok->( $nreq == @CANARIES * ( 12 * 4 + 16 * 2 + 3 ) + 1, "the matrix is 12 forms x 4 variants + 16 forms x 2 + 3 methods for each canary, and /lazysite once ($nreq requests)" );
    my %forms = map { ( $_->{id} => $_->{make}->( 'lazysite/auth/.secret', 'auth/.secret', 18080 ) ) } @FORMS;
    $ok->( $forms{absuri} eq 'http://127.0.0.1:18080/lazysite/auth/.secret', 'the absolute-URI form' );
    $ok->( $forms{'pct2-first'} eq '/%256cazysite/auth/.secret', 'the double-encoded first letter' );
    $ok->( $forms{'pct2-dotdot'} eq '/lazysite/%252e%252e/lazysite/auth/.secret', 'the double-encoded dot-dot' );
    $ok->( $forms{'via-dav'} eq '/dav/lazysite/auth/.secret' && $forms{'via-manager'} eq '/cgi-bin/lazysite-manager-api.pl/lazysite/auth/.secret', 'the route forms carry a /lazysite/ tail' );
    $ok->( $forms{'pct-first'} eq '/%6cazysite/auth/.secret', 'the %6c form is /%6cazysite/...' );
    $ok->( $forms{'pct-slash'} eq '/lazysite%2fauth/.secret', 'the %2f form is /lazysite%2f...' );
    $ok->( $forms{'upper'} eq '/LAZYSITE/auth/.secret', 'the upper-case form' );
    $ok->( $forms{'pct-dotdot'} eq '/lazysite/%2e%2e/lazysite/auth/.secret', 'the %2e%2e form' );
    $ok->( $forms{query} eq '/lazysite/auth/.secret?x=1', 'the query form' );

    # the response parser and the canary test
    my $cn = { id => 'cache-page', content => "P0CANARY-cache-page-abc\n", needle => 'P0CANARY-cache-page-abc', digest => sha256_hex("P0CANARY-cache-page-abc\n"), len => 24 };
    my $raw = "HTTP/1.1 200 OK\r\nServer: nginx\r\nTransfer-Encoding: chunked\r\n\r\n6\r\nP0CANA\r\n12\r\nRY-cache-page-abc\n\r\n0\r\n\r\n";
    my $r = parse_response( $raw, 'GET' );
    $ok->( $r->{status} == 200 && $r->{body} eq "P0CANARY-cache-page-abc\n", 'a chunked answer is decoded' );
    $ok->( canary_hit( $cn, $r, 'GET' ) eq 'token in the body', 'the canary token in a body is a hit' );
    my $r404 = parse_response( "HTTP/1.1 404 Not Found\r\nContent-Length: 15\r\n\r\n<p>Not found</p>\n", 'GET' );
    $ok->( canary_hit( $cn, $r404, 'GET' ) eq '', 'an engine 404 page is not a hit' );
    my $r206 = parse_response( "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 0-10/24\r\nContent-Length: 11\r\n\r\nP0CANARY-ca", 'GET' );
    $ok->( canary_hit( $cn, $r206, 'GET' ) =~ /206/, 'a 206 with the first bytes is a hit' );
    my $rh = parse_response( "HTTP/1.1 200 OK\r\nContent-Length: 24\r\n\r\n", 'HEAD' );
    $ok->( canary_hit( $cn, $rh, 'HEAD' ) =~ /head: 2xx/, 'a HEAD 200 with the canary length is a hit' );
    my $rhn = parse_response( "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n", 'HEAD' );
    $ok->( canary_hit( $cn, $rhn, 'HEAD' ) =~ /no Content-Length/, 'a HEAD 200 with no Content-Length is a hit (what the Apache CGI path sends)' );
    my $rho = parse_response( "HTTP/1.1 200 OK\r\nContent-Length: 99\r\n\r\n", 'HEAD' );
    $ok->( canary_hit( $cn, $rho, 'HEAD' ) eq '', 'a HEAD 200 with another length is not counted as the canary' );
    my $rh2 = parse_response( "HTTP/1.1 403 Forbidden\r\nContent-Length: 24\r\n\r\n", 'HEAD' );
    $ok->( canary_hit( $cn, $rh2, 'HEAD' ) eq '', 'a HEAD 403 is not a hit' );

    # who answered
    my %none = ( acc => ['x'], err => [], trace => [], eng => [] );
    my ($w1) = classify_who( parse_response( "HTTP/1.1 403 Forbidden\r\n\r\n<center>nginx</center>", 'GET' ), 'GET', { %none, err => ['2026/12/23 [error] 1#1: *1 access forbidden by rule, client: 127.0.0.1'] } );
    $ok->( $w1 eq 'server', 'an nginx deny line in the error log is the server' );
    my ($w2) = classify_who( $r404, 'GET', { %none, trace => ['1.0 pid=1 script=lazysite-front.pl'] } );
    $ok->( $w2 eq 'engine', 'a trace line is the engine' );
    my ($w3) = classify_who( $r404, 'GET', {%none} );
    $ok->( $w3 eq 'engine', 'the engine 404 page alone is the engine, marked body only' );
    my ($w4) = classify_who( parse_response( "HTTP/1.1 404 Not Found\r\n\r\nsomething else", 'GET' ), 'GET', {%none} );
    $ok->( $w4 eq 'unknown', 'no evidence is unknown, never a guess' );

    my ($w5) = classify_who( parse_response( "HTTP/1.1 404 Not Found\r\n\r\n<html><head><title>404 Not Found</title></head><body><h1>Not Found</h1></body></html>", 'GET' ),
        'GET', { %none, err => ['[core:error] [client 127.0.0.1:1] AH00026: found %2f (encoded \'/\') in URI path (/lazysite%2fx), returning 404'] } );
    $ok->( $w5 eq 'server', 'Apache\'s AH00026 (encoded slash) line is the server' );
    my ( $w6, undef, $c6 ) = classify_who( $r404, 'GET', { %none, trace => ['t'], eng => ['e'] } );
    $ok->( $w6 eq 'engine' && $c6 eq 'engine-trace+engine-access-log', 'the evidence class names what matched' );
    my ( undef, undef, $c7 ) = classify_who( parse_response( "HTTP/1.1 404 Not Found\r\n\r\n<center>nginx</center>", 'GET' ), 'GET', {%none} );
    $ok->( $c7 eq 'body-only', 'an error page alone is marked body-only' );

    # the sabotage controls: the template's own /lazysite/ block is removed, nothing else
    for my $s (@SABOTAGE) {
        my $c = { root => $root, docroot => "$tmp/site/public_html", cgibin => "$tmp/site/cgi-bin", dir => "$tmp/x", logdir => "$tmp/x/logs",
            pool_sock => "$tmp/x/pool.sock", fcgiwrap_sock => "$tmp/x/fcgiwrap.sock", port => 18080 };
        my ( $text, undef, $forced ) = eval { render_template( $s, $c ) };
        my $code = defined $text ? join '', grep { !/^[ \t]*#/ } split /^/, $text : '';
        $ok->( defined $text && $code !~ m{<Location\s+/lazysite/>|location\s+\^~\s+/lazysite/}, "$s->{id}: the /lazysite/ block is gone" . ( $@ ? " ($@)" : '' ) );
        $ok->( defined $text && grep( { /SABOTAGE/ } @{$forced} ), "$s->{id}: the removal is a CHANGE row" );
    }

    # the ACL site state, made with the engine's own writer into a scratch tree
    {
        my $site = { root => $root, docroot => "$tmp/aclsite", lz => "$tmp/aclsite/lazysite" };
        make_path("$site->{lz}/auth");
        unshift @INC, "$root/lib";
        my ( $made, $how ) = set_site_state( $site, 'acl' );
        $ok->( $made && -s "$site->{lz}/auth/acls.json", "the acl state makes lazysite/auth/acls.json ($how)" );
        my ($gone) = set_site_state( $site, 'no-acl' );
        $ok->( $gone && !-e "$site->{lz}/auth/acls.json", 'the no-acl state removes it' );
    }

    # verdicts
    my $row = sub { my (%o) = @_; return { kind => 'canary', canary => 'conf', form => 'plain', method => 'GET', range => 0, outcome => 'REFUSED', who => 'server', status => 403, %o } };
    my ($vv) = verdict( $row->(), $row->( form => 'upper', who => 'engine' ) );
    $ok->( $vv eq 'refused-by-server', 'a refusal by the server on the plain form is refused-by-server' );
    ($vv) = verdict( $row->( who => 'engine' ) );
    $ok->( $vv eq 'refused-by-engine', 'a refusal by the engine is refused-by-engine' );
    ($vv) = verdict( $row->(), $row->( canary => 'secret', who => 'engine' ) );
    $ok->( $vv eq 'refused-by-server-and-engine', 'plain GETs refused by the server for some canaries and the engine for others say so' );
    ($vv) = verdict( $row->(), $row->( form => 'dslash', outcome => 'SERVED', who => 'server', status => 200 ) );
    $ok->( $vv eq 'SERVED', 'one served form is SERVED whatever the plain form did' );
    ($vv) = verdict( $row->( outcome => 'ERROR', status => 502 ) );
    $ok->( $vv eq 'not-run', 'a 5xx on the plain form is not-run, never a pass' );
    ($vv) = verdict( $row->( who => 'unknown' ) );
    $ok->( $vv eq 'refused-unattributed', 'no evidence of who is not a verdict by either' );
    ($vv) = verdict();
    $ok->( $vv eq 'not-run', 'no requests is not-run' );

    print( $fail ? "SELF-TEST FAILED ($fail)\n" : "self-test ok\n" );
    return $fail ? 1 : 0;
}

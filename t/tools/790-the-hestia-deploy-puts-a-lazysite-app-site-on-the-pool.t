#!/usr/bin/perl
#
# n881 (ruling 292): A TARBALL-FLOW HESTIA SITE IS ON THE FastCGI POOL BY DEFAULT.
#
# Found walking a release through a real Hestia host by hand (0.17.3): the tarball
# deploy applied lazysite-app and never offered the pool, the updater only refreshed
# lazysite-fcgi where it already was, the unit's launcher path (/usr/share/lazysite)
# is a deb path, and nothing wrote /etc/lazysite/pools/DOMAIN.conf. The deploy now
# does all of it for a site on lazysite-app, on every run, with no option; a pool
# that does not answer leaves the site on lazysite-app; `--pool off` is the opt-out,
# kept in the registry entry; any other template is left alone.
#
# The deploy is root and drives Hestia and systemd, so the function block is
# sourced and run against stubs, as t/tools/624 does: systemctl keeps its state in
# files, v-change-web-domain-tpl rewrites a stand-in web.conf, a2enmod and the FCGI
# check are stubs, and the pool "answers" when a flag file says so. The probe itself
# (pool_answers) is driven for real against a unix socket.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path remove_tree);
use IO::Socket::UNIX;
use File::Copy ();
use POSIX ();
use Cwd ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

plan skip_all => 'running as root - the stubs would write to the real host' if $> == 0;

my $root   = repo_root();
my $deploy = "$root/installers/hestia/lazysite-hestia-deploy.sh";
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; my $s = <$fh>; close $fh; return $s }
sub spit  { my ( $p, $b, $m ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $b; close $fh; chmod $m // 0644, $p; return }
sub count { my ( $re, $s ) = @_; my @m = $s =~ /$re/mg; return scalar @m }

my $T     = Cwd::realpath( site_tempdir() );
my $block = slurp($deploy);
$block =~ /^# n807: functions begin.*?\n(.*?)^# n807: functions end\n/ms or BAIL_OUT('the deploy lost its function block');
spit( "$T/functions.sh", $1 );

my $H = "$T/hestia";
make_path( "$H/bin", "$H/data/templates/web/apache2/php-fpm", "$H/data/users/siteuser", "$T/bin", "$T/state/active", "$T/state/enabled" );
my $WEBCONF = "$H/data/users/siteuser/web.conf";

# Stubs. Every host command logs to calls.log, in order.
spit( "$H/bin/v-change-web-domain-tpl",
    "#!/bin/bash\necho \"tpl \$3\" >> '$T/calls.log'\n"
  . "[ -e '$T/refuse-tpl' ] && exit 1\n"
  . "sed -i \"s/ TPL='[^']*'/ TPL='\$3'/\" '$WEBCONF'\n", 0755 );
spit( "$T/bin/systemctl",
    "#!/bin/bash\necho \"systemctl \$*\" >> '$T/calls.log'\nS='$T/state'\n"
  . "case \"\$1\" in\n"
  . "  is-active)  [ -e \"\$S/active/\${\@: -1}\" ] ;;\n"
  . "  is-enabled) [ -e \"\$S/enabled/\${\@: -1}\" ] ;;\n"
  . "  enable)     u=\${\@: -1}; touch \"\$S/enabled/\$u\"; case \"\$*\" in *--now*) touch \"\$S/active/\$u\" ;; esac ;;\n"
  . "  disable)    u=\${\@: -1}; rm -f \"\$S/enabled/\$u\"; case \"\$*\" in *--now*) rm -f \"\$S/active/\$u\" ;; esac ;;\n"
  . "  restart)    touch \"\$S/active/\${\@: -1}\" ;;\n"
  . "esac\n", 0755 );
spit( "$T/bin/a2enmod", "#!/bin/bash\necho \"a2enmod \$*\" >> '$T/calls.log'\n[ -e '$T/a2enmod-fails' ] && exit 1\nexit 0\n", 0755 );

# `perl -MFCGI -e1` is the one perl call the deploy makes that depends on the host's
# modules; the rest pass through.
spit( "$T/bin/perl", "#!/bin/bash\n[ \"\$1\" = -MFCGI ] && exit \$([ -e '$T/no-fcgi' ] && echo 1 || echo 0)\nexec $^X \"\$@\"\n", 0755 );

sub reset_host {
    my ( $tpl, %o ) = @_;
    remove_tree( "$T/state", "$T/pools", "$T/units", "$T/launcher", "$T/run", "$T/registry", "$T/apache" );
    make_path( "$T/state/active", "$T/state/enabled", "$T/pools", "$T/units", "$T/run", "$T/registry",
        "$T/apache/mods-enabled" );
    unlink glob("$T/{calls.log,findings,refuse-tpl,a2enmod-fails,no-fcgi,serving}");
    remove_tree("$H/data/templates/web/apache2/php-fpm");
    make_path("$H/data/templates/web/apache2/php-fpm");
    spit( "$T/apache/mods-enabled/$_.load", "x\n" ) for $o{no_apache} ? () : qw(proxy proxy_fcgi);
    spit( $WEBCONF, "DOMAIN='example.test' IP='192.0.2.1' TPL='$tpl' PROXY_TPL='lazysite-proxy' SUSPENDED='no'\n"
                  . "DOMAIN='other.test' IP='192.0.2.1' TPL='lazysite-app' PROXY_TPL='lazysite-proxy'\n" );
    spit( "$T/registry/example.test", "docroot=$T/dom/public_html\ncgibin=$T/dom/cgi-bin\nowner=siteuser\nchannel=edge\npolicy=manual\n"
                                    . ( $o{reg} ? "$o{reg}\n" : '' ) ) unless $o{no_registry};
    spit( "$T/serving", "1\n" ) unless $o{not_serving};
    make_path( "$T/dom/public_html/lazysite", "$T/dom/cgi-bin" );
    spit( "$T/dom/public_html/lazysite/lazysite.conf", "update_channel: stable\n" );
}

sub run_fns {
    my ( $cmds, %env ) = @_;
    # pool_answers is stubbed after the sourcing; the real one has a test of its own.
    my $stub = $env{real} ? '' : "pool_answers() { [ -e '$T/serving' ]; }\n";
    spit( "$T/harness.sh", "set -e\nsource '$T/functions.sh'\n$stub" . "eval \"\$1\"\n" );
    local $ENV{PATH}                        = "$T/bin:$ENV{PATH}";
    local $ENV{U}                           = 'siteuser';
    local $ENV{DOMAIN}                      = 'example.test';
    local $ENV{DOC}                         = "$T/dom/public_html";
    local $ENV{CGI}                         = "$T/dom/cgi-bin";
    local $ENV{LZ}                          = "$T/dom/public_html/lazysite";
    local $ENV{STAGE}                       = $root;
    local $ENV{HESTIA}                      = $H;
    local $ENV{CHANNEL}                     = '';
    local $ENV{POOL_REQ}                    = $env{req} // '';
    local $ENV{LAZYSITE_REGISTRY_DIR}       = "$T/registry";
    local $ENV{LAZYSITE_POOLS_DIR}          = "$T/pools";
    local $ENV{LAZYSITE_HESTIA_USERS}       = "$H/data/users";
    local $ENV{LAZYSITE_UNIT_DIR}           = "$T/units";
    local $ENV{LAZYSITE_POOL_LAUNCHER_DIR}  = "$T/launcher";
    local $ENV{LAZYSITE_RUN_DIR}            = "$T/run";
    local $ENV{LAZYSITE_APACHE_DIR}         = "$T/apache";
    local $ENV{LAZYSITE_POOL_WAIT}          = 0;
    local $ENV{LAZYSITE_FINDINGS_FILE}      = "$T/findings";
    local $ENV{LAZYSITE_CGI_USER};
    my $out = qx(bash '$T/harness.sh' \Q$cmds\E 2>&1);
    return ( $? >> 8, $out );
}
sub tpl_now { slurp($WEBCONF) =~ /DOMAIN='example\.test'.*? TPL='([^']*)'/ ? $1 : '?' }
sub calls   { -f "$T/calls.log" ? slurp("$T/calls.log") : '' }
sub reg     { slurp("$T/registry/example.test") }

my $FCGI_DIR = "$H/data/templates/web/apache2/php-fpm";

subtest 'a lazysite-app site is put on the pool by default, with no option' => sub {
    reset_host('lazysite-app');
    my ( $rc, $out ) = run_fns('pool_sync');
    is( $rc, 0, 'runs' ) or diag $out;
    is( tpl_now(), 'lazysite-fcgi', 'the site is on lazysite-fcgi' );
    like( reg(), qr/^pool=on$/m, 'and the registry entry says pool=on, beside channel and policy' );
    like( reg(), qr/^policy=manual$/m, 'the entry is otherwise unchanged' );

    my $conf = slurp("$T/pools/example.test.conf");
    like( $conf, qr/^DOCROOT=\Q$T\E\/dom\/public_html$/m, 'the pool conf names the docroot' );
    like( $conf, qr/^USER=www-data$/m,  'USER= is the user the CGI runs as today (www-data)' );
    like( $conf, qr/^GROUP=www-data$/m, 'GROUP=www-data' );
    like( $conf, qr/^CGIBIN=\Q$T\E\/dom\/cgi-bin$/m, 'CGIBIN= is the site\'s cgi-bin' );
    unlike( $conf, qr/^WORKERS=/m, 'WORKERS= is left to the launcher default' );

    ok( -x "$T/launcher/lazysite-pool.pl", 'the launcher is installed where the unit finds it, executable' );
    is( slurp("$T/launcher/lazysite-pool.pl"), slurp("$root/tools/lazysite-pool.pl"), 'a copy of the release\'s' );
    is( slurp("$T/units/lazysite\@.service"), slurp("$root/installers/systemd/lazysite\@.service"), 'the unit is the release\'s tarball unit' );
    like( slurp("$root/installers/systemd/lazysite\@.service"), qr{^ExecStart=/usr/bin/perl /usr/local/lib/lazysite/tools/lazysite-pool\.pl --instance %i$}m,
        'whose ExecStart is the root-owned launcher path, which is where the deploy puts it' );
    for my $e (qw(tpl stpl sh)) {
        ok( -f "$FCGI_DIR/lazysite-fcgi.$e", "Hestia has lazysite-fcgi.$e" );
    }
    ok( -x "$FCGI_DIR/lazysite-fcgi.sh", 'the rebuild hook is executable' );

    my $c = calls();
    like( $c, qr/systemctl daemon-reload/, 'systemd was told the unit is new' );
    like( $c, qr/systemctl enable --now lazysite\@example\.test\.service/, 'the pool is enabled and started' );
    like( $c, qr/enable --now.*tpl lazysite-fcgi/s, 'and the template changes only AFTER the pool is up' );
    is( count( qr/^tpl /m, $c ), 1, 'one template change' );
    unlike( $c, qr/other\.test/, 'another domain is never touched' );
    like( $out, qr/pool: switched on: lazysite-fcgi/, 'the console says so' );
    like( slurp("$T/findings"), qr/^example\.test\tNOTE: pool switched on/m, 'and the quiet report gets one line' );
};

subtest 'on twice is idempotent, and an upgrade keeps it on and restarts it' => sub {
    reset_host('lazysite-app');
    run_fns('pool_sync');
    unlink "$T/calls.log", "$T/findings";
    spit( "$T/launcher/lazysite-pool.pl", "# an older launcher\n", 0755 );
    spit( "$T/pools/example.test.conf", slurp("$T/pools/example.test.conf") . "WORKERS=5\n" );
    my ( $rc, $out ) = run_fns('pool_sync');
    is( $rc, 0, 'the second run' ) or diag $out;
    is( tpl_now(), 'lazysite-fcgi', 'still on the pool' );
    is( count( qr/^pool=/m, reg() ), 1, 'one registry key, not two' );
    is( count( qr/^tpl /m, calls() ), 0, 'no template change is repeated' );
    like( calls(), qr/systemctl restart lazysite\@example\.test\.service/, 'the running pool is restarted on the new release' );
    like( $out, qr/FastCGI pool restarted on the new release/, 'and the output says so' );
    is( slurp("$T/launcher/lazysite-pool.pl"), slurp("$root/tools/lazysite-pool.pl"), 'the launcher is refreshed from the release' );
    like( slurp("$T/pools/example.test.conf"), qr/^WORKERS=5$/m, 'a pool conf already there keeps what the operator tuned' );
    is( -f "$T/findings" ? slurp("$T/findings") : '', '', 'a quiet upgrade adds no line to the report' );
    is( count( qr/^pool=/m, reg() ), 1, 'the registry still has the one key' );
};

subtest 'a pool that does not answer leaves the site on lazysite-app and says why' => sub {
    reset_host( 'lazysite-app', not_serving => 1 );
    my ( $rc, $out ) = run_fns( 'pool_sync || echo "pool_sync rc=$?"' );
    is( tpl_now(), 'lazysite-app', 'the template is NOT switched' );
    is( count( qr/^tpl /m, calls() ), 0, 'Hestia is not asked to change it' );
    unlike( reg(), qr/^pool=/m, 'no pool= is recorded' );
    like( $out, qr/^WARN: pool: example\.test: the pool did not answer on \S+example\.test\.sock .*stays on lazysite-app/m,
        'one WARN line names the socket and the outcome' ) or diag $out;
    like( calls(), qr/systemctl disable --now lazysite\@example\.test\.service/, 'the pool is stopped, not left restart-looping' );

    # Already switched on, then it stops answering: put back on the CGI template.
    reset_host( 'lazysite-fcgi', reg => 'pool=on', not_serving => 1 );
    ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-app', 'a site on the pool that no longer answers is put back on lazysite-app' );
    unlike( reg(), qr/^pool=/m, 'and the key is cleared, so the next run tries again' );
    like( $out, qr/^WARN: pool: example\.test: /m, 'with the WARN line' );
};

subtest 'what the host lacks is named, and the site stays on lazysite-app' => sub {
    reset_host( 'lazysite-app', no_apache => 1 );
    spit( "$T/a2enmod-fails", "1\n" );
    my ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-app', 'no proxy_fcgi: not switched' );
    like( $out, qr/^WARN: pool: example\.test: Apache module proxy is not enabled and a2enmod could not enable it/m, 'the module is named' ) or diag $out;

    reset_host( 'lazysite-app', no_apache => 1 );
    ( $rc, $out ) = run_fns('pool_sync');
    like( calls(), qr/a2enmod -q proxy\b/, 'a2enmod is run when it can enable the module' );
    is( tpl_now(), 'lazysite-fcgi', 'and the site is switched' );

    reset_host('lazysite-app');
    spit( "$T/no-fcgi", "1\n" );
    ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-app', 'no perl FCGI: not switched' );
    like( $out, qr/^WARN: pool: example\.test: the perl FCGI module is not installed \(apt install libfcgi-perl/m, 'the package is named' );

    reset_host('lazysite-app');
    spit( "$T/refuse-tpl", "1\n" );
    ( $rc, $out ) = run_fns('pool_sync');
    like( $out, qr/^WARN: pool: example\.test: Hestia refused the change to lazysite-fcgi/m, 'a refused template change is a WARN' );
    is( tpl_now(), 'lazysite-app', 'and the site is where it was' );
    unlike( reg(), qr/^pool=/m, 'with nothing recorded' );
};

subtest 'a site on any other template is left alone' => sub {
    for my $other (qw(lazysite-cgi default lazysite)) {
        reset_host($other);
        my ( $rc, $out ) = run_fns('pool_sync');
        is( $rc, 0, "$other: runs" );
        is( tpl_now(), $other, "$other: the template is not changed" );
        ok( !-e "$T/pools/example.test.conf" && !-e "$T/launcher" && !-e "$T/units/lazysite\@.service", "$other: nothing is installed" );
        is( calls(), '', "$other: no host command runs" );
        unlike( reg(), qr/^pool=/m, "$other: no registry key" );
    }
    # lazysite-fcgi that this deploy did not put there (the deb flow's hand-built pool).
    reset_host('lazysite-fcgi');
    my ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-fcgi', 'a lazysite-fcgi site with no pool= key is not this deploy\'s' );
    is( calls(), '', 'and nothing runs' );
    reset_host('lazysite-cgi');
    ( $rc, $out ) = run_fns( 'pool_sync', req => 'on' );
    like( $out, qr/--pool on ignored: example\.test is not on the lazysite-app template/, '--pool on on another template says it is ignored' );
    is( tpl_now(), 'lazysite-cgi', 'and changes nothing' );
};

subtest '--pool off: the opt-out is kept across upgrades, and --pool on clears it' => sub {
    reset_host('lazysite-app');
    run_fns('pool_sync');
    unlink "$T/calls.log", "$T/findings";
    my ( $rc, $out ) = run_fns( 'pool_sync', req => 'off' );
    is( $rc, 0, '--pool off runs' ) or diag $out;
    is( tpl_now(), 'lazysite-app', 'lazysite-app is back' );
    like( reg(), qr/^pool=off$/m, 'the registry records the opt-out' );
    unlike( reg(), qr/^pool=on$/m, 'and no longer says on' );
    like( calls(), qr/systemctl disable --now lazysite\@example\.test\.service/, 'the pool is stopped and disabled' );
    ok( !-e "$T/pools/example.test.conf", 'the pool conf is removed' );
    ok( !-e "$T/state/active/lazysite\@example.test.service", 'it is not running' );
    like( slurp("$T/findings"), qr/^example\.test\tNOTE: pool switched off/m, 'the quiet report gets one line' );

    # An upgrade (no option) keeps it off.
    unlink "$T/calls.log", "$T/findings";
    ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-app', 'an upgrade leaves it on lazysite-app' );
    unlike( calls(), qr/\b(?:enable|disable|restart|daemon-reload)\b|^tpl /m, 'changes nothing on the host (it only asks whether the pool is there)' );
    ok( !-e "$T/pools/example.test.conf", 'writes no conf' );
    like( reg(), qr/^pool=off$/m, 'and the opt-out stays' );
    is( -f "$T/findings" ? slurp("$T/findings") : '', '', 'silently' );

    # Off again on a site that is already off: silent, nothing to do.
    ( $rc, $out ) = run_fns( 'pool_sync', req => 'off' );
    is( count( qr/^pool=/m, reg() ), 1, 'off twice is one key' );
    is( -f "$T/findings" ? slurp("$T/findings") : '', '', 'and no second line' );

    # --pool on clears it.
    ( $rc, $out ) = run_fns( 'pool_sync', req => 'on' );
    is( tpl_now(), 'lazysite-fcgi', '--pool on puts the site on the pool again' );
    like( reg(), qr/^pool=on$/m, 'and records on' );
    is( count( qr/^pool=/m, reg() ), 1, 'replacing the opt-out, not beside it' );
    like( slurp("$T/findings"), qr/NOTE: pool switched on/, 'with its line' );
};

subtest 'a registry entry that an older deploy never wrote is made when the key needs a home' => sub {
    reset_host( 'lazysite-app', no_registry => 1 );
    my ( $rc, $out ) = run_fns('pool_sync');
    ok( -f "$T/registry/example.test", 'the entry exists' );
    like( reg(), qr/^docroot=\Q$T\E\/dom\/public_html$/m, 'with the docroot' );
    like( reg(), qr/^channel=stable$/m, 'and the channel the site\'s own conf names' );
    like( reg(), qr/^pool=on$/m, 'and the key' );
    is( tpl_now(), 'lazysite-fcgi', 'the site is on the pool' );

    reset_host( 'lazysite-app', no_registry => 1 );
    ( $rc, $out ) = run_fns( 'pool_sync', req => 'off' );
    like( reg(), qr/^pool=off$/m, '--pool off on a site with no entry records the opt-out too' );
};

subtest 'the runtime conf follows the pool conf\'s USER=' => sub {
    my $d = slurp($deploy);
    my $sync = index( $d, "  pool_sync || true\n" );
    my $rt   = index( $d, 'RUNTIME_USER="${LAZYSITE_CGI_USER:-www-data}"' );
    ok( $sync > 0 && $rt > $sync, 'the pool is settled before the runtime conf reads its USER= (SM760)' );
    like( $d, qr{POOL_CONF="/etc/lazysite/pools/\$DOMAIN\.conf"}, "and reads the conf path the pool block writes by default" );
    like( $d, qr/\[ "\$POOL_HANDLED" != 1 \]/, 'the old restart-if-running step stays for a pool this deploy does not manage (N141-05)' );
};

subtest 'the arguments' => sub {
    my $o = qx(bash \Q$deploy\E u d --pool maybe 2>&1);
    is( $? >> 8, 2, '--pool takes on or off' );
    like( $o, qr/--pool must be on or off \(got 'maybe'\)/, 'and says so' );
    $o = qx(bash \Q$deploy\E u d --pool 2>&1);
    is( $? >> 8, 2, '--pool alone is refused' );
    $o = qx(bash \Q$deploy\E u d --pool=off 2>&1);
    unlike( $o, qr/--pool must be|usage:/, '--pool=off is accepted (the run goes on to its root check)' );
    like( $o, qr/must run as root/, 'which is the next thing it asks' );
    $o = qx(bash \Q$deploy\E 2>&1);
    like( $o, qr/\[--pool on\|off\]/, 'the usage line shows it' );
};

# A real pool, started as tools/bench-surfaces.pl start_pool does: a throwaway engine root
# (a copy of the launcher, lib and the processor linked, SHARED-ENGINE unless $no_mark), its
# own process group, descriptors 3-255 closed, the whole group killed after.
sub start_real_pool {
    my ( $name, %o ) = @_;
    my $dir    = "$T/$name";
    my $doc    = "$T/dom/public_html";
    my $engine = "$dir/engine";
    my $sock   = "$dir/p.sock";
    make_path( "$engine/tools", "$doc/lazysite" );
    File::Copy::copy( "$root/tools/lazysite-pool.pl", "$engine/tools/lazysite-pool.pl" );
    chmod 0755, "$engine/tools/lazysite-pool.pl";
    symlink( "$root/lib",                   "$engine/lib" );
    symlink( "$root/lazysite-processor.pl", "$engine/lazysite-processor.pl" );
    spit( "$engine/SHARED-ENGINE", '' ) unless $o{no_mark};
    my $pid = fork() // BAIL_OUT("fork: $!");
    if ( !$pid ) {
        local %ENV = ( PATH => $ENV{PATH}, DOCROOT => $doc, USER => scalar( getpwuid($<) ), WORKERS => 2,
            MAX_REQUESTS => 500, CGIBIN => $root, SOCKET => $sock );
        open STDOUT, '>', "$dir/pool.out" or exit 127;
        open STDERR, '>&', \*STDOUT or exit 127;
        setpgrp( 0, 0 );
        POSIX::close($_) for 3 .. 255;
        exec( $^X, "$engine/tools/lazysite-pool.pl", '--instance', 'probe', '--socket', $sock, '--run-dir', $dir ) or exit 127;
    }
    for ( 1 .. 100 ) { last if -S $sock; select( undef, undef, undef, 0.05 ) }
    return ( $pid, $sock );
}
sub stop_real_pool { my $pid = shift; kill 'TERM', -$pid; waitpid $pid, 0 }

subtest 'the probe is a real request: pool_answers against a REAL pool' => sub {
    eval { require FCGI; 1 } or plan skip_all => 'the perl FCGI module is not installed, so no real pool can run';
    make_path("$T/dom/public_html/lazysite");

    my ( $pid, $sock ) = start_real_pool('good');
    ok( -S $sock, 'the pool started and bound its socket' ) or BAIL_OUT('no pool');
    my ( $rc, $out );
    # The workers need a moment to reach accept(); the deploy's wait loop covers that, so does this.
    for ( 1 .. 10 ) {
        ( $rc, $out ) = run_fns( "pool_answers '$sock'", real => 1 );
        last if $rc == 0;
        select( undef, undef, undef, 0.5 );
    }
    is( $rc, 0, 'a real pool passes (HEAD / answered with a header and END_REQUEST)' ) or diag $out;

    # What the engine's own visitor log recorded for it.
    my @logs = glob("$T/dom/public_html/lazysite/logs/access-*.jsonl");
    my $log  = join '', map { slurp($_) } @logs;
    like( $log, qr/"ua":"lazysite-agent\/deploy-probe"/, 'the visitor log records the probe under the house agent User-Agent' );
    like( $log, qr/"p":"\/"/, 'for the path /' );
    stop_real_pool($pid);

    # The pool answering a real 5xx: a launcher whose engine root has no SHARED-ENGINE mark
    # refuses to serve the site and answers 503.
    my ( $bpid, $bsock ) = start_real_pool( 'bad', no_mark => 1 );
    ok( -S $bsock, 'a pool that answers 5xx is up' );
    select( undef, undef, undef, 1.5 );
    ( $rc, $out ) = run_fns( "pool_answers '$bsock' || echo \"why=[\$PROBE_WHY]\"", real => 1 );
    like( $out, qr/why=\[answered Status: 5\d\d/, 'a 5xx is a failure and the reason says the status' ) or diag $out;
    ( $rc, $out ) = run_fns( "pool_answers '$bsock'", real => 1 );
    isnt( $rc, 0, 'with a non-zero exit' );
    stop_real_pool($bpid);

    ( $rc, $out ) = run_fns( "pool_answers '$T/nobody.sock'", real => 1 );
    isnt( $rc, 0, 'a socket path with nothing behind it does not pass' );
    spit( "$T/stale.sock", "not a socket\n" );
    ( $rc, $out ) = run_fns( "pool_answers '$T/stale.sock'", real => 1 );
    isnt( $rc, 0, 'a stale file does not' );

    # Something that listens and is not FastCGI (a web server on the wrong socket).
    my $web = "$T/web.sock";
    unlink $web;
    my $ws = IO::Socket::UNIX->new( Local => $web, Listen => 5 ) or BAIL_OUT("socket: $!");
    my $wpid = fork();
    if ( !$wpid ) {
        while ( my $c = $ws->accept ) { sysread( $c, my $in, 64 ); syswrite( $c, "HTTP/1.1 400 Bad Request\r\n\r\n" ); close $c }
        exit 0;
    }
    close $ws;
    ( $rc, $out ) = run_fns( "pool_answers '$web' || echo \"why=[\$PROBE_WHY]\"", real => 1 );
    like( $out, qr/why=\[/, 'a socket that answers something other than FastCGI does not pass' );
    like( $out, qr/HTTP\/1\.1 400/, 'and the reason carries the first bytes' );
    kill 'TERM', $wpid;
    waitpid $wpid, 0;
};

done_testing();

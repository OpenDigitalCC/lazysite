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
use TestHelper qw(repo_root site_tempdir setup_test_site);
use MiniFcgi qw(fcgi_request);
use Digest::SHA ();
use ApacheHarness qw(apache_bin start_apache_conf stop_apache_conf);

plan skip_all => 'running as root - the stubs would write to the real host' if $> == 0;

my $root   = repo_root();
my $deploy = "$root/installers/hestia/lazysite-hestia-deploy.sh";
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; my $s = <$fh>; close $fh; return $s }
sub spit  { my ( $p, $b, $m ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $b; close $fh; chmod $m // 0644, $p; return }
sub count { my ( $re, $s ) = @_; my @m = $s =~ /$re/mg; return scalar @m }

my $T     = Cwd::realpath( site_tempdir() );
my $block = slurp($deploy);
$block =~ /^# n807: functions begin.*?\n(.*?)^# n807: functions end\n/ms or TestHelper::cannot_run('the deploy lost its function block');
spit( "$T/functions.sh", $1 );

my $H = "$T/hestia";
make_path( "$H/bin", "$H/data/templates/web/apache2/php-fpm", "$H/data/users/siteuser", "$T/bin", "$T/state/active", "$T/state/enabled" );
my $WEBCONF = "$H/data/users/siteuser/web.conf";

# Stubs. Every host command logs to calls.log, in order.
spit( "$H/bin/v-change-web-domain-tpl",
    "#!/bin/bash\necho \"tpl \$3\" >> '$T/calls.log'\n"
  . "[ -e '$T/refuse-tpl' ] && exit 1\n"
  . "sed -i \"s/ TPL='[^']*'/ TPL='\$3'/\" '$WEBCONF'\n"
  # SM1499 (follow-up 2): what Hestia does with a template change - it renders the vhost
  # again, from the revision of the template it holds.
  . "rev=\$(sed -n 's/^# lazysite-template-rev: //p' '$H/data/templates/web/apache2/php-fpm/lazysite-fcgi.stpl' 2>/dev/null | head -1)\n"
  . "[ -e '$T/no-render' ] || printf '# lazysite-template-rev: %s\\n<VirtualHost 192.0.2.1:8443>\\n' \"\${rev:-none}\" > '$T/vhost/apache2.ssl.conf'\n", 0755 );
# SM1510: v-rebuild-web-domain renders EVERY file of the domain, Apache and nginx, from the
# templates Hestia holds, on the template the domain already has. It does not change TPL.
spit( "$H/bin/v-rebuild-web-domain",
    "#!/bin/bash\necho \"rebuild \$1 \$2 \$3\" >> '$T/calls.log'\n"
  . "[ -e '$T/refuse-rebuild' ] && exit 1\n"
  . "rev=\$(sed -n 's/^# lazysite-template-rev: //p' '$H/data/templates/web/apache2/php-fpm/lazysite-fcgi.stpl' 2>/dev/null | head -1)\n"
  . "prev=\$(sed -n 's/^# lazysite-template-rev: //p' '$H/data/templates/web/nginx/lazysite-proxy.stpl' 2>/dev/null | head -1)\n"
  . "[ -e '$T/no-render' ] || printf '# lazysite-template-rev: %s\\n<VirtualHost 192.0.2.1:8443>\\n' \"\${rev:-none}\" > '$T/vhost/apache2.ssl.conf'\n"
  . "[ -e '$T/no-nginx' ] || for n in nginx.conf nginx.ssl.conf; do printf '# lazysite-template-rev: %s\\nserver {}\\n' \"\${prev:-none}\" > \"$T/vhost/\$n\"; done\n", 0755 );
# curl is the deploy's one way to ask Apache for a page: it answers what the files say.
spit( "$T/bin/curl",
    "#!/bin/bash\necho \"curl \$*\" >> '$T/calls.log'\n"
  . "[ -e '$T/curl-fail' ] && { printf '\\n000'; exit 7; }\n"
  . "cat '$T/curl-body' 2>/dev/null\n"
  . "printf '\\n%s' \"\$(cat '$T/curl-code' 2>/dev/null || echo 200)\"\n", 0755 );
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

# SM1540 (ruling 356): the pool is started only once the site's own processor compiles as the site
# user (`sudo -u USER perl -c cgi-bin/lazysite-processor.pl`); this test is not root, so sudo
# drops -u USER, as t/tools/624's does, and the processor is one that compiles.
spit( "$T/bin/sudo", "#!/bin/bash\n[ \"\$1\" = -u ] && shift 2\nexec \"\$@\"\n", 0755 );

# `perl -MFCGI -e1` is the one perl call the deploy makes that depends on the host's
# modules; the rest pass through.
spit( "$T/bin/perl", "#!/bin/bash\n[ \"\$1\" = -MFCGI ] && exit \$([ -e '$T/no-fcgi' ] && echo 1 || echo 0)\nexec $^X \"\$@\"\n", 0755 );

sub staged_rev { slurp("$root/installers/hestia/lazysite-fcgi.stpl") =~ /^# lazysite-template-rev: (\S+)/m ? $1 : '' }
sub staged_proxy_rev { slurp("$root/installers/hestia/lazysite-proxy.stpl") =~ /^# lazysite-template-rev: (\S+)/m ? $1 : '' }

sub reset_host {
    my ( $tpl, %o ) = @_;
    remove_tree( "$T/state", "$T/pools", "$T/units", "$T/launcher", "$T/run", "$T/registry", "$T/apache", "$T/vhost" );
    make_path( "$T/state/active", "$T/state/enabled", "$T/pools", "$T/units", "$T/run", "$T/registry",
        "$T/apache/mods-enabled", "$T/vhost" );
    unlink glob("$T/{calls.log,findings,refuse-tpl,refuse-rebuild,no-nginx,a2enmod-fails,no-fcgi,serving,curl-fail,curl-code,curl-body,no-render}");
    spit( "$T/no-render", "1\n" ) if $o{no_vhost};    # this host's Hestia renders no vhost file
    # The vhost Hestia rendered (SM1499 follow-up 2): from the release's template, from an
    # older one, or none; and what Apache answers for /.
    spit( "$T/vhost/apache2.ssl.conf",
        "# lazysite-template-rev: " . ( $o{stale_vhost} ? '2026-10-20' : staged_rev() ) . "\n<VirtualHost 192.0.2.1:8443>\n" )
        unless $o{no_vhost};
    # The nginx files Hestia rendered (lazysite-proxy), from the release's template or an older one;
    # Hestia holds the release's proxy template, as the updater's refresh leaves it.
    make_path("$H/data/templates/web/nginx");
    File::Copy::copy( "$root/installers/hestia/lazysite-proxy.stpl", "$H/data/templates/web/nginx/lazysite-proxy.stpl" );
    if ( $o{stale_nginx} ) {
        spit( "$T/vhost/$_", "# lazysite-template-rev: 2026-10-20\nserver {}\n" ) for qw(nginx.conf nginx.ssl.conf);
    }
    spit( "$T/curl-body", "<html><head><title>Home - Example</title></head></html>\n" );
    spit( "$T/curl-code", "200\n" );
    remove_tree("$H/data/templates/web/apache2/php-fpm");
    make_path("$H/data/templates/web/apache2/php-fpm");
    spit( "$T/apache/mods-enabled/$_.load", "x\n" ) for $o{no_apache} ? () : qw(proxy proxy_fcgi);
    spit( $WEBCONF, "DOMAIN='example.test' IP='192.0.2.1' TPL='$tpl' PROXY_TPL='lazysite-proxy' SUSPENDED='no'\n"
                  . "DOMAIN='other.test' IP='192.0.2.1' TPL='lazysite-app' PROXY_TPL='lazysite-proxy'\n" );
    spit( "$T/registry/example.test", "docroot=$T/dom/public_html\ncgibin=$T/dom/cgi-bin\nowner=siteuser\nchannel=edge\npolicy=manual\n"
                                    . ( $o{reg} ? "$o{reg}\n" : '' ) ) unless $o{no_registry};
    spit( "$T/serving", "1\n" ) unless $o{not_serving};
    make_path( "$T/dom/public_html/lazysite", "$T/dom/cgi-bin" );
    spit( "$T/dom/cgi-bin/lazysite-processor.pl", "use strict;\nuse warnings;\n1;\n", 0755 );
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
    local $ENV{LAZYSITE_DROPIN_DIR}         = "$T/dropins";    # the pool's limits drop-in (n972) is written under the test, never /etc
    local $ENV{LAZYSITE_POOL_LAUNCHER_DIR}  = "$T/launcher";
    local $ENV{LAZYSITE_RUN_DIR}            = "$T/run";
    local $ENV{LAZYSITE_APACHE_DIR}         = "$T/apache";
    local $ENV{LAZYSITE_VHOST_DIR}          = "$T/vhost";
    local $ENV{LAZYSITE_POOL_WAIT}          = 0;
    local $ENV{LAZYSITE_FINDINGS_FILE}      = "$T/findings";
    local $ENV{LAZYSITE_CGI_USER};
    my $out = qx(bash '$T/harness.sh' \Q$cmds\E 2>&1);
    return ( $? >> 8, $out );
}
sub tpl_now { slurp($WEBCONF) =~ /DOMAIN='example\.test'.*? TPL='([^']*)'/ ? $1 : '?' }
sub calls   { -f "$T/calls.log" ? slurp("$T/calls.log") : '' }
sub reg     { slurp("$T/registry/example.test") }

# The report's lines, without the one n972 adds to a conf that sets no limit (it says the defaults apply).
sub findings_but_limits { return join '', grep { !/\tNOTE: pool limits not set in / } split /^/m, ( -f "$T/findings" ? slurp("$T/findings") : '' ) }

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
    like( $conf, qr/^USER=siteuser$/m,  'USER= is the site\'s own user (ruling 310), as lazysite-hestia-domain.pl writes it' );
    unlike( $conf, qr/^USER=www-data$/m, 'not www-data' );
    like( $conf, qr/^GROUP=www-data$/m, 'GROUP=www-data' );
    like( $conf, qr/^CGIBIN=\Q$T\E\/dom\/cgi-bin$/m, 'CGIBIN= is the site\'s cgi-bin' );
    like( $conf, qr/^WORKERS=3$/m, 'WORKERS=3 (ruling 345): the relay cap is two, a worker stays for pages' );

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
    is( findings_but_limits(), '', 'a quiet upgrade adds no line to the report (apart from the limits note, n972)' );
    is( count( qr/^pool=/m, reg() ), 1, 'the registry still has the one key' );
};

subtest 'a pool that does not answer leaves the site on lazysite-app and says why' => sub {
    reset_host( 'lazysite-app', not_serving => 1 );
    my ( $rc, $out ) = run_fns( 'pool_sync || echo "pool_sync rc=$?"' );
    is( tpl_now(), 'lazysite-app', 'the template is NOT switched' );
    is( count( qr/^tpl /m, calls() ), 0, 'Hestia is not asked to change it' );
    unlike( reg(), qr/^pool=/m, 'no pool= is recorded' );
    like( $out, qr/^FAIL: pool: example\.test: the pool did not answer on \S+example\.test\.sock; the site stays on lazysite-app \(plain CGI\)/m,
        'one FAIL line names the socket and the outcome' ) or diag $out;
    like( calls(), qr/systemctl disable --now lazysite\@example\.test\.service/, 'the pool is stopped, not left restart-looping' );

    # Already switched on, then it stops answering: put back on the CGI template.
    reset_host( 'lazysite-fcgi', reg => 'pool=on', not_serving => 1 );
    ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-app', 'a site on the pool that no longer answers is put back on lazysite-app' );
    unlike( reg(), qr/^pool=/m, 'and the key is cleared, so the next run tries again' );
    like( $out, qr/^FAIL: pool: example\.test: /m, 'with the FAIL line' );
};

subtest 'what the host lacks is named, and the site stays on lazysite-app' => sub {
    reset_host( 'lazysite-app', no_apache => 1 );
    spit( "$T/a2enmod-fails", "1\n" );
    my ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-app', 'no proxy_fcgi: not switched' );
    like( $out, qr/^FAIL: pool: example\.test: Apache module proxy is not enabled and a2enmod could not enable it/m, 'the module is named' ) or diag $out;

    reset_host( 'lazysite-app', no_apache => 1 );
    ( $rc, $out ) = run_fns('pool_sync');
    like( calls(), qr/a2enmod -q proxy\b/, 'a2enmod is run when it can enable the module' );
    is( tpl_now(), 'lazysite-fcgi', 'and the site is switched' );

    reset_host('lazysite-app');
    spit( "$T/no-fcgi", "1\n" );
    ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-app', 'no perl FCGI: not switched' );
    like( $out, qr/^FAIL: pool: example\.test: the perl FCGI module is not installed \(apt install libfcgi-perl/m, 'the package is named' );

    reset_host('lazysite-app');
    spit( "$T/refuse-tpl", "1\n" );
    ( $rc, $out ) = run_fns('pool_sync');
    like( $out, qr/^FAIL: pool: example\.test: Hestia refused the change to lazysite-fcgi/m, 'a refused template change is a FAIL' );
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

# SM1499 (follow-up 2). The pool answering on its socket (pool_answers) cannot see that the
# vhost never routes to it: on the first real Hestia host every page got Apache's stock 403
# or 404 while the pool answered 200 over its socket, and the deploy said "switched on". So
# the deploy asks APACHE for / (curl --resolve, the way nginx does) before it says so.
sub curl_calls { join "\n", grep { /^curl / } split /\n/, calls() }

subtest 'the deploy asks Apache for / before it says the pool is on' => sub {
    reset_host('lazysite-app');
    my ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-fcgi', 'a vhost that sends pages to the pool: the site is on the pool' ) or diag $out;
    my $curl = curl_calls();
    like( $curl, qr{--resolve example\.test:8443:192\.0\.2\.1 }, 'asked at the address and SSL port the rendered vhost listens on' );
    like( $curl, qr{https://example\.test:8443/$}m, 'for / over https' );
    like( $curl, qr{-A lazysite-agent/deploy-probe}, 'with the house probe User-Agent' );
    like( $curl, qr{--max-time \d+}, 'and a timeout' );
    like( calls(), qr/^tpl lazysite-fcgi\n.*^curl /ms, 'after the template is applied, so the new vhost is what is asked' );
    like( $out, qr/pool: switched on: lazysite-fcgi/, 'and it says so' );

    # A redirect is an answer.
    reset_host('lazysite-app');
    spit( "$T/curl-code", "302\n" );
    spit( "$T/curl-body", '' );
    ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-fcgi', 'a 3xx passes' );

    # Only a plain vhost (no SSL one): asked over http at its own port.
    reset_host( 'lazysite-app', no_vhost => 1 );
    spit( "$T/vhost/apache2.conf", "# lazysite-template-rev: " . staged_rev() . "\n<VirtualHost 192.0.2.1:8080>\n" );
    ( $rc, $out ) = run_fns('pool_sync');
    like( curl_calls(), qr{--resolve example\.test:8080:192\.0\.2\.1 .*http://example\.test:8080/$}m, 'with only a plain vhost it is asked over http at that port' );
};

subtest 'a vhost that does not send pages to the pool puts the site back, with the status in the FAIL' => sub {
    my @bad = (
        [ 'a stock 403',                403, "<html><head><title>403 Forbidden</title></head></html>\n", qr/Apache answered 403 for https:\/\/example\.test:8443\// ],
        [ 'a 404',                      404, "<html><head><title>404 Not Found</title></head></html>\n", qr/Apache answered 404 /                         ],
        [ 'a 503',                      503, "unavailable\n",                                              qr/Apache answered 503 /                         ],
        [ 'a 200 that is a stock page', 200, "<html><head><title>403 Forbidden</title></head></html>\n", qr/Apache answered 200 for \S+ with an error page/ ],
    );
    for my $b (@bad) {
        my ( $label, $code, $body, $why ) = @$b;
        reset_host('lazysite-app');
        spit( "$T/curl-code", "$code\n" );
        spit( "$T/curl-body", $body );
        my ( $rc, $out ) = run_fns('pool_sync');
        is( tpl_now(), 'lazysite-app', "$label: the site is put back on lazysite-app" ) or diag $out;
        like( $out, qr/^FAIL: pool: example\.test: Apache answered \d{3} .*so its vhost does not send pages to the pool; the site stays on lazysite-app/m, "$label: a WARN line" ) or diag $out;
        like( $out, $why, "$label: naming the status" );
        unlike( $out, qr/switched on/, "$label: and the pool is not said to be on" );
        unlike( reg(), qr/^pool=/m, "$label: nothing is recorded" );
        like( calls(), qr/^tpl lazysite-app\n/m, "$label: Hestia is asked for lazysite-app, as pool_fail does" );
        like( calls(), qr/systemctl disable --now lazysite\@example\.test\.service/, "$label: and the pool is stopped" );
    }

    reset_host('lazysite-app');
    spit( "$T/curl-fail", "1\n" );
    my ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-app', 'an Apache that does not answer: put back' );
    like( $out, qr/^FAIL: pool: example\.test: Apache did not answer at https:\/\/example\.test:8443\/ \(address 192\.0\.2\.1, curl exit 7\)/m, 'and says so' ) or diag $out;

    reset_host( 'lazysite-app', no_vhost => 1 );
    ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-app', 'no rendered vhost to ask: a probe that could not run is not a pass, put back' );
    like( $out, qr/^FAIL: pool: example\.test: no rendered Apache vhost with a <VirtualHost IP:PORT> line/m, 'and says that' ) or diag $out;
};

subtest 'a site already on the pool: a vhost of an older template is rebuilt, a current one left alone' => sub {
    # edge's vhost carries the revision the hand-patched copy had; the release's template is newer.
    reset_host( 'lazysite-fcgi', reg => 'pool=on', stale_vhost => 1 );
    my ( $rc, $out ) = run_fns('pool_sync');
    is( $rc, 0, 'runs' ) or diag $out;
    is( count( qr/^rebuild siteuser example\.test yes$/m, calls() ), 1, 'Hestia is asked to rebuild the whole vhost (SM1510: nginx files too)' );
    is( count( qr/^tpl /m, calls() ), 0, 'on the template the site already has: no template change' );
    like( calls(), qr/^rebuild .*\n.*^curl /ms, 'before Apache is asked for /' );
    like( slurp("$T/vhost/apache2.ssl.conf"), qr/^# lazysite-template-rev: \Q@{[ staged_rev() ]}\E$/m, 'the vhost now carries the release\'s revision' );
    like( slurp("$T/findings"), qr/^example\.test\tNOTE: pool vhost rebuilt/m, 'and the quiet report gets one line' );
    like( reg(), qr/^pool=on$/m, 'the site stays on the pool' );

    unlink "$T/calls.log", "$T/findings";
    ( $rc, $out ) = run_fns('pool_sync');
    is( count( qr/^(?:tpl|rebuild) /m, calls() ), 0, 'the next deploy: the vhost is current, no rebuild' );
    ok( curl_calls() ne '', 'but Apache is still asked for /' );
    is( findings_but_limits(), '', 'and the quiet report stays quiet (apart from the limits note, n972)' );

    reset_host( 'lazysite-fcgi', reg => 'pool=on', stale_vhost => 1 );
    spit( "$T/refuse-rebuild", "1\n" );
    ( $rc, $out ) = run_fns('pool_sync');
    like( $out, qr/^FAIL: pool: example\.test: Hestia refused to rebuild the vhost from the release's templates/m, 'a refused rebuild is a FAIL' ) or diag $out;

    # The rebuild did not help: the site is put back, as for a first switch.
    reset_host( 'lazysite-fcgi', reg => 'pool=on' );
    spit( "$T/curl-code", "403\n" );
    ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-app', 'a pooled site whose vhost does not route is put back on lazysite-app' );
    like( $out, qr/^FAIL: pool: example\.test: Apache answered 403 /m, 'with the status' ) or diag $out;
    unlike( reg(), qr/^pool=/m, 'and the key cleared, so the next run tries again' );
};

# SM1510 (0.17.6, edge.explore): the deploy said "pool vhost rebuilt from the release's
# lazysite-fcgi template" and the updater still said "rebuild" for the site, because
# v-change-web-domain-tpl renders the Apache files only and the nginx files (lazysite-proxy)
# kept the older revision. Every file the updater checks must end on the release's templates.
subtest 'SM1510: a pooled site whose nginx files are old is rebuilt in full, and then reads current' => sub {
    reset_host( 'lazysite-fcgi', reg => 'pool=on', stale_nginx => 1 );
    my $lib = "$root/installers/hestia/lazysite-hestia-vhost.sh";
    my $ask = sub { spit( "$T/ask.sh", ". '$lib'\nlzs_vhost_verdict '$T/vhost' '" . staged_rev() . "' '" . staged_proxy_rev() . "'\n" ); scalar qx(bash '$T/ask.sh') };
    is( $ask->(), "rebuild\n", 'the fixture: current Apache file, old nginx files - what the updater reported for edge' );
    my ( $rc, $out ) = run_fns('pool_sync');
    is( $rc, 0, 'runs' ) or diag $out;
    is( count( qr/^rebuild siteuser example\.test yes$/m, calls() ), 1, 'the vhost is rebuilt although the Apache file is current' );
    like( slurp("$T/vhost/nginx.ssl.conf"), qr/^# lazysite-template-rev: \Q@{[ staged_proxy_rev() ]}\E$/m, 'the nginx files carry the proxy template\'s revision' );
    is( $ask->(), "current\n", 'and the updater\'s own verdict on the files is "current"' );
    like( slurp("$T/findings"), qr/^example\.test\tNOTE: pool vhost rebuilt/m, 'one line in the quiet report' );

    unlink "$T/calls.log";
    ( $rc, $out ) = run_fns('pool_sync');
    is( count( qr/^(?:tpl|rebuild) /m, calls() ), 0, 'the next deploy rebuilds nothing' );

    # The first switch to the pool renders the Apache files; the nginx files must follow it.
    reset_host( 'lazysite-app', stale_nginx => 1 );
    ( $rc, $out ) = run_fns('pool_sync');
    is( tpl_now(), 'lazysite-fcgi', 'a lazysite-app site is switched' ) or diag $out;
    is( $ask->(), "current\n", 'and its nginx files end on the release\'s template too' );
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
my %live_pool;
my $OWNER_PID = $$;
sub start_real_pool {
    my ( $name, %o ) = @_;
    my $dir    = "$T/$name";
    my $doc    = $o{doc} // "$T/dom/public_html";
    my $engine = "$dir/engine";
    my $sock   = "$dir/p.sock";
    make_path( "$engine/tools", "$doc/lazysite" );
    File::Copy::copy( "$root/tools/lazysite-pool.pl", "$engine/tools/lazysite-pool.pl" );
    chmod 0755, "$engine/tools/lazysite-pool.pl";
    File::Copy::copy( "$root/tools/pool-limits.defaults", "$engine/tools/pool-limits.defaults" );    # the launcher's defaults go where it goes (n974)
    symlink( "$root/lib",                   "$engine/lib" );
    symlink( "$root/lazysite-processor.pl", "$engine/lazysite-processor.pl" );
    symlink( "$root/lazysite-processor",    "$engine/lazysite-processor" );
    spit( "$engine/SHARED-ENGINE", '' ) unless $o{no_mark};
    my $pid = fork() // TestHelper::cannot_run("fork: $!");
    if ( !$pid ) {
        local %ENV = ( PATH => $ENV{PATH}, DOCROOT => $doc, USER => scalar( getpwuid($<) ), WORKERS => 2,
            MAX_REQUESTS => 500, CGIBIN => $root, SOCKET => $sock, %{ $o{env} // {} } );
        open STDOUT, '>', "$dir/pool.out" or exit 127;
        open STDERR, '>&', \*STDOUT or exit 127;
        setpgrp( 0, 0 );
        POSIX::close($_) for 3 .. 255;
        # SM1534: a pool that is a different GROUP from the web server, as the real pool is a
        # different user from www-data. sg starts it with that group as its primary one, so
        # what it creates is that group's and what Apache's CGI creates is not.
        exec( 'sg', $o{group}, '-c', "exec $^X $engine/tools/lazysite-pool.pl --instance probe --socket $sock --run-dir $dir" ) or exit 127
            if length( $o{group} // '' );
        exec( $^X, "$engine/tools/lazysite-pool.pl", '--instance', 'probe', '--socket', $sock, '--run-dir', $dir ) or exit 127;
    }
    $live_pool{$pid} = $OWNER_PID;
    for ( 1 .. 100 ) { last if -S $sock; select( undef, undef, undef, 0.05 ) }
    return ( $pid, $sock );
}

# N909: STOPPING A POOL CAN NEVER BLOCK. The pool's manager (FCGI::ProcManager) can be left
# spinning forever in its TERM handler: a TERM sent to the whole group also kills the workers,
# the manager reaps the last one before its handler has dropped it from its table, and
# pm_die then calls wait() with no children for ever (pm_wait returns on -1 and the loop
# `while (%PIDS)` never ends). A plain waitpid on it waits as long as the manager does - it
# held the full suite for hours. So: TERM to the group, a bounded WNOHANG poll (about 10 s),
# then KILL to the group and a bounded reap. Whatever is left in the group is swept either way.
sub stop_real_pool {
    my $pid = shift;
    delete $live_pool{$pid};
    kill 'TERM', -$pid;
    my $gone = 0;
    for ( 1 .. 100 ) {
        my $k = waitpid( $pid, POSIX::WNOHANG() );
        if ( $k == $pid || $k < 0 ) { $gone = 1; last }
        select( undef, undef, undef, 0.1 );
    }
    kill 'KILL', -$pid;
    if ( !$gone ) {
        for ( 1 .. 50 ) {
            my $k = waitpid( $pid, POSIX::WNOHANG() );
            last if $k == $pid || $k < 0;
            select( undef, undef, undef, 0.1 );
        }
    }
    return;
}

# Any pool still up when the file ends (a BAIL_OUT, a die) is stopped here; a forked child
# of this test running the END block does nothing.
END { stop_real_pool($_) for grep { $OWNER_PID == $$ } keys %live_pool }

subtest 'the probe is a real request: pool_answers against a REAL pool' => sub {
    eval { require FCGI; 1 } or plan skip_all => 'the perl FCGI module is not installed, so no real pool can run';
    make_path("$T/dom/public_html/lazysite");

    my ( $pid, $sock ) = start_real_pool('good');
    ok( -S $sock, 'the pool started and bound its socket' ) or TestHelper::cannot_run('no pool');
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
    my $ws = IO::Socket::UNIX->new( Local => $web, Listen => 5 ) or TestHelper::cannot_run("socket: $!");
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

# SM1499 (follow-up 2): THE LOG NOISE. Apache's mod_proxy_fcgi logs every line a worker
# writes to stderr in the SITE's error log, as `[proxy_fcgi:error] AH01071: Got error '...
# [INFO] ...'` - one per request for the engine's INFO lines. Plain CGI leaves nothing
# there: mod_cgid hands a script's stderr to the SERVER-WIDE error log (measured with a
# real mod_cgid and a vhost with an ErrorLog of its own), not the vhost's. So the pool
# starts at WARN, from its unit, and the worker keeps that level across requests: FCGI.pm
# replaces %ENV on every Accept, so the engine captures the level at start and puts it
# back (lazysite-processor.pl, $POOL_LOG_LEVEL). It is the level of last resort: the
# request's own LAZYSITE_LOG_LEVEL and the site's log_level win over it.
subtest 'the pool leaves no INFO line on stderr, and WARN and ERROR still arrive' => sub {
    eval { require FCGI; 1 } or plan skip_all => 'the perl FCGI module is not installed, so no real pool can run';
    my $unit = slurp("$root/installers/systemd/lazysite\@.service");
    my ($level) = $unit =~ /^Environment=LAZYSITE_LOG_LEVEL=(\S+)$/m;
    is( $level, 'WARN', 'the tarball unit starts the pool at WARN' );
    like( slurp("$root/debian/lazysite\@.service"), qr/^Environment=LAZYSITE_LOG_LEVEL=WARN$/m, 'and so does the deb\'s' );
    like( $unit, qr/^Environment=LAZYSITE_LOG_LEVEL=WARN\n(?:#[^\n]*\n)*EnvironmentFile=/m, 'before EnvironmentFile=, so the pool conf can raise it' );

    my $n = 0;
    my $site = sub {
        my ($conf) = @_;
        my $doc = "$T/logsite" . ++$n . "/public_html";
        setup_test_site($doc);
        spit( "$doc/lazysite/lazysite.conf", slurp("$doc/lazysite/lazysite.conf") . $conf ) if length $conf;
        spit( "$doc/page$_.md", "---\ntitle: Page $_\n---\nPAGE-$_-BODY\n" ) for 1 .. 6;
        return $doc;
    };
    my $ask = sub {
        my ( $sock, $doc, $path, %extra ) = @_;
        my $r;
        for ( 1 .. 20 ) {
            $r = eval {
                fcgi_request( $sock, { REQUEST_METHOD => 'GET', REDIRECT_URL => $path, REQUEST_URI => $path, DOCUMENT_ROOT => $doc,
                    HTTP_HOST => 'site.test', REMOTE_ADDR => '198.51.100.1', HTTP_USER_AGENT => 'Mozilla/5.0 LogTest', QUERY_STRING => '', %extra } );
            };
            last if $r && length( $r->{stdout} // '' );
            select( undef, undef, undef, 0.3 );
        }
        return $r // { stdout => '', stderr => '' };
    };

    # Before the change: a pool started with no level logs INFO on every rendered page.
    my $d0 = $site->('');
    my ( $p0, $s0 ) = start_real_pool( 'noisy', doc => $d0 );
    my $r0 = $ask->( $s0, $d0, '/page1' );
    like( $r0->{stdout}, qr/PAGE-1-BODY/, 'control: the pool serves a page' ) or diag $r0->{stdout}, $r0->{stderr};
    like( $r0->{stderr}, qr/\[INFO\]/, 'control: a pool with no level writes its INFO line to the stderr Apache logs' );
    stop_real_pool($p0);

    # As the unit starts it.
    my $d1 = $site->('');
    my ( $p1, $s1 ) = start_real_pool( 'quiet', doc => $d1, env => { LAZYSITE_LOG_LEVEL => $level } );
    my $r1 = $ask->( $s1, $d1, '/page2' );
    like( $r1->{stdout}, qr/PAGE-2-BODY/, 'the pool at WARN serves the page' ) or diag $r1->{stdout}, $r1->{stderr};
    unlike( $r1->{stderr}, qr/\[INFO\]/, 'and its INFO line is not on stderr' );
    my $r1b = $ask->( $s1, $d1, '/page3' );
    unlike( $r1b->{stderr}, qr/\[INFO\]/, 'nor on the next request in the same worker (%ENV was replaced, the level is not lost)' );
    my $w = $ask->( $s1, $d1, '/page4', HTTP_X_REMOTE_USER => 'operator' );
    like( $w->{stderr}, qr/\[WARN\].*untrusted auth header ignored/, 'a WARN still reaches stderr' ) or diag $w->{stderr};

    # The request's own level (an Apache SetEnv) is above the pool's.
    my $r2 = $ask->( $s1, $d1, '/page6', LAZYSITE_LOG_LEVEL => 'INFO' );
    like( $r2->{stderr}, qr/\[INFO\]/, 'a request that carries LAZYSITE_LOG_LEVEL=INFO gets its INFO line' );
    stop_real_pool($p1);

    # The site's log_level is above the pool's too: a sysop who asks for INFO gets it.
    my $d3 = $site->("log_level: INFO\n");
    my ( $p3, $s3 ) = start_real_pool( 'conf', doc => $d3, env => { LAZYSITE_LOG_LEVEL => $level } );
    my $r3 = $ask->( $s3, $d3, '/page1' );
    like( $r3->{stdout}, qr/PAGE-1-BODY/, 'a site that says log_level: INFO, pool at WARN: serves' );
    like( $r3->{stderr}, qr/\[INFO\]/, 'and its INFO line is there: the pool\'s level is the default, not a gag' );
    stop_real_pool($p3);

    # The engine's own log files are not touched by any of this: the access record is still written.
    my $log = join '', map { slurp($_) } glob("$d1/lazysite/logs/access-*.jsonl");
    like( $log, qr/"p":"\/page2"/, 'the engine\'s own visitor log still records the request at WARN' );
};

# SM1499 (follow-up 2): THE TEMPLATE, IN REAL APACHE, WITH THE REAL POOL BEHIND IT. The
# defect could not be seen from anything but a real Apache: FallbackResource does not fire
# for a target that is a proxy <Location>. lazysite-fcgi.tpl is rendered the way Hestia
# renders it (its %variables%), run under a real Apache with mod_proxy_fcgi, and asked for
# pages. The control is the same file with the rewrite taken out: Apache's stock answer.
subtest 'lazysite-fcgi.tpl in real Apache sends pages to the real pool, and the rules above it still run first' => sub {
    eval { require FCGI; 1 } or plan skip_all => 'the perl FCGI module is not installed, so no real pool can run';
    my $apache = apache_bin() or plan skip_all => 'apache2 is not installed';
    my $mods = '/usr/lib/apache2/modules';
    for my $m (qw(proxy proxy_fcgi rewrite headers setenvif cgid include dir alias mime mpm_event authz_core)) {
        -f "$mods/mod_$m.so" || -f "$mods/mod_${m}.so" or plan skip_all => "apache module $m not found";
    }

    my $R    = "$T/realapache";
    my $base = "$R/h/u/web/site.test";
    my $doc  = "$base/public_html";
    my $cgi  = "$base/cgi-bin";
    make_path( $cgi, "$R/logs", "$base/stats", "$doc/legacy" );
    setup_test_site($doc);
    make_path("$base/document_errors");
    spit( "$base/stats/report.txt",         "STATS-FILE\n" );
    spit( "$base/document_errors/404.html", "ERROR-DOC\n" );
    spit( "$doc/static.txt",         "STATIC-FILE\n" );
    spit( "$doc/legacy/index.shtml", "LEGACY-HOME\n" );
    spit( "$doc/about.md",           "---\ntitle: About\n---\nABOUT-BODY\n" );
    # The auth wrapper and every CGI stand in as one script that says it ran.
    spit( "$cgi/lazysite-auth.pl", "#!/bin/sh\nprintf 'Status: 200 OK\\r\\nContent-type: text/plain\\r\\n\\r\\nWRAPPER-ANSWERED %s\\n' \"\$REQUEST_URI\"\n", 0755 );

    # SM1534 (ruling 341): the pool's front door is on, as the template needs it, and its cgi-bin is
    # the one above, so the wrapper stand-in is what a relay of the wrapper surface runs.
    my ( $ppid, $psock ) = start_real_pool( 'realapache-pool', doc => $doc, env => { FRONT_DOOR => 1, CGIBIN => $cgi } );
    ok( -S $psock, 'the pool is up' ) or TestHelper::cannot_run('no pool');

    # N909: every Apache run takes its own free port, so a predecessor that has not let go of
    # its port yet cannot make the next one fail to bind.
    my $PORT;
    my $free_port = sub {
        require IO::Socket::INET;
        my $s = IO::Socket::INET->new( LocalAddr => '127.0.0.1', Proto => 'tcp' ) or die 'no port';
        my $p = $s->sockport;
        close $s;
        return $p;
    };
    my @started;    # every conf an Apache was started from, stopped on every path
    my $apache_down;
    my $ok = eval {

    # The template as Hestia renders it, with this test's paths for its log files and socket.
    my $tpl = slurp("$root/installers/hestia/lazysite-fcgi.tpl");
    my %v = ( ip => '127.0.0.1', web_port => '@@PORT@@', domain_idn => 'site.test', domain => 'site.test', alias_string => '',
        email => 'webmaster@site.test', docroot => $doc, home => "$R/h", user => 'u', group => 'u', web_system => 'apache2' );
    $tpl =~ s/%(\w+)%/exists $v{$1} ? $v{$1} : "%$1%"/ge;
    $tpl =~ s{/var/log/apache2/domains/}{$R/logs/}g;
    $tpl =~ s{/run/lazysite/site\.test\.sock}{$psock}g;
    unlike( $tpl, qr/%\w+%/, 'every Hestia variable in the template was filled in' ) or diag join ' ', $tpl =~ /(%\w+%)/g;
    my ($rule) = $tpl =~ m{^(\s*RewriteCond %\{REQUEST_URI\} !\^/\(\?:cgi-bin\|dav\|lazysite\|lazysite-pool\)\(\?:/\|\$\)\n(?:\s*#[^\n]*\n|\s*RewriteCond [^\n]*\n)*\s*RewriteRule \^ /lazysite-pool \[PT,L\]\n)}m;
    ok( $rule, 'the template carries the pool rewrite' ) or TestHelper::cannot_run('no rewrite in the template');
    ( my $without = $tpl ) =~ s/\Q$rule\E//;
    my ($fallback) = $tpl =~ m{^\s*(FallbackResource /lazysite-pool)$}m;
    ok( $fallback, 'and keeps FallbackResource after it, as a backstop' );
    ok( index( $tpl, $rule ) < index( $tpl, $fallback ), 'the rewrite is before FallbackResource' );

    my $conf = sub {
        my ( $name, $vhost ) = @_;
        ( my $v = $vhost ) =~ s/\@\@PORT\@\@/$PORT/g;
        my @load = map { "LoadModule ${_}_module $mods/mod_$_.so\n" } qw(mpm_event authz_core authz_host alias mime dir rewrite headers setenvif proxy proxy_fcgi cgid include);
        spit( "$R/$name.conf",
              "ServerRoot /etc/apache2\nServerName 127.0.0.1\nListen 127.0.0.1:$PORT\nPidFile $R/$name.pid\n"
            . "ErrorLog $R/logs/$name-global-error.log\nScriptSock $R/$name.cgisock\n"
            . join( '', @load )
            . "TypesConfig /etc/mime.types\n"
            . "LogFormat \"%h %l %u %t \\\"%r\\\" %>s %b\" combined\nLogFormat \"%O %I\" bytes\n"
            . "<Directory \"$R\">\n    Require all granted\n</Directory>\n"
            . $v );
        return "$R/$name.conf";
    };
    my $get = sub {
        my ( $path, @h ) = @_;
        my $out = qx{curl -s --max-time 20 --path-as-is -o - -w '\\nSTATUS=%{http_code}' @{[ map { "-H '$_'" } @h ]} http://127.0.0.1:$PORT$path 2>&1};
        my ($st) = $out =~ /STATUS=(\d+)\s*\z/;
        $out =~ s/\nSTATUS=\d+\s*\z//;
        return { status => $st // 0, body => $out };
    };
    # Stop one Apache and wait, bounded, until it has really gone; then KILL what is left.
    $apache_down = sub {
        my ( $name, $c ) = @_;
        my $pidfile = "$R/$name.pid";
        my ($apid) = ( -f $pidfile ? slurp($pidfile) : '' ) =~ /^(\d+)/;
        stop_apache_conf($c);
        for ( 1 .. 100 ) {
            last unless -f $pidfile || ( $apid && kill( 0, $apid ) );
            select( undef, undef, undef, 0.1 );
        }
        if ( $apid && kill( 0, $apid ) ) {
            diag "apache ($name) did not stop in 10 s: killed";
            kill 'KILL', $apid;
            select( undef, undef, undef, 0.3 );
            unlink $pidfile;
        }
    };
    my $run = sub {
        my ( $name, $vhost, $code ) = @_;
        $PORT = $free_port->();
        my $c = $conf->( $name, $vhost );
        push @started, [ $name, $c ];
        my ( $rc, $msg ) = start_apache_conf($c);
        if ($rc) { diag $msg; fail("apache would not start ($name)"); $apache_down->( $name, $c ); return }
        for ( 1 .. 50 ) { last if $get->('/static.txt')->{status}; select( undef, undef, undef, 0.1 ) }
        eval { $code->() };
        my $err = $@;
        $apache_down->( $name, $c );
        die $err if $err;
    };

    # Control: the template without the rewrite - what 0.17.5 shipped.
    $run->( 'old', $without, sub {
        my $r = $get->('/');
        isnt( $r->{status}, 200, 'control: without the rewrite, / is not answered by the pool' );
        unlike( $r->{body}, qr/Home page\./, 'control: the home page is not served' );
        my $p = $get->('/about');
        isnt( $p->{status}, 200, 'control: nor /about' );
        is( $get->('/static.txt')->{body}, "STATIC-FILE\n", 'control: a static file is served from disk' );
    } );

    $run->( 'new', $tpl, sub {
        my $r = $get->('/');
        is( $r->{status}, 200, '/ is answered 200' ) or diag $r->{body};
        like( $r->{body}, qr/Home page\./, 'by the pool: the real page' );
        $r = $get->('/about');
        is( $r->{status}, 200, '/about is answered 200' );
        like( $r->{body}, qr/ABOUT-BODY/, 'by the pool' );
        $r = $get->('/nothing-here');
        is( $r->{status}, 404, 'a path with no page is 404' );
        like( $r->{body}, qr/Not found\./, 'by the engine\'s own 404 page, not Apache\'s stock one' );
        unlike( $r->{body}, qr/<h1>Not Found<\/h1>/, 'not the stock page' );

        is( $get->('/static.txt')->{body}, "STATIC-FILE\n", 'a file on disk is still served from disk' );
        is( $get->('/lazysite/lazysite.conf')->{status}, 404, '/lazysite/ is still refused, with the 404 the template\'s own first rule gives (SM1685), and never reaches the pool' );
        like( $get->('/legacy/')->{body}, qr/LEGACY-HOME/, 'a directory with a DirectoryIndex file is still answered by Apache' );
        # The rewrite runs before mod_alias: Hestia's own Alias directories must not be taken by it.
        is( $get->('/vstats/report.txt')->{body}, "STATS-FILE\n", '/vstats/ is still Hestia\'s statistics Alias' );
        is( $get->('/error/404.html')->{body}, "ERROR-DOC\n", 'and /error/ its error documents Alias' );

        # What ran first still does. SM1534 (ruling 341): and what it sends on is the pool's front
        # door, not a CGI of Apache's: a source-type URL and a session-bearing request are decided
        # in the worker, and /cgi-bin/ is the pool's surfaces (the wrapper stand-in is run by the relay).
        my $src = $get->('/about.md');
        unlike( $src->{body}, qr/^title: About/m, 'SM797: a source-type URL is not served from disk as source' );
        like( $src->{body}, qr/ABOUT-BODY/, 'it is the engine\'s answer: the page asked for by its source name' );
        unlike( $src->{body}, qr/WRAPPER-ANSWERED/, 'by the pool, no CGI of Apache\'s' );
        my $ck = $get->( '/about', 'Cookie: lazysite_auth=abc' );
        like( $ck->{body}, qr/ABOUT-BODY/, 'a request with a session cookie is the pool\'s: answered in the worker' );
        unlike( $ck->{body}, qr/WRAPPER-ANSWERED/, 'and never a CGI of Apache\'s' );
        like( $get->('/cgi-bin/lazysite-auth.pl')->{body}, qr/WRAPPER-ANSWERED/, '/cgi-bin/ is the pool\'s: the front door relays the wrapper surface' );
        unlike( $get->('/lazysite-pool')->{body} // '', qr/WRAPPER-ANSWERED/, 'a direct request for /lazysite-pool is not the wrapper' );
    } );
        1;
    };
    my $err = $@;
    # Whatever happened above, nothing this subtest started is left running.
    for my $a (@started) { $apache_down->(@$a) }
    stop_real_pool($ppid);
    die $err unless $ok;
};

# SM1534 (ruling 341): EVERY DYNAMIC REQUEST OF A POOLED HESTIA SITE GOES THROUGH THE POOL.
#
# The template sent the pool page renders and the Odoo endpoint, and left the form handler, the
# manager API, MCP, DAV and every session-bearing request to Apache's own CGI, which runs as
# www-data: each store file they wrote was www-data's, whatever the pool ran as (0.17.9 on edge,
# P3 and P4), and `lazysite check` named each one. This is the real template, in a real Apache,
# in front of a real pool with its front door on, with the real form handler, manager API and
# wrapper behind it.
#
# HOW A NON-ROOT TEST TELLS THE POOL'S USER FROM APACHE'S. Both run as the one test user, so a
# file's owner cannot differ; its GROUP can. The pool is started with sg in another group the
# user belongs to (the pool's identity here), Apache and the CGI it runs are in the user's own,
# and a file's group says who wrote it. Skipped, saying so, where the user has no second group.
# Against the template before this change the form post, the manager call and the signed-in
# page are all Apache's CGI, and every group assertion below fails.
subtest 'SM1534: a form post, a manager call and a signed-in page reach the pool, and what they write is the pool user\'s' => sub {
    eval { require FCGI; 1 } or plan skip_all => 'the perl FCGI module is not installed, so no real pool can run';
    my $apache = apache_bin() or plan skip_all => 'apache2 is not installed';
    my $mods = '/usr/lib/apache2/modules';
    for my $m (qw(proxy proxy_fcgi rewrite headers setenvif cgid include dir alias mime mpm_event authz_core)) {
        -f "$mods/mod_$m.so" or plan skip_all => "apache module $m not found";
    }
    my @gids  = split ' ', "$)";
    my $mine  = shift @gids;
    my ($alt) = grep { $_ != $mine && defined getgrgid($_) && system( 'sg', scalar getgrgid($_), '-c', 'true' ) == 0 } @gids;
    defined $alt or plan skip_all => 'the test user has no second group to start the pool in, so the pool cannot be told from Apache';
    my $altname = getgrgid($alt);

    my $site  = site_tempdir( extensions => 1 );    # <t>/site/public_html, <t>/site/extensions
    ( my $dom = $site ) =~ s{/public_html\z}{};
    ( my $tmp = $dom ) =~ s{/site\z}{};
    my $home = "$tmp/h";
    make_path("$home/u/web");
    symlink( $dom, "$home/u/web/site.test" ) or TestHelper::cannot_run("symlink: $!");
    make_path( "$tmp/logs", "$dom/cgi-bin", "$site/lazysite/auth", "$site/lazysite/forms", "$dom/stats", "$dom/document_errors" );
    my $cgi = "$dom/cgi-bin";
    # The surfaces, each a one-line shim that runs the checkout's own file with the perl that is running this
    # test (Apache's CGI and the pool's relay both run these): the checkout's modules are on that perl, not on /usr/bin/perl.
    for my $c ( [ 'lazysite-processor.pl', 'lazysite-processor.pl' ], [ 'lazysite-auth.pl', 'lazysite-auth.pl' ],
        [ 'lazysite-manager-api.pl', 'lazysite-manager-api.pl' ], [ 'form-handler.pl', 'extensions/form-handler.pl' ] ) # bare-name-on-purpose: the CGI wrapper file name in cgi-bin, not a conf entry
    {
        spit( "$cgi/$c->[0]", "#!$^X\nexec { \$^X } \$^X, '$root/$c->[1]', \@ARGV or die \"exec: \$!\";\n", 0755 );
    }

    # The site: a form, an operator, a page.
    my $SECRET = 'e' x 64;
    spit( "$site/lazysite/lazysite.conf", "site_name: T\nmanager: enabled\nextensions:\n  - extensions/data.pl\n  - extensions/form-handler.pl\n" );    # SM1673: the handler is on when it is listed
    spit( "$site/lazysite/auth/.secret", "$SECRET\n", 0600 );
    spit( "$site/lazysite/forms/.secret", ( 'b' x 64 ) . "\n", 0600 );
    spit( "$site/lazysite/forms/handlers.conf", "handlers:\n  - id: store\n    type: file\n    name: Store\n" );
    spit( "$site/lazysite/forms/contact.conf", "spam_dwell: off\nrate_limit: off\ntargets:\n  - handler: store\n" );
    spit( "$site/lazysite/auth/users", join '', map {"$_:x\n"} qw(boss mem) );
    TestHelper::grant_caps( $site, 'boss', qw(ui manage_users) );
    spit( "$site/index.md", "---\ntitle: Home\n---\nHOME-BODY\n" );
    spit( "$site/about.md", "---\ntitle: About\n---\nABOUT-BODY\n" );
    spit( "$site/static.txt", "STATIC\n" );
    my $sid = substr( Digest::SHA::hmac_sha256_hex( 'sid-boss', 'y' ), 0, 16 );
    my $cookie_pay = join ':', 'boss', time(), $sid, '';
    my $COOKIE = "lazysite_auth=$cookie_pay:" . Digest::SHA::hmac_sha256_hex( $cookie_pay, $SECRET );
    my $CSRF = Digest::SHA::hmac_sha256_hex( 'csrf:boss:' . int( time() / 3600 ), $SECRET );

    # WebDAV is a stand-in that says what it was handed: the method, SCRIPT_NAME, PATH_INFO, the
    # Authorization header (its own Basic auth) and whether the request was HTTPS.
    spit( "$cgi/lazysite-dav.pl", "#!$^X\nprint \"Status: 207 Multi-Status\\r\\nContent-Type: text/plain\\r\\n\\r\\n\";\n"
        . "print \"M=\$ENV{REQUEST_METHOD} SN=\$ENV{SCRIPT_NAME} PI=\$ENV{PATH_INFO} AUTH=\$ENV{HTTP_AUTHORIZATION} HTTPS=\$ENV{HTTPS}\\n\";\n", 0755 );

    my $gid_of = sub { my @st = stat $_[0]; return @st ? $st[5] : undef };
    my ( $apid, $psock ) = start_real_pool( 'realapache-sm1534-pool', doc => $site, group => $altname,
        env => { FRONT_DOOR => 1, CGIBIN => $cgi } );
    ok( -S $psock, 'the pool is up, in its own group' ) or TestHelper::cannot_run('no pool');

    my $PORT;
    my @started;
    my $down;
    my $ok = eval {
        my $tpl = slurp("$root/installers/hestia/lazysite-fcgi.tpl");
        my %v = ( ip => '127.0.0.1', web_port => '@@PORT@@', domain_idn => 'site.test', domain => 'site.test', alias_string => '',
            email => 'webmaster@site.test', docroot => $site, home => $home, user => 'u', group => 'u', web_system => 'apache2' );
        $tpl =~ s/%(\w+)%/exists $v{$1} ? $v{$1} : "%$1%"/ge;
        $tpl =~ s{/var/log/apache2/domains/}{$tmp/logs/}g;
        $tpl =~ s{/run/lazysite/site\.test\.sock}{$psock}g;
        require IO::Socket::INET;
        my $s = IO::Socket::INET->new( LocalAddr => '127.0.0.1', Proto => 'tcp' ) or die 'no port';
        $PORT = $s->sockport;
        close $s;
        ( my $v = $tpl ) =~ s/\@\@PORT\@\@/$PORT/g;
        my @load = map { "LoadModule ${_}_module $mods/mod_$_.so\n" } qw(mpm_event authz_core authz_host alias mime dir rewrite headers setenvif proxy proxy_fcgi cgid include);
        my $c = "$tmp/a.conf";
        spit( $c, "ServerRoot /etc/apache2\nServerName 127.0.0.1\nListen 127.0.0.1:$PORT\nPidFile $tmp/a.pid\n"
            . "ErrorLog $tmp/logs/global-error.log\nScriptSock $tmp/a.cgisock\n" . join( '', @load )
            . "TypesConfig /etc/mime.types\nLogFormat \"%h %l %u %t \\\"%r\\\" %>s %b\" combined\nLogFormat \"%O %I\" bytes\n"
            . "<Directory \"$tmp\">\n    Require all granted\n</Directory>\n" . $v );
        push @started, $c;
        my ( $rc, $msg ) = start_apache_conf($c);
        die "apache would not start: $msg\n" if $rc;
        my $get = sub {
            my ( $method, $path, $body, @h ) = @_;
            my @cmd = ( 'curl', '-s', '-i', '--max-time', '20', '--path-as-is', '-X', $method, ( map { ( '-H', $_ ) } @h ),
                ( defined $body ? ( '--data-binary', $body ) : () ), "http://127.0.0.1:$PORT$path" );
            my $out = qx{@{[ join ' ', map { "'" . ( s/'/'\\''/gr ) . "'" } @cmd ]} 2>/dev/null};
            my ($st) = $out =~ m{\AHTTP/\S+ (\d{3})};
            my ( $head, $b ) = split /\r?\n\r?\n/, $out, 2;
            return { status => $st // 0, head => $head // '', body => $b // '' };
        };
        for ( 1 .. 50 ) { last if $get->( 'GET', '/static.txt' )->{status}; select( undef, undef, undef, 0.1 ) }    # Apache's own file: the pool is not asked

        # THE SIGNED-IN PAGE FIRST: the visitor log is created by whichever request comes first.
        my $page = $get->( 'GET', '/about', undef, "Cookie: $COOKIE" );
        is( $page->{status}, 200, 'a signed-in page is answered' ) or diag $page->{head}, $page->{body};
        like( $page->{body}, qr/ABOUT-BODY/, 'with its content' );
        my @logs = glob("$site/lazysite/logs/access-*.jsonl");
        ok( scalar @logs, 'and the visitor log was written' ) or diag join ' ', glob("$site/lazysite/*");
        is( $gid_of->( $logs[0] // '/nonexistent' ), $alt, 'by the pool: the log is the pool\'s group, not Apache\'s CGI' );

        # THE FORM POST.
        my $ts = time - 10;
        my $tk = TestHelper::bound_form_token( 'b' x 64, $ts, 'contact', '' );
        my $form = $get->( 'POST', '/cgi-bin/form-handler.pl', "_form=contact&name=x&_hp=&_ts=$ts&_tk=$tk",
            'Content-Type: application/x-www-form-urlencoded', 'Accept: application/json' );
        like( $form->{body}, qr/"ok"\s*:\s*1/, 'a form post is accepted' ) or diag $form->{head}, $form->{body};
        my $sub = "$site/lazysite/forms/submissions/contact.jsonl";
        ok( -f $sub, 'and stored' );
        is( $gid_of->($sub), $alt, 'by the pool: the submission file is the pool\'s group' );

        # THE MANAGER API.
        my $api = $get->( 'POST', '/cgi-bin/lazysite-manager-api.pl?action=user-revoke', '{"username":"mem"}',
            "Cookie: $COOKIE", "X-CSRF-Token: $CSRF", 'Content-Type: application/json' );
        like( $api->{body}, qr/"ok"\s*:\s*(?:1|true)/, 'a manager call is answered for the operator' ) or diag $api->{head}, $api->{body};
        my $rev = "$site/lazysite/auth/revoked.json";
        ok( -f $rev, 'and wrote its store' ) or diag join ' ', glob("$site/lazysite/auth/*");
        is( $gid_of->($rev), $alt, 'by the pool: the store file is the pool\'s group' );

        # A forged identity header opens nothing, and the CGI directory is not Apache's to run.
        my $forged = $get->( 'POST', '/cgi-bin/lazysite-manager-api.pl?action=whoami', '{}', 'X-Remote-User: boss', 'LAZYSITE_AUTH_TRUSTED: 1' );
        unlike( $forged->{body}, qr/"user"\s*:\s*"boss"/, 'a client-sent X-Remote-User is nobody' );

        # WEBDAV, over TLS, from the SSL template (lazysite-fcgi.stpl) in the same Apache's arrangement: a
        # method Apache does not know reaches the pool, the Authorization header arrives for DAV's own Basic
        # auth, the pool is told /dav and the decoded rest of the path, and HTTPS is Apache's own TLS.
        my $certs = "$tmp/certs";
        ApacheHarness::make_certs( $certs, 'site.test' );
        my $stpl = slurp("$root/installers/hestia/lazysite-fcgi.stpl");
        my $sport;
        {
            my $ss = IO::Socket::INET->new( LocalAddr => '127.0.0.1', Proto => 'tcp' ) or die 'no port';
            $sport = $ss->sockport;
            close $ss;
        }
        my %sv = ( %v, web_ssl_port => $sport, web_port => $sport, sdocroot => $site, ssl_crt => "$certs/site.test.crt",
            ssl_key => "$certs/site.test.key", ssl_ca_str => '#', ssl_ca => 'none' );
        $stpl =~ s/%(\w+)%/exists $sv{$1} ? $sv{$1} : "%$1%"/ge;
        $stpl =~ s{/var/log/apache2/domains/}{$tmp/logs/s-}g;
        $stpl =~ s{/run/lazysite/site\.test\.sock}{$psock}g;
        my $sc = "$tmp/s.conf";
        my @sload = map { "LoadModule ${_}_module $mods/mod_$_.so\n" } qw(mpm_event authz_core authz_host alias mime dir rewrite headers setenvif proxy proxy_fcgi cgid include ssl socache_shmcb);
        spit( $sc, "ServerRoot /etc/apache2\nServerName 127.0.0.1\nListen 127.0.0.1:$sport\nPidFile $tmp/s.pid\n"
            . "ErrorLog $tmp/logs/s-global-error.log\nScriptSock $tmp/s.cgisock\n" . join( '', @sload )
            . "TypesConfig /etc/mime.types\nLogFormat \"%h %l %u %t \\\"%r\\\" %>s %b\" combined\nLogFormat \"%O %I\" bytes\n"
            . "<Directory \"$tmp\">\n    Require all granted\n</Directory>\n" . $stpl );
        push @started, $sc;
        my ( $src, $smsg ) = start_apache_conf($sc);
        die "apache (ssl) would not start: $smsg\n" if $src;
        my $dav;
        for ( 1 .. 40 ) {
            $dav = qx{curl -sk --max-time 20 --path-as-is -X PROPFIND -H 'Authorization: Basic YTpi' -H 'Depth: 1' https://127.0.0.1:$sport/dav/a%20b/c.md 2>/dev/null};
            last if $dav =~ /M=PROPFIND/;
            select( undef, undef, undef, 0.25 );
        }
        like( $dav, qr{M=PROPFIND SN=/dav PI=/a b/c\.md }, 'DAV over TLS: the method, SCRIPT_NAME=/dav and the decoded rest of the path reach the surface' ) or diag $dav;
        like( $dav, qr/AUTH=Basic YTpi /, 'with the Authorization header, for its own Basic auth' );
        like( $dav, qr/HTTPS=on\b/, 'and HTTPS from Apache\'s own TLS, which the pool passes on' );
        1;
    };
    my $err = $@;
    stop_apache_conf($_) for @started;
    for ( 1 .. 100 ) { last unless -f "$tmp/a.pid"; select( undef, undef, undef, 0.1 ) }
    stop_real_pool($apid);
    die $err unless $ok;
};

# Ruling 310: a site already on the pool as www-data (what the deploy wrote until 0.17.8) is
# moved to the site's own user, once; a USER= an operator chose is theirs; the second run
# changes nothing.
subtest 'an existing www-data pool conf is migrated to the site user, idempotently' => sub {
    reset_host( 'lazysite-fcgi', reg => 'pool=on' );
    my $conf = "$T/pools/example.test.conf";
    spit( $conf, "# a conf an older deploy wrote\nDOCROOT=$T/dom/public_html\nUSER=www-data\nGROUP=www-data\nCGIBIN=$T/dom/cgi-bin\nWORKERS=5\n", 0640 );
    spit( "$T/state/active/lazysite\@example.test.service", "1\n" );    # the old pool is running
    my ( $rc, $out ) = run_fns('pool_sync');
    is( $rc, 0, 'the deploy runs' ) or diag $out;
    my $c = slurp($conf);
    like( $c, qr/^USER=siteuser$/m, 'USER= is now the site user' );
    unlike( $c, qr/^USER=www-data$/m, 'no longer www-data' );
    like( $c, qr/^GROUP=www-data$/m, 'GROUP=www-data stays (the socket\'s group, and the pool\'s one supplementary group)' );
    like( $c, qr/^WORKERS=5$/m, 'a tuned WORKERS= survives' );
    like( $c, qr/^# a conf an older deploy wrote$/m, 'and the comment' );
    is( sprintf( '%04o', ( stat $conf )[2] & 07777 ), '0640', 'with the file\'s mode' );
    like( $out, qr/pool: now runs as siteuser, the site's own user/, 'the console says so' );
    like( calls(), qr/systemctl restart lazysite\@example\.test\.service/, 'and the pool is restarted' ) or diag calls();

    unlink "$T/calls.log", "$T/findings";
    my $before = slurp($conf);
    ( $rc, $out ) = run_fns('pool_sync');
    is( slurp($conf), $before, 'the second run leaves the conf byte for byte' );
    unlike( $out, qr/now runs as/, 'and says nothing of a migration' );

    # A USER= that is neither the old default nor the site user was chosen by someone.
    spit( $conf, "DOCROOT=$T/dom/public_html\nUSER=tuned-user\nGROUP=www-data\nCGIBIN=$T/dom/cgi-bin\n" );
    ( $rc, $out ) = run_fns('pool_sync');
    like( slurp($conf), qr/^USER=tuned-user$/m, 'a tuned USER= is left alone' );
};

# SM1534 (ruling 341): the lazysite-fcgi template sends the pool every dynamic request, so the pool
# must route them (FRONT_DOOR=1). A conf the deploy writes says so; a conf an older deploy wrote has no
# such line and gets one, before the pool is restarted and so before the vhost is rebuilt.
subtest 'SM1534: the pool conf carries FRONT_DOOR=1, new or migrated, once' => sub {
    reset_host('lazysite-app');
    run_fns('pool_sync');
    like( slurp("$T/pools/example.test.conf"), qr/^FRONT_DOOR=1$/m, 'a conf the deploy writes: FRONT_DOOR=1' );

    reset_host( 'lazysite-fcgi', reg => 'pool=on' );
    my $conf = "$T/pools/example.test.conf";
    spit( $conf, "# a conf an older deploy wrote\nDOCROOT=$T/dom/public_html\nUSER=siteuser\nGROUP=www-data\nCGIBIN=$T/dom/cgi-bin\nWORKERS=5\n", 0640 );
    my ( $rc, $out ) = run_fns('pool_sync');
    is( $rc, 0, 'the deploy runs' ) or diag $out;
    my $c = slurp($conf);
    is( count( qr/^FRONT_DOOR=1$/m, $c ), 1, 'an older conf gets one FRONT_DOOR=1 line' );
    like( $c, qr/^WORKERS=5$/m, 'and keeps what the operator tuned' );
    unlike( $c, qr/^WORKERS=3$/m, 'an existing conf\'s WORKERS= is not changed to the new default (ruling 345)' );
    is( sprintf( '%04o', ( stat $conf )[2] & 07777 ), '0640', 'with its mode' );
    like( $out, qr/pool: now routes every request itself \(FRONT_DOOR=1; ruling 341\)/, 'the console says so' );
    my $before = $c;
    ( $rc, $out ) = run_fns('pool_sync');
    is( slurp($conf), $before, 'the second run leaves the conf byte for byte' );
    unlike( $out, qr/now routes every request/, 'and says nothing of it' );

    # A line that says no cannot work with the template: it is changed. One that says yes is not touched.
    for my $no (qw(0 false OFF)) {
        spit( $conf, "DOCROOT=$T/dom/public_html\nUSER=siteuser\nGROUP=www-data\nCGIBIN=$T/dom/cgi-bin\nFRONT_DOOR=$no\nWORKERS=3\n" );
        run_fns('pool_sync');
        $c = slurp($conf);
        like( $c, qr/^FRONT_DOOR=1$/m, "FRONT_DOOR=$no becomes 1" );
        unlike( $c, qr/^FRONT_DOOR=$no$/m, "and the old line is gone" );
        like( $c, qr/^WORKERS=3$/m, 'beside the tuned value' );
    }
    spit( $conf, "DOCROOT=$T/dom/public_html\nUSER=siteuser\nGROUP=www-data\nCGIBIN=$T/dom/cgi-bin\nFRONT_DOOR=yes\n" );
    $before = slurp($conf);
    run_fns('pool_sync');
    is( slurp($conf), $before, 'FRONT_DOOR=yes already says it: untouched' );
};

done_testing();

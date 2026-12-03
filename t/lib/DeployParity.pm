package DeployParity;

# n958 / SM1540 step 2 (ruling 358): THE PARITY HARNESS.
#
# `lazysite-hestia-domain deploy` is a port of installers/hestia/lazysite-hestia-deploy.sh,
# function by function. This library runs one shell function (the script sourced in its
# functions-only mode, LAZYSITE_DEPLOY_FUNCTIONS_ONLY=1) and the Perl sub of the same name
# (the tool loaded with `do`) against the SAME fixture, and returns, for each side:
#
#   rc     the exit status (a shell function's return, or its `exit`; a Perl sub returns
#          true for success and so maps to 0, false to 1; `exit` is its own status)
#   out    stdout          err    stderr
#   calls  the stub-call log: one line per host command, in the order they ran
#   files  every file, directory and symlink the run left in the fixture: type, mode, content
#   vars   the named globals the function sets (POOL_WHY, PROBE_WHY ...), read after it ran
#
# and compares them. A difference that is MEANT (a path that is /usr/local/lib in the tarball
# and /usr/share in the deb, a launcher the deb package ships and the script installs) is
# declared in the test, as a named substitution applied to the shell side; a declared
# difference that does not occur is itself a failure, so a declaration cannot go stale or
# loosen the comparison unseen. The only normalisation done for every test is of the clock and
# the process, which no fixture can fix: the stamp in a backup name (`.bak-20261202021500`
# becomes `.bak-STAMP`); the time at the head of each line install.pl writes to the site's audit
# log, the time of the install in the state file, and the modification times the extension
# cache records (`TIMESTAMP`, `EPOCH`); and the process id in the name of a temporary file or of
# install.pl's temporary manifest in a printed line (`.tmp.PID`). t/tools/870 holds each, and
# that none reaches another file.
#
# THE FIXTURE (one tree, rebuilt before each side so both start from the same state):
#   etc/lazysite/{sites.d,pools,daemon}   the registry, the pool confs, the daemon confs
#   etc/systemd/system, lib/lazysite/tools   the unit and the launcher the script installs
#   run/                                   the pool sockets
#   hestia/{bin,data/templates/web/...,data/users/USER/web.conf}   a stand-in Hestia
#   home/USER/web/DOMAIN/{public_html,cgi-bin,tools}, home/USER/conf/web/DOMAIN   the site
#   bin/                                   the PATH stubs, each logging its argv to calls.log:
#       systemctl (state in state/), a2enmod, curl, sudo (drops -u USER), id (-u is 0),
#       chown, perl (the FCGI check is scripted; everything else is the real perl)
#   hestia/bin/                            v-list-user, v-change-web-domain-tpl,
#       v-change-web-domain-proxy-tpl, v-rebuild-web-domain (they rewrite web.conf and render
#       the vhost files as Hestia does)
#   script/                                flag files that script the stubs' answers
# runuser and apache2ctl are not stubbed: the script calls neither (it uses sudo and a2enmod).
#
# A stand-in FastCGI server (standin_start) answers on the pool socket in the fixture, in the
# mode the test names, so pool_answers is exercised for real on both sides.
use strict;
use warnings;
use Exporter 'import';
use Cwd ();
use File::Basename qw(dirname);
use File::Find ();
use File::Path qw(make_path remove_tree);
use File::Temp ();
use POSIX      ();
use Socket qw(AF_UNIX SOCK_STREAM sockaddr_un);
use Test::More ();
use TestHelper qw(repo_root run_child);

our @EXPORT_OK = qw(spit slurp says captured);

# says( FN, ARGS ) and captured( FN, ARGS ) are the commands of a shell function that answers
# on stdout, and of the Perl sub of the same name that returns the value (undef where the
# shell prints nothing). `says` compares what each prints; `captured` compares what the
# script's callers see, `v="$(fn ...)"`, where command substitution drops trailing newlines
# (GNU sed prints a last line with no newline without one). Both return the options parity()
# takes.
sub says {
    my ( $fn, @a ) = @_;
    my $q = join( ' ',  map {"'$_'"} @a );
    my $p = join( ', ', map {"'$_'"} @a );
    return ( fn => $fn, args => \@a, shell => "$fn $q", perl => "my \$v = main::$fn($p); print qq(\$v\\n) if defined \$v; 1" );
}

sub captured {
    my ( $fn, @a ) = @_;
    my $q = join( ' ',  map {"'$_'"} @a );
    my $p = join( ', ', map {"'$_'"} @a );
    return ( fn => $fn, args => \@a, shell => qq{v="\$($fn $q)"; printf '%s\\n' "\$v"}, perl => "my \$v = main::$fn($p); print( ( \$v // '' ) . qq(\\n) ); 1" );
}

sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; my $s = <$fh>; close $fh; return $s }

sub spit {
    my ( $p, $b, $m ) = @_;
    make_path( dirname($p) );
    open my $fh, '>', $p or die "$p: $!";
    print {$fh} $b;
    close $fh;
    chmod $m // 0644, $p;
    return;
}

my $OWNER_PID = $$;
my %STANDIN;

# Any stand-in still up when the test file ends is stopped here (the owner process only).
END { kill 'TERM', keys %STANDIN if $OWNER_PID == $$; waitpid $_, 0 for keys %STANDIN }

sub new {
    my ( $class, %o ) = @_;
    my $repo = repo_root();
    my $T    = Cwd::realpath( File::Temp::tempdir( CLEANUP => 1 ) );
    my $self = bless {
        repo   => $repo,
        T      => $T,
        R      => "$T/fx",
        H      => "$T/h",
        tool   => $ENV{DP_TOOL_OVERRIDE} || "$repo/tools/lazysite-hestia-domain.pl",    # the override is for proving a test fails on an older tool
        deploy => $ENV{DP_DEPLOY_OVERRIDE} || "$repo/installers/hestia/lazysite-hestia-deploy.sh",    # the override is for proving a test fails on an older script
        user   => 'siteuser',
        domain => 'example.test',
        prog   => 'lazysite-hestia-domain deploy',
        %o,
    }, $class;
    make_path( $self->{H} );
    spit( "$self->{H}/perl-run.pl", $self->_perl_runner );
    if ( $self->{rollout} ) {

        # n960 / SM1540 step 3: the same harness, for the updater. `rollout => 1` makes the shell
        # side lazysite-hestia-update-all.sh (sourced with LAZYSITE_UPDATE_FUNCTIONS_ONLY=1) and
        # the Perl side the same tool's rollout subs; the fixture is the one below.
        $self->{deploy}  = $ENV{DP_UPDATER_OVERRIDE} || "$repo/installers/hestia/lazysite-hestia-update-all.sh";    # the override is for proving a test fails on an older script
        $self->{deploy_script} = $ENV{DP_DEPLOY_OVERRIDE} || "$repo/installers/hestia/lazysite-hestia-deploy.sh";    # what a whole run's per-site deploy runs
        $self->{prog}    = 'lazysite-hestia-domain rollout';
        $self->{guard}   = 'LAZYSITE_UPDATE_FUNCTIONS_ONLY';
        $self->{tmpdir}  = "$self->{H}/tmp";
        make_path( $self->{tmpdir} );
    }
    return $self;
}

sub repo { $_[0]{repo} }
sub R    { $_[0]{R} }
sub T    { $_[0]{T} }
sub path { my ( $self, $rel ) = @_; return "$self->{R}/$rel" }

# The site's directories.
sub dom { my $s = shift; return "$s->{R}/home/$s->{user}/web/$s->{domain}" }
sub doc { $_[0]->dom . '/public_html' }
sub lz  { $_[0]->doc . '/lazysite' }

# The pool conf text a fixture writes (see reset's pool_conf).
sub _pool_conf_text {
    my ($o) = @_;
    my $pc = $o->{pool_conf};
    if ( !$o->{limits_defaults} && $pc !~ /^(?:CPU_QUOTA|MEMORY_MAX|RELAY_NICE)=/m ) {
        $pc .= "\n" if length $pc && $pc !~ /\n\z/;
        $pc .= "CPU_QUOTA=off\nMEMORY_MAX=off\nRELAY_NICE=off\n";
    }
    return $pc;
}

# ---------------------------------------------------------------- fixture

# reset( %opt ) rebuilds the fixture. Options:
#   tpl          the template Hestia records for the domain (default lazysite-app)
#   registry     the registry entry's text (default the five lines; '' = none)
#   pool_conf    the pool conf's text (default none). Ruling 365: a conf that sets none of CPU_QUOTA,
#                MEMORY_MAX and RELAY_NICE is written with all three `off`, so the tests about something
#                else keep the output they hold; limits_defaults => 1 writes it as given, and the
#                defaults apply (t/tools/894, 903, 904 and the whole-deploy tests that say so)
#   daemon_conf the daemon conf's text (default none)
#   conf         the site's lazysite.conf (default "update_channel: stable\n")
#   host_files   1 (default): the launcher and the unit are already on the host, the release's
#                copies (as the deb ships them); 0: absent
#   apache       1 (default): mod_proxy and mod_proxy_fcgi are enabled
#   vhost        'current' (default) | 'stale' | 'none': the Apache vhost Hestia rendered
#   nginx        'none' (default) | 'current' | 'stale': the nginx files it rendered
#   hestia_tpl   'none' (default) | 'proxy' | 'all': what Hestia already holds of the release's templates
#   site         1 (default): the domain's tree exists; 0: only /home/USER/web
#   state        1: lazysite.conf-less 'install state' (the .install-state.json marker) present
#   strict_hestia 1: Hestia refuses (exit 3) to apply a lazysite template it does not hold, as the
#                real one does; by default its stand-in applies whatever it is told
#   site         'new': a domain Hestia has just made (a docroot with its stock page, an empty
#                cgi-bin); 0: only /home/USER/web
#   lazysite     1: a `lazysite` executable is on PATH (default: none, as on a tarball host)
#   users        text of the site's lazysite/auth/users  (accounts)
#   users_tool   { out, err, rc }: the domain's tools/ holds a stand-in lazysite-users.pl that
#                prints out and err and exits rc (default: tools/ is the repository's)
sub reset {
    my ( $self, %o ) = @_;
    my $R = $self->{R};
    remove_tree($R);
    make_path( map {"$R/$_"} qw(bin script state/active state/enabled etc/lazysite/sites.d etc/lazysite/pools
            etc/lazysite/daemon etc/systemd/system lib/lazysite/tools run apache/mods-enabled
            hestia/bin hestia/data/templates/web/apache2/php-fpm hestia/data/templates/web/nginx
            var/lib/lazysite), ( $self->{rollout} ? 'out' : () ) );
    my ( $u, $d, $repo ) = @{$self}{qw(user domain repo)};
    my $dom = $self->dom;
    my $log = "$R/calls.log";
    my $sc  = "$R/script";
    $self->{opt} = {%o};

    # ---- the PATH stubs
    my $stub = sub { my ( $dir, $n, $body ) = @_; spit( "$dir/$n", "#!/bin/bash\n$body", 0755 ) };
    my $bin  = "$R/bin";
    $stub->( $bin, 'systemctl', <<"SH");
echo "systemctl \$*" >> '$log'
S='$R/state'
[ -e "$sc/systemctl-fail-\$1" ] && exit 1
case "\$1" in
  is-active)  [ -e "\$S/active/\${\@: -1}" ] ;;
  is-enabled) [ -e "\$S/enabled/\${\@: -1}" ] ;;
  enable)     u=\${\@: -1}; touch "\$S/enabled/\$u"; case "\$*" in *--now*) touch "\$S/active/\$u" ;; esac ;;
  disable)    u=\${\@: -1}; rm -f "\$S/enabled/\$u"; case "\$*" in *--now*) rm -f "\$S/active/\$u" ;; esac ;;
  restart)    touch "\$S/active/\${\@: -1}" ;;
esac
SH
    $stub->( $bin, 'journalctl', qq{echo "journalctl \$*" >> '$log'\ncat '$sc/journal' 2>/dev/null\nexit 0\n} );
    $stub->( $bin, 'a2enmod', qq{echo "a2enmod \$*" >> '$log'\n[ -e '$sc/a2enmod-fails' ] && exit 1\nexit 0\n} );
    $stub->( $bin, 'curl', <<"SH");
echo "curl \$*" >> '$log'
[ -e '$sc/curl-fail' ] && { printf '\\n000'; exit 7; }
cat '$sc/curl-body' 2>/dev/null
printf '\\n%s' "\$(cat '$sc/curl-code' 2>/dev/null || echo 200)"
SH
    $stub->( $bin, 'sudo', qq{echo "sudo \$*" >> '$log'\n[ "\$1" = -n ] && shift\n[ "\$1" = -u ] && shift 2\nexec "\$@"\n} );
    $stub->( $bin, 'id', qq{[ -z "\$DP_REAL_ID" ] && [ "\$1" = -u ] && { echo 0; exit 0; }\nexec /usr/bin/id "\$@"\n} );
    $stub->( $bin, 'chown', qq{echo "chown \$*" >> '$log'\n[ -e '$sc/chown-fails' ] && exit 1\nexit 0\n} );

    # `lazysite` on PATH (the deb's CLI), for what names the command the host runs (cli_cmd).
    $stub->( $bin, 'lazysite', "exit 0\n" ) if $o{lazysite};
    $stub->( $bin, 'perl', <<"SH");
case "\$1 \$2" in
  "-c "*/lazysite-processor.pl)
    if [ -e '$sc/processor-missing' ]; then
      m=\$(cat '$sc/processor-missing'); f=\$(printf '%s' "\$m" | sed 's|::|/|g')
      echo "perl \$*" >> '$log'
      printf "Can't locate %s.pm in \@INC (you may need to install the %s module) (\@INC entries checked: /etc/perl /usr/local/lib) at %s line 36.\\nBEGIN failed--compilation aborted at %s line 36.\\n" "\$f" "\$m" "\$2" "\$2" >&2
      exit 2
    fi
    if [ -e '$sc/processor-error' ]; then echo "perl \$*" >> '$log'; cat '$sc/processor-error' >&2; exit 255; fi ;;
esac
case "\$1" in
  */lazysite-check.pl)
    if [ -e '$sc/check-stub' ]; then echo "perl \$*" >> '$log'; cat '$sc/check-stub'; exit "\$(cat '$sc/check-rc' 2>/dev/null || echo 0)"; fi ;;
  */lazysite-users.pl)
    if [ -e '$sc/users-stub' ]; then echo "perl \$*" >> '$log'; cat '$sc/users-stub'; exit "\$(cat '$sc/users-rc' 2>/dev/null || echo 0)"; fi ;;
  */lazysite-cli.pl)
    # the release's CLI as the updater runs it (sites, repair, probe, check): scripted by verb,
    # and by --domain when a file for that domain is there (cli_stub); else the real one.
    verb=\$2; dom=''; prev=''
    for a in "\$@"; do [ "\$prev" = --domain ] && dom=\$a; prev=\$a; done
    f="$sc/cli-\$verb"
    [ -n "\$dom" ] && [ -e "\$f-\$dom" ] && f="\$f-\$dom"
    if [ -e "\$f" ]; then
      echo "perl \$*" >> '$log'
      cat "\$f"
      [ -e "\$f.err" ] && cat "\$f.err" >&2
      exit "\$(cat "\$f.rc" 2>/dev/null || echo 0)"
    fi ;;
  */install.pl)
    case " \$* " in *" --channel-check "*)
      # the answer for one domain (script/channel-check-rc-DOMAIN, and -force- for --force-security) when a test
      # scripts it, else the one for all (the rollout asks once per site; the deploy once)
      dr=''; prev=''
      for a in "\$@"; do [ "\$prev" = --docroot ] && dr=\$a; prev=\$a; done
      dom=\$(basename "\$(dirname "\$dr")")
      b='$sc/channel-check-rc'
      f=''
      case " \$* " in *" --force-security "*) for c in "\$b-force-\$dom" "\$b-force"; do [ -z "\$f" ] && [ -e "\$c" ] && f=\$c; done ;; esac
      for c in "\$b-\$dom" "\$b"; do [ -z "\$f" ] && [ -e "\$c" ] && f=\$c; done
      if [ -n "\$f" ]; then echo "perl \$*" >> '$log'; exit "\$(cat "\$f")"; fi ;; esac
    case " \$* " in *" --verify "*) if [ -e '$sc/install-verify-rc' ]; then
      echo "perl \$*" >> '$log'
      echo "VERIFY OK: install.pl --verify (stand-in)"
      exit "\$(cat '$sc/install-verify-rc')"
    fi ;; esac
    case " \$* " in *" --mode "*) if [ -e '$sc/install-rc' ]; then
      echo "perl \$*" >> '$log'
      if [ -e '$sc/install-real' ]; then $^X "\$@" >/dev/null 2>&1; else echo "install.pl (stand-in)"; fi
      exit "\$(cat '$sc/install-rc')"
    fi ;; esac ;;
esac
if [ "\$1" = -MFCGI ]; then echo "perl \$*" >> '$log'; [ -e '$sc/no-fcgi' ] && exit 1; exit 0; fi
exec $^X "\$@"
SH

    # ---- a stand-in Hestia
    my $H   = "$R/hestia";
    my $tpl = $o{tpl} // 'lazysite-app';
    my $vh  = "$R/home/$u/conf/web/$d";
    my $wc  = "$H/data/users/$u/web.conf";
    make_path( "$H/data/users/$u", $vh );
    spit( $wc, "DOMAIN='$d' IP='192.0.2.1' TPL='$tpl' PROXY_TPL='lazysite-proxy' SUSPENDED='no'\n"
            . "DOMAIN='other.test' IP='192.0.2.1' TPL='lazysite-app' PROXY_TPL='lazysite-proxy'\n" );
    $stub->( "$H/bin", 'v-list-user', qq{echo "v-list-user \$*" >> '$log'\n[ -e '$sc/refuse-v-list-user' ] && exit 1\nexit 0\n} );
    my $render_apache = qq{rev=\$(sed -n 's/^# lazysite-template-rev: //p' '$H/data/templates/web/apache2/php-fpm/lazysite-fcgi.stpl' 2>/dev/null | head -1)\n}
        . qq{[ -e '$sc/no-render' ] || printf '# lazysite-template-rev: %s\\n<VirtualHost 192.0.2.1:8443>\\n' "\${rev:-none}" > '$vh/apache2.ssl.conf'\n};
    $stub->( "$H/bin", 'v-change-web-domain-tpl',
              qq{echo "v-change-web-domain-tpl \$*" >> '$log'\n[ -e '$sc/refuse-tpl' ] && exit 1\n}
            . qq{if [ -e '$sc/strict-tpl' ]; then case "\$3" in lazysite-*) [ -f "$H/data/templates/web/apache2/php-fpm/\$3.tpl" ] || { echo "Error: web template \$3 doesn't exist" >&2; exit 3; } ;; esac; fi\n}
            . qq{sed -i "/^DOMAIN='\$2' /s/ TPL='[^']*'/ TPL='\$3'/" '$wc'\n}
            . $render_apache );
    $stub->( "$H/bin", 'v-change-web-domain-proxy-tpl',
        qq{echo "v-change-web-domain-proxy-tpl \$*" >> '$log'\n[ -e '$sc/refuse-proxy-tpl' ] && exit 1\n}
      . qq{if [ -e '$sc/strict-tpl' ]; then case "\$3" in lazysite-*) [ -f "$H/data/templates/web/nginx/\$3.tpl" ] || { echo "Error: proxy template \$3 doesn't exist" >&2; exit 3; } ;; esac; fi\nexit 0\n} );
    $stub->( "$H/bin", 'v-rebuild-web-domain',
              qq{echo "v-rebuild-web-domain \$*" >> '$log'\n[ -e '$sc/refuse-rebuild' ] && exit 1\n}
            . $render_apache
            . qq{prev=\$(sed -n 's/^# lazysite-template-rev: //p' '$H/data/templates/web/nginx/lazysite-proxy.stpl' 2>/dev/null | head -1)\n}
            . qq{[ -e '$sc/no-nginx' ] || for n in nginx.conf nginx.ssl.conf; do printf '# lazysite-template-rev: %s\\nserver {}\\n' "\${prev:-none}" > "$vh/\$n"; done\n} );

    if ( $self->{rollout} ) {

        # A rollout rebuilds the vhosts of several domains, so the commands render the one they are
        # given (not the fixture's own domain), from the template that domain is on in Hestia's
        # record, as Hestia does.
        spit( "$sc/render-vhost", <<"SH", 0755 );
#!/bin/bash
vh="$R/home/\$1/conf/web/\$2"
mkdir -p "\$vh"
t=\$(sed -n "s/^DOMAIN='\$2' .* TPL='\\([^']*\\)'.*/\\1/p" "$H/data/users/\$1/web.conf" | head -1)
rev=\$(sed -n 's/^# lazysite-template-rev: //p' "$H/data/templates/web/apache2/php-fpm/\$t.stpl" 2>/dev/null | head -1)
[ -e '$sc/no-render' ] || printf '# lazysite-template-rev: %s\\n<VirtualHost 192.0.2.1:8443>\\n' "\${rev:-none}" > "\$vh/apache2.ssl.conf"
if [ "\$3" = nginx ]; then
  prev=\$(sed -n 's/^# lazysite-template-rev: //p' '$H/data/templates/web/nginx/lazysite-proxy.stpl' 2>/dev/null | head -1)
  [ -e '$sc/no-nginx' ] || for n in nginx.conf nginx.ssl.conf; do printf '# lazysite-template-rev: %s\\nserver {\\n  proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;\\n}\\n' "\${prev:-none}" > "\$vh/\$n"; done
fi
exit 0
SH
        $stub->( "$H/bin", 'v-change-web-domain-tpl',
                  qq{echo "v-change-web-domain-tpl \$*" >> '$log'\n[ -e '$sc/refuse-tpl' ] && exit 1\n}
                . qq{sed -i "/^DOMAIN='\$2' /s/ TPL='[^']*'/ TPL='\$3'/" "$H/data/users/\$1/web.conf"\n}
                . qq{'$sc/render-vhost' "\$1" "\$2"\n} );
        $stub->( "$H/bin", 'v-rebuild-web-domain',
                  qq{echo "v-rebuild-web-domain \$*" >> '$log'\n[ -e '$sc/refuse-rebuild' ] && exit 1\n}
                . qq{'$sc/render-vhost' "\$1" "\$2" nginx\n} );
    }

    # ---- what Hestia holds of the release's templates, and what it rendered
    my $rel_tpl = "$repo/installers/hestia";
    my $rev     = sub { slurp("$rel_tpl/$_[0]") =~ /^# lazysite-template-rev: (\S+)/m ? $1 : '' };
    if ( ( $o{hestia_tpl} // 'none' ) eq 'all' ) {
        for my $f (qw(lazysite-app.tpl lazysite-app.stpl lazysite-app.sh lazysite-fcgi.tpl lazysite-fcgi.stpl lazysite-fcgi.sh)) {
            next unless -f "$rel_tpl/$f";
            spit( "$H/data/templates/web/apache2/php-fpm/$f", slurp("$rel_tpl/$f"), $f =~ /\.sh\z/ ? 0755 : 0644 );
        }
    }
    if ( ( $o{hestia_tpl} // 'none' ) =~ /^(?:all|proxy)\z/ ) {
        spit( "$H/data/templates/web/nginx/$_", slurp("$rel_tpl/$_") ) for qw(lazysite-proxy.tpl lazysite-proxy.stpl);
    }
    my $vhost = $o{vhost} // 'current';
    spit( "$vh/apache2.ssl.conf",
        '# lazysite-template-rev: ' . ( $vhost eq 'stale' ? '2026-10-20' : $rev->('lazysite-fcgi.stpl') ) . "\n<VirtualHost 192.0.2.1:8443>\n" )
        unless $vhost eq 'none';
    if ( ( $o{nginx} // 'none' ) ne 'none' ) {
        my $r = $o{nginx} eq 'stale' ? '2026-10-20' : $rev->('lazysite-proxy.stpl');
        spit( "$vh/$_", "# lazysite-template-rev: $r\nserver {}\n" ) for qw(nginx.conf nginx.ssl.conf);
    }
    spit( "$sc/curl-body", "<html><head><title>Home - Example</title></head></html>\n" );
    spit( "$sc/curl-code", "200\n" );
    spit( "$R/apache/mods-enabled/$_.load", "x\n" ) for ( ( $o{apache} // 1 ) ? qw(proxy proxy_fcgi) : () );

    # ---- the host: launcher, unit, registry, confs
    chmod 0755, "$R/lib/lazysite/tools";    # as `install -d -m 0755` (the script) or the package leaves it
    if ( $o{host_files} // 1 ) {
        spit( "$R/lib/lazysite/tools/lazysite-pool.pl", slurp("$repo/tools/lazysite-pool.pl"), 0755 );
        spit( "$R/lib/lazysite/tools/pool-limits.defaults", slurp("$repo/tools/pool-limits.defaults"), 0644 );    # the launcher's defaults (ruling 365), beside it as the package and the script leave them
        spit( "$R/etc/systemd/system/lazysite\@.service", slurp("$repo/installers/systemd/lazysite\@.service") );
    }
    my $reg = $o{registry}
        // "docroot=" . $self->doc . "\ncgibin=$dom/cgi-bin\nowner=$u\nchannel=edge\npolicy=manual\n";
    spit( "$R/etc/lazysite/sites.d/$d", $reg ) if length $reg;
    spit( "$R/etc/lazysite/pools/$d.conf", _pool_conf_text( \%o ) ) if defined $o{pool_conf};
    spit( "$R/etc/lazysite/daemon/$d.conf", $o{daemon_conf} ) if defined $o{daemon_conf};

    # ---- the site
    if ( ( $o{site} // 1 ) eq 'new' ) {

        # A domain Hestia has just made: a document root with its stock page, an empty cgi-bin.
        make_path( $self->doc, "$dom/cgi-bin" );
        spit( $self->doc . '/index.html', "<html><body>Hestia placeholder</body></html>\n" );
    }
    elsif ( $o{site} // 1 ) {
        make_path( $self->lz . '/auth', $self->lz . '/logs', "$dom/cgi-bin" );
        if ( my $ut = $o{users_tool} ) {

            # setup-sysop mints a random single-use token, so two runs cannot be compared byte
            # for byte; this stand-in for tools/lazysite-users.pl prints what the test scripts.
            make_path("$dom/tools");
            spit( "$dom/tools/lazysite-users.pl", <<'PL', 0755 );
my $b = $0;
if ( open my $o, '<', "$b.out" ) { local $/; print STDOUT scalar <$o> }
if ( open my $e, '<', "$b.err" ) { local $/; print STDERR scalar <$e> }
my $rc = 0;
if ( open my $r, '<', "$b.rc" ) { $rc = ( <$r> // 0 ) + 0 }
exit $rc;
PL
            spit( "$dom/tools/lazysite-users.pl.out", $ut->{out} // '' );
            spit( "$dom/tools/lazysite-users.pl.err", $ut->{err} // '' ) if length( $ut->{err} // '' );
            spit( "$dom/tools/lazysite-users.pl.rc",  $ut->{rc} )        if $ut->{rc};
        }
        else { symlink "$repo/tools", "$dom/tools" }

        # The site's own processor, which the deploy compiles before it starts a pool (ruling 356):
        # a stand-in that compiles, since this site was not installed by install.pl.
        spit( "$dom/cgi-bin/lazysite-processor.pl", "use strict;\nuse warnings;\n1;\n", 0755 );
        spit( $self->lz . '/lazysite.conf', $o{conf} // "update_channel: stable\n" );
        spit( $self->lz . '/.install-state.json', "{}\n" ) if $o{state};
        spit( $self->lz . '/auth/users', $o{users} ) if defined $o{users};
    }
    else {
        make_path("$R/home/$u/web");
    }
    spit( "$sc/strict-tpl", "1\n" ) if $o{strict_hestia};
    unlink "$R/calls.log";
    return $self;
}

# A flag that scripts a stub (script/NAME): refuse-tpl, refuse-rebuild, refuse-proxy-tpl,
# refuse-v-list-user, no-fcgi, a2enmod-fails, curl-fail, no-render, no-nginx, chown-fails,
# systemctl-fail-VERB.
sub flag { my ( $self, $n ) = @_; spit( "$self->{R}/script/$n", "1\n" ); return }

# A site as either flow leaves it: install.pl run for real in provision mode, as the site user
# does, on the domain reset( site => 'new' ) made. Its output is thrown away.
sub provision_site {
    my ( $self, %o ) = @_;
    my $dom = $self->dom;
    make_path("$dom/extensions");
    my $log = "$self->{H}/provision.out";
    my %env = $self->env;
    local @ENV{ keys %env } = values %env;
    my $r = run_child( [ $^X, "$self->{repo}/install.pl", '--mode', 'provision', '--docroot', $self->doc, '--cgibin', "$dom/cgi-bin", '--health-check-by-caller' ], timeout => 120 );
    die "provision_site: install.pl exited " . ( $r->{status} >> 8 ) . "\n$r->{err}" if $r->{status};
    return;
}

# The site's health check (tools/lazysite-check.pl) as a stand-in that prints TEXT and exits RC,
# logging its call. The real one needs root to make the www-data group right (the fixture's
# chown is a stub), so without this a whole run ends in "NOT SERVICEABLE".
sub check_stub { my ( $self, $rc, $text ) = @_; spit( "$self->{R}/script/check-stub", $text // "check (stand-in): ok\n" ); spit( "$self->{R}/script/check-rc", "$rc\n" ); return }

# The same for setup-sysop (it mints a random token, so two runs differ), and for install.pl's
# install step (--mode ...), which then exits RC without installing: to reach the script's
# handling of its exit codes 3 and 4.
sub users_stub   { my ( $self, $rc, $text ) = @_; spit( "$self->{R}/script/users-stub", $text // '' ); spit( "$self->{R}/script/users-rc", "$rc\n" ); return }
# What compiling the site's processor (perl -c) says: it needs MODULE (perl's own message for a
# module it cannot find), or it fails with TEXT. And what the pool unit's journal holds.
sub processor_missing { my ( $self, $module ) = @_; spit( "$self->{R}/script/processor-missing", "$module\n" ); return }
sub processor_error   { my ( $self, $text )   = @_; spit( "$self->{R}/script/processor-error",   $text );      return }
sub journal_stub      { my ( $self, $text )   = @_; spit( "$self->{R}/script/journal",           $text );      return }

# The release's CLI (tools/lazysite-cli.pl) as a stand-in for one verb (`check`, `repair`, `probe`,
# `sites`): it prints TEXT (and ERR on stderr) and exits RC, logging its call. With domain => D it
# answers only `--domain D`, which wins over the verb's own answer.
sub cli_stub {
    my ( $self, $verb, $text, %o ) = @_;
    my $f = "$self->{R}/script/cli-$verb" . ( defined $o{domain} ? "-$o{domain}" : '' );
    spit( $f, $text // '' );
    spit( "$f.err", $o{err} ) if length( $o{err} // '' );
    spit( "$f.rc",  ( $o{rc} // 0 ) . "\n" );
    return;
}

# install.pl --channel-check exits RC; for one DOMAIN only with domain =>, and for the
# --force-security question with force => 1 (n960: a rollout asks once per site)
sub channel_check_stub {
    my ( $self, $rc, %o ) = @_;
    my $f = "$self->{R}/script/channel-check-rc" . ( $o{force} ? '-force' : '' ) . ( defined $o{domain} ? "-$o{domain}" : '' );
    spit( $f, "$rc\n" );
    return;
}

sub install_stub {
    my ( $self, $rc, %o ) = @_;
    spit( "$self->{R}/script/install-rc", "$rc\n" );
    spit( "$self->{R}/script/install-real", "1\n" ) if $o{real};    # install for real, then exit RC (the script's "4")
    return;
}
sub curl_answer { my ( $self, $code, $body ) = @_; spit( "$self->{R}/script/curl-code", "$code\n" ); spit( "$self->{R}/script/curl-body", $body // '' ); return }
sub set_active { my ( $self, $unit ) = @_; spit( "$self->{R}/state/active/$unit", '' ); return }
sub calls { my $s = shift; return -f "$s->{R}/calls.log" ? slurp("$s->{R}/calls.log") : '' }

# The environment both sides run in: the knobs the script and the tool both read.
sub env {
    my ($self) = @_;
    my $R = $self->{R};
    return (
        PATH                           => "$R/bin:$ENV{PATH}",
        LAZYSITE_REGISTRY_DIR          => "$R/etc/lazysite/sites.d",
        LAZYSITE_REMOVED_DIR           => "$R/var/lib/lazysite/removed",
        LAZYSITE_POOLS_DIR             => "$R/etc/lazysite/pools",
        LAZYSITE_DAEMON_DIR            => "$R/etc/lazysite/daemon",
        LAZYSITE_HESTIA_USERS          => "$R/hestia/data/users",
        LAZYSITE_UNIT_DIR              => "$R/etc/systemd/system",
        LAZYSITE_DROPIN_DIR            => "$R/etc/systemd/system",
        LAZYSITE_POOL_LAUNCHER_DIR     => "$R/lib/lazysite/tools",
        LAZYSITE_RUN_DIR               => "$R/run",
        LAZYSITE_APACHE_DIR            => "$R/apache",
        LAZYSITE_VHOST_DIR             => "$R/home/$self->{user}/conf/web/$self->{domain}",
        LAZYSITE_POOL_WAIT             => 0,
        LAZYSITE_FINDINGS_FILE         => "$R/findings",
        LAZYSITE_INSTALL_ORIGIN        => "$R/var/lib/lazysite/install-origin",
        LAZYSITE_HESTIA_HOME           => "$R/home",
        LAZYSITE_HESTIA_TEMPLATES      => "$R/hestia/data/templates/web",
        LAZYSITE_TEMPLATE_SRC          => "$self->{repo}/installers/hestia",
        LAZYSITE_RELEASE_DIR           => $self->{repo},
        LAZYSITE_CLI                   => 'lazysite',
        LAZYSITE_HESTIA                => "$R/hestia",
        LAZYSITE_SYSTEMD_RUN_DIR       => "$R/run",
        LAZYSITE_SYSTEMD_UNIT_DIR      => "$R/etc/systemd/system",
        LAZYSITE_DEPLOY_FUNCTIONS_ONLY => '',
        LAZYSITE_UPDATE_FUNCTIONS_ONLY => '',
        LAZYSITE_HOME_BASE             => "$R/home",
        ( $self->{tmpdir} ? ( TMPDIR => $self->{tmpdir}, LAZYSITE_FINDINGS_DIR => "$R/out" ) : () ),
    );
}

# The variables the script's functions read, as a test would set them.
sub vars {
    my ( $self, %o ) = @_;
    my $dom = $self->dom;
    if ( $self->{rollout} ) {

        # The updater's variables a function reads: the three places it hard-codes (Hestia and its
        # two template directories), which a test moves into the fixture, and the knobs it has.
        my $H = "$self->{R}/hestia";
        return {
            STAGE        => $self->{repo},
            HESTIA       => $H,
            TPLDIR       => "$H/data/templates/web/apache2/php-fpm",
            PROXYTPLDIR  => "$H/data/templates/web/nginx",
            PROXY_TPL    => 'lazysite-proxy',
            USERS_DIR    => "$H/data/users",
            HOME_BASE    => "$self->{R}/home",
            LZS          => "$self->{repo}/tools/lazysite-cli.pl",
            VERBOSE      => 0,
            FINDINGS_FILE => '',
            FINDINGS_FULL => '',
            TPL_SRC      => "$self->{repo}/installers/hestia",
            TPL_STAMP    => '20261202030405',
            TPL_FAILURES => 0,
            TPL_NEW      => 0,
            %o,
        };
    }
    return {
        U          => $self->{user},
        DOMAIN     => $self->{domain},
        DOM        => $dom,
        DOC        => "$dom/public_html",
        CGI        => "$dom/cgi-bin",
        LZ         => "$dom/public_html/lazysite",
        STAGE      => $self->{repo},
        STAGE_ARG  => '',
        HESTIA     => "$self->{R}/hestia",
        CHANNEL    => '',
        SYSOP      => '',
        POOL_REQ   => '',
        LZS_CLI    => 'lazysite',
        POOL_WHY   => '',
        PROBE_WHY  => '',
        ROUTE_WHY  => '',
        %o,
    };
}

# ---------------------------------------------------------------- the two runners

sub _perl_runner {
    return <<'PL';
use strict;
use warnings;
$| = 1;
my $tool = $ENV{DP_TOOL};
$0 = $tool;
{
    local @ARGV = ();
    my $rv = do $tool;
    die "cannot load $tool: " . ( $@ || $! ) if !defined $rv && ( $@ || $! );
}
{
    no strict 'refs';
    for my $n ( split ' ', $ENV{DP_VARNAMES} // '' ) { ${"main::$n"} = $ENV{"DP_V_$n"} }
}
if ( length( $ENV{DP_PRE} // '' ) ) { eval "package main; no warnings; $ENV{DP_PRE}"; die $@ if $@ }
my $ret = eval "package main; no warnings; $ENV{DP_PERL}";
die $@ if $@;
{
    no strict 'refs';
    open my $v, '>>', $ENV{DP_VARS_OUT} or die "$ENV{DP_VARS_OUT}: $!";
    for my $n ( split ' ', $ENV{DP_OUTVARS} // '' ) { my $x = ${"main::$n"}; print {$v} "$n=" . ( $x // '' ) . "\n" }
    close $v;
}
exit( $ret ? 0 : 1 );
PL
}

sub _quote { my $s = shift; $s =~ s/'/'\\''/g; return "'$s'" }

# Both runners take: fn + args (the same name on both sides), or shell and perl (a command
# line and a Perl expression whose last value is the result); vars (overrides of vars());
# outvars (globals to read afterwards); pre_shell / pre_perl (code run after loading, to
# stub a function); env (environment variables to set over the fixture's) and unset_env
# (ones to leave out, to test a default).
sub _cmds {
    my ( $self, %o ) = @_;
    my ( $sh, $pl );
    if ( defined $o{fn} ) {
        $sh = join ' ', $o{fn}, map { _quote($_) } @{ $o{args} // [] };
        $pl = "main::$o{fn}(" . join( ', ', map { _quote($_) } @{ $o{args} // [] } ) . ')';
    }
    $sh = $o{shell} if defined $o{shell};
    $pl = $o{perl}  if defined $o{perl};
    die "parity: no command (fn, or shell and perl)\n" unless defined $sh && defined $pl;
    return ( $sh, $pl );
}

sub _result {
    my ( $self, $r, $vars_out ) = @_;
    my $rc = $r->{status} & 127 ? 128 + ( $r->{status} & 127 ) : $r->{status} >> 8;
    my %vars;
    if ( -f $vars_out ) {
        for my $l ( split /\n/, slurp($vars_out) ) { $vars{$1} = $2 if $l =~ /^(\w+)=(.*)\z/ }
        unlink $vars_out;
    }
    return { rc => $rc, out => $r->{out}, err => $r->{err}, calls => $self->calls, files => $self->snapshot, vars => \%vars };
}

sub run_shell {
    my ( $self, %o ) = @_;
    my ( $sh, undef ) = $self->_cmds(%o);
    my $v        = $self->vars( %{ $o{vars} // {} } );
    my $vars_out = "$self->{H}/vars.out";
    unlink $vars_out;
    my $script = join "\n",
        ( $self->{guard} ? "export $self->{guard}=1" : 'export LAZYSITE_DEPLOY_FUNCTIONS_ONLY=1' ),
        ( $self->{rollout} ? 'source "$DP_DEPLOY" "$DP_REPO" || exit 97' : 'source "$DP_DEPLOY" "$DP_V_U" "$DP_V_DOMAIN" "$DP_REPO" || exit 97' ),

        # The updater made a findings file of its own and removes it when the shell ends; a test names
        # its own (the variable FINDINGS_FILE), in the fixture, so the one made is gone at once.
        ( $self->{rollout} ? 'rm -f "$FINDINGS_FILE"; trap - EXIT' : () ),
        'set +e',
        'for n in $DP_VARNAMES; do v="DP_V_$n"; printf -v "$n" "%s" "${!v}"; done',
        ( defined $o{pre_shell} ? $o{pre_shell} : () ),
        $sh,
        'rc=$?',
        'for n in $DP_OUTVARS; do printf "%s=%s\n" "$n" "${!n}" >> "$DP_VARS_OUT"; done',
        'exit $rc',
        '';
    my %env = (
        $self->env,
        %{ $o{env} // {} },
        DP_DEPLOY   => $self->{deploy},
        DP_REPO     => $self->{repo},    # the script is sourced with the real release; STAGE is then set to the test's
        DP_VARNAMES => join( ' ', sort keys %$v ),
        DP_OUTVARS  => join( ' ', @{ $o{outvars} // [] } ),
        DP_VARS_OUT => $vars_out,
        ( map { ( "DP_V_$_" => $v->{$_} ) } keys %$v ),
    );
    local @ENV{ keys %env } = values %env;
    delete local @ENV{ @{ $o{unset_env} // [] } };
    my $r = run_child( [ '/bin/bash', '-c', $script, $self->{prog} ], timeout => 120 );
    return $self->_result( $r, $vars_out );
}

sub run_perl {
    my ( $self, %o ) = @_;
    my ( undef, $pl ) = $self->_cmds(%o);
    my $v        = $self->vars( %{ $o{vars} // {} } );
    my $vars_out = "$self->{H}/vars.out";
    unlink $vars_out;
    my %env = (
        $self->env,
        %{ $o{env} // {} },
        DP_TOOL     => $self->{tool},
        DP_PERL     => $pl,
        DP_PRE      => $o{pre_perl} // '',
        DP_VARNAMES => join( ' ', sort keys %$v ),
        DP_OUTVARS  => join( ' ', @{ $o{outvars} // [] } ),
        DP_VARS_OUT => $vars_out,
        ( map { ( "DP_V_$_" => $v->{$_} ) } keys %$v ),
    );
    local @ENV{ keys %env } = values %env;
    delete local @ENV{ @{ $o{unset_env} // [] } };
    my $r = run_child( [ $^X, "$self->{H}/perl-run.pl" ], timeout => 120 );
    return $self->_result( $r, $vars_out );
}

# ---------------------------------------------------------------- whole runs: the script, and the verb

# The deploy script as the fixture runs it. It is root's and names the host's own paths, so a
# copy is made with exactly these substitutions, each of which must apply once (a change to the
# script that moves one is a failure here, not a silent run against the real /etc): where
# Hestia is, where /home is, the release it defaults to, the systemd directory it tests for,
# and the three /etc places the runtime block writes.
sub script_text {
    my ($self) = @_;
    my $R      = $self->{R};
    my $t      = slurp( $self->{deploy_script} // $self->{deploy} );
    my @sub    = (
        [ 'HESTIA=/usr/local/hestia'                            => "HESTIA=$R/hestia" ],
        [ 'DOM="/home/$U/web/$DOMAIN"'                          => qq{DOM="$R/home/\$U/web/\$DOMAIN"} ],
        [ 'STAGE="${STAGE_ARG:-$(cd "$(dirname "$0")/../.." && pwd)}"' => qq{STAGE="\${STAGE_ARG:-$self->{repo}}"} ],
        [ '&& [ -d /run/systemd/system ]'                       => "&& [ -d $R/run ]" ],
        [ 'DAEMON_ETC=/etc/lazysite/daemon'                     => "DAEMON_ETC=$R/etc/lazysite/daemon" ],
        [ 'POOL_CONF="/etc/lazysite/pools/$DOMAIN.conf"'        => qq{POOL_CONF="$R/etc/lazysite/pools/\$DOMAIN.conf"} ],
        [ 'dst=/etc/systemd/system/$unit'                       => qq{dst=$R/etc/systemd/system/\$unit} ],
    );
    for my $s (@sub) {
        my ( $from, $to ) = @$s;
        my $n = () = $t =~ /\Q$from\E/g;
        die "the deploy script has $n copies of '$from' (the parity harness rewrites exactly one)\n" unless $n == 1;
        $t =~ s/\Q$from\E/$to/;
    }
    return $t;
}

# run_script( args => [ USER DOMAIN OPTIONS ... ], env, unset_env, real_id ) runs the whole
# script (the copy above) with `$0` the verb's name, so a message that quotes it reads the same.
# real_id: the stub `id` answers as the real one (the refusal of a non-root run is the test).
sub run_script {
    my ( $self, %o ) = @_;
    my $text = $self->script_text;
    my %env = ( $self->env, %{ $o{env} // {} }, %{ $o{shell_env} // {} }, DP_REAL_ID => ( $o{real_id} ? 1 : '' ) );
    local @ENV{ keys %env } = values %env;
    delete local @ENV{ @{ $o{unset_env} // [] } };
    my $r = run_child( [ '/bin/bash', '-c', $text, $self->{prog}, @{ $o{shell_args} // $o{args} // [] } ], timeout => 240 );
    return $self->_result( $r, "$self->{H}/none" );
}

# run_verb( the same ) runs `cmd_deploy` of the tool as the verb would (the tool loaded with
# `do`, @ARGV the arguments, the exit status its own). The root check is the one thing a test
# cannot satisfy, so unless real_id the sub that makes it is replaced by one that passes.
sub run_verb {
    my ( $self, %o ) = @_;
    my %env = (
        $self->env,
        %{ $o{env} // {} },
        %{ $o{perl_env} // {} },
        DP_TOOL     => $self->{tool},
        DP_PERL     => 'local @ARGV = split /\x1f/, $ENV{DP_ARGV}, -1; exit( main::cmd_deploy() )',
        DP_PRE      => ( $o{real_id} ? '' : 'no warnings "redefine"; *main::deploy_require_root = sub { 1 };' ),
        DP_ARGV     => join( "\x1f", @{ $o{perl_args} // $o{args} // [] } ),
        DP_VARNAMES => '',
        DP_OUTVARS  => '',
        DP_VARS_OUT => "$self->{H}/none",
    );
    local @ENV{ keys %env } = values %env;
    delete local @ENV{ @{ $o{unset_env} // [] } };
    my $r = run_child( [ $^X, "$self->{H}/perl-run.pl" ], timeout => 240 );
    return $self->_result( $r, "$self->{H}/none" );
}

# ---------------------------------------------------------------- whole rollouts: the updater, and the verb

# n960 / SM1540 step 3: THE HOST A ROLLOUT RUNS ON. A rollout updates every site on a host, so the
# fixture has several. mixed_host( SITE... ) empties Hestia's record and the host's sites (what
# reset( site => 0 ) leaves) and adds each SITE, a hash for add_site; then the stand-ins that let a
# whole run go through: the site's health check passes, install.pl installs and verifies without
# installing (the sites are made, not installed), and the channel check accepts every site.
sub mixed_host {
    my ( $self, @sites ) = @_;
    remove_tree( "$self->{R}/hestia/data/users", "$self->{R}/home/$self->{user}" );
    make_path("$self->{R}/hestia/data/users");
    $self->add_site(%$_) for @sites;
    $self->check_stub( 0, "check (stand-in): ok\n" );
    $self->channel_check_stub(0);
    $self->install_stub(0);
    spit( "$self->{R}/script/install-verify-rc", "0\n" );
    opendir my $dh, "$self->{R}/etc/lazysite/sites.d" or die "sites.d: $!";
    my @registered = sort grep { !/\A\./ } readdir $dh;
    closedir $dh;
    $self->cli_stub( sites => join( '', map {"$_\n"} @registered ) );
    $self->cli_stub( $_ => '' ) for qw(repair probe check);
    return $self;
}

# add_site( %o ): another site on the host, as Hestia and a first install leave one.
#   user domain    its names (the user's Hestia home is made)
#   tpl            Hestia's web template for it (default lazysite-app; undef from `none`: no line in
#                  Hestia's record, a tree only)
#   registry       the registry entry's text (default the five lines, plus pool=on|off for `pool`;
#                  '' = none: a domain with no registered site)
#   pool           'on' | 'off' | undef: the pool= key; pool_conf: the pool conf's text
#   version        the version its install state records (default 0.17.11; '' = no state file)
#   conf           lazysite.conf (default update_channel: stable)
#   vhost, nginx   as for reset, read against the release's revisions of the template the site is on
#   tree           0: no tree on disk at all (Hestia's record only)
sub add_site {
    my ( $self, %o ) = @_;
    my ( $u, $d ) = @o{qw(user domain)};
    my $R    = $self->{R};
    my $repo = $self->{repo};
    my $dom  = "$R/home/$u/web/$d";
    my $doc  = "$dom/public_html";
    my $lz   = "$doc/lazysite";
    my $H    = "$R/hestia";
    my $tpl  = exists $o{tpl} ? $o{tpl} : 'lazysite-app';
    if ( defined $tpl ) {
        make_path("$H/data/users/$u");
        open my $wc, '>>', "$H/data/users/$u/web.conf" or die "$u web.conf: $!";
        print {$wc} "DOMAIN='$d' IP='192.0.2.1' TPL='$tpl' PROXY_TPL='lazysite-proxy' SUSPENDED='no'\n";
        close $wc;
    }
    if ( $o{tree} // 1 ) {
        make_path( "$lz/auth", "$lz/logs", "$dom/cgi-bin" );
        symlink "$repo/tools", "$dom/tools";
        spit( "$dom/cgi-bin/lazysite-processor.pl", "use strict;\nuse warnings;\n1;\n", 0755 );
        spit( "$lz/lazysite.conf", $o{conf} // "update_channel: stable\n" );
        my $ver = $o{version} // '0.17.11';
        spit( "$lz/.install-state.json", qq({"version": "$ver"}\n) ) if length $ver;
    }
    my $reg = $o{registry}
        // "docroot=$doc\ncgibin=$dom/cgi-bin\nowner=$u\nchannel=edge\npolicy=manual\n" . ( defined $o{pool} ? "pool=$o{pool}\n" : '' );
    spit( "$R/etc/lazysite/sites.d/$d", $reg ) if length $reg;
    spit( "$R/etc/lazysite/pools/$d.conf", _pool_conf_text( \%o ) ) if defined $o{pool_conf};
    my $rel_tpl = "$repo/installers/hestia";
    my $rev     = sub { slurp("$rel_tpl/$_[0]") =~ /^# lazysite-template-rev: (\S+)/m ? $1 : '' };
    my $vh      = "$R/home/$u/conf/web/$d";
    make_path($vh);
    my $vhost = $o{vhost} // 'current';
    my $web   = ( defined $tpl && $tpl eq 'lazysite-fcgi' ) ? 'lazysite-fcgi.stpl' : 'lazysite-app.stpl';
    spit( "$vh/apache2.ssl.conf", '# lazysite-template-rev: ' . ( $vhost eq 'stale' ? '2026-10-20' : $rev->($web) ) . "\n<VirtualHost 192.0.2.1:8443>\n" )
        unless $vhost eq 'none';
    if ( ( $o{nginx} // 'none' ) ne 'none' ) {
        my $r = $o{nginx} eq 'stale' ? '2026-10-20' : $rev->('lazysite-proxy.stpl');
        spit( "$vh/$_", "# lazysite-template-rev: $r\nserver {}\n" ) for qw(nginx.conf nginx.ssl.conf);
    }
    return $self;
}

# The release a rollout runs from, as a directory of the fixture's own: links to everything the
# tree holds (install.pl, tools, lib, the templates ...), except the deploy script, which is a copy
# that names the fixture's paths (script_text), since the updater runs it. With manifest => TEXT the
# release has that release-manifest.json; with bare => 1 it holds nothing.
sub make_stage {
    my ( $self, %o ) = @_;
    my $st   = "$self->{H}/stage";
    my $repo = $self->{repo};
    remove_tree($st);
    make_path($st);
    return $st if $o{bare};
    opendir my $dh, $repo or die "$repo: $!";
    my @top = grep { !/\A\.\.?\z/ && !/\A\.git/ && $_ ne 'installers' && $_ ne 'tmp' } readdir $dh;
    closedir $dh;
    symlink "$repo/$_", "$st/$_" for @top;
    make_path("$st/installers/hestia");
    opendir my $id, "$repo/installers" or die "$repo/installers: $!";
    symlink "$repo/installers/$_", "$st/installers/$_" for grep { !/\A\.\.?\z/ && $_ ne 'hestia' } readdir $id;
    closedir $id;
    opendir my $hd, "$repo/installers/hestia" or die "$repo/installers/hestia: $!";
    my %drop   = map { $_ => 1 } 'lazysite-hestia-deploy.sh', @{ $o{drop} // [] };    # drop => [FILE ...]: a release without them
    my @hestia = grep { !/\A\.\.?\z/ && !$drop{$_} } readdir $hd;
    closedir $hd;
    symlink "$repo/installers/hestia/$_", "$st/installers/hestia/$_" for @hestia;
    spit( "$st/installers/hestia/lazysite-hestia-deploy.sh", $self->script_text, 0755 );
    if ( defined $o{manifest} ) { unlink "$st/release-manifest.json"; spit( "$st/release-manifest.json", $o{manifest} ) }
    return $st;
}

# The updater as the fixture runs it. It is root's and names Hestia's own path, so a copy is made
# with exactly these substitutions, each of which must apply once (a change to the script that moves
# one is a failure here, not a silent run against the real /usr/local/hestia).
sub updater_text {
    my ($self) = @_;
    my $t = slurp( $self->{deploy} );
    for my $s ( [ 'HESTIA=/usr/local/hestia' => "HESTIA=$self->{R}/hestia" ] ) {
        my ( $from, $to ) = @$s;
        my $n = () = $t =~ /\Q$from\E/g;
        die "the updater has $n copies of '$from' (the parity harness rewrites exactly one)\n" unless $n == 1;
        $t =~ s/\Q$from\E/$to/;
    }
    return $t;
}

# run_updater( args => [ OPTIONS ... ], env, unset_env, real_id, stage ) runs the whole updater
# (the copy above) from the stage directory, which it is given as its STAGE_DIR, with `$0` the
# verb's name so a message that quotes it reads the same.
sub run_updater {
    my ( $self, %o ) = @_;
    my $stage = $self->make_stage(%o);
    my $text  = $self->updater_text;
    my %env   = ( $self->env, %{ $o{env} // {} }, %{ $o{shell_env} // {} }, DP_REAL_ID => ( $o{real_id} ? 1 : '' ) );
    local @ENV{ keys %env } = values %env;
    delete local @ENV{ @{ $o{unset_env} // [] } };
    my @args = @{ $o{shell_args} // $o{args} // [] };
    push @args, $stage unless $o{no_stage_arg};
    my $r = run_child( [ '/bin/bash', '-c', $text, $self->{prog}, @args ], timeout => 300 );
    $r = $self->_result( $r, "$self->{H}/none" );
    $r->{stage} = $stage;
    return $r;
}

# run_rollout( the same ) runs `cmd_rollout` of the tool as the verb would (the tool loaded with
# `do`, @ARGV the arguments, the exit status its own), the release the stage directory
# (LAZYSITE_RELEASE_DIR). The root check - the rollout's, and the deploy it runs in a child - is the
# one thing a test cannot satisfy, so unless real_id the subs that make it are replaced by ones that
# pass.
sub run_rollout {
    my ( $self, %o ) = @_;
    my $stage = $self->make_stage(%o);
    my %env   = (
        $self->env,
        LAZYSITE_RELEASE_DIR => $stage,
        %{ $o{env} // {} },
        %{ $o{perl_env} // {} },
        DP_TOOL     => $self->{tool},
        DP_PERL     => 'local @ARGV = split /\x1f/, $ENV{DP_ARGV}, -1; exit( main::cmd_rollout() )',
        DP_PRE      => ( $o{real_id} ? '' : 'no warnings "redefine"; *main::rollout_require_root = sub { 1 }; *main::deploy_require_root = sub { 1 };' ),
        DP_ARGV     => join( "\x1f", @{ $o{perl_args} // $o{args} // [] } ),
        DP_VARNAMES => '',
        DP_OUTVARS  => '',
        DP_VARS_OUT => "$self->{H}/none",
    );
    local @ENV{ keys %env } = values %env;
    delete local @ENV{ @{ $o{unset_env} // [] } };
    my $r = run_child( [ $^X, "$self->{H}/perl-run.pl" ], timeout => 300 );
    $r = $self->_result( $r, "$self->{H}/none" );
    $r->{stage} = $stage;
    return $r;
}

# ---------------------------------------------------------------- what a run left behind

sub snapshot {
    my ($self) = @_;
    my $R = $self->{R};
    my %s;
    File::Find::find(
        {
            no_chdir => 1,
            wanted   => sub {
                my $p = $File::Find::name;
                return if $p eq $R;
                ( my $rel = $p ) =~ s{^\Q$R\E/}{};
                return if $rel =~ m{^(?:bin|script)(?:/|\z)} || $rel eq 'calls.log' || $rel =~ m{^hestia/bin(?:/|\z)};
                my @st   = lstat $p;
                my $mode = $st[2] & 07777;
                if ( -l _ ) { $s{$rel} = "link -> " . readlink($p) }
                elsif ( -d _ ) { $s{"$rel/"} = sprintf 'dir %04o', $mode }
                elsif ( -f _ ) { $s{$rel} = sprintf( "file %04o\n", $mode ) . slurp($p) }
            },
        },
        $R
    );
    return \%s;
}

# ---------------------------------------------------------------- the stand-in FastCGI server

sub _rec {
    my ( $t, $c ) = @_;
    my $pad = ( 8 - length($c) % 8 ) % 8;
    return pack( 'CCnnCC', 1, $t, 1, length $c, $pad, 0 ) . $c . ( "\0" x $pad );
}

my %ANSWER = (
    ok        => sub { _rec( 6, "Status: 200 OK\r\nContent-type: text/html\r\n\r\n" ) . _rec( 6, '' ) . _rec( 3, pack( 'NCx3', 0, 0 ) ) },
    ctype     => sub { _rec( 6, "Content-type: text/html\r\n\r\n<html></html>" ) . _rec( 6, '' ) . _rec( 3, pack( 'NCx3', 0, 0 ) ) },
    s503      => sub { _rec( 6, "Status: 503 Service Unavailable\r\n\r\n" ) . _rec( 6, '' ) . _rec( 3, pack( 'NCx3', 0, 0 ) ) },
    nonheader => sub { _rec( 6, "hello\r\n" ) . _rec( 6, '' ) . _rec( 3, pack( 'NCx3', 0, 0 ) ) },
    noend     => sub { _rec( 6, "Status: 200 OK\r\n\r\n" ) },
    garbage   => sub { "HTTP/1.1 400 Bad Request\r\n\r\n" },
    empty     => sub { '' },
    hang      => sub { sleep 8; '' },
);

# standin_start( MODE ) listens on the pool socket of the fixture's domain and answers each
# FastCGI request in MODE (ok ctype s503 nonheader noend garbage empty hang). It returns the
# pid; standin_stop( PID ) ends it. The socket is bound before the fork, so a client that
# connects at once is queued rather than refused.
sub standin_path { my $s = shift; return "$s->{R}/run/$s->{domain}.sock" }

sub standin_start {
    my ( $self, $mode ) = @_;
    my $answer = $ANSWER{$mode} or die "standin: no mode '$mode'\n";
    my $sock   = $self->standin_path;
    make_path( dirname($sock) );
    unlink $sock;
    socket( my $l, AF_UNIX, SOCK_STREAM, 0 ) or die "socket: $!";
    bind( $l, sockaddr_un($sock) ) or die "bind $sock: $!";
    listen( $l, 5 ) or die "listen: $!";
    my $pid = fork // die "fork: $!";
    if ( !$pid ) {
        $SIG{TERM} = sub { POSIX::_exit(0) };
        while ( accept( my $c, $l ) ) {
            my $buf = '';
          READ: while (1) {
                my $n = sysread( $c, $buf, 65536, length $buf );
                last unless $n;
                while ( length $buf >= 8 ) {
                    my ( undef, $t, undef, $len, $pad ) = unpack( 'CCnnC', $buf );
                    last if length $buf < 8 + $len + $pad;
                    $buf = substr( $buf, 8 + $len + $pad );
                    last READ if $t == 5 && $len == 0;
                }
            }
            my $out = $answer->();
            syswrite( $c, $out ) if length $out;
            close $c;
        }
        POSIX::_exit(0);
    }
    close $l;
    $STANDIN{$pid} = 1;
    return $pid;
}

sub standin_stop {
    my ( $self, $pid ) = @_;
    return unless $pid;
    kill 'TERM', $pid;
    waitpid $pid, 0;
    delete $STANDIN{$pid};
    return;
}

# ---------------------------------------------------------------- the comparison

sub _norm {
    my $t = shift;
    $t =~ s/\.bak-\d{14}/.bak-STAMP/g;

    # The file the rollout keeps the full list of its findings in is named by the time and the process.
    $t =~ s/(lazysite-rollout-findings-)\d{14}-\d+/${1}STAMP-PID/g;
    return $t;
}

# What a printed line carries that is the process's, not the run's: the process id in the name
# of a temporary file (`.tmp.PID`) and in install.pl's temporary manifest.
sub _norm_text {
    my $t = _norm(shift);
    $t =~ s/\.tmp\.\d+/.tmp.PID/g;
    $t =~ s/(lazysite-manifest-)\d+(\.json)/${1}PID$2/g;
    return $t;
}

# What a file carries that is the clock's: the time install.pl writes at the head of each line
# of the site's audit log, the time of the install in its state file, and the modification times
# the extension list cache records for the files it lists (and the order of its keys, which a
# process's hash gives it). Two runs a second apart differ there.
sub _norm_file {
    my ( $path, $text ) = @_;
    $text =~ s/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ /TIMESTAMP /mg if $path =~ m{/logs/audit\.log\z};
    $text =~ s/("installed_at" : )"[^"]*"/${1}"TIMESTAMP"/g     if $path =~ m{/\.install-state\.json\z};
    if ( $path =~ m{/cache/extension-list\.cache\z} ) {

        # The cache is JSON a hash wrote, so its keys come in the order that process had them.
        require JSON::PP;
        my $json = JSON::PP->new->canonical;
        $text = join "\n", map { /\A[\[{]/ ? eval { $json->encode( $json->decode($_) ) } // $_ : $_ } split /\n/, $text, -1;
        $text =~ s/:1[0-9]{9}\b/:EPOCH/g;
    }
    return $text;
}

sub _apply {
    my ( $text, $decls, $what, $diffs ) = @_;
    for my $d (@$decls) {
        my ( $re, $rep, $why ) = @$d;
        my $n = ref $rep eq 'CODE' ? ( $text =~ s/$re/$rep->()/ge ) : ( $text =~ s/$re/$rep/g );
        push @$diffs, "the declared difference ($why) did not occur in the shell's $what" unless $n;
    }
    return $text;
}

# compare( \%res, %o ) -> a list of differences (empty: the two sides agree)
#   diffs       => { out|err|calls => [ [ qr, replacement, why ] ] }  applied to the SHELL side
#                  (the replacement is a string, or a code ref that returns one)
#   file_diffs  => { PATH => [ [ qr, replacement, why ] ] }           the same, on a file's text
#   shell_only  => [ PATH ... ]   files only the shell run leaves (they must exist there, not in Perl)
#   perl_only   => [ PATH ... ]   and the other way
#   rc_differs  => [ shell_rc, perl_rc, why ]   an exit status that is meant to differ
#   vars_differ => { NAME => [ shell_value, perl_value, why ] }   a global that is meant to differ
#   repeats_collapsed => 1   runs of one identical call line count as one, on both sides: for
#                            a wait loop, whose number of tries depends on the clock
sub compare {
    my ( $r, %o ) = @_;
    if ( $o{repeats_collapsed} ) {
        $r = { %$r };
        for my $side (qw(shell perl)) {
            $r->{$side} = { %{ $r->{$side} } };
            $r->{$side}{calls} =~ s/^(.*\n)\1+/$1/mg;
        }
    }
    my ( $s, $p ) = @{$r}{qw(shell perl)};
    my @d;
    my %so = map { $_ => 1 } @{ $o{shell_only} // [] };
    my %po = map { $_ => 1 } @{ $o{perl_only} // [] };

    my ( $src, $prc ) = ( $s->{rc}, $p->{rc} );
    if ( my $x = $o{rc_differs} ) {
        push @d, "rc: expected shell $x->[0] and perl $x->[1] ($x->[2]), got $src and $prc" unless $src == $x->[0] && $prc == $x->[1];
    }
    else {
        push @d, "rc: shell $src, perl $prc" unless $src == $prc;
    }
    for my $stream (qw(out err calls)) {
        my $st = _norm_text( $s->{$stream} );
        my $pt = _norm_text( $p->{$stream} );
        $st = _apply( $st, $o{diffs}{$stream} // [], $stream, \@d );
        push @d, "$stream differs:\n" . _diff( $st, $pt ) unless $st eq $pt;
    }
    my ( %sf, %pf );
    %sf = map { _norm($_) => _norm_file( $_, $s->{files}{$_} ) } keys %{ $s->{files} };
    %pf = map { _norm($_) => _norm_file( $_, $p->{files}{$_} ) } keys %{ $p->{files} };
    for my $f ( sort keys %so ) {
        push @d, "shell_only file $f is not left by the shell run" unless exists $sf{$f};
        push @d, "shell_only file $f is left by the Perl run too"  if exists $pf{$f};
        delete $sf{$f};
    }
    for my $f ( sort keys %po ) {
        push @d, "perl_only file $f is not left by the Perl run" unless exists $pf{$f};
        push @d, "perl_only file $f is left by the shell run too" if exists $sf{$f};
        delete $pf{$f};
    }
    for my $f ( sort keys %{ { %sf, %pf } } ) {
        push @d, "file $f: shell leaves a '.tmp.PID' file"    if $f =~ /\.tmp\.\d+/ && exists $sf{$f};
        push @d, "file $f: perl leaves a '.tmp.PID' file"     if $f =~ /\.tmp\.\d+/ && exists $pf{$f};
        next if $f =~ /\.tmp\.\d+/;
        if ( !exists $pf{$f} ) { push @d, "file $f: only the shell run leaves it"; next }
        if ( !exists $sf{$f} ) { push @d, "file $f: only the Perl run leaves it"; next }
        my $st = $sf{$f};
        $st = _apply( $st, $o{file_diffs}{$f} // [], "file $f", \@d ) if $o{file_diffs}{$f};
        push @d, "file $f differs:\n" . _diff( $st, $pf{$f} ) unless $st eq $pf{$f};
    }
    for my $n ( sort keys %{ { %{ $s->{vars} }, %{ $p->{vars} } } } ) {
        my ( $sv, $pv ) = ( $s->{vars}{$n} // '', $p->{vars}{$n} // '' );
        if ( my $x = $o{vars_differ}{$n} ) {
            push @d, "variable $n: expected shell '$x->[0]' and perl '$x->[1]' ($x->[2]), got '$sv' and '$pv'" unless $sv eq $x->[0] && $pv eq $x->[1];
            next;
        }
        push @d, "variable $n: shell '$sv', perl '$pv'" unless $sv eq $pv;
    }
    for my $n ( sort keys %{ $o{vars_differ} // {} } ) {
        push @d, "vars_differ names $n, which neither side read back" unless exists $s->{vars}{$n} || exists $p->{vars}{$n};
    }
    return @d;
}

sub _diff {
    my ( $a, $b ) = @_;
    my @a = split /\n/, $a, -1;
    my @b = split /\n/, $b, -1;
    for my $i ( 0 .. ( @a > @b ? $#a : $#b ) ) {
        next if ( $a[$i] // "\0" ) eq ( $b[$i] // "\0" );
        return sprintf "  line %d\n    shell: %s\n    perl:  %s", $i + 1, $a[$i] // '(none)', $b[$i] // '(none)';
    }
    return '  (no line differs)';
}

# parity( LABEL, %o ): reset, [setup], run the shell; reset, [setup], run the Perl; compare.
# %o: fn args shell perl vars outvars pre_shell pre_perl (the runners'), fixture (reset's
# options), setup (a code ref called after each reset with the fixture and 'shell'|'perl'),
# standin (a stand-in mode, up for the run), and compare's options. Returns { shell, perl }.
# With whole => 1 the runs are of the whole script and the whole verb (args, real_id); with
# whole => 'rollout' of the whole updater and the whole `rollout` verb (n960, SM1540 step 3).
sub parity {
    my ( $self, $label, %o ) = @_;
    my %res;
    my ( $run_shell, $run_perl ) = !$o{whole} ? qw(run_shell run_perl) : $o{whole} eq 'rollout' ? qw(run_updater run_rollout) : qw(run_script run_verb);
    # Both sides run install.pl from the checkout, which reads (or, when absent, generates) the
    # checkout's release-manifest.json. Tests that make or remove that file hold the root lock,
    # so hold it across the pair: without it a parallel suite changed the file between the two
    # runs and the sides differed on a line neither wrote (the 0.17.12 integration suite).
    my $root_lock = TestHelper::repo_root_lock();
    for my $side (qw(shell perl)) {
        $self->reset( %{ $o{fixture} // {} }, ( ( $o{fn} // '' ) =~ /\Apool_conf_/ ? ( limits_defaults => 1 ) : () ) );    # the conf-editing functions are held to the conf text exactly
        $o{setup}->( $self, $side ) if $o{setup};
        my $pid = $o{standin} ? $self->standin_start( $o{standin} ) : undef;
        $res{$side} = $side eq 'shell' ? $self->$run_shell(%o) : $self->$run_perl(%o);
        $self->standin_stop($pid) if $pid;
    }
    my @d = compare( \%res, %o );
    Test::More::ok( !@d, $label )
        or Test::More::diag( join( "\n", @d ), "\n--- shell stdout:\n$res{shell}{out}--- shell stderr:\n$res{shell}{err}--- perl stdout:\n$res{perl}{out}--- perl stderr:\n$res{perl}{err}" );
    return \%res;
}

1;

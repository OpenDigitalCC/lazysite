#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE DEB'S DEPLOY DOES WHAT THE SCRIPT DOES, THE POOL'S
# CONF AND THE SWITCH.
#
# What the deploy does to a pool conf already on the host (the user and front-door migrations),
# what it prepares for a pool (pool_prepare), and how a pool is switched on, off and put back
# (pool_on, pool_off, pool_fail, pool_sync) run here as the shell function and the Perl sub of
# the same name against one fixture (t/lib/DeployParity.pm), for each branch the function has:
# the same files, calls, lines, status and globals. The pool is a stand-in FastCGI server on the
# fixture's socket, in the mode the test names. Where the deb must differ from the tarball the
# test says so in a declared difference.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp says captured);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new;

# A pool conf the deploy writes names, in its two header lines, the flow that wrote it.
my $HDR = { 'etc/lazysite/pools/example.test.conf' => [ [ qr/written by lazysite-hestia-deploy\.sh\n# \(tarball flow\)/, "written by lazysite-hestia-domain deploy\n# (deb flow)", 'the header names the flow' ] ] };

subtest 'pool_conf_migrate_user: the old default USER=www-data moves to the site user, any other is the operator\'s' => sub {
    my $conf = 'etc/lazysite/pools/example.test.conf';
    my $cpath = $fx->path($conf);
    my %o = ( fn => 'pool_conf_migrate_user', args => [$cpath] );
    my $with = sub { my ( $text, $mode ) = @_; return ( fixture => { pool_conf => $text }, setup => sub { chmod $mode, $_[0]->path($conf) if $mode } ) };
    my $mode = sub { sprintf 'file %04o', $_[0] };

    my $r = $fx->parity( 'USER=www-data: the old default', %o, $with->("DOCROOT=/d\nUSER=www-data\nGROUP=www-data\nWORKERS=3\n") );
    is( $r->{perl}{files}{$conf}, $mode->(0644) . "\nDOCROOT=/d\nUSER=siteuser\nGROUP=www-data\nWORKERS=3\n", 'moves to the site user, GROUP untouched' )
        or diag $r->{perl}{files}{$conf};
    is( $r->{perl}{out}, "    pool: now runs as siteuser, the site's own user (was www-data; ruling 310)\n", 'and says so' );
    like( $r->{perl}{files}{findings}, qr/\nexample\.test\tNOTE: pool now runs as siteuser, the site's own user \(was www-data; ruling 310\)\n\z/, 'and the quiet report gets the NOTE' );

    $r = $fx->parity( 'the mode of the conf is kept', %o, $with->( "USER=www-data\n", 0640 ) );
    like( $r->{perl}{files}{$conf}, qr/\Afile 0640\nUSER=siteuser\n\z/, '0640 stays 0640' );

    $r = $fx->parity( 'USER already the site user', %o, $with->("USER=siteuser\n") );
    is( $r->{perl}{files}{$conf}, $mode->(0644) . "\nUSER=siteuser\n", 'unchanged' ) or diag $r->{perl}{files}{$conf};
    is( $r->{perl}{out}, '', 'and silent' );

    $r = $fx->parity( 'USER an operator\'s choice', %o, $with->("USER=deploy\n") );
    like( $r->{perl}{files}{$conf}, qr/\nUSER=deploy\n\z/, 'never touched' );

    $r = $fx->parity( 'the site\'s own user is www-data', %o, $with->("USER=www-data\n"), vars => { U => 'www-data' } );
    like( $r->{perl}{files}{$conf}, qr/\nUSER=www-data\n\z/, 'nothing to move to' );
    is( $r->{perl}{out}, '', 'silent' );

    $r = $fx->parity( 'no USER= line', %o, $with->("DOCROOT=/d\nWORKERS=3\n") );
    is( $r->{perl}{out}, '', 'untouched and silent' );

    $r = $fx->parity( 'two USER= lines: the first decides', %o, $with->("USER=deploy\nUSER=www-data\n") );
    like( $r->{perl}{files}{$conf}, qr/\nUSER=deploy\nUSER=www-data\n\z/, 'the first is the operator\'s, so none is touched' );

    $r = $fx->parity( 'two www-data lines: both move (sed does every line)', %o, $with->("USER=www-data\nUSER=www-data\n") );
    like( $r->{perl}{files}{$conf}, qr/\nUSER=siteuser\nUSER=siteuser\n\z/, 'both' );

    $r = $fx->parity( 'a value that only begins with www-data', %o, $with->("USER=www-data2\n") );
    like( $r->{perl}{files}{$conf}, qr/\nUSER=www-data2\n\z/, 'is not the old default' );

    $r = $fx->parity( 'the last line has no newline', %o, $with->("DOCROOT=/d\nUSER=www-data") );
    like( $r->{perl}{files}{$conf}, qr/\nDOCROOT=\/d\nUSER=siteuser\z/, 'it is moved and left unterminated, as sed leaves it' );
};

subtest 'pool_conf_front_door: a conf that does not say FRONT_DOOR=1 gets it, so the pool routes every request' => sub {
    my $conf  = 'etc/lazysite/pools/example.test.conf';
    my $cpath = $fx->path($conf);
    my %o     = ( fn => 'pool_conf_front_door', args => [$cpath] );
    my $with  = sub { my ( $text, $mode ) = @_; return ( fixture => { pool_conf => $text }, setup => sub { chmod $mode, $_[0]->path($conf) if $mode } ) };
    my $note  = "    pool: now routes every request itself (FRONT_DOOR=1; ruling 341)\n";

    my $r = $fx->parity( 'no FRONT_DOOR= line', %o, $with->("DOCROOT=/d\nWORKERS=3\n") );
    is( $r->{perl}{files}{$conf}, "file 0644\nDOCROOT=/d\nWORKERS=3\nFRONT_DOOR=1\n", 'one is added at the end' );
    is( $r->{perl}{out}, $note, 'and the console says so' );
    like( $r->{perl}{files}{findings}, qr/\nexample\.test\tNOTE: pool now routes every request itself \(FRONT_DOOR=1; ruling 341\)\n\z/, 'and the quiet report gets the NOTE' );

    for my $yes (qw(1 true yes on TRUE Yes ON)) {
        $r = $fx->parity( "FRONT_DOOR=$yes", %o, $with->("FRONT_DOOR=$yes\nWORKERS=3\n") );
        is( $r->{perl}{files}{$conf}, "file 0644\nFRONT_DOOR=$yes\nWORKERS=3\n", "$yes is yes: unchanged" );
        is( $r->{perl}{out}, '', 'and silent' );
    }
    for my $no ( '0', 'no', 'off', 'false', '', '2', ' 1' ) {
        $r = $fx->parity( "FRONT_DOOR=$no", %o, $with->("DOCROOT=/d\nFRONT_DOOR=$no\nWORKERS=3\n") );
        is( $r->{perl}{files}{$conf}, "file 0644\nDOCROOT=/d\nFRONT_DOOR=1\nWORKERS=3\n", "'$no' is not yes: set to 1, in place" );
        is( $r->{perl}{out}, $note, 'with the note' );
    }

    $r = $fx->parity( 'two lines, the last says yes', %o, $with->("FRONT_DOOR=0\nFRONT_DOOR=1\n") );
    is( $r->{perl}{files}{$conf}, "file 0644\nFRONT_DOOR=0\nFRONT_DOOR=1\n", 'the last decides: unchanged' );
    $r = $fx->parity( 'two lines, the last says no', %o, $with->("FRONT_DOOR=1\nFRONT_DOOR=0\n") );
    is( $r->{perl}{files}{$conf}, "file 0644\nFRONT_DOOR=1\nFRONT_DOOR=1\n", 'every FRONT_DOOR= line is set to 1' );

    $r = $fx->parity( 'the mode is kept when a line is changed', %o, $with->( "FRONT_DOOR=0\n", 0640 ) );
    like( $r->{perl}{files}{$conf}, qr/\Afile 0640\nFRONT_DOOR=1\n\z/, '0640 stays 0640' );

    $r = $fx->parity( 'a key that only ends in FRONT_DOOR=', %o, $with->("X_FRONT_DOOR=1\n") );
    like( $r->{perl}{files}{$conf}, qr/\nX_FRONT_DOOR=1\nFRONT_DOOR=1\n\z/, 'is not it' );

    $r = $fx->parity( 'the last line has no newline: the line is appended to it, as the script does', %o, $with->("WORKERS=3") );
    is( $r->{perl}{files}{$conf}, "file 0644\nWORKERS=3FRONT_DOOR=1\n", 'a quirk of the script, kept' );
};

subtest 'pool_prepare: what the pool needs on the host - its conf and the Hestia template' => sub {
    my $conf  = 'etc/lazysite/pools/example.test.conf';
    my $dom   = $fx->dom;
    my $hdir  = $fx->path('hestia/data/templates/web/apache2/php-fpm');
    my %o     = ( fn => 'pool_prepare', outvars => [qw(POOL_WHY POOL_UNIT_CHANGED)] );
    # The conf's two header lines name the flow that wrote it.
    my $hdr   = { $conf => [ [ qr/written by lazysite-hestia-deploy\.sh\n# \(tarball flow\)/, "written by lazysite-hestia-domain deploy\n# (deb flow)", 'the header names the flow' ] ] };
    my $fresh = "# lazysite FastCGI pool for example.test - written by lazysite-hestia-domain deploy\n# (deb flow); consumed by lazysite\@.service. WORKERS=3 (ruling 345): the relay cap is two, one worker stays for pages.\n"
              . "DOCROOT=$dom/public_html\nUSER=siteuser\nGROUP=www-data\nCGIBIN=$dom/cgi-bin\nFRONT_DOOR=1\nWORKERS=3\n";
    my $umode = sprintf 'file %04o', 0666 & ~umask;

    my $r = $fx->parity( 'a first pool: the conf is written and the templates installed', %o, fixture => { pool_conf => undef }, file_diffs => $hdr );
    is( $r->{perl}{rc}, 0, 'prepared' );
    is( $r->{perl}{files}{$conf}, "$umode\n$fresh", 'the conf: DOCROOT, USER (the site\'s own), GROUP, CGIBIN, FRONT_DOOR=1, WORKERS=3' );
    # Ruling 365 (n972): a new conf carries no limit keys, so the defaults apply and the deploy says so, then writes the drop-in.
    my $lim = "    pool: limits not set in " . $fx->path($conf) . " take the defaults: CPU_QUOTA=100% (default), MEMORY_MAX=768M (default), RELAY_NICE=10 (default); set a value there to change one, or off to turn it off\n"
            . "    pool: limits set (CPUQuota=100%, MemoryMax=768M, MemoryHigh=724775731, MemorySwapMax=0) in " . $fx->path('etc/systemd/system/lazysite@example.test.service.d/50-limits.conf') . "; they take effect at the pool's next restart\n";
    is( $r->{perl}{out}, $lim . join( '', map {"    installed: $hdir/lazysite-fcgi.$_\n"} qw(tpl stpl sh) ), 'the defaults are said, and the template files go in, one line each' );
    is( $r->{perl}{calls}, "perl -MFCGI -e1\nsudo -u siteuser perl -c $dom/cgi-bin/lazysite-processor.pl\n",
        'the FCGI module was asked for, Apache needed no a2enmod, and the site\'s own processor was compiled as the site user (ruling 356)' );
    is( $r->{perl}{vars}{POOL_UNIT_CHANGED}, '1', 'the drop-in is new, so systemd is told (the unit itself is the package\'s)' );

    my $off = "CPU_QUOTA=off\nMEMORY_MAX=off\nRELAY_NICE=off\n";
    $r = $fx->parity( 'a conf that is already there keeps what an operator tuned', %o, fixture => { pool_conf => "DOCROOT=/d\nUSER=siteuser\nFRONT_DOOR=1\nWORKERS=5\n$off", hestia_tpl => 'all' } );
    is( $r->{perl}{files}{$conf}, "file 0644\nDOCROOT=/d\nUSER=siteuser\nFRONT_DOOR=1\nWORKERS=5\n$off", 'untouched' ) or diag $r->{perl}{files}{$conf};
    is( $r->{perl}{out}, '', 'silent' );

    $r = $fx->parity( 'an old conf gets both migrations, the user first', %o, fixture => { pool_conf => "USER=www-data\nWORKERS=3\n$off", hestia_tpl => 'all' } );
    like( $r->{perl}{files}{$conf}, qr/\nUSER=siteuser\nWORKERS=3\n\Q$off\EFRONT_DOOR=1\n\z/, 'the user moves, the front door is added' );
    like( $r->{perl}{out}, qr/\A    pool: now runs as siteuser.*\n    pool: now routes every request itself/s, 'the two notes, in that order' );

    $r = $fx->parity( 'no perl FCGI', %o, setup => sub { $_[0]->flag('no-fcgi') } );
    is( $r->{perl}{rc}, 1, 'not prepared' );
    is( $r->{perl}{vars}{POOL_WHY}, 'the perl FCGI module is not installed (apt install libfcgi-perl libfcgi-procmanager-perl)', 'naming the packages' );
    is( $r->{perl}{calls}, "perl -MFCGI -e1\n", 'and going no further (Apache is not asked)' );
    ok( !exists $r->{perl}{files}{$conf}, 'no conf written' );

    $r = $fx->parity( 'Apache cannot proxy', %o, fixture => { apache => 0 }, setup => sub { $_[0]->flag('a2enmod-fails') } );
    is( $r->{perl}{rc}, 1, 'not prepared' );
    like( $r->{perl}{vars}{POOL_WHY}, qr/^Apache module proxy is not enabled and a2enmod could not enable it/, 'POOL_WHY says Apache' );
    ok( !exists $r->{perl}{files}{$conf}, 'no conf written' );

    $r = $fx->parity( 'the release has no launcher', %o, vars => { STAGE => $fx->path('rel') }, setup => sub { spit( $_[0]->path('rel/README'), "x\n" ) } );
    is( $r->{perl}{rc}, 1, 'not prepared' );
    is( $r->{perl}{vars}{POOL_WHY}, 'the release has no tools/lazysite-pool.pl', 'naming the file' );

    $r = $fx->parity( 'Hestia has no template directory: the conf is already written', %o, fixture => { pool_conf => undef }, file_diffs => $hdr,
        setup => sub { rmdir $_[0]->path('hestia/data/templates/web/apache2/php-fpm') or die } );
    is( $r->{perl}{rc}, 1, 'not prepared' );
    like( $r->{perl}{vars}{POOL_WHY}, qr/^Hestia has no \S+ to put the lazysite-fcgi template in$/, 'POOL_WHY from the template step' );
    is( $r->{perl}{files}{$conf}, "$umode\n$fresh", 'the conf stays' );

    # THE DEB DIFFERS: the script installs the launcher and the unit from the release; the
    # deb package ships both, so the tool leaves them as the package put them.
    my $launcher = 'lib/lazysite/tools/lazysite-pool.pl';
    my $unit     = 'etc/systemd/system/lazysite@.service';
    $r = $fx->parity( 'the host\'s launcher is not the release\'s',
        %o, fixture => { hestia_tpl => 'all' }, setup => sub { spit( $_[0]->path($launcher), "# an older launcher\n", 0755 ) },
        file_diffs => { %$hdr, $launcher => [ [ qr/\A.*\z/s, "file 0755\n# an older launcher\n", 'the script refreshes the launcher from the release; the deb package owns it, so the tool leaves it' ] ] } );
    is( $r->{perl}{files}{$launcher}, "file 0755\n# an older launcher\n", 'the tool leaves it' );
    like( $r->{shell}{files}{$launcher}, qr/\Afile 0755\n#!/, 'the script replaced it with the release\'s' );

    $r = $fx->parity( 'the host\'s unit is not the release\'s',
        %o, fixture => { hestia_tpl => 'all' }, setup => sub { spit( $_[0]->path($unit), "[Unit]\n# older\n" ) },
        file_diffs => { %$hdr, $unit => [ [ qr/\A.*\z/s, "file 0644\n[Unit]\n# older\n", 'the script installs the unit from the release; the deb package owns it' ] ] } );
    # Both say 1 since ruling 365: the new conf has the defaults, so both write the drop-in and tell systemd.
    is( $r->{perl}{vars}{POOL_UNIT_CHANGED}, '1', 'the tool says the drop-in changed (it never changes the unit itself)' );
    is( $r->{shell}{vars}{POOL_UNIT_CHANGED}, '1', 'the script says one did' );

    # And where the host has neither, the script puts them there and the tool names what is
    # missing: a deb host without the unit is a host without lazysite-common.
    $fx->reset( host_files => 0, hestia_tpl => 'all' );
    my $s = $fx->run_shell( %o );
    is( $s->{rc}, 0, 'the script installs the launcher and the unit' );
    like( $s->{files}{$launcher}, qr/\Afile 0755\n#!/, 'the launcher, mode 0755' );
    like( $s->{files}{$unit},     qr/\Afile 0644\n.*^\[Unit\]$/ms, 'the unit, mode 0644' );
    is( $s->{vars}{POOL_UNIT_CHANGED}, '1', 'and says the unit changed' );
    $fx->reset( host_files => 0, hestia_tpl => 'all' );
    my $p = $fx->run_perl( %o );
    is( $p->{rc}, 1, 'the tool does not' );
    is( $p->{vars}{POOL_WHY}, 'the lazysite@.service unit is not installed under ' . $fx->path('etc/systemd/system') . ' (is lazysite-common installed?)', 'it names the unit and the package' );
    ok( !exists $p->{files}{$launcher} && !exists $p->{files}{$unit}, 'and installs neither' );
};

subtest 'pool_fail: the site goes back on lazysite-app, the pool is stopped, and one line says why' => sub {
    my $reg  = 'etc/lazysite/sites.d/example.test';
    my $web  = 'hestia/data/users/siteuser/web.conf';
    my $base = "docroot=/d\ncgibin=/c\nowner=siteuser\nchannel=edge\npolicy=manual\n";
    my %o    = ( fn => 'pool_fail' );
    my $unit = 'lazysite@example.test.service';

    my $r = $fx->parity( 'a site on the pool', %o, fixture => { tpl => 'lazysite-fcgi', registry => $base . "pool=on\n" }, vars => { POOL_WHY => 'the pool did not answer on /run/x.sock' },
        setup => sub { $_[0]->set_active($unit) } );
    is( $r->{perl}{rc}, 1, 'fails, always' );
    is( $r->{perl}{calls}, "v-change-web-domain-tpl siteuser example.test lazysite-app yes\nsystemctl disable --now $unit\n", 'lazysite-app is put back, then the pool is stopped' );
    like( $r->{perl}{files}{$web}, qr/DOMAIN='example\.test' .* TPL='lazysite-app'/, 'Hestia records lazysite-app' );
    is( $r->{perl}{files}{$reg}, "file 0644\n$base", 'the pool= key is cleared, so the next run tries again' );
    ok( !exists $r->{perl}{files}{"state/active/$unit"}, 'the unit is not running' );
    is( $r->{perl}{out}, "FAIL: pool: example.test: the pool did not answer on /run/x.sock; the site stays on lazysite-app (plain CGI). Fix that and run this deploy again.\n", 'one WARN line, with the reason' );

    $r = $fx->parity( 'a site on lazysite-app', %o, vars => { POOL_WHY => 'x' }, fixture => { registry => $base . "pool=off\n" } );
    is( $r->{perl}{calls}, "systemctl disable --now $unit\n", 'the template is not asked for again' );
    is( $r->{perl}{files}{$reg}, "file 0644\n$base", 'the key is cleared (an opt-out too: the script does)' );

    $r = $fx->parity( 'no reason given', %o, fixture => { tpl => 'lazysite-cgi' } );
    like( $r->{perl}{out}, qr/\AFAIL: pool: example\.test: the pool could not be started; the site stays on lazysite-app/, 'a default reason' );
    unlike( $r->{perl}{calls}, qr/v-change-web-domain-tpl/, 'a site on another template is not changed' );

    $r = $fx->parity( 'Hestia refuses to put lazysite-app back', %o, fixture => { tpl => 'lazysite-fcgi' }, vars => { POOL_WHY => 'x' }, setup => sub { $_[0]->flag('refuse-tpl') } );
    like( $r->{perl}{out}, qr{\A  \(could not put lazysite-app back - run: \S+/v-change-web-domain-tpl siteuser example\.test lazysite-app yes\)\nFAIL: pool: }, 'the command is named, and the FAIL follows' );
    like( $r->{perl}{files}{$web}, qr/DOMAIN='example\.test' .* TPL='lazysite-fcgi'/, 'the template is as it was' );

    $r = $fx->parity( 'no entry in the registry and no web.conf line', %o, fixture => { registry => '' }, vars => { POOL_WHY => 'x' }, setup => sub { unlink $_[0]->path($web) } );
    ok( !exists $r->{perl}{files}{$reg}, 'no entry is made for the key it clears' );
    is( $r->{perl}{calls}, "systemctl disable --now $unit\n", 'only the stop' );

    $r = $fx->parity( 'systemctl failing to disable is no matter', %o, vars => { POOL_WHY => 'x' }, setup => sub { $_[0]->flag('systemctl-fail-disable') } );
    is( $r->{perl}{rc}, 1, 'still the one line and the failure' );
};

subtest 'pool_on: the pool is started, must answer, and only then is the site moved to it' => sub {
    my $reg   = 'etc/lazysite/sites.d/example.test';
    my $web   = 'hestia/data/users/siteuser/web.conf';
    my $unit  = 'lazysite@example.test.service';
    my $base  = "docroot=/d\ncgibin=/c\nowner=siteuser\nchannel=edge\npolicy=manual\n";
    my %o     = ( fn => 'pool_on', outvars => [qw(POOL_WHY PROBE_WHY ROUTE_WHY)], standin => 'ok', file_diffs => $HDR );
    my $tpl   = sub { $_[0]{perl}{files}{$web} =~ /DOMAIN='example\.test' .* TPL='([^']*)'/ ? $1 : '?' };
    my %host  = ( hestia_tpl => 'all', registry => $base );
    # Ruling 365: the conf the deploy writes has no limit keys, so these two lines come first (the limits are t/tools/894, 903).
    my $L     = qr/(?:    pool: limits (?:not set|set) [^\n]*\n){2}/;

    # A lazysite-app site: the pool is started, answers, and the site is switched.
    my $r = $fx->parity( 'a site on lazysite-app is switched to the pool', %o, fixture => { %host } );
    is( $r->{perl}{rc}, 0, 'on' );
    is( $tpl->($r), 'lazysite-fcgi', 'the site is on lazysite-fcgi' );
    like( $r->{perl}{files}{$reg}, qr/\npool=on\n\z/, 'the registry entry says pool=on' );
    like( $r->{perl}{out}, qr/\A$L    pool: switched on: lazysite-fcgi, socket \S+example\.test\.sock\n\z/, 'and says so (and nothing else: the templates were there)' );
    like( $r->{perl}{calls}, qr/^systemctl is-active --quiet \S+\nsystemctl enable --now \Q$unit\E\nsystemctl is-active --quiet \Q$unit\E\nv-change-web-domain-tpl siteuser example\.test lazysite-fcgi yes\ncurl /m,
        'in order: the unit is asked after, enabled and started, asked again, the template changed AFTER the pool is up, Apache asked' );
    like( $r->{perl}{files}{findings}, qr/\nexample\.test\tNOTE: pool switched on: lazysite-fcgi, socket /, 'and the NOTE' );

    # An upgrade: the pool is running, so it is restarted.
    $r = $fx->parity( 'a running pool is restarted', %o, fixture => { %host, tpl => 'lazysite-fcgi', registry => $base . "pool=on\n" }, setup => sub { $_[0]->set_active($unit) } );
    is( $r->{perl}{rc}, 0, 'on' );
    like( $r->{perl}{calls}, qr/systemctl enable \Q$unit\E\nsystemctl restart \Q$unit\E\n/, 'enabled quietly, then restarted' );
    unlike( $r->{perl}{calls}, qr/--now/, 'not started again' );
    like( $r->{perl}{out}, qr/\A$L    FastCGI pool restarted on the new release\n\z/, 'the one line' );
    unlike( $r->{perl}{calls}, qr/v-change-web-domain-tpl/, 'the site was on the pool: no template change' );
    like( $r->{perl}{files}{$reg}, qr/\npool=on\n\z/, 'pool=on, once' );

    $r = $fx->parity( 'a pooled site whose vhost is of an older template is rebuilt', %o, fixture => { %host, tpl => 'lazysite-fcgi', vhost => 'stale', registry => $base . "pool=on\n" } );
    like( $r->{perl}{calls}, qr/^v-rebuild-web-domain siteuser example\.test yes\n.*^curl /ms, 'rebuilt before Apache is asked' );
    like( $r->{perl}{out}, qr/\A$L    pool: vhost rebuilt from the release's templates\n    FastCGI pool restarted on the new release\n\z/, 'with its note' );

    $r = $fx->parity( 'a pooled site whose rebuild Hestia refuses', %o, fixture => { %host, tpl => 'lazysite-fcgi', vhost => 'stale', registry => $base . "pool=on\n" }, setup => sub { $_[0]->flag('refuse-rebuild') } );
    is( $r->{perl}{rc}, 1, 'off' );
    is( $tpl->($r), 'lazysite-app', 'put back on lazysite-app' );
    like( $r->{perl}{out}, qr/^FAIL: pool: example\.test: Hestia refused to rebuild the vhost from the release's templates;/m, 'with the reason' );
    unlike( $r->{perl}{files}{$reg}, qr/pool=/, 'and the key cleared' );

    $r = $fx->parity( 'a first switch whose nginx files are old: rebuilt after the change', %o, fixture => { %host, nginx => 'stale' } );
    is( $tpl->($r), 'lazysite-fcgi', 'on' );
    like( $r->{perl}{calls}, qr/^v-change-web-domain-tpl .* lazysite-fcgi yes\nv-rebuild-web-domain siteuser example\.test yes\ncurl /m, 'the rebuild follows the template change' );

    $r = $fx->parity( 'a first switch whose rebuild Hestia refuses', %o, fixture => { %host, nginx => 'stale' }, setup => sub { $_[0]->flag('refuse-rebuild') } );
    is( $r->{perl}{rc}, 1, 'off' );
    is( $tpl->($r), 'lazysite-app', 'the site is put back' );

    # What fails, each one the pool_fail.
    $r = $fx->parity( 'the host is not ready for a pool (no FCGI)', %o, fixture => { %host }, setup => sub { $_[0]->flag('no-fcgi') } );
    is( $r->{perl}{rc}, 1, 'off' );
    like( $r->{perl}{out}, qr/\AFAIL: pool: example\.test: the perl FCGI module is not installed \(apt install libfcgi-perl libfcgi-procmanager-perl\);/, 'with the reason' );
    is( $tpl->($r), 'lazysite-app', 'the site is where it was' );
    unlike( $r->{perl}{calls}, qr/enable|restart/, 'and the unit was not started' );

    $r = $fx->parity( 'a running pool that cannot be restarted', %o, fixture => { %host }, setup => sub { $_[0]->set_active($unit); $_[0]->flag('systemctl-fail-restart') } );
    is( $r->{perl}{rc}, 1, 'off' );
    like( $r->{perl}{out}, qr/FAIL: pool: example\.test: could not restart lazysite\@example\.test;/, 'says so' );

    $r = $fx->parity( 'a pool that cannot be started', %o, fixture => { %host }, setup => sub { $_[0]->flag('systemctl-fail-enable') } );
    is( $r->{perl}{rc}, 1, 'off' );
    like( $r->{perl}{out}, qr/FAIL: pool: example\.test: could not start lazysite\@example\.test;/, 'says so' );

    $r = $fx->parity( 'a pool that does not answer', %o, fixture => { %host }, standin => undef );
    is( $r->{perl}{rc}, 1, 'off' );
    like( $r->{perl}{out}, qr/FAIL: pool: example\.test: the pool did not answer on \S+example\.test\.sock \(cannot connect: No such file or directory\); the site stays on lazysite-app/, 'with the probe\'s reason' );
    like( $r->{perl}{calls}, qr/^journalctl -u \Q$unit\E -n 10 --no-pager -o cat$/m, 'the unit\'s journal was read (ruling 356)' );
    is( $tpl->($r), 'lazysite-app', 'the site is NOT switched' );

    $r = $fx->parity( 'a pool that answers 503', %o, fixture => { %host }, standin => 's503' );
    like( $r->{perl}{vars}{POOL_WHY}, qr/\(answered Status: 503 Service Unavailable\)/, 'the status is in the reason' );

    $r = $fx->parity( 'Hestia refuses the change to lazysite-fcgi', %o, fixture => { %host }, setup => sub { $_[0]->flag('refuse-tpl') } );
    is( $r->{perl}{rc}, 1, 'off' );
    like( $r->{perl}{out}, qr/FAIL: pool: example\.test: Hestia refused the change to lazysite-fcgi;/, 'says so' );
    is( $tpl->($r), 'lazysite-app', 'and the site is where it was' );

    $r = $fx->parity( 'Apache does not send pages to the pool (a 403)', %o, fixture => { %host },
        setup => sub { $_[0]->curl_answer( 403, "<html><head><title>403 Forbidden</title></head></html>\n" ) } );
    is( $r->{perl}{rc}, 1, 'off' );
    like( $r->{perl}{out}, qr/FAIL: pool: example\.test: Apache answered 403 for https:\/\/example\.test:8443\/, so its vhost does not send pages to the pool;/, 'with the status' );
    like( $r->{perl}{calls}, qr/v-change-web-domain-tpl siteuser example\.test lazysite-fcgi yes\n.*curl .*v-change-web-domain-tpl siteuser example\.test lazysite-app yes\n/s, 'the site was switched and is put back' );
    is( $tpl->($r), 'lazysite-app', 'on lazysite-app' );

    $r = $fx->parity( 'a pooled site Apache no longer routes', %o, fixture => { %host, tpl => 'lazysite-fcgi', registry => $base . "pool=on\n" },
        setup => sub { $_[0]->curl_answer(503) } );
    is( $tpl->($r), 'lazysite-app', 'is put back on lazysite-app' );
    unlike( $r->{perl}{files}{$reg}, qr/pool=/, 'and the key cleared, so the next run tries again' );
};

subtest 'pool_off: the opt-out is recorded, lazysite-app restored, the pool stopped, its conf and socket removed' => sub {
    my $reg   = 'etc/lazysite/sites.d/example.test';
    my $web   = 'hestia/data/users/siteuser/web.conf';
    my $conf  = 'etc/lazysite/pools/example.test.conf';
    my $unit  = 'lazysite@example.test.service';
    my $base  = "docroot=/d\ncgibin=/c\nowner=siteuser\nchannel=edge\npolicy=manual\n";
    my %o     = ( fn => 'pool_off' );
    my $tpl   = sub { $_[0]{perl}{files}{$web} =~ /DOMAIN='example\.test' .* TPL='([^']*)'/ ? $1 : '?' };
    my $note  = "    pool: switched off: lazysite-app restored (opt-out kept in the registry; --pool on clears it)\n";
    my $pooled = sub { my $s = shift; return ( fixture => { tpl => 'lazysite-fcgi', registry => $base . "pool=on\n", pool_conf => "DOCROOT=/d\n" },
        setup => sub { $_[0]->set_active($unit); $_[0]->flag('x'); $s->( $_[0] ) if $s } ) };

    my $r = $fx->parity( 'a site on the pool', %o, $pooled->() );
    is( $r->{perl}{rc}, 0, 'off' );
    like( $r->{perl}{files}{$reg}, qr/\n\Q${base}\Epool=off\n\z/, 'pool=off is recorded, replacing on' ) or diag $r->{perl}{files}{$reg};
    is( $tpl->($r), 'lazysite-app', 'lazysite-app is back' );
    is( $r->{perl}{calls}, "v-change-web-domain-tpl siteuser example.test lazysite-app yes\nsystemctl is-active --quiet $unit\nsystemctl disable --now $unit\n", 'then the pool is stopped and disabled' );
    ok( !exists $r->{perl}{files}{$conf}, 'its conf is removed' );
    is( $r->{perl}{out}, $note, 'and the note says so' );
    like( $r->{perl}{files}{findings}, qr/\nexample\.test\tNOTE: pool switched off: lazysite-app restored/, 'and the NOTE' );

    $r = $fx->parity( 'the socket file is removed too', %o, $pooled->( sub { spit( $_[0]->path('run/example.test.sock'), "x\n" ) } ) );
    ok( !exists $r->{perl}{files}{'run/example.test.sock'}, 'gone' );

    $r = $fx->parity( 'a site on lazysite-app with the pool enabled but not running', %o, fixture => { registry => $base, pool_conf => "x=1\n" },
        setup => sub { spit( $_[0]->path("state/enabled/$unit"), '' ) } );
    like( $r->{perl}{calls}, qr/is-active.*\nsystemctl is-enabled --quiet \Q$unit\E\nsystemctl disable --now/, 'is-active is false, is-enabled is true: stopped' );
    is( $r->{perl}{out}, $note, 'the note' );
    unlike( $r->{perl}{calls}, qr/v-change-web-domain-tpl/, 'the template is not touched' );

    $r = $fx->parity( 'a site on lazysite-app, no pool at all', %o, fixture => { registry => $base, pool_conf => "x=1\n" } );
    is( $r->{perl}{rc}, 0, 'off' );
    is( $r->{perl}{out}, '', 'silent: nothing was on' );
    ok( !exists $r->{perl}{files}{$conf}, 'a conf left behind is still removed' );
    like( $r->{perl}{files}{$reg}, qr/\npool=off\n\z/, 'and the opt-out is recorded' );
    unlike( $r->{perl}{calls}, qr/disable/, 'with no stop' );

    $r = $fx->parity( 'Hestia refuses to put lazysite-app back', %o, $pooled->( sub { $_[0]->flag('refuse-tpl') } ) );
    is( $r->{perl}{rc}, 1, 'fails' );
    like( $r->{perl}{out}, qr{\AWARN: pool: example\.test: could not put lazysite-app back; the pool is left running \(run: \S+/v-change-web-domain-tpl siteuser example\.test lazysite-app yes\)\n\z}, 'the one line' );
    like( $r->{perl}{files}{$reg}, qr/\npool=off\n\z/, 'the opt-out is recorded already' );
    ok( exists $r->{perl}{files}{$conf}, 'the conf and the running pool stay' );
    is( $tpl->($r), 'lazysite-fcgi', 'and the template' );

    $r = $fx->parity( 'a site with no registry entry', %o, fixture => { registry => '' } );
    like( $r->{perl}{files}{$reg}, qr/\npool=off\n\z/, 'one is made to hold the opt-out' );
};

subtest 'pool_sync: what a deploy does about the pool, by the template, the registry and --pool' => sub {
    my $reg   = 'etc/lazysite/sites.d/example.test';
    my $web   = 'hestia/data/users/siteuser/web.conf';
    my $unit  = 'lazysite@example.test.service';
    my $base  = "docroot=/d\ncgibin=/c\nowner=siteuser\nchannel=edge\npolicy=manual\n";
    my %o     = ( fn => 'pool_sync', outvars => [qw(POOL_HANDLED POOL_WHY)], standin => 'ok', file_diffs => $HDR );
    my $tpl   = sub { $_[0]{perl}{files}{$web} =~ /DOMAIN='example\.test' .* TPL='([^']*)'/ ? $1 : '?' };
    my %host  = ( hestia_tpl => 'all' );
    my $L     = qr/(?:    pool: limits (?:not set|set) [^\n]*\n){2}/;    # ruling 365: the defaults, said first

    my $r = $fx->parity( 'a lazysite-app site is put on the pool by default', %o, fixture => { %host, registry => $base } );
    is( $r->{perl}{rc}, 0, 'on' );
    is( $tpl->($r), 'lazysite-fcgi', 'the site is on lazysite-fcgi' );
    like( $r->{perl}{out}, qr/\A==> FastCGI pool \(on\)\n$L    pool: switched on: lazysite-fcgi, socket /, 'the announcement, the defaults, then the switch' );
    is( $r->{perl}{vars}{POOL_HANDLED}, '1', 'handled' );
    like( $r->{perl}{files}{$reg}, qr/\npool=on\n\z/, 'and recorded' );

    $r = $fx->parity( 'registry pool=off: the opt-out holds on every upgrade', %o, fixture => { %host, registry => $base . "pool=off\n", pool_conf => "x=1\n" } );
    is( $tpl->($r), 'lazysite-app', 'the site stays on lazysite-app' );
    like( $r->{perl}{out}, qr/\A==> FastCGI pool \(off\)\n/, 'the announcement says off' );
    unlike( $r->{perl}{calls}, qr/systemctl (?:enable|restart|disable)|v-change-web-domain-tpl/, 'and nothing on the host changes' );

    $r = $fx->parity( '--pool on clears the opt-out', %o, fixture => { %host, registry => $base . "pool=off\n" }, vars => { POOL_REQ => 'on' } );
    is( $tpl->($r), 'lazysite-fcgi', 'the site is on the pool' );
    like( $r->{perl}{files}{$reg}, qr/\npool=on\n\z/, 'pool=on replaces pool=off' );
    unlike( $r->{perl}{files}{$reg}, qr/pool=off/, 'once' );

    $r = $fx->parity( '--pool off on a pooled site', %o, fixture => { %host, tpl => 'lazysite-fcgi', registry => $base . "pool=on\n", pool_conf => "x=1\n" },
        vars => { POOL_REQ => 'off' }, setup => sub { $_[0]->set_active($unit) } );
    is( $tpl->($r), 'lazysite-app', 'lazysite-app is back' );
    like( $r->{perl}{files}{$reg}, qr/\npool=off\n\z/, 'the opt-out is recorded' );
    like( $r->{perl}{out}, qr/\A==> FastCGI pool \(off\)\n    pool: switched off/, 'announced' );

    $r = $fx->parity( 'a pooled site (lazysite-fcgi with pool= in the registry) is kept on and restarted', %o,
        fixture => { %host, tpl => 'lazysite-fcgi', registry => $base . "pool=on\n" }, setup => sub { $_[0]->set_active($unit) } );
    is( $r->{perl}{vars}{POOL_HANDLED}, '1', 'handled' );
    like( $r->{perl}{out}, qr/\A==> FastCGI pool \(on\)\n$L    FastCGI pool restarted on the new release\n\z/, 'restarted' );

    $r = $fx->parity( 'a pool that cannot be prepared is the pool_on failure, returned', %o, fixture => { %host, registry => $base }, setup => sub { $_[0]->flag('no-fcgi') } );
    is( $r->{perl}{rc}, 1, 'fails' );
    is( $r->{perl}{vars}{POOL_HANDLED}, '1', 'though handled' );
    like( $r->{perl}{out}, qr/\A==> FastCGI pool \(on\)\nFAIL: pool: example\.test: the perl FCGI module is not installed/, 'with the WARN' );

    for my $other (qw(lazysite-cgi default lazysite)) {
        $r = $fx->parity( "a site on $other is left alone", %o, fixture => { %host, tpl => $other, registry => $base } );
        is( $r->{perl}{rc}, 0, "$other: success" );
        is( $tpl->($r), $other, "$other: the template is not changed" );
        is( $r->{perl}{calls}, '', "$other: no host command runs" );
        is( $r->{perl}{out}, '', "$other: and nothing is said" );
        is( $r->{perl}{vars}{POOL_HANDLED}, '0', "$other: not handled" );
    }

    $r = $fx->parity( 'lazysite-fcgi with no pool= is the deb flow\'s hand-built pool: not this deploy\'s', %o, fixture => { %host, tpl => 'lazysite-fcgi', registry => $base } );
    is( $tpl->($r), 'lazysite-fcgi', 'left as it is' );
    is( $r->{perl}{calls}, '', 'nothing runs' );

    $r = $fx->parity( '--pool on on another template says it is ignored', %o, fixture => { %host, tpl => 'lazysite-cgi', registry => $base }, vars => { POOL_REQ => 'on' } );
    is( $r->{perl}{out}, "==> --pool on ignored: example.test is not on the lazysite-app template, and the pool is only managed there\n", 'the one line' );
    is( $tpl->($r), 'lazysite-cgi', 'and changes nothing' );

    $r = $fx->parity( 'a site with no web.conf line is not on any template', %o, fixture => { %host, registry => $base }, vars => { POOL_REQ => 'off' }, setup => sub { unlink $_[0]->path($web) } );
    like( $r->{perl}{out}, qr/--pool off ignored/, 'ignored' );
};

subtest 'write_install_origin: the marker that records which flow installed the host' => sub {
    my $mark = 'var/lib/lazysite/install-origin';
    # The tool's sub returns whether it wrote the marker; the script's function always succeeds.
    my %o    = ( shell => 'write_install_origin', perl => 'main::write_install_origin(); 1' );
    my $ver  = DeployParity::slurp( $fx->repo . '/VERSION' );
    $ver =~ s/\s+\z//;
    my $line = "==> install origin: " . $fx->path($mark) . " (deb)\n";

    # THE DEB DIFFERS in the value, and says that it wrote it (the script is silent): the
    # marker holds the flow that wrote it, tarball or deb, so a later deb sees a tarball host.
    my %diff = ( diffs => { out => [ [ qr/\A\z/, $line, 'the tool says it wrote the marker; the script is silent' ] ] },
                 file_diffs => { $mark => [ [ qr/^origin=tarball$/m, 'origin=deb', 'the marker names the flow that wrote it' ] ] } );

    my $r = $fx->parity( 'no marker: written', %o, %diff );
    is( $r->{perl}{rc}, 0, 'success' );
    is( $r->{perl}{files}{$mark}, "file 0644\norigin=deb\nversion=$ver\n", 'origin and the release\'s version, mode 0644' );
    is( $r->{shell}{files}{$mark}, "file 0644\norigin=tarball\nversion=$ver\n", 'the script writes origin=tarball' );
    is( $r->{perl}{out}, $line, 'the tool says so' );

    $r = $fx->parity( 'a marker from either flow is never overwritten', %o, setup => sub { spit( $_[0]->path($mark), "origin=tarball\nversion=0.17.11\n" ) } );
    is( $r->{perl}{files}{$mark}, "file 0644\norigin=tarball\nversion=0.17.11\n", 'untouched' );
    is( $r->{perl}{out}, '', 'and silent' );

    $r = $fx->parity( 'the directory is made', %o, %diff, setup => sub { rmdir $_[0]->path('var/lib/lazysite') or die; } );
    like( $r->{perl}{files}{$mark}, qr/\Afile 0644\norigin=deb\n/, 'the marker is written' );

    # A failure to write it never fails a deploy. The script says nothing; the tool says why.
    my $said = "lazysite-hestia-domain: could not write " . $fx->path($mark) . ": Permission denied\n";
    $r = $fx->parity( 'a directory that cannot be written: no failure',
        %o,
        setup => sub { chmod 0555, $_[0]->path('var/lib/lazysite') },
        diffs => { err => [ [ qr/\A\S+lazysite-hestia-deploy\.sh: line \d+: \Q@{[ $fx->path("$mark.tmp.PID") ]}\E: Permission denied\n\z/, $said,
            'the script\'s own redirection error names the temporary file (bash prints it before the 2>/dev/null applies); the tool names the marker' ] ] } );
    is( $r->{perl}{rc}, 0, 'success' );
    ok( !exists $r->{perl}{files}{$mark}, 'no marker' );
    is( $r->{perl}{err}, $said, 'the tool names the file it could not write' );
    like( $r->{shell}{err}, qr/Permission denied/, 'the script, through bash, says so too' );

    $r = $fx->parity( 'a directory that cannot be made: no failure',
        %o,
        setup => sub { rmdir $_[0]->path('var/lib/lazysite') or die; chmod 0555, $_[0]->path('var/lib') },
        diffs => { err => [ [ qr/\A\z/, '', 'the script is silent' ] ] } );
    is( $r->{perl}{rc}, 0, 'success' );
    ok( !exists $r->{perl}{files}{$mark}, 'no marker' );
};

done_testing();

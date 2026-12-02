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
    is( $r->{perl}{out}, join( '', map {"    installed: $hdir/lazysite-fcgi.$_\n"} qw(tpl stpl sh) ), 'and the template files go in, one line each' );
    is( $r->{perl}{calls}, "perl -MFCGI -e1\n", 'the FCGI module was asked for, and Apache needed no a2enmod' );
    is( $r->{perl}{vars}{POOL_UNIT_CHANGED}, '0', 'no unit changed' );

    $r = $fx->parity( 'a conf that is already there keeps what an operator tuned', %o, fixture => { pool_conf => "DOCROOT=/d\nUSER=siteuser\nFRONT_DOOR=1\nWORKERS=5\n", hestia_tpl => 'all' } );
    is( $r->{perl}{files}{$conf}, "file 0644\nDOCROOT=/d\nUSER=siteuser\nFRONT_DOOR=1\nWORKERS=5\n", 'untouched' ) or diag $r->{perl}{files}{$conf};
    is( $r->{perl}{out}, '', 'silent' );

    $r = $fx->parity( 'an old conf gets both migrations, the user first', %o, fixture => { pool_conf => "USER=www-data\nWORKERS=3\n", hestia_tpl => 'all' } );
    like( $r->{perl}{files}{$conf}, qr/\nUSER=siteuser\nWORKERS=3\nFRONT_DOOR=1\n\z/, 'the user moves, the front door is added' );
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
        file_diffs => { %$hdr, $unit => [ [ qr/\A.*\z/s, "file 0644\n[Unit]\n# older\n", 'the script installs the unit from the release; the deb package owns it' ] ] },
        vars_differ => { POOL_UNIT_CHANGED => [ '1', '0', 'the script replaced the unit, so systemd must be told; the tool never changes it' ] } );
    is( $r->{perl}{vars}{POOL_UNIT_CHANGED}, '0', 'the tool says no unit changed' );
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
    is( $r->{perl}{out}, "WARN: pool: example.test: the pool did not answer on /run/x.sock; the site stays on lazysite-app (plain CGI). Fix that and run this deploy again.\n", 'one WARN line, with the reason' );

    $r = $fx->parity( 'a site on lazysite-app', %o, vars => { POOL_WHY => 'x' }, fixture => { registry => $base . "pool=off\n" } );
    is( $r->{perl}{calls}, "systemctl disable --now $unit\n", 'the template is not asked for again' );
    is( $r->{perl}{files}{$reg}, "file 0644\n$base", 'the key is cleared (an opt-out too: the script does)' );

    $r = $fx->parity( 'no reason given', %o, fixture => { tpl => 'lazysite-cgi' } );
    like( $r->{perl}{out}, qr/\AWARN: pool: example\.test: the pool could not be started; the site stays on lazysite-app/, 'a default reason' );
    unlike( $r->{perl}{calls}, qr/v-change-web-domain-tpl/, 'a site on another template is not changed' );

    $r = $fx->parity( 'Hestia refuses to put lazysite-app back', %o, fixture => { tpl => 'lazysite-fcgi' }, vars => { POOL_WHY => 'x' }, setup => sub { $_[0]->flag('refuse-tpl') } );
    like( $r->{perl}{out}, qr{\A  \(could not put lazysite-app back - run: \S+/v-change-web-domain-tpl siteuser example\.test lazysite-app yes\)\nWARN: pool: }, 'the command is named, and the WARN follows' );
    like( $r->{perl}{files}{$web}, qr/DOMAIN='example\.test' .* TPL='lazysite-fcgi'/, 'the template is as it was' );

    $r = $fx->parity( 'no entry in the registry and no web.conf line', %o, fixture => { registry => '' }, vars => { POOL_WHY => 'x' }, setup => sub { unlink $_[0]->path($web) } );
    ok( !exists $r->{perl}{files}{$reg}, 'no entry is made for the key it clears' );
    is( $r->{perl}{calls}, "systemctl disable --now $unit\n", 'only the stop' );

    $r = $fx->parity( 'systemctl failing to disable is no matter', %o, vars => { POOL_WHY => 'x' }, setup => sub { $_[0]->flag('systemctl-fail-disable') } );
    is( $r->{perl}{rc}, 1, 'still the one line and the failure' );
};

done_testing();

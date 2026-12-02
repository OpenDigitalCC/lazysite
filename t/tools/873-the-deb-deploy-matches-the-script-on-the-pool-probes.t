#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE DEB'S DEPLOY DOES WHAT THE SCRIPT DOES, THE POOL'S
# PROBES.
#
# How the deploy asks whether a pool serves (pool_answers, pool_wait_serving), whether Apache
# can proxy to it (pool_apache_ready) and whether Apache sends pages to it (pool_routes, and
# the vhost checks before it) run here as the shell function and the Perl sub of the same
# name against one fixture (t/lib/DeployParity.pm), for each branch the function has. The pool
# is a stand-in FastCGI server on the fixture's socket, in the mode the test names.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp says captured);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new;

subtest 'pool_answers: a real request over the socket, and what came back when it fails' => sub {
    my $sock = $fx->standin_path;
    my %o    = ( fn => 'pool_answers', args => [$sock], outvars => ['PROBE_WHY'] );

    for my $m ( [ ok => 'a Status: 200 answer' ], [ ctype => 'a Content-type: answer' ] ) {
        my $r = $fx->parity( "pool_answers: $m->[1] ending in END_REQUEST", %o, standin => $m->[0] );
        is( $r->{perl}{rc}, 0, 'passes' );
        is( $r->{perl}{vars}{PROBE_WHY}, '', 'with no reason' );
        is( $r->{perl}{out} . $r->{perl}{err}, '', 'and silently' );
    }

    my @bad = (
        [ s503      => 'a 5xx',                       qr/\Aanswered Status: 503 Service Unavailable\z/ ],
        [ nonheader => 'an answer that is no header', qr/\Aanswered hello\?\?\z/ ],
        [ garbage   => 'something that is not FastCGI', qr/\Aanswered HTTP\/1\.1 400 Bad Request\?\?\?\?\z/ ],
        [ noend     => 'an answer with no END_REQUEST', qr/\Ano END_REQUEST\z/ ],
        [ empty     => 'a socket that closes at once',  qr/\Aanswered nothing\z/ ],
    );
    for my $b (@bad) {
        my ( $mode, $label, $re ) = @$b;
        my $r = $fx->parity( "pool_answers: $label", %o, standin => $mode );
        is( $r->{perl}{rc}, 1, 'fails' );
        like( $r->{perl}{vars}{PROBE_WHY}, $re, 'and says what came back' );
    }

    my $r = $fx->parity( 'pool_answers: nothing behind the socket path', %o );
    is( $r->{perl}{rc}, 1, 'fails' );
    like( $r->{perl}{vars}{PROBE_WHY}, qr/\Acannot connect: No such file or directory\z/, 'it could not connect' );

    $r = $fx->parity( 'pool_answers: a stale file, not a socket', %o, setup => sub { spit( $sock, "stale\n" ) } );
    is( $r->{perl}{rc}, 1, 'fails' );
    like( $r->{perl}{vars}{PROBE_WHY}, qr/\Acannot connect: /, 'it could not connect' );

    $r = $fx->parity( 'pool_answers: a socket that never answers', %o, standin => 'hang' );
    is( $r->{perl}{rc}, 1, 'fails' );
    is( $r->{perl}{vars}{PROBE_WHY}, 'no answer within 3 seconds', 'after three seconds' );
};

subtest 'pool_wait_serving: the unit is active and its socket answers, or the time is up' => sub {
    my $sock   = $fx->standin_path;
    my $unit   = 'lazysite@example.test.service';
    my $active = sub { $_[0]->set_active($unit) };
    my %o      = ( fn => 'pool_wait_serving', args => [$sock], outvars => ['PROBE_WHY'] );

    my $r = $fx->parity( 'active and answering', %o, setup => $active, standin => 'ok' );
    is( $r->{perl}{rc}, 0, 'serving' );
    is( $r->{perl}{calls}, "systemctl is-active --quiet $unit\n", 'having asked systemd, once' );

    $r = $fx->parity( 'active and answering, the wait left at its default', %o, setup => $active, standin => 'ok', unset_env => ['LAZYSITE_POOL_WAIT'] );
    is( $r->{perl}{rc}, 0, 'serving at once, with no wait' );

    $r = $fx->parity( 'active, not answering, no time to wait', %o, setup => $active, standin => 's503' );
    is( $r->{perl}{rc}, 1, 'not serving' );
    is( $r->{perl}{vars}{PROBE_WHY}, 'answered Status: 503 Service Unavailable', 'with the probe\'s reason' );
    is( $r->{perl}{calls}, "systemctl is-active --quiet $unit\n", 'tried once (LAZYSITE_POOL_WAIT=0)' );

    $r = $fx->parity( 'not active, the socket would answer', %o, standin => 'ok' );
    is( $r->{perl}{rc}, 1, 'not serving: the unit has to be active first' );
    is( $r->{perl}{vars}{PROBE_WHY}, '', 'and the probe was not made' );

    $r = $fx->parity( 'not active, nothing behind the socket', %o );
    is( $r->{perl}{rc}, 1, 'not serving' );

    $r = $fx->parity( 'active, not answering, a second to wait: tried again before giving up', %o, setup => $active, standin => 'garbage',
        env => { LAZYSITE_POOL_WAIT => 1 }, repeats_collapsed => 1 );
    is( $r->{perl}{rc}, 1, 'not serving' );
    like( $r->{perl}{vars}{PROBE_WHY}, qr/\Aanswered HTTP/, 'with the reason' );
    cmp_ok( scalar( () = $r->{perl}{calls} =~ /is-active/g ), '>=', 1, 'asked systemd' );
};

subtest 'pool_tpl_rev: the revision a template file carries' => sub {
    my $f    = $fx->path('tpl-under-test');
    my $with = sub { my $text = shift; return ( setup => sub { spit( $f, $text ) } ) };
    my %cases = (
        'a revision'                       => [ "# comment\n# lazysite-template-rev: 2026-11-03\nbody\n", '2026-11-03' ],
        'two lines: the first'             => [ "# lazysite-template-rev: 2026-11-03\n# lazysite-template-rev: 2026-12-01\n", '2026-11-03' ],
        'an indented comment'              => [ "   #   lazysite-template-rev:   r7   trailing words\n", 'r7' ],
        'an empty token'                   => [ "# lazysite-template-rev:\n# lazysite-template-rev: later\n", '' ],
        'a line that only mentions it'     => [ "see lazysite-template-rev: x\n", '' ],
        'no marker'                        => [ "<VirtualHost>\n", '' ],
        'a marker on the last line, unterminated' => [ "x\n# lazysite-template-rev: last", 'last' ],
    );
    for my $name ( sort keys %cases ) {
        my ( $text, $want ) = @{ $cases{$name} };
        my $r = $fx->parity( "pool_tpl_rev: $name", captured( 'pool_tpl_rev', $f ), $with->($text) );
        is( $r->{perl}{out}, "$want\n", "the revision is '$want'" );
    }
    my $r = $fx->parity( 'pool_tpl_rev: no file', captured( 'pool_tpl_rev', $f ) );
    is( $r->{perl}{out}, "\n", 'nothing' );
    is( $r->{perl}{rc}, 0, 'and success' );
};

# A release of its own, to vary what the release holds (the script reads $STAGE/installers/hestia,
# the tool $TPL_SRC_DIR; both are this directory).
sub fake_release {
    my ( $fx, %files ) = @_;
    my $d = $fx->path('rel/installers/hestia');
    for my $f ( keys %files ) { spit( "$d/$f", $files{$f} ) }
    return $d;
}

subtest 'pool_install_templates: lazysite-fcgi into Hestia when it is missing or older, a backup kept' => sub {
    my $dir  = 'hestia/data/templates/web/apache2/php-fpm';
    my $hdir = $fx->path($dir);
    my $rel  = $fx->repo . '/installers/hestia';
    my %o    = ( fn => 'pool_install_templates', outvars => ['POOL_WHY'] );
    my $rev  = sub { slurp("$rel/$_[0]") =~ /^# lazysite-template-rev: (\S+)/m ? $1 : '' };
    my $mode = sub { sprintf 'file %04o', $_[0] };

    my $r = $fx->parity( 'Hestia has none of it', %o );
    is( $r->{perl}{rc}, 0, 'installed' );
    is( $r->{perl}{out}, join( '', map {"    installed: $hdir/lazysite-fcgi.$_\n"} qw(tpl stpl sh) ), 'one line per file, in order' );
    is( $r->{perl}{files}{"$dir/lazysite-fcgi.tpl"},  $mode->(0644) . "\n" . slurp("$rel/lazysite-fcgi.tpl"),  'the .tpl, mode 0644' );
    is( $r->{perl}{files}{"$dir/lazysite-fcgi.stpl"}, $mode->(0644) . "\n" . slurp("$rel/lazysite-fcgi.stpl"), 'the .stpl, mode 0644' );
    is( $r->{perl}{files}{"$dir/lazysite-fcgi.sh"},   $mode->(0755) . "\n" . slurp("$rel/lazysite-fcgi.sh"),   'the hook, mode 0755' );
    is( scalar( grep {/\.bak-/} keys %{ $r->{perl}{files} } ), 0, 'no backup (there was nothing to keep)' );

    $r = $fx->parity( 'Hestia holds the release\'s copies', %o, fixture => { hestia_tpl => 'all' } );
    is( $r->{perl}{rc}, 0, 'success' );
    is( $r->{perl}{out}, '', 'nothing is installed' );

    my $old = sub { my $body = shift; return ( fixture => { hestia_tpl => 'all' }, setup => sub { spit( $_[0]->path("$dir/lazysite-fcgi.stpl"), $body ) } ) };
    $r = $fx->parity( 'Hestia holds an older revision', %o, $old->("# lazysite-template-rev: 2026-01-01\nold body\n") );
    is( $r->{perl}{out}, "    installed: $hdir/lazysite-fcgi.stpl\n", 'that file alone is installed' );
    is( $r->{perl}{files}{"$dir/lazysite-fcgi.stpl"}, $mode->(0644) . "\n" . slurp("$rel/lazysite-fcgi.stpl"), 'with the release\'s content' );
    my ($bak) = grep {/lazysite-fcgi\.stpl\.bak-\d{14}\z/} keys %{ $r->{perl}{files} };
    ok( $bak, 'and the old copy kept as NAME.EXT.bak-STAMP' ) and like( $r->{perl}{files}{$bak}, qr/\n# lazysite-template-rev: 2026-01-01\nold body\n\z/, 'with its own content' );

    $r = $fx->parity( 'Hestia holds a newer revision that differs', %o, $old->("# lazysite-template-rev: 2099-01-01\nnewer body\n") );
    is( $r->{perl}{out}, '', 'it is kept: nothing installed' );
    is( scalar( grep {/\.bak-/} keys %{ $r->{perl}{files} } ), 0, 'and no backup' );

    $r = $fx->parity( 'Hestia holds the same revision with other text', %o, $old->( "# lazysite-template-rev: " . $rev->('lazysite-fcgi.stpl') . "\nedited\n" ) );
    is( $r->{perl}{out}, '', 'a revision that is not older is kept' );

    $r = $fx->parity( 'Hestia holds a copy with no revision', %o, $old->("edited, no marker\n") );
    is( $r->{perl}{out}, "    installed: $hdir/lazysite-fcgi.stpl\n", 'no revision counts as older: replaced' );
    ok( scalar( grep {/\.stpl\.bak-/} keys %{ $r->{perl}{files} } ), 'with a backup' );

    $r = $fx->parity( 'the release\'s copy has no revision', %o,
        fixture => { hestia_tpl => 'all' },
        vars    => { STAGE => $fx->path('rel') },
        env     => { LAZYSITE_TEMPLATE_SRC => $fx->path('rel/installers/hestia') },
        setup   => sub {
            my $d = fake_release( $_[0], map { ( "lazysite-fcgi.$_" => "no marker in $_\n" ) } qw(tpl stpl sh) );
            spit( $_[0]->path("$dir/lazysite-fcgi.tpl"), "# lazysite-template-rev: 2099-01-01\nnewer\n" );
        } );
    like( $r->{perl}{out}, qr/installed: \S+lazysite-fcgi\.tpl\n/, 'a release copy with no revision replaces whatever differs' );

    $r = $fx->parity( 'the release lacks the hook', %o, vars => { STAGE => $fx->path('rel') }, env => { LAZYSITE_TEMPLATE_SRC => $fx->path('rel/installers/hestia') },
        setup => sub { fake_release( $_[0], 'lazysite-fcgi.tpl' => "x\n", 'lazysite-fcgi.stpl' => "x\n" ) } );
    is( $r->{perl}{rc}, 1, 'fails' );
    is( $r->{perl}{vars}{POOL_WHY}, 'the release has no ' . $fx->path('rel/installers/hestia/lazysite-fcgi.sh'), 'naming the file' );
    like( $r->{perl}{out}, qr/lazysite-fcgi\.tpl\n.*lazysite-fcgi\.stpl\n\z/s, 'after the two it could install' );

    $r = $fx->parity( 'Hestia has no template directory for it', %o, setup => sub { rmdir $_[0]->path($dir) or die } );
    is( $r->{perl}{rc}, 1, 'fails' );
    is( $r->{perl}{vars}{POOL_WHY}, "Hestia has no $hdir to put the lazysite-fcgi template in", 'naming it' );

    $r = $fx->parity( 'the directory cannot be written', %o, setup => sub { chmod 0555, $_[0]->path($dir) } );
    is( $r->{perl}{rc}, 1, 'fails' );
    is( $r->{perl}{vars}{POOL_WHY}, "could not write $hdir/lazysite-fcgi.tpl", 'at the first file' );

    $r = $fx->parity( 'the old copy cannot be backed up', %o, fixture => { hestia_tpl => 'all' },
        setup => sub { spit( $_[0]->path("$dir/lazysite-fcgi.tpl"), "# lazysite-template-rev: 2026-01-01\nold\n" ); chmod 0555, $_[0]->path($dir) } );
    is( $r->{perl}{rc}, 1, 'fails' );
    is( $r->{perl}{vars}{POOL_WHY}, "could not back up $hdir/lazysite-fcgi.tpl", 'before it replaces anything' );
};

subtest 'pool_apache_ready: mod_proxy and mod_proxy_fcgi are enabled before the template is applied' => sub {
    my %o = ( fn => 'pool_apache_ready', outvars => ['POOL_WHY'] );

    my $r = $fx->parity( 'both modules enabled', %o );
    is( $r->{perl}{rc}, 0, 'ready' );
    is( $r->{perl}{calls}, '', 'a2enmod is not run' );

    $r = $fx->parity( 'neither enabled, a2enmod enables them', %o, fixture => { apache => 0 } );
    is( $r->{perl}{rc}, 0, 'ready' );
    is( $r->{perl}{calls}, "a2enmod -q proxy\na2enmod -q proxy_fcgi\n", 'by a2enmod, one at a time, in order' );

    $r = $fx->parity( 'only proxy_fcgi missing', %o, setup => sub { unlink $_[0]->path('apache/mods-enabled/proxy_fcgi.load') or die } );
    is( $r->{perl}{calls}, "a2enmod -q proxy_fcgi\n", 'only that one is enabled' );

    $r = $fx->parity( 'a2enmod cannot enable proxy', %o, fixture => { apache => 0 }, setup => sub { $_[0]->flag('a2enmod-fails') } );
    is( $r->{perl}{rc}, 1, 'not ready' );
    is( $r->{perl}{vars}{POOL_WHY}, 'Apache module proxy is not enabled and a2enmod could not enable it (run: a2enmod proxy proxy_fcgi)', 'proxy is named, and the command' );
    is( $r->{perl}{calls}, "a2enmod -q proxy\n", 'and the second is not tried' );

    $r = $fx->parity( 'a2enmod cannot enable proxy_fcgi', %o, setup => sub { unlink $_[0]->path('apache/mods-enabled/proxy_fcgi.load') or die; $_[0]->flag('a2enmod-fails') } );
    like( $r->{perl}{vars}{POOL_WHY}, qr/^Apache module proxy_fcgi is not enabled /, 'proxy_fcgi is named' );

    $r = $fx->parity( 'the default Apache directory when the knob is not set', %o, unset_env => ['LAZYSITE_APACHE_DIR'] );
    is( $r->{perl}{rc}, $r->{shell}{rc}, 'the same status on this host, whatever its Apache holds' );
    $r = $fx->parity( 'and when the knob is empty', %o, env => { LAZYSITE_APACHE_DIR => '' } );
    is( $r->{perl}{rc}, $r->{shell}{rc}, 'the same status' );
};

subtest 'pool_vhost_dir: where Hestia keeps the vhosts it rendered for the domain' => sub {
    my $r = $fx->parity( 'from LAZYSITE_VHOST_DIR', says('pool_vhost_dir') );
    is( $r->{perl}{out}, $fx->path('home/siteuser/conf/web/example.test') . "\n", 'that directory' );

    $r = $fx->parity( 'the default, with neither knob set', says('pool_vhost_dir'), unset_env => [qw(LAZYSITE_VHOST_DIR LAZYSITE_HESTIA_HOME)] );
    is( $r->{perl}{out}, "/home/siteuser/conf/web/example.test\n", '/home/USER/conf/web/DOMAIN' );

    $r = $fx->parity( 'an empty knob is not set', says('pool_vhost_dir'), env => { LAZYSITE_VHOST_DIR => '', LAZYSITE_HESTIA_HOME => '' } );
    is( $r->{perl}{out}, "/home/siteuser/conf/web/example.test\n", 'the default' );

    # The one difference: the tool places the default under the home base it is told of
    # (LAZYSITE_HESTIA_HOME, which `add` uses), where the script has no such knob.
    my $home = $fx->path('home');
    $r = $fx->parity( 'the default under a moved home base', says('pool_vhost_dir'), unset_env => ['LAZYSITE_VHOST_DIR'],
        diffs => { out => [ [ qr{^/home/}, "$home/", 'the script has no home-base knob; the tool follows LAZYSITE_HESTIA_HOME' ] ] } );
    is( $r->{perl}{out}, "$home/siteuser/conf/web/example.test\n", 'the tool follows it' );
    is( $r->{shell}{out}, "/home/siteuser/conf/web/example.test\n", 'the script does not' );
};

subtest 'lzs_vhost_rev, lzs_vhost_verdict: is the rendered vhost made from the release\'s templates' => sub {
    my $vd   = $fx->path('vh');
    my $lib  = '. "$STAGE/installers/hestia/lazysite-hestia-vhost.sh"';
    my $rev  = sub { return "# lazysite-template-rev: $_[0]\n<VirtualHost 192.0.2.1:8443>\n" };
    my $with = sub { my %f = @_; return ( setup => sub { spit( $_[0]->path("vh/$_"), $f{$_} ) for keys %f } ) };
    my $ask  = sub {
        my ( $label, $dir, $web, $proxy, %extra ) = @_;
        return $fx->parity( $label, shell => "lzs_vhost_verdict '$dir' '$web' '$proxy'", perl => "print main::lzs_vhost_verdict('$dir', '$web', '$proxy'), qq(\\n); 1",
            pre_shell => $lib, %extra );
    };

    my $r = $ask->( 'an Apache file of the web revision', $vd, 'W1', 'P1', $with->( 'apache2.ssl.conf' => $rev->('W1') ) );
    is( $r->{perl}{out}, "current\n", 'current' );
    $r = $ask->( 'an Apache file of another revision', $vd, 'W1', 'P1', $with->( 'apache2.ssl.conf' => $rev->('W0') ) );
    is( $r->{perl}{out}, "rebuild\n", 'rebuild' );
    $r = $ask->( 'an Apache file with no marker (rendered before it)', $vd, 'W1', 'P1', $with->( 'apache2.conf' => "<VirtualHost 1.2.3.4:80>\n" ) );
    is( $r->{perl}{out}, "rebuild\n", 'rebuild' );
    $r = $ask->( 'no rendered file', $vd, 'W1', 'P1' );
    is( $r->{perl}{out}, "-\n", 'the dash' );
    $r = $ask->( 'both Apache files, one stale', $vd, 'W1', 'P1', $with->( 'apache2.ssl.conf' => $rev->('W1'), 'apache2.conf' => $rev->('W0') ) );
    is( $r->{perl}{out}, "rebuild\n", 'one stale file is enough' );

    $r = $ask->( 'Apache and nginx files, each of its own revision', $vd, 'W1', 'P1', $with->( 'apache2.ssl.conf' => $rev->('W1'), 'nginx.ssl.conf' => $rev->('P1'), 'nginx.conf' => $rev->('P1') ) );
    is( $r->{perl}{out}, "current\n", 'current' );
    $r = $ask->( 'an nginx file of another revision', $vd, 'W1', 'P1', $with->( 'apache2.ssl.conf' => $rev->('W1'), 'nginx.conf' => $rev->('P0') ) );
    is( $r->{perl}{out}, "rebuild\n", 'rebuild' );
    $r = $ask->( 'an nginx file with no marker is not lazysite\'s', $vd, 'W1', 'P1', $with->( 'apache2.ssl.conf' => $rev->('W1'), 'nginx.conf' => "server {}\n" ) );
    is( $r->{perl}{out}, "current\n", 'skipped' );
    $r = $ask->( 'only an nginx file with no marker', $vd, 'W1', 'P1', $with->( 'nginx.conf' => "server {}\n" ) );
    is( $r->{perl}{out}, "-\n", 'nothing seen' );

    $r = $ask->( 'no web revision to compare', $vd, '', 'P1', $with->( 'apache2.ssl.conf' => $rev->('W1') ) );
    is( $r->{perl}{out}, "rebuild\n", 'an empty wanted revision is never current' );
    $r = $ask->( 'no proxy revision to compare', $vd, 'W1', '', $with->( 'apache2.ssl.conf' => $rev->('W1'), 'nginx.conf' => $rev->('P1') ) );
    is( $r->{perl}{out}, "rebuild\n", 'likewise' );

    # The script judges "nginx" by `*/nginx*` on the whole path; ported as it is.
    my $odd = $fx->path('nginx-sites/one');
    $r = $fx->parity( 'a vhost directory whose path has a component beginning nginx', pre_shell => $lib,
        shell => "lzs_vhost_verdict '$odd' 'W1' 'P1'", perl => "print main::lzs_vhost_verdict('$odd', 'W1', 'P1'), qq(\\n); 1",
        setup => sub { spit( "$odd/apache2.conf", $rev->('W1') ) } );
    is( $r->{perl}{out}, "rebuild\n", 'its Apache file is judged against the proxy revision (the script\'s quirk, kept)' );

    $r = $fx->parity( 'lzs_vhost_rev', pre_shell => $lib, shell => "lzs_vhost_rev '$vd/a.conf'", perl => "print main::lzs_vhost_rev('$vd/a.conf'), qq(\\n); 1",
        setup => sub { spit( "$vd/a.conf", $rev->('X9') ) } );
    is( $r->{perl}{out}, "X9\n", 'the revision of a file' );
};

subtest 'pool_vhost_stale: is the rendered vhost older than the release\'s templates' => sub {
    my $rel  = $fx->repo . '/installers/hestia';
    my $web  = slurp("$rel/lazysite-fcgi.stpl")  =~ /^# lazysite-template-rev: (\S+)/m ? $1 : die 'no revision';
    my $prox = slurp("$rel/lazysite-proxy.stpl") =~ /^# lazysite-template-rev: (\S+)/m ? $1 : die 'no revision';
    my %o    = ( fn => 'pool_vhost_stale' );

    my $r = $fx->parity( 'a vhost rendered from the release\'s web template', %o, fixture => { vhost => 'current' } );
    is( $r->{perl}{rc}, 1, 'not stale (the shell\'s status is false)' );
    $r = $fx->parity( 'a vhost rendered from an older one', %o, fixture => { vhost => 'stale' } );
    is( $r->{perl}{rc}, 0, 'stale (true)' );
    $r = $fx->parity( 'no rendered vhost', %o, fixture => { vhost => 'none' } );
    is( $r->{perl}{rc}, 1, 'not judged stale' );
    $r = $fx->parity( 'a current Apache vhost and current nginx files', %o, fixture => { vhost => 'current', nginx => 'current' } );
    is( $r->{perl}{rc}, 1, 'not stale' );
    $r = $fx->parity( 'a current Apache vhost and old nginx files (SM1510)', %o, fixture => { vhost => 'current', nginx => 'stale' } );
    is( $r->{perl}{rc}, 0, 'stale: the rebuild is what brings the nginx files level' );
    $r = $fx->parity( 'the vhost directory moved with the knob', %o, fixture => { vhost => 'none' },
        setup => sub { spit( $_[0]->path('vh/apache2.ssl.conf'), "# lazysite-template-rev: older\n" ) }, env => { LAZYSITE_VHOST_DIR => $fx->path('vh') } );
    is( $r->{perl}{rc}, 0, 'it reads that directory' );

    $r = $fx->parity( 'the release\'s revisions come from its own templates', %o, fixture => { vhost => 'none' },
        vars  => { STAGE => $fx->path('rel') },
        env   => { LAZYSITE_TEMPLATE_SRC => $fx->path('rel/installers/hestia') },
        setup => sub {
            fake_release( $_[0], 'lazysite-fcgi.stpl' => "# lazysite-template-rev: R-WEB\n", 'lazysite-proxy.stpl' => "# lazysite-template-rev: R-PROXY\n",
                'lazysite-hestia-vhost.sh' => slurp("$rel/lazysite-hestia-vhost.sh") );    # the script sources its definition from its release
            spit( $_[0]->path('home/siteuser/conf/web/example.test/apache2.ssl.conf'), "# lazysite-template-rev: R-WEB\n" );
        } );
    is( $r->{perl}{rc}, 1, 'a vhost of the release\'s revision is not stale' );
    cmp_ok( length $web, '>', 0, 'the repository\'s own revisions exist' );
    cmp_ok( length $prox, '>', 0, 'both' );
};

subtest 'pool_rebuild_vhost: every file the updater checks is rendered again from the templates Hestia holds' => sub {
    my %o = ( fn => 'pool_rebuild_vhost', outvars => ['POOL_WHY'] );
    my $vh = 'home/siteuser/conf/web/example.test';

    my $r = $fx->parity( 'Hestia rebuilds', %o, fixture => { vhost => 'stale', nginx => 'stale', hestia_tpl => 'all' } );
    is( $r->{perl}{rc}, 0, 'rebuilt' );
    is( $r->{perl}{calls}, "v-rebuild-web-domain siteuser example.test yes\n", 'through v-rebuild-web-domain, on the template the domain has' );
    is( $r->{perl}{out}, "    pool: vhost rebuilt from the release's templates\n", 'and says so' );
    like( $r->{perl}{files}{'findings'}, qr/\nexample\.test\tNOTE: pool vhost rebuilt from the release's templates\n\z/, 'and the quiet report gets the NOTE' );
    like( $r->{perl}{files}{"$vh/apache2.ssl.conf"}, qr/lazysite-template-rev: (?!2026-10-20)/, 'the Apache file is rendered again' );
    like( $r->{perl}{files}{"$vh/nginx.conf"}, qr/lazysite-template-rev: (?!2026-10-20)/, 'and the nginx files too' );

    $r = $fx->parity( 'Hestia refuses', %o, setup => sub { $_[0]->flag('refuse-rebuild') } );
    is( $r->{perl}{rc}, 1, 'not rebuilt' );
    is( $r->{perl}{vars}{POOL_WHY}, "Hestia refused to rebuild the vhost from the release's templates", 'POOL_WHY says why' );
    is( $r->{perl}{out}, '', 'with no note' );
};

subtest 'pool_routes: Apache itself is asked for / at the address its rendered vhost listens on' => sub {
    my %o  = ( fn => 'pool_routes', outvars => ['ROUTE_WHY'] );
    my $vh = 'home/siteuser/conf/web/example.test';
    my $vd = sub { $_[0]->path($vh) };
    my $ssl   = sub { my $line = shift; return sub { spit( $vd->( $_[0] ) . '/apache2.ssl.conf', "# lazysite-template-rev: x\n$line\n" ) } };
    my $plain = sub { my $line = shift; return sub { spit( $vd->( $_[0] ) . '/apache2.conf', "# lazysite-template-rev: x\n$line\n" ) } };
    my $answer = sub { my ( $code, $body ) = @_; return sub { $_[0]->curl_answer( $code, $body ) } };
    my $both = sub { my @s = @_; return ( setup => sub { $_->(@_) for @s } ) };

    my $r = $fx->parity( 'a vhost that sends pages to the pool: 200', %o );
    is( $r->{perl}{rc}, 0, 'routes' );
    is( $r->{perl}{calls}, "curl -sk --max-time 10 -A lazysite-agent/deploy-probe --resolve example.test:8443:192.0.2.1 -w \\n%{http_code} https://example.test:8443/\n",
        'one request, at the address and SSL port of the rendered vhost, over https' );
    is( $r->{perl}{vars}{ROUTE_WHY}, '', 'no reason' );

    $r = $fx->parity( 'only a plain vhost', %o, fixture => { vhost => 'none' }, $both->( $plain->('<VirtualHost 192.0.2.1:8080>') ) );
    like( $r->{perl}{calls}, qr{--resolve example\.test:8080:192\.0\.2\.1 .* http://example\.test:8080/$}m, 'over http at its own port' );

    $r = $fx->parity( 'an SSL vhost and a plain one: the SSL one is the one question', %o, $both->( $plain->('<VirtualHost 192.0.2.1:8080>') ) );
    is( scalar( () = $r->{perl}{calls} =~ /^curl /mg ), 1, 'one request' );
    like( $r->{perl}{calls}, qr{:8443/\n\z}, 'to the SSL one' );

    $r = $fx->parity( 'a vhost listening on *', %o, $both->( $ssl->('  <VirtualHost *:443>') ) );
    like( $r->{perl}{calls}, qr{--resolve example\.test:443:127\.0\.0\.1 }, '* is 127.0.0.1' );

    $r = $fx->parity( 'an SSL file with no VirtualHost line, a plain one that has', %o, $both->( $ssl->('nothing here'), $plain->('<VirtualHost 192.0.2.1:8080>') ) );
    like( $r->{perl}{calls}, qr{http://example\.test:8080/}, 'the plain one is asked' );

    $r = $fx->parity( 'an IPv6 address', %o, $both->( $ssl->('<VirtualHost [2001:db8::1]:8443>') ) );
    like( $r->{perl}{calls}, qr{--resolve example\.test:8443:\[2001:db8::1\] }, 'the whole address, brackets and all' );

    $r = $fx->parity( 'a redirect is an answer', %o, $both->( $answer->( 302, '' ) ) );
    is( $r->{perl}{rc}, 0, 'passes' );

    my @bad = (
        [ 'a stock 403',                403, "<html><head><title>403 Forbidden</title></head></html>\n", qr/\AApache answered 403 for https:\/\/example\.test:8443\/, so its vhost does not send pages to the pool\z/ ],
        [ 'a 404',                      404, "<html><head><title>404 Not Found</title></head></html>\n", qr/\AApache answered 404 / ],
        [ 'a 503',                      503, "unavailable\n",                                              qr/\AApache answered 503 / ],
        [ 'a 200 that is a stock page', 200, "<html><head><title>403 Forbidden</title></head></html>\n", qr/\AApache answered 200 for \S+ with an error page, so its vhost does not send pages to the pool\z/ ],
        [ 'a 200 index listing',        200, "<html><head><title>Index of /</title></head></html>\n",    qr/with an error page/ ],
        [ 'a 200 Not Found title',      200, "<title>  not found</title>\n",                               qr/with an error page/ ],
    );
    for my $b (@bad) {
        my ( $label, $code, $body, $why ) = @$b;
        $r = $fx->parity( $label, %o, $both->( $answer->( $code, $body ) ) );
        is( $r->{perl}{rc}, 1, "$label: fails" );
        like( $r->{perl}{vars}{ROUTE_WHY}, $why, "$label: and says why" );
    }

    $r = $fx->parity( 'a page whose title only begins with a number', %o, $both->( $answer->( 200, "<title>404 reasons to visit</title>\n" ) ) );
    is( $r->{perl}{rc}, 1, '404 followed by a space is an error title (word boundary)' );
    $r = $fx->parity( 'a title that merely contains digits', %o, $both->( $answer->( 200, "<title>4040 reasons</title>\n" ) ) );
    is( $r->{perl}{rc}, 0, 'a longer number is not a status' );

    $r = $fx->parity( 'curl cannot reach Apache', %o, setup => sub { $_[0]->flag('curl-fail') } );
    is( $r->{perl}{rc}, 1, 'fails' );
    is( $r->{perl}{vars}{ROUTE_WHY}, 'Apache did not answer at https://example.test:8443/ (address 192.0.2.1, curl exit 7)', 'and says so' );

    $r = $fx->parity( 'a status that is not three digits', %o, $both->( $answer->( 'abc', '' ) ) );
    like( $r->{perl}{vars}{ROUTE_WHY}, qr/\AApache did not answer at /, 'is no answer' );

    $r = $fx->parity( 'no rendered vhost', %o, fixture => { vhost => 'none' } );
    is( $r->{perl}{rc}, 1, 'fails' );
    is( $r->{perl}{vars}{ROUTE_WHY}, 'no rendered Apache vhost with a <VirtualHost IP:PORT> line under ' . $fx->path($vh) . ' to ask', 'a probe that could not run is not a pass' );
    is( $r->{perl}{calls}, '', 'curl is not run' );

    $r = $fx->parity( 'a vhost file with no VirtualHost line', %o, fixture => { vhost => 'none' }, $both->( $ssl->('no address here') ) );
    like( $r->{perl}{vars}{ROUTE_WHY}, qr/\Ano rendered Apache vhost with a /, 'the same' );
};

done_testing();

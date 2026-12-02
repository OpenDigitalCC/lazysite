#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE PARITY HARNESS HOLDS UP BEFORE ANYTHING IS PORTED.
#
# t/lib/DeployParity.pm runs a shell function of lazysite-hestia-deploy.sh (the script
# sourced with LAZYSITE_DEPLOY_FUNCTIONS_ONLY=1) and the Perl sub of lazysite-hestia-domain
# against one fixture, and compares what they leave. A parity test is only as good as the
# harness under it, so this file holds the harness itself: the script is sourceable for its
# functions and runs none of its steps, the stubs log what they are called with and answer
# as scripted, the Perl side loads the tool without dispatching a verb, the stand-in FastCGI
# server answers the way each mode says, and the comparison reports a difference, an
# undeclared file, and a declared difference that did not occur.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp);
use MiniFcgi qw(fcgi_request);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new;
$fx->reset;

subtest 'the script is sourceable for its functions, and runs none of its steps' => sub {
    my $r = $fx->run_shell( fn => 'lazysite_dir', args => [ $fx->doc ], perl => '1' );
    is( $r->{rc}, 0, 'sourced, and a function called' ) or diag $r->{err};
    is( $r->{out}, $fx->doc . "/lazysite\n", 'lazysite_dir answers for a docroot with no moved engine tree' );
    is( $r->{calls}, '', 'no host command ran: the script stopped after its functions' );
    is( $r->{err}, '', 'and said nothing' );

    spit( $fx->doc . '-lazysite/x', "x\n" );
    $r = $fx->run_shell( fn => 'lazysite_dir', args => [ $fx->doc ], perl => '1' );
    is( $r->{out}, $fx->doc . "-lazysite\n", 'and for one whose engine tree has moved out' );

    my $src = slurp( $fx->{deploy} );
    like( $src, qr/^\[ -z "\$\{LAZYSITE_DEPLOY_FUNCTIONS_ONLY:-\}" \] \|\| return 0$/m, 'the guard is one line, after the function block' );
    like( $src, qr/^\[ -n "\$\{LAZYSITE_DEPLOY_FUNCTIONS_ONLY:-\}" \] \|\| \[ "\$\(id -u\)" = 0 \] \|\|/m, 'and the root check is skipped only by it' );
};

subtest 'the shell variables are the ones the test set, after the script read its arguments' => sub {
    my $r = $fx->run_shell( shell => 'echo "$U|$DOMAIN|$DOC|$CGI|$LZ|$HESTIA|$POOL_REQ|$STAGE"', perl => '1' );
    is( $r->{out}, join( '|', 'siteuser', 'example.test', $fx->doc, $fx->dom . '/cgi-bin', $fx->lz, $fx->R . '/hestia', '', $fx->repo ) . "\n", 'U DOMAIN DOC CGI LZ HESTIA POOL_REQ STAGE' );
    $r = $fx->run_shell( shell => 'echo "$0"', perl => '1', vars => { POOL_REQ => 'on' } );
    is( $r->{out}, "lazysite-hestia-domain deploy\n", '$0 is the verb\'s name, so a message that quotes it reads the same on both sides' );
    $r = $fx->run_shell( shell => 'POOL_WHY="the reason"; true', perl => '1', outvars => ['POOL_WHY'] );
    is( $r->{vars}{POOL_WHY}, 'the reason', 'a variable the function set is read back' );
};

subtest 'the stubs log their argv in order, and do what Hestia and systemd do' => sub {
    $fx->reset;
    my $r = $fx->run_shell(
        shell => join( "\n",
            '"$HESTIA/bin/v-list-user" "$U"',
            '"$HESTIA/bin/v-change-web-domain-tpl" "$U" "$DOMAIN" lazysite-fcgi yes',
            'systemctl enable --now lazysite@example.test.service',
            'systemctl is-active --quiet lazysite@example.test.service; echo "active=$?"',
            'systemctl disable --now lazysite@example.test.service',
            'systemctl is-active --quiet lazysite@example.test.service; echo "active=$?"',
            'sudo -u "$U" perl -e "print qq(as user\n)"',
            'a2enmod -q proxy',
            'curl -sk https://example.test/; echo',
            'chown -R a:b /x',
            'id -u',
            'perl -MFCGI -e1; echo "fcgi=$?"' ),
        perl => '1',
    );
    is( $r->{out}, "active=0\nactive=1\nas user\n<html><head><title>Home - Example</title></head></html>\n\n200\n0\nfcgi=0\n",
        'the answers: enabled and active, then not; sudo runs the command; curl gives its body and then the code; id -u is 0' )
        or diag $r->{out};
    my @c = split /\n/, $r->{calls};
    is( $c[0], 'v-list-user siteuser', 'v-list-user is logged first' );
    is( $c[1], 'v-change-web-domain-tpl siteuser example.test lazysite-fcgi yes', 'the template change is logged with its arguments' );
    is_deeply( [ grep {/^systemctl/} @c ],
        [ 'systemctl enable --now lazysite@example.test.service', 'systemctl is-active --quiet lazysite@example.test.service',
          'systemctl disable --now lazysite@example.test.service', 'systemctl is-active --quiet lazysite@example.test.service' ],
        'systemctl is logged in order' );
    like( $r->{calls}, qr/^sudo -u siteuser perl -e /m, 'sudo is logged' );
    like( $r->{calls}, qr/^a2enmod -q proxy$/m,        'a2enmod' );
    like( $r->{calls}, qr/^curl -sk https:\/\/example\.test\/$/m, 'curl' );
    like( $r->{calls}, qr/^chown -R a:b \/x$/m,        'chown (never run for real)' );
    like( $r->{calls}, qr/^perl -MFCGI -e1$/m,         'the FCGI check' );
    like( $r->{files}{'hestia/data/users/siteuser/web.conf'}, qr/DOMAIN='example\.test' IP='192\.0\.2\.1' TPL='lazysite-fcgi'/,
        'the template change reached web.conf, for that domain' );
    like( $r->{files}{'hestia/data/users/siteuser/web.conf'}, qr/DOMAIN='other\.test' .* TPL='lazysite-app'/, 'and not for another' );
    like( $r->{files}{'home/siteuser/conf/web/example.test/apache2.ssl.conf'}, qr/<VirtualHost 192\.0\.2\.1:8443>/, 'Hestia rendered the vhost' );
    ok( !-e $fx->path('state/active/lazysite@example.test.service'), 'the unit state is kept in files' );

    $fx->reset;
    $fx->flag($_) for qw(refuse-v-list-user no-fcgi a2enmod-fails curl-fail systemctl-fail-restart);
    $r = $fx->run_shell(
        shell => join( "\n",
            '"$HESTIA/bin/v-list-user" "$U"; echo "list-user=$?"',
            'perl -MFCGI -e1; echo "fcgi=$?"',
            'a2enmod -q proxy; echo "a2enmod=$?"',
            'curl -s x; echo " curl=$?"',
            'systemctl restart u; echo "restart=$?"' ),
        perl => '1',
    );
    like( $r->{out}, qr/list-user=1\nfcgi=1\na2enmod=1\n\n000 curl=7\nrestart=1\n/, 'every refusal can be scripted' ) or diag $r->{out};
};

subtest 'the Perl side loads the tool without dispatching, and sets the same globals' => sub {
    $fx->reset;
    my $r = $fx->run_perl( shell => 'true', perl => 'main::check_domain($main::DOMAIN) eq "example.test"' );
    is( $r->{rc}, 0, 'the tool loads and a sub of it is called' ) or diag $r->{err};
    is( $r->{out}, '', 'no verb ran' );

    $r = $fx->run_perl( shell => 'true', perl => 'main::fail("a refusal")' );
    is( $r->{rc}, 1, 'a sub that exits gives its own status' );
    is( $r->{err}, "lazysite-hestia-domain: a refusal\n", 'and its message is on stderr' );

    $r = $fx->run_perl( shell => 'true', perl => '$main::POOL_WHY = "because"; 0', outvars => ['POOL_WHY'] );
    is( $r->{rc}, 1, 'a false return is status 1' );
    is( $r->{vars}{POOL_WHY}, 'because', 'a global the sub set is read back' );

    $r = $fx->run_perl( shell => 'true', perl => 'print "$ENV{LAZYSITE_REGISTRY_DIR}\n"; 1' );
    is( $r->{out}, $fx->path('etc/lazysite/sites.d') . "\n", 'the fixture\'s environment is the Perl side\'s' );
};

subtest 'the stand-in FastCGI server answers in each mode' => sub {
    $fx->reset;
    my %want = (
        ok        => qr/\AStatus: 200 OK\r\n/,
        ctype     => qr/\AContent-type: text\/html\r\n/,
        s503      => qr/\AStatus: 503 /,
        nonheader => qr/\Ahello\r\n/,
    );
    for my $mode ( sort keys %want ) {
        my $pid = $fx->standin_start($mode);
        my $got = fcgi_request( $fx->standin_path, { REQUEST_METHOD => 'HEAD', REQUEST_URI => '/' } );
        like( $got->{stdout}, $want{$mode}, "$mode: the response" );
        $fx->standin_stop($pid);
    }
    my $pid = $fx->standin_start('garbage');
    my $got = eval { fcgi_request( $fx->standin_path, { REQUEST_METHOD => 'HEAD' } ) };
    ok( !$got || $got->{stdout} eq '', 'garbage: not a FastCGI answer' );
    $fx->standin_stop($pid);
    ok( !-S $fx->standin_path || !kill( 0, $pid ), 'a stopped stand-in is gone' );
};

subtest 'compare reports a difference, an undeclared file, a stale declaration, and honours a declared one' => sub {
    my $base = sub {
        return { rc => 0, out => "a\nb\n", err => '', calls => "x 1\n", files => { 'f' => "file 0644\nsame\n" }, vars => { V => 'v' } };
    };
    my %r = ( shell => $base->(), perl => $base->() );
    is_deeply( [ DeployParity::compare( \%r ) ], [], 'two equal runs agree' );

    $r{perl}{out} = "a\nc\n";
    my @d = DeployParity::compare( \%r );
    like( $d[0], qr/^out differs:\n  line 2\n    shell: b\n    perl:  c/, 'a different line is named' );
    @d = DeployParity::compare( \%r, diffs => { out => [ [ qr/^b$/m, 'c', 'b is c in the deb' ] ] } );
    is_deeply( \@d, [], 'a declared substitution on the shell side makes them agree' );
    @d = DeployParity::compare( \%r, diffs => { out => [ [ qr/^zzz$/m, 'c', 'never occurs' ] ] } );
    like( join( "\n", @d ), qr/declared difference \(never occurs\) did not occur/, 'a declaration that does not occur is itself a failure' );

    %r = ( shell => $base->(), perl => $base->() );
    $r{perl}{files}{g} = "file 0644\nextra\n";
    @d = DeployParity::compare( \%r );
    like( $d[0], qr/^file g: only the Perl run leaves it/, 'a file only one side left is named' );
    @d = DeployParity::compare( \%r, perl_only => ['g'] );
    is_deeply( \@d, [], 'and can be declared' );
    @d = DeployParity::compare( \%r, shell_only => ['g'] );
    like( join( "\n", @d ), qr/shell_only file g is not left by the shell run/, 'a declaration that names the wrong side fails' );

    %r = ( shell => $base->(), perl => $base->() );
    $r{perl}{files}{f} = "file 0600\nsame\n";
    @d = DeployParity::compare( \%r );
    like( $d[0], qr/^file f differs:/, 'a mode is part of the file' );

    %r = ( shell => $base->(), perl => $base->() );
    $r{shell}{calls} = "x 1\nsystemctl enable u.bak-20261202021500\n";
    $r{perl}{calls}  = "x 1\nsystemctl enable u.bak-20261202021501\n";
    is_deeply( [ DeployParity::compare( \%r ) ], [], 'the one thing normalised for every test: the stamp in a backup name' );

    %r = ( shell => $base->(), perl => $base->() );
    $r{shell}{files}{'x/logs/audit.log'} = "file 0664\n2026-12-02T02:11:55Z | system | a\n2026-12-02T02:11:56Z | system | b\n";
    $r{perl}{files}{'x/logs/audit.log'}  = "file 0664\n2026-12-02T02:11:56Z | system | a\n2026-12-02T02:11:56Z | system | b\n";
    is_deeply( [ DeployParity::compare( \%r ) ], [], 'and the time at the head of an audit-log line' );
    $r{perl}{files}{'x/logs/audit.log'} = "file 0664\n2026-12-02T02:11:56Z | system | c\n2026-12-02T02:11:56Z | system | b\n";
    like( join( "\n", DeployParity::compare( \%r ) ), qr/file x\/logs\/audit\.log differs/, 'though not what follows it' );
    $r{shell}{files}{'x/other.log'} = "file 0664\n2026-12-02T02:11:55Z | a\n";
    $r{perl}{files}{'x/other.log'}  = "file 0664\n2026-12-02T02:11:56Z | a\n";
    delete @{ $r{$_}{files} }{'x/logs/audit.log'} for qw(shell perl);
    like( join( "\n", DeployParity::compare( \%r ) ), qr/file x\/other\.log differs/, 'in no other file' );

    %r = ( shell => $base->(), perl => $base->() );
    $r{shell}{files}{'x/.install-state.json'} = qq({\n  "installed_at" : "2026-12-02T03:09:42Z",\n  "version" : "0.17.11"\n}\n);
    $r{perl}{files}{'x/.install-state.json'}  = qq({\n  "installed_at" : "2026-12-02T03:09:52Z",\n  "version" : "0.17.11"\n}\n);
    $r{shell}{files}{'x/cache/extension-list.cache'} = qq({"state":"dir:1796180981|extensions/a.pl:3135:1796180981"}\n);
    $r{perl}{files}{'x/cache/extension-list.cache'}  = qq({"state":"dir:1796180991|extensions/a.pl:3135:1796180991"}\n);
    is_deeply( [ DeployParity::compare( \%r ) ], [], 'the time of the install, and the mtimes the extension cache records' );
    $r{shell}{files}{'x/cache/extension-list.cache'} = qq({"ok":1,"state":"dir:1796180981","extensions":[{"id":"a"}]}\n);
    $r{perl}{files}{'x/cache/extension-list.cache'}  = qq({"extensions":[{"id":"a"}],"ok":1,"state":"dir:1796180991"}\n);
    is_deeply( [ DeployParity::compare( \%r ) ], [], 'and the order its keys came in' );
    $r{perl}{files}{'x/cache/extension-list.cache'} = qq({"extensions":[{"id":"b"}],"ok":1,"state":"dir:1796180991"}\n);
    like( join( "\n", DeployParity::compare( \%r ) ), qr/extension-list\.cache differs/, 'not what it lists' );
    $r{perl}{files}{'x/cache/extension-list.cache'} = $r{shell}{files}{'x/cache/extension-list.cache'};
    $r{perl}{files}{'x/.install-state.json'} =~ s/0.17.11/0.17.12/;
    like( join( "\n", DeployParity::compare( \%r ) ), qr/file x\/\.install-state\.json differs/, 'though not the version beside it' );

    %r = ( shell => $base->(), perl => $base->() );
    $r{shell}{err} = "build-manifest: wrote /tmp/lazysite-manifest-3561244.json (453 files)\nlazysite-hestia-domain: could not write /x/install-origin.tmp.311\n";
    $r{perl}{err}  = "build-manifest: wrote /tmp/lazysite-manifest-3562365.json (453 files)\nlazysite-hestia-domain: could not write /x/install-origin.tmp.9\n";
    is_deeply( [ DeployParity::compare( \%r ) ], [], 'the process id in a temporary file\'s name, and in install.pl\'s temporary manifest, in a printed line' );
    $r{perl}{err} =~ s/453 files/454 files/;
    like( join( "\n", DeployParity::compare( \%r ) ), qr/err differs/, 'though not what else the line says' );

    %r = ( shell => $base->(), perl => $base->() );
    $r{perl}{files}{'f.tmp.1234'} = "file 0644\nx\n";
    like( join( "\n", DeployParity::compare( \%r ) ), qr/perl leaves a '\.tmp\.PID' file/, 'a temporary file left behind is a failure' );

    %r = ( shell => $base->(), perl => $base->() );
    $r{shell}{calls} = "a\na\na\nb\n";
    $r{perl}{calls}  = "a\nb\n";
    like( join( "\n", DeployParity::compare( \%r ) ), qr/^calls differs/m, 'a different number of tries is a difference' );
    is_deeply( [ DeployParity::compare( \%r, repeats_collapsed => 1 ) ], [], 'unless the test says the repeats are the clock\'s (a wait loop)' );
    $r{perl}{calls} = "b\na\n";
    like( join( "\n", DeployParity::compare( \%r, repeats_collapsed => 1 ) ), qr/^calls differs/m, 'though not a different order' );

    %r = ( shell => $base->(), perl => $base->() );
    $r{perl}{rc} = 1;
    like( join( "\n", DeployParity::compare( \%r ) ), qr/^rc: shell 0, perl 1/m, 'a different status' );
    is_deeply( [ DeployParity::compare( \%r, rc_differs => [ 0, 1, 'meant' ] ) ], [], 'and a declared one' );
    %r = ( shell => $base->(), perl => $base->() );
    $r{perl}{vars}{V} = 'w';
    like( join( "\n", DeployParity::compare( \%r ) ), qr/variable V: shell 'v', perl 'w'/, 'a variable the functions set' );
    is_deeply( [ DeployParity::compare( \%r, vars_differ => { V => [ 'v', 'w', 'meant' ] } ) ], [], 'and a declared difference of one' );
    like( join( "\n", DeployParity::compare( \%r, vars_differ => { V => [ 'v', 'x', 'meant' ] } ) ), qr/variable V: expected shell 'v' and perl 'x'/, 'which must be the values that occur' );
    like( join( "\n", DeployParity::compare( \%r, vars_differ => { W => [ '', '', 'meant' ] } ) ), qr/vars_differ names W/, 'and name a variable that was read back' );
};

# n960 / SM1540 step 3: the same harness runs the updater (`rollout => 1`).
subtest 'the updater is sourceable for its functions, and decides and changes nothing' => sub {
    my $up = DeployParity->new( rollout => 1 );
    $up->reset;
    my $r = $up->run_shell( shell => 'in_list b a b; echo "in_list=$?"; in_list z a b; echo "in_list=$?"; echo "$STAGE|$HESTIA|$TPLDIR|$PROXYTPLDIR|$HOME_BASE|$USERS_DIR"', perl => '1' );
    is( $r->{rc}, 0, 'sourced, and its functions called' ) or diag $r->{err};
    my $R = $up->R;
    is( $r->{out}, "in_list=0\nin_list=1\n" . join( '|', $up->repo, "$R/hestia", "$R/hestia/data/templates/web/apache2/php-fpm", "$R/hestia/data/templates/web/nginx", "$R/home", "$R/hestia/data/users" ) . "\n",
        'in_list answers; the places the updater hard-codes are the fixture\'s, set the way a test sets them' );
    is( $r->{calls}, '', 'no host command ran: the script stopped before it decided anything' );
    is( $r->{err},   '', 'and said nothing' );
    is( $r->{out} =~ /fleet update|candidate/ ? 1 : 0, 0, 'no table was printed' );
    is_deeply( [ glob("$up->{H}/tmp/*") ], [], 'its findings file was removed when the shell ended' );

    my $src = slurp( $up->{deploy} );
    like( $src, qr/^\[ -z "\$\{LAZYSITE_UPDATE_FUNCTIONS_ONLY:-\}" \] \|\| return 0\nsplit_orphans\n/m, 'the guard is one line, before the first thing the script decides' );
    is( scalar( () = $src =~ /LAZYSITE_UPDATE_FUNCTIONS_ONLY/g ), 2, 'named once in a comment and once in the test' );

    $r = $up->run_shell( shell => 'echo "$0"', perl => '1' );
    is( $r->{out}, "lazysite-hestia-domain rollout\n", '$0 is the verb\'s name' );
};

subtest 'parity() runs both sides from a fresh fixture each, and returns what they did' => sub {
    my $res = $fx->parity(
        'a command that writes a file and prints a line, on both sides',
        shell => 'mkdir -p "$DOC/x"; printf "hello\n" > "$DOC/x/f"; echo "wrote"',
        perl  => 'require File::Path; File::Path::make_path("$main::DOC/x"); open my $f, ">", "$main::DOC/x/f" or die; print {$f} "hello\n"; close $f; print "wrote\n"; 1',
    );
    is( $res->{shell}{out}, "wrote\n", 'the shell side is returned' );
    is( $res->{perl}{files}{'home/siteuser/web/example.test/public_html/x/f'}, sprintf( "file %04o\nhello\n", 0666 & ~umask ),
        'and the Perl side, with the file it left (mode from the umask, as both sides get it)' );
    $fx->parity( 'a stub-call, the same on both sides', shell => 'systemctl daemon-reload', perl => 'system("systemctl", "daemon-reload") == 0' );
};

done_testing();

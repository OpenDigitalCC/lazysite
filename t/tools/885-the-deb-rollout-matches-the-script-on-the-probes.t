#!/usr/bin/perl
#
# n960 / SM1540 step 3 (ruling 358): THE DEB'S ROLLOUT DOES WHAT THE UPDATER DOES, THE PROBE, THE
# DRY RUN AND THE DISCOVERY.
#
# What the rollout asks of a site's own tools - the outside-in probe, the SM296 dry run - and how
# it finds its sites and the ones with no site behind them run here as the shell function of
# lazysite-hestia-update-all.sh (and, for the list of Hestia's domains, the lister script it
# calls) and the Perl sub of the same name in lazysite-hestia-domain against one fixture
# (t/lib/DeployParity.pm, `rollout => 1`): the same files, calls, lines, status and globals for
# each branch the function has.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Path ();
use DeployParity qw(spit slurp says captured);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new( rollout => 1 );

sub ff { return $fx->path('findings.tsv') }

# probe_site DOMAIN: `lazysite probe` for one site, as the script's scripted stand-in answers.
subtest 'probe_site: what the probe found, and why when it could not run' => sub {
    my $run = sub {
        my ( $text, $rc, %o ) = @_;
        return (
            fn      => 'probe_site',
            args    => ['example.test'],
            vars    => { FINDINGS_FILE => ff(), VERBOSE => 0, PROBE_VERDICT => '', PROBE_RESIDUE => '', PROBE_TOOL_FAILED => '', %{ $o{vars} // {} } },
            outvars => [qw(PROBE_VERDICT PROBE_RESIDUE PROBE_TOOL_FAILED)],
            setup   => sub { $_[0]->cli_stub( probe => $text, rc => $rc ) },
        );
    };
    my $r = $fx->parity( 'a clean probe', $run->( "  example.test: nothing served that the engine refuses\n", 0 ) );
    is_deeply( $r->{perl}{vars}, { PROBE_VERDICT => 'ok', PROBE_RESIDUE => '', PROBE_TOOL_FAILED => '' }, 'ok, no residue' );
    is( $r->{perl}{out}, '', 'quiet' );
    like( $r->{perl}{calls}, qr/^perl \S+\/lazysite-cli\.pl probe --domain example\.test\n\z/, 'the call' );

    $r = $fx->parity( 'a clean probe that found only the front end\'s cache holding files it refuses', $run->( "  example.test: ok (cache residue, clears itself)\n", 0 ) );
    is( $r->{perl}{vars}{PROBE_RESIDUE}, 1, 'said apart' );
    is( $r->{perl}{vars}{PROBE_VERDICT}, 'ok', 'and still clean' );

    $r = $fx->parity( 'content served anonymously', $run->( "  example.test: SERVED ANONYMOUSLY: /members/x.pdf\n", 1 ) );
    is( $r->{perl}{vars}{PROBE_VERDICT}, 'exposed', 'exposed' );
    like( $r->{perl}{out}, qr/\A\n--- probe example\.test: status 1, full output ---\n  example\.test: SERVED ANONYMOUSLY: \/members\/x\.pdf\n--- end probe example\.test ---\n\z/, 'its whole output is printed' );

    $r = $fx->parity( 'a probe that could not run, and says why', $run->( "  example.test: NOT CONFIRMED: the gate folder cannot be made\n", 3 ) );
    is( $r->{perl}{vars}{PROBE_VERDICT}, 'none', 'none' );
    is( $r->{perl}{vars}{PROBE_TOOL_FAILED}, '', 'the tool did not fail' );
    like( $r->{perl}{files}{'findings.tsv'}, qr/\Afile 06\d\d\nexample\.test\tprobe could not run: the gate folder cannot be made\n\z/, 'its reason is a finding' );

    $r = $fx->parity( 'exit 3 with no reason given: the command did not finish', $run->( "something odd\n  last words  \n", 3 ) );
    is( $r->{perl}{vars}{PROBE_TOOL_FAILED}, 1, 'the tool failed' );
    like( $r->{perl}{files}{'findings.tsv'}, qr/example\.test\tprobe could not run: the probe command did not finish \(status 3\): last words {2}\n/, 'with its last line as the reason' );
    like( $r->{perl}{out}, qr/--- probe example\.test: status 3, full output ---/, 'and the whole output' );

    $r = $fx->parity( 'the CLI refused (exit 1, no exposure)', $run->( "usage: no such site\n", 1 ) );
    is( $r->{perl}{vars}{PROBE_VERDICT}, 'none', 'none' );
    like( $r->{perl}{files}{'findings.tsv'}, qr/did not finish \(status 1\): usage: no such site/, 'a failure of the command' );

    $r = $fx->parity( 'no output at all, exit 2', $run->( '', 2 ) );
    like( $r->{perl}{files}{'findings.tsv'}, qr/did not finish \(status 2\)\n/, 'no last line to quote' );

    $r = $fx->parity( 'a finding line in a clean probe is collected', $run->( "  [ warn ] a site-level warning\n", 0 ) );
    like( $r->{perl}{files}{'findings.tsv'}, qr/\Afile 06\d\d\ncheck example\.test\t\[ warn \] a site-level warning\n\z/, 'labelled as the check\'s' );

    $r = $fx->parity( 'with no findings file: the reason is printed', $run->( "  example.test: NOT CONFIRMED: why\n", 3, vars => { FINDINGS_FILE => '' } ) );
    like( $r->{perl}{out}, qr/^  \[probe example\.test\] probe could not run: why$/m, 'with the label' );

    $r = $fx->parity( '--verbose: the output as it came', $run->( "  example.test: NOT CONFIRMED: why\n", 3, vars => { VERBOSE => 1 } ) );
    like( $r->{perl}{out}, qr/\A  example\.test: NOT CONFIRMED: why\n/, 'printed' );
    like( $r->{perl}{files}{'findings.tsv'}, qr/example\.test\tprobe could not run: why\n/, 'and the reason still a finding' );
};

# acl_dry_run_site DOMAIN USER DOCROOT: the SM296 dry run for one site. ACLTOOL is a script of the
# test's, run as perl runs a tool.
subtest 'acl_dry_run_site: the stored rules that still have their files in the document root' => sub {
    my $run = sub {
        my ( $text, $rc, %o ) = @_;
        my $tool = $fx->path('acl.pl');
        return (
            fn      => 'acl_dry_run_site',
            args    => [ 'example.test', 'siteuser', $fx->doc ],
            vars    => { FINDINGS_FILE => ff(), VERBOSE => 0, DRY_VERDICT => '', ACLTOOL => $tool, %{ $o{vars} // {} } },
            outvars => ['DRY_VERDICT'],
            setup   => sub {
                spit( $tool,                          "if ( open my \$f, '<', \"\$0.out\" ) { print <\$f> } if ( open my \$r, '<', \"\$0.rc\" ) { exit( <\$r> + 0 ) } exit 0;\n" );
                spit( "$tool.out", $text );
                spit( "$tool.rc",  "$rc\n" );
            },
        );
    };
    my $r = $fx->parity( 'nothing left in the document root', $run->( "0 re-applied, 1 already in place\n", 0 ) );
    is( $r->{perl}{vars}{DRY_VERDICT}, 'settled', 'settled' );
    is( $r->{perl}{out}, '', 'quiet' );
    like( $r->{perl}{calls}, qr/^sudo -u siteuser perl \S+\/acl\.pl reapply --docroot \S+\/public_html --actor local\n\z/, 'run as the site\'s user, without --apply' );

    $r = $fx->parity( 'a rule stored with its files still there', $run->( "NOT MOVED: /members/a.pdf\nNOT MOVED: /members/b.pdf\n", 0 ) );
    is( $r->{perl}{vars}{DRY_VERDICT}, 'found', 'found' );
    ( my $got = $r->{perl}{files}{'findings.tsv'} ) =~ s/\Afile 06\d\d\n//;
    is( $got, join( '', map {"example.test\tNOT MOVED: /members/$_.pdf - its access rule is stored and its files are still in the document root (the SM296 state); --reapply-acls moves them\n"} qw(a b) ), 'one finding per path' );

    $r = $fx->parity( 'the tool exits non-zero', $run->( "boom\n", 2 ) );
    is( $r->{perl}{vars}{DRY_VERDICT}, 'failed', 'failed' );
    like( $r->{perl}{out}, qr/\A\n--- acl dry run example\.test: FAILED \(status 2\), full output ---\nboom\n--- end acl dry run example\.test ---\n\z/, 'its whole output is printed' );

    $r = $fx->parity( 'with no findings file: the lines are printed', $run->( "NOT MOVED: /a\n", 0, vars => { FINDINGS_FILE => '' } ) );
    like( $r->{perl}{out}, qr/^  \[acl example\.test\] NOT MOVED: \/a$/m, 'with the label' );

    $r = $fx->parity( '--verbose: the output as it came', $run->( "NOT MOVED: /a\n", 0, vars => { VERBOSE => 1 } ) );
    like( $r->{perl}{out}, qr/\ANOT MOVED: \/a\n/, 'printed first' );
    $r = $fx->parity( '--verbose, the tool failing: no block', $run->( "boom\n", 2, vars => { VERBOSE => 1 } ) );
    is( $r->{perl}{out}, "boom\n", 'only the output' );
};

# ver_of FILE.
subtest 'ver_of: the version of an install-state.json' => sub {
    my $f    = $fx->path('state.json');
    my $with = sub { my $t = shift; return ( setup => sub { spit( $f, $t ) } ) };
    my @c    = (
        [ 'a version',               qq({"version": "0.17.11"}\n),       '0.17.11' ],
        [ 'among other keys',        qq({"installed_at":"x","version":"0.16.0","files":[1]}\n), '0.16.0' ],
        [ 'no version key',          qq({"installed_at":"x"}\n),          '?' ],
        [ 'an empty version',        qq({"version": ""}\n),               '?' ],
        [ 'a version of 0',          qq({"version": 0}\n),                '?' ],
        [ 'a number',                qq({"version": 1.5}\n),              '1.5' ],
        [ 'not JSON',                "not json\n",                        '?' ],
        [ 'a list',                  qq([1,2]\n),                         '?' ],
        [ 'a string',                qq("abc"\n),                         '?' ],
        [ 'null',                    qq(null\n),                          '?' ],
        [ 'an empty file',           '',                                  '?' ],
    );
    for my $c (@c) {
        my ( $what, $text, $want ) = @$c;
        my $r = $fx->parity( "ver_of: $what", captured( 'ver_of', $f ), $with->($text) );
        is( $r->{perl}{out}, "$want\n", "$what: '$want'" );
    }
    my $r = $fx->parity( 'ver_of: no such file', captured( 'ver_of', $fx->path('nope.json') ) );
    is( $r->{perl}{out}, "?\n", 'is ?' );
};

# hestia_list: the lister's --plain listing (lazysite-hestia-list.sh), run as the script and as the sub.
subtest 'hestia_list: the sites Hestia puts on a lazysite template, and the trees with an install marker' => sub {
    my $lister = $fx->repo . '/installers/hestia/lazysite-hestia-list.sh';
    my $users  = sub {
        my %u = @_;
        return sub { my $x = shift; File::Path::remove_tree( $x->path('hestia/data/users') ); spit( $x->path("hestia/data/users/$_/web.conf"), $u{$_} ) for keys %u };
    };
    my $marks = sub {
        my @m = @_;
        return sub { my $x = shift; for my $p (@m) { spit( $x->path("home/$p/.install-state.json"), "{}\n" ) } };
    };
    my $run = sub {
        my ( $only, $tpl, %o ) = @_;
        my @a = ( '--plain', ( $only ? ('--template-only') : () ), ( length $tpl ? ( '--tpl', $tpl ) : () ) );
        return (
            shell => "bash '$lister' " . join( ' ', @a ),
            perl  => 'print join( "\t", @$_ ), "\n" for main::hestia_list( ' . ( $only ? 1 : 0 ) . ", '$tpl' ); 1",
            vars  => { USERS_DIR => $fx->path('hestia/data/users') },
            %o,
        );
    };
    my $web = join '', "DOMAIN='a.test' IP='1' TPL='lazysite-app' PROXY_TPL='lazysite-proxy'\n", "DOMAIN='b.test' IP='1' TPL='lazysite-fcgi'\n", "DOMAIN='c.test' IP='1' TPL='default' PROXY_TPL='lazysite-proxy' SUSPENDED='yes'\n",
        "DOMAIN='d.test' IP='1' TPL='lazysite-cgi'\n", "DOMAIN='e.test' IP='1' TPL='default' PROXY_TPL='default'\n", "DOMAIN='lazysite' IP='1' TPL='lazysite'\n", "TPL='lazysite-app' no domain\n", "DOMAIN='' TPL='lazysite-app'\n", "DOMAIN='z.test' TPL='lazysite-app'";
    my $setup = sub { my $x = shift; $users->( zed => $web, abe => "DOMAIN='m.test' TPL='lazysite-app'\n" )->($x); $marks->( 'zed/web/a.test/public_html/lazysite', 'zed/web/f.test/public_html/lazysite', 'abe/web/g.test/public_html-lazysite', 'abe/web/m.test/public_html/lazysite' )->($x) };

    my $r = $fx->parity( 'the web template lazysite-app, template-only', $run->( 1, 'lazysite-app', setup => $setup ) );
    like( $r->{perl}{out}, qr/\Aabe\tm\.test\t\S+\/home\/abe\/web\/m\.test\/public_html\nzed\ta\.test\t\S+\/home\/zed\/web\/a\.test\/public_html\nzed\tTPL=\t/, 'a domain per matching line, in the order of the users' ) or diag $r->{perl}{out};
    $r = $fx->parity( 'the pooled template lazysite-fcgi, template-only', $run->( 1, 'lazysite-fcgi', setup => $setup ) );
    like( $r->{perl}{out}, qr/\Azed\tb\.test\t/, 'the one' );
    $r = $fx->parity( 'the proxy template counts as a template: --tpl lazysite-proxy', $run->( 1, 'lazysite-proxy', setup => $setup ) );
    like( $r->{perl}{out}, qr/\Azed\ta\.test\t.*\nzed\tc\.test\t/s, 'a and c' );
    $r = $fx->parity( 'every lazysite template, template-only', $run->( 1, '', setup => $setup ) );
    like( $r->{perl}{out}, qr/\tm\.test\t.*\ta\.test\t.*\tb\.test\t.*\tc\.test\t.*\td\.test\t.*\tlazysite\t/s, 'the web templates and the proxy one' );
    unlike( $r->{perl}{out}, qr/\te\.test\t/, 'a domain on stock templates is not one' );
    $r = $fx->parity( 'the union with the install markers', $run->( 0, 'lazysite-app', setup => $setup ) );
    like( $r->{perl}{out}, qr/\tf\.test\t/, 'a marker-only tree, f.test, is listed after' );
    like( $r->{perl}{out}, qr/\tg\.test\t/, 'one whose engine tree has moved out (public_html-lazysite), g.test, too' );
    $r = $fx->parity( 'the union with every template', $run->( 0, '', setup => $setup ) );
    like( $r->{perl}{out}, qr/\tf\.test\t.*\tg\.test\t/s, 'the markers after the template ones' );
    $r = $fx->parity( 'no users', $run->( 1, 'lazysite-app', setup => sub { File::Path::remove_tree( $_[0]->path('hestia/data/users') ); File::Path::make_path( $_[0]->path('hestia/data/users') ) } ) );
    is( $r->{perl}{out}, '', 'nothing' );
};

# split_orphans: the registry's own read of which sites are registered; a domain with none is an
# orphan, left alone and named in one finding. A registry that cannot be read ends the run (exit 1).
subtest 'split_orphans: a domain on the template with no registered site is not a site to update' => sub {
    my @all = ( [ a => 'a.test', '1.0' ], [ b => 'b.test', '2.0' ], [ c => 'c.test', '3.0' ] );
    my $run = sub {
        my ( $registered, $rc, %o ) = @_;
        my $users = join ' ', map { $_->[0] } @all;
        my $doms  = join ' ', map { $_->[1] } @all;
        my $docs  = join ' ', map {"/h/$_->[0]/public_html"} @all;
        my $vers  = join ' ', map { $_->[2] } @all;
        return (
            shell => "USERS=( $users ); DOMAINS=( $doms ); DOCS=( $docs ); VERS=( $vers ); split_orphans; _rc=\$?; OUT=\"\${USERS[*]:-}|\${DOMAINS[*]:-}|\${DOCS[*]:-}|\${VERS[*]:-}|\${ORPH_U[*]:-}|\${ORPH_D[*]:-}|\${ORPH_DOC[*]:-}|\${ORPH_V[*]:-}\"; (exit \$_rc)",
            perl  => "\@main::USERS = qw($users); \@main::DOMAINS = qw($doms); \@main::DOCS = qw($docs); \@main::VERS = qw($vers); my \$ok = main::split_orphans(); \$main::OUT = join('|', map { join(' ', \@\$_) } [\@main::USERS], [\@main::DOMAINS], [\@main::DOCS], [\@main::VERS], [\@main::ORPH_U], [\@main::ORPH_D], [\@main::ORPH_DOC], [\@main::ORPH_V]); \$ok",
            vars  => { FINDINGS_FILE => ff(), OUT => '', LZS => $fx->repo . '/tools/lazysite-cli.pl', %{ $o{vars} // {} } },
            outvars => ['OUT'],
            setup => sub { $_[0]->cli_stub( sites => $registered, rc => $rc, err => $o{err} ) },
        );
    };
    my $r = $fx->parity( 'one registered, two orphans', $run->( "b.test\n", 0 ) );
    is( $r->{perl}{vars}{OUT}, 'b|b.test|/h/b/public_html|2.0|a c|a.test c.test|/h/a/public_html /h/c/public_html|1.0 3.0', 'the registered site is kept, the others are orphans' );
    like( $r->{perl}{files}{'findings.tsv'}, qr/\Afile 06\d\d\na\.test\torphaned \(on the lazysite template, no registered site\) - its site was deleted and its web domain was not; change the domain's web template in Hestia \(v-change-web-domain-tpl USER DOMAIN default\) or delete the domain \(v-delete-web-domain USER DOMAIN\)\. This rollout changes neither\nc\.test\torphaned/, 'one finding each, with the Hestia remedy' );
    $r = $fx->parity( 'all registered', $run->( "a.test\nb.test\nc.test\n", 0 ) );
    is( $r->{perl}{vars}{OUT}, 'a b c|a.test b.test c.test|/h/a/public_html /h/b/public_html /h/c/public_html|1.0 2.0 3.0||||', 'no orphan' );
    $r = $fx->parity( 'a readable registry with no entry decides nothing', $run->( '', 0 ) );
    is( $r->{perl}{vars}{OUT}, 'a b c|a.test b.test c.test|/h/a/public_html /h/b/public_html /h/c/public_html|1.0 2.0 3.0||||', 'no domain is an orphan' );
    is( $r->{perl}{rc}, 0, 'success' );
    $r = $fx->parity( 'no findings file: no finding', $run->( "b.test\n", 0, vars => { FINDINGS_FILE => '' } ) );
    ok( !exists $r->{perl}{files}{'findings.tsv'}, 'none written' );
    $r = $fx->parity( 'the registry cannot be read: the run ends, before anything is installed', $run->( '', 1, err => "cannot read the site registry /x: not a directory\n" ) );
    is( $r->{perl}{rc}, 1, 'exit 1' );
    like( $r->{perl}{err}, qr/\Alazysite-hestia-domain rollout: the site registry cannot be read, so no domain can be told from an orphan - nothing was installed:\n    cannot read the site registry \/x: not a directory\n\z/, 'named, with the cause indented' );
    is( $r->{perl}{out}, '', 'and nothing printed' );
};
done_testing();

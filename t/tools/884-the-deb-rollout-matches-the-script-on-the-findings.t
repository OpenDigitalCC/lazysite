#!/usr/bin/perl
#
# n960 / SM1540 step 3 (ruling 358): THE DEB'S ROLLOUT DOES WHAT THE UPDATER DOES, THE FINDINGS.
#
# What the rollout collects while it runs and reports at the end - the captured run of one
# command, the findings it keeps, the sort of them into the deploy's findings and each site's
# standing check warnings, the report, the record of the last rollout each site keeps, the repair's
# settling of a site, the front end's exposure and its rebuild - run here as the shell function of
# lazysite-hestia-update-all.sh and the Perl sub of the same name in lazysite-hestia-domain against
# one fixture (t/lib/DeployParity.pm, `rollout => 1`): the same files, calls, lines, status and
# globals for each branch the function has.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Path ();
use DeployParity qw(spit slurp says captured);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new( rollout => 1 );
my $ME = scalar getpwuid($>);

# The findings file the functions collect into, in the fixture (the harness removes the one the
# script makes for itself).
sub ff { return $fx->path('findings.tsv') }

# A command that ends with a status: the shell's own, and the Perl expression that exits the same
# way.
sub status_cmd {
    my ( $sh, $pl ) = @_;
    return ( shell => $sh, perl => "exit( $pl )" );
}

sub vhost_dir { my $s = shift; return $s->path('home/siteuser/conf/web/example.test') }

# What a file of the run held, without the line that says its mode ('' for no such file).
sub body {
    my ( $r, $path ) = @_;
    my $f = $r->{perl}{files}{$path};
    return '' unless defined $f;
    $f =~ s/\Afile \d{4}\n//;
    return $f;
}
my $HEAD = "# lazysite rollout record: the check findings seen at the last rollout (SM1457)\n";

subtest 'as_owner: a command as the site\'s own user' => sub {
    my $r = $fx->parity( 'another user: sudo -n -u USER', status_cmd( q{as_owner siteuser sh -c 'echo hi; exit 0'}, q{main::as_owner('siteuser', 'sh', '-c', 'echo hi; exit 0')} ) );
    is( $r->{perl}{out}, "hi\n", 'it ran' );
    like( $r->{perl}{calls}, qr/^sudo -n -u siteuser sh -c echo hi; exit 0\n\z/, 'through sudo, without a password prompt' );
    $r = $fx->parity( 'its status is the command\'s', status_cmd( q{as_owner siteuser sh -c 'exit 3'}, q{main::as_owner('siteuser', 'sh', '-c', 'exit 3')} ) );
    is( $r->{perl}{rc}, 3, 'three' );
    $r = $fx->parity( 'the user it already is: no sudo', status_cmd( qq{as_owner '$ME' sh -c 'echo me'}, qq{main::as_owner('$ME', 'sh', '-c', 'echo me')} ) );
    is( $r->{perl}{out},   "me\n", 'it ran' );
    is( $r->{perl}{calls}, '',     'and nothing called sudo' );
    $r = $fx->parity( 'a command that is not there', status_cmd( q{as_owner siteuser no-such-command-here}, q{main::as_owner('siteuser', 'no-such-command-here')} ) );
    is( $r->{perl}{rc}, 127, 'is 127, as a shell sees it' );
};

# split_findings WORKDIR: the findings file, the paths file (site<TAB>record<TAB>write), and the
# record each site has. %o: lines (PRIV stands for a private directory the test makes), sites
# ([ domain, record text or undef, write ]).
sub split_run {
    my (%o) = @_;
    my $work = $fx->path('work');
    return (
        shell => "split_findings '$work'",
        perl  => "exit( main::split_findings('$work') ? 0 : 1 )",
        vars  => { FINDINGS_FILE => ff() },
        setup => sub {
            my $x    = shift;
            my $priv = $x->path('priv');
            File::Path::make_path( $work, $priv );
            spit( ff(), join( '', map { ( s/PRIV/$priv/gr ) . "\n" } @{ $o{lines} } ) );
            my @pl;
            for my $s ( @{ $o{sites} } ) {
                my ( $d, $record, $write ) = @$s;
                File::Path::make_path( $x->path("home/$d/public_html/lazysite") );
                my $rp = $x->path("home/$d/public_html/lazysite/.rollout-check-findings");
                spit( $rp, $record ) if defined $record;
                push @pl, join( "\t", $d, $rp, $write ? 1 : '' );
            }
            spit( "$work/paths", join( '', map {"$_\n"} @pl ) );
        },
    );
}

subtest 'split_findings: the deploy\'s findings, each site\'s check findings against its record' => sub {
    my @lines = (
        "a.test\t[ warn ] a deploy step's own finding",
        "a.test\t[ warn ] a deploy step's own finding",
        "check a.test\t[ warn ] the check says one thing",
        "check a.test\t[ warn ] the check says another",
        "check b.test\t[ warn ] the check says one thing",
        "[2026-10-22 10:00:01] stray line with no tab",
        "c.test\t[2026-10-22 10:00:02] [ERROR] stamped, and the stamp dropped",
    );
    my $sites = sub { return [ [ 'a.test', @_[ 0, 1 ] ], [ 'b.test', @_[ 2, 3 ] ], [ 'c.test', undef, 0 ] ] };

    my $r = $fx->parity( 'a first rollout: no record, so every check warning is standing', split_run( lines => \@lines, sites => $sites->( undef, 1, undef, 1 ) ) );
    like( $r->{perl}{files}{'work/stats'}, qr/\Afile 06\d\d\n3 2 2\n\z/, 'three standing, on two sites, two with no record' ) or diag $r->{perl}{files}{'work/stats'};
    like( $r->{perl}{files}{'work/reported.tsv'}, qr/\Afile 06\d\d\na\.test\t\[ warn \] a deploy step's own finding\nc\.test\t\[ERROR\] stamped, and the stamp dropped\n\z/, 'only the deploy\'s findings are reported' );
    like( $r->{perl}{files}{'work/all.txt'}, qr/^a\.test\tdeploy\t.*\na\.test\tstanding\t\[ warn \] the check says another\n/m, 'every line is in the full list' );
    like( $r->{perl}{files}{'work/rec/a.test'}, qr/\Afile 06\d\d\n\Q$HEAD\E\[ warn \] the check says another\n\[ warn \] the check says one thing\n\z/, 'the record to write is sorted, one per line, with its header' );
    ok( !exists $r->{perl}{files}{'work/rec/c.test'}, 'a site not asked to write gets none' );

    my $rec = $HEAD . "[ warn ] the check says one thing\n";
    $r = $fx->parity( 'a site with a record: what it holds is standing, what is new is reported', split_run( lines => \@lines, sites => $sites->( $rec, 1, $rec, 0 ) ) );
    like( $r->{perl}{files}{'work/stats'}, qr/\Afile 06\d\d\n2 2 0\n\z/, 'two standing, none without a record' ) or diag $r->{perl}{files}{'work/stats'};
    like( $r->{perl}{files}{'work/reported.tsv'}, qr/^check a\.test\t\[ warn \] the check says another$/m, 'the new one is a finding of its own' );

    $r = $fx->parity( 'a damaged record (no header): said, with the remedy, and every finding shown', split_run( lines => \@lines, sites => $sites->( "no header here\n", 1, undef, 0 ) ) );
    like( $r->{perl}{files}{'work/reported.tsv'}, qr/^a\.test\tthe rollout's record of this site's check findings is damaged \(\S+ does not start with its header line\) - its check findings are shown in full this time; remove the file and the next rollout starts a new baseline$/m, 'named' );

    $r = $fx->parity( 'no findings at all', split_run( lines => [], sites => $sites->( undef, 0, undef, 0 ) ) );
    like( $r->{perl}{files}{'work/stats'},        qr/\Afile 06\d\d\n0 0 0\n\z/, 'nothing' );
    like( $r->{perl}{files}{'work/reported.tsv'}, qr/\Afile 06\d\d\n\z/,        'an empty report' );
};

subtest 'split_findings: one cause is one finding, a site\'s own content warnings are one line, the unknown stays' => sub {
    my $denied = sub { my $what = shift; return "check site06.example\t[ warn ] $what could not read 1 directory as $ME: PRIV (Permission denied) - nothing below it was looked at, so this result covers the rest of the site only" };
    my @lines  = (
        "site06.example\tADDRESS PROFILES: could not read 1 directory as $ME: PRIV (Permission denied) - so it could not check that directory",
        "site06.example\tEXTENSIONS: could not move PRIV/ext to PRIV/ext.d (Permission denied) - nothing reads it there",
        ( map { $denied->($_) } ( 'the db: template check', 'the form-pattern check' ) ),
        ( map {"check site0$_.example\t[ warn ] $_ public page(s) have no description: /a, /b"} 6 .. 8 ),
        "check site07.example\t[ warn ] this site has an account called \"manager\" - the shared role account is not a person",
        "check site09.example\t[ warn ] the app names no icons (app_icon_192), so the manifest has none",
        "site10.example\t[ warn ] ROUTING CHECK SKIPPED: the site root did not answer",
        "check site11.example\t[ warn ] the last content history commit failed: nothing to commit",
        "check site12.example\t[ warn ] the flux capacitor is out of true",
    );
    my @names = map { sprintf 'site%02d.example', $_ } 6 .. 12;
    my $r     = $fx->parity( 'the dozen-site fixture', split_run( lines => \@lines, sites => [ map { [ $_, $HEAD, 1 ] } @names ] ) );
    my $out   = $r->{perl}{files}{'work/reported.tsv'};
    my @rep   = grep {length} split /\n/, $out;
    like( $out, qr/^site06\.example\t\S+ is owned by \Q$ME\E and the upgrade could not read or move under it \(Permission denied\) - run the upgrade again as root or as \Q$ME\E; checks that could not look: .*address profiles/m, 'the directory, once, with the checks that could not look' ) or diag $out;
    unlike( $out, qr/have no description|account called|names no icons/, 'no content warning is a finding' );
    like( $out, qr/flux capacitor/,                'an unknown message stays' );
    like( $out, qr/ROUTING CHECK SKIPPED/,         'a root that did not answer stays' );
    like( $out, qr/content history commit failed/, 'a content history failure stays' );
    like( $r->{perl}{files}{'work/content'}, qr/\Afile 06\d\d\nsite06\.example\nsite07\.example\nsite08\.example\nsite09\.example\n\z/, 'the sites with content warnings' ) or diag $r->{perl}{files}{'work/content'};
    cmp_ok( scalar @rep, '<=', 6, 'and the report is short' );
};

# report_findings: a rollout's findings as the report prints them, over the fixture t/tools/770
# holds - a dozen sites, each with the record an earlier rollout left.
my @FLEET = map { sprintf 'site%02d.example', $_ } 1 .. 12;
sub report_run {
    my ( $lines, %o ) = @_;
    my @docs = map { $fx->path("home/$_/public_html") } @FLEET;
    my $sh   = join '; ', 'DOMAINS=( ' . join( ' ', @FLEET ) . ' )', 'DOCS=( ' . join( ' ', @docs ) . ' )', 'USERS=( ' . join( ' ', ('siteuser') x @FLEET ) . ' )',
        'declare -A RECORD_OK=(); for d in "${DOMAINS[@]}"; do RECORD_OK[$d]=1; done', ( $o{pre_sh} // () );
    my $pl   = join '; ', '@main::DOMAINS = qw(' . join( ' ', @FLEET ) . ')', '@main::DOCS = qw(' . join( ' ', @docs ) . ')', '@main::USERS = (' . join( ', ', ("'siteuser'") x @FLEET ) . ')',
        '%main::RECORD_OK = map { $_ => 1 } @main::DOMAINS', ( $o{pre_pl} // () );
    return (
        fn       => 'report_findings',
        pre_shell => $sh,
        pre_perl  => $pl,
        vars     => { FINDINGS_FILE => ff(), FINDINGS_FULL => $fx->path('full.txt'), VERBOSE => $o{verbose} // 0, ROLLOUT_RECORD => '.rollout-check-findings', LZS => '/x/lazysite-cli.pl', %{ $o{vars} // {} } },
        setup    => sub {
            my $x = shift;
            my $priv = $x->path('priv');
            File::Path::make_path($priv);
            for my $d (@FLEET) {
                File::Path::make_path( $x->path("home/$d/public_html/lazysite") );
                spit( $x->path("home/$d/public_html/lazysite/.rollout-check-findings"), $HEAD ) unless $o{no_records};
            }
            spit( ff(), join( '', map { ( s/PRIV/$priv/gr ) . "\n" } @$lines ) );
        },
    );
}
my $TALLY = 'probe could not run: the check gave no probe verdict (exit 0): %d ok, %d warning(s), 0 failure(s)';
my @REPORT = (
    ( map { my $i = $_; "site0$i.example\t" . sprintf( $TALLY, 60 + $i, $i ) } 1 .. 3 ),
    "site04.example\ta file the engine refuses is still being served to anonymous visitors: .pdf, .txt served, .png, .dat refused",
    "site05.example\ta file the engine refuses is still being served to anonymous visitors: .txt, .pdf served, .dat, .png refused",
    "site06.example\tADDRESS PROFILES: could not read 1 directory as $ME: PRIV (Permission denied) - so it could not check that directory",
    ( map {"check site0$_.example\t[ warn ] $_ public page(s) have no description: /a, /b"} 6 .. 8 ),
    "check site09.example\t[ warn ] the app names no icons (app_icon_192), so the manifest has none",
    "site10.example\t[ warn ] ROUTING CHECK SKIPPED: the site root did not answer",
    "check site12.example\t[ warn ] the flux capacitor is out of true",
);

subtest 'report_findings: the deploy\'s findings once, one line for what stands, one for the sites\' own content' => sub {
    my $r = $fx->parity( 'a rollout over twelve sites', report_run( \@REPORT ) );
    my $out = $r->{perl}{out};
    like( $out, qr/^==> findings \(one line per distinct message, with the sites it affects\)$/m, 'the heading' );
    like( $out, qr/^\s*\[3\] probe could not run: the check gave no probe verdict \(exit 0\): N ok, N warning\(s\), N failure\(s\)$/m, 'a number in a count clause is not the message' );
    like( $out, qr/^  4 sites have content warnings - .+ check --domain DOMAIN shows each: site06\.example, site07\.example, site08\.example, site09\.example \(full list: \S+\/full\.txt\)$/m, 'the content warnings are one line' ) or diag $out;
    like( $out, qr/flux capacitor/, 'an unknown message is listed' );
    like( $r->{perl}{files}{'full.txt'} // '', qr/^site07\.example\tchanged\t\[ warn \] 7 public page\(s\) have no description/m, 'the full list holds every line' );
    like( $r->{perl}{files}{'home/site01.example/public_html/lazysite/.rollout-check-findings'}, qr/\Afile 06\d\d\n\Q$HEAD\E/, 'each site\'s record is written as its user (the record keeps its header)' );

    $r = $fx->parity( 'no earlier record: every check warning stands, and the line says so', report_run( \@REPORT, no_records => 1 ) );
    like( $r->{perl}{out}, qr/\d+ standing check warnings? on \d+ sites? - unchanged since the last rollout; full list: \S+\/full\.txt \(\d+ sites? with no earlier rollout record: counted as standing\)/, 'one count, and the sites without a record' ) or diag $r->{perl}{out};

    $r = $fx->parity( '--verbose: every line, no summary', report_run( \@REPORT, verbose => 1 ) );
    like( $r->{perl}{out}, qr/have no description/, 'the content warnings are listed' );
    unlike( $r->{perl}{out}, qr/have content warnings|standing check warning/, 'and nothing is summarised' );

    $r = $fx->parity( 'no findings file: silent', report_run( \@REPORT, vars => { FINDINGS_FILE => '' } ) );
    is( $r->{perl}{out}, '', 'nothing' );

    $r = $fx->parity( 'no findings: no heading, no line', report_run( [] ) );
    is( $r->{perl}{out}, '', 'nothing printed over an empty list' );

    $r = $fx->parity( 'where the full list goes when none is named', report_run( \@REPORT, vars => { FINDINGS_FULL => '' } ) );
    like( $r->{perl}{out}, qr/full list: \S+\/out\/lazysite-rollout-findings-\d{14}-\d+\.txt/, 'the findings directory, the stamp and the process' );
};

subtest 'report_findings: a record that cannot be written is a finding with its remedy' => sub {
    my %o   = report_run( \@REPORT );
    my $set = $o{setup};
    $o{setup} = sub { $set->(@_); chmod 0555, $_[0]->path('home/site01.example/public_html/lazysite') };
    my $r = $fx->parity( 'the engine tree of one site is not writable', %o );
    chmod 0755, $fx->path('home/site01.example/public_html/lazysite');
    like( $r->{perl}{out}, qr/the rollout could not write its record of this site's check findings to \S+\/site01\.example\/public_html\/lazysite\/\.rollout-check-findings \(.*Permission denied\) - until it can, every warning is counted as standing again; make that directory writable by siteuser, or run the upgrade again as root or as siteuser/, 'named, with the way out' ) or diag $r->{perl}{out};
};

# record_xff_exposure: the exposure goes among the findings, or is printed with no findings file.
subtest 'record_xff_exposure: an exposure is a finding, and says it was one' => sub {
    my $mark = "# lazysite-template-rev: PROXY\n";
    my $set  = sub {
        my ( $nginx, $conf ) = @_;
        return sub {
            my $x = shift;
            my $d = vhost_dir($x);
            File::Path::remove_tree($d);
            File::Path::make_path($d);
            spit( "$d/nginx.conf", $nginx ) if defined $nginx;
            spit( $x->lz . '/lazysite.conf', $conf ) if defined $conf;
        };
    };
    my $pass = $mark . "    proxy_set_header X-Forwarded-For \$http_x_forwarded_for;\n";
    my %v    = ( DO_REBUILD_EXPOSED => 0, LZS => '/rel/tools/lazysite-cli.pl', FINDINGS_FILE => ff() );
    my $ask  = sub { return ( fn => 'record_xff_exposure', args => [ 'siteuser', 'example.test', $fx->doc ], vars => { %v, %{ $_[0] // {} } }, setup => $_[1] ) };
    my $r    = $fx->parity( 'an exposed site: one line among the findings', $ask->( undef, $set->( $pass, "update_channel: stable\n" ) ) );
    is( $r->{perl}{rc}, 0, 'the caller is told it was one' );
    like( $r->{perl}{files}{'findings.tsv'}, qr/\Afile 06\d\d\nexample\.test\tFAILURE: the front end passes the client's X-Forwarded-For through, so trusted_proxies lets any visitor choose their address/, 'a finding for the domain' );
    is( $r->{perl}{out}, '', 'nothing printed' );
    $r = $fx->parity( 'with no findings file: it is printed', $ask->( { FINDINGS_FILE => '' }, $set->( $pass, "update_channel: stable\n" ) ) );
    like( $r->{perl}{out}, qr/\AFAILURE: example\.test: the front end passes/, 'the line' );
    is( $r->{perl}{rc}, 0, 'the caller is told it was one' );
    $r = $fx->parity( 'not exposed: nothing, and the caller is told so', $ask->( undef, $set->( $pass, "trusted_proxies: none\n" ) ) );
    is( $r->{perl}{rc}, 1, 'status 1' );
    ok( !exists $r->{perl}{files}{'findings.tsv'} || $r->{perl}{files}{'findings.tsv'} =~ /\Afile 06\d\d\n\z/, 'no finding' );
    is( $r->{perl}{out}, '', 'nothing printed' );
};

# rebuild_exposed: v-rebuild-web-domain for the in-scope sites that are exposed, and no other.
subtest 'rebuild_exposed: only the exposed vhosts are rebuilt' => sub {
    my $mark = "# lazysite-template-rev: PROXY\n";
    my $pass = $mark . "    proxy_set_header X-Forwarded-For \$http_x_forwarded_for;\n";
    my $good = $mark . "    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;\n";
    my @sites = ( [ 'bad.test', $pass, "update_channel: edge\n" ], [ 'trusting-none.test', $pass, "trusted_proxies: none\n" ], [ 'good.test', $good, "update_channel: edge\n" ], [ 'worse.test', $pass, "trusted_proxies: 10.0.0.0/8\n" ] );
    my $run = sub {
        my (%o) = @_;
        my @docs = map { $fx->path("home/siteuser/web/$_->[0]/public_html") } @sites;
        my @names = map { $_->[0] } @sites;
        return (
            shell     => 'DOMAINS=( ' . join( ' ', @names ) . ' ); USERS=( ' . join( ' ', ('siteuser') x @names ) . ' ); DOCS=( ' . join( ' ', @docs ) . " ); rebuild_exposed; _rc=\$?; AUTO=\"\${AUTO_REBUILT[*]:-}\"; (exit \$_rc)",
            perl      => '@main::DOMAINS = qw(' . join( ' ', @names ) . '); @main::USERS = (' . join( ', ', ("'siteuser'") x @names ) . '); @main::DOCS = qw(' . join( ' ', @docs ) . '); my $ok = main::rebuild_exposed(); $main::AUTO = join(" ", @main::AUTO_REBUILT); $ok',
            vars      => { FINDINGS_FILE => ff(), DO_REBUILD_EXPOSED => 1, LZS => '/rel/tools/lazysite-cli.pl', AUTO => '' },
            outvars   => ['AUTO'],
            setup     => sub {
                my $x = shift;
                for my $s (@sites) {
                    my ( $d, $nginx, $conf ) = @$s;
                    my $v = $x->path("home/siteuser/conf/web/$d");
                    File::Path::make_path( $v, $x->path("home/siteuser/web/$d/public_html/lazysite") );
                    spit( "$v/nginx.conf", $nginx );
                    spit( $x->path("home/siteuser/web/$d/public_html/lazysite/lazysite.conf"), $conf );
                }
                $x->flag('refuse-rebuild') if $o{refuse};
            },
        );
    };
    my $r = $fx->parity( 'the exposed sites are rebuilt, one each', $run->() );
    is( $r->{perl}{vars}{AUTO}, 'bad.test worse.test', 'the two that trust forwarded addresses behind a passing front end' );
    like( $r->{perl}{out}, qr/\A    auto-rebuilt: bad\.test \(its front end passed the client's X-Forwarded-For through; the deploy and the repair follow\)\n    auto-rebuilt: worse\.test /, 'each is logged' );
    is( join( "\n", grep {/^v-rebuild/} split /\n/, $r->{perl}{calls} ), "v-rebuild-web-domain siteuser bad.test\nv-rebuild-web-domain siteuser worse.test", 'and Hestia was asked for those two' );
    like( $r->{perl}{files}{'findings.tsv'}, qr/^bad\.test\tNOTE: auto-rebuilt by --rebuild-exposed: /m, 'a note among the findings' );
    $r = $fx->parity( 'Hestia refuses the rebuild: said, and not counted', $run->( refuse => 1 ) );
    is( $r->{perl}{vars}{AUTO}, '', 'none rebuilt' );
    like( $r->{perl}{err}, qr/^    REBUILD FAILED: bad\.test \(user siteuser\) - still exposed; the deploy will still run$/m, 'named on stderr' );
};

subtest 'xff_summary_line: the line for the sites a front end exposes' => sub {
    my $r = $fx->parity( 'two', fn => 'xff_summary_line', args => [2] );
    like( $r->{perl}{out}, qr/\A  vhost:  2 site\(s\) FAILURE: a front end that passes the client's X-Forwarded-For through trusts it by default \(trusted_proxies is not "none"\) - any visitor can choose their address \(see findings\)\n\z/, 'the line' );
    $r = $fx->parity( 'none: silent', fn => 'xff_summary_line', args => [0] );
    is( $r->{perl}{out}, '', 'nothing' );
    $r = $fx->parity( 'no argument: silent', fn => 'xff_summary_line' );
    is( $r->{perl}{out}, '', 'nothing' );
};

# collect_findings LABEL OUTPUT.
subtest 'collect_findings: the lines of a run that look like findings, tagged by their source' => sub {
    my $run = sub {
        my ( $label, $out, %v ) = @_;
        return ( fn => 'collect_findings', args => [ $label, $out ], vars => { FINDINGS_FILE => ff(), %v } );
    };
    my $text = join "\n", 'installing', 'WARN: a thing is off', '  [ warn ] indented marker', 'prose that says it cannot, or is missing, something', 'ERROR: could not write /x', 'a file is not writable here', 'open: Permission denied', 'it was refused', 'an unfinished sentence ending in FAIL', 'FAILED to start', 'CRITICAL: x', 'the thing EXPOSED: yes', 'warning: lower case is not a marker', '';
    my $r = $fx->parity( 'a deploy\'s own lines: labelled with the site', $run->( 'a.test', $text ) );
    is( body( $r, 'findings.tsv' ), join( '', map {"a.test\t$_\n"} ( 'WARN: a thing is off', '[ warn ] indented marker', 'ERROR: could not write /x', 'a file is not writable here', 'open: Permission denied', 'it was refused', 'FAILED to start', 'CRITICAL: x', 'the thing EXPOSED: yes' ) ), 'those that match, trimmed' ) or diag $r->{perl}{files}{'findings.tsv'};
    $r = $fx->parity( 'the repair phase: the check\'s lines', $run->( 'repair a.test', "ok\n[ warn ] one\n" ) );
    like( $r->{perl}{files}{'findings.tsv'}, qr/\Afile 06\d\d\ncheck a\.test\t\[ warn \] one\n\z/, 'labelled check SITE' );
    $r = $fx->parity( 'the probe phase', $run->( 'probe a.test', "[ warn ] two\n" ) );
    like( $r->{perl}{files}{'findings.tsv'}, qr/\Afile 06\d\d\ncheck a\.test\t\[ warn \] two\n\z/, 'the same' );
    my $deploy = join "\n", 'WARN: before the heading', '==> verifying install (permissions + health, auto-repair)', '[ warn ] after it, the checks', '[ warn ] ROUTING CHECK SKIPPED: the site root did not answer', '[ FAIL ] ERROR: a check failure', '[ warn ] and its next line', '';
    $r = $fx->parity( 'a deploy\'s final check, after the heading it introduces it with', $run->( 'b.test', $deploy ) );
    is( body( $r, 'findings.tsv' ), "b.test\tWARN: before the heading\ncheck b.test\t[ warn ] after it, the checks\nb.test\t[ warn ] ROUTING CHECK SKIPPED: the site root did not answer\nb.test\t[ FAIL ] ERROR: a check failure\ncheck b.test\t[ warn ] and its next line\n", 'the check\'s lines after it, and the two designated markers the deploy\'s whatever printed them' ) or diag $r->{perl}{files}{'findings.tsv'};
    $r = $fx->parity( 'no findings file: the lines are printed with the label', $run->( 'a.test', $text, FINDINGS_FILE => '' ) );
    like( $r->{perl}{out}, qr/\A  \[a\.test\] WARN: a thing is off\n  \[a\.test\]   \[ warn \] indented marker\n/, 'untrimmed, tagged' );
    $r = $fx->parity( 'nothing in it', $run->( 'a.test', '' ) );
    is( body( $r, 'findings.tsv' ), '', 'nothing written' );
};

# settle_after_repair INDEX: the repair left no failure, so the deploy's NOT SERVICEABLE is not the verdict.
subtest 'settle_after_repair: a site the repair passes is updated, whatever its deploy\'s check said' => sub {
    my $run = sub {
        my ( $i, %v ) = @_;
        return (
            shell => "ok=3; DOMAINS=( a.test b.test c.test ); RESULTS=( updated 'NOT SERVICEABLE' 'FAILED (status 6)' ); UNSERVICEABLE=( b.test d.test ); settle_after_repair $i; _rc=\$?; OUT=\"\$ok|\${RESULTS[*]}|\${UNSERVICEABLE[*]:-}\"; (exit \$_rc)",
            perl  => "\@main::DOMAINS = qw(a.test b.test c.test); \@main::RESULTS = ('updated', 'NOT SERVICEABLE', 'FAILED (status 6)'); \@main::UNSERVICEABLE = qw(b.test d.test); \$main::OK = 3; my \$r = main::settle_after_repair($i); \$main::OUT = \"\$main::OK|\@main::RESULTS|\@main::UNSERVICEABLE\"; \$r",
            vars  => { FINDINGS_FILE => ff(), OUT => '', %v },
            outvars => ['OUT'],
        );
    };
    my $r = $fx->parity( 'a NOT SERVICEABLE site: updated (repaired), counted, taken off the list, with a finding', $run->(1) );
    is( $r->{perl}{vars}{OUT}, '4|updated updated (repaired) FAILED (status 6)|d.test', 'the list, the count, the result' );
    like( $r->{perl}{files}{'findings.tsv'}, qr/\Afile 06\d\d\nb\.test\tNOTE: the deploy's final check named a failure \(its output is above\) and the repair after it left none - the site is serviceable\n\z/, 'and a note' );
    $r = $fx->parity( 'a site that was updated: nothing changes', $run->(0) );
    is( $r->{perl}{vars}{OUT}, '3|updated NOT SERVICEABLE FAILED (status 6)|b.test d.test', 'as it was' );
    $r = $fx->parity( 'a site that failed: nothing changes', $run->(2) );
    is( $r->{perl}{vars}{OUT}, '3|updated NOT SERVICEABLE FAILED (status 6)|b.test d.test', 'as it was' );
    $r = $fx->parity( 'no findings file: no note', $run->( 1, FINDINGS_FILE => '' ) );
    ok( !exists $r->{perl}{files}{'findings.tsv'}, 'none written' );
};

# run_quiet LABEL COMMAND...
subtest 'run_quiet: a command\'s output is kept, its findings collected, a failure printed whole' => sub {
    my $run = sub {
        my ( $script, %v ) = @_;
        my $q = $script =~ s/'/'\\''/gr;
        return ( shell => "run_quiet lbl.test sh -c '$q'", perl => "exit( main::run_quiet('lbl.test', 'sh', '-c', '" . ( $script =~ s/'/\\'/gr ) . "') )", vars => { FINDINGS_FILE => ff(), VERBOSE => 0, %v } );
    };
    my $r = $fx->parity( 'success: only the findings, collected', $run->( 'echo fine; echo "WARN: x"; echo "cannot find y"; exit 0' ) );
    is( $r->{perl}{out}, '', 'nothing printed' );
    is( body( $r, 'findings.tsv' ), "lbl.test\tWARN: x\n", 'the finding' );
    is( $r->{perl}{rc}, 0, 'status 0' );
    $r = $fx->parity( 'failure: everything, and the status', $run->( 'echo out; echo "err line" >&2; exit 3' ) );
    is( $r->{perl}{out}, "\n--- lbl.test: FAILED (status 3), full output ---\nout\nerr line\n--- end lbl.test ---\n", 'the whole output, stderr with it' );
    is( $r->{perl}{rc}, 3, 'status 3' );
    is( body( $r, 'findings.tsv' ), '', 'and collects nothing' );
    $r = $fx->parity( 'a failure with no output', $run->('exit 2') );
    is( $r->{perl}{out}, "\n--- lbl.test: FAILED (status 2), full output ---\n\n--- end lbl.test ---\n", 'an empty line between' );
    $r = $fx->parity( '--verbose: the command runs as it is', $run->( 'echo seen; echo "WARN: y"; exit 4', VERBOSE => 1 ) );
    is( $r->{perl}{out}, "seen\nWARN: y\n", 'its output, as it came' );
    is( $r->{perl}{rc}, 4, 'its status' );
    ok( !exists $r->{perl}{files}{'findings.tsv'}, 'nothing collected' );
    $r = $fx->parity( 'a command that is not there: 127, printed whole', ( shell => 'run_quiet lbl.test no-such-command-here', perl => "exit( main::run_quiet('lbl.test', 'no-such-command-here') )", vars => { FINDINGS_FILE => ff(), VERBOSE => 0 },
        diffs => { out => [ [ qr{^\S+update-all\.sh: line \d+: no-such-command-here: command not found\n}m, "\n", 'bash names the script and line of a missing command (the line is the captured output); the tool captures nothing for it' ] ] } ) );
    is( $r->{perl}{rc}, 127, 'status 127' );
};
done_testing();

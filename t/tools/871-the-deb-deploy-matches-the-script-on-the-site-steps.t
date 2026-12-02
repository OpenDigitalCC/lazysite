#!/usr/bin/perl
#
# n958 / SM1540 step 2 (ruling 358): THE DEB'S DEPLOY DOES WHAT THE SCRIPT DOES, STEP BY STEP.
#
# `lazysite-hestia-domain deploy` is a port of installers/hestia/lazysite-hestia-deploy.sh.
# Each shell function that is not part of the FastCGI pool (that is t/tools/872 and after) is
# run here, with the Perl sub of the same name, against one fixture (t/lib/DeployParity.pm):
# the files left, the host commands called and their order, stdout, stderr, the exit status
# and the globals set must be the same, for each branch the function has. Where the deb must
# differ the test says so in a named, declared difference.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp says captured);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new;

# A function that answers on stdout is a Perl sub that returns the value (`says`, see the harness).

subtest 'lazysite_dir: the engine tree is <docroot>-lazysite once moved out, <docroot>/lazysite before' => sub {
    my $doc = $fx->doc;
    my $r = $fx->parity( 'a site whose engine tree is inside the docroot', says( 'lazysite_dir', $doc ) );
    is( $r->{perl}{out}, "$doc/lazysite\n", 'it says <docroot>/lazysite' );

    $r = $fx->parity( 'a site whose engine tree has moved out of it (SM293)', says( 'lazysite_dir', $doc ),
        setup => sub { spit( "$doc-lazysite/lazysite.conf", "x\n" ) } );
    is( $r->{perl}{out}, "$doc-lazysite\n", 'it says <docroot>-lazysite' );

    $r = $fx->parity( 'trailing slashes are dropped first', says( 'lazysite_dir', "$doc///" ),
        setup => sub { spit( "$doc-lazysite/lazysite.conf", "x\n" ) } );
    is( $r->{perl}{out}, "$doc-lazysite\n", 'and the moved tree is still found' );
    $r = $fx->parity( 'a trailing slash on a site that has not moved', says( 'lazysite_dir', "$doc/" ) );
    is( $r->{perl}{out}, "$doc/lazysite\n", 'gives no double slash' );
};

subtest 'check_hestia_user: a name Hestia does not hold is refused, exit 2, before anything is touched' => sub {
    my $r = $fx->parity( 'a Hestia user', fn => 'check_hestia_user' );
    is( $r->{perl}{rc}, 0, 'passes' );
    is( $r->{perl}{calls}, "v-list-user siteuser\n", 'having asked Hestia, and only that' );
    is( $r->{perl}{out} . $r->{perl}{err}, '', 'silently (the answer is thrown away)' );

    $r = $fx->parity( 'a name Hestia refuses', fn => 'check_hestia_user', setup => sub { $_[0]->flag('refuse-v-list-user') } );
    is( $r->{perl}{rc}, 2, 'exit 2' );
    like( $r->{perl}{err}, qr{^lazysite-hestia-domain deploy: 'siteuser' is not a Hestia user \(\S+/bin/v-list-user refused it\)\n\z}, 'with the one line' );
    is( $r->{perl}{out}, '', 'and nothing on stdout' );
};

# In every run the fixture's template source is the release's installers/hestia, so the
# script's `cp $STAGE/installers/hestia/X` and the tool's `cp $TPL_SRC_DIR/X` name the same
# path; on a host they are /usr/share/lazysite-hestia/templates (the tool) and the unpacked
# tarball (the script).
subtest 'apply_proxy_template: applied when Hestia has the template, named when it does not' => sub {
    my $r = $fx->parity( 'Hestia has lazysite-proxy', fn => 'apply_proxy_template', fixture => { hestia_tpl => 'proxy' } );
    is( $r->{perl}{rc}, 0, 'applies' );
    is( $r->{perl}{calls}, "v-change-web-domain-proxy-tpl siteuser example.test lazysite-proxy\n", 'through v-change-web-domain-proxy-tpl, with the lazysite-proxy template' );
    like( $r->{perl}{out}, qr/^==> applying lazysite-proxy nginx template \(first-time setup\)\n\z/, 'and says so' );

    $r = $fx->parity( 'Hestia has it and refuses to apply it', fn => 'apply_proxy_template', fixture => { hestia_tpl => 'proxy' },
        setup => sub { $_[0]->flag('refuse-proxy-tpl') } );
    is( $r->{perl}{rc}, 0, 'a refusal is not a failure' );
    like( $r->{perl}{out}, qr/^  \(could not apply lazysite-proxy - run: \S+\/v-change-web-domain-proxy-tpl siteuser example\.test lazysite-proxy\)\n\z/m, 'it names the command to run' );

    # Where Hestia lacks the template the two part, by F1 (t/tools/879): the script says it is not
    # installed and names the commands that copy and apply it; the deb copies it in and applies it.
    $fx->reset;
    my $s = $fx->run_shell( fn => 'apply_proxy_template' );
    is( $s->{rc}, 0, 'the script: not a failure' );
    is( $s->{calls}, '', 'nothing is applied' );
    like( $s->{out}, qr/lazysite-proxy is not installed in Hestia/, 'it says so' );
    like( $s->{out}, qr{^      cp \S+/installers/hestia/lazysite-proxy\.tpl \S+/lazysite-proxy\.stpl \S+/data/templates/web/nginx/\n      \S+/v-change-web-domain-proxy-tpl siteuser example\.test lazysite-proxy\n\z}m,
        'and names the command that copies it, then the one that applies it' );
    $fx->reset;
    my $p = $fx->run_perl( fn => 'apply_proxy_template' );
    is( $p->{rc}, 0, 'the tool: not a failure' );
    is( $p->{calls}, "v-change-web-domain-proxy-tpl siteuser example.test lazysite-proxy\n", 'it applies the template' );
    like( $p->{out}, qr{\A    installed: \S+/nginx/lazysite-proxy\.tpl\n    installed: \S+/nginx/lazysite-proxy\.stpl\n==> applying lazysite-proxy nginx template \(first-time setup\)\n\z}, 'having put it into Hestia first' );
};

subtest 'set_site_url: an absolute address is set through install.pl, an existing one is left' => sub {
    my $conf = 'home/siteuser/web/example.test/public_html/lazysite/lazysite.conf';
    my $with = sub { my $c = shift; return ( fixture => { conf => $c } ) };

    my $r = $fx->parity( 'the seeded template is not an address: replaced', fn => 'set_site_url',
        $with->("site_name: T\nsite_url: \${REQUEST_SCHEME}://\${SERVER_NAME}\n") );
    like( $r->{perl}{files}{$conf}, qr{^site_url: https://example\.test$}m, 'with https://DOMAIN' );
    like( $r->{perl}{calls}, qr{^sudo -u siteuser perl \S+/install\.pl --site-url https://example\.test --docroot \S+/public_html$}m, 'by install.pl, as the site user' );
    is( $r->{perl}{out}, "==> setting site_url to https://example.test\n", 'and says so' );

    $r = $fx->parity( 'an absolute site_url is not touched', fn => 'set_site_url', $with->("site_name: T\nsite_url: https://chosen.example\n") );
    like( $r->{perl}{files}{$conf}, qr{^site_url: https://chosen\.example$}m, 'it stays' );
    is( $r->{perl}{out}, "==> site_url is already https://chosen.example - left as it is\n", 'and the run says so' );
    is( $r->{perl}{calls}, '', 'with no host command' );

    $r = $fx->parity( 'an http address counts too', fn => 'set_site_url', $with->("site_url: http://plain.example\n") );
    like( $r->{perl}{out}, qr/already http:\/\/plain\.example/, 'left as it is' );

    $r = $fx->parity( 'no site_url at all: set', fn => 'set_site_url', $with->("site_name: T\n") );
    like( $r->{perl}{files}{$conf}, qr{^site_url: https://example\.test$}m, 'https://DOMAIN' );

    $r = $fx->parity( 'a value that is not an address (a bare host) is replaced', fn => 'set_site_url', $with->("site_url: x.test\n") );
    like( $r->{perl}{files}{$conf}, qr{^site_url: https://example\.test$}m, 'https://DOMAIN' );

    $r = $fx->parity( 'an address with a $ in it is the template, not an address', fn => 'set_site_url', $with->("site_url: https://\${SERVER_NAME}\n") );
    like( $r->{perl}{files}{$conf}, qr{^site_url: https://example\.test$}m, 'replaced' );

    $r = $fx->parity( 'the first site_url line is the one read', fn => 'set_site_url', $with->("site_url:   https://first.example\nsite_url: x\n") );
    like( $r->{perl}{out}, qr/already https:\/\/first\.example - left/, 'blanks after the colon are dropped' );

    $r = $fx->parity( 'a site with no lazysite.conf is skipped, silently', fn => 'set_site_url', fixture => { site => 0 } );
    is( $r->{perl}{rc}, 0, 'success' );
    is( $r->{perl}{out} . $r->{perl}{calls}, '', 'and nothing happens' );

    $r = $fx->parity( 'install.pl refusing is a line naming the command, not a failure', fn => 'set_site_url',
        $with->("site_name: T\n"), vars => { DOC => $fx->R . '/no-such-docroot' } );
    is( $r->{perl}{rc}, 0, 'success' );
    like( $r->{perl}{out}, qr{^  \(could not set site_url - run: sudo -u siteuser perl \S+/install\.pl --site-url https://example\.test --docroot \S+/no-such-docroot\)\n\z}m,
        'the command to run by hand' );
};

subtest 'set_site_channel: the channel is set through install.pl only when one was given' => sub {
    my $conf = 'home/siteuser/web/example.test/public_html/lazysite/lazysite.conf';
    my $r = $fx->parity( 'no --channel: nothing happens', fn => 'set_site_channel' );
    is( $r->{perl}{rc}, 0, 'success' );
    is( $r->{perl}{out} . $r->{perl}{calls}, '', 'silently, with no host command' );
    unlike( $r->{perl}{files}{$conf}, qr/update_channel: (?:edge|beta)/, 'and the conf is as it was' );

    for my $ch (qw(edge beta stable certified)) {
        $r = $fx->parity( "--channel $ch", fn => 'set_site_channel', vars => { CHANNEL => $ch } );
        like( $r->{perl}{files}{$conf}, qr/^update_channel: $ch$/m, "the conf says $ch" );
        is( $r->{perl}{out}, "==> update channel: $ch\n", 'and the run says so' );
        like( $r->{perl}{calls}, qr{^sudo -u siteuser perl \S+/install\.pl --channel $ch --docroot \S+/public_html$}m, 'through install.pl, as the site user' );
    }

    $r = $fx->parity( 'install.pl refusing is a line naming the command', fn => 'set_site_channel',
        vars => { CHANNEL => 'edge', DOC => $fx->R . '/no-such-docroot' } );
    is( $r->{perl}{rc}, 0, 'success' );
    like( $r->{perl}{out}, qr{^  \(could not set the channel - run: sudo -u siteuser perl \S+/install\.pl --channel edge --docroot \S+/no-such-docroot\)\n\z}m, 'the command to run by hand' );
};

subtest 'write_registry: the five-line entry, written once, never over an existing one' => sub {
    my $reg = 'etc/lazysite/sites.d/example.test';
    my %o = ( outvars => [qw(REGISTRY_PATH REGISTRY_NOTE)], fixture => { registry => '' } );
    my $dom = $fx->dom;

    my $r = $fx->parity( 'a new site, channel given', fn => 'write_registry', %o, vars => { CHANNEL => 'stable' } );
    is( $r->{perl}{files}{$reg}, "file 0644\ndocroot=$dom/public_html\ncgibin=$dom/cgi-bin\nowner=siteuser\nchannel=stable\npolicy=manual\n",
        'docroot, cgibin, owner, channel and policy=manual, mode 0644' );
    is( $r->{perl}{vars}{REGISTRY_NOTE}, 'written', 'noted as written' );
    is( $r->{perl}{vars}{REGISTRY_PATH}, $fx->path($reg), 'and its path kept' );
    my ($keys) = DeployParity::slurp( $fx->repo . '/tools/lazysite-cli.pl' ) =~ /qw\((docroot cgibin owner channel policy)\);/;
    is( join( ' ', map { /^(\w+)=/ ? $1 : () } split /\n/, $r->{perl}{files}{$reg} ), $keys, 'in the order of the CLI\'s registry_record' );
    is( $r->{perl}{out} . $r->{perl}{err} . $r->{perl}{calls}, '', 'silently' );

    $r = $fx->parity( 'a new site, no channel: edge', fn => 'write_registry', %o );
    like( $r->{perl}{files}{$reg}, qr/^channel=edge$/m, 'the channel defaults to edge' );

    $r = $fx->parity( 'a site that has an entry', fn => 'write_registry', outvars => [qw(REGISTRY_PATH REGISTRY_NOTE)],
        fixture => { registry => "docroot=/elsewhere\npool=on\n" }, vars => { CHANNEL => 'beta' } );
    is( $r->{perl}{files}{$reg}, "file 0644\ndocroot=/elsewhere\npool=on\n", 'it is not overwritten' ) or diag $r->{perl}{files}{$reg};
    is( $r->{perl}{vars}{REGISTRY_NOTE}, 'already present, left unchanged', 'and the note says so' );

    $r = $fx->parity( 'a registry directory that does not exist is made', fn => 'write_registry', %o,
        setup => sub { rmdir $_[0]->path('etc/lazysite/sites.d') or die "rmdir: $!" } );
    like( $r->{perl}{files}{$reg}, qr/^docroot=/m, 'and the entry written in it' );
    ok( exists $r->{perl}{files}{'etc/lazysite/sites.d/'}, 'the directory exists after' );
};

# setup-sysop mints a random single-use token, so the tool is a stand-in that prints what the
# test scripts (t/lib/DeployParity.pm, users_tool); the call and its arguments are the point.
subtest 'run_setup_sysop: the claim link is a full URL, a site with accounts is told, a failure is named' => sub {
    my %o = ( fn => 'run_setup_sysop', outvars => ['CLAIM_URL'], vars => { SYSOP => 'sjm' } );
    my $say = "Created operator 'sjm'.\nOne-time link (valid 24 hours):\n  /claim?u=sjm&c=abc123def\nDone.\n";

    my $r = $fx->parity( 'a new site: the link is made whole', %o, fixture => { users_tool => { out => $say } } );
    is( $r->{perl}{rc}, 0, 'success' );
    is( $r->{perl}{vars}{CLAIM_URL}, 'https://example.test/claim?u=sjm&c=abc123def', 'CLAIM_URL is https://DOMAIN/claim?...' );
    like( $r->{perl}{out}, qr/\A==> setup-sysop for 'sjm' \(as siteuser\)\nCreated operator 'sjm'\.\n/, 'it says what it is doing, then prints the tool\'s output' );
    like( $r->{perl}{calls}, qr{^sudo -u siteuser perl \S+/tools/lazysite-users\.pl --docroot \S+/public_html setup-sysop --user sjm$}m, 'as the site user' );

    $r = $fx->parity( 'a site that already has accounts', %o, fixture => { users_tool => { out => $say }, users => "someone:x\n" } );
    like( $r->{perl}{out}, qr/\A==> this site already has accounts\. setup-sysop makes 'sjm' an operator here too\n    and issues a new single-use link; if 'sjm' already exists, their password is\n    cleared until they follow it\.\n/,
        'it says what setup-sysop does there' );

    $r = $fx->parity( 'the tool fails', %o, fixture => { users_tool => { out => "partial\n", err => "boom\n", rc => 3 } } );
    is( $r->{perl}{rc}, 1, 'returns failure' );
    is( $r->{perl}{vars}{CLAIM_URL}, '', 'with no link' );
    like( $r->{perl}{err}, qr{^ERROR: setup-sysop for 'sjm' failed \(exit 3\)\. The site is deployed; run it by hand:\n  sudo -u siteuser perl \S+/tools/lazysite-users\.pl --docroot \S+/public_html setup-sysop --user sjm\n\z},
        'and names the command to run by hand, on stderr' );
    like( $r->{perl}{out}, qr/(?:partial\nboom|boom\npartial)\n/, 'the tool\'s own output (stderr too) was printed first, on stdout' );

    $r = $fx->parity( 'the tool succeeds and prints no link', %o, fixture => { users_tool => { out => "nothing to see\n" } } );
    is( $r->{perl}{rc}, 0, 'still success' );
    is( $r->{perl}{vars}{CLAIM_URL}, '', 'with no link' );

    $r = $fx->parity( 'two links: the first is taken', %o, fixture => { users_tool => { out => "a /claim?u=sjm&c=one\nb /claim?u=sjm&c=two\n" } } );
    is( $r->{perl}{vars}{CLAIM_URL}, 'https://example.test/claim?u=sjm&c=one', 'the first' );
};

subtest 'print_summary: the URLs, the claim link, the registry entry and the probe' => sub {
    my $reg = $fx->path('etc/lazysite/sites.d/example.test');

    my $r = $fx->parity( 'a sysop and a link', fn => 'print_summary',
        vars => { SYSOP => 'sjm', CLAIM_URL => 'https://example.test/claim?u=sjm&c=abc', REGISTRY_NOTE => 'written' } );
    is( $r->{perl}{out}, "\n==> example.test is deployed\n    site:      https://example.test/\n    manager:   https://example.test/manager/\n"
        . "    claim:     https://example.test/claim?u=sjm&c=abc\n"
        . "               (single-use link for 'sjm' to set their own password)\n"
        . "               it is a credential for 24 hours: do not paste it into a ticket or a log\n"
        . "    registry:  $reg (written)\n"
        . "    probe:     curl -sI https://example.test/ | grep -i x-lazysite-front        # X-Lazysite-Front: hestia-proxy/acl\n"
        . "               grep -n X-Forwarded-For " . $fx->R . "/hestia/data/templates/web/nginx/lazysite-proxy.*tpl   # trusted_proxies: the front end must overwrite it\n",
        'the whole summary' );

    $r = $fx->parity( 'a sysop and no link', fn => 'print_summary', vars => { SYSOP => 'sjm' } );
    like( $r->{perl}{out}, qr/^    claim:     none - setup-sysop for 'sjm' did not finish \(see above\)$/m, 'says setup-sysop did not finish' );

    $r = $fx->parity( 'no sysop: the one-line rerun', fn => 'print_summary' );
    is( ( $r->{perl}{out} =~ /^(    claim: .*)$/m )[0], '    claim:     none - no sysop yet; rerun with:  lazysite-hestia-domain deploy siteuser example.test --sysop NAME', 'names the verb' );

    $r = $fx->parity( 'no sysop, an argument the run was given', fn => 'print_summary', vars => { STAGE_ARG => '/opt/rel' } );
    like( $r->{perl}{out}, qr{rerun with:  lazysite-hestia-domain deploy siteuser example\.test /opt/rel --sysop NAME$}m, 'is carried into the rerun line' );

    $r = $fx->parity( 'an entry that was there and not written now', fn => 'print_summary' );
    like( $r->{perl}{out}, qr/^    registry:  \Q$reg\E \(present, unchanged: only a first-time deploy writes it\)$/m, 'present, unchanged' );

    $r = $fx->parity( 'no entry at all', fn => 'print_summary', fixture => { registry => '' } );
    like( $r->{perl}{out}, qr/^    registry:  none for this site \(only a first-time deploy writes one\)$/m, 'none' );

    $r = $fx->parity( 'an entry left unchanged by this run', fn => 'print_summary', vars => { REGISTRY_NOTE => 'already present, left unchanged' } );
    like( $r->{perl}{out}, qr/^    registry:  \Q$reg\E \(already present, left unchanged\)$/m, 'the note wins over the file test' );
};

done_testing();

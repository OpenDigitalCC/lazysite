#!/usr/bin/perl
#
# n958 / SM1540 step 2, ruling 356 (n945 F2): A POOL THAT DOES NOT START IS A FAILED DEPLOY, AND
# SAYS WHY.
#
# The n945 lab proof: a pool crash-looping on a perl module the host lacked left the site on CGI
# with one WARN line and a deploy that "succeeded", and the dependency check looked at one module
# (FCGI). Ruling 356: before a pool is started the deploy compiles the site's own processor as the
# site user (perl -c loads every module it needs) and names the first missing module and its
# Debian package; when the pool does not answer it quotes the unit's last journal lines; the site
# still falls back to lazysite-app and keeps serving, but the deploy exits non-zero (6) and its
# summary says FAIL. It is made to the tarball script in the same commit (the tarball flow stays one
# release cycle, ruling 357), so each test here is a parity test of the script and the verb.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use DeployParity qw(spit slurp says);
use DeployWhole qw(init whole deb web_tpl $MARK $REG);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new;
DeployWhole::init($fx);

my $HDR = { 'etc/lazysite/pools/example.test.conf' => [ [ qr/written by lazysite-hestia-deploy\.sh\n# \(tarball flow\)/, "written by lazysite-hestia-domain deploy\n# (deb flow)", 'the header names the flow' ] ] };
my $PROC = $fx->dom . '/cgi-bin/lazysite-processor.pl';

subtest 'perl_module_package: the Debian package of a perl module' => sub {
    my %want = (
        'FCGI'                => 'libfcgi-perl',
        'FCGI::ProcManager'   => 'libfcgi-procmanager-perl',
        'Template'            => 'libtemplate-perl',
        'Text::MultiMarkdown' => 'libtext-multimarkdown-perl',
        'Digest::SHA'         => 'libdigest-sha-perl',
        'LWP'                 => 'libwww-perl',
        'LWP::UserAgent'      => 'libwww-perl',
        'DBD::SQLite'         => 'libdbd-sqlite3-perl',
        'Net::SSLeay'         => 'libnet-ssleay-perl',
    );
    for my $m ( sort keys %want ) {
        my $r = $fx->parity( "perl_module_package $m", says( 'perl_module_package', $m ) );
        is( $r->{perl}{out}, "$want{$m}\n", "$m is $want{$m}" );
    }
};

subtest 'pool_processor_compiles: the site\'s own processor, as the site user, before a pool is started' => sub {
    my %o = ( fn => 'pool_processor_compiles', outvars => ['POOL_WHY'] );

    my $r = $fx->parity( 'a processor that compiles', %o );
    is( $r->{perl}{rc}, 0, 'passes' );
    is( $r->{perl}{calls}, "sudo -u siteuser perl -c $PROC\n", 'by compiling it as the site user' );
    is( $r->{perl}{vars}{POOL_WHY}, '', 'with no reason' );
    is( $r->{perl}{out} . $r->{perl}{err}, '', 'and silently' );

    my %mod = (
        'FCGI::ProcManager'   => 'libfcgi-procmanager-perl',
        'Text::MultiMarkdown' => 'libtext-multimarkdown-perl',
        'Template'            => 'libtemplate-perl',
        'FCGI'                => 'libfcgi-perl',
    );
    for my $m ( sort keys %mod ) {
        $r = $fx->parity( "a module missing: $m", %o, setup => sub { $_[0]->processor_missing($m) } );
        is( $r->{perl}{rc}, 1, "$m: fails" );
        is( $r->{perl}{vars}{POOL_WHY}, "the site's own processor does not compile as siteuser: the perl module $m is missing (apt install $mod{$m})", "$m: names the module and the package" );
    }

    $r = $fx->parity( 'any other compile error is quoted', %o, setup => sub { $_[0]->processor_error("syntax error at $PROC line 5, near \"foo bar\"\nExecution of $PROC aborted due to compilation errors.\n") } );
    is( $r->{perl}{rc}, 1, 'fails' );
    is( $r->{perl}{vars}{POOL_WHY}, "the site's own processor does not compile as siteuser (syntax error at $PROC line 5, near \"foo bar\")", 'with its first line' );

    $r = $fx->parity( 'a library that is not a module (.pl) is not named as one', %o, setup => sub { $_[0]->processor_error("Can't locate legacy.pl in \@INC (\@INC contains: /etc/perl) at $PROC line 9.\n") } );
    like( $r->{perl}{vars}{POOL_WHY}, qr/^the site's own processor does not compile as siteuser \(Can't locate legacy\.pl in \@INC/, 'quoted' );

    $r = $fx->parity( 'the first missing module is the one named', %o,
        setup => sub { $_[0]->processor_error("Can't locate Foo/First.pm in \@INC (you may need to install the Foo::First module) at $PROC line 3.\nCan't locate Foo/Second.pm in \@INC at $PROC line 4.\n") } );
    like( $r->{perl}{vars}{POOL_WHY}, qr/the perl module Foo::First is missing \(apt install libfoo-first-perl\)$/, 'the first' );

    $r = $fx->parity( 'a site with no processor at all', %o, setup => sub { unlink $_[0]->dom . '/cgi-bin/lazysite-processor.pl' or die } );
    is( $r->{perl}{rc}, 1, 'fails' );
    like( $r->{perl}{vars}{POOL_WHY}, qr/^the site's own processor does not compile as siteuser \(Can't open perl script/, 'saying the script is not there' );
};

subtest 'pool_journal: the unit\'s last ten journal lines' => sub {
    # The sub leaves the lines in POOL_JOURNAL (more than a line, which the harness's one-line
    # read-back cannot carry), so the test prints them.
    my %o = ( shell => 'pool_journal; printf "%s\n" "$POOL_JOURNAL"', perl => 'main::pool_journal(); print "$main::POOL_JOURNAL\n"; 1' );
    my $r = $fx->parity( 'a few lines', %o, setup => sub { $_[0]->journal_stub("one\ntwo\nthree\n") } );
    like( $r->{perl}{calls}, qr/\Ajournalctl -u lazysite\@example\.test\.service -n 10 --no-pager -o cat\n\z/, 'journalctl is asked for the unit, ten lines' );
    is( $r->{perl}{out}, "one\ntwo\nthree\n", 'the lines' );
    $r = $fx->parity( 'more than ten: the last ten', %o, setup => sub { $_[0]->journal_stub( join '', map {"line $_\n"} 1 .. 14 ) } );
    is( $r->{perl}{out}, join( '', map {"line $_\n"} 5 .. 14 ), 'ten, the last' );
    $r = $fx->parity( 'nothing in the journal', %o );
    is( $r->{perl}{out}, "\n", 'nothing to quote' );
    # (The host's PATH cannot be taken away from the script, which needs grep to read its
    # arguments, so the lookup of journalctl is what each side is told fails.)
    $r = $fx->parity( 'no journalctl on the host', %o,
        pre_shell => 'command() { if [ "$1" = -v ] && [ "$2" = journalctl ]; then return 1; fi; builtin command "$@"; }',
        pre_perl  => 'no warnings "redefine"; my $orig = \&main::_command_v; *main::_command_v = sub { $_[0] eq "journalctl" ? 0 : $orig->(@_) };' );
    is( $r->{perl}{out}, "(journalctl is not on this host)\n", 'said' );
};

subtest 'pool_fail and print_summary say FAIL, and quote the journal' => sub {
    my %o = ( fn => 'pool_fail', outvars => ['POOL_FAILED'], vars => { POOL_WHY => 'the pool did not answer on /run/x.sock', POOL_JOURNAL => "first line\nsecond line" } );
    my $r = $fx->parity( 'pool_fail with a journal', %o );
    is( $r->{perl}{rc}, 1, 'fails' );
    is( $r->{perl}{vars}{POOL_FAILED}, '1', 'and remembers it for the summary and the exit status' );
    is( $r->{perl}{out}, "FAIL: pool: example.test: the pool did not answer on /run/x.sock; the site stays on lazysite-app (plain CGI). Fix that and run this deploy again.\n"
        . "    the unit's last journal lines (journalctl -u lazysite\@example.test):\n      first line\n      second line\n", 'the FAIL line, and the journal under it' );

    $r = $fx->parity( 'pool_fail without one', fn => 'pool_fail', outvars => ['POOL_FAILED'], vars => { POOL_WHY => 'x' } );
    unlike( $r->{perl}{out}, qr/journal/, 'no journal heading' );

    $r = $fx->parity( 'a summary after a pool that failed', fn => 'print_summary', vars => { POOL_FAILED => 1, POOL_WHY => 'the perl FCGI module is not installed' } );
    like( $r->{perl}{out}, qr/^    manager:   https:\/\/example\.test\/manager\/\n    pool:      FAIL - the perl FCGI module is not installed; the site is serving on lazysite-app \(plain CGI\)\n/m, 'says FAIL, and why' );
    $r = $fx->parity( 'a summary after a pool that did not fail', fn => 'print_summary' );
    unlike( $r->{perl}{out}, qr/FAIL/, 'does not' );
};

subtest 'a whole deploy: a module the processor lacks stops the pool before it starts, and the deploy ends with 6' => sub {
    my $r = whole( 'a module missing', args => [qw(siteuser example.test)], deb( origin => 1, runtime => 1 ),
        setup => sub { $_[0]->processor_missing('FCGI::ProcManager') } );
    is( $r->{perl}{rc}, 6, 'exit 6' );
    is( web_tpl( $r->{perl} ), 'lazysite-app', 'the site is on lazysite-app (it keeps serving)' );
    like( $r->{perl}{out}, qr/^FAIL: pool: example\.test: the site's own processor does not compile as siteuser: the perl module FCGI::ProcManager is missing \(apt install libfcgi-procmanager-perl\); the site stays on lazysite-app \(plain CGI\)\. Fix that and run this deploy again\.$/m,
        'one FAIL line naming the module and its package' );
    like( $r->{perl}{out}, qr/^    pool:      FAIL - the site's own processor does not compile as siteuser: the perl module FCGI::ProcManager is missing /m, 'and the summary says FAIL' );
    unlike( $r->{perl}{calls}, qr/systemctl enable --now lazysite\@example\.test\.service/, 'the pool was never started' );
    unlike( $r->{perl}{calls}, qr/^journalctl/m, 'and there was no journal to read' );
    ok( !exists $r->{perl}{files}{'etc/lazysite/pools/example.test.conf'}, 'no pool conf was written' );
    like( $r->{perl}{files}{$REG}, qr/\Afile 0644\n[^\n]*\n[^\n]*\n[^\n]*\n[^\n]*\npolicy=manual\n\z/, 'and the registry entry holds no pool= key, so the next deploy tries again' );
    like( $r->{perl}{out}, qr/^==> example\.test is deployed$/m, 'the site is deployed' );

    $r = whole( 'a compile error that is not a missing module', args => [qw(siteuser example.test)], deb( origin => 1, runtime => 1 ),
        setup => sub { $_[0]->processor_error("Global symbol \"\$x\" requires explicit package name at x line 1.\n") } );
    is( $r->{perl}{rc}, 6, 'exit 6' );
    like( $r->{perl}{out}, qr/^FAIL: pool: example\.test: the site's own processor does not compile as siteuser \(Global symbol "\$x" requires explicit package name at x line 1\.\);/m, 'its first line is quoted' );

    $r = whole( 'a pool that starts and answers is a deploy that succeeds', args => [qw(siteuser example.test)], deb( origin => 1, runtime => 1, pool_conf => 1 ) );
    is( $r->{perl}{rc}, 0, 'exit 0' );
    like( $r->{perl}{calls}, qr/^sudo -u siteuser perl -c \S+\/cgi-bin\/lazysite-processor\.pl$/m, 'the processor was compiled first' );
    unlike( $r->{perl}{out}, qr/FAIL/, 'with no FAIL anywhere' );
};

subtest 'with --pool off the pool is not started, so the processor is not compiled and nothing can fail' => sub {
    my $r = whole( '--pool off', args => [qw(siteuser example.test --pool off)], deb( origin => 1, runtime => 1 ),
        setup => sub { $_[0]->processor_missing('FCGI::ProcManager') } );
    is( $r->{perl}{rc}, 0, 'exit 0' );
    unlike( $r->{perl}{calls}, qr/perl -c/, 'no compile' );
};

done_testing();

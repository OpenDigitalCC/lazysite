#!/usr/bin/perl
#
# n958 / SM1540 step 2, F1 (n945): `lazysite-hestia-domain deploy` PUTS THE TEMPLATES IT APPLIES
# INTO HESTIA FIRST.
#
# The n945 lab proof: on a host where Hestia lacked the lazysite-app template, the deploy failed at
# `v-change-web-domain-tpl ... lazysite-app` and said nothing useful; on a deb host the operator
# copied the templates by hand after every upgrade, and the package did not even ship lazysite-app.
# Before it applies a template the deploy now copies it into Hestia's template directory by the
# rule the updater uses (lazysite-hestia-update-all.sh refresh_template: a template Hestia lacks is
# installed, one that differs from the release's is replaced, the old copy kept as .bak-STAMP).
# This is the one place the deb's deploy is meant to differ from the script (which has not got
# the change: the tarball's install-hestia.sh put the templates there), so the runs here are of
# the verb, against a Hestia stand-in that, like the real one, refuses a template it does not hold;
# the script on the same host is run once to show what it was.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Path ();
use DeployParity qw(spit slurp);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx  = DeployParity->new;
my $rel = $fx->repo . '/installers/hestia';
my $FPM = 'hestia/data/templates/web/apache2/php-fpm';
my $NGX = 'hestia/data/templates/web/nginx';

# The verb on a new domain (or an existing one), the pool stand-in answering, the health check a
# stand-in that passes.
sub verb {
    my ( $fixture, $setup, %o ) = @_;
    $fx->reset( site => 'new', registry => '', strict_hestia => 1, %$fixture );
    $fx->check_stub( 0, "check (stand-in): ok\n" );
    $setup->($fx) if $setup;
    my $pid = $fx->standin_start('ok');
    my $r   = $fx->run_verb( args => [qw(siteuser example.test)], %o );
    $fx->standin_stop($pid);
    return $r;
}
sub mode { $_[0] =~ /\Afile (\d{4})\n/ ? $1 : '?' }

subtest 'a Hestia that holds none of them: lazysite-app and lazysite-proxy are put in, then applied' => sub {
    my $r = verb( { hestia_tpl => 'none' } );
    is( $r->{rc}, 0, 'the deploy succeeds' ) or diag $r->{err}, $r->{out};
    for my $f (qw(lazysite-app.tpl lazysite-app.stpl lazysite-app.sh)) {
        is( ( $r->{files}{"$FPM/$f"} // '' ), sprintf( "file %04o\n", $f =~ /\.sh\z/ ? 0755 : 0644 ) . slurp("$rel/$f"), "$f is in Hestia's apache2/php-fpm, with the release's content and its mode" );
    }
    for my $f (qw(lazysite-proxy.tpl lazysite-proxy.stpl)) {
        is( ( $r->{files}{"$NGX/$f"} // '' ), "file 0644\n" . slurp("$rel/$f"), "$f is in Hestia's nginx" );
    }
    my $php = $fx->path($FPM);
    my $ngx = $fx->path($NGX);
    like( $r->{out}, qr/^==> applying lazysite-app web template \(first-time setup\)\n    installed: \Q$php\E\/lazysite-app\.tpl\n    installed: \Q$php\E\/lazysite-app\.stpl\n    installed: \Q$php\E\/lazysite-app\.sh\n/m,
        'a line for each file, under the line that says what is being applied' );
    like( $r->{out}, qr/^    installed: \Q$ngx\E\/lazysite-proxy\.tpl\n    installed: \Q$ngx\E\/lazysite-proxy\.stpl\n==> applying lazysite-proxy nginx template \(first-time setup\)\n/m,
        'and the proxy template, before it is applied' );
    like( $r->{calls}, qr/^v-change-web-domain-tpl siteuser example\.test lazysite-app yes\nv-change-web-domain-proxy-tpl siteuser example\.test lazysite-proxy\n/m, 'both are applied' );
    unlike( $r->{out}, qr/lazysite-proxy is not installed in Hestia/, 'and the "not installed, copy it" note is gone' );
    is( scalar( grep {/\.bak-/} keys %{ $r->{files} } ), 0, 'with no backup, there being nothing to keep' );

    # The script, on the same host. This is what F1 changes for the deb.
    $fx->reset( site => 'new', registry => '', strict_hestia => 1, hestia_tpl => 'none' );
    $fx->check_stub( 0, "check (stand-in): ok\n" );
    my $pid = $fx->standin_start('ok');
    my $s   = $fx->run_script( args => [qw(siteuser example.test)] );
    $fx->standin_stop($pid);
    is( $s->{rc}, 3, 'the script: Hestia refuses lazysite-app (exit 3), as the lab found' );
    like( $s->{calls}, qr/^v-change-web-domain-tpl siteuser example\.test lazysite-app yes$/m, 'it asked for a template Hestia did not hold' );
};

subtest 'a Hestia that holds them is left as it is; one that holds an older copy is refreshed, the old copy kept' => sub {
    my $r = verb( { hestia_tpl => 'all' } );
    is( $r->{rc}, 0, 'the deploy succeeds' );
    unlike( $r->{out}, qr/^    (?:installed|refreshed): /m, 'with nothing copied' );
    is( scalar( grep {/\.bak-/} keys %{ $r->{files} } ), 0, 'and nothing backed up' );

    $r = verb( { hestia_tpl => 'all' }, sub { spit( $_[0]->path("$FPM/lazysite-app.stpl"), "# lazysite-template-rev: 2026-01-01\nan old copy\n" ) } );
    is( $r->{rc}, 0, 'an old lazysite-app.stpl: the deploy succeeds' );
    my ($bak) = grep {m{^\Q$FPM\E/lazysite-app\.stpl\.bak-\d{14}\z}} keys %{ $r->{files} };
    ok( $bak, 'the old copy is kept as lazysite-app.stpl.bak-STAMP' ) and like( $r->{files}{$bak}, qr/\nan old copy\n\z/, 'with its own content' );
    is( $r->{files}{"$FPM/lazysite-app.stpl"}, "file 0644\n" . slurp("$rel/lazysite-app.stpl"), 'and the release\'s copy is in place' );
    my $php = $fx->path($FPM);
    like( $r->{out}, qr/^    refreshed: \Q$php\E\/lazysite-app\.stpl \(differed from the release; old copy kept as \Q$php\E\/lazysite-app\.stpl\.bak-\d{14}\)$/m, 'and the line says so' );
    unlike( $r->{out}, qr/^    (?:installed|refreshed): \S+\/lazysite-app\.(?:tpl|sh)|^    (?:installed|refreshed): \S+\/lazysite-proxy/m, 'the files that were current are not mentioned' );

    $r = verb( { hestia_tpl => 'all' }, sub { spit( $_[0]->path("$NGX/lazysite-proxy.tpl"), "an edited proxy template\n" ) } );
    like( $r->{out}, qr/^    refreshed: \S+\/nginx\/lazysite-proxy\.tpl \(differed from the release; old copy kept as \S+\/nginx\/lazysite-proxy\.tpl\.bak-\d{14}\)$/m, 'the proxy template is refreshed the same way' );
};

subtest 'only before a template is applied: an existing site\'s upgrade leaves Hestia\'s templates alone' => sub {
    # n975: an existing site is one with a registry entry (with none, lazysite is not on for the domain)
    my $r = verb( { hestia_tpl => 'none', site => 'new', registry => "docroot=/x\ncgibin=/y\nowner=siteuser\nchannel=edge\npolicy=manual\n" }, sub { $_[0]->provision_site } );
    is( $r->{rc}, 0, 'the upgrade succeeds' ) or diag $r->{err};
    like( $r->{out}, qr/^==> existing lazysite install - leaving the Hestia web template unchanged$/m, 'it does not apply lazysite-app' );
    unlike( $r->{out}, qr/^    (?:installed|refreshed): \S+\/lazysite-(?:app|proxy)\./m, 'and puts no template of those two into Hestia' );
};

subtest 'what stops the deploy: the copy fails, and nothing is applied' => sub {
    my $r = verb( { hestia_tpl => 'none' }, sub { chmod 0555, $_[0]->path($FPM) } );
    is( $r->{rc}, 1, 'a template directory that cannot be written: exit 1' );
    like( $r->{out}, qr/^FAILURE: could not write \S+\/lazysite-app\.tpl - the template was NOT refreshed, so a rebuild renders the old one; copy \S+\/lazysite-app\.tpl over it by hand, then rebuild the domains on it$/m, 'a FAILURE line names the file and the remedy' );
    unlike( $r->{calls}, qr/v-change-web-domain-tpl/, 'and Hestia is not asked to apply it' );

    $r = verb( { hestia_tpl => 'all' }, sub { spit( $_[0]->path("$FPM/lazysite-app.tpl"), "old\n" ); chmod 0555, $_[0]->path($FPM) } );
    is( $r->{rc}, 1, 'an old copy that cannot be backed up: exit 1' );
    like( $r->{out}, qr/^FAILURE: could not back up \S+\/lazysite-app\.tpl to \S+\/lazysite-app\.tpl\.bak-\d{14} - the template was NOT refreshed; copy /m, 'named' );

    $r = verb( { hestia_tpl => 'none' }, sub { File::Path::remove_tree( $_[0]->path($FPM) ) } );
    is( $r->{rc}, 1, 'no template directory in Hestia: exit 1' );
    like( $r->{out}, qr/^FAILURE: Hestia has no \S+\/apache2\/php-fpm to put the lazysite-app template in - is this a Hestia host\?$/m, 'named' );

    my $rel2 = $fx->path('rel');
    $r = verb( { hestia_tpl => 'none' }, sub {
            File::Path::make_path($rel2);
            for my $f (qw(lazysite-app.tpl lazysite-app.stpl lazysite-fcgi.tpl lazysite-fcgi.stpl lazysite-fcgi.sh lazysite-proxy.tpl lazysite-proxy.stpl)) { spit( "$rel2/$f", slurp("$rel/$f") ) }
        }, perl_env => { LAZYSITE_TEMPLATE_SRC => $rel2 } );
    is( $r->{rc}, 1, 'a release without the lazysite-app hook: exit 1' );
    like( $r->{out}, qr/^FAILURE: the release has no \S+\/rel\/lazysite-app\.sh, so lazysite-app cannot be put into Hestia/m, 'named' );
};

subtest 'a Hestia with no nginx template directory keeps the note that says how to copy the proxy template' => sub {
    my $r = verb( { hestia_tpl => 'all' }, sub { File::Path::remove_tree( $_[0]->path($NGX) ) } );
    is( $r->{rc}, 0, 'the deploy still finishes' );
    like( $r->{out}, qr/^==> lazysite-proxy is not installed in Hestia, so the nginx front end keeps its stock proxy$/m, 'and says the proxy template is not there' );
    unlike( $r->{calls}, qr/v-change-web-domain-proxy-tpl/, 'and does not apply it' );
};

subtest 'the package ships the templates the deploy copies, hooks included' => sub {
    my $install = slurp( $fx->repo . '/debian/lazysite-hestia.install' );
    for my $f (qw(lazysite-app.tpl lazysite-app.stpl lazysite-app.sh lazysite-fcgi.tpl lazysite-fcgi.stpl lazysite-fcgi.sh lazysite-proxy.tpl lazysite-proxy.stpl)) {
        like( $install, qr{^installers/hestia/\Q$f\E\s+usr/share/lazysite-hestia/templates$}m, "debian/lazysite-hestia.install ships $f" );
        ok( -f "$rel/$f", "and the release has it" );
    }
    ok( -x "$rel/lazysite-app.sh" && -x "$rel/lazysite-fcgi.sh", 'the two hooks are executable in the tree, so the package keeps them so' );
};

done_testing();

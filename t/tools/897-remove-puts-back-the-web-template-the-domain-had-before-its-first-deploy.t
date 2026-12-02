#!/usr/bin/perl
#
# n970: `remove DOMAIN` takes the domain off lazysite COMPLETELY.
#
# The first deploy that switches a Hestia domain to lazysite's web template records the template
# (and the nginx proxy template) the domain had, in its registry entry, as prior_template= and
# prior_proxy=; `lazysite-hestia-domain remove` puts them back through Hestia's own commands.
#
# Part one runs the deb's deploy and the tarball's lazysite-hestia-deploy.sh from the same fixture
# (t/lib/DeployParity.pm, which fails on any difference) and holds that both leave the same keys.
# Part two runs `remove` against stand-ins for Hestia's commands (no real Hestia is needed): the
# right command and arguments, nothing switched when nothing is recorded (and the command named),
# and a failing or missing Hestia command reported with the rest of the removal done.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Path qw(make_path);
use DeployParity qw(spit slurp);
use DeployWhole qw(init whole deb web_tpl $MARK $REG);
use TestHelper qw(repo_root site_tempdir run_child);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $ROOT = repo_root();

# ---- part one: both deploys record the same keys

my $fx = DeployParity->new;
DeployWhole::init($fx);

my $web_conf = sub { $_[0]->path('hestia/data/users/siteuser/web.conf') };
my @A = ( args => [qw(siteuser example.test)], deb( origin => 1, runtime => 1, pool_conf => 1 ) );

subtest 'the first deploy records the web and proxy templates the domain had; both flows agree' => sub {
    my $r = whole(
        'a domain on default', @A,
        fixture => { tpl => 'default' },
        setup   => sub {
            my $wc = $web_conf->( $_[0] );
            spit( $wc, slurp($wc) =~ s/PROXY_TPL='lazysite-proxy'/PROXY_TPL='default'/r );
        }
    );
    is( $r->{perl}{rc}, 0, 'installed' ) or diag $r->{perl}{err};
    like( $r->{perl}{files}{$REG}, qr/\Afile 0644\ndocroot=\S+\ncgibin=\S+\nowner=siteuser\nchannel=edge\npolicy=manual\nprior_template=default\nprior_proxy=default\npool=on\n\z/, 'the entry holds prior_template=default and prior_proxy=default after the five lines' );
    like( $r->{perl}{out}, qr/^==> recorded the templates the domain had, for remove to put back: prior_template=default prior_proxy=default$/m, 'and the deploy says so' );
    like( $r->{perl}{calls}, qr/^v-change-web-domain-tpl siteuser example\.test lazysite-app yes\n/m, 'and then it switched the template' );
};

subtest 'a domain already on a lazysite template at its first record has no prior value' => sub {
    my $r = whole( 'already on lazysite-app', @A );
    is( $r->{perl}{rc}, 0, 'installed' ) or diag $r->{perl}{err};
    unlike( $r->{perl}{files}{$REG}, qr/prior_/, 'no prior_ key' );
    unlike( $r->{perl}{out}, qr/recorded the templates/, 'and nothing said' );
};

subtest 'the proxy key is read as PROXY too; a yes or no is a switch, not a template' => sub {
    my $r = whole(
        'PROXY=', @A,
        fixture => { tpl => 'default' },
        setup   => sub {
            my $wc = $web_conf->( $_[0] );
            spit( $wc, slurp($wc) =~ s/PROXY_TPL='lazysite-proxy'/PROXY='custom-proxy' PROXY_EXT='jpg,png'/r );
        }
    );
    like( $r->{perl}{files}{$REG}, qr/\nprior_template=default\nprior_proxy=custom-proxy\n/, 'PROXY=custom-proxy is the proxy template' );
    $r = whole(
        'PROXY=yes', @A,
        fixture => { tpl => 'default' },
        setup   => sub {
            my $wc = $web_conf->( $_[0] );
            spit( $wc, slurp($wc) =~ s/PROXY_TPL='lazysite-proxy'/PROXY='yes'/r );
        }
    );
    like( $r->{perl}{files}{$REG}, qr/\nprior_template=default\n/, 'the web template is recorded' );
    unlike( $r->{perl}{files}{$REG}, qr/prior_proxy/, 'PROXY=yes is no template name' );
};

subtest 'an entry that exists is merged into; a recorded value is never replaced' => sub {
    my $r = whole(
        'adopting an existing entry', @A,
        fixture => { tpl => 'default', registry => "docroot=/x\ncgibin=/y\nowner=siteuser\nchannel=stable\npolicy=manual\nprior_template=olddefault\n" },
        setup   => sub {
            my $wc = $web_conf->( $_[0] );
            spit( $wc, slurp($wc) =~ s/PROXY_TPL='lazysite-proxy'/PROXY_TPL='default'/r );
        }
    );
    my $e = $r->{perl}{files}{$REG};
    like( $e, qr/\nprior_template=olddefault\n/, 'the recorded template is kept' );
    unlike( $e, qr/prior_template=default/, 'and not replaced by what Hestia says now' );
    like( $e, qr/\nprior_proxy=default\n/, 'a key not yet recorded is added' );
    is( scalar( () = $e =~ /^prior_template=/mg ), 1, 'once' );
};

# ---- part two: remove

my $T = site_tempdir();
my $n = 0;

# A host to remove from: a registry entry, a Hestia whose commands log themselves.
sub host {
    my (%o) = @_;
    my $t = "$T/r" . ++$n;
    make_path( "$t/reg", "$t/hestia/bin", "$t/pools", "$t/daemon" );
    spit( "$t/reg/rm$n.test", $o{entry} ) if defined $o{entry};
    spit( "$t/log", '' );
    for my $c (qw(v-change-web-domain-tpl v-change-web-domain-proxy-tpl)) {
        next if ( $o{missing} // '' ) eq $c;
        my $fail = ( $o{fail} // '' ) eq $c ? "exit 1\n" : "exit 0\n";
        spit( "$t/hestia/bin/$c", "#!/bin/sh\necho \"$c \$*\" >> '$t/log'\n$fail", 0755 );
    }
    return { t => $t, dom => "rm$n.test" };
}

sub run_remove {
    my ($h) = @_;
    my $driver = "$h->{t}/driver.pl";
    spit( $driver, <<"DRV" );
use strict; use warnings;
\$0 = '$ROOT/tools/lazysite-hestia-domain.pl';
{ local \@ARGV = (); my \$rv = do '$ROOT/tools/lazysite-hestia-domain.pl'; die \$\@ if \$\@; }
{ no warnings qw(redefine once); *main::require_root = sub { return }; }
\@ARGV = ('$h->{dom}');
exit main::cmd_remove();
DRV
    local %ENV = ( %ENV, LAZYSITE_REGISTRY_DIR => "$h->{t}/reg", LAZYSITE_HESTIA => "$h->{t}/hestia" );
    return run_child( [ $^X, $driver ], label => 'remove' );
}

my $ENTRY = "docroot=/x\ncgibin=/y\nowner=siteuser\nchannel=edge\npolicy=manual\n";

subtest 'remove sets back the recorded web and proxy templates, with the right commands' => sub {
    my $h = host( entry => $ENTRY . "prior_template=default\nprior_proxy=custom-proxy\n" );
    $h->{entry} = "$h->{t}/reg/$h->{dom}";
    spit( $h->{entry}, $ENTRY . "prior_template=default\nprior_proxy=custom-proxy\n" );
    my $r = run_remove($h);
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    is( slurp("$h->{t}/log"), "v-change-web-domain-tpl siteuser $h->{dom} default yes\nv-change-web-domain-proxy-tpl siteuser $h->{dom} custom-proxy\n", 'the web template, then the proxy template, through Hestia\'s commands' );
    like( $r->{out}, qr/^==> web template: set back to 'default' \(\S+\/v-change-web-domain-tpl siteuser \Q$h->{dom}\E default yes\)$/m, 'it says what it set' );
    like( $r->{out}, qr/^==> proxy template: set back to 'custom-proxy' \(\S+\/v-change-web-domain-proxy-tpl siteuser \Q$h->{dom}\E custom-proxy\)$/m, 'and the proxy' );
    ok( !-e $h->{entry}, 'the entry is gone' );
    like( $r->{out}, qr/^==> deregistered: /m, 'and says so' );
};

subtest 'with no record nothing is switched, and the message names the command' => sub {
    my $h = host();
    spit( "$h->{t}/reg/$h->{dom}", $ENTRY );
    my $r = run_remove($h);
    is( $r->{status}, 0, 'exit 0' ) or diag $r->{err};
    is( slurp("$h->{t}/log"), '', 'no Hestia command was run' );
    like( $r->{out}, qr/^==> web template: none recorded for \Q$h->{dom}\E, so none was changed/m, 'it says none was recorded' );
    like( $r->{out}, qr/^    \S+\/v-change-web-domain-tpl siteuser \Q$h->{dom}\E default yes$/m, 'and names the command, with default as the usual choice' );
    ok( !-e "$h->{t}/reg/$h->{dom}", 'the entry is still removed' );
};

subtest 'only a proxy template recorded: only the proxy command runs' => sub {
    my $h = host();
    spit( "$h->{t}/reg/$h->{dom}", $ENTRY . "prior_proxy=default\n" );
    my $r = run_remove($h);
    is( slurp("$h->{t}/log"), "v-change-web-domain-proxy-tpl siteuser $h->{dom} default\n", 'the proxy command alone' );
};

subtest 'a failing Hestia command is reported, the rest still runs, and the entry is removed' => sub {
    my $h = host( fail => 'v-change-web-domain-tpl' );
    spit( "$h->{t}/reg/$h->{dom}", $ENTRY . "prior_template=default\nprior_proxy=custom-proxy\n" );
    my $r = run_remove($h);
    is( $r->{status}, 0, 'remove completes' ) or diag $r->{err};
    like( $r->{out}, qr/^==> web template: could NOT be set back to 'default'; the removal goes on\. Run by hand:\n    \S+\/v-change-web-domain-tpl siteuser \Q$h->{dom}\E default yes$/m, 'the failure is named with the command to run' );
    like( $r->{out}, qr/^==> proxy template: set back to 'custom-proxy'/m, 'the proxy template is still set' );
    ok( !-e "$h->{t}/reg/$h->{dom}", 'the entry is removed' );
    like( $r->{out}, qr/Site files under the docroot were NOT touched/, 'the docroot is untouched, as said' );
};

subtest 'a Hestia command that is not there is a failure too' => sub {
    my $h = host( missing => 'v-change-web-domain-tpl' );
    spit( "$h->{t}/reg/$h->{dom}", $ENTRY . "prior_template=default\n" );
    my $r = run_remove($h);
    is( $r->{status}, 0, 'remove completes' ) or diag $r->{err};
    like( $r->{out}, qr/could NOT be set back to 'default'/, 'reported' );
    ok( !-e "$h->{t}/reg/$h->{dom}", 'the entry is removed' );
};

subtest 'nothing registered: still refused, nothing run' => sub {
    my $h = host();
    my $r = run_remove($h);
    isnt( $r->{status}, 0, 'refused' );
    like( $r->{err}, qr/nothing registered for '\Q$h->{dom}\E'/, 'named' );
    is( slurp("$h->{t}/log"), '', 'no Hestia command' );
};

done_testing();

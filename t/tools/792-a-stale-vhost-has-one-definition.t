#!/usr/bin/perl
#
# SM1510 (R3): THE DEPLOY'S STALE CHECK AND THE UPDATER'S VHOST COLUMN ARE ONE DEFINITION.
#
# 0.17.6, edge.explore: the deploy said it had rebuilt the vhost and the rollout still said
# "rebuild", because the two judged different files: the deploy read the two Apache files
# against lazysite-fcgi's revision, the updater also read nginx.conf and nginx.ssl.conf, and
# compared every file with the one revision it was given. Now both ask
# lzs_vhost_verdict (installers/hestia/lazysite-hestia-vhost.sh): the Apache files are read
# against the web template's revision, the nginx files against lazysite-proxy's.
#
# Driven for real: a fabricated release whose templates carry DIFFERENT revisions (the case
# the single-revision code could not express), a matrix of rendered vhost directories, and
# the verdict of the updater's vhost_state and of the deploy's pool_vhost_stale on each. No
# Hestia command runs.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Copy ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

my $root = repo_root();
my $UPD  = "$root/installers/hestia/lazysite-hestia-update-all.sh";
my $DEP  = "$root/installers/hestia/lazysite-hestia-deploy.sh";
my $LIB  = "$root/installers/hestia/lazysite-hestia-vhost.sh";
my $R    = site_tempdir();
sub spit  { my ( $p, $b ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $b; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; my $s = <$fh>; close $fh; return $s }

# The release: fcgi carries a later revision than app and proxy, as after a release that
# changed only lazysite-fcgi.
my ( $FCGI, $APP, $PROXY ) = ( '2026-11-28', '2026-10-20', '2026-10-20' );
make_path("$R/stage/installers/hestia");
File::Copy::copy( $LIB, "$R/stage/installers/hestia/lazysite-hestia-vhost.sh" ) or die;
spit( "$R/stage/installers/hestia/lazysite-fcgi.stpl",  "# lazysite-template-rev: $FCGI\n" );
spit( "$R/stage/installers/hestia/lazysite-app.stpl",   "# lazysite-template-rev: $APP\n" );
spit( "$R/stage/installers/hestia/lazysite-proxy.stpl", "# lazysite-template-rev: $PROXY\n" );

# The two judges, extracted from the scripts that ship.
my $upd = slurp($UPD);
my $dep = slurp($DEP);
my %fn;
for my $n (qw(template_rev domain_uses_template vhost_state)) {
    ( $fn{$n} ) = $upd =~ /^(\Q$n\E\(\) \{\n.*?^\}\n)/ms;
    ok( $fn{$n}, "the updater defines $n" ) or do { done_testing; exit };
}
$dep =~ /^# n807: functions begin.*?\n(.*?)^# n807: functions end\n/ms or TestHelper::cannot_run('the deploy lost its function block');
spit( "$R/deploy-functions.sh", $1 );

make_path( "$R/home/u/conf/web", "$R/hestia/u" );

# What Hestia's registry says each domain is on.
spit( "$R/hestia/u/web.conf",
    "DOMAIN='pooled.test' IP='192.0.2.1' TPL='lazysite-fcgi' PROXY_TPL='lazysite-proxy'\n"
  . "DOMAIN='plain.test' IP='192.0.2.1' TPL='lazysite-app' PROXY_TPL='lazysite-proxy'\n" );

sub vhost {
    my ( $dom, %f ) = @_;
    make_path("$R/home/u/conf/web/$dom");
    unlink glob("$R/home/u/conf/web/$dom/*");
    spit( "$R/home/u/conf/web/$dom/$_", $f{$_} ) for keys %f;
}
sub marked { "# lazysite-template-rev: $_[0]\n<x>\n" }

sub updater_says {
    my ($dom) = @_;
    spit( "$R/u.sh", "set -u\nHOME_BASE='$R/home'\nUSERS_DIR='$R/hestia'\n"
        . ". '$R/stage/installers/hestia/lazysite-hestia-vhost.sh'\n"
        . "STAGED_REV=$APP STAGED_REV_FCGI=$FCGI STAGED_REV_PROXY=$PROXY\n"
        . join( '', @fn{qw(template_rev domain_uses_template vhost_state)} )
        . "vhost_state u $dom\n" );
    my $o = qx(bash '$R/u.sh' 2>&1);
    chomp $o;
    return $o;
}

# The deploy's verdict only means something for a pooled site; it says "stale" or "not".
sub deploy_says {
    my ($dom) = @_;
    spit( "$R/d.sh", "set -u\nsource '$R/deploy-functions.sh'\nif pool_vhost_stale; then echo stale; else echo current; fi\n" );
    local $ENV{STAGE}               = "$R/stage";
    local $ENV{U}                   = 'u';
    local $ENV{DOMAIN}              = $dom;
    local $ENV{HESTIA}              = "$R/hestia";
    local $ENV{LAZYSITE_VHOST_DIR}  = "$R/home/u/conf/web/$dom";
    my $o = qx(bash '$R/d.sh' 2>&1);
    chomp $o;
    return $o;
}

# domain, files, the verdict both must give. Pooled sites are judged by the deploy too.
my @cases = (
    [ 'the Apache file on fcgi\'s revision, the nginx files on the proxy\'s: current (one revision for all would call this stale)',
      'pooled.test', { 'apache2.ssl.conf' => marked($FCGI), 'nginx.ssl.conf' => marked($PROXY), 'nginx.conf' => marked($PROXY) }, 'current' ],
    [ 'edge, 0.17.6: current Apache file, nginx files from an older proxy template',
      'pooled.test', { 'apache2.ssl.conf' => marked($FCGI), 'nginx.ssl.conf' => marked('2026-09-01') }, 'rebuild' ],
    [ 'an Apache file from an older fcgi template, nginx files current',
      'pooled.test', { 'apache2.ssl.conf' => marked('2026-10-20'), 'nginx.ssl.conf' => marked($PROXY) }, 'rebuild' ],
    [ 'a plain (non-SSL) Apache file counts too',
      'pooled.test', { 'apache2.ssl.conf' => marked($FCGI), 'apache2.conf' => marked('2026-10-20') }, 'rebuild' ],
    [ 'a stock nginx file (no marker) is not held against the site',
      'pooled.test', { 'apache2.ssl.conf' => marked($FCGI), 'nginx.ssl.conf' => "server { # hestia default }\n" }, 'current' ],
    [ 'an Apache file rendered before the marker existed',
      'pooled.test', { 'apache2.ssl.conf' => "<VirtualHost>\n" }, 'rebuild' ],
    [ 'nothing rendered: nothing to judge',
      'pooled.test', {}, '-' ],
    [ 'a site not on the pool: its Apache file is read against the app template\'s revision',
      'plain.test', { 'apache2.ssl.conf' => marked($APP), 'nginx.ssl.conf' => marked($PROXY) }, 'current' ],
    [ 'and a pooled site\'s fcgi revision is not the app template\'s',
      'plain.test', { 'apache2.ssl.conf' => marked($FCGI) }, 'rebuild' ],
);

for my $c (@cases) {
    my ( $why, $dom, $files, $want ) = @$c;
    vhost( $dom, %$files );
    is( updater_says($dom), $want, "updater: $why" );
    next unless $dom eq 'pooled.test';
    # The deploy's check says "stale" for what the updater calls "rebuild", and judges nothing
    # that was not rendered.
    is( deploy_says($dom), $want eq 'rebuild' ? 'stale' : 'current', "deploy:  the same verdict on it" );
}

# The summary line and the column ask the one function, with no revision of their own.
my @asks = $upd =~ /vhost_state\s+"[^"]*"\s+"[^"]*"[^\n]*/g;
ok( scalar(@asks) >= 2, 'the column and the summary line both ask vhost_state' ) or diag $upd =~ /^.*vhost_state.*$/mg;
my @own = grep { /"\$STAGED_REV/ } @asks;
is_deeply( \@own, [], 'neither passes a revision of its own, so they cannot pick different ones' );

done_testing();

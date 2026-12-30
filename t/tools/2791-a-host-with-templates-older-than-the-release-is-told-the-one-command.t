#!/usr/bin/perl
# SM1685: a Hestia host whose installed lazysite templates are older than the release's is
# told so plainly, and is given the ONE command that refreshes them.
#
# The templates answer 404 for the engine tree from this release (before it, 403: the nginx
# proxy and the Apache web templates refused the tree themselves). Hestia renders a vhost
# from ITS copy of a template, so a host that upgraded the package and did nothing more still
# renders the old rules (SM1196). The check that says so is `template_hint` /
# `proxy_template_hint` (the domain tool's add and deploy) and the rollout's VHOST column; both
# compare content or revision, so this release's change reaches them without a list to edit.
# What was missing was the one command: the hint named `cp` and a rebuild by hand, and said the
# updater does both with --rebuild without giving the line. It now gives it, and names what an
# old copy answers.
#
# OUTCOME tests on a fixture directory: the hint's subs are extracted and run against a
# fabricated template tree; no Hestia command runs and no real Hestia directory is read.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path remove_tree);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

my $ROOT = repo_root();
my $DOM  = "$ROOT/tools/lazysite-hestia-domain.pl";
my $R    = site_tempdir();

sub spit  { my ( $p, $b ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $b; close $fh; return }
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; my $s = <$fh>; close $fh; return $s }

# The release's copy, and Hestia's old one (a release whose proxy refused the tree with a 403).
my $NEW = "# lazysite-template-rev: 2026-12-29\nlocation ^~ /lazysite/ { return 404; }\n";
my $OLD = "# lazysite-template-rev: 2026-11-28\nlocation ^~ /lazysite/ { deny all; }\n";

my $n = 0;

sub host {
    my (%o) = @_;
    my $h = "$R/h" . ++$n;
    make_path( "$h/rel", "$h/apache2/php-fpm", "$h/nginx" );
    for my $t (qw(lazysite-proxy lazysite-cgi lazysite-fcgi lazysite-app lazysite)) {
        spit( "$h/rel/$t.tpl",  $NEW );
        spit( "$h/rel/$t.stpl", $NEW );
    }
    my $inst = $o{current} ? $NEW : $OLD;
    spit( "$h/nginx/lazysite-proxy.tpl",             $inst );
    spit( "$h/nginx/lazysite-proxy.stpl",            $inst );
    for my $t (qw(lazysite-cgi lazysite-app lazysite)) {
        spit( "$h/apache2/php-fpm/$t.tpl",  $inst );
        spit( "$h/apache2/php-fpm/$t.stpl", $inst );
    }
    make_path("$h/hestia/data/users/u");
    spit( "$h/hestia/data/users/u/web.conf", "DOMAIN='app.example' IP='10.0.0.1' TPL='" . ( $o{tpl} // 'lazysite-app' ) . "' PROXY_TPL='lazysite-proxy' SUSPENDED='no'\n" );
    return $h;
}

my @subs;
for my $s (qw(template_hint proxy_template_hint template_state cli_spelling hestia_domain_templates _list_field)) {
    my ($body) = slurp($DOM) =~ /^(sub \Q$s\E \{\n.*?^\})/ms;
    ok( $body, "the domain tool defines $s" ) or do { done_testing; exit };
    push @subs, $body;
}

sub hint {
    my ( $h, $call ) = @_;
    my $code = "use strict; use warnings; no warnings 'redefine'; use File::Compare ();\n"
        . "my \$TPL_BASE = '$h'; my \$TPL_SRC_DIR = '$h/rel'; my \$HESTIA = '$h/hestia';\n"
        . join( "\n", @subs ) . "\n$call;\n1;";
    my $out = '';
    {
        open my $fh, '>', \$out or die;
        local *STDOUT = $fh;
        local $ENV{LAZYSITE_CLI} = 'lazysite';
        eval $code or $out .= "ERR: $@";
    }
    return $out;
}

my $CMD = qr{lazysite-hestia-domain rollout --rebuild};

subtest 'an installed proxy template older than the release is named, with the one command' => sub {
    my $o = hint( host(), 'proxy_template_hint()' );
    like( $o, qr/STALE/, 'named as stale' ) or diag $o;
    like( $o, qr/differs from this\s+release/, 'and as differing from the release\'s' ) or diag $o;
    like( $o, qr/SM1685/, 'with the change this release makes (the engine tree answers 404, not 403)' ) or diag $o;
    like( $o, qr/403/, 'saying what the old copy answers' ) or diag $o;
    like( $o, $CMD, 'and the one command that refreshes it and rebuilds the sites on it' ) or diag $o;
    is( hint( host( current => 1 ), 'proxy_template_hint()' ), '', 'a current copy says nothing' );
};

subtest 'an installed web template older than the release is named, with the one command' => sub {
    my $o = hint( host(), "template_hint('lazysite-cgi')" );
    like( $o, qr/STALE/, 'named as stale' ) or diag $o;
    like( $o, qr/SM1685/, 'with the change this release makes' ) or diag $o;
    like( $o, $CMD, 'and the one command' ) or diag $o;
    is( hint( host( current => 1 ), "template_hint('lazysite-cgi')" ), '', 'a current copy says nothing' );
};

subtest 'the lazysite-app pair, stale, is named with the one command' => sub {
    my $o = hint( host(), "template_hint('lazysite-app')" );
    like( $o, qr/lazysite-app in .* is STALE/, 'named, with its name' ) or diag $o;
    like( $o, qr/answers 404 for \/lazysite\/ \(SM1685\)/, 'saying what this release\'s copy answers' ) or diag $o;
    like( $o, $CMD, 'and the one command' ) or diag $o;
    like( hint( host(), "template_hint('lazysite')" ), qr/lazysite in .* is STALE/, 'the plain lazysite pair too' );
    is( hint( host( current => 1 ), "template_hint('lazysite-app')" ), '', 'a current copy says nothing' );
};

subtest 'a hand-edited copy is named as differing, whether or not it carries the rule' => sub {
    my $h = host( current => 1 );
    spit( "$h/apache2/php-fpm/lazysite-app.tpl", "$NEW# a local edit\n" );
    my $o = hint( $h, "template_hint('lazysite-app')" );
    like( $o, qr/STALE: it differs from this release's copy/, 'a copy with the rule and an edit still differs from the release\'s' ) or diag $o;
    like( $o, qr/edited by hand/, 'the note says an edited copy is meant too' ) or diag $o;
    like( $o, qr/kept as NAME\.EXT\.bak-TIMESTAMP/, 'and that the replaced copy is kept' ) or diag $o;
    like( $o, $CMD, 'with the one command' ) or diag $o;
};

subtest 'a host with no Hestia template directory is told nothing' => sub {
    my $h = host();
    remove_tree( "$h/apache2", "$h/nginx" );
    is( hint( $h, "template_hint('lazysite-app')" ),  '', 'no web template directory: quiet' );
    is( hint( $h, 'proxy_template_hint()' ),          '', 'no nginx template directory: quiet' );
};

subtest 'add hints for the template the registry says the domain is on' => sub {
    my $src = slurp($DOM);
    like( $src, qr/hestia_domain_templates\( \$user, \$domain \);\s*template_hint\(\$on_now\) if \$on_now =~ \/\\Alazysite\(\?:-app\)\?\\z\//,
        'cmd_add asks the registry and hints for lazysite-app or lazysite' );
    my $call = "my (\$on_now) = hestia_domain_templates( 'u', 'app.example' ); template_hint(\$on_now) if \$on_now =~ /\\Alazysite(?:-app)?\\z/;";
    like( hint( host(), $call ), qr/lazysite-app in .* is STALE/, 'a domain on lazysite-app: its stale pair is named' );
    is( hint( host( tpl => 'default' ), $call ), '', 'a domain on a stock template: nothing is added' );
};

subtest 'the hint does not refresh anything itself' => sub {
    my $h = host();
    hint( $h, 'proxy_template_hint()' );
    is( slurp("$h/nginx/lazysite-proxy.tpl"), $OLD, 'Hestia\'s copy is left as it was: the operator runs the command' );
};

done_testing;

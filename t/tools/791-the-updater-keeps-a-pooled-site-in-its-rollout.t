#!/usr/bin/perl
#
# n881 (ruling 292): THE UPDATER MUST NOT LOSE THE SITES THE DEPLOY PUTS ON THE POOL.
#
# The pool is on by default for a lazysite-app site, so after one deploy a site is
# on the lazysite-fcgi template. The updater found sites by `--tpl lazysite-app`
# alone and reported anything else with an install marker as "excluded (not on
# lazysite-app)" - so the first rollout after the pool went on would have dropped
# every pooled site from its own upgrades, silently as far as the deploy went.
#
# A lazysite-fcgi site is in scope when its registry entry carries pool= (the
# deploy writes it); the deb flow's hand-built fcgi sites carry none and stay out.
# The updater's own discovery text is extracted and run against a stand-in lister.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

my $ROOT = repo_root();
my $UPD  = "$ROOT/installers/hestia/lazysite-hestia-update-all.sh";
my $R    = site_tempdir();
sub spit  { my ( $p, $b, $m ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $b; close $fh; chmod $m // 0644, $p; return }
sub slurp { open my $fh, '<', $_[0] or die "$_[0]: $!"; local $/; my $s = <$fh>; close $fh; return $s }

my $src = slurp($UPD);
my ($block) = $src =~ /(^declare -A _POOLED=\(\)\n.*?^done < <\(bash "\$LISTER" --plain --template-only --tpl lazysite-fcgi\)\n)/ms;
ok( $block, 'the updater\'s pooled-site discovery is found' ) or do { done_testing; exit };

# A stand-in lister: the sites on each template, as Hestia's registry would give them.
spit( "$R/lister.sh", <<'LIST', 0755 );
#!/bin/bash
tpl=
while [ $# -gt 0 ]; do [ "$1" = --tpl ] && { shift; tpl="$1"; }; shift; done
case "$tpl" in
  lazysite-fcgi)
    printf 'u1\tpooled.test\t/h/u1/web/pooled.test/public_html\n'
    printf 'u1\toptedout.test\t/h/u1/web/optedout.test/public_html\n'
    printf 'u2\thandbuilt.test\t/h/u2/web/handbuilt.test/public_html\n' ;;
esac
LIST
make_path("$R/reg");
spit( "$R/reg/pooled.test",    "docroot=/x\npool=on\n" );
spit( "$R/reg/optedout.test",  "docroot=/x\npool=off\n" );
spit( "$R/reg/handbuilt.test", "docroot=/x\n" );

spit( "$R/t.sh", "set -u\nLISTER='$R/lister.sh'\nLAZYSITE_REGISTRY_DIR='$R/reg'\n"
    . "USERS=(u0); DOMAINS=(app.test); DOCS=(/h/u0/web/app.test/public_html); VERS=(1)\n"
    . "ver_of() { echo 1; }\nlazysite_dir() { echo \"\$1/lazysite\"; }\n"
    . $block
    . 'for i in "${!DOMAINS[@]}"; do echo "${USERS[$i]} ${DOMAINS[$i]} pooled=${_POOLED[${USERS[$i]}/${DOMAINS[$i]}]:-0}"; done' . "\n" );
my $out = qx(bash '$R/t.sh' 2>&1);
is( $out, "u0 app.test pooled=0\nu1 pooled.test pooled=1\nu1 optedout.test pooled=1\n",
    'a lazysite-fcgi site with pool= (on or off) is in scope after the lazysite-app sites; one without is not' )
    or diag $out;

# Where the pieces sit in the updater.
like( $src, qr/STAGED_REV_FCGI="\$\(template_rev "\$STAGE\/installers\/hestia\/lazysite-fcgi\.stpl"\)"/,
    'a pooled site\'s VHOST column is judged against the fcgi template\'s revision, not the app template\'s' );
like( $src, qr/TPL_NEW=0 refresh_template "\$TPLDIR" lazysite-fcgi tpl stpl sh\b/,
    'Hestia\'s installed lazysite-fcgi follows the release, hook included, wherever it is installed' );
like( $src, qr/export LAZYSITE_FINDINGS_FILE="\$\{FINDINGS_FILE:-\}"\n\s*set \+e\n\s*run_quiet "\$d" bash "\$DEPLOY"/,
    'the deploy is given the findings file, so a pool switched on or off is one line in the quiet report' );
like( $src, qr/--tpl lazysite-app\)\n.*?declare -A _POOLED/s, 'the pooled sites are read right after the lazysite-app ones, before the excluded set is built' );
unlike( $src, qr/--pool/, 'and the updater has no option that turns the pool on or off - that is the per-site deploy\'s' );

done_testing();

#!/usr/bin/perl
#
# SM1537: A DOMAIN LEFT ON THE LAZYSITE TEMPLATE AFTER ITS SITE WAS DELETED IS NOT A
# SITE TO UPDATE, AND IT DOES NOT FAIL THE ROLLOUT.
#
# The 0.17.10 edge rollout installed a domain whose site had been deleted (its Hestia
# web domain was still on the lazysite template), probed it, got "no registered site
# named '<domain>'", and reported ROLLOUT FAILED. The updater now asks the CLI's own
# registry read (`sites --registered`) which template domains have a registered site
# before it installs anything. One with none is listed apart as an orphan, counted,
# named in one finding with the Hestia remedy, and left alone. The decision is the
# registry's alone (R4): a registered site whose install fails still fails the rollout.
# A registry that cannot be read stops the run before any install, naming the cause;
# it never makes every domain an orphan. A marker without the template is still
# `excluded` (R3).
#
# The Hestia updater must run as root on a Hestia host, so the parts that decide are
# taken from its text and run with stand-ins, as t/tools/107 does - but over the REAL
# CLI reading a REAL registry directory. N850_UPDATER names another copy of the
# updater's text to run this against (how the "fails before" run was made).
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

my $root    = repo_root();
my $updater = $ENV{N850_UPDATER} || "$root/installers/hestia/lazysite-hestia-update-all.sh";
my $cli     = "$root/tools/lazysite-cli.pl";
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $updater ) unless -f $updater;
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $cli ) unless -f $cli;

sub slurp { open my $f, '<', $_[0] or die "$_[0]: $!"; local $/; my $t = <$f>; close $f; $t }
sub spit { my ( $p, $t ) = @_; open my $f, '>', $p or die "$p: $!"; print {$f} $t; close $f; chmod 0755, $p }

my $u = slurp($updater);

my ($helpers) = $u =~ /(^TBL_FMT=.*?^run_quiet\(\) \{.*?^\}$)/ms;
my ($in_list) = $u =~ /(^in_list\(\) \{[^\n]*\}$)/m;
my ($orph)    = $u =~ /(^ORPH_D=\(\); .*?^split_orphans\n)/ms;
my ($loop)    = $u =~ /(^ok=0; SKIPPED=\(\);.*?^done$)/ms;
my ($lists) = $u =~ /(^\[ "\$\{#SKIPPED\[\@\]\}" -gt 0 \].*?"\$\{UNSERVICEABLE\[\*\]\}"$)/ms;
my ($summary) = $u =~ /(^_chk_clean=0; _chk_warn=0; _vh_rebuild=0\n.*?^\s*"\$_chk_clean" "\$_chk_warn"[^\n]*$)/ms;
my ($verdict) = $u =~ /(\n# SM344:.*)\z/s;
my ($excl)    = $u =~ /(^declare -A _IN_TPL=\(\)\n.*?^done < <\(bash "\$LISTER" --plain\)\n)/ms;
for ( [ helpers => $helpers ], [ in_list => $in_list ], [ 'deploy loop' => $loop ], [ 'the lists' => $lists ],
    [ summary => $summary ], [ verdict => $verdict ], [ 'excluded set' => $excl ] )
{
    ok( $_->[1], "found in the updater: $_->[0]" ) or TestHelper::cannot_run("the updater changed shape: $_->[0]");
}
ok( $orph, 'found in the updater: the orphan check (split_orphans)' );
$orph //= '';

my $t = site_tempdir();
$t =~ s{/site/public_html\z}{};

# A registry the CLI reads: one entry per registered site, each with a docroot that exists.
sub registry {
    my (@names) = @_;
    my $reg = "$t/reg";
    make_path($reg);
    unlink glob("$reg/*");
    for my $n (@names) {
        make_path("$t/web/$n/public_html");
        spit( "$reg/$n", "docroot=$t/web/$n/public_html\ncgibin=$t/web/$n/cgi-bin\nowner=u\n" );
    }
    return $reg;
}

# Stand-in per-site deploys. A marker file records every deploy that ran.
spit( "$t/d-ok.sh",   "#!/bin/bash\necho \"\$2\" >> '$t/deployed'\necho installed\nexit 0\n" );
spit( "$t/d-fail.sh", "#!/bin/bash\necho \"\$2\" >> '$t/deployed'\necho 'ERROR: install failed (exit 1)'\nexit 1\n" );

# The updater's orphan check, loop, lists, summary and verdict over the real CLI.
# %site: domain => deploy script. @orphans are on the template too, unregistered.
sub rollout {
    my ( $reg, $site, @orphans ) = @_;
    my @doms = ( sort( keys %$site ), @orphans );
    unlink "$t/deployed";
    spit( "$t/route.sh", "#!/bin/bash\ncase \"\$2\" in\n"
            . join( '', map { "  $_) exec $site->{$_} \"\$\@\" ;;\n" } sort keys %$site )
            . "  *) echo \"deploy ran for \$2, which no site owns\" >> '$t/deployed'; exit 1 ;;\nesac\n" );
    my $body = "set -u\nVERBOSE=0\nSTAGE=/nowhere\nDEPLOY='$t/route.sh'\nLZS='$cli'\nNEWVER=9.9.9\nSTAGED_REV=x\n"
        . "export LAZYSITE_REGISTRY_DIR='$reg'\n"
        . "OUT_OF_SCOPE=(); EXC_D=(); EXC_V=(); PROXY_FAILED=()\n"
        . "DOMAINS=(@doms)\nUSERS=(" . join( ' ', ('u') x @doms ) . ")\n"
        . "DOCS=(" . join( ' ', map {"/nowhere/$_"} @doms ) . ")\nVERS=(" . join( ' ', ('1.0') x @doms ) . ")\n"
        . "$in_list\n$helpers\n"
        # The helpers text carries the updater's own findings file and its cleanup trap.
        . "trap - EXIT\nFINDINGS_FILE='$t/findings'\n: > \"\$FINDINGS_FILE\"\n"
        . "sum_row() { printf 'ROW %s %s\\n' \"\$1\" \"\$6\"; }\n"
        . "vhost_state() { echo current; }\ncheck_verdict() { echo clean; }\nrecord_xff_exposure() { return 1; }\n"
        . "$orph\n"
        . "echo \"DOMAINS=\${DOMAINS[*]:-} ORPH=\${ORPH_D[*]:-}\"\n"
        . "$loop\n$lists\n$summary\n$verdict\n";
    spit( "$t/rollout.sh", $body );
    my $out = `bash '$t/rollout.sh' 2>&1`;
    my $rc  = $? >> 8;
    my $dep = -f "$t/deployed" ? slurp("$t/deployed") : '';
    my $fnd = slurp("$t/findings");
    return ( $rc, $out, $dep, $fnd );
}

subtest 'one registered site and one orphan: the first is updated, the orphan is listed and untouched, exit 0' => sub {
    my $reg = registry('live.example');
    my ( $rc, $out, $dep, $fnd ) = rollout( $reg, { 'live.example' => "$t/d-ok.sh" }, 'gone.example' );
    is( $dep, "live.example\n", 'only the registered site was installed' ) or diag $out;
    like( $out, qr/^ROW live\.example updated$/m, 'the registered site is updated' );
    like( $out, qr/^ROW gone\.example orphaned \(on the lazysite template, no registered site\)$/m,
        'the orphan is a summary row, with the filed words' );
    like( $out, qr/1 updated, 0 failed, 0 not serviceable, 0 skipped, 0 out of scope, 0 excluded, 1 orphaned/,
        'and its own count on the summary line' );
    unlike( $out, qr/ROLLOUT FAILED/, 'the rollout did not fail' );
    is( $rc, 0, 'exit 0' ) or diag $out;
    my @f = grep {length} split /\n/, $fnd;
    is( scalar @f, 1, 'one finding' ) or diag $fnd;
    like( $f[0] // '', qr/^gone\.example\torphaned \(on the lazysite template, no registered site\)/, 'it names the domain' );
    like( $f[0] // '', qr/v-change-web-domain-tpl USER DOMAIN default.*v-delete-web-domain USER DOMAIN.*changes neither/,
        'and gives the Hestia remedy, saying the rollout changes nothing' );
};

subtest 'the registered site\'s install failing still fails the rollout (R4)' => sub {
    my $reg = registry('live.example');
    my ( $rc, $out, $dep ) = rollout( $reg, { 'live.example' => "$t/d-fail.sh" }, 'gone.example' );
    like( $out, qr/^ROW live\.example FAILED \(status 1\)$/m, 'the install failed' );
    like( $out, qr/^ROW gone\.example orphaned/m, 'the orphan is still listed apart' );
    is( $dep, "live.example\n", 'and was not installed' );
    is( $rc, 1, 'exit 1: a retry is meaningful' ) or diag $out;
    like( $out, qr/ROLLOUT FAILED: 1 site\(s\) failed to install/, 'the verdict names the failed install' );
};

subtest 'a registry that cannot be read stops the run before any install' => sub {
    my ( $rc, $out, $dep ) = rollout( "$t/no-such-registry", { 'live.example' => "$t/d-ok.sh" }, 'gone.example' );
    is( $dep, '', 'nothing was installed' ) or diag $out;
    isnt( $rc, 0, 'non-zero exit' );
    like( $out, qr/cannot be read, so no domain can be told from an orphan - nothing was installed/, 'it says why it stopped' )
        or diag $out;
    like( $out, qr/cannot read the site registry \Q$t\E\/no-such-registry: not a directory/, 'and names the cause' );
    unlike( $out, qr/ROW /, 'no domain was treated as an orphan' );
    unlike( $out, qr/orphaned/, 'none was called one' );

  SKIP: {
        skip 'root reads a directory whatever its mode', 3 if $> == 0;
        my $reg = registry('live.example');
        chmod 0000, $reg;
        my ( $rc2, $out2, $dep2 ) = rollout( $reg, { 'live.example' => "$t/d-ok.sh" }, 'gone.example' );
        chmod 0755, $reg;
        is( $dep2, '', 'an unreadable registry: nothing installed' ) or diag $out2;
        isnt( $rc2, 0, 'non-zero exit' );
        like( $out2, qr/permission denied/, 'the cause is named' );
    }
};

subtest 'a readable registry with no entry decides nothing: no domain is an orphan' => sub {
    my $reg = registry();
    my ( $rc, $out, $dep ) = rollout( $reg, { 'live.example' => "$t/d-ok.sh" } );
    is( $dep, "live.example\n", 'the domain is installed as before' ) or diag $out;
    is( $rc, 0, 'exit 0' );
    like( $out, qr/0 excluded, 0 orphaned/, 'and nothing is counted an orphan' );
};

subtest 'a marker without the template stays excluded (R3)' => sub {
    my $reg = registry('live.example');
    spit( "$t/lister.sh", "#!/bin/bash\ntpl=\nwhile [ \$# -gt 0 ]; do [ \"\$1\" = --tpl ] && { shift; tpl=\"\$1\"; }; shift; done\n"
            . "printf 'u\\tlive.example\\t/h/live/public_html\\n'\n"
            . "printf 'u\\tmarker.example\\t/h/marker/public_html\\n'\n" );
    spit( "$t/x.sh", "set -u\nLISTER='$t/lister.sh'\nLZS='$cli'\nexport LAZYSITE_REGISTRY_DIR='$reg'\nFINDINGS_FILE=''\n"
            . "USERS=(u); DOMAINS=(live.example); DOCS=(/h/live/public_html); VERS=(1); EXCLUDED=(); EXC_D=(); EXC_U=(); EXC_DOC=(); EXC_V=()\n"
            . "ver_of() { echo 1; }\nlazysite_dir() { echo \"\$1/lazysite\"; }\n"
            . "$excl\n$orph\n"
            . "echo \"DOMAINS=\${DOMAINS[*]} EXCLUDED=\${EXC_D[*]} ORPH=\${ORPH_D[*]:-}\"\n" );
    my $out = `bash '$t/x.sh' 2>&1`;
    like( $out, qr/^DOMAINS=live\.example EXCLUDED=marker\.example ORPH=$/m,
        'the marker-only domain is excluded, is not an orphan, and the registered site is kept' )
        or diag $out;
};

subtest 'the CLI verb the updater asks' => sub {
    my $reg = registry( 'b.example', 'a.example' );
    spit( "$reg/stale.example", "docroot=$t/web/deleted/public_html\n" );    # its docroot is gone
    local $ENV{LAZYSITE_REGISTRY_DIR} = $reg;
    my $out = `perl '$cli' sites --registered 2>/dev/null`;
    is( $out, "a.example\nb.example\n", 'the names of the registry entries with a usable docroot, one per line, nothing else' );
    local $ENV{LAZYSITE_REGISTRY_DIR} = "$t/absent";
    my $err = `perl '$cli' sites --registered 2>&1 >/dev/null`;
    is( $? >> 8, 1, 'a registry that is not there is an error, not an empty list' );
    like( $err, qr/cannot read the site registry/, 'naming the cause' );
};

done_testing();

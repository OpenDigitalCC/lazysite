#!/usr/bin/perl
# SM1478: the quiet rollout report lists what the UPGRADE found.
#
# SM1457 made the report the deploy's findings plus a count of the check's standing
# warnings. The 0.17.2 rollout (32 sites, run before SM1453 and SM1457) still printed about
# ninety finding lines, for three reasons this test holds:
#
#   1. the same message was several lines because a number in a count clause or the
#      order of a listed set differed ("64 ok, 4 warning(s), 0 failure(s)"; ".pdf, .txt
#      served" against ".txt, .pdf served");
#   2. one unreadable private directory was several lines, one per check that walked it,
#      none naming the check;
#   3. a site's own content warnings (a page with no description, the old "manager"
#      account, no app icons ...) were most of the lines, though not the upgrade's result.
#
# THE SPLIT IS A DECLARED LIST: a check line that matches what an upgrade finds
# (permissions, could not read, probe results, a root that did not answer, a content
# history failure, a failure) stays; a known content warning folds into one line; a line
# in neither is UNKNOWN and stays listed, never hidden. --verbose prints everything.
#
# SM1453 already reads the probe's cache verdict as a verdict (t/tools/683), so the
# "check gave no probe verdict" line of the 0.17.2 run is not made by a cache residue any
# more; the same line from a check that did not run is still one line, whatever its counts.
#
# The functions are extracted from the script and RUN, as t/tools/80 and 684 do.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir);

my $script = repo_root() . '/installers/hestia/lazysite-hestia-update-all.sh';
my $src    = do { open my $fh, '<', $script or die $!; local $/; <$fh> };
my %fn;
for my $n (qw(group_findings split_findings report_findings cli_cmd lazysite_dir)) {
    ( $fn{$n} ) = $src =~ /^(\Q$n\E\(\) \{\n.*?^\}\n)/ms;
    ok( $fn{$n}, "$n was found in the script" ) or do { done_testing; exit };
}

my $dir = site_tempdir();
my $me  = scalar getpwuid($>);
my $priv = "$dir/priv/sites";
make_path($priv);

sub report {
    my ( $verbose, @lines ) = @_;
    # Every site has a record from an earlier rollout that held nothing, so each check line is
    # CHANGED (a first rollout counts them standing, which SM1457 already reports as one count).
    my @fleet = map { sprintf 'site%02d.example', $_ } 1 .. 12;
    my @arr;
    for my $d (@fleet) {
        make_path("$dir/home/$d/public_html/lazysite");
        open my $rh, '>', "$dir/home/$d/public_html/lazysite/.rollout-check-findings" or die $!;
        print {$rh} "# lazysite rollout record: the check findings seen at the last rollout (SM1457)\n";
        close $rh;
        push @arr, "DOMAINS+=( '$d' ); DOCS+=( '$dir/home/$d/public_html' ); USERS+=( '$me' )";
    }
    open my $w, '>', "$dir/findings" or die $!;
    print {$w} "$_\n" for @lines;
    close $w;
    open my $s, '>', "$dir/r.sh" or die $!;
    print {$s} join "\n", 'set -u', 'DOMAINS=(); DOCS=(); USERS=()', @arr, "VERBOSE=$verbose", "FINDINGS_FILE='$dir/findings'",
        "export LAZYSITE_FINDINGS_DIR='$dir'", "unset FINDINGS_FULL", "LZS=/x/lazysite-cli.pl",
        'ROLLOUT_RECORD=.rollout-check-findings', @fn{qw(cli_cmd lazysite_dir group_findings split_findings report_findings)},
        'report_findings', '';
    close $s;
    return scalar `bash \Q$dir/r.sh\E 2>&1`;
}

my $TALLY = 'probe could not run: the check gave no probe verdict (exit 0): %d ok, %d warning(s), 0 failure(s)';
my $CACHE = 'a file the engine refuses is still being served to anonymous visitors: %s served, %s refused - but a file created AFTER the gate and never requested is refused';

sub denied {
    my ($what) = @_;
    return "[ warn ] $what could not read 1 directory as $me: $priv (Permission denied) - nothing below it was looked at, so this result covers the rest of the site only";
}

my @fixture = (
    # 1. counts and order
    ( map { my $i = $_; "site0$i.example\t" . sprintf( $TALLY, 60 + $i, $i, ) } 1 .. 3 ),
    "site04.example\t" . sprintf( $CACHE, '.pdf, .txt, .css, .gz', '.png, .dat' ),
    "site05.example\t" . sprintf( $CACHE, '.txt, .gz, .pdf, .css', '.dat, .png' ),
    # 2. one directory, six messages, five different walks
    "ADDRESS PROFILES: could not read 1 directory as $me: $priv (Permission denied) - so it could not check that directory",
    "EXTENSIONS: could not move $priv/ext to $priv/ext.d (Permission denied) - nothing reads it there",
    ( map {"check site06.example\t" . denied($_)} ( 'the db: template check', 'the form-pattern check', 'the protected-content check', 'the address rules check' ) ),
    # 3. content warnings, on several sites, in the check's words
    ( map { my $i = $_; "check site0$i.example\t[ warn ] $i public page(s) have no description: /a, /b" } 6 .. 8 ),
    "check site07.example\t[ warn ] this site has an account called \"manager\" - the shared role account is not a person",
    "check site09.example\t[ warn ] trusted_proxies is only safe when the front end appends the client's address; probe it",
    "check site09.example\t[ warn ] the app names no icons (app_icon_192), so the manifest has none",
    # upgrade findings that stay
    "site10.example\t[ warn ] ROUTING CHECK SKIPPED: the site root did not answer",
    "check site11.example\t[ warn ] the last content history commit failed: nothing to commit",
    # an unknown message stays listed
    "check site12.example\t[ warn ] the flux capacitor is out of true",
);
# The ADDRESS PROFILES and EXTENSIONS lines are the deploy's: label them with the site.
for (@fixture) { s/\A(ADDRESS PROFILES|EXTENSIONS):/site06.example\t$1:/ }

# --- 1. one grouped line for differing counts and orders --------------------------------
my $out = report( 0, @fixture );
my $rep = $out;

subtest 'a number in a count clause does not make a message distinct' => sub {
    my @l = grep {/no probe verdict/} split /\n/, $out;
    is( scalar @l, 1, 'three sites, three tallies: ONE line' ) or diag $out;
    like( $out, qr/^\s*\[3\] probe could not run: the check gave no probe verdict \(exit 0\): N ok, N warning\(s\), N failure\(s\)$/m, 'counted as three sites, the numbers as N' );
    like( $out, qr/the numbers \(N, in order\), by site: site01\.example 61\/1; site02\.example 62\/2; site03\.example 63\/3|by site: site01\.example 61\/1\/0/,
        'the per-site numbers are shown under it' );
};

subtest 'the order of a listed set does not make a message distinct' => sub {
    my @l = grep {/is still being served/} split /\n/, $out;
    is( scalar @l, 1, 'two sites, two orders: ONE line' ) or diag $out;
    like( $out, qr/^\s*\[2\] a file the engine refuses is still being served.*\.css, \.gz, \.pdf, \.txt served, \.dat, \.png refused/m, 'in one canonical order' );
};

# --- 2. one site, one directory, one line, naming the checks -----------------------------
subtest 'a site\'s unreadable directory is one line, naming the checks' => sub {
    my @l = grep {/Permission denied/} split /\n/, $out;
    is( scalar @l, 1, 'six messages, one directory: ONE line' ) or diag $out;
    like( $out, qr/\Q$priv\E is owned by \Q$me\E and the upgrade could not read or move under it \(Permission denied\) - run the upgrade again as root or as \Q$me\E; checks that could not look: .*address profiles/,
        'it names the directory, the owner, the way out and the checks' ) or diag $out;
    for my $c ( 'db: template check', 'form-pattern check', 'protected-content check', 'address rules check', 'extensions' ) {
        like( $out, qr/checks that could not look: [^\n]*\Q$c\E/, "$c is named" );
    }
    like( $out, qr/sites: site06\.example/, 'and the site' );
};

# --- 3. content warnings are one line; unknown stays listed --------------------------------
subtest 'site-content warnings are one line; what is not known to be content stays' => sub {
    like( $out, qr/^  4 sites have content warnings - .+ check --domain DOMAIN shows each: site06\.example, site07\.example, site08\.example, site09\.example \(full list: \S+\)$/m,
        'one line, with the count, the command and the sites' ) or diag $out;
    unlike( $out, qr/have no description|account called|trusted_proxies|names no icons/, 'no content warning is listed' );
    like( $out, qr/the flux capacitor is out of true\s+sites: site12\.example/, 'an unknown check message is still listed' ) or diag $out;
    like( $out, qr/ROUTING CHECK SKIPPED: the site root did not answer\s+sites: site10\.example/, 'the root that did not answer stays' );
    like( $out, qr/the last content history commit failed.*\n\s+sites: site11\.example/, 'a content history failure stays' ) or diag $out;
    my ($file) = $out =~ /full list: ([^\s)]+)/;
    my $full = defined $file && -f $file ? do { open my $fh, '<', $file or die; local $/; <$fh> } : '';
    like( $full, qr/^site07\.example\t\w+\t\[ warn \] 7 public page\(s\) have no description/m, 'the full list holds every content line' ) or diag $out;
    my $n = () = split /\n/, $out;
    cmp_ok( $n, '<=', 24, 'and the report is short' ) or diag $out;
};

# --- 4. --verbose is unchanged --------------------------------------------------------------
subtest '--verbose prints everything, as it did' => sub {
    my $v = report( 1, @fixture );
    like( $v, qr/have no description/, 'the content warnings are printed' );
    like( $v, qr/account called/, 'all of them' );
    unlike( $v, qr/have content warnings/, 'and nothing is summarised' );
    like( $v, qr/the flux capacitor/, 'the unknown message too' );
};

done_testing();

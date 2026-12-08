#!/usr/bin/perl
# SM971: THE GATE TESTS THE RELEASE MATERIAL; THE BUILD COMMITS IT, ONCE, OR NOT AT ALL.
#
# release.sh gate writes the release material into its stage before the suite
# runs, so it gates what will ship and main can pass at any moment - there is no
# rehearsal any more. release.sh build makes ONE release commit on top of main
# from a passing receipt, checks it touches only release material and that the
# lints reading that material pass, packages it, tags it LOCALLY and moves main
# to it - and on any failure leaves main and the tags as they were.
#
# Driven here end to end: the REAL release.sh, release-material.pl and
# bump-version.pl in a scratch repository, with stand-ins for everything slow
# or host-bound (the suite is a handful of stub tests, the bench, coverage,
# compliance, manifest, SBOM and man pages are one-liners, LAZYSITE_SKIP_DEB=1).
# No real gate, coverage run or push happens.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use File::Copy qw(copy);
use File::Spec;
use Digest::SHA qw(sha256_hex);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root run_cmd);
use RecorderCopy qw(copy_recorder);

my $root = repo_root();
plan skip_all => 'setsid missing' unless grep { -x "$_/setsid" } split /:/, $ENV{PATH};

sub spit {
    my ( $p, $t ) = @_;
    ( my $d = $p ) =~ s{/[^/]+$}{};
    make_path($d);
    open my $f, '>', $p or die "$p: $!";
    print {$f} $t;
    close $f;
}
sub slurp { open my $f, '<', $_[0] or return ''; local $/; my $t = <$f>; close $f; $t }
# SM1083: Devel::Cover (PERL5OPT) prints "Devel::Cover: Deleting old coverage for
# changed file ..." to stderr, which run_cmd folds into the output. Not the test's business.
sub git { my ( $d, @a ) = @_; my $o = run_cmd( 'git', '-C', $d, @a ); die "git @a: $o" if $?; $o =~ s/^Devel::Cover:[^\n]*\n?//mg; chomp $o; $o }

# SM1083: the nested builds' stage is on DISK when /tmp is a RAM-backed tmpfs: a
# gate under instrumentation left 431k inodes there and release.sh refuses under 500k.
my $STAGE_DIR = ( run_cmd( 'stat', '-f', '-c', '%T', File::Spec->tmpdir ) =~ /tmpfs|ramfs/ && -d '/var/tmp' && -w '/var/tmp' ) ? '/var/tmp' : undef;

sub commit { my ( $d, $m ) = @_; git( $d, 'add', '-A' ); git( $d, 'commit', '-q', '-m', $m ); git( $d, 'rev-parse', 'HEAD' ) }

# Gate tools the release refuses to run without - stubs, so the host's own
# copies (or their absence) decide nothing here.
my $BIN = tempdir( CLEANUP => 1 );
for my $t (qw(perlcritic perltidy shellcheck)) { spit( "$BIN/$t", "#!/bin/sh\nexit 0\n" ); chmod 0755, "$BIN/$t" }

my %STANDIN = (
    'tools/import-field-practice.pl' => <<'PL',
use strict; use warnings; use File::Basename qw(dirname); use Cwd qw(abs_path);
my %o = @ARGV; my $root = dirname( dirname( abs_path($0) ) );
open my $f, '>', "$root/starter/lazysite/templates/docs/ai-briefing-practice.md" or die;
print {$f} "engine-version: $o{'--engine-version'}\n";
PL
    'tools/gen-doc-index.pl' => <<'PL',
use strict; use warnings; use File::Basename qw(dirname); use Cwd qw(abs_path);
my $root = dirname( dirname( abs_path($0) ) );
open my $i, '<', "$root/docs/FEATURES.md" or die; my ($s) = grep { /^subtitle:/ } <$i>;
open my $f, '>', "$root/docs/INDEX.md" or die; print {$f} "index of: $s";
PL
    'tools/lazysite-compliance.pl' => "print qq{compliance: stand-in\\n};\n",
    # SM1305: as the real one does (t/tools/29), the key only with the flag.
    'tools/build-manifest.pl' => "my \$sc = grep { \$_ eq '--security-critical' } \@ARGV;\n"
        . "my %o = grep { \$_ ne '--security-critical' } \@ARGV; open my \$f, '>', \$o{'--out'} or die;\n"
        . "print {\$f} \$sc ? qq({\"security_critical\":true}\\n) : \"{}\\n\";\n",
    'tools/manifest-to-sbom.pl' => "shift; my %o = \@ARGV; open my \$f, '>', \$o{'--out'} or die; print {\$f} \"{}\\n\";\n",
    'tools/gen-manpages.pl' => "use File::Path qw(make_path); make_path(\$ARGV[0]); open my \$f, '>', \"\$ARGV[0]/x.1\" or die; print {\$f} \".TH X 1\\n\";\n",
    'tools/bench.pl'           => "print qq{bench: stand-in\\n};\n",
    'tools/coverage-inputs.pl' => "print qq{" . ( 'c' x 64 ) . " 1\\n};\n",
    'tools/coverage.sh' => "echo 'coverage: all measured production CGIs at or above the floor (stand-in)'\n",
);

my $LINT = "use Test::More; ok( !\$ENV{STUB_LINT_FAIL}, 'a release-material check (stub)' ); done_testing;\n";

sub repo {
    my (%o) = @_;
    my $d = tempdir( CLEANUP => 1 );
    git( $d, 'init',   '-q',         '-b', 'main' );
    git( $d, 'config', 'user.email', 't@example.invalid' );
    git( $d, 'config', 'user.name',  't' );
    make_path("$d/tools");
    copy( "$root/tools/$_", "$d/tools/$_" ) or die "$_: $!" for qw(release.sh release-material.pl bump-version.pl heavy-lock.sh test-file-limit.sh);
copy_recorder( $root, $d );    # SM1548
    chmod 0755, "$d/tools/test-file-limit.sh";    # n984: prove runs every file through it (--exec)
    spit( "$d/$_", $STANDIN{$_} ) for keys %STANDIN;
    spit( "$d/$_", $LINT ) for map { "$_-stub.t" } split /\n/, run_cmd( $^X, "$root/tools/release-material.pl", '--lints' ) =~ s/-[^\n]*\.t$/-/mgr;
    # The suite proves it ran on the tree WITH the release material in it.
    spit( "$d/t/unit/00-the-stage-carries-the-material.t", <<'T' );
use Test::More;
open my $v, '<', 'VERSION' or die; chomp( my $ver = <$v> );
open my $c, '<', 'CHANGELOG.md' or die; my $cl = do { local $/; <$c> };
is( $ver, $ENV{STUB_WANT_VERSION} // $ver, 'VERSION is the version being gated' );
like( $cl, qr/^## \Q$ver\E - [A-Z]+: gated before its notes were written/m, 'the section is written' );
done_testing;
T
    spit( "$d/dist/config/sbom-deps.json", "{}\n" );
    spit( "$d/.gitignore",                 "tmp/\ndist/*.tar.gz\ndist/*.sha256\n" );
    spit( "$d/VERSION",                    "0.1.0\n" );
    spit( "$d/NEXT_VERSION",               "0.1.1\n" );
    spit( "$d/docs/FEATURES.md",
        "---\nsubtitle: \"Everything - as of v0.1.0\"\n---\n\nNewest first; releases are git tags.\n\n- **0.1.0** (2026-01-01, edge) - **One.**\n" );
    spit( "$d/docs/releases/CHANGELOG-archive.md", "---\ntitle: \"Archive\"\n---\n\n## 0.0.1 - EDGE: old (2025-01-01)\n" );
    spit( "$d/docs/releases/GATE-LOG.md", "| Version | Channel | Commit | Files | Tests | Gated (UTC) |\n|---|---|---|---|---|---|\n" );
    spit( "$d/docs/INDEX.md",                        "index\n" );
    spit( "$d/starter/lazysite/templates/docs/ai-briefing-practice.md", "engine-version: 0.1.0\n" );
    spit( "$d/download/README.md",             "The 0.1.0 set: lazysite-0.1.0.tar.gz\n" );
    spit( "$d/download/lazysite-0.1.0.tar.gz", "old\n" );
    spit( "$d/CHANGELOG.md", "## Unreleased\n\n## 0.1.0 - EDGE: one (2026-01-01)\n\n- SM1 (abcdef12) **one.**\n" );
    commit( $d, 'the first release' );
    git( $d, 'tag', '-a', 'v0.1.0', '-m', 'v0.1.0' );
    spit( "$d/CHANGELOG.md", "## Unreleased\n\n- SM2 (PENDING) **two.**\n\n## 0.1.0 - EDGE: one (2026-01-01)\n\n- SM1 (abcdef12) **one.**\n" );
    commit( $d, 'SM2' );
    return $d;
}

# A receipt as a passing gate leaves it, for main's tip unless told otherwise.
sub receipt {
    my ( $d, %o ) = @_;
    my $tool = sha256_hex( slurp("$d/tools/release-material.pl") );
    my $dir  = "$d/tmp/release-gate/" . ( $o{version} // '0.1.1' );
    make_path($dir);
    spit( "$dir/coverage-last.json", qq({"inputs_digest":"c","result":"pass"}\n) );
    my %f = ( sha => git( $d, 'rev-parse', 'main' ), version => '0.1.1', channel => 'edge', files => 10,
        tests => 20, result => 'pass', coverage => 'reused', coverage_from => 'sha=x', material_tool => $tool,
        finished => 'now', host => 'rig-host', %o );
    $f{tree} = git( $d, 'rev-parse', "$f{sha}^{tree}" ) if !exists $f{tree} && defined $f{sha};    # SM1545
    delete $f{$_} for grep { !defined $f{$_} } keys %f;
    spit( "$dir/receipt", join '', map { "$_=$f{$_}\n" } sort keys %f );
    return $f{sha};
}

my $NOTES = tempdir( CLEANUP => 1 ) . '/notes.txt';
spit( $NOTES, "Subtitle: the second thing works\nFeatures: Two works (SM2).\nAssisted-by: Claude:test-model\n"
        . "Claude-Session: https://example.invalid/s\n\nlazysite 0.1.1 (edge)\n\nThe annotation.\n" );

sub release {
    my ( $d, @args ) = @_;
    my $stage = tempdir( CLEANUP => 1, ( $STAGE_DIR ? ( DIR => $STAGE_DIR ) : () ) );
    local $ENV{PATH}              = "$BIN:$ENV{PATH}";
    local $ENV{LAZYSITE_SKIP_DEB} = 1;
    local $ENV{STUB_WANT_VERSION} = '0.1.1';
    my $out = run_cmd( 'bash', "$d/tools/release.sh", @args, '--stage-dir', $stage );
    return ( $? >> 8, $out );
}
sub tags { git( $_[0], 'tag', '-l', 'v0.1.1' ) }

# Ruling 256 (2026-11-15): coverage for certified only. The stand-in coverage.sh
# prints the pass line when it runs, so the receipt says whether it did.
subtest 'the coverage stage runs for certified only, or when forced' => sub {
    my $d    = repo();
    my $main = git( $d, 'rev-parse', 'main' );
    my ( $rc, $out ) = release( $d, 'gate', '0.1.1', '--commit', $main );
    is( $rc, 0, 'an edge gate passes' ) or diag($out);
    my $r = slurp("$d/tmp/release-gate/0.1.1/receipt");
    like( $r, qr/^coverage=not run \(channel edge; certified only, ruling 256\)$/m, 'with coverage not run, and the ruling named' );
    like( $r,   qr/^coverage_from=none$/m,                  'from nowhere' );
    like( $out, qr/^==> coverage: not run \(channel edge/m, 'said in the gate output' );
    unlike( $out, qr/coverage\.sh --check \(instrumented/, 'and the stage was not started' );
    like( slurp("$d/tmp/release-gate/0.1.1/coverage.txt"), qr/^coverage: not run/, 'the coverage log says so too' );

    ( $rc, $out ) = release( $d, 'gate', '0.1.1', '--commit', $main, '--beta' );
    is( $rc, 0, 'a beta gate passes' ) or diag($out);
    like( slurp("$d/tmp/release-gate/0.1.1/receipt"), qr/^coverage=not run \(channel beta;/m, 'beta: not run either' );

    ( $rc, $out ) = release( $d, 'gate', '0.1.1', '--commit', $main, '--final' );
    is( $rc, 0, 'a stable gate passes' ) or diag($out);
    like( slurp("$d/tmp/release-gate/0.1.1/receipt"), qr/^coverage=not run \(channel stable;/m, 'stable: not run either (ruling 256)' );
    unlike( $out, qr/coverage\.sh --check \(instrumented/, 'and the stage was not started' );

    ( $rc, $out ) = release( $d, 'gate', '0.1.1', '--commit', $main, '--certified' );
    is( $rc, 0, 'a certified gate passes' ) or diag($out);
    like( slurp("$d/tmp/release-gate/0.1.1/receipt"), qr/^coverage=measured$/m, 'certified: the stage ran and measured' );
    like( $out, qr/coverage\.sh --check \(instrumented/, 'and said it was starting' );

    {
        local $ENV{LAZYSITE_COVER_FORCE} = 1;
        ( $rc, $out ) = release( $d, 'gate', '0.1.1', '--commit', $main );
        is( $rc, 0, 'an edge gate with LAZYSITE_COVER_FORCE=1 passes' ) or diag($out);
        like( slurp("$d/tmp/release-gate/0.1.1/receipt"), qr/^coverage=measured$/m, 'and measured: FORCE runs it on any channel' );
    }
};

subtest 'build takes a receipt without coverage for edge, refuses it for certified' => sub {
    my $d    = repo();
    my $main = git( $d, 'rev-parse', 'main' );
    my ( $rc, $out ) = release( $d, 'gate', '0.1.1', '--commit', $main );
    is( $rc, 0, 'an edge gate (no coverage) passes' ) or diag($out);
    ( $rc, $out ) = release( $d, 'build', '0.1.1', '--notes', $NOTES );
    is( $rc, 0, 'the edge build accepts the receipt' ) or diag($out);
    like( $out, qr/^==>   coverage: not run \(channel edge/m, 'saying coverage was not run' );

    my $e = repo();
    $main = git( $e, 'rev-parse', 'main' );
    ( $rc, $out ) = release( $e, 'gate', '0.1.1', '--commit', $main, '--certified' );
    is( $rc, 0, 'a certified gate passes' ) or diag($out);
    my $rf = "$e/tmp/release-gate/0.1.1/receipt";
    spit( $rf, slurp($rf) =~ s/^coverage=measured$/coverage=not run (channel certified; hand-edited)/mr );
    ( $rc, $out ) = release( $e, 'build', '0.1.1', '--notes', $NOTES, '--certified' );
    is( $rc, 1, 'a certified build refuses a receipt whose gate ran no coverage' );
    like( $out, qr/ran no coverage \(not run \(channel certified; hand-edited\)\);\nrelease\.sh: a certified release needs the coverage stage\. Gate again: tools\/gate-main\.sh --version 0\.1\.1 --certified/, 'and says how to get one' );
    is( tags($e), '', 'nothing is tagged' );
};

subtest 'the gate writes the release material into its stage and gates that tree' => sub {
    my $d    = repo();
    my $main = git( $d, 'rev-parse', 'main' );
    my ( $rc, $out ) = release( $d, 'gate', '0.1.1', '--commit', $main );
    is( $rc, 0, 'the gate passes' ) or diag($out);
    my $r = slurp("$d/tmp/release-gate/0.1.1/receipt");
    like( $r, qr/^sha=$main$/m,   'a receipt for the commit' );
    like( $r, qr/^result=pass$/m, 'that passed' );
    my $tool = sha256_hex( slurp("$d/tools/release-material.pl") );
    like( $r, qr/^material_tool=$tool$/m,          'naming the generator it ran' );
    like( $r, qr/^material_commit=[0-9a-f]{40}$/m, 'and the stage commit holding its output' );
    like( slurp("$d/tmp/release-gate/0.1.1/suite.txt"), qr/00-the-stage-carries-the-material\.t \.+ ok/,
        'the suite ran on the tree with VERSION 0.1.1 and the section written' );
    like( slurp("$d/tmp/release-gate/0.1.1/material.txt"), qr/CHANGELOG\.md/, 'the material is beside the receipt' );
    is( git( $d, 'rev-parse', 'main' ),        $main, 'main is untouched' );
    is( git( $d, 'status',    '--porcelain' ), '',    'and so is the checkout' );
    is( tags($d), '', 'and nothing is tagged' );
    ( $rc, $out ) = release( $d, 'gate', '0.1.1', '--rehearse' );
    is( $rc, 2, 'there is no rehearsal: --rehearse is an unknown flag' );
};

subtest 'build: one release commit on main, tagged, from the receipt' => sub {
    my $d     = repo();
    my $gated = receipt($d);
    my ( $rc, $out ) = release( $d, 'build', '0.1.1', '--notes', $NOTES );
    is( $rc, 0, 'the build passes' ) or return diag($out);
    my $rel = git( $d, 'rev-parse', 'v0.1.1^{commit}' );
    is( git( $d, 'rev-parse', 'main' ),  $rel,   'main IS the release commit' );
    is( git( $d, 'rev-parse', "$rel^" ), $gated, 'on top of the gated main' );
    my %allowed = map { $_ => 1 } split /\n/, run_cmd( $^X, "$d/tools/release-material.pl", '--paths' );
    my @paths = split /\n/, git( $d, 'diff', '--name-only', $gated, $rel );
    is_deeply( [ grep { !$allowed{$_} } @paths ], [], 'touching release material only' );
    ok( ( grep { $_ eq 'docs/releases/GATE-LOG.md' } @paths ), 'the GATE-LOG row is IN the release commit' );
    ok( ( grep { $_ eq 'dist/config/coverage-last.json' } @paths ), 'and so is the coverage record' );
    like( slurp("$d/docs/releases/GATE-LOG.md"), qr/^\| 0\.1\.1 \| edge \| `$gated` \| 10 \| 20 \|/m,
        'the row names the gated commit and its counts' );
    like( slurp("$d/CHANGELOG.md"), qr/^## 0\.1\.1 - EDGE: the second thing works \(\d{4}-\d\d-\d\d\)$/m,
        'the section has the notes\' subtitle' );
    is( slurp("$d/VERSION"), "0.1.1\n", 'the checkout on main moved with it' );
    my $msg = git( $d, 'log', '-1', '--format=%B', $rel );
    like( $msg, qr/^lazysite 0\.1\.1 \(edge\): the second thing works$/m, 'the commit is named' );
    like( $msg, qr/\n\nAssisted-by: Claude:test-model\nClaude-Session: https:\/\/example\.invalid\/s\n*\z/,
        'and ends with the trailers from the notes' );
    like( git( $d, 'tag', '-l', '--format=%(contents)', 'v0.1.1' ), qr/\Alazysite 0\.1\.1 \(edge\)\n\nThe annotation\.\n*\z/,
        'the tag is annotated with the notes\' body' );
    ok( -f "$d/dist/lazysite-0.1.1.tar.gz", 'the tarball is in dist/' );
    is( git( $d, 'worktree', 'list', '--porcelain' ) =~ tr/\n// > 4 ? 'stale' : 'clean', 'clean',
        'the build worktree is gone' );
    like( $out, qr/tools\/release\.sh publish 0\.1\.1/, 'and it names the release manager\'s step' );
};

# SM1305 (ruling 41b): a security release is cut by release.sh, which had no way
# to ask build-manifest.pl for "security_critical": true - the declaration
# `lazysite upgrade --all --force-security` refuses to act without. The shipped
# manifest is read back from the tarball, where the installer reads it.
# SM1314 (ruling 45): on stable, which is where a security release is cut.
subtest 'build --security-critical marks the shipped manifest; a build without it does not' => sub {
    for my $sc ( 0, 1 ) {
        my $d = repo();
        receipt( $d, channel => 'stable' );
        my ( $rc, $out ) = release( $d, 'build', '0.1.1', '--notes', $NOTES, '--final', ( $sc ? '--security-critical' : () ) );
        is( $rc, 0, ( $sc ? 'with' : 'without' ) . ' the flag, the build passes' ) or return diag($out);
        my $m = run_cmd( 'tar', '-xzOf', "$d/dist/lazysite-0.1.1.tar.gz", 'lazysite-0.1.1/release-manifest.json' );
        if ($sc) {
            like( $m, qr/"security_critical":true/, 'the manifest declares the release security-critical' );
            like( $out, qr/^==> build-manifest\.pl \(channel: stable, security-critical\)$/m, 'and the build says so' );
        }
        else {
            unlike( $m, qr/security_critical/, 'the manifest carries no security_critical key' );
            like( $out, qr/^==> build-manifest\.pl \(channel: stable\)$/m, 'and the build names the channel only' );
        }
    }
};

# SM1314 (ruling 45): 0.16.2 was cut security-critical on EDGE, so the standard
# deploy reached the edge sites only and the rest were pushed by hand. A
# security release is cut on stable; below it the build refuses, before a
# receipt is read, and main and the tags are as they were.
subtest 'build --security-critical refuses below stable, and says why' => sub {
    for my $ch ( [ 'edge' ], [ 'beta', '--beta' ] ) {
        my ( $name, @flag ) = @$ch;
        my $d    = repo();
        my $main = git( $d, 'rev-parse', 'main' );
        receipt( $d, channel => $name );
        my ( $rc, $out ) = release( $d, 'build', '0.1.1', '--notes', $NOTES, @flag, '--security-critical' );
        is( $rc, 2, "a $name build with --security-critical is refused" ) or diag($out);
        like( $out, qr/--security-critical needs --final: a security release is cut on\nrelease\.sh: stable, so the standard deploy reaches every site \(ruling 45\)\./,
            'saying a security release is cut on stable so the standard deploy reaches every site' );
        like( $out, qr/This \Q$name\E cut would reach only the sites that take \Q$name\E builds\./, 'and what this one would reach' );
        is( git( $d, 'rev-parse', 'main' ), $main, 'main is untouched' );
        is( tags($d), '', 'and no tag is made' );
    }
    my $d = repo();
    receipt( $d, channel => 'certified' );
    my ( $rc, $out ) = release( $d, 'build', '0.1.1', '--notes', $NOTES, '--certified', '--security-critical' );
    unlike( $out, qr/--security-critical needs --final/, 'certified, above stable, is not refused for it' );
};

# Q16e (ruled 2026-10-11, "queue the dist fix"): a build run from a git
# worktree wrote its tarball, debs and skill zip to THAT worktree's dist/. The
# deploy monitor watches the main checkout's dist/, so 0.15.3 and 0.15.4 never
# reached it. The packages go where the receipts are: STATE_ROOT, the main
# checkout (Q14b), wherever release.sh runs from.
subtest 'build from a worktree leaves its packages in the main checkout\'s dist/' => sub {
    my $d = repo();
    receipt($d);
    my $wt = tempdir( CLEANUP => 1 ) . '/wt';
    git( $d, 'worktree', 'add', '-q', '--detach', $wt, 'main' );
    my $stage = tempdir( CLEANUP => 1, ( $STAGE_DIR ? ( DIR => $STAGE_DIR ) : () ) );
    local $ENV{PATH}              = "$BIN:$ENV{PATH}";
    local $ENV{LAZYSITE_SKIP_DEB} = 1;
    local $ENV{STUB_WANT_VERSION} = '0.1.1';
    my $out = run_cmd( 'bash', "$wt/tools/release.sh", 'build', '0.1.1', '--notes', $NOTES, '--stage-dir', $stage );
    is( $? >> 8, 0, 'the build passes' ) or return diag($out);
    ok( -f "$d/dist/lazysite-0.1.1.tar.gz", 'the tarball is in the main checkout\'s dist/' );
    ok( -f "$d/dist/lazysite-0.1.1.tar.gz.sha256", 'and its checksum' );
    ok( !-e "$wt/dist/lazysite-0.1.1.tar.gz",      'and not in the worktree\'s' );
    like( $out, qr/tarball:\s+\Q$d\E\/dist\/lazysite-0\.1\.1\.tar\.gz/, 'and the summary names where it is' );
};

subtest 'build moves the main ref when main is checked out nowhere' => sub {
    my $d = repo();
    receipt($d);
    git( $d, 'checkout', '-q', '-b', 'elsewhere' );
    my ( $rc, $out ) = release( $d, 'build', '0.1.1', '--notes', $NOTES );
    is( $rc, 0, 'the build passes' ) or return diag($out);
    is( git( $d, 'rev-parse', 'main' ), git( $d, 'rev-parse', 'v0.1.1^{commit}' ), 'main is the release commit' );
    is( git( $d, 'branch', '--show-current' ), 'elsewhere', 'and the checkout was left where it was' );
};

# Each refusal: exit non-zero, a reason, main where it was and no tag.
sub refused {
    my ( $name, $d, $want, @env ) = @_;
    my $main = git( $d, 'rev-parse', 'main' );
    local %ENV = ( %ENV, @env );
    my ( $rc, $out ) = release( $d, 'build', '0.1.1', '--notes', $NOTES );
    isnt( $rc, 0, "$name: refused" );
    like( $out, $want, "$name: saying why" ) or diag($out);
    is( git( $d, 'rev-parse', 'main' ), $main, "$name: main is unchanged" );
    is( tags($d),                       '',    "$name: nothing is tagged" );
}

subtest 'build refuses a main that moved past its gate, unless only release material moved' => sub {
    my $d = repo();
    receipt($d);
    spit( "$d/tools/new-tool.pl", "1;\n" );
    commit( $d, 'a landing after the gate' );
    refused( 'moved', $d, qr/changed\s+.*more than release material.*\n.*tools\/new-tool\.pl/s );

    my $e     = repo();
    my $gated = receipt($e);
    spit( "$e/docs/FEATURES.md", slurp("$e/docs/FEATURES.md") . "\n" );
    commit( $e, 'a FEATURES fix after the gate' );
    my ( $rc, $out ) = release( $e, 'build', '0.1.1', '--notes', $NOTES );
    is( $rc, 0, 'a main moved only in release material is built' ) or diag($out);
    like( $out, qr/moved past the gated commit .* only in release material/, 'saying so' );
    is( git( $e, 'rev-parse', 'v0.1.1^{commit}^' ), git( $e, 'rev-parse', 'main^' ), 'on top of main as it is' );
    like( slurp("$e/docs/releases/GATE-LOG.md"), qr/`$gated`/, 'and the row still names the gated commit' );
};

subtest 'build refuses a release commit that touches anything else' => sub {
    my $d = repo();
    # A generator that also writes outside the allowlist, AFTER its own check
    # has passed - so it is the build's check that must catch it.
    my $gen = slurp("$d/tools/release-material.pl");
    $gen =~ s/^(print "release-material: \$_\\n" for \@said;)$/$1\nopen my \$x, '>', "\$DIR\/extra.txt" or die;\nclose \$x;/m
        or die 'the generator\'s last line moved';
    spit( "$d/tools/release-material.pl", $gen );
    commit( $d, 'a generator that strays' );
    receipt($d);
    refused( 'outside', $d, qr/outside the release-material allowlist:\s*\nrelease\.sh: extra\.txt/ );
};

subtest 'build refuses when a check on the release material fails' => sub {
    my $d = repo();
    receipt($d);
    refused( 'lint', $d, qr/a check on the release material failed/, STUB_LINT_FAIL => 1 );
};

subtest 'build refuses a receipt that does not cover this build' => sub {
    my $d = repo();
    refused( 'no receipt', $d, qr/no gate receipt for 0\.1\.1/ );
    receipt( $d, material_tool => undef );
    refused( 'pre-SM971 receipt', $d, qr/does not match this build/ );
    receipt( $d, channel => 'beta' );
    refused( 'other channel', $d, qr/does not match this build/ );
    receipt($d);
    spit( "$d/../no-attribution-$$.txt", "Subtitle: s\nFeatures: f\n\nbody\n" );
    my ( $rc, $out ) = release( $d, 'build', '0.1.1', '--notes', "$d/../no-attribution-$$.txt" );
    is( $rc, 2, 'notes with no Assisted-by are refused' );
    like( $out, qr/no 'Assisted-by:' header/, 'naming the header' );
    unlink "$d/../no-attribution-$$.txt";
    spit( "$d/VERSION", "dirty\n" );
    refused( 'dirty main', $d, qr/main is checked out at .* with uncommitted changes/ );
};

subtest 'a stable cut adds the download set as a second commit; the tag stays on the release' => sub {
    my $d = repo();
    receipt( $d, channel => 'stable' );
    my ( $rc, $out ) = release( $d, 'build', '0.1.1', '--notes', $NOTES, '--final' );
    is( $rc, 0, 'the build passes' ) or return diag($out);
    my $rel  = git( $d, 'rev-parse', 'v0.1.1^{commit}' );
    my $main = git( $d, 'rev-parse', 'main' );
    is( git( $d, 'rev-parse', 'main^' ), $rel, 'main is one commit past the tagged release commit' );
    is( git( $d, 'diff', '--name-only', $rel, $main ) =~ s{download/[^\n]*\n?}{}gr, '', 'touching download/ only' );
    ok( -f "$d/download/lazysite-0.1.1.tar.gz",  'the new tarball is there' );
    ok( !-e "$d/download/lazysite-0.1.0.tar.gz", 'the old one is gone' );
    like( slurp("$d/download/README.md"), qr/The 0\.1\.1 set: lazysite-0\.1\.1\.tar\.gz/, 'and the README names it' );
};

done_testing();

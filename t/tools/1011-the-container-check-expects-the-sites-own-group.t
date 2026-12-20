#!/usr/bin/perl
#
# SM1603: THE CONTAINER CHECK EXPECTS THE GROUP THE SITE IS RUN IN.
#
# In the shared container every site is its own uid and gid (uids.conf, gid = uid). `lazysite-sites
# check NAME` ran the check with no group, so it held every store to www-data and reported 24
# failures on a site that serves. The expected group is now the one the installer was told as
# --serving-group, asked of the one place that says it: `lazysite-spawn group NAME`.
#
#   - the spawner says the site's gid, from uids.conf, and refuses a name that has none;
#   - `lazysite-sites check` hands the check that group (a recording stand-in for the check shows
#     what it was given: the uid from uids.conf, never www-data);
#   - on a site laid in that group, the REAL check reports 0 failures (the test user's own group
#     stands in for the site's, which a test cannot give a file: LAZYSITE_SERVING_GROUP, read by
#     the spawner alone).
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use File::Temp ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper     qw(repo_manifest_guard repo_root site_tempdir);
use PreRenameSite  qw(slurp spit);
use PayloadStage   qw(make_stage make_writable);
use ContainerStubs ();

my $root  = repo_root();
my $pkg   = "$root/installers/docker";
my $spawn = "$pkg/lazysite-spawn";
my $t     = site_tempdir() =~ s{/site/public_html\z}{}r;
my %STUB  = ContainerStubs::env( $t, $spawn );
my $MF    = repo_manifest_guard();
my $image = make_stage( $MF->path, image => 1, links => [qw(form-handler payment-demo)] );
END { make_writable($image) if $image }

my $gid   = ( split ' ', $( )[0];
my $gname = getgrgid($gid);
TestHelper::cannot_run('the test user\'s group has no name here') unless defined $gname;

my $sites = "$t/sites";
make_path($sites);
spit( "$sites/sites.conf", "g3 g3.example.test\n" );

sub tool {
    my ( $env, @cmd ) = @_;
    local %ENV = ( %ENV, %STUB, LAZYSITE_SITES => $sites, LAZYSITE_PERL => $^X, LAZYSITE_ENGINE => $image,
        LAZYSITE_LEGACY_UID => $<, LAZYSITE_LEGACY_GID => $gid, %{$env} );
    delete $ENV{PERL5LIB};
    my $c   = join ' ', map { quotemeta } @cmd;
    my $out = `$c 2>&1`;
    return ( $? >> 8, $out );
}
my $nogroup = { LAZYSITE_SERVING_GROUP => '' };

# ---- the spawner: the one place ----
my ( $prc, $pout ) = tool( $nogroup, $^X, $spawn, 'prepare', 'g3' );
is( $prc, 0, 'the site is prepared (a uid is allocated)' ) or diag $pout;
chomp( my $uid = $pout );
like( $uid, qr/\A2\d{4}\z/, 'its uid is from the container range' );
my ( $grc, $gout ) = tool( $nogroup, $^X, $spawn, 'group', 'g3' );
is( $grc,  0,        'the spawner says the site\'s group' ) or diag $gout;
is( $gout, "$uid\n", 'it is the uid from uids.conf (gid = uid)' );
my ( $nrc, $nout ) = tool( $nogroup, $^X, $spawn, 'group', 'nobody-here' );
isnt( $nrc, 0, 'a name with no uid is refused, not given one' );
like( $nout, qr/no uid/, 'and the refusal says so' );
ok( slurp("$sites/uids.conf") !~ /nobody-here/, 'and none was allocated' );

# ---- the check is handed that group ----
subtest 'lazysite-sites check hands the check the site\'s own group' => sub {
    my $eng = "$t/rec-engine";
    make_path("$eng/tools");
    spit( "$eng/tools/lazysite-check.pl", "print join(' ', \@ARGV), \"\\n\";\nexit 0;\n" );
    my ( $rc, $out ) = tool( { %{$nogroup}, LAZYSITE_ENGINE => $eng }, 'bash', "$pkg/lazysite-sites", 'check', 'g3' );
    is( $rc, 0, 'check runs' ) or diag $out;
    like( $out, qr/--group \Q$uid\E\b/, "the check is told --group $uid" );
    unlike( $out, qr/www-data/, 'and never www-data' );
};

# ---- the real check, on a site laid in its group ----
subtest 'the real check reports 0 failures on a site in its own group' => sub {
    my $html = "$sites/g3/html";
    ok( -d $html && -d "$sites/g3/html-lazysite", 'the folder and its trees exist' );
    local $ENV{PERL5LIB};
    delete $ENV{PERL5LIB};
    my ( $irc, $iout ) = tool( {}, $^X, "$image/install.pl", '--docroot', $html, '--cgibin', $image,
        '--mode', 'provision', '--engine', 'shared', '--health-check-by-caller', '--serving-group', $gname );
    is( $irc, 0, 'the site is provisioned in that group' ) or diag $iout;
    my ( $rc, $out ) = tool( { LAZYSITE_SERVING_GROUP => $gname }, 'bash', "$pkg/lazysite-sites", 'check', 'g3' );
    like( $out, qr/\b0 failure\(s\)/, 'lazysite-sites check reports 0 failures' ) or diag $out;
    is( $rc, 0, 'and exits 0' );
    unlike( $out, qr/expected www-data/, 'and holds nothing to www-data' );
};

# ---- a group that cannot be read is a refusal, never an empty group ----
subtest 'an empty answer from the spawner is refused wherever it is used' => sub {
    my $stub = "$t/spawn-says-nothing.pl";
    spit( $stub, "exit 0;\n" );
    my ( $rc, $out ) = tool( { %{$nogroup}, LAZYSITE_SPAWN => $stub }, 'bash', "$pkg/lazysite-sites", 'check', 'g3' );
    isnt( $rc, 0, 'lazysite-sites check refuses' );
    like( $out, qr/could not be read/, 'and says why' );

    my $ep = slurp("$pkg/entrypoint.sh");
    $ep =~ /^(serving_group\(\) \{.*?^\})/ms or die 'no serving_group in the entrypoint';
    my $fn     = $1;
    my $script = "$t/sg.sh";
    spit( $script, "spawn() { :; }\n$fn\nout=\$(serving_group g3)\necho \"rc=\$? out=[\$out]\"\n" );
    my $r = `bash \Q$script\E 2>&1`;
    like( $r, qr/\Arc=1 out=\[\]/, 'the entrypoint\'s serving_group fails and prints nothing for an empty answer' );
    like( $ep, qr/health_failures\(\) \{.*?--group "\$group"/s, 'health_failures asks the check for the site\'s own group' );
    unlike( $ep, qr/--serving-group "\$\(serving_group/, 'and the install is never handed an unchecked group' );
};

done_testing();

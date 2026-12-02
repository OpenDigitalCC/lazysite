#!/usr/bin/perl
#
# n960 / SM1540 step 3 (ruling 358): THE DEB'S ROLLOUT DOES WHAT THE UPDATER DOES, THE FINDINGS.
#
# What the rollout collects while it runs and reports at the end - the captured run of one
# command, the findings it keeps, the sort of them into the deploy's findings and each site's
# standing check warnings, the report, the record of the last rollout each site keeps, the repair's
# settling of a site, the front end's exposure and its rebuild - run here as the shell function of
# lazysite-hestia-update-all.sh and the Perl sub of the same name in lazysite-hestia-domain against
# one fixture (t/lib/DeployParity.pm, `rollout => 1`): the same files, calls, lines, status and
# globals for each branch the function has.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../lib";
use File::Path ();
use DeployParity qw(spit slurp says captured);

plan skip_all => 'running as root - the stubs and the site tree would be real' if $> == 0;

my $fx = DeployParity->new( rollout => 1 );
my $ME = scalar getpwuid($>);

# The findings file the functions collect into, in the fixture (the harness removes the one the
# script makes for itself).
sub ff { return $fx->path('findings.tsv') }

# A command that ends with a status: the shell's own, and the Perl expression that exits the same
# way.
sub status_cmd {
    my ( $sh, $pl ) = @_;
    return ( shell => $sh, perl => "exit( $pl )" );
}

sub vhost_dir { my $s = shift; return $s->path('home/siteuser/conf/web/example.test') }
my $HEAD = "# lazysite rollout record: the check findings seen at the last rollout (SM1457)\n";

subtest 'as_owner: a command as the site\'s own user' => sub {
    my $r = $fx->parity( 'another user: sudo -n -u USER', status_cmd( q{as_owner siteuser sh -c 'echo hi; exit 0'}, q{main::as_owner('siteuser', 'sh', '-c', 'echo hi; exit 0')} ) );
    is( $r->{perl}{out}, "hi\n", 'it ran' );
    like( $r->{perl}{calls}, qr/^sudo -n -u siteuser sh -c echo hi; exit 0\n\z/, 'through sudo, without a password prompt' );
    $r = $fx->parity( 'its status is the command\'s', status_cmd( q{as_owner siteuser sh -c 'exit 3'}, q{main::as_owner('siteuser', 'sh', '-c', 'exit 3')} ) );
    is( $r->{perl}{rc}, 3, 'three' );
    $r = $fx->parity( 'the user it already is: no sudo', status_cmd( qq{as_owner '$ME' sh -c 'echo me'}, qq{main::as_owner('$ME', 'sh', '-c', 'echo me')} ) );
    is( $r->{perl}{out},   "me\n", 'it ran' );
    is( $r->{perl}{calls}, '',     'and nothing called sudo' );
    $r = $fx->parity( 'a command that is not there', status_cmd( q{as_owner siteuser no-such-command-here}, q{main::as_owner('siteuser', 'no-such-command-here')} ) );
    is( $r->{perl}{rc}, 127, 'is 127, as a shell sees it' );
};

# split_findings WORKDIR: the findings file, the paths file (site<TAB>record<TAB>write), and the
# record each site has. %o: lines (PRIV stands for a private directory the test makes), sites
# ([ domain, record text or undef, write ]).
sub split_run {
    my (%o) = @_;
    my $work = $fx->path('work');
    return (
        shell => "split_findings '$work'",
        perl  => "exit( main::split_findings('$work') ? 0 : 1 )",
        vars  => { FINDINGS_FILE => ff() },
        setup => sub {
            my $x    = shift;
            my $priv = $x->path('priv');
            File::Path::make_path( $work, $priv );
            spit( ff(), join( '', map { ( s/PRIV/$priv/gr ) . "\n" } @{ $o{lines} } ) );
            my @pl;
            for my $s ( @{ $o{sites} } ) {
                my ( $d, $record, $write ) = @$s;
                File::Path::make_path( $x->path("home/$d/public_html/lazysite") );
                my $rp = $x->path("home/$d/public_html/lazysite/.rollout-check-findings");
                spit( $rp, $record ) if defined $record;
                push @pl, join( "\t", $d, $rp, $write ? 1 : '' );
            }
            spit( "$work/paths", join( '', map {"$_\n"} @pl ) );
        },
    );
}

subtest 'split_findings: the deploy\'s findings, each site\'s check findings against its record' => sub {
    my @lines = (
        "a.test\t[ warn ] a deploy step's own finding",
        "a.test\t[ warn ] a deploy step's own finding",
        "check a.test\t[ warn ] the check says one thing",
        "check a.test\t[ warn ] the check says another",
        "check b.test\t[ warn ] the check says one thing",
        "[2026-10-22 10:00:01] stray line with no tab",
        "c.test\t[2026-10-22 10:00:02] [ERROR] stamped, and the stamp dropped",
    );
    my $sites = sub { return [ [ 'a.test', @_[ 0, 1 ] ], [ 'b.test', @_[ 2, 3 ] ], [ 'c.test', undef, 0 ] ] };

    my $r = $fx->parity( 'a first rollout: no record, so every check warning is standing', split_run( lines => \@lines, sites => $sites->( undef, 1, undef, 1 ) ) );
    like( $r->{perl}{files}{'work/stats'}, qr/\Afile 06\d\d\n3 2 2\n\z/, 'three standing, on two sites, two with no record' ) or diag $r->{perl}{files}{'work/stats'};
    like( $r->{perl}{files}{'work/reported.tsv'}, qr/\Afile 06\d\d\na\.test\t\[ warn \] a deploy step's own finding\nc\.test\t\[ERROR\] stamped, and the stamp dropped\n\z/, 'only the deploy\'s findings are reported' );
    like( $r->{perl}{files}{'work/all.txt'}, qr/^a\.test\tdeploy\t.*\na\.test\tstanding\t\[ warn \] the check says another\n/m, 'every line is in the full list' );
    like( $r->{perl}{files}{'work/rec/a.test'}, qr/\Afile 06\d\d\n\Q$HEAD\E\[ warn \] the check says another\n\[ warn \] the check says one thing\n\z/, 'the record to write is sorted, one per line, with its header' );
    ok( !exists $r->{perl}{files}{'work/rec/c.test'}, 'a site not asked to write gets none' );

    my $rec = $HEAD . "[ warn ] the check says one thing\n";
    $r = $fx->parity( 'a site with a record: what it holds is standing, what is new is reported', split_run( lines => \@lines, sites => $sites->( $rec, 1, $rec, 0 ) ) );
    like( $r->{perl}{files}{'work/stats'}, qr/\Afile 06\d\d\n2 2 0\n\z/, 'two standing, none without a record' ) or diag $r->{perl}{files}{'work/stats'};
    like( $r->{perl}{files}{'work/reported.tsv'}, qr/^check a\.test\t\[ warn \] the check says another$/m, 'the new one is a finding of its own' );

    $r = $fx->parity( 'a damaged record (no header): said, with the remedy, and every finding shown', split_run( lines => \@lines, sites => $sites->( "no header here\n", 1, undef, 0 ) ) );
    like( $r->{perl}{files}{'work/reported.tsv'}, qr/^a\.test\tthe rollout's record of this site's check findings is damaged \(\S+ does not start with its header line\) - its check findings are shown in full this time; remove the file and the next rollout starts a new baseline$/m, 'named' );

    $r = $fx->parity( 'no findings at all', split_run( lines => [], sites => $sites->( undef, 0, undef, 0 ) ) );
    like( $r->{perl}{files}{'work/stats'},        qr/\Afile 06\d\d\n0 0 0\n\z/, 'nothing' );
    like( $r->{perl}{files}{'work/reported.tsv'}, qr/\Afile 06\d\d\n\z/,        'an empty report' );
};

subtest 'split_findings: one cause is one finding, a site\'s own content warnings are one line, the unknown stays' => sub {
    my $denied = sub { my $what = shift; return "check site06.example\t[ warn ] $what could not read 1 directory as $ME: PRIV (Permission denied) - nothing below it was looked at, so this result covers the rest of the site only" };
    my @lines  = (
        "site06.example\tADDRESS PROFILES: could not read 1 directory as $ME: PRIV (Permission denied) - so it could not check that directory",
        "site06.example\tEXTENSIONS: could not move PRIV/ext to PRIV/ext.d (Permission denied) - nothing reads it there",
        ( map { $denied->($_) } ( 'the db: template check', 'the form-pattern check' ) ),
        ( map {"check site0$_.example\t[ warn ] $_ public page(s) have no description: /a, /b"} 6 .. 8 ),
        "check site07.example\t[ warn ] this site has an account called \"manager\" - the shared role account is not a person",
        "check site09.example\t[ warn ] the app names no icons (app_icon_192), so the manifest has none",
        "site10.example\t[ warn ] ROUTING CHECK SKIPPED: the site root did not answer",
        "check site11.example\t[ warn ] the last content history commit failed: nothing to commit",
        "check site12.example\t[ warn ] the flux capacitor is out of true",
    );
    my @names = map { sprintf 'site%02d.example', $_ } 6 .. 12;
    my $r     = $fx->parity( 'the dozen-site fixture', split_run( lines => \@lines, sites => [ map { [ $_, $HEAD, 1 ] } @names ] ) );
    my $out   = $r->{perl}{files}{'work/reported.tsv'};
    my @rep   = grep {length} split /\n/, $out;
    like( $out, qr/^site06\.example\t\S+ is owned by \Q$ME\E and the upgrade could not read or move under it \(Permission denied\) - run the upgrade again as root or as \Q$ME\E; checks that could not look: .*address profiles/m, 'the directory, once, with the checks that could not look' ) or diag $out;
    unlike( $out, qr/have no description|account called|names no icons/, 'no content warning is a finding' );
    like( $out, qr/flux capacitor/,                'an unknown message stays' );
    like( $out, qr/ROUTING CHECK SKIPPED/,         'a root that did not answer stays' );
    like( $out, qr/content history commit failed/, 'a content history failure stays' );
    like( $r->{perl}{files}{'work/content'}, qr/\Afile 06\d\d\nsite06\.example\nsite07\.example\nsite08\.example\nsite09\.example\n\z/, 'the sites with content warnings' ) or diag $r->{perl}{files}{'work/content'};
    cmp_ok( scalar @rep, '<=', 6, 'and the report is short' );
};
done_testing();

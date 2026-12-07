#!/usr/bin/perl
# n984: a skip is for a host that lacks something the test is not about (docker, apache, root).
# When a test's OWN set-up fails - the manifest will not build, the install does not finish, the
# server it started does not answer - a skip reports a pass for work nobody did. On 7 December
# 2026 a whole suite passed while every test that builds a manifest was silent.
# TestHelper::cannot_run (or a plain fail) is the way to end such a file. The same goes for BAIL_OUT, see below.
# This lint reads every test and fails, naming file and line, on a skip whose reason says the
# test's own set-up failed.
use strict;
use warnings;
use Test::More;
use File::Find ();
use FindBin;

my $root = "$FindBin::Bin/../..";

# The reasons that were skips and are failures now. A new one is added here when it is found.
my $setup_failed = qr/
      could\ not\ build\ a\ manifest
    | install\ did\ not\ complete
    | the\ install\ did\ not\ complete
    | dev\ server\ did\ not\ come\ up
    | stub\ front\ end\ did\ not\ come\ up
    | setup-sysop\ failed
    | git\ init\ failed
    | git\ config\ failed
    | tar\ create\ failed
    | no\ manifest\ written
    | no\ lazysite\.conf\ after\ install
    | no\ compile\ cache\ written
    | no\ cached\ html\ produced
    | could\ not\ mint\ an\ audit\ token
    | nginx\ would\ not\ start
/x;

my @bad;
File::Find::find(
    {
        no_chdir => 1,
        wanted   => sub {
            return unless /\.t\z/ && -f;
            return if $File::Find::name =~ m{/t/lint/912-};
            open my $fh, '<', $_ or return;
            while ( my $line = <$fh> ) {
                next if $line =~ /^\s*#/;
                next unless $line =~ /\bskip(?:_all)?\b\s*(?:=>|['"])/;
                next unless $line =~ $setup_failed;
                ( my $rel = $File::Find::name ) =~ s{^\Q$root\E/}{};
                push @bad, "$rel:$.: " . ( $line =~ s/^\s+|\s+$//gr );
            }
        },
    },
    "$root/t"
);

is( scalar @bad, 0, 'no test skips because its own set-up failed' )
    or diag( join "\n", 'Fail instead (TestHelper::cannot_run, or a plain fail):', @bad );

# n984: BAIL_OUT ENDS THE WHOLE RUN. prove stops every file after the one that bailed (on the
# build machine, t/tools/688 bailed and 1,334 of 2,063 files never ran). It is right only where
# continuing THE SAME FILE is meaningless AND a missing thing would make every other file
# meaningless too; a file whose own set-up or assertion failed ends only itself, through
# TestHelper::cannot_run. A kept call is named here, with its reason, and nowhere else.
my %bail_allowed = (
    # "t/path/file.t" => "why a failure here makes every other file meaningless",
);

my ( @bail, @nohelper );
File::Find::find(
    {
        no_chdir => 1,
        wanted   => sub {
            return unless /\.(?:t|pm|pl)\z/ && -f;
            return if $File::Find::name =~ m{/t/lint/912-|/t/vendor/};
            ( my $rel = $File::Find::name ) =~ s{^\Q$root\E/}{};
            open my $fh, "<", $_ or return;
            my ( $cannot_run, $loads ) = ( 0, 0 );
            while ( my $line = <$fh> ) {
                next if $line =~ /^\s*#/;
                $loads++      if $line =~ /\b(?:use|require)\s+TestHelper\b/;
                $cannot_run++ if $line =~ /\bTestHelper::cannot_run\b/;
                next unless $line =~ /\bBAIL_OUT\b/;
                next if exists $bail_allowed{$rel};
                push @bail, "$rel:$.: " . ( $line =~ s/^\s+|\s+$//gr );
            }
            push @nohelper, $rel if $cannot_run && !$loads && $rel !~ m{^t/lib/TestHelper\.pm\z};
        },
    },
    "$root/t"
);

is( scalar @bail, 0, "no test calls BAIL_OUT (it stops every other file)" )
    or diag( join "\n", "End only this file instead (TestHelper::cannot_run), or name the call in \%bail_allowed:", @bail );
is( scalar @nohelper, 0, "a file that calls TestHelper::cannot_run loads TestHelper" )
    or diag( join "\n", "Add 'use TestHelper ();' to:", @nohelper );

# n985: a file the repository ships cannot be missing from a checkout, so a skip because one is
# missing only ever hides a rename or a deletion: the test passes while it checks nothing. A skip
# guarded by a file test on a path of the repository is a failure now (TestHelper::cannot_run names
# the path). What stays a skip is a path of the HOST (apache and nginx modules, a tool on PATH,
# /etc, /usr, /proc), a thing the test itself or the installer produced, and a checkout without
# .git (a release tarball). A new host path is added to $host_path when it is found.
my $host_path = qr{
      \$MODS | \$mods | \$node\b | \$bash\b | \$NGINX_BIN | \$analyze | \$cache\b | \$APACHE
    | \$about\b | \$d/ | \$half
    | /usr/ | /etc/ | /proc/ | /\.git\b | apache
}ix;
my $str   = qr/'(?:[^'\\]|\\.)*'|"(?:[^"\\]|\\.)*"/;
my $ftest = qr/-[fdxe]\s+[^;&|]+?/;
my $guard = qr/$ftest(?:\s*&&\s*$ftest)*/;

# The reasons a skip gives when the guard is not a file test but a listing of the repository.
my $listing_empty = qr/
      no\ manager\ pages
    | no\ manager\ stylesheets
    | no\ data\.md
    | cannot\ read\ \$dav
/x;

my @repo_skip;
File::Find::find(
    {
        no_chdir => 1,
        wanted   => sub {
            return unless /\.t\z/ && -f;
            return if $File::Find::name =~ m{/t/(?:lint/912-|vendor/)};
            open my $fh, '<', $_ or return;
            my $src = do { local $/; <$fh> };
            ( my $rel = $File::Find::name ) =~ s{^\Q$root\E/}{};
            while (
                $src =~ m{
                    ^[ \t]*(?:plan\s+skip_all\s*=>|skip\s*\(?)\s*($str)   # the skip and its reason
                    (?:\s*,\s*[^;]*?)?                                       # a SKIP block's count
                    \s+unless\s+($guard)\s*\)?\s*;                           # guarded by a file test
                }xmg
                )
            {
                my ( $reason, $cond, $at ) = ( $1, $2, $-[0] );
                next if $cond =~ $host_path;
                next if $reason =~ /in\ this\ install|fresh\ install/x;
                my $line = ( substr( $src, 0, $at ) =~ tr/\n// ) + 1;
                push @repo_skip, "$rel:$line: skip $reason unless $cond";
            }
            while ( $src =~ /^[^#\n]*\bskip_all\b[^\n]*(?:$listing_empty)/mg ) {
                my $line = ( substr( $src, 0, $-[0] ) =~ tr/\n// ) + 1;
                push @repo_skip, "$rel:$line: a skip because a listing of the repository is empty";
            }
        },
    },
    "$root/t"
);

is( scalar @repo_skip, 0, 'no test skips because a file of the repository is missing' )
    or diag( join "\n",
    'Fail instead, naming the path (TestHelper::cannot_run), or add a host path to $host_path:',
    @repo_skip );

done_testing();


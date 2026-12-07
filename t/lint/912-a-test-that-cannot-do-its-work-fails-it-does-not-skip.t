#!/usr/bin/perl
# n984: a skip is for a host that lacks something the test is not about (docker, apache, root).
# When a test's OWN set-up fails - the manifest will not build, the install does not finish, the
# server it started does not answer - a skip reports a pass for work nobody did. On 7 December
# 2026 a whole suite passed while every test that builds a manifest was silent.
# TestHelper::cannot_run (or a plain fail) is the way to end such a file.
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

done_testing();

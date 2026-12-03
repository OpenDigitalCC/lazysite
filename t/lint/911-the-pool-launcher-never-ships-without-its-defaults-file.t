#!/usr/bin/perl
# n974 (SM1512 R2, ruling 365): THE POOL LAUNCHER'S DEFAULTS FILE GOES WHEREVER THE LAUNCHER GOES.
#
# tools/lazysite-pool.pl reads tools/pool-limits.defaults from beside itself. A copy of the
# launcher made without it (the dev server's engine, the bench's, a test's package tree, a
# tarball host's launcher directory) runs without the default relay priority. The launcher
# no longer refuses to start for want of the file, so this is the lint that keeps the file
# beside it: every script, installer and test that COPIES or INSTALLS the launcher (a code
# line naming it with copy, install or slurp) also names pool-limits.defaults in code, and
# the classification installs the defaults into the same tools directory as the checker, which
# reads it from beside itself.
#
# A launcher a test WRITES (a stub with spit and a heredoc, or an edited copy) is not a copy of
# the release's and is not held to this.
use strict;
use warnings;
use Test::More;
use File::Find ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root);

my $root = repo_root();

sub slurp {
    my ($p) = @_;
    open my $fh, '<', $p or die "$p: $!";
    local $/;
    my $t = <$fh>;
    close $fh;
    return $t;
}

sub code {    # a file without its comment lines
    my ($t) = @_;
    return join '', grep { !/^\s*#/ } split /^/m, $t;
}

# The line that carries the launcher: a copy or install that names it, or a slurp of the real
# one (as the fixtures that spit it onward do).
sub carries_launcher {
    my ($line) = @_;
    return 0 unless $line =~ /lazysite-pool\.pl/;
    return 1 if $line =~ /\b(?:copy|install)\b[^\n]*lazysite-pool\.pl/;
    return 1 if $line =~ /spit\([^\n]*slurp\(\s*"[^"]*tools\/lazysite-pool\.pl"/;
    return 0;
}

my @files;
File::Find::find(
    {   no_chdir => 1,
        wanted   => sub {
            return unless -f $_;
            my $rel = substr( $_, length($root) + 1 );
            return if $rel =~ m{\A(?:\.git|tmp|docs|t/lint)/};
            return unless $rel =~ m{\A(?:tools|installers|debian|t)/} || $rel eq 'install.pl';
            return unless $rel =~ /\.(?:pl|pm|t|sh)\z/ || $rel =~ m{\Ainstallers/docker/[^./]+\z} || $rel =~ m{\Adebian/(?:rules|.*\.install)\z};
            push @files, $rel;
        },
    },
    $root
);

my ( $carriers, @bad ) = (0);
for my $rel ( sort @files ) {
    my $code = code( slurp("$root/$rel") );
    next unless grep { carries_launcher($_) } split /\n/, $code;
    $carriers++;
    push @bad, $rel unless $code =~ /pool-limits\.defaults/;
}
ok( $carriers >= 5, "the scan finds the files that copy the launcher ($carriers)" );
is_deeply( \@bad, [], 'every file that copies or installs the launcher also carries pool-limits.defaults' )
    or diag "carry the launcher without the defaults file: @bad";

# The release's own file lists. Debian's tools/ goes whole (dh_install), so the defaults is in it.
like( slurp("$root/debian/lazysite-common.install"), qr{^tools\s+usr/share/lazysite}m, 'the deb ships tools/ whole, the defaults with the launcher' );
ok( -f "$root/tools/pool-limits.defaults", 'the defaults file is in tools/' );

# The classification: the launcher is not a site-installed tool; the defaults file is installed
# beside lazysite-check.pl, whose own reads of it are from beside itself.
my $cls = slurp("$root/dist/config/classification.json");
my ($check_to)    = $cls =~ m{"pattern":\s*"\^tools/lazysite-check\\\\\.pl\$",\s*"install_to":\s*"([^"]+)"};
my ($defaults_to) = $cls =~ m{"pattern":\s*"\^tools/pool-limits\\\\\.defaults\$",\s*"install_to":\s*"([^"]+)"};
ok( defined $defaults_to, 'the classification installs tools/pool-limits.defaults' );
( my $cdir = $check_to    // 'x' ) =~ s{/[^/]+\z}{};
( my $ddir = $defaults_to // 'y' ) =~ s{/[^/]+\z}{};
is( $ddir, $cdir, 'into the directory lazysite-check.pl is installed to' );
unlike( $cls, qr{^\s*"\^tools/pool-limits\\\\\.defaults\$"\s*,?\s*$}m,'and does not exclude it' );

done_testing();

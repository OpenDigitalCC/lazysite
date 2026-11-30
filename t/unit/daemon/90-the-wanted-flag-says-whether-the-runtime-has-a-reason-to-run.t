#!/usr/bin/perl
# SM1477 (ruling 333; review D1 F1.5): `lazysited --wanted` is how the container's
# supervisor asks, before it stops an idle site's pool, whether the site's runtime
# has a reason to keep running: the same gate the runtime applies at its start. It
# exits 0 when the daemon extension is on and 1 when it is off, and it starts and
# writes nothing.
use strict;
use warnings;
use Test::More;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(site_tempdir);

my $tool = "$FindBin::Bin/../../../tools/lazysited.pl";
my $root = site_tempdir();
mkdir "$root/lazysite";

sub conf {
    my (@names) = @_;
    open my $fh, '>', "$root/lazysite/lazysite.conf" or die $!;
    print {$fh} "site_name: t\n";
    if (@names) { print {$fh} "extensions:\n", map { "  - $_\n" } @names }
    close $fh;
}

# Bounded: the tool reads two files and exits.
sub wanted {
    my $pid = fork() // die;
    if ( !$pid ) {
        open STDOUT, '>', '/dev/null';
        open STDERR, '>', '/dev/null';
        exec $^X, $tool, '--docroot', $root, '--wanted';
        exit 127;
    }
    my $rc;
    for ( 1 .. 300 ) {
        if ( waitpid( $pid, 1 ) == $pid ) { $rc = $? >> 8; last }
        select undef, undef, undef, 0.1;
    }
    if ( !defined $rc ) { kill 'KILL', $pid; waitpid( $pid, 0 ); return -1 }
    return $rc;
}

conf();
is( wanted(), 1, 'a site that never enabled the daemon extension: not wanted (exit 1)' );
conf('extensions/data.pl');
is( wanted(), 1, 'another extension on is not this one: not wanted' );
conf( 'extensions/data.pl', 'extensions/daemon.pl' );
is( wanted(), 0, 'the daemon extension on: wanted (exit 0)' );
ok( !-e "$root/lazysite/daemon", 'asking started nothing and wrote nothing under the site' );

done_testing;

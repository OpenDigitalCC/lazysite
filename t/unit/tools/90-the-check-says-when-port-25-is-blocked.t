#!/usr/bin/perl
# SM1535 (ruling 342): `lazysite check` SAYS WHEN OUTBOUND PORT 25 LOOKS BLOCKED.
#
# A form set to `email_check: mailbox` asks the address's mail server over SMTP on
# port 25, and many hosts block that port outbound; every question then times out and
# every submission is accepted unverified, quietly. So, for a site with ANY form set
# to `mailbox`, the check tries one TCP connect (3 s at most) to port 25 of the site's
# first mail server and says WARN when it fails. For a site with no such form it makes
# NO connection at all.
#
# No real network: LAZYSITE_CHECK_SMTP_TARGET (host:port) replaces the lookup and the
# port, and points at a listener this test owns (or at a port nothing listens on).
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use IO::Socket::INET;
use IO::Select;
use FindBin;
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir run_child);

my $tool = repo_root() . '/tools/lazysite-check.pl';
TestHelper::cannot_run( 'a file the repository ships is missing: ' . $tool ) unless -f $tool;

sub site {
    my (%forms) = @_;
    my $d = site_tempdir();
    make_path("$d/lazysite/forms");
    open my $fh, '>', "$d/lazysite/lazysite.conf" or die $!;
    print {$fh} "site_name: T\nsite_url: https://www.example.org\n";
    close $fh;
    for my $name ( sort keys %forms ) {
        open my $f, '>', "$d/lazysite/forms/$name.conf" or die $!;
        print {$f} "targets:\n  - handler: jsonl\n$forms{$name}";
        close $f;
    }
    return $d;
}

# A listener on a free port of 127.0.0.1; ->accepted says how many connections came.
sub listener {
    my $l = IO::Socket::INET->new( Listen => 5, LocalAddr => '127.0.0.1', LocalPort => 0, ReuseAddr => 1 )
        or die "listen: $!";
    return $l;
}

sub accepted {
    my ($l) = @_;
    my $n = 0;
    my $sel = IO::Select->new($l);
    while ( $sel->can_read(0.3) ) { $l->accept or last; $n++ }
    return $n;
}

# The check's lines about this feature, run against $d with the target at $port.
sub email_lines {
    my ( $d, $port ) = @_;
    local $ENV{LAZYSITE_CHECK_SMTP_TARGET} = "127.0.0.1:$port";
    my $out = run_child( [ $^X, $tool, '--docroot', $d ], stderr => 'inherit' )->{out} // '';
    return grep { /email_check/ } split /\n/, $out;
}

subtest 'a form set to mailbox, and port 25 reachable: OK, and it connected once' => sub {
    my $l = listener();
    my @l = email_lines( site( contact => "email_check: mailbox\n" ), $l->sockport );
    is( scalar @l, 1, 'one line about it' ) or diag explain \@l;
    like( $l[0] // '', qr/\[  ok  \].*outbound port \d+ is open/, 'OK: the port is open' );
    is( accepted($l), 1, 'one connection was made' );
};

subtest 'a form set to mailbox, and nothing answers: WARN naming the form and the way out' => sub {
    my $l    = listener();
    my $port = $l->sockport;
    close $l;    # nothing listens now: the connect is refused
    my @l = email_lines( site( contact => "email_check: mailbox\n", other => "email_check: mailbox\n" ), $port );
    like( $l[0] // '', qr/\[ warn \].*outbound port \d+ looks blocked.*unverified for: contact, other/,
        'WARN: port 25 looks blocked, the mailbox check will give unverified, for the forms named' )
        or diag explain \@l;
};

subtest 'no form set to mailbox: no connection, and nothing said' => sub {
    for my $case ( [ 'domain', "email_check: domain\n" ], [ 'off', "email_check: off\n" ], [ 'no key', '' ] ) {
        my $l = listener();
        my @l = email_lines( site( contact => $case->[1] ), $l->sockport );
        is( scalar @l, 0, "a form set to $case->[0]: the check says nothing about port 25" ) or diag explain \@l;
        is( accepted($l), 0, '...and made no connection' );
    }
    my $l = listener();
    my @l = email_lines( site(), $l->sockport );
    is( accepted($l), 0, 'a site with no form at all: no connection' );
};

done_testing();

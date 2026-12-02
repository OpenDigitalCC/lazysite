#!/usr/bin/perl
# n968 / SM1540 step 5 (lab proof, finding 2): the routing check and the ACL probe said "the site
# root did not answer" and "got no usable answer" when the site's name did not resolve on the host
# (the lab's *.lab.test), though the sites were serving. When nothing answers, the check now asks
# whether the name resolves from this host and, when it does not, says so by name. No probe is
# sent to a guessed address: the fix is in the message only.
#
# Resolution is stubbed (LAZYSITE_CHECK_RESOLVE lists the names that resolve; no DNS is asked) and
# so is curl (a stub on PATH that prints nothing and exits 6, curl's "could not resolve host"), so
# no request leaves this test. The curl stub logs its arguments: the proof that no address was tried.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use Cwd ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root site_tempdir add_account);

my $root  = repo_root();
my $CHECK = "$root/tools/lazysite-check.pl";

plan skip_all => 'running as root - the probe declines' if $> == 0;

sub spit  { my ( $p, $t, $m ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; chmod $m, $p if defined $m; return }
sub slurp { open my $fh, '<', $_[0] or return ''; local $/; my $s = <$fh>; close $fh; return $s }

my $T   = Cwd::realpath( site_tempdir() );
my $bin = "$T/bin";
my $log = "$T/curl.log";
make_path($bin);
spit( "$bin/curl", "#!/bin/sh\necho \"\$*\" >> \"$log\"\nexit 6\n", 0755 );

my $n = 0;

sub a_site {
    my $d = "$T/site" . ++$n;
    make_path( "$d/lazysite/auth", "$d/lazysite/logs", "$d/zz-content" );
    spit( "$d/lazysite/lazysite.conf", "site_name: T\n" );
    add_account( $d, 'alice' );
    return $d;
}

sub run_check {
    my ( $url, $resolves ) = @_;
    my $d = a_site();
    unlink $log;
    local $ENV{PATH}                    = "$bin:$ENV{PATH}";
    local $ENV{LAZYSITE_CHECK_RESOLVE} = $resolves;
    return qx($^X \Q$CHECK\E --docroot \Q$d\E --check-acl \Q$url\E 2>&1);
}

my $WHY = qr/the site's name does not resolve from this host \(shop\.lab\.test\), so the probe could not reach it; it was not tried at an address/;

subtest 'a name this host cannot resolve is named, in both findings' => sub {
    my $out = run_check( 'http://shop.lab.test/', 'localhost' );
    like( $out, qr/ROUTING CHECK SKIPPED: $WHY/, 'the routing check says the name does not resolve' ) or diag $out;
    like( $out, qr/the ACL probe got no usable answer: $WHY/, 'and so does the ACL probe' ) or diag $out;
    unlike( $out, qr/the site root did not answer/, 'not "the site root did not answer"' );
    unlike( $out, qr/nothing was served, gated or public/, 'nor the old probe wording' );
    unlike( slurp($log), qr/\b\d+\.\d+\.\d+\.\d+\b|localhost/, 'no request went to an address or to any other name' );
};

subtest 'a name that resolves but does not answer keeps the old messages' => sub {
    my $out = run_check( 'http://shop.lab.test/', 'shop.lab.test' );
    like( $out, qr/ROUTING CHECK SKIPPED: the site root did not answer$/m, 'the routing check is unchanged' ) or diag $out;
    like( $out, qr/the ACL probe got no usable answer - nothing was served, gated or public/, 'and the ACL probe' ) or diag $out;
    unlike( $out, qr/does not resolve/, 'the name is not blamed' );
};

subtest 'a URL that names an address is never called unresolved' => sub {
    my $out = run_check( 'http://127.0.0.1:1/', '' );
    like( $out, qr/ROUTING CHECK SKIPPED: the site root did not answer/, 'the old message' ) or diag $out;
    unlike( $out, qr/does not resolve/, 'an address needs no resolving' );
};

subtest 'the stand-in is the only thing that answers in the tests' => sub {
    my $src = slurp($CHECK);
    like( $src, qr/Socket::getaddrinfo/, 'the real lookup is the resolver of the host' );
    like( $src, qr/defined \$ENV\{LAZYSITE_CHECK_RESOLVE\}/, 'and the stand-in replaces it whole' );
};

done_testing();

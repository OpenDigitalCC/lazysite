#!/usr/bin/perl
# SM1472 (ruling 273): `lazysite check` NOTES, AT INFO, A POOLED SITE WHOSE odoo_daemon IS OFF.
#
# A site with a pool conf serves people, and an Odoo call a person waits for is
# faster through oomd, which remembers who a session is and the field-definition
# stamp. Nothing is wrong, so the finding is an INFO note: it is not a warning
# (the warning count stays 0 and the exit stays 0), and it names the setting to
# change. It does not appear when odoo_daemon is on, or when the site has no pool.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper qw(repo_root);
use OdooTest   qw(oom_or_skip write_conf);

BEGIN { oom_or_skip() }
use OdooDaemonTest qw(oomd_site oomd_env);

my $root = repo_root();
oomd_env();
my $d = oomd_site( odoo_daemon => 'off' );
( my $base = $d ) =~ s{/public_html\z}{};
my $pools = "$base/pools";
make_path($pools);
$ENV{LAZYSITE_POOLS_DIR} = $pools;    # the host's /etc/lazysite/pools, stood in

sub conf_write {
    write_conf( $d, odoo_url => 'https://odoo.example', odoo_db => 'local16', odoo_login => 'tester',
        odoo_allow_writes => 'true', odoo_packs => 'Odoo::Test::OomdOps', @_ );
}
sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }

sub summary {
    my ($out) = @_;
    $out =~ /^(\d+) ok, (\d+) warning\(s\), (\d+) failure\(s\)(?:, (\d+) note\(s\))?/m or return {};
    return { ok => $1, warn => $2, fail => $3, notes => $4 // 0 };
}

# ( the lines naming the note, the whole report, the exit status )
sub check {
    my $out = `$^X $root/tools/lazysite-check.pl --docroot $d 2>&1`;
    my $rc  = $? >> 8;
    return ( [ grep { /odoo_daemon: off/ } split /\n/, $out ], $out, $rc );
}

subtest 'no pool: nothing is said' => sub {
    my ($l) = check();
    is_deeply( $l, [], 'a plain-CGI site with odoo_daemon off is not told anything' );
};

spit( "$pools/site.conf", "DOCROOT=\"$d\"\nUSER=nobody\n" );

subtest 'a pool and odoo_daemon off: an INFO note naming the setting' => sub {
    my ( $l, $out, $rc ) = check();
    is( scalar @$l, 1, 'one line' ) or diag $out;
    like( $l->[0] // '', qr/^\[ info \] /, 'at INFO' );
    unlike( $l->[0] // '', qr/warn|FAIL/i, 'not a warning' );
    like( $out, qr/-> .*set odoo_daemon: on/, 'the hint names the exact setting to change' );
    my $off = summary($out);
    is( $off->{notes}, 2, 'counted as two notes: odoo_daemon, and the warm-fork parent (SM1576)' );
    my $shown = () = $out =~ /^\[ warn \]/mg;
    is( $off->{warn}, $shown, 'the warning count is the warnings shown: the note is not among them' );
};

subtest 'odoo_daemon on: no note' => sub {
    conf_write( odoo_daemon => 'on', odoo_daemon_workers => 2 );
    my ( $l, $out ) = check();
    is_deeply( $l, [], 'no note' );
    my $on = summary($out);
    is( $on->{notes}, 1, 'and one note: the warm-fork parent (SM1576), not odoo_daemon' );
};

subtest 'a pool for another docroot does not count' => sub {
    conf_write( odoo_daemon => 'off' );
    spit( "$pools/site.conf", "DOCROOT=$base/elsewhere\nUSER=nobody\n" );
    my ($l) = check();
    is_deeply( $l, [], 'no note' );
};

# SM1576: A POOLED SITE WITH NO WARM-FORK PARENT's SOCKET IS TOLD SO, ONCE, AT INFO.
sub warm_lines { my ($out) = @_; return grep { /warm-fork parent/ } split /\n/, $out }

subtest 'a pool and no warm-fork parent socket: an INFO line naming the socket and what starts the parent' => sub {
    conf_write( odoo_daemon => 'on', odoo_daemon_workers => 2 );
    spit( "$pools/site.conf", "DOCROOT=\"$d\"\nUSER=nobody\n" );
    my ( undef, $out ) = check();
    my @l = warm_lines($out);
    is( scalar @l, 1, 'one line' ) or diag $out;
    like( $l[0] // '', qr/^\[ info \] /, 'at INFO' );
    like( $l[0] // '', qr{\Q$d\E/lazysite/run/odoo-endpoint\.sock}, 'naming the socket looked for' );
    like( $out, qr/-> lazysited starts the parent/, 'and the hint names what starts it' );
};

subtest 'the parent\'s socket is there: nothing is said' => sub {
    require IO::Socket::UNIX;
    make_path("$d/lazysite/run");
    my $sock = "$d/lazysite/run/odoo-endpoint.sock";
    unlink $sock;
    my $srv = IO::Socket::UNIX->new( Local => $sock, Listen => 1 ) or die "socket $sock: $!";
    my ( undef, $out ) = check();
    is_deeply( [ warm_lines($out) ], [], 'no warm-fork line' ) or diag $out;
    close $srv;
    unlink $sock;
};

subtest 'no pool for this docroot (plain CGI): nothing is said' => sub {
    unlink "$pools/site.conf";
    my ( undef, $out ) = check();
    is_deeply( [ warm_lines($out) ], [], 'no warm-fork line' ) or diag $out;
};

done_testing();

#!/usr/bin/perl
# n953 (ruling 354): A SEEDED smtp.conf SETS NO METHOD, SO THE POOL'S SMTP DEFAULT APPLIES.
#
# starter/lazysite/forms/smtp.conf.example said `method: sendmail`, and install.pl lays it down as
# lazysite/forms/smtp.conf byte for byte, so every installed site SAID sendmail and SM1534's default
# (SMTP to 127.0.0.1:25 under a pool) never applied: a fresh pooled site's form mail failed under
# NoNewPrivileges. By the real install.pl:
#
#   - a fresh install's smtp.conf has no live `method:` line, and under a pool its mail goes by SMTP
#     (a loopback stand-in), while without a pool it goes by sendmail as it always did;
#   - an upgrade of a site whose smtp.conf is byte-identical to the example 0.17.10 shipped replaces
#     it with the new one and keeps its mode, and the install summary says so - including when the
#     state file's baseline for it had moved to the new example's sha (what a preserve records);
#   - an upgrade of an edited one leaves it alone, byte for byte.
#
# Sabotage: with the example's `method: sendmail` line back, the first group fails; with the known-sha
# list in install.pl emptied, the replace groups fail.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use IO::Socket::INET;
use JSON::PP ();
use POSIX    ();
use FindBin;
use lib "$FindBin::Bin/../lib";
use lib "$FindBin::Bin/../../lib";
use TestHelper    qw(repo_root repo_manifest_guard env_passthrough);
use PreRenameSite qw(new_site install slurp spit);

plan skip_all => 'Net::SMTP not available' unless eval { require Net::SMTP; 1 };

my $root     = repo_root();
my $MF_GUARD = repo_manifest_guard();

# The example exactly as 0.17.10 shipped it (git: starter/lazysite/forms/smtp.conf.example).
my $OLD = <<'OLD';
# SMTP connection settings for form email delivery
# method: sendmail | smtp
method: sendmail
sendmail_path: /usr/sbin/sendmail

# Uncomment for SMTP delivery:
# method: smtp
# host: mail.example.com
# port: 587
# tls: starttls
# auth: true
# username: webforms@example.com
# password_file: lazysite/forms/.smtp-password
OLD

# --- the example itself ---
my $ex = slurp("$root/starter/lazysite/forms/smtp.conf.example");
unlike( $ex, qr/^\s*method\s*:/m, 'the shipped example sets no method' );
like( $ex, qr/^#\s*method: smtp/m, 'and still shows the smtp settings as comments' );
like( $ex, qr{127\.0\.0\.1:25}, 'and its comment names the pool default' );

# --- a loopback SMTP stand-in, and a sendmail stub ---
my $lsn = IO::Socket::INET->new( Listen => 5, LocalAddr => '127.0.0.1', LocalPort => 0, ReuseAddr => 1 ) or die "listen: $!";
my $port = $lsn->sockport;
my $tmp  = $ENV{TMPDIR} || '/tmp';
my ( $docroot, $cgibin ) = new_site();
( my $base = $docroot ) =~ s{/[^/]+\z}{};
my $srv = fork() // die "fork: $!";
if ( !$srv ) {
    alarm 120;
    while ( my $c = $lsn->accept ) {
        $c->autoflush(1);
        print $c "220 stub ESMTP\r\n";
        my ( $data, $in ) = ( '', 0 );
        while ( my $l = <$c> ) {
            if ($in) {
                if ( $l =~ /^\.\r?\n/ ) { $in = 0; print $c "250 queued\r\n"; open my $o, '>>', "$base/smtp-got" or next; print {$o} $data; close $o; $data = ''; next }
                $data .= $l;
                next;
            }
            if    ( $l =~ /^(EHLO|HELO)/i ) { print $c "250 stub\r\n" }
            elsif ( $l =~ /^MAIL|^RCPT/i )  { print $c "250 ok\r\n" }
            elsif ( $l =~ /^DATA/i )        { print $c "354 go\r\n"; $in = 1 }
            elsif ( $l =~ /^QUIT/i )        { print $c "221 bye\r\n"; last }
            else                            { print $c "250 ok\r\n" }
        }
        close $c;
    }
    POSIX::_exit(0);
}
close $lsn;
my $OWNER = $$;
END { if ( $srv && $OWNER == $$ ) { local $?; kill q(TERM), $srv; waitpid $srv, 0 } }

my $sm = "$base/sendmail-stub";
spit( $sm, "#!/bin/sh\necho ran >> '$base/sendmail-ran'\ncat > /dev/null\n" );
chmod 0755, $sm;

sub send_form {
    my ( $site, $pooled ) = @_;
    unlink "$base/smtp-got", "$base/sendmail-ran";
    my $in = "$base/in.json";
    spit( $in, JSON::PP::encode_json( { config => { to => 'owner@site.test', from => 'forms@site.test', subject_prefix => '[T] ' },
            form => { name => 'Ann', message => 'hello' } } ) );
    local %ENV = ( env_passthrough(), DOCUMENT_ROOT => $site, ( $pooled ? ( LAZYSITE_POOLED => 1 ) : () ) );
    return scalar qx($^X \Q$root/extensions/form-smtp.pl\E --pipe < \Q$in\E 2>/dev/null);
}

# --- a fresh install ---
my ( $rc, $out ) = install( $docroot, $cgibin, 'provision' );
is( $rc, 0, 'the site is provisioned' ) or diag $out;
my $conf = "$docroot/lazysite/forms/smtp.conf";
my $seed = slurp($conf);
ok( length $seed, 'a fresh install seeds lazysite/forms/smtp.conf' );
unlike( $seed, qr/^\s*method\s*:/m, 'and it has no live method line' );
is( $seed, $ex, 'it is the shipped example, byte for byte' );

# The pool's SMTP default and the non-pool sendmail, from the seeded file. The port is the stand-in's
# (port 25 cannot be bound here); the sendmail path is the stub's. Neither line names a method.
spit( $conf, $seed . "port: $port\n" );
my $r = send_form( $docroot, 1 );
like( $r, qr/"ok"\s*:\s*1/, 'under a pool a freshly installed site sends' ) or diag $r;
like( slurp("$base/smtp-got"), qr/hello/, 'by SMTP to the loopback MTA' );
ok( !-e "$base/sendmail-ran", 'and sendmail was not run' );

( my $s2 = $seed ) =~ s{^sendmail_path:.*$}{sendmail_path: $sm}m;
spit( $conf, $s2 );
$r = send_form( $docroot, 0 );
ok( -e "$base/sendmail-ran", 'with no pool the same file sends by sendmail, as before' ) or diag $r;
ok( !-e "$base/smtp-got", 'and no SMTP' );

# --- an upgrade ---
sub age_state {
    my ($sha) = @_;
    my $sp    = "$docroot/lazysite/.install-state.json";
    my $state = JSON::PP::decode_json( slurp($sp) );
    $state->{version} = '0.16.2';
    $state->{files}{$conf} = $sha if defined $sha;
    spit( $sp, JSON::PP->new->canonical->pretty->encode($state) );
    my $c = slurp("$docroot/lazysite/lazysite.conf");
    $c =~ s/^update_channel:.*\n//mg;
    spit( "$docroot/lazysite/lazysite.conf", $c . "update_channel: all\n" );
}
sub newsha { require Digest::SHA; return 'sha256:' . Digest::SHA::sha256_hex($ex) }

# 1. byte-identical to the old example, state as an older install wrote it: replaced, mode kept.
spit( $conf, $OLD );
chmod 0660, $conf;
age_state( 'sha256:' . do { require Digest::SHA; Digest::SHA::sha256_hex($OLD) } );
( $rc, $out ) = install( $docroot, $cgibin, 'upgrade' );
is( $rc, 0, 'an upgrade runs' ) or diag $out;
is( slurp($conf), $ex, 'a smtp.conf byte-identical to the old example is replaced by the new one' );
is( sprintf( '%04o', ( stat $conf )[2] & 07777 ), '0660', 'and keeps its mode' );
like( $out, qr/Updated:\s+1 unedited seed file.*\n\s+- \Q$conf\E/, 'and the install summary names it' );

# 2. the same bytes, but the state's baseline is the NEW sha (what a preserve records), or none.
for my $case ( [ 'a baseline that moved to the new example', newsha() ], [ 'a state that does not list it', undef ] ) {
    my ( $label, $sha ) = @$case;
    spit( $conf, $OLD );
    chmod 0640, $conf;
    age_state($sha);
    if ( !defined $sha ) {
        my $sp = "$docroot/lazysite/.install-state.json";
        my $st = JSON::PP::decode_json( slurp($sp) );
        delete $st->{files}{$conf};
        spit( $sp, JSON::PP->new->canonical->pretty->encode($st) );
    }
    ( $rc, $out ) = install( $docroot, $cgibin, 'upgrade' );
    is( $rc, 0, "an upgrade runs with $label" ) or diag $out;
    is( slurp($conf), $ex, "the old example is replaced with $label" );
}

# 3. an edited one: never touched.
for my $edit ( $OLD . "from: site\@example.org\n", "method: smtp\nhost: mail.example.com\n", $OLD . "\n" ) {
    spit( $conf, $edit );
    chmod 0640, $conf;
    age_state( 'sha256:' . Digest::SHA::sha256_hex($OLD) );
    ( $rc, $out ) = install( $docroot, $cgibin, 'upgrade' );
    is( $rc, 0, 'an upgrade runs over an edited smtp.conf' ) or diag $out;
    is( slurp($conf), $edit, 'and leaves the edited file byte for byte' );
    unlike( $out, qr/Updated:/, 'and says nothing was replaced' );
}

done_testing();

#!/usr/bin/perl
# SM1534 (ruling 345): UNDER A POOL THE FORM MAIL DEFAULTS TO SMTP AT THE HOST'S OWN MTA.
#
# The pool unit runs with NoNewPrivileges, which stops a setuid or setgid sendmail (Hestia's Exim,
# Postfix's postdrop) from sending, and the front door now runs the form handler under it. The
# front door marks what it relays (LAZYSITE_POOLED); the form-smtp extension, finding no `method`
# from the handler or smtp.conf, then sends by SMTP to 127.0.0.1:25 instead of sendmail. A site's
# own method wins; outside a pool nothing changes. Port 25 cannot be bound without privilege, so
# the stand-in listens on a high loopback port that smtp.conf names WITHOUT a method: the host
# and the method are the defaults under test.
use strict;
use warnings;
use Test::More;
use File::Path qw(make_path);
use IO::Socket::INET;
use POSIX ();
use JSON::PP qw(encode_json);
use FindBin;
use lib "$FindBin::Bin/../lib";
use TestHelper qw(repo_root site_tempdir env_passthrough);

plan skip_all => 'Net::SMTP not available' unless eval { require Net::SMTP; 1 };

my $root = repo_root();
my $site = site_tempdir( extensions => 1 );
( my $base = $site ) =~ s{/public_html\z}{};
make_path("$site/lazysite/forms");
sub spit { my ( $p, $t, $m ) = @_; open my $f, '>', $p or die "$p: $!"; print {$f} $t; close $f; chmod $m, $p if $m; return }
sub slurp { open my $f, '<', $_[0] or return ''; local $/; return scalar <$f> // '' }
spit( "$site/lazysite/lazysite.conf", "site_name: T\nsite_url: http://site.test\n" );

# A sendmail that records it was run.
my $sm = "$base/sendmail-stub";
spit( $sm, "#!/bin/sh\necho ran >> '$base/sendmail-ran'\ncat > /dev/null\n", 0755 );

# A loopback SMTP server: reads one message, answers like an MTA, keeps the DATA.
my $lsn = IO::Socket::INET->new( Listen => 5, LocalAddr => '127.0.0.1', LocalPort => 0, ReuseAddr => 1 ) or die "listen: $!";
my $port = $lsn->sockport;
my $srv = fork() // die "fork: $!";
if ( !$srv ) {
    while ( my $c = $lsn->accept ) {
        $c->autoflush(1);
        print $c "220 stub ESMTP\r\n";
        my ( $data, $in ) = ( '', 0 );
        while ( my $l = <$c> ) {
            if ($in) {
                if ( $l =~ /^\.\r?\n/ ) { $in = 0; print $c "250 queued\r\n"; open my $o, '>>', "$base/smtp-got" or next; print {$o} $data, "\n--END--\n"; close $o; $data = ''; next }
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
END { kill 'TERM', $srv if $srv && $OWNER == $$ }


sub send_form {
    my (%o) = @_;
    unlink "$base/smtp-got", "$base/sendmail-ran";
    spit( "$site/lazysite/forms/smtp.conf", $o{conf} // '' );
    my $json = encode_json( { config => { to => 'owner@site.test', from => 'forms@site.test', subject_prefix => '[T] ' },
            form => { name => 'Ann', message => 'hello' } } );
    my $in = "$base/in.json";
    spit( $in, $json );
    my $out = do {
        local %ENV = ( env_passthrough(), DOCUMENT_ROOT => $site, ( $o{pooled} ? ( LAZYSITE_POOLED => 1 ) : () ) );
        qx($^X \Q$root/extensions/form-smtp.pl\E --pipe < \Q$in\E 2>/dev/null);
    };
    return $out;
}

# 1. A pool, no method: SMTP to 127.0.0.1 (the port is smtp.conf's, to be bindable here).
my $r = send_form( pooled => 1, conf => "port: $port\n" );
like( $r, qr/"ok"\s*:\s*1/, 'under a pool with no method the mail is sent' ) or diag $r;
like( slurp("$base/smtp-got"), qr/hello/, 'by SMTP to 127.0.0.1, to the stand-in' );
ok( !-e "$base/sendmail-ran", 'and sendmail was not run' );

# 2. A pool, the site says sendmail: its choice wins.
$r = send_form( pooled => 1, conf => "method: sendmail\nsendmail_path: $sm\nport: $port\n" );
ok( -e "$base/sendmail-ran", 'under a pool a site that says method: sendmail keeps it' );
ok( !-e "$base/smtp-got", 'and nothing went to the loopback MTA' );

# 3. A pool, the site says smtp with its own host: untouched (a closed port here refuses).
$r = send_form( pooled => 1, conf => "method: smtp\nhost: 127.0.0.1\nport: $port\n" );
like( slurp("$base/smtp-got"), qr/hello/, 'an explicit smtp method with its own settings is used as written' );

# 4. No pool, no method: sendmail, as before.
$r = send_form( pooled => 0, conf => "sendmail_path: $sm\n" );
ok( -e "$base/sendmail-ran", 'outside a pool the default is still sendmail' );
ok( !-e "$base/smtp-got", 'and no SMTP' );

# 5. The defaults are 127.0.0.1 and 25, and the check notes sendmail under a pool.
my $src = slurp("$root/extensions/form-smtp.pl");
like( $src, qr/\$conf->\{host\} \/\/= '127\.0\.0\.1';\s*\$conf->\{port\} \/\/= 25;/, 'the pooled default is host 127.0.0.1, port 25' );

kill 'TERM', $srv;
waitpid $srv, 0;
undef $srv;

# 6. lazysite check notes a pooled site whose form mail is sendmail, and only that site.
make_path("$base/pools");
spit( "$base/pools/site.conf", "DOCROOT=$site\nUSER=x\nGROUP=x\nFRONT_DOOR=1\n" );
sub check_out {
    my ( $pools, $conf ) = @_;
    spit( "$site/lazysite/forms/smtp.conf", $conf );
    local %ENV = ( env_passthrough(), LAZYSITE_POOLS_DIR => $pools );
    return scalar qx($^X \Q$root/tools/lazysite-check.pl\E --docroot \Q$site\E 2>&1);
}
like( check_out( "$base/pools", "method: sendmail\n" ), qr/pool: form mail is set to sendmail/, 'check: a pooled site that says sendmail is noted' );
unlike( check_out( "$base/pools", "method: smtp\n" ), qr/form mail is set to sendmail/, 'check: not when the method is smtp' );
unlike( check_out( "$base/nopools", "method: sendmail\n" ), qr/form mail is set to sendmail/, 'check: not on a site with no pool' );

done_testing();

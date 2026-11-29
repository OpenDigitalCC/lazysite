#!/usr/bin/perl
# SM1518 follow-up (edge, 0.17.8): A STORE FILE THE CGI WRITES IS 0660 OR NARROWER.
#
# On edge, before the vhost rebuild, a form submission wrote zz82-form.jsonl at 0644 and
# the form's creation wrote zz82-form.conf at 0664, both www-data:www-data. 0.17.8 set
# umask 007 in the pool launcher only. A form POST goes to /cgi-bin/form-handler.pl and a
# manager call to /cgi-bin/lazysite-manager-api.pl through the auth wrapper: both are CGIs
# the web server runs as www-data under its own umask (0022), never the pool.
#
#   - the submission: extensions/form-handler.pl opens the store with a bare `open '>>'`,
#     so its mode is the process umask's. Every CGI entry point now sets umask 007 when
#     the web server runs it (GATEWAY_INTERFACE set, not loaded by another script).
#   - the form's registration: Handlers::_write_text chmods a NEW file explicitly, and
#     the mode it chose was 0664, which a umask does not narrow. It is 0660.
#
# (The derived NAME.rules is chmod 0640 by the render, explicitly, and is not a fault.)
use strict;
use warnings;
use Test::More;
use Digest::SHA qw(hmac_sha256_hex);
use File::Path  qw(make_path);
use FindBin;
use lib "$FindBin::Bin/../../lib";
use lib "$FindBin::Bin/../../../lib";
use TestHelper qw(repo_root site_tempdir);

my $root      = repo_root();
my $EXTENSION = "$root/extensions/form-handler.pl";
plan skip_all => "no $EXTENSION" unless -f $EXTENSION;

my $SECRET   = 'test-secret-1518-abcdefghij';
my $BOUNDARY = 'Sbnd1518';

sub spit { my ( $p, $t ) = @_; open my $fh, '>', $p or die "$p: $!"; print {$fh} $t; close $fh; return }
sub mode { return sprintf '%04o', ( stat $_[0] )[2] & 07777 }

my $d = site_tempdir();
make_path( "$d/lazysite/forms/submissions", "$d/lazysite/logs", "$d/lazysite/auth" );
spit( "$d/lazysite/forms/.secret", "$SECRET\n" );
spit( "$d/lazysite/lazysite.conf", "site_name: Bakery\nsite_url: https://bakery.example.org\n" );
spit( "$d/lazysite/forms/handlers.conf",
    "handlers:\n  - id: local-storage\n    type: file\n    name: Saved\n    path: lazysite/forms/submissions\n" );
spit( "$d/lazysite/forms/contact.conf", "targets:\n  - handler: local-storage\n" );

my $ts   = time() - 10;
my $body = '';
for my $pair ( [ '_form', 'contact' ], [ '_ts', $ts ], [ '_tk', hmac_sha256_hex( $ts, $SECRET ) ], [ '_hp', '' ],
    [ name => 'Ada' ], [ email => 'ada@example.net' ], [ message => 'hello there, please reply' ] )
{
    $body .= "--$BOUNDARY\r\nContent-Disposition: form-data; name=\"$pair->[0]\"\r\n\r\n$pair->[1]\r\n";
}
$body .= "--$BOUNDARY--\r\n";
spit( "$d/post.bin", $body );

# The web server's umask, which the CGI inherits.
my $old = umask 022;
{
    local $ENV{REQUEST_METHOD}    = 'POST';
    local $ENV{CONTENT_TYPE}      = "multipart/form-data; boundary=$BOUNDARY";
    local $ENV{CONTENT_LENGTH}    = length $body;
    local $ENV{DOCUMENT_ROOT}     = $d;
    local $ENV{REMOTE_ADDR}       = '10.0.64.9';
    local $ENV{GATEWAY_INTERFACE} = 'CGI/1.1';
    qx($^X \Q$EXTENSION\E < \Q$d/post.bin\E 2>>\Q$d/stderr.log\E);
}
my $store = "$d/lazysite/forms/submissions/contact.jsonl";
ok( -f $store, 'the submission was stored' ) or diag( -f "$d/stderr.log" ? do { local ( @ARGV, $/ ) = "$d/stderr.log"; <> } : 'no stderr' );
is( mode($store), '0660', 'the submissions file the CGI made is 0660 under the web server\'s 0022' );
is( mode("$d/lazysite/forms/submissions/.contact.jsonl.lock"), '0660', 'and its lock is' ) if -e "$d/lazysite/forms/submissions/.contact.jsonl.lock";

# The registration of a new form.
require Lazysite::Handlers;
my $conf = "$d/lazysite/forms/zz82-form.conf";
my ( $ok, $why ) = Lazysite::Handlers::_write_text( $conf, "targets:\n  - handler: local-storage\n" );
ok( $ok, 'a new form registration is written' ) or diag $why;
is( mode($conf), '0660', 'a new registration is 0660, not 0664' );
umask $old;

# Every CGI entry point sets the umask.
for my $f (qw(lazysite-auth.pl lazysite-data.pl lazysite-dav.pl lazysite-front.pl lazysite-manager-api.pl lazysite-mcp.pl
    lazysite-oauth.pl lazysite-oidc.pl lazysite-pay.pl lazysite-odoo.pl lazysite-processor.pl
    extensions/form-handler.pl extensions/payment-demo.pl))
{
    open my $fh, '<', "$root/$f" or do { fail("cannot read $f"); next };
    my $src = do { local $/; <$fh> };
    like( $src, qr/^umask 007 if defined \$ENV\{GATEWAY_INTERFACE\} && !caller;$/m, "$f sets umask 007 when the web server runs it" );
}

done_testing();
